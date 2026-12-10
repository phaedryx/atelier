// ABOUTME: NSView subclass that hosts a single ghostty terminal surface.
// ABOUTME: Handles keyboard, mouse, resize, and focus events for the terminal.

import Cocoa
import os

private let logger = Logger(subsystem: "atelier", category: "terminal-view")

extension Notification.Name {
    static let terminalActivity = Notification.Name("atelier.terminalActivity")
}

@MainActor
final class TerminalView: NSView {
    /// Maps ghostty surface pointers to their owning views.
    ///
    /// Main-actor isolated on purpose. libghostty calls its runtime callbacks
    /// from whatever thread the surface's IO loop is on, and this dictionary is
    /// mutated by `init` and `destroy()` — both on the main actor — so a
    /// synchronous read from a callback is a torn read, not a stale one. The
    /// isolation is the enforcement: a callback that wants this has to hop
    /// first, and the compiler now says so.
    static var surfaceRegistry: [UnsafeMutableRawPointer: TerminalView] = [:]

    /// The view owning `surface`, or nil if that surface is no longer live.
    ///
    /// Callers deferring a C callback onto the main actor use this as a
    /// liveness check, and the residual risk is ABA: a freed surface pointer
    /// reissued to a *new* surface registers under the same address, so the
    /// lookup succeeds and answers about the wrong surface. The consequences
    /// are bounded and both preferable to what they replace — a title
    /// notification posted against the wrong workstream (cosmetic, and it
    /// self-corrects on the next title change) and a config update applied to
    /// a surface that is genuinely live and genuinely wants it. Neither
    /// touches freed memory, which is the point.
    @MainActor
    static func view(for surface: ghostty_surface_t) -> TerminalView? {
        surfaceRegistry[surface]
    }

    /// The object at `userdata`, if it is still one of `live`.
    ///
    /// A pointer handed to a C callback may already be freed by the time a
    /// deferred block runs, so this compares `userdata` against the addresses
    /// of objects known to be alive and never dereferences it. Generic over
    /// `AnyObject` so the comparison can be tested without a live
    /// `ghostty_app_t` to make real surfaces from.
    nonisolated static func liveObject<V: AnyObject>(
        at userdata: UnsafeMutableRawPointer,
        among live: some Sequence<V>
    ) -> V? {
        live.first { Unmanaged.passUnretained($0).toOpaque() == userdata }
    }

    /// Stays `nonisolated(unsafe)`: `completeClipboardRead` reads it from a
    /// nonisolated C callback. That read is safe for a different reason than
    /// the registry's — the clipboard callbacks reach the main thread
    /// synchronously, so nothing can free the surface underneath them.
    private(set) nonisolated(unsafe) var surface: ghostty_surface_t?
    /// A focus claim made on attach that has not been resolved yet, holding
    /// whether the container was fresh. See `requestFocusOnAttach`.
    fileprivate(set) var pendingFocusClaim: Bool?
    /// The id of the *surface* this view hosts, which is the workstream's id
    /// only for the Coding Agent tab — every other surface is derived from it.
    ///
    /// `.terminalTitleChanged` posts this value and its receiver keys tab titles
    /// by surface id, so the field has to keep meaning that. Activity needs the
    /// *workstream*, which is what `activityOwner` is for.
    var workstreamID: UUID?
    /// Resolves the workstream that owns this surface, for `.terminalActivity`.
    ///
    /// Set by `TerminalSurfaceCache`, which is the only thing that makes a
    /// `TerminalView` and the only thing that can answer the question: a surface
    /// id is derived from its workstream's (`derivedUUID`) and cannot be
    /// inverted. Both receivers of `.terminalActivity` key by *workstream* id —
    /// the sidebar's Recent ordering and the container's worktree-state
    /// refresh — so posting `workstreamID` matched nothing but the Coding Agent
    /// tab, and an hour's work in a terminal tab moved nothing.
    var activityOwner: (@MainActor () -> UUID?)?
    /// Last logical (point) size reported to the surface. Stored so
    /// `viewDidChangeBackingProperties` can re-report the correct framebuffer
    /// size after a scale factor change.
    private var contentSize: CGSize = .zero
    private var trackingArea: NSTrackingArea?
    private var markedText = NSMutableAttributedString()
    private var keyTextAccumulator: [String]?
    private var activityDebounceWork: DispatchWorkItem?

    /// Characters that need backslash-escaping when dropping paths into a terminal.
    private static let shellEscapeCharacters = "\\ ()[]{}<>\"'`!#$&;|*?\t"

    /// Escape shell-sensitive characters so dropped paths are safe in a live terminal buffer.
    private static func shellEscape(_ str: String) -> String {
        var result = str
        for char in shellEscapeCharacters {
            result = result.replacingOccurrences(of: String(char), with: "\\\(char)")
        }
        return result
    }

    private static let dropTypes: Set<NSPasteboard.PasteboardType> = [
        .string,
        .fileURL,
        .URL,
    ]

    init(app: ghostty_app_t, workingDirectory: String? = nil, command: String? = nil, initialInput: String? = nil, environmentVars: [String: String] = [:]) {
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))

        wantsLayer = true
        layer?.isOpaque = true

        registerForDraggedTypes(Array(Self.dropTypes))

        var config = ghostty_surface_config_new()
        config.userdata = Unmanaged.passUnretained(self).toOpaque()
        config.platform_tag = GHOSTTY_PLATFORM_MACOS
        config.platform = ghostty_platform_u(
            macos: ghostty_platform_macos_s(
                nsview: Unmanaged.passUnretained(self).toOpaque()
            )
        )
        config.scale_factor = Double(NSScreen.main?.backingScaleFactor ?? 2.0)
        config.font_size = 0 // inherit from ghostty config
        // Always on: the surface should hold its output after the command
        // exits, so a failure is readable rather than a pane that vanishes.
        config.wait_after_command = true
        config.context = GHOSTTY_SURFACE_CONTEXT_WINDOW

        // Heap-allocate C strings for env vars so pointers remain valid until surface creation.
        var cStringPool: [UnsafeMutablePointer<CChar>] = []
        defer { cStringPool.forEach { free($0) } }
        var cEnvVars = environmentVars.map { key, value -> ghostty_env_var_s in
            let cKey = strdup(key)!
            let cValue = strdup(value)!
            cStringPool.append(cKey)
            cStringPool.append(cValue)
            return ghostty_env_var_s(key: UnsafePointer(cKey), value: UnsafePointer(cValue))
        }

        // Use nested withCString to keep all C strings alive during surface creation
        let createSurface = { (cfg: inout ghostty_surface_config_s) in
            self.surface = ghostty_surface_new(app, &cfg)
        }

        cEnvVars.withUnsafeMutableBufferPointer { envBuf in
            config.env_vars = envBuf.baseAddress
            config.env_var_count = envBuf.count

            func applyAndCreate(_ cfg: inout ghostty_surface_config_s) {
                if let workingDirectory {
                    workingDirectory.withCString { wdPtr in
                        cfg.working_directory = wdPtr
                        if let command {
                            command.withCString { cmdPtr in
                                cfg.command = cmdPtr
                                if let initialInput {
                                    initialInput.withCString { iiPtr in
                                        cfg.initial_input = iiPtr
                                        createSurface(&cfg)
                                    }
                                } else {
                                    createSurface(&cfg)
                                }
                            }
                        } else if let initialInput {
                            initialInput.withCString { iiPtr in
                                cfg.initial_input = iiPtr
                                createSurface(&cfg)
                            }
                        } else {
                            createSurface(&cfg)
                        }
                    }
                } else if let command {
                    command.withCString { cmdPtr in
                        cfg.command = cmdPtr
                        createSurface(&cfg)
                    }
                } else {
                    createSurface(&cfg)
                }
            }

            applyAndCreate(&config)
        }

        guard let surface else {
            logger.error("ghostty_surface_new failed")
            return
        }

        Self.surfaceRegistry[surface] = self
        updateTrackingAreas()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Free the ghostty surface and remove the view from the registry.
    ///
    /// **Mandatory, not an optimisation.** `surfaceRegistry` holds every view
    /// with a live surface strongly, so a view dropped from its owner without
    /// this never deinits and its surface — a process and a Metal layer — leaks
    /// for the life of the app. There is deliberately no `deinit` free: it
    /// could only run once `surface` is already nil, so it was dead code that
    /// read like a safety net.
    func destroy() {
        guard let surface else { return }
        Self.surfaceRegistry.removeValue(forKey: surface)
        ghostty_surface_free(surface)
        self.surface = nil
    }

    /// Whether this surface refuses input.
    ///
    /// A verification check's terminal is something to read, not to type into:
    /// the command is Atelier's wrapper and a keystroke reaching it would at best
    /// corrupt the check's own stdin and at worst answer the "Press any key to
    /// close the terminal" prompt Ghostty prints under `wait_after_command`,
    /// destroying the output the row exists to show.
    ///
    /// Input only. Selection, copy, scrollback and focus all still work, which is
    /// why this is a flag on the write paths rather than `acceptsFirstResponder`
    /// returning false — a surface that cannot be focused cannot be selected from
    /// the keyboard either.
    var isReadOnly = false

    // MARK: - View lifecycle

    override var acceptsFirstResponder: Bool {
        true
    }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result, let surface {
            ghostty_surface_set_focus(surface, true)
        }
        return result
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result, let surface {
            ghostty_surface_set_focus(surface, false)
        }
        return result
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if pendingFocusClaim != nil {
            DispatchQueue.main.async { [weak self] in self?.resolvePendingFocusClaim() }
        }
        guard let surface else { return }

        if let screen = window?.screen {
            ghostty_surface_set_display_id(surface, screen.displayID)
        }

        // Use backingScaleFactor directly here — the frame may still be the
        // init placeholder (800×600) before Auto Layout runs, so deriving
        // scale via convertToBacking(frame) would be unreliable.
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        ghostty_surface_set_content_scale(surface, scale, scale)

        if let window {
            layer?.contentsScale = window.backingScaleFactor
        }

        // Defer size reporting to let Auto Layout settle first.
        // Without this, surfaces added dynamically (e.g., new terminal splits)
        // report the init frame (800x600) instead of their actual layout size.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let size = bounds.size
            if size.width > 0, size.height > 0 {
                notifySizeChanged(size)
            }
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()

        if let window {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.contentsScale = window.backingScaleFactor
            CATransaction.commit()
        }

        guard let surface else { return }

        let fbFrame = convertToBacking(frame)
        let xScale = frame.size.width > 0 ? fbFrame.size.width / frame.size.width : 1.0
        let yScale = frame.size.height > 0 ? fbFrame.size.height / frame.size.height : 1.0
        ghostty_surface_set_content_scale(surface, xScale, yScale)

        // Scale changed so the framebuffer size changed — re-report.
        if contentSize.width > 0, contentSize.height > 0 {
            reportSizeToSurface(contentSize)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        notifySizeChanged(newSize)
    }

    override func updateTrackingAreas() {
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    func setVisible(_ visible: Bool) {
        guard let surface else { return }
        ghostty_surface_set_occlusion(surface, visible)
    }

    /// Notify the Ghostty surface of a size change, skipping if the size
    /// hasn't changed. Uses `convertToBacking()` for robust coordinate
    /// conversion, matching Ghostty's own `sizeDidChange()` implementation.
    func notifySizeChanged(_ size: CGSize) {
        guard size != contentSize else { return }
        contentSize = size
        reportSizeToSurface(size)
    }

    /// Push the framebuffer size to Ghostty unconditionally (no dedup).
    private func reportSizeToSurface(_ size: CGSize) {
        guard let surface else { return }
        let scaledSize = convertToBacking(size)
        let w = UInt32(scaledSize.width)
        let h = UInt32(scaledSize.height)
        guard w > 0, h > 0 else { return }
        ghostty_surface_set_size(surface, w, h)
    }

    func surfaceClosed() {
        NotificationCenter.default.post(name: .terminalSurfaceClosed, object: self)
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        guard !isReadOnly else { return }
        guard let surface else {
            interpretKeyEvents([event])
            return
        }

        let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS

        // Ask Ghostty for translated modifiers (handles macos-option-as-alt config).
        // When option-as-alt is enabled, this strips .option so interpretKeyEvents
        // produces the base character instead of a composed one (e.g., Option+Backspace
        // sends ESC+DEL instead of a special character).
        let translationModsGhostty = Self.ghosttyModsToFlags(
            ghostty_surface_key_translation_mods(
                surface,
                Self.flagsToGhosttyMods(event.modifierFlags)
            )
        )

        let translationEvent: NSEvent
        if translationModsGhostty == event.modifierFlags.intersection([.shift, .control, .option, .command]) {
            translationEvent = event
        } else {
            var translationMods = event.modifierFlags
            for flag in [NSEvent.ModifierFlags.shift, .control, .option, .command] {
                if translationModsGhostty.contains(flag) {
                    translationMods.insert(flag)
                } else {
                    translationMods.remove(flag)
                }
            }
            translationEvent = NSEvent.keyEvent(
                with: event.type,
                location: event.locationInWindow,
                modifierFlags: translationMods,
                timestamp: event.timestamp,
                windowNumber: event.windowNumber,
                context: nil,
                characters: event.characters(byApplyingModifiers: translationMods) ?? "",
                charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
                isARepeat: event.isARepeat,
                keyCode: event.keyCode
            ) ?? event
        }

        // Use interpretKeyEvents to handle text composition (IME, dead keys, etc).
        // keyTextAccumulator collects text produced by insertText calls during this.
        keyTextAccumulator = []
        defer { keyTextAccumulator = nil }

        // Track whether we were already composing before this event so we can
        // detect when a dead key / IME composition ends.
        let markedTextBefore = markedText.length > 0

        interpretKeyEvents([translationEvent])

        // Sync preedit state with libghostty so it can render the compose
        // indicator. Only clear a previous preedit if we had one before.
        syncPreedit(clearIfNeeded: markedTextBefore)

        if let textList = keyTextAccumulator, !textList.isEmpty {
            // Composition resolved — send the composed text as real input.
            for text in textList {
                _ = sendKeyEvent(action, event: event, text: text)
            }
        } else {
            // No composed text. Mark as composing if we're in a preedit state
            // or just exited one (e.g. backspace cancelling a dead key).
            let text = Self.ghosttyCharacters(for: translationEvent)
            _ = sendKeyEvent(
                action, event: event, text: text,
                composing: markedText.length > 0 || markedTextBefore
            )
        }

        reportActivity()
    }

    /// Debounced activity notification (at most once per 30 seconds).
    ///
    /// Posts the *workstream* id. The surface id stands in when `activityOwner`
    /// claims nothing, which is the state the two receivers already ignore — and
    /// it is what keeps the Coding Agent surface reporting before its workstream
    /// has a model, since there the two ids are the same one.
    private func reportActivity() {
        guard let target = activityOwner?() ?? workstreamID else { return }
        guard activityDebounceWork == nil else { return }
        NotificationCenter.default.post(name: .terminalActivity, object: target)
        let work = DispatchWorkItem { [weak self] in
            self?.activityDebounceWork = nil
        }
        activityDebounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
    }

    override func keyUp(with event: NSEvent) {
        _ = sendKeyEvent(GHOSTTY_ACTION_RELEASE, event: event)
    }

    override func flagsChanged(with event: NSEvent) {
        let mod: UInt32
        switch event.keyCode {
        case 0x39: mod = GHOSTTY_MODS_CAPS.rawValue
        case 0x38, 0x3C: mod = GHOSTTY_MODS_SHIFT.rawValue
        case 0x3B, 0x3E: mod = GHOSTTY_MODS_CTRL.rawValue
        case 0x3A, 0x3D: mod = GHOSTTY_MODS_ALT.rawValue
        case 0x37, 0x36: mod = GHOSTTY_MODS_SUPER.rawValue
        default: return
        }

        // Don't send modifier events during IME composition.
        if hasMarkedText() {
            return
        }

        let mods = Self.eventMods(event)

        // If the modifier bit is active it might be a press — but we
        // also check the device-specific mask so that releasing one side
        // of a modifier while the other side is held is correctly
        // detected as a release.
        var action = GHOSTTY_ACTION_RELEASE
        if mods.rawValue & mod != 0 {
            let sidePressed: Bool = switch event.keyCode {
            case 0x38:
                event.modifierFlags.rawValue
                    & UInt(NX_DEVICELSHIFTKEYMASK) != 0
            case 0x3C:
                event.modifierFlags.rawValue
                    & UInt(NX_DEVICERSHIFTKEYMASK) != 0
            case 0x3B:
                event.modifierFlags.rawValue
                    & UInt(NX_DEVICELCTLKEYMASK) != 0
            case 0x3E:
                event.modifierFlags.rawValue
                    & UInt(NX_DEVICERCTLKEYMASK) != 0
            case 0x3A:
                event.modifierFlags.rawValue
                    & UInt(NX_DEVICELALTKEYMASK) != 0
            case 0x3D:
                event.modifierFlags.rawValue
                    & UInt(NX_DEVICERALTKEYMASK) != 0
            case 0x37:
                event.modifierFlags.rawValue
                    & UInt(NX_DEVICELCMDKEYMASK) != 0
            case 0x36:
                event.modifierFlags.rawValue
                    & UInt(NX_DEVICERCMDKEYMASK) != 0
            default:
                true
            }
            if sidePressed {
                action = GHOSTTY_ACTION_PRESS
            }
        }

        _ = sendKeyEvent(action, event: event)
    }

    /// Build and send a ghostty_input_key_s from an NSEvent.
    private func sendKeyEvent(
        _ action: ghostty_input_action_e,
        event: NSEvent,
        text: String? = nil,
        composing: Bool = false
    ) -> Bool {
        guard let surface else { return false }

        var keyEv = ghostty_input_key_s()
        keyEv.action = action
        keyEv.keycode = UInt32(event.keyCode)
        keyEv.mods = Self.eventMods(event)

        // ctrl and command don't contribute to text translation
        let consumedFlags = event.modifierFlags.subtracting([.control, .command])
        keyEv.consumed_mods = Self.flagsToGhosttyMods(consumedFlags)

        // Unshifted codepoint: the character with NO modifiers applied.
        // Must use byApplyingModifiers([]) not charactersIgnoringModifiers,
        // because the latter still changes behavior with ctrl pressed.
        keyEv.unshifted_codepoint = 0
        if event.type == .keyDown || event.type == .keyUp {
            if let chars = event.characters(byApplyingModifiers: []),
               let codepoint = chars.unicodeScalars.first
            {
                keyEv.unshifted_codepoint = codepoint.value
            }
        }

        keyEv.text = nil
        keyEv.composing = composing

        // For text, only pass it if it's not a control character (>= 0x20).
        // Ghostty's KeyEncoder handles ctrl character mapping internally.
        if let text, !text.isEmpty,
           let firstByte = text.utf8.first, firstByte >= 0x20
        {
            return text.withCString { ptr in
                keyEv.text = ptr
                return ghostty_surface_key(surface, keyEv)
            }
        } else {
            return ghostty_surface_key(surface, keyEv)
        }
    }

    /// Returns text suitable for ghostty key events.
    /// For control characters, strips the ctrl modifier so ghostty can handle encoding.
    private static func ghosttyCharacters(for event: NSEvent) -> String? {
        guard let characters = event.characters else { return nil }

        if characters.count == 1, let scalar = characters.unicodeScalars.first {
            // Control character: return the char without ctrl applied
            if scalar.value < 0x20 {
                return event.characters(byApplyingModifiers: event.modifierFlags.subtracting(.control))
            }
            // Private Use Area: function keys, no text
            if scalar.value >= 0xF700, scalar.value <= 0xF8FF {
                return nil
            }
        }

        return characters
    }

    func insertText(_ string: Any, replacementRange _: NSRange) {
        guard !isReadOnly else { return }
        guard NSApp.currentEvent != nil else { return }

        let chars: String
        switch string {
        case let v as NSAttributedString: chars = v.string
        case let v as String: chars = v
        default: return
        }

        // If insertText is called, our preedit must be over.
        unmarkText()

        if var acc = keyTextAccumulator {
            acc.append(chars)
            keyTextAccumulator = acc
            return
        }

        // Direct text input outside of keyDown
        guard let surface else { return }
        chars.withCString { ptr in
            ghostty_surface_text(surface, ptr, UInt(chars.utf8.count))
        }
    }

    func setMarkedText(_ string: Any, selectedRange _: NSRange, replacementRange _: NSRange) {
        switch string {
        case let v as NSAttributedString: markedText = NSMutableAttributedString(attributedString: v)
        case let v as String: markedText = NSMutableAttributedString(string: v)
        default: return
        }
        // If we're not inside a keyDown, sync immediately. This handles external
        // preedit updates, e.g. changing keyboard layout while composing.
        if keyTextAccumulator == nil {
            syncPreedit()
        }
    }

    func unmarkText() {
        guard markedText.length > 0 else { return }
        markedText.mutableString.setString("")
        // Notify libghostty the preedit ended (e.g. app-switch triggering
        // commitComposition, or a programmatic unmark from an input method).
        syncPreedit()
    }

    func selectedRange() -> NSRange {
        NSRange(location: NSNotFound, length: 0)
    }

    func markedRange() -> NSRange {
        guard markedText.length > 0 else {
            return NSRange(location: NSNotFound, length: 0)
        }
        return NSRange(location: 0, length: markedText.length)
    }

    func hasMarkedText() -> Bool {
        markedText.length > 0
    }

    func attributedSubstring(forProposedRange _: NSRange, actualRange _: NSRangePointer?) -> NSAttributedString? {
        nil
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        []
    }

    func firstRect(forCharacterRange _: NSRange, actualRange _: NSRangePointer?) -> NSRect {
        guard let surface else { return .zero }
        var x: Double = 0, y: Double = 0, w: Double = 0, h: Double = 0
        ghostty_surface_ime_point(surface, &x, &y, &w, &h)
        let point = window?.convertPoint(toScreen: convert(NSPoint(x: x, y: y), to: nil)) ?? .zero
        return NSRect(x: point.x, y: point.y, width: w, height: h)
    }

    func characterIndex(for _: NSPoint) -> Int {
        0
    }

    override func doCommand(by _: Selector) {
        // Let the input system handle commands we don't care about
    }

    /// Sync the preedit (dead key / IME compose) state with libghostty.
    private func syncPreedit(clearIfNeeded: Bool = true) {
        guard let surface else { return }
        if markedText.length > 0 {
            let str = markedText.string
            let len = str.utf8CString.count
            if len > 0 {
                str.withCString { ptr in
                    ghostty_surface_preedit(surface, ptr, UInt(len - 1))
                }
            }
        } else if clearIfNeeded {
            ghostty_surface_preedit(surface, nil, 0)
        }
    }

    // MARK: - Drag and drop

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let types = sender.draggingPasteboard.types else { return [] }
        guard types.contains(where: { Self.dropTypes.contains($0) }) else { return [] }
        return .copy
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard !isReadOnly else { return false }
        let pb = sender.draggingPasteboard

        let content: String? = if let url = pb.string(forType: .URL) {
            Self.shellEscape(url)
        } else if let urls = pb.readObjects(forClasses: [NSURL.self]) as? [URL], !urls.isEmpty {
            urls
                .map { Self.shellEscape($0.path) }
                .joined(separator: " ")
        } else if let str = pb.string(forType: .string) {
            str
        } else {
            nil
        }

        guard let content, let surface else { return false }
        content.withCString { ptr in
            ghostty_surface_text(surface, ptr, UInt(content.utf8.count))
        }
        return true
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        // Claim first responder so this surface gets keyboard input
        window?.makeFirstResponder(self)
        guard let surface else { return }
        let mods = Self.eventMods(event)
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, mods)
    }

    override func mouseUp(with event: NSEvent) {
        guard let surface else { return }
        let mods = Self.eventMods(event)
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, mods)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let surface else { return }
        let mods = Self.eventMods(event)
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, mods)
    }

    override func rightMouseUp(with event: NSEvent) {
        guard let surface else { return }
        let mods = Self.eventMods(event)
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT, mods)
    }

    override func mouseMoved(with event: NSEvent) {
        guard let surface else { return }
        let point = Self.ghosttyMousePoint(from: event.locationInWindow, in: self)
        let mods = Self.eventMods(event)
        ghostty_surface_mouse_pos(surface, point.x, point.y, mods)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let surface else { return }
        let point = Self.ghosttyMousePoint(from: event.locationInWindow, in: self)
        let mods = Self.eventMods(event)
        ghostty_surface_mouse_pos(surface, point.x, point.y, mods)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let surface else { return }
        var x = event.scrollingDeltaX
        var y = event.scrollingDeltaY
        let precision = event.hasPreciseScrollingDeltas

        if precision {
            x *= 2
            y *= 2
        }

        // Pack scroll mods matching ghostty's expectations:
        // bit 0 = precision, bits 1-3 = momentum phase
        var scrollMods: Int32 = 0
        if precision {
            scrollMods |= (1 << 0)
        }
        scrollMods |= Int32(Self.momentumValue(event.momentumPhase)) << 1
        ghostty_surface_mouse_scroll(surface, x, y, scrollMods)
    }

    private static func momentumValue(_ phase: NSEvent.Phase) -> UInt8 {
        switch phase {
        case .began: 1
        case .stationary: 2
        case .changed: 3
        case .ended: 4
        case .cancelled: 5
        case .mayBegin: 6
        default: 0
        }
    }

    // MARK: - Modifier translation

    private static func eventMods(_ event: NSEvent) -> ghostty_input_mods_e {
        flagsToGhosttyMods(event.modifierFlags)
    }

    static func ghosttyMousePoint(from windowPoint: NSPoint, in view: NSView) -> NSPoint {
        let point = view.convert(windowPoint, from: nil)
        return NSPoint(x: point.x, y: view.frame.height - point.y)
    }

    private static func flagsToGhosttyMods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
        var mods = GHOSTTY_MODS_NONE.rawValue
        if flags.contains(.shift) {
            mods |= GHOSTTY_MODS_SHIFT.rawValue
        }
        if flags.contains(.control) {
            mods |= GHOSTTY_MODS_CTRL.rawValue
        }
        if flags.contains(.option) {
            mods |= GHOSTTY_MODS_ALT.rawValue
        }
        if flags.contains(.command) {
            mods |= GHOSTTY_MODS_SUPER.rawValue
        }
        if flags.contains(.capsLock) {
            mods |= GHOSTTY_MODS_CAPS.rawValue
        }

        // Sided modifier detection for option-as-alt left/right distinction
        let rawFlags = flags.rawValue
        if rawFlags & UInt(NX_DEVICERSHIFTKEYMASK) != 0 {
            mods |= GHOSTTY_MODS_SHIFT_RIGHT.rawValue
        }
        if rawFlags & UInt(NX_DEVICERCTLKEYMASK) != 0 {
            mods |= GHOSTTY_MODS_CTRL_RIGHT.rawValue
        }
        if rawFlags & UInt(NX_DEVICERALTKEYMASK) != 0 {
            mods |= GHOSTTY_MODS_ALT_RIGHT.rawValue
        }
        if rawFlags & UInt(NX_DEVICERCMDKEYMASK) != 0 {
            mods |= GHOSTTY_MODS_SUPER_RIGHT.rawValue
        }

        return ghostty_input_mods_e(rawValue: mods)
    }

    /// Convert ghostty mods back to NSEvent.ModifierFlags.
    private static func ghosttyModsToFlags(_ mods: ghostty_input_mods_e) -> NSEvent.ModifierFlags {
        var flags = NSEvent.ModifierFlags(rawValue: 0)
        if mods.rawValue & GHOSTTY_MODS_SHIFT.rawValue != 0 {
            flags.insert(.shift)
        }
        if mods.rawValue & GHOSTTY_MODS_CTRL.rawValue != 0 {
            flags.insert(.control)
        }
        if mods.rawValue & GHOSTTY_MODS_ALT.rawValue != 0 {
            flags.insert(.option)
        }
        if mods.rawValue & GHOSTTY_MODS_SUPER.rawValue != 0 {
            flags.insert(.command)
        }
        return flags
    }
}

extension TerminalView: @preconcurrency NSTextInputClient {}

// MARK: - NSScreen display ID helper

extension NSScreen {
    var displayID: UInt32 {
        guard let screenNumber = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return 0
        }
        return screenNumber.uint32Value
    }
}

// MARK: - Focus on attach

extension TerminalView {
    /// Ask for the keyboard because this view was just attached to a container.
    ///
    /// Resolved one runloop turn later, and again from `viewDidMoveToWindow` if
    /// the view had no window yet. This is the only claim that is retried: the
    /// old code claimed on every `updateNSView`, which was a retry loop by
    /// accident, and the first attach at launch depended on it.
    func requestFocusOnAttach(isFreshContainer: Bool) {
        pendingFocusClaim = isFreshContainer
        DispatchQueue.main.async { [weak self] in self?.resolvePendingFocusClaim() }
    }

    func resolvePendingFocusClaim() {
        guard let isFreshContainer = pendingFocusClaim else { return }
        let responderIsFieldEditor = (window?.firstResponder as? NSTextView)?.isFieldEditor == true
        switch TerminalFocusPolicy.attachDecision(
            isFreshContainer: isFreshContainer,
            isInWindow: window != nil,
            responderIsFieldEditor: responderIsFieldEditor
        ) {
        case .claim:
            pendingFocusClaim = nil
            window?.makeFirstResponder(self)
        case .waitForWindow:
            return
        case .skip:
            pendingFocusClaim = nil
        }
    }
}

/// When a terminal surface's view takes the keyboard without being asked.
///
/// Only on attach — the surface moving into a container — and only for a call
/// site passing `isFocused: true`. Agent and terminal tabs do; the Execution
/// tab's process-compose terminal passes `false` and never claims.
///
/// The two bail-outs are deliberately different. **No window yet** keeps the
/// claim pending, because that is launch or a fresh workstream and the view will
/// arrive in a moment. **A text field has the keyboard** drops the claim for
/// good, but only for a *replacement* — a respawn or retry under a container
/// that already held a view, which happens behind the user's back while they
/// may be typing a rename. A *fresh* container is the user navigating (a tab
/// or workstream switch, often from the palette, whose own field still has the
/// keyboard at that moment), so it claims regardless; collapsing the two would
/// either strand the keyboard after a palette command or steal it mid-rename.
enum TerminalFocusPolicy {
    enum Decision: Equatable {
        case claim
        case waitForWindow
        case skip
    }

    static func attachDecision(isFreshContainer: Bool, isInWindow: Bool, responderIsFieldEditor: Bool) -> Decision {
        guard isInWindow else { return .waitForWindow }
        if !isFreshContainer, responderIsFieldEditor {
            return .skip
        }
        return .claim
    }
}
