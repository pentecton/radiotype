import AppKit

// Where the status island goes: which screen, where that screen's notch is (or a stand-in for one),
// and the island's outline. Everything but the last function is pure, so it can be tested.

/// Sizes in points. The panel is a fixed strip across the top centre of the screen; the island grows inside it.
enum IslandMetrics {
    static let panelWidth: CGFloat = 640
    static let shoulder: CGFloat = 8        // the concave curve where the island meets the top edge
    static let radius: CGFloat = 12         // bottom corners when open
    static let wingInset: CGFloat = 14      // outer edge of a wing to its content
    static let glyph: CGFloat = 12
    static let gap: CGFloat = 8             // glyph to label
    static let notchGap: CGFloat = 12       // label (or the voice bars) to the notch
    static let bars: CGFloat = 25           // five voice bars, 3 pt wide, 5.5 pt apart
    static let minWing: CGFloat = wingInset + bars + notchGap   // a wing without a word: 51 pt
    static let standInWidth: CGFloat = 180
    static let standInHeight: CGFloat = 24  // used when the menu bar is hidden
}

/// The notch, or the stand-in drawn on a screen without one. `rect` is in Cocoa screen coordinates.
struct Notch: Equatable {
    var rect: CGRect
    var isReal: Bool
}

/// A real notch has a top safe-area inset; its width is what the two menu bar areas beside it leave over.
func notch(screenFrame f: CGRect, safeAreaTop: CGFloat, leftAreaWidth: CGFloat?, rightAreaWidth: CGFloat?,
           menuBarHeight: CGFloat) -> Notch {
    if safeAreaTop > 0, let left = leftAreaWidth, let right = rightAreaWidth, f.width - left - right > 0 {
        let rect = CGRect(x: f.minX + left, y: f.maxY - safeAreaTop, width: f.width - left - right, height: safeAreaTop)
        return Notch(rect: rect, isReal: true)
    }

    let height = menuBarHeight > 0 ? menuBarHeight : IslandMetrics.standInHeight
    let width = IslandMetrics.standInWidth
    return Notch(rect: CGRect(x: f.midX - width / 2, y: f.maxY - height, width: width, height: height), isReal: false)
}

extension NSScreen {
    var notch: Notch {
        RadioType.notch(
            screenFrame: frame, safeAreaTop: safeAreaInsets.top,
            leftAreaWidth: auxiliaryTopLeftArea?.width, rightAreaWidth: auxiliaryTopRightArea?.width,
            menuBarHeight: frame.maxY - visibleFrame.maxY
        )
    }
}

/// Both wings get the same width, so the notch stays centred. Wide enough for the voice bars, and for the left
/// wing's glyph and label (`labelWidth` 0: no label), and for the right wing's text in place of the bars
/// (`trailingWidth`, the version of the update reminder), and never so wide that the island leaves the panel.
func wingWidth(labelWidth: CGFloat, notchWidth: CGFloat, trailingWidth: CGFloat = 0) -> CGFloat {
    let m = IslandMetrics.self
    let label = labelWidth > 0 ? ceil(labelWidth) + m.gap : 0
    let trailing = trailingWidth > 0 ? m.wingInset + ceil(trailingWidth) + m.notchGap : 0
    let fit = max(m.minWing, m.wingInset + m.glyph + label + m.notchGap, trailing)
    return min(fit, (m.panelWidth - 2 * m.shoulder - notchWidth) / 2)
}

/// The island's outline, y up: flat top at `top`, rounded bottom corners, and a concave shoulder outside each top
/// corner. Every input gives the same sequence of elements, so Core Animation can morph one outline into another.
func islandPath(width: CGFloat, height: CGFloat, radius: CGFloat, shoulder: CGFloat,
                centerX: CGFloat, top: CGFloat) -> CGPath {
    let h = max(height, 0), w = max(width, 0)
    let r = min(radius, h / 2, w / 2), s = min(shoulder, h / 2, w / 2)
    let x0 = centerX - w / 2, x1 = centerX + w / 2, bottom = top - h

    let p = CGMutablePath()
    p.move(to: CGPoint(x: x0 - s, y: top))
    p.addQuadCurve(to: CGPoint(x: x0, y: top - s), control: CGPoint(x: x0, y: top))
    p.addLine(to: CGPoint(x: x0, y: bottom + r))
    p.addQuadCurve(to: CGPoint(x: x0 + r, y: bottom), control: CGPoint(x: x0, y: bottom))
    p.addLine(to: CGPoint(x: x1 - r, y: bottom))
    p.addQuadCurve(to: CGPoint(x: x1, y: bottom + r), control: CGPoint(x: x1, y: bottom))
    p.addLine(to: CGPoint(x: x1, y: top - s))
    p.addQuadCurve(to: CGPoint(x: x1 + s, y: top), control: CGPoint(x: x1, y: top))
    p.closeSubpath()
    return p
}

/// The index of the screen that holds most of `window`, or nil if no screen holds any of it. `window` comes from
/// the window list: measured from the top left of the main screen, y down. `screens` are Cocoa frames, measured
/// from the bottom left of the main screen, y up; the main screen comes first, as in `NSScreen.screens`.
func screenIndex(holding window: CGRect, screens: [CGRect]) -> Int? {
    guard let main = screens.first else { return nil }
    let flipped = CGRect(x: window.minX, y: main.maxY - window.maxY, width: window.width, height: window.height)
    var best: (index: Int, area: CGFloat)?
    for (index, screen) in screens.enumerated() {
        let shared = screen.intersection(flipped)
        let area = shared.isNull ? 0 : shared.width * shared.height
        if area > (best?.area ?? 0) { best = (index, area) }
    }
    return best?.index
}

/// The screen of the window the user is typing in, so the island shows where they look: the front window of the
/// frontmost app, from the window list. That list gives each window's owner and bounds without Screen Recording
/// permission; the app reads nothing else from it (no titles, no contents) and no Accessibility value.
/// Without such a window (the desktop, an app with none open), the screen under the pointer.
@MainActor func islandScreen() -> NSScreen? {
    let screens = NSScreen.screens
    if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
       let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
           as? [[String: Any]],
       // front to back; layer 0 holds ordinary windows, not menus, panels over the menu bar or the Dock
       let front = windows.first(where: {
           ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid
               && ($0[kCGWindowLayer as String] as? NSNumber)?.intValue == 0
       }),
       let bounds = (front[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }),
       let index = screenIndex(holding: bounds, screens: screens.map(\.frame)) {
        return screens[index]
    }
    let pointer = NSEvent.mouseLocation
    return screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
}
