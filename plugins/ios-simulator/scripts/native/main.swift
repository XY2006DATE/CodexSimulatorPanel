import AppKit
import ApplicationServices
import MetalKit

let args = CommandLine.arguments
guard (6...8).contains(args.count), args[1] == "dock", UUID(uuidString: args[2]) != nil else { exit(2) }
let options = args.dropFirst(5).dropLast()
guard options.allSatisfy({ $0 == "--floating" || $0 == "--compact" }) else { exit(2) }
let forceCompact = options.contains("--compact")
var floating = options.contains("--floating")
let udid = args[2], name = args[3], os = args[4]
let run = URL(fileURLWithPath: args[args.count - 1], isDirectory: true)
let manager = FileManager.default
let started = CACurrentMediaTime()
func report(_ state: String, _ extra: [String: Any] = [:]) {
    var object: [String: Any] = ["state": state, "name": name, "udid": udid, "os": os]
    object.merge(extra) { _, b in b }
    if let data = try? JSONSerialization.data(withJSONObject: object) {
        try? data.write(to: run.appendingPathComponent("status.json"), options: .atomic)
    }
}

func fail(_ text: String) -> Never {
    report("error", ["message": text])
    exit(1)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
guard AXIsProcessTrusted() else { fail("当前进程没有辅助功能权限，无法定位 Codex 窗口。") }
guard let source = SPSurfaceCreate(udid), let first = SPSurfaceCopy(source) else {
    fail("无法连接 CoreSimulator 屏幕，请检查设备是否已启动。")
}
guard let input = SPInputCreate(udid) else { fail("无法连接模拟器触控，请检查 Xcode 版本。") }
let display: Display
do { display = try Display(source: source, first: first) }
catch PanelIssue.message(let text) { fail(text) }
catch { fail("Metal 初始化失败。") }

let phone = Phone(display: display, client: input, name: name, os: os, udid: udid)
let commands = SimulatorActions(run: run, udid: udid, client: input)
phone.touch.onUserInput = { commands.cancel() }
let panel = NSPanel(contentRect: phone.bounds, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
panel.title = "iOS Simulator • " + name
panel.identifier = .init("NativeSimulator")
panel.isReleasedWhenClosed = false
panel.hidesOnDeactivate = false
panel.becomesKeyOnlyIfNeeded = true
panel.acceptsMouseMovedEvents = true
panel.hasShadow = false
panel.animationBehavior = .none
panel.contentView = phone

@MainActor func configureWindow() {
    panel.isFloatingPanel = floating
    panel.isMovable = floating
    panel.isMovableByWindowBackground = floating
    panel.level = floating ? .floating : .normal
    panel.collectionBehavior = floating
        ? [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        : [.moveToActiveSpace, .ignoresCycle]
    panel.isOpaque = !floating
    panel.backgroundColor = floating ? .clear : .textBackgroundColor
    phone.floating = floating
}

let locator = HostLocator()
var end = false
var shown = false
var ready = false
var lastReport: CFTimeInterval = 0
var lastLive: CFTimeInterval = started
var lastCount = 0
var lastPresented = 0
var presentationRate = 0
var sampledAt = started
var rate = 0
var lastRect = CGRect.zero
var location: FloatPosition.Location?
var resetPosition = false
var trackingResizeUntil: CFTimeInterval = 0

var switching = false
var layoutStarted = started
var initialCount = 0
var hostWidth = 0
var beforeWidth = 0
var leftFullScreen = false
var clearance = 0

@MainActor func show(_ position: FloatPosition?) {
    guard !end else { return }
    guard let position, let primary = NSScreen.screens.first else {
        if shown {
            commands.cancel()
            phone.touch.cancelTouch()
            display.isPaused = true
            panel.orderOut(nil)
            shown = false
            lastReport = 0
        }
        return
    }
    let bounds = position.rect
    let rect = CGRect(x: bounds.minX, y: primary.frame.maxY - bounds.maxY,
                      width: bounds.width, height: bounds.height)
    location = position.location
    // Only snap on a layout change or explicit reset. A manual drag survives
    // tab changes and switching to another application and back.
    if rect != lastRect || resetPosition || (!floating && panel.frame != rect) {
        resetPosition = false
        phone.touch.cancelTouch()
        commands.cancel()
        panel.setFrame(rect, display: true)
        phone.needsLayout = true
        phone.layoutSubtreeIfNeeded()
        lastRect = rect
        trackingResizeUntil = CACurrentMediaTime() + 0.32
    }
    if !shown {
        panel.orderFrontRegardless()
        display.isPaused = false
        lastCount = display.count
        lastPresented = display.presentedCount
        lastLive = CACurrentMediaTime()
        sampledAt = lastLive
        lastReport = 0
        shown = true
    }
}

@MainActor func terminate(_ error: String? = nil) {
    guard !end else { return }
    show(nil)
    end = true
    locator.release { result in
        SPInputClose(input)
        SPSurfaceClose(source)
        if let error {
            report("error", ["message": error, "restore": result])
        } else {
            report("stopped", ["restore": result])
        }
        app.terminate(nil)
    }
}
phone.onStop = { terminate() }
phone.onResetPosition = { resetPosition = true }
phone.onChangeMode = { newValue in
    guard !end, !switching, floating != newValue else { return }
    switching = true
    show(nil)
    report("switching")
    locator.release { result in
        guard !end else { return }
        if result == "failed" { terminate("未能恢复 Codex 窗口，已停止切换。"); return }
        floating = newValue
        configureWindow()
        layoutStarted = CACurrentMediaTime()
        initialCount = display.presentedCount
        resetPosition = true
        ready = false
        switching = false
    }
}

@MainActor func tick() {
    guard !end else { return }
    let now = CACurrentMediaTime()
    if manager.fileExists(atPath: run.appendingPathComponent("stop").path) { terminate(); return }
    if switching { return }
    if let host = NSWorkspace.shared.frontmostApplication,
       HostLocator.hosts.contains(host.bundleIdentifier ?? "") {
        let pid = host.processIdentifier
        locator.locate(pid, floating: floating, aspect: display.imageSize.height / display.imageSize.width,
                       small: forceCompact) { result in
            guard !end, !switching else { return }
            if case .failure(let error) = result {
                terminate((error as? LayoutIssue)?.message ?? "无法完成并排布局。")
                return
            }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { show(nil); return }
            let layout = try? result.get()
            if let layout {
                clearance = Int(floor(layout.position.rect.minX - layout.frame.maxX))
                hostWidth = Int(layout.frame.width)
                beforeWidth = Int(layout.initialWidth)
                leftFullScreen = layout.leftFullScreen
            }
            show(layout?.position)
            // Follow moving windows faster during live resize.
            if shown && CACurrentMediaTime() < trackingResizeUntil {
                timer.fireDate = Date(timeIntervalSinceNow: 1.0 / 40.0)
            }
            commands.poll(visible: shown && panel.occlusionState.contains(.visible),
                          occupied: phone.touch.hasContact)
        }
    } else {
        show(nil)
    }
    if !ready && now - layoutStarted > 22 {
        terminate(shown ? "未收到 Metal 画面，请检查窗口可见性。" : "请让 Codex 主窗口位于前台，并留出显示手机的空间。")
        return
    }
    if shown && display.count > lastCount {
        lastLive = now
        if now - sampledAt >= 1 {
            rate = Int((Double(display.count - lastCount) / (now - sampledAt)).rounded())
            let presented = display.presentedCount
            presentationRate = Int((Double(presented - lastPresented) / (now - sampledAt)).rounded())
            lastPresented = presented
            sampledAt = now
            lastCount = display.count
        }
    }
    if shown && now - lastLive > 10 { terminate(); return }
    if !shown && ready && now - lastLive > 600 { terminate(); return }
    if display.presentedCount > initialCount && now - lastReport >= 2 {
        ready = true
        lastReport = now
        report("docked", ["visible": shown && panel.isVisible && panel.occlusionState.contains(.visible), "renderer": "Metal",
                          "mode": floating ? "floating" : "split", "forceCompact": forceCompact, "layoutVersion": 2,
                          "leftFullScreen": leftFullScreen, "hostWidth": hostWidth,
                          "originalWidth": beforeWidth, "gap": clearance,
                          "placement": location?.rawValue ?? "hidden",
                          "submitted": display.count, "renderFPS": shown ? rate : 0,
                          "presented": display.presentedCount, "presentFPS": shown ? presentationRate : 0,
                          "surface": [Int(display.imageSize.width), Int(display.imageSize.height)],
                          "panel": [Int(lastRect.width), Int(lastRect.height)],
                          "display": [Int(display.frame.width),Int(display.frame.height)]])
    }
}

final class LayoutMonitor: NSObject {
    var callback: (@MainActor () -> Void)?
    @MainActor @objc func check(_ timer: Timer) { callback?() }
}
let shutdownHandlers = [SIGTERM, SIGINT, SIGHUP].map { sig -> DispatchSourceSignal in
    signal(sig, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    source.setEventHandler { DispatchQueue.main.async { terminate() } }
    source.resume()
    return source
}
let monitor = LayoutMonitor()
monitor.callback = tick
DispatchQueue.main.async { configureWindow() }
let timer = Timer(timeInterval: 0.12, target: monitor, selector: #selector(LayoutMonitor.check(_:)), userInfo: nil, repeats: true)
RunLoop.main.add(timer, forMode: .common)
app.run()
