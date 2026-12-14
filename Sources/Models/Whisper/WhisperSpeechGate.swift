// ABOUTME: A transcriber that asks WhisperKit only about audio with a voice in it.
// ABOUTME: Large Whisper models write "Thank you." for silence, so silent clips are answered "" here.

import Foundation

/// How sure a classifier is that a clip contains a human voice, in 0…1.
protocol WhisperSpeechDetecting: Sendable {
    func speechConfidence(in samples: [Float]) async -> Float
}

extension Whisper {
    /// Wraps the real transcriber, partials and finals alike.
    ///
    /// Whisper was trained on subtitles, and the larger models answer a
    /// silent clip with the commonest closing line in them: "Thank you.",
    /// "Thanks for watching!". Nothing downstream can tell that from speech.
    /// Two cheaper fixes were measured and failed on the MacBook Pro
    /// microphone: a loudness cut-off can't separate quiet speech (peak RMS
    /// 0.010) from silence with a breath or a key tap in it (up to 0.011),
    /// and WhisperKit 1.1.1 never computes Whisper's own no-speech
    /// probability (`TextDecoder` hard-codes it to 0). So a classifier
    /// decides whether the clip holds a voice, by what it sounds like rather
    /// than how loud it is, and a clip without one never reaches the model.
    ///
    /// The cut-off was measured on that microphone with the 1-second window:
    /// silent holds, breaths and key taps scored at most 0.07; normal and
    /// quietest speech scored 0.76 to 0.96.
    final class SpeechGatedTranscriber: WhisperTranscribing {
        static let defaultThreshold: Float = 0.5

        private let inner: any WhisperTranscribing
        private let detector: any WhisperSpeechDetecting
        private let threshold: Float

        init(
            inner: any WhisperTranscribing,
            detector: any WhisperSpeechDetecting = SoundAnalysisSpeechDetector(),
            threshold: Float = SpeechGatedTranscriber.defaultThreshold
        ) {
            self.inner = inner
            self.detector = detector
            self.threshold = threshold
        }

        func prepare(modelPath: String, tokenizerFolder: String) async throws {
            try await inner.prepare(modelPath: modelPath, tokenizerFolder: tokenizerFolder)
        }

        func transcribe(_ samples: [Float], partial: Bool) async throws -> String {
            guard !samples.isEmpty else { return "" }
            guard await detector.speechConfidence(in: samples) >= threshold else { return "" }
            return try await inner.transcribe(samples, partial: partial)
        }

        func cancelPartials() {
            inner.cancelPartials()
        }
    }
}
