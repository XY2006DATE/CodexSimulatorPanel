import Foundation

// The panel addresses an AVD by name so a reboot can change its console port.
// While connected, all shell and capture commands use the exact ADB transport.
struct Android {
    static let pattern = "android:[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}"
    static func valid(_ uid: String) -> Bool {
        uid.range(of: "^" + pattern + "$", options: .regularExpression) == uid.startIndex..<uid.endIndex
    }
    struct Target {
        let name, serial, transport, release: String
        let booted: Bool
    }
    let adb, emulator, avdHome: String
    let command: (String, [String], Double) throws -> Data

    init(environment env: [String: String] = ProcessInfo.processInfo.environment,
         command: @escaping (String, [String], Double) throws -> Data = { path, args, timeout in
            try PanelCommand.run(path, args, timeout: timeout, capture: true,
                                 error: "Android 模拟器操作失败，请检查 Android SDK 和 ADB 连接。")
         }) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [env["ANDROID_HOME"], env["ANDROID_SDK_ROOT"], home + "/Library/Android/sdk"].compactMap { $0 }
        let root = candidates.first { FileManager.default.isExecutableFile(atPath: $0 + "/platform-tools/adb") } ?? candidates[0]
        adb = root + "/platform-tools/adb"
        emulator = root + "/emulator/emulator"
        avdHome = env["ANDROID_AVD_HOME"] ?? (env["ANDROID_USER_HOME"] ?? home + "/.android") + "/avd"
        self.command = command
    }

    private func text(_ path: String, _ args: [String], _ timeout: Double = 4) throws -> String {
        try String(decoding: command(path, args, timeout), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func config(_ path: String) -> [String: String] {
        guard let raw = try? String(contentsOfFile: path, encoding: .utf8) else { return [:] }
        var fields = [String: String]()
        for line in raw.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2 { fields[pair[0]] = pair[1] }
        }
        return fields
    }

    func running() throws -> [Target] {
        let lines = try text(adb, ["devices", "-l"]).split(whereSeparator: \.isNewline)
        return lines.compactMap { line in
            let columns = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard columns.count >= 3, columns[1] == "device",
                  columns[0].range(of: "^emulator-[0-9]{4,5}$", options: .regularExpression) != nil,
                  let field = columns.first(where: { $0.hasPrefix("transport_id:") }),
                  let tid = UInt64(field.dropFirst("transport_id:".count)), tid > 0 else { return nil }
            let query = "getprop ro.boot.qemu.avd_name; getprop ro.build.version.release; getprop sys.boot_completed"
            guard let raw = try? text(adb, ["-t", String(tid), "shell", query], 2) else { return nil }
            let props = raw.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard props.count >= 2, Self.valid("android:" + props[0]) else { return nil }
            return Target(name: props[0], serial: columns[0], transport: String(tid), release: props[1],
                          booted: props.count > 2 && props[2] == "1")
        }
    }

    private func names() throws -> [String] {
        guard FileManager.default.isExecutableFile(atPath: emulator) else { return [] }
        return try text(emulator, ["-list-avds"]).split(whereSeparator: \.isNewline)
            .map(String.init).filter { Self.valid("android:" + $0) }
    }

    private func row(_ name: String, _ target: Target?) -> Object {
        let ini = Self.config(avdHome + "/" + name + ".ini")
        let path = ini["path"] ?? avdHome + "/" + name + ".avd"
        let config = Self.config(path + "/config.ini")
        var state = target.map { $0.booted ? "Booted" : "Booting" } ?? "Shutdown"
        if target == nil, let image = config["image.sysdir.1"] {
            let root = URL(fileURLWithPath: adb).deletingLastPathComponent().deletingLastPathComponent()
            let folder = image.hasPrefix("/") ? URL(fileURLWithPath: image) : root.appendingPathComponent(image)
            if !FileManager.default.fileExists(atPath: folder.path) { state = "MissingImage" }
        }
        let version = target?.release ?? ini["target"]?.replacingOccurrences(of: "android-", with: "API ") ?? ""
        return ["udid": "android:" + name, "kind": "android", "name": config["avd.ini.displayname"] ?? name,
                "state": state, "os": "Android " + version]
    }

    func list() throws -> [Object] {
        guard FileManager.default.isExecutableFile(atPath: adb) else { return [] }
        let active = try running()
        return try Set(names()).union(active.map(\.name)).sorted().map { name in
            let matches = active.filter { $0.name == name }
            var device = row(name, matches.first)
            if matches.count > 1 { device["state"] = "Ambiguous" }
            return device
        }
    }

    private static let bootLock = NSLock()
    private static var starting = Set<String>()
    func open(_ uid: String) throws -> Session {
        guard Self.valid(uid) else { throw Failure.message("无效的 Android 模拟器标识。") }
        let name = String(uid.dropFirst("android:".count))
        func match() throws -> Target? {
            let matches = try running().filter { $0.name == name }
            guard matches.count <= 1 else { throw Failure.message("有多个同名 Android 实例，请先关闭重复实例。") }
            return matches.first
        }
        let shouldStart = try match() == nil && Self.bootLock.withLock { Self.starting.insert(name).inserted }
        defer {
            if shouldStart { Self.bootLock.withLock { _ = Self.starting.remove(name) } }
        }
        var process: Process?
        if shouldStart {
            guard try names().contains(name) else { throw Failure.message("未找到 Android 模拟器，请刷新设备列表。") }
            guard row(name, nil)["state"] as? String != "MissingImage" else {
                throw Failure.message("该 AVD 缺少系统镜像，请在 Android Studio 中安装对应镜像。")
            }
            let child = Process()
            child.executableURL = URL(fileURLWithPath: emulator)
            child.arguments = ["-avd", name, "-no-window", "-no-audio", "-no-boot-anim"]
            child.standardInput = FileHandle.nullDevice
            child.standardOutput = FileHandle.nullDevice
            child.standardError = FileHandle.nullDevice
            try child.run()
            process = child
        }
        let deadline = uptime + 125
        repeat {
            if let target = try match(), target.booted {
                let device = AndroidDevice(sdk: self, target: target)
                let size = try device.size()
                let rpc = AndroidRPC.find(target)
                let source = AndroidFrames(device: device, rpc: rpc)
                let input = AndroidInput(device: device, size: size, rpc: rpc)
                return try Session(device: row(name, target), input: input, source: source,
                                   angle: (try? device.orientation()) ?? 0)
            }
            if let process, !process.isRunning, process.terminationStatus != 0 {
                throw Failure.message("Android 模拟器启动失败，请检查系统镜像及 AVD 配置。")
            }
            Thread.sleep(forTimeInterval: 0.6)
        } while uptime < deadline
        throw Failure.message("Android 模拟器启动超时，请刷新设备列表。")
    }
}

struct AndroidDevice {
    let sdk: Android
    let target: Android.Target

    @discardableResult
    func shell(_ args: [String], timeout: Double = 4) throws -> String {
        try String(decoding: sdk.command(sdk.adb, ["-t", target.transport, "shell"] + args, timeout), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func size() throws -> (Int, Int) {
        let result = try shell(["wm", "size"])
        if let line = result.split(whereSeparator: \.isNewline).first, let dim = line.split(separator: " ").last {
            let parts = dim.split(separator: "x").compactMap { Int($0) }
            if parts.count == 2, parts.allSatisfy({ (1...16384).contains($0) }) { return (parts[0], parts[1]) }
        }
        throw Failure.message("无法读取 Android 屏幕尺寸。")
    }

    func launch(_ package: String) throws {
        guard package.range(of: "^[A-Za-z][A-Za-z0-9_]*(?:[.][A-Za-z][A-Za-z0-9_]*)+$", options: .regularExpression) == package.startIndex..<package.endIndex else {
            throw Failure.message("无效的 Android 应用包名。")
        }
        let result = try shell(["am", "start", "-a", "android.intent.action.MAIN", "-c",
                                "android.intent.category.LAUNCHER", "-p", package], timeout: 8)
        guard result.contains("Starting: Intent"), !result.contains("Error:") else {
            throw Failure.message("无法启动 Android 应用，请检查包名和启动入口。")
        }
    }

    // The emulator console is addressed by serial, not ADB transport id.
    private func console(_ action: String) throws {
        guard try sdk.running().contains(where: { $0.transport == target.transport && $0.serial == target.serial && $0.name == target.name })
        else { throw Failure.message("原 Android 模拟器已断开，请重新连接。") }
        let result = try sdk.command(sdk.adb, ["-s", target.serial, "emu", action], 4)
        guard String(decoding: result, as: UTF8.self).contains("OK") else { throw Failure.message("Android 模拟器未确认操作。") }
    }

    func orientation() throws -> Int {
        let raw = try shell(["dumpsys display | grep mCurrentOrientation"])
        guard let value = raw.split(whereSeparator: \.isNewline).first?.split(separator: "=").last,
              let turns = Int(value), (0...3).contains(turns) else { throw Failure.message("无法读取 Android 屏幕方向。") }
        return (4 - turns) % 4 * 90
    }

    func rotate(right: Bool) throws {
        for _ in 0..<(right ? 1 : 3) { try console("rotate") }
        Thread.sleep(forTimeInterval: 0.45)
    }

    func shutdown() throws {
        try console("kill")
        let deadline = uptime + 20
        repeat {
            let listing = try sdk.command(sdk.adb, ["devices"], 4)
            let rows = String(decoding: listing, as: UTF8.self).split(whereSeparator: \.isNewline)
            if !rows.contains(where: { $0.split(whereSeparator: \.isWhitespace).first == Substring(target.serial) }) { return }
            Thread.sleep(forTimeInterval: 0.3)
        } while uptime < deadline
        throw Failure.message("无法确认 Android 模拟器已关闭。")
    }
}
