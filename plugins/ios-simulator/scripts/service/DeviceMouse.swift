import Foundation
import Darwin

// Use libusbmuxd only for the explicitly selected USB device. No listening
// port on the Mac and no forwarding to a LAN address.
private enum USBMux {
    typealias Find = @convention(c) (UnsafePointer<CChar>, UnsafeMutableRawPointer) -> Int32
    typealias Connect = @convention(c) (UInt32, UInt16) -> Int32
    static let api: (Find, Connect)? = {
        for prefix in ["/opt/homebrew", "/usr/local"] {
            guard let lib = dlopen(prefix + "/lib/libusbmuxd-2.0.dylib", RTLD_LOCAL | RTLD_NOW),
                  let find = dlsym(lib, "usbmuxd_get_device_by_udid"),
                  let connect = dlsym(lib, "usbmuxd_connect") else { continue }
            return (unsafeBitCast(find, to: Find.self), unsafeBitCast(connect, to: Connect.self))
        }
        return nil
    }()

    static func connect(_ uid: String, port: UInt16) throws -> Int32 {
        guard let (find, connect) = api else { throw Failure.message("启用鼠标需要安装 libusbmuxd。") }
        // The first field of usbmuxd_device_info_t is the 32-bit device handle.
        var info = [UInt32](repeating: 0, count: 128)
        guard find(uid, &info) == 1 else { throw Failure.message("请用 USB 连接选中的真机。") }
        return connect(info[0], port)
    }
}

// Lifecycle and admission are owned by the main queue. Xcode startup,
// keepalives and strokes use one serial worker, independent of USB video.
final class DeviceMouse {
    private let queue = DispatchQueue(label: "panel.mouse", qos: .userInitiated)
    private let child = Process()
    private let uid: String
    private let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private let lock = NSLock()
    private var stopped = false
    private var epoch = 0
    private var fd: Int32 = -1
    private var busy = false
    private(set) var ready = false
    var onDisconnect: (() -> Void)?

    init(_ uid: String) { self.uid = uid }

    func invalidate() {
        lock.lock()
        epoch &+= 1
        lock.unlock()
    }

    func stop() {
        ready = false
        lock.lock()
        if stopped { lock.unlock(); return }
        stopped = true
        lock.unlock()
        queue.async {
            if self.fd >= 0 { Darwin.close(self.fd); self.fd = -1 }
            if self.child.isRunning {
                self.child.terminate()
                self.queue.asyncAfter(deadline: .now() + 4) {
                    if self.child.isRunning { kill(self.child.processIdentifier, SIGKILL) }
                }
            }
        }
    }

    private func exchange(_ message: Object, expected: Int? = nil) throws {
        var bytes = try JSONSerialization.data(withJSONObject: message)
        bytes.append(10)
        let failure = Failure.message("真机鼠标连接中断，请重新启用并核对画面。")
        lock.lock()
        guard !stopped, expected == nil || epoch == expected else {
            lock.unlock()
            throw Failure.message("手势已取消。")
        }
        let sent = bytes.withUnsafeBytes { Darwin.send(fd, $0.baseAddress!, bytes.count, 0) }
        lock.unlock()
        var answer: UInt8 = 0
        guard sent == bytes.count, Darwin.recv(fd, &answer, 1, 0) == 1, answer == 75 else { throw failure }
    }

    private func ping() {
        queue.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.fd >= 0 else { return }
            do { try self.exchange(["ping": true]); self.ping() }
            catch { DispatchQueue.main.async { self.stop(); self.onDisconnect?() } }
        }
    }

    private func launch() throws {
        let fm = FileManager.default
        let port = UInt16.random(in: 49152...65535)
        let secret = UUID().uuidString
        guard USBMux.api != nil else { throw Failure.message("启用鼠标需要安装 libusbmuxd。") }
        try Physical.awaitConnection(uid)
        guard !lock.withLock({ stopped }) else { throw Failure.message("已取消鼠标连接。") }
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let plan: Object = ["port": Int(port), "secret": secret]
        try JSONSerialization.data(withJSONObject: plan).write(to: dir.appendingPathComponent("plan.json"))
        child.executableURL = URL(fileURLWithPath: "/bin/bash")
        child.arguments = ["scripts/uitest/run.sh", uid, dir.path, "mouse"]
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        let work = dir
        child.terminationHandler = { _ in try? FileManager.default.removeItem(at: work) }
        try child.run()
        let deadline = uptime + 75
        while uptime < deadline {
            if lock.withLock({ stopped }) { throw Failure.message("已取消鼠标连接。") }
            if !child.isRunning {
                if child.terminationStatus == 2 { throw Failure.message("请安装 XcodeGen 后重试。") }
                if child.terminationStatus == 3 { throw Failure.message("请检查 Xcode 通配开发描述文件。") }
                break
            }
            fd = try USBMux.connect(uid, port: port)
            if fd >= 0 {
                _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
                var one: Int32 = 1, timeout = timeval(tv_sec: 5, tv_usec: 0)
                setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout.size(ofValue: one)))
                setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
                try exchange(["secret": secret])
                ping()
                return
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        throw Failure.message("鼠标启动失败，请检查 USB、手机解锁、开发者模式和 Xcode 签名。")
    }

    func start(_ done: @escaping Callback) {
        queue.async {
            let result = Result { try self.launch() }
            if case .failure = result, !self.child.isRunning { try? FileManager.default.removeItem(at: self.dir) }
            DispatchQueue.main.async {
                do {
                    try result.get()
                    guard !self.stopped else { throw Failure.message("已断开鼠标连接。") }
                    self.ready = true
                    done(reply(["ok": true]))
                } catch {
                    self.stop()
                    self.onDisconnect?()
                    done(toolError(error.localizedDescription))
                }
            }
        }
    }

    func stroke(_ args: Object, landscape: Bool, done: @escaping Callback) throws {
        guard ready, !busy else { throw Failure.message("请等待上次鼠标操作完成。") }
        var data = args.filter { ["x", "y", "ex", "ey", "duration"].contains($0.key) }
        data["landscape"] = landscape
        let packet = data, current = epoch
        busy = true
        queue.async {
            let result = Result { try self.exchange(packet, expected: current) }
            DispatchQueue.main.async {
                self.busy = false
                do { try result.get(); done(reply(["ok": true])) }
                catch {
                    if self.epoch == current { self.stop(); self.onDisconnect?() }
                    done(toolError(error.localizedDescription))
                }
            }
        }
    }
}
