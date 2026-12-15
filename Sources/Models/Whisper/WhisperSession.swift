// ABOUTME: One dictated utterance: buffers 16 kHz samples, emits periodic partial transcriptions.
// ABOUTME: finish() stops the partials and transcribes the whole buffer; late partials are dropped.

import Foundation

extension Whisper {
    /// Owns the sample buffer for a single hold-to-speak utterance.
    ///
    /// Every `partialInterval` the buffer-so-far is transcribed and handed to
    /// `onPartial`, but only when no partial is already in flight: the service
    /// serializes calls, so stacking partials would only waste its time. The
    /// final is sent as one, so the service drops a partial still running
    /// rather than make the user wait for it.
    /// `finish()` and `cancel()` close the session, and a partial that resolves
    /// after that is discarded rather than overwriting the final text;
    /// `cancel()` also asks the service to drop it.
    @MainActor final class Session {
        var onPartial: ((String) -> Void)?
        /// A partial missed its deadline or lost the connection. The client
        /// answers a missed deadline by shutting the service down, so the one
        /// the final reaches may have no model loaded.
        private(set) var serviceMayHaveRestarted = false

        private let transcriber: any WhisperTranscribing
        private let partialInterval: Duration
        private let clock: any Clock<Duration>
        private var buffer: [Float] = []
        private var loop: Task<Void, Never>?
        private var partialInFlight = false
        private var closed = false
        /// Closed by `finish`, whose final already preempts partials.
        private var finished = false

        /// Thirty seconds of 16 kHz audio (`AudioCapture.sampleRate`). Every
        /// partial transcribes the whole buffer so far, so on a long hold they
        /// grow until one misses the client's 60 s deadline, and the recovery
        /// that follows shuts the service down under the final. Past this,
        /// only the final runs.
        static let defaultPartialSampleLimit = 30 * 16000

        private let partialSampleLimit: Int

        init(
            transcriber: any WhisperTranscribing,
            partialInterval: Duration = .seconds(1),
            partialSampleLimit: Int = Session.defaultPartialSampleLimit,
            clock: any Clock<Duration> = ContinuousClock()
        ) {
            self.transcriber = transcriber
            self.partialInterval = partialInterval
            self.partialSampleLimit = partialSampleLimit
            self.clock = clock
        }

        func append(_ samples: [Float]) {
            guard !closed else { return }
            buffer.append(contentsOf: samples)
        }

        func start() {
            guard loop == nil, !closed else { return }
            loop = Task { [weak self, clock, partialInterval] in
                while !Task.isCancelled {
                    do {
                        try await clock.sleep(for: partialInterval)
                    } catch {
                        return
                    }
                    guard let self, !Task.isCancelled else { return }
                    requestPartial()
                }
            }
        }

        func finish() async throws -> String {
            finished = true
            close()
            guard !buffer.isEmpty else { return "" }
            return try await Transcript.clean(transcriber.transcribe(buffer, partial: false))
        }

        /// Also drops a partial still running in the service: left alone it
        /// runs to the end of the buffer, and the next hold's load queues
        /// behind it. Not after `finish`: its final already preempted the
        /// partial, and `partialInFlight` can still read true only because the
        /// partial's error has not reached this actor yet. The controller's
        /// `endTake` cancels every session, including finished ones, and a
        /// cancel sent then lands late and can drop the next take's first
        /// partial.
        func cancel() {
            close()
            if partialInFlight, !finished {
                transcriber.cancelPartials()
            }
        }

        private func close() {
            closed = true
            loop?.cancel()
            loop = nil
        }

        private func requestPartial() {
            guard !closed, !partialInFlight, !buffer.isEmpty, buffer.count <= partialSampleLimit else { return }
            partialInFlight = true
            let snapshot = buffer
            let transcriber = transcriber
            Task { [weak self] in
                let result: Result<String, any Error>
                do {
                    result = try await .success(transcriber.transcribe(snapshot, partial: true))
                } catch {
                    result = .failure(error)
                }
                guard let self else { return }
                partialInFlight = false
                switch result {
                case let .success(text):
                    guard !closed else { return }
                    onPartial?(Transcript.clean(text))
                case let .failure(error):
                    if let error = error as? ClientError, error == .deadlineExceeded || error == .interrupted {
                        serviceMayHaveRestarted = true
                    }
                }
            }
        }
    }
}
