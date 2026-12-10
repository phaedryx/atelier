// ABOUTME: Installs and uninstalls atelier-hook commands in ~/.claude/settings.json and ~/.cursor/hooks.json.
// ABOUTME: Idempotent — detects our commands by "atelier-hook" and by which of the two
// ABOUTME: invocations (report or decide) they ask for, and touches only those commands,
// ABOUTME: never a whole entry a user has appended their own command into. A command
// ABOUTME: whose script is gone is replaced; one at another live path is left alone.

import Foundation
import os

private let logger = Logger(subsystem: "atelier", category: "hook-installer")

enum HookInstaller {
    /// How `atelier-hook` is invoked for one event.
    ///
    /// The mode is chosen by the registered command rather than by the script
    /// sniffing `hook_event_name` out of its own stdin: the payload is the
    /// harness's JSON, its formatting is not ours to depend on, and a `sh`
    /// script has no parser for it. A flag settles it before the script reads a
    /// byte.
    enum Kind: Equatable {
        /// Post the event and exit. Every event but one.
        case report
        /// Post the event and *wait*, then print whatever decision comes back.
        /// The agent is stopped for the duration.
        case decide

        var argument: String? {
            switch self {
            case .report: nil
            case .decide: "--permission"
            }
        }

        /// The entry's `timeout`, in seconds — how long Claude Code lets the
        /// script run before killing it.
        ///
        /// A reporting hook keeps the 5s it always had: it posts with
        /// `curl --max-time 1` and exits. A deciding hook has to outlast both
        /// the longest hold the app will take and the script's own
        /// `--max-time`, or Claude Code kills it mid-wait and an answer the
        /// user is halfway through giving is thrown away.
        var timeout: Int {
            switch self {
            case .report: 5
            case .decide: Int(PermissionApprovalSettings.maximumHold) + 60
            }
        }
    }

    /// Hook event types that atelier-hook should be registered for.
    ///
    /// The session and compaction events are here because the roster is
    /// otherwise only ever *inferred* to be over. `SessionEnd` is the one
    /// report that an agent is actually gone; without it a killed session
    /// leaves its runs on screen until the stall sweep downgrades them to
    /// yellow, which says "wedged" about something that simply exited.
    ///
    /// `PermissionRequest` is registered whether or not in-app approval is
    /// turned on. With it off the app answers "no decision" the instant the
    /// request arrives — no hold, no behaviour change — and the payload still
    /// tells the tracker *which tool* is being asked about, which the
    /// `Notification` message can only be string-matched for. Installing and
    /// uninstalling the entry as the setting is toggled would churn a file
    /// shared with every other Claude session on the machine to buy nothing.
    ///
    /// `PostToolUseFailure` and `StopFailure` fire *instead of* `PostToolUse`
    /// and `Stop` — a tool that failed, a turn an API error ended. Without them
    /// the tool bracket stayed open and the row read Working, then Stalled, for
    /// an agent sitting at its prompt.
    private static let hookEvents: [(name: String, kind: Kind)] = [
        ("PreToolUse", .report),
        ("PostToolUse", .report),
        ("PostToolUseFailure", .report),
        ("Stop", .report),
        ("StopFailure", .report),
        ("SubagentStart", .report),
        ("SubagentStop", .report),
        ("UserPromptSubmit", .report),
        ("Notification", .report),
        ("SessionStart", .report),
        ("SessionEnd", .report),
        ("PreCompact", .report),
        ("PostCompact", .report),
        ("PermissionRequest", .decide),
    ]

    /// Path to the Claude Code user settings file.
    ///
    /// Injectable so the merge logic can be tested against a scratch file
    /// rather than the developer's real settings, the way
    /// `OpencodePluginRemover.uninstall(at:)` already is.
    static var settingsPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/settings.json").path
    }

    // MARK: - Install

    /// Reads `~/.claude/settings.json`, merges atelier-hook entries for all event types, and writes back atomically.
    /// - Parameter hookScriptPath: Absolute path to the `atelier-hook` script bundled in the app.
    static func install(hookScriptPath: String, at requestedPath: String = settingsPath) {
        let fm = FileManager.default
        let path = resolvingLink(requestedPath)

        // The directory has to exist before the lock file can, and the lock has
        // to be held across the whole read → merge → write below.
        do {
            try fm.createDirectory(
                atPath: (path as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true
            )
        } catch {
            logger.error("Cannot create the settings directory: \(error.localizedDescription, privacy: .public)")
            return
        }

        withSettingsLock(at: path) {
            merge(hookScriptPath: hookScriptPath, at: path, fm: fm)
        }
    }

    private static func merge(hookScriptPath: String, at path: String, fm: FileManager) {
        // Read existing settings (or start fresh)
        var settings: [String: Any] = [:]
        if fm.fileExists(atPath: path) {
            guard let data = fm.contents(atPath: path) else {
                logger.warning("Could not read settings.json")
                return
            }
            guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                logger.warning("settings.json is not valid JSON — will not overwrite")
                return
            }
            settings = parsed
        }
        let original = settings

        // Get or create the hooks dictionary
        var hooks = settings["hooks"] as? [String: Any] ?? [:]

        let quotedPath = hookScriptPath.contains(" ") ? "\"\(hookScriptPath)\"" : hookScriptPath

        for (eventName, kind) in hookEvents {
            var eventEntries = entries(in: hooks[eventName])

            // An atelier-hook command of the *wrong* kind for this event was left
            // by a build that invoked the script differently here — a plain
            // command under PermissionRequest, from before this hook could answer
            // anything. Leaving it in place means Claude Code runs the hook
            // twice, and the extra run is the one that returns no decision, so
            // it is replaced rather than added beside.
            //
            // Only the wrong-kind *command* comes out of an entry's `hooks`
            // array, never the whole entry: Claude Code's settings UI and docs
            // both point a user at appending their own command into the same
            // entry we created, and dropping the entry would take that command
            // down with it. The entry itself goes only when removing ours
            // leaves it with nothing left to run.
            //
            // A command whose script is gone goes the same way, and by the
            // same rule — out of its entry, never the entry. The first install
            // may have come from a mounted DMG or a worktree's debug build
            // that has since been cleaned, and an entry still pointing there
            // makes every Claude Code session on the machine run a missing
            // command for every event. This build's own path is exempt: it is
            // the one about to be written, whether or not it exists yet.
            //
            // A *live* path stays out of the comparison. An entry pointing at
            // another copy of Atelier that is still on disk is that copy's to
            // manage, and rewriting it here would have two installs fighting
            // over the file.
            eventEntries = eventEntries.compactMap { entry in
                removingAtelierHooks(from: entry) { hookKind, hook in
                    hookKind != kind || isDead(hook, besides: hookScriptPath)
                }.entry
            }

            let alreadyInstalled = eventEntries.contains { entry in
                kinds(in: entry).contains(kind)
            }

            if !alreadyInstalled {
                let command = [quotedPath, kind.argument].compactMap(\.self).joined(separator: " ")
                eventEntries.append([
                    "matcher": "",
                    "hooks": [
                        ["type": "command", "command": command, "timeout": kind.timeout] as [String: Any],
                    ],
                ] as [String: Any])
            }

            hooks[eventName] = eventEntries
        }

        settings["hooks"] = hooks

        // Compared as parsed values, not bytes: this runs on every launch, and
        // a file that already says what we would write is left exactly as it
        // is — its formatting, key order and escaping are the user's.
        guard !NSDictionary(dictionary: settings).isEqual(to: original) else { return }

        if writeJSON(settings, to: path) {
            logger.info("Installed atelier-hook in settings.json for \(hookEvents.count) event types")
        }
    }

    // MARK: - Uninstall

    /// Removes all atelier-hook entries from `~/.claude/settings.json`, preserving everything else.
    static func uninstall(at requestedPath: String = settingsPath) {
        let path = resolvingLink(requestedPath)
        withSettingsLock(at: path) {
            removeEntries(at: path)
        }
    }

    private static func removeEntries(at path: String) {
        let fm = FileManager.default

        guard fm.fileExists(atPath: path),
              let data = fm.contents(atPath: path),
              var settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }

        guard var hooks = settings["hooks"] as? [String: Any] else { return }

        var modified = false
        for (eventName, _) in hookEvents {
            let eventEntries = entries(in: hooks[eventName])
            guard !eventEntries.isEmpty else { continue }

            // Removes our commands from inside each entry's `hooks` array
            // rather than dropping entries that contain one: a user who
            // appended their own command into the same entry we created must
            // keep it. An entry is dropped only when that leaves it with
            // nothing left to run.
            var eventChanged = false
            var filtered: [[String: Any]] = []
            for entry in eventEntries {
                let (updated, changed) = removingAtelierHooks(from: entry) { _, _ in true }
                if changed {
                    eventChanged = true
                }
                if let updated {
                    filtered.append(updated)
                }
            }

            if eventChanged {
                modified = true
                if filtered.isEmpty {
                    hooks.removeValue(forKey: eventName)
                } else {
                    hooks[eventName] = filtered
                }
            }
        }

        guard modified else { return }

        settings["hooks"] = hooks.isEmpty ? nil : hooks

        if writeJSON(settings, to: path) {
            logger.info("Uninstalled atelier-hook from settings.json")
        }
    }

    // MARK: - Writing

    /// Where a write to `path` should land: the file a symlink points at, or
    /// `path` itself.
    ///
    /// Both files are commonly symlinks into a dotfiles repository, and an
    /// atomic write *replaces* what is at the path — the link, not its
    /// target — so writing through the link unresolved forked the user's
    /// config away from the repo it lives in, with the new file's default mode.
    /// Resolved before the lock is taken too, so every writer locks beside the
    /// same file.
    ///
    /// `resolvingSymlinksInPath` returns a link whose target does not exist
    /// yet — a dotfiles checkout not made — unchanged, and writing there would
    /// replace the link, so a link the resolution left in place is followed by
    /// hand, one hop, relative to its own directory.
    static func resolvingLink(_ path: String) -> String {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: resolved) else {
            return resolved
        }
        let directory = (resolved as NSString).deletingLastPathComponent
        let target = destination.hasPrefix("/") ? destination : (directory as NSString).appendingPathComponent(destination)
        return (target as NSString).standardizingPath
    }

    /// Serializes `object` and writes it atomically to `path`, which the caller
    /// has already passed through `resolvingLink`, keeping the file's existing
    /// permissions. Returns whether the write happened; failures are logged.
    ///
    /// `.withoutEscapingSlashes` because `JSONSerialization` otherwise writes
    /// every `/` in the user's file as `\/` the first time it is touched.
    @discardableResult
    static func writeJSON(_ object: [String: Any], to path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        guard let data = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else {
            logger.error("Failed to serialize \(name, privacy: .public)")
            return false
        }
        let permissions = (try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions]
        do {
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            logger.error("Failed to write \(name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
        if let permissions {
            try? FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: path)
        }
        return true
    }

    // MARK: - Shapes

    /// The invocation kind a single hook object registers, or nil if it is not
    /// ours — the one place that sniffs a command for "atelier-hook".
    private static func hookKind(of hook: [String: Any]) -> Kind? {
        guard let command = hook["command"] as? String, command.contains("atelier-hook") else { return nil }
        return command.contains("--permission") ? .decide : .report
    }

    /// Which of our invocation kinds an entry registers, if any. Empty for a
    /// foreign entry, which is what keeps someone else's hooks out of every
    /// decision this file makes.
    private static func kinds(in entry: [String: Any]) -> [Kind] {
        guard let entryHooks = entry["hooks"] as? [[String: Any]] else { return [] }
        return entryHooks.compactMap(hookKind(of:))
    }

    /// Removes our own hook objects from one entry's `hooks` array — never the
    /// whole entry — keeping any command `shouldRemove` doesn't accept: a
    /// user's own, or one of ours whose kind `shouldRemove` rejects. Returns
    /// the updated entry, or nil when removing left no hooks behind, since an
    /// entry with nothing to run has nothing worth keeping. `changed` is false
    /// when nothing in this entry matched, so a caller can tell "unchanged"
    /// apart from "changed to something empty".
    private static func removingAtelierHooks(
        from entry: [String: Any],
        where shouldRemove: (Kind, [String: Any]) -> Bool
    ) -> (entry: [String: Any]?, changed: Bool) {
        guard let entryHooks = entry["hooks"] as? [[String: Any]] else { return (entry, false) }

        let kept = entryHooks.filter { hook in
            guard let kind = hookKind(of: hook) else { return true }
            return !shouldRemove(kind, hook)
        }

        guard kept.count != entryHooks.count else { return (entry, false) }
        guard !kept.isEmpty else { return (nil, true) }

        var updated = entry
        updated["hooks"] = kept
        return (updated, true)
    }

    /// Whether a hook object of ours runs a script that is no longer on disk,
    /// and is not at `ownPath` — the path the caller is about to install, which
    /// is never dead to itself.
    private static func isDead(_ hook: [String: Any], besides ownPath: String) -> Bool {
        guard let command = hook["command"] as? String, scriptPath(in: command) != ownPath else { return false }
        return !Cursor.scriptExists(in: hook)
    }

    /// The script a command runs: its first word, or its first quoted span —
    /// the two forms both installers write.
    static func scriptPath(in command: String) -> String {
        let path: Substring = if command.hasPrefix("\"") {
            command.dropFirst().prefix { $0 != "\"" }
        } else {
            command.prefix { $0 != " " }
        }
        return String(path)
    }

    /// One event's entries, tolerating the bare object Claude Code also accepts
    /// where the schema shows an array.
    ///
    /// `as? [[String: Any]] ?? []` returned nil for a hand-written single object,
    /// and the `?? []` then *replaced* it — so installing hooks silently deleted
    /// the user's own entry for that event.
    private static func entries(in value: Any?) -> [[String: Any]] {
        if let array = value as? [[String: Any]] {
            return array
        }
        if let single = value as? [String: Any] {
            return [single]
        }
        return []
    }

    // MARK: - Locking

    /// Serializes the whole read → merge → write against another Atelier.
    ///
    /// Debug and release builds are designed to run side by side
    /// (`AppConstants.appID`) and both install hooks on launch. `.atomic` makes
    /// the single write atomic; it does nothing about the sequence around it, so
    /// two launches could each read the same settings and each write back a merge
    /// missing the other's.
    ///
    /// The lock is a sidecar, not settings.json itself: an atomic write replaces
    /// that file's inode and `flock` is held against an inode, so two processes
    /// locking "settings.json" could end up holding two different files.
    ///
    /// Non-blocking with a bounded retry, because this runs on the main thread at
    /// launch. Failing to take it means skipping this launch's install — the next
    /// one retries, and a lost update to the user's settings.json does not undo.
    private static func withSettingsLock(at path: String, _ body: () -> Void) {
        let lockPath = path + ".atelier.lock"
        let descriptor = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            logger.error("Cannot open the hook settings lock at \(lockPath, privacy: .public)")
            return
        }
        defer { close(descriptor) }

        var attempts = 0
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            attempts += 1
            guard attempts < 50 else {
                logger.error("Another Atelier is holding the hook settings lock; skipping")
                return
            }
            usleep(20_000)
        }
        defer { flock(descriptor, LOCK_UN) }

        body()
    }
}

extension HookInstaller {
    /// The Cursor CLI half: `stop` and `beforeSubmitPrompt` in
    /// `~/.cursor/hooks.json`, so a Cursor agent `open_agent_tab` started has a
    /// turn state like a Claude one.
    ///
    /// **Global, because nothing narrower is read.** A `--plugin-dir` can carry
    /// hooks, but Cursor's TUI only fires these two when a *user or project*
    /// hooks file declares them, and the user file's path is hard-coded with no
    /// environment override. The project file would be the worktree, which is
    /// the user's checkout. So this is the `~/.claude/settings.json` decision
    /// again: merge one entry per event, touch nothing else.
    ///
    /// The command carries `--cursor`, which makes `atelier-hook` exit at once
    /// when `ATELIER_SURFACE_ID` is unset — every Cursor session on the machine
    /// runs this entry, and only Atelier's own surfaces have anything to report.
    /// It prints nothing either way, which is what `beforeSubmitPrompt` takes
    /// as "continue".
    enum Cursor {
        static let events = ["stop", "beforeSubmitPrompt"]
        static let argument = "--cursor"

        static var hooksPath: String {
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".cursor/hooks.json").path
        }

        /// Installs only when `~/.cursor` already exists, so a machine that has
        /// never run Cursor does not grow a directory for it.
        static func installIfCursorIsPresent(hookScriptPath: String) {
            let directory = (hooksPath as NSString).deletingLastPathComponent
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory),
                  isDirectory.boolValue else { return }
            install(hookScriptPath: hookScriptPath)
            // The same machine-wide decision for the same reason: a spawned
            // Cursor peer must not stop on an approval nobody sees.
            IPC.CursorPermissions.install()
        }

        /// Who owns an Atelier entry already in the file:
        ///
        /// - one whose script no longer exists is replaced by any build — a
        ///   cleaned worktree's debug build would otherwise break every Cursor
        ///   session on the machine;
        /// - one at another path that does exist is replaced only when
        ///   `reclaimsLiveEntries`, which is the release build. **Release wins.**
        ///   Path-blind (the Claude half's rule) lets a debug build installed
        ///   first keep the global file; path-greedy has debug and release
        ///   fighting over it, the last launched winning. Only the release app
        ///   is always there to point at.
        ///
        /// Several Atelier entries collapse to this one; anything else is never
        /// touched.
        static func install(
            hookScriptPath: String,
            at requestedPath: String = hooksPath,
            reclaimsLiveEntries: Bool = AppConstants.appID == "atelier"
        ) {
            let path = resolvingLink(requestedPath)
            do {
                try FileManager.default.createDirectory(
                    atPath: (path as NSString).deletingLastPathComponent,
                    withIntermediateDirectories: true
                )
            } catch {
                logger.error("Cannot create the Cursor hooks directory: \(error.localizedDescription, privacy: .public)")
                return
            }
            withSettingsLock(at: path) {
                guard var file = read(at: path) else { return }
                var hooks = file["hooks"] as? [String: Any] ?? [:]
                let quotedPath = hookScriptPath.contains(" ") ? "\"\(hookScriptPath)\"" : hookScriptPath
                var changed = false
                let command = "\(quotedPath) \(argument)"
                for event in events {
                    let eventEntries = entries(in: hooks[event])
                    let ours = eventEntries.filter(isOurs)
                    // A live entry this build may not displace stands, alone.
                    if !reclaimsLiveEntries,
                       let standing = ours.first(where: { scriptExists(in: $0) && !isCommand(command, $0) })
                    {
                        let updated = eventEntries.filter { !isOurs($0) || isSameEntry($0, standing) }
                        if updated.count != eventEntries.count {
                            hooks[event] = updated
                            changed = true
                        }
                        continue
                    }
                    if ours.count == 1, isCommand(command, ours[0]) {
                        continue
                    }
                    hooks[event] = eventEntries.filter { !isOurs($0) } + [["command": command]]
                    changed = true
                }
                guard changed else { return }
                file["version"] = file["version"] ?? 1
                file["hooks"] = hooks
                write(file, to: path)
            }
        }

        /// Removes our entries from `~/.cursor/hooks.json`, keeping everything else.
        static func uninstall(at requestedPath: String = hooksPath) {
            let path = resolvingLink(requestedPath)
            guard FileManager.default.fileExists(atPath: path) else { return }
            withSettingsLock(at: path) {
                guard var file = read(at: path), var hooks = file["hooks"] as? [String: Any] else { return }
                var changed = false
                for event in events {
                    let eventEntries = entries(in: hooks[event])
                    let kept = eventEntries.filter { !isOurs($0) }
                    guard kept.count != eventEntries.count else { continue }
                    changed = true
                    hooks[event] = kept.isEmpty ? nil : kept
                }
                guard changed else { return }
                file["hooks"] = hooks
                write(file, to: path)
            }
        }

        private static func isOurs(_ entry: [String: Any]) -> Bool {
            (entry["command"] as? String)?.contains("atelier-hook") == true
        }

        private static func isCommand(_ command: String, _ entry: [String: Any]) -> Bool {
            entry["command"] as? String == command
        }

        private static func isSameEntry(_ lhs: [String: Any], _ rhs: [String: Any]) -> Bool {
            NSDictionary(dictionary: lhs).isEqual(to: rhs)
        }

        /// Whether the script an entry runs is still on disk. Reads `command`,
        /// so it takes a Cursor entry or a Claude hook object alike.
        ///
        /// Only an absolute path can be checked. `bash /x/atelier-hook`,
        /// `~/bin/atelier-hook` and `$HOME/...` need a shell to resolve, so
        /// they count as present: calling them dead deleted a working,
        /// hand-written command from a file every session shares.
        static func scriptExists(in entry: [String: Any]) -> Bool {
            guard let command = entry["command"] as? String else { return false }
            let path = scriptPath(in: command)
            guard path.hasPrefix("/") else { return true }
            return FileManager.default.fileExists(atPath: path)
        }

        /// The file's contents, `[:]` when it does not exist, or nil when it
        /// exists and cannot be read as a JSON object — which is never
        /// overwritten.
        private static func read(at path: String) -> [String: Any]? {
            let fm = FileManager.default
            guard fm.fileExists(atPath: path) else { return [:] }
            guard let data = fm.contents(atPath: path),
                  let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                logger.warning("~/.cursor/hooks.json is not valid JSON — will not overwrite")
                return nil
            }
            return parsed
        }

        private static func write(_ file: [String: Any], to path: String) {
            if writeJSON(file, to: path) {
                logger.info("Updated atelier-hook entries in ~/.cursor/hooks.json")
            }
        }
    }
}
