import AppKit

// MARK: - Performing A Scheduled Send

/// What actually happens when a scheduled send's moment arrives.
///
/// `ScheduledMessageScheduler` owns *when* and announces it; this owns *how*, for the same reason
/// `archiveAtAgentRequest` lives here — the coordinator already owns every lifecycle decision, and
/// the scheduler is in Core and knows nothing about sidebars, surfaces or launching.
extension SessionCoordinator {

    // MARK: - Entry

    /// Takes a due send and delivers it, or says why it could not.
    ///
    /// **The claim comes first, before anything is read or launched.** In the running app there
    /// is one coordinator, but the hosted test bundle builds `MainWindowController` in a good
    /// many test methods, so more than one can be observing the default centre at once.
    /// `SessionArchiveRequestDidBecomeDue` survives that because re-archiving is idempotent —
    /// a send is not, and a message delivered twice is not something an undo can take back.
    func performScheduledSend(_ id: ScheduledMessageID) {
        guard let message = ScheduledMessageStore.shared.claim(id) else { return }
        // A company's wait for a reset decides again across the company before anything reads
        // the one login it was filed for (`SessionCoordinator+LimitRecoveryWait`).
        guard !redecideCompanyWait(message) else { return }
        sendClaimedScheduledMessage(message)
    }

    /// The stand-asides and the delivery, for a send this coordinator has already claimed.
    func sendClaimedScheduledMessage(_ message: ScheduledMessage) {
        guard !standAsideForUnresetWindow(message) else { return }
        guard !standAsideForCustomLimit(message) else { return }
        guard !standAsideForCurfew(message) else { return }
        // A wait across a company moves to the login it waited for before it continues.
        guard !moveBeforeLimitRecoveryContinuation(message) else { return }

        switch message.target {
        case .session(let sessionID):
            deliverScheduled(message, to: sessionID)
        case .newSession(let plan):
            startScheduledSession(message, plan: plan)
        }
    }

    /// Starts a waiting scheduled item because the user explicitly asked, regardless of whether
    /// its original trigger is still in the future or its earlier attempt needs attention.
    func startScheduledMessageNow(_ id: ScheduledMessageID) {
        guard ScheduledMessageStore.shared.prepareForImmediateAttempt(id) else { return }
        performScheduledSend(id)
    }

    /// Opens a waiting scheduled start in its project's composer, from the reserved
    /// conversation's own surface or its sidebar row.
    ///
    /// The composer owns the editing contract (`beginEditingScheduledStart`): the record stays
    /// in the store, still armed, while the box holds a loan of its words, pictures and plan.
    func editScheduledMessage(_ id: ScheduledMessageID) {
        guard let message = ScheduledMessageStore.shared[id],
              case .newSession(let plan) = message.target else { return }
        sidebar.select(projectID: plan.projectID)
        container.showComposer(projectID: plan.projectID)
        container.composerViewController.beginEditingScheduledStart(id)
    }

    /// Cancels a scheduled start and removes the empty conversation reserved to represent it.
    func cancelScheduledMessage(_ id: ScheduledMessageID) {
        guard let message = ScheduledMessageStore.shared[id],
              case .newSession(let plan) = message.target else { return }
        guard ScheduledMessageStore.shared.remove(id) else { return }

        if let sessionID = plan.reservedSessionID {
            let wasShowing = container.currentSessionID == sessionID
            _ = environment.projectStore.removeSession(id: sessionID)
            sidebar.reload()
            if wasShowing { sidebar.select(projectID: plan.projectID) }
        } else {
            sidebar.reload()
        }
    }

    // MARK: - A Window That Had Not Actually Reset

    /// Re-reads the usage window a send was aimed at, and stands aside if it has not turned over.
    ///
    /// Only ever for a send whose anchor *was* a reset — a wall-clock moment is its own reason
    /// and has nothing to re-read. `ScheduledResetPolicy` owns how patient to be; this owns
    /// asking. Answers whether the send was postponed.
    private func standAsideForUnresetWindow(_ message: ScheduledMessage) -> Bool {
        guard let windowID = message.anchor?.usageWindowID,
              // The login a company wait will continue on, when it is not the session's own.
              let account = limitRecoveryDestination(of: message) ?? accountFor(message.target),
              let window = AccountUsageService.shared.usage(for: account)?
                .allWindows.first(where: { $0.id == windowID })
        else { return false }

        // **Room, not the clock.** The first version asked whether `resetsAt` was still in the
        // future and called that "has reset", which is exactly backwards — a reset moment ahead
        // of us means the window has *not* turned over yet. Reading it off the clock at all is
        // the deeper mistake: at the instant we fire, a rolled-over window reports a reset five
        // hours away and a stale reading reports one in the past, so the same field says
        // opposite things about the same state. What the user actually asked for is "send this
        // when I have usage again", and `fraction` is the field that answers it. An unknown
        // fraction reads as room: refusing to send on a reading we do not have would strand the
        // message for a provider that simply reports less.
        //
        // The user's own line joins the comparison: "I have usage again" means usage they are
        // willing to spend, and on an account fenced at half, 60% is not room. With no line drawn
        // the effective bound is 1 and this is the shipped formula exactly.
        let bound = CustomLimitBounds.effectiveBound(
            on: windowID,
            in: CustomLimitSettings.shared.rules(for: account.id),
            window: window
        )
        let hasRoom = (window.fraction ?? 0) / bound < UsageDefaults.criticalFraction
        guard ScheduledResetPolicy.current.shouldStandAside(
            alreadyRearmed: message.resetRearmCount,
            windowHasReset: hasRoom
        ), let resetsAt = window.resetsAt, resetsAt > Date() else { return false }

        ScheduledMessageStore.shared.replace(
            message.id,
            with: message.rescheduled(
                to: resetsAt.addingTimeInterval(PresetDefaults.resetPadding),
                countingRearm: true
            )
        )
        ScheduledMessageStore.shared.relinquish(message.id)
        environment.eventLog.record(.composer, "Scheduled send stood aside for its usage window", [
            "window": windowID,
            "resetsAt": ISO8601DateFormatter().string(from: resetsAt)
        ])
        return true
    }

    // MARK: - A Line The User Drew

    /// Stands a send aside because one of the user's own limits is holding this account.
    ///
    /// Unlike `standAsideForUnresetWindow`, this applies to **every** scheduled send rather than
    /// only the reset-anchored ones: the user's line is a statement about spending, not about a
    /// window's phase, and a send timed to a wall-clock moment spends exactly as much as one timed
    /// to a reset. Threading can hold back what Threading starts, and a scheduled send is the
    /// clearest case of that — nobody is at the keyboard when it fires.
    ///
    /// The send is **re-armed at the window's reset** rather than cancelled: the user asked for
    /// this message to go, and a limit is a "not yet", not a "no". `ScheduledResetPolicy` owns how
    /// many times that may happen, so a rule cannot silently defer a message forever.
    private func standAsideForCustomLimit(_ message: ScheduledMessage) -> Bool {
        guard let account = limitRecoveryDestination(of: message) ?? accountFor(message.target)
        else { return false }

        let usage = AccountUsageService.shared.usage(for: account)
        let hold = CustomLimitBounds.hold(
            on: usage,
            in: CustomLimitSettings.shared.rules(for: account.id)
        )
        guard hold.isHolding, let rule = hold.rule else { return false }

        let resetsAt = usage?.allWindows
            .first { $0.id == rule.windowID }?
            .resetsAt

        guard ScheduledResetPolicy.current.shouldStandAside(
            alreadyRearmed: message.resetRearmCount,
            windowHasReset: false
        ), let resetsAt, resetsAt > Date() else {
            // Nothing to wait for — no reset in the reading, or the policy is out of patience.
            // The send goes, and the receipt says the line was reached: holding a message
            // indefinitely with nowhere to re-arm to would be the feature quietly eating it.
            environment.eventLog.record(.composer, "Scheduled send passed a limit with no reset to wait for", [
                "rule": rule.windowID,
                "reason": CustomLimitReceipt.holdReason(hold)
            ])
            return false
        }

        ScheduledMessageStore.shared.replace(
            message.id,
            with: message.rescheduled(
                to: resetsAt.addingTimeInterval(PresetDefaults.resetPadding),
                countingRearm: true
            )
        )
        ScheduledMessageStore.shared.relinquish(message.id)
        environment.eventLog.record(.composer, "Scheduled send held by one of your own limits", [
            "rule": rule.windowID,
            "reason": CustomLimitReceipt.holdReason(hold),
            "resetsAt": ISO8601DateFormatter().string(from: resetsAt)
        ])
        return true
    }

    // MARK: - A Clock The User Set

    /// Stands a send aside because the target session is past its own curfew.
    ///
    /// The curfew's hold and a custom limit's are the same promise about different things: a
    /// limit says *this account has spent enough*, a curfew says *this conversation is finished
    /// for tonight*. So this asks after `standAsideForCustomLimit` rather than instead of it, and
    /// a send held by both is held for the reason the account gives — that one is the wider fact,
    /// and re-arming to a reset says something true about the money either way.
    ///
    /// Three answers, and `CurfewStandAside` owns which:
    ///
    /// - A **wrap-up** goes. It is the message that buys an interrupted agent the one turn it
    ///   needs to commit and write its handoff, and holding it would be the hold defeating the
    ///   thing it exists to make survivable.
    /// - A **standing quiet-hours** hold ends at a moment the app can name, so the send is
    ///   re-armed for it rather than left waiting — and **without counting a rearm**, because
    ///   the rearm budget bounds how many times a slipping *usage window* may defer a message,
    ///   and a night of quiet hours must not spend it.
    /// - Anything else waits until the user lifts it, and says so in the curfew's own sentence.
    ///
    /// **No `noteWaiting`.** `ScheduledMessageScheduler.canAttemptNow` fails a `waiting` record
    /// once it has been patient for `waitingRetryWindow` — the right rule for a target that
    /// stayed busy, and the wrong one here twice over: a curfew is not a surface being slow, and
    /// the sentence the user would find in the morning ("Its session stayed busy") would name
    /// something that never happened. A record held by a curfew is therefore kept *out* of
    /// `waitingSince` entirely, and any patience it accrued on an earlier busy attempt is
    /// forgotten as the hold takes over. The scheduler re-offers it on `CurfewDidChange`.
    private func standAsideForCurfew(_ message: ScheduledMessage, sessionID: SessionID? = nil) -> Bool {
        guard let sessionID = sessionID ?? message.target.sessionID else { return false }

        let hold = CurfewHoldPolicy.hold(sessionID: sessionID, in: environment.projectStore)
        switch CurfewStandAside.decide(message: message, hold: hold, now: Date()) {
        case .deliver:
            return false

        case .rescheduleTo(let endsAt):
            ScheduledMessageStore.shared.replace(
                message.id,
                with: message.rescheduled(to: endsAt)
            )
            ScheduledMessageStore.shared.relinquish(message.id)
            ScheduledMessageScheduler.shared.forgetWaiting(message.id)
            environment.eventLog.record(.curfew, "Scheduled send held by the session's curfew", [
                "session": sessionID.uuidString,
                "until": ISO8601DateFormatter().string(from: endsAt)
            ])
            return true

        case .waitUntilLifted(let reason):
            // Journalled on the *edge*, never on the heartbeat. A held send is re-offered on
            // every activity edge and every `CurfewDidChange`, so a line written each time this
            // decided the same thing again would be the log of one quiet night filling with one
            // sentence — and would bury the moment the hold actually began.
            let wasAlreadyWaiting = message.state == .waiting(reason)
            ScheduledMessageStore.shared.relinquish(message.id, waitingBecause: reason)
            ScheduledMessageScheduler.shared.forgetWaiting(message.id)
            if !wasAlreadyWaiting {
                environment.eventLog.record(.curfew, "Scheduled send held by the session's curfew", [
                    "session": sessionID.uuidString,
                    "reason": reason
                ])
            }
            return true
        }
    }

    private func accountFor(_ target: ScheduledMessage.Target) -> AgentAccount? {
        switch target {
        case .session(let sessionID):
            guard let session = environment.projectStore.session(withID: sessionID) else { return nil }
            return AgentAccountDiscovery.account(
                for: session.kind,
                handle: session.accountHandle
            )
        case .newSession(let plan):
            return AgentAccountDiscovery.account(for: plan.kind, handle: plan.accountHandle)
        }
    }

    // MARK: - A Reply To A Session That Exists

    private func deliverScheduled(_ message: ScheduledMessage, to sessionID: SessionID) {
        guard let session = environment.projectStore.session(withID: sessionID) else {
            return finish(message, failedBecause: L10n.string(
                "That session is no longer in Threading's sidebar."
            ))
        }
        guard !session.isArchived else {
            return finish(message, failedBecause: L10n.string(
                "That session was archived before this was due."
            ))
        }

        // **The receipt form, not the synchronous one.** A typed delivery reports `.sentNow` only
        // once the target's own turn-started report confirms it arrived. Without that, a
        // scheduled send would complete on the strength of "we pressed Return" — a fact about
        // our keystrokes, not about the message — and that gap costs more here than anywhere
        // else it exists: nobody is watching, and `complete` deletes the only durable copy.
        // The provenance rides with the words: a curfew's wrap-up is the one row a held outbox
        // still hands over, and the drain reads that off the item rather than re-deriving it.
        let handover = handingOverImages(of: message, to: sessionID)
        // Recovery's continuation is the host's word on the agent's behalf (`companies.md` D9).
        // A rendered conversation reads that off the row; a terminal reports only the words its
        // hook saw, so they are marked as the host's before they are typed.
        let origin = Self.deliveryOrigin(of: message)
        if origin == .limitRecovery, !session.usesNativeUI {
            // What the terminal is handed, as `SessionMessageDelivery` types it.
            HostTypedTurns.mark(
                sessionID,
                text: handover.prompt.context.isEmpty
                    ? handover.prompt.visibleText
                    : handover.prompt.transportText
            )
        }
        SessionMessageDelivery.deliver(
            handover.prompt,
            to: sessionID,
            origin: origin,
            attachmentIDs: handover.attachmentIDs
        ) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .sentNow, .queuedBehindTurn:
                self.deliveredScheduled(message, to: sessionID)

            case .busyTerminal, .notTaken:
                // Nothing was typed, so no turn of the host's is coming.
                if origin == .limitRecovery { HostTypedTurns.forget(sessionID) }
                // Owed another try when the session settles. `ScheduledMessageScheduler` watches
                // the activity edge and re-announces, bounding how long that politeness lasts.
                self.waitScheduled(
                    message,
                    because: L10n.string("Waiting for the session to be free")
                )

            case .typedUnconfirmed:
                // Typed, and the session never said a turn began — a `/compact` swallowing the
                // paste looks exactly like this. **Kept and shown rather than retried.** The
                // earlier arm here waited, on the reasoning that a duplicate beats a loss; that
                // is the right trade for a message a user is watching go, and the wrong one for
                // an unattended send, where a retry can hand an agent the same instruction twice
                // with nobody present to notice. The record survives either way, so the user
                // still decides — from the strip, with Send now.
                self.finish(message, failedBecause: L10n.string(
                    "It was typed into the session, which never confirmed a turn started."
                ))

            case .noLiveSurface:
                if origin == .limitRecovery { HostTypedTurns.forget(sessionID) }
                self.wakeAndDeliver(message, session: session)
            }
        }
    }

    /// Starts a dormant session's agent so a scheduled message has somewhere to land.
    ///
    /// **A departure from `control-plane.md` slice one, and a deliberate one.** That rule refuses
    /// to resume a dormant target because "resuming is the user's decision, made by selecting the
    /// row" — which is exactly right for one agent messaging another. Here the actor *is* the
    /// user, and the decision was made in advance and in writing; a scheduled send that refuses
    /// to wake a session would be useless in the overnight and weekend cases it exists for.
    ///
    /// **What it will not do is type into a terminal.** `AgentLauncher` omits the opening prompt
    /// on `--resume`, so a resumed TUI can only be *typed* into — and a resumed Claude comes up
    /// on its own question about whether to summarise the conversation or read it in full.
    /// Answering that question with the user's message, unattended and unseen, is the one
    /// outcome worth refusing over: `session-activity.md`'s unattended-launch grace deliberately
    /// ignores the very signals that would tell these two states apart, so the app cannot know
    /// it is safe. The send waits, visibly, for one click instead.
    private func wakeAndDeliver(_ message: ScheduledMessage, session: AgentSession) {
        // Recovery's own continuation is the exception both ways (`companies.md` D9): the user
        // decided in advance that this conversation carries on, and nobody is watching it.
        if message.purpose == .limitRecovery {
            return wakeForLimitRecovery(message, session: session)
        }
        guard session.usesNativeUI, session.kind.supportsNativeUI else {
            return waitScheduled(message, because: L10n.string(
                "Its agent is not running. Threading will not type into a terminal it cannot see."
            ))
        }

        // A conversation kept after its agent exited still occupies the runtime's slot, and
        // `launchInBackground` refuses a session that already has one. Discarding first is what
        // the dormant placeholder's own Resume button does.
        if environment.agentRuntime.hasTerminal(sessionID: session.id) {
            environment.agentRuntime.discard(sessionID: session.id)
        }

        environment.eventLog.record(.composer, "Waking a session for a scheduled message", [
            "session": session.id.uuidString
        ])

        guard container.launchInBackground(
            sessionID: session.id,
            initialPrompt: handingOverImages(of: message, to: session.id)
                .prompt.transportTextForWake
        ) else {
            return finish(message, failedBecause: L10n.string(
                "Its agent could not be started."
            ))
        }

        deliveredScheduled(message, to: session.id, wokeTheAgent: true)
    }

    /// Carries a moved or parked conversation on with nobody watching (`companies.md` D9).
    ///
    /// **A terminal is started, then typed into once it is at its prompt.** The keep-awake
    /// coordinator starts it in the background, one relaunch per conversation at a time, and the
    /// continuation waits for the session's own activity edge, so it is typed after `SessionStart`
    /// like any send to a busy terminal. A resumed TUI that opens on its own question instead of
    /// its prompt takes no turn, and the send then fails visibly rather than being retried:
    /// `scheduled-messages.md`'s refusal to type unseen is given up for recovery's word alone.
    ///
    /// **A rendered conversation is launched and handed the word as recovery's own row**, so it
    /// opens no person's turn. One already on its way up is handed it without a second launch.
    private func wakeForLimitRecovery(_ message: ScheduledMessage, session: AgentSession) {
        let runtime = environment.agentRuntime
        guard session.usesNativeUI, session.kind.supportsNativeUI else {
            NotificationCenter.default.post(LimitRecoveryRelaunchRequested(sessionID: session.id))
            return waitScheduled(message, because: LimitRecoveryStrings.relaunchingWait)
        }

        if !runtime.hasAgentRunningOrStarting(sessionID: session.id) {
            if runtime.hasTerminal(sessionID: session.id) {
                runtime.discard(sessionID: session.id)
            }
            environment.eventLog.record(.limitRecovery, "Waking a conversation to continue it", [
                "session": session.id.uuidString
            ])
            guard container.launchInBackground(sessionID: session.id) else {
                return finish(message, failedBecause: L10n.string("Its agent could not be started."))
            }
        }
        let handover = handingOverImages(of: message, to: session.id)
        guard let conversation = runtime.conversationRuntimeSurface(for: session.id) else {
            return finish(message, failedBecause: L10n.string("Its agent could not be started."))
        }
        switch conversation.acceptAppMessage(
            handover.prompt,
            origin: .limitRecovery,
            attachmentIDs: handover.attachmentIDs
        ) {
        case .handedToTurn, .queuedBehindTurn:
            deliveredScheduled(message, to: session.id, wokeTheAgent: true)
        case .refused:
            waitScheduled(message, because: L10n.string("Waiting for the session to be free"))
        }
    }

    /// The row a delivery rides in on: a curfew's wrap-up and recovery's continuation each keep
    /// their own, and everything else is the user's.
    static func deliveryOrigin(of message: ScheduledMessage) -> ConversationOutbox.Item.Origin {
        switch message.purpose {
        case .curfewWindDown: .curfewWindDown
        case .limitRecovery: .limitRecovery
        case .userAuthored: .user
        }
    }

    // MARK: - A Session That Does Not Exist Yet

    /// Starts a session from a plan frozen when the send was scheduled.
    ///
    /// The plan is **re-validated rather than trusted**. `targetProjectID` falls back to the base
    /// project when a named checkout has gone, which is right for a composer somebody is looking
    /// at and wrong for an unattended start that would then run in the wrong folder. A project,
    /// branch or login that has since disappeared fails the send visibly instead.
    private func startScheduledSession(_ message: ScheduledMessage, plan: ScheduledSessionPlan) {
        guard let project = environment.projectStore.project(withID: plan.projectID) else {
            return finish(message, failedBecause: L10n.string(
                "Its project is no longer in Threading."
            ))
        }
        guard FileManager.default.fileExists(atPath: project.folderPath) else {
            return finish(message, failedBecause: L10n.format(
                "Its folder is missing: %@", project.folderPath
            ))
        }
        if let branch = plan.branch,
           environment.projectStore.checkout(onBranch: branch, inRepositoryOf: plan.projectID) == nil {
            return finish(message, failedBecause: L10n.format(
                "Its checkout for %@ is gone.", branch
            ))
        }
        if plan.managedWorkspacePlan != nil,
           !ManagedWorkspaceEligibility.supportsFinishHandshake(
                kind: plan.kind,
                usesNativeUI: plan.usesNativeUI
           ) {
            return finish(message, failedBecause: L10n.string(
                "Its agent surface no longer has Threading session tools."
            ))
        }
        if plan.managedWorkspacePlan?.publication != nil {
            let targetProjectID = Self.targetProjectID(
                startingAt: plan.projectID,
                branch: plan.branch,
                checkout: environment.projectStore.checkout(onBranch:inRepositoryOf:)
            )
            guard let targetProject = environment.projectStore.project(withID: targetProjectID),
                  ManagedWorkspaceEligibility.supportsPublication(from: targetProject) else {
                return finish(message, failedBecause: L10n.string(
                    "Its checkout no longer has a supported change-request remote."
                ))
            }
        }

        guard let session = startSessionUnattended(plan: plan, title: message.text) else {
            return finish(message, failedBecause: L10n.string(
                "Its session could not be created."
            ))
        }

        // The end this start has been carrying since it was written, resolved against the clock
        // and the settings in force *now* rather than the ones it was frozen under. A start that
        // fired late may have a wall-clock end already behind it, and quiet hours may have been
        // switched off in the meantime; both are journalled and armed as nothing, because a
        // curfew that begins in the past would hold the session from its first breath.
        armCurfew(plan.curfew, forSessionID: session.id)
        // A percentage can already be reached at launch. Preserve the scheduled prompt and
        // wait for a lift before handing its opening message to either provider surface.
        guard !standAsideForCurfew(message, sessionID: session.id) else { return }

        // Composed after the session exists rather than before it, because the pictures can only
        // be filed against a session that has a folder — and the paths that go into the opening
        // prompt have to be the ones that filing produced.
        var opening = NewChatOpeningMessage.compose(
            prompt: handingOverImages(of: message, to: session.id).prompt.text,
            prefix: environment.settings.newChatOpeningPrefix,
            suffix: environment.settings.newChatOpeningSuffix
        )
        if let managedPlan = plan.managedWorkspacePlan {
            opening = ManagedWorkspaceInstructions.append(
                to: opening,
                plan: managedPlan
            )
        }

        environment.eventLog.record(.composer, "Session started from a schedule", [
            "session": session.id.uuidString,
            "project": plan.projectID.uuidString,
            "agent": plan.kind.rawValue,
            "account": plan.accountHandle.name,
            "prompt": opening ?? ""
        ])

        // A session that has never run takes its opening prompt as a launch argument on both
        // surfaces, so unlike a resume this is safe in a terminal too — there is no restored
        // conversation for the CLI to ask a question about.
        guard container.launchInBackground(sessionID: session.id, initialPrompt: opening) else {
            return finish(message, failedBecause: L10n.string(
                "Its agent could not be started."
            ))
        }
        sidebar.reload()
        deliveredScheduled(message, to: session.id, wokeTheAgent: true)
        container.reopenIfShowing(sessionID: session.id)
    }

    // MARK: - The Pictures It Was Carrying

    private struct ScheduledPromptHandover {
        let prompt: ConversationPrompt
        let attachmentIDs: [String]
    }

    /// Hands a scheduled send's images to the session receiving it, and answers the prompt with
    /// their paths on the end.
    ///
    /// **Custody moves before the words do.** The copies this record has been holding since
    /// Friday live in a directory `complete` is about to delete, so naming one of them in the
    /// prompt would hand the agent a path that stops existing the moment the send succeeds. The
    /// files are therefore recorded against the session first — the same door the composer's own
    /// images go through, which is also what makes them show up in the attachments pane — and it
    /// is the session's copies that are named.
    ///
    /// Repeatable on purpose. A delivery that finds its target busy is retried, and
    /// `SessionAttachmentStore` matches a second mention against the source path it already has,
    /// so the row is refreshed rather than duplicated.
    private func handingOverImages(
        of message: ScheduledMessage,
        to sessionID: SessionID
    ) -> ScheduledPromptHandover {
        let held = ScheduledMessageStore.shared.attachments.urls(for: message)
        guard !held.isEmpty,
              let folder = environment.projectStore.workingDirectory(forSessionID: sessionID)
        else { return ScheduledPromptHandover(prompt: message.prompt, attachmentIDs: []) }

        let handover = PromptAttachment.handOverRecording(
            paths: held.map(\.path),
            sessionID: sessionID,
            projectRoot: URL(fileURLWithPath: folder, isDirectory: true)
        )
        return ScheduledPromptHandover(
            prompt: ConversationPrompt(
                text: PromptAttachment.appending(paths: handover.paths, to: message.text),
                context: message.context
            ),
            attachmentIDs: handover.attachments.map(\.id)
        )
    }

    // MARK: - Recording What Happened

    private func deliveredScheduled(
        _ message: ScheduledMessage,
        to sessionID: SessionID,
        wokeTheAgent: Bool = false
    ) {
        ScheduledMessageStore.shared.complete(message.id)
        ScheduledMessageScheduler.shared.forgetWaiting(message.id)
        environment.eventLog.record(.composer, "Scheduled message delivered", [
            "session": sessionID.uuidString,
            "wokeTheAgent": wokeTheAgent ? "yes" : "no",
            "prompt": message.text
        ])
        // The record leaves the store on `complete`, so the curfew's own ledger is where the
        // wrap-up's fate survives — it is what the strip reads back the next morning.
        if message.purpose == .curfewWindDown {
            SessionCurfewCenter.shared.noteWindDownDelivered(sessionID: sessionID)
        }
        if message.purpose == .limitRecovery {
            LimitEscapeSuggestionStore.shared.noteContinued(for: sessionID)
        }
        ScheduledMessageNotifier.shared.report(.delivered(message, sessionID: sessionID))
    }

    private func waitScheduled(_ message: ScheduledMessage, because reason: String) {
        ScheduledMessageScheduler.shared.noteWaiting(message.id)
        ScheduledMessageStore.shared.relinquish(message.id, waitingBecause: reason)
    }

    private func finish(_ message: ScheduledMessage, failedBecause reason: String) {
        ScheduledMessageStore.shared.fail(message.id, reason: reason)
        ScheduledMessageScheduler.shared.forgetWaiting(message.id)
        environment.eventLog.record(.composer, "Scheduled message failed", [
            "reason": reason,
            "prompt": message.text
        ])
        if message.purpose == .curfewWindDown, let sessionID = message.target.sessionID {
            SessionCurfewCenter.shared.noteWindDownFailed(
                sessionID: sessionID,
                reason: reason
            )
        }
        // Recovery's word not landing is recovery giving the conversation up: it is flagged with
        // the reason, and a parent waiting on it is told. Never for a session that is gone.
        if message.purpose == .limitRecovery, let sessionID = message.target.sessionID,
           environment.projectStore.session(withID: sessionID)?.isArchived == false {
            HostTypedTurns.forget(sessionID)
            LimitRecoveryCoordinator.shared.continuationFailed(
                for: sessionID,
                reason: "its continuation could not be delivered",
                sentence: reason
            )
        }
        ScheduledMessageNotifier.shared.report(.failed(message, reason: reason))
    }
}

// MARK: - Waking Text

private extension ConversationPrompt {
    /// What a woken session is handed. Context rides as the provider-neutral envelope, because
    /// the surface it is going to has not been built yet and there is no rail to stage it in.
    var transportTextForWake: String {
        context.isEmpty ? visibleText : transportText
    }
}
