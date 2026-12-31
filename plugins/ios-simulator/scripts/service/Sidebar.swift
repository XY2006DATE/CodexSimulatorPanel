import Foundation

// All methods run on the main queue unless dispatched explicitly. Neither
// Core Image, simctl, host output nor the AppKit window can hold up touch delivery.
final class Sidebar {
    private let management = DispatchQueue(label: "simulator.management", qos: .userInitiated, attributes: .concurrent)
    private let window = DispatchQueue(label: "simulator.window", qos: .userInitiated)
    private var sessions: [String: Session] = [:]
    private var opening = 0
    private var stopping = Set<String>()
    private var rotating = Set<String>()
    // Keep the device reserved while a detached runner is still stopping.
    private var tests: [String: (owner: String, job: DeviceTest)] = [:]
    private var ended = false
    private let open: (String?) throws -> Session
    private let shutdown: (String) throws -> Void
    private let rotate: (String, Int) throws -> Void

    init(open: @escaping (String?) throws -> Session = Session.open,
         shutdown: @escaping (String) throws -> Void = Devices.shutdown,
         rotate: @escaping (String, Int) throws -> Void = Devices.rotate) {
        self.open = open
        self.shutdown = shutdown
        self.rotate = rotate
    }

    private func remove(_ view: Session) {
        if sessions.removeValue(forKey: view.token) != nil {
            if let test = tests[view.udid], test.owner == view.token { test.job.cancel() }
            view.close()
        }
    }

    func closeAll() {
        ended = true
        for view in sessions.values { remove(view) }
    }

    func reap() {
        let now = uptime
        for view in sessions.values {
            if now - view.last > 120 || view.pending.values.contains(where: { now - $0.start > (view.physical ? 20 : 8) }) {
                remove(view)
            }
        }
    }

    private func current(_ uid: String? = nil) -> Session? {
        sessions.values.filter { uid == nil || ($0.android != nil ? $0.udid == uid : $0.udid.lowercased() == uid?.lowercased()) }
            .max { a, b in
                if a.paused != b.paused { return a.paused }
                if a.visible != b.visible { return b.visible }
                return (a.lastFrame ?? a.last) < (b.lastFrame ?? b.last)
            }
    }

    private func connect(_ uid: String?, done: @escaping Callback) throws {
        if stopping.contains(where: { uid == nil || $0.lowercased() == uid?.lowercased() }) {
            throw Failure.message("模拟器正在关机，请稍后再启动。")
        }
        guard opening + sessions.count < 8 else { throw Failure.message("请先关闭未使用的模拟器视图。") }
        opening += 1
        management.async {
            let result = Result { try self.open(uid) }
            DispatchQueue.main.async {
                self.opening -= 1
                do {
                    let view = try result.get()
                    guard !self.ended, !self.stopping.contains(view.udid) else {
                        view.close()
                        throw Failure.message("连接已取消。")
                    }
                    if let prior = self.current(view.udid) { view.angle = prior.angle }
                    self.sessions[view.token] = view
                    MCP.mark("device-connected")
                    done(reply(view.device, meta: ["session": view.token, "frameBounds": true,
                                                   "frameIDs": true, "rotation": view.angle]))
                } catch { done(toolError(error.localizedDescription)) }
            }
        }
    }

    private func powerOff(_ view: Session, done: @escaping Callback) {
        let uid = view.udid, android = view.android?.device
        stopping.insert(uid)
        for view in sessions.values where view.udid == uid { remove(view) }
        management.async {
            let result = Result {
                if let android { try android.shutdown() }
                else { try self.shutdown(uid) }
            }
            DispatchQueue.main.async {
                self.stopping.remove(uid)
                do {
                    try result.get()
                    done(reply(["udid": uid, "state": "Shutdown"]))
                } catch { done(toolError(error.localizedDescription)) }
            }
        }
    }

    // The source remains alive until its last render returns, even if the
    // session closes mid-frame. Never deliver old pixels to a new connection.
    private func render(_ view: Session, op: String, args: Object, done: @escaping Callback) throws {
        guard view.pending[op] == nil else { throw Failure.message("请等待当前画面请求完成。") }
        view.pending[op] = (uptime, done)
        let angle = view.angle
        let age = view.input.timeSinceTouch
        let command = renderCommand(op, args, angle)
        let source = view.source
        view.images.async {
            let result = Result {
                try autoreleasepool {
                    if op == "capture" { return try source.capture(command) }
                    return try source.next(command, touchAge: age)
                }
            }
            DispatchQueue.main.async {
                guard let (_, done) = view.pending.removeValue(forKey: op) else { return }
                do {
                    var data = try result.get()
                    view.last = uptime
                    switch op {
                    case "frame":
                        if view.angle != angle {
                            // A turn from another controller invalidated this image.
                            try self.render(view, op: op, args: args, done: done)
                            return
                        }
                        guard let w = data["width"] as? Int, let h = data["height"] as? Int else {
                            throw Failure.message("画面尺寸无效。")
                        }
                        if !view.paused { view.lastFrame = view.last }
                        view.frames += 1
                        let priorStream = view.size["stream"] as? String
                        view.size = ["width": w, "height": h]
                        if view.physical {
                            let test = self.tests[view.udid]
                            data["testing"] = test != nil
                            if let test, test.owner == view.token { data["testProgress"] = test.job.progress }
                            if test == nil { data["testResult"] = view.testResult }
                            if data["stream"] as? String != "usb" {
                                view.mouse?.stop()
                                view.mouse = nil
                            }
                            data["mouse"] = view.mouse?.ready == true
                            view.size["stream"] = data["stream"]
                        }
                        if let android = view.android {
                            if priorStream != data["stream"] as? String,
                               view.down || view.gesture != nil { view.cancel() }
                            if let width = data["nativeWidth"] as? Int, let height = data["nativeHeight"] as? Int {
                                android.adbSize = (width, height)
                            } else { android.adbSize = nil }
                            view.size["streaming"] = data["streaming"]
                            view.size["stream"] = data["stream"]
                            if let actual = data["rotation"] as? Int, actual != view.angle {
                                view.cancel()
                                view.angle = actual
                            }
                        }
                        data["rotation"] = view.angle
                        done(reply(["ok": true], meta: data))
                    case "screenshot":
                        guard let jpeg = data["jpeg"] as? String else { throw Failure.message("截图不可用。") }
                        done(imageReply(jpeg))
                    default:
                        if args["action"] != nil {
                            data["action"] = op
                            data["udid"] = view.udid
                            done(described(data))
                        } else {
                            data["ok"] = true
                            done(reply(data))
                        }
                    }
                } catch {
                    if op == "frame" { self.remove(view) }
                    done(toolError(error.localizedDescription))
                }
            }
        }
    }

    private func renderCommand(_ op: String, _ args: Object, _ angle: Int) -> Object {
        var cmd: Object = ["op": op == "capture" ? "capture" : "frame", "rotation": angle]
        if op == "frame" {
            for field in ["width", "height", "since"] { cmd[field] = args[field] }
        }
        return cmd
    }

    private func turn(_ view: Session, angle: Int, automatic: Bool, done: @escaping Callback) {
        let uid = view.udid
        rotating.insert(uid)
        let android = view.android?.device, right = angle == (view.angle + 90) % 360
        management.async {
            let result = Result {
                if let android { try android.rotate(right: right) }
                else { try self.rotate(uid, angle) }
            }
            DispatchQueue.main.async {
                self.rotating.remove(uid)
                do {
                    try result.get()
                    for other in self.sessions.values where other.udid == uid {
                        other.angle = angle
                        other.size = [:]
                    }
                    guard self.sessions[view.token] === view else { throw Failure.message("连接已结束。") }
                    done(automatic ? described(["action": "rotate", "udid": uid, "rotation": angle])
                                   : reply(["ok": true, "rotation": angle]))
                } catch { done(toolError(error.localizedDescription)) }
            }
        }
    }

    private func action(_ view: Session, op: String, args: Object, automatic: Bool, done: @escaping Callback) throws {
        let peers = sessions.values.filter { $0.udid == view.udid }
        if op == "close" {
            remove(view)
            done(reply(["ok": true]))
            return
        }
        if op == "pause" {
            view.mouse?.invalidate()
            view.pauseVideo()
            view.paused = true
            view.lastFrame = nil
            if view.down || view.gesture != nil { view.cancel() }
            return done(reply(["ok": true]))
        }
        if op == "stopTest" {
            guard !automatic, view.physical, view.visible, let test = tests[view.udid],
                  test.owner == view.token, test.job.id == args["testID"] as? String else {
                throw Failure.message("该测试已结束或不属于当前视图。")
            }
            test.job.cancel()
            return done(reply(["ok": true]))
        }
        if ["mouseStart", "mouseStop", "stroke"].contains(op) {
            guard !automatic, view.physical, view.device["transport"] as? String == "wired" else {
                throw Failure.message("鼠标控制需要 USB 连接的真机。")
            }
            if op == "mouseStop" {
                view.mouse?.stop()
                view.mouse = nil
                return done(reply(["ok": true]))
            }
            guard view.visible, view.size["stream"] as? String == "usb",
                  tests[view.udid] == nil else {
                throw Failure.message("请先显示 USB 实时画面，并等待自动测试结束。")
            }
            if op == "mouseStart" {
                guard !peers.contains(where: { $0.mouse != nil }) else {
                    throw Failure.message("该设备已有鼠标连接。")
                }
                let mouse = DeviceMouse(view.udid)
                view.mouse = mouse
                mouse.onDisconnect = { [weak view, weak mouse] in
                    if view?.mouse === mouse { view?.mouse = nil }
                }
                return mouse.start(done)
            }
            guard let mouse = view.mouse, let w = view.size["width"] as? Int, let h = view.size["height"] as? Int else {
                throw Failure.message("请先启用真机鼠标。")
            }
            return try mouse.stroke(args, landscape: w > h, done: done)
        }
        if view.physical && !["frame", "capture", "screenshot", "launch", "test", "cancel"].contains(op) {
            throw Failure.message("真机不支持此模拟器指令。请使用 USB 鼠标或 XCUITest。")
        }
        if op == "frame" { view.paused = false }
        if rotating.contains(view.udid) && !["frame", "cancel", "shutdown"].contains(op) {
            throw Failure.message("设备正在旋转，请稍后重试。")
        }
        if (automatic || ["down", "home", "rotate", "button", "capture", "shutdown"].contains(op)) && !view.visible {
            throw Failure.message("请先显示目标设备的模拟器画面。")
        }
        if automatic {
            guard !peers.contains(where: { $0.down }) else { throw Failure.message("鼠标正在操作模拟器。") }
            if op != "screenshot" && peers.contains(where: { $0.gesture != nil }) {
                throw Failure.message("模拟器正在执行另一手势。")
            }
        } else if ["down", "home", "rotate", "button"].contains(op) {
            for other in peers where other.down || other.gesture != nil { other.cancel() }
        }
        var data: Object = [:]
        switch op {
        case "frame", "screenshot", "capture":
            return try render(view, op: op, args: args, done: done)
        case "shutdown": return powerOff(view, done: done)
        case "tap", "drag": return try view.play(args, done: done)
        case "down", "move", "up":
            if op == "down" || view.down {
                do {
                    try view.send(op, args.filter { $0.key == "x" || $0.key == "y" })
                } catch {
                    remove(view)
                    throw error
                }
            }
        case "cancel": view.cancel()
        case "home": try view.send("home")
        case "rotate":
            let angle = (view.angle + (args["direction"] as? String == "right" ? 90 : 270)) % 360
            return turn(view, angle: angle, automatic: automatic, done: done)
        case "button":
            if view.android == nil, ["back", "recents"].contains(args["button"] as? String ?? "") {
                throw Failure.message("返回和最近任务按键仅适用于 Android 模拟器。")
            }
            data["button"] = args["button"]
            try view.send(op, data)
        case "test":
            guard view.physical, automatic else { throw Failure.message("请指定已显示的真机。") }
            guard tests[view.udid] == nil else { throw Failure.message("真机测试正在运行。") }
            guard !peers.contains(where: { $0.mouse != nil }) else {
                throw Failure.message("请先在真机工具栏关闭鼠标控制，再运行自动测试。")
            }
            guard let steps = args["steps"] as? [Object] else { throw Failure.message("缺少测试步骤。") }
            let job = DeviceTest(total: steps.count)
            tests[view.udid] = (view.token, job)
            view.testResult = nil
            management.async {
                let result = Result { try job.run(view.udid, args) }
                DispatchQueue.main.async {
                    self.tests.removeValue(forKey: view.udid)
                    do {
                        guard !job.cancelled else { throw Failure.message("已请求停止真机测试，请核对当前画面。") }
                        let data = try result.get()
                        view.testResult = ["id": job.id, "message": "真机测试通过 · 共 \(steps.count) 步"]
                        done(described(data))
                    } catch {
                        view.testResult = ["id": job.id, "message": error.localizedDescription]
                        done(toolError(error.localizedDescription))
                    }
                }
            }
            return
        case "launch":
            guard tests[view.udid] == nil else { throw Failure.message("真机测试正在运行。") }
            guard let bundle = args["bundle_id"] as? String else { throw Failure.message("无效的应用标识。") }
            let uid = view.udid, android = view.android?.device
            management.async {
                do {
                    if let android { try android.launch(bundle) }
                    else if view.physical { try Physical.launch(uid, bundle) }
                    else { try Devices.launch(uid, bundle) }
                    done(reply(["action": op, "udid": uid, "sent": true], text: "操作已发送"))
                } catch { done(toolError(error.localizedDescription)) }
            }
            return
        default: throw Failure.message("不支持的模拟器操作。")
        }
        let response: Object
        if automatic {
            data["action"] = op
            data["udid"] = view.udid
            if op == "home" { data["sent"] = true }
            response = described(data)
        } else {
            data["ok"] = true
            response = reply(data)
        }
        if let android = view.android { android.finish(response, done: done) }
        else { done(response) }
    }

    private func status(_ view: Session) -> Object {
        var data = view.info
        let test = tests[view.udid]
        data["testing"] = test != nil
        data["testProgress"] = test?.job.progress
        return data
    }

    func call(_ name: String, _ args: Object, done: @escaping Callback) throws {
        let uid = args["udid"] as? String
        if name == "simulator_devices" || (name == "simulator_viewer" && args["op"] as? String == "devices") {
            management.async {
                var rows: [Object] = [], warnings: [String] = []
                do { rows += try Devices.list() } catch { warnings.append(error.localizedDescription) }
                do { rows += try Android().list() } catch { warnings.append(error.localizedDescription) }
                do { rows += try Physical.list() } catch { warnings.append(error.localizedDescription) }
                let data: Object = ["devices": rows, "warnings": warnings]
                done(name == "simulator_devices" ? described(data) : reply(data))
            }
            return
        }
        switch name {
        case "simulator_viewer":
            let op = args["op"] as? String ?? ""
            if op == "connect" { return try connect(uid, done: done) }
            guard let key = args["session"] as? String, let view = sessions[key] else {
                throw Failure.message("连接已结束，请重新连接。")
            }
            return try action(view, op: op, args: args, automatic: false, done: done)
        case "simulator_status":
            if let view = current(uid) {
                var info = status(view)
                info["sessions"] = sessions.values.map(status)
                return done(described(info))
            }
            if let uid { return done(described(["udid": uid, "state": "disconnected"])) }
        case "simulator_detach":
            if let view = current(uid) {
                remove(view)
                return done(reply(["state": "stopped", "mode": "sidebar", "udid": view.udid], text: "已断开当前设备。"))
            }
            if let uid { return done(described(["udid": uid, "state": "disconnected"])) }
        case "simulator_action":
            let op = args["action"] as? String ?? ""
            if let view = current(uid) { return try action(view, op: op, args: args, automatic: true, done: done) }
            if uid.map(Physical.valid) == true || uid.map(Android.valid) == true || ["button", "capture", "rotate"].contains(op) { throw Failure.message("请先在侧栏打开目标设备。") }
        default: break
        }
        window.async {
            do {
                let data: Object
                switch name {
                case "simulator_window":
                    data = try ExternalWindow.start(uid, mode: args["mode"] as? String ?? "split",
                                                    compact: args["compact"] as? Bool ?? false)
                case "simulator_status", "simulator_detach":
                    data = try ExternalWindow.status(stop: name == "simulator_detach")
                case "simulator_action":
                    guard let uid else { throw Failure.message("请指定设备。") }
                    data = try ExternalWindow.action(uid, args.filter { $0.key != "udid" })
                    if let jpeg = data["jpeg"] as? String { return done(imageReply(jpeg)) }
                default: throw Failure.message("未知的模拟器工具。")
                }
                done(described(data))
            } catch { done(toolError(error.localizedDescription)) }
        }
    }
}
