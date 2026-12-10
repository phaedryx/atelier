// ABOUTME: The app-side seam the IPC workspace tools act through — tabs, editor, review comments.
// ABOUTME: Weak-reference singleton set from ContentView, the same shape as AgentNudge and PromptInjector.

import Foundation
import os

private let logger = Logger(subsystem: "atelier", category: "workspace-actions")

/// What `IPC.Service` reaches the live app through.
///
/// `IPC.Service` is an actor with no view hierarchy and no `@EnvironmentObject`;
/// the workspace tools need `TerminalSurfaceCache` (tabs and surfaces),
/// `ProjectList` (which workstream is which) and `AppEnvironment` (tool paths).
/// All three are `@StateObject`s owned by `ContentView`, so this holds them
/// weakly and is populated from that view's `.onAppear` — the same pattern, on
/// the same two lines, as `AgentNudge.surfaceCache` and
/// `PromptInjector.surfaceCache`.
///
/// Deliberately not a second `CockpitAppAccess`-style protocol boundary: Calix
/// needs one because its equivalent walks `NSApp.delegate` and cannot be
/// constructed in a test host. Everything here is a plain lookup on objects that
/// already exist, and the parts worth testing (`resolve`, path validation) are
/// pure statics that take their inputs rather than reading these references.
@MainActor
final class WorkspaceActions {
    static let shared = WorkspaceActions()

    weak var surfaceCache: TerminalSurfaceCache?
    weak var projectList: ProjectList?
    weak var appEnvironment: AppEnvironment?

    /// Everything a workspace tool needs about the workstream it was called from.
    ///
    /// Carries `project` whole rather than a path, because `Project.checkout` and
    /// `Project.directory` are different answers to different questions and
    /// collapsing them into one "project path" is a documented way to reintroduce
    /// a real bug — see `CLAUDE.md` on the bare-repo layout.
    struct Context {
        let project: Project
        let workstream: Workstream
        let model: WorkspaceModel

        /// Where this workstream's shells run. `Workstream.workingDirectory`
        /// falls back to `Project.checkout`, never `Project.directory`.
        var workingDirectory: String {
            workstream.workingDirectory(checkout: project.checkout)
        }
    }

    /// Why a workspace tool could not act. Every case is something an agent can
    /// act on or report, never a bare nil — a tool that quietly does nothing is
    /// worse than one that says why it didn't.
    /// Why the *workspace* could not do what was asked.
    ///
    /// **Argument failures are not here.** `missingArgument` and
    /// `invalidArgument` lived on this enum and on `IPC.ToolError`, rendering
    /// the same two sentences from two types, and the argument-shaped refusals
    /// this file still raises — a line below 1, a path that does not exist, a
    /// surface id that will not parse — are the same class as the ones the
    /// dispatch layer raises before a request ever reaches here. One type
    /// crosses into `Response`, so they all throw `IPC.ToolError`. What is left
    /// is what only the live app can know.
    ///
    /// `notInAWorkstream` went the same way, to `ToolError.notInWorkstream`:
    /// it was answered by every workspace tool's first guard, which is in the
    /// dispatch layer, and nothing in this file ever threw it.
    enum Failure: Error, LocalizedError {
        case unknownWorkstream
        case appNotReady
        case surfaceAlreadyRunning

        var errorDescription: String? {
            switch self {
            case .unknownWorkstream:
                "This workstream is no longer open in Atelier."
            case .appNotReady:
                "Atelier's workspace is not ready yet. Try again in a moment."
            case .surfaceAlreadyRunning:
                "The workstream was created, but its Coding Agent had already been started by the user opening it, "
                    + "so the prompt was not delivered. Send it to that agent instead, or use open_agent_tab."
            }
        }
    }

    // MARK: - Resolution

    /// The project and workstream a workstream id names, or nil.
    ///
    /// Pure and static so the lookup is testable without a live `ProjectList`.
    /// Searches by workstream id rather than by the caller's `ATELIER_PROJECT_DIR`
    /// because the id is exact: a project directory is a string comparison that a
    /// symlinked or trailing-slashed path can lose.
    nonisolated static func resolve(
        workstreamID: UUID,
        in projects: [Project]
    ) -> (project: Project, workstream: Workstream)? {
        for project in projects {
            if let workstream = project.workstreams.first(where: { $0.id == workstreamID }) {
                return (project, workstream)
            }
        }
        return nil
    }

    func context(workstreamID: UUID) throws -> Context {
        guard let projectList, let surfaceCache else { throw Failure.appNotReady }
        guard let found = Self.resolve(workstreamID: workstreamID, in: projectList.items) else {
            throw Failure.unknownWorkstream
        }
        let model = surfaceCache.workspaceModel(
            for: workstreamID,
            seed: startupWorkspaceTabState(savedTab: nil)
        )
        return Context(project: found.project, workstream: found.workstream, model: model)
    }

    // MARK: - Reads

    /// The workstream's tabs, in the order they are shown.
    ///
    /// `peers` maps a surface id to the agent registered from it — supplied by
    /// the caller rather than looked up here, because peer identity is
    /// `IPC.Service`'s and this type has no business knowing about it.
    func tabs(
        workstreamID: UUID,
        callerSurfaceID: UUID?,
        peers: [UUID: (id: String, name: String)]
    ) throws -> [IPC.TabInfo] {
        let context = try context(workstreamID: workstreamID)
        let model = context.model
        return model.tabs.map { tab in
            let surfaceID = Self.surfaceID(of: tab, workstreamID: workstreamID)
            let peer = surfaceID.flatMap { peers[$0] }
            return IPC.TabInfo(
                kind: tab.kind.id,
                surfaceID: surfaceID?.uuidString,
                title: Self.title(of: tab, model: model),
                isActive: tab == model.activeTab,
                isCaller: surfaceID != nil && surfaceID == callerSurfaceID,
                peerID: peer?.id,
                peerName: peer?.name
            )
        }
    }

    /// The surface a tab owns, or nil for one that has no shell.
    ///
    /// The Coding Agent's surface id *is* the workstream id — the same identity
    /// `AgentNudge` relies on — so it is reported here rather than left nil; it
    /// is the one tab a caller is most likely to want to address.
    nonisolated static func surfaceID(of tab: WorkspaceTab, workstreamID: UUID) -> UUID? {
        switch tab {
        case .agent: workstreamID
        case let .terminal(id): id
        // The whiteboard has no shell, so nil — the same as Changes, Execution
        // and Verification. It *is* in `openableTabs` now, unlike when this
        // comment was first written: `open_tab` and `close_tab` reach it by
        // kind, which is the vocabulary a tab with no surface id is addressed
        // in. Closing it removes the pane and leaves the board alone; only the
        // two archive paths may reach `removeWhiteboardHost`.
        case .info, .changes, .execution, .verification, .whiteboard, .browser, .editor: nil
        }
    }

    private static func title(of tab: WorkspaceTab, model: WorkspaceModel) -> String? {
        switch tab {
        case let .terminal(id): model.terminalTitles[id]
        case let .browser(id): model.browserTitles[id]
        case let .editor(id): model.editorFilePaths[id]
        case .info, .agent, .changes, .execution, .verification, .whiteboard: nil
        }
    }

    /// The user's review comments on this workstream's diff, newest scope first.
    ///
    /// Read-only on purpose. The comments are the user's, and the existing
    /// "send to agent" button in `ChangesView` is how they choose to hand them
    /// over; this lets an agent *ask* for them instead of waiting to be given
    /// them, and gives it file/line/side structure rather than the prose that
    /// button pastes.
    func reviewComments(workstreamID: UUID) throws -> [IPC.ReviewCommentInfo] {
        let context = try context(workstreamID: workstreamID)
        return context.model.annotationStore.comments.map { comment in
            IPC.ReviewCommentInfo(
                filePath: comment.filePath,
                mode: comment.mode.rawValue,
                side: comment.side.rawValue,
                line: comment.line,
                endLine: comment.endLine,
                lineText: comment.lineText,
                text: comment.text,
                isOrphaned: comment.isOrphaned
            )
        }
    }

    /// What initialization last reported for this workstream.
    ///
    /// The workstream is resolved first and the state read second, so an id
    /// naming nothing gets `.unknownWorkstream` like every other workspace read
    /// rather than the `.idle` that `Runner.state(for:)` answers for any id at
    /// all — including one that has never existed.
    func initializationState(workstreamID: UUID) async throws -> IPC.InitializationInfo {
        _ = try context(workstreamID: workstreamID)
        return await Self.initializationInfo(for: Initialization.Runner.shared.state(for: workstreamID))
    }

    /// The projection, pure and static so all five states can be pinned without
    /// a live runner or a mounted app.
    nonisolated static func initializationInfo(for state: Initialization.State) -> IPC.InitializationInfo {
        IPC.InitializationInfo(state: state.key, detail: state.detail, progress: state.progress)
    }

    /// The Shortcut story this workstream was created for.
    ///
    /// **It fetches rather than reading the cache the Info tab fills.**
    /// `shortcutStoryCache` is in memory and is only refilled when that tab
    /// appears, so a cache-only read answers "no story" for any workstream whose
    /// Info tab has not been opened since the app launched — the availability of
    /// a fact depending on which pane the user happened to visit, which is the
    /// bug `hasGitHubRemote` was moved onto the sweep to fix. The fetch goes
    /// through `AppEnvironment` rather than straight to `Shortcut.Client` so the
    /// tab and the tool share one cache and one workflows lookup.
    ///
    /// The id comes from `Workstream.shortcutStoryID`, which is persisted with
    /// the project list, and not from `Worktree.Facts` — see the overload this
    /// calls.
    func shortcutStory(workstreamID: UUID) async throws -> IPC.ShortcutStoryInfo {
        let context = try context(workstreamID: workstreamID)
        guard let appEnvironment else { throw Failure.appNotReady }

        let storyID = context.workstream.shortcutStoryID
        let token = KeychainTokenStore().readOutcome()
        // Only fetch when there is something to fetch with. The builder below
        // reports the other three cases, and asking the network for a story we
        // have no id or no token for would turn two clear refusals into one
        // "the fetch failed".
        var fetched = false
        if let storyID, case .token = token {
            fetched = await appEnvironment.refreshShortcutStory(
                for: context.workingDirectory, storyID: storyID
            )
        }
        return Self.shortcutStoryInfo(
            storyID: storyID,
            token: token,
            story: appEnvironment.shortcutStory(for: context.workingDirectory),
            stateName: appEnvironment.shortcutStateName(for: context.workingDirectory),
            didFetch: fetched,
            hasWorkflows: appEnvironment.hasShortcutWorkflows
        )
    }

    /// Four ways to have no story, and one way to have a story with no state.
    ///
    /// Pure and static for the reason `resolve` is: the branching is the whole
    /// of this feature's correctness and needs no live app to assert. The Info
    /// tab renders every one of these as an absent Shortcut section, which is
    /// fine for a section and useless for a tool named `get_shortcut_story`.
    nonisolated static func shortcutStoryInfo(
        storyID: Int?,
        token: KeychainTokenStore.ReadOutcome,
        story: Shortcut.Story?,
        stateName: String?,
        didFetch: Bool = true,
        hasWorkflows: Bool = true
    ) -> IPC.ShortcutStoryInfo {
        guard let storyID else {
            return IPC.ShortcutStoryInfo(story: nil, unavailableReason:
                "This workstream was not created from a Shortcut story, so there is nothing to read. "
                    + "Workstreams get a story by being created from one with the Shortcut button on a project row.")
        }
        switch token {
        case .absent:
            return IPC.ShortcutStoryInfo(story: nil, unavailableReason:
                "This workstream was created from Shortcut story sc-\(storyID), but no Shortcut API token "
                    + "is configured, so it cannot be read. The user sets one in Settings → Shortcut.")
        case let .failed(status):
            return IPC.ShortcutStoryInfo(story: nil, unavailableReason:
                "This workstream was created from Shortcut story sc-\(storyID), but the keychain would not "
                    + "hand over the Shortcut API token (OSStatus \(status)). The token is there; something is "
                    + "refusing to release it. This is not the same as having no token configured.")
        case .token:
            break
        }
        guard let story else {
            return IPC.ShortcutStoryInfo(story: nil, unavailableReason:
                "This workstream was created from Shortcut story sc-\(storyID), but fetching it from Shortcut "
                    + "failed. The token may have been revoked, or the story deleted. The Info tab's Shortcut "
                    + "section shows the same thing.")
        }
        let (description, wasTrimmed) = IPC.ShortcutStoryDetail.trimmedDescription(story.description)
        return IPC.ShortcutStoryInfo(
            story: IPC.ShortcutStoryDetail(
                id: story.id,
                name: story.name,
                storyType: story.storyType,
                state: stateName,
                // Reported rather than omitted: `state` is one of the things
                // this tool exists to answer, and a missing field with no
                // reason reads as a story that has no state. Which of the two
                // causes it is matters — one is Shortcut being unreachable and
                // one is a state id the fetched list does not contain — so the
                // sentence names the one that actually happened rather than
                // asserting the likelier.
                stateUnavailableReason: Self.stateUnavailableReason(
                    stateName: stateName, hasWorkflows: hasWorkflows, workflowStateID: story.workflowStateID
                ),
                appURL: story.appURL,
                branchName: story.branchName,
                description: description,
                descriptionWasTrimmed: wasTrimmed,
                isStale: !didFetch
            ),
            unavailableReason: nil
        )
    }

    /// Why a story has no state name, or nil when it has one.
    nonisolated static func stateUnavailableReason(
        stateName: String?,
        hasWorkflows: Bool,
        workflowStateID: Int
    ) -> String? {
        guard stateName == nil else { return nil }
        if hasWorkflows {
            return "Shortcut's workflow list does not contain this story's workflow state "
                + "(id \(workflowStateID)), so its name is unknown. The story itself is current."
        }
        return "Shortcut's workflow list could not be fetched, and a story carries only a state id, "
            + "so the state's name is unknown."
    }

    // MARK: - Actions

    /// Opens `path` in the workstream's editor and makes it the active tab.
    ///
    /// The path is resolved against the worktree and must stay inside it. That
    /// is not a security boundary — the calling agent already has a shell — it
    /// is about not hijacking the user's editor to somewhere they have no
    /// context for. `SystemPrompts.restrictToWorktreePrompt` already tells the
    /// agent the same thing about writes; this keeps the tool honest when the
    /// prompt is off.
    @discardableResult
    func openEditor(workstreamID: UUID, path: String, line: Int?) throws -> String {
        let context = try context(workstreamID: workstreamID)
        let resolved = try Self.resolvePath(path, inWorktree: context.workingDirectory)
        if let line, line < 1 {
            throw IPC.ToolError.invalidArgument(name: "line", reason: "must be 1 or greater.")
        }
        _ = context.model.addEditor(filePath: resolved, line: line)
        logger.detailed("open_editor: \(resolved)")
        return resolved
    }

    /// The tab kinds `open_tab` will open, keyed by the id `list_tabs` reports.
    ///
    /// **The keys are `WorkspaceTabKind.id`, deliberately**, because `list_tabs`
    /// already renders that string as a tab's `kind` — so the name an agent reads
    /// off a tab is the name it passes back to open one, and there is no second
    /// vocabulary to keep in step.
    ///
    /// Only the three singletons are here, and the two exclusions are different
    /// refusals rather than one. Info and Agent are **permanent** — they are
    /// always open, so opening them is a request that cannot fail and cannot do
    /// anything. Terminal, browser and editor are **instanced**: there can be many
    /// of each, so "the" tab is meaningless, and two of the three already have a
    /// tool that says which one (`open_agent_tab`, `open_editor`).
    /// **Keyed by `IPC.Vocabulary.TabKind`, not by `WorkspaceTabKind.id`.**
    /// Those two strings must be equal — `list_tabs` reports the second and
    /// `open_tab` accepts the first — and they used to be equal only by having
    /// been typed the same way in three places: here, and twice more as
    /// literals in the helper's advertised schema, which compiles none of this
    /// file's imports. Keying on the shared enum makes the helper's list and
    /// this table one list; `WorkspaceTabKindTests` pins that each still equals
    /// the `WorkspaceTabKind.id` it names.
    nonisolated static let openableTabs: [String: WorkspaceTab] = [
        IPC.Vocabulary.TabKind.changes.rawValue: .changes,
        IPC.Vocabulary.TabKind.execution.rawValue: .execution,
        IPC.Vocabulary.TabKind.verification.rawValue: .verification,
        IPC.Vocabulary.TabKind.whiteboard.rawValue: .whiteboard,
    ]

    /// Opens one of the singleton tabs, **without taking the selection**.
    ///
    /// `ensureSingleton` and never `activateSingleton`: an agent opening a tab is
    /// making something available, not deciding what the user should be looking
    /// at. Pulling the view off the pane they are working in is the bug
    /// `create_workstream` avoids by not taking the selection either, and the
    /// tool for asking for their eyes is `request_attention`.
    ///
    /// Returns the canonical kind id and whether the tab had to be opened, so the
    /// answer can say "already open" rather than claiming an action it did not take.
    ///
    /// **The id, not `WorkspaceTabKind.staticLabel`.** That label is an
    /// `NSLocalizedString`, and every other agent-facing string on this surface is
    /// deliberately unlocalized — adding a locale would have `open_tab` replying in
    /// it while `list_tabs` went on reporting `"verification"`, which is the one
    /// vocabulary this tool exists to share.
    func openTab(workstreamID: UUID, kind: String) throws -> (kind: String, wasAlreadyOpen: Bool) {
        guard let tab = Self.openableTabs[kind] else {
            throw IPC.ToolError.invalidArgument(
                name: "kind",
                reason: "expected one of \(Self.openableTabs.keys.sorted().joined(separator: ", ")), got \(kind)."
            )
        }
        let context = try context(workstreamID: workstreamID)
        let wasAlreadyOpen = context.model.tabs.contains(tab)
        context.model.ensureSingleton(tab)
        logger.detailed("open_tab: \(kind) alreadyOpen=\(wasAlreadyOpen)")
        // The kind's own id rather than the argument, so the answer cannot echo
        // back a spelling the lookup only tolerated.
        return (tab.kind.id, wasAlreadyOpen)
    }

    /// The singleton kinds this tool will close. Every one of them, now that
    /// Execution can be closed too — see `closeTab`'s doc comment.
    private static var closeableSingletonKinds: [String] {
        openableTabs.keys.sorted()
    }

    /// Closes one of the caller's tabs — a singleton pane by `kind`, or a
    /// terminal tab by `surfaceID`. Exactly one of the two must be given.
    ///
    /// **Execution closes, and stops the run on its way out.** It used to be
    /// refused by name: `⌘W` on that tab also stops the running dev stack, and
    /// the method that did it reached into view-local `@State`
    /// (`browserStartPending`) that this `MainActor` singleton — no view, no
    /// `@State` — could not reach. Reimplementing it here would have been the
    /// "second copy that drifts" shape this codebase keeps warning about, so
    /// the refusal stood until there was one copy to call. There is:
    /// `ProcessCompose.RunSession.stopIfTabOwnsRun` is the same call
    /// `TerminalContainerView.forceCloseTab` makes, on a session the surface
    /// cache owns rather than a view, so it works with nothing on screen.
    /// Changes and Verification reach it too and it does nothing for them —
    /// `closingTabStopsRun` names exactly one owner. A running verification
    /// check in particular is unaffected either way: its surface comes from
    /// `Verification.Spawn` and only `Verification.Runner.forget` reaches it.
    ///
    /// **Closing a tab that is already closed, or a `surfaceID` nothing
    /// currently owns, is success, not a refusal.** `isSafeToReplay` depends
    /// on this: a replay landing after the first close already succeeded must
    /// answer the same way, the same idempotence `openTab` already promises
    /// for "already open".
    ///
    /// **Two gaps stay open, deliberately.** Editor and browser tabs have no
    /// id exposed over IPC — `surfaceID(of:)` returns nil for them, so
    /// `list_tabs` cannot report one to close by — and extending `TabInfo` to
    /// give them one is out of scope for this tool. And closing your own
    /// terminal tab (the actual `open_agent_tab` peer-teardown case) destroys
    /// your own surface immediately, the same as a user's `⌘W`; you will not
    /// see the reply.
    func closeTab(workstreamID: UUID, kind: String?, surfaceID: String?) throws -> (kind: String?, wasOpen: Bool) {
        // Not redundant with `ToolArguments.optional`, which reads a
        // present-but-empty argument as absent before the IPC handler ever gets
        // here: this is a `WorkspaceActions` API in its own right, and
        // `""` naming a real (empty) kind rather than no kind is a mistake it
        // has to refuse on its own account. `WorkspaceActionsCloseTabTests`
        // pins that contract against this method, not against the tool.
        let kind = kind.flatMap { $0.isEmpty ? nil : $0 }
        let surfaceID = surfaceID.flatMap { $0.isEmpty ? nil : $0 }

        if kind != nil, surfaceID != nil {
            throw IPC.ToolError.invalidArgument(
                name: "kind",
                reason: "provide only one of `kind` or `surface_id`, not both."
            )
        }
        if let kind {
            return try closeSingleton(workstreamID: workstreamID, kind: kind)
        }
        if let surfaceID {
            return try closeTerminal(workstreamID: workstreamID, surfaceIDString: surfaceID)
        }
        throw IPC.ToolError.invalidArgument(
            name: "kind",
            reason: "provide `kind` (a singleton pane) or `surface_id` (a terminal tab)."
        )
    }

    private func closeSingleton(workstreamID: UUID, kind: String) throws -> (kind: String?, wasOpen: Bool) {
        guard let tab = Self.openableTabs[kind] else {
            throw IPC.ToolError.invalidArgument(
                name: "kind",
                reason: "expected one of \(Self.closeableSingletonKinds.joined(separator: ", ")), got \(kind)."
            )
        }
        let context = try context(workstreamID: workstreamID)
        let wasOpen = context.model.removeTab(tab)
        // The same order `forceCloseTab` uses, and for the same reason: the tab
        // goes first, then the one rule that decides whether its close stops the
        // run. Unconditional on `wasOpen` would stop a run for a tab that was
        // already closed; `closingTabStopsRun` is what keeps it to the owner.
        //
        // Asked for every closeable kind rather than only Execution, which does
        // mean closing a Changes tab creates that workstream's `RunSession` if
        // nothing has yet. That is deliberate: gating on the kind here would be
        // a second copy of the owner rule, which is the thing this call exists
        // to avoid, and a session with no run is a few fields and one
        // notification subscription.
        if wasOpen {
            surfaceCache?.runSession(for: workstreamID).stopIfTabOwnsRun(tab)
        }
        logger.detailed("close_tab: \(kind) wasOpen=\(wasOpen)")
        return (tab.kind.id, wasOpen)
    }

    /// Resolves `surfaceIDString` against the caller's own tabs and closes it
    /// if it names one.
    ///
    /// The only tabs `surfaceID(of:)` can resolve a match for are `.agent`
    /// (permanent) and `.terminal` (closeable) — browser and editor never
    /// match, because that function returns nil for them. So the explicit
    /// `isCloseable` guard below is reached only by the Agent tab, and it is
    /// the one place in this method that check is load-bearing: `removeTab`'s
    /// own `false` conflates "refused, permanent" with "not open", and this
    /// path needs the two to say different things.
    private func closeTerminal(workstreamID: UUID, surfaceIDString: String) throws -> (kind: String?, wasOpen: Bool) {
        guard let surfaceUUID = UUID(uuidString: surfaceIDString) else {
            throw IPC.ToolError.invalidArgument(name: "surface_id", reason: "not a valid surface id.")
        }
        let context = try context(workstreamID: workstreamID)
        guard let tab = context.model.tabs.first(where: {
            Self.surfaceID(of: $0, workstreamID: workstreamID) == surfaceUUID
        }) else {
            // Nothing here owns that surface id right now — already closed,
            // or never open in this workstream. No kind to report, because
            // none was ever resolved; claiming one would be asserting a fact
            // this lookup did not establish.
            return (nil, false)
        }
        guard tab.kind.isCloseable else {
            throw IPC.ToolError.invalidArgument(
                name: "surface_id",
                reason: "that surface is the Agent tab, which is permanent and can't be closed this way."
            )
        }
        context.model.removeTab(tab)
        surfaceCache?.removeSurface(for: surfaceUUID)
        logger.detailed("close_tab: surface \(surfaceUUID) kind=\(tab.kind.id)")
        return (tab.kind.id, true)
    }

    // MARK: - Spawning an agent

    /// What `open_agent_tab` needs about a workstream before it leaves the main
    /// actor.
    ///
    /// The spawn is three steps in two isolation domains: read the app's state
    /// here, build the environment off-main (it asks git for the default branch
    /// and reads `ports.yaml`, neither of which the main actor should wait on),
    /// then come back to create the tab. This is the first step's result, and it
    /// is plain `Sendable` data so it can cross.
    struct AgentTabPlan: Sendable {
        let workstreamID: UUID
        let workstreamName: String
        let projectName: String
        /// `Project.directory` — the repository's home, never its checkout.
        let projectDirectory: String
        let workingDirectory: String
        let slot: Int?
        let bypassPermissions: Bool
        let claudePath: String?
        let cursorPath: String?
    }

    /// What `Verification.Runner.start` needs to identify a workstream.
    ///
    /// Its own type rather than `AgentTabPlan`, which is named for what it is
    /// for and carries a `claudePath` this has no use for. The four strings
    /// must stay the ones `VerificationTabView` passes — `projectDirectory` is
    /// `Project.directory` (the repository's home, never its checkout, which is
    /// what `ProcessCompose.Config.locate` and `ports.yaml` depend on), and
    /// `worktreePath` is `Workstream.workingDirectory(checkout:)`. Two callers
    /// resolving them differently would run one project's YAML under two
    /// environments.
    struct VerificationTarget: Sendable {
        let workstreamName: String
        let projectName: String
        let projectDirectory: String
        let worktreePath: String
        /// `ATELIER_DEFAULT_BRANCH` for the check's environment. Resolved here so
        /// an agent-started check and a user-started one export the same value —
        /// `Git.Operations.defaultBranch` caches per directory, so asking is cheap.
        let defaultBranch: String
        let slot: Int?
    }

    /// Resolved through `resolve` rather than `context(workstreamID:)`, which
    /// requires the surface cache and builds a `WorkspaceModel` — a running
    /// suite has nothing to do with a workstream's tabs, and demanding them
    /// would make a verification read fail wherever the workspace is not up.
    func verificationTarget(workstreamID: UUID) throws -> VerificationTarget {
        guard let projectList else { throw Failure.appNotReady }
        guard let found = Self.resolve(workstreamID: workstreamID, in: projectList.items) else {
            throw Failure.unknownWorkstream
        }
        return VerificationTarget(
            workstreamName: found.workstream.name,
            projectName: found.project.name,
            projectDirectory: found.project.directory,
            worktreePath: found.workstream.workingDirectory(checkout: found.project.checkout),
            defaultBranch: Git.Operations.defaultBranch(at: found.project.checkout),
            slot: found.workstream.slot
        )
    }

    /// What the execution bridge needs to resolve and start a run headlessly.
    ///
    /// Its own type rather than `VerificationTarget`, which is named for what it
    /// is for and carries none of the run-specific facts. Resolved through
    /// `resolve` rather than `context(workstreamID:)` for the reason
    /// `verificationTarget` gives: a run has nothing to do with a workstream's
    /// tabs, and demanding them would make a read fail wherever the workspace is
    /// not up.
    struct ExecutionTarget: Sendable {
        let workstreamID: UUID
        let workstreamName: String
        let projectName: String
        /// `Project.directory` — the repository's home, never its checkout, which
        /// is what `ProcessCompose.Config.locate` and `ports.yaml` depend on.
        let projectDirectory: String
        let worktreePath: String
        let defaultBranch: String
        let slot: Int?
        /// The user's per-workstream dev-command override, which
        /// `ProcessCompose.ResolutionModel.resolve` needs and cannot read itself.
        /// The same value `TerminalContainerView.init` seeds its own state with,
        /// so a headless resolution sees exactly what the pane does.
        let devCommandOverride: String?
        /// Nil when tmux mode is off or tmux is not installed, in which case the
        /// run is not wrapped — and the session records that, which is what lets
        /// `stop()` kill the right session later.
        let tmuxPath: String?
        let launcherPath: String?
        let shell: String
    }

    func executionTarget(workstreamID: UUID) throws -> ExecutionTarget {
        guard let projectList else { throw Failure.appNotReady }
        guard let found = Self.resolve(workstreamID: workstreamID, in: projectList.items) else {
            throw Failure.unknownWorkstream
        }
        // The same expression `agentTabPlan`'s neighbours already use for this
        // pair; keeping one spelling is what stops an agent-started run being
        // unwrapped while the user's own is in tmux.
        let tmuxMode = UserDefaults.standard.bool(forKey: "atelier.tmuxMode")
        return ExecutionTarget(
            workstreamID: workstreamID,
            workstreamName: found.workstream.name,
            projectName: found.project.name,
            projectDirectory: found.project.directory,
            worktreePath: found.workstream.workingDirectory(checkout: found.project.checkout),
            defaultBranch: Git.Operations.defaultBranch(at: found.project.checkout),
            slot: found.workstream.slot,
            devCommandOverride: DevCommand.Resolver.savedOverride(for: workstreamID),
            tmuxPath: tmuxMode ? appEnvironment?.toolStatus.tmux.path : nil,
            launcherPath: RunLauncher.executableURL()?.path,
            shell: CommandBuilder.userShell
        )
    }

    func agentTabPlan(workstreamID: UUID) throws -> AgentTabPlan {
        let context = try context(workstreamID: workstreamID)
        return AgentTabPlan(
            workstreamID: workstreamID,
            workstreamName: context.workstream.name,
            projectName: context.project.name,
            projectDirectory: context.project.directory,
            workingDirectory: context.workingDirectory,
            slot: context.workstream.slot,
            bypassPermissions: context.workstream.bypassPermissions,
            claudePath: appEnvironment?.toolStatus.claude.path,
            cursorPath: appEnvironment?.toolStatus.cursorAgent.path
        )
    }

    /// The environment a spawned tab's shell gets, minus the one value that
    /// depends on which surface it lands on. **Call off the main actor.**
    ///
    /// Built from `ProcessCompose.PhaseEnvironment.variables`, which is the one
    /// place that assembles the full `ATELIER_*` set plus `ports.yaml` for a
    /// caller with no plan to hand over — the same problem the unattended phases
    /// had. Then one correction, which the Coding Agent tab's own
    /// `terminalEnvVars` makes for the same reason: `TMUX`/`TMUX_PANE` are
    /// cleared, so a tab spawned while tmux mode is on does not inherit the
    /// Agent's session and try to nest.
    ///
    /// **Split from the surface-dependent half on purpose.** This is the
    /// expensive part — `ports.yaml` is read and each declared port is probed
    /// for liveness, and `Git.Operations.defaultBranch` is up to six sequential
    /// git spawns on a cold cache — and none of it depends on the surface. It
    /// used to run inside `spawnTerminalTab`'s `MainActor.run`, because the
    /// surface id is minted by `addTerminal()` and the environment was a closure
    /// over it, so the whole of it ran on the main thread for a tool call the
    /// user did not make. Taking the id out of the only value that needs it lets
    /// the caller do this in its own isolation domain and hop to the main actor
    /// holding a finished dictionary.
    nonisolated static func environmentBase(for plan: AgentTabPlan) -> [String: String] {
        var vars = ProcessCompose.PhaseEnvironment.variables(
            workstreamID: plan.workstreamID,
            projectName: plan.projectName,
            workstreamName: plan.workstreamName,
            projectDirectory: plan.projectDirectory,
            worktreePath: plan.workingDirectory,
            defaultBranch: Git.Operations.defaultBranch(at: plan.projectDirectory),
            slot: plan.slot
        )
        vars["TMUX"] = ""
        vars["TMUX_PANE"] = ""
        return vars
    }

    /// `environmentBase`, addressed to one surface. A dictionary write, so it is
    /// cheap enough to run inside the main-actor hop that mints the id.
    ///
    /// `ATELIER_SURFACE_ID` is *this* surface's, so the agent that starts here
    /// registers as its own peer and is nudged in its own pane. Inheriting the
    /// Agent tab's id is the exact misdelivery the per-surface marker exists to
    /// prevent.
    nonisolated static func environment(base: [String: String], surfaceID: UUID) -> [String: String] {
        var vars = base
        vars["ATELIER_SURFACE_ID"] = surfaceID.uuidString
        return vars
    }

    /// Opens a terminal tab and, when `command` is given, starts it running that.
    ///
    /// The surface is created here rather than left to the view. `WorkspaceModel`
    /// only records the tab; the shell appears when `TerminalSurfaceView` renders
    /// it, and only the selected workstream renders. Creating it eagerly — the
    /// same construction `TerminalSurfaceCache.retrySurface` already does outside
    /// any render pass — is what lets an agent spawn a peer into a workstream the
    /// user is not currently looking at.
    /// `command` and `environment` are closures over the new surface's id
    /// because both depend on it and it does not exist until `addTerminal` runs:
    /// the agent's Claude session is keyed on the surface, and the environment
    /// carries `ATELIER_SURFACE_ID`. Taking them as values would mean either
    /// allocating the id twice or handing the agent the wrong identity.
    @discardableResult
    func spawnTerminalTab(
        workstreamID: UUID,
        title: String?,
        command: (UUID) -> String?,
        environment: (UUID) -> [String: String]
    ) throws -> UUID {
        let context = try context(workstreamID: workstreamID)
        guard let surfaceCache, let app = TerminalApp.shared.app else { throw Failure.appNotReady }

        let surfaceID = context.model.addTerminal()
        if let title, !title.isEmpty {
            context.model.terminalTitles[surfaceID] = title
        }
        let resolved = command(surfaceID)
        _ = surfaceCache.surface(
            for: surfaceID,
            app: app,
            workingDirectory: context.workingDirectory,
            command: resolved,
            environmentVars: environment(surfaceID)
        )
        logger.detailed("open_agent_tab: spawned surface \(surfaceID) agent=\(resolved != nil)")
        return surfaceID
    }

    /// Starts the workstream's **Coding Agent** on a surface the view has not
    /// created yet, running `command`.
    ///
    /// The counterpart to `spawnTerminalTab`, and deliberately much smaller:
    /// there is no tab to add, because the Coding Agent's tab is permanent and
    /// its surface id *is* the workstream id. All that is missing for a
    /// workstream nobody has opened is the surface, and `seedSurface` is what
    /// keeps the view from reconciling it away on the first render.
    ///
    /// Takes the workstream's identity and paths as values rather than resolving
    /// them through `context(workstreamID:)`. That lookup reads the workstream
    /// back out of `ProjectList`, and the caller here is holding a workstream
    /// seconds old whose `worktreePath` is set by a *second* notification — the
    /// same reason `create_workstream` builds its plan from what the launcher
    /// returned.
    func seedCodingAgent(
        workstreamID: UUID,
        workingDirectory: String,
        command: String,
        environment: [String: String]
    ) throws {
        guard let surfaceCache, let app = TerminalApp.shared.app else { throw Failure.appNotReady }
        let seeded = surfaceCache.seedSurface(
            for: workstreamID,
            app: app,
            workingDirectory: workingDirectory,
            command: command,
            environmentVars: environment
        )
        guard seeded else { throw Failure.surfaceAlreadyRunning }
        logger.detailed("create_workstream: seeded the Coding Agent surface for \(workstreamID)")
    }

    /// Whether a surface can be created at all right now.
    ///
    /// Checked before anything is created, alongside the `claude` binary, so a
    /// workstream is never reported as having an agent that no surface is
    /// running. `seedCodingAgent` guards the same two references; this is the
    /// pre-flight, not a substitute for it.
    var canCreateSurfaces: Bool {
        surfaceCache != nil && TerminalApp.shared.app != nil
    }

    /// Resolves a tool-supplied path against the worktree, returning it
    /// **worktree-relative**.
    ///
    /// Accepts a repo-relative path or an absolute one inside the worktree, and
    /// rejects anything that escapes it — including by way of `..`, which is why
    /// this standardizes before comparing rather than checking the raw string.
    /// Pure and static so the traversal cases are testable without a workspace.
    ///
    /// Relative because that is `editorFilePaths`' unit: the file tree and the
    /// Cmd+P finder both store worktree-relative paths there, and
    /// `EditorView.loadFile` resolves whatever it finds against the worktree. An
    /// absolute path handed to `addEditor` gets the worktree prepended a second
    /// time and the tab opens onto "no such file". The strip reuses the same
    /// standardized components the containment test compared, so a worktree
    /// spelled with a symlinked or unnormalized segment cannot make the two
    /// halves disagree.
    nonisolated static func resolvePath(
        _ path: String,
        inWorktree worktree: String,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) throws -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw IPC.ToolError.missingArgument("path") }

        let root = URL(fileURLWithPath: worktree).standardizedFileURL
        let candidate = trimmed.hasPrefix("/")
            ? URL(fileURLWithPath: trimmed).standardizedFileURL
            : root.appendingPathComponent(trimmed).standardizedFileURL

        /// Compare path components, not string prefixes: "/repo/app" is not
        /// inside "/repo/ap", but a prefix test says it is.
        func isInside(_ candidate: URL, _ root: URL) -> Bool {
            let rootParts = root.pathComponents
            return candidate.pathComponents.count > rootParts.count
                && Array(candidate.pathComponents.prefix(rootParts.count)) == rootParts
        }
        let outside = IPC.ToolError.invalidArgument(
            name: "path",
            reason: "must be inside this workstream's worktree (\(root.path))."
        )
        guard isInside(candidate, root) else { throw outside }
        guard fileExists(candidate.path) else {
            throw IPC.ToolError.invalidArgument(name: "path", reason: "no such file: \(candidate.path)")
        }
        // Lexical containment is not enough: `escape -> /etc/passwd` inside the
        // worktree passes it, and the editor follows the link. So both sides are
        // resolved — the root too, since a worktree under `/tmp` or another
        // linked directory resolves elsewhere — and contained again. A path
        // that does not exist resolves to itself, which is what the fake paths
        // in the unit tests rely on. The answer keeps the name the caller used.
        guard isInside(candidate.resolvingSymlinksInPath(), root.resolvingSymlinksInPath()) else { throw outside }
        return candidate.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
    }
}

// MARK: - Whiteboard writes

extension WorkspaceActions {
    /// The host for this workstream's board, created if this is the first write.
    ///
    /// **Created here, eagerly, and never left to a view.** The Whiteboard tab
    /// renders only while the user is looking at this workstream, so relying on
    /// `ensureSingleton` to make a view build the host would mean an agent's
    /// write silently doing nothing whenever the user is elsewhere — which is
    /// most of the time, and is the case the whole offscreen design exists for.
    /// Surfaces are created outside a render pass for the same reason
    /// `open_agent_tab` creates its own.
    ///
    /// **The host is all this hands back; it does not open the tab.** Opening it
    /// here put a pane in the user's workspace for a write that was then
    /// refused — a typo'd `kind`, an id that is not on the board — and the
    /// refusal never mentioned the pane, while every success said "The
    /// Whiteboard tab is open". The model rides along so each write can open the
    /// tab once `apply` has returned; see `openBoardTab`.
    private func whiteboardTarget(
        workstreamID: UUID
    ) throws -> (host: Whiteboard.Host, model: WorkspaceModel) {
        guard let surfaceCache else { throw Failure.appNotReady }
        let context = try context(workstreamID: workstreamID)
        return (surfaceCache.whiteboardHost(for: workstreamID), context.model)
    }

    /// Puts the board on screen, once a write has really landed.
    ///
    /// Called after `Host.apply` returns and never before it: a refused write
    /// must leave the workspace exactly as it found it.
    ///
    /// `ensureSingleton` and never `activateSingleton`: a write makes something
    /// available, it does not decide what the user should be looking at.
    private func openBoardTab(_ model: WorkspaceModel) {
        model.ensureSingleton(.whiteboard)
    }

    /// Adds elements to the caller's board and answers with their real ids.
    ///
    /// Takes the JSON as given rather than a parsed array: the value has to
    /// cross an actor hop to reach this `@MainActor` type, and `[Any]` is not
    /// `Sendable`. `Whiteboard.Write` owns the parse, so a malformed array is
    /// refused in the same voice as every other bad argument.
    /// **Answers with a `note` as well as the ids**, for a write that landed
    /// and is still not what was asked for — see `Whiteboard.Host.Applied`.
    /// The one case today is a mermaid diagram the converter degraded to a
    /// flat image; reporting only the ids told an agent "Added 1 element" for
    /// a diagram that never expanded into the boxes the tool promises.
    func whiteboardAdd(
        workstreamID: UUID,
        elementsJSON: String
    ) async throws -> Whiteboard.Added {
        let target = try whiteboardTarget(workstreamID: workstreamID)
        // One write at a time per board, from its first read of the page to
        // its apply — see `Whiteboard.Host.beginWrite`.
        let ticket = try await target.host.beginWrite()
        defer { target.host.endWrite(ticket) }
        // The live page, not the scene on disk — see `Host.liveState`.
        let live = try await target.host.liveState()
        // Either arm answers with the ids the page reports really landed. For
        // a mermaid diagram that is the only source there is: Swift mints
        // nothing, because how many elements a definition becomes is the
        // converter's answer.
        let arm: Whiteboard.Added.Arm
        let op: [String: Any]
        switch try Whiteboard.Write.plan(fromJSON: elementsJSON, live: live) {
        case let .elements(entries):
            // **Three acts, and the order is the whole of the sizing design.**
            // The batch is validated first, so a bad kind or a colour that is
            // not a colour is refused before the page is asked to do anything.
            // Then the page measures the labels, because a box is now drawn at
            // the size of its words and Swift cannot measure text. Only then is
            // the batch placed — with every element's real height, which is what
            // lets the column floor stop guessing.
            let sizes = try await target.host.measure(Whiteboard.Write.labelsToMeasure(entries))
            let skeletons = Whiteboard.Write.skeletons(entries, sizes: sizes, live: live)
            arm = .elements
            op = ["kind": "add", "elements": skeletons.map(\.json)]
        case let .mermaid(mermaid):
            // Nothing to measure: the converter decides every node's size, and
            // learning them is what the answer's extent is for.
            arm = .mermaid
            op = mermaid.op
        }
        let applied = try await target.host.apply(op)
        openBoardTab(target.model)
        logger.detailed("whiteboard_add: \(applied.ids.count) elements")
        return Whiteboard.Added(arm: arm, applied: applied)
    }

    /// Places a whole arrangement on the caller's board.
    ///
    /// **It goes through the same `{"kind": "add"}` op `whiteboardAdd` uses**,
    /// because `Whiteboard.Arrangement` answers the same `Write.Skeleton`
    /// array `Write.addPlan` does. So the page needs no new arm, and every
    /// invariant it maintains for that op — binding, `edgePoints`, the
    /// `customData` spread — holds here without being restated. A second
    /// expansion path would be a second copy of those invariants, and
    /// `docs/agents/whiteboard.md` is largely a record of what happens when
    /// there are two.
    ///
    /// No `note` in the answer, unlike `whiteboardAdd`: that one exists for a
    /// mermaid diagram the converter silently degraded to an image, and this
    /// arm has no such case — what it plans is what the page expands.
    func whiteboardAddLayout(
        workstreamID: UUID,
        layout: String,
        contentJSON: String
    ) async throws -> Whiteboard.Added {
        let target = try whiteboardTarget(workstreamID: workstreamID)
        // One write at a time per board, from its first read of the page to
        // its apply — see `Whiteboard.Host.beginWrite`.
        let ticket = try await target.host.beginWrite()
        defer { target.host.endWrite(ticket) }
        // The live page, not the scene on disk — see `Host.liveState`. The
        // arrangement needs it for where to start, the same way an unplaced
        // element does.
        let live = try await target.host.liveState()
        let skeletons = try Whiteboard.Arrangement.plan(
            layout: layout, content: contentJSON, live: live
        )
        // **No `measure` act, unlike `whiteboardAdd` above, and that is the
        // arrangement's defining trade rather than an omission.** That arm asks
        // the page for each label's size because it draws a box at the size of
        // its words. This one fixes every container at `columnWidth` and caps
        // the label, so the geometry is decided before the page is involved —
        // which is what lets placement be exact arithmetic, and what the
        // collision claim rests on. A measured arrangement would pack more
        // tightly and is worth doing; it is a different design, not a
        // refinement of this one, because a per-label width moves every
        // constant outside the table they were measured at.
        let applied = try await target.host.apply([
            "kind": "add", "elements": skeletons.map(\.json),
        ])
        openBoardTab(target.model)
        logger.detailed("whiteboard_add_layout: \(layout), \(applied.ids.count) elements")
        // `.elements`, because an arrangement IS a batch of elements: the
        // caller gets a line per rectangle, which here is the only way it
        // learns where anything went.
        return Whiteboard.Added(arm: .elements, applied: applied)
    }

    /// Moves, retexts, recolours or captions one element of the caller's board.
    ///
    /// A caption is the agent's transcription of an image, and is refused for
    /// anything else — `Whiteboard.Write.updatePlan` states why.
    func whiteboardUpdate(
        workstreamID: UUID,
        id: String,
        at: String?,
        text: String?,
        color: String?,
        caption: String? = nil
    ) async throws -> String {
        let target = try whiteboardTarget(workstreamID: workstreamID)
        // One write at a time per board, from its first read of the page to
        // its apply — see `Whiteboard.Host.beginWrite`.
        let ticket = try await target.host.beginWrite()
        defer { target.host.endWrite(ticket) }
        let live = try await target.host.liveState()
        let op = try Whiteboard.Write.updatePlan(
            id: id, at: at, text: text, color: color, caption: caption, live: live
        )
        _ = try await target.host.apply(op)
        openBoardTab(target.model)
        logger.detailed("whiteboard_update: \(id)")
        return id
    }

    /// Removes elements from the caller's board.
    ///
    /// No liveness read: an id that is already gone is success, which is what
    /// makes this tool safe to replay. The page reports which ids were really
    /// there so the answer can say what it actually removed.
    func whiteboardDelete(
        workstreamID: UUID,
        ids: [String]
    ) async throws -> [String] {
        let target = try whiteboardTarget(workstreamID: workstreamID)
        // One write at a time per board, from its first read of the page to
        // its apply — see `Whiteboard.Host.beginWrite`.
        let ticket = try await target.host.beginWrite()
        defer { target.host.endWrite(ticket) }
        let op = try Whiteboard.Write.deletePlan(ids: ids)
        let removed = try await target.host.apply(op).ids
        // After `apply`, like the other two. A delete that matched nothing still
        // ran, so the tab still opens and the note that says so stays true.
        openBoardTab(target.model)
        logger.detailed("whiteboard_delete: \(removed.count) removed")
        return removed
    }
}
