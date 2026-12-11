// ABOUTME: Tests for the dictation hold-key state machine: hold, tap, chord and cancel paths.
// ABOUTME: Time is injected through each input, so no test sleeps.

@testable import Atelier
import XCTest

final class WhisperHoldMachineTests: XCTestCase {
    private func machine() -> Whisper.HoldMachine {
        Whisper.HoldMachine(holdKey: .rightOption)
    }

    private func down(_ m: inout Whisper.HoldMachine, at t: TimeInterval) -> Whisper.HoldMachine.Output {
        m.handle(.modifierChanged(keyCode: 61, isDown: true, at: t))
    }

    private func up(_ m: inout Whisper.HoldMachine, at t: TimeInterval) -> Whisper.HoldMachine.Output {
        m.handle(.modifierChanged(keyCode: 61, isDown: false, at: t))
    }

    func testHoldPastThresholdBeginsOnTick() {
        var m = machine()
        XCTAssertEqual(down(&m, at: 0), .none)
        XCTAssertEqual(m.handle(.tick(at: 0.19)), .none)
        XCTAssertEqual(m.handle(.tick(at: 0.21)), .begin)
        XCTAssertTrue(m.isHolding)
    }

    func testTapNeverBegins() {
        var m = machine()
        XCTAssertEqual(down(&m, at: 0), .none)
        XCTAssertEqual(up(&m, at: 0.1), .none)
        XCTAssertEqual(m.handle(.tick(at: 0.3)), .none)
        XCTAssertFalse(m.isHolding)
    }

    func testChordWithinThresholdNeverStarts() {
        var m = machine()
        XCTAssertEqual(down(&m, at: 0), .none)
        XCTAssertEqual(m.handle(.otherKeyDown(at: 0.05)), .none)
        XCTAssertEqual(m.handle(.tick(at: 0.5)), .none)
        XCTAssertEqual(up(&m, at: 0.6), .none)
    }

    func testChordAfterThresholdCancels() {
        var m = machine()
        XCTAssertEqual(down(&m, at: 0), .none)
        XCTAssertEqual(m.handle(.tick(at: 0.25)), .begin)
        XCTAssertEqual(m.handle(.otherKeyDown(at: 0.3)), .cancel)
        XCTAssertEqual(up(&m, at: 0.4), .none)
    }

    func testOtherKeyAfterBeginCancels() {
        var m = machine()
        _ = down(&m, at: 0)
        XCTAssertEqual(m.handle(.tick(at: 0.25)), .begin)
        XCTAssertEqual(m.handle(.otherKeyDown(at: 0.3)), .cancel)
        XCTAssertFalse(m.isHolding)
        XCTAssertEqual(m.handle(.otherKeyDown(at: 0.35)), .none)
    }

    func testReleaseAfterBeginEnds() {
        var m = machine()
        _ = down(&m, at: 0)
        XCTAssertEqual(m.handle(.tick(at: 0.25)), .begin)
        XCTAssertEqual(up(&m, at: 0.5), .end)
        XCTAssertFalse(m.isHolding)
    }

    func testOtherModifierKeyCodeIsIgnored() {
        var m = machine()
        XCTAssertEqual(m.handle(.modifierChanged(keyCode: 58, isDown: true, at: 0)), .none)
        XCTAssertEqual(m.handle(.tick(at: 0.5)), .none)
        XCTAssertFalse(m.isHolding)
    }

    func testSecondBeginAfterRelease() {
        var m = machine()
        var outputs: [Whisper.HoldMachine.Output] = []
        for base in [0.0, 2.0] {
            _ = down(&m, at: base)
            outputs.append(m.handle(.tick(at: base + 0.25)))
            outputs.append(up(&m, at: base + 0.5))
        }
        XCTAssertEqual(outputs, [.begin, .end, .begin, .end])
    }
}
