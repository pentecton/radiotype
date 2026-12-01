import AppKit
import XCTest
@testable import RadioType

final class SoundOutputTests: XCTestCase {
    func testDoNothingChangesNothing() {
        XCTAssertNil(soundAction(.unchanged, muted: false, volume: 0.5))
    }

    /// Already muted: nothing to change, so nothing is undone either, and the user stays muted afterwards.
    func testAlreadyMutedIsLeftAlone() {
        XCTAssertNil(soundAction(.mute, muted: true, volume: 0.5))
        XCTAssertNil(soundAction(.lower, muted: true, volume: 0.5))
    }

    func testMute() {
        XCTAssertEqual(soundAction(.mute, muted: false, volume: 0.5), .mute)
        XCTAssertEqual(soundAction(.mute, muted: false, volume: nil), .mute)
        // No mute switch: a volume of zero, unless it is zero already or there is no volume either.
        XCTAssertEqual(soundAction(.mute, muted: nil, volume: 0.5), .setVolume(0))
        XCTAssertNil(soundAction(.mute, muted: nil, volume: 0))
        XCTAssertNil(soundAction(.mute, muted: nil, volume: nil))
    }

    /// Relative to the current volume, so it never gets louder.
    func testLower() {
        XCTAssertEqual(soundAction(.lower, muted: false, volume: 0.5), .setVolume(0.1))
        XCTAssertEqual(soundAction(.lower, muted: nil, volume: 0.05), .setVolume(loweredVolume(0.05)))
        XCTAssertLessThan(loweredVolume(0.05), 0.05)
        XCTAssertNil(soundAction(.lower, muted: false, volume: 0))
        // No volume control: a mute, if there is a switch.
        XCTAssertEqual(soundAction(.lower, muted: false, volume: nil), .mute)
        XCTAssertNil(soundAction(.lower, muted: nil, volume: nil))
    }

    func testUndoMute() {
        XCTAssertEqual(soundUndo(.muted, muted: true, volume: 0.5), .unmute)
        XCTAssertNil(soundUndo(.muted, muted: false, volume: 0.5), "the user unmuted during the dictation")
        XCTAssertNil(soundUndo(.muted, muted: nil, volume: 0.5), "the switch went away")
    }

    func testUndoLower() {
        let kind = SoundChange.Kind.lowered(from: 0.5, to: 0.1)
        XCTAssertEqual(soundUndo(kind, muted: false, volume: 0.1), .setVolume(0.5))
        XCTAssertEqual(soundUndo(kind, muted: false, volume: 0.1 + volumeTolerance / 2), .setVolume(0.5),
                       "the device rounded the volume it was given")
        // One press of a volume key (1/16) during the dictation: the user's volume stays.
        XCTAssertNil(soundUndo(kind, muted: false, volume: 0.1 + 1.0 / 16))
        XCTAssertNil(soundUndo(kind, muted: false, volume: 0.1 - 1.0 / 16))
        XCTAssertNil(soundUndo(kind, muted: false, volume: nil))
        // A volume of zero in place of a mute is undone the same way.
        XCTAssertEqual(soundUndo(.lowered(from: 0.7, to: 0), muted: nil, volume: 0), .setVolume(0.7))
    }

    func testStoredFormRoundTrip() {
        for change in [SoundChange(device: "BuiltInSpeakerDevice", kind: .muted),
                       SoundChange(device: "AppleUSBAudioEngine:1", kind: .lowered(from: 0.75, to: 0.15))] {
            XCTAssertEqual(SoundChange(stored: change.stored), change)
        }
    }

    /// Malformed stored values undo nothing, rather than setting some volume.
    func testStoredFormRejectsMalformed() {
        XCTAssertNil(SoundChange(stored: [:]))
        XCTAssertNil(SoundChange(stored: ["device": "", "kind": "muted"]))
        XCTAssertNil(SoundChange(stored: ["device": "x", "kind": "other"]))
        XCTAssertNil(SoundChange(stored: ["device": "x", "kind": "lowered", "from": 0.5]))
        XCTAssertNil(SoundChange(stored: ["device": "x", "kind": "lowered", "from": 2.0, "to": 0.1]))
        XCTAssertNil(SoundChange(stored: ["device": "x", "kind": "lowered", "from": 0.5, "to": -1.0]))
    }

    func testPendingChangeRoundTrip() {
        let saved = UserDefaults.standard.object(forKey: "pendingSoundChange")
        defer { UserDefaults.standard.set(saved, forKey: "pendingSoundChange") }
        let change = SoundChange(device: "dev", kind: .lowered(from: 0.5, to: 0.1))
        Settings.pendingSoundChange = change
        XCTAssertEqual(Settings.pendingSoundChange, change)
        Settings.pendingSoundChange = nil
        XCTAssertNil(UserDefaults.standard.object(forKey: "pendingSoundChange"))
    }

    /// A misspelt SF Symbol name draws nothing, without an error.
    func testSymbolsExist() {
        for choice in DictationSound.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: choice.symbol, accessibilityDescription: nil), choice.symbol)
        }
    }
}
