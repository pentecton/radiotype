import XCTest
@testable import RadioType

final class TriggerTests: XCTestCase {
    func testTapDoesNotRecord() {
        var d = HoldDetector()
        XCTAssertEqual(d.flagsChanged(isDown: true, at: 0), .armed)
        XCTAssertEqual(d.flagsChanged(isDown: false, at: 0.10), .released(wasRecording: false))
        XCTAssertFalse(d.check(at: 0.15))
    }

    func testHoldRecordsOnce() {
        var d = HoldDetector()
        _ = d.flagsChanged(isDown: true, at: 0)
        XCTAssertFalse(d.check(at: 0.10))
        XCTAssertTrue(d.check(at: 0.15))
        XCTAssertFalse(d.check(at: 0.20))
        XCTAssertEqual(d.flagsChanged(isDown: false, at: 2), .released(wasRecording: true))
    }

    func testRepeatedDownIsIgnored() {
        var d = HoldDetector()
        _ = d.flagsChanged(isDown: true, at: 0)
        XCTAssertEqual(d.flagsChanged(isDown: true, at: 0.05), .nothing)
    }

    func testWatchdogEndsAStuckRecording() {
        var d = HoldDetector()
        _ = d.flagsChanged(isDown: true, at: 0)
        _ = d.check(at: 0.2)
        XCTAssertEqual(d.reconcile(isDown: true), .nothing)
        XCTAssertEqual(d.reconcile(isDown: false), .released(wasRecording: true))
        XCTAssertEqual(d.reconcile(isDown: false), .nothing)
    }

    func testStaleCheckFromATapDoesNotFireDuringTheNextPress() {
        var d = HoldDetector()
        _ = d.flagsChanged(isDown: true, at: 0)
        _ = d.flagsChanged(isDown: false, at: 0.10)
        XCTAssertEqual(d.flagsChanged(isDown: true, at: 0.12), .armed)
        XCTAssertFalse(d.check(at: 0.15))   // the tap's leftover check: new press is only 30 ms old
        XCTAssertTrue(d.check(at: 0.42))    // the new press's own check (300 ms: it may be a second tap)
        XCTAssertFalse(d.check(at: 0.45))
        XCTAssertEqual(d.flagsChanged(isDown: false, at: 1), .released(wasRecording: true))
    }

    func testReleaseWithoutPressIsIgnored() {
        var d = HoldDetector()
        XCTAssertEqual(d.flagsChanged(isDown: false, at: 0), .nothing)
        XCTAssertEqual(d.reconcile(isDown: false), .nothing)
        XCTAssertFalse(d.check(at: 1))
    }

    func testWatchdogBeforeHoldThresholdDisarmsWithoutRecording() {
        var d = HoldDetector()
        _ = d.flagsChanged(isDown: true, at: 0)
        XCTAssertEqual(d.reconcile(isDown: false), .released(wasRecording: false))
        XCTAssertFalse(d.check(at: 0.2))
    }

    /// A tap: key down at `down`, up 0.05 s later.
    private func tap(_ d: inout HoldDetector, at down: TimeInterval) -> HoldDetector.Outcome {
        XCTAssertEqual(d.flagsChanged(isDown: true, at: down), .armed)
        return d.flagsChanged(isDown: false, at: down + 0.05)
    }

    func testDoubleTap() {
        var d = HoldDetector()
        XCTAssertEqual(tap(&d, at: 0), .released(wasRecording: false))
        XCTAssertEqual(tap(&d, at: 0.4), .doubleTapped)   // 0.35 s after the first release
    }

    func testSlowSecondTapIsTwoTaps() {
        var d = HoldDetector()
        _ = tap(&d, at: 0)
        XCTAssertEqual(tap(&d, at: 0.5), .released(wasRecording: false))
    }

    func testDoubleTapResetsTapMemory() {
        var d = HoldDetector()
        _ = tap(&d, at: 0)
        XCTAssertEqual(tap(&d, at: 0.2), .doubleTapped)
        XCTAssertEqual(tap(&d, at: 0.4), .released(wasRecording: false))   // a third tap starts a new pair
        XCTAssertEqual(tap(&d, at: 0.6), .doubleTapped)
    }

    func testHoldBetweenTapsBreaksThePair() {
        var d = HoldDetector()
        _ = tap(&d, at: 0)
        _ = d.flagsChanged(isDown: true, at: 0.1)
        XCTAssertTrue(d.check(at: 0.4))
        XCTAssertEqual(d.flagsChanged(isDown: false, at: 1), .released(wasRecording: true))
        XCTAssertEqual(tap(&d, at: 1.1), .released(wasRecording: false))
    }

    /// A second tap held 150–300 ms is still a tap, so the island goes hands-free instead of showing "Recording"
    /// and folding again. A press that may be a second tap needs 300 ms to be a hold.
    func testSecondTapUpTo300MsIsStillADoubleTap() {
        var d = HoldDetector()
        _ = tap(&d, at: 0)
        XCTAssertEqual(d.flagsChanged(isDown: true, at: 0.15), .armed)
        XCTAssertEqual(d.holdThreshold, 0.3)
        XCTAssertFalse(d.check(at: 0.32))   // 170 ms: a hold for a first press, not for a second one
        XCTAssertFalse(d.check(at: 0.44))   // 290 ms
        XCTAssertEqual(d.flagsChanged(isDown: false, at: 0.44), .doubleTapped)
    }

    func testSecondPressHeldLongIsAHold() {
        var d = HoldDetector()
        _ = tap(&d, at: 0)
        _ = d.flagsChanged(isDown: true, at: 0.15)
        XCTAssertTrue(d.check(at: 0.45))
        XCTAssertEqual(d.flagsChanged(isDown: false, at: 1), .released(wasRecording: true))
    }

    func testPressAfterTheWindowUsesTheNormalThreshold() {
        var d = HoldDetector()
        _ = tap(&d, at: 0)
        XCTAssertEqual(d.flagsChanged(isDown: true, at: 0.5), .armed)   // 0.45 s after the release
        XCTAssertEqual(d.holdThreshold, 0.15)
        XCTAssertTrue(d.check(at: 0.65))
    }

    func testFirstPressUsesTheNormalThreshold() {
        var d = HoldDetector()
        _ = d.flagsChanged(isDown: true, at: 0)
        XCTAssertEqual(d.holdThreshold, 0.15)
    }

    /// A slow first tap (held just past 150 ms) must not lose the double-tap.
    /// A hold let go before 300 ms can still be the first tap of a double-tap.
    func testShortHoldThenTapIsADoubleTap() {
        var d = HoldDetector()
        _ = d.flagsChanged(isDown: true, at: 0)
        XCTAssertTrue(d.check(at: 0.16))
        XCTAssertEqual(d.flagsChanged(isDown: false, at: 0.17), .released(wasRecording: true))
        XCTAssertEqual(d.flagsChanged(isDown: true, at: 0.3), .armed)
        XCTAssertEqual(d.holdThreshold, 0.3)
        XCTAssertEqual(d.flagsChanged(isDown: false, at: 0.38), .doubleTapped)
    }

    func testLongHoldThenTapIsATap() {
        var d = HoldDetector()
        _ = d.flagsChanged(isDown: true, at: 0)
        XCTAssertTrue(d.check(at: 0.16))
        XCTAssertEqual(d.flagsChanged(isDown: false, at: 0.3), .released(wasRecording: true))
        XCTAssertEqual(tap(&d, at: 0.4), .released(wasRecording: false))
    }

    func testShortHoldFoundByTheWatchdogIsNotAFirstTap() {
        var d = HoldDetector()
        _ = d.flagsChanged(isDown: true, at: 0)
        XCTAssertTrue(d.check(at: 0.16))
        XCTAssertEqual(d.reconcile(isDown: false), .released(wasRecording: true))
        XCTAssertEqual(tap(&d, at: 0.3), .released(wasRecording: false))
    }

    func testWatchdogReleaseIsNotATap() {
        var d = HoldDetector()
        _ = d.flagsChanged(isDown: true, at: 0)
        XCTAssertEqual(d.reconcile(isDown: false), .released(wasRecording: false))
        XCTAssertEqual(tap(&d, at: 0.1), .released(wasRecording: false))
    }

    func testConsumedPressIsNotATap() {
        var d = HoldDetector()
        _ = tap(&d, at: 0)
        _ = d.flagsChanged(isDown: true, at: 0.2)
        d.consume()
        XCTAssertEqual(d.flagsChanged(isDown: false, at: 0.25), .nothing)
        XCTAssertEqual(tap(&d, at: 0.4), .released(wasRecording: false))   // ending a double-tap: no new one
    }

    func testConsumedPressNeverRecords() {
        var d = HoldDetector()
        _ = d.flagsChanged(isDown: true, at: 0)
        d.consume()
        XCTAssertFalse(d.check(at: 0.5))
        XCTAssertEqual(d.reconcile(isDown: false), .nothing)
        XCTAssertEqual(d.flagsChanged(isDown: true, at: 1), .armed)   // the next press is normal again
        XCTAssertTrue(d.check(at: 1.2))
    }

    /// The main thread was busy past 150 ms (starting the microphone) while a quick tap's release event waited in
    /// the queue: the late hold check finds the key already up and must not turn the tap into a recording.
    func testLateHoldCheckAfterTheKeyWentUpDoesNotRecord() {
        var d = HoldDetector()
        _ = d.flagsChanged(isDown: true, at: 0)
        XCTAssertFalse(d.check(at: 0.2, keyDown: false))
        XCTAssertEqual(d.flagsChanged(isDown: false, at: 0.05), .released(wasRecording: false))
    }

    func testFastDoubleTapWhileTheMainThreadIsBusy() {
        var d = HoldDetector()
        _ = d.flagsChanged(isDown: true, at: 0)
        XCTAssertFalse(d.check(at: 0.2, keyDown: false))
        XCTAssertEqual(d.flagsChanged(isDown: false, at: 0.05), .released(wasRecording: false))
        XCTAssertEqual(d.flagsChanged(isDown: true, at: 0.10), .armed)
        XCTAssertFalse(d.check(at: 0.45, keyDown: false))
        XCTAssertEqual(d.flagsChanged(isDown: false, at: 0.15), .doubleTapped)
    }

    func testHoldCheckWithTheKeyStillDownRecords() {
        var d = HoldDetector()
        _ = d.flagsChanged(isDown: true, at: 0)
        XCTAssertTrue(d.check(at: 0.2, keyDown: true))
    }

    func testTriggerHeldUnlessKeyStateAndFlagBitBothSayUp() {
        let mask = TriggerKey.rightOption.deviceMask
        XCTAssertTrue(triggerHeld(keyDown: true, flags: 0x80040, mask: mask))
        XCTAssertTrue(triggerHeld(keyDown: true, flags: 0, mask: mask))           // hardware, no device bit
        XCTAssertTrue(triggerHeld(keyDown: false, flags: 0x80040, mask: mask))    // synthetic or remote input
        XCTAssertFalse(triggerHeld(keyDown: false, flags: 0x80020, mask: mask))   // only Left Option held
        XCTAssertFalse(triggerHeld(keyDown: false, flags: 0, mask: mask))
    }

    func testRightShiftIsNotLeftShift() {
        let mask = TriggerKey.rightShift.deviceMask
        XCTAssertTrue(triggerHeld(keyDown: false, flags: 0x20004, mask: mask))    // Right Shift held
        XCTAssertFalse(triggerHeld(keyDown: false, flags: 0x20002, mask: mask))   // only Left Shift held
    }
}
