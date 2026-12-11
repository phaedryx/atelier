// ABOUTME: The dictation indicator dot: amber while the model loads, red while recording, orange on error.
// ABOUTME: Wordless by design; an error's reason is the dot's tooltip and nothing else.

import SwiftUI

/// The look the dot takes in a phase. Split from the view so the mapping is
/// testable without rendering anything.
enum WhisperIndicatorStyle: Equatable {
    case hidden, flashingAmber, solidRed, pulsingRed, warning

    /// Nothing shows while arming, because the mic is not live yet, nor while
    /// editing, where the field itself is what is on screen.
    static func style(for phase: Whisper.Phase) -> WhisperIndicatorStyle {
        switch phase {
        case .idle, .arming, .editing: .hidden
        case .preparing: .flashingAmber
        case .recording: .solidRed
        case .transcribing: .pulsingRed
        case .error: .warning
        }
    }

    /// The dot's fill; nil when nothing is drawn.
    var color: Color? {
        switch self {
        case .hidden: nil
        case .flashingAmber: .orange
        case .solidRed, .pulsingRed: .red
        case .warning: .orange
        }
    }
}

/// Draws `WhisperIndicatorStyle`. The two animated styles run off a
/// `TimelineView` rather than a `repeatForever` animation on `@State`, which
/// keeps running (or fails to restart) when the style changes under it. The
/// still ones skip the timeline: a `paneGone` warning can sit on screen
/// indefinitely, and the level ring redraws from `level`'s own publishes.
struct WhisperIndicatorDot: View {
    let phase: Whisper.Phase
    /// RMS level in 0…1; drawn as a ring only while recording.
    let level: Float

    private static let diameter: CGFloat = 10

    var body: some View {
        let style = WhisperIndicatorStyle.style(for: phase)
        if style != .hidden {
            Group {
                if style == .flashingAmber || style == .pulsingRed {
                    TimelineView(.animation) { context in
                        dot(style, at: context.date.timeIntervalSinceReferenceDate)
                    }
                } else {
                    dot(style, at: 0)
                }
            }
            .frame(width: Self.diameter * 2.4, height: Self.diameter * 2.4)
            .help(reason)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func dot(_ style: WhisperIndicatorStyle, at time: TimeInterval) -> some View {
        switch style {
        case .hidden:
            EmptyView()
        case .flashingAmber:
            // A hard-ish on/off at about 2.5 Hz: "busy, not listening yet".
            Circle()
                .fill(style.color ?? .clear)
                .frame(width: Self.diameter, height: Self.diameter)
                .opacity(sin(time * 2 * .pi * 2.5) > 0 ? 1 : 0.25)
        case .solidRed:
            ZStack {
                // RMS of speech sits well under 0.3, so the square root
                // spreads the quiet end across the ring's travel.
                Circle()
                    .stroke((style.color ?? .clear).opacity(0.5), lineWidth: 1.5)
                    .frame(width: ringDiameter, height: ringDiameter)
                Circle()
                    .fill(style.color ?? .clear)
                    .frame(width: Self.diameter, height: Self.diameter)
            }
        case .pulsingRed:
            // A slow breath, about 0.8 Hz.
            Circle()
                .fill(style.color ?? .clear)
                .frame(width: Self.diameter, height: Self.diameter)
                .opacity(0.45 + 0.55 * (0.5 + 0.5 * sin(time * 2 * .pi * 0.8)))
        case .warning:
            Circle()
                .fill(style.color ?? .clear)
                .frame(width: Self.diameter, height: Self.diameter)
        }
    }

    private var ringDiameter: CGFloat {
        let spread = CGFloat(min(1, max(0, level)).squareRoot())
        return Self.diameter + spread * Self.diameter * 1.4
    }

    /// The tooltip. Empty outside an error, which shows no tooltip at all.
    private var reason: String {
        if case let .error(message) = phase {
            return message
        }
        return ""
    }
}
