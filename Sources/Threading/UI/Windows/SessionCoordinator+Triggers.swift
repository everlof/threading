import AppKit

@MainActor
private final class TriggerFixStageRegistry {
    static let shared = TriggerFixStageRegistry()

    private var bySessionID: [SessionID: (run: TriggerRun, revision: TriggerRevision)] = [:]

    func arm(run: TriggerRun, revision: TriggerRevision) {
        guard let sessionID = run.sessionID else { return }
        bySessionID[sessionID] = (run, revision)
    }

    func take(sessionID: SessionID) -> (run: TriggerRun, revision: TriggerRevision)? {
        bySessionID.removeValue(forKey: sessionID)
    }
}

/// Terminal runs whose opening turn has not yet been seen to begin.
///
/// A chat run's first turn begins on the wire. A terminal can stop before it ever submits the
/// opening prompt — a sign-in screen for an expired login, Claude's folder-trust question, an
/// update notice — and a run whose turn never begins never ends: no runtime edge settles it, and
/// it keeps its automation's concurrency slot, so every later occurrence is skipped. Each terminal
/// run therefore gets a bounded wait for its turn to begin.
@MainActor
private final class TerminalRunOpeningWatch {
    static let shared = TerminalRunOpeningWatch()

    private var waiting: Set<SessionID> = []

    func arm(_ sessionID: SessionID) { waiting.insert(sessionID) }

    func noteTurnBegan(_ sessionID: SessionID) { waiting.remove(sessionID) }

    /// True exactly once, and only for a run whose turn never began.
    func expire(_ sessionID: SessionID) -> Bool { waiting.remove(sessionID) != nil }
}

enum TerminalRunDefaults {
    /// How long a terminal run may take to begin its opening turn. A login shell, the CLI's boot
    /// and its MCP handshake take seconds; minutes means the terminal is waiting for a person.
    static let openingTimeoutMinutes = 2
}

@MainActor
extension SessionCoordinator {
    func performTriggerDispatch(_ dispatch: TriggerDispatch) {
        Task { @MainActor [weak self] in
            guard let self, let claimed = try? await TriggerStore.shared.claimDispatch(dispatch.run.id) else { return }
            var run = claimed
            let triggerName = (try? await TriggerStore.shared.trigger(id: dispatch.run.triggerID))?
                .definition.name ?? L10n.string("Automated trigger")
            let managedPlan = dispatch.revision.checkoutPolicy == .managedWorktree
                ? ManagedWorkspacePlan(delivery: .keepForReview, publication: nil)
                : nil
            guard dispatch.revision.agentKind.supportsNativeUI,
                  dispatch.revision.agentKind.supportsPermissionModes else {
                await holdBeforeLaunch(
                    run,
                    revision: dispatch.revision,
                    because: L10n.string(
                        "The configured agent cannot guarantee a read-only assessment stage."
                    )
                )
                return
            }
            // Asked again at launch rather than trusted from the save: a revision approved before
            // a capability narrowed must not start a terminal nobody can answer.
            let surface = dispatch.revision.effectiveSurface
            guard surface.admits(dispatch.revision.agentKind, mode: dispatch.revision.executionMode) else {
                await holdBeforeLaunch(
                    run,
                    revision: dispatch.revision,
                    because: L10n.string(
                        "The configured agent cannot run this automation unattended in its terminal."
                    )
                )
                return
            }
            // A terminal on a remote host is launched by the host, which writes no broker into
            // it, so its permission prompts would wait for a person nobody is there to be.
            if surface == .terminal,
               environment.projectStore.project(withID: dispatch.revision.projectID)?.executionHost != nil {
                await holdBeforeLaunch(
                    run,
                    revision: dispatch.revision,
                    because: L10n.string(
                        "Terminal automation runs need a project that runs on this Mac."
                    )
                )
                return
            }
            if dispatch.revision.executionMode == .taskLocalEdits,
               dispatch.revision.checkoutPolicy == .projectCheckout,
               let project = environment.projectStore.project(withID: dispatch.revision.projectID) {
                let path = project.folderPath
                guard (try? await Task.detached(priority: .utility) {
                    try ManagedGitWorkspace.existingCheckoutIsClean(path)
                }.value) == true else {
                    // No session was started, so the receipt must not name the reserved one.
                    run.sessionID = nil
                    await settleNeedsAttention(
                        run,
                        because: L10n.string("The existing checkout is not clean. Review it before allowing automated edits."),
                        holdReason: .dirtyCheckout
                    )
                    return
                }
            }
            // Chosen before the deadline is set, so the readings it awaits do not eat the run's
            // own time.
            let login = await TriggerLaunchLogin.choose(for: dispatch.revision, in: environment.projectStore)
            if let moved = login.substitution {
                environment.eventLog.record(.triggers, "Automation run starts on another login", [
                    "run": run.id.description,
                    "from": moved.from.description,
                    "to": moved.to.description,
                    "resetsAt": moved.fromResetsAt.map { ISO8601DateFormatter().string(from: $0) } ?? "",
                    "list": moved.source.recordValue
                ])
            }
            let runtimeDeadline = Date().addingTimeInterval(
                TimeInterval(dispatch.revision.limits.maximumRuntimeMinutes * 60)
            )
            let plan = ScheduledSessionPlan(
                reservedSessionID: run.sessionID,
                projectID: dispatch.revision.projectID,
                kind: dispatch.revision.agentKind,
                accountHandle: login.accountHandle,
                model: login.model,
                reasoningEffort: login.reasoningEffort,
                branch: nil,
                usesNativeUI: surface == .chat,
                permissionMode: dispatch.revision.executionMode == .taskLocalEdits ? .acceptEdits : .plan,
                managedWorkspacePlan: managedPlan,
                automationWorkspace: dispatch.revision.checkoutPolicy == .automationWorkspace
                    ? dispatch.revision.projectAutomation.map { AutomationWorkspace(automationID: $0.automationID, checkoutPath: $0.checkoutPath) } : nil,
                role: .chat,
                curfew: .at(runtimeDeadline)
            )
            guard let session = startSessionUnattended(plan: plan, title: triggerName) else {
                run.sessionID = nil
                await holdBeforeLaunch(
                    run,
                    revision: dispatch.revision,
                    because: L10n.string("The configured project or workspace is unavailable.")
                )
                return
            }
            run.sessionID = session.id
            // Managed workspaces are session-owned in the existing model; the owning session id
            // is therefore their stable run receipt rather than a second invented identity.
            run.managedWorkspaceID = session.managedWorkspace == nil ? nil : session.id.rawValue
            armCurfew(plan.curfew, forSessionID: session.id)
            // Stop: the run's chat answers its usage limit for itself, so nothing moves it or waits
            // for it and the run settles on the refusal (`companies.md` D7). Follow Company writes
            // nothing: the chat follows its checkout, its login's company, then Settings.
            if let policy = TriggerRunLimitHold.sessionPolicy(
                for: dispatch.revision.effectiveWhenLimitReached
            ) {
                environment.projectStore.setLimitRecoveryPolicy(policy, forSessionID: session.id)
                environment.eventLog.record(.limitRecovery, "Automation run stops at its limit", [
                    "session": session.id.uuidString,
                    "run": run.id.description
                ])
            }
            let prompt = TriggerPromptBuilder.assessment(
                dispatch: dispatch,
                triggerName: triggerName
            )
            run.state = dispatch.revision.executionMode.isTask ? .running : .assessing
            run.startedAt = run.startedAt ?? Date()
            run.holdReason = nil
            run.boundedDiagnostic = nil
            do {
                try await TriggerStore.shared.updateRun(run)
            } catch {
                _ = environment.projectStore.removeSession(id: session.id)
                SessionAttachmentStore.shared.removeSession(session.id)
                if let workspace = session.managedWorkspace {
                    try? ManagedGitWorkspace.discardUnstarted(workspace)
                }
                await settleNeedsAttention(
                    run,
                    because: L10n.string("The assessment agent could not be started.")
                )
                return
            }
            // Armed before the launch, so a turn that begins at once is not missed.
            if surface == .terminal { watchTerminalOpening(sessionID: session.id) }
            guard container.launchInBackground(sessionID: session.id, initialPrompt: prompt) else {
                await settleNeedsAttention(
                    run,
                    because: L10n.string("The assessment agent could not be started.")
                )
                return
            }
            sidebar.reload()
            onPresentationChanged()
        }
    }

    private func watchTerminalOpening(sessionID: SessionID) {
        TerminalRunOpeningWatch.shared.arm(sessionID)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(TerminalRunDefaults.openingTimeoutMinutes * 60))
            guard TerminalRunOpeningWatch.shared.expire(sessionID) else { return }
            await self?.settleTerminalRunThatNeverBegan(sessionID: sessionID)
        }
    }

    private func settleTerminalRunThatNeverBegan(sessionID: SessionID) async {
        guard let run = try? await TriggerStore.shared.run(sessionID: sessionID),
              run.state == .running || run.state == .assessing else { return }
        // Stopped rather than left at its prompt: a sign-in or trust question answered hours later
        // would start the run's work with nobody expecting it. `terminate` keeps the terminal, so
        // the screen it stopped at stays readable in the chat.
        environment.agentRuntime.terminate(sessionID: sessionID)
        await settleNeedsAttention(run, because: L10n.format(
            "The terminal did not begin the run within %lld minutes. Open its chat to see where it stopped, such as a sign-in, folder-trust or update screen.",
            Int64(TerminalRunDefaults.openingTimeoutMinutes)
        ))
    }

    private func holdBeforeLaunch(_ original: TriggerRun, revision: TriggerRevision, because diagnostic: String) async {
        guard original.canWaitForRelease(under: revision) else {
            var run = original
            run.sessionID = nil
            run.managedWorkspaceID = nil
            await settleNeedsAttention(run, because: diagnostic, holdReason: .backgroundUnavailable)
            return
        }
        var run = original
        run.state = .queued
        run.sessionID = nil
        run.managedWorkspaceID = nil
        run.startedAt = nil
        run.holdReason = .backgroundUnavailable
        run.boundedDiagnostic = String(diagnostic.prefix(1_024))
        try? await TriggerStore.shared.updateRun(run)
    }

    func triggerAssessmentDidFinish(_ event: TriggerAssessmentDidFinish) {
        guard event.run.state == .fixQueued,
              event.run.result?.disposition == .straightforwardFix,
              event.revision.executionMode == .assessThenFix else {
            if event.run.state != .finishing { presentTriggerReceipt(for: event.run) }
            return
        }
        TriggerFixStageRegistry.shared.arm(run: event.run, revision: event.revision)
    }

    func startRecoveredTriggerFix(_ dispatch: TriggerDispatch) async {
        guard dispatch.run.state == .fixQueued || dispatch.run.state == .queued,
              dispatch.run.sessionID != nil,
              dispatch.run.result?.disposition == .straightforwardFix,
              dispatch.revision.executionMode == .assessThenFix else {
            await settleNeedsAttention(
                dispatch.run,
                because: L10n.string("The trigger run needs review.")
            )
            return
        }
        await startTriggerFix(dispatch.run, revision: dispatch.revision)
    }

    func triggerRuntimeDidChange(_ event: SessionRuntimeDidChange) {
        if event.transition.beganPendingOutcome {
            TerminalRunOpeningWatch.shared.noteTurnBegan(event.sessionID)
        }
        guard event.transition.completedPendingOutcome else { return }
        if let pending = TriggerFixStageRegistry.shared.take(sessionID: event.sessionID) {
            Task { @MainActor [weak self] in
                if event.transition.current.isPromptReady {
                    await self?.startTriggerFix(pending.run, revision: pending.revision)
                } else {
                    await self?.settleNeedsAttention(pending.run, because: L10n.string("The trigger run needs review."))
                }
            }
        } else {
            Task { @MainActor [weak self] in
                await self?.settleUnreportedTriggerRun(sessionID: event.sessionID, promptReady: event.transition.current.isPromptReady)
            }
        }
    }

    private func settleUnreportedTriggerRun(
        sessionID: SessionID,
        promptReady: Bool,
        force: Bool = false
    ) async {
        guard var run = try? await TriggerStore.shared.run(sessionID: sessionID),
              run.state == .assessing || run.state == .fixing || run.state == .running || run.state == .finishing else { return }
        if run.state == .finishing, promptReady, let result = run.result {
            TriggerRunLimitHolds.shared.release(sessionID)
            switch result.disposition {
            case .succeeded, .fixed, .noChangeNeeded: run.state = .completed
            case .failed: run.state = .failed
            case .straightforwardFix, .needsHuman: run.state = .needsAttention
            }
            run.settledAt = Date()
            do { try await TriggerStore.shared.updateRun(run) } catch { return }
            if run.state == .completed,
               let revision = try? await TriggerStore.shared.revision(id: run.triggerRevisionID),
               revision.automation?.archiveOnSuccess == true {
                _ = SessionArchiveScheduler.shared.request(sessionID: sessionID, reason: result.summary, successfulAutomation: true)
            }
            presentTriggerReceipt(for: run)
            try? await TriggerRuntime.shared.releaseQueue()
            return
        }
        // Follow Company: while recovery carries the chat on (a move, or a wait for a reset), the
        // run stays open and settles when the chat ends, recovery gives up or its maximum
        // runtime passes (`TriggerRunLimitHold`). Recovery is asked to examine this stop now and
        // the run is decided on its answer: the turn can end before recovery has noticed.
        if !force, let revision = try? await TriggerStore.shared.revision(id: run.triggerRevisionID) {
            let deadline = TriggerRunLimitHold.deadline(
                startedAt: run.startedAt,
                maximumRuntimeMinutes: revision.limits.maximumRuntimeMinutes
            )
            if await TriggerRunLimitHold.holdsOpen(
                revision.effectiveWhenLimitReached,
                deadline: deadline,
                examineStop: { await LimitRecoveryCoordinator.shared.examineStopNow(sessionID) }
            ) {
                holdTriggerRunForRecovery(run, sessionID: sessionID, until: deadline)
                return
            }
        }
        TriggerRunLimitHolds.shared.release(sessionID)

        // The provider's typed refusal names the real cause where it gave one — on 2026-10-03 a
        // scheduled run settled as "ended without reporting a result" when its login had
        // simply stopped signing in.
        let failure = environment.agentRuntime.lastTurnFailure(sessionID: sessionID)
        let diagnostic = TriggerRunDiagnostic.unreported(
            state: run.state,
            failure: failure,
            login: environment.projectStore.session(withID: sessionID)
                .map(TriggerRunDiagnostic.login(for:)),
            listCompany: listCompanyName(forSessionID: sessionID)
        )
        run.state = .needsAttention
        run.settledAt = Date()
        run.boundedDiagnostic = diagnostic
        try? await TriggerStore.shared.updateRun(run)
        // A run its login refused before it asked for any tool did nothing: its chat holds the
        // prompt and the refusal, and the run's receipt keeps the diagnostic. An automation that
        // files its routine chats away files this one too, rather than leaving one empty chat per
        // poll in the sidebar until the login resets. The archive is marked as the host's own,
        // like a successful run's, so an untouched managed checkout goes with it.
        // Never a chat recovery is carrying on: that one still has work ahead of it.
        if let revision = try? await TriggerStore.shared.revision(id: run.triggerRevisionID),
           await TriggerRunLimitHold.archivesRefusedChat(
               failure: failure,
               promptReady: promptReady,
               archivesOnSuccess: revision.automation?.archiveOnSuccess == true,
               examineStop: { await LimitRecoveryCoordinator.shared.examineStopNow(sessionID) }
           ) {
            _ = SessionArchiveScheduler.shared.request(sessionID: sessionID, reason: diagnostic, successfulAutomation: true)
        }
        presentTriggerReceipt(for: run)
        try? await TriggerRuntime.shared.releaseQueue()
    }

    // MARK: - Runs Held For Recovery

    private func holdTriggerRunForRecovery(_ run: TriggerRun, sessionID: SessionID, until deadline: Date) {
        TriggerRunLimitHolds.shared.hold(sessionID)
        environment.eventLog.record(.triggers, "Automation run kept open while its chat is recovered", [
            "run": run.id.description,
            "session": sessionID.uuidString,
            "deadline": ISO8601DateFormatter().string(from: deadline)
        ])
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            self?.releaseHeldTriggerRun(sessionID: sessionID, because: "maximum runtime")
        }
    }

    /// Settles a run held open while recovery carried its chat: recovery gave up, the chat
    /// ended, or the run's maximum runtime passed. Nothing for a chat with no held run.
    func releaseHeldTriggerRun(sessionID: SessionID, because edge: String) {
        guard TriggerRunLimitHolds.shared.release(sessionID) else { return }
        environment.eventLog.record(.triggers, "Held automation run settles", [
            "session": sessionID.uuidString,
            "edge": edge
        ])
        let promptReady = environment.agentRuntime.runtimeSnapshot(sessionID: sessionID).isPromptReady
        Task { @MainActor [weak self] in
            await self?.settleUnreportedTriggerRun(
                sessionID: sessionID,
                promptReady: promptReady,
                force: true
            )
        }
    }

    /// The company whose logins a run starts among when its project has no list of its own,
    /// for the out-of-usage advice; nil where the project's own list is the one to change.
    private func listCompanyName(forSessionID sessionID: SessionID) -> String? {
        guard let projectID = environment.projectStore.project(forSessionID: sessionID)?.id,
              case .company(let company)? = ProjectDefaultAccounts.list(
                  forProjectID: projectID,
                  in: environment.projectStore
              )?.source
        else { return nil }
        return company.name
    }

    private func startTriggerFix(_ original: TriggerRun, revision: TriggerRevision) async {
        guard let sessionID = original.sessionID,
              let session = environment.projectStore.session(withID: sessionID),
              session.usesNativeUI else {
            await settleNeedsAttention(
                original,
                because: L10n.string(
                    "The configured agent surface cannot safely receive an unattended second-stage prompt."
                )
            )
            return
        }

        if revision.checkoutPolicy == .projectCheckout,
           let project = environment.projectStore.project(withID: revision.projectID) {
            let path = project.folderPath
            let isClean = (try? await Task.detached(priority: .utility) {
                try ManagedGitWorkspace.existingCheckoutIsClean(path)
            }.value) ?? false
            guard isClean else {
                await settleNeedsAttention(
                    original,
                    because: L10n.string(
                        "The existing checkout changed after assessment. Review it before allowing automated edits."
                    ),
                    holdReason: .dirtyCheckout
                )
                return
            }
        }

        guard environment.projectStore.setPermissionMode(
            .acceptEdits,
            for: sessionID
        ) != .persistenceRefused else {
            await settleNeedsAttention(
                original,
                because: L10n.string("Threading could not save the fix-stage permission mode.")
            )
            return
        }
        environment.agentRuntime.terminate(sessionID: sessionID)
        environment.agentRuntime.discard(sessionID: sessionID)

        guard let assessment = original.result else {
            await settleNeedsAttention(
                original,
                because: L10n.string("The trigger run needs review.")
            )
            return
        }
        var run = original
        run.state = .fixing
        run.holdReason = nil
        run.boundedDiagnostic = nil
        do {
            try await TriggerStore.shared.updateRun(run)
        } catch {
            await settleNeedsAttention(
                original,
                because: L10n.string("The authorized fix agent could not be started.")
            )
            return
        }
        guard container.launchInBackground(
                sessionID: sessionID,
                initialPrompt: TriggerPromptBuilder.fix(
                    runID: original.id,
                    assessment: assessment
                )
              ) else {
            await settleNeedsAttention(
                run,
                because: L10n.string("The authorized fix agent could not be started.")
            )
            return
        }
        sidebar.reload()
    }

    private func settleNeedsAttention(
        _ original: TriggerRun,
        because diagnostic: String,
        holdReason: TriggerRunHoldReason? = nil
    ) async {
        var run = original
        run.state = .needsAttention
        run.holdReason = holdReason
        run.settledAt = Date()
        run.boundedDiagnostic = String(diagnostic.prefix(1_024))
        try? await TriggerStore.shared.updateRun(run)
        presentTriggerReceipt(for: run)
        try? await TriggerRuntime.shared.releaseQueue()
    }

    private func presentTriggerReceipt(for run: TriggerRun) {
        let summary = run.result?.summary
            ?? run.boundedDiagnostic
            ?? L10n.string("The trigger run needs review.")
        let title: String
        switch run.state {
        case .completed:
            title = L10n.string("Automation completed")
        case .failed:
            title = L10n.string("Automation failed")
        default:
            title = L10n.string("Automation needs attention")
        }
        toastPresenter(ToastRequest(
            message: title,
            detail: summary,
            dwell: ToastDefaults.unattendedDwell
        ))
        // Off-screen delivery is `TriggerRunAlerts`' decision: failures only, once per run,
        // Mac and paired iPhone. The name is read from the store because a run refused before
        // its session started has no session title to borrow.
        Task { @MainActor in
            let name = (try? await TriggerStore.shared.trigger(id: run.triggerID))?.definition.name
            TriggerRunAlerts.shared.announce(run, automationName: name)
        }
    }
}
