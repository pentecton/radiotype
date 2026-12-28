import AVFoundation
import CoreAudio
import XCTest
@testable import RadioType

final class MicrophoneTests: XCTestCase {
    /// 4 s buffer, 2 s window: whole 480-sample frames start at 32_000. A silent gap fills frames 35 and 36
    /// (48_800..<49_760); on a tie the later frame wins, so the cut is the middle of frame 36: 49_520.
    func testFullBufferCutsAtTheQuietestMomentOfTheWindow() {
        var b = SampleBuffer(capacity: 64_000, cutWindow: 32_000)
        var audio = [Float](repeating: 0.5, count: 64_000)
        for i in 48_800..<49_760 { audio[i] = 0 }
        XCTAssertFalse(b.append(audio))                 // exactly full: no cut yet
        let chunk = [Float](repeating: 0.25, count: 1_600)
        XCTAssertTrue(b.append(chunk))                  // does not fit: cut
        XCTAssertEqual(b.takePart(), Array(audio[..<49_520]))
        XCTAssertNil(b.takePart())
        XCTAssertEqual(b.take(), Array(audio[49_520...]) + chunk)   // nothing dropped
    }

    /// No pause (all frames equal): the cut is the middle of the last whole frame, 32_000 + 65 * 480 + 240.
    func testWithoutAPauseTheCutIsInTheLastFrame() {
        var b = SampleBuffer(capacity: 64_000, cutWindow: 32_000)
        b.append([Float](repeating: 0.5, count: 64_000))
        XCTAssertTrue(b.append([0.5]))
        XCTAssertEqual(b.takePart()?.count, 63_440)
    }

    /// A short silence inside a word (a 60 ms stop closure, frames 50 and 51) is as quiet as a pause, but too short:
    /// the cut goes into the quietest 300 ms (frames 10..<20, 36_800..<41_600), at its quietest frame, on a tie the
    /// later one: frame 19, so 32_000 + 19 * 480 + 240.
    func testCutPrefersAPauseToAShortSilenceInsideAWord() {
        var b = SampleBuffer(capacity: 64_000, cutWindow: 32_000)
        var audio = [Float](repeating: 0.5, count: 64_000)
        for i in 36_800..<41_600 { audio[i] = 0 }   // a 300 ms pause
        for i in 56_000..<56_960 { audio[i] = 0 }   // a 60 ms closure, later in the window
        b.append(audio)
        XCTAssertTrue(b.append([0.5]))
        XCTAssertEqual(b.takePart()?.count, 41_360)
    }

    /// Stopping right after a cut, before the app took the part, loses nothing and keeps the order.
    func testTakeReturnsAWaitingPartFirst() {
        var b = SampleBuffer(capacity: 64_000, cutWindow: 32_000)
        let audio = (0..<64_000).map { Float($0 % 7) / 10 }
        b.append(audio)
        b.append([0.9, 0.9])
        XCTAssertEqual(b.take(), audio + [0.9, 0.9])
        XCTAssertNil(b.takePart())
        XCTAssertEqual(b.count, 0)
    }

    /// Below capacity nothing is cut; a window too short for one frame makes the whole buffer the part.
    func testCutOnlyWhenFull() {
        var b = SampleBuffer(capacity: 10, cutWindow: 4)
        XCTAssertFalse(b.append([1, 2, 3]))
        XCTAssertNil(b.takePart())
        b.append([Float](repeating: 4, count: 7))
        XCTAssertTrue(b.append([5]))
        XCTAssertEqual(b.takePart(), [1, 2, 3, 4, 4, 4, 4, 4, 4, 4])
        XCTAssertEqual(b.take(), [5])
    }

    func testShortOrSilentIsNotTranscribed() {
        XCTAssertFalse(shouldTranscribe([Float](repeating: 0.5, count: 4799)))
        XCTAssertFalse(shouldTranscribe([Float](repeating: 0.005, count: 16000)))
        XCTAssertFalse(shouldTranscribe([Float](repeating: 0, count: 16000)))
    }

    /// A press with nothing said still holds the trigger key's clicks. They must not count as speech:
    /// Whisper turns such quiet noise into "Thank you." / "Gracias." / "Okay.".
    func testKeyClicksInQuietOrNoisyRoomsAreNotSpeech() {
        var noise = Noise()
        for rms: Float in [0.0005, 0.001, 0.00316, 0.01] {
            XCTAssertFalse(shouldTranscribe(withClicks(noise.make(rms: rms, seconds: 2), &noise)), "room noise \(rms)")
        }
    }

    func testSteadyNoiseUpToMinus35dBFSIsNotSpeech() {
        var noise = Noise()
        for rms: Float in [0.001, 0.0056, 0.01, 0.0178] {
            XCTAssertFalse(shouldTranscribe(noise.make(rms: rms, seconds: 2)), "steady noise \(rms)")
        }
    }

    /// A phone dropped on the desk can ring on for 0.15 s above the threshold; it must not become "Thank you.".
    /// A knock is loudest at once and fades; a spoken word holds its level for a while.
    func testKnocksAndDropsAreNotSpeech() {
        var noise = Noise()
        for decay: Float in [0.02, 0.05, 0.08] {   // seconds to fall to 1/e
            let knock = noise.make(rms: 0.00025, seconds: 0.5) + fading(noise.make(rms: 0.1, seconds: 0.6), decay)
                + noise.make(rms: 0.00025, seconds: 0.5)
            XCTAssertFalse(shouldTranscribe(knock), "knock fading in \(decay) s")
        }
        let bounce = fading(noise.make(rms: 0.1, seconds: 0.3), 0.05) + fading(noise.make(rms: 0.05, seconds: 0.3), 0.05)
        XCTAssertFalse(shouldTranscribe(noise.make(rms: 0.00025, seconds: 0.5) + bounce + noise.make(rms: 0.00025, seconds: 0.5)))
    }

    func testSpeechIsTranscribed() {
        var noise = Noise()
        // A short word: 0.25 s at about -26 dBFS between stretches of a quiet room.
        let word = noise.make(rms: 0.001, seconds: 1) + noise.make(rms: 0.05, seconds: 0.25) + noise.make(rms: 0.001, seconds: 0.5)
        XCTAssertTrue(shouldTranscribe(word))
        // Talking without a pause, from the first frame to the last.
        XCTAssertTrue(shouldTranscribe(noise.make(rms: 0.05, seconds: 0.4) + noise.make(rms: 0.004, seconds: 0.1)
                                       + noise.make(rms: 0.05, seconds: 0.4)))
    }

    func testRealSpeechIncludingAQuietSpeakerIsTranscribed() throws {
        let jfk = try jfkSamples()
        XCTAssertTrue(shouldTranscribe(jfk))

        var noise = Noise()
        let room = noise.make(rms: 0.001, seconds: Float(jfk.count) / 16000)
        XCTAssertTrue(shouldTranscribe(zip(jfk, room).map { $0 * 0.1 + $1 }))   // 20 dB quieter, in a quiet room
    }

    func testSpeechCheckMeasuresTheRoom() {
        var noise = Noise()
        let check = speechCheck(noise.make(rms: 0.001, seconds: 2))
        XCTAssertEqual(check.floor, -60, accuracy: 1.5)
        XCTAssertEqual(check.threshold, -45, accuracy: 1.5)
        XCTAssertEqual(check.longestRun, 0)
        XCTAssertEqual(check.held, 0)
    }

    func testSmootherAttacksFastReleasesSlow() {
        var s = LevelSmoother()
        XCTAssertEqual(s.push(1), 0.6, accuracy: 0.001)
        XCTAssertEqual(s.push(0), 0.51, accuracy: 0.001)   // 0.6 - 0.6 * 0.15
    }

    func testPeakClamps() { XCTAssertEqual(peak(of: [0.2, -3, 0.1]), 1) }

    func testAClosedLidTurnsOffTheMacsOwnMicrophoneOnly() {
        let builtIn = kAudioDeviceTransportTypeBuiltIn, own: UInt32 = 0x696D_6963   // "imic"
        XCTAssertFalse(canHear(device: 7, transport: builtIn, dataSource: own, lidClosed: true))
        XCTAssertTrue(canHear(device: 7, transport: builtIn, dataSource: own, lidClosed: false))
        // A microphone in the headphone jack is a built-in device too, and it hears with the lid closed.
        XCTAssertTrue(canHear(device: 7, transport: builtIn, dataSource: 0x656D_6963, lidClosed: true))   // "emic"
        for transport in [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeUSB, nil] {
            XCTAssertTrue(canHear(device: 7, transport: transport, dataSource: nil, lidClosed: true))
        }
    }

    func testNoInputDeviceCannotHear() {
        for device in [nil, AudioObjectID(kAudioObjectUnknown)] {
            XCTAssertFalse(canHear(device: device, transport: nil, dataSource: nil, lidClosed: false))
        }
    }

    func testStopWhenNotRunningReturnsEmpty() {
        XCTAssertEqual(Microphone().stop(), [])
    }
}

// Resampler tests (conversion at real device rates, driven without a microphone).
extension MicrophoneTests {
    private var freq: Double { 1000 }
    private var amplitude: Float { 0.5 }

    /// Feeds `buffers` consecutive 2048-frame sine buffers through ONE resampler.
    private func run(
        rate: Double, channels: AVAudioChannelCount, buffers: Int = 50,
        file: StaticString = #filePath, line: UInt = #line
    ) throws -> (out: [Float], inputSeconds: Double) {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                                                 channels: channels, interleaved: false), file: file, line: line)
        let resampler = try XCTUnwrap(AudioResampler(from: format), file: file, line: line)
        let frames = 2048
        var n = 0
        var out: [Float] = []
        for _ in 0..<buffers {
            let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            buf.frameLength = AVAudioFrameCount(frames)
            for c in 0..<Int(channels) {
                let p = buf.floatChannelData![c]
                for i in 0..<frames {
                    p[i] = amplitude * Float(sin(2 * Double.pi * freq * Double(n + i) / rate))
                }
            }
            n += frames
            out += resampler.convert(buf)
        }
        return (out, Double(n) / rate)
    }

    private func check(
        rate: Double, channels: AVAudioChannelCount,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let (out, seconds) = try run(rate: rate, channels: channels, file: file, line: line)
        let expected = seconds * 16_000
        XCTAssertEqual(Double(out.count), expected, accuracy: expected * 0.02 + 64,
                       "count at \(rate) Hz x\(channels)", file: file, line: line)

        // Frequency from zero crossings: duplicated or dropped chunks would shift it.
        var crossings = 0
        for i in 1..<out.count where (out[i - 1] < 0) != (out[i] < 0) { crossings += 1 }
        let measured = Double(crossings) / 2 / (Double(out.count) / 16_000)
        XCTAssertEqual(measured, freq, accuracy: freq * 0.02,
                       "frequency at \(rate) Hz x\(channels)", file: file, line: line)

        // Continuity: a repeated or skipped chunk shows up as a jump bigger than the sine's maximum slope.
        let maxStep = Double(amplitude) * 2 * Double.pi * freq / 16_000
        var worst = 0.0
        for i in 1..<out.count { worst = max(worst, Double(abs(out[i] - out[i - 1]))) }
        XCTAssertLessThan(worst, maxStep * 1.3, "discontinuity at \(rate) Hz x\(channels)", file: file, line: line)

        XCTAssertEqual(peak(of: out), amplitude, accuracy: 0.1, file: file, line: line)
    }

    // One AVAudioConverter does the rate change and the down-mix, so each rate and each channel count runs once.
    func test48kMono() throws { try check(rate: 48_000, channels: 1) }
    func test44100Stereo() throws { try check(rate: 44_100, channels: 2) }
    func test16kStereo() throws { try check(rate: 16_000, channels: 2) }   // down-mix only, no rate change
}

/// Seeded Gaussian noise, so the tests are the same on every run.
private struct Noise {
    private var seed: UInt64 = 42

    mutating func uniform() -> Float {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Float(seed >> 40) / Float(1 << 24)
    }

    mutating func make(rms: Float, seconds: Float) -> [Float] {
        (0..<Int(seconds * 16000)).map { _ in
            rms * sqrt(-2 * log(max(uniform(), 1e-7))) * cos(2 * .pi * uniform())
        }
    }
}

/// `samples` fading exponentially, to 1/e after `decay` seconds.
private func fading(_ samples: [Float], _ decay: Float) -> [Float] {
    samples.enumerated().map { $1 * exp(-Float($0) / 16000 / decay) }
}

/// The trigger key going down near the start and up near the end: two 15 ms bursts peaking at 0.3.
private func withClicks(_ samples: [Float], _ noise: inout Noise) -> [Float] {
    var out = samples
    for start in [800, samples.count - 1600] {
        for i in 0..<240 { out[start + i] += 0.3 * exp(-Float(i) / 50) * (noise.uniform() * 2 - 1) }
    }
    return out
}
