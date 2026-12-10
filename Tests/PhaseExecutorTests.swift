// ABOUTME: Tests for running a headless process-compose phase to completion.
// ABOUTME: Uses a real process-compose when present; skips cleanly when absent.

@testable import Atelier
import XCTest

final class PhaseExecutorTests: XCTestCase {
    private var dir: URL!
    private var projectDir: URL!
    private var binary = ""
    private let workstreamID = UUID()

    /// How old a socket has to be before the sweep below will take it as
    /// abandoned. A server this file spawns lives seconds — every config here
    /// finishes well inside the 60s `runDispose` deadline — so ten minutes is
    /// two orders of magnitude of headroom, chosen from the side that matters:
    /// under-waiting kills a *live* server belonging to somebody else.
    private static let orphanedSocketAge: TimeInterval = 600

    /// Sweeping is once per test *process*, not once per test. The sweep exists
    /// to clear what an earlier, dead host left behind; repeating it before each
    /// test would buy nothing and widen the window in which it can misfire.
    private static let sweptOrphanedServers = NSLock()
    private nonisolated(unsafe) static var hasSweptOrphanedServers = false

    override func setUpWithError() throws {
        try super.setUpWithError()
        guard let found = ProcessCompose.Settings.searchPaths.first(where: {
            FileManager.default.isExecutableFile(atPath: $0)
        }) else {
            throw XCTSkip("process-compose is not installed")
        }
        binary = found
        Self.sweepOrphanedServersOnce(binary: found)
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        projectDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        // `shutDownWhenDone: false` deliberately leaves the control server up, so
        // any test that spawns one has to be sure it is gone even if it failed
        // early.
        for phase in [ProcessCompose.Phase.dispose] {
            ProcessCompose.PhaseExecutor.shutDown(
                binary: binary,
                socketPath: ProcessCompose.PhaseRunner.socketPath(for: workstreamID, phase: phase),
                workingDirectory: FileManager.default.temporaryDirectory.path
            )
        }
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.removeItem(at: projectDir)
        try? FileManager.default.removeItem(atPath: ProcessCompose.PhaseRunner.socketPath(for: workstreamID, phase: .dispose))
        super.tearDown()
    }

    /// Shut down any phase server an earlier test host abandoned.
    ///
    /// `up --keep-project` outlives its processes on purpose, so a host that
    /// never reaches `tearDown` — killed mid-run, crashed, or cancelled — leaves
    /// a `process-compose` alive with PPID 1 holding a socket under the test
    /// cache directory. Production self-heals twice over (`PhaseExecutor.run`
    /// shuts the socket's server down before spawning, and `stopAllServers`
    /// runs on quit) but neither reaches here: `stopAllServers` is guarded off
    /// under XCTest, and `run`'s pre-spawn shutdown only ever addresses the one
    /// socket it is about to bind. An audit found eight of these live at once,
    /// the oldest three weeks old and two still naming a namespace that no
    /// longer exists.
    ///
    /// **The age filter is the load-bearing part, not prudence.** Several test
    /// hosts run at once on a developer's machine — that is what makes the two
    /// known flakes in this suite flake — and every one of them resolves the
    /// same `socketDirectory`, because `AppConstants.cacheDirectory` keys on
    /// `isRunningXCTest()` and not on the process. An unfiltered sweep would
    /// therefore `down` a sibling host's server mid-test, and the failure it
    /// caused would land over there, look like a bug in the code under test, and
    /// have nothing pointing back at this function.
    ///
    /// **What it cannot reach**, stated rather than papered over: a server whose
    /// socket file is already gone. `PhaseExecutor.shutDown` removes the file
    /// after `down` whether or not `down` succeeded, so a `down` that hits its
    /// deadline orphans its server unreachably. The only handle left on one of
    /// those is a machine-wide match on the command line, which is exactly the
    /// sibling-killing this filter exists to avoid — so it is left alone, and
    /// `pkill -f process-compose` stays a thing a human does knowingly.
    private static func sweepOrphanedServersOnce(binary: String) {
        sweptOrphanedServers.lock()
        defer { sweptOrphanedServers.unlock() }
        guard !hasSweptOrphanedServers else { return }
        hasSweptOrphanedServers = true

        // Never a literal: `socketDirectory` resolves to the test cache
        // directory only because `isRunningXCTest()` is true in this process,
        // and a hardcoded path would silently stop agreeing with it.
        let directory = ProcessCompose.PhaseRunner.socketDirectory
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }

        let cutoff = Date().addingTimeInterval(-orphanedSocketAge)
        for name in names where name.hasSuffix(".sock") {
            let socket = directory.appendingPathComponent(name)
            // A unix socket's mtime is set when the server binds it, so it dates
            // the server rather than the file's creation.
            guard let modified = try? socket.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate,
                modified < cutoff
            else { continue }

            // The working directory only has to exist; `down` addresses the
            // server by socket.
            ProcessCompose.PhaseExecutor.shutDown(
                binary: binary,
                socketPath: socket.path,
                workingDirectory: FileManager.default.temporaryDirectory.path
            )
        }
    }

    private func writeConfig(_ body: String) throws -> ProcessCompose.Config {
        let path = dir.appendingPathComponent("execution.process-compose.yaml")
        try body.write(to: path, atomically: true, encoding: .utf8)
        return ProcessCompose.Config(path: path.path)
    }

    private func runDispose(
        _ config: ProcessCompose.Config,
        environment: [String: String] = [:]
    ) -> ProcessCompose.PhaseExecutor.Outcome {
        ProcessCompose.PhaseExecutor.run(
            phase: .dispose,
            config: config,
            binary: binary,
            workstreamID: workstreamID,
            workingDirectory: dir.path,
            environment: environment,
            // Deliberately short. Every config here finishes in seconds, and
            // the production deadline (`Timeout.install`, half an hour) would
            // wedge the suite if one of them ever did not.
            timeout: 60
        )
    }

    /// C1, end to end: the phase's own processes must be able to read the
    /// workstream's variables. They could not — `ProcessCompose.PhaseExecutor` built the child
    /// environment from `ProcessInfo` plus a `PATH` override, so `dispose`
    /// and `dispose` saw no `ATELIER_*` and nothing from `ports.yaml`, while
    /// `prepare` and `execute` in a Ghostty surface saw all of it.
    ///
    /// Written with `$$`, not `$`: process-compose runs a command body through
    /// envsubst before the shell sees it, so a single `$` would be substituted
    /// away at config load and the shell would receive an empty string. That is
    /// the failure this test would otherwise have reported as "no environment".
    func testDisposeProcessesSeeTheWorkstreamEnvironment() throws {
        let config = try writeConfig("""
        version: "0.5"
        processes:
          record:
            namespace: dispose
            command: sh -c 'echo "$$ATELIER_WORKTREE_DIR" > seen-dir.txt; echo "$$BFF_PORT" > seen-port.txt'
            availability: { restart: "no" }
        """)

        XCTAssertEqual(
            runDispose(config, environment: [
                "ATELIER_WORKTREE_DIR": dir.path,
                "BFF_PORT": "41476",
            ]),
            .succeeded
        )

        let seenDir = try String(contentsOf: dir.appendingPathComponent("seen-dir.txt"), encoding: .utf8)
        let seenPort = try String(contentsOf: dir.appendingPathComponent("seen-port.txt"), encoding: .utf8)
        XCTAssertEqual(seenDir.trimmingCharacters(in: .whitespacesAndNewlines), dir.path)
        XCTAssertEqual(seenPort.trimmingCharacters(in: .whitespacesAndNewlines), "41476")
    }

    /// Succeeding is not just an exit code: the processes must actually have run
    /// in the worktree, so this asserts on the side effect rather than on the
    /// report alone.
    func testSucceedingDisposeRunsInTheWorktree() throws {
        let config = try writeConfig("""
        version: "0.5"
        processes:
          ok:
            namespace: dispose
            command: sh -c 'touch dispose-marker'
            availability: { restart: "no" }
        """)

        XCTAssertEqual(runDispose(config), .succeeded)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: dir.appendingPathComponent("dispose-marker").path),
            "dispose must run with the worktree as its working directory"
        )
    }

    /// The only shape that reaches dispose in production until config
    /// approval exists: a config the user placed in the project directory,
    /// named with `-f` rather than discovered. It is worth its own test because
    /// it is the one case where the config's directory and the working
    /// directory differ — so the marker landing in the worktree proves the
    /// working directory is inherited rather than taken from the config's
    /// location, which the discovery-style tests cannot distinguish. It also
    /// exercises `-f`, `--keep-project`, and `-n` together.
    func testProjectDirectoryConfigRunsInTheWorktreeNotTheProject() throws {
        let path = projectDir.appendingPathComponent("execution.process-compose.yaml")
        try """
        version: "0.5"
        processes:
          ok:
            namespace: dispose
            command: sh -c 'touch dispose-marker'
            availability: { restart: "no" }
        """.write(to: path, atomically: true, encoding: .utf8)
        let config = ProcessCompose.Config(path: path.path)

        XCTAssertEqual(runDispose(config), .succeeded)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: dir.appendingPathComponent("dispose-marker").path),
            "dispose must run in the worktree"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: projectDir.appendingPathComponent("dispose-marker").path),
            "dispose must not run in the project directory"
        )
    }

    /// With `availability.restart: exit_on_failure` the project shuts itself
    /// down and propagates the exit code, so the server is gone before it can
    /// be asked anything — the spawned command's own status is all there is.
    func testFailingDisposeReportsFailure() throws {
        let config = try writeConfig("""
        version: "0.5"
        processes:
          bad:
            namespace: dispose
            command: sh -c 'echo boom >&2; exit 3'
            availability: { restart: "exit_on_failure" }
        """)

        let outcome = runDispose(config)
        guard case let .failed(detail) = outcome else {
            return XCTFail("expected failure, got \(outcome)")
        }
        XCTAssertTrue(detail.contains("boom"), detail)
        // process-compose sets the terminal title even with the TUI off; the
        // escape sequence must not reach a message shown to the user.
        XCTAssertFalse(detail.contains("\u{1B}"), detail)
    }

    /// The case the exit code cannot see. Under the default `restart: "no"`,
    /// `process-compose up` exits 0 even though the process exited 3 — so a
    /// dispose whose command failed would look exactly like one that worked.
    /// `--keep-project` holds the control server open past the last process so
    /// the real exit code can be read from the API, which is the only thing
    /// that makes this reportable. If this test ever passes by reporting
    /// success, the failure reporting has silently gone.
    func testFailureWithoutAnExitPolicyIsStillReported() throws {
        let config = try writeConfig("""
        version: "0.5"
        processes:
          installer:
            namespace: dispose
            command: sh -c 'exit 3'
            availability: { restart: "no" }
        """)

        let outcome = runDispose(config)
        guard case let .failed(detail) = outcome else {
            return XCTFail("expected failure, got \(outcome)")
        }
        XCTAssertTrue(detail.contains("installer"), detail)
        XCTAssertTrue(detail.contains("3"), detail)
    }

    /// A process whose dependency failed is `Skipped`, which is terminal — the
    /// poll must finish rather than wait out the deadline on it.
    func testFailedDependencyDoesNotStall() throws {
        let config = try writeConfig("""
        version: "0.5"
        processes:
          first:
            namespace: dispose
            command: sh -c 'exit 4'
            availability: { restart: "no" }
          second:
            namespace: dispose
            command: sh -c 'touch should-not-exist'
            depends_on: { first: { condition: process_completed_successfully } }
            availability: { restart: "no" }
        """)

        let outcome = runDispose(config)
        guard case let .failed(detail) = outcome else {
            return XCTFail("expected failure, got \(outcome)")
        }
        XCTAssertTrue(detail.contains("first"), detail)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: dir.appendingPathComponent("should-not-exist").path)
        )
    }

    /// A config with no processes in the namespace is not an error — most
    /// projects will not use every phase. It must also never be *run*:
    /// `process-compose up -n` on an empty namespace does not exit, it idles
    /// forever, so skipping is what keeps this bounded.
    func testAbsentNamespaceIsSkipped() throws {
        let config = try writeConfig("""
        version: "0.5"
        processes:
          web:
            namespace: execute
            command: sh -c 'exit 0'
        """)

        XCTAssertEqual(runDispose(config), .skipped)
    }

    /// A config that predates namespaces entirely declares none, so every phase
    /// is skipped rather than hanging on an empty namespace.
    func testConfigWithNoNamespacesIsSkipped() throws {
        let config = try writeConfig("""
        version: "0.5"
        processes:
          web:
            command: sh -c 'exit 0'
        """)

        XCTAssertEqual(runDispose(config), .skipped)
    }

    /// A namespace given as a list is legal process-compose and undecodable by
    /// the Yams shape used to find namespaces, so presence comes back
    /// `.unknown`. The phase runs — refusing would silently skip work a project
    /// may really have declared — and the running project's own answer, zero
    /// processes in the namespace, ends it as a skip. Reporting a timeout here
    /// would blame a project that has no dispose at all.
    func testUnparseableConfigWithNoDisposeIsSkippedNotTimedOut() throws {
        let config = try writeConfig("""
        version: "0.5"
        processes:
          web:
            namespace: [execute, other]
            command: sh -c 'exit 0'
        """)
        XCTAssertEqual(config.namespacePresence("dispose"), .unknown)

        let started = Date()
        XCTAssertEqual(runDispose(config), .skipped)
        XCTAssertLessThan(Date().timeIntervalSince(started), 30, "must not wait out the deadline")
    }

    /// Regression guard: `run` must stay callable without the
    /// `selectedProcesses`/`shutDownWhenDone` arguments. Reaches `.skipped`
    /// honestly, via a real config with no processes in the `dispose` namespace — a nonexistent config path
    /// would instead yield `.unknown` presence, which spawns on a shortened
    /// budget rather than returning early, asserting the right outcome for
    /// the wrong reason.
    func test_run_defaultsKeepDisposeCallableUnchanged() throws {
        let config = try writeConfig("""
        version: "0.5"
        processes:
          web:
            namespace: execute
            command: sh -c 'exit 0'
        """)

        let outcome = ProcessCompose.PhaseExecutor.run(
            phase: .dispose,
            config: config,
            binary: binary,
            workstreamID: workstreamID,
            workingDirectory: dir.path,
            environment: [:],
            timeout: 60
        )

        XCTAssertEqual(outcome, .skipped)
    }

    // MARK: - Holding the server open, and scoping a run to named processes

    /// `shutDownWhenDone: false` must genuinely hold the control server open
    /// after the namespace has finished — that window is the only place a caller
    /// can read per-process exit codes and logs.
    ///
    /// **No production caller passes false today.** The `verify` namespace did,
    /// and verification no longer runs through process-compose; this is kept as
    /// the only coverage of a parameter that is one `--keep-project` away from
    /// silently not working for whoever needs it next.
    func test_run_holdingTheServerOpenLeavesTheLogsAndExitCodesReadable() throws {
        let config = try writeConfig("""
        version: "0.5"
        processes:
          rspec:
            namespace: dispose
            command: sh -c 'echo "1 example, 1 failure"; exit 4'
            availability: { restart: "no" }
        """)
        let socketPath = ProcessCompose.PhaseRunner.socketPath(for: workstreamID, phase: .dispose)

        let outcome = ProcessCompose.PhaseExecutor.run(
            phase: .dispose, config: config, binary: binary, workstreamID: workstreamID,
            workingDirectory: dir.path, environment: [:], timeout: 60,
            selectedProcesses: [], shutDownWhenDone: false
        )
        XCTAssertEqual(outcome, .failed("rspec exited with code 4."))

        // `isServerListening` connects, where `fileExists` would only prove a
        // stale socket file was left behind — a different question, per the
        // client's own note.
        XCTAssertTrue(
            ProcessCompose.Client.isServerListening(atSocketPath: socketPath),
            "the control server must outlive the namespace when shutDownWhenDone is false"
        )
        let client = ProcessCompose.Client(socketPath: socketPath)
        let entry = try XCTUnwrap(client.processesSync().first { $0.name == "rspec" })
        XCTAssertEqual(entry.status, "Completed")
        XCTAssertEqual(entry.exitCode, 4)
        // And the per-process log, which is the half that has no other source.
        let logs = try awaitLogs(client: client, name: "rspec")
        XCTAssertTrue(logs.contains { $0.contains("1 example, 1 failure") }, "\(logs)")

        ProcessCompose.PhaseExecutor.shutDown(
            binary: binary, socketPath: socketPath, workingDirectory: dir.path
        )
        XCTAssertFalse(ProcessCompose.Client.isServerListening(atSocketPath: socketPath))
    }

    // MARK: - The socket is the only handle on a server

    /// **A `down` that does not succeed must leave the socket file.** It used to
    /// be removed either way, which orphans a server unreachably: the socket is
    /// the only handle anything has on a phase server, so after a `down` that hit
    /// its deadline neither a later `shutDown`, nor `stopAllServers` at quit, nor
    /// the next run's pre-spawn `shutDown` could ever address it again.
    ///
    /// Driven with a socket file that no server is behind, because that reaches
    /// the same branch — `down` fails — without having to wedge a real server past
    /// its deadline. The assertion is about what `shutDown` does with a refusal,
    /// which is identical in both cases.
    func test_shutDown_leavesTheSocketWhenDownDoesNotSucceed() {
        ProcessCompose.PhaseRunner.ensureSocketDirectory()
        let socketPath = ProcessCompose.PhaseRunner.socketPath(for: UUID(), phase: .dispose)
        FileManager.default.createFile(atPath: socketPath, contents: Data())
        addTeardownBlock { try? FileManager.default.removeItem(atPath: socketPath) }

        let confirmed = ProcessCompose.PhaseExecutor.shutDown(
            binary: binary, socketPath: socketPath, workingDirectory: dir.path
        )

        XCTAssertFalse(confirmed, "a down against nothing must not report the server stopped")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: socketPath),
            "the socket was unlinked after an unconfirmed down; a live server there would now be unreachable"
        )
    }

    /// The other direction, so the fix cannot be "never unlink": a `down` the
    /// server acknowledges still clears the path.
    func test_shutDown_removesTheSocketWhenTheServerStops() throws {
        let config = try writeConfig("""
        processes:
          quick:
            command: "true"
            namespace: dispose
        """)
        let socketPath = ProcessCompose.PhaseRunner.socketPath(for: workstreamID, phase: .dispose)
        _ = ProcessCompose.PhaseExecutor.run(
            phase: .dispose, config: config, binary: binary,
            workstreamID: workstreamID, workingDirectory: dir.path,
            environment: [:], timeout: 20,
            selectedProcesses: [], shutDownWhenDone: false
        )

        let confirmed = ProcessCompose.PhaseExecutor.shutDown(
            binary: binary, socketPath: socketPath, workingDirectory: dir.path
        )

        XCTAssertTrue(confirmed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))
    }

    // `selectedProcesses` has no `PhaseExecutor` test any more, and should not get
    // one back. It now applies to `execute` alone — `PhaseRunner.command` narrowed
    // to that phase when `verify` was removed — and `execute` is the interactive
    // phase, which runs through `PhaseRunner.startCommand` in a terminal surface
    // rather than through this type at all. A test here can therefore only ask a
    // headless phase to honour a selection it deliberately ignores.
    // `Tests/PhaseRunnerTests.swift` covers the plumbing at the level that has it:
    // `testSelectedProcessesAreAppended` and `testSelectionIsIgnoredForOtherPhases`.

    /// `logs` is async and the tests around it are not, and the log is written
    /// by the process rather than by the manager, so it can lag the exit code by
    /// a moment. Polls briefly rather than asserting on the first read.
    private func awaitLogs(client: ProcessCompose.Client, name: String) throws -> [String] {
        let deadline = Date().addingTimeInterval(5)
        var lines: [String] = []
        repeat {
            let box = LogBox()
            let waited = DispatchSemaphore(value: 0)
            Task {
                box.lines = try? await client.logs(name: name, tail: 200)
                waited.signal()
            }
            _ = waited.wait(timeout: .now() + 5)
            lines = box.lines ?? []
            if !lines.isEmpty {
                return lines
            }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < deadline
        return lines
    }

    private final class LogBox: @unchecked Sendable {
        var lines: [String]?
    }
}

/// How a finished phase is turned into a report. No binary needed, so these run
/// everywhere — including the branch where the poll and the spawned command
/// disagree, which is the one that has been got wrong.
final class PhaseOutcomeReportingTests: XCTestCase {
    private func output(_ status: Int32, _ stdout: String = "") -> ProcessRunner.Output {
        ProcessRunner.Output(status: status, stdout: Data(stdout.utf8), stderr: Data())
    }

    private func outcome(
        _ poll: ProcessCompose.PhaseExecutor.PollResult,
        _ output: ProcessRunner.Output?
    ) -> ProcessCompose.PhaseExecutor.Outcome {
        ProcessCompose.PhaseExecutor.outcome(for: .dispose, poll: poll, output: output)
    }

    /// The regression guard. A nil status means `down` did not land inside the
    /// shutdown grace — nothing about the work. The poll watched every process
    /// exit zero, so reporting "did not finish in time" here would call a
    /// dispose that demonstrably succeeded a failure.
    func testSlowShutdownDoesNotTurnASuccessIntoATimeout() {
        XCTAssertEqual(outcome(.finished([]), nil), .succeeded)
    }

    func testCleanPollAndCleanCommandSucceeds() {
        XCTAssertEqual(outcome(.finished([]), output(0)), .succeeded)
    }

    /// Every process clean but the command itself refused — an unparseable
    /// config, say. That is still a real failure.
    func testCleanPollWithAFailingCommandIsAFailure() {
        guard case let .failed(detail) = outcome(.finished([]), output(1, "invalid config")) else {
            return XCTFail("expected a failure")
        }
        XCTAssertTrue(detail.contains("invalid config"), detail)
    }

    func testFailedProcessesAreNamedWithTheirCodes() {
        guard case let .failed(detail) = outcome(.finished([("installer", 3)]), nil) else {
            return XCTFail("expected a failure")
        }
        XCTAssertTrue(detail.contains("installer"), detail)
        XCTAssertTrue(detail.contains("3"), detail)
    }

    /// The server went away without answering, so the command's status is the
    /// only evidence there is — and its absence really does mean it was killed.
    func testServerGoneWithNoStatusIsATimeout() {
        guard case let .failed(detail) = outcome(.serverGone, nil) else {
            return XCTFail("expected a failure")
        }
        XCTAssertTrue(detail.contains("did not finish in time"), detail)
    }

    func testServerGoneAfterANonZeroExitIsAFailure() {
        guard case let .failed(detail) = outcome(.serverGone, output(3, "boom")) else {
            return XCTFail("expected a failure")
        }
        XCTAssertTrue(detail.contains("boom"), detail)
    }

    func testServerGoneAfterACleanExitSucceeds() {
        XCTAssertEqual(outcome(.serverGone, output(0)), .succeeded)
    }

    // MARK: - Waiting for the spawned command's status

    /// A locked handoff, so the "arrives late" test can store from one thread and
    /// read from the one under test. Mirrors `PhaseExecutor`'s own `OutputBox`,
    /// which is private to it.
    private final class LateCaptureBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: ProcessRunner.Output?

        func store(_ output: ProcessRunner.Output) {
            lock.lock()
            defer { lock.unlock() }
            value = output
        }

        func read() -> ProcessRunner.Output? {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    private func settled(
        _ poll: ProcessCompose.PhaseExecutor.PollResult,
        finished: DispatchSemaphore,
        grace: TimeInterval,
        read: () -> ProcessRunner.Output?
    ) -> ProcessRunner.Output? {
        ProcessCompose.PhaseExecutor.settledOutput(
            poll: poll, phase: .dispose, finished: finished, grace: grace, read: read
        )
    }

    /// The bug. With `shutDownWhenDone: false` — the `verify` path — nothing
    /// waited for the capture thread, so a namespace that shut itself down
    /// (`restart: exit_on_failure`) reached `outcome` with a nil status purely
    /// because the store had not happened yet, and was persisted as a timeout that
    /// never happened. The status arriving a moment later must be the report.
    func test_serverGone_waitsForACaptureThatArrivesLate() {
        let box = LateCaptureBox()
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
            box.store(self.output(3, "boom"))
            finished.signal()
        }

        let waited = settled(.serverGone, finished: finished, grace: 5, read: box.read)

        guard case let .failed(detail) = outcome(.serverGone, waited) else {
            return XCTFail("expected a failure")
        }
        XCTAssertTrue(detail.contains("boom"), detail)
        XCTAssertFalse(detail.contains("did not finish in time"), detail)
    }

    /// The other half: a status that genuinely never lands is still reported, and
    /// only after the wait actually happened. The elapsed assertion is what gives
    /// this teeth — the wording alone is what a nil produced *without* waiting
    /// yields too, so deleting the wait would leave the message untouched.
    func test_serverGone_withACaptureThatNeverArrivesReportsAfterWaiting() {
        let finished = DispatchSemaphore(value: 0)
        let grace: TimeInterval = 0.2

        let start = Date()
        let waited = settled(.serverGone, finished: finished, grace: grace, read: { nil })
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertNil(waited)
        XCTAssertGreaterThanOrEqual(elapsed, grace)
        guard case let .failed(detail) = outcome(.serverGone, waited) else {
            return XCTFail("expected a failure")
        }
        XCTAssertTrue(detail.contains("did not finish in time"), detail)
    }

    /// The read comes before the `.serverGone` guard, and it has to: the common
    /// way to reach `.serverGone` is `up` exiting before it ever listened, where
    /// the capture stored before it signalled and the result is already there.
    /// The semaphore here is never signalled, so a guard-first version would sit
    /// out the whole grace and turn the fastest failure there is into the slowest.
    func test_serverGone_withACaptureAlreadyStoredDoesNotWait() {
        let finished = DispatchSemaphore(value: 0)

        let start = Date()
        let waited = settled(.serverGone, finished: finished, grace: 5, read: { self.output(1, "invalid config") })
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertLessThan(elapsed, 1)
        guard case let .failed(detail) = outcome(.serverGone, waited) else {
            return XCTFail("expected a failure")
        }
        XCTAssertTrue(detail.contains("invalid config"), detail)
    }

    /// `.finished` keeps its nil-tolerance untouched, and pays nothing for it: the
    /// poll watched every process end, so there is no status worth waiting for.
    func test_finished_doesNotWaitForAStatusItDoesNotNeed() {
        let finished = DispatchSemaphore(value: 0)

        let start = Date()
        let waited = settled(.finished([]), finished: finished, grace: 5, read: { nil })
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertLessThan(elapsed, 1)
        XCTAssertNil(waited)
        XCTAssertEqual(outcome(.finished([]), waited), .succeeded)
    }

    /// And `.finished` still sees a status that *did* land, so a clean poll with a
    /// refused config is a failure as before. A version that guarded on
    /// `.serverGone` before reading would drop this and report success.
    func test_finished_stillSeesALandedFailingStatus() {
        let finished = DispatchSemaphore(value: 0)

        let waited = settled(.finished([]), finished: finished, grace: 5, read: { self.output(1, "invalid config") })

        guard case let .failed(detail) = outcome(.finished([]), waited) else {
            return XCTFail("expected a failure")
        }
        XCTAssertTrue(detail.contains("invalid config"), detail)
    }

    func testEmptyNamespaceIsSkipped() {
        XCTAssertEqual(outcome(.namespaceEmpty, output(0)), .skipped)
    }

    func testTimeoutIsReportedAsOne() {
        guard case let .failed(detail) = outcome(.timedOut, nil) else {
            return XCTFail("expected a failure")
        }
        XCTAssertTrue(detail.contains("did not finish in time"), detail)
    }

    // MARK: - Quit-time server sweep

    /// A directory of this test's own. The default sweep directory is the
    /// `atelier-tests` cache that every concurrent test host on the machine
    /// shares, and `/usr/bin/true down` "succeeds", so sweeping the default
    /// deleted the live sockets of sibling worktrees' tests mid-run.
    private func makeSweepDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sweep-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    /// `shutDown` deletes the socket path whether or not the `down` succeeded,
    /// so the files disappearing is the observable proof that the sweep visited
    /// every one. `/usr/bin/true` stands in for the binary: this asserts the
    /// iteration, not process-compose's behaviour.
    func testStopAllServersVisitsEverySocket() throws {
        let directory = try makeSweepDirectory()
        let sockets = (0 ..< 3).map { directory.appendingPathComponent("sweep-\($0).sock") }
        let ignored = directory.appendingPathComponent("not-a-socket.txt")
        for url in sockets + [ignored] {
            try Data("x".utf8).write(to: url)
        }

        ProcessCompose.PhaseExecutor.stopAllServers(binary: "/usr/bin/true", in: directory, timeout: 10)

        for url in sockets {
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: url.path),
                "\(url.lastPathComponent) should have been swept"
            )
        }
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: ignored.path),
            "only .sock paths are servers; other files must be left alone"
        )
    }

    /// The guard for the isolation itself: a socket in the shared default
    /// directory — standing in for a sibling test host's live server — must
    /// survive a sweep pointed elsewhere.
    func testStopAllServersLeavesTheSharedDirectoryAlone() throws {
        let directory = try makeSweepDirectory()
        try Data("x".utf8).write(to: directory.appendingPathComponent("mine.sock"))
        ProcessCompose.PhaseRunner.ensureSocketDirectory()
        let sibling = ProcessCompose.PhaseRunner.socketDirectory
            .appendingPathComponent("sibling-\(UUID().uuidString).sock")
        try Data("x".utf8).write(to: sibling)
        defer { try? FileManager.default.removeItem(at: sibling) }

        ProcessCompose.PhaseExecutor.stopAllServers(binary: "/usr/bin/true", in: directory, timeout: 10)

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: sibling.path),
            "a sweep of a test's own directory reached the shared one"
        )
    }

    func testStopAllServersDoesNothingWithNoSockets() throws {
        let directory = try makeSweepDirectory()
        let stray = directory.appendingPathComponent("keep.txt")
        try Data("x".utf8).write(to: stray)

        ProcessCompose.PhaseExecutor.stopAllServers(binary: "/usr/bin/true", in: directory, timeout: 1)

        XCTAssertTrue(FileManager.default.fileExists(atPath: stray.path))
    }

    // MARK: - Which stream explains a failure

    private func output(stdout: String, stderr: String) -> ProcessRunner.Output {
        ProcessRunner.Output(
            status: 1,
            stdout: Data(stdout.utf8),
            stderr: Data(stderr.utf8)
        )
    }

    /// process-compose relays process output on its own stdout and keeps stderr
    /// for its own diagnostics, so stdout is what explains a failure. This
    /// preferred stderr whenever it was non-empty, which CI caught: a runner
    /// with no process-compose config home logs a debug line to stderr, and the
    /// reported detail became that line instead of the failing command's
    /// output.
    func testTheFailureDetailComesFromStdoutWhenBothStreamsHaveText() {
        let detail = ProcessCompose.PhaseExecutor.detail(from: output(
            stdout: "boom",
            stderr: #"{"level":"debug","message":"Path not found for process compose config home"}"#
        ))

        XCTAssertEqual(detail, "boom")
    }

    /// The fallback still matters: if process-compose itself could not run,
    /// there is no process output and stderr is all there is.
    func testTheFailureDetailFallsBackToStderrWhenStdoutIsEmpty() {
        let detail = ProcessCompose.PhaseExecutor.detail(from: output(stdout: "", stderr: "unknown flag: --nope"))

        XCTAssertEqual(detail, "unknown flag: --nope")
    }
}
