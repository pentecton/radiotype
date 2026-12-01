import XCTest
@testable import RadioType

/// The tests' own model: base, English only, 148 MB. The app does not know this file and never loads it.
/// CI installs it with `RT_DOWNLOAD=install swift test --filter testDownloadsAndVerifies`.
let testModel = Model(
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
    private let abc = Model(file: "abc", size: 3,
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
        let model = Settings.model
        let url = installed(model)
        try XCTSkipUnless(url != nil, "download the model in the setup window of the app")
        let jfk = try jfkSamples()
        let engine = try Whisper(try readVerifiedModel(at: url!, expected: model))
        let text = try XCTUnwrap(engine.transcribe((0..<4).flatMap { _ in jfk }, language: "auto"))
        let phrase = "ask not what your country can do for you"
        XCTAssertEqual(text.lowercased().components(separatedBy: phrase).count - 1, 4, text)
    }
}
