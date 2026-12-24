import AppKit

/// Only the private, per-run directory is used. Commands never target the Mac cursor.
final class SimulatorActions {
    private struct Command: Decodable {
        let id, udid, action: String
        let expires: Double
        let x, y, ex, ey, duration: Double?
    }

    private let request: URL
    private let response: URL
    private let udid: String
    private let client: UnsafeMutableRawPointer
    private var activeID: String?
    private var finger = CGPoint.zero

    init(run: URL, udid: String, client: UnsafeMutableRawPointer) {
        self.udid = udid
        self.client = client
        request = run.appendingPathComponent("command.json")
        response = run.appendingPathComponent("response.json")
    }

    private func reply(_ id: String, _ message: String? = nil) {
        let data: [String: Any] = ["id": id, "ok": message == nil, "message": message ?? ""]
        try? JSONSerialization.data(withJSONObject: data).write(to: response, options: .atomic)
    }

    func cancel() {
        guard let id = activeID else { return }
        activeID = nil
        SPInputSend(client, finger.x, finger.y, 2)
        reply(id, "鼠标已接管或面板已隐藏，本次自动操作已中断。")
    }

    /// Called on the main queue after checking the floating window, also while a gesture runs.
    func poll(visible: Bool, occupied: Bool) {
        if !visible || occupied { cancel() }
        guard FileManager.default.fileExists(atPath: request.path),
              let data = try? Data(contentsOf: request) else { return }
        try? FileManager.default.removeItem(at: request)
        guard data.count < 4096, let cmd = try? JSONDecoder().decode(Command.self, from: data) else { return }
        guard cmd.udid == udid, cmd.expires >= Date().timeIntervalSince1970,
              visible, !occupied, activeID == nil else {
            reply(cmd.id, "面板已隐藏、操作超时或鼠标正在使用。")
            return
        }
        switch cmd.action {
        case "launch", "screenshot":
            // The local CLI checks the UDID and performs these two simctl operations itself.
            reply(cmd.id)
        case "home":
            SPInputHome(client)
            reply(cmd.id)
        case "tap", "drag":
            let drag = cmd.action == "drag"
            let duration = cmd.duration ?? (drag ? 0.24 : 0.08)
            guard let x = cmd.x, let y = cmd.y, let ex = drag ? cmd.ex : x,
                  let ey = drag ? cmd.ey : y, [x,y,ex,ey].allSatisfy({ (0...1).contains($0) }),
                  (0.05...2).contains(duration) else {
                reply(cmd.id, "手势参数超出范围。")
                return
            }
            activeID = cmd.id
            finger = CGPoint(x: x, y: y)
            SPInputSend(client, x, y, 0)
            let steps = drag ? Int(ceil(duration * 60)) : 1
            for i in 1...steps {
                let t = Double(i) / Double(steps)
                DispatchQueue.main.asyncAfter(deadline: .now() + t * duration) { [weak self] in
                    guard let self, self.activeID == cmd.id else { return }
                    self.finger = CGPoint(x: x + (ex-x)*t, y: y + (ey-y)*t)
                    if drag { SPInputSend(self.client, self.finger.x, self.finger.y, 1) }
                    if i == steps {
                        SPInputSend(self.client, ex, ey, 2)
                        self.activeID = nil
                        self.reply(cmd.id)
                    }
                }
            }
        default:
            reply(cmd.id, "操作不受支持。")
        }
    }
}
