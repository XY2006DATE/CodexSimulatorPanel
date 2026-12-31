import Foundation
import CoreImage

// Small subset of Android SDK emulator/lib/emulator_controller.proto.
// Give input and one-shot screenshots independent reusable HTTP/2 connections.
struct AndroidRPC {
    private let port: Int32
    private let token: String
    private let input, snapshot: SPAndroidChannel

    private init?(port: Int32, token: String) {
        guard let input = SPAndroidChannel(port: port, token: token),
              let snapshot = SPAndroidChannel(port: port, token: token) else { return nil }
        self.port = port
        self.token = token
        self.input = input
        self.snapshot = snapshot
    }

    static func find(_ target: Android.Target) -> AndroidRPC? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        for folder in ["Library/Caches/TemporaryItems/avd/running", ".android/avd/running"] {
            let directory = home.appendingPathComponent(folder)
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "ini" && file.lastPathComponent.hasPrefix("pid_") {
                let info = Android.config(file.path)
                guard let serial = info["port.serial"], "emulator-" + serial == target.serial,
                      info["avd.id"] == target.name, let port = Int32(info["grpc.port"] ?? ""),
                      let token = info["grpc.token"], !token.isEmpty else { continue }
                if let rpc = AndroidRPC(port: port, token: token), rpc.image(120, 240) != nil { return rpc }
            }
        }
        return nil
    }

    private static func number(_ value: Int) -> [UInt8] {
        var n = value, bytes = [UInt8]()
        while n >= 128 { bytes.append(UInt8(n & 127) | 128); n >>= 7 }
        bytes.append(UInt8(n))
        return bytes
    }

    private func call(_ bytes: [UInt8], touch: Bool) -> Data? {
        // Both requests fit in a one-byte length. Responses can be much larger.
        let request = Data([0, 0, 0, 0, UInt8(bytes.count)] + bytes)
        guard let data = (touch ? input : snapshot).call(request, touch: touch), data.count >= 5, data[0] == 0,
              data[1..<5].reduce(0, { $0 * 256 + Int($1) }) == data.count - 5 else { return nil }
        return data.dropFirst(5)
    }

    func touch(_ x: Int, _ y: Int, down: Bool) -> Bool {
        var point: [UInt8] = [8]
        point += Self.number(x)
        point += [16] + Self.number(y)
        point += [24, 1, 32, down ? 1 : 0]
        return call([10, UInt8(point.count)] + point, touch: true)?.isEmpty == true
    }

    private struct Fields {
        var ints: [Int: Int] = [:]
        var bytes: [Int: Data] = [:]
        init?(_ data: Data) {
            var i = data.startIndex
            func next() -> Int? {
                var result = 0
                for shift in stride(from: 0, to: 63, by: 7) where i < data.endIndex {
                    let b = data[i]
                    i += 1
                    result |= Int(b & 127) << shift
                    if b < 128 { return result }
                }
                return nil
            }
            var count = 0
            while i < data.endIndex {
                count += 1
                guard count <= 64, let key = next(), key >= 8 else { return nil }
                let field = key >> 3
                switch key & 7 {
                case 0:
                    guard let value = next() else { return nil }
                    ints[field] = value
                case 2:
                    guard let n = next(), n <= data.endIndex - i else { return nil }
                    bytes[field] = data[i..<(i + n)]
                    i += n
                case 1: i += 8
                case 5: i += 4
                default: return nil
                }
            }
            if i != data.endIndex { return nil }
        }
    }

    static func decode(_ data: Data) -> (CIImage, Int)? {
        guard let fields = Fields(data), let format = fields.bytes[1].flatMap(Fields.init),
              format.ints[1] == 1, let w = format.ints[3], let h = format.ints[4],
              (1...16384).contains(w), (1...16384).contains(h),
              let pixels = fields.bytes[4], pixels.count == w * h * 4 else { return nil }
        let rotation = format.bytes[2].flatMap(Fields.init)?.ints[1] ?? 0
        guard (0...3).contains(rotation) else { return nil }
        let image = CIImage(bitmapData: pixels, bytesPerRow: w * 4, size: CGSize(width: w, height: h),
                            format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return (image, (4 - rotation) % 4 * 90)
    }

    private func imageRequest(_ width: Int, _ height: Int) -> [UInt8] {
        var request: [UInt8] = [8, 1, 24]
        request += Self.number(width)
        request += [32] + Self.number(height)
        return request
    }

    func image(_ width: Int, _ height: Int) -> (CIImage, Int)? {
        call(imageRequest(width, height), touch: false).flatMap(Self.decode)
    }

    func subscribe(_ width: Int, _ height: Int) -> AndroidFeed? {
        guard let channel = SPAndroidChannel(port: port, token: token) else { return nil }
        let bytes = imageRequest(width, height)
        let request = Data([0, 0, 0, 0, UInt8(bytes.count)] + bytes)
        let feed = AndroidFeed(width: width, height: height)
        DispatchQueue.global(qos: .userInitiated).async {
            channel.stream(request, receive: feed.offer, continueWhile: feed.active)
            feed.stop()
        }
        return feed
    }
}

// One mailbox per subscription. The reader drains HTTP/2 independently of
// JPEG encoding. A slow or hidden sidebar never accumulates old images.
final class AndroidFeed {
    let width, height: Int
    private let condition = NSCondition()
    private var newest: Data?
    private var stopped = false
    private var lastRequest = uptime

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    func offer(_ message: Data) {
        condition.lock()
        defer { condition.unlock() }
        if stopped { return }
        newest = message
        condition.signal()
    }

    func active() -> Bool {
        condition.lock()
        defer { condition.unlock() }
        return !stopped && uptime - lastRequest < 3
    }

    func stop() {
        condition.lock()
        stopped = true
        newest = nil
        condition.broadcast()
        condition.unlock()
    }

    func take(timeout: TimeInterval) -> Data? {
        condition.lock()
        defer { condition.unlock() }
        lastRequest = uptime
        let deadline = Date(timeIntervalSinceNow: timeout)
        while newest == nil && !stopped && timeout > 0 {
            if !condition.wait(until: deadline) { break }
        }
        defer { newest = nil }
        return newest
    }
}

final class AndroidFrames: FrameSource {
    let device: AndroidDevice
    let rpc: AndroidRPC?
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private var feed: AndroidFeed?
    private var retryAt: TimeInterval = 0
    private var lastImageAt: TimeInterval = 0
    private var cached: Object?
    private var previous: Data?
    private var previousAngle: Int?
    private var frameID = 0
    init(device: AndroidDevice, rpc: AndroidRPC?) { self.device = device; self.rpc = rpc }

    func pause() {
        feed?.stop()
        feed = nil
        cached = nil
        previous = nil
        previousAngle = nil
        retryAt = 0
    }

    deinit { feed?.stop() }

    private func snapshot() throws -> (Data, CIImage) {
        let png = try device.sdk.command(device.sdk.adb, ["-t", device.target.transport, "exec-out", "screencap", "-p"], 6)
        guard let image = CIImage(data: png) else { throw Failure.message("无法读取 Android 画面。") }
        return (png, image)
    }

    func capture(_ command: Object) throws -> Object {
        let (png, image) = try snapshot()
        return try Frames.save(png, size: image.extent.size, prefix: "Android")
    }

    func next(_ command: Object, touchAge: TimeInterval) throws -> Object {
        let width = command["width"] as? Int ?? 8192, height = command["height"] as? Int ?? 8192
        let preview = command["width"] != nil
        let since = command["since"] as? Int
        let angleHint = command["rotation"] as? Int ?? 0
        let image: CIImage, angle: Int, stream: String
        var frame: (CIImage, Int)?
        var streaming = false
        if preview, let rpc, uptime >= retryAt {
            if feed?.width != width || feed?.height != height {
                pause()
                feed = rpc.subscribe(width, height)
            }
            if let feed {
                // Wait for a change when idle. A new frame wakes this request
                // immediately, including when the user starts a gesture.
                let acknowledged = since == frameID && cached?["rotation"] as? Int == angleHint
                let timeout = cached == nil ? 0.8 : acknowledged ? (uptime - lastImageAt > 0.2 ? 0.08 : 0.012) : 0
                if let message = feed.take(timeout: timeout) {
                    frame = AndroidRPC.decode(message)
                    streaming = frame != nil
                } else if acknowledged, feed.active(), let cached {
                    return cached
                } else if cached != nil && feed.active() {
                    frame = rpc.image(width, height)
                    streaming = frame != nil
                }
                if !streaming {
                    pause()
                    retryAt = uptime + 15
                }
            }
        }
        if let pixels = frame ?? rpc?.image(width, height) {
            (image, angle) = pixels
            stream = "grpc"
        } else {
            image = try snapshot().1
            angle = (try? device.orientation()) ?? angleHint
            stream = "adb"
        }
        let size = image.extent.size
        let scale = min(1, CGFloat(width) / size.width, CGFloat(height) / size.height,
                        sqrt(5_000_000 / (size.width * size.height)))
        let w = max(1, Int((size.width * scale).rounded())), h = max(1, Int((size.height * scale).rounded()))
        let resized = image.transformed(by: CGAffineTransform(scaleX: CGFloat(w) / size.width, y: CGFloat(h) / size.height))
            .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        guard let jpeg = context.jpegRepresentation(of: resized, colorSpace: space, options: [quality: command["width"] == nil ? 0.92 : 0.82]),
              jpeg.count < 6_290_000 else { throw Failure.message("Android 画面编码失败。") }
        var result: Object = ["width": w, "height": h, "stream": stream, "rotation": angle]
        if stream == "adb" {
            result["nativeWidth"] = Int(size.width)
            result["nativeHeight"] = Int(size.height)
        }
        // A tool screenshot must not consume a preview update, resize the
        // subscription or invalidate the frame id already held by the canvas.
        if !preview {
            result["jpeg"] = jpeg.base64EncodedString()
            return result
        }
        result["streaming"] = streaming
        if since == frameID, previous == jpeg, previousAngle == angle {
            result["unchanged"] = true
        } else {
            frameID = frameID == Int(Int32.max) ? 1 : frameID + 1
            previous = jpeg
            previousAngle = angle
            result["jpeg"] = jpeg.base64EncodedString()
        }
        result["frameID"] = frameID
        if streaming {
            lastImageAt = uptime
            cached = ["unchanged": true, "stream": stream, "streaming": true, "rotation": angle,
                      "width": w, "height": h, "frameID": frameID]
        }
        return result
    }
}

// Input admission runs on the session queue. The network and ADB work never
// runs there. The caller receives the result after the queued input completes.
final class AndroidInput: TouchInput {
    let device: AndroidDevice
    private let endpoint: AndroidRPC?
    var rpc: AndroidRPC? { adbSize == nil ? endpoint : nil }
    private let size: (Int, Int)
    private let worker = DispatchQueue(label: "panel.android.input", qos: .userInitiated)
    private var error: Error?
    private var finger: (x: Int, y: Int, time: Double)?
    private var expiry: DispatchWorkItem?
    var adbSize: (Int, Int)?
    var isTouching: Bool { finger != nil }
    var timeSinceTouch: TimeInterval { isTouching ? 0 : .infinity }

    init(device: AndroidDevice, size: (Int, Int), rpc: AndroidRPC?) {
        self.device = device
        self.size = size
        self.endpoint = rpc
    }

    private func enqueue(_ send: @escaping () throws -> Void) {
        worker.async {
            do { try send() } catch { self.error = error }
        }
    }
    func finish(_ value: Object, done: @escaping Callback) {
        worker.async {
            let result = self.error.map { toolError($0.localizedDescription) } ?? value
            self.error = nil
            DispatchQueue.main.async { done(result) }
        }
    }

    func handle(_ op: String, _ command: Object) throws {
        if op == "home" || op == "button" {
            let keys = ["home": "HOME", "back": "BACK", "recents": "APP_SWITCH", "volumeUp": "VOLUME_UP",
                        "volumeDown": "VOLUME_DOWN", "lock": "POWER"]
            guard let key = keys[command["button"] as? String ?? op] else { throw Failure.message("无效的 Android 按键。") }
            enqueue { try self.device.shell(["input", "keyevent", "KEYCODE_" + key]) }
            return
        }
        expiry?.cancel()
        let start = finger
        if op == "cancel" {
            finger = nil
            if let start, let rpc { enqueue { _ = rpc.touch(start.x, start.y, down: false) } }
            return
        }
        guard let x = command["x"] as? Double, let y = command["y"] as? Double,
              (0...1).contains(x), (0...1).contains(y), ["down","move","up"].contains(op) else {
            throw Failure.message("Android 触点无效。")
        }
        if op != "down" && start == nil { return }
        let (width, height) = adbSize ?? size
        let px = Int((x * Double(width - 1)).rounded()), py = Int((y * Double(height - 1)).rounded())
        if op == "up" { finger = nil }
        else {
            if op == "down" || rpc != nil { finger = (px, py, uptime) }
            let timeout = DispatchWorkItem { [weak self] in self?.close() }
            expiry = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: timeout)
        }
        if let rpc {
            enqueue {
                guard rpc.touch(px, py, down: op != "up") else { throw Failure.message("Android 触控中断，请重新连接。") }
            }
        } else if op == "up", let start {
            let ms = min(3000, Int((uptime - start.time) * 1000))
            let tap = abs(px - start.x) + abs(py - start.y) < 5 && ms < 400
            let args = tap ? ["tap", String(px), String(py)] :
                ["swipe", String(start.x), String(start.y), String(px), String(py), String(max(70, ms))]
            enqueue { try self.device.shell(["input"] + args) }
        }
    }
    func close() { try? handle("cancel", [:]) }
}
