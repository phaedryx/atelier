// ABOUTME: Tests for XCTest-environment detection, which keeps test persistence
// ABOUTME: isolated from the app's real cache and project roster.

@testable import Atelier
import XCTest

final class AppConstantsTests: XCTestCase {
    func testDetectsXCTestEnvironment() {
        XCTAssertTrue(isRunningXCTest(environment: ["XCTestConfigurationFilePath": "/tmp/tests.xctestconfiguration"]))
        XCTAssertFalse(isRunningXCTest(environment: [:]))
    }

    /// A debug build says it is one. CFBundleVersion is the literal "0.0.0" in
    /// project.yml (set-version.sh rewrites it only for release builds), so
    /// appending it produced "0.0.0-dev (0.0.0)", which identifies nothing.
    func testDebugDisplayVersionSaysDebug() {
        XCTAssertEqual(AppConstants.displayVersion, "\(AppConstants.version) (Debug)")
    }
}
