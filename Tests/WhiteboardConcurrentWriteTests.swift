// ABOUTME: Pins that two agent writes racing for one board do not place on the same snapshot.
// ABOUTME: Unplaced elements from concurrent whiteboard_add calls must not overlap.

@testable import Atelier
import XCTest

/// A real `Whiteboard.Host` behind the real `WorkspaceActions` entry points —
/// the setup `WhiteboardWriteTabTests` uses, for the reason it gives.
///
/// The race: each write reads the board's `nextY` from the page, then measures,
/// then applies. Those are three awaits, and two writes interleaving across them
/// both read the same `nextY` and stack their elements on top of each other —
/// correct in the digest, since every coordinate reads exactly as placed, and
/// wrong only in the picture.
@MainActor
final class WhiteboardConcurrentWriteTests: XCTestCase {
    /// Held here because `WorkspaceActions` holds it weakly.
    private var projectList: ProjectList!
    private var surfaceCache: TerminalSurfaceCache!
    private var workstreamID: UUID!

    override func setUp() {
        super.setUp()
        let id = UUID()
        workstreamID = id
        let list = ProjectList()
        list.items = [Project(
            name: "app",
            directory: "/repos/app",
            workstreams: [Workstream(name: "calm-teal-parser", worktreePath: "/repos/app/calm-teal-parser", id: id)]
        )]
        projectList = list
        surfaceCache = TerminalSurfaceCache()
        surfaceCache.terminalApp = { nil }
        WorkspaceActions.shared.projectList = list
        WorkspaceActions.shared.surfaceCache = surfaceCache
    }

    override func tearDown() {
        surfaceCache.removeWhiteboardHost(for: workstreamID)
        Whiteboard.Store.sweep(for: workstreamID)
        WorkspaceActions.shared.projectList = nil
        WorkspaceActions.shared.surfaceCache = nil
        projectList = nil
        surfaceCache = nil
        workstreamID = nil
        super.tearDown()
    }

    private func add(_ text: String) async throws -> Whiteboard.Write.Rect {
        let added = try await WorkspaceActions.shared.whiteboardAdd(
            workstreamID: workstreamID,
            elementsJSON: #"[{"kind":"box","text":"\#(text)"}]"#
        )
        return try XCTUnwrap(added.rects.first?.rect, "\(added)")
    }

    private func overlaps(_ a: Whiteboard.Write.Rect, _ b: Whiteboard.Write.Rect) -> Bool {
        a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height
    }

    func test_twoConcurrentUnplacedAddsDoNotLandOnEachOther() async throws {
        // Warm the page first, so both racers start from a mounted board rather
        // than one of them paying the cold mount alone and losing the race.
        _ = try await add("seed")

        // Two main-actor tasks, as two IPC requests are: neither blocks the
        // other, so they interleave at every await the write path makes.
        let first = Task { try await self.add("first racer") }
        let second = Task { try await self.add("second racer") }
        let a = try await first.value
        let b = try await second.value

        XCTAssertFalse(overlaps(a, b), "first=\(a) second=\(b)")
    }
}
