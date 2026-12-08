import Foundation

// MARK: - Scope

/// Which record answered for a session's limit recovery.
///
/// Named rather than inferred from "is the session's field nil", because both the menu's
/// checkmark and the row's mark need to tell *chose it* from *followed somebody who chose it* —
/// the same distinction `ThemeScope` draws, for the same surfaces.
enum LimitRecoveryScope: Equatable, Sendable {
    case session
    case project
    /// The active company holding the chat's **current login**, when that company switches
    /// accounts on its own (`Company.switchesOnLimit`). Never the project's company: the
    /// conversation's content stays with the payer whose login it ran on (`companies.md` D6).
    case company
    case app
}

// MARK: - Limit Recovery Resolution

/// Which policy governs one conversation, and who said so.
///
/// Four scopes, narrowest first: the chat, its checkout, the company holding the chat's login,
/// the Settings choice. The company answers only `resumeOnBestAccount`, and only while it
/// switches; with companies off, or a login in no company, the chain is the three it always was.
/// Absent means
/// **inherit, not copy** — the rule every scoped setting here follows (`ThemeResolution`,
/// `AttentionAlertScope`, `SoundResolution`) — so arming a checkout still reaches the chats
/// inside it that never answered, and changing Settings still reaches the checkouts that never
/// did either.
///
/// The chain is pure, and separately from the store on purpose: this is the rule that decides
/// whether the app types into somebody's session unattended, and it should be assertable with no
/// home directory, no database and no live agent. The `@MainActor` conveniences below are the
/// only part that knows where the records live.
enum LimitRecoveryResolution {

    /// A resolved policy and the scope that supplied it.
    struct Answer: Equatable, Sendable {
        let scope: LimitRecoveryScope
        let policy: LimitRecoveryPolicy
        /// The company that answered, when `scope` is `.company`: what an Inherit row names.
        var company: Company? = nil
    }

    // MARK: - The Chain

    /// Resolves narrowest-first. The app scope always answers, so this cannot fail.
    ///
    /// `company` is the active company holding the chat's current login, switching or not; it
    /// answers only while it switches (`companyPolicy`). Nil keeps the chain exactly as it was
    /// before companies existed.
    static func resolve(
        session: LimitRecoveryPolicy?,
        project: LimitRecoveryPolicy?,
        company: Company? = nil,
        app: LimitRecoveryPolicy
    ) -> Answer {
        if let session { return Answer(scope: .session, policy: session) }
        if let project { return Answer(scope: .project, policy: project) }
        if let policy = companyPolicy(company) {
            return Answer(scope: .company, policy: policy, company: company)
        }
        return Answer(scope: .app, policy: app)
    }

    /// What a company says when its login runs out: continue on the best of its logins while it
    /// switches, nothing at all when it does not, so the Settings choice decides.
    static func companyPolicy(_ company: Company?) -> LimitRecoveryPolicy? {
        guard let company, company.switchesOnLimit else { return nil }
        return .resumeOnBestAccount
    }

    /// What a record *would* follow if it said nothing — the answer a menu names beside its
    /// Inherit state, and the value a writer compares against before storing anything.
    ///
    /// Expressed as resolution with that one level removed rather than as a second rule, so the
    /// label and the writer cannot drift apart; `SoundResolution.inherited(_:at:beyond:)` is the
    /// same construction for the same reason.
    static func inherited(
        beyond scope: LimitRecoveryScope,
        project: LimitRecoveryPolicy?,
        company: Company? = nil,
        app: LimitRecoveryPolicy
    ) -> LimitRecoveryPolicy {
        inheritedAnswer(beyond: scope, project: project, company: company, app: app).policy
    }

    /// The same, with the scope that would answer: what lets a chat's Inherit row say "Follow
    /// Sonda" rather than only what Sonda would do.
    static func inheritedAnswer(
        beyond scope: LimitRecoveryScope,
        project: LimitRecoveryPolicy?,
        company: Company? = nil,
        app: LimitRecoveryPolicy
    ) -> Answer {
        switch scope {
        case .session:
            return resolve(session: nil, project: project, company: company, app: app)
        case .project:
            return resolve(session: nil, project: nil, company: company, app: app)
        case .company, .app:
            return resolve(session: nil, project: nil, app: app)
        }
    }

    // MARK: - Writing A Choice

    /// What a chat stores for a choice: nil where it equals what the chat would inherit, so the
    /// chat keeps following and a later change still reaches it.
    ///
    /// **Except under a company.** A company's answer is followed through its own Inherit row
    /// ("Follow Sonda"), so a concrete row chosen beside it is the chat's own answer and is kept
    /// even when it is the same policy: the company can switch itself off, and a chat that said
    /// "continue on the best login" in so many words should not stop with it.
    static func sessionRecord(
        for choice: LimitRecoveryPolicy,
        inheriting inherited: Answer
    ) -> LimitRecoveryPolicy? {
        guard inherited.scope != .company else { return choice }
        return choice == inherited.policy ? nil : choice
    }

    /// What a checkout stores for a choice. Nil where it equals Settings and no company could
    /// answer in between; once one could, a checkout's chats on company logins would follow the
    /// company instead, so a concrete choice is stored as itself and only the checkout's Follow
    /// row stores nothing.
    static func projectRecord(
        for choice: LimitRecoveryPolicy,
        app: LimitRecoveryPolicy,
        companiesMayAnswer: Bool
    ) -> LimitRecoveryPolicy? {
        choice == app && !companiesMayAnswer ? nil : choice
    }

    // MARK: - Reading The Records

    // The store is a parameter rather than `ProjectStore.shared` reached for inside.
    //
    // A sidebar is built against whichever store it was handed — its tests build one of their
    // own — so a lookup that reaches past it answers about the wrong records, and merely
    // *touching* the singleton in a test loads the real database and posts its change
    // notifications into the controller under test. That is not a hypothetical: rows call this
    // on the mounting path, and it broke `SidebarTreeBuilderTests` wholesale.

    /// The policy governing one conversation.
    @MainActor
    static func policy(
        forSessionID sessionID: SessionID,
        in store: ProjectStore = .shared,
        companies: ProjectDefaultAccounts.Companies = .live
    ) -> LimitRecoveryPolicy {
        answer(forSessionID: sessionID, in: store, companies: companies).policy
    }

    /// The same, with the scope that decided it.
    @MainActor
    static func answer(
        forSessionID sessionID: SessionID,
        in store: ProjectStore = .shared,
        companies: ProjectDefaultAccounts.Companies = .live
    ) -> Answer {
        let session = store.session(withID: sessionID)
        return resolve(
            session: session?.limitRecoveryPolicy,
            project: store.project(forSessionID: sessionID)?.limitRecoveryPolicy,
            company: session.flatMap { company(for: $0, companies: companies) },
            app: LimitRecoverySettings.policy
        )
    }

    /// What this conversation would follow if it had no answer of its own.
    @MainActor
    static func inherited(
        beyondSessionID sessionID: SessionID,
        in store: ProjectStore = .shared,
        companies: ProjectDefaultAccounts.Companies = .live
    ) -> LimitRecoveryPolicy {
        inheritedAnswer(beyondSessionID: sessionID, in: store, companies: companies).policy
    }

    /// The same, with the scope that would answer.
    @MainActor
    static func inheritedAnswer(
        beyondSessionID sessionID: SessionID,
        in store: ProjectStore = .shared,
        companies: ProjectDefaultAccounts.Companies = .live
    ) -> Answer {
        inheritedAnswer(
            beyond: .session,
            project: store.project(forSessionID: sessionID)?.limitRecoveryPolicy,
            company: store.session(withID: sessionID).flatMap { company(for: $0, companies: companies) },
            app: LimitRecoverySettings.policy
        )
    }

    /// The active company holding a chat's current login, switching or not. Its switch is the
    /// chain's business (`companyPolicy`); the boundary keeps the chat among its logins either way.
    @MainActor
    static func company(
        for session: AgentSession,
        companies: ProjectDefaultAccounts.Companies = .live
    ) -> Company? {
        companies.holding(AccountID(provider: session.kind, handle: session.accountHandle))
    }

    /// Whether any company could answer for a checkout's chats: companies are on and one of them
    /// switches. Asked by the checkout's menu and its writer, which cannot name one company.
    @MainActor
    static func companiesMayAnswer(
        companies: ProjectDefaultAccounts.Companies = .live
    ) -> Bool {
        companies.active.contains { $0.switchesOnLimit }
    }

    /// The policy governing a checkout's chats that never answered for themselves.
    @MainActor
    static func answer(
        forProjectID projectID: ProjectID,
        in store: ProjectStore = .shared
    ) -> Answer {
        resolve(
            session: nil,
            project: store.project(withID: projectID)?.limitRecoveryPolicy,
            app: LimitRecoverySettings.policy
        )
    }

    /// What this checkout would follow if it had no answer of its own.
    @MainActor
    static func inherited(beyondProjectID projectID: ProjectID) -> LimitRecoveryPolicy {
        inherited(beyond: .project, project: nil, app: LimitRecoverySettings.policy)
    }
}
