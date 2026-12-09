// ABOUTME: Tests for the gate both app-level key monitors consult before acting on a chord.
// ABOUTME: A sheet, a modal, another window or the open palette must get the event untouched.

@testable import Atelier
import XCTest

final class KeyMonitorGateTests: XCTestCase {
    private let mainWindowIdle = KeyMonitorGate(
        eventWindowIsSheet: false,
        eventWindowHasAttachedSheet: false,
        appHasModalWindow: false,
        eventWindowIsMain: true,
        commandPaletteIsShowing: false
    )

    func testMainWindowWithNothingOverItIsIntercepted() {
        XCTAssertTrue(mainWindowIdle.mayIntercept)
    }

    /// ⌘W in the New Workstream or Clone sheet closed the tab behind it — the
    /// Execution tab, which stops the dev stack.
    func testKeyInASheetIsPassedThrough() {
        var gate = mainWindowIdle
        gate.eventWindowIsSheet = true
        gate.eventWindowIsMain = false
        XCTAssertFalse(gate.mayIntercept)
    }

    /// The main window still receives the event when the sheet is the key
    /// window's child but focus has not moved; it must not act either.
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
}
