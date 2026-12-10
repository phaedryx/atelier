// ABOUTME: Tests the runner's refusals, its independence per check, and its completion pass.
// ABOUTME: Surfaces are stubbed; the wrapper's two state files are real, because they are the evidence.

@testable import Atelier
import os
import XCTest

/// Stands in for `TerminalSurfaceCache`. Records what it was asked to start so a
/// test can assert on the command without a Ghostty app, and can refuse — which is
/// the one failure the runner has to report rather than swallow.
@MainActor
private final class StubSurfaceHost: Verification.SurfaceHosting {
    struct Started: Equatable {
        let id: UUID
        let command: String
        let workingDirectory: String
        let environment: [String: String]
    }

    private(set) var started: [Started] = []
    private(set) var disposed: [UUID] = []
    var refuse = false

    func startSurface(
        id: UUID, command: String, workingDirectory: String, environment: [String: String]
    ) -> Bool {
        guard !refuse else { return false }
        started.append(Started(
            id: id, command: command, workingDirectory: workingDirectory, environment: environment
        ))
        return true
    }

    func disposeSurface(id: UUID) {
        disposed.append(id)
    }
}

@MainActor
final class VerificationRunnerTests: XCTestCase {
    private var projectDirectory: URL!
    private var worktree: URL!
    private let workstreamID = UUID()

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("verify-runner-" + UUID().uuidString)
        projectDirectory = base.appendingPathComponent("project")
        worktree = base.appendingPathComponent("project/feature")
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
    }

    override func tearDown() {
        Verification.CheckStore.clear(for: workstreamID)
        try? FileManager.default.removeItem(at: projectDirectory.deletingLastPathComponent())
        super.tearDown()
    }

    private func writeConfig(_ yaml: String = """
    rspec:
      command: echo rspec
    rubocop:
      command: echo rubocop
    """) throws {
        try yaml.write(
            toFile: projectDirectory.appendingPathComponent("verification.yaml").path,
            atomically: true, encoding: .utf8
        )
    }

    @discardableResult
    private func start(
        _ runner: Verification.Runner, checks: [String]?
    ) throws -> Verification.Run {
        try runner.start(
            workstreamID: workstreamID,
            projectName: "app",
            workstreamName: "wry-amber-lexer",
            worktreePath: worktree.path,
            projectDirectory: projectDirectory.path,
            defaultBranch: "main",
            slot: nil,
            // Built here rather than awaited from `startInputs`, so the many
            // synchronous tests stay synchronous. The stamp matches
            // `makeRunner`'s fingerprint.
            inputs: Verification.Runner.StartInputs(
                stamp: "head|1|digest",
                environment: ProcessCompose.PhaseEnvironment.variables(
                    workstreamID: workstreamID,
                    projectName: "app",
                    workstreamName: "wry-amber-lexer",
                    projectDirectory: projectDirectory.path,
                    worktreePath: worktree.path,
                    defaultBranch: "main",
                    slot: nil
                )
            ),
            checks: checks
        )
    }

    private func makeRunner(
        _ host: StubSurfaceHost,
        killGrace: Duration = Verification.Runner.defaultKillGrace,
        startupGrace: Duration = Verification.Runner.defaultStartupGrace
    ) -> Verification.Runner {
        // A fixed fingerprint rather than four git spawns against a directory that
        // is not a repository.
        let runner = Verification.Runner(
            fingerprint: { _, _ in "head|1|digest" },
            pollInterval: .milliseconds(10),
            killGrace: killGrace,
            startupGrace: startupGrace
        )
        runner.attach(surfaces: host)
        return runner
    }

    private func makeSpawn(for check: String, command: String = "echo hi") -> Verification.Spawn {
        Verification.Spawn.build(
            check: Verification.Config.Check(name: check, command: command, shell: nil),
            workstreamID: workstreamID
        )
    }

    /// A real process group that records its own pgid exactly as the wrapper does.
    ///
    /// The pid file is the only handle `stop` has, so a test about what gets
    /// signalled has to put a real group behind it. `Foundation.Process` directly
    /// and never `ProcessRunner.capture`, which blocks the calling thread for the
    /// child's whole life by design. `ignoringTERM` makes the group survive the
    /// `SIGTERM` so the grace's `SIGKILL` is the thing under test — `SIG_IGN` is
    /// inherited across `exec`, so the `sleep` ignores it too.
    private func spawnGroup(
        writingPIDTo path: String, ignoringTERM: Bool = false
    ) async throws -> pid_t {
        Verification.Spawn.ensureStateDirectory()
        let trap = ignoringTERM ? "trap '' TERM; " : ""
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", "ps -o pgid= -p $$ | tr -d ' ' > '\(path)'; \(trap)sleep 120",
        ]
        try process.run()

        for _ in 0 ..< 200 {
            if let pid = pid_t(
                (try? String(contentsOfFile: path, encoding: .utf8))?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            ), pid > 1 {
                return pid
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("the test's process group never recorded its pgid")
        return 0
    }

    /// Drive completion passes until `check` reaches `state`, or give up.
    private func settles(
        _ runner: Verification.Runner, check: String, to state: Verification.CheckResult.State
    ) async -> Bool {
        for _ in 0 ..< 100 {
            await runner.completionPass()
            if runner.state(workstreamID, check: check) == state {
                return true
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    // MARK: - Off the main actor

    /// `start` is `@MainActor` and was handed only names, so it computed the
    /// stamp itself — `Git.Operations.diffFingerprint`, four git spawns at the
    /// 60s tier — on the main thread, inside a button handler. The stamp and the
    /// environment are now computed by `startInputs`, off the actor, and `start`
    /// only consumes them.
    func test_theFingerprintIsComputedOffTheMainThread() async throws {
        try writeConfig()
        let host = StubSurfaceHost()
        let onMain = OSAllocatedUnfairLock(initialState: [Bool]())
        let runner = Verification.Runner(
            fingerprint: { _, _ in
                onMain.withLock { $0.append(Thread.isMainThread) }
                return "head|1|digest"
            },
            pollInterval: .milliseconds(10)
        )
        runner.attach(surfaces: host)

        let inputs = await runner.startInputs(
            workstreamID: workstreamID,
            projectName: "app",
            workstreamName: "wry-amber-lexer",
            worktreePath: worktree.path,
            projectDirectory: projectDirectory.path,
            defaultBranch: "main",
            slot: 3
        )
        try runner.start(
            workstreamID: workstreamID,
            projectName: "app",
            workstreamName: "wry-amber-lexer",
            worktreePath: worktree.path,
            projectDirectory: projectDirectory.path,
            defaultBranch: "main",
            slot: 3,
            inputs: inputs,
            checks: ["rspec"]
        )

        XCTAssertEqual(onMain.withLock { $0 }, [false], "the fingerprint ran once, and not on the main thread")
        XCTAssertEqual(host.started.first?.environment["ATELIER_SLOT"], "3", "start used the environment it was handed")
    }

    /// Callers await `startInputs` — four git spawns and a port probe —
    /// before the synchronous `start`. A request `start` would refuse anyway
    /// (an unknown name, a check already running, no config) waited out that
    /// whole fingerprint first; an agent's typo came back seconds late.
    /// `preflight` asks `start`'s questions up front, with no git at all.
    func test_preflight_refusesAnUnknownCheckWithoutTakingAFingerprint() throws {
        try writeConfig()
        let fingerprints = OSAllocatedUnfairLock(initialState: 0)
        let runner = Verification.Runner(
            fingerprint: { _, _ in
                fingerprints.withLock { $0 += 1 }
                return "head|1|digest"
            },
            pollInterval: .milliseconds(10)
        )
        runner.attach(surfaces: StubSurfaceHost())

        XCTAssertThrowsError(try runner.preflight(
            workstreamID: workstreamID, projectDirectory: projectDirectory.path, checks: ["rspce"]
        )) { error in
            guard case Verification.Runner.Failure.unknownChecks(["rspce"], _) = error else {
                return XCTFail("expected unknownChecks, got \(error)")
            }
        }
        XCTAssertEqual(fingerprints.withLock { $0 }, 0)
    }

    func test_preflight_refusesACheckThatIsAlreadyRunning() throws {
        try writeConfig()
        let runner = makeRunner(StubSurfaceHost())
        try start(runner, checks: ["rspec"])

        XCTAssertThrowsError(try runner.preflight(
            workstreamID: workstreamID, projectDirectory: projectDirectory.path, checks: ["rspec"]
        ))
        XCTAssertNoThrow(try runner.preflight(
            workstreamID: workstreamID, projectDirectory: projectDirectory.path, checks: ["rubocop"]
        ))
    }

    // MARK: - Refusals

    /// The runner performs the same load the tab's empty state is drawn from, so
    /// the two cannot disagree about what can run.
    ///
    /// **Asserted against `Load.unavailableReason` itself, never a string
    /// literal.** A literal here would be a second copy of the wording, which is
    /// the drift this pins: the runner used to throw "This project has no
    /// verification.yaml." while the tab said "Add a verification.yaml to this
    /// project's directory to declare checks.", under a doc comment claiming the
    /// two could not disagree. Comparing against the property is what makes them
    /// unable to. It also proves `loadConfig`'s `?? ""` is unreachable here — an
    /// empty `.unavailable("")` would reach an agent as a blank refusal.
    func test_start_refusesWhenThereIsNoConfig() {
        let runner = makeRunner(StubSurfaceHost())

        XCTAssertThrowsError(try start(runner, checks: nil)) { error in
            guard case let Verification.Runner.Failure.unavailable(reason) = error else {
                return XCTFail("expected .unavailable, got \(error)")
            }
            XCTAssertEqual(reason, Verification.Config.Load.missing.unavailableReason)
        }
    }

    /// The other half of the same rule: a file that is present and broken is
    /// refused with the tab's wrapped sentence, not the bare parse error.
    func test_start_refusesABrokenConfigWithTheWordingTheTabShows() throws {
        try "rspec:\n  command: one\n command: two\n".write(
            toFile: projectDirectory.appendingPathComponent("verification.yaml").path,
            atomically: true,
            encoding: .utf8
        )
        let runner = makeRunner(StubSurfaceHost())
        let load = Verification.Config.load(projectDirectory: projectDirectory.path)
        guard case .invalid = load else {
            return XCTFail("expected the fixture to be unreadable, got \(load)")
        }

        XCTAssertThrowsError(try start(runner, checks: nil)) { error in
            guard case let Verification.Runner.Failure.unavailable(reason) = error else {
                return XCTFail("expected .unavailable, got \(error)")
            }
            XCTAssertEqual(reason, load.unavailableReason)
        }
    }

    func test_start_refusesACheckTheConfigDoesNotDeclare() throws {
        try writeConfig()
        let runner = makeRunner(StubSurfaceHost())

        XCTAssertThrowsError(try start(runner, checks: ["vitest"])) { error in
            guard case let Verification.Runner.Failure.unknownChecks(names, valid) = error else {
                return XCTFail("expected .unknownChecks, got \(error)")
            }
            XCTAssertEqual(names, ["vitest"])
            XCTAssertEqual(valid, ["rspec", "rubocop"], "the refusal names what it could have run")
        }
    }

    /// Per check, never per workstream: two *different* checks starting at once is
    /// the design, and only a second copy of the same one is refused.
    func test_start_refusesACheckThatIsAlreadyRunning() throws {
        try writeConfig()
        let runner = makeRunner(StubSurfaceHost())
        try start(runner, checks: ["rspec"])

        XCTAssertThrowsError(try start(runner, checks: ["rspec"])) { error in
            guard case let Verification.Runner.Failure.alreadyRunning(names) = error else {
                return XCTFail("expected .alreadyRunning, got \(error)")
            }
            XCTAssertEqual(names, ["rspec"])
        }
        XCTAssertNoThrow(try start(runner, checks: ["rubocop"]), "a different check is not blocked")
    }

    /// **The refusal is per check, so a mixed call is a partial start.** This is
    /// the shape that shipped broken: the guard refused the whole call on the
    /// first clash, which the doc comment and CLAUDE.md both forbid.
    func test_start_startsTheIdleCheckAndRefusesOnlyTheRunningOne() throws {
        try writeConfig()
        let host = StubSurfaceHost()
        let runner = makeRunner(host)
        try start(runner, checks: ["rspec"])
        let startedSurfaces = host.started.count

        let run = try start(runner, checks: ["rspec", "rubocop"])

        XCTAssertEqual(run.checks.map(\.name), ["rubocop"], "only the idle check is in the run")
        XCTAssertEqual(run.refused, ["rspec"], "the live check is named back, not thrown")
        XCTAssertEqual(
            host.started.count, startedSurfaces + 1,
            "the live check got no second surface — one would replace its terminal and strand it"
        )
        XCTAssertTrue(runner.isRunning(workstreamID, check: "rubocop"))
    }

    /// The IPC symptom the bug was reported for: `start_verification` with no
    /// `checks` means all of them, so one running check refused the agent's whole
    /// run.
    func test_start_withNoNamesSkipsTheRunningCheckRatherThanRefusingEverything() throws {
        try writeConfig()
        let runner = makeRunner(StubSurfaceHost())
        try start(runner, checks: ["rspec"])

        let run = try start(runner, checks: nil)

        XCTAssertEqual(run.checks.map(\.name), ["rubocop"])
        XCTAssertEqual(run.refused, ["rspec"])
    }

    /// The one whole-call refusal left: nothing to start. It names every check
    /// rather than the first, so the caller does not retry into the second.
    func test_start_refusesTheWholeCallOnlyWhenEveryNamedCheckIsRunning() throws {
        try writeConfig()
        let runner = makeRunner(StubSurfaceHost())
        try start(runner, checks: ["rspec"])
        try start(runner, checks: ["rubocop"])

        XCTAssertThrowsError(try start(runner, checks: nil)) { error in
            guard case let Verification.Runner.Failure.alreadyRunning(names) = error else {
                return XCTFail("expected .alreadyRunning, got \(error)")
            }
            XCTAssertEqual(names, ["rspec", "rubocop"], "every one of them, in file order")
        }
    }

    /// **A check with no terminal never runs**, so a host that cannot make one is
    /// reported rather than swallowed — a silent no-op reads on the row as a check
    /// that passed instantly.
    func test_start_reportsASurfaceThatCouldNotBeCreated() throws {
        try writeConfig()
        let host = StubSurfaceHost()
        host.refuse = true
        let runner = makeRunner(host)

        XCTAssertThrowsError(try start(runner, checks: ["rspec"])) { error in
            guard case Verification.Runner.Failure.noSurface = error else {
                return XCTFail("expected .noSurface, got \(error)")
            }
        }
        XCTAssertFalse(runner.isRunning(workstreamID, check: "rspec"), "nothing started, so nothing is running")
    }

    // MARK: - Starting

    func test_start_withNoNamesRunsEveryDeclaredCheck() throws {
        try writeConfig()
        let host = StubSurfaceHost()
        let runner = makeRunner(host)

        let run = try start(runner, checks: nil)

        XCTAssertEqual(run.checks.map(\.name), ["rspec", "rubocop"], "in file order")
        XCTAssertEqual(host.started.count, 2)
        XCTAssertTrue(runner.isLive(workstreamID))
    }

    /// Each check gets its own surface, and the id is the derived one — which is
    /// what lets the row find the terminal again on every rebuild.
    func test_start_givesEachCheckItsOwnDerivedSurface() throws {
        try writeConfig()
        let host = StubSurfaceHost()
        let runner = makeRunner(host)

        try start(runner, checks: nil)

        XCTAssertEqual(
            host.started.map(\.id),
            ["rspec", "rubocop"].map {
                Verification.Spawn.surfaceID(for: workstreamID, check: $0)
            }
        )
        XCTAssertEqual(runner.surfaceID(workstreamID, check: "rspec"), host.started.first?.id)
    }

    /// The worktree is cwd, and the workstream's own variables reach the check —
    /// the same set every other phase sees, so one project's commands do not run
    /// under two different environments depending on where they were started.
    func test_start_runsInTheWorktreeWithTheWorkstreamsEnvironment() throws {
        try writeConfig()
        let host = StubSurfaceHost()
        let runner = makeRunner(host)

        try start(runner, checks: ["rspec"])

        let started = try XCTUnwrap(host.started.first)
        XCTAssertEqual(started.workingDirectory, worktree.path)
        XCTAssertEqual(started.environment["ATELIER_DEFAULT_BRANCH"], "main")
        XCTAssertNotNil(started.environment["ATELIER_PROJECT_DIR"])
    }

    /// Two checks at once is the whole point of the redesign: independent
    /// processes, independent surfaces, independent stops.
    func test_start_runsTwoChecksConcurrently() throws {
        try writeConfig()
        let runner = makeRunner(StubSurfaceHost())

        try start(runner, checks: ["rspec"])
        try start(runner, checks: ["rubocop"])

        XCTAssertTrue(runner.isRunning(workstreamID, check: "rspec"))
        XCTAssertTrue(runner.isRunning(workstreamID, check: "rubocop"))
    }

    // MARK: - Completion

    /// The wrapper's status file is the verdict, and the completion pass reads the
    /// same evidence production does.
    func test_completionPass_recordsAPassFromTheStatusFile() async throws {
        try writeConfig()
        let host = StubSurfaceHost()
        let runner = makeRunner(host)
        try start(runner, checks: ["rspec"])
        let spawn = Verification.Spawn.build(
            check: Verification.Config.Check(name: "rspec", command: "echo rspec", shell: nil),
            workstreamID: workstreamID
        )
        addTeardownBlock { spawn.clearState() }

        try "0\n".write(toFile: spawn.statusPath, atomically: true, encoding: .utf8)
        await runner.completionPass()

        XCTAssertEqual(runner.state(workstreamID, check: "rspec"), .passed)
        XCTAssertFalse(runner.isRunning(workstreamID, check: "rspec"))
    }

    func test_completionPass_recordsTheExitCodeOfAFailure() async throws {
        try writeConfig()
        let runner = makeRunner(StubSurfaceHost())
        try start(runner, checks: ["rspec"])
        let spawn = Verification.Spawn.build(
            check: Verification.Config.Check(name: "rspec", command: "echo rspec", shell: nil),
            workstreamID: workstreamID
        )
        addTeardownBlock { spawn.clearState() }

        try "3\n".write(toFile: spawn.statusPath, atomically: true, encoding: .utf8)
        await runner.completionPass()

        XCTAssertEqual(runner.state(workstreamID, check: "rspec"), .failed(3))
    }

    /// **A check with no pid file yet is starting, never finished.** Reading a
    /// missing pid as "gone" would record every check as finished the instant the
    /// first pass looked at it, before it had run anything — and silently, since
    /// the row would simply show a verdict.
    func test_completionPass_leavesACheckThatHasNotWrittenItsPIDAlone() async throws {
        try writeConfig()
        let runner = makeRunner(StubSurfaceHost())
        try start(runner, checks: ["rspec"])

        await runner.completionPass()

        XCTAssertTrue(
            runner.isRunning(workstreamID, check: "rspec"),
            "a check still starting must not be recorded as finished"
        )
        XCTAssertEqual(runner.state(workstreamID, check: "rspec"), .running)
    }

    /// **The other half of that rule: nothing may be "starting" forever.** The
    /// window is real but bounded — the wrapper writes its pid as its first act,
    /// so a check still without one long afterwards is one whose wrapper never
    /// ran at all: a surface that failed to spawn, or one torn down before exec.
    /// Left unbounded the row shows Running for the rest of the session, Stop
    /// no-ops because there is no group to signal, and an archive waits out the
    /// whole `userCommand` timeout for a check that can never report.
    func test_completionPass_recordsACheckThatNeverWroteAPIDOnceItsStartupGraceExpires() async throws {
        try writeConfig()
        let runner = makeRunner(StubSurfaceHost(), startupGrace: .milliseconds(200))
        let spawn = makeSpawn(for: "rspec")
        addTeardownBlock { spawn.clearState() }
        try start(runner, checks: ["rspec"])

        await runner.completionPass()
        XCTAssertEqual(
            runner.state(workstreamID, check: "rspec"), .running,
            "inside the window a missing pid still means starting, never finished"
        )

        try await Task.sleep(for: .milliseconds(300))
        await runner.completionPass()

        XCTAssertFalse(
            runner.isRunning(workstreamID, check: "rspec"),
            "past the window it is a check that died before it could write one"
        )
        XCTAssertEqual(runner.state(workstreamID, check: "rspec"), .failed(-1))
        XCTAssertEqual(
            Verification.CheckStore.records(for: workstreamID)["rspec"]?.state, .failed(-1),
            "and it is recorded, so the row draws a verdict rather than a stuck timer"
        )
    }

    /// The archive path's half of it. `Workstream.Archiver.purge` waits here
    /// before destroying the worktree, and a check with no pid can never report —
    /// so without the bound this burns the entire `userCommand` timeout and comes
    /// back false.
    func test_stopAndWait_doesNotWaitOutTheTimeoutForACheckThatNeverStarted() async throws {
        try writeConfig()
        let runner = makeRunner(
            StubSurfaceHost(), killGrace: .milliseconds(50), startupGrace: .milliseconds(200)
        )
        let spawn = makeSpawn(for: "rspec")
        addTeardownBlock { spawn.clearState() }
        try start(runner, checks: ["rspec"])

        let began = Date()
        let quiesced = await runner.stopAndWait(workstreamID: workstreamID, timeout: 5)

        XCTAssertTrue(quiesced, "a check that can never report must not hold up an archive")
        XCTAssertLessThan(Date().timeIntervalSince(began), 5)
        XCTAssertFalse(runner.isLive(workstreamID))
        XCTAssertEqual(
            runner.state(workstreamID, check: "rspec"), .stopped,
            "it was asked to stop, so the stop is what it is recorded as"
        )
    }

    /// One check finishing says nothing about another.
    func test_completionPass_finishesOneCheckAndLeavesTheOtherRunning() async throws {
        try writeConfig()
        let runner = makeRunner(StubSurfaceHost())
        try start(runner, checks: nil)
        let spawn = Verification.Spawn.build(
            check: Verification.Config.Check(name: "rspec", command: "echo rspec", shell: nil),
            workstreamID: workstreamID
        )
        addTeardownBlock { spawn.clearState() }

        try "0\n".write(toFile: spawn.statusPath, atomically: true, encoding: .utf8)
        await runner.completionPass()

        XCTAssertEqual(runner.state(workstreamID, check: "rspec"), .passed)
        XCTAssertTrue(runner.isRunning(workstreamID, check: "rubocop"))
        XCTAssertTrue(runner.isLive(workstreamID), "the workstream is live while any check is")
    }

    /// The record is what survives the process that produced it, and what a row
    /// reads after a relaunch.
    func test_completionPass_persistsTheRecord() async throws {
        try writeConfig()
        let runner = makeRunner(StubSurfaceHost())
        try start(runner, checks: ["rspec"])
        let spawn = Verification.Spawn.build(
            check: Verification.Config.Check(name: "rspec", command: "echo rspec", shell: nil),
            workstreamID: workstreamID
        )
        addTeardownBlock { spawn.clearState() }

        try "0\n".write(toFile: spawn.statusPath, atomically: true, encoding: .utf8)
        await runner.completionPass()

        let stored = Verification.CheckStore.records(for: workstreamID)
        XCTAssertEqual(stored["rspec"]?.state, .passed)
        XCTAssertEqual(stored["rspec"]?.stamp, "head|1|digest", "the staleness baseline rides with the record")
        XCTAssertNotNil(stored["rspec"]?.duration)
    }

    /// A re-run must not inherit the last run's verdict: the status file is the
    /// completion signal, so a stale one reads as this run finishing instantly.
    func test_start_clearsAPreviousRunsStatusBeforeStarting() async throws {
        try writeConfig()
        let runner = makeRunner(StubSurfaceHost())
        let spawn = Verification.Spawn.build(
            check: Verification.Config.Check(name: "rspec", command: "echo rspec", shell: nil),
            workstreamID: workstreamID
        )
        addTeardownBlock { spawn.clearState() }
        Verification.Spawn.ensureStateDirectory()
        try "1\n".write(toFile: spawn.statusPath, atomically: true, encoding: .utf8)

        try start(runner, checks: ["rspec"])
        await runner.completionPass()

        XCTAssertTrue(
            runner.isRunning(workstreamID, check: "rspec"),
            "the previous run's verdict must not end this one"
        )
    }

    // MARK: - Stopping

    /// **The grace's `SIGKILL` belongs to the run that was stopped, not to the
    /// check.** Stop at t=0 and press Run again inside the grace and the stale task
    /// wakes into a check that is running for the second time. Capturing the `Spawn`
    /// is no defence: `fileStem` is per workstream and check name, so both runs
    /// share one pid file and the stale task would read the *new* group out of it —
    /// and the new `LiveCheck` has `stopRequested` false, so the kill lands on the
    /// row as `.failed(-1)`, a check apparently crashing for no stated reason.
    func test_stop_doesNotKillALaterRunOfTheSameCheck() async throws {
        try writeConfig()
        let runner = makeRunner(StubSurfaceHost(), killGrace: .milliseconds(500))
        let spawn = makeSpawn(for: "rspec", command: "echo rspec")
        addTeardownBlock { spawn.clearState() }

        // Run one: stopped, then finished, so the check is free to start again.
        try start(runner, checks: ["rspec"])
        runner.stop(workstreamID: workstreamID, check: "rspec")
        Verification.Spawn.ensureStateDirectory()
        try "0\n".write(toFile: spawn.statusPath, atomically: true, encoding: .utf8)
        await runner.completionPass()
        XCTAssertFalse(runner.isRunning(workstreamID, check: "rspec"))

        // Run two, well inside run one's grace, with a real group behind the same
        // pid file run one's stale task is holding a path to.
        try start(runner, checks: ["rspec"])
        let pgid = try await spawnGroup(writingPIDTo: spawn.pidPath)
        addTeardownBlock { kill(-pgid, SIGKILL) }

        try await Task.sleep(for: .seconds(1.5))
        await runner.completionPass()

        XCTAssertEqual(
            runner.state(workstreamID, check: "rspec"), .running,
            "the earlier run's grace must not kill this one"
        )
        XCTAssertEqual(
            runner.records(for: workstreamID)["rspec"]?.state, .passed,
            "and must not overwrite run one's verdict with a crash"
        )
    }

    /// The other half of the same invariant: a run that ignores `SIGTERM` is still
    /// killed outright once its own grace expires. Without this, a "fix" that never
    /// fires the kill at all passes the test above.
    func test_stop_killsTheRunItWasAskedToStopWhenSIGTERMIsIgnored() async throws {
        try writeConfig()
        let runner = makeRunner(StubSurfaceHost(), killGrace: .milliseconds(500))
        let spawn = makeSpawn(for: "rspec", command: "echo rspec")
        addTeardownBlock { spawn.clearState() }

        try start(runner, checks: ["rspec"])
        let pgid = try await spawnGroup(writingPIDTo: spawn.pidPath, ignoringTERM: true)
        addTeardownBlock { kill(-pgid, SIGKILL) }

        runner.stop(workstreamID: workstreamID, check: "rspec")
        try await Task.sleep(for: .milliseconds(700))

        let stopped = await settles(runner, check: "rspec", to: .stopped)
        XCTAssertTrue(
            stopped, "a check that outlives SIGTERM is killed when its own grace expires"
        )
    }

    // MARK: - Forgetting

    /// A check surface is not reachable by `removeWorktreeSurfaces`, so this is the
    /// only thing that drops it — on both archive paths.
    func test_forget_disposesEveryCheckSurface() throws {
        try writeConfig()
        let host = StubSurfaceHost()
        let runner = makeRunner(host)
        try start(runner, checks: nil)

        runner.forget(workstreamID: workstreamID)

        XCTAssertEqual(Set(host.disposed), Set(host.started.map(\.id)))
        XCTAssertFalse(runner.isLive(workstreamID))
        XCTAssertTrue(runner.records(for: workstreamID).isEmpty)
    }
}

/// `verificationRowAction` is a pure function, so the whole state table is
/// assertable without a view. The table is the spec: never-run → Run, running →
/// Stop, completed → Re-run, stopped → back to Run.
final class VerificationRowActionTests: XCTestCase {
    func test_aCheckThatHasNeverRunOffersRun() {
        XCTAssertEqual(verificationRowAction(isRunning: false, recordedState: nil), .run)
        XCTAssertEqual(verificationRowAction(isRunning: false, recordedState: .notRun), .run)
    }

    func test_aRunningCheckOffersStop() {
        XCTAssertEqual(verificationRowAction(isRunning: true, recordedState: nil), .stop)
        // Running wins over whatever the last run recorded: a re-run in flight is
        // stoppable, not re-runnable.
        XCTAssertEqual(verificationRowAction(isRunning: true, recordedState: .passed), .stop)
        XCTAssertEqual(verificationRowAction(isRunning: true, recordedState: .failed(1)), .stop)
    }

    func test_aCheckThatProducedAVerdictOffersRerun() {
        XCTAssertEqual(verificationRowAction(isRunning: false, recordedState: .passed), .rerun)
        XCTAssertEqual(verificationRowAction(isRunning: false, recordedState: .failed(2)), .rerun)
        XCTAssertEqual(verificationRowAction(isRunning: false, recordedState: .skipped), .rerun)
    }

    /// **The branch a reader would get wrong.** A stop *does* record a result, so
    /// "has a record" alone would say Re-run — but a stop is the user deciding this
    /// check should not have run, so the honest next offer is the one an untouched
    /// check gets.
    func test_aStoppedCheckGoesBackToRunRatherThanRerun() {
        XCTAssertEqual(verificationRowAction(isRunning: false, recordedState: .stopped), .run)
    }
}
