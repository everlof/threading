import Foundation

// MARK: - Control Contract

/// The typed vocabulary of Threading's session control plane.
///
/// Three independent axes, deliberately separate so none can be inferred from another:
/// **who** is asking (`ControlActor`), **what they may see and touch** (`ControlScope`), and
/// **what came of the ask** (the typed outcomes below). The plane that resolves them is
/// `WorkspaceControlPlane`; adapters — the MCP tools first, a CLI or remote client later — own
/// only wording, never rules. See `docs/architecture/control-plane.md`.

/// One session, as the control plane describes it to a caller inside its scope.
struct ControlSessionOverview: Equatable, Sendable {
    /// Which input surface is live for the session right now.
    enum Surface: Equatable, Sendable {
        /// A native conversation is up; a message becomes its next turn, or queues visibly
        /// behind the one in flight.
        case chat
        /// An agent TUI owns a PTY; a message can only be typed into it, and only while the
        /// agent is not mid-turn.
        case terminal
        /// No live process. The record resumes by id, but nothing can receive a message.
        case dormant
    }

    let id: SessionID
    let title: String
    let kind: AgentKind
    let activity: SessionActivity
    let surface: Surface
    let isCaller: Bool
    let forkedFrom: SessionID?
    var subagentParentID: SessionID? = nil
    let supervision: ControlSupervisionOverview
    /// Set where a caller needs it (arming a watch): limit recovery has paused this session to
    /// continue by itself, which its idle activity does not say (`companies.md` D9).
    var limitPause: LimitRecoveryPause? = nil
}

/// One line of bounded edit evidence attached to a pending permission request.
struct ControlPermissionDiffLine: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case context
        case addition
        case removal
    }

    let kind: Kind
    let text: String
}

/// The provider-neutral, wire-bounded evidence needed to decide one permission request.
///
/// Raw provider arguments never enter the control plane. This is the same safe projection a
/// paired remote client receives, including the fail-closed `canDecide` bit when the complete
/// evidence did not fit the bound.
struct ControlPendingPermission: Equatable, Sendable {
    let requestID: String
    let toolName: String
    let summary: String
    let filePath: String?
    let diff: [ControlPermissionDiffLine]
    let canDecide: Bool
    let unavailableReason: String?
}

enum ControlPermissionInspectionOutcome: Equatable, Sendable {
    case pending(in: ControlSessionOverview, request: ControlPendingPermission)
    case noPendingRequest(in: ControlSessionOverview)
    case refused(ControlRefusal)
}

enum ControlPermissionResolutionOutcome: Equatable, Sendable {
    case resolved(
        in: ControlSessionOverview,
        requestID: String,
        decision: ControlPermissionDecision
    )
    case noPendingRequest(in: ControlSessionOverview)
    /// The supplied opaque id no longer names the active card. The manager must inspect again;
    /// Threading never silently applies a decision to the request that replaced it.
    case requestChanged(in: ControlSessionOverview)
    case requiresLocalReview(in: ControlSessionOverview, reason: String)
    case refused(ControlRefusal)
}

/// Why the control plane refused, as a value the adapter turns into words.
enum ControlRefusal: Error, Equatable, Sendable {
    /// The caller's own session record is gone — there is no scope to resolve.
    case callerUnknown
    /// No session with that id exists anywhere the caller may know about. Deliberately the
    /// same answer for "does not exist" and "exists outside your scope": telling those apart
    /// would let a caller probe the workspace it was not granted.
    case targetUnknown
    case targetArchived
    /// Messaging yourself is a reply, not a control operation.
    case targetIsCaller
    /// No live surface to deliver to. Resuming a dormant session is the user's decision.
    case targetNotRunning
    /// A terminal surface mid-turn or still booting: typed input would land inside whatever
    /// its TUI has on screen — a permission prompt, a half-written composer line, or the
    /// login shell of a CLI that has not finished starting — so it is refused rather than
    /// delivered somewhere unintended.
    case targetBusy
    /// The target is in a scope the actor may know about, but this operation was never granted.
    case notPermitted(ControlOperation)
    /// A dormant terminal cannot be safely woken unattended: its opening screen may require an
    /// answer that only the user can provide.
    case terminalCannotBeWoken
    case planExceedsGrant(field: String)
    /// A subagent's plan asked for more than the chat starting it has: there is no grant to
    /// read a ceiling from, so the parent's own posture is the ceiling.
    case planExceedsParent(field: String)
    case childrenAtCapacity(limit: Int)
    /// A subagent may not start subagents of its own: one level deep, so a delegation cannot
    /// fan out unseen below the row the user is watching.
    case subagentCannotDelegate
    /// A subagent reports back from the final reply its surface hands Threading at the turn's
    /// end: a native chat's transport always does, a terminal only where its runtime's
    /// turn-finished hook carries the reply (`lifecycleReportedFinalReply`). A plan on any other
    /// surface would start a chat whose answer never arrives.
    case subagentCannotReportBack(AgentKind)
    /// The turn a subagent has in flight was typed by the user, so it is theirs to stop. The
    /// parent's reach is over the work it asked for, not over the user's conversation with it.
    case subagentTurnBelongsToUser
    /// A terminal can be stopped only by pressing Escape, and only where the runtime is known to
    /// end a turn on it and the session reports its own turns — otherwise the key could land on
    /// a restore chooser or an idle prompt instead.
    case terminalTurnCannotBeStopped
    /// Escape was pressed in that terminal inside the last `CurfewDefaults.reinterruptSpacing`, by
    /// a stop or by a curfew (`TerminalInterruptGate`), and a second one can land at an idle
    /// prompt, where Claude opens its rewind chooser.
    case terminalStopTooSoon(retryAfterSeconds: Int)
    /// The provider was asked to stop and did not; the turn may still be running.
    case turnStopFailed(reason: String)
    case subagentsAtCapacity(limit: Int)
    case subagentStartRateReached(limit: Int, minutes: Int)
    case ceilingReached(reason: String)
    case sendRateReached(limit: Int)
    case messageIsRelay
    case accountUnknown
    /// The owner blocked that login for the calling chat's children in its Permissions pane.
    /// Refused before any account card: a blocked login is not put to the owner again.
    case accountBlocked
    case accountUnavailable(reason: String)
    case accountMoveBudgetReached(limit: Int)
    case workspaceUnavailable
    case supervisionUnknown
    case messageEmpty
    case messageTooLong(limit: Int)
    /// One of the **user's own** limits is holding the target's account. Carries the rule's own
    /// sentence, because the whole point of the case is that this is not the provider refusing:
    /// a caller told "spent" would report a quota problem the user does not have.
    case targetHeldByOwnLimit(reason: String)
    /// The user set a **curfew** on this session and it has passed. Carries the curfew's own
    /// sentence, for `targetHeldByOwnLimit`'s reason and one more of its own: this refusal is
    /// about a single conversation's clock rather than an account's spend, so a caller told
    /// "limit" would go looking at usage that is fine, and might reasonably try the same message
    /// on a sibling session that shares the account and is not under a curfew at all — which is
    /// the correct thing to do here and the wrong thing to do for a limit.
    case targetHeldByCurfew(reason: String)
    /// The surface was there and still did not take it (mid-launch, a remote participant
    /// holds input authority, the transport just exited).
    case deliveryFailed
    /// A steer needs a live native chat: steering is a stream operation, and a terminal or
    /// dormant session has no wire to steer over.
    case steerNeedsLiveChat
    /// The transport answered for itself: no steering primitive, no active turn to join, or
    /// a turn kind that refuses additions. Passed through, never downgraded to a queue.
    case steerUnavailable(SteerRefusal)
    /// This caller already holds as many watches as one session may. Bounded work: each watch
    /// spends a turn of the watcher's own usage when it fires, so an agent cannot arm a
    /// notice for every session it can see and then be woken by all of them.
    case watcherAtCapacity(limit: Int)
    /// The requested result wait would make two or more sessions wait on one another. Such a
    /// graph has no first completion edge, so the plane refuses it before installing the watch.
    case watchDependencyCycle
    /// A caller-supplied watch timeout must describe a future deadline. Omitting it is the
    /// distinct, valid request to keep the watch for the rest of this Threading run.
    case invalidWatchTimeout
}

/// How a message should meet the target's current turn.
enum ControlSendDisposition: String, Equatable, Sendable {
    /// Its own turn: now if the target is free, behind the running turn otherwise.
    case queue
    /// Joining the turn already running — additive guidance sharing that turn's context and
    /// budget, refused out loud where the transport cannot or the turn's kind will not.
    case steer
}

/// What became of a message handed to the control plane.
enum ControlSendOutcome: Equatable, Sendable {
    /// On its way as the target's next turn: a chat handed it straight through its visible
    /// queue (a last-moment transport refusal reclaims it there), a terminal was typed into
    /// and submitted.
    case sent(to: ControlSessionOverview)
    /// Parked behind the target's running turn, in the queue rail the user can see and edit.
    /// The queue lives with the running session and is not durable.
    case queued(behind: ControlSessionOverview)
    /// Typed into the target's terminal, and the session never confirmed a turn began. The
    /// message may sit unsent on its screen or have been discarded by a repaint the tracker
    /// cannot see — a compaction, a menu. Neither sent nor refused, and reported as exactly
    /// that: the caller decides whether to look, wait, or resend.
    case typedUnconfirmed(to: ControlSessionOverview)
    /// Joined the target's running turn — no new turn, no queue row; it shares that turn's
    /// context and settles under its terminal event.
    case steered(into: ControlSessionOverview)
    /// The target could not take it now — a terminal mid-turn or still booting, or no live
    /// surface at all — so the message was stored durably as agent mail in the target's own
    /// mailbox instead of being refused. Busy agents are told only that mail is waiting and read
    /// the text with `mail_inbox`; a dormant session is told at its next launch. Nothing was
    /// typed and nothing was queued in memory.
    case storedInMailbox(for: ControlSessionOverview)
    case refused(ControlRefusal)
}

/// The next activity boundary a session watch has captured.
///
/// The edge is chosen from the target's current state while the watch is installed on the main
/// actor. A caller can therefore keep fail-closed current-state coverage by re-arming after every
/// notice: a busy target next reports settlement, and a settled target next reports a start.
enum ControlWatchEdge: Equatable, Sendable {
    case turnStarted
    case turnSettled
}

/// What became of an ask to be told when another session changes activity phase.
enum ControlWatchOutcome: Equatable, Sendable {
    /// Armed on the opposite edge from the target's state at registration time.
    /// `expiresAfter == nil` means there is no wall-clock expiry; the watch still dies with this
    /// run of Threading and remains bounded by `maximumPerWatcher`.
    case armed(
        on: ControlSessionOverview,
        awaiting: ControlWatchEdge,
        expiresAfter: TimeInterval?
    )
    /// This caller already watches that session; the ask changed nothing and the one notice
    /// still arrives. Coalesced rather than doubled, so a repeated ask cannot buy two notices.
    case alreadyWatching(on: ControlSessionOverview, awaiting: ControlWatchEdge)
    case refused(ControlRefusal)
}

/// What became of a targeted archive request.
enum ControlArchiveOutcome: Equatable, Sendable {
    case scheduled(ControlSessionOverview)
    /// The target was the caller's own subagent, mid-turn: its turn was asked to stop, and the
    /// archive lands after the settle grace without waiting for that turn to report its end, so a
    /// turn that ignores the stop is ended by the archive instead of holding it. `waitsForSettle`
    /// is the exception for a managed workspace, which is delivered as the archive lands and so
    /// waits for the stopped turn to settle like any manager's archive.
    case stoppingTurn(ControlSessionOverview, waitsForSettle: Bool)
    case alreadyPending(ControlSessionOverview)
    case cancelled(ControlSessionOverview)
    case nothingPending(ControlSessionOverview)
    case refused(ControlRefusal)
}

/// What became of a request to end the turn one of the caller's subagents has in flight.
enum ControlStopOutcome: Equatable, Sendable {
    /// A native chat's provider says the turn stopped. The chat stays open for a follow-up.
    case stopped(ControlSessionOverview)
    /// Escape was pressed in its terminal. The session's own report settles the turn; nothing
    /// here can confirm it sooner, so it is reported as pressed rather than as stopped.
    case interruptSent(ControlSessionOverview)
    /// It had no turn in flight, so nothing was pressed.
    case nothingRunning(ControlSessionOverview)
    case refused(ControlRefusal)
}

/// What became of a targeted rename request.
enum ControlRenameOutcome: Equatable, Sendable {
    case renamed(ControlSessionOverview, visibleTitle: String)
    case protectedByUserTitle(ControlSessionOverview, visibleTitle: String)
    case refused(ControlRefusal)
}

/// What became of adopting or releasing an existing session.
enum ControlSupervisionMutationOutcome: Equatable, Sendable {
    case adopted(Supervision)
    case released(Supervision)
    case alreadyManaged(Supervision)
    case refused(ControlRefusal)
}

/// Named budgets for watches, per the bounded-work rule.
enum ControlWatchDefaults {
    /// How many watches one session may hold at once. Each one spends a turn of the watcher's
    /// own usage when it fires, so this is a bound on being woken as much as on memory.
    static let maximumPerWatcher = 8

    /// Fired notices a watcher could not take yet — mid-turn at its own terminal — held for
    /// its next settle edge. Bounded like every input-controlled collection; past the cap new
    /// facts are dropped with a ledger record rather than growing the queue.
    static let maximumHeldNotices = 8

    /// A supplied timeout becomes one timer, and its magnitude does not change the bounded
    /// amount of work held. It must still be finite and in the future so Foundation is never
    /// asked to schedule a nonsensical deadline. Omission, rather than a magic large number,
    /// is how a caller requests no wall-clock expiry.
    static func isValid(timeout: TimeInterval) -> Bool {
        timeout.isFinite && timeout > 0
    }
}

/// Named budgets, per the bounded-work rule.
enum ControlDefaults {
    /// One cross-session message. Generous for a conclusion or a brief; far below anything
    /// that could stand in for a transcript, which `conversation_history` exists for.
    static let maximumMessageLength = 16_384

    /// Generated request ids are UUIDs. The larger cap leaves room for a future opaque format
    /// without letting an unbounded tool argument become work on the main actor.
    static let maximumPermissionRequestIDLength = 256
}
