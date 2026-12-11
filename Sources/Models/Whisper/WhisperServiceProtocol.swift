// ABOUTME: XPC interface between Atelier and the AtelierWhisper service.
// ABOUTME: Compiled into both targets; top-level because the ObjC runtime needs a plain name.

import Foundation

@objc protocol WhisperServiceProtocol {
    /// nil on success, else a human-readable reason.
    func prepare(modelPath: String, tokenizerFolder: String, reply: @escaping @Sendable (String?) -> Void)
    /// samples: Float32 PCM, 16 kHz mono, native byte order. (text, error) — exactly one non-nil.
    func transcribe(samples: Data, reply: @escaping @Sendable (String?, String?) -> Void)
}
