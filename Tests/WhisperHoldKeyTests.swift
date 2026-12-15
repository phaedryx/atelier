// ABOUTME: Tests for the dictation hold-key choices: key codes and persisted raw values.
// ABOUTME: Only the three right-hand modifiers are offered, and the default must keep its raw value.

@testable import Atelier
import XCTest

final class WhisperHoldKeyTests: XCTestCase {
    func testKeyCodes() {
        XCTAssertEqual(Whisper.HoldKey.rightOption.keyCode, 61)
        XCTAssertEqual(Whisper.HoldKey.rightCommand.keyCode, 54)
        XCTAssertEqual(Whisper.HoldKey.rightControl.keyCode, 62)
    }

    func testRawValueOfDefault() {
        XCTAssertEqual(Whisper.HoldKey(rawValue: "rightOption"), .rightOption)
    }

    func testModifierFlags() {
        XCTAssertEqual(Whisper.HoldKey.rightOption.modifierFlag, .option)
        XCTAssertEqual(Whisper.HoldKey.rightCommand.modifierFlag, .command)
        XCTAssertEqual(Whisper.HoldKey.rightControl.modifierFlag, .control)
    }

    func testSettingsKeys() {
        XCTAssertEqual(Whisper.Settings.enabledKey, "atelier.whisper.enabled")
        XCTAssertEqual(Whisper.Settings.modelPathKey, "atelier.whisper.modelPath")
        XCTAssertEqual(Whisper.Settings.holdKeyKey, "atelier.whisper.holdKey")
        XCTAssertEqual(Whisper.Settings.sendOnReleaseKey, "atelier.whisper.sendOnRelease")
        XCTAssertEqual(Whisper.Settings.lastAttemptKey, "atelier.whisper.lastAttempt")
    }
}
