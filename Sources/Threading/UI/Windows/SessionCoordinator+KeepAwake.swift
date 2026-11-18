import Foundation

// MARK: - Keep Awake

/// Starts a pinned session's agent for `SessionKeepAwakeCoordinator`.
///
/// The mail and scheduled-message wakes' shape (`SessionCoordinator+MailWake`), minus their
/// message: a kept session is started with nothing to say, so a resumed terminal is never typed
/// into and a native conversation opens on its own continuation, exactly as a launch restore
/// would. `control-plane.md` refuses to resume a dormant target because booting an agent is the
/// user's decision — and here the user made it in advance, by switching the setting on and
/// pinning the session.
@MainActor
extension SessionCoordinator {
    func performKeepAwakeStart(_ sessionID: SessionID) -> Bool {
        let runtime = environment.agentRuntime
        guard let session = environment.projectStore.session(withID: sessionID),
              !session.isArchived,
              !runtime.hasAgentRunningOrStarting(sessionID: sessionID) else { return false }

        environment.eventLog.record(.session, "Keeping a pinned session awake", [
            "session": sessionID.uuidString
        ])

        // On screen, the dormant placeholder (or the conversation kept after its agent exited)
        // is what the user is looking at. Resuming in place is what its own Resume button does;
        // a background launch would leave that placeholder standing over a live agent.
        if container.currentSessionID == sessionID {
            container.resumeCurrentSession()
            return true
        }

        // A conversation kept after its agent exited still occupies the runtime's slot, and
        // `launchInBackground` refuses a session that already has one.
        if runtime.hasEndedConversation(sessionID: sessionID) {
            runtime.discard(sessionID: sessionID)
        }
        return container.launchInBackground(sessionID: sessionID)
    }
}
