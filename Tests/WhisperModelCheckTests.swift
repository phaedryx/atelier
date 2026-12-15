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

    private func touch(_ url: URL, contents: String = "{}") throws {
        try mkdir(url.deletingLastPathComponent())
        XCTAssertTrue(fm.createFile(atPath: url.path, contents: Data(contents.utf8)))
    }

    /// A loadable tokenizer: WhisperKit needs `tokenizer.json` and
    /// `tokenizer_config.json` side by side, or it falls back to the Hub.
    private func addTokenizer(in directory: URL) throws {
        try touch(directory.appendingPathComponent("tokenizer.json"))
        try touch(directory.appendingPathComponent("tokenizer_config.json"))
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

    /// `…/huggingface/models/argmaxinc/whisperkit-coreml/<name>`, with the
    /// tokenizer where WhisperKit's Hub layout puts it for `tokenizerRepo`.
    private func defaultLayout(
        name: String = "openai_whisper-tiny",
        tokenizerRepo: String? = "openai/whisper-tiny",
        componentsExt: String = "mlmodelc",
        except: String? = nil
    ) throws -> Layout {
        let hf = root.appendingPathComponent("huggingface")
        let model = hf.appendingPathComponent("models/argmaxinc/whisperkit-coreml/\(name)")
        try mkdir(model)
        try addComponents(model, ext: componentsExt, except: except)
        if let tokenizerRepo {
            try addTokenizer(in: hf.appendingPathComponent("models/\(tokenizerRepo)"))
        }
        return Layout(hfBase: hf, model: model)
    }

    private func accepts(_ l: Layout, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(
            Whisper.ModelCheck.evaluate(modelDirectory: l.model),
            .success(.init(modelPath: l.model.path, tokenizerFolder: l.hfBase.path)),
            file: file,
            line: line
        )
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
            try addTokenizer(in: sub.appendingPathComponent("huggingface/models/openai/whisper-tiny"))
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
        let l = try defaultLayout(tokenizerRepo: nil)
        try addTokenizer(in: l.model)
        XCTAssertEqual(
            Whisper.ModelCheck.evaluate(modelDirectory: l.model),
            .success(.init(modelPath: l.model.path, tokenizerFolder: l.hfBase.path))
        )
    }

    func testTokenizerUnderModelDirectoryVariantPathIsAccepted() throws {
        let l = try defaultLayout(tokenizerRepo: nil)
        try addTokenizer(in: l.model.appendingPathComponent("models/openai/whisper-tiny"))
        XCTAssertEqual(
            Whisper.ModelCheck.evaluate(modelDirectory: l.model),
            .success(.init(modelPath: l.model.path, tokenizerFolder: l.hfBase.path))
        )
    }

    /// With tokenizers both in the model directory and under its Hub layout,
    /// the check picks the model directory's. WhisperKit must search in the
    /// same order, which it does only when handed the huggingface base: handed
    /// the model directory, it would load the broken one first.
    func testTokenizerFolderKeepsWhisperKitSearchOrderWhenModelDirectoryHasTwo() throws {
        let l = try defaultLayout(tokenizerRepo: nil)
        try addTokenizer(in: l.model)
        let nested = l.model.appendingPathComponent("models/openai/whisper-tiny")
        try addTokenizer(in: nested)
        try Data("not json".utf8).write(to: nested.appendingPathComponent("tokenizer.json"))
        XCTAssertEqual(
            Whisper.ModelCheck.evaluate(modelDirectory: l.model),
            .success(.init(modelPath: l.model.path, tokenizerFolder: l.hfBase.path))
        )
    }

    func testTokenizerDirectlyInHuggingfaceBaseIsAccepted() throws {
        let l = try defaultLayout(tokenizerRepo: nil)
        try addTokenizer(in: l.hfBase)
        XCTAssertEqual(
            Whisper.ModelCheck.evaluate(modelDirectory: l.model),
            .success(.init(modelPath: l.model.path, tokenizerFolder: l.hfBase.path))
        )
    }

    // MARK: - A model outside the huggingface layout

    /// `~/models/<name>`: no huggingface base four levels up, so the model
    /// directory itself is the tokenizer folder — never `/Users` or `/`.
    func testNonHuggingfaceLayoutUsesTheModelDirectoryAsTokenizerFolder() throws {
        let model = root.appendingPathComponent("models/openai_whisper-tiny")
        try mkdir(model)
        try addComponents(model)
        try addTokenizer(in: model)
        XCTAssertEqual(
            Whisper.ModelCheck.evaluate(modelDirectory: model),
            .success(.init(modelPath: model.path, tokenizerFolder: model.path))
        )
    }

    func testNonHuggingfaceLayoutAcceptsTheHubLayoutUnderTheModel() throws {
        let model = root.appendingPathComponent("models/openai_whisper-tiny")
        try mkdir(model)
        try addComponents(model)
        try addTokenizer(in: model.appendingPathComponent("models/openai/whisper-tiny"))
        XCTAssertEqual(
            Whisper.ModelCheck.evaluate(modelDirectory: model),
            .success(.init(modelPath: model.path, tokenizerFolder: model.path))
        )
    }

    /// Handed the model directory as its tokenizer folder, WhisperKit looks
    /// under `<model>/models/<repo>` before `<model>`, and does not look further
    /// when the first one fails to load — so the check must judge that one.
    func testNonHuggingfaceLayoutSearchesTheHubLayoutUnderTheModelFirst() throws {
        let model = root.appendingPathComponent("models/openai_whisper-tiny")
        try mkdir(model)
        try addComponents(model)
        try addTokenizer(in: model)
        let nested = model.appendingPathComponent("models/openai/whisper-tiny")
        try addTokenizer(in: nested)
        try Data("not json".utf8).write(to: nested.appendingPathComponent("tokenizer.json"))
        XCTAssertEqual(Whisper.ModelCheck.evaluate(modelDirectory: model), .failure(.tokenizerUnreadable))
    }

    /// A short path has no fourth ancestor to speak of; it must not reach `/`.
    func testShallowModelPathNeverSearchesTheFilesystemRoot() throws {
        let model = root.appendingPathComponent("m")
        try mkdir(model)
        try addComponents(model)
        try addTokenizer(in: model)
        guard case let .success(resolved) = Whisper.ModelCheck.evaluate(modelDirectory: model) else {
            return XCTFail("expected the tokenizer in the model directory to be found")
        }
        XCTAssertEqual(resolved.tokenizerFolder, model.path)
    }

    func testMissingTokenizerFails() throws {
        let l = try defaultLayout(tokenizerRepo: nil)
        XCTAssertEqual(Whisper.ModelCheck.evaluate(modelDirectory: l.model), .failure(.tokenizerNotFound))
    }

    // MARK: - Which tokenizer WhisperKit will look for

    /// WhisperKit names the tokenizer from the model's dimensions, not its
    /// directory: a turbo model is large-v3 and uses large-v3's tokenizer.
    func testTurboModelUsesLargeV3Tokenizer() throws {
        try accepts(defaultLayout(name: "openai_whisper-large-v3-v20240930_turbo", tokenizerRepo: "openai/whisper-large-v3"))
    }

    func testSizeSuffixedModelUsesItsBaseVariantTokenizer() throws {
        try accepts(defaultLayout(name: "openai_whisper-large-v3_947MB", tokenizerRepo: "openai/whisper-large-v3"))
    }

    func testDistilLargeV3UsesLargeV3Tokenizer() throws {
        try accepts(defaultLayout(name: "distil-whisper_distil-large-v3_turbo", tokenizerRepo: "openai/whisper-large-v3"))
    }

    /// Large v1 and v2 share a vocabulary and an encoder width, so WhisperKit
    /// reads both as large-v2.
    func testLargeV2UsesLargeV2Tokenizer() throws {
        try accepts(defaultLayout(name: "openai_whisper-large-v2_turbo_955MB", tokenizerRepo: "openai/whisper-large-v2"))
    }

    func testEnglishOnlyModelUsesEnglishTokenizer() throws {
        try accepts(defaultLayout(name: "openai_whisper-tiny.en", tokenizerRepo: "openai/whisper-tiny.en"))
    }

    func testEnglishOnlyModelDoesNotUseMultilingualTokenizer() throws {
        let l = try defaultLayout(name: "openai_whisper-base.en", tokenizerRepo: "openai/whisper-base")
        XCTAssertEqual(Whisper.ModelCheck.evaluate(modelDirectory: l.model), .failure(.tokenizerNotFound))
    }

    /// When the compiled model carries its shapes, they decide, exactly as
    /// WhisperKit's `detectVariant` does — whatever the directory is called.
    func testModelMetadataDimensionsWinOverTheName() throws {
        let l = try defaultLayout(name: "my-renamed-model", tokenizerRepo: "openai/whisper-small.en")
        try touch(
            l.model.appendingPathComponent("TextDecoder.mlmodelc/metadata.json"),
            contents: #"[{"outputSchema":[{"name":"logits","shape":"[1, 1, 51864]"}]}]"#
        )
        try touch(
            l.model.appendingPathComponent("AudioEncoder.mlmodelc/metadata.json"),
            contents: #"[{"outputSchema":[{"name":"encoder_output_embeds","shape":"[1, 768, 1, 1500]"}]}]"#
        )
        accepts(l)
    }

    /// Candidates are tried in WhisperKit's order: the Hub layout under the
    /// tokenizer folder first, then that folder, then the model directory.
    func testFirstCandidateWinsWhenTwoHoldATokenizer() throws {
        let l = try defaultLayout()
        try addTokenizer(in: l.model)
        accepts(l)
    }

    // MARK: - The tokenizer must load, not just exist

    /// WhisperKit falls back to a Hub download when the local tokenizer fails
    /// to load, so an unreadable one must fail the check.
    func testEmptyTokenizerJSONFails() throws {
        let l = try defaultLayout()
        try touch(l.hfBase.appendingPathComponent("models/openai/whisper-tiny/tokenizer.json"), contents: "")
        XCTAssertEqual(Whisper.ModelCheck.evaluate(modelDirectory: l.model), .failure(.tokenizerUnreadable))
    }

    func testCorruptTokenizerJSONFails() throws {
        let l = try defaultLayout()
        try touch(l.hfBase.appendingPathComponent("models/openai/whisper-tiny/tokenizer.json"), contents: "{\"model\":")
        XCTAssertEqual(Whisper.ModelCheck.evaluate(modelDirectory: l.model), .failure(.tokenizerUnreadable))
    }

    func testMissingTokenizerConfigFails() throws {
        let l = try defaultLayout()
        try fm.removeItem(at: l.hfBase.appendingPathComponent("models/openai/whisper-tiny/tokenizer_config.json"))
        XCTAssertEqual(Whisper.ModelCheck.evaluate(modelDirectory: l.model), .failure(.tokenizerUnreadable))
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
        XCTAssertFalse(Whisper.ModelCheck.Failure.tokenizerUnreadable.message.isEmpty)
    }

    // MARK: - The cache

    /// Counts reads of tokenizer.json, the multi-megabyte file a hold would
    /// otherwise parse on the main thread every time.
    private final class CountingFileManager: FileManager {
        var tokenizerReads = 0

        override func contents(atPath path: String) -> Data? {
            if path.hasSuffix("/tokenizer.json") {
                tokenizerReads += 1
            }
            return super.contents(atPath: path)
        }
    }

    func testCacheDoesNotReparseAnUnchangedTokenizer() throws {
        let l = try defaultLayout()
        let fm = CountingFileManager()
        let cache = Whisper.ModelCheck.Cache()
        let expected = Whisper.ModelCheck.evaluate(modelDirectory: l.model)
        XCTAssertEqual(cache.evaluate(modelDirectory: l.model, fileManager: fm), expected)
        XCTAssertEqual(cache.evaluate(modelDirectory: l.model, fileManager: fm), expected)
        XCTAssertEqual(fm.tokenizerReads, 1, "the second check reuses the first verdict")
    }

    func testCacheRechecksWhenTheTokenizerChanges() throws {
        let l = try defaultLayout()
        let fm = CountingFileManager()
        let cache = Whisper.ModelCheck.Cache()
        _ = cache.evaluate(modelDirectory: l.model, fileManager: fm)
        try touch(l.hfBase.appendingPathComponent("models/openai/whisper-tiny/tokenizer.json"), contents: "{\"model\":")
        XCTAssertEqual(cache.evaluate(modelDirectory: l.model, fileManager: fm), .failure(.tokenizerUnreadable))
        XCTAssertEqual(fm.tokenizerReads, 2)
    }

    /// A tokenizer appearing earlier in WhisperKit's search order changes
    /// which one loads, so its absence is part of what the verdict rests on.
    func testCacheRechecksWhenAnEarlierCandidateAppears() throws {
        // Outside the model directory, so its own modification date does not move.
        let l = try defaultLayout(tokenizerRepo: nil)
        try addTokenizer(in: l.model)
        let cache = Whisper.ModelCheck.Cache()
        XCTAssertEqual(cache.evaluate(modelDirectory: l.model), .success(.init(modelPath: l.model.path, tokenizerFolder: l.hfBase.path)))
        try touch(l.hfBase.appendingPathComponent("models/openai/whisper-tiny/tokenizer.json"), contents: "")
        XCTAssertEqual(cache.evaluate(modelDirectory: l.model), .failure(.tokenizerUnreadable))
    }

    func testCacheRechecksWhenAComponentGoes() throws {
        let l = try defaultLayout()
        let cache = Whisper.ModelCheck.Cache()
        _ = cache.evaluate(modelDirectory: l.model)
        try fm.removeItem(at: l.model.appendingPathComponent("AudioEncoder.mlmodelc"))
        XCTAssertEqual(cache.evaluate(modelDirectory: l.model), .failure(.missingComponent("AudioEncoder")))
    }

    /// A link's own date and size do not move when what it points at
    /// changes, so the fingerprint must be taken through it.
    func testCacheRechecksWhenASymlinkedTokenizerTargetChanges() throws {
        let l = try defaultLayout(tokenizerRepo: nil)
        let real = root.appendingPathComponent("elsewhere/tokenizer.json")
        try touch(real)
        let tokenizerDir = l.hfBase.appendingPathComponent("models/openai/whisper-tiny")
        try mkdir(tokenizerDir)
        try touch(tokenizerDir.appendingPathComponent("tokenizer_config.json"))
        try fm.createSymbolicLink(at: tokenizerDir.appendingPathComponent("tokenizer.json"), withDestinationURL: real)
        let cache = Whisper.ModelCheck.Cache()
        XCTAssertEqual(cache.evaluate(modelDirectory: l.model), .success(.init(modelPath: l.model.path, tokenizerFolder: l.hfBase.path)))
        try Data("{\"model\":".utf8).write(to: real)
        XCTAssertEqual(cache.evaluate(modelDirectory: l.model), .failure(.tokenizerUnreadable))
    }

    /// A model directory that is itself a link, pointed somewhere else.
    func testCacheRechecksWhenASymlinkedModelDirectoryIsRetargeted() throws {
        let good = try defaultLayout()
        let broken = root.appendingPathComponent("broken-model")
        try mkdir(broken)
        try addComponents(broken, except: "TextDecoder")
        let link = good.hfBase.appendingPathComponent("models/argmaxinc/whisperkit-coreml/openai_whisper-tiny-link")
        try fm.createSymbolicLink(at: link, withDestinationURL: good.model)
        let cache = Whisper.ModelCheck.Cache()
        guard case .success = cache.evaluate(modelDirectory: link) else {
            return XCTFail("the link to a good model passes")
        }
        // Retarget in place: swap a second link over the first, so the path
        // the cache keys on is unchanged.
        let staging = good.hfBase.appendingPathComponent("models/argmaxinc/whisperkit-coreml/staging")
        try fm.createSymbolicLink(at: staging, withDestinationURL: broken)
        XCTAssertEqual(rename(staging.path, link.path), 0)
        XCTAssertEqual(cache.evaluate(modelDirectory: link), .failure(.missingComponent("TextDecoder")))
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
