// ABOUTME: Tests for Whisper.SpeechGatedTranscriber: audio with no voice never reaches WhisperKit.
// ABOUTME: Large Whisper models write "Thank you." for silence; the gate answers "" instead of asking them.

@testable import Atelier
import AVFoundation
import XCTest

private final class FakeDetector: WhisperSpeechDetecting, @unchecked Sendable {
    private let lock = NSLock()
    private var _confidence: Float
    private var _calls = 0

    init(confidence: Float) {
        _confidence = confidence
    }

    var calls: Int {
        lock.withLock { _calls }
    }

    func speechConfidence(in _: [Float]) async -> Float {
        lock.withLock {
            _calls += 1
            return _confidence
        }
    }
}

private final class RecordingTranscriber: WhisperTranscribing, @unchecked Sendable {
    private let lock = NSLock()
    private var _transcribed: [Bool] = []
    private var _prepared: [String] = []
    private var _cancels = 0

    var transcribed: [Bool] {
        lock.withLock { _transcribed }
    }

    var prepared: [String] {
        lock.withLock { _prepared }
    }

    var cancels: Int {
        lock.withLock { _cancels }
    }

    func prepare(modelPath: String, tokenizerFolder _: String) async throws {
        lock.withLock { _prepared.append(modelPath) }
    }

    func transcribe(_: [Float], partial: Bool) async throws -> String {
        lock.withLock { _transcribed.append(partial) }
        return "Thank you."
    }

    func cancelPartials() {
        lock.withLock { _cancels += 1 }
    }
}

final class WhisperSpeechGateTests: XCTestCase {
    private let samples = [Float](repeating: 0.001, count: 16000)

    func testNoSpeechNeverReachesTheModel() async throws {
        let inner = RecordingTranscriber()
        let gate = Whisper.SpeechGatedTranscriber(inner: inner, detector: FakeDetector(confidence: 0.01), threshold: 0.5)
        let partial = try await gate.transcribe(samples, partial: true)
        let final = try await gate.transcribe(samples, partial: false)
        XCTAssertEqual(partial, "")
        XCTAssertEqual(final, "")
        XCTAssertEqual(inner.transcribed, [], "WhisperKit is never asked about a clip with no voice")
    }

    func testSpeechIsTranscribed() async throws {
        let inner = RecordingTranscriber()
        let gate = Whisper.SpeechGatedTranscriber(inner: inner, detector: FakeDetector(confidence: 0.9), threshold: 0.5)
        let final = try await gate.transcribe(samples, partial: false)
        XCTAssertEqual(final, "Thank you.")
        XCTAssertEqual(inner.transcribed, [false])
    }

    /// At the threshold counts as speech: the cut-off is the lowest
    /// confidence measured for quiet speech, so equal must pass.
    func testConfidenceAtTheThresholdIsSpeech() async throws {
        let inner = RecordingTranscriber()
        let gate = Whisper.SpeechGatedTranscriber(inner: inner, detector: FakeDetector(confidence: 0.5), threshold: 0.5)
        _ = try await gate.transcribe(samples, partial: true)
        XCTAssertEqual(inner.transcribed, [true])
    }

    func testEmptyAudioIsNotClassified() async throws {
        let detector = FakeDetector(confidence: 0.9)
        let inner = RecordingTranscriber()
        let gate = Whisper.SpeechGatedTranscriber(inner: inner, detector: detector, threshold: 0.5)
        let final = try await gate.transcribe([], partial: false)
        XCTAssertEqual(final, "")
        XCTAssertEqual(detector.calls, 0)
        XCTAssertEqual(inner.transcribed, [])
    }

    func testPrepareAndCancelPassThrough() async throws {
        let inner = RecordingTranscriber()
        let gate = Whisper.SpeechGatedTranscriber(inner: inner, detector: FakeDetector(confidence: 0), threshold: 0.5)
        try await gate.prepare(modelPath: "/m", tokenizerFolder: "/t")
        gate.cancelPartials()
        XCTAssertEqual(inner.prepared, ["/m"])
        XCTAssertEqual(inner.cancels, 1)
    }

    /// The real classifier, on real silence: two seconds of a quiet room's
    /// noise floor must not read as speech.
    func testSoundAnalysisDetectorHearsNoSpeechInSilence() async {
        let silence = (0 ..< 32000).map { _ in Float.random(in: -0.001 ... 0.001) }
        let confidence = await Whisper.SoundAnalysisSpeechDetector().speechConfidence(in: silence)
        XCTAssertLessThan(confidence, Whisper.SpeechGatedTranscriber.defaultThreshold)
    }

    /// A clip shorter than the classifier's one-second window is padded, not
    /// skipped: a quick "yes" is still classified.
    func testSoundAnalysisDetectorClassifiesAShortClip() async {
        let confidence = await Whisper.SoundAnalysisSpeechDetector().speechConfidence(in: [Float](repeating: 0, count: 4000))
        XCTAssertGreaterThanOrEqual(confidence, 0)
        XCTAssertLessThan(confidence, Whisper.SpeechGatedTranscriber.defaultThreshold)
    }

    /// Real speech, synthesized with `say` at the app's 16 kHz, must read as
    /// speech — including a clip shorter than the classifier's default
    /// three-second window, which once produced no result at all.
    func testSoundAnalysisDetectorHearsSynthesizedSpeech() async throws {
        let detector = Whisper.SoundAnalysisSpeechDetector()
        let sentence = try speech("please run the build and fix the failing test")
        let word = try speech("yes")
        XCTAssertLessThan(sentence.count, 48000, "shorter than the default window")
        let sentenceConfidence = await detector.speechConfidence(in: sentence)
        let wordConfidence = await detector.speechConfidence(in: word)
        XCTAssertGreaterThanOrEqual(sentenceConfidence, Whisper.SpeechGatedTranscriber.defaultThreshold)
        XCTAssertGreaterThanOrEqual(wordConfidence, Whisper.SpeechGatedTranscriber.defaultThreshold)
    }

    private func speech(_ text: String) throws -> [Float] {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("whisper-gate-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", url.path, "--file-format=WAVE", "--data-format=LEF32@16000", text]
        try say.run()
        say.waitUntilExit()
        let file = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }
}
