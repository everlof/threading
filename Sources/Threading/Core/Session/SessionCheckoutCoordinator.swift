import Foundation

struct SessionCheckoutDidMove: AppEvent {
    static let name = Notification.Name("sessionCheckoutDidMove")
    let sessionID: SessionID
    let projectID: ProjectID
    let requestID: UUID
    let checkoutDisplayName: String
    /// Why ownership moved, retained for the completion receipt and audit trail. Every committed
    /// move replaces the runtime: descendant-process evidence proves where the finished turn did
    /// work, not that the provider's root process changed its launch directory.
    let authorityBasis: SessionCheckoutAuthorityBasis
}

struct SessionCheckoutMoveDidFail: AppEvent {
    static let name = Notification.Name("sessionCheckoutMoveDidFail")
    let sessionID: SessionID
    let requestID: UUID
    let checkoutDisplayName: String
    let message: String
}

/// Bounds on how often ownership may follow an observation.
enum SessionCheckoutDefaults {

    /// How long after arriving somewhere a session refuses to be observed back out of it.
    ///
    /// Ownership following execution is a feedback loop: committing a move changes what the next
    /// observation is measured against, and `SessionExecutionLocusTracker.forget` deliberately
    /// clears the memo that would otherwise suppress a repeat. When an agent's own root and its
    /// tool descendants genuinely sit in different checkouts the two signals disagree forever, and
    /// without hysteresis ownership oscillates between them — measured at 88 committed moves in
    /// 4m34s on a real machine. There is no "correct" checkout to pick in that situation; there is
    /// only picking one and staying, which is what a dwell expresses.
    static let reversalDwell: TimeInterval = 60

    /// The window the ceiling below is counted over.
    ///
    /// Half an hour rather than a few minutes, and the two constants have to be read together:
    /// the dwell already caps a straight reversal at one move a minute, so a window short enough
    /// to expire between damped moves would make the ceiling unreachable for the very pattern it
    /// exists to catch. At these numbers a damped oscillation still trips it inside ten minutes,
    /// while an agent legitimately walking a few worktrees does not.
    static let observedMoveWindow: TimeInterval = 1800

    /// How many observed moves one session may commit inside `observedMoveWindow` before
    /// Threading stops following its execution for the rest of the run.
    ///
    /// The dwell above stops the oscillation we found; this stops the one we did not — it is
    /// reason-neutral, so a pattern nobody predicted (three checkouts in a cycle, two signals
    /// disagreeing in a shape the dwell does not name) still terminates. A session that keeps
    /// moving despite the dwell is reporting something Threading does not model, and guessing at
    /// it repeatedly is worse than stopping once and saying so.
    static let observedMoveCeiling = 6
}

enum SessionCheckoutValidationFailure: Error, Equatable, LocalizedError {
    case sessionUnavailable
    case sourceNotCheckout
    case pathMustBeAbsolute
    case targetMissing
    case targetNotDirectory
    case targetNotCheckoutRoot
    case targetNotCheckout
    case detachedHead
    case differentRepository
    case managedWorkspace
    case automationWorkspace
    /// The chat runs on a remote host: its checkout is a folder there, and its transcript here is
    /// a mirror, so moving it between this Mac's checkouts would move neither.
    case remoteHost
    case checkoutChanged

    var errorDescription: String? {
        switch self {
        case .sessionUnavailable: return "This chat is no longer available."
        case .sourceNotCheckout: return "The chat does not currently belong to a Git checkout."
        case .pathMustBeAbsolute: return "The checkout path must be absolute."
        case .targetMissing: return "The target checkout no longer exists."
        case .targetNotDirectory: return "The target checkout path is not a directory."
        case .targetNotCheckoutRoot: return "Choose the root of an existing Git checkout."
        case .targetNotCheckout: return "The target is not a Git checkout."
        case .detachedHead: return "A detached checkout cannot own a chat."
        case .differentRepository: return "A chat can move only between checkouts of one repository."
        case .automationWorkspace: return "An automation workspace keeps its project ownership and cannot move between checkouts."
        case .managedWorkspace: return "Threading-managed temporary workspaces cannot own moved chats."
        case .remoteHost: return "A chat on a remote host keeps the folder its project names there."
        case .checkoutChanged: return "The target checkout changed after the move was requested."
        }
    }
}

struct ValidatedSessionCheckout: Equatable, Sendable {
    let path: String
    let repositoryIdentity: String
    let worktreeIdentity: String
    let branch: String
}

enum SessionCheckoutMoveRequestResult: Equatable {
    case queued(PendingCheckoutMove)
    case alreadyPending(PendingCheckoutMove)
    case approvalRequired(PendingCheckoutMove)
    case denied
    case failed(String)
}

/// One authority for validating, fencing and committing checkout ownership changes.
@MainActor
final class SessionCheckoutCoordinator {
    static let shared = SessionCheckoutCoordinator()

    private let projects: ProjectStore
    private let fileManager: FileManager
    private let runtimeSnapshot: @MainActor (SessionID) -> SessionRuntimeSnapshot
    private let now: @MainActor () -> Date
    private var inputFences: Set<SessionID> = []
    /// A resolver or an approval can arrive after the turn it observed finished. That boundary
    /// satisfies its fence; waiting for another would strand an otherwise idle chat's input.
    private var lastTurnBoundaryAt: [SessionID: Date] = [:]
    private var settlements: [SessionID: [@MainActor @Sendable (Bool) -> Void]] = [:]

    /// An inferred move may wait for provider-owned background work without fencing the user's
    /// input. The next clean Stop retries it only if the chat still belongs to the same checkout.
    private var deferredObservedMoves: [SessionID: (move: PendingCheckoutMove, source: String?)] = [:]

    /// The worktree each session most recently *left*, and when — the dwell's whole memory.
    ///
    /// Kept here rather than on `SessionExecutionLocusTracker` on purpose: the tracker's memory is
    /// wiped by `forget` at every commit, which is correct for *classification* (the reading is
    /// measured against ownership that just changed) and exactly wrong for *damping*, which needs
    /// to remember the very commit that the wipe is reacting to.
    private var departures: [SessionID: (worktreeIdentity: String, at: Date)] = [:]

    /// Commit times of observed moves, newest last, trimmed to `observedMoveWindow` on each read.
    private var observedMoveHistory: [SessionID: [Date]] = [:]

    /// Sessions whose execution Threading has stopped following for the rest of this run.
    private var abandonedFollowing: Set<SessionID> = []

    /// The worktree a settling move is leaving, captured before the store transaction replaces it.
    private var departingIdentities: [SessionID: String] = [:]

    init(
        projects: ProjectStore = .shared,
        runtime: AgentRuntime = .shared,
        fileManager: FileManager = .default,
        runtimeSnapshot: (@MainActor (SessionID) -> SessionRuntimeSnapshot)? = nil,
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.projects = projects
        self.fileManager = fileManager
        self.now = now
        self.runtimeSnapshot = runtimeSnapshot ?? { sessionID in
            runtime.runtimeSnapshot(sessionID: sessionID)
        }
    }

    func validate(
        checkoutPath: String,
        forSessionID sessionID: SessionID,
        recoveringMissingSource: Bool = false
    ) -> Result<ValidatedSessionCheckout, SessionCheckoutValidationFailure> {
        guard checkoutPath.hasPrefix("/") else { return .failure(.pathMustBeAbsolute) }
        guard let sourceProject = projects.project(forSessionID: sessionID),
              let session = projects.session(withID: sessionID) else {
            return .failure(.sessionUnavailable)
        }
        guard session.automationWorkspace == nil else { return .failure(.automationWorkspace) }
        guard session.managedWorkspace == nil else { return .failure(.managedWorkspace) }
        guard sourceProject.executionHost == nil else { return .failure(.remoteHost) }
        let canonicalSourcePath = URL(fileURLWithPath: sourceProject.folderPath, isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath().path
        let requestedPath = URL(fileURLWithPath: checkoutPath, isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath().path
        // A removed worktree must not trap its chats. A deliberate user choice may use the
        // saved repository identity; observations cannot. A queued move retains its exact
        // destination authority. Neither fallback applies to an existing, replaced folder.
        let pending = session.pendingCheckoutMove
        let mayUseSavedIdentity = recoveringMissingSource || (
            pending?.checkoutPath == requestedPath
                && sourceProject.lastKnownRepositoryIdentity == pending?.repositoryIdentity
        )
        let sourceRepositoryIdentity = GitInfo.worktreeLocation(
            for: canonicalSourcePath,
            refresh: true
        )?.repositoryIdentity
            ?? (mayUseSavedIdentity && !fileManager.fileExists(atPath: canonicalSourcePath)
                ? sourceProject.lastKnownRepositoryIdentity : nil)
        guard let sourceRepositoryIdentity else {
            return .failure(.sourceNotCheckout)
        }

        let requested = URL(fileURLWithPath: checkoutPath, isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: requested.path, isDirectory: &isDirectory) else {
            return .failure(.targetMissing)
        }
        guard isDirectory.boolValue else { return .failure(.targetNotDirectory) }
        guard let target = GitInfo.worktreeLocation(for: requested.path, refresh: true) else {
            return .failure(.targetNotCheckout)
        }
        guard target.root.standardizedFileURL.resolvingSymlinksInPath().path == requested.path else {
            return .failure(.targetNotCheckoutRoot)
        }
        guard target.repositoryIdentity == sourceRepositoryIdentity else {
            return .failure(.differentRepository)
        }
        guard !isManagedWorkspace(target) else { return .failure(.managedWorkspace) }
        guard let branch = GitInfo.currentBranch(for: target) else {
            return .failure(.detachedHead)
        }
        return .success(ValidatedSessionCheckout(
            path: target.root.standardizedFileURL.resolvingSymlinksInPath().path,
            repositoryIdentity: target.repositoryIdentity,
            worktreeIdentity: target.worktreeIdentity,
            branch: branch
        ))
    }

    func requestMove(
        sessionID: SessionID,
        checkoutPath: String,
        authorityBasis: SessionCheckoutAuthorityBasis,
        reason: String,
        policy: SessionCheckoutAuthorityPolicy = AppSettings.shared.sessionCheckoutAuthorityPolicy,
        approval: Bool? = nil,
        waitForCurrentTurnBoundary: Bool = false
    ) -> SessionCheckoutMoveRequestResult {
        guard !SessionMigration.isMoving(sessionID) else {
            return .failed("The conversation is moving between accounts.")
        }
        if authorityBasis == .observedExecution, deferredObservedMoves[sessionID] != nil {
            return .denied
        }
        if authorityBasis != .observedExecution {
            deferredObservedMoves[sessionID] = nil
        }
        if let pending = projects.session(withID: sessionID)?.pendingCheckoutMove {
            return .alreadyPending(pending)
        }
        switch validate(checkoutPath: checkoutPath, forSessionID: sessionID,
                        recoveringMissingSource: authorityBasis == .explicitUserRequest) {
        case .failure(let failure):
            return .failed(failure.localizedDescription)
        case .success(let checkout):
            let pending = PendingCheckoutMove(
                checkoutPath: checkout.path,
                repositoryIdentity: checkout.repositoryIdentity,
                worktreeIdentity: checkout.worktreeIdentity,
                authorityBasis: authorityBasis,
                reason: String(reason.prefix(2_000)),
                requestedAt: now()
            )
            if Self.requiresApproval(
                policy: policy,
                authorityBasis: authorityBasis
            ) {
                guard let approval else { return .approvalRequired(pending) }
                guard approval else {
                    recordAudit("Checkout move denied", sessionID: sessionID, pending: pending)
                    return .denied
                }
            }
            if authorityBasis == .observedExecution,
               runtimeSnapshot(sessionID).continuation.isActive {
                deferredObservedMoves[sessionID] = (
                    pending, currentWorktreeIdentity(forSessionID: sessionID)
                )
                recordAudit(
                    "Checkout move deferred for background work",
                    sessionID: sessionID,
                    pending: pending
                )
                return .denied
            }
            guard projects.setPendingCheckoutMove(pending, forSessionID: sessionID) else {
                return .failed("The checkout move could not be saved.")
            }
            inputFences.insert(sessionID)
            recordAudit("Checkout move queued", sessionID: sessionID, pending: pending)
            if !waitForCurrentTurnBoundary, !runtimeSnapshot(sessionID).hasPendingOutcome {
                finishPendingMove(sessionID: sessionID) { _ in }
            }
            return .queued(pending)
        }
    }

    /// The observed-location button is a user instruction, with the same boundary accounting
    /// as a menu/tool move. A button pressed after the observed turn ended must not wait again.
    func acceptObservedCheckout(
        sessionID: SessionID, checkout: ObservedCheckout, phase: SessionExecutionObservationPhase
    ) -> SessionCheckoutMoveRequestResult {
        requestMove(sessionID: sessionID, checkoutPath: checkout.root,
            authorityBasis: .explicitUserRequest,
            reason: "The user selected Move Chat for the observed checkout.", approval: true,
            waitForCurrentTurnBoundary: phase.requiresTurnBoundary(after: lastTurnBoundaryAt[sessionID]))
    }

    /// Shared by the window's event route and integration fixtures. Tool descendants are
    /// observational only: reviews and temporary commands cannot choose the parent's checkout.
    func reconcileExecutionObservation(
        _ event: SessionExecutionDriftDidChange,
        policy: SessionCheckoutAuthorityPolicy = AppSettings.shared.sessionCheckoutAuthorityPolicy
    ) -> SessionCheckoutMoveRequestResult {
        guard case .siblingCheckout(let checkout) = event.drift else {
            deferredObservedMoves[event.sessionID] = nil
            if let pending = projects.session(withID: event.sessionID)?.pendingCheckoutMove,
               pending.authorityBasis == .observedExecution,
               settlements[event.sessionID] == nil {
                _ = cancelPendingMove(sessionID: event.sessionID)
            }
            return .denied
        }
        return reconcileObservedExecution(
            sessionID: event.sessionID, checkout: checkout, phase: event.phase,
            policy: event.source == .descendantProcess ? .alwaysAsk : policy
        )
    }

    /// Reconciles one observed drift into checkout ownership.
    ///
    /// The whole of the decision is delegated to `requestMove`, which is the point: an observed
    /// move is validated, fenced, transcript-copied, committed and audited by exactly the same
    /// path as one an agent asks for, and differs only in the basis it records and in what the
    /// policy will grant that basis. A separate route would be a second way to change durable
    /// ownership, which is the thing this type exists to prevent.
    ///
    /// Executing evidence always waits for the real turn boundary. The tracker can still say
    /// idle while a hookless goal turn is creating its worktree; trusting that stale snapshot
    /// would restart the provider and kill Git in the middle of `worktree add`.
    @discardableResult
    func reconcileObservedExecution(
        sessionID: SessionID,
        checkout: ObservedCheckout,
        phase: SessionExecutionObservationPhase,
        policy: SessionCheckoutAuthorityPolicy = AppSettings.shared.sessionCheckoutAuthorityPolicy,
        approval: Bool? = nil
    ) -> SessionCheckoutMoveRequestResult {
        if let deferred = deferredObservedMoves[sessionID] {
            // Background children can work in another checkout before the next clean Stop.
            // Keep the newest verified observation, or drop the move if work returned home.
            if deferred.move.worktreeIdentity != checkout.worktreeIdentity {
                switch validate(checkoutPath: checkout.root, forSessionID: sessionID) {
                case .success(let target):
                    if target.worktreeIdentity == deferred.source {
                        deferredObservedMoves[sessionID] = nil
                    } else {
                        let pending = PendingCheckoutMove(
                            checkoutPath: target.path,
                            repositoryIdentity: target.repositoryIdentity,
                            worktreeIdentity: target.worktreeIdentity,
                            authorityBasis: .observedExecution,
                            reason: "Observed running in \(checkout.displayName)",
                            requestedAt: now()
                        )
                        if Self.requiresApproval(policy: policy, authorityBasis: .observedExecution) {
                            deferredObservedMoves[sessionID] = nil
                            guard let approval else { return .approvalRequired(pending) }
                            guard approval else {
                                recordAudit("Checkout move denied", sessionID: sessionID, pending: pending)
                                return .denied
                            }
                        }
                        deferredObservedMoves[sessionID] = (
                            pending, deferred.source
                        )
                    }
                case .failure:
                    deferredObservedMoves[sessionID] = nil
                }
            }
            return .denied
        }
        // A queued move is already the answer to this question, and re-asking it every time
        // another tool call reports the same directory would rewrite the pending record and
        // restart its fence for no change.
        if let pending = projects.session(withID: sessionID)?.pendingCheckoutMove {
            return .alreadyPending(pending)
        }

        // Both guards below are deliberately *only* on this entry point. A move the user or the
        // agent asked for is an instruction and is never rate-limited; these damp a signal
        // Threading is inferring on its own.
        if abandonedFollowing.contains(sessionID) { return .denied }

        // Going straight back where we just came from is the oscillation's whole shape, and it is
        // never information: the reading that produced it was taken against ownership that has
        // since changed. A move onwards to a *third* checkout is left alone, because that is an
        // agent genuinely walking the tree rather than two signals disagreeing.
        if let departure = departures[sessionID],
           departure.worktreeIdentity == checkout.worktreeIdentity,
           now().timeIntervalSince(departure.at) < SessionCheckoutDefaults.reversalDwell {
            // Recorded rather than silently refused: a damped reversal is the one reading that
            // says the two execution signals still disagree after a commit, and an audit that
            // cannot count them can only infer the oscillation from the moves it did not stop.
            EventLog.shared.record(.session, "Checkout move reversal damped", [
                "session": sessionID.uuidString,
                "observed": checkout.root,
                "departed_at": ISO8601DateFormatter().string(from: departure.at),
                "dwell": String(Int(SessionCheckoutDefaults.reversalDwell))
            ])
            return .denied
        }

        return requestMove(
            sessionID: sessionID,
            checkoutPath: checkout.root,
            authorityBasis: .observedExecution,
            reason: "Observed running in \(checkout.displayName)",
            policy: policy,
            approval: approval,
            waitForCurrentTurnBoundary: phase.requiresTurnBoundary(
                after: lastTurnBoundaryAt[sessionID]
            )
        )
    }

    @discardableResult
    func cancelPendingMove(sessionID: SessionID) -> Bool {
        deferredObservedMoves[sessionID] = nil
        guard let pending = projects.session(withID: sessionID)?.pendingCheckoutMove else {
            return true
        }
        guard projects.setPendingCheckoutMove(nil, forSessionID: sessionID) else { return false }
        inputFences.remove(sessionID)
        SessionExecutionLocusTracker.shared.forget(sessionID: sessionID)
        recordAudit("Checkout move cancelled", sessionID: sessionID, pending: pending)
        return true
    }

    /// Replays durable fences before ordinary launch restoration can resume their old runtime.
    /// The list is captured once and settled serially: each move may rewrite the project graph,
    /// and an unbounded fan-out of transcript copies is the wrong launch-time scaling shape.
    func resumePendingMovesAtLaunch(
        completion: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        // A previous process's observation is not an instruction for a new runtime. This also
        // retires descendant-based automatic requests saved by older versions of Threading.
        let observedIDs = projects.projects.flatMap(\.sessions).filter {
            $0.pendingCheckoutMove?.authorityBasis == .observedExecution
                && $0.pendingCheckoutMove?.phase != .failed
        }.map(\.id)
        for sessionID in observedIDs { _ = cancelPendingMove(sessionID: sessionID) }
        let pendingIDs: [SessionID] = Array(projects.projects.lazy.flatMap(\.sessions).compactMap { session -> SessionID? in
            guard let move = session.pendingCheckoutMove, move.phase != .failed else { return nil }
            return session.id
        })
        func settle(_ remaining: ArraySlice<SessionID>) {
            guard let sessionID = remaining.first else {
                completion()
                return
            }
            finishPendingMove(sessionID: sessionID) { _ in
                settle(remaining.dropFirst())
            }
        }
        settle(pendingIDs[...])
    }

    /// Runs at the authoritative after-checkpoint fence. Completion is the outbox release.
    func finishPendingMove(
        sessionID: SessionID,
        backgroundWork: [BackgroundTask]? = nil,
        completion: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        lastTurnBoundaryAt[sessionID] = now()
        // An authoritative empty list supersedes the previous turn's continuation. Recovery,
        // retry and launch callers without a provider list must respect the runtime's work.
        let hasBackgroundWork = backgroundWork.map { !$0.isEmpty }
            ?? runtimeSnapshot(sessionID).continuation.isActive
        if hasBackgroundWork {
            if let pending = projects.session(withID: sessionID)?.pendingCheckoutMove,
               pending.authorityBasis == .observedExecution {
                let source = currentWorktreeIdentity(forSessionID: sessionID)
                guard projects.setPendingCheckoutMove(nil, forSessionID: sessionID) else {
                    completion(false)
                    return
                }
                inputFences.remove(sessionID)
                deferredObservedMoves[sessionID] = (pending, source)
                recordAudit(
                    "Checkout move deferred for background work",
                    sessionID: sessionID,
                    pending: pending,
                    detail: backgroundWork.map { "\($0.count) task(s) still running" } ?? ""
                )
            }
            // A user-requested move keeps its durable fence; an inferred move is unfenced so
            // the parent can keep talking while its children finish. Neither may kill them.
            completion(true)
            return
        }
        if let deferred = deferredObservedMoves.removeValue(forKey: sessionID),
           projects.session(withID: sessionID)?.pendingCheckoutMove == nil,
           currentWorktreeIdentity(forSessionID: sessionID) == deferred.source {
            // Restore the authorized request itself, including its original identities. The
            // ordinary settlement below revalidates them rather than granting a fresh target.
            guard projects.setPendingCheckoutMove(deferred.move, forSessionID: sessionID) else {
                deferredObservedMoves[sessionID] = deferred
                completion(false)
                return
            }
            inputFences.insert(sessionID)
        }
        guard let session = projects.session(withID: sessionID),
              let pending = session.pendingCheckoutMove else {
            completion(true)
            return
        }
        guard pending.phase != .failed else {
            completion(false)
            return
        }
        if settlements[sessionID] != nil {
            settlements[sessionID, default: []].append(completion)
            return
        }
        settlements[sessionID] = [completion]
        inputFences.insert(sessionID)
        let settling = pending.updating(phase: .settling)
        guard projects.setPendingCheckoutMove(settling, forSessionID: sessionID) else {
            failMove(
                sessionID: sessionID,
                pending: pending,
                message: L10n.string("The checkout move could not enter its settlement phase.")
            )
            return
        }
        let validated: ValidatedSessionCheckout
        switch validate(checkoutPath: settling.checkoutPath, forSessionID: sessionID) {
        case .failure(let failure):
            failMove(sessionID: sessionID, pending: settling, message: failure.localizedDescription)
            return
        case .success(let checkout):
            guard checkout.repositoryIdentity == pending.repositoryIdentity,
                  checkout.worktreeIdentity == pending.worktreeIdentity else {
                failMove(
                    sessionID: sessionID,
                    pending: settling,
                    message: SessionCheckoutValidationFailure.checkoutChanged.localizedDescription
                )
                return
            }
            validated = checkout
        }

        // Read before the store moves the session: afterwards the project this session points at
        // *is* the destination, and the checkout it left is unrecoverable from the graph.
        departingIdentities[sessionID] = currentWorktreeIdentity(forSessionID: sessionID)

        let movingIDs = dependencyClosure(for: sessionID)
        if allSessions(movingIDs, belongTo: validated) {
            completeStoreMove(
                sessionIDs: movingIDs,
                checkout: validated,
                pending: settling,
                completion: { [weak self] succeeded in
                    self?.finishSettlement(sessionID: sessionID, succeeded: succeeded)
                }
            )
            return
        }
        let transcriptPairs = claudeTranscriptPairs(
            sessionIDs: movingIDs,
            destinationPath: validated.path
        )
        guard !transcriptPairs.isEmpty else {
            completeStoreMove(
                sessionIDs: movingIDs,
                checkout: validated,
                pending: settling,
                completion: { [weak self] succeeded in
                    self?.finishSettlement(sessionID: sessionID, succeeded: succeeded)
                }
            )
            return
        }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            do {
                let prepared = try CheckoutTranscriptCopyTransaction.prepare(
                    transcriptPairs,
                    fileManager: FileManager.default
                )
                DispatchQueue.main.async { [weak self] in
                    guard let self else { completion(false); return }
                    do {
                        let commitCheckout = try self.revalidatedCheckout(
                            settling,
                            sessionID: sessionID
                        )
                        var storeResult: SessionCheckoutStoreMoveResult?
                        _ = try prepared.install {
                            let result = self.moveInStore(
                                sessionIDs: movingIDs,
                                checkout: commitCheckout
                            )
                            storeResult = result
                            return result.didPersist
                        }
                        guard let storeResult else {
                            throw CheckoutTranscriptCopyError.commitRefused
                        }
                        self.complete(
                            storeResult,
                            sessionIDs: movingIDs,
                            checkout: commitCheckout,
                            pending: settling,
                            completion: { [weak self] succeeded in
                                self?.finishSettlement(sessionID: sessionID, succeeded: succeeded)
                            }
                        )
                    } catch {
                        self.failMove(
                            sessionID: sessionID,
                            pending: settling,
                            message: error.localizedDescription
                        )
                    }
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    self?.failMove(
                        sessionID: sessionID,
                        pending: settling,
                        message: error.localizedDescription
                    )
                }
            }
        }
    }

    func retryPendingMove(sessionID: SessionID) {
        guard settlements[sessionID] == nil,
              let pending = projects.session(withID: sessionID)?.pendingCheckoutMove,
              pending.phase == .failed,
              projects.setPendingCheckoutMove(
                pending.updating(phase: .pendingBoundary),
                forSessionID: sessionID
              ) else { return }
        finishPendingMove(sessionID: sessionID) { _ in }
    }

    private func failMove(
        sessionID: SessionID,
        pending: PendingCheckoutMove,
        message: String
    ) {
        let failed = pending.updating(
            phase: .failed,
            failureDescription: String(message.prefix(2_000))
        )
        _ = projects.setPendingCheckoutMove(failed, forSessionID: sessionID)
        recordAudit("Checkout move failed", sessionID: sessionID, pending: failed, detail: message)
        NotificationCenter.default.post(SessionCheckoutMoveDidFail(
            sessionID: sessionID,
            requestID: pending.requestID,
            checkoutDisplayName: URL(fileURLWithPath: pending.checkoutPath).lastPathComponent,
            message: message
        ))
        finishSettlement(sessionID: sessionID, succeeded: false)
    }

    private func finishSettlement(sessionID: SessionID, succeeded: Bool) {
        let completions = settlements.removeValue(forKey: sessionID) ?? []
        for completion in completions { completion(succeeded) }
    }

    /// Whether one request needs a human answer before it may change durable ownership.
    ///
    /// Observed execution is a fact the host measured rather than a model's request. Under the
    /// default policy it therefore follows the same-repository work automatically; treating it
    /// like `agentInitiated` made an accurately detected worktree merely produce another prompt
    /// while the sidebar and Review stayed wrong. Validation still confines the move to an
    /// existing attached worktree of the same repository, and the turn fence still waits until
    /// the work that supplied the evidence has finished.
    ///
    /// `alwaysAsk` still asks. It is the answer of someone who has said they want to be asked
    /// about every one of these, and a repair is still a change of ownership.
    static func requiresApproval(
        policy: SessionCheckoutAuthorityPolicy,
        authorityBasis: SessionCheckoutAuthorityBasis
    ) -> Bool {
        switch policy {
        case .alwaysAsk: return true
        case .allowExplicitRequests:
            switch authorityBasis {
            case .explicitUserRequest: return false
            case .agentInitiated: return true
            case .observedExecution: return false
            }
        case .allowSameRepository: return false
        }
    }

    private func completeStoreMove(
        sessionIDs: [SessionID],
        checkout: ValidatedSessionCheckout,
        pending: PendingCheckoutMove,
        completion: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        complete(
            moveInStore(sessionIDs: sessionIDs, checkout: checkout),
            sessionIDs: sessionIDs,
            checkout: checkout,
            pending: pending,
            completion: completion
        )
    }

    /// Transcript preparation can take long enough for Git's worktree registration or HEAD to
    /// change. Re-read both identities and the display branch at the actual commit boundary.
    private func revalidatedCheckout(
        _ pending: PendingCheckoutMove,
        sessionID: SessionID
    ) throws -> ValidatedSessionCheckout {
        let checkout = try validate(
            checkoutPath: pending.checkoutPath,
            forSessionID: sessionID
        ).get()
        guard checkout.repositoryIdentity == pending.repositoryIdentity,
              checkout.worktreeIdentity == pending.worktreeIdentity else {
            throw SessionCheckoutValidationFailure.checkoutChanged
        }
        return checkout
    }

    private func moveInStore(
        sessionIDs: [SessionID],
        checkout: ValidatedSessionCheckout
    ) -> SessionCheckoutStoreMoveResult {
        projects.moveSessionsToCheckout(
            sessionIDs,
            checkoutPath: checkout.path,
            repositoryIdentity: checkout.repositoryIdentity,
            worktreeIdentity: checkout.worktreeIdentity,
            branch: checkout.branch
        )
    }

    private func complete(
        _ result: SessionCheckoutStoreMoveResult,
        sessionIDs: [SessionID],
        checkout: ValidatedSessionCheckout,
        pending: PendingCheckoutMove,
        completion: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        switch result {
        case .moved:
            publishMove(sessionIDs: sessionIDs, checkout: checkout, pending: pending)
            completion(true)
        case .unchanged:
            recordAudit("Checkout move already current", sessionID: sessionIDs[0], pending: pending)
            inputFences.remove(sessionIDs[0])
            completion(true)
        case .sessionNotFound, .persistenceRefused:
            failMove(
                sessionID: sessionIDs[0],
                pending: pending,
                message: "The checkout ownership transaction was refused."
            )
            completion(false)
        }
    }

    private func publishMove(
        sessionIDs: [SessionID],
        checkout: ValidatedSessionCheckout,
        pending: PendingCheckoutMove
    ) {
        GitTurnBaselineStore.shared.markLatestTurnCheckoutChanged(sessionID: sessionIDs[0])
        GitInfo.invalidateCache(for: checkout.path)
        for id in sessionIDs {
            projects.refreshBranch(forSessionID: id)
            // Every stored observation is stale the instant ownership moves: the directory the
            // agent reported has not changed, but what it is measured against has. Left alone,
            // a chat that just arrived where it was already working would go on being marked as
            // working somewhere else until its next turn produced a fresh report.
            SessionExecutionLocusTracker.shared.forget(sessionID: id)
        }
        recordDeparture(sessionIDs[0], pending: pending)

        // The source may now be a row Threading adopted for an earlier move and that nothing is
        // left in. Taking it back here rather than inside the store transaction is deliberate:
        // this is ordinary project removal and wants `removeProject`'s auxiliary cleanup — the
        // icon file, drafts, scheduled work, the audit — rather than a second, thinner copy of it
        // inlined into a session-graph transaction.
        projects.reclaimAdoptedEmptyProjects()

        if let projectID = projects.project(forSessionID: sessionIDs[0])?.id {
            let event = SessionCheckoutDidMove(
                sessionID: sessionIDs[0],
                projectID: projectID,
                requestID: pending.requestID,
                checkoutDisplayName: URL(fileURLWithPath: checkout.path).lastPathComponent,
                authorityBasis: pending.authorityBasis
            )
            DispatchQueue.main.async { NotificationCenter.default.post(event) }
        }
        recordAudit("Checkout move committed", sessionID: sessionIDs[0], pending: pending)
    }

    private func allSessions(
        _ sessionIDs: [SessionID],
        belongTo checkout: ValidatedSessionCheckout
    ) -> Bool {
        sessionIDs.allSatisfy { id in
            guard let project = projects.project(forSessionID: id) else {
                return false
            }
            let canonicalPath = URL(fileURLWithPath: project.folderPath, isDirectory: true)
                .standardizedFileURL.resolvingSymlinksInPath().path
            guard let location = GitInfo.worktreeLocation(for: canonicalPath) else { return false }
            return location.repositoryIdentity == checkout.repositoryIdentity
                && location.worktreeIdentity == checkout.worktreeIdentity
        }
    }

    /// The canonical worktree identity the session stands in right now, or nil when it is not in
    /// a checkout Threading can resolve. Same canonicalisation as `allSessions(_:belongTo:)`.
    private func currentWorktreeIdentity(forSessionID sessionID: SessionID) -> String? {
        guard let project = projects.project(forSessionID: sessionID) else { return nil }
        let canonicalPath = URL(fileURLWithPath: project.folderPath, isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath().path
        return GitInfo.worktreeLocation(for: canonicalPath)?.worktreeIdentity
    }

    /// Remembers a committed move so the dwell and the ceiling can see it.
    ///
    /// Only observed moves are counted. An explicit or agent-initiated move is an instruction and
    /// must never spend a budget that would later refuse one — but it *does* record its departure,
    /// because a chat the user moved by hand should not be dragged straight back by a reading
    /// taken before they moved it.
    private func recordDeparture(_ sessionID: SessionID, pending: PendingCheckoutMove) {
        let moment = now()
        if let departed = departingIdentities.removeValue(forKey: sessionID) {
            departures[sessionID] = (worktreeIdentity: departed, at: moment)
        }

        guard pending.authorityBasis == .observedExecution else { return }

        let recent = (observedMoveHistory[sessionID] ?? []).filter {
            moment.timeIntervalSince($0) < SessionCheckoutDefaults.observedMoveWindow
        } + [moment]
        observedMoveHistory[sessionID] = recent

        guard recent.count >= SessionCheckoutDefaults.observedMoveCeiling else { return }
        abandonedFollowing.insert(sessionID)
        observedMoveHistory[sessionID] = nil
        EventLog.shared.record(.session, "Checkout move following abandoned", [
            "session": sessionID.uuidString,
            "moves": String(recent.count),
            "window": String(Int(SessionCheckoutDefaults.observedMoveWindow))
        ])
    }

    /// Whether Threading has stopped following this session's execution after too many moves.
    func hasAbandonedFollowing(sessionID: SessionID) -> Bool {
        abandonedFollowing.contains(sessionID)
    }

    /// Forgets a session's damping state. For tests and for a session leaving the store.
    func forgetMoveHistory(sessionID: SessionID) {
        deferredObservedMoves[sessionID] = nil
        departures[sessionID] = nil
        observedMoveHistory[sessionID] = nil
        departingIdentities[sessionID] = nil
        abandonedFollowing.remove(sessionID)
    }

    func isHoldingInput(sessionID: SessionID) -> Bool {
        SessionMigration.isMoving(sessionID) || inputFences.contains(sessionID)
            || projects.session(withID: sessionID)?.pendingCheckoutMove != nil
    }

    func runtimeRelaunchDidStart(sessionID: SessionID) {
        inputFences.remove(sessionID)
    }

    private func dependencyClosure(for rootID: SessionID) -> [SessionID] {
        guard let root = projects.session(withID: rootID),
              root.kind.supports(.checkoutScopedConversationStorage),
              !root.hasLaunched else { return [rootID] }
        var result: [SessionID] = []
        var seen: Set<SessionID> = []
        var queue = [rootID]
        while let id = queue.first {
            queue.removeFirst()
            guard seen.insert(id).inserted,
                  let session = projects.session(withID: id),
                  session.kind.supports(.checkoutScopedConversationStorage),
                  !session.hasLaunched else { continue }
            result.append(id)
            if let parent = session.forkedFrom { queue.append(parent) }
            for project in projects.projects {
                queue.append(contentsOf: project.sessions.compactMap { candidate in
                    candidate.forkedFrom == id && !candidate.hasLaunched ? candidate.id : nil
                })
            }
        }
        return result.isEmpty ? [rootID] : result
    }

    private func claudeTranscriptPairs(
        sessionIDs: [SessionID],
        destinationPath: String
    ) -> [CheckoutTranscriptCopyPair] {
        var destinationProject = Project(
            name: GitInfo.suggestedProjectName(for: URL(fileURLWithPath: destinationPath)),
            folderURL: URL(fileURLWithPath: destinationPath, isDirectory: true)
        )
        destinationProject.folderPath = destinationPath
        return sessionIDs.compactMap { id in
            guard let session = projects.session(withID: id),
                  session.kind.supports(.checkoutScopedConversationStorage),
                  let transcriptID = session.resumeState.transcriptID,
                  let sourceProject = projects.executionProject(forSessionID: id),
                  let account = AgentAccountDiscovery.account(
                    for: session.kind,
                    handle: session.accountHandle
                  ),
                  let source = SessionTranscript.url(
                    sessionID: transcriptID,
                    for: session,
                    in: sourceProject,
                    account: account
                  ),
                  fileManager.fileExists(atPath: source.path),
                  let destination = ClaudeTranscript.storageURL(
                    sessionID: transcriptID,
                    account: account,
                    in: destinationProject
                  ) else { return nil }
            return CheckoutTranscriptCopyPair(
                sourceTranscript: source,
                destinationTranscript: destination,
                sourceSubagents: ClaudeTranscript.subagentsDirectory(forRoot: source),
                destinationSubagents: ClaudeTranscript.subagentsDirectory(forRoot: destination)
            )
        }
    }

    /// Three answers, cheapest first: under Threading's own folder; locked by Threading, which
    /// is how a checkout beside its repository is known once its session is gone; or the
    /// checkout a session records.
    private func isManagedWorkspace(_ target: GitInfo.WorktreeLocation) -> Bool {
        let managed = ManagedWorkspaceNaming.defaultRoot
            .standardizedFileURL.resolvingSymlinksInPath().path
        let path = target.root.standardizedFileURL.resolvingSymlinksInPath().path
        if path == managed || path.hasPrefix(managed + "/") { return true }
        if ManagedGitWorkspace.isLockedByThreading(target) { return true }
        return projects.projects.lazy.flatMap(\.sessions).contains { session in
            guard let workspace = session.managedWorkspace else { return false }
            return URL(fileURLWithPath: workspace.worktreeRoot)
                .standardizedFileURL.resolvingSymlinksInPath().path == path
        }
    }

    private func recordAudit(
        _ message: String,
        sessionID: SessionID,
        pending: PendingCheckoutMove,
        detail: String = ""
    ) {
        EventLog.shared.record(.session, message, [
            "session": sessionID.uuidString,
            "checkout": pending.checkoutPath,
            "authority_basis": pending.authorityBasis.rawValue,
            "reason": pending.reason,
            "detail": detail
        ])
    }
}

private extension SessionCheckoutStoreMoveResult {
    var didPersist: Bool {
        switch self {
        case .moved, .unchanged: return true
        case .sessionNotFound, .persistenceRefused: return false
        }
    }
}
