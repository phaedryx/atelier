// ABOUTME: Tests the agent-IPC switches and the listener they control.
// ABOUTME: Both default off, and the nudge is meaningless without messaging.

@testable import Atelier
import XCTest

final class AgentIPCSettingsTests: XCTestCase {
    /// A suite of its own, not `UserDefaults.standard`: the test host *is* the
    /// debug app, so the standard domain is the developer's own settings, and
    /// every concurrent test host on the machine shares it. Saving and restoring
    /// there raced a sibling suite doing the same.
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "AgentIPCSettingsTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func test_bothSwitches_defaultOff() {
        XCTAssertFalse(IPC.AgentSettings.isEnabled(in: defaults))
        XCTAssertFalse(IPC.AgentSettings.nudgeEnabled(in: defaults))
    }

    func test_nudge_requiresMessaging() {
        defaults.set(true, forKey: IPC.AgentSettings.nudgeKey)
        XCTAssertFalse(IPC.AgentSettings.nudgeEnabled(in: defaults), "the nudge must stay off while messaging is off")

        defaults.set(true, forKey: IPC.AgentSettings.enabledKey)
        XCTAssertTrue(IPC.AgentSettings.nudgeEnabled(in: defaults))
    }

    func test_apply_startsAndStopsTheListener() throws {
        // Its own endpoint file: the shared one belongs to every test host on
        // the machine, and this test's stop would delete a sibling suite's.
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-ipc-settings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let server = IPC.Server(service: IPC.Service(), endpointURL: directory.appendingPathComponent("ipc.json"))
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: directory)
        }

        defaults.set(true, forKey: IPC.AgentSettings.enabledKey)
        IPC.AgentSettings.apply(server: server, defaults: defaults)
        XCTAssertNotNil(try waitForEndpoint(at: server.endpointURL), "enabling must bring the listener up")

        defaults.set(false, forKey: IPC.AgentSettings.enabledKey)
        IPC.AgentSettings.apply(server: server, defaults: defaults)
        XCTAssertTrue(try waitForNoEndpoint(at: server.endpointURL), "disabling must remove ipc.json, so a helper reports IPC is off")
    }

    private func waitForEndpoint(at url: URL, timeout: TimeInterval = 5) throws -> IPC.Endpoint? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let endpoint = IPC.Endpoint.read(from: url) {
                return endpoint
            }
            usleep(20_000)
        }
        return nil
    }

    private func waitForNoEndpoint(at url: URL, timeout: TimeInterval = 5) throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if IPC.Endpoint.read(from: url) == nil {
                return true
            }
            usleep(20_000)
        }
        return false
    }
}
