import Foundation
import Darwin

// The host supplies one newline-delimited stdio stream. Encode images off the
// input path. Only the final write of an already encoded line is serialized.
final class Transport {
    private let writer = DispatchQueue(label: "simulator.stdout", qos: .userInitiated)
    private let encoder = DispatchQueue(label: "simulator.jpegResponse", qos: .userInitiated)
    private let pending = DispatchGroup()
    private let capacity = DispatchSemaphore(value: 32)
    private let sidebar: Sidebar

    init(_ sidebar: Sidebar) { self.sidebar = sidebar }

    private func write(_ message: Object, image: Bool = false) {
        let encode = {
            autoreleasepool {
                do {
                    var line = try JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes)
                    line.append(10)
                    let bytes = line
                    self.writer.async {
                        do { try FileHandle.standardOutput.write(contentsOf: bytes) }
                        catch { DispatchQueue.main.async { self.sidebar.closeAll(); exit(0) } }
                        self.capacity.signal()
                        self.pending.leave()
                    }
                } catch {
                    DispatchQueue.main.async { self.sidebar.closeAll(); exit(1) }
                }
            }
        }
        if image { encoder.async { encode() } } else { encode() }
    }

    private func invalid(_ id: Any, _ code: Int, _ message: String) {
        let error: Object = ["code": code, "message": message]
        write(["jsonrpc": "2.0", "id": id, "error": error])
    }

    private func accept(_ line: String) {
        guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8), options: .fragmentsAllowed) else {
            return invalid(NSNull(), -32700, "Parse error")
        }
        guard let request = json as? Object,
              request["jsonrpc"] as? String == "2.0", let method = request["method"] as? String else {
            return invalid(NSNull(), -32600, "Invalid request")
        }
        guard let id = request["id"] else {
            // Notifications must never trigger a device operation.
            capacity.signal()
            pending.leave()
            return
        }
        if !(id is String) {
            guard let number = id as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  !CFNumberIsFloatType(number) else { return invalid(NSNull(), -32600, "Invalid request") }
        }
        guard let params = (request["params"] ?? Object()) as? Object else {
            return invalid(id, -32602, "Invalid parameters")
        }
        let version = (params["_meta"] as? Object)?["io.modelcontextprotocol/protocolVersion"] as? String
        let done: Callback = { value in
            var result = value
            if version == "2026-07-28" { result["resultType"] = "complete" }
            let image = (result["_meta"] as? Object)?["jpeg"] != nil ||
                (result["content"] as? [Object])?.first?["type"] as? String == "image"
            self.write(["jsonrpc": "2.0", "id": id, "result": result], image: image)
        }
        do {
            if let value = try MCP.handle(method, params, dispatch: { name, args in
                // FIFO delivery to the input owner; frame work is sent away
                // immediately, so the next touch need not wait for its result.
                DispatchQueue.main.async {
                    do { try self.sidebar.call(name, args, done: done) }
                    catch { done(toolError(error.localizedDescription)) }
                }
            }) { done(value) }
        } catch RPCError.invalidParams { invalid(id, -32602, "Invalid parameters") }
        catch RPCError.methodNotFound { invalid(id, -32601, "Method not found") }
        catch { invalid(id, -32603, "Internal error") }
    }

    func read() {
        while let line = readLine() {
            capacity.wait()
            pending.enter()
            autoreleasepool { accept(line) }
        }
        DispatchQueue.main.async {
            self.sidebar.closeAll()
            self.pending.notify(queue: .main) { exit(0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { exit(0) }
        }
    }
}

@main
enum Server {
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        umask(0o077)
        if CommandLine.arguments.count > 1 {
            do { try Command.run(Array(CommandLine.arguments.dropFirst())) }
            catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
            return
        }
        MCP.prepareResources()
        let sidebar = Sidebar()
        let transport = Transport(sidebar)
        let reap = DispatchSource.makeTimerSource(queue: .main)
        reap.schedule(deadline: .now() + 1, repeating: 1)
        reap.setEventHandler { sidebar.reap() }
        reap.resume()
        DispatchQueue.global(qos: .userInitiated).async { transport.read() }
        withExtendedLifetime(reap) { dispatchMain() }
    }
}
