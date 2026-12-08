import AppKit

// MARK: - Ending A Wait For The First Company Login Back

/// What happens when a wait across a company comes due (`companies.md` D8): every login of the
/// company was out, `LimitRecoveryCoordinator` filed the continuation for whichever came back
/// first, and that login is not the one the conversation is on. The conversation moves there
/// first, then continues.
///
/// **The wait's own send is the plan.** It carries the login to move to
/// (`ScheduledMessage.limitRecoveryAccountID`) and the window it waited for, so a relaunch in
/// between loses nothing: the stand-asides in `performScheduledSend` read that login rather than
/// the one the conversation is on, which is how a window that has not turned over yet re-arms the
/// wait instead of moving onto a login still out.
///
/// The move is the escape's own (`moveSessionWithoutConfirmation`, then the ordinary
/// continuation), never a second routine. It spent its hop of `LimitRecoveryBudget` when the wait
/// was decided; the move it makes now is that same hop, and a wait is hours long, so it cannot be
/// the seconds-long loop the budget exists to stop.
extension SessionCoordinator {

    // MARK: - Reading The Wait

    /// The login a limit-recovery continuation will be sent on, when that is not the
    /// conversation's own: the login its wait was for. Nil for every other send.
    func limitRecoveryDestination(of message: ScheduledMessage) -> AgentAccount? {
        guard message.purpose == .limitRecovery,
              let accountID = message.limitRecoveryAccountID,
              let sessionID = message.target.sessionID,
              let session = environment.projectStore.session(withID: sessionID),
              accountID.provider == session.kind,
              accountID.handle != session.accountHandle,
              let account = AgentAccountDiscovery.account(for: session.kind, handle: accountID.handle),
              account.id == accountID
        else { return nil }
        return account
    }

    // MARK: - Moving Before Continuing

    /// Takes a due wait whose login is not the conversation's own: moves there, then continues.
    /// Answers whether it took the send; one it did not take is delivered as any other.
    func moveBeforeLimitRecoveryContinuation(_ message: ScheduledMessage) -> Bool {
        guard message.purpose == .limitRecovery,
              let accountID = message.limitRecoveryAccountID,
              let sessionID = message.target.sessionID,
              let session = environment.projectStore.session(withID: sessionID),
              LimitRecoveryWait.movesFirst(
                  waitedFor: accountID,
                  current: AccountID(provider: session.kind, handle: session.accountHandle)
              )
        else { return false }

        guard let target = limitRecoveryDestination(of: message),
              SessionMigration.destinations(for: session).contains(where: { $0.id == accountID })
        else {
            endWait(
                message,
                sessionID: sessionID,
                because: "the login the wait was for is gone or switched off",
                sentence: L10n.string("The login it waited for is no longer available.")
            )
            return true
        }

        let model = LimitEscapeSuggestion.effectiveModel(for: session)
        // Forced, as every automatic move is: the reading that scheduled this is hours old, and
        // a cached number must not move somebody's conversation onto a login that is out again.
        AccountUsageService.shared.refresh(target, force: true) { [weak self] in
            Task {
                await self?.continueWaitMove(message, sessionID: sessionID, to: target, model: model)
            }
        }
        return true
    }

    // MARK: - Deciding Again When The Wait Comes Due

    /// Takes a company's wait as it comes due and decides it again across the company. Answers
    /// whether it took the send; one it did not take goes through the stand-asides as before.
    ///
    /// **The login the wait was for is read first, as filed.** Back, the conversation moves there
    /// and continues, or continues in place when that login is its own. **Still out, the whole
    /// boundary is tried again** before the wait is filed again or ends
    /// (`LimitRecoveryWait.redecide`): hours later another login of the company may have room, or
    /// come back sooner than the one first chosen. Every reading is forced for this decision and
    /// only a settled one counts, the fail-closed rule the wait was filed under. Waiting again
    /// spends the plain wait's re-arm allowance (`ScheduledResetPolicy`), counted across logins,
    /// so a company that never comes back ends the wait rather than filing it forever.
    ///
    /// **Only a chat its company still carries on.** A wait whose chat now answers wait, or stop,
    /// or whose login has left its company, keeps the wait it has and is read as before.
    func redecideCompanyWait(_ message: ScheduledMessage) -> Bool {
        guard message.isOwedLimitRecoveryContinuation,
              let sessionID = message.target.sessionID,
              let session = environment.projectStore.session(withID: sessionID),
              !session.isArchived,
              let current = AgentAccountDiscovery.account(
                  for: session.kind,
                  handle: session.accountHandle
              ),
              LimitRecoveryResolution.policy(
                  forSessionID: sessionID,
                  in: environment.projectStore
              ) == .resumeOnBestAccount
        else { return false }
        let destinations = SessionMigration.destinations(for: session)
        let boundary = LimitRecoveryBoundary.live(
            for: session,
            destinations: destinations,
            in: environment.projectStore
        )
        guard let company = boundary.company else { return false }

        let others = boundary.accounts(in: destinations)
        let model = LimitEscapeSuggestion.effectiveModel(for: session)
        let accounts = [current] + others
        var remaining = accounts.count
        for account in accounts {
            AccountUsageService.shared.refresh(account, force: true) { [weak self] in
                remaining -= 1
                guard remaining == 0 else { return }
                self?.decideCompanyWait(
                    message,
                    sessionID: sessionID,
                    current: current,
                    others: others,
                    pick: boundary.pick,
                    companyName: company.name,
                    model: model
                )
            }
        }
        return true
    }

    // MARK: - Private Methods

    private func decideCompanyWait(
        _ message: ScheduledMessage,
        sessionID: SessionID,
        current: AgentAccount,
        others: [AgentAccount],
        pick: ProjectAccountPick,
        companyName: String,
        model: String?
    ) {
        // Answered meanwhile: the user moved the chat, or the wait was cancelled under it.
        guard ScheduledMessageStore.shared[message.id] != nil,
              environment.projectStore.session(withID: sessionID)?.accountHandle == current.handle
        else {
            ScheduledMessageStore.shared.relinquish(message.id)
            return
        }

        let candidate: (AgentAccount) -> LimitEscapeRanking.Candidate = {
            LimitEscapeRanking.Candidate(
                accountID: $0.id,
                usage: LimitRecoveryCoordinator.settledUsageForRecovery(
                    from: AccountUsageService.shared.reading(for: $0)
                ),
                limits: CustomLimitSettings.shared.rules(for: $0.id)
            )
        }
        // The login it waited for, as filed: its own when it names none, nil when the one it
        // names is no longer a login this chat may move to.
        let waitedFor: AgentAccount? = message.limitRecoveryAccountID
            .map { id in others.first { $0.id == id } } ?? current
        if let waitedFor, LimitEscapeRanking.hasHeadroom(candidate(waitedFor), metering: model) {
            guard waitedFor.id != current.id else {
                return continueWaitInPlace(message, sessionID: sessionID)
            }
            Task { [weak self] in
                await self?.moveThenContinue(message, sessionID: sessionID, to: waitedFor, model: model)
            }
            return
        }

        let mayWaitAgain = ScheduledResetPolicy.current.shouldStandAside(
            alreadyRearmed: message.resetRearmCount,
            windowHasReset: false
        )
        let decision = LimitRecoveryWait.redecide(
            current: candidate(current),
            others: others.map(candidate),
            pick: pick,
            metering: model,
            mayWaitAgain: mayWaitAgain
        )
        environment.eventLog.record(.limitRecovery, "Company wait decided again", [
            "session": sessionID.uuidString,
            "waitedFor": message.limitRecoveryAccountID?.description ?? current.id.description,
            "decision": String(describing: decision)
        ])
        switch decision {
        case .continueInPlace:
            continueWaitInPlace(message, sessionID: sessionID)

        case .moveTo(let accountID):
            guard let target = others.first(where: { $0.id == accountID }) else {
                ScheduledMessageStore.shared.relinquish(message.id)
                return
            }
            Task { [weak self] in
                await self?.moveThenContinue(message, sessionID: sessionID, to: target, model: model)
            }

        case .waitAgain(let plan):
            let target = others.first { $0.id == plan.accountID } ?? current
            let dueAt = plan.resetsAt.addingTimeInterval(PresetDefaults.resetPadding)
            ScheduledMessageStore.shared.replace(message.id, with: message.rewaited(
                for: target.id == current.id ? nil : target.id,
                windowID: plan.windowID,
                until: dueAt
            ))
            ScheduledMessageStore.shared.relinquish(message.id)
            LimitEscapeSuggestionStore.shared.showReceipt(LimitRecoveryReceipt(
                sessionID: sessionID,
                kind: .waits(until: dueAt),
                companyName: companyName,
                fromName: AccountName.display(for: current),
                toName: AccountName.display(for: target),
                windowName: plan.windowName
            ))

        case .end:
            endWait(
                message,
                sessionID: sessionID,
                because: mayWaitAgain
                    ? "no login of the company has room or a known reset to wait for"
                    : "every login of the company is still out and the wait was filed again too often",
                sentence: L10n.format("Every %@ login is out.", companyName)
            )
        }
    }

    /// The conversation's own login has room again: the wait becomes a send due now, delivered
    /// as any due send is, the stand-asides for the user's own limits and a curfew included.
    private func continueWaitInPlace(_ message: ScheduledMessage, sessionID: SessionID) {
        let inPlace = message.continuingInPlace(at: Date())
        guard ScheduledMessageStore.shared.replace(message.id, with: inPlace) else {
            ScheduledMessageStore.shared.relinquish(message.id)
            return
        }
        environment.eventLog.record(.limitRecovery, "Company wait continues on its own login", [
            "session": sessionID.uuidString
        ])
        sendClaimedScheduledMessage(inPlace)
    }

    private func continueWaitMove(
        _ message: ScheduledMessage,
        sessionID: SessionID,
        to target: AgentAccount,
        model: String?
    ) async {
        let candidate = LimitEscapeRanking.Candidate(
            accountID: target.id,
            usage: LimitRecoveryCoordinator.settledUsageForRecovery(
                from: AccountUsageService.shared.reading(for: target)
            ),
            limits: CustomLimitSettings.shared.rules(for: target.id)
        )
        let mayWaitAgain = ScheduledResetPolicy.current.shouldStandAside(
            alreadyRearmed: message.resetRearmCount,
            windowHasReset: false
        )
        switch LimitRecoveryWait.dueStep(for: candidate, metering: model, mayWaitAgain: mayWaitAgain) {
        case .moveThenContinue:
            break
        case .waitAgain(let again):
            waitAgain(message, sessionID: sessionID, for: target, until: again)
            return
        case .end:
            endWait(
                message,
                sessionID: sessionID,
                because: "the login the wait was for is still out with no reset to wait for",
                sentence: L10n.format("%@ is still out of usage.", AccountName.display(for: target))
            )
            return
        }
        await moveThenContinue(message, sessionID: sessionID, to: target, model: model)
    }

    /// Moves to the login a due wait settled on, then continues: the escape's own move and the
    /// ordinary continuation after it.
    private func moveThenContinue(
        _ message: ScheduledMessage,
        sessionID: SessionID,
        to target: AgentAccount,
        model: String?
    ) async {
        // The send leaves the store before the move, never after: a move cancels every owed
        // continuation of the login it leaves, and a wait still standing when a move failed
        // would come due again at once and try the same move in a loop.
        guard ScheduledMessageStore.shared.complete(message.id) else {
            ScheduledMessageStore.shared.relinquish(message.id)
            return
        }
        let departure = environment.projectStore.session(withID: sessionID).flatMap {
            LimitSwitchDeparture.capture(for: $0, model: model)
        }
        environment.eventLog.record(.limitRecovery, "Waited-for login is back, moving there", [
            "session": sessionID.uuidString,
            "account": target.id.description,
            "company": departure?.company?.id.uuidString ?? ""
        ])

        guard await moveSessionWithoutConfirmation(sessionID, to: target, alertingOnFailure: false) else {
            environment.eventLog.record(.limitRecovery, "Waited-for move was refused", [
                "session": sessionID.uuidString,
                "account": target.id.description
            ])
            LimitRecoveryCoordinator.shared.noteAutomaticResumeFailed(
                for: sessionID,
                reason: "the conversation could not be moved to the login it waited for"
            )
            return
        }
        noteLimitSwitch(departure, to: target, sessionID: sessionID)
        scheduleContinuation(for: sessionID, account: target, trigger: .policy, departure: departure)
    }

    /// The login the wait was for is not back after all: its window turned over to a fresh one
    /// that is already well used, or the provider moved its reset. Waits again for its next
    /// known reset (`LimitRecoveryWait.dueStep` decided there is one, within the re-arm bound).
    private func waitAgain(
        _ message: ScheduledMessage,
        sessionID: SessionID,
        for target: AgentAccount,
        until again: LimitRecoveryWait.Plan
    ) {
        let dueAt = again.resetsAt.addingTimeInterval(PresetDefaults.resetPadding)
        ScheduledMessageStore.shared.replace(
            message.id,
            with: message.rescheduled(to: dueAt, countingRearm: true)
        )
        ScheduledMessageStore.shared.relinquish(message.id)
        environment.eventLog.record(.limitRecovery, "Waited-for login still out, waits again", [
            "session": sessionID.uuidString,
            "login": target.id.description,
            "window": again.windowName,
            "dueAt": ISO8601DateFormatter().string(from: dueAt)
        ])

        guard let session = environment.projectStore.session(withID: sessionID),
              let company = LimitRecoveryResolution.company(for: session),
              let current = AgentAccountDiscovery.account(
                  for: session.kind,
                  handle: session.accountHandle
              ) else { return }
        LimitEscapeSuggestionStore.shared.showReceipt(LimitRecoveryReceipt(
            sessionID: sessionID,
            kind: .waits(until: dueAt),
            companyName: company.name,
            fromName: AccountName.display(for: current),
            toName: AccountName.display(for: target),
            windowName: again.windowName
        ))
    }

    /// Ends a wait that cannot continue as filed: the send fails with the reason, the standing
    /// refusal's offer comes back, and the session is flagged for somebody to decide.
    private func endWait(
        _ message: ScheduledMessage,
        sessionID: SessionID,
        because reason: String,
        sentence: String
    ) {
        ScheduledMessageStore.shared.fail(message.id, reason: sentence)
        ScheduledMessageScheduler.shared.forgetWaiting(message.id)
        environment.eventLog.record(.limitRecovery, "Wait for the first company login back ended", [
            "session": sessionID.uuidString,
            "login": message.limitRecoveryAccountID?.description ?? "",
            "reason": reason
        ])
        LimitRecoveryCoordinator.shared.noteCompanyWaitFailed(
            for: sessionID,
            reason: reason,
            sentence: sentence
        )
    }
}
