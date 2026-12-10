// ABOUTME: Shared run-state types for atelier-run and the app-side port monitor.
// ABOUTME: Encodes detected localhost ports, selection rules, and state-file persistence.

import Darwin
import Foundation

/// The state of a running dev server: what ports it opened, which one was
/// selected, and how that is persisted for `atelier-run`.
///
/// Declared here rather than in a file of its own because `AtelierRun`
/// compiles only AppConstants.swift, FilePersistence.swift, and this file
/// (`project.yml:179-181`).
enum RunState {}

extension RunState {
    enum Status: String, Codable {
        case starting
        case running
        case stopped
        case crashed
    }
}

extension RunState {
    /// `Equatable` so `atelier-run` can write only when something moved. It
    /// scans once a second for the whole life of a run, and comparing the
    /// snapshot is what keeps that from being a file write per second — and from
    /// waking the app's FSEvents watcher for a poll that changed nothing.
    struct Snapshot: Codable, Equatable {
        let pid: Int32
        let status: Status
        let detectedPorts: [Int]
        let selectedPort: Int?
        let startedAt: Date
        /// The port-shaped variables this run was started with (`portValues`),
        /// so a re-resolution while it is live keeps each name on the number
        /// the running stack actually has — see `ProcessCompose.PortPlan.resolve`.
        /// Optional because a snapshot from an older `atelier-run` lacks it.
        var environmentPorts: [String: Int]?
    }
}

extension RunState {
    /// The variables in `environment` that could be a port: an uppercase
    /// identifier whose value is a whole number in the unprivileged range.
    ///
    /// `atelier-run` cannot tell which variables `ports.yaml` declared — it
    /// compiles three model files and no config parser — so it records every
    /// port-shaped one and the app looks up only the names it declared. The
    /// filter is what keeps the rest of the environment, which carries far more
    /// than ports, out of a cache file.
    static func portValues(in environment: [String: String]) -> [String: Int] {
        environment.reduce(into: [:]) { ports, entry in
            guard let first = entry.key.unicodeScalars.first,
                  first == "_" || ("A" ... "Z").contains(first),
                  entry.key.unicodeScalars.allSatisfy({ $0 == "_" || ("A" ... "Z").contains($0) || ("0" ... "9").contains($0) }),
                  let port = Int(entry.value), (1024 ... 65535).contains(port)
            else { return }
            ports[entry.key] = port
        }
    }
}

extension RunState {
    struct PortSelection {
        let detectedPorts: [Int]
        let selectedPort: Int?
    }
}

extension RunState {
    struct PortSelectionTracker {
        let expectedPort: Int?
        private var lastCandidate: Int?
        private var candidateMatches = 0
        private(set) var selectedPort: Int?

        init(expectedPort: Int?) {
            self.expectedPort = expectedPort
        }

        mutating func update(listeningPorts: Set<Int>) -> PortSelection {
            let currentPorts = Set(listeningPorts.filter { $0 > 0 })

            if let selectedPort, !currentPorts.contains(selectedPort) {
                self.selectedPort = nil
            }

            let candidate = candidatePort(currentPorts: currentPorts)

            if selectedPort == nil,
               let candidate
            {
                if candidate == lastCandidate {
                    candidateMatches += 1
                } else {
                    lastCandidate = candidate
                    candidateMatches = 1
                }
                if candidateMatches >= 2 {
                    selectedPort = candidate
                }
            } else if selectedPort == nil {
                lastCandidate = nil
                candidateMatches = 0
            }

            return PortSelection(
                detectedPorts: orderedPorts(currentPorts, preferredPort: selectedPort ?? candidate),
                selectedPort: selectedPort
            )
        }

        private func candidatePort(currentPorts: Set<Int>) -> Int? {
            if currentPorts.count == 1, let onlyPort = currentPorts.first {
                return onlyPort
            }
            if currentPorts.count > 1,
               let expectedPort,
               currentPorts.contains(expectedPort)
            {
                return expectedPort
            }
            return nil
        }

        private func orderedPorts(_ currentPorts: Set<Int>, preferredPort: Int?) -> [Int] {
            let sortedPorts = currentPorts.sorted()
            guard let preferredPort,
                  currentPorts.contains(preferredPort),
                  currentPorts.count > 1
            else {
                return sortedPorts
            }

            return [preferredPort] + sortedPorts.filter { $0 != preferredPort }
        }
    }
}

extension RunState {
    enum Store {
        static var directoryURL: URL {
            AppConstants.cacheDirectory.appendingPathComponent("run-state", isDirectory: true)
        }

        static func fileURL(for workstreamID: UUID) -> URL {
            directoryURL.appendingPathComponent("\(workstreamID.uuidString.lowercased()).json")
        }

        static func load(for workstreamID: UUID) -> Snapshot? {
            load(from: fileURL(for: workstreamID))
        }

        static func loadValidated(for workstreamID: UUID) -> Snapshot? {
            guard let state = load(for: workstreamID),
                  isProcessRunning(pid: state.pid)
            else {
                return nil
            }
            return state
        }

        static func load(from url: URL) -> Snapshot? {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? decoder.decode(Snapshot.self, from: data)
        }

        static func write(_ state: Snapshot, for workstreamID: UUID) throws {
            let data = try encoder.encode(state)
            try FilePersistence.writeAtomically(data, to: fileURL(for: workstreamID))
        }

        static func remove(for workstreamID: UUID) {
            try? FileManager.default.removeItem(at: fileURL(for: workstreamID))
        }

        /// Removes the snapshot only when it still belongs to `pid`.
        ///
        /// For `atelier-run`'s monitor, which removes the file when its command
        /// exits. A Restart launches the next run before the old monitor's
        /// 0.5s poll notices the old command is gone, so the file may already
        /// hold the *new* run's snapshot by then — and an unconditional remove
        /// deleted a live run's state. A file that cannot be read is left too:
        /// it is not provably this run's. The read-then-remove is not atomic,
        /// but the window is a single file read against a write that happens at
        /// most once a second.
        static func remove(for workstreamID: UUID, ifOwnedBy pid: Int32) {
            guard load(for: workstreamID)?.pid == pid else { return }
            remove(for: workstreamID)
        }

        static func isProcessRunning(pid: Int32) -> Bool {
            guard pid > 0 else { return false }
            if kill(pid, 0) == 0 {
                return true
            }
            return errno == EPERM
        }

        private static let encoder: JSONEncoder = {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            return encoder
        }()

        private static let decoder: JSONDecoder = {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return decoder
        }()
    }
}
