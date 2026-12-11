// ABOUTME: SwiftUI sidebar showing projects as a collapsible tree with workstreams.
// ABOUTME: Supports adding projects via picker/drag-drop and workstreams inline.

import AppKit
import OSLog
import SwiftUI
import UniformTypeIdentifiers

private let logger = Logger(subsystem: "atelier", category: "sidebar")

/// The ids a sidebar `ForEach` should emit rows for, given a cached sort order and
/// the ids that actually exist right now.
///
/// The caches `rebuildSortOrder` fills are **always one frame behind**: `onChange` runs
/// after the body that already observed the mutated `projects`, so every add, remove
/// and purge renders once against a cache that disagrees with the model. That window
/// used to be invisible because the rows only *looked* the same — but rows were keyed
/// by a cached id and their content and `.tag` came from a positional lookup, so in
/// that frame a row could be keyed `X` and tagged `Y`, and two rows could carry the
/// same tag. `List(selection:)` does not survive a duplicate tag: it highlights both,
/// and clicking elsewhere hands the selection straight back to the stale twin.
///
/// So the cache supplies **order and nothing else**. Membership is reconciled against
/// the live ids every render: ids the cache still carries but the model has dropped go
/// away, and ids the model has that the cache has not seen yet are appended in model
/// order, which is what makes a freshly created workstream appear in the frame it is
/// created rather than the one after. The result is duplicate-free, so no two rows can
/// ever share a tag.
func sidebarRowOrder(cached: [UUID]?, actual: [UUID]) -> [UUID] {
    guard let cached else { return actual }
    var seen = Set<UUID>()
    let present = Set(actual)
    var order = cached.filter { present.contains($0) && seen.insert($0).inserted }
    order.append(contentsOf: actual.filter { !seen.contains($0) })
    return order
}

func expandedProjectIDs(afterSelecting selection: SidebarSelection?, current: Set<UUID>, projectIDByWorkstreamID: [UUID: UUID]) -> Set<UUID> {
    guard let selection else { return current }
    var expanded = current
    switch selection {
    case let .project(projectID):
        expanded.insert(projectID)
    case let .workstream(workstreamID):
        if let projectID = projectIDByWorkstreamID[workstreamID] {
            expanded.insert(projectID)
        }
    case .settings, .help:
        break
    }
    return expanded
}

/// The directory new projects and clones are created under, or nil if the
/// setting cannot name one.
///
/// `URL(fileURLWithPath:)` resolves a relative string — and an empty one — against
/// the *process's* working directory, which for a launched app is wherever it
/// happened to start. The base directory is `@AppStorage` with a `?? ""`
/// default, so "unset" is reachable without the user doing anything unusual, and
/// the two callers go straight on to `createDirectory` and `git init`. Refusing
/// here keeps that failure a visible error instead of a repository somewhere
/// nobody chose.
///
/// Surrounding whitespace is trimmed rather than refused: the value is
/// user-editable text and a trailing space is not a reason to reject an
/// otherwise good path.
func projectBaseDirectory(from setting: String) -> URL? {
    let trimmed = setting.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("/") else { return nil }
    return URL(fileURLWithPath: trimmed)
}

extension Notification.Name {
    static let addProject = Notification.Name("atelier.addProject")
    static let chooseProjectDirectory = Notification.Name("atelier.chooseProjectDirectory")
    static let addNew = Notification.Name("atelier.addNew")
}

struct ProjectSidebar: View {
    @Binding var projects: [Project]
    @Binding var selection: SidebarSelection?
    /// The app's one verification runner, handed down rather than taken from
    /// the environment: the purge confirmation's `ArchiveContext` needs the
    /// reference, and nothing here renders a run — an `@EnvironmentObject` would
    /// redraw the whole sidebar on every live poll of every workstream's suite.
    let verificationRunner: Verification.Runner
    let onProjectsChanged: () -> Void

    @State private var showingAddProjectChoice = false
    @State private var showingNewProjectName = false
    @State private var newProjectName = ""
    @State private var newProjectError = ""
    @State private var showingCloneRepo = false
    @State private var cloneRemote = ""
    @State private var cloneDirectoryName = ""
    @State private var cloneDirectoryNameEdited = false
    @State private var cloneError = ""
    @State private var isCloning = false
    @State private var cloneCancellation: BareRepoClone.Cancellation?
    @State private var isDropTargeted = false
    @State private var projectToDelete: UUID?
    @StateObject private var removeConfirmation = Workstream.RemoveConfirmation()
    /// The pending Purge, its warning and its alert copy — see
    /// `Workstream.PurgeConfirmation`. Remove above stays a plain `UUID?`: it
    /// has no warning and no button-title rule to share.
    @StateObject private var purgeConfirmation = Workstream.PurgeConfirmation()
    @State private var expandedProjects: Set<UUID> = SidebarState.loadExpanded()
    @State private var cachedSortedIDs: [UUID] = []
    @State private var cachedSortedWorkstreamIDs: [UUID: [UUID]] = [:]
    @State private var showWorktreeError = false
    @State private var showNotGitRepoError = false
    @State private var showingNewWorkstreamName = false
    @State private var newWorkstreamName = ""
    @State private var newWorkstreamError = ""
    @State private var newWorkstreamPlaceholder = ""
    @State private var pendingWorkstreamProjectID: UUID?
    @State private var pendingWorkstreamBypass: Bool?

    @AppStorage(Shortcut.Settings.buttonEnabledKey) private var shortcutButtonEnabled: Bool = true
    @AppStorage(Shortcut.Settings.branchTemplateKey) private var branchTemplate: String = ""
    /// Keychain presence is not observable, so this is seeded at init and refreshed
    /// whenever Settings posts `Shortcut.Settings.tokenChanged`. It can still go stale if
    /// the item is removed outside the app; that surfaces as a `.noToken` error in the
    /// dialog rather than a hidden button.
    @State private var hasShortcutToken = KeychainTokenStore().hasToken
    @State private var showingShortcutStory = false
    @State private var shortcutStoryInput = ""
    @State private var shortcutError = ""
    /// Set from the `Shortcut.Error` case, so the Settings link never depends on message wording.
    @State private var shortcutErrorNeedsToken = false
    @State private var shortcutFetching = false
    /// Held so Cancel can actually stop it. Without this the fetch completes after the
    /// sheet closes and creates a workstream the user thought they had cancelled.
    @State private var shortcutFetchTask: Task<Void, Never>?
    @State private var showingGitHubBranch = false
    @State private var gitHubBranchInput = ""
    @State private var gitHubBranchError = ""
    @State private var gitHubBranchChecking = false
    /// Held so Cancel can stop the lookup, for the same reason as `shortcutFetchTask`:
    /// a fetch that lands after the dialog closes would create a workstream nobody asked for.
    @State private var gitHubBranchTask: Task<Void, Never>?

    /// Workstream whose row is showing the inline rename field; at most one
    /// at a time. Held here (not per-row) so periodic project mutations
    /// don't drop the edit state when rows rebuild.
    @State private var renamingWorkstreamID: UUID?
    @State private var renamingProjectID: UUID?

    @AppStorage(Project.SortOrder.storageKey) private var workstreamSortOrder: Project.SortOrder = .recent

    private func recomputeSortedIDs() -> [UUID] {
        projects
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map(\.id)
    }

    /// Recompute the per-project workstream sort order.
    ///
    /// This is a cache of *order only*. It used to also hold a `[workstreamID: (Int, Int)]`
    /// pair per workstream, which rows and `.terminalActivity` both indexed into — and a
    /// positional pair into a two-level array is stale for one frame after every mutation
    /// and points at a real, wrong workstream rather than at nothing. `sidebarRowOrder`
    /// makes the display side immune to a stale order; nothing resolves a workstream by
    /// position any more. Do not reintroduce the index.
    private func rebuildSortOrder() {
        var sortedWS: [UUID: [UUID]] = [:]
        for project in projects {
            sortedWS[project.id] = workstreamSortOrder.sorted(project.workstreams).map(\.id)
        }
        cachedSortedWorkstreamIDs = sortedWS
    }

    private func totalWorkstreamCount() -> Int {
        projects.reduce(0) { $0 + $1.workstreams.count }
    }

    private func projectIDByWorkstreamIDSnapshot() -> [UUID: UUID] {
        var map: [UUID: UUID] = [:]
        for project in projects {
            for workstream in project.workstreams {
                map[workstream.id] = project.id
            }
        }
        return map
    }

    private func deferSelectionExpansion(_ selected: SidebarSelection, projectIDByWorkstreamID: [UUID: UUID], scrollProxy: ScrollViewProxy) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            guard selection == selected else { return }
            expandedProjects = expandedProjectIDs(
                afterSelecting: selected,
                current: expandedProjects,
                projectIDByWorkstreamID: projectIDByWorkstreamID
            )
            withAnimation {
                scrollProxy.scrollTo(selected, anchor: .center)
            }
        }
    }

    /// Projects and their workstreams, as rows of the sidebar `List`.
    ///
    /// A project with workstreams is a `DisclosureGroup`; one without is the bare
    /// header row. Three things about that are load-bearing:
    ///
    /// 1. **The group owns the triangle, but not the state.** `isExpanded` is a
    ///    computed `Binding` over `expandedProjects`, so expansion still lands in the
    ///    same `Set` that `SidebarState.saveExpanded` persists and that
    ///    `deferSelectionExpansion` opens on selection. Nothing downstream can tell
    ///    the difference. `ProjectHeaderRow`'s own chevron was deleted when this
    ///    landed — two controls for one piece of state is the trap `Section` has
    ///    under `.listStyle(.sidebar)`, and it is just as available here.
    /// 2. **The header row is the group's *label*, not a `Section` header.** A
    ///    section header is not selectable in `List(selection:)`, and this row must
    ///    stay selectable — it carries `.tag(SidebarSelection.project(_:))`, and
    ///    selecting it is how the project overview opens. Tagging the label works;
    ///    verified against the real sidebar, along with the label's hover buttons
    ///    and context menu, which keep receiving clicks rather than toggling the
    ///    group.
    /// 3. **A childless project reserves no leading column.** The disclosure
    ///    triangle is drawn in `List`'s own gutter, *left* of where row content
    ///    starts, so a placeholder column in the header row compensates for nothing
    ///    — it is 22pt of pure extra indent that leaves an ungrouped project sitting
    ///    out at workstream depth with no triangle above it. Both branches go
    ///    through `projectHeaderRow` unchanged; the alignment falls out for free.
    ///
    /// `.listStyle(.sidebar)` over `DisclosureGroup` with tagged children is not new
    /// here — `ChangesFileTreeSidebar` shipped exactly that shape and only moved to
    /// `.plain` later, for the vibrancy reason its own comment gives.
    private func projectRows() -> some View {
        let rowIDs = sidebarRowOrder(cached: cachedSortedIDs, actual: projects.map(\.id))
        return ForEach(rowIDs, id: \.self) { projectID in
            // An id the model cannot resolve emits no row. It used to resolve to a
            // synthesized `Project(name: "", directory: "")`, whose `id` was a fresh
            // UUID on every evaluation — a blank, untitled row whose selection tag
            // changed identity each render.
            if let project = projects.first(where: { $0.id == projectID }) {
                let hasChildren = !project.workstreams.isEmpty
                let isFirst = projectID == rowIDs.first

                if hasChildren {
                    DisclosureGroup(
                        isExpanded: Binding(
                            get: { expandedProjects.contains(projectID) },
                            set: { on in
                                withAnimation(.easeInOut(duration: 0.15)) {
                                    if on {
                                        expandedProjects.insert(projectID)
                                    } else {
                                        expandedProjects.remove(projectID)
                                    }
                                }
                            }
                        )
                    ) {
                        workstreamRows(project: project)
                    } label: {
                        projectHeaderRow(project: project, isFirst: isFirst)
                            .tag(SidebarSelection.project(project.id))
                    }
                } else {
                    projectHeaderRow(project: project, isFirst: isFirst)
                        .tag(SidebarSelection.project(project.id))
                }
            }
        }
    }

    /// Separation between one project's group and the next is this row's own top
    /// padding, never a `Divider()`. A separator emitted as a sibling of these rows
    /// becomes a phantom row inside `List(selection:)` — untagged, but highlightable
    /// and reachable with the arrow keys.
    private func projectHeaderRow(project: Project, isFirst: Bool) -> some View {
        let isSelected = selection == .project(project.id)
        return ProjectHeaderRow(
            project: project,
            isGitRepo: appEnv.isGitRepo(project.directory),
            githubURL: appEnv.githubURL(for: project.directory),
            externalApps: appEnv.installedExternalApps,
            onAdd: { logger.warning("[Atelier] onAdd button tapped for project \(project.name, privacy: .public)"); addWorkstream(for: project.id) },
            onAddWithPermissions: { addWorkstream(for: project.id, bypassPermissions: true) },
            onAddWithoutPermissions: { addWorkstream(for: project.id, bypassPermissions: false) },
            showShortcutButton: Shortcut.Settings.shouldShowButton(
                isGitRepo: appEnv.isGitRepo(project.directory),
                toggleEnabled: shortcutButtonEnabled,
                hasToken: hasShortcutToken
            ),
            onAddFromShortcut: { addWorkstreamFromShortcut(for: project.id) },
            // Both halves are already cached in AppEnvironment and refreshed on its own
            // schedule — asking git or gh from a row body would spawn a subprocess per render.
            // `hasGitHubRemote` is the half that genuinely is: the path-validity sweep
            // probes every project's own directory every 15s. `githubURL`, which used to
            // stand here, is not — see `shouldShowBranchButton`.
            showGitHubButton: GitHub.Operations.shouldShowBranchButton(
                isGitRepo: appEnv.isGitRepo(project.directory),
                hasGitHubRemote: appEnv.hasGitHubRemote(project.directory)
            ),
            onAddFromGitHub: { addWorkstreamFromGitHub(for: project.id) },
            isSelected: isSelected,
            isRenaming: Binding(
                get: { renamingProjectID == project.id },
                set: { renamingProjectID = $0 ? project.id : nil }
            ),
            onRenameCommit: { commitProjectRename(projectID: project.id, input: $0) },
            onDelete: { projectToDelete = project.id }
        )
        .padding(.leading, Layout.projectTitleGap)
        .padding(.top, isFirst ? 0 : Layout.projectGroupGap)
        .foregroundStyle(isSelected ? SidebarStyle.selectedForeground : Color.primary)
        .listRowBackground(SidebarStyle.rowBackground(isSelected: isSelected))
        // `.plain` draws a separator under every row; the sidebar groups by
        // spacing and the spine, so none is wanted under projects or workstreams.
        .listRowSeparator(.hidden)
    }

    /// Sizes for the sidebar's grouping. Collected rather than inlined because the
    /// three horizontal ones are a single decision: the trim pulls the group left,
    /// the spine sits at the edge that leaves, `spineGap` is measured from the spine,
    /// and `projectTitleGap` is what the spine is aligned against — moving one alone
    /// puts the hairline somewhere the rows are not. The two vertical ones,
    /// `projectGroupGap` and `spineOverhang`, are independent of all that.
    private enum Layout {
        /// Air above each project group but the first.
        static let projectGroupGap: CGFloat = 8
        /// Between `List`'s disclosure-triangle gutter and the project name.
        /// Applied to childless projects too, which have no triangle, so every
        /// project name still starts at one x.
        static let projectTitleGap: CGFloat = 4
        /// Pulls the workstream rows back toward the leading edge.
        /// `DisclosureGroup`'s own indent is generous for rows this dense.
        static let workstreamIndentTrim: CGFloat = -10
        /// Between the spine and the workstream row's content.
        static let spineGap: CGFloat = 11
        /// The spine's thickness. Wide enough to read as the group's colour.
        static let spineWidth: CGFloat = 2
        /// How far each row's spine segment overhangs its own bounds, so adjacent
        /// segments meet instead of leaving a dotted trail down the group. Half the
        /// inter-row spacing at each end.
        static let spineOverhang: CGFloat = 3
    }

    /// The workstreams of one project, as the content of its `DisclosureGroup`.
    ///
    /// Each row draws its own segment of the tree-guide spine. That is not a
    /// stylistic choice: these rows are siblings of the `List`, so there is no
    /// container to stroke down the side of — wrapping them in one would collapse
    /// them into a single row and take per-workstream selection with it. The
    /// segments are given a negative vertical padding so they overlap into their
    /// neighbours and read as one continuous line.
    private func workstreamRows(project: Project) -> some View {
        let rowIDs = sidebarRowOrder(
            cached: cachedSortedWorkstreamIDs[project.id],
            actual: project.workstreams.map(\.id)
        )
        return ForEach(rowIDs, id: \.self) { workstreamID in
            // Resolved by id, from this project's own workstreams — never by a cached
            // `(project, workstream)` index pair. A positional pair is global, so a stale
            // one could make one project's group render another's rows while that project
            // rendered them too, and tag both copies alike.
            if let workstream = project.workstreams.first(where: { $0.id == workstreamID }) {
                let facts = appEnv.facts(for: workstream.worktreePath)
                let pr = appEnv.pullRequest(forWorktree: workstream.worktreePath, in: project.directory)
                let wsRuns = agentStateTracker.runs(for: workstream.id)
                let mainRun = wsRuns.first(where: \.isMain)
                let subRuns = wsRuns.filter { !$0.isMain }
                let isSelected = selection == .workstream(workstream.id)

                VStack(alignment: .leading, spacing: 2) {
                    WorkstreamRow(
                        name: workstream.label,
                        branchName: facts?.branch,
                        worktreePath: workstream.worktreePath,
                        isPathValid: facts?.isPathValid ?? true,
                        isSelected: isSelected,
                        agentState: agentStateTracker.state(for: workstream.id),
                        hasLiveSession: agentStateTracker.hasLiveSession(for: workstream.id),
                        channelDown: channelProbe.state.isDown,
                        mainActivity: mainRun?.activity,
                        // Passed regardless of whether the main run
                        // is still rostered: the tracker keeps the
                        // last reading after a turn ends so the bar
                        // persists (dimmed) at Done/Idle.
                        mainContextUsage: agentStateTracker.mainContextUsage(for: workstream.id),
                        startedAt: mainRun?.startedAt,
                        githubURL: appEnv.githubURL(for: project.directory),
                        externalApps: appEnv.installedExternalApps,
                        taskDescription: facts?.taskDescription,
                        prTitle: pr?.title,
                        prNumber: pr?.number,
                        prStatus: pr?.status,
                        group: workstream.group,
                        isRenaming: Binding(
                            get: { renamingWorkstreamID == workstream.id },
                            set: { renamingWorkstreamID = $0 ? workstream.id : nil }
                        ),
                        onRemove: { removeConfirmation.confirm(workstreamID: workstream.id) },
                        onPurge: { confirmPurge(workstream) },
                        onRenameCommit: { commitRename(workstreamID: workstream.id, input: $0) },
                        onGroupChange: { commitGroup(workstreamID: workstream.id, group: $0) }
                    )

                    // The roster is agent detail, and agent detail is shown for
                    // the selected workstream only — see `WorkstreamRow.body`.
                    if isSelected, !subRuns.isEmpty {
                        WorkstreamAgentRosterView(runs: subRuns, channelDown: channelProbe.state.isDown) {
                            selectAndFocusAgent(workstreamID: workstream.id)
                        }
                        .padding(.leading, 6)
                    }
                }
                .padding(.leading, Layout.spineGap)
                .overlay(alignment: .leading) {
                    // The spine segment is the group: the group's colour when the
                    // workstream has one, gray when it does not.
                    Rectangle()
                        .fill(workstream.group?.color ?? Workstream.Group.noneColor)
                        .frame(width: Layout.spineWidth)
                        .padding(.vertical, -Layout.spineOverhang)
                        .accessibilityHidden(true)
                }
                .padding(.leading, Layout.workstreamIndentTrim)
                .listRowSeparator(.hidden)
                .foregroundStyle(isSelected ? SidebarStyle.selectedForeground : Color.primary)
                .listRowBackground(SidebarStyle.rowBackground(isSelected: isSelected))
                .tag(SidebarSelection.workstream(workstream.id))
            }
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 4) {
            // Gated on the probe's verdict and *nothing else*, which is the
            // whole reason it exists rather than leaving the row words to carry
            // this. A channel broken before any event ever arrived leaves every
            // workstream with `hasLiveSession == false`, so no row draws a
            // status line at all — the one case the feature is for would
            // otherwise be exactly as invisible as before it existed.
            if channelProbe.state.isDown {
                HookChannelBanner()
            }

            UsageMeterView()

            HStack {
                SidebarBottomButton(icon: "plus") {
                    showingAddProjectChoice = true
                }
                .accessibilityLabel("Add project")
                Spacer()
                SidebarBottomButton(icon: "questionmark.circle") {
                    AppCommandChannel.shared.send(.openHelp)
                }
                .accessibilityLabel("Help")
                SidebarBottomButton(icon: "gear") {
                    AppCommandChannel.shared.send(.openSettings(pane: nil))
                }
                .accessibilityLabel("Settings")
            }
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 4)
    }

    var body: some View {
        sidebar
            .alert(
                "Remove Project",
                isPresented: Binding(
                    get: { projectToDelete != nil },
                    set: {
                        if !$0 {
                            projectToDelete = nil
                        }
                    }
                )
            ) {
                Button("Cancel", role: .cancel) { projectToDelete = nil }
                Button("Remove", role: .destructive) {
                    if let id = projectToDelete {
                        deleteProject(id: id)
                    }
                }
            } message: {
                if let id = projectToDelete, let project = projects.first(where: { $0.id == id }) {
                    Text(String(format: NSLocalizedString("Remove \"%@\" from the list? Files in %@ will not be deleted.", comment: ""), project.name, project.directory))
                }
            }
            .removeConfirmationAlert(
                removeConfirmation,
                archiving: Workstream.ArchiveContext(
                    projects: $projects,
                    surfaceCache: surfaceCache,
                    tmuxPath: appEnv.toolStatus.tmux.path,
                    verificationRunner: verificationRunner,
                    agentStateTracker: agentStateTracker
                ),
                selection: $selection
            ) { _ in
                rebuildSortOrder()
                onProjectsChanged()
            }
            .purgeConfirmationAlert(
                purgeConfirmation,
                archiving: Workstream.PurgeConfirmation.ArchiveContext(
                    projects: $projects,
                    surfaceCache: surfaceCache,
                    tmuxPath: appEnv.toolStatus.tmux.path,
                    verificationRunner: verificationRunner,
                    agentStateTracker: agentStateTracker
                )
            ) { completion in
                guard case let .workstream(wsID, projectID) = completion else { return }
                rebuildSortOrder()
                if case let .workstream(id) = selection, id == wsID {
                    // The first row the user can see, which under `.recent` is not
                    // `workstreams.first` — that is storage order.
                    selection = cachedSortedWorkstreamIDs[projectID]?.first
                        .map { SidebarSelection.workstream($0) } ?? .project(projectID)
                }
                onProjectsChanged()
            }
            .alert(
                "Worktree Creation Failed",
                isPresented: $showWorktreeError
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Could not create the git worktree. The branch may already exist, or there may be an ongoing merge or rebase.")
            }
            .alert(
                "Not a Git Repository",
                isPresented: $showNotGitRepoError
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Workstreams require a git repository. Initialize one with git init or select a different directory.")
            }
    }

    private var sidebar: some View {
        sidebarList
            .sheet(isPresented: $showingAddProjectChoice) {
                AddProjectChoiceSheet(
                    onCloneRepo: {
                        showingAddProjectChoice = false
                        cloneRemote = ""
                        cloneDirectoryName = ""
                        cloneDirectoryNameEdited = false
                        cloneError = ""
                        isCloning = false
                        showingCloneRepo = true
                    },
                    onNewProject: {
                        showingAddProjectChoice = false
                        newProjectName = ""
                        newProjectError = ""
                        showingNewProjectName = true
                    },
                    onExistingDirectory: {
                        showingAddProjectChoice = false
                        openDirectoryPicker()
                    },
                    onCancel: { showingAddProjectChoice = false }
                )
            }
            .sheet(isPresented: $showingCloneRepo) {
                CloneRepoSheet(
                    remote: $cloneRemote,
                    directoryName: $cloneDirectoryName,
                    error: $cloneError,
                    isCloning: isCloning,
                    baseDirectory: baseDirectory,
                    onRemoteChanged: { updateSuggestedCloneDirectoryName(from: $0) },
                    onDirectoryNameEdited: { cloneDirectoryNameEdited = true },
                    onClone: { cloneRepository() },
                    onCancel: { cancelClone() }
                )
            }
            .sheet(isPresented: $showingNewProjectName) {
                NewProjectSheet(
                    name: $newProjectName,
                    error: $newProjectError,
                    baseDirectory: baseDirectory,
                    onAdd: { createNewProject() },
                    onCancel: { showingNewProjectName = false }
                )
            }
            .sheet(isPresented: $showingNewWorkstreamName) {
                NewWorkstreamSheet(
                    name: $newWorkstreamName,
                    error: $newWorkstreamError,
                    projectName: pendingWorkstreamProjectID.flatMap { id in projects.first(where: { $0.id == id })?.name } ?? "",
                    placeholder: newWorkstreamPlaceholder,
                    onAdd: { createWorkstream() },
                    onCancel: {
                        showingNewWorkstreamName = false
                        pendingWorkstreamProjectID = nil
                        pendingWorkstreamBypass = nil
                    }
                )
            }
            .sheet(isPresented: $showingShortcutStory) {
                ShortcutStorySheet(
                    storyInput: $shortcutStoryInput,
                    error: $shortcutError,
                    showsSettingsLink: shortcutErrorNeedsToken,
                    isFetching: shortcutFetching,
                    projectName: pendingWorkstreamProjectID.flatMap { id in projects.first(where: { $0.id == id })?.name } ?? "",
                    onCreate: { createWorkstreamFromShortcut() },
                    onOpenSettings: {
                        showingShortcutStory = false
                        AppCommandChannel.shared.send(.openSettings(pane: .integrations))
                    },
                    onCancel: {
                        shortcutFetchTask?.cancel()
                        shortcutFetchTask = nil
                        shortcutFetching = false
                        showingShortcutStory = false
                        pendingWorkstreamProjectID = nil
                    }
                )
            }
            .sheet(isPresented: $showingGitHubBranch) {
                GitHubBranchSheet(
                    branchInput: $gitHubBranchInput,
                    error: $gitHubBranchError,
                    isChecking: gitHubBranchChecking,
                    projectName: pendingWorkstreamProjectID.flatMap { id in projects.first(where: { $0.id == id })?.name } ?? "",
                    onCreate: { createWorkstreamFromGitHubBranch() },
                    onCancel: {
                        gitHubBranchTask?.cancel()
                        gitHubBranchTask = nil
                        gitHubBranchChecking = false
                        showingGitHubBranch = false
                        pendingWorkstreamProjectID = nil
                    }
                )
            }
            .onReceive(NotificationCenter.default.publisher(for: Shortcut.Settings.tokenChanged)) { _ in
                hasShortcutToken = KeychainTokenStore().hasToken
            }
            .onReceive(NotificationCenter.default.publisher(for: .addProject)) { _ in
                showingAddProjectChoice = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .chooseProjectDirectory)) { _ in
                openDirectoryPicker()
            }
            // The object, when present, is the `bypassPermissions` choice the add
            // menu's two variants make; the palette posts it for those two rows.
            // Absent means "use the `atelier.bypassPermissions` default", which is
            // what every other producer of this notification wants.
            .onReceive(NotificationCenter.default.publisher(for: .addNew)) { note in
                let bypass = note.object as? Bool
                if case let .workstream(wsID) = selection,
                   let project = projects.first(where: { $0.workstreams.contains(where: { $0.id == wsID }) })
                {
                    addWorkstream(for: project.id, bypassPermissions: bypass)
                } else if case let .project(pid) = selection {
                    addWorkstream(for: pid, bypassPermissions: bypass)
                } else {
                    showingAddProjectChoice = true
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .renameWorkstream)) { _ in
                beginRenameOfSelectedWorkstream()
            }
            .onReceive(NotificationCenter.default.publisher(for: .openDirectory)) { notification in
                guard let directory = notification.object as? String else { return }
                addProject(name: URL(fileURLWithPath: directory).lastPathComponent, directory: directory)
            }
    }

    private var sidebarList: some View {
        // **No `GeometryReader` around this.** One wrapped the whole sidebar
        // here until it was removed, with its proxy discarded — the last real
        // use, `.frame(height: max(80, geo.size.height * 0.2))`, went in #101
        // and left the container standing.
        //
        // It is not free. A `GeometryReader` reports the parent's proposal as
        // its own size and never propagates its content's size back up, and it
        // can only hand the closure a proxy once its own size has resolved — so
        // the children are laid out downstream of the previous pass rather than
        // in it. `List` under `.listStyle(.sidebar)` is an `NSTableView`, which
        // caches row rects and invalidates them on a bounds change, and across
        // that extra hop the bounds change and the SwiftUI row updates arrive in
        // no guaranteed order. Dragging the sidebar divider left rows painted at
        // their pre-resize frames: a selected row's highlight capsule stranded at
        // the old width, over rows it did not belong to, still taking content
        // updates but no longer taking geometry.
        //
        // If something here needs the container's size, read it from somewhere
        // that does not take part in layout — `.onGeometryChange(for:of:action:)`,
        // or a `GeometryReader` inside `.background` — or express the intent with
        // `.containerRelativeFrame(_:)`. Do not wrap the `List` again.
        VStack(spacing: 0) {
            ScrollViewReader { scrollProxy in
                List(selection: $selection) {
                    projectRows()
                }
                // `.plain` on a hidden scroll background, as `ChangesFileTreeSidebar`
                // does, so the tinted surface below shows through instead of the
                // `.sidebar` vibrancy material. The selection is the rows' own
                // flat fill — `SidebarStyle` says why the system one is turned off.
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onChange(of: selection) { _, sel in
                    guard let sel else { return }
                    deferSelectionExpansion(sel, projectIDByWorkstreamID: projectIDByWorkstreamIDSnapshot(), scrollProxy: scrollProxy)
                }
            } // ScrollViewReader

            // Bottom bar (always visible)
            bottomBar
        }
        .background(SidebarStyle.surface.ignoresSafeArea())
        .onReceive(NotificationCenter.default.publisher(for: .terminalActivity)) { notification in
            guard let wsID = notification.object as? UUID else { return }
            guard let pi = projects.firstIndex(where: { $0.workstreams.contains(where: { $0.id == wsID }) }),
                  let wi = projects[pi].workstreams.firstIndex(where: { $0.id == wsID })
            else { return }
            let now = Date()
            projects[pi].lastAccessedAt = now
            projects[pi].workstreams[wi].lastAccessedAt = now
            onProjectsChanged()
            // Only `.recent` can be reordered by a timestamp write, and this fires on
            // every burst of terminal output — so under `.alphabetical` the re-sort is
            // pure work for an order that cannot have changed. Projects themselves are
            // always A–Z and never re-sorted here.
            if workstreamSortOrder == .recent {
                cachedSortedWorkstreamIDs[projects[pi].id] = workstreamSortOrder
                    .sorted(projects[pi].workstreams)
                    .map(\.id)
            }
        }
        .onAppear {
            cachedSortedIDs = recomputeSortedIDs()
            rebuildSortOrder()
        }
        .onChange(of: expandedProjects) { _, newValue in SidebarState.saveExpanded(newValue) }
        .onChange(of: workstreamSortOrder) { _, _ in rebuildSortOrder() }
        .onChange(of: projects.count) { _, _ in
            cachedSortedIDs = recomputeSortedIDs()
            rebuildSortOrder()
        }
        .onChange(of: totalWorkstreamCount()) { _, _ in
            rebuildSortOrder()
        }
        .overlay {
            if isDropTargeted {
                Rectangle()
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .background(Color.accentColor.opacity(0.08))
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
    }

    // MARK: - Workstream management

    @AppStorage("atelier.bypassPermissions") private var defaultBypass: Bool = false

    private func addWorkstream(for projectID: UUID, bypassPermissions: Bool? = nil) {
        logger.warning("[Atelier] addWorkstream called for projectID=\(projectID, privacy: .public)")
        guard let index = projects.firstIndex(where: { $0.id == projectID }) else {
            logger.warning("[Atelier] addWorkstream: project not found")
            return
        }
        let project = projects[index]
        logger.warning("[Atelier] addWorkstream: project=\(project.name, privacy: .public) dir=\(project.directory, privacy: .public)")

        guard Git.Operations.isGitRepo(at: project.checkout) else {
            logger.warning("[Atelier] addWorkstream: not a git repo")
            showNotGitRepoError = true
            return
        }
        logger.warning("[Atelier] addWorkstream: is git repo")

        let existingNames = Set(project.workstreams.map(\.name))
        newWorkstreamName = ""
        newWorkstreamError = ""
        newWorkstreamPlaceholder = NameGenerator.generate(avoiding: existingNames)
        pendingWorkstreamProjectID = projectID
        pendingWorkstreamBypass = bypassPermissions
        showingNewWorkstreamName = true
    }

    private func addWorkstreamFromShortcut(for projectID: UUID) {
        guard let index = projects.firstIndex(where: { $0.id == projectID }) else { return }
        guard Git.Operations.isGitRepo(at: projects[index].checkout) else {
            showNotGitRepoError = true
            return
        }
        shortcutStoryInput = ""
        shortcutError = ""
        shortcutFetching = false
        pendingWorkstreamProjectID = projectID
        showingShortcutStory = true
    }

    /// Fetches the story, then creates a workstream named by Shortcut's own suggested
    /// branch name. Nothing is created if the fetch fails.
    private func createWorkstreamFromShortcut() {
        guard let projectID = pendingWorkstreamProjectID,
              let index = projects.firstIndex(where: { $0.id == projectID })
        else { return }

        // Cleared up front so a stale auth failure from a previous attempt does not
        // leave the Settings link showing next to an unrelated validation message.
        shortcutErrorNeedsToken = false

        guard let storyID = Shortcut.StoryID.parse(shortcutStoryInput) else {
            shortcutError = NSLocalizedString(
                "Enter a story id.",
                comment: "Shortcut story input validation error"
            )
            return
        }

        let project = projects[index]
        let bypass = defaultBypass
        shortcutError = ""
        shortcutFetching = true

        shortcutFetchTask = Task {
            do {
                let story = try await Shortcut.Client().story(id: storyID)
                // The sheet may have been cancelled while the request was in flight; the
                // 15s timeout makes that window wide on a slow network. Creating a
                // workstream after the user dismissed the dialog is the worst outcome here.
                guard !Task.isCancelled, pendingWorkstreamProjectID == projectID else { return }
                shortcutFetching = false

                // The render and the two collisions are `Shortcut.WorkstreamName`'s,
                // shared with `create_shortcut_workstream` so the sheet and the tool
                // cannot drift. Only the *decision* is shared — the wording is one
                // per consumer, and this one takes `localizedMessage` because it is
                // user copy where the tool's is an instruction to an agent. The two
                // collisions are distinct and their order matters: checking only the
                // name let the same story through twice under a changed Branch Name
                // Pattern, and blamed the story when an unrelated workstream happened
                // to match the name.
                let name: String
                switch Shortcut.WorkstreamName.resolve(
                    template: branchTemplate,
                    story: story,
                    existing: project.workstreams
                ) {
                case let .success(resolved):
                    name = resolved
                case let .failure(refusal):
                    shortcutError = refusal.localizedMessage
                    return
                }

                showingShortcutStory = false
                pendingWorkstreamProjectID = nil
                // Keep the story we just fetched: it carries the description, and the
                // worktree path it will be cached under does not exist yet.
                appEnv.stageShortcutStory(story)
                startLaunch(
                    project: project,
                    projectID: projectID,
                    name: name,
                    bypass: bypass,
                    shortcutStoryID: story.id
                )
            } catch let error as Shortcut.Error {
                guard !Task.isCancelled, pendingWorkstreamProjectID == projectID else { return }
                shortcutFetching = false
                shortcutError = error.message
                shortcutErrorNeedsToken = error.needsToken
            } catch {
                guard !Task.isCancelled, pendingWorkstreamProjectID == projectID else { return }
                shortcutFetching = false
                shortcutError = error.localizedDescription
                shortcutErrorNeedsToken = false
            }
        }
    }

    private func addWorkstreamFromGitHub(for projectID: UUID) {
        guard let index = projects.firstIndex(where: { $0.id == projectID }) else { return }
        guard Git.Operations.isGitRepo(at: projects[index].checkout) else {
            showNotGitRepoError = true
            return
        }
        gitHubBranchInput = ""
        gitHubBranchError = ""
        gitHubBranchChecking = false
        pendingWorkstreamProjectID = projectID
        showingGitHubBranch = true
    }

    /// What the pre-flight found, decided off the main actor.
    ///
    /// The whole point of asking before creating anything: git refuses to check one branch
    /// out twice and reports a missing branch as an ordinary failure, and both of those
    /// arrive too late to say anything useful — after the optimistic row is already drawn.
    private enum GitHubBranchPreflight {
        case ready
        case missingOnOrigin
        case checkedOutAt(String)
    }

    /// Confirms origin really has the branch, and that no worktree already holds it, before
    /// a workstream exists. Nothing is created if either check fails.
    private func createWorkstreamFromGitHubBranch() {
        guard let projectID = pendingWorkstreamProjectID,
              let index = projects.firstIndex(where: { $0.id == projectID })
        else { return }

        let branch: String
        switch GitHub.BranchInput.branch(from: gitHubBranchInput) {
        case let .success(name):
            branch = name
        case let .failure(rejection):
            gitHubBranchError = rejection.message
            return
        }

        let project = projects[index]
        guard !project.workstreams.contains(where: { $0.name == branch }) else {
            gitHubBranchError = NSLocalizedString(
                "A workstream with this name already exists.",
                comment: "Error when the workstream name collides with an existing workstream"
            )
            return
        }

        let bypass = defaultBypass
        let projectPath = project.checkout
        gitHubBranchError = ""
        gitHubBranchChecking = true

        gitHubBranchTask = Task {
            // Detached because both checks are git subprocesses, and one of them fetches:
            // run on the main actor they would freeze the dialog they are drawing a spinner in.
            // The local lookup goes first so an already-checked-out branch never waits on a fetch.
            let preflight = await Task.detached { () -> GitHubBranchPreflight in
                if let holder = Git.Operations.worktreePath(forBranch: branch, at: projectPath) {
                    return .checkedOutAt(holder)
                }
                guard Git.Operations.remoteBranchTip(at: projectPath, branch: branch) != nil else {
                    return .missingOnOrigin
                }
                return .ready
            }.value

            // The dialog may have been cancelled while the fetch was in flight; on a slow
            // link that window is seconds wide.
            guard !Task.isCancelled, pendingWorkstreamProjectID == projectID else { return }
            gitHubBranchChecking = false

            switch preflight {
            case .missingOnOrigin:
                gitHubBranchError = String(
                    format: NSLocalizedString(
                        "origin has no branch named %@.",
                        comment: "Error when the typed branch does not exist on the GitHub remote"
                    ),
                    branch
                )
            case let .checkedOutAt(path):
                gitHubBranchError = String(
                    format: NSLocalizedString(
                        "That branch is already checked out at %@.",
                        comment: "Error when another worktree already holds the requested branch"
                    ),
                    path.abbreviatedPath
                )
            case .ready:
                showingGitHubBranch = false
                pendingWorkstreamProjectID = nil
                startLaunch(
                    project: project,
                    projectID: projectID,
                    name: branch,
                    bypass: bypass,
                    existingBranch: branch
                )
            }
        }
    }

    private func createWorkstream() {
        guard let projectID = pendingWorkstreamProjectID else { return }
        guard let index = projects.firstIndex(where: { $0.id == projectID }) else {
            showingNewWorkstreamName = false
            return
        }
        let project = projects[index]
        let existingNames = Set(project.workstreams.map(\.name))

        let typedName = newWorkstreamName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typedName.isEmpty {
            guard Git.Operations.isValidBranchName(typedName) else {
                newWorkstreamError = NSLocalizedString(
                    "That name isn't valid for a git branch.",
                    comment: "Error when the workstream name is not a valid git branch name"
                )
                return
            }
            guard !existingNames.contains(typedName) else {
                newWorkstreamError = NSLocalizedString(
                    "A workstream with this name already exists.",
                    comment: "Error when the workstream name collides with an existing workstream"
                )
                return
            }
        }

        let bypass = pendingWorkstreamBypass ?? defaultBypass
        let name = typedName.isEmpty ? NameGenerator.generate(avoiding: existingNames) : typedName
        logger.warning("[Atelier] createWorkstream: \(typedName.isEmpty ? "generated" : "user") name=\(name, privacy: .public)")

        showingNewWorkstreamName = false
        pendingWorkstreamProjectID = nil
        pendingWorkstreamBypass = nil
        startLaunch(project: project, projectID: projectID, name: name, bypass: bypass)
    }

    /// Hands the creation sequence to `Workstream.Launcher`, which owns it for
    /// every producer — these three entry points, `ProjectOverviewView`'s
    /// adoption, and `create_workstream` over IPC.
    ///
    /// This function used to *be* that sequence, on its own `DispatchQueue`,
    /// with its own rollback. What is left is what only a mounted view can do:
    /// expanding the project's row so the optimistic workstream is visible, and
    /// raising the alert when the launch refuses. `rebuildSortOrder()` is no
    /// longer called here and is not lost — the `.onChange(of:
    /// totalWorkstreamCount())` and `.onChange(of: projects.count)` handlers
    /// above fire in the same update cycle, and the explicit call was already
    /// redundant with them.
    ///
    /// `existingBranch` decides *which* git operation the launcher runs, and it
    /// is not cosmetic: `createWorktree` cuts a new branch from the base branch,
    /// so using it for a branch that lives on origin succeeds and produces a
    /// worktree holding the base branch's code under the name the user asked
    /// for. This view used to assemble that git call itself; it now names the
    /// choice — `Workstream.Launcher.WorktreeSource` — and the launcher runs it.
    /// The two operations stay distinct and neither is routed through the other:
    /// see CLAUDE.md, "Two ways to create a worktree, and they are not
    /// interchangeable".
    private func startLaunch(
        project: Project,
        projectID: UUID,
        name: String,
        bypass: Bool,
        shortcutStoryID: Int? = nil,
        existingBranch: String? = nil
    ) {
        expandedProjects.insert(projectID)

        Task {
            do {
                _ = try await Workstream.Launcher.shared.launch(
                    in: Workstream.Launcher.target(for: project),
                    requestedName: name,
                    bypassPermissions: bypass,
                    select: true,
                    shortcutStoryID: shortcutStoryID,
                    source: existingBranch.map { .existingRemoteBranch($0) } ?? .newBranch
                )
            } catch {
                // Every refusal lands on one alert, deliberately. The launcher
                // also throws `.invalidName` and `.nameInUse`, which each of
                // these three entry points has already checked against the same
                // rules — so reaching them here means a race, by which point the
                // sheet that owns the field-level message is dismissed and there
                // is nowhere else to say it.
                logger.warning("[Atelier] startLaunch failed: \(error.localizedDescription, privacy: .public)")
                showWorktreeError = true
            }
        }
    }

    @EnvironmentObject private var surfaceCache: TerminalSurfaceCache
    @EnvironmentObject private var appEnv: AppEnvironment
    @EnvironmentObject private var agentStateTracker: Workstream.AgentStateTracker
    @EnvironmentObject private var channelProbe: HookChannelProbe

    private func confirmPurge(_ workstream: Workstream) {
        purgeConfirmation.confirm(workstream: workstream)
    }

    /// Selects a workstream and focuses its Coding Agent tab. When the
    /// workstream isn't already selected, focus is deferred briefly so the
    /// detail pane can swap to the new container first.
    private func selectAndFocusAgent(workstreamID: UUID) {
        if case let .workstream(selected) = selection, selected == workstreamID {
            NotificationCenter.default.post(name: .focusAgent, object: nil)
            return
        }
        selection = SidebarSelection.workstream(workstreamID)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            NotificationCenter.default.post(name: .focusAgent, object: nil)
        }
    }

    /// Commit a project rename from the sidebar.
    ///
    /// Writes `Project.name` directly rather than adding a `displayName` override
    /// the way `Workstream` does. A workstream's `name` tracks its git branch, so it
    /// needs something to fall back to; a project's does not track anything, and
    /// `ProjectOverviewView`'s title field has always written this same field — a
    /// second, overriding one would make the two editors disagree about what the
    /// project is called.
    ///
    /// An empty or whitespace-only input keeps the current name. `Workstream`'s
    /// equivalent reads empty as "clear the override and follow the branch again";
    /// here there is nothing to fall back to, so honouring it would leave a nameless
    /// row that could only be fixed from the overview pane.
    private func commitProjectRename(projectID: UUID, input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = projects.firstIndex(where: { $0.id == projectID }),
              projects[index].name != trimmed
        else { return }
        projects[index].name = trimmed
        onProjectsChanged()
        // Projects are ordered A-Z, so a rename can move this row.
        cachedSortedIDs = recomputeSortedIDs()
        rebuildSortOrder()
    }

    private func commitRename(workstreamID: UUID, input: String) {
        guard let pi = projects.firstIndex(where: { $0.id == workstreamProjectID(for: workstreamID) }),
              let wi = projects[pi].workstreams.firstIndex(where: { $0.id == workstreamID }) else { return }
        projects[pi].workstreams[wi].applyRename(input)
        onProjectsChanged()
        // `.alphabetical` sorts on `label`, which this just changed.
        rebuildSortOrder()
    }

    private func commitGroup(workstreamID: UUID, group: Workstream.Group?) {
        guard let pi = projects.firstIndex(where: { $0.id == workstreamProjectID(for: workstreamID) }),
              projects[pi].setGroup(group, forWorkstream: workstreamID) else { return }
        onProjectsChanged()
    }

    /// Begin an inline rename of the selected workstream (⌘⇧R / palette),
    /// expanding its project so the row is visible.
    private func beginRenameOfSelectedWorkstream() {
        guard case let .workstream(wsID) = selection,
              let projectID = workstreamProjectID(for: wsID) else { return }
        expandedProjects.insert(projectID)
        renamingWorkstreamID = wsID
    }

    private func workstreamProjectID(for workstreamID: UUID) -> UUID? {
        for project in projects where project.workstreams.contains(where: { $0.id == workstreamID }) {
            return project.id
        }
        return nil
    }

    // MARK: - Project management

    private func deleteProject(id: UUID) {
        // Through `Archiver`, not a hand-rolled pair of cleanup calls: deleting
        // a project ends every workstream in it, and this used to do only two
        // of the ten things ending one involves. See `removeAllWorkstreams`.
        if let project = projects.first(where: { $0.id == id }) {
            Workstream.Archiver.removeAllWorkstreams(
                in: project,
                surfaceCache: surfaceCache,
                tmuxPath: appEnv.toolStatus.tmux.path,
                verificationRunner: verificationRunner,
                agentStateTracker: agentStateTracker
            )
        }
        projects.removeAll { $0.id == id }
        // Eagerly, not left to `onChange(of: projects.count)`, so the rows settle in
        // this frame rather than the next. Nothing indexes positionally any more, so a
        // late rebuild is now only a cosmetic ordering lag rather than a stale
        // `(project, workstream)` pair pointing at the wrong workstream.
        cachedSortedIDs = recomputeSortedIDs()
        rebuildSortOrder()
        if case let .project(pid) = selection, pid == id {
            selection = nil
        }
        if case let .workstream(wsID) = selection,
           !projects.contains(where: { $0.workstreams.contains(where: { $0.id == wsID }) })
        {
            selection = nil
        }
        projectToDelete = nil
        onProjectsChanged()
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { data, _ in
                guard let data = data as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil),
                      url.hasDirectoryPath || FileManager.default.isDirectory(at: url) else { return }

                DispatchQueue.main.async {
                    addProject(name: url.lastPathComponent, directory: url.path)
                }
            }
        }
        return true
    }

    @AppStorage("atelier.baseDirectory") private var baseDirectory: String = NSSearchPathForDirectoriesInDomains(.documentDirectory, .userDomainMask, true).first ?? ""

    /// Shown by both creation paths when the base directory names nowhere. The
    /// picker and the settings row are left alone: an unusable value there is a
    /// bad starting directory for a panel, not a directory anything writes to.
    private static let missingBaseDirectoryMessage = NSLocalizedString(
        "Choose a base directory in Settings first.", comment: ""
    )

    private func openDirectoryPicker() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: baseDirectory)
        panel.message = NSLocalizedString("Choose a project directory", comment: "")
        panel.prompt = NSLocalizedString("Select", comment: "")
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            addProject(name: url.lastPathComponent, directory: url.path)
        }
    }

    private func createNewProject() {
        let name = newProjectName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }

        guard let base = projectBaseDirectory(from: baseDirectory) else {
            newProjectError = Self.missingBaseDirectoryMessage
            return
        }

        let dirURL = base.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: dirURL.path) {
            newProjectError = NSLocalizedString("A file or directory with this name already exists.", comment: "")
            return
        }

        do {
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        } catch {
            newProjectError = error.localizedDescription
            return
        }

        // Initialize git repo in the new directory
        _ = Git.Operations.initRepo(at: dirURL.path)

        // A directory this path just created is a directory nobody had, so the
        // templates cannot land in a repository the user merely registered — the
        // reason the picker and the drop path do not do this.
        Project.seedDefaultConfigs(projectDirectory: dirURL.path)

        showingNewProjectName = false
        addProject(name: name, directory: dirURL.path)
    }

    /// Keep the folder name in step with the URL until the user types their own.
    private func updateSuggestedCloneDirectoryName(from remote: String) {
        guard !cloneDirectoryNameEdited else { return }
        cloneDirectoryName = BareRepoClone.suggestedDirectoryName(for: remote) ?? ""
    }

    private func cloneRepository() {
        guard let remote = BareRepoClone.normalizeRemote(cloneRemote) else {
            cloneError = NSLocalizedString(
                "Enter a repository URL or an owner/repo name.", comment: ""
            )
            return
        }

        let directoryName = cloneDirectoryName.trimmingCharacters(in: .whitespaces)
        guard !directoryName.isEmpty else {
            cloneError = NSLocalizedString("Enter a folder name.", comment: "")
            return
        }
        guard !directoryName.contains("/"), directoryName != ".", directoryName != ".." else {
            cloneError = NSLocalizedString(
                "The folder name must be a single directory name.", comment: ""
            )
            return
        }

        guard let base = projectBaseDirectory(from: baseDirectory) else {
            cloneError = Self.missingBaseDirectoryMessage
            return
        }

        let container = base.appendingPathComponent(directoryName)
        let cancellation = BareRepoClone.Cancellation()
        cloneCancellation = cancellation
        cloneError = ""
        isCloning = true

        Task.detached {
            let result = BareRepoClone.clone(remote: remote, into: container, cancellation: cancellation)
            await MainActor.run {
                isCloning = false
                cloneCancellation = nil
                switch result {
                case let .success(containerPath):
                    showingCloneRepo = false
                    // The container is `Project.directory` for this layout — the
                    // `.bare` peer, outside every worktree — which is exactly
                    // where every config is looked for.
                    Project.seedDefaultConfigs(projectDirectory: containerPath)
                    addProject(
                        name: URL(fileURLWithPath: containerPath).lastPathComponent,
                        directory: containerPath
                    )
                case let .failure(message):
                    cloneError = message
                case .cancelled:
                    // The sheet is already dismissed and the container removed.
                    break
                }
            }
        }
    }

    /// Stops a clone in flight and closes the sheet. The clone unwinds on its
    /// own thread and cleans up the half-built container.
    private func cancelClone() {
        cloneCancellation?.cancel()
        cloneCancellation = nil
        showingCloneRepo = false
    }

    private func addProject(name: String, directory: String) {
        // Resolve worktree branches to their main repository, and a .bare
        // container to itself plus the checkout that represents it.
        let location = Git.Operations.projectLocation(for: directory)
        let resolvedDirectory = location.directory
        let resolvedName = location.name.isEmpty ? name : location.name

        if let existing = Project.existingRegistration(for: location, in: projects) {
            if let repaired = existing.repaired {
                projects[existing.index] = repaired
                // Saved by hand, because `Project` equates by id: the debounced
                // save on `projectList.items` cannot see a change that leaves
                // every id where it was. `.projectCreated` saves for the same
                // reason.
                ProjectStore.save(projects)
            }
            selection = .project(projects[existing.index].id)
            return
        }

        let projectName = resolvedName.isEmpty ? URL(fileURLWithPath: resolvedDirectory).lastPathComponent : resolvedName
        let project = Project(
            name: projectName,
            directory: resolvedDirectory,
            checkoutDirectory: location.checkoutDirectory
        )
        NotificationCenter.default.post(
            name: .projectCreated,
            object: nil,
            userInfo: ["project": project]
        )
    }
}

extension FileManager {
    func isDirectory(at url: URL) -> Bool {
        var isDir: ObjCBool = false
        return fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}

func copyTextToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

private struct ProjectHeaderRow: View {
    let project: Project
    let isGitRepo: Bool
    var githubURL: URL?
    var externalApps: [ExternalApp.Kind: [AppInfo]] = [:]
    let onAdd: () -> Void
    let onAddWithPermissions: () -> Void
    let onAddWithoutPermissions: () -> Void
    let showShortcutButton: Bool
    let onAddFromShortcut: () -> Void
    let showGitHubButton: Bool
    let onAddFromGitHub: () -> Void
    /// Whether this row is the sidebar's current selection. Gates the
    /// double-click-to-rename gesture — see `body`.
    let isSelected: Bool
    @Binding var isRenaming: Bool
    let onRenameCommit: (String) -> Void
    let onDelete: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    if isRenaming {
                        InlineTextField(
                            initialText: project.name,
                            accessibilityID: "project-rename-field",
                            fontSize: 13,
                            fontWeight: .medium,
                            onCommit: { value in
                                isRenaming = false
                                onRenameCommit(value)
                            },
                            onCancel: { isRenaming = false }
                        )
                    } else {
                        Text(project.name)
                            .font(.system(size: 13, weight: .medium))
                            // Same shape as `WorkstreamRow`'s, and for the same reason:
                            // a gesture attached here swallows mouse-down inside the
                            // label's bounds, so an unselected row would refuse to
                            // select when clicked on its name — the part of the row
                            // users aim at. `.none` leaves no recognizer to swallow
                            // anything. It matters more here than there: this row is a
                            // `DisclosureGroup` label, so a swallowed mouse-down would
                            // take the group's own toggle with it.
                            .simultaneousGesture(
                                TapGesture(count: 2).onEnded { isRenaming = true },
                                including: isSelected ? .gesture : .none
                            )
                    }

                    if !isRenaming, !project.workstreams.isEmpty {
                        Text("\(project.workstreams.count)")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(.quaternary)
                            .clipShape(Capsule())
                            .accessibilityLabel("\(project.workstreams.count) workstreams")
                    }
                }

                Text(project.directory.abbreviatedPath)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            // 4pt, not 8, so the buttons fit without crowding the project name
            // and path. Below 4 the buttons' hover backgrounds touch.
            //
            // Ordered least-permanent first, farthest from the edge: this row is
            // right-anchored, so a Shortcut button that disappears when the token goes
            // would otherwise shift the buttons beside it out from under the cursor.
            HStack(spacing: 4) {
                if showShortcutButton {
                    SidebarIconButton(image: "shortcut", action: onAddFromShortcut)
                        .accessibilityLabel("New workstream from Shortcut story in \(project.name)")
                }
                if showGitHubButton {
                    SidebarIconButton(image: "github", action: onAddFromGitHub)
                        .accessibilityLabel("New workstream from GitHub branch in \(project.name)")
                }
                if isGitRepo {
                    SidebarIconButton(icon: "plus", action: onAdd)
                        .accessibilityLabel("Add workstream to \(project.name)")
                        .contextMenu {
                            Button(action: onAddWithPermissions) {
                                Label("New workstream (full permissions)", systemImage: "lock.open")
                            }
                            Button(action: onAddWithoutPermissions) {
                                Label("New workstream (with prompts)", systemImage: "lock.shield")
                            }
                        }
                }
            }
            .opacity(isHovering ? 1 : 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 1)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .contextMenu {
            Button {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: project.directory)
            } label: {
                Label("Reveal in Finder", systemImage: "folder")
            }
            OpenInAppMenuItems(directory: project.directory, installed: externalApps)
            if let githubURL {
                Button {
                    NSWorkspace.shared.open(githubURL)
                } label: {
                    Label("Open on GitHub", image: "github")
                }
            }
            Divider()
            Button {
                copyTextToPasteboard(project.directory)
            } label: {
                Label("Copy project path", systemImage: "doc.on.doc")
            }
            Divider()
            Button { isRenaming = true } label: {
                Label("Rename…", systemImage: "pencil")
            }
            Button(role: .destructive, action: onDelete) {
                Label("Remove Project", systemImage: "trash")
            }
        }
    }
}

private struct WorkstreamRow: View {
    let name: String
    var branchName: String?
    var worktreePath: String?
    let isPathValid: Bool
    /// Whether this row is the sidebar's current selection. Gates the
    /// double-click-to-rename gesture — see `body`.
    var isSelected: Bool = false
    var agentState: Workstream.AgentStateTracker.AgentRunState = .idle
    var hasLiveSession: Bool = false
    /// Whether the hook channel has stopped delivering events. App-wide rather
    /// than per-row, but it lands here because it decides what this row is
    /// entitled to claim about its agent.
    var channelDown: Bool = false
    var mainActivity: String?
    var mainContextUsage: Workstream.AgentStateTracker.ContextUsage?
    /// When this workstream's main run was first seen this launch; drives
    /// the status line's ticking elapsed time.
    var startedAt: Date?
    var githubURL: URL?
    var externalApps: [ExternalApp.Kind: [AppInfo]] = [:]
    var taskDescription: String?
    var prTitle: String?
    var prNumber: Int?
    /// The PR's decoded status, never its raw `state` string.
    ///
    /// `GitHub.PR.status` is what folds `isDraft` in, and it is the only thing
    /// that can: `state` is "OPEN" for a draft exactly as it is for a ready PR.
    /// Carrying the status rather than the string is what keeps the string from
    /// reaching the badge at all.
    var prStatus: GitHub.PR.Status?
    /// The workstream's group, drawn as a dot before the headline. Nil draws nothing.
    var group: Workstream.Group?
    /// True while the row shows the inline rename field. Owned by the
    /// sidebar so the edit survives row rebuilds and stays exclusive.
    @Binding var isRenaming: Bool
    let onRemove: () -> Void
    let onPurge: () -> Void
    let onRenameCommit: (String) -> Void
    let onGroupChange: (Workstream.Group?) -> Void

    @State private var isHovering = false

    private var headline: String {
        if let prTitle {
            return prTitle
        }
        if let taskDescription {
            return taskDescription
        }
        return name
    }

    /// The main session's context bar stays visible once usage is known so a
    /// finished turn's consumption remains readable; `ContextMeter` dims its
    /// track — and only its track — while the agent isn't actively spending
    /// context.
    private var showsMainContextMeter: Bool {
        mainContextUsage != nil && isPathValid && hasLiveSession
    }

    /// True while the agent is actively spending context this turn.
    private var isAgentActive: Bool {
        switch agentState {
        case .working, .stalled: true
        case .idle, .needsAttention: false
        }
    }

    /// Word and colour for the status meta line, or nil when dormant, which
    /// hides the line. `AgentStatusLabel` owns the mapping — including whether
    /// a hook channel that has stopped delivering overrides it.
    private var statusLabel: AgentStatusLabel? {
        AgentStatusLabel.resolve(
            agentState: agentState,
            hasLiveSession: hasLiveSession,
            channelDown: channelDown
        )
    }

    /// "Working · Editing AuthView.swift · 4m" — localized status word, current
    /// tool activity while active, and time since the run started. No dot: the
    /// row's leading dot is the one status dot. Rendered on the selected row only.
    private func statusMeta(word: LocalizedStringKey) -> some View {
        HStack(spacing: 0) {
            // The word takes the row's foreground, not the status colour: this
            // line is drawn on the selected row only, so it always sits on the
            // selection fill, and "Working" blue on accent blue vanished.
            Text(word)
                .foregroundStyle(.primary)

            if isAgentActive, let activity = mainActivity {
                metaSeparator
                Text(activity)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            if let startedAt {
                metaSeparator
                ElapsedLabel(startedAt: startedAt, fontSize: 9)
            }
        }
        .font(.system(size: 9, design: .monospaced))
        .lineLimit(1)
    }

    private var metaSeparator: some View {
        Text("·")
            .foregroundStyle(.quaternary)
            .padding(.horizontal, 3)
    }

    /// Agent detail — the status line, the context meter and (in the sidebar)
    /// the subagent roster — is drawn for the selected row only. Every row
    /// carried all of it, and a sidebar of twenty workstreams was twenty status
    /// lines and twenty bars to scan past to find a name. Every row keeps the
    /// trailing status dot, so a workstream that is working or waiting for
    /// approval still says so from across the sidebar.
    private var showsAgentDetail: Bool {
        isSelected
    }

    /// The status marker, at the row's trailing edge: a filled dot in the
    /// status colour while the agent has a live session, a hollow ring when it
    /// is dormant, and the warning triangle when the worktree is gone. All
    /// three take the same 12pt slot, so every row's marker sits at one x.
    private var statusMarker: some View {
        Group {
            if !isPathValid {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
            } else if let statusLabel {
                Circle()
                    .fill(statusLabel.color)
                    .frame(width: 7, height: 7)
                    .accessibilityLabel(Text(statusLabel.text))
            } else {
                Circle()
                    .strokeBorder(.quaternary, lineWidth: 1)
                    .frame(width: 7, height: 7)
            }
        }
        .frame(width: 12)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if isRenaming {
                        // Edits the workstream label (not the PR/task headline),
                        // so it is prefilled with `name` rather than `headline`.
                        InlineTextField(
                            initialText: name,
                            accessibilityID: "workstream-rename-field",
                            onCommit: { value in
                                isRenaming = false
                                onRenameCommit(value)
                            },
                            onCancel: { isRenaming = false }
                        )
                    } else {
                        Text(headline)
                            .font(.system(size: 11))
                            .strikethrough(!isPathValid)
                            .foregroundStyle(isPathValid ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                            .lineLimit(2)
                            // Rename is armed only on the selected row, and even then
                            // recognizes simultaneously rather than exclusively. Both
                            // halves are about the *first* click: a gesture attached here
                            // swallows mouse-down inside the label's own bounds, so the
                            // enclosing List never sees it and the row will not select
                            // when clicked on its name — the one part of the row users
                            // aim at. `.none` leaves no recognizer to swallow anything,
                            // so an unselected row selects on a plain click; once it is
                            // selected there is no selection left to lose.
                            .simultaneousGesture(
                                TapGesture(count: 2).onEnded { isRenaming = true },
                                including: isSelected ? .gesture : .none
                            )
                    }
                    // Colour and glyph from `GitHubPRStatusStyle`, which
                    // `PRStatusBadge` and the Info tab already share. It rode the
                    // branch line until that line went; the glyph alone stays
                    // because merged/closed is worth a glance in the sidebar.
                    if let prStatus {
                        Image(systemName: prStatus.symbolName)
                            .font(.system(size: 8))
                            .foregroundStyle(prStatus.color)
                    }
                }

                if showsAgentDetail, let statusLabel {
                    statusMeta(word: statusLabel.text)
                }

                if showsAgentDetail, showsMainContextMeter, let usage = mainContextUsage {
                    ContextMeter(usage: usage, isActive: isAgentActive, onSelectionFill: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            statusMarker
                // Pinned to the headline's first line, not centred on the row:
                // the selected row grows a status line and a meter below the
                // name, and the dot should stay level with the name.
                .frame(height: 14)
                .opacity(isHovering ? 0 : 1)
                // The remove button takes the marker's place on hover rather
                // than covering it. An overlay, so its 22pt hit area does not
                // widen the slot and shift the headline.
                .overlay {
                    SidebarIconButton(icon: "xmark", action: onRemove)
                        .accessibilityLabel("Remove workstream")
                        .opacity(isHovering ? 1 : 0)
                }
        }
        .contentShape(Rectangle())
        .help(taskDescription ?? "")
        .onHover { isHovering = $0 }
        .contextMenu {
            if let worktreePath {
                Button {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: worktreePath)
                } label: {
                    Label("Reveal in Finder", systemImage: "folder")
                }
                OpenInAppMenuItems(directory: worktreePath, installed: externalApps)
            }
            if let githubURL {
                Button {
                    NSWorkspace.shared.open(githubURL)
                } label: {
                    Label("Open on GitHub", image: "github")
                }
            }
            if worktreePath != nil || githubURL != nil {
                Divider()
            }
            if let branchName {
                Button {
                    copyTextToPasteboard(branchName)
                } label: {
                    Label("Copy branch name", systemImage: "arrow.triangle.branch")
                }
            }
            if let worktreePath {
                Button {
                    copyTextToPasteboard(worktreePath)
                } label: {
                    Label("Copy worktree path", systemImage: "doc.on.doc")
                }
            }
            Picker(selection: Binding(get: { group }, set: onGroupChange)) {
                Label {
                    Text("None")
                } icon: {
                    Image(nsImage: Workstream.Group.noneSwatchImage)
                }
                .tag(Workstream.Group?.none)
                Divider()
                ForEach(Workstream.Group.allCases, id: \.self) { candidate in
                    Label {
                        Text(candidate.title)
                    } icon: {
                        Image(nsImage: candidate.swatchImage)
                    }
                    .tag(Workstream.Group?.some(candidate))
                }
            } label: { Text("Group") }
            Divider()
            Button { isRenaming = true } label: {
                Label("Rename…", systemImage: "pencil")
            }
            Button(action: onRemove) {
                Label("Remove", systemImage: "xmark")
            }
            Button(role: .destructive, action: onPurge) {
                Label("Purge", systemImage: "trash")
            }
        }
    }
}

private struct SidebarIconButton: View {
    /// An SF Symbol name, or an asset-catalog image name. Asset images are declared with
    /// `template-rendering-intent`, so both kinds tint from `foregroundStyle` and pick up
    /// the hover transition identically.
    private enum Source {
        case symbol(String)
        case asset(String)
    }

    private let source: Source
    let action: () -> Void

    init(icon: String, action: @escaping () -> Void) {
        source = .symbol(icon)
        self.action = action
    }

    init(image: String, action: @escaping () -> Void) {
        source = .asset(image)
        self.action = action
    }

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            image
                .font(.system(size: 11))
                .foregroundStyle(isHovering ? .primary : .secondary)
                .frame(width: 22, height: 22)
                .background(isHovering ? Color.primary.opacity(0.1) : .clear)
                .clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.borderless)
        .onHover { isHovering = $0 }
    }

    @ViewBuilder
    private var image: some View {
        switch source {
        case let .symbol(name):
            Image(systemName: name)
        case let .asset(name):
            // Asset images carry their own intrinsic size, so unlike an SF Symbol they
            // need explicit resizing to match the 11pt symbol metric.
            Image(name)
                .resizable()
                .renderingMode(.template)
                .aspectRatio(contentMode: .fit)
                .frame(width: 11, height: 11)
        }
    }
}

private struct SidebarBottomButton: View {
    let icon: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16))
                .foregroundStyle(isHovering ? .primary : .secondary)
                .frame(width: 32, height: 32)
                .background(isHovering ? Color.primary.opacity(0.08) : .clear)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.borderless)
        .onHover { hovering in
            isHovering = hovering
            if hovering {
                NSCursor.pointingHand.push()
            } else {
                NSCursor.pop()
            }
        }
    }
}

private struct AddProjectChoiceSheet: View {
    let onCloneRepo: () -> Void
    let onNewProject: () -> Void
    let onExistingDirectory: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Text("Add Project")
                .font(.headline)

            VStack(spacing: 12) {
                AddProjectChoiceRow(
                    icon: "arrow.down.circle",
                    title: "Clone from GitHub repo",
                    detail: "Clone a repository into the base directory",
                    action: onCloneRepo
                )

                AddProjectChoiceRow(
                    icon: "plus.rectangle.on.folder",
                    title: "New Project",
                    detail: "Create a new directory in the base directory",
                    isDefault: true,
                    action: onNewProject
                )

                AddProjectChoiceRow(
                    icon: "folder",
                    title: "Existing Directory",
                    detail: "Select an existing directory from disk",
                    action: onExistingDirectory
                )
            }

            Button("Cancel", action: onCancel)
                .keyboardShortcut(.cancelAction)
        }
        .padding(20)
        .frame(width: 380)
    }
}

private struct AddProjectChoiceRow: View {
    let icon: String
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    /// Applied to the Button itself rather than to this wrapper, so Return
    /// reaches it regardless of how SwiftUI treats shortcuts on custom views.
    var isDefault: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Image(systemName: icon)
                    .font(.system(size: 20))
                    .frame(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(.body, weight: .medium))
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .foregroundStyle(.tertiary)
            }
            .padding(12)
            .background(Color.primary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.borderless)
        .keyboardShortcut(isDefault ? KeyboardShortcut.defaultAction : nil)
    }
}

private struct CloneRepoSheet: View {
    @Binding var remote: String
    @Binding var directoryName: String
    @Binding var error: String
    let isCloning: Bool
    let baseDirectory: String
    let onRemoteChanged: (String) -> Void
    let onDirectoryNameEdited: () -> Void
    let onClone: () -> Void
    let onCancel: () -> Void

    private enum Field: Hashable {
        case remote
        case directoryName
    }

    @FocusState private var focusedField: Field?

    private var canClone: Bool {
        !remote.trimmingCharacters(in: .whitespaces).isEmpty
            && !directoryName.trimmingCharacters(in: .whitespaces).isEmpty
            && !isCloning
    }

    var body: some View {
        VStack(spacing: 16) {
            Text("Clone from GitHub repo")
                .font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                Text("Base directory")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    Text(baseDirectory.abbreviatedPath)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.tertiary)
                    Text("(change in Settings)")
                        .font(.system(size: 10))
                        .foregroundStyle(.quaternary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 6) {
                TextField("Repository URL or owner/repo", text: $remote)
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedField, equals: .remote)
                    .disabled(isCloning)
                    .onChange(of: remote) { _, value in onRemoteChanged(value) }
                    .onSubmit {
                        if canClone {
                            onClone()
                        }
                    }

                TextField("Folder name", text: $directoryName)
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedField, equals: .directoryName)
                    .disabled(isCloning)
                    .onChange(of: directoryName) { _, _ in
                        // Only a change the user typed themselves stops the
                        // field tracking the URL.
                        if focusedField == .directoryName {
                            onDirectoryNameEdited()
                        }
                    }
                    .onSubmit {
                        if canClone {
                            onClone()
                        }
                    }

                Text("Cloned as a .bare repository with the default branch checked out beside it.")
                    .font(.system(size: 10))
                    .foregroundStyle(.quaternary)
            }

            if !error.isEmpty {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack {
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if isCloning {
                    ProgressView()
                        .controlSize(.small)
                    Text("Cloning…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Clone", action: onClone)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canClone)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { focusedField = .remote }
    }
}

private struct NewWorkstreamSheet: View {
    @Binding var name: String
    @Binding var error: String
    let projectName: String
    let placeholder: String
    let onAdd: () -> Void
    let onCancel: () -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 18) {
            Text("New Workstream")
                .font(.headline)

            Divider()
                .opacity(0.35)

            VStack(alignment: .leading, spacing: 4) {
                Text("Project")
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(.secondary)
                Text(projectName)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Text("Workstream name")
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundStyle(.secondary)
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .help(Text("Leave blank for a random name. This becomes the branch and worktree name."))
                        .accessibilityLabel(Text("More info"))
                }
                TextField("", text: $name, prompt: Text(placeholder).font(.system(.body, design: .monospaced)).foregroundStyle(.tertiary))
                    .textFieldStyle(.roundedBorder)
                    .focused($isFocused)
                    .onSubmit { onAdd() }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !error.isEmpty {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack {
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Create", action: onAdd)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear { isFocused = true }
    }
}

private struct ShortcutStorySheet: View {
    @Binding var storyInput: String
    @Binding var error: String
    /// Whether the failure is one Settings can fix (a missing or rejected token).
    let showsSettingsLink: Bool
    let isFetching: Bool
    let projectName: String
    let onCreate: () -> Void
    let onOpenSettings: () -> Void
    let onCancel: () -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 6) {
                Image("shortcut")
                    .resizable()
                    .renderingMode(.template)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 14, height: 14)
                Text("New Workstream from Shortcut")
                    .font(.headline)
            }

            Divider()
                .opacity(0.35)

            VStack(alignment: .leading, spacing: 4) {
                Text("Project")
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(.secondary)
                Text(projectName)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Text("Story")
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundStyle(.secondary)
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .help(Text("The branch and worktree are named using the Branch Name Pattern in Settings."))
                        .accessibilityLabel(Text("More info"))
                }
                // The `sc-` sits outside the field, so the field is plainly asking for an
                // id and nothing else.
                HStack(spacing: 2) {
                    Text(verbatim: "sc-")
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                    TextField("", text: $storyInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .frame(width: 120)
                        .focused($isFocused)
                        .disabled(isFetching)
                        .onSubmit { onCreate() }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !error.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                    // Driven by the error case, never by the message text: the message is
                    // localized, so matching on its wording would break on translation.
                    if showsSettingsLink {
                        Button("Open Settings", action: onOpenSettings)
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack {
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if isFetching {
                    ProgressView().controlSize(.small)
                }
                Button("Create", action: onCreate)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(isFetching || storyInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear { isFocused = true }
    }
}

private struct NewProjectSheet: View {
    @Binding var name: String
    @Binding var error: String
    let baseDirectory: String
    let onAdd: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text("New Project")
                .font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                Text("Base directory")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    Text(baseDirectory.abbreviatedPath)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.tertiary)
                    Text("(change in Settings)")
                        .font(.system(size: 10))
                        .foregroundStyle(.quaternary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            TextField("Project Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    if !name.trimmingCharacters(in: .whitespaces).isEmpty {
                        onAdd()
                    }
                }

            if !error.isEmpty {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Create", action: onAdd)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}
