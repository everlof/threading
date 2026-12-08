import Foundation

// MARK: - Companies Page Model

/// What Settings ▸ Companies shows, built from values in memory once per page build: each
/// company's card, the suggestions and the logins in no company.
///
/// Kept apart from the view controller so the page's decisions — which login is the next chat,
/// which projects are a company's and how each got there, what a card counts — can be asserted
/// without building a view.
///
/// **Scaling.** At most 32 logins (discovery's admission cap) and so at most 32 companies, plus
/// the projects: every project is resolved once per build through
/// `ProjectCompanyResolution.resolveAll`, O(projects), and nothing here runs on layout, scrolling
/// or hover.
@MainActor
struct CompaniesPageModel {

    // MARK: - Types

    /// What the model is built from: the stores' values, read once by the caller.
    struct Inputs {
        let isEnabled: Bool
        let companies: [Company]
        /// Every discovered login, the switched-off and removed ones included, so a member that
        /// cannot be used still says why.
        let accounts: [AgentAccount]
        let projects: [Project]
        let reading: @MainActor (AccountID) -> AccountUsageReading
        let now: Date
    }

    /// One login on a company's card, in the company's own order.
    struct Member {
        let accountID: AccountID
        /// The row as drawn: marked **Next chat**, or saying why the login cannot be used.
        let item: AccountUsageFleetItem
        /// What the columns are measured with: the login as if marked, when its agent has more
        /// than one login here, so the table keeps its width when the marker moves.
        let measured: AccountUsageFleetItem
    }

    /// One project of a company, or one that could be added to it.
    struct ProjectEntry: Equatable {
        let projectID: ProjectID
        let name: String
        /// Explicit for the project's own choice; the repository or the default accounts for one
        /// that follows.
        let source: ProjectCompanySource

        var isExplicit: Bool { source == .explicit }
    }

    /// One company's card.
    struct Card {
        let company: Company
        let members: [Member]
        /// Explicit choices first, then the inherited ones, each by name.
        let projects: [ProjectEntry]
        /// Every other project, by name, for **Add Project…**.
        let addableProjects: [ProjectEntry]

        /// The logins marked **Next chat**: one per agent that has two or more logins here.
        var nextChat: [AccountID] {
            members.filter { $0.item.marker == .nextChat }.map(\.accountID)
        }
    }

    // MARK: - Properties

    let isEnabled: Bool
    /// By name, the way Finder orders names.
    let cards: [Card]
    let suggestions: [CompanySuggestion]
    /// The enabled logins in no company, in the order every account list reads.
    let others: [AccountUsageFleetItem]

    /// Every login the page shows a row for.
    var shownAccountIDs: Set<AccountID> {
        Set(cards.flatMap { $0.members.map(\.accountID) } + others.map(\.account.id))
    }

    /// The shown logins that can be read: every enabled one.
    var readableAccounts: [AgentAccount] {
        (cards.flatMap { $0.members.map(\.item.account) } + others.map(\.account)).filter(\.isEnabled)
    }

    /// What the shared columns are measured over: every row on the page, members as if marked.
    var measuredItems: [AccountUsageFleetItem] {
        cards.flatMap { $0.members.map(\.measured) } + others
    }

    // MARK: - Building

    /// Off, the page is the switch alone: nothing is read beyond it.
    static let switchedOff = CompaniesPageModel(isEnabled: false, cards: [], suggestions: [], others: [])

    static func build(_ inputs: Inputs) -> CompaniesPageModel {
        guard inputs.isEnabled else { return switchedOff }
        let byID = Dictionary(inputs.accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let answers = ProjectCompanyResolution.resolveAll(
            inputs.projects,
            companies: inputs.companies,
            isEnabled: true
        )
        let projectEntries = inputs.projects
            .filter { !$0.isTheScratchpad }
            .map { project in
                (project: project, answer: answers[project.id] ?? .undecided)
            }

        let cards = orderedByName(inputs.companies).map { company in
            card(for: company, accounts: byID, projects: projectEntries, inputs: inputs)
        }

        let claimed = Set(inputs.companies.flatMap(\.members))
        let free = inputs.accounts.filter { $0.isEnabled && !$0.isRemoved && !claimed.contains($0.id) }
        let others = AccountUsageFleetView.stablyOrdered(free.map { account in
            AccountUsageFleetItem(
                account: account,
                reading: inputs.reading(account.id),
                isCurrent: false,
                allowsHandoff: false
            )
        })
        let suggestions = CompanySuggestions.suggestions(
            for: free,
            companies: inputs.companies,
            printedName: { listedName($0) }
        )
        return CompaniesPageModel(isEnabled: true, cards: cards, suggestions: suggestions, others: others)
    }

    /// The count line under a company's name: how many logins and how many projects, in a
    /// sentence, saying nothing about a count of none. Nil when both are none, which the card's
    /// own rows already say.
    static func countLine(accounts: Int, projects: Int) -> String? {
        var parts: [String] = []
        if accounts == 1 {
            parts.append(L10n.string("1 account"))
        } else if accounts > 1 {
            parts.append(L10n.format("%lld accounts", Int64(accounts)))
        }
        if projects == 1 {
            parts.append(L10n.string("1 project"))
        } else if projects > 1 {
            parts.append(L10n.format("%lld projects", Int64(projects)))
        }
        return parts.isEmpty ? nil : ListFormatter.localizedString(byJoining: parts)
    }

    /// A suggestion's logins in one sentence: "rinda01, rinda02 and Rinda Ventures".
    static func sentence(for suggestion: CompanySuggestion) -> String {
        ListFormatter.localizedString(byJoining: suggestion.accounts.map { listedName($0) })
    }

    /// The name a login is listed by here: the one its row prints, or its alias when its
    /// appearance hides the name.
    static func listedName(_ account: AgentAccount) -> String {
        let printed = account.presentation(in: .usage).visibleName
        return printed.isEmpty ? account.displayName : printed
    }

    // MARK: - Private Methods

    private static func orderedByName(_ companies: [Company]) -> [Company] {
        companies.sorted { lhs, rhs in
            let order = lhs.name.localizedStandardCompare(rhs.name)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private static func card(
        for company: Company,
        accounts: [AccountID: AgentAccount],
        projects: [(project: Project, answer: ProjectCompanyResolution.Answer)],
        inputs: Inputs
    ) -> Card {
        let candidates = ProjectDefaultAccounts.candidates(
            company.members,
            accounts: accounts,
            reading: { inputs.reading($0) }
        )
        let states = candidates.map { ProjectAccountOrder.state(of: $0, at: inputs.now) }

        // The login new work would start on, per agent, read the way a project's list is: only
        // where the agent has a choice to make here.
        var runtimes: [AgentKind] = []
        for member in company.members where !runtimes.contains(member.provider) {
            runtimes.append(member.provider)
        }
        var nextChat = Set<AccountID>()
        var choosing = Set<AgentKind>()
        for runtime in runtimes {
            let own = candidates.filter { $0.accountID.provider == runtime }
            guard own.count > 1 else { continue }
            choosing.insert(runtime)
            let resolution = ProjectAccountOrder.resolve(own, pick: company.pick ?? .inOrder, at: inputs.now)
            if let chosen = resolution.chosen { nextChat.insert(chosen) }
        }

        let members = company.members.enumerated().map { index, accountID in
            var reason: String?
            if case .unavailable = states[index] {
                reason = ProjectDefaultAccountsPresentation.stateLine(states[index], at: inputs.now)
            }
            let item = AccountUsageFleetItem(
                account: accounts[accountID] ?? undiscovered(accountID),
                reading: inputs.reading(accountID),
                isCurrent: false,
                allowsHandoff: false,
                marker: nextChat.contains(accountID) ? .nextChat : nil,
                unavailableReason: reason
            )
            var measured = item
            if choosing.contains(accountID.provider) { measured.marker = .nextChat }
            return Member(accountID: accountID, item: item, measured: measured)
        }

        var own: [ProjectEntry] = []
        var addable: [ProjectEntry] = []
        for entry in projects {
            let project = ProjectEntry(
                projectID: entry.project.id,
                name: entry.project.name,
                source: entry.answer.source
            )
            if entry.answer.company?.id == company.id {
                own.append(project)
            } else {
                addable.append(project)
            }
        }
        let byName: (ProjectEntry, ProjectEntry) -> Bool = {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        let explicit = own.filter(\.isExplicit).sorted(by: byName)
        let inherited = own.filter { !$0.isExplicit }.sorted(by: byName)
        return Card(
            company: company,
            members: members,
            projects: explicit + inherited,
            addableProjects: addable.sorted(by: byName)
        )
    }

    /// A member discovery no longer finds, under the handle it was added by, as the Default
    /// Accounts editor shows one.
    private static func undiscovered(_ accountID: AccountID) -> AgentAccount {
        AgentAccount(
            provider: accountID.provider,
            handle: accountID.handle,
            configPath: "",
            displayName: accountID.handle.name,
            isEnabled: false,
            presentationNameIsResolved: true
        )
    }
}
