import XCTest
@testable import RadioType

/// The tests' own model: base, English only, 148 MB. The app does not know this file and never loads it.
/// CI installs it with `RT_DOWNLOAD=install swift test --filter testDownloadsAndVerifies`.
let testModel = Model(
    engine: .whisper, name: "Whisper base.en", summary: "tests only", credit: "Whisper base.en by OpenAI, MIT",
    file: "ggml-base.en.bin", size: 147_964_211,
    sha256: "a03779c86df3323075f5e796cb2ce5029f00ec8869eee3fdfb897afe36c6d002",
    download: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-base.en.bin")!,
    page: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/blob/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-base.en.bin")!)

/// whisper.cpp's 11 s JFK sample: 16-bit PCM WAV with a 44-byte header, as 16 kHz Float32.
func jfkSamples() throws -> [Float] {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let data = try Data(contentsOf: root.appendingPathComponent("Vendor/whisper.cpp/samples/jfk.wav")).dropFirst(44)
    return data.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) / 32768 } }
}

final class WhisperTests: XCTestCase {
    private func tempFile(containing text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(text.utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func installed(_ model: Model) -> URL? {
        let url = Settings.modelsDirectory.appendingPathComponent(model.file)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func testCleanTranscript() {
        XCTAssertEqual(cleanTranscript(" Hello  world. "), "Hello world.")
        XCTAssertEqual(cleanTranscript("[BLANK_AUDIO]"), "")
        XCTAssertEqual(cleanTranscript(" (wind blowing) Okay [MUSIC] then"), "Okay then")
    }

    /// "abc", with its real size and SHA-256. Never downloaded, so its links point nowhere.
    private let abc = Model(engine: .whisper, name: "abc", summary: "", credit: "", file: "abc", size: 3,
                            sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
                            download: URL(fileURLWithPath: "/nonexistent/abc"), page: URL(fileURLWithPath: "/nonexistent/abc"))

    func testReadVerifiedModelAcceptsExactFile() throws {
        var fractions: [Double] = []
        let model = try readVerifiedModel(at: try tempFile(containing: "abc"), expected: abc) { fractions.append($0) }
        XCTAssertEqual(model.bytes, Data("abc".utf8))
        XCTAssertEqual(fractions.last, 1)
    }

    /// Bytes that pass the size and SHA-256 check, but that whisper.cpp cannot load (here: no model at all; in the
    /// app: not enough memory, or no Metal device). A new download would not help, so the app must not report the
    /// file as one that failed verification.
    func testLoadFailureIsNotAFailedVerification() throws {
        let verified = try readVerifiedModel(at: try tempFile(containing: "abc"), expected: abc)
        XCTAssertThrowsError(try Whisper(verified)) { error in
            XCTAssertEqual(error as? WhisperError, .loadFailed)
            XCTAssertEqual(modelState(after: error), .loadFailed)
        }
        XCTAssertEqual(modelState(after: WhisperError.hashMismatch), .invalid)
        XCTAssertEqual(modelState(after: WhisperError.sizeMismatch), .invalid)
        XCTAssertEqual(modelState(after: WhisperError.missing), .missing)
    }

    func testMissingModelThrows() {
        XCTAssertThrowsError(try readVerifiedModel(at: URL(fileURLWithPath: "/nonexistent.bin"), expected: abc)) {
            XCTAssertEqual($0 as? WhisperError, .missing)
        }
    }

    func testAlteredModelThrows() throws {
        let tmp = try tempFile(containing: "abd")
        XCTAssertThrowsError(try readVerifiedModel(at: tmp, expected: abc)) {
            XCTAssertEqual($0 as? WhisperError, .hashMismatch)
        }
    }

    func testModelOfWrongSizeThrows() throws {
        for text in ["ab", "abcd"] {
            XCTAssertThrowsError(try readVerifiedModel(at: try tempFile(containing: text), expected: abc), text) {
                XCTAssertEqual($0 as? WhisperError, .sizeMismatch)
            }
        }
    }

    /// The model check must not hang or fill memory on a file that never ends.
    func testEndlessModelIsRefused() {
        XCTAssertThrowsError(try readVerifiedModel(at: URL(fileURLWithPath: "/dev/zero"), expected: abc)) {
            XCTAssertEqual($0 as? WhisperError, .sizeMismatch)
        }
    }

    func testTranscribesJFK() throws {
        let model = testModel
        let url = installed(model)
        try XCTSkipUnless(url != nil, "run RT_DOWNLOAD=install swift test --filter testDownloadsAndVerifies")
        let engine = try Whisper(try readVerifiedModel(at: url!, expected: model))
        let text = try XCTUnwrap(engine.transcribe(try jfkSamples(), language: "en"))   // an English-only model cannot detect
        XCTAssertTrue(text.lowercased().contains("ask not what your country can do for you"), text)
        XCTAssertEqual(engine.transcribe([Float](repeating: 0, count: 16000), language: "en"), "")
    }

    /// About 44 s (the JFK clip four times): longer than whisper's 30 s window, so no words may be lost at the seams.
    func testTranscribesLongClip() throws {
        let model = Settings.whisper
        let url = installed(model)
        try XCTSkipUnless(url != nil, "download the model in the setup window of the app")
        let jfk = try jfkSamples()
        let engine = try Whisper(try readVerifiedModel(at: url!, expected: model))
        let text = try XCTUnwrap(engine.transcribe((0..<4).flatMap { _ in jfk }, language: "auto"))
        let phrase = "ask not what your country can do for you"
        XCTAssertEqual(text.lowercased().components(separatedBy: phrase).count - 1, 4, text)
    }

    // MARK: - Parakeet

    /// The same rule as for Whisper: bytes that pass the check but cannot be loaded are not a failed verification.
    func testParakeetLoadFailureIsNotAFailedVerification() throws {
        let verified = try readVerifiedModel(at: try tempFile(containing: "abc"), expected: abc)
        XCTAssertThrowsError(try Parakeet(verified)) { error in
            XCTAssertEqual(error as? WhisperError, .loadFailed)
            XCTAssertEqual(modelState(after: error), .loadFailed)
        }
    }

    func testParakeetTranscribesJFK() throws {
        let model = Settings.parakeet
        let url = installed(model)
        try XCTSkipUnless(url != nil, "choose Parakeet in the setup window of the app")
        let engine = try Parakeet(try readVerifiedModel(at: url!, expected: model))
        let text = try XCTUnwrap(engine.transcribe(try jfkSamples(), language: "pl"))   // Parakeet ignores the language
        XCTAssertTrue(text.lowercased().contains("ask not what your country can do for you"), text)
        XCTAssertEqual(engine.transcribe([Float](repeating: 0, count: 16000), language: "auto"), "")
    }

    /// About 44 s: no words may be lost or doubled in a longer clip.
    func testParakeetTranscribesLongClip() throws {
        let model = Settings.parakeet
        let url = installed(model)
        try XCTSkipUnless(url != nil, "choose Parakeet in the setup window of the app")
        let jfk = try jfkSamples()
        let engine = try Parakeet(try readVerifiedModel(at: url!, expected: model))
        let text = try XCTUnwrap(engine.transcribe((0..<4).flatMap { _ in jfk }, language: "auto"))
        let phrase = "ask not what your country can do for you"
        XCTAssertEqual(text.lowercased().components(separatedBy: phrase).count - 1, 4, text)
    }

    // MARK: - Parakeet on long audio

    /// A tone with a silent gap of 0.5 s starting at `gaps` (in seconds).
    private func tone(seconds: Int, gaps: [Double]) -> [Float] {
        var samples = (0..<(seconds * 16_000)).map { Float(sin(Double($0) * 0.05)) * 0.3 }
        for gap in gaps {
            let start = Int(gap * 16_000)
            for index in start..<min(start + 8_000, samples.count) { samples[index] = 0 }
        }
        return samples
    }

    func testShortAudioIsOnePiece() {
        let audio = tone(seconds: 60, gaps: [])
        XCTAssertEqual(parakeetPieces(audio), [audio])
    }

    /// Five minutes become pieces of at most 60 s that hold every sample once, in order.
    func testLongAudioPiecesKeepEverySample() {
        let audio = tone(seconds: 300, gaps: [55, 110, 170, 230, 290])
        let pieces = parakeetPieces(audio)
        XCTAssertGreaterThanOrEqual(pieces.count, 5)
        XCTAssertTrue(pieces.allSatisfy { $0.count <= 60 * 16_000 }, "\(pieces.map(\.count))")
        XCTAssertEqual(Array(pieces.joined()), audio)
    }

    /// The cut falls in the pause, not in the middle of a sound.
    func testLongAudioIsCutInAPause() throws {
        let audio = tone(seconds: 90, gaps: [55])
        let first = try XCTUnwrap(parakeetPieces(audio).first)
        XCTAssertTrue((55 * 16_000...Int(55.5 * 16_000)).contains(first.count), "\(first.count)")
    }

    /// The memory of one long part. In one piece, 5 minutes took 2.4 GB more (4.4 GB in all) and kept it.
    func testParakeetLongAudioStaysSmall() throws {
        let model = Settings.parakeet
        let url = installed(model)
        try XCTSkipUnless(url != nil, "choose Parakeet in the setup window of the app")
        let engine = try Parakeet(try readVerifiedModel(at: url!, expected: model))
        let jfk = try jfkSamples()
        let audio = (0..<27).flatMap { _ in jfk }   // about 5 minutes
        let before = footprint()
        var peak = before
        let lock = NSLock()
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now(), repeating: .milliseconds(50))
        timer.setEventHandler { let now = self.footprint(); lock.withLock { peak = max(peak, now) } }
        timer.resume()
        let text = try XCTUnwrap(engine.transcribe(audio, language: "auto"))
        timer.cancel()
        let growth = lock.withLock { peak } - before
        XCTAssertLessThan(growth, 1 << 30, "grew by \(growth >> 20) MB")
        let phrase = "ask not what your country can do for you"
        XCTAssertEqual(text.lowercased().components(separatedBy: phrase).count - 1, 27, text)
    }

    /// The memory the system counts against this process (Activity Monitor's "Memory").
    private func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return info.phys_footprint
    }
}
