// ABOUTME: Resolves full paths for command line tools the app launches directly.
// ABOUTME: Keeps tool detection and process execution consistent across app builds.

import Foundation

enum CommandLineTools {
    static func path(
        for name: String,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        resolveFromPath: ((String, [String: String]) -> String?)? = nil,
        resolveFromShellPath: (String) -> String? = { shell in
            loginShellPath(shell: shell)
        }
    ) -> String? {
        // Prefer the user's login shell PATH so we find the same binary
        // their terminal would. GUI apps inherit a minimal PATH from launchd,
        // so we resolve the full login shell PATH first.
        if let shell = environment["SHELL"], !shell.isEmpty,
           let shellPath = resolveFromShellPath(shell)
        {
            for directory in shellPath.split(separator: ":") {
                let candidate = URL(fileURLWithPath: String(directory)).appendingPathComponent(name).path
                if isExecutable(candidate) {
                    return candidate
                }
            }
        }

        // Fall back to the process PATH (minimal launchd PATH for GUI apps).
        // The default cannot be written as a default argument, because it has to
        // close over `isExecutable`: spelling it inline used to hardcode
        // `FileManager`, so this one lookup ignored the injected check that the
        // rest of the function honours.
        let fromPath = if let resolveFromPath {
            resolveFromPath(name, environment)
        } else {
            pathFromEnvironment(named: name, environment: environment, isExecutable: isExecutable)
        }
        if let found = fromPath {
            return found
        }

        // Last resort: check well-known locations
        let knownLocations = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)",
            "\(NSHomeDirectory())/.local/bin/\(name)",
            "/run/current-system/sw/bin/\(name)",
            "\(NSHomeDirectory())/.nix-profile/bin/\(name)",
        ]

        for location in knownLocations where isExecutable(location) {
            return location
        }

        return nil
    }

    /// Ceiling on the login-shell PATH lookup. A success is kept for the
    /// process, so this is normally paid once; a failure is retried in the
    /// background after a backoff (`ShellPathCache`) — but it must be paid,
    /// not waited on forever.
    static let loginShellPathTimeout: TimeInterval = 10

    private static let shellPathCache = ShellPathCache()

    static func loginShellPath(shell: String) -> String? {
        shellPathCache.resolve(shell: shell)
    }

    final class ShellPathCache: @unchecked Sendable {
        /// The wait after the first failure; each further failure doubles it,
        /// up to `maximumBackoff`.
        static let initialBackoff: TimeInterval = 30
        static let maximumBackoff: TimeInterval = 300

        private let lock = NSLock()
        private let now: () -> Date
        private let probe: (_ shell: String, _ timeout: TimeInterval) -> Data?
        private let retry: (@escaping () -> Void) -> Void

        // Guarded by `lock`.
        private var path: String?
        private var failures = 0
        private var retryAfter: Date?
        private var retrying = false

        init(
            now: @escaping () -> Date = Date.init,
            probe: @escaping (_ shell: String, _ timeout: TimeInterval) -> Data? = { shell, timeout in
                ProcessRunner.run(executable: shell, arguments: ["-lic", "printenv PATH"], timeout: timeout)
            },
            retry: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.global(qos: .utility).async(execute: $0) }
        ) {
            self.now = now
            self.probe = probe
            self.retry = retry
        }

        func resolve(shell: String, timeout: TimeInterval = CommandLineTools.loginShellPathTimeout) -> String? {
            lock.lock()
            if let path {
                lock.unlock()
                return path
            }
            if let retryAfter {
                // A retry never runs on the caller. Callers include the main
                // actor — quit's tmux lookup, opening a file in nvim — and a
                // shell that failed once is likely to take the full bound again,
                // so probing here froze the UI once per backoff window. The
                // caller gets nil (`path(for:)` falls back to the process PATH
                // and the known locations), and one retry runs in the background.
                if now() >= retryAfter, !retrying {
                    retrying = true
                    retry { [self] in
                        let result = run(shell: shell, timeout: timeout)
                        lock.lock()
                        record(result)
                        retrying = false
                        lock.unlock()
                    }
                }
                lock.unlock()
                return nil
            }

            // The first lookup of a session is synchronous, and holds the lock
            // so concurrent first callers wait for one answer rather than each
            // spawning a shell. Bounded: `-i` starts an *interactive* shell, and
            // one without a usable terminal can block indefinitely.
            //
            // **A failure is not cached; a success is.** The first call of a
            // session meets the coldest shell it ever will — nvm or conda
            // loading from a cold disk can outlast the bound — and caching that
            // nil for the session left every setup step unable to find `bundle`
            // or `pnpm`. Retrying on every call would charge each caller the
            // full bound while the shell stays broken, so a failure waits out a
            // doubling backoff first.
            let result = run(shell: shell, timeout: timeout)
            record(result)
            lock.unlock()
            return result
        }

        private func run(shell: String, timeout: TimeInterval) -> String? {
            probe(shell, timeout)
                .flatMap { String(data: $0, encoding: .utf8) }
                .flatMap(CommandLineTools.parseShellPathOutput)
        }

        /// Caller holds `lock`.
        private func record(_ result: String?) {
            if let result {
                path = result
                retryAfter = nil
            } else {
                let backoff = min(Self.initialBackoff * pow(2, Double(failures)), Self.maximumBackoff)
                failures += 1
                retryAfter = now().addingTimeInterval(backoff)
            }
        }
    }

    /// The PATH out of `$SHELL -lic 'printenv PATH'`.
    ///
    /// The last non-empty line, not the whole buffer trimmed: an rc file that
    /// echoes anything — a version-manager notice, a welcome banner — puts its
    /// text ahead of the PATH, and trimming glued it onto the first entry.
    static func parseShellPathOutput(_ output: String) -> String? {
        output
            .split(whereSeparator: { $0 == "\n" || $0 == "\r" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty }
    }

    private static func pathFromEnvironment(
        named name: String,
        environment: [String: String],
        isExecutable: (String) -> Bool
    ) -> String? {
        guard let rawPath = environment["PATH"], !rawPath.isEmpty else { return nil }

        for directory in rawPath.split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(directory)).appendingPathComponent(name).path
            if isExecutable(candidate) {
                return candidate
            }
        }

        return nil
    }
}
