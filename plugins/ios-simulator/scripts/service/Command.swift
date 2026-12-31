import Foundation

// The optional standalone window CLI shares validation and device management
// with MCP. It never opens a conversation panel.
enum Command {
    static func run(_ arguments: [String]) throws {
        let usage = Failure.message("用法：devices | status | stop | start [--mode split|floating] [--compact] [--udid UUID] | action --udid UUID --event JSON")
        guard let action = arguments.first else { throw usage }
        var options: Object = [:]
        var iterator = arguments.dropFirst().makeIterator()
        while let flag = iterator.next() {
            guard flag.hasPrefix("--") else { throw usage }
            let key = String(flag.dropFirst(2))
            guard options[key] == nil else { throw usage }
            if key == "compact" { options[key] = true }
            else if let value = iterator.next() { options[key] = value }
            else { throw usage }
        }
        let output: Any
        switch action {
        case "devices" where options.isEmpty: output = try Devices.list() + Android().list()
        case "status" where options.isEmpty, "stop" where options.isEmpty:
            output = try ExternalWindow.status(stop: action == "stop")
        case "start":
            try MCP.validate("simulator_window", options)
            output = try ExternalWindow.start(options["udid"] as? String, mode: options["mode"] as? String ?? "split",
                                              compact: options["compact"] as? Bool ?? false)
        case "action":
            guard options.count == 2, let uid = options["udid"] as? String, UUID(uuidString: uid) != nil, let json = options["event"] as? String,
                  let event = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? Object,
                  event["udid"] == nil else { throw usage }
            try MCP.validate("simulator_action", event.merging(["udid": uid]) { _, new in new })
            output = try ExternalWindow.action(uid, event)
        default: throw usage
        }
        let bytes = try JSONSerialization.data(withJSONObject: output, options: .withoutEscapingSlashes)
        print(String(decoding: bytes, as: UTF8.self))
    }
}
