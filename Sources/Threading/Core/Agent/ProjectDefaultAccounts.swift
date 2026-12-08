import Foundation

/// The live side of `ProjectAccountOrder`: a project's list, the logins it names as they are
/// discovered now, their cached readings and the user's own lines.
///
/// **A company stands in for a list the project does not have** (`companies.md` D4). With
/// companies switched on, a project with no Default Accounts of its own reads its company's
/// logins and pick (`ProjectCompanyResolution`), and every answer says which it read
/// (`ProjectAccountListSource`). The project's own list always wins, and with companies off nothing
/// here reads a company at all, so the composer, automations, the iPhone's start, a subagent on
/// another runtime and limit recovery all behave exactly as they did before companies.
///
/// Every input is an in-memory value — discovery is cached, readings are the usage service's
/// cache, and limits are preferences — so a resolution is O(listed logins) and safe to run when a
/// draft opens or is sent. The only work that leaves the process is `warmReadings`, through the
/// usage service's own pacing.
@MainActor
enum ProjectDefaultAccounts {

    // MARK: - Types

    /// The logins a project's new work starts on, how it reads them, and whose they are.
    struct Listing: Equatable {
        /// In the order they are read: the project's own list, or its company's logins.
        let accounts: [AccountID]
        let pick: ProjectAccountPick
        let source: ProjectAccountListSource
    }

    /// The companies an answer may read: the user's, or a test's own. Switched off, the store is
    /// never read, as nothing else reads it then either.
    struct Companies {
        var isEnabled: Bool
        /// Every stored company, asked for only while `isEnabled`.
        var stored: @MainActor () -> [Company]

        /// The user's switch and companies.
        @MainActor static var live: Companies {
            Companies(isEnabled: CompanySettings.isEnabled, stored: { CompanyStore.shared.companies })
        }

        /// The companies consumers act on: none while switched off.
        @MainActor var active: [Company] { isEnabled ? stored() : [] }

        /// The active company holding a login, when that company moves its logins' work on its
        /// own (`Company.switchesOnLimit`). A login is in at most one company.
        @MainActor func switching(holding accountID: AccountID) -> Company? {
            guard let company = active.first(where: { $0.members.contains(accountID) }),
                  company.switchesOnLimit else { return nil }
            return company
        }
    }

    /// A send that moved off the login its draft showed, and why.
    struct Substitution: Equatable {
        let from: AccountID
        let to: AccountID
        /// What the login moved off looked like at the send: always `spent`.
        let fromState: ProjectAccountOrder.State
        /// What the login moved to looked like: `usable` or `unverified`.
        var toState: ProjectAccountOrder.State = .unverified
        /// How the project reads its list, which is why `to` was the one chosen.
        var pick: ProjectAccountPick = .inOrder
        /// Whose logins the move stayed inside: the project's list, or a company's.
        var source: ProjectAccountListSource = .project

        /// Whether `to` won on known room in a pool rather than on its place in the list.
        var choseOnRoom: Bool {
            pick == .mostRoom && toState == .usable
        }

        /// When the login moved off comes back, when known.
        var fromResetsAt: Date? {
            guard case .spent(let until, _) = fromState else { return nil }
            return until
        }

        /// Whether the line it was at was the user's own rather than the provider's.
        var wasOwnLimit: Bool {
            guard case .spent(_, .ownLimit) = fromState else { return false }
            return true
        }
    }

    /// The draft's run choices as they cross to another login of the same runtime: each one is
    /// kept where the new login offers it and dropped to that login's own default where it does
    /// not. Never refused — a send that had already been accepted does not fail on a substitute.
    struct CarriedRunChoice: Equatable {
        let model: String?
        let reasoningEffort: String?
        let fastMode: Bool?
    }

    // MARK: - Public Methods

    /// The logins new work in the project starts on: its own list, else, with companies on, its
    /// company's logins read by the company's pick. Nil when it has neither, or its company holds
    /// no login.
    static func list(
        forProjectID projectID: ProjectID,
        in store: ProjectStore = .shared,
        companies: Companies = .live
    ) -> Listing? {
        guard let project = store.project(withID: projectID) else { return nil }
        if let own = project.defaultAccounts {
            return Listing(
                accounts: own,
                pick: project.defaultAccountsPick ?? .inOrder,
                source: .project
            )
        }
        guard companies.isEnabled,
              let company = ProjectCompanyResolution.answer(
                  forProjectID: projectID,
                  in: store,
                  isEnabled: true,
                  companies: companies.stored()
              ).company,
              !company.members.isEmpty else { return nil }
        return Listing(
            accounts: company.members,
            pick: company.pick ?? .inOrder,
            source: .company(company)
        )
    }

    /// Which of the project's logins of `runtime` a new chat on that runtime starts on: work whose
    /// runtime is already decided, such as a subagent on another agent. Nil when the project's
    /// listing names none of that runtime's logins.
    static func resolve(
        projectID: ProjectID,
        runtime: AgentKind,
        in store: ProjectStore = .shared,
        companies: Companies = .live,
        at now: Date = Date()
    ) -> ProjectAccountOrder.Resolution? {
        guard let listing = list(forProjectID: projectID, in: store, companies: companies) else {
            return nil
        }
        let entries = ProjectAccountOrder.entries(listing.accounts, for: runtime)
        guard !entries.isEmpty else { return nil }
        var resolution = ProjectAccountOrder.resolve(candidates(entries), pick: listing.pick, at: now)
        resolution.source = listing.source
        return resolution
    }

    /// The login a fresh draft opens on, runtime included, or nil when the project has no
    /// listing. `defaultRuntime` is the one the app's own rule chose; see `draftResolution`.
    ///
    /// `accounts` and `reading` stand in for discovery and the usage service, as in `candidates`.
    static func resolveDraft(
        projectID: ProjectID,
        defaultRuntime: AgentKind,
        in store: ProjectStore = .shared,
        companies: Companies = .live,
        accounts: [AccountID: AgentAccount]? = nil,
        reading: (AccountID) -> AccountUsageReading = { AccountUsageService.shared.reading(for: $0) },
        at now: Date = Date()
    ) -> ProjectAccountOrder.Resolution? {
        guard let listing = list(forProjectID: projectID, in: store, companies: companies) else {
            return nil
        }
        return draftResolution(
            listing,
            candidates: candidates(listing.accounts, accounts: accounts, reading: reading),
            defaultRuntime: defaultRuntime,
            at: now
        )
    }

    /// A fresh draft's answer from a listing, on stated candidates for `listing.accounts`.
    ///
    /// The project's own list chooses the runtime by its order, as it always has. A company does
    /// not (`companies.md` D12): the draft keeps `defaultRuntime` and reads only that runtime's
    /// company logins, and moves to another runtime's only when the company lets new work start
    /// on another agent and every available login of `defaultRuntime` is proven spent
    /// (`ProjectAccountOrder.resolve(_:runtime:mayChangeRuntime:pick:at:)`). Nil when a company
    /// holds no login of `defaultRuntime`, so the app's own rule decides.
    static func draftResolution(
        _ listing: Listing,
        candidates: [ProjectAccountOrder.Candidate],
        defaultRuntime: AgentKind,
        at now: Date = Date()
    ) -> ProjectAccountOrder.Resolution? {
        var resolution: ProjectAccountOrder.Resolution?
        switch listing.source {
        case .project:
            resolution = ProjectAccountOrder.resolve(candidates, pick: listing.pick, at: now)
        case .company(let company):
            resolution = ProjectAccountOrder.resolve(
                candidates,
                runtime: defaultRuntime,
                mayChangeRuntime: company.startsOtherAgent,
                pick: listing.pick,
                at: now
            )
        }
        resolution?.source = listing.source
        return resolution
    }

    /// The login a send should move to, when the draft's came from the project's listing and is
    /// now proven out. Same runtime only — see `ProjectAccountOrder.substitute`.
    ///
    /// `model` is the model the draft would launch on; every candidate is metered against it,
    /// since a send keeps its model wherever the substitute offers it.
    static func substitution(
        projectID: ProjectID,
        current: AccountID,
        model: String?,
        in store: ProjectStore = .shared,
        companies: Companies = .live,
        accounts: [AccountID: AgentAccount]? = nil,
        reading: (AccountID) -> AccountUsageReading = { AccountUsageService.shared.reading(for: $0) },
        at now: Date = Date()
    ) -> Substitution? {
        guard let listing = list(forProjectID: projectID, in: store, companies: companies) else {
            return nil
        }
        return substitution(
            current: current,
            model: model,
            within: listing,
            accounts: accounts,
            reading: reading,
            at: now
        )
    }

    /// The app rule's login moved inside its own company (`companies.md` D4): when the company it
    /// belongs to switches accounts and the login is proven out for `model`, another login of
    /// that company and runtime that is not — the next in its order, or the roomiest in a pool.
    /// Nil keeps the login: no company, companies off, switching off, nothing proven, or nowhere
    /// with room. Never another company and never another runtime.
    static func companySubstitution(
        current: AccountID,
        model: String?,
        companies: Companies = .live,
        accounts: [AccountID: AgentAccount]? = nil,
        reading: (AccountID) -> AccountUsageReading = { AccountUsageService.shared.reading(for: $0) },
        at now: Date = Date()
    ) -> Substitution? {
        guard let company = companies.switching(holding: current) else { return nil }
        return substitution(
            current: current,
            model: model,
            within: Listing(
                accounts: company.members,
                pick: company.pick ?? .inOrder,
                source: .company(company)
            ),
            accounts: accounts,
            reading: reading,
            at: now
        )
    }

    /// Which of the draft's run choices `account` can honour. See `CarriedRunChoice`.
    static func carriedRunChoice(
        model: String?,
        reasoningEffort: String?,
        fastMode: Bool?,
        to account: AgentAccount
    ) -> CarriedRunChoice {
        let kept = AgentRunChoice(
            model: model,
            reasoningEffort: reasoningEffort,
            fastMode: fastMode
        ).honoured(kind: account.provider, account: account)
        return CarriedRunChoice(
            model: kept.model,
            reasoningEffort: kept.reasoningEffort,
            fastMode: kept.fastMode
        )
    }

    /// Whether a login is one this Mac has discovered, switched off or not. A list may only ever
    /// name those.
    static func isDiscovered(_ accountID: AccountID) -> Bool {
        guard accountID.provider.supportsAccounts else { return false }
        return AgentAccountDiscovery.allAccounts(for: accountID.provider)
            .contains { $0.handle == accountID.handle }
    }

    /// Asks for fresh readings of every enabled login of the project's listing, so the decision
    /// at the send is made on the newest numbers pacing allows. Never waited on.
    static func warmReadings(
        forProjectID projectID: ProjectID,
        in store: ProjectStore = .shared,
        companies: Companies = .live
    ) {
        guard let listing = list(forProjectID: projectID, in: store, companies: companies) else {
            return
        }
        for account in discovered(listing.accounts).values where account.isEnabled {
            AccountUsageService.shared.refresh(account, force: true)
        }
    }

    /// Asks for fresh readings of the logins a send that `companySubstitution` chose may still
    /// move to: the switching company's enabled logins of that runtime. Never waited on.
    static func warmCompanyReadings(
        around accountID: AccountID,
        companies: Companies = .live
    ) {
        guard let company = companies.switching(holding: accountID) else { return }
        let sameRuntime = ProjectAccountOrder.entries(company.members, for: accountID.provider)
        for account in discovered(sameRuntime).values where account.isEnabled {
            AccountUsageService.shared.refresh(account, force: true)
        }
    }

    /// The model a chat on `account` would run if nothing in the draft pinned one: what this
    /// login last started on, else its own configured default.
    static func defaultModel(for account: AgentAccount?) -> String? {
        guard let account else { return nil }
        if let remembered = AccountPreferencesStore.shared.newSessionRunChoice(for: account.id)?.model {
            return remembered
        }
        return AgentModels.defaultModel(for: account.provider, account: account)
    }

    /// The live facts for each listed login, in list order.
    ///
    /// `accounts` stands in for discovery when the caller already holds the logins — an editor
    /// listing them, a test stating them. `reading` stands in for the usage service's cache when
    /// the caller reads the same readings through its own seam, so its rows and its choice agree.
    static func candidates(
        _ list: [AccountID],
        accounts known: [AccountID: AgentAccount]? = nil,
        model: (AgentAccount?) -> String? = { defaultModel(for: $0) },
        reading: (AccountID) -> AccountUsageReading = { AccountUsageService.shared.reading(for: $0) }
    ) -> [ProjectAccountOrder.Candidate] {
        let accounts = known ?? discovered(list)
        return list.map { accountID in
            let account = accounts[accountID]
            let presence: ProjectAccountOrder.Presence
            if let account {
                presence = account.isRemoved ? .removed : account.isEnabled ? .enabled : .disabled
            } else {
                presence = .missing
            }
            return ProjectAccountOrder.Candidate(
                accountID: accountID,
                presence: presence,
                reading: reading(accountID),
                limits: CustomLimitSettings.shared.rules(for: accountID),
                model: model(account)
            )
        }
    }

    // MARK: - Private Methods

    /// The move a send makes inside `listing`, off a `current` login proven out, onto another of
    /// its runtime: the rule `substitution` and `companySubstitution` share.
    private static func substitution(
        current: AccountID,
        model: String?,
        within listing: Listing,
        accounts: [AccountID: AgentAccount]?,
        reading: (AccountID) -> AccountUsageReading,
        at now: Date
    ) -> Substitution? {
        let sameRuntime = ProjectAccountOrder.entries(listing.accounts, for: current.provider)
        guard !sameRuntime.isEmpty else { return nil }

        let metered: (AgentAccount?) -> String? = { _ in model }
        guard let currentCandidate = candidates(
            [current],
            accounts: accounts,
            model: metered,
            reading: reading
        ).first else { return nil }
        let fromState = ProjectAccountOrder.state(of: currentCandidate, at: now)
        guard let replacement = ProjectAccountOrder.substitute(
            for: currentCandidate,
            among: candidates(sameRuntime, accounts: accounts, model: metered, reading: reading),
            pick: listing.pick,
            at: now
        ) else { return nil }
        return Substitution(
            from: current,
            to: replacement.accountID,
            fromState: fromState,
            toState: replacement.state,
            pick: listing.pick,
            source: listing.source
        )
    }

    /// The discovered logins a list names, switched off or removed or not, read once per runtime.
    private static func discovered(_ list: [AccountID]) -> [AccountID: AgentAccount] {
        var result: [AccountID: AgentAccount] = [:]
        var runtimes: [AgentKind] = []
        for accountID in list where !runtimes.contains(accountID.provider) {
            runtimes.append(accountID.provider)
        }
        for runtime in runtimes where runtime.supportsAccounts {
            for account in AgentAccountDiscovery.everyAccount(for: runtime) {
                result[account.id] = account
            }
        }
        return result
    }
}
