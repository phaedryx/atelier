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

    private var kit: WhisperKit?
    private var loadedModelPath: String?

    /// Tail of the serial chain. An actor only serializes up to the first `await`, so
    /// without this two prepares would both load, and a stale partial transcribe could
    /// overlap the final one on the same WhisperKit.
    private var tail: Task<Void, Never> = Task {}

    private func serialized<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let previous = tail
        let task = Task {
            await previous.value
            return try await work()
        }
        tail = Task { _ = try? await task.value }
        return try await task.value
    }

    func prepare(modelPath: String, tokenizerFolder: String) async throws {
        try await serialized { try await self.load(modelPath: modelPath, tokenizerFolder: tokenizerFolder) }
    }

    func transcribe(_ samples: [Float]) async throws -> String {
        try await serialized { try await self.run(samples) }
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
