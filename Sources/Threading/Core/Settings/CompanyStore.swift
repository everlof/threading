import Foundation

// MARK: - Events

/// Posted after any change to the stored companies or to the switch that turns them on.
///
/// `AccountPreferencesDidChange` is posted beside it, because every account list already rebuilds
/// on that one; this event is for the few places that care about companies and nothing else.
struct CompaniesDidChange: AppEvent {
    static let name = Notification.Name("companiesDidChange")
}

// MARK: - Mutation Result

/// What one company edit did, so the page that made it can say why nothing changed.
enum CompanyMutationResult: Equatable, Sendable {
    case applied
    case unchanged
    /// No company has that identity, or the company does not hold the login being moved.
    case notFound
    /// The edit breaks a rule the store keeps: an empty name, a full company, too many companies.
    case refused
    /// The edit was valid and could not be stored, so nothing changed.
    case persistenceRefused

    var succeeded: Bool { self == .applied || self == .unchanged }
}

// MARK: - Name Problem

/// Why a name was refused, so the page that asked can say so in a word rather than an alert.
enum CompanyNameProblem: Equatable, Sendable {
    /// Nothing was left once the name was trimmed.
    case empty
    /// Another company is already called that, ignoring case, accents and width.
    case taken
}

// MARK: - Company Store

/// Persists the user's companies.
///
/// **One record, normalized on every write.** Ids are unique, names are trimmed and never empty,
/// a company's logins are de-duplicated and capped, and a login is in at most one company: adding
/// it to one takes it out of any other. The store holds the configuration whether or not companies
/// are switched on, because Settings edits it either way; what every *consumer* acts on comes
/// through `active(…)` and `activeMembership(…)`, which answer nothing while the switch is off.
///
/// Stored through `PreferenceStore` with `RecoverableDefaultsStore`, exactly as
/// `AccountPreferencesStore` keeps the per-login choices: a company is a choice, a hosted test
/// must not write the developer's own, and bytes this build cannot read are kept aside rather
/// than overwritten by the next edit.
@MainActor
final class CompanyStore {

    // MARK: - Singleton

    static let shared = CompanyStore()

    // MARK: - Properties

    /// Every company, in the order they were made. Lists show them by name; this order only
    /// settles which company kept a login when stored state disagreed with itself.
    private(set) var companies: [Company] = []

    /// Which company each login is in, kept beside the list so a lookup per login stays O(1)
    /// however often discovery asks.
    private(set) var companyIDsByAccount: [AccountID: CompanyID] = [:]

    private var indexByID: [CompanyID: Int] = [:]
    private let persistence: RecoverableDefaultsStore<StoredCompanies>
    private let notificationCenter: NotificationCenter

    // MARK: - Initialization

    /// Not private so a test can stand one up over its own suite and its own notification
    /// center: the app uses `shared`, and the alternative is a test writing companies into the
    /// user's real defaults and announcing them to every live account list in the host.
    init(
        defaults: UserDefaults = PreferenceStore.shared,
        notificationCenter: NotificationCenter = .default
    ) {
        self.persistence = RecoverableDefaultsStore(
            defaults: defaults,
            key: Keys.companies,
            criticality: .preference,
            sizePolicy: .compactMetadata
        )
        self.notificationCenter = notificationCenter
        // Normalized on the way in too, so a record edited by hand or written by a build with
        // different caps still holds every rule consumers rely on. Nothing is written back until
        // the next edit.
        apply(Self.normalized(persistence.load(defaultValue: StoredCompanies()).value.companies))
    }

    // MARK: - Reading

    /// Whether edits can be stored. False only after a stored record could not be read *and*
    /// could not be kept aside, when writing would overwrite the user's companies.
    var writesAllowed: Bool { persistence.writesAllowed }

    func company(withID id: CompanyID) -> Company? {
        indexByID[id].map { companies[$0] }
    }

    /// The company that holds a login, in the configuration.
    func company(for accountID: AccountID) -> Company? {
        companyIDsByAccount[accountID].flatMap(company(withID:))
    }

    // MARK: - What Consumers See

    /// The companies every consumer outside Settings acts on: the configuration while companies
    /// are switched on, and none at all while they are off.
    ///
    /// The switch is read first and the store only after it, so an app with companies off never
    /// even loads them; a test passes both answers instead of reaching for the singletons.
    static func active(
        isEnabled: Bool = CompanySettings.isEnabled,
        in store: @autoclosure () -> CompanyStore = CompanyStore.shared
    ) -> [Company] {
        guard isEnabled else { return [] }
        return store().companies
    }

    /// Which company each login is in, as discovery stamps it on `AgentAccount.companyID`:
    /// empty while companies are switched off. Read once per roster, never once per login.
    static func activeMembership(
        isEnabled: Bool = CompanySettings.isEnabled,
        in store: @autoclosure () -> CompanyStore = CompanyStore.shared
    ) -> [AccountID: CompanyID] {
        guard isEnabled else { return [:] }
        return store().companyIDsByAccount
    }

    // MARK: - Companies

    /// Makes a company with these logins, taking each out of any company that held it. Switching
    /// on limit is on, as it is for every new company. Nil when the name is empty or another
    /// company's (`nameProblem`), the store holds `CompanyDefaults.maximumCompanies` already, or
    /// the record could not be stored.
    @discardableResult
    func create(named name: String, members: [AccountID] = []) -> Company? {
        guard nameProblem(name) == nil,
              let name = Self.normalizedName(name),
              companies.count < CompanyDefaults.maximumCompanies else { return nil }
        let company = Company(name: name, members: members)
        guard commit(companies + [company], claimant: company.id) == .applied else { return nil }
        return self.company(withID: company.id)
    }

    /// Refused for an empty name or one another company already has (`nameProblem`); a company
    /// may take its own name again in another case.
    @discardableResult
    func rename(_ id: CompanyID, to name: String) -> CompanyMutationResult {
        guard let index = indexByID[id] else { return .notFound }
        guard nameProblem(name, renaming: id) == nil,
              let name = Self.normalizedName(name) else { return .refused }
        var candidate = companies
        candidate[index].name = name
        return commit(candidate, claimant: nil)
    }

    /// Why `name` cannot name a company, or nil when it can: nothing is left of it once trimmed,
    /// or another company is already called that. `renaming` is the company being named, which
    /// never collides with itself.
    ///
    /// Two names are the same when they differ only in case, accents or width (`Sonda`,
    /// `sonda`, `Sondå`): every account list heads a company by its name, and two headings a
    /// reader cannot tell apart are one company split in two.
    func nameProblem(_ name: String, renaming id: CompanyID? = nil) -> CompanyNameProblem? {
        guard let normalized = Self.normalizedName(name) else { return .empty }
        let taken = companies.contains { company in
            company.id != id && Self.namesCollide(company.name, normalized)
        }
        return taken ? .taken : nil
    }

    /// Whether two stored names would read as the same heading. See `nameProblem`.
    static func namesCollide(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive])
            == .orderedSame
    }

    /// Deletes a company. Its logins belong to no company afterwards, and a project that chose it
    /// resolves to no company rather than to another one.
    @discardableResult
    func delete(_ id: CompanyID) -> CompanyMutationResult {
        guard let index = indexByID[id] else { return .notFound }
        var candidate = companies
        candidate.remove(at: index)
        return commit(candidate, claimant: nil)
    }

    // MARK: - Members

    /// Replaces a company's logins with these, in this order. Duplicates and logins past the cap
    /// are dropped rather than refused, as a project's list is; every login kept leaves whichever
    /// company held it.
    @discardableResult
    func setMembers(_ members: [AccountID], of id: CompanyID) -> CompanyMutationResult {
        guard let index = indexByID[id] else { return .notFound }
        var candidate = companies
        candidate[index].members = members
        return commit(candidate, claimant: id)
    }

    /// Adds a login at `position` (the end when nil), taking it out of any other company. A login
    /// the company already holds moves to `position`, or stays where it is without one. Refused
    /// when the company already holds `CompanyDefaults.maximumMembers` logins.
    @discardableResult
    func add(_ accountID: AccountID, to id: CompanyID, at position: Int? = nil) -> CompanyMutationResult {
        guard let index = indexByID[id] else { return .notFound }
        var members = companies[index].members
        if let existing = members.firstIndex(of: accountID) {
            guard let position else { return .unchanged }
            members.remove(at: existing)
            members.insert(accountID, at: Self.clamped(position, within: members))
        } else {
            guard members.count < CompanyDefaults.maximumMembers else { return .refused }
            members.insert(accountID, at: position.map { Self.clamped($0, within: members) } ?? members.count)
        }
        var candidate = companies
        candidate[index].members = members
        return commit(candidate, claimant: id)
    }

    /// Takes a login out of a company, which leaves it in none. A login the company does not hold
    /// is already where this asks for, so that is unchanged rather than an error.
    @discardableResult
    func remove(_ accountID: AccountID, from id: CompanyID) -> CompanyMutationResult {
        guard let index = indexByID[id] else { return .notFound }
        var candidate = companies
        candidate[index].members.removeAll { $0 == accountID }
        return commit(candidate, claimant: nil)
    }

    /// Moves a login to `position` among the company's logins: the index it has afterwards,
    /// clamped to the list, so "one down" is its index plus one.
    @discardableResult
    func move(_ accountID: AccountID, in id: CompanyID, to position: Int) -> CompanyMutationResult {
        guard let index = indexByID[id],
              let from = companies[index].members.firstIndex(of: accountID) else { return .notFound }
        var members = companies[index].members
        members.remove(at: from)
        members.insert(accountID, at: Self.clamped(position, within: members))
        var candidate = companies
        candidate[index].members = members
        return commit(candidate, claimant: id)
    }

    // MARK: - Settings

    /// How the company's logins are read when it chooses one for new work. In order is stored as
    /// nothing, as a project's pick is.
    @discardableResult
    func setPick(_ pick: ProjectAccountPick, for id: CompanyID) -> CompanyMutationResult {
        update(id) { $0.pick = ProjectAccountList.normalized(pick) }
    }

    @discardableResult
    func setSwitchesOnLimit(_ switchesOnLimit: Bool, for id: CompanyID) -> CompanyMutationResult {
        update(id) { $0.switchesOnLimit = switchesOnLimit }
    }

    @discardableResult
    func setStartsOtherAgent(_ startsOtherAgent: Bool, for id: CompanyID) -> CompanyMutationResult {
        update(id) { $0.startsOtherAgent = startsOtherAgent }
    }

    // MARK: - Normalization

    /// The stored form of a set of companies, the one rule every write and every load goes
    /// through.
    ///
    /// Companies keep their order. One with an empty name or an id already seen is dropped, and
    /// the list stops at `CompanyDefaults.maximumCompanies`. Each company's logins are
    /// de-duplicated in order and capped at `CompanyDefaults.maximumMembers`, and a login stays
    /// with the first company to claim it: `claimant` claims first — the company an edit is
    /// about, so the login just added to it leaves the one that held it — then the rest in order.
    static func normalized(_ companies: [Company], claimedFirstBy claimant: CompanyID? = nil) -> [Company] {
        var seenIDs = Set<CompanyID>()
        var kept: [Company] = []
        for var company in companies {
            guard kept.count < CompanyDefaults.maximumCompanies,
                  let name = normalizedName(company.name),
                  seenIDs.insert(company.id).inserted else { continue }
            company.name = name
            company.pick = ProjectAccountList.normalized(company.pick)
            kept.append(company)
        }

        let claimOrder = kept.indices.filter { kept[$0].id == claimant }
            + kept.indices.filter { kept[$0].id != claimant }
        var claimed = Set<AccountID>()
        for index in claimOrder {
            var members: [AccountID] = []
            for member in kept[index].members where members.count < CompanyDefaults.maximumMembers {
                guard claimed.insert(member).inserted else { continue }
                members.append(member)
            }
            kept[index].members = members
        }
        return kept
    }

    /// A name as it is stored: one line, trimmed, at most `CompanyDefaults.maximumNameLength`
    /// characters, and nil when nothing is left.
    static func normalizedName(_ name: String) -> String? {
        let line = name.components(separatedBy: .newlines).joined(separator: " ")
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(CompanyDefaults.maximumNameLength))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Private Methods

    private func update(_ id: CompanyID, _ mutate: (inout Company) -> Void) -> CompanyMutationResult {
        guard let index = indexByID[id] else { return .notFound }
        var candidate = companies
        mutate(&candidate[index])
        return commit(candidate, claimant: nil)
    }

    /// Normalizes, stores and only then publishes, so a refused write leaves both the stored
    /// and the in-memory companies as they were and announces nothing.
    private func commit(_ candidate: [Company], claimant: CompanyID?) -> CompanyMutationResult {
        let normalized = Self.normalized(candidate, claimedFirstBy: claimant)
        guard normalized != companies else { return .unchanged }
        guard persistence.save(StoredCompanies(companies: normalized)) else { return .persistenceRefused }
        apply(normalized)
        notificationCenter.post(CompaniesDidChange())
        notificationCenter.post(AccountPreferencesDidChange())
        return .applied
    }

    private func apply(_ normalized: [Company]) {
        companies = normalized
        indexByID = Dictionary(
            uniqueKeysWithValues: normalized.enumerated().map { ($0.element.id, $0.offset) }
        )
        var membership: [AccountID: CompanyID] = [:]
        for company in normalized {
            for member in company.members { membership[member] = company.id }
        }
        companyIDsByAccount = membership
    }

    private static func clamped(_ position: Int, within members: [AccountID]) -> Int {
        min(max(position, 0), members.count)
    }

    // MARK: - Keys

    private enum Keys {
        static let companies = "companies"
    }
}

// MARK: - Stored Shape

/// One record rather than a bare list, so a later setting about companies as a whole can join it
/// without a second key or a migration.
private struct StoredCompanies: Codable, Equatable {
    var companies: [Company]

    init(companies: [Company] = []) {
        self.companies = companies
    }

    private enum CodingKeys: String, CodingKey {
        case companies
    }

    /// An unknown key is ignored and an absent list is an empty one, so a record from a newer or
    /// older build still decodes. A company that cannot decode at all fails the record, which
    /// `RecoverableDefaultsStore` keeps aside rather than letting the next edit overwrite it.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        companies = try container.decodeIfPresent([Company].self, forKey: .companies) ?? []
    }
}
