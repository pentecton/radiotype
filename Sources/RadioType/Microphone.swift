import AVFoundation

/// In-memory sample store of one recording. The app never writes audio to disk.
/// When a chunk does not fit, the buffer cuts a part off its front at the quietest moment of its last `cutWindow`
/// samples. The part waits in `takePart()` and the recording goes on, so a long dictation is typed in parts and
/// no chunk is ever dropped.
struct SampleBuffer {
    private var storage: [Float] = []
    private var parts: [[Float]] = []   // cut off and not taken yet, oldest first
    let capacity: Int
    let cutWindow: Int

    init(capacity: Int = 16_000 * 300, cutWindow: Int = 16_000 * 30) {   // five minutes; the last 30 s of them
        self.capacity = capacity
        self.cutWindow = cutWindow
    }

    /// Samples in the buffer; waiting parts do not count.
    var count: Int { storage.count }

    /// Returns true when this call cut a part, which now waits in `takePart()`.
    @discardableResult
    mutating func append(_ chunk: [Float]) -> Bool {
        // The full capacity is reserved once, so the array never moves: a move would free the old copy
        // without zeroing it, and `take()` zeroes only the memory the samples are in now.
        if storage.capacity < capacity { storage.reserveCapacity(capacity) }

        let cut = chunk.count > capacity - storage.count && !storage.isEmpty
        if cut { cutPart() }
        storage.append(contentsOf: chunk)
        return cut
    }

    /// The oldest part not taken yet. The buffer hands over the part itself and keeps no copy of it.
    mutating func takePart() -> [Float]? {
        parts.isEmpty ? nil : parts.removeFirst()
    }

    /// All audio not taken yet, in order: the waiting parts, oldest first, then the buffer. Returns a separate
    /// copy and overwrites every internal copy with zeros.
    mutating func take() -> [Float] {
        var out: [Float] = []
        out.reserveCapacity(parts.reduce(storage.count) { $0 + $1.count })
        for index in parts.indices {
            out.append(contentsOf: parts[index])
            Self.zero(&parts[index])
        }
        parts = []
        out.append(contentsOf: storage)
        Self.zero(&storage)
        storage = []
        return out
    }

    /// Cuts the front off the buffer within the last `cutWindow` samples. It looks for a pause, not just a quiet
    /// moment: first the quietest 300 ms (10 frames of 30 ms, the frame of `speechCheck`), then that stretch's
    /// quietest frame, and cuts in the middle of that frame. On a tie, the later stretch or frame wins. A short
    /// silence inside a word (a stop consonant) is as quiet as a pause, but too short to win. Without a whole frame
    /// in the window, the whole buffer goes. The rest moves to the front inside the same memory, and the memory it
    /// leaves is zeroed.
    private mutating func cutPart() {
        let frame = 480, stretch = 10
        let start = storage.count - min(cutWindow, storage.count)
        let energies: [Float] = storage.withUnsafeBufferPointer { samples in
            stride(from: start, through: samples.count - frame, by: frame).map { first in
                var energy: Float = 0
                for sample in samples[first..<first + frame] { energy += sample * sample }
                return energy
            }
        }

        var cut = storage.count
        if !energies.isEmpty {
            let width = min(stretch, energies.count)
            var best = 0, bestSum = Float.infinity
            for first in 0...(energies.count - width) {
                let sum = energies[first..<first + width].reduce(0, +)
                if sum <= bestSum { (best, bestSum) = (first, sum) }
            }
            var quietest = best
            for index in best..<best + width where energies[index] <= energies[quietest] { quietest = index }
            cut = start + quietest * frame + frame / 2
        }

        parts.append(storage.withUnsafeBufferPointer { Array($0[..<cut]) })   // always a copy of its own
        let rest = storage.count - cut
        let size = MemoryLayout<Float>.stride
        storage.withUnsafeMutableBufferPointer { samples in
            guard let base = samples.baseAddress else { return }
            memmove(base, base + cut, rest * size)
            _ = memset_s(base + rest, cut * size, 0, cut * size)
        }
        storage.removeLast(cut)   // keeps the reserved capacity: the array does not move
    }

    private static func zero(_ samples: inout [Float]) {
        samples.withUnsafeMutableBytes { raw in
            if let base = raw.baseAddress { _ = memset_s(base, raw.count, 0, raw.count) }
        }
    }
}

/// One recording's samples, handed from the main thread to the `work` queue (one thread at a time uses it).
/// A class, so the samples have a single owner and `wipe()` zeroes the memory whisper read, not a copy.
final class Audio: @unchecked Sendable {
    private(set) var samples: [Float]

    init(_ samples: [Float]) { self.samples = samples }

    func wipe() {
        samples.withUnsafeMutableBytes { raw in
            if let base = raw.baseAddress { _ = memset_s(base, raw.count, 0, raw.count) }
        }
    }
}

/// Fast attack, slow release; output stays within 0...1.
struct LevelSmoother {
    private var level: Float = 0

    mutating func push(_ peak: Float) -> Float {
        let target = min(max(peak, 0), 1)
        level += (target - level) * (target > level ? 0.6 : 0.15)
        return level
    }
}

func peak(of samples: [Float]) -> Float {
    var highest: Float = 0
    for sample in samples { highest = max(highest, abs(sample)) }
    return min(highest, 1)
}

/// How much speech-like sound a recording holds, measured in 30 ms frames (levels in dBFS):
/// - `floor`: the room's own noise, the quietest tenth of the frames;
/// - `threshold`: 15 dB above that floor, kept between -50 and -30 dBFS;
/// - `longestRun`: the longest unbroken stretch above the threshold, in seconds;
/// - `held`: the most time any such stretch spends within 10 dB of its own loudest frame, in seconds. A word holds
///   its level; a knock is loudest at once and fades, so it rings on above the threshold but is not held.
struct SpeechCheck: Equatable {
    let floor: Float
    let threshold: Float
    let longestRun: Double
    let held: Double
}

#if RT_DEV_LOG
extension SpeechCheck: CustomStringConvertible {   // for the development log only
    var description: String {
        String(format: "%.2f s above %.0f dBFS (held %.2f s), room %.0f dBFS", longestRun, threshold, held, floor)
    }
}
#endif

func speechCheck(_ samples: [Float]) -> SpeechCheck {
    let size = 480   // 30 ms at 16 kHz
    let levels = stride(from: 0, to: samples.count - size + 1, by: size).map { start -> Float in
        var sum: Float = 0
        for sample in samples[start..<start + size] { sum += sample * sample }
        return 20 * log10(max((sum / Float(size)).squareRoot(), 1e-9))
    }
    guard !levels.isEmpty else { return SpeechCheck(floor: -180, threshold: -50, longestRun: 0, held: 0) }

    let floor = levels.sorted()[levels.count / 10]
    let threshold = min(max(floor + 15, -50), -30)

    // Each unbroken stretch above the threshold: its length, and how many of its frames are near its peak.
    var longest = 0, held = 0, start = 0
    for end in 0...levels.count where end == levels.count || levels[end] <= threshold {
        if end > start {
            let run = levels[start..<end], peak = run.max()!
            longest = max(longest, run.count)
            held = max(held, run.filter { $0 >= peak - 10 }.count)
        }
        start = end + 1
    }
    let seconds = { (frames: Int) in Double(frames * size) / 16_000 }
    return SpeechCheck(floor: floor, threshold: threshold, longestRun: seconds(longest), held: seconds(held))
}

/// At least 0.3 s of audio (16 kHz) with sound well above the room's noise that lasts 0.15 s unbroken and holds
/// its level for 0.15 s. A key click is too short, steady noise never rises above itself, and a knock fades too
/// fast, so none of them reaches Whisper, which turns them into words ("Thank you.").
func shouldTranscribe(_ samples: [Float]) -> Bool {
    let check = speechCheck(samples)
    return samples.count >= 4800 && check.longestRun >= 0.15 && check.held >= 0.15
}

enum MicrophoneError: Error { case invalidInputFormat }

/// Converts device-format buffers to 16 kHz mono Float32. One instance per recording: the
/// converter keeps resampler state across calls. Not thread-safe (used from the tap thread only).
final class AudioResampler {
    static let targetRate = 16_000.0

    private let converter: AVAudioConverter
    private let target: AVAudioFormat
    private let ratio: Double
    private var output: AVAudioPCMBuffer?

    init?(from format: AVAudioFormat) {
        guard format.sampleRate > 0, format.channelCount > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.targetRate,
                                         channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: target)
        else { return nil }

        self.converter = converter
        self.target = target
        self.ratio = Self.targetRate / format.sampleRate
    }

    func convert(_ input: AVAudioPCMBuffer) -> [Float] {
        guard input.frameLength > 0 else { return [] }

        let needed = AVAudioFrameCount((Double(input.frameLength) * ratio).rounded(.up)) + 32
        if output == nil || output!.frameCapacity < needed {
            output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: needed)
        }
        guard let out = output else { return [] }
        out.frameLength = 0

        var supplied = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return input
        }

        guard status != .error, error == nil, out.frameLength > 0, let channel = out.floatChannelData?[0]
        else { return [] }

        return Array(UnsafeBufferPointer(start: channel, count: Int(out.frameLength)))
    }
}

/// Captures the default input as 16 kHz mono Float32 into an in-memory buffer, which cuts a long recording into parts.
final class Microphone {
    var onLevel: ((Float) -> Void)?          // main thread, smoothed 0...1
    var onPartReady: (() -> Void)?           // main thread; the buffer cut a part off the recording: see takePart()
    var onDeviceChange: (() -> Void)?        // main thread; the input device changed, so the engine stopped

    private let lock = NSLock()       // guards everything below it, never held across a main-queue call
    private var buffer = SampleBuffer()
    private var smoother = LevelSmoother()
    private var deviceChanged = false
    private var generation = 0        // bumped by start() and stop(); callbacks from an older recording are ignored

    private var engine: AVAudioEngine?
    private var configObserver: NSObjectProtocol?

    func start() throws {
        _ = stop()   // a fresh engine every time; also releases any previous device

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        devLog("input \(AVCaptureDevice.default(for: .audio)?.localizedName ?? "unknown"), "
               + "\(Int(format.sampleRate)) Hz, \(format.channelCount) ch")   // which device, never what it hears
        guard let resampler = AudioResampler(from: format) else { throw MicrophoneError.invalidInputFormat }

        lock.lock()
        _ = buffer.take()   // zero whatever a late callback left behind
        smoother = LevelSmoother()
        deviceChanged = false
        generation += 1
        let gen = generation
        lock.unlock()

        // `format: nil` on purpose: an explicit format can raise an uncatchable Objective-C exception
        // when the input device changes.
        input.installTap(onBus: 0, bufferSize: 2048, format: nil) { [weak self] inBuf, _ in
            guard let self else { return }
            let samples = resampler.convert(inBuf)
            if !samples.isEmpty { self.handle(samples, generation: gen) }
        }

        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in self?.fireDeviceChange(generation: gen) }

        self.engine = engine
        do {
            engine.prepare()
            try engine.start()
        } catch {
            _ = stop()   // removes the tap and the observer, and zeroes the buffer
            throw error
        }
    }

    /// Main thread. The oldest part that the buffer cut off and that nobody took yet. `stop()` returns such a part too,
    /// before the rest, so a part is never lost when the recording ends just after a cut.
    func takePart() -> [Float]? {
        lock.lock()
        defer { lock.unlock() }
        return buffer.takePart()
    }

    /// Safe to call when not running (returns []). Returns the parts not taken yet, oldest first, then the rest.
    func stop() -> [Float] {
        removeConfigObserver()

        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil   // discarded so the input device is released

        lock.lock()
        generation += 1   // late tap callbacks and queued main-queue blocks now see a mismatch
        let samples = buffer.take()
        lock.unlock()

        return samples
    }

    private func removeConfigObserver() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
    }

    /// Audio thread.
    private func handle(_ samples: [Float], generation gen: Int) {
        lock.lock()
        guard gen == generation else {
            lock.unlock()
            return
        }
        let level = smoother.push(peak(of: samples))
        let cut = buffer.append(samples)
        lock.unlock()

        // A level that arrives after the recording has ended is harmless: the island ignores it unless listening.
        DispatchQueue.main.async { [weak self] in self?.onLevel?(level) }
        if cut {
            DispatchQueue.main.async { [weak self] in self?.announcePart(generation: gen) }
        }
    }

    /// Main thread. Ignored if the recording it belongs to has ended: `stop()` already returned the part.
    private func announcePart(generation gen: Int) {
        lock.lock()
        let current = gen == generation
        lock.unlock()

        if current { onPartReady?() }
    }

    /// Main thread. At most once per recording; ignored if the recording it belongs to has ended.
    private func fireDeviceChange(generation gen: Int) {
        lock.lock()
        let fire = gen == generation && !deviceChanged
        if fire { deviceChanged = true }
        lock.unlock()

        if fire { onDeviceChange?() }
    }
}
