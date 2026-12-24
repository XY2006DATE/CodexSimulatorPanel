import Foundation

private let desktop = CGRect(x: -1512, y: 32, width: 1512, height: 900)
private let original = desktop.insetBy(dx: 40, dy: 30)

/// Behave like a window manager that can clamp, reject or partially apply a request.
private final class FakeWindow: LayoutWindow {
    enum Write: Equatable {
        case full(Bool)
        case frame(CGRect)
    }

    var rect: CGRect?
    var fullScreen: Bool
    var isCurrent = true
    var writes: [Write] = []
    var afterApply: ((FakeWindow) throws -> Void)?
    private var windowed: CGRect

    init(frame: CGRect = original, fullScreen: Bool = false) {
        windowed = frame
        self.fullScreen = fullScreen
        rect = fullScreen ? desktop : frame
    }

    func changeFullScreen(_ full: Bool) throws {
        writes.append(.full(full))
        precondition(fullScreen != full)
        if full { windowed = rect! }
        fullScreen = full
        rect = full ? desktop : windowed
    }

    func apply(_ frame: CGRect) throws {
        precondition(!fullScreen)
        writes.append(.frame(frame))
        rect = frame
        try afterApply?(self)
    }
}

@main
struct SplitSessionTests {
    static func begin(_ session: SplitSession, visible: CGRect? = desktop,
                      allowExit: Bool = false, aspect: CGFloat = 2.17) throws -> CGRect {
        try session.begin(desktop: { visible }, aspect: aspect, small: false, allowFullScreenExit: allowExit)
    }

    static func rejected(_ attempt: @autoclosure () throws -> CGRect, line: UInt = #line) throws {
        do {
            _ = try attempt()
            preconditionFailure("Unexpected split at test line \(line)")
        } catch is LayoutIssue {}
    }

    static func normal() throws {
        let window = FakeWindow()
        // The panel must use the frame actually granted, including subpixel rounding.
        window.afterApply = { target in
            target.afterApply = nil
            target.rect!.size.width += 37.5
        }
        let session = SplitSession(window: window)
        let panel = try begin(session)
        let actual = window.rect!
        precondition(window.writes.count == 1 && actual != original && session.applied == actual)
        precondition(desktop.contains(panel) && panel.minX == ceil(actual.maxX))
        precondition(actual.intersection(panel).isEmpty && session.follow(desktop: desktop) == panel)
        window.isCurrent = false
        precondition(session.follow(desktop: desktop) == nil)
        window.isCurrent = true
        precondition(session.release() == "restored" && session.restored)
        precondition(window.writes.count == 2 && window.rect == original)
        precondition(session.release() == "unchanged" && window.writes.count == 2)

        let narrow = FakeWindow(frame: CGRect(x: -1480, y: 54, width: 830, height: 690))
        let noResize = SplitSession(window: narrow)
        _ = try begin(noResize)
        noResize.release()
        precondition(noResize.follow(desktop: desktop) == nil && narrow.writes.isEmpty)
    }

    static func fullScreen() throws {
        let window = FakeWindow(fullScreen: true)
        try rejected(try begin(SplitSession(window: window)))
        precondition(window.fullScreen && window.writes.isEmpty)

        let session = SplitSession(window: window)
        let panel = try begin(session, allowExit: true)
        let host = window.rect!
        precondition(session.leftFullScreen && !window.fullScreen)
        precondition(host.union(panel) == desktop && host.intersection(panel).isEmpty)
        precondition(session.release() == "restored" && window.fullScreen)
        precondition(window.writes == [.full(false), .frame(host), .frame(original), .full(true)])

        let failed = SplitSession(window: window)
        try rejected(try begin(failed, visible: nil, allowExit: true))
        precondition(failed.restored && window.fullScreen)
        precondition(window.writes.suffix(2) == [.full(false), .full(true)])
    }

    static func rollback() throws {
        for partialFailure in [true, false] {
            let window = FakeWindow()
            window.afterApply = { target in
                target.afterApply = nil
                // A partial write or an enforced minimum width can both prevent docking.
                target.rect = desktop.insetBy(dx: 12, dy: 10)
                if partialFailure { throw LayoutIssue("Partial resize") }
            }
            let session = SplitSession(window: window)
            try rejected(try begin(session))
            precondition(session.restored && window.rect == original)
            precondition(window.writes.count == 2 && window.writes.last == .frame(original))
            precondition(session.release() == "unchanged" && window.writes.count == 2)
        }

        let window = FakeWindow()
        let session = SplitSession(window: window)
        _ = try begin(session)
        window.afterApply = { $0.rect!.size.width -= 20 }
        precondition(session.release() == "failed")
    }

    static func manualAdjustment() throws {
        for full in [true, false] {
            let window = FakeWindow(fullScreen: full)
            let session = SplitSession(window: window)
            _ = try begin(session, allowExit: full)
            let writes = window.writes
            let manual = window.rect!.insetBy(dx: 40, dy: 15)
            window.rect = manual
            let panel = session.follow(desktop: desktop)!
            precondition(panel.minX == manual.maxX && panel.minY == manual.minY)
            precondition(session.release() == "userAdjusted")
            precondition(window.rect == manual && !window.fullScreen && window.writes == writes)
        }
    }

    static func unavailable() throws {
        let window = FakeWindow()
        window.isCurrent = false
        try rejected(try begin(SplitSession(window: window)))
        window.isCurrent = true
        try rejected(try begin(SplitSession(window: window), visible: .zero))
        try rejected(try begin(SplitSession(window: window), aspect: .nan))
        precondition(window.writes.isEmpty)

        let session = SplitSession(window: window)
        _ = try begin(session)
        let writes = window.writes
        for frame in [desktop, .zero, .null, .infinite, desktop.offsetBy(dx: -desktop.width, dy: 0),
                      CGRect(x: CGFloat.nan, y: 40, width: 800, height: 600),
                      CGRect(x: -1200, y: 40, width: 0, height: 600),
                      CGRect(x: -1400, y: 40, width: 800, height: 100)] {
            window.rect = frame
            precondition(session.follow(desktop: desktop) == nil)
        }
        window.rect = nil
        precondition(session.follow(desktop: desktop) == nil && session.release() == "closed")
        precondition(window.writes == writes)
    }

    static func main() throws {
        try normal()
        try fullScreen()
        try rollback()
        try manualAdjustment()
        try unavailable()
        print("PASS: split session, full screen, rollback, manual resize and invalid geometry")
    }
}
