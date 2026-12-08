import Foundation

extension ControlRefusal {
    var toolWords: String {
        switch self {
        case .callerUnknown:
            "This session is no longer in the sidebar, so it has no project to act in."
        case .targetUnknown:
            """
            No session with that id is reachable here. list_sessions names this project's \
            sessions and added local checkouts of the same repository, plus any explicitly granted scope.
            """
        case .targetArchived:
            "That session has been archived. The user restores it from Settings ▸ Archived."
        case .targetIsCaller:
            "That id is this session's own. Say it in your reply instead."
        case .targetNotRunning:
            "That session is dormant — no agent is running to receive a message."
        case .targetBusy:
            "That terminal is mid-turn or still starting, so input cannot safely be delivered."
        case .targetHeldByOwnLimit(let reason):
            "\(reason) This is the user's own limit, not the provider's."
        case .targetHeldByCurfew(let reason):
            "\(reason) The user set a curfew on this session; it lifts when they lift it."
        case .notPermitted(.stopSubagentTurn):
            "Only the chat that started a subagent may stop its turn, and that session is not one of yours."
        case .notPermitted(let operation):
            "This session was not granted permission to \(operation.supervisionToolName ?? "perform that operation")."
        case .terminalCannotBeWoken:
            "That terminal is dormant and may need a user answer before it can safely resume."
        case .planExceedsGrant(let field):
            "The requested \(field) exceeds this manager's grant."
        case .planExceedsParent(let field):
            "The requested \(field) exceeds what this session itself may do, which caps its subagents."
        case .subagentCannotDelegate:
            "A subagent cannot start subagents of its own. Do the work here, or report back and let the parent delegate."
        case .subagentCannotReportBack(let kind):
            kind.supportsNativeUI
                ? "\(kind.displayName)'s terminal does not hand Threading its final reply, so a terminal subagent could not report back. Omit uses_native_ui to run it in Threading's native chat; a Claude subagent can run in its terminal."
                : "\(kind.displayName) runs only in its terminal here, and that terminal does not hand Threading its final reply, so it cannot report back as a subagent. Choose claude, codex, grok, cursor or antigravity."
        case .subagentTurnBelongsToUser:
            "The user typed the turn that subagent is running, so it is theirs to stop. Wait for it to settle; watch_session tells you when."
        case .terminalTurnCannotBeStopped:
            "Threading cannot tell that terminal's turn apart from its prompt, so it will not press Escape there. Archive the subagent with archive_session to end it instead."
        case .terminalStopTooSoon(let seconds):
            "Escape was pressed in that subagent's terminal moments ago, and Threading presses it at most once every \(Int(CurfewDefaults.reinterruptSpacing)) seconds: a second Escape at Claude's idle prompt opens its rewind chooser. Try again in \(seconds) s, or archive it with archive_session to end it now; watch_session tells you when its turn settles."
        case .turnStopFailed(let reason):
            "The subagent's provider did not stop the turn: \(reason) It may still be running; archive_session ends it."
        case .subagentsAtCapacity(let limit):
            "This session already has its maximum of \(limit) live subagents. Archive a settled one first."
        case .subagentStartRateReached(let limit, let minutes):
            "This session has started \(limit) subagents in the last \(minutes) minutes. Wait before starting another."
        case .childrenAtCapacity(let limit):
            "This manager already has its maximum of \(limit) active child sessions."
        case .ceilingReached(let reason):
            "The manager's spend ceiling has been reached: \(reason)"
        case .sendRateReached(let limit):
            "This manager has reached its limit of \(limit) cross-session messages per minute."
        case .messageIsRelay:
            "Do not relay a child transcript through the manager; subscribe to child events instead."
        case .accountUnknown:
            "That account does not exist. List accounts again and use one of the returned ids."
        case .accountBlocked:
            """
            The owner has blocked that login for this chat's child chats, so it cannot be used or \
            asked for. If you named no account, the default login is the blocked one: name another \
            account, or tell the user.
            """
        case .accountUnavailable(let reason):
            "That account cannot accept this session: \(reason)"
        case .accountMoveBudgetReached(let limit):
            "This manager has reached its limit of \(limit) account moves today."
        case .workspaceUnavailable:
            "This session has no managed workspace that can be finished."
        case .supervisionUnknown:
            "That supervision relationship no longer exists."
        case .messageEmpty:
            "Provide a message: whole sentences, as the receiving conversation will read them."
        case .messageTooLong(let limit):
            "The message is over the \(limit)-character limit. Send the conclusion, not the transcript."
        case .deliveryFailed:
            "The session did not take the message; it may be mid-launch or held by a remote participant."
        case .steerNeedsLiveChat:
            "Steering needs a running native chat turn. Send with the queue disposition instead."
        case .watcherAtCapacity(let limit):
            "This session already holds \(limit) watches; wait for one to settle or expire."
        case .watchDependencyCycle:
            "That watch would make the sessions wait on one another. Let the existing watch deliver its result instead."
        case .invalidWatchTimeout:
            "timeout_minutes must be a positive finite number, or omitted for this Threading run."
        case .steerUnavailable(let refusal):
            switch refusal {
            case .unsupported:
                "That provider has no steering primitive. Send with the queue disposition instead."
            case .noActiveTurn:
                "Nothing is running to steer. Send with the queue disposition instead."
            case .turnKindRefusesSteering:
                "The turn in flight refuses additions. Queue the message behind it instead."
            }
        }
    }
}
