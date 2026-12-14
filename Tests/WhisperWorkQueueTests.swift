// ABOUTME: Tests for WhisperWorkQueue, the service's serial chain: one call at a time, finals preempt partials.
// ABOUTME: Work items are gates the test opens, so ordering is observed rather than timed.

@testable import Atelier
import XCTest

/// A unit of work that records when it starts and finishes only when opened —
/// or, like WhisperKit, when its task is cancelled.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var _started = false
    private var _cancelled = false
    private var continuation: CheckedContinuation<String, any Error>?
    private var openedWith: String?

    var started: Bool {
        lock.withLock { _started }
    }

    var cancelled: Bool {
        lock.withLock { _cancelled }
    }

    func work() async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, any Error>) in
                let (ready, cancelled): (String?, Bool) = lock.withLock {
                    _started = true
                    if let openedWith {
                        return (openedWith, false)
                    }
                    if Task.isCancelled {
                        _cancelled = true
                        return (nil, true)
                    }
                    continuation = c
                    return (nil, false)
                }
                if let ready {
                    c.resume(returning: ready)
                } else if cancelled {
                    c.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            let c = lock.withLock { () -> CheckedContinuation<String, any Error>? in
                defer { continuation = nil }
                if continuation != nil {
                    _cancelled = true
                }
                return continuation
            }
            c?.resume(throwing: CancellationError())
        }
    }

    func open(_ text: String) {
        let c = lock.withLock { () -> CheckedContinuation<String, any Error>? in
            openedWith = text
            defer { continuation = nil }
            return continuation
        }
        c?.resume(returning: text)
    }
}

final class WhisperWorkQueueTests: XCTestCase {
    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("condition not met within 2s", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    func testCallsRunOneAtATime() async throws {
        let queue = WhisperWorkQueue()
        let first = Gate(), second = Gate()
        let a = Task { try await queue.run(.load) { try await first.work() } }
        try await until { first.started }
        let b = Task { try await queue.run(.final) { try await second.work() } }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(second.started, "the second call waits for the first")
        first.open("loaded")
        second.open("text")
        let loaded = try await a.value
        let text = try await b.value
        XCTAssertEqual(loaded, "loaded")
        XCTAssertEqual(text, "text")
    }

    /// The user is waiting on the final: it must not sit behind a partial
    /// whose result is about to be discarded.
    func testFinalCancelsTheRunningPartial() async throws {
        let queue = WhisperWorkQueue()
        let partial = Gate(), final = Gate()
        let p = Task { try await queue.run(.partial) { try await partial.work() } }
        try await until { partial.started }
        let f = Task { try await queue.run(.final) { try await final.work() } }
        try await until { final.started }
        XCTAssertTrue(partial.cancelled)
        final.open("final")
        let text = try await f.value
        XCTAssertEqual(text, "final")
        do {
            _ = try await p.value
            XCTFail("a preempted partial must not produce text")
        } catch {}
    }

    func testFinalSkipsQueuedPartials() async throws {
        let queue = WhisperWorkQueue()
        let load = Gate(), partial = Gate(), final = Gate()
        let l = Task { try await queue.run(.load) { try await load.work() } }
        try await until { load.started }
        let p = Task { try await queue.run(.partial) { try await partial.work() } }
        try await Task.sleep(for: .milliseconds(20))
        let f = Task { try await queue.run(.final) { try await final.work() } }
        try await Task.sleep(for: .milliseconds(20))
        load.open("loaded")
        _ = try await l.value
        try await until { final.started }
        XCTAssertFalse(partial.started, "a partial queued before the final never runs")
        final.open("final")
        let text = try await f.value
        XCTAssertEqual(text, "final")
        do {
            _ = try await p.value
            XCTFail("a skipped partial must not produce text")
        } catch {}
    }

    /// A load is not a final: a partial running when the model is asked for
    /// again still finishes.
    func testLoadDoesNotPreemptAPartial() async throws {
        let queue = WhisperWorkQueue()
        let partial = Gate(), load = Gate()
        let p = Task { try await queue.run(.partial) { try await partial.work() } }
        try await until { partial.started }
        let l = Task { try await queue.run(.load) { try await load.work() } }
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(partial.cancelled)
        partial.open("partial")
        load.open("loaded")
        let text = try await p.value
        _ = try await l.value
        XCTAssertEqual(text, "partial")
    }

    /// The next take's partials are not stale just because an earlier final ran.
    func testPartialAfterAFinalRuns() async throws {
        let queue = WhisperWorkQueue()
        let final = Gate(), partial = Gate()
        final.open("final")
        _ = try await queue.run(.final) { try await final.work() }
        partial.open("partial")
        let text = try await queue.run(.partial) { try await partial.work() }
        XCTAssertEqual(text, "partial")
    }

    /// A session that closes with a partial running asks for it to be
    /// dropped, so the next hold's load does not queue behind it.
    func testCancelPartialsLetsAQueuedLoadRun() async throws {
        let queue = WhisperWorkQueue()
        let partial = Gate(), load = Gate()
        let p = Task { try await queue.run(.partial) { try await partial.work() } }
        try await until { partial.started }
        let l = Task { try await queue.run(.load) { try await load.work() } }
        await queue.cancelPartials()
        try await until { load.started }
        XCTAssertTrue(partial.cancelled)
        load.open("loaded")
        let loaded = try await l.value
        XCTAssertEqual(loaded, "loaded")
        do {
            _ = try await p.value
            XCTFail("a cancelled partial must not produce text")
        } catch {}
    }

    func testCancelPartialsLeavesALoadAlone() async throws {
        let queue = WhisperWorkQueue()
        let load = Gate()
        let l = Task { try await queue.run(.load) { try await load.work() } }
        try await until { load.started }
        await queue.cancelPartials()
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(load.cancelled)
        load.open("loaded")
        let loaded = try await l.value
        XCTAssertEqual(loaded, "loaded")
    }

    /// The service runs each XPC call in its own Task, so a cancel sent as a
    /// session closed can land after the next take's partial was queued. It
    /// must drop only what is running, never stale what comes after it.
    func testALateCancelDoesNotStaleAQueuedPartial() async throws {
        let queue = WhisperWorkQueue()
        let load = Gate(), partial = Gate()
        let l = Task { try await queue.run(.load) { try await load.work() } }
        try await until { load.started }
        let p = Task { try await queue.run(.partial) { try await partial.work() } }
        try await Task.sleep(for: .milliseconds(20))
        await queue.cancelPartials()
        load.open("loaded")
        _ = try await l.value
        try await until { partial.started }
        partial.open("next take's partial")
        let text = try await p.value
        XCTAssertEqual(text, "next take's partial")
    }

    /// A cancel meant for a closed session's partial must never reach the
    /// final the user is waiting on, or a load.
    func testCancelPartialsNeverCancelsARunningFinal() async throws {
        let queue = WhisperWorkQueue()
        let final = Gate()
        let f = Task { try await queue.run(.final) { try await final.work() } }
        try await until { final.started }
        await queue.cancelPartials()
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(final.cancelled)
        final.open("final")
        let text = try await f.value
        XCTAssertEqual(text, "final")
    }

    func testCancelPartialsNeverCancelsARunningLoad() async throws {
        let queue = WhisperWorkQueue()
        let load = Gate()
        let l = Task { try await queue.run(.load) { try await load.work() } }
        try await until { load.started }
        await queue.cancelPartials()
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(load.cancelled)
        load.open("loaded")
        let loaded = try await l.value
        XCTAssertEqual(loaded, "loaded")
    }
}
