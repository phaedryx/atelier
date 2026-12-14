// ABOUTME: Tests for the Whisper XPC client: replies, service errors, interruption and deadlines.
// ABOUTME: A fake WhisperServiceProtocol stands in for the connection, so no XPC service is launched.

@testable import Atelier
import XCTest

/// Ordered record of what the client asked of the wire, shared by the fake and the test.
private final class WireLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [String] = []
    private var _onError: (@Sendable (any Error) -> Void)?

    var events: [String] {
        lock.withLock { _events }
    }

    func record(_ event: String) {
        lock.withLock { _events.append(event) }
    }

    func keep(_ onError: @escaping @Sendable (any Error) -> Void) {
        lock.withLock { _onError = onError }
    }

    func fireError() {
        let handler = lock.withLock { _onError }
        handler?(NSError(domain: NSCocoaErrorDomain, code: NSXPCConnectionInterrupted))
    }
}

private final class FakeService: NSObject, WhisperServiceProtocol, @unchecked Sendable {
    enum Behavior {
        case reply(String?, String?)
        case never
        case interrupt
        /// Replies only after the given delay, to land after a deadline.
        case late(String, TimeInterval)
    }

    let behavior: Behavior
    let log: WireLog

    init(_ behavior: Behavior, log: WireLog) {
        self.behavior = behavior
        self.log = log
    }

    func prepare(modelPath _: String, tokenizerFolder _: String, reply: @escaping @Sendable (String?) -> Void) {
        log.record("prepare")
        switch behavior {
        case let .reply(_, error): reply(error)
        case .never, .late: break
        case .interrupt: DispatchQueue.global().async { self.log.fireError() }
        }
    }

    func transcribe(samples _: Data, partial: Bool, reply: @escaping @Sendable (String?, String?) -> Void) {
        log.record(partial ? "transcribe partial" : "transcribe")
        switch behavior {
        case let .reply(text, error): reply(text, error)
        case .never: break
        case .interrupt: DispatchQueue.global().async { self.log.fireError() }
        case let .late(text, delay):
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) { reply(text, nil) }
        }
    }

    func shutdown() {
        log.record("shutdown")
    }

    func cancelPartials() {
        log.record("cancelPartials")
    }
}

final class WhisperClientTests: XCTestCase {
    private func client(
        _ behavior: FakeService.Behavior,
        log: WireLog = WireLog(),
        transcribeDeadline: Duration = .seconds(5)
    ) -> Whisper.XPCClient {
        let fake = FakeService(behavior, log: log)
        return Whisper.XPCClient(
            makeProxy: { onError in
                log.keep(onError)
                return fake
            },
            invalidate: { log.record("invalidate") },
            transcribeDeadline: transcribeDeadline
        )
    }

    private func error(of work: () async throws -> some Any) async -> Whisper.ClientError? {
        do {
            _ = try await work()
            return nil
        } catch {
            return error as? Whisper.ClientError
        }
    }

    /// The service drops partials for a final, so the flag must reach it.
    func testPartialFlagReachesTheService() async throws {
        let log = WireLog()
        let c = client(.reply("x", nil), log: log)
        _ = try await c.transcribe([0], partial: true)
        _ = try await c.transcribe([0], partial: false)
        XCTAssertEqual(log.events, ["transcribe partial", "transcribe"])
    }

    func testCancelPartialsReachesTheService() {
        let log = WireLog()
        client(.reply("x", nil), log: log).cancelPartials()
        XCTAssertEqual(log.events, ["cancelPartials"])
    }

    func testTranscribeReturnsServiceText() async throws {
        let text = try await client(.reply("hello there", nil)).transcribe([0, 0.1], partial: false)
        XCTAssertEqual(text, "hello there")
    }

    func testServiceErrorStringThrowsServiceError() async {
        let c = client(.reply(nil, "model missing"))
        let caught = await error { try await c.transcribe([0], partial: false) }
        XCTAssertEqual(caught, .service("model missing"))
    }

    func testPrepareServiceErrorStringThrowsServiceError() async {
        let c = client(.reply(nil, "bad tokenizer"))
        let caught = await error { try await c.prepare(modelPath: "/m", tokenizerFolder: "/t") }
        XCTAssertEqual(caught, .service("bad tokenizer"))
    }

    func testInterruptionDuringFinishSurfacesError() async {
        let c = client(.interrupt)
        let caught = await error { try await c.transcribe([0], partial: false) }
        XCTAssertEqual(caught, .interrupted)
    }

    func testMissingProxySurfacesInterrupted() async {
        let c = Whisper.XPCClient(makeProxy: { _ in nil }, invalidate: {})
        let caught = await error { try await c.transcribe([0], partial: false) }
        XCTAssertEqual(caught, .interrupted)
    }

    func testDeadlineMissInvalidatesConnection() async {
        let log = WireLog()
        let c = client(.never, log: log, transcribeDeadline: .milliseconds(50))
        let caught = await error { try await c.transcribe([0], partial: false) }
        XCTAssertEqual(caught, .deadlineExceeded)
        // The hung service is told to exit before the connection is dropped: invalidating
        // alone leaves launchd's stuck process in place for the next connection to reach.
        XCTAssertEqual(log.events, ["transcribe", "shutdown", "invalidate"])
    }

    func testLateReplyAfterDeadlineIsIgnored() async throws {
        let log = WireLog()
        let c = client(.late("too late", 0.2), log: log, transcribeDeadline: .milliseconds(50))
        let caught = await error { try await c.transcribe([0], partial: false) }
        XCTAssertEqual(caught, .deadlineExceeded)
        // A second resume of the continuation would trap; give the late reply time to land.
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(log.events.filter { $0 == "invalidate" }.count, 1)
    }

    func testReplyBeforeDeadlineDoesNotInvalidate() async throws {
        let log = WireLog()
        _ = try await client(.reply("ok", nil), log: log, transcribeDeadline: .milliseconds(50))
            .transcribe([0], partial: false)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(log.events, ["transcribe"])
    }

    func testSamplesRoundTripThroughData() {
        let samples: [Float] = [0, 0.5, -1, .leastNonzeroMagnitude]
        let data = Whisper.encode(samples)
        XCTAssertEqual(data.count, samples.count * MemoryLayout<Float>.size)
        XCTAssertEqual(Whisper.decode(data), samples)
    }

    func testDecodeRejectsPartialSample() {
        let data = Whisper.encode([1, 2]) + Data([0xFF])
        XCTAssertNil(Whisper.decode(data))
    }
}
