import XCTest
@testable import Threading

/// New work starts on a company login with room (`companies.md` D4 and D12).
///
/// The company's answer is injected (`ProjectDefaultAccounts.Companies`), the projects live in a
/// store of this test's own, and every login and reading is stated, so nothing here reads the
/// user's companies, home directory or usage service. The class still inherits the hosted-store
/// teardown so nothing could outlive it if a case reached the shared store.
@MainActor
final class CompanyNewWorkTests: HostedStoreTestCase {

    // MARK: - Fixtures

    private static let now = Date(timeIntervalSince1970: 1_799_000_000)

    private let sonda01 = CompanyFixture.id("sonda-01")
    private let sonda02 = CompanyFixture.id("sonda-02")
    private let sondaCodex = CompanyFixture.id("sondacodex", .codex)
    private let rinda01 = CompanyFixture.id("rinda01")
    private let personal = CompanyFixture.id("personal")

    private lazy var sonda = Company(name: "Sonda", members: [sonda01, sonda02, sondaCodex])
    private lazy var rinda = Company(name: "Rinda", members: [rinda01])

    private func companies(
        enabled: Bool = true,
        _ list: [Company]? = nil
    ) -> ProjectDefaultAccounts.Companies {
        let stored = list ?? [sonda, rinda]
        return ProjectDefaultAccounts.Companies(isEnabled: enabled, stored: { stored })
    }

    /// Every login above, discovered and switched on.
    private var accounts: [AccountID: AgentAccount] {
        Dictionary(uniqueKeysWithValues: [sonda01, sonda02, sondaCodex, rinda01, personal].map {
            ($0, CompanyFixture.account($0.provider, $0.handle, $0.handle.name))
        })
    }

    private static func usage(_ fraction: Double, resetsIn: TimeInterval = 3_600) -> AccountUsageReading {
        .current(AccountUsage(windows: [
            .init(id: "5h", label: "Five hours", fraction: fraction,
                  resetsAt: now.addingTimeInterval(resetsIn), windowDuration: 18_000)
        ], planLabel: nil, observedAt: now, source: .api))
    }

    /// Readings by login: spent at 97%, with room at 20%, unread when not named.
    private func reading(
        spent: Set<AccountID> = [],
        room: Set<AccountID> = []
    ) -> (AccountID) -> AccountUsageReading {
        { id in
            if spent.contains(id) { return Self.usage(0.97) }
            if room.contains(id) { return Self.usage(0.2) }
            return .notFetched
        }
    }

    private func candidate(
        _ id: AccountID,
        _ reading: AccountUsageReading
    ) -> ProjectAccountOrder.Candidate {
        ProjectAccountOrder.Candidate(accountID: id, presence: .enabled, reading: reading)
    }

    /// A store of this test's own holding `projects`, closed and erased afterwards.
    private func store(_ projects: [Project]) throws -> ProjectStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("company-new-work-\(UUID().uuidString)", isDirectory: true)
        let manager = StateManager(appSupportDirectory: directory)
        addTeardownBlock {
            await MainActor.run { manager.closeDatabase() }
            try? FileManager.default.removeItem(at: directory)
        }
        XCTAssertTrue(manager.saveProjectsState(ProjectsState(projects: projects)))
        return ProjectStore(stateManager: manager)
    }

    private func project(
        _ name: String,
        choice: ProjectCompanyChoice? = nil,
        defaultAccounts: [AccountID]? = nil,
        pick: ProjectAccountPick? = nil
    ) -> Project {
        var project = Project(name: name, folderURL: URL(fileURLWithPath: "/work/\(name)"))
        project.company = choice
        project.defaultAccounts = defaultAccounts
        project.defaultAccountsPick = pick
        return project
    }

    // MARK: - The Listing

    /// A project's own list first; its company only when it has none and companies are on.
    func testTheProjectsOwnListWinsAndItsCompanyStandsInOnlyWhenItHasNone() throws {
        let listed = project("listed", defaultAccounts: [personal, sonda02], pick: .mostRoom)
        let companyOnly = project("company-only", choice: .company(sonda.id))
        let both = project("both", choice: .company(sonda.id), defaultAccounts: [rinda01])
        let neither = project("neither")
        let noCompany = project("no-company", choice: .noCompany)
        let store = try store([listed, companyOnly, both, neither, noCompany])
        var mostRoomSonda = sonda
        mostRoomSonda.pick = .mostRoom
        let emptyCompany = Company(name: "Empty")
        let emptyProject = project("empty", choice: .company(emptyCompany.id))
        let emptyStore = try self.store([emptyProject])

        let cases: [(String, ProjectID, ProjectStore, ProjectDefaultAccounts.Companies, ProjectDefaultAccounts.Listing?)] = [
            ("a project list", listed.id, store, companies(),
             .init(accounts: [personal, sonda02], pick: .mostRoom, source: .project)),
            ("a company only", companyOnly.id, store, companies(),
             .init(accounts: [sonda01, sonda02, sondaCodex], pick: .inOrder, source: .company(sonda))),
            ("the company's own pick", companyOnly.id, store, companies([mostRoomSonda, rinda]),
             .init(accounts: [sonda01, sonda02, sondaCodex], pick: .mostRoom, source: .company(mostRoomSonda))),
            ("both: the project's list wins", both.id, store, companies(),
             .init(accounts: [rinda01], pick: .inOrder, source: .project)),
            ("neither", neither.id, store, companies(), nil),
            ("explicitly no company", noCompany.id, store, companies(), nil),
            ("a company holding no login", emptyProject.id, emptyStore, companies([emptyCompany]), nil),
            ("companies off: the list unchanged", listed.id, store, companies(enabled: false),
             .init(accounts: [personal, sonda02], pick: .mostRoom, source: .project)),
            ("companies off: no company read", companyOnly.id, store, companies(enabled: false), nil),
        ]
        for (name, projectID, store, companies, expected) in cases {
            XCTAssertEqual(
                ProjectDefaultAccounts.list(forProjectID: projectID, in: store, companies: companies),
                expected,
                name
            )
        }
    }

    func testSwitchedOffTheCompanyStoreIsNeverRead() throws {
        let companyOnly = project("company-only", choice: .company(sonda.id))
        let store = try store([companyOnly])
        let off = ProjectDefaultAccounts.Companies(isEnabled: false, stored: {
            XCTFail("companies were read while switched off")
            return []
        })

        XCTAssertNil(ProjectDefaultAccounts.list(forProjectID: companyOnly.id, in: store, companies: off))
        XCTAssertNil(ProjectDefaultAccounts.companySubstitution(
            current: sonda01, model: nil, companies: off, accounts: accounts,
            reading: reading(spent: [sonda01], room: [sonda02]), at: Self.now
        ))
    }

    // MARK: - D12: The Runtime A Company Keeps

    /// startsOtherAgent off or on, the default runtime spent or not: only on and proven spent
    /// moves the work to another agent, and never onto a login that is no better.
    func testACompanyKeepsTheDefaultRuntimeUntilEveryLoginOfItIsProvenSpent() {
        let roomy = Self.usage(0.2)
        let spent = Self.usage(0.97, resetsIn: 7_200)
        let spentSooner = Self.usage(0.97, resetsIn: 600)
        let cases: [(String, [ProjectAccountOrder.Candidate], Bool, AccountID?, Bool)] = [
            ("off, room", [candidate(sonda01, roomy), candidate(sondaCodex, roomy)], false, sonda01, false),
            ("on, room", [candidate(sonda01, roomy), candidate(sondaCodex, roomy)], true, sonda01, false),
            ("off, spent: the one back soonest, never another agent",
             [candidate(sonda01, spent), candidate(sonda02, spentSooner), candidate(sondaCodex, roomy)],
             false, sonda02, true),
            ("on, spent: another agent's login with room",
             [candidate(sonda01, spent), candidate(sonda02, spentSooner), candidate(sondaCodex, roomy)],
             true, sondaCodex, false),
            ("on, spent, the other agent spent too: stays",
             [candidate(sonda01, spent), candidate(sondaCodex, spent)], true, sonda01, true),
            ("on, unread: unknown keeps its place and never hands the work over",
             [candidate(sonda01, .notFetched), candidate(sondaCodex, roomy)], true, sonda01, false),
        ]
        for (name, candidates, mayChange, chosen, everythingSpent) in cases {
            let resolution = ProjectAccountOrder.resolve(
                candidates, runtime: .claude, mayChangeRuntime: mayChange, at: Self.now
            )
            XCTAssertEqual(resolution?.chosen, chosen, name)
            XCTAssertEqual(resolution?.isEverythingSpent, everythingSpent, name)
        }

        XCTAssertNil(
            ProjectAccountOrder.resolve([candidate(sondaCodex, roomy)], runtime: .claude, mayChangeRuntime: true),
            "a company with no login of the runtime proves nothing about it"
        )
    }

    func testMovingToAnotherAgentNamesTheSpentLoginsItLeft() throws {
        let moved = try XCTUnwrap(ProjectAccountOrder.resolve(
            [candidate(sonda01, Self.usage(0.97)), candidate(sondaCodex, Self.usage(0.2)),
             candidate(sonda02, Self.usage(0.95))],
            runtime: .claude, mayChangeRuntime: true, at: Self.now
        ))
        XCTAssertEqual(moved.chosen, sondaCodex)
        XCTAssertEqual(moved.skipped.map(\.accountID), [sonda01, sonda02])
    }

    /// A project's own mixed list still chooses the runtime; a company's keeps the app's.
    func testADraftReadsAProjectListByItsOrderAndACompanyByTheAppsRuntime() throws {
        let candidates = [candidate(sondaCodex, Self.usage(0.2)), candidate(sonda01, Self.usage(0.2))]
        let projectList = ProjectDefaultAccounts.Listing(
            accounts: [sondaCodex, sonda01], pick: .inOrder, source: .project
        )
        let projectAnswer = try XCTUnwrap(ProjectDefaultAccounts.draftResolution(
            projectList, candidates: candidates, defaultRuntime: .claude, at: Self.now
        ))
        XCTAssertEqual(projectAnswer.chosen, sondaCodex)
        XCTAssertEqual(projectAnswer.source, .project)

        var otherAgent = sonda
        otherAgent.startsOtherAgent = true
        for company in [sonda, otherAgent] {
            let companyList = ProjectDefaultAccounts.Listing(
                accounts: [sondaCodex, sonda01], pick: .inOrder, source: .company(company)
            )
            let answer = try XCTUnwrap(ProjectDefaultAccounts.draftResolution(
                companyList, candidates: candidates, defaultRuntime: .claude, at: Self.now
            ))
            XCTAssertEqual(answer.chosen, sonda01, "startsOtherAgent \(company.startsOtherAgent)")
            XCTAssertEqual(answer.source, .company(company))
        }
    }

    // MARK: - The Send Inside A Company List

    func testASendInAProjectWithOnlyACompanyMovesInsideItsSameRuntimeLogins() throws {
        let companyOnly = project("company-only", choice: .company(sonda.id))
        let listed = project("listed", defaultAccounts: [sonda01, rinda01])
        let store = try store([companyOnly, listed])
        let readings = reading(spent: [sonda01], room: [sonda02, sondaCodex, rinda01])

        let moved = try XCTUnwrap(ProjectDefaultAccounts.substitution(
            projectID: companyOnly.id, current: sonda01, model: nil, in: store,
            companies: companies(), accounts: accounts, reading: readings, at: Self.now
        ))
        XCTAssertEqual(moved.to, sonda02)
        XCTAssertEqual(moved.source, .company(sonda))
        XCTAssertNil(ProjectDefaultAccounts.substitution(
            projectID: companyOnly.id, current: sonda01, model: nil, in: store,
            companies: companies(enabled: false), accounts: accounts, reading: readings, at: Self.now
        ), "switched off, a project with no list keeps its login, as before")

        let ownList = try XCTUnwrap(ProjectDefaultAccounts.substitution(
            projectID: listed.id, current: sonda01, model: nil, in: store,
            companies: companies(), accounts: accounts, reading: readings, at: Self.now
        ))
        XCTAssertEqual(ownList.to, rinda01, "the project's own list, whoever's logins it names")
        XCTAssertEqual(ownList.source, .project)
    }

    /// A company standing in for a project's list chooses where new work starts; it never moves a
    /// conversation. Since step 5 recovery reads the company of the chat's own login
    /// (`LimitRecoveryBoundary`, `companies.md` D6), so a chat on a login in no company is not
    /// carried into the project's company.
    func testRecoveryIsBoundedByTheLoginsCompanyNotTheProjectsStandIn() throws {
        var companyOnly = project("company-only", choice: .company(sonda.id))
        let onSonda = AgentSession(kind: .claude, title: "Chat", accountHandle: sonda01.handle)
        let onPersonal = AgentSession(kind: .claude, title: "Other", accountHandle: personal.handle)
        companyOnly.sessions = [onSonda, onPersonal]
        let store = try store([companyOnly])
        XCTAssertEqual(
            ProjectDefaultAccounts.list(forProjectID: companyOnly.id, in: store, companies: companies())?.source,
            .company(sonda),
            "the stand-in is real for new work"
        )

        let fromSonda = LimitRecoveryBoundary.live(
            for: onSonda,
            destinations: [sonda02, rinda01, personal].compactMap { accounts[$0] },
            in: store,
            companies: companies()
        )
        XCTAssertEqual(fromSonda.company, sonda)
        XCTAssertEqual(fromSonda.accountIDs, [sonda02])

        let fromPersonal = LimitRecoveryBoundary.live(
            for: onPersonal,
            destinations: [sonda01, sonda02, rinda01].compactMap { accounts[$0] },
            in: store,
            companies: companies()
        )
        XCTAssertNil(fromPersonal.company, "a login in no company is not moved into the project's")
        XCTAssertEqual(fromPersonal.source, .everyOtherLogin)
        XCTAssertEqual(fromPersonal.accountIDs, [sonda01, sonda02, rinda01])

        let switchedOff = LimitRecoveryBoundary.live(
            for: onSonda,
            destinations: [sonda02, rinda01, personal].compactMap { accounts[$0] },
            in: store,
            companies: companies(enabled: false)
        )
        XCTAssertEqual(switchedOff.source, .everyOtherLogin)
    }

    // MARK: - The App Rule's Login Inside Its Company

    /// A project with no company and no list starts on the app rule's login, unless that login
    /// is proven out and its own company, switching accounts, has another of the same runtime.
    func testTheAppRulesLoginMovesOnlyInsideItsSwitchingCompanyAndRuntime() {
        var notSwitching = sonda
        notSwitching.switchesOnLimit = false
        let cases: [(String, AccountID, ProjectDefaultAccounts.Companies, Set<AccountID>, Set<AccountID>, AccountID?)] = [
            ("a login with room stays", sonda01, companies(), [], [sonda01, sonda02], nil),
            ("an unread login stays", sonda01, companies(), [], [sonda02], nil),
            ("a spent login moves within its company and runtime", sonda01, companies(),
             [sonda01], [sonda02, sondaCodex, rinda01], sonda02),
            ("never another runtime of the company", sonda01, companies([Company(
                name: "Sonda", members: [sonda01, sondaCodex])]), [sonda01], [sondaCodex], nil),
            ("never another company", rinda01, companies(), [rinda01], [sonda01, sonda02], nil),
            ("a login in no company stays", personal, companies(), [personal], [sonda01], nil),
            ("companies off", sonda01, companies(enabled: false), [sonda01], [sonda02], nil),
            ("switching off", sonda01, companies([notSwitching]), [sonda01], [sonda02], nil),
        ]
        for (name, current, companies, spent, room, expected) in cases {
            let moved = ProjectDefaultAccounts.companySubstitution(
                current: current, model: nil, companies: companies, accounts: accounts,
                reading: reading(spent: spent, room: room), at: Self.now
            )
            XCTAssertEqual(moved?.to, expected, name)
            if let moved {
                XCTAssertEqual(moved.from, current, name)
                XCTAssertEqual(moved.source, .company(sonda), name)
                XCTAssertEqual(moved.fromResetsAt, Self.now.addingTimeInterval(3_600), name)
            }
        }
    }

    func testTheCompanyStandInIsMeteredOnTheDraftsModel() {
        let fable = "claude-fable-5-2"
        var usage = AccountUsage(windows: [
            .init(id: "7d", label: "Weekly", fraction: 0.3,
                  resetsAt: Self.now.addingTimeInterval(86_400), windowDuration: 604_800)
        ], planLabel: nil, observedAt: Self.now, source: .api)
        usage.modelWindows = [.init(id: "Fable", label: "Weekly · Fable", fraction: 1,
            resetsAt: Self.now.addingTimeInterval(3_600), windowDuration: 604_800, scopeName: "Fable")]
        let fableSpent = usage
        let spentLogin = sonda01
        let readings: (AccountID) -> AccountUsageReading = { id in
            id == spentLogin ? .current(fableSpent) : Self.usage(0.2)
        }

        XCTAssertEqual(ProjectDefaultAccounts.companySubstitution(
            current: sonda01, model: fable, companies: companies(), accounts: accounts,
            reading: readings, at: Self.now
        )?.to, sonda02, "spent for Fable")
        XCTAssertNil(ProjectDefaultAccounts.companySubstitution(
            current: sonda01, model: "claude-opus-5-5", companies: companies(), accounts: accounts,
            reading: readings, at: Self.now
        ), "the same login has room for another model")
    }

    // MARK: - Words

    func testReceiptsAndTheTooltipSayWhoseAccountsChose() throws {
        var mostRoom = sonda
        mostRoom.pick = .mostRoom
        let next = ProjectDefaultAccounts.Substitution(
            from: sonda01, to: sonda02, fromState: .spent(until: nil, cause: .provider),
            toState: .unverified, pick: .inOrder, source: .company(sonda)
        )
        let roomiest = ProjectDefaultAccounts.Substitution(
            from: sonda01, to: sonda02, fromState: .spent(until: nil, cause: .provider),
            toState: .usable, pick: .mostRoom, source: .company(mostRoom)
        )
        let project = ProjectDefaultAccounts.Substitution(
            from: sonda01, to: sonda02, fromState: .spent(until: nil, cause: .provider)
        )

        XCTAssertTrue(try XCTUnwrap(ProjectDefaultAccountsPresentation.receipt(for: next).detail)
            .hasSuffix(L10n.format("It is next in %@'s accounts.", "Sonda")))
        XCTAssertTrue(try XCTUnwrap(ProjectDefaultAccountsPresentation.receipt(for: roomiest).detail)
            .hasSuffix(L10n.format("It has the most room of %@'s accounts.", "Sonda")))
        XCTAssertTrue(try XCTUnwrap(ProjectDefaultAccountsPresentation.receipt(for: project).detail)
            .hasSuffix(L10n.string("It is next in this project's default accounts.")))

        // One fact per line: whose accounts, what was passed over, and why this one.
        let standIn = try XCTUnwrap(ProjectDefaultAccountsPresentation.provenance(standIn: roomiest))
            .components(separatedBy: "\n")
        XCTAssertEqual(standIn.count, 3, "\(standIn)")
        XCTAssertEqual(standIn.first, L10n.format("%@'s accounts", "Sonda"))
        XCTAssertTrue(standIn[1].hasPrefix(L10n.format("Skipped %@", "")), standIn[1])
        XCTAssertEqual(standIn.last, L10n.format("The most room of %@'s accounts", "Sonda"))
        let everythingSpent = ProjectAccountOrder.Resolution(
            entries: [.init(accountID: sonda01, state: .spent(until: nil, cause: .provider))],
            chosen: sonda01, source: .company(sonda)
        )
        XCTAssertEqual(
            ProjectDefaultAccountsPresentation.provenance(everythingSpent),
            L10n.format("Every one of %@'s accounts is out; this one returns first", "Sonda")
        )
        XCTAssertEqual(
            ProjectDefaultAccountsPresentation.provenance(.init(
                entries: [.init(accountID: sonda01, state: .usable)], chosen: sonda01
            )),
            L10n.string("Project default"),
            "a project's own list keeps its words"
        )
    }
}
