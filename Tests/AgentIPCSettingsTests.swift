// ABOUTME: Tests the agent-IPC switches and the listener they control.
// ABOUTME: Both default off, and the nudge is meaningless without messaging.

@testable import Atelier
import XCTest

final class AgentIPCSettingsTests: XCTestCase {
    /// These keys live in the app's own defaults domain, and the test host *is*
    /// the app — so a test that simply cleared them would silently turn the
    /// feature off for whoever ran the suite. Save and put back.
    private var saved: [String: Any?] = [:]

    override func setUp() {
        super.setUp()
        for key in [IPC.AgentSettings.enabledKey, IPC.AgentSettings.nudgeKey] {
            saved[key] = UserDefaults.standard.object(forKey: key)
        }
        clearSettings()
    }

    override func tearDown() {
        clearSettings()
        for (key, value) in saved {
            if let value {
                UserDefaults.standard.set(value, forKey: key)
            }
        }
        saved.removeAll()
        super.tearDown()
    }

    private func clearSettings() {
        UserDefaults.standard.removeObject(forKey: IPC.AgentSettings.enabledKey)
        UserDefaults.standard.removeObject(forKey: IPC.AgentSettings.nudgeKey)
    }

    func test_bothSwitches_defaultOff() {
        XCTAssertFalse(IPC.AgentSettings.isEnabled)
        XCTAssertFalse(IPC.AgentSettings.nudgeEnabled)
    }

    func test_nudge_requiresMessaging() {
        UserDefaults.standard.set(true, forKey: IPC.AgentSettings.nudgeKey)
        XCTAssertFalse(IPC.AgentSettings.nudgeEnabled, "the nudge must stay off while messaging is off")

        UserDefaults.standard.set(true, forKey: IPC.AgentSettings.enabledKey)
        XCTAssertTrue(IPC.AgentSettings.nudgeEnabled)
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

        UserDefaults.standard.set(true, forKey: IPC.AgentSettings.enabledKey)
        IPC.AgentSettings.apply(server: server)
        XCTAssertNotNil(try waitForEndpoint(at: server.endpointURL), "enabling must bring the listener up")

        UserDefaults.standard.set(false, forKey: IPC.AgentSettings.enabledKey)
        IPC.AgentSettings.apply(server: server)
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
