// ABOUTME: The hold-to-speak flow: model check, mic, partials, release, and delivery to the key-down target.
// ABOUTME: Drives the Dictation Client's phases; only committed text ever reaches a terminal surface.

import AVFoundation
import Combine
import Foundation

extension Whisper {
    /// What the Dictation Client and the indicator dot show.
    enum Phase: Equatable {
        /// Nothing is happening.
        case idle
        /// The hold began and the mic is starting, but no audio has arrived:
        /// nothing is visible, because the indicator turns on with the mic.
        case arming
        /// Audio is arriving and buffering while the model is still loading.
        case preparing
        case recording
        /// Key released; the tail is being captured and the final pass run.
        case transcribing
        /// The transcript is in the client for review: Enter commits, Esc discards.
        case editing
        case error(String)
    }

    /// One controller for the app: the key monitor drives it through
    /// `WhisperHoldHandling`, the Dictation Client and the Try-it field read it.
    ///
    /// A *take* is one hold. Every asynchronous callback — a sample hop, a
    /// partial, prepare finishing, the release flow — carries the number of the
    /// take that started it and is dropped if that take has since ended, so a
    /// late callback can never write into a newer take or a settled phase.
    @MainActor final class DictationController: ObservableObject, WhisperHoldHandling {
        /// Why a take failed. The phase carries only the message; this keeps
        /// the one decision that depends on the kind of failure — whether it
        /// clears itself — off the localized wording.
        enum ErrorReason: Equatable {
            case noModel
            case modelCheck(ModelCheck.Failure)
            case modelLoad(String)
            case microphone
            case micPermission
            case noSpeech
            case paneGone
            case agentAwaitingPermission
            case client(ClientError)
            case other(String)
            /// A final that failed after a partial was on screen: the partial
            /// stays, held like a gone pane's text until dismissed.
            indirect case keptPartial(ErrorReason)

            var message: String {
                switch self {
                case .noModel:
                    NSLocalizedString("Choose a model directory in Settings.", comment: "Whisper dictation error")
                case let .modelCheck(failure):
                    failure.message
                case let .modelLoad(detail):
                    String(
                        format: NSLocalizedString("The model failed to load: %@", comment: "Whisper dictation error; the argument is the service's reason"),
                        detail
                    )
                case .microphone:
                    NSLocalizedString("The microphone could not start.", comment: "Whisper dictation error")
                case .micPermission:
                    NSLocalizedString(
                        "Atelier has no microphone access. Allow it in System Settings ▸ Privacy & Security ▸ Microphone.",
                        comment: "Whisper dictation error"
                    )
                case .noSpeech:
                    NSLocalizedString("No speech detected.", comment: "Whisper dictation error")
                case .agentAwaitingPermission:
                    NSLocalizedString("The agent is waiting on a permission prompt.", comment: "Whisper dictation error")
                case .paneGone:
                    NSLocalizedString("The terminal pane is gone.", comment: "Whisper dictation error")
                case let .client(.service(detail)):
                    String(
                        format: NSLocalizedString("Transcription failed: %@", comment: "Whisper dictation error; the argument is the service's reason"),
                        detail
                    )
                case .client(.interrupted):
                    NSLocalizedString("The transcription service stopped unexpectedly.", comment: "Whisper dictation error")
                case .client(.deadlineExceeded):
                    NSLocalizedString("Transcription took too long.", comment: "Whisper dictation error")
                case let .other(detail):
                    detail
                case let .keptPartial(reason):
                    reason.message
                }
            }

            /// A gone pane, or an agent stopped at a permission prompt, keeps
            /// its text on screen until the user dismisses it, so the
            /// transcript can be copied rather than lost.
            var clearsItself: Bool {
                switch self {
                case .paneGone, .agentAwaitingPermission, .keptPartial: false
                default: true
                }
            }
        }

        @Published private(set) var phase: Phase = .idle
        /// The live or editing text, for the Dictation Client or the Try-it field.
        @Published var text = ""
        @Published private(set) var level: Float = 0
        /// Where a commit goes. Set at key-down for a pane or the Try-it field;
        /// a `.dictationClient` take leaves it alone, so it stays the pane the
        /// first take was aimed at.
        @Published private(set) var target: Target?

        /// The error on screen keeps the user's text until they dismiss it
        /// (one that does not clear itself), so the client takes the keyboard
        /// for Esc and keeps its backdrop. Not published: `shownError` only
        /// ever changes in the same pass as `phase`, which is what a view observes.
        var holdsTextAfterError: Bool {
            shownError?.clearsItself == false
        }

        private let transcriber: any WhisperTranscribing
        private let capture: any WhisperAudioCapturing
        private let delivery: any WhisperDelivering
        private let defaults: UserDefaults
        private let errorDisplay: Duration
        private let tailGrace: Duration
        private let settleDelay: Duration
        private let makeSession: @MainActor (any WhisperTranscribing) -> Session
        private let microphoneAuthorization: @MainActor () -> AVAuthorizationStatus

        private var take = 0
        /// The take's own target, which for `.dictationClient` differs from `target`.
        private var takeTarget: Target?
        private var takeActive = false
        /// The release flow is running: tail grace, settle, final pass.
        private var ending = false
        /// A hold that began while the previous take was ending; its end or
        /// cancel is swallowed.
        private var ignoringHold = false
        private var prepared = false
        /// What the take's prepare loaded, for loading it again before the
        /// final when a partial may have restarted the service.
        private var takeModel: ModelCheck.Resolved?
        /// A partial reached the screen in this take.
        private var heardPartial = false
        private var captureRunning = false
        private var session: Session?
        /// Text the take's partials and final are appended to (a second take
        /// in the client), empty otherwise.
        private var livePrefix = ""
        private var phaseBeforeHold: Phase = .idle
        private var textBeforeHold = ""
        private var targetBeforeHold: Target?
        /// The take is a second take in the client: an error in it returns to
        /// the text being edited instead of clearing it.
        private var errorRestoresEditing = false
        /// While a failed second take's error shows: the editing state it
        /// returns to. Kept here, not only in the clear timer, so a hold that
        /// arrives inside the error window can pick it up.
        private var pendingRestore: (text: String, target: Target?)?
        /// The reason behind the error phase now showing, if one is.
        private var shownError: ErrorReason?

        private var prepareTask: Task<Void, Never>?
        private var endTask: Task<Void, Never>?
        private var clearTask: Task<Void, Never>?

        /// `tailGrace` keeps the mic open after key-up, because people let go
        /// as they finish the last word. `settleDelay` follows `capture.stop()`
        /// so sample hops the audio thread had already queued for the main
        /// actor land in the buffer before the final pass reads it.
        init(
            transcriber: any WhisperTranscribing,
            capture: any WhisperAudioCapturing,
            delivery: any WhisperDelivering,
            defaults: UserDefaults = .standard,
            errorDisplay: Duration = .seconds(2),
            tailGrace: Duration = .milliseconds(150),
            settleDelay: Duration = .milliseconds(50),
            microphoneAuthorization: @escaping @MainActor () -> AVAuthorizationStatus = {
                AVCaptureDevice.authorizationStatus(for: .audio)
            },
            makeSession: @escaping @MainActor (any WhisperTranscribing) -> Session = { Session(transcriber: $0) }
        ) {
            self.transcriber = transcriber
            self.capture = capture
            self.delivery = delivery
            self.defaults = defaults
            self.errorDisplay = errorDisplay
            self.tailGrace = tailGrace
            self.settleDelay = settleDelay
            self.makeSession = makeSession
            self.microphoneAuthorization = microphoneAuthorization
            if defaults.bool(forKey: Settings.enabledKey) {
                prepareCaptureIfNeeded()
            }
        }

        private var capturePrepared = false

        /// Readies the audio engine once, without starting the microphone, so
        /// the first hold starts faster. Called at launch when dictation is
        /// on and by Settings when it is turned on — never while it is off,
        /// so nobody who has not opted in has the audio input touched.
        func prepareCaptureIfNeeded() {
            guard !capturePrepared else { return }
            capturePrepared = true
            try? capture.prepare()
        }

        // MARK: - WhisperHoldHandling

        func holdBegan(target requested: Target) {
            // A hold while the previous take is still ending (tail grace or the
            // final pass) is ignored: the old take finishes and delivers as
            // normal. Cancelling it would throw away speech the user just gave,
            // and queueing a second take behind it risks delivering twice.
            if ending {
                ignoringHold = true
                return
            }
            // The hold machine ends a hold before beginning another; a second
            // begin mid-take is not ours to interpret.
            guard !takeActive else { return }
            clearTask?.cancel()
            clearTask = nil
            var newTarget = requested
            var resumesEditing = phase == .editing
            if case .error = phase {
                if let restore = pendingRestore {
                    // A retry inside a failed append take's error window: the
                    // edit it would have returned to is applied first, and the
                    // hold continues it whatever the gate saw while the client
                    // was showing the error.
                    text = restore.text
                    target = restore.target
                    newTarget = .dictationClient
                    resumesEditing = true
                } else if holdsTextAfterError, requested == .dictationClient {
                    // The kept text is still the user's; a client hold appends.
                    resumesEditing = true
                } else {
                    // Any other error, including a gone pane with a hold aimed
                    // at a pane: start fresh.
                    text = ""
                    target = nil
                }
            }
            pendingRestore = nil
            shownError = nil
            // A hold that is not continuing an edit starts empty: a Try-it
            // take leaves its final here for the field, and a pane take after
            // it would otherwise show that under "Listening…".
            if !resumesEditing {
                text = ""
            }

            phaseBeforeHold = resumesEditing ? .editing : .idle
            textBeforeHold = text
            targetBeforeHold = target
            livePrefix = newTarget == .dictationClient ? text : ""
            errorRestoresEditing = newTarget == .dictationClient && phaseBeforeHold == .editing

            // Before the model check, so a check that fails still has the pane
            // it was aimed at: the client shows its warning only for a pane.
            if newTarget != .dictationClient {
                target = newTarget
            }

            // The model check runs before anything touches the mic.
            let path = defaults.string(forKey: Settings.modelPathKey) ?? ""
            guard !path.isEmpty else {
                fail(.noModel)
                return
            }
            let resolved: ModelCheck.Resolved
            switch ModelCheck.Cache.shared.evaluate(modelDirectory: URL(fileURLWithPath: path)) {
            case let .failure(failure):
                fail(.modelCheck(failure))
                return
            case let .success(value):
                resolved = value
            }

            // Denied or restricted access would start a silent engine. Not yet
            // asked proceeds: macOS puts up its prompt on the first start.
            switch microphoneAuthorization() {
            case .denied, .restricted:
                fail(.micPermission)
                return
            default:
                break
            }

            take &+= 1
            let id = take
            takeActive = true
            takeTarget = newTarget
            takeModel = resolved
            heardPartial = false
            prepared = false
            let session = makeSession(transcriber)
            session.onPartial = { [weak self] partial in
                self?.received(partial: partial, take: id)
            }
            self.session = session
            phase = .arming

            // Prepare runs on every hold: it is idempotent in the service, and
            // a service restarted after a missed deadline has lost its model.
            prepareTask = Task { [weak self, transcriber] in
                do {
                    try await transcriber.prepare(modelPath: resolved.modelPath, tokenizerFolder: resolved.tokenizerFolder)
                    self?.prepareSucceeded(take: id)
                } catch {
                    self?.prepareFailed(error, take: id)
                }
            }

            do {
                try capture.start { [weak self] samples, level in
                    self?.received(samples: samples, level: level, take: id)
                }
                captureRunning = true
            } catch {
                fail(.microphone)
            }
        }

        func holdEnded() {
            if ignoringHold {
                ignoringHold = false
                return
            }
            guard takeActive, !ending else { return }
            let id = take

            guard phase != .arming else {
                // Released before the mic delivered anything: an empty final.
                stopCapture()
                session?.cancel()
                complete(final: "")
                return
            }

            phase = .transcribing
            ending = true
            endTask = Task { [weak self] in
                await self?.runRelease(take: id)
            }
        }

        func holdCancelled() {
            if ignoringHold {
                ignoringHold = false
                return
            }
            guard takeActive, !ending else { return }
            endTake()
            errorRestoresEditing = false
            phase = phaseBeforeHold
            // Only when a partial changed it. The cancel usually comes from a
            // chord typed into the client's field, which stays mounted through
            // `.arming`; even an identical assignment publishes and resets that
            // field's caret, a moment before the keystroke lands in it.
            if text != textBeforeHold {
                text = textBeforeHold
            }
            target = targetBeforeHold
        }

        /// Esc while a take transcribes cancels it: nothing is delivered and
        /// the client closes. Only then — in every other phase Esc goes where
        /// it always did, and the client's own `onExitCommand` handles it
        /// while the client holds an edit.
        func cancelOnEscape() -> Bool {
            guard phase == .transcribing, takeActive else { return false }
            discard()
            return true
        }

        // MARK: - Dictation Client

        /// Enter: the text goes into the key-down pane with no Return.
        func commit() {
            guard phase == .editing, case let .pane(surfaceID, isAgent) = target else { return }
            guard delivery.hasLiveSurface(surfaceID) else {
                fail(.paneGone)
                return
            }
            // No Return is sent, but a permission prompt answers to a bare
            // key (a digit picks an option), so the text is held back.
            if isAgent, delivery.agentDeliverability(surfaceID) == .awaitingPermission {
                fail(.agentAwaitingPermission)
                return
            }
            if !text.isEmpty {
                delivery.sendText(text, to: surfaceID)
            }
            resetToIdle()
        }

        /// Esc or click-outside: nothing is sent.
        func discard() {
            if takeActive {
                endTake()
            }
            ignoringHold = false
            errorRestoresEditing = false
            pendingRestore = nil
            resetToIdle()
        }

        // MARK: - Awaitable hooks (tests)

        /// Waits for the current take's prepare call to resolve.
        func preparation() async {
            await prepareTask?.value
        }

        /// Waits for the current release flow to deliver or fail.
        func settle() async {
            await endTask?.value
        }

        // MARK: - Take callbacks

        private func received(samples: [Float], level: Float, take id: Int) {
            guard id == take, let session else { return }
            session.append(samples)
            // A hop queued before the mic stopped still feeds the buffer, but
            // the level reflects only a live mic.
            if captureRunning {
                self.level = level
            }
            if phase == .arming {
                if prepared {
                    startRecording()
                } else {
                    phase = .preparing
                }
            }
        }

        private func received(partial: String, take id: Int) {
            guard id == take, takeActive else { return }
            text = Self.join(livePrefix, partial)
            heardPartial = heardPartial || !partial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        private func prepareSucceeded(take id: Int) {
            guard id == take else { return }
            prepared = true
            if phase == .preparing {
                startRecording()
            }
        }

        private func prepareFailed(_ error: any Error, take id: Int) {
            guard id == take else { return }
            switch error {
            case let ClientError.service(detail):
                fail(.modelLoad(detail))
            case let error as ClientError:
                fail(.client(error))
            default:
                fail(.modelLoad(error.localizedDescription))
            }
        }

        private func startRecording() {
            phase = .recording
            session?.start()
        }

        /// Tail grace, stop, settle, then the final pass, in that order.
        private func runRelease(take id: Int) async {
            try? await Task.sleep(for: tailGrace)
            guard id == take else { return }
            stopCapture()
            try? await Task.sleep(for: settleDelay)
            // The service must have the model before the final pass.
            await prepareTask?.value
            guard id == take, let session else { return }
            do {
                // A partial that missed its deadline got the service shut
                // down, and the restarted one has nothing loaded.
                if session.serviceMayHaveRestarted, let model = takeModel {
                    do {
                        try await transcriber.prepare(modelPath: model.modelPath, tokenizerFolder: model.tokenizerFolder)
                    } catch let ClientError.service(detail) {
                        throw ReleaseFailure.modelLoad(detail)
                    }
                    guard id == take else { return }
                }
                let final = try await session.finish()
                guard id == take else { return }
                complete(final: final)
            } catch {
                guard id == take else { return }
                switch error {
                case let ReleaseFailure.modelLoad(detail):
                    finalFailed(.modelLoad(detail))
                case let error as ClientError:
                    finalFailed(.client(error))
                default:
                    finalFailed(.other(error.localizedDescription))
                }
            }
        }

        private enum ReleaseFailure: Error {
            case modelLoad(String)
        }

        /// The final failed. With no partial on screen that is the error. With
        /// one, the partial is kept rather than lost: a take for the client
        /// opens it for editing (a second take continues the edit), and Send
        /// on release shows the error over it, held until dismissed. Settings'
        /// Last attempt says what went wrong either way.
        private func finalFailed(_ reason: ErrorReason) {
            guard heardPartial else {
                fail(reason)
                return
            }
            switch takeTarget {
            case .dictationClient:
                keepPartialForEditing(reason)
            case .pane where !defaults.bool(forKey: Settings.sendOnReleaseKey):
                keepPartialForEditing(reason)
            case .pane:
                errorRestoresEditing = false
                fail(.keptPartial(reason))
            case .tryItField, nil:
                fail(reason)
            }
        }

        private func keepPartialForEditing(_ reason: ErrorReason) {
            endTake()
            errorRestoresEditing = false
            defaults.set(reason.message, forKey: Settings.lastAttemptKey)
            phase = .editing
        }

        /// Routes a finished take by the target captured at its key-down.
        private func complete(final raw: String) {
            let final = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let kind = takeTarget
            // Words were on screen, so an empty final is a failed final, not
            // silence: the words are kept rather than dropped unseen. Before
            // `endTake`, which `finalFailed` needs undone (it reads the target).
            if final.isEmpty, heardPartial, case .pane = kind {
                finalFailed(.noSpeech)
                return
            }
            endTake()
            errorRestoresEditing = false

            switch kind {
            case let .pane(surfaceID, isAgent):
                // Before the Send on release branch: with it off, an empty take
                // used to open an empty editor that took the keyboard and
                // dimmed the window for nothing. A pane take is never
                // continuing an edit — that is a `.dictationClient` take.
                // Nothing said is nothing done: no editor and no warning dot.
                // (Words already on screen were handled above.)
                guard !final.isEmpty else {
                    resetToIdle()
                    return
                }
                guard defaults.bool(forKey: Settings.sendOnReleaseKey) else {
                    text = final
                    phase = .editing
                    return
                }
                guard delivery.hasLiveSurface(surfaceID) else {
                    text = final
                    fail(.paneGone)
                    return
                }
                if isAgent {
                    // A permission prompt takes typed input as its answer, so
                    // nothing is sent. Mid-turn still types, but typeAndSubmit
                    // drops the Returns when its guard fails rather than
                    // waiting: the text sits in the agent's input unsubmitted.
                    if delivery.agentDeliverability(surfaceID) == .awaitingPermission {
                        text = final
                        fail(.agentAwaitingPermission)
                        return
                    }
                    delivery.typeAndSubmit(final, into: surfaceID) { [weak delivery] in
                        delivery?.agentDeliverability(surfaceID) == .ready
                    }
                } else {
                    delivery.sendText(final, to: surfaceID)
                    delivery.sendReturn(to: surfaceID)
                }
                resetToIdle()
            case .dictationClient:
                text = Self.join(livePrefix, final)
                phase = .editing
            case .tryItField:
                // The Settings caption is where a Try-it take reports: one that
                // heard nothing says so, and one that heard something clears
                // an older error.
                defaults.set(final.isEmpty ? ErrorReason.noSpeech.message : "", forKey: Settings.lastAttemptKey)
                text = final
                target = nil
                phase = .idle
            case nil:
                resetToIdle()
            }
        }

        // MARK: - Teardown

        /// Ends the current take without touching phase or text: the mic
        /// stops, the session closes, and every callback it left behind is
        /// now stale.
        private func endTake() {
            take &+= 1
            takeActive = false
            ending = false
            takeTarget = nil
            takeModel = nil
            stopCapture()
            session?.cancel()
            session = nil
            level = 0
        }

        private func stopCapture() {
            guard captureRunning else { return }
            captureRunning = false
            capture.stop()
            level = 0
        }

        /// Shows `reason`, records it as the last attempt, and — unless it is
        /// `paneGone` — clears it after `errorDisplay`: to `.idle`, or, for a
        /// failed second take in the client, back to `.editing` with the text
        /// and target exactly as they were before that hold.
        private func fail(_ reason: ErrorReason) {
            if takeActive {
                endTake()
            }
            stopCapture()
            let restore = errorRestoresEditing ? (text: textBeforeHold, target: targetBeforeHold) : nil
            errorRestoresEditing = false
            pendingRestore = reason.clearsItself ? restore : nil
            shownError = reason
            if let restore {
                text = restore.text
                target = restore.target
            }
            let message = reason.message
            phase = .error(message)
            defaults.set(message, forKey: Settings.lastAttemptKey)
            clearTask?.cancel()
            clearTask = nil
            guard reason.clearsItself else { return }
            clearTask = Task { [weak self, errorDisplay] in
                try? await Task.sleep(for: errorDisplay)
                guard !Task.isCancelled, let self, case .error = phase else { return }
                if let restore = pendingRestore {
                    pendingRestore = nil
                    shownError = nil
                    text = restore.text
                    target = restore.target
                    phase = .editing
                } else {
                    resetToIdle()
                }
            }
        }

        private func resetToIdle() {
            clearTask?.cancel()
            clearTask = nil
            pendingRestore = nil
            shownError = nil
            text = ""
            target = nil
            phase = .idle
        }

        private static func join(_ prefix: String, _ addition: String) -> String {
            let addition = addition.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !prefix.isEmpty else { return addition }
            guard !addition.isEmpty else { return prefix }
            return prefix.last?.isWhitespace == true ? prefix + addition : prefix + " " + addition
        }
    }
}
