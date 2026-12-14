// ABOUTME: The AtelierWhisper service's serial work chain, where a final transcription preempts partials.
// ABOUTME: Compiled into both targets, so the app's tests run the exact scheduling the service uses.

import Foundation

/// Runs WhisperKit work one call at a time.
///
/// An actor alone serializes only up to its first `await`, so without the
/// explicit chain two prepares would both load and a partial could overlap the
/// final on the same WhisperKit instance.
///
/// **A final preempts partials.** Every call queues behind the one before, so
/// without this the final pass — the one the user is waiting on after letting
/// go — would sit behind a whole partial transcription whose result is about to
/// be thrown away. A final cancels the partial that is running (WhisperKit checks
/// task cancellation between windows) and marks every queued partial stale, so
/// they are skipped when their turn comes.
///
/// Top-level rather than under `Whisper` for the reason `WhisperWire` is: the
/// service compiles only the files both targets share.
actor WhisperWorkQueue {
    enum Kind: Sendable {
        /// Loading the model. Neither preempts nor is preempted.
        case load
        /// A live transcription of the buffer so far; dropped once a final arrives.
        case partial
        /// The transcription delivered on release.
        case final
    }

    private var tail: Task<Void, Never> = Task {}
    /// Advanced by each final; a partial queued under an older value is stale.
    private var generation = 0
    /// Every partial not yet finished, queued or running, by id.
    private var runningPartials: [Int: @Sendable () -> Void] = [:]
    /// The one partial whose work is executing now, if any.
    private var executingPartial: Int?
    private var nextPartialID = 0

    func run<T: Sendable>(_ kind: Kind, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        if kind == .final {
            supersedePartials()
        }
        let ticket = generation
        let previous = tail
        let id = nextPartialID
        if kind == .partial {
            nextPartialID += 1
        }
        let task = Task {
            await previous.value
            guard kind == .partial else { return try await work() }
            if isStale(ticket) || Task.isCancelled {
                throw CancellationError()
            }
            executingPartial = id
            defer { executingPartial = nil }
            return try await work()
        }
        tail = Task { _ = try? await task.value }

        guard kind == .partial else {
            return try await task.value
        }
        runningPartials[id] = { task.cancel() }
        defer { runningPartials[id] = nil }
        return try await task.value
    }

    /// Cancels the partial executing now, and nothing else. A closed session
    /// sends it, so the next hold's load does not queue behind a partial
    /// nobody will read. Unlike a final it neither advances the generation
    /// nor touches queued partials: the service runs each XPC call in its own
    /// Task, so this can land after the next take's partials were queued, and
    /// staling those would silence that take's live text.
    func cancelPartials() {
        guard let executingPartial else { return }
        runningPartials[executingPartial]?()
    }

    private func isStale(_ ticket: Int) -> Bool {
        ticket != generation
    }

    private func supersedePartials() {
        generation += 1
        let cancels = runningPartials.values
        runningPartials.removeAll()
        cancels.forEach { $0() }
    }
}
