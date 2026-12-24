import AppKit

@main
struct PlacementTests {
    static func main() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let conversation = CGRect(x: 322, y: 54, width: 518, height: 928)
        let rightPane = CGRect(x: 841, y: 0, width: 671, height: 982)
        for offset in [CGPoint.zero, CGPoint(x: -1512, y: -200), CGPoint(x: 1700, y: 280)] {
            func move(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: offset.x, dy: offset.y) }
            let display = move(screen)
            let sliced = HostBounds(window: display, workspace: move(conversation))
            let standalone = HostBounds(window: move(CGRect(x: 0, y: 35, width: 1000, height: 900)), workspace: nil)
            let full = HostBounds(window: display, workspace: move(CGRect(x: 322, y: 54, width: 1190, height: 928)))
            for aspect in [2.17, 1.33, 0.75, 0.46] {
                for small in [false, true] {
                    func place(_ host: HostBounds) -> FloatPosition {
                        let pos = FloatPosition.place(host: host, screen: display, aspect: aspect, small: small)!
                        precondition(display.contains(pos.rect))
                        return pos
                    }
                    let split = place(sliced)
                    precondition(split.location == .conversationEdge)
                    precondition(move(conversation).contains(split.rect))
                    precondition(!move(rightPane).intersects(split.rect))
                    precondition(split.rect.width >= 230)
                    precondition(split.rect.maxY <= display.maxY - 152)
                    let outside = place(standalone)
                    precondition(outside.location == .besideWindow)
                    precondition(!outside.rect.intersects(standalone.window))
                    precondition(outside.rect.minX > standalone.window.maxX)
                    let noSplit = place(full)
                    precondition(noSplit.rect.maxX == display.maxX - 4)
                    let unknown = place(HostBounds(window: display, workspace: nil))
                    precondition(unknown.location == .fallback && !move(rightPane).intersects(unknown.rect))
                }
            }
            let normal = FloatPosition.place(host: sliced, screen: display, aspect: 2.17, small: false)!
            let small = FloatPosition.place(host: sliced, screen: display, aspect: 2.17, small: true)!
            precondition(small.rect.width < normal.rect.width)
        }
        for x: CGFloat in [0, -1512, 1950] {
            let desktop = CGRect(x: x, y: -35, width: 1512, height: 900)
            let area = DesktopArea(frame: desktop.insetBy(dx: 0, dy: -35), visible: desktop)
            let other = DesktopArea(frame: desktop.offsetBy(dx: desktop.width, dy: 0), visible: desktop)
            precondition(DesktopArea.best(for: desktop, among: [other, area])?.frame == area.frame)
            for original in [desktop, desktop.insetBy(dx: 80, dy: 50),
                             CGRect(x: x + 640, y: 10, width: 870, height: 650),
                             CGRect(x: x + 20, y: 10, width: 810, height: 620)] {
                for aspect in [2.17, 1.33, 0.75, 0.46] {
                    for small in [true, false] {
                        for fill in [true, false] {
                            let plan = SideBySide.propose(window: original, desktop: desktop,
                                                         aspect: aspect, small: small, fill: fill)!
                            let host = plan.target
                            let phone = plan.panel(after: host, desktop: desktop)!
                            precondition(desktop.contains(host) && desktop.contains(phone))
                            precondition(host.maxX == phone.minX && host.intersection(phone).isEmpty)
                            precondition(host.minY == phone.minY && host.height == phone.height)
                            if fill { precondition(host.minX == desktop.minX && phone.maxX == desktop.maxX) }
                            if !fill && original.maxX <= desktop.maxX - plan.preferredWidth {
                                precondition(host == original)
                            }
                            precondition(plan.panel(after: desktop, desktop: desktop) == nil)
                            let clamped = CGRect(x: x, y: 0, width: 1280.5, height: 600)
                            let reduced = plan.panel(after: clamped, desktop: desktop)!
                            precondition(reduced.minX >= clamped.maxX && reduced.maxX <= desktop.maxX)
                        }
                    }
                }
            }
        }
        let narrow = CGRect(x: 0, y: 0, width: 880, height: 640)
        precondition(SideBySide.propose(window: narrow, desktop: narrow, aspect: 2.17, small: false, fill: false) == nil)
        print("PASS: split geometry, host size limits, panels, compact size and secondary displays")
    }
}
