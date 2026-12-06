import AppKit

/// The status island: a black shape that unfolds from the notch of the screen you type on while you dictate.
/// Main thread only. It never takes focus, never intercepts clicks and never shows what was said; it is not in the
/// Dock or the app switcher.
@MainActor final class Indicator {
    /// `starting`: the hold is confirmed, but the microphone does not hear yet. Most microphones hear within a
    /// tenth of a second, so it shows no word, only the grey spinner: a word would flash past unread. After 1 s
    /// (`slowStartDelay`) without sound it becomes `startingSlowly`, which says why the wait (a slow input device,
    /// such as a Bluetooth headset). Either turns into `listening` or `handsFree` once the microphone hears.
    ///
    /// `update`: a newer version is known (see `updateReminder`). Shown in place of the fold after a dictation; it
    /// can be clicked, and it stays while the pointer is on it.
    enum State: Equatable {
        case hidden, starting, startingSlowly, listening, handsFree, transcribing, blocked(BlockReason)
        case update(Version)

        var isBlocked: Bool { if case .blocked = self { return true } else { return false } }
        var isUpdate: Bool { if case .update = self { return true } else { return false } }

        /// A message folds by itself after this time: a blocked reason after 1.5 s; the update reminder after 10 s
        /// (it shows once a day, and the user needs time to move the pointer to it). nil for every other state.
        var holdTime: TimeInterval? {
            switch self {
            case .blocked: return 1.5
            case .update: return 10
            default: return nil
            }
        }

        /// The button in the right wing, in place of the voice bars: the update reminder's "Download", which shows
        /// that the island can be clicked.
        var trailing: String { isUpdate ? "Download" : "" }

        var isRecording: Bool { self == .listening || self == .handsFree }
        var isStarting: Bool { self == .starting || self == .startingSlowly }

        /// The text in the left wing. None while recording or transcribing: the red dot and bars, or the blue
        /// spinner and wave, say it, and the island stays small. In hands-free the red dot blinks, so the user
        /// knows the recording goes on without the key; `motion` is false under Reduce Motion, where the dot
        /// cannot blink, so hands-free keeps its word there.
        func label(motion: Bool) -> String {
            switch self {
            case .hidden, .starting, .listening, .transcribing: return ""
            case .startingSlowly: return "Starting microphone"
            case .handsFree: return motion ? "" : "Hands-free"
            case .blocked(let reason): return reason.label
            case .update(let version): return "RadioType \(version)"   // the island shows no name elsewhere
            }
        }
    }

    /// How long `starting` waits for sound before it shows its word.
    static let slowStartDelay: TimeInterval = 1

    private(set) var state = State.hidden
    private let layers = IslandLayers()
    private let panel = IndicatorPanel(
        contentRect: CGRect(x: 0, y: 0, width: IslandMetrics.panelWidth, height: IslandMetrics.standInHeight),
        styleMask: [.borderless, .nonactivatingPanel],   // showing it activates nothing
        backing: .buffered,
        defer: true
    )
    /// Called when the user clicks the update reminder. The island folds after it.
    var onUpdateClick: (() -> Void)?

    /// The only part of the island that takes clicks: a clear panel over the update reminder, in front only while
    /// the reminder shows. The island's own panel is 640 pt wide and lets every click through to the menu bar;
    /// this one is exactly as large as the black shape, so a click beside it still reaches the menu bar.
    private let target = ClickTarget()
    private var reminder = QuietReminder(since: 0)
    private var pendingHide: DispatchWorkItem?
    private var generation = 0   // bumped by every state change; a fold that finishes late checks it
    private var placedScreen = CGRect.null   // frame of the screen the panel was last placed on
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.ignoresMouseEvents = true   // clicks pass through to the menu bar and windows below
        panel.hidesOnDeactivate = false   // shown even though the app is not the active one
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)   // above the menu bar, below menus
        // On every Space and over full-screen apps, left in place by Mission Control, skipped by Cmd-`.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let view = NSView(frame: CGRect(origin: .zero, size: panel.frame.size))
        view.wantsLayer = true
        view.layer?.addSublayer(layers.root)
        panel.contentView = view

        target.level = NSWindow.Level(rawValue: panel.level.rawValue + 1)
        target.collectionBehavior = panel.collectionBehavior
        target.onClick = { [weak self] in
            guard let self, self.state.isUpdate else { return }
            self.onUpdateClick?()
            self.set(.hidden)
        }
        target.onHover = { [weak self] over in self?.pointer(isOver: over) }
    }

    /// A message (see `State.holdTime`) folds itself unless another state is set first.
    func set(_ new: State) {
        pendingHide?.cancel()
        pendingHide = nil

        guard new != state || new.holdTime != nil else { return }
        let previous = state
        state = new
        generation += 1
        let motion = !reduceMotion
        if !new.isUpdate { target.orderOut(nil) }
        guard new != .hidden else { return fold(motion: motion) }
        if new == .handsFree { reminder = QuietReminder(since: CACurrentMediaTime()) }

        // A key press (after nothing or after a message) picks the screen; later states stay on it, even while
        // the island is still folding or showing a message from the last press.
        if !panel.isVisible || previous == .hidden || previous.holdTime != nil {
            let screen = islandScreen()
            if let screen, !panel.isVisible || screen.frame != placedScreen {
                place(on: screen)
                panel.orderFrontRegardless()
            } else if !panel.isVisible {
                return
            }
        }
        layers.show(new, motion: motion)   // fades the island in, if it is not shown

        if new.isUpdate {
            let island = layers.openRect
            target.setFrame(island.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY), display: false)
            target.orderFrontRegardless()
        }
        if let hold = new.holdTime { foldLater(after: hold) }
    }

    /// Folds the island after `delay`, unless another state is set first.
    private func foldLater(after delay: TimeInterval) {
        pendingHide?.cancel()
        let hide = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.set(.hidden) }
        }
        pendingHide = hide
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: hide)
    }

    /// The pointer is on the update reminder: it stays. It folds 1.5 s after the pointer leaves.
    private func pointer(isOver: Bool) {
        guard state.isUpdate else { return }
        if isOver {
            pendingHide?.cancel()
            pendingHide = nil
        } else {
            foldLater(after: 1.5)
        }
    }

    /// `peak` is the microphone's smoothed linear peak. Ignored unless recording; under Reduce Motion it only
    /// counts the quiet of hands-free.
    func setLevel(_ peak: Float) {
        if state == .handsFree, reminder.hear(peak, at: CACurrentMediaTime()) { layers.remind() }
        guard state.isRecording, !reduceMotion else { return }

        CATransaction.begin()
        CATransaction.setAnimationDuration(0.05)
        layers.apply(level: displayLevel(peak), phase: CACurrentMediaTime() * 9)
        CATransaction.commit()
    }

    /// Pins the panel to the top centre of `screen`, around its notch or a stand-in, closed. The panel's alpha
    /// stays 1; the island fades in and out in its own layers (see `IslandLayers.fadeRoot`).
    private func place(on screen: NSScreen) {
        placedScreen = screen.frame
        let notch = screen.notch.rect
        let size = CGSize(width: IslandMetrics.panelWidth, height: notch.height)

        panel.setFrame(CGRect(x: notch.midX - size.width / 2, y: notch.maxY - size.height,
                              width: size.width, height: size.height), display: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layers.root.frame = CGRect(origin: .zero, size: size)
        CATransaction.commit()
        layers.reset(notch: CGRect(x: (size.width - notch.width) / 2, y: 0, width: notch.width, height: size.height),
                     real: screen.notch.isReal)
    }

    /// Folds into the notch, then fades out (under Reduce Motion it only fades), then takes the panel off screen,
    /// unless a newer state has been set since (a key press while it was folding).
    private func fold(motion: Bool) {
        let fold = generation
        layers.fold(motion: motion) { [weak self] in
            guard let self, self.generation == fold else { return }
            self.panel.orderOut(nil)
            self.layers.stopMotion()
        }
    }
}

/// Hands-free records until the next key press, and types what it hears into the focused app, so a forgotten one
/// matters. While the user speaks, the bars move and they watch their text. After `delay` without a voice, and again
/// every `delay` while it stays quiet, the island pulses red (`IslandLayers.remind`).
struct QuietReminder {
    static let delay: TimeInterval = 10
    static let voice: Float = 0.3   // display level, about -38 dBFS: above a quiet room, below speech

    private var quietSince: TimeInterval

    init(since: TimeInterval) { quietSince = since }

    /// True when the island pulses now. `peak` as for `Indicator.setLevel`.
    mutating func hear(_ peak: Float, at now: TimeInterval) -> Bool {
        let voice = displayLevel(peak) >= Self.voice
        guard voice || now - quietSince >= Self.delay else { return false }
        quietSince = now   // a voice starts the count again, and so does a pulse
        return !voice
    }
}

/// A clear, borderless panel that takes clicks and shows a pointing hand, without focus and without making the app
/// active: the app that the user types into stays in front. AppKit lets a click through the clear pixels of a
/// window unless `ignoresMouseEvents` is set to false, so it is set explicitly.
private final class ClickTarget: NSPanel {
    var onClick: (() -> Void)?
    var onHover: ((Bool) -> Void)?

    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 1, height: 1),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        hidesOnDeactivate = false
        ignoresMouseEvents = false
        contentView = TargetView()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    private final class TargetView: NSView {
        private var target: ClickTarget? { window as? ClickTarget }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }   // the first click counts
        override func mouseDown(with event: NSEvent) { target?.onClick?() }
        override func mouseEntered(with event: NSEvent) { target?.onHover?(true) }
        override func mouseExited(with event: NSEvent) { target?.onHover?(false) }
        override func cursorUpdate(with event: NSEvent) { NSCursor.pointingHand.set() }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .cursorUpdate,
                                                                   .activeAlways, .inVisibleRect],
                                           owner: self))
        }
    }
}

private final class IndicatorPanel: NSPanel {
    override var canBecomeKey: Bool { false }   // never takes keyboard focus
    override var canBecomeMain: Bool { false }
    // AppKit would push a window that overlaps the menu bar down below it; the island belongs up there.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
