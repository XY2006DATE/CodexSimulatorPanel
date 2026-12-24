import AppKit
import ApplicationServices

extension AXUIElement {
    func value(_ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(self, attribute as CFString, &result)
        return err == .success ? result : nil
    }
    func element(_ attribute: String) -> AXUIElement? {
        guard let item = value(attribute), CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
        return (item as! AXUIElement)
    }
    var frame: CGRect? {
        guard let a = value(kAXPositionAttribute), CFGetTypeID(a) == AXValueGetTypeID(),
              let b = value(kAXSizeAttribute), CFGetTypeID(b) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(a as! AXValue, .cgPoint, &rect.origin),
              AXValueGetValue(b as! AXValue, .cgSize, &rect.size) else { return nil }
        return rect
    }
}

/// All layout operations run in one queue. Only the frontmost Codex window
/// can start a session. Restoring never targets a different window.
final class HostLocator {
    static let hosts = ["com.openai.codex", "com.openai.sky.app"]
    private let queue = DispatchQueue(label: "simulator.placement", qos: .userInitiated)
    private var busy = false
    private var owner: AXUIElement?
    private var mainArea: AXUIElement?
    private var rescanAt: TimeInterval = 0
    private var layoutReadyAfter: TimeInterval = 0

    private var split: SplitSession?

    struct Placement {
        let position: FloatPosition
        let frame: CGRect
        let initialWidth: CGFloat
        let leftFullScreen: Bool
    }

    private var initialWidth: CGFloat = 0

    private func screen(_ frame: CGRect) -> CGRect? {
        let areas: [DesktopArea] = DispatchQueue.main.sync {
            guard let top = NSScreen.screens.first?.frame.maxY else { return [] }
            func convert(_ rect: CGRect) -> CGRect {
                CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
            }
            return NSScreen.screens.map { DesktopArea(frame: convert($0.frame), visible: convert($0.visibleFrame)) }
        }
        return DesktopArea.best(for: frame, among: areas)?.visible
    }

    func locate(_ pid: pid_t, floating: Bool, aspect: CGFloat, small: Bool,
                then: @escaping (Result<Placement?, Error>) -> Void) {
        guard !busy else { return }
        busy = true
        queue.async { [self] in
            let result = Result { try find(pid, floating: floating, aspect: aspect, small: small) }
            DispatchQueue.main.async { [self] in
                busy = false
                then(result)
            }
        }
    }

    func release(then: @escaping (String) -> Void) {
        queue.async { [self] in
            let result = split?.release() ?? "unchanged"
            split = nil
            mainArea = nil
            rescanAt = 0
            DispatchQueue.main.async { then(result) }
        }
    }

    private func find(_ pid: pid_t, floating: Bool, aspect: CGFloat, small: Bool) throws -> Placement? {
        guard let active = NSWorkspace.shared.frontmostApplication, active.processIdentifier == pid,
              Self.hosts.contains(active.bundleIdentifier ?? "") else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let window = app.element(kAXFocusedWindowAttribute) ?? app.element(kAXMainWindowAttribute),
              window.value(kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              let frame = window.frame, frame.width > 400, frame.height > 340,
              window.value(kAXMinimizedAttribute) as? Bool != true else { return nil }
        if let owner, !CFEqual(owner, window) { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        if owner == nil { layoutReadyAfter = now + 0.32 }
        owner = window
        if !floating {
            let port = MacLayoutWindow(window: window, application: app, pid: pid)
            let right: CGRect
            if let split {
                guard let desktop = screen(frame), let rect = split.follow(desktop: desktop) else { return nil }
                right = rect
            } else {
                initialWidth = frame.width
                let session = SplitSession(window: port)
                right = try session.begin(desktop: { self.screen(port.rect ?? frame) }, aspect: aspect,
                                          small: small, allowFullScreenExit: true)
                split = session
            }
            guard let verified = port.rect, right.minX >= verified.maxX, port.isCurrent else { return nil }
            return Placement(position: FloatPosition(location: .split, rect: right), frame: verified,
                             initialWidth: initialWidth, leftFullScreen: split?.leftFullScreen == true)
        }
        guard let desktop = screen(frame),
              let host = floatingBounds(app: app, window: window, frame: frame, now: now),
              let position = FloatPosition.place(host: host, screen: desktop, aspect: aspect, small: small)
        else { return nil }
        return Placement(position: position, frame: frame, initialWidth: frame.width, leftFullScreen: false)
    }

    private func floatingBounds(app: AXUIElement, window: AXUIElement, frame: CGRect,
                                now: TimeInterval) -> HostBounds? {
        let offset = min(frame.width * 0.48, max(322, frame.width * 0.26))
        let anchor = CGPoint(x: frame.minX + offset, y: frame.midY)
        if now < rescanAt {
            if let area = mainArea?.frame, area.contains(anchor), area.height > frame.height * 0.7 {
                return HostBounds(window: frame, workspace: area.intersection(frame))
            }
            if mainArea == nil { return HostBounds(window: frame, workspace: nil) }
        }
        rescanAt = now + 1
        // The desktop client can omit the main landmark. In that case use
        // the closest full-height column enclosing a point in the conversation.
        for x in [anchor.x, frame.minX + min(330, frame.width * 0.40)] {
            var current: AXUIElement?
            AXUIElementCopyElementAtPosition(app, Float(x), Float(frame.midY), &current)
            for _ in 0..<48 {
                guard let item = current, !CFEqual(item, window) else { break }
                if let area = item.frame,
                   area.width >= 215, area.height > frame.height * 0.72,
                   area.contains(anchor), area.minY <= frame.minY + 115,
                   area.minX >= frame.minX - 1, area.maxX <= frame.maxX + 1,
                   area.width < frame.width - 50 {
                    mainArea = item
                    return HostBounds(window: frame, workspace: area.intersection(frame))
                }
                current = item.element(kAXParentAttribute)
            }
        }
        mainArea = nil
        if now < layoutReadyAfter {
            rescanAt = 0
            return nil
        }
        return HostBounds(window: frame, workspace: nil)
    }
}
