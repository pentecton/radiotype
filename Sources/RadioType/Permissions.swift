import AppKit
import AVFoundation

/// `verifying` carries the fraction of the file read and hashed so far (0...1).
/// `invalid`: the file failed the size or SHA-256 check, or could not be read; a new download replaces it.
/// `loadFailed`: the file passed the check, but whisper.cpp could not load it (not enough memory, no Metal device);
/// a new download would not help, so Try Again loads the same file again.
enum ModelState: Equatable { case missing, verifying(Double), loading, ready, invalid, loadFailed }

/// The state of the model after opening it failed with `error`.
func modelState(after error: Error) -> ModelState {
    switch error {
    case WhisperError.missing: return .missing
    case WhisperError.loadFailed: return .loadFailed
    default: return .invalid   // a size or hash mismatch, or an unreadable file
    }
}

/// The in-app model download. `received` and `total` (the model's size) are in bytes.
enum DownloadState: Equatable { case idle, downloading(received: Int64, total: Int), failed }

/// While a model runs, a switch to the other one (its download, check and load) does not stop dictation: the
/// running model answers. Only without one does the state of the model being loaded decide.
func effectiveModelState(running: Bool, loading: ModelState) -> ModelState {
    running ? .ready : loading
}

/// An item of the Speech Model menu: "Parakeet (faster, 25 European languages, 668 MB)".
func modelChoiceTitle(_ model: Model) -> String {
    "\(model.name) (\(model.summary), \(model.size / 1_000_000) MB)"
}

/// The Spoken Language menu row. Parakeet detects the language itself, so the row says so and has no choices.
func spokenLanguageTitle(engine: Engine) -> String {
    engine == .parakeet ? "Spoken Language: Detected by the model" : "Spoken Language"
}

/// One line describing the model, shared by the menu and the setup window.
func modelStatusText(_ model: ModelState, _ download: DownloadState) -> String {
    if case .downloading(let received, let total) = download {
        return "Downloading model… \(received / 1_000_000) of \(total / 1_000_000) MB"
    }

    switch model {
    case .verifying(let done): return "Verifying model… \(Int((done * 100).rounded())) %"
    case .loading: return "Loading model…"
    case .ready: return "Model ready"
    case .invalid: return download == .failed ? "Model download failed" : "Model file failed verification"
    case .loadFailed: return "Model could not be loaded"
    case .missing: return download == .failed ? "Model download failed" : "Model not installed"
    }
}

/// The name System Settings gives the permission that lets the app see the trigger key and type the text. macOS 27.0
/// renamed Accessibility, and macOS 27.3 renamed it again (the second name is as the 27.3 beta shows it). The link in
/// `Settings.accessibilitySettings` opens the pane under every name.
func controlPermissionName(_ version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion)
    -> String {
    switch (version.majorVersion, version.minorVersion) {
    case (..<27, _): return "Accessibility"
    case (27, ..<3): return "Device Control and Data Access"
    default: return "System & App Protection Override"
    }
}

/// The status line at the top of the menu: ready, the missing permission, or the state of the model.
/// It says what is so ("Microphone is off"); the menu item under it is what the user can do about it.
/// `control`: the name of the permission that the trigger key and typing need, on this Mac.
func menuTitle(_ block: BlockReason?, model: ModelState, download: DownloadState,
               control: String = controlPermissionName()) -> String {
    switch block {
    case nil: return "Ready. Hold \(Settings.triggerKey.title) to dictate"
    case .needsAccessibility: return "\(control) is off"
    case .needsMicrophone: return "Microphone is off"
    default: return modelStatusText(model, download)
    }
}

/// The SF Symbol in front of the status line, and its colour: a green tick when ready, a grey arrow or hourglass
/// while the model downloads or loads, and an orange warning when something needs the user.
func menuStatusSymbol(_ block: BlockReason?, download: DownloadState) -> (name: String, color: NSColor) {
    if case .downloading = download { return ("arrow.down.circle", .secondaryLabelColor) }
    switch block {
    case nil: return ("checkmark.circle.fill", .systemGreen)
    case .loadingModel: return ("hourglass", .secondaryLabelColor)
    default: return ("exclamationmark.triangle.fill", .systemOrange)
    }
}

/// Whether the menu offers "Finish Setup…" under its status line: something is missing that the setup window
/// can fix. Not while the model only loads, which needs no one.
func menuNeedsSetup(_ block: BlockReason?) -> Bool {
    block != nil && block != .loadingModel
}

/// `armed`: the trigger key is down and the microphone opens or is open, but the hold (150 ms; 300 ms right after a
/// tap) is not confirmed yet, so nothing shows; a tap ends it and wipes what was heard.
enum Phase { case idle, armed, recording, transcribing }

/// The menu bar icon: a five-bar voice waveform, 18 × 18 pt, 2 pt bars 6/10/14/10/6 pt tall. A template image, so
/// macOS tints it like the other menu bar icons. The notch island shows what is happening. `dot` adds a 5 pt
/// dot at the top right, in the same tint: the app knows of a newer version.
func menuBarIcon(dot: Bool = false) -> NSImage {
    let image = NSImage(size: CGSize(width: 18, height: 18), flipped: false) { _ in
        NSColor.black.setFill()
        for (x, height) in zip([2.0, 5, 8, 11, 14], [6.0, 10, 14, 10, 6]) {
            NSBezierPath(roundedRect: CGRect(x: x, y: 9 - height / 2, width: 2, height: height),
                         xRadius: 1, yRadius: 1).fill()
        }
        if dot { NSBezierPath(ovalIn: CGRect(x: 13, y: 13, width: 5, height: 5)).fill() }
        return true
    }
    image.isTemplate = true
    image.accessibilityDescription = "RadioType"
    return image
}

/// The dot on the menu bar icon for a newer version.
enum MenuBarDot: Equatable { case none, plain, blue }

/// Blue is Apple's colour for "new" (the unread dot of Mail and Messages) and is none of the privacy dots that
/// macOS puts in the menu bar (orange microphone, green camera, purple screen). A user who turned on Differentiate
/// Without Color or Increase Contrast gets the plain dot of the template icon, white or black like the bars.
func menuBarDot(newer: Bool, differentiateWithoutColor: Bool, increaseContrast: Bool) -> MenuBarDot {
    guard newer else { return .none }
    return differentiateWithoutColor || increaseContrast ? .plain : .blue
}

/// Where the blue dot goes in the status item's button: on the template dot's spot (5 pt at x 13, y 13 of the
/// 18 pt icon, y up), with the icon centred in the button.
func menuBarDotFrame(in button: CGRect, flipped: Bool) -> CGRect {
    let icon = CGRect(x: button.midX - 9, y: button.midY - 9, width: 18, height: 18)
    let y = flipped ? button.maxY - (icon.minY + 18) : icon.minY + 13
    return CGRect(x: icon.minX + 13, y: y, width: 5, height: 5)
}

/// The blue dot, drawn over the template icon so that the bars keep their system tint. It takes no clicks.
final class MenuBarDotView: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {   // runs in the menu bar's appearance: the blue of a dark or a light menu bar
        layer?.backgroundColor = NSColor.systemBlue.cgColor
        layer?.cornerRadius = bounds.width / 2
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Why a key press could not start or finish a dictation, or why a dictation ended by itself. The island shows
/// `label` for 1.5 s. A label must fit the island's wing, so it never holds the permission's name, which is long on
/// macOS 27: the menu's status line names it.
enum BlockReason: Equatable {
    case loadingModel, noModel, modelFailedCheck, modelLoadFailed, needsMicrophone, needsAccessibility
    case secureInput, noMicrophone, microphoneError, transcriptionFailed, typingFailed, noSpeech, timeLimit

    var label: String {
        switch self {
        case .loadingModel: return "Loading model"
        case .noModel: return "Model missing"
        case .modelFailedCheck: return "Model failed check"
        case .modelLoadFailed: return "Couldn’t load model"
        case .needsMicrophone: return "Allow Microphone"
        case .needsAccessibility: return "Allow in Settings"
        case .secureInput: return "Can’t type here"
        case .noMicrophone: return "No microphone"
        case .microphoneError: return "Microphone error"
        case .transcriptionFailed: return "Couldn’t transcribe"
        case .typingFailed: return "Couldn’t type"
        case .noSpeech: return "No speech"
        case .timeLimit: return "Time limit reached"
        }
    }
}

/// What follows a part that the microphone cut off a long dictation (about every 5 minutes, at a quiet moment).
enum PartAction: Equatable { case typeAndContinue, typeAndEnd(BlockReason), end(BlockReason) }

/// `number` counts the parts of one dictation from 1. A part without speech ends the dictation untyped: most likely
/// a microphone that someone forgot in hands-free mode. The 12th part, about 60 minutes in, is the last one.
func action(afterPart number: Int, hasSpeech: Bool) -> PartAction {
    guard hasSpeech else { return .end(.noSpeech) }
    return number >= 12 ? .typeAndEnd(.timeLimit) : .typeAndContinue
}

/// What stops a dictation right now, if anything. The first unmet need wins: Accessibility, then Microphone,
/// then the model, then a password field.
func blockReason(accessibility: Bool, microphone: Bool, model: ModelState, secureInput: Bool) -> BlockReason? {
    guard accessibility else { return .needsAccessibility }
    guard microphone else { return .needsMicrophone }
    switch model {
    case .missing: return .noModel
    case .invalid: return .modelFailedCheck
    case .loadFailed: return .modelLoadFailed
    case .verifying, .loading: return .loadingModel
    case .ready: return secureInput ? .secureInput : nil
    }
}

/// What the island shows when a dictation ends. `result` is nil when whisper.cpp failed, so nothing was typed.
func indicatorState(after result: TypeResult?) -> Indicator.State {
    switch result {
    case nil: return .blocked(.transcriptionFailed)
    case .typed?, .nothingToType?: return .hidden
    case .blockedSecureInput?: return .blocked(.secureInput)
    case .failed?: return .blocked(.typingFailed)
    }
}

enum Permissions {
    /// Needed to see the trigger key and to type the text. System Settings names it `controlPermissionName()`.
    static var accessibility: Bool { AXIsProcessTrusted() }

    static var microphone: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }

    /// Shows the system prompt that puts the app into the permission's list. Its "Open System Settings" opens the
    /// pane and closes the prompt.
    static func promptAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }
}

/// What the setup window's button for the control permission does. The first press only asks macOS: its prompt puts
/// the app into the list, and its own button opens the pane and closes the prompt. Opening the pane at the same time
/// would leave the prompt open behind it until the user answers it. Later presses open the pane, because macOS
/// does not always show the prompt again (after "Deny"; reportedly not at all in macOS 27.3).
enum ControlStep: Equatable {
    case ask, openSettings

    init(asked: Bool) { self = asked ? .openSettings : .ask }

    var button: String { self == .ask ? "Allow…" : "Open Settings…" }
}
