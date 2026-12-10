// ABOUTME: Tests for merging atelier-hook entries into Claude Code's settings.json.
// ABOUTME: Covers idempotency, preservation of foreign entries, and refusal to clobber bad JSON.

@testable import Atelier
import XCTest

final class HookInstallerTests: XCTestCase {
    private var settingsPath: String!
    private var directory: URL!

    /// Every event `HookInstaller` registers for. Kept here rather than read
    /// from the type so a silent change to that list fails a test.
    private let events = [
        "PreToolUse", "PostToolUse", "PostToolUseFailure", "Stop", "StopFailure",
        "SubagentStart", "SubagentStop", "UserPromptSubmit", "Notification",
        "SessionStart", "SessionEnd", "PreCompact", "PostCompact",
        "PermissionRequest",
    ]

    /// The one event registered with an argument, because its invocation blocks
    /// waiting for an answer instead of posting and exiting.
    private let decidingEvent = "PermissionRequest"

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("hook-installer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        settingsPath = directory.appendingPathComponent("settings.json").path
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    private func write(_ object: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        try data.write(to: URL(fileURLWithPath: settingsPath))
    }

    private func read() throws -> [String: Any] {
        let data = try Data(contentsOf: URL(fileURLWithPath: settingsPath))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func hooks(in settings: [String: Any]) throws -> [String: Any] {
        try XCTUnwrap(settings["hooks"] as? [String: Any])
    }

    private func entries(for event: String, in settings: [String: Any]) throws -> [[String: Any]] {
        try XCTUnwrap(hooks(in: settings)[event] as? [[String: Any]])
    }

    private func commands(for event: String, in settings: [String: Any]) throws -> [String] {
        try entries(for: event, in: settings).flatMap { entry -> [String] in
            (entry["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String }
        }
    }

    /// A foreign hook entry, shaped like Claude Code's own.
    private func foreignEntry(command: String) -> [String: Any] {
        ["matcher": "", "hooks": [["type": "command", "command": command, "timeout": 10]]]
    }

    // MARK: - Install

    /// The command a given event should end up registered with.
    private func expectedCommand(for event: String, path: String) -> String {
        event == decidingEvent ? "\(path) --permission" : path
    }

    private func timeouts(for event: String, in settings: [String: Any]) throws -> [Int] {
        try entries(for: event, in: settings).flatMap { entry -> [Int] in
            (entry["hooks"] as? [[String: Any]] ?? []).compactMap { $0["timeout"] as? Int }
        }
    }

    func testInstallsIntoEveryEventWhenSettingsDoNotExist() throws {
        let path = "/Apps/Atelier.app/atelier-hook"
        HookInstaller.install(hookScriptPath: path, at: settingsPath)

        let settings = try read()
        XCTAssertEqual(try Set(hooks(in: settings).keys), Set(events))
        for event in events {
            XCTAssertEqual(try commands(for: event, in: settings), [expectedCommand(for: event, path: path)])
        }
    }

    /// The blocking invocation is chosen by a flag on the registered command, so
    /// the `sh` script never has to find `hook_event_name` in the harness's JSON.
    func testOnlyPermissionRequestIsRegisteredToWaitForADecision() throws {
        let path = "/Apps/Atelier.app/atelier-hook"
        HookInstaller.install(hookScriptPath: path, at: settingsPath)

        let settings = try read()
        XCTAssertEqual(try commands(for: decidingEvent, in: settings), ["\(path) --permission"])
        for event in events where event != decidingEvent {
            XCTAssertEqual(try commands(for: event, in: settings), [path], "\(event) must not block")
        }
    }

    /// A hook killed mid-wait loses an answer the user is halfway through
    /// giving, so the deciding entry has to outlast the longest hold the app
    /// will take — and the reporting entries must not inherit that patience.
    func testTheDecidingEntryOutlastsTheLongestHold() throws {
        HookInstaller.install(hookScriptPath: "/Apps/Atelier.app/atelier-hook", at: settingsPath)

        let settings = try read()
        let deciding = try XCTUnwrap(timeouts(for: decidingEvent, in: settings).first)
        XCTAssertGreaterThan(TimeInterval(deciding), PermissionApprovalSettings.maximumHold)
        XCTAssertEqual(try timeouts(for: "Stop", in: settings), [5])
    }

    /// The property the ABOUTME claims: installing twice must not double up.
    func testInstallIsIdempotent() throws {
        HookInstaller.install(hookScriptPath: "/Apps/Atelier.app/atelier-hook", at: settingsPath)
        HookInstaller.install(hookScriptPath: "/Apps/Atelier.app/atelier-hook", at: settingsPath)

        let settings = try read()
        for event in events {
            XCTAssertEqual(try entries(for: event, in: settings).count, 1, "duplicated entry for \(event)")
        }
    }

    /// A script that exists somewhere else on disk, the way another Atelier's
    /// bundled copy does.
    private func liveScript(named name: String) throws -> String {
        let url = directory.appendingPathComponent(name).appendingPathComponent("atelier-hook")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: url)
        return url.path
    }

    /// Another copy of Atelier whose script is still on disk manages its own
    /// entry: rewriting it here would have two installs fighting over the file.
    func testALiveEntryAtAnotherPathIsLeftAlone() throws {
        let other = try liveScript(named: "release")
        try write(["hooks": ["Stop": [foreignEntry(command: other)]]])

        HookInstaller.install(hookScriptPath: "/new/location/atelier-hook", at: settingsPath)

        XCTAssertEqual(try commands(for: "Stop", in: read()), [other])
    }

    /// The first install came from a mounted DMG or a worktree's debug build
    /// that has since been cleaned. Left alone, every Claude Code session on the
    /// machine runs a missing command for every event, forever.
    func testAnEntryWhoseScriptIsGoneIsReplaced() throws {
        try write(["hooks": [
            "Stop": [foreignEntry(command: "/gone/worktree/atelier-hook")],
            "PermissionRequest": [foreignEntry(command: "\"/Volumes/Atelier 1/atelier-hook\" --permission")],
        ]])

        HookInstaller.install(hookScriptPath: "/new/location/atelier-hook", at: settingsPath)

        let settings = try read()
        XCTAssertEqual(try commands(for: "Stop", in: settings), ["/new/location/atelier-hook"])
        XCTAssertEqual(try commands(for: "PermissionRequest", in: settings), ["/new/location/atelier-hook --permission"])
    }

    /// Only an absolute path can be checked on disk. `bash /x/atelier-hook`,
    /// `~/bin/atelier-hook` and `$HOME/...` need a shell to resolve, and reading
    /// their first word as a file called every one of them dead — deleting a
    /// working command from the settings every Claude session shares.
    func testACommandWhoseScriptCannotBeCheckedIsNeverCalledDead() throws {
        let shapes = [
            "Stop": "bash /opt/tools/atelier-hook",
            "PreToolUse": "~/bin/atelier-hook",
            "PostToolUse": "$HOME/bin/atelier-hook",
        ]
        try write(["hooks": shapes.mapValues { [foreignEntry(command: $0)] }])

        HookInstaller.install(hookScriptPath: "/new/location/atelier-hook", at: settingsPath)

        let settings = try read()
        for (event, command) in shapes {
            XCTAssertEqual(try commands(for: event, in: settings), [command], event)
        }
    }

    /// Dropping a dead command takes only that command out of its entry, the
    /// same rule as replacing a wrong-kind one.
    func testReplacingADeadEntryKeepsAUsersCommandInTheSameEntry() throws {
        let mixed: [String: Any] = [
            "matcher": "",
            "hooks": [
                ["type": "command", "command": "/gone/worktree/atelier-hook", "timeout": 5],
                ["type": "command", "command": "/usr/local/bin/my-hook", "timeout": 10],
            ],
        ]
        try write(["hooks": ["Stop": [mixed]]])

        HookInstaller.install(hookScriptPath: "/new/location/atelier-hook", at: settingsPath)

        XCTAssertEqual(
            try commands(for: "Stop", in: read()),
            ["/usr/local/bin/my-hook", "/new/location/atelier-hook"]
        )
    }

    /// The upgrade path: a settings.json written by a build that registered
    /// fewer events must gain the new ones, without a second entry appearing
    /// under the events it already had.
    func testAddsEventsThatAPreviousInstallDidNotRegister() throws {
        let path = "/Apps/Atelier.app/atelier-hook"
        let stale = ["matcher": "", "hooks": [["type": "command", "command": path, "timeout": 5]]] as [String: Any]
        try write(["hooks": ["PreToolUse": [stale], "Stop": [stale]]])

        HookInstaller.install(hookScriptPath: path, at: settingsPath)

        let settings = try read()
        XCTAssertEqual(try Set(hooks(in: settings).keys), Set(events))
        for event in events {
            XCTAssertEqual(
                try commands(for: event, in: settings),
                [expectedCommand(for: event, path: path)],
                "duplicate entry under \(event)"
            )
        }
    }

    /// The upgrade path. A build that predates in-app approval registered a
    /// plain entry under PermissionRequest; left in place beside the new one,
    /// Claude Code would run the hook twice and the extra run is the one that
    /// answers nothing.
    func testReplacesAPlainEntryLeftUnderPermissionRequest() throws {
        let path = "/Apps/Atelier.app/atelier-hook"
        try write(["hooks": ["PermissionRequest": [foreignEntry(command: path)]]])

        HookInstaller.install(hookScriptPath: path, at: settingsPath)

        XCTAssertEqual(try commands(for: "PermissionRequest", in: read()), ["\(path) --permission"])
    }

    /// And the same in reverse, so a reordering of the event list cannot leave a
    /// blocking invocation registered against an event that only reports.
    func testReplacesADecidingEntryLeftUnderAReportingEvent() throws {
        let path = "/Apps/Atelier.app/atelier-hook"
        try write(["hooks": ["Stop": [foreignEntry(command: "\(path) --permission")]]])

        HookInstaller.install(hookScriptPath: path, at: settingsPath)

        XCTAssertEqual(try commands(for: "Stop", in: read()), [path])
    }

    /// Replacing a wrong-shaped entry must not turn into replacing someone
    /// else's: a live copy of Atelier at another path keeps managing its own.
    func testAnotherLivePathsEntryOfTheRightShapeIsLeftAlone() throws {
        let other = try liveScript(named: "release")
        try write(["hooks": ["PermissionRequest": [foreignEntry(command: "\(other) --permission")]]])

        HookInstaller.install(hookScriptPath: "/new/atelier-hook", at: settingsPath)

        XCTAssertEqual(try commands(for: "PermissionRequest", in: read()), ["\(other) --permission"])
    }

    /// The entry Claude Code's own settings UI nudges a user towards: appending
    /// their own hook command into the SAME entry atelier created, rather than a
    /// sibling entry under the event. Replacing a wrong-kind atelier command must
    /// not take the user's command down with it.
    func testInstallReplacingAWrongKindEntryPreservesAUsersCommandInTheSameEntry() throws {
        let path = "/Apps/Atelier.app/atelier-hook"
        let mixed: [String: Any] = [
            "matcher": "",
            "hooks": [
                ["type": "command", "command": path, "timeout": 5],
                ["type": "command", "command": "/usr/local/bin/my-hook", "timeout": 10],
            ],
        ]
        try write(["hooks": ["PermissionRequest": [mixed]]])

        HookInstaller.install(hookScriptPath: path, at: settingsPath)

        let commands = try commands(for: "PermissionRequest", in: read())
        XCTAssertTrue(commands.contains("/usr/local/bin/my-hook"), "the user's own command must survive")
        XCTAssertTrue(commands.contains("\(path) --permission"), "our command must be upgraded to the right kind")
        XCTAssertFalse(commands.contains(path), "the wrong-kind copy of our own command must be gone")
    }

    /// Reinstalling over an entry that already mixes our (correct-kind) command
    /// with a user's own must leave both alone — no duplication, no eviction.
    func testReinstallOverAMixedEntryLeavesBothCommandsInPlace() throws {
        let path = "/Apps/Atelier.app/atelier-hook"
        let mixed: [String: Any] = [
            "matcher": "",
            "hooks": [
                ["type": "command", "command": path, "timeout": 5],
                ["type": "command", "command": "/usr/local/bin/my-hook", "timeout": 10],
            ],
        ]
        try write(["hooks": ["Stop": [mixed]]])

        HookInstaller.install(hookScriptPath: path, at: settingsPath)

        let settings = try read()
        XCTAssertEqual(try entries(for: "Stop", in: settings).count, 1, "must not split into a second entry")
        let commands = try commands(for: "Stop", in: settings)
        XCTAssertEqual(Set(commands), Set([path, "/usr/local/bin/my-hook"]))
    }

    func testPreservesForeignHooksAndUnrelatedSettings() throws {
        try write([
            "model": "opus",
            "hooks": ["Stop": [foreignEntry(command: "/usr/local/bin/other-tool")]],
        ])

        HookInstaller.install(hookScriptPath: "/Apps/Atelier.app/atelier-hook", at: settingsPath)

        let settings = try read()
        XCTAssertEqual(settings["model"] as? String, "opus")
        XCTAssertEqual(
            try commands(for: "Stop", in: settings),
            ["/usr/local/bin/other-tool", "/Apps/Atelier.app/atelier-hook"]
        )
    }

    func testQuotesAHookPathContainingSpaces() throws {
        HookInstaller.install(hookScriptPath: "/Apps/My Atelier.app/atelier-hook", at: settingsPath)

        XCTAssertEqual(try commands(for: "Stop", in: read()), ["\"/Apps/My Atelier.app/atelier-hook\""])
    }

    /// Settings this app cannot parse belong to the user, not to us.
    func testLeavesUnparseableSettingsUntouched() throws {
        let garbage = "{ this is not json"
        try garbage.write(toFile: settingsPath, atomically: true, encoding: .utf8)

        HookInstaller.install(hookScriptPath: "/Apps/Atelier.app/atelier-hook", at: settingsPath)

        XCTAssertEqual(try String(contentsOfFile: settingsPath, encoding: .utf8), garbage)
    }

    // MARK: - Writing the file

    /// Install runs on every launch. A file that already says what we would
    /// write must not be rewritten — not reformatted, not re-sorted, not
    /// re-stamped — or every launch is a diff in a dotfiles repo.
    func testAnInstalledFileIsNotRewritten() throws {
        let path = "/Apps/Atelier.app/atelier-hook"
        HookInstaller.install(hookScriptPath: path, at: settingsPath)
        // The same content in a shape our writer would never produce.
        let compact = try JSONSerialization.data(withJSONObject: read())
        try compact.write(to: URL(fileURLWithPath: settingsPath))

        HookInstaller.install(hookScriptPath: path, at: settingsPath)

        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: settingsPath)), compact)
    }

    /// A dotfiles-managed settings.json is a symlink. An atomic write replaces
    /// the *link* with a regular file, forking the user's config from the
    /// repo it lives in.
    func testASymlinkedSettingsFileStaysALinkAndItsTargetIsUpdated() throws {
        let target = directory.appendingPathComponent("dotfiles/claude-settings.json")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["model": "opus"]).write(to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        try FileManager.default.createSymbolicLink(atPath: settingsPath, withDestinationPath: target.path)

        HookInstaller.install(hookScriptPath: "/Apps/Atelier.app/atelier-hook", at: settingsPath)

        let attributes = try FileManager.default.attributesOfItem(atPath: settingsPath)
        XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeSymbolicLink)
        let written = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: target)) as? [String: Any])
        XCTAssertEqual(written["model"] as? String, "opus")
        XCTAssertNotNil(written["hooks"])
        let targetAttributes = try FileManager.default.attributesOfItem(atPath: target.path)
        XCTAssertEqual((targetAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    /// A link into a dotfiles checkout that is not there yet resolves to the
    /// link itself, and an atomic write would replace the link with a regular
    /// file. The write lands at the link's destination instead.
    func testADanglingSymlinkStaysALinkAndItsTargetIsCreated() throws {
        let target = directory.appendingPathComponent("dotfiles/claude-settings.json")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: settingsPath, withDestinationPath: target.path)

        HookInstaller.install(hookScriptPath: "/Apps/Atelier.app/atelier-hook", at: settingsPath)

        let attributes = try FileManager.default.attributesOfItem(atPath: settingsPath)
        XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeSymbolicLink)
        let written = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: target)) as? [String: Any])
        XCTAssertNotNil(written["hooks"])
    }

    /// A relative link is resolved against the link's own directory, not the
    /// process's.
    func testADanglingRelativeSymlinkIsResolvedBesideTheLink() throws {
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("dotfiles"), withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(atPath: settingsPath, withDestinationPath: "dotfiles/settings.json")

        HookInstaller.install(hookScriptPath: "/Apps/Atelier.app/atelier-hook", at: settingsPath)

        let attributes = try FileManager.default.attributesOfItem(atPath: settingsPath)
        XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeSymbolicLink)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("dotfiles/settings.json").path))
    }

    /// The file can hold credentials (`env`, `apiKeyHelper`), so a user who
    /// made it private keeps it private.
    func testTheFilesPermissionsSurviveTheWrite() throws {
        try write(["model": "opus"])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settingsPath)

        HookInstaller.install(hookScriptPath: "/Apps/Atelier.app/atelier-hook", at: settingsPath)

        let attributes = try FileManager.default.attributesOfItem(atPath: settingsPath)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    /// `JSONSerialization` escapes `/` by default, which turns every path in
    /// the user's file into `\/Users\/...` the first time we touch it.
    func testSlashesAreNotEscaped() throws {
        HookInstaller.install(hookScriptPath: "/Apps/Atelier.app/atelier-hook", at: settingsPath)

        let text = try String(contentsOfFile: settingsPath, encoding: .utf8)
        XCTAssertFalse(text.contains("\\/"), text)
        XCTAssertTrue(text.contains("/Apps/Atelier.app/atelier-hook"))
    }

    // MARK: - Uninstall

    func testUninstallRemovesEveryEventItInstalled() throws {
        HookInstaller.install(hookScriptPath: "/Apps/Atelier.app/atelier-hook", at: settingsPath)

        HookInstaller.uninstall(at: settingsPath)

        XCTAssertNil(try read()["hooks"], "an empty hooks dictionary should be dropped entirely")
    }

    func testUninstallKeepsForeignHooksAndUnrelatedSettings() throws {
        try write([
            "model": "opus",
            "hooks": ["Stop": [foreignEntry(command: "/usr/local/bin/other-tool")]],
        ])
        HookInstaller.install(hookScriptPath: "/Apps/Atelier.app/atelier-hook", at: settingsPath)

        HookInstaller.uninstall(at: settingsPath)

        let settings = try read()
        XCTAssertEqual(settings["model"] as? String, "opus")
        XCTAssertEqual(try commands(for: "Stop", in: settings), ["/usr/local/bin/other-tool"])
        XCTAssertNil(try hooks(in: settings)["PreToolUse"], "events we solely occupied should be gone")
    }

    /// The core bug: a user who appends their own hook command into the SAME
    /// entry atelier created must not lose it when atelier uninstalls its own.
    func testUninstallFromAMixedEntryPreservesTheUsersCommand() throws {
        let path = "/Apps/Atelier.app/atelier-hook"
        let mixed: [String: Any] = [
            "matcher": "",
            "hooks": [
                ["type": "command", "command": path, "timeout": 5],
                ["type": "command", "command": "/usr/local/bin/my-hook", "timeout": 10],
            ],
        ]
        try write(["hooks": ["Stop": [mixed]]])

        HookInstaller.uninstall(at: settingsPath)

        let settings = try read()
        XCTAssertEqual(try commands(for: "Stop", in: settings), ["/usr/local/bin/my-hook"])
    }

    func testUninstallIsSafeWhenNothingIsInstalled() throws {
        try write(["model": "opus"])

        HookInstaller.uninstall(at: settingsPath)

        XCTAssertEqual(try read()["model"] as? String, "opus")
    }

    func testUninstallIsSafeWhenSettingsDoNotExist() {
        HookInstaller.uninstall(at: settingsPath)

        XCTAssertFalse(FileManager.default.fileExists(atPath: settingsPath))
    }

    // MARK: - Hand-edited shapes

    /// Claude Code takes a bare object where the schema shows an array, and
    /// people write settings.json by hand. `as? [[String: Any]] ?? []` returned
    /// nil for that shape and the `?? []` then *replaced* the user's entry
    /// instead of appending beside it.
    func testKeepsASingleObjectEntryWrittenByHand() throws {
        let foreign: [String: Any] = [
            "matcher": "Bash",
            "hooks": [["type": "command", "command": "/usr/local/bin/my-hook"]],
        ]
        try write(["hooks": ["PreToolUse": foreign]])

        HookInstaller.install(hookScriptPath: "/Apps/Atelier.app/atelier-hook", at: settingsPath)

        let commands = try entries(for: "PreToolUse", in: read())
            .compactMap { ($0["hooks"] as? [[String: Any]])?.first?["command"] as? String }
        XCTAssertEqual(commands.count, 2, "The hand-written entry must survive alongside ours")
        XCTAssertTrue(commands.contains("/usr/local/bin/my-hook"))
        XCTAssertTrue(commands.contains("/Apps/Atelier.app/atelier-hook"))
    }

    func testUninstallRemovesOurEntryFromASingleObjectShape() throws {
        let ours: [String: Any] = [
            "matcher": "",
            "hooks": [["type": "command", "command": "/Apps/Atelier.app/atelier-hook"]],
        ]
        try write(["hooks": ["Stop": ours]])

        HookInstaller.uninstall(at: settingsPath)

        let settings = try read()
        XCTAssertNil((settings["hooks"] as? [String: Any])?["Stop"])
    }
}

/// Cursor CLI's TUI fires `stop` and `beforeSubmitPrompt` only when a user or
/// project hooks file declares them — a plugin's hooks are ignored by that
/// gate — so the entry has to live in `~/.cursor/hooks.json`, merged.
final class CursorHookInstallerTests: XCTestCase {
    private var directory: URL!
    private var hooksPath: String!
    private let script = "/Apps/Atelier.app/atelier-hook"

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cursor-hook-installer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        hooksPath = directory.appendingPathComponent("hooks.json").path
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        try super.tearDownWithError()
    }

    private func write(_ object: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        try data.write(to: URL(fileURLWithPath: hooksPath))
    }

    private func read() throws -> [String: Any] {
        let data = try Data(contentsOf: URL(fileURLWithPath: hooksPath))
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func commands(for event: String) throws -> [String] {
        let hooks = try XCTUnwrap(try read()["hooks"] as? [String: Any])
        let entries = hooks[event] as? [[String: Any]] ?? []
        return entries.compactMap { $0["command"] as? String }
    }

    func testInstallsStopAndBeforeSubmitPromptWhenTheFileDoesNotExist() throws {
        HookInstaller.Cursor.install(hookScriptPath: script, at: hooksPath)

        XCTAssertEqual(try read()["version"] as? Int, 1)
        XCTAssertEqual(try commands(for: "stop"), ["\(script) --cursor"])
        XCTAssertEqual(try commands(for: "beforeSubmitPrompt"), ["\(script) --cursor"])
    }

    func testInstallIsIdempotent() throws {
        HookInstaller.Cursor.install(hookScriptPath: script, at: hooksPath)
        HookInstaller.Cursor.install(hookScriptPath: script, at: hooksPath)

        XCTAssertEqual(try commands(for: "stop").count, 1)
        XCTAssertEqual(try commands(for: "beforeSubmitPrompt").count, 1)
    }

    /// The file is the user's: their own hooks and keys survive the merge.
    func testKeepsTheUsersOwnHooksAndKeys() throws {
        try write([
            "version": 1,
            "hooks": [
                "stop": [["command": "~/bin/notify-me"]],
                "afterFileEdit": [["command": "~/bin/format"]],
            ],
        ])

        HookInstaller.Cursor.install(hookScriptPath: script, at: hooksPath)

        XCTAssertEqual(try commands(for: "stop"), ["~/bin/notify-me", "\(script) --cursor"])
        XCTAssertEqual(try commands(for: "afterFileEdit"), ["~/bin/format"])
    }

    /// A script that exists somewhere else on disk, the way another Atelier's
    /// bundled copy does.
    private func liveScript(named name: String) throws -> String {
        let url = directory.appendingPathComponent(name).appendingPathComponent("atelier-hook")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: url)
        return url.path
    }

    /// A debug build in a worktree whose build directory was cleaned leaves an
    /// entry every Cursor session runs and fails on. Any build replaces it.
    func testAnEntryWhoseScriptIsGoneIsReplaced() throws {
        try write(["version": 1, "hooks": ["stop": [["command": "/gone/worktree/atelier-hook --cursor"]]]])

        HookInstaller.Cursor.install(hookScriptPath: script, at: hooksPath, reclaimsLiveEntries: false)

        XCTAssertEqual(try commands(for: "stop"), ["\(script) --cursor"])
    }

    /// The release app owns the global file: a live entry another copy of
    /// Atelier left — a debug build, most often — is taken back.
    func testTheReleaseBuildReclaimsALiveEntryAtAnotherPath() throws {
        let other = try liveScript(named: "debug")
        try write(["version": 1, "hooks": ["stop": [["command": "\(other) --cursor"]]]])

        HookInstaller.Cursor.install(hookScriptPath: script, at: hooksPath, reclaimsLiveEntries: true)

        XCTAssertEqual(try commands(for: "stop"), ["\(script) --cursor"])
    }

    /// A debug build never displaces a live entry. If it did, debug and release
    /// running side by side would fight over the file, and a debug launch after
    /// the release app would put a worktree path back.
    func testADebugBuildLeavesALiveEntryAtAnotherPathAlone() throws {
        let other = try liveScript(named: "release")
        try write(["version": 1, "hooks": ["stop": [["command": "\(other) --cursor"]]]])

        HookInstaller.Cursor.install(hookScriptPath: script, at: hooksPath, reclaimsLiveEntries: false)

        XCTAssertEqual(try commands(for: "stop"), ["\(other) --cursor"])
    }

    /// A command that needs a shell to resolve cannot be checked on disk, so
    /// it is treated as live rather than replaced.
    func testACommandWhoseScriptCannotBeCheckedStands() throws {
        try write(["version": 1, "hooks": ["stop": [["command": "~/bin/atelier-hook --cursor"]]]])

        HookInstaller.Cursor.install(hookScriptPath: script, at: hooksPath, reclaimsLiveEntries: false)

        XCTAssertEqual(try commands(for: "stop"), ["~/bin/atelier-hook --cursor"])
    }

    func testAQuotedPathIsReadBackWhole() throws {
        let other = try liveScript(named: "My Atelier")
        try write(["version": 1, "hooks": ["stop": [["command": "\"\(other)\" --cursor"]]]])

        HookInstaller.Cursor.install(hookScriptPath: script, at: hooksPath, reclaimsLiveEntries: false)

        XCTAssertEqual(try commands(for: "stop"), ["\"\(other)\" --cursor"], "the quoted path exists, so it is live")
    }

    /// Ours is the one kept when several Atelier entries piled up, and the
    /// user's own commands stay where they were.
    func testDuplicateAtelierEntriesCollapseToOneAndForeignOnesStay() throws {
        try write(["version": 1, "hooks": ["stop": [
            ["command": "/gone/a/atelier-hook --cursor"],
            ["command": "~/bin/notify-me"],
            ["command": "/gone/b/atelier-hook --cursor"],
        ]]])

        HookInstaller.Cursor.install(hookScriptPath: script, at: hooksPath, reclaimsLiveEntries: true)

        XCTAssertEqual(try commands(for: "stop"), ["~/bin/notify-me", "\(script) --cursor"])
    }

    /// A user's command that merely mentions something else is never ours,
    /// however stale its path.
    func testAForeignEntryIsNeverReplaced() throws {
        try write(["version": 1, "hooks": ["stop": [["command": "/gone/bin/notify-me --cursor"]]]])

        HookInstaller.Cursor.install(hookScriptPath: script, at: hooksPath, reclaimsLiveEntries: true)

        XCTAssertEqual(try commands(for: "stop"), ["/gone/bin/notify-me --cursor", "\(script) --cursor"])
    }

    func testRefusesToOverwriteAFileThatIsNotJSON() throws {
        try Data("{ not json".utf8).write(to: URL(fileURLWithPath: hooksPath))

        HookInstaller.Cursor.install(hookScriptPath: script, at: hooksPath)

        XCTAssertEqual(try String(contentsOfFile: hooksPath, encoding: .utf8), "{ not json")
    }

    func testAPathWithASpaceIsQuoted() throws {
        HookInstaller.Cursor.install(hookScriptPath: "/Apps/My Atelier.app/atelier-hook", at: hooksPath)

        XCTAssertEqual(try commands(for: "stop"), ["\"/Apps/My Atelier.app/atelier-hook\" --cursor"])
    }

    /// The same three properties as the Claude writer: a dotfiles symlink
    /// stays a link, a private file stays private, and paths are not escaped.
    func testASymlinkedFileStaysALinkKeepsItsModeAndIsNotEscaped() throws {
        let target = directory.appendingPathComponent("dotfiles/cursor-hooks.json")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["version": 1]).write(to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        try FileManager.default.createSymbolicLink(atPath: hooksPath, withDestinationPath: target.path)

        HookInstaller.Cursor.install(hookScriptPath: script, at: hooksPath)

        let link = try FileManager.default.attributesOfItem(atPath: hooksPath)
        XCTAssertEqual(link[.type] as? FileAttributeType, .typeSymbolicLink)
        let targetAttributes = try FileManager.default.attributesOfItem(atPath: target.path)
        XCTAssertEqual((targetAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let text = try String(contentsOf: target, encoding: .utf8)
        XCTAssertTrue(text.contains("\(script) --cursor"), text)
    }

    func testUninstallRemovesOnlyOurEntries() throws {
        try write(["version": 1, "hooks": ["stop": [["command": "~/bin/notify-me"]]]])
        HookInstaller.Cursor.install(hookScriptPath: script, at: hooksPath)

        HookInstaller.Cursor.uninstall(at: hooksPath)

        XCTAssertEqual(try commands(for: "stop"), ["~/bin/notify-me"])
        let hooks = try XCTUnwrap(try read()["hooks"] as? [String: Any])
        XCTAssertNil(hooks["beforeSubmitPrompt"])
    }
}
