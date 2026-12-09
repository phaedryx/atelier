// ABOUTME: The on/off switches for agent IPC, and the one place that starts or stops the listener.
// ABOUTME: Both default off: cross-agent messaging is opt-in, and terminal injection is a second opt-in.

import Foundation

extension IPC {
    /// Reads the agent-IPC settings and keeps `IPC.Server` in step with them.
    ///
    /// A config-approval fingerprint deliberately isn't involved. That API hashed the
    /// process-compose files a repository ships, and the `AGENTS.md` invariant it
    /// backs is about *repository-provided commands*. Turning on IPC is neither, so
    /// it gets its own switch and its own warning copy rather than a fabricated
    /// config to approve.
    enum AgentSettings {
        static let enabledKey = "atelier.agentIPC"
        static let nudgeKey = "atelier.agentIPCNudge"

        /// Whether agents may see and message each other at all. Off unless the
        /// user turns it on.
        static var isEnabled: Bool {
            isEnabled(in: .standard)
        }

        /// Whether Atelier may type an arrival notice into an idle agent's
        /// terminal. Messaging on its own is inert; this is the capability with
        /// teeth, so it is separately switchable and useless without the first.
        static var nudgeEnabled: Bool {
            nudgeEnabled(in: .standard)
        }

        /// The `in:` forms exist for tests. The test host is the debug app, so
        /// `.standard` there is the developer's own settings, shared by every
        /// concurrent test host; a test passes a `UserDefaults(suiteName:)`.
        static func isEnabled(in defaults: UserDefaults) -> Bool {
            defaults.bool(forKey: enabledKey)
        }

        static func nudgeEnabled(in defaults: UserDefaults) -> Bool {
            isEnabled(in: defaults) && defaults.bool(forKey: nudgeKey)
        }

        /// Brings the listener in line with the setting. Stopping removes
        /// `ipc.json`, so a helper launched afterwards reports that IPC is off
        /// rather than dialling a stale port.
        static func apply(server: Server = .shared, defaults: UserDefaults = .standard) {
            if isEnabled(in: defaults) {
                server.start()
            } else {
                server.stop()
            }
        }
    }
}
