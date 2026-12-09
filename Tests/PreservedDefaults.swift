import XCTest

extension XCTestCase {
    /// Snapshot `keys` in `UserDefaults.standard` now and put them back — value
    /// or absence — when the test ends.
    ///
    /// The test host is the debug app, so `.standard` is the developer's own
    /// debug-build settings. Prefer a `UserDefaults(suiteName:)` injected into
    /// the code under test; this is for code that reads `.standard` directly and
    /// has no seam.
    func preserveStandardDefaults(_ keys: [String]) {
        let saved = Snapshot(keys.map { ($0, UserDefaults.standard.object(forKey: $0)) })
        addTeardownBlock {
            let defaults = UserDefaults.standard
            for (key, value) in saved.values {
                if let value {
                    defaults.set(value, forKey: key)
                } else {
                    defaults.removeObject(forKey: key)
                }
            }
        }
    }
}

/// Property-list values are immutable once read, so handing them to the
/// teardown block is safe; `Any` just cannot say so to the compiler.
private final class Snapshot: @unchecked Sendable {
    let values: [(String, Any?)]

    init(_ values: [(String, Any?)]) {
        self.values = values
    }
}
