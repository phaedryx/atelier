import Foundation

/// A precondition a test depends on did not hold — a payload of the wrong
/// shape, a listener that never bound, a response that never came.
///
/// Thrown from a test, XCTest records it as a **failure**. These sites used to
/// throw `XCTSkip`, which reported every one of those conditions as a skip: a
/// broken IPC path turned ~70 tests grey instead of red, and `dev.sh test`'s
/// zero-tests guard counts a skipped test as executed, so nothing noticed.
///
/// Keep `XCTSkip` for what is genuinely absent from the machine (fish,
/// process-compose), where skipping is the honest answer. Anything the test
/// itself set up, or the code under test should have produced, fails.
struct TestFailure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}
