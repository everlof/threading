import Foundation
import XCTest
@testable import Threading

@MainActor
final class SessionCheckoutCoordinatorTests: XCTestCase {
    private var root: URL!
    private var main: URL!
    private var sibling: URL!
    private var other: URL!
    private var state: StateManager!
    private var store: ProjectStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SessionCheckoutCoordinatorTests-\(UUID().uuidString)")
        main = root.appendingPathComponent("main")
        sibling = root.appendingPathComponent("sibling")
        other = root.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: main, withIntermediateDirectories: true)
        try makeRepository(at: main, branch: "main")
        try git(["worktree", "add", "-b", "feature/move", sibling.path], in: main)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try makeRepository(at: other, branch: "other")
        state = StateManager(appSupportDirectory: root.appendingPathComponent("state"))
        store = ProjectStore(stateManager: state)
    }

    override func tearDown() {
        state?.closeDatabase()
        if let root { try? FileManager.default.removeItem(at: root) }
        super.tearDown()
    }

    func testLaunchExpiresAnOldAutomaticMoveInsteadOfReplayingItsObservation() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let coordinator = makeCoordinator()
        _ = coordinator.reconcileObservedExecution(sessionID: session.id,
            checkout: try observed(sibling, branch: "feature/move", name: "sibling"),
            phase: .executing(observedAt: Date()), policy: .allowSameRepository)
        XCTAssertNotNil(store.session(withID: session.id)?.pendingCheckoutMove)
        coordinator.resumePendingMovesAtLaunch()
        XCTAssertEqual(store.project(forSessionID: session.id)?.id, project.id)
        XCTAssertNil(store.session(withID: session.id)?.pendingCheckoutMove)
        XCTAssertFalse(coordinator.isHoldingInput(sessionID: session.id))
    }

    func testValidationUsesCanonicalWorktreeIdentity() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let link = root.appendingPathComponent("linked-sibling")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: sibling)
        let coordinator = makeCoordinator()

        let result = try coordinator.validate(
            checkoutPath: link.path,
            forSessionID: session.id
        ).get()

        XCTAssertEqual(result.path, sibling.resolvingSymlinksInPath().path)
        XCTAssertEqual(result.branch, "feature/move")
        XCTAssertEqual(
            result.repositoryIdentity,
            GitInfo.repositoryIdentity(for: main.path)
        )
        XCTAssertNotEqual(
            result.worktreeIdentity,
            GitInfo.worktreeIdentity(for: main.path)
        )
    }

    func testValidationAcceptsWorktreeCreatedAfterCachedMiss() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let destination = root.appendingPathComponent("external-worktree")
        XCTAssertNil(GitInfo.worktreeLocation(for: destination.path))
        try git(["worktree", "add", "-b", "feature/external", destination.path], in: main)

        let checkout = try makeCoordinator().validate(
            checkoutPath: destination.path,
            forSessionID: session.id
        ).get()

        XCTAssertEqual(checkout.path, destination.resolvingSymlinksInPath().path)
        XCTAssertEqual(checkout.branch, "feature/external")
        XCTAssertEqual(checkout.repositoryIdentity, GitInfo.repositoryIdentity(for: main.path))
    }

    func testValidationRejectsCheckoutReplacedByAnotherRepositoryAfterCachedHit() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let coordinator = makeCoordinator()
        _ = try coordinator.validate(checkoutPath: sibling.path, forSessionID: session.id).get()
        try git(["worktree", "remove", sibling.path], in: main)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        try makeRepository(at: sibling, branch: "replacement")

        XCTAssertEqual(failure(coordinator.validate(
            checkoutPath: sibling.path,
            forSessionID: session.id
        )), .differentRepository)
    }

    func testValidationRejectsMissingDetachedCrossRepositoryAndSubdirectory() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let coordinator = makeCoordinator()
        let nested = sibling.appendingPathComponent("nested")
        let file = root.appendingPathComponent("not-a-directory")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data().write(to: file)

        XCTAssertEqual(failure(coordinator.validate(
            checkoutPath: "relative/checkout",
            forSessionID: session.id
        )), .pathMustBeAbsolute)
        XCTAssertEqual(failure(coordinator.validate(
            checkoutPath: file.path,
            forSessionID: session.id
        )), .targetNotDirectory)
        XCTAssertEqual(failure(coordinator.validate(
            checkoutPath: root.appendingPathComponent("missing").path,
            forSessionID: session.id
        )), .targetMissing)
        XCTAssertEqual(failure(coordinator.validate(
            checkoutPath: nested.path,
            forSessionID: session.id
        )), .targetNotCheckoutRoot)
        XCTAssertEqual(failure(coordinator.validate(
            checkoutPath: other.path,
            forSessionID: session.id
        )), .differentRepository)

        try git(["checkout", "--detach"], in: sibling)
        GitInfo.invalidateCache(for: sibling.path)
        XCTAssertEqual(failure(coordinator.validate(
            checkoutPath: sibling.path,
            forSessionID: session.id
        )), .detachedHead)
    }

    func testValidationRejectsManagedWorkspaceSessions() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let workspace = ManagedWorkspace(
            repositoryRoot: main.path,
            sourceCheckoutPath: main.path,
            worktreeRoot: main.path,
            executionPath: main.path,
            targetBranch: "main",
            baseCommit: "deadbeef",
            delivery: .mergeAndCleanUp,
            publication: nil,
            remoteBranch: nil,
            finalCommit: nil,
            changeRequest: nil,
            remoteBranchState: nil,
            state: .active,
            lastError: nil
        )
        let session = try XCTUnwrap(store.addSession(
            to: project.id,
            kind: .codex,
            managedWorkspace: workspace
        ))

        XCTAssertEqual(failure(makeCoordinator().validate(
            checkoutPath: sibling.path,
            forSessionID: session.id
        )), .managedWorkspace)
    }

    /// A managed checkout beside its repository is under no managed root, and its session may
    /// be gone; the lock Threading wrote on it still refuses the move.
    func testValidationRejectsAWorktreeThreadingLockedThatNoSessionRecords() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        try git([
            "worktree", "lock", "--reason", ManagedGitWorkspace.lockReason(for: SessionID()),
            sibling.path
        ], in: main)

        XCTAssertEqual(failure(makeCoordinator().validate(
            checkoutPath: sibling.path,
            forSessionID: session.id
        )), .managedWorkspace)
    }

    func testAtomicMoveCreatesTargetAndPreservesSessionRecord() throws {
        let source = try XCTUnwrap(store.addProject(folderURL: main))
        let remaining = try XCTUnwrap(store.addSession(to: source.id, kind: .claude))
        let moving = try XCTUnwrap(store.addSession(to: source.id, kind: .codex))
        let providerConversation = TranscriptID("codex-provider-conversation")
        _ = store.update(sessionID: moving.id) {
            $0.customTitle = "Fortnox recovery"
            $0.model = "gpt-test"
            $0.isPinned = true
            $0.resumeState = .resumable(providerConversation)
            $0.hasLaunched = true
        }
        store.flushPendingSave()
        let target = try XCTUnwrap(GitInfo.worktreeLocation(for: sibling.path))

        let result = store.moveSessionsToCheckout(
            [moving.id],
            checkoutPath: sibling.path,
            repositoryIdentity: target.repositoryIdentity,
            worktreeIdentity: target.worktreeIdentity,
            branch: try XCTUnwrap(GitInfo.currentBranch(for: sibling.path))
        )

        guard case .moved(let destination) = result else {
            return XCTFail("Expected an atomic move, got \(result)")
        }
        XCTAssertTrue(destination.createdProject)
        XCTAssertEqual(store.project(forSessionID: moving.id)?.folderPath, sibling.path)
        XCTAssertEqual(store.project(forSessionID: remaining.id)?.id, source.id)
        XCTAssertEqual(store.session(withID: moving.id)?.customTitle, "Fortnox recovery")
        XCTAssertEqual(store.session(withID: moving.id)?.model, "gpt-test")
        XCTAssertEqual(store.session(withID: moving.id)?.isPinned, true)
        XCTAssertEqual(
            store.session(withID: moving.id)?.resumeState.transcriptID,
            providerConversation
        )

        let reloaded = ProjectStore(stateManager: state)
        XCTAssertEqual(reloaded.project(forSessionID: moving.id)?.id, destination.projectID)
        XCTAssertEqual(reloaded.project(forSessionID: moving.id)?.folderPath, sibling.path)
        XCTAssertEqual(reloaded.project(forSessionID: source.sessions.first?.id ?? remaining.id)?.id, source.id)
    }

    func testAtomicMoveReusesAddedTargetByWorktreeIdentity() throws {
        let source = try XCTUnwrap(store.addProject(folderURL: main))
        let target = try XCTUnwrap(store.addProject(folderURL: sibling))
        let existing = try XCTUnwrap(store.addSession(to: target.id, kind: .claude))
        let moving = try XCTUnwrap(store.addSession(to: source.id, kind: .codex))
        let location = try XCTUnwrap(GitInfo.worktreeLocation(for: sibling.path))

        let result = store.moveSessionsToCheckout(
            [moving.id],
            checkoutPath: sibling.path,
            repositoryIdentity: location.repositoryIdentity,
            worktreeIdentity: location.worktreeIdentity,
            branch: "feature/move"
        )

        guard case .moved(let destination) = result else {
            return XCTFail("Expected a move into the added project, got \(result)")
        }
        XCTAssertFalse(destination.createdProject)
        XCTAssertEqual(destination.projectID, target.id)
        XCTAssertEqual(store.project(forSessionID: moving.id)?.id, target.id)
        XCTAssertEqual(store.project(forSessionID: existing.id)?.id, target.id)
        XCTAssertEqual(store.projects.filter { $0.folderPath == sibling.path }.count, 1)
    }

    func testAtomicMoveRollsBackInMemoryWhenTheStoreGenerationIsStale() throws {
        let source = try XCTUnwrap(store.addProject(folderURL: main))
        let moving = try XCTUnwrap(store.addSession(to: source.id, kind: .codex))
        let diagnosis = SessionLaunchFailure(origin: .preflight, summary: "Its folder is missing",
            knownCause: SessionLaunchFailure.missingProjectFolderCause)
        _ = store.update(sessionID: moving.id) { $0.lastLaunchFailure = diagnosis }
        let competingState = StateManager(appSupportDirectory: root.appendingPathComponent("state"))
        let competingStore = ProjectStore(stateManager: competingState)
        defer { competingState.closeDatabase() }
        XCTAssertNotNil(competingStore.addProject(folderURL: other))
        let target = try XCTUnwrap(GitInfo.worktreeLocation(for: sibling.path))

        XCTAssertEqual(store.moveSessionsToCheckout(
            [moving.id],
            checkoutPath: sibling.path,
            repositoryIdentity: target.repositoryIdentity,
            worktreeIdentity: target.worktreeIdentity,
            branch: "feature/move"
        ), .persistenceRefused)

        XCTAssertEqual(store.project(forSessionID: moving.id)?.id, source.id)
        XCTAssertEqual(store.session(withID: moving.id)?.lastLaunchFailure, diagnosis)
        XCTAssertFalse(store.projects.contains { $0.folderPath == sibling.path })
        let reloaded = ProjectStore(stateManager: competingState)
        XCTAssertEqual(reloaded.project(forSessionID: moving.id)?.id, source.id)
        XCTAssertEqual(reloaded.session(withID: moving.id)?.lastLaunchFailure, diagnosis)
        XCTAssertFalse(reloaded.projects.contains { $0.folderPath == sibling.path })
    }

    func testActiveTurnKeepsDurableFenceUntilBarrierAndRelaunch() throws {
        let source = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: source.id, kind: .codex))
        var runtimeSnapshot = SessionRuntimeSnapshot.test(activity: .working)
        let coordinator = SessionCheckoutCoordinator(
            projects: store,
            runtime: AgentRuntime(currentSessionProjection: .projectStore(store)),
            runtimeSnapshot: { _ in runtimeSnapshot }
        )

        guard case .queued = coordinator.requestMove(
            sessionID: session.id,
            checkoutPath: sibling.path,
            authorityBasis: .explicitUserRequest,
            reason: "Wait for the active turn",
            policy: .allowExplicitRequests
        ) else { return XCTFail("Expected the active move to queue") }

        XCTAssertEqual(store.project(forSessionID: session.id)?.id, source.id)
        XCTAssertNotNil(store.session(withID: session.id)?.pendingCheckoutMove)
        XCTAssertTrue(coordinator.isHoldingInput(sessionID: session.id))

        runtimeSnapshot = .test(activity: .idle)
        var completed = false
        coordinator.finishPendingMove(sessionID: session.id) { succeeded in
            XCTAssertTrue(succeeded)
            completed = true
        }

        XCTAssertTrue(completed)
        XCTAssertEqual(store.project(forSessionID: session.id)?.folderPath, sibling.path)
        XCTAssertNil(store.session(withID: session.id)?.pendingCheckoutMove)
        XCTAssertTrue(
            coordinator.isHoldingInput(sessionID: session.id),
            "the transient fence must survive the store commit until relaunch starts"
        )
        coordinator.runtimeRelaunchDidStart(sessionID: session.id)
        XCTAssertFalse(coordinator.isHoldingInput(sessionID: session.id))
    }

    func testCallingToolAlwaysWaitsForItsOwnTurnBoundary() throws {
        let source = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: source.id, kind: .codex))
        let coordinator = SessionCheckoutCoordinator(
            projects: store,
            runtime: AgentRuntime(currentSessionProjection: .projectStore(store)),
            runtimeSnapshot: { _ in .test(activity: .idle) }
        )

        guard case .queued = coordinator.requestMove(
            sessionID: session.id,
            checkoutPath: sibling.path,
            authorityBasis: .explicitUserRequest,
            reason: "tool call is itself inside the turn",
            policy: .allowExplicitRequests,
            waitForCurrentTurnBoundary: true
        ) else { return XCTFail("Expected the tool move to queue") }

        XCTAssertEqual(store.project(forSessionID: session.id)?.id, source.id)
        XCTAssertNotNil(store.session(withID: session.id)?.pendingCheckoutMove)
        XCTAssertTrue(coordinator.cancelPendingMove(sessionID: session.id))
    }

    func testMoveToCurrentCheckoutIsIdempotent() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let coordinator = makeCoordinator()

        let request = coordinator.requestMove(
            sessionID: session.id,
            checkoutPath: main.path,
            authorityBasis: .explicitUserRequest,
            reason: "Already here",
            policy: .allowExplicitRequests
        )

        guard case .queued = request else { return XCTFail("Expected an idempotent queue") }
        XCTAssertEqual(store.project(forSessionID: session.id)?.id, project.id)
        XCTAssertNil(store.session(withID: session.id)?.pendingCheckoutMove)
        XCTAssertEqual(store.projects.count, 1)
    }

    func testUnstartedClaudeSideChatDependencyMovesTogether() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let parent = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        _ = store.update(sessionID: parent.id) {
            $0.resumeState = .resumable(TranscriptID(UUID().uuidString))
        }
        let child = try XCTUnwrap(store.addSideChat(of: parent.id))

        let request = makeCoordinator().requestMove(
            sessionID: child.id,
            checkoutPath: sibling.path,
            authorityBasis: .explicitUserRequest,
            reason: "Move the unstarted fork",
            policy: .allowExplicitRequests
        )

        guard case .queued = request else { return XCTFail("Expected the move to queue") }
        XCTAssertEqual(store.project(forSessionID: child.id)?.folderPath, sibling.path)
        XCTAssertEqual(store.project(forSessionID: parent.id)?.folderPath, sibling.path)
    }

    func testStartedClaudeSideChatMovesIndependently() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let parent = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        _ = store.update(sessionID: parent.id) {
            $0.resumeState = .resumable(TranscriptID(UUID().uuidString))
        }
        let child = try XCTUnwrap(store.addSideChat(of: parent.id))
        _ = store.update(sessionID: child.id) { $0.hasLaunched = true }

        _ = makeCoordinator().requestMove(
            sessionID: child.id,
            checkoutPath: sibling.path,
            authorityBasis: .explicitUserRequest,
            reason: "Move the established fork",
            policy: .allowExplicitRequests
        )

        XCTAssertEqual(store.project(forSessionID: child.id)?.folderPath, sibling.path)
        XCTAssertEqual(store.project(forSessionID: parent.id)?.folderPath, main.path)
    }

    func testPendingMoveSurvivesReloadAndCanBeCancelled() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let target = try XCTUnwrap(GitInfo.worktreeLocation(for: sibling.path))
        let pending = PendingCheckoutMove(
            checkoutPath: sibling.path,
            repositoryIdentity: target.repositoryIdentity,
            worktreeIdentity: target.worktreeIdentity,
            authorityBasis: .explicitUserRequest,
            reason: "test",
            requestedAt: Date()
        )
        XCTAssertTrue(store.setPendingCheckoutMove(pending, forSessionID: session.id))

        let reloaded = ProjectStore(stateManager: state)
        XCTAssertEqual(reloaded.session(withID: session.id)?.pendingCheckoutMove, pending)
        let coordinator = SessionCheckoutCoordinator(
            projects: reloaded,
            runtime: AgentRuntime(currentSessionProjection: .projectStore(reloaded))
        )
        XCTAssertTrue(coordinator.cancelPendingMove(sessionID: session.id))
        XCTAssertNil(reloaded.session(withID: session.id)?.pendingCheckoutMove)
    }

    func testLaunchRecoveryCommitsPersistedPendingMoveBeforeOrdinaryResume() throws {
        let source = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: source.id, kind: .codex))
        let target = try XCTUnwrap(GitInfo.worktreeLocation(for: sibling.path))
        XCTAssertTrue(store.setPendingCheckoutMove(PendingCheckoutMove(
            checkoutPath: sibling.path,
            repositoryIdentity: target.repositoryIdentity,
            worktreeIdentity: target.worktreeIdentity,
            authorityBasis: .explicitUserRequest,
            reason: "survive relaunch",
            requestedAt: Date()
        ), forSessionID: session.id))

        let reloaded = ProjectStore(stateManager: state)
        let coordinator = SessionCheckoutCoordinator(
            projects: reloaded,
            runtime: AgentRuntime(currentSessionProjection: .projectStore(reloaded)),
            runtimeSnapshot: { _ in .test(activity: .idle) }
        )
        coordinator.resumePendingMovesAtLaunch()

        XCTAssertEqual(reloaded.project(forSessionID: session.id)?.folderPath, sibling.path)
        XCTAssertNil(reloaded.session(withID: session.id)?.pendingCheckoutMove)
        XCTAssertTrue(coordinator.isHoldingInput(sessionID: session.id))
    }

    func testAuthorityPolicyMatrix() {
        XCTAssertTrue(SessionCheckoutCoordinator.requiresApproval(
            policy: .alwaysAsk, authorityBasis: .explicitUserRequest
        ))
        XCTAssertFalse(SessionCheckoutCoordinator.requiresApproval(
            policy: .allowExplicitRequests, authorityBasis: .explicitUserRequest
        ))
        XCTAssertTrue(SessionCheckoutCoordinator.requiresApproval(
            policy: .allowExplicitRequests, authorityBasis: .agentInitiated
        ))
        XCTAssertFalse(SessionCheckoutCoordinator.requiresApproval(
            policy: .allowSameRepository, authorityBasis: .agentInitiated
        ))
    }

    /// Host-observed work follows automatically under the default policy. It has already passed
    /// canonical same-repository validation and describes where execution happened, not a move a
    /// model merely proposed. `alwaysAsk` remains the explicit opt-in confirmation boundary.
    func testObservedExecutionAuthorityMatrix() {
        XCTAssertFalse(SessionCheckoutCoordinator.requiresApproval(
            policy: .allowExplicitRequests, authorityBasis: .observedExecution
        ))
        XCTAssertTrue(SessionCheckoutCoordinator.requiresApproval(
            policy: .alwaysAsk, authorityBasis: .observedExecution
        ))
        XCTAssertFalse(SessionCheckoutCoordinator.requiresApproval(
            policy: .allowSameRepository, authorityBasis: .observedExecution
        ))

        XCTAssertTrue(SessionCheckoutCoordinator.requiresApproval(
            policy: .allowExplicitRequests, authorityBasis: .agentInitiated
        ))
    }

    /// An observed drift travels the same path as a requested one, and records what it was.
    func testObservedExecutionQueuesAMoveUnderItsOwnBasis() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let coordinator = makeCoordinator()

        let result = coordinator.reconcileObservedExecution(
            sessionID: session.id,
            checkout: ObservedCheckout(
                root: sibling.path,
                worktreeIdentity: try XCTUnwrap(GitInfo.worktreeIdentity(for: sibling.path)),
                repositoryIdentity: try XCTUnwrap(GitInfo.repositoryIdentity(for: sibling.path)),
                branch: "feature/move",
                displayName: "sibling"
            ),
            phase: .turnFinished,
            policy: .allowSameRepository
        )

        guard case .queued(let pending) = result else {
            return XCTFail("expected the observed move to be queued, got \(result)")
        }
        XCTAssertEqual(pending.authorityBasis, .observedExecution)
        XCTAssertEqual(pending.checkoutPath, sibling.path)
        XCTAssertEqual(
            pending.worktreeIdentity,
            GitInfo.worktreeIdentity(for: sibling.path)
        )
    }

    /// Re-reporting the same directory must not rewrite the pending record or restart its
    /// fence. The reports arrive several times a turn; only the first is a question.
    func testObservedExecutionIsIdempotentWhileAMoveIsPending() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let coordinator = makeCoordinator()
        let checkout = ObservedCheckout(
            root: sibling.path,
            worktreeIdentity: try XCTUnwrap(GitInfo.worktreeIdentity(for: sibling.path)),
            repositoryIdentity: try XCTUnwrap(GitInfo.repositoryIdentity(for: sibling.path)),
            branch: "feature/move",
            displayName: "sibling"
        )

        _ = coordinator.requestMove(
            sessionID: session.id,
            checkoutPath: sibling.path,
            authorityBasis: .observedExecution,
            reason: "first",
            policy: .allowSameRepository,
            waitForCurrentTurnBoundary: true
        )
        let first = store.session(withID: session.id)?.pendingCheckoutMove

        let repeated = coordinator.reconcileObservedExecution(
            sessionID: session.id,
            checkout: checkout,
            phase: .turnFinished,
            policy: .allowSameRepository
        )

        guard case .alreadyPending(let repeatedMove) = repeated else {
            return XCTFail("the standing move must not be reported as newly queued: \(repeated)")
        }
        XCTAssertEqual(store.session(withID: session.id)?.pendingCheckoutMove, first)
        XCTAssertEqual(repeatedMove.requestID, first?.requestID)
        XCTAssertEqual(first?.reason, "first")
    }

    func testObservedMoveUsesOneRequestKeyFromPendingThroughCompletion() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let checkout = try observed(sibling, branch: "feature/move", name: "sibling")
        let requestID = UUID()

        let pending = SessionCoordinator.observedMovePendingToast(
            for: session,
            checkout: checkout,
            requestID: requestID
        )
        let completed = SessionCoordinator.observedMoveCompletedToast(
            for: session,
            checkoutDisplayName: checkout.displayName,
            requestID: requestID
        )

        XCTAssertEqual(pending.replacementID, completed.replacementID)
        XCTAssertTrue(pending.persistsUntilDismissed)
        XCTAssertFalse(completed.persistsUntilDismissed)
        XCTAssertTrue(pending.message.contains("after this turn"))
        XCTAssertFalse(pending.message.contains("now runs"))
    }

    func testSettlementFailureStaysDurableAndKeepsInputFencedUntilCancelled() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let coordinator = makeCoordinator()

        _ = coordinator.requestMove(
            sessionID: session.id,
            checkoutPath: sibling.path,
            authorityBasis: .observedExecution,
            reason: "the agent worked there",
            policy: .allowSameRepository,
            waitForCurrentTurnBoundary: true
        )
        try git(["worktree", "remove", "--force", sibling.path], in: main)
        GitInfo.invalidateCache(for: sibling.path)

        var succeeded: Bool?
        coordinator.finishPendingMove(sessionID: session.id) { succeeded = $0 }

        XCTAssertEqual(succeeded, false)
        let failed = try XCTUnwrap(store.session(withID: session.id)?.pendingCheckoutMove)
        XCTAssertEqual(failed.phase, .failed)
        XCTAssertNotNil(failed.failureDescription)
        XCTAssertTrue(coordinator.isHoldingInput(sessionID: session.id))

        XCTAssertTrue(coordinator.cancelPendingMove(sessionID: session.id))
        XCTAssertFalse(coordinator.isHoldingInput(sessionID: session.id))
    }

    func testQueuedMoveFinishesWhenItsSourceWorktreeWasRemoved() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: sibling))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let coordinator = makeCoordinator()

        _ = coordinator.requestMove(
            sessionID: session.id,
            checkoutPath: main.path,
            authorityBasis: .observedExecution,
            reason: "the agent returned to main",
            policy: .allowSameRepository,
            waitForCurrentTurnBoundary: true
        )
        try git(["worktree", "remove", "--force", sibling.path], in: main)
        GitInfo.invalidateCache(for: sibling.path)

        var succeeded: Bool?
        coordinator.finishPendingMove(sessionID: session.id) { succeeded = $0 }

        XCTAssertEqual(succeeded, true)
        XCTAssertEqual(store.project(forSessionID: session.id)?.folderPath, main.path)
        XCTAssertNil(store.session(withID: session.id)?.pendingCheckoutMove)
        XCTAssertTrue(coordinator.isHoldingInput(sessionID: session.id))
        coordinator.runtimeRelaunchDidStart(sessionID: session.id)
        XCTAssertFalse(coordinator.isHoldingInput(sessionID: session.id))
    }

    func testMissingSourceWithoutAQueuedMoveCannotUseItsRememberedRepository() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: sibling))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let coordinator = makeCoordinator()
        try git(["worktree", "remove", "--force", sibling.path], in: main)
        GitInfo.invalidateCache(for: sibling.path)

        XCTAssertEqual(
            failure(coordinator.validate(checkoutPath: main.path, forSessionID: session.id)),
            .sourceNotCheckout
        )
    }

    func testUserCanRecoverAChatWhoseWorktreeWasRemoved() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: sibling))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let transcriptID = TranscriptID("saved-conversation")
        _ = store.update(sessionID: session.id) {
            $0.customTitle = "GAMMA"
            $0.resumeState = .resumable(transcriptID)
            $0.hasLaunched = true
            $0.lastLaunchFailure = SessionLaunchFailure(origin: .preflight,
                summary: "Its folder is missing", knownCause: SessionLaunchFailure.missingProjectFolderCause)
        }
        try git(["worktree", "remove", "--force", sibling.path], in: main)
        let coordinator = makeCoordinator()
        guard case .queued = coordinator.requestMove(sessionID: session.id, checkoutPath: main.path,
            authorityBasis: .explicitUserRequest, reason: "User chose a replacement checkout",
            policy: .allowExplicitRequests) else { return XCTFail("Recovery must be allowed") }

        let reloaded = ProjectStore(stateManager: state)
        let recovered = try XCTUnwrap(reloaded.session(withID: session.id))
        XCTAssertEqual(reloaded.project(forSessionID: session.id)?.folderPath, main.path)
        XCTAssertEqual(recovered.customTitle, "GAMMA")
        XCTAssertEqual(recovered.resumeState.transcriptID, transcriptID)
        XCTAssertNil(recovered.lastLaunchFailure)
        XCTAssertNil(SessionLaunchFailure.refusingReopen(of: recovered, hasLiveSurface: false))
        XCTAssertTrue(coordinator.isHoldingInput(sessionID: session.id))
        coordinator.runtimeRelaunchDidStart(sessionID: session.id)
        XCTAssertFalse(coordinator.isHoldingInput(sessionID: session.id))
    }

    func testMissingWorktreeRecoveryRequiresUserChoiceAndSameRepository() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: sibling))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        try git(["worktree", "remove", "--force", sibling.path], in: main)
        let coordinator = makeCoordinator()
        for basis in [SessionCheckoutAuthorityBasis.agentInitiated, .observedExecution] {
            guard case .failed = coordinator.requestMove(sessionID: session.id, checkoutPath: main.path,
                authorityBasis: basis, reason: "inferred", policy: .allowSameRepository)
            else { return XCTFail("An inference cannot recover a missing worktree") }
        }
        XCTAssertEqual(failure(coordinator.validate(checkoutPath: other.path, forSessionID: session.id,
            recoveringMissingSource: true)), .differentRepository)
        XCTAssertNil(store.session(withID: session.id)?.pendingCheckoutMove)
        XCTAssertEqual(store.project(forSessionID: session.id)?.id, project.id)
    }

    func testChoosingTheRestoredOriginalCheckoutAlsoResumesTheChat() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        _ = store.update(sessionID: session.id) {
            $0.lastLaunchFailure = SessionLaunchFailure(origin: .preflight, summary: "Its folder is missing",
                knownCause: SessionLaunchFailure.missingProjectFolderCause)
        }
        let resumed = expectation(description: "restored checkout resumes")
        let observer = NotificationCenter.default.observe(SessionCheckoutDidMove.self) { event in
            if event.sessionID == session.id { resumed.fulfill() }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        guard case .queued = makeCoordinator().requestMove(sessionID: session.id, checkoutPath: main.path,
            authorityBasis: .explicitUserRequest, reason: "The original folder was restored",
            policy: .allowExplicitRequests) else { return XCTFail("Expected recovery") }
        wait(for: [resumed], timeout: 2)
        XCTAssertEqual(store.project(forSessionID: session.id)?.id, project.id)
        XCTAssertNil(store.session(withID: session.id)?.lastLaunchFailure)
    }

    func testRememberedIdentityCannotOverrideAReplacedSourceFolder() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: sibling))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        try git(["worktree", "remove", "--force", sibling.path], in: main)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        XCTAssertEqual(failure(makeCoordinator().validate(checkoutPath: main.path,
            forSessionID: session.id, recoveringMissingSource: true)), .sourceNotCheckout)
        try makeRepository(at: sibling, branch: "replacement")
        XCTAssertEqual(failure(makeCoordinator().validate(checkoutPath: main.path,
            forSessionID: session.id, recoveringMissingSource: true)), .differentRepository)
    }

    func testRecoveryCannotGuessTheRepositoryOfAnUnknownMissingFolder() throws {
        let folder = root.appendingPathComponent("never-a-checkout")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try XCTUnwrap(store.addProject(folderURL: folder))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        try FileManager.default.removeItem(at: folder)
        XCTAssertEqual(failure(makeCoordinator().validate(checkoutPath: main.path,
            forSessionID: session.id, recoveringMissingSource: true)), .sourceNotCheckout)
    }

    func testCheckoutMoveRetainsUnrelatedLaunchFailures() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: sibling))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let diagnosis = SessionLaunchFailure(origin: .preflight, summary: "Broken transcript",
            knownCause: "transcript-invalid")
        _ = store.update(sessionID: session.id) { $0.lastLaunchFailure = diagnosis }
        try git(["worktree", "remove", "--force", sibling.path], in: main)
        guard case .queued = makeCoordinator().requestMove(sessionID: session.id,
            checkoutPath: main.path, authorityBasis: .explicitUserRequest,
            reason: "User chose a replacement checkout", policy: .allowExplicitRequests)
        else { return XCTFail("Expected move") }
        XCTAssertEqual(store.project(forSessionID: session.id)?.folderPath, main.path)
        XCTAssertEqual(store.session(withID: session.id)?.lastLaunchFailure, diagnosis)
    }

    func testFailedMoveCanRetryAfterItsSourceWorktreeWasRemoved() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: sibling))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let target = try XCTUnwrap(GitInfo.worktreeLocation(for: main.path))
        let failed = PendingCheckoutMove(
            checkoutPath: main.path,
            repositoryIdentity: target.repositoryIdentity,
            worktreeIdentity: target.worktreeIdentity,
            authorityBasis: .observedExecution,
            reason: "the agent returned to main",
            requestedAt: Date(),
            phase: .failed,
            failureDescription: "The chat does not currently belong to a Git checkout."
        )
        XCTAssertTrue(store.setPendingCheckoutMove(failed, forSessionID: session.id))
        try git(["worktree", "remove", "--force", sibling.path], in: main)
        GitInfo.invalidateCache(for: sibling.path)

        let coordinator = makeCoordinator()
        coordinator.retryPendingMove(sessionID: session.id)

        XCTAssertEqual(store.project(forSessionID: session.id)?.folderPath, main.path)
        XCTAssertNil(store.session(withID: session.id)?.pendingCheckoutMove)
    }

    func testLaunchRecoveryLeavesFailedMoveForAnExplicitRetryOrCancel() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let target = try XCTUnwrap(GitInfo.worktreeLocation(for: sibling.path))
        let failed = PendingCheckoutMove(
            checkoutPath: sibling.path,
            repositoryIdentity: target.repositoryIdentity,
            worktreeIdentity: target.worktreeIdentity,
            authorityBasis: .observedExecution,
            reason: "failed once",
            requestedAt: Date(),
            phase: .failed,
            failureDescription: "copy failed"
        )
        XCTAssertTrue(store.setPendingCheckoutMove(failed, forSessionID: session.id))

        let coordinator = makeCoordinator()
        coordinator.resumePendingMovesAtLaunch()

        XCTAssertEqual(store.project(forSessionID: session.id)?.id, project.id)
        XCTAssertEqual(store.session(withID: session.id)?.pendingCheckoutMove, failed)
        XCTAssertTrue(coordinator.isHoldingInput(sessionID: session.id))
    }

    // MARK: - Reclaiming rows Threading adopted

    /// The row the sidebar was left holding: a move creates a project for the destination, the
    /// chat moves back out moments later, and the empty row stays forever. It also kept a live
    /// `HEAD` watcher on that checkout, so it was not merely cosmetic.
    func testAnAdoptedProjectIsReclaimedWhenItsLastChatLeaves() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let coordinator = makeCoordinator()

        _ = coordinator.requestMove(
            sessionID: session.id,
            checkoutPath: sibling.path,
            authorityBasis: .explicitUserRequest,
            reason: "into the worktree",
            policy: .allowSameRepository
        )
        let adopted = try XCTUnwrap(store.project(forSessionID: session.id))
        XCTAssertTrue(adopted.wasAdoptedForCheckoutMove)
        XCTAssertNotEqual(adopted.id, project.id)

        _ = coordinator.requestMove(
            sessionID: session.id,
            checkoutPath: main.path,
            authorityBasis: .explicitUserRequest,
            reason: "back out again",
            policy: .allowSameRepository
        )

        XCTAssertNil(
            store.projects.first(where: { $0.id == adopted.id }),
            "an adopted row with nothing left in it is taken back"
        )
        XCTAssertEqual(store.project(forSessionID: session.id)?.id, project.id)
    }

    /// The flag is the whole safety margin: a folder the user added stays whether or not it
    /// currently holds chats.
    func testAUserAddedProjectSurvivesItsLastChatLeaving() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let destination = try XCTUnwrap(store.addProject(folderURL: sibling))
        let session = try XCTUnwrap(store.addSession(to: destination.id, kind: .codex))
        let coordinator = makeCoordinator()

        XCTAssertFalse(destination.wasAdoptedForCheckoutMove)

        _ = coordinator.requestMove(
            sessionID: session.id,
            checkoutPath: main.path,
            authorityBasis: .explicitUserRequest,
            reason: "leaving a folder the user added",
            policy: .allowSameRepository
        )

        XCTAssertNotNil(
            store.projects.first(where: { $0.id == destination.id }),
            "a project the user added is never reclaimed"
        )
        XCTAssertEqual(store.project(forSessionID: session.id)?.id, project.id)
    }

    /// Adopted once does not mean disposable forever. Starting a chat in the row is the user
    /// choosing that folder, and it stops being Threading's to take back.
    func testAnAdoptedProjectThatEarnedItsPlaceIsNoLongerReclaimable() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let coordinator = makeCoordinator()

        _ = coordinator.requestMove(
            sessionID: session.id,
            checkoutPath: sibling.path,
            authorityBasis: .explicitUserRequest,
            reason: "into the worktree",
            policy: .allowSameRepository
        )
        let adopted = try XCTUnwrap(store.project(forSessionID: session.id))

        // The user starts their own chat there, then closes it again.
        let ownChat = try XCTUnwrap(store.addSession(to: adopted.id, kind: .codex))
        XCTAssertFalse(
            try XCTUnwrap(store.projects.first(where: { $0.id == adopted.id }))
                .wasAdoptedForCheckoutMove,
            "using the row clears the flag"
        )
        _ = store.removeSession(id: ownChat.id)

        _ = coordinator.requestMove(
            sessionID: session.id,
            checkoutPath: main.path,
            authorityBasis: .explicitUserRequest,
            reason: "back out again",
            policy: .allowSameRepository
        )

        XCTAssertNotNil(
            store.projects.first(where: { $0.id == adopted.id }),
            "a row the user has used is theirs, even when it is empty again"
        )
    }

    private func makeWindowCoordinator(
        checkout: SessionCheckoutCoordinator, tracker: SessionExecutionLocusTracker,
        policy: SessionCheckoutAuthorityPolicy, settings: AppSettings? = nil,
        toast: @escaping (ToastRequest) -> Void = { _ in }
    ) -> SessionCoordinator {
        let suite = "checkout-window-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let settings = settings ?? AppSettings(defaults: defaults)
        settings.sessionCheckoutAuthorityPolicy = policy
        return SessionCoordinator(
            sidebar: ProjectSidebarViewController(projectStore: store),
            container: TerminalContainerViewController(recovery: true),
            environment: AppEnvironment(projectStore: store,
                agentRuntime: AgentRuntime(currentSessionProjection: .projectStore(store)),
                settings: settings, eventLog: EventLog(directory: root.appendingPathComponent("Logs"))),
            onPresentationChanged: {}, checkoutCoordinator: checkout,
            executionLocusTracker: tracker, toastPresenter: toast
        )
    }

    // MARK: - Damping observed execution

    /// Crosses the production event admission seam with mixed parent/reviewer activity.
    /// No authority policy turns a descendant's cwd into intent to move the parent.
    func testToolVisitsOfferAMoveWithoutChangingOwnershipUnderEveryPolicy() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        for policy in SessionCheckoutAuthorityPolicy.allCases {
            let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
            let coordinator = makeCoordinator()
            let tracker = SessionExecutionLocusTracker(projects: store)
            let offered = expectation(description: "reviewer activity offers a move")
            let window = makeWindowCoordinator(checkout: coordinator, tracker: tracker, policy: policy) { receipt in
                if receipt.identifier == "sidebar.toast.execution-drift.offer" { offered.fulfill() }
            }
            tracker.observeProcessWorkingDirectories([main.path, sibling.path], sessionID: session.id)
            wait(for: [offered], timeout: 3)
            withExtendedLifetime(window) {}
            coordinator.finishPendingMove(sessionID: session.id) { XCTAssertTrue($0) }
            XCTAssertEqual(store.project(forSessionID: session.id)?.id, project.id)
            XCTAssertNil(store.session(withID: session.id)?.pendingCheckoutMove)
            XCTAssertFalse(coordinator.isHoldingInput(sessionID: session.id))
        }
    }

    /// An offer is a standing question. A background job seen leaving the window and coming
    /// back put the same band on screen hundreds of times a day; the same checkout is now
    /// offered once per ownership, and only a change of ownership asks again.
    func testTheSameCheckoutIsOfferedOncePerOwnership() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        let sessionID = session.id
        let coordinator = makeCoordinator()
        let tracker = SessionExecutionLocusTracker(projects: store)
        var offers = 0
        let window = makeWindowCoordinator(checkout: coordinator, tracker: tracker, policy: .allowExplicitRequests) {
            if $0.identifier == "sidebar.toast.execution-drift.offer" { offers += 1 }
        }
        func observe(_ paths: [String], arrivingIn sibling: Bool) {
            let arrived = expectation(description: sibling ? "sibling observed" : "home observed")
            arrived.assertForOverFulfill = false
            let token = NotificationCenter.default.observe(SessionExecutionDriftDidChange.self) { event in
                guard event.sessionID == sessionID else { return }
                switch event.drift {
                case .siblingCheckout where sibling, .none where !sibling: arrived.fulfill()
                default: break
                }
            }
            tracker.observeProcessWorkingDirectories(paths, sessionID: sessionID)
            wait(for: [arrived], timeout: 3)
            NotificationCenter.default.removeObserver(token)
        }

        observe([main.path, sibling.path], arrivingIn: true)
        XCTAssertEqual(offers, 1)
        observe([main.path], arrivingIn: false)
        observe([main.path, sibling.path], arrivingIn: true)
        XCTAssertEqual(offers, 1, "the same checkout under the same ownership is not offered again")

        tracker.forget(sessionID: sessionID)
        observe([main.path, sibling.path], arrivingIn: true)
        XCTAssertEqual(offers, 2, "a change of ownership asks afresh")
        withExtendedLifetime(window) {}
    }

    func testMutingCheckoutOffersSurvivesANewWindowAndKeepsOtherChatsAudible() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let otherSession = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let checkout = makeCoordinator()
        let tracker = SessionExecutionLocusTracker(projects: store)
        var receipts: [ToastRequest] = []
        let window = makeWindowCoordinator(checkout: checkout, tracker: tracker, policy: .alwaysAsk) {
            receipts.append($0)
        }
        let destination = try observed(sibling, branch: "feature/move", name: "sibling")
        func drift(for sessionID: SessionID) -> SessionExecutionDriftDidChange {
            SessionExecutionDriftDidChange(
                sessionID: sessionID, phase: .executing(observedAt: Date()),
                drift: .siblingCheckout(destination), source: .descendantProcess
            )
        }
        window.reconcileObservedExecutionDrift(drift(for: session.id))
        let offer = try XCTUnwrap(receipts.last)
        XCTAssertEqual(offer.secondaryActions.map(\.title), ["Mute this chat", "Mute all checkout notices"])
        try XCTUnwrap(offer.secondaryActions.first).perform()
        XCTAssertTrue(try XCTUnwrap(store.session(withID: session.id)).checkoutNoticesMuted)
        XCTAssertNil(store.session(withID: session.id)?.notificationsMuted)

        let reopened = ProjectStore(stateManager: state)
        XCTAssertTrue(try XCTUnwrap(reopened.session(withID: session.id)).checkoutNoticesMuted)
        let nextWindow = makeWindowCoordinator(checkout: checkout, tracker: tracker, policy: .alwaysAsk) {
            receipts.append($0)
        }
        nextWindow.reconcileObservedExecutionDrift(drift(for: session.id))
        XCTAssertEqual(receipts.count, 1, "a new window must honor the durable mute")
        nextWindow.reconcileObservedExecutionDrift(drift(for: otherSession.id))
        XCTAssertEqual(receipts.count, 2, "only the named chat is silenced")
        XCTAssertNil(store.session(withID: session.id)?.pendingCheckoutMove)
        XCTAssertEqual(store.project(forSessionID: session.id)?.id, project.id)

        nextWindow.toggleCheckoutNotices(for: session.id)
        nextWindow.reconcileObservedExecutionDrift(drift(for: session.id))
        XCTAssertEqual(receipts.count, 3, "unmuting permits a new offer")
        XCTAssertFalse(try XCTUnwrap(store.session(withID: session.id)).checkoutNoticesMuted)
    }

    func testMuteAllCheckoutOffersIsDurableAndDoesNotChangeChatPreferences() throws {
        let suite = "checkout-notices-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        XCTAssertFalse(settings.checkoutNoticesMuted)
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let otherSession = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let checkout = makeCoordinator()
        let tracker = SessionExecutionLocusTracker(projects: store)
        let destination = try observed(sibling, branch: "feature/move", name: "sibling")
        var receipts: [ToastRequest] = []
        let window = makeWindowCoordinator(checkout: checkout, tracker: tracker,
                                           policy: .alwaysAsk, settings: settings) { receipts.append($0) }
        func drift(for sessionID: SessionID) -> SessionExecutionDriftDidChange {
            SessionExecutionDriftDidChange(sessionID: sessionID, phase: .executing(observedAt: Date()),
                                          drift: .siblingCheckout(destination), source: .descendantProcess)
        }
        window.reconcileObservedExecutionDrift(drift(for: session.id))
        let muteAll = try XCTUnwrap(receipts.first?.secondaryActions.last)
        XCTAssertEqual(muteAll.title, "Mute all checkout notices")
        muteAll.perform()
        let reopened = AppSettings(defaults: defaults)
        XCTAssertTrue(reopened.checkoutNoticesMuted)
        let nextWindow = makeWindowCoordinator(checkout: checkout, tracker: tracker,
                                               policy: .alwaysAsk, settings: reopened) { receipts.append($0) }
        nextWindow.reconcileObservedExecutionDrift(drift(for: otherSession.id))
        XCTAssertEqual(receipts.count, 1)
        XCTAssertFalse(try XCTUnwrap(store.session(withID: session.id)).checkoutNoticesMuted)
        XCTAssertNil(store.session(withID: session.id)?.notificationsMuted)
        reopened.checkoutNoticesMuted = false
        nextWindow.reconcileObservedExecutionDrift(drift(for: otherSession.id))
        XCTAssertEqual(receipts.count, 2)
    }

    func testSubagentLifecycleCannotMoveTheParentThroughTheWindowRoute() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        let coordinator = makeCoordinator()
        let tracker = SessionExecutionLocusTracker(projects: store)
        let offered = expectation(description: "child lifecycle offers a move")
        let window = makeWindowCoordinator(checkout: coordinator, tracker: tracker, policy: .allowSameRepository) {
            if $0.identifier == "sidebar.toast.execution-drift.offer" { offered.fulfill() }
        }
        tracker.observe(try XCTUnwrap(HookLifecycleReport(sessionID: session.id,
            event: .subagentStopped, payload: ["cwd": sibling.path, "agent_id": "reviewer"])))
        wait(for: [offered], timeout: 3)
        withExtendedLifetime(window) {}
        coordinator.finishPendingMove(sessionID: session.id) { XCTAssertTrue($0) }
        XCTAssertEqual(store.project(forSessionID: session.id)?.id, project.id)
        XCTAssertNil(store.session(withID: session.id)?.pendingCheckoutMove)
    }

    func testToolVisitCannotUndoAnExplicitMoveAfterTheReversalDwell() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        var clock = Date()
        let coordinator = makeCoordinator(clock: { clock })
        _ = coordinator.requestMove(sessionID: session.id, checkoutPath: sibling.path,
            authorityBasis: .explicitUserRequest, reason: "Move to my chosen checkout",
            policy: .allowExplicitRequests)
        clock = clock.addingTimeInterval(SessionCheckoutDefaults.reversalDwell * 2)
        let result = coordinator.reconcileExecutionObservation(.init(
            sessionID: session.id, phase: .executing(observedAt: clock),
            drift: .siblingCheckout(try observed(main, branch: "main", name: "main")),
            source: .descendantProcess), policy: .allowSameRepository)
        guard case .approvalRequired = result else { return XCTFail("A visit cannot undo an explicit move") }
        coordinator.finishPendingMove(sessionID: session.id) { XCTAssertTrue($0) }
        XCTAssertEqual(identity(ofProjectFor: session.id), GitInfo.worktreeIdentity(for: sibling.path))
    }

    func testApprovalAfterTheObservedTurnFinishedDoesNotStrandTheInputFence() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        var clock = Date()
        let coordinator = makeCoordinator(clock: { clock })
        let phase = SessionExecutionObservationPhase.executing(observedAt: clock)
        let checkout = try observed(sibling, branch: "feature/move", name: "sibling")
        guard case .approvalRequired = coordinator.reconcileObservedExecution(
            sessionID: session.id, checkout: checkout, phase: phase, policy: .alwaysAsk
        ) else { return XCTFail("Expected the user's confirmation") }

        clock = clock.addingTimeInterval(1)
        coordinator.finishPendingMove(sessionID: session.id) { XCTAssertTrue($0) }
        guard case .queued = coordinator.acceptObservedCheckout(
            sessionID: session.id, checkout: checkout, phase: phase
        ) else { return XCTFail("Expected the approved move") }
        XCTAssertEqual(identity(ofProjectFor: session.id), GitInfo.worktreeIdentity(for: sibling.path))
        XCTAssertNil(store.session(withID: session.id)?.pendingCheckoutMove)
    }

    func testObservedMoveWaitsForBackgroundAgentWithoutFencingInput() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        let coordinator = makeCoordinator()
        let checkout = try observed(sibling, branch: "feature/move", name: "sibling")
        guard case .queued = coordinator.reconcileObservedExecution(
            sessionID: session.id,
            checkout: checkout,
            phase: .executing(observedAt: Date()),
            policy: .allowSameRepository
        ) else { return XCTFail("Expected the observed move to queue") }

        coordinator.finishPendingMove(
            sessionID: session.id,
            backgroundWork: [BackgroundTask(id: "child", kind: .delegated)]
        ) { XCTAssertTrue($0) }

        XCTAssertEqual(identity(ofProjectFor: session.id), GitInfo.worktreeIdentity(for: main.path))
        XCTAssertNil(store.session(withID: session.id)?.pendingCheckoutMove)
        XCTAssertFalse(coordinator.isHoldingInput(sessionID: session.id))
        guard case .denied = coordinator.reconcileObservedExecution(
            sessionID: session.id,
            checkout: checkout,
            phase: .executing(observedAt: Date()),
            policy: .allowSameRepository
        ) else { return XCTFail("The same observation must not requeue while the child runs") }

        coordinator.finishPendingMove(sessionID: session.id) { XCTAssertTrue($0) }
        XCTAssertEqual(identity(ofProjectFor: session.id), GitInfo.worktreeIdentity(for: sibling.path))
        XCTAssertNil(store.session(withID: session.id)?.pendingCheckoutMove)
    }

    func testRequestedMoveKeepsItsFenceWhileBackgroundWorkRuns() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        let coordinator = makeCoordinator()
        guard case .queued = coordinator.requestMove(
            sessionID: session.id,
            checkoutPath: sibling.path,
            authorityBasis: .explicitUserRequest,
            reason: "Move after the child finishes",
            policy: .allowExplicitRequests,
            waitForCurrentTurnBoundary: true
        ) else { return XCTFail("Expected the requested move to queue") }

        coordinator.finishPendingMove(
            sessionID: session.id,
            backgroundWork: [BackgroundTask(id: "child", kind: .delegated)]
        ) { XCTAssertTrue($0) }

        XCTAssertEqual(identity(ofProjectFor: session.id), GitInfo.worktreeIdentity(for: main.path))
        XCTAssertNotNil(store.session(withID: session.id)?.pendingCheckoutMove)
        XCTAssertTrue(coordinator.isHoldingInput(sessionID: session.id))

        coordinator.finishPendingMove(sessionID: session.id) { XCTAssertTrue($0) }
        XCTAssertEqual(identity(ofProjectFor: session.id), GitInfo.worktreeIdentity(for: sibling.path))
    }

    func testReturnHomeEventCancelsDeferredMoveThroughTheProductionRoute() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let coordinator = makeCoordinator()
        let tracker = SessionExecutionLocusTracker(projects: store)
        let queued = expectation(description: "lifecycle observation queued")
        let home = expectation(description: "home observation reconciled")
        let window = makeWindowCoordinator(checkout: coordinator, tracker: tracker, policy: .allowSameRepository)
        let token = NotificationCenter.default.observe(SessionExecutionDriftDidChange.self) { event in
            guard event.sessionID == session.id else { return }
            switch event.drift {
            case .siblingCheckout: queued.fulfill()
            case .none: home.fulfill()
            case .unrelated: break
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        tracker.observe(try XCTUnwrap(HookLifecycleReport(sessionID: session.id,
            event: .turnStarted, payload: ["cwd": sibling.path])))
        wait(for: [queued], timeout: 3)
        coordinator.finishPendingMove(sessionID: session.id,
            backgroundWork: [BackgroundTask(id: "child", kind: .delegated)]) { XCTAssertTrue($0) }
        tracker.observeProcessWorkingDirectories([main.path], sessionID: session.id)
        wait(for: [home], timeout: 3)
        coordinator.finishPendingMove(sessionID: session.id) { XCTAssertTrue($0) }
        withExtendedLifetime(window) {}
        XCTAssertEqual(store.project(forSessionID: session.id)?.id, project.id)
        XCTAssertNil(store.session(withID: session.id)?.pendingCheckoutMove)
    }

    func testStopRoutePreservesBackgroundAgentThenMovesAtCleanStop() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        var snapshot = SessionRuntimeSnapshot.test(activity: .working)
        let coordinator = SessionCheckoutCoordinator(
            projects: store, runtimeSnapshot: { _ in snapshot }
        )
        _ = coordinator.reconcileObservedExecution(
            sessionID: session.id,
            checkout: try observed(sibling, branch: "feature/move", name: "sibling"),
            phase: .executing(observedAt: Date()),
            policy: .allowSameRepository
        )
        let checkpointStore = GitTurnBaselineStore(
            directory: root.appendingPathComponent("checkpoints"),
            checkoutCoordinatorProvider: { coordinator },
            contextProvider: { _ in nil }
        )
        let server = MCPServer()
        server.gitTurnCheckpointStoreProvider = { checkpointStore }
        server.checkoutCoordinatorProvider = { coordinator }
        let token = MCPSessionRegistry.token(for: session.id)
        let previousObserver = HookLifecycleRelay.observe
        defer {
            HookLifecycleRelay.observe = previousObserver
            MCPSessionRegistry.remove(sessionID: session.id)
        }

        for tasks: [[String: String]] in [
            [["id": "child", "type": "subagent", "status": "running"]], []
        ] {
            let acknowledged = expectation(description: "Stop acknowledged")
            let relayed = expectation(description: "Stop relayed after checkout decision")
            HookLifecycleRelay.observe = { report in
                XCTAssertEqual(report.sessionID, session.id)
                XCTAssertEqual(report.backgroundWork.count, tasks.count)
                let expectedRoot = tasks.isEmpty ? self.sibling! : self.main!
                XCTAssertEqual(
                    self.identity(ofProjectFor: session.id),
                    GitInfo.worktreeIdentity(for: expectedRoot.path)
                )
                XCTAssertNil(self.store.session(withID: session.id)?.pendingCheckoutMove)
                snapshot = .test(
                    activity: tasks.isEmpty ? .idle : .readyWithBackgroundWork,
                    continuation: tasks.isEmpty ? SessionContinuationState.none : .delegated
                )
                relayed.fulfill()
            }
            server.routeLifecycle(HTTPRequest(
                method: "POST",
                path: MCPDefaults.lifecyclePathPrefix + token
                    + "?event=\(HookLifecycleEvent.turnFinished.rawValue)",
                headers: [:],
                body: try JSONSerialization.data(withJSONObject: ["background_tasks": tasks])
            )) { response in
                XCTAssertEqual(response.status, HTTPResponse.accepted.status)
                acknowledged.fulfill()
            }
            wait(for: [acknowledged, relayed], timeout: 5)
            if !tasks.isEmpty {
                XCTAssertFalse(coordinator.isHoldingInput(sessionID: session.id))
            }
        }
    }

    func testNativeCheckpointCompletionPreservesBackgroundShell() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        let coordinator = makeCoordinator()
        let location = try XCTUnwrap(GitInfo.worktreeLocation(for: main.path))
        let checkpointStore = GitTurnBaselineStore(
            directory: root.appendingPathComponent("checkpoints"),
            checkoutCoordinatorProvider: { coordinator },
            contextProvider: { _ in
                GitTurnCaptureContext(
                    projectID: project.id, logicalProjectPath: self.main.path,
                    root: location.root, repositoryIdentity: location.repositoryIdentity,
                    worktreeIdentity: location.worktreeIdentity
                )
            }
        )
        let prepared = expectation(description: "before checkpoint")
        checkpointStore.prepareTurn(sessionID: session.id) { _ in prepared.fulfill() }
        wait(for: [prepared], timeout: 5)
        _ = coordinator.reconcileObservedExecution(
            sessionID: session.id,
            checkout: try observed(sibling, branch: "feature/move", name: "sibling"),
            phase: .executing(observedAt: Date()),
            policy: .allowSameRepository
        )
        let finished = expectation(description: "after checkpoint with shell still running")
        checkpointStore.finishTurn(
            sessionID: session.id,
            backgroundWork: [BackgroundTask(id: "shell", kind: .shell)]
        ) { checkpoint in
            XCTAssertEqual(checkpoint?.status, .complete)
            finished.fulfill()
        }
        wait(for: [finished], timeout: 5)
        XCTAssertEqual(identity(ofProjectFor: session.id), GitInfo.worktreeIdentity(for: main.path))
        XCTAssertFalse(coordinator.isHoldingInput(sessionID: session.id))
    }

    func testRetryWithoutProviderListCannotOverrideRuntimeContinuation() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        var snapshot = SessionRuntimeSnapshot.test(
            activity: .readyWithBackgroundWork, continuation: .delegated
        )
        let coordinator = SessionCheckoutCoordinator(
            projects: store, runtimeSnapshot: { _ in snapshot }
        )
        _ = coordinator.requestMove(
            sessionID: session.id, checkoutPath: sibling.path,
            authorityBasis: .explicitUserRequest, reason: "Move when safe",
            policy: .allowExplicitRequests, waitForCurrentTurnBoundary: true
        )
        coordinator.finishPendingMove(sessionID: session.id) { XCTAssertTrue($0) }
        XCTAssertEqual(identity(ofProjectFor: session.id), GitInfo.worktreeIdentity(for: main.path))
        XCTAssertTrue(coordinator.isHoldingInput(sessionID: session.id))

        snapshot = .test(activity: .idle)
        coordinator.finishPendingMove(sessionID: session.id) { XCTAssertTrue($0) }
        XCTAssertEqual(identity(ofProjectFor: session.id), GitInfo.worktreeIdentity(for: sibling.path))
    }

    func testDriftDiscoveredBetweenTurnsDoesNotFenceRunningBackgroundWork() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        let coordinator = SessionCheckoutCoordinator(
            projects: store,
            runtimeSnapshot: { _ in .test(activity: .readyWithBackgroundWork, continuation: .delegated) }
        )
        _ = coordinator.reconcileObservedExecution(
            sessionID: session.id,
            checkout: try observed(sibling, branch: "feature/move", name: "sibling"),
            phase: .executing(observedAt: Date()),
            policy: .allowSameRepository
        )
        XCTAssertNil(store.session(withID: session.id)?.pendingCheckoutMove)
        XCTAssertFalse(coordinator.isHoldingInput(sessionID: session.id))
        coordinator.finishPendingMove(sessionID: session.id) { XCTAssertTrue($0) }
        XCTAssertEqual(identity(ofProjectFor: session.id), GitInfo.worktreeIdentity(for: main.path))

        coordinator.finishPendingMove(sessionID: session.id, backgroundWork: []) { XCTAssertTrue($0) }
        XCTAssertEqual(identity(ofProjectFor: session.id), GitInfo.worktreeIdentity(for: sibling.path))
    }

    func testDeferredMoveToNewTargetStillRequiresApproval() throws {
        let third = root.appendingPathComponent("third")
        try git(["worktree", "add", "-b", "feature/third", third.path], in: main)
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        let coordinator = makeCoordinator()
        _ = coordinator.reconcileObservedExecution(
            sessionID: session.id,
            checkout: try observed(sibling, branch: "feature/move", name: "sibling"),
            phase: .executing(observedAt: Date()),
            policy: .allowSameRepository
        )
        coordinator.finishPendingMove(
            sessionID: session.id, backgroundWork: [BackgroundTask(id: "child", kind: .delegated)]
        ) { XCTAssertTrue($0) }
        guard case .approvalRequired = coordinator.reconcileObservedExecution(
            sessionID: session.id,
            checkout: try observed(third, branch: "feature/third", name: "third"),
            phase: .executing(observedAt: Date()),
            policy: .alwaysAsk
        ) else { return XCTFail("A new destination must still ask for approval") }
        coordinator.finishPendingMove(sessionID: session.id, backgroundWork: []) { XCTAssertTrue($0) }
        XCTAssertEqual(identity(ofProjectFor: session.id), GitInfo.worktreeIdentity(for: main.path))
    }

    func testDeferredMoveRejectsWorktreeReplacedAtSamePath() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .claude))
        let coordinator = makeCoordinator()
        _ = coordinator.reconcileObservedExecution(
            sessionID: session.id,
            checkout: try observed(sibling, branch: "feature/move", name: "sibling"),
            phase: .executing(observedAt: Date()),
            policy: .allowSameRepository
        )
        coordinator.finishPendingMove(
            sessionID: session.id, backgroundWork: [BackgroundTask(id: "child", kind: .delegated)]
        ) { XCTAssertTrue($0) }
        try git(["worktree", "move", sibling.path, root.appendingPathComponent("retired").path], in: main)
        try git(["worktree", "add", "-b", "feature/replacement", sibling.path], in: main)
        GitInfo.invalidateCache(for: sibling.path)

        coordinator.finishPendingMove(sessionID: session.id, backgroundWork: []) { XCTAssertFalse($0) }
        XCTAssertEqual(identity(ofProjectFor: session.id), GitInfo.worktreeIdentity(for: main.path))
        XCTAssertEqual(store.session(withID: session.id)?.pendingCheckoutMove?.phase, .failed)
    }

    /// The oscillation, reproduced: ownership follows an agent into a sibling, and the reading
    /// taken a moment earlier — against ownership that has since changed — names where it came
    /// from. Measured at 88 committed moves and 89 agent relaunches in 4m34s before this guard.
    func testAnObservedMoveStraightBackIsRefusedWithinTheDwell() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        var clock = Date()
        let coordinator = makeCoordinator(clock: { clock })
        let mainIdentity = try XCTUnwrap(GitInfo.worktreeIdentity(for: main.path))

        // Idle, so this settles inline — which is exactly the production path.
        _ = coordinator.reconcileObservedExecution(
            sessionID: session.id,
            checkout: try observed(sibling, branch: "feature/move", name: "sibling"),
            phase: .turnFinished,
            policy: .allowSameRepository
        )
        XCTAssertEqual(
            identity(ofProjectFor: session.id),
            GitInfo.worktreeIdentity(for: sibling.path),
            "the first observed move must still be followed"
        )

        clock = clock.addingTimeInterval(3)
        let back = coordinator.reconcileObservedExecution(
            sessionID: session.id,
            checkout: try observed(main, branch: "main", name: "main"),
            phase: .turnFinished,
            policy: .allowSameRepository
        )

        XCTAssertEqual(back, .denied)
        XCTAssertNotEqual(
            identity(ofProjectFor: session.id),
            mainIdentity,
            "the chat must not be dragged back where it just came from"
        )
        XCTAssertNil(store.session(withID: session.id)?.pendingCheckoutMove)
    }

    /// The dwell is hysteresis, not a veto: once a chat has settled, a genuine later reading
    /// still moves it.
    func testTheDwellLapsesSoAChatCanStillFollowItsAgentBackLater() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        var clock = Date()
        let coordinator = makeCoordinator(clock: { clock })

        _ = coordinator.reconcileObservedExecution(
            sessionID: session.id,
            checkout: try observed(sibling, branch: "feature/move", name: "sibling"),
            phase: .turnFinished,
            policy: .allowSameRepository
        )
        clock = clock.addingTimeInterval(SessionCheckoutDefaults.reversalDwell + 1)

        _ = coordinator.reconcileObservedExecution(
            sessionID: session.id,
            checkout: try observed(main, branch: "main", name: "main"),
            phase: .turnFinished,
            policy: .allowSameRepository
        )

        XCTAssertEqual(
            identity(ofProjectFor: session.id),
            GitInfo.worktreeIdentity(for: main.path)
        )
    }

    /// Only a *reversal* is damped. An agent walking onwards to a third checkout is information,
    /// not two signals disagreeing, so ownership still follows it immediately.
    func testTheDwellDoesNotBlockAMoveOnwardsToAThirdCheckout() throws {
        let third = root.appendingPathComponent("third")
        try git(["worktree", "add", "-b", "feature/third", third.path], in: main)
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        var clock = Date()
        let coordinator = makeCoordinator(clock: { clock })

        _ = coordinator.reconcileObservedExecution(
            sessionID: session.id,
            checkout: try observed(sibling, branch: "feature/move", name: "sibling"),
            phase: .turnFinished,
            policy: .allowSameRepository
        )
        clock = clock.addingTimeInterval(3)

        _ = coordinator.reconcileObservedExecution(
            sessionID: session.id,
            checkout: try observed(third, branch: "feature/third", name: "third"),
            phase: .turnFinished,
            policy: .allowSameRepository
        )

        XCTAssertEqual(
            identity(ofProjectFor: session.id),
            GitInfo.worktreeIdentity(for: third.path)
        )
    }

    /// A move somebody asked for is an instruction, and is never rate-limited by a budget the
    /// inferred signal spent.
    func testAnExplicitMoveIsNeverDampedByTheDwell() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        var clock = Date()
        let coordinator = makeCoordinator(clock: { clock })

        _ = coordinator.reconcileObservedExecution(
            sessionID: session.id,
            checkout: try observed(sibling, branch: "feature/move", name: "sibling"),
            phase: .turnFinished,
            policy: .allowSameRepository
        )
        clock = clock.addingTimeInterval(3)

        let result = coordinator.requestMove(
            sessionID: session.id,
            checkoutPath: main.path,
            authorityBasis: .explicitUserRequest,
            reason: "the user moved it back",
            policy: .allowExplicitRequests
        )

        guard case .queued = result else {
            return XCTFail("an explicit move must not be damped, got \(result)")
        }
        XCTAssertEqual(
            identity(ofProjectFor: session.id),
            GitInfo.worktreeIdentity(for: main.path)
        )
    }

    /// The ceiling is the terminator. The dwell slows an oscillation to one move a minute; a
    /// chat that keeps moving anyway is reporting something Threading does not model, so it
    /// stops guessing rather than following forever.
    func testFollowingIsAbandonedOnceTheCeilingIsReached() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        var clock = Date()
        let coordinator = makeCoordinator(clock: { clock })
        let places = [
            try observed(sibling, branch: "feature/move", name: "sibling"),
            try observed(main, branch: "main", name: "main")
        ]

        for step in 0..<SessionCheckoutDefaults.observedMoveCeiling {
            _ = coordinator.reconcileObservedExecution(
                sessionID: session.id,
                checkout: places[step % 2],
                phase: .turnFinished,
                policy: .allowSameRepository
            )
            clock = clock.addingTimeInterval(SessionCheckoutDefaults.reversalDwell + 1)
        }

        XCTAssertTrue(coordinator.hasAbandonedFollowing(sessionID: session.id))
        let settled = identity(ofProjectFor: session.id)

        let after = coordinator.reconcileObservedExecution(
            sessionID: session.id,
            checkout: places[0],
            phase: .turnFinished,
            policy: .allowSameRepository
        )

        XCTAssertEqual(after, .denied)
        XCTAssertEqual(
            identity(ofProjectFor: session.id),
            settled,
            "an abandoned chat stays exactly where it was left"
        )
    }

    /// The relaunch decision is made from this field, so it has to survive to the observer.
    func testACommittedMoveNamesItsAuthorityBasisOnTheEvent() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let coordinator = makeCoordinator()
        let received = expectation(description: "SessionCheckoutDidMove")
        var basis: SessionCheckoutAuthorityBasis?
        var receivedRequestID: UUID?
        var checkoutDisplayName: String?
        let token = NotificationCenter.default.observe(SessionCheckoutDidMove.self) { event in
            basis = event.authorityBasis
            receivedRequestID = event.requestID
            checkoutDisplayName = event.checkoutDisplayName
            received.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let result = coordinator.reconcileObservedExecution(
            sessionID: session.id,
            checkout: try observed(sibling, branch: "feature/move", name: "sibling"),
            phase: .turnFinished,
            policy: .allowSameRepository
        )
        guard case .queued(let move) = result else {
            return XCTFail("expected a newly queued move, got \(result)")
        }

        wait(for: [received], timeout: 2)
        XCTAssertEqual(basis, .observedExecution)
        XCTAssertEqual(receivedRequestID, move.requestID)
        XCTAssertEqual(checkoutDisplayName, sibling.lastPathComponent)
    }

    func testMCPArgumentsDecodeAbsolutePathAuthorityAndReason() throws {
        let arguments = try JSONDecoder().decode(
            SetSessionCheckoutArguments.self,
            from: Data(#"{"checkout_path":"/tmp/checkout","authority_basis":"explicit_user_request","reason":"the user asked"}"#.utf8)
        )

        XCTAssertEqual(arguments.checkoutPath, "/tmp/checkout")
        XCTAssertEqual(arguments.authorityBasis, .explicitUserRequest)
        XCTAssertEqual(arguments.reason, "the user asked")
        let definition = try XCTUnwrap(MCPTools.definition(for: .setSessionCheckout))
        XCTAssertEqual(
            definition.inputSchema.required,
            ["checkout_path", "authority_basis", "reason"]
        )
        XCTAssertEqual(definition.annotations?.idempotentHint, true)
        XCTAssertEqual(definition.annotations?.destructiveHint, false)
        XCTAssertTrue(MCPToolCatalog.project.tools.contains { $0.name == "set_session_checkout" })
        XCTAssertTrue(MCPToolCatalog.project.tools.contains {
            $0.name == "cancel_session_checkout_move"
        })
    }


    /// The route that did not exist, which is why both drifted chats were made with raw git.
    ///
    /// `New Worktree…` lives in the composer where no agent can press it, and
    /// `set_session_checkout` only moves into a checkout that already exists. An agent asked for
    /// a worktree therefore had one option, and it left ownership behind.
    func testCreateSessionWorktreeIsOfferedWithItsFullContract() throws {
        let arguments = try JSONDecoder().decode(
            CreateSessionWorktreeArguments.self,
            from: Data(#"{"branch":"dev/feature/x","authority_basis":"explicit_user_request","reason":"the user asked for a worktree"}"#.utf8)
        )

        XCTAssertEqual(arguments.branch, "dev/feature/x")
        XCTAssertEqual(arguments.authorityBasis, .explicitUserRequest)

        let definition = try XCTUnwrap(MCPTools.definition(for: .createSessionWorktree))
        XCTAssertEqual(definition.inputSchema.required, ["branch", "authority_basis", "reason"])
        XCTAssertEqual(definition.annotations?.destructiveHint, false)
        // Not idempotent, unlike a move: calling it twice makes two checkouts, or refuses the
        // second on a destination that now exists.
        XCTAssertEqual(definition.annotations?.idempotentHint, false)
        XCTAssertTrue(MCPToolCatalog.project.tools.contains {
            $0.name == "create_session_worktree"
        })
    }

    /// Both of git's spellings, because the request that started this asked for the second and
    /// the composer's own route only ever needed the first. `-b` on a name that already exists
    /// fails outright.
    func testAWorktreeCanTakeAnExistingBranchOrMakeANewOne() throws {
        let project = Project(name: "main", folderURL: main)
        let made = root.appendingPathComponent("made")
        let taken = root.appendingPathComponent("taken")
        try git(["branch", "dev/existing"], in: main)
        XCTAssertNil(GitInfo.worktreeLocation(for: made.path))
        XCTAssertNil(GitInfo.worktreeLocation(for: taken.path))

        try GitWorktree.create(
            branch: "dev/fresh",
            at: made,
            from: project,
            createsBranch: true
        )
        try GitWorktree.create(
            branch: "dev/existing",
            at: taken,
            from: project,
            createsBranch: false
        )

        XCTAssertEqual(GitInfo.currentBranch(for: made.path), "dev/fresh")
        XCTAssertEqual(GitInfo.currentBranch(for: taken.path), "dev/existing")
        XCTAssertEqual(
            GitInfo.repositoryIdentity(for: taken.path),
            GitInfo.repositoryIdentity(for: main.path),
            "a worktree Threading makes must be a sibling the coordinator will accept"
        )
    }

    func testCreateSessionWorktreeQueuesMoveAfterCachedMiss() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let branch = "dev/feature/magic-view"
        let destination = try XCTUnwrap(GitWorktree.suggestedLocation(forBranch: branch, in: project))
        XCTAssertNil(GitInfo.worktreeLocation(for: destination.path))
        let coordinator = makeCoordinator()
        let service = AgentSessionCommandService(
            projects: store,
            archiveScheduler: SessionArchiveScheduler(session: { [store] id in
                store?.session(withID: id)
            }),
            usesAgentTitleInSidebar: { true },
            checkoutCoordinator: coordinator
        )

        let result = service.createSessionWorktree(.init(
            branch: branch,
            authorityBasis: .explicitUserRequest,
            reason: "User requested a separate checkout"
        ), for: session.id, approval: true)

        guard case .created(let path, .queued(let move)) = result else {
            return XCTFail("The created checkout must also queue ownership, got \(result)")
        }
        XCTAssertEqual(path, destination.path)
        XCTAssertEqual(move.checkoutPath, destination.resolvingSymlinksInPath().path)
        XCTAssertEqual(GitInfo.currentBranch(for: path), branch)
        XCTAssertEqual(store.project(forSessionID: session.id)?.id, project.id)
        XCTAssertEqual(store.session(withID: session.id)?.pendingCheckoutMove, move)

        var completed = false
        coordinator.finishPendingMove(sessionID: session.id) { succeeded in
            XCTAssertTrue(succeeded)
            completed = true
        }
        XCTAssertTrue(completed)
        XCTAssertEqual(store.project(forSessionID: session.id)?.folderPath, move.checkoutPath)
        XCTAssertNil(store.session(withID: session.id)?.pendingCheckoutMove)
        coordinator.runtimeRelaunchDidStart(sessionID: session.id)
        XCTAssertFalse(coordinator.isHoldingInput(sessionID: session.id))
    }

    func testApprovalIsResolvedBeforePendingStateIsWritten() throws {
        let project = try XCTUnwrap(store.addProject(folderURL: main))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: .codex))
        let coordinator = makeCoordinator()

        let waiting = coordinator.requestMove(
            sessionID: session.id,
            checkoutPath: sibling.path,
            authorityBasis: .agentInitiated,
            reason: "Agent chose a checkout",
            policy: .allowExplicitRequests
        )
        guard case .approvalRequired = waiting else {
            return XCTFail("Expected approval")
        }
        XCTAssertNil(store.session(withID: session.id)?.pendingCheckoutMove)

        XCTAssertEqual(coordinator.requestMove(
            sessionID: session.id,
            checkoutPath: sibling.path,
            authorityBasis: .agentInitiated,
            reason: "Agent chose a checkout",
            policy: .allowExplicitRequests,
            approval: false
        ), .denied)
        XCTAssertNil(store.session(withID: session.id)?.pendingCheckoutMove)
    }

    func testClaudeTranscriptBundleRollsBackAndCopiesSubagents() throws {
        let source = root.appendingPathComponent("transcript/source.jsonl")
        let sourceChildren = root.appendingPathComponent("transcript/source/subagents")
        let destination = root.appendingPathComponent("destination/chat.jsonl")
        let destinationChildren = root.appendingPathComponent("destination/chat/subagents")
        try FileManager.default.createDirectory(
            at: sourceChildren,
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: destinationChildren,
            withIntermediateDirectories: true
        )
        try Data("new transcript".utf8).write(to: source)
        try Data("new child".utf8).write(to: sourceChildren.appendingPathComponent("child.jsonl"))
        try Data("old transcript".utf8).write(to: destination)
        try Data("old child".utf8).write(to: destinationChildren.appendingPathComponent("old.jsonl"))
        let pair = CheckoutTranscriptCopyPair(
            sourceTranscript: source,
            destinationTranscript: destination,
            sourceSubagents: sourceChildren,
            destinationSubagents: destinationChildren
        )

        let refused = try CheckoutTranscriptCopyTransaction.prepare([pair])
        XCTAssertThrowsError(try refused.install(commit: { false }))
        XCTAssertEqual(try String(contentsOf: destination), "old transcript")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: destinationChildren.appendingPathComponent("old.jsonl").path
        ))

        let accepted = try CheckoutTranscriptCopyTransaction.prepare([pair])
        XCTAssertTrue(try accepted.install(commit: { true }))
        XCTAssertEqual(try String(contentsOf: destination), "new transcript")
        XCTAssertEqual(
            try String(contentsOf: destinationChildren.appendingPathComponent("child.jsonl")),
            "new child"
        )
    }

    private func makeCoordinator() -> SessionCheckoutCoordinator {
        SessionCheckoutCoordinator(
            projects: store,
            runtime: AgentRuntime(currentSessionProjection: .projectStore(store))
        )
    }

    private func makeCoordinator(
        clock: @escaping @MainActor () -> Date
    ) -> SessionCheckoutCoordinator {
        SessionCheckoutCoordinator(
            projects: store,
            runtime: AgentRuntime(currentSessionProjection: .projectStore(store)),
            now: clock
        )
    }

    private func observed(_ url: URL, branch: String, name: String) throws -> ObservedCheckout {
        ObservedCheckout(
            root: url.path,
            worktreeIdentity: try XCTUnwrap(GitInfo.worktreeIdentity(for: url.path)),
            repositoryIdentity: try XCTUnwrap(GitInfo.repositoryIdentity(for: url.path)),
            branch: branch,
            displayName: name
        )
    }

    /// The canonical worktree identity of the checkout the session's project stands in.
    private func identity(ofProjectFor sessionID: SessionID) -> String? {
        guard let project = store.project(forSessionID: sessionID) else { return nil }
        return GitInfo.worktreeIdentity(for: project.folderPath)
    }

    private func failure(
        _ result: Result<ValidatedSessionCheckout, SessionCheckoutValidationFailure>
    ) -> SessionCheckoutValidationFailure? {
        if case .failure(let failure) = result { return failure }
        return nil
    }

    private func makeRepository(at url: URL, branch: String) throws {
        try git(["init", "--initial-branch=\(branch)"], in: url)
        try git(["config", "user.email", "tests@example.com"], in: url)
        try git(["config", "user.name", "Threading Tests"], in: url)
        try Data("seed".utf8).write(to: url.appendingPathComponent("README.md"))
        try git(["add", "."], in: url)
        try git(["commit", "-m", "seed"], in: url)
    }

    private func git(_ arguments: [String], in directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_SYSTEM"] = "/dev/null"
        process.environment = environment
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "git", code: Int(process.terminationStatus))
        }
    }
}
