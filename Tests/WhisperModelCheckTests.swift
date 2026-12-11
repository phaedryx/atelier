// ABOUTME: Tests for Whisper.ModelCheck, which validates a user-chosen model directory offline.
// ABOUTME: Covers the component set, both model formats, and where the tokenizer may live.

@testable import Atelier
import XCTest

final class WhisperModelCheckTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("WhisperModelCheckTests-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    private func mkdir(_ url: URL) throws {
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private func touch(_ url: URL) throws {
        try mkdir(url.deletingLastPathComponent())
        XCTAssertTrue(fm.createFile(atPath: url.path, contents: Data("{}".utf8)))
    }

    private func addComponents(_ model: URL, ext: String = "mlmodelc", except: String? = nil) throws {
        for name in ["MelSpectrogram", "AudioEncoder", "TextDecoder"] where name != except {
            try mkdir(model.appendingPathComponent("\(name).\(ext)"))
        }
    }

    private struct Layout {
        let hfBase: URL
        let model: URL
    }

    /// `…/huggingface/models/argmaxinc/whisperkit-coreml/openai_whisper-tiny`
    private func defaultLayout(tokenizer: Bool = true, componentsExt: String = "mlmodelc", except: String? = nil) throws -> Layout {
        let hf = root.appendingPathComponent("huggingface")
        let model = hf.appendingPathComponent("models/argmaxinc/whisperkit-coreml/openai_whisper-tiny")
        try mkdir(model)
        try addComponents(model, ext: componentsExt, except: except)
        if tokenizer {
            try touch(hf.appendingPathComponent("models/openai/whisper-tiny/tokenizer.json"))
        }
        return Layout(hfBase: hf, model: model)
    }

    func testAcceptsDefaultLayoutAndResolvesHuggingfaceBase() throws {
        let l = try defaultLayout()
        XCTAssertEqual(
            Whisper.ModelCheck.evaluate(modelDirectory: l.model),
            .success(.init(modelPath: l.model.path, tokenizerFolder: l.hfBase.path))
        )
    }

    func testMissingEachComponentFailsNamingIt() throws {
        for name in ["MelSpectrogram", "AudioEncoder", "TextDecoder"] {
            let sub = root.appendingPathComponent("case-\(name)")
            let model = sub.appendingPathComponent("huggingface/models/argmaxinc/whisperkit-coreml/openai_whisper-tiny")
            try mkdir(model)
            try addComponents(model, except: name)
            try touch(sub.appendingPathComponent("huggingface/models/openai/whisper-tiny/tokenizer.json"))
            XCTAssertEqual(
                Whisper.ModelCheck.evaluate(modelDirectory: model),
                .failure(.missingComponent(name)),
                name
            )
        }
    }

    func testMlpackageIsAccepted() throws {
        let l = try defaultLayout(componentsExt: "mlpackage")
        XCTAssertEqual(
            Whisper.ModelCheck.evaluate(modelDirectory: l.model),
            .success(.init(modelPath: l.model.path, tokenizerFolder: l.hfBase.path))
        )
    }

    func testTokenizerInsideModelDirectoryIsAccepted() throws {
        let l = try defaultLayout(tokenizer: false)
        try touch(l.model.appendingPathComponent("tokenizer.json"))
        XCTAssertEqual(
            Whisper.ModelCheck.evaluate(modelDirectory: l.model),
            .success(.init(modelPath: l.model.path, tokenizerFolder: l.model.path))
        )
    }

    func testTokenizerUnderModelDirectoryVariantPathIsAccepted() throws {
        let l = try defaultLayout(tokenizer: false)
        try touch(l.model.appendingPathComponent("models/openai/whisper-tiny/tokenizer.json"))
        XCTAssertEqual(
            Whisper.ModelCheck.evaluate(modelDirectory: l.model),
            .success(.init(modelPath: l.model.path, tokenizerFolder: l.model.path))
        )
    }

    func testTokenizerDirectlyInHuggingfaceBaseIsAccepted() throws {
        let l = try defaultLayout(tokenizer: false)
        try touch(l.hfBase.appendingPathComponent("tokenizer.json"))
        XCTAssertEqual(
            Whisper.ModelCheck.evaluate(modelDirectory: l.model),
            .success(.init(modelPath: l.model.path, tokenizerFolder: l.hfBase.path))
        )
    }

    func testMissingTokenizerFails() throws {
        let l = try defaultLayout(tokenizer: false)
        XCTAssertEqual(Whisper.ModelCheck.evaluate(modelDirectory: l.model), .failure(.tokenizerNotFound))
    }

    func testFileInsteadOfDirectoryFails() throws {
        let file = root.appendingPathComponent("not-a-dir")
        try touch(file)
        XCTAssertEqual(Whisper.ModelCheck.evaluate(modelDirectory: file), .failure(.notADirectory))
    }

    func testMissingPathFails() {
        let gone = root.appendingPathComponent("gone")
        XCTAssertEqual(Whisper.ModelCheck.evaluate(modelDirectory: gone), .failure(.notADirectory))
    }

    func testFailureMessagesAreHumanReadable() {
        XCTAssertEqual(Whisper.ModelCheck.Failure.missingComponent("AudioEncoder").message, "No AudioEncoder in this directory.")
        XCTAssertFalse(Whisper.ModelCheck.Failure.notADirectory.message.isEmpty)
        XCTAssertFalse(Whisper.ModelCheck.Failure.tokenizerNotFound.message.isEmpty)
    }

    // MARK: - Status (the Settings caption and whether Enable is allowed)

    func testUnsetPathIsUnsetAndDisallowsEnabling() {
        let status = Whisper.ModelCheck.Status(path: "")
        XCTAssertEqual(status, .unset, "no model chosen yet is not an error")
        XCTAssertFalse(status.allowsEnabling)
    }

    func testValidModelIsFoundAndAllowsEnabling() throws {
        let l = try defaultLayout()
        let status = Whisper.ModelCheck.Status(path: l.model.path)
        XCTAssertEqual(status, .found)
        XCTAssertTrue(status.allowsEnabling)
    }

    func testBrokenModelCarriesTheFailureMessageAndDisallowsEnabling() throws {
        let l = try defaultLayout(except: "MelSpectrogram")
        let status = Whisper.ModelCheck.Status(path: l.model.path)
        XCTAssertEqual(status, .failed("No MelSpectrogram in this directory."))
        XCTAssertFalse(status.allowsEnabling)
    }

    func testStalePathFails() {
        let status = Whisper.ModelCheck.Status(path: root.appendingPathComponent("gone").path)
        XCTAssertEqual(status, .failed(Whisper.ModelCheck.Failure.notADirectory.message))
    }
}
