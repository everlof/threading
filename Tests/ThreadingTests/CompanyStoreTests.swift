import XCTest
@testable import Threading

/// The company record: what one is, how it is stored, and the rules every write keeps.
///
/// Every store here is built over a suite of this test's own and a notification center of its
/// own, so nothing reaches the developer's real defaults or the account lists live in the host.
@MainActor
final class CompanyStoreTests: XCTestCase {

    private var suiteName = ""
    private var defaults: UserDefaults!
    private var center: NotificationCenter!
    private var store: CompanyStore!

    // The async hooks, because they run on the main actor this class and the store belong to.
    override func setUp() async throws {
        try await super.setUp()
        suiteName = "CompanyStoreTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        center = NotificationCenter()
        store = CompanyStore(defaults: defaults, notificationCenter: center)
    }

    override func tearDown() async throws {
        defaults?.removePersistentDomain(forName: suiteName)
        try await super.tearDown()
    }

    // MARK: - A New Company

    func testANewCompanySwitchesOnLimitStartsNoOtherAgentAndReadsItsLoginsInOrder() throws {
        let sonda = try XCTUnwrap(store.create(named: "  Sonda \n"))

        XCTAssertEqual(sonda.name, "Sonda")
        XCTAssertEqual(sonda.members, [])
        XCTAssertNil(sonda.pick, "a new company reads its logins in order")
        XCTAssertTrue(sonda.switchesOnLimit, "switching is what a company is made for")
        XCTAssertFalse(sonda.startsOtherAgent, "another agent is never chosen until the user says so")
        XCTAssertEqual(store.companies, [sonda])
        XCTAssertEqual(store.company(withID: sonda.id), sonda)
    }

    func testANameIsOneTrimmedLineAndNeverEmpty() throws {
        let long = String(repeating: "x", count: CompanyDefaults.maximumNameLength + 40)
        let cases: [(input: String, stored: String?)] = [
            ("Sonda", "Sonda"),
            ("  Rinda Ventures  ", "Rinda Ventures"),
            ("Two\nLines", "Two Lines"),
            ("", nil),
            ("   \n\t ", nil),
            (long, String(long.prefix(CompanyDefaults.maximumNameLength)))
        ]
        for (input, stored) in cases {
            XCTAssertEqual(CompanyStore.normalizedName(input), stored, input.debugDescription)
            XCTAssertEqual(store.create(named: input)?.name, stored, input.debugDescription)
        }

        let sonda = try XCTUnwrap(store.companies.first)
        XCTAssertEqual(store.rename(sonda.id, to: " \n "), .refused)
        XCTAssertEqual(store.rename(sonda.id, to: " Sonda AB "), .applied)
        XCTAssertEqual(store.company(withID: sonda.id)?.name, "Sonda AB")
        XCTAssertEqual(store.rename(sonda.id, to: "Sonda AB"), .unchanged)
        XCTAssertEqual(store.rename(CompanyID(), to: "Nobody"), .notFound)
    }

    // MARK: - Normalization

    func testEveryWriteKeepsTheRulesConsumersRelyOn() {
        let first = CompanyID()
        let second = CompanyID()
        let work = CompanyFixture.id("claude-work")
        let spare = CompanyFixture.id("claude-spare")
        let codex = CompanyFixture.id("codex-work", .codex)
        let cases: [(name: String, input: [Company], claimant: CompanyID?, expected: [Company])] = [
            (
                "an identity seen twice keeps its first company",
                [Company(id: first, name: "A"), Company(id: first, name: "A again")], nil,
                [Company(id: first, name: "A")]
            ),
            (
                "a company with no name is dropped",
                [Company(id: first, name: " \n"), Company(id: second, name: " B ")], nil,
                [Company(id: second, name: "B")]
            ),
            (
                "logins are de-duplicated in order",
                [Company(id: first, name: "A", members: [work, spare, work])], nil,
                [Company(id: first, name: "A", members: [work, spare])]
            ),
            (
                "a login stays with the first company that lists it",
                [Company(id: first, name: "A", members: [work]),
                 Company(id: second, name: "B", members: [work, codex])], nil,
                [Company(id: first, name: "A", members: [work]), Company(id: second, name: "B", members: [codex])]
            ),
            (
                "the company an edit is about claims first",
                [Company(id: first, name: "A", members: [work]),
                 Company(id: second, name: "B", members: [work, codex])], second,
                [Company(id: first, name: "A"), Company(id: second, name: "B", members: [work, codex])]
            ),
            (
                "in order is stored as nothing",
                [Company(id: first, name: "A", pick: .inOrder)], nil,
                [Company(id: first, name: "A", pick: nil)]
            )
        ]
        for testCase in cases {
            XCTAssertEqual(
                CompanyStore.normalized(testCase.input, claimedFirstBy: testCase.claimant),
                testCase.expected,
                testCase.name
            )
        }
    }

    func testLoginsAndCompaniesAreCappedByWhatDiscoveryAdmits() throws {
        let logins = (0..<(CompanyDefaults.maximumMembers + 8)).map { CompanyFixture.id("claude-login-\($0)") }
        XCTAssertEqual(
            CompanyStore.normalized([Company(name: "Big", members: logins)]).first?.members,
            Array(logins.prefix(CompanyDefaults.maximumMembers))
        )
        XCTAssertEqual(
            CompanyStore.normalized((0..<40).map { Company(name: "Company \($0)") }).count,
            CompanyDefaults.maximumCompanies
        )

        let full = try XCTUnwrap(store.create(named: "Full", members: logins))
        XCTAssertEqual(store.company(withID: full.id)?.members.count, CompanyDefaults.maximumMembers)
        XCTAssertEqual(store.add(CompanyFixture.id("claude-one-more"), to: full.id), .refused)
        XCTAssertEqual(store.add(logins[0], to: full.id, at: 3), .applied, "a full company still reorders")

        for index in 1..<CompanyDefaults.maximumCompanies {
            XCTAssertNotNil(store.create(named: "Company \(index)"))
        }
        XCTAssertNil(store.create(named: "One too many"))
        XCTAssertEqual(store.companies.count, CompanyDefaults.maximumCompanies)
    }

    // MARK: - Membership

    func testALoginIsInAtMostOneCompanyWhicheverWayItArrives() throws {
        let sonda01 = CompanyFixture.id("claude-sonda-01")
        let sondaCodex = CompanyFixture.id("codex-sondacodex", .codex)
        let rinda01 = CompanyFixture.id("claude-rinda01")

        let sonda = try XCTUnwrap(store.create(named: "Sonda", members: [sonda01, sondaCodex]))
        let rinda = try XCTUnwrap(store.create(named: "Rinda", members: [rinda01, sonda01]))
        XCTAssertEqual(store.company(withID: sonda.id)?.members, [sondaCodex], "making a company takes its logins")
        XCTAssertEqual(store.company(withID: rinda.id)?.members, [rinda01, sonda01])
        XCTAssertEqual(store.company(for: sonda01)?.id, rinda.id)

        XCTAssertEqual(store.add(sonda01, to: sonda.id, at: 0), .applied)
        XCTAssertEqual(store.company(withID: sonda.id)?.members, [sonda01, sondaCodex], "adding takes it")
        XCTAssertEqual(store.company(withID: rinda.id)?.members, [rinda01])

        XCTAssertEqual(store.setMembers([rinda01, sondaCodex, rinda01], of: rinda.id), .applied)
        XCTAssertEqual(store.company(withID: rinda.id)?.members, [rinda01, sondaCodex], "setting takes them")
        XCTAssertEqual(store.company(withID: sonda.id)?.members, [sonda01])
        XCTAssertEqual(store.companyIDsByAccount, [sonda01: sonda.id, rinda01: rinda.id, sondaCodex: rinda.id])

        XCTAssertEqual(store.delete(rinda.id), .applied)
        XCTAssertNil(store.company(for: rinda01), "a deleted company's logins are in none")
        XCTAssertEqual(store.companyIDsByAccount, [sonda01: sonda.id])
    }

    func testLoginsKeepTheUsersOrderThroughAddMoveAndRemove() throws {
        let first = CompanyFixture.id("claude-a")
        let second = CompanyFixture.id("claude-b")
        let third = CompanyFixture.id("codex-c", .codex)
        let company = try XCTUnwrap(store.create(named: "Order"))
        func members() -> [AccountID] { store.company(withID: company.id)?.members ?? [] }

        XCTAssertEqual(store.add(first, to: company.id), .applied)
        XCTAssertEqual(store.add(second, to: company.id), .applied)
        XCTAssertEqual(store.add(third, to: company.id, at: 1), .applied)
        XCTAssertEqual(members(), [first, third, second])
        XCTAssertEqual(store.add(first, to: company.id), .unchanged, "a held login without a place stays")

        XCTAssertEqual(store.move(first, in: company.id, to: 1), .applied, "one down")
        XCTAssertEqual(members(), [third, first, second])
        XCTAssertEqual(store.move(second, in: company.id, to: -5), .applied, "clamped to the top")
        XCTAssertEqual(members(), [second, third, first])
        XCTAssertEqual(store.move(second, in: company.id, to: 0), .unchanged)
        XCTAssertEqual(store.move(CompanyFixture.id("claude-stranger"), in: company.id, to: 0), .notFound)
        XCTAssertEqual(store.move(first, in: CompanyID(), to: 0), .notFound)

        XCTAssertEqual(store.remove(third, from: company.id), .applied)
        XCTAssertEqual(store.remove(third, from: company.id), .unchanged)
        XCTAssertEqual(members(), [second, first])
        XCTAssertNil(store.company(for: third))
    }

    // MARK: - Persistence

    func testEverySettingSurvivesARelaunch() throws {
        let sonda01 = CompanyFixture.id("claude-sonda-01")
        let sondaCodex = CompanyFixture.id("codex-sondacodex", .codex)
        let sonda = try XCTUnwrap(store.create(named: "Sonda", members: [sonda01, sondaCodex]))
        XCTAssertEqual(store.setPick(.mostRoom, for: sonda.id), .applied)
        XCTAssertEqual(store.setSwitchesOnLimit(false, for: sonda.id), .applied)
        XCTAssertEqual(store.setStartsOtherAgent(true, for: sonda.id), .applied)
        XCTAssertEqual(store.setStartsOtherAgent(true, for: sonda.id), .unchanged)
        XCTAssertEqual(store.setPick(.mostRoom, for: CompanyID()), .notFound)
        let rinda = try XCTUnwrap(store.create(named: "Rinda"))

        let reloaded = CompanyStore(defaults: defaults, notificationCenter: center)
        XCTAssertEqual(reloaded.companies, store.companies)
        XCTAssertEqual(reloaded.company(withID: sonda.id), Company(
            id: sonda.id, name: "Sonda", members: [sonda01, sondaCodex],
            pick: .mostRoom, switchesOnLimit: false, startsOtherAgent: true
        ))
        XCTAssertEqual(reloaded.company(for: sondaCodex)?.id, sonda.id)

        XCTAssertEqual(store.setPick(.inOrder, for: sonda.id), .applied)
        XCTAssertNil(store.company(withID: sonda.id)?.pick, "in order is stored as nothing")
        XCTAssertEqual(store.delete(rinda.id), .applied)
        XCTAssertEqual(store.delete(rinda.id), .notFound)
        XCTAssertEqual(CompanyStore(defaults: defaults, notificationCenter: center).companies.map(\.id), [sonda.id])
    }

    func testARecordWrittenByANewerBuildStillLoads() throws {
        let id = CompanyID()
        let newer = #"""
        {"formatVersion":1,"value":{"order":"name","companies":[
          {"id":"\#(id)","name":"Sonda","members":["claude:claude-sonda-01","future:login"],
           "pick":"round-robin","colour":"teal"}
        ]}}
        """#
        defaults.set(Data(newer.utf8), forKey: Self.storageKey)

        XCTAssertEqual(CompanyStore(defaults: defaults, notificationCenter: center).companies, [
            Company(id: id, name: "Sonda", members: [CompanyFixture.id("claude-sonda-01")])
        ])
    }

    func testAnUnreadableRecordIsKeptAsideRatherThanOverwrittenByTheNextEdit() throws {
        let unreadable = Data("{not json".utf8)
        defaults.set(unreadable, forKey: Self.storageKey)

        let recovering = CompanyStore(defaults: defaults, notificationCenter: center)
        XCTAssertEqual(recovering.companies, [])
        XCTAssertTrue(recovering.writesAllowed)
        XCTAssertNotNil(recovering.create(named: "Fresh"))
        XCTAssertEqual(
            defaults.data(forKey: DefaultsQuarantine.quarantineKey(for: Self.storageKey)),
            unreadable
        )
    }

    // MARK: - Codable

    func testACompanyDecodesFromOlderAndNewerRecords() throws {
        let id = CompanyID()
        let sonda01 = CompanyFixture.id("claude-sonda-01")
        let cases: [(name: String, json: String, expected: Company)] = [
            (
                "the oldest shape: an identity and a name",
                #"{"id":"\#(id)","name":"Sonda"}"#,
                Company(id: id, name: "Sonda")
            ),
            (
                "keys this build never heard of, a pick it cannot read and a runtime it does not know",
                #"""
                {"id":"\#(id)","name":"Sonda","members":["claude:claude-sonda-01","future:login"],
                 "pick":"round-robin","switchesOnLimit":false,"startsOtherAgent":true,
                 "colour":"teal","budget":{"weekly":3}}
                """#,
                Company(id: id, name: "Sonda", members: [sonda01], switchesOnLimit: false, startsOtherAgent: true)
            ),
            (
                "a value of the wrong shape costs that value, never the company",
                #"{"id":"\#(id)","name":"Sonda","members":"everyone","switchesOnLimit":"yes","pick":7}"#,
                Company(id: id, name: "Sonda")
            )
        ]
        for testCase in cases {
            XCTAssertEqual(
                try JSONDecoder().decode(Company.self, from: Data(testCase.json.utf8)),
                testCase.expected,
                testCase.name
            )
        }

        let full = Company(
            id: id, name: "Sonda", members: [sonda01, CompanyFixture.id("codex-sondacodex", .codex)],
            pick: .mostRoom, switchesOnLimit: false, startsOtherAgent: true
        )
        XCTAssertEqual(try JSONDecoder().decode(Company.self, from: JSONEncoder().encode(full)), full)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(full)) as? [String: Any]
        )
        XCTAssertEqual(object["pick"] as? String, "most-room", "stored the way a project's pick is")
        XCTAssertEqual(object["members"] as? [String], ["claude:claude-sonda-01", "codex:codex-sondacodex"])

        XCTAssertThrowsError(
            try JSONDecoder().decode(Company.self, from: Data(#"{"name":"Sonda"}"#.utf8)),
            "a company without an identity is not one anybody could have meant"
        )
        XCTAssertThrowsError(
            try JSONDecoder().decode(Company.self, from: Data(#"{"id":"\#(id)"}"#.utf8))
        )
    }

    // MARK: - Announcing Changes

    func testEveryChangeIsAnnouncedToAccountListsAndNoChangeIsSilent() throws {
        let posted = PostedEvents(center: center, names: [CompaniesDidChange.name, AccountPreferencesDidChange.name])
        defer { posted.stop() }

        let sonda = try XCTUnwrap(store.create(named: "Sonda"))
        XCTAssertEqual(store.add(CompanyFixture.id("claude-sonda-01"), to: sonda.id), .applied)
        XCTAssertEqual(store.rename(sonda.id, to: "Sonda"), .unchanged)
        XCTAssertEqual(store.setSwitchesOnLimit(true, for: sonda.id), .unchanged)
        XCTAssertEqual(store.remove(CompanyFixture.id("claude-stranger"), from: sonda.id), .unchanged)
        XCTAssertEqual(store.rename(CompanyID(), to: "Nobody"), .notFound)

        XCTAssertEqual(posted.count(of: CompaniesDidChange.name), 2)
        XCTAssertEqual(posted.count(of: AccountPreferencesDidChange.name), 2)
    }

    // MARK: - The Switch

    func testCompaniesAreOffUntilSwitchedOnAndOffStoresNothing() {
        let posted = PostedEvents(center: center, names: [CompaniesDidChange.name, AccountPreferencesDidChange.name])
        defer { posted.stop() }

        XCTAssertFalse(CompanySettings.isEnabled(in: defaults), "off by default")
        CompanySettings.setEnabled(true, in: defaults, notificationCenter: center)
        XCTAssertTrue(CompanySettings.isEnabled(in: defaults))
        CompanySettings.setEnabled(true, in: defaults, notificationCenter: center)
        CompanySettings.setEnabled(false, in: defaults, notificationCenter: center)
        XCTAssertFalse(CompanySettings.isEnabled(in: defaults))
        XCTAssertNil(defaults.object(forKey: CompanySettings.storageKey), "off and untouched are one answer")

        XCTAssertEqual(posted.count(of: CompaniesDidChange.name), 2)
        XCTAssertEqual(posted.count(of: AccountPreferencesDidChange.name), 2)
    }

    func testNoConsumerSeesACompanyWhileCompaniesAreOff() throws {
        let sonda01 = CompanyFixture.id("claude-sonda-01")
        let sonda = try XCTUnwrap(store.create(named: "Sonda", members: [sonda01]))

        XCTAssertEqual(CompanyStore.active(isEnabled: false, in: self.store), [])
        XCTAssertEqual(CompanyStore.activeMembership(isEnabled: false, in: self.store), [:])
        XCTAssertEqual(CompanyStore.active(isEnabled: true, in: self.store), [sonda])
        XCTAssertEqual(CompanyStore.activeMembership(isEnabled: true, in: self.store), [sonda01: sonda.id])
        XCTAssertEqual(store.companies, [sonda], "switching off keeps every company")
    }

    // MARK: - AgentAccount.companyID

    func testDiscoveryStampsTheCompanyOnALoginOnlyWhileCompaniesAreOn() throws {
        let preferences = AccountPreferencesStore(defaults: defaults)
        let sonda01 = AgentAccount(
            provider: .claude, handle: .named("claude-sonda-01"),
            configPath: "/nonexistent/.claude-sonda-01", displayName: "Sonda01"
        )
        let festina = AgentAccount(
            provider: .codex, handle: .named("codex-festina"),
            configPath: "/nonexistent/.codex-festina", displayName: "festina"
        )
        let sonda = try XCTUnwrap(store.create(named: "Sonda", members: [sonda01.id]))

        for isEnabled in [false, true] {
            let membership = CompanyStore.activeMembership(isEnabled: isEnabled, in: self.store)
            XCTAssertEqual(
                AgentAccountDiscovery.applyingPreferences(
                    to: sonda01, preferences: preferences, membership: membership
                ).companyID,
                isEnabled ? sonda.id : nil,
                "switched \(isEnabled ? "on" : "off")"
            )
            XCTAssertNil(
                AgentAccountDiscovery.applyingPreferences(
                    to: festina, preferences: preferences, membership: membership
                ).companyID,
                "a login in no company"
            )
        }

        // Off, a login is exactly the value discovery built before companies existed.
        XCTAssertEqual(
            AgentAccountDiscovery.applyingPreferences(to: sonda01, preferences: preferences, membership: [:]),
            sonda01
        )
    }

    // MARK: - Fixtures

    /// The persisted key, pinned: renaming it would orphan every company a user has made.
    private static let storageKey = "companies"
}

// MARK: - Shared Fixtures

/// Provider-qualified logins by handle, for the company tests.
enum CompanyFixture {
    static func id(_ handle: String, _ provider: AgentKind = .claude) -> AccountID {
        AccountID(provider: provider, handle: .named(handle))
    }

    static func account(
        _ provider: AgentKind,
        _ handle: AccountHandle,
        _ displayName: String,
        companyID: CompanyID? = nil
    ) -> AgentAccount {
        AgentAccount(
            provider: provider,
            handle: handle,
            configPath: "/nonexistent/\(provider.rawValue)/\(handle.name)",
            displayName: displayName,
            companyID: companyID
        )
    }
}

/// Counts what a notification center posts, synchronously on the posting thread.
final class PostedEvents: @unchecked Sendable {
    private let center: NotificationCenter
    private let lock = NSLock()
    private var counts: [Notification.Name: Int] = [:]
    private var tokens: [NSObjectProtocol] = []

    init(center: NotificationCenter, names: [Notification.Name]) {
        self.center = center
        tokens = names.map { name in
            center.addObserver(forName: name, object: nil, queue: nil) { [weak self] notification in
                self?.record(notification.name)
            }
        }
    }

    func count(of name: Notification.Name) -> Int {
        lock.withLock { counts[name, default: 0] }
    }

    func stop() {
        tokens.forEach(center.removeObserver)
        tokens.removeAll()
    }

    private func record(_ name: Notification.Name) {
        lock.withLock { counts[name, default: 0] += 1 }
    }
}
