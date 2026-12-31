import Foundation
import CoreImage
import ImageIO
import IOSurface


// The physical display buffer is always in device coordinates. Apply the
// case rotation before fitting the preview or exporting a full-size PNG.
private func rotation(_ command: [String: Any]) throws -> Int {
    guard let value = command["rotation"] else { return 0 }
    guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
          !CFNumberIsFloatType(n), [0, 90, 180, 270].contains(n.intValue) else {
        throw Failure.message("旋转角度无效。")
    }
    return n.intValue
}

// All HID calls, including the watchdog, run on the main queue. Encoding and
// blocking pipe I/O run elsewhere, so a slow consumer cannot leave a finger down.
final class Input: TouchInput {
    private let client: UnsafeMutableRawPointer
    private var finger: CGPoint?
    private var timeout: DispatchWorkItem?
    private var expired = false
    private var releasedAt: TimeInterval = -.infinity

    var isTouching: Bool { finger != nil }

    var timeSinceTouch: TimeInterval {
        finger == nil ? ProcessInfo.processInfo.systemUptime - releasedAt : 0
    }

    init(_ client: UnsafeMutableRawPointer) { self.client = client }

    private func release(expired: Bool = false) {
        self.expired = expired
        timeout?.cancel()
        timeout = nil
        guard let point = finger else { return }
        SPInputSend(client, point.x, point.y, 2)
        finger = nil
        releasedAt = ProcessInfo.processInfo.systemUptime
    }

    func close() {
        release()
        SPInputClose(client)
    }

    func handle(_ op: String, _ command: [String: Any]) throws {
        if op == "button" {
            let keys: [String: SPKey] = ["lock": SPKeyLock, "volumeUp": SPKeyVolumeUp,
                                         "volumeDown": SPKeyVolumeDown]
            guard command.count == 2, let name = command["button"] as? String, let key = keys[name] else {
                throw Failure.message("不支持的机身按键。")
            }
            release()
            guard SPInputPress(client, key) != 0 else {
                throw Failure.message("当前模拟器不支持此按键。")
            }
            releasedAt = ProcessInfo.processInfo.systemUptime
            return
        }
        if op == "cancel" || op == "home" {
            guard command.count == 1 else { throw Failure.message("操作含有多余参数。") }
            release()
            if op == "home" {
                SPInputHome(client)
                releasedAt = ProcessInfo.processInfo.systemUptime
            }
            return
        }
        func coordinate(_ name: String) throws -> Double {
            guard let value = command[name] as? NSNumber,
                  CFGetTypeID(value) != CFBooleanGetTypeID(),
                  (0...1).contains(value.doubleValue) else {
                throw Failure.message("触控坐标应在 0 到 1 之间。")
            }
            return value.doubleValue
        }
        guard ["down", "move", "up"].contains(op), command.count == 3 else {
            throw Failure.message("不支持的模拟器操作。")
        }
        let x = try coordinate("x"), y = try coordinate("y")
        // The browser can still have capture after a long press times out. Drop
        // the rest of that stroke without turning a late mouse-up into a new tap.
        if expired && op != "down" {
            if op == "up" { expired = false }
            return
        }
        guard (op == "down") == (finger == nil) else {
            throw Failure.message("触控状态已变化，请重新按下。")
        }
        expired = false
        finger = CGPoint(x: x, y: y)
        if op == "up" {
            release()
            return
        }
        SPInputSend(client, x, y, op == "down" ? 0 : 1)
        timeout?.cancel()
        let end = DispatchWorkItem { [weak self] in self?.release(expired: true) }
        timeout = end
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: end)
    }
}

final class Frames: FrameSource {
    private let source: UnsafeMutableRawPointer
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
    private let maxPixels = 5_000_000
    // Bound each base64 frame in the host transport to 8 MiB.
    private let maxJPEGBytes = (8 * 1024 * 1024 - 1024) / 4 * 3
    private let maxFrameID = Int(Int32.max)
    private var frameID = 0
    private var previous: (width: Int, height: Int, angle: Int, jpeg: Data)?
    private var still: (id: UInt32, seed: UInt32, checkedAt: TimeInterval)?

    init(_ source: UnsafeMutableRawPointer) { self.source = source }
    deinit { SPSurfaceClose(source) }

    private func oriented(_ buffer: IOSurfaceRef, _ angle: Int) -> CIImage {
        let image = CIImage(ioSurface: buffer)
        switch angle {
        case 90: return image.oriented(.right)
        case 180: return image.oriented(.down)
        case 270: return image.oriented(.left)
        default: return image
        }
    }

    func capture(_ command: [String: Any]) throws -> [String: Any] {
        guard Set(command.keys).isSubset(of: ["op", "rotation"]),
              let buffer = SPSurfaceCopy(source) else {
            throw Failure.message("模拟器屏幕暂不可用。")
        }
        let image = oriented(buffer, try rotation(command))
        guard let png = context.pngRepresentation(of: image, format: .RGBA8, colorSpace: space) else {
            throw Failure.message("截屏编码失败。")
        }
        return try Frames.save(png, size: image.extent.size, prefix: "Simulator")
    }

    static func save(_ png: Data, size: CGSize, prefix: String) throws -> Object {
        let manager = FileManager.default
        let folder = manager.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/模拟器截屏", isDirectory: true)
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let file = folder.appendingPathComponent("\(prefix) \(date.string(from: Date())) \(UUID().uuidString.prefix(8)).png")
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            try png.write(to: file, options: .withoutOverwriting)
        } catch {
            throw Failure.message("截屏保存失败，请检查图片文件夹权限与剩余空间。")
        }
        return ["path": file.path, "width": Int(size.width), "height": Int(size.height)]
    }

    func next(_ command: [String: Any], touchAge: TimeInterval) throws -> [String: Any] {
        func integer(_ key: String, _ range: ClosedRange<Int>) throws -> Int {
            guard let n = command[key] as? NSNumber,
                  CFGetTypeID(n) != CFBooleanGetTypeID(), !CFNumberIsFloatType(n),
                  range.contains(n.intValue) else {
                throw Failure.message("画面尺寸或帧编号无效。")
            }
            return n.intValue
        }
        let since = command["since"] == nil ? nil : try integer("since", 0...maxFrameID)
        let angle = try rotation(command)
        let count = command.count - (command["rotation"] == nil ? 0 : 1)
        guard count == 1 || count == (since == nil ? 3 : 4) else {
            throw Failure.message("画面请求参数不匹配。")
        }
        let maxWidth = count == 1 ? 8192 : CGFloat(try integer("width", 1...8192))
        let maxHeight = count == 1 ? 8192 : CGFloat(try integer("height", 1...8192))
        guard let buffer = SPSurfaceCopy(source) else { throw Failure.message("模拟器屏幕暂不可用。") }
        let sideways = angle == 90 || angle == 270
        let w = CGFloat(sideways ? IOSurfaceGetHeight(buffer) : IOSurfaceGetWidth(buffer))
        let h = CGFloat(sideways ? IOSurfaceGetWidth(buffer) : IOSurfaceGetHeight(buffer))
        guard w > 0, h > 0 else { throw Failure.message("无效的屏幕尺寸。") }
        let scale = min(1, maxWidth / w, maxHeight / h, sqrt(CGFloat(maxPixels) / (w * h)))
        let width = max(1, Int((w * scale).rounded()))
        let height = min(maxPixels / width, max(1, Int((h * scale).rounded())))
        let acknowledged = since == frameID && frameID != 0 && previous?.width == width &&
            previous?.height == height && previous?.angle == angle
        let unchanged: [String: Any] = ["unchanged": true, "width": width, "height": height, "frameID": frameID]
        // Only trust a stable seed briefly after two byte-identical frames.
        // Skipped frames never extend this deadline.
        let now = ProcessInfo.processInfo.systemUptime
        let id = IOSurfaceGetID(buffer), seed = IOSurfaceGetSeed(buffer)
        if acknowledged, touchAge >= 0.35, let stable = still,
           stable.id == id, stable.seed == seed, now - stable.checkedAt < 0.1 {
            return unchanged
        }
        still = nil
        var image = oriented(buffer, angle)
        if scale < 1 {
            let transform = CGAffineTransform(scaleX: CGFloat(width) / w, y: CGFloat(height) / h)
            image = image.transformed(by: transform, highQualityDownsample: true)
                .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let preferred = since != nil && touchAge < 0.1 ? 0.85 : 0.94
        for level in [preferred, 0.82, 0.65] {
            guard let jpeg = context.jpegRepresentation(of: image, colorSpace: space, options: [quality: level]) else {
                throw Failure.message("模拟器画面编码失败。")
            }
            if jpeg.count <= maxJPEGBytes {
                if acknowledged, previous?.jpeg == jpeg {
                    if touchAge >= 0.35 { still = (id, seed, now) }
                    return unchanged
                }
                var response: [String: Any] = ["width": width, "height": height, "jpeg": jpeg.base64EncodedString()]
                if since != nil {
                    frameID = frameID == maxFrameID ? 1 : frameID + 1
                    previous = (width, height, angle, jpeg)
                    response["frameID"] = frameID
                } else {
                    previous = nil
                }
                return response
            }
        }
        throw Failure.message("模拟器画面过大，请缩小侧栏。")
    }
}
