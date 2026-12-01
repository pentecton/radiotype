import Carbon.HIToolbox
import Foundation

/// Control characters and every kind of newline become a space; runs of spaces collapse; the ends are trimmed.
/// A dictated newline must never press Return in a terminal or submit a form. The zero-width non-joiner and
/// joiner (U+200C, U+200D) are format characters too, but they are part of words and emoji, so they stay.
/// Private-use characters are blanked as well: AppKit uses U+F700 to U+F8FF for arrow, delete and function keys.
func sanitize(_ text: String) -> String {
    let joiners = CharacterSet(charactersIn: "\u{200C}\u{200D}")
    let blank = CharacterSet.controlCharacters.union(.newlines).subtracting(joiners)

    var out = String.UnicodeScalarView()
    var lastWasSpace = true   // true at the start, so leading spaces are dropped

    for scalar in text.unicodeScalars {
        let isSpace = scalar == " " || blank.contains(scalar) || scalar.properties.generalCategory == .privateUse
        if isSpace {
            if !lastWasSpace { out.append(" ") }
        } else {
            out.append(scalar)
        }
        lastWasSpace = isSpace
    }

    if out.last == " " { out.removeLast() }
    return String(out)
}

/// The exact text a dictation types: sanitized, plus a trailing space so back-to-back dictations do not run
/// together, except when Return follows (a chat message should not end in a space). "" when nothing is left.
func textToType(_ text: String, pressReturn: Bool) -> String {
    let clean = sanitize(text)
    return clean.isEmpty || pressReturn ? clean : clean + " "
}

/// Splits `text` into UTF-16 runs of at most `limit` units, never separating a surrogate pair.
/// (`keyboardSetUnicodeString` is only reliable for short strings.)
func chunks(of text: String, limit: Int = 20) -> [[UInt16]] {
    var result: [[UInt16]] = []
    var current: [UInt16] = []

    for scalar in text.unicodeScalars {
        let units = Array(String(scalar).utf16)
        if !current.isEmpty, current.count + units.count > limit {   // never an empty chunk: it would press A
            result.append(current)
            current = []
        }
        current += units
    }

    if !current.isEmpty { result.append(current) }
    return result
}

/// `.failed`: no event source or event could be made.
/// After `.blockedSecureInput` or `.failed` mid-way, the chunks before the stop have already been typed.
enum TypeResult: Equatable { case typed, nothingToType, blockedSecureInput, failed }

enum Typist {
    /// Types `text` into the focused app as synthetic key events, then presses Return if `pressReturn` (the user's
    /// setting; never because of the text) and all of the text was typed. The clipboard is never touched.
    ///
    /// Blocks the calling thread (modifier wait plus a pause between chunks): call it off the main thread.
    static func type(_ text: String, pressReturn: Bool = false) -> TypeResult {
        precondition(!Thread.isMainThread, "Typist.type blocks; call it off the main thread")

        let text = textToType(text, pressReturn: pressReturn)
        guard !text.isEmpty else { return .nothingToType }

        waitForModifiersClear()

        // Checked after the wait, right before typing, and again before every chunk: secure input can turn on
        // at any moment (a password prompt appears), and nothing more may be typed once it has.
        guard !secureInputActive() else { return .blockedSecureInput }
        guard let source = CGEventSource(stateID: .privateState) else { return .failed }

        for chunk in chunks(of: text) {
            guard !IsSecureEventInputEnabled() else { return .blockedSecureInput }
            guard press(0, text: chunk, source: source) else { return .failed }
            Thread.sleep(forTimeInterval: 0.005)
        }
        guard pressReturn else { return .typed }

        // A short pause first, so the app has taken in the text before Return sends it.
        Thread.sleep(forTimeInterval: 0.05)
        guard !IsSecureEventInputEnabled() else { return .blockedSecureInput }
        return press(CGKeyCode(kVK_Return), source: source) ? .typed : .failed
    }

    /// Posts one key down and up: `virtualKey`, carrying `text` when it is not empty. False if no event could be made.
    private static func press(_ virtualKey: CGKeyCode, text: [UInt16] = [], source: CGEventSource) -> Bool {
        guard let down = keyEvent(virtualKey, text, keyDown: true, source: source),
              let up = keyEvent(virtualKey, text, keyDown: false, source: source)
        else { return false }

        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    private static func keyEvent(_ virtualKey: CGKeyCode, _ text: [UInt16], keyDown: Bool,
                                 source: CGEventSource) -> CGEvent? {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: keyDown)
        else { return nil }

        event.flags = []   // no modifiers, whatever the user is holding
        if !text.isEmpty { event.keyboardSetUnicodeString(stringLength: text.count, unicodeString: text) }
        return event
    }

    /// True under secure event input (password prompts, some terminals) or when the focused element is a
    /// secure text field. If the focused element cannot be read (e.g. many Electron apps), typing is allowed.
    private static func secureInputActive() -> Bool {
        if IsSecureEventInputEnabled() { return true }

        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused, CFGetTypeID(element) == AXUIElementGetTypeID()
        else { return false }

        var subrole: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element as! AXUIElement, kAXSubroleAttribute as CFString, &subrole)
        guard status == .success else { return false }

        return (subrole as? String) == kAXSecureTextFieldSubrole
    }

    /// Waits up to 0.5 s for the user to let go of modifiers, so held keys cannot turn text into shortcuts.
    private static func waitForModifiersClear() {
        let held: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn]
        let deadline = Date().addingTimeInterval(0.5)

        while !CGEventSource.flagsState(.combinedSessionState).isDisjoint(with: held), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.015)
        }
    }
}
