// ABOUTME: Tests for when a terminal surface's view takes the keyboard on attach, and when the palette gives it back.
// ABOUTME: No window waits, a replacement yields to a text field, a fresh tab claims; the palette never restores over a claim.

@testable import Atelier
import XCTest

final class TerminalFocusPolicyTests: XCTestCase {
    func testFreshContainerInAWindowClaims() {
        XCTAssertEqual(
            TerminalFocusPolicy.attachDecision(isFreshContainer: true, isInWindow: true, responderIsFieldEditor: false),
            .claim
        )
    }

    /// Launch and a new workstream attach before the hosting view has a
    /// window. Dropping the claim there left the agent without the keyboard.
    func testNoWindowYetKeepsTheClaimPending() {
        XCTAssertEqual(
            TerminalFocusPolicy.attachDecision(isFreshContainer: true, isInWindow: false, responderIsFieldEditor: false),
            .waitForWindow
        )
        XCTAssertEqual(
            TerminalFocusPolicy.attachDecision(isFreshContainer: false, isInWindow: false, responderIsFieldEditor: true),
            .waitForWindow
        )
    }

    /// A respawn under a mounted tab happens behind the user's back; if they
    /// are typing a rename, it must not take the keyboard.
    func testReplacementYieldsToATextField() {
        XCTAssertEqual(
            TerminalFocusPolicy.attachDecision(isFreshContainer: false, isInWindow: true, responderIsFieldEditor: true),
            .skip
        )
    }

    func testReplacementWithNoTextFieldClaims() {
        XCTAssertEqual(
            TerminalFocusPolicy.attachDecision(isFreshContainer: false, isInWindow: true, responderIsFieldEditor: false),
            .claim
        )
    }

    /// A palette command that opens a tab attaches it while the palette's own
    /// field still has the keyboard; the new tab must win.
    func testFreshContainerClaimsEvenFromATextField() {
        XCTAssertEqual(
            TerminalFocusPolicy.attachDecision(isFreshContainer: true, isInWindow: true, responderIsFieldEditor: true),
            .claim
        )
    }

    // MARK: - Palette dismissal

    func testPaletteRestoresTheTerminalItWasOpenedOver() {
        XCTAssertTrue(CommandPaletteView.shouldRestoreResponder(previousIsInWindow: true, keyboardIsUnclaimed: true))
    }

    /// The old tab's terminal is detached after a tab switch; restoring to it
    /// left the keyboard nowhere.
    func testPaletteDoesNotRestoreADetachedResponder() {
        XCTAssertFalse(CommandPaletteView.shouldRestoreResponder(previousIsInWindow: false, keyboardIsUnclaimed: true))
    }

    /// A new surface claimed the keyboard before the palette went away.
    func testPaletteDoesNotRestoreOverAClaim() {
        XCTAssertFalse(CommandPaletteView.shouldRestoreResponder(previousIsInWindow: true, keyboardIsUnclaimed: false))
    }
}
