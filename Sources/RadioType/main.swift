// RadioType: hold the trigger key, speak, let go, and the words are typed where the cursor is.
//
// This file is the app itself: start-up, the menu bar item, and the dictation state machine
//     idle → recording (key held, or hands-free after a double-tap) → transcribing and typing → idle
// Everything runs on the main thread except the speech engine and typing, which run one job at a time on `work`.
// Audio and text stay in memory. Production builds write no log at all; development builds (bundle.sh --dev) log
// state names, error codes and sound levels, never what was said.

import AppKit
import Carbon.HIToolbox   // IsSecureEventInputEnabled
#if RT_DEV_LOG
import os

private let devLogger = Logger(subsystem: "RadioType", category: "dev")
#endif

/// Development builds only (`scripts/bundle.sh --dev`): one line in the system log, shown in Console. Pass state
/// names, error codes and numbers, never what was said. In any other build the body is empty and the message is
/// never built, so the production binary holds no logging code; bundle.sh checks that.
@inline(__always) func devLog(_ message: @autoclosure () -> String) {
    #if RT_DEV_LOG
    let text = message()
    devLogger.log("\(text, privacy: .public)")
    #endif
}

/// True if another process runs an app with this bundle ID. Not in a build without a bundle (tests, `swift run`).
func anotherCopyIsRunning() -> Bool {
    guard let id = Bundle.main.bundleIdentifier else { return false }
    let me = ProcessInfo.processInfo.processIdentifier
    return NSRunningApplication.runningApplications(withBundleIdentifier: id).contains { $0.processIdentifier != me }
}

/// What the parts of one dictation share, used only on the `work` queue: once a part could not be typed, no later
/// part of that dictation is typed. The object also names its dictation: the main thread compares it by identity.
final class DictationParts: @unchecked Sendable {
    var failed = false
}

/// The delegate of a second copy. Once launched (only then can the app come to the front), it says that another copy
/// runs, and quits. The app's own delegate is never made, so this copy does not record, type or change the sound.
@MainActor
final class AnotherCopy: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let alert = NSAlert()
        alert.messageText = "RadioType is already running"
        alert.informativeText = "Its icon is in the menu bar. To use this copy instead, quit the other one first."
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
        NSApp.terminate(nil)
    }
}

// First, before whisper.cpp or parakeet.cpp is ever called.
clearWhisperEnvironment()

// NSApplication comes first: the indicator panel and Typist's Accessibility queries need it to exist.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

// One copy at a time. Two copies (say, one from Homebrew and one from a download) would both record and both type
// every dictation, and the start of a second copy would give back the sound that the first one lowered while it
// records. So a second copy gets a delegate that only says why it stops, and stops.
if anotherCopyIsRunning() {
    devLog("another copy is running")
    let notice = MainActor.assumeIsolated { AnotherCopy() }
    app.delegate = notice
    app.run()   // does not return: the notice quits the app
}

// Top-level code runs on the main thread. A global, so the delegate lives as long as the app (the property is weak).
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.run()

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let trigger = Trigger()
    private let microphone = Microphone()
    private let indicator = Indicator()

    private let work = DispatchQueue(label: "RadioType.work")   // serial: the speech engine and typing
    private var transcriber: (any Transcriber)?   // set on the main thread, used only on `work`
    private var running: Model?                   // the model of `transcriber`
    private var downloadingEngine: Engine?        // the model being downloaded, for the menu

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let blueDot = MenuBarDotView()   // over the icon while a newer version is known (see `menuBarDot`)
    private let menu = NSMenu()
    private var statusLine: NSMenuItem?   // the menu's status line, retitled while the menu is open
    private let updates = Updates(project: About.info("RTProjectURL"), running: About.info("CFBundleShortVersionString"))
    private lazy var setup = SetupWindow(updates: updates)
    private var downloader: ModelDownload?
    private var rejectedFileDate: Date?   // the model file that last failed verification

    /// The model the person chose; Parakeet until a choice is stored.
    private var chosen: Engine { Settings.chosenEngine ?? .parakeet }

    private var model = ModelState.missing {
        didSet {
            guard model != oldValue else { return }
            showModelStatus()
            if case .verifying = model, case .verifying = oldValue { return }   // log the stage, not every percent
            devLog("model \(model)")
            if model == .invalid || model == .loadFailed { setup.show() }
        }
    }

    private var download = DownloadState.idle {
        didSet { showModelStatus() }
    }

    private var phase = Phase.idle {
        didSet { devLog("\(phase)") }
    }
    private var recordingNumber = 0   // counts recordings, so a late end-of-recording timer stops only its own
    private var handsFree = false     // recording after a double-tap; the next key down ends it
    private var parts = DictationParts()   // the running dictation's parts; replaced by each new dictation
    private var partNumber = 0             // parts cut off the running dictation so far

    private func block(secureInput: Bool = false) -> BlockReason? {
        blockReason(accessibility: Permissions.accessibility, microphone: Permissions.microphone,
                    model: effectiveModelState(running: running != nil, loading: model), secureInput: secureInput)
    }

    // MARK: - Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        SoundOutput.restore()   // a crash or forced quit during a dictation may have left the sound muted or lowered
        menu.delegate = self
        statusItem.menu = menu
        showUpdateDot()

        trigger.onDown = { [weak self] in self?.keyDown() }
        trigger.onPress = { [weak self] in self?.startRecording() }
        trigger.onRelease = { [weak self] in self?.finishRecordingAfterTail() }
        trigger.onTap = { [weak self] in self?.discardTap() }
        trigger.onDoubleTap = { [weak self] in self?.startHandsFree() }
        microphone.onPartReady = { [weak self] in self?.handlePart() }
        microphone.onDeviceChange = { [weak self] error in self?.microphoneStopped(error) }
        microphone.onLiveChange = { [weak self] in self?.microphoneReopened() }
        microphone.onLevel = { [weak self] level in self?.indicator.setLevel(level) }

        setup.onDownload = { [weak self] engine in self?.startDownload(engine) }
        setup.onCancelDownload = { [weak self] in self?.cancelDownload() }
        setup.onClose = { [weak self] in self?.updates.markDisclosed() }   // the user has seen the row about the check
        updates.onChange = { [weak self] in self?.showUpdateDot() }
        NSWorkspace.shared.notificationCenter.addObserver(   // Differentiate Without Color, Increase Contrast
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.showUpdateDot() } }
        indicator.onUpdateClick = { [weak self] in self?.openDownloadPage() }
        updates.startTimer()

        // A version before the choice of model had Whisper only: it keeps Whisper and is offered Parakeet once.
        let choice = upgradeChoice(chosen: Settings.chosenEngine, whisperOnDisk: Settings.fileDate(Settings.whisper) != nil,
                                   language: Settings.language, offered: Settings.parakeetOffered)
        Settings.chosenEngine = choice.engine
        if choice.offer { Settings.parakeetOffered = true }
        setup.select(choice.engine)

        loadModel()
        startTriggerWhenTrusted()

        // No permission prompt at launch: the setup window explains each one and asks when the user is ready.
        // It also opens once for a user who finished setup before the app had an update check: the app does
        // not check until the window with that row has been closed.
        if choice.offer {
            setup.showOffer()
        } else if !Permissions.microphone || !Permissions.accessibility
                    || Settings.models.allSatisfy({ Settings.fileDate($0) == nil })
                    || (updates.canCheck && !updates.state.disclosed) {
            setup.show()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        SoundOutput.restore()
    }

    /// The menu bar icon gets a dot while the app knows of a newer version: blue, or plain when the user turned
    /// colour down in the Accessibility settings.
    private func showUpdateDot() {
        guard let button = statusItem.button else { return }
        let workspace = NSWorkspace.shared
        let dot = menuBarDot(newer: updates.available != nil,
                             differentiateWithoutColor: workspace.accessibilityDisplayShouldDifferentiateWithoutColor,
                             increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast)
        button.image = menuBarIcon(dot: dot == .plain)
        if dot == .blue {
            blueDot.frame = menuBarDotFrame(in: button.bounds, flipped: button.isFlipped)
            if blueDot.superview == nil { button.addSubview(blueDot) }
        } else {
            blueDot.removeFromSuperview()
        }
    }

    // MARK: - Model

    /// Retitles the open menu's status line and updates the setup window.
    private func showModelStatus() {
        refreshStatusLine()
        setup.update(model: model, download: download, running: running?.engine, downloading: downloadingEngine)
    }

    /// The status line's text and coloured symbol. The line is not a command, so it is disabled; its text is set
    /// in the normal label colour so that it does not read as a greyed-out command.
    private func refreshStatusLine() {
        guard let statusLine else { return }
        let current = block()
        statusLine.attributedTitle = NSAttributedString(
            string: menuTitle(current, model: model, download: download),
            attributes: [.foregroundColor: NSColor.labelColor, .font: NSFont.menuFont(ofSize: 0)])
        let symbol = menuStatusSymbol(current, download: download)
        statusLine.image = NSImage(systemSymbolName: symbol.name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [symbol.color]))
    }

    /// `engine`'s model, from its pinned address, only when the user clicks Download. One download at a time. The
    /// model that runs keeps working until the new one is checked and loaded.
    private func startDownload(_ engine: Engine) {
        guard downloader == nil, running?.engine != engine else { return }
        Settings.chosenEngine = engine
        let target = Settings.model(engine)
        // The file is there (it finished despite Cancel, or it passed its check but did not load): load it again.
        if Settings.fileDate(target) != nil, model != .invalid { return loadModel() }

        let downloader = ModelDownload(model: target, directory: Settings.modelsDirectory)
        downloader.onProgress = { [weak self] received in
            self?.download = .downloading(received: received, total: target.size)
        }
        downloader.onFinish = { [weak self] result in
            guard let self else { return }
            (self.downloader, self.downloadingEngine) = (nil, nil)
            switch result {
            case .success:
                self.download = .idle
                self.loadModel()
            case .failure:
                self.keepRunningChoice()
                self.download = .failed   // the reason is in the development log
            }
        }
        (self.downloader, downloadingEngine) = (downloader, engine)
        download = .downloading(received: 0, total: target.size)
        downloader.start()
    }

    private func cancelDownload() {
        downloader?.cancel()
        (downloader, downloadingEngine, download) = (nil, nil, .idle)
        keepRunningChoice()
    }

    /// A switch that did not happen: the stored choice goes back to the model that runs.
    private func keepRunningChoice() {
        if let running { Settings.chosenEngine = running.engine }
    }

    /// A model installed (or replaced) after launch is picked up when the menu opens or the key is pressed.
    /// Not while a load or a download is running, and not again for the same file that failed verification
    /// (re-reading 574 MB on every key press would stall the Mac and keep raising the setup window).
    private func retryModelIfNeeded() {
        guard downloader == nil, running == nil, model == .missing || model == .invalid else { return }
        if model == .invalid, Settings.fileDate(Settings.model(chosen)) == rejectedFileDate { return }
        loadModel()
    }

    /// Loads the chosen model; with no model running yet, the other model's file if the chosen one is missing or
    /// does not open. Verifying and loading take a few seconds, so they run on `work`; progress comes back to the
    /// main thread. The running model answers until the new one is ready.
    private func loadModel() {
        let target = Settings.model(chosen)
        guard running?.engine != target.engine else { return }
        let candidates = running == nil ? [target, Settings.model(target.engine.other)] : [target]
        guard candidates.contains(where: { Settings.fileDate($0) != nil }) else { return model = .missing }

        let fileDate = Settings.fileDate(target)
        model = .verifying(0)
        work.async {
            let result = openFirstModel(candidates, isOnDisk: { Settings.fileDate($0) != nil }) { candidate in
                try openEngine(candidate) { stage in DispatchQueue.main.async { self.model = stage } }
            }
            DispatchQueue.main.async { self.finishLoading(result, fileDate: fileDate) }
        }
    }

    /// The model that opened runs from now on, and the other model's file goes. If none opened while one runs (a
    /// switch that failed), the running one stays and the new file goes; the setup window shows why.
    private func finishLoading(_ result: (model: Model?, engine: (any Transcriber)?, state: ModelState, failed: [Model]),
                               fileDate: Date?) {
        let outcome = loadOutcome(running: running, loaded: result.model, failed: result.failed)
        if let chosen = outcome.chosen { Settings.chosenEngine = chosen }
        for file in outcome.delete { try? FileManager.default.removeItem(at: Settings.file(file)) }   // exact names only
        if let loaded = result.model, let engine = result.engine {
            (transcriber, running) = (engine, loaded)
            model = .ready
        } else {
            if result.state == .invalid { rejectedFileDate = fileDate }
            model = result.state
        }
    }

    /// The trigger can only listen once Accessibility is granted, so retry every 2 s until it is.
    private func startTriggerWhenTrusted() {
        trigger.start()
        guard !Permissions.accessibility else { return }

        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard Permissions.accessibility else { return }
                self?.trigger.start()
                timer.invalidate()
            }
        }
    }

    // MARK: - Dictation

    /// In hands-free mode, any key down ends the recording at once (no tail) and the rest of that press is ignored,
    /// so a double-tap or a hold that ends hands-free does not start another recording.
    private func keyDown() {
        guard handsFree else { return openMicrophone() }
        trigger.endPress()
        finishRecording()
    }

    /// Second tap of a double-tap: the microphone has been listening since that tap went down.
    private func startHandsFree() {
        guard Settings.doubleTapHandsFree else { return discardTap() }
        if phase == .recording, !handsFree { return continueHandsFree() }
        startRecording(handsFree: true)
    }

    /// The first tap was held just long enough (150–300 ms) to start a recording, which is still in its 0.25 s tail.
    /// It goes on hands-free instead of ending; what it heard so far stays in it.
    private func continueHandsFree() {
        recordingNumber += 1   // the tail's timer no longer ends it
        handsFree = true
        devLog("hands-free (continued)")
        showRecording()
    }

    /// Key down: the microphone starts to open at once, so the first syllable is kept, but nothing shows until the
    /// hold is confirmed. If anything would block the dictation, it stays closed and `startRecording` says why.
    private func openMicrophone() {
        guard phase == .idle, block(secureInput: IsSecureEventInputEnabled()) == nil else { return }
        startMicrophone()
        phase = .armed
    }

    /// Opens the microphone on its own queue: a slow input device must not hold up the key handling. Until it hears,
    /// a confirmed hold shows the island as `starting`. A tap or a release before then closes it again.
    private func startMicrophone() {
        microphone.start { [weak self] error in self?.microphoneStarted(error) }
    }

    /// The microphone hears, or could not open. Not called after `microphone.stop()`.
    private func microphoneStarted(_ error: Error?) {
        if let error {
            devLog("microphone error \((error as NSError).domain) \((error as NSError).code)")
            if phase == .recording {   // the hold was confirmed while the microphone opened
                handsFree = false
                SoundOutput.restore()
                indicator.set(.blocked(microphoneReason(error)))
            }
            phase = .idle   // when armed, a confirmed hold tries again and reports the error
            return
        }
        if phase == .recording { showRecording() }
    }

    /// What the island says about a microphone that did not open.
    private func microphoneReason(_ error: Error) -> BlockReason {
        error as? MicrophoneError == .noMicrophone ? .noMicrophone : .microphoneError
    }

    /// The island of a running recording: `starting` until the microphone hears, with the word "Starting
    /// microphone" only if that takes longer than `Indicator.slowStartDelay`.
    private func showRecording() {
        guard !microphone.isLive else { return indicator.set(handsFree ? .handsFree : .listening) }
        indicator.set(.starting)
        let number = recordingNumber
        DispatchQueue.main.asyncAfter(deadline: .now() + Indicator.slowStartDelay) { [weak self] in
            // Only this recording, only while it waits: once the microphone hears, microphoneStarted shows it.
            guard let self, self.recordingNumber == number, self.phase == .recording, !self.microphone.isLive,
                  self.indicator.state == .starting else { return }
            self.indicator.set(.startingSlowly)
        }
    }

    /// Released before the hold threshold: a tap, not a dictation. What the microphone heard is wiped, never
    /// transcribed.
    private func discardTap() {
        guard phase == .armed else { return }
        Audio(microphone.stop()).wipe()
        phase = .idle
    }

    /// Key held past the hold threshold, or a double-tap.
    private func startRecording(handsFree: Bool = false) {
        if phase == .armed {   // the microphone has been opening, or listening, since the key went down
            beginRecording(handsFree: handsFree)
            return
        }
        guard phase == .idle else { return }   // still transcribing the last one
        retryModelIfNeeded()

        // Typing would be refused under secure input, so say so now rather than after the user has spoken.
        if let reason = block(secureInput: IsSecureEventInputEnabled()) {
            devLog("blocked \(reason)")
            indicator.set(.blocked(reason))
            return
        }

        startMicrophone()
        beginRecording(handsFree: handsFree)
    }

    private func beginRecording(handsFree: Bool) {
        recordingNumber += 1
        (parts, partNumber) = (DictationParts(), 0)
        phase = .recording
        self.handsFree = handsFree
        if handsFree { devLog("hands-free") }
        showRecording()
        SoundOutput.quiet(Settings.dictationSound)
    }

    /// Key released: records 0.25 s more, because people let go of the key while still saying the last word.
    private func finishRecordingAfterTail() {
        guard phase == .recording else { return }
        let number = recordingNumber
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.recordingNumber == number else { return }
            self.finishRecording()
        }
    }

    /// The input device changed. The microphone now opens the input again, or it opened the input and hears again.
    /// A Bluetooth headset causes this at the start of each dictation, when it changes to its call profile. The
    /// recording continues. Until the microphone hears, the island shows `starting`, as it does at the start of a
    /// recording.
    private func microphoneReopened() {
        if phase == .recording { showRecording() }
    }

    /// The input device changed, and the microphone could not open the input again. The microphone stopped. Before
    /// the app confirms the hold, the recording does not contain anything that the app must keep, so the app goes
    /// back to idle. The confirmed hold then opens the microphone again. (If the phase stayed armed, the hold would
    /// show "listening" while the stopped microphone does not hear.) A running dictation ends: the app types what the
    /// microphone heard, and then the island shows the reason.
    private func microphoneStopped(_ error: Error) {
        guard phase == .armed else { return finishRecording(endingWith: microphoneReason(error)) }
        Audio(microphone.stop()).wipe()
        phase = .idle
    }

    /// The microphone cut a part off the running dictation (about every 5 minutes, at a quiet moment). The part is
    /// typed while the recording goes on, and nothing on the island changes.
    private func handlePart() {
        // Straight into Audio: no second reference to the samples, so wipe() zeroes them in place, not a copy.
        guard phase == .recording, let audio = microphone.takePart().map(Audio.init) else { return }
        partNumber += 1
        devLog("part \(partNumber)")
        switch action(afterPart: partNumber, hasSpeech: shouldTranscribe(audio.samples)) {
        case .typeAndContinue:
            transcribeAndType(audio, hasSpeech: true, last: false)
        case .typeAndEnd(let reason):
            transcribeAndType(audio, hasSpeech: true, last: false)
            finishRecording(endingWith: reason)
        case .end(let reason):
            audio.wipe()
            endDictation(showing: reason)
        }
    }

    /// Ends the dictation without typing what the microphone still holds. `reason` shows once the parts before
    /// it are typed.
    private func endDictation(showing reason: BlockReason) {
        handsFree = false
        Audio(microphone.stop()).wipe()
        SoundOutput.restore()
        phase = .transcribing
        indicator.set(.transcribing)
        transcribeAndType(Audio([]), hasSpeech: false, last: true, endLabel: reason)
    }

    /// Key released, hands-free ended, the input device changed, or the time limit. `endLabel` shows after the
    /// text is typed, or at once if there is no text.
    private func finishRecording(endingWith endLabel: BlockReason? = nil) {
        guard phase == .recording else { return }
        handsFree = false

        let audio = Audio(microphone.stop())   // stop() is also needed after the microphone stopped itself
        SoundOutput.restore()                  // sound back now, not after the transcription
        // levels and length only, for tuning the gate
        devLog(String(format: "sound %.2f s recorded, loudest sample %.0f dBFS, ",
                      Double(audio.samples.count) / 16_000, 20 * log10(max(peak(of: audio.samples), 1e-9)))
               + "\(speechCheck(audio.samples))")
        let hasSpeech = shouldTranscribe(audio.samples)
        guard hasSpeech || partNumber > 0 else {   // a short dictation without speech: nothing waits on `work`
            audio.wipe()
            indicator.set(endLabel.map { .blocked($0) } ?? .hidden)
            phase = .idle
            return
        }
        if !hasSpeech { audio.wipe() }   // the end of a long dictation: still wait for its parts to be typed

        phase = .transcribing
        indicator.set(.transcribing)
        transcribeAndType(audio, hasSpeech: hasSpeech, last: true, endLabel: endLabel)
    }

    /// Transcribes `audio` and types the text on `work`, after every part sent before it. Only after the `last` one
    /// is Return pressed (if that is set), the island updated and the app idle again. A part that cannot be typed
    /// ends the dictation, and no later part of it is typed.
    private func transcribeAndType(_ audio: Audio, hasSpeech: Bool, last: Bool, endLabel: BlockReason? = nil) {
        let parts = self.parts
        let transcriber = self.transcriber
        let language = Settings.language
        let pressReturn = last && Settings.pressReturn
        work.async {
            guard !parts.failed else {   // the failure already ended the dictation and set the island
                audio.wipe()
                return
            }
            var result: TypeResult? = .nothingToType
            if hasSpeech {
                let text = transcriber?.transcribe(audio.samples, language: language)   // nil: the engine failed
                audio.wipe()
                result = text.map { Typist.type($0, pressReturn: pressReturn) }   // nil when the engine failed
            }
            let state = indicatorState(after: result)
            if state != .hidden { parts.failed = true }
            guard last || state != .hidden else { return }   // a typed part: the recording goes on

            DispatchQueue.main.async {
                devLog(result.map { "\($0)" } ?? "transcription failed")
                guard self.parts === parts else { return }   // a later dictation has started
                if state != .hidden, self.phase == .recording {   // a part failed while the recording went on
                    self.handsFree = false
                    Audio(self.microphone.stop()).wipe()
                    SoundOutput.restore()
                }
                var next = state != .hidden ? state : endLabel.map { .blocked($0) } ?? .hidden
                if next == .hidden, let version = updateReminder(
                    available: self.updates.available, lastShown: Settings.lastUpdateReminder, now: Date(),
                    calendar: .current, result: result, endLabel: endLabel
                ) {
                    Settings.lastUpdateReminder = Date()
                    next = .update(version)   // once a day the island names the newer version before it folds
                }
                self.indicator.set(next)
                self.phase = .idle
            }
        }
    }

    // MARK: - Menu (rebuilt each time it opens, so permission changes show up)

    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()
        retryModelIfNeeded()

        // Every item has a symbol, so all titles start at the same edge. (macOS 26 gives Quit a symbol of its own
        // and pushes every item without one to the right.)
        let needsSetup = menuNeedsSetup(block())
        if let version = updates.available {   // stays until this copy is that version or a later one
            menu.addItem(item(updateMenuTitle(version), #selector(openDownloadPage), symbol: "arrow.down.circle"))
            menu.addItem(.separator())
        }
        statusLine = menu.addItem(withTitle: "", action: nil, keyEquivalent: "")
        statusLine?.isEnabled = false
        refreshStatusLine()
        if needsSetup { menu.addItem(item("Finish Setup…", #selector(showSetup), symbol: "checklist")) }
        menu.addItem(.separator())

        menu.addItem(submenu("Trigger Key", symbol: Settings.triggerKey.symbol,
                             TriggerKey.allCases.map { ($0.title, $0.rawValue, $0.symbol) },
                             current: Settings.triggerKey.rawValue, #selector(chooseTriggerKey(_:))))
        let engine = running?.engine ?? chosen
        if engine == .parakeet {   // no submenu and no action, so the menu greys it out
            menu.addItem(item(spokenLanguageTitle(engine: engine), nil, symbol: "character.bubble"))
        } else {
            menu.addItem(submenu(spokenLanguageTitle(engine: engine), symbol: "character.bubble",
                                 Settings.languages.map { ($0.title, $0.code, nil) },
                                 current: Settings.language, #selector(chooseLanguage(_:))))
        }
        let models = submenu("Speech Model", symbol: "cpu", Settings.models.map { model in
            (modelChoiceTitle(model) + (downloadingEngine == model.engine ? " – Downloading…" : ""),
             model.engine.rawValue, nil)
        }, current: running?.engine.rawValue ?? "", #selector(chooseSpeechModel(_:)))
        models.subtitle = running?.name ?? ""
        menu.addItem(models)
        let options = NSMenu()
        options.addItem(item("Double-Tap for Hands-Free", #selector(toggleDoubleTap), symbol: "hand.tap",
                             on: Settings.doubleTapHandsFree))
        options.addItem(item("Press Return After Typing", #selector(togglePressReturn), symbol: "return",
                             on: Settings.pressReturn))
        if updates.canCheck {
            // "Daily": the plain title is the name of a command on a Mac, and this item is a switch.
            options.addItem(item("Check for Updates Daily", #selector(toggleUpdateCheck),
                                 symbol: "arrow.triangle.2.circlepath", on: updates.state.enabled))
        }
        options.addItem(submenu("While Dictating", symbol: Settings.dictationSound.symbol,
                                DictationSound.allCases.map { ($0.title, $0.rawValue, $0.symbol) },
                                current: Settings.dictationSound.rawValue, #selector(chooseDictationSound(_:))))
        let more = item("Additional Options", nil, symbol: "slider.horizontal.3")
        more.submenu = options
        menu.addItem(more)
        menu.addItem(.separator())

        #if RT_DEV_LOG
        let dev = menu.addItem(withTitle: "Development build: logging on", action: nil, keyEquivalent: "")
        dev.image = NSImage(systemSymbolName: "ladybug", accessibilityDescription: nil)
        dev.isEnabled = false
        menu.addItem(.separator())
        #endif
        if !needsSetup { menu.addItem(item("Setup…", #selector(showSetup), symbol: "checklist")) }
        // The app's name is on this one item only: the menu bar icon does not say which app the menu belongs to.
        menu.addItem(item("About RadioType", #selector(showAbout), symbol: "info.circle"))
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)),
                                keyEquivalent: "q")
        quit.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
    }

    /// `on`: the item shows a checkmark.
    private func item(_ title: String, _ action: Selector?, value: String? = nil, symbol: String? = nil,
                      on: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = value
        item.state = on ? .on : .off
        item.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        return item
    }

    /// A menu row that opens `choices`, showing the current choice under its title. The current choice gets a
    /// checkmark; each item carries its value.
    private func submenu(_ title: String, symbol: String, _ choices: [(title: String, value: String, symbol: String?)],
                         current: String, _ action: Selector) -> NSMenuItem {
        let choicesMenu = NSMenu()
        for choice in choices {
            choicesMenu.addItem(item(choice.title, action, value: choice.value, symbol: choice.symbol,
                                     on: choice.value == current))
        }

        let item = item(title, nil, symbol: symbol)
        item.submenu = choicesMenu
        let currentTitle = choices.first { $0.value == current }?.title ?? ""
        item.subtitle = currentTitle
        return item
    }

    func menuDidClose(_ menu: NSMenu) {
        statusLine = nil
    }

    @objc private func showSetup() { setup.show() }
    @objc private func showAbout() { About.show(updates: updates, model: running ?? Settings.model(chosen)) }

    /// The model that runs needs nothing. The other one opens the setup window with it selected: the download
    /// starts only on a click on Download there.
    @objc private func chooseSpeechModel(_ sender: NSMenuItem) {
        guard let engine = (sender.representedObject as? String).flatMap(Engine.init(rawValue:)),
              engine != running?.engine else { return }
        setup.select(engine)
        setup.show()
    }

    @objc private func chooseTriggerKey(_ sender: NSMenuItem) {
        if let key = (sender.representedObject as? String).flatMap(TriggerKey.init(rawValue:)) {
            Settings.triggerKey = key
        }
    }

    @objc private func toggleDoubleTap() { Settings.doubleTapHandsFree.toggle() }
    @objc private func togglePressReturn() { Settings.pressReturn.toggle() }
    @objc private func toggleUpdateCheck() { updates.setEnabled(!updates.state.enabled) }

    /// The browser opens the project's README, which starts with the download button: the fixed address, never one
    /// from GitHub's answer.
    @objc private func openDownloadPage() {
        if let page = updates.downloadPage { NSWorkspace.shared.open(page) }
    }

    @objc private func chooseDictationSound(_ sender: NSMenuItem) {
        if let choice = (sender.representedObject as? String).flatMap(DictationSound.init(rawValue:)) {
            Settings.dictationSound = choice
        }
    }

    @objc private func chooseLanguage(_ sender: NSMenuItem) {
        if let code = sender.representedObject as? String { Settings.language = code }
    }
}
