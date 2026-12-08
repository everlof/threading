import Foundation

/// The numbers behind a project's ordered logins.
enum ProjectAccountDefaults {

    /// Where a listed login counts as out of usage, as a share of its effective bound.
    ///
    /// The same point at which the toolbar turns critical, rather than the provider's 100%:
    /// starting a chat on a login at 97% buys one turn, and the chat then has to be moved.
    static let spentFraction = UsageDefaults.criticalFraction

    /// A list may name at most as many logins as discovery admits.
    static let maximumEntries = 32
}

/// How a project reads its list of logins: which of those that can start a chat wins.
///
/// Both read the same list, the same line and the same unknowns; they differ only in what the
/// list is *for*. In order spends one login before touching the next — "my work login, then the
/// spare". Most room treats the list as a pool and spreads new chats across it.
enum ProjectAccountPick: String, CaseIterable, Sendable {
    /// The first listed login that is not out of usage.
    case inOrder = "in-order"
    /// The listed login with the most room: the one whose tightest window is furthest behind its
    /// own burn, the measure `LimitEscapeRanking` ranks a move by.
    case mostRoom = "most-room"
}

/// Whose logins a project's new work reads: the project's own Default Accounts, or, when it lists
/// none and companies are on, its company's (`companies.md` D4).
///
/// Carried by every answer built from them (`ProjectAccountOrder.Resolution`,
/// `ProjectDefaultAccounts.Substitution`), so a receipt or a tooltip can say "Sonda's accounts"
/// instead of "this project's default accounts". Where a refused conversation may *move* is not
/// this list's question: `LimitRecoveryBoundary` reads the company of the chat's login.
enum ProjectAccountListSource: Equatable, Sendable {
    /// The project's own list.
    case project
    /// A company's logins and pick: the project's company standing in for a list the project does
    /// not have, or the company of the login a draft would have started on.
    case company(Company)

    /// The word a journal record keeps for it: which kind of list, never the company's name.
    var recordValue: String {
        switch self {
        case .project: return "project"
        case .company: return "company"
        }
    }
}

enum ProjectAccountList {
    /// The stored form of a list: de-duplicated in order, capped, and nil rather than empty.
    static func normalized(_ accounts: [AccountID]?) -> [AccountID]? {
        guard let accounts else { return nil }
        var seen = Set<AccountID>()
        var result: [AccountID] = []
        for account in accounts where seen.insert(account).inserted {
            result.append(account)
            if result.count == ProjectAccountDefaults.maximumEntries { break }
        }
        return result.isEmpty ? nil : result
    }

    /// The stored form of a pick: nil for in order, so a list written before the choice existed
    /// and one set back to in order are the same stored answer.
    static func normalized(_ pick: ProjectAccountPick?) -> ProjectAccountPick? {
        pick == .inOrder ? nil : pick
    }
}
