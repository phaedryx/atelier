// ABOUTME: Tests for WhisperIndicatorStyle: which look the dictation indicator dot takes in each phase.
// ABOUTME: One assertion per phase, so a mapping change names the phase it broke.

@testable import Atelier
import XCTest

final class WhisperIndicatorStyleTests: XCTestCase {
    func testStyleForEachPhase() {
        XCTAssertEqual(WhisperIndicatorStyle.style(for: .idle), .hidden)
        XCTAssertEqual(WhisperIndicatorStyle.style(for: .arming), .hidden)
        XCTAssertEqual(WhisperIndicatorStyle.style(for: .preparing), .flashingAmber)
        XCTAssertEqual(WhisperIndicatorStyle.style(for: .recording), .solidRed)
        XCTAssertEqual(WhisperIndicatorStyle.style(for: .transcribing), .pulsingRed)
        XCTAssertEqual(WhisperIndicatorStyle.style(for: .editing), .hidden)
        XCTAssertEqual(WhisperIndicatorStyle.style(for: .error("No speech detected.")), .warning)
    }
}
