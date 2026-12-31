import AppKit
import IOSurface

// Sample a fixed grid in the live device framebuffer. The score excludes time,
// tab bars and the animated sky so those cannot pass a broken gesture test.
private struct Frame {
    static let width = 130, height = 280
    let pixels: [UInt8]

    init(source: UnsafeMutableRawPointer, label: String) throws {
        guard let surface = SPSurfaceCopy(source), IOSurfaceGetBytesPerElement(surface) == 4,
              IOSurfaceLock(surface, .readOnly, nil) == KERN_SUCCESS else {
            throw PanelIssue.message("Missing simulator framebuffer")
        }
        defer { IOSurfaceUnlock(surface, .readOnly, nil) }
        let base = IOSurfaceGetBaseAddress(surface).assumingMemoryBound(to: UInt8.self)
        let stride = IOSurfaceGetBytesPerRow(surface)
        let w = IOSurfaceGetWidth(surface), h = IOSurfaceGetHeight(surface)
        var grid = [UInt8]()
        grid.reserveCapacity(Self.width * Self.height)
        for y in 0..<Self.height {
            let row = base + y * h / Self.height * stride
            for x in 0..<Self.width {
                let p = row + x * w / Self.width * 4
                grid.append(UInt8((Int(p[0]) + 2 * Int(p[1]) + Int(p[2])) / 4))
            }
        }
        pixels = grid
        if let output = ProcessInfo.processInfo.environment["SP_MOUSE_OUTPUT"] {
            let url = URL(fileURLWithPath: output).appendingPathComponent(label + ".png")
            let provider = CGDataProvider(data: Data(grid) as CFData)!
            let image = CGImage(width: Self.width, height: Self.height, bitsPerComponent: 8,
                                bitsPerPixel: 8, bytesPerRow: Self.width, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: [], provider: provider, decode: nil, shouldInterpolate: false,
                                intent: .defaultIntent)!
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url, options: .withoutOverwriting)
        }
    }

    func difference(_ other: Frame, rows: Range<Int> = 74..<242, offset: Int = 0) -> Int {
        var changed = 0
        for y in rows {
            for x in 5..<(Self.width - 5) {
                let i = y * Self.width + x
                if abs(Int(pixels[i]) - Int(other.pixels[i + offset * Self.width])) > 28 { changed += 1 }
            }
        }
        return changed
    }
}

@main @MainActor
struct MouseIntegration {
    private static let deviceName = "Mouse QA"

    static func main() {
        do {
            guard CommandLine.arguments.count == 2 else { throw PanelIssue.message("Run test_mouse.sh") }
            try test(udid: CommandLine.arguments[1])
        } catch {
            FileHandle.standardError.write(Data("Mouse integration failed: \(error)\n".utf8))
            exit(1)
        }
    }

    private static func pause(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }

    /// Check the actual AppKit hit targets without invoking any button actions.
    private static func checkLayouts(_ phone: Phone, in panel: NSPanel) throws {
        let original = phone.bounds.size
        func resize(_ size: CGSize) {
            panel.setContentSize(size)
            phone.needsLayout = true
            phone.layoutSubtreeIfNeeded()
        }
        defer { resize(original) }
        let sizes = [(150, 220), (230, 650), (260, 460), (370, 760), (540, 290), (720, 980)]
        for (width, height) in sizes {
            let size = CGSize(width: width, height: height)
            resize(size)
            let canvas = phone.bounds
            let screen = phone.display.frame
            guard let edge = phone.layer?.sublayers?.first(where: { $0.name == "sidebar-edge" }),
                  edge.isHidden == phone.floating else {
                throw PanelIssue.message("Sidebar edge visibility is wrong at \(size)")
            }
            let alpha = phone.layer?.backgroundColor?.alpha ?? 0
            if phone.floating {
                guard !phone.isOpaque, alpha == 0 else {
                    throw PanelIssue.message("Floating phone must have a transparent background at \(size)")
                }
            } else {
                guard alpha > 0, (edge.backgroundColor?.alpha ?? 0) > 0,
                      edge.frame.minX == 0, edge.frame.height == canvas.height,
                      abs(edge.frame.width * panel.backingScaleFactor - 1) < 0.01 else {
                    throw PanelIssue.message("Expected a solid sidebar with a one-pixel left edge at \(size)")
                }
            }
            guard canvas.size == size, !screen.isEmpty, canvas.contains(screen),
                  phone.touch.frame == screen,
                  phone.hitTest(phone.convert(CGPoint(x: screen.midX, y: screen.midY),
                                              to: phone.superview)) === phone.touch else {
                throw PanelIssue.message("Screen or touch overlay out of place at \(size): \(screen)")
            }
            guard let bar = phone.subviews.first(where: { $0.subviews.contains { $0 is NSButton } }),
                  canvas.contains(bar.frame), bar.frame.maxY < screen.minY,
                  abs(bar.frame.midX - canvas.midX) <= 1 else {
                throw PanelIssue.message("Toolbar must be centered below the screen at \(size)")
            }
            guard let name = bar.subviews.compactMap({ $0 as? NSTextField }).first(where: { $0.stringValue == deviceName }),
                  !name.drawsBackground, !name.isBordered, !name.isBezeled else {
                throw PanelIssue.message("Expected a plain device name at \(size)")
            }
            // Check only the bar and name, leaving the live dot and button hover effects alone.
            for view in [bar, name] {
                let layer = view.layer
                guard view.shadow == nil, (layer?.backgroundColor?.alpha ?? 0) == 0,
                      (layer?.shadowOpacity ?? 0) == 0, (layer?.borderWidth ?? 0) == 0,
                      (layer?.cornerRadius ?? 0) == 0 else {
                    throw PanelIssue.message("Unexpected decoration on \(type(of: view)) at \(size)")
                }
            }
            let grip = phone.convert(CGPoint(x: 15, y: bar.bounds.midY), from: bar)
            guard bar.mouseDownCanMoveWindow == phone.floating, !phone.touch.mouseDownCanMoveWindow,
                  !phone.floating || phone.hitTest(phone.convert(grip, to: phone.superview)) === bar else {
                throw PanelIssue.message("Toolbar drag handle in wrong mode at \(size)")
            }
            let buttons = bar.subviews.compactMap { $0 as? NSButton }
            let labels = Set(["主屏幕", "将截图复制到剪贴板", "更多操作", "断开模拟器面板"])
            guard buttons.count == labels.count, Set(buttons.compactMap(\.toolTip)) == labels else {
                throw PanelIssue.message("Missing or duplicated toolbar control at \(size)")
            }
            var targets: [CGRect] = []
            for button in buttons {
                let rect = phone.convert(button.bounds, from: button)
                let center = phone.convert(CGPoint(x: rect.midX, y: rect.midY), to: phone.superview)
                guard button.isEnabled, !button.isHiddenOrHasHiddenAncestor,
                      button.target === phone, button.action != nil, button.acceptsFirstMouse(for: nil),
                      min(rect.width, rect.height) >= 24, canvas.contains(rect), bar.frame.contains(rect),
                      !screen.intersects(rect), targets.allSatisfy({ $0.intersection(rect).isEmpty }),
                      phone.hitTest(center) === button else {
                    throw PanelIssue.message("Unusable button \(button.toolTip ?? "?") at \(size): \(rect)")
                }
                targets.append(rect)
            }
        }
        print("Checked \(phone.floating ? "floating" : "sidebar") screen and controls at \(sizes.count) sizes")
    }

    private static func test(udid: String) throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        guard let source = SPSurfaceCreate(udid) else { throw PanelIssue.message("No surface client") }
        defer { SPSurfaceClose(source) }
        guard let first = SPSurfaceCopy(source), let input = SPInputCreate(udid) else {
            throw PanelIssue.message("No device surface or HID client")
        }
        defer { SPInputClose(input) }
        let display = try Display(source: source, first: first)
        let phone = Phone(display: display, client: input, name: deviceName, os: "iOS 26.5", udid: udid)
        let panel = NSPanel(contentRect: phone.bounds, styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovable = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.animationBehavior = .none
        // AppKit can drop mouse input for an unordered window. Put the test panel
        // entirely outside all displays, transparent and behind other windows.
        panel.alphaValue = 0
        panel.contentView = phone
        panel.setFrameOrigin(NSPoint(x: (NSScreen.screens.map { $0.frame.maxX }.max() ?? 0) + 1000, y: 100))
        panel.order(.below, relativeTo: 0)
        defer { phone.touch.cancelTouch(); panel.close() }
        guard let menu = phone.touch.menu, !phone.floating else { throw PanelIssue.message("Expected sidebar by default") }
        var modes: [Bool] = []
        var resets = 0
        phone.onChangeMode = { [weak phone, weak panel] floating in
            modes.append(floating)
            panel?.isMovable = floating
            phone?.floating = floating
        }
        phone.onResetPosition = { resets += 1 }
        func checkMode(_ floating: Bool) throws {
            let next = floating ? "放回右侧" : "切换为悬浮窗"
            let previous = floating ? "切换为悬浮窗" : "放回右侧"
            guard phone.floating == floating, phone.touch.menu === menu,
                  menu.item(withTitle: next)?.isEnabled == true, menu.item(withTitle: previous) == nil,
                  menu.item(withTitle: "靠右复位")?.isEnabled == floating else {
                throw PanelIssue.message("Incorrect mode menu, expected \(next)")
            }
        }
        try checkMode(false)
        try checkLayouts(phone, in: panel)

        var number = 0
        func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws {
            let screen = display.bounds
            let point = display.convert(CGPoint(x: x * screen.width, y: (1-y) * screen.height), to: nil)
            number += 1
            guard !screen.isEmpty, phone.hitTest(point) === phone.touch,
                  let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: panel.windowNumber, context: nil, eventNumber: number,
                                                 clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else {
                throw PanelIssue.message("Event did not hit the touch overlay")
            }
            panel.sendEvent(event)
            guard phone.touch.hasContact == (type != .leftMouseUp) else {
                throw PanelIssue.message("NSPanel did not dispatch \(type) to TouchView")
            }
        }
        func tapTab(_ x: CGFloat) throws {
            try send(.leftMouseDown, x, 0.935)
            pause(0.08)
            try send(.leftMouseUp, x, 0.935)
            pause(1.2)
        }

        pause(6) // Let the fixture finish its animated launch and populate the list.
        let initial = try Frame(source: source, label: "services")
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "切换为悬浮窗"))
        try checkMode(true)
        try checkLayouts(phone, in: panel)
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "靠右复位"))
        guard resets == 1 else { throw PanelIssue.message("Position reset must invoke its callback once") }
        try tapTab(0.38)
        let forum = try Frame(source: source, label: "forum")
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "放回右侧"))
        try checkMode(false)
        guard modes == [true, false] else { throw PanelIssue.message("Wrong mode transition sequence") }
        try tapTab(0.62)
        let services = try Frame(source: source, label: "services-returned")
        let away = initial.difference(forum), back = forum.difference(services), residual = initial.difference(services)
        print("Changed samples on Forum: \(away), Services: \(back), round-trip drift: \(residual)")
        guard min(away, back) > 500, 3 * residual < min(away, back) else {
            throw PanelIssue.message("The two tab clicks did not round-trip")
        }

        try send(.leftMouseDown, 0.50, 0.75)
        pause(0.05)
        for step in 1...20 {
            try send(.leftMouseDragged, 0.50, 0.75 - CGFloat(step) * 0.015)
            pause(0.02)
        }
        pause(0.15)
        let held = try Frame(source: source, label: "drag-held")
        try send(.leftMouseUp, 0.50, 0.45)
        let delta = held.difference(services)
        // Match the same central list rows at every candidate displacement.
        // A pressed-row highlight alone cannot explain an upward translation.
        let stationary = held.difference(services, rows: 74..<158)
        let best = (8...84).map { offset in
            (offset: offset, error: held.difference(services, rows: 74..<158, offset: offset))
        }.min { $0.error < $1.error }!
        print("Before mouseUp: \(delta) changed samples, list moved up \(best.offset)/\(Frame.height) of screen")
        guard delta > 450, best.error * 5 < stationary * 4 else {
            throw PanelIssue.message("List did not move up while dragging")
        }
        // Deliver only local AppKit events to this test view. No system event posting.
        pause(0.85)
        let baseline = try Frame(source: source, label: "wheel-start")
        for _ in 0..<9 {
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                      wheel1: 20, wheel2: 0, wheel3: 0),
                  let wheel = NSEvent(cgEvent: event) else {
                throw PanelIssue.message("Could not create local wheel event")
            }
            phone.touch.scrollWheel(with: wheel)
            pause(0.028)
        }
        pause(0.6)
        let scrolled = try Frame(source: source, label: "wheel-end")
        let movement = baseline.difference(scrolled)
        print("Wheel changed samples: \(movement)")
        guard !phone.touch.hasContact, movement > 300 else {
            throw PanelIssue.message("Wheel failed to scroll or lift its touch")
        }
        // Verify the same menu actions exposed by Control-click and the toolbar.
        for name in ["主屏幕", "App 切换器", "深色外观", "浅色外观", "复制截图", "断开模拟器面板"] {
            guard menu.indexOfItem(withTitle: name) >= 0 else { throw PanelIssue.message("Missing action: \(name)") }
        }
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "深色外观"))
        pause(1.5)
        let dark = try Frame(source: source, label: "dark")
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "浅色外观"))
        pause(1.5)
        let light = try Frame(source: source, label: "light")
        guard dark.difference(light) > 8000 else { throw PanelIssue.message("Appearance did not change") }
        print("PASS: in-process NSPanel mouseDown, mouseUp, mouseDragged, wheel and appearance controls")
    }
}
