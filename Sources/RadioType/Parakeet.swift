import CWhisper
import Foundation

/// NVIDIA Parakeet TDT 0.6B v3 through parakeet.cpp, which ships in the pinned whisper.cpp. It detects the spoken
/// language itself (25 European languages) and writes punctuation and capitals. Its work grows with the length of
/// the clip, so a short dictation is much faster than with Whisper, which always encodes 30 seconds.
/// Not thread-safe: use from one serial background queue at a time.
final class Parakeet: Transcriber {
    private let ctx: OpaquePointer

    init(_ model: VerifiedModel) throws {
        // The Metal backend logs through ggml, the rest through parakeet: silence both.
        let discard: ggml_log_callback = { _, _, _ in }
        parakeet_log_set(discard, nil)
        ggml_log_set(discard, nil)

        var params = parakeet_context_default_params()
        params.use_gpu = true

        // As with whisper.cpp: parakeet.cpp's buffer loader only reads the bytes (memcpy) during this call and keeps
        // no pointer to them, so they are lent read-only and Swift does not copy the 668 MB first.
        let loaded = model.bytes.withUnsafeBytes {
            parakeet_init_from_buffer_with_params(UnsafeMutableRawPointer(mutating: $0.baseAddress), $0.count, params)
        }
        guard let ctx = loaded else { throw WhisperError.loadFailed }
        self.ctx = ctx
    }

    deinit { parakeet_free(ctx) }

    /// Blocking. `samples` are 16 kHz mono Float32. Returns "" for silence and nil if parakeet.cpp fails.
    /// `language` is ignored: the model detects it.
    func transcribe(_ samples: [Float], language: String) -> String? {
        guard hasSound(samples) else { return "" }

        var params = parakeet_full_default_params(PARAKEET_SAMPLING_GREEDY)
        params.n_threads = inferenceThreads()
        var segments: [String] = []
        for piece in parakeetPieces(samples) {
            guard parakeet_full(ctx, params, piece, Int32(piece.count)) == 0 else { return nil }
            for i in 0..<parakeet_full_n_segments(ctx) {
                if let text = parakeet_full_get_segment_text(ctx, i) { segments.append(String(cString: text)) }
            }
        }
        return cleanTranscript(segments.joined(separator: " "))
    }
}

/// Parakeet is not thread-safe; the app creates it and uses it only on its `work` queue, one job at a time.
extension Parakeet: @unchecked Sendable {}

/// `samples` in pieces of at most 60 s, each cut at the quietest pause of its last 10 s, by the same rule that cuts
/// a long recording into parts (`SampleBuffer`). parakeet.cpp attends over a whole call at once: its memory grows with
/// the square of the length, and it keeps that memory until a call of another length. One 5-minute call took 2.4 GB
/// more; 60 s pieces keep it small. Audio of 60 s or less is one piece.
func parakeetPieces(_ samples: [Float]) -> [[Float]] {
    let limit = 16_000 * 60, step = 16_000 / 10
    guard samples.count > limit else { return [samples] }

    var buffer = SampleBuffer(capacity: limit, cutWindow: 16_000 * 10)
    var pieces: [[Float]] = []
    for start in stride(from: 0, to: samples.count, by: step) {
        if buffer.append(Array(samples[start..<min(start + step, samples.count)])) {
            while let piece = buffer.takePart() { pieces.append(piece) }
        }
    }
    pieces.append(buffer.take())
    return pieces
}
