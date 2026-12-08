import Foundation

// MARK: - Keep Awake Policy

/// Which sessions Threading keeps running, and how patiently it restarts one that keeps exiting.
///
/// Pure, so every rule is assertable without a runtime, a store or a clock. The coordinator below
/// owns the edges and the timer; this owns the answers.
enum SessionKeepAwakePolicy {

    /// A run at least this long was healthy, so the exit that ends it starts the count over.
    ///
    /// Two minutes is long past any agent CLI's boot and resume, so an agent that falls over
    /// inside it is failing to come up rather than dropping out of a working session.
    static let healthyRunDuration: TimeInterval = 2 * 60

    /// The wait before each restart in a run of quick exits, ending at five minutes.
    ///
    /// The first is short because the commonest drop is one crash, and a session somebody kept
    /// awake should be back before they notice. The last is long because whatever is still
    /// failing by then — a network that is down, a login that expired — is not fixed by trying
    /// faster, and every attempt boots a whole CLI. One quick exit more than there are delays
    /// and Threading stops: the session stays dormant until something else starts it, so a
    /// broken conversation costs a handful of launches rather than one every five minutes for as
    /// long as the app is open.
    static let restartDelays: [TimeInterval] = [2, 10, 30, 2 * 60, 5 * 60]

    /// The run of restarts the next exit belongs to.
    struct Streak: Equatable, Sendable {
        /// Restarts made in the current run of quick exits; zero before the first.
        var restarts: Int

        /// When Threading last started this session's agent itself. Nil when it has not — an
        /// agent the user started has no streak to extend, whatever happens to it next.
        var lastStartedAt: Date?

        static let fresh = Streak(restarts: 0, lastStartedAt: nil)
    }

    /// What one exit of a kept session leads to.
    enum Restart: Equatable, Sendable {
        /// Start it again after `delay`; this is restart number `attempt` of the current run.
        case after(delay: TimeInterval, attempt: Int)

        /// It has exited quickly after every one of `restarts` restarts. Leave it dormant.
        case stop(restarts: Int)
    }

    /// Whether this session is one Threading keeps running.
    ///
    /// Pinned rather than a flag of its own because pinning is already the way a person says a
    /// conversation matters more than the rest, from the Mac and from the phone alike. Archived is
    /// excluded even though archiving unpins nothing: an archived conversation is not listed, and
    /// a process nobody can see is not one anybody asked to keep.
    static func keepsAwake(_ session: AgentSession, isEnabled: Bool) -> Bool {
        isEnabled && session.isPinned && !session.isArchived
    }

    /// The sessions to keep running, in the order a launch starts them.
    ///
    /// Most recently used first, for the startup relaunch's reason: the stagger means the last in
    /// line waits the whole line, and the session touched last is the one most likely to be
    /// wanted first. Ties fall to the identifier so the order is the same on every launch.
    static func keptSessionIDs(in sessions: [AgentSession], isEnabled: Bool) -> [SessionID] {
        guard isEnabled else { return [] }
        return sessions
            .filter { keepsAwake($0, isEnabled: true) }
            .sorted {
                if $0.lastUsedAt != $1.lastUsedAt { return $0.lastUsedAt > $1.lastUsedAt }
                return $0.id.uuidString < $1.id.uuidString
            }
            .map(\.id)
    }

    /// The restart one exit earns, given the streak it ends.
    ///
    /// An exit counts against the streak only when Threading started the run it ends, and that
    /// run was short. Anything else — a run that lasted, or one the user started — begins a new
    /// streak at its first restart.
    static func restart(after streak: Streak, now: Date) -> Restart {
        let endedQuickly = streak.lastStartedAt.map {
            now.timeIntervalSince($0) < healthyRunDuration
        } ?? false
        let attempt = endedQuickly ? streak.restarts + 1 : 1
        guard attempt <= restartDelays.count else { return .stop(restarts: streak.restarts) }
        return .after(delay: restartDelays[attempt - 1], attempt: attempt)
    }
}

// MARK: - Keep Awake Coordinator

/// Keeps the pinned sessions running while `AppSettings.keepsPinnedSessionsAwake` is on.
///
/// **It acts on edges, never on a session merely being dormant.** A session somebody closed from
/// its menu is dormant because they decided so, and nothing in the store tells that apart from
/// one whose agent died. A loop that started every dormant pinned session would make Close
/// Session undo itself a second later. So a session is started on exactly five edges:
///
/// - this launch finishing its restore — whatever `sessionRestorePolicy` says, and after an
///   unclean exit too, which is what every stop from Xcode's debugger looks like;
/// - the setting being switched on;
/// - a session becoming kept: pinned, or unarchived while pinned;
/// - a kept session's agent exiting without Threading having stopped it. `TerminalSessionDidEnd`
///   is that edge by construction: a surface Threading discards (Close Session, archive, idle
///   retirement, a restart or a move) has left the runtime before its exit arrives, so its exit
///   is never announced;
/// - a kept session's agent being replaced: stopped on purpose in order to run again on another
///   login or surface (`SessionAgentWasReplaced`). Only a showing pane puts its own agent back,
///   so without this edge a pinned chat that usage-limit recovery moved to another login while
///   nobody was looking stayed stopped there, which is the one outcome keeping it awake is for.
///
/// **What it will not argue with.** A curfew that holds the session, and a launch failure waiting
/// on its own surface, both leave it stopped: the first is the user's line about this
/// conversation, and the second would only fail again — looking at a failed session does not
/// retry it either (`SessionLaunchFailure.refusingReopen`).
///
/// **Bounded by the pinned set, paced like the startup relaunch.** One timer, pointed at the
/// earliest due start, and no two starts closer than `staggerInterval` apart, so a launch with
/// several pinned sessions spreads their CLI boots exactly as the restore does. The launch edge
/// gives the first a full interval's wait as well: that is the restored selection's head start,
/// and starting the selected session here would race its own launch.
///
/// **Limit recovery borrows the same starts for a session nobody keeps** (`companies.md` D9). A
/// terminal recovery moved or parked has to be running for its continuation to be typed, pinned
/// or not: its agent replaced by a move while recovery carries it, or a continuation coming due
/// while it is dormant (`LimitRecoveryRelaunchRequested`). **One relaunch per session at a time,
/// and never a second try.** A start that is refused, held, or whose agent exits before it comes
/// up is reported once (`recoveryRelaunchFailed`), which flags the session. One that comes up is
/// remembered until a turn opens: the continuation is typed on the session's own activity edge
/// after `SessionStart`, as any send to a busy terminal is, and an agent that stops again while
/// the continuation is still owed is reported as well, never started a second time.
@MainActor
final class SessionKeepAwakeCoordinator {

    /// Why a kept session is being left stopped.
    enum Hold: String, Sendable {
        case curfew
        case launchFailure
    }

    /// Everything the coordinator asks of the app, injected so the edges are testable without a
    /// window, a store or a process.
    struct Dependencies {
        /// Every session to keep running now, in launch order.
        var keptSessionIDs: @MainActor () -> [SessionID]
        /// Whether one session is kept now, without reading the whole store.
        var isKept: @MainActor (SessionID) -> Bool
        /// Whether the session already has an agent running or on its way up.
        var isAwake: @MainActor (SessionID) -> Bool
        /// A reason to leave the session stopped this coordinator must not override.
        var hold: @MainActor (SessionID) -> Hold?
        /// Starts the session's agent; false when nothing was started.
        var start: @MainActor (SessionID) -> Bool
        var now: @MainActor () -> Date
        var journal: @MainActor (_ message: String, _ fields: [String: String]) -> Void
        /// Whether limit recovery is carrying this session on, so a replaced agent nobody keeps
        /// awake is started anyway to continue it (`LimitRecoveryCoordinator.isCarrying`).
        var carriedByRecovery: @MainActor (SessionID) -> Bool = { _ in false }
        /// Told once when a relaunch for recovery did not come up, with the reason; nothing
        /// retries it.
        var recoveryRelaunchFailed: @MainActor (_ sessionID: SessionID, _ reason: String) -> Void = { _, _ in }
    }

    /// Where one relaunch for limit recovery stands.
    private enum RecoveryRelaunch: Equatable {
        /// Waiting for its paced start.
        case due
        /// Started; waiting for the agent to come up or exit.
        case started
        /// Came up; kept until a turn opens, so an agent that stops again before its
        /// continuation is typed is reported rather than started a second time.
        case cameUp
    }

    // MARK: - Properties

    private let observations: AppEventObservations
    private let dependencies: Dependencies
    private let staggerInterval: TimeInterval

    /// The kept set as of the last edge. Only a session *entering* it is started, which is what
    /// keeps an unrelated sidebar change from reviving a session somebody closed.
    private var kept: Set<SessionID> = []
    private var streaks: [SessionID: SessionKeepAwakePolicy.Streak] = [:]
    private var dueStarts: [SessionID: Date] = [:]
    private var lastStartAt: Date?
    private var timer: Timer?
    private var isStarted = false

    /// The relaunches limit recovery asked for, one per session. Bounded by the sessions it
    /// carries, and emptied as each opens a turn, stops or fails.
    private var recoveryRelaunches: [SessionID: RecoveryRelaunch] = [:]

    // MARK: - Initialization

    init(
        center: NotificationCenter = .default,
        staggerInterval: TimeInterval = StartupSessionRelaunch.staggerInterval,
        dependencies: Dependencies
    ) {
        observations = AppEventObservations(center: center)
        self.staggerInterval = staggerInterval
        self.dependencies = dependencies
    }

    // MARK: - Public Methods

    /// Takes the launch edge and begins listening. Called once the launch knows which sessions
    /// the background PTY host is still running, so none of those is started a second time.
    func start() {
        guard !isStarted else { return }
        isStarted = true

        observations.observe(TerminalSessionDidEnd.self) { [weak self] event in
            self?.agentDidExit(event.sessionID)
        }
        observations.observe(SessionAgentWasReplaced.self) { [weak self] event in
            self?.agentWasReplaced(event.sessionID)
        }
        observations.observe(LimitRecoveryRelaunchRequested.self) { [weak self] event in
            self?.requestRecoveryRelaunch(event.sessionID)
        }
        observations.observe(SessionRuntimeDidChange.self) { [weak self] event in
            self?.runtimeChanged(event.sessionID, transition: event.transition)
        }
        observations.observe(ProjectsDidChange.self) { [weak self] event in
            self?.projectsChanged(event)
        }
        observations.observe(AppSettingsDidChange.self) { [weak self] event in
            guard event.affects(AppSettingIdentity.keepsPinnedSessionsAwake.rawValue) else {
                return
            }
            self?.reconcileKeptSet()
        }

        let ordered = dependencies.keptSessionIDs()
        kept = Set(ordered)
        if !ordered.isEmpty {
            dependencies.journal("Keeping pinned sessions awake", [
                "sessions": String(ordered.count)
            ])
        }
        scheduleStarts(ordered)
    }

    /// Stops listening and drops every pending start. The quit calls this before tearing the
    /// agents down, so nothing it schedules can start a process the quit would then orphan.
    func stop() {
        guard isStarted else { return }
        isStarted = false
        observations.removeAll()
        timer?.invalidate()
        timer = nil
        dueStarts.removeAll()
        streaks.removeAll()
        kept.removeAll()
        recoveryRelaunches.removeAll()
    }

    /// Performs the earliest start that is due. Internal so a test can drive the clock rather
    /// than wait on the run loop; the timer is the only caller in the app.
    func performDueStart() {
        timer?.invalidate()
        timer = nil
        let now = dependencies.now()
        let due = dueStarts.filter { $0.value <= now }.min {
            $0.value != $1.value ? $0.value < $1.value : $0.key.uuidString < $1.key.uuidString
        }
        if let sessionID = due?.key {
            dueStarts[sessionID] = nil
            if recoveryRelaunches[sessionID] == .due {
                startForRecovery(sessionID, now: now)
            } else {
                startIfStillKept(sessionID, now: now)
            }
        }
        rearm()
    }

    /// Starts a session limit recovery has to continue, if nothing has yet: the edge both a move
    /// nobody keeps awake and a continuation due on a dormant session arrive at. Paced like every
    /// other start; one per session at a time.
    func requestRecoveryRelaunch(_ sessionID: SessionID) {
        guard isStarted, !dependencies.isAwake(sessionID) else { return }
        switch recoveryRelaunches[sessionID] {
        case .due?, .started?:
            return
        case .cameUp?:
            // Its one relaunch came up and is gone again before it continued.
            return relaunchStoppedAfterComingUp(sessionID)
        case nil:
            break
        }
        recoveryRelaunches[sessionID] = .due
        dependencies.journal("Starting a conversation to continue it after its usage limit", [
            "session": sessionID.uuidString
        ])
        let at = dependencies.now().addingTimeInterval(staggerInterval)
        dueStarts[sessionID] = min(dueStarts[sessionID] ?? .distantFuture, at)
        rearm()
    }

    /// When the next start is due, if one is pending. For tests.
    var nextStartAt: Date? { dueStarts.values.min() }

    // MARK: - Private Methods

    private func scheduleStarts(_ sessionIDs: [SessionID]) {
        guard !sessionIDs.isEmpty else { return }
        var at = dependencies.now()
        for sessionID in sessionIDs {
            at = at.addingTimeInterval(staggerInterval)
            streaks[sessionID] = .fresh
            dueStarts[sessionID] = min(dueStarts[sessionID] ?? .distantFuture, at)
        }
        rearm()
    }

    private func startIfStillKept(_ sessionID: SessionID, now: Date) {
        guard kept.contains(sessionID), !dependencies.isAwake(sessionID) else { return }
        if let hold = dependencies.hold(sessionID) {
            dependencies.journal("Pinned session left stopped", [
                "session": sessionID.uuidString,
                "reason": hold.rawValue,
            ])
            return
        }

        lastStartAt = now
        guard dependencies.start(sessionID) else {
            dependencies.journal("Pinned session could not be kept awake", [
                "session": sessionID.uuidString
            ])
            return
        }
        streaks[sessionID, default: .fresh].lastStartedAt = now
    }

    /// Starts a relaunch limit recovery asked for, or reports why it could not.
    private func startForRecovery(_ sessionID: SessionID, now: Date) {
        guard !dependencies.isAwake(sessionID) else {
            // Something else put the agent back meanwhile, a pane showing it most likely.
            recoveryRelaunches[sessionID] = nil
            return
        }
        if let hold = dependencies.hold(sessionID) {
            return failRecoveryRelaunch(sessionID, reason: hold == .curfew
                ? "a curfew holds the conversation"
                : "its last launch failed and is waiting on its own surface")
        }
        lastStartAt = now
        guard dependencies.start(sessionID) else {
            return failRecoveryRelaunch(sessionID, reason: "its agent could not be started")
        }
        recoveryRelaunches[sessionID] = .started
    }

    /// The relaunch's outcome, read off the session's own runtime: up once its agent reports,
    /// failed if it went back to dormant first, done once a turn opens.
    private func runtimeChanged(_ sessionID: SessionID, transition: SessionRuntimeTransition) {
        let stopped = transition.current.process == .dormant && transition.previous.process != .dormant
        switch recoveryRelaunches[sessionID] {
        case .started?:
            if transition.current.process == .ready {
                recoveryRelaunches[sessionID] = .cameUp
                dependencies.journal("Conversation came back up to continue after its usage limit", [
                    "session": sessionID.uuidString
                ])
            } else if stopped {
                failRecoveryRelaunch(sessionID, reason: "its agent exited before it came up")
            }
        case .cameUp?:
            if transition.beganTurn {
                // A turn opened, the continuation's most likely: the relaunch did its work.
                recoveryRelaunches[sessionID] = nil
            } else if stopped {
                relaunchStoppedAfterComingUp(sessionID)
            }
        case .due?, nil:
            return
        }
    }

    /// A relaunch that came up stopped before a turn opened. Reported while recovery still owes
    /// the continuation, which would otherwise start it a second time; forgotten when it does not.
    private func relaunchStoppedAfterComingUp(_ sessionID: SessionID) {
        guard dependencies.carriedByRecovery(sessionID) else {
            recoveryRelaunches[sessionID] = nil
            return
        }
        failRecoveryRelaunch(sessionID, reason: "its agent stopped again before it continued")
    }

    private func failRecoveryRelaunch(_ sessionID: SessionID, reason: String) {
        recoveryRelaunches[sessionID] = nil
        dependencies.journal("Conversation could not be started to continue after its usage limit", [
            "session": sessionID.uuidString,
            "reason": reason,
        ])
        dependencies.recoveryRelaunchFailed(sessionID, reason)
    }

    /// The fourth edge. Anything that reaches here ended on its own: see the type's note.
    private func agentDidExit(_ sessionID: SessionID) {
        switch recoveryRelaunches[sessionID] {
        case .started?: failRecoveryRelaunch(sessionID, reason: "its agent exited before it came up")
        case .cameUp?: relaunchStoppedAfterComingUp(sessionID)
        case .due?, nil: break
        }
        guard kept.contains(sessionID) else { return }
        if let hold = dependencies.hold(sessionID) {
            dependencies.journal("Pinned session left stopped", [
                "session": sessionID.uuidString,
                "reason": hold.rawValue,
            ])
            return
        }

        let now = dependencies.now()
        let streak = streaks[sessionID] ?? .fresh
        switch SessionKeepAwakePolicy.restart(after: streak, now: now) {
        case .after(let delay, let attempt):
            streaks[sessionID] = .init(restarts: attempt, lastStartedAt: streak.lastStartedAt)
            dependencies.journal("Restarting a pinned session", [
                "session": sessionID.uuidString,
                "attempt": String(attempt),
                "delaySeconds": String(Int(delay)),
            ])
            dueStarts[sessionID] = now.addingTimeInterval(delay)
            rearm()

        case .stop(let restarts):
            streaks[sessionID] = nil
            dueStarts[sessionID] = nil
            dependencies.journal("Stopped restarting a pinned session", [
                "session": sessionID.uuidString,
                "restarts": String(restarts),
            ])
        }
    }

    /// The fifth edge: Threading stopped a kept session's agent to run it again differently.
    ///
    /// Started one interval out as a fresh run, the way a session entering the kept set is. A
    /// move is not a failure, so it neither extends a streak of quick exits nor is held to one.
    /// A pane that was showing has put its own agent back already, which the start re-checks
    /// when it fires; a hold is answered then too, as for every other start.
    private func agentWasReplaced(_ sessionID: SessionID) {
        guard kept.contains(sessionID) else {
            // Nobody keeps it, but recovery is carrying it on: its continuation needs it running.
            if dependencies.carriedByRecovery(sessionID) { requestRecoveryRelaunch(sessionID) }
            return
        }
        dependencies.journal("Restarting a pinned session after its agent was replaced", [
            "session": sessionID.uuidString
        ])
        scheduleStarts([sessionID])
    }

    /// Pinning, unpinning, archiving and deleting all arrive here. A change that names its session
    /// is answered for that session alone; only a change to a whole project or the whole graph
    /// pays for a scan of the store.
    private func projectsChanged(_ event: ProjectsDidChange) {
        switch event.sidebarImpact {
        case .sessionAdded(_, let sessionID), .sessionRemoved(_, let sessionID),
             .sessionStructure(_, let sessionID), .sessionRow(let sessionID):
            reconcile(sessionID)
        case .projectRemoved, .projectStructure, .structure:
            reconcileKeptSet()
        case .projectRow, .sessionTitle, .terminalAdded, .terminalRow:
            break
        }
    }

    private func reconcile(_ sessionID: SessionID) {
        let isKept = dependencies.isKept(sessionID)
        guard isKept != kept.contains(sessionID) else { return }
        if isKept {
            kept.insert(sessionID)
            scheduleStarts([sessionID])
        } else {
            forget(sessionID)
            rearm()
        }
    }

    private func reconcileKeptSet() {
        let ordered = dependencies.keptSessionIDs()
        let current = Set(ordered)
        let left = kept.subtracting(current)
        let entered = ordered.filter { !kept.contains($0) }
        kept = current
        for sessionID in left {
            forget(sessionID)
        }
        if entered.isEmpty {
            rearm()
        } else {
            scheduleStarts(entered)
        }
    }

    private func forget(_ sessionID: SessionID) {
        kept.remove(sessionID)
        streaks[sessionID] = nil
        // A relaunch recovery asked for is not the kept set's to cancel.
        if recoveryRelaunches[sessionID] != .due { dueStarts[sessionID] = nil }
    }

    /// Points the one timer at the earliest due start, no sooner than one interval after the
    /// last start.
    private func rearm() {
        timer?.invalidate()
        timer = nil
        guard isStarted, let next = dueStarts.values.min() else { return }

        let spaced = lastStartAt.map { max(next, $0.addingTimeInterval(staggerInterval)) } ?? next
        let interval = max(0, spaced.timeIntervalSince(dependencies.now()))
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.performDueStart() }
        }
        timer.tolerance = SessionKeepAwakeDefaults.timerTolerance
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
}

// MARK: - Keep Awake Defaults

enum SessionKeepAwakeDefaults {
    /// Pacing, not a deadline: the system may coalesce the wakeup by this much.
    static let timerTolerance: TimeInterval = 0.25
}
