import XCTest
@testable import Threading

final class ProviderArchiveSyncTests: XCTestCase {

    // MARK: - Reconciliation

    func testFirstReconciliationPreservesArchiveIntentFromEitherSide() {
        XCTAssertEqual(
            ProviderArchiveReconciliationPlan.make(
                local: false,
                provider: false,
                lastSynchronized: nil
            ),
            ProviderArchiveReconciliationPlan(providerTarget: nil, synchronizedState: false)
        )
        XCTAssertEqual(
            ProviderArchiveReconciliationPlan.make(
                local: true,
                provider: false,
                lastSynchronized: nil
            ),
            ProviderArchiveReconciliationPlan(providerTarget: true, synchronizedState: true)
        )
        XCTAssertEqual(
            ProviderArchiveReconciliationPlan.make(
                local: false,
                provider: true,
                lastSynchronized: nil
            ),
            ProviderArchiveReconciliationPlan(providerTarget: nil, synchronizedState: true)
        )
        XCTAssertEqual(
            ProviderArchiveReconciliationPlan.make(
                local: true,
                provider: true,
                lastSynchronized: nil
            ),
            ProviderArchiveReconciliationPlan(providerTarget: nil, synchronizedState: true)
        )
    }

    func testExternalProviderChangeIsMirroredLocally() {
        XCTAssertEqual(
            ProviderArchiveReconciliationPlan.make(
                local: false,
                provider: true,
                lastSynchronized: false
            ),
            ProviderArchiveReconciliationPlan(providerTarget: nil, synchronizedState: true)
        )
        XCTAssertEqual(
            ProviderArchiveReconciliationPlan.make(
                local: true,
                provider: false,
                lastSynchronized: true
            ),
            ProviderArchiveReconciliationPlan(providerTarget: nil, synchronizedState: false)
        )
    }

    func testLocalChangeIsPushedToProvider() {
        XCTAssertEqual(
            ProviderArchiveReconciliationPlan.make(
                local: true,
                provider: false,
                lastSynchronized: false
            ),
            ProviderArchiveReconciliationPlan(providerTarget: true, synchronizedState: true)
        )
        XCTAssertEqual(
            ProviderArchiveReconciliationPlan.make(
                local: false,
                provider: true,
                lastSynchronized: true
            ),
            ProviderArchiveReconciliationPlan(providerTarget: false, synchronizedState: false)
        )
    }

    // MARK: - Provider Store

    func testSnapshotDistinguishesActiveArchivedAbsentAndAmbiguousRollouts() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let activeID = TranscriptID("019fd131-6e9a-7b02-90f2-c291334e6d83")
        let archivedID = TranscriptID("019f8e9e-5101-7033-922d-916884a443a7")
        let absentID = TranscriptID("019faf76-e5c4-7331-9832-fb6654e397cc")
        let ambiguousID = TranscriptID("019f99c1-98d4-7251-81d4-2ac20e834d30")

        let active = root.appendingPathComponent("sessions/2026/08/08", isDirectory: true)
        let archived = root.appendingPathComponent("archived_sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: active, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: archived, withIntermediateDirectories: true)

        try Data().write(to: rollout(in: active, id: activeID))
        try Data().write(to: rollout(in: archived, id: archivedID))
        try Data().write(to: rollout(in: active, id: ambiguousID))
        try Data().write(to: rollout(in: archived, id: ambiguousID))

        let account = AgentAccount(
            provider: .codex,
            handle: .standard,
            configPath: root.path
        )
        let snapshot = try XCTUnwrap(ProviderArchiveSnapshot.read(
            account: account,
            sessionIDs: [activeID, archivedID, absentID, ambiguousID]
        ))

        XCTAssertEqual(snapshot[activeID], .active)
        XCTAssertEqual(snapshot[archivedID], .archived)
        XCTAssertEqual(snapshot[absentID], .absent)
        XCTAssertEqual(snapshot[ambiguousID], .ambiguous)
    }

    // MARK: - Persistence and Routing

    func testLastAgreementSurvivesSessionCoding() throws {
        var session = AgentSession(kind: .codex, title: "Retained")
        session.synchronizeArchiveState(true)

        let data = try JSONEncoder().encode(session)
        let decoded = try JSONDecoder().decode(AgentSession.self, from: data)

        XCTAssertTrue(decoded.isArchived)
        XCTAssertEqual(decoded.lastSynchronizedArchiveState, true)
    }

    @MainActor
    func testArchiveCommandUsesTheSessionsAccountRoute() {
        let transcriptID = TranscriptID("019fd131-6e9a-7b02-90f2-c291334e6d83")
        let session = AgentSession(kind: .codex, title: "Routed")
        let account = AgentAccount(
            provider: .codex,
            handle: .named("work"),
            configPath: "/tmp/codex work"
        )

        let command = ProviderArchiveCommand.make(
            archives: true,
            session: session,
            transcriptID: transcriptID,
            account: account
        )

        XCTAssertEqual(
            command.source,
            "'env' 'CODEX_HOME=/tmp/codex work' 'codex' 'archive' '\(transcriptID.rawValue)'"
        )
    }

    @MainActor
    func testDefaultAccountExplicitlyClearsAnInheritedHome() {
        let transcriptID = TranscriptID("019fd131-6e9a-7b02-90f2-c291334e6d83")
        let session = AgentSession(kind: .codex, title: "Default")
        let account = AgentAccount(
            provider: .codex,
            handle: .standard,
            configPath: "/Users/example/.codex"
        )

        let command = ProviderArchiveCommand.make(
            archives: false,
            session: session,
            transcriptID: transcriptID,
            account: account
        )

        XCTAssertEqual(
            command.source,
            "'env' '-u' 'CODEX_HOME' 'codex' 'unarchive' '\(transcriptID.rawValue)'"
        )
    }

    /// A local-only archive used to report success after `ProjectStore.save()` had restored the
    /// standing snapshot. Recovery mode makes that refusal deterministic without damaging a
    /// database, and the synchronizer must neither hide the session nor claim that it did.
    @MainActor
    func testKnownPersistenceRefusalStopsBeforeArchiveSideEffectsAndIsReported() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("provider-archive-refusal-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let manager = StateManager(appSupportDirectory: directory)
        let seed = ProjectStore(stateManager: manager, refusesWrites: false)
        let project = try XCTUnwrap(seed.addProject(folderURL: directory))
        let session = try XCTUnwrap(seed.addSession(to: project.id, kind: .claude))

        let recovery = ProjectStore(stateManager: manager, refusesWrites: true)
        let synchronizer = ProviderArchiveSync(store: recovery)
        var received: Result<Void, ProviderArchiveFailure>?
        synchronizer.setArchived(true, for: session.id) { received = $0 }

        guard case .failure(let failure) = try XCTUnwrap(received) else {
            return XCTFail("a refused write was acknowledged as a successful archive")
        }
        XCTAssertEqual(failure, .persistenceUnavailable(processStopped: false))
        XCTAssertFalse(try XCTUnwrap(recovery.session(withID: session.id)).isArchived)
    }

    @MainActor
    func testAMissingArchiveTargetIsNotAcknowledgedAsSuccess() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("provider-archive-missing-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let synchronizer = ProviderArchiveSync(store: ProjectStore(
            stateManager: StateManager(appSupportDirectory: directory),
            refusesWrites: false
        ))
        var received: Result<Void, ProviderArchiveFailure>?
        synchronizer.setArchived(true, for: SessionID()) { received = $0 }

        guard case .failure(let failure) = try XCTUnwrap(received) else {
            return XCTFail("a missing session was acknowledged as a successful archive")
        }
        XCTAssertEqual(failure, .sessionNotFound)
    }

    /// Local-only agents can be daemon-owned too. There is no provider transaction to protect, so
    /// the durable row is acknowledged while the shared process stopper finishes in the background.
    @MainActor
    func testLocalOnlyArchiveAcknowledgesDurableStateWhileProcessStopContinues() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("local-archive-stop-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = ProjectStore(
            stateManager: StateManager(appSupportDirectory: directory),
            refusesWrites: false
        )
        let project = try XCTUnwrap(store.addProject(folderURL: directory))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        var stoppedSessionID: SessionID?
        var releaseStop: (@MainActor @Sendable () -> Void)?
        let synchronizer = ProviderArchiveSync(
            store: store,
            processStopper: { sessionID, completion in
                stoppedSessionID = sessionID
                releaseStop = completion
            }
        )
        var received: [Result<Void, ProviderArchiveFailure>] = []

        synchronizer.setArchived(true, for: session.id) { received.append($0) }

        XCTAssertEqual(stoppedSessionID, session.id)
        XCTAssertTrue(try XCTUnwrap(store.session(withID: session.id)).isArchived)
        guard case .success = try XCTUnwrap(received.first) else {
            return XCTFail("the durable local archive was not acknowledged immediately")
        }
        XCTAssertEqual(received.count, 1)

        try XCTUnwrap(releaseStop)()
        XCTAssertEqual(received.count, 1, "finishing the background stop must not complete twice")
    }

    // MARK: - A Conversation the Provider No Longer Holds

    /// A disk cleanup deleted every Codex rollout older than 30 days, and each of those chats
    /// then refused to archive: Codex moves the rollout file, so with none in either store it can
    /// only answer "failed to archive session". Codex is still asked first; its refusal of a
    /// conversation it holds nothing of leaves the filing to Threading.
    @MainActor
    func testArchiveFilesLocallyWhenCodexHoldsNoRolloutOfTheConversation() async throws {
        let fixture = try CodexArchiveFixture()
        defer { fixture.remove() }

        let result = try await setArchived(true, through: fixture)

        guard case .success = result else {
            return XCTFail("a conversation Codex no longer holds could not be archived: \(result)")
        }
        XCTAssertEqual(fixture.commands.map(\.archives), [true], "Codex is asked before Threading files alone")
        let session = try XCTUnwrap(fixture.store.session(withID: fixture.sessionID))
        XCTAssertTrue(session.isArchived)
        XCTAssertNil(session.lastSynchronizedArchiveState, "Codex never agreed to this filing")
        XCTAssertEqual(fixture.announcements, [true])
    }

    /// Restore crosses the same gap. The last agreement keeps saying both sides had it archived,
    /// so a rollout that ever reappears there is carried back out by reconciliation.
    @MainActor
    func testRestoreFilesLocallyWhenCodexHoldsNoRolloutOfTheConversation() async throws {
        let fixture = try CodexArchiveFixture(archived: true)
        defer { fixture.remove() }

        let result = try await setArchived(false, through: fixture)

        guard case .success = result else {
            return XCTFail("a conversation Codex no longer holds could not be restored: \(result)")
        }
        XCTAssertEqual(fixture.commands.map(\.archives), [false])
        let session = try XCTUnwrap(fixture.store.session(withID: fixture.sessionID))
        XCTAssertFalse(session.isArchived)
        XCTAssertEqual(session.lastSynchronizedArchiveState, true)
        XCTAssertEqual(fixture.announcements, [false])
    }

    /// Only a conversation Codex demonstrably holds nothing of is filed without it. While its
    /// rollout exists, or the stores cannot be read, Codex's refusal stands and the row stays.
    @MainActor
    func testCodexRefusalStandsWhileItsRolloutExistsOrCannotBeRead() async throws {
        for rollout in [CodexArchiveFixture.Rollout.active, .unreadable] {
            let fixture = try CodexArchiveFixture(rollout: rollout)
            defer { fixture.remove() }

            let result = try await setArchived(true, through: fixture)

            guard case .failure(let failure) = result else {
                XCTFail("a Codex refusal was acknowledged as an archive (\(rollout))")
                continue
            }
            XCTAssertEqual(failure, .commandRejected(
                provider: AgentKind.codex.displayName,
                archives: true,
                detail: CodexArchiveFixture.refusal
            ))
            XCTAssertEqual(fixture.commands.count, 1)
            XCTAssertFalse(try XCTUnwrap(fixture.store.session(withID: fixture.sessionID)).isArchived)
            XCTAssertEqual(fixture.announcements, [])
        }
    }

    @MainActor
    private func setArchived(
        _ archived: Bool,
        through fixture: CodexArchiveFixture
    ) async throws -> Result<Void, ProviderArchiveFailure> {
        let answered = expectation(description: "the synchronizer answers")
        var received: Result<Void, ProviderArchiveFailure>?
        fixture.synchronizer.setArchived(archived, for: fixture.sessionID) {
            received = $0
            answered.fulfill()
        }
        await fulfillment(of: [answered], timeout: 5)
        return try XCTUnwrap(received)
    }

    private func rollout(in directory: URL, id: TranscriptID) -> URL {
        directory.appendingPathComponent("rollout-2026-08-08T00-00-00-\(id.rawValue).jsonl")
    }
}

/// A Codex session with a store and an account home of its own. Its provider command refuses the
/// way `codex archive` does for a conversation it cannot find, and records that it was asked.
@MainActor
private final class CodexArchiveFixture {
    enum Rollout {
        case absent
        case active
        /// A file where the active store's directory belongs, so nothing can be said about it.
        case unreadable
    }

    static let refusal = "Error: failed to archive session"

    let store: ProjectStore
    let sessionID: SessionID
    let synchronizer: ProviderArchiveSync
    private let directory: URL
    private let log: CommandLog
    private let receipt: ArchiveReceipt
    private let observations: AppEventObservations

    var commands: [ProviderArchiveCommand] { log.commands }
    var announcements: [Bool] { receipt.values }

    init(rollout: Rollout = .absent, archived: Bool = false) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("provider-archive-absent-\(UUID().uuidString)", isDirectory: true)
        let home = directory.appendingPathComponent("codex-home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let transcriptID = TranscriptID("019fd131-6e9a-7b02-90f2-c291334e6d83")
        switch rollout {
        case .absent:
            break
        case .active:
            let day = home.appendingPathComponent("sessions/2026/08/08", isDirectory: true)
            try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
            try Data().write(to: day.appendingPathComponent(
                "rollout-2026-08-08T00-00-00-\(transcriptID.rawValue).jsonl"
            ))
        case .unreadable:
            try Data().write(to: home.appendingPathComponent("sessions"))
        }

        let store = ProjectStore(
            stateManager: StateManager(appSupportDirectory: directory),
            refusesWrites: false
        )
        let project = try XCTUnwrap(store.addProject(folderURL: directory))
        let sessionID = try XCTUnwrap(store.addSession(to: project.id, kind: .codex)).id
        XCTAssertTrue(store.update(sessionID: sessionID) {
            $0.resumeState = .resumable(transcriptID)
            if archived { $0.synchronizeArchiveState(true) }
        }.succeeded)

        let log = CommandLog()
        let receipt = ArchiveReceipt()
        let center = NotificationCenter()
        let observations = AppEventObservations(center: center)
        observations.observe(SessionArchivedStateDidChange.self) { receipt.values.append($0.isArchived) }

        self.store = store
        self.sessionID = sessionID
        self.directory = directory
        self.log = log
        self.receipt = receipt
        self.observations = observations
        self.synchronizer = ProviderArchiveSync(
            store: store,
            center: center,
            processStopper: { _, completion in completion() },
            accountResolver: { kind, handle in
                AgentAccount(provider: kind, handle: handle, configPath: home.path)
            },
            commandRunner: { command, completion in
                log.commands.append(command)
                completion(.failure(.commandRejected(
                    provider: command.providerName,
                    archives: command.archives,
                    detail: CodexArchiveFixture.refusal
                )))
            }
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
private final class CommandLog {
    var commands: [ProviderArchiveCommand] = []
}

@MainActor
private final class ArchiveReceipt {
    var values: [Bool] = []
}
