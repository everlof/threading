import Foundation

// MARK: - Company

/// A named, ordered group of logins that share a payer and a data boundary: Sonda's logins,
/// Rinda's, whoever pays for the work and owns what it reads.
///
/// Configuration, stored once in `CompanyStore` and read only while companies are switched on
/// (`CompanySettings.isEnabled`). Off, nothing anywhere consults one, though every company is
/// kept. See "Companies" in `accounts.md`.
struct Company: Identifiable, Equatable, Sendable {

    // MARK: - Properties

    let id: CompanyID

    /// What every list heads the company's logins with. Trimmed and never empty once stored.
    var name: String

    /// The company's logins in the user's order, of any provider. A login is in at most one
    /// company, which `CompanyStore` keeps true on every write.
    ///
    /// A login switched off or removed from Threading keeps its place here, as it does in a
    /// project's Default Accounts list: switching it back on, or putting it back, restores the
    /// company exactly. The order is what `pick` reads when the company stands in for a project's
    /// list; lists *show* the logins by name, as every account list does.
    var members: [AccountID]

    /// How `members` is read when the company chooses a login for new work: nil is in order,
    /// stored the way `Project.defaultAccountsPick` stores it, so the two answers read alike.
    var pick: ProjectAccountPick?

    /// Whether a chat on one of these logins moves to another of them, same agent, when its own
    /// runs out. On for a new company, because that is what one is made for.
    var switchesOnLimit: Bool

    /// Whether new work that named no agent may start on another agent's login of this company
    /// once every login of the default agent is spent. Never a running chat; off by default.
    var startsOtherAgent: Bool

    // MARK: - Initialization

    init(
        id: CompanyID = CompanyID(),
        name: String,
        members: [AccountID] = [],
        pick: ProjectAccountPick? = nil,
        switchesOnLimit: Bool = CompanyDefaults.switchesOnLimit,
        startsOtherAgent: Bool = CompanyDefaults.startsOtherAgent
    ) {
        self.id = id
        self.name = name
        self.members = members
        self.pick = pick
        self.switchesOnLimit = switchesOnLimit
        self.startsOtherAgent = startsOtherAgent
    }
}

// MARK: - Codable

extension Company: Codable {

    private enum CodingKeys: String, CodingKey {
        case id, name, members, pick, switchesOnLimit, startsOtherAgent
    }

    /// Forward and backward compatible: an absent field takes the default a new company gets, an
    /// unknown key is ignored, and an unreadable value costs that value rather than the company.
    ///
    /// Only the identity and the name are required, because a company without either is not one
    /// anybody could have meant; everything after them is a setting with an answer of its own.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(CompanyID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        // Leniently and entry by entry, for the reason `Project.defaultAccounts` states: a login
        // of a runtime this build has never heard of costs that entry, never the company.
        let storedMembers = (try? container.decodeIfPresent([String].self, forKey: .members)) ?? nil
        members = storedMembers?.compactMap(AccountID.init(rawValue:)) ?? []
        // An unknown pick reads as the order the logins were written in, as a project's does.
        pick = ProjectAccountList.normalized(
            (try? container.decodeIfPresent(String.self, forKey: .pick))
                .flatMap { $0 }
                .flatMap(ProjectAccountPick.init(rawValue:))
        )
        switchesOnLimit = (try? container.decodeIfPresent(Bool.self, forKey: .switchesOnLimit))
            .flatMap { $0 }
            ?? CompanyDefaults.switchesOnLimit
        startsOtherAgent = (try? container.decodeIfPresent(Bool.self, forKey: .startsOtherAgent))
            .flatMap { $0 }
            ?? CompanyDefaults.startsOtherAgent
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(members, forKey: .members)
        try container.encodeIfPresent(pick?.rawValue, forKey: .pick)
        try container.encode(switchesOnLimit, forKey: .switchesOnLimit)
        try container.encode(startsOtherAgent, forKey: .startsOtherAgent)
    }
}

// MARK: - Defaults

/// The numbers behind companies.
enum CompanyDefaults {

    /// A new company switches a chat to another of its logins when one runs out.
    static let switchesOnLimit = true

    /// A new company never chooses another agent for work on the user's behalf.
    static let startsOtherAgent = false

    /// A company may hold at most as many logins as discovery admits, the bound a project's
    /// Default Accounts list has for the same reason.
    static let maximumMembers = ProjectAccountDefaults.maximumEntries

    /// Companies are bounded by logins: a login is in at most one, so more companies than
    /// discovery admits logins could only be empty ones.
    static let maximumCompanies = ProjectAccountDefaults.maximumEntries

    /// Long enough for any payer's name; short enough that a pasted paragraph cannot become a
    /// heading in every account list.
    static let maximumNameLength = 80
}
