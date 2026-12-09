// ABOUTME: Tests for when a terminal surface's view claims the keyboard on its own.
// ABOUTME: Only on attach, and never out from under a text field the user is typing in.

@testable import Atelier
import XCTest

final class TerminalFocusPolicyTests: XCTestCase {
    func testClaimsWhenTheSurfaceIsAttachedToANewContainer() {
        XCTAssertTrue(TerminalFocusPolicy.shouldClaimFocus(
            isAttaching: true, isFocused: true, responderIsFieldEditor: false
        ))
    }

    /// `updateNSView` runs on every geometry change and every surface-cache
    /// publish — a respawn in another workstream, a verification start. Each of
    /// those used to pull the keyboard into the agent's input.
    func testDoesNotClaimOnAnUpdateThatIsNotAnAttach() {
        XCTAssertFalse(TerminalFocusPolicy.shouldClaimFocus(
            isAttaching: false, isFocused: true, responderIsFieldEditor: false
        ))
    }

    /// Typing in the palette or a sidebar rename field is a field editor.
    func testDoesNotClaimFromAnActiveFieldEditor() {
        XCTAssertFalse(TerminalFocusPolicy.shouldClaimFocus(
            isAttaching: true, isFocused: true, responderIsFieldEditor: true
        ))
    }

    func testDoesNotClaimWhenNotAskedToFocus() {
        XCTAssertFalse(TerminalFocusPolicy.shouldClaimFocus(
            isAttaching: true, isFocused: false, responderIsFieldEditor: false
        ))
    }
}
