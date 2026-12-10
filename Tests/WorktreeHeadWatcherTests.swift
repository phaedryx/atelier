// ABOUTME: Tests for resolving a worktree's git directory and watching its HEAD for changes.
// ABOUTME: Covers the .git-file parser, debounced firing, and reconciling the watched path set.

@testable import Atelier
import XCTest

final class WorktreeGitDirectoryTests: XCTestCase {
    private var tmpDir: URL!

    override func setUp() {
        super.setUp()
        tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tmpDir)
        super.tearDown()
    }

    /// A normal clone: `.git` is a directory and holds HEAD itself.
    func testResolvesPlainRepositoryGitDirectory() throws {
        let gitDir = tmpDir.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)

        XCTAssertEqual(Worktree.HeadWatcher.gitDirectory(forWorktreeAt: tmpDir.path), gitDir.path)
    }

    /// A linked worktree: `.git` is a file pointing at the real git dir, which
    /// is where HEAD lives. Watching `<worktree>/.git` would watch the pointer,
    /// which never changes on `git branch -m`.
    func testResolvesLinkedWorktreeGitDirectoryFromAbsolutePointer() throws {
        let realGitDir = tmpDir.appendingPathComponent("bare/worktrees/feature")
        try FileManager.default.createDirectory(at: realGitDir, withIntermediateDirectories: true)
        let worktree = tmpDir.appendingPathComponent("feature")
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        try "gitdir: \(realGitDir.path)\n".write(
            to: worktree.appendingPathComponent(".git"), atomically: true, encoding: .utf8
        )

        XCTAssertEqual(Worktree.HeadWatcher.gitDirectory(forWorktreeAt: worktree.path), realGitDir.path)
    }

    func testResolvesRelativePointerAgainstTheWorktree() throws {
        let worktree = tmpDir.appendingPathComponent("feature")
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        let realGitDir = tmpDir.appendingPathComponent("bare/worktrees/feature")
        try FileManager.default.createDirectory(at: realGitDir, withIntermediateDirectories: true)
        try "gitdir: ../bare/worktrees/feature\n".write(
            to: worktree.appendingPathComponent(".git"), atomically: true, encoding: .utf8
        )

        let resolved = Worktree.HeadWatcher.gitDirectory(forWorktreeAt: worktree.path)
        XCTAssertEqual(resolved.map { URL(fileURLWithPath: $0).standardizedFileURL.path }, realGitDir.standardizedFileURL.path)
    }

    func testReturnsNilWhenThereIsNoGitEntry() {
        XCTAssertNil(Worktree.HeadWatcher.gitDirectory(forWorktreeAt: tmpDir.path))
    }

    func testReturnsNilForAGitFileWithoutAGitdirLine() throws {
        let worktree = tmpDir.appendingPathComponent("feature")
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        try "not a pointer\n".write(
            to: worktree.appendingPathComponent(".git"), atomically: true, encoding: .utf8
        )

        XCTAssertNil(Worktree.HeadWatcher.gitDirectory(forWorktreeAt: worktree.path))
    }
}

final class WorktreeHeadWatcherTests: XCTestCase {
    private var tmpDir: URL!

    override func setUp() {
        super.setUp()
        tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tmpDir)
        super.tearDown()
    }

    /// Builds a worktree whose `.git` is a directory, so the watcher has a real
    /// directory to attach to, and returns the worktree path plus its HEAD file.
    private func makeWorktree(_ name: String) throws -> (worktree: String, head: URL) {
        let worktree = tmpDir.appendingPathComponent(name)
        let gitDir = worktree.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        let head = gitDir.appendingPathComponent("HEAD")
        try "ref: refs/heads/main\n".write(to: head, atomically: true, encoding: .utf8)
        return (worktree.path, head)
    }

    /// Rewrites HEAD the way git does: write a lockfile, then rename it over
    /// HEAD. The rename replaces the inode, which is why the watcher must watch
    /// the directory rather than the HEAD file itself.
    private func renameBranch(head: URL, to ref: String) throws {
        let lock = head.appendingPathExtension("lock")
        try "ref: refs/heads/\(ref)\n".write(to: lock, atomically: true, encoding: .utf8)
        _ = try FileManager.default.replaceItemAt(head, withItemAt: lock)
    }

    /// Collects callback paths across threads: the watcher's callback is
    /// `@Sendable` and runs on its own queue, so a captured `var` will not do.
    private final class ReportedPaths: @unchecked Sendable {
        private var paths: [String] = []
        private let lock = NSLock()

        func append(_ path: String) {
            lock.lock()
            paths.append(path)
            lock.unlock()
        }

        var first: String? {
            lock.lock()
            defer { lock.unlock() }
            return paths.first
        }
    }

    func testFiresForAWatchedWorktreeWhenHeadIsReplaced() throws {
        let (worktree, head) = try makeWorktree("alpha")
        let fired = expectation(description: "watcher reported a HEAD change")
        // replaceItemAt performs several directory operations; a second one can
        // straddle the debounce window and fulfill again after the wait returns.
        fired.assertForOverFulfill = false
        let reported = ReportedPaths()

        let watcher = Worktree.HeadWatcher(debounce: .milliseconds(50)) { path in
            reported.append(path)
            fired.fulfill()
        }
        watcher.sync(paths: [worktree])
        // The watch attaches asynchronously on the watcher's queue; this read is
        // a barrier behind it, and the source is resumed in the same block.
        XCTAssertEqual(watcher.watchedPathsForTesting, [worktree])

        try renameBranch(head: head, to: "renamed")

        wait(for: [fired], timeout: 5)
        XCTAssertEqual(reported.first, worktree)
        watcher.sync(paths: [])
    }

    /// The watch is on a descriptor, and a descriptor outlives the directory it
    /// was opened on: once the git directory is deleted — a `worktree prune` and
    /// re-add, a `worktree repair` — the watch reported nothing ever again, and
    /// `sync` would not replace it because the path still had a source. The next
    /// `sync` after a delete has to attach to whatever is there now.
    func testReattachesOnTheNextSyncAfterTheGitDirectoryIsDeleted() throws {
        let (worktree, _) = try makeWorktree("gamma")
        let gitDir = URL(fileURLWithPath: worktree).appendingPathComponent(".git")
        let firedAfterReattach = expectation(description: "a change in the new git directory is reported")
        firedAfterReattach.assertForOverFulfill = false
        let armed = ReportedPaths()

        let watcher = Worktree.HeadWatcher(debounce: .milliseconds(50)) { _ in
            if armed.first != nil {
                firedAfterReattach.fulfill()
            }
        }
        watcher.sync(paths: [worktree])
        XCTAssertEqual(watcher.watchedPathsForTesting, [worktree], "the first watch must attach")

        try FileManager.default.removeItem(at: gitDir)
        let deadline = Date().addingTimeInterval(3)
        while !watcher.watchedPathsForTesting.isEmpty, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertEqual(watcher.watchedPathsForTesting, [], "the watch on the deleted directory was kept")
        // Outlast the debounce the deletion scheduled, so a callback it left
        // behind cannot land after arming and pass the test on its own.
        Thread.sleep(forTimeInterval: 0.2)

        let (_, newHead) = try makeWorktree("gamma")
        watcher.sync(paths: [worktree])
        XCTAssertEqual(watcher.watchedPathsForTesting, [worktree], "the next sync must attach again")
        armed.append("armed")

        try renameBranch(head: newHead, to: "renamed")

        wait(for: [firedAfterReattach], timeout: 3)
        watcher.sync(paths: [])
    }

    /// The delete/rename handling must not fire on an ordinary branch rename:
    /// if git's lockfile swap surfaced as `.rename` on the directory, the watch
    /// would drop itself after the first rename and miss every later one.
    func testStillFiresForASecondRenameWithoutAResync() throws {
        let (worktree, head) = try makeWorktree("delta")
        let first = expectation(description: "first rename")
        first.assertForOverFulfill = false
        let second = expectation(description: "second rename")
        second.assertForOverFulfill = false
        let phase = ReportedPaths()

        let watcher = Worktree.HeadWatcher(debounce: .milliseconds(50)) { _ in
            if phase.first == nil {
                first.fulfill()
            } else {
                second.fulfill()
            }
        }
        watcher.sync(paths: [worktree])
        XCTAssertEqual(watcher.watchedPathsForTesting, [worktree], "the watch must attach first")

        try renameBranch(head: head, to: "one")
        wait(for: [first], timeout: 3)
        // replaceItemAt is several directory operations; let a straggler's
        // debounce run out so it cannot count as the second rename.
        Thread.sleep(forTimeInterval: 0.3)
        phase.append("second")
        XCTAssertEqual(watcher.watchedPathsForTesting, [worktree], "a rename must not drop the watch")

        try renameBranch(head: head, to: "two")
        wait(for: [second], timeout: 3)
        watcher.sync(paths: [])
    }

    /// The inverted expectation alone passed trivially if the watch never
    /// attached, so it is paired with a control: a second worktree that stays
    /// watched through the same writes must fire, proving events were flowing.
    func testDoesNotFireForAPathRemovedFromTheWatchedSet() throws {
        let (worktree, head) = try makeWorktree("beta")
        let (control, controlHead) = try makeWorktree("beta-control")
        let stayedQuiet = expectation(description: "no callback after unwatch")
        stayedQuiet.isInverted = true
        let controlFired = expectation(description: "the still-watched control fired")
        controlFired.assertForOverFulfill = false

        let watcher = Worktree.HeadWatcher(debounce: .milliseconds(50)) { path in
            if path == control {
                controlFired.fulfill()
            } else {
                stayedQuiet.fulfill()
            }
        }
        watcher.sync(paths: [worktree, control])
        XCTAssertEqual(watcher.watchedPathsForTesting, [worktree, control], "both watches must attach first")
        watcher.sync(paths: [control])
        XCTAssertEqual(watcher.watchedPathsForTesting, [control])

        try renameBranch(head: head, to: "renamed")
        try renameBranch(head: controlHead, to: "renamed")

        wait(for: [controlFired, stayedQuiet], timeout: 1)
        watcher.sync(paths: [])
    }

    /// A burst of writes must collapse into a single callback — that git dir is
    /// noisy (index rewrites on ordinary git activity), so an un-debounced
    /// watcher would spawn a git subprocess per event.
    func testCollapsesABurstOfWritesIntoOneCallback() throws {
        let (worktree, head) = try makeWorktree("gamma")
        let fired = expectation(description: "watcher reported once")
        fired.expectedFulfillmentCount = 1
        fired.assertForOverFulfill = true

        let watcher = Worktree.HeadWatcher(debounce: .milliseconds(300)) { _ in
            fired.fulfill()
        }
        watcher.sync(paths: [worktree])
        XCTAssertEqual(watcher.watchedPathsForTesting, [worktree])

        for i in 0 ..< 5 {
            try renameBranch(head: head, to: "burst-\(i)")
            Thread.sleep(forTimeInterval: 0.02)
        }

        wait(for: [fired], timeout: 5)
        watcher.sync(paths: [])
    }

    func testIgnoresPathsThatAreNotWorktrees() {
        let watcher = Worktree.HeadWatcher(debounce: .milliseconds(50)) { _ in
            XCTFail("should not watch a directory with no .git")
        }
        watcher.sync(paths: [tmpDir.appendingPathComponent("nope").path])
        XCTAssertTrue(watcher.watchedPathsForTesting.isEmpty)
        watcher.sync(paths: [])
    }

    func testSyncIsIdempotentAndDropsStalePaths() throws {
        let (alpha, _) = try makeWorktree("alpha2")
        let (beta, _) = try makeWorktree("beta2")

        let watcher = Worktree.HeadWatcher(debounce: .milliseconds(50)) { _ in }
        watcher.sync(paths: [alpha, beta])
        XCTAssertEqual(watcher.watchedPathsForTesting, Set([alpha, beta]))

        watcher.sync(paths: [alpha, beta])
        XCTAssertEqual(watcher.watchedPathsForTesting, Set([alpha, beta]))

        watcher.sync(paths: [alpha])
        XCTAssertEqual(watcher.watchedPathsForTesting, Set([alpha]))

        watcher.sync(paths: [])
    }
}
