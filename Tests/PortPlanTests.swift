// ABOUTME: Tests for turning declared ports into per-worktree numbers.
// ABOUTME: Covers stability, per-worktree divergence, fixed reservation, and collisions.

@testable import Atelier
import XCTest

final class PortPlanTests: XCTestCase {
    private let worktree = "/tmp/atelier-test/worktree-a"
    private let allFree: (Int) -> Bool = { _ in true }

    private func config(_ entries: [ProcessCompose.PortEntry]) -> ProcessCompose.PortsConfig {
        ProcessCompose.PortsConfig(entries: entries)
    }

    func testAssignedPortMatchesSaltedHash() {
        let plan = ProcessCompose.PortPlan.resolve(
            config([ProcessCompose.PortEntry(name: "BFF_PORT", kind: .assigned, isBrowser: false)]),
            workingDirectory: worktree,
            isFree: allFree,
            ownPorts: []
        )

        XCTAssertEqual(plan.values["BFF_PORT"], "\(Port.Allocator.port(for: worktree, salt: "BFF_PORT"))")
    }

    func testFixedPortIsUsedVerbatim() {
        let plan = ProcessCompose.PortPlan.resolve(
            config([ProcessCompose.PortEntry(name: "RAILS_PORT", kind: .fixed(3005), isBrowser: false)]),
            workingDirectory: worktree,
            isFree: allFree,
            ownPorts: []
        )

        XCTAssertEqual(plan.values["RAILS_PORT"], "3005")
    }

    /// A fixed port is reserved before anything is assigned, so an assigned
    /// port can never land on it — even when the hash says it should.
    func testAssignedPortNeverCollidesWithAFixedOne() {
        let hashed = Port.Allocator.port(for: worktree, salt: "BFF_PORT")

        let plan = ProcessCompose.PortPlan.resolve(
            config([
                ProcessCompose.PortEntry(name: "BFF_PORT", kind: .assigned, isBrowser: false),
                ProcessCompose.PortEntry(name: "PINNED", kind: .fixed(hashed), isBrowser: false),
            ]),
            workingDirectory: worktree,
            isFree: allFree,
            ownPorts: []
        )

        XCTAssertEqual(plan.values["PINNED"], "\(hashed)")
        XCTAssertNotEqual(plan.values["BFF_PORT"], "\(hashed)")
    }

    func testAssignedPortsDifferPerWorktree() {
        let entries = [ProcessCompose.PortEntry(name: "BFF_PORT", kind: .assigned, isBrowser: false)]

        let a = ProcessCompose.PortPlan.resolve(config(entries), workingDirectory: worktree, isFree: allFree, ownPorts: [])
        let b = ProcessCompose.PortPlan.resolve(config(entries), workingDirectory: "/tmp/atelier-test/worktree-b", isFree: allFree, ownPorts: [])

        XCTAssertNotEqual(a.values["BFF_PORT"], b.values["BFF_PORT"])
    }

    /// The same worktree must produce the same number every run, or a bookmark
    /// or OAuth redirect saved against it breaks on the next start.
    func testAssignedPortIsStableAcrossResolutions() {
        let entries = [ProcessCompose.PortEntry(name: "BFF_PORT", kind: .assigned, isBrowser: false)]

        let first = ProcessCompose.PortPlan.resolve(config(entries), workingDirectory: worktree, isFree: allFree, ownPorts: [])
        let second = ProcessCompose.PortPlan.resolve(config(entries), workingDirectory: worktree, isFree: allFree, ownPorts: [])

        XCTAssertEqual(first.values["BFF_PORT"], second.values["BFF_PORT"])
    }

    func testAssignedPortSkipsPortsInUse() {
        let hashed = Port.Allocator.port(for: worktree, salt: "BFF_PORT")

        let plan = ProcessCompose.PortPlan.resolve(
            config([ProcessCompose.PortEntry(name: "BFF_PORT", kind: .assigned, isBrowser: false)]),
            workingDirectory: worktree,
            isFree: { $0 != hashed },
            ownPorts: []
        )

        XCTAssertEqual(plan.values["BFF_PORT"], "\(hashed + 1)")
    }

    /// The workstream's own running server holds its own port, so the probe
    /// reads it as taken. Walking past it moved `WEB_PORT` to the next number on
    /// every workspace visit — the browser, every new tab and every check then
    /// pointed at a port nothing listened on. A port the workstream's own run
    /// was detected on is ours.
    func testAPortTheWorkstreamsOwnRunHoldsIsKept() {
        let hashed = Port.Allocator.port(for: worktree, salt: "WEB_PORT")

        let plan = ProcessCompose.PortPlan.resolve(
            config([ProcessCompose.PortEntry(name: "WEB_PORT", kind: .assigned, isBrowser: true)]),
            workingDirectory: worktree,
            isFree: { $0 != hashed },
            ownPorts: [hashed]
        )

        XCTAssertEqual(plan.values["WEB_PORT"], "\(hashed)")
        XCTAssertEqual(plan.browserPort, hashed)
    }

    /// The run legitimately moved at Start because a stranger held the hashed
    /// port. Re-resolving while it runs must keep the moved port, not walk past
    /// the run's own listener to a third one.
    func testARunThatMovedPastAStrangerKeepsItsMovedPort() {
        let hashed = Port.Allocator.port(for: worktree, salt: "WEB_PORT")

        let plan = ProcessCompose.PortPlan.resolve(
            config([ProcessCompose.PortEntry(name: "WEB_PORT", kind: .assigned, isBrowser: false)]),
            workingDirectory: worktree,
            isFree: { $0 != hashed && $0 != hashed + 1 },
            ownPorts: [hashed + 1]
        )

        XCTAssertEqual(plan.values["WEB_PORT"], "\(hashed + 1)")
    }

    func testAssignedPortsNeverCollideWithEachOther() {
        let entries = (1 ... 20).map { ProcessCompose.PortEntry(name: "PORT_\($0)", kind: .assigned, isBrowser: false) }

        let plan = ProcessCompose.PortPlan.resolve(config(entries), workingDirectory: worktree, isFree: allFree, ownPorts: [])

        XCTAssertEqual(Set(plan.values.values).count, entries.count)
    }

    func testBrowserPortIsReported() {
        let plan = ProcessCompose.PortPlan.resolve(
            config([
                ProcessCompose.PortEntry(name: "BFF_PORT", kind: .assigned, isBrowser: true),
                ProcessCompose.PortEntry(name: "VITE_PORT", kind: .assigned, isBrowser: false),
            ]),
            workingDirectory: worktree,
            isFree: allFree,
            ownPorts: []
        )

        XCTAssertEqual(plan.browserPort.map(String.init), plan.values["BFF_PORT"])
    }

    func testNoBrowserPortWhenNoneDeclared() {
        let plan = ProcessCompose.PortPlan.resolve(
            config([ProcessCompose.PortEntry(name: "BFF_PORT", kind: .assigned, isBrowser: false)]),
            workingDirectory: worktree,
            isFree: allFree,
            ownPorts: []
        )

        XCTAssertNil(plan.browserPort)
    }

    /// A fixed browser port can never show up in `detectedPorts` — that comes
    /// from scanning the launched command's own child-process tree, and
    /// `fixed` exists for ports registered off the machine. `Port.isWaitingForServer`
    /// needs to know this to avoid waiting on detection that can never resolve.
    func testBrowserPortIsFixedWhenDeclaredFixed() {
        let plan = ProcessCompose.PortPlan.resolve(
            config([ProcessCompose.PortEntry(name: "OAUTH_PORT", kind: .fixed(4000), isBrowser: true)]),
            workingDirectory: worktree,
            isFree: allFree,
            ownPorts: []
        )

        XCTAssertEqual(plan.browserPort, 4000)
        XCTAssertTrue(plan.browserPortIsFixed)
    }

    func testBrowserPortIsNotFixedWhenAssigned() {
        let plan = ProcessCompose.PortPlan.resolve(
            config([ProcessCompose.PortEntry(name: "BFF_PORT", kind: .assigned, isBrowser: true)]),
            workingDirectory: worktree,
            isFree: allFree,
            ownPorts: []
        )

        XCTAssertFalse(plan.browserPortIsFixed)
    }
}
