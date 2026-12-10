// ABOUTME: Turns declared port names into the numbers one worktree receives.
// ABOUTME: Fixed ports are reserved first so an assigned port can never take one.

import Foundation

extension ProcessCompose {
    struct PortPlan: Equatable {
        /// Variable name to port number, ready to export.
        let values: [String: String]
        /// The port the embedded browser should open, if one was declared.
        let browserPort: Int?
        /// Whether `browserPort` came from a `fixed:` entry rather than
        /// `assigned:`. A fixed port exists for values registered off the
        /// machine and can never appear in `Port.Detector.detectedPorts`, which
        /// only ever reflects `atelier-run`'s scan of the launched command's own
        /// child-process tree — see `Port.isWaitingForServer`.
        let browserPortIsFixed: Bool

        init(values: [String: String], browserPort: Int?, browserPortIsFixed: Bool = false) {
            self.values = values
            self.browserPort = browserPort
            self.browserPortIsFixed = browserPortIsFixed
        }

        static let empty = ProcessCompose.PortPlan(values: [:], browserPort: nil)

        /// Resolve a declaration into numbers for one worktree.
        ///
        /// Fixed ports are claimed before anything is assigned, so a hash landing on
        /// a pinned number moves rather than colliding. Assigned ports start from
        /// the salted hash — stable per worktree and per name, which is what keeps a
        /// bookmark or an OAuth redirect valid between runs — and walk forward past
        /// anything already claimed or already bound.
        ///
        /// The bound check is a snapshot: it cannot reserve the port, so it avoids
        /// the common collision rather than every race.
        ///
        /// **While the workstream's own run is live, each name keeps the value
        /// the run was started with** (`livePorts`, from
        /// `RunState.Snapshot.environmentPorts`). The plan is re-resolved on
        /// every workspace visit and every `PhaseEnvironment.variables` call,
        /// usually while the stack it was resolved *for* is up — so the probe
        /// met the workstream's own server on its own port, read it as taken,
        /// and walked on: `WEB_PORT` then named port+1 for the browser, every
        /// new tab and every check, with the real server still on port.
        ///
        /// Per name, not per listener. An earlier version treated every port
        /// the run was *detected* on as free for every name, which handed a
        /// port the stack held for something else — an HMR socket, a sidecar —
        /// to whichever name hashed onto it. A name the run was not started
        /// with resolves as usual, and a live value now claimed by a `fixed:`
        /// entry is not reused. No default, for the reason
        /// `PhaseEnvironment.variables` takes `slot:` without one: a new caller
        /// must not leave it out by accident.
        ///
        /// The plan stays stateless on purpose: the live values exist exactly
        /// as long as the run does, in the snapshot `atelier-run` already
        /// keeps. The one piece of allocation state is `ATELIER_SLOT`
        /// (`Workstream.Slot`).
        static func resolve(
            _ config: ProcessCompose.PortsConfig,
            workingDirectory: String,
            isFree: (Int) -> Bool = Port.Allocator.isPortFree,
            livePorts: [String: Int]
        ) -> ProcessCompose.PortPlan {
            var values: [String: String] = [:]
            var claimed: Set<Int> = []
            var browserPort: Int?
            var browserPortIsFixed = false

            for entry in config.entries {
                guard case let .fixed(port) = entry.kind else { continue }
                claimed.insert(port)
                values[entry.name] = "\(port)"
                if entry.isBrowser {
                    browserPort = port
                    browserPortIsFixed = true
                }
            }

            for entry in config.entries {
                guard entry.kind == .assigned else { continue }
                let port = if let live = livePorts[entry.name], !claimed.contains(live) {
                    live
                } else {
                    Port.Allocator.availablePort(
                        for: workingDirectory,
                        salt: entry.name,
                        claimed: claimed,
                        isFree: isFree
                    )
                }
                claimed.insert(port)
                values[entry.name] = "\(port)"
                if entry.isBrowser {
                    browserPort = port
                }
            }

            return ProcessCompose.PortPlan(values: values, browserPort: browserPort, browserPortIsFixed: browserPortIsFixed)
        }
    }
}
