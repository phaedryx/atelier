// ABOUTME: Tests for Git.Operations worktree resolution.
// ABOUTME: Validates detection of worktree directories and resolution to main repository.

@testable import Atelier
import XCTest

final class GitOperationsTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        // `try!` aborted the whole runner when the temp directory could not be made,
        // instead of failing this one test.
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    // MARK: - mainRepositoryPath

    func testMainRepositoryPathReturnsNilForNonGitDirectory() throws {
        let plainDir = tempDir.appendingPathComponent("plain")
        try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)

        XCTAssertNil(Git.Operations.mainRepositoryPath(for: plainDir.path))
    }

    func testMainRepositoryPathReturnsNilForMainRepo() throws {
        let repoDir = tempDir.appendingPathComponent("main-repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init"], in: repoDir)

        XCTAssertNil(Git.Operations.mainRepositoryPath(for: repoDir.path))
    }

    func testMainRepositoryPathResolvesWorktreeToMainRepo() throws {
        let repoDir = tempDir.appendingPathComponent("main-repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)

        let worktreeDir = tempDir.appendingPathComponent("worktree-branch")
        git(["worktree", "add", "-b", "test-branch", worktreeDir.path], in: repoDir)

        let result = Git.Operations.mainRepositoryPath(for: worktreeDir.path)
        XCTAssertEqual(
            URL(fileURLWithPath: result ?? "").standardizedFileURL.path,
            repoDir.standardizedFileURL.path
        )
    }

    func testMainRepositoryPathReturnsNilForNestedDirectoryInWorktree() throws {
        let repoDir = tempDir.appendingPathComponent("main-repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)

        let worktreeDir = tempDir.appendingPathComponent("worktree-branch")
        git(["worktree", "add", "-b", "test-branch", worktreeDir.path], in: repoDir)

        // A subdirectory inside the worktree doesn't have its own .git file
        let subDir = worktreeDir.appendingPathComponent("subdir")
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        XCTAssertNil(Git.Operations.mainRepositoryPath(for: subDir.path))
    }

    // MARK: - defaultBranch

    func testDefaultBranchReturnsLocalMainWhenNoRemote() throws {
        let repoDir = tempDir.appendingPathComponent("no-remote")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)

        let branch = Git.Operations.defaultBranch(at: repoDir.path)
        XCTAssertEqual(branch, "main")
    }

    func testDefaultBranchReturnsMasterWhenNoMainBranch() throws {
        let repoDir = tempDir.appendingPathComponent("master-repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "master"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)

        let branch = Git.Operations.defaultBranch(at: repoDir.path)
        XCTAssertEqual(branch, "master")
    }

    func testDefaultBranchReturnsHEADWhenNeitherMainNorMasterExist() throws {
        let repoDir = tempDir.appendingPathComponent("custom-branch")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "develop"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)

        let branch = Git.Operations.defaultBranch(at: repoDir.path)
        XCTAssertEqual(branch, "HEAD")
    }

    func testDefaultBranchPrefersOriginOverLocal() throws {
        // Create a non-bare "remote" repo with a commit on main
        let remoteDir = tempDir.appendingPathComponent("remote")
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: remoteDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: remoteDir)

        // Clone it so we have origin/main
        let repoDir = tempDir.appendingPathComponent("cloned")
        git(["clone", remoteDir.path, repoDir.path], in: tempDir)

        let branch = Git.Operations.defaultBranch(at: repoDir.path)
        XCTAssertTrue(branch.contains("origin"), "Expected origin-prefixed branch, got: \(branch)")
    }

    /// The fallback that is deliberately kept: with no remote there is no
    /// `origin/HEAD` for git to answer with, so `development` is still preferred
    /// over `main`. Deleting the preference outright rather than demoting it would
    /// have changed this case too, and this is the repository where `development`
    /// genuinely is the most likely default.
    func testDefaultBranchStillPrefersDevelopmentWhereGitSaysNothing() throws {
        let repoDir = tempDir.appendingPathComponent("dev-over-main")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)
        git(["branch", "development"], in: repoDir)

        let branch = Git.Operations.defaultBranch(at: repoDir.path)
        XCTAssertEqual(
            branch, "development",
            "with no origin/HEAD to consult, development is still the better guess than main"
        )
    }

    /// The regression this reordering is for, and it is the ordinary case rather
    /// than a contrived one: a plain `git clone` sets `refs/remotes/origin/HEAD`
    /// (verified, git 2.55.0), so a repository whose real default is `main` and
    /// which merely *carries* a long-lived `development` branch used to answer
    /// `origin/development` to every caller — the base new worktrees were cut from,
    /// the Changes tab's diff base, the ahead count, prune's clean decision and the
    /// exported `ATELIER_DEFAULT_BRANCH`.
    func testDefaultBranchPrefersOriginHEADOverADevelopmentBranch() throws {
        let remoteDir = tempDir.appendingPathComponent("remote-dev")
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: remoteDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: remoteDir)
        git(["branch", "development"], in: remoteDir)

        let repoDir = tempDir.appendingPathComponent("cloned-dev")
        git(["clone", remoteDir.path, repoDir.path], in: tempDir)

        // Precondition: this test is only meaningful while origin/development is
        // there to lose to origin/HEAD.
        XCTAssertTrue(
            git(["rev-parse", "--verify", "origin/development"], in: repoDir),
            "precondition: the development branch must have been cloned"
        )

        let branch = Git.Operations.defaultBranch(at: repoDir.path)
        XCTAssertEqual(
            branch, "origin/main",
            "git's own origin/HEAD must win over a development branch that merely exists"
        )
    }

    func testDefaultBranchUsesOriginHEADWhenNoDevelopment() throws {
        // origin/HEAD is now consulted first rather than third, so this passes for a
        // simpler reason than it used to — but it is still the case worth pinning:
        // a clone sets origin/HEAD to the remote's default branch (here: master).
        let remoteDir = tempDir.appendingPathComponent("remote-head")
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)
        git(["init", "-b", "master"], in: remoteDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: remoteDir)

        let repoDir = tempDir.appendingPathComponent("cloned-head")
        git(["clone", remoteDir.path, repoDir.path], in: tempDir)
        // Ensure origin/HEAD points at the remote default branch.
        git(["remote", "set-head", "origin", "--auto"], in: repoDir)

        let branch = Git.Operations.defaultBranch(at: repoDir.path)
        XCTAssertEqual(branch, "origin/master",
                       "origin/HEAD must resolve the default, got: \(branch)")
    }

    /// The cache lives here rather than in `AppEnvironment` because callers like
    /// `mergeBase`, `hasBranchCommits` and `BaseBranchSetting.repositoryDefault`
    /// never touch `AppEnvironment` at all. Deleting the repository between the
    /// two calls is what makes this a test of the cache rather than of git: an
    /// uncached second call has no directory to run in and would fall through to
    /// the `"HEAD"` sentinel.
    func testDefaultBranchCachesTheAnswerPerDirectory() throws {
        let repoDir = tempDir.appendingPathComponent("cached")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)

        XCTAssertEqual(Git.Operations.defaultBranch(at: repoDir.path), "main")

        try FileManager.default.removeItem(at: repoDir)
        XCTAssertEqual(
            Git.Operations.defaultBranch(at: repoDir.path), "main",
            "the second call re-ran git instead of reading the cache"
        )
    }

    /// `"HEAD"` means "resolved nothing", which for a fresh project usually means
    /// `origin/HEAD` has not been fetched yet. Caching it would pin the wrong
    /// answer for the process's whole life, and nothing would ever re-probe.
    func testDefaultBranchDoesNotCacheTheUnresolvedSentinel() throws {
        let repoDir = tempDir.appendingPathComponent("sentinel")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "feature-only"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)

        XCTAssertEqual(Git.Operations.defaultBranch(at: repoDir.path), "HEAD")

        git(["branch", "main"], in: repoDir)
        XCTAssertEqual(
            Git.Operations.defaultBranch(at: repoDir.path), "main",
            "the sentinel was cached, so the real answer could never be seen"
        )
    }

    // MARK: - fetchDefaultBranch

    func testFetchDefaultBranchDoesNotCrashWithoutRemote() throws {
        let repoDir = tempDir.appendingPathComponent("no-remote-fetch")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)

        // Should return silently without crashing
        Git.Operations.fetchDefaultBranch(at: repoDir.path)
    }

    func testFetchDefaultBranchDoesNotCrashForNonGitDirectory() throws {
        let plainDir = tempDir.appendingPathComponent("not-a-repo")
        try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)

        // Should return silently without crashing
        Git.Operations.fetchDefaultBranch(at: plainDir.path)
    }

    func testFetchDefaultBranchDoesNotCrashWithUnreachableRemote() throws {
        let repoDir = tempDir.appendingPathComponent("bad-remote")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)
        git(["remote", "add", "origin", "https://invalid.example.com/repo.git"], in: repoDir)

        // Should fail silently (timeout or network error)
        Git.Operations.fetchDefaultBranch(at: repoDir.path)
    }

    // MARK: - currentBranch

    func testCurrentBranchReturnsActiveBranch() throws {
        let repoDir = tempDir.appendingPathComponent("branch-test")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)

        XCTAssertEqual(Git.Operations.currentBranch(at: repoDir.path), "main")
    }

    func testCurrentBranchReturnsNilForNonGitDirectory() throws {
        let plainDir = tempDir.appendingPathComponent("not-a-repo")
        try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)

        XCTAssertNil(Git.Operations.currentBranch(at: plainDir.path))
    }

    func testCurrentBranchReturnsWorktreeBranch() throws {
        let repoDir = tempDir.appendingPathComponent("main-repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)

        let worktreeDir = tempDir.appendingPathComponent("wt")
        git(["worktree", "add", "-b", "ff/my-feature", worktreeDir.path], in: repoDir)

        XCTAssertEqual(Git.Operations.currentBranch(at: worktreeDir.path), "ff/my-feature")
    }

    // MARK: - deleteLocalBranch

    func testDeleteLocalBranchRemovesBranch() throws {
        let repoDir = tempDir.appendingPathComponent("delete-branch")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)
        git(["branch", "feature"], in: repoDir)

        XCTAssertNil(Git.Operations.deleteLocalBranch(at: repoDir.path, branchName: "feature").gitFailure)

        // Verify branch no longer exists
        let result = git(["rev-parse", "--verify", "refs/heads/feature"], in: repoDir, mayFail: true)
        XCTAssertFalse(result, "Branch should have been deleted")
    }

    // MARK: - fetchDefaultBranch

    func testFetchDefaultBranchSkipsWithoutRemote() throws {
        let repoDir = tempDir.appendingPathComponent("no-remote-update")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)

        // Should return silently without crashing
        Git.Operations.fetchDefaultBranch(at: repoDir.path)
    }

    func testFetchDefaultBranchDoesNotMoveLocalRef() throws {
        // Create a "remote" repo
        let remoteDir = tempDir.appendingPathComponent("remote")
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: remoteDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: remoteDir)

        // Clone it
        let repoDir = tempDir.appendingPathComponent("local")
        git(["clone", remoteDir.path, repoDir.path], in: tempDir)

        // Record the initial commit
        let beforeSHA = gitOutput(["rev-parse", "refs/heads/main"], in: repoDir)

        // Add a new commit to remote
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "second"], in: remoteDir)

        // Fetch should update remote tracking ref but not local main
        Git.Operations.fetchDefaultBranch(at: repoDir.path)

        let afterSHA = gitOutput(["rev-parse", "refs/heads/main"], in: repoDir)
        XCTAssertEqual(beforeSHA, afterSHA, "Local main should not have moved")

        let remoteSHA = gitOutput(["rev-parse", "refs/remotes/origin/main"], in: repoDir)
        XCTAssertNotEqual(beforeSHA, remoteSHA, "Remote tracking ref should have advanced")
    }

    /// A naive `replacingOccurrences(of: "origin/", with: "")` deletes every match, not just a
    /// leading one. A remote whose default branch is itself named `feature/origin/thing` would
    /// have that resolved to the nonexistent `feature/thing`, so the fetch below would silently
    /// do nothing and the remote-tracking ref would never advance.
    func testFetchDefaultBranchStripsOnlyALeadingOriginPrefix() throws {
        let remoteDir = tempDir.appendingPathComponent("remote-embedded-origin")
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)
        git(["init", "-b", "feature/origin/thing"], in: remoteDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: remoteDir)

        let repoDir = tempDir.appendingPathComponent("cloned-embedded-origin")
        git(["clone", remoteDir.path, repoDir.path], in: tempDir)

        let beforeSHA = gitOutput(["rev-parse", "refs/remotes/origin/feature/origin/thing"], in: repoDir)

        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "second"], in: remoteDir)

        // Resolves via the symbolic-ref branch of `fetchDefaultBranch`, since no `branch:` is given.
        Git.Operations.fetchDefaultBranch(at: repoDir.path)

        let afterSHA = gitOutput(["rev-parse", "refs/remotes/origin/feature/origin/thing"], in: repoDir)
        XCTAssertNotEqual(
            beforeSHA, afterSHA,
            "fetchDefaultBranch must fetch \"feature/origin/thing\" by its real name; a substring " +
                "strip mangles it into \"feature/thing\", which does not exist on the remote"
        )
    }

    // MARK: - stripOriginPrefix

    func testStripOriginPrefixRemovesOnlyALeadingMatch() {
        XCTAssertEqual(Git.Operations.stripOriginPrefix("origin/main"), "main")
        XCTAssertEqual(
            Git.Operations.stripOriginPrefix("origin/feature/origin/thing"), "feature/origin/thing",
            "an origin/ occurring again inside the ref must survive the strip"
        )
        XCTAssertEqual(
            Git.Operations.stripOriginPrefix("origin/origin/main"), "origin/main",
            "only the leading occurrence is a prefix; the second is part of the name"
        )
        XCTAssertEqual(
            Git.Operations.stripOriginPrefix("main"), "main",
            "a ref with no origin/ prefix at all must pass through unchanged"
        )
    }

    // MARK: - fileStatuses

    func testFileStatusesReturnsModifiedForTrackedChanges() throws {
        let repoDir = tempDir.appendingPathComponent("status-modified")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)

        let filePath = repoDir.appendingPathComponent("tracked.txt")
        try "original".write(to: filePath, atomically: true, encoding: .utf8)
        git(["add", "tracked.txt"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "init"], in: repoDir)

        try "changed".write(to: filePath, atomically: true, encoding: .utf8)

        let statuses = Git.Operations.fileStatuses(at: repoDir.path)
        XCTAssertEqual(statuses["tracked.txt"], .modified)
    }

    func testFileStatusesReturnsUntrackedForNewFiles() throws {
        let repoDir = tempDir.appendingPathComponent("status-untracked")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)

        try "new file".write(
            to: repoDir.appendingPathComponent("untracked.txt"),
            atomically: true, encoding: .utf8
        )

        let statuses = Git.Operations.fileStatuses(at: repoDir.path)
        XCTAssertEqual(statuses["untracked.txt"], .untracked)
    }

    func testFileStatusesReturnsIgnoredForGitignored() throws {
        let repoDir = tempDir.appendingPathComponent("status-ignored")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)

        try "build/\n".write(
            to: repoDir.appendingPathComponent(".gitignore"),
            atomically: true, encoding: .utf8
        )
        let buildDir = repoDir.appendingPathComponent("build")
        try FileManager.default.createDirectory(at: buildDir, withIntermediateDirectories: true)
        try "artifact".write(
            to: buildDir.appendingPathComponent("output.o"),
            atomically: true, encoding: .utf8
        )

        let statuses = Git.Operations.fileStatuses(at: repoDir.path)
        XCTAssertEqual(statuses["build"], .ignored)
    }

    func testFileStatusesReturnsEmptyForNonGitDirectory() throws {
        let plainDir = tempDir.appendingPathComponent("no-git")
        try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)

        let statuses = Git.Operations.fileStatuses(at: plainDir.path)
        XCTAssertTrue(statuses.isEmpty)
    }

    func testFileStatusesHandlesRenames() throws {
        let repoDir = tempDir.appendingPathComponent("status-rename")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)

        try "content".write(
            to: repoDir.appendingPathComponent("old.txt"),
            atomically: true, encoding: .utf8
        )
        git(["add", "old.txt"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "init"], in: repoDir)

        git(["mv", "old.txt", "new.txt"], in: repoDir)

        let statuses = Git.Operations.fileStatuses(at: repoDir.path)
        XCTAssertEqual(statuses["new.txt"], .modified)
    }

    /// Without `-z` git C-quotes a non-ASCII path — `café.txt` arrives as
    /// `"caf\303\251.txt"` — and the file tree looks its badge up by the spelling
    /// `contentsOfDirectory` returned, which that never matches. Every non-ASCII
    /// file therefore showed no modified and no untracked badge at all.
    func testFileStatusesSpellsNonASCIIPathsAsTheyAreOnDisk() throws {
        let repoDir = tempDir.appendingPathComponent("status-non-ascii")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)

        let tracked = repoDir.appendingPathComponent("café.txt")
        try "original".write(to: tracked, atomically: true, encoding: .utf8)
        git(["add", "café.txt"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "init"], in: repoDir)
        try "changed".write(to: tracked, atomically: true, encoding: .utf8)
        try "new".write(
            to: repoDir.appendingPathComponent("ünt racked.txt"),
            atomically: true, encoding: .utf8
        )

        let statuses = Git.Operations.fileStatuses(at: repoDir.path)

        XCTAssertEqual(statuses["café.txt"], .modified)
        XCTAssertEqual(statuses["ünt racked.txt"], .untracked)
    }

    /// Under `-z` a rename spends two records — destination first, then origin — and
    /// the origin has to be consumed. Left in the stream it is read as an entry whose
    /// first two characters happen to look like a status, so `old.txt` would add a
    /// phantom `.txt` key and everything after it would be one record out of step.
    func testFileStatusesDropsTheOriginHalfOfARename() throws {
        let repoDir = tempDir.appendingPathComponent("status-rename-origin")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)

        try "content".write(
            to: repoDir.appendingPathComponent("old.txt"),
            atomically: true, encoding: .utf8
        )
        git(["add", "old.txt"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "init"], in: repoDir)

        git(["mv", "old.txt", "café name.txt"], in: repoDir)

        let statuses = Git.Operations.fileStatuses(at: repoDir.path)

        XCTAssertEqual(statuses["café name.txt"], .modified)
        XCTAssertEqual(
            Set(statuses.keys), ["café name.txt"],
            "the origin path must not survive as an entry of its own"
        )
    }

    // MARK: - registeredWorktrees

    /// The cheap listing behind stranded-workstream repair: one
    /// `worktree list --porcelain` and no per-row status probes, unlike
    /// `listWorktreesWithInfo`. Branch matters as much as path here — repair
    /// matches on it, because a name freed by a purge and reused would otherwise
    /// reattach a record to the wrong worktree.
    func testRegisteredWorktreesReportsEachWorktreeWithItsBranch() throws {
        let repoDir = tempDir.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)
        let worktree = tempDir.appendingPathComponent("feature")
        git(["worktree", "add", "-b", "feature", worktree.path], in: repoDir)

        let registered = try XCTUnwrap(Git.Operations.registeredWorktrees(at: repoDir.path))
        let byBranch = Dictionary(uniqueKeysWithValues: registered.compactMap { entry in
            entry.branch.map { ($0, entry.path) }
        })

        XCTAssertEqual(registered.count, 2, "expected the main checkout and one linked worktree")
        XCTAssertEqual(byBranch["feature"].map { URL(fileURLWithPath: $0).standardizedFileURL.path },
                       worktree.standardizedFileURL.path)
        XCTAssertNotNil(byBranch["main"])
    }

    /// The `.bare` container is itself a row in `worktree list`. It has no work
    /// tree, so it is not something a workstream can be pointed at.
    func testRegisteredWorktreesSkipsTheBareEntry() throws {
        let origin = tempDir.appendingPathComponent("origin")
        try FileManager.default.createDirectory(at: origin, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: origin)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: origin)
        let container = tempDir.appendingPathComponent("container")
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        git(["clone", "--bare", "-q", origin.path, ".bare"], in: container)
        let bare = container.appendingPathComponent(".bare")

        let registered = try XCTUnwrap(Git.Operations.registeredWorktrees(at: bare.path))

        XCTAssertTrue(
            registered.allSatisfy { !$0.path.hasSuffix(".bare") },
            "the bare repository was surfaced as a worktree"
        )
    }

    /// Nil is "could not ask", which is a different answer from "nothing is
    /// registered". Repair discards a record only on the second, so collapsing
    /// the two would let a transient git failure look like proof that a
    /// worktree is gone.
    func testRegisteredWorktreesReturnsNilWhenGitCannotAnswer() throws {
        let plainDir = tempDir.appendingPathComponent("not-a-repo")
        try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)

        XCTAssertNil(Git.Operations.registeredWorktrees(at: plainDir.path))
    }

    /// A detached worktree has no branch to match on, so repair leaves it alone
    /// rather than guessing. It must still be listed.
    func testRegisteredWorktreesReportsNoBranchForADetachedWorktree() throws {
        let repoDir = tempDir.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)
        let detached = tempDir.appendingPathComponent("detached")
        git(["worktree", "add", "--detach", detached.path, "HEAD"], in: repoDir)

        let registered = try XCTUnwrap(Git.Operations.registeredWorktrees(at: repoDir.path))
        let entry = registered.first {
            URL(fileURLWithPath: $0.path).standardizedFileURL.path == detached.standardizedFileURL.path
        }

        XCTAssertNotNil(entry, "the detached worktree was dropped from the listing")
        XCTAssertNil(entry?.branch)
    }

    /// The two cases `GitWorktreeListingTests` can only assert against a
    /// hand-written fixture, pinned here against real git so the fixture cannot
    /// be green against a contract git does not actually have: a path with a
    /// space in it — porcelain neither quotes nor escapes it — and a branch whose
    /// name contains slashes.
    ///
    /// Both are what the parser's "take the whole remainder of the line" and
    /// "strip exactly the `refs/heads/` prefix" rules exist for, and both are
    /// silently wrong under any tokenizing implementation.
    func testRegisteredWorktreesSurvivesASpacedPathAndASlashedBranch() throws {
        let repoDir = tempDir.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)
        let spaced = tempDir.appendingPathComponent("my worktree")
        git(["worktree", "add", "-b", "feat/nested/thing", spaced.path], in: repoDir)

        let registered = try XCTUnwrap(Git.Operations.registeredWorktrees(at: repoDir.path))
        let entry = registered.first { $0.branch == "feat/nested/thing" }

        XCTAssertNotNil(entry, "a slashed branch name was truncated or dropped")
        XCTAssertEqual(
            entry.map { URL(fileURLWithPath: $0.path).standardizedFileURL.path },
            spaced.standardizedFileURL.path,
            "the path was cut at the space"
        )
    }

    /// `worktreePath(forBranch:)` matches on the full `refs/heads/<branch>`, so
    /// the slashed name has to round-trip through that form too.
    func testWorktreePathForBranchFindsASlashedBranch() throws {
        let repoDir = tempDir.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)
        let nested = tempDir.appendingPathComponent("nested")
        git(["worktree", "add", "-b", "feat/nested/thing", nested.path], in: repoDir)

        let found = try XCTUnwrap(
            Git.Operations.worktreePath(forBranch: "feat/nested/thing", at: repoDir.path)
        )

        XCTAssertEqual(
            URL(fileURLWithPath: found).standardizedFileURL.path,
            nested.standardizedFileURL.path
        )
        XCTAssertNil(
            Git.Operations.worktreePath(forBranch: "thing", at: repoDir.path),
            "the branch's last path component is not the branch"
        )
    }

    // MARK: - pruneCleanWorktrees

    func testPruneCleanWorktreesPrunesOnlyRequestedPaths() throws {
        let repoDir = tempDir.appendingPathComponent("prune-filtered")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)

        let worktreeA = tempDir.appendingPathComponent("worktree-a")
        let worktreeB = tempDir.appendingPathComponent("worktree-b")
        XCTAssertTrue(git(["worktree", "add", "-b", "feature/a", worktreeA.path], in: repoDir))
        XCTAssertTrue(git(["worktree", "add", "-b", "feature/b", worktreeB.path], in: repoDir))

        let pruned = Git.Operations.pruneCleanWorktrees(
            at: repoDir.path,
            onlyPaths: Set([worktreeA.path])
        )

        XCTAssertEqual(pruned, Set([worktreeA.standardizedFileURL.path]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: worktreeA.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: worktreeB.path))
    }

    /// `applyPrunedWorktrees` used to drop every *attempted* path from the project's
    /// workstream list, so a worktree git refused to remove vanished from the sidebar
    /// while its directory sat on disk. It can only drop the right ones if this
    /// returns which ones actually went.
    func testPruneCleanWorktreesReportsOnlyTheOnesItRemoved() throws {
        let repoDir = tempDir.appendingPathComponent("prune-partial")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        XCTAssertTrue(git(["init", "-b", "main"], in: repoDir))
        XCTAssertTrue(git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
                           "commit", "--allow-empty", "-m", "init"], in: repoDir))

        let clean = tempDir.appendingPathComponent("prune-clean")
        let locked = tempDir.appendingPathComponent("prune-locked")
        XCTAssertTrue(git(["worktree", "add", "-b", "feature/clean", clean.path], in: repoDir))
        XCTAssertTrue(git(["worktree", "add", "-b", "feature/locked", locked.path], in: repoDir))
        // A *locked* worktree, not a dirty one. A dirty worktree is filtered out by
        // `isDirty` before removal is ever attempted, so it would exercise the
        // selection rather than the reporting, and this test would pass whether or
        // not the return distinguishes attempted from removed — confirmed by
        // mutation. A locked worktree is clean to `git status` and still refused by
        // `git worktree remove`, which is the case that actually reaches the branch.
        XCTAssertTrue(git(["worktree", "lock", locked.path], in: repoDir))

        let pruned = Git.Operations.pruneCleanWorktrees(
            at: repoDir.path,
            onlyPaths: Set([clean.path, locked.path])
        )

        XCTAssertEqual(pruned, Set([clean.standardizedFileURL.path]), "only the one git actually removed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: clean.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: locked.path), "git refused; the directory stays")
    }

    /// Prune selects on "clean", so a worktree whose cleanliness never got
    /// established must not be selected — regardless of what the caller asked for.
    func testPruneCleanWorktreesSkipsWorktreesItCouldNotVet() throws {
        let repoDir = tempDir.appendingPathComponent("prune-unknown")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        // `develop` resolves to no base branch, so hasBranchCommits cannot tell.
        XCTAssertTrue(git(["init", "-b", "develop"], in: repoDir))
        XCTAssertTrue(git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
                           "commit", "--allow-empty", "-m", "init"], in: repoDir))
        let worktree = tempDir.appendingPathComponent("prune-unvetted")
        XCTAssertTrue(git(["worktree", "add", "-b", "feature/unvetted", worktree.path], in: repoDir))

        let pruned = Git.Operations.pruneCleanWorktrees(at: repoDir.path, onlyPaths: Set([worktree.path]))

        XCTAssertTrue(pruned.isEmpty, "cleanliness was never established, so this is not a clean worktree")
        XCTAssertTrue(FileManager.default.fileExists(atPath: worktree.path))
    }

    /// `repoInfo` collapsed a failed `git status` into `isDirty: false`, and the
    /// Repository section renders that as a green "Clean". Worse, the badge that
    /// opens the changes popover was gated on `isDirty`, so the popover's own
    /// "could not be read" branch was unreachable in exactly the case it was
    /// written for.
    func testRepoInfoSaysItCouldNotTellRatherThanClean() throws {
        let repoDir = tempDir.appendingPathComponent("repoinfo-unreadable")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        XCTAssertTrue(git(["init", "-b", "main"], in: repoDir))
        XCTAssertTrue(git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
                           "commit", "--allow-empty", "-m", "init"], in: repoDir))
        try "unsaved".write(to: repoDir.appendingPathComponent("scratch.txt"), atomically: true, encoding: .utf8)
        // Breaks `git status` and nothing else. A corrupt `.git/index` would be
        // the wrong fixture: it fails every git command, so the probe would
        // return nil for a reason that has nothing to do with status itself.
        XCTAssertTrue(git(["config", "status.showUntrackedFiles", "bogus"], in: repoDir))

        let info = Git.Operations.repoInfo(at: repoDir.path)

        XCTAssertTrue(info.isRepo)
        XCTAssertTrue(info.isDirtyUnknown, "the probe failed; \"not dirty\" was never established")
    }

    /// The positive control. An always-unknown flag would put a permanent warning
    /// on every clean repository and make the green "Clean" unreachable.
    func testRepoInfoReportsAReadableCleanTreeAsKnown() throws {
        let repoDir = tempDir.appendingPathComponent("repoinfo-clean")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        XCTAssertTrue(git(["init", "-b", "main"], in: repoDir))
        XCTAssertTrue(git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
                           "commit", "--allow-empty", "-m", "init"], in: repoDir))

        let info = Git.Operations.repoInfo(at: repoDir.path)

        XCTAssertFalse(info.isDirty)
        XCTAssertFalse(info.isDirtyUnknown, "git status ran and found a clean tree")
    }

    /// A directory that is not a repository has no tree whose cleanliness could be
    /// in question — that is an answer, not a failed look, and must not warn.
    func testRepoInfoOnANonRepositoryIsNotReportedAsUnknown() throws {
        let plainDir = tempDir.appendingPathComponent("repoinfo-not-a-repo")
        try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)

        let info = Git.Operations.repoInfo(at: plainDir.path)

        XCTAssertFalse(info.isRepo)
        XCTAssertFalse(info.isDirtyUnknown)
    }

    // MARK: - Probes that must not report "clean" when they could not look

    func testHasUncommittedChangesSaysItCouldNotTellRatherThanClean() throws {
        let plainDir = tempDir.appendingPathComponent("not-a-repo-status")
        try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)

        XCTAssertNil(Git.Operations.hasUncommittedChanges(at: plainDir.path))
    }

    func testHasUncommittedChangesDistinguishesCleanFromDirty() throws {
        let repoDir = tempDir.appendingPathComponent("status-states")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        XCTAssertTrue(git(["init", "-b", "main"], in: repoDir))
        XCTAssertTrue(git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
                           "commit", "--allow-empty", "-m", "init"], in: repoDir))

        XCTAssertEqual(Git.Operations.hasUncommittedChanges(at: repoDir.path), false)

        try "x".write(to: repoDir.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        XCTAssertEqual(Git.Operations.hasUncommittedChanges(at: repoDir.path), true)
    }

    /// Same `"HEAD"` sentinel `mergeBase` guards against: `git log HEAD..HEAD` is a
    /// valid empty range that exits 0, so an unresolvable base branch used to report
    /// "no branch commits" with full confidence.
    func testHasBranchCommitsSaysItCouldNotTellWhenTheBaseDoesNotResolve() throws {
        let repoDir = tempDir.appendingPathComponent("develop-only")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        XCTAssertTrue(git(["init", "-b", "develop"], in: repoDir))
        XCTAssertTrue(git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
                           "commit", "--allow-empty", "-m", "init"], in: repoDir))
        XCTAssertEqual(Git.Operations.defaultBranch(at: repoDir.path), "HEAD", "precondition")

        XCTAssertNil(Git.Operations.hasBranchCommits(at: repoDir.path, projectPath: repoDir.path))
    }

    func testHasBranchCommitsDistinguishesNoneFromSome() throws {
        let repoDir = tempDir.appendingPathComponent("branch-commits")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        XCTAssertTrue(git(["init", "-b", "main"], in: repoDir))
        XCTAssertTrue(git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
                           "commit", "--allow-empty", "-m", "init"], in: repoDir))

        let worktree = tempDir.appendingPathComponent("wt-commits")
        XCTAssertTrue(git(["worktree", "add", "-b", "feature", worktree.path], in: repoDir))
        XCTAssertEqual(Git.Operations.hasBranchCommits(at: worktree.path, projectPath: repoDir.path), false)

        XCTAssertTrue(git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
                           "commit", "--allow-empty", "-m", "ahead"], in: worktree))
        XCTAssertEqual(Git.Operations.hasBranchCommits(at: worktree.path, projectPath: repoDir.path), true)
    }

    /// A repository with no remote at all is not a probe failure, so it must
    /// report a definite answer, not "unknown" — and that answer is "unpushed",
    /// because there is nowhere its commits could be recovered from.
    func testHasUnpushedCommitsWithNoUpstreamReportsTrueWhenThereAreCommits() throws {
        let repoDir = tempDir.appendingPathComponent("unpushed-no-upstream")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        XCTAssertTrue(git(["init", "-b", "main"], in: repoDir))
        XCTAssertTrue(git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
                           "commit", "--allow-empty", "-m", "init"], in: repoDir))

        XCTAssertEqual(Git.Operations.hasUnpushedCommits(at: repoDir.path), true)
    }

    /// With no remote, a branch cut from another local branch holds nothing a
    /// purge would lose until it gets a commit of its own: the commits under it
    /// are still on the branch it was cut from. Asking only about remotes
    /// reported every one of them as unpushed, so an untouched workstream in a
    /// repository with no remote-tracking refs always said "Purge Anyway".
    ///
    /// The commit afterwards is what proves the current branch is excluded from
    /// `--branches`: if it were not, its own commit would be "on a branch" and
    /// this would answer false.
    func testHasUnpushedCommitsCountsOnlyWhatNoOtherBranchHolds() throws {
        let repoDir = tempDir.appendingPathComponent("unpushed-local-base")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        XCTAssertTrue(git(["init", "-b", "main"], in: repoDir))
        XCTAssertTrue(git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
                           "commit", "--allow-empty", "-m", "init"], in: repoDir))
        let worktree = tempDir.appendingPathComponent("unpushed-local-feature")
        XCTAssertTrue(git(["worktree", "add", "-q", "-b", "feature", worktree.path], in: repoDir))

        XCTAssertEqual(Git.Operations.hasUnpushedCommits(at: worktree.path), false)

        XCTAssertTrue(git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
                           "commit", "--allow-empty", "-m", "mine"], in: worktree))
        XCTAssertEqual(Git.Operations.hasUnpushedCommits(at: worktree.path), true)
    }

    /// Whether every commit on a local branch is reachable from some remote —
    /// what lets purge delete a pre-existing branch without losing anything.
    func testBranchIsOnRemotes() throws {
        let remote = tempDir.appendingPathComponent("on-remotes-origin")
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        XCTAssertTrue(git(["init", "-b", "main"], in: remote))
        XCTAssertTrue(git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
                           "commit", "--allow-empty", "-m", "init"], in: remote))
        let local = tempDir.appendingPathComponent("on-remotes-clone")
        XCTAssertTrue(git(["clone", remote.path, local.path], in: tempDir))

        XCTAssertEqual(Git.Operations.branchIsOnRemotes("main", at: local.path), true)
        XCTAssertTrue(git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
                           "commit", "--allow-empty", "-m", "ahead"], in: local))
        XCTAssertEqual(Git.Operations.branchIsOnRemotes("main", at: local.path), false)
        XCTAssertNil(Git.Operations.branchIsOnRemotes("no-such-branch", at: local.path))
        XCTAssertNil(Git.Operations.branchIsOnRemotes("main", at: tempDir.path))
    }

    /// The ordinary "nothing to push" case: a branch that is up to date with its
    /// upstream.
    func testHasUnpushedCommitsWithAnUpToDateUpstreamReportsFalse() throws {
        let remote = tempDir.appendingPathComponent("unpushed-remote")
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        XCTAssertTrue(git(["init", "-b", "main"], in: remote))
        XCTAssertTrue(git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
                           "commit", "--allow-empty", "-m", "init"], in: remote))

        let local = tempDir.appendingPathComponent("unpushed-clone")
        XCTAssertTrue(git(["clone", remote.path, local.path], in: tempDir))

        XCTAssertEqual(Git.Operations.hasUnpushedCommits(at: local.path), false)

        XCTAssertTrue(git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
                           "commit", "--allow-empty", "-m", "ahead"], in: local))
        XCTAssertEqual(Git.Operations.hasUnpushedCommits(at: local.path), true)
    }

    /// `rev-list HEAD --not --remotes` cannot answer for a directory that is
    /// not a repository at all — it exits non-zero — so this must not read as
    /// "nothing unpushed", the same rule `hasUncommittedChanges` follows.
    func testHasUnpushedCommitsSaysItCouldNotTellRatherThanNothingToPush() throws {
        let plainDir = tempDir.appendingPathComponent("not-a-repo-unpushed")
        try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)

        XCTAssertNil(Git.Operations.hasUnpushedCommits(at: plainDir.path))
    }

    /// A repository that exists but has never had a commit made in it is the one
    /// case where the probe fails for the same non-zero-exit reason a genuine
    /// probe failure would — `HEAD` does not resolve. It is indistinguishable from that failure here, so it is
    /// reported as unknown rather than as "nothing to push" — this used to
    /// answer `false` with full confidence.
    func testHasUnpushedCommitsOnARepositoryWithNoCommitsAtAllReportsUnknown() throws {
        let repoDir = tempDir.appendingPathComponent("unborn-head")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        XCTAssertTrue(git(["init", "-b", "main"], in: repoDir))

        XCTAssertNil(Git.Operations.hasUnpushedCommits(at: repoDir.path))
    }

    /// Prune has to fail closed: a worktree whose cleanliness could not be
    /// established is not a clean worktree.
    func testListWorktreesMarksCleanlinessUnknownWhenABaseBranchDoesNotResolve() throws {
        let repoDir = tempDir.appendingPathComponent("unknown-cleanliness")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        XCTAssertTrue(git(["init", "-b", "develop"], in: repoDir))
        XCTAssertTrue(git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
                           "commit", "--allow-empty", "-m", "init"], in: repoDir))
        let worktree = tempDir.appendingPathComponent("wt-unknown")
        XCTAssertTrue(git(["worktree", "add", "-b", "feature/unknown", worktree.path], in: repoDir))

        let infos = Git.Operations.listWorktreesWithInfo(at: repoDir.path)
        let linked = try XCTUnwrap(infos.first { !$0.isMain })

        XCTAssertTrue(linked.cleanlinessUnknown, "the base branch did not resolve, so 'no commits' was never established")
    }

    func testListWorktreesReportsKnownCleanlinessForAnOrdinaryRepository() throws {
        let repoDir = tempDir.appendingPathComponent("known-cleanliness")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        XCTAssertTrue(git(["init", "-b", "main"], in: repoDir))
        XCTAssertTrue(git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
                           "commit", "--allow-empty", "-m", "init"], in: repoDir))
        let worktree = tempDir.appendingPathComponent("wt-known")
        XCTAssertTrue(git(["worktree", "add", "-b", "feature/known", worktree.path], in: repoDir))

        let infos = Git.Operations.listWorktreesWithInfo(at: repoDir.path)
        let linked = try XCTUnwrap(infos.first { !$0.isMain })

        XCTAssertFalse(linked.cleanlinessUnknown, "both probes ran here; an always-true flag would make Prune useless")
        XCTAssertFalse(linked.isDirty)
        XCTAssertFalse(linked.hasBranchCommits)
    }

    // MARK: - uncommittedDiffFiles (Changes tab tracer)

    func testUncommittedDiffFilesListsModifiedTrackedFile() throws {
        let repoDir = tempDir.appendingPathComponent("changes-repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        let file = repoDir.appendingPathComponent("a.swift")
        try "let original = 1\n".write(to: file, atomically: true, encoding: .utf8)
        git(["add", "."], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "init"], in: repoDir)

        // Modify the tracked file without committing.
        try "let modified = 2\n".write(to: file, atomically: true, encoding: .utf8)

        let files = Git.Operations.uncommittedDiffFiles(at: repoDir.path)
        XCTAssertGreaterThanOrEqual(files.count, 1)
        XCTAssertTrue(files.contains { $0.relativePath == "a.swift" && $0.status == .modified })
    }

    func testFileContentReturnsCommittedContentForRef() throws {
        let repoDir = tempDir.appendingPathComponent("content-repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        let file = repoDir.appendingPathComponent("a.swift")
        try "let original = 1\n".write(to: file, atomically: true, encoding: .utf8)
        git(["add", "."], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "init"], in: repoDir)

        let content = Git.Operations.fileContent(at: repoDir.path, ref: "HEAD", filePath: "a.swift")
        XCTAssertEqual(content, "let original = 1\n")
    }

    // MARK: - Pipe-deadlock fix (Hardening 4)

    func testFileContentReturnsFullContentForLargeFile() throws {
        // A file larger than the ~64 KB pipe buffer must be returned in full
        // (stdout drained before waitUntilExit; no truncation, no deadlock).
        let repoDir = tempDir.appendingPathComponent("large-blob")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)

        // 256 KB of text — well over the macOS pipe buffer.
        let line = "the quick brown fox jumps over the lazy dog\n"
        var big = ""
        big.reserveCapacity(300_000)
        while big.utf8.count < 256 * 1024 {
            big += line
        }
        let expectedCount = big.utf8.count
        let file = repoDir.appendingPathComponent("big.txt")
        try big.write(to: file, atomically: true, encoding: .utf8)
        git(["add", "."], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "big"], in: repoDir)

        let content = Git.Operations.fileContent(at: repoDir.path, ref: "HEAD", filePath: "big.txt")
        XCTAssertNotNil(content)
        XCTAssertEqual(content?.utf8.count, expectedCount, "Large git output must not be truncated")
    }

    // MARK: - mergeBase

    func testMergeBaseReturnsCommonAncestor() throws {
        let repoDir = tempDir.appendingPathComponent("mb-repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        let file = repoDir.appendingPathComponent("a.txt")
        try "base\n".write(to: file, atomically: true, encoding: .utf8)
        git(["add", "."], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "base"], in: repoDir)
        let baseSHA = gitOutput(["rev-parse", "HEAD"], in: repoDir)

        // Branch off, advance both branches.
        git(["checkout", "-b", "feature"], in: repoDir)
        try "feature\n".write(to: file, atomically: true, encoding: .utf8)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-am", "feature work"], in: repoDir)

        // mergeBase(main, HEAD=feature) must be the base commit.
        let mb = Git.Operations.mergeBase(worktreePath: repoDir.path, projectPath: repoDir.path)
        XCTAssertEqual(mb, baseSHA)
    }

    /// The last `defaultBranch` comparison site to be guarded: `worktreeDetail` and
    /// `hasBranchCommits` got the same fix first. (`worktreeDetail` has since stopped
    /// being one — its unmerged-commit log was deleted — leaving this and
    /// `hasBranchCommits`.)
    ///
    /// `defaultBranch` returns the literal "HEAD" when it resolves nothing, and
    /// `git merge-base HEAD HEAD` answers with HEAD's own SHA — exit 0, non-empty,
    /// so the `guard let` passes and hands back a base that means "compare this
    /// branch against itself". The Changes tab's Branch mode then shows only
    /// uncommitted work: every commit on the branch silently disappears from it.
    ///
    /// `develop` is one of `BaseBranchSetting`'s own options and is not a name
    /// `defaultBranch` probes, so this repository is ordinary, not contrived.
    func testMergeBaseReturnsNilWhenTheBaseBranchDoesNotResolve() throws {
        let repoDir = tempDir.appendingPathComponent("mb-unresolvable-base")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        XCTAssertTrue(git(["init", "-b", "develop"], in: repoDir))
        XCTAssertTrue(git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
                           "commit", "--allow-empty", "-m", "init"], in: repoDir))
        XCTAssertEqual(Git.Operations.defaultBranch(at: repoDir.path), "HEAD", "precondition")

        XCTAssertNil(
            Git.Operations.mergeBase(worktreePath: repoDir.path, projectPath: repoDir.path),
            "an unresolvable base is not a base; returning HEAD's own SHA compares the branch to itself"
        )
    }

    func testMergeBaseReturnsNilForNonGitDirectory() throws {
        let plainDir = tempDir.appendingPathComponent("mb-not-a-repo")
        try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)
        XCTAssertNil(Git.Operations.mergeBase(worktreePath: plainDir.path, projectPath: plainDir.path))
    }

    // MARK: - branchDiffFiles (Branch mode + untracked union — Hardening 1)

    func testBranchDiffFilesIncludesCommittedUncommittedAndUntracked() throws {
        // Set up: project repo with a base commit on main, then a worktree
        // branch that has (a) a committed-but-unmerged file, (b) an uncommitted
        // edit to a tracked file, and (c) an untracked new file.
        let projectDir = tempDir.appendingPathComponent("proj")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: projectDir)
        let tracked = projectDir.appendingPathComponent("b.swift")
        try "let b = 0\n".write(to: tracked, atomically: true, encoding: .utf8)
        git(["add", "."], in: projectDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "base"], in: projectDir)

        let wt = tempDir.appendingPathComponent("wt")
        git(["worktree", "add", "-b", "feature", wt.path], in: projectDir)

        // (a) committed-but-unmerged file on the branch
        let committedFile = wt.appendingPathComponent("a.swift")
        try "let a = 1\n".write(to: committedFile, atomically: true, encoding: .utf8)
        git(["add", "a.swift"], in: wt)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "add a"], in: wt)

        // (b) uncommitted edit to tracked b.swift
        try "let b = 99\n".write(to: wt.appendingPathComponent("b.swift"), atomically: true, encoding: .utf8)

        // (c) untracked new file
        try "let c = 3\n".write(to: wt.appendingPathComponent("c.swift"), atomically: true, encoding: .utf8)

        let files = Git.Operations.branchDiffFiles(worktreePath: wt.path, projectPath: projectDir.path)
        let paths = Set(files.map(\.relativePath))
        XCTAssertTrue(paths.contains("a.swift"), "committed file missing")
        XCTAssertTrue(paths.contains("b.swift"), "uncommitted edit missing")
        XCTAssertTrue(paths.contains("c.swift"), "untracked file missing (Hardening 1)")
        XCTAssertTrue(
            files.contains { $0.relativePath == "c.swift" && $0.status == .added },
            "untracked file must be status .added"
        )
    }

    func testBranchDiffFilesIncludesOnlyUntrackedFile() throws {
        // Branch whose only change is a never-committed new file.
        let projectDir = tempDir.appendingPathComponent("proj2")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: projectDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "base"], in: projectDir)

        let wt = tempDir.appendingPathComponent("wt2")
        git(["worktree", "add", "-b", "feature2", wt.path], in: projectDir)
        try "hello\n".write(to: wt.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)

        let files = Git.Operations.branchDiffFiles(worktreePath: wt.path, projectPath: projectDir.path)
        XCTAssertTrue(
            files.contains { $0.relativePath == "new.txt" && $0.status == .added },
            "untracked-only branch change must be listed (PR #440 gap)"
        )
    }

    func testBranchDiffFilesMarksDeletedFile() throws {
        let projectDir = tempDir.appendingPathComponent("proj-del")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: projectDir)
        try "gone\n".write(to: projectDir.appendingPathComponent("gone.txt"), atomically: true, encoding: .utf8)
        git(["add", "."], in: projectDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "base"], in: projectDir)

        let wt = tempDir.appendingPathComponent("wt-del")
        git(["worktree", "add", "-b", "feature-del", wt.path], in: projectDir)
        try FileManager.default.removeItem(at: wt.appendingPathComponent("gone.txt"))

        let files = Git.Operations.branchDiffFiles(worktreePath: wt.path, projectPath: projectDir.path)
        XCTAssertTrue(files.contains { $0.relativePath == "gone.txt" && $0.status == .deleted })
    }

    func testBranchDiffFilesUsesNewPathForRename() throws {
        let projectDir = tempDir.appendingPathComponent("proj-ren")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: projectDir)
        try "some longer content that survives rename detection\n"
            .write(to: projectDir.appendingPathComponent("old.swift"), atomically: true, encoding: .utf8)
        git(["add", "."], in: projectDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "base"], in: projectDir)

        let wt = tempDir.appendingPathComponent("wt-ren")
        git(["worktree", "add", "-b", "feature-ren", wt.path], in: projectDir)
        git(["mv", "old.swift", "new.swift"], in: wt)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "rename"], in: wt)

        let files = Git.Operations.branchDiffFiles(worktreePath: wt.path, projectPath: projectDir.path)
        XCTAssertTrue(
            files.contains { $0.relativePath == "new.swift" },
            "renamed file should be listed under its new path"
        )
        XCTAssertFalse(files.contains { $0.relativePath == "old.swift" })

        // A pure rename changes no content, so both counts are zero. Keyed off the
        // combined `old => new` numstat field this file missed the map entirely and
        // fell through to the untracked fallback, which reported the whole file as
        // added.
        let renamed = try XCTUnwrap(files.first { $0.relativePath == "new.swift" })
        XCTAssertEqual(renamed.status, .renamed)
        XCTAssertEqual(renamed.added, 0, "a pure rename adds no lines")
        XCTAssertEqual(renamed.deleted, 0, "a pure rename deletes no lines")
        XCTAssertEqual(renamed.changedLines, 0)
    }

    func testBranchDiffFilesCountsOnlyTheEditOnARenamedFile() throws {
        // The failure this guards: a large renamed file with a one-line edit reported
        // `added` = its entire line count, which feeds the Changes tab's large-file
        // guard and could refuse to render a file that barely changed.
        let projectDir = tempDir.appendingPathComponent("proj-ren-edit")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: projectDir)
        // Long enough that a single changed line still scores as a rename rather
        // than as a delete plus an add.
        let body = (1 ... 50).map { "let line\($0) = \($0)\n" }.joined()
        try body.write(to: projectDir.appendingPathComponent("old.swift"), atomically: true, encoding: .utf8)
        git(["add", "."], in: projectDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "base"], in: projectDir)

        let wt = tempDir.appendingPathComponent("wt-ren-edit")
        git(["worktree", "add", "-b", "feature-ren-edit", wt.path], in: projectDir)
        git(["mv", "old.swift", "new.swift"], in: wt)
        let edited = body.replacingOccurrences(of: "let line1 = 1\n", with: "let line1 = 99\n")
        try edited.write(to: wt.appendingPathComponent("new.swift"), atomically: true, encoding: .utf8)

        let files = Git.Operations.branchDiffFiles(worktreePath: wt.path, projectPath: projectDir.path)
        let renamed = try XCTUnwrap(files.first { $0.relativePath == "new.swift" })
        XCTAssertEqual(renamed.status, .renamed, "git must still see this as a rename, not a delete + add")
        XCTAssertEqual(renamed.added, 1, "only the edited line is added")
        XCTAssertEqual(renamed.deleted, 1, "only the edited line is deleted")
        XCTAssertEqual(renamed.changedLines, 2)
    }

    func testBranchDiffFilesCountsARenameIntoAnotherDirectory() throws {
        // A rename that only moves a file between directories: `git diff --numstat`
        // without `-z` compacts this to `src/{old => new}/file.swift`, a third
        // spelling of the same field.
        let projectDir = tempDir.appendingPathComponent("proj-ren-dir")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: projectDir)
        let oldDir = projectDir.appendingPathComponent("src/old")
        try FileManager.default.createDirectory(at: oldDir, withIntermediateDirectories: true)
        let body = (1 ... 50).map { "let line\($0) = \($0)\n" }.joined()
        try body.write(to: oldDir.appendingPathComponent("file.swift"), atomically: true, encoding: .utf8)
        git(["add", "."], in: projectDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "base"], in: projectDir)

        let wt = tempDir.appendingPathComponent("wt-ren-dir")
        git(["worktree", "add", "-b", "feature-ren-dir", wt.path], in: projectDir)
        git(["mv", "src/old", "src/new"], in: wt)
        let edited = body + "let extra = 0\n"
        try edited.write(to: wt.appendingPathComponent("src/new/file.swift"), atomically: true, encoding: .utf8)

        let files = Git.Operations.branchDiffFiles(worktreePath: wt.path, projectPath: projectDir.path)
        let renamed = try XCTUnwrap(files.first { $0.relativePath == "src/new/file.swift" })
        XCTAssertEqual(renamed.status, .renamed)
        XCTAssertEqual(renamed.added, 1)
        XCTAssertEqual(renamed.deleted, 0)
        XCTAssertEqual(renamed.changedLines, 1)
    }

    func testBranchDiffFilesMarksARenamedBinaryFileBinary() throws {
        // Binary renames print `-\t-\t` ahead of the paths, so the rename parse and
        // the binary sentinel have to survive together.
        let projectDir = tempDir.appendingPathComponent("proj-ren-bin")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: projectDir)
        var bytes = Data([0x00, 0x01, 0x02, 0x03])
        bytes.append(Data(repeating: 0x42, count: 512))
        try bytes.write(to: projectDir.appendingPathComponent("old.bin"))
        git(["add", "."], in: projectDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "base"], in: projectDir)

        let wt = tempDir.appendingPathComponent("wt-ren-bin")
        git(["worktree", "add", "-b", "feature-ren-bin", wt.path], in: projectDir)
        git(["mv", "old.bin", "new.bin"], in: wt)

        let files = Git.Operations.branchDiffFiles(worktreePath: wt.path, projectPath: projectDir.path)
        let renamed = try XCTUnwrap(files.first { $0.relativePath == "new.bin" })
        XCTAssertTrue(renamed.isBinary, "a renamed binary file is still binary")
        XCTAssertEqual(renamed.changedLines, 0)
    }

    func testUncommittedDiffFilesReportsNonASCIIPathsUnquoted() throws {
        // `core.quotePath` defaults on, so git's text output C-quotes a non-ASCII
        // name (`"caf\303\251.txt"`). A quoted path is not a path: it cannot be
        // opened, handed to `git show <ref>:<path>`, or matched against anything
        // that holds the real name.
        let repoDir = tempDir.appendingPathComponent("uncommitted-unicode")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        let unicodePath = repoDir.appendingPathComponent("café.txt")
        try "one\n".write(to: unicodePath, atomically: true, encoding: .utf8)
        git(["add", "."], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "base"], in: repoDir)
        try "one\ntwo\n".write(to: unicodePath, atomically: true, encoding: .utf8)

        let files = Git.Operations.uncommittedDiffFiles(at: repoDir.path)
        let file = try XCTUnwrap(files.first { $0.relativePath.hasSuffix(".txt") })
        XCTAssertEqual(file.relativePath, "café.txt")
        XCTAssertEqual(file.added, 1)
        XCTAssertEqual(file.deleted, 0)
    }

    func testBranchDiffFilesReturnsEmptyForNonGitDirectory() throws {
        let plainDir = tempDir.appendingPathComponent("branch-not-a-repo")
        try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)
        XCTAssertTrue(
            Git.Operations.branchDiffFiles(worktreePath: plainDir.path, projectPath: plainDir.path).isEmpty
        )
    }

    // MARK: - uncommittedDiffFiles (untracked union — Hardening 1)

    func testUncommittedDiffFilesIncludesUntrackedAsAdded() throws {
        let repoDir = tempDir.appendingPathComponent("uncommitted-untracked")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)
        try "let c = 3\n".write(to: repoDir.appendingPathComponent("c.swift"), atomically: true, encoding: .utf8)

        let files = Git.Operations.uncommittedDiffFiles(at: repoDir.path)
        XCTAssertTrue(files.contains { $0.relativePath == "c.swift" && $0.status == .added })
    }

    func testUncommittedDiffFilesExcludesUnchangedFiles() throws {
        let repoDir = tempDir.appendingPathComponent("uncommitted-clean")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        try "let a = 1\n".write(to: repoDir.appendingPathComponent("a.swift"), atomically: true, encoding: .utf8)
        try "let b = 0\n".write(to: repoDir.appendingPathComponent("b.swift"), atomically: true, encoding: .utf8)
        git(["add", "."], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "init"], in: repoDir)
        // Only modify b.swift.
        try "let b = 99\n".write(to: repoDir.appendingPathComponent("b.swift"), atomically: true, encoding: .utf8)

        let files = Git.Operations.uncommittedDiffFiles(at: repoDir.path)
        XCTAssertTrue(files.contains { $0.relativePath == "b.swift" })
        XCTAssertFalse(files.contains { $0.relativePath == "a.swift" }, "unchanged file must not appear")
    }

    // MARK: - Binary detection (Hardening 2)

    func testBranchDiffFilesDetectsBinaryTrackedFile() throws {
        let projectDir = tempDir.appendingPathComponent("proj-bin")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: projectDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "base"], in: projectDir)

        let wt = tempDir.appendingPathComponent("wt-bin")
        git(["worktree", "add", "-b", "feature-bin", wt.path], in: projectDir)

        // A committed binary file (contains NUL bytes) — numstat reports "-"/"-".
        var bytes = Data()
        for i in 0 ..< 2048 {
            bytes.append(UInt8(i % 256))
        }
        try bytes.write(to: wt.appendingPathComponent("image.png"))
        git(["add", "image.png"], in: wt)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "add binary"], in: wt)

        let files = Git.Operations.branchDiffFiles(worktreePath: wt.path, projectPath: projectDir.path)
        let entry = files.first { $0.relativePath == "image.png" }
        XCTAssertNotNil(entry)
        XCTAssertTrue(entry?.isBinary ?? false, "tracked binary must be flagged via numstat -/-")
    }

    func testUncommittedDiffFilesDetectsBinaryUntrackedViaNullByte() throws {
        let repoDir = tempDir.appendingPathComponent("uncommitted-bin")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)

        // Untracked binary file — numstat won't cover it; null-byte sniff must catch it.
        var bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01, 0x02, 0x00])
        for i in 0 ..< 512 {
            bytes.append(UInt8(i % 256))
        }
        try bytes.write(to: repoDir.appendingPathComponent("untracked.bin"))

        let files = Git.Operations.uncommittedDiffFiles(at: repoDir.path)
        let entry = files.first { $0.relativePath == "untracked.bin" }
        XCTAssertNotNil(entry)
        XCTAssertTrue(entry?.isBinary ?? false, "untracked binary must be detected by null-byte sniff")
    }

    func testTextFileIsNotMarkedBinary() throws {
        let repoDir = tempDir.appendingPathComponent("uncommitted-text")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        try "let a = 1\n".write(to: repoDir.appendingPathComponent("a.swift"), atomically: true, encoding: .utf8)
        git(["add", "."], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "init"], in: repoDir)
        try "let a = 2\nlet b = 3\n".write(to: repoDir.appendingPathComponent("a.swift"), atomically: true, encoding: .utf8)

        let files = Git.Operations.uncommittedDiffFiles(at: repoDir.path)
        let entry = files.first { $0.relativePath == "a.swift" }
        XCTAssertNotNil(entry)
        XCTAssertFalse(entry?.isBinary ?? true, "text file must not be flagged binary")
    }

    // MARK: - changedLines from numstat (Hardening 3)

    func testChangedLinesReflectNumstatCounts() throws {
        let repoDir = tempDir.appendingPathComponent("changed-lines")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        try "line1\nline2\nline3\n".write(to: repoDir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        git(["add", "."], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "init"], in: repoDir)
        // Add 2 lines, remove 0 (append).
        try "line1\nline2\nline3\nline4\nline5\n".write(to: repoDir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)

        let files = Git.Operations.uncommittedDiffFiles(at: repoDir.path)
        let entry = files.first { $0.relativePath == "a.txt" }
        XCTAssertNotNil(entry)
        XCTAssertEqual(entry?.changedLines, 2, "added=2, deleted=0 → changedLines=2")
    }

    func testUntrackedChangedLinesCountFileLines() throws {
        let repoDir = tempDir.appendingPathComponent("untracked-lines")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)
        try "a\nb\nc\nd\n".write(to: repoDir.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)

        let files = Git.Operations.uncommittedDiffFiles(at: repoDir.path)
        let entry = files.first { $0.relativePath == "new.txt" }
        XCTAssertNotNil(entry)
        XCTAssertEqual(entry?.changedLines, 4, "untracked changedLines = line count of file")
        XCTAssertGreaterThan(entry?.sizeHint ?? 0, 0, "sizeHint should reflect on-disk byte size")
    }

    // MARK: - separate added/deleted counts from numstat

    func testAddedAndDeletedCountsReflectNumstat() throws {
        let repoDir = tempDir.appendingPathComponent("add-del")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        try "line1\nline2\nline3\nline4\n".write(to: repoDir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        git(["add", "."], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "init"], in: repoDir)
        // Replace line2/line3 (2 deletions) and append two new lines (2 additions).
        try "line1\nchanged2\nchanged3\nline4\nline5\nline6\n".write(
            to: repoDir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8
        )

        let files = Git.Operations.uncommittedDiffFiles(at: repoDir.path)
        let entry = files.first { $0.relativePath == "a.txt" }
        XCTAssertNotNil(entry)
        // git numstat: replacing 2 lines = 2 add + 2 del; appending 2 lines = 2 add.
        XCTAssertEqual(entry?.added, 4, "added lines from numstat")
        XCTAssertEqual(entry?.deleted, 2, "deleted lines from numstat")
        XCTAssertEqual(entry?.changedLines, 6, "changedLines = added + deleted")
    }

    func testUntrackedFileAddedEqualsLineCountDeletedZero() throws {
        let repoDir = tempDir.appendingPathComponent("untracked-add-del")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "--allow-empty", "-m", "init"], in: repoDir)
        try "a\nb\nc\n".write(to: repoDir.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)

        let files = Git.Operations.uncommittedDiffFiles(at: repoDir.path)
        let entry = files.first { $0.relativePath == "new.txt" }
        XCTAssertNotNil(entry)
        XCTAssertEqual(entry?.added, 3, "untracked added = file line count")
        XCTAssertEqual(entry?.deleted, 0, "untracked deleted = 0")
    }

    func testDeletedFileHasDeletionsNoAdditions() throws {
        let repoDir = tempDir.appendingPathComponent("deleted-counts")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        try "x\ny\n".write(to: repoDir.appendingPathComponent("gone.txt"), atomically: true, encoding: .utf8)
        git(["add", "."], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "init"], in: repoDir)
        try FileManager.default.removeItem(at: repoDir.appendingPathComponent("gone.txt"))

        let files = Git.Operations.uncommittedDiffFiles(at: repoDir.path)
        let entry = files.first { $0.relativePath == "gone.txt" }
        XCTAssertNotNil(entry)
        XCTAssertEqual(entry?.added, 0, "deleted file has no additions")
        XCTAssertEqual(entry?.deleted, 2, "deleted file deletions = original line count")
    }

    // MARK: - diffFingerprint

    func testDiffFingerprintStableWhenNothingChanges() throws {
        let repoDir = tempDir.appendingPathComponent("fp-stable")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        try "let a = 1\n".write(to: repoDir.appendingPathComponent("a.swift"), atomically: true, encoding: .utf8)
        git(["add", "."], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "init"], in: repoDir)
        try "let a = 2\n".write(to: repoDir.appendingPathComponent("a.swift"), atomically: true, encoding: .utf8)

        let fp1 = Git.Operations.diffFingerprint(worktreePath: repoDir.path, projectPath: repoDir.path, mode: "uncommitted")
        let fp2 = Git.Operations.diffFingerprint(worktreePath: repoDir.path, projectPath: repoDir.path, mode: "uncommitted")
        XCTAssertEqual(fp1, fp2, "fingerprint must be stable when nothing changes")
    }

    func testDiffFingerprintChangesWhenContentChanges() throws {
        let repoDir = tempDir.appendingPathComponent("fp-change")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        try "let a = 1\n".write(to: repoDir.appendingPathComponent("a.swift"), atomically: true, encoding: .utf8)
        git(["add", "."], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "init"], in: repoDir)

        let fpClean = Git.Operations.diffFingerprint(worktreePath: repoDir.path, projectPath: repoDir.path, mode: "uncommitted")

        // Edit the file.
        try "let a = 2\nlet b = 3\n".write(to: repoDir.appendingPathComponent("a.swift"), atomically: true, encoding: .utf8)
        let fpEdited = Git.Operations.diffFingerprint(worktreePath: repoDir.path, projectPath: repoDir.path, mode: "uncommitted")
        XCTAssertNotEqual(fpClean, fpEdited, "fingerprint must change after an edit")

        // Add an untracked file (uncommitted mode includes ls-files --others).
        try "new\n".write(to: repoDir.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        let fpUntracked = Git.Operations.diffFingerprint(worktreePath: repoDir.path, projectPath: repoDir.path, mode: "uncommitted")
        XCTAssertNotEqual(fpEdited, fpUntracked, "fingerprint must change when an untracked file appears")
    }

    func testDiffFingerprintDoesNotCrashForNonGitDirectory() throws {
        let plainDir = tempDir.appendingPathComponent("fp-not-a-repo")
        try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)
        // Must not crash; returns some stable string.
        let fp = Git.Operations.diffFingerprint(worktreePath: plainDir.path, projectPath: plainDir.path, mode: "branch")
        XCTAssertFalse(fp.isEmpty)
    }

    func testDiffFingerprintBranchModeStableThenChangesOnTrackedEditAndUntracked() throws {
        // Branch mode: fingerprint is computed from `git diff --stat <merge-base>`
        // PLUS the untracked-file list (HEAD SHA + a hash of both). It must be
        // stable across calls when nothing changes, and shift when a tracked
        // file is edited OR an untracked file is added.
        //
        // Branch mode folds in `ls-files --others --exclude-standard` exactly
        // like uncommitted mode, so a newly-added untracked file moves the
        // fingerprint — keeping the refresh-on-tab-appear short-circuit in sync
        // with the diff listing, which unions untracked files in (Hardening 1).
        let projectDir = tempDir.appendingPathComponent("fp-branch-proj")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: projectDir)
        try "let b = 0\n".write(to: projectDir.appendingPathComponent("b.swift"), atomically: true, encoding: .utf8)
        git(["add", "."], in: projectDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "base"], in: projectDir)

        let wt = tempDir.appendingPathComponent("fp-branch-wt")
        git(["worktree", "add", "-b", "feature-fp", wt.path], in: projectDir)

        let fp1 = Git.Operations.diffFingerprint(worktreePath: wt.path, projectPath: projectDir.path, mode: "branch")
        let fp2 = Git.Operations.diffFingerprint(worktreePath: wt.path, projectPath: projectDir.path, mode: "branch")
        XCTAssertEqual(fp1, fp2, "branch-mode fingerprint must be stable when nothing changes")

        // Edit a tracked file — this moves `git diff --stat`, so the fingerprint changes.
        try "let b = 99\n".write(to: wt.appendingPathComponent("b.swift"), atomically: true, encoding: .utf8)
        let fpEdited = Git.Operations.diffFingerprint(worktreePath: wt.path, projectPath: projectDir.path, mode: "branch")
        XCTAssertNotEqual(fp1, fpEdited, "branch-mode fingerprint must change after a tracked-file edit")

        // Add an untracked file — branch mode folds in `ls-files --others`, so
        // the fingerprint must move even though `git diff --stat` is unchanged.
        try "let c = 3\n".write(to: wt.appendingPathComponent("c.swift"), atomically: true, encoding: .utf8)
        let fpUntracked = Git.Operations.diffFingerprint(worktreePath: wt.path, projectPath: projectDir.path, mode: "branch")
        XCTAssertNotEqual(fpEdited, fpUntracked, "branch-mode fingerprint must change when an untracked file is added")
    }

    // The defect the tests below pin: `git diff --stat` reports insertion and deletion
    // counts, so an edit that leaves the counts alone leaves the whole stat text alone.
    // Rewriting a line, renaming an identifier, swapping two lines — the Changes tab
    // kept rendering the pre-edit diff until the user pressed Refresh. Both modes, and
    // untracked files too, because the diff listing unions those in.

    func testDiffFingerprintChangesOnASameLineCountEdit() throws {
        let repoDir = tempDir.appendingPathComponent("fp-same-line-count")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        try "let name = 1\n".write(to: repoDir.appendingPathComponent("a.swift"), atomically: true, encoding: .utf8)
        git(["add", "."], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "init"], in: repoDir)

        try "let alpha = 1\n".write(to: repoDir.appendingPathComponent("a.swift"), atomically: true, encoding: .utf8)
        let fpRenamed = Git.Operations.diffFingerprint(worktreePath: repoDir.path, projectPath: repoDir.path, mode: "uncommitted")

        // Same one line changed, same 1 insertion / 1 deletion — identical `--stat` text.
        try "let bravo = 1\n".write(to: repoDir.appendingPathComponent("a.swift"), atomically: true, encoding: .utf8)
        let fpRenamedAgain = Git.Operations.diffFingerprint(worktreePath: repoDir.path, projectPath: repoDir.path, mode: "uncommitted")

        XCTAssertNotEqual(
            fpRenamed,
            fpRenamedAgain,
            "fingerprint must move for an edit that leaves the line counts unchanged"
        )
    }

    func testDiffFingerprintChangesOnASameLineCountEditToAnUntrackedFile() throws {
        let repoDir = tempDir.appendingPathComponent("fp-untracked-rewrite")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "init", "--allow-empty"], in: repoDir)

        // Untracked files reach the fingerprint through `ls-files --others`, which reports
        // names and not contents — so an untracked file rewritten in place moved nothing.
        try "one\n".write(to: repoDir.appendingPathComponent("scratch.txt"), atomically: true, encoding: .utf8)
        let fpOne = Git.Operations.diffFingerprint(worktreePath: repoDir.path, projectPath: repoDir.path, mode: "uncommitted")

        try "two\n".write(to: repoDir.appendingPathComponent("scratch.txt"), atomically: true, encoding: .utf8)
        let fpTwo = Git.Operations.diffFingerprint(worktreePath: repoDir.path, projectPath: repoDir.path, mode: "uncommitted")

        XCTAssertNotEqual(fpOne, fpTwo, "fingerprint must move when an untracked file's contents are rewritten")
    }

    func testDiffFingerprintBranchModeChangesOnASameLineCountEdit() throws {
        let projectDir = tempDir.appendingPathComponent("fp-branch-rewrite-proj")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: projectDir)
        try "let name = 0\n".write(to: projectDir.appendingPathComponent("b.swift"), atomically: true, encoding: .utf8)
        git(["add", "."], in: projectDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "base"], in: projectDir)

        let wt = tempDir.appendingPathComponent("fp-branch-rewrite-wt")
        git(["worktree", "add", "-b", "feature-fp-rewrite", wt.path], in: projectDir)

        try "let alpha = 0\n".write(to: wt.appendingPathComponent("b.swift"), atomically: true, encoding: .utf8)
        let fpRenamed = Git.Operations.diffFingerprint(worktreePath: wt.path, projectPath: projectDir.path, mode: "branch")

        try "let bravo = 0\n".write(to: wt.appendingPathComponent("b.swift"), atomically: true, encoding: .utf8)
        let fpRenamedAgain = Git.Operations.diffFingerprint(worktreePath: wt.path, projectPath: projectDir.path, mode: "branch")

        XCTAssertNotEqual(
            fpRenamed,
            fpRenamedAgain,
            "branch-mode fingerprint must move for an edit that leaves the line counts unchanged"
        )
    }

    func testDiffFingerprintToleratesADeletedFileAndStillMoves() throws {
        // `diff --name-only` lists a deleted path, and `hash-object` cannot open one. If a
        // deletion took the whole batch down with it, every *other* dirty file in the
        // worktree would stop being hashed — so the same-line-count blindness would come
        // back the moment a user deleted a file.
        let repoDir = tempDir.appendingPathComponent("fp-deleted")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        try "gone\n".write(to: repoDir.appendingPathComponent("gone.txt"), atomically: true, encoding: .utf8)
        try "let name = 1\n".write(to: repoDir.appendingPathComponent("kept.swift"), atomically: true, encoding: .utf8)
        git(["add", "."], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "init"], in: repoDir)

        try FileManager.default.removeItem(at: repoDir.appendingPathComponent("gone.txt"))
        try "let alpha = 1\n".write(to: repoDir.appendingPathComponent("kept.swift"), atomically: true, encoding: .utf8)
        let fpFirst = Git.Operations.diffFingerprint(worktreePath: repoDir.path, projectPath: repoDir.path, mode: "uncommitted")

        try "let bravo = 1\n".write(to: repoDir.appendingPathComponent("kept.swift"), atomically: true, encoding: .utf8)
        let fpSecond = Git.Operations.diffFingerprint(worktreePath: repoDir.path, projectPath: repoDir.path, mode: "uncommitted")

        XCTAssertNotEqual(
            fpFirst,
            fpSecond,
            "a deleted path must not stop the surviving dirty files from being hashed"
        )
    }

    func testDiffFingerprintHandlesAPathWithASpaceInIt() throws {
        // Without `-z` on the listings git quotes such a path, and a quoted path handed to
        // `hash-object` names a file that does not exist — failing the batch and silently
        // returning the fingerprint to being blind.
        let repoDir = tempDir.appendingPathComponent("fp-odd-names")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        try "let name = 1\n".write(to: repoDir.appendingPathComponent("a file.swift"), atomically: true, encoding: .utf8)
        git(["add", "."], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "init"], in: repoDir)

        try "let alpha = 1\n".write(to: repoDir.appendingPathComponent("a file.swift"), atomically: true, encoding: .utf8)
        let fpFirst = Git.Operations.diffFingerprint(worktreePath: repoDir.path, projectPath: repoDir.path, mode: "uncommitted")

        try "let bravo = 1\n".write(to: repoDir.appendingPathComponent("a file.swift"), atomically: true, encoding: .utf8)
        let fpSecond = Git.Operations.diffFingerprint(worktreePath: repoDir.path, projectPath: repoDir.path, mode: "uncommitted")

        XCTAssertNotEqual(fpFirst, fpSecond, "a path with a space in it must still be hashed")
    }

    func test_diffFingerprint_digestIsAStableHexHash() throws {
        let repoDir = tempDir.appendingPathComponent("fp-digest")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-b", "main"], in: repoDir)
        try "let a = 1\n".write(to: repoDir.appendingPathComponent("a.swift"), atomically: true, encoding: .utf8)
        git(["add", "."], in: repoDir)
        git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
             "commit", "-m", "init"], in: repoDir)

        let fp = Git.Operations.diffFingerprint(
            worktreePath: repoDir.path, projectPath: repoDir.path, mode: "uncommitted"
        )
        let digest = fp.split(separator: "|").last.map(String.init) ?? ""
        // Swift's String.hashValue is seeded per process, so a hashValue-derived
        // fingerprint compares unequal after every relaunch. The Verification tab
        // persists a run's stamp and compares it across launches, so the digest has
        // to be content-derived: 64 lowercase hex characters of SHA-256.
        XCTAssertEqual(digest.count, 64, digest)
        XCTAssertTrue(digest.allSatisfy { $0.isHexDigit && !$0.isUppercase }, digest)
    }

    // MARK: - projectLocation

    func testProjectLocationOfAPlainRepoIsTheRepoItself() throws {
        let repoDir = tempDir.appendingPathComponent("plain-repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-q", "-b", "main"], in: repoDir)
        git(["-c", "user.email=t@t", "-c", "user.name=T", "commit", "-q", "--allow-empty", "-m", "init"], in: repoDir)

        let location = Git.Operations.projectLocation(for: repoDir.path)
        XCTAssertEqual(standardized(location.directory), repoDir.standardizedFileURL.path)
        XCTAssertEqual(location.name, "plain-repo")
    }

    func testProjectLocationOfANonRepoDirectoryIsTheDirectoryItself() throws {
        let plainDir = tempDir.appendingPathComponent("just-files")
        try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)

        let location = Git.Operations.projectLocation(for: plainDir.path)
        XCTAssertEqual(standardized(location.directory), plainDir.standardizedFileURL.path)
        XCTAssertEqual(location.name, "just-files")
    }

    func testProjectLocationOfAWorktreeResolvesToTheMainRepo() throws {
        let repoDir = tempDir.appendingPathComponent("main-repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-q", "-b", "main"], in: repoDir)
        git(["-c", "user.email=t@t", "-c", "user.name=T", "commit", "-q", "--allow-empty", "-m", "init"], in: repoDir)
        let worktreeDir = tempDir.appendingPathComponent("wt")
        git(["worktree", "add", "-q", "-b", "feature", worktreeDir.path], in: repoDir)

        let location = Git.Operations.projectLocation(for: worktreeDir.path)
        XCTAssertEqual(standardized(location.directory), repoDir.standardizedFileURL.path)
        XCTAssertEqual(location.name, "main-repo")
    }

    func testProjectLocationOfABareContainerIsTheContainerItself() throws {
        let container = try makeBareContainer(named: "bare-project")

        let location = Git.Operations.projectLocation(for: container.path)
        XCTAssertEqual(
            standardized(location.directory),
            container.standardizedFileURL.path,
            "the container is the repository's home — where the configs sit beside .bare"
        )
        XCTAssertEqual(
            standardized(location.checkoutDirectory ?? ""),
            container.appendingPathComponent("main").standardizedFileURL.path,
            "and the default checkout stands in for it wherever a work tree is needed"
        )
        XCTAssertEqual(location.name, "bare-project", "the project keeps the container's name, not the branch's")
    }

    func testProjectLocationOfACheckoutInsideABareContainerResolvesToTheContainer() throws {
        let container = try makeBareContainer(named: "bare-project")
        let checkout = container.appendingPathComponent("main")

        let location = Git.Operations.projectLocation(for: checkout.path)
        XCTAssertEqual(standardized(location.directory), container.standardizedFileURL.path)
        XCTAssertEqual(
            standardized(location.checkoutDirectory ?? ""),
            checkout.standardizedFileURL.path
        )
        XCTAssertEqual(location.name, "bare-project")
    }

    func testProjectLocationOfAnOutsideWorktreeOfABareContainerResolvesToTheContainer() throws {
        let container = try makeBareContainer(named: "bare-project")
        let stray = tempDir.appendingPathComponent("stray-worktree")
        git(["worktree", "add", "-q", "-b", "stray", stray.path, "main"], in: container)

        let location = Git.Operations.projectLocation(for: stray.path)
        XCTAssertEqual(standardized(location.directory), container.standardizedFileURL.path)
        XCTAssertEqual(
            standardized(location.checkoutDirectory ?? ""),
            container.appendingPathComponent("main").standardizedFileURL.path,
            "the stray worktree is not what represents the project; the default checkout is"
        )
        XCTAssertEqual(location.name, "bare-project")
    }

    func testProjectLocationFindsTheCheckoutWhenWtDefaultIsUnset() throws {
        // A container built by hand, without the wt.default marker.
        let container = try makeBareContainer(named: "bare-project")
        git(["config", "--unset", "wt.default"], in: container)

        let location = Git.Operations.projectLocation(for: container.path)
        XCTAssertEqual(standardized(location.directory), container.standardizedFileURL.path)
        XCTAssertEqual(
            standardized(location.checkoutDirectory ?? ""),
            container.appendingPathComponent("main").standardizedFileURL.path
        )
    }

    func testProjectLocationPrefersTheDefaultBranchCheckoutOverASiblingWorkstream() throws {
        // Workstream worktrees are created beside the repository, so a container
        // holds the default checkout *and* workstreams as peers. Picking the
        // first one would make a workstream stand in for the project.
        let container = try makeBareContainer(named: "bare-project")
        git(["config", "--unset", "wt.default"], in: container)
        // Sorts ahead of "main", so this is the entry a naive scan would take.
        git(["worktree", "add", "-q", "-b", "aaa-feature", container.appendingPathComponent("aaa-feature").path, "main"], in: container)

        let location = Git.Operations.projectLocation(for: container.path)
        XCTAssertEqual(
            standardized(location.checkoutDirectory ?? ""),
            container.appendingPathComponent("main").standardizedFileURL.path,
            "the checkout is the default branch's, not whichever worktree git lists first"
        )
    }

    func testProjectLocationReportsNoCheckoutForAPlainRepo() throws {
        // A plain repo *is* a work tree, so there is nothing to stand in for it.
        let repoDir = tempDir.appendingPathComponent("plain-repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-q", "-b", "main"], in: repoDir)
        XCTAssertNil(Git.Operations.projectLocation(for: repoDir.path).checkoutDirectory)
    }

    /// The seam between the two creation paths in `ProjectSidebar` and the files
    /// the Verification and Execution tabs read. Those paths write both default
    /// templates to the path they created, while `addProject` re-resolves that path
    /// through `projectLocation` before it becomes `Project.directory` — which is
    /// what both lookups are handed. If the resolution moved either one, a template
    /// would land where nothing looks for it and the feature would be silently
    /// inert rather than visibly broken.
    func testAFreshlyInitializedRepoIsItsOwnProjectDirectory() throws {
        let repoDir = tempDir.appendingPathComponent("new-project")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        _ = Git.Operations.initRepo(at: repoDir.path)

        XCTAssertTrue(Verification.Config.writeDefault(projectDirectory: repoDir.path))
        XCTAssertTrue(ProcessCompose.Config.writeDefault(projectDirectory: repoDir.path))

        let resolved = Git.Operations.projectLocation(for: repoDir.path).directory
        XCTAssertEqual(standardized(resolved), repoDir.standardizedFileURL.path)
        XCTAssertNotNil(
            Verification.Config.load(projectDirectory: resolved).config,
            "the default template must be found at the path the project registers under"
        )
        XCTAssertNotNil(
            ProcessCompose.Config.locate(projectDirectory: resolved),
            "and so must the execution template"
        )
    }

    /// The same round trip for the clone layout, where the container and the
    /// checkout are different directories and only the container is right.
    func testABareContainerIsItsOwnProjectDirectory() throws {
        let container = try makeBareContainer(named: "cloned-project")

        XCTAssertTrue(Verification.Config.writeDefault(projectDirectory: container.path))
        XCTAssertTrue(ProcessCompose.Config.writeDefault(projectDirectory: container.path))

        let location = Git.Operations.projectLocation(for: container.path)
        XCTAssertEqual(standardized(location.directory), container.standardizedFileURL.path)
        XCTAssertNotNil(Verification.Config.load(projectDirectory: location.directory).config)
        XCTAssertNotNil(ProcessCompose.Config.locate(projectDirectory: location.directory))
        XCTAssertEqual(
            Verification.Config.load(projectDirectory: location.checkoutDirectory ?? ""),
            .missing,
            "the template belongs outside every work tree"
        )
        XCTAssertNil(
            ProcessCompose.Config.locate(projectDirectory: location.checkoutDirectory ?? ""),
            "and so does the execution one"
        )
    }

    func testProjectLocationPrefersTheCheckedOutDefaultOverADevelopmentBranch() throws {
        // Which branch to branch new work from is a different question from which
        // checkout represents the project. A repo that has a development branch but
        // is checked out on main must still resolve to main rather than falling
        // through to an arbitrary worktree — whatever `defaultBranch` would answer.
        let container = try makeBareContainer(named: "bare-project")
        git(["config", "--unset", "wt.default"], in: container)
        git(["branch", "development", "main"], in: container)
        git(["worktree", "add", "-q", "-b", "aaa-feature", container.appendingPathComponent("aaa-feature").path, "main"], in: container)

        let location = Git.Operations.projectLocation(for: container.path)
        XCTAssertEqual(
            standardized(location.checkoutDirectory ?? ""),
            container.appendingPathComponent("main").standardizedFileURL.path
        )
    }

    func testProjectLocationIgnoresWorktreesOutsideTheContainer() throws {
        // Atelier's own workstream worktrees live under ~/.atelier/worktrees and
        // must never be mistaken for the project's checkout.
        let container = try makeBareContainer(named: "bare-project")
        git(["config", "--unset", "wt.default"], in: container)
        let outside = tempDir.appendingPathComponent("elsewhere")
        git(["worktree", "add", "-q", "-b", "feature", outside.path, "main"], in: container)

        let location = Git.Operations.projectLocation(for: container.path)
        XCTAssertEqual(
            standardized(location.checkoutDirectory ?? ""),
            container.appendingPathComponent("main").standardizedFileURL.path
        )
    }

    func testProjectLocationReportsNoCheckoutWhenTheContainerHasNone() throws {
        // A bare container whose default checkout was deleted has nothing to
        // stand in for it. `Project.checkout` then falls back to the container,
        // which is wrong for a work tree and is still the only answer there is.
        let container = try makeBareContainer(named: "bare-project")
        git(["worktree", "remove", "--force", "main"], in: container)

        let location = Git.Operations.projectLocation(for: container.path)
        XCTAssertEqual(standardized(location.directory), container.standardizedFileURL.path)
        XCTAssertNil(location.checkoutDirectory)
        XCTAssertEqual(location.name, "bare-project")
    }

    // MARK: - addExcludeEntry

    func testAddExcludeEntryWritesToAPlainRepo() throws {
        let repoDir = tempDir.appendingPathComponent("exclude-plain")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-q", "-b", "main"], in: repoDir)

        Git.Operations.addExcludeEntry(at: repoDir.path, pattern: ".atelier-state/")

        XCTAssertTrue(excludeLines(of: repoDir).contains(".atelier-state/"))
    }

    func testAddExcludeEntryReachesTheRealFileFromACheckoutInABareContainer() throws {
        // `.git` is a file here, so the old hardcoded .git/info/exclude path
        // pointed at nothing and the write was silently dropped.
        let container = try makeBareContainer(named: "bare-project")
        let checkout = container.appendingPathComponent("main")

        Git.Operations.addExcludeEntry(at: checkout.path, pattern: ".atelier-state/")

        XCTAssertTrue(
            excludeLines(of: checkout).contains(".atelier-state/"),
            "the exclude entry must reach the file git actually reads"
        )
    }

    func testAddExcludeEntryDoesNotDuplicateAnExistingPattern() throws {
        let container = try makeBareContainer(named: "bare-project")
        let checkout = container.appendingPathComponent("main")

        Git.Operations.addExcludeEntry(at: checkout.path, pattern: ".atelier-state/")
        Git.Operations.addExcludeEntry(at: checkout.path, pattern: ".atelier-state/")

        XCTAssertEqual(excludeLines(of: checkout).count(where: { $0 == ".atelier-state/" }), 1)
    }

    /// The contents of whichever info/exclude git resolves for `dir`.
    private func excludeLines(of dir: URL) -> [String] {
        let path = gitOutput(["rev-parse", "--path-format=absolute", "--git-path", "info/exclude"], in: dir)
        let contents = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        return contents.components(separatedBy: .newlines)
    }

    // MARK: - listWorktreesWithInfo

    func testListWorktreesSkipsTheBareRepositoryEntry() throws {
        let container = try makeBareContainer(named: "bare-project")
        let checkout = container.appendingPathComponent("main")

        let worktrees = Git.Operations.listWorktreesWithInfo(at: checkout.path)

        XCTAssertFalse(
            worktrees.contains { $0.standardizedPath == container.appendingPathComponent(".bare").standardizedFileURL.path },
            "the bare repository is not a worktree and must not be listed as one"
        )
        XCTAssertEqual(worktrees.count, 1)
        XCTAssertEqual(worktrees.first?.branch, "main")
        XCTAssertEqual(worktrees.first?.isMain, true)
    }

    /// The regression this guard exists for. A project registered as its `.bare`
    /// *container* rather than as a checkout — which is what every project saved
    /// before `projectLocation` resolved forward still holds — matches no worktree
    /// path, so `isMain` is false for every row. That put a Purge button on the
    /// trunk and, worse, made the trunk eligible for the bulk "Prune clean
    /// worktrees" sweep, since it is clean by every measure that sweep looks at.
    func testTrunkIsProtectedEvenWhenTheProjectIsRegisteredAsTheBareContainer() throws {
        let container = try makeBareContainer(named: "bare-project")

        let worktrees = Git.Operations.listWorktreesWithInfo(at: container.path)

        let trunk = try XCTUnwrap(worktrees.first { $0.branch == "main" })
        XCTAssertFalse(trunk.isMain, "the container path matches no worktree — this is the failing-open case")
        XCTAssertTrue(trunk.isProtected, "the trunk must be protected by its branch, not only by its path")
    }

    func testOrdinaryWorktreeIsNotProtected() throws {
        let container = try makeBareContainer(named: "bare-project")
        git(["worktree", "add", "-q", "-b", "feature/x", "feature-x", "main"], in: container)

        let worktrees = Git.Operations.listWorktreesWithInfo(at: container.path)

        let feature = try XCTUnwrap(worktrees.first { $0.branch == "feature/x" })
        XCTAssertFalse(feature.isProtected)
    }

    /// `origin/HEAD` is the answer when it exists, so a repository whose trunk is
    /// called neither `main` nor `master` is protected too.
    func testTrunkIsProtectedUnderANonConventionalDefaultBranchName() throws {
        let repoDir = tempDir.appendingPathComponent("trunk-named-trunk")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-q", "-b", "trunk"], in: repoDir)
        git(["-c", "user.email=t@t", "-c", "user.name=T", "commit", "-q", "--allow-empty", "-m", "init"], in: repoDir)
        git(["remote", "add", "origin", repoDir.path], in: repoDir)
        git(["fetch", "-q", "origin"], in: repoDir)
        git(["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/trunk"], in: repoDir)

        XCTAssertTrue(Git.Operations.protectedBranchNames(at: repoDir.path).contains("trunk"))
    }

    /// The trunk is clean, has no branch commits, and is not a workstream — every
    /// property the bulk prune selects on. Only `isProtected` keeps it.
    func testPruneCleanWorktreesLeavesTheTrunkAloneInAContainerRegisteredProject() throws {
        let container = try makeBareContainer(named: "bare-project")
        let trunk = container.appendingPathComponent("main")
        git(["worktree", "add", "-q", "-b", "feature/y", "feature-y", "main"], in: container)

        let pruned = Git.Operations.pruneCleanWorktrees(at: container.path)

        XCTAssertTrue(FileManager.default.fileExists(atPath: trunk.path), "the trunk's checkout must survive a prune")
        XCTAssertFalse(
            pruned.contains(trunk.standardizedFileURL.path),
            "the trunk must not be reported as pruned"
        )
        XCTAssertTrue(
            pruned.contains(container.appendingPathComponent("feature-y").standardizedFileURL.path),
            "an ordinary clean worktree is still pruned"
        )
    }

    /// Below every caller: whatever decided this path was removable, the trunk's
    /// checkout is not something `removeWorktree` deletes.
    func testRemoveWorktreeRefusesTheCheckoutOfAProtectedBranch() throws {
        let container = try makeBareContainer(named: "bare-project")
        let trunk = container.appendingPathComponent("main")

        let outcome = Git.Operations.removeWorktree(projectPath: container.path, worktreePath: trunk.path)

        XCTAssertTrue(FileManager.default.fileExists(atPath: trunk.path))
        XCTAssertNotNil(outcome.gitFailure, "a refusal is a failure the caller can log, not a silent no-op")
    }

    func testRemoveWorktreeRefusesTheBareRepository() throws {
        let container = try makeBareContainer(named: "bare-project")
        let bare = container.appendingPathComponent(".bare")

        let outcome = Git.Operations.removeWorktree(projectPath: container.path, worktreePath: bare.path)

        XCTAssertTrue(FileManager.default.fileExists(atPath: bare.path))
        XCTAssertNotNil(outcome.gitFailure)
    }

    /// The guards above must not swallow the orphan cleanup they sit in front of.
    /// Every git probe answers for the repository that *encloses* the path, so an
    /// orphan inside a `.bare` container reads back as a bare repository, and one
    /// inside the trunk's checkout reads back as the trunk's branch.
    func testRemoveWorktreeStillDeletesAnOrphanInsideABareContainer() throws {
        let container = try makeBareContainer(named: "bare-project")
        let orphan = container.appendingPathComponent("orphan")
        try FileManager.default.createDirectory(at: orphan, withIntermediateDirectories: true)

        let outcome = Git.Operations.removeWorktree(projectPath: container.path, worktreePath: orphan.path)

        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertNil(
            outcome.gitFailure,
            "git fails on an orphan every time; the verdict is whether the directory is gone"
        )
    }

    // MARK: - removeWorktree

    /// `removeWorktree` deletes whatever path it is handed, whether or not git
    /// agreed to remove it. Handing it the project directory — which
    /// `Workstream.Archiver.purge` did for any workstream with no worktree path —
    /// therefore erased the user's checkout.
    func testRemoveWorktreeRefusesToDeleteTheMainRepository() throws {
        let repoDir = tempDir.appendingPathComponent("main-repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-q"], in: repoDir)
        let file = repoDir.appendingPathComponent("keep-me.txt")
        try "important".write(to: file, atomically: true, encoding: .utf8)

        let outcome = Git.Operations.removeWorktree(projectPath: repoDir.path, worktreePath: repoDir.path)

        XCTAssertTrue(FileManager.default.fileExists(atPath: repoDir.path), "the main checkout must survive")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "its contents must survive")
        XCTAssertNotNil(outcome.gitFailure)
    }

    /// The same guard has to hold when the two paths differ only by a trailing
    /// slash or a `.` segment, since callers pass unstandardized user paths.
    func testRemoveWorktreeRefusesTheMainRepositoryUnderAnUnstandardizedPath() throws {
        let repoDir = tempDir.appendingPathComponent("main-repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-q"], in: repoDir)

        let outcome = Git.Operations.removeWorktree(projectPath: repoDir.path, worktreePath: repoDir.path + "/./")

        XCTAssertTrue(FileManager.default.fileExists(atPath: repoDir.path))
        XCTAssertNotNil(outcome.gitFailure)
    }

    /// Comparing the two spellings textually is not enough. A stored worktree path
    /// and a picked project directory can reach the same place through different
    /// symlinks — on macOS `/tmp` and `/var` are themselves symlinks — and
    /// `removeItem` follows a symlinked *parent* straight to the real directory.
    func testRemoveWorktreeRefusesTheMainRepositoryReachedThroughASymlinkedParent() throws {
        let realParent = tempDir.appendingPathComponent("real")
        let repoDir = realParent.appendingPathComponent("main-repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-q"], in: repoDir)
        let linkedParent = tempDir.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: linkedParent, withDestinationURL: realParent)

        let outcome = Git.Operations.removeWorktree(
            projectPath: repoDir.path,
            worktreePath: linkedParent.appendingPathComponent("main-repo").path
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: repoDir.path), "the main checkout must survive")
        XCTAssertNotNil(outcome.gitFailure)
    }

    /// The guard must not cost the feature: a real linked worktree still goes.
    func testRemoveWorktreeRemovesALinkedWorktree() throws {
        let container = try makeBareContainer(named: "bare-project")
        let checkout = container.appendingPathComponent("main")
        git(["worktree", "add", "-q", "feature", "-b", "feature"], in: checkout)
        let feature = checkout.appendingPathComponent("feature")
        XCTAssertTrue(FileManager.default.fileExists(atPath: feature.path), "precondition")

        let outcome = Git.Operations.removeWorktree(projectPath: checkout.path, worktreePath: feature.path)

        XCTAssertFalse(FileManager.default.fileExists(atPath: feature.path))
        XCTAssertNil(outcome.gitFailure)
    }

    /// `purgeOrphanWorktree` depends on the filesystem fallback: git has already
    /// forgotten the worktree, so `git worktree remove` fails and the directory
    /// is only cleaned up because `removeWorktree` deletes it anyway.
    func testRemoveWorktreeStillDeletesADirectoryGitHasForgotten() throws {
        let container = try makeBareContainer(named: "bare-project")
        let checkout = container.appendingPathComponent("main")
        let orphan = checkout.appendingPathComponent("orphan")
        try FileManager.default.createDirectory(at: orphan, withIntermediateDirectories: true)

        let outcome = Git.Operations.removeWorktree(projectPath: checkout.path, worktreePath: orphan.path)

        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertNil(
            outcome.gitFailure,
            "git has forgotten this worktree, so its failure is expected and is not the verdict"
        )
    }

    /// `git worktree lock` is the user saying "do not remove this", and git
    /// honours it: one `--force` refuses a locked worktree. The filesystem
    /// fallback below it used to delete the directory anyway.
    func testRemoveWorktreeRespectsALock() throws {
        let container = try makeBareContainer(named: "bare-project")
        let checkout = container.appendingPathComponent("main")
        git(["worktree", "add", "-q", "feature", "-b", "feature"], in: checkout)
        let feature = checkout.appendingPathComponent("feature")
        git(["worktree", "lock", feature.path], in: checkout)

        let outcome = Git.Operations.removeWorktree(projectPath: checkout.path, worktreePath: feature.path)

        XCTAssertTrue(FileManager.default.fileExists(atPath: feature.path), "a locked worktree must survive")
        XCTAssertNotNil(outcome.gitFailure)
    }

    /// A directory git does not know that is *another* repository — a clone the
    /// user made inside the checkout — is not a forgotten worktree of this one.
    /// Only a `.git` file pointing into this repository's `worktrees/` makes the
    /// filesystem fallback safe.
    func testRemoveWorktreeRefusesADirectoryBelongingToAnotherRepository() throws {
        let container = try makeBareContainer(named: "bare-project")
        let checkout = container.appendingPathComponent("main")
        let foreign = checkout.appendingPathComponent("vendor-clone")
        try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: true)
        git(["init", "-q", "-b", "vendor"], in: foreign)
        let file = foreign.appendingPathComponent("keep-me.txt")
        try "theirs".write(to: file, atomically: true, encoding: .utf8)

        let outcome = Git.Operations.removeWorktree(projectPath: checkout.path, worktreePath: foreign.path)

        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "another repository must survive")
        XCTAssertNotNil(outcome.gitFailure)
    }

    /// The forgotten worktree the fallback exists for: `.git` still names this
    /// repository's `worktrees/` entry, which `worktree prune` has dropped.
    func testRemoveWorktreeDeletesAForgottenWorktreeOfThisRepository() throws {
        let container = try makeBareContainer(named: "bare-project")
        let checkout = container.appendingPathComponent("main")
        git(["worktree", "add", "-q", "feature", "-b", "feature"], in: checkout)
        let feature = checkout.appendingPathComponent("feature")
        let commonDir = container.appendingPathComponent(".bare")
        try FileManager.default.removeItem(at: commonDir.appendingPathComponent("worktrees/feature"))

        let outcome = Git.Operations.removeWorktree(projectPath: checkout.path, worktreePath: feature.path)

        XCTAssertFalse(FileManager.default.fileExists(atPath: feature.path))
        XCTAssertNil(outcome.gitFailure)
    }

    /// What an interrupted removal leaves: `git worktree remove` deletes the
    /// work tree before its admin entry, so the directory has lost its `.git`
    /// while `worktree list` still names it. git refuses it every time
    /// ("'.git' does not exist"), so the fallback is the only way it goes.
    func testRemoveWorktreeDeletesAHalfRemovedWorktreeGitStillLists() throws {
        let container = try makeBareContainer(named: "bare-project")
        let checkout = container.appendingPathComponent("main")
        git(["worktree", "add", "-q", "feature", "-b", "feature"], in: checkout)
        let feature = checkout.appendingPathComponent("feature")
        try FileManager.default.removeItem(at: feature.appendingPathComponent(".git"))
        XCTAssertTrue(
            Git.Operations.registeredWorktrees(at: checkout.path)?
                .contains { $0.path.canonicalPath == feature.path.canonicalPath } == true,
            "precondition: git still lists the half-removed worktree"
        )

        let outcome = Git.Operations.removeWorktree(projectPath: checkout.path, worktreePath: feature.path)

        XCTAssertFalse(FileManager.default.fileExists(atPath: feature.path))
        XCTAssertNil(outcome.gitFailure)
    }

    /// Equality was the only containment check: a target that *encloses* the
    /// project directory is not equal to it, and `removeItem` took the project
    /// with it.
    func testRemoveWorktreeRefusesADirectoryThatContainsTheProject() throws {
        let outer = tempDir.appendingPathComponent("outer")
        let repoDir = outer.appendingPathComponent("main-repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        git(["init", "-q"], in: repoDir)

        let outcome = Git.Operations.removeWorktree(projectPath: repoDir.path, worktreePath: outer.path)

        XCTAssertTrue(FileManager.default.fileExists(atPath: repoDir.path), "the project must survive")
        XCTAssertNotNil(outcome.gitFailure)
    }

    // MARK: - Helpers

    private func standardized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    /// Builds the README's layout: `<container>/{.bare, .git, main}` with HEAD
    /// parked on `root` and `wt.default` set.
    private func makeBareContainer(named name: String) throws -> URL {
        let origin = tempDir.appendingPathComponent("\(name)-origin")
        try FileManager.default.createDirectory(at: origin, withIntermediateDirectories: true)
        git(["init", "-q", "-b", "main"], in: origin)
        git(["-c", "user.email=t@t", "-c", "user.name=T", "commit", "-q", "--allow-empty", "-m", "init"], in: origin)

        let container = tempDir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        git(["clone", "--bare", "-q", origin.path, ".bare"], in: container)
        try "gitdir: ./.bare\n".write(to: container.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        git(["config", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*"], in: container)
        git(["fetch", "--all", "--prune", "-q"], in: container)
        git(["config", "wt.default", "main"], in: container)
        git(["branch", "root", "main"], in: container)
        git(["symbolic-ref", "HEAD", "refs/heads/root"], in: container)
        git(["worktree", "add", "-q", "main"], in: container)
        return container
    }

    /// Every git-backed test in this file goes through here, so a discarded launch
    /// error was the difference between a real suite and a green one. `try?` swallowed
    /// it, and a `Process` that never launched reports `terminationStatus == 0` — so a
    /// missing or unlaunchable git made this return success, and every assertion
    /// downstream then held against an empty filesystem. Fail loudly instead.
    @discardableResult
    private func git(
        _ args: [String],
        in dir: URL,
        mayFail: Bool = false,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> Bool {
        TestGit.run(args, in: dir, mayFail: mayFail, file: file, line: line)?.succeeded ?? false
    }

    /// Same contract as `git(_:in:)`: an unlaunchable git is a test failure, not an
    /// empty string that reads like a successful command with no output.
    private func gitOutput(
        _ args: [String],
        in dir: URL,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> String {
        TestGit.run(args, in: dir, file: file, line: line)?.stdout ?? ""
    }

    // MARK: - worktreeDetail availability

    /// An empty `changes` reads as "nothing to lose" wherever it is rendered, and a
    /// failed probe produces exactly that shape — so the flag is the only thing that
    /// separates a clean tree from a check that never ran.
    func testWorktreeDetailMarksChangesUnavailableOutsideARepository() throws {
        let plainDir = tempDir.appendingPathComponent("not-a-repo")
        try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)

        let detail = Git.Operations.worktreeDetail(at: plainDir.path)

        XCTAssertTrue(detail.changes.isEmpty)
        XCTAssertTrue(detail.changesUnavailable, "git status failed here; empty is for want of an answer")
    }

    /// The positive control for the flag above. Without it an inverted or
    /// always-true flag ships and puts a "could not be read" banner on every clean
    /// worktree — a worse regression than the bug being fixed.
    func testWorktreeDetailReportsACleanTreeAsCheckedAndClean() throws {
        let repoDir = tempDir.appendingPathComponent("clean-repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        XCTAssertTrue(git(["init", "-b", "main"], in: repoDir))
        XCTAssertTrue(git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
                           "commit", "--allow-empty", "-m", "init"], in: repoDir))

        let detail = Git.Operations.worktreeDetail(at: repoDir.path)

        XCTAssertTrue(detail.changes.isEmpty)
        XCTAssertFalse(detail.changesUnavailable, "git status ran and found a clean tree")
    }

    /// A tree with real changes still has to report them, and report them as read.
    func testWorktreeDetailReportsChangesFromAReadableTree() throws {
        let repoDir = tempDir.appendingPathComponent("dirty-repo")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        XCTAssertTrue(git(["init", "-b", "main"], in: repoDir))
        XCTAssertTrue(git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
                           "commit", "--allow-empty", "-m", "init"], in: repoDir))
        try "hello".write(to: repoDir.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)

        let detail = Git.Operations.worktreeDetail(at: repoDir.path)

        XCTAssertEqual(detail.changes.map(\.path), ["new.txt"])
        XCTAssertFalse(detail.changesUnavailable)
    }

    /// The other half of the quoting fix: the changes popover rendered the C-quoted
    /// spelling git prints without `-z`, so a user saw `"caf\303\251.txt"` where the
    /// file is called `café.txt`.
    func testWorktreeDetailReportsANonASCIIPathUnquoted() throws {
        let repoDir = tempDir.appendingPathComponent("non-ascii-detail")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        XCTAssertTrue(git(["init", "-b", "main"], in: repoDir))
        XCTAssertTrue(git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
                           "commit", "--allow-empty", "-m", "init"], in: repoDir))
        try "hello".write(
            to: repoDir.appendingPathComponent("café.txt"),
            atomically: true, encoding: .utf8
        )

        let detail = Git.Operations.worktreeDetail(at: repoDir.path)

        XCTAssertEqual(detail.changes.map(\.path), ["café.txt"])
        XCTAssertFalse(detail.changesUnavailable)
    }

    // MARK: - parsePorcelainStatus

    /// The destination comes first under `-z`: git drops the `->` and reverses the
    /// order, so this is the path that exists on disk now.
    func testParsePorcelainStatusTakesTheDestinationOfARename() {
        let entries = Git.Operations.parsePorcelainStatus("R  new.swift\0old.swift\0")

        XCTAssertEqual(entries.map(\.path), ["new.swift"])
        XCTAssertEqual(entries.first?.xy, "R ")
    }

    /// The origin record has to be consumed, not skipped over by the status guard —
    /// `old.swift` is four characters long and would parse as an entry of its own.
    func testParsePorcelainStatusKeepsItsPlaceAfterARename() {
        let entries = Git.Operations.parsePorcelainStatus("R  new.swift\0old.swift\0?? added.swift\0")

        XCTAssertEqual(entries.map(\.path), ["new.swift", "added.swift"])
        XCTAssertEqual(entries.last?.xy, "??")
    }

    /// A copy is the other two-record status.
    func testParsePorcelainStatusConsumesTheOriginOfACopy() {
        let entries = Git.Operations.parsePorcelainStatus("C  copy.swift\0source.swift\0 M other.swift\0")

        XCTAssertEqual(entries.map(\.path), ["copy.swift", "other.swift"])
    }

    /// Everything else spends one record, and the path arrives as the bytes it is on
    /// disk — no quotes, whatever is in the name.
    func testParsePorcelainStatusLeavesOrdinaryEntriesAlone() {
        let entries = Git.Operations.parsePorcelainStatus(" M café.txt\0?? ünt racked.txt\0!! build/\0")

        XCTAssertEqual(entries.map(\.path), ["café.txt", "ünt racked.txt", "build/"])
        XCTAssertEqual(entries.map(\.xy), [" M", "??", "!!"])
    }

    /// A work-tree `R` is not a status git emits — it does not detect renames in the
    /// work tree — so it must not consume the record after it. Treating either column
    /// as a pair marker would put every entry after this one out of step.
    func testParsePorcelainStatusDoesNotPairOnTheWorkTreeColumn() {
        let entries = Git.Operations.parsePorcelainStatus(" R odd.swift\0?? next.swift\0")

        XCTAssertEqual(entries.map(\.path), ["odd.swift", "next.swift"])
    }

    func testParsePorcelainStatusIsEmptyForNoOutput() {
        XCTAssertTrue(Git.Operations.parsePorcelainStatus("").isEmpty)
    }

    // MARK: - truncatedForAlert

    /// The real failure this exists for: `git pull --ff-only` over 150 locally
    /// modified files. Measured at 155 lines, which renders as a 2574pt alert
    /// panel on a 1084pt screen with the OK button below the bottom edge.
    private func pullConflictOutput(files: Int) -> String {
        var text = "From /repos/app\n   fc5c989..ae22ab0  main       -> origin/main\n"
        text += "error: Your local changes to the following files would be overwritten by merge:\n"
        for i in 1 ... files {
            text += "\tf\(i).txt\n"
        }
        text += "Please commit your changes or stash them before you merge.\nAborting"
        return text
    }

    func testTruncatedForAlertLeavesShortOutputAlone() {
        let short = "fatal: Not possible to fast-forward, aborting."
        XCTAssertEqual(Git.Operations.truncatedForAlert(short), short)
    }

    /// Nine lines is exactly head + tail, and a tenth would cost an elision line to
    /// hide one line. Neither is worth cutting.
    func testTruncatedForAlertDoesNotElideWhenNothingWouldBeSaved() {
        let text = (1 ... 10).map { "line \($0)" }.joined(separator: "\n")
        XCTAssertEqual(Git.Operations.truncatedForAlert(text), text)
    }

    /// Both ends survive: git states the problem at the top and what to do at the
    /// bottom, and a one-ended trim drops one of the two.
    func testTruncatedForAlertKeepsTheDiagnosisAndTheInstruction() {
        let result = Git.Operations.truncatedForAlert(pullConflictOutput(files: 150))
        XCTAssertTrue(result.contains("error: Your local changes to the following files"))
        XCTAssertTrue(result.contains("Please commit your changes or stash them"))
        XCTAssertTrue(result.hasSuffix("Aborting"))
        XCTAssertTrue(result.contains("more lines"), "the elision has to say what was dropped")
    }

    func testTruncatedForAlertBoundsAConflictOverManyFiles() {
        let result = Git.Operations.truncatedForAlert(pullConflictOutput(files: 150))
        XCTAssertEqual(result.components(separatedBy: "\n").count, 10)
        XCTAssertLessThanOrEqual(result.count, 900)
    }

    /// The line budget cannot bind on output with no newlines, and a single
    /// 8000-character line measured 2310pt on its own. The character cap is what
    /// bounds that case.
    func testTruncatedForAlertBoundsASingleEnormousLine() {
        let result = Git.Operations.truncatedForAlert(String(repeating: "x", count: 8000))
        XCTAssertEqual(result.count, 900)
        XCTAssertTrue(result.hasSuffix("…"))
    }

    /// Scale does not change the bound: the panel's height is what is being
    /// capped, so 2000 files must fit in the same space as 150.
    func testTruncatedForAlertIsBoundedRegardlessOfFileCount() {
        let result = Git.Operations.truncatedForAlert(pullConflictOutput(files: 2000))
        XCTAssertLessThanOrEqual(result.count, 900)
    }
}

/// `Result<Void, Git.Failure>` read the way these tests care about it.
///
/// Nil is success. Non-nil is the failure, and every assertion below reaches
/// into it rather than just checking the case — a `Failure` whose `reason` is
/// empty is exactly the silent discard this shape replaced.
extension Result where Success == Void, Failure == Git.Failure {
    var gitFailure: Git.Failure? {
        if case let .failure(failure) = self {
            return failure
        }
        return nil
    }
}

/// The five mutators that used to return `Void`. Each one now says why it did
/// not happen, and "why" has to survive as far as the caller: `purge` learned
/// that a `removeWorktree` had failed from a *later* `worktree list`, which
/// reports only that the worktree is still registered.
final class GitFailureShapeTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("atelier-git-failure-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
        tempDir = nil
    }

    private func notARepository() throws -> URL {
        let dir = tempDir.appendingPathComponent("not-a-repo")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// The point of the type: git's own diagnosis reaches the caller. Pointed at
    /// a directory that is not a repository, git writes "not a git repository"
    /// to stderr and exits 128, and both have to arrive.
    func testDeleteLocalBranchCarriesGitsExitCodeAndStderr() throws {
        let dir = try notARepository()

        let failure = try XCTUnwrap(
            Git.Operations.deleteLocalBranch(at: dir.path, branchName: "anything").gitFailure
        )

        XCTAssertEqual(failure.exitCode, 128, "git's own exit status, not a stand-in")
        XCTAssertFalse(failure.stderr.isEmpty, "git said why; the caller must be able to read it")
        XCTAssertTrue(
            failure.stderr.lowercased().contains("not a git repository"),
            "expected git's diagnosis, got: \(failure.stderr)"
        )
        XCTAssertTrue(failure.command.hasPrefix("git branch -D"), "got: \(failure.command)")
        XCTAssertFalse(failure.reason.isEmpty)
    }

    /// All three commands run whatever the earlier ones did, and the first
    /// failure is what comes back — so outside a repository this is `reset`'s.
    func testDiscardAllChangesReportsTheFirstFailure() throws {
        let dir = try notARepository()

        let failure = try XCTUnwrap(Git.Operations.discardAllChanges(at: dir.path).gitFailure)

        XCTAssertEqual(failure.command, "git reset HEAD", "got: \(failure.command)")
        XCTAssertEqual(failure.exitCode, 128)
        XCTAssertFalse(failure.stderr.isEmpty)
    }

    /// A refusal decided before anything is spawned has no exit code and no
    /// stderr, which is why `Failure.exitCode` is optional. It still has to say
    /// something: `reason` is what a log line or an alert shows.
    func testARefusalHasNoExitCodeButStillHasAReason() throws {
        let dir = try notARepository()

        let failure = try XCTUnwrap(
            Git.Operations.removeWorktree(projectPath: dir.path, worktreePath: dir.path).gitFailure
        )

        XCTAssertNil(failure.exitCode, "nothing was spawned, so there is no exit status to report")
        XCTAssertTrue(failure.stderr.isEmpty)
        XCTAssertTrue(
            failure.reason.contains("project directory"),
            "the reason must name what was refused, got: \(failure.reason)"
        )
    }

    /// A local-only repository is an ordinary state with nothing to fetch.
    /// `fetchOrigin` sweeps every project every two minutes, so reporting it
    /// would be a log line every two minutes for a repository working correctly.
    func testFetchDefaultBranchSucceedsWithNoRemote() throws {
        let repoDir = tempDir.appendingPathComponent("local-only")
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        runGit(["init", "-q", "-b", "main"], in: repoDir)

        XCTAssertNil(Git.Operations.fetchDefaultBranch(at: repoDir.path).gitFailure)
    }

    /// Outside a repository there is no remote to check either, and the
    /// `remote get-url` probe fails — which is the same "nothing to fetch"
    /// answer. Pinned so a later change cannot turn a quiet path noisy without
    /// someone deciding to.
    func testFetchDefaultBranchSucceedsOutsideARepository() throws {
        let dir = try notARepository()

        XCTAssertNil(Git.Operations.fetchDefaultBranch(at: dir.path).gitFailure)
    }

    /// The write is the only thing that can fail here. The `rev-parse
    /// --git-path` probe missing is an ordinary case with a fallback, so it must
    /// not be reported — outside a repository the fallback writes
    /// `<dir>/.git/info/exclude` and succeeds.
    func testAddExcludeEntrySucceedsThroughItsFallbackPath() throws {
        let dir = try notARepository()

        XCTAssertNil(Git.Operations.addExcludeEntry(at: dir.path, pattern: ".atelier-state/").gitFailure)
        let written = try String(
            contentsOf: dir.appendingPathComponent(".git/info/exclude"),
            encoding: .utf8
        )
        XCTAssertTrue(written.contains(".atelier-state/"))
    }

    /// `stderrTail` bounds what a `Failure` carries: stderr is unbounded and
    /// caller-controlled, and every consumer is a log line or an alert.
    func testStderrTailKeepsTheLastLinesAndDropsTheRest() {
        let tail = Git.Failure.stderrTail((1 ... 20).map { "line \($0)" }.joined(separator: "\n"))

        XCTAssertTrue(tail.contains("line 20"), "git's diagnosis is the last thing it says")
        XCTAssertFalse(tail.contains("line 1;"), "the head must be dropped, got: \(tail)")
        XCTAssertFalse(tail.contains("line 15"))
    }

    func testStderrTailIsBoundedByCharactersToo() {
        let tail = Git.Failure.stderrTail(String(repeating: "x", count: 4000))

        XCTAssertEqual(tail.count, 500)
    }

    func testStderrTailOfNothingIsEmpty() {
        XCTAssertTrue(Git.Failure.stderrTail("\n  \n\n").isEmpty)
    }

    @discardableResult
    private func runGit(
        _ args: [String],
        in directory: URL,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> String {
        TestGit.run(args, in: directory, file: file, line: line)?.stdout ?? ""
    }
}
