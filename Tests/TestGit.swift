import XCTest

/// The one way a test runs git to build its fixtures.
///
/// Every git-backed test file used to carry its own copy of this, and most of
/// them returned `terminationStatus == 0` to call sites that discarded it — so a
/// fixture command that failed (a commit with no identity, a branch that already
/// existed) went unnoticed and the assertions downstream ran against a
/// repository that was not the one the test described. A non-zero exit is now
/// a failure at the call site, with git's stderr, unless the caller says the
/// command may fail.
///
/// Isolation from the developer's own git config is not done here. The test
/// scheme sets `GIT_CONFIG_GLOBAL=/dev/null` and `GIT_CONFIG_NOSYSTEM=1`
/// (`project.yml`), so it covers the production git calls under test too, not
/// only these fixtures; `TestGitIsolationTests` pins that it took.
enum TestGit {
    struct Result {
        let status: Int32
        let stdout: String

        var succeeded: Bool {
            status == 0
        }
    }

    /// Runs `git args` in `directory`. Nil only when git could not be launched,
    /// which is always a failure.
    @discardableResult
    static func run(
        _ args: [String],
        in directory: URL,
        mayFail: Bool = false,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> Result? {
        let process = Process()
        let stdout = Pipe()
        // stderr goes to a file, not a second pipe: draining two pipes in turn
        // deadlocks when git fills the one not being read (clone and fetch
        // write progress there), and a file never fills.
        let errURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("testgit-\(UUID().uuidString).stderr")
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: errURL) }
        guard let stderr = try? FileHandle(forWritingTo: errURL) else {
            XCTFail("could not open a stderr file for git", file: file, line: line)
            return nil
        }
        defer { try? stderr.close() }
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = args
        process.currentDirectoryURL = directory
        process.standardOutput = stdout
        process.standardError = stderr
        do {
            try process.run()
        } catch {
            XCTFail("could not launch git \(args.joined(separator: " ")): \(error)", file: file, line: line)
            return nil
        }
        let out = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let err = (try? Data(contentsOf: errURL)) ?? Data()
        let result = Result(
            status: process.terminationStatus,
            stdout: (String(data: out, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        )
        if !result.succeeded, !mayFail {
            XCTFail(
                "git \(args.joined(separator: " ")) exited \(result.status): \(String(data: err, encoding: .utf8) ?? "")",
                file: file,
                line: line
            )
        }
        return result
    }
}

final class TestGitIsolationTests: XCTestCase {
    /// Without the scheme's environment, a developer's `~/.gitconfig` —
    /// `init.defaultBranch`, `commit.gpgSign`, hooks, signing keys — reaches
    /// every git a test runs, and the suite passes or fails by machine.
    func test_gitSeesNoGlobalOrSystemConfig() throws {
        let directory = FileManager.default.temporaryDirectory
        let result = try XCTUnwrap(TestGit.run(
            ["config", "--show-origin", "--list", "--global"],
            in: directory,
            mayFail: true
        ))
        XCTAssertEqual(result.stdout, "", "global git config leaked into the test host")
        XCTAssertEqual(ProcessInfo.processInfo.environment["GIT_CONFIG_NOSYSTEM"], "1")
    }
}
