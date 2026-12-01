import AppKit

/// Pure hold-to-talk state machine for the trigger modifier key. No clocks, no AppKit.
/// Two taps are a double-tap when the second key down comes at most `doubleTapWindow` after the first release.
/// A press is a hold after `minimumHold`, or after `secondPressHold` when it starts within `doubleTapWindow` of a
/// tap: it may be the second tap of a double-tap, and people often hold a second tap longer than 150 ms.
/// For the same reason, a hold let go before `secondPressHold` can still be the first tap of a double-tap.
struct HoldDetector {
    enum Outcome: Equatable { case nothing, armed, released(wasRecording: Bool), doubleTapped }

    let minimumHold: TimeInterval
    let doubleTapWindow: TimeInterval
    let secondPressHold: TimeInterval
    /// How long the current press must be held to be a hold: `minimumHold`, or `secondPressHold` for a possible
    /// second tap.
    private(set) var holdThreshold: TimeInterval
    private var pressedAt: TimeInterval?   // non-nil while the key is physically held
    private var recording = false          // true once the hold reached `holdThreshold`
    private var consumed = false           // the rest of this press reports nothing
    private var lastTapAt: TimeInterval?   // release time of a tap that may become the first half of a double-tap

    init(minimumHold: TimeInterval = 0.15, doubleTapWindow: TimeInterval = 0.4, secondPressHold: TimeInterval = 0.3) {
        self.minimumHold = minimumHold
        self.doubleTapWindow = doubleTapWindow
        self.secondPressHold = secondPressHold
        self.holdThreshold = minimumHold
    }

    mutating func flagsChanged(isDown: Bool, at time: TimeInterval) -> Outcome {
        guard isDown else { return release(at: time) }
        guard pressedAt == nil else { return .nothing }

        pressedAt = time
        recording = false
        consumed = false
        let maySecondTap = lastTapAt.map { time - $0 <= doubleTapWindow } ?? false
        holdThreshold = maySecondTap ? secondPressHold : minimumHold
        return .armed
    }

    /// True exactly once per hold, when the key has been held for `holdThreshold`. `keyDown` is the physical key
    /// state now: a check that runs late, after the key went up but before its release event was handled, is no hold.
    mutating func check(at time: TimeInterval, keyDown: Bool = true) -> Bool {
        guard let start = pressedAt, keyDown, !recording, !consumed, time - start >= holdThreshold else { return false }

        recording = true
        return true
    }

    /// The current press has done its job (it ended hands-free mode): no hold, no tap, no release from it.
    mutating func consume() {
        if pressedAt != nil { consumed = true }
    }

    /// Watchdog: the physical key state disagrees with ours (a release event was missed).
    mutating func reconcile(isDown: Bool) -> Outcome {
        isDown ? .nothing : release(at: nil)
    }

    /// `time` is nil for a release found by the watchdog, which never counts as a tap.
    private mutating func release(at time: TimeInterval?) -> Outcome {
        guard let start = pressedAt else { return .nothing }

        let (wasRecording, wasConsumed, previousTap) = (recording, consumed, lastTapAt)
        (pressedAt, recording, consumed, lastTapAt) = (nil, false, false, nil)
        if wasConsumed { return .nothing }
        guard let time else { return .released(wasRecording: wasRecording) }
        if wasRecording {
            // Let go before `secondPressHold`: maybe a slow first tap. A second press cannot get here (it needs
            // `secondPressHold` to record at all), so this never chains into a third tap.
            if time - start < secondPressHold { lastTapAt = time }
            return .released(wasRecording: true)
        }

        if let previousTap, start - previousTap <= doubleTapWindow { return .doubleTapped }
        lastTapAt = time
        return .released(wasRecording: false)
    }
}

/// Watchdog test: the trigger key counts as released only when both the physical key state and the
/// device-dependent flag bit say it is up. Hardware sets the key state; synthetic and remote-desktop
/// input (Screen Sharing, VNC) sets only the flag bit.
func triggerHeld(keyDown: Bool, flags: UInt64, mask: UInt) -> Bool {
    keyDown || flags & UInt64(mask) != 0
}

/// Global push-to-talk trigger. Listens to `.flagsChanged` only. All callbacks run on the main thread:
/// `onDown` as soon as the trigger modifier goes down, then either `onPress` once it has been held for 150 ms (300 ms
/// for a press that may be the second tap of a double-tap) and `onRelease` when it is let go, or `onTap` when it is
/// let go before that, or `onDoubleTap` when that tap is the second of a double-tap. After `endPress()`, the rest of
/// the current press calls nothing.
final class Trigger {
    var onDown: (() -> Void)?
    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?   // only after an onPress
    var onTap: (() -> Void)?       // only after an onDown with no onPress
    var onDoubleTap: (() -> Void)? // in place of onTap; may also follow an onRelease less than 0.7 s earlier

    private var detector = HoldDetector()
    private var monitor: Any?
    private var pendingCheck: DispatchWorkItem?
    private var watchdog: Timer?

    func start() {
        guard monitor == nil, AXIsProcessTrusted() else { return }

        monitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handle(event)
        }
    }

    private func handle(_ event: NSEvent) {
        let isDown = event.modifierFlags.rawValue & Settings.triggerKey.deviceMask != 0
        // When the key moved, not when this handler runs: starting the microphone can hold up the main thread
        // for a few hundred milliseconds, and a quick tap must not look like a hold because of that.
        // `timestamp` and `systemUptime` share one clock (time since boot).
        let outcome = detector.flagsChanged(isDown: isDown, at: event.timestamp)
        // which modifiers changed, as raw bits: key states only
        devLog(String(format: "key %@ (event, flags 0x%@, %.0f ms ago) → %@", isDown ? "down" : "up",
                      String(event.modifierFlags.rawValue, radix: 16),
                      (ProcessInfo.processInfo.systemUptime - event.timestamp) * 1000, "\(outcome)"))

        switch outcome {
        case .nothing:
            if !isDown { stopTimers() }   // the release of a press ended by endPress()
        case .armed:
            let item = DispatchWorkItem { [weak self] in self?.holdCheck() }
            pendingCheck = item
            DispatchQueue.main.asyncAfter(deadline: .now() + detector.holdThreshold, execute: item)
            onDown?()
        case .released(let wasRecording):
            finishHold(wasRecording: wasRecording)
        case .doubleTapped:
            stopTimers()
            onDoubleTap?()
        }
    }

    /// Called from `onDown`: this press has done its job. No hold, tap or release callback follows from it.
    /// The watchdog still runs, so a missed release cannot leave the next press ignored.
    func endPress() {
        detector.consume()
        pendingCheck?.cancel()
        pendingCheck = nil
        startWatchdog()
    }

    private func holdCheck() {
        pendingCheck = nil
        let keyDown = triggerIsDown()
        guard detector.check(at: ProcessInfo.processInfo.systemUptime, keyDown: keyDown) else {
            // Key already up: its release event is still queued, or was missed and the watchdog ends the press.
            if !keyDown { startWatchdog() }
            return
        }
        startWatchdog()
        onPress?()
    }

    private func startWatchdog() {
        guard watchdog == nil else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.reconcile() }
        RunLoop.main.add(timer, forMode: .common)   // .common: it also fires while a menu is open
        watchdog = timer
    }

    /// Asks the system whether the key is still down, in case its release event never arrived.
    private func reconcile() {
        let isDown = triggerIsDown()
        if case .released(let wasRecording) = detector.reconcile(isDown: isDown) {
            devLog("key up (watchdog) → recording \(wasRecording)")
            finishHold(wasRecording: wasRecording)
        } else if !isDown {
            stopTimers()   // a press ended by endPress() is over
        }
    }

    /// The physical state of the trigger key now, from the system rather than from the events handled so far.
    private func triggerIsDown() -> Bool {
        let key = Settings.triggerKey
        return triggerHeld(
            keyDown: CGEventSource.keyState(.combinedSessionState, key: key.keyCode),
            flags: CGEventSource.flagsState(.combinedSessionState).rawValue,
            mask: key.deviceMask
        )
    }

    private func finishHold(wasRecording: Bool) {
        stopTimers()
        if wasRecording { onRelease?() } else { onTap?() }
    }

    private func stopTimers() {
        pendingCheck?.cancel()
        pendingCheck = nil
        watchdog?.invalidate()
        watchdog = nil
    }
}
