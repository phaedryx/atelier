// ABOUTME: The Whisper namespace: UserDefaults keys and the hold-to-speak key choices for dictation.
// ABOUTME: Declared once here; other files under Models/Whisper extend it.

import AppKit
import SwiftUI

enum Whisper {
    enum Settings {
        static let enabledKey = "atelier.whisper.enabled"
        static let modelPathKey = "atelier.whisper.modelPath"
        static let holdKeyKey = "atelier.whisper.holdKey"
        static let sendOnReleaseKey = "atelier.whisper.sendOnRelease"
        static let lastAttemptKey = "atelier.whisper.lastAttempt"
    }

    /// The modifier held to dictate. Only right-hand modifiers are offered: the
    /// left-hand ones are part of too many chords to claim.
    enum HoldKey: String, CaseIterable, Sendable {
        case rightOption
        case rightCommand
        case rightControl

        var keyCode: UInt16 {
            switch self {
            case .rightOption: 61
            case .rightCommand: 54
            case .rightControl: 62
            }
        }

        var modifierFlag: NSEvent.ModifierFlags {
            switch self {
            case .rightOption: .option
            case .rightCommand: .command
            case .rightControl: .control
            }
        }

        var displayName: LocalizedStringKey {
            switch self {
            case .rightOption: "Right Option"
            case .rightCommand: "Right Command"
            case .rightControl: "Right Control"
            }
        }
    }
}
