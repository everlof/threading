import Foundation

// MARK: - Source

/// Which fact decided a project's company.
///
/// Named rather than inferred from whether `Project.company` is nil, because the project menu
/// has to tell *chose it* from *followed something* ("Automatic · Sonda"), the distinction
/// `LimitRecoveryScope` draws for the same reason.
enum ProjectCompanySource: Equatable, Sendable {
    /// The project's own choice: a company, or explicitly none.
    case explicit
    /// Another checkout of the same repository, by what that checkout answers for itself.
    case repository
    /// The company that holds the logins of the project's own Default Accounts list.
    case defaultAccounts
    /// Nothing decided: the project belongs to no company.
    case none
}

// MARK: - Project Company Resolution

/// Which company a project's work belongs to, and which fact said so.
///
/// Narrowest first, and never guessed from history (a recent chat's login is deliberately not a
/// source: work is routinely run on another payer's login):
///
/// 1. **The project's own choice**, a company or explicitly none. A chosen company that no longer
///    exists resolves to none rather than falling through: the project said whose its work is,
///    and handing it to whatever it would otherwise inherit would be a guess.
/// 2. **Another checkout of the same repository** (`Project.lastKnownRepositoryIdentity`), for
///    the worktree projects that carry nothing of their own. Only what a checkout answers *for
///    itself* (its own choice, or its Default Accounts' company) is inherited, never what it
///    inherited, so answers do not chain. When those answers differ, the checkout that is the
///    repository's main working tree wins; when none of them is, the repository decides nothing.
/// 3. **The company holding the project's own Default Accounts**: when every listed login that is
///    in a company is in the same one, and at least one is. Logins in no company do not object.
/// 4. Otherwise **none**.
///
/// Companies switched off always resolve to none, without reading the store.
///
/// Stored identity only: no git process and no filesystem access, so the answer is the same
/// whether or not anything has warmed a git memo. Whether a checkout is the main working tree
/// comes from the stored repository identity and folder (`GitInfo.isMainWorkingTree(folderPath:
/// repositoryIdentity:)`), not from reading `.git`.
///
/// The chain is pure and separate from the stores, shaped like `LimitRecoveryResolution`: the
/// `@MainActor` conveniences below are the only part that knows where the records live.
/// O(projects) per call, over values in memory, run when a menu opens or a draft resolves.
enum ProjectCompanyResolution {

    /// A resolved company, nil for none, and the fact that decided it.
    struct Answer: Equatable, Sendable {
        let company: Company?
        let source: ProjectCompanySource

        /// No company, because nothing decided one.
        static let undecided = Answer(company: nil, source: .none)
    }

    // MARK: - The Chain

    /// Resolves `project` narrowest-first among `projects`, every project the store holds (the
    /// project itself may be among them; it is never its own sibling).
    static func resolve(
        _ project: Project,
        among projects: [Project],
        companies: [Company],
        isEnabled: Bool
    ) -> Answer {
        guard isEnabled else { return .undecided }
        let directory = Directory(companies)

        if let choice = project.company {
            return Answer(company: directory.company(chosenBy: choice), source: .explicit)
        }
        if let inherited = repositoryAnswer(for: project, among: projects, in: directory) {
            return inherited
        }
        if let listed = defaultAccountsCompany(of: project, in: directory) {
            return Answer(company: listed, source: .defaultAccounts)
        }
        return .undecided
    }

    /// Every project's answer at once, each exactly what `resolve` gives it, for a surface that
    /// shows all of them (Settings ▸ Companies lists each company's projects).
    ///
    /// `resolve` walks every project for one answer, so asking it once per project would be
    /// quadratic. This reads each checkout's own answer once and indexes the answers by recorded
    /// repository identity, so a project consults only the checkouts of its own repository:
    /// O(projects), plus the size of each repository's group for the checkouts in it.
    static func resolveAll(
        _ projects: [Project],
        companies: [Company],
        isEnabled: Bool
    ) -> [ProjectID: Answer] {
        guard isEnabled else {
            return Dictionary(projects.map { ($0.id, Answer.undecided) }, uniquingKeysWith: { first, _ in first })
        }
        let directory = Directory(companies)

        // What each checkout answers for itself, grouped by repository in store order, the order
        // `repositoryAnswer` reads them in.
        var ownByRepository: [String: [(checkout: Project, answer: Answer)]] = [:]
        for project in projects {
            guard let identity = project.lastKnownRepositoryIdentity,
                  let own = ownAnswer(of: project, in: directory) else { continue }
            ownByRepository[identity, default: []].append((project, own))
        }

        var answers: [ProjectID: Answer] = [:]
        for project in projects where answers[project.id] == nil {
            if let choice = project.company {
                answers[project.id] = Answer(company: directory.company(chosenBy: choice), source: .explicit)
                continue
            }
            let siblings = project.lastKnownRepositoryIdentity
                .flatMap { ownByRepository[$0] }?
                .filter { $0.checkout.id != project.id } ?? []
            if let inherited = repositoryAnswer(from: siblings) {
                answers[project.id] = inherited
            } else if let listed = defaultAccountsCompany(of: project, in: directory) {
                answers[project.id] = Answer(company: listed, source: .defaultAccounts)
            } else {
                answers[project.id] = .undecided
            }
        }
        return answers
    }

    // MARK: - Reading The Records

    // The store is a parameter rather than `ProjectStore.shared` reached for inside, for the
    // reason `LimitRecoveryResolution` gives: a surface built against a store of its own must be
    // answered from that store. The switch is read before the company store, so an app with
    // companies off never loads them.

    /// The company a project's work belongs to, with the fact that decided it.
    @MainActor
    static func answer(
        forProjectID projectID: ProjectID,
        in store: ProjectStore = .shared,
        isEnabled: Bool = CompanySettings.isEnabled,
        companies: @autoclosure () -> [Company] = CompanyStore.shared.companies
    ) -> Answer {
        guard isEnabled, let project = store.project(withID: projectID) else { return .undecided }
        return resolve(project, among: store.projects, companies: companies(), isEnabled: true)
    }

    /// What a project would follow if it had no choice of its own: the answer the menu names
    /// beside Automatic, and the value a writer compares against before storing a choice.
    ///
    /// Expressed as resolution with the choice removed rather than as a second rule, so the label
    /// and the writer cannot drift apart, as `LimitRecoveryResolution.inherited` is.
    @MainActor
    static func automaticAnswer(
        forProjectID projectID: ProjectID,
        in store: ProjectStore = .shared,
        isEnabled: Bool = CompanySettings.isEnabled,
        companies: @autoclosure () -> [Company] = CompanyStore.shared.companies
    ) -> Answer {
        guard isEnabled, var project = store.project(withID: projectID) else { return .undecided }
        project.company = nil
        return resolve(project, among: store.projects, companies: companies(), isEnabled: true)
    }

    // MARK: - Private Methods

    /// What another checkout of the same repository passes on, or nil when the repository
    /// decides nothing for this project. An answer of no company is passed on as one.
    private static func repositoryAnswer(
        for project: Project,
        among projects: [Project],
        in directory: Directory
    ) -> Answer? {
        guard let identity = project.lastKnownRepositoryIdentity else { return nil }
        var answers: [(checkout: Project, answer: Answer)] = []
        for checkout in projects
        where checkout.id != project.id && checkout.lastKnownRepositoryIdentity == identity {
            guard let own = ownAnswer(of: checkout, in: directory) else { continue }
            answers.append((checkout, own))
        }
        return repositoryAnswer(from: answers)
    }

    /// What the other checkouts of one repository pass on, from their own answers in store
    /// order: their company when they agree, the main working tree's when they do not, and
    /// nothing when they do not and none of them is the main working tree. The one rule
    /// `resolve` and `resolveAll` share.
    private static func repositoryAnswer(from answers: [(checkout: Project, answer: Answer)]) -> Answer? {
        guard let first = answers.first else { return nil }
        if answers.allSatisfy({ $0.answer.company?.id == first.answer.company?.id }) {
            return Answer(company: first.answer.company, source: .repository)
        }
        guard let main = answers.first(where: {
            GitInfo.isMainWorkingTree(
                folderPath: $0.checkout.folderPath,
                repositoryIdentity: $0.checkout.lastKnownRepositoryIdentity
            )
        }) else { return nil }
        return Answer(company: main.answer.company, source: .repository)
    }

    /// What a checkout answers for itself, the only answer another checkout may inherit: its
    /// own choice, else the company its Default Accounts name. Nil when it answers nothing.
    private static func ownAnswer(of project: Project, in directory: Directory) -> Answer? {
        if let choice = project.company {
            return Answer(company: directory.company(chosenBy: choice), source: .explicit)
        }
        if let listed = defaultAccountsCompany(of: project, in: directory) {
            return Answer(company: listed, source: .defaultAccounts)
        }
        return nil
    }

    /// The one company every company-held login of the project's own list is in, when there is
    /// exactly one.
    private static func defaultAccountsCompany(of project: Project, in directory: Directory) -> Company? {
        guard let listed = project.defaultAccounts else { return nil }
        var holder: CompanyID?
        for account in listed {
            guard let company = directory.companyID(for: account) else { continue }
            if let holder, holder != company { return nil }
            holder = company
        }
        return holder.flatMap(directory.company(withID:))
    }

    /// The lookups the chain asks, built once per resolution from the companies it was handed.
    private struct Directory {
        private let byID: [CompanyID: Company]
        private let holderByAccount: [AccountID: CompanyID]

        init(_ companies: [Company]) {
            var byID: [CompanyID: Company] = [:]
            var holders: [AccountID: CompanyID] = [:]
            for company in companies where byID[company.id] == nil {
                byID[company.id] = company
                for member in company.members where holders[member] == nil {
                    holders[member] = company.id
                }
            }
            self.byID = byID
            self.holderByAccount = holders
        }

        func company(withID id: CompanyID) -> Company? { byID[id] }

        func companyID(for account: AccountID) -> CompanyID? { holderByAccount[account] }

        /// A choice's company: nil for no company, and nil for a company deleted since.
        func company(chosenBy choice: ProjectCompanyChoice) -> Company? {
            switch choice {
            case .company(let id): return byID[id]
            case .noCompany: return nil
            }
        }
    }
}
