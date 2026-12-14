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
        /// The stored model passes `ModelCheck`. Read only for the Try-it field
        /// while Enable is off, so it is not computed on every key-down.
        var modelPassesCheck: Bool = false

        /// The editing client wins over everything. The Try-it field is checked
        /// before any window condition: it is a text field, which
        /// `KeyMonitorGate` refuses, and Settings renders inside the main window,
        /// so the pane conditions below would also reject it behind the field's
        /// own focus. A pane needs the main window with nothing over it, the same
        /// conditions under which `KeyMonitorGate` lets the app chords act.
        ///
        /// Enable gates everything except Try it, which is how a model is tried
        /// before Enable is turned on: it needs only a model that passes.
        var target: Target? {
            if !enabled, tryItFieldIsFocused, modelPassesCheck {
                return .tryItField
            }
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
            let defaults = UserDefaults.standard
            let enabled = defaults.bool(forKey: Settings.enabledKey)
            let tryItFocused = WhisperTryItFocus.isFocused
            return make(
                enabled: enabled,
                eventWindowIsMain: window.map { $0 === NSApp.mainWindow } ?? false,
                eventWindowIsSheet: window?.sheetParent != nil,
                eventWindowHasAttachedSheet: window?.attachedSheet != nil,
                appHasModalWindow: NSApp.modalWindow != nil,
                commandPaletteIsShowing: CommandPaletteVisibility.isShowing,
                focusedSurfaceID: terminal.flatMap { cache?.surfaceID(of: $0) },
                cache: cache,
                hasAgentState: { Workstream.AgentStateTracker.shared.state(forSurface: $0) != nil },
                tryItFieldIsFocused: tryItFocused,
                dictationClientIsEditing: DictationClientVisibility.isEditing,
                // Only Try-it with Enable off reads it, so only then is the disk touched.
                modelPassesCheck: tryItFocused && !enabled
                    && ModelCheck.Status(path: defaults.string(forKey: Settings.modelPathKey) ?? "").allowsEnabling
            )
        }

        /// Builds the gate from plain facts plus what decides agent-ness: a
        /// surface is a Coding Agent if it is a workstream's own id (the cache
        /// knows), or if an agent has reported hook state from it — which is
        /// what an `open_agent_tab` agent, living in a terminal tab, has.
        /// `TerminalView.workstreamID` cannot say — it holds the view's own
        /// surface id for every tab. Split out of `current(for:)` so a test
        /// with a real cache runs this exact path.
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
            hasAgentState: @MainActor (UUID) -> Bool,
            tryItFieldIsFocused: Bool,
            dictationClientIsEditing: Bool,
            modelPassesCheck: Bool = false
        ) -> TargetGate {
            TargetGate(
                enabled: enabled,
                eventWindowIsMain: eventWindowIsMain,
                eventWindowIsSheet: eventWindowIsSheet,
                eventWindowHasAttachedSheet: eventWindowHasAttachedSheet,
                appHasModalWindow: appHasModalWindow,
                commandPaletteIsShowing: commandPaletteIsShowing,
                focusedSurfaceID: focusedSurfaceID,
                focusedSurfaceIsAgent: focusedSurfaceID.map { cache?.isAgentSurface($0) == true || hasAgentState($0) } ?? false,
                tryItFieldIsFocused: tryItFieldIsFocused,
                dictationClientIsEditing: dictationClientIsEditing,
                modelPassesCheck: modelPassesCheck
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
    ///
    /// **Only text the take produced replaces the field.** The hold key is a
    /// modifier the user types with, so a chord in the field begins a take and
    /// cancels it a moment later, and the take starts with empty text. Copying
    /// that over the field wiped whatever had been typed. So an empty value
    /// never lands, and a take that ends without a final — a cancel, an error,
    /// silence — puts back what the field held when it began.
    struct TryItMirror: Equatable {
        /// Settable: the field stays editable between takes.
        var text = ""
        private var following = false
        private var textBeforeTake = ""

        mutating func observe(target: Target?, text newText: String) {
            if target == .tryItField {
                if !following {
                    following = true
                    textBeforeTake = text
                }
                if !newText.isEmpty {
                    text = newText
                }
            } else if following {
                following = false
                text = newText.isEmpty ? textBeforeTake : newText
            }
        }
    }
}

extension Whisper {
    /// Whether the key monitor may use an Esc to cancel a transcribing take.
    ///
    /// Only when nothing else is up to take it: no palette, no sheet or modal,
    /// no other window, and no editor finder. Those are decided from the same
    /// values the other monitors gate on — `KeyMonitorGate` and the finder's
    /// own open state — so whichever monitor runs first, the answer is the
    /// same: with another UI up the Esc goes to it and the take goes on.
    ///
    /// `KeyMonitorGate`'s field-editor condition is deliberately not used. It
    /// refuses a text field holding the keyboard, and the Try-it field (and the
    /// client's own field) is one; an Esc there is still Whisper's.
    struct EscapeGate: Equatable {
        var keyMonitorGate: KeyMonitorGate
        var editorFinderIsShowing: Bool

        var mayConsume: Bool {
            keyMonitorGate.eventWindowIsMain
                && !keyMonitorGate.eventWindowIsSheet
                && !keyMonitorGate.eventWindowHasAttachedSheet
                && !keyMonitorGate.appHasModalWindow
                && !keyMonitorGate.commandPaletteIsShowing
                && !editorFinderIsShowing
        }

        @MainActor
        static func current(for event: NSEvent) -> EscapeGate {
            EscapeGate(keyMonitorGate: .current(for: event), editorFinderIsShowing: EditorFinderVisibility.isShowing)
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
