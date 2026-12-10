// ABOUTME: Tests that a project's GitHub remote is visible to the sidebar without `gh`.
// ABOUTME: The GitHub button and the "Open on GitHub" item both read caches filled by the sweep.

@testable import Atelier
import XCTest

/// The sidebar's GitHub button was invisible for every `.bare` container project, and the
/// row's "Open on GitHub" item missing with it, because both asked `AppEnvironment.githubURL`
/// — whose only populated source was `refreshGitHubInfo`, called from the project overview and
/// the workstream info tab and nowhere the sidebar draws. A container makes it unconditional:
/// the other fallback is keyed by the project's *checkout*, so a lookup by `directory` cannot
/// hit it however many views have appeared.
@MainActor
final class GitHubRemoteVisibilityTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    // MARK: - githubRemoteURL

    func testRemoteURLReadsTheOriginOfAContainer() throws {
        let container = try makeContainerProject(remote: "git@github.com:acme/widgets.git")

        XCTAssertEqual(
            GitHub.Operations.githubRemoteURL(at: container.path),
            "git@github.com:acme/widgets.git"
        )
    }

    /// A repository hosted elsewhere must not offer a GitHub branch dialog: the flow's
    /// pre-flight resolves `origin/<branch>`, but every string it shows the user says GitHub.
    func testRemoteURLIsNilForANonGitHubRemote() throws {
        let container = try makeContainerProject(remote: "git@gitlab.com:acme/widgets.git")

        XCTAssertNil(GitHub.Operations.githubRemoteURL(at: container.path))
    }

    func testRemoteURLIsNilWhenThereIsNoOrigin() throws {
        let container = try makeContainerProject(remote: nil)

        XCTAssertNil(GitHub.Operations.githubRemoteURL(at: container.path))
    }

    /// `contains("github.com")` accepted any remote with the string anywhere in it —
    /// a host that merely *contains* it, or a path on another host that names it.
    func testOnlyAGitHubHostCountsAsAGitHubRemote() {
        for remote in [
            "git@github.com:acme/widgets.git",
            "https://github.com/acme/widgets.git",
            "ssh://git@github.com/acme/widgets.git",
            "https://user:token@github.com/acme/widgets.git",
            "https://GitHub.com/acme/widgets",
        ] {
            XCTAssertTrue(GitHub.Operations.isGitHubRemote(remote), remote)
        }
        for remote in [
            "https://github.com.evil.example/acme/widgets.git",
            "git@notgithub.com:acme/widgets.git",
            "https://gitlab.com/github.com/widgets.git",
            "ssh://git@gitlab.com/github.com.git",
        ] {
            XCTAssertFalse(GitHub.Operations.isGitHubRemote(remote), remote)
        }
    }

    /// A credential in an HTTPS remote is the user's token; it must not ride into a
    /// browser URL, where it lands in history and in whatever the page is shared to.
    func testBrowserURLDropsCredentials() {
        XCTAssertEqual(
            GitHub.Operations.browserURL(from: "https://user:ghp_secret@github.com/acme/widgets.git")?.absoluteString,
            "https://github.com/acme/widgets"
        )
        XCTAssertEqual(
            GitHub.Operations.browserURL(from: "git@github.com:acme/widgets.git")?.absoluteString,
            "https://github.com/acme/widgets"
        )
    }

    /// SSH reaches GitHub under names that are not `github.com`: a per-account
    /// host alias from `~/.ssh/config` (`github.com-work`), and GitHub's own
    /// port-443 endpoint. The substring check accepted both, so the exact-host
    /// check must too, or those projects lose every GitHub action. Only over SSH:
    /// an alias means nothing to an HTTPS remote.
    func testGitHubSSHAliasesCountAsGitHubRemotes() {
        for remote in [
            "git@github.com-work:acme/widgets.git",
            "ssh://git@github.com-personal/acme/widgets.git",
            "ssh://git@ssh.github.com:443/acme/widgets.git",
        ] {
            XCTAssertTrue(GitHub.Operations.isGitHubRemote(remote), remote)
        }
        for remote in [
            "https://github.com-work/acme/widgets.git",
            "git@github.com.evil.example:acme/widgets.git",
        ] {
            XCTAssertFalse(GitHub.Operations.isGitHubRemote(remote), remote)
        }
    }

    /// The alias is a local SSH name; the browser needs github.com.
    func testBrowserURLMapsSSHAliasesToGitHub() {
        XCTAssertEqual(
            GitHub.Operations.browserURL(from: "git@github.com-work:acme/widgets.git")?.absoluteString,
            "https://github.com/acme/widgets"
        )
        XCTAssertEqual(
            GitHub.Operations.browserURL(from: "ssh://git@ssh.github.com:443/acme/widgets.git")?.absoluteString,
            "https://github.com/acme/widgets"
        )
    }

    // MARK: - The button's gate

    /// Near-tautological on its own; it is here to name the input in a place a reader edits.
    /// The bug was the gate reading `githubURL`, a cache no sidebar code fills — spelled
    /// inline in a view body, where nothing could pin it.
    func testBranchButtonNeedsARepoAndAGitHubRemote() {
        XCTAssertTrue(GitHub.Operations.shouldShowBranchButton(isGitRepo: true, hasGitHubRemote: true))
        XCTAssertFalse(GitHub.Operations.shouldShowBranchButton(isGitRepo: false, hasGitHubRemote: true))
        XCTAssertFalse(GitHub.Operations.shouldShowBranchButton(isGitRepo: true, hasGitHubRemote: false))
    }

    // MARK: - The sweep

    /// The regression: the sidebar reads these two the moment a project exists, and nothing
    /// it draws calls `gh` or `refreshGitHubInfo`. Both have to be answerable from the sweep
    /// alone, keyed by the repository's home rather than its checkout.
    func testSweepAnswersBothGitHubQuestionsForAContainerProject() async throws {
        let container = try makeContainerProject(remote: "git@github.com:acme/widgets.git")
        let project = Project(
            name: "widgets",
            directory: container.path,
            checkoutDirectory: container.appendingPathComponent("main").path
        )
        let env = AppEnvironment()

        env.refreshPathValidity(projects: [project])
        try await waitUntil { env.hasGitHubRemote(project.directory) }

        XCTAssertEqual(
            env.githubURL(for: project.directory),
            URL(string: "https://github.com/acme/widgets"),
            "the button and the context menu both read this, with no gh and no other view"
        )
    }

    func testSweepReportsNoGitHubURLForARemoteElsewhere() async throws {
        let container = try makeContainerProject(remote: "git@gitlab.com:acme/widgets.git")
        let project = Project(
            name: "widgets",
            directory: container.path,
            checkoutDirectory: container.appendingPathComponent("main").path
        )
        let env = AppEnvironment()

        env.refreshPathValidity(projects: [project])
        // The sweep publishes `isGitRepo` in the same batch as the GitHub answers, so waiting
        // on it means the negative below is a result rather than a cache that is still empty.
        try await waitUntil { env.isGitRepo(project.directory) }

        XCTAssertFalse(env.hasGitHubRemote(project.directory))
        XCTAssertNil(env.githubURL(for: project.directory))
    }

    // MARK: - Helpers

    private func waitUntil(
        timeout: TimeInterval = 20,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(condition(), "condition never became true", file: file, line: line)
    }

    /// The README's container layout: a bare clone in `.bare`, the `.git` file pointing at it,
    /// and a `main` worktree standing in as the checkout — so `directory` and `checkout` are
    /// different strings, which is the whole point of the case under test.
    private func makeContainerProject(remote: String?) throws -> URL {
        let origin = tempDir.appendingPathComponent("origin")
        try FileManager.default.createDirectory(at: origin, withIntermediateDirectories: true)
        XCTAssertTrue(git(["init", "-b", "main"], in: origin))
        try "hello".write(to: origin.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        XCTAssertTrue(git(["add", "README.md"], in: origin))
        XCTAssertTrue(git(["-c", "user.email=test@test.com", "-c", "user.name=Test",
                           "commit", "-m", "initial"], in: origin))

        let container = tempDir.appendingPathComponent("widgets")
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        XCTAssertTrue(git(["clone", "--bare", origin.path, ".bare"], in: container))
        try "gitdir: ./.bare\n".write(
            to: container.appendingPathComponent(".git"),
            atomically: true,
            encoding: .utf8
        )
        XCTAssertTrue(git(["worktree", "add", "main", "main"], in: container))

        if let remote {
            XCTAssertTrue(git(["remote", "set-url", "origin", remote], in: container))
        } else {
            XCTAssertTrue(git(["remote", "remove", "origin"], in: container))
        }
        return container
    }

    @discardableResult
    private func git(
        _ args: [String],
        in dir: URL,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> Bool {
        TestGit.run(args, in: dir, file: file, line: line)?.succeeded ?? false
    }
}
