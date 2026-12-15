// ABOUTME: Tests for Whisper.Session: the partial-transcription cadence, finish preempting partials, cancel.
// ABOUTME: A manual clock drives the cadence and a fake transcriber holds each call open until resolved.

@testable import Atelier
import XCTest

/// A clock that only moves when told to. Sleepers resume when `advance` passes their deadline.
private final class ManualClock: Clock, @unchecked Sendable {
    struct Instant: InstantProtocol {
        var offset: Duration
        func advanced(by duration: Duration) -> Instant {
            Instant(offset: offset + duration)
        }

        func duration(to other: Instant) -> Duration {
            other.offset - offset
        }

        static func < (lhs: Instant, rhs: Instant) -> Bool {
            lhs.offset < rhs.offset
        }
    }

    private struct Sleeper {
        let id: UUID
        let deadline: Instant
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let lock = NSLock()
    private var _now = Instant(offset: .zero)
    private var sleepers: [Sleeper] = []

    var now: Instant {
        lock.withLock { _now }
    }

    var minimumResolution: Duration {
        .zero
    }

    var sleeperCount: Int {
        lock.withLock { sleepers.count }
    }

    func sleep(until deadline: Instant, tolerance _: Duration?) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let resumeNow: Bool = lock.withLock {
                    if deadline <= _now {
                        return true
                    }
                    sleepers.append(Sleeper(id: id, deadline: deadline, continuation: continuation))
                    return false
                }
                if resumeNow {
                    continuation.resume()
                }
            }
        } onCancel: {
            let cancelled = lock.withLock { () -> Sleeper? in
                guard let index = sleepers.firstIndex(where: { $0.id == id }) else { return nil }
                return sleepers.remove(at: index)
            }
            cancelled?.continuation.resume(throwing: CancellationError())
        }
    }

    func advance(by duration: Duration) {
        let due: [Sleeper] = lock.withLock {
            _now = _now.advanced(by: duration)
            let due = sleepers.filter { $0.deadline <= _now }
            sleepers.removeAll { $0.deadline <= _now }
            return due
        }
        due.forEach { $0.continuation.resume() }
    }
}

/// Records each transcription request and holds it open until the test resolves it.
///
/// Calls go through the service's own `WhisperWorkQueue`, so they serialize the
/// way the real service does: a call does not *start* until the one before it
/// finishes, is preempted, or is skipped. A held call that is cancelled — the
/// queue preempting a partial — throws, as WhisperKit does.
private final class FakeTranscriber: WhisperTranscribing, @unchecked Sendable {
    private let queue = WhisperWorkQueue()
    private let lock = NSLock()
    private var _calls: [[Float]] = []
    private var _started: [Int] = []
    private var pending: [Int: CheckedContinuation<String, any Error>] = [:]
    private var early: [Int: String] = [:]

    /// Every request, in the order the session made them.
    var calls: [[Float]] {
        lock.withLock { _calls }
    }

    /// The requests the queue let run, by index into `calls`.
    var started: [Int] {
        lock.withLock { _started }
    }

    func prepare(modelPath _: String, tokenizerFolder _: String) async throws {}

    func transcribe(_ samples: [Float], partial: Bool) async throws -> String {
        let index = lock.withLock { () -> Int in
            _calls.append(samples)
            return _calls.count - 1
        }
        return try await queue.run(partial ? .partial : .final) { [self] in
            try await hold(index)
        }
    }

    private func hold(_ index: Int) async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, any Error>) in
                let (ready, cancelled): (String?, Bool) = lock.withLock {
                    _started.append(index)
                    if let text = early.removeValue(forKey: index) {
                        return (text, false)
                    }
                    if Task.isCancelled {
                        return (nil, true)
                    }
                    pending[index] = continuation
                    return (nil, false)
                }
                if let ready {
                    continuation.resume(returning: ready)
                } else if cancelled {
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            let continuation = lock.withLock { pending.removeValue(forKey: index) }
            continuation?.resume(throwing: CancellationError())
        }
    }

    private var _cancelPartialsCalls = 0

    var cancelPartialsCalls: Int {
        lock.withLock { _cancelPartialsCalls }
    }

    /// What the service does with it: the queue drops the running partial.
    func cancelPartials() {
        lock.withLock { _cancelPartialsCalls += 1 }
        let queue = queue
        Task { await queue.cancelPartials() }
    }

    func resolve(_ index: Int, with text: String) {
        let continuation = lock.withLock { () -> CheckedContinuation<String, any Error>? in
            guard let continuation = pending.removeValue(forKey: index) else {
                early[index] = text
                return nil
            }
            return continuation
        }
        continuation?.resume(returning: text)
    }
}

@MainActor
final class WhisperSessionTests: XCTestCase {
    private var clock: ManualClock!
    private var transcriber: FakeTranscriber!
    private var session: Whisper.Session!
    private var partials: [String] = []

    override func setUp() async throws {
        clock = ManualClock()
        transcriber = FakeTranscriber()
        session = Whisper.Session(transcriber: transcriber, partialInterval: .seconds(1), clock: clock)
        partials = []
        session.onPartial = { [weak self] in self?.partials.append($0) }
    }

    override func tearDown() async throws {
        session?.cancel()
        session = nil
    }

    /// Polls until `condition` holds, failing (and throwing, to end the test) after two seconds.
    private func until(
        _ condition: () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("condition not met within 2s", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    /// Advances one interval once the partial loop is asleep, then waits for it to sleep
    /// again — which means the tick that interval triggered has run.
    private func tick() async throws {
        try await until { clock.sleeperCount == 1 }
        clock.advance(by: .seconds(1))
        try await until { clock.sleeperCount == 1 }
    }

    /// Lets queued main-actor and transcriber work settle, for asserting something did not happen.
    private func drain() async throws {
        try await Task.sleep(for: .milliseconds(50))
    }

    func testPartialFiresEachInterval() async throws {
        session.start()
        session.append([1, 2])

        try await tick()
        try await until { transcriber.calls.count == 1 }
        XCTAssertEqual(transcriber.calls[0], [1, 2])
        transcriber.resolve(0, with: "one")
        try await until { partials == ["one"] }

        session.append([3])
        try await tick()
        try await until { transcriber.calls.count == 2 }
        XCTAssertEqual(transcriber.calls[1], [1, 2, 3])
        transcriber.resolve(1, with: "one two")
        try await until { partials == ["one", "one two"] }
    }

    /// Whisper writes [BLANK_AUDIO] for silence; it is not speech and must
    /// never show as live text.
    func testPartialDropsNonSpeechAnnotations() async throws {
        session.start()
        session.append([1])
        try await tick()
        try await until { transcriber.calls.count == 1 }
        transcriber.resolve(0, with: "[BLANK_AUDIO] hello")
        try await until { partials == ["hello"] }
    }

    /// The final is what Send on release delivers, so an annotation there
    /// would be typed into the pane and submitted.
    func testFinishDropsNonSpeechAnnotations() async throws {
        session.start()
        session.append([1])
        let finish = Task { try await session.finish() }
        try await until { transcriber.calls.count == 1 }
        transcriber.resolve(0, with: "[BLANK_AUDIO]")
        let text = try await finish.value
        XCTAssertEqual(text, "")
    }

    func testPartialSkippedWhileOneInFlight() async throws {
        session.start()
        session.append([1])

        try await tick()
        try await until { transcriber.calls.count == 1 }

        try await tick()
        try await tick()
        try await drain()
        XCTAssertEqual(transcriber.calls.count, 1)
    }

    func testPartialSkippedWhileBufferEmpty() async throws {
        session.start()
        try await tick()
        try await tick()
        try await drain()
        XCTAssertEqual(transcriber.calls.count, 0)
    }

    /// The service serializes calls, so without preemption the final would
    /// wait for the partial ahead of it. Here that partial is never resolved:
    /// the final must run anyway, and the partial must not surface.
    func testFinishPreemptsPendingPartial() async throws {
        session.start()
        session.append([1])
        try await tick()
        try await until { transcriber.started == [0] }

        session.append([2])
        let finish = Task { try await session.finish() }
        try await until { transcriber.started.contains(1) }
        XCTAssertEqual(transcriber.calls[1], [1, 2])
        transcriber.resolve(1, with: "final")

        let text = try await finish.value
        XCTAssertEqual(text, "final")
        transcriber.resolve(0, with: "late partial")
        try await drain()
        XCTAssertEqual(partials, [])
    }

    func testFinishStopsThePartialLoop() async throws {
        session.start()
        session.append([1])
        let finish = Task { try await session.finish() }
        try await until { transcriber.calls.count == 1 }
        transcriber.resolve(0, with: "final")
        _ = try await finish.value

        clock.advance(by: .seconds(5))
        try await drain()
        XCTAssertEqual(transcriber.calls.count, 1)
        XCTAssertEqual(clock.sleeperCount, 0)
    }

    func testFinishTranscribesWholeBuffer() async throws {
        session.start()
        session.append([1, 2])
        session.append([3])
        session.append([4, 5, 6])

        let finish = Task { try await session.finish() }
        try await until { transcriber.calls.count == 1 }
        XCTAssertEqual(transcriber.calls[0], [1, 2, 3, 4, 5, 6])
        transcriber.resolve(0, with: "whole")
        let text = try await finish.value
        XCTAssertEqual(text, "whole")
    }

    func testCancelStopsPartials() async throws {
        session.start()
        session.append([1])
        try await until { clock.sleeperCount == 1 }

        session.cancel()
        try await until { clock.sleeperCount == 0 }
        clock.advance(by: .seconds(5))
        try await drain()
        XCTAssertEqual(transcriber.calls.count, 0)
    }

    func testCancelDropsPartialInFlight() async throws {
        session.start()
        session.append([1])
        try await tick()
        try await until { transcriber.calls.count == 1 }

        session.cancel()
        transcriber.resolve(0, with: "late partial")
        try await drain()
        XCTAssertEqual(partials, [])
    }

    // MARK: - Long holds

    /// Each partial transcribes the whole buffer so far, so on a long hold
    /// they grow until one misses the 60 s deadline and the service is shut
    /// down under the final. Past the limit, only the final runs.
    func testNoPartialsOnceTheBufferPassesTheLimit() async throws {
        session = Whisper.Session(transcriber: transcriber, partialInterval: .seconds(1), partialSampleLimit: 3, clock: clock)
        session.onPartial = { [weak self] in self?.partials.append($0) }
        session.start()
        session.append([1, 2, 3])
        try await tick()
        try await until { transcriber.calls.count == 1 }
        transcriber.resolve(0, with: "one")
        try await until { partials == ["one"] }

        session.append([4])
        try await tick()
        try await tick()
        try await drain()
        XCTAssertEqual(transcriber.calls.count, 1, "past the limit no partial is asked for")

        // Indexed off the live count, so a red run cannot resolve a partial
        // in the final's place and wait forever.
        let finalIndex = transcriber.calls.count
        let finish = Task { try await session.finish() }
        try await until { transcriber.calls.count == finalIndex + 1 }
        XCTAssertEqual(transcriber.calls[finalIndex], [1, 2, 3, 4], "the final still has everything")
        transcriber.resolve(finalIndex, with: "all of it")
        let final = try await finish.value
        XCTAssertEqual(final, "all of it")
    }

    func testDefaultPartialLimitIsThirtySecondsOfSixteenKilohertzAudio() {
        XCTAssertEqual(Whisper.Session.defaultPartialSampleLimit, 30 * 16000)
    }

    // MARK: - Closing with a partial running

    /// Closing used to stop the loop but leave the running partial to finish
    /// in the service, where the next hold's load queued behind it.
    func testCancelWithAPartialRunningAsksTheServiceToDropIt() async throws {
        session.start()
        session.append([1])
        try await tick()
        try await until { transcriber.started == [0] }
        session.cancel()
        XCTAssertEqual(transcriber.cancelPartialsCalls, 1)
        try await drain()
        XCTAssertEqual(partials, [])
    }

    func testCancelWithNoPartialRunningSendsNothing() {
        session.start()
        session.append([1])
        session.cancel()
        XCTAssertEqual(transcriber.cancelPartialsCalls, 0)
    }

    /// The final preempts a running partial itself; it needs no cancel.
    func testFinishDoesNotSendACancel() async throws {
        session.start()
        session.append([1])
        try await tick()
        try await until { transcriber.started == [0] }
        let finish = Task { try await session.finish() }
        try await until { transcriber.started.contains(1) }
        transcriber.resolve(1, with: "final")
        _ = try await finish.value
        XCTAssertEqual(transcriber.cancelPartialsCalls, 0)
    }
}
