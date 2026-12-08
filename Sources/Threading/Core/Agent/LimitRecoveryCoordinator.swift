import Foundation

// MARK: - Limit Recovery Coordinator

/// Watches live terminal sessions for a usage-limit refusal and carries out the user's chosen
/// `LimitRecoveryPolicy` — the recovery half of `limit-recovery.md`, built on the detection
/// half (`ObservedUsageLimit` and its reader).
///
/// The poll is a `stat` per live session unless a transcript grew (`TranscriptFactReader`'s
/// gate), at `UsageLimitDefaults.pollInterval` — the interval that reader's own defaults
/// document for exactly this consumer. The reader calls back only when the answer *moves*, so
/// one refusal is handled once: the standing stop stays constant until the provider produces a
/// newer outcome, and the next refusal is a new value even when its sentence is unchanged.
///
/// Everything it does is journaled to `EventLog.Category.limitRecovery`, because a recovery is
/// invisible by construction — it acts precisely when nobody is watching — and "it did
/// nothing", "it read a screen that was not the chooser" and "the schedule was refused" are
/// unrelated failures that look identical without a record.
@MainActor
final class LimitRecoveryCoordinator {

    // MARK: - Dependencies

    /// What the decision reads and writes, injected so a refusal's whole path (the chain, the
    /// boundary, the budget, the wait, the park) is exercised in a test with stated logins,
    /// readings and stores rather than the developer's own. The app's are assembled in `shared`.
    struct Dependencies {
        /// The surface wearing the park: a terminal's tracker or a rendered conversation, and
        /// with `running` only while its agent runs.
        var parkingSurface: @MainActor (_ sessionID: SessionID, _ running: Bool) -> (any AgentLimitParkingSurface)?
        /// The refusal a rendered conversation's own stream typed for its last turn.
        var conversationStop: @MainActor (SessionID) -> UsageLimitStop?
        /// A terminal's refusal read from its transcript now, off the main actor, for a caller
        /// that must not act before recovery has looked (`examineStopNow`). Nil when it ends on
        /// nothing, or when the session's agent changed while it was read.
        var readStopNow: @MainActor (SessionID) async -> UsageLimitObservation?
        /// The login a session is on, and the others it could move to.
        var account: @MainActor (AgentSession) -> AgentAccount?
        var destinations: @MainActor (AgentSession) -> [AgentAccount]
        var companies: @MainActor () -> ProjectDefaultAccounts.Companies
        var usage: AccountUsageService
        var scheduled: ScheduledMessageStore
        var suggestions: LimitEscapeSuggestionStore
        var center: NotificationCenter
    }

    // MARK: - Properties

    static let shared = LimitRecoveryCoordinator(dependencies: Dependencies(
        parkingSurface: { sessionID, running in
            running
                ? AgentRuntime.shared.runningLimitParkingSurface(for: sessionID)
                : AgentRuntime.shared.limitParkingSurface(for: sessionID)
        },
        conversationStop: { sessionID in
            AgentRuntime.shared.conversationUsageLimit(for: sessionID)
                .flatMap { NativeUsageLimitRefusal.isLive($0) ? $0 : nil }
        },
        readStopNow: { sessionID in
            guard let session = ProjectStore.shared.session(withID: sessionID),
                  let project = ProjectStore.shared.executionProject(forSessionID: sessionID),
                  let ownership = AgentRuntime.shared.transcriptObservation(for: sessionID)
            else { return nil }
            let observation = await ObservedUsageLimit.readObservationNow(for: session, in: project)
            return AgentRuntime.shared.isCurrent(ownership) ? observation : nil
        },
        account: { AgentAccountDiscovery.account(for: $0.kind, handle: $0.accountHandle) },
        destinations: { SessionMigration.destinations(for: $0) },
        companies: { .live },
        usage: .shared,
        scheduled: .shared,
        suggestions: .shared,
        center: .default
    ))

    private let dependencies: Dependencies

    private var timer: Timer?

    /// The recovery attempt that owns each session's refusal.
    ///
    /// Identity matters because usage refreshes and chooser reads are asynchronous. Clearing a
    /// refusal and then seeing a newer one must make every callback from the older attempt a
    /// no-op rather than letting stale state schedule or type into the new turn.
    private var recovering: [SessionID: UUID] = [:]

    /// The refusal currently standing over each flagged session, held only until the policy has
    /// decided what to do with it — the durable half is `LimitEscapeSuggestionStore`, which both
    /// this and the rendered-conversation surface feed.
    private var parked: [SessionID: UsageLimitStop] = [:]

    /// A failed background task is not the parent session's refusal until the parent terminal
    /// shows Claude's limit chooser or inline notice. These attempts bridge the short write/paint
    /// race without admitting a child failure on transcript text alone.
    private struct TerminalConfirmation {
        let id: UUID
        let observation: UsageLimitObservation
    }
    private var terminalConfirmations: [SessionID: TerminalConfirmation] = [:]

    /// A complete but non-matching screen is a rejected candidate, not something to re-read every
    /// five seconds forever. A new provider record has a new identity and gets its own attempt.
    private var rejectedTerminalConfirmations: [SessionID: String] = [:]

    /// How much login-hopping each session has done unattended. The floor under the two policies
    /// that move a conversation, and the guard the interactive escape deliberately does without —
    /// see `LimitRecoveryBudget`.
    private var budget = LimitRecoveryBudget()

    /// The refusal each rendered conversation last handed in, so asking again for the same one
    /// (`examineStopNow` after the turn already did) is not a second decision. Cleared when the
    /// conversation speaks again or moves. One entry per conversation that was refused.
    private var conversationStops: [SessionID: UsageLimitStop] = [:]

    /// Callers waiting on a delegated-work candidate's screen verdict (`examineStopNow`), resumed
    /// when that confirmation ends either way. Bounded by the confirmation's own retries.
    private var confirmationWaiters: [SessionID: [CheckedContinuation<Void, Never>]] = [:]

    // MARK: - Initialization

    init(dependencies: Dependencies) {
        self.dependencies = dependencies
    }

    private func beginRecovery(for sessionID: SessionID) -> UUID? {
        guard recovering[sessionID] == nil else { return nil }
        let attemptID = UUID()
        recovering[sessionID] = attemptID
        return attemptID
    }

    private func ownsRecovery(_ attemptID: UUID, for sessionID: SessionID) -> Bool {
        recovering[sessionID] == attemptID
    }

    private func finishRecovery(_ attemptID: UUID, for sessionID: SessionID) {
        guard ownsRecovery(attemptID, for: sessionID) else { return }
        recovering.removeValue(forKey: sessionID)
    }

    // MARK: - Public Methods

    /// Starts the poll. Refuses under a hosted test bundle for `UsageWindowPoker`'s reason:
    /// a background process that types into the developer's own sessions is not a failure
    /// anyone should be able to reach by running the suite.
    func start() {
        guard NSClassFromString("XCTestCase") == nil, timer == nil else { return }

        timer = Timer.scheduledTimer(
            withTimeInterval: UsageLimitDefaults.pollInterval,
            repeats: true
        ) { _ in
            Task { @MainActor in
                LimitRecoveryCoordinator.shared.poll()
            }
        }
        ThreadingLogger.agent.debug("Limit recovery watching live sessions")
    }

    /// A successful account move invalidates every fact scoped to the login the session left.
    ///
    /// `ObservedUsageLimit.transcriptWasMigrated` seeds the destination reader with nil at the
    /// copied byte boundary. Nil-to-nil deliberately raises no reader callback, so the ordinary
    /// transcript-cleared path cannot lower an already-standing park or offer on its own.
    func accountWasMigrated(for sessionID: SessionID) {
        endTerminalConfirmation(for: sessionID)
        rejectedTerminalConfirmations.removeValue(forKey: sessionID)
        limitReadingMoved(sessionID, stop: nil, accountWasMigrated: true)
    }

    // MARK: - Public Methods — Rendered Conversations

    /// A rendered conversation's live turn was refused over a spent limit (`companies.md` D9).
    ///
    /// The same decision a terminal's transcript refusal gets, through the same routine: the
    /// chain, the boundary, the budget, the wait for the first login back, the receipts and the
    /// journal. Only the terminal's own steps are skipped, because there is no chooser on a
    /// rendered conversation to answer and no screen to confirm a refusal against: its stream
    /// typed the refusal for the turn it sent. Called before the turn's closing edge is drawn,
    /// so whoever settles on that edge finds recovery already holding the conversation.
    ///
    /// Never for replay: a refusal in history is history, and a policy that acted on one would
    /// move a conversation for a turn that ended before the app last started.
    func conversationTurnRefused(_ sessionID: SessionID, stop: UsageLimitStop) {
        guard conversationStops[sessionID] != stop else { return }
        conversationStops[sessionID] = stop
        EventLog.shared.record(.limitRecovery, "Rendered conversation handed its refusal to recovery", [
            "session": sessionID.uuidString,
            "record": stop.recordID ?? ""
        ])
        limitReadingMoved(sessionID, stop: stop)
    }

    /// A rendered conversation began a live turn, which is its refusal lifting: the user's
    /// prompt, a scheduled send or recovery's own continuation. What the transcript's newer
    /// outcome is to a terminal.
    func conversationRefusalCleared(_ sessionID: SessionID) {
        limitReadingMoved(sessionID, stop: nil)
    }

    // MARK: - Public Methods — Looking Now

    /// Has recovery taken this conversation's stop? Asked by an owner about to act on a turn that
    /// ended without a result, so that it acts after recovery has looked rather than before
    /// (`companies.md` D7): an automation run that would settle as needing attention while its
    /// chat is being moved on.
    ///
    /// Looks now rather than waiting for the poll. A rendered conversation hands in the refusal
    /// its stream typed; a terminal's transcript is read once, off the main actor, and a
    /// background-task candidate is waited on through its own bounded screen confirmation. A
    /// stop already being carried answers at once and is never decided twice.
    func examineStopNow(_ sessionID: SessionID) async -> Bool {
        if isCarrying(sessionID) { return true }

        if let stop = dependencies.conversationStop(sessionID) {
            conversationTurnRefused(sessionID, stop: stop)
            return isCarrying(sessionID)
        }

        if let observation = await dependencies.readStopNow(sessionID) {
            // A refusal only: an empty read is the poll's to report, and acting on it here would
            // cancel a continuation recovery filed a moment ago.
            if !isCarrying(sessionID) {
                limitObservationMoved(sessionID, observation: observation)
            }
            await waitForTerminalConfirmation(of: sessionID)
        }
        return isCarrying(sessionID)
    }

    /// Recovery gave a conversation up after it was parked or moved: a relaunch in the background
    /// that did not come up, or a continuation that could not be delivered. The owed continuation
    /// is failed with the reason, so nothing retries it, and the session is flagged with the
    /// offer standing, as any stand-down leaves it.
    func continuationFailed(for sessionID: SessionID, reason: String, sentence: String) {
        for message in dependencies.scheduled.messages(for: sessionID)
        where message.purpose == .limitRecovery && message.state.isOwed {
            dependencies.scheduled.fail(message.id, reason: sentence)
        }
        dependencies.suggestions.clearReceipt(sessionID)
        offerEscape(for: sessionID)
        dependencies.suggestions.note(problem: sentence, for: sessionID)
        noteAutomaticResumeFailed(for: sessionID, reason: reason)
    }

    /// What recovery is doing with a conversation it carries, for the surfaces that would
    /// otherwise call a parked chat finished: `watch_session`, and a parent's mail.
    func pause(of sessionID: SessionID) -> LimitRecoveryPause? {
        guard let session = ProjectStore.shared.session(withID: sessionID) else { return nil }
        let own = dependencies.account(session)
        let owed = dependencies.scheduled.messages(for: sessionID).filter {
            $0.purpose == .limitRecovery && $0.state.isOwed
        }
        if let pause = LimitRecoveryPause.waiting(
            in: owed,
            loginName: { accountID in
                // A wait names another login only when it moves there; nil is its own.
                guard let accountID else { return own.map(AccountName.display(for:)) }
                return self.dependencies.destinations(session)
                    .first { $0.id == accountID }
                    .map(AccountName.display(for:))
            }
        ) {
            return pause
        }
        return isCarrying(sessionID) ? .recovering : nil
    }

    // MARK: - Private Methods — Detection

    private func poll() {
        for sessionID in AgentRuntime.shared.liveSessionIDs {
            guard let session = ProjectStore.shared.session(withID: sessionID),
                  let project = ProjectStore.shared.executionProject(forSessionID: sessionID),
                  let ownership = AgentRuntime.shared.transcriptObservation(for: sessionID)
            else { continue }

            // A read may land before the process is running or after its ownership changed.
            // Changed-only reader callbacks cannot retry that delivery. Reconcile the current
            // source's cache too; parked/recovering identity keeps an accepted refusal idempotent.
            if AgentRuntime.shared.isRunning(sessionID: sessionID),
               let known = ObservedUsageLimit.knownObservation(for: session, in: project) {
                limitObservationMoved(sessionID, observation: known)
            }

            // A runtime that records no refusal produces no source and no callback, so the
            // capability table decides here, not a branch.
            ObservedUsageLimit.revalidateObservation(
                for: session,
                in: project
            ) { [weak self] observation in
                guard AgentRuntime.shared.isCurrent(ownership) else { return }
                self?.limitObservationMoved(sessionID, observation: observation)
            }
        }
    }

    private func limitObservationMoved(
        _ sessionID: SessionID,
        observation: UsageLimitObservation?
    ) {
        guard let observation else {
            endTerminalConfirmation(for: sessionID)
            rejectedTerminalConfirmations.removeValue(forKey: sessionID)
            limitReadingMoved(sessionID, stop: nil)
            return
        }

        guard observation.requiresTerminalConfirmation else {
            endTerminalConfirmation(for: sessionID)
            rejectedTerminalConfirmations.removeValue(forKey: sessionID)
            limitReadingMoved(sessionID, stop: observation.stop)
            return
        }

        beginTerminalConfirmation(observation, for: sessionID)
    }

    private func beginTerminalConfirmation(
        _ observation: UsageLimitObservation,
        for sessionID: SessionID
    ) {
        let identity = confirmationIdentity(of: observation)
        guard parked[sessionID] != observation.stop,
              rejectedTerminalConfirmations[sessionID] != identity,
              terminalConfirmations[sessionID]?.observation != observation,
              let terminal = dependencies.parkingSurface(sessionID, true)
                as? any AgentTerminalLimitRecoverySurface
        else { return }

        let confirmation = TerminalConfirmation(id: UUID(), observation: observation)
        terminalConfirmations[sessionID] = confirmation
        confirmTerminalLimit(
            confirmation,
            on: terminal,
            for: sessionID,
            attempt: 0
        )
    }

    private func confirmTerminalLimit(
        _ confirmation: TerminalConfirmation,
        on terminal: any AgentTerminalLimitRecoverySurface,
        for sessionID: SessionID,
        attempt: Int
    ) {
        guard terminalConfirmations[sessionID]?.id == confirmation.id else { return }

        let lines = terminal.visibleTerminalScreenLines()
        switch LimitChooserReading.read(screenLines: lines) {
        case .chooser, .notice:
            guard let stop = confirmation.observation.confirmedStop(screenLines: lines) else {
                resumeConfirmationWaiters(for: sessionID)
                return
            }
            endTerminalConfirmation(for: sessionID)
            rejectedTerminalConfirmations.removeValue(forKey: sessionID)
            EventLog.shared.record(
                .limitRecovery,
                "Background-task limit confirmed by the live terminal",
                [
                    "session": sessionID.uuidString,
                    "record": stop.recordID ?? ""
                ]
            )
            limitReadingMoved(sessionID, stop: stop)

        case .absent(let reason):
            guard attempt < LimitRecoveryDefaults.chooserReadAttempts else {
                endTerminalConfirmation(for: sessionID)
                rejectedTerminalConfirmations[sessionID] = confirmationIdentity(
                    of: confirmation.observation
                )
                EventLog.shared.record(
                    .limitRecovery,
                    "Background-task limit was not a parent-session stop",
                    [
                        "session": sessionID.uuidString,
                        "reason": reason,
                        "screen": Self.screenSample(lines)
                    ]
                )
                return
            }

            DispatchQueue.main.asyncAfter(
                deadline: .now() + LimitRecoveryDefaults.chooserReadDelay
            ) {
                self.confirmTerminalLimit(
                    confirmation,
                    on: terminal,
                    for: sessionID,
                    attempt: attempt + 1
                )
            }
        }
    }

    private func confirmationIdentity(of observation: UsageLimitObservation) -> String {
        observation.stop.recordID
            ?? "\(observation.stop.message)|\(observation.stop.resetHint ?? "")"
    }

    /// Ends a screen confirmation either way, and tells whoever was waiting on its verdict.
    private func endTerminalConfirmation(for sessionID: SessionID) {
        terminalConfirmations.removeValue(forKey: sessionID)
        resumeConfirmationWaiters(for: sessionID)
    }

    private func resumeConfirmationWaiters(for sessionID: SessionID) {
        for waiter in confirmationWaiters.removeValue(forKey: sessionID) ?? [] {
            waiter.resume()
        }
    }

    /// Returns once a confirmation in flight for this session has its verdict, at once when none
    /// is. Bounded by the confirmation's own re-reads (`chooserReadAttempts`), never a timer.
    private func waitForTerminalConfirmation(of sessionID: SessionID) async {
        guard terminalConfirmations[sessionID] != nil else { return }
        await withCheckedContinuation { continuation in
            confirmationWaiters[sessionID, default: []].append(continuation)
        }
    }

    private func limitReadingMoved(
        _ sessionID: SessionID,
        stop: UsageLimitStop?,
        accountWasMigrated: Bool = false
    ) {
        guard let stop else {
            // The provider produced a newer outcome — the continuation landed, or the user's
            // retry was accepted. Tell that to the tracker rather than leaving it to the
            // turn-start hook: a session whose hooks never arrived has no other way back, and
            // the mark is the one thing on the row that
            // would otherwise outlive what it describes.
            recovering.removeValue(forKey: sessionID)
            parked.removeValue(forKey: sessionID)
            conversationStops.removeValue(forKey: sessionID)
            let obsolete = dependencies.scheduled.messages(for: sessionID)
                .filter { $0.isOwedLimitRecoveryContinuation && !dependencies.scheduled.isClaimed($0.id) }
            if !obsolete.isEmpty {
                let cancelled = dependencies.scheduled
                    .cancelLimitRecoveryContinuations(for: sessionID)
                EventLog.shared.record(.limitRecovery, cancelled
                    ? "Cleared refusal cancelled its obsolete continuation"
                    : "Cleared refusal could not cancel its obsolete continuation", [
                    "session": sessionID.uuidString,
                    "count": String(obsolete.count)
                ])
            }
            if accountWasMigrated {
                dependencies.suggestions.accountWasMigrated(for: sessionID)
            } else {
                dependencies.suggestions.refusalCleared(for: sessionID)
            }
            dependencies.parkingSurface(sessionID, false)?.noteLimitCleared()
            ThreadingLogger.agent.debug(
                "Limit stop cleared for \(sessionID.uuidString, privacy: .public)"
            )
            return
        }
        guard parked[sessionID] != stop else { return }
        if recovering[sessionID] != nil {
            // A new refusal supersedes the asynchronous recovery of the old one. Its callbacks
            // carry the old attempt id and will refuse themselves below.
            recovering.removeValue(forKey: sessionID)
            EventLog.shared.record(.limitRecovery, "New refusal superseded an in-flight recovery", [
                "session": sessionID.uuidString,
                "record": stop.recordID ?? ""
            ])
        }
        guard let attemptID = beginRecovery(for: sessionID) else { return }
        parked[sessionID] = stop

        EventLog.shared.record(.limitRecovery, "Usage-limit refusal read from a transcript", [
            "session": sessionID.uuidString,
            "message": stop.message,
            "resetHint": stop.resetHint ?? ""
        ])

        guard let terminal = dependencies.parkingSurface(sessionID, true) else {
            // Dormant by the time the poll saw it. Nothing to type into and nothing to park;
            // the refusal will still be the newest message if the session is resumed.
            EventLog.shared.record(.limitRecovery, "Refusal seen with no live process", [
                "session": sessionID.uuidString
            ])
            // A rendered conversation's refusal is still standing on its own surface, so its
            // offer is still owed (`flagOnly`'s answer, and what it had before recovery).
            if conversationStops[sessionID] == stop {
                dependencies.suggestions.refusalStands(stop, for: sessionID)
            }
            parked.removeValue(forKey: sessionID)
            finishRecovery(attemptID, for: sessionID)
            return
        }

        // The chat's answer, then its checkout's, then its login's company, then Settings'.
        // Resolved per session rather than read globally because arming this is the narrow
        // statement — see `LimitRecoveryResolution`.
        let answer = LimitRecoveryResolution.answer(
            forSessionID: sessionID,
            companies: dependencies.companies()
        )
        let answeringCompany = answer.company?.id.uuidString ?? ""

        switch answer.policy {
        case .flagOnly:
            // Finished before the park is raised: the park is the turn's end, and whoever reads
            // that edge (a watch, a held automation run) must find nothing carrying the chat.
            finishRecovery(attemptID, for: sessionID)
            terminal.noteLimitParked(recoveryArmed: false)
            EventLog.shared.record(.limitRecovery, "Session flagged, policy leaves it to the user", [
                "session": sessionID.uuidString,
                "scope": String(describing: answer.scope),
                "company": answeringCompany
            ])
            offerEscape(for: sessionID)

        case .waitForReset:
            EventLog.shared.record(.limitRecovery, "Recovery armed by policy", [
                "session": sessionID.uuidString,
                "scope": String(describing: answer.scope),
                "company": answeringCompany
            ])
            armWaitForReset(
                sessionID,
                terminal: terminal,
                trigger: .policy,
                attemptID: attemptID
            )

        case .resumeOnBestAccount, .resumeVia:
            EventLog.shared.record(.limitRecovery, "Account recovery armed by policy", [
                "session": sessionID.uuidString,
                "scope": String(describing: answer.scope),
                "policy": answer.policy.rawValue,
                "company": answeringCompany
            ])
            armAccountResume(
                sessionID,
                terminal: terminal,
                policy: answer.policy,
                attemptID: attemptID
            )
        }
    }

    // MARK: - Public Methods — Arming By Hand

    /// Arms stop-and-wait for a refusal that is **already** standing, because somebody pressed
    /// for it on the strip.
    ///
    /// The same routine the policy runs, and deliberately not a second implementation of it: the
    /// chooser is answered by label, the plan is made before anything is typed, and the
    /// continuation rides `ScheduledMessage`. Three things differ, each because a press is
    /// watched where a policy is not — see `armWaitForReset(_:terminal:trigger:)`.
    ///
    /// Reachable for a rendered conversation too, which the *policy* never is: that surface has
    /// no chooser to answer, so the keystrokes are skipped and only the schedule is made.
    func armWaitForReset(for sessionID: SessionID) {
        guard dependencies.suggestions.hasStandingRefusal(for: sessionID) else {
            EventLog.shared.record(.limitRecovery, "Wait-for-reset pressed with no refusal standing", [
                "session": sessionID.uuidString
            ])
            return
        }
        // A recovery already in flight owns this refusal; a second arm would type twice.
        guard let attemptID = beginRecovery(for: sessionID) else { return }

        dependencies.suggestions.setBusy(.waitForReset, for: sessionID)
        EventLog.shared.record(.limitRecovery, "Wait-for-reset pressed", [
            "session": sessionID.uuidString
        ])

        // A rendered conversation wears the park too, and has no chooser to answer: the arm
        // below asks the surface for its terminal half and skips the keystrokes without one.
        let terminal = dependencies.parkingSurface(sessionID, true)

        armWaitForReset(
            sessionID,
            terminal: terminal,
            trigger: .press,
            attemptID: attemptID
        )
    }

    // MARK: - Private Methods — Wait For Reset

    /// Who asked for the recovery, which decides only how a *refusal to act* is reported.
    ///
    /// A policy acts when nobody is watching, so it degrades to `flagOnly` and says why in the
    /// journal — that is the whole of `limit-recovery.md`'s "wrong in one direction only" rule.
    /// A press is watched, and somebody is owed an answer on the strip they pressed.
    private enum RecoveryTrigger {
        case policy
        case press

        /// A policy that moves the conversation to another login. Unattended like `policy`, and
        /// yet it reports its failures the way a press does: `armAccountResume` publishes the
        /// standing refusal *before* it tries anything, so the offer is already on screen and
        /// recomputing it would clear the dismissal and wipe the sentence being written. Named
        /// separately all the same, because "nobody pressed this" is what the journal needs to
        /// say when somebody asks weeks later why their conversation moved.
        case policyAccountResume
    }

    /// The plan is computed before anything is typed, the chooser is answered before anything
    /// is scheduled, and every exit that is not "armed" flags the session instead — a policy
    /// whose precondition fails degrades to `flagOnly`, it never improvises.
    ///
    /// A nil terminal is the chooser-less case: a rendered conversation, or a terminal whose
    /// process is already gone. Nothing to type into is not a failure — the schedule is the part
    /// that matters, and delivery has its own rules about finding a prompt.
    private func armWaitForReset(
        _ sessionID: SessionID,
        terminal: (any AgentLimitParkingSurface)?,
        trigger: RecoveryTrigger,
        attemptID: UUID
    ) {
        guard ownsRecovery(attemptID, for: sessionID) else { return }
        // The transcript has already ended the refused turn. Keep the row truthful while the
        // fresh usage read and chooser verification are in flight; a failure below converts
        // this quiet recovering park into the visible flagged one.
        terminal?.noteLimitParked(recoveryArmed: true)
        let refusalRecordID = parked[sessionID]?.recordID

        // Seeing the same standing refusal again after a relaunch must not answer its chooser or
        // file a second send. Identity makes this precise: a newer refusal with the same words is
        // not covered by the old continuation and proceeds to a fresh plan below.
        let existing = dependencies.scheduled.messages(for: sessionID)
        if Self.recoveryContinuationAlreadyArmed(
            in: existing,
            forRefusalRecordID: refusalRecordID
        ) {
            terminal?.noteLimitParked(recoveryArmed: true)
            EventLog.shared.record(.limitRecovery, "Continuation for this refusal already scheduled", [
                "session": sessionID.uuidString,
                "record": refusalRecordID ?? ""
            ])
            if trigger == .press { dependencies.suggestions.clear(sessionID) }
            finishRecovery(attemptID, for: sessionID)
            return
        }

        // The refusal is newer than any usage poll. Do not read the cache on the line after
        // starting an asynchronous refresh: wait for the freshest reading pacing permits, then
        // choose the window from that settled snapshot.
        continuationPlan(for: sessionID) { [weak self] plan in
            guard let self, self.ownsRecovery(attemptID, for: sessionID) else { return }
            guard let plan else {
                self.standDown(
                    sessionID,
                    terminal: terminal,
                    trigger: trigger,
                    attemptID: attemptID,
                    because: "no current usage reading to schedule against",
                    sentence: LimitRecoveryStrings.noReadingProblem
                )
                return
            }

            self.continueArmingWaitForReset(
                sessionID,
                terminal: terminal,
                trigger: trigger,
                attemptID: attemptID,
                refusalRecordID: refusalRecordID,
                plan: plan
            )
        }
    }

    private func continueArmingWaitForReset(
        _ sessionID: SessionID,
        terminal surface: (any AgentLimitParkingSurface)?,
        trigger: RecoveryTrigger,
        attemptID: UUID,
        refusalRecordID: String?,
        plan: ContinuationPlan
    ) {
        guard ownsRecovery(attemptID, for: sessionID) else { return }

        // The chooser is a terminal's alone. A rendered conversation, or a terminal whose process
        // is already gone, has nothing to answer, and the schedule is the part that matters.
        guard let terminal = surface as? any AgentTerminalLimitRecoverySurface else {
            EventLog.shared.record(.limitRecovery, "No terminal to answer, scheduling the continuation", [
                "session": sessionID.uuidString
            ])
            scheduleContinuation(
                plan,
                sessionID: sessionID,
                terminal: surface,
                trigger: trigger,
                attemptID: attemptID,
                refusalRecordID: refusalRecordID
            )
            return
        }

        answerChooser(terminal, sessionID: sessionID, attempt: 0) { [weak self] result in
            guard let self, self.ownsRecovery(attemptID, for: sessionID) else { return }

            switch result {
            case .answered(let keystrokes):
                EventLog.shared.record(.limitRecovery, "Limit chooser answered with stop-and-wait", [
                    "session": sessionID.uuidString,
                    "keystrokes": keystrokes
                ])
                self.scheduleContinuation(
                    plan,
                    sessionID: sessionID,
                    terminal: terminal,
                    trigger: trigger,
                    attemptID: attemptID,
                    refusalRecordID: refusalRecordID
                )

            case .noticeOnly:
                // The refusal's other shape: the sentence printed inline and the CLI already
                // back at its prompt. Nothing to answer is not a failure — the keystrokes are
                // skipped and the continuation is scheduled all the same.
                EventLog.shared.record(.limitRecovery, "No chooser to answer, the CLI printed the notice", [
                    "session": sessionID.uuidString
                ])
                self.scheduleContinuation(
                    plan,
                    sessionID: sessionID,
                    terminal: terminal,
                    trigger: trigger,
                    attemptID: attemptID,
                    refusalRecordID: refusalRecordID
                )

            case .unreadable(let reason, let screen):
                self.standDown(
                    sessionID,
                    terminal: terminal,
                    trigger: trigger,
                    attemptID: attemptID,
                    because: reason,
                    sentence: LimitRecoveryStrings.unreadableScreenProblem,
                    screen: screen
                )
            }
        }
    }

    /// Whether a limit-recovery continuation is already owed for this session.
    ///
    /// One predicate, two readers: the arm refuses to file a second send, and the strip stops
    /// offering what is already filed. They were separate once and that is exactly how a button
    /// comes to offer something the code behind it declines to do.
    static func hasOwedContinuation(for sessionID: SessionID) -> Bool {
        ScheduledMessageStore.shared.messages(for: sessionID)
            .contains { $0.isOwedLimitRecoveryContinuation }
    }

    /// Whether recovery is carrying this conversation on: a decision in flight, a move under way,
    /// or a continuation owed — the wait for a reset, or the word filed after a move.
    ///
    /// What keeps an automation run open while its chat is moved or parked for a reset
    /// (`companies.md` D7): the run settles when this turns false with the chat ended, or when
    /// recovery says it gave up (`LimitRecoveryDidGiveUp`).
    func isCarrying(_ sessionID: SessionID) -> Bool {
        recovering[sessionID] != nil
            || dependencies.suggestions.suggestion(for: sessionID)?.busy == .moveAccount
            || dependencies.scheduled.messages(for: sessionID).contains {
                $0.purpose == .limitRecovery && $0.state.isOwed
            }
    }

    /// Whether one refusal already owns a durable continuation.
    ///
    /// Kept pure so the identity contract is testable without touching the developer's shared
    /// scheduled-message store. A runtime without record identities may have only one standing
    /// refusal, so its existing recovery is the conservative match.
    static func recoveryContinuationAlreadyArmed(
        in messages: [ScheduledMessage],
        forRefusalRecordID recordID: String?
    ) -> Bool {
        messages.contains { message in
            guard message.isOwedLimitRecoveryContinuation else { return false }
            guard let recordID else { return message.limitRecoveryRecordID == nil }
            return message.limitRecoveryRecordID == recordID
        }
    }

    /// Which window stops this session and when it lifts — the same window the toolbar pill
    /// gauges, read from the cache the same way.
    private struct ContinuationPlan {
        let windowID: String
        let windowName: String
        let dueAt: Date
        /// The login to move to when the continuation fires, when it is not the session's own:
        /// every login of the company was out and this one comes back first (`companies.md` D8).
        var accountID: AccountID? = nil
        /// What the ribbon says while the conversation waits across its company, in place of the
        /// offer the wait answered. Nil for the plain wait, which the scheduled strip names.
        var receipt: LimitRecoveryReceipt? = nil
        /// The login waited for, by name, for whoever is told of the park.
        var loginName: String? = nil
    }

    private func continuationPlan(
        for sessionID: SessionID,
        completion: @escaping @MainActor (ContinuationPlan?) -> Void
    ) {
        guard let session = ProjectStore.shared.session(withID: sessionID),
              let account = dependencies.account(session)
        else { return completion(nil) }

        let model = session.model ?? AgentModels.defaultModel(for: session.kind, account: account)
        let usageService = dependencies.usage
        usageService.refresh(account, force: true) {
            let now = Date()
            guard let usage = Self.settledUsageForRecovery(
                from: usageService.reading(for: account)
            ),
                  let window = usage.bindingWindow(at: now, metering: model),
                  let resetsAt = window.resetsAt, resetsAt > now
            else { return completion(nil) }

            EventLog.shared.record(.limitRecovery, "Fresh usage reading selected the recovery window", [
                "session": sessionID.uuidString,
                "window": window.compactName,
                "observedAt": ISO8601DateFormatter().string(from: usage.observedAt),
                "fraction": window.fraction.map { String($0) } ?? ""
            ])
            completion(ContinuationPlan(
                windowID: window.id,
                windowName: window.compactName,
                dueAt: resetsAt.addingTimeInterval(PresetDefaults.resetPadding),
                loginName: AccountName.display(for: account)
            ))
        }
    }

    /// A failed refresh deliberately leaves the last good value available for display, but that
    /// stale value is not safe to schedule from. Recovery either receives the current reading or
    /// stands down; it never converts a fetch failure into a confidently wrong reset window.
    static func settledUsageForRecovery(from reading: AccountUsageReading) -> AccountUsage? {
        guard case .current(let usage) = reading else { return nil }
        return usage
    }

    private func scheduleContinuation(
        _ plan: ContinuationPlan,
        sessionID: SessionID,
        terminal: (any AgentLimitParkingSurface)?,
        trigger: RecoveryTrigger,
        attemptID: UUID,
        refusalRecordID: String?
    ) {
        guard ownsRecovery(attemptID, for: sessionID) else { return }

        let owed = dependencies.scheduled.messages(for: sessionID)
            .filter { $0.isOwedLimitRecoveryContinuation }
        guard owed.count <= 1 else {
            standDown(
                sessionID,
                terminal: terminal,
                trigger: trigger,
                attemptID: attemptID,
                because: "multiple automatic continuations were owed for one session",
                sentence: LimitRecoveryStrings.conflictingSchedulesProblem
            )
            return
        }

        let previous = owed.first
        let message = ScheduledMessage(
            id: previous?.id ?? ScheduledMessageID(),
            createdAt: previous?.createdAt ?? Date(),
            dueAt: plan.dueAt,
            target: .session(sessionID),
            text: LimitRecoveryDefaults.continuationText,
            anchor: .usageWindowReset(windowID: plan.windowID),
            purpose: .limitRecovery,
            limitRecoveryRecordID: refusalRecordID,
            limitRecoveryAccountID: plan.accountID
        )

        let result: Result<ScheduledMessage, ScheduledMessageStore.Refusal>
        if let previous {
            result = dependencies.scheduled.replace(previous.id, with: message)
                ? .success(message)
                : .failure(.writesBlocked)
        } else {
            result = dependencies.scheduled.add(message)
        }

        switch result {
        case .success:
            terminal?.noteLimitParked(recoveryArmed: true)
            EventLog.shared.record(.limitRecovery, previous == nil
                ? "Continuation scheduled for the window reset"
                : "Obsolete recovery continuation replaced", [
                "session": sessionID.uuidString,
                "window": plan.windowName,
                "dueAt": ISO8601DateFormatter().string(from: plan.dueAt),
                "previousWindow": previous?.anchor?.usageWindowID ?? "",
                "previousRecord": previous?.limitRecoveryRecordID ?? "",
                "record": refusalRecordID ?? "",
                "login": plan.accountID?.description ?? ""
            ])
            ThreadingLogger.agent.info(
                """
                Limit recovery armed for \(sessionID.uuidString, privacy: .public), \
                continuing in \(max(0, Int(plan.dueAt.timeIntervalSinceNow)), privacy: .public) seconds
                """
            )
            // The offer has been taken, so it stops standing there: from here the pending send
            // is the fact, and the composer's scheduled-message strip is what names it. Two
            // strips saying the same thing is the duplication this subsystem avoids by design.
            // A wait across a company is the one exception: the scheduled strip says "continue"
            // and nothing about every login being out or which one it waits for, so the ribbon
            // says that instead of the offer.
            if let receipt = plan.receipt {
                dependencies.suggestions.showReceipt(receipt)
            } else {
                dependencies.suggestions.clear(sessionID)
            }
            finishRecovery(attemptID, for: sessionID)
            // Parked, by the time anyone outside the conversation hears of it: a parent waiting
            // on a subagent, a watch held while this was being decided (`companies.md` D9).
            dependencies.center.post(LimitRecoveryDidPark(
                sessionID: sessionID,
                loginName: plan.loginName,
                dueAt: plan.dueAt
            ))

        case .failure(let refusal):
            standDown(
                sessionID,
                terminal: terminal,
                trigger: trigger,
                attemptID: attemptID,
                because: "the schedule was refused: \(refusal)",
                sentence: ScheduledRefusalText.sentence(for: refusal)
            )
        }
    }

    // MARK: - Private Methods — Moving To Another Login

    /// Carries out `resumeOnBestAccount` or `resumeVia(_:)`: choose a login with room, then hand
    /// the move to the one routine that performs it.
    ///
    /// **The chooser is never answered here, and that is not an oversight.** The refused turn is
    /// already over when the CLI draws it (`limit-recovery.md`'s second measured fact), and this
    /// policy stops the process anyway — `SessionMigration.move` tears the PTY down before it
    /// copies the transcript, so typing into that screen first would be keystrokes into a terminal
    /// about to be discarded.
    ///
    /// **The offer is published before anything is attempted**, rather than only where a recovery
    /// fails. Two things follow: a failure has a strip to write its reason on, and the session is
    /// left exactly where `flagOnly` would leave it — flagged, with the interactive escape standing
    /// over it, so the answer to "the policy could not do it" is a button the user can press.
    private func armAccountResume(
        _ sessionID: SessionID,
        terminal: any AgentLimitParkingSurface,
        policy: LimitRecoveryPolicy,
        attemptID: UUID
    ) {
        guard ownsRecovery(attemptID, for: sessionID) else { return }
        offerEscape(for: sessionID)

        // The logins an automatic move may try, decided once for this refusal and journalled
        // before anything is read: a pinned login is the user's own choice and is not bounded.
        let boundary: LimitRecoveryBoundary? = policy.pinnedAccountID == nil
            ? ProjectStore.shared.session(withID: sessionID).map {
                LimitRecoveryBoundary.live(
                    for: $0,
                    destinations: dependencies.destinations($0),
                    companies: dependencies.companies()
                )
            }
            : nil
        var boundaryFields = boundary?.recordFields ?? [:]
        boundaryFields["session"] = sessionID.uuidString
        if let boundary {
            var detail = boundaryFields
            detail["candidates"] = String(boundary.accountIDs.count)
            detail["pick"] = boundary.pick.rawValue
            EventLog.shared.record(.limitRecovery, "Recovery boundary applied", detail)
        }

        guard budget.admitMigration(for: sessionID) else {
            EventLog.shared.record(.limitRecovery, "Automatic migration budget spent", boundaryFields)
            standDown(
                sessionID,
                terminal: terminal,
                trigger: .policyAccountResume,
                attemptID: attemptID,
                because: "the unattended migration budget for this session is spent",
                sentence: LimitRecoveryStrings.budgetSpentProblem
            )
            return
        }

        // Parked as *recovering* for the seconds the readings take to land, not as flagged: the
        // triangle explains a session nothing is doing anything about, and a row that flashed it
        // while a migration was being decided would be answering its own question wrong. A stand
        // down below lowers it, which is the state the triangle is for.
        terminal.noteLimitParked(recoveryArmed: true)

        resolveResumeTarget(for: sessionID, policy: policy, boundary: boundary) { [weak self] result in
            guard let self, self.ownsRecovery(attemptID, for: sessionID) else { return }

            switch result {
            case .success(let account):
                var detail = boundaryFields
                detail["account"] = account.id.description
                detail["policy"] = policy.rawValue
                EventLog.shared.record(.limitRecovery, "Automatic migration chosen, requesting the move", detail)
                // Announced rather than called, for `LimitEscapeRequested`'s reason: migrating a
                // conversation and putting its pane back is `SessionCoordinator`'s work, and Core
                // holds no controller to ask. The same routine the press runs answers it.
                self.dependencies.center.post(LimitAccountResumeRequested(
                    sessionID: sessionID,
                    accountID: account.id
                ))
                self.parked.removeValue(forKey: sessionID)
                self.finishRecovery(attemptID, for: sessionID)

            case .failure(let refusal):
                var detail = boundaryFields
                detail["reason"] = refusal.reason
                EventLog.shared.record(.limitRecovery, "No destination with room", detail)
                // Inside a company a spent set of logins is not the end of it: the conversation
                // waits for whichever of them comes back first (`companies.md` D8).
                if let boundary, boundary.company != nil, refusal.waitsForFirstLoginBack {
                    self.armWaitForFirstLoginBack(
                        sessionID,
                        terminal: terminal,
                        boundary: boundary,
                        attemptID: attemptID
                    )
                    return
                }
                self.standDown(
                    sessionID,
                    terminal: terminal,
                    trigger: .policyAccountResume,
                    attemptID: attemptID,
                    because: refusal.reason,
                    sentence: refusal.sentence
                )
            }
        }
    }

    // MARK: - Private Methods — Waiting For The First Login Back

    /// Every login of the company is out for this model: wait for whichever comes back first,
    /// the session's own included, and move there when it does (`companies.md` D8).
    ///
    /// The other logins' readings were forced a moment ago by `resolveResumeTarget`; the session's
    /// own is forced here, so every login is compared on numbers fetched for this decision. Only a
    /// settled reading counts (`settledUsageForRecovery`), the fail-closed rule the plain wait
    /// keeps: a fetch that failed leaves that login unknown, and an unknown reset is never waited
    /// on. Then the plain wait's own machinery runs unchanged — the chooser answered with
    /// stop-and-wait, the continuation filed against the awaited window — carrying the login to
    /// move to when it is not the session's own.
    private func armWaitForFirstLoginBack(
        _ sessionID: SessionID,
        terminal: any AgentLimitParkingSurface,
        boundary: LimitRecoveryBoundary,
        attemptID: UUID
    ) {
        guard ownsRecovery(attemptID, for: sessionID) else { return }
        let refusalRecordID = parked[sessionID]?.recordID

        guard let session = ProjectStore.shared.session(withID: sessionID),
              let current = dependencies.account(session),
              let company = boundary.company else {
            standDown(
                sessionID,
                terminal: terminal,
                trigger: .policyAccountResume,
                attemptID: attemptID,
                because: ResumeTargetRefusal.sessionGone.reason,
                sentence: ResumeTargetRefusal.sessionGone.sentence
            )
            return
        }
        let model = LimitEscapeSuggestion.effectiveModel(for: session)
        let others = boundary.accounts(in: dependencies.destinations(session))
        let waitReceipt: (AgentAccount, Date, String?) -> LimitRecoveryReceipt = { target, dueAt, window in
            LimitRecoveryReceipt(
                sessionID: sessionID,
                kind: .waits(until: dueAt),
                companyName: company.name,
                fromName: AccountName.display(for: current),
                toName: AccountName.display(for: target),
                windowName: window
            )
        }

        // A relaunch reading the same refusal again finds the wait it already filed, exactly as
        // the plain wait does, and neither answers the chooser nor files a second send. The
        // ribbon is put back to what that wait is, rather than left offering what it answered.
        let existing = dependencies.scheduled.messages(for: sessionID)
        if Self.recoveryContinuationAlreadyArmed(in: existing, forRefusalRecordID: refusalRecordID) {
            terminal.noteLimitParked(recoveryArmed: true)
            EventLog.shared.record(.limitRecovery, "Continuation for this refusal already scheduled", [
                "session": sessionID.uuidString,
                "record": refusalRecordID ?? ""
            ])
            if let owed = existing.first(where: { $0.isOwedLimitRecoveryContinuation }),
               let dueAt = owed.dueAt {
                let target = owed.limitRecoveryAccountID
                    .flatMap { id in others.first { $0.id == id } } ?? current
                dependencies.suggestions.showReceipt(waitReceipt(target, dueAt, nil))
            }
            finishRecovery(attemptID, for: sessionID)
            return
        }

        let usageService = dependencies.usage
        usageService.refresh(current, force: true) { [weak self] in
            guard let self, self.ownsRecovery(attemptID, for: sessionID) else { return }

            let candidate: (AgentAccount) -> LimitEscapeRanking.Candidate = {
                LimitEscapeRanking.Candidate(
                    accountID: $0.id,
                    usage: Self.settledUsageForRecovery(
                        from: usageService.reading(for: $0)
                    ),
                    limits: CustomLimitSettings.shared.rules(for: $0.id)
                )
            }
            var detail = boundary.recordFields
            detail["session"] = sessionID.uuidString
            guard let wait = LimitRecoveryWait.firstBack(
                current: candidate(current),
                others: others.map(candidate),
                metering: model
            ) else {
                EventLog.shared.record(.limitRecovery, "No company login has a known reset", detail)
                self.standDown(
                    sessionID,
                    terminal: terminal,
                    trigger: .policyAccountResume,
                    attemptID: attemptID,
                    because: "no login of the company has a known reset to wait for",
                    sentence: LimitRecoveryStrings.noKnownResetProblem(company: company.name)
                )
                return
            }

            let target = wait.accountID == current.id
                ? current
                : others.first { $0.id == wait.accountID } ?? current
            let dueAt = wait.resetsAt.addingTimeInterval(PresetDefaults.resetPadding)
            detail["login"] = target.id.description
            detail["window"] = wait.windowName
            detail["dueAt"] = ISO8601DateFormatter().string(from: dueAt)
            EventLog.shared.record(.limitRecovery, "Waits for the first company login back", detail)

            self.continueArmingWaitForReset(
                sessionID,
                terminal: terminal,
                trigger: .policyAccountResume,
                attemptID: attemptID,
                refusalRecordID: refusalRecordID,
                plan: ContinuationPlan(
                    windowID: wait.windowID,
                    windowName: wait.windowName,
                    dueAt: dueAt,
                    accountID: target.id == current.id ? nil : target.id,
                    receipt: waitReceipt(target, dueAt, wait.windowName),
                    loginName: AccountName.display(for: target)
                )
            )
        }
    }

    /// Why a policy could not name a login to carry on under.
    ///
    /// Two words for each: the journal's, which names the defect for whoever reads it weeks later,
    /// and the strip's, which names the situation for whoever finds the session. The same split
    /// `LimitRecoveryStrings` already keeps, for the same reason — "no candidate survived
    /// eligibility" is a diagnosis, not an explanation.
    private enum ResumeTargetRefusal: Error {
        case sessionGone
        case noOtherLogin
        case pinnedLoginGone(AccountID)
        case pinnedLoginHasNoRoom(name: String, reading: String?)

        /// Nothing qualified. The hold is carried when one of the user's *own* limits is what
        /// refused a candidate, because a login fenced off by its owner must never be reported as
        /// spent — that reads as the provider's doing and points the user at the wrong thing. It
        /// is the reason `LimitEscapeRanking.exclusions` exists.
        case noLoginWithRoom(heldByOwnLimit: CustomLimitHold?)

        /// Whether a company may wait this out for its first login back rather than stop: nothing
        /// had room, or there was nothing else to move to. A login gone or a pin is not that.
        var waitsForFirstLoginBack: Bool {
            switch self {
            case .noOtherLogin, .noLoginWithRoom: return true
            case .sessionGone, .pinnedLoginGone, .pinnedLoginHasNoRoom: return false
            }
        }

        var reason: String {
            switch self {
            case .sessionGone:
                return "the session was gone by the time the readings landed"
            case .noOtherLogin:
                return "the runtime routes no other login to move to"
            case .pinnedLoginGone(let accountID):
                return "the pinned login \(accountID.rawValue) is not among this session's destinations"
            case .pinnedLoginHasNoRoom(_, let reading):
                return "the pinned login has no room on a fresh reading: \(reading ?? "no windows")"
            case .noLoginWithRoom(let hold) where hold != nil:
                return "no login has a fresh reading with room, and one is held by the user's own limit"
            case .noLoginWithRoom:
                return "no login has a fresh reading with room"
            }
        }

        var sentence: String {
            switch self {
            case .sessionGone, .noOtherLogin:
                return LimitRecoveryStrings.noOtherLoginProblem
            case .pinnedLoginGone:
                return LimitRecoveryStrings.pinnedLoginGoneProblem
            case .pinnedLoginHasNoRoom(let name, _):
                // The wording the pressed escape already uses when its target turns out to be
                // spent. One sentence for one fact, whoever discovered it.
                return L10n.format("%@ is close to its own limit now.", name)
            case .noLoginWithRoom(let hold):
                // The user's own line gets its own words, in full: "excluded by your limit" is a
                // different fact from "spent", and the one thing that must not happen is a fence
                // the user drew being reported as the provider refusing.
                return hold.map(CustomLimitReceipt.holdReason) ?? LimitRecoveryStrings.noLoginWithRoomProblem
            }
        }
    }

    /// Picks the login this policy names, on readings fetched *now*.
    ///
    /// **Forced, and bounded by the number of logins.** `warmCandidateReadings` asks politely at
    /// detection and may not have landed, and a cached figure deciding where somebody's
    /// conversation goes is the one thing `limit-recovery.md` names as a guard on this feature.
    /// Every pacing rule in `AccountUsageService` still applies, receipt included, so a refusal
    /// cannot become a way to spend a usage endpoint's rate limit faster.
    ///
    /// Choosing is all this does. The press path re-checks the chosen login against the reading
    /// it has by then, which is the guard staying where it already lives rather than being
    /// written twice.
    private func resolveResumeTarget(
        for sessionID: SessionID,
        policy: LimitRecoveryPolicy,
        boundary: LimitRecoveryBoundary?,
        completion: @escaping @MainActor (Result<AgentAccount, ResumeTargetRefusal>) -> Void
    ) {
        guard let session = ProjectStore.shared.session(withID: sessionID) else {
            return completion(.failure(.sessionGone))
        }

        let model = LimitEscapeSuggestion.effectiveModel(for: session)
        // Capability-gated already, which is why nothing here names a provider: a runtime that
        // routes no accounts offers no destinations and the policy simply cannot apply.
        let destinations = dependencies.destinations(session)
        guard !destinations.isEmpty else { return completion(.failure(.noOtherLogin)) }

        // The boundary says which logins an automatic move may try and how they are read
        // (`LimitRecoveryBoundary`): inside the login's company only its logins, narrowed by the
        // project's own list where that names some; else the project's own list; else every
        // other login. In order takes the first with room rather than the login with the most
        // headroom, which is reliably the one being saved; a pool asks for the most headroom.
        let candidates: [AgentAccount]
        if let pinned = policy.pinnedAccountID {
            guard let match = destinations.first(where: { $0.id == pinned }) else {
                return completion(.failure(.pinnedLoginGone(pinned)))
            }
            candidates = [match]
        } else if let boundary {
            candidates = boundary.accounts(in: destinations)
            guard !candidates.isEmpty else { return completion(.failure(.noOtherLogin)) }
        } else {
            candidates = destinations
        }

        var remaining = candidates.count
        let usageService = dependencies.usage
        for account in candidates {
            usageService.refresh(account, force: true) {
                remaining -= 1
                guard remaining == 0 else { return }

                let values = candidates.map {
                    LimitEscapeRanking.Candidate(
                        accountID: $0.id,
                        usage: usageService.usage(for: $0),
                        limits: CustomLimitSettings.shared.rules(for: $0.id)
                    )
                }

                // A login the user fenced off is refused by the ranking like any other, and named
                // here so the refusal can say *whose* line stopped it.
                let heldByOwnLimit = LimitEscapeRanking.exclusions(values).first?.hold

                if policy.pinnedAccountID != nil {
                    guard let candidate = values.first, let account = candidates.first else {
                        return completion(.failure(.noLoginWithRoom(heldByOwnLimit: heldByOwnLimit)))
                    }
                    // Degraded, and deliberately **not** escalated to whichever login now ranks
                    // best: a pinned answer names one login, and choosing a different one on the
                    // user's behalf is the escalation `limit-recovery.md` refuses. The strip
                    // offers the ranked login instead, for a press.
                    guard LimitEscapeRanking.hasHeadroom(candidate, metering: model) else {
                        // A pin the user's own limit is holding says so in that limit's words,
                        // rather than reporting their own fence back to them as a spent account.
                        guard heldByOwnLimit == nil else {
                            return completion(.failure(.noLoginWithRoom(
                                heldByOwnLimit: heldByOwnLimit
                            )))
                        }
                        return completion(.failure(.pinnedLoginHasNoRoom(
                            name: AccountName.display(for: account),
                            reading: candidate.usage?.compactSummary(metering: model)
                        )))
                    }
                    return completion(.success(account))
                }

                let chosen = LimitEscapeRanking.listed(
                    values,
                    pick: boundary?.pick ?? .mostRoom,
                    metering: model
                )
                guard let best = chosen,
                      let account = candidates.first(where: { $0.id == best.accountID })
                else {
                    return completion(.failure(.noLoginWithRoom(heldByOwnLimit: heldByOwnLimit)))
                }

                completion(.success(account))
            }
        }
    }

    // MARK: - Public Methods — The Move Reporting Back

    /// The wait for the first company login back could not end the way it was filed: the login
    /// it waited for is gone, or is still out with no reset left to wait for. The standing
    /// refusal's offer comes back with the reason, and the session is flagged.
    func noteCompanyWaitFailed(for sessionID: SessionID, reason: String, sentence: String) {
        dependencies.suggestions.clearReceipt(sessionID)
        offerEscape(for: sessionID)
        dependencies.suggestions.note(problem: sentence, for: sessionID)
        noteAutomaticResumeFailed(for: sessionID, reason: reason)
    }

    /// The migration a policy asked for did not go through.
    ///
    /// Called by the routine that performs it, because the park is Core's fact and the move is
    /// not: a session left `recovering` after a failed migration reads as an idle process sitting
    /// at its prompt, when what it actually is is a session still refused with nothing coming to
    /// fix it. The strip's sentence is written by the caller, which is the surface that knows
    /// which of the three ways it failed.
    ///
    /// The **allocated** surface rather than the running one: `SessionMigration.move` discards the
    /// process before it copies anything, so by the time a move fails there may be no PTY left —
    /// the same reason that lookup exists for a transcript-derived park.
    func noteAutomaticResumeFailed(for sessionID: SessionID, reason: String) {
        dependencies.parkingSurface(sessionID, false)?.noteLimitParked(recoveryArmed: false)
        EventLog.shared.record(.limitRecovery, "Automatic migration failed, session flagged", [
            "session": sessionID.uuidString,
            "reason": reason
        ])
        dependencies.center.post(LimitRecoveryDidGiveUp(sessionID: sessionID, reason: reason))
        ThreadingLogger.agent.error(
            """
            Automatic limit migration failed for \(sessionID.uuidString, privacy: .public): \
            \(reason, privacy: .private(mask: .hash))
            """
        )
    }

    // MARK: - Private Methods — The Chooser

    private enum ChooserResult {
        case answered(keystrokes: String)

        /// The chooser-less form: the refusal printed inline, the CLI at its prompt, nothing
        /// to type now. Delivery still types later, at the reset, exactly as it would have.
        case noticeOnly

        case unreadable(reason: String, screen: String)
    }

    /// Return is only ever sent at a marker verified on the stop-and-wait row. When the digit
    /// has to move the marker first, the screen is read *again* before Return — so a CLI that
    /// ignored the digit can never have Return land on "Upgrade your plan".
    private func answerChooser(
        _ terminal: any AgentTerminalLimitRecoverySurface,
        sessionID: SessionID,
        attempt: Int,
        completion: @escaping @MainActor (ChooserResult) -> Void
    ) {
        let lines = terminal.visibleTerminalScreenLines()

        switch LimitChooserReading.read(screenLines: lines) {
        case .chooser(let chooser) where chooser.markerOnOption:
            terminal.insertTerminalText(TerminalDefaults.submitSequence)
            completion(.answered(keystrokes: "return"))

        case .chooser(let chooser):
            terminal.insertTerminalText(String(chooser.optionDigit))
            DispatchQueue.main.asyncAfter(deadline: .now() + LimitRecoveryDefaults.keystrokeDelay) {
                self.confirmAfterDigit(terminal, digit: chooser.optionDigit, completion: completion)
            }

        case .notice:
            completion(.noticeOnly)

        case .absent(let reason):
            // The record lands an instant before the chooser is drawn, so a few quiet retries
            // are the difference between reading the chooser and reading the paint before it.
            guard attempt < LimitRecoveryDefaults.chooserReadAttempts else {
                completion(.unreadable(reason: reason, screen: Self.screenSample(lines)))
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + LimitRecoveryDefaults.chooserReadDelay) {
                self.answerChooser(
                    terminal, sessionID: sessionID, attempt: attempt + 1, completion: completion
                )
            }
        }
    }

    private func confirmAfterDigit(
        _ terminal: any AgentTerminalLimitRecoverySurface,
        digit: Character,
        completion: @escaping @MainActor (ChooserResult) -> Void
    ) {
        let lines = terminal.visibleTerminalScreenLines()

        switch LimitChooserReading.read(screenLines: lines) {
        case .absent, .notice:
            // The chooser is gone: the digit alone confirmed, which some selectors do. The
            // notice case is the same fact — the sentence the CLI leaves behind can outlive
            // the chooser it stood beside.
            completion(.answered(keystrokes: "digit \(digit)"))

        case .chooser(let chooser) where chooser.markerOnOption:
            terminal.insertTerminalText(TerminalDefaults.submitSequence)
            completion(.answered(keystrokes: "digit \(digit), return"))

        case .chooser:
            completion(.unreadable(
                reason: "the digit did not move the marker to the stop-and-wait row",
                screen: Self.screenSample(lines)
            ))
        }
    }

    // MARK: - Private Methods — Failure

    /// Every path that cannot recover leaves the session exactly where `flagOnly` would: marked
    /// as stopped on the user, with the reason — and the screen, where one was read — in the
    /// journal, because a refusal to act and a failure to act must be tellable apart weeks
    /// later.
    ///
    /// The `sentence` is the same fact in the user's words, and it is used only when somebody
    /// pressed for this. An unattended policy has nobody to tell and says its piece in the
    /// journal; a press is owed an answer on the strip it came from, and silence there reads as
    /// a button that does nothing.
    private func standDown(
        _ sessionID: SessionID,
        terminal: (any AgentLimitParkingSurface)?,
        trigger: RecoveryTrigger,
        attemptID: UUID,
        because reason: String,
        sentence: String,
        screen: String? = nil
    ) {
        terminal?.noteLimitParked(recoveryArmed: false)

        var detail = ["session": sessionID.uuidString, "reason": reason]
        if let screen { detail["screen"] = screen }
        detail["trigger"] = String(describing: trigger)
        EventLog.shared.record(.limitRecovery, "Recovery stood down, session flagged", detail)
        dependencies.center.post(LimitRecoveryDidGiveUp(sessionID: sessionID, reason: reason))
        ThreadingLogger.agent.error(
            """
            Limit recovery stood down for \(sessionID.uuidString, privacy: .public): \
            \(reason, privacy: .private(mask: .hash))
            """
        )

        switch trigger {
        case .policy:
            // A session left flagged is exactly the session the interactive offer is for,
            // whichever policy put it there. This is the second of the two places
            // `recoveryArmed: false` lands, and both make the same offer.
            offerEscape(for: sessionID)

        case .press, .policyAccountResume:
            // Never `offerEscape` here: recomputing the suggestion would file a *new* refusal
            // over the standing one, which clears the dismissal and wipes the very sentence
            // being written. The offer is already on screen; it is told why instead.
            dependencies.suggestions.note(problem: sentence, for: sessionID)
        }
        finishRecovery(attemptID, for: sessionID)
    }

    // MARK: - Private Methods — The Interactive Escape

    /// Publishes the one-tap offer for a session left flagged.
    ///
    /// Called from both places `noteLimitParked(recoveryArmed: false)` lands, and from nowhere
    /// else: an armed recovery already has a plan and does not need a second one offered over it.
    ///
    /// The offer needs no settings opt-in, which is the whole difference between it and the
    /// `resumeVia` policy that performs the same move: `limit-recovery.md` makes automatic recovery
    /// something the user arms because it "types into the user's session with nobody watching",
    /// and here the press is the watching.
    private func offerEscape(for sessionID: SessionID) {
        guard let stop = parked[sessionID] else { return }
        dependencies.suggestions.refusalStands(stop, for: sessionID)
    }

    /// The screen's tail, for the journal — enough rows to see what stood where the chooser
    /// was expected, bounded so a full-screen TUI does not write a kilobyte per refusal.
    private static func screenSample(_ lines: [String]) -> String {
        lines.suffix(LimitRecoveryDefaults.screenSampleRows)
            .filter { !$0.isEmpty }
            .joined(separator: LimitRecoveryDefaults.screenSampleSeparator)
            .prefix(LimitRecoveryDefaults.screenSampleLimit)
            .description
    }
}

// MARK: - Giving Up

/// Recovery stopped carrying a conversation on and left it flagged: a stand-down, or a move it
/// asked for that did not go through. Announced for the owners that waited on it — an automation
/// run held open while its chat was being recovered settles on this (`companies.md` D7).
struct LimitRecoveryDidGiveUp: AppEvent {
    static let name = Notification.Name("ThreadingLimitRecoveryDidGiveUp")
    let sessionID: SessionID
    let reason: String
}

// MARK: - Limit Recovery Defaults

enum LimitRecoveryDefaults {
    /// What the continuation says — the word the user types by hand today.
    static let continuationText = "continue"

    /// How many times the screen is re-read waiting for the chooser to be drawn, and the pause
    /// between reads. Together they cover the gap between the transcript record landing and
    /// the TUI painting over it, with room for a slow frame.
    static let chooserReadAttempts = 6
    static let chooserReadDelay: TimeInterval = 0.5

    /// The pause between the digit and the verifying re-read. The same beat the app's other
    /// typed submissions keep between text and Return, for the same paste-heuristic reason.
    static let keystrokeDelay: TimeInterval = 0.35

    /// How many times an unattended policy may move one conversation between logins, and over
    /// how long. A backstop rather than a quota — see `LimitRecoveryBudget` for why it is a
    /// rolling window and not a lifetime count.
    static let automaticMigrationAllowance = 3
    static let automaticMigrationWindow: TimeInterval = 3600

    /// How much screen a journal entry keeps when the chooser could not be read.
    static let screenSampleRows = 14
    static let screenSampleLimit = 600
    static let screenSampleSeparator = " ⏎ "
}

// MARK: - Strings

/// What a stood-down recovery says to somebody who asked for it by hand.
///
/// Separate from the journal's reasons on purpose: those name the defect for whoever reads the
/// log weeks later, while these name the situation for the person looking at the strip now. The
/// two should not be the same string — "no usage reading to schedule against" is a diagnosis,
/// not an explanation.
enum LimitRecoveryStrings {

    /// No reading means no reset instant, and a continuation with no due date is not a plan.
    static var noReadingProblem: String {
        L10n.string("There is no usage reading yet to schedule against.")
    }

    /// The chooser was expected and something else was on screen. Deliberately vague about what:
    /// the screen is in the journal, and a sentence quoting a half-drawn TUI helps nobody.
    static var unreadableScreenProblem: String {
        L10n.string("The session is not showing the limit prompt.")
    }

    /// More than one app-owned continuation means the durable invariant was already broken. Do
    /// not guess which record owns the session; name the repair the user must make.
    static var conflictingSchedulesProblem: String {
        L10n.string("This conversation has conflicting automatic recovery schedules.")
    }

    /// The unattended migrations ran out. Phrased as what happened rather than as a limit the user
    /// has never heard of: the number is a backstop against a defect, not a setting, and the
    /// answer in front of them is the button beside the sentence.
    static var budgetSpentProblem: String {
        L10n.string("This conversation has already moved between logins several times just now.")
    }

    /// The chat names a login that is no longer one of its destinations — signed out, disabled, or
    /// the chat has since moved to it.
    static var pinnedLoginGoneProblem: String {
        L10n.string("The login this chat was set to continue on is not available.")
    }

    /// Nothing was eligible. Says "right now" because it is a reading, not a verdict: a login whose
    /// window turns over becomes an offer the moment its next reading lands.
    static var noLoginWithRoomProblem: String {
        L10n.string("No other login has room right now.")
    }

    /// There is no second login at all — one account, or a runtime that routes none.
    static var noOtherLoginProblem: String {
        L10n.string("There is no other login to move this conversation to.")
    }

    /// Every login of the company is out and none of them says when it comes back, so there is
    /// nothing to wait for (`companies.md` D8). Unknown is never room, and never a reset either.
    static func noKnownResetProblem(company: String) -> String {
        L10n.format("Every %@ login is out, and none says when it resets.", company)
    }

    /// Recovery moved or parked the conversation and could not start its agent again to carry it
    /// on with nobody watching (`companies.md` D9): the start was refused, or the agent exited
    /// before it came up. Said once; nothing retries it.
    static var relaunchFailedProblem: String {
        L10n.string("Threading could not start this conversation again to continue it.")
    }

    /// What a recovery continuation waits on while its terminal is started in the background.
    static var relaunchingWait: String {
        L10n.string("Starting its agent again to continue")
    }
}
