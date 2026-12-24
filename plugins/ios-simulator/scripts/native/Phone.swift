import AppKit

/// Track hover even while Codex has keyboard focus.
private final class ToolButton: NSButton {
    var hoverColor: NSColor = .labelColor
    private var hovering = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { false }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        contentTintColor = hoverColor
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        contentTintColor = .labelColor
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if hovering || isHighlighted {
            hoverColor.withAlphaComponent(isHighlighted ? 0.15 : 0.08).setFill()
            NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).fill()
        }
        super.draw(dirtyRect)
    }
}

/// The name and status area double as a drag handle for the floating phone.
private final class ControlBar: NSView {
    var floating = false

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        guard mouseDownCanMoveWindow, !(hit is NSButton) else { return hit }
        return self
    }

    override var mouseDownCanMoveWindow: Bool { floating && window?.isMovable == true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if mouseDownCanMoveWindow { window?.performDrag(with: event) }
    }
}

final class Phone: NSView {
    let display: Display
    let touch: TouchView
    private let client: UnsafeMutableRawPointer
    private let udid: String
    private let sidebarEdge = CALayer()
    private let toolbar = ControlBar()
    private let modeItem = NSMenuItem()
    private let resetItem = NSMenuItem()
    private let divider = NSView()
    private let title = NSTextField(labelWithString: "")
    private let system = NSTextField(labelWithString: "")
    private let live = NSView()
    private let housing = NSView()
    private let frameEdge = CAGradientLayer()
    private let rim = CALayer()
    private var keys = [CALayer]()
    private var controls = [NSButton]()
    private var feedbackResets = [Selector: DispatchWorkItem]()
    private let appearanceQueue = DispatchQueue(label: "ios-simulator.appearance")
    var onChangeMode: (@MainActor (Bool) -> Void)?
    var floating: Bool = false {
        didSet {
            guard oldValue != floating else { return }
            touch.cancelTouch()
            updateMode()
        }
    }
    var onResetPosition: (@MainActor () -> Void)?
    var onStop: (@MainActor () -> Void)?

    init(display: Display, client: UnsafeMutableRawPointer, name: String, os: String, udid: String) {
        self.display = display
        self.client = client
        self.udid = udid
        touch = TouchView(client: client)
        super.init(frame: NSRect(x: 0, y: 0, width: 500, height: 850))
        wantsLayer = true
        sidebarEdge.name = "sidebar-edge"
        layer?.addSublayer(sidebarEdge)
        toolbar.toolTip = "\(name) · \(os)"
        divider.wantsLayer = true
        title.drawsBackground = false
        title.stringValue = name
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        title.sizeToFit()
        system.drawsBackground = false
        system.stringValue = os
        system.font = .systemFont(ofSize: 11)
        system.textColor = .secondaryLabelColor
        system.sizeToFit()
        live.wantsLayer = true
        live.layer?.cornerRadius = 3
        live.toolTip = "已连接"
        [title, system, live, divider].forEach(toolbar.addSubview)
        addControl("house", "主屏幕", #selector(home))
        addControl("camera", "将截图复制到剪贴板", #selector(capture))
        addControl("ellipsis.circle", "更多操作", #selector(showControls(_:)))
        addControl("power", "断开模拟器面板", #selector(stop))
        touch.menu = controlMenu()
        menu = touch.menu

        housing.wantsLayer = true
        housing.layer?.shadowColor = NSColor.black.cgColor
        housing.layer?.shadowOpacity = 0.27
        housing.layer?.shadowRadius = 10
        housing.layer?.shadowOffset = CGSize(width: 0, height: -4)
        frameEdge.colors = [0.84, 0.41, 0.74, 0.31, 0.62, 0.87].map { NSColor(white: $0, alpha: 1).cgColor }
        frameEdge.startPoint = CGPoint(x: 0, y: 1)
        frameEdge.endPoint = CGPoint(x: 1, y: 0)
        frameEdge.cornerCurve = .continuous
        frameEdge.borderWidth = 0.65
        frameEdge.borderColor = NSColor(white: 0.18, alpha: 1).cgColor
        rim.backgroundColor = NSColor(white: 0.02, alpha: 1).cgColor
        rim.cornerCurve = .continuous
        for _ in 0..<4 {
            let key = CALayer()
            key.backgroundColor = NSColor(white: 0.49, alpha: 1).cgColor
            key.borderWidth = 0.65
            key.borderColor = NSColor(white: 0.2, alpha: 1).cgColor
            key.cornerRadius = 1.6
            housing.layer?.addSublayer(key)
            keys.append(key)
        }
        housing.layer?.addSublayer(frameEdge)
        housing.layer?.addSublayer(rim)
        addSubview(housing)
        addSubview(display)
        addSubview(touch)
        addSubview(toolbar)
        updateMode()
        display.onResize = { [weak self] in self?.needsLayout = true }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func addControl(_ symbol: String, _ label: String, _ action: Selector) {
        let button = ToolButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label)!, target: self, action: action)
        button.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.contentTintColor = .labelColor
        if action == #selector(stop) { button.hoverColor = .systemRed }
        button.addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                               owner: button, userInfo: nil))
        toolbar.addSubview(button)
        controls.append(button)
    }

    private func controlMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func item(_ name: String, _ symbol: String, _ action: Selector, _ item: NSMenuItem = NSMenuItem()) {
            item.title = name
            item.action = action
            item.target = self
            item.isEnabled = true
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        item("主屏幕", "house", #selector(home))
        item("App 切换器", "rectangle.on.rectangle", #selector(switchApps))
        menu.addItem(.separator())
        item("浅色外观", "sun.max", #selector(light))
        item("深色外观", "moon", #selector(dark))
        menu.addItem(.separator())
        item("复制截图", "camera", #selector(capture))
        menu.addItem(.separator())
        item("切换为悬浮窗", "macwindow", #selector(toggleFloating), modeItem)
        item("靠右复位", "arrow.right.to.line", #selector(resetPosition), resetItem)
        item("断开模拟器面板", "power", #selector(stop))
        return menu
    }

    private func updateMode() {
        toolbar.floating = floating
        modeItem.title = floating ? "放回右侧" : "切换为悬浮窗"
        modeItem.image = NSImage(systemSymbolName: floating ? "sidebar.right" : "macwindow", accessibilityDescription: nil)
        resetItem.isEnabled = floating
        updateColors()
    }

    private func takeControl() {
        touch.onUserInput?()
        touch.cancelTouch()
    }

    @objc private func showControls(_ sender: NSButton) {
        takeControl()
        guard let menu = touch.menu else { return }
        let button = convert(sender.bounds, from: sender)
        let x = max(4, min(button.midX - menu.size.width / 2, bounds.width - menu.size.width - 4))
        let y = min(bounds.height - 4, toolbar.frame.maxY + 6 + menu.size.height)
        menu.popUp(positioning: nil, at: CGPoint(x: x, y: y), in: self)
    }

    @objc private func toggleFloating() {
        takeControl()
        onChangeMode?(!floating)
    }

    @objc private func resetPosition() {
        guard floating else { return }
        takeControl()
        onResetPosition?()
    }

    @objc private func stop() {
        takeControl()
        onStop?()
    }

    @objc private func home() {
        takeControl()
        SPInputHome(client)
    }

    @objc private func switchApps() {
        home()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.13) { [weak self] in
            guard let self, self.window?.isVisible == true, !self.touch.hasContact else { return }
            self.home()
        }
    }

    @objc private func light() { changeAppearance("light") }
    @objc private func dark() { changeAppearance("dark") }

    private func changeAppearance(_ style: String) {
        takeControl()
        // Keep simctl off the render thread and preserve the order of rapid changes.
        appearanceQueue.async { [udid, weak self] in
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            task.arguments = ["simctl", "ui", udid, "appearance", style]
            do {
                try task.run()
                task.waitUntilExit()
                if task.terminationStatus == 0 { return }
            } catch {}
            DispatchQueue.main.async { [weak self] in
                self?.feedback(#selector(Phone.showControls(_:)), restore: "ellipsis.circle", success: false)
            }
        }
    }

    @objc private func capture() {
        takeControl()
        guard let image = display.imageForClipboard() else {
            feedback(#selector(capture), restore: "camera", success: false)
            return
        }
        NSPasteboard.general.clearContents()
        feedback(#selector(capture), restore: "camera", success: NSPasteboard.general.writeObjects([image]))
    }

    private func feedback(_ action: Selector, restore: String, success: Bool) {
        guard let button = controls.first(where: { $0.action == action }) else { return }
        feedbackResets[action]?.cancel()
        button.image = NSImage(systemSymbolName: success ? "checkmark" : "exclamationmark.triangle",
                               accessibilityDescription: success ? "已复制" : "操作失败")
        let reset = DispatchWorkItem { [weak button] in
            button?.image = NSImage(systemSymbolName: restore, accessibilityDescription: button?.toolTip)
        }
        feedbackResets[action] = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: reset)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    private func updateColors() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = floating ? NSColor.clear.cgColor : NSColor.textBackgroundColor.cgColor
            sidebarEdge.isHidden = floating
            sidebarEdge.backgroundColor = NSColor.separatorColor.cgColor
            divider.layer?.backgroundColor = NSColor.separatorColor.cgColor
            live.layer?.backgroundColor = NSColor.systemGreen.cgColor
        }
    }

    /// Keep the four buttons available even when only the connection dot fits beside them.
    private func layoutToolbar(y: CGFloat, height: CGFloat) {
        let available = max(0, bounds.width - 12)
        let step = min(height - 4, floor(max(0, available - 30) / CGFloat(controls.count)))
        let controlWidth = step * CGFloat(controls.count) + 5
        let textSpace = available - controlWidth - 43
        let nameWidth = ceil(title.intrinsicContentSize.width)
        let versionWidth = ceil(system.intrinsicContentSize.width)
        title.isHidden = textSpace < 42
        divider.isHidden = title.isHidden
        system.isHidden = title.isHidden || nameWidth + 7 + versionWidth > textSpace
        let labelWidth = title.isHidden ? 0 : min(nameWidth, textSpace)
        let controlsX = title.isHidden ? 25 : 43 + labelWidth + (system.isHidden ? 0 : 7 + versionWidth)
        let width = controlsX + controlWidth
        toolbar.frame = CGRect(x: floor(bounds.midX - width / 2), y: y, width: width, height: height)
        let mid = height / 2
        live.frame = CGRect(x: 12, y: mid - 3, width: 6, height: 6)
        title.frame = CGRect(x: 24, y: mid - 8, width: labelWidth, height: 16)
        system.frame = CGRect(x: title.frame.maxX + 7, y: mid - 7, width: versionWidth, height: 14)
        divider.frame = CGRect(x: controlsX - 8, y: mid - 7, width: 1, height: 14)
        let size = min(step, 28)
        for (i, button) in controls.enumerated() {
            button.frame = CGRect(x: controlsX + CGFloat(i) * step + (step - size) / 2,
                                  y: mid - size / 2, width: size, height: size)
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let width = bounds.width, height = bounds.height
        sidebarEdge.contentsScale = window?.backingScaleFactor ?? 1
        sidebarEdge.frame = CGRect(x: 0, y: 0, width: 1 / sidebarEdge.contentsScale, height: height)
        let compact = height < 460 || width < 260
        let barHeight: CGFloat = compact ? 32 : 36
        let gap: CGFloat = compact ? 8 : 12
        let availableWidth = max(0, width - (compact ? 20 : 28))
        let availableHeight = max(0, height - barHeight - gap - (compact ? 12 : 18))
        let ratio = display.imageSize.height / display.imageSize.width
        let pad = ratio > 1.7 ? 0.026 : 0.043
        let w = floor(min(availableWidth / (1 + 2 * pad), availableHeight / (ratio + 2 * pad)))
        let h = (w * ratio).rounded()
        let bezel = (w * pad).rounded(), corner = w * (ratio > 1.7 ? 0.157 : 0.05)
        // Center the phone and its controls as one unit, keeping the entire bezel above the bar.
        let bottom = floor((height - h - 2 * bezel - gap - barHeight) / 2)
        layoutToolbar(y: bottom, height: barHeight)
        let screen = CGRect(x: (bounds.midX - w/2).rounded(), y: bottom + barHeight + gap + bezel, width: w, height: h)
        housing.frame = screen.insetBy(dx: -bezel, dy: -bezel)
        frameEdge.frame = housing.bounds
        frameEdge.cornerRadius = corner + bezel
        rim.frame = housing.bounds.insetBy(dx: 2.5, dy: 2.5)
        rim.cornerRadius = corner + bezel - 2.5
        for (i, pair) in [(0.815, 0.033), (0.71, 0.065), (0.63, 0.065), (0.658, 0.105)].enumerated() {
            keys[i].frame = CGRect(x: i == 3 ? housing.bounds.width-2 : -2, y: h*pair.0, width: 4, height: h*pair.1)
        }
        display.frame = screen
        display.layer?.cornerRadius = corner
        touch.frame = screen
        touch.layer?.cornerRadius = corner
    }
}
