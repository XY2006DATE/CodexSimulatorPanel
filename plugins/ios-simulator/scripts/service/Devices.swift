import Foundation
import Darwin

/// Used on a worker queue for device management and the optional window build.
/// The console streams belong to MCP, so no subprocess may inherit them.
enum PanelCommand {
    @discardableResult
    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval,
                    capture: Bool = false, error: String) throws -> Data {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: path)
        child.arguments = arguments
        child.standardInput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        // An unlinked file avoids pipe capacity limits and waiting for EOF
        // from a grandchild when the command times out.
        let output: FileHandle?
        if capture {
            var name = Array(FileManager.default.temporaryDirectory.appendingPathComponent("sim.XXXXXX").path.utf8CString)
            let fd = mkstemp(&name)
            guard fd >= 0 else { throw Failure.message(error) }
            unlink(name)
            output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        } else {
            output = nil
        }
        defer { try? output?.close() }
        child.standardOutput = output ?? FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        child.terminationHandler = { _ in done.signal() }
        do { try child.run() } catch { throw Failure.message("无法运行模拟器工具，请检查 Xcode。") }
        guard done.wait(timeout: .now() + timeout) == .success else {
            if child.isRunning { child.terminate() }
            if done.wait(timeout: .now() + 1) == .timedOut, child.isRunning { kill(child.processIdentifier, SIGKILL) }
            throw Failure.message("模拟器操作超时，请检查设备状态。")
        }
        guard child.terminationStatus == 0 else { throw Failure.message(error) }
        guard let output else { return Data() }
        try output.seek(toOffset: 0)
        return try output.readToEnd() ?? Data()
    }
}

enum Devices {
    static func list() throws -> [Object] { try Simctl().list() }

    static func target(_ udid: String?) throws -> Object {
        try Simctl().target(udid, previous: udid == nil ? ExternalWindow.lastDevice() : nil)
    }

    static func boot(_ device: Object) throws { try Simctl().boot(device) }
    static func shutdown(_ udid: String) throws { try Simctl().shutdown(udid) }

    static func launch(_ udid: String, _ bundle: String) throws {
        guard UUID(uuidString: udid) != nil else { throw Failure.message("指定的模拟器无效。") }
        try PanelCommand.run("/usr/bin/xcrun", ["simctl", "launch", udid, bundle], timeout: 20,
                             error: "模拟器未能启动目标应用，请确认已安装。")
    }
}

/// Inject the simctl command boundary so selection and power operations can be
/// exercised offline without starting or stopping a developer's devices.
struct Simctl {
    typealias Command = ([String], TimeInterval) throws -> Data
    let command: Command

    init(command: @escaping Command = { args, timeout in
        try PanelCommand.run("/usr/bin/xcrun", ["simctl"] + args, timeout: timeout,
                             capture: args.first == "list", error: "模拟器操作失败，请检查 Xcode 和设备状态。")
    }) {
        self.command = command
    }

    func list() throws -> [Object] {
        let data = try command(["list", "devices", "available", "-j"], 10)
        guard let root = try JSONSerialization.jsonObject(with: data) as? Object,
              let devices = root["devices"] as? [String: [Object]] else {
            throw Failure.message("模拟器设备列表格式无效。")
        }
        var result = [Object]()
        for (runtime, rows) in devices {
            guard let suffix = runtime.components(separatedBy: ".iOS-").dropFirst().first else { continue }
            let parts = suffix.split(separator: "-").prefix { Int($0) != nil }
            guard !parts.isEmpty else { continue }
            for row in rows {
                guard row["isAvailable"] as? Bool != false,
                      let state = row["state"] as? String, ["Shutdown", "Booted", "Booting"].contains(state),
                      let id = row["udid"] as? String, UUID(uuidString: id) != nil,
                      let name = row["name"] as? String else { continue }
                result.append(["kind": "simulator", "udid": id, "name": name, "os": "iOS " + parts.joined(separator: "."), "state": state])
            }
        }
        return result
    }

    func target(_ id: String?, previous: String? = nil) throws -> Object {
        let devices = try list()
        if let id {
            guard let match = devices.first(where: { ($0["udid"] as? String)?.lowercased() == id.lowercased() }) else {
                throw Failure.message("找不到指定的 iOS 模拟器，请重新获取设备列表。")
            }
            return match
        }
        let active = devices.filter { $0["state"] as? String != "Shutdown" }
        if active.count == 1 { return active[0] }
        let candidates = active.isEmpty ? devices : active
        if let previous, let match = candidates.first(where: { $0["udid"] as? String == previous }) { return match }
        guard active.isEmpty else { throw Failure.message("多台设备正在运行，请指定要连接的模拟器。") }
        // Prefer default iPhones, then newer runtimes. Numeric comparison
        // keeps iOS 26.10 above 26.9 without converting versions to decimals.
        func precedes(_ a: Object, _ b: Object) -> Bool {
            let left = a["name"] as? String ?? "", right = b["name"] as? String ?? ""
            if left.hasPrefix("iPhone ") != right.hasPrefix("iPhone ") { return right.hasPrefix("iPhone ") }
            let version = (a["os"] as? String ?? "").compare(b["os"] as? String ?? "", options: .numeric)
            if version != .orderedSame { return version == .orderedAscending }
            return (left, a["udid"] as? String ?? "") < (right, b["udid"] as? String ?? "")
        }
        guard let best = devices.max(by: precedes) else {
            throw Failure.message("没有可用的 iOS 模拟器，请先在 Xcode 安装运行时。")
        }
        return best
    }

    func boot(_ device: Object) throws {
        guard let id = device["udid"] as? String, UUID(uuidString: id) != nil else {
            throw Failure.message("指定的模拟器无效。")
        }
        if device["state"] as? String == "Booted" { return }
        _ = try command(["bootstatus", id, "-b"], 95)
        guard try target(id)["state"] as? String == "Booted" else {
            throw Failure.message("模拟器启动未完成，请稍后重试。")
        }
    }

    func shutdown(_ udid: String) throws {
        guard UUID(uuidString: udid) != nil else { throw Failure.message("请指定要关闭的模拟器。") }
        let device = try target(udid)
        if device["state"] as? String == "Shutdown" { return }
        guard let id = device["udid"] as? String else { throw Failure.message("找不到要关闭的模拟器。") }
        let sent = (try? command(["shutdown", id], 20)) != nil
        // Intermediate states are filtered out by list(). A successful command
        // or a temporarily missing device alone does not confirm power-off.
        let deadline = DispatchTime.now() + 5
        repeat {
            if try list().contains(where: { $0["udid"] as? String == id && $0["state"] as? String == "Shutdown" }) { return }
            if !sent { break }
            Thread.sleep(forTimeInterval: 0.15)
        } while DispatchTime.now() < deadline
        throw Failure.message("无法确认模拟器关机状态。")
    }
}

// The framebuffer remains in portrait coordinates. Query the physical angle,
// including in apps that only support portrait, away from the HID queue.
extension Devices {
    static func orientation(_ uid: String, set angle: Int? = nil) throws -> Int {
        let names = ["portrait", "landscapeRight", "portraitUpsideDown", "landscapeLeft"]
        let failure = Failure.message("当前模拟器不支持旋转。")
        guard UUID(uuidString: uid) != nil else { throw failure }
        var args = ["devicectl", "device", "orientation", angle == nil ? "get" : "set",
                    "--device", uid, "--timeout", "5", "--json-output", "-"]
        if let angle {
            guard [0, 90, 180, 270].contains(angle) else { throw failure }
            args.append(names[angle / 90])
        }
        let data = try PanelCommand.run("/usr/bin/xcrun", args, timeout: 7, capture: true,
                                        error: "无法读取或设定设备方向。")
        guard let json = try JSONSerialization.jsonObject(with: data) as? Object,
              let result = json["result"] as? Object,
              let name = (result["deviceOrientationNonFlat"] ?? result["deviceOrientation"]) as? String,
              let turns = names.firstIndex(of: name) else { throw failure }
        return turns * 90
    }

    static func rotate(_ uid: String, _ angle: Int) throws {
        guard try orientation(uid, set: angle) == angle else { throw Failure.message("无法切换设备方向。") }
    }
}
