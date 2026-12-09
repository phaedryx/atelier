// ABOUTME: Whether an app-level key monitor may act on a ⌘-chord, decided from the window state.
// ABOUTME: One gate for both monitors (ContentView's and AppDelegate's), so they cannot disagree.

import AppKit

/// Whether a chord one of the two app-level `NSEvent` monitors matched may be
/// acted on, or must be handed back to AppKit untouched.
///
/// The monitors are *local*, so they see every key-down in the app — in a
/// sheet, behind an alert, while the palette has focus. They used to act on all
/// of them: ⌘W in the New Workstream or Clone sheet closed the active tab
/// *behind* the sheet, and when that was Execution it stopped the dev stack.
/// The tab chords mean "the workspace in the main window", so anywhere the main
/// window is not what the user is talking to, the event goes back untouched.
///
/// Passing ⌘W through is safe because nothing else binds it:
/// `CommandGroup(replacing: .saveItem)` in `AtelierApp` removes SwiftUI's
/// File ▸ Close, so an unclaimed ⌘W beeps rather than closing the app's only
/// window.
///
/// Plain values rather than an `NSEvent`, so the decision is testable without a
/// window server; `current(for:)` is the only place AppKit is read.
struct KeyMonitorGate: Equatable {
    /// The event's window is a sheet (the New Workstream sheet, Clone, …).
    var eventWindowIsSheet: Bool
    /// The event's window has a sheet over it.
    var eventWindowHasAttachedSheet: Bool
    /// An app-modal session is running (`NSAlert.runModal`, an open panel).
    var appHasModalWindow: Bool
    /// The event's window is the app's main window.
    var eventWindowIsMain: Bool
    /// The command palette is up. It is an overlay *inside* the main window, so
    /// no window check sees it; `CommandPaletteVisibility` carries it.
    var commandPaletteIsShowing: Bool

    var mayIntercept: Bool {
        eventWindowIsMain
            && !eventWindowIsSheet
            && !eventWindowHasAttachedSheet
            && !appHasModalWindow
            && !commandPaletteIsShowing
    }

    @MainActor
    static func current(for event: NSEvent) -> KeyMonitorGate {
        let window = event.window
        return KeyMonitorGate(
            eventWindowIsSheet: window?.sheetParent != nil,
            eventWindowHasAttachedSheet: window?.attachedSheet != nil,
            appHasModalWindow: NSApp.modalWindow != nil,
            eventWindowIsMain: window.map { $0 === NSApp.mainWindow } ?? false,
            commandPaletteIsShowing: CommandPaletteVisibility.isShowing
        )
    }
}

/// Whether the command palette is on screen, for the key monitors.
///
/// The palette's own state is `ContentView`'s `@State`, which `AppDelegate`'s
/// monitor cannot reach; `ContentView` mirrors it here on every change. A
/// static rather than an environment value because its two readers are
/// `NSEvent` monitor closures, not views.
@MainActor
enum CommandPaletteVisibility {
    static var isShowing = false
}
