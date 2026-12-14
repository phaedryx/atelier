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
    private var runningPartials: [Int: @Sendable () -> Void] = [:]
    private var nextPartialID = 0

    func run<T: Sendable>(_ kind: Kind, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        if kind == .final {
            supersedePartials()
        }
        let ticket = generation
        let previous = tail
        let task = Task {
            await previous.value
            if kind == .partial, isStale(ticket) || Task.isCancelled {
                throw CancellationError()
            }
            return try await work()
        }
        tail = Task { _ = try? await task.value }

        guard kind == .partial else {
            return try await task.value
        }
        let id = nextPartialID
        nextPartialID += 1
        runningPartials[id] = { task.cancel() }
        defer { runningPartials[id] = nil }
        return try await task.value
    }

    /// What a final does to partials, without a final: cancels the one
    /// running and marks those queued stale. A closed session sends it, so the
    /// next hold's load does not queue behind a partial nobody will read.
    func cancelPartials() {
        supersedePartials()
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
