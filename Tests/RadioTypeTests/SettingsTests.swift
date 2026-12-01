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

    /// The commit and file name are pinned in ModelDownloadTests, through the download address.
    func testModelTableMatchesPins() {
        XCTAssertEqual(Settings.model.size, 574_041_195)
        XCTAssertEqual(Settings.model.sha256, "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2")
        XCTAssertTrue(Settings.modelFile.path.hasSuffix("/Library/Application Support/RadioType/models/" + Settings.model.file))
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
        XCTAssertEqual(Settings.dictationSound, .unchanged)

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
        XCTAssertEqual(Settings.dictationSound, .unchanged)
    }

    /// A code that whisper.cpp does not know would make every dictation in that language fail.
    func testWhisperKnowsEveryLanguage() {
        for (code, _) in Settings.languages.dropFirst() { XCTAssertGreaterThanOrEqual(whisper_lang_id(code), 0, code) }
        XCTAssertEqual(Settings.languages.first?.code, "auto")
    }
}
