// ABOUTME: Tests for DictationClientOverlay's pure rules: when the client shows, and the edit latch.
// ABOUTME: A second take's arming must keep the client up; a first take's must not show it.

@testable import Atelier
import XCTest

final class DictationClientOverlayTests: XCTestCase {
    private let pane = Whisper.Target.pane(surfaceID: UUID(), isAgent: true)

    func testFirstTakeArmingIsHidden() {
        XCTAssertFalse(DictationClientOverlay.isVisible(phase: .arming, target: pane, continuesEdit: false))
    }

    func testSecondTakeArmingKeepsTheClientUp() {
        XCTAssertTrue(DictationClientOverlay.isVisible(phase: .arming, target: pane, continuesEdit: true))
    }

    func testIdleIsHiddenEvenWithTheLatchOn() {
        XCTAssertFalse(DictationClientOverlay.isVisible(phase: .idle, target: pane, continuesEdit: true))
    }

    func testLivePhasesShowForAPaneTargetOnly() {
        XCTAssertTrue(DictationClientOverlay.isVisible(phase: .recording, target: pane, continuesEdit: false))
        XCTAssertFalse(DictationClientOverlay.isVisible(phase: .recording, target: .tryItField, continuesEdit: false))
        XCTAssertFalse(DictationClientOverlay.isVisible(phase: .error("x"), target: nil, continuesEdit: false))
    }

    func testEditLatch() {
        XCTAssertTrue(DictationClientOverlay.continuesEdit(after: .editing, was: false))
        XCTAssertTrue(DictationClientOverlay.continuesEdit(after: .arming, was: true))
        XCTAssertTrue(DictationClientOverlay.continuesEdit(after: .error("x"), was: true))
        XCTAssertFalse(DictationClientOverlay.continuesEdit(after: .error("x"), was: false))
        XCTAssertFalse(DictationClientOverlay.continuesEdit(after: .idle, was: true))
    }

    func testTextlessErrorHasNoBackdrop() {
        XCTAssertFalse(DictationClientOverlay.showsBackdrop(phase: .error("x"), continuesEdit: false, holdsTextAfterError: false))
    }

    func testErrorsHoldingTextKeepTheBackdrop() {
        XCTAssertTrue(DictationClientOverlay.showsBackdrop(phase: .error("x"), continuesEdit: true, holdsTextAfterError: false))
        XCTAssertTrue(DictationClientOverlay.showsBackdrop(phase: .error("x"), continuesEdit: false, holdsTextAfterError: true))
    }

    func testLivePhasesKeepTheBackdrop() {
        XCTAssertTrue(DictationClientOverlay.showsBackdrop(phase: .recording, continuesEdit: false, holdsTextAfterError: false))
        XCTAssertTrue(DictationClientOverlay.showsBackdrop(phase: .editing, continuesEdit: true, holdsTextAfterError: false))
    }

    /// A send-on-release take is past the point of no return once released:
    /// a stray click while it transcribes must not throw the speech away.
    /// Esc still cancels it (`DictationController.cancelOnEscape`) — that is
    /// a deliberate act, a click on the dimmed window often is not.
    func testBackdropClickDuringTranscribingDoesNothing() {
        XCTAssertFalse(DictationClientOverlay.backdropClickDiscards(phase: .transcribing))
    }

    func testBackdropClickDiscardsOtherwise() {
        for phase in [Whisper.Phase.preparing, .recording, .editing, .error("x")] {
            XCTAssertTrue(DictationClientOverlay.backdropClickDiscards(phase: phase), "\(phase)")
        }
    }

    // MARK: - The field through a second take's arming

    /// The hold key is a modifier the user types with: a slow Option chord
    /// while editing begins a second take and cancels it. Unmounting the field
    /// at `.arming` lost that keystroke and reset the caret.
    func testContinuingTakeKeepsTheFieldUntilRecording() {
        XCTAssertTrue(DictationClientView.keepsField(phase: .arming, continuesEdit: true))
        XCTAssertTrue(DictationClientView.keepsField(phase: .preparing, continuesEdit: true))
        XCTAssertFalse(DictationClientView.keepsField(phase: .recording, continuesEdit: true))
        XCTAssertFalse(DictationClientView.keepsField(phase: .transcribing, continuesEdit: true))
    }

    func testFieldIsOnlyForAnEdit() {
        XCTAssertTrue(DictationClientView.keepsField(phase: .editing, continuesEdit: true))
        XCTAssertFalse(DictationClientView.keepsField(phase: .arming, continuesEdit: false))
        XCTAssertFalse(DictationClientView.keepsField(phase: .error("x"), continuesEdit: true))
    }
}
