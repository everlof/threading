import Foundation

// MARK: - Live Inputs

@MainActor
extension KeepRunningReadiness.Inputs {

    /// What the app holds about one chat now, or nil when the chat is gone.
    ///
    /// Every read is in memory: the store's records, settings, the resolved limit answer, the
    /// curfew hold and discovery's cached logins. A guide recomputes this on every relevant
    /// change while it is open, and a handful of logins is the whole of the work.
    ///
    /// `canSwitchSurface` is the caller's because the rule belongs to the surface switch it
    /// describes (`SessionSurfaceTogglePresentation`), not to Core.
    static func live(
        sessionID: SessionID,
        store: ProjectStore,
        settings: AppSettings,
        canSwitchSurface: (AgentKind) -> Bool,
        logins: (AgentKind) -> [AgentAccount] = { AgentAccountDiscovery.allAccounts(for: $0) },
        companies: ProjectDefaultAccounts.Companies = .live,
        now: Date = Date()
    ) -> KeepRunningReadiness.Inputs? {
        guard let session = store.session(withID: sessionID) else { return nil }
        let project = store.project(forSessionID: sessionID)
        let kind = session.kind
        let runtimeLogins = kind.supportsAccounts ? logins(kind) : []
        // What recovery reads (`LimitRecoveryBoundary`): the project's own list and the company
        // holding the chat's login, so the guide names the logins a move would try. A company
        // standing in for a missing list is not read here: it chooses where new work starts.

        return KeepRunningReadiness.Inputs(
            isPinned: session.isPinned,
            isArchived: session.isArchived,
            keepsPinnedSessionsAwake: settings.keepsPinnedSessionsAwake,
            runtime: kind,
            runsOnRemoteHost: RemoteTranscriptMirror.host(for: session, in: project, store: store) != nil,
            usesNativeUI: session.usesNativeUI,
            canSwitchSurface: canSwitchSurface(kind),
            limitRecovery: LimitRecoveryResolution.answer(
                forSessionID: sessionID,
                in: store,
                companies: companies
            ),
            currentLogin: session.accountHandle,
            logins: runtimeLogins.map {
                KeepRunningReadiness.Login(
                    id: $0.id,
                    name: $0.presentation(in: .chooser).visibleName,
                    isEnabled: $0.isEnabled
                )
            },
            projectAccounts: project?.defaultAccounts,
            projectPick: project?.defaultAccountsPick ?? .inOrder,
            company: LimitRecoveryResolution.company(for: session, companies: companies),
            backgroundHostEnabled: settings.ptyHostEnabled,
            refusesBackgroundHost: session.backgroundHost == false,
            curfewHolds: CurfewHoldPolicy.isHeld(sessionID: sessionID, in: store, at: now),
            lastLaunchFailed: session.lastLaunchFailure != nil
        )
    }
}

// MARK: - Session Limit Recovery Choice

/// The one writer of a chat's own answer to its usage limit, shared by the chat menu's **When the
/// Limit Is Reached** and the Keep Running guide.
///
/// It stores **nil where the wanted answer already matches what the chat would inherit**, so a
/// chat keeps following its checkout and Settings and a later change there still reaches it
/// (`limit-recovery.md`, "It is chosen at three scopes"). Two writers spelling that rule twice is
/// how one of them would come to pin a value the other leaves inheriting.
///
/// Under a company the rule is `LimitRecoveryResolution.sessionRecord`'s: following the company
/// is its own row (`follow`), so a concrete choice beside it is stored as itself.
@MainActor
enum SessionLimitRecoveryChoice {

    @discardableResult
    static func choose(
        _ policy: LimitRecoveryPolicy,
        forSessionID sessionID: SessionID,
        in store: ProjectStore,
        companies: ProjectDefaultAccounts.Companies = .live
    ) -> ProjectMutationResult {
        let inherited = LimitRecoveryResolution.inheritedAnswer(
            beyondSessionID: sessionID,
            in: store,
            companies: companies
        )
        return store.setLimitRecoveryPolicy(
            LimitRecoveryResolution.sessionRecord(for: policy, inheriting: inherited),
            forSessionID: sessionID
        )
    }

    /// Lets the chat follow what it inherits again: the checkout, the company or Settings.
    @discardableResult
    static func follow(
        forSessionID sessionID: SessionID,
        in store: ProjectStore
    ) -> ProjectMutationResult {
        store.setLimitRecoveryPolicy(nil, forSessionID: sessionID)
    }
}
