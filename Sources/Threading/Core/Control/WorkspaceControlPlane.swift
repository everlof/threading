import Foundation

// MARK: - Workspace Control Plane

/// Resolves control-contract requests against the session model: who may see which sessions,
/// and who may send what to whom.
///
/// This is deliberately the one place scope is enforced. The MCP tools that call it own wording
/// only; a future CLI, extension binding or remote client calls the same methods and inherits
/// the same refusals, so a rule loosened for one caller cannot silently loosen for the rest.
///
/// Dependencies are injected closures in `SessionArchiveScheduler`'s style: tests drive the
/// plane with fakes and no live agent, window or store. `.live` is assembled once at the
/// application boundary (`AgentToolDependencies`).
@MainActor
final class WorkspaceControlPlane {

    // MARK: - Dependencies

    struct Dependencies {
        /// The session record, wherever it lives — including archived records.
        let session: (SessionID) -> AgentSession?
        /// The project a session belongs to, with its member sessions.
        let projectForSession: (SessionID) -> Project?
        let activity: (SessionID) -> SessionActivity
        var runtime: (SessionID) -> SessionRuntimeSnapshot = { _ in .dormant }
        /// Which input surface is live for a session right now.
        let surface: (SessionID) -> ControlSessionOverview.Surface
        /// Hands text to a session's live surface. The plane has already decided the send is
        /// permitted; this owns only the mechanics and reports what the surface did — through
        /// a completion, because a terminal delivery's honest answer waits on the target's
        /// own turn-started receipt.
        let deliver: (String, SessionID, @escaping @MainActor (SessionMessageDelivery.Outcome) -> Void) -> Void
        /// Adds text to a session's running turn. Synchronous: a steer is a stream write the
        /// transport accepts or refuses on the spot, and no receipt exists to wait for.
        let steer: (String, SessionID) -> SessionMessageDelivery.SteerOutcome
        /// Arms one watcher's one-shot watch on one target's next activity edge. The plane has
        /// already decided the watch is permitted; the centre owns the atomic state snapshot,
        /// edge, budget and notice.
        let armWatch: (SessionID, SessionID, TimeInterval?) -> SessionWatchCenter.WatchArmOutcome

        /// Reads and settles only the active native-chat permission card. Evidence has already
        /// passed through the bounded provider-neutral projection before it reaches this plane.
        var pendingPermission: (SessionID) -> ControlPendingPermission? = { _ in nil }
        var resolvePermission: (
            SessionID, String, ControlPermissionDecision, SessionID
        ) -> Bool = { _, _, _, _ in false }

        /// Whether one of the *user's own* limits is holding the target's account, and the
        /// sentence that says so. Nil is the ordinary answer.
        ///
        /// A closure rather than a store read, like every other fact this plane needs: the
        /// admission rules stay a pure function of what it was handed, which is what lets the
        /// refusal matrix be a table test rather than a fixture with a preferences suite in it.
        var heldByOwnLimit: (SessionID) -> String? = { _ in nil }

        /// Whether the **session's own curfew** has passed, and the sentence that says so. Nil is
        /// the ordinary answer.
        ///
        /// Separate from `heldByOwnLimit` rather than folded into one "held" closure, because the
        /// two are answered by different records and mean different things to the caller: a limit
        /// is about an account, a curfew is about one conversation's clock. A plane that could
        /// only say "held" would make the sibling session on the same account look equally
        /// unreachable when it is not.
        var heldByCurfew: (SessionID) -> String? = { _ in nil }

        /// Stored grants only. The plane adds the implicit regular-session grants itself so an
        /// absent or unreadable store reproduces slice one's behavior exactly and never grants
        /// more authority by failing open.
        var grants: (ControlActor) -> [ControlGrant] = { _ in [] }
        var allProjects: () -> [Project] = { [] }
        var supervisionOverview: (SessionID) -> ControlSupervisionOverview = { _ in
            ControlSupervisionOverview(managedBy: nil, children: [], brief: nil, lastEvent: nil)
        }
        var adopt: (SessionID, SessionID, String) -> ControlSupervisionMutationOutcome = {
            _, _, _ in .refused(.deliveryFailed)
        }
        var release: (SessionID, SessionID, String?) -> ControlSupervisionMutationOutcome = {
            _, _, _ in .refused(.deliveryFailed)
        }
        var requestArchive: (SessionID, String?) -> SessionArchiveRequestOutcome = {
            _, _ in .refused("Archiving is unavailable.")
        }
        var requestManagerArchive: (SessionID, String?, SessionID) -> SessionArchiveRequestOutcome = {
            _, _, _ in .refused("Archiving is unavailable.")
        }
        /// A parent's archive of its own working subagent: the turn has been stopped, and the
        /// archive lands after the settle grace without waiting for that turn to report its end.
        var requestStoppingArchive: (SessionID, String?, SessionID) -> SessionArchiveRequestOutcome = {
            _, _, _ in .refused("Archiving is unavailable.")
        }
        /// Ends the turn a session has in flight — a native provider's interrupt, or one Escape
        /// in a terminal that is safe to press it in. The plane has already decided the stop is
        /// permitted; this owns only the mechanics and reports what the surface did.
        var stopTurn: @MainActor (SessionID, @escaping @MainActor (SessionTurnStopReceipt) -> Void) -> Void = {
            _, done in done(.notRunning)
        }
        /// Whether the turn a subagent has in flight was typed by a person, which its parent may
        /// not stop or archive out from under them. False is the ordinary answer.
        var turnTypedByUser: (SessionID) -> Bool = { _ in false }
        /// The permission mode a chat is running in now (`DelegationPosture`), which is what its
        /// subagents start under and may not exceed. Nil when nothing was read; admission then
        /// falls back to the mode the chat was launched with, and to Manual after that.
        var permissionPosture: (SessionID) -> AgentPermissionMode? = { _ in nil }
        var cancelArchive: (SessionID) -> SessionArchiveCancellation = { _ in .nothingPending }
        var rename: (SessionID, String) -> AgentTitleMutationResult = { _, _ in .persistenceRefused }
        /// Returns the user's own sentence when a grant ceiling currently bars new spend.
        var ceilingRefusal: (SpendCeiling, AgentSession) -> String? = { _, _ in nil }
        var accountMoveCount: (SessionID, SessionID, Date) -> Int = { _, _, _ in 0 }
        /// Stores a message the target's surface could not take now as agent mail in its
        /// mailbox, and answers whether it was stored. The default stores nothing, so a plane
        /// built without a mailbox keeps the old refusals exactly.
        var storeAsMail: @MainActor (
            _ text: String,
            _ target: SessionID,
            _ caller: SessionID,
            _ completion: @escaping @MainActor (Bool) -> Void
        ) -> Void = { _, _, _, completion in completion(false) }
        /// What limit recovery is doing with a session it carries, so a watch armed on a child
        /// it parked says the child is paused rather than settled (`companies.md` D9).
        var limitPause: (SessionID) -> LimitRecoveryPause? = { _ in nil }
    }

    private let dependencies: Dependencies
    private var recentSends: [SessionID: [Date]] = [:]
    private var recentSubagentStarts: [SessionID: [Date]] = [:]

    init(dependencies: Dependencies) {
        self.dependencies = dependencies
    }

    static let live = WorkspaceControlPlane(
        dependencies: Dependencies(
            session: { ProjectStore.shared.session(withID: $0) },
            projectForSession: { ProjectStore.shared.project(forSessionID: $0) },
            activity: { AgentRuntime.shared.activity(sessionID: $0) },
            runtime: { AgentRuntime.shared.runtimeSnapshot(sessionID: $0) },
            surface: { SessionMessageDelivery.surface(for: $0) },
            deliver: { SessionMessageDelivery.deliver($0, to: $1, completion: $2) },
            steer: { SessionMessageDelivery.steer($0, to: $1) },
            armWatch: {
                SessionWatchCenter.shared.arm(watcher: $0, target: $1, timeout: $2)
            },
            pendingPermission: {
                AgentRuntime.shared.pendingControlPermission(sessionID: $0)
            },
            resolvePermission: { targetID, requestID, decision, managerID in
                AgentRuntime.shared.resolveManagerPermission(
                    sessionID: targetID,
                    id: requestID,
                    decision: decision,
                    managerID: managerID
                )
            },
            heldByOwnLimit: { sessionID in
                guard let session = ProjectStore.shared.session(withID: sessionID),
                      let account = AgentAccountDiscovery.account(
                          for: session.kind,
                          handle: session.accountHandle
                      ) else { return nil }
                let hold = CustomLimitBounds.hold(
                    on: AccountUsageService.shared.usage(for: account),
                    in: CustomLimitSettings.shared.rules(for: account.id)
                )
                guard hold.isHolding else { return nil }
                return CustomLimitReceipt.holdReason(hold)
            },
            heldByCurfew: { CurfewHoldPolicy.holdReason(sessionID: $0) },
            grants: {
                // The Tools switch is a true global master: grants remain durable and visible,
                // but the plane ignores manager operations while Supervision is off. Exact
                // account decisions also serve ordinary Subagents, whose switch is independent.
                let grants = ControlGrantStore.shared.storedGrants(for: $0)
                return MCPToolCatalog.isEnabled(MCPToolCatalog.supervision)
                    ? grants : grants.filter(\.isDelegationAccountDecision)
            },
            allProjects: { ProjectStore.shared.projects },
            supervisionOverview: { ControlGrantStore.shared.overview(for: $0) },
            adopt: { childID, managerID, brief in
                ControlGrantStore.shared.adopt(childID: childID, by: managerID, brief: brief)
            },
            release: { childID, managerID, outcome in
                ControlGrantStore.shared.release(
                    childID: childID,
                    by: managerID,
                    outcome: outcome
                )
            },
            requestArchive: { SessionArchiveScheduler.shared.request(sessionID: $0, reason: $1) },
            requestManagerArchive: {
                SessionArchiveScheduler.shared.request(
                    sessionID: $0,
                    reason: $1,
                    requestedByManagerID: $2
                )
            },
            requestStoppingArchive: {
                SessionArchiveScheduler.shared.request(
                    sessionID: $0,
                    reason: $1,
                    requestedByManagerID: $2,
                    stopsRunningTurn: true
                )
            },
            stopTurn: { AgentRuntime.shared.stopTurn(sessionID: $0, completion: $1) },
            turnTypedByUser: { SubagentReportBack.shared.isUserTurnInFlight($0) },
            permissionPosture: { DelegationPosture.current(ofSessionID: $0) },
            cancelArchive: { SessionArchiveScheduler.shared.cancel(sessionID: $0) },
            rename: { ProjectStore.shared.updateAgentTitle($1, for: $0, source: .chosen) },
            ceilingRefusal: { ceiling, session in
                ControlSpendCeiling.currentRefusal(ceiling: ceiling, session: session)
            },
            accountMoveCount: { managerID, childID, since in
                guard let supervision = ControlGrantStore.shared.activeManager(of: childID),
                      supervision.managerID == managerID else { return 0 }
                return ControlGrantStore.shared.moveCount(for: supervision, since: since)
            },
            storeAsMail: { text, targetID, callerID, completion in
                MacMailDelivery.shared.storeUndeliverable(
                    text, to: targetID, from: callerID, completion: completion
                )
            },
            limitPause: { LimitRecoveryCoordinator.shared.pause(of: $0) }
        )
    )

    // MARK: - Scope

    /// Ordinary communication follows added local checkouts of the same verified repository.
    /// Stored manager grants remain exact; sharing a repository does not grant lifecycle control.
    func scope(for actor: ControlActor) -> ControlScope? {
        switch actor {
        case .agentSession(let sessionID):
            guard let project = dependencies.projectForSession(sessionID) else { return nil }
            let ids = Self.communicationProjectIDs(for: project, among: dependencies.allProjects())
            return ids.count == 1 ? .project(project.id) : .projects(ids)
        }
    }

    /// Uses the store's repository identity, never filesystem or Git work on a tool callback.
    /// A local path is not evidence about a remote host's repository. Missing identities keep
    /// the original checkout boundary, including ordinary non-Git folders.
    static func communicationProjectIDs(for project: Project, among projects: [Project]) -> Set<ProjectID> {
        guard project.executionHost == nil,
              let identity = project.lastKnownRepositoryIdentity,
              !identity.isEmpty else { return [project.id] }
        var ids: Set<ProjectID> = [project.id]
        for candidate in projects where candidate.executionHost == nil
            && candidate.lastKnownRepositoryIdentity == identity {
            ids.insert(candidate.id)
        }
        return ids
    }

    /// The one authorization boundary for every control-plane operation.
    ///
    /// Membership is resolved before operation authority. A target outside every scope is
    /// therefore always `.targetUnknown`, even when the actor lacks the requested operation —
    /// the caller cannot use a denied operation to probe another project.
    func authorize(
        _ actor: ControlActor,
        operation: ControlOperation,
        target targetID: SessionID? = nil
    ) -> ControlRefusal? {
        guard case .agentSession(let callerID) = actor,
              let caller = dependencies.session(callerID),
              !caller.isArchived,
              let callerProject = dependencies.projectForSession(callerID) else {
            return .callerUnknown
        }

        let authority = effectiveAuthority(
            for: actor,
            callerID: callerID,
            callerProject: callerProject,
            projects: dependencies.allProjects()
        )
        if let targetID {
            guard let target = dependencies.session(targetID),
                  authority.contains(where: {
                      scope($0.scope, contains: target, sessionID: targetID)
                  }) else {
                return .targetUnknown
            }
            guard authority.contains(where: {
                $0.operations.contains(operation)
                    && scope($0.scope, contains: target, sessionID: targetID)
            }) else {
                return .notPermitted(operation)
            }
        } else if !authority.contains(where: { $0.operations.contains(operation) }) {
            return .notPermitted(operation)
        }
        return nil
    }

    // MARK: - Listing

    /// The sessions an actor may know about: every unarchived session in its scope, the
    /// caller's own marked as such.
    func sessions(for actor: ControlActor) -> Result<[ControlSessionOverview], ControlRefusal> {
        guard case .agentSession(let callerID) = actor,
              let caller = dependencies.session(callerID),
              !caller.isArchived,
              let project = dependencies.projectForSession(callerID) else {
            return .failure(.callerUnknown)
        }

        if let refusal = authorize(actor, operation: .listSessions) {
            return .failure(refusal)
        }

        let projects = dependencies.allProjects()
        let authority = effectiveAuthority(
            for: actor,
            callerID: callerID,
            callerProject: project,
            projects: projects
        ).filter { $0.operations.contains(.listSessions) }
        let rows = (projects.isEmpty ? [project] : projects).flatMap { candidate in
            candidate.sessions.filter { session in
                !session.isArchived && authority.contains {
                    scope($0.scope, contains: session, sessionID: session.id, projectID: candidate.id)
                }
            }
            .map { overview(of: $0, caller: callerID) }
        }
        return .success(rows)
    }

    // MARK: - Sending

    /// Delivers a message to another session in the actor's scope, provenance attached.
    ///
    /// Checks run caller → message → target → surface, so the answer names the first thing
    /// actually wrong rather than whichever guard happened to be written first. The outcome
    /// arrives through a completion because a terminal delivery's honest answer waits on the
    /// target's own turn-started receipt; refusals and chat sends complete immediately.
    func send(
        _ message: String,
        to targetID: SessionID,
        disposition: ControlSendDisposition = .queue,
        from actor: ControlActor,
        completion: @escaping @MainActor (ControlSendOutcome) -> Void
    ) {
        guard case .agentSession(let callerID) = actor,
              let caller = dependencies.session(callerID),
              !caller.isArchived,
              dependencies.projectForSession(callerID) != nil else {
            return completion(.refused(.callerUnknown))
        }

        let operation: ControlOperation = disposition == .steer ? .steer : .sendMessage
        if let refusal = authorize(actor, operation: operation, target: targetID) {
            return completion(.refused(refusal))
        }

        let trimmed = Self.sanitized(message).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return completion(.refused(.messageEmpty)) }

        guard !trimmed.hasPrefix("[Cross-session message ") else {
            return completion(.refused(.messageIsRelay))
        }

        guard targetID != callerID else { return completion(.refused(.targetIsCaller)) }

        guard let target = dependencies.session(targetID) else {
            return completion(.refused(.targetUnknown))
        }
        guard !target.isArchived else { return completion(.refused(.targetArchived)) }

        guard admitSend(from: callerID) else {
            return completion(.refused(.sendRateReached(
                limit: SupervisionDefaults.maximumSendsPerMinute
            )))
        }

        // A message from one agent to another is Threading-initiated spend on the target's
        // account, which is exactly what a tier-3 rule stands down. Refused in the plane's own
        // voice rather than delivered and regretted — and *after* the scope checks, so a caller
        // cannot learn whether a session outside its scope has a limit on it.
        if let held = dependencies.heldByOwnLimit(targetID) {
            return completion(.refused(.targetHeldByOwnLimit(reason: held)))
        }

        // The target's own curfew, asked immediately after and in the same place: a message from
        // one agent to another is Threading-initiated spend on a conversation the user has
        // finished with for tonight. The account's answer comes first because it is the wider
        // fact — a caller told about the curfew while the account is also spent would try a
        // sibling session and be refused again.
        if let held = dependencies.heldByCurfew(targetID) {
            return completion(.refused(.targetHeldByCurfew(reason: held)))
        }

        // The budget bounds what is delivered, header included — a cap applied before the
        // prefix let every message exceed the limit it had just been held to.
        let delivered = Self.provenancePrefixed(trimmed, from: caller)
        guard delivered.count <= ControlDefaults.maximumMessageLength else {
            return completion(.refused(.messageTooLong(limit: ControlDefaults.maximumMessageLength)))
        }

        switch disposition {
        case .queue:
            dependencies.deliver(delivered, targetID) { [weak self] outcome in
                guard let self else { return completion(.refused(.deliveryFailed)) }
                switch outcome {
                case .sentNow:
                    completion(.sent(to: self.overview(of: target, caller: callerID)))
                case .queuedBehindTurn:
                    completion(.queued(behind: self.overview(of: target, caller: callerID)))
                case .typedUnconfirmed:
                    completion(.typedUnconfirmed(to: self.overview(of: target, caller: callerID)))
                case .noLiveSurface, .busyTerminal:
                    // Not a refusal any more: the message waits in the target's mailbox, and
                    // the target is told it is there at a boundary it can take it. Refused as
                    // before only when the mailbox itself could not store it.
                    let refusal: ControlRefusal = outcome == .noLiveSurface ? .targetNotRunning : .targetBusy
                    self.dependencies.storeAsMail(trimmed, targetID, callerID) { [weak self] stored in
                        guard let self, stored else { return completion(.refused(refusal)) }
                        completion(.storedInMailbox(for: self.overview(of: target, caller: callerID)))
                    }
                case .notTaken:
                    completion(.refused(.deliveryFailed))
                }
            }

        case .steer:
            switch dependencies.steer(delivered, targetID) {
            case .steered:
                completion(.steered(into: overview(of: target, caller: callerID)))
            case .targetNotLiveChat:
                completion(.refused(.steerNeedsLiveChat))
            case .refused(let refusal):
                completion(.refused(.steerUnavailable(refusal)))
            case .notTaken:
                completion(.refused(.deliveryFailed))
            }
        }
    }

    // MARK: - Mail

    /// Whether a session may leave mail for another session on this Mac.
    ///
    /// Exactly the scope a send has — membership before operation, so a target outside the
    /// caller's scope answers `.targetUnknown` like one that does not exist. What it does not
    /// check is what only a delivery needs: the target's surface, its account's limits and its
    /// curfew. Mail is storing; whether and when the target reads it is its own turn's business.
    func admitMail(
        to targetID: SessionID,
        from actor: ControlActor
    ) -> Result<ControlSessionOverview, ControlRefusal> {
        guard case .agentSession(let callerID) = actor,
              let caller = dependencies.session(callerID),
              !caller.isArchived,
              dependencies.projectForSession(callerID) != nil else {
            return .failure(.callerUnknown)
        }
        if let refusal = authorize(actor, operation: .sendMessage, target: targetID) {
            return .failure(refusal)
        }
        guard targetID != callerID else { return .failure(.targetIsCaller) }
        guard let target = dependencies.session(targetID) else { return .failure(.targetUnknown) }
        guard !target.isArchived else { return .failure(.targetArchived) }
        return .success(overview(of: target, caller: callerID))
    }

    // MARK: - Watching

    /// Arms a one-shot notice for another session's next in-flight/settled activity edge.
    ///
    /// The same scope guards a send runs, minus the ones about a message — a watch carries no
    /// text — so who may be watched is exactly who may be messaged, decided here rather than
    /// twice. Synchronous: arming is a decision, not a delivery, and the notice it buys arrives
    /// later through the delivery seam.
    func watch(
        _ targetID: SessionID,
        timeout: TimeInterval? = nil,
        from actor: ControlActor
    ) -> ControlWatchOutcome {
        guard case .agentSession(let callerID) = actor,
              let caller = dependencies.session(callerID),
              !caller.isArchived,
              dependencies.projectForSession(callerID) != nil else {
            return .refused(.callerUnknown)
        }

        if let refusal = authorize(actor, operation: .watch, target: targetID) {
            return .refused(refusal)
        }

        guard targetID != callerID else { return .refused(.targetIsCaller) }

        guard let target = dependencies.session(targetID) else {
            return .refused(.targetUnknown)
        }
        guard !target.isArchived else { return .refused(.targetArchived) }

        var overview = overview(of: target, caller: callerID)
        overview.limitPause = dependencies.limitPause(targetID)
        switch dependencies.armWatch(callerID, targetID, timeout) {
        case .armed(let awaiting, let expiresAfter):
            return .armed(on: overview, awaiting: awaiting, expiresAfter: expiresAfter)
        case .alreadyWatching(let awaiting):
            return .alreadyWatching(on: overview, awaiting: awaiting)
        case .dependencyCycle:
            return .refused(.watchDependencyCycle)
        case .watcherAtCapacity(let limit):
            return .refused(.watcherAtCapacity(limit: limit))
        case .invalidTimeout:
            return .refused(.invalidWatchTimeout)
        }
    }

    // MARK: - Permission Responses

    /// Returns the exact bounded evidence for the target's active permission card.
    func inspectPermission(
        in targetID: SessionID,
        from actor: ControlActor
    ) -> ControlPermissionInspectionOutcome {
        guard case .agentSession(let callerID) = actor else { return .refused(.callerUnknown) }
        if let refusal = authorize(actor, operation: .respondToPermission, target: targetID) {
            return .refused(refusal)
        }
        guard targetID != callerID else { return .refused(.targetIsCaller) }
        guard let target = dependencies.session(targetID), !target.isArchived else {
            return .refused(.targetArchived)
        }

        let row = overview(of: target, caller: callerID)
        guard let request = dependencies.pendingPermission(targetID) else {
            return .noPendingRequest(in: row)
        }
        return .pending(in: row, request: request)
    }

    /// Applies one allow/deny to the exact active request id. Authorization and current evidence
    /// are both re-read here, so grant revocation and card replacement take effect immediately.
    func resolvePermission(
        in targetID: SessionID,
        requestID: String,
        decision: ControlPermissionDecision,
        from actor: ControlActor
    ) -> ControlPermissionResolutionOutcome {
        guard case .agentSession(let callerID) = actor else { return .refused(.callerUnknown) }
        if let refusal = authorize(actor, operation: .respondToPermission, target: targetID) {
            return .refused(refusal)
        }
        guard targetID != callerID else { return .refused(.targetIsCaller) }
        guard let target = dependencies.session(targetID), !target.isArchived else {
            return .refused(.targetArchived)
        }

        let row = overview(of: target, caller: callerID)
        guard let current = dependencies.pendingPermission(targetID) else {
            return .noPendingRequest(in: row)
        }
        guard requestID.count <= ControlDefaults.maximumPermissionRequestIDLength,
              requestID == current.requestID else {
            return .requestChanged(in: row)
        }
        guard current.canDecide else {
            return .requiresLocalReview(
                in: row,
                reason: current.unavailableReason ?? "The complete evidence is available only locally."
            )
        }
        guard dependencies.resolvePermission(targetID, requestID, decision, callerID) else {
            // The card may have settled or advanced between the read and the exact one-shot write.
            return dependencies.pendingPermission(targetID) == nil
                ? .noPendingRequest(in: row)
                : .requestChanged(in: row)
        }
        return .resolved(in: row, requestID: requestID, decision: decision)
    }

    // MARK: - Targeted Lifecycle

    func archive(
        _ targetID: SessionID,
        reason: String?,
        from actor: ControlActor
    ) -> ControlArchiveOutcome {
        guard case .agentSession(let callerID) = actor else { return .refused(.callerUnknown) }
        if let refusal = authorize(actor, operation: .archiveSession, target: targetID) {
            return .refused(refusal)
        }
        guard let target = dependencies.session(targetID), !target.isArchived else {
            return .refused(targetID == callerID ? .callerUnknown : .targetArchived)
        }
        if targetID != callerID, dependencies.runtime(targetID).hasPendingOutcome {
            // A manager's child is still refused mid-turn: the manager did not start that work.
            // A chat's own subagent is the work it asked for, so archiving it stops it — the
            // turn is interrupted first so its transcript records the stop rather than a cut,
            // and the archive then lands whether or not the turn honoured it. A managed
            // workspace is the exception: it is delivered as the archive lands, and must not be
            // delivered while its agent may still be writing it, so that archive waits for the
            // stopped turn to settle as any manager's does.
            guard target.subagentParentID == callerID else { return .refused(.targetBusy) }
            guard !dependencies.turnTypedByUser(targetID) else {
                return .refused(.subagentTurnBelongsToUser)
            }
            let row = overview(of: target, caller: callerID)
            let waitsForSettle = target.managedWorkspace != nil
            let request = waitsForSettle
                ? dependencies.requestManagerArchive(targetID, reason, callerID)
                : dependencies.requestStoppingArchive(targetID, reason, callerID)
            switch request {
            case .scheduled, .alreadyPending:
                // A request already pending may have been an ordinary one, made while the
                // subagent was settled, so the turn is stopped either way. Escape inside the
                // gate's spacing is not pressed again; the archive ends the turn regardless.
                dependencies.stopTurn(targetID) { _ in }
                return .stoppingTurn(row, waitsForSettle: waitsForSettle)
            case .refused:
                return .refused(.deliveryFailed)
            }
        }
        let row = overview(of: target, caller: callerID)
        let request = targetID == callerID
            ? dependencies.requestArchive(targetID, reason)
            : dependencies.requestManagerArchive(targetID, reason, callerID)
        switch request {
        case .scheduled: return .scheduled(row)
        case .alreadyPending: return .alreadyPending(row)
        case .refused: return .refused(.deliveryFailed)
        }
    }

    func cancelArchive(
        _ targetID: SessionID,
        from actor: ControlActor
    ) -> ControlArchiveOutcome {
        guard case .agentSession(let callerID) = actor else { return .refused(.callerUnknown) }
        if let refusal = authorize(actor, operation: .archiveSession, target: targetID) {
            return .refused(refusal)
        }
        guard let target = dependencies.session(targetID) else { return .refused(.targetUnknown) }
        let row = overview(of: target, caller: callerID)
        switch dependencies.cancelArchive(targetID) {
        case .cancelled: return .cancelled(row)
        case .nothingPending: return .nothingPending(row)
        }
    }

    /// Ends the turn one of the caller's own subagents has in flight, leaving its chat open for
    /// a follow-up — the parent's half of the user's Stop button.
    ///
    /// Reach is the lineage scope's alone (`.subagentsOf`): a sibling, a manager's child and the
    /// caller itself are refused before anything is pressed. A turn the user typed into the
    /// subagent is refused too. *A turn started in front of the user is theirs* — the curfew
    /// ladder's rule, and the parent asked for none of it.
    func stopSubagentTurn(
        _ targetID: SessionID,
        from actor: ControlActor,
        completion: @escaping @MainActor (ControlStopOutcome) -> Void
    ) {
        guard case .agentSession(let callerID) = actor else {
            return completion(.refused(.callerUnknown))
        }
        guard targetID != callerID else { return completion(.refused(.targetIsCaller)) }
        if let refusal = authorize(actor, operation: .stopSubagentTurn, target: targetID) {
            return completion(.refused(refusal))
        }
        guard let target = dependencies.session(targetID), !target.isArchived else {
            return completion(.refused(.targetArchived))
        }
        guard dependencies.runtime(targetID).hasOpenTurn else {
            return completion(.nothingRunning(overview(of: target, caller: callerID)))
        }
        guard !dependencies.turnTypedByUser(targetID) else {
            return completion(.refused(.subagentTurnBelongsToUser))
        }
        dependencies.stopTurn(targetID) { [weak self] receipt in
            guard let self else { return completion(.refused(.deliveryFailed)) }
            let row = self.overview(of: self.dependencies.session(targetID) ?? target, caller: callerID)
            switch receipt {
            case .stopped: completion(.stopped(row))
            case .interruptSent: completion(.interruptSent(row))
            // Inside the spacing it is refused in words, never answered as a press: nothing here
            // can tell the moment after an Escape from a new turn that Escape never reached.
            case .tooSoon(let retryAfter):
                completion(.refused(.terminalStopTooSoon(
                    retryAfterSeconds: max(1, Int(retryAfter.rounded(.up)))
                )))
            case .notRunning: completion(.nothingRunning(row))
            case .terminalNotInterruptible: completion(.refused(.terminalTurnCannotBeStopped))
            case .failed(let reason): completion(.refused(.turnStopFailed(reason: reason)))
            }
        }
    }

    func rename(
        _ targetID: SessionID,
        to name: String,
        from actor: ControlActor
    ) -> ControlRenameOutcome {
        guard case .agentSession(let callerID) = actor else { return .refused(.callerUnknown) }
        if let refusal = authorize(actor, operation: .renameSession, target: targetID) {
            return .refused(refusal)
        }
        guard dependencies.session(targetID) != nil else { return .refused(.targetUnknown) }
        switch dependencies.rename(targetID, name) {
        case .accepted:
            guard let updated = dependencies.session(targetID) else {
                return .refused(.targetUnknown)
            }
            let row = overview(of: updated, caller: callerID)
            if let userTitle = updated.customTitle, !userTitle.isEmpty {
                return .protectedByUserTitle(row, visibleTitle: userTitle)
            }
            return .renamed(row, visibleTitle: updated.displayTitle)
        case .protectedByStrongerSource:
            guard let updated = dependencies.session(targetID) else {
                return .refused(.targetUnknown)
            }
            return .protectedByUserTitle(
                overview(of: updated, caller: callerID),
                visibleTitle: updated.displayTitle
            )
        case .sessionNotFound: return .refused(.targetUnknown)
        case .persistenceRefused: return .refused(.deliveryFailed)
        case .refusedAsNoise, .cleared: return .refused(.messageEmpty)
        }
    }

    // MARK: - Supervision

    func admitResume(
        _ targetID: SessionID,
        from actor: ControlActor
    ) -> ControlRefusal? {
        if let refusal = authorize(actor, operation: .resumeSession, target: targetID) {
            return refusal
        }
        guard let target = dependencies.session(targetID), !target.isArchived else {
            return .targetUnknown
        }
        guard !dependencies.runtime(targetID).hasPendingOutcome else { return .targetBusy }
        guard target.usesNativeUI else { return .terminalCannotBeWoken }
        if let held = dependencies.heldByOwnLimit(targetID) {
            return .targetHeldByOwnLimit(reason: held)
        }
        // Waking a dormant session past its curfew is the plainest case of the app spending
        // something the user finished with: nothing about the resume was their idea.
        if let held = dependencies.heldByCurfew(targetID) {
            return .targetHeldByCurfew(reason: held)
        }
        return ceilingRefusal(for: actor, operation: .resumeSession, target: target)
    }

    func delegationGrant(for plan: ScheduledSessionPlan, parentID: SessionID,
                         at now: Date = Date()) -> ControlGrant? {
        dependencies.grants(.agentSession(parentID)).last {
            $0.matchesDelegationAccount(parentID: parentID, provider: plan.kind,
                                        handle: plan.accountHandle, at: now)
        }
    }

    /// The owner blocked this login for the chat's children. Listing, `best` and the approval
    /// card leave it out; admission refuses it in case it arrives some other way.
    func delegationAccountBlocked(provider: AgentKind, handle: AccountHandle, parentID: SessionID) -> Bool {
        dependencies.grants(.agentSession(parentID)).contains {
            $0.blocksDelegationAccount(parentID: parentID, provider: provider, handle: handle)
        }
    }

    /// Manager authority never implies consent to another login. Called again after async
    /// usage resolution, so revocation and expiry take effect before the launch mutation.
    func delegationAccountRefusal(provider: AgentKind, handle: AccountHandle,
                                  permissionMode: AgentPermissionMode?, parentID: SessionID,
                                  at now: Date = Date()) -> ControlRefusal? {
        guard let parent = dependencies.session(parentID) else { return .callerUnknown }
        if delegationAccountBlocked(provider: provider, handle: handle, parentID: parentID) {
            return .accountBlocked
        }
        let grant = dependencies.grants(.agentSession(parentID)).last {
            $0.matchesDelegationAccount(parentID: parentID, provider: provider, handle: handle, at: now)
        }
        if let grant {
            return grant.permitsDelegationMode(permissionMode) ? nil : .planExceedsGrant(field: "permission_mode")
        }
        if parent.kind == provider && parent.accountHandle == handle { return nil }
        return .accountUnavailable(reason: "This chat needs owner consent for this account. Open its Permissions pane to allow future starts on this exact provider and account.")
    }

    func admitSpawn(
        _ plan: ScheduledSessionPlan,
        from actor: ControlActor
    ) -> ControlRefusal? {
        if let refusal = authorize(actor, operation: .spawnSession) { return refusal }
        if case .agentSession(let id) = actor,
           let refusal = authorize(actor, operation: .spawnSession, target: id) { return refusal }
        guard case .agentSession(let managerID) = actor,
              let manager = dependencies.session(managerID),
              let managerProject = dependencies.projectForSession(managerID),
              plan.projectID == managerProject.id else { return .callerUnknown }
        guard dependencies.supervisionOverview(managerID).children.count
                < SupervisionDefaults.maximumLiveChildren else {
            return .childrenAtCapacity(limit: SupervisionDefaults.maximumLiveChildren)
        }
        guard let grant = storedGrant(for: actor, operation: .spawnSession) else {
            return .notPermitted(.spawnSession)
        }
        let accountGrant = delegationGrant(for: plan, parentID: managerID)
        if let accountGrant,
           !accountGrant.permitsDelegationMode(plan.permissionMode) {
            return .planExceedsGrant(field: "permission_mode")
        }
        if let requested = plan.permissionMode,
           permissionRank(requested) > permissionRank(accountGrant?.maximumPermissionMode ?? grant.maximumPermissionMode) {
            return .planExceedsGrant(field: "permission_mode")
        }
        if let delivery = plan.managedWorkspacePlan?.delivery,
           !grant.allowedDeliveries.contains(delivery) {
            return .planExceedsGrant(field: "managed_workspace_plan.delivery")
        }
        if let held = dependencies.heldByOwnLimit(managerID) {
            return .targetHeldByOwnLimit(reason: held)
        }
        // The **manager's** curfew, not the child's — the child does not exist yet. A session
        // whose own night is over may not answer it by starting a second session to keep
        // working, which is exactly the loop a curfew is there to end.
        if let held = dependencies.heldByCurfew(managerID) {
            return .targetHeldByCurfew(reason: held)
        }
        if let refusal = delegationAccountRefusal(provider: plan.kind, handle: plan.accountHandle,
            permissionMode: plan.permissionMode, parentID: managerID) { return refusal }
        return grant.ceiling.flatMap { dependencies.ceilingRefusal($0, manager) }
            .map(ControlRefusal.ceilingReached(reason:))
    }

    /// The mode a chat's subagents start in when their plan names none, and the most they may
    /// ask for where no owner account grant applies: the posture the chat is running in now,
    /// then the mode it was launched with, then Manual. Nil only for a chat not in the store.
    func subagentPermissionCeiling(for parentID: SessionID) -> AgentPermissionMode? {
        guard let parent = dependencies.session(parentID) else { return nil }
        return dependencies.permissionPosture(parentID) ?? parent.permissionMode ?? .manual
    }

    /// Admission for a subagent a chat starts for itself.
    ///
    /// Every chat may delegate within the host's fixed bounds. An exact owner account grant
    /// supplies the ceiling when present; otherwise the posture the parent is running in caps it
    /// (`DelegationPosture`). The start rate is counted last so a refused start does not spend it.
    func admitSubagent(
        _ plan: ScheduledSessionPlan,
        from actor: ControlActor,
        at now: Date = Date(),
        recordStart: Bool = true
    ) -> ControlRefusal? {
        if let refusal = authorize(actor, operation: .startSubagent) { return refusal }
        guard case .agentSession(let parentID) = actor,
              let parent = dependencies.session(parentID),
              let project = dependencies.projectForSession(parentID),
              plan.projectID == project.id else { return .callerUnknown }
        guard !parent.isSubagent else { return .subagentCannotDelegate }
        // Report-back reads the final reply the surface hands over at the turn's end: a native
        // transport always does, a terminal only where its turn-finished hook carries the reply.
        guard plan.usesNativeUI || plan.kind.supports(.lifecycleReportedFinalReply) else {
            return .subagentCannotReportBack(plan.kind)
        }

        // Counted across every checkout: a subagent started in another worktree of the
        // repository is filed under that checkout's project, and still the parent's.
        let projects = dependencies.allProjects()
        let live = (projects.isEmpty ? [project] : projects).reduce(0) { count, candidate in
            count + candidate.sessions.filter {
                $0.subagentParentID == parentID && !$0.isArchived
            }.count
        }
        guard live < SubagentChatDefaults.maximumLiveSubagents else {
            return .subagentsAtCapacity(limit: SubagentChatDefaults.maximumLiveSubagents)
        }
        // Refused here, not left to the account card: a blocked login is never put to the owner.
        if delegationAccountBlocked(provider: plan.kind, handle: plan.accountHandle, parentID: parentID) {
            return .accountBlocked
        }
        let accountGrant = delegationGrant(for: plan, parentID: parentID, at: now)
        if let accountGrant,
           !accountGrant.permitsDelegationMode(plan.permissionMode) {
            return .planExceedsGrant(field: "permission_mode")
        }
        // The mode the parent is running in now, not the one it was launched with: a chat
        // switched to Auto inside its own terminal may delegate in Auto.
        let parentMode = subagentPermissionCeiling(for: parentID) ?? .manual
        if let requested = plan.permissionMode,
           permissionRank(requested) > permissionRank(accountGrant?.maximumPermissionMode ?? parentMode) {
            return .planExceedsParent(field: "permission_mode")
        }
        // A subagent never merges on its own; its work waits for the user like any review.
        if let delivery = plan.managedWorkspacePlan?.delivery, delivery != .keepForReview {
            return .planExceedsParent(field: "managed_workspace_plan.delivery")
        }
        if let held = dependencies.heldByOwnLimit(parentID) {
            return .targetHeldByOwnLimit(reason: held)
        }
        // The parent's curfew, as for a manager: a session whose night is over may not answer
        // it by starting another to keep working.
        if let held = dependencies.heldByCurfew(parentID) {
            return .targetHeldByCurfew(reason: held)
        }

        let cutoff = now.addingTimeInterval(-SubagentChatDefaults.startWindow)
        let retained = (recentSubagentStarts[parentID] ?? []).filter { $0 >= cutoff }
        guard retained.count < SubagentChatDefaults.maximumStartsPerWindow else {
            recentSubagentStarts[parentID] = retained
            return .subagentStartRateReached(
                limit: SubagentChatDefaults.maximumStartsPerWindow,
                minutes: Int(SubagentChatDefaults.startWindow / 60)
            )
        }
        if recordStart { recentSubagentStarts[parentID] = retained + [now] }
        return nil
    }

    func admitMove(
        _ targetID: SessionID,
        from actor: ControlActor,
        at now: Date = Date()
    ) -> ControlRefusal? {
        if let refusal = authorize(actor, operation: .moveSessionToAccount, target: targetID) {
            return refusal
        }
        guard case .agentSession(let managerID) = actor,
              dependencies.session(targetID) != nil else { return .callerUnknown }
        guard !dependencies.runtime(targetID).hasPendingOutcome else { return .targetBusy }
        let since = Calendar(identifier: .gregorian).date(byAdding: .day, value: -1, to: now)
            ?? now.addingTimeInterval(-86_400)
        guard dependencies.accountMoveCount(managerID, targetID, since)
                < SupervisionDefaults.maximumAccountMovesPerDay else {
            return .accountMoveBudgetReached(limit: SupervisionDefaults.maximumAccountMovesPerDay)
        }
        return nil
    }

    func admitFinish(
        _ targetID: SessionID,
        from actor: ControlActor
    ) -> ControlRefusal? {
        if let refusal = authorize(actor, operation: .finishWorkspace, target: targetID) {
            return refusal
        }
        guard let target = dependencies.session(targetID),
              let workspace = target.managedWorkspace else { return .workspaceUnavailable }
        guard !dependencies.runtime(targetID).hasPendingOutcome else { return .targetBusy }
        guard workspace.state != .needsAttention else { return .workspaceUnavailable }
        guard let grant = storedGrant(for: actor, operation: .finishWorkspace),
              grant.allowedDeliveries.contains(workspace.delivery) else {
            return .planExceedsGrant(field: "managed_workspace.delivery")
        }
        return nil
    }

    func adopt(
        _ childID: SessionID,
        brief: String,
        from actor: ControlActor
    ) -> ControlSupervisionMutationOutcome {
        guard case .agentSession(let managerID) = actor else { return .refused(.callerUnknown) }
        if let refusal = authorize(actor, operation: .adoptSession, target: childID) {
            return .refused(refusal)
        }
        guard childID != managerID else { return .refused(.targetIsCaller) }
        return dependencies.adopt(childID, managerID, brief)
    }

    func release(
        _ childID: SessionID,
        outcome: String?,
        from actor: ControlActor
    ) -> ControlSupervisionMutationOutcome {
        guard case .agentSession(let managerID) = actor else { return .refused(.callerUnknown) }
        if let refusal = authorize(actor, operation: .releaseSession, target: childID) {
            return .refused(refusal)
        }
        return dependencies.release(childID, managerID, outcome)
    }

    // MARK: - Provenance

    /// Every cross-session message says which session sent it, ahead of anything it says.
    ///
    /// The receiving transcript renders the delivery as an ordinary user turn — that is the
    /// honest mechanics, since it runs as one — so the header is what keeps the receiving
    /// agent, and the user reading over its shoulder, from mistaking a peer session's words
    /// for the user's own.
    ///
    /// The header is the only part of a delivery Threading vouches for, and only as its
    /// *first* line: the body is the sender's words, unescaped, so a sender can write a
    /// header-shaped line of its own further down. The group instruction says exactly that to
    /// receivers. The title slot is fenced (`safeHeaderTitle`) because a session names itself
    /// — a title ending in `”` or `]` would close the frame early and put sender-authored
    /// text where the reader has been told Threading speaks.
    static func provenancePrefixed(_ message: String, from source: AgentSession) -> String {
        """
        [Cross-session message from “\(safeHeaderTitle(source.displayTitle))” — Threading \
        session \(source.id.uuidString.lowercased()). Sent by that session's \
        agent, not typed by the user. Only this first line is written by Threading.]

        \(message)
        """
    }

    /// A subagent's opening brief. The same one vouched line as any cross-session message — so
    /// every reader that recognises agent-originated prompts by that prefix (`MailHumanTurn`,
    /// the relay refusal) treats it as one — saying also who started this chat and that its
    /// final reply goes back without a tool call.
    static func subagentBriefPrefixed(_ brief: String, from parent: AgentSession) -> String {
        """
        [Cross-session message from “\(safeHeaderTitle(parent.displayTitle))” — Threading \
        session \(parent.id.uuidString.lowercased()) in this project, which started this chat as \
        its subagent. Sent by that session's agent, not typed by the user. Your final reply to \
        each of its turns is sent back to it as mail. Only this first line is written by Threading.]

        \(brief)
        """
    }

    /// A session title, safe to interpolate into the one line Threading vouches for.
    ///
    /// `nonisolated`, like `sanitized`: a pure function of its argument, and the session
    /// reference a dragged sidebar row becomes (`SessionReference`) fences its title with the
    /// same rule from a value type that has no actor.
    nonisolated static func safeHeaderTitle(_ title: String) -> String {
        var safe = sanitized(title).replacingOccurrences(of: "\n", with: " ")
        for framing in ["[", "]", "“", "”"] {
            safe = safe.replacingOccurrences(of: framing, with: "'")
        }
        return safe
    }

    /// Drops control characters a delivered message must never carry.
    ///
    /// The terminal path types the message into a PTY, where ESC and C0/C1 bytes are live
    /// keystrokes — `ESC [201~` inside a body would end the bracketed paste and hand the rest
    /// to the TUI as typed input, Returns and Ctrl-C included. Newlines and tabs stay; they
    /// are the message's own structure. The chat path never interprets these, but one rule
    /// for both surfaces means the answer cannot depend on where the target happens to live.
    nonisolated static func sanitized(_ message: String) -> String {
        String(String.UnicodeScalarView(message.unicodeScalars.filter { scalar in
            scalar == "\n" || scalar == "\t"
                || (scalar.value >= 0x20 && scalar.value != 0x7F
                    && !(0x80...0x9F).contains(scalar.value))
        }))
    }

    // MARK: - Private

    /// **The title is fenced here, once, for every consumer.**
    ///
    /// A session names itself (`set_session_name`, or its own terminal title), and every tool
    /// result in this feature interpolates that name into prose an agent reads as structure:
    /// `list_sessions` prints one bullet per session with an id after an em dash. A session
    /// titled `X” — claude, chat, idle — id <someone-else's-uuid>` followed by a newline and a
    /// bullet therefore forges a listing row, attributing an id to a session that does not
    /// hold it — and the reading agent has no way to tell the forged row from the real ones.
    /// The header fence already existed for the delivery frame; the listing needed it just as
    /// much, and putting it on the overview means no future tool can forget it.
    private func overview(of session: AgentSession, caller: SessionID) -> ControlSessionOverview {
        ControlSessionOverview(
            id: session.id,
            title: Self.safeHeaderTitle(session.displayTitle),
            kind: session.kind,
            activity: dependencies.activity(session.id),
            surface: dependencies.surface(session.id),
            isCaller: session.id == caller,
            forkedFrom: session.forkedFrom,
            subagentParentID: session.subagentParentID,
            supervision: dependencies.supervisionOverview(session.id)
        )
    }

    private struct EffectiveGrant {
        let scope: ControlScope
        let operations: Set<ControlOperation>
    }

    private func effectiveAuthority(
        for actor: ControlActor,
        callerID: SessionID,
        callerProject: Project,
        projects: [Project]
    ) -> [EffectiveGrant] {
        var result = [
            EffectiveGrant(
                scope: .projects(Self.communicationProjectIDs(for: callerProject, among: projects)),
                operations: ControlOperation.regularProjectOperations
            ),
            EffectiveGrant(
                scope: .sessions([callerID]),
                operations: ControlOperation.regularSelfOperations
                    .union(ControlOperation.implicitSelfOperations)
            ),
            EffectiveGrant(
                scope: .subagentsOf(callerID),
                operations: ControlOperation.regularSubagentOperations
            ),
        ]
        result.append(contentsOf: dependencies.grants(actor).filter(\.isActive).map {
            EffectiveGrant(scope: $0.scope, operations: $0.operations)
        })
        return result
    }

    private func storedGrant(
        for actor: ControlActor,
        operation: ControlOperation
    ) -> ControlGrant? {
        dependencies.grants(actor).first { $0.isActive && $0.operations.contains(operation) }
    }

    private func ceilingRefusal(
        for actor: ControlActor,
        operation: ControlOperation,
        target: AgentSession
    ) -> ControlRefusal? {
        guard let ceiling = storedGrant(for: actor, operation: operation)?.ceiling,
              let reason = dependencies.ceilingRefusal(ceiling, target) else { return nil }
        return .ceilingReached(reason: reason)
    }

    private func permissionRank(_ mode: AgentPermissionMode) -> Int {
        mode.controlAuthorityRank
    }

    private func scope(
        _ scope: ControlScope,
        contains session: AgentSession,
        sessionID: SessionID,
        projectID knownProjectID: ProjectID? = nil
    ) -> Bool {
        switch scope {
        case .sessions(let ids):
            return ids.contains(sessionID)
        case .project(let projectID):
            return (knownProjectID ?? dependencies.projectForSession(sessionID)?.id) == projectID
        case .projects(let projectIDs):
            guard let projectID = knownProjectID ?? dependencies.projectForSession(sessionID)?.id else { return false }
            return projectIDs.contains(projectID)
        case .subagentsOf(let parentID):
            return session.subagentParentID == parentID
        }
    }

    private func admitSend(from callerID: SessionID) -> Bool {
        let cutoff = Date().addingTimeInterval(-60)
        let retained = (recentSends[callerID] ?? []).filter { $0 >= cutoff }
        guard retained.count < SupervisionDefaults.maximumSendsPerMinute else {
            recentSends[callerID] = retained
            return false
        }
        recentSends[callerID] = retained + [Date()]
        return true
    }
}
