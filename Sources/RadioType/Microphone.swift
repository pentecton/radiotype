import AVFoundation
import CoreAudio
import IOKit
import IOKit.audio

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

enum MicrophoneError: Error { case invalidInputFormat, noMicrophone }

/// False if the default input cannot hear: there is no input device, or it is the Mac's own microphone and the lid
/// is closed, which disconnects that microphone. A microphone in the headphone jack is a built-in device too, but
/// its input source is not the internal microphone. `transport` and `dataSource` are the device's
/// `kAudioDevicePropertyTransportType` and `kAudioDevicePropertyDataSource`, nil if the device does not have them.
func canHear(device: AudioObjectID?, transport: UInt32?, dataSource: UInt32?, lidClosed: Bool) -> Bool {
    guard let device, device != kAudioObjectUnknown else { return false }
    return !(lidClosed && transport == kAudioDeviceTransportTypeBuiltIn
             && dataSource == UInt32(kIOAudioInputPortSubTypeInternalMicrophone))
}

/// The CoreAudio and IOKit side of `canHear`. It only reads properties.
enum DefaultInput {
    static func canHear() -> Bool {
        let device = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice)
        return RadioType.canHear(
            device: device,
            transport: device.flatMap { read($0, kAudioDevicePropertyTransportType) },
            dataSource: device.flatMap { read($0, kAudioDevicePropertyDataSource, kAudioDevicePropertyScopeInput) },
            lidClosed: lidClosed())
    }

    /// False on a Mac without a lid: the power management does not have the property there.
    private static func lidClosed() -> Bool {
        let power = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard power != 0 else { return false }
        defer { IOObjectRelease(power) }
        let state = IORegistryEntryCreateCFProperty(power, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)
        return state?.takeRetainedValue() as? Bool ?? false
    }

    private static func read(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                             _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }
}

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

/// One open input device, as `Microphone.start` opened it. Opened and closed only on the microphone's own queue.
protocol AudioInput: AnyObject {
    func close()
}

/// The default input through AVAudioEngine, as 16 kHz mono Float32. `samples` runs on the audio thread;
/// `deviceChanged` on any thread.
final class EngineInput: AudioInput {
    private let engine: AVAudioEngine
    private var observer: NSObjectProtocol?

    private init(_ engine: AVAudioEngine) { self.engine = engine }

    static func open(samples: @escaping ([Float]) -> Void, deviceChanged: @escaping () -> Void) throws -> AudioInput {
        #if RT_DEV_LOG
        // Development builds only: `defaults write com.pentecton.radiotype devMicrophoneDelay 3` makes every start
        // 3 s slower, as slow as on the Mac of the first bug report.
        Thread.sleep(forTimeInterval: UserDefaults.standard.double(forKey: "devMicrophoneDelay"))
        #endif

        guard DefaultInput.canHear() else { throw MicrophoneError.noMicrophone }

        let engine = AVAudioEngine()   // a fresh engine every time: it opens the input device as it is now
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        devLog("input \(AVCaptureDevice.default(for: .audio)?.localizedName ?? "unknown"), "
               + "\(Int(format.sampleRate)) Hz, \(format.channelCount) ch")   // which device, never what it hears
        guard let resampler = AudioResampler(from: format) else { throw MicrophoneError.invalidInputFormat }

        // `format: nil` on purpose: an explicit format can raise an uncatchable Objective-C exception
        // when the input device changes.
        input.installTap(onBus: 0, bufferSize: 2048, format: nil) { buffer, _ in
            let converted = resampler.convert(buffer)
            if !converted.isEmpty { samples(converted) }
        }

        let opened = EngineInput(engine)
        opened.observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { _ in deviceChanged() }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            opened.close()
            throw error
        }
        return opened
    }

    /// Releases the device: the engine goes when the last reference to this object does.
    func close() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}

/// Captures the default input as 16 kHz mono Float32 into an in-memory buffer, which cuts a long recording into parts.
/// Called on the main thread. The input opens and closes on a queue of its own: opening a device can take seconds
/// (3.2 s on the Mac of the first bug report), and the key handling must not wait for it.
///
/// The input device can change during a recording. The audio engine then stops, and it cannot start again. A
/// Bluetooth headset causes this change immediately after its microphone opens. The headset changes from its music
/// profile to its call profile, and the call profile has a different sample rate. The microphone then opens the
/// input again, with the format that the device has now. The recording continues in the same buffer. The buffer does
/// not get the sound from the time between the two inputs.
final class Microphone {
    typealias Open = (_ samples: @escaping ([Float]) -> Void, _ deviceChanged: @escaping () -> Void) throws
        -> AudioInput

    var onLevel: ((Float) -> Void)?          // main thread, smoothed 0...1
    var onPartReady: (() -> Void)?           // main thread; the buffer cut a part off the recording: see takePart()
    var onDeviceChange: ((Error) -> Void)?   // main thread; the input device changed, and the input did not open again
    var onLiveChange: (() -> Void)?          // main thread; `isLive` changed while the input opened again

    /// Main thread. True from the moment `start` calls back without an error until the next `stop()` or `start`.
    /// In that time, it is false while the input opens again after a device change.
    private(set) var isLive = false

    private let open: Open
    private let queue = DispatchQueue(label: "RadioType.microphone")   // opens and closes the input, in order
    private var input: AudioInput?   // used only on `queue`
    private var inputNumber = 0      // used only on `queue`; the number of the newest input, counted from 1

    private let lock = NSLock()       // guards everything below it, never held across a main-queue call
    private var buffer = SampleBuffer()
    private var smoother = LevelSmoother()
    private var deviceChanged = false
    private var generation = 0        // bumped by start() and stop(); callbacks from an older recording are ignored

    init(open: @escaping Open = EngineInput.open) {
        self.open = open
    }

    /// Main thread. Returns at once; the input opens on the microphone's queue. `done` runs on the main thread, with
    /// nil once the microphone hears or with the error, and never if `stop()` or another `start` comes first.
    /// Samples count from the moment the input opens.
    func start(_ done: @escaping (Error?) -> Void) {
        Audio(stop()).wipe()   // closes the previous input first: the queue runs in order

        lock.lock()
        smoother = LevelSmoother()
        deviceChanged = false
        generation += 1
        let gen = generation
        lock.unlock()

        let asked = ProcessInfo.processInfo.systemUptime
        queue.async { [self] in
            // Stopped before its turn (quick taps while a slow device opens): never opened, so waits do not pile up.
            guard isCurrent(gen) else { return }

            let began = ProcessInfo.processInfo.systemUptime
            let failure = openInput(generation: gen)
            let now = ProcessInfo.processInfo.systemUptime
            devLog(String(format: "microphone %@ in %.0f ms (%.0f ms waiting for the queue)",
                          failure == nil ? "started" : "failed", (now - began) * 1000, (began - asked) * 1000))

            DispatchQueue.main.async { [self] in
                guard isCurrent(gen) else { return }
                isLive = failure == nil
                done(failure)
            }
        }
    }

    /// On `queue`. Opens the input of recording `gen`. Returns the error if the input does not open. After this
    /// call, a stop() queues a close behind the block that called this function. That close finds the input here.
    ///
    /// If the device changes its format while the engine starts, the start fails. A Bluetooth headset can cause this.
    /// A new engine uses the new format, so the function tries one more time. It does not try again if there is no
    /// microphone or if the recording ended.
    private func openInput(generation gen: Int) -> Error? {
        guard let failure = openInputOnce(generation: gen) else { return nil }
        guard failure as? MicrophoneError != .noMicrophone, isCurrent(gen) else { return failure }
        devLog("the input did not open, second try: \((failure as NSError).domain) \((failure as NSError).code)")
        return openInputOnce(generation: gen)
    }

    private func openInputOnce(generation gen: Int) -> Error? {
        inputNumber += 1
        let number = inputNumber
        let samples: ([Float]) -> Void = { [weak self] in self?.handle($0, generation: gen) }
        let changed: () -> Void = { [weak self] in
            guard let self else { return }
            self.queue.async { self.openAgain(generation: gen, after: number) }
        }
        do {
            input = try open(samples, changed)
            return nil
        } catch {
            return error
        }
    }

    /// On `queue`. Input `number` of recording `gen` says that its device changed, so its engine stopped. A new
    /// input replaces it. The function does nothing if the recording ended or if that input is already closed. One
    /// change can arrive as more than one notification.
    private func openAgain(generation gen: Int, after number: Int) {
        guard isCurrent(gen), number == inputNumber, let stopped = input else { return }

        DispatchQueue.main.async { [self] in setLive(false, generation: gen) }
        stopped.close()
        input = nil
        let began = ProcessInfo.processInfo.systemUptime
        let failure = openInput(generation: gen)
        devLog(String(format: "input changed: microphone %@ in %.0f ms",
                      failure == nil ? "started again" : "did not start again",
                      (ProcessInfo.processInfo.systemUptime - began) * 1000))

        DispatchQueue.main.async { [self] in
            if let failure { fireDeviceChange(failure, generation: gen) } else { setLive(true, generation: gen) }
        }
    }

    /// Main thread. The function does nothing if recording `gen` ended.
    private func setLive(_ live: Bool, generation gen: Int) {
        guard isCurrent(gen) else { return }
        isLive = live
        onLiveChange?()
    }

    /// Main thread. The oldest part that the buffer cut off and that nobody took yet. `stop()` returns such a part too,
    /// before the rest, so a part is never lost when the recording ends just after a cut.
    func takePart() -> [Float]? {
        lock.lock()
        defer { lock.unlock() }
        return buffer.takePart()
    }

    /// Main thread. Safe to call when not running (returns []). Returns the parts not taken yet, oldest first, then
    /// the rest. Returns at once: the input closes on the microphone's queue, after a start that is still running.
    func stop() -> [Float] {
        isLive = false

        lock.lock()
        generation += 1   // late tap callbacks, a running start and queued main-queue blocks now see a mismatch
        let samples = buffer.take()
        lock.unlock()

        queue.async { [self] in
            input?.close()
            input = nil   // discarded so the input device is released
        }
        return samples
    }

    private func isCurrent(_ gen: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return gen == generation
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
    private func fireDeviceChange(_ error: Error, generation gen: Int) {
        lock.lock()
        let fire = gen == generation && !deviceChanged
        if fire { deviceChanged = true }
        lock.unlock()

        if fire { onDeviceChange?(error) }
    }
}
