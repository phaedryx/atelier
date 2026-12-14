// ABOUTME: Tests for the gate deciding where a hold-to-speak transcript may go, from plain window state.
// ABOUTME: A sheet, a modal, the palette, another window or no focused pane targets nothing.

@testable import Atelier
import XCTest

/// Each test flips exactly one field from the idle baseline, so deleting any
/// one term from `target` turns exactly that test red.
final class WhisperTargetGateTests: XCTestCase {
    private let paneID = UUID()

    private var focusedPaneIdle: Whisper.TargetGate {
        Whisper.TargetGate(
            enabled: true,
            eventWindowIsMain: true,
            eventWindowIsSheet: false,
            eventWindowHasAttachedSheet: false,
            appHasModalWindow: false,
            commandPaletteIsShowing: false,
            focusedSurfaceID: paneID,
            focusedSurfaceIsAgent: false,
            tryItFieldIsFocused: false,
            dictationClientIsEditing: false
        )
    }

    func testFocusedPaneInIdleMainWindowTargetsPane() {
        XCTAssertEqual(focusedPaneIdle.target, .pane(surfaceID: paneID, isAgent: false))
    }

    func testAgentFlagIsCarried() {
        var gate = focusedPaneIdle
        gate.focusedSurfaceIsAgent = true
        XCTAssertEqual(gate.target, .pane(surfaceID: paneID, isAgent: true))
    }

    func testDisabledTargetsNothing() {
        var gate = focusedPaneIdle
        gate.enabled = false
        XCTAssertNil(gate.target)
    }

    func testSheetTargetsNothing() {
        var gate = focusedPaneIdle
        gate.eventWindowIsSheet = true
        XCTAssertNil(gate.target)
    }

    func testAttachedSheetTargetsNothing() {
        var gate = focusedPaneIdle
        gate.eventWindowHasAttachedSheet = true
        XCTAssertNil(gate.target)
    }

    func testModalTargetsNothing() {
        var gate = focusedPaneIdle
        gate.appHasModalWindow = true
        XCTAssertNil(gate.target)
    }

    func testPaletteTargetsNothing() {
        var gate = focusedPaneIdle
        gate.commandPaletteIsShowing = true
        XCTAssertNil(gate.target)
    }

    func testNonMainWindowWithoutTryItTargetsNothing() {
        var gate = focusedPaneIdle
        gate.eventWindowIsMain = false
        XCTAssertNil(gate.target)
    }

    func testNoFocusedSurfaceTargetsNothing() {
        var gate = focusedPaneIdle
        gate.focusedSurfaceID = nil
        XCTAssertNil(gate.target)
    }

    /// The Try-it field lives in the Settings window, which is never the main
    /// window, so it must not depend on the main-window check.
    func testTryItFocusedTargetsTryItEvenInSettingsWindow() {
        var gate = focusedPaneIdle
        gate.eventWindowIsMain = false
        gate.focusedSurfaceID = nil
        gate.tryItFieldIsFocused = true
        XCTAssertEqual(gate.target, .tryItField)
    }

    // MARK: - Try it before enabling

    /// Try it is how a model is checked before Enable is turned on, so it
    /// works with Enable off as long as the stored model passes.
    func testTryItWorksWhileDisabledWhenModelPasses() {
        var gate = focusedPaneIdle
        gate.enabled = false
        gate.tryItFieldIsFocused = true
        gate.modelPassesCheck = true
        XCTAssertEqual(gate.target, .tryItField)
    }

    func testTryItWhileDisabledWithoutAModelTargetsNothing() {
        var gate = focusedPaneIdle
        gate.enabled = false
        gate.tryItFieldIsFocused = true
        gate.modelPassesCheck = false
        XCTAssertNil(gate.target)
    }

    func testPanesStayGatedOnEnabledEvenWithAModel() {
        var gate = focusedPaneIdle
        gate.enabled = false
        gate.modelPassesCheck = true
        XCTAssertNil(gate.target)
    }

    func testEditingClientWinsOverPane() {
        var gate = focusedPaneIdle
        gate.dictationClientIsEditing = true
        XCTAssertEqual(gate.target, .dictationClient)
    }

    // MARK: - Agent-ness comes from the cache, not the view

    /// `TerminalView.workstreamID` is the view's own surface id, so comparing
    /// it to the surface id called every shell tab an agent — and send-on-release
    /// would have submitted into a shell the way it does into Claude.
    @MainActor
    func testTerminalTabSurfaceIsNotAgent() {
        let workstreamID = UUID()
        let cache = TerminalSurfaceCache()
        let model = cache.workspaceModel(for: workstreamID, seed: startupWorkspaceTabState(savedTab: nil))
        let shellID = model.addTerminal()
        XCTAssertFalse(cache.isAgentSurface(shellID))
    }

    @MainActor
    func testCodingAgentSurfaceIsAgent() {
        let workstreamID = UUID()
        let cache = TerminalSurfaceCache()
        _ = cache.workspaceModel(for: workstreamID, seed: startupWorkspaceTabState(savedTab: nil))
        XCTAssertTrue(cache.isAgentSurface(workstreamID))
    }

    @MainActor
    func testUnknownSurfaceIsNotAgent() {
        let cache = TerminalSurfaceCache()
        XCTAssertFalse(cache.isAgentSurface(UUID()))
    }

    /// Through `make`, the path `current(for:)` takes: a shell tab in the idle
    /// main window is a pane, and not an agent one.
    @MainActor
    func testFactoryMarksOnlyTheAgentSurfaceAsAgent() {
        let workstreamID = UUID()
        let cache = TerminalSurfaceCache()
        let model = cache.workspaceModel(for: workstreamID, seed: startupWorkspaceTabState(savedTab: nil))
        let shellID = model.addTerminal()

        func gate(focusing surfaceID: UUID) -> Whisper.TargetGate {
            .make(
                enabled: true,
                eventWindowIsMain: true,
                eventWindowIsSheet: false,
                eventWindowHasAttachedSheet: false,
                appHasModalWindow: false,
                commandPaletteIsShowing: false,
                focusedSurfaceID: surfaceID,
                cache: cache,
                hasAgentState: { _ in false },
                tryItFieldIsFocused: false,
                dictationClientIsEditing: false
            )
        }

        XCTAssertEqual(gate(focusing: shellID).target, .pane(surfaceID: shellID, isAgent: false))
        XCTAssertEqual(gate(focusing: workstreamID).target, .pane(surfaceID: workstreamID, isAgent: true))
    }

    /// A Coding Agent opened with `open_agent_tab` lives in a terminal tab, so
    /// the cache does not call it an agent; the hook-reported agent state does.
    @MainActor
    func testTerminalTabSurfaceWithAgentStateIsAgent() {
        let workstreamID = UUID()
        let cache = TerminalSurfaceCache()
        let model = cache.workspaceModel(for: workstreamID, seed: startupWorkspaceTabState(savedTab: nil))
        let agentTabID = model.addTerminal()
        let shellID = model.addTerminal()

        func gate(focusing surfaceID: UUID) -> Whisper.TargetGate {
            .make(
                enabled: true,
                eventWindowIsMain: true,
                eventWindowIsSheet: false,
                eventWindowHasAttachedSheet: false,
                appHasModalWindow: false,
                commandPaletteIsShowing: false,
                focusedSurfaceID: surfaceID,
                cache: cache,
                hasAgentState: { $0 == agentTabID },
                tryItFieldIsFocused: false,
                dictationClientIsEditing: false
            )
        }

        XCTAssertEqual(gate(focusing: agentTabID).target, .pane(surfaceID: agentTabID, isAgent: true))
        XCTAssertEqual(gate(focusing: shellID).target, .pane(surfaceID: shellID, isAgent: false))
    }

    // MARK: - Try-it mirror

    func testTryItMirrorFollowsTextWhileTargetIsTryIt() {
        var mirror = Whisper.TryItMirror()
        mirror.observe(target: .tryItField, text: "hel")
        XCTAssertEqual(mirror.text, "hel")
    }

    /// The controller clears `target` in the same pass that sets the final,
    /// so the final arrives with `target == nil` and must still land.
    func testTryItMirrorKeepsTheFinalWhenTargetClears() {
        var mirror = Whisper.TryItMirror()
        mirror.observe(target: .tryItField, text: "hel")
        mirror.observe(target: nil, text: "hello there")
        XCTAssertEqual(mirror.text, "hello there")
    }

    /// A chord in the field (the hold key is Option, which types) begins and
    /// cancels a take that never produced text. What the user typed stays.
    func testTryItMirrorKeepsTypedTextThroughACancelledTake() {
        var mirror = Whisper.TryItMirror()
        mirror.text = "typed by hand"
        mirror.observe(target: .tryItField, text: "")
        XCTAssertEqual(mirror.text, "typed by hand")
        mirror.observe(target: nil, text: "")
        XCTAssertEqual(mirror.text, "typed by hand")
    }

    /// Partials replace the field while they run; a take cancelled after them
    /// puts back what the field held before it.
    func testTryItMirrorRestoresTypedTextWhenATakeWithPartialsIsCancelled() {
        var mirror = Whisper.TryItMirror()
        mirror.text = "typed by hand"
        mirror.observe(target: .tryItField, text: "")
        mirror.observe(target: .tryItField, text: "noise")
        XCTAssertEqual(mirror.text, "noise")
        mirror.observe(target: nil, text: "")
        XCTAssertEqual(mirror.text, "typed by hand")
    }

    func testTryItMirrorIgnoresPaneTakes() {
        var mirror = Whisper.TryItMirror()
        mirror.observe(target: .tryItField, text: "mine")
        mirror.observe(target: nil, text: "mine")
        mirror.observe(target: .pane(surfaceID: paneID, isAgent: false), text: "for the pane")
        mirror.observe(target: nil, text: "")
        XCTAssertEqual(mirror.text, "mine")
    }

    // MARK: - Escape gate

    private var clearEscape: Whisper.EscapeGate {
        Whisper.EscapeGate(
            keyMonitorGate: KeyMonitorGate(
                eventWindowIsSheet: false,
                eventWindowHasAttachedSheet: false,
                appHasModalWindow: false,
                eventWindowIsMain: true,
                commandPaletteIsShowing: false,
                responderIsFieldEditor: false
            ),
            editorFinderIsShowing: false
        )
    }

    func testEscapeIsWhispersWithNothingElseUp() {
        XCTAssertTrue(clearEscape.mayConsume)
    }

    /// The Try-it field and the client's own field are text fields;
    /// `KeyMonitorGate` refuses those, but an Esc there is still Whisper's.
    func testEscapeIsWhispersWithAFieldEditorResponder() {
        var gate = clearEscape
        gate.keyMonitorGate.responderIsFieldEditor = true
        XCTAssertTrue(gate.mayConsume)
    }

    func testEscapeBelongsToAnyOtherUIThatIsUp() {
        var cases: [(String, Whisper.EscapeGate)] = []
        var g = clearEscape
        g.editorFinderIsShowing = true
        cases.append(("finder", g))
        g = clearEscape
        g.keyMonitorGate.commandPaletteIsShowing = true
        cases.append(("palette", g))
        g = clearEscape
        g.keyMonitorGate.eventWindowIsSheet = true
        cases.append(("sheet window", g))
        g = clearEscape
        g.keyMonitorGate.eventWindowHasAttachedSheet = true
        cases.append(("attached sheet", g))
        g = clearEscape
        g.keyMonitorGate.appHasModalWindow = true
        cases.append(("modal", g))
        g = clearEscape
        g.keyMonitorGate.eventWindowIsMain = false
        cases.append(("another window", g))
        for (name, gate) in cases {
            XCTAssertFalse(gate.mayConsume, name)
        }
    }
}
