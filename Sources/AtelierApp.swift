// ABOUTME: Main application entry point.
// ABOUTME: Initializes the ghostty terminal engine and presents the main window.

import os
import SwiftUI
import UserNotifications

private let logger = Logger(subsystem: "atelier", category: "app")

protocol NotificationAuthorizationRequesting {
    func requestAuthorization(
        options: UNAuthorizationOptions,
        completionHandler: @escaping @Sendable (Bool, (any Error)?) -> Void
    )
}

extension UNUserNotificationCenter: NotificationAuthorizationRequesting {}

/// What is left here is what still has a receiver outside `ContentView`: the
/// first two are `ProjectSidebar`'s and the last two are `TerminalContainerView`'s.
/// The twelve app-level names that used to sit beside them are `AppCommand` cases
/// now — see that type for why, and for what stays on `NotificationCenter`.
extension Notification.Name {
    static let openDirectory = Notification.Name("atelier.openDirectory")
    static let renameWorkstream = Notification.Name("atelier.renameWorkstream")
    static let switchByNumber = Notification.Name("atelier.switchByNumber") // object: Int (1-9)
    static let openExternalBrowser = Notification.Name("atelier.openExternalBrowser")
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    enum NotificationAuthorizationLogLevel {
        case info
        case warning
    }

    /// The one dictation controller. Lazy, so it is built by its first reader —
    /// the scene body or `applicationDidFinishLaunching`, both of which skip it
    /// under XCTest — and the XPC client is never made in a test run.
    lazy var dictationController = Whisper.DictationController(
        transcriber: Whisper.SpeechGatedTranscriber(inner: Whisper.XPCClient()),
        capture: Whisper.AudioCapture(),
        delivery: Whisper.SurfaceDelivery()
    )

    /// Held for the app's lifetime: the monitor has no removal, and its event
    /// closure is weak, so letting it go would silently end dictation.
    private var whisperKeyMonitor: WhisperKeyMonitor?

    func applicationDidFinishLaunching(_: Notification) {
        guard !isRunningXCTest() else { return }

        let center = UNUserNotificationCenter.current()
        center.delegate = self
        Self.requestNotificationAuthorization(using: center)

        // Contextual shortcuts via key monitor (avoids cluttering the menu bar).
        // Through `reportingSwallowed`, like every monitor that swallows a
        // key-down, so hold-to-speak sees the chord whichever runs first.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            WhisperKeyMonitor.reportingSwallowed(event) { event in
                guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                      KeyMonitorGate.current(for: event).mayIntercept,
                      let chars = event.charactersIgnoringModifiers
                else { return event }
                if let digit = chars.first?.wholeNumberValue, (1 ... 9).contains(digit) {
                    NotificationCenter.default.post(name: .switchByNumber, object: digit)
                    return nil
                }
                if chars == "l" {
                    NotificationCenter.default.post(name: .focusAddressBar, object: nil)
                    return nil
                }
                return event
            }
        }

        // Hold-to-speak, installed once, here. Its order relative to the
        // monitor above does not matter, and not because it consumes nothing:
        // a monitor that runs first and swallows a key-down hides it from the
        // others, so every Atelier monitor that swallows one reports it
        // through `WhisperKeyMonitor.reportingSwallowed`. The one event this
        // monitor consumes is an Esc cancelling a transcribing take, and other
        // UI does act on Esc — the editor's finder monitor closes on it, the
        // palette and sheets dismiss on it. So it consumes that Esc only when
        // `Whisper.EscapeGate` finds none of them up, which is decided from
        // window and visibility state, not from which monitor saw it first.
        let whisperKeyMonitor = WhisperKeyMonitor(handler: dictationController)
        whisperKeyMonitor.install()
        self.whisperKeyMonitor = whisperKeyMonitor
    }

    nonisolated static func handleNotificationAuthorizationResult(
        granted: Bool,
        error: (any Error)?,
        log: @escaping @Sendable (String, NotificationAuthorizationLogLevel) -> Void = { message, level in
            switch level {
            case .info:
                logger.info("\(message, privacy: .public)")
            case .warning:
                logger.warning("\(message, privacy: .public)")
            }
        }
    ) {
        if Thread.isMainThread {
            if let error {
                log("Notification permission error: \(error.localizedDescription)", .warning)
            } else if !granted {
                log("Notification permission denied by user", .info)
            }
            return
        }

        Task { @MainActor in
            if let error {
                log("Notification permission error: \(error.localizedDescription)", .warning)
            } else if !granted {
                log("Notification permission denied by user", .info)
            }
        }
    }

    nonisolated static func requestNotificationAuthorization(
        using center: NotificationAuthorizationRequesting,
        log: @escaping @Sendable (String, NotificationAuthorizationLogLevel) -> Void = { message, level in
            switch level {
            case .info:
                logger.info("\(message, privacy: .public)")
            case .warning:
                logger.warning("\(message, privacy: .public)")
            }
        }
    ) {
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            handleNotificationAuthorizationResult(granted: granted, error: error, log: log)
        }
    }

    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent _: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    /// A clicked notification brings Atelier forward, and — when the banner
    /// named a workstream — selects it. Only the blocked-agent notification
    /// carries a workstream; the terminal's bell notifications do not, and for
    /// those the activation is the whole response.
    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        // The conformance has to stay `nonisolated`, so the payload is decoded
        // here — `userInfo` is `[AnyHashable: Any]` and not `Sendable` — and
        // only the `UUID?` crosses onto the main actor. `completionHandler` is
        // not `Sendable` either, which is why it is called on this side rather
        // than at the end of the hop.
        let workstreamID = Workstream.PermissionNotifier.workstreamID(
            fromUserInfo: response.notification.request.content.userInfo
        )
        DispatchQueue.main.async {
            // Only the banners that name a workstream take the window forward.
            // Clicking one already activates Atelier the ordinary way, and the
            // terminal's bell notifications — which name nothing — keep exactly
            // the behaviour they had before this delegate method existed.
            guard Workstream.PermissionNotifier.handleClick(workstreamID: workstreamID) else { return }
            NSApp.activate(ignoringOtherApps: true)
        }
        completionHandler()
    }

    func applicationWillTerminate(_: Notification) {
        guard !isRunningXCTest() else { return }
        // Before the listener goes: an agent blocked on a permission this app is
        // no longer around to answer has to be handed back to Claude Code, not
        // left waiting out a hold nothing will service.
        MainActor.assumeIsolated {
            PermissionApprovalStore.shared.releaseEverything()
        }
        HookEventReceiver.shared.stop()
        // `ToolStatus.detect()` would do — but it spawns six probes including
        // `gh auth status`, which reaches the network, and this runs on the main
        // thread as the app is quitting. All that is wanted is one path lookup.
        let tmuxPath = CommandLineTools.path(for: "tmux")
        if let tmuxPath {
            TmuxSession.killAllSessions(tmuxPath: tmuxPath)
        }
        // `up --keep-project` servers outlive their processes deliberately, so
        // without this a quit mid-run leaves one per phase holding the
        // worktree's ports until its own deadline.
        if let composeBinary = ProcessCompose.Settings.resolveBinary() {
            ProcessCompose.PhaseExecutor.stopAllServers(binary: composeBinary)
        }
    }

    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        let confirmQuit = UserDefaults.standard.object(forKey: "atelier.confirmQuit") as? Bool ?? true
        guard confirmQuit else { return flushBoardsThenTerminate() }
        let projects = ProjectStore.load()
        let hasWorkstreams = projects.contains { !$0.workstreams.isEmpty }
        guard hasWorkstreams else { return flushBoardsThenTerminate() }
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return flushBoardsThenTerminate() }

        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Quit Atelier?", comment: "")
        alert.informativeText = NSLocalizedString("Active workstreams will be stopped.", comment: "")
        alert.alertStyle = .warning
        alert.addButton(withTitle: NSLocalizedString("Quit", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))

        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else {
                NSApp.reply(toApplicationShouldTerminate: false)
                return
            }
            Task { @MainActor in
                await WorkspaceActions.shared.surfaceCache?.flushWhiteboards()
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    /// Quits once every whiteboard has saved what its debounce was holding.
    ///
    /// A board saves a user's edits 800ms after they stop, so a quit inside
    /// that window lost them. The flush is bounded (`Whiteboard.Host.flushTimeout`),
    /// so a wedged page delays quitting by at most that and never blocks it.
    /// With no board open there is nothing to wait for, and the reply stays
    /// `.terminateNow`, exactly as before.
    private func flushBoardsThenTerminate() -> NSApplication.TerminateReply {
        guard let cache = WorkspaceActions.shared.surfaceCache, cache.hasWhiteboardHosts else {
            return .terminateNow
        }
        Task { @MainActor in
            await cache.flushWhiteboards()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@main
struct AtelierApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @AppStorage("atelier.editorTabActive") private var isEditorActive = false
    @AppStorage("atelier.editorFileDirty") private var isEditorDirty = false
    @State private var pendingURLDirectory: String?

    init() {
        guard !isRunningXCTest() else { return }

        UserDefaults.standard.set(200, forKey: "NSInitialToolTipDelay") // 200ms vs system ~700-1000ms

        // Before anything spawns: every child inherits this process's
        // environment, and `ATELIER_*` must come from Atelier's own state alone
        // — see `Workstream.Environment.inheritedAtelierNames`.
        for name in Workstream.Environment.inheritedAtelierNames(in: ProcessInfo.processInfo.environment) {
            unsetenv(name)
        }

        // Start the hook event receiver and wire it to the sidebar agent-state
        // tracker. `onEvent` is invoked on the main queue.
        HookEventReceiver.shared.onEvent = { projectDir, event in
            MainActor.assumeIsolated {
                // An event that arrived *is* proof the channel delivers — better
                // proof than a synthetic ping, and free. Recorded first so a row
                // never renders "No Signal" in the same pass that a real event
                // came in.
                HookChannelProbe.shared.noteTraffic()
                Workstream.AgentStateTracker.shared.handle(projectDir: projectDir, event: event)
            }
        }
        // The context meter's preferred source: Claude Code's own figures,
        // including the window size, which the transcript reader can only infer.
        // Not routed through `onEvent` — it reports no turn, touches no roster,
        // and must not clear a stall clock.
        HookEventReceiver.shared.onStatusLine = { projectDir, surfaceID, reading in
            MainActor.assumeIsolated {
                Workstream.AgentStateTracker.shared.handleStatusLine(
                    projectDir: projectDir,
                    surfaceID: surfaceID,
                    reading: reading
                )
            }
        }
        // The probe's own round trip: it sends a nonce out through the real
        // `atelier-hook` script and recognises it coming back in here.
        HookEventReceiver.shared.onPing = { nonce in
            MainActor.assumeIsolated {
                HookChannelProbe.shared.noteNonce(nonce)
            }
        }
        // A permission request is the one hook Atelier answers rather than
        // records, and the agent that sent it is stopped until it does. So the
        // handler's whole job is to find the owning workstream and hand the
        // request to the store — and to reply *immediately* in every case where
        // nobody here can decide.
        HookEventReceiver.shared.onPermissionRequest = { projectDir, request, respond in
            MainActor.assumeIsolated {
                // `workstreamLookup` is nil until ContentView installs it, and a
                // nil lookup has to mean "not ours", never "hold until one turns
                // up". This hook is registered in the user's global
                // settings.json, so during launch that would be every Claude
                // session on the machine, blocked on a window that has not
                // drawn yet.
                guard PermissionApprovalSettings.isEnabled,
                      let workstreamID = Workstream.AgentStateTracker.shared.workstreamLookup?(projectDir)
                else {
                    respond(nil)
                    return
                }
                PermissionApprovalStore.shared.enqueue(request, in: workstreamID, resolve: respond)
            }
        }
        MainActor.assumeIsolated {
            PermissionApprovalStore.shared.onAnswered = { workstreamID in
                Workstream.AgentStateTracker.shared.permissionAnswered(workstreamID: workstreamID)
            }
            // Prolonged silence is a question about the channel, not a verdict
            // on the agent. The probe debounces, so the sweep can ask freely.
            Workstream.AgentStateTracker.shared.onProlongedSilence = {
                HookChannelProbe.shared.verify()
            }
        }
        HookEventReceiver.shared.start()

        // Agent IPC listens only when the user has enabled it; SettingsView
        // calls apply() again whenever the switch moves.
        IPC.AgentSettings.apply()

        // Install atelier-hook into ~/.claude/settings.json so Claude Code
        // forwards events, and into ~/.cursor/hooks.json for a Cursor agent's
        // turn events when Cursor is on this machine.
        if let hookURL = Bundle.main.url(forResource: "atelier-hook", withExtension: nil, subdirectory: "Scripts")
            ?? Bundle.main.url(forResource: "atelier-hook", withExtension: nil)
        {
            HookInstaller.install(hookScriptPath: hookURL.path)
            HookInstaller.Cursor.installIfCursorIsPresent(hookScriptPath: hookURL.path)
        }

        // Verify the delivery path once the install above has had its say. This
        // is the moment a botched install, a stale port file, or hook entries a
        // different Atelier install rewrote is both most likely and most
        // fixable, so it runs regardless of the probe's usual debounce.
        //
        // Deferred rather than called inline: the listener has only just been
        // asked to start and has no port yet, and the script reads the port file
        // the listener writes when it binds.
        MainActor.assumeIsolated {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated {
                    HookChannelProbe.shared.verify(force: true)
                }
            }
        }

        // Earlier builds installed an OpenCode plugin into the user's global
        // plugin directory; it outlives Atelier unless we take it back out.
        OpencodePluginRemover.uninstall()

        guard ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == GHOSTTY_SUCCESS else {
            let alert = NSAlert()
            alert.messageText = NSLocalizedString("Atelier cannot start", comment: "")
            alert.informativeText = NSLocalizedString(
                "The terminal engine (Ghostty) failed to initialize. This may indicate a system compatibility issue.",
                comment: ""
            )
            alert.alertStyle = .critical
            alert.addButton(withTitle: NSLocalizedString("Quit", comment: ""))
            alert.runModal()
            exit(1)
        }
    }

    /// Resolve the directory from CLI arguments.
    /// Only returns a path when an explicit argument is provided.
    /// Returns nil if no argument, or the path doesn't exist or isn't a directory.
    private static var launchDirectory: String? {
        guard CommandLine.arguments.count > 1 else { return nil }

        let resolved = NSString(string: CommandLine.arguments[1]).expandingTildeInPath
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        return resolved
    }

    var body: some Scene {
        Window(AppConstants.appName, id: "main") {
            if isRunningXCTest() {
                EmptyView()
            } else {
                ContentView()
                    .environmentObject(appDelegate.dictationController)
                    .environment(\.whisperPrepareCapture) { [controller = appDelegate.dictationController] in
                        controller.prepareCaptureIfNeeded()
                    }
                    .onAppear {
                        if let dir = Self.launchDirectory {
                            DispatchQueue.main.async {
                                NotificationCenter.default.post(name: .openDirectory, object: dir)
                            }
                        }
                    }
                    .onOpenURL { url in
                        guard url.scheme == AppConstants.urlScheme else { return }
                        let path = url.path
                        guard !path.isEmpty else { return }
                        var isDir: ObjCBool = false
                        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return }
                        pendingURLDirectory = path
                    }
                    .alert(
                        Text("Open Directory"),
                        isPresented: Binding(
                            get: { pendingURLDirectory != nil },
                            set: {
                                if !$0 {
                                    pendingURLDirectory = nil
                                }
                            }
                        )
                    ) {
                        Button("Allow") {
                            if let path = pendingURLDirectory {
                                NotificationCenter.default.post(name: .openDirectory, object: path)
                            }
                            pendingURLDirectory = nil
                        }
                        Button("Cancel", role: .cancel) {
                            pendingURLDirectory = nil
                        }
                    } message: {
                        Text("An external application wants to open \(pendingURLDirectory ?? "") in \(AppConstants.appName).")
                    }
            }
        }
        .defaultSize(width: 1200, height: 800)
        .commands {
            // Remove the default Help menu so Cmd+Shift+/ doesn't open it
            CommandGroup(replacing: .help) {}

            // Feed the stock About panel our own credits.
            CommandGroup(replacing: .appInfo) {
                Button("About \(AppConstants.appName)") {
                    AboutPanel.show()
                }
            }

            CommandGroup(replacing: .newItem) {
                // Cmd+N: context-sensitive (add project if none selected, else add workstream)
                Button("New") {
                    NotificationCenter.default.post(name: .addNew, object: nil)
                }
                .keyboardShortcut("n", modifiers: .command)

                // Cmd+Shift+N: always add project
                Button("New Project") {
                    NotificationCenter.default.post(name: .addProject, object: nil)
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .saveItem) {
                if isEditorActive {
                    Button("Save") {
                        NotificationCenter.default.post(name: .saveEditor, object: nil)
                    }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!isEditorDirty)

                    Button("Save As...") {
                        NotificationCenter.default.post(name: .saveEditorAs, object: nil)
                    }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                }
            }
            // Cmd+,: toggle settings
            CommandGroup(after: .appSettings) {
                Button("Settings") {
                    AppCommandChannel.shared.send(.openSettings(pane: nil))
                }
                .keyboardShortcut(",", modifiers: .command)

                Button("Help") {
                    AppCommandChannel.shared.send(.openHelp)
                }
                .keyboardShortcut("/", modifiers: .command)
            }
            // View menu
            CommandGroup(after: .sidebar) {
                Button("Toggle Sidebar") {
                    AppCommandChannel.shared.send(.toggleSidebar)
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])

                Button("Command Palette…") {
                    AppCommandChannel.shared.send(.toggleCommandPalette)
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            }
            // Tabs
            CommandGroup(after: .toolbar) {
                Button("Info") {
                    NotificationCenter.default.post(name: .toggleInfo, object: nil)
                }
                .keyboardShortcut("i", modifiers: .command)

                Button("Coding Agent") {
                    NotificationCenter.default.post(name: .focusAgent, object: nil)
                }
                .keyboardShortcut(.return, modifiers: .command)

                Button("New Terminal Tab") {
                    NotificationCenter.default.post(name: .toggleTerminal, object: nil)
                }
                .keyboardShortcut("t", modifiers: .command)

                if isEditorActive {
                    Button("Find File") {
                        NotificationCenter.default.post(name: .toggleFileFinder, object: nil)
                    }
                    .keyboardShortcut("p", modifiers: .command)
                }

                Button("Start/Rerun") {
                    NotificationCenter.default.post(name: .rerunScript, object: nil)
                }
                .keyboardShortcut(.return, modifiers: [.command, .shift])

                Divider()

                Button("Next Tab") {
                    NotificationCenter.default.post(name: .nextTab, object: nil)
                }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])

                Button("Previous Tab") {
                    NotificationCenter.default.post(name: .prevTab, object: nil)
                }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])

                Button("Back to Project") {
                    AppCommandChannel.shared.send(.switchToProject)
                }
                .keyboardShortcut("0", modifiers: .command)

                Divider()

                Button("Next Workstream") {
                    AppCommandChannel.shared.send(.nextWorkstream)
                }
                .keyboardShortcut("]", modifiers: .command)

                Button("Previous Workstream") {
                    AppCommandChannel.shared.send(.prevWorkstream)
                }
                .keyboardShortcut("[", modifiers: .command)

                Button("Next Project") {
                    AppCommandChannel.shared.send(.nextProject)
                }
                .keyboardShortcut(.downArrow, modifiers: .command)

                Button("Previous Project") {
                    AppCommandChannel.shared.send(.prevProject)
                }
                .keyboardShortcut(.upArrow, modifiers: .command)

                Divider()

                Button("Open in External Browser") {
                    NotificationCenter.default.post(name: .openExternalBrowser, object: nil)
                }
                .keyboardShortcut("b", modifiers: [.command, .option])

                Button("Open in External Editor") {
                    AppCommandChannel.shared.send(.openExternalEditor)
                }
                // Asks LaunchServices directly — a few lookups, no child process
                // — because `AppEnvironment` belongs to `ContentView` and the menu
                // is built outside it. Disabled rather than hidden, the menu bar's
                // convention; every other editor affordance is omitted outright.
                .disabled(ExternalApp.detect(.editor).isEmpty)

                Button("Open in External Terminal") {
                    AppCommandChannel.shared.send(.openExternalTerminal)
                }
                .keyboardShortcut("t", modifiers: [.command, .option])

                Divider()

                Button("Rename Workstream") {
                    NotificationCenter.default.post(name: .renameWorkstream, object: nil)
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Button("Remove Workstream") {
                    AppCommandChannel.shared.send(.archiveWorkstream)
                }
                .keyboardShortcut("w", modifiers: [.command, .shift])
            }
        }
    }
}
