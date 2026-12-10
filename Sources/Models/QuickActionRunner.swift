// ABOUTME: Spawns one-shot coding-agent subprocesses or git/gh commands for quick actions.
// ABOUTME: Forks from the active session for context-aware tasks like PR creation.

import Foundation
import os

private let logger = Logger(subsystem: "atelier", category: "quick-action")

enum QuickAction: String, CaseIterable, Identifiable {
    case commit
    case push
    case createPR
    case closePR

    var id: String {
        rawValue
    }

    var label: String {
        switch self {
        case .commit: NSLocalizedString("Commit", comment: "")
        case .push: NSLocalizedString("Push", comment: "")
        case .createPR: NSLocalizedString("Create PR", comment: "")
        case .closePR: NSLocalizedString("Close PR", comment: "")
        }
    }

    var icon: String {
        switch self {
        case .commit: "checkmark.circle"
        case .push: "arrow.up"
        case .createPR: "arrow.triangle.pull"
        case .closePR: "xmark.circle"
        }
    }

    /// Whether this action requires claude -p (vs direct git/gh command).
    var usesLLM: Bool {
        switch self {
        case .commit, .createPR: true
        case .push, .closePR: false
        }
    }

    var prompt: String? {
        switch self {
        case .commit:
            "Stage and commit all changes in the working tree with a good commit message based on the changes. Do not push."
        case .createPR:
            "Create a pull request for the current changes. Write a clear title and description based on what we've been working on."
        case .push, .closePR:
            nil
        }
    }
}

extension QuickAction {
    /// Why this action cannot run, or nil when it can.
    ///
    /// One copy, three consumers: the toolbar menu's `.disabled` and help text,
    /// the palette row that shows the reason instead of vanishing, and the
    /// notification receiver that runs it. The menu used to own this privately,
    /// so the palette command that reaches the same runner would have been a
    /// second spelling of it — and an action refused for a reason nothing states
    /// is the silence this feature's palette rows exist to break.
    ///
    /// Stated as installed-or-not rather than as paths, because that is all the
    /// decision rests on and it is what a `PaletteContext` can carry.
    static func unavailableReason(
        for action: QuickAction,
        claudeInstalled: Bool,
        ghInstalled: Bool,
        bypassPermissions: Bool
    ) -> String? {
        if action.usesLLM {
            if !claudeInstalled {
                return NSLocalizedString(
                    "Claude Code is not installed.",
                    comment: "Quick actions unavailable because the Claude Code CLI is missing"
                )
            }
            if !bypassPermissions {
                return NSLocalizedString("Enable \"Bypass permission prompts\" in Settings.", comment: "")
            }
        }
        if action == .closePR, !ghInstalled {
            return NSLocalizedString("gh CLI is not installed.", comment: "")
        }
        return nil
    }

    enum State: Equatable {
        case idle
        case running(QuickAction)
        case succeeded(QuickAction)
        case failed(QuickAction)
    }
}

extension QuickAction {
    struct LogEntry: Identifiable {
        let id = UUID()
        let timestamp: Date
        let action: QuickAction
        let command: String
        var output: String
        var exitCode: Int32?
    }
}

extension QuickAction {
    @MainActor
    final class Runner: ObservableObject {
        @Published var state: QuickAction.State = .idle
        @Published var log: [QuickAction.LogEntry] = []
        var onSuccess: ((QuickAction) -> Void)?
        /// The running shell command's handle, set **synchronously** in
        /// `runShellCommand` before anything is spawned, so a `cancel()` that
        /// lands before the spawn is honoured rather than lost.
        private var runningCancellation: ProcessRunner.Cancellation?
        private var dismissWork: DispatchWorkItem?

        func run(
            action: QuickAction,
            claudePath: String?,
            ghPath: String?,
            workingDirectory: String,
            branchName: String? = nil
        ) {
            guard case .idle = state else { return }

            state = .running(action)
            dismissWork?.cancel()

            switch action {
            case .commit, .createPR:
                guard let claudePath else {
                    return fail(action: action, reason: NSLocalizedString("Claude Code was not found on PATH.", comment: "Quick action refused: claude missing"))
                }
                runClaudeAction(action: action, claudePath: claudePath, workingDirectory: workingDirectory)
            case .push:
                runPush(workingDirectory: workingDirectory)
            case .closePR:
                guard let ghPath else {
                    return fail(action: action, reason: NSLocalizedString("The GitHub CLI (gh) was not found on PATH.", comment: "Quick action refused: gh missing"))
                }
                guard let branchName else {
                    return fail(action: action, reason: NSLocalizedString("This workstream has no branch to close a PR for.", comment: "Quick action refused: no branch"))
                }
                runClosePR(ghPath: ghPath, branchName: branchName, workingDirectory: workingDirectory)
            }
        }

        /// Ends a run that never got as far as spawning anything.
        ///
        /// `state` is already `.running` by the time the preconditions are checked,
        /// and a bare `return` left it there: no process to finish, nothing to set it
        /// back, so the spinner ran forever. A missing `claude` or `gh` is an ordinary
        /// state, not an impossible one, so it lands in `.failed` with a reason in the
        /// log — the same shape every other failure takes.
        private func fail(action: QuickAction, reason: String) {
            appendLog(action: action, command: action.label)
            updateLog(output: reason, exitCode: 1)
            logger.error("Quick action \(action.rawValue) refused: \(reason)")
            state = .failed(action)
            scheduleDismiss()
        }

        private func runClaudeAction(action: QuickAction, claudePath: String, workingDirectory: String) {
            guard let prompt = action.prompt else {
                return fail(action: action, reason: NSLocalizedString("No prompt is defined for this action.", comment: "Quick action refused: no prompt"))
            }

            var args: [String] = []
            // Quoted: this line is parsed by the user's login shell, and a
            // path with a space — `~/Library/Application Support/...` — split
            // into two words.
            args.append(CommandBuilder.shellQuote(claudePath))
            args.append("-p")
            args.append(CommandBuilder.shellQuote(prompt))
            args.append("--output-format")
            args.append("json")
            args.append("--continue")
            args.append("--fork-session")
            args.append("--no-session-persistence")
            args.append("--dangerously-skip-permissions")

            let innerCommand = args.joined(separator: " ")
            let shell = CommandBuilder.userShell
            runShellCommand(action: action, shell: shell, arguments: ["-lic", innerCommand], workingDirectory: workingDirectory)
        }

        private func runPush(workingDirectory: String) {
            let dir = workingDirectory
            let actionRaw = QuickAction.push.rawValue
            let command = "git push -u origin HEAD"

            appendLog(action: .push, command: command)
            logger.info("Quick action \(actionRaw) starting in \(dir)")

            Task.detached {
                let result = Git.Operations.pushCurrentBranch(at: dir)
                await MainActor.run {
                    self.updateLog(output: result.output, exitCode: result.success ? 0 : 1)
                    self.state = result.success ? .succeeded(.push) : .failed(.push)
                    if result.success {
                        self.onSuccess?(.push)
                    }
                    self.scheduleDismiss()
                }
            }
        }

        private func runClosePR(ghPath: String, branchName: String, workingDirectory: String) {
            let command = "\(ghPath) pr close \(branchName) --comment 'Closed from Atelier'"

            appendLog(action: .closePR, command: command)
            logger.info("Quick action closePR starting in \(workingDirectory)")

            let dir = workingDirectory
            let path = ghPath
            let branch = branchName
            Task.detached {
                // Bounded, unlike `runShellCommand` below: this one never registers a
                // `runningCancellation`, so `cancel()` cannot reach it and a stalled `gh`
                // would leave the action spinning forever.
                let success: Bool
                let output: String
                if let result = ProcessRunner.capture(
                    executable: path,
                    arguments: ["pr", "close", branch, "--comment", "Closed from Atelier"],
                    currentDirectory: URL(fileURLWithPath: dir),
                    timeout: ProcessRunner.Timeout.network
                ) {
                    output = [result.stdoutText, result.stderrText]
                        .filter { !$0.isEmpty }
                        .joined(separator: "\n")
                    success = result.isSuccess
                } else {
                    output = "gh pr close did not finish in time"
                    success = false
                }
                await MainActor.run {
                    self.updateLog(output: output, exitCode: success ? 0 : 1)
                    self.state = success ? .succeeded(.closePR) : .failed(.closePR)
                    if success {
                        self.onSuccess?(.closePR)
                    }
                    self.scheduleDismiss()
                }
            }
        }

        /// Not private so the tests can reach it: the launch-failure path has no
        /// other entrance, since `runClaudeAction` always spawns
        /// `CommandBuilder.userShell` and a test cannot make that name a binary
        /// that is missing.
        func runShellCommand(
            action: QuickAction,
            shell: String,
            arguments: [String],
            workingDirectory: String
        ) {
            let fullCommand = "\(shell) \(arguments.joined(separator: " "))"
            let entryID = appendLog(action: action, command: fullCommand)
            let actionRaw = action.rawValue
            let dir = workingDirectory

            logger.info("Quick action \(actionRaw) starting in \(dir)")
            logger.info("Command: \(fullCommand)")

            // Exempt from a *deadline*: this runs the user's own command, which
            // has no honest one, and the user drives the cancel instead. It still
            // goes through `ProcessRunner.capture`, for the drain and the
            // cancellation. The old drain — `readDataToEndOfFile` in a detached
            // task plus `waitUntilExit` — parked a thread for as long as any
            // grandchild held the pipe (`claude -p` starts MCP servers), and
            // `cancel()` could only `terminate()` the already-reaped shell.
            // `Cancellation.cancel` signals the process group, which reaches them.
            //
            // The cancellation is registered here, on the main actor, before the
            // spawn: assigning the `Process` from inside the task left a window in
            // which `cancel()` saw nil and the command ran to completion.
            let cancellation = ProcessRunner.Cancellation()
            runningCancellation = cancellation

            Task.detached {
                // `capture` blocks its calling thread for the child's whole life,
                // so it runs on a global-queue thread rather than the cooperative
                // pool (`docs/agents/processes.md`).
                let result: ProcessRunner.Output? = await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async {
                        continuation.resume(returning: ProcessRunner.capture(
                            executable: shell,
                            arguments: arguments,
                            currentDirectory: URL(fileURLWithPath: dir),
                            timeout: .infinity,
                            cancellation: cancellation
                        ))
                    }
                }

                let success: Bool
                let output: String
                let exitCode: Int32
                if let result {
                    let stdout = String(data: result.stdout, encoding: .utf8) ?? ""
                    let stderr = result.stderrText
                    output = stderr.isEmpty ? stdout : stdout + (stdout.hasSuffix("\n") || stdout.isEmpty ? "" : "\n") + stderr
                    exitCode = result.status
                    // stdout alone: it is where `--output-format json` writes, and
                    // stderr noise would make the JSON unparseable.
                    success = !cancellation.cancelled && Self.parseSuccess(output: stdout, exitCode: exitCode)
                } else if cancellation.cancelled {
                    // Cancelled before anything was spawned.
                    output = NSLocalizedString("Cancelled.", comment: "Quick action log: cancelled before it started")
                    exitCode = 1
                    success = false
                } else {
                    // With no deadline, nil from `capture` is a launch failure.
                    // Never read a status off a `Process` that did not launch: that
                    // raises an Objective-C exception Swift cannot catch, which is
                    // how a `$SHELL` naming an uninstalled fish crashed the app.
                    // 1 is what `fail` reports for the other failure that never
                    // spawns anything.
                    output = String(
                        format: NSLocalizedString("Failed to launch: %@", comment: "Quick action log: the shell could not be started. %@ is its path."),
                        shell
                    )
                    exitCode = 1
                    success = false
                }

                await MainActor.run {
                    if let idx = self.log.firstIndex(where: { $0.id == entryID }) {
                        self.log[idx].output = output
                        self.log[idx].exitCode = exitCode
                    }
                    // A run that is no longer current — cancelled, which clears
                    // the handle, or superseded by the next press — keeps its log
                    // entry and leaves `state` alone. Its completion still lands
                    // after a cancel, and setting `state` here overwrote the next
                    // action's `.running` with this one's `.failed`.
                    guard self.runningCancellation === cancellation else { return }
                    self.runningCancellation = nil
                    self.state = success ? .succeeded(action) : .failed(action)
                    if success {
                        self.onSuccess?(action)
                    }
                    self.scheduleDismiss()
                }
            }
        }

        @discardableResult
        private func appendLog(action: QuickAction, command: String) -> UUID {
            let entry = QuickAction.LogEntry(
                timestamp: Date(),
                action: action,
                command: command,
                output: ""
            )
            log.append(entry)
            return entry.id
        }

        private func updateLog(output: String, exitCode: Int32) {
            guard let idx = log.indices.last else { return }
            log[idx].output = output
            log[idx].exitCode = exitCode
        }

        func cancel() {
            runningCancellation?.cancel()
            runningCancellation = nil
            state = .idle
        }

        private nonisolated static func parseSuccess(output: String, exitCode: Int32) -> Bool {
            guard exitCode == 0 else { return false }
            guard let data = output.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                return true
            }
            let isError = json["is_error"] as? Bool ?? false
            return !isError
        }

        private func scheduleDismiss() {
            dismissWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.state = .idle
            }
            dismissWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
        }
    }
}
