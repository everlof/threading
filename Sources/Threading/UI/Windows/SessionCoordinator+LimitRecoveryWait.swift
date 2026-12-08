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

    // MARK: - Private Methods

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
