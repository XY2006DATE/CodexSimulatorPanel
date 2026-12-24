import AppKit

struct HostBounds {
    let window: CGRect
    let workspace: CGRect?
}

struct FloatPosition {
    enum Location: String { case split, besideWindow, conversationEdge, fallback }
    let location: Location
    let rect: CGRect

    // All frames here are in top-left, global AX coordinates.
    static func place(host: HostBounds, screen: CGRect, aspect: CGFloat, small: Bool) -> Self? {
        let window = host.window.intersection(screen)
        guard window.width > 300, window.height > 310, aspect > 0, aspect.isFinite else { return nil }
        let free = floor(screen.maxX - window.maxX)
        let beside = free >= (small ? 194 : 234)
        let workspace = host.workspace?.intersection(window) ?? CGRect.null
        let usable = workspace.width >= 180 && workspace.height >= 240
        // On smaller or full-screen desktops align to the conversation edge.
        // If there is no layout information, leave the right half alone.
        let safe = usable ? workspace : CGRect(x: window.minX, y: window.minY,
                                                width: window.width * 0.5, height: window.height)
        let top = window.minY + (beside ? 8 : 54)
        let bottomInset = beside ? 8 : min(152, window.height * 0.21)
        let maxHeight = floor((window.maxY - bottomInset - top) * (small ? 0.74 : 1))
        // Keep the label and drag handle available on narrow conversations.
        let preferred = small ? max(232, safe.width * 0.26) : max(264, safe.width * 0.36)
        let widthLimit = beside ? free - 8 : min(safe.width - 8, preferred)
        let pad: CGFloat = aspect > 1.7 ? 0.052 : 0.086
        let ratio = (aspect + pad) / (1 + pad)
        let width = floor(min(small ? 295 : 440, widthLimit, (maxHeight - 66) / ratio + 28))
        let height = ceil((width - 28) * ratio + 66)
        guard width >= 150, height >= 145 else { return nil }
        let x = beside ? window.maxX + 4 : safe.maxX - width - 4
        let y = top + floor((maxHeight - height) * (beside ? 0.5 : 0.22))
        let rect = CGRect(x: floor(x), y: floor(y), width: width, height: height)
        guard screen.contains(rect) else { return nil }
        return Self(location: beside ? .besideWindow : (usable ? .conversationEdge : .fallback), rect: rect)
    }
}

struct DesktopArea {
    let frame: CGRect
    let visible: CGRect

    static func best(for window: CGRect, among areas: [Self]) -> Self? {
        func score(_ area: Self) -> CGFloat {
            let shared = window.intersection(area.frame)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        return areas.filter { score($0) > 0 }.max { score($0) < score($1) }
    }
}

extension CGRect {
    func nearlyMatches(_ other: CGRect, tolerance: CGFloat = 1) -> Bool {
        abs(minX - other.minX) <= tolerance && abs(minY - other.minY) <= tolerance &&
        abs(width - other.width) <= tolerance && abs(height - other.height) <= tolerance
    }
}

/// Keep the two native windows disjoint even if the window manager enforces
/// a minimum content width, adjusts the origin or rounds a frame to pixels.
struct SideBySide {
    static let minPanelWidth: CGFloat = 210
    static let minHostWidth: CGFloat = 690
    let target: CGRect
    let preferredWidth: CGFloat

    static func propose(window: CGRect, desktop: CGRect, aspect: CGFloat,
                        small: Bool, fill: Bool) -> Self? {
        guard aspect > 0, aspect.isFinite, desktop.height >= 360,
              desktop.width >= minHostWidth + minPanelWidth else { return nil }
        let height = fill ? floor(desktop.height) : floor(min(desktop.height, window.height))
        guard height >= 360 else { return nil }
        let widthForDevice = ceil((height - 66) * 1.052 / (aspect + 0.052) + 30)
        let preferred = min(small ? 295 : 490, max(small ? 236 : 310, widthForDevice),
                            floor(desktop.width - minHostWidth))
        let maxWidth = floor(desktop.width - preferred)
        let original = fill ? desktop : window
        let left = max(ceil(desktop.minX), min(original.minX, floor(desktop.maxX - minHostWidth - preferred)))
        let top = max(ceil(desktop.minY), min(original.minY, floor(desktop.maxY - height)))
        let width = floor(min(original.width, maxWidth, desktop.maxX - preferred - left))
        guard width > 400 else { return nil }
        return Self(target: CGRect(x: left, y: top, width: width, height: height), preferredWidth: preferred)
    }

    /// Never return the requested rectangle until we have read the actual host frame back.
    func panel(after actual: CGRect, desktop: CGRect) -> CGRect? {
        guard !actual.isNull, !actual.isInfinite, actual.width > 400, actual.height >= 340,
              actual.minX.isFinite, actual.minY.isFinite, actual.maxX.isFinite, actual.maxY.isFinite,
              actual.intersects(desktop) else { return nil }
        let left = ceil(actual.maxX)
        let top = ceil(max(desktop.minY, actual.minY))
        let width = min(preferredWidth, floor(desktop.maxX - left))
        let height = floor(min(desktop.maxY, actual.maxY)) - top
        guard width >= Self.minPanelWidth, height >= 340 else { return nil }
        let result = CGRect(x: left, y: top, width: width, height: height)
        guard desktop.contains(result), !actual.intersects(result) || actual.intersection(result).isEmpty else { return nil }
        return result
    }
}
