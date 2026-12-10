// ABOUTME: Tests the owner of the Remove/Purge confirmation — the asking, not the archiving.
// ABOUTME: Covers the button-title rule, orphan routing, the orphan refusal and the post-purge closure.

@testable import Atelier
import XCTest

/// `Workstream.PurgeConfirmation` moved the pending target, the warning and the
/// alert copy out of three views. Nothing under `Tests/` mounts a SwiftUI view,
/// so what is pinned here is everything the alert reads and everything `perform`
/// decides — which is the whole of it, since the modifier only renders.
@MainActor
final class WorkstreamPurgeConfirmationTests: XCTestCase {
    private let projectDirectory = "/tmp/atelier-test/project"
    private let checkoutDirectory = "/tmp/atelier-test/project/main"

    /// Records what `perform` reached, so "called no Archiver method" is
    /// something a test can assert rather than infer.
    @MainActor
    private final class Spy {
        var orphanPurges: [(projectDirectory: String, worktreePath: String)] = []

        var operations: Workstream.PurgeConfirmation.Operations {
            Workstream.PurgeConfirmation.Operations { projectDirectory, worktreePath in
                self.orphanPurges.append((projectDirectory, worktreePath))
            }
        }
    }

    private func confirmation(_ spy: Spy) -> Workstream.PurgeConfirmation {
        Workstream.PurgeConfirmation(operations: spy.operations)
    }

    // MARK: - The button-title rule

    /// The one rule the three copies each spelled out for themselves:
    /// "Purge Anyway" is offered exactly when there is a warning to overrule.
    func test_confirmButtonTitle_isPurgeAnywayExactlyWhenThereIsAWarning() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }

        let confirmation = confirmation(Spy())

        // A path that is not a git repository: `hasUncommittedChanges` cannot
        // read it, which is the "could not establish what would be lost" warning.
        confirmation.confirm(orphanWorktree: directory, projectDirectory: projectDirectory)
        await settle(confirmation)
        XCTAssertNotNil(confirmation.warning)
        XCTAssertEqual(confirmation.confirmButtonTitle, "Purge Anyway")

        // And a workstream with no worktree at all: `purgeWarning` returns nil,
        // because there is nothing on disk to lose.
        confirmation.confirm(workstream: Workstream(name: "scan-deep-thr", worktreePath: nil))
        await settle(confirmation)
        XCTAssertNil(confirmation.warning)
        XCTAssertEqual(confirmation.confirmButtonTitle, "Purge")
    }

    func test_title_namesWhatIsBeingPurged() async {
        let confirmation = confirmation(Spy())

        XCTAssertEqual(confirmation.title, "Purge Workstream", "with nothing pending")

        confirmation.confirm(workstream: Workstream(name: "scan-deep-thr", worktreePath: nil))
        await settle(confirmation)
        XCTAssertEqual(confirmation.title, "Purge Workstream")

        confirmation.confirm(
            orphanWorktree: "\(projectDirectory)/stray", projectDirectory: projectDirectory
        )
        await settle(confirmation)
        XCTAssertEqual(confirmation.title, "Purge Worktree")
    }

    /// The message falls back to the generic sentence rather than going blank
    /// when there is nothing to warn about.
    func test_message_fallsBackToTheGenericSentenceWithNoWarning() async {
        let confirmation = confirmation(Spy())
        confirmation.confirm(workstream: Workstream(name: "scan-deep-thr", worktreePath: nil))
        await settle(confirmation)

        XCTAssertEqual(
            confirmation.message, "The worktree and its branch will be permanently deleted."
        )
    }

    // MARK: - Routing

    func test_perform_routesAnOrphanTargetToPurgeOrphanWorktree() async {
        let spy = Spy()
        let confirmation = confirmation(spy)
        confirmation.confirm(
            orphanWorktree: "\(projectDirectory)/stray", projectDirectory: projectDirectory
        )
        await settle(confirmation)

        confirmation.perform(archiving: nil) { _ in }
        await settle(confirmation)

        XCTAssertEqual(spy.orphanPurges.count, 1)
        XCTAssertEqual(spy.orphanPurges.first?.projectDirectory, projectDirectory)
        XCTAssertEqual(spy.orphanPurges.first?.worktreePath, "\(projectDirectory)/stray")
    }

    func test_perform_runsThePostPurgeClosureAfterTheArchiverCall() async {
        let spy = Spy()
        let confirmation = confirmation(spy)
        confirmation.confirm(
            orphanWorktree: "\(projectDirectory)/stray", projectDirectory: projectDirectory
        )
        await settle(confirmation)

        var completions: [Workstream.PurgeConfirmation.Completion] = []
        var purgesSeenWhenClosureRan = -1
        confirmation.perform(archiving: nil) { completion in
            purgesSeenWhenClosureRan = spy.orphanPurges.count
            completions.append(completion)
        }
        await settle(confirmation)

        XCTAssertEqual(completions, [.orphanWorktree(path: "\(projectDirectory)/stray")])
        XCTAssertEqual(purgesSeenWhenClosureRan, 1, "the closure must run after the purge, not before")
    }

    func test_perform_dismissesTheAlert() async {
        let confirmation = confirmation(Spy())
        confirmation.confirm(
            orphanWorktree: "\(projectDirectory)/stray", projectDirectory: projectDirectory
        )
        await settle(confirmation)
        XCTAssertTrue(confirmation.isPresented)

        confirmation.perform(archiving: nil) { _ in }
        await settle(confirmation)

        XCTAssertFalse(confirmation.isPresented)
        XCTAssertNil(confirmation.warning)
    }

    // MARK: - The refusal

    /// `purgeOrphanWorktree` hands its argument straight to `removeWorktree`,
    /// which deletes the path it is given, and has never had a guard of its own.
    /// `destroyablePath` answering nil has to stop the call, not just dim a
    /// button — a future caller that reaches `perform` without going through
    /// `WorktreeInfoRow`'s `isMain`/`isProtected` filter would otherwise walk
    /// straight past it.
    func test_perform_refusesWhenTheTargetIsTheProjectDirectory() async {
        let spy = Spy()
        let confirmation = confirmation(spy)
        confirmation.confirm(orphanWorktree: projectDirectory, projectDirectory: projectDirectory)
        await settle(confirmation)

        var closureRan = false
        confirmation.perform(archiving: nil) { _ in closureRan = true }
        await settle(confirmation)

        XCTAssertTrue(spy.orphanPurges.isEmpty, "no Archiver method may be reached")
        XCTAssertFalse(closureRan, "the post-purge closure reads as 'it happened'")
        XCTAssertFalse(confirmation.isPresented)
    }

    func test_perform_refusesWhenTheTargetIsTheProjectsCheckout() async {
        let spy = Spy()
        let confirmation = confirmation(spy)
        confirmation.confirm(
            orphanWorktree: checkoutDirectory,
            projectDirectory: projectDirectory,
            checkoutDirectory: checkoutDirectory
        )
        await settle(confirmation)

        confirmation.perform(archiving: nil) { _ in }
        await settle(confirmation)

        XCTAssertTrue(spy.orphanPurges.isEmpty)
    }

    /// A relative path never equals the protected set, so it would sail through a
    /// guard written as a string comparison. `destroyablePath` refuses it, and
    /// `perform` has to honour that.
    func test_perform_refusesARelativeTarget() async {
        let spy = Spy()
        let confirmation = confirmation(spy)
        confirmation.confirm(orphanWorktree: "stray", projectDirectory: projectDirectory)
        await settle(confirmation)

        confirmation.perform(archiving: nil) { _ in }
        await settle(confirmation)

        XCTAssertTrue(spy.orphanPurges.isEmpty)
    }

    /// A `.workstream` target reaches `Archiver.purge`, which needs a live
    /// surface cache and verification runner; with no context there is nothing
    /// to call, and half-performing it would drop the workstream from the list
    /// without touching anything else.
    func test_perform_refusesAWorkstreamTargetWithNoArchiveContext() async {
        let spy = Spy()
        let confirmation = confirmation(spy)
        confirmation.confirm(workstream: Workstream(name: "scan-deep-thr", worktreePath: nil))
        await settle(confirmation)

        var closureRan = false
        confirmation.perform(archiving: nil) { _ in closureRan = true }
        await settle(confirmation)

        XCTAssertTrue(spy.orphanPurges.isEmpty)
        XCTAssertFalse(closureRan)
        XCTAssertFalse(confirmation.isPresented)
    }

    // MARK: - The stale snapshot

    /// The warning is computed when the alert is raised, and the agent in the
    /// workstream goes on writing while the user reads it. Clicking "Purge" over
    /// "nothing would be lost" must not `--force` away work that appeared since:
    /// `perform` probes again and, when the answer changed, shows the new one
    /// instead of purging.
    func test_perform_rePresentsInsteadOfPurgingWhenTheWarningChanged() async throws {
        let worktree = try cleanCloneWithARemote()
        defer { try? FileManager.default.removeItem(atPath: worktree.deletingLastPathComponent().path) }

        let spy = Spy()
        let confirmation = confirmation(spy)
        confirmation.confirm(orphanWorktree: worktree.path, projectDirectory: projectDirectory)
        await settle(confirmation)
        XCTAssertNil(confirmation.warning, "precondition: a clean clone has nothing at stake")

        try "new work".write(to: worktree.appendingPathComponent("agent.txt"), atomically: true, encoding: .utf8)

        var closureRan = false
        confirmation.perform(archiving: nil) { _ in closureRan = true }
        await settle(confirmation)

        XCTAssertTrue(spy.orphanPurges.isEmpty, "work appeared after the alert was raised; nothing may be purged")
        XCTAssertFalse(closureRan)
        XCTAssertTrue(confirmation.isPresented, "the user must be asked again, with the new warning")
        XCTAssertNotNil(confirmation.warning)
        XCTAssertEqual(confirmation.confirmButtonTitle, "Purge Anyway")
    }

    /// The re-check found new work, but another confirmation holds the alert by
    /// then. The purge the user confirmed used to be dropped there, without a
    /// word; it has to be asked again once that alert is answered.
    func test_perform_asksAgainAfterTheAlertThatWasInTheWay() async throws {
        let worktree = try cleanCloneWithARemote()
        defer { try? FileManager.default.removeItem(atPath: worktree.deletingLastPathComponent().path) }

        let spy = Spy()
        let confirmation = confirmation(spy)
        confirmation.confirm(orphanWorktree: worktree.path, projectDirectory: projectDirectory)
        await settle(confirmation)
        try "new work".write(to: worktree.appendingPathComponent("agent.txt"), atomically: true, encoding: .utf8)

        confirmation.perform(archiving: nil) { _ in }
        confirmation.confirm(
            orphanWorktree: "\(projectDirectory)/other", projectDirectory: projectDirectory
        )
        await settle(confirmation)
        guard case let .orphanWorktree(shown, _, _) = confirmation.target else {
            return XCTFail("precondition: the second confirmation holds the alert")
        }
        XCTAssertEqual(shown, "\(projectDirectory)/other")

        confirmation.cancel()

        guard case let .orphanWorktree(asked, _, _) = confirmation.target else {
            return XCTFail("the confirmed purge was dropped instead of asked again")
        }
        XCTAssertEqual(asked, worktree.path)
        XCTAssertNotNil(confirmation.warning)
        XCTAssertTrue(spy.orphanPurges.isEmpty)
    }

    /// The re-check agreed and the purge goes ahead, while an alert for the same
    /// worktree was raised again in the meantime. That alert names something
    /// that no longer exists, and must go.
    func test_perform_closesAnAlertForTheTargetItPurged() async {
        let spy = Spy()
        let confirmation = confirmation(spy)
        let stray = "\(projectDirectory)/stray"
        confirmation.confirm(orphanWorktree: stray, projectDirectory: projectDirectory)
        await settle(confirmation)

        confirmation.perform(archiving: nil) { _ in }
        confirmation.confirm(orphanWorktree: stray, projectDirectory: projectDirectory)
        await settle(confirmation)

        XCTAssertEqual(spy.orphanPurges.count, 1)
        XCTAssertNil(confirmation.target, "the alert still offers a purge that already happened")
    }

    /// SwiftUI writes `isPresented = false` as the alert closes, around the
    /// button's own action. That write is a dismissal of an alert already
    /// answered, and must not cancel the re-check `perform` started — or every
    /// confirmed purge would silently do nothing.
    func test_perform_survivesTheAlertsOwnDismissal() async {
        let spy = Spy()
        let confirmation = confirmation(spy)
        confirmation.confirm(
            orphanWorktree: "\(projectDirectory)/stray", projectDirectory: projectDirectory
        )
        await settle(confirmation)

        confirmation.perform(archiving: nil) { _ in }
        confirmation.isPresented = false
        await settle(confirmation)

        XCTAssertEqual(spy.orphanPurges.count, 1)
    }

    // MARK: - Cancelling

    func test_cancel_clearsTheTargetAndItsWarning() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }

        let spy = Spy()
        let confirmation = confirmation(spy)
        confirmation.confirm(orphanWorktree: directory, projectDirectory: projectDirectory)
        await settle(confirmation)
        XCTAssertNotNil(confirmation.warning)

        confirmation.cancel()

        XCTAssertNil(confirmation.target)
        XCTAssertNil(confirmation.warning)
        XCTAssertFalse(confirmation.isPresented)

        // And an answered alert reaches no Archiver method.
        confirmation.perform(archiving: nil) { _ in XCTFail("nothing is pending") }
        await settle(confirmation)
        XCTAssertTrue(spy.orphanPurges.isEmpty)
    }

    /// A probe still running when the alert is dismissed must not publish its
    /// target afterwards. Without the cancel in `cancel()`, the alert raises
    /// itself again once the git calls answer — naming a purge the user has
    /// already declined, and offering it a second time.
    func test_cancel_stopsAProbeStillInFlightFromRaisingTheAlertAgain() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }

        let confirmation = confirmation(Spy())
        confirmation.confirm(orphanWorktree: directory, projectDirectory: projectDirectory)
        // Before the probe can answer — `confirm` returns with nothing published.
        let probe = confirmation.pendingWarning
        confirmation.cancel()
        await probe?.value

        XCTAssertNil(confirmation.target, "a dismissed alert must not come back")
        XCTAssertNil(confirmation.warning)
        XCTAssertFalse(confirmation.isPresented)
    }

    /// A second confirmation while the first is still probing: the older answer
    /// must not land on top of the newer one.
    func test_confirm_dropsTheAnswerOfAProbeASecondConfirmReplaced() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }

        let confirmation = confirmation(Spy())
        // A directory that is not a git repository: this one warns.
        confirmation.confirm(orphanWorktree: directory, projectDirectory: projectDirectory)
        let first = confirmation.pendingWarning
        // A workstream with no worktree at all: this one does not.
        confirmation.confirm(workstream: Workstream(name: "scan-deep-thr", worktreePath: nil))
        await first?.value
        await settle(confirmation)

        guard case let .workstream(_, name) = confirmation.target else {
            return XCTFail("the second confirm's target is the one that stands")
        }
        XCTAssertEqual(name, "scan-deep-thr")
        XCTAssertNil(confirmation.warning, "the replaced probe's warning must not land")
    }

    /// The modifier binds to `isPresented`; SwiftUI writes false when the alert
    /// is dismissed by the escape key, and that has to clear the target the way
    /// the Cancel button does.
    func test_isPresented_clearsTheTargetWhenSetFalse() async {
        let confirmation = confirmation(Spy())
        confirmation.confirm(
            orphanWorktree: "\(projectDirectory)/stray", projectDirectory: projectDirectory
        )
        await settle(confirmation)

        confirmation.isPresented = false

        XCTAssertNil(confirmation.target)
    }

    /// `confirm` no longer publishes anything by the time it returns: the
    /// warning is a `git status` and a `git log` through `ProcessRunner`, which
    /// blocks its thread for the child's whole life, so it runs off the main
    /// actor and `target` and `warning` are published together when it answers.
    /// See `PurgeConfirmation.present`. Every test therefore settles the probe
    /// before reading either.
    private func settle(_ confirmation: Workstream.PurgeConfirmation) async {
        await confirmation.pendingWarning?.value
        await confirmation.pendingRecheck?.value
    }

    /// A clone, so `hasUnpushedCommits` has a remote to measure against and a
    /// clean tree reads as nothing at stake. Returns the clone; its parent holds
    /// the origin too, and is what the caller removes.
    private func cleanCloneWithARemote() throws -> URL {
        let root = try URL(fileURLWithPath: temporaryDirectory())
        let origin = root.appendingPathComponent("origin")
        try FileManager.default.createDirectory(at: origin, withIntermediateDirectories: true)
        XCTAssertTrue(git(["init", "-b", "main"], in: origin))
        XCTAssertTrue(git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
                           "commit", "--allow-empty", "-m", "init"], in: origin))
        let clone = root.appendingPathComponent("clone")
        XCTAssertTrue(git(["clone", origin.path, clone.path], in: root))
        return clone
    }

    @discardableResult
    private func git(_ args: [String], in dir: URL) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = args
        process.currentDirectoryURL = dir
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    private func temporaryDirectory() throws -> String {
        let path = NSTemporaryDirectory().appending("atelier-purge-confirmation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }
}
