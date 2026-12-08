import Foundation

// MARK: - Session Watch Center

/// Holds one session's request to be told when another session crosses its next activity edge,
/// and spends it once.
///
/// **The point is that nobody polls.** Without this, a session waiting on a sibling's result can
/// only call `list_sessions` again and again — every call spending a turn of its own usage to
/// learn nothing, and the interval between calls deciding how late the answer arrives. A watch
/// costs one delivery, at the moment the fact becomes true.
///
/// **The boundary is the runtime's typed pending-outcome answer in both directions.** A target
/// with an unfinished outcome is watched for its completion; a settled target is watched for the
/// next outcome to begin. The state read and watch insertion are
/// one main-actor operation, so the transition cannot land in between them. Re-arming after each
/// notice gives a caller fail-closed current-state coverage without an unbounded subscription.
///
/// **In memory, one-shot, and bounded.** A watch dies with the app run, fires at most once and is
/// then spent. A caller may put a wall-clock timeout on that wait; omission means the watch lasts
/// until the target settles or this Threading run ends, not until an arbitrary default deadline.
/// One watcher may hold at most `ControlWatchDefaults.maximumPerWatcher` — the bounded-work rule,
/// and a bound on being woken, since every notice spends a turn of the watcher's own usage.
///
/// The notice itself is written here, in Threading's own voice, and deliberately *not* under the
/// `[Cross-session message …]` header: that header states the body was written by the sending
/// session's agent, which for a watch notice would be a lie about who is speaking.
@MainActor
final class SessionWatchCenter {

    // MARK: - Dependencies

    struct Dependencies {
        let activity: (SessionID) -> SessionActivity
        let runtime: (SessionID) -> SessionRuntimeSnapshot
        /// Read at fire time, not at arm time: a session is renamed by its own agent mid-turn,
        /// and a notice naming what the row said half an hour ago names something the watcher
        /// cannot find in `list_sessions`.
        let sessionTitle: (SessionID) -> String?
        /// Hands the notice to the watcher's live surface — the same receipt-backed seam a
        /// cross-session send uses, so an undeliverable notice is known to be undeliverable
        /// rather than assumed to have landed.
        let deliverNotice: (
            String, SessionID, @escaping @MainActor (SessionMessageDelivery.Outcome) -> Void
        ) -> Void
        var dependencyChanged: (SessionID) -> Void = { _ in }
        /// What limit recovery is doing with a target it carries (`LimitRecoveryCoordinator`),
        /// read at the settle edge: a target it parked or is moving reads idle on its row, and a
        /// watcher waiting on its result must hear "paused", never "finished".
        var limitPause: (SessionID) -> LimitRecoveryPause? = { _ in nil }
    }

    // MARK: - Arming

    /// What became of an ask to watch, before the plane dresses it in scope.
    enum WatchArmOutcome: Equatable {
        case armed(awaiting: ControlWatchEdge, expiresAfter: TimeInterval?)
        /// This watcher already watches this target. Coalesced rather than doubled: two watches
        /// on one edge would deliver the same notice twice, spending two of the watcher's turns
        /// on one fact.
        case alreadyWatching(awaiting: ControlWatchEdge)
        /// Waiting on this target would close a path of result dependencies back to the
        /// caller. Refused before insertion so every installed dependency graph stays acyclic.
        case dependencyCycle
        case watcherAtCapacity(limit: Int)
        case invalidTimeout
    }

    // MARK: - Properties

    /// The live lookups are assembled here rather than as defaults on `Dependencies`, for the
    /// reason `WorkspaceControlPlane.live` is: this type is main-actor isolated, and a static on
    /// the nested struct would be a global holding non-`Sendable` closures.
    static let shared = SessionWatchCenter(
        dependencies: Dependencies(
            activity: { AgentRuntime.shared.activity(sessionID: $0) },
            runtime: { AgentRuntime.shared.runtimeSnapshot(sessionID: $0) },
            sessionTitle: { ProjectStore.shared.session(withID: $0)?.displayTitle },
            deliverNotice: { SessionMessageDelivery.deliver($0, to: $1, completion: $2) },
            dependencyChanged: { AgentRuntime.shared.sessionDependencyChanged(sessionID: $0) },
            limitPause: { LimitRecoveryCoordinator.shared.pause(of: $0) }
        )
    )

    private struct WatchKey: Hashable {
        let watcher: SessionID
        let target: SessionID
    }

    /// Waiting for an existing result holds the caller's outcome open. Watching an idle
    /// sibling for a future restart is only observation and must not prevent completion.
    private enum WatchIntent {
        case awaitResult
        case observeNextStart

        var edge: ControlWatchEdge {
            switch self {
            case .awaitResult: .turnSettled
            case .observeNextStart: .turnStarted
            }
        }
    }

    /// Ownership passes from the watch to its notice, then to the next foreground turn.
    /// Removing a fired watch is not completion: delivery may still be held or queued.
    private enum ResultPhase {
        case awaitingTarget
        case noticeHeld
        case delivering(followupStarted: Bool)
        case awaitingFollowupTurn
    }

    private struct Notice {
        let id: UUID
        let text: String
    }

    private struct Watch {
        let id: UUID
        let armedAt: Date
        let intent: WatchIntent
        var awaiting: ControlWatchEdge { intent.edge }
        let expiresAfter: TimeInterval?
        let timer: Timer?
    }

    private var watches: [WatchKey: Watch] = [:]
    private var keysByWatcher: [SessionID: Set<WatchKey>] = [:]
    private var keysByTarget: [SessionID: Set<WatchKey>] = [:]

    /// Notices that fired while the watcher could not take them — mid-turn at its own
    /// terminal, most commonly, which is exactly when a manager's worker settles. Held rather
    /// than dropped, because the fact a notice carries stays true, and the watcher's own next
    /// settle edge is already on the one event stream this type observes. Only an *ambiguous*
    /// delivery is never retried: `.typedUnconfirmed` means the first copy may have landed,
    /// and a manager handed the same conclusion twice will act on it twice.
    private var heldNotices: [SessionID: [Notice]] = [:]
    private var pendingResults: [SessionID: [UUID: ResultPhase]] = [:]

    /// Watches whose target settled while limit recovery was still deciding what to do with it.
    /// Spent when recovery says (`LimitRecoveryDidPark`, `LimitRecoveryDidGiveUp`); released to
    /// wait for the next turn's settling when the target carries on. A subset of `watches`.
    private var heldForRecovery: Set<WatchKey> = []

    /// O(1) for runtime, receipt and notification hot paths; never scans other sessions.
    func dependencyState(for watcher: SessionID) -> SessionDependencyState {
        pendingResults[watcher]?.isEmpty == false ? .awaitingSessionResult : .none
    }

    private func setPhase(_ phase: ResultPhase?, id: UUID, watcher: SessionID) {
        let previous = dependencyState(for: watcher)
        if let phase {
            pendingResults[watcher, default: [:]][id] = phase
        } else {
            pendingResults[watcher]?[id] = nil
            if pendingResults[watcher]?.isEmpty == true { pendingResults[watcher] = nil }
        }
        if previous != dependencyState(for: watcher) {
            dependencies.dependencyChanged(watcher)
        }
    }

    private let observations: AppEventObservations
    private let dependencies: Dependencies
    private let now: () -> Date

    // MARK: - Initialization

    /// The centre, the clock and the lookups are injected so this can be exercised without a
    /// live agent, a store, or the running app's own event traffic.
    init(
        center: NotificationCenter = .default,
        now: @escaping () -> Date = { Date() },
        dependencies: Dependencies
    ) {
        self.dependencies = dependencies
        self.now = now
        self.observations = AppEventObservations(center: center)

        observations.observe(SessionRuntimeDidChange.self) { [weak self] event in
            self?.runtimeChanged(event)
        }
        observations.observe(LimitRecoveryDidPark.self) { [weak self] event in
            self?.recoveryAnswered(event.sessionID, with: .limitPaused(
                .waits(loginName: event.loginName, until: event.dueAt)
            ))
        }
        observations.observe(LimitRecoveryDidGiveUp.self) { [weak self] event in
            self?.recoveryAnswered(event.sessionID, with: .usageLimit)
        }
    }

    // MARK: - Public Methods

    /// Arms one watcher's one-shot watch on one target.
    ///
    /// Every answer other than `.armed` is a refusal to pretend: an agent told a watch exists
    /// will stop and wait for it, so a coalesced, settled or over-budget ask has to say so.
    @discardableResult
    func arm(
        watcher: SessionID,
        target: SessionID,
        timeout: TimeInterval? = nil
    ) -> WatchArmOutcome {
        let key = WatchKey(watcher: watcher, target: target)
        if let existing = watches[key] {
            return .alreadyWatching(awaiting: existing.awaiting)
        }

        if let timeout, !ControlWatchDefaults.isValid(timeout: timeout) {
            return .invalidTimeout
        }

        // Count each watch/result once across handoff phases. This bounds armed watches,
        // in-flight receipts and held notices together, rather than just the returned list.
        let armedIDs = (keysByWatcher[watcher] ?? []).compactMap { watches[$0]?.id }
        let outstanding = Set(armedIDs).union(pendingResults[watcher]?.keys.map { $0 } ?? [])
        guard outstanding.count < ControlWatchDefaults.maximumPerWatcher else {
            return .watcherAtCapacity(limit: ControlWatchDefaults.maximumPerWatcher)
        }

        // Main-actor isolation makes this snapshot and the insertion below atomic with respect
        // to `activityChanged`. An edge can happen before the read or after the insertion, never
        // in the gap — the fail-closed property a wait-for-all caller depends on.
        let intent: WatchIntent = dependencies.runtime(target).hasPendingOutcome
            ? .awaitResult
            : .observeNextStart

        // Observation does not hold a caller open and therefore cannot deadlock. A result
        // dependency can: follow only the installed result-wait edges, and refuse this one if
        // the target already reaches the watcher. This catches mutual watches and longer
        // chains without scanning unrelated project sessions.
        if case .awaitResult = intent,
           wouldCreateDependencyCycle(watcher: watcher, target: target) {
            return .dependencyCycle
        }

        let timer = timeout.map { timeout in
            Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.expire(key) }
            }
        }
        let id = UUID()
        watches[key] = Watch(
            id: id,
            armedAt: now(),
            intent: intent,
            expiresAfter: timeout,
            timer: timer
        )
        keysByWatcher[watcher, default: []].insert(key)
        keysByTarget[target, default: []].insert(key)
        if case .awaitResult = intent {
            setPhase(.awaitingTarget, id: id, watcher: watcher)
        }
        return .armed(awaiting: intent.edge, expiresAfter: timeout)
    }

    func isWatching(watcher: SessionID, target: SessionID) -> Bool {
        watches[WatchKey(watcher: watcher, target: target)] != nil
    }

    // MARK: - Private Methods

    private func wouldCreateDependencyCycle(watcher: SessionID, target: SessionID) -> Bool {
        var pending = [target]
        var visited: Set<SessionID> = []

        while let session = pending.popLast() {
            if session == watcher { return true }
            guard visited.insert(session).inserted else { continue }

            for key in keysByWatcher[session] ?? [] {
                guard let watch = watches[key], case .awaitResult = watch.intent else { continue }
                pending.append(key.target)
            }
        }
        return false
    }

    /// One session's activity moved. It may be a watched target — several watchers may hold a
    /// watch on it, each spent or retired on its own terms — and it may itself be a watcher
    /// owed notices held from while it was busy; its settle edge is the retry moment.
    private func runtimeChanged(_ event: SessionRuntimeDidChange) {
        let target = event.sessionID
        let runtime = event.transition.current

        // A delivered notice owes a response, not merely successful typing. Transfer that
        // obligation only once a new turn exists, so there is never an idle completion gap.
        if event.transition.beganTurn {
            let pending = pendingResults[target] ?? [:]
            // One queued notice starts one response turn. Consuming every accepted notice
            // here would finish the caller after the first of several native queued replies.
            // A synchronous delivery gets first claim on its own start, before older queued
            // notices; its receipt still decides whether that handoff actually succeeded.
            if let delivering = pending.first(where: {
                if case .delivering(followupStarted: false) = $0.value { return true }
                return false
            }) {
                setPhase(.delivering(followupStarted: true), id: delivering.key, watcher: target)
            } else if let accepted = pending.first(where: {
                if case .awaitingFollowupTurn = $0.value { return true }
                return false
            }) {
                setPhase(nil, id: accepted.key, watcher: target)
            }
        }

        // Drain before anything else: a dormant or limit-parked session cannot take a
        // delivery, so those states hold rather than spend an attempt that must fail.
        if runtime.isPromptReady {
            drainHeldNotices(for: target)
        }

        for key in keysByTarget[target] ?? [] {
            // A watch whose timer has not been serviced — the run loop was blocked, the machine
            // slept — is retired rather than spent on an edge it has already outlived.
            guard let watch = watches[key] else { continue }
            if let expiresAfter = watch.expiresAfter,
               now().timeIntervalSince(watch.armedAt) >= expiresAfter {
                expire(key)
            } else if heldForRecovery.contains(key) {
                // Recovery carried the target on: the turn under way is its continuation, and
                // the watch waits for that turn to settle like any other.
                if event.transition.beganPendingOutcome { heldForRecovery.remove(key) }
            } else if let settled = Self.transition(
                awaitedBy: watch,
                after: event.transition
            ) {
                guard let transition = recoveryReading(of: settled, target: target) else {
                    heldForRecovery.insert(key)
                    continue
                }
                fire(
                    key,
                    notice: Self.notice(
                        for: transition,
                        title: title(of: target),
                        target: target
                    )
                )
            }
        }
    }

    /// A settled target limit recovery carries reads as what it is (`companies.md` D9): parked,
    /// or nil while recovery is still deciding, which holds the watch for its answer.
    private func recoveryReading(of transition: Transition, target: SessionID) -> Transition? {
        switch transition {
        case .turnFinished, .usageLimit:
            guard let pause = dependencies.limitPause(target) else { return transition }
            if case .recovering = pause { return nil }
            return .limitPaused(pause)
        case .turnStarted, .agentExited, .limitPaused:
            return transition
        }
    }

    /// Recovery parked a held target, or gave it up: the watch is spent on that answer.
    private func recoveryAnswered(_ target: SessionID, with transition: Transition) {
        for key in keysByTarget[target] ?? [] where heldForRecovery.contains(key) {
            fire(key, notice: Self.notice(for: transition, title: title(of: target), target: target))
        }
    }

    /// Delivers a notice and spends the watch. The watch is removed *before* the delivery: a
    /// delivery that synchronously moves the watcher's own activity must not re-enter here and
    /// find the same watch still armed.
    private func fire(_ key: WatchKey, notice: String) {
        heldForRecovery.remove(key)
        guard let watch = watches.removeValue(forKey: key) else { return }
        watch.timer?.invalidate()
        keysByWatcher[key.watcher]?.remove(key)
        if keysByWatcher[key.watcher]?.isEmpty == true { keysByWatcher[key.watcher] = nil }
        keysByTarget[key.target]?.remove(key)
        if keysByTarget[key.target]?.isEmpty == true { keysByTarget[key.target] = nil }
        attemptDelivery(Notice(id: watch.id, text: notice), to: key.watcher)
    }

    private func expire(_ key: WatchKey) {
        guard let watch = watches[key], let expiresAfter = watch.expiresAfter else { return }
        let notice = Self.expiryNotice(
            title: title(of: key.target),
            target: key.target,
            awaiting: watch.awaiting,
            after: expiresAfter
        )
        fire(key, notice: notice)
    }

    /// One try at the watcher's surface, and an honest disposition for each way it can answer.
    ///
    /// A watcher that cannot take the notice *yet* — mid-turn at its terminal, briefly dormant,
    /// its input held — gets the notice held for its own settle edge. Only `.typedUnconfirmed`
    /// ends the story with a ledger record: the first copy may have landed, and the one thing
    /// worse than a manager not hearing a conclusion is a manager acting on it twice.
    private func attemptDelivery(_ notice: Notice, to watcher: SessionID) {
        // Install before delivery: a native send or a terminal receipt can synchronously
        // publish the follow-up turn. Its beginning must see and consume this exact token.
        setPhase(.delivering(followupStarted: false), id: notice.id, watcher: watcher)
        dependencies.deliverNotice(notice.text, watcher) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .sentNow:
                if case .delivering(followupStarted: true) = self.pendingResults[watcher]?[notice.id] {
                    self.setPhase(nil, id: notice.id, watcher: watcher)
                } else {
                    self.setPhase(.awaitingFollowupTurn, id: notice.id, watcher: watcher)
                }
            case .queuedBehindTurn:
                self.setPhase(.awaitingFollowupTurn, id: notice.id, watcher: watcher)
            case .busyTerminal, .noLiveSurface, .notTaken:
                self.hold(notice, for: watcher, after: outcome)
            case .typedUnconfirmed:
                self.setPhase(.awaitingFollowupTurn, id: notice.id, watcher: watcher)
                EventLog.shared.record(.session, "Session watch notice was not delivered", [
                    "watcher": watcher.uuidString.lowercased(),
                    "outcome": String(describing: outcome),
                ])
            }
        }
    }

    private func hold(_ notice: Notice, for watcher: SessionID, after outcome: SessionMessageDelivery.Outcome) {
        setPhase(.noticeHeld, id: notice.id, watcher: watcher)
        var held = heldNotices[watcher, default: []]
        guard held.count < ControlWatchDefaults.maximumHeldNotices else {
            EventLog.shared.record(.session, "Session watch notice was dropped — held queue full", [
                "watcher": watcher.uuidString.lowercased(),
                "outcome": String(describing: outcome),
            ])
            return
        }
        held.append(notice)
        heldNotices[watcher] = held
    }

    private func drainHeldNotices(for watcher: SessionID) {
        guard let held = heldNotices.removeValue(forKey: watcher), !held.isEmpty else { return }
        // Each failure re-holds itself through `attemptDelivery`; attempts happen only on
        // edges, so a surface that stays unavailable costs one try per settle, not a loop.
        for notice in held {
            attemptDelivery(notice, to: watcher)
        }
    }

    /// The record can be gone by the time the watch fires — deleted while the turn ran. The
    /// notice is still worth delivering, since the fact it carries is that the work ended, so
    /// the id does the naming and the title says plainly that there is no row left to look at.
    private static let missingTitle = "a session no longer in the sidebar"

    private func title(of sessionID: SessionID) -> String {
        dependencies.sessionTitle(sessionID).map(WorkspaceControlPlane.safeHeaderTitle)
            ?? Self.missingTitle
    }

    // MARK: - Wording

    /// The transition the watched session made. Settlement keeps its three endings apart because
    /// "answer it", "resume it" and "wait for the window to reset" are different next moves.
    private enum Transition {
        case turnStarted(SessionActivity)
        case turnFinished
        case agentExited
        case usageLimit
        /// Stopped at its usage limit and parked by recovery to continue by itself.
        case limitPaused(LimitRecoveryPause)
    }

    private static func transition(
        awaitedBy watch: Watch,
        after runtime: SessionRuntimeTransition
    ) -> Transition? {
        let activity = runtime.current.activity
        switch watch.awaiting {
        case .turnStarted:
            return runtime.beganPendingOutcome ? .turnStarted(activity) : nil
        case .turnSettled:
            guard runtime.completedPendingOutcome else { return nil }
            switch activity {
            case .dormant:
                return .agentExited
            case .limitReached:
                return .usageLimit
            case .idle, .needsAttention:
                return .turnFinished
            case .working, .readyWithBackgroundWork, .awaitingUser:
                return nil
            }
        }
    }

    /// Threading's own frame, not the cross-session one.
    ///
    /// `[Cross-session message …]` states that the body was written by the named session's
    /// agent. Nothing here was: the target never asked for this to be sent and may not know a
    /// watch existed. Reusing that header would be a false claim about who is speaking, so the
    /// notice carries its own frame and says outright whose words these are.
    private static func notice(
        for transition: Transition,
        title: String,
        target: SessionID
    ) -> String {
        let body: String
        switch transition {
        case .turnStarted(.awaitingUser):
            body = "started a new turn and is already waiting on input."
        case .turnStarted:
            body = "started a new turn and is working."
        case .turnFinished:
            body = "finished its turn and is idle."
        case .agentExited:
            body = """
                — its agent exited; the session is dormant. Resuming it is the user's decision.
                """
        case .usageLimit:
            body = """
                stopped at its usage limit; nothing runs there until the window resets or the \
                user moves the conversation.
                """
        case .limitPaused(let pause):
            body = pause.watchNoticeBody
        }

        return """
            [Session watch — Threading] “\(title)” (\(target.uuidString.lowercased())) \(body) \
            One-shot notice from watch_session; the watch is spent. Re-arm it to watch the \
            opposite edge. This is Threading speaking, not that session's agent.
            """
    }

    private static func expiryNotice(
        title: String,
        target: SessionID,
        awaiting: ControlWatchEdge,
        after expiry: TimeInterval
    ) -> String {
        let wait = switch awaiting {
        case .turnStarted: "before a new turn started"
        case .turnSettled: "with the turn still running"
        }
        return """
        [Session watch — Threading] The watch on “\(title)” \
        (\(target.uuidString.lowercased())) expired after \(minutesDescription(for: expiry)) \
        \(wait). Re-arm it if you still need the signal. This is \
        Threading speaking, not that session's agent.
        """
    }

    private static func minutesDescription(for interval: TimeInterval) -> String {
        let minutes = interval / 60
        if minutes.rounded() == minutes, minutes <= Double(Int.max) {
            return "\(Int(minutes)) minutes"
        }
        return "\(minutes) minutes"
    }
}
