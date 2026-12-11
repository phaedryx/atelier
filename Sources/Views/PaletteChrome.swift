// ABOUTME: The floating-panel look shared by the command palette and the Dictation Client.
// ABOUTME: Also holds WindowReader, which both panels use to take and hand back the keyboard.

import AppKit
import SwiftUI

/// Width, material and border of a panel floating over the main window. The
/// shadow is left to each caller, because it has to come after this modifier
/// for the palette to render exactly as it did before the chrome was shared.
struct PaletteChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(width: 560)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
    }
}

/// Reports the `NSWindow` hosting a SwiftUI view. A floating panel needs its
/// own window rather than `NSApp.keyWindow`, since every open window toggles
/// its palette on the same notification.
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context _: Context) -> NSView {
        let view = NSView(frame: .zero)
        // The view has no window until it is installed, and the callback
        // mutates `@State`, so both reads are deferred past the update pass.
        DispatchQueue.main.async { onWindow(view.window) }
        return view
    }

    func updateNSView(_ view: NSView, context _: Context) {
        DispatchQueue.main.async { onWindow(view.window) }
    }
}
