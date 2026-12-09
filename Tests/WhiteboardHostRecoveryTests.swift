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
