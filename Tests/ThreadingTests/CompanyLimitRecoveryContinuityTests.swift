import AppKit
import XCTest
@testable import Threading

// MARK: - Fixture

/// Logins, companies and readings for `companies.md` D9, stated rather than discovered. The login
/// names are ones no developer has on disk, so nothing here resolves to a real login, reading or
/// company, and every store is the test's own.
private enum ContinuityFixture {

    static func login(_ name: String) -> AccountID {
        AccountID(provider: .claude, handle: .named(name))
    }

    static let tern01 = login("tern01")
    static let tern02 = login("tern02")
    static let tern03 = login("tern03")
    static let solo = login("solo-continuity")
    static let kite01 = login("kite01")

    static let ternID = CompanyID()
    static let kiteID = CompanyID()

    static func tern(switches: Bool = true) -> Company {
        Company(id: ternID, name: "Tern", members: [tern01, tern02, tern03], switchesOnLimit: switches)
    }

    static func kite() -> Company {
        Company(id: kiteID, name: "Kite", members: [kite01], switchesOnLimit: true)
    }

    @MainActor
    static func companies(_ stored: [Company], enabled: Bool = true) -> ProjectDefaultAccounts.Companies {
        ProjectDefaultAccounts.Companies(isEnabled: enabled, stored: { stored })
    }

    /// The name a login is shown by: its handle, capitalised.
    static func name(_ id: AccountID) -> String {
        let handle = id.handle.name
        return handle.prefix(1).uppercased() + handle.dropFirst()
    }

    /// Named and resolved, so `AccountName.display` never scans the developer's logins for it.
    static func account(_ id: AccountID) -> AgentAccount {
        AgentAccount(
            provider: id.provider,
            handle: id.handle,
            configPath: "/tmp/.continuity-\(id.handle.name)",
            displayName: name(id),
            presentationNameIsResolved: true
        )
    }

    /// A reading taken now: `used` of a five-hour window that turns over `resetsIn` from now.
    static func usage(used: Double, resetsIn: TimeInterval, now: Date = Date()) -> AccountUsage {
        AccountUsage(
            windows: [AccountUsage.Window(
                id: "5h",
                label: "5h",
                fraction: used,
                resetsAt: now.addingTimeInterval(resetsIn),
                windowDuration: UsageDefaults.fiveHourSeconds
            )],
            planLabel: "Max",
            observedAt: now,
            source: .api
        )
    }

    static let refusalText = "You've hit your session limit · resets 6pm"

    /// A live refusal as a rendered conversation's stream states it, with its own identity.
    static func liveStop(_ identity: String = UUID().uuidString.lowercased()) -> UsageLimitStop {
        NativeUsageLimitRefusal.stop(text: refusalText, typed: nil, identity: identity)!
    }
}

/// The park a surface wears, and whether recovery was carrying the chat at the moment it was
/// raised: the order every reader of that edge (a watch, a held automation run) depends on.
@MainActor
private final class RecordingParkSurface: AgentLimitParkingSurface {
    private(set) var parks: [Bool] = []
    private(set) var carriedAtPark: [Bool] = []
    private(set) var clears = 0
    var carrying: () -> Bool = { false }

    func noteLimitParked(recoveryArmed: Bool) {
        parks.append(recoveryArmed)
        carriedAtPark.append(carrying())
    }

    func noteLimitCleared() {
        clears += 1
    }
}

/// One coordinator over the test's own stores, readings, companies and notification centre.
@MainActor
private final class RecoveryHarness {
    private typealias F = ContinuityFixture

    let center = NotificationCenter()
    let sessionID: SessionID
    let scheduled: ScheduledMessageStore
    let suggestions: LimitEscapeSuggestionStore
    let surface = RecordingParkSurface()
    private let observations: AppEventObservations
    private(set) var coordinator: LimitRecoveryCoordinator!

    private(set) var moves: [AccountID] = []
    private(set) var parks: [LimitRecoveryDidPark] = []
    private(set) var giveUps: [LimitRecoveryDidGiveUp] = []

    /// What a rendered conversation's stream typed for its last turn.
    var conversationStop: UsageLimitStop?
    /// What a terminal's transcript ends on when it is read now.
    var stopNow: UsageLimitObservation?
    private(set) var stopReads = 0

    init(
        sessionID: SessionID,
        current: AccountID,
        destinations: [AccountID],
        readings: [AccountID: AccountUsage],
        companies: ProjectDefaultAccounts.Companies,
        directory: URL
    ) {
        self.sessionID = sessionID
        scheduled = ScheduledMessageStore(directory: directory, center: center)
        suggestions = LimitEscapeSuggestionStore(
            center: center,
            computeSuggestion: { sessionID, _ in
                LimitEscapeSuggestion(sessionID: sessionID, resetHint: nil, model: nil)
            },
            warmCandidateReadings: { _ in }
        )
        observations = AppEventObservations(center: center)
        let usage = AccountUsageService(observesActivity: false, fetcher: { account in
            guard let reading = readings[account.id] else {
                throw UsageFetchError.network("no reading in this fixture")
            }
            return reading
        })
        let currentAccount = F.account(current)
        let destinationAccounts = destinations.map(F.account)
        let scheduled = scheduled
        let suggestions = suggestions
        let center = center
        coordinator = LimitRecoveryCoordinator(dependencies: .init(
            parkingSurface: { [unowned self] id, _ in id == self.sessionID ? self.surface : nil },
            conversationStop: { [unowned self] _ in self.conversationStop },
            readStopNow: { [unowned self] _ in
                self.stopReads += 1
                return self.stopNow
            },
            account: { _ in currentAccount },
            destinations: { _ in destinationAccounts },
            companies: { companies },
            usage: usage,
            scheduled: scheduled,
            suggestions: suggestions,
            center: center
        ))
        surface.carrying = { [unowned self] in self.coordinator.isCarrying(self.sessionID) }
        observations.observe(LimitAccountResumeRequested.self) { [unowned self] event in
            self.moves.append(event.accountID)
        }
        observations.observe(LimitRecoveryDidPark.self) { [unowned self] event in
            self.parks.append(event)
        }
        observations.observe(LimitRecoveryDidGiveUp.self) { [unowned self] event in
            self.giveUps.append(event)
        }
    }
}

/// Gives the usage reads a bounded time to land, and fails the case if they never do.
@MainActor
private func eventually(
    timeout: TimeInterval = 5,
    file: StaticString = #filePath,
    line: UInt = #line,
    until condition: () -> Bool
) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline {
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    XCTAssertTrue(condition(), "never settled", file: file, line: line)
}

/// A rendered chat in the hosted store, which is where the recovery chain reads its answers.
@MainActor
private func hostedChat(on login: AccountID, in directory: URL, nativeUI: Bool = true) throws -> AgentSession {
    let folder = directory.appendingPathComponent("checkout-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let project = try XCTUnwrap(ProjectStore.shared.addProject(folderURL: folder))
    return try XCTUnwrap(ProjectStore.shared.addSession(
        to: project.id,
        kind: .claude,
        accountHandle: login.handle,
        usesNativeUI: nativeUI,
        title: "Sweep"
    ))
}

// MARK: - A Rendered Conversation's Refusal

/// A native refusal gets the terminal's decision through the one entry point
/// (`LimitRecoveryCoordinator.conversationTurnRefused`): the chain, the boundary, the budget, the
/// wait for the first login back, the receipts (`companies.md` D9).
@MainActor
final class CompanyLimitRecoveryNativeTests: HostedStoreTestCase {

    private typealias F = ContinuityFixture

    private var directory: URL!

    override func setUp() async throws {
        try await super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("continuity-native-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        PreferenceStore.shared.removeObject(forKey: LimitRecoverySettings.storageKey)
        if let directory { try? FileManager.default.removeItem(at: directory) }
        try await super.tearDown()
    }

    private func makeHarness(
        for session: AgentSession,
        readings: [AccountID: AccountUsage],
        companies: ProjectDefaultAccounts.Companies
    ) -> RecoveryHarness {
        RecoveryHarness(
            sessionID: session.id,
            current: F.tern01,
            destinations: [F.tern02, F.tern03, F.solo, F.kite01],
            readings: readings,
            companies: companies,
            directory: directory.appendingPathComponent("scheduled-\(UUID().uuidString)", isDirectory: true)
        )
    }

    func testANativeRefusalMovesWithinTheCompany() async throws {
        let session = try hostedChat(on: F.tern01, in: directory)
        let harness = makeHarness(for: session, readings: [
            F.tern02: F.usage(used: 0.4, resetsIn: 2 * 3600),
            F.tern03: F.usage(used: 1.0, resetsIn: 3600),
            F.solo: F.usage(used: 0.05, resetsIn: 2 * 3600),
            F.kite01: F.usage(used: 0.1, resetsIn: 2 * 3600)
        ], companies: F.companies([F.tern(), F.kite()]))
        let stop = F.liveStop()

        harness.coordinator.conversationTurnRefused(session.id, stop: stop)
        XCTAssertEqual(harness.surface.parks, [true], "parked as carried while the readings land, never flagged")
        XCTAssertEqual(harness.surface.carriedAtPark, [true], "recovery holds the chat by the time its park is raised")

        await eventually { !harness.moves.isEmpty }
        XCTAssertEqual(harness.moves, [F.tern02], "the company's login with room, not the roomier one outside it")
        XCTAssertTrue(harness.parks.isEmpty, "a move is no wait")
        XCTAssertTrue(harness.giveUps.isEmpty)

        // The turn's edge, then an owner asking about the same stop: one decision.
        harness.coordinator.conversationTurnRefused(session.id, stop: stop)
        XCTAssertEqual(harness.moves.count, 1)
    }

    func testANativeRefusalWithTheWholeCompanyOutWaitsForTheFirstLoginBack() async throws {
        let session = try hostedChat(on: F.tern01, in: directory)
        let harness = makeHarness(for: session, readings: [
            F.tern01: F.usage(used: 1.0, resetsIn: 3 * 3600),
            F.tern02: F.usage(used: 1.0, resetsIn: 3600),
            F.tern03: F.usage(used: 1.0, resetsIn: 2 * 3600),
            F.solo: F.usage(used: 0.05, resetsIn: 2 * 3600),
            F.kite01: F.usage(used: 0.1, resetsIn: 2 * 3600)
        ], companies: F.companies([F.tern(), F.kite()]))

        harness.coordinator.conversationTurnRefused(session.id, stop: F.liveStop())
        await eventually { !harness.parks.isEmpty }

        let owed = harness.scheduled.messages(for: session.id).filter(\.isOwedLimitRecoveryContinuation)
        XCTAssertEqual(owed.count, 1)
        let wait = try XCTUnwrap(owed.first)
        XCTAssertEqual(wait.limitRecoveryAccountID, F.tern02, "the company login that comes back first")
        XCTAssertEqual(harness.parks.map(\.loginName), ["Tern02"], "announced once, naming the login")
        XCTAssertEqual(harness.parks.first?.dueAt, wait.dueAt)
        XCTAssertTrue(harness.moves.isEmpty, "nothing outside the company is tried")
        XCTAssertTrue(harness.giveUps.isEmpty)
        XCTAssertEqual(harness.surface.parks, [true, true], "carried from the refusal to the filed wait")
        XCTAssertTrue(harness.coordinator.isCarrying(session.id))
        XCTAssertEqual(
            harness.coordinator.pause(of: session.id),
            .waits(loginName: "Tern02", until: try XCTUnwrap(wait.dueAt))
        )
    }

    func testANativeRefusalNothingAnswersForIsFlaggedAndNotCarried() async throws {
        let session = try hostedChat(on: F.tern01, in: directory)
        PreferenceStore.shared.set(LimitRecoveryPolicy.flagOnly.rawValue, forKey: LimitRecoverySettings.storageKey)
        let harness = makeHarness(for: session, readings: [:], companies: F.companies([F.tern(switches: false)]))

        harness.coordinator.conversationTurnRefused(session.id, stop: F.liveStop())

        XCTAssertEqual(harness.surface.parks, [false], "flagged: nothing carries it")
        XCTAssertEqual(
            harness.surface.carriedAtPark, [false],
            "recovery let go before the flag was raised, so a watch or a run reading that edge settles"
        )
        XCTAssertTrue(harness.suggestions.hasStandingRefusal(for: session.id), "the offer stands")
        XCTAssertFalse(harness.coordinator.isCarrying(session.id))
        XCTAssertNil(harness.coordinator.pause(of: session.id))
        XCTAssertTrue(harness.moves.isEmpty)
        XCTAssertTrue(harness.parks.isEmpty)
        XCTAssertTrue(harness.giveUps.isEmpty, "a flag the user's answer asked for is no give-up")
    }

    /// Companies off: the chain is the session's, its checkout's and Settings' as before, and a
    /// move reads every other login.
    func testWithCompaniesOffTheChainIsTheOneItWas() async throws {
        let session = try hostedChat(on: F.tern01, in: directory)
        let readings = [
            F.tern02: F.usage(used: 0.4, resetsIn: 2 * 3600),
            F.solo: F.usage(used: 0.05, resetsIn: 2 * 3600),
            F.kite01: F.usage(used: 0.1, resetsIn: 2 * 3600)
        ]
        let off = F.companies([F.tern(), F.kite()], enabled: false)

        PreferenceStore.shared.set(LimitRecoveryPolicy.flagOnly.rawValue, forKey: LimitRecoverySettings.storageKey)
        let flagged = makeHarness(for: session, readings: readings, companies: off)
        flagged.coordinator.conversationTurnRefused(session.id, stop: F.liveStop())
        XCTAssertEqual(flagged.surface.parks, [false], "Settings' quiet answer, the company never asked")
        XCTAssertTrue(flagged.moves.isEmpty)

        XCTAssertEqual(
            ProjectStore.shared.setLimitRecoveryPolicy(.resumeOnBestAccount, forSessionID: session.id),
            .applied
        )
        let moving = makeHarness(for: session, readings: readings, companies: off)
        moving.coordinator.conversationTurnRefused(session.id, stop: F.liveStop())
        await eventually { !moving.moves.isEmpty }
        XCTAssertEqual(moving.moves, [F.solo], "no company bounds it: the login with the most room")
    }

    func testASpentBudgetFlagsTheConversationAndSaysSo() async throws {
        let session = try hostedChat(on: F.tern01, in: directory)
        let harness = makeHarness(for: session, readings: [
            F.tern02: F.usage(used: 0.4, resetsIn: 2 * 3600)
        ], companies: F.companies([F.tern()]))

        for round in 1...LimitRecoveryDefaults.automaticMigrationAllowance {
            harness.coordinator.conversationTurnRefused(session.id, stop: F.liveStop("round-\(round)"))
            await eventually { harness.moves.count == round }
            // The continuation spoke on the new login before the next refusal.
            harness.coordinator.conversationRefusalCleared(session.id)
        }

        harness.coordinator.conversationTurnRefused(session.id, stop: F.liveStop("one-too-many"))

        XCTAssertEqual(harness.moves.count, LimitRecoveryDefaults.automaticMigrationAllowance)
        XCTAssertEqual(harness.surface.parks.last, false, "flagged")
        XCTAssertEqual(harness.giveUps.count, 1, "given up once, for whoever waits on it")
        XCTAssertEqual(
            harness.suggestions.offer(for: session.id)?.problem,
            LimitRecoveryStrings.budgetSpentProblem
        )
        XCTAssertFalse(harness.coordinator.isCarrying(session.id))
    }

    /// Replay restores history, and history is never decided on: only the live stream's own
    /// refusal carries the identity recovery takes.
    func testOnlyALiveRefusalIsEverHandedToRecovery() throws {
        let live = try XCTUnwrap(NativeUsageLimitRefusal.stop(text: F.refusalText, typed: nil, identity: "abc"))
        XCTAssertEqual(live.recordID, "native:abc")
        XCTAssertTrue(NativeUsageLimitRefusal.isLive(live))

        let replayed = try XCTUnwrap(UsageLimitStop.recognised(in: F.refusalText))
        XCTAssertFalse(NativeUsageLimitRefusal.isLive(replayed), "what replay restores")

        // A runtime that types the class but words it otherwise still counts.
        let resetsAt = Date().addingTimeInterval(2 * 3600)
        let typed = try XCTUnwrap(NativeUsageLimitRefusal.stop(
            text: "Request rejected",
            typed: .usageLimit(resetsAt: resetsAt, ranTools: false)
        ))
        XCTAssertEqual(typed.message, "Request rejected")
        XCTAssertEqual(typed.resetHint, UsageFormat.glanceMoment(resetsAt))
        XCTAssertEqual(
            NativeUsageLimitRefusal.stop(text: nil, typed: .usageLimit(resetsAt: nil, ranTools: true))?.message,
            TranscriptUsageLimitDefaults.unstatedRefusal
        )
        XCTAssertNil(NativeUsageLimitRefusal.stop(text: "All done", typed: nil))
        XCTAssertNil(NativeUsageLimitRefusal.stop(text: "Sign in again", typed: .authenticationFailed))
    }
}

// MARK: - The Order Settling Waits On

/// A run's turn ends a beat before recovery has read its refusal; whoever settles on that edge
/// asks recovery to look now and decides on its answer, with no sleep in between (`companies.md`
/// D7, carried into step 6).
@MainActor
final class CompanyLimitRecoveryOrderTests: HostedStoreTestCase {

    private typealias F = ContinuityFixture

    private var directory: URL!

    override func setUp() async throws {
        try await super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("continuity-order-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        PreferenceStore.shared.removeObject(forKey: LimitRecoverySettings.storageKey)
        if let directory { try? FileManager.default.removeItem(at: directory) }
        try await super.tearDown()
    }

    private func makeHarness(for session: AgentSession, companies: ProjectDefaultAccounts.Companies) -> RecoveryHarness {
        RecoveryHarness(
            sessionID: session.id,
            current: F.tern01,
            destinations: [F.tern02],
            readings: [F.tern02: F.usage(used: 0.4, resetsIn: 2 * 3600)],
            companies: companies,
            directory: directory.appendingPathComponent("scheduled-\(UUID().uuidString)", isDirectory: true)
        )
    }

    private var transcriptRefusal: UsageLimitObservation {
        UsageLimitObservation(
            stop: UsageLimitStop(message: "You've hit your session limit", recordID: "refusal-1"),
            evidence: .providerRefusal
        )
    }

    func testTheTurnEndsFirstThenRecoveryIsAskedAndTheRunIsHeld() async throws {
        let session = try hostedChat(on: F.tern01, in: directory, nativeUI: false)
        let harness = makeHarness(for: session, companies: F.companies([F.tern()]))
        harness.stopNow = transcriptRefusal

        // The turn has ended and the poll has not read the transcript yet.
        XCTAssertFalse(harness.coordinator.isCarrying(session.id))

        let held = await TriggerRunLimitHold.holdsOpen(
            .followCompany,
            deadline: Date().addingTimeInterval(3600),
            examineStop: { await harness.coordinator.examineStopNow(session.id) }
        )

        XCTAssertTrue(held, "recovery looked when asked and took the chat")
        XCTAssertEqual(harness.stopReads, 1)

        // Asked again while it carries the stop: answered from what it holds, never read again.
        let again = await harness.coordinator.examineStopNow(session.id)
        XCTAssertTrue(again)
        XCTAssertEqual(harness.stopReads, 1, "decided once")

        await eventually { !harness.moves.isEmpty }
        XCTAssertEqual(harness.moves, [F.tern02])
    }

    func testARenderedConversationIsAskedTheSameWay() async throws {
        let session = try hostedChat(on: F.tern01, in: directory)
        let harness = makeHarness(for: session, companies: F.companies([F.tern()]))
        harness.conversationStop = F.liveStop()

        let held = await TriggerRunLimitHold.holdsOpen(
            .followCompany,
            deadline: Date().addingTimeInterval(3600),
            examineStop: { await harness.coordinator.examineStopNow(session.id) }
        )

        XCTAssertTrue(held)
        XCTAssertEqual(harness.stopReads, 0, "its own stream's refusal, no transcript read")
        await eventually { !harness.moves.isEmpty }
    }

    func testARunRecoveryDoesNotTakeSettlesAndStopNeverAsks() async throws {
        let session = try hostedChat(on: F.tern01, in: directory, nativeUI: false)
        PreferenceStore.shared.set(LimitRecoveryPolicy.flagOnly.rawValue, forKey: LimitRecoverySettings.storageKey)
        let harness = makeHarness(for: session, companies: F.companies([F.tern(switches: false)]))
        harness.stopNow = transcriptRefusal

        let followed = await TriggerRunLimitHold.holdsOpen(
            .followCompany,
            deadline: Date().addingTimeInterval(3600),
            examineStop: { await harness.coordinator.examineStopNow(session.id) }
        )
        XCTAssertFalse(followed, "flagged, so nothing carries it and the run settles")
        XCTAssertEqual(harness.surface.parks, [false])

        var asked = 0
        let stopped = await TriggerRunLimitHold.holdsOpen(
            .stop,
            deadline: Date().addingTimeInterval(3600),
            examineStop: { asked += 1; return true }
        )
        let late = await TriggerRunLimitHold.holdsOpen(
            .followCompany,
            deadline: Date().addingTimeInterval(-1),
            examineStop: { asked += 1; return true }
        )
        XCTAssertFalse(stopped)
        XCTAssertFalse(late)
        XCTAssertEqual(asked, 0, "Stop and a run past its maximum runtime settle without asking")
    }

    /// The archive-on-refusal path asks the same question last and never files away a chat
    /// recovery has taken, even when the turn ended before recovery read the refusal.
    func testARefusedRunNeverArchivesAChatRecoveryCarries() async throws {
        let session = try hostedChat(on: F.tern01, in: directory, nativeUI: false)
        let harness = makeHarness(for: session, companies: F.companies([F.tern()]))
        harness.stopNow = transcriptRefusal
        let refused = AgentTurnFailure.usageLimit(resetsAt: nil, ranTools: false)

        XCTAssertFalse(harness.coordinator.isCarrying(session.id))
        let archived = await TriggerRunLimitHold.archivesRefusedChat(
            failure: refused,
            promptReady: true,
            archivesOnSuccess: true,
            examineStop: { await harness.coordinator.examineStopNow(session.id) }
        )
        XCTAssertFalse(archived, "recovery took it when asked, so it is not filed away")
        await eventually { !harness.moves.isEmpty }

        var asked = 0
        let examine: @MainActor () async -> Bool = { asked += 1; return false }
        let uncarried = await TriggerRunLimitHold.archivesRefusedChat(
            failure: refused, promptReady: true, archivesOnSuccess: true, examineStop: examine
        )
        XCTAssertTrue(uncarried, "a refused chat nothing carries is filed with the routine ones")
        XCTAssertEqual(asked, 1)

        for (failure, ready, archives) in [
            (AgentTurnFailure.usageLimit(resetsAt: nil, ranTools: true), true, true),
            (refused, false, true),
            (refused, true, false),
            (AgentTurnFailure.authenticationFailed, true, true)
        ] {
            let filed = await TriggerRunLimitHold.archivesRefusedChat(
                failure: failure, promptReady: ready, archivesOnSuccess: archives, examineStop: examine
            )
            XCTAssertFalse(filed)
        }
        XCTAssertEqual(asked, 1, "recovery is asked last, only when everything else says archive")
    }
}

// MARK: - Continuing With Nobody Watching

/// A terminal chat recovery carries is started in the background to take its continuation, once,
/// and a start that does not come up is reported rather than retried (`companies.md` D9).
@MainActor
final class CompanyLimitRecoveryRelaunchTests: XCTestCase {

    @MainActor
    private final class Fixture {
        static let interval: TimeInterval = 1

        let center = NotificationCenter()
        var now = Date(timeIntervalSince1970: 1_000_000)
        var awake: Set<SessionID> = []
        var holds: [SessionID: SessionKeepAwakeCoordinator.Hold] = [:]
        var carried: Set<SessionID> = []
        var startSucceeds = true
        var started: [SessionID] = []
        var failures: [(sessionID: SessionID, reason: String)] = []
        private(set) var coordinator: SessionKeepAwakeCoordinator!

        init() {
            coordinator = SessionKeepAwakeCoordinator(
                center: center,
                staggerInterval: Self.interval,
                dependencies: .init(
                    keptSessionIDs: { [] },
                    isKept: { _ in false },
                    isAwake: { [unowned self] in self.awake.contains($0) },
                    hold: { [unowned self] in self.holds[$0] },
                    start: { [unowned self] sessionID in
                        self.started.append(sessionID)
                        guard self.startSucceeds else { return false }
                        self.awake.insert(sessionID)
                        return true
                    },
                    now: { [unowned self] in self.now },
                    journal: { _, _ in },
                    carriedByRecovery: { [unowned self] in self.carried.contains($0) },
                    recoveryRelaunchFailed: { [unowned self] sessionID, reason in
                        self.failures.append((sessionID, reason))
                    }
                )
            )
            coordinator.start()
        }

        func advance(by interval: TimeInterval) {
            now = now.addingTimeInterval(interval)
            while let next = coordinator.nextStartAt, next <= now {
                coordinator.performDueStart()
            }
        }

        func process(_ sessionID: SessionID, from previous: SessionProcessState, to current: SessionProcessState) {
            func snapshot(_ process: SessionProcessState) -> SessionRuntimeSnapshot {
                SessionRuntimeSnapshot(
                    process: process,
                    turn: .none,
                    continuation: .none,
                    blocker: .none,
                    activity: process == .dormant ? .dormant : .idle,
                    reportsOwnTurns: process == .ready
                )
            }
            center.post(SessionRuntimeDidChange(
                sessionID: sessionID,
                transition: SessionRuntimeTransition(previous: snapshot(previous), current: snapshot(current)),
                cause: nil
            ))
        }

        /// The continuation typed and its turn opened.
        func turnBegan(_ sessionID: SessionID) {
            func snapshot(_ turn: SessionTurnState) -> SessionRuntimeSnapshot {
                SessionRuntimeSnapshot(
                    process: .ready,
                    turn: turn,
                    continuation: .none,
                    blocker: .none,
                    activity: turn.isInFlight ? .working : .idle,
                    reportsOwnTurns: true
                )
            }
            center.post(SessionRuntimeDidChange(
                sessionID: sessionID,
                transition: SessionRuntimeTransition(previous: snapshot(.none), current: snapshot(.inFlight(.reported))),
                cause: nil
            ))
        }

        /// Up once, then gone again: the agent's own exit, as the runtime and the terminal say it.
        func cameUpThenStopped(_ sessionID: SessionID) {
            process(sessionID, from: .dormant, to: .starting)
            process(sessionID, from: .starting, to: .ready)
            awake.remove(sessionID)
            process(sessionID, from: .ready, to: .dormant)
            center.post(TerminalSessionDidEnd(sessionID: sessionID))
        }
    }

    func testAContinuationDueOnADormantChatStartsItOnce() {
        let fixture = Fixture()
        let sessionID = SessionID()

        fixture.center.post(LimitRecoveryRelaunchRequested(sessionID: sessionID))
        fixture.center.post(LimitRecoveryRelaunchRequested(sessionID: sessionID))
        XCTAssertTrue(fixture.started.isEmpty, "paced like every other start")
        fixture.advance(by: Fixture.interval)
        XCTAssertEqual(fixture.started, [sessionID], "one relaunch per chat")

        fixture.process(sessionID, from: .dormant, to: .starting)
        fixture.process(sessionID, from: .starting, to: .ready)
        XCTAssertTrue(fixture.failures.isEmpty, "it came up; the scheduler's retry types the continuation")

        fixture.center.post(LimitRecoveryRelaunchRequested(sessionID: sessionID))
        fixture.advance(by: Fixture.interval * 3)
        XCTAssertEqual(fixture.started, [sessionID], "an awake chat is never started again")
    }

    func testAStartThatFailsIsReportedOnceAndNeverRetried() {
        let fixture = Fixture()
        let sessionID = SessionID()
        fixture.startSucceeds = false

        fixture.center.post(LimitRecoveryRelaunchRequested(sessionID: sessionID))
        fixture.advance(by: Fixture.interval * 5)

        XCTAssertEqual(fixture.started, [sessionID])
        XCTAssertEqual(fixture.failures.map(\.sessionID), [sessionID])
        XCTAssertEqual(fixture.failures.first?.reason, "its agent could not be started")
    }

    func testAnAgentThatExitsBeforeItComesUpIsReportedOnce() {
        let fixture = Fixture()
        let sessionID = SessionID()

        fixture.center.post(LimitRecoveryRelaunchRequested(sessionID: sessionID))
        fixture.advance(by: Fixture.interval)
        fixture.process(sessionID, from: .dormant, to: .starting)
        fixture.awake.remove(sessionID)
        fixture.process(sessionID, from: .starting, to: .dormant)
        fixture.center.post(TerminalSessionDidEnd(sessionID: sessionID))
        fixture.advance(by: Fixture.interval * 5)

        XCTAssertEqual(fixture.failures.map(\.reason), ["its agent exited before it came up"])
        XCTAssertEqual(fixture.started, [sessionID], "nothing retries it")
    }

    /// Its one relaunch came up and stopped before the continuation was typed. The scheduler still
    /// owes the continuation and would ask again; the answer is a report, never a second start.
    func testARelaunchThatStopsBeforeItContinuesIsReportedNotStartedAgain() {
        let fixture = Fixture()
        let exitFirst = SessionID()
        let askedFirst = SessionID()
        fixture.carried = [exitFirst, askedFirst]

        fixture.center.post(LimitRecoveryRelaunchRequested(sessionID: exitFirst))
        fixture.advance(by: Fixture.interval)
        fixture.cameUpThenStopped(exitFirst)

        // The scheduler sees the chat dormant before the exit reaches the coordinator.
        fixture.center.post(LimitRecoveryRelaunchRequested(sessionID: askedFirst))
        fixture.advance(by: Fixture.interval)
        fixture.process(askedFirst, from: .dormant, to: .starting)
        fixture.process(askedFirst, from: .starting, to: .ready)
        fixture.awake.remove(askedFirst)
        fixture.center.post(LimitRecoveryRelaunchRequested(sessionID: askedFirst))
        fixture.process(askedFirst, from: .ready, to: .dormant)
        fixture.center.post(TerminalSessionDidEnd(sessionID: askedFirst))
        fixture.advance(by: Fixture.interval * 5)

        XCTAssertEqual(fixture.started, [exitFirst, askedFirst], "never a second relaunch")
        XCTAssertEqual(fixture.failures.map(\.sessionID), [exitFirst, askedFirst], "each reported once")
        XCTAssertEqual(
            Set(fixture.failures.map(\.reason)),
            ["its agent stopped again before it continued"]
        )
    }

    /// Once the continuation's turn opened, or nothing is owed any more, a later stop is the
    /// conversation's own business and nobody is told.
    func testARelaunchThatContinuedIsForgotten() {
        let fixture = Fixture()
        let continued = SessionID()
        let settled = SessionID()
        fixture.carried = [continued, settled]

        fixture.center.post(LimitRecoveryRelaunchRequested(sessionID: continued))
        fixture.advance(by: Fixture.interval)
        fixture.process(continued, from: .dormant, to: .starting)
        fixture.process(continued, from: .starting, to: .ready)
        fixture.turnBegan(continued)
        fixture.awake.remove(continued)
        fixture.process(continued, from: .ready, to: .dormant)
        fixture.center.post(TerminalSessionDidEnd(sessionID: continued))

        fixture.center.post(LimitRecoveryRelaunchRequested(sessionID: settled))
        fixture.advance(by: Fixture.interval)
        fixture.carried.remove(settled)
        fixture.cameUpThenStopped(settled)

        XCTAssertTrue(fixture.failures.isEmpty)
        XCTAssertEqual(fixture.started, [continued, settled])
    }

    func testAMovedChatNobodyKeepsIsStartedOnlyWhileRecoveryCarriesIt() {
        let fixture = Fixture()
        let carried = SessionID()
        let other = SessionID()
        fixture.carried = [carried]

        fixture.center.post(SessionAgentWasReplaced(sessionID: carried))
        fixture.center.post(SessionAgentWasReplaced(sessionID: other))
        fixture.advance(by: Fixture.interval * 3)

        XCTAssertEqual(fixture.started, [carried], "the continuation filed after the move needs it running")
    }

    func testAHeldChatIsReportedRatherThanStarted() {
        let fixture = Fixture()
        let sessionID = SessionID()
        fixture.holds[sessionID] = .curfew

        fixture.center.post(LimitRecoveryRelaunchRequested(sessionID: sessionID))
        fixture.advance(by: Fixture.interval * 3)

        XCTAssertTrue(fixture.started.isEmpty)
        XCTAssertEqual(fixture.failures.map(\.reason), ["a curfew holds the conversation"])
    }

    /// The other way a continuation can go unsent: the chat came up but never took the turn. The
    /// scheduler's patience ends, and the send it gives up on is handed to whoever gives the
    /// conversation up (`ScheduledMessageScheduler.shared` routes recovery's own to recovery).
    func testASendUnsentAfterItsWholeWaitIsHandedOnOnce() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("continuity-scheduler-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let center = NotificationCenter()
        let store = ScheduledMessageStore(directory: directory, center: center)
        let start = Date(timeIntervalSince1970: 1_775_000_000)
        var clock = start
        var gaveUp: [(message: ScheduledMessage, sentence: String, stateWhenTold: ScheduledMessage.State?)] = []
        let sessionID = SessionID()
        let scheduler = ScheduledMessageScheduler(
            store: store,
            center: center,
            workspaceCenter: NotificationCenter(),
            now: { clock },
            runtime: { _ in .test(activity: .idle, reportsOwnTurns: true) },
            sessionExists: { _ in true },
            gaveUp: { message, sentence in
                gaveUp.append((message, sentence, store[message.id]?.state))
            }
        )
        let message = try store.add(ScheduledMessage(
            dueAt: start.addingTimeInterval(60),
            target: .session(sessionID),
            text: LimitRecoveryDefaults.continuationText,
            anchor: .usageWindowReset(windowID: "5h"),
            purpose: .limitRecovery
        ), now: start).get()
        scheduler.start()

        clock = start.addingTimeInterval(120)
        scheduler.evaluate()
        scheduler.noteWaiting(message.id)
        store.relinquish(message.id, waitingBecause: LimitRecoveryStrings.relaunchingWait)
        clock = start.addingTimeInterval(120 + ScheduledMessageDefaults.waitingRetryWindow + 60)
        scheduler.evaluate()
        scheduler.evaluate()

        XCTAssertEqual(gaveUp.count, 1)
        XCTAssertEqual(gaveUp.first?.message.id, message.id)
        XCTAssertEqual(gaveUp.first?.message.purpose, .limitRecovery)
        guard case .failed? = gaveUp.first?.stateWhenTold else {
            return XCTFail("told after the store recorded the failure, so nothing retries it")
        }
    }
}

// MARK: - Provenance

/// Recovery's continuation is the host's word on the agent's behalf, so it is no person's turn,
/// and a subagent's reply after it reaches the parent like any other (`companies.md` D9).
@MainActor
final class CompanyLimitRecoveryProvenanceTests: HostedStoreTestCase {

    func testTheHostsContinuationIsNoPersonsTurnWherePeopleAreToldApart() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("continuity-provenance-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let project = try XCTUnwrap(ProjectStore.shared.addProject(folderURL: directory))
        let parent = try XCTUnwrap(ProjectStore.shared.addSession(to: project.id, kind: .claude, title: "Lead"))
        let child = try XCTUnwrap(ProjectStore.shared.addSession(
            to: project.id,
            kind: .claude,
            title: "Sweep",
            lineage: .subagent(of: parent.id)
        ))
        let previous = HookLifecycleRelay.observe
        var relayed: [HookLifecycleEvent] = []
        HookLifecycleRelay.observe = { relayed.append($0.event) }
        defer {
            HookLifecycleRelay.observe = previous
            MailStopContinuationLedger.reset()
            HostTypedTurns.forget(child.id)
        }

        // A person spoke to the subagent, and that turn hit its login's limit.
        SubagentReportBack.shared.turnStarted(sessionID: child.id, prompt: "Also check the lockfile")
        XCTAssertTrue(SubagentReportBack.shared.isUserTurnInFlight(child.id))

        // Recovery types its continuation; the CLI's hook reports the words it was given.
        HostTypedTurns.mark(child.id, text: LimitRecoveryDefaults.continuationText)
        let report = try XCTUnwrap(HookLifecycleReport(
            sessionID: child.id,
            event: .turnStarted,
            payload: ["prompt": LimitRecoveryDefaults.continuationText]
        ))
        HookLifecycleRelay.deliver(report)

        XCTAssertEqual(relayed, [.turnStarted])
        XCTAssertFalse(SubagentReportBack.shared.isUserTurnInFlight(child.id), "the host's word is no person's turn")
        XCTAssertEqual(
            HostTypedTurns.personsPrompt(child.id, reported: LimitRecoveryDefaults.continuationText),
            LimitRecoveryDefaults.continuationText,
            "the mark was spent by that turn: the same words later are a person's"
        )
    }

    func testAMarkIsTheHostsOnlyForItsOwnWordsAndOnlyWhileFresh() {
        let sessionID = SessionID()
        let typedAt = Date()
        defer { HostTypedTurns.forget(sessionID) }

        HostTypedTurns.mark(sessionID, text: "continue\n", at: typedAt)
        XCTAssertEqual(
            HostTypedTurns.personsPrompt(sessionID, reported: "Wait, stop", at: typedAt),
            "Wait, stop",
            "a person's turn before it is the person's"
        )
        XCTAssertNil(HostTypedTurns.personsPrompt(sessionID, reported: " continue ", at: typedAt.addingTimeInterval(5)))

        HostTypedTurns.mark(sessionID, text: "continue", at: typedAt)
        XCTAssertEqual(
            HostTypedTurns.personsPrompt(
                sessionID,
                reported: "continue",
                at: typedAt.addingTimeInterval(HostTypedTurnDefaults.lifetime + 1)
            ),
            "continue",
            "a mark that outlived any turn-start receipt never claims a person's later words"
        )
    }

    func testAChildsReplyAfterRecoveryIsMailedToItsParent() {
        let fixture = ParentFixture()
        let childID = fixture.child.id

        fixture.reporter.turnStarted(sessionID: childID, prompt: "Also check the lockfile")
        HostTypedTurns.mark(childID, text: LimitRecoveryDefaults.continuationText)
        fixture.reporter.turnStarted(
            sessionID: childID,
            prompt: HostTypedTurns.personsPrompt(childID, reported: LimitRecoveryDefaults.continuationText)
        )
        fixture.completeTurn(reply: "Bumped three packages; the lockfile is consistent.")

        XCTAssertEqual(fixture.mailed.map(\.text), ["Bumped three packages; the lockfile is consistent."])
        XCTAssertEqual(fixture.mailed.first?.parent, fixture.parentID)

        // Without the mark the same words would read as a person's, and the reply stays theirs.
        fixture.reporter.turnStarted(
            sessionID: childID,
            prompt: HostTypedTurns.personsPrompt(childID, reported: LimitRecoveryDefaults.continuationText)
        )
        fixture.completeTurn(reply: "Answered the person.")
        XCTAssertEqual(fixture.mailed.count, 1)
    }
}

// MARK: - Telling The Parent

/// One mail when a subagent is parked, none when it is moved, one when recovery gives it up.
@MainActor
final class CompanyLimitRecoveryParentMailTests: XCTestCase {

    func testAParkIsMailedOnceNamingTheChildTheLoginAndTheTime() throws {
        let fixture = ParentFixture()
        let dueAt = Date(timeIntervalSince1970: 1_800_000_000)

        fixture.center.post(LimitRecoveryDidPark(sessionID: fixture.child.id, loginName: "Tern02", dueAt: dueAt))
        fixture.center.post(LimitRecoveryDidPark(sessionID: fixture.child.id, loginName: "Tern02", dueAt: dueAt))

        XCTAssertEqual(fixture.mailed.count, 1, "a wait filed again is not a second mail")
        let mail = try XCTUnwrap(fixture.mailed.first)
        XCTAssertEqual(mail.parent, fixture.parentID)
        XCTAssertEqual(mail.child, fixture.child.id)
        XCTAssertTrue(mail.text.contains("“Dependency sweep”"))
        XCTAssertTrue(mail.text.contains(fixture.child.id.uuidString.lowercased()))
        XCTAssertTrue(mail.text.contains("Tern02"))
        XCTAssertTrue(mail.text.contains(LimitRecoveryParentMail.agentTime(dueAt)))
        XCTAssertTrue(mail.text.contains("paused"))
        XCTAssertTrue(mail.text.contains("This is Threading speaking, not the subagent."))
        XCTAssertFalse(mail.text.contains("—"))
    }

    func testAMoveIsNotMailed() {
        let fixture = ParentFixture()

        fixture.center.post(LimitAccountResumeRequested(sessionID: fixture.child.id, accountID: ContinuityFixture.tern02))
        fixture.center.post(SessionAgentWasReplaced(sessionID: fixture.child.id))

        XCTAssertTrue(fixture.mailed.isEmpty, "the child carries on; its report comes as usual")
    }

    func testAGiveUpIsMailedOnceWithTheReason() throws {
        let fixture = ParentFixture()

        let reason = "the unattended migration budget for this session is spent"
        fixture.center.post(LimitRecoveryDidGiveUp(sessionID: fixture.child.id, reason: reason))
        fixture.center.post(LimitRecoveryDidGiveUp(sessionID: fixture.child.id, reason: reason))

        XCTAssertEqual(fixture.mailed.count, 1)
        let mail = try XCTUnwrap(fixture.mailed.first?.text)
        XCTAssertTrue(mail.contains(reason))
        XCTAssertTrue(mail.contains("needs a decision"))
        XCTAssertFalse(mail.contains("—"))
    }

    func testANewTurnMakesTheNextStopNewsAgain() {
        let fixture = ParentFixture()
        let dueAt = Date(timeIntervalSince1970: 1_800_000_000)

        fixture.center.post(LimitRecoveryDidPark(sessionID: fixture.child.id, loginName: nil, dueAt: dueAt))
        fixture.completeTurn(reply: nil)
        fixture.center.post(LimitRecoveryDidPark(sessionID: fixture.child.id, loginName: nil, dueAt: dueAt))

        XCTAssertEqual(fixture.mailed.count, 2)
        XCTAssertTrue(fixture.mailed[0].text.contains("its login"), "an unnamed login is still a sentence")
    }

    func testOnlyTheParentItsSupervisionNamesIsTold() {
        let ended = ParentFixture()
        ended.supervision = nil
        ended.center.post(LimitRecoveryDidGiveUp(sessionID: ended.child.id, reason: "x"))
        XCTAssertTrue(ended.mailed.isEmpty)

        let stranger = ParentFixture()
        stranger.center.post(LimitRecoveryDidPark(sessionID: SessionID(), loginName: "Tern02", dueAt: Date()))
        XCTAssertTrue(stranger.mailed.isEmpty)
    }
}

/// A subagent, its parent's tenure, and the report-back reading them, on a private centre.
@MainActor
private final class ParentFixture {
    let center = NotificationCenter()
    let parentID = SessionID()
    let child: AgentSession
    var supervision: Supervision?
    var capture: CompletedTurnSnapshot?
    private var generation: UInt64 = 0
    private(set) var mailed: [(text: String, parent: SessionID, child: SessionID)] = []
    private(set) var reporter: SubagentReportBack!

    init() {
        var child = AgentSession(kind: .claude, title: "Dependency sweep", accountHandle: ContinuityFixture.tern01.handle)
        child.lineage = .subagent(of: parentID)
        self.child = child
        supervision = Supervision(managerID: parentID, childID: child.id, brief: "Sweep the dependencies")
        reporter = SubagentReportBack(center: center, dependencies: .init(
            session: { [unowned self] id in id == self.child.id ? self.child : nil },
            supervision: { [unowned self] _ in self.supervision },
            snapshot: { [unowned self] _ in self.capture },
            mail: { [unowned self] text, parent, child in self.mailed.append((text, parent, child)) },
            recordReport: { _ in }
        ))
        reporter.start()
    }

    /// A whole turn: it starts, the provider captures `reply` (nothing when nil), and it settles.
    func completeTurn(reply: String?) {
        post(from: .idle, to: .working)
        if let reply {
            generation += 1
            capture = CompletedTurnSnapshot(sessionID: child.id, generation: generation, finalAssistantText: reply)
        }
        post(from: .working, to: .idle)
    }

    private func post(from previous: SessionActivity, to current: SessionActivity) {
        center.post(SessionRuntimeDidChange(
            sessionID: child.id,
            transition: SessionRuntimeTransition(previous: .test(activity: previous), current: .test(activity: current)),
            cause: nil
        ))
    }
}

// MARK: - The Watch

/// `watch_session` on a child recovery has paused says paused at its usage limit, with the login
/// and the time when they are known, never finished or idle (`companies.md` D9).
@MainActor
final class CompanyLimitRecoveryWatchTests: XCTestCase {

    private var notifications: NotificationCenter!
    private var watcher: SessionID!
    private var target: SessionID!
    private var activities: [SessionID: SessionActivity] = [:]
    private var pause: LimitRecoveryPause?
    private var delivered: [String] = []

    private let dueAt = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        try await super.setUp()
        notifications = NotificationCenter()
        watcher = SessionID()
        target = SessionID()
        activities = [target: .working]
        pause = nil
        delivered = []
    }

    override func tearDown() async throws {
        notifications = nil
        try await super.tearDown()
    }

    private func makeCenter() -> SessionWatchCenter {
        var dependencies = SessionWatchCenter.Dependencies(
            activity: { [weak self] id in self?.activities[id] ?? .dormant },
            runtime: { [weak self] id in .test(activity: self?.activities[id] ?? .dormant) },
            sessionTitle: { _ in "Dependency sweep" },
            deliverNotice: { [weak self] text, _, completion in
                self?.delivered.append(text)
                completion(.sentNow)
            }
        )
        dependencies.limitPause = { [weak self] _ in self?.pause }
        return SessionWatchCenter(center: notifications, dependencies: dependencies)
    }

    private func report(_ activity: SessionActivity) {
        let previous = SessionRuntimeSnapshot.test(activity: activities[target] ?? .dormant)
        activities[target] = activity
        notifications.post(SessionRuntimeDidChange(
            sessionID: target,
            transition: SessionRuntimeTransition(previous: previous, current: .test(activity: activity)),
            cause: nil
        ))
        settle()
    }

    private func settle() {
        let settled = expectation(description: "the run loop advanced")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { settled.fulfill() }
        wait(for: [settled], timeout: 5)
    }

    func testAParkedTargetReadsPausedWithItsLoginAndTime() throws {
        let center = makeCenter()
        center.arm(watcher: watcher, target: target)
        pause = .waits(loginName: "Tern02", until: dueAt)

        report(.idle)

        let notice = try XCTUnwrap(delivered.first)
        XCTAssertEqual(delivered.count, 1)
        XCTAssertTrue(notice.contains("is paused at its usage limit"))
        XCTAssertTrue(notice.contains("Tern02"))
        XCTAssertTrue(notice.contains(LimitRecoveryParentMail.agentTime(dueAt)))
        XCTAssertFalse(notice.contains("finished its turn"))
        XCTAssertFalse(notice.contains("is idle"))
        XCTAssertFalse(center.isWatching(watcher: watcher, target: target))
    }

    func testAWatchHeldWhileRecoveryDecidesIsAnsweredByThePark() throws {
        let center = makeCenter()
        center.arm(watcher: watcher, target: target)
        pause = .recovering

        report(.idle)
        XCTAssertTrue(delivered.isEmpty, "recovery is still deciding: nothing is finished")
        XCTAssertTrue(center.isWatching(watcher: watcher, target: target))

        notifications.post(LimitRecoveryDidPark(sessionID: target, loginName: "Tern02", dueAt: dueAt))
        settle()

        let notice = try XCTUnwrap(delivered.first)
        XCTAssertEqual(delivered.count, 1)
        XCTAssertTrue(notice.contains("is paused at its usage limit. It waits for Tern02 to reset at"))
        XCTAssertFalse(center.isWatching(watcher: watcher, target: target))
    }

    func testAWatchHeldWhileRecoveryDecidesIsAnsweredByAGiveUp() throws {
        let center = makeCenter()
        center.arm(watcher: watcher, target: target)
        pause = .recovering
        report(.idle)

        notifications.post(LimitRecoveryDidGiveUp(sessionID: target, reason: "no login has a fresh reading with room"))
        settle()

        let notice = try XCTUnwrap(delivered.first)
        XCTAssertTrue(notice.contains("stopped at its usage limit"))
        XCTAssertFalse(center.isWatching(watcher: watcher, target: target))
    }

    func testAMovedTargetIsWatchedThroughItsContinuation() throws {
        let center = makeCenter()
        center.arm(watcher: watcher, target: target)
        pause = .recovering
        report(.idle)

        // Moved: no park and no give-up, then the continuation's turn on the new login.
        pause = nil
        report(.working)
        XCTAssertTrue(delivered.isEmpty)
        report(.idle)

        let notice = try XCTUnwrap(delivered.first)
        XCTAssertTrue(notice.contains("finished its turn and is idle"), "the continuation's own end")
    }

    func testArmingOnAPausedTargetSaysWhenItContinues() throws {
        var project = Project(name: "Sweep", folderURL: URL(fileURLWithPath: "/tmp/continuity-watch"))
        let caller = AgentSession(kind: .claude, title: "Lead")
        let child = AgentSession(kind: .claude, title: "Dependency sweep")
        project.sessions = [caller, child]
        let paused = LimitRecoveryPause.waits(loginName: "Tern02", until: dueAt)
        var dependencies = WorkspaceControlPlane.Dependencies(
            session: { id in project.sessions.first { $0.id == id } },
            projectForSession: { _ in project },
            activity: { _ in .idle },
            surface: { _ in .chat },
            deliver: { _, _, done in done(.sentNow) },
            steer: { _, _ in .steered },
            armWatch: { _, _, _ in .armed(awaiting: .turnStarted, expiresAfter: nil) }
        )
        dependencies.allProjects = { [project] }
        dependencies.limitPause = { $0 == child.id ? paused : nil }
        let plane = WorkspaceControlPlane(dependencies: dependencies)

        guard case .armed(let overview, .turnStarted, _) = plane.watch(child.id, from: .agentSession(caller.id)) else {
            return XCTFail("the watch was not armed")
        }
        XCTAssertEqual(overview.limitPause, paused)

        let lead = paused.watchArmLead
        XCTAssertTrue(lead.hasPrefix("It is paused at its usage limit and waits for Tern02 to reset at "))
        XCTAssertTrue(lead.contains(LimitRecoveryParentMail.agentTime(dueAt)))
        XCTAssertTrue(lead.hasSuffix("when it continues"))
        XCTAssertTrue(LimitRecoveryPause.recovering.watchArmLead.hasSuffix("when it continues"))
        XCTAssertTrue(LimitRecoveryPause.waits(loginName: nil, until: dueAt).watchNoticeBody.contains("its login"))
    }
}

// MARK: - moveSessionToAccount's Best

/// `best` is an automatic move, so inside the chat's company it is bounded the way recovery is;
/// a login the caller names keeps the ordinary rules.
@MainActor
final class CompanyLimitRecoveryMoveToolTests: HostedStoreTestCase {

    private typealias F = ContinuityFixture

    private var stateDirectory: URL?
    private var manager: StateManager?

    override func tearDown() async throws {
        manager?.closeDatabase()
        if let stateDirectory { try? FileManager.default.removeItem(at: stateDirectory) }
        try await super.tearDown()
    }

    /// The tool's answer to one move: it names the login the chat was moved to.
    private func moved(to requested: String, companies: [Company]) async throws -> MCPToolResult {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("continuity-move-\(UUID().uuidString)", isDirectory: true)
        stateDirectory = directory
        var project = Project(name: "Tern work", folderURL: URL(fileURLWithPath: "/tmp/continuity-move"))
        let lead = AgentSession(kind: .claude, title: "Lead", accountHandle: F.tern01.handle)
        var target = AgentSession(kind: .claude, title: "Sweep", accountHandle: F.tern01.handle)
        target.permissionMode = .plan
        project.sessions = [lead, target]
        let manager = StateManager(appSupportDirectory: directory)
        self.manager = manager
        XCTAssertTrue(manager.saveProjectsState(ProjectsState(projects: [project])))
        let projects = ProjectStore(stateManager: manager)

        var grants = [ControlGrant(
            actor: .agentSession(lead.id),
            scope: .sessions([target.id]),
            operations: [.moveSessionToAccount],
            maximumPermissionMode: .plan,
            conferredBy: .user(command: "test")
        )]
        for login in [F.tern02, F.tern03, F.solo] {
            var consent = ControlGrant(
                actor: .agentSession(lead.id),
                scope: .sessions([lead.id]),
                operations: [],
                maximumPermissionMode: .plan,
                conferredBy: .user(command: "test")
            )
            consent.delegationAccount = DelegationAccountAccess(provider: .claude, handle: login.handle, expiresAt: nil)
            grants.append(consent)
        }
        let control = WorkspaceControlPlane(dependencies: .init(
            session: { projects.session(withID: $0) },
            projectForSession: { projects.project(forSessionID: $0) },
            activity: { _ in .idle },
            surface: { _ in .chat },
            deliver: { _, _, done in done(.sentNow) },
            steer: { _, _ in .steered },
            armWatch: { _, _, timeout in .armed(awaiting: .turnSettled, expiresAfter: timeout) },
            grants: { _ in grants }
        ))
        let readings = [
            F.tern02: F.usage(used: 0.4, resetsIn: 2 * 3600),
            F.tern03: F.usage(used: 1.0, resetsIn: 3600),
            F.solo: F.usage(used: 0.05, resetsIn: 2 * 3600)
        ]
        let usage = AccountUsageService(observesActivity: false, fetcher: { account in
            guard let reading = readings[account.id] else { throw UsageFetchError.network("no reading") }
            return reading
        })
        let actions = SupervisionActionRegistry()
        actions.register(.init(
            spawn: { _, _, _, _ in .failure(.init("Unused")) },
            spawnSubagent: { _, _, _, _ in .failure(.init("Unused")) },
            resume: { _ in false },
            move: { _, _, _ in .success("Tern01") },
            finish: { _, _ in false }
        ))
        let accounts = [F.tern01, F.tern02, F.tern03, F.solo].map(F.account)
        let service = SupervisionCommandService(
            projects: projects,
            control: control,
            grants: .shared,
            subscriptions: .shared,
            usage: usage,
            transcriptUsage: .shared,
            actions: actions,
            accounts: { _ in accounts },
            companies: { companies },
            refreshPosture: { _, done in done() }
        )
        let arguments = try JSONDecoder().decode(
            MoveSessionToAccountArguments.self,
            from: Data(#"{"session_id":"\#(target.id.uuidString)","account_id":"\#(requested)"}"#.utf8)
        )
        let answered = expectation(description: "the move answered")
        let outcome = MoveOutcome()
        service.moveSessionToAccount(arguments, for: lead.id) { result in
            outcome.result = result
            answered.fulfill()
        }
        await fulfillment(of: [answered], timeout: 5)
        return try XCTUnwrap(outcome.result)
    }

    func testBestStaysInsideTheChatsCompany() async throws {
        let result = try await moved(to: "best", companies: [F.tern()])
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(
            result.text.contains("to Tern02;"),
            "inside Tern, not the roomier login outside it: \(result.text)"
        )
    }

    func testBestReadsEveryLoginWithoutACompany() async throws {
        let result = try await moved(to: "best", companies: [])
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("to Solo-continuity;"), result.text)
    }

    func testANamedLoginIsTheCallersOwnChoice() async throws {
        let result = try await moved(to: F.solo.handle.name, companies: [F.tern()])
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(
            result.text.contains("to Solo-continuity;"),
            "an explicit login is not bounded by the company: \(result.text)"
        )
    }
}

/// Where the move tool's sendable completion leaves its answer for the test to read.
@MainActor
private final class MoveOutcome {
    var result: MCPToolResult?
}

// MARK: - At The Due Time

/// When a company wait comes due with the login it waited for still out, the whole boundary is
/// decided again before the wait is filed again or ends, and the re-arm bound still holds.
final class CompanyLimitRecoveryDueTests: XCTestCase {

    private typealias F = ContinuityFixture

    private let now = Date(timeIntervalSince1970: 1_770_000_000)

    private func reading(_ id: AccountID, used: Double?, resetsIn: TimeInterval?) -> LimitEscapeRanking.Candidate {
        LimitEscapeRanking.Candidate(
            accountID: id,
            usage: AccountUsage(
                windows: [AccountUsage.Window(
                    id: "5h",
                    label: "5h",
                    fraction: used,
                    resetsAt: resetsIn.map { now.addingTimeInterval($0) },
                    windowDuration: UsageDefaults.fiveHourSeconds
                )],
                planLabel: "Max",
                observedAt: now,
                source: .api
            )
        )
    }

    func testTheWholeBoundaryIsDecidedAgain() {
        enum Expected: Equatable {
            case inPlace
            case move(AccountID)
            case wait(AccountID, TimeInterval)
            case end
        }
        struct Case {
            let name: String
            let current: LimitEscapeRanking.Candidate
            let others: [LimitEscapeRanking.Candidate]
            let mayWaitAgain: Bool
            let expected: Expected
        }
        let spentOwn = reading(F.tern01, used: 1.0, resetsIn: 3 * 3600)
        let cases = [
            Case(name: "its own login came back: continue where it is",
                 current: reading(F.tern01, used: 0.1, resetsIn: 3 * 3600),
                 others: [reading(F.tern02, used: 0.2, resetsIn: 3600)],
                 mayWaitAgain: true, expected: .inPlace),
            Case(name: "another login of the company has room now",
                 current: spentOwn,
                 others: [reading(F.tern02, used: 1.0, resetsIn: 1800), reading(F.tern03, used: 0.3, resetsIn: 3600)],
                 mayWaitAgain: true, expected: .move(F.tern03)),
            Case(name: "all still out: the first back, which may be another login now",
                 current: spentOwn,
                 others: [reading(F.tern02, used: 1.0, resetsIn: 1800), reading(F.tern03, used: 1.0, resetsIn: 900)],
                 mayWaitAgain: true, expected: .wait(F.tern03, 900)),
            Case(name: "all still out and the re-arm bound is spent",
                 current: spentOwn,
                 others: [reading(F.tern02, used: 1.0, resetsIn: 1800)],
                 mayWaitAgain: false, expected: .end),
            Case(name: "all out and no reset is known",
                 current: reading(F.tern01, used: 1.0, resetsIn: nil),
                 others: [LimitEscapeRanking.Candidate(accountID: F.tern02, usage: nil)],
                 mayWaitAgain: true, expected: .end)
        ]
        for row in cases {
            let decision = LimitRecoveryWait.redecide(
                current: row.current,
                others: row.others,
                pick: .mostRoom,
                metering: nil,
                mayWaitAgain: row.mayWaitAgain,
                at: now
            )
            let observed: Expected
            switch decision {
            case .continueInPlace: observed = .inPlace
            case .moveTo(let id): observed = .move(id)
            case .waitAgain(let plan): observed = .wait(plan.accountID, plan.resetsAt.timeIntervalSince(now))
            case .end: observed = .end
            }
            XCTAssertEqual(observed, row.expected, row.name)
        }
    }

    func testAWaitFiledAgainCountsTowardsTheBoundAndNamesItsLogin() throws {
        let sessionID = SessionID()
        let wait = ScheduledMessage(
            dueAt: now.addingTimeInterval(3600),
            target: .session(sessionID),
            text: LimitRecoveryDefaults.continuationText,
            anchor: .usageWindowReset(windowID: "5h"),
            purpose: .limitRecovery,
            limitRecoveryRecordID: "refusal-1",
            limitRecoveryAccountID: F.tern02
        )

        let again = wait.rewaited(for: F.tern03, windowID: "7d", until: now.addingTimeInterval(7200))
        XCTAssertEqual(again.id, wait.id, "the same send, filed again")
        XCTAssertEqual(again.limitRecoveryAccountID, F.tern03)
        XCTAssertEqual(again.anchor?.usageWindowID, "7d")
        XCTAssertEqual(again.resetRearmCount, wait.resetRearmCount + 1, "the re-arm bound still holds")
        XCTAssertEqual(again.limitRecoveryRecordID, "refusal-1")
        XCTAssertTrue(again.isOwedLimitRecoveryContinuation)
        XCTAssertNil(wait.rewaited(for: nil, windowID: "5h", until: now).limitRecoveryAccountID, "its own login")

        let inPlace = wait.continuingInPlace(at: now)
        XCTAssertEqual(inPlace.dueAt, now)
        XCTAssertNil(inPlace.limitRecoveryAccountID, "nothing to move to")
        XCTAssertEqual(inPlace.resetRearmCount, wait.resetRearmCount)
        XCTAssertEqual(inPlace.purpose, .limitRecovery)
        XCTAssertFalse(inPlace.isOwedLimitRecoveryContinuation, "no longer a wait for a reset")
    }

    /// A refusal lifting cancels an obsolete wait, but never the continuation being delivered:
    /// that send is the turn that lifted it.
    @MainActor
    func testClearingARefusalLeavesTheContinuationBeingDelivered() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("continuity-claimed-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ScheduledMessageStore(directory: directory, center: NotificationCenter())
        let sessionID = SessionID()
        let wait = try store.add(ScheduledMessage(
            dueAt: Date().addingTimeInterval(3600),
            target: .session(sessionID),
            text: LimitRecoveryDefaults.continuationText,
            anchor: .usageWindowReset(windowID: "5h"),
            purpose: .limitRecovery
        )).get()

        XCTAssertNotNil(store.claim(wait.id))
        XCTAssertTrue(store.isClaimed(wait.id))
        _ = store.cancelLimitRecoveryContinuations(for: sessionID)
        XCTAssertNotNil(store[wait.id], "the send being delivered is not obsolete")

        store.relinquish(wait.id)
        XCTAssertFalse(store.isClaimed(wait.id))
        XCTAssertTrue(store.cancelLimitRecoveryContinuations(for: sessionID))
        XCTAssertNil(store[wait.id])
    }
}

// MARK: - The Hover Card During A Wait

/// While a wait across the company is owed, the hover card's state line names the login and when
/// ("Waits for Tern02 at 18:40"), as the ribbon does.
@MainActor
final class CompanyLimitRecoveryHoverTests: HostedStoreTestCase {

    private typealias F = ContinuityFixture

    private var directory: URL!

    override func setUp() async throws {
        try await super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("continuity-hover-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        try await super.tearDown()
    }

    func testTheStateLineNamesTheLoginAndTheTimeWhileAWaitIsOwed() throws {
        let store = ScheduledMessageStore(directory: directory, center: NotificationCenter())
        let session = AgentSession(kind: .claude, title: "Sweep", accountHandle: F.tern01.handle)
        let dueAt = Date().addingTimeInterval(2 * 3600)
        let wait = try store.add(ScheduledMessage(
            dueAt: dueAt,
            target: .session(session.id),
            text: LimitRecoveryDefaults.continuationText,
            anchor: .usageWindowReset(windowID: "5h"),
            purpose: .limitRecovery,
            limitRecoveryAccountID: F.tern02
        )).get()
        let line = L10n.format("Waits for %@ at %@", F.tern02.handle.name, UsageFormat.glanceMoment(dueAt))

        for activity in [SessionActivity.idle, .limitReached, .dormant] {
            let info = SessionInfoCardView.Info(session: session, activity: activity, scheduled: store)
            XCTAssertEqual(info.stateText, line, "\(activity)")
            XCTAssertEqual(info.stateSymbol, SessionPopoverDefaults.limitWaitSymbol, "\(activity)")
        }
        XCTAssertEqual(
            SessionInfoCardView.Info(session: session, activity: .working, scheduled: store).stateText,
            SessionPopoverDefaults.workingState,
            "a turn under way says so"
        )
        XCTAssertFalse(line.contains("·"))
        XCTAssertFalse(line.contains("—"))

        // A plain wait on its own login keeps the card's own wording.
        XCTAssertTrue(store.replace(wait.id, with: wait.rewaited(for: nil, windowID: "5h", until: dueAt)))
        XCTAssertEqual(
            SessionInfoCardView.Info(session: session, activity: .idle, scheduled: store).stateText,
            SessionPopoverDefaults.runningState
        )
    }
}

/// The card during a wait, drawn light and dark for review.
@MainActor
final class CompanyLimitRecoveryWaitRenderTests: HostedStoreTestCase {

    private typealias F = ContinuityFixture

    private var directory: URL {
        if let override = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ThreadingRenders", isDirectory: true)
    }

    override func tearDown() async throws {
        AppThemePalette.set(.system)
        try await super.tearDown()
    }

    func testRendersTheHoverCardDuringAWait() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        AppThemePalette.set(.system)
        let storeDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("continuity-render-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: storeDirectory) }
        let store = ScheduledMessageStore(directory: storeDirectory, center: NotificationCenter())
        let session = AgentSession(kind: .claude, title: "Nightly dependency sweep", accountHandle: F.tern01.handle)
        _ = try store.add(ScheduledMessage(
            dueAt: Date().addingTimeInterval(2 * 3600),
            target: .session(session.id),
            text: LimitRecoveryDefaults.continuationText,
            anchor: .usageWindowReset(windowID: "5h"),
            purpose: .limitRecovery,
            limitRecoveryAccountID: F.tern02
        )).get()
        let state = SessionInfoCardView.Info(session: session, activity: .idle, scheduled: store)

        var written = 0
        for (variant, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let appearance = NSAppearance(named: name)
            let card = SessionInfoCardView(info: SessionInfoCardView.Info(
                title: "Nightly dependency sweep",
                agentLine: "Claude on Tern01",
                agentIcon: nil,
                handoffLine: nil,
                roleLine: nil,
                path: "~/work/tern-api",
                branch: "main",
                worktree: nil,
                elsewhere: nil,
                soundLine: nil,
                conductLine: nil,
                executionHost: nil,
                stateText: state.stateText,
                stateSymbol: state.stateSymbol,
                dormancyReason: nil,
                switchLine: nil
            ))
            let host = hosted(card, width: SessionPopoverDefaults.width, appearance: appearance)
            XCTAssertTrue(
                descendants(of: card).compactMap { $0 as? NSTextField }.contains { $0.stringValue == state.stateText },
                "the card states the wait"
            )
            XCTAssertGreaterThan(host.bounds.height, 0)
            try write(host, appearance: appearance, name: "company-recovery-hover-wait-\(variant).png")
            written += 1
        }

        XCTAssertEqual(written, 2)
        print("Rendered the hover card during a wait to \(directory.path)")
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { descendants(of: $0) }
    }

    /// A host standing in for the popover: its width stated, its height what the card asks for.
    private func hosted(_ content: NSView, width: CGFloat, appearance: NSAppearance?) -> NSView {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 200))
        host.appearance = appearance
        host.applySurface(fill: Design.Surface.ground, radius: .fixed(0), pattern: .backdrop)
        content.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            content.topAnchor.constraint(equalTo: host.topAnchor)
        ])
        AppThemeRefresh.repaint(host)
        host.layoutSubtreeIfNeeded()
        host.setFrameSize(NSSize(width: width, height: ceil(content.fittingSize.height)))
        host.layoutSubtreeIfNeeded()
        return host
    }

    private func write(_ host: NSView, appearance: NSAppearance?, name: String) throws {
        var data: Data?
        let draw = {
            guard let representation = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: representation)
            data = representation.representation(using: .png, properties: [:])
        }
        if let appearance { appearance.performAsCurrentDrawingAppearance(draw) } else { draw() }
        let payload = try XCTUnwrap(data, "\(name) drew nothing")
        try payload.write(to: directory.appendingPathComponent(name))
    }
}

// MARK: - A Relaunch And The Copied Refusal

/// A move copies the refused login's 429 into the destination's transcript. The acknowledgement
/// that it is history lived only in memory, so a relaunch read it again as the new login's own
/// refusal; it is now kept on the session, bounded, and handed back before anything reads.
@MainActor
final class CompanyLimitRecoveryAcknowledgementTests: XCTestCase {

    private enum Transcript {
        static let conversation = "6a1e0c55-4f7e-4e1b-9d7a-0d7a4c2e9b11"
        static let slug = "-Users-nova-work-tern"
        static let copiedRefusalID = "copied-refusal"

        static let refused = [
            #"{"type":"user","uuid":"prompt-1","message":{"role":"user","content":"Sweep the dependencies"}}"#,
            #"{"type":"assistant","uuid":"copied-refusal","isApiErrorMessage":true,"error":"rate_limit","apiErrorStatus":429,"message":{"model":"<synthetic>","role":"assistant","content":[{"type":"text","text":"You've hit your session limit · resets 6pm"}]}}"#,
            #"{"type":"system","subtype":"turn_duration","durationMs":640}"#
        ]

        static let resumeMetadata = [
            #"{"type":"last-prompt","lastPrompt":"continue","sessionId":"\#(conversation)"}"#
        ]
    }

    private var root: URL!
    private var manager: StateManager?

    override func setUp() async throws {
        try await super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("continuity-ack-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        ClaudeTranscriptUsageLimit.forgetAll()
    }

    override func tearDown() async throws {
        ClaudeTranscriptUsageLimit.forgetAll()
        manager?.closeDatabase()
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    private func transcript(account: String) -> URL {
        root.appendingPathComponent(account, isDirectory: true)
            .appendingPathComponent("projects", isDirectory: true)
            .appendingPathComponent(Transcript.slug, isDirectory: true)
            .appendingPathComponent("\(Transcript.conversation).jsonl")
    }

    func testAnAppRelaunchKeepsTheCopiedRefusalHistory() async throws {
        let source = transcript(account: "claude-tern01")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (Transcript.refused.joined(separator: "\n") + "\n").write(to: source, atomically: true, encoding: .utf8)
        let destination = transcript(account: "claude-tern02")

        let copiedByteCount = try await TranscriptMigrationWorker.shared.install(
            source: source,
            destination: destination,
            includesSubagents: true,
            journalURL: root.appendingPathComponent("recovery.json")
        ) { true }
        let acknowledged = await ObservedUsageLimit.transcriptWasMigrated(
            for: .claude,
            to: destination,
            copiedByteCount: copiedByteCount
        )
        let copied = try XCTUnwrap(acknowledged, "the move acknowledged the refusal it copied")
        XCTAssertEqual(copied, CopiedRefusalRecord(conversation: Transcript.conversation, recordID: Transcript.copiedRefusalID))
        let handle = try FileHandle(forWritingTo: destination)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((Transcript.resumeMetadata.joined(separator: "\n") + "\n").utf8))
        try handle.close()
        XCTAssertNil(ClaudeTranscriptUsageLimit.standingObservation(at: destination))

        // The app quits and starts again: what was acknowledged in memory is gone.
        ClaudeTranscriptUsageLimit.forgetAll()
        XCTAssertEqual(
            ClaudeTranscriptUsageLimit.standingObservation(at: destination)?.stop.recordID,
            Transcript.copiedRefusalID,
            "the finding: without the session's record, the copy reads as the new login's refusal"
        )

        // What the session's record hands back before the transcript is read.
        var session = AgentSession(kind: .claude, title: "Sweep", accountHandle: .named("tern02"))
        session.copiedRefusals = [copied]
        ObservedUsageLimit.rememberCopiedRefusals(of: session)
        XCTAssertNil(ClaudeTranscriptUsageLimit.standingObservation(at: destination))

        let announced = expectation(description: "a refusal is announced after the relaunch")
        announced.isInverted = true
        ClaudeTranscriptUsageLimit.revalidateObservation(at: destination) { observation in
            XCTFail("announced \(observation?.stop.recordID ?? "nil") after the relaunch")
            announced.fulfill()
        }
        await fulfillment(of: [announced], timeout: 1)
    }

    func testTheAcknowledgementIsKeptOnTheSessionBoundedAndSurvivesARelaunch() throws {
        let directory = root.appendingPathComponent("state", isDirectory: true)
        var project = Project(name: "Tern work", folderURL: URL(fileURLWithPath: "/tmp/continuity-ack"))
        let session = AgentSession(kind: .claude, title: "Sweep", accountHandle: .named("tern02"))
        project.sessions = [session]
        let manager = StateManager(appSupportDirectory: directory)
        self.manager = manager
        XCTAssertTrue(manager.saveProjectsState(ProjectsState(projects: [project])))
        let store = ProjectStore(stateManager: manager)

        let total = CopiedRefusalRecordDefaults.memory + 2
        for index in 0..<total {
            XCTAssertEqual(
                store.rememberCopiedRefusal(
                    CopiedRefusalRecord(conversation: Transcript.conversation, recordID: "refusal-\(index)"),
                    forSessionID: session.id
                ),
                .applied
            )
        }
        let kept = (total - CopiedRefusalRecordDefaults.memory..<total).map { "refusal-\($0)" }
        XCTAssertEqual(store.session(withID: session.id)?.copiedRefusals.map(\.recordID), kept)
        XCTAssertEqual(
            store.rememberCopiedRefusal(
                CopiedRefusalRecord(conversation: Transcript.conversation, recordID: "refusal-\(total - 1)"),
                forSessionID: session.id
            ),
            .unchanged,
            "the newest one again changes nothing"
        )

        manager.closeDatabase()
        let reopened = StateManager(appSupportDirectory: directory)
        self.manager = reopened
        XCTAssertEqual(
            ProjectStore(stateManager: reopened).session(withID: session.id)?.copiedRefusals.map(\.recordID),
            kept,
            "the record survives the relaunch the memory did not"
        )
    }

    func testAStoredRecordIsBoundedOnTheWayBackIn() throws {
        let long = String(repeating: "r", count: CopiedRefusalRecordDefaults.maximumFieldLength * 2)
        let record = CopiedRefusalRecord(conversation: long, recordID: long)
        XCTAssertEqual(record.conversation.count, CopiedRefusalRecordDefaults.maximumFieldLength)
        XCTAssertEqual(record.recordID.count, CopiedRefusalRecordDefaults.maximumFieldLength)

        var session = AgentSession(kind: .claude, title: "Sweep", accountHandle: .named("tern02"))
        let encodedEmpty = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(session)) as? [String: Any]
        )
        XCTAssertNil(encodedEmpty["copiedRefusals"], "nothing written for a chat no move touched")

        session.copiedRefusals = (0..<CopiedRefusalRecordDefaults.memory).map {
            CopiedRefusalRecord(conversation: "c", recordID: "r\($0)")
        }
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(session)) as? [String: Any]
        )
        var stored = try XCTUnwrap(object["copiedRefusals"] as? [[String: Any]])
        stored.insert(["conversation": long, "recordID": "oldest"], at: 0)
        stored.append(["conversation": long, "recordID": long])
        object["copiedRefusals"] = stored
        let decoded = try JSONDecoder().decode(
            AgentSession.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        XCTAssertEqual(decoded.copiedRefusals.count, CopiedRefusalRecordDefaults.memory)
        XCTAssertFalse(decoded.copiedRefusals.contains { $0.recordID == "oldest" }, "the oldest dropped")
        XCTAssertEqual(decoded.copiedRefusals.last?.recordID.count, CopiedRefusalRecordDefaults.maximumFieldLength)

        object["copiedRefusals"] = "not a list"
        let unreadable = try JSONDecoder().decode(
            AgentSession.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        XCTAssertTrue(unreadable.copiedRefusals.isEmpty, "an unreadable list costs only itself")
    }
}
