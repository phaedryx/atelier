// ABOUTME: Workspace view with dynamic tabs for agent, terminals, and browsers.
// ABOUTME: Info and Agent are always present; every other tab closes and reopens on demand.

import os
import SwiftUI
import WebKit

private let logger = Logger(subsystem: "atelier", category: "surface-cache")

extension Notification.Name {
    static let terminalSurfaceClosed = Notification.Name("atelier.terminalSurfaceClosed")
    static let toggleInfo = Notification.Name("atelier.toggleInfo")
    static let toggleTerminal = Notification.Name("atelier.toggleTerminal")
    static let toggleBrowser = Notification.Name("atelier.toggleBrowser")
    static let focusAgent = Notification.Name("atelier.focusAgent")
    static let closeTerminal = Notification.Name("atelier.closeTerminal")
    static let nextTab = Notification.Name("atelier.nextTab")
    static let prevTab = Notification.Name("atelier.prevTab")
    static let terminalTitleChanged = Notification.Name("atelier.terminalTitleChanged")
    static let toggleEditor = Notification.Name("atelier.toggleEditor")
    static let toggleChanges = Notification.Name("atelier.toggleChanges")
    static let submitChangeReview = Notification.Name("atelier.submitChangeReview")
    static let toggleExecution = Notification.Name("atelier.toggleExecution")
    static let toggleVerification = Notification.Name("atelier.toggleVerification")
    /// Runs the active workstream's initialization steps again. Declared here
    /// rather than beside `.initializationStateChanged`, which
    /// `Initialization.Runner` posts: like `.rerunScript`, this one is posted by
    /// the palette and named in the file whose view receives it.
    static let rerunInitialization = Notification.Name("atelier.rerunInitialization")
    static let saveEditor = Notification.Name("atelier.saveEditor")
    static let saveEditorAs = Notification.Name("atelier.saveEditorAs")
    static let toggleFileFinder = Notification.Name("atelier.toggleFileFinder")
    /// Object is a stored prompt's id (uuidString): run it in the active workstream.
    static let runStoredPrompt = Notification.Name("atelier.runStoredPrompt")
    /// Object is a `QuickAction.rawValue`: run it against the active workstream.
    /// Received here rather than in `ContentView` because the runner, the tool
    /// paths and the branch name are all already assembled here for
    /// `GitHubActionMenu`.
    static let runQuickAction = Notification.Name("atelier.runQuickAction")
    /// Object is a declared check's name: start it in the active workstream.
    static let runVerificationCheck = Notification.Name("atelier.runVerificationCheck")
}

enum RestorableWorkspaceTab: String, Codable {
    case info
    case agent
    case execution
    case changes
    case verification
    case whiteboard

    init(activeTab: WorkspaceTab) {
        switch activeTab {
        case .agent:
            self = .agent
        case .changes:
            self = .changes
        case .execution:
            self = .execution
        case .verification:
            self = .verification
        case .whiteboard:
            self = .whiteboard
        case .info, .terminal, .browser, .editor:
            self = .info
        }
    }

    func workspaceTab() -> WorkspaceTab {
        switch self {
        case .info:
            .info
        case .agent:
            .agent
        case .changes:
            .changes
        case .execution:
            .execution
        case .verification:
            .verification
        case .whiteboard:
            .whiteboard
        }
    }
}

enum WorkspaceStateStore {
    private static let userDefaultsKey = "atelier.workspaceTabs"

    /// Decoded per entry, not as one dictionary: a tag this build does not
    /// recognise — written by a newer build, or by a tab kind since removed —
    /// must drop that one workstream's saved tab, not everyone's.
    private static func loadAll() -> [String: String] {
        guard let data = UserDefaults.standard.data(forKey: userDefaultsKey),
              let saved = try? JSONDecoder().decode([String: String].self, from: data)
        else { return [:] }
        return saved
    }

    static func load(for workstreamID: UUID) -> RestorableWorkspaceTab? {
        guard let raw = loadAll()[workstreamID.uuidString] else { return nil }
        return RestorableWorkspaceTab(rawValue: raw)
    }

    static func save(_ tab: RestorableWorkspaceTab, for workstreamID: UUID) {
        var saved = loadAll()
        saved[workstreamID.uuidString] = tab.rawValue
        guard let data = try? JSONEncoder().encode(saved) else { return }
        UserDefaults.standard.set(data, forKey: userDefaultsKey)
    }
}

func reorderedCustomTabs(_ tabs: [WorkspaceTab], dragging draggedTab: WorkspaceTab, to targetTab: WorkspaceTab) -> [WorkspaceTab] {
    guard draggedTab != targetTab,
          draggedTab.isCloseable,
          targetTab.isCloseable,
          let sourceIndex = tabs.firstIndex(of: draggedTab),
          let targetIndex = tabs.firstIndex(of: targetTab)
    else {
        return tabs
    }

    var reordered = tabs
    let movedTab = reordered.remove(at: sourceIndex)
    let insertionIndex = targetIndex > sourceIndex ? targetIndex - 1 : targetIndex
    reordered.insert(movedTab, at: insertionIndex)
    return reordered
}

/// A tab in the workspace. Info and Agent are permanent; everything else — the
/// Changes, Execution and Verification singletons included — closes, reopens,
/// and reorders by drag.
enum WorkspaceTab: Hashable {
    case info
    case agent
    case changes
    case execution
    case verification
    case whiteboard
    case terminal(UUID)
    case browser(UUID)
    case editor(UUID)

    var isCloseable: Bool {
        kind.isCloseable
    }
}

extension WorkspaceTab {
    var kind: WorkspaceTabKind {
        switch self {
        case .info: .info
        case .agent: .agent
        case .changes: .changes
        case .execution: .execution
        case .verification: .verification
        case .whiteboard: .whiteboard
        case .terminal: .terminal
        case .browser: .browser
        case .editor: .editor
        }
    }

    /// Identifier used by the tab bar's drag-and-drop: instance UUID for
    /// closeable tabs, the kind id for pinned ones.
    var dragIdentifier: String {
        switch self {
        case let .terminal(id), let .browser(id), let .editor(id):
            id.uuidString
        default:
            kind.id
        }
    }
}

/// A workstream's workspace tab state as plain data.
///
/// Seeds a new `WorkspaceModel` and is the inverse of `WorkspaceModel.snapshot()`.
/// It is no longer stored anywhere: the model itself survives navigation, so
/// there is nothing to save and restore.
struct WorkspaceTabSnapshot {
    var tabs: [WorkspaceTab]
    var terminalCount: Int
    var browserCount: Int
    var editorCount: Int
    var activeTab: WorkspaceTab
    var browserTitles: [UUID: String]
    var terminalTitles: [UUID: String]
    var editorFilePaths: [UUID: String]
}

/// The state a workstream's model starts life with: the two permanent tabs and
/// nothing else. Tab lists are never persisted across launches, so every
/// workstream opens the same way and Changes, Execution and Verification are
/// opened when they are wanted — from the tab bar's quick-add buttons, the
/// command palette, or ⌘-shortcuts.
///
/// `activeTab` is therefore clamped rather than trusted. `savedTab` restores the
/// last-active tab *kind*, and three of the five kinds it can name are no longer
/// seeded; a `.changes` restored onto a strip with no Changes tab would render
/// that pane with nothing selected in the strip, and with the quick-add button
/// still offering to open what is already on screen. The saved kind survives
/// where it still can — Info versus Agent — and falls back to Info where it
/// cannot. Any future seed change has to keep the `tabs.contains` clamp: it is
/// what holds `activeTab` inside `tabs`.
func startupWorkspaceTabState(savedTab: RestorableWorkspaceTab?) -> WorkspaceTabSnapshot {
    let tabs: [WorkspaceTab] = [.info, .agent]
    let restored = (savedTab ?? .info).workspaceTab()

    return WorkspaceTabSnapshot(
        tabs: tabs,
        terminalCount: 0,
        browserCount: 0,
        editorCount: 0,
        activeTab: tabs.contains(restored) ? restored : .info,
        browserTitles: [:],
        terminalTitles: [:],
        editorFilePaths: [:]
    )
}

func workspaceEnvironmentVariables(
    workstreamID: UUID,
    projectName: String,
    workstreamName: String,
    projectDirectory: String,
    workingDirectory: String,
    port: Int,
    defaultBranch: String,
    slot: Int?,
    portPlan: ProcessCompose.PortPlan = .empty
) -> [String: String] {
    Workstream.Environment.variables(
        workstreamID: workstreamID,
        projectName: projectName,
        workstreamName: workstreamName,
        projectDirectory: projectDirectory,
        workingDirectory: workingDirectory,
        port: port,
        defaultBranch: defaultBranch,
        slot: slot,
        portPlan: portPlan
    )
}

enum TerminalSessionMode: Equatable {
    case standard
    case tmux
    case waitingForTools

    static func resolve(tmuxModeEnabled: Bool, isDetectingTools: Bool, tmuxInstalled: Bool) -> Self {
        if tmuxModeEnabled {
            if isDetectingTools {
                return .waitingForTools
            }
            if tmuxInstalled {
                return .tmux
            }
        }
        return .standard
    }
}

struct TerminalContainerView: View {
    let workstreamID: UUID
    let workingDirectory: String
    let projectDirectory: String
    let projectName: String
    let workstreamName: String
    let slot: Int?
    let workstreamLabel: String
    let bypassPermissions: Bool
    let isActive: Bool

    @EnvironmentObject var surfaceCache: TerminalSurfaceCache
    @EnvironmentObject var appEnv: AppEnvironment
    /// Per-workstream tab state. Resolved by `ContentView` from the surface
    /// cache and passed in, because `surfaceCache` is an `@EnvironmentObject`
    /// and so is not available here in `init`. It must stay a stored
    /// `@ObservedObject`: a computed property re-resolving it on each access
    /// would never subscribe, and the view would silently render stale tabs.
    @ObservedObject var model: WorkspaceModel
    /// This workstream's dev-server run. Resolved by `ContentView` from the
    /// surface cache and passed in for the same reason `model` is, and held for
    /// the same reason: it owns the run's whole lifecycle and every field behind
    /// it, and it outlives this view. Before it existed those fields were split
    /// between `WorkspaceModel` and this view's `@State`, and the decisions that
    /// wrote them were all private methods here — see the type's doc comment for
    /// what that cost.
    @ObservedObject var session: ProcessCompose.RunSession
    /// The app-level verification runner, created by `ContentView` and passed
    /// through. Not an `@ObservedObject` here: nothing in this view renders
    /// from it, and `VerificationTabView` — which does — observes it itself.
    let verificationRunner: Verification.Runner
    @AppStorage("atelier.defaultBrowser") private var defaultBrowser: String = ""
    @AppStorage("atelier.tmuxMode") private var tmuxMode: Bool = false
    @AppStorage("atelier.autoRenameBranch") private var autoRenameBranch: Bool = false
    @AppStorage("atelier.allowOutsideWorktree") private var allowOutsideWorktree: Bool = false
    @AppStorage(IPC.AgentSettings.enabledKey) private var agentIPC: Bool = false
    @AppStorage(Workstream.AgentCommand.DevelopmentChannels.enabledKey) private var loadDevelopmentChannels: Bool = false
    @AppStorage(Workstream.AgentCommand.DevelopmentChannels.listKey) private var developmentChannelList: String = ""
    @AppStorage("atelier.editorTabActive") private var editorTabActive: Bool = false
    @AppStorage("atelier.editorFileDirty") private var editorFileDirty: Bool = false
    @State private var fileTree: [FileNode] = []
    @State private var gitFileStatuses = Git.FileStatusProvider()
    @State private var directoryWatcher: DirectoryWatcher?
    @State private var refreshGeneration = 0
    @State private var refreshDebounceTask: Task<Void, Never>?
    @State private var fileFinderRequest = 0
    @State private var cachedClaudeCommand: String?
    @State private var draggedCustomTab: WorkspaceTab?
    @StateObject private var portDetector: Port.Detector
    @State private var devCommandOverride: String?
    @State private var defaultBranch = "main"
    /// Everything the panes read about this workstream's process-compose config,
    /// resolved together and published as one value.
    ///
    /// **Stored rather than recomputed, because *agreement* is the invariant
    /// here and not freshness.** The Execution pane's Start button is enabled on
    /// `resolution.plan`, and `runStartContext` resolves the command it hands
    /// `ProcessCompose.RunSession.start` from that same plan, so the
    /// two cannot describe different worlds; a plan that is a moment stale but
    /// consistent with the reason beside it is harmless, while a fresh plan
    /// disagreeing with the button is exactly the bug — an enabled Start that
    /// silently did nothing. It was eight `@State`s written by one function,
    /// which honoured that by convention; it is one struct assigned in one
    /// statement, which honours it by construction. Do not unpick it back into
    /// separate values, and do not read a plan from anywhere else:
    /// `RunCommandPlan.plan` locates the config and stats the binary, so
    /// deriving one in a render pass would put filesystem work there too.
    ///
    /// What invalidates it: the per-workstream override, **whether
    /// process-compose was detected** — observed off `appEnv.toolStatus`,
    /// because installing it is something the user does elsewhere and the
    /// plan's own message is what told them to — and the config itself, which
    /// is why the tab switch refreshes too. Do not drop any of them when adding
    /// another input here.
    ///
    /// There were two process-compose *settings* once, an integration switch
    /// and a binary path, both `@AppStorage` and both gone: process-compose is
    /// a requirement and is auto-detected.
    @StateObject private var processComposeResolver: ProcessCompose.ResolutionModel
    /// The current resolution, read through one property so every consumer is
    /// looking at the same value from the same pass.
    private var resolved: ProcessCompose.Resolution {
        processComposeResolver.resolution
    }

    /// Bumped whenever the Execution checklist writes a selection.
    ///
    /// A trigger, not a value. `runnableExecuteSelection` re-reads the store,
    /// which is the one authoritative copy — `ProcessSelectionView.onAppear`
    /// writes a reconciled selection back there, so a second copy kept here
    /// could disagree with what Start would actually run. Assigning any `@State`
    /// re-runs the body, which is the whole of what this has to do; it is never
    /// read, and deleting it as unused would leave the Start button stuck on the
    /// selection the pane was built with.
    @State private var executeSelectionChanges = 0
    /// The last thing initialization said about this workstream.
    ///
    /// `.completedWithNote`, the state whose whole job is to say *why* nothing
    /// ran, is read here and rendered on the Info tab, which is permanent and
    /// cannot be closed out from under the message.
    @State private var setupState: Initialization.State = .idle
    @StateObject private var processTable: ProcessCompose.TableModel
    init(
        workstreamID: UUID,
        workingDirectory: String,
        projectDirectory: String,
        projectName: String,
        workstreamName: String,
        slot: Int?,
        workstreamLabel: String? = nil,
        bypassPermissions: Bool,
        isActive: Bool,
        model: WorkspaceModel,
        session: ProcessCompose.RunSession,
        verificationRunner: Verification.Runner
    ) {
        self.workstreamID = workstreamID
        self.workingDirectory = workingDirectory
        self.projectDirectory = projectDirectory
        self.projectName = projectName
        self.workstreamName = workstreamName
        self.slot = slot
        self.workstreamLabel = workstreamLabel ?? workstreamName
        self.bypassPermissions = bypassPermissions
        self.isActive = isActive
        self.model = model
        self.session = session
        self.verificationRunner = verificationRunner
        _portDetector = StateObject(wrappedValue: Port.Detector(workstreamID: workstreamID))
        _processTable = StateObject(wrappedValue: ProcessCompose.TableModel(
            socketPath: ProcessCompose.PhaseRunner.socketPath(for: workstreamID)
        ))

        let savedOverride = DevCommand.Resolver.savedOverride(for: workstreamID)
        _devCommandOverride = State(initialValue: savedOverride)
        // Resolved synchronously, once, here: a pane with nothing resolved is
        // not a neutral state — a nil verify reason reads as "everything is
        // fine" and puts an enabled Run over an empty check list, which is why
        // the view used to resolve on `.onAppear` as well. Every later
        // resolution is off the main actor. See `ProcessCompose.ResolutionModel`.
        _processComposeResolver = StateObject(wrappedValue: ProcessCompose.ResolutionModel(
            projectDirectory: projectDirectory,
            override: savedOverride
        ))
    }

    private var claudeID: UUID {
        workstreamID
    }

    private var quickActionRunner: QuickAction.Runner {
        surfaceCache.quickActionRunner(for: workstreamID)
    }

    /// Surface IDs that should be rendering for the active tab.
    private var visibleSurfaceIDs: Set<UUID>? {
        switch model.activeTab {
        case .agent:
            [claudeID]
        case let .terminal(id): [id]
        // The whiteboard joins the empty arm: it has no Ghostty surface, and
        // it deliberately needs no occlusion path of its own. Its webview works
        // fully occluded — that is the whole point of `Whiteboard.Host`'s
        // offscreen window — so there is nothing here to mark visible or hide.
        case .info, .changes, .execution, .verification, .whiteboard, .browser, .editor: []
        }
    }

    private var sessionMode: TerminalSessionMode {
        TerminalSessionMode.resolve(
            tmuxModeEnabled: tmuxMode,
            isDetectingTools: appEnv.isDetecting,
            tmuxInstalled: appEnv.toolStatus.tmux.isInstalled
        )
    }

    private var useTmux: Bool {
        sessionMode == .tmux
    }

    private var workstreamPort: Int {
        Port.Allocator.port(for: workingDirectory)
    }

    /// A declared `browser: true` port wins over detection: Atelier assigned it,
    /// so there is nothing to infer. Detection cannot help here anyway —
    /// RunState.PortSelectionTracker returns nil once more than one process is listening
    /// and no port was expected, which is every multi-service stack.
    private var browserDefaultURL: String {
        let port = session.portPlan.browserPort ?? portDetector.selectedPort ?? workstreamPort
        return "http://localhost:\(port)/"
    }

    /// The run session's surface ID. Read off the session rather than derived
    /// here: it is the generation that makes it, and the generation is the
    /// session's.
    private var runID: UUID {
        session.runID
    }

    /// The dev server is coming up but has not exposed a port yet. Covers the
    /// window between a browser-triggered start and the first atelier-run state
    /// write, so the browser never navigates to the placeholder port.
    ///
    /// With a declared `browser: true` port, waiting is decided by that port's
    /// own liveness rather than by `portDetector.status` — see `Port.isWaitingForServer`.
    private var isWaitingForServer: Bool {
        Port.isWaitingForServer(
            browserPort: session.portPlan.browserPort,
            browserPortIsFixed: session.portPlan.browserPortIsFixed,
            status: portDetector.status,
            detectedPorts: portDetector.detectedPorts,
            browserStartPending: session.browserStartPending
        )
    }

    /// The processes Start will launch, reconciled against what the config
    /// declares now — or **nil when the checklist has nothing selected**, which
    /// is not the same as an empty list: `PhaseRunner` reads no names as *start
    /// everything*.
    ///
    /// One expression with two consumers, the Start button's enabled state and
    /// `StartContextResolver.command`'s guard, which is the `canRun`/`start` rule
    /// applied to the other half of the decision: the plan says whether a
    /// command can be built, this says whether there is anything to build one
    /// for. Both halves have to be asked once and read twice, never asked
    /// twice: the last time one question was answered in two places, the button
    /// was enabled on one fact while the run guarded another, and Start did
    /// nothing in silence.
    ///
    /// The selection deliberately does **not** go into
    /// `ProcessCompose.RunCommandPlan`, which is where a reader will expect to
    /// find it. `.nothing` there would take `declaredExecuteProcesses` with it —
    /// that property matches on `.phaseScoped` — hiding the very checklist the
    /// user needs in order to check a box again, and taking the Start button
    /// away instead of disabling it. The plan answers "is there a safe command
    /// for this source"; the answer does not change because a checkbox did.
    ///
    /// Reads the store rather than any cached copy, for the reason
    /// `processesToStart` gives: Start is reachable from the palette and
    /// ⌘⇧⏎ with the Execution tab never opened. `executeSelectionChanges` is
    /// what re-renders the button when a checkbox writes a new one.
    ///
    /// - Parameter declared: `declaredExecuteProcesses`, passed in only so the
    ///   body can resolve it once for the checklist and the button together —
    ///   it parses the config's YAML, and this is called per render.
    private func runnableExecuteSelection(declared: [String]) -> [String]? {
        guard case .phaseScoped = resolved.plan else { return [] }
        return processesToStart(
            stored: ProcessCompose.TableModel.selection(for: workstreamID),
            declared: declared
        )
    }

    /// Env vars for the run/dev-server surface. Adds the var that silences
    /// the Next.js first-run telemetry prompt, which a headless terminal
    /// cannot answer.
    private var runEnvironmentVars: [String: String] {
        var vars = terminalEnvVars
        vars["NEXT_TELEMETRY_DISABLED"] = "1"
        return vars
    }

    private var branchPR: GitHub.PR? {
        appEnv.pullRequest(forWorktree: workingDirectory, in: projectDirectory)
    }

    private func buildClaudeCommand() -> String? {
        guard let basePath = appEnv.toolStatus.claude.path else { return nil }
        let sessionID = workstreamID.uuidString.lowercased()

        // A file path rather than inline JSON, even though --mcp-config accepts
        // both: LaunchLogger records finalCommand verbatim. --strict-mcp-config
        // stays off, since turning it on would silently drop the user's own
        // global MCP servers.
        let mcpConfigPath = agentIPC ? IPC.Config.write(for: workstreamID) : nil
        // Shared with `open_agent_tab`, which spawns a second agent into this
        // same worktree and must not assemble its own, differently-gated copy.
        let combinedSystemPrompt = Workstream.AgentCommand.systemPrompt(
            allowOutsideWorktree: allowOutsideWorktree,
            autoRenameBranch: autoRenameBranch,
            worktreePath: workingDirectory,
            workstreamName: workstreamName,
            mcpConfigWritten: mcpConfigPath != nil
        )

        // Registers `atelier-statusline` for this session only, chaining the
        // user's own status line. Nil when they have none configured, and then
        // the meter falls back to reading the transcript.
        let settingsPath = StatusLine.Config.write(for: workstreamID, cwd: workingDirectory)
        let developmentChannels = loadDevelopmentChannels
            ? Workstream.AgentCommand.DevelopmentChannels.parse(developmentChannelList)
            : []

        var resume = CommandBuilder(basePath)
        resume.option("--resume", sessionID)
        if appEnv.toolStatus.claudeSupportsSessionName {
            resume.option("--name", workstreamName)
        }
        if bypassPermissions {
            resume.flag("--dangerously-skip-permissions")
        }
        resume.option("--dangerously-load-development-channels", values: developmentChannels)
        if let combinedSystemPrompt {
            resume.option("--append-system-prompt", combinedSystemPrompt)
        }
        if let mcpConfigPath {
            resume.option("--mcp-config", mcpConfigPath)
        }
        if let settingsPath {
            resume.option("--settings", settingsPath)
        }

        var fresh = CommandBuilder(basePath)
        fresh.option("--session-id", sessionID)
        if appEnv.toolStatus.claudeSupportsSessionName {
            fresh.option("--name", workstreamName)
        }
        if bypassPermissions {
            fresh.flag("--dangerously-skip-permissions")
        }
        fresh.option("--dangerously-load-development-channels", values: developmentChannels)
        if let combinedSystemPrompt {
            fresh.option("--append-system-prompt", combinedSystemPrompt)
        }
        if let mcpConfigPath {
            fresh.option("--mcp-config", mcpConfigPath)
        }
        if let settingsPath {
            fresh.option("--settings", settingsPath)
        }

        let cmd = CommandBuilder.withFallback(
            resume.command, fresh.command,
            message: "Starting new session..."
        )

        return wrapAgentCommand(cmd, intermediates: [resume.command, fresh.command, cmd], toolPathsClaude: basePath)
    }

    /// Shared tail of agent command building: optional tmux wrapping + launch log.
    private func wrapAgentCommand(_ cmd: String, intermediates: [String], toolPathsClaude: String?) -> String {
        let finalCommand: String
        var intermediates = intermediates
        if useTmux, let tmuxPath = appEnv.toolStatus.tmux.path {
            finalCommand = Workstream.AgentCommand.tmuxWrapped(
                cmd,
                tmuxPath: tmuxPath,
                workstreamID: workstreamID,
                environmentVars: envVars
            )
            intermediates.append(finalCommand)
        } else {
            finalCommand = cmd
        }

        LaunchLogger.log(LaunchLogEntry(
            workstreamID: workstreamID,
            event: "agent-start",
            finalCommand: finalCommand,
            intermediateCommands: intermediates,
            environmentVariables: envVars,
            workingDirectory: workingDirectory,
            toolPaths: LaunchLogEntry.ToolPaths(
                claude: toolPathsClaude ?? appEnv.toolStatus.claude.path,
                tmux: appEnv.toolStatus.tmux.path,
                ffRun: RunLauncher.executableURL()?.path
            ),
            settings: LaunchLogEntry.Settings(
                tmuxMode: tmuxMode,
                bypassPermissions: bypassPermissions,
                autoRenameBranch: autoRenameBranch,
                allowOutsideWorktree: allowOutsideWorktree
            ),
            shell: CommandBuilder.userShell
        ))

        return finalCommand
    }

    private func rebuildClaudeCommand() {
        cachedClaudeCommand = buildClaudeCommand()
        if let cmd = cachedClaudeCommand {
            logger.info("[Atelier] claude cmd rebuilt: \(cmd.prefix(80), privacy: .public)")
        }
    }

    private var fixedTabs: [WorkspaceTab] {
        model.tabs.filter { !$0.isCloseable }
    }

    private var closeableTabs: [WorkspaceTab] {
        model.tabs.filter(\.isCloseable)
    }

    /// The singleton tabs whose quick-add button is currently showing, in the
    /// order the buttons appear.
    ///
    /// One list, read by both the buttons and the divider that separates them
    /// from the add-another-one buttons, so the two cannot disagree about
    /// whether the group is empty. Since `startupWorkspaceTabState` seeds no
    /// singleton at all, the usual state is every button showing; the empty
    /// case is a workstream with all of them open, and the divider has to
    /// disappear with them rather than dangle at the head of the group.
    private var closedSingletons: [SingletonQuickAdd] {
        SingletonQuickAdd.all.filter { !model.tabs.contains($0.tab) }
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            // Permanent tabs (Info, Agent)
            ForEach(fixedTabs, id: \.self) { tab in
                tabButton(for: tab)
            }

            // Scrollable closeable tabs (Changes, Execution, terminals, browsers, editors)
            if !closeableTabs.isEmpty {
                ScrollableTabStrip(
                    tabs: closeableTabs,
                    activeTab: model.activeTab,
                    tabButton: { tab in tabButton(for: tab) }
                )
                .layoutPriority(-1)
            }

            Spacer()

            // Quick actions to add tabs.
            //
            // A plain `HStack` of six separate buttons, deliberately. This is
            // NOT the place for a `ControlGroup`, which is the obvious-looking
            // native container for a row of related controls and was tried and
            // reverted — on macOS it does not wrap its children, it harvests
            // them into a single `NSSegmentedControl`. Measured: hit-testing
            // across this cluster returns six `SwiftUIAppKitButton`s as written
            // and exactly one `SwiftUISegmentedControl` per group when wrapped,
            // with the individual buttons gone from the hierarchy entirely. The
            // failure is silent and nasty — `.onHover` still fires, so the
            // icons go on lighting up under the pointer while nothing happens
            // when they are clicked. Wrapping bare `Button`s instead of
            // `TabBarActionButton`, or moving its styling into a `ButtonStyle`,
            // changes nothing: all three collapse the same way. These buttons
            // are bespoke on purpose (dimmed until hover, their own hover
            // background, a tooltip each) and none of that survives becoming a
            // segment.
            HStack(spacing: 2) {
                // Shown only while the tab is closed. ⌘1-9 is positional over
                // the tabs that are open, so no number reaches a closed one;
                // this and the command palette are the way back.
                ForEach(closedSingletons, id: \.tab) { singleton in
                    TabBarActionButton(icon: singleton.tab.kind.icon, tooltip: singleton.tooltip) {
                        model.activateSingleton(singleton.tab)
                    }
                }
                // Marks the boundary the two halves of this group mean
                // different things across: reopen the one there is only ever
                // one of, versus add another of something there can be many
                // of. Drawn only when the left half is non-empty.
                //
                // `Divider` rather than a hand-filled `Rectangle`: it is the
                // native separator, so it needs no `.accessibilityHidden(true)`
                // to undo being a shape pretending to be chrome. It renders
                // identically and leaves the six buttons six separate views.
                if !closedSingletons.isEmpty {
                    Divider()
                        .frame(height: 14)
                        .padding(.horizontal, 4)
                }
                // Icons come from the kind rather than a literal, the same way
                // the singleton buttons above take theirs: a quick-add button
                // and the tab it opens must not be able to drift apart. The
                // tooltips go through `NSLocalizedString` for the reason
                // `SingletonQuickAdd` spells its own out: `TabBarActionButton`
                // takes a `String`, so `.help` binds the `StringProtocol`
                // overload, which does not localize a literal on its own.
                TabBarActionButton(
                    icon: WorkspaceTabKind.terminal.icon,
                    tooltip: NSLocalizedString("New Terminal", comment: "Tab bar button tooltip"),
                    action: addTerminal
                )
                TabBarActionButton(
                    icon: WorkspaceTabKind.browser.icon,
                    tooltip: NSLocalizedString("New Browser", comment: "Tab bar button tooltip"),
                    action: addBrowser
                )
                TabBarActionButton(
                    icon: WorkspaceTabKind.editor.icon,
                    tooltip: NSLocalizedString("New Editor", comment: "Tab bar button tooltip"),
                    action: openEditor
                )
            }
            .fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.bar)
    }

    @ViewBuilder
    private func tabButton(for tab: WorkspaceTab) -> some View {
        let shortcut = tabShortcut(tab) ?? closeableTabShortcut(tab)
        let button = WorkspaceTabButton(
            tab: tab,
            label: tabLabel(tab),
            icon: tabIcon(tab),
            shortcut: shortcut,
            isActive: model.activeTab == tab,
            isDirty: model.isEditorDirty(tab),
            onSelect: { model.activeTab = tab },
            onClose: tab.isCloseable ? { closeTab(tab) } : nil
        )

        if tab.isCloseable {
            button
                .onDrag {
                    draggedCustomTab = tab
                    return NSItemProvider(object: NSString(string: tab.dragIdentifier))
                }
                .onDrop(of: [.text], delegate: WorkspaceTabDropDelegate {
                    moveCustomTab(to: tab)
                })
        } else {
            button
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch model.activeTab {
        case .info:
            WorkstreamInfoView(
                workstreamID: workstreamID,
                workingDirectory: workingDirectory,
                projectDirectory: projectDirectory,
                setupState: setupState,
                onRerunInitialization: rerunInitialization
            )
        case .changes:
            if let bridge = model.diffBridge {
                ChangesView(
                    workstreamID: workstreamID,
                    workingDirectory: workingDirectory,
                    projectDirectory: projectDirectory,
                    bridge: bridge,
                    annotations: model.annotationStore
                )
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .execution:
            if sessionMode == .waitingForTools {
                terminalLoadingView(message: "Checking terminal tools...")
            } else {
                // Resolved once and handed to both: `declaredExecuteProcesses`
                // parses the config's YAML, and the checklist and the Start
                // button must in any case be looking at the same list.
                let declared = resolved.declaredExecuteProcesses
                ExecutionTabView(
                    workstreamID: workstreamID,
                    workingDirectory: workingDirectory,
                    useTmux: useTmux,
                    environmentVars: runEnvironmentVars,
                    runCommand: session.runCommandString,
                    devCommand: resolved.devCommand,
                    devCommandOverride: $devCommandOverride,
                    runStarted: session.runStarted,
                    runGeneration: session.runGeneration,
                    processTable: processTable,
                    showsProcessTable: usesProcessCompose,
                    portsByName: session.portPlan.values,
                    declaredProcesses: declared,
                    canStart: resolved.plan.canRun,
                    hasRunnableSelection: runnableExecuteSelection(declared: declared) != nil,
                    isReclaimingSocket: session.isReclaimingSocket,
                    devCommandFiles: resolved.loadedFiles,
                    startUnavailableReason: resolved.startUnavailableReason,
                    prepareWarning: resolved.prepareWarning,
                    onSelectionChange: { executeSelectionChanges += 1 },
                    onStart: startRun,
                    onStop: stopRun,
                    onRestart: restartRun
                )
            }
        case .verification:
            VerificationTabView(
                workstreamID: workstreamID,
                // Passed through exactly as it arrived. `workingDirectory` is
                // `Workstream.workingDirectory(checkout:)` — `worktreePath ??
                // checkout` — and `Worktree.HeadWatcher` is registered with
                // `workstream.worktreePath`, so the string this view compares a
                // `.worktreeGitActivity` notification against has to stay
                // byte-identical to the one the watcher posts. Any
                // normalization here (a trailing slash, `standardizedFileURL`,
                // resolving a symlink) would silently stop the staleness banner
                // updating on git activity, with no log and no fallback.
                worktreePath: workingDirectory,
                projectDirectory: projectDirectory,
                projectName: projectName,
                workstreamName: workstreamName,
                slot: slot,
                declaredProcesses: resolved.declaredVerifyChecks,
                unavailableReason: resolved.verifyUnavailableReason,
                runner: verificationRunner
            )
        case .whiteboard:
            // Attaches the host the cache owns; it never creates one. The board
            // outlives this view, which `ContentView` destroys on navigation.
            WhiteboardTabView(host: surfaceCache.whiteboardHost(for: workstreamID))
        case .agent:
            if sessionMode == .waitingForTools || appEnv.isDetecting {
                terminalLoadingView(message: "Checking terminal tools...")
            } else if appEnv.toolStatus.claude.path == nil {
                VStack(spacing: 16) {
                    Image(systemName: "sparkle")
                        .font(.system(size: 40))
                        .foregroundStyle(.tertiary)
                    Text("Claude Code not found")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    Text("Install Claude Code to use the Coding Agent.")
                        .foregroundStyle(.tertiary)
                    Link("Install Claude Code", destination: URL(string: "https://docs.anthropic.com/en/docs/claude-code/overview")!)
                        .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let claudeCommand = cachedClaudeCommand {
                VStack(spacing: 0) {
                    // Above the terminal rather than over it: what is being
                    // approved is often a command, and covering the output that
                    // led to it is the wrong thing to hide.
                    PermissionRequestBannerHost(workstreamID: workstreamID, agentSurfaceID: claudeID)
                    SingleTerminalView(
                        surfaceID: claudeID,
                        workingDirectory: workingDirectory,
                        command: claudeCommand,
                        isFocused: true,
                        environmentVars: envVars
                    )
                }
            } else {
                terminalLoadingView(message: "Preparing Coding Agent...")
            }
        case let .terminal(id):
            SingleTerminalView(
                surfaceID: id,
                workingDirectory: workingDirectory,
                isFocused: true,
                environmentVars: terminalEnvVars(for: id)
            )
        case let .browser(id):
            BrowserView(defaultURL: browserDefaultURL, isWaitingForServer: isWaitingForServer, tabID: id, webView: surfaceCache.webView(for: id))
                .id(id)
        case let .editor(id):
            if let bridge = model.editorBridge {
                EditorView(
                    workingDirectory: workingDirectory,
                    fileTree: fileTree,
                    gitStatus: gitFileStatuses,
                    initialFilePath: model.editorFilePaths[id],
                    bridge: bridge,
                    modelId: id.uuidString,
                    initialLine: { model.takeInitialLine(for: id) },
                    isDirtyState: Binding(
                        get: { model.editorDirtyState[id] ?? false },
                        set: { model.editorDirtyState[id] = $0 }
                    ),
                    // Both bindings read per-tab state off the model rather
                    // than the view, so it survives this view being destroyed
                    // on every tab and workstream switch. See
                    // `WorkspaceModel.editorFileLoaded`.
                    isFileLoaded: Binding(
                        get: { model.editorFileLoaded[id] ?? false },
                        set: { model.editorFileLoaded[id] = $0 }
                    ),
                    onFileChanged: { path in
                        if let path {
                            model.editorFilePaths[id] = path
                        } else {
                            model.editorFilePaths.removeValue(forKey: id)
                        }
                    },
                    onExpandFolder: { path in
                        expandFileTreeFolder(path)
                    },
                    fileFinderRequest: fileFinderRequest
                )
                .id(id)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// The half of the chain that rebuilds the agent command and handles the
    /// two tabs that are always there.
    ///
    /// Split out of `mainContent` for the reason `ContentView`'s
    /// `selectionReceivingSplitView` is split out of its own base: the two
    /// together are one modifier chain long enough that the Swift type-checker
    /// gives up on it ("unable to type-check this expression in reasonable
    /// time"), which is exactly what adding the `.toggleVerification` receiver
    /// did. Adding a modifier to either half is fine; merging them back is not.
    private var commandRebuildingContent: some View {
        mainLayout
            .onChange(of: tmuxMode) { rebuildClaudeCommand() }
            .onChange(of: bypassPermissions) { rebuildClaudeCommand() }
            .onChange(of: autoRenameBranch) { rebuildClaudeCommand() }
            .onChange(of: allowOutsideWorktree) { rebuildClaudeCommand() }
            .onChange(of: loadDevelopmentChannels) { rebuildClaudeCommand() }
            .onChange(of: developmentChannelList) { rebuildClaudeCommand() }
            .onChange(of: workstreamName) { rebuildClaudeCommand() }
            .onChange(of: appEnv.isDetecting) {
                rebuildClaudeCommand()
                if isActive {
                    preloadSurfaces()
                }
                // Tmux mode isn't resolvable until detection finishes; restore
                // the run session then, not just on the Execution tab's own
                // appearance, so a live session is picked up even if that tab
                // is never opened.
                restoreRunState()
            }
            .onReceive(NotificationCenter.default.publisher(for: .toggleInfo)) { _ in
                guard isActive else { return }
                model.activeTab = .info
            }
            .onReceive(NotificationCenter.default.publisher(for: .focusAgent)) { _ in
                guard isActive else { return }
                model.activeTab = .agent
                // Claimed here, not left to the surface view: it takes the
                // keyboard only on attach, and when Agent is already the
                // active tab nothing attaches.
                DispatchQueue.main.async {
                    guard let view = surfaceCache.existingSurface(for: claudeID),
                          let window = view.window else { return }
                    window.makeFirstResponder(view)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .runStoredPrompt)) { note in
                guard isActive else { return }
                guard let idString = note.object as? String,
                      let id = UUID(uuidString: idString),
                      let prompt = StoredPromptStore.shared.prompt(id: id) else { return }
                model.activeTab = .agent
                PromptInjector.shared.inject(prompt.text, into: workstreamID)
            }
            .onReceive(NotificationCenter.default.publisher(for: .runQuickAction)) { note in
                guard isActive else { return }
                guard let raw = note.object as? String,
                      let action = QuickAction(rawValue: raw) else { return }
                runQuickAction(action)
            }
            .onReceive(NotificationCenter.default.publisher(for: .runVerificationCheck)) { note in
                guard isActive else { return }
                guard let name = note.object as? String else { return }
                startVerificationCheck(named: name)
            }
    }

    /// Runs one quick action against this workstream, for the palette command
    /// that names it.
    ///
    /// Refuses on the same `QuickAction.unavailableReason` the toolbar menu
    /// disables its buttons with, so the palette row and the menu item cannot
    /// disagree about whether an action can run.
    private func runQuickAction(_ action: QuickAction) {
        guard QuickAction.unavailableReason(
            for: action,
            claudeInstalled: appEnv.toolStatus.claude.path != nil,
            ghInstalled: appEnv.toolStatus.gh.path != nil,
            bypassPermissions: bypassPermissions
        ) == nil else { return }
        quickActionRunner.run(
            action: action,
            claudePath: appEnv.toolStatus.claude.path,
            ghPath: appEnv.toolStatus.gh.path,
            workingDirectory: workingDirectory,
            branchName: appEnv.branchName(for: workingDirectory)
        )
    }

    /// Starts one declared check, for the palette command that names it.
    ///
    /// Opens the Verification tab first, and that is the point rather than a
    /// courtesy: a check's output lives only in its own terminal surface, and
    /// the runner's refusals — a check already running, a config that does not
    /// parse — are states that tab already draws. Starting one from the palette
    /// into a hidden tab would be a press with nothing to show for it either
    /// way. `Runner.start` is still the only thing that decides whether it runs.
    private func startVerificationCheck(named name: String) {
        model.activateSingleton(.verification)
        do {
            try verificationRunner.preflight(workstreamID: workstreamID, projectDirectory: projectDirectory, checks: [name])
        } catch {
            logger.warning("Verification check \(name, privacy: .public) refused: \(error.localizedDescription, privacy: .public)")
            return
        }
        Task { @MainActor in
            // The git fingerprint and the environment, off the main actor.
            // See `Runner.startInputs`.
            let inputs = await verificationRunner.startInputs(
                workstreamID: workstreamID,
                projectName: projectName,
                workstreamName: workstreamName,
                worktreePath: workingDirectory,
                projectDirectory: projectDirectory,
                defaultBranch: defaultBranch,
                slot: slot
            )
            do {
                try verificationRunner.start(
                    workstreamID: workstreamID,
                    projectName: projectName,
                    workstreamName: workstreamName,
                    worktreePath: workingDirectory,
                    projectDirectory: projectDirectory,
                    // The resolved `@State`, not a fresh probe. Resolving here ran
                    // up to six sequential git spawns on the main actor inside a
                    // button handler — and against the *worktree* path, so
                    // `Git.Operations`' per-directory cache missed once per
                    // worktree instead of once per repository. The `.task` above
                    // already resolves this through `AppEnvironment.defaultBranch`,
                    // which is the route AGENTS.md requires of a `@MainActor`
                    // caller, and `verificationTarget` reads the same copy.
                    defaultBranch: defaultBranch,
                    slot: slot,
                    inputs: inputs,
                    checks: [name]
                )
            } catch {
                logger.warning("Verification check \(name, privacy: .public) refused: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// The half of the chain that opens, closes and reruns tabs. See
    /// `commandRebuildingContent` for why this is two properties.
    private var mainContent: some View {
        commandRebuildingContent
            .onReceive(NotificationCenter.default.publisher(for: .rerunScript)) { _ in
                guard isActive else { return }
                guard runStartContext != nil else { return }
                if session.runStarted {
                    restartRun()
                } else {
                    startRunIfNeeded()
                }
                model.activateSingleton(.execution)
            }
            .onReceive(NotificationCenter.default.publisher(for: .toggleTerminal)) { _ in
                guard isActive else { return }
                addTerminal()
            }
            .onReceive(NotificationCenter.default.publisher(for: .toggleBrowser)) { _ in
                guard isActive else { return }
                addBrowser()
            }
            .onReceive(NotificationCenter.default.publisher(for: .toggleEditor)) { _ in
                guard isActive else { return }
                openEditor()
            }
            .onReceive(NotificationCenter.default.publisher(for: .toggleFileFinder)) { _ in
                guard isActive else { return }
                if case .editor = model.activeTab {
                    fileFinderRequest += 1
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .toggleChanges)) { _ in
                guard isActive else { return }
                addChanges()
            }
            .onReceive(NotificationCenter.default.publisher(for: .toggleExecution)) { _ in
                guard isActive else { return }
                model.activateSingleton(.execution)
            }
            .onReceive(NotificationCenter.default.publisher(for: .toggleVerification)) { _ in
                guard isActive else { return }
                model.activateSingleton(.verification)
            }
            // On `mainContent`, which is mounted whatever the active tab is, so
            // the palette reaches this from the Agent tab and not only from
            // Info where the button lives. The availability question splits the
            // way the rest of this file's palette commands split it:
            // `DefaultCommands` asks whether there is a workspace to act on,
            // and the receiver asks whether there is something to do right now.
            .onReceive(NotificationCenter.default.publisher(for: .rerunInitialization)) { _ in
                guard isActive, canRerunInitialization(setupState) else { return }
                rerunInitialization()
            }
            .onReceive(NotificationCenter.default.publisher(for: .closeTerminal)) { _ in
                guard isActive else { return }
                if model.activeTab.isCloseable {
                    closeTab(model.activeTab)
                }
            }
    }

    private var mainLayout: some View {
        VStack(spacing: 0) {
            tabBar
            Divider()
            tabContent
        }
        .onReceive(NotificationCenter.default.publisher(for: .initializationStateChanged)) { notification in
            guard let info = notification.userInfo,
                  info["workstreamID"] as? UUID == workstreamID,
                  let state = info["state"] as? Initialization.State else { return }
            setupState = state
        }
        .task(id: workstreamID) {
            // Seeded as well as observed: initialization for a brand-new workstream
            // can finish before this view exists, and a note nobody was
            // listening for is the bug being fixed rather than a smaller
            // version of it.
            setupState = await Initialization.Runner.shared.state(for: workstreamID)
        }
        // Through `AppEnvironment` rather than straight to git, and that is the
        // point rather than a tidying. `Task.detached` here started a *new*
        // blocking git probe on every visit to every workstream, and a detached
        // task does not inherit this `.task`'s cancellation — nor would it help
        // if it did, since `defaultBranch` is synchronous and has no
        // cancellation point. So cycling the sidebar parked one thread per visit
        // in `ProcessRunner.capture`, each for the length of six child
        // processes, and they accumulated. The answer is per *project*, so a
        // cached, de-duplicated lookup spawns at most one probe per repository
        // for the life of the app however many workstreams ask.
        .task(id: workstreamID) {
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard !Task.isCancelled else { return }
            let branch = await appEnv.defaultBranch(for: projectDirectory)
            guard !Task.isCancelled else { return }
            startWorkspace(defaultBranch: branch)
        }
        .onAppear {
            // Safety net for terminal tabs whose surface disappeared without
            // `TerminalSurfaceCache.removeTerminalTab(surfaceID:)` seeing it —
            // that prune handles the ordinary shell exit, on screen or off.
            model.reconcile(liveSurfaceIDs: surfaceCache.liveSurfaceIDs())
            // New workstreams open on the Coding Agent; previously-visited ones
            // keep whatever tab they were left on. First mount is the only place
            // that can be asked without ambiguity — the model's mere existence
            // cannot answer it, since `ContentView`'s body creates the model
            // while deciding what to render. Runs after `reconcile` so this is
            // the last word on the selection.
            if !model.hasBeenPresented {
                model.hasBeenPresented = true
                if WorkspaceStateStore.load(for: workstreamID) == nil {
                    model.activeTab = .agent
                }
            }
            if isActive {
                editorTabActive = model.isEditorTabActive
                editorFileDirty = model.isActiveEditorDirty
            }
            if model.hasEditorTabs {
                startFileTreeWatcherIfNeeded()
            }
            restoreRunState()
            syncProcessPolling()
            // The window this used to close no longer exists: the resolver
            // resolves synchronously in `init`, so there is no moment where a
            // nil verify reason reads as "everything is fine" and puts an
            // enabled Run over an empty check list. (That was observed, not
            // theorised — a workstream whose repository-provided config was
            // unapproved rendered exactly that, because `startWorkspace` runs
            // from a `.task` behind a sleep and a git hop.) This refresh is
            // still worth making: a config edited while the pane existed but was
            // not on screen is invisible otherwise.
            processComposeResolver.refresh(override: devCommandOverride)
        }
        .onDisappear {
            if isActive {
                editorTabActive = false
                editorFileDirty = false
            }
        }
        .onChange(of: model.activeTab) {
            guard isActive else { return }
            editorTabActive = model.isEditorTabActive
            editorFileDirty = model.isActiveEditorDirty
            surfaceCache.updateOcclusion(visibleSurfaceIDs: visibleSurfaceIDs)
            WorkspaceStateStore.save(RestorableWorkspaceTab(activeTab: model.activeTab), for: workstreamID)
            appEnv.refreshWorktreeState(for: workingDirectory, projectDirectory: projectDirectory)
            // Every other input to this is a Settings write or an approval, and
            // the one thing the user can change without touching either is the
            // config itself. Someone who reads "This project declares no verify
            // checks", adds a `verify:` namespace, and comes back would
            // otherwise still see the old answer until a Settings toggle or a
            // relaunch. Unconditional on the tab: a config change is just as
            // invisible to the Execution pane's own state, and this is cheap
            // enough not to need a guard on which tab was opened.
            //
            // Approval comes along because it answers the same question about
            // the same file, and observed on screen: with only the verify half
            // refreshed here, editing a worktree's config left the Info tab
            // still reading "Approved" from mount time while the Verification
            // tab correctly said the changed file needs approval again. One
            // resolution answers both — and this is the switch whose cost the
            // resolver's own doc is about, so it is the one that must not be
            // synchronous.
            processComposeResolver.refresh(override: devCommandOverride)
        }
        .onChange(of: model.isActiveEditorDirty) {
            guard isActive else { return }
            editorFileDirty = model.isActiveEditorDirty
        }
        // The watcher's lifetime is derived from "this workstream has an editor
        // tab", not started by whoever opened one. `WorkspaceActions.openEditor`
        // — the path `open_editor` reaches — structurally cannot start it: the
        // tree is `@State` on this view and an IPC handler has no view to touch.
        // With the start hung off the tab-bar button's own handler instead, an
        // agent-opened editor rendered with an empty file tree and no git
        // decorations for the life of the pane, and the button worked, so the
        // two paths disagreed about what opening an editor means. One
        // `refreshFileTree` restores both the tree and its decorations.
        //
        // Deliberately **not** gated on `isActive`, for the same reason
        // `onAppear`'s copy is not: `open_editor` paired with
        // `request_attention` opens a file in a workstream the user is not
        // looking at yet, and that is the case this fixes. `onAppear` still
        // starts it for a pane mounted with editor tabs already restored, which
        // is a change this never observes.
        .onChange(of: model.hasEditorTabs) { _, hasEditors in
            if hasEditors {
                startFileTreeWatcherIfNeeded()
            } else {
                stopFileTreeWatcher()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .terminalActivity)) { notification in
            guard isActive else { return }
            guard let wsID = notification.object as? UUID, wsID == workstreamID else { return }
            appEnv.refreshWorktreeState(for: workingDirectory, projectDirectory: projectDirectory)
        }
    }

    var body: some View {
        mainContent
            .onChange(of: devCommandOverride) { _, newValue in
                DevCommand.Resolver.saveOverride(newValue, for: workstreamID)
                // Passed explicitly rather than left to the resolver's stored
                // copy: clearing Customize is a change like any other.
                processComposeResolver.refresh(override: newValue)
            }
            // Whether process-compose exists is an input to the resolution, and it
            // can change while this pane is open — the plan's own message tells
            // the user to go and install it, so a resolution that did not notice
            // would leave Start disabled after they had done exactly what it
            // asked.
            //
            // This replaces an `@AppStorage` observer on the binary-path
            // setting, which was that trigger until the path stopped being
            // configurable. `appEnv.toolStatus` is the successor because it is
            // where detection now lands: `ToolStatus.detect` resolves this entry
            // through `ProcessCompose.Settings.resolveBinary()`, so Settings →
            // Environment's refresh button is the "I installed it, re-check"
            // action and this is how it reaches Start. Do not delete it without
            // putting another trigger in its place.
            //
            // Approval rides along in the same pass, which costs nothing here:
            // one resolution answers both questions, and what needs approving is
            // decided by a config's *location*, which installing a binary cannot
            // change.
            .onChange(of: appEnv.toolStatus.processCompose.path) { _, _ in
                processComposeResolver.refresh(override: devCommandOverride)
            }
            // The command-assembly half of this observer is gone with the run
            // lifecycle: `RunSession.restore` builds its own command, so leaving
            // a second builder on a view's mount lifetime would be exactly the
            // drift that move was for. Only the polling half is the view's, and
            // it stays driven from here because the tmux restore sets
            // `runStarted` without going through start or stop.
            .onChange(of: session.runStarted) { _, _ in
                syncProcessPolling()
            }
            .onChange(of: portDetector.status) { _, newStatus in
                // Once the session materializes (atelier-run wrote state), the
                // waiting overlay is driven by the status itself.
                if newStatus != .none {
                    session.clearBrowserStartPending()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .switchByNumber)) { notification in
                guard isActive else { return }
                guard let n = notification.object as? Int, n >= 1 else { return }
                // Cmd+1-9 maps to all tabs in display order
                guard n <= model.tabs.count else { return }
                model.activeTab = model.tabs[n - 1]
            }
            .onReceive(NotificationCenter.default.publisher(for: .nextTab)) { _ in
                guard isActive else { return }
                guard let currentIndex = model.tabs.firstIndex(of: model.activeTab) else { return }
                model.activeTab = model.tabs[(currentIndex + 1) % model.tabs.count]
            }
            .onReceive(NotificationCenter.default.publisher(for: .prevTab)) { _ in
                guard isActive else { return }
                guard let currentIndex = model.tabs.firstIndex(of: model.activeTab) else { return }
                model.activeTab = model.tabs[(currentIndex - 1 + model.tabs.count) % model.tabs.count]
            }
            // The run surface's own exit is `ProcessCompose.RunSession`'s to
            // record, and it subscribes for itself: a run whose last process
            // dies while the user is looking at another workstream has no view
            // mounted here to notice. Tab removal for exited terminals happens
            // at exit time, in `handleSurfaceClosed` via
            // `removeTerminalTab(surfaceID:)` — by the time that notification
            // arrives the tab is already gone.
            .onReceive(NotificationCenter.default.publisher(for: .browserTitleChanged)) { notification in
                guard let tabID = notification.object as? UUID else { return }
                model.browserTitles[tabID] = notification.userInfo?["title"] as? String
            }
            .onReceive(NotificationCenter.default.publisher(for: .terminalTitleChanged)) { notification in
                guard let surfaceID = notification.object as? UUID else { return }
                model.terminalTitles[surfaceID] = notification.userInfo?["title"] as? String
            }
            .onReceive(NotificationCenter.default.publisher(for: .openExternalBrowser)) { _ in
                guard isActive else { return }
                guard let url = URL(string: browserDefaultURL) else { return }
                if defaultBrowser.isEmpty {
                    NSWorkspace.shared.open(url)
                } else if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: defaultBrowser) {
                    NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
                } else {
                    NSWorkspace.shared.open(url)
                }
            }
            .toolbar {
                if isActive {
                    ToolbarItemGroup(placement: .primaryAction) {
                        if let githubURL = appEnv.githubURL(for: projectDirectory) {
                            Button {
                                NSWorkspace.shared.open(githubURL)
                            } label: {
                                Label(NSLocalizedString("GitHub", comment: ""), image: "github")
                                    .labelStyle(.iconOnly)
                            }
                            .help("Open on GitHub")
                        }

                        // A sibling of the repo button above, never nested
                        // inside it: that `if let` is keyed on
                        // `githubURL(for:)`, which is filled only by
                        // `refreshGitHubInfo` and keyed by the project's
                        // *checkout*, so gating anything on it hides it
                        // outright for every container-layout project. The
                        // branch button in the sidebar shipped invisible that
                        // way once. `branchPR` is keyed `"dir|branch"` and has
                        // no such dependency.
                        if let pr = branchPR {
                            PRStatusBadge(pr: pr)
                        }

                        GitHubActionMenu(
                            runner: quickActionRunner,
                            claudePath: appEnv.toolStatus.claude.path,
                            ghPath: appEnv.toolStatus.gh.path,
                            workingDirectory: workingDirectory,
                            branchName: appEnv.branchName(for: workingDirectory),
                            bypassPermissions: bypassPermissions,
                            worktreeState: appEnv.worktreeState(for: workingDirectory),
                            hasGitHubRemote: appEnv.hasGitHubRemote(projectDirectory),
                            branchPR: branchPR
                        )
                    }
                }
            }
            .onChange(of: isActive) { _, active in
                editorTabActive = active && model.isEditorTabActive
                editorFileDirty = active && model.isActiveEditorDirty
                if active {
                    surfaceCache.updateOcclusion(visibleSurfaceIDs: visibleSurfaceIDs)
                }
            }
    }

    // MARK: - Tab management

    /// Number of per-tab-titled tabs beyond which labels are hidden to save
    /// space.
    private static let compactTabThreshold = 3

    /// Counts the tabs whose title is per-tab, which is what this used to mean
    /// when only those kinds were closeable. Changes and Execution are
    /// closeable now but carry fixed labels, so counting them would trip
    /// compact mode two tabs early and hide browser titles that still fit.
    /// (Only `tabLabel`'s browser branch consults this; editor tabs keep their
    /// filename either way.)
    private var useCompactTabs: Bool {
        model.tabs.count(where: { $0.kind.staticLabel == nil }) > Self.compactTabThreshold
    }

    private func tabLabel(_ tab: WorkspaceTab) -> String? {
        if let fixed = tab.kind.staticLabel {
            return fixed
        }
        switch tab {
        case let .browser(id):
            guard !useCompactTabs else { return nil }
            guard let title = model.browserTitles[id], !title.isEmpty else { return nil }
            return title.count > 20 ? String(title.prefix(20)) + "..." : title
        case let .editor(id):
            guard let path = model.editorFilePaths[id] else { return nil }
            let name = (path as NSString).lastPathComponent
            return name.count > 20 ? String(name.prefix(20)) + "..." : name
        default:
            return nil
        }
    }

    private func tabIcon(_ tab: WorkspaceTab) -> String {
        tab.kind.icon
    }

    private func closeableTabShortcut(_ tab: WorkspaceTab) -> String? {
        guard tab.isCloseable,
              let idx = model.tabs.firstIndex(of: tab),
              idx < 9 else { return nil }
        return "\(idx + 1)"
    }

    private func tabShortcut(_ tab: WorkspaceTab) -> String? {
        tab.kind.shortcutBadge
    }

    private func addTerminal() {
        _ = model.addTerminal()
    }

    private func addBrowser() {
        startRunIfNeeded()
        _ = model.addBrowser()
    }

    /// Starts the dev server when the browser asks for it — a browser tab with
    /// nothing serving it is a page that cannot load.
    ///
    /// Opening starts the run; closing does not stop it. That asymmetry is the
    /// point: a browser tab is one view onto a running server, and the last one
    /// closing says nothing about whether the server is still wanted. Only the
    /// Execution tab's close stops a run — see
    /// `ProcessCompose.RunSession.closingTabStopsRun`.
    private func startRunIfNeeded() {
        guard sessionMode != .waitingForTools, !appEnv.isDetecting else { return }
        // Asked before the port status, because the port status cannot answer
        // it. `Port.Status` stays `.none` whenever `RunLauncher.executableURL()`
        // is nil — the missing-helper state the Execution tab already warns
        // about — and for the whole window before `atelier-run` writes its first
        // snapshot. So a live run reads as "nothing is serving this", and every
        // New Browser killed the dev stack and relaunched it.
        guard !session.runStarted else { return }
        guard portDetector.status == .none else { return }
        // `startRun`, not `restartRun`: with a run already excluded the two are
        // the same call — `RunSession.restart` only stops what is running — and
        // naming the one that can happen is what keeps a reader from concluding
        // this path is allowed to stop a run.
        startRun()
    }

    /// The cheap half of `restore`'s preconditions, asked before the expensive
    /// one. `runStartContext` goes through `StartContextResolver`, which on the
    /// process-compose branch parses the config's YAML, reads the selection
    /// store and calls `ensureSocketDirectory` — and both callers here fire on
    /// every `.onAppear` and every tool-detection change, most often with a run
    /// already up or tmux off. `RunSession.restore` asks these again and is
    /// still the authority; this only keeps the filesystem work behind them,
    /// the way the guard it replaced did.
    private var mayRestoreRun: Bool {
        !session.runStarted && useTmux
    }

    /// Everything the run session needs that only this view can resolve.
    ///
    /// **Nil is the whole of "there is nothing to run", and it is resolved
    /// exactly once here.** The command comes from `StartContextResolver`, which
    /// reads the stored `RunCommandPlan` and the execute checklist — the two
    /// halves of the one decision the Start button is enabled on. Handing the
    /// session a non-optional command is what makes `restart`'s old hazard
    /// structural rather than a guard somebody has to remember: it cannot stop
    /// a run and then decline to start one, because there is no optional left
    /// to decline on.
    ///
    /// The tmux context is `nil` unless this run will really be wrapped, so the
    /// session records what it actually started in. That is what lets `stop()`
    /// kill the right session with no view mounted and no live tmux read — the
    /// path `close_tab(kind: "execution")` takes.
    private var runStartContext: ProcessCompose.RunSession.StartContext? {
        let tmux: ProcessCompose.RunSession.TmuxContext? = if useTmux, let tmuxPath = appEnv.toolStatus.tmux.path {
            ProcessCompose.RunSession.TmuxContext(
                path: tmuxPath,
                sessionName: TmuxSession.sessionName(workstreamID: workstreamID, role: "run")
            )
        } else {
            nil
        }
        return ProcessCompose.StartContextResolver.context(
            resolution: resolved,
            inputs: ProcessCompose.StartContextResolver.Inputs(
                workstreamID: workstreamID,
                workingDirectory: workingDirectory,
                environment: runEnvironmentVars,
                launcherPath: RunLauncher.executableURL()?.path,
                tmux: tmux,
                shell: CommandBuilder.userShell
            ),
            // The view always honours the user's checklist. Only IPC scopes a
            // run per call.
            processes: nil
        )
    }

    /// Start. The socket reclaim, the generation bump, the launch log and the
    /// surface preload are all `ProcessCompose.RunSession`'s; this resolves what
    /// to run and hands it over.
    private func startRun() {
        guard let context = runStartContext else { return }
        session.start(context)
    }

    private func stopRun() {
        session.stop()
    }

    /// Rerun: the session stops what is running and goes back through Start.
    ///
    /// The guard stays here because the resolution does: without a command
    /// there is nothing to hand over, and a Rerun that stopped the run and then
    /// declined to start one is a Stop wearing Rerun's label.
    private func restartRun() {
        guard let context = runStartContext else { return }
        session.restart(context)
    }

    /// Whether this workstream's run is a process-compose run, and so has a
    /// control socket worth polling. Read off the already-resolved dev command
    /// rather than re-locating the config, because this is read per render (via
    /// `tabContent`'s `.execution` case) and locating stats the filesystem.
    ///
    /// `StartContextResolver.command`'s process-compose branch requires this to be true
    /// first, so the two cannot disagree about whether process-compose is in
    /// play. This can still be true while `resolveBinary()` fails — a config
    /// was detected, there is just nothing to run it with — and in that state
    /// the resolver now returns **nil**, so Start reports that no command is
    /// available and this table simply never gets a run to poll.
    ///
    /// A previous version of this comment reasoned about that state and
    /// concluded it "does not violate the invariant this guards", on the
    /// grounds that the worst case was a table reading "Nothing running."
    /// **That was wrong, and the error was in what it measured.** The invariant
    /// that matters is not about the table: it is that the un-`-n`'d
    /// `process-compose up -U -f <files>` string is never executed. Back then
    /// the resolution did fall through to exactly that string when the
    /// binary was unresolvable, which ran `dispose` with no
    /// approval — and `scriptCommand` wrapped it in `$SHELL -lic`, so PATH
    /// resolved the very binary `resolveBinary` had just failed to find.
    /// Reasoning about the process table hid that for a whole review round.
    /// `ProcessCompose.RunCommandPlan` now holds the invariant structurally; this property is
    /// only about whether there is a socket worth polling.
    ///
    /// It used to `&&` a `ProcessCompose.Settings.isEnabled` read onto this,
    /// belt-and-braces over the source check rather than load-bearing. There is
    /// no switch to read any more: process-compose is a requirement, so the
    /// source is the whole question.
    private var usesProcessCompose: Bool {
        resolved.usesProcessCompose
    }

    /// Polls the control socket exactly while a process-compose run is up.
    ///
    /// Stays in the view because it reads `usesProcessCompose`, which comes off
    /// the view-owned resolver, and drives a `@StateObject` table the view
    /// owns. Driven from `.onChange(of: session.runStarted)` rather than from
    /// the start and stop paths, because the tmux restore sets that flag
    /// without going through either.
    @MainActor
    private func syncProcessPolling() {
        if session.runStarted, usesProcessCompose {
            processTable.startPolling()
        } else {
            processTable.stopPolling()
        }
    }

    /// Re-reads ports.yaml and resolves it for this worktree.
    ///
    /// Still called from `startWorkspace`, synchronously and before
    /// `preloadSurfaces`: the plan feeds every surface's environment, and a
    /// surface's environment is never compared after creation.
    private func refreshPortPlan() {
        session.refreshPortPlan(
            projectDirectory: projectDirectory,
            workingDirectory: workingDirectory
        )
    }

    /// Restores `runStarted` from a run session already alive in tmux —
    /// survives relaunch, or a session started before this container existed.
    ///
    /// Driven from here rather than from the Execution tab because it must run
    /// before the user ever opens that tab: on launch (once tool detection has
    /// resolved whether tmux is usable) and whenever detection state changes.
    /// The decision itself, and the command assembly behind it, are
    /// `ProcessCompose.RunSession.restore`'s; the guards make re-invocation
    /// harmless on both sides.
    private func restoreRunState() {
        guard mayRestoreRun, let context = runStartContext else { return }
        session.restore(context)
    }

    private func openEditor() {
        addEditor()
    }

    /// Show the Changes tab, reopening it first if the user closed it.
    private func addChanges() {
        model.activateSingleton(.changes)
    }

    private func addEditor(filePath: String? = nil) {
        // Create bridge before adding the tab — never during body evaluation
        createEditorBridgeIfNeeded()
        _ = model.addEditor(filePath: filePath)
        // `startFileTreeWatcherIfNeeded` is deliberately not called here: the
        // watcher follows `model.hasEditorTabs`, which this has just changed.
    }

    private func startFileTreeWatcherIfNeeded() {
        guard directoryWatcher == nil else { return }
        refreshFileTree()
        directoryWatcher = DirectoryWatcher(path: workingDirectory) { [self] in
            debounceRefreshFileTree()
        }
    }

    private func debounceRefreshFileTree() {
        refreshDebounceTask?.cancel()
        refreshDebounceTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            refreshFileTree()
        }
    }

    private func refreshFileTree() {
        refreshGeneration += 1
        let gen = refreshGeneration
        let currentTree = fileTree
        DispatchQueue.global(qos: .userInitiated).async {
            let tree: [FileNode] = if currentTree.isEmpty {
                FileNode.buildShallowTree(rootPath: workingDirectory)
            } else {
                FileNode.refreshLoadedNodes(in: currentTree, rootPath: workingDirectory)
            }
            let statuses = Git.Operations.fileStatuses(at: workingDirectory)
            DispatchQueue.main.async {
                guard gen == refreshGeneration else { return }
                fileTree = tree
                gitFileStatuses = Git.FileStatusProvider(fileStatuses: statuses)
            }
        }
    }

    private func expandFileTreeFolder(_ relativePath: String) {
        if let node = FileNode.findNode(atPath: relativePath, in: fileTree), node.isLoaded {
            return
        }
        let gen = refreshGeneration
        let root = workingDirectory
        DispatchQueue.global(qos: .userInitiated).async {
            let children = FileNode.loadChildren(atRelativePath: relativePath, rootPath: root)
            DispatchQueue.main.async {
                guard gen == refreshGeneration else { return }
                fileTree = FileNode.insertChildren(children, atPath: relativePath, in: fileTree)
            }
        }
    }

    private func stopFileTreeWatcher() {
        refreshGeneration += 1
        directoryWatcher?.stop()
        directoryWatcher = nil
        fileTree = []
        gitFileStatuses = Git.FileStatusProvider()
        // The Monaco bridge is deliberately untouched here: it lives on
        // WorkspaceModel (model.editorBridge) precisely so closing the
        // last editor tab never tears down the ~17 MB WebView.
    }

    private func createEditorBridgeIfNeeded() {
        guard model.editorBridge == nil else { return }
        let bridge = model.ensureEditorBridge()
        // `weak`, not a strong capture: the model owns the bridge, the bridge owns
        // this closure, so a strong `model` here would retain a whole Monaco
        // WebView per workstream forever.
        bridge.onContentChanged = { [weak model] modelId, dirty in
            guard let model, let uuid = UUID(uuidString: modelId) else { return }
            model.editorDirtyState[uuid] = dirty
        }
        // Types the selection into the Coding Agent's surface without submitting.
        // `sendText` no-ops if that surface was never opened, the same quiet
        // fallback every other terminal-injection caller in the app relies on.
        bridge.onPasteToAgent = { [surfaceCache, workstreamID] text in
            surfaceCache.sendText(to: workstreamID, text: text)
        }
    }

    private func createDiffBridgeIfNeeded() {
        model.ensureDiffBridge()
    }

    private func closeTab(_ tab: WorkspaceTab) {
        if case let .editor(id) = tab, model.editorDirtyState[id] == true {
            confirmCloseEditor(tab: tab, id: id)
            return
        }
        forceCloseTab(tab)
    }

    private func confirmCloseEditor(tab: WorkspaceTab, id: UUID) {
        // The fallback is localized and the expression stays a `String`: it is
        // substituted into the `%@` of the `NSLocalizedString` format below, so
        // the surrounding sentence was already localized and this was the one
        // unlocalized half of it.
        let fileName = (model.editorFilePaths[id] as? NSString)?.lastPathComponent
            ?? NSLocalizedString("file", comment: "Stand-in for a file name in the unsaved-changes alert")
        let alert = NSAlert()
        alert.messageText = String(
            format: NSLocalizedString("Do you want to save changes to \"%@\"?", comment: ""),
            fileName
        )
        alert.informativeText = NSLocalizedString("Your changes will be lost if you don't save them.", comment: "")
        alert.addButton(withTitle: NSLocalizedString("Save", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Don't Save", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
        alert.alertStyle = .warning

        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            // Save then close — async to wait for bridge.getContent()
            Task {
                if let bridge = model.editorBridge,
                   let relativePath = model.editorFilePaths[id]
                {
                    let fullPath = (workingDirectory as NSString)
                        .appendingPathComponent(relativePath)
                    // A nil result means this bridge never opened the model.
                    // There is nothing to write, but the close must still
                    // happen — a Save the user asked for can never silently
                    // do nothing.
                    if let content = await bridge.getContent(modelId: id.uuidString) {
                        do {
                            try content.write(toFile: fullPath, atomically: true, encoding: .utf8)
                        } catch {
                            let errorAlert = NSAlert(error: error)
                            errorAlert.runModal()
                            return
                        }
                    }
                }
                forceCloseTab(tab)
            }
        case .alertSecondButtonReturn:
            // Don't save, just close
            forceCloseTab(tab)
        default:
            // Cancel — do nothing
            break
        }
    }

    private func forceCloseTab(_ tab: WorkspaceTab) {
        // The model drops the tab and moves the selection to a neighbour; the
        // view is left to tear down the resources the tab was holding.
        guard model.removeTab(tab) else { return }

        switch tab {
        case let .terminal(id):
            surfaceCache.removeSurface(for: id)
        case let .browser(id):
            surfaceCache.removeWebView(for: id)
        case let .editor(id):
            model.editorBridge?.closeModel(modelId: id.uuidString)
        default:
            break
        }
        // Which tab's close stops the run is one rule, and it lives on the
        // session with the run it stops. Outside the switch because it is not
        // per-tab teardown: the run is a workstream-wide thing that exactly one
        // tab owns. `close_tab(kind: "execution")` over IPC now reaches the same
        // call, which is why that tool no longer has to refuse.
        session.stopIfTabOwnsRun(tab)
    }

    private func moveCustomTab(to targetTab: WorkspaceTab) {
        guard let currentDraggedTab = draggedCustomTab else { return }
        model.moveTab(dragging: currentDraggedTab, to: targetTab)
        draggedCustomTab = nil
    }

    @MainActor
    private func startWorkspace(defaultBranch: String) {
        self.defaultBranch = defaultBranch
        quickActionRunner.onSuccess = { action in
            appEnv.refreshWorktreeState(for: workingDirectory, projectDirectory: projectDirectory)
            if let branch = appEnv.branchName(for: workingDirectory) {
                if action == .closePR {
                    appEnv.clearBranchPR(for: projectDirectory, branch: branch)
                }
                if action == .createPR || action == .closePR {
                    appEnv.refreshGitHubInfo(for: projectDirectory, branch: branch)
                }
            }
        }
        appEnv.refreshWorktreeState(for: workingDirectory, projectDirectory: projectDirectory)
        rebuildClaudeCommand()
        refreshPortPlan()
        // The resolution `init` produced is already on screen; this is the
        // ordinary "the world may have moved" refresh, and it is off the actor.
        processComposeResolver.refresh(override: devCommandOverride)
        surfaceCache.respawnableIDs.insert(claudeID)
        preloadSurfaces()
        // Eagerly create the Monaco bridge so it's ready when the user opens
        // an editor tab. The WKWebView is created lazily when MonacoEditorView
        // enters the tree (it needs a real container to avoid 0x0 initialization).
        createEditorBridgeIfNeeded()
        createDiffBridgeIfNeeded()
        surfaceCache.updateOcclusion(visibleSurfaceIDs: visibleSurfaceIDs)
    }

    /// Pre-create terminal surfaces so they start running before their tab is visible.
    private func preloadSurfaces() {
        guard sessionMode != .waitingForTools else { return }
        guard let app = TerminalApp.shared.app else { return }
        if let cmd = cachedClaudeCommand {
            _ = surfaceCache.ensureSurface(
                for: claudeID,
                app: app,
                workingDirectory: workingDirectory,
                command: cmd,
                environmentVars: envVars
            )
        }
    }

    /// Env vars for surfaces that are not the Coding Agent: the run session and
    /// the base for terminal tabs. Clears tmux vars to prevent
    /// inheritance, and the Agent surface's id — a tab that kept it would claim
    /// the Agent's pane as its nudge target, which is the exact misdelivery the
    /// per-surface marker exists to prevent.
    private var terminalEnvVars: [String: String] {
        var vars = envVars
        vars["TMUX"] = ""
        vars["TMUX_PANE"] = ""
        vars.removeValue(forKey: "ATELIER_SURFACE_ID")
        return vars
    }

    /// Env vars for one terminal tab, carrying that tab's own surface id.
    ///
    /// An agent the user starts by hand in a tab can then be messaged *and*
    /// nudged in its own pane, instead of being pull-only for want of an
    /// address. The run surface deliberately stays on the plain
    /// `terminalEnvVars` above: nothing there reads an inbox, so nothing should
    /// be typed into it.
    private func terminalEnvVars(for surfaceID: UUID) -> [String: String] {
        var vars = terminalEnvVars
        vars["ATELIER_SURFACE_ID"] = surfaceID.uuidString
        return vars
    }

    /// Env vars for the Coding Agent surface.
    private var envVars: [String: String] {
        var vars = workspaceEnvironmentVariables(
            workstreamID: workstreamID,
            projectName: projectName,
            workstreamName: workstreamName,
            projectDirectory: projectDirectory,
            workingDirectory: workingDirectory,
            port: workstreamPort,
            defaultBranch: defaultBranch,
            slot: slot,
            portPlan: session.portPlan
        )
        // claudeID is the workstream id, so the Agent surface addresses itself
        // the same way every other surface does.
        vars["ATELIER_SURFACE_ID"] = claudeID.uuidString
        return vars
    }

    /// Run the project's initialization steps against this worktree again.
    ///
    /// Deliberately no preconditions of its own. Every reason initialization
    /// might do nothing — no `initialization.yaml`, one that could not be read,
    /// one declaring no steps — is `Initialization.Config.Load`'s to decide and
    /// report as a `.completedWithNote` the Info row renders. Guarding here
    /// would trade that explanation for a button that silently does nothing, in
    /// the one state where the user most needs to be told why.
    private func rerunInitialization() {
        let id = workstreamID
        let project = projectDirectory
        let worktree = workingDirectory
        // Copied out for the same reason as the paths above: capturing a
        // stored property would capture the whole view into the Task.
        let capturedProjectName = projectName
        let capturedWorkstreamName = workstreamName
        let capturedSlot = slot
        Task {
            await Initialization.Runner.shared.run(
                workstreamID: id,
                projectName: capturedProjectName,
                workstreamName: capturedWorkstreamName,
                projectPath: project,
                worktreePath: worktree,
                slot: capturedSlot
            )
        }
    }

    /// `LocalizedStringKey`, not `String`: a `String` binds `Text`'s
    /// `StringProtocol` overload, which renders verbatim, so the three literals
    /// the call sites pass never reached the strings file however they were
    /// spelled there.
    private func terminalLoadingView(message: LocalizedStringKey) -> some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Tab button

private struct WorkspaceTabButton: View {
    let tab: WorkspaceTab
    let label: String?
    let icon: String
    var shortcut: String?
    let isActive: Bool
    var isDirty: Bool = false
    let onSelect: () -> Void
    var onClose: (() -> Void)?

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 4) {
            if isDirty {
                Circle()
                    .fill(Color.primary.opacity(0.6))
                    .frame(width: 6, height: 6)
            }
            Image(systemName: icon)
                .font(.system(size: 11))
            if let label {
                Text(label)
                    .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                    .lineLimit(1)
            }
            if let shortcut {
                (Text(Image(systemName: "command")) + Text(shortcut))
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
            }
            if let onClose, isHovering || isActive {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 14, height: 14)
                    .background(Color.primary.opacity(0.1))
                    .clipShape(Circle())
                    .onTapGesture(perform: onClose)
                    .accessibilityLabel("Close tab")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(isActive ? Color.accentColor.opacity(0.15) : (isHovering ? Color.primary.opacity(0.05) : .clear))
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .foregroundStyle(isActive ? .primary : .secondary)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { isHovering = $0 }
    }
}

/// One singleton tab's quick-add button, as data.
///
/// The tab bar's trailing group holds two kinds of button and the divider
/// between them says so: everything in `all` reopens a tab there is exactly
/// one of, everything after the divider adds another of a kind there can be
/// many of. A new singleton kind is one entry here and nothing else — the
/// buttons and the divider both read the list, so neither can be added
/// without the other.
private struct SingletonQuickAdd {
    let tab: WorkspaceTab
    /// Spelled out rather than derived from the kind's label: a key built by
    /// interpolation is a key `genstrings` cannot see.
    let tooltip: String

    static let all: [SingletonQuickAdd] = [
        SingletonQuickAdd(tab: .changes, tooltip: NSLocalizedString("Show Changes", comment: "Tab bar button tooltip")),
        SingletonQuickAdd(tab: .execution, tooltip: NSLocalizedString("Show Execution", comment: "Tab bar button tooltip")),
        SingletonQuickAdd(tab: .verification, tooltip: NSLocalizedString("Show Verification", comment: "Tab bar button tooltip")),
        SingletonQuickAdd(tab: .whiteboard, tooltip: NSLocalizedString("Show Whiteboard", comment: "Tab bar button tooltip")),
    ]
}

private struct TabBarActionButton: View {
    let icon: String
    let tooltip: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundStyle(isHovering ? Color.primary : Color.primary.opacity(0.75))
                .padding(.horizontal, 6)
                .frame(minHeight: 24)
                .background(isHovering ? Color.primary.opacity(0.08) : .clear)
                .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.borderless)
        .onHover { isHovering = $0 }
        .help(tooltip)
    }
}

private struct WorkspaceTabDropDelegate: DropDelegate {
    let onDropTab: () -> Void

    func validateDrop(info _: DropInfo) -> Bool {
        true
    }

    func performDrop(info _: DropInfo) -> Bool {
        onDropTab()
        return true
    }
}

/// The pull request's state, at a glance, and a click that opens it.
///
/// Deliberately separate from `GitHubActionMenu` beside it: the menu answers
/// "what is the next thing to do", which is a fact about the *worktree*, and
/// this answers "what state is the PR in", which is a fact about the *branch*.
/// That is also why this is the only surface for a merged PR — `primaryAction`
/// returns nil once there is nothing left to do, so the menu disappears and
/// this badge is what is left.
///
/// Not unified with `ProjectSidebar`'s `PRBadge`: the shared part is the colour
/// and glyph lookup in `GitHubPRStatusStyle.swift`, and each surface draws for
/// its own row height.
private struct PRStatusBadge: View {
    let pr: GitHub.PR

    var body: some View {
        if let url = URL(string: pr.url) {
            let prColor = pr.status.color
            Button(action: { NSWorkspace.shared.open(url) }) {
                HStack(spacing: 4) {
                    Image(systemName: pr.status.symbolName)
                        .font(.system(size: 11))
                    if pr.checks != .none {
                        Image(systemName: pr.checks.symbolName)
                            .font(.system(size: 9))
                            .foregroundStyle(pr.checks.color)
                    }
                    Text(verbatim: "#\(pr.number)")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(prColor.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .foregroundStyle(prColor)
            }
            .buttonStyle(.borderless)
            .help(pr.title)
            .accessibilityLabel(Text(verbatim: "Pull request #\(pr.number)"))
            .accessibilityHint(pr.title)
        }
    }
}

private struct GitHubActionMenu: View {
    @ObservedObject var runner: QuickAction.Runner
    let claudePath: String?
    let ghPath: String?
    let workingDirectory: String
    let branchName: String?
    let bypassPermissions: Bool
    let worktreeState: Worktree.State
    let hasGitHubRemote: Bool
    let branchPR: GitHub.PR?

    /// Read through `GitHub.PR.status`, never off `state` — the raw string is
    /// case-sensitive where `status` folds case, and folding `isDraft` in is
    /// what stops a draft being answered as an ordinary open PR anywhere it
    /// matters. `PRStatusBadge` already takes the colour and symbol from it.
    private var prStatus: GitHub.PR.Status? {
        branchPR?.status
    }

    /// A draft counts, deliberately: it is open, and the work it needs next —
    /// commit, push — is the work an open PR needs. Only the *badge* draws the
    /// two differently, which is the distinction `GitHubPRStatusStyle` exists
    /// for.
    private var hasOpenPR: Bool {
        prStatus == .open || prStatus == .draft
    }

    private var isMerged: Bool {
        prStatus == .merged
    }

    /// Whether this branch has no pull request at all, which is what gates
    /// Create PR — distinct from having one that is closed or merged.
    private var hasNoPR: Bool {
        branchPR == nil
    }

    /// The most relevant next action to move the workflow forward.
    ///
    /// Opening the PR is deliberately not one of them: `PRStatusBadge` sits two
    /// points away in the same toolbar group and is the affordance for that, so
    /// offering it here as well would put `#3306` beside `Open #3306`. The
    /// consequence is that an open PR over a clean tree leaves nothing here at
    /// all — the badge is the whole surface, and Close PR is reached from the
    /// command palette, which carries every `QuickAction` regardless of repo
    /// state for exactly this reason.
    private var primaryAction: QuickAction? {
        if isMerged {
            return nil
        }
        if hasOpenPR {
            if worktreeState.hasUncommittedChanges {
                return .commit
            }
            if worktreeState.hasUnpushedCommits, worktreeState.hasRemote {
                return .push
            }
        }
        if hasNoPR, hasGitHubRemote, worktreeState.hasBranchCommits {
            return .createPR
        }
        if worktreeState.hasUncommittedChanges {
            return .commit
        }
        if worktreeState.hasUnpushedCommits, worktreeState.hasRemote {
            return .push
        }
        return nil
    }

    /// Secondary actions shown in the dropdown, excluding the primary.
    private var secondaryActions: [QuickAction] {
        guard let primary = primaryAction else { return [] }
        var actions: [QuickAction] = []

        if worktreeState.hasUncommittedChanges {
            actions.append(.commit)
        }
        if worktreeState.hasUnpushedCommits, worktreeState.hasRemote {
            actions.append(.push)
        }
        if hasNoPR, hasGitHubRemote, worktreeState.hasBranchCommits {
            actions.append(.createPR)
        }
        if hasOpenPR {
            actions.append(.closePR)
        }

        return actions.filter { $0 != primary }
    }

    private var isRunning: Bool {
        if case .running = runner.state {
            return true
        }
        return false
    }

    private func isRunningAction(_ action: QuickAction) -> Bool {
        if case let .running(a) = runner.state {
            return a == action
        }
        return false
    }

    private func resultState(for action: QuickAction) -> QuickAction.State? {
        switch runner.state {
        case let .succeeded(a) where a == action: runner.state
        case let .failed(a) where a == action: runner.state
        default: nil
        }
    }

    private func disabledReason(for action: QuickAction) -> String? {
        QuickAction.unavailableReason(
            for: action,
            claudeInstalled: claudePath != nil,
            ghInstalled: ghPath != nil,
            bypassPermissions: bypassPermissions
        )
    }

    private func runAction(_ action: QuickAction) {
        guard disabledReason(for: action) == nil else { return }
        runner.run(
            action: action,
            claudePath: claudePath,
            ghPath: ghPath,
            workingDirectory: workingDirectory,
            branchName: branchName
        )
    }

    @ViewBuilder
    private func label(for action: QuickAction) -> some View {
        if isRunningAction(action) {
            ProgressView()
                .controlSize(.mini)
        } else if case .succeeded = resultState(for: action) {
            Label(action.label, systemImage: "checkmark.circle.fill")
                .labelStyle(.titleAndIcon)
                .foregroundStyle(.green)
        } else if case .failed = resultState(for: action) {
            Label(action.label, systemImage: "xmark.circle.fill")
                .labelStyle(.titleAndIcon)
                .foregroundStyle(.red)
        } else {
            Label(action.label, systemImage: action.icon)
                .labelStyle(.titleAndIcon)
        }
    }

    var body: some View {
        if let primary = primaryAction {
            let secondary = secondaryActions
            if secondary.isEmpty {
                Button { runAction(primary) } label: { label(for: primary) }
                    .disabled(isRunning || disabledReason(for: primary) != nil)
                    .help(primaryHelp(primary))
            } else {
                Menu {
                    ForEach(secondary) { action in
                        Button { runAction(action) } label: {
                            Label(action.label, systemImage: action.icon)
                        }
                        .disabled(isRunning || disabledReason(for: action) != nil)
                    }
                } label: {
                    label(for: primary)
                } primaryAction: {
                    runAction(primary)
                }
                .disabled(isRunning)
                .menuIndicator(.hidden)
                .help(primaryHelp(primary))
            }
        }
    }

    private func primaryHelp(_ action: QuickAction) -> String {
        disabledReason(for: action) ?? action.label
    }
}

/// Names the tab strip's ScrollView frame, so the content's `minX` measured against it says
/// how far the strip has been scrolled rather than where it sits on screen. A file-level
/// constant because `ScrollableTabStrip` is generic, and a generic type cannot hold a static
/// stored property.
private let tabStripScrollSpace = "workspaceTabStrip"

/// A pixel of slack at each end of the tab strip. The reported offset settles on fractional
/// values, so comparing against a bare zero leaves the left arrow drawn at rest and the
/// right arrow drawn at the far end.
private let tabStripScrollEpsilon: CGFloat = 1

private struct ScrollableTabStrip<TabContent: View>: View {
    let tabs: [WorkspaceTab]
    let activeTab: WorkspaceTab
    @ViewBuilder let tabButton: (WorkspaceTab) -> TabContent

    @State private var contentOverflows = false
    @State private var scrollOffset: CGFloat = 0
    @State private var contentWidth: CGFloat = 0
    @State private var viewportWidth: CGFloat = 0

    private var canScrollLeft: Bool {
        scrollOffset > tabStripScrollEpsilon
    }

    private var canScrollRight: Bool {
        scrollOffset < contentWidth - viewportWidth - tabStripScrollEpsilon
    }

    var body: some View {
        HStack(spacing: 0) {
            if contentOverflows, canScrollLeft {
                scrollArrow(direction: .left)
            }

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(tabs, id: \.self) { tab in
                            tabButton(tab)
                                .id(tab)
                        }
                    }
                    .background(GeometryReader { geo in
                        Color.clear
                            .preference(key: ContentWidthKey.self, value: geo.size.width)
                            // How far the content has been dragged out of the viewport's
                            // leading edge. Nothing wrote `scrollOffset` before this, so
                            // it sat at its initial 0 for the life of the view: the left
                            // arrow never appeared at any scroll position and the right
                            // arrow never went away at the end of the strip.
                            .preference(
                                key: ScrollOffsetKey.self,
                                value: -geo.frame(in: .named(tabStripScrollSpace)).minX
                            )
                    })
                }
                .coordinateSpace(name: tabStripScrollSpace)
                .onPreferenceChange(ContentWidthKey.self) { width in
                    contentWidth = width
                    checkOverflow()
                }
                .onPreferenceChange(ScrollOffsetKey.self) { offset in
                    scrollOffset = offset
                }
                .background(GeometryReader { geo in
                    Color.clear
                        .onAppear { viewportWidth = geo.size.width; checkOverflow() }
                        .onChange(of: geo.size.width) { _, new in viewportWidth = new; checkOverflow() }
                })
                .onChange(of: activeTab) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(activeTab, anchor: .center)
                    }
                }
            }

            if contentOverflows, canScrollRight {
                scrollArrow(direction: .right)
            }
        }
    }

    private enum ScrollDirection {
        case left, right
    }

    /// An indicator, not a control: it says there are more tabs that way, and the strip is
    /// scrolled by dragging it or by `.onChange(of: activeTab)` above. It was a `Button` with
    /// an empty action, so it drew press feedback and took a place in the keyboard and
    /// accessibility order for a click that did nothing. The frame is kept so the strip's
    /// layout does not move.
    private func scrollArrow(direction: ScrollDirection) -> some View {
        Image(systemName: direction == .left ? "chevron.left" : "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 16, height: 20)
    }

    private func checkOverflow() {
        contentOverflows = contentWidth > viewportWidth + 1
    }
}

private struct ContentWidthKey: PreferenceKey {
    nonisolated(unsafe) static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct ScrollOffsetKey: PreferenceKey {
    nonisolated(unsafe) static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

// MARK: - SingleTerminalView

struct SingleTerminalView: View {
    let surfaceID: UUID
    let workingDirectory: String
    var command: String?
    var initialInput: String?
    var isFocused: Bool = true
    var environmentVars: [String: String] = [:]

    @EnvironmentObject var surfaceCache: TerminalSurfaceCache

    var body: some View {
        if let failedCommand = surfaceCache.failedSurfaces[surfaceID] {
            SurfaceErrorView(command: failedCommand) {
                surfaceCache.retrySurface(for: surfaceID)
            }
        } else {
            GeometryReader { geo in
                TerminalSurfaceView(
                    surfaceID: surfaceID,
                    workingDirectory: workingDirectory,
                    command: command,
                    initialInput: initialInput,
                    isFocused: isFocused,
                    environmentVars: environmentVars,
                    size: geo.size
                )
            }
        }
    }
}

private struct SurfaceErrorView: View {
    let command: String
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text("Terminal failed to start")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text(command)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.tertiary)
                .lineLimit(3)
                .truncationMode(.middle)
                .padding(.horizontal, 40)
            Button("Retry", action: onRetry)
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct TerminalSurfaceView: NSViewRepresentable {
    let surfaceID: UUID
    let workingDirectory: String
    var command: String?
    var initialInput: String?
    var isFocused: Bool = true
    var environmentVars: [String: String] = [:]
    var size: CGSize

    @EnvironmentObject var surfaceCache: TerminalSurfaceCache

    func makeNSView(context _: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        return container
    }

    func updateNSView(_ container: NSView, context _: Context) {
        guard let app = TerminalApp.shared.app else { return }

        let terminalView = surfaceCache.surface(
            for: surfaceID,
            app: app,
            workingDirectory: workingDirectory,
            command: command,
            initialInput: initialInput,
            environmentVars: environmentVars
        )

        let isAttaching = terminalView.superview !== container
        if isAttaching {
            terminalView.removeFromSuperview()
            container.subviews.forEach { $0.removeFromSuperview() }
            container.addSubview(terminalView)
            terminalView.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                terminalView.topAnchor.constraint(equalTo: container.topAnchor),
                terminalView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                terminalView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                terminalView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            ])
        }

        // Explicitly push the SwiftUI-measured size to the Ghostty surface.
        // SwiftUI does not reliably call NSView.setFrameSize on resize
        // (see Ghostty SurfaceView.swift:613-616), so we drive it from
        // the GeometryReader instead.
        if terminalView.window != nil {
            terminalView.notifySizeChanged(size)
        }

        // Only on attach. `updateNSView` also runs on every geometry change and
        // every surface-cache publish — a respawn in any workstream, a retry, a
        // verification start — and claiming on each of those pulled the
        // keyboard out of the palette or a rename field into the agent's input.
        // An explicit ask (⌘↩, a sidebar click) goes through `.focusAgent`.
        if isAttaching {
            let isFocused = isFocused
            DispatchQueue.main.async {
                guard let window = terminalView.window else { return }
                let responderIsFieldEditor = (window.firstResponder as? NSTextView)?.isFieldEditor == true
                guard TerminalFocusPolicy.shouldClaimFocus(
                    isAttaching: isAttaching,
                    isFocused: isFocused,
                    responderIsFieldEditor: responderIsFieldEditor
                ) else { return }
                window.makeFirstResponder(terminalView)
            }
        }
    }
}

/// When a terminal surface's view takes the keyboard without being asked.
///
/// `isFocused` is a request, not a state: every call site passes `true`, so
/// there is no false→true edge to react to and none is tracked. What is left is
/// the attach — the surface moving into this view's container, which is a tab
/// or workstream switch, or a respawn on screen — and even that yields to a
/// field editor, because a text field with the keyboard is the user typing.
enum TerminalFocusPolicy {
    static func shouldClaimFocus(isAttaching: Bool, isFocused: Bool, responderIsFieldEditor: Bool) -> Bool {
        isAttaching && isFocused && !responderIsFieldEditor
    }
}

// MARK: - Surface cache

extension Notification.Name {
    static let terminalTabExited = Notification.Name("atelier.terminalTabExited")
}

@MainActor
final class TerminalSurfaceCache: ObservableObject {
    private var surfaces: [UUID: TerminalView] = [:]
    private var surfaceParams: [UUID: SurfaceParams] = [:]
    private var webViews: [UUID: WKWebView] = [:]
    /// One whiteboard host per workstream, beside its `WorkspaceModel` and
    /// `RunSession` and for the same reason: the board, and anything still
    /// saving, has to survive the view that shows it going away.
    private var whiteboardHosts: [UUID: Whiteboard.Host] = [:]
    private var quickActionRunners: [UUID: QuickAction.Runner] = [:]
    private var workspaceModels: [UUID: WorkspaceModel] = [:]
    /// One run session per workstream, beside its `WorkspaceModel` and for the
    /// same reason: the run has to survive the view that drives it.
    private var runSessions: [UUID: ProcessCompose.RunSession] = [:]
    /// How this cache reaches the terminal app, for the one thing in it that
    /// needs one: the surface-creating closure handed to a `RunSession`.
    ///
    /// **Injected only by tests, and not a style choice.** Every other surface
    /// this type makes is asked for with an app the *caller* already resolved,
    /// so nothing here ever touched `TerminalApp.shared` — and touching it
    /// initializes libghostty, which a unit-test host cannot do and dies trying.
    /// A run session outlives the view, so its surface closure cannot take the
    /// app from a caller the way the rest do; this is what keeps the cache
    /// constructible in a test that then starts a run.
    var terminalApp: () -> ghostty_app_t? = { TerminalApp.shared.app }
    /// Surface IDs that should respawn when closed (e.g., the agent).
    var respawnableIDs: Set<UUID> = []
    /// Guards against concurrent respawns for the same surface ID.
    private var respawning = Set<UUID>()
    /// Surface IDs where creation failed, with the command that was attempted.
    private(set) var failedSurfaces: [UUID: String] = [:]
    /// Tracks when each surface was created, for detecting immediate process death.
    private var creationTimes: [UUID: Date] = [:]
    /// Surfaces created outside the view, running a command the view did not
    /// choose. See `seedSurface` and the adoption branch in `ensureSurface`.
    private var seededSurfaces: Set<UUID> = []
    /// Surfaces that died within this interval after creation are treated as launch failures.
    private static let healthCheckWindow: TimeInterval = 2.0

    struct SurfaceParams {
        let workingDirectory: String
        let command: String?
        let initialInput: String?
        let environmentVars: [String: String]
    }

    init() {
        NotificationCenter.default.addObserver(
            forName: .terminalSurfaceClosed,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self, let closedView = notification.object as? TerminalView else { return }
            Task { @MainActor in
                self.handleSurfaceClosed(closedView)
            }
        }
    }

    /// Marks surfaces in the given set as visible; all others are occluded.
    /// Pass nil to mark all surfaces as visible.
    func updateOcclusion(visibleSurfaceIDs: Set<UUID>?) {
        for (id, view) in surfaces {
            let visible = visibleSurfaceIDs.map { $0.contains(id) } ?? true
            view.setVisible(visible)
        }
    }

    func surface(for id: UUID, app: ghostty_app_t, workingDirectory: String, command: String? = nil, initialInput: String? = nil, environmentVars: [String: String] = [:]) -> TerminalView {
        if let existing = surfaces[id] {
            register(existing, as: id)
            return existing
        }
        let view = TerminalView(app: app, workingDirectory: workingDirectory, command: command, initialInput: initialInput, environmentVars: environmentVars)
        register(view, as: id)
        surfaces[id] = view
        surfaceParams[id] = SurfaceParams(workingDirectory: workingDirectory, command: command, initialInput: initialInput, environmentVars: environmentVars)
        if view.surface == nil {
            logger.error("Surface creation failed for \(id) command=\(command ?? "<shell>")")
            failedSurfaces[id] = command ?? "(default shell)"
            objectWillChange.send()
        } else {
            creationTimes[id] = Date()
        }
        return view
    }

    /// Creates a surface whose command a non-view caller chose, and records that
    /// the view must *adopt* it rather than reconcile it.
    ///
    /// `create_workstream` starts the Coding Agent for a workstream nobody is
    /// looking at, so the surface has to exist before `TerminalContainerView`
    /// ever renders — and it runs a command that view would never build, because
    /// it carries the agent's initial prompt. `ensureSurface` compares stored
    /// commands and destroys a surface whose command differs, so without the
    /// marker the first render would kill that agent mid-turn.
    ///
    /// The marker is one-shot on purpose. Making the two commands *equal* was the
    /// other option, and it would stake a running agent's life on byte-equality
    /// between two builders reading eight settings each; one divergence — an MCP
    /// config path that resolved in one and not the other — is the same kill,
    /// just harder to see. Adoption drops the requirement entirely: the view's
    /// command is recorded on its first pass, and from there this surface is an
    /// ordinary one, so a later settings change still respawns it and a respawn
    /// after the agent exits uses the view's resume-first command rather than
    /// replaying the prompt.
    /// - Returns: whether the surface was created here. `false` means one already
    ///   existed, so `command` never ran — the caller must report that rather
    ///   than what it intended to do.
    func seedSurface(
        for id: UUID,
        app: ghostty_app_t,
        workingDirectory: String,
        command: String,
        environmentVars: [String: String]
    ) -> Bool {
        // A surface that already exists is the view's, and the view is the
        // authority on it — seeding over the top would be the destroy-and-respawn
        // this whole mechanism exists to avoid. `Launcher.beforeReady` is what
        // makes this the unreachable case rather than the racy one; the check
        // stays because what it guards is an agent's prompt going missing in
        // silence, and reporting that is worth two lines.
        if surfaces[id] != nil {
            return false
        }
        seededSurfaces.insert(id)
        _ = surface(
            for: id,
            app: app,
            workingDirectory: workingDirectory,
            command: command,
            environmentVars: environmentVars
        )
        return true
    }

    /// Creates the surface for `id`, replacing any existing surface whose
    /// stored command differs. A matching surface is returned untouched.
    ///
    /// A seeded surface is adopted instead of compared, once: its recorded
    /// params become the ones passed here, and the marker is cleared. See
    /// `seedSurface`.
    func ensureSurface(for id: UUID, app: ghostty_app_t, workingDirectory: String, command: String?, initialInput: String? = nil, environmentVars: [String: String] = [:]) -> TerminalView {
        if seededSurfaces.contains(id), let seeded = surfaces[id] {
            seededSurfaces.remove(id)
            logger.info("Adopting seeded surface \(id) — keeping the running agent, recording the view's command")
            surfaceParams[id] = SurfaceParams(
                workingDirectory: workingDirectory,
                command: command,
                initialInput: initialInput,
                environmentVars: environmentVars
            )
            return seeded
        }
        if let existing = surfaces[id],
           let params = surfaceParams[id],
           params.command == command,
           params.workingDirectory == workingDirectory
        {
            return existing
        }
        if surfaces[id] != nil {
            logger.info("Replacing surface \(id) — command changed")
            respawnableIDs.remove(id)
            removeSurface(for: id)
        }
        return surface(
            for: id,
            app: app,
            workingDirectory: workingDirectory,
            command: command,
            initialInput: initialInput,
            environmentVars: environmentVars
        )
    }

    /// Gives a freshly made view its surface id and its activity resolution.
    ///
    /// One call rather than two assignments at each of the three construction
    /// sites, because the pair must not drift: a view whose `workstreamID` is
    /// set but whose owner is not posts activity that both receivers drop.
    private func register(_ view: TerminalView, as id: UUID) {
        view.workstreamID = id
        view.activityOwner = { [weak self] in self?.workstreamID(owningSurface: id) }
    }

    /// The workstream that owns `surfaceID`, or nil if nothing here claims it.
    ///
    /// Asked at the moment activity is reported rather than recorded when the
    /// surface is made, because the caller that made it need not know: three of
    /// the four creation paths are outside this file, and `open_agent_tab`'s is
    /// outside any view. A surface id is `derivedUUID(from:salt:)` of its
    /// workstream's and cannot be inverted, so the three things that hold one
    /// are asked instead — a workstream's own id is its Coding Agent surface, a
    /// terminal tab names its surface, and a run session names the generation it
    /// is on. A verification check's surface is deliberately unclaimed: it is
    /// read-only, so `keyDown` returns before reporting anything.
    func workstreamID(owningSurface surfaceID: UUID) -> UUID? {
        if workspaceModels[surfaceID] != nil {
            return surfaceID
        }
        if let owner = workspaceModels.first(where: { $0.value.tabs.contains(.terminal(surfaceID)) }) {
            return owner.key
        }
        if let owner = runSessions.first(where: { $0.value.runID == surfaceID }) {
            return owner.key
        }
        return nil
    }

    /// The surfaces that currently exist. Feeds `WorkspaceModel.reconcile`, which
    /// drops terminal tabs whose surface is gone.
    func liveSurfaceIDs() -> Set<UUID> {
        Set(surfaces.keys)
    }

    /// Retry creating a surface that previously failed.
    func retrySurface(for id: UUID) {
        guard let params = surfaceParams[id],
              let app = TerminalApp.shared.app else { return }
        logger.detailed("Retrying surface creation for \(id)")
        if let view = surfaces.removeValue(forKey: id) {
            view.destroy()
        }
        failedSurfaces.removeValue(forKey: id)
        let view = TerminalView(app: app, workingDirectory: params.workingDirectory, command: params.command, initialInput: params.initialInput, environmentVars: params.environmentVars)
        register(view, as: id)
        surfaces[id] = view
        if view.surface == nil {
            logger.error("Surface retry failed for \(id)")
            failedSurfaces[id] = params.command ?? "(default shell)"
        } else {
            creationTimes[id] = Date()
        }
        objectWillChange.send()
    }

    func webView(for id: UUID) -> WKWebView {
        if let existing = webViews[id] {
            return existing
        }
        let view = BrowserWebView()
        webViews[id] = view
        return view
    }

    /// The workstream's whiteboard, created on first access.
    func whiteboardHost(for workstreamID: UUID) -> Whiteboard.Host {
        if let existing = whiteboardHosts[workstreamID] {
            return existing
        }
        let host = Whiteboard.Host(workstreamID: workstreamID)
        whiteboardHosts[workstreamID] = host
        return host
    }

    /// The workstream's whiteboard if one has been made, without making one.
    func existingWhiteboardHost(for workstreamID: UUID) -> Whiteboard.Host? {
        whiteboardHosts[workstreamID]
    }

    /// Ends a workstream's whiteboard, and a no-op for one whose board was never
    /// opened — which is why it must not go through `whiteboardHost(for:)`,
    /// where asking would create the very host it is trying to destroy.
    ///
    /// Called from both archive paths. Deliberately not folded into
    /// `removeWorkstreamSurfaces`'s `derivedSurfaceIDs` sweep: that helper
    /// enumerates ids derived from `WorkspaceModel`'s per-kind counters, and the
    /// whiteboard is a singleton with no counter, so it is keyed by the
    /// workstream id directly.
    func removeWhiteboardHost(for workstreamID: UUID) {
        whiteboardHosts.removeValue(forKey: workstreamID)?.teardown()
    }

    /// Whether any board has a live page that could be holding unsaved edits.
    var hasWhiteboardHosts: Bool {
        !whiteboardHosts.isEmpty
    }

    /// Hands every board's debounced edits to disk, for quit — see
    /// `Whiteboard.Host.flush(_:)`.
    func flushWhiteboards() async {
        await Whiteboard.Host.flush(Array(whiteboardHosts.values))
    }

    func quickActionRunner(for workstreamID: UUID) -> QuickAction.Runner {
        if let existing = quickActionRunners[workstreamID] {
            return existing
        }
        let runner = QuickAction.Runner()
        quickActionRunners[workstreamID] = runner
        return runner
    }

    /// The workstream's tab state. Created on first access from `seed`, which is
    /// ignored on every later call — the model, not the seed, is the source of
    /// truth once it exists.
    func workspaceModel(for workstreamID: UUID, seed: @autoclosure () -> WorkspaceTabSnapshot) -> WorkspaceModel {
        if let existing = workspaceModels[workstreamID] {
            return existing
        }
        let model = WorkspaceModel(workstreamID: workstreamID, snapshot: seed())
        workspaceModels[workstreamID] = model
        return model
    }

    /// The workstream's dev-server run, created on first access.
    ///
    /// The three closures are the side effects a session structurally cannot
    /// own — it lives in `Sources/Models` and a surface is this cache's — and
    /// they are also the test seam, the same shape `Verification.Runner` takes
    /// its `SurfaceHosting` through. The model is resolved *inside* the
    /// `ensureExecutionTab` closure rather than captured here, so asking for a
    /// session never forces a model into existence with a seed that has lost the
    /// user's restored tab.
    func runSession(for workstreamID: UUID) -> ProcessCompose.RunSession {
        if let existing = runSessions[workstreamID] {
            return existing
        }
        let session = ProcessCompose.RunSession(
            workstreamID: workstreamID,
            ensureExecutionTab: { [weak self] in
                self?.workspaceModels[workstreamID]?.ensureSingleton(.execution)
            },
            removeSurface: { [weak self] id in
                self?.removeSurface(for: id)
            },
            createSurface: { [weak self] id, command, workingDirectory, environment in
                guard let self, let app = terminalApp() else { return }
                _ = surface(
                    for: id,
                    app: app,
                    workingDirectory: workingDirectory,
                    command: command,
                    environmentVars: environment
                )
            }
        )
        runSessions[workstreamID] = session
        return session
    }

    /// Drops the tab that owned a terminal surface which has just exited.
    ///
    /// This has to happen here, at exit, rather than as a prune when a
    /// workstream is mounted: `TerminalSurfaceView.updateNSView` recreates any
    /// missing surface the moment its tab renders, so a mount-time prune either
    /// runs after the resurrection and sees a live id, or runs before it and
    /// leaves the same render pass to spawn a shell for a tab that is already
    /// gone. At exit the tab is dead and nothing is about to re-render it.
    ///
    /// A no-op for the agent, dev-server, and setup-gate surfaces, which no
    /// workspace tab owns.
    func removeTerminalTab(surfaceID: UUID) {
        let tab = WorkspaceTab.terminal(surfaceID)
        guard let owner = workspaceModels.values.first(where: { $0.tabs.contains(tab) }) else { return }
        owner.removeTab(tab)
    }

    func removeWebView(for id: UUID) {
        webViews.removeValue(forKey: id)
    }

    /// The surface for `id` if one exists, without creating one.
    ///
    /// `surface(for:app:…)` creates on a miss, which is wrong for a reader: the
    /// Verification tab attaches to a surface the runner made when a check was
    /// started, and a row rendered for a check that has not run must show its
    /// "nothing to show" line rather than spawn a terminal running the wrapper
    /// again.
    func existingSurface(for id: UUID) -> TerminalView? {
        surfaces[id]
    }

    func removeSurface(for id: UUID) {
        if let view = surfaces.removeValue(forKey: id) {
            view.destroy()
        }
        surfaceParams.removeValue(forKey: id)
        failedSurfaces.removeValue(forKey: id)
        creationTimes.removeValue(forKey: id)
        // The marker describes a surface, not an id: leaving it behind would
        // make the *next* surface for this id adopt whatever the view passed,
        // skipping a reconciliation that is then the correct answer.
        seededSurfaces.remove(id)
    }

    /// Every surface id this workstream can have created, derived from the
    /// counters that produced them.
    ///
    /// The counters are the bound, not a fixed ceiling. The previous sweep ran
    /// `0 ... 99` per prefix, and `WorkspaceModel`'s per-kind counters are
    /// monotonic *and* persisted in `WorkspaceTabSnapshot` — they must never
    /// rewind, or a reused salt would collide with a live surface. So a workstream
    /// that had opened its 101st terminal tab held a surface at `terminal-100`
    /// that archiving could not reach, and a ghostty surface with a live shell
    /// under it survived for the rest of the process. `runGeneration` is not
    /// persisted, and Start/Stop/Restart each remove the outgoing generation's
    /// surface before incrementing, so only the current one can be live — it is
    /// swept from zero anyway, because being thorough here costs a hash.
    ///
    /// `env-setup` is not swept: nothing derives that salt. It outlived whatever
    /// created it and only ever cost 100 hashes per archive.
    ///
    /// Internal and static so the enumeration can be tested without a terminal.
    static func derivedSurfaceIDs(
        for workstreamID: UUID,
        terminalCount: Int,
        browserCount: Int,
        editorCount: Int,
        runGeneration: Int
    ) -> Set<UUID> {
        var ids = Set<UUID>()
        for (prefix, highest) in [
            ("terminal", terminalCount),
            ("browser", browserCount),
            ("editor", editorCount),
            ("env-run", runGeneration),
        ] {
            for index in 0 ... max(0, highest) {
                ids.insert(derivedUUID(from: workstreamID, salt: "\(prefix)-\(index)"))
            }
        }
        return ids
    }

    func removeWorkstreamSurfaces(for workstreamID: UUID) {
        // Captured before both go: the model's counters and the session's run
        // generation are what bound the sweep. Reading the generation off the
        // model used to be enough; it lives on the session now, and a sweep that
        // forgot to follow it would reach generation zero only — leaving the
        // live run surface, and the dev server under it, alive for the rest of
        // the process.
        let model = workspaceModels[workstreamID]
        let session = runSessions[workstreamID]
        // Before the session is dropped, because that is the last moment anything
        // can reach it: a reclaim in flight retains the session through its own
        // `Task`, so dropping it from here is not enough to stop the `beginRun`
        // waiting on the far side — which would otherwise spawn a run surface
        // into this cache, in a worktree that is being removed, with nothing left
        // to evict it.
        session?.teardown()
        workspaceModels.removeValue(forKey: workstreamID)
        runSessions.removeValue(forKey: workstreamID)
        if let runner = quickActionRunners.removeValue(forKey: workstreamID) {
            runner.cancel()
        }
        // Remove agent surface
        removeSurface(for: workstreamID)
        let derivedIDs = Self.derivedSurfaceIDs(
            for: workstreamID,
            terminalCount: model?.terminalCount ?? 0,
            browserCount: model?.browserCount ?? 0,
            editorCount: model?.editorCount ?? 0,
            runGeneration: session?.runGeneration ?? 0
        )
        for id in derivedIDs {
            if surfaces[id] != nil {
                removeSurface(for: id)
            }
            if webViews[id] != nil {
                removeWebView(for: id)
            }
        }
    }

    private func handleSurfaceClosed(_ closedView: TerminalView) {
        guard let (id, _) = surfaces.first(where: { $0.value === closedView }) else { return }

        // Check if the surface died immediately after creation (launch failure).
        let diedImmediately: Bool
        if let created = creationTimes[id] {
            let age = Date().timeIntervalSince(created)
            diedImmediately = age < Self.healthCheckWindow
            if diedImmediately {
                logger.error("Surface \(id) died after \(String(format: "%.1f", age))s, treating as launch failure")
            }
        } else {
            diedImmediately = false
        }

        if respawnableIDs.contains(id) {
            // If the surface died immediately, show error state instead of respawning in a loop.
            if diedImmediately {
                let command = surfaceParams[id]?.command ?? "(default shell)"
                failedSurfaces[id] = command
                objectWillChange.send()
                return
            }

            guard !respawning.contains(id) else {
                logger.detailed("Skipping concurrent respawn for surface \(id)")
                return
            }
            guard let params = surfaceParams[id],
                  let app = TerminalApp.shared.app else { return }

            respawning.insert(id)
            // Free the old surface before the replacement is built.
            // `TerminalView.surfaceRegistry` holds views strongly, keyed by
            // surface pointer, and only `destroy()` removes the entry — so a
            // view dropped from `surfaces` alone never deinits and
            // `ghostty_surface_free` never runs, leaking one Metal-backed
            // surface per agent exit. `retrySurface` is the matching
            // precedent: same id, replacement swapped in under a view still
            // mounted in the NSView hierarchy until the next `updateNSView`.
            // Not `removeSurface(for:)`, which would also clear
            // `surfaceParams[id]` — the respawn's own input.
            if let oldView = surfaces.removeValue(forKey: id) {
                oldView.destroy()
            }
            let newView = TerminalView(app: app, workingDirectory: params.workingDirectory, command: params.command, initialInput: params.initialInput, environmentVars: params.environmentVars)
            register(newView, as: id)
            surfaces[id] = newView
            respawning.remove(id)
            if newView.surface == nil {
                logger.error("Respawn failed for surface \(id)")
                failedSurfaces[id] = params.command ?? "(default shell)"
            } else {
                creationTimes[id] = Date()
                logger.detailed("Respawned surface \(id)")
            }
            objectWillChange.send()
        } else if diedImmediately {
            // Terminal tab died immediately: show error instead of closing the tab.
            let command = surfaceParams[id]?.command ?? "(default shell)"
            failedSurfaces[id] = command
            objectWillChange.send()
        } else {
            removeSurface(for: id)
            removeTerminalTab(surfaceID: id)
            NotificationCenter.default.post(name: .terminalTabExited, object: id)
        }
    }

    // MARK: - Text injection

    /// Whether a live surface exists for `id`. Callers that type into a pane
    /// must check this first: `sendText` and `sendReturn` drop silently when
    /// the surface was never created (no agent command resolved, setup script
    /// still awaiting approval), which reads to the user as the input vanishing.
    func hasLiveSurface(_ id: UUID) -> Bool {
        surfaces[id]?.surface != nil
    }

    /// Type `text` into a surface and submit it.
    ///
    /// Two stages, both deferred: the first Return confirms the paste the
    /// agent's input widget just took, the second submits it. Sending one
    /// immediately looks fine by hand and drops input intermittently in use.
    /// Each Return is re-checked through `whileSafe`, because half a second is
    /// long enough for a turn to start or for the user to start typing in that
    /// pane — an unconditional Return would submit whatever is on the line,
    /// theirs included.
    ///
    /// The 0.5s spacing is tuned to terminal paste behavior; it lives here so
    /// both callers (`AgentNudge`, `PromptInjector`) retune together.
    func typeAndSubmit(_ text: String, into surfaceID: UUID, whileSafe: @escaping @MainActor () -> Bool) {
        sendText(to: surfaceID, text: text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, whileSafe() else { return }
            sendReturn(to: surfaceID)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, whileSafe() else { return }
                sendReturn(to: surfaceID)
            }
        }
    }

    /// Send text to a terminal surface as if it were typed.
    func sendText(to surfaceID: UUID, text: String) {
        guard let view = surfaces[surfaceID],
              let surface = view.surface else { return }
        text.withCString { ptr in
            ghostty_surface_text(surface, ptr, UInt(text.utf8.count))
        }
    }

    /// Send a synthetic Return keypress to a terminal surface.
    ///
    /// A trailing newline inside `sendText` is not enough: a program reading
    /// with bracketed paste enabled treats it as literal text in the buffer,
    /// not as submit. Only a real key event ends the line.
    func sendReturn(to surfaceID: UUID) {
        guard let view = surfaces[surfaceID],
              let surface = view.surface else { return }

        var keyEvent = ghostty_input_key_s()
        keyEvent.keycode = 0x24 // Return
        keyEvent.mods = GHOSTTY_MODS_NONE
        keyEvent.consumed_mods = GHOSTTY_MODS_NONE
        keyEvent.text = nil
        keyEvent.unshifted_codepoint = 0
        keyEvent.composing = false

        keyEvent.action = GHOSTTY_ACTION_PRESS
        _ = ghostty_surface_key(surface, keyEvent)
        keyEvent.action = GHOSTTY_ACTION_RELEASE
        _ = ghostty_surface_key(surface, keyEvent)
    }
}
