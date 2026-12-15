// ABOUTME: Cleans a Whisper transcript of the annotations the model writes for non-speech audio.
// ABOUTME: Applied to every partial and final before the user sees or sends it.

import Foundation

extension Whisper {
    /// Whisper was trained on captions, so for silence and noise it writes
    /// what a captioner would: `[BLANK_AUDIO]`, `[MUSIC]`, `(keyboard clicking)`.
    /// Those are text, not special tokens, so nothing in WhisperKit drops
    /// them, and with Send on release a silent hold typed `[BLANK_AUDIO]` into
    /// the pane and submitted it.
    ///
    /// **Brackets always go**: Whisper never writes a spoken word inside them.
    /// **Parentheses and asterisks go only around a known sound**, because a
    /// spoken parenthetical ("call foo (the helper) first") is the user's.
    enum Transcript {
        private static let sounds = [
            "music", "silence", "applause", "laughter", "laughs", "laughing", "inaudible",
            "noise", "background noise", "static", "beep", "beeping", "blank audio", "blank_audio",
            "no audio", "no speech", "sigh", "sighs", "cough", "coughs", "coughing",
            "clears throat", "breathing", "wind", "typing", "keyboard clicking", "clicking",
            "mouse clicking", "speaking foreign language", "foreign language",
        ]

        private static let annotation: NSRegularExpression = {
            let words = sounds.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
            let pattern = #"\[[^\]]*\]|\(\s*(?:\#(words))\s*\)|\*\s*(?:\#(words))\s*\*"#
            // A constant pattern: a failure here is a programming error.
            // swiftlint:disable:next force_try
            return try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        }()

        static func clean(_ raw: String) -> String {
            let range = NSRange(raw.startIndex..., in: raw)
            let stripped = annotation.stringByReplacingMatches(in: raw, range: range, withTemplate: " ")
            let text = stripped
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            // On silence Whisper can also write bare punctuation ("."), which
            // Send on release would type and submit. No letter or digit is
            // nothing said.
            guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return "" }
            return text
        }
    }
}
