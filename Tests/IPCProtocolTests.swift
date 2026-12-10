// ABOUTME: Tests the identity the atelier-mcp helper derives from its own environment.
// ABOUTME: That inheritance is the whole addressing scheme — no config interpolation, no headers.

@testable import Atelier
import XCTest

final class IPCProtocolTests: XCTestCase {
    /// The suite launches real `atelier-mcp` helpers, and a helper finds the app
    /// only through this file. Without an override every suite on the machine
    /// shares one `atelier-tests/ipc.json`, and a stopping server deletes it.
    func test_endpointFile_followsTheTestOverride_underXCTest() {
        let environment = [
            "XCTestConfigurationFilePath": "/tmp/x.xctestconfiguration",
            IPC.Endpoint.testOverrideVariable: "/tmp/private/ipc.json",
        ]
        XCTAssertEqual(IPC.Endpoint.fileURL(environment: environment).path, "/tmp/private/ipc.json")
    }

    /// Outside a test the override is ignored, so it adds nothing a shipping
    /// helper can be steered by.
    func test_endpointFile_ignoresTheOverride_outsideXCTest() {
        let environment = [IPC.Endpoint.testOverrideVariable: "/tmp/private/ipc.json"]
        XCTAssertEqual(
            IPC.Endpoint.fileURL(environment: environment),
            AppConstants.cacheDirectory.appendingPathComponent("ipc.json")
        )
    }

    func test_identity_comesFromTheInheritedEnvironment() {
        let surfaceID = UUID().uuidString
        let workstreamID = UUID().uuidString
        let identity = IPC.ClientIdentity.fromEnvironment([
            "ATELIER_WORKSTREAM_ID": workstreamID,
            "ATELIER_WORKSTREAM": "bold-crimson-parser",
            "ATELIER_PROJECT_DIR": "/repos/atelier",
            "ATELIER_SURFACE_ID": surfaceID,
        ], peerID: "some-peer")

        XCTAssertEqual(identity.workstreamID, workstreamID)
        XCTAssertEqual(identity.workstreamName, "bold-crimson-parser")
        XCTAssertEqual(identity.projectDirectory, "/repos/atelier")
        XCTAssertEqual(identity.surfaceID, surfaceID)
        XCTAssertEqual(identity.peerID, "some-peer")
    }

    func test_identity_outsideAWorkstream_isEmptyRatherThanWrong() {
        let identity = IPC.ClientIdentity.fromEnvironment([:])
        XCTAssertNil(identity.workstreamID)
        XCTAssertNil(identity.projectDirectory)
        XCTAssertNil(identity.surfaceID, "no surface id means pull-only, not a guessed pane")
        XCTAssertNil(identity.peerID)
    }

    func test_framing_splitsOnNewlinesAndKeepsThePartialLine() {
        var buffer = Data("{\"a\":1}\n{\"b\":2}\n{\"c\"".utf8)
        let (lines, remainder) = IPC.Framing.lines(from: buffer)
        XCTAssertEqual(lines.map { String(decoding: $0, as: UTF8.self) }, ["{\"a\":1}", "{\"b\":2}"])
        XCTAssertEqual(String(decoding: remainder, as: UTF8.self), "{\"c\"")

        buffer = remainder
        buffer.append(Data(":3}\n".utf8))
        let (rest, tail) = IPC.Framing.lines(from: buffer)
        XCTAssertEqual(rest.map { String(decoding: $0, as: UTF8.self) }, ["{\"c\":3}"])
        XCTAssertTrue(tail.isEmpty)
    }

    // MARK: - Reply deadlines

    /// The bug this table exists to close: one 15-second socket timeout for
    /// every tool, over a comment claiming every handler was sub-millisecond.
    /// `create_workstream` does not answer until `git worktree add` has, so the
    /// helper gave up while the app was still working and called that a dead
    /// app.
    func test_createWorkstream_outlastsTheWorkItWaitsOn() {
        XCTAssertGreaterThan(
            IPC.Tool.createWorkstream.replyDeadline,
            ProcessRunner.Timeout.userCommand,
            "createWorktree runs git worktree add under userCommand; a shorter deadline here gives up first"
        )
        XCTAssertGreaterThan(
            IPC.Tool.createWorkstream.replyDeadline,
            ProcessRunner.Timeout.userCommand + ProcessRunner.Timeout.network,
            "it fetches the base branch before the worktree add, and both are on the same round trip"
        )
    }

    /// It fetches the story and *then* does everything `create_workstream` does,
    /// so it cannot answer sooner than that tool can.
    func test_createShortcutWorkstream_waitsAtLeastAsLongAsAPlainCreate() {
        XCTAssertGreaterThanOrEqual(
            IPC.Tool.createShortcutWorkstream.replyDeadline,
            IPC.Tool.createWorkstream.replyDeadline,
            "it adds a Shortcut round trip in front of the same worktree work"
        )
    }

    /// Nothing got a *shorter* wait than the single value it replaced. The point
    /// of the split was to stop cutting slow handlers off, not to tighten fast
    /// ones.
    func test_noTool_waitsLessThanTheOldSingleTimeout() {
        for tool in IPC.Tool.allCases {
            XCTAssertGreaterThanOrEqual(tool.replyDeadline, 15, "\(tool.rawValue) waits less than the 15s it used to")
        }
    }

    // MARK: - Replay policy

    /// A replay is a second execution. These are the tools that cannot afford
    /// one — and the list is idempotence, not `surface`: `receive_messages` is
    /// messaging and drains an inbox, `open_editor` is a workspace action and
    /// puts the same file on screen twice.
    func test_toolsThatChangeSomething_areNotReplayed() {
        for tool in [
            IPC.Tool.createWorkstream, .createShortcutWorkstream, .openAgentTab, .startVerification, .sendMessage,
            .broadcast, .receiveMessages, .startExecution,
        ] {
            XCTAssertFalse(tool.isSafeToReplay, "\(tool.rawValue) does something different the second time")
        }
    }

    /// Every workspace *read* stays replayable, so the helper's recovery from a
    /// restarted app is not lost along with the duplicates.
    func test_readsAndRenames_stayReplayable() {
        for tool in [
            IPC.Tool.listPeers, .getPeerStatus, .listTabs, .readReviewComments,
            .checkVerification, .listVerificationChecks, .getSessionCheckpoint,
            .openEditor, .openTab, .requestAttention, .closeTab,
            .listProcesses, .readProcessLogs, .stopExecution,
            .startProcess, .stopProcess, .restartProcess,
            .getInitializationState, .getShortcutStory,
        ] {
            XCTAssertTrue(tool.isSafeToReplay, "\(tool.rawValue) changes nothing by running twice")
        }
        XCTAssertTrue(
            IPC.Tool.registerPeer.isSafeToReplay,
            "the reconnect path replays register_peer by hand to recover the session's identity"
        )
    }

    func test_taskQueueTools_replyDeadlineIsTheFifteenSecondTier() {
        for tool in [IPC.Tool.addTask, .getPendingTasks, .listTasks, .claimTask, .completeTask, .failTask] {
            XCTAssertEqual(tool.replyDeadline, 15, "\(tool.rawValue) is an in-memory actor hop, same tier as the messaging six")
        }
    }

    func test_taskQueueTools_surfaceIsProjectTasks() {
        for tool in [IPC.Tool.addTask, .getPendingTasks, .listTasks, .claimTask, .completeTask, .failTask] {
            XCTAssertEqual(tool.surface, .projectTasks)
        }
    }

    /// `add_task` is a create: the helper mints a fresh request id on every
    /// replay, so a duplicate-path create is a real second execution, not a
    /// provably-safe no-op — the same bucket as `create_workstream`.
    func test_addTask_isNotReplayed() {
        XCTAssertFalse(IPC.Tool.addTask.isSafeToReplay)
    }

    /// The other five are naturally idempotent: same-surface replay is a
    /// defined no-op, different-surface replay is a defined refusal — neither
    /// is a duplicate side effect.
    func test_theOtherFiveTaskQueueTools_areReplayable() {
        for tool in [IPC.Tool.getPendingTasks, .listTasks, .claimTask, .completeTask, .failTask] {
            XCTAssertTrue(tool.isSafeToReplay, "\(tool.rawValue) is idempotent per-surface by construction")
        }
    }

    /// `update_session_checkpoint` is a workspace *action* — it mutates state —
    /// but it is safe to replay by the same idempotence rule `open_editor` is:
    /// overwriting a blob with no version history leaves the same final state
    /// whether it runs once or twice.
    func test_updateSessionCheckpoint_isSafeToReplayDespiteBeingAnAction() {
        XCTAssertEqual(IPC.Tool.updateSessionCheckpoint.surface, .workspaceAction)
        XCTAssertTrue(
            IPC.Tool.updateSessionCheckpoint.isSafeToReplay,
            "an overwrite with no history writes the same bytes twice"
        )
    }

    // MARK: - Execution deadlines

    /// Every execution tool goes through `ProcessCompose.Client`, whose own
    /// request timeout is 15 seconds — which is exactly what the `.immediate`
    /// tier is. A tool on that tier would have the helper abandon a call that
    /// was about to answer, so all seven must outlast it.
    func test_executionTools_outlastTheControlSocketsOwnTimeout() {
        for tool in [
            IPC.Tool.listProcesses, .readProcessLogs, .startProcess, .stopProcess,
            .restartProcess, .startExecution, .stopExecution,
        ] {
            XCTAssertGreaterThan(
                tool.replyDeadline, 15,
                "\(tool.rawValue) would be abandoned while the control socket was still answering"
            )
        }
    }

    /// start_execution is the one non-replayable tool in this group. A replay
    /// during `RunSession`'s socket reclaim runs a second `down` and a second
    /// `beginRun`, and the later one replaces the surface the first built.
    func test_startExecution_isTheOnlyExecutionToolThatIsNotReplayed() {
        XCTAssertFalse(IPC.Tool.startExecution.isSafeToReplay)
    }

    // MARK: - The whiteboard write tools

    /// A create. The helper mints a fresh request id on every replay, so there
    /// is no id the service could use to recognise "I already did this one",
    /// and a replayed create draws the diagram twice. The same rule `add_task`
    /// and `create_workstream` follow.
    func test_whiteboardAdd_isNotReplayed_becauseItIsACreate() {
        XCTAssertFalse(IPC.Tool.whiteboardAdd.isSafeToReplay)
    }

    /// `update` lands the same values twice; an id already gone is success for
    /// `delete`, which is the whole reason it can be replayed at all.
    func test_whiteboardUpdateAndDelete_areReplayable() {
        XCTAssertTrue(IPC.Tool.whiteboardUpdate.isSafeToReplay)
        XCTAssertTrue(IPC.Tool.whiteboardDelete.isSafeToReplay)
    }

    func test_whiteboardWriteTools_areWorkspaceActionsOnTheFifteenSecondTier() {
        for tool in [IPC.Tool.whiteboardAdd, .whiteboardUpdate, .whiteboardDelete] {
            XCTAssertEqual(tool.surface, .workspaceAction, tool.rawValue)
            XCTAssertEqual(tool.replyDeadline, 15, tool.rawValue)
        }
    }

    /// They act on the caller's own workstream, which `.workspaceAction`'s
    /// charter already covers. A fifth `Surface` case would need a trust
    /// argument distinct from the four that exist, and this has none.
    func test_theWhiteboardWriteTools_addNoNewSurface() {
        XCTAssertEqual(IPC.Surface.allCases.count, 4)
    }

    func test_groupNames_matchTheModelsCases() {
        XCTAssertEqual(IPC.groupNames, Workstream.Group.allCases.map(\.rawValue))
    }

    func test_listPeersAndBroadcast_advertiseAnOptionalGroupArgument() {
        for tool in [IPC.Tool.listPeers, .broadcast] {
            let spec = tool.spec.arguments.first { $0.name == "group" }
            XCTAssertEqual(spec?.isRequired, false, "\(tool)")
        }
    }

    // MARK: - Client identity from the environment

    /// A blank value, or a reference a harness left unexpanded, is no value.
    /// Cursor leaves `${env:NAME}` in place when NAME is unset, and a literal
    /// like that read as a surface id would aim a nudge at nothing.
    func test_clientIdentity_readsBlankAndUnexpandedValuesAsAbsent() {
        let identity = IPC.ClientIdentity.fromEnvironment([
            "ATELIER_WORKSTREAM_ID": "abc",
            "ATELIER_WORKSTREAM": "",
            "ATELIER_SURFACE_ID": "${env:ATELIER_SURFACE_ID}",
            "ATELIER_PROJECT_DIR": "${ATELIER_PROJECT_DIR}",
        ])
        XCTAssertEqual(identity.workstreamID, "abc")
        XCTAssertNil(identity.workstreamName)
        XCTAssertNil(identity.surfaceID)
        XCTAssertNil(identity.projectDirectory)
    }

    func test_clientIdentity_carriesThePeerNameASpawnWasGiven() {
        let identity = IPC.ClientIdentity.fromEnvironment(["ATELIER_PEER_NAME": "reviewer"])
        XCTAssertEqual(identity.peerName, "reviewer")
        XCTAssertNil(IPC.ClientIdentity.fromEnvironment([:]).peerName)
    }
}
