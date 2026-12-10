// ABOUTME: Runs Resources/Scripts/atelier-hook itself, with a stand-in curl, to pin what it posts.
// ABOUTME: Covers the --cursor path, whose directory is the only thing that attributes a Cursor event.

@testable import Atelier
import XCTest

@MainActor
final class AtelierHookScriptTests: XCTestCase {
    private var home: URL!
    private var bin: URL!
    private var workspace: URL!
    private var captured: URL!

    private var script: String {
        bundledScript("atelier-hook")
    }

    private func bundledScript(_ name: String) -> String {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/Scripts/\(name)")
            .path
    }

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("atelier-hook-\(UUID().uuidString)")
        home = root.appendingPathComponent("home")
        bin = root.appendingPathComponent("bin")
        workspace = root.appendingPathComponent("worktree")
        captured = root.appendingPathComponent("curl-args")
        let caches = home.appendingPathComponent("Library/Caches/atelier")
        for dir: URL in [caches, bin, workspace] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try "4242".write(to: caches.appendingPathComponent("hook-port"), atomically: true, encoding: .utf8)

        // One argument per line, and stdin saved beside them: the body arrives
        // on stdin (`--data-binary @-`), or as the argument after `-d`.
        let curl = bin.appendingPathComponent("curl")
        try "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$CAPTURE\"\ncat > \"$CAPTURE.stdin\"\n"
            .write(to: curl, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: curl.path)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home.deletingLastPathComponent())
    }

    /// The arguments the stand-in curl was last called with, one per element.
    private func curlArguments() throws -> [String] {
        try String(contentsOf: captured, encoding: .utf8).components(separatedBy: "\n")
    }

    /// Runs the script and returns the JSON body it posted, or nil when it posted nothing.
    private func run(
        _ arguments: [String],
        environment extra: [String: String],
        input: Data = Data(#"{"hook_event_name":"stop","cursor_version":"2026.10.19"}"#.utf8),
        script: String? = nil
    ) throws -> [String: Any]? {
        let script = script ?? self.script
        var environment = [
            "HOME": home.path,
            "PATH": "\(bin.path):/usr/bin:/bin",
            "CAPTURE": captured.path,
        ]
        environment.merge(extra) { _, new in new }
        let output = ProcessRunner.capture(
            executable: "/bin/sh",
            arguments: [script] + arguments,
            environment: environment,
            currentDirectory: workspace,
            standardInput: input,
            timeout: 10
        )
        XCTAssertEqual(output?.status, 0)
        guard let args = try? String(contentsOf: captured, encoding: .utf8) else { return nil }
        let lines = args.components(separatedBy: "\n")
        let body: Data = if let index = lines.firstIndex(of: "--data-binary"), lines[index + 1] == "@-" {
            try Data(contentsOf: URL(fileURLWithPath: captured.path + ".stdin"))
        } else {
            try Data(XCTUnwrap(lines.firstIndex(of: "-d").map { lines[$0 + 1] }).utf8)
        }
        return try JSONSerialization.jsonObject(with: body) as? [String: Any]
    }

    /// Cursor exports no `CLAUDE_PROJECT_DIR`, and the app attributes a hook
    /// event by its directory alone, so the working directory Cursor runs the
    /// hook in is all that ties a Cursor tab's turns to its workstream. Without
    /// it a Cursor peer has no turn state and is never nudged.
    func test_cursor_withoutAProjectDirectory_reportsTheWorkingDirectory() throws {
        let body = try XCTUnwrap(run(["--cursor"], environment: ["ATELIER_SURFACE_ID": "S"]))

        let reported = try XCTUnwrap(body["project_dir"] as? String)
        XCTAssertEqual(
            Workstream.AgentStateTracker.normalize(reported),
            Workstream.AgentStateTracker.normalize(workspace.path)
        )
        XCTAssertEqual(body["surface_id"] as? String, "S")
    }

    /// The fallback is Cursor's alone: a Claude hook with no project directory
    /// is a session outside any workstream, and must stay unattributed rather
    /// than be pinned to wherever it happened to run.
    func test_claude_withoutAProjectDirectory_reportsNone() throws {
        let body = try XCTUnwrap(run([], environment: ["ATELIER_SURFACE_ID": "S"]))

        XCTAssertEqual(body["project_dir"] as? String, "")
    }

    /// Every Cursor session on the machine runs the global entry; only an
    /// Atelier surface has anything to report.
    func test_cursor_outsideAnAtelierSurface_postsNothing() throws {
        XCTAssertNil(try run(["--cursor"], environment: [:]))
    }

    /// A `PostToolUse` for a large file write carries the file in
    /// `tool_input`, and passed as an argument the body hits the kernel's
    /// argument limit: the exec fails, nothing is posted, and the tool bracket
    /// that `PreToolUse` opened never closes. Piped, the size is the
    /// receiver's to judge (`HookEventReceiver.maximumRequestBytes`).
    func test_aBodyLargerThanTheArgumentLimit_isStillPosted() throws {
        let content = String(repeating: "x", count: 1_500_000)
        let input = try JSONSerialization.data(withJSONObject: [
            "hook_event_name": "PostToolUse",
            "tool_name": "Write",
            "tool_input": ["file_path": "/tmp/big", "content": content],
        ])

        let body = try XCTUnwrap(run([], environment: ["CLAUDE_PROJECT_DIR": workspace.path], input: input))

        let event = try XCTUnwrap(body["event_input"] as? [String: Any])
        let toolInput = try XCTUnwrap(event["tool_input"] as? [String: Any])
        XCTAssertEqual((toolInput["content"] as? String)?.count, content.count)
    }

    /// The app publishes a per-launch secret beside the port, and the listener
    /// takes only requests that carry it — any local process can otherwise
    /// reach a loopback port and forge an agent's state.
    func test_theTokenBesideThePort_isSentAsAHeader() throws {
        let tokenFile = home.appendingPathComponent("Library/Caches/atelier/hook-token")
        try "abc123\n".write(to: tokenFile, atomically: true, encoding: .utf8)

        _ = try run([], environment: ["CLAUDE_PROJECT_DIR": workspace.path])

        let args = try curlArguments()
        XCTAssertTrue(args.contains("X-Atelier-Hook-Token: abc123"), args.joined(separator: " "))
    }

    /// An app from before the token writes no file, and must still be reached.
    func test_noTokenFile_sendsNoTokenHeader() throws {
        _ = try run([], environment: ["CLAUDE_PROJECT_DIR": workspace.path])

        let args = try curlArguments()
        XCTAssertFalse(args.contains { $0.hasPrefix("X-Atelier-Hook-Token") }, args.joined(separator: " "))
    }

    /// The status line posts to the same listener, so it carries the same
    /// token — or `HookEventReceiver.requiresToken` could never be turned on
    /// without silently cutting off the context meter's preferred channel.
    func test_theStatusLine_sendsTheTokenToo() throws {
        let tokenFile = home.appendingPathComponent("Library/Caches/atelier/hook-token")
        try "abc123\n".write(to: tokenFile, atomically: true, encoding: .utf8)

        _ = try? run(
            [],
            environment: ["ATELIER_SURFACE_ID": "S"],
            input: Data(#"{"context_window":{}}"#.utf8),
            script: bundledScript("atelier-statusline")
        )

        let args = try curlArguments()
        XCTAssertTrue(args.contains("X-Atelier-Hook-Token: abc123"), args.joined(separator: " "))
    }
}
