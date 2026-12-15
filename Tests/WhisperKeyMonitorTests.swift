// ABOUTME: Tests for the hold-to-speak key monitor: event pass-through, target capture and lost key-ups.
// ABOUTME: Drives it with synthetic NSEvents, an injected gate and clock, and a recording handler.

import AppKit
@testable import Atelier
import XCTest

@MainActor
final class WhisperKeyMonitorTests: XCTestCase {
    private final class RecordingHandler: WhisperHoldHandling {
        enum Call: Equatable {
            case began(Whisper.Target)
            case ended
            case cancelled
        }

        var calls: [Call] = []
        var consumesEscape = false
        var escapes = 0

        func holdBegan(target: Whisper.Target) {
            calls.append(.began(target))
        }

        func holdEnded() {
            calls.append(.ended)
        }

        func holdCancelled() {
            calls.append(.cancelled)
        }

        func cancelOnEscape() -> Bool {
            escapes += 1
            return consumesEscape
        }
    }

    private let rightOption: UInt16 = 61
    /// NX_DEVICERALTKEYMASK: the device-dependent bit for the right Option key.
    private let rightOptionDeviceBit: UInt = 0x40

    private var defaults: UserDefaults!
    private var suiteName: String!
    private var clock: TimeInterval = 0
    private var center: NotificationCenter!

    override func setUp() {
        super.setUp()
        suiteName = "WhisperKeyMonitorTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        clock = 0
        center = NotificationCenter()
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func gate(target: Whisper.Target?) -> Whisper.TargetGate {
        var gate = Whisper.TargetGate(
            enabled: target != nil,
            eventWindowIsMain: true,
            eventWindowIsSheet: false,
            eventWindowHasAttachedSheet: false,
            appHasModalWindow: false,
            commandPaletteIsShowing: false,
            focusedSurfaceID: nil,
            focusedSurfaceIsAgent: false,
            tryItFieldIsFocused: false,
            dictationClientIsEditing: false
        )
        if case let .pane(id, isAgent) = target {
            gate.focusedSurfaceID = id
            gate.focusedSurfaceIsAgent = isAgent
        }
        return gate
    }

    /// Nothing over the main window: the Esc is Whisper's to use.
    private static let clearEscapeGate = Whisper.EscapeGate(
        keyMonitorGate: KeyMonitorGate(
            eventWindowIsSheet: false,
            eventWindowHasAttachedSheet: false,
            appHasModalWindow: false,
            eventWindowIsMain: true,
            commandPaletteIsShowing: false,
            responderIsFieldEditor: false
        ),
        editorFinderIsShowing: false
    )

    private func makeMonitor(
        handler: RecordingHandler,
        escapeGate: Whisper.EscapeGate = clearEscapeGate,
        gate: @escaping @MainActor (NSEvent) -> Whisper.TargetGate
    ) -> WhisperKeyMonitor {
        WhisperKeyMonitor(
            handler: handler,
            defaults: defaults,
            gate: gate,
            escapeGate: { _ in escapeGate },
            now: { [unowned self] in clock },
            notificationCenter: center
        )
    }

    private func flagsChanged(keyCode: UInt16, down: Bool) -> NSEvent {
        let flags: NSEvent.ModifierFlags = down
            ? NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | rightOptionDeviceBit)
            : []
        return NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: keyCode
        )!
    }

    private func keyDown() -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil,
            characters: "a", charactersIgnoringModifiers: "a",
            isARepeat: false, keyCode: 0
        )!
    }

    private func escapeKeyDown() -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53
        )!
    }

    private func mouseDown(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1
        )!
    }

    /// Down, held past the threshold (one tick), so a hold has begun.
    private func beginHold(_ monitor: WhisperKeyMonitor) {
        _ = monitor.handle(flagsChanged(keyCode: rightOption, down: true))
        clock += 0.25
        monitor.tick()
    }

    func testMonitorReturnsEveryEventUnchanged() {
        let handler = RecordingHandler()
        let pane = Whisper.Target.pane(surfaceID: UUID(), isAgent: true)
        let monitor = makeMonitor(handler: handler) { [unowned self] _ in gate(target: pane) }

        // Inactive: nothing held yet.
        let idleKey = keyDown()
        XCTAssertTrue(monitor.handle(idleKey) === idleKey)

        let down = flagsChanged(keyCode: rightOption, down: true)
        XCTAssertTrue(monitor.handle(down) === down)
        clock = 0.25
        monitor.tick()
        XCTAssertEqual(handler.calls, [.began(pane)])

        // Active: recording.
        let up = flagsChanged(keyCode: rightOption, down: false)
        XCTAssertTrue(monitor.handle(up) === up)
        XCTAssertEqual(handler.calls, [.began(pane), .ended])

        beginHold(monitor)
        let chordKey = keyDown()
        XCTAssertTrue(monitor.handle(chordKey) === chordKey)
        XCTAssertEqual(handler.calls.last, .cancelled)
    }

    func testHoldBeganNotCalledWhenNoTargetAtKeyDown() {
        let handler = RecordingHandler()
        let monitor = makeMonitor(handler: handler) { [unowned self] _ in gate(target: nil) }

        beginHold(monitor)
        // A chord cancels the unreported hold; that cancel must not reach the
        // handler either.
        _ = monitor.handle(keyDown())
        _ = monitor.handle(flagsChanged(keyCode: rightOption, down: false))
        beginHold(monitor)
        _ = monitor.handle(flagsChanged(keyCode: rightOption, down: false))

        XCTAssertEqual(handler.calls, [])
    }

    func testTargetIsCapturedAtKeyDownNotAtBegin() {
        let handler = RecordingHandler()
        let paneA = Whisper.Target.pane(surfaceID: UUID(), isAgent: false)
        let paneB = Whisper.Target.pane(surfaceID: UUID(), isAgent: false)
        var calls = 0
        let monitor = makeMonitor(handler: handler) { [unowned self] _ in
            calls += 1
            return gate(target: calls == 1 ? paneA : paneB)
        }

        _ = monitor.handle(flagsChanged(keyCode: rightOption, down: true))
        // Focus moves before the threshold is reached.
        clock = 0.1
        monitor.tick()
        clock = 0.25
        monitor.tick()

        XCTAssertEqual(handler.calls, [.began(paneA)])
    }

    /// A key-up lost to an app switch must not leave dictation running, and
    /// nothing may be sent: an app switch is a cancel, not a release.
    func testResignActiveWhileHoldingCancels() {
        let handler = RecordingHandler()
        let pane = Whisper.Target.pane(surfaceID: UUID(), isAgent: false)
        let monitor = makeMonitor(handler: handler) { [unowned self] _ in gate(target: pane) }

        beginHold(monitor)
        center.post(name: NSApplication.didResignActiveNotification, object: nil)
        XCTAssertEqual(handler.calls, [.began(pane), .cancelled])

        // The machine was reset: the next press starts a fresh hold rather
        // than being ignored as a repeat of the lost one.
        clock = 1.0
        _ = monitor.handle(flagsChanged(keyCode: rightOption, down: true))
        clock = 1.25
        monitor.tick()
        XCTAssertEqual(handler.calls, [.began(pane), .cancelled, .began(pane)])
    }

    func testResignActiveBeforeThresholdCancelsNothing() {
        let handler = RecordingHandler()
        let pane = Whisper.Target.pane(surfaceID: UUID(), isAgent: false)
        let monitor = makeMonitor(handler: handler) { [unowned self] _ in gate(target: pane) }

        _ = monitor.handle(flagsChanged(keyCode: rightOption, down: true))
        center.post(name: NSApplication.didResignActiveNotification, object: nil)
        clock = 0.5
        monitor.tick()

        XCTAssertEqual(handler.calls, [])
    }

    /// Left Option held while Right Option is released still carries `.option`;
    /// only the right-hand device bit says the hold key went up.
    func testReleaseWithOtherOptionStillHeldEndsHold() {
        let handler = RecordingHandler()
        let pane = Whisper.Target.pane(surfaceID: UUID(), isAgent: false)
        let monitor = makeMonitor(handler: handler) { [unowned self] _ in gate(target: pane) }

        beginHold(monitor)
        let leftOptionDeviceBit: UInt = 0x20
        let release = NSEvent.keyEvent(
            with: .flagsChanged, location: .zero,
            modifierFlags: NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | leftOptionDeviceBit),
            timestamp: 0, windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: rightOption
        )!
        _ = monitor.handle(release)

        XCTAssertEqual(handler.calls, [.began(pane), .ended])
    }

    func testHoldKeyIsReadFromDefaults() {
        defaults.set(Whisper.HoldKey.rightCommand.rawValue, forKey: Whisper.Settings.holdKeyKey)
        let handler = RecordingHandler()
        let pane = Whisper.Target.pane(surfaceID: UUID(), isAgent: false)
        let monitor = makeMonitor(handler: handler) { [unowned self] _ in gate(target: pane) }

        // Right Option is no longer the hold key.
        beginHold(monitor)
        XCTAssertEqual(handler.calls, [])

        let rightCommandDeviceBit: UInt = 0x10
        let down = NSEvent.keyEvent(
            with: .flagsChanged, location: .zero,
            modifierFlags: NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.command.rawValue | rightCommandDeviceBit),
            timestamp: 0, windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: 54
        )!
        clock = 1.0
        _ = monitor.handle(down)
        clock = 1.25
        monitor.tick()
        XCTAssertEqual(handler.calls, [.began(pane)])
    }

    // MARK: - Mouse chords

    /// Option-click (and ⌘-click, ⌃-click) is a modifier gesture, not a hold:
    /// a mouse press before the threshold suppresses the hold.
    func testMouseDownBeforeThresholdSuppressesHold() {
        for type in [NSEvent.EventType.leftMouseDown, .rightMouseDown, .otherMouseDown] {
            let handler = RecordingHandler()
            let pane = Whisper.Target.pane(surfaceID: UUID(), isAgent: false)
            let monitor = makeMonitor(handler: handler) { [unowned self] _ in gate(target: pane) }
            clock = 0
            _ = monitor.handle(flagsChanged(keyCode: rightOption, down: true))
            clock = 0.1
            let click = mouseDown(type)
            XCTAssertTrue(monitor.handle(click) === click, "\(type) passes through")
            clock = 0.3
            monitor.tick()
            _ = monitor.handle(flagsChanged(keyCode: rightOption, down: false))
            XCTAssertEqual(handler.calls, [], "\(type)")
        }
    }

    func testMouseDownAfterBeginCancels() {
        let handler = RecordingHandler()
        let pane = Whisper.Target.pane(surfaceID: UUID(), isAgent: false)
        let monitor = makeMonitor(handler: handler) { [unowned self] _ in gate(target: pane) }
        beginHold(monitor)
        let click = mouseDown(.leftMouseDown)
        XCTAssertTrue(monitor.handle(click) === click)
        XCTAssertEqual(handler.calls, [.began(pane), .cancelled])
    }

    func testMonitorMaskIncludesMouseDowns() {
        let mask = WhisperKeyMonitor.eventMask
        XCTAssertTrue(mask.contains(.leftMouseDown))
        XCTAssertTrue(mask.contains(.rightMouseDown))
        XCTAssertTrue(mask.contains(.otherMouseDown))
        XCTAssertTrue(mask.contains(.flagsChanged))
        XCTAssertTrue(mask.contains(.keyDown))
    }

    // MARK: - Esc while transcribing

    /// The one event the monitor consumes: an Esc the controller used to
    /// cancel a take that is transcribing, so it does not also reach the pane
    /// and interrupt the agent.
    func testEscapeTheControllerUsesIsConsumed() {
        let handler = RecordingHandler()
        handler.consumesEscape = true
        let monitor = makeMonitor(handler: handler) { [unowned self] _ in gate(target: nil) }
        XCTAssertNil(monitor.handle(escapeKeyDown()))
        XCTAssertEqual(handler.escapes, 1)
    }

    func testEscapeTheControllerDoesNotUsePassesThrough() {
        let handler = RecordingHandler()
        let monitor = makeMonitor(handler: handler) { [unowned self] _ in gate(target: nil) }
        let esc = escapeKeyDown()
        XCTAssertTrue(monitor.handle(esc) === esc)
        XCTAssertEqual(handler.escapes, 1)
    }

    /// A palette, a sheet or the editor's finder up means the Esc is theirs:
    /// it passes through, and the take is never asked about it, so it goes on.
    func testEscapeWithAnotherUIUpPassesAndLeavesTheTake() {
        var finder = Self.clearEscapeGate
        finder.editorFinderIsShowing = true
        var palette = Self.clearEscapeGate
        palette.keyMonitorGate.commandPaletteIsShowing = true
        var sheet = Self.clearEscapeGate
        sheet.keyMonitorGate.eventWindowHasAttachedSheet = true
        for refusing in [finder, palette, sheet] {
            let handler = RecordingHandler()
            handler.consumesEscape = true
            let monitor = makeMonitor(handler: handler, escapeGate: refusing) { [unowned self] _ in gate(target: nil) }
            let esc = escapeKeyDown()
            XCTAssertTrue(monitor.handle(esc) === esc)
            XCTAssertEqual(handler.escapes, 0, "the controller is not asked, so the take continues")
        }
    }

    func testOtherKeysNeverAskAboutEscape() {
        let handler = RecordingHandler()
        handler.consumesEscape = true
        let monitor = makeMonitor(handler: handler) { [unowned self] _ in gate(target: nil) }
        let key = keyDown()
        XCTAssertTrue(monitor.handle(key) === key)
        XCTAssertEqual(handler.escapes, 0)
    }

    // MARK: - Chords another monitor swallowed

    /// ⌘1-9, ⌘L, ⌘W and the rest are swallowed by other local monitors, and a
    /// monitor that ran first hides the key-down from this one. Right Command
    /// + 2 then began a hold that sent Whisper's hallucination of silence.
    /// Those monitors report what they swallow, and it counts as seen.
    func testSwallowedKeyDownCancelsAHoldLikeAnObservedOne() {
        let handler = RecordingHandler()
        let pane = Whisper.Target.pane(surfaceID: UUID(), isAgent: false)
        let monitor = makeMonitor(handler: handler) { [unowned self] _ in gate(target: pane) }
        monitor.activate()
        beginHold(monitor)
        WhisperKeyMonitor.noteSwallowedKeyDown()
        XCTAssertEqual(handler.calls, [.began(pane), .cancelled])
    }

    func testSwallowedKeyDownBeforeThresholdSuppressesTheHold() {
        let handler = RecordingHandler()
        let pane = Whisper.Target.pane(surfaceID: UUID(), isAgent: false)
        let monitor = makeMonitor(handler: handler) { [unowned self] _ in gate(target: pane) }
        monitor.activate()
        _ = monitor.handle(flagsChanged(keyCode: rightOption, down: true))
        clock = 0.1
        WhisperKeyMonitor.noteSwallowedKeyDown()
        clock = 0.3
        monitor.tick()
        _ = monitor.handle(flagsChanged(keyCode: rightOption, down: false))
        XCTAssertEqual(handler.calls, [])
    }

    /// The wrapper every swallowing monitor runs its body through reports a
    /// nil result and nothing else.
    func testReportingSwallowedReportsOnlyANilResult() {
        let handler = RecordingHandler()
        let pane = Whisper.Target.pane(surfaceID: UUID(), isAgent: false)
        let monitor = makeMonitor(handler: handler) { [unowned self] _ in gate(target: pane) }
        monitor.activate()
        beginHold(monitor)
        let key = keyDown()
        XCTAssertTrue(WhisperKeyMonitor.reportingSwallowed(key) { $0 } === key)
        XCTAssertEqual(handler.calls, [.began(pane)], "a passed event is the Whisper monitor's own to see")
        XCTAssertNil(WhisperKeyMonitor.reportingSwallowed(key) { _ in nil })
        XCTAssertEqual(handler.calls, [.began(pane), .cancelled])
    }

    /// Seen by both — whichever monitor ran first — is still one chord.
    func testKeyDownSeenTwiceIsOneCancel() {
        let handler = RecordingHandler()
        let pane = Whisper.Target.pane(surfaceID: UUID(), isAgent: false)
        let monitor = makeMonitor(handler: handler) { [unowned self] _ in gate(target: pane) }
        monitor.activate()
        beginHold(monitor)
        _ = monitor.handle(keyDown())
        WhisperKeyMonitor.noteSwallowedKeyDown()
        XCTAssertEqual(handler.calls, [.began(pane), .cancelled])
    }

    // MARK: - The main window resigning key

    /// A sheet, a panel or another window taking key mid-hold means the
    /// release may go somewhere else; like an app switch, it is a cancel.
    func testResignKeyWhileHoldingCancels() {
        let handler = RecordingHandler()
        let pane = Whisper.Target.pane(surfaceID: UUID(), isAgent: false)
        let monitor = makeMonitor(handler: handler) { [unowned self] _ in gate(target: pane) }
        beginHold(monitor)
        center.post(name: NSWindow.didResignKeyNotification, object: nil)
        XCTAssertEqual(handler.calls, [.began(pane), .cancelled])
    }
}
