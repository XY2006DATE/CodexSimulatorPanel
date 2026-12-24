// Run with isolated HOME and CFFIXED_USER_HOME to keep the connection marker local.
// The real sidebar and gesture timers run on the main queue. Only the devices,
// renderers and HID clients are replaced. The test driver waits off that queue.
import Foundation

private let pad = "BBBBBBBB-1111-2222-3333-000000000002"
private let phone = "AAAAAAAA-1111-2222-3333-000000000001"
private let point: Object = ["x": 0.125, "y": 0.25]
private let drag: Object = ["x": 0.2, "y": 0.8, "ex": 0.2, "ey": 0.1, "duration": 0.15]

private func check(_ condition: @autoclosure () -> Bool, _ message: String = "Check failed",
                   line: UInt = #line) {
    if !condition() {
        FileHandle.standardError.write(Data("SessionTests.swift:\(line): \(message)\n".utf8))
        exit(1)
    }
}

// A gate makes the ordering checks deterministic. The renderer or power
// operation cannot finish until the driver has inspected the other replies.
private final class Gate {
    private let entered = DispatchSemaphore(value: 0)
    private let release = DispatchSemaphore(value: 0)

    func block() {
        dispatchPrecondition(condition: .notOnQueue(.main))
        entered.signal()
        check(release.wait(timeout: .now() + 5) == .success, "Blocked operation was not released")
    }

    func wait() { check(entered.wait(timeout: .now() + 2) == .success, "Operation did not start") }
    func resume() { release.signal() }
}

private final class FakeInput: TouchInput {
    var commands: [Object] = []
    var closed = false
    private(set) var isTouching = false
    var ops: [String] { commands.map { $0["op"] as! String } }
    var timeSinceTouch: TimeInterval { 0 }

    func handle(_ op: String, _ command: Object) throws {
        dispatchPrecondition(condition: .onQueue(.main))
        check(!closed && command["op"] as? String == op)
        isTouching = op == "down" || op == "move"
        commands.append(command)
    }

    func expire() {
        dispatchPrecondition(condition: .onQueue(.main))
        check(isTouching)
        isTouching = false
    }

    func close() {
        dispatchPrecondition(condition: .onQueue(.main))
        check(!closed)
        isTouching = false
        closed = true
    }
}

private final class FakeSource: FrameSource {
    var gate: Gate?
    var failFrame = false

    func next(_ command: Object, touchAge: TimeInterval) throws -> Object {
        dispatchPrecondition(condition: .notOnQueue(.main))
        gate?.block()
        gate = nil
        if failFrame { throw Failure.message("Test frame failure") }
        let angle = command["rotation"] as! Int
        return ["width": command["width"] ?? 1668, "height": command["height"] ?? 2420,
                "jpeg": "test-frame-\(angle)"]
    }

    func capture(_ command: Object) throws -> Object {
        dispatchPrecondition(condition: .notOnQueue(.main))
        throw Failure.message("Test storage failure")
    }
}

private final class ViewFixture {
    let input = FakeInput()
    let source = FakeSource()
    let view: Session

    init(_ uid: String = pad) {
        let device: Object = ["udid": uid, "name": "Mock", "os": "iOS", "private": "never-export"]
        view = try! Session(device: device, input: input, source: source, angle: 0)
    }

    func pauseRender() -> Gate {
        let gate = Gate()
        view.images.sync { source.gate = gate }
        return gate
    }
}

private final class Pending {
    private let semaphore = DispatchSemaphore(value: 0)
    private var result: Object?

    func finish(_ value: Object) {
        check(result == nil, "Duplicate reply")
        result = value
        semaphore.signal()
    }

    @discardableResult
    func wait(error: Bool = false, line: UInt = #line) -> Object {
        check(semaphore.wait(timeout: .now() + 2) == .success, "Missing or blocked reply", line: line)
        let value = result!
        check((value["isError"] as? Bool ?? false) == error, "Unexpected reply \(value)", line: line)
        return value
    }
}

private final class Rig {
    private let sidebar: Sidebar

    init(_ fixtures: [ViewFixture], shutdown: @escaping (String) throws -> Void = { _ in
        check(false, "Unexpected device shutdown")
    }) {
        var waiting = fixtures
        sidebar = Sidebar(open: { uid in
            dispatchPrecondition(condition: .notOnQueue(.main))
            check(!waiting.isEmpty, "Unexpected connection")
            let view = waiting.removeFirst().view
            check(view.udid == uid)
            return view
        }, shutdown: shutdown, rotate: { uid, angle in
            dispatchPrecondition(condition: .notOnQueue(.main))
            check(uid == pad && [0, 90, 180, 270].contains(angle))
        })
        for fixture in fixtures {
            let answer = issue("simulator_viewer", ["op": "connect", "udid": fixture.view.udid]).wait()
            let meta = answer["_meta"] as! Object
            check(meta["session"] as? String == fixture.view.token)
            check(meta["frameIDs"] as? Bool == true && meta["frameBounds"] as? Bool == true)
            check((answer["structuredContent"] as! Object)["private"] == nil)
        }
    }

    func issue(_ name: String, _ args: Object = [:]) -> Pending {
        let pending = Pending()
        DispatchQueue.main.async {
            do { try self.sidebar.call(name, args, done: pending.finish) }
            catch { pending.finish(toolError(error.localizedDescription)) }
        }
        return pending
    }

    func send(_ fixture: ViewFixture, _ op: String, _ args: Object = [:]) -> Pending {
        var command = args
        command["op"] = op
        command["session"] = fixture.view.token
        return issue("simulator_viewer", command)
    }

    func action(_ fixture: ViewFixture, _ op: String, _ args: Object = [:]) -> Pending {
        var command = args
        command["action"] = op
        command["udid"] = fixture.view.udid
        return issue("simulator_action", command)
    }

    func reap() { DispatchQueue.main.sync { sidebar.reap() } }
    func close() { DispatchQueue.main.sync { sidebar.closeAll() } }
}

@main
private enum SessionTests {
    static func main() {
        DispatchQueue.global(qos: .userInitiated).async {
            independentQueues()
            takeover()
            orientation()
            visibilityAndRecovery()
            stalledRender()
            detachWithoutShutdown()
            shutdownAndTeardown()
            print("PASS: independent touch and render, gestures, rotations, visibility, recovery and shutdown")
            exit(0)
        }
        dispatchMain()
    }

    private static func independentQueues() {
        let a = ViewFixture()
        let rig = Rig([a])
        defer { rig.close() }
        rig.send(a, "frame").wait()
        let gate = a.pauseRender()
        let frame = rig.send(a, "frame")
        gate.wait()
        rig.send(a, "frame").wait(error: true) // no unbounded backlog
        for op in ["down", "move", "up"] { rig.send(a, op, point).wait() }
        rig.action(a, "drag", drag).wait()
        DispatchQueue.main.sync {
            let ops = a.input.ops
            check(ops.prefix(4) == ["down", "move", "up", "down"] && ops.suffix(2) == ["move", "up"])
            check(a.view.frames == 1 && a.view.pending["frame"] != nil)
        }
        gate.resume()
        frame.wait()
        let long = rig.action(a, "drag", drag.merging(["duration": 1.0]) { _, value in value })
        for _ in 0..<3 { rig.send(a, "frame").wait() }
        DispatchQueue.main.sync { check(a.view.frames == 5 && a.view.gesture != nil) }
        rig.send(a, "cancel").wait()
        long.wait(error: true)
    }

    private static func takeover() {
        let a = ViewFixture(), b = ViewFixture()
        let rig = Rig([a, b])
        defer { rig.close() }
        rig.send(a, "frame").wait()
        rig.send(b, "frame").wait()
        let auto = rig.action(b, "drag", drag)
        rig.action(b, "tap", point).wait(error: true)
        rig.send(a, "down", point).wait()
        auto.wait(error: true)
        rig.action(b, "home").wait(error: true)
        rig.send(a, "up", point).wait()
        // Allow the old scheduled tick to run. It must not send an extra up.
        let tick = DispatchSemaphore(value: 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { tick.signal() }
        check(tick.wait(timeout: .now() + 2) == .success)
        DispatchQueue.main.sync {
            check(a.input.ops == ["down", "up"])
            check(b.input.ops.first == "down" && b.input.ops.last == "cancel" && !b.input.ops.contains("up"))
        }
        // The native watchdog releases a lost mouse-up independently. Late events
        // from that stroke cannot create a new tap or block the next action.
        rig.send(a, "down", point).wait()
        DispatchQueue.main.sync { a.input.expire() }
        rig.send(a, "move", point).wait()
        rig.send(a, "up", point).wait()
        rig.action(b, "home").wait()
        DispatchQueue.main.sync {
            check(a.input.ops.last == "down" && b.input.ops.last == "home")
        }
    }

    private static func orientation() {
        let a = ViewFixture(), b = ViewFixture()
        let rig = Rig([a, b])
        defer { rig.close() }
        rig.send(a, "frame").wait()
        rig.send(b, "frame").wait()
        let positions = [(90, 0.25, 0.875), (180, 0.875, 0.75), (270, 0.75, 0.125), (0, 0.125, 0.25)]
        for (angle, x, y) in positions {
            let gate = a.pauseRender()
            let old = rig.send(a, "frame")
            gate.wait()
            rig.send(b, "rotate", ["direction": "right"]).wait()
            gate.resume()
            let meta = old.wait()["_meta"] as! Object
            check(meta["rotation"] as? Int == angle && meta["jpeg"] as? String == "test-frame-\(angle)")
            rig.send(a, "down", point).wait()
            rig.send(a, "up", point).wait()
            rig.action(a, "tap", point).wait()
            DispatchQueue.main.sync {
                check(a.view.angle == angle && b.view.angle == angle)
                check(a.input.ops.suffix(4) == ["down", "up", "down", "up"])
                for command in a.input.commands.suffix(4) {
                    check(command["x"] as? Double == x && command["y"] as? Double == y)
                }
            }
        }
    }

    private static func visibilityAndRecovery() {
        let a = ViewFixture(), b = ViewFixture(phone)
        let rig = Rig([a, b])
        defer { rig.close() }
        for op in ["home", "capture", "shutdown"] { rig.send(a, op).wait(error: true) }
        rig.action(a, "tap", point).wait(error: true)
        let frame = rig.send(a, "frame", ["width": 680, "height": 900]).wait()
        check((frame["content"] as! [Object]).isEmpty)
        rig.send(a, "capture").wait(error: true)
        let shot = rig.action(a, "screenshot").wait()
        check((shot["content"] as! [Object]).first?["type"] as? String == "image")
        let info = rig.issue("simulator_status").wait()["structuredContent"] as! Object
        check(info["visible"] as? Bool == true && info["width"] as? Int == 680 && info["frames"] as? Int == 1)
        check(info["session"] == nil && info["jpeg"] == nil && info["private"] == nil)
        let movement = rig.action(a, "drag", drag)
        DispatchQueue.main.sync { a.view.lastFrame = uptime - 3 }
        movement.wait(error: true)
        DispatchQueue.main.sync { check(a.input.ops.last == "cancel" && !a.input.ops.contains("up")) }
        rig.send(a, "down", point).wait(error: true)
        rig.send(a, "shutdown").wait(error: true)
        rig.send(a, "frame").wait()
        a.view.images.sync { a.source.failFrame = true }
        rig.send(a, "frame").wait(error: true)
        rig.send(a, "frame").wait(error: true)
        rig.send(b, "frame").wait()
        DispatchQueue.main.sync {
            check(a.input.closed && !b.input.closed)
            b.view.last = uptime - 121
        }
        rig.reap()
        rig.send(b, "frame").wait(error: true)
        DispatchQueue.main.sync { check(b.input.closed) }
    }

    private static func stalledRender() {
        let a = ViewFixture(), b = ViewFixture(phone)
        let rig = Rig([a, b])
        defer { rig.close() }
        rig.send(a, "frame").wait()
        let gate = a.pauseRender()
        let request = rig.send(a, "frame")
        gate.wait()
        rig.send(a, "down", point).wait()
        DispatchQueue.main.sync { a.view.pending["frame"]!.start -= 9 }
        rig.reap()
        check(request.wait(error: true)["_meta"] == nil)
        rig.send(b, "frame").wait()
        gate.resume()
        // Drain both queues. Pending.finish checks that the late render never
        // delivers a second reply after the timeout, even if it succeeded.
        a.view.images.sync {}
        DispatchQueue.main.sync {
            check(a.input.closed && a.input.ops.last == "cancel" && !b.input.closed)
            check(a.view.pending.isEmpty && a.view.frames == 1)
        }
    }

    private static func detachWithoutShutdown() {
        let a = ViewFixture(), b = ViewFixture()
        let rig = Rig([a, b])
        defer { rig.close() }
        rig.send(a, "frame").wait()
        rig.send(b, "frame").wait()
        rig.send(a, "down", point).wait()
        rig.send(a, "close").wait()
        rig.send(a, "frame").wait(error: true)
        DispatchQueue.main.sync {
            check(a.input.closed && a.input.ops == ["down", "cancel"])
            check(!b.input.closed)
        }
        rig.send(b, "frame").wait()
        rig.issue("simulator_detach").wait()
        DispatchQueue.main.sync { check(b.input.closed) }
    }

    private static func shutdownAndTeardown() {
        let a = ViewFixture(), b = ViewFixture(), other = ViewFixture(phone)
        let power = Gate()
        let rig = Rig([a, b, other]) { uid in check(uid == pad); power.block() }
        for fixture in [a, b, other] { rig.send(fixture, "frame").wait() }
        let gate = a.pauseRender()
        let pending = rig.send(a, "frame")
        gate.wait()
        rig.send(b, "down", point).wait()
        let shutdown = rig.send(a, "shutdown")
        power.wait()
        rig.issue("simulator_viewer", ["op": "connect", "udid": pad.lowercased()]).wait(error: true)
        rig.send(b, "shutdown").wait(error: true)
        rig.send(other, "home").wait()
        DispatchQueue.main.sync {
            check(a.input.closed && b.input.closed && !other.input.closed)
            check(b.input.ops == ["down", "cancel"])
        }
        gate.resume()
        check(pending.wait(error: true)["_meta"] == nil)
        power.resume()
        let data = shutdown.wait()["structuredContent"] as! Object
        check(data["state"] as? String == "Shutdown" && data["udid"] as? String == pad)
        let automatic = rig.action(other, "drag", drag)
        rig.close()
        automatic.wait(error: true)
        DispatchQueue.main.sync { check(other.input.closed && other.input.ops.last == "cancel") }
    }
}
