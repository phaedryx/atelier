// ABOUTME: Validates a user-chosen WhisperKit model directory offline and locates its tokenizer.
// ABOUTME: WhisperKit is never allowed to download, so everything it needs must already be on disk.

import Foundation

extension Whisper {
    enum ModelCheck {
        struct Resolved: Equatable {
            let modelPath: String
            let tokenizerFolder: String
        }

        enum Failure: Error, Equatable {
            case notADirectory
            case missingComponent(String)
            case tokenizerNotFound
        }

        static let components = ["MelSpectrogram", "AudioEncoder", "TextDecoder"]

        static func evaluate(modelDirectory: URL, fileManager: FileManager = .default) -> Result<Resolved, Failure> {
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: modelDirectory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                return .failure(.notADirectory)
            }

            for name in components {
                let present = ["mlmodelc", "mlpackage"].contains {
                    fileManager.fileExists(atPath: modelDirectory.appendingPathComponent("\(name).\($0)").path)
                }
                if !present {
                    return .failure(.missingComponent(name))
                }
            }

            let dirName = modelDirectory.lastPathComponent
            let variant = dirName.hasPrefix("openai_") ? String(dirName.dropFirst("openai_".count)) : dirName
            // …/huggingface/models/<org>/<repo>/<model>: the 4th ancestor is the huggingface base.
            var base = modelDirectory
            for _ in 0 ..< 4 {
                base = base.deletingLastPathComponent()
            }

            let candidates: [(file: URL, folder: URL)] = [
                (base.appendingPathComponent("models/openai/\(variant)/tokenizer.json"), base),
                (base.appendingPathComponent("tokenizer.json"), base),
                (modelDirectory.appendingPathComponent("tokenizer.json"), modelDirectory),
                (modelDirectory.appendingPathComponent("models/openai/\(variant)/tokenizer.json"), modelDirectory),
            ]
            guard let hit = candidates.first(where: { fileManager.fileExists(atPath: $0.file.path) }) else {
                return .failure(.tokenizerNotFound)
            }
            return .success(Resolved(modelPath: modelDirectory.path, tokenizerFolder: hit.folder.path))
        }
    }
}

extension Whisper.ModelCheck.Failure {
    var message: String {
        switch self {
        case .notADirectory:
            NSLocalizedString("Not a directory.", comment: "Whisper model check failure")
        case let .missingComponent(name):
            String(format: NSLocalizedString("No %@ in this directory.", comment: "Whisper model check failure; the argument is a model component name"), name)
        case .tokenizerNotFound:
            NSLocalizedString("No tokenizer.json found for this model.", comment: "Whisper model check failure")
        }
    }
}

extension Whisper.ModelCheck {
    /// What Settings shows under the Model row, and whether Enable is allowed.
    enum Status: Equatable {
        /// No directory chosen yet: not an error, so no orange caption.
        case unset
        case found
        case failed(String)

        /// Runs the full check, so a stored path that has gone stale since
        /// it was chosen reads as failed rather than as found.
        init(path: String, fileManager: FileManager = .default) {
            guard !path.isEmpty else {
                self = .unset
                return
            }
            switch Whisper.ModelCheck.evaluate(modelDirectory: URL(fileURLWithPath: path), fileManager: fileManager) {
            case .success: self = .found
            case let .failure(failure): self = .failed(failure.message)
            }
        }

        var allowsEnabling: Bool {
            self == .found
        }
    }
}
