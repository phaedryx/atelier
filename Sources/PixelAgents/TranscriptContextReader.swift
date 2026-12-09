// ABOUTME: Extracts context-window usage from harness transcripts.
// ABOUTME: Claude Code transcripts are append-only JSONL; only the file tail is read.

import Foundation

enum TranscriptContextReader {
    /// One transcript entry's context signals. The limit is not resolved here:
    /// the transcript's `model` cannot distinguish a 1M session from a 200k one
    /// on its own, so the caller pairs it with the harness model selection
    /// (see `ContextLimits`).
    struct Reading: Equatable {
        let usedTokens: Int
        /// `message.model` — the resolved model, e.g. "claude-opus-5".
        let model: String?
    }

    /// Usage lines are appended to the transcript as turns progress, so the
    /// newest assistant entry is always near the end. Parsing only the last
    /// ~256KB keeps huge sessions cheap to poll.
    private static let tailByteCount = 256 * 1024

    /// Reads the tail of a Claude Code transcript and extracts context usage.
    /// Returns nil when the file is missing, unreadable, or has no usable line.
    static func usage(transcriptPath: String) -> Reading? {
        guard let handle = FileHandle(forReadingAtPath: transcriptPath) else { return nil }
        defer { try? handle.close() }
        do {
            let size = try handle.seekToEnd()
            let start = size > UInt64(tailByteCount) ? size - UInt64(tailByteCount) : 0
            try handle.seek(toOffset: start)

            // `read(upToCount:)` is one read(2) and may come back short, so keep
            // asking until the file dries up.
            var data = Data()
            while data.count < tailByteCount,
                  let chunk = try handle.read(upToCount: tailByteCount - data.count),
                  !chunk.isEmpty
            {
                data.append(chunk)
            }

            // The seek lands on an arbitrary byte, which is mid-codepoint the
            // moment the tail carries an emoji or a box-drawing character — and
            // `String(data:encoding:.utf8)` then returns nil for the *whole*
            // window rather than for the broken prefix, so the meter showed
            // nothing at all. The content is JSONL, so a partial first line is
            // unusable anyway: skip to the first newline.
            if start > 0 {
                guard let newline = data.firstIndex(of: UInt8(ascii: "\n")) else { return nil }
                data = data[data.index(after: newline)...]
            }

            guard let contents = String(data: data, encoding: .utf8) else { return nil }
            return usage(contents: contents)
        } catch {
            return nil
        }
    }

    /// Pure variant over JSONL contents: finds the LAST assistant line carrying
    /// `message.usage` and sums its input-side token counts (missing → 0). The
    /// model comes from that same entry, never a later one.
    /// Malformed lines are skipped; never throws. Returns nil when no usable line.
    ///
    /// Walks the lines newest-first and stops at the first match. This runs on
    /// the main actor on every hook event that carries a transcript (throttled,
    /// but forced at each turn end), and parsing every line of a 256KB tail to
    /// keep only the last result was the whole cost of the read.
    static func usage(contents: String) -> Reading? {
        for line in contents.split(separator: "\n", omittingEmptySubsequences: true).reversed() {
            guard let entry = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  entry["type"] as? String == "assistant",
                  let message = entry["message"] as? [String: Any],
                  let usageDict = message["usage"] as? [String: Any]
            else { continue }
            let used = int(usageDict, "input_tokens")
                + int(usageDict, "cache_creation_input_tokens")
                + int(usageDict, "cache_read_input_tokens")
            return Reading(usedTokens: used, model: message["model"] as? String)
        }
        return nil
    }

    private static func int(_ dict: [String: Any], _ key: String) -> Int {
        (dict[key] as? Int) ?? 0
    }
}
