import Foundation

/// What a spawned child launches with once the manager's plan has left choices out.
///
/// A choice is inherited from the manager only when the child runs the **same runtime**. A model
/// identifier, an effort level and a fast-mode switch each belong to one provider's vocabulary:
/// a Claude manager's `claude-opus-…` handed to a Codex child became `--model claude-opus-…` on
/// the Codex launch line, because the launcher passes a stored model through unchanged. The
/// account is the same story — a Claude login's name does not name a Codex login. Permission mode
/// is the one shared vocabulary (`AgentPermissionMode`), and it is also the ceiling admission
/// checks, so it is carried wherever the child's runtime has modes at all.
///
/// **A child starts inside its parent's company** (`companies.md` D5), when the caller hands in
/// the company of the parent's login (`ParentCompany`) and the plan names no login:
///
/// - On the parent's runtime, a company that switches accounts chooses: its pick among its logins
///   of that runtime, metered on the child's model, instead of the parent's login, which may be
///   the very login that is spent. Unknown keeps its place; with everything spent, the one back
///   soonest, as a project's list reads.
/// - On another runtime the plan named, the company's login of that runtime, when it holds one.
///   The owner's card still decides that one, because the provider changes.
/// - With the company's *Start new work on another agent* on, a child that named no runtime moves
///   to another runtime's company login once every login of its own is proven spent for its model
///   (D12), and its model, effort and speed cross the way a send's do (dropped to that login's
///   defaults where it offers none of them). A plan that names its runtime, its login, or a
///   terminal surface keeps the parent's agent.
///
/// Pure, so the rule can be read and tested without a store, a usage service or a window: the
/// company's answer on live readings is injected the way the other runtime's default login is.
struct SpawnChildChoices: Equatable {

    // MARK: - Types

    /// Which login the child starts on, before usage admission.
    enum AccountRequest: Equatable {
        /// A login id, handle or display name, or `best`, resolved against fresh readings.
        case named(String)
        /// A runtime without account routing: it has one login, and nothing to meter.
        case standard
    }

    /// Why the child is on its login when the parent's company chose it.
    enum CompanyChoice: Equatable {
        /// The company's pick of the parent's own runtime, instead of the parent's login. The
        /// company's switch is the owner's consent to use its logins, so no card asks.
        case sameAgent
        /// Every login of the parent's runtime in the company was proven spent, and the company
        /// lets new work start on another agent: that agent's pick. Consent too, so no card.
        case otherAgent
        /// The plan named another runtime and no login: the company's login of that runtime,
        /// which the owner's card still decides, because the provider changes.
        case namedAgent
    }

    /// The parent's company as the choices read it. The resolver decides when to ask; the caller
    /// answers from live readings, with the parent's blocked logins left out.
    struct ParentCompany {
        let company: Company
        /// The company's resolution among its logins of `runtime` for a child metered on `model`
        /// (each login's own default when nil), reading another runtime's logins only when
        /// `mayChangeRuntime` and every one of `runtime`'s is proven spent
        /// (`ProjectAccountOrder.resolve(_:runtime:mayChangeRuntime:pick:at:)`). Nil when it
        /// holds no login of `runtime`.
        let resolve: @MainActor (
            _ runtime: AgentKind,
            _ model: String?,
            _ mayChangeRuntime: Bool
        ) -> ProjectAccountOrder.Resolution?
        /// The child's run choices as they cross to another agent's login: each kept where that
        /// login offers it and dropped to its default where not
        /// (`ProjectDefaultAccounts.carriedRunChoice`).
        let carry: @MainActor (_ choice: AgentRunChoice, _ login: AccountID) -> AgentRunChoice
    }

    // MARK: - Properties

    let kind: AgentKind
    let account: AccountRequest
    let model: String?
    let reasoningEffort: String?
    let fastMode: Bool?
    let usesNativeUI: Bool
    let permissionMode: AgentPermissionMode?
    /// Set only when the parent's company chose a login other than the one the child would have
    /// had without it.
    var companyChoice: CompanyChoice? = nil

    // MARK: - Public Methods

    /// Resolves the child's choices, or the words refusing a plan the runtime cannot honour.
    ///
    /// `defaultAccountName` answers for a child on another runtime that names no account and that
    /// the parent's company has no login for; it is asked only then, since its answer reads the
    /// project's login order and discovery. `company` is the company of the parent's login, nil
    /// when it is in none, companies are off, or the caller does not let a company choose.
    @MainActor
    static func resolve(
        plan: SpawnSessionPlanArguments?,
        manager: AgentSession,
        defaultAccountName: (AgentKind) -> String,
        company: ParentCompany? = nil
    ) -> Result<SpawnChildChoices, SupervisionActionFailure> {
        let requestedKind = plan?.kind ?? manager.kind
        let sameRuntime = requestedKind == manager.kind
        let inherited = AgentRunChoice(
            model: plan?.model ?? (sameRuntime ? manager.model : nil),
            reasoningEffort: plan?.reasoningEffort ?? (sameRuntime ? manager.reasoningEffort : nil),
            fastMode: plan?.fastMode ?? (sameRuntime ? manager.fastMode : nil)
        )

        var kind = requestedKind
        var choice = inherited
        var companyChoice: CompanyChoice?
        let account: AccountRequest
        if kind.supportsAccounts {
            if let named = plan?.account {
                account = .named(named)
            } else if let company, let decided = companyLogin(
                plan: plan,
                manager: manager,
                kind: kind,
                model: inherited.model,
                company: company
            ) {
                // The id rather than the handle's name: it cannot match another login's name.
                account = .named(decided.login.rawValue)
                companyChoice = decided.choice
                if decided.login.provider != kind {
                    kind = decided.login.provider
                    choice = company.carry(inherited, decided.login)
                }
            } else {
                account = .named(sameRuntime ? manager.accountHandle.name : defaultAccountName(kind))
            }
        } else if plan?.account == nil {
            account = .standard
        } else {
            return .failure(.init(
                "\(kind.displayName) has no separate logins in Threading; omit account."
            ))
        }

        let usesNativeUI = plan?.usesNativeUI ?? kind.supportsNativeUI
        if usesNativeUI, !kind.supportsNativeUI {
            return .failure(.init(
                "\(kind.displayName) has no native chat in Threading; set uses_native_ui to false."
            ))
        }
        if !usesNativeUI, !kind.supports(.terminalUI) {
            return .failure(.init(
                "\(kind.displayName) runs only in Threading's native chat; omit uses_native_ui."
            ))
        }

        return .success(SpawnChildChoices(
            kind: kind,
            account: account,
            model: choice.model,
            reasoningEffort: choice.reasoningEffort,
            fastMode: choice.fastMode,
            usesNativeUI: usesNativeUI,
            permissionMode: kind.supportsPermissionModes
                ? (plan?.permissionMode ?? manager.permissionMode)
                : nil,
            companyChoice: companyChoice
        ))
    }

    // MARK: - Private Methods

    /// The login the parent's company chooses for a child whose plan named none, and why; nil
    /// when the company chooses nothing and the child keeps the default it had before companies.
    @MainActor
    private static func companyLogin(
        plan: SpawnSessionPlanArguments?,
        manager: AgentSession,
        kind: AgentKind,
        model: String?,
        company: ParentCompany
    ) -> (login: AccountID, choice: CompanyChoice)? {
        guard kind == manager.kind else {
            guard let chosen = company.resolve(kind, plan?.model, false)?.chosen else { return nil }
            return (chosen, .namedAgent)
        }
        // On the parent's own runtime only a company that switches accounts chooses at all.
        guard company.company.switchesOnLimit else { return nil }
        // A plan that names its runtime keeps it, and so does one that asks for a terminal: an
        // agent whose terminal cannot hand back its reply could not take the work.
        let mayChangeRuntime = company.company.startsOtherAgent
            && plan?.kind == nil
            && plan?.usesNativeUI != false
        guard let chosen = company.resolve(kind, model, mayChangeRuntime)?.chosen else { return nil }
        if chosen.provider != kind { return (chosen, .otherAgent) }
        guard chosen != AccountID(provider: manager.kind, handle: manager.accountHandle) else {
            return nil
        }
        return (chosen, .sameAgent)
    }
}
