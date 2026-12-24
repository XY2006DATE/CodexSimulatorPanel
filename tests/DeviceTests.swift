// Compile with scripts/service/{Shared,Devices,ExternalWindow}.swift.
// No CoreSimulator devices, AppKit windows or user cache files are touched.
import Foundation

@main
struct DeviceTests {
    static let pad = "BBBBBBBB-1111-2222-3333-000000000002"
    static let phone = "AAAAAAAA-1111-2222-3333-000000000001"

    static func check(_ value: @autoclosure () throws -> Bool, line: UInt = #line) throws {
        guard try value() else { throw Failure.message("Check failed at line \(line)") }
    }

    static func rejects<T>(_ operation: @autoclosure () throws -> T, line: UInt = #line) throws {
        do { _ = try operation() } catch { return }
        throw Failure.message("Expected rejection at line \(line)")
    }

    static func inventory() throws {
        var tablet: Object = ["udid": pad, "name": "iPad", "state": "Shutdown"]
        var mobile: Object = ["udid": phone, "name": "iPhone Test", "state": "Booted"]
        var commands = [[String]]()
        var failPower = false
        var completeBoot = true
        let sim = Simctl { args, _ in
            if args == ["list", "devices", "available", "-j"] {
                let rows = [tablet, mobile, ["name": "Unavailable", "isAvailable": false, "udid": phone, "state": "Booted"]]
                let data = try JSONSerialization.data(withJSONObject: ["devices": ["runtime.iOS-26-5": rows,
                                                                                     "runtime.watchOS-26-5": rows]])
                if tablet["state"] as? String == "Shutting Down" { tablet["state"] = "Shutdown" }
                return data
            }
            commands.append(args)
            if args == ["bootstatus", pad, "-b"] && completeBoot { tablet["state"] = "Booted" }
            if args == ["shutdown", pad] {
                if failPower { throw Failure.message("Simulated error") }
                tablet["state"] = "Shutting Down"
            }
            return Data()
        }
        try check(sim.list().count == 2)
        try check(sim.target(nil, previous: pad)["udid"] as? String == phone)
        try check(sim.target(pad.lowercased())["os"] as? String == "iOS 26.5")
        try rejects(sim.target("unknown"))
        try sim.boot(mobile)
        try sim.shutdown(pad)
        for id in ["", "all", "booted", UUID().uuidString] { try rejects(sim.shutdown(id)) }
        try check(commands.isEmpty)
        mobile["state"] = "Shutdown"
        try check(sim.target(nil)["udid"] as? String == phone)
        try check(sim.target(nil, previous: pad)["udid"] as? String == pad)
        let versions = Simctl { _, _ in
            var newer = mobile
            newer["udid"] = UUID().uuidString
            return try JSONSerialization.data(withJSONObject: ["devices": [
                "runtime.iOS-26-9": [mobile], "runtime.iOS-26-10": [newer], "runtime.iOS-27-0": [tablet]
            ]])
        }
        try check(versions.target(nil)["os"] as? String == "iOS 26.10")
        completeBoot = false
        try rejects(sim.boot(tablet))
        completeBoot = true
        try sim.boot(tablet)
        mobile["state"] = "Booted"
        try rejects(sim.target(nil))
        try check(sim.target(nil, previous: phone)["udid"] as? String == phone)
        failPower = true
        try rejects(sim.shutdown(pad))
        failPower = false
        try sim.shutdown(pad.lowercased())
        try check(commands == [["bootstatus", pad, "-b"], ["bootstatus", pad, "-b"], ["shutdown", pad], ["shutdown", pad]])
        try check(sim.target(pad)["state"] as? String == "Shutdown")
        try check(sim.target(phone)["state"] as? String == "Booted")
    }

    // This same executable can play the helper role to test descriptor inheritance
    // and protocol round-trips without a desktop session or a real window.
    static func fakeWindow() throws {
        let args = CommandLine.arguments
        let root = URL(fileURLWithPath: args.last!, isDirectory: true)
        let state = root.appendingPathComponent("status.json")
        let command = root.appendingPathComponent("command.json")
        guard args[2] == pad, args[3] == "测试 iPad", args[4] == "iOS 26.5",
              args.dropFirst(5).dropLast() == ["--floating", "--compact"] else { exit(3) }
        let report: Object = ["state": "docked", "udid": pad, "visible": true,
                              "layoutVersion": 2, "mode": "floating", "forceCompact": true]
        try JSONSerialization.data(withJSONObject: report).write(to: state, options: .atomic)
        let deadline = DispatchTime.now() + 8
        while DispatchTime.now() < deadline {
            if FileManager.default.fileExists(atPath: root.appendingPathComponent("stop").path) {
                try Data(#"{"state":"stopped","restore":"ok"}"#.utf8).write(to: state, options: .atomic)
                return
            }
            if let data = try? Data(contentsOf: command),
               let request = try JSONSerialization.jsonObject(with: data) as? Object,
               let token = request["id"] as? String {
                try FileManager.default.removeItem(at: command)
                let result: Object = ["id": token, "ok": request["action"] as? String == "drag"]
                try JSONSerialization.data(withJSONObject: result)
                    .write(to: root.appendingPathComponent("response.json"), options: .atomic)
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        exit(4)
    }

    static func window() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cache = WindowCache(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        try cache.locked {
            try check(cache.status(stop: false)["state"] as? String == "stopped")
            try Data("../another-directory".utf8).write(to: root.appendingPathComponent("active-run"))
            try rejects(cache.current())
            let device: Object = ["udid": pad, "name": "测试 iPad", "os": "iOS 26.5"]
            let binary = URL(fileURLWithPath: CommandLine.arguments[0]).path
            let result = try cache.start(binary, device, "floating", true)
            try check(cache.matches(result, "floating", true))
            try check(!cache.matches(result, "floating", false))
            try check(!cache.matches(result, "split", true))
            guard let run = try cache.current() else { throw Failure.message("Missing test run") }
            try check(cache.running(run))
            try rejects(cache.action(phone, ["action": "home"]))
            try rejects(cache.action(pad, ["action": "home"]))
            let drag: Object = ["action": "drag", "x": 0.2, "y": 0.8, "ex": 0.2, "ey": 0.3]
            try check(cache.action(pad.lowercased(), drag)["sent"] as? Bool == true)
            for file in ["command.json", "response.json"] {
                try check(!FileManager.default.fileExists(atPath: run.appendingPathComponent(file).path))
            }
            var legacy = result
            legacy["forceCompact"] = 1
            let file = run.appendingPathComponent("status.json")
            try JSONSerialization.data(withJSONObject: legacy).write(to: file, options: .atomic)
            try rejects(cache.status(stop: false))
            try rejects(cache.action(pad, drag))
            try check(cache.status(stop: true)["restore"] as? String == "ok")
            try check(cache.status(stop: false)["state"] as? String == "stopped")
        }
    }

    static func main() throws {
        if CommandLine.arguments.dropFirst().first == "dock" { try fakeWindow(); return }
        let output = try PanelCommand.run("/bin/echo", ["hello"], timeout: 2, capture: true, error: "echo")
        try check(output == Data("hello\n".utf8))
        try rejects(PanelCommand.run("/usr/bin/false", [], timeout: 2, error: "false"))
        try rejects(PanelCommand.run("/bin/sleep", ["10"], timeout: 0.1, error: "sleep"))
        try inventory()
        try window()
        print("PASS: simulator selection, power isolation, subprocess timeout, window lease, lifecycle and input")
    }
}
