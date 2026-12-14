// ABOUTME: Tests for Whisper.DictationController: phase transitions, tail audio, delivery by target, errors.
// ABOUTME: Fakes stand in for the transcriber, the microphone and the terminal surfaces.

@testable import Atelier
import AVFoundation
import Combine
import XCTest

/// Prepare is held open until `releasePrepare` when `holdPrepare` is set; transcribe returns queued results.
private final class FakeTranscriber: WhisperTranscribing, @unchecked Sendable {
    private let lock = NSLock()
    private var _transcribed: [[Float]] = []
    private var _prepareCalls = 0
    private var results: [Result<String, any Error>] = []
    private var partialResults: [Result<String, any Error>] = []
    private var _log: [String] = []
    private var heldPrepare: CheckedContinuation<Void, any Error>?
    private var _holdPrepare = false
    private var _prepareError: (any Error)?
    /// Returned once the queue is empty, so partials have something to show.
    var fallback = "partial"

    var transcribed: [[Float]] {
        lock.withLock { _transcribed }
    }

    var prepareCalls: Int {
        lock.withLock { _prepareCalls }
    }

    var holdPrepare: Bool {
        get { lock.withLock { _holdPrepare } }
        set { lock.withLock { _holdPrepare = newValue } }
    }

    var prepareError: (any Error)? {
        get { lock.withLock { _prepareError } }
        set { lock.withLock { _prepareError = newValue } }
    }

    /// The final's result. Partials never take from this queue, so one
    /// firing on a short interval cannot consume what a test queued here.
    func enqueue(_ result: Result<String, any Error>) {
        lock.withLock { results.append(result) }
    }

    func enqueuePartial(_ result: Result<String, any Error>) {
        lock.withLock { partialResults.append(result) }
    }

    /// "prepare", "partial" and "final", in call order.
    var log: [String] {
        lock.withLock { _log }
    }

    func prepare(modelPath _: String, tokenizerFolder _: String) async throws {
        let (hold, error) = lock.withLock { () -> (Bool, (any Error)?) in
            _prepareCalls += 1
            _log.append("prepare")
            return (_holdPrepare, _prepareError)
        }
        if let error {
            throw error
        }
        guard hold else { return }
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock { heldPrepare = continuation }
        }
    }

    private var _cancelPartialsCalls = 0
    private var _holdPartials = false
    private var heldPartials: [CheckedContinuation<Void, Never>] = []

    var cancelPartialsCalls: Int {
        lock.withLock { _cancelPartialsCalls }
    }

    /// Partials wait until `releasePartials`, so one is still in flight when
    /// the final returns — the timing the real queue produces when a
    /// preempted partial's error reaches the session after the final does.
    var holdPartials: Bool {
        get { lock.withLock { _holdPartials } }
        set { lock.withLock { _holdPartials = newValue } }
    }

    var heldPartialCount: Int {
        lock.withLock { heldPartials.count }
    }

    func releasePartials() {
        let held = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            defer { heldPartials = [] }
            return heldPartials
        }
        held.forEach { $0.resume() }
    }

    func cancelPartials() {
        lock.withLock { _cancelPartialsCalls += 1 }
    }

    func releasePrepare() {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
            defer { heldPrepare = nil }
            return heldPrepare
        }
        continuation?.resume()
    }

    func transcribe(_ samples: [Float], partial: Bool) async throws -> String {
        if partial, holdPartials {
            await withCheckedContinuation { continuation in
                lock.withLock { heldPartials.append(continuation) }
            }
        }
        let result = lock.withLock { () -> Result<String, any Error> in
            _transcribed.append(samples)
            _log.append(partial ? "partial" : "final")
            if partial {
                return partialResults.isEmpty ? .success(fallback) : partialResults.removeFirst()
            }
            return results.isEmpty ? .success(fallback) : results.removeFirst()
        }
        return try result.get()
    }
}

/// Records start/stop and hands the test the sample callback to drive.
private final class FakeCapture: WhisperAudioCapturing {
    var prepareCount = 0
    var startCount = 0
    var stopCount = 0
    var startError: (any Error)?
    var onSamples: (@MainActor ([Float], Float) -> Void)?
    /// Samples whose main-actor hop was already queued when the tap came off.
    var queuedOnStop: [Float]?

    func prepare() throws {
        prepareCount += 1
    }

    func start(onSamples: @escaping @MainActor ([Float], Float) -> Void) throws {
        if let startError {
            throw startError
        }
        startCount += 1
        self.onSamples = onSamples
    }

    func stop() {
        stopCount += 1
        if let late = queuedOnStop, let onSamples {
            queuedOnStop = nil
            Task { @MainActor in onSamples(late, 0.1) }
        }
    }

    @MainActor
    func emit(_ samples: [Float], level: Float = 0.5) {
        onSamples?(samples, level)
    }
}

@MainActor
private final class FakeDelivery: WhisperDelivering {
    enum Event: Equatable {
        case text(String, UUID)
        case returnKey(UUID)
        case typeAndSubmit(String, UUID)
    }

    var events: [Event] = []
    var live: Set<UUID> = []
    var deliverability: [UUID: PromptInjector.Deliverability] = [:]
    var lastWhileSafe: (@MainActor () -> Bool)?

    func hasLiveSurface(_ id: UUID) -> Bool {
        live.contains(id)
    }

    func sendText(_ text: String, to id: UUID) {
        events.append(.text(text, id))
    }

    func sendReturn(to id: UUID) {
        events.append(.returnKey(id))
    }

    func typeAndSubmit(_ text: String, into id: UUID, whileSafe: @escaping @MainActor () -> Bool) {
        events.append(.typeAndSubmit(text, id))
        lastWhileSafe = whileSafe
    }

    func agentDeliverability(_ id: UUID) -> PromptInjector.Deliverability {
        deliverability[id] ?? .midTurn
    }
}

private struct Boom: Error {}

@MainActor
final class WhisperDictationControllerTests: XCTestCase {
    private var transcriber: FakeTranscriber!
    private var capture: FakeCapture!
    private var delivery: FakeDelivery!
    private var defaults: UserDefaults!
    private var controller: Whisper.DictationController!
    private var phases: [Whisper.Phase] = []
    private var cancellables: Set<AnyCancellable> = []
    private var modelRoot: URL!
    private let pane = UUID()
    /// Read when each take makes its session. Long by default so a partial can
    /// never consume the transcript a test queued for the final pass.
    private var partialInterval: Duration = .seconds(60)
    private var micStatus: AVAuthorizationStatus = .authorized

    override func setUp() async throws {
        transcriber = FakeTranscriber()
        capture = FakeCapture()
        delivery = FakeDelivery()
        delivery.live = [pane]
        defaults = UserDefaults(suiteName: UUID().uuidString)
        modelRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = modelRoot.appendingPathComponent("openai_whisper-tiny")
        for name in Whisper.ModelCheck.components {
            try FileManager.default.createDirectory(
                at: model.appendingPathComponent("\(name).mlmodelc"),
                withIntermediateDirectories: true
            )
        }
        for file in ["tokenizer.json", "tokenizer_config.json"] {
            FileManager.default.createFile(atPath: model.appendingPathComponent(file).path, contents: Data("{}".utf8))
        }
        defaults.set(model.path, forKey: Whisper.Settings.modelPathKey)
        makeController()
    }

    override func tearDown() async throws {
        cancellables = []
        try? FileManager.default.removeItem(at: modelRoot)
    }

    /// Tail and settle waits are zero unless a test is about them.
    private func makeController(tailGrace: Duration = .zero, settleDelay: Duration = .zero, errorDisplay: Duration = .milliseconds(10)) {
        cancellables = []
        controller = Whisper.DictationController(
            transcriber: transcriber,
            capture: capture,
            delivery: delivery,
            defaults: defaults,
            errorDisplay: errorDisplay,
            tailGrace: tailGrace,
            settleDelay: settleDelay,
            microphoneAuthorization: { [unowned self] in micStatus },
            makeSession: { [unowned self] in Whisper.Session(transcriber: $0, partialInterval: partialInterval) }
        )
        phases = []
        controller.$phase.sink { [weak self] in self?.phases.append($0) }.store(in: &cancellables)
    }

    private func setSendOnRelease(_ on: Bool) {
        defaults.set(on, forKey: Whisper.Settings.sendOnReleaseKey)
    }

    /// Runs one take that has reached `.recording` and been released, with `final` as the transcript.
    private func take(_ target: Whisper.Target, final: String) async {
        transcriber.enqueue(.success(final))
        controller.holdBegan(target: target)
        await controller.preparation()
        capture.emit([0.1, 0.2])
        controller.holdEnded()
        await controller.settle()
    }

    /// Polls a condition the controller reaches through its own timers, for at most a second.
    private func eventually(_ condition: @MainActor () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(1)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    // MARK: - Arming and the mic-live rule

    func testArmingUntilFirstBufferThenRecording() async {
        controller.holdBegan(target: .pane(surfaceID: pane, isAgent: false))
        await controller.preparation()
        XCTAssertEqual(controller.phase, .arming, "nothing is visible until the mic delivers audio")
        capture.emit([0.1])
        XCTAssertEqual(phases, [.idle, .arming, .recording])
        XCTAssertEqual(controller.level, 0.5)
    }

    func testFirstBufferWhilePreparingShowsPreparing() async {
        transcriber.holdPrepare = true
        controller.holdBegan(target: .pane(surfaceID: pane, isAgent: false))
        await eventually { self.transcriber.prepareCalls == 1 }
        capture.emit([0.1])
        XCTAssertEqual(controller.phase, .preparing)
        transcriber.releasePrepare()
        await controller.preparation()
        XCTAssertEqual(phases, [.idle, .arming, .preparing, .recording])
    }

    func testCancelBeforeFirstBufferNeverLeavesArming() async {
        controller.holdBegan(target: .pane(surfaceID: pane, isAgent: false))
        controller.holdCancelled()
        await controller.preparation()
        XCTAssertEqual(phases, [.idle, .arming, .idle])
        XCTAssertEqual(delivery.events, [])
        XCTAssertEqual(capture.stopCount, 1)
    }

    func testHoldWithInvalidModelShowsErrorAndDoesNotStartCapture() {
        defaults.set(modelRoot.appendingPathComponent("missing").path, forKey: Whisper.Settings.modelPathKey)
        controller.holdBegan(target: .pane(surfaceID: pane, isAgent: false))
        XCTAssertEqual(controller.phase, .error(Whisper.ModelCheck.Failure.notADirectory.message))
        XCTAssertEqual(capture.startCount, 0)
        XCTAssertEqual(transcriber.prepareCalls, 0)
    }

    // MARK: - Partials

    func testPartialsNeverReachDelivery() async {
        partialInterval = .milliseconds(5)
        transcriber.fallback = "live words"
        controller.holdBegan(target: .pane(surfaceID: pane, isAgent: false))
        await controller.preparation()
        capture.emit([0.1, 0.2])
        await eventually { self.controller.text == "live words" }
        XCTAssertEqual(controller.text, "live words")
        XCTAssertEqual(delivery.events, [])
    }

    // MARK: - Release

    func testSendOnReleaseAgentPaneUsesTypeAndSubmit() async {
        setSendOnRelease(true)
        delivery.deliverability[pane] = .ready
        await take(.pane(surfaceID: pane, isAgent: true), final: "fix the build")
        XCTAssertEqual(delivery.events, [.typeAndSubmit("fix the build", pane)])
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(controller.text, "")
        XCTAssertEqual(capture.stopCount, 1)
        XCTAssertEqual(delivery.lastWhileSafe?(), true, "the guard asks whether the agent is ready")
        delivery.deliverability[pane] = .midTurn
        XCTAssertEqual(delivery.lastWhileSafe?(), false)
    }

    /// Mid-turn still types: typeAndSubmit's guard fails, so the Returns are
    /// dropped, not held until the turn ends — the text sits in the agent's
    /// input unsubmitted.
    func testSendOnReleaseToAgentMidTurnStillTypes() async {
        setSendOnRelease(true)
        delivery.deliverability[pane] = .midTurn
        await take(.pane(surfaceID: pane, isAgent: true), final: "next step")
        XCTAssertEqual(delivery.events, [.typeAndSubmit("next step", pane)])
        XCTAssertEqual(controller.phase, .idle)
    }

    /// Typed input at a permission prompt can answer the prompt, so nothing
    /// is sent; the text stays on screen until dismissed, like a gone pane.
    func testSendOnReleaseToAgentAwaitingPermissionKeepsTextAndSendsNothing() async {
        setSendOnRelease(true)
        delivery.deliverability[pane] = .awaitingPermission
        await take(.pane(surfaceID: pane, isAgent: true), final: "rm the cache")
        XCTAssertEqual(delivery.events, [])
        let reason = Whisper.DictationController.ErrorReason.agentAwaitingPermission
        XCTAssertEqual(controller.phase, .error(reason.message))
        XCTAssertEqual(controller.text, "rm the cache")
        XCTAssertTrue(controller.holdsTextAfterError, "Esc and the backdrop dismiss it")
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(controller.phase, .error(reason.message), "it does not clear itself")
        controller.discard()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(controller.text, "")
    }

    /// A shell pane has no agent state to consult; it is never refused.
    func testSendOnReleaseNonAgentPaneIgnoresDeliverability() async {
        setSendOnRelease(true)
        delivery.deliverability[pane] = .awaitingPermission
        await take(.pane(surfaceID: pane, isAgent: false), final: "ls")
        XCTAssertEqual(delivery.events, [.text("ls", pane), .returnKey(pane)])
    }

    func testSendOnReleaseNonAgentPaneSendsExactlyOneReturn() async {
        setSendOnRelease(true)
        await take(.pane(surfaceID: pane, isAgent: false), final: "ls -la")
        XCTAssertEqual(delivery.events, [.text("ls -la", pane), .returnKey(pane)])
        XCTAssertEqual(controller.phase, .idle)
    }

    func testSendOnReleaseOffOpensEditingWithoutSending() async {
        await take(.pane(surfaceID: pane, isAgent: true), final: "hello there")
        XCTAssertEqual(controller.phase, .editing)
        XCTAssertEqual(controller.text, "hello there")
        XCTAssertEqual(controller.target, .pane(surfaceID: pane, isAgent: true))
        XCTAssertEqual(delivery.events, [])
    }

    func testTryItFieldKeepsTextAndGoesIdle() async {
        setSendOnRelease(true)
        await take(.tryItField, final: "testing")
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(controller.text, "testing")
        XCTAssertEqual(delivery.events, [])
    }

    /// The Settings caption reads `lastAttempt`; a Try-it take that heard
    /// something is the latest attempt, so an older error must not linger.
    func testSuccessfulTryItTakeClearsLastAttempt() async {
        defaults.set("No speech detected.", forKey: Whisper.Settings.lastAttemptKey)
        await take(.tryItField, final: "testing")
        XCTAssertEqual(defaults.string(forKey: Whisper.Settings.lastAttemptKey), "")
    }

    /// The Settings caption is where a Try-it take reports, so one that heard
    /// nothing says so there.
    func testEmptyTryItTakeRecordsNoSpeech() async {
        defaults.set("", forKey: Whisper.Settings.lastAttemptKey)
        await take(.tryItField, final: "  ")
        XCTAssertEqual(
            defaults.string(forKey: Whisper.Settings.lastAttemptKey),
            Whisper.DictationController.ErrorReason.noSpeech.message
        )
        XCTAssertEqual(controller.text, "")
    }

    /// A Try-it take leaves its final in `text` for the field to take. A pane
    /// take after it must not show that text under "Listening…".
    func testPaneHoldAfterTryItTakeStartsWithEmptyText() async {
        await take(.tryItField, final: "testing")
        controller.holdBegan(target: .pane(surfaceID: pane, isAgent: false))
        XCTAssertEqual(controller.phase, .arming)
        XCTAssertEqual(controller.text, "")
    }

    func testSuccessfulPaneTakeLeavesLastAttempt() async {
        defaults.set("No speech detected.", forKey: Whisper.Settings.lastAttemptKey)
        await take(.pane(surfaceID: pane, isAgent: false), final: "hello")
        XCTAssertEqual(defaults.string(forKey: Whisper.Settings.lastAttemptKey), "No speech detected.")
    }

    /// With Send on release off, an empty take used to open an empty editor
    /// that took the keyboard and dimmed the window. Nothing said is nothing
    /// done: no editor, and no warning either.
    func testReleaseWhileArmingIsAnEmptyFinal() async {
        controller.holdBegan(target: .pane(surfaceID: pane, isAgent: false))
        await controller.preparation()
        controller.holdEnded()
        await controller.settle()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(controller.text, "")
        XCTAssertNil(controller.target)
        XCTAssertEqual(transcriber.transcribed, [], "nothing was captured, so nothing is transcribed")
        XCTAssertEqual(capture.stopCount, 1)
    }

    /// A hold with nothing said is a no-op: no editor, no warning dot.
    func testEmptyFinalWithoutSendOnReleaseIsANoOp() async {
        defaults.set("", forKey: Whisper.Settings.lastAttemptKey)
        await take(.pane(surfaceID: pane, isAgent: false), final: "  ")
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(controller.text, "")
        XCTAssertNil(controller.target)
        XCTAssertEqual(defaults.string(forKey: Whisper.Settings.lastAttemptKey), "")
    }

    /// Continuing an edit, an empty take returns to the text being edited.
    func testEmptySecondTakeReturnsToTheEdit() async {
        await take(.pane(surfaceID: pane, isAgent: false), final: "hello")
        await take(.dictationClient, final: "  ")
        XCTAssertEqual(controller.phase, .editing)
        XCTAssertEqual(controller.text, "hello")
        controller.holdBegan(target: .dictationClient)
        await controller.preparation()
        controller.holdEnded()
        await controller.settle()
        XCTAssertEqual(controller.phase, .editing, "released while arming, too")
        XCTAssertEqual(controller.text, "hello")
    }

    // MARK: - Tail audio

    func testChunkDeliveredAfterReleaseIsIncludedInFinal() async {
        makeController(tailGrace: .milliseconds(1), settleDelay: .milliseconds(20))
        transcriber.enqueue(.success("done"))
        controller.holdBegan(target: .pane(surfaceID: pane, isAgent: false))
        await controller.preparation()
        capture.emit([1])
        controller.holdEnded()
        XCTAssertEqual(capture.stopCount, 0, "the mic stays live through the tail grace")
        XCTAssertEqual(controller.phase, .transcribing)
        capture.emit([2])
        capture.queuedOnStop = [3]
        await controller.settle()
        XCTAssertEqual(capture.stopCount, 1)
        XCTAssertEqual(transcriber.transcribed.last, [1, 2, 3])
    }

    func testHoldBeganWhileTakeIsEndingIsIgnored() async {
        makeController(tailGrace: .milliseconds(20))
        setSendOnRelease(true)
        transcriber.enqueue(.success("first"))
        controller.holdBegan(target: .pane(surfaceID: pane, isAgent: false))
        await controller.preparation()
        capture.emit([1])
        controller.holdEnded()
        let other = UUID()
        controller.holdBegan(target: .pane(surfaceID: other, isAgent: false))
        controller.holdEnded()
        await controller.settle()
        XCTAssertEqual(capture.startCount, 1)
        XCTAssertEqual(delivery.events, [.text("first", pane), .returnKey(pane)])
        XCTAssertEqual(controller.phase, .idle)
    }

    // MARK: - Esc

    /// Esc during a first take's transcribing reached the pane — interrupting
    /// the agent — and the transcript arrived anyway. It cancels the take.
    func testEscapeWhileTranscribingCancelsTheTake() async {
        makeController(tailGrace: .milliseconds(20))
        setSendOnRelease(true)
        transcriber.enqueue(.success("late words"))
        controller.holdBegan(target: .pane(surfaceID: pane, isAgent: false))
        await controller.preparation()
        capture.emit([1])
        controller.holdEnded()
        XCTAssertEqual(controller.phase, .transcribing)
        XCTAssertTrue(controller.cancelOnEscape(), "the Esc is used, so the monitor consumes it")
        await controller.settle()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(controller.text, "")
        XCTAssertEqual(delivery.events, [])
    }

    func testEscapeOutsideTranscribingIsNotUsed() async {
        XCTAssertFalse(controller.cancelOnEscape(), "idle")
        controller.holdBegan(target: .pane(surfaceID: pane, isAgent: false))
        await controller.preparation()
        XCTAssertFalse(controller.cancelOnEscape(), "arming")
        capture.emit([1])
        XCTAssertFalse(controller.cancelOnEscape(), "recording")
        XCTAssertEqual(controller.phase, .recording)
        controller.holdCancelled()
        await take(.pane(surfaceID: pane, isAgent: false), final: "words")
        XCTAssertEqual(controller.phase, .editing)
        XCTAssertFalse(controller.cancelOnEscape(), "editing: the client's own Esc discards")
        XCTAssertEqual(controller.phase, .editing)
    }

    // MARK: - Editing

    func testCommitSendsTextWithoutReturn() async {
        await take(.pane(surfaceID: pane, isAgent: false), final: "git status")
        controller.commit()
        XCTAssertEqual(delivery.events, [.text("git status", pane)])
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(controller.text, "")
        XCTAssertNil(controller.target)
    }

    func testDiscardSendsNothing() async {
        await take(.pane(surfaceID: pane, isAgent: false), final: "git status")
        controller.discard()
        XCTAssertEqual(delivery.events, [])
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(controller.text, "")
        XCTAssertNil(controller.target)
    }

    func testCommitGoesToKeyDownTargetAfterFocusChange() async {
        await take(.pane(surfaceID: pane, isAgent: false), final: "first")
        await take(.dictationClient, final: "second")
        XCTAssertEqual(controller.target, .pane(surfaceID: pane, isAgent: false))
        controller.commit()
        XCTAssertEqual(delivery.events, [.text("first second", pane)])
    }

    /// Enter sends no Return, but a permission prompt answers to a bare key
    /// (a digit picks an option), so typed text is held back here too.
    func testCommitToAgentAwaitingPermissionSendsNothingAndKeepsText() async {
        await take(.pane(surfaceID: pane, isAgent: true), final: "1 more thing")
        delivery.deliverability[pane] = .awaitingPermission
        controller.commit()
        XCTAssertEqual(delivery.events, [])
        XCTAssertEqual(controller.phase, .error(Whisper.DictationController.ErrorReason.agentAwaitingPermission.message))
        XCTAssertEqual(controller.text, "1 more thing")
        XCTAssertTrue(controller.holdsTextAfterError)
    }

    func testCommitToAgentMidTurnStillSends() async {
        await take(.pane(surfaceID: pane, isAgent: true), final: "later")
        delivery.deliverability[pane] = .midTurn
        controller.commit()
        XCTAssertEqual(delivery.events, [.text("later", pane)])
    }

    func testCommitToDeadSurfaceSendsNothingAndKeepsText() async {
        await take(.pane(surfaceID: pane, isAgent: false), final: "keep me")
        delivery.live = []
        controller.commit()
        XCTAssertEqual(delivery.events, [])
        XCTAssertEqual(controller.phase, .error(Whisper.DictationController.ErrorReason.paneGone.message))
        XCTAssertEqual(controller.text, "keep me")
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(controller.phase, .error(Whisper.DictationController.ErrorReason.paneGone.message),
                       "a gone pane does not auto-clear: the text is the user's to copy")
        controller.discard()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(controller.text, "")
    }

    func testSendOnReleaseToDeadSurfaceKeepsText() async {
        setSendOnRelease(true)
        delivery.live = []
        await take(.pane(surfaceID: pane, isAgent: false), final: "lost?")
        XCTAssertEqual(delivery.events, [])
        XCTAssertEqual(controller.phase, .error(Whisper.DictationController.ErrorReason.paneGone.message))
        XCTAssertEqual(controller.text, "lost?")
    }

    func testSecondTakeWhileEditingAppends() async {
        await take(.pane(surfaceID: pane, isAgent: false), final: "hello")
        await take(.dictationClient, final: "world")
        XCTAssertEqual(controller.phase, .editing)
        XCTAssertEqual(controller.text, "hello world")
    }

    func testCancelledSecondTakeKeepsEditingText() async {
        transcriber.fallback = "noise"
        await take(.pane(surfaceID: pane, isAgent: false), final: "hello")
        partialInterval = .milliseconds(5)
        controller.holdBegan(target: .dictationClient)
        await controller.preparation()
        capture.emit([0.3])
        await eventually { self.controller.text == "hello noise" }
        controller.holdCancelled()
        XCTAssertEqual(controller.phase, .editing)
        XCTAssertEqual(controller.text, "hello")
        XCTAssertEqual(controller.target, .pane(surfaceID: pane, isAgent: false))
        XCTAssertEqual(delivery.events, [])
    }

    /// A chord cancelling a second take in `.arming` must leave the edit's text
    /// untouched — not even reassigned to the same string — so the field the
    /// client kept up keeps its caret and the keystroke lands in it.
    func testCancelledSecondTakeInArmingDoesNotRewriteText() async {
        await take(.pane(surfaceID: pane, isAgent: false), final: "hello")
        var writes: [String] = []
        controller.$text.dropFirst().sink { writes.append($0) }.store(in: &cancellables)
        controller.holdBegan(target: .dictationClient)
        XCTAssertEqual(controller.phase, .arming)
        controller.holdCancelled()
        XCTAssertEqual(controller.phase, .editing)
        XCTAssertEqual(controller.text, "hello")
        XCTAssertEqual(writes, [], "text is published only when it changes")
    }

    // MARK: - Errors

    func testEmptyFinalWithSendOnReleaseIsANoOp() async {
        setSendOnRelease(true)
        await take(.pane(surfaceID: pane, isAgent: false), final: "  ")
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(delivery.events, [])
    }

    /// Words were on screen, so an empty final is a failed final, not
    /// silence: the words are kept, never dropped without a trace.
    func testEmptyFinalAfterAPartialWithSendOnReleaseKeepsThePartial() async {
        setSendOnRelease(true)
        await takeWithPartialThenFailedFinal(
            .pane(surfaceID: pane, isAgent: false), partial: "half a sentence", final: .success(" ")
        )
        XCTAssertEqual(controller.phase, .error(Whisper.DictationController.ErrorReason.noSpeech.message))
        XCTAssertEqual(controller.text, "half a sentence")
        XCTAssertTrue(controller.holdsTextAfterError)
        XCTAssertEqual(delivery.events, [])
    }

    func testEmptyFinalAfterAPartialOpensThePartialForEditing() async {
        await takeWithPartialThenFailedFinal(
            .pane(surfaceID: pane, isAgent: false), partial: "half a sentence", final: .success("")
        )
        XCTAssertEqual(controller.phase, .editing)
        XCTAssertEqual(controller.text, "half a sentence")
        XCTAssertEqual(delivery.events, [])
    }

    func testServiceErrorStopsCaptureAndShowsError() async {
        transcriber.enqueue(.failure(Whisper.ClientError.deadlineExceeded))
        controller.holdBegan(target: .pane(surfaceID: pane, isAgent: false))
        await controller.preparation()
        capture.emit([0.1])
        controller.holdEnded()
        await controller.settle()
        XCTAssertEqual(capture.stopCount, 1)
        XCTAssertEqual(
            controller.phase,
            .error(Whisper.DictationController.ErrorReason.client(.deadlineExceeded).message)
        )
        XCTAssertEqual(delivery.events, [])
    }

    // MARK: - A failed final after partials

    /// A partial that misses its deadline makes the client shut the service
    /// down, and the restarted service has no model. The final must load it
    /// again rather than fail with nothing loaded.
    func testFinalAfterAPartialLostTheServiceReprepares() async {
        partialInterval = .milliseconds(5)
        setSendOnRelease(true)
        transcriber.enqueuePartial(.failure(Whisper.ClientError.deadlineExceeded))
        transcriber.enqueue(.success("final words"))
        controller.holdBegan(target: .pane(surfaceID: pane, isAgent: false))
        await controller.preparation()
        capture.emit([0.1])
        await eventually { self.transcriber.log.filter { $0 == "partial" }.count >= 2 }
        controller.holdEnded()
        await controller.settle()
        XCTAssertEqual(transcriber.log.first, "prepare")
        XCTAssertEqual(Array(transcriber.log.suffix(2)), ["prepare", "final"], "the model is loaded again before the final")
        XCTAssertEqual(delivery.events, [.text("final words", pane), .returnKey(pane)])
    }

    func testFinalWithoutALostServiceDoesNotReprepare() async {
        partialInterval = .milliseconds(5)
        setSendOnRelease(true)
        transcriber.enqueue(.success("final words"))
        controller.holdBegan(target: .pane(surfaceID: pane, isAgent: false))
        await controller.preparation()
        capture.emit([0.1])
        await eventually { self.transcriber.log.contains("partial") }
        controller.holdEnded()
        await controller.settle()
        XCTAssertEqual(transcriber.prepareCalls, 1)
    }

    /// Run until a partial is on screen, then fail the final.
    private func takeWithPartialThenFailedFinal(
        _ target: Whisper.Target,
        partial: String,
        final: Result<String, any Error> = .failure(Whisper.ClientError.interrupted)
    ) async {
        partialInterval = .milliseconds(5)
        makeController()
        transcriber.fallback = partial
        transcriber.enqueue(final)
        controller.holdBegan(target: target)
        await controller.preparation()
        capture.emit([0.1])
        await eventually { self.controller.text.hasSuffix(partial) }
        controller.holdEnded()
        await controller.settle()
    }

    /// The final ends the take, and `endTake` cancels the session. A partial
    /// can still be in flight then; a cancel sent now would reach the service
    /// late and could drop the next take's first partial. A session closed by
    /// its final sends none.
    func testEndTakeAfterAFinalSendsNoPartialCancel() async {
        partialInterval = .milliseconds(5)
        setSendOnRelease(true)
        transcriber.holdPartials = true
        transcriber.enqueue(.success("final words"))
        controller.holdBegan(target: .pane(surfaceID: pane, isAgent: false))
        await controller.preparation()
        capture.emit([0.1])
        await eventually { self.transcriber.heldPartialCount == 1 }
        controller.holdEnded()
        await controller.settle()
        XCTAssertEqual(delivery.events, [.text("final words", pane), .returnKey(pane)])
        XCTAssertEqual(transcriber.cancelPartialsCalls, 0)
        transcriber.releasePartials()
    }

    /// Cancelling a take with a partial in flight is what the cancel is for.
    func testCancelledTakeWithAPartialInFlightSendsTheCancel() async {
        partialInterval = .milliseconds(5)
        transcriber.holdPartials = true
        controller.holdBegan(target: .pane(surfaceID: pane, isAgent: false))
        await controller.preparation()
        capture.emit([0.1])
        await eventually { self.transcriber.heldPartialCount == 1 }
        controller.holdCancelled()
        XCTAssertEqual(transcriber.cancelPartialsCalls, 1)
        transcriber.releasePartials()
    }

    func testFailedFinalKeepsThePartialInTheClient() async {
        await takeWithPartialThenFailedFinal(.pane(surfaceID: pane, isAgent: false), partial: "half a sentence")
        XCTAssertEqual(controller.phase, .editing)
        XCTAssertEqual(controller.text, "half a sentence")
        XCTAssertEqual(controller.target, .pane(surfaceID: pane, isAgent: false))
        XCTAssertEqual(
            defaults.string(forKey: Whisper.Settings.lastAttemptKey),
            Whisper.DictationController.ErrorReason.client(.interrupted).message,
            "Settings still says what went wrong"
        )
        XCTAssertEqual(delivery.events, [])
    }

    func testFailedFinalWithSendOnReleaseKeepsThePartialOnScreen() async {
        setSendOnRelease(true)
        await takeWithPartialThenFailedFinal(.pane(surfaceID: pane, isAgent: false), partial: "half a sentence")
        XCTAssertEqual(controller.phase, .error(Whisper.DictationController.ErrorReason.client(.interrupted).message))
        XCTAssertEqual(controller.text, "half a sentence")
        XCTAssertTrue(controller.holdsTextAfterError, "kept like a gone pane's, until dismissed")
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(controller.text, "half a sentence", "it does not clear itself")
        XCTAssertEqual(delivery.events, [])
        controller.discard()
        XCTAssertEqual(controller.phase, .idle)
    }

    func testFailedFinalOfASecondTakeKeepsItsPartial() async {
        await take(.pane(surfaceID: pane, isAgent: false), final: "hello")
        partialInterval = .milliseconds(5)
        transcriber.fallback = "world"
        transcriber.enqueue(.failure(Whisper.ClientError.interrupted))
        controller.holdBegan(target: .dictationClient)
        await controller.preparation()
        capture.emit([0.1])
        await eventually { self.controller.text == "hello world" }
        controller.holdEnded()
        await controller.settle()
        XCTAssertEqual(controller.phase, .editing)
        XCTAssertEqual(controller.text, "hello world")
        XCTAssertEqual(controller.target, .pane(surfaceID: pane, isAgent: false))
    }

    func testErrorDuringClientTakeRestoresEditingText() async {
        await take(.pane(surfaceID: pane, isAgent: false), final: "hello")
        transcriber.enqueue(.failure(Whisper.ClientError.interrupted))
        controller.holdBegan(target: .dictationClient)
        await controller.preparation()
        capture.emit([0.4])
        controller.holdEnded()
        await controller.settle()
        XCTAssertEqual(controller.phase, .error(Whisper.DictationController.ErrorReason.client(.interrupted).message))
        await eventually { self.controller.phase == .editing }
        XCTAssertEqual(controller.phase, .editing, "the error gives way to the text the user was editing")
        XCTAssertEqual(controller.text, "hello")
        XCTAssertEqual(controller.target, .pane(surfaceID: pane, isAgent: false))
        XCTAssertEqual(delivery.events, [])
    }

    func testRetryDuringClientTakeErrorKeepsEditedText() async {
        // A long display, so the retry lands inside the error window for certain.
        makeController(errorDisplay: .seconds(30))
        await take(.pane(surfaceID: pane, isAgent: false), final: "hello")
        transcriber.enqueue(.failure(Whisper.ClientError.interrupted))
        controller.holdBegan(target: .dictationClient)
        await controller.preparation()
        capture.emit([0.4])
        controller.holdEnded()
        await controller.settle()
        guard case .error = controller.phase else {
            return XCTFail("expected the failed take to show an error, got \(controller.phase)")
        }
        // Retried before errorDisplay elapses: the restore must not be lost.
        await take(.dictationClient, final: "again")
        XCTAssertEqual(controller.phase, .editing)
        XCTAssertEqual(controller.text, "hello again")
        XCTAssertEqual(controller.target, .pane(surfaceID: pane, isAgent: false))
    }

    func testClientHoldDuringPaneGoneAppendsToKeptText() async {
        await take(.pane(surfaceID: pane, isAgent: false), final: "hello")
        delivery.live = []
        controller.commit()
        XCTAssertEqual(controller.phase, .error(Whisper.DictationController.ErrorReason.paneGone.message))
        await take(.dictationClient, final: "more")
        XCTAssertEqual(controller.phase, .editing)
        XCTAssertEqual(controller.text, "hello more")
        XCTAssertEqual(controller.target, .pane(surfaceID: pane, isAgent: false))
    }

    func testPaneHoldDuringPaneGoneStartsFresh() async {
        await take(.pane(surfaceID: pane, isAgent: false), final: "hello")
        delivery.live = []
        controller.commit()
        let other = UUID()
        await take(.pane(surfaceID: other, isAgent: false), final: "fresh")
        XCTAssertEqual(controller.phase, .editing)
        XCTAssertEqual(controller.text, "fresh")
        XCTAssertEqual(controller.target, .pane(surfaceID: other, isAgent: false))
    }

    func testLevelIsNotPublishedAfterCaptureStops() async {
        makeController(settleDelay: .milliseconds(20))
        var levels: [Float] = []
        controller.$level.sink { levels.append($0) }.store(in: &cancellables)
        transcriber.enqueue(.success("done"))
        controller.holdBegan(target: .pane(surfaceID: pane, isAgent: false))
        await controller.preparation()
        capture.emit([1], level: 0.5)
        capture.queuedOnStop = [2]
        controller.holdEnded()
        await controller.settle()
        XCTAssertEqual(transcriber.transcribed.last, [1, 2], "the late hop still reaches the buffer")
        XCTAssertFalse(levels.contains(0.1), "a hop landing after the mic stopped must not move the level")
    }

    func testPrepareFailureStopsCaptureAndShowsError() async {
        transcriber.prepareError = Whisper.ClientError.service("bad weights")
        controller.holdBegan(target: .pane(surfaceID: pane, isAgent: false))
        await controller.preparation()
        XCTAssertEqual(capture.stopCount, 1)
        XCTAssertEqual(controller.phase, .error(Whisper.DictationController.ErrorReason.modelLoad("bad weights").message))
    }

    // MARK: - Microphone permission

    func testDeniedMicrophoneFailsWithoutStartingCaptureOrPreparing() {
        for status in [AVAuthorizationStatus.denied, .restricted] {
            micStatus = status
            makeController()
            controller.holdBegan(target: .pane(surfaceID: pane, isAgent: false))
            let message = Whisper.DictationController.ErrorReason.micPermission.message
            XCTAssertEqual(controller.phase, .error(message), "\(status.rawValue)")
            XCTAssertEqual(defaults.string(forKey: Whisper.Settings.lastAttemptKey), message)
            XCTAssertEqual(capture.startCount, 0)
            XCTAssertEqual(transcriber.prepareCalls, 0)
            controller.discard()
        }
    }

    /// macOS asks on the first start, so an undecided permission proceeds.
    func testUndeterminedMicrophoneProceeds() async {
        micStatus = .notDetermined
        makeController()
        controller.holdBegan(target: .pane(surfaceID: pane, isAgent: false))
        await controller.preparation()
        XCTAssertEqual(capture.startCount, 1)
        XCTAssertEqual(controller.phase, .arming)
    }

    // MARK: - Capture warm-up

    /// Preparing the engine shaves the first hold's start, but must never
    /// start the microphone.
    func testCaptureIsPreparedOnceWhenEnabledWithoutStarting() {
        defaults.set(true, forKey: Whisper.Settings.enabledKey)
        makeController()
        XCTAssertEqual(capture.prepareCount, 1)
        controller.prepareCaptureIfNeeded()
        XCTAssertEqual(capture.prepareCount, 1, "once per controller")
        XCTAssertEqual(capture.startCount, 0)
    }

    func testCaptureIsNotPreparedWhileDisabled() {
        defaults.set(false, forKey: Whisper.Settings.enabledKey)
        makeController()
        XCTAssertEqual(capture.prepareCount, 0)
        controller.prepareCaptureIfNeeded()
        XCTAssertEqual(capture.prepareCount, 1)
        XCTAssertEqual(capture.startCount, 0)
    }

    func testErrorIsRecordedAsLastAttempt() {
        capture.startError = Boom()
        controller.holdBegan(target: .pane(surfaceID: pane, isAgent: false))
        let message = Whisper.DictationController.ErrorReason.microphone.message
        XCTAssertEqual(controller.phase, .error(message))
        XCTAssertEqual(defaults.string(forKey: Whisper.Settings.lastAttemptKey), message)
    }

    // MARK: - Presentation facts

    func testFailedModelCheckOnAPaneHoldKeepsThePaneTarget() {
        defaults.removeObject(forKey: Whisper.Settings.modelPathKey)
        let target = Whisper.Target.pane(surfaceID: pane, isAgent: true)
        controller.holdBegan(target: target)
        XCTAssertEqual(controller.phase, .error(Whisper.DictationController.ErrorReason.noModel.message))
        XCTAssertEqual(controller.target, target, "the client needs the pane target to show the warning")
        XCTAssertFalse(controller.holdsTextAfterError)
    }

    func testPaneGoneHoldsTextAfterError() async {
        setSendOnRelease(true)
        delivery.live = []
        await take(.pane(surfaceID: pane, isAgent: false), final: "lost?")
        XCTAssertTrue(controller.holdsTextAfterError)
        controller.discard()
        XCTAssertFalse(controller.holdsTextAfterError)
    }

    func testNoSpeechDoesNotHoldText() async {
        setSendOnRelease(true)
        await take(.pane(surfaceID: pane, isAgent: false), final: "  ")
        XCTAssertFalse(controller.holdsTextAfterError)
    }
}
