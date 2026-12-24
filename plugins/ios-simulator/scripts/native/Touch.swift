import AppKit

/// Transparent overlay sized to the displayed screen, excluding any bezel or letterboxing.
final class TouchView: NSView {
    private enum Contact { case mouse, scroll }
    private let client: UnsafeMutableRawPointer
    private var contact: Contact?
    private var point = CGPoint.zero
    private var pending = CGVector.zero
    private var scrollEnd: DispatchWorkItem?
    private let dot = CALayer()
    var hasContact: Bool { contact != nil }
    var onUserInput: (() -> Void)?

    init(client: UnsafeMutableRawPointer) {
        self.client = client
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        dot.bounds = CGRect(x: 0, y: 0, width: 22, height: 22)
        dot.cornerRadius = 11
        dot.backgroundColor = NSColor(white: 0.45, alpha: 0.32).cgColor
        dot.borderWidth = 1
        dot.borderColor = NSColor(white: 1, alpha: 0.72).cgColor
        dot.isHidden = true
        layer?.addSublayer(dot)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // convert(_:from:) now gives coordinates with the same top-left origin as iOS.
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var needsPanelToBecomeKey: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func location(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: (p.x - bounds.minX) / bounds.width, y: (p.y - bounds.minY) / bounds.height)
    }

    private func send(_ p: CGPoint, _ phase: Int32) {
        point = CGPoint(x: min(1, max(0, p.x)), y: min(1, max(0, p.y)))
        SPInputSend(client, point.x, point.y, phase)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dot.isHidden = phase == 2
        dot.position = convertToLayer(CGPoint(x: bounds.minX + point.x * bounds.width,
                                               y: bounds.minY + point.y * bounds.height))
        CATransaction.commit()
    }

    func cancelTouch() {
        scrollEnd?.cancel()
        scrollEnd = nil
        pending = .zero
        if contact != nil {
            send(point, 2)
            contact = nil
        }
    }

    override func mouseDown(with event: NSEvent) {
        onUserInput?()
        cancelTouch()
        if event.modifierFlags.contains(.control) {
            showControls(event)
            return
        }
        guard !bounds.isEmpty else { return }
        contact = .mouse
        send(location(event), 0)
    }

    override func rightMouseDown(with event: NSEvent) {
        onUserInput?()
        cancelTouch()
        showControls(event)
    }

    private func showControls(_ event: NSEvent) {
        if let menu { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard contact == .mouse, !bounds.isEmpty else { return }
        send(location(event), 1)
    }

    override func mouseUp(with event: NSEvent) {
        guard contact == .mouse else { return }
        if !bounds.isEmpty { point = location(event) }
        cancelTouch()
    }

    override func scrollWheel(with event: NSEvent) {
        onUserInput?()
        guard contact != .mouse else { return }
        // Let UIKit supply the inertia after release. A wheel may have no phases at all.
        if !event.momentumPhase.isEmpty || event.phase.contains(.cancelled) || bounds.isEmpty {
            cancelTouch()
            return
        }
        if event.phase.contains(.began) { cancelTouch() }
        defer {
            if event.phase.contains(.ended) { cancelTouch() }
        }

        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 26
        let dx = event.scrollingDeltaX * scale, dy = event.scrollingDeltaY * scale
        guard dx != 0 || dy != 0 else { return }

        scrollEnd?.cancel()
        let end = DispatchWorkItem { [weak self] in self?.cancelTouch() }
        scrollEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + (event.phase.isEmpty ? 0.11 : 0.35), execute: end)

        // Don't turn small trackpad jitter into an unintended tap.
        pending.dx += dx
        pending.dy += dy
        if contact == nil {
            guard max(abs(pending.dx), abs(pending.dy)) >= 6 else { return }
            let cursor = location(event)
            contact = .scroll
            send(CGPoint(x: min(0.96, max(0.04, cursor.x)), y: min(0.94, max(0.06, cursor.y))), 0)
        }
        // AppKit's scrolling deltas already reflect the user's natural scrolling preference.
        let next = CGPoint(x: point.x + pending.dx / bounds.width, y: point.y + pending.dy / bounds.height)
        pending = .zero
        send(next, 1)
        // A long scroll can span several screen lengths. Lift before starting the next stroke.
        if next.x <= 0 || next.x >= 1 || next.y <= 0 || next.y >= 1 { cancelTouch() }
    }
}
