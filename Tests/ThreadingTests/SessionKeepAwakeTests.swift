@testable import Threading
import XCTest

/// Keeping pinned sessions awake: which sessions, how patiently a failing one is restarted, and —
/// the rule everything else rests on — that only an edge starts a session, never its dormancy.
@MainActor
final class SessionKeepAwakeTests: XCTestCase {

    // MARK: - Policy

    func testOnlyPinnedUnarchivedSessionsAreKeptAndOnlyWhenEnabled() {
        let pinned = session(pinned: true)
        let unpinned = session(pinned: false)
        let archived = session(pinned: true, archived: true)

        XCTAssertTrue(SessionKeepAwakePolicy.keepsAwake(pinned, isEnabled: true))
        XCTAssertFalse(SessionKeepAwakePolicy.keepsAwake(pinned, isEnabled: false))
        XCTAssertFalse(SessionKeepAwakePolicy.keepsAwake(unpinned, isEnabled: true))
        XCTAssertFalse(
            SessionKeepAwakePolicy.keepsAwake(archived, isEnabled: true),
            "an archived row is not listed, so its process is not one anybody asked to keep"
        )
    }

    func testKeptSessionsStartMostRecentlyUsedFirst() {
        let older = session(pinned: true, lastActiveAt: Date(timeIntervalSince1970: 100))
        let newest = session(pinned: true, lastActiveAt: Date(timeIntervalSince1970: 300))
        let unpinned = session(pinned: false, lastActiveAt: Date(timeIntervalSince1970: 400))

        XCTAssertEqual(
            SessionKeepAwakePolicy.keptSessionIDs(in: [older, unpinned, newest], isEnabled: true),
            [newest.id, older.id]
        )
        XCTAssertEqual(
            SessionKeepAwakePolicy.keptSessionIDs(in: [older, newest], isEnabled: false),
            []
        )
    }

    func testQuickExitsBackOffAndStopAfterTheLastDelay() {
        let start = Date(timeIntervalSince1970: 1_000)
        var streak = SessionKeepAwakePolicy.Streak.fresh
        var delays: [TimeInterval] = []

        for _ in SessionKeepAwakePolicy.restartDelays {
            // Started by Threading and exited a second later: a quick exit every time.
            streak.lastStartedAt = start
            guard case .after(let delay, let attempt) = SessionKeepAwakePolicy.restart(
                after: streak,
                now: start.addingTimeInterval(1)
            ) else {
                return XCTFail("stopped before the delays ran out")
            }
            delays.append(delay)
            streak.restarts = attempt
        }

        XCTAssertEqual(delays, SessionKeepAwakePolicy.restartDelays)
        streak.lastStartedAt = start
        XCTAssertEqual(
            SessionKeepAwakePolicy.restart(after: streak, now: start.addingTimeInterval(1)),
            .stop(restarts: SessionKeepAwakePolicy.restartDelays.count)
        )
    }

    func testAHealthyRunOrAUserStartedRunBeginsANewStreak() {
        let start = Date(timeIntervalSince1970: 1_000)
        let healthy = SessionKeepAwakePolicy.Streak(restarts: 4, lastStartedAt: start)
        let afterLongRun = start.addingTimeInterval(SessionKeepAwakePolicy.healthyRunDuration)

        XCTAssertEqual(
            SessionKeepAwakePolicy.restart(after: healthy, now: afterLongRun),
            .after(delay: SessionKeepAwakePolicy.restartDelays[0], attempt: 1)
        )
        XCTAssertEqual(
            SessionKeepAwakePolicy.restart(
                after: .init(restarts: 4, lastStartedAt: nil),
                now: start
            ),
            .after(delay: SessionKeepAwakePolicy.restartDelays[0], attempt: 1),
            "an agent the user started has no streak of Threading's to extend"
        )
    }

    // MARK: - Launch Edge

    func testLaunchStartsKeptSessionsOneIntervalApart() {
        let fixture = Fixture()
        let first = SessionID()
        let second = SessionID()
        fixture.kept = [first, second]

        fixture.coordinator.start()
        XCTAssertEqual(
            fixture.coordinator.nextStartAt,
            fixture.now.addingTimeInterval(Fixture.interval),
            "the first start waits a full interval: the restored selection's head start"
        )

        fixture.advance(by: Fixture.interval)
        XCTAssertEqual(fixture.started, [first])
        fixture.advance(by: Fixture.interval)
        XCTAssertEqual(fixture.started, [first, second])
        XCTAssertNil(fixture.coordinator.nextStartAt)
    }

    func testLaunchLeavesAwakeAndHeldSessionsAlone() {
        let fixture = Fixture()
        let awake = SessionID()
        let curfewed = SessionID()
        let failed = SessionID()
        fixture.kept = [awake, curfewed, failed]
        fixture.awake = [awake]
        fixture.holds = [curfewed: .curfew, failed: .launchFailure]

        fixture.coordinator.start()
        fixture.advance(by: Fixture.interval * 3)

        XCTAssertEqual(fixture.started, [])
        XCTAssertEqual(
            fixture.journal.filter { $0 == "Pinned session left stopped" }.count, 2
        )
    }

    // MARK: - Exit Edge

    func testAnExitRestartsAKeptSessionAfterTheFirstDelay() {
        let fixture = Fixture()
        let sessionID = SessionID()
        fixture.kept = [sessionID]
        fixture.awake = [sessionID]
        fixture.coordinator.start()

        fixture.awake = []
        fixture.center.post(TerminalSessionDidEnd(sessionID: sessionID))

        XCTAssertEqual(
            fixture.coordinator.nextStartAt,
            fixture.now.addingTimeInterval(SessionKeepAwakePolicy.restartDelays[0])
        )
        fixture.advance(by: SessionKeepAwakePolicy.restartDelays[0])
        XCTAssertEqual(fixture.started, [sessionID])
    }

    func testAnExitOfAnUnkeptSessionIsNotRestarted() {
        let fixture = Fixture()
        fixture.coordinator.start()

        fixture.center.post(TerminalSessionDidEnd(sessionID: SessionID()))

        XCTAssertNil(fixture.coordinator.nextStartAt)
    }

    func testRepeatedQuickExitsStopAfterTheLastDelay() {
        let fixture = Fixture()
        let sessionID = SessionID()
        fixture.kept = [sessionID]
        fixture.awake = [sessionID]
        fixture.coordinator.start()

        for delay in SessionKeepAwakePolicy.restartDelays {
            fixture.awake = []
            fixture.center.post(TerminalSessionDidEnd(sessionID: sessionID))
            fixture.advance(by: delay)
            XCTAssertEqual(fixture.started.last, sessionID)
            fixture.awake = [sessionID]
        }
        fixture.awake = []
        fixture.center.post(TerminalSessionDidEnd(sessionID: sessionID))

        XCTAssertNil(fixture.coordinator.nextStartAt, "it gives up rather than retry forever")
        XCTAssertEqual(fixture.started.count, SessionKeepAwakePolicy.restartDelays.count)
        XCTAssertTrue(fixture.journal.contains("Stopped restarting a pinned session"))
    }

    func testACurfewedExitIsLeftStopped() {
        let fixture = Fixture()
        let sessionID = SessionID()
        fixture.kept = [sessionID]
        fixture.awake = [sessionID]
        fixture.coordinator.start()
        fixture.advance(by: Fixture.interval)

        fixture.awake = []
        fixture.holds = [sessionID: .curfew]
        fixture.center.post(TerminalSessionDidEnd(sessionID: sessionID))

        XCTAssertNil(fixture.coordinator.nextStartAt)
    }

    // MARK: - Replacement Edge

    /// A login move, a surface switch or a restart stops the agent on purpose and puts it back
    /// only when its pane is showing. A kept session anywhere else is started again here, which
    /// is what keeps a pinned chat running after usage-limit recovery moved it unseen.
    func testAReplacedKeptSessionIsStartedAgainAsAFreshRun() {
        let fixture = Fixture()
        let sessionID = SessionID()
        fixture.kept = [sessionID]
        fixture.awake = [sessionID]
        fixture.coordinator.start()
        fixture.advance(by: Fixture.interval)  // The launch edge finds it awake.

        fixture.awake = []  // Discarded by the move, so no exit was announced.
        fixture.center.post(SessionAgentWasReplaced(sessionID: sessionID))

        XCTAssertEqual(fixture.coordinator.nextStartAt, fixture.now.addingTimeInterval(Fixture.interval))
        fixture.advance(by: Fixture.interval)
        XCTAssertEqual(fixture.started, [sessionID])
        XCTAssertTrue(
            fixture.journal.contains("Restarting a pinned session after its agent was replaced")
        )
    }

    /// A move is not a failure: a session that had been restarting quickly is not one exit from
    /// giving up after it is replaced.
    func testAReplacementStartsANewStreak() {
        let fixture = Fixture()
        let sessionID = SessionID()
        fixture.kept = [sessionID]
        fixture.awake = [sessionID]
        fixture.coordinator.start()
        fixture.advance(by: Fixture.interval)

        for delay in SessionKeepAwakePolicy.restartDelays.dropLast() {
            fixture.awake = []
            fixture.center.post(TerminalSessionDidEnd(sessionID: sessionID))
            fixture.advance(by: delay)
        }
        fixture.awake = []
        fixture.center.post(SessionAgentWasReplaced(sessionID: sessionID))
        fixture.advance(by: Fixture.interval)

        fixture.awake = []
        fixture.center.post(TerminalSessionDidEnd(sessionID: sessionID))
        XCTAssertEqual(
            fixture.coordinator.nextStartAt,
            fixture.now.addingTimeInterval(SessionKeepAwakePolicy.restartDelays[0]),
            "the exit after a replacement is the first of a new streak"
        )
    }

    func testAReplacedSessionThatIsAwakeOrNotKeptIsNotStarted() {
        let fixture = Fixture()
        let showing = SessionID()
        fixture.kept = [showing]
        fixture.awake = [showing]
        fixture.coordinator.start()
        fixture.advance(by: Fixture.interval)

        // The showing pane relaunched its own agent before the start fell due.
        fixture.center.post(SessionAgentWasReplaced(sessionID: showing))
        fixture.center.post(SessionAgentWasReplaced(sessionID: SessionID()))
        fixture.advance(by: Fixture.interval * 2)

        XCTAssertEqual(fixture.started, [])
    }

    func testAReplacedSessionHeldByACurfewIsLeftStopped() {
        let fixture = Fixture()
        let sessionID = SessionID()
        fixture.kept = [sessionID]
        fixture.awake = [sessionID]
        fixture.coordinator.start()
        fixture.advance(by: Fixture.interval)

        fixture.awake = []
        fixture.holds = [sessionID: .curfew]
        fixture.center.post(SessionAgentWasReplaced(sessionID: sessionID))
        fixture.advance(by: Fixture.interval)

        XCTAssertEqual(fixture.started, [])
        XCTAssertTrue(fixture.journal.contains("Pinned session left stopped"))
    }

    // MARK: - Membership Edges

    /// The rule the whole design rests on. A session closed from its menu is dormant because
    /// somebody decided so; a sidebar change that names it must not start it again.
    func testADormantKeptSessionIsNotRevivedByAnUnrelatedChange() {
        let fixture = Fixture()
        let sessionID = SessionID()
        fixture.kept = [sessionID]
        fixture.awake = [sessionID]
        fixture.coordinator.start()
        fixture.advance(by: Fixture.interval)

        fixture.awake = []  // Closed from its menu: discarded, so no exit was announced.
        fixture.center.post(ProjectsDidChange(sidebarImpact: .sessionRow(sessionID)))
        fixture.center.post(ProjectsDidChange(sidebarImpact: .structure))

        XCTAssertNil(fixture.coordinator.nextStartAt)
        XCTAssertEqual(fixture.started, [])
    }

    func testPinningStartsASessionAndUnpinningCancelsItsStart() {
        let fixture = Fixture()
        let projectID = ProjectID()
        let sessionID = SessionID()
        fixture.coordinator.start()

        fixture.kept = [sessionID]
        fixture.center.post(ProjectsDidChange(
            sidebarImpact: .sessionStructure(projectID: projectID, sessionID: sessionID)
        ))
        XCTAssertNotNil(fixture.coordinator.nextStartAt)

        fixture.kept = []
        fixture.center.post(ProjectsDidChange(
            sidebarImpact: .sessionStructure(projectID: projectID, sessionID: sessionID)
        ))
        XCTAssertNil(fixture.coordinator.nextStartAt)
        fixture.advance(by: Fixture.interval)
        XCTAssertEqual(fixture.started, [])
    }

    func testSwitchingTheSettingOnStartsEveryPinnedSessionAndOffCancels() {
        let fixture = Fixture()
        let first = SessionID()
        let second = SessionID()
        fixture.coordinator.start()

        fixture.kept = [first, second]
        fixture.center.post(AppSettingsDidChange(
            changedSetting: AppSettingIdentity.keepsPinnedSessionsAwake.rawValue
        ))
        fixture.advance(by: Fixture.interval)
        XCTAssertEqual(fixture.started, [first])

        fixture.kept = []
        fixture.center.post(AppSettingsDidChange(
            changedSetting: AppSettingIdentity.keepsPinnedSessionsAwake.rawValue
        ))
        fixture.advance(by: Fixture.interval)
        XCTAssertEqual(fixture.started, [first], "switching off cancels what was still waiting")
    }

    func testStopDropsPendingStarts() {
        let fixture = Fixture()
        let sessionID = SessionID()
        fixture.kept = [sessionID]
        fixture.coordinator.start()

        fixture.coordinator.stop()
        fixture.center.post(TerminalSessionDidEnd(sessionID: sessionID))

        XCTAssertNil(fixture.coordinator.nextStartAt)
        fixture.advance(by: Fixture.interval)
        XCTAssertEqual(fixture.started, [])
    }

    // MARK: - Retention

    func testAKeptAwakeSessionIsNeverRetiredAndTakesNoWarmSlot() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        let stale = now.addingTimeInterval(-2 * SessionRestoreDefaults.secondsPerDay)
        let kept = candidate(lastWarmUseAt: stale, isKeptAwake: true)
        let recent = (1 ... 4).map { offset in
            candidate(lastWarmUseAt: now.addingTimeInterval(-TimeInterval(offset * 60)))
        }

        let plan = SessionProcessRetentionPolicy.plan(
            candidates: [kept] + recent,
            windowDays: 1,
            limit: 4,
            now: now
        )

        XCTAssertFalse(plan.retire.contains(kept.sessionID))
        XCTAssertNil(plan.warmIdleExpirations[kept.sessionID])
        XCTAssertEqual(Set(plan.warmIdleExpirations.keys), Set(recent.map(\.sessionID)))
    }

    // MARK: - Fixtures

    private func session(
        pinned: Bool,
        archived: Bool = false,
        lastActiveAt: Date = Date(timeIntervalSince1970: 100)
    ) -> AgentSession {
        var session = AgentSession(kind: .claude, title: "kept")
        session.isPinned = pinned
        session.isArchived = archived
        session.lastActiveAt = lastActiveAt
        return session
    }

    private func candidate(
        lastWarmUseAt: Date,
        isKeptAwake: Bool = false
    ) -> SessionProcessRetentionCandidate {
        SessionProcessRetentionCandidate(
            sessionID: SessionID(),
            lastWarmUseAt: lastWarmUseAt,
            isResumable: true,
            isHostBacked: false,
            runtime: SessionRuntimeSnapshot(
                process: .ready,
                turn: .none,
                continuation: .none,
                blocker: .none,
                activity: .idle,
                reportsOwnTurns: true
            ),
            isLocallyVisible: false,
            hasRemoteViewers: false,
            hasPendingInput: false,
            hasPendingCheckoutMove: false,
            isKeptAwake: isKeptAwake
        )
    }

    /// The coordinator against a private notification center and a clock the test moves.
    @MainActor
    private final class Fixture {
        static let interval: TimeInterval = 1

        let center = NotificationCenter()
        var now = Date(timeIntervalSince1970: 1_000_000)
        var kept: [SessionID] = []
        var awake: Set<SessionID> = []
        var holds: [SessionID: SessionKeepAwakeCoordinator.Hold] = [:]
        var started: [SessionID] = []
        var journal: [String] = []
        private(set) var coordinator: SessionKeepAwakeCoordinator!

        init() {
            coordinator = SessionKeepAwakeCoordinator(
                center: center,
                staggerInterval: Self.interval,
                dependencies: .init(
                    keptSessionIDs: { [unowned self] in self.kept },
                    isKept: { [unowned self] in self.kept.contains($0) },
                    isAwake: { [unowned self] in self.awake.contains($0) },
                    hold: { [unowned self] in self.holds[$0] },
                    start: { [unowned self] sessionID in
                        self.started.append(sessionID)
                        self.awake.insert(sessionID)
                        return true
                    },
                    now: { [unowned self] in self.now },
                    journal: { [unowned self] message, _ in self.journal.append(message) }
                )
            )
        }

        /// Moves the clock and performs whatever fell due, the way the timer would.
        func advance(by interval: TimeInterval) {
            now = now.addingTimeInterval(interval)
            while let next = coordinator.nextStartAt, next <= now {
                coordinator.performDueStart()
            }
        }
    }
}
