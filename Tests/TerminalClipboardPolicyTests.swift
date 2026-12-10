// ABOUTME: Pins which clipboard requests Atelier approves when libghostty asks it to confirm one.
// ABOUTME: Program-initiated reads (OSC 52, Kitty) are denied; user pastes and writes stay prompt-free.

@testable import Atelier
import XCTest

final class TerminalClipboardPolicyTests: XCTestCase {
    /// A program in the terminal — anything an agent runs, or a remote host
    /// over ssh — asking to read the clipboard. Approving it hands over
    /// whatever the user last copied, a password included, with no prompt.
    func test_programInitiatedReads_areDenied() {
        XCTAssertFalse(TerminalClipboardPolicy.approves(.osc52Read))
        XCTAssertFalse(TerminalClipboardPolicy.approves(.kittyRead))
    }

    /// A paste is the user's own keystroke; it only reaches confirmation when
    /// ghostty's paste protection flags multi-line text, and Atelier has never
    /// held a paste for a prompt.
    func test_userPastes_areApproved() {
        XCTAssertTrue(TerminalClipboardPolicy.approves(.paste))
        XCTAssertTrue(TerminalClipboardPolicy.approves(.list))
    }

    /// Writes put text on the clipboard rather than reading it, and the OSC 52
    /// write path already ignores its confirm flag.
    func test_writes_areApproved() {
        XCTAssertTrue(TerminalClipboardPolicy.approves(.osc52Write))
        XCTAssertTrue(TerminalClipboardPolicy.approves(.kittyWrite))
    }
}
