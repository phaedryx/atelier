// ABOUTME: The Dictation Client: a palette-style panel showing a pane take's live text, then an editable field.
// ABOUTME: Enter commits into the key-down pane, Esc or a backdrop click discards; nothing else ever sends.

import AppKit
import SwiftUI

/// Always mounted at `ContentView`'s root, beside the palette overlay. It is
/// its own view so that only it observes the controller: `level` publishes on
/// every audio buffer, and `ContentView` redrawing at that rate would redraw
/// the whole window.
struct DictationClientOverlay: View {
    @EnvironmentObject private var dictation: Whisper.DictationController
    /// Mirrors `DictationClientVisibility.isEditing` for the client's own
    /// keyboard handling.
    @State private var continuesEdit = false

    /// Shown once the mic is live, and only for a take aimed at a pane — the
    /// Try-it field shows its text in Settings. A `.dictationClient` take
    /// leaves `target` on the pane it continues, so it is covered by `.pane`.
    ///
    /// `.arming` is hidden only for a first take. A second take passes through
    /// `.arming` too, and hiding the client there would unmount it mid-hold —
    /// handing the keyboard back to the pane and losing the responder it saved.
    static func isVisible(phase: Whisper.Phase, target: Whisper.Target?, continuesEdit: Bool) -> Bool {
        switch phase {
        case .idle:
            false
        case .arming where !continuesEdit:
            false
        default:
            switch target {
            case .pane, .dictationClient: true
            case .tryItField, nil: false
            }
        }
    }

    /// Whether a hold should continue the client's edit, as a latch: on at
    /// `.editing`, off at `.idle`, unchanged in between. That keeps it on
    /// through a second take and through that take's error window, and keeps
    /// it off for a first pane take that fails — which, routed to the client,
    /// would produce text with no pane to commit it to.
    static func continuesEdit(after phase: Whisper.Phase, was: Bool) -> Bool {
        switch phase {
        case .editing: true
        case .idle: false
        default: was
        }
    }

    /// An error with no text of the user's behind it — a fresh take's
    /// self-clearing error — shows only the panel and its warning dot, with
    /// no dimming and nothing blocking clicks: a mistaken short hold must not
    /// lock the window for the error's two seconds. Errors holding text keep
    /// the backdrop, because clicking it is how they are dismissed.
    static func showsBackdrop(phase: Whisper.Phase, continuesEdit: Bool, holdsTextAfterError: Bool) -> Bool {
        guard case .error = phase else { return true }
        return continuesEdit || holdsTextAfterError
    }

    /// A click on the backdrop discards, except while a take transcribes: a
    /// Send on release take is past the point of no return once released,
    /// and a stray click on the dimmed window must not throw the speech away.
    /// Esc *does* cancel then (`DictationController.cancelOnEscape`) — that
    /// asymmetry is deliberate: Esc is aimed, a click on a dimmed window often
    /// is not.
    static func backdropClickDiscards(phase: Whisper.Phase) -> Bool {
        phase != .transcribing
    }

    var body: some View {
        ZStack(alignment: .top) {
            if Self.isVisible(phase: dictation.phase, target: dictation.target, continuesEdit: continuesEdit) {
                let interactive = Self.showsBackdrop(
                    phase: dictation.phase,
                    continuesEdit: continuesEdit,
                    holdsTextAfterError: dictation.holdsTextAfterError
                )
                if interactive {
                    Color.black.opacity(0.2)
                        .ignoresSafeArea()
                        // Click-outside discards; it never sends.
                        .onTapGesture {
                            if Self.backdropClickDiscards(phase: dictation.phase) {
                                dictation.discard()
                            }
                        }
                }
                // Kept text — a gone pane's, or one held back from an agent at
                // a permission prompt — takes the keyboard too, so Esc
                // dismisses it even after a send-on-release take, which never
                // reached `.editing`. Self-clearing errors never do.
                DictationClientView(
                    dictation: dictation,
                    ownsKeyboard: continuesEdit || dictation.holdsTextAfterError,
                    continuesEdit: continuesEdit
                )
                // Left hit-testable even without the backdrop: the warning
                // dot's tooltip needs hover, and the panel has no action to
                // trigger — clicks outside it reach the window untouched.
                .padding(.top, 120)
            }
        }
        // Fills the overlay so the panel is pinned 120 pt from the top in
        // every phase. Without it, an error with no backdrop left the ZStack
        // panel-sized, the overlay centred it, and the warning panel jumped
        // to the middle of the window.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Mirrored here, on a view that never unmounts, for the same reason
        // `CommandPaletteVisibility` is mirrored at the root: the key monitor
        // reads it at key-down and an overlay's disappear can fire late.
        .onChange(of: dictation.phase, initial: true) { _, phase in
            continuesEdit = Self.continuesEdit(after: phase, was: continuesEdit)
            DictationClientVisibility.isEditing = continuesEdit
        }
    }
}

/// The panel itself. Read-only text with the indicator dot while a take runs;
/// a focused field in `.editing`, kept through a continuing take's arming.
struct DictationClientView: View {
    /// The editable field is up in `.editing`, and stays up — still first
    /// responder — while a take continuing that edit is arming or preparing.
    /// The hold key is a modifier the user also types with, so a slow chord
    /// such as Option-e begins a second take and cancels it 200 ms later; the
    /// keystroke that cancels it arrives while the take is still arming.
    /// Swapping in read-only text there unmounted the field, the cancel put
    /// `.editing` back a run-loop later, and the é and the caret were lost.
    /// Only once the mic is recording does the field give way to live text.
    static func keepsField(phase: Whisper.Phase, continuesEdit: Bool) -> Bool {
        switch phase {
        case .editing: true
        case .arming, .preparing: continuesEdit
        default: false
        }
    }

    @ObservedObject var dictation: Whisper.DictationController
    /// The client holds an edit: it takes the keyboard from the pane, so Enter
    /// and Esc reach it, and hands it back when it goes.
    let ownsKeyboard: Bool
    /// A take continuing the edit (`DictationClientOverlay.continuesEdit`).
    let continuesEdit: Bool

    private enum Focus: Hashable {
        case field
        /// The panel itself, in an error that keeps the text on screen: the
        /// field is gone, and Esc still has to reach `onExitCommand`.
        case panel
    }

    @FocusState private var focus: Focus?
    @State private var window: NSWindow?
    /// Whoever had the keyboard before the client took it, restored on dismiss.
    @State private var previousResponder: NSResponder?
    @State private var tookKeyboard = false
    /// Set by `onDisappear`, read by the deferred `WindowReader` callback.
    @State private var didDisappear = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            WhisperIndicatorDot(phase: dictation.phase, level: dictation.level)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .modifier(PaletteChrome())
        .shadow(radius: 24, y: 8)
        // Focusable only when the field is not there to take Esc, so a click on
        // the panel's padding while editing cannot pull focus off the field.
        .focusable(ownsKeyboard && isError)
        .focusEffectDisabled()
        .focused($focus, equals: .panel)
        .onExitCommand { dictation.discard() }
        .background(WindowReader { window in
            // One runloop turn late, like the palette's: a client dismissed
            // inside that turn has already run `onDisappear`.
            guard !didDisappear, self.window == nil, let window else { return }
            self.window = window
            syncKeyboard()
        })
        .onChange(of: ownsKeyboard) { syncKeyboard() }
        .onChange(of: dictation.phase) { syncKeyboard() }
        .onDisappear(perform: restoreKeyboard)
    }

    @ViewBuilder
    private var content: some View {
        if showsField {
            // Return submits a macOS text field even on the vertical axis;
            // Option-Return is the line break.
            TextField("Dictated text", text: $dictation.text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .lineLimit(1 ... 8)
                .focused($focus, equals: .field)
                .onSubmit { dictation.commit() }
        } else if dictation.text.isEmpty {
            if let placeholder {
                Text(placeholder)
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
            }
        } else {
            // Selectable, so a gone pane's transcript can still be copied.
            Text(verbatim: dictation.text)
                .font(.system(size: 16))
                .lineLimit(8)
                .truncationMode(.head)
                .textSelection(.enabled)
        }
    }

    /// What an empty take shows. An error shows nothing: its reason is the
    /// dot's tooltip, never words in the panel.
    private var placeholder: LocalizedStringKey? {
        switch dictation.phase {
        case .transcribing: "Transcribing…"
        case .preparing, .recording: "Listening…"
        default: nil
        }
    }

    private var showsField: Bool {
        Self.keepsField(phase: dictation.phase, continuesEdit: continuesEdit)
    }

    private var isError: Bool {
        if case .error = dictation.phase {
            return true
        }
        return false
    }

    /// Takes the keyboard the first time the client holds an edit, and points
    /// focus at what can use it now. Never touches the responder during a
    /// first take: the hold key is a modifier the user also types with, and a
    /// chord that cancels the hold has to land in the pane, not in a panel
    /// that is about to vanish.
    private func syncKeyboard() {
        guard let window, ownsKeyboard else { return }
        if !tookKeyboard {
            tookKeyboard = true
            previousResponder = window.firstResponder
            // SwiftUI will not pull focus out of a responder it does not own,
            // which the Ghostty surface is — see `CommandPaletteView`.
            window.makeFirstResponder(nil)
        }
        let wanted: Focus? = showsField ? .field : (isError ? .panel : nil)
        // One turn later, so a field inserted by this same phase change exists.
        DispatchQueue.main.async {
            guard !didDisappear else { return }
            focus = wanted
        }
    }

    /// Hands the keyboard back, under the palette's rule: only to a place
    /// still in this window, and only if nothing has claimed it since.
    private func restoreKeyboard() {
        didDisappear = true
        guard tookKeyboard, let window, let previousResponder else { return }
        let current = window.firstResponder
        guard CommandPaletteView.shouldRestoreResponder(
            previousIsInWindow: (previousResponder as? NSView).map { $0.window === window }
                ?? (previousResponder === window),
            // The panel's own focus leaves the window's SwiftUI hosting view
            // as first responder, which is as unclaimed as the field editor.
            keyboardIsUnclaimed: current == nil || current === window
                || current === window.contentView
                || (current as? NSTextView)?.isFieldEditor == true
        ) else { return }
        window.makeFirstResponder(previousResponder)
    }
}
