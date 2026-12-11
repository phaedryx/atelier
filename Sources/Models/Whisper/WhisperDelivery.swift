// ABOUTME: Where dictated text is delivered: a terminal surface, through the app's surface cache.
// ABOUTME: A protocol so the dictation controller is tested against a fake, not a live Ghostty surface.

import Foundation

/// What the dictation controller needs from the terminal side. Every method is
/// keyed by surface id, which was captured when the hold key went down.
@MainActor
protocol WhisperDelivering: AnyObject {
    func hasLiveSurface(_ id: UUID) -> Bool
    func sendText(_ text: String, to id: UUID)
    func sendReturn(to id: UUID)
    func typeAndSubmit(_ text: String, into id: UUID, whileSafe: @escaping @MainActor () -> Bool)
    /// The same predicate `PromptInjector` uses before typing into a Coding Agent.
    func agentIsReady(_ id: UUID) -> Bool
}

extension Whisper {
    /// Forwards to `WorkspaceActions.shared.surfaceCache`, read at each call so
    /// a cache that is not up yet (or has gone) reads as "no live surface"
    /// rather than being captured once at launch.
    @MainActor
    final class SurfaceDelivery: WhisperDelivering {
        private var cache: TerminalSurfaceCache? {
            WorkspaceActions.shared.surfaceCache
        }

        func hasLiveSurface(_ id: UUID) -> Bool {
            cache?.hasLiveSurface(id) ?? false
        }

        func sendText(_ text: String, to id: UUID) {
            cache?.sendText(to: id, text: text)
        }

        func sendReturn(to id: UUID) {
            cache?.sendReturn(to: id)
        }

        func typeAndSubmit(_ text: String, into id: UUID, whileSafe: @escaping @MainActor () -> Bool) {
            cache?.typeAndSubmit(text, into: id, whileSafe: whileSafe)
        }

        func agentIsReady(_ id: UUID) -> Bool {
            PromptInjector.shared.deliverability(to: id) == .ready
        }
    }
}
