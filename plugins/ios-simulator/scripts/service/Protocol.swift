import Foundation

/// The MCP surface is independent of device I/O. Discovery and resource reads
/// must work even when every simulator is powered off.
enum MCP {
    private static let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    static let version: String = {
        struct Manifest: Decodable { let version: String }
        let url = root.appendingPathComponent(".codex-plugin/plugin.json")
        guard let data = try? Data(contentsOf: url),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data)
        else { return "unknown" }
        return manifest.version
    }()
    private static let icons: [Object] = {
        guard let svg = try? Data(contentsOf: root.appendingPathComponent("assets/icon.svg")) else { return [] }
        return [["mimeType": "image/svg+xml", "sizes": ["any"],
                 "src": "data:image/svg+xml;base64," + svg.base64EncodedString()]]
    }()
    // The desktop can refresh tool metadata before replacing a thread's
    // running server. The resource and server must always use the same UI.
    private static let uri = "ui://ios-simulator/panel"
    private static let panel = Result {
        try String(contentsOf: root.appendingPathComponent("assets/simulator.html"), encoding: .utf8)
    }

    static func prepareResources() {
        // Plugin updates can move and remove the whole original directory.
        _ = server
        _ = panel
    }

    private static func acceptsPanel(_ requested: String) -> Bool {
        if requested == uri { return true }
        guard requested.hasPrefix(uri + "-v") else { return false }
        let parts = requested.dropFirst(uri.count + 2).split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy {
            (1...6).contains($0.utf8.count) && $0.utf8.allSatisfy { (48...57).contains($0) }
        }
    }
    private static let mime = "text/html;profile=mcp-app"
    private static let server: Object = ["name": "ios-simulator", "title": "模拟器", "version": version, "icons": icons]
    private static let capabilities: Object = ["tools": Object(), "resources": Object()]
    private static let protocols = ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"]
    private static let simulatorPattern = "[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}"
    private static let udidPattern = "^(?:" + simulatorPattern + "|" + Physical.pattern + "|" + Android.pattern + ")$"
    private static let bundlePattern = "^[A-Za-z0-9][A-Za-z0-9_-]*(?:[.][A-Za-z0-9_-]+)+$"
    private static let modes = ["split", "floating"]
    private static let directions = ["left", "right"]
    private static let buttons = ["lock", "volumeUp", "volumeDown", "back", "recents"]
    private static let operations = ["devices", "pause", "connect", "frame", "down", "move", "up", "cancel", "home", "close",
                                     "shutdown", "rotate", "button", "capture", "mouseStart", "mouseStop", "stroke", "stopTest"]
    private static let actions = ["tap", "drag", "home", "launch", "screenshot", "rotate", "capture", "button", "test"]
    private static let maxDimension = 8192
    private static let maxFrameID = Int(Int32.max)

    private static func schema(_ properties: Object, required: [String] = []) -> Object {
        var value: Object = ["type": "object", "properties": properties, "additionalProperties": false]
        if !required.isEmpty { value["required"] = required }
        return value
    }

    private static func tool(_ name: String, _ title: String, _ description: String,
                             input: Object = schema([:]), readOnly: Bool = false) -> Object {
        let action = name == "simulator_action"
        return ["name": name, "title": title, "description": description, "inputSchema": input,
                "outputSchema": ["type": "object", "additionalProperties": true] as Object,
                "annotations": ["readOnlyHint": readOnly, "destructiveHint": action, "openWorldHint": action]]
    }

    private static let tools: [Object] = {
        let id = ["type": "string", "pattern": udidPattern]
        let device = id.merging(["description": "Exact android:AVD_ID, hardware UDID or simulator UUID from simulator_devices or simulator_status."]) { _, v in v }
        let point: Object = ["type": "number", "minimum": 0, "maximum": 1]
        let dimension: Object = ["type": "integer", "minimum": 1, "maximum": maxDimension]
        let controls: Object = ["direction": ["type": "string", "enum": directions] as Object,
                                "button": ["type": "string", "enum": buttons] as Object]
        let viewer: Object = ["op": ["type": "string", "enum": operations] as Object, "udid": id,
                              "session": ["type": "string"], "testID": ["type": "string", "pattern": "^" + simulatorPattern + "$"],
                              "x": point, "y": point, "ex": point, "ey": point,
                              "duration": ["type": "number", "minimum": 0.05, "maximum": 2] as Object,
                              "width": dimension, "height": dimension,
                              "since": ["type": "integer", "minimum": 0, "maximum": maxFrameID] as Object]
        let step = schema(["action": ["type": "string", "enum": ["expect", "tapElement", "tap", "drag"]] as Object,
                           "element": ["type": "string", "minLength": 1, "maxLength": 200] as Object,
                           "timeout": ["type": "number", "minimum": 1, "maximum": 15,
                                       "description": "Seconds to wait for expect or tapElement, default 6."] as Object,
                           "x": point, "y": point, "ex": point, "ey": point,
                           "duration": ["type": "number", "minimum": 0.05, "maximum": 2] as Object],
                          required: ["action"])
        let action: Object = ["steps": ["type": "array", "items": step, "minItems": 1, "maxItems": 12] as Object,
                              "udid": device, "action": ["type": "string", "enum": actions] as Object,
                              "bundle_id": ["type": "string", "pattern": bundlePattern],
                              "x": point, "y": point, "ex": point, "ey": point,
                              "duration": ["type": "number", "minimum": 0.05, "maximum": 2] as Object]
        let mode: Object = ["type": "string", "enum": modes, "default": "split",
                            "description": "Use split for side-by-side windows. Choose floating only when requested."]
        let compact = ["type": "boolean", "description": "Set true for a smaller simulator window in either layout."]
        return [
            ["name": "simulator_panel", "title": "模拟器", "icons": icons,
             "description": "Open the Android or iOS simulator directly in the current conversation's side panel. " +
                "This is the default. Do not open a blank tab, file, browser, terminal or a Mac window. " +
                "Pass an android:AVD_ID from simulator_devices, a simulator UUID or explicitly selected physical UDID for screen mirroring. The app connects when the user displays it.",
             "inputSchema": schema(["udid": id]),
             "annotations": ["title": "模拟器", "readOnlyHint": true, "destructiveHint": false, "openWorldHint": false] as Object,
             "_meta": ["ui": ["resourceUri": uri], "openai/ui": ["entrypoints": [["type": "thread"]]]] as Object],
            ["name": "simulator_viewer", "title": "模拟器交互",
             "description": "App-only live view and pointer input for this local simulator instance.",
             "inputSchema": schema(viewer.merging(controls) { _, v in v }, required: ["op"]),
             "annotations": ["readOnlyHint": false, "destructiveHint": false, "openWorldHint": false],
             "_meta": ["ui": ["visibility": ["app"]]]],
            tool("simulator_window", "External simulator window",
                 "Only when expressly asked to use a separate window, start or bring back the native simulator alongside Codex. " +
                 "For the normal sidebar use simulator_panel. Split mode adjusts the macOS window layout to keep the chat " +
                 "visible and restores it on close. It requires no Codex tabs, files, URLs or Device Hub. If split fails, " +
                 "report the error without switching to floating mode. Omit udid for automatic selection or pass a " +
                 "simulator UUID. A powered-off device boots in the background.",
                 input: schema(["udid": ["type": "string", "pattern": "^" + simulatorPattern + "$"], "mode": mode, "compact": compact])),
            tool("simulator_status", "检查模拟器状态",
                 "Report open devices, mode and recent frame activity, optionally by udid for the sidebar or optional native window. " +
                 "A successful simulator_panel call alone does not confirm the sidebar is visible.", input: schema(["udid": id]), readOnly: true),
            tool("simulator_detach", "断开模拟器",
                 "Disconnect the sidebar session by udid or the active session, or close the optional native window if no sidebar " +
                 "is connected. Keep the simulator and its app running. The host manages the tab.", input: schema(["udid": id])),
            tool("simulator_devices", "List Android and iOS devices",
                 "List Android virtual devices (kind=android), local iOS simulators and paired physical iOS devices. Paired does not guarantee reachability.", readOnly: true),
            tool("simulator_action", "Operate the selected Android or iOS device",
                 "Use only the selected test device and target app. Android emulators support launch (bundle_id is a package name), button (back, recents, volumeUp, volumeDown, lock), tap, drag, home, rotate, screenshot and capture. Physical iOS devices support launch, screenshot, capture and test. " +
                 "Only for explicitly requested real-device tests, test(bundle_id,steps) installs a signed XCUITest runner, " +
                 "activates the selected app and executes expect(element), tapElement(element), tap(x,y) or drag(x,y,ex,ey). " +
                 "Prefer exact accessibility identifiers. Element steps accept timeout (1–15 seconds). End with expect. Before sending input, " +
                 "verify the visible device, its exact udid and current screen. Use tap(x,y), drag(x,y,ex,ey), home, " +
                 "launch(bundle_id) or screenshot. Coordinates are fractions from top left. Tap and drag accept duration " +
                 "in seconds. Screenshot returns one image only on request. In the sidebar, rotate(direction), " +
                 "button(button), or capture to save a full-resolution PNG in Pictures on this Mac. " +
                 "Stay within the user's test scope. Require clear authorization for consequential actions like " +
                 "sending, purchases or deletion.",
                 input: schema(action.merging(controls) { _, v in v }, required: ["udid", "action"]))
        ]
    }()

    static func handle(_ method: String, _ params: Object,
                       dispatch: (String, Object) throws -> Void) throws -> Object? {
        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? ""
            return ["protocolVersion": protocols.contains(requested) ? requested : "2025-11-25",
                    "serverInfo": server, "capabilities": capabilities]
        case "server/discover":
            return ["resultType": "complete", "supportedVersions": ["2026-07-28"], "capabilities": capabilities,
                    "_meta": ["io.modelcontextprotocol/serverInfo": server], "ttlMs": 60000, "cacheScope": "private"]
        case "ping":
            return [:]
        case "resources/list":
            let resource: Object = ["uri": uri, "name": "simulator", "title": "模拟器", "mimeType": mime, "icons": icons]
            return ["resources": [resource]]
        case "resources/templates/list":
            return ["resourceTemplates": []]
        case "resources/read":
            guard let requested = params["uri"] as? String, acceptsPanel(requested) else { throw RPCError.invalidParams }
            let text = try panel.get()
            let ui: Object = ["prefersBorder": false, "csp": ["connectDomains": [], "resourceDomains": []]]
            let display: Object = ["preferredDisplayMode": "fullscreen", "availableDisplayModes": ["fullscreen"]]
            let content: Object = ["uri": requested, "mimeType": mime, "text": text, "_meta": ["ui": ui, "openai/ui": display]]
            mark("view-read")
            return ["contents": [content]]
        case "tools/list":
            let result: Object = ["tools": tools]
            mark("tools-listed")
            return result
        case "tools/call":
            guard let name = params["name"] as? String, Set(params.keys).isSubset(of: ["name", "arguments", "_meta"])
            else { throw RPCError.invalidParams }
            guard let args = (params["arguments"] ?? Object()) as? Object else { return toolError("无效的模拟器参数") }
            do { try validate(name, args) }
            catch { return toolError(error.localizedDescription) }
            if name == "simulator_panel" {
                var data = args
                data["mode"] = "sidebar"
                mark("entry-called")
                return reply(data, text: "模拟器")
            }
            try dispatch(name, args)
            return nil
        default:
            throw RPCError.methodNotFound
        }
    }

    // These empty files contain only a last-success timestamp per stage.
    static func mark(_ stage: String) {
        guard ["tools-listed", "view-read", "entry-called", "device-connected"].contains(stage) else { return }
        let fm = FileManager.default
        let folder = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/CodexSimulatorPanel/sidebar-" + version, isDirectory: true)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = folder.appendingPathComponent(stage)
            let fd = open(file.path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_NONBLOCK, 0o600)
            if fd >= 0 {
                _ = futimes(fd, nil)
                close(fd)
            }
        } catch { /* Discovery still works on a read-only cache. */ }
    }

    // Foundation bridges JSON true/false and numbers through NSNumber. Test
    // the original JSON type before accepting coordinates, dimensions or flags.
    private static func number(_ value: Any?, in bounds: ClosedRange<Double>) -> Bool {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return false }
        return bounds.contains(n.doubleValue)
    }

    private static func integer(_ value: Any?, in bounds: ClosedRange<Int>) -> Bool {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              !CFNumberIsFloatType(n) else { return false }
        return bounds.contains(n.intValue)
    }

    static func validate(_ name: String, _ args: Object) throws {
        if args["udid"] != nil || name == "simulator_action" {
            guard let id = args["udid"] as? String, (UUID(uuidString: id) != nil && id.utf8.count == 36) ||
                    (name != "simulator_window" && (Physical.valid(id) || Android.valid(id)))
            else { throw Failure.message("请指定有效的设备标识") }
        }
        switch name {
        case "simulator_panel":
            guard Set(args.keys).isSubset(of: ["udid"]) else { throw Failure.message("侧栏入口只接受可选的设备标识。") }
        case "simulator_window":
            guard Set(args.keys).isSubset(of: ["udid", "mode", "compact"]) else { throw Failure.message("无效的模拟器参数") }
            if let mode = args["mode"], !modes.contains(mode as? String ?? "") {
                throw Failure.message("mode 必须是 split 或 floating")
            }
            if let compact = args["compact"] {
                guard let flag = compact as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID()
                else { throw Failure.message("compact 必须是布尔值") }
            }
        case "simulator_status", "simulator_detach":
            guard Set(args.keys).isSubset(of: ["udid"]) else { throw Failure.message("无效的设备参数") }
        case "simulator_devices":
            guard args.isEmpty else { throw Failure.message("无效的模拟器参数") }
        case "simulator_viewer":
            guard let op = args["op"] as? String, operations.contains(op) else { throw Failure.message("无效的面板操作。") }
            if op == "devices" {
                guard args.count == 1 else { throw Failure.message("设备查询参数无效。") }
                return
            }
            if op == "connect" {
                guard Set(args.keys).isSubset(of: ["op", "udid"]) else { throw Failure.message("连接参数无效。") }
                return
            }
            guard let token = args["session"] as? String, (1...128).contains(token.utf8.count)
            else { throw Failure.message("连接已结束，请重新连接。") }
            if op == "stopTest" {
                guard args.count == 3, let id = args["testID"] as? String, UUID(uuidString: id) != nil
                else { throw Failure.message("请指定正在运行的测试。") }
                return
            }
            if op == "stroke", args["duration"] == nil { throw Failure.message("请指定手势时长。") }
            try validateFields(op == "stroke" ? "drag" : op, args, expected: ["op", "session"])
        case "simulator_action":
            guard let action = args["action"] as? String, actions.contains(action)
            else { throw Failure.message("未知的模拟器操作") }
            if let package = args["bundle_id"] as? String, package.contains("_"),
               !Android.valid(args["udid"] as? String ?? "") { throw Failure.message("无效的应用标识符") }
            if action == "test" {
                guard let uid = args["udid"] as? String, Physical.valid(uid),
                      let steps = args["steps"] as? [Object], (1...12).contains(steps.count),
                      steps.last?["action"] as? String == "expect" else {
                    throw Failure.message("真机测试需要 1 至 12 步，最后一步必须为 expect。")
                }
                try validateFields("launch", args, expected: ["action", "udid", "steps"])
                for step in steps {
                    switch step["action"] as? String {
                    case "expect", "tapElement":
                        guard Set(step.keys).isSubset(of: ["action", "element", "timeout"]),
                              let name = step["element"] as? String,
                              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                              name.count <= 200 else { throw Failure.message("请指定要检查的控件。") }
                        if let timeout = step["timeout"], !number(timeout, in: 1...15) {
                            throw Failure.message("控件等待时间应在 1 至 15 秒之间。")
                        }
                    case "tap": try validateFields("tap", step, expected: ["action"])
                    case "drag" where step["duration"] == nil:
                        try validateFields("drag", step, expected: ["action"])
                    default: throw Failure.message("真机测试步骤无效。")
                    }
                }
            } else {
                try validateFields(action, args, expected: ["action", "udid"])
            }
        default:
            throw Failure.message("未知的模拟器工具")
        }
    }

    /// Each operation accepts only its own fields. In particular, power and
    /// touch operations must never accept an override for the session's UDID.
    private static func validateFields(_ op: String, _ args: Object, expected base: Set<String>) throws {
        var expected = base
        switch op {
        case "frame":
            if args["width"] != nil || args["height"] != nil || args["since"] != nil {
                guard integer(args["width"], in: 1...maxDimension), integer(args["height"], in: 1...maxDimension),
                      args["since"] == nil || integer(args["since"], in: 0...maxFrameID)
                else { throw Failure.message("画面宽高应为 1 至 8192 的整数，请一并提供有效的尺寸和帧参数。") }
                expected.formUnion(["width", "height"])
                if args["since"] != nil { expected.insert("since") }
            }
        case "down", "move", "up", "tap", "drag":
            let coordinates = op == "drag" ? ["x", "y", "ex", "ey"] : ["x", "y"]
            for key in coordinates {
                guard number(args[key], in: 0...1) else { throw Failure.message("触点位置无效。") }
                expected.insert(key)
            }
            if (op == "tap" || op == "drag"), let duration = args["duration"] {
                guard number(duration, in: 0.05...2) else { throw Failure.message("手势时长应在 0.05 至 2 秒之间。") }
                expected.insert("duration")
            }
        case "rotate":
            guard let direction = args["direction"] as? String, directions.contains(direction)
            else { throw Failure.message("无效的旋转方向。") }
            expected.insert("direction")
        case "button":
            guard let key = args["button"] as? String, buttons.contains(key) else { throw Failure.message("无效的机身按键。") }
            expected.insert("button")
        case "launch":
            guard let bundle = args["bundle_id"] as? String, bundle.utf8.count <= 255,
                  bundle.range(of: bundlePattern, options: .regularExpression) == bundle.startIndex..<bundle.endIndex
            else { throw Failure.message("无效的应用标识符") }
            expected.insert("bundle_id")
        default:
            break
        }
        guard Set(args.keys) == expected else { throw Failure.message("面板操作参数不匹配。") }
    }
}
