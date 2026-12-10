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
            livePorts: [:]
        )

        XCTAssertEqual(plan.values["BFF_PORT"], "\(Port.Allocator.port(for: worktree, salt: "BFF_PORT"))")
    }

    func testFixedPortIsUsedVerbatim() {
        let plan = ProcessCompose.PortPlan.resolve(
            config([ProcessCompose.PortEntry(name: "RAILS_PORT", kind: .fixed(3005), isBrowser: false)]),
            workingDirectory: worktree,
            isFree: allFree,
            livePorts: [:]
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
            livePorts: [:]
        )

        XCTAssertEqual(plan.values["PINNED"], "\(hashed)")
        XCTAssertNotEqual(plan.values["BFF_PORT"], "\(hashed)")
    }

    func testAssignedPortsDifferPerWorktree() {
        let entries = [ProcessCompose.PortEntry(name: "BFF_PORT", kind: .assigned, isBrowser: false)]

        let a = ProcessCompose.PortPlan.resolve(config(entries), workingDirectory: worktree, isFree: allFree, livePorts: [:])
        let b = ProcessCompose.PortPlan.resolve(config(entries), workingDirectory: "/tmp/atelier-test/worktree-b", isFree: allFree, livePorts: [:])

        XCTAssertNotEqual(a.values["BFF_PORT"], b.values["BFF_PORT"])
    }

    /// The same worktree must produce the same number every run, or a bookmark
    /// or OAuth redirect saved against it breaks on the next start.
    func testAssignedPortIsStableAcrossResolutions() {
        let entries = [ProcessCompose.PortEntry(name: "BFF_PORT", kind: .assigned, isBrowser: false)]

        let first = ProcessCompose.PortPlan.resolve(config(entries), workingDirectory: worktree, isFree: allFree, livePorts: [:])
        let second = ProcessCompose.PortPlan.resolve(config(entries), workingDirectory: worktree, isFree: allFree, livePorts: [:])

        XCTAssertEqual(first.values["BFF_PORT"], second.values["BFF_PORT"])
    }

    func testAssignedPortSkipsPortsInUse() {
        let hashed = Port.Allocator.port(for: worktree, salt: "BFF_PORT")

        let plan = ProcessCompose.PortPlan.resolve(
            config([ProcessCompose.PortEntry(name: "BFF_PORT", kind: .assigned, isBrowser: false)]),
            workingDirectory: worktree,
            isFree: { $0 != hashed },
            livePorts: [:]
        )

        XCTAssertEqual(plan.values["BFF_PORT"], "\(hashed + 1)")
    }

    /// The workstream's own running server holds its own port, so the probe
    /// reads it as taken. Walking past it moved `WEB_PORT` to the next number on
    /// every workspace visit — the browser, every new tab and every check then
    /// pointed at a port nothing listened on. While the run is live, a
    /// variable keeps the value the run was started with.
    func testAVariableKeepsTheValueItsLiveRunWasStartedWith() {
        let hashed = Port.Allocator.port(for: worktree, salt: "WEB_PORT")

        let plan = ProcessCompose.PortPlan.resolve(
            config([ProcessCompose.PortEntry(name: "WEB_PORT", kind: .assigned, isBrowser: true)]),
            workingDirectory: worktree,
            isFree: { $0 != hashed },
            livePorts: ["WEB_PORT": hashed]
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
            livePorts: ["WEB_PORT": hashed + 1]
        )

        XCTAssertEqual(plan.values["WEB_PORT"], "\(hashed + 1)")
    }

    /// A live value is only ever reused for its own name. A variable the run
    /// was not started with — `ports.yaml` grew one mid-run — resolves as
    /// usual, and walks past a port the run holds for something else.
    func testAVariableTheRunWasNotStartedWithIsResolvedFresh() {
        let web = Port.Allocator.port(for: worktree, salt: "WEB_PORT")
        let test = Port.Allocator.port(for: worktree, salt: "TEST_PORT")

        let plan = ProcessCompose.PortPlan.resolve(
            config([
                ProcessCompose.PortEntry(name: "WEB_PORT", kind: .assigned, isBrowser: false),
                ProcessCompose.PortEntry(name: "TEST_PORT", kind: .assigned, isBrowser: false),
            ]),
            workingDirectory: worktree,
            isFree: { $0 != web && $0 != test },
            livePorts: ["WEB_PORT": web]
        )

        XCTAssertEqual(plan.values["WEB_PORT"], "\(web)")
        XCTAssertNotEqual(plan.values["TEST_PORT"], "\(test)")
    }

    /// A live value that is now pinned by a `fixed:` entry is not reused:
    /// two names on one number is the one thing the plan never does.
    func testALiveValueAFixedEntryNowClaimsIsNotReused() {
        let web = Port.Allocator.port(for: worktree, salt: "WEB_PORT")

        let plan = ProcessCompose.PortPlan.resolve(
            config([
                ProcessCompose.PortEntry(name: "PINNED", kind: .fixed(web), isBrowser: false),
                ProcessCompose.PortEntry(name: "WEB_PORT", kind: .assigned, isBrowser: false),
            ]),
            workingDirectory: worktree,
            isFree: allFree,
            livePorts: ["WEB_PORT": web]
        )

        XCTAssertEqual(plan.values["PINNED"], "\(web)")
        XCTAssertNotEqual(plan.values["WEB_PORT"], "\(web)")
    }

    func testAssignedPortsNeverCollideWithEachOther() {
        let entries = (1 ... 20).map { ProcessCompose.PortEntry(name: "PORT_\($0)", kind: .assigned, isBrowser: false) }

        let plan = ProcessCompose.PortPlan.resolve(config(entries), workingDirectory: worktree, isFree: allFree, livePorts: [:])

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
            livePorts: [:]
        )

        XCTAssertEqual(plan.browserPort.map(String.init), plan.values["BFF_PORT"])
    }

    func testNoBrowserPortWhenNoneDeclared() {
        let plan = ProcessCompose.PortPlan.resolve(
            config([ProcessCompose.PortEntry(name: "BFF_PORT", kind: .assigned, isBrowser: false)]),
            workingDirectory: worktree,
            isFree: allFree,
            livePorts: [:]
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
            livePorts: [:]
        )

        XCTAssertEqual(plan.browserPort, 4000)
        XCTAssertTrue(plan.browserPortIsFixed)
    }

    func testBrowserPortIsNotFixedWhenAssigned() {
        let plan = ProcessCompose.PortPlan.resolve(
            config([ProcessCompose.PortEntry(name: "BFF_PORT", kind: .assigned, isBrowser: true)]),
            workingDirectory: worktree,
            isFree: allFree,
            livePorts: [:]
        )

        XCTAssertFalse(plan.browserPortIsFixed)
    }
}
