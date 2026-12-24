import Foundation
import Darwin

/// The AppKit helper is opt-in. No build, launch or device boot on discovery.
enum ExternalWindow {
    private static let cache = WindowCache(root: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Caches/CodexSimulatorPanel", isDirectory: true))

    static func lastDevice() -> String? {
        guard let run = try? cache.current(), let status = try? cache.readStatus(run),
              let state = status["state"] as? String, ["stopped", "docked"].contains(state) else { return nil }
        return status["udid"] as? String
    }

    static func status(stop: Bool) throws -> Object {
        try cache.locked { try cache.status(stop: stop) }
    }

    static func start(_ udid: String?, mode: String, compact: Bool) throws -> Object {
        guard ["split", "floating"].contains(mode) else { throw Failure.message("无效的窗口布局。") }
        return try cache.locked {
            let device = try Devices.target(udid)
            if let run = try cache.current(), try cache.running(run) {
                let status = try cache.readStatus(run)
                guard !cache.stopping(run), status["state"] as? String == "docked" else {
                    throw Failure.message("模拟器窗口正在调整，请稍后重试。")
                }
                guard status["udid"] as? String == device["udid"] as? String else {
                    throw Failure.message("另一台模拟器的窗口已打开，请先关闭该窗口。")
                }
                if status["visible"] as? Bool == true && cache.matches(status, mode, compact) { return status }
                _ = try cache.status(stop: true)
            }
            let path = try PanelCommand.run("/bin/bash", ["./scripts/build.sh", "window"],
                                            timeout: 90, capture: true, error: "无法编译模拟器窗口。")
            let binary = String(decoding: path, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard binary.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: binary) else {
                throw Failure.message("未找到原生窗口程序。")
            }
            try Devices.boot(device)
            return try cache.start(binary, device, mode, compact)
        }
    }

    static func action(_ udid: String, _ event: Object) throws -> Object {
        try cache.locked { try cache.action(udid, event) }
    }
}

struct WindowCache {
    let root: URL
    private let files = FileManager.default
    private var active: URL { root.appendingPathComponent("active-run") }

    func locked<T>(_ body: () throws -> T) throws -> T {
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(root.appendingPathComponent("dock.lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Failure.message("无法锁定模拟器窗口。") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw Failure.message("无法锁定模拟器窗口。") }
        return try body()
    }

    func current() throws -> URL? {
        guard files.fileExists(atPath: active.path) else { return nil }
        let name = try String(contentsOf: active, encoding: .utf8)
        guard name.range(of: #"\Arun-[a-zA-Z0-9_-]+\z"#, options: .regularExpression) != nil else {
            throw Failure.message("模拟器窗口记录无效。")
        }
        let run = root.appendingPathComponent(name, isDirectory: true)
        if !files.fileExists(atPath: run.path) { return nil }
        let values = try run.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw Failure.message("模拟器窗口目录无效。")
        }
        return run
    }

    func running(_ run: URL) throws -> Bool {
        // The lease is inherited by the helper and expires even on a crash.
        let fd = open(run.appendingPathComponent("lease").path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw Failure.message("模拟器窗口记录无效。") }
        defer { close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { return false }
        guard errno == EWOULDBLOCK else { throw Failure.message("无法查询模拟器窗口状态。") }
        return true
    }

    func stopping(_ run: URL) -> Bool { files.fileExists(atPath: run.appendingPathComponent("stop").path) }

    func readStatus(_ run: URL) throws -> Object {
        let path = run.appendingPathComponent("status.json")
        guard files.fileExists(atPath: path.path) else { return ["state": "starting"] }
        guard let status = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? Object,
              let state = status["state"] as? String else { throw Failure.message("模拟器窗口状态无效。") }
        if state == "error" { throw Failure.message(status["message"] as? String ?? "原生模拟器窗口启动失败。") }
        return status
    }

    private func currentLayout(_ status: Object) -> Bool {
        guard let version = status["layoutVersion"] as? NSNumber,
              CFGetTypeID(version) != CFBooleanGetTypeID(), !CFNumberIsFloatType(version), version == 2,
              let mode = status["mode"] as? String, ["floating", "split"].contains(mode),
              let flag = status["forceCompact"] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else {
            return false
        }
        return true
    }

    func matches(_ status: Object, _ mode: String, _ compact: Bool) -> Bool {
        currentLayout(status) && status["mode"] as? String == mode && status["forceCompact"] as? Bool == compact
    }

    func status(stop: Bool) throws -> Object {
        guard let run = try current(), try running(run) else { return ["state": "stopped"] }
        let initial = try readStatus(run)
        if initial["state"] as? String == "stopped" { return initial }
        if !stop {
            if stopping(run) { return ["state": "stopping"] }
            if initial["state"] as? String == "docked" && !currentLayout(initial) {
                throw Failure.message("当前为旧版模拟器窗口，请重新打开模拟器窗口。")
            }
            return initial
        }
        try Data().write(to: run.appendingPathComponent("stop"), options: .atomic)
        let deadline = DispatchTime.now() + 16
        repeat {
            let alive = try running(run)
            let result = try readStatus(run)
            if result["state"] as? String == "stopped" { return result }
            if !alive { throw Failure.message("模拟器窗口进程已退出，未收到停止确认。") }
            Thread.sleep(forTimeInterval: 0.1)
        } while DispatchTime.now() < deadline
        throw Failure.message("等待模拟器窗口关闭和布局恢复超时。")
    }

    func start(_ binary: String, _ device: Object, _ mode: String, _ compact: Bool) throws -> Object {
        guard let id = device["udid"] as? String, let name = device["name"] as? String,
              let os = device["os"] as? String else { throw Failure.message("指定的模拟器无效。") }
        let run = root.appendingPathComponent("run-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: run, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var arguments = [binary, "dock", id, name, os]
        if mode == "floating" { arguments.append("--floating") }
        if compact { arguments.append("--compact") }
        arguments.append(run.path)
        try spawn(arguments, run: run)

        let deadline = DispatchTime.now() + 30
        repeat {
            let alive = try running(run)
            let status = try readStatus(run)
            guard alive, status["state"] as? String != "stopped" else {
                throw Failure.message("原生窗口程序在显示模拟器前退出。")
            }
            if status["state"] as? String == "docked" {
                guard matches(status, mode, compact) else {
                    try Data().write(to: run.appendingPathComponent("stop"), options: .atomic)
                    throw Failure.message("原生窗口程序未按指定布局和尺寸启动，已请求关闭窗口。")
                }
                return status
            }
            Thread.sleep(forTimeInterval: 0.1)
        } while DispatchTime.now() < deadline
        try Data().write(to: run.appendingPathComponent("stop"), options: .atomic)
        throw Failure.message("等待模拟器窗口启动超时，已请求关闭窗口。")
    }

    private func spawn(_ arguments: [String], run: URL) throws {
        let failure = Failure.message("无法启动原生模拟器窗口。")
        let lease = open(run.appendingPathComponent("lease").path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard lease >= 0 else { throw failure }
        defer { close(lease) }
        guard flock(lease, LOCK_EX) == 0 else { throw failure }

        var attr: posix_spawnattr_t?
        var actions: posix_spawn_file_actions_t?
        guard posix_spawnattr_init(&attr) == 0 else { throw failure }
        defer { posix_spawnattr_destroy(&attr) }
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw failure }
        defer { posix_spawn_file_actions_destroy(&actions) }
        let flags = Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSID)
        guard posix_spawnattr_setflags(&attr, flags) == 0,
              posix_spawn_file_actions_addinherit_np(&actions, lease) == 0,
              posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0) == 0,
              posix_spawn_file_actions_adddup2(&actions, 1, 2) == 0 else { throw failure }
        if #available(macOS 26, *) {
            guard posix_spawn_file_actions_addchdir(&actions, run.path) == 0 else { throw failure }
        } else {
            guard posix_spawn_file_actions_addchdir_np(&actions, run.path) == 0 else { throw failure }
        }
        var argv = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        try Data(run.lastPathComponent.utf8).write(to: active, options: .atomic)
        guard posix_spawn(&pid, arguments[0], &actions, &attr, &argv, environ) == 0 else { throw failure }
        let child = pid
        DispatchQueue.global(qos: .utility).async {
            while waitpid(child, nil, 0) < 0 && errno == EINTR {}
        }
    }

    func action(_ udid: String, _ event: Object) throws -> Object {
        guard let kind = event["action"] as? String, ["tap", "drag", "home", "launch", "screenshot"].contains(kind),
              let run = try current(), try running(run), !stopping(run) else {
            throw Failure.message("请先打开模拟器窗口。")
        }
        let status = try readStatus(run)
        guard status["state"] as? String == "docked", currentLayout(status), status["visible"] as? Bool == true else {
            throw Failure.message("请先显示原生模拟器窗口。")
        }
        guard let id = status["udid"] as? String, UUID(uuidString: id) != nil, id.lowercased() == udid.lowercased() else {
            throw Failure.message("当前窗口与目标模拟器不一致，请重新选择设备。")
        }
        let token = UUID().uuidString
        let request = run.appendingPathComponent("command.json")
        let response = run.appendingPathComponent("response.json")
        var message = event
        message["id"] = token
        message["udid"] = id
        message["expires"] = Date().timeIntervalSince1970 + 1.5
        try? files.removeItem(at: response)
        defer {
            try? files.removeItem(at: request)
            try? files.removeItem(at: response)
        }
        try JSONSerialization.data(withJSONObject: message).write(to: request, options: .atomic)
        let deadline = DispatchTime.now() + 5
        while true {
            if let data = try? Data(contentsOf: response),
               let result = try JSONSerialization.jsonObject(with: data) as? Object, result["id"] as? String == token {
                guard result["ok"] as? Bool == true else {
                    throw Failure.message(result["message"] as? String ?? "当前无法操作模拟器。")
                }
                break
            }
            guard try running(run) else { throw Failure.message("模拟器窗口已关闭。") }
            guard DispatchTime.now() < deadline else { throw Failure.message("操作未确认，请先检查当前画面，避免重复输入。") }
            Thread.sleep(forTimeInterval: 0.025)
        }
        if kind == "screenshot" {
            let shot = run.appendingPathComponent(UUID().uuidString + ".jpg")
            defer { try? files.removeItem(at: shot) }
            try PanelCommand.run("/usr/bin/xcrun", ["simctl", "io", id, "screenshot", "--type=jpeg", shot.path],
                                 timeout: 8, error: "模拟器截屏失败。")
            let data = try Data(contentsOf: shot)
            guard data.starts(with: [0xff, 0xd8]), data.suffix(2) == Data([0xff, 0xd9]) else {
                throw Failure.message("模拟器没有返回可用的截图。")
            }
            return ["jpeg": data.base64EncodedString()]
        }
        if kind == "launch", let bundle = event["bundle_id"] as? String {
            try Devices.launch(id, bundle)
        }
        return ["action": kind, "udid": id, "sent": true]
    }
}
