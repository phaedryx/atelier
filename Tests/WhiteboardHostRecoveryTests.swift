// ABOUTME: Pins that a whiteboard page whose WebContent process dies comes back, holding the scene on disk.
// ABOUTME: And that the page's main frame cannot be navigated away from the board.

@testable import Atelier
import WebKit
import XCTest

/// These drive a real `Whiteboard.Host`, which works here for the reason
/// `WhiteboardWriteTabTests` gives: `TEST_HOST` is `Atelier.app`, so
/// `Bundle.main` resolves the built bundle.
///
/// They are XCTest rather than harness checks because what is under test is the
/// *host's* reaction to its webview — a navigation delegate and a reload — not
/// anything the page does with an op.
@MainActor
final class WhiteboardHostRecoveryTests: XCTestCase {
    private var workstreamID: UUID!
    private var host: Whiteboard.Host!

    override func setUp() {
        super.setUp()
        workstreamID = UUID()
        host = Whiteboard.Host(workstreamID: workstreamID)
    }

    override func tearDown() {
        host.teardown()
        Whiteboard.Store.sweep(for: workstreamID)
        host = nil
        workstreamID = nil
        super.tearDown()
    }

    private func box(_ id: String, y: Double) -> [String: Any] {
        [
            "kind": "add",
            "elements": [[
                "type": "rectangle", "id": id, "x": 0, "y": y, "width": 120, "height": 60,
            ]],
        ]
    }

    /// Waits for the debounced save to put `id` into `board.excalidraw`.
    private func waitForDisk(containing id: String) async {
        for _ in 0 ..< 50 {
            if Whiteboard.Store.loadScene(for: workstreamID)?.contains("\"\(id)\"") == true {
                return
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("\(id) never reached board.excalidraw")
    }

    /// Kills this host's WebContent process — this test's own child, by pid,
    /// never by pattern. A SIGKILL is a real crash, which is what the delegate
    /// callback exists for; WebKit's own `_killWebContentProcess` is reported as
    /// requested by the client and may not reach the delegate at all.
    private func killWebContent() throws {
        guard let pid = (host.webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value,
              pid > 0
        else { throw XCTSkip("this WebKit does not expose the WebContent pid") }
        XCTAssertEqual(kill(pid, SIGKILL), 0)
    }

    func test_aKilledPageComesBackWithTheSceneOnDiskNotTheOneItStartedWith() async throws {
        // The host was built over an EMPTY board, so the document-start script it
        // captured at init carries no scene. A plain reload would mount empty —
        // and its next save would overwrite this box on disk.
        _ = try await host.liveState()
        _ = try await host.apply(box("survivor", y: 0))
        await waitForDisk(containing: "survivor")

        try killWebContent()

        // Without recovery this waits out the readiness timeout and throws
        // `.notReady` — and every write after it does the same, forever.
        let live = try await host.liveState()
        XCTAssertTrue(live.ids.contains("survivor"), "\(live.ids)")

        // And it is a working page, not only a readable one.
        _ = try await host.apply(box("after", y: 200))
        await waitForDisk(containing: "after")
        XCTAssertTrue(
            Whiteboard.Store.loadScene(for: workstreamID)?.contains("\"survivor\"") == true,
            "the reloaded page's first save dropped what was on disk"
        )
    }

    /// A scene that kills the renderer on load would otherwise reload forever.
    /// Three recoveries a minute, then the board stays down and says `.notReady`.
    func test_aPageThatKeepsDyingIsReloadedOnlyThreeTimesAMinute() async throws {
        _ = try await host.liveState()
        for round in 1 ... 3 {
            try killWebContent()
            let live = try await host.liveState()
            XCTAssertNotNil(live.layout, "recovery \(round) did not bring the page back")
        }

        try killWebContent()
        do {
            _ = try await host.liveState()
            XCTFail("a fourth death in a minute was reloaded")
        } catch let failure as Whiteboard.Host.WriteFailure {
            guard case .notReady = failure else { return XCTFail("\(failure)") }
        }
    }

    /// The write gate must not outlive a page that died under it. A write holding
    /// it is awaiting the page; if that await never ended, every later write to
    /// this board would queue behind it forever, with no `.notReady` and nothing
    /// logged.
    func test_aPageKilledMidWriteDoesNotWedgeTheGate() async throws {
        _ = try await host.liveState()
        let host = try XCTUnwrap(host)
        let doomed = Task { @MainActor in
            try await host.serialized {
                // Holds the gate across a page call that the kill interrupts.
                _ = try await host.webView.callAsyncJavaScript(
                    "await new Promise(r => setTimeout(r, 5000)); return null", contentWorld: .page
                )
            }
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        try killWebContent()
        _ = try? await doomed.value

        // Measured: WebKit fails the pending call when its process dies, which
        // is what releases the gate here, well inside its lease. (Were it not
        // to, the lease would — `test_aWedgedWriterLosesTheGate…` pins that.)
        _ = try await host.serialized { try await host.apply(self.box("after-kill", y: 0)) }
        await waitForDisk(containing: "after-kill")
    }

    /// A writer whose page call never settles — the page alive, its promise
    /// never resolving — is a holder nothing else releases. Without a bound on
    /// the wait, every later write to this board queued behind it for the rest
    /// of the session, with no `.notReady` and nothing logged. A ticket taken
    /// and never returned is exactly that writer, with no page needed.
    func test_aWriterQueuedBehindAWedgedOneIsToldTheBoardIsNotReady() async throws {
        host.writeWaitTimeout = 0.3
        _ = try await host.beginWrite() // never returned: the wedged writer

        let started = Date()
        do {
            let ticket = try await host.beginWrite()
            host.endWrite(ticket)
            XCTFail("a writer queued behind a wedged one was let in")
        } catch let failure as Whiteboard.Host.WriteFailure {
            // Retryable: nothing was posted, which is what `.notReady` promises.
            guard case .notReady = failure else { return XCTFail("\(failure)") }
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    /// The other half: a wedged holder must not keep the board for the session.
    /// Past its lease its caller has already been told the outcome is unknown,
    /// so the gate passes on — and the stale holder's own late `endWrite` must
    /// not then release the writer that took over.
    func test_aWedgedWriterLosesTheGateOnceItsLeaseRunsOut() async throws {
        host.writeWaitTimeout = 0.3
        host.writeLease = 0.5
        let wedged = try await host.beginWrite()
        try await Task.sleep(nanoseconds: 800_000_000)

        let next = try await host.beginWrite() // throws if the lease never ran out
        host.endWrite(wedged) // the stale holder finally returns

        do {
            let third = try await host.beginWrite()
            host.endWrite(third)
            XCTFail("a stale endWrite released the writer that took over")
        } catch let failure as Whiteboard.Host.WriteFailure {
            guard case .notReady = failure else { return XCTFail("\(failure)") }
        }
        host.endWrite(next)
        let after = try await host.beginWrite()
        host.endWrite(after)
    }

    /// What quitting does to an edit made in the last 800ms: the page debounces
    /// saves, so without a flush that edit never reaches disk.
    func test_flushPersistsAnEditStillInsideTheSaveDebounce() async throws {
        _ = try await host.liveState()
        _ = try await host.apply(box("seed", y: 0))
        await waitForDisk(containing: "seed")

        // A user-shaped edit: through Excalidraw's own updateScene, so it reaches
        // disk only by the debounced onChange save, the way a stroke does.
        _ = try await host.webView.callAsyncJavaScript(
            """
            const api = window.__whiteboardDebug.api()
            const els = api.getSceneElements()
            const clone = { ...els[0], id: "late", x: 500, y: 500,
                            version: (els[0].version || 1) + 1, versionNonce: 13579 }
            api.updateScene({ elements: [...els, clone] })
            return null
            """,
            contentWorld: .page
        )
        // The window this exists for: the edit is in the page and not on disk.
        XCTAssertFalse(
            Whiteboard.Store.loadScene(for: workstreamID)?.contains("\"late\"") == true,
            "the edit reached disk before the flush, so this test proves nothing"
        )

        await host.flush()

        // No waiting: when `flush` returns, the save has been handled.
        XCTAssertTrue(
            Whiteboard.Store.loadScene(for: workstreamID)?.contains("\"late\"") == true,
            "the flushed edit is not on disk"
        )
    }

    /// The entry quitting calls: every board the cache holds, under one deadline.
    ///
    /// On a workstream of its own: two live pages over one `board.excalidraw`
    /// (setUp's and the cache's) could each save over the other.
    func test_theCacheFlushesEveryBoardItHolds() async throws {
        let cachedID = UUID()
        defer { Whiteboard.Store.sweep(for: cachedID) }
        let cache = TerminalSurfaceCache()
        cache.terminalApp = { nil }
        XCTAssertFalse(cache.hasWhiteboardHosts)
        let cached = cache.whiteboardHost(for: cachedID)
        defer { cache.removeWhiteboardHost(for: cachedID) }
        XCTAssertTrue(cache.hasWhiteboardHosts)

        _ = try await cached.liveState()
        try await makeLateEdit(on: cached)

        XCTAssertFalse(
            Whiteboard.Store.loadScene(for: cachedID)?.contains("\"late\"") == true,
            "the edit reached disk before the flush, so this test proves nothing"
        )
        let started = Date()
        await cache.flushWhiteboards()
        XCTAssertLessThan(Date().timeIntervalSince(started), Whiteboard.Host.flushTimeout + 0.5)
        XCTAssertTrue(
            Whiteboard.Store.loadScene(for: cachedID)?.contains("\"late\"") == true,
            "the cache's flush did not reach the board"
        )
    }

    /// A board whose page never answers the flush must cost only itself. Run
    /// one after another under the shared deadline, a wedged first board used
    /// it all and every board after it lost its last 800ms.
    func test_aWedgedBoardDoesNotCostTheBoardsFlushedAfterIt() async throws {
        let wedgedID = UUID()
        let wedged = Whiteboard.Host(workstreamID: wedgedID)
        defer {
            wedged.teardown()
            Whiteboard.Store.sweep(for: wedgedID)
        }
        _ = try await wedged.liveState()
        _ = try await host.liveState()
        // The flush's own `return JSON.stringify(…)` now hands back a promise
        // that never settles, so that page's flush never answers. Each promise
        // is kept reachable: unpinned, the wedge let go at random (a serial
        // flush failed this test one run in three), most likely WebKit failing
        // the call once its pending promise was collected.
        _ = try await wedged.webView.callAsyncJavaScript(
            """
            window.__wedged = []
            JSON.stringify = () => { const p = new Promise(() => {}); window.__wedged.push(p); return p }
            return null
            """,
            contentWorld: .page
        )
        try await makeLateEdit(on: host)
        XCTAssertFalse(
            Whiteboard.Store.loadScene(for: workstreamID)?.contains("\"late\"") == true,
            "the edit reached disk before the flush, so this test proves nothing"
        )

        // Inside the page's 800ms debounce, so only the flush can have saved
        // the edit — at the real 1s deadline the debounce would beat it there.
        await Whiteboard.Host.flush([wedged, host], within: 0.3)

        XCTAssertTrue(
            Whiteboard.Store.loadScene(for: workstreamID)?.contains("\"late\"") == true,
            "the board after the wedged one was never flushed"
        )
    }

    /// An edit made the way a user's is — through Excalidraw's own
    /// `updateScene` — so it reaches disk only by the debounced save.
    private func makeLateEdit(on board: Whiteboard.Host) async throws {
        _ = try await board.webView.callAsyncJavaScript(
            """
            const api = window.__whiteboardDebug.api()
            api.updateScene({ elements: [{ type: "rectangle", id: "late", x: 0, y: 0,
              width: 50, height: 50, version: 2, versionNonce: 24680, isDeleted: false,
              angle: 0, strokeColor: "#1e1e1e", backgroundColor: "transparent",
              fillStyle: "solid", strokeWidth: 2, strokeStyle: "solid", roughness: 1,
              opacity: 100, groupIds: [], frameId: null, roundness: null, seed: 1,
              boundElements: [], updated: 1, link: null, locked: false }] })
            return null
            """,
            contentWorld: .page
        )
    }

    func test_theMainFrameCannotBeNavigatedAwayFromTheBoard() async throws {
        _ = try await host.liveState()
        // Another page of the same bundle, on the same scheme — the case a URL
        // check on the scheme alone would let through.
        _ = try? await host.webView.callAsyncJavaScript(
            "location.href = 'atelier-resource://monaco/index.html'; return null",
            contentWorld: .page
        )
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertEqual(host.webView.url?.path, "/whiteboard.html", "\(String(describing: host.webView.url))")
        let live = try await host.liveState()
        XCTAssertNotNil(live.layout)
    }
}
