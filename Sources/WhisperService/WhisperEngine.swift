// ABOUTME: Holds one WhisperKit instance for the AtelierWhisper service.
// ABOUTME: Stateless per utterance: the app sends the whole buffer each time.

import Foundation
import WhisperKit

actor WhisperEngine {
    enum EngineError: LocalizedError {
        case notPrepared

        var errorDescription: String? {
            switch self {
            case .notPrepared: "The speech model is not loaded."
            }
        }
    }

    /// One per process, not per connection: a second connection — the app
    /// reconnecting after an interruption — must reuse the loaded model, not
    /// load another copy beside it.
    static let shared = WhisperEngine()

    private var kit: WhisperKit?
    private var loadedModelPath: String?
    private let queue = WhisperWorkQueue()

    func prepare(modelPath: String, tokenizerFolder: String) async throws {
        try await queue.run(.load) { try await self.load(modelPath: modelPath, tokenizerFolder: tokenizerFolder) }
    }

    func transcribe(_ samples: [Float], partial: Bool) async throws -> String {
        try await queue.run(partial ? .partial : .final) { try await self.run(samples) }
    }

    /// Outside the chain, as a final's preemption is: it is how a partial
    /// still running for a closed session gets out of the next load's way.
    func cancelPartials() async {
        await queue.cancelPartials()
    }

    private func load(modelPath: String, tokenizerFolder: String) async throws {
        if kit != nil, loadedModelPath == modelPath {
            return
        }
        let config = WhisperKitConfig(
            modelFolder: modelPath,
            tokenizerFolder: URL(fileURLWithPath: tokenizerFolder),
            verbose: false,
            prewarm: false,
            load: true,
            download: false
        )
        kit = try await WhisperKit(config)
        loadedModelPath = modelPath
    }

    private func run(_ samples: [Float]) async throws -> String {
        guard let kit else { throw EngineError.notPrepared }
        let results = try await kit.transcribe(audioArray: samples)
        return results.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
