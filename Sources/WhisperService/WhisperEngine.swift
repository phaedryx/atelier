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

    func prepare(modelPath: String, tokenizerFolder: String) async throws {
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

    func transcribe(_ samples: [Float]) async throws -> String {
        guard let kit else { throw EngineError.notPrepared }
        let results = try await kit.transcribe(audioArray: samples)
        return results.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
