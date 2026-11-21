import Foundation

// MARK: - Delegation Posture

/// The permission mode a chat is running in **now**: the mode its subagents start under when
/// they name none, and the most they may ask for.
///
/// `AgentSession.permissionMode` is the wrong fact for this, and it shipped as the ceiling. It
/// records the mode a session was *launched* with — nil for one that left the choice to
/// Threading's default or the CLI's own configuration — and a terminal's Shift+Tab never writes
/// back to it. A chat launched that way and switched to Auto therefore read as Manual, and every
/// subagent it started stopped at its first permission question: the opposite of a helper that
/// can run for hours on its own.
///
/// The order, strongest first:
///
/// 1. **What the running chat's own record says it is in** (`ObservedPermissionMode`). Shift+Tab,
///    a CLI default and a launch flag all end up there, written by the runtime that enforces
///    them. It is the posture itself rather than a setting about it, which is why it outranks
///    the launch record here while `ResolvedPermissionMode` ranks configuration above it: that
///    type answers what the *next* launch will run in, this one what the running agent may do.
/// 2. **The mode it was launched with**, which its launch line stated.
/// 3. **What that launch inherited** and the runtime applies — Threading's default, then the
///    CLI's own configuration (`ResolvedPermissionMode.configured`, the half of
///    `governingMode` that reads settings files). A mode remembered from a *different*
///    conversation is never used: it describes another process.
/// 4. **Manual**, the closed end, when nothing names one — and for a runtime with no permission
///    modes at all, whose posture this vocabulary cannot state.
///
/// Reading the observation does not loosen the ceiling. The record is the runtime's own; a chat
/// able to forge it would already need the shell access that lets it launch a CLI with whatever
/// flag it liked, so the bound a helper is held to stays the parent's real reach.
///
/// Nothing here reads a file on the main actor. `refresh` reads the transcript and the CLI's
/// configuration on workers and keeps the configuration's answer in memory; `current` combines
/// what is already in memory.
@MainActor
enum DelegationPosture {

    // MARK: - Properties

    /// What each chat's own CLI configuration chooses, as `refresh` last read it off the main
    /// thread; an inner nil is "read, and it states none". Memory only, one entry per chat that
    /// delegated this run, replaced at every refresh so an edited configuration reaches the next
    /// start, and dropped whole past `DelegationPostureDefaults.rememberedChats`.
    private static var configured: [SessionID: AgentPermissionMode?] = [:]

    // MARK: - Public Methods

    /// The order above as a pure function, so it can be read and tested without a transcript.
    static func resolve(
        observed: AgentPermissionMode?,
        record: AgentPermissionMode?,
        appDefault: AgentPermissionMode?,
        configured: AgentPermissionMode?
    ) -> AgentPermissionMode {
        observed ?? record ?? appDefault ?? configured ?? .manual
    }

    /// The posture of one running chat, from what is already in memory. Call `refresh` first
    /// where the answer decides something: until it has read them, the transcript's record and
    /// the CLI's configuration are not known here and the order falls through them.
    static func current(of session: AgentSession, in project: Project) -> AgentPermissionMode {
        guard session.kind.supportsPermissionModes else { return .manual }
        return resolve(
            observed: ObservedPermissionMode.known(for: session, in: project),
            record: session.permissionMode,
            appDefault: AppSettings.shared.defaultPermissionMode,
            configured: configured[session.id] ?? nil
        )
    }

    /// The posture of the session with this id, or nil when it is not in the store.
    static func current(ofSessionID sessionID: SessionID) -> AgentPermissionMode? {
        guard let session = ProjectStore.shared.session(withID: sessionID),
              let project = ProjectStore.shared.project(forSessionID: sessionID) else { return nil }
        return current(of: session, in: project)
    }

    /// Re-reads the running chat's own record and its CLI's configuration off the main thread,
    /// then answers once, so the `current` that follows describes this moment rather than the
    /// last time something painted the chip.
    static func refresh(
        sessionID: SessionID,
        completion: @escaping @MainActor @Sendable () -> Void
    ) {
        guard let session = ProjectStore.shared.session(withID: sessionID),
              let project = ProjectStore.shared.project(forSessionID: sessionID),
              session.kind.supportsPermissionModes else {
            return completion()
        }
        let kind = session.kind
        let account = AgentAccountDiscovery.account(for: kind, handle: session.accountHandle)
        let directory = session.workingDirectory(in: project)
        ObservedPermissionMode.current(for: session, in: project) { _ in
            DispatchQueue.global(qos: .userInitiated).async {
                // Both settings readers keep lock-guarded caches; this is the stat and parse
                // the permission chip would otherwise pay for on the main thread.
                let mode = ResolvedPermissionMode.configured(
                    for: kind,
                    account: account,
                    projectDirectory: directory
                )
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if configured.count >= DelegationPostureDefaults.rememberedChats {
                            configured.removeAll()
                        }
                        configured[sessionID] = .some(mode)
                        completion()
                    }
                }
            }
        }
    }
}

// MARK: - Defaults

enum DelegationPostureDefaults {
    /// Chats whose configuration is remembered at once. Far above the parents that delegate in
    /// one run, and only a bound on memory: a dropped entry is read again at the next start.
    static let rememberedChats = 256
}
