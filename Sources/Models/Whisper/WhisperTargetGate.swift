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

        /// The editing client wins over everything; the Try-it field works in
        /// any window, because Settings is never the main window; a pane needs
        /// the main window with nothing over it, the same conditions under
        /// which `KeyMonitorGate` lets the app chords act.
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

        @MainActor
        static func current(for event: NSEvent) -> TargetGate {
            let window = event.window
            let terminal = window?.firstResponder as? TerminalView
            let cache = WorkspaceActions.shared.surfaceCache
            let surfaceID = terminal.flatMap { cache?.surfaceID(of: $0) }
            return TargetGate(
                enabled: UserDefaults.standard.bool(forKey: Settings.enabledKey),
                eventWindowIsMain: window.map { $0 === NSApp.mainWindow } ?? false,
                eventWindowIsSheet: window?.sheetParent != nil,
                eventWindowHasAttachedSheet: window?.attachedSheet != nil,
                appHasModalWindow: NSApp.modalWindow != nil,
                commandPaletteIsShowing: CommandPaletteVisibility.isShowing,
                focusedSurfaceID: surfaceID,
                focusedSurfaceIsAgent: surfaceID.map { cache?.isAgentSurface($0) == true } ?? false,
                tryItFieldIsFocused: WhisperTryItFocus.isFocused,
                dictationClientIsEditing: DictationClientVisibility.isEditing
            )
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
