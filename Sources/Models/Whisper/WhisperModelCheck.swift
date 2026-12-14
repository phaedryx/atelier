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
            /// A tokenizer was found but would not load, which WhisperKit
            /// answers with a Hub download rather than an error.
            case tokenizerUnreadable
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

            let repo = tokenizerRepo(for: modelDirectory, fileManager: fileManager)
            let tokenizerFolder = huggingfaceBase(of: modelDirectory) ?? modelDirectory

            // WhisperKit's search order (`ModelUtilities.loadTokenizer`): the Hub
            // layout under the tokenizer folder, that folder itself, then the model
            // directory and the Hub layout under it. It takes the first that has a
            // tokenizer.json and does not look further if that one fails to load.
            // In the huggingface layout the base is the tokenizer folder, so the
            // order is base/models/<repo>, base, model, model/models/<repo>.
            // Anywhere else the model directory is, and the same rule collapses
            // to model/models/<repo>, then model: the Hub layout comes first.
            var candidates: [URL] = []
            for candidate in [
                tokenizerFolder.appendingPathComponent("models/\(repo)"),
                tokenizerFolder,
                modelDirectory,
                modelDirectory.appendingPathComponent("models/\(repo)"),
            ] where !candidates.contains(candidate) {
                candidates.append(candidate)
            }
            guard let hit = candidates.first(where: {
                fileManager.fileExists(atPath: $0.appendingPathComponent("tokenizer.json").path)
            }) else {
                return .failure(.tokenizerNotFound)
            }
            // A tokenizer that fails to load sends WhisperKit to the Hub, so it
            // must parse here. tokenizer_config.json is required by the same load.
            guard ["tokenizer.json", "tokenizer_config.json"].allSatisfy({
                isJSONObject(at: hit.appendingPathComponent($0), fileManager: fileManager)
            }) else {
                return .failure(.tokenizerUnreadable)
            }
            return .success(Resolved(modelPath: modelDirectory.path, tokenizerFolder: tokenizerFolder.path))
        }

        /// `…/huggingface/models/<org>/<repo>/<model>` has its huggingface base
        /// four levels up. Only a path that really has that shape gets it: any
        /// other model would otherwise hand WhisperKit `/Users` or `/` as the
        /// tokenizer folder.
        static func huggingfaceBase(of modelDirectory: URL) -> URL? {
            let models = modelDirectory.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let base = models.deletingLastPathComponent()
            guard models.lastPathComponent == "models", base.lastPathComponent == "huggingface" else { return nil }
            return base
        }

        private static func isJSONObject(at url: URL, fileManager: FileManager) -> Bool {
            guard let data = fileManager.contents(atPath: url.path),
                  let object = try? JSONSerialization.jsonObject(with: data)
            else { return false }
            return object is [String: Any]
        }

        // MARK: - Which tokenizer WhisperKit looks for

        /// The Hub repo id of the tokenizer WhisperKit will load for this model,
        /// e.g. `openai/whisper-large-v3`.
        ///
        /// WhisperKit ignores the directory name: `loadTokenizerIfNeeded` reads
        /// the decoder's vocabulary size and the encoder's width, maps them to a
        /// variant (`ModelUtilities.detectVariant`) and the variant to a repo
        /// (`tokenizerNameForVariant`). This mirrors both. The dimensions come
        /// from the compiled models' `metadata.json` when present; an
        /// `.mlpackage` has none, so the name is read for the same two facts —
        /// size and English-only — instead.
        static func tokenizerRepo(for modelDirectory: URL, fileManager: FileManager = .default) -> String {
            let variant = metadataVariant(modelDirectory, fileManager: fileManager)
                ?? nameVariant(modelDirectory.lastPathComponent)
            return "openai/whisper-\(variant)"
        }

        /// `detectVariant(logitsDim:encoderDim:)`, returning the repo suffix.
        static func variant(logitsDim: Int, encoderDim: Int) -> String {
            switch logitsDim {
            case 51865:
                switch encoderDim {
                case 384: "tiny"
                case 512: "base"
                case 768: "small"
                case 1024: "medium"
                case 1280: "large-v2" // v1 too
                default: "base"
                }
            case 51864:
                switch encoderDim {
                case 384: "tiny.en"
                case 512: "base.en"
                case 768: "small.en"
                case 1024: "medium.en"
                default: "base.en"
                }
            case 51866:
                "large-v3"
            default:
                "base"
            }
        }

        /// The same facts read from a name such as
        /// `openai_whisper-large-v3-v20240930_turbo_632MB` or
        /// `distil-whisper_distil-large-v3`: every large-v3 derivative
        /// (turbo, distil, dated) shares large-v3's vocabulary, and v1 and v2
        /// are one variant to WhisperKit. A name that says nothing gets
        /// WhisperKit's own default, base.
        static func nameVariant(_ name: String) -> String {
            let name = name.lowercased()
            if name.contains("large-v3") {
                return "large-v3"
            }
            if name.contains("large") {
                return "large-v2"
            }
            let english = name.contains(".en")
            for size in ["medium", "small", "base", "tiny"] where name.contains(size) {
                return english ? "\(size).en" : size
            }
            return english ? "base.en" : "base"
        }

        private static func metadataVariant(_ modelDirectory: URL, fileManager: FileManager) -> String? {
            guard let logits = outputDimension(
                modelDirectory.appendingPathComponent("TextDecoder.mlmodelc/metadata.json"),
                named: "logits", position: 2, fileManager: fileManager
            ), let embed = outputDimension(
                modelDirectory.appendingPathComponent("AudioEncoder.mlmodelc/metadata.json"),
                named: "encoder_output_embeds", position: 1, fileManager: fileManager
            ) else { return nil }
            return variant(logitsDim: logits, encoderDim: embed)
        }

        /// One dimension of a named output in a compiled model's metadata.json,
        /// whose shape is a string such as `"[1, 1, 51865]"`.
        private static func outputDimension(_ url: URL, named name: String, position: Int, fileManager: FileManager) -> Int? {
            guard let data = fileManager.contents(atPath: url.path),
                  let models = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]],
                  let outputs = models.first?["outputSchema"] as? [[String: Any]],
                  let shape = outputs.first(where: { $0["name"] as? String == name })?["shape"] as? String
            else { return nil }
            let dims = shape
                .trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
                .split(separator: ",")
                .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            return dims.indices.contains(position) ? dims[position] : nil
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
        case .tokenizerUnreadable:
            NSLocalizedString("The tokenizer for this model is unreadable or incomplete.", comment: "Whisper model check failure")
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
