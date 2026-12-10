// ABOUTME: Tests for the gate both app-level key monitors consult before acting on a chord.
// ABOUTME: A sheet, a modal, another window, the palette or a text field gets the event untouched.

@testable import Atelier
import XCTest

/// Each refusal test flips exactly one field from the idle baseline, so deleting
/// any one term from `mayIntercept` turns exactly that test red.
final class KeyMonitorGateTests: XCTestCase {
    private let mainWindowIdle = KeyMonitorGate(
        eventWindowIsSheet: false,
        eventWindowHasAttachedSheet: false,
        appHasModalWindow: false,
        eventWindowIsMain: true,
        commandPaletteIsShowing: false,
        responderIsFieldEditor: false
    )

    func testMainWindowWithNothingOverItIsIntercepted() {
        XCTAssertTrue(mainWindowIdle.mayIntercept)
    }

    /// ⌘W in the New Workstream or Clone sheet closed the tab behind it — the
    /// Execution tab, which stops the dev stack.
    func testKeyInASheetIsPassedThrough() {
        var gate = mainWindowIdle
        gate.eventWindowIsSheet = true
        XCTAssertFalse(gate.mayIntercept)
    }

    func testMainWindowWithAnAttachedSheetIsPassedThrough() {
        var gate = mainWindowIdle
        gate.eventWindowHasAttachedSheet = true
        XCTAssertFalse(gate.mayIntercept)
    }

    func testAppModalIsPassedThrough() {
        var gate = mainWindowIdle
        gate.appHasModalWindow = true
        XCTAssertFalse(gate.mayIntercept)
    }

    func testOtherWindowIsPassedThrough() {
        var gate = mainWindowIdle
        gate.eventWindowIsMain = false
        XCTAssertFalse(gate.mayIntercept)
    }

    /// The palette is an overlay inside the main window, so none of the window
    /// checks see it.
    func testOpenPaletteIsPassedThrough() {
        var gate = mainWindowIdle
        gate.commandPaletteIsShowing = true
        XCTAssertFalse(gate.mayIntercept)
    }

    /// ⌘W while renaming a workstream closed the active tab.
    func testTextFieldWithTheKeyboardIsPassedThrough() {
        var gate = mainWindowIdle
        gate.responderIsFieldEditor = true
        XCTAssertFalse(gate.mayIntercept)
    }
}
