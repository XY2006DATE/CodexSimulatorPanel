import Foundation

protocol TouchInput: AnyObject {
    var timeSinceTouch: TimeInterval { get }
    var isTouching: Bool { get }
    func handle(_ op: String, _ command: Object) throws
    func close()
}

protocol FrameSource: AnyObject {
    func next(_ command: Object, touchAge: TimeInterval) throws -> Object
    func capture(_ command: Object) throws -> Object
}

var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

// Session state, input and gesture timers are owned by the main queue. A
// renderer receives immutable snapshots and never needs the input queue to run.
final class Session {
    let token = UUID().uuidString
    let udid: String
    let device: Object
    let input: TouchInput
    let source: FrameSource
    let images = DispatchQueue(label: "simulator.images", qos: .userInitiated)
    var angle: Int
    var pending: [String: (start: TimeInterval, done: Callback)] = [:]
    var last = uptime
    var lastFrame: TimeInterval?
    var frames = 0
    var size: Object = [:]
    var down: Bool { gesture == nil && input.isTouching }
    var gesture: Gesture?

    var visible: Bool { lastFrame.map { uptime - $0 < 2.5 } ?? false }

    init(device: Object, input: TouchInput, source: FrameSource, angle: Int) throws {
        guard let uid = device["udid"] as? String, UUID(uuidString: uid) != nil else {
            throw Failure.message("指定的模拟器无效。")
        }
        self.udid = uid
        self.device = device.filter { ["udid", "name", "os"].contains($0.key) }
        self.input = input
        self.source = source
        self.angle = angle
    }

    static func open(_ uid: String?) throws -> Session {
        let device = try Devices.target(uid)
        try Devices.boot(device)
        guard let id = device["udid"] as? String, let surface = SPSurfaceCreate(id) else {
            throw Failure.message("无法连接模拟器屏幕。")
        }
        let frames = Frames(surface)
        guard let client = SPInputCreate(id) else {
            throw Failure.message("无法连接模拟器触控，请检查 Xcode 版本。")
        }
        let angle = (try? Devices.orientation(id)) ?? 0
        return try Session(device: device, input: Input(client), source: frames, angle: angle)
    }

    var info: Object {
        var value = device
        value["mode"] = "sidebar"
        value["state"] = "connected"
        value["serverVersion"] = MCP.version
        value["visible"] = visible
        value["rotation"] = angle
        value["frames"] = frames
        return value.merging(size) { _, value in value }
    }

    func send(_ op: String, _ data: Object = [:]) throws {
        var command = data
        command["op"] = op
        if let x = data["x"] as? Double, let y = data["y"] as? Double {
            var point = (x, y)
            for _ in 0..<(angle / 90) { point = (point.1, 1 - point.0) }
            command["x"] = point.0
            command["y"] = point.1
        }
        try input.handle(op, command)
        last = uptime
    }

    func cancel() {
        let previous = gesture
        gesture = nil
        try? send("cancel")
        previous?.done(toolError("自动手势已中断。"))
    }

    func close() {
        if down || gesture != nil { cancel() }
        input.close()
        for job in pending.values { job.done(toolError("画面请求已超时或连接已结束。")) }
        pending.removeAll()
    }

    func play(_ args: Object, done: @escaping Callback) throws {
        guard let x = args["x"] as? Double, let y = args["y"] as? Double else {
            throw Failure.message("触控坐标无效。")
        }
        let drag = args["action"] as? String == "drag"
        let duration = args["duration"] as? Double ?? (drag ? 0.24 : 0.08)
        try send("down", ["x": x, "y": y])
        let job = Gesture(start: uptime, x: x, y: y, ex: args["ex"] as? Double ?? x,
                          ey: args["ey"] as? Double ?? y, duration: duration, drag: drag, done: done)
        gesture = job
        schedule(job, step: 1)
    }

    // A timer per active stroke keeps both the reader and the main queue free.
    // Identity checks make queued ticks harmless after mouse takeover or close.
    private func schedule(_ job: Gesture, step: Int) {
        let due = job.start + job.duration * Double(step) / Double(job.steps)
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, due - uptime)) { [weak self] in
            guard let self, self.gesture === job else { return }
            let elapsed = uptime - job.start
            guard self.visible, elapsed <= job.duration + 0.25 else { self.cancel(); return }
            let index = min(job.steps, max(step, Int(Double(job.steps) * elapsed / job.duration)))
            let t = Double(index) / Double(job.steps)
            do {
                if job.drag {
                    try self.send("move", ["x": job.x + (job.ex - job.x) * t, "y": job.y + (job.ey - job.y) * t])
                }
                if index < job.steps {
                    self.schedule(job, step: index + 1)
                } else {
                    try self.send("up", ["x": job.ex, "y": job.ey])
                    self.gesture = nil
                    job.done(reply(["action": job.drag ? "drag" : "tap", "udid": self.udid, "sent": true],
                                   text: "操作已发送"))
                }
            } catch { self.cancel() }
        }
    }
}

final class Gesture {
    let start, x, y, ex, ey, duration: Double
    let steps: Int
    let drag: Bool
    let done: Callback

    init(start: Double, x: Double, y: Double, ex: Double, ey: Double, duration: Double, drag: Bool, done: @escaping Callback) {
        self.start = start
        self.x = x
        self.y = y
        self.ex = ex
        self.ey = ey
        self.duration = duration
        self.steps = drag ? max(1, Int((60 * duration).rounded())) : 1
        self.drag = drag
        self.done = done
    }
}
