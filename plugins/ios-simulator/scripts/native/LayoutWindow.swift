import AppKit
import ApplicationServices

/// A narrowly scoped window layout adapter. The owning process and original
/// standard window are pinned by HostLocator. No buttons or keyboard shortcuts.
final class MacLayoutWindow: LayoutWindow {
    private let window: AXUIElement
    private let app: AXUIElement
    private let pid: pid_t

    init(window: AXUIElement, application: AXUIElement, pid: pid_t) {
        self.window = window
        self.app = application
        self.pid = pid
    }

    var rect: CGRect? { window.frame }
    var fullScreen: Bool { window.value("AXFullScreen") as? Bool == true }
    var isCurrent: Bool {
        guard let active = NSWorkspace.shared.frontmostApplication, active.processIdentifier == pid,
              HostLocator.hosts.contains(active.bundleIdentifier ?? ""),
              let current = app.element(kAXFocusedWindowAttribute) ?? app.element(kAXMainWindowAttribute) else { return false }
        return CFEqual(current, window)
    }

    private func setLayout(_ field: String, _ value: CFTypeRef) throws {
        guard [kAXSizeAttribute, kAXPositionAttribute, "AXFullScreen"].contains(field),
              let running = NSRunningApplication(processIdentifier: pid),
              HostLocator.hosts.contains(running.bundleIdentifier ?? ""),
              window.value(kAXSubroleAttribute) as? String == kAXStandardWindowSubrole else {
            throw LayoutIssue("原 Codex 窗口已不可用。")
        }
        var writable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(window, field as CFString, &writable) == .success, writable.boolValue,
              AXUIElementSetAttributeValue(window, field as CFString, value) == .success else {
            throw LayoutIssue("macOS 拒绝调整当前窗口的布局。")
        }
    }

    func changeFullScreen(_ full: Bool) throws {
        if full == fullScreen { return }
        try setLayout("AXFullScreen", full ? kCFBooleanTrue : kCFBooleanFalse)
        // Wait on this helper's dedicated queue for the Space transition to settle.
        let start = ProcessInfo.processInfo.systemUptime
        var previous: CGRect?
        var samples = 0
        while ProcessInfo.processInfo.systemUptime - start < 5 {
            Thread.sleep(forTimeInterval: 0.08)
            let current = rect
            samples = current != nil && current == previous && fullScreen == full ? samples + 1 : 0
            previous = current
            if samples >= 4, ProcessInfo.processInfo.systemUptime - start > 1.05 { return }
        }
        throw LayoutIssue("macOS 全屏切换未完成。")
    }

    func apply(_ frame: CGRect) throws {
        guard let old = rect, !fullScreen, frame.width > 400, frame.height >= 340 else {
            throw LayoutIssue("当前窗口不可调整。")
        }
        func resize() throws {
            var size = frame.size
            guard let value = AXValueCreate(.cgSize, &size) else { throw LayoutIssue("窗口宽高不可用。") }
            try setLayout(kAXSizeAttribute, value)
        }
        if old.size != frame.size { try resize() }
        if rect?.origin != frame.origin {
            var origin = frame.origin
            guard let value = AXValueCreate(.cgPoint, &origin) else { throw LayoutIssue("窗口位置不可用。") }
            try setLayout(kAXPositionAttribute, value)
            if rect?.size != frame.size { try resize() }
        }
        var last: CGRect?
        for _ in 0..<14 {
            Thread.sleep(forTimeInterval: 0.045)
            if let current = rect, current == last { return }
            last = rect
        }
        throw LayoutIssue("窗口尺寸尚未稳定。")
    }
}
