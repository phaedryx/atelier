// ABOUTME: App-level monitor turning the hold key into hold-to-speak begin/end/cancel calls.
// ABOUTME: Consumes only an Esc that cancels a transcribing take; the target is captured at key-down.

import AppKit

/// What the key monitor drives. The controller (Task 8) implements it.
@MainActor
protocol WhisperHoldHandling: AnyObject {
    func holdBegan(target: Whisper.Target)
    func holdEnded()
    func holdCancelled()
    /// Esc, seen by the monitor before anything else has it. Returns whether
    /// it was used — to cancel a take that is transcribing — in which case
    /// the monitor consumes it.
    func cancelOnEscape() -> Bool
}

/// A local `NSEvent` monitor feeding `Whisper.HoldMachine`.
///
/// **It returns every event unchanged, with one exception.** The hold key is
/// a modifier the user also types with, and a chord the machine rejects has
/// to reach the surface exactly as if the monitor were not there. The
/// exception is an Esc the controller uses to cancel a take that is
/// transcribing: a first take's client never has the keyboard, so that Esc
/// would otherwise reach the pane and interrupt the agent while the
/// transcript it was meant to stop arrived anyway. Every other Esc passes.
///
/// **The target is captured when the hold key goes down**, not when the hold
/// begins 0.2 s later: whatever had the keyboard when the user pressed is what
/// they meant, and focus can move in between. No target at key-down means the
/// hold is never reported, and so neither is its end or cancel.
///
/// **A lost key-up is an app switch.** Holding the key and ⌘-Tabbing away means
/// the release goes to another app, and the machine would sit in `holding`
/// forever. Resigning active resets it and reports a cancel, never an end —
/// nothing should be sent into a pane the user just left.
@MainActor
final class WhisperKeyMonitor: NSObject {
    /// The machine only begins on a tick, so one runs while the key is down.
    private static let tickInterval: TimeInterval = 0.05

    private let handler: any WhisperHoldHandling
    private let defaults: UserDefaults
    private let gate: @MainActor (NSEvent) -> Whisper.TargetGate
    private let now: () -> TimeInterval

    private var holdKey: Whisper.HoldKey
    private var machine: Whisper.HoldMachine
    /// Set at the hold key's down, cleared at its up; nil when the gate refused.
    private var capturedTarget: Whisper.Target?
    /// `holdBegan` was reported, so `holdEnded`/`holdCancelled` may be.
    private var holdReported = false
    private var holdKeyIsDown = false
    private var tickTimer: Timer?
    private var eventMonitor: Any?

    init(
        handler: any WhisperHoldHandling,
        defaults: UserDefaults = .standard,
        gate: @escaping @MainActor (NSEvent) -> Whisper.TargetGate = Whisper.TargetGate.current(for:),
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        notificationCenter: NotificationCenter = .default
    ) {
        self.handler = handler
        self.defaults = defaults
        self.gate = gate
        self.now = now
        let key = Self.configuredHoldKey(in: defaults)
        holdKey = key
        machine = Whisper.HoldMachine(holdKey: key)
        super.init()
        // Selector-based, so the center drops it when this object goes away.
        notificationCenter.addObserver(
            self,
            selector: #selector(appDidResignActive),
            name: NSApplication.didResignActiveNotification,
            object: nil
        )
    }

    /// What the monitor sees: the hold key itself, and every press that makes
    /// a held modifier a chord instead — a key, or a click.
    static let eventMask: NSEvent.EventTypeMask = [
        .flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown,
    ]

    func install() {
        guard eventMonitor == nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: Self.eventMask) { [weak self] event in
            self?.handle(event) ?? event
        }
    }

    private static let escapeKeyCode: UInt16 = 53

    /// The monitor closure's body. Returns `event` itself on every path but
    /// a used Esc.
    func handle(_ event: NSEvent) -> NSEvent? {
        syncHoldKey()
        switch event.type {
        case .flagsChanged:
            guard event.keyCode == holdKey.keyCode else { break }
            let isDown = event.modifierFlags.rawValue & holdKey.deviceMask != 0
            if isDown, !holdKeyIsDown {
                holdKeyIsDown = true
                capturedTarget = gate(event).target
                startTicking()
            } else if !isDown {
                holdKeyIsDown = false
                stopTicking()
            }
            dispatch(machine.handle(.modifierChanged(keyCode: event.keyCode, isDown: isDown, at: now())))
            if !isDown {
                capturedTarget = nil
            }
        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown:
            // Option-click and its kin are modifier gestures too: a click
            // makes the press a chord exactly as a key does.
            dispatch(machine.handle(.otherKeyDown(at: now())))
            if event.type == .keyDown, event.keyCode == Self.escapeKeyCode, handler.cancelOnEscape() {
                return nil
            }
        default:
            break
        }
        return event
    }

    /// One timer tick. Internal so tests can drive the clock without waiting.
    func tick() {
        dispatch(machine.handle(.tick(at: now())))
    }

    /// The hold key's release is going to another app: drop the press.
    func resetForResignActive() {
        reset()
    }

    @objc private func appDidResignActive(_: Notification) {
        resetForResignActive()
    }

    private func dispatch(_ output: Whisper.HoldMachine.Output) {
        switch output {
        case .none:
            break
        case .begin:
            guard let capturedTarget else { return }
            holdReported = true
            handler.holdBegan(target: capturedTarget)
        case .end:
            guard holdReported else { return }
            holdReported = false
            handler.holdEnded()
        case .cancel:
            guard holdReported else { return }
            holdReported = false
            handler.holdCancelled()
        }
    }

    /// Rebuilds the machine when Settings changed the hold key. A change
    /// mid-press abandons that press, since its release would no longer match.
    private func syncHoldKey() {
        let configured = Self.configuredHoldKey(in: defaults)
        guard configured != holdKey else { return }
        reset()
        holdKey = configured
        machine = Whisper.HoldMachine(holdKey: configured)
    }

    private func reset() {
        stopTicking()
        machine = Whisper.HoldMachine(holdKey: holdKey)
        holdKeyIsDown = false
        capturedTarget = nil
        if holdReported {
            holdReported = false
            handler.holdCancelled()
        }
    }

    private func startTicking() {
        stopTicking()
        let timer = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            MainActor.assumeIsolated { self.tick() }
        }
        // `.common`, so a tick still lands while a menu is tracking.
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func stopTicking() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    private static func configuredHoldKey(in defaults: UserDefaults) -> Whisper.HoldKey {
        defaults.string(forKey: Whisper.Settings.holdKeyKey).flatMap(Whisper.HoldKey.init(rawValue:)) ?? .rightOption
    }
}

private extension Whisper.HoldKey {
    /// The device-dependent bit (`NX_DEVICER*KEYMASK`) for this key alone.
    /// `modifierFlag` is shared with the left-hand key, so releasing Right
    /// Option while Left Option is held still carries `.option`; only this bit
    /// says the right-hand key went up.
    var deviceMask: UInt {
        switch self {
        case .rightOption: 0x40
        case .rightCommand: 0x10
        case .rightControl: 0x2000
        }
    }
}
