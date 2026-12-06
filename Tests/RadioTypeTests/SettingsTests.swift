import AppKit
import Carbon.HIToolbox
import CWhisper
import XCTest
@testable import RadioType

final class SettingsTests: XCTestCase {
    /// The NX_DEVICE* bits have no Swift constant. Right Shift is 0x04, not Left Shift's 0x02.
    /// fn has the same bit in NSEvent and CGEvent flags.
    func testTriggerMasks() {
        XCTAssertEqual(TriggerKey.allCases.map(\.deviceMask), [0x40, 0x10, 0x2000, 0x04, 0x800000])
        XCTAssertEqual(UInt64(TriggerKey.fn.deviceMask), CGEventFlags.maskSecondaryFn.rawValue)
        XCTAssertEqual(TriggerKey.fn.deviceMask, NSEvent.ModifierFlags.function.rawValue)
    }

    func testTriggerKeyCodes() {
        XCTAssertEqual(TriggerKey.allCases.map { Int($0.keyCode) },
                       [kVK_RightOption, kVK_RightCommand, kVK_RightControl, kVK_RightShift, kVK_Function])
    }

    /// A misspelt SF Symbol name draws nothing, without an error.
    func testTriggerSymbolsExist() {
        for key in TriggerKey.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: key.symbol, accessibilityDescription: nil), key.symbol)
        }
    }

    /// The commits are pinned in ModelDownloadTests, through the download addresses.
    func testModelTableMatchesPins() {
        let parakeet = Settings.parakeet, whisper = Settings.whisper
        XCTAssertEqual(Settings.models.map(\.engine), [.parakeet, .whisper])   // the order of the menu and the setup
        XCTAssertEqual(Settings.model(.parakeet).file, parakeet.file)
        XCTAssertEqual(Settings.model(.whisper).file, whisper.file)
        XCTAssertEqual(Engine.parakeet.other, .whisper)
        XCTAssertEqual(Engine.whisper.other, .parakeet)

        XCTAssertEqual(parakeet.engine, .parakeet)
        XCTAssertEqual(parakeet.file, "ggml-parakeet-tdt-0.6b-v3-q8_0.bin")
        XCTAssertEqual(parakeet.size, 668_757_119)
        XCTAssertEqual(parakeet.sha256, "4d64e9e96c2792186d072fde0034df0ad670cf680a2f53069052ead827fd600e")
        XCTAssertEqual(parakeet.name, "Parakeet")
        XCTAssertEqual(parakeet.summary, "faster, 25 European languages")
        XCTAssertEqual(parakeet.credit, "Parakeet TDT 0.6B v3 by NVIDIA, CC-BY-4.0")

        XCTAssertEqual(whisper.engine, .whisper)
        XCTAssertEqual(whisper.file, "ggml-large-v3-turbo-q5_0.bin")
        XCTAssertEqual(whisper.size, 574_041_195)
        XCTAssertEqual(whisper.sha256, "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2")
        XCTAssertEqual(whisper.name, "Whisper")
        XCTAssertEqual(whisper.summary, "slower, 99 languages")
        XCTAssertEqual(whisper.credit, "Whisper large-v3-turbo by OpenAI, MIT")

        for model in Settings.models {
            XCTAssertTrue(Settings.file(model).path.hasSuffix("/Library/Application Support/RadioType/models/" + model.file))
        }
    }

    /// The choice is stored by name; anything else reads back as "not chosen yet".
    func testChosenEngineRoundTrip() {
        let defaults = UserDefaults.standard
        let saved = (defaults.object(forKey: "speechModel"), defaults.object(forKey: "parakeetOffered"))
        defer {
            defaults.set(saved.0, forKey: "speechModel")
            defaults.set(saved.1, forKey: "parakeetOffered")
        }
        defaults.removeObject(forKey: "speechModel")
        defaults.removeObject(forKey: "parakeetOffered")
        XCTAssertNil(Settings.chosenEngine)
        XCTAssertFalse(Settings.parakeetOffered)

        Settings.chosenEngine = .whisper
        Settings.parakeetOffered = true
        XCTAssertEqual(defaults.string(forKey: "speechModel"), "whisper")
        XCTAssertEqual(Settings.chosenEngine, .whisper)
        XCTAssertTrue(Settings.parakeetOffered)

        defaults.set("bogus", forKey: "speechModel")
        XCTAssertNil(Settings.chosenEngine)
    }

    /// A fresh install gets Parakeet. A copy that had Whisper before this version keeps it and sees the offer once,
    /// unless its spoken language is one that Parakeet does not know.
    func testUpgradeChoice() {
        func choice(_ chosen: Engine?, _ whisperOnDisk: Bool, _ language: String, _ offered: Bool) -> [String] {
            let result = upgradeChoice(chosen: chosen, whisperOnDisk: whisperOnDisk, language: language, offered: offered)
            return [result.engine.rawValue, "\(result.offer)"]
        }
        XCTAssertEqual(choice(nil, false, "auto", false), ["parakeet", "false"])
        XCTAssertEqual(choice(nil, true, "pl", false), ["whisper", "true"])
        XCTAssertEqual(choice(nil, true, "auto", false), ["whisper", "true"])
        XCTAssertEqual(choice(nil, true, "auto", true), ["whisper", "false"])
        for language in ["ja", "ko", "zh"] {
            XCTAssertEqual(choice(nil, true, language, false), ["whisper", "false"], language)
        }
        XCTAssertEqual(choice(.whisper, true, "pl", false), ["whisper", "false"])
        XCTAssertEqual(choice(.parakeet, false, "ja", false), ["parakeet", "false"])
        XCTAssertEqual(Settings.parakeetUnsupported, ["ja", "ko", "zh"])
    }

    func testDefaultsAndRoundTrip() {
        let defaults = UserDefaults.standard
        let savedKey = defaults.object(forKey: "triggerKey")
        let savedLang = defaults.object(forKey: "language")
        let savedDoubleTap = defaults.object(forKey: "doubleTapHandsFree")
        let savedReturn = defaults.object(forKey: "pressReturn")
        let savedSound = defaults.object(forKey: "dictationSound")
        defer {
            defaults.set(savedKey, forKey: "triggerKey")
            defaults.set(savedLang, forKey: "language")
            defaults.set(savedDoubleTap, forKey: "doubleTapHandsFree")
            defaults.set(savedReturn, forKey: "pressReturn")
            defaults.set(savedSound, forKey: "dictationSound")
        }
        defaults.removeObject(forKey: "triggerKey")
        defaults.removeObject(forKey: "language")
        defaults.removeObject(forKey: "doubleTapHandsFree")
        defaults.removeObject(forKey: "pressReturn")
        defaults.removeObject(forKey: "dictationSound")
        XCTAssertEqual(Settings.triggerKey, .rightOption)
        XCTAssertEqual(Settings.language, "auto")
        XCTAssertTrue(Settings.doubleTapHandsFree)
        XCTAssertFalse(Settings.pressReturn)
        XCTAssertEqual(Settings.dictationSound, .lower)

        Settings.triggerKey = .rightControl
        Settings.language = "de"
        Settings.doubleTapHandsFree = false
        Settings.pressReturn = true
        Settings.dictationSound = .mute
        XCTAssertEqual(Settings.triggerKey, .rightControl)
        XCTAssertEqual(Settings.language, "de")
        XCTAssertFalse(Settings.doubleTapHandsFree)
        XCTAssertTrue(Settings.pressReturn)
        XCTAssertEqual(Settings.dictationSound, .mute)

        defaults.set("bogus", forKey: "triggerKey")
        defaults.set("xx", forKey: "language")
        defaults.set("loud", forKey: "dictationSound")
        XCTAssertEqual(Settings.triggerKey, .rightOption)
        XCTAssertEqual(Settings.language, "auto")
        XCTAssertEqual(Settings.dictationSound, .lower)

        Settings.dictationSound = .unchanged   // a stored "Do Nothing" stays, although it is not the default
        XCTAssertEqual(Settings.dictationSound, .unchanged)
    }

    /// A code that whisper.cpp does not know would make every dictation in that language fail.
    func testWhisperKnowsEveryLanguage() {
        for (code, _) in Settings.languages.dropFirst() { XCTAssertGreaterThanOrEqual(whisper_lang_id(code), 0, code) }
        XCTAssertEqual(Settings.languages.first?.code, "auto")
    }

    // MARK: - The update check's stored values

    /// Runs `body` with the update check's keys removed, and puts back what was stored.
    private func withCleanUpdateKeys(_ body: (UserDefaults) -> Void) {
        withCleanUpdateSettings(body)
    }

    func testUpdateCheckIsOnUnlessTurnedOff() {
        withCleanUpdateKeys { defaults in
            XCTAssertTrue(Settings.checkForUpdates)
            XCTAssertFalse(Settings.updateCheckDisclosed)
            Settings.checkForUpdates = false
            XCTAssertFalse(Settings.checkForUpdates)
            // `defaults write … checkForUpdates false` without -bool stores a string. A person who wrote "off" in any
            // of these ways gets off, and a value that says nothing clear also reads as off.
            for off: Any in ["false", "NO", "0", 0, "off", "", Date()] {
                defaults.set(off, forKey: "checkForUpdates")
                XCTAssertFalse(Settings.checkForUpdates, "\(off)")
            }
            for on: Any in ["true", "YES", "1", 1, true] {
                defaults.set(on, forKey: "checkForUpdates")
                XCTAssertTrue(Settings.checkForUpdates, "\(on)")
            }
            Settings.updateCheckDisclosed = true
            XCTAssertTrue(Settings.updateCheckDisclosed)
        }
    }

    /// The preferences file can be edited by hand, so a stored version is parsed again when it is read.
    func testStoredVersionIsValidatedOnRead() {
        withCleanUpdateKeys { defaults in
            XCTAssertNil(Settings.latestVersion)
            Settings.latestVersion = Version("1.1.0")
            XCTAssertEqual(defaults.string(forKey: "latestVersion"), "1.1.0")
            XCTAssertEqual(Settings.latestVersion, Version("1.1.0"))
            for bad: Any in ["9999999.0.0", "<script>", "1.1", 7, Date(), ["1.1.0"]] {
                defaults.set(bad, forKey: "latestVersion")
                XCTAssertNil(Settings.latestVersion, "\(bad)")
            }
            Settings.latestVersion = nil
            XCTAssertNil(defaults.object(forKey: "latestVersion"))
        }
    }

    func testUpdateTimesRoundTrip() {
        withCleanUpdateKeys { defaults in
            let time = Date(timeIntervalSince1970: 1_800_000_000)
            XCTAssertNil(Settings.lastUpdateAttempt)
            XCTAssertNil(Settings.lastUpdateAnswer)
            Settings.lastUpdateAttempt = time
            Settings.lastUpdateAnswer = time.addingTimeInterval(1)
            XCTAssertEqual(Settings.lastUpdateAttempt, time)
            XCTAssertEqual(Settings.lastUpdateAnswer, time.addingTimeInterval(1))
            defaults.set("yesterday", forKey: "lastUpdateAttempt")
            XCTAssertNil(Settings.lastUpdateAttempt)
            Settings.lastUpdateAnswer = nil
            XCTAssertNil(defaults.object(forKey: "lastUpdateAnswer"))

            XCTAssertNil(Settings.lastUpdateReminder)
            Settings.lastUpdateReminder = time
            XCTAssertEqual(Settings.lastUpdateReminder, time)
            Settings.lastUpdateReminder = nil
            XCTAssertNil(defaults.object(forKey: "lastUpdateReminder"))
        }
    }
}

/// Runs `body` with the update check's stored values removed, and puts back what was stored.
func withCleanUpdateSettings(_ body: (UserDefaults) throws -> Void) rethrows {
    let defaults = UserDefaults.standard
    let keys = ["checkForUpdates", "updateCheckDisclosed", "lastUpdateAttempt", "lastUpdateAnswer", "latestVersion",
                "lastUpdateReminder"]
    let saved = keys.map { defaults.object(forKey: $0) }
    keys.forEach(defaults.removeObject(forKey:))
    defer { zip(keys, saved).forEach { defaults.set($1, forKey: $0) } }
    try body(defaults)
}
