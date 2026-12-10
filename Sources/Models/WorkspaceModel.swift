// ABOUTME: Per-workstream tab state: the tab list, active tab, and per-tab metadata.
// ABOUTME: A pure state machine — callers own every side effect (surfaces, watchers, telemetry).

import Foundation

/// One workstream's workspace tab state.
///
/// Lives in `TerminalSurfaceCache` rather than in `TerminalContainerView`, so it
/// survives the view going away and can be read from outside the view hierarchy.
/// Mutating methods only touch state held here; teardown of surfaces, webviews,
/// Monaco models, and the dev server stays with the caller, which is the only
/// place that knows about them.
@MainActor
final class WorkspaceModel: ObservableObject {
    let workstreamID: UUID

    @Published var tabs: [WorkspaceTab]
    @Published var activeTab: WorkspaceTab
    @Published var browserTitles: [UUID: String]
    @Published var terminalTitles: [UUID: String]
    @Published var editorFilePaths: [UUID: String]
    @Published var editorDirtyState: [UUID: Bool] = [:]
    /// Whether an editor tab's Monaco model already holds its file's contents.
    ///
    /// Lives here rather than in `EditorView` for the reason the run session's
    /// state does: `TerminalContainerView` is `.id(workstreamID)` and the editor
    /// is a `@ViewBuilder` branch of it, so the view is destroyed on every tab
    /// and workstream switch and a fresh one cannot tell "this tab has never
    /// loaded" from "this tab loaded, and the user has been typing into it". It
    /// read as the former and reloaded from disk, which replaced the model's
    /// text — unsaved edits, dirty dot and close prompt with it.
    ///
    /// Deliberately not `@Published`: nothing renders from it. It is read and
    /// written inside a load the view is already performing, and publishing it
    /// would invalidate the view mid-load for a value nothing draws — the same
    /// reasoning `hasBeenPresented` and `editorInitialLines` state.
    var editorFileLoaded: [UUID: Bool] = [:]
    /// Requested scroll position per editor tab, pending its first load. See
    /// `addEditor(filePath:line:)`.
    private var editorInitialLines: [UUID: Int] = [:]

    /// Whether this workstream's workspace has been on screen yet. A fresh
    /// model means a workstream nobody has visited this session, which is what
    /// decides the one-time jump to the Coding Agent. Deliberately not
    /// `@Published` — nothing renders from it, so publishing it from `.onAppear`
    /// would invalidate the view for no reason.
    var hasBeenPresented = false

    // Dev-server state used to live here: `runStarted`, `runStoppedManually`,
    // `runGeneration` and `runCommandString`. They moved to
    // `ProcessCompose.RunSession`, which the surface cache owns beside this
    // model and which also holds the run state that never reached a model at
    // all — the browser hand-off flag, the socket-reclaim flag and the port
    // plan. The reason those four were here in the first place is unchanged and
    // is now the session's: run state must survive the view going away, which it
    // does because the cache owns it, not because anything persists it.

    /// Monotonic per-kind counters. They feed `derivedUUID` salts, so they must
    /// never rewind on close — a reused salt would collide with a surface the
    /// cache still holds.
    private(set) var terminalCount: Int
    private(set) var browserCount: Int
    private(set) var editorCount: Int

    /// Monaco WebViews are expensive (~17 MB of JS), so both bridges are created
    /// on demand and then kept for the workstream's lifetime — closing the last
    /// editor tab must not tear them down.
    @Published private(set) var editorBridge: MonacoEditorBridge?
    @Published private(set) var diffBridge: MonacoDiffBridge?

    /// Review comments for the Changes tab. Cheap (unlike the bridges), so it is
    /// created eagerly; lives here so unsent comments survive tab switches and
    /// webview reloads, and die with the workstream.
    let annotationStore = ChangeAnnotationStore()

    @discardableResult
    func ensureEditorBridge() -> MonacoEditorBridge {
        if let editorBridge {
            return editorBridge
        }
        let bridge = MonacoEditorBridge()
        editorBridge = bridge
        return bridge
    }

    @discardableResult
    func ensureDiffBridge() -> MonacoDiffBridge {
        if let diffBridge {
            return diffBridge
        }
        let bridge = MonacoDiffBridge()
        diffBridge = bridge
        return bridge
    }

    init(workstreamID: UUID, snapshot: WorkspaceTabSnapshot) {
        self.workstreamID = workstreamID
        tabs = snapshot.tabs
        activeTab = snapshot.activeTab
        terminalCount = snapshot.terminalCount
        browserCount = snapshot.browserCount
        editorCount = snapshot.editorCount
        browserTitles = snapshot.browserTitles
        terminalTitles = snapshot.terminalTitles
        editorFilePaths = snapshot.editorFilePaths
    }

    // MARK: - Derived state

    var hasEditorTabs: Bool {
        tabs.contains {
            if case .editor = $0 {
                true
            } else {
                false
            }
        }
    }

    var isEditorTabActive: Bool {
        if case .editor = activeTab {
            return true
        }
        return false
    }

    var isActiveEditorDirty: Bool {
        if case let .editor(id) = activeTab {
            return editorDirtyState[id] == true
        }
        return false
    }

    func isEditorDirty(_ tab: WorkspaceTab) -> Bool {
        if case let .editor(id) = tab {
            return editorDirtyState[id] == true
        }
        return false
    }

    // MARK: - Opening tabs

    func addTerminal() -> UUID {
        terminalCount += 1
        let id = derivedUUID(from: workstreamID, salt: "terminal-\(terminalCount)")
        appendAndActivate(.terminal(id))
        return id
    }

    func addBrowser() -> UUID {
        browserCount += 1
        let id = derivedUUID(from: workstreamID, salt: "browser-\(browserCount)")
        appendAndActivate(.browser(id))
        return id
    }

    /// Opens an editor tab, optionally scrolled to `line` on first load.
    ///
    /// `line` is consumed once, by the first load of that tab — see
    /// `takeInitialLine`. A line that persisted would re-scroll the user back
    /// every time the file reloaded, which is the opposite of helpful once they
    /// have started reading somewhere else.
    func addEditor(filePath: String?, line: Int? = nil) -> UUID {
        editorCount += 1
        let id = derivedUUID(from: workstreamID, salt: "editor-\(editorCount)")
        if let filePath {
            editorFilePaths[id] = filePath
        }
        if let line {
            editorInitialLines[id] = line
        }
        appendAndActivate(.editor(id))
        return id
    }

    /// The line an editor tab was asked to open at, removed as it is read.
    ///
    /// Deliberately not `@Published`: it is consumed inside a load that the view
    /// is already performing, and publishing it would invalidate the view in the
    /// middle of that load for a value nothing renders.
    func takeInitialLine(for id: UUID) -> Int? {
        editorInitialLines.removeValue(forKey: id)
    }

    /// Shows one of the singleton tabs (Changes, Execution, Verification,
    /// Whiteboard), reopening it at
    /// the end of the strip if the user closed it. Instanced kinds have no
    /// business here — there can be many of each, so "the" tab is meaningless.
    func activateSingleton(_ tab: WorkspaceTab) {
        if !tabs.contains(tab) {
            tabs.append(tab)
        }
        activeTab = tab
    }

    /// Make sure a singleton tab exists, without changing which tab is active.
    ///
    /// `activateSingleton` also selects the tab, which is wrong when the run is
    /// starting as a side effect of something else — opening a browser tab
    /// starts the dev server, and stealing focus back off the browser the user
    /// just asked for would be its own bug.
    func ensureSingleton(_ tab: WorkspaceTab) {
        if !tabs.contains(tab) {
            tabs.append(tab)
        }
    }

    private func appendAndActivate(_ tab: WorkspaceTab) {
        tabs.append(tab)
        activeTab = tab
    }

    // MARK: - Closing and reordering

    /// Removes a tab and its per-tab state, moving the selection to a neighbour
    /// if the removed tab was active. Returns false when the tab is not open,
    /// so callers can skip their own teardown.
    ///
    /// Info and Agent are permanent and are refused here, the same way a tab
    /// that is not open is. That used to be a doc-comment contract enforced by
    /// nothing: the splice below ran ahead of the per-kind switch, so passing
    /// `.info` removed the tab and the `case .info, .agent` arm only skipped the
    /// per-tab state cleanup — the tab was gone either way. Changes, Execution
    /// and Verification are ordinary closeable tabs: they carry no per-tab
    /// state to clear, and everything durable behind them (the diff bridge, the
    /// annotation store, the dev server, the app-level verification runner)
    /// belongs to the workstream rather than the tab, so closing one frees
    /// nothing.
    @discardableResult
    func removeTab(_ tab: WorkspaceTab) -> Bool {
        guard tab.kind.isCloseable else { return false }
        guard let index = tabs.firstIndex(of: tab) else { return false }
        tabs.remove(at: index)

        switch tab {
        case let .browser(id):
            browserTitles.removeValue(forKey: id)
        case let .terminal(id):
            terminalTitles.removeValue(forKey: id)
            // A terminal tab's agent dies with it — only the permanent Coding
            // Agent tab is tmux-wrapped — so a task it claimed can never be
            // finished. Every close path comes through here (⌘W, `close_tab`,
            // a shell exiting, `reconcile`). Fire-and-forget, the shape the
            // archive paths use for the workstream-wide sweep.
            Task { await IPC.Service.shared.releaseTaskClaims(bySurface: id) }
        case let .editor(id):
            editorFilePaths.removeValue(forKey: id)
            editorDirtyState.removeValue(forKey: id)
            editorFileLoaded.removeValue(forKey: id)
        case .info, .agent, .changes, .execution, .verification, .whiteboard:
            break
        }

        if activeTab == tab {
            // The `!tabs.isEmpty` form left `activeTab` pointing at the tab that
            // was just removed when it was the last one. Agent is the fallback
            // `reconcile` already uses for the same situation.
            activeTab = tabs.isEmpty ? .agent : tabs[min(index, tabs.count - 1)]
        }
        return true
    }

    func moveTab(dragging draggedTab: WorkspaceTab, to targetTab: WorkspaceTab) {
        tabs = reorderedCustomTabs(tabs, dragging: draggedTab, to: targetTab)
    }

    /// Drops terminal tabs whose surface no longer exists. Browser and editor
    /// tabs are kept regardless — they do not use terminal surfaces.
    ///
    /// Goes through `removeTab` so there is a single clearing rule: a filter
    /// over `tabs` alone would strand the dead terminal's title behind it.
    func reconcile(liveSurfaceIDs: Set<UUID>) {
        let deadTabs = tabs.filter { tab in
            if case let .terminal(id) = tab {
                return !liveSurfaceIDs.contains(id)
            }
            return false
        }
        guard !deadTabs.isEmpty else { return }
        // Note this differs from the primary path: a shell that exits is caught
        // by `TerminalSurfaceCache.removeTerminalTab(surfaceID:)`, which goes
        // through `removeTab` and hands the selection to the dead tab's
        // neighbour. This is the safety net for a surface that disappeared
        // without that hook running, and it lands on Agent instead — a
        // workstream being re-entered has no meaningful neighbour context.
        let activeDied = deadTabs.contains(activeTab)
        for tab in deadTabs {
            removeTab(tab)
        }
        if activeDied {
            activeTab = .agent
        }
    }

    // MARK: - Snapshot

    /// The inverse of `init(workstreamID:snapshot:)`. No production caller —
    /// kept deliberately: the round-trip test is how the seeding contract
    /// stays verified. Not dead code; do not delete.
    func snapshot() -> WorkspaceTabSnapshot {
        WorkspaceTabSnapshot(
            tabs: tabs,
            terminalCount: terminalCount,
            browserCount: browserCount,
            editorCount: editorCount,
            activeTab: activeTab,
            browserTitles: browserTitles,
            terminalTitles: terminalTitles,
            editorFilePaths: editorFilePaths
        )
    }
}
