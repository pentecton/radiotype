import Foundation

enum TriggerKey: String, CaseIterable {
    case rightOption, rightCommand, rightControl, rightShift, fn

    /// - mask: the key's bit inside `NSEvent.modifierFlags.rawValue`: the device-dependent right-side bit for the
    ///   right modifiers, and the function bit (the same in `CGEventFlags`) for fn.
    /// - keyCode: virtual key code (`CGKeyCode`) of the physical key: kVK_RightOption, kVK_RightCommand,
    ///   kVK_RightControl, kVK_RightShift, kVK_Function.
    /// - symbol: the SF Symbol on the key cap in the setup window.
    private var spec: (mask: UInt, keyCode: UInt16, title: String, symbol: String) {
        switch self {
        case .rightOption: return (0x40, 0x3D, "Right Option", "option")
        case .rightCommand: return (0x10, 0x36, "Right Command", "command")
        case .rightControl: return (0x2000, 0x3E, "Right Control", "control")
        case .rightShift: return (0x04, 0x3C, "Right Shift", "shift")
        case .fn: return (0x800000, 0x3F, "fn (Globe)", "globe")
        }
    }

    var deviceMask: UInt { spec.mask }
    var keyCode: UInt16 { spec.keyCode }
    var title: String { spec.title }
    var symbol: String { spec.symbol }
}

/// What happens to the Mac's sound output while the user dictates, so music from the speakers is not transcribed.
/// SoundOutput.swift makes the change and undoes it.
enum DictationSound: String, CaseIterable {
    case unchanged, lower, mute

    var title: String {
        switch self {
        case .unchanged: return "Do Nothing"
        case .lower: return "Lower Volume"
        case .mute: return "Mute"
        }
    }

    var symbol: String {
        switch self {
        case .unchanged: return "speaker.wave.3"
        case .lower: return "speaker.wave.1"
        case .mute: return "speaker.slash"
        }
    }
}

/// A whisper model file: the exact size and SHA-256 it must have to be loaded, and where it comes from.
struct Model {
    let file: String
    let size: Int
    let sha256: String
    /// The file at a pinned commit of the whisper.cpp model repository on Hugging Face. The download fetches it.
    let download: URL
    /// The page of the same file at the same commit. It shows the file's SHA-256. The browser opens it, not the app.
    let page: URL
}

// Every link in the app is in this file, written out in full. SourcePolicyTests allows no web address,
// no URL made from a string and no Model in any other file, and here only the web addresses below.
enum Settings {
    /// The one model the app downloads and loads: large v3 turbo, multilingual.
    static let model = Model(
        file: "ggml-large-v3-turbo-q5_0.bin", size: 574_041_195,
        sha256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2",
        download: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3-turbo-q5_0.bin")!,
        page: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/blob/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3-turbo-q5_0.bin")!)

    /// The author's website. The About window links to it.
    static let authorPage = URL(string: "https://pentecton.com")!

    /// The panes of System Settings where the user grants a permission. The setup window opens them.
    static let accessibilitySettings =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    static let microphoneSettings =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!

    static var modelsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/RadioType/models", isDirectory: true)
    }

    static var modelFile: URL { modelsDirectory.appendingPathComponent(model.file) }

    /// When the model file last changed, so a file that already failed verification is not re-read. nil: no file.
    static var modelFileDate: Date? {
        (try? FileManager.default.attributesOfItem(atPath: modelFile.path))?[.modificationDate] as? Date
    }

    static var triggerKey: TriggerKey {
        get {
            UserDefaults.standard.string(forKey: "triggerKey").flatMap(TriggerKey.init(rawValue:)) ?? .rightOption
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "triggerKey") }
    }

    /// A double-tap of the trigger key starts hands-free mode. On unless the user turned it off.
    static var doubleTapHandsFree: Bool {
        get { UserDefaults.standard.object(forKey: "doubleTapHandsFree") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "doubleTapHandsFree") }
    }

    /// Return is pressed after each dictation is typed, so a chat message sends itself. Off unless turned on.
    static var pressReturn: Bool {
        get { UserDefaults.standard.bool(forKey: "pressReturn") }
        set { UserDefaults.standard.set(newValue, forKey: "pressReturn") }
    }

    /// Off ("Do Nothing") unless the user chose to lower or mute the sound while dictating.
    static var dictationSound: DictationSound {
        get {
            UserDefaults.standard.string(forKey: "dictationSound").flatMap(DictationSound.init(rawValue:)) ?? .unchanged
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "dictationSound") }
    }

    /// A sound change that is in force and not yet undone. It is stored, not only held in memory, so that a crash or a
    /// forced quit during a dictation does not leave the Mac muted: the next launch undoes it. nil: no change.
    static var pendingSoundChange: SoundChange? {
        get { UserDefaults.standard.dictionary(forKey: "pendingSoundChange").flatMap(SoundChange.init(stored:)) }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue.stored, forKey: "pendingSoundChange")
            } else {
                UserDefaults.standard.removeObject(forKey: "pendingSoundChange")
            }
        }
    }

    // MARK: - The update check (UpdateCheck.swift)

    /// Once a day the app asks GitHub for the number of the latest version. On unless the user turned it off.
    /// A stored value that does not say "on" is off: `defaults write … false` without `-bool` stores a string.
    static var checkForUpdates: Bool {
        get { UserDefaults.standard.object(forKey: "checkForUpdates") == nil || UserDefaults.standard.bool(forKey: "checkForUpdates") }
        set { UserDefaults.standard.set(newValue, forKey: "checkForUpdates") }
    }

    /// The setup window, with the row that names the daily check, has been closed once. Before that the app
    /// does not check by itself.
    static var updateCheckDisclosed: Bool {
        get { UserDefaults.standard.bool(forKey: "updateCheckDisclosed") }
        set { UserDefaults.standard.set(newValue, forKey: "updateCheckDisclosed") }
    }

    /// When the app last asked, and when it last got an answer. nil: never.
    static var lastUpdateAttempt: Date? {
        get { UserDefaults.standard.object(forKey: "lastUpdateAttempt") as? Date }
        set { store(newValue, "lastUpdateAttempt") }
    }
    static var lastUpdateAnswer: Date? {
        get { UserDefaults.standard.object(forKey: "lastUpdateAnswer") as? Date }
        set { store(newValue, "lastUpdateAnswer") }
    }

    /// The version that the last answer named. Stored as text and parsed again on every read, so a value that
    /// somebody wrote into the preferences by hand is either a version or nothing.
    static var latestVersion: Version? {
        get { (UserDefaults.standard.object(forKey: "latestVersion") as? String).flatMap(Version.init) }
        set { store(newValue?.description, "latestVersion") }
    }

    /// Sets the value, or removes the key for nil.
    private static func store(_ value: Any?, _ key: String) {
        if let value {
            UserDefaults.standard.set(value, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    /// Homebrew keeps a folder for each cask that it installed. With it, the About window names the command
    /// that updates the app. A Homebrew in another place is not seen; the general text is still correct then.
    static var installedByHomebrew: Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: "/opt/homebrew/Caskroom/radiotype", isDirectory: &isFolder)
            && isFolder.boolValue
    }

    static let languages: [(code: String, title: String)] = [
        ("auto", "Auto-detect"), ("en", "English"), ("de", "German"), ("es", "Spanish"),
        ("fr", "French"), ("it", "Italian"), ("pt", "Portuguese"), ("nl", "Dutch"),
        ("pl", "Polish"), ("uk", "Ukrainian"), ("ru", "Russian"), ("ja", "Japanese"),
        ("ko", "Korean"), ("zh", "Chinese"),
    ]

    /// Anything not in `languages` reads back as "auto".
    static var language: String {
        get {
            let stored = UserDefaults.standard.string(forKey: "language")
            return languages.contains { $0.code == stored } ? stored! : "auto"
        }
        set { UserDefaults.standard.set(newValue, forKey: "language") }
    }
}
