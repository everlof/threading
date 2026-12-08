import Foundation

// MARK: - Limit Recovery Pause

/// What limit recovery is doing with a conversation it carries, in the terms a reader outside the
/// conversation needs (`companies.md` D9): `watch_session`, and a subagent's parent.
///
/// A conversation recovery carries reads as idle on its row, because something is carrying it on.
/// To anyone waiting on its result that is the wrong fact: it has not finished, it is paused.
enum LimitRecoveryPause: Equatable, Sendable {
    /// Parked until a usage window resets: the login it waits for, and when it continues.
    case waits(loginName: String?, until: Date)
    /// Being decided, or being moved to another login. It continues by itself, or recovery says
    /// it gave up (`LimitRecoveryDidGiveUp`).
    case recovering

    /// The wait an owed recovery continuation describes. Recovery files its waits against a usage
    /// window's reset (`ScheduledMessage.isOwedLimitRecoveryContinuation`); the word it files after
    /// a move is due in seconds and is no wait.
    static func waiting(
        in messages: [ScheduledMessage],
        loginName: (AccountID?) -> String?
    ) -> LimitRecoveryPause? {
        guard let wait = messages.first(where: \.isOwedLimitRecoveryContinuation),
              let dueAt = wait.dueAt else { return nil }
        return .waits(loginName: loginName(wait.limitRecoveryAccountID), until: dueAt)
    }
}

// MARK: - The Hover Card's Wait

/// The hover card's state line while a conversation waits across its company for another login:
/// what the ribbon says, as one fact ("Waits for Sonda02 at 18:40"). Nil for every other state,
/// the plain wait on its own login included, which keeps the card's own reset wording.
enum LimitRecoveryWaitLine {
    static func text(
        for messages: [ScheduledMessage],
        loginName: (AccountID) -> String?,
        now: Date = Date()
    ) -> String? {
        guard let wait = messages.first(where: {
            $0.isOwedLimitRecoveryContinuation && $0.limitRecoveryAccountID != nil
        }),
              let accountID = wait.limitRecoveryAccountID,
              let dueAt = wait.dueAt,
              let name = loginName(accountID) else { return nil }
        return L10n.format("Waits for %@ at %@", name, UsageFormat.glanceMoment(dueAt, from: now))
    }
}

// MARK: - Events

/// Recovery parked a conversation for a usage window's reset: the plain wait, or the wait for the
/// first company login back. Announced once per wait it files, for the owners that tell someone
/// who is not looking: a subagent's parent, and a `watch_session` held while recovery decided.
struct LimitRecoveryDidPark: AppEvent {
    static let name = Notification.Name("ThreadingLimitRecoveryDidPark")
    let sessionID: SessionID
    /// The login it waits for, by the name the user gave it. Nil when it could not be named.
    let loginName: String?
    let dueAt: Date
}

/// Limit recovery needs a terminal conversation's agent running to carry it on, and nobody is
/// showing it: a continuation came due while it was dormant (`companies.md` D9). The keep-awake
/// coordinator starts it, one relaunch per conversation at a time, and reports a start that did
/// not come up rather than trying again.
struct LimitRecoveryRelaunchRequested: AppEvent {
    static let name = Notification.Name("ThreadingLimitRecoveryRelaunchRequested")
    let sessionID: SessionID
}

// MARK: - Host-Typed Turns

/// The turns the host typed into a terminal on the agent's behalf, told apart from a person's
/// where a terminal reports its prompt: the `UserPromptSubmit` hook (`companies.md` D9).
///
/// A rendered conversation knows each queued row's origin; a terminal reports only the words. So
/// the words are marked where the host types them, and the next turn opening with exactly those
/// words is the host's. One mark per session, replaced by the next and spent by its turn, and
/// dropped once older than any turn-start receipt could be, so a mark that outlived its typing
/// never claims a person's own later "continue".
@MainActor
enum HostTypedTurns {
    private struct Mark {
        let text: String
        let typedAt: Date
    }

    private static var marks: [SessionID: Mark] = [:]

    static func mark(_ sessionID: SessionID, text: String, at now: Date = Date()) {
        marks[sessionID] = Mark(text: normalized(text), typedAt: now)
    }

    /// Whether the turn that opened with `prompt` is the one the host typed. Spends the mark.
    static func consume(_ sessionID: SessionID, prompt: String?, at now: Date = Date()) -> Bool {
        guard let mark = marks[sessionID] else { return false }
        guard now.timeIntervalSince(mark.typedAt) <= HostTypedTurnDefaults.lifetime else {
            marks.removeValue(forKey: sessionID)
            return false
        }
        guard let prompt, normalized(prompt) == mark.text else { return false }
        marks.removeValue(forKey: sessionID)
        return true
    }

    /// The prompt a reported turn start counts as a person's: nil when the host typed it, so no
    /// reader of provenance takes the host's word for a person's. Spends the mark.
    static func personsPrompt(_ sessionID: SessionID, reported prompt: String?, at now: Date = Date()) -> String? {
        consume(sessionID, prompt: prompt, at: now) ? nil : prompt
    }

    static func forget(_ sessionID: SessionID) {
        marks.removeValue(forKey: sessionID)
    }

    private static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum HostTypedTurnDefaults {
    /// Well past the terminal's own turn-start receipt (`SessionMessageDeliveryDefaults`), which
    /// is what a typed continuation waits on before it counts as delivered.
    static let lifetime: TimeInterval = 60
}

// MARK: - The Parent's Mail

/// What a subagent's parent is told when recovery parks its child or gives it up (`companies.md`
/// D9). Threading's words, never the child's, so the text says who is speaking; agent-facing
/// times are ISO 8601, as every other control-plane answer gives them.
enum LimitRecoveryParentMail {

    static func parked(
        childTitle: String,
        childID: SessionID,
        loginName: String?,
        until dueAt: Date
    ) -> String {
        let when = agentTime(dueAt)
        let wait = loginName.map {
            "It waits for \($0) to reset at \(when), then continues by itself."
        } ?? "It waits for its login to reset at \(when), then continues by itself."
        return """
            [Threading] Your subagent “\(childTitle)” (\(childID.uuidString.lowercased())) stopped \
            at its usage limit and is paused. \(wait) Its report reaches you by mail as usual \
            when it finishes. This is Threading speaking, not the subagent.
            """
    }

    static func gaveUp(childTitle: String, childID: SessionID, reason: String) -> String {
        """
        [Threading] Your subagent “\(childTitle)” (\(childID.uuidString.lowercased())) is stopped \
        at its usage limit and needs a decision. Threading could not carry it on: \(reason). \
        Nothing runs there until its login resets or the user moves it to another login. This is \
        Threading speaking, not the subagent.
        """
    }

    /// A moment as every agent-facing answer gives it: ISO 8601, to the second.
    static func agentTime(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

// MARK: - The Watch's Words

/// How `watch_session` names a target limit recovery has paused (`companies.md` D9): paused at
/// its usage limit, with the login and time when they are known, never finished or idle.
extension LimitRecoveryPause {

    /// The body of the notice a watch on the target's settling spends.
    var watchNoticeBody: String {
        switch self {
        case .waits(let loginName, let until):
            let login = loginName ?? "its login"
            return "is paused at its usage limit. It waits for \(login) to reset at "
                + "\(LimitRecoveryParentMail.agentTime(until)), then continues by itself."
        case .recovering:
            return "is paused at its usage limit while Threading carries it on to another login "
                + "or a reset. It continues by itself."
        }
    }

    /// The lead of the answer arming a watch on a target already paused: when it continues, not
    /// when a settled session next starts.
    var watchArmLead: String {
        switch self {
        case .waits(let loginName, let until):
            let login = loginName ?? "its login"
            return "It is paused at its usage limit and waits for \(login) to reset at "
                + "\(LimitRecoveryParentMail.agentTime(until)); when it continues"
        case .recovering:
            return "It is paused at its usage limit while Threading carries it on; when it continues"
        }
    }
}

// MARK: - A Rendered Conversation's Refusal

/// A rendered conversation's refusal as recovery takes it (`companies.md` D9): the provider's
/// words where they are recognised, else the class its stream typed for the turn
/// (`AgentTurnFailure.usageLimit`), so a refusal counts wherever a runtime states it.
///
/// Each live refusal gets an identity of its own, the part a transcript's record id plays for a
/// terminal: two refusals in the same words are two stops, and asking about the same one twice
/// (the turn's edge, then an owner looking now) is one.
enum NativeUsageLimitRefusal {
    static func stop(
        text: String?,
        typed: AgentTurnFailure?,
        identity: String = UUID().uuidString.lowercased()
    ) -> UsageLimitStop? {
        let recognised = UsageLimitStop.recognised(in: text)
        var typedReset: Date?
        var isTypedLimit = false
        if case .usageLimit(let resetsAt, _) = typed {
            isTypedLimit = true
            typedReset = resetsAt
        }
        guard recognised != nil || isTypedLimit else { return nil }

        let stated = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        return UsageLimitStop(
            message: recognised?.message
                ?? stated.flatMap { $0.isEmpty ? nil : $0 }
                ?? TranscriptUsageLimitDefaults.unstatedRefusal,
            resetHint: recognised?.resetHint ?? typedReset.map { UsageFormat.glanceMoment($0) },
            recordID: NativeUsageLimitRefusalDefaults.recordPrefix + identity
        )
    }
}

extension NativeUsageLimitRefusal {
    /// Whether a rendered conversation's standing stop is one its live stream refused, rather than
    /// one restored from its transcript: replay restores history, and history is never decided on.
    static func isLive(_ stop: UsageLimitStop) -> Bool {
        stop.recordID?.hasPrefix(NativeUsageLimitRefusalDefaults.recordPrefix) == true
    }
}

enum NativeUsageLimitRefusalDefaults {
    static let recordPrefix = "native:"
}
