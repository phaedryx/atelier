// ABOUTME: Per-workstream debug log files for agent, run, and setup launches.
// ABOUTME: Writes JSON Lines entries to ~/Library/Caches/atelier/logs/<workstream-id>.log when detailedLogging is enabled.

import Foundation

struct LaunchLogEntry: Codable {
    struct ToolPaths: Codable {
        let claude: String?
        let tmux: String?
        let ffRun: String?
    }

    struct Settings: Codable {
        let tmuxMode: Bool
        let bypassPermissions: Bool
        let autoRenameBranch: Bool
        let allowOutsideWorktree: Bool
    }

    let timestamp: String
    let workstreamID: UUID
    let event: String
    let finalCommand: String
    let intermediateCommands: [String]
    let environmentVariables: [String: String]
    let workingDirectory: String
    let toolPaths: ToolPaths
    let settings: Settings
    let shell: String

    init(
        workstreamID: UUID,
        event: String,
        finalCommand: String,
        intermediateCommands: [String],
        environmentVariables: [String: String],
        workingDirectory: String,
        toolPaths: ToolPaths,
        settings: Settings,
        shell: String
    ) {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        timestamp = formatter.string(from: Date())
        self.workstreamID = workstreamID
        self.event = event
        self.finalCommand = finalCommand
        self.intermediateCommands = intermediateCommands
        self.environmentVariables = environmentVariables
        self.workingDirectory = workingDirectory
        self.toolPaths = toolPaths
        self.settings = settings
        self.shell = shell
    }
}

enum LaunchLogger {
    static var logsDirectoryURL: URL {
        AppConstants.cacheDirectory.appendingPathComponent("logs", isDirectory: true)
    }

    // `directory` and `defaults` are for tests and nothing else. Under XCTest
    // `logsDirectoryURL` is the `atelier-tests` cache every concurrent test host
    // on the machine shares, and the test host is the debug app, so its
    // `.standard` defaults are the developer's own debug settings. A test that
    // wiped either reached outside itself.

    static func logFileURL(for workstreamID: UUID, in directory: URL = logsDirectoryURL) -> URL {
        directory.appendingPathComponent("\(workstreamID.uuidString.lowercased()).log")
    }

    /// Append a log entry to the workstream's log file. No-op when detailedLogging is disabled.
    static func log(
        _ entry: LaunchLogEntry,
        in directory: URL = logsDirectoryURL,
        defaults: UserDefaults = .standard
    ) {
        guard defaults.bool(forKey: "atelier.detailedLogging") else { return }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(entry),
              var line = String(data: data, encoding: .utf8)
        else { return }
        line += "\n"

        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let fileURL = logFileURL(for: entry.workstreamID, in: directory)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            if let handle = try? FileHandle(forWritingTo: fileURL) {
                handle.seekToEndOfFile()
                handle.write(Data(line.utf8))
                handle.closeFile()
            }
        } else {
            try? Data(line.utf8).write(to: fileURL, options: .atomic)
        }
    }

    /// Delete the log file for a workstream. Called during archive cleanup.
    static func removeLog(for workstreamID: UUID, in directory: URL = logsDirectoryURL) {
        let fileURL = logFileURL(for: workstreamID, in: directory)
        try? FileManager.default.removeItem(at: fileURL)
    }
}
