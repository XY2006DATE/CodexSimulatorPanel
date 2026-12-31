import Foundation
import CoreImage

// A physical device must be chosen by hardware UDID. Never feed a CoreDevice
// identifier (also a UUID), a name, or an automatic simulator choice to it.
enum Physical {
    static let pattern = "(?:[0-9a-fA-F]{8}-[0-9a-fA-F]{16}|[0-9a-fA-F]{40})"

    static func valid(_ uid: String) -> Bool {
        uid.range(of: "^" + pattern + "$", options: .regularExpression) == uid.startIndex..<uid.endIndex
    }

    static func list() throws -> [Object] {
        let data = try PanelCommand.run("/usr/bin/xcrun", ["devicectl", "list", "devices", "-t", "5", "-j", "-"],
                                        timeout: 7, capture: true, error: "无法读取 Xcode 真机列表。")
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> [Object] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? Object,
              let result = root["result"] as? Object, let devices = result["devices"] as? [Object] else {
            throw Failure.message("真机列表格式无效。")
        }
        return devices.compactMap { row -> Object? in
            let fields = row["properties"] as? Object
            let old = row["deviceProperties"] as? Object
            let state = fields?["state"] as? Object ?? old
            let software = fields?["software"] as? Object ?? old
            let version = software?["osVersionNumber"]
            let os = (version as? Object)?["stringValue"] as? String ?? version as? String ?? ""
            guard let hardware = (fields?["hardware"] ?? row["hardwareProperties"]) as? Object,
                  (hardware["fidelity"] ?? hardware["reality"]) as? String == "physical",
                  ["iOS", "iPadOS"].contains(hardware["platform"] as? String ?? ""),
                  let connection = (fields?["connection"] ?? row["connectionProperties"]) as? Object,
                  connection["pairingState"] as? String == "paired",
                  (connection["state"] ?? connection["tunnelState"]) as? String != "unavailable",
                  let uid = hardware["udid"] as? String, valid(uid) else { return nil }
            let mode = state?["developerModeStatus"]
            let disabled = mode as? String == "disabled" || (mode as? Object)?["disabled"] != nil
            return ["udid": uid, "kind": "physical", "os": "iOS " + os,
                    "name": state?["name"] as? String ?? "iOS 设备",
                    "model": hardware["marketingName"] as? String ?? "",
                    "transport": connection["transportType"] as? String ?? "unknown",
                    "state": disabled ? "DeveloperModeDisabled" : "Paired"]
        }
    }

    static func target(_ uid: String) throws -> Object {
        guard valid(uid), let device = try list().first(where: {
            ($0["udid"] as? String)?.lowercased() == uid.lowercased()
        }) else { throw Failure.message("未找到指定真机，请连接、解锁并信任这台 Mac。") }
        guard device["state"] as? String == "Paired" else { throw Failure.message("请先在手机上开启开发者模式。") }
        return device
    }

    static func awaitConnection(_ uid: String) throws {
        let deadline = uptime + 5
        repeat {
            let data = try? PanelCommand.run("/usr/bin/xcrun", ["devicectl", "device", "info", "lockState",
                "-d", uid, "-t", "5", "-j", "-"], timeout: 6, capture: true, error: "真机暂不可用。")
            if let data, let root = try? JSONSerialization.jsonObject(with: data) as? Object,
               let result = root["result"] as? Object {
                if result["passcodeRequired"] as? Bool == true { throw Failure.message("请先解锁手机。") }
                return
            }
            Thread.sleep(forTimeInterval: 0.25)
        } while uptime < deadline
        throw Failure.message("真机暂不可用，请检查 USB 连接和开发者模式。")
    }

    static func launch(_ uid: String, _ bundle: String) throws {
        guard valid(uid) else { throw Failure.message("真机标识无效。") }
        // Opening the USB screen may briefly re-enumerate the phone. Wait
        // for CoreDevice before launching, never repeat the launch itself.
        try awaitConnection(uid)
        try PanelCommand.run("/usr/bin/xcrun", ["devicectl", "device", "process", "launch", "-d", uid, "-t", "12", bundle],
                             timeout: 14, error: "真机启动失败，请解锁并确认已安装目标应用。")
    }
}

// UI tests run on the selected physical destination through Xcode, never
// through the simulator's HID client.
final class MirrorInput: TouchInput {
    var timeSinceTouch: TimeInterval { .infinity }
    var isTouching: Bool { false }
    func handle(_ op: String, _ command: Object) throws {
        if op != "cancel" { throw Failure.message("真机不支持模拟器按键，请使用 USB 鼠标控制。") }
    }
    func close() {}
}

final class MirrorFrames: FrameSource {
    private let uid: String
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private var previous: Data?
    private var frameID = 0

    private let wired: Bool
    private var video: USBVideo?
    private var lastVideo: (serial: Int, width: Int, height: Int)?
    private var retryAt: TimeInterval = 0

    init(_ uid: String, wired: Bool) {
        self.uid = uid
        self.wired = wired
    }

    func pause() {
        video?.stop()
        video = nil
        lastVideo = nil
        previous = nil
        retryAt = 0
    }

    private func screenshot() throws -> Data {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: folder) }
        let file = folder.appendingPathComponent("screen.png")
        try PanelCommand.run("/usr/bin/xcrun", ["devicectl", "device", "capture", "screenshot", "-d", uid,
                             "--destination", file.path, "-t", "6"], timeout: 8,
                             error: "真机取图失败。请解锁并检查连接、开发者模式和 Xcode 的真机截屏支持。")
        return try Data(contentsOf: file)
    }

    func capture(_ command: Object) throws -> Object {
        let png = try screenshot()
        guard let image = CIImage(data: png) else { throw Failure.message("无法读取真机画面。") }
        return try Frames.save(png, size: image.extent.size, prefix: "Device")
    }

    func next(_ command: Object, touchAge: TimeInterval) throws -> Object {
        let original: CIImage
        let preview = command["since"] != nil || command["width"] != nil
        if wired && preview && video == nil && uptime > retryAt { video = USBVideo.start(uid) }
        var serial: Int?
        if let (pixels, number) = video?.latest(after: preview ? lastVideo?.serial : nil) {
            original = CIImage(cvPixelBuffer: pixels)
            serial = number
        } else {
            if preview && wired {
                if video != nil { pause() }
                if uptime >= retryAt { retryAt = uptime + 15 }
            }
            guard let shot = CIImage(data: try screenshot(), options: [.applyOrientationProperty: true]) else {
                throw Failure.message("真机画面不可用。")
            }
            original = shot
        }
        let w = original.extent.width, h = original.extent.height
        guard w > 0, h > 0 else { throw Failure.message("真机画面无效。") }
        let scale = min(1, CGFloat(command["width"] as? Int ?? 8192) / w,
                        CGFloat(command["height"] as? Int ?? 8192) / h, sqrt(5_000_000 / (w * h)))
        let width = max(1, Int((w * scale).rounded())), height = max(1, Int((h * scale).rounded()))
        let mode = serial == nil ? "snapshot" : "usb"
        let unchanged: Object = ["width": width, "height": height, "frameID": frameID, "unchanged": true, "stream": mode]
        if let serial, let last = lastVideo, serial == last.serial, last.width == width, last.height == height,
           command["since"] as? Int == frameID { return unchanged }
        let image = original.transformed(by: CGAffineTransform(scaleX: CGFloat(width) / w, y: CGFloat(height) / h),
                                         highQualityDownsample: true)
            .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        guard let jpeg = context.jpegRepresentation(of: image, colorSpace: space, options: [quality: serial != nil && preview ? 0.81 : 0.90]),
              jpeg.count < 6_290_000 else { throw Failure.message("真机画面编码失败。") }
        lastVideo = serial.map { ($0, width, height) }
        if command["since"] as? Int == frameID, previous == jpeg { return unchanged }
        frameID = frameID == Int(Int32.max) ? 1 : frameID + 1
        previous = jpeg
        return ["width": width, "height": height, "frameID": frameID, "jpeg": jpeg.base64EncodedString(), "stream": mode]
    }
}

// One bounded XCUITest plan, addressed to a single app and device. The
// generated project and XCTest attachments live only for the duration of the run.
final class DeviceTest {
    let id = UUID().uuidString
    private let start = uptime
    private let total: Int
    private let lock = NSLock()
    private var current = 0
    private var stopped = false
    private var reason: String?
    private var tail = Data()

    init(total: Int) { self.total = total }

    func cancel() { lock.withLock { stopped = true } }
    var cancelled: Bool { lock.withLock { stopped } }
    var progress: Object {
        lock.withLock { ["id": id, "step": current, "total": total, "seconds": Int(uptime - start)] }
    }

    // Only accept complete, run-specific markers. Xcode output can contain
    // app logs and screen text. Do not forward it or use it to infer success.
    func consume(_ bytes: Data) {
        tail.append(bytes)
        let prefix = "PanelCheck/\(id)/"
        while let newline = tail.firstIndex(of: 10) {
            let line = tail[..<newline]
            defer { tail.removeSubrange(...newline) }
            guard line.starts(with: prefix.utf8), line.count < 100 else { continue }
            let fields = String(decoding: line.dropFirst(prefix.utf8.count), as: UTF8.self)
                .trimmingCharacters(in: .newlines).split(separator: "/")
            guard fields.count == 2, let index = Int(fields[0]), (0...total).contains(index) else { continue }
            lock.withLock {
                guard !stopped else { return }
                switch fields[1] {
                case "start" where index == current + 1: current = index
                case "background" where index == current: reason = "目标应用不在前台"
                case "ambiguous" where index == current: reason = "匹配到多个控件，已跳过点击"
                case "missing" where index == current: reason = "等待控件出现超时"
                case "blocked" where index == current: reason = "等待控件可点击超时"
                default: break
                }
            }
        }
        if tail.count > 1024 { tail.removeAll() }
    }

    var failureDetail: String? {
        lock.withLock {
            if current == 0 { return reason }
            return "第 \(current)/\(total) 步" + (reason.map { "，" + $0 } ?? "未通过")
        }
    }

    static func passed(_ data: Data, uid: String) throws -> Bool {
        guard let summary = try JSONSerialization.jsonObject(with: data) as? Object,
              summary["result"] as? String == "Passed",
              summary["totalTestCount"] as? Int == 1, summary["passedTests"] as? Int == 1,
              let runs = summary["devicesAndConfigurations"] as? [Object], runs.count == 1,
              let device = runs.first?["device"] as? Object,
              let tested = device["deviceId"] as? String else { return false }
        return tested.lowercased() == uid.lowercased()
    }

    func run(_ uid: String, _ args: Object) throws -> Object {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        guard let steps = args["steps"] as? [Object], let bundle = args["bundle_id"] as? String,
              Physical.valid(uid) else { throw Failure.message("测试参数无效。") }
        try Physical.awaitConnection(uid)
        guard !cancelled else { throw Failure.message("真机测试已取消。") }
        let plan: Object = ["id": id, "steps": steps, "bundle_id": bundle]
        try JSONSerialization.data(withJSONObject: plan).write(to: dir.appendingPathComponent("plan.json"))
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/bash")
        child.arguments = ["scripts/uitest/run.sh", uid, dir.path]
        child.standardInput = FileHandle.nullDevice
        // Separate file offsets let us tail output without blocking the
        // cancellation loop or leaving a named log on disk.
        let log = dir.appendingPathComponent("output")
        try Data().write(to: log)
        let writer = try FileHandle(forWritingTo: log), reader = try FileHandle(forReadingFrom: log)
        try fm.removeItem(at: log)
        defer { try? writer.close(); try? reader.close() }
        child.standardOutput = writer
        child.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        child.terminationHandler = { _ in done.signal() }
        try child.run()
        while true {
            let finished = done.wait(timeout: .now() + 0.1) == .success
            while let bytes = try? reader.read(upToCount: 65536), !bytes.isEmpty {
                consume(bytes)
                if bytes.count < 65536 || cancelled || uptime - start > 110 { break }
            }
            if cancelled || uptime - start > 110 {
                if child.isRunning { child.terminate() }
                if !finished, done.wait(timeout: .now() + 3) == .timedOut, child.isRunning {
                    kill(child.processIdentifier, SIGKILL)
                    _ = done.wait(timeout: .now() + 1)
                }
                throw Failure.message(cancelled ? "已请求停止真机测试，请核对当前画面。" : "真机测试超时，请核对当前画面。")
            }
            if finished { break }
        }
        guard child.terminationStatus == 0 else {
            if child.terminationStatus == 2 { throw Failure.message("请安装 XcodeGen 后重试真机测试。") }
            if child.terminationStatus == 3 { throw Failure.message("请在 Xcode 配置可用于该设备的通配开发描述文件。") }
            if let detail = failureDetail { throw Failure.message("真机测试\(detail)。请核对画面，避免重复操作。") }
            // Report only the plan index. XCTest activity details can contain
            // private screen text, app logs and device identifiers.
            if let data = try? PanelCommand.run("/usr/bin/xcrun", ["xcresulttool", "get", "test-results", "activities",
                    "--path", dir.appendingPathComponent("result.xcresult").path,
                    "--test-id", "PanelCheck/testSelectedApp()"], timeout: 6, capture: true, error: "无法读取测试步骤。"),
               let result = try? JSONSerialization.jsonObject(with: data) as? Object,
               let runs = result["testRuns"] as? [Object], let activities = runs.last?["activities"] as? [Object],
               let title = activities.compactMap({ $0["title"] as? String }).last(where: { $0.hasPrefix("Step ") }),
               let index = Int(title.split(separator: " ").dropFirst().first ?? ""), steps.indices.contains(index - 1) {
                throw Failure.message("真机测试未通过，最后执行到第 \(index) 步。请检查当前画面，避免重复操作。")
            }
            throw Failure.message("真机测试未通过。请检查手机解锁、签名、应用安装和预期控件。")
        }
        let summary = try PanelCommand.run("/usr/bin/xcrun", ["xcresulttool", "get", "test-results", "summary",
                                        "--path", dir.appendingPathComponent("result.xcresult").path],
                                        timeout: 8, capture: true, error: "无法读取真机测试报告。")
        guard try Self.passed(summary, uid: uid) else { throw Failure.message("未能确认指定设备上的测试结果。") }
        return ["udid": uid, "action": "test", "bundle_id": bundle,
                "stepsPassed": steps.count, "result": "Passed", "elapsedSeconds": Int(uptime - start)]
    }
}
