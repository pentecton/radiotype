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
        var fails = false
        private var opens = 0, closes = 0
        private var send: (([Float]) -> Void)?
        private var change: (() -> Void)?

        var opened: Int { lock.withLock { opens } }
        var closed: Int { lock.withLock { closes } }

        /// Hands samples to the last input opened, the way the audio thread does.
        func deliver(_ samples: [Float]) { lock.withLock { send }?(samples) }
        /// The last input opened says that the device changed.
        func changeDevice() { lock.withLock { change }?() }

        func open(samples: @escaping ([Float]) -> Void, deviceChanged: @escaping () -> Void) throws -> AudioInput {
            XCTAssertFalse(Thread.isMainThread, "opened on the main thread")
            Thread.sleep(forTimeInterval: delay)
            lock.withLock { opens += 1 }
            if fails { throw OpenFailed() }
            lock.withLock { (send, change) = (samples, deviceChanged) }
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

    func testADeviceChangeIsReportedOnceOnTheMainThreadAndNotAfterStop() {
        let device = FakeDevice()
        let mic = microphone(device)
        var changes = 0
        mic.onDeviceChange = {
            XCTAssertTrue(Thread.isMainThread)
            changes += 1
        }
        var live = false

        mic.start { _ in live = true }
        waitUntil { live }
        DispatchQueue.global().async {   // AVAudioEngine posts its notification on any thread
            device.changeDevice()
            device.changeDevice()
        }
        waitUntil { changes == 1 }
        settle(0.1)
        XCTAssertEqual(changes, 1)

        _ = mic.stop()
        device.changeDevice()
        settle(0.1)
        XCTAssertEqual(changes, 1)
    }
}
