// ABOUTME: Tests that hook events reach the app carrying the surface they came from.
// ABOUTME: Drives the real HTTP listener, since the envelope parsing is what's under test.

@testable import Atelier
import Darwin
import XCTest

final class HookEventReceiverTests: XCTestCase {
    private var receiver: HookEventReceiver {
        HookEventReceiver.shared
    }

    override func tearDown() {
        receiver.onEvent = nil
        receiver.onPermissionRequest = nil
        receiver.onPing = nil
        receiver.onStatusLine = nil
        super.tearDown()
    }

    /// Blocks until the listener reports a port, or the deadline passes.
    private func waitForBoundPort(timeout: TimeInterval = 10) -> UInt16? {
        let deadline = Date().addingTimeInterval(timeout)
        var port: UInt16?
        while Date() < deadline, port == nil {
            port = receiver.boundPort
            if port == nil {
                usleep(20_000)
            }
        }
        return port
    }

    /// Blocks until the listener reports *no* port, or the deadline passes.
    private func waitForNoBoundPort(timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if receiver.boundPort == nil {
                return true
            }
            usleep(20_000)
        }
        return false
    }

    // MARK: - Surviving a listener that ends

    /// **A listener that reaches a terminal state used to end hook delivery for
    /// the whole session.** `setupListener` guards on `listener == nil` to stay
    /// idempotent, and neither `.failed` nor `.cancelled` cleared the property —
    /// so the receiver held a dead listener forever and every later `start()`
    /// returned immediately. That is exactly the "No Signal" the probe reports,
    /// with nothing in the app able to repair it.
    ///
    /// Driven through a cancel rather than a real failure because the two share
    /// `listenerEnded`, and a bind failure cannot be provoked on demand.
    func test_aListenerThatEndsOnItsOwn_isRebuiltRatherThanEndingTheSession() throws {
        receiver.start()
        let first = try XCTUnwrap(waitForBoundPort(), "hook receiver did not bind a port")

        receiver._testCancelListenerWithoutStopping()
        XCTAssertTrue(waitForNoBoundPort(), "the cancelled listener never let go of its port")

        // No second `start()`: the receiver is expected to repair itself, because
        // nothing in the app retries. `AtelierApp` calls `start()` exactly once,
        // at launch.
        let rebuilt = try XCTUnwrap(
            waitForBoundPort(),
            "the receiver never rebuilt its listener; hook delivery is dead for the session"
        )
        XCTAssertGreaterThan(rebuilt, 0)
        _ = first
    }

    // MARK: - Isolation from the machine

    /// This suite binds a *real* listener. `hook-port` is the single rendezvous
    /// every Claude Code session on the machine reads — `atelier-hook` is
    /// installed globally in `~/.claude/settings.json` and cannot know which
    /// process wrote the file — so a test process that publishes its port there
    /// is handed the live traffic of every running session.
    ///
    /// That is not hypothetical. It is what made the `isIgnored` cases fail at
    /// random: `agentToolStart`/`agentToolDone` from a real session, for the
    /// developer's own checkout, arrived inside an inverted expectation's window.
    /// Worse than the flake, the permission cases here install handlers that
    /// answer `.allow` and `.deny`, so a real permission prompt could be decided
    /// by a test — and `stop()` would then delete the app's port file on the way
    /// out, since a suite that published its own port is the file's named owner
    /// and passes `ownsPortFile`.
    ///
    /// Nothing here needs the file; every helper reads `boundPort` directly.
    func test_aTestProcessDoesNotPublishItsPortToTheSharedFile() throws {
        let path = NSString(string: "~/Library/Caches/atelier/hook-port").expandingTildeInPath

        receiver.start()
        let port = try XCTUnwrap(waitForBoundPort(), "hook receiver did not bind a port")

        let published = (try? String(contentsOfFile: path, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertNotEqual(
            published, String(port),
            "the suite advertised its own listener as the app's; live hook traffic will land in these tests"
        )
    }

    // MARK: - Permission requests

    /// POSTs to `/permission` and returns the response *body* — which for this
    /// one route is the decision document, so the reply is the thing under test
    /// rather than an acknowledgement of it.
    private func postPermission(
        toolName: String = "Bash",
        toolInput: [String: Any] = ["command": "ls"],
        readTimeout: TimeInterval = 10
    ) throws -> String {
        receiver.start()

        let deadline = Date().addingTimeInterval(10)
        var port: UInt16?
        while Date() < deadline, port == nil {
            port = receiver.boundPort
            if port == nil {
                usleep(20_000)
            }
        }
        let resolved = try XCTUnwrap(port, "hook receiver did not bind a port")

        let envelope: [String: Any] = [
            "event_input": [
                "hook_event_name": "PermissionRequest",
                "tool_name": toolName,
                "tool_input": toolInput,
            ],
            "project_dir": "/tmp/atelier-hook-test",
            "surface_id": "",
        ]
        let payload = try JSONSerialization.data(withJSONObject: envelope)
        let head = "POST /permission HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: \(payload.count)\r\n\r\n"
        var request = Data(head.utf8)
        request.append(payload)

        // Off the main thread, deliberately. `hold` hands the request to the app
        // with `DispatchQueue.main.async`, so a test that sat on the main thread
        // waiting for the reply would deadlock against the very handler it is
        // testing — and then read back an empty body, which is *also* a
        // legitimate answer, so the hang would show up as a wrong result rather
        // than as a hang. `wait(for:)` keeps the main runloop turning instead.
        var body = ""
        let received = expectation(description: "permission response")
        DispatchQueue.global().async {
            body = Self.exchange(port: resolved, request: request, readTimeout: readTimeout)
            received.fulfill()
        }
        wait(for: [received], timeout: readTimeout + 10)
        return body
    }

    /// Sends one request and reads the whole response, returning its body.
    private static func exchange(port: UInt16, request: Data, readTimeout: TimeInterval) -> String {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }

        // Without a receive timeout the read below never returns when the app
        // does not answer at all, which is one of the failures these tests exist
        // to report rather than hang on.
        var timeout = timeval(tv_sec: Int(readTimeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return "" }
        let length = request.count
        _ = request.withUnsafeBytes { Darwin.send(fd, $0.baseAddress!, length, 0) }

        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let read = Darwin.recv(fd, &buffer, buffer.count, 0)
            guard read > 0 else { break }
            response.append(contentsOf: buffer[0 ..< read])
        }

        let text = String(decoding: response, as: UTF8.self)
        guard let separator = text.range(of: "\r\n\r\n") else { return "" }
        return String(text[separator.upperBound...])
    }

    func test_permissionRequest_repliesWithTheDecisionTheAppGives() throws {
        receiver.onPermissionRequest = { _, _, respond in respond(.allow) }
        XCTAssertEqual(try postPermission(), HookEventReceiver.decisionBody(.allow))
    }

    func test_permissionRequest_repliesWithADenial() throws {
        receiver.onPermissionRequest = { _, _, respond in respond(.deny) }
        let body = try postPermission()
        XCTAssertTrue(body.contains("\"behavior\":\"deny\""))
    }

    /// Empty is not a degenerate case, it is the fallback: the hook script only
    /// echoes a body containing `hookSpecificOutput`, so nothing reaches Claude
    /// Code's stdin parser and it asks in the terminal as it always would.
    func test_permissionRequest_withNoDecision_repliesEmpty() throws {
        receiver.onPermissionRequest = { _, _, respond in respond(nil) }
        XCTAssertEqual(try postPermission(), "")
    }

    /// The state during launch: the app is up, the listener is bound, and
    /// nothing has installed a handler yet. Every Claude session on the machine
    /// reaches this path, so it has to answer rather than queue.
    func test_permissionRequest_withNoHandler_repliesEmptyRatherThanHanging() throws {
        receiver.onPermissionRequest = nil
        XCTAssertEqual(try postPermission(readTimeout: 5), "")
    }

    func test_permissionRequest_carriesTheToolAndItsInput() throws {
        var seen: PendingPermission?
        receiver.onPermissionRequest = { _, request, respond in
            seen = request
            respond(nil)
        }
        _ = try postPermission(toolName: "Bash", toolInput: ["command": "rm -rf build"])

        XCTAssertEqual(seen?.toolName, "Bash")
        XCTAssertEqual(seen?.detail, "rm -rf build", "the whole point is not having to grep a phrase for this")
    }

    func test_permissionRequest_alsoReportsThatSomethingIsWaiting() throws {
        var events: [AgentEvent] = []
        let reported = expectation(description: "status routed")
        reported.assertForOverFulfill = false
        receiver.onEvent = { _, event in
            events.append(event)
            reported.fulfill()
        }
        receiver.onPermissionRequest = { _, _, respond in respond(nil) }

        _ = try postPermission()
        wait(for: [reported], timeout: 10)

        // `contains` rather than an exact match: the receiver is a singleton and
        // routes on the main queue, so an event from a neighbouring case can
        // still be in flight. What is under test is that this one is produced.
        XCTAssertTrue(
            events.contains { $0.status == "permissionRequired" },
            "the row must light up even when nobody here can answer"
        )
    }

    /// The regression this pairs with: a held connection is taken out of
    /// `connections` precisely so the half-open reaper cannot cancel it. Left in,
    /// it was killed `connectionTimeout` into a hold that may run for 90 seconds,
    /// with the banner still on screen.
    func test_aHeldPermissionSurvivesTheReadDeadline() throws {
        let previous = HookEventReceiver.connectionTimeout
        HookEventReceiver.connectionTimeout = 0.3
        addTeardownBlock { HookEventReceiver.connectionTimeout = previous }

        receiver.onPermissionRequest = { _, _, respond in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { respond(.allow) }
        }

        XCTAssertEqual(try postPermission(), HookEventReceiver.decisionBody(.allow))
    }

    /// POSTs one hook envelope over a raw socket — the same shape `atelier-hook`
    /// sends with curl — and returns the events the receiver produced.
    private func post(
        _ envelope: [String: Any],
        timeout: TimeInterval = 10,
        headers: [String: String] = [:]
    ) throws -> [AgentEvent] {
        var received: [AgentEvent] = []
        let delivered = expectation(description: "hook event routed")
        delivered.assertForOverFulfill = false
        receiver.onEvent = { _, event in
            received.append(event)
            delivered.fulfill()
        }

        let fd = try sendEnvelope(envelope, timeout: timeout, headers: headers)
        defer { close(fd) }
        wait(for: [delivered], timeout: timeout)
        return received
    }

    /// POSTs an envelope the receiver is meant to *ignore*, and fails if anything
    /// comes out of it. An event the mapper drops has no arrival to wait for, so
    /// this waits out a window instead of one.
    private func postExpectingNothing(_ envelope: [String: Any], headers: [String: String] = [:]) throws {
        let quiet = expectation(description: "no hook event routed")
        quiet.isInverted = true
        receiver.onEvent = { _, _ in quiet.fulfill() }

        let fd = try sendEnvelope(envelope, timeout: 10, headers: headers)
        defer { close(fd) }
        wait(for: [quiet], timeout: 1)
    }

    /// Opens a socket to the listener and writes one envelope to it. Returns the
    /// descriptor so the caller can hold the connection open until it has
    /// finished waiting — closing it here would race the receiver's read.
    private func sendEnvelope(
        _ envelope: [String: Any],
        timeout: TimeInterval,
        target: String = "/hook",
        headers: [String: String] = [:]
    ) throws -> Int32 {
        receiver.start()

        // Ask the listener for its port rather than reading hook-port: the file
        // may still hold the number a previous run of the app wrote.
        let deadline = Date().addingTimeInterval(timeout)
        var port: UInt16?
        while Date() < deadline, port == nil {
            port = receiver.boundPort
            if port == nil {
                usleep(20_000)
            }
        }
        let resolved = try XCTUnwrap(port, "hook receiver did not bind a port")

        let body = try JSONSerialization.data(withJSONObject: envelope)
        let extra = headers.map { "\($0.key): \($0.value)\r\n" }.joined()
        let head = "POST \(target) HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\n\(extra)Content-Length: \(body.count)\r\n\r\n"
        var request = Data(head.utf8)
        request.append(body)

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = resolved.bigEndian
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(connected, 0, "could not reach the hook receiver")
        _ = request.withUnsafeBytes { Darwin.send(fd, $0.baseAddress!, request.count, 0) }
        return fd
    }

    func test_surfaceID_isCarriedFromTheEnvelopeOntoEveryEvent() throws {
        let surfaceID = UUID().uuidString
        let events = try post([
            "event_input": ["hook_event_name": "Stop", "agent_id": "main"],
            "project_dir": "/tmp/atelier-hook-test",
            "surface_id": surfaceID,
        ])

        XCTAssertFalse(events.isEmpty)
        XCTAssertTrue(events.allSatisfy { $0.surfaceID == surfaceID })
    }

    func test_missingSurfaceID_readsAsNil() throws {
        // What a Claude session started outside Atelier sends: the hook is
        // installed globally, and the variable simply isn't in its environment.
        let events = try post([
            "event_input": ["hook_event_name": "Stop", "agent_id": "main"],
            "project_dir": "/tmp/atelier-hook-test",
            "surface_id": "",
        ])

        XCTAssertFalse(events.isEmpty)
        XCTAssertTrue(events.allSatisfy { $0.surfaceID == nil })
    }

    // MARK: - Session lifecycle

    private func sessionEnvelope(_ input: [String: Any]) -> [String: Any] {
        ["event_input": input, "project_dir": "/tmp/atelier-hook-test", "surface_id": ""]
    }

    func test_sessionStart_fromStartup_endsWhateverThePreviousSessionLeft() throws {
        let events = try post(sessionEnvelope(["hook_event_name": "SessionStart", "source": "startup"]))
        XCTAssertEqual(events.map(\.type), [.agentSessionStarted])
    }

    func test_sessionStart_fromClear_endsWhateverThePreviousSessionLeft() throws {
        let events = try post(sessionEnvelope(["hook_event_name": "SessionStart", "source": "clear"]))
        XCTAssertEqual(events.map(\.type), [.agentSessionStarted])
    }

    /// `resume` and `compact` continue a session that is already running.
    /// Compaction in particular fires mid-turn: treating it as a new session
    /// would wipe live subagents off the roster while they are still working.
    func test_sessionStart_fromResume_isIgnored() throws {
        try postExpectingNothing(sessionEnvelope(["hook_event_name": "SessionStart", "source": "resume"]))
    }

    func test_sessionStart_fromCompact_isIgnored() throws {
        try postExpectingNothing(sessionEnvelope(["hook_event_name": "SessionStart", "source": "compact"]))
    }

    func test_sessionStart_withNoSource_isIgnored() throws {
        // An unrecognised or absent source is not evidence of a new session, and
        // clearing a live roster is the more destructive way to be wrong.
        try postExpectingNothing(sessionEnvelope(["hook_event_name": "SessionStart"]))
    }

    func test_sessionEnd_reportsTheSessionOver() throws {
        let events = try post(sessionEnvelope(["hook_event_name": "SessionEnd", "reason": "exit"]))
        XCTAssertEqual(events.map(\.type), [.agentSessionEnded])
        XCTAssertEqual(events.first?.agentId, "main")
    }

    // MARK: - Cursor's turn events

    /// Cursor CLI names its end-of-turn hook `stop`, lowercase. It means what
    /// Claude Code's `Stop` means: the turn is over and the agent is idle.
    func test_cursorStop_readsAsTheMainAgentGoingIdle() throws {
        let events = try post(sessionEnvelope(["hook_event_name": "stop", "status": "completed"]))
        XCTAssertEqual(events.map(\.type), [.agentIdle])
        XCTAssertEqual(events.first?.agentId, "main")
    }

    /// Cursor's `beforeSubmitPrompt` is Claude Code's `UserPromptSubmit`.
    func test_cursorBeforeSubmitPrompt_readsAsThePromptBeingSubmitted() throws {
        let events = try post(sessionEnvelope(["hook_event_name": "beforeSubmitPrompt", "prompt": "hi"]))
        XCTAssertEqual(events.map(\.type), [.agentWaiting])
        XCTAssertEqual(events.first?.agentId, "main")
    }

    /// A Cursor payload's `transcript_path` names a Cursor transcript, which
    /// the context meter would read as Claude's format. It is not attached.
    func test_cursorEvents_doNotCarryTheirTranscriptPath() throws {
        let events = try post(sessionEnvelope([
            "hook_event_name": "stop",
            "cursor_version": "2026.10.19",
            "transcript_path": "/Users/me/.cursor/projects/x/agent-transcripts/a/a.jsonl",
        ]))
        XCTAssertEqual(events.map(\.type), [.agentIdle])
        XCTAssertNil(events.first?.transcriptPath)
    }

    // MARK: - Compaction

    func test_preCompact_carriesAnActivity() throws {
        let events = try post(sessionEnvelope(["hook_event_name": "PreCompact", "trigger": "auto"]))
        XCTAssertEqual(events.map(\.status), ["compacting"])
        XCTAssertEqual(events.first?.activity, "Compacting context")
    }

    func test_postCompact_takesTheActivityAway() throws {
        let events = try post(sessionEnvelope(["hook_event_name": "PostCompact", "trigger": "auto"]))
        XCTAssertEqual(events.map(\.status), ["compacted"])
        XCTAssertNil(events.first?.activity)
    }

    func test_transcriptPathIsStampedOntoSessionAndCompactionEvents() throws {
        let events = try post([
            "event_input": [
                "hook_event_name": "PostCompact",
                "transcript_path": "/tmp/atelier-hook-test/session.jsonl",
            ],
            "project_dir": "/tmp/atelier-hook-test",
            "surface_id": "",
        ])
        XCTAssertEqual(events.first?.transcriptPath, "/tmp/atelier-hook-test/session.jsonl")
    }

    // MARK: - Connection deadline

    /// A local client that opens a connection, sends half a header and goes
    /// quiet used to leave `receiveData` recursing forever with the connection
    /// pinned in `connections` for the life of the process.
    func test_aHalfOpenRequestIsClosedByTheReadDeadline() throws {
        let previous = HookEventReceiver.connectionTimeout
        HookEventReceiver.connectionTimeout = 0.5
        addTeardownBlock { HookEventReceiver.connectionTimeout = previous }

        receiver.start()
        let deadline = Date().addingTimeInterval(10)
        var port: UInt16?
        while Date() < deadline, port == nil {
            port = receiver.boundPort
            if port == nil {
                usleep(20_000)
            }
        }
        let resolved = try XCTUnwrap(port, "hook receiver did not bind a port")

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = resolved.bigEndian
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(connected, 0, "could not reach the hook receiver")

        // Headers that never end, and a body that never arrives.
        let partial = Data("POST /hook HTTP/1.1\r\nContent-Length: 4096\r\n".utf8)
        _ = partial.withUnsafeBytes { Darwin.send(fd, $0.baseAddress!, partial.count, 0) }

        let closed = Date().addingTimeInterval(10)
        while Date() < closed, receiver.connectionCount > 0 {
            usleep(50_000)
        }
        XCTAssertEqual(receiver.connectionCount, 0, "the stalled connection was never reaped")
    }

    // MARK: - Chunked delivery and the size ceiling

    /// Opens a socket to the listener, with SIGPIPE off and both directions on a
    /// deadline. The tests below deliberately write to a connection the receiver
    /// is closing under them, and an unhandled SIGPIPE takes the whole test
    /// process with it.
    private func connectToListener(timeout: TimeInterval = 10) throws -> Int32 {
        receiver.start()
        let resolved = try XCTUnwrap(waitForBoundPort(timeout: timeout), "hook receiver did not bind a port")

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var window = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &window, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &window, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = resolved.bigEndian
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(connected, 0, "could not reach the hook receiver")
        return fd
    }

    @discardableResult
    private func write(_ bytes: Data, to fd: Int32) -> Int {
        bytes.withUnsafeBytes { Darwin.send(fd, $0.baseAddress!, bytes.count, 0) }
    }

    /// Blocks until the receiver closes its end of `fd`. A zero-length read is
    /// the FIN; `ECONNRESET` is the same answer arriving less politely.
    private func receiverClosed(_ fd: Int32) -> Bool {
        var scratch = [UInt8](repeating: 0, count: 256)
        while true {
            let read = Darwin.recv(fd, &scratch, scratch.count, 0)
            if read == 0 {
                return true
            }
            if read < 0 {
                return errno == ECONNRESET
            }
            // A response body: keep reading until the connection itself ends.
        }
    }

    /// Delivers one request split so that `separatorBytesInFirstChunk` of the
    /// header's `\r\n\r\n` arrive before the boundary and the rest after it, then
    /// splits the body across another boundary. Returns the events produced.
    ///
    /// The fd is held open until the event has arrived, and that is not fussiness:
    /// closing it fires `isComplete`, whose branch re-scans the whole buffer from
    /// byte 0 and would find the separator however broken the incremental resume
    /// was. The delays are for the same reason — back-to-back loopback writes
    /// coalesce into a single `receive`, and then nothing straddles anything.
    private func requestSplitAcrossHeaderEnd(separatorBytesInFirstChunk: Int) throws -> [AgentEvent] {
        var received: [AgentEvent] = []
        let delivered = expectation(description: "hook event routed")
        delivered.assertForOverFulfill = false
        receiver.onEvent = { _, event in
            received.append(event)
            delivered.fulfill()
        }

        let body = try JSONSerialization.data(withJSONObject: [
            "event_input": ["hook_event_name": "Stop", "agent_id": "main"],
            "project_dir": "/tmp/atelier-hook-test",
            "surface_id": "",
        ])
        let head = "POST /hook HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\n\r\n"
        var request = Data(head.utf8)
        let headerEnd = request.count
        request.append(body)

        let firstBoundary = headerEnd - 4 + separatorBytesInFirstChunk
        let secondBoundary = headerEnd + body.count / 2

        let fd = try connectToListener()
        defer { close(fd) }
        write(request[..<firstBoundary], to: fd)
        usleep(150_000)
        write(request[firstBoundary ..< secondBoundary], to: fd)
        usleep(150_000)
        write(request[secondBoundary...], to: fd)

        wait(for: [delivered], timeout: 10)
        return received
    }

    /// The header separator can land across a chunk boundary, so the scan resumes
    /// from `previousCount - 3` rather than from byte 0. Three is exactly the most
    /// of `\r\n\r\n` that can lie behind the boundary, and the last case here is
    /// the one that pins the number: resume at `previousCount` and the separator
    /// is never seen, so the request never completes and this fails by timeout.
    func test_aSeparatorSplitAcrossChunks_stillCompletesTheRequest() throws {
        for split in 1 ... 3 {
            let events = try requestSplitAcrossHeaderEnd(separatorBytesInFirstChunk: split)
            XCTAssertEqual(events.count, 1, "\(split) separator byte(s) before the boundary lost the request")
        }
    }

    /// Nothing used to bound how much a connection could accumulate. It does now,
    /// and a client past the ceiling is hung up on rather than buffered further.
    ///
    /// The read deadline is pushed far out so that a close observed here can only
    /// be the ceiling's.
    func test_aRequestPastTheSizeCeiling_isClosedRatherThanBuffered() throws {
        let previous = HookEventReceiver.connectionTimeout
        HookEventReceiver.connectionTimeout = 120
        addTeardownBlock { HookEventReceiver.connectionTimeout = previous }

        let quiet = expectation(description: "no hook event routed")
        quiet.isInverted = true
        receiver.onEvent = { _, _ in quiet.fulfill() }

        let fd = try connectToListener()
        defer { close(fd) }

        // Headers that never end, so the ceiling is the only thing that can stop
        // this — no Content-Length to bound it and no body to complete.
        write(Data("POST /hook HTTP/1.1\r\nHost: 127.0.0.1\r\n".utf8), to: fd)
        let chunk = Data(repeating: UInt8(ascii: "A"), count: 64 * 1024)
        var sent = 0
        while sent <= HookEventReceiver.maximumRequestBytes + chunk.count {
            let wrote = write(chunk, to: fd)
            // The receiver hung up mid-write, which is the outcome under test.
            if wrote <= 0 {
                break
            }
            sent += wrote
        }

        XCTAssertTrue(receiverClosed(fd), "the oversized request was buffered instead of refused")
        wait(for: [quiet], timeout: 1)
    }

    /// A `Content-Length` past the ceiling is refused when it is read, not after
    /// the bytes have been buffered up to it one chunk at a time.
    func test_anOutsizedContentLength_isRefusedWithoutWaitingForTheBody() throws {
        let previous = HookEventReceiver.connectionTimeout
        HookEventReceiver.connectionTimeout = 120
        addTeardownBlock { HookEventReceiver.connectionTimeout = previous }

        let fd = try connectToListener()
        defer { close(fd) }

        let declared = HookEventReceiver.maximumRequestBytes + 1
        let head = "POST /hook HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: \(declared)\r\n\r\n"
        write(Data(head.utf8), to: fd)

        XCTAssertTrue(receiverClosed(fd), "the receiver settled in to wait for \(declared) bytes")
    }

    /// The payload `HookChannelProbe` sends is the one request that must never be
    /// refused — the probe is what tells the app the channel is alive at all, so a
    /// ceiling that rejected it would report the channel down by enforcing itself.
    func test_theChannelProbesOwnPayload_isFarBelowTheCeiling() throws {
        let payload = try JSONSerialization.data(withJSONObject: [
            "hook_event_name": HookEventReceiver.pingEventName,
            "nonce": UUID().uuidString,
            "session_id": UUID().uuidString,
        ])
        XCTAssertLessThan(payload.count * 1000, HookEventReceiver.maximumRequestBytes)
    }

    // MARK: - Tool brackets pair

    /// An MCP call is a tool call like any other, and often a slow one. Dropping
    /// its `PreToolUse` left it with no open bracket, so the stall sweep saw
    /// pure silence and had nothing to exempt — the reason a slow MCP tool read
    /// as a wedged agent.
    func test_mcpToolCall_opensABracket() throws {
        let events = try post([
            "event_input": [
                "hook_event_name": "PreToolUse",
                "tool_name": "mcp__scenius__read",
                "agent_id": "main",
            ],
            "project_dir": "/tmp/atelier-hook-test",
            "surface_id": "",
        ])

        XCTAssertEqual(events.map(\.type), [.agentToolStart])
        XCTAssertEqual(events.first?.activity, "scenius/read")
    }

    /// The meta tools stay filtered — but on *both* sides. A `PostToolUse` the
    /// mapper let through for a `PreToolUse` it dropped closed a bracket that
    /// was never opened.
    func test_metaTool_isFilteredOnBothSidesOfTheBracket() throws {
        try postExpectingNothing([
            "event_input": ["hook_event_name": "PreToolUse", "tool_name": "Skill", "agent_id": "main"],
            "project_dir": "/tmp/atelier-hook-test",
            "surface_id": "",
        ])
        try postExpectingNothing([
            "event_input": ["hook_event_name": "PostToolUse", "tool_name": "Skill", "agent_id": "main"],
            "project_dir": "/tmp/atelier-hook-test",
            "surface_id": "",
        ])
    }

    /// An ordinary tool still closes its bracket.
    func test_ordinaryTool_closesItsBracket() throws {
        let events = try post([
            "event_input": ["hook_event_name": "PostToolUse", "tool_name": "Bash", "agent_id": "main"],
            "project_dir": "/tmp/atelier-hook-test",
            "surface_id": "",
        ])

        XCTAssertEqual(events.map(\.type), [.agentToolDone])
    }

    // MARK: - Turns that end without Stop

    private func hookEnvelope(_ input: [String: Any]) -> [String: Any] {
        ["event_input": input, "project_dir": "/tmp/atelier-hook-test", "surface_id": ""]
    }

    /// A tool that fails fires `PostToolUseFailure` *instead of* `PostToolUse`.
    /// Unregistered, the bracket `PreToolUse` opened never closed, and the
    /// sweep exempted a dead tool call for the whole grace period.
    func test_aFailedTool_closesItsBracket() throws {
        let events = try post(hookEnvelope([
            "hook_event_name": "PostToolUseFailure",
            "tool_name": "Bash",
            "error": "Command exited with non-zero status code 1",
        ]))
        XCTAssertEqual(events.map(\.type), [.agentToolDone])
    }

    /// The meta tools stay filtered on this side of the bracket too.
    func test_aFailedMetaTool_reportsNothing() throws {
        try postExpectingNothing(hookEnvelope(["hook_event_name": "PostToolUseFailure", "tool_name": "Skill"]))
    }

    /// An API error ends the turn with `StopFailure` and no `Stop`. Without it
    /// the row read Working, then Stalled, for a session sitting at its prompt.
    func test_stopFailure_endsTheTurn() throws {
        let events = try post(hookEnvelope(["hook_event_name": "StopFailure", "error": "rate_limit"]))
        XCTAssertEqual(events.map(\.type), [.agentIdle])
        XCTAssertEqual(events.first?.agentId, "main")
    }

    /// `idle_prompt` is the one signal that follows a turn the user
    /// interrupted: neither `Stop` nor `StopFailure` fires for one.
    func test_idlePromptNotification_reportsThatTheAgentIsAtItsPrompt() throws {
        let events = try post(hookEnvelope([
            "hook_event_name": "Notification",
            "notification_type": "idle_prompt",
            "message": "Claude is waiting for your input",
        ]))
        XCTAssertEqual(events.map(\.type), [.agentStatus])
        XCTAssertEqual(events.first?.status, AgentEvent.idlePromptStatus)
    }

    /// Classified by `notification_type`, not by grepping the message.
    func test_permissionPromptNotification_isClassifiedByItsType() throws {
        let events = try post(hookEnvelope([
            "hook_event_name": "Notification",
            "notification_type": "permission_prompt",
            "message": "Claude needs your go-ahead to use Bash",
        ]))
        XCTAssertEqual(events.first?.status, "permissionRequired")
    }

    /// A typed notification that is neither says nothing about the turn —
    /// even when its text happens to mention a permission.
    func test_anUnrelatedNotificationType_reportsNothing() throws {
        try postExpectingNothing(hookEnvelope([
            "hook_event_name": "Notification",
            "notification_type": "auth_success",
            "message": "Permission granted to your account",
        ]))
    }

    // MARK: - Who may post

    /// A web page can reach a loopback port: a `fetch` or a form POST is a
    /// "simple request" the browser sends without asking, so any page open in
    /// any browser could forge an agent's state. Browsers always say where such
    /// a request came from, and nothing that legitimately posts here — curl
    /// from `atelier-hook` — sends an `Origin`.
    func test_aRequestFromAWebPage_isRefused() throws {
        try postExpectingNothing(
            hookEnvelope(["hook_event_name": "Stop"]),
            headers: ["Origin": "https://example.com"]
        )
    }

    func test_aRequestFromAWebPage_isRefusedWhateverTheHeadersCase() throws {
        try postExpectingNothing(
            hookEnvelope(["hook_event_name": "Stop"]),
            headers: ["origin": "null"]
        )
    }

    /// The port and the token are two files, so a hook that runs while
    /// another build is launching can pair the old port with the new token.
    /// While a missing token is taken anyway, refusing a wrong one buys no
    /// protection and loses that event, so it is taken too.
    func test_aRequestWithAnotherLaunchsToken_isTakenWhileTokensAreOptional() throws {
        let events = try post(
            hookEnvelope(["hook_event_name": "Stop"]),
            headers: ["X-Atelier-Hook-Token": "another-launchs-token"]
        )
        XCTAssertEqual(events.map(\.type), [.agentIdle])
    }

    func test_aRequestWithThisLaunchsToken_isTaken() throws {
        let events = try post(hookEnvelope(["hook_event_name": "Stop"]), headers: ["x-atelier-hook-token": receiver.token])
        XCTAssertEqual(events.map(\.type), [.agentIdle])
    }

    /// Whether a request without a token is taken is a policy switch:
    /// `atelier-hook` scripts bundled before the token send none, and the
    /// settings.json entry can still point at one.
    func test_aMissingOrWrongToken_isTakenOnlyWhileTokensAreOptional() {
        XCTAssertTrue(HookEventReceiver.authorizes(presented: nil, expected: "t", required: false))
        XCTAssertFalse(HookEventReceiver.authorizes(presented: nil, expected: "t", required: true))
        XCTAssertTrue(HookEventReceiver.authorizes(presented: "t", expected: "t", required: true))
        XCTAssertTrue(HookEventReceiver.authorizes(presented: "u", expected: "t", required: false))
        XCTAssertFalse(HookEventReceiver.authorizes(presented: "u", expected: "t", required: true))
        XCTAssertFalse(HookEventReceiver.authorizes(presented: "", expected: "t", required: true))
    }

    func test_theToken_isLongAndDiffersPerReceiver() {
        XCTAssertGreaterThanOrEqual(receiver.token.count, 32)
        XCTAssertNotEqual(HookEventReceiver.makeToken(), HookEventReceiver.makeToken())
    }

    // MARK: - Channel liveness ping

    /// `HookChannelProbe` posts this envelope through the real `atelier-hook`
    /// script and concludes the channel is up when its nonce comes back out
    /// here. Nothing else in the app can tell it the delivery path works.
    func test_ping_reportsItsNonce() throws {
        let nonce = UUID().uuidString
        var seen: String?
        let arrived = expectation(description: "ping nonce reported")
        receiver.onPing = { received in
            seen = received
            arrived.fulfill()
        }

        let fd = try sendEnvelope([
            "event_input": ["hook_event_name": "AtelierPing", "nonce": nonce],
            "project_dir": "",
            "surface_id": "",
        ], timeout: 10)
        defer { close(fd) }
        wait(for: [arrived], timeout: 10)

        XCTAssertEqual(seen, nonce)
    }

    /// The ping must not look like agent activity: an envelope that reset a
    /// workstream's stall clock would make the probe's own traffic the reason
    /// the channel looked healthy.
    func test_ping_producesNoAgentEvents() throws {
        receiver.onPing = { _ in }
        try postExpectingNothing([
            "event_input": ["hook_event_name": "AtelierPing", "nonce": UUID().uuidString],
            "project_dir": "/tmp/atelier-hook-test",
            "surface_id": "",
        ])
    }

    /// A ping with no nonce is not a ping. Reporting one would let a malformed
    /// envelope satisfy a probe that is waiting for a specific nonce.
    func test_ping_withoutANonceIsNotReported() throws {
        let quiet = expectation(description: "no nonce reported")
        quiet.isInverted = true
        receiver.onPing = { _ in quiet.fulfill() }

        let fd = try sendEnvelope([
            "event_input": ["hook_event_name": "AtelierPing"],
            "project_dir": "",
            "surface_id": "",
        ], timeout: 10)
        defer { close(fd) }
        wait(for: [quiet], timeout: 1)
    }

    // MARK: - The status line channel

    /// Posts one status line envelope and returns what `onStatusLine` was
    /// handed, or nil if nothing was delivered inside `timeout`.
    private func postStatusLine(
        _ envelope: [String: Any],
        timeout: TimeInterval = 10,
        expectDelivery: Bool = true
    ) throws -> (projectDir: String, surfaceID: String?, reading: StatusLine.Reading)? {
        var received: (projectDir: String, surfaceID: String?, reading: StatusLine.Reading)?
        let delivered = expectation(description: "status line delivered")
        delivered.assertForOverFulfill = false
        delivered.isInverted = !expectDelivery
        receiver.onStatusLine = { projectDir, surfaceID, reading in
            received = (projectDir, surfaceID, reading)
            delivered.fulfill()
        }

        let fd = try sendEnvelope(envelope, timeout: timeout, target: "/statusline")
        defer { close(fd) }
        wait(for: [delivered], timeout: expectDelivery ? timeout : 1)
        return received
    }

    func test_statusLinePayload_reachesTheAppWithItsFiguresAndSurface() throws {
        let surfaceID = UUID().uuidString
        let delivered = try XCTUnwrap(postStatusLine([
            "payload": [
                "workspace": ["project_dir": "/tmp/atelier-hook-test"],
                "context_window": ["total_input_tokens": 45127, "context_window_size": 1_000_000],
            ],
            "surface_id": surfaceID,
        ]))

        XCTAssertEqual(delivered.projectDir, "/tmp/atelier-hook-test")
        XCTAssertEqual(delivered.surfaceID, surfaceID)
        XCTAssertEqual(delivered.reading, StatusLine.Reading(usedTokens: 45127, limitTokens: 1_000_000))
    }

    /// The status line runs on every assistant message, and `context_window` is
    /// absent until the session's first API response. Nothing to report is an
    /// ordinary state on this route, not a fault.
    func test_statusLinePayload_withoutAContextWindowIsDropped() throws {
        let delivered = try postStatusLine([
            "payload": ["workspace": ["project_dir": "/tmp/atelier-hook-test"]],
            "surface_id": "",
        ], expectDelivery: false)

        XCTAssertNil(delivered)
    }

    /// The hook route's envelope has `project_dir` at the top level; this one
    /// carries the launch directory inside Claude Code's own payload. Posting a
    /// hook envelope here must not be read as a status line.
    func test_statusLineRoute_ignoresAHookEnvelope() throws {
        let delivered = try postStatusLine([
            "event_input": ["hook_event_name": "Stop", "agent_id": "main"],
            "project_dir": "/tmp/atelier-hook-test",
            "surface_id": "",
        ], expectDelivery: false)

        XCTAssertNil(delivered)
    }

    // MARK: - Owning the rendezvous file

    /// `hook-port` is one file shared by every Atelier on the machine, and
    /// `atelier-hook` exits 0 without posting when it is missing. So an instance
    /// that deletes a file naming somebody else's port does not merely starve
    /// itself — it silences hook delivery for **every** Claude Code session on
    /// the machine, including the instance that was receiving them.
    ///
    /// That is reachable with one release app running: quitting a debug build
    /// from a worktree took the file with it. Hence the rule — only the instance
    /// the file currently names may remove it.
    func test_anInstanceTheFileNamesMayRemoveIt() {
        XCTAssertTrue(HookEventReceiver.ownsPortFile(contents: "60798", ownPort: 60798))
    }

    /// `writePortFile` writes the bare number, but a file edited or written by
    /// anything else may carry a trailing newline, and a quitting owner must
    /// still recognise its own port there.
    func test_trailingWhitespaceDoesNotHideOwnership() {
        XCTAssertTrue(HookEventReceiver.ownsPortFile(contents: "60798\n", ownPort: 60798))
    }

    /// The case that caused the bug: another instance launched, overwrote the
    /// file, and this one is now quitting.
    func test_aFileNamingAnotherInstanceIsLeftAlone() {
        XCTAssertFalse(HookEventReceiver.ownsPortFile(contents: "60983", ownPort: 60798))
    }

    /// Never bound — `setupListener` failed, or `stop()` arrived before the
    /// listener reported ready. An instance with no port of its own cannot be
    /// the owner of anything.
    func test_anInstanceThatNeverBoundOwnsNothing() {
        XCTAssertFalse(HookEventReceiver.ownsPortFile(contents: "60798", ownPort: nil))
    }

    /// Absent or unreadable. Nothing to delete, and "unreadable" must not be
    /// read as "mine" — the file may be another instance's, written in an
    /// encoding this read did not expect.
    func test_anUnreadableFileIsNotOwned() {
        XCTAssertFalse(HookEventReceiver.ownsPortFile(contents: nil, ownPort: 60798))
    }

    /// A number that is not this port, however similar. Pinned because a
    /// prefix or substring comparison would pass the cases above and delete a
    /// sibling's file.
    func test_aSimilarNumberIsNotOwnership() {
        XCTAssertFalse(HookEventReceiver.ownsPortFile(contents: "607980", ownPort: 60798))
        XCTAssertFalse(HookEventReceiver.ownsPortFile(contents: "6079", ownPort: 60798))
    }
}
