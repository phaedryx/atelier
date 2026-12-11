// ABOUTME: Pure state machine turning raw key events into begin/end/cancel for hold-to-speak.
// ABOUTME: A held right-side modifier past the threshold begins; a tap or chord stays a normal modifier.

import Foundation

extension Whisper {
    struct HoldMachine {
        enum Input {
            case modifierChanged(keyCode: UInt16, isDown: Bool, at: TimeInterval)
            case otherKeyDown(at: TimeInterval)
            case tick(at: TimeInterval)
        }

        enum Output: Equatable {
            case none, begin, end, cancel
        }

        private enum Phase {
            case idle
            /// Key is down, threshold not yet reached.
            case pending(since: TimeInterval)
            case holding
            /// Key is still down but this press is a chord or was cancelled; wait for release.
            case suppressed
        }

        private let holdKey: HoldKey
        private let threshold: TimeInterval
        private var phase: Phase = .idle

        init(holdKey: HoldKey, threshold: TimeInterval = 0.2) {
            self.holdKey = holdKey
            self.threshold = threshold
        }

        var isHolding: Bool {
            if case .holding = phase {
                return true
            }
            return false
        }

        mutating func handle(_ input: Input) -> Output {
            switch input {
            case let .modifierChanged(keyCode, isDown, time):
                guard keyCode == holdKey.keyCode else { return .none }
                if isDown {
                    // A repeated down while already engaged is not a new press.
                    if case .idle = phase {
                        phase = .pending(since: time)
                    }
                    return .none
                }
                let wasHolding = isHolding
                phase = .idle
                return wasHolding ? .end : .none

            case .otherKeyDown:
                switch phase {
                case .pending:
                    phase = .suppressed
                    return .none
                case .holding:
                    phase = .suppressed
                    return .cancel
                case .idle, .suppressed:
                    return .none
                }

            case let .tick(time):
                if case let .pending(since) = phase, time - since >= threshold {
                    phase = .holding
                    return .begin
                }
                return .none
            }
        }
    }
}
