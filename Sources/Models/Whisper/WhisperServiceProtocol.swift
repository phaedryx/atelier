// ABOUTME: XPC interface between Atelier and the AtelierWhisper service, plus the sample wire format.
// ABOUTME: Compiled into both targets; top-level because the ObjC runtime needs a plain name.

import Foundation

@objc protocol WhisperServiceProtocol {
    /// nil on success, else a human-readable reason.
    func prepare(modelPath: String, tokenizerFolder: String, reply: @escaping @Sendable (String?) -> Void)
    /// samples: `WhisperWire.encode` output. (text, error) — exactly one non-nil.
    /// A partial is dropped (an error reply) once a final arrives behind it;
    /// a final never waits for one (`WhisperWorkQueue`).
    func transcribe(samples: Data, partial: Bool, reply: @escaping @Sendable (String?, String?) -> Void)
    /// Exits the service process. Deliberately outside the engine's serial chain: it is how
    /// the app recovers a service stuck behind a hung WhisperKit call, since invalidating the
    /// connection leaves launchd's process — and its blocked chain — in place for the next one.
    func shutdown()
    /// Cancels the partial executing at that moment and nothing else: queued
    /// partials are left to run, loads and finals are never touched, and
    /// nothing is queued. Sent when a session is cancelled with a partial
    /// still running, so the next hold's load does not wait behind it. Unlike
    /// a final it does not stale queued partials, because it can land after
    /// the next take has queued its own (`WhisperWorkQueue.cancelPartials`).
    func cancelPartials()
}

/// How samples travel over XPC: Float32, native byte order, packed. Lives here rather than
/// under `Whisper` because this file is the only one both targets compile; `Whisper.encode`
/// and `Whisper.decode` forward to it so the app and the service cannot drift apart.
enum WhisperWire {
    static func encode(_ samples: [Float]) -> Data {
        samples.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// nil when the byte count is not a whole number of samples. Copies rather than binds,
    /// because `Data` — a slice especially — promises no Float alignment.
    static func decode(_ data: Data) -> [Float]? {
        let stride = MemoryLayout<Float>.size
        guard data.count.isMultiple(of: stride) else { return nil }
        let count = data.count / stride
        return [Float](unsafeUninitializedCapacity: count) { buffer, initialized in
            // copyBytes returns bytes, not elements; the guard above makes them agree.
            _ = data.copyBytes(to: buffer)
            initialized = count
        }
    }
}
