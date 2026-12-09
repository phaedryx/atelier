// ABOUTME: Tests for the IPC.Store actor.
// ABOUTME: Covers registration, liveness/TTL, send, broadcast, delete-on-read receive, requeue, and caps.

@testable import Atelier
import XCTest

final class IPCStoreTests: XCTestCase {
    // MARK: - Helpers

    private func makeStore() -> IPC.Store {
        IPC.Store()
    }

    // ==================== 1. Register Peer ====================

    func test_registerPeer_returnsValidPeer() async {
        // Arrange
        let store = makeStore()

        // Act
        let peer = await store.registerPeer(name: "terminal-1", role: "terminal")

        // Assert
        XCTAssertFalse(peer.id.uuidString.isEmpty,
                       "Peer should have a non-empty UUID")
        XCTAssertEqual(peer.name, "terminal-1",
                       "Peer name should match the registered name")
        XCTAssertEqual(peer.role, "terminal",
                       "Peer role should match the registered role")
        XCTAssertNotNil(peer.lastSeen,
                        "Peer lastSeen should be set")
        XCTAssertNotNil(peer.registeredAt,
                        "Peer registeredAt should be set")
        // lastSeen and registeredAt should be very close to now
        let now = Date()
        XCTAssertTrue(now.timeIntervalSince(peer.lastSeen) < 2.0,
                      "lastSeen should be within 2 seconds of now")
        XCTAssertTrue(now.timeIntervalSince(peer.registeredAt) < 2.0,
                      "registeredAt should be within 2 seconds of now")
    }

    // ==================== 2. List Peers ====================

    func test_listPeers_returnsRegisteredPeers() async {
        // Arrange
        let store = makeStore()
        let peer1 = await store.registerPeer(name: "terminal-1", role: "terminal")
        let peer2 = await store.registerPeer(name: "sidebar", role: "plugin")

        // Act
        let peers = await store.listPeers()

        // Assert
        XCTAssertEqual(peers.count, 2,
                       "listPeers should return both registered peers")
        let peerIDs = Set(peers.map(\.id))
        XCTAssertTrue(peerIDs.contains(peer1.id),
                      "Should contain peer1")
        XCTAssertTrue(peerIDs.contains(peer2.id),
                      "Should contain peer2")
    }

    // ==================== 3. Remove Peer ====================

    func test_removePeer_removesPeerAndInbox() async throws {
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")

        // Send a message so peerA has inbox content
        _ = try await store.sendMessage(from: peerB.id, to: peerA.id, content: "hello")

        // Act
        await store.removePeer(id: peerA.id)

        // Assert
        let peers = await store.listPeers()
        XCTAssertEqual(peers.count, 1,
                       "Only peerB should remain after removing peerA")
        XCTAssertEqual(peers.first?.id, peerB.id)

        // peerA's inbox should also be gone
        let messages = await store.receiveMessages(for: peerA.id)
        XCTAssertTrue(messages.isEmpty,
                      "Removed peer's inbox should be empty")
    }

    // ==================== 4. Send Message ====================

    func test_sendMessage_deliversToRecipient() async throws {
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")

        // Act
        let message = try await store.sendMessage(
            from: peerA.id, to: peerB.id, content: "hello from A"
        )

        // Assert
        XCTAssertEqual(message.from, .peer(peerA.id))
        XCTAssertEqual(message.to, peerB.id)
        XCTAssertEqual(message.content, "hello from A")
        XCTAssertFalse(message.id.uuidString.isEmpty,
                       "Message should have a valid UUID")

        // Recipient should have the message in their inbox
        let inbox = await store.receiveMessages(for: peerB.id)
        XCTAssertEqual(inbox.count, 1,
                       "Recipient should have exactly 1 message")
        XCTAssertEqual(inbox.first?.content, "hello from A")
    }

    // ==================== 5. Send Message — Unregistered Sender ====================

    func test_sendMessage_unregisteredSender_throws() async {
        // Arrange
        let store = makeStore()
        let peerB = await store.registerPeer(name: "B", role: "terminal")
        let fakeID = UUID()

        // Act & Assert
        do {
            _ = try await store.sendMessage(
                from: fakeID, to: peerB.id, content: "should fail"
            )
            XCTFail("Expected IPC.Error.unregisteredPeer to be thrown")
        } catch let error as IPC.Error {
            if case .unregisteredPeer = error {
                // Expected
            } else {
                XCTFail("Expected .unregisteredPeer, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    // ==================== 6. Send Message — Unknown Recipient ====================

    func test_sendMessage_unknownRecipient_throws() async {
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let unknownID = UUID()

        // Act & Assert
        do {
            _ = try await store.sendMessage(
                from: peerA.id, to: unknownID, content: "no one home"
            )
            XCTFail("Expected IPC.Error.peerNotFound to be thrown")
        } catch let error as IPC.Error {
            if case let .peerNotFound(id) = error {
                XCTAssertEqual(id, unknownID,
                               "peerNotFound should carry the unknown peer's UUID")
            } else {
                XCTFail("Expected .peerNotFound, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    // ==================== 7. Broadcast ====================

    func test_broadcast_sendsToAllOtherPeers() async throws {
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")
        let peerC = await store.registerPeer(name: "C", role: "plugin")

        // Act
        let messages = try await store.broadcast(from: peerA.id, content: "announcement", to: store.listPeers().map(\.id))

        // Assert — messages delivered to B and C, not A
        XCTAssertEqual(messages.count, 2,
                       "Broadcast should create messages for all peers except sender")

        let recipientIDs = Set(messages.map(\.to))
        XCTAssertTrue(recipientIDs.contains(peerB.id),
                      "Broadcast should deliver to peerB")
        XCTAssertTrue(recipientIDs.contains(peerC.id),
                      "Broadcast should deliver to peerC")
        XCTAssertFalse(recipientIDs.contains(peerA.id),
                       "Broadcast should NOT deliver to sender")

        // Verify inboxes
        let inboxB = await store.receiveMessages(for: peerB.id)
        XCTAssertEqual(inboxB.count, 1)
        XCTAssertEqual(inboxB.first?.content, "announcement")

        let inboxC = await store.receiveMessages(for: peerC.id)
        XCTAssertEqual(inboxC.count, 1)
        XCTAssertEqual(inboxC.first?.content, "announcement")

        // Sender's inbox should be empty
        let inboxA = await store.receiveMessages(for: peerA.id)
        XCTAssertTrue(inboxA.isEmpty,
                      "Sender should not receive their own broadcast")
    }

    // ==================== 8. Receive Messages ====================

    func test_receiveMessages_returnsSentMessages() async throws {
        // Contract updated for Round 7 (delete-on-read): a receiveMessages
        // call returns every message currently in the peer's inbox, and
        // deletes them from the inbox in the same call — a message it
        // returns will not be returned again by a later call. That
        // second half of the contract (and the sibling-peer/later-message
        // isolation it implies) has its own dedicated tests below, under
        // "Round 7: delete-on-read (at-most-once)"; this test only covers
        // the first receive returning what was sent.
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")

        let msg1 = try await store.sendMessage(
            from: peerA.id, to: peerB.id, content: "first"
        )
        let msg2 = try await store.sendMessage(
            from: peerA.id, to: peerB.id, content: "second"
        )

        // Act
        let inbox = await store.receiveMessages(for: peerB.id)

        // Assert
        XCTAssertEqual(inbox.count, 2,
                       "Should return both sent messages")
        let messageIDs = Set(inbox.map(\.id))
        XCTAssertTrue(messageIDs.contains(msg1.id),
                      "Should contain first message")
        XCTAssertTrue(messageIDs.contains(msg2.id),
                      "Should contain second message")
    }

    // ==================== 10. Message Limit ====================

    /// A full inbox refuses the new message rather than evicting the oldest.
    /// Eviction told the newest sender "Delivered" and then threw away a
    /// message whose sender had been told the same thing — so a "Delivered"
    /// could be false, and nobody would ever learn it. A refusal reaches the
    /// sender who can act on it.
    func test_messageLimit_refusesTheNewestAndKeepsEveryDeliveredMessage() async throws {
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")

        for i in 0 ..< 100 {
            _ = try await store.sendMessage(from: peerA.id, to: peerB.id, content: "msg-\(i)")
        }
        do {
            _ = try await store.sendMessage(from: peerA.id, to: peerB.id, content: "msg-100")
            XCTFail("the 101st message must be refused")
        } catch let error as IPC.Error {
            guard case .inboxFull = error else { return XCTFail("expected inboxFull, got \(error)") }
            XCTAssertTrue(error.localizedDescription.contains("B"), "the refusal must name the recipient: \(error.localizedDescription)")
        }

        let contents = await store.receiveMessages(for: peerB.id).map(\.content)
        XCTAssertEqual(contents.count, 100)
        XCTAssertEqual(contents.first, "msg-0", "a message its sender was told was delivered must not be evicted")
        XCTAssertFalse(contents.contains("msg-100"))
    }

    func test_broadcast_skipsAFullInboxAndReportsWhichOne() async throws {
        let store = makeStore()
        let sender = await store.registerPeer(name: "S", role: "")
        let full = await store.registerPeer(name: "F", role: "")
        let roomy = await store.registerPeer(name: "R", role: "")
        for i in 0 ..< 100 {
            _ = try await store.sendMessage(from: sender.id, to: full.id, content: "msg-\(i)")
        }

        let delivered = try await store.broadcast(from: sender.id, content: "hello", to: [full.id, roomy.id])

        XCTAssertEqual(delivered.map(\.to), [roomy.id])
        let fullContents = await store.receiveMessages(for: full.id).map(\.content)
        XCTAssertEqual(fullContents.count, 100)
        XCTAssertEqual(fullContents.first, "msg-0")
    }

    /// Atelier's own notices are not peer chatter and are not refused: a
    /// verification verdict landing in a full inbox would otherwise be lost.
    func test_systemMessages_areDeliveredToAFullInbox() async throws {
        let store = makeStore()
        let sender = await store.registerPeer(name: "S", role: "")
        let full = await store.registerPeer(name: "F", role: "")
        for i in 0 ..< 100 {
            _ = try await store.sendMessage(from: sender.id, to: full.id, content: "msg-\(i)")
        }

        let notice = try await store.deliverSystemMessage(from: "atelier/verification", to: full.id, content: "done")

        XCTAssertNotNil(notice)
        let contents = await store.receiveMessages(for: full.id).map(\.content)
        XCTAssertEqual(contents.count, 101)
        XCTAssertEqual(contents.first, "msg-0")
    }

    /// One read is bounded by bytes, not by count: 100 messages at the 64KB
    /// content cap is 6.4MB in one tool result, far past what an MCP client
    /// will show — and the read is delete-on-read, so what it truncated was
    /// gone. What does not fit stays queued, in order.
    func test_receive_drainsOnlyWhatFitsTheBudget_andLeavesTheRestQueued() async throws {
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "")
        let peerB = await store.registerPeer(name: "B", role: "")
        let big = String(repeating: "x", count: 40_000)
        for i in 0 ..< 3 {
            _ = try await store.sendMessage(from: peerA.id, to: peerB.id, content: "\(i)" + big)
        }

        let first = await store.receiveMessages(for: peerB.id, maxBytes: 65_536)
        XCTAssertEqual(first.map { $0.content.prefix(1) }, ["0"])
        let remaining = await store.inboxCount(for: peerB.id)
        XCTAssertEqual(remaining, 2)

        let second = await store.receiveMessages(for: peerB.id, maxBytes: 65_536)
        XCTAssertEqual(second.map { $0.content.prefix(1) }, ["1"])
    }

    /// A single message larger than the budget still comes out — otherwise it
    /// would block the inbox forever. The content cap keeps it under 64KB.
    func test_receive_alwaysReturnsAtLeastOneMessage() async throws {
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "")
        let peerB = await store.registerPeer(name: "B", role: "")
        _ = try await store.sendMessage(from: peerA.id, to: peerB.id, content: String(repeating: "x", count: 100))

        let got = await store.receiveMessages(for: peerB.id, maxBytes: 10)
        XCTAssertEqual(got.count, 1)
    }

    // ==================== 11. Peer TTL ====================

    func test_peerTTL_expiresOldPeers() async {
        // Arrange
        let store = makeStore()
        let freshPeer = await store.registerPeer(name: "fresh", role: "terminal")
        let stalePeer = await store.registerPeer(name: "stale", role: "terminal")

        // Note: stale peer has no in-flight message → unread-message pin rule does
        // not apply. Pure lastSeen TTL expiration is the only relevant signal here.
        // Artificially set stalePeer's lastSeen to 11 minutes ago
        let elevenMinutesAgo = Date().addingTimeInterval(-11 * 60)
        await store._testSetPeerLastSeen(peerId: stalePeer.id, date: elevenMinutesAgo)

        // Act
        let peers = await store.listPeers()

        // Assert
        XCTAssertEqual(peers.count, 1,
                       "Only non-expired peers should be returned")
        XCTAssertEqual(peers.first?.id, freshPeer.id,
                       "The fresh peer should remain")
    }

    // ==================== 12. Old Timestamp Message Still Returned (rewrite of message TTL test) ====================

    func test_oldTimestampMessage_isStillReturned_whenRecipientAlive() async throws {
        // After Change 3, message retention is governed by recipient peer
        // liveness, not by individual message timestamps. A 6-minute-old message
        // must still be delivered as long as the recipient peer is alive.
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")

        let oldMsg = try await store.sendMessage(
            from: peerA.id, to: peerB.id, content: "still here"
        )
        let freshMsg = try await store.sendMessage(
            from: peerA.id, to: peerB.id, content: "fresh"
        )

        // Artificially age oldMsg's timestamp to 6 minutes ago
        let sixMinutesAgo = Date().addingTimeInterval(-6 * 60)
        await store._testSetMessageTimestamp(
            messageId: oldMsg.id, peerId: peerB.id, date: sixMinutesAgo
        )

        // Act
        let inbox = await store.receiveMessages(for: peerB.id)

        // Assert — both messages must be returned (no time-based drop)
        XCTAssertEqual(inbox.count, 2,
                       "Both messages should be returned regardless of message timestamp; recipient peer liveness is the only retention rule")
        let messageIDs = Set(inbox.map(\.id))
        XCTAssertTrue(messageIDs.contains(oldMsg.id),
                      "Old-timestamp message should still be delivered")
        XCTAssertTrue(messageIDs.contains(freshMsg.id),
                      "Fresh message should still be delivered")
    }

    // ==================== 13. Cleanup ====================

    func test_cleanup_removesAllData() async throws {
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")
        _ = try await store.sendMessage(
            from: peerA.id, to: peerB.id, content: "will be cleaned"
        )

        // Pre-condition
        let peersBefore = await store.listPeers()
        XCTAssertEqual(peersBefore.count, 2)

        // Act
        await store.cleanup()

        // Assert
        let peersAfter = await store.listPeers()
        XCTAssertTrue(peersAfter.isEmpty,
                      "All peers should be removed after cleanup")

        let inboxA = await store.receiveMessages(for: peerA.id)
        XCTAssertTrue(inboxA.isEmpty,
                      "All messages should be removed after cleanup")

        let inboxB = await store.receiveMessages(for: peerB.id)
        XCTAssertTrue(inboxB.isEmpty,
                      "All messages should be removed after cleanup")
    }

    // ==================== 14. Peer Status ====================

    func test_peerStatus_returnsCorrectPeer() async {
        // Arrange
        let store = makeStore()
        let peer = await store.registerPeer(name: "terminal-1", role: "terminal")

        // Act
        let status = await store.peerStatus(id: peer.id)

        // Assert
        XCTAssertNotNil(status, "peerStatus should return the registered peer")
        XCTAssertEqual(status?.id, peer.id)
        XCTAssertEqual(status?.name, "terminal-1")
        XCTAssertEqual(status?.role, "terminal")
    }

    // ==================== 15. Peer Status — Unknown ====================

    func test_peerStatus_unknownPeer_returnsNil() async {
        // Arrange
        let store = makeStore()

        // Act
        let status = await store.peerStatus(id: UUID())

        // Assert
        XCTAssertNil(status,
                     "peerStatus should return nil for an unknown UUID")
    }

    // ==================== 16. Send Updates lastSeen ====================

    func test_sendMessage_updatesLastSeen() async throws {
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")

        // Record the initial lastSeen
        let initialLastSeen = peerA.lastSeen

        // Set lastSeen to 1 second ago to ensure a measurable difference
        let oneSecondAgo = Date().addingTimeInterval(-1)
        await store._testSetPeerLastSeen(peerId: peerA.id, date: oneSecondAgo)

        // Act — send a message from peerA (should update A's lastSeen)
        _ = try await store.sendMessage(
            from: peerA.id, to: peerB.id, content: "ping"
        )

        // Assert
        let updatedPeer = await store.peerStatus(id: peerA.id)
        XCTAssertNotNil(updatedPeer)
        XCTAssertTrue(try XCTUnwrap(updatedPeer?.lastSeen) > oneSecondAgo,
                      "lastSeen should be updated after sending a message")
    }

    // ==================== 17. Receive Updates lastSeen ====================

    func test_receiveMessages_updatesLastSeen() async throws {
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")

        _ = try await store.sendMessage(
            from: peerA.id, to: peerB.id, content: "hello"
        )

        // Set peerB's lastSeen to 1 second ago to ensure a measurable difference
        let oneSecondAgo = Date().addingTimeInterval(-1)
        await store._testSetPeerLastSeen(peerId: peerB.id, date: oneSecondAgo)

        // Act — receive messages for peerB (should update B's lastSeen)
        _ = await store.receiveMessages(for: peerB.id)

        // Assert
        let updatedPeer = await store.peerStatus(id: peerB.id)
        XCTAssertNotNil(updatedPeer)
        XCTAssertTrue(try XCTUnwrap(updatedPeer?.lastSeen) > oneSecondAgo,
                      "lastSeen should be updated after receiving messages")
    }

    // ============================================================
    // MARK: - Issue #31: New TTL auto-extension contract

    // ============================================================

    // ==================== Change 1: Bidirectional Bump ====================

    /// Test 1
    func test_sendMessage_bumpsRecipientLastSeen() async throws {
        // Contract: sendMessage(from: A, to: B) must bump BOTH A and B's lastSeen.
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")

        let oneSecondAgo = Date().addingTimeInterval(-1)
        await store._testSetPeerLastSeen(peerId: peerB.id, date: oneSecondAgo)

        // Act — A sends to B; under the new contract, B's lastSeen must bump too.
        _ = try await store.sendMessage(
            from: peerA.id, to: peerB.id, content: "ping"
        )

        // Assert
        let updatedB = await store.peerStatus(id: peerB.id)
        XCTAssertNotNil(updatedB, "Recipient should still exist")
        XCTAssertTrue(try XCTUnwrap(updatedB?.lastSeen) > oneSecondAgo,
                      "Recipient's lastSeen should bump on sendMessage")
    }

    /// Test 2
    func test_broadcast_bumpsAllRecipientsLastSeen() async throws {
        // Contract: broadcast(from: A) must bump A and ALL alive recipients' lastSeen.
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")
        let peerC = await store.registerPeer(name: "C", role: "plugin")

        let oneSecondAgo = Date().addingTimeInterval(-1)
        await store._testSetPeerLastSeen(peerId: peerB.id, date: oneSecondAgo)
        await store._testSetPeerLastSeen(peerId: peerC.id, date: oneSecondAgo)

        // Act
        _ = try await store.broadcast(from: peerA.id, content: "announcement", to: store.listPeers().map(\.id))

        // Assert
        let updatedB = await store.peerStatus(id: peerB.id)
        let updatedC = await store.peerStatus(id: peerC.id)
        XCTAssertNotNil(updatedB)
        XCTAssertNotNil(updatedC)
        XCTAssertTrue(try XCTUnwrap(updatedB?.lastSeen) > oneSecondAgo,
                      "Recipient B's lastSeen should bump on broadcast")
        XCTAssertTrue(try XCTUnwrap(updatedC?.lastSeen) > oneSecondAgo,
                      "Recipient C's lastSeen should bump on broadcast")
    }

    /// Test 3
    func test_receiveMessages_bumpsAllSendersLastSeen() async throws {
        // Contract: receiveMessages(for: B) bumps B and ALL distinct senders'
        // lastSeen for messages returned in this call.
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")
        let peerC = await store.registerPeer(name: "C", role: "plugin")

        // A and C both send to B
        _ = try await store.sendMessage(
            from: peerA.id, to: peerB.id, content: "from A"
        )
        _ = try await store.sendMessage(
            from: peerC.id, to: peerB.id, content: "from C"
        )

        // Now age both A and C's lastSeen to 1 second ago
        let oneSecondAgo = Date().addingTimeInterval(-1)
        await store._testSetPeerLastSeen(peerId: peerA.id, date: oneSecondAgo)
        await store._testSetPeerLastSeen(peerId: peerC.id, date: oneSecondAgo)

        // Act — B reads its inbox
        _ = await store.receiveMessages(for: peerB.id)

        // Assert — both senders should be bumped
        let updatedA = await store.peerStatus(id: peerA.id)
        let updatedC = await store.peerStatus(id: peerC.id)
        XCTAssertNotNil(updatedA)
        XCTAssertNotNil(updatedC)
        XCTAssertTrue(try XCTUnwrap(updatedA?.lastSeen) > oneSecondAgo,
                      "Sender A's lastSeen should bump when B receives A's message")
        XCTAssertTrue(try XCTUnwrap(updatedC?.lastSeen) > oneSecondAgo,
                      "Sender C's lastSeen should bump when B receives C's message")
    }

    // ==================== Change 2: Unread Message Pinning ====================

    /// Test 5
    func test_unreadMessage_pinsRecipientAlive_inListPeers() async throws {
        // Contract: An in-flight (unread) message pins its recipient alive even
        // when the recipient's lastSeen exceeds peerTTL.
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")

        // A → B (creates unread message in B's inbox)
        _ = try await store.sendMessage(
            from: peerA.id, to: peerB.id, content: "you have mail"
        )

        // Age only B's lastSeen to 11 min ago (do NOT touch A; this test asserts
        // about B's pinning specifically).
        let elevenMinutesAgo = Date().addingTimeInterval(-11 * 60)
        await store._testSetPeerLastSeen(peerId: peerB.id, date: elevenMinutesAgo)

        // Act
        let peers = await store.listPeers()

        // Assert
        let peerIDs = Set(peers.map(\.id))
        XCTAssertTrue(peerIDs.contains(peerB.id),
                      "Recipient B must be pinned alive while it has an unread message")
    }

    /// Test 6
    func test_unreadMessage_pinsSenderAlive_inListPeers() async throws {
        // Contract: An in-flight message also pins its sender alive (so the
        // sender is still around to receive a reply).
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")

        _ = try await store.sendMessage(
            from: peerA.id, to: peerB.id, content: "hi"
        )

        // Age A's lastSeen to 11 min ago
        let elevenMinutesAgo = Date().addingTimeInterval(-11 * 60)
        await store._testSetPeerLastSeen(peerId: peerA.id, date: elevenMinutesAgo)

        // Act
        let peers = await store.listPeers()

        // Assert
        let peerIDs = Set(peers.map(\.id))
        XCTAssertTrue(peerIDs.contains(peerA.id),
                      "Sender A must be pinned alive while its message is unread")
    }

    /// Test 7
    func test_unreadMessage_pinsRecipientAlive_inPeerStatus() async throws {
        // Contract: Pin must also be visible via peerStatus, not only listPeers.
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")

        _ = try await store.sendMessage(
            from: peerA.id, to: peerB.id, content: "hi"
        )

        let elevenMinutesAgo = Date().addingTimeInterval(-11 * 60)
        await store._testSetPeerLastSeen(peerId: peerB.id, date: elevenMinutesAgo)

        // Act
        let status = await store.peerStatus(id: peerB.id)

        // Assert
        XCTAssertNotNil(status,
                        "peerStatus must return non-nil while the peer is pinned by an unread message")
        XCTAssertEqual(status?.id, peerB.id)
    }

    /// Test 8
    func test_pinLifts_afterReceive_recipientThenPurged() async throws {
        // Contract: Once the unread message is received (Round 7:
        // receiveMessages deletes it from the inbox as it returns it), the
        // pin is lifted. After the pin is lifted, the recipient's stale
        // lastSeen makes it purgeable on the next listPeers call.
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")

        _ = try await store.sendMessage(
            from: peerA.id, to: peerB.id, content: "hi"
        )

        // B receives the message → it's deleted from B's inbox, pin lifts
        _ = await store.receiveMessages(for: peerB.id)

        // Now age B's lastSeen to 11 min ago (note: receive also bumps B,
        // so we override that here)
        let elevenMinutesAgo = Date().addingTimeInterval(-11 * 60)
        await store._testSetPeerLastSeen(peerId: peerB.id, date: elevenMinutesAgo)

        // Act
        let peers = await store.listPeers()

        // Assert
        let peerIDs = Set(peers.map(\.id))
        XCTAssertFalse(peerIDs.contains(peerB.id),
                       "Recipient B should be purged after pin lifts and TTL elapses")
    }

    /// Test 9
    func test_pinLifts_afterReceive_senderThenPurged() async throws {
        // Contract (mirror of test 8): once the unread message is gone, the
        // sender is no longer pinned and its stale lastSeen makes it purgeable.
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")

        _ = try await store.sendMessage(
            from: peerA.id, to: peerB.id, content: "hi"
        )

        // B receives → the message is deleted from the inbox, no in-flight
        // messages remain
        _ = await store.receiveMessages(for: peerB.id)

        // Age A's lastSeen to 11 min ago
        let elevenMinutesAgo = Date().addingTimeInterval(-11 * 60)
        await store._testSetPeerLastSeen(peerId: peerA.id, date: elevenMinutesAgo)

        // Act
        let peers = await store.listPeers()

        // Assert
        let peerIDs = Set(peers.map(\.id))
        XCTAssertFalse(peerIDs.contains(peerA.id),
                       "Sender A should be purged after pin lifts and TTL elapses")
    }

    /// Test 10
    func test_broadcast_pinsSenderWhileAnyRecipientUnread() async throws {
        // Contract: A broadcaster is pinned alive as long as any recipient
        // still has an unread copy of the broadcast.
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")
        let peerC = await store.registerPeer(name: "C", role: "plugin")

        _ = try await store.broadcast(from: peerA.id, content: "broadcast", to: store.listPeers().map(\.id))

        // Age A's lastSeen to 11 min ago. Neither B nor C has received yet.
        let elevenMinutesAgo = Date().addingTimeInterval(-11 * 60)
        await store._testSetPeerLastSeen(peerId: peerA.id, date: elevenMinutesAgo)

        // Act
        let peers = await store.listPeers()

        // Assert
        let peerIDs = Set(peers.map(\.id))
        XCTAssertTrue(peerIDs.contains(peerA.id),
                      "Broadcaster A should be pinned alive while any recipient still has the unread broadcast")
    }

    /// Test 11
    func test_broadcast_partialReceive_keepsSenderPinned() async throws {
        // Contract: Pin holds while at least ONE recipient still has the
        // broadcast unread.
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")
        let peerC = await store.registerPeer(name: "C", role: "plugin")

        _ = try await store.broadcast(from: peerA.id, content: "broadcast", to: store.listPeers().map(\.id))

        // B receives its copy (deleting it from B's inbox); C has not.
        _ = await store.receiveMessages(for: peerB.id)

        // Age A's lastSeen to 11 min ago
        let elevenMinutesAgo = Date().addingTimeInterval(-11 * 60)
        await store._testSetPeerLastSeen(peerId: peerA.id, date: elevenMinutesAgo)

        // Act
        let peers = await store.listPeers()

        // Assert
        let peerIDs = Set(peers.map(\.id))
        XCTAssertTrue(peerIDs.contains(peerA.id),
                      "A should remain pinned while C still has the broadcast unread")
    }

    /// Test 12
    func test_broadcast_fullReceive_unpinsSender() async throws {
        // Contract: Once ALL recipients have received (and thereby
        // deleted) their copy, the pin lifts and A's stale lastSeen makes
        // it purgeable.
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")
        let peerC = await store.registerPeer(name: "C", role: "plugin")

        _ = try await store.broadcast(from: peerA.id, content: "broadcast", to: store.listPeers().map(\.id))

        // B and C both receive
        _ = await store.receiveMessages(for: peerB.id)
        _ = await store.receiveMessages(for: peerC.id)

        // Age A's lastSeen to 11 min ago
        let elevenMinutesAgo = Date().addingTimeInterval(-11 * 60)
        await store._testSetPeerLastSeen(peerId: peerA.id, date: elevenMinutesAgo)

        // Act
        let peers = await store.listPeers()

        // Assert
        let peerIDs = Set(peers.map(\.id))
        XCTAssertFalse(peerIDs.contains(peerA.id),
                       "A should be purged once all recipients have received their copy")
    }

    // ==================== Change 3: No Time-Based Drop ====================

    /// Test 14 (test 13 is the rewritten existing #12 above)
    func test_messageRetention_governedByPeerLiveness_purgedWithRecipient() async throws {
        // Contract: Removing a recipient must also remove their inbox.
        // receiveMessages on a removed peer returns [].
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")

        _ = try await store.sendMessage(
            from: peerA.id, to: peerB.id, content: "doomed"
        )

        // Act — remove B
        await store.removePeer(id: peerB.id)

        // Assert — B's inbox is empty (peer + inbox were torn down together)
        let inbox = await store.receiveMessages(for: peerB.id)
        XCTAssertTrue(inbox.isEmpty,
                      "Removed recipient's inbox must be empty; message retention is governed by recipient liveness")
    }

    // ==================== Change 0: Revive Prevention ====================

    /// Test 15
    func test_expiredPeer_noUnread_cannotSendMessage() async throws {
        // Contract: An expired peer with no in-flight message must NOT be able
        // to revive itself by calling sendMessage. The call must throw
        // unregisteredPeer, and the peer must be purged.
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")

        // Age A to 11 min ago. No unread messages exist.
        let elevenMinutesAgo = Date().addingTimeInterval(-11 * 60)
        await store._testSetPeerLastSeen(peerId: peerA.id, date: elevenMinutesAgo)

        // Act & Assert — sendMessage must throw unregisteredPeer
        do {
            _ = try await store.sendMessage(
                from: peerA.id, to: peerB.id, content: "should not go"
            )
            XCTFail("Expected IPC.Error.unregisteredPeer because A is expired with no pin")
        } catch let error as IPC.Error {
            if case .unregisteredPeer = error {
                // Expected
            } else {
                XCTFail("Expected .unregisteredPeer, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }

        // A must be purged from the store
        let peers = await store.listPeers()
        let peerIDs = Set(peers.map(\.id))
        XCTAssertFalse(peerIDs.contains(peerA.id),
                       "Expired sender must be purged after the rejected sendMessage call")
    }

    /// Test 16
    func test_expiredPeer_noUnread_cannotReceiveMessages() async {
        // Contract: An expired peer with no in-flight message must NOT be able
        // to revive itself via receiveMessages. The call must return [] AND the
        // peer must be purged (not bumped).
        // Arrange
        let store = makeStore()
        let peerB = await store.registerPeer(name: "B", role: "terminal")

        let elevenMinutesAgo = Date().addingTimeInterval(-11 * 60)
        await store._testSetPeerLastSeen(peerId: peerB.id, date: elevenMinutesAgo)

        // Act
        let result = await store.receiveMessages(for: peerB.id)

        // Assert
        XCTAssertTrue(result.isEmpty,
                      "Expired peer with no unread should receive []")
        let peers = await store.listPeers()
        let peerIDs = Set(peers.map(\.id))
        XCTAssertFalse(peerIDs.contains(peerB.id),
                       "Expired peer must be purged on receiveMessages, not silently bumped")
    }

    /// Test 18
    func test_expiredRecipient_noUnread_sendThrowsPeerNotFound() async throws {
        // Contract: An alive sender targeting an expired recipient (with no pin)
        // must get peerNotFound. The lazy purge in aliveOrPurge removes the
        // expired recipient before the dictionary check.
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")

        // Only B is stale
        let elevenMinutesAgo = Date().addingTimeInterval(-11 * 60)
        await store._testSetPeerLastSeen(peerId: peerB.id, date: elevenMinutesAgo)

        // Act & Assert
        do {
            _ = try await store.sendMessage(
                from: peerA.id, to: peerB.id, content: "should fail"
            )
            XCTFail("Expected IPC.Error.peerNotFound because B is expired with no pin")
        } catch let error as IPC.Error {
            if case let .peerNotFound(id) = error {
                XCTAssertEqual(id, peerB.id,
                               "peerNotFound should carry the expired recipient's UUID")
            } else {
                XCTFail("Expected .peerNotFound, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    // ==================== Change 4: peerStatus Purge Unification ====================

    /// Test 19
    func test_peerStatus_expiredPeer_purgesPeerAndInbox() async {
        // Contract: peerStatus on an expired peer with no pin must return nil
        // AND tear down the peer + inbox (consistent with listPeers' purge).
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")

        let elevenMinutesAgo = Date().addingTimeInterval(-11 * 60)
        await store._testSetPeerLastSeen(peerId: peerA.id, date: elevenMinutesAgo)

        // Act — call peerStatus, which under the new contract should also purge
        let status = await store.peerStatus(id: peerA.id)

        // Assert: returns nil
        XCTAssertNil(status,
                     "peerStatus should return nil for an expired peer with no pin")

        // Assert: A is gone from listPeers (purge happened, not just nil)
        let peers = await store.listPeers()
        let peerIDs = Set(peers.map(\.id))
        XCTAssertFalse(peerIDs.contains(peerA.id),
                       "peerStatus should purge the expired peer, so subsequent listPeers does not see it")

        // Assert: A's inbox is gone — receiveMessages returns []
        let inbox = await store.receiveMessages(for: peerA.id)
        XCTAssertTrue(inbox.isEmpty,
                      "peerStatus should also tear down the inbox of an expired peer")
    }

    // ==================== Round 3: inboxCount(for:) ====================

    /// Unlike receiveMessages, inboxCount is a read-only query used to
    /// refresh AgentRegistry's unread-message badge after a
    /// send/broadcast/receive — it must report the real count without the
    /// liveness side effect (bumping lastSeen) receiveMessages has.
    func test_inboxCount_returnsMessageCountWithoutMutatingLastSeen() async throws {
        // Arrange
        let store = makeStore()
        let sender = await store.registerPeer(name: "sender", role: "terminal")
        let recipient = await store.registerPeer(name: "recipient", role: "terminal")
        _ = try await store.sendMessage(from: sender.id, to: recipient.id, content: "one")
        _ = try await store.sendMessage(from: sender.id, to: recipient.id, content: "two")

        // Push lastSeen into the recent past (well within the TTL) so a
        // spurious bump by inboxCount is observable via peerStatus.
        let fiveMinutesAgo = Date().addingTimeInterval(-5 * 60)
        await store._testSetPeerLastSeen(peerId: recipient.id, date: fiveMinutesAgo)
        let statusBeforeOptional = await store.peerStatus(id: recipient.id)
        let statusBefore = try XCTUnwrap(statusBeforeOptional)

        // Act
        let count = await store.inboxCount(for: recipient.id)

        // Assert: the real count, not a side-effect-only stub value.
        XCTAssertEqual(count, 2, "inboxCount must return the peer's actual inbox message count")

        // Assert: lastSeen must be untouched — the defining difference
        // from receiveMessages, which bumps it on every call.
        let statusAfterOptional = await store.peerStatus(id: recipient.id)
        let statusAfter = try XCTUnwrap(statusAfterOptional)
        XCTAssertEqual(statusAfter.lastSeen, statusBefore.lastSeen,
                       "inboxCount must be read-only: unlike receiveMessages, it must not bump lastSeen")
    }

    // ==================== Round 3 fix (Round 7: simplified further) — inboxCount reflects current inbox size ====================

    // Round 3 fixed a defect where the sidebar's unread badge stayed lit
    // even after the agent had genuinely read its inbox. Round 7's
    // delete-on-read change to receiveMessages made the original
    // undelivered/delivered distinction this fix introduced moot:
    // inboxCount now simply reports how many messages are currently
    // sitting in the inbox, since receiveMessages removes every message
    // it returns instead of merely marking it delivered.

    func test_receiveMessages_immediatelyClearsInboxCount() async throws {
        // Arrange
        let store = makeStore()
        let sender = await store.registerPeer(name: "sender", role: "terminal")
        let recipient = await store.registerPeer(name: "recipient", role: "terminal")
        _ = try await store.sendMessage(from: sender.id, to: recipient.id, content: "one")
        _ = try await store.sendMessage(from: sender.id, to: recipient.id, content: "two")

        let countBefore = await store.inboxCount(for: recipient.id)
        XCTAssertEqual(countBefore, 2, "Precondition: both freshly-sent messages are in the inbox")

        // Act
        _ = await store.receiveMessages(for: recipient.id)

        // Assert
        let countAfter = await store.inboxCount(for: recipient.id)
        XCTAssertEqual(countAfter, 0,
                       "receiveMessages must immediately clear inboxCount — it deletes every " +
                           "message it returns")

        // The messages are gone, not merely hidden from the count — a
        // second receiveMessages call returns nothing (delete-on-read).
        let inbox = await store.receiveMessages(for: recipient.id)
        XCTAssertEqual(inbox.count, 0, "Received messages must not remain in the inbox")
    }

    func test_inboxCount_newMessageAfterReceive_countsOnlyTheNewOne() async throws {
        // A message sent AFTER a prior receiveMessages call must still be
        // counted — the earlier receive only cleared what was in the
        // inbox at that time, not some peer-wide "caught up" flag.
        let store = makeStore()
        let sender = await store.registerPeer(name: "sender", role: "terminal")
        let recipient = await store.registerPeer(name: "recipient", role: "terminal")
        _ = try await store.sendMessage(from: sender.id, to: recipient.id, content: "one")
        _ = await store.receiveMessages(for: recipient.id)
        let countAfterReceive = await store.inboxCount(for: recipient.id)
        XCTAssertEqual(countAfterReceive, 0, "Precondition: received (and therefore deleted), so 0")

        _ = try await store.sendMessage(from: sender.id, to: recipient.id, content: "two")

        let countAfterNewMessage = await store.inboxCount(for: recipient.id)
        XCTAssertEqual(countAfterNewMessage, 1,
                       "A newly-sent message must count even though an earlier message to the " +
                           "same peer was already received")
    }

    // ==================== Round 3: inboxCounts(for:) batch ====================

    func test_inboxCounts_returnsCurrentCountPerPeer() async throws {
        let store = makeStore()
        let sender = await store.registerPeer(name: "sender", role: "terminal")
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")
        let peerC = await store.registerPeer(name: "C", role: "terminal")

        _ = try await store.sendMessage(from: sender.id, to: peerA.id, content: "a1")
        _ = try await store.sendMessage(from: sender.id, to: peerA.id, content: "a2")
        _ = try await store.sendMessage(from: sender.id, to: peerB.id, content: "b1")
        // peerC gets nothing.

        let counts = await store.inboxCounts(for: [peerA.id, peerB.id, peerC.id])

        XCTAssertEqual(counts[peerA.id], 2)
        XCTAssertEqual(counts[peerB.id], 1)
        XCTAssertEqual(counts[peerC.id], 0)
    }

    func test_inboxCounts_unknownPeerID_readsZero() async {
        let store = makeStore()
        let counts = await store.inboxCounts(for: [UUID()])
        XCTAssertEqual(counts.count, 1)
        XCTAssertEqual(counts.values.first, 0)
    }

    // ==================== Round 6: updatePeer (rename semantics) ====================
    //
    // register_peer's Round 6 fix (a surface with an already-bound, still-
    // alive peer gets that peer RENAMED rather than a second identity
    // minted) needs a way to update an existing peer's name/role in place
    // while preserving its identity (id, registeredAt). This is that
    // primitive.

    func test_updatePeer_existingPeer_updatesNameAndRole_bumpsLastSeen_preservesIdentity() async throws {
        // Arrange
        let store = makeStore()
        let peer = await store.registerPeer(name: "old-name", role: "old-role")
        let oneMinuteAgo = Date().addingTimeInterval(-60)
        await store._testSetPeerLastSeen(peerId: peer.id, date: oneMinuteAgo)

        // Act
        let updated = await store.updatePeer(id: peer.id, name: "my-task", role: "worker")

        // Assert
        let result = try XCTUnwrap(updated, "updatePeer must return the updated Peer for a known id")
        XCTAssertEqual(result.id, peer.id,
                       "updatePeer must preserve the peer's original id — this is a rename, not a re-registration")
        XCTAssertEqual(result.name, "my-task", "updatePeer must apply the new name")
        XCTAssertEqual(result.role, "worker", "updatePeer must apply the new role")
        XCTAssertEqual(result.registeredAt, peer.registeredAt,
                       "updatePeer must preserve the original registeredAt — it renames the existing " +
                           "registration, it does not recreate it")
        XCTAssertGreaterThan(result.lastSeen, oneMinuteAgo,
                             "updatePeer must bump lastSeen like other liveness-touching operations")

        // The store's own record must reflect the same update, not just the returned copy.
        let statusOptional = await store.peerStatus(id: peer.id)
        let status = try XCTUnwrap(statusOptional)
        XCTAssertEqual(status.name, "my-task")
        XCTAssertEqual(status.role, "worker")
    }

    func test_updatePeer_unknownID_returnsNil() async {
        // Arrange
        let store = makeStore()

        // Act
        let result = await store.updatePeer(id: UUID(), name: "whoever", role: "whatever")

        // Assert
        XCTAssertNil(result, "updatePeer must return nil for an id with no registered peer")
    }

    // Round 6 review: `nil` for `name`/`role` means "leave this field
    // unchanged" — the server's register_peer handler relies on this so a
    // `register_peer` call that only supplies one of the two arguments
    // doesn't blank out the other.

    func test_updatePeer_nilName_preservesExistingName() async throws {
        // Arrange
        let store = makeStore()
        let peer = await store.registerPeer(name: "original-name", role: "original-role")

        // Act
        let updated = await store.updatePeer(id: peer.id, name: nil, role: "new-role")

        // Assert
        let result = try XCTUnwrap(updated)
        XCTAssertEqual(result.name, "original-name",
                       "a nil name must leave the existing name unchanged")
        XCTAssertEqual(result.role, "new-role", "a non-nil role must still apply")
    }

    func test_updatePeer_nilRole_preservesExistingRole() async throws {
        // Arrange
        let store = makeStore()
        let peer = await store.registerPeer(name: "original-name", role: "original-role")

        // Act
        let updated = await store.updatePeer(id: peer.id, name: "new-name", role: nil)

        // Assert
        let result = try XCTUnwrap(updated)
        XCTAssertEqual(result.name, "new-name", "a non-nil name must still apply")
        XCTAssertEqual(result.role, "original-role",
                       "a nil role must leave the existing role unchanged")
    }

    func test_updatePeer_bothNil_preservesNameAndRole_stillBumpsLastSeen() async throws {
        // Arrange
        let store = makeStore()
        let peer = await store.registerPeer(name: "original-name", role: "original-role")
        let oneMinuteAgo = Date().addingTimeInterval(-60)
        await store._testSetPeerLastSeen(peerId: peer.id, date: oneMinuteAgo)

        // Act
        let updated = await store.updatePeer(id: peer.id, name: nil, role: nil)

        // Assert
        let result = try XCTUnwrap(updated)
        XCTAssertEqual(result.name, "original-name")
        XCTAssertEqual(result.role, "original-role")
        XCTAssertGreaterThan(result.lastSeen, oneMinuteAgo,
                             "updatePeer must still bump lastSeen even when both fields are preserved " +
                                 "unchanged — it's still a liveness-touching operation")
    }

    // ==================== Round 7: delete-on-read (at-most-once) ====================
    //
    // Message.delivered and ackMessages are gone entirely: a message is
    // now removed from the recipient's inbox by the SAME receiveMessages
    // call that returns it, instead of staying present (merely marked
    // "delivered") until a separate ackMessages call. These describe that
    // contract directly; test_receiveMessages_returnsSentMessages above
    // (formerly test_receiveMessages_returnsUnackedMessages, which
    // asserted the opposite — that a second receiveMessages call still
    // returned both messages) was rewritten to stop asserting the
    // now-contradicted at-least-once behavior.

    func test_receiveMessages_deletesReturnedMessages_secondReceiveIsEmpty() async throws {
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")

        _ = try await store.sendMessage(from: peerA.id, to: peerB.id, content: "only once")

        // Act — the first receive returns the message.
        let firstInbox = await store.receiveMessages(for: peerB.id)
        XCTAssertEqual(firstInbox.count, 1,
                       "Precondition: the first receiveMessages call must return the sent message")

        // Act — a second receive for the same peer, with no new message sent.
        let secondInbox = await store.receiveMessages(for: peerB.id)

        // Assert
        XCTAssertTrue(secondInbox.isEmpty,
                      "receiveMessages must delete-on-read: a message already returned by an earlier " +
                          "call must not be returned again, with no separate ackMessages step required " +
                          "to remove it")
    }

    func test_receiveMessages_deleteOnRead_doesNotAffectOtherPeersOrLaterMessages() async throws {
        // Contract: delete-on-read removes exactly the messages THIS call
        // returned for THIS peer — a sibling peer's inbox, and a message
        // sent to the same peer afterward, must be unaffected.
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")
        let peerC = await store.registerPeer(name: "C", role: "terminal")

        _ = try await store.sendMessage(from: peerA.id, to: peerB.id, content: "for B")
        _ = try await store.sendMessage(from: peerA.id, to: peerC.id, content: "for C")

        // Act — B receives (and, under delete-on-read, deletes its own message).
        let inboxB = await store.receiveMessages(for: peerB.id)
        XCTAssertEqual(inboxB.count, 1)

        // A new message arrives for B after the delete-on-read receive above.
        _ = try await store.sendMessage(from: peerA.id, to: peerB.id, content: "after the first receive")

        // Assert — C's inbox (untouched by B's receive) is still intact.
        let inboxC = await store.receiveMessages(for: peerC.id)
        XCTAssertEqual(inboxC.count, 1,
                       "Receiving B's inbox must not delete C's unrelated message")

        // Assert — the message sent to B after its receive is still delivered.
        let inboxBAgain = await store.receiveMessages(for: peerB.id)
        XCTAssertEqual(inboxBAgain.count, 1,
                       "A message sent after a delete-on-read receive must still be returned on the " +
                           "next receive — deletion is per-message, not a peer-wide flag")
        XCTAssertEqual(inboxBAgain.first?.content, "after the first receive")
    }

    // test_receiveMessages_deletedMessages_inboxCountIsZero removed
    // (review): duplicated test_receiveMessages_immediatelyClearsInboxCount
    // above, which already covers the same "inboxCount reads 0 right
    // after receiveMessages" contract — including the stale delivered-flag
    // comment this test had carried over from before the rewrite.

    // ==================== Round 7 review: requeue (undo a downstream failure) ====================
    //
    // requeue exists solely so the server's receive_messages handler can
    // put messages back if it fails to serialize receiveMessages' result
    // — receiveMessages already deleted them from the store by that
    // point, so without requeue they'd be lost outright rather than
    // merely returned as a retryable error.

    func test_requeue_restoresMessagesToFrontInOriginalOrder() async throws {
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")

        let msg1 = try await store.sendMessage(from: peerA.id, to: peerB.id, content: "first")
        let msg2 = try await store.sendMessage(from: peerA.id, to: peerB.id, content: "second")

        let received = await store.receiveMessages(for: peerB.id)
        XCTAssertEqual(received.count, 2, "Precondition: both messages were received (and deleted)")

        // Act — simulate the serialization-failure recovery path.
        await store.requeue(received, for: peerB.id)

        // Assert
        let redelivered = await store.receiveMessages(for: peerB.id)
        XCTAssertEqual(redelivered.map(\.id), [msg1.id, msg2.id],
                       "requeue must restore messages to the inbox in their original order")
    }

    func test_requeue_placesMessagesAheadOfArrivalsDuringTheGap() async throws {
        // Contract: a message that arrived in the window between the
        // failed receiveMessages call and the requeue call must not jump
        // ahead of the requeued (earlier-sent) messages.
        // Arrange
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")

        let msg1 = try await store.sendMessage(from: peerA.id, to: peerB.id, content: "first")
        let received = await store.receiveMessages(for: peerB.id)

        // A new message arrives during the gap before requeue runs.
        let msg2 = try await store.sendMessage(from: peerA.id, to: peerB.id, content: "arrived during the gap")

        // Act
        await store.requeue(received, for: peerB.id)

        // Assert
        let redelivered = await store.receiveMessages(for: peerB.id)
        XCTAssertEqual(redelivered.map(\.id), [msg1.id, msg2.id],
                       "requeued messages must be returned before anything that arrived after the " +
                           "failed receive")
    }

    func test_requeue_emptyMessages_isNoOp() async throws {
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")
        _ = try await store.sendMessage(from: peerA.id, to: peerB.id, content: "untouched")

        await store.requeue([], for: peerB.id)

        let inbox = await store.receiveMessages(for: peerB.id)
        XCTAssertEqual(inbox.count, 1, "requeue([]) must not disturb the existing inbox")
    }

    func test_requeue_expiredPeer_isNoOp() async throws {
        // Contract: requeue must not revive a peer that expired in the
        // gap between the failed receiveMessages call and the requeue
        // call — same revive-prevention rule every other IPC.Store API
        // follows.
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")
        let msg = try await store.sendMessage(from: peerA.id, to: peerB.id, content: "hi")
        let received = await store.receiveMessages(for: peerB.id)

        let elevenMinutesAgo = Date().addingTimeInterval(-11 * 60)
        await store._testSetPeerLastSeen(peerId: peerB.id, date: elevenMinutesAgo)

        await store.requeue(received, for: peerB.id)

        let peers = await store.listPeers()
        XCTAssertFalse(peers.map(\.id).contains(peerB.id),
                       "requeue on an expired peer must not revive it")
    }

    /// Requeued messages were already accepted once — their senders were told
    /// "Delivered" — so requeue trims nothing, even when messages that arrived
    /// meanwhile take the inbox past the cap. It used to drop the oldest of the
    /// requeued ones, which is the silent loss refuse-on-full exists to end.
    func test_requeue_keepsEveryMessage_evenPastTheCap() async throws {
        let store = makeStore()
        let peerA = await store.registerPeer(name: "A", role: "terminal")
        let peerB = await store.registerPeer(name: "B", role: "terminal")

        for i in 0 ..< 60 {
            _ = try await store.sendMessage(from: peerA.id, to: peerB.id, content: "requeued-\(i)")
        }
        let received = await store.receiveMessages(for: peerB.id)
        XCTAssertEqual(received.count, 60, "Precondition: all 60 messages were received in one call")

        for i in 0 ..< 50 {
            _ = try await store.sendMessage(from: peerA.id, to: peerB.id, content: "gap-\(i)")
        }

        await store.requeue(received, for: peerB.id)

        let contents = await store.receiveMessages(for: peerB.id).map(\.content)
        XCTAssertEqual(contents.count, 110)
        XCTAssertEqual(contents.first, "requeued-0", "requeued messages go back in front, in order")
        XCTAssertEqual(contents.last, "gap-49")
    }

    // MARK: - Connection pinning

    func test_pinnedPeer_survivesItsTTL() async {
        let store = makeStore()
        let peer = await store.registerPeer(name: "waiting", role: "for work")
        await store.pin(peer.id)
        await store._testSetPeerLastSeen(peerId: peer.id, date: Date().addingTimeInterval(-3600))

        let listed = await store.listPeers()
        XCTAssertEqual(listed.count, 1, "an agent whose helper is connected is alive however long it has been quiet")
        let status = await store.peerStatus(id: peer.id)
        XCTAssertNotNil(status)
    }

    func test_removingAPeer_dropsItsPin() async {
        let store = makeStore()
        let peer = await store.registerPeer(name: "gone", role: "")
        await store.pin(peer.id)
        let pinnedBeforeRemoval = await store._testIsPinned(peerId: peer.id)
        XCTAssertTrue(pinnedBeforeRemoval, "precondition: the pin was taken")

        await store.removePeer(id: peer.id)

        // Asserting only that `listPeers` came back empty held whether or not the pin
        // was cleaned up — `removePeer` drops the peer either way. The pin set is the
        // thing under test, and nothing observable through the public API reflects it:
        // a removed peer's id can never be re-registered, so a leaked pin sits there
        // inert until an id is reused. Read it directly.
        let stillPinned = await store._testIsPinned(peerId: peer.id)
        XCTAssertFalse(stillPinned)
        let listed = await store.listPeers()
        XCTAssertTrue(listed.isEmpty)
    }

    // ==================== App-originated messages (verification completion) ====================

    func test_deliverSystemMessage_landsInTheInboxWithNoPeerBehindIt() async throws {
        let store = makeStore()
        let peer = await store.registerPeer(name: "agent", role: "")

        let delivered = try await store.deliverSystemMessage(
            from: "atelier/verification", to: peer.id, content: "run v-7f3a11 finished"
        )

        XCTAssertNotNil(delivered)
        let inbox = await store.receiveMessages(for: peer.id)
        XCTAssertEqual(inbox.count, 1)
        XCTAssertEqual(inbox.first?.content, "run v-7f3a11 finished")
        XCTAssertEqual(
            inbox.first?.from,
            .system("atelier/verification"),
            "an app-originated message has no sender peer, and the sender must say so rather than borrow a peer id"
        )
    }

    func test_deliverSystemMessage_toAPeerThatIsGone_deliversNothing() async throws {
        let store = makeStore()
        let peer = await store.registerPeer(name: "agent", role: "")
        await store.removePeer(id: peer.id)

        let delivered = try await store.deliverSystemMessage(
            from: "atelier/verification", to: peer.id, content: "run v-7f3a11 finished"
        )

        XCTAssertNil(delivered, "there is nobody to tell; the run's results stay readable through check_verification")
    }

    func test_deliverSystemMessage_oversizeContent_throwsRatherThanTruncating() async {
        let store = makeStore()
        let peer = await store.registerPeer(name: "agent", role: "")
        let tooBig = String(repeating: "x", count: 65_537)

        do {
            _ = try await store.deliverSystemMessage(from: "atelier/verification", to: peer.id, content: tooBig)
            XCTFail("expected the content cap to be enforced for an app-originated message too")
        } catch {
            XCTAssertTrue(
                error.localizedDescription.contains("64KB"),
                "expected the store's content cap, got: \(error.localizedDescription)"
            )
        }
    }

    func test_anUndeliveredSystemMessage_keepsItsRecipientFromExpiring() async throws {
        let store = makeStore()
        let peer = await store.registerPeer(name: "agent", role: "")
        _ = try await store.deliverSystemMessage(
            from: "atelier/verification", to: peer.id, content: "run v-7f3a11 finished"
        )

        // A suite can outrun the TTL comfortably, and the agent that started it is
        // idle by definition while it waits. The same guarantee the store already
        // makes for a peer message has to hold here: an undelivered message cannot
        // be orphaned by its recipient expiring.
        await store._testSetPeerLastSeen(peerId: peer.id, date: Date().addingTimeInterval(-3600))

        let inbox = await store.receiveMessages(for: peer.id)
        XCTAssertEqual(inbox.count, 1, "the queued completion notice should have kept the peer alive")
    }

    func test_deliverSystemMessage_doesNotResurrectAnExpiredPeer() async throws {
        let store = makeStore()
        let peer = await store.registerPeer(name: "agent", role: "")
        await store._testSetPeerLastSeen(peerId: peer.id, date: Date().addingTimeInterval(-3600))

        let delivered = try await store.deliverSystemMessage(
            from: "atelier/verification", to: peer.id, content: "run v-7f3a11 finished"
        )

        XCTAssertNil(delivered, "a peer past its TTL with an empty inbox is gone; delivering would revive it")
        let listed = await store.listPeers()
        XCTAssertTrue(listed.isEmpty)
    }
}
