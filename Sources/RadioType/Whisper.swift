import CWhisper
import CryptoKit
import Foundation

enum WhisperError: Error, Equatable { case missing, sizeMismatch, hashMismatch, loadFailed }

/// A loaded speech engine. Not thread-safe: the app creates it and uses it only on its `work` queue, one job at a time.
protocol Transcriber: AnyObject, Sendable {
    /// Blocking. `samples` are 16 kHz mono Float32. Returns "" for silence and nil if the engine fails.
    /// `language` is a code of `Settings.languages`; an engine that detects the language itself ignores it.
    func transcribe(_ samples: [Float], language: String) -> String?
}

/// The threads an engine computes with: all cores but two, so the Mac stays responsive, and at most 8.
func inferenceThreads() -> Int32 {
    Int32(max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))
}

/// True if any sample is above about -60 dBFS. On digital silence, engines type words that were never said.
func hasSound(_ samples: [Float]) -> Bool {
    samples.contains { abs($0) > 0.001 }
}

/// whisper.cpp and ggml read environment variables that make them load code (ANEFORGE_ENCODER, ANEFORGE_DYLIB,
/// GGML_BACKEND_PATH), start a debugger after a crash (GGML_BACKTRACE_LLDB), write a GPU trace file
/// (GGML_METAL_CAPTURE_COMPUTE with METAL_CAPTURE_ENABLED) or change how they run (the other GGML_ names).
/// Nothing outside the app may choose any of that: call this before whisper.cpp is first used.
func clearWhisperEnvironment() {
    for name in ProcessInfo.processInfo.environment.keys where name.hasPrefix("GGML_") || name.hasPrefix("ANEFORGE_") {
        unsetenv(name)
    }

    // That loop sees the environment as Foundation decodes it, and Foundation can skip an entry whose value it
    // cannot decode, while getenv matches raw bytes. So the names that load code, start a process or write a
    // file are also removed by exact name, and ggml's crash handler (the one that starts the debugger) is
    // switched off.
    for name in ["ANEFORGE_ENCODER", "ANEFORGE_DYLIB", "GGML_BACKEND_PATH", "GGML_BACKTRACE_LLDB",
                 "GGML_METAL_CAPTURE_COMPUTE", "METAL_CAPTURE_ENABLED"] {
        unsetenv(name)
    }
    setenv("GGML_NO_BACKTRACE", "1", 1)
}

/// Reads `model`'s file, checks its size and SHA-256 in that read, and starts its engine on those bytes. `report`
/// gets the verifying progress, then `.loading`.
func openEngine(_ model: Model, report: (ModelState) -> Void = { _ in }) throws -> any Transcriber {
    let verified = try readVerifiedModel(at: Settings.file(model), expected: model) { report(.verifying($0)) }
    report(.loading)
    switch model.engine {
    case .parakeet: return try Parakeet(verified)
    case .whisper: return try Whisper(verified)
    }
}

/// Opens the first of `candidates` whose file is on disk and opens: the chosen model, then the other one. `state` is
/// `.ready` on success; otherwise the state of the first failure, which the setup window explains, or `.missing`
/// when no file is on disk. `failed` lists the candidates on disk that did not open.
func openFirstModel(_ candidates: [Model], isOnDisk: (Model) -> Bool, open: (Model) throws -> any Transcriber)
    -> (model: Model?, engine: (any Transcriber)?, state: ModelState, failed: [Model]) {
    var failed: [Model] = [], firstFailure: ModelState?
    for model in candidates where isOnDisk(model) {
        do {
            let engine = try open(model)
            return (model, engine, .ready, failed)
        } catch {
            devLog("model error \(model.engine) \((error as NSError).domain) \((error as NSError).code)")
            failed.append(model)
            firstFailure = firstFailure ?? modelState(after: error)
        }
    }
    return (nil, nil, firstFailure ?? .missing, failed)
}

/// The model files to delete once `running` runs: every other model's. Never the running model's own file.
func filesToDelete(running: Model) -> [Model] {
    Settings.models.filter { $0.engine != running.engine }
}

/// What a finished load means: the model that is the choice from now on, and the files to delete. A model that
/// opened is the choice, and the other file goes. A switch whose new model did not open keeps the running model as
/// the choice, and only the new file goes. With nothing running and nothing opened, nothing changes (nil, none):
/// the setup window explains the failure.
func loadOutcome(running: Model?, loaded: Model?, failed: [Model]) -> (chosen: Engine?, delete: [Model]) {
    if let loaded { return (loaded.engine, filesToDelete(running: loaded)) }
    guard let running else { return (nil, []) }
    return (running.engine, failed.filter { $0.engine != running.engine })
}

/// Model bytes that had the pinned size and SHA-256. Only `readVerifiedModel` can make one.
struct VerifiedModel {
    fileprivate(set) var bytes: Data
    fileprivate init(bytes: Data) { self.bytes = bytes }
}

/// Reads the model into memory in 8 MB chunks, hashing as it goes, and reports the fraction read (0...1).
/// Reading stops as soon as the file is longer than the pinned size, so an endless source (a pipe,
/// /dev/zero) is refused. Callers load the returned bytes, never the path: the file is opened only once,
/// so swapping it after the check gets nothing in.
func readVerifiedModel(at url: URL, expected: Model, progress: (Double) -> Void = { _ in }) throws -> VerifiedModel {
    guard FileManager.default.fileExists(atPath: url.path) else { throw WhisperError.missing }

    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }

    var bytes = Data(capacity: expected.size)
    var hasher = SHA256()
    while let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty {
        guard bytes.count + chunk.count <= expected.size else { throw WhisperError.sizeMismatch }
        hasher.update(data: chunk)
        bytes.append(chunk)
        progress(Double(bytes.count) / Double(expected.size))
    }

    guard bytes.count == expected.size else { throw WhisperError.sizeMismatch }
    let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
    guard digest == expected.sha256 else { throw WhisperError.hashMismatch }

    return VerifiedModel(bytes: bytes)
}

/// Drops every `[...]` and `(...)` span (whisper's non-speech annotations), then normalises whitespace.
func cleanTranscript(_ raw: String) -> String {
    var text = raw
    for pattern in [#"\[[^\]]*\]"#, #"\([^)]*\)"#] {
        text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
    }
    return text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
}

/// Not thread-safe: use from one serial background queue at a time.
final class Whisper: Transcriber {
    private let ctx: OpaquePointer

    init(_ model: VerifiedModel) throws {
        // The Metal backend logs through ggml, the rest through whisper: silence both.
        let discard: ggml_log_callback = { _, _, _ in }
        whisper_log_set(discard, nil)
        ggml_log_set(discard, nil)

        var params = whisper_context_default_params()
        params.use_gpu = true

        // whisper.cpp copies what it needs during this call and keeps no pointer to the bytes. Its buffer loader only
        // reads them (memcpy), so the bytes are lent read-only: a mutable view would make Swift copy all of them first,
        // because the caller still holds them, and loading the 574 MB model would need 574 MB more memory.
        let loaded = model.bytes.withUnsafeBytes {
            whisper_init_from_buffer_with_params(UnsafeMutableRawPointer(mutating: $0.baseAddress), $0.count, params)
        }
        guard let ctx = loaded else { throw WhisperError.loadFailed }
        self.ctx = ctx
    }

    deinit { whisper_free(ctx) }

    /// Blocking. `samples` are 16 kHz mono Float32. Returns "" for silence and nil if whisper.cpp fails.
    func transcribe(_ samples: [Float], language: String) -> String? {
        // Whisper hallucinates words ("you") on digital silence, with a near-zero no-speech
        // probability, so its own threshold cannot catch it. Skip audio below about -60 dBFS.
        guard hasSound(samples) else { return "" }

        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.n_threads = inferenceThreads()
        // Only what differs from whisper.cpp's defaults at the pinned commit.
        params.no_timestamps = true
        params.suppress_nst = true
        params.print_progress = false
        params.print_timestamps = false

        let status = language.withCString { lang -> Int32 in
            params.language = lang
            return whisper_full(ctx, params, samples, Int32(samples.count))
        }
        guard status == 0 else { return nil }

        var raw = ""
        for i in 0..<whisper_full_n_segments(ctx) {
            if let text = whisper_full_get_segment_text(ctx, i) { raw += String(cString: text) }
        }
        return cleanTranscript(raw)
    }
}

/// Whisper is not thread-safe; the app creates it and uses it only on its `work` queue, one job at a time.
extension Whisper: @unchecked Sendable {}
