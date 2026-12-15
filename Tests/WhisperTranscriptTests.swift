// ABOUTME: Tests for Whisper.Transcript.clean: Whisper's non-speech annotations never reach the user.
// ABOUTME: [BLANK_AUDIO] and its kin are text the model writes for silence and noise, not words spoken.

@testable import Atelier
import XCTest

final class WhisperTranscriptTests: XCTestCase {
    private func clean(_ raw: String) -> String {
        Whisper.Transcript.clean(raw)
    }

    func testBlankAudioAloneIsEmpty() {
        XCTAssertEqual(clean("[BLANK_AUDIO]"), "")
        XCTAssertEqual(clean("  [BLANK_AUDIO]  "), "")
    }

    func testAnyBracketedAnnotationIsRemoved() {
        XCTAssertEqual(clean("[ Silence ]"), "")
        XCTAssertEqual(clean("[MUSIC] [Applause]"), "")
        XCTAssertEqual(clean("[inaudible]"), "")
    }

    func testAnnotationAroundSpeechLeavesTheSpeech() {
        XCTAssertEqual(clean("[BLANK_AUDIO] fix the build [BLANK_AUDIO]"), "fix the build")
        XCTAssertEqual(clean("open the file [MUSIC] and run it"), "open the file and run it")
    }

    func testKnownParenthesizedSoundsAreRemoved() {
        XCTAssertEqual(clean("(music)"), "")
        XCTAssertEqual(clean("( Silence )"), "")
        XCTAssertEqual(clean("(keyboard clicking) ship it"), "ship it")
        XCTAssertEqual(clean("*laughs*"), "")
    }

    /// Spoken parentheticals are words; only sound annotations go.
    func testOtherParenthesesStay() {
        XCTAssertEqual(clean("call foo (the helper) first"), "call foo (the helper) first")
    }

    func testPlainSpeechIsUnchanged() {
        XCTAssertEqual(clean("rename the branch to fix-dictation."), "rename the branch to fix-dictation.")
    }

    /// On silence Whisper can also write bare punctuation, which Send on
    /// release would type and submit. No letter or digit means nothing said.
    func testPunctuationAloneIsEmpty() {
        XCTAssertEqual(clean("."), "")
        XCTAssertEqual(clean(" ... "), "")
        XCTAssertEqual(clean("[BLANK_AUDIO] ."), "")
        XCTAssertEqual(clean("-"), "")
    }

    func testShortSpokenAnswersStay() {
        XCTAssertEqual(clean("y"), "y")
        XCTAssertEqual(clean("2."), "2.")
    }
}
