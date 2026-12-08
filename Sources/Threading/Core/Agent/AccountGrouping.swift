import Foundation

// MARK: - Account Section

/// One heading's worth of logins in an account list.
struct AccountSection: Equatable, Sendable {
    /// The company these logins belong to, or nil for the logins in none: the section a list
    /// heads "Other accounts", and the only section while companies are switched off.
    let company: Company?

    /// In the order every account list reads: `AccountGrouping.ordered`.
    let accounts: [AgentAccount]
}

// MARK: - Account Grouping

/// The one rule that turns logins into the sections an account list shows, so no surface
/// groups by a rule of its own.
///
/// Companies by name, the way Finder orders names; inside each, logins by the name each prints,
/// in the order every list already reads, providers mixed (the mark beside a name says which
/// runtime it is, so the runtime never becomes a second heading); the logins in no company last,
/// in one section whose company is nil; an empty section left out. With companies switched off
/// the answer is a single section in today's order, which is exactly the list every surface shows
/// now.
///
/// Pure and O(logins) over values in memory, so it can run whenever a list is built; nothing
/// calls it from layout, scrolling or a usage tick.
enum AccountGrouping {

    // MARK: - Sections

    /// Groups `accounts` by the companies that hold them. Membership is read from `companies`
    /// (a login stays with the first company that lists it), not from `AgentAccount.companyID`,
    /// so a login a list builds by hand, such as one discovery no longer finds, still lands in its
    /// company.
    ///
    /// `printedName` is the name the surface prints for a login, asked once per login.
    static func sections(
        for accounts: [AgentAccount],
        companies: [Company],
        isEnabled: Bool,
        printedName: (AgentAccount) -> String = { $0.displayName }
    ) -> [AccountSection] {
        let inOrder = ordered(accounts, account: { $0 }, printedName: printedName)
        guard isEnabled, !companies.isEmpty else {
            return inOrder.isEmpty ? [] : [AccountSection(company: nil, accounts: inOrder)]
        }

        var holder: [AccountID: Int] = [:]
        for (index, company) in companies.enumerated() {
            for member in company.members where holder[member] == nil {
                holder[member] = index
            }
        }

        // Distributed from the one ordered list, so each section keeps its order without a
        // second sort.
        var held = [[AgentAccount]](repeating: [], count: companies.count)
        var others: [AgentAccount] = []
        for account in inOrder {
            if let index = holder[account.id] {
                held[index].append(account)
            } else {
                others.append(account)
            }
        }

        let companyOrder = companies.indices.sorted { lhs, rhs in
            let nameOrder = companies[lhs].name.localizedStandardCompare(companies[rhs].name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return companies[lhs].id.uuidString < companies[rhs].id.uuidString
        }
        var sections = companyOrder.compactMap { index -> AccountSection? in
            held[index].isEmpty ? nil : AccountSection(company: companies[index], accounts: held[index])
        }
        if !others.isEmpty {
            sections.append(AccountSection(company: nil, accounts: others))
        }
        return sections
    }

    /// The sections a list shows now: by the user's companies while they are switched on, one
    /// section while they are off. Reads the switch before the store, as every consumer does.
    @MainActor
    static func sections(
        for accounts: [AgentAccount],
        printedName: (AgentAccount) -> String
    ) -> [AccountSection] {
        let isEnabled = CompanySettings.isEnabled
        return sections(
            for: accounts,
            companies: CompanyStore.active(isEnabled: isEnabled),
            isEnabled: isEnabled,
            printedName: printedName
        )
    }

    // MARK: - The Order Every List Reads In

    /// By the name each row prints, the way Finder orders files: case set aside and digits
    /// counted as numbers.
    ///
    /// A numbered family then runs in sequence (`work01`, `work02`, `work10`) and stays in one
    /// piece. Nothing else is allowed to break it: the chat's own login is marked where it stands
    /// rather than lifted to the top, and providers are not separated, because the mark beside
    /// each name already says which one it is and no heading explained the second alphabet that
    /// started halfway down. Provider and identity only settle logins that print the same name. A
    /// login whose appearance hides its name still has a place among the rest, by its alias.
    ///
    /// `printedName` is asked once per element rather than once per comparison: the name a row
    /// prints resolves through the login's appearance.
    static func ordered<Element>(
        _ elements: [Element],
        account: (Element) -> AgentAccount,
        printedName: (Element) -> String
    ) -> [Element] {
        elements
            .map { element -> (element: Element, account: AgentAccount, name: String) in
                let login = account(element)
                let name = printedName(element)
                return (element, login, name.isEmpty ? login.displayName : name)
            }
            .sorted { precedes($0.account, printedAs: $0.name, $1.account, printedAs: $1.name) }
            .map(\.element)
    }

    /// Whether `lhs`, printed as `lhsName`, is listed before `rhs`, printed as `rhsName`.
    static func precedes(
        _ lhs: AgentAccount,
        printedAs lhsName: String,
        _ rhs: AgentAccount,
        printedAs rhsName: String
    ) -> Bool {
        let nameOrder = lhsName.localizedStandardCompare(rhsName)
        if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
        let providerOrder = lhs.provider.displayName
            .localizedStandardCompare(rhs.provider.displayName)
        if providerOrder != .orderedSame { return providerOrder == .orderedAscending }
        return lhs.id.rawValue < rhs.id.rawValue
    }
}
