// ABOUTME: Where a hold-to-speak transcript may go, decided from plain window and focus state.
// ABOUTME: A focused pane in the idle main window, the Settings Try-it field, or an editing dictation client.

import AppKit

extension Whisper {
    /// Where a transcript goes. Captured when the hold key goes down, so
    /// focus moving during the hold cannot redirect it.
    enum Target: Equatable {
        case pane(surfaceID: UUID, isAgent: Bool)
        case tryItField
        case dictationClient
    }

    /// Whether a hold may start, and into what, from plain values — the same
    /// shape as `KeyMonitorGate`, so the decision is testable without a window
    /// server; `current(for:)` is the only place AppKit is read.
    struct TargetGate: Equatable {
        /// `atelier.whisper.enabled`.
        var enabled: Bool
        var eventWindowIsMain: Bool
        var eventWindowIsSheet: Bool
        var eventWindowHasAttachedSheet: Bool
        var appHasModalWindow: Bool
        var commandPaletteIsShowing: Bool
        /// The first responder is a `TerminalView` the surface cache knows.
        var focusedSurfaceID: UUID?
        /// That surface is a Coding Agent: its id is its workstream's id. Asked
        /// of the cache — `TerminalView.workstreamID` is the surface's own id.
        var focusedSurfaceIsAgent: Bool
        /// The Settings Try-it field has the keyboard (`WhisperTryItFocus`).
        var tryItFieldIsFocused: Bool
        /// A dictation client is mid-edit (`DictationClientVisibility`).
        var dictationClientIsEditing: Bool

        /// The editing client wins over everything. The Try-it field is checked
        /// before any window condition: it is a text field, which
        /// `KeyMonitorGate` refuses, and Settings renders inside the main window,
        /// so the pane conditions below would also reject it behind the field's
        /// own focus. A pane needs the main window with nothing over it, the same
        /// conditions under which `KeyMonitorGate` lets the app chords act.
        var target: Target? {
            guard enabled else { return nil }
            if dictationClientIsEditing {
                return .dictationClient
            }
            if tryItFieldIsFocused {
                return .tryItField
            }
            guard eventWindowIsMain,
                  !eventWindowIsSheet,
                  !eventWindowHasAttachedSheet,
                  !appHasModalWindow,
                  !commandPaletteIsShowing,
                  let focusedSurfaceID
            else { return nil }
            return .pane(surfaceID: focusedSurfaceID, isAgent: focusedSurfaceIsAgent)
        }

        /// The AppKit adapter: reads the event's window and the globals, then
        /// hands everything to `make`, where the focused surface is resolved.
        @MainActor
        static func current(for event: NSEvent) -> TargetGate {
            let window = event.window
            let cache = WorkspaceActions.shared.surfaceCache
            let terminal = window?.firstResponder as? TerminalView
            return make(
                enabled: UserDefaults.standard.bool(forKey: Settings.enabledKey),
                eventWindowIsMain: window.map { $0 === NSApp.mainWindow } ?? false,
                eventWindowIsSheet: window?.sheetParent != nil,
                eventWindowHasAttachedSheet: window?.attachedSheet != nil,
                appHasModalWindow: NSApp.modalWindow != nil,
                commandPaletteIsShowing: CommandPaletteVisibility.isShowing,
                focusedSurfaceID: terminal.flatMap { cache?.surfaceID(of: $0) },
                cache: cache,
                tryItFieldIsFocused: WhisperTryItFocus.isFocused,
                dictationClientIsEditing: DictationClientVisibility.isEditing
            )
        }

        /// Builds the gate from plain facts plus the surface cache, which is
        /// what decides agent-ness: a surface is the Coding Agent iff it is a
        /// workstream's own id. `TerminalView.workstreamID` cannot say — it
        /// holds the view's own surface id for every tab. Split out of
        /// `current(for:)` so a test with a real cache runs this exact path.
        @MainActor
        static func make(
            enabled: Bool,
            eventWindowIsMain: Bool,
            eventWindowIsSheet: Bool,
            eventWindowHasAttachedSheet: Bool,
            appHasModalWindow: Bool,
            commandPaletteIsShowing: Bool,
            focusedSurfaceID: UUID?,
            cache: TerminalSurfaceCache?,
            tryItFieldIsFocused: Bool,
            dictationClientIsEditing: Bool
        ) -> TargetGate {
            TargetGate(
                enabled: enabled,
                eventWindowIsMain: eventWindowIsMain,
                eventWindowIsSheet: eventWindowIsSheet,
                eventWindowHasAttachedSheet: eventWindowHasAttachedSheet,
                appHasModalWindow: appHasModalWindow,
                commandPaletteIsShowing: commandPaletteIsShowing,
                focusedSurfaceID: focusedSurfaceID,
                focusedSurfaceIsAgent: focusedSurfaceID.map { cache?.isAgentSurface($0) == true } ?? false,
                tryItFieldIsFocused: tryItFieldIsFocused,
                dictationClientIsEditing: dictationClientIsEditing
            )
        }
    }
}

extension Whisper {
    /// What the Settings Try-it field shows. Fed one consistent
    /// `(target, text)` pair per controller change.
    ///
    /// The controller's `text` is shared with the Dictation Client, so the
    /// field cannot bind it directly: it follows `text` only while a Try-it
    /// take owns it. That take ends in the same pass that clears `target`, so
    /// the first observation with another target is the final (or the
    /// cleared text of a cancel or an error) and is taken before letting go.
    struct TryItMirror: Equatable {
        /// Settable: the field stays editable between takes.
        var text = ""
        private var following = false

        mutating func observe(target: Target?, text newText: String) {
            if target == .tryItField {
                following = true
                text = newText
            } else if following {
                following = false
                text = newText
            }
        }
    }
}

/// Whether the Settings Try-it field has the keyboard, for the key monitor.
/// A static for the same reason as `CommandPaletteVisibility`: its reader is an
/// `NSEvent` monitor closure, not a view. The field mirrors its focus here.
@MainActor
enum WhisperTryItFocus {
    static var isFocused = false
}

/// Whether a dictation client is mid-edit, for the key monitor. Mirrored by
/// the client, as `CommandPaletteVisibility` is by `ContentView`.
@MainActor
enum DictationClientVisibility {
    static var isEditing = false
}
