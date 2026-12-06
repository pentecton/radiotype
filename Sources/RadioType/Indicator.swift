import AppKit

/// The status island: a black shape that unfolds from the notch of the screen you type on while you dictate.
/// Main thread only. It never takes focus, never intercepts clicks and never shows what was said; it is not in the
/// Dock or the app switcher.
@MainActor final class Indicator {
    /// `starting`: the hold is confirmed, but the microphone does not hear yet. Most microphones hear within a
    /// tenth of a second, so it shows no word, only the grey spinner: a word would flash past unread. After 1 s
    /// (`slowStartDelay`) without sound it becomes `startingSlowly`, which says why the wait (a slow input device,
    /// such as a Bluetooth headset). Either turns into `listening` or `handsFree` once the microphone hears.
    enum State: Equatable {
        case hidden, starting, startingSlowly, listening, handsFree, transcribing, blocked(BlockReason)

        var isBlocked: Bool { if case .blocked = self { return true } else { return false } }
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
    }

    /// `.blocked` folds itself after 1.5 s unless another state is set first.
    func set(_ new: State) {
        pendingHide?.cancel()
        pendingHide = nil

        guard new != state || new.isBlocked else { return }
        let previous = state
        state = new
        generation += 1
        let motion = !reduceMotion
        guard new != .hidden else { return fold(motion: motion) }
        if new == .handsFree { reminder = QuietReminder(since: CACurrentMediaTime()) }

        // A key press (after nothing or after a blocked message) picks the screen; later states stay on it,
        // even while the island is still folding or showing a message from the last press.
        if !panel.isVisible || previous == .hidden || previous.isBlocked {
            let screen = islandScreen()
            if let screen, !panel.isVisible || screen.frame != placedScreen {
                place(on: screen)
                panel.orderFrontRegardless()
            } else if !panel.isVisible {
                return
            }
        }
        layers.show(new, motion: motion)   // fades the island in, if it is not shown

        if new.isBlocked {
            let hide = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.set(.hidden) }
            }
            pendingHide = hide
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: hide)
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

private final class IndicatorPanel: NSPanel {
    override var canBecomeKey: Bool { false }   // never takes keyboard focus
    override var canBecomeMain: Bool { false }
    // AppKit would push a window that overlaps the menu bar down below it; the island belongs up there.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
