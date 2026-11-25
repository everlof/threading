import Foundation
import XCTest
@testable import Threading

/// The reconciliation of what an agent reports about its working directory against the checkout
/// that owns its chat.
///
/// The resolver is injected throughout, which is the point of these tests as much as the
/// classification is: they assert how many times it is consulted, because the production
/// resolver is `git rev-parse` and these reports arrive on every turn boundary and every
/// brokered tool call of every running session.
@MainActor
final class SessionExecutionLocusTests: XCTestCase {

    private var root: URL!
    private var state: StateManager!
    private var store: ProjectStore!
    private var project: Project!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SessionExecutionLocusTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        state = StateManager(appSupportDirectory: root.appendingPathComponent("state"))
        store = ProjectStore(stateManager: state)
        let checkout = root.appendingPathComponent("main")
        try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
        project = try XCTUnwrap(store.addProject(folderURL: checkout))
    }

    override func tearDown() {
        state?.closeDatabase()
        if let root { try? FileManager.default.removeItem(at: root) }
        super.tearDown()
    }

    // MARK: - The reported directory

    /// Both hook-capable runtimes report where they are working, on every event.
    ///
    /// Measured rather than assumed. Claude CLI 2.1.251 builds its payload as
    /// `session_id / transcript_path / cwd`; Codex 0.151.0 was captured through Threading's own
    /// installed hook, and `sessionStarted`, `turnStarted` and `turnFinished` each arrived
    /// carrying `cwd`. Threading read the other two keys out of that dictionary for a long time
    /// while stepping over this one, which is why a chat could work in a sibling worktree for
    /// hours with every surface still naming the checkout it launched from.
    func testEveryEventCarriesTheReportedWorkingDirectory() throws {
        for event in HookLifecycleEvent.allCases {
            let report = try XCTUnwrap(HookLifecycleReport(
                sessionID: SessionID(),
                event: event,
                payload: ["cwd": "/Users/someone/repo/app/.git-worktrees/feature"]
            ))

            XCTAssertEqual(
                report.workingDirectory,
                "/Users/someone/repo/app/.git-worktrees/feature",
                "\(event.rawValue) dropped the directory it was carrying"
            )
        }
    }

    /// Absent and empty are the same fact — the report named no directory — and both must read
    /// as *unknown*. A runtime with no lifecycle hooks and a user who has switched reporting off
    /// both land here, and neither is evidence that a chat has come back to its own checkout.
    func testAPayloadNamingNoDirectoryReportsNone() throws {
        for payload in [[:], ["cwd": ""]] as [[String: Any]] {
            let report = try XCTUnwrap(HookLifecycleReport(
                sessionID: SessionID(),
                event: .turnFinished,
                payload: payload
            ))

            XCTAssertNil(report.workingDirectory)
        }
    }

    // MARK: - Classification

    func testWorkingInsideTheOwnedCheckoutIsNotDrift() throws {
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        let tracker = makeTracker()

        tracker.observe(report(session.id, cwd: ownedPath + "/deep/inside"))

        try waitForClassification(of: session.id, in: tracker)
        XCTAssertEqual(tracker.drift(forSessionID: session.id), .none)
    }

    /// A reported directory is routinely several levels *inside* a checkout, and the move that
    /// follows must be asked for at the root — `validate` refuses anything else. This is the
    /// case the real defect was found in: the drifting chats reported paths like
    /// `…/worktrees/x/iOS/App/Source/Coordinators`, never the worktree root.
    func testASubdirectoryOfASiblingResolvesToThatSiblingsRoot() throws {
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        let sibling = siblingCheckout()
        let tracker = makeTracker(resolving: [ownedPath: ownedCheckout, sibling.root: sibling])

        tracker.observe(report(session.id, cwd: sibling.root + "/iOS/App/Source"))

        try waitForClassification(of: session.id, in: tracker)
        guard case .siblingCheckout(let observed) = tracker.drift(forSessionID: session.id) else {
            return XCTFail("expected a sibling checkout, got \(tracker.drift(forSessionID: session.id))")
        }
        XCTAssertEqual(observed.root, sibling.root)
        XCTAssertEqual(observed.branch, "feature/elsewhere")
    }

    func testAnotherRepositoryIsUnrelatedRatherThanASibling() throws {
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        let foreign = ObservedCheckout(
            root: "/elsewhere/other",
            worktreeIdentity: "/elsewhere/other/.git",
            repositoryIdentity: "/elsewhere/other/.git",
            branch: "main",
            displayName: "other"
        )
        let tracker = makeTracker(resolving: [ownedPath: ownedCheckout, foreign.root: foreign])

        tracker.observe(report(session.id, cwd: foreign.root))

        try waitForClassification(of: session.id, in: tracker)
        XCTAssertEqual(
            tracker.drift(forSessionID: session.id),
            .unrelated(path: foreign.root)
        )
    }

    func testADirectoryOutsideAnyRepositoryIsUnrelated() throws {
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        let tracker = makeTracker(resolving: [ownedPath: ownedCheckout])

        tracker.observe(report(session.id, cwd: "/tmp/scratch"))

        try waitForClassification(of: session.id, in: tracker)
        XCTAssertEqual(tracker.drift(forSessionID: session.id), .unrelated(path: "/tmp/scratch"))
    }

    /// A terminal runtime need not implement lifecycle cwd hooks for the host to see the real
    /// child process it spawned. This is the raw-Git safety net: the model can create and use an
    /// ordinary worktree without knowing any Threading-specific command.
    func testAChildProcessWorkingInASiblingCheckoutIsDriftWithoutLifecycleCapability() throws {
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .grok))
        let sibling = siblingCheckout()
        let tracker = makeTracker(resolving: [ownedPath: ownedCheckout, sibling.root: sibling])

        tracker.observeProcessWorkingDirectories(
            [ownedPath, sibling.root + "/Sources/Feature"],
            sessionID: session.id
        )

        try waitForClassification(of: session.id, in: tracker)
        XCTAssertEqual(tracker.drift(forSessionID: session.id), .siblingCheckout(sibling))

        // A later tool back in the owned checkout is equally concrete process evidence. It must
        // retire the old marker, especially under Always Ask where the user may leave the move
        // offer unanswered while the agent comes home on its own.
        tracker.observeProcessWorkingDirectories([ownedPath], sessionID: session.id)
        XCTAssertEqual(tracker.drift(forSessionID: session.id), .none)
    }

    func testPendingMoveKeepsTransientRootProcessReadingsFromErasingItsDrift() throws {
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .grok))
        let sibling = siblingCheckout()
        let tracker = makeTracker(resolving: [ownedPath: ownedCheckout, sibling.root: sibling])

        tracker.observeProcessWorkingDirectories(
            [ownedPath, sibling.root + "/Sources/Feature"],
            sessionID: session.id
        )
        try waitForClassification(of: session.id, in: tracker)
        XCTAssertEqual(tracker.drift(forSessionID: session.id), .siblingCheckout(sibling))

        XCTAssertTrue(store.setPendingCheckoutMove(PendingCheckoutMove(
            checkoutPath: sibling.root,
            repositoryIdentity: sibling.repositoryIdentity,
            worktreeIdentity: sibling.worktreeIdentity,
            authorityBasis: .explicitUserRequest,
            reason: "the user asked",
            requestedAt: Date()
        ), forSessionID: session.id))

        tracker.observeProcessWorkingDirectories([ownedPath], sessionID: session.id)
        XCTAssertEqual(
            tracker.drift(forSessionID: session.id),
            .siblingCheckout(sibling),
            "the launch process between tool calls must not revoke a durable pending move"
        )
    }

    /// Two sibling checkouts active under one agent root are real evidence but not a unique
    /// destination. Picking whichever process happened to be sampled first would move the chat
    /// nondeterministically, so the observer leaves ownership alone.
    func testChildProcessObservationRequiresOneUnambiguousSibling() throws {
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        let first = siblingCheckout()
        let secondRoot = root.appendingPathComponent("second-sibling").path
        let second = ObservedCheckout(
            root: secondRoot,
            worktreeIdentity: ownedPath + "/.git/worktrees/second-sibling",
            repositoryIdentity: ownedPath + "/.git",
            branch: "feature/second",
            displayName: "second-sibling"
        )
        let tracker = makeTracker(resolving: [
            ownedPath: ownedCheckout,
            first.root: first,
            second.root: second
        ])

        tracker.observeProcessWorkingDirectories(
            [first.root + "/one", second.root + "/two"],
            sessionID: session.id
        )

        try waitForClassification(of: session.id, in: tracker)
        XCTAssertEqual(tracker.drift(forSessionID: session.id), .none)
    }

    /// The process-table half has a fixed retained bound even when a build fans out. Newest
    /// children win, and walking nested parentage neither loses grandchildren nor loops on a
    /// malformed cycle.
    func testProcessSnapshotKeepsOnlyTheNewestBoundedDescendants() {
        let rootPID: pid_t = 100
        var table: [pid_t: ProcessSummary] = [:]
        for offset in 1...40 {
            let pid = rootPID + pid_t(offset)
            table[pid] = process(pid: pid, parent: rootPID, order: UInt64(offset))
        }
        table[500] = process(pid: 500, parent: 140, order: 50)
        table[rootPID] = process(pid: rootPID, parent: 601, order: 0)
        table[601] = process(pid: 601, parent: rootPID, order: 1)

        let candidates = SessionExecutionProcessSnapshot(table: table)
            .candidateProcessIDs(below: rootPID, limit: 4)

        XCTAssertEqual(candidates, [500, 140, 139, 138])
    }

    /// A job an agent left running in a sibling checkout stays evidence while it lives, however
    /// many newer processes the agent's polling loops start in its own checkout. The newest
    /// window alone lost the job and found it again every few seconds, and the tracker announced
    /// each return as fresh drift with a fresh Move Chat band.
    func testALongRunningJobInASiblingStaysEvidenceUntilItExits() {
        let rootPID: pid_t = 100
        let owned = "/repo/main"
        let sibling = "/repo/sibling"
        var table: [pid_t: ProcessSummary] = [rootPID: process(pid: rootPID, parent: 1, order: 0)]
        var cwd: [pid_t: String] = [rootPID: owned]
        func add(_ pid: pid_t, parent: pid_t, order: UInt64, in path: String) {
            table[pid] = process(pid: pid, parent: parent, order: order)
            cwd[pid] = path
        }
        // The job: a shell that `cd`'d into the sibling, its interpreter, and the leaf it runs
        // right now in a subdirectory. Ten polling loops sleep in the agent's own checkout.
        add(200, parent: rootPID, order: 1, in: sibling)
        add(201, parent: 200, order: 2, in: sibling)
        add(202, parent: 201, order: 40, in: sibling + "/output")
        for loop in pid_t(0)..<10 {
            add(300 + loop, parent: rootPID, order: 3 + UInt64(loop), in: owned)
            add(400 + loop, parent: 300 + loop, order: 20 + UInt64(loop), in: owned)
        }

        var reads = 0
        let reader: (pid_t) -> String? = { reads += 1; return cwd[$0] }
        let first = SessionExecutionProcessSnapshot(table: table)
            .sample(below: rootPID, retaining: [], workingDirectory: reader)
        XCTAssertTrue(first.paths.contains(sibling + "/output"))
        XCTAssertEqual(first.evidence.map(\.pid), [200], "the job's shell, not the sampled leaf")

        // The leaf exits and the loops restart their sleeps, filling the newest window.
        table[202] = nil
        for loop in pid_t(0)..<10 {
            table[400 + loop] = nil
            add(500 + loop, parent: 300 + loop, order: 50 + UInt64(loop), in: owned)
        }
        let snapshot = SessionExecutionProcessSnapshot(table: table)
        XCTAssertEqual(
            snapshot.sample(below: rootPID, retaining: [], workingDirectory: reader).paths,
            [owned],
            "the window by itself no longer sees the job: this is the reading that flapped"
        )
        reads = 0
        let second = snapshot.sample(below: rootPID, retaining: first.evidence, workingDirectory: reader)
        XCTAssertEqual(Set(second.paths), [owned, sibling])
        XCTAssertEqual(second.evidence, first.evidence)
        XCTAssertLessThanOrEqual(
            reads, 1 + 2 * SessionExecutionLocusDefaults.processCandidatesPerSession,
            "the root, the retained evidence and the newest window"
        )

        // The job ends, and with it the evidence.
        table[200] = nil
        table[201] = nil
        let third = SessionExecutionProcessSnapshot(table: table)
            .sample(below: rootPID, retaining: second.evidence, workingDirectory: reader)
        XCTAssertEqual(third.paths, [owned])
        XCTAssertEqual(third.evidence, [])
    }

    /// A recycled pid is a different process. Evidence names its start time so a new process
    /// handed the job's pid inherits nothing.
    func testRetainedEvidenceIsNotInheritedByARecycledPID() {
        let rootPID: pid_t = 100
        let table: [pid_t: ProcessSummary] = [
            rootPID: process(pid: rootPID, parent: 1, order: 0),
            200: process(pid: 200, parent: rootPID, order: 9),
            201: process(pid: 201, parent: rootPID, order: 10)
        ]
        let cwd: [pid_t: String] = [rootPID: "/repo/main", 200: "/repo/sibling", 201: "/repo/main"]
        let stale = SessionExecutionProcessEvidence(
            pid: 200, startTime: ProcessStartTime(seconds: 1, microseconds: 0)
        )
        let sample = SessionExecutionProcessSnapshot(table: table).sample(
            below: rootPID, retaining: [stale], workingDirectory: { cwd[$0] }, limit: 1
        )
        XCTAssertEqual(sample.paths, ["/repo/main"])
        XCTAssertEqual(sample.evidence, [])
    }

    // MARK: - Cost

    /// The load-bearing property. These reports are the highest-frequency callback in the app
    /// that carries a path, so an unchanged directory must not reach git at all.
    func testRepeatingTheSameDirectoryResolvesNothing() throws {
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        var resolutions = 0
        let tracker = makeTracker(resolving: [ownedPath: ownedCheckout]) { resolutions += 1 }

        tracker.observe(report(session.id, cwd: ownedPath))
        try waitForClassification(of: session.id, in: tracker)
        let afterFirst = resolutions

        for _ in 0..<50 {
            tracker.observe(report(session.id, cwd: ownedPath))
        }

        XCTAssertEqual(resolutions, afterFirst)
        XCTAssertGreaterThan(afterFirst, 0)
        XCTAssertEqual(tracker.classificationsApplied, 1)
    }

    /// A report that names no directory is a runtime without the capability, or a user with
    /// lifecycle reporting switched off. Both mean *unknown*, and unknown must not be recorded
    /// as "came home" — that would have the card and the row assert something nothing said.
    func testAReportWithNoDirectoryLeavesTheLastClassificationAlone() throws {
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        let sibling = siblingCheckout()
        let tracker = makeTracker(resolving: [ownedPath: ownedCheckout, sibling.root: sibling])

        tracker.observe(report(session.id, cwd: sibling.root))
        try waitForClassification(of: session.id, in: tracker)

        tracker.observe(report(session.id, cwd: nil))

        guard case .siblingCheckout = tracker.drift(forSessionID: session.id) else {
            return XCTFail("a silent report cleared a classification it said nothing about")
        }
    }

    /// A managed workspace runs in a worktree Threading made for it, so every report it sends
    /// is drift by construction and every resulting move would be refused. It is excluded
    /// before the resolution rather than after it.
    func testAManagedWorkspaceSessionIsNeverResolved() throws {
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        let managed = root.appendingPathComponent("managed").path
        store.update(sessionID: session.id) {
            $0.managedWorkspace = ManagedWorkspace(
                repositoryRoot: self.ownedPath,
                sourceCheckoutPath: self.ownedPath,
                worktreeRoot: managed,
                executionPath: managed,
                targetBranch: "main",
                baseCommit: String(repeating: "b", count: 40),
                delivery: .mergeAndCleanUp,
                publication: nil,
                remoteBranch: nil,
                state: .active
            )
        }
        var resolutions = 0
        let tracker = makeTracker(resolving: [:]) { resolutions += 1 }

        tracker.observe(report(session.id, cwd: "/anywhere/at/all"))

        XCTAssertEqual(resolutions, 0)
        XCTAssertEqual(tracker.classificationsApplied, 0)
        XCTAssertEqual(tracker.drift(forSessionID: session.id), .none)
    }

    /// Ownership moving is what makes a stored reading stale, so the coordinator drops it. A
    /// chat that arrives where it was already working must stop being marked as elsewhere.
    func testForgettingClearsTheClassification() throws {
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        let sibling = siblingCheckout()
        let tracker = makeTracker(resolving: [ownedPath: ownedCheckout, sibling.root: sibling])

        tracker.observe(report(session.id, cwd: sibling.root))
        try waitForClassification(of: session.id, in: tracker)

        tracker.forget(sessionID: session.id)

        XCTAssertEqual(tracker.drift(forSessionID: session.id), .none)
    }

    /// The Stop hook's report crosses its own checkout fence: the fence commits the pending
    /// move and wipes this tracker, and the same report is relayed afterwards. Its `cwd` is the
    /// launch directory of the root process that just finished — after a commit, the checkout
    /// the chat has now *left* — so read against the new ownership it names the source as fresh
    /// drift. That was the reversal measured 0.6 s after every observed commit on 2026-09-04.
    /// A report is therefore stamped with the ownership epoch current when it arrived, and one
    /// stamped before a move is not evidence about the ownership that replaced it.
    func testAReportStampedBeforeOwnershipMovedIsNotClassified() throws {
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        let sibling = siblingCheckout()
        let tracker = makeTracker(resolving: [ownedPath: ownedCheckout, sibling.root: sibling])

        var stale = report(session.id, cwd: sibling.root)
        stale.capturedOwnershipEpoch = tracker.ownershipEpoch(forSessionID: session.id)
        // The commit lands between the hook firing and its report being relayed.
        tracker.forget(sessionID: session.id)
        tracker.observe(stale)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))

        XCTAssertEqual(tracker.classificationsApplied, 0, "a stale report must not be resolved")
        XCTAssertEqual(tracker.drift(forSessionID: session.id), .none)

        // The next report from the runtime that now owns the chat is read as ever.
        var fresh = report(session.id, cwd: sibling.root)
        fresh.capturedOwnershipEpoch = tracker.ownershipEpoch(forSessionID: session.id)
        tracker.observe(fresh)
        try waitForClassification(of: session.id, in: tracker)

        XCTAssertEqual(tracker.drift(forSessionID: session.id), .siblingCheckout(sibling))
    }

    /// A report nobody stamped is read as current. Every path that does not cross a fence
    /// relays on the same main-actor turn it arrived on, and the tests above build them bare.
    func testAnUnstampedReportIsReadAsCurrent() throws {
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        let sibling = siblingCheckout()
        let tracker = makeTracker(resolving: [ownedPath: ownedCheckout, sibling.root: sibling])

        tracker.forget(sessionID: session.id)
        let bare = report(session.id, cwd: sibling.root)
        XCTAssertNil(bare.capturedOwnershipEpoch)
        tracker.observe(bare)
        try waitForClassification(of: session.id, in: tracker)

        XCTAssertEqual(tracker.drift(forSessionID: session.id), .siblingCheckout(sibling))
    }

    // MARK: - Rendered conversations

    /// A rendered conversation's stream is silent while its tool runs, so one declaration has to
    /// keep it sampled. Before it did, the observer was fed only by terminal output, and a native
    /// chat that ran `cd ../sibling && …` was observed in another checkout none of 13 times.
    func testAWorkingConversationIsSampledAgainWithoutOutput() {
        let sessionID = SessionID()
        let log = SampleLog(sessionID: sessionID)
        let observer = makeObserver(log: log)

        observer.noteWorking(sessionID: sessionID, rootPID: 100)
        waitUntil { log.samples.count >= 3 }

        XCTAssertTrue(log.samples.allSatisfy { $0.contains("/repo/sibling") })
        XCTAssertEqual(observer.workingRoots[sessionID], 100)
    }

    func testDeclaringIdleEndsTheRepetition() {
        let sessionID = SessionID()
        let log = SampleLog(sessionID: sessionID)
        let observer = makeObserver(log: log)
        observer.noteWorking(sessionID: sessionID, rootPID: 100)
        waitUntil { !log.samples.isEmpty }

        observer.noteIdle(sessionID: sessionID)
        let settled = log.samples.count
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))

        XCTAssertLessThanOrEqual(log.samples.count, settled + 1, "only the scan already requested may run")
        XCTAssertNil(observer.workingRoots[sessionID])
    }

    /// Forgetting is what discarding a runtime and committing a move both do. The outgoing
    /// process is still working in the checkout the chat has just left, so neither its in-flight
    /// sample nor a repetition of it may be delivered afterwards.
    func testForgettingEndsAWorkingDeclarationAndDropsItsScan() {
        let sessionID = SessionID()
        let log = SampleLog(sessionID: sessionID)
        let observer = makeObserver(log: log)
        observer.noteWorking(sessionID: sessionID, rootPID: 100)
        waitUntil { !log.samples.isEmpty }

        observer.forget(sessionID: sessionID)
        let settled = log.samples.count
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))

        XCTAssertEqual(log.samples.count, settled)
        XCTAssertNil(observer.workingRoots[sessionID])
    }

    func testARootWithoutALocalProcessIsNeverDeclaredWorking() {
        let sessionID = SessionID()
        let observer = makeObserver(log: SampleLog(sessionID: sessionID))
        observer.noteWorking(sessionID: sessionID, rootPID: 100)

        observer.noteWorking(sessionID: sessionID, rootPID: 0)

        XCTAssertNil(observer.workingRoots[sessionID])
    }

    // MARK: - Fixture

    @MainActor
    private final class SampleLog {
        let sessionID: SessionID
        var samples: [[String]] = []

        init(sessionID: SessionID) {
            self.sessionID = sessionID
        }
    }

    /// One agent root in the owned checkout with one tool child in a sibling, scanned on a
    /// short interval so repetition is observable in a fraction of a second.
    private func makeObserver(log: SampleLog) -> SessionExecutionProcessObserver {
        let table: [pid_t: ProcessSummary] = [
            100: process(pid: 100, parent: 1, order: 1),
            101: process(pid: 101, parent: 100, order: 2)
        ]
        let directories: [pid_t: String] = [100: "/repo/main", 101: "/repo/sibling"]
        return SessionExecutionProcessObserver(
            scanQueue: DispatchQueue(label: "SessionExecutionLocusTests.process"),
            tableReader: { table },
            workingDirectoryReader: { directories[$0] },
            initialDelay: 0.01,
            minimumScanInterval: 0.02,
            deliver: { [log] paths, sessionID, _ in
                guard sessionID == log.sessionID else { return }
                log.samples.append(paths)
            }
        )
    }

    private func waitUntil(
        _ condition: () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            if condition() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTFail("the observer never sampled", file: file, line: line)
    }

    private var ownedPath: String { project.folderPath }

    private var ownedCheckout: ObservedCheckout {
        ObservedCheckout(
            root: ownedPath,
            worktreeIdentity: ownedPath + "/.git",
            repositoryIdentity: ownedPath + "/.git",
            branch: "main",
            displayName: "main"
        )
    }

    private func siblingCheckout() -> ObservedCheckout {
        ObservedCheckout(
            root: root.appendingPathComponent("sibling").path,
            worktreeIdentity: ownedPath + "/.git/worktrees/sibling",
            repositoryIdentity: ownedPath + "/.git",
            branch: "feature/elsewhere",
            displayName: "sibling"
        )
    }

    private func process(
        pid: pid_t,
        parent: pid_t,
        order: UInt64
    ) -> ProcessSummary {
        ProcessSummary(
            pid: pid,
            parentPid: parent,
            command: "fixture",
            state: .running,
            startTime: ProcessStartTime(seconds: order, microseconds: 0)
        )
    }

    /// Resolves by longest matching prefix, the way the real resolver resolves a subdirectory
    /// back to the checkout containing it.
    private func makeTracker(
        resolving table: [String: ObservedCheckout]? = nil,
        onResolve: (@Sendable () -> Void)? = nil
    ) -> SessionExecutionLocusTracker {
        let table = table ?? [ownedPath: ownedCheckout]
        return SessionExecutionLocusTracker(
            projects: store,
            resolutionQueue: DispatchQueue(label: "SessionExecutionLocusTests")
        ) { path in
            onResolve?()
            return table
                .filter { path == $0.key || path.hasPrefix($0.key + "/") }
                .max { $0.key.count < $1.key.count }?
                .value
        }
    }

    private func report(_ sessionID: SessionID, cwd: String?) -> HookLifecycleReport {
        var payload: [String: Any] = ["session_id": sessionID.uuidString.lowercased()]
        if let cwd { payload["cwd"] = cwd }
        return HookLifecycleReport(
            sessionID: sessionID,
            event: .turnStarted,
            payload: payload
        )!
    }

    /// The resolution is deliberately off the main actor, so the assertion has to wait for it.
    private func waitForClassification(
        of sessionID: SessionID,
        in tracker: SessionExecutionLocusTracker,
        beyond previous: Int = 0
    ) throws {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            if tracker.classificationsApplied > previous { return }
        }
        XCTFail("the reported directory was never classified")
    }
}
