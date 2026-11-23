import XCTest
@testable import Threading

/// A joining client states how much terminal replay it can usefully keep, and the Mac decides
/// what its history is made of: nothing, the ring whole, or history synthesized from the Mac's
/// emulator. The decision and the budget policy are tested directly, because the failures they
/// prevent — a phone parsing output drawn for another grid, or one refused a budget it could
/// have been given — are invisible until a person looks at a phone. When the history is read is
/// `attachTerminal`'s business, not this decision's; what it renders is `RemoteScreenSeed`'s.
@MainActor
final class RemoteTerminalReplayTests: XCTestCase {

    // MARK: - Constants

    private enum Fixture {
        static let budget = 16 * 1024
    }

    func testSessionConnectionsAdvertiseTransportParking() {
        XCTAssertTrue(
            RemoteSessionMirrorRegistry.advertisedFeatures(for: nil).contains(
                "sessionConnectionParking"
            )
        )
    }

    // MARK: - Replay composition

    func testAClientThatStatesNoBudgetGetsTheRingWhole() {
        let ring = Self.ring(bytes: 4 * Fixture.budget)

        XCTAssertEqual(
            RemoteSessionMirrorRegistry.terminalReplay(ring: ring, budget: nil),
            .whole(ring),
            "Nothing was cut, so nothing needs restating"
        )
    }

    func testAnEmptyRingReplaysNothingToAClientWithoutABudget() {
        XCTAssertEqual(
            RemoteSessionMirrorRegistry.terminalReplay(ring: Data(), budget: nil),
            .nothing
        )
    }

    /// The ring is output drawn for whatever grid the PTY had, and a client with a budget is a
    /// phone drawing at a grid of its own. However little the ring holds, none of it is sent.
    func testABudgetedClientGetsSynthesizedHistoryWhateverTheRingHolds() {
        let rings = [
            Data(),
            Self.ring(bytes: Fixture.budget - 1),
            Self.ring(bytes: Fixture.budget),
            Self.ring(bytes: 3 * Fixture.budget),
        ]

        for ring in rings {
            XCTAssertEqual(
                RemoteSessionMirrorRegistry.terminalReplay(ring: ring, budget: Fixture.budget),
                .history(byteBudget: Fixture.budget),
                "A \(ring.count)-byte ring must not reach a phone as raw output"
            )
        }
    }

    func testABudgetedClientDoesNotCostACopyOfTheRing() {
        var copiedRing = false

        _ = RemoteSessionMirrorRegistry.terminalReplay(
            ring: { copiedRing = true; return Self.ring(bytes: Fixture.budget) }(),
            budget: Fixture.budget
        )

        XCTAssertFalse(copiedRing, "Synthesized history never reads the ring")
    }

    func testANonPositiveBudgetIsReadAsNoBudgetRatherThanNoHistory() {
        let ring = Self.ring(bytes: Fixture.budget)

        XCTAssertEqual(
            RemoteSessionMirrorRegistry.terminalReplay(ring: ring, budget: 0),
            .whole(ring)
        )
        XCTAssertEqual(
            RemoteSessionMirrorRegistry.terminalReplay(ring: ring, budget: -1),
            .whole(ring)
        )
    }

    // MARK: - Inbound policy

    func testOnlyAMissingOrNonPositiveBudgetCountsAsNoStatement() {
        XCTAssertNil(RemoteInboundPolicy.normalizedTerminalReplayBudget(nil))
        XCTAssertNil(RemoteInboundPolicy.normalizedTerminalReplayBudget(0))
        XCTAssertNil(RemoteInboundPolicy.normalizedTerminalReplayBudget(-1))
    }

    func testATinyBudgetIsClampedUpRatherThanDiscarded() {
        XCTAssertEqual(
            RemoteInboundPolicy.normalizedTerminalReplayBudget(8 * 1024),
            RemoteAccessDefaults.minimumTerminalReplayBudgetBytes,
            "A small ask costs scrollback, not screen exactness, so it stays a statement"
        )
        XCTAssertEqual(
            RemoteInboundPolicy.normalizedTerminalReplayBudget(1),
            RemoteAccessDefaults.minimumTerminalReplayBudgetBytes
        )
    }

    func testAStatedBudgetIsHonouredUpToTheRingAndNoFurther() {
        XCTAssertEqual(
            RemoteInboundPolicy.normalizedTerminalReplayBudget(
                RemoteAccessDefaults.minimumTerminalReplayBudgetBytes
            ),
            RemoteAccessDefaults.minimumTerminalReplayBudgetBytes
        )
        XCTAssertEqual(
            RemoteInboundPolicy.normalizedTerminalReplayBudget(128 * 1024),
            128 * 1024
        )
        XCTAssertEqual(
            RemoteInboundPolicy.normalizedTerminalReplayBudget(10 * 1024 * 1024),
            RemoteAccessDefaults.ringBufferBytes,
            "There is no more history to ask for than the ring holds"
        )
    }

    // MARK: - Private Methods

    /// Bytes that are distinguishable at every offset, so a suffix assertion cannot pass on the
    /// wrong window.
    private static func ring(bytes count: Int) -> Data {
        Data((0..<count).map { UInt8($0 % 251) })
    }
}
