import Foundation

struct LayoutIssue: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

protocol LayoutWindow: AnyObject {
    var rect: CGRect? { get }
    var fullScreen: Bool { get }
    var isCurrent: Bool { get }
    func changeFullScreen(_ full: Bool) throws
    func apply(_ frame: CGRect) throws
}

/// A single lease on the caller's window. Stop, mode changes and startup failures
/// all release the same lease. A user-adjusted frame takes precedence over ours.
final class SplitSession {
    private let target: LayoutWindow
    private var original: CGRect?
    private(set) var applied: CGRect?
    private var plan: SideBySide?
    private(set) var leftFullScreen = false
    private(set) var restored = false

    init(window: LayoutWindow) { target = window }

    func begin(desktop: () -> CGRect?, aspect: CGFloat, small: Bool,
               allowFullScreenExit: Bool) throws -> CGRect {
        guard target.isCurrent else { throw LayoutIssue("Codex 主窗口已切换。") }
        do {
            if target.fullScreen {
                guard allowFullScreenExit else {
                    throw LayoutIssue("当前是 macOS 系统全屏。并排需要先退出全屏，已保留原布局。")
                }
                leftFullScreen = true
                try target.changeFullScreen(false)
            }
            guard target.isCurrent, !target.fullScreen, let base = target.rect,
                  let visible = desktop(), let arrangement = SideBySide.propose(window: base,
                  desktop: visible, aspect: aspect, small: small, fill: leftFullScreen) else {
                throw LayoutIssue("当前窗口没有足够的并排空间，已取消显示。")
            }
            original = base
            if !base.nearlyMatches(arrangement.target) {
                do { try target.apply(arrangement.target) }
                catch { applied = target.rect; throw error }
            }
            guard let actual = target.rect else { throw LayoutIssue("无法核对 Codex 窗口尺寸。") }
            applied = actual
            guard let right = arrangement.panel(after: actual, desktop: visible) else {
                throw LayoutIssue("系统限制了窗口的最小宽度，右侧空间不足。")
            }
            plan = arrangement
            return right
        } catch {
            let result = release()
            if result == "failed" { throw LayoutIssue("并排未完成，恢复原窗口布局失败。") }
            throw error
        }
    }

    func follow(desktop: CGRect) -> CGRect? {
        guard !restored, target.isCurrent, !target.fullScreen, let current = target.rect, let plan else { return nil }
        return plan.panel(after: current, desktop: desktop)
    }

    @discardableResult
    func release() -> String {
        guard !restored else { return "unchanged" }
        restored = true
        guard let current = target.rect else { return "closed" }
        if let applied, !current.nearlyMatches(applied) { return "userAdjusted" }
        if target.fullScreen { return "unchanged" }
        do {
            if let original, !current.nearlyMatches(original) {
                try target.apply(original)
                guard target.rect?.nearlyMatches(original, tolerance: 2) == true else { return "failed" }
            }
            if leftFullScreen { try target.changeFullScreen(true) }
            return "restored"
        } catch {
            return "failed"
        }
    }
}
