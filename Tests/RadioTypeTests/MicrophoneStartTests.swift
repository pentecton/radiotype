import XCTest
@testable import RadioType

/// The microphone opens its input on a queue of its own, so a slow device (3.2 s on one reporter's Mac) never holds
/// up the key handling. These tests use a fake input: no device and no microphone permission are needed.
final class MicrophoneStartTests: XCTestCase {
    private struct OpenFailed: Error {}

    /// A fake device. `open` runs on the microphone's queue; the counters are read on the main thread.
    private final class FakeDevice: @unchecked Sendable {
        private let lock = NSLock()
        var delay: TimeInterval = 0
        var fails = false                  // every open fails
        var failure: Error = OpenFailed()
        var failsOnce = false              // only the next open fails
        private var opens = 0, closes = 0
        private var send: (([Float]) -> Void)?
        private var changes: [() -> Void] = []   // one for each input that opened, the oldest first

        var opened: Int { lock.withLock { opens } }
        var closed: Int { lock.withLock { closes } }

        /// Hands samples to the last input opened, the way the audio thread does.
        func deliver(_ samples: [Float]) { lock.withLock { send }?(samples) }
        /// The last input opened says that the device changed. `input` selects an earlier input, counted from 0.
        func changeDevice(input: Int? = nil) { lock.withLock { input.map { changes[$0] } ?? changes.last }?() }

        func open(samples: @escaping ([Float]) -> Void, deviceChanged: @escaping () -> Void) throws -> AudioInput {
            XCTAssertFalse(Thread.isMainThread, "opened on the main thread")
            Thread.sleep(forTimeInterval: delay)
            // The device keeps the callbacks before the open can fail. A notification can be on its way at that time.
            lock.withLock {
                opens += 1
                send = samples
                changes.append(deviceChanged)
            }
            if fails || failsOnce {
                failsOnce = false
                throw failure
            }
            return Input(device: self)
        }

        fileprivate func didClose() {
            XCTAssertFalse(Thread.isMainThread, "closed on the main thread")
            lock.withLock { closes += 1 }
        }
    }

    private final class Input: AudioInput {
        let device: FakeDevice
        init(device: FakeDevice) { self.device = device }
        func close() { device.didClose() }
    }

    private func microphone(_ device: FakeDevice) -> Microphone {
        Microphone(open: device.open)
    }

    /// Runs the main run loop until `condition` holds, for at most `timeout` seconds.
    private func waitUntil(_ timeout: TimeInterval = 2, file: StaticString = #filePath, line: UInt = #line,
                           _ condition: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !condition(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(condition(), "timed out", file: file, line: line)
    }

    /// Runs the main run loop for `seconds`, so that anything queued has the time to arrive.
    private func settle(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    func testAStartReturnsAtOnceAndCallsBackOnTheMainThreadOnceTheInputIsOpen() {
        let device = FakeDevice()
        device.delay = 0.5
        let mic = microphone(device)
        var results: [Error?] = []

        let before = ProcessInfo.processInfo.systemUptime
        mic.start { error in
            XCTAssertTrue(Thread.isMainThread)
            results.append(error)
        }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - before, 0.1, "start() waited for the device")
        XCTAssertFalse(mic.isLive)

        waitUntil { !results.isEmpty }
        XCTAssertEqual(results.count, 1)
        XCTAssertNil(results.first ?? OpenFailed())
        XCTAssertTrue(mic.isLive)
        XCTAssertEqual(device.opened, 1)

        _ = mic.stop()
        XCTAssertFalse(mic.isLive)
        waitUntil { device.closed == 1 }
    }

    /// A tap lets go of the key while the device is still opening: the input is closed as soon as it is open,
    /// and the callback never comes.
    func testAStopDuringAStartClosesTheInputAndNeverCallsBack() {
        let device = FakeDevice()
        device.delay = 0.3
        let mic = microphone(device)
        var called = false

        mic.start { _ in called = true }
        settle(0.05)   // the queue is now inside open()
        XCTAssertEqual(mic.stop(), [])

        waitUntil { device.closed == 1 }
        settle(0.1)
        XCTAssertFalse(called)
        XCTAssertFalse(mic.isLive)
        XCTAssertEqual(device.opened, 1)
    }

    /// Quick taps while a slow device opens: a start that is stopped before its turn never opens the device, so
    /// the waits do not pile up. Only the last start calls back.
    func testAStartStoppedBeforeItsTurnNeverOpensTheDevice() {
        let device = FakeDevice()
        device.delay = 0.3
        let mic = microphone(device)
        var calls: [String] = []

        mic.start { _ in calls.append("first") }
        settle(0.05)
        _ = mic.stop()
        mic.start { _ in calls.append("second") }
        _ = mic.stop()
        mic.start { _ in calls.append("third") }

        waitUntil { !calls.isEmpty }
        settle(0.1)
        XCTAssertEqual(calls, ["third"])
        XCTAssertEqual(device.opened, 2, "the second start opened the device")
        XCTAssertEqual(device.closed, 1)

        _ = mic.stop()
        waitUntil { device.closed == 2 }
    }

    func testAFailedStartReportsTheErrorAndIsNotLive() {
        let device = FakeDevice()
        device.fails = true
        let mic = microphone(device)
        var results: [Error?] = []

        mic.start { results.append($0) }
        waitUntil { !results.isEmpty }
        XCTAssertTrue(results.first! is OpenFailed)
        XCTAssertFalse(mic.isLive)

        _ = mic.stop()
        settle(0.1)
        XCTAssertEqual(device.closed, 0, "closed an input that never opened")
    }

    /// Samples count from the moment the input opens, even before the callback reaches the main thread. Samples
    /// that arrive after `stop()` belong to no recording and are dropped.
    func testStopReturnsWhatTheInputDeliveredAndDropsLateSamples() {
        let device = FakeDevice()
        let mic = microphone(device)
        var live = false

        mic.start { _ in live = true }
        waitUntil { device.opened == 1 }
        device.deliver([0.1, 0.2])
        waitUntil { live }
        device.deliver([0.3])
        XCTAssertEqual(mic.stop(), [0.1, 0.2, 0.3])

        device.deliver([0.4])
        XCTAssertEqual(mic.stop(), [])
    }

    /// A Bluetooth headset changes its profile immediately after its microphone opens, and the audio engine stops.
    /// The microphone opens the input again, and the recording continues. The sound from before and after the change
    /// is one recording. The microphone does not report the device change.
    func testAChangeOfTheInputOpensItAgainAndKeepsTheRecording() {
        let device = FakeDevice()
        let mic = microphone(device)
        var changes = 0
        mic.onDeviceChange = { _ in changes += 1 }
        var live = false

        mic.start { _ in live = true }
        waitUntil { live }
        device.deliver([0.1, 0.2])
        DispatchQueue.global().async { device.changeDevice() }   // AVAudioEngine posts its notification on any thread

        waitUntil { device.opened == 2 && mic.isLive }
        XCTAssertEqual(device.closed, 1, "the microphone did not close the input that stopped")
        device.deliver([0.3])
        XCTAssertEqual(mic.stop(), [0.1, 0.2, 0.3])
        XCTAssertEqual(changes, 0)
        waitUntil { device.closed == 2 }
    }

    /// The microphone does not hear while the input opens again, and it reports that. The island then shows
    /// `starting`.
    func testTheMicrophoneIsNotLiveWhileItsInputOpensAgain() {
        let device = FakeDevice()
        let mic = microphone(device)
        var states: [Bool] = []
        mic.onLiveChange = {
            XCTAssertTrue(Thread.isMainThread)
            states.append(mic.isLive)
        }
        var live = false

        mic.start { _ in live = true }
        waitUntil { live }
        XCTAssertEqual(states, [], "the first start reports through its own callback")
        device.delay = 0.3
        device.changeDevice()

        waitUntil { states == [false] }
        XCTAssertFalse(mic.isLive)
        waitUntil { states == [false, true] }
        XCTAssertTrue(mic.isLive)
        _ = mic.stop()
    }

    /// The device is gone, and a new input does not open. The microphone reports the change one time, and it is not
    /// live. The app then ends the dictation and keeps the sound that the microphone heard.
    func testAChangeIsReportedOnceOnTheMainThreadWhenTheInputDoesNotOpenAgain() {
        let device = FakeDevice()
        let mic = microphone(device)
        var changes = 0
        mic.onDeviceChange = { error in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertTrue(error is OpenFailed)
            changes += 1
        }
        var live = false

        mic.start { _ in live = true }
        waitUntil { live }
        device.deliver([0.1])
        device.fails = true
        DispatchQueue.global().async {
            device.changeDevice()
            device.changeDevice()
        }
        waitUntil { changes == 1 }
        settle(0.1)
        XCTAssertEqual(changes, 1)
        XCTAssertFalse(mic.isLive)
        XCTAssertEqual(device.closed, 1)
        XCTAssertEqual(mic.stop(), [0.1], "the microphone lost the sound from before the change")
    }

    /// One change can arrive as two notifications. The second notification can arrive when the new input is already
    /// open. It belongs to the input that is gone, so the new input stays open.
    func testAChangeFromAnInputAlreadyReplacedIsIgnored() {
        let device = FakeDevice()
        let mic = microphone(device)
        var live = false

        mic.start { _ in live = true }
        waitUntil { live }
        device.changeDevice()
        waitUntil { device.opened == 2 && mic.isLive }

        device.changeDevice(input: 0)
        settle(0.1)
        XCTAssertEqual(device.opened, 2, "a stale change opened the input again")
        XCTAssertTrue(mic.isLive)
        _ = mic.stop()
    }

    /// The user releases the key while the input opens again. The microphone closes the new input, and it does not
    /// call a callback.
    func testAStopWhileTheInputOpensAgainClosesItAndCallsNothing() {
        let device = FakeDevice()
        let mic = microphone(device)
        var changes = 0, live = false

        mic.start { _ in live = true }
        waitUntil { live }
        device.deliver([0.1])
        device.delay = 0.3
        device.changeDevice()
        settle(0.05)   // the queue is now inside the second open()
        mic.onDeviceChange = { _ in changes += 1 }
        mic.onLiveChange = { changes += 1 }
        XCTAssertEqual(mic.stop(), [0.1])

        waitUntil { device.closed == 2 }
        settle(0.1)
        XCTAssertEqual(device.opened, 2)
        XCTAssertEqual(changes, 0)
        XCTAssertFalse(mic.isLive)
    }

    /// After `stop()`, a change does not belong to a recording.
    func testAChangeAfterStopDoesNothing() {
        let device = FakeDevice()
        let mic = microphone(device)
        var changes = 0, live = false
        mic.onDeviceChange = { _ in changes += 1 }

        mic.start { _ in live = true }
        waitUntil { live }
        _ = mic.stop()
        device.changeDevice()
        settle(0.1)
        XCTAssertEqual(changes, 0)
        XCTAssertEqual(device.opened, 1)
    }

    /// A start that failed does not have an input to open again.
    func testAChangeAfterAFailedStartDoesNothing() {
        let device = FakeDevice()
        device.fails = true
        let mic = microphone(device)
        var results: [Error?] = [], changes = 0
        mic.onDeviceChange = { _ in changes += 1 }

        mic.start { results.append($0) }
        waitUntil { !results.isEmpty }
        device.fails = false
        let opened = device.opened
        device.changeDevice()
        settle(0.1)
        XCTAssertEqual(device.opened, opened)
        XCTAssertEqual(changes, 0)
    }

    /// The device changes its format while the engine starts, so the start fails. The second try opens the input.
    func testAStartThatFailsOnceTriesAgain() {
        let device = FakeDevice()
        device.failsOnce = true
        let mic = microphone(device)
        var results: [Error?] = []

        mic.start { results.append($0) }
        waitUntil { !results.isEmpty }
        XCTAssertNil(results.first!)
        XCTAssertTrue(mic.isLive)
        XCTAssertEqual(device.opened, 2)
        device.deliver([0.1])
        XCTAssertEqual(mic.stop(), [0.1])
    }

    /// The same during a recording: the dictation continues.
    func testAReopenThatFailsOnceTriesAgain() {
        let device = FakeDevice()
        let mic = microphone(device)
        var changes = 0, live = false
        mic.onDeviceChange = { _ in changes += 1 }

        mic.start { _ in live = true }
        waitUntil { live }
        device.deliver([0.1])
        device.failsOnce = true
        device.changeDevice()
        waitUntil { device.opened == 3 && mic.isLive }
        device.deliver([0.2])
        XCTAssertEqual(mic.stop(), [0.1, 0.2])
        XCTAssertEqual(changes, 0)
    }

    /// Without a microphone, a second try cannot help.
    func testAStartWithoutAMicrophoneDoesNotTryAgain() {
        let device = FakeDevice()
        device.fails = true
        device.failure = MicrophoneError.noMicrophone
        let mic = microphone(device)
        var results: [Error?] = []

        mic.start { results.append($0) }
        waitUntil { !results.isEmpty }
        XCTAssertEqual(results.first! as? MicrophoneError, .noMicrophone)
        XCTAssertEqual(device.opened, 1)
    }

    /// The user released the key while the input did not open. The microphone does not try again.
    func testAStopDuringAFailedOpenDoesNotTryAgain() {
        let device = FakeDevice()
        device.delay = 0.3
        device.fails = true
        let mic = microphone(device)

        mic.start { _ in XCTFail("called back after stop()") }
        settle(0.05)   // the queue is now inside open()
        _ = mic.stop()
        settle(0.7)
        XCTAssertEqual(device.opened, 1)
    }
}
