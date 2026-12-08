import XCTest
@testable import Threading

/// The company edits that reach past one record: names nobody else has, deleting a company with
/// the project choices that named it, turning a suggestion into a company, and every project's
/// company resolved at once.
///
/// Companies live in a store over a suite of this test's own and a notification center of its own;
/// projects in a store over a directory of its own. Nothing reaches the developer's defaults or
/// the hosted store, which the class still inherits the teardown of.
@MainActor
final class CompanyEditingTests: HostedStoreTestCase {

    private var suiteName = ""
    private var defaults: UserDefaults!
    private var companies: CompanyStore!
    private var directory: URL!
    private var manager: StateManager?

    private let sonda01 = CompanyFixture.id("claude-sonda-01")
    private let sonda02 = CompanyFixture.id("claude-sonda-02")
    private let sondaCodex = CompanyFixture.id("codex-sondacodex", .codex)
    private let rinda01 = CompanyFixture.id("claude-rinda01")

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "CompanyEditingTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        companies = CompanyStore(defaults: defaults, notificationCenter: NotificationCenter())
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("company-editing-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        manager?.closeDatabase()
        defaults?.removePersistentDomain(forName: suiteName)
        if let directory { try? FileManager.default.removeItem(at: directory) }
        try await super.tearDown()
    }

    /// A project store of this test's own, holding `projects`.
    private func projectStore(_ projects: [Project]) -> ProjectStore {
        let manager = StateManager(appSupportDirectory: directory)
        self.manager = manager
        XCTAssertTrue(manager.saveProjectsState(ProjectsState(projects: projects)))
        return ProjectStore(stateManager: manager)
    }

    private func project(
        _ name: String,
        folder: String,
        repository: String? = nil,
        choice: ProjectCompanyChoice? = nil,
        defaultAccounts: [AccountID]? = nil
    ) -> Project {
        var project = Project(name: name, folderURL: URL(fileURLWithPath: folder))
        project.lastKnownRepositoryIdentity = repository
        project.company = choice
        project.defaultAccounts = defaultAccounts
        return project
    }

    // MARK: - Names

    func testANameAnotherCompanyHasIsRefusedWhateverItsCaseAccentsOrWidth() throws {
        let sonda = try XCTUnwrap(companies.create(named: "Sonda"))
        let rinda = try XCTUnwrap(companies.create(named: "Rinda"))

        for taken in ["Sonda", "sonda", " SONDA ", "Sondá", "Ｓｏｎｄａ"] {
            XCTAssertEqual(companies.nameProblem(taken), .taken, taken)
            XCTAssertNil(companies.create(named: taken), "\(taken) made a second Sonda")
            XCTAssertEqual(companies.rename(rinda.id, to: taken), .refused, taken)
        }
        XCTAssertEqual(companies.nameProblem("  \n "), .empty)
        XCTAssertNil(companies.nameProblem("Sonda AB"))
        XCTAssertEqual(companies.companies.map(\.name), ["Sonda", "Rinda"], "a refusal changed nothing")

        // A company may take its own name again, in another case: that is no second company.
        XCTAssertNil(companies.nameProblem("SONDA", renaming: sonda.id))
        XCTAssertEqual(companies.rename(sonda.id, to: "SONDA"), .applied)
        XCTAssertEqual(companies.company(withID: sonda.id)?.name, "SONDA")
    }

    func testANewCompanyIsNamedSoNoCompanyHasItsName() throws {
        XCTAssertEqual(CompanyEditing.defaultName(among: []), L10n.string("New Company"))

        let first = try XCTUnwrap(CompanyEditing.createNew(in: companies))
        let second = try XCTUnwrap(CompanyEditing.createNew(in: companies))
        let third = try XCTUnwrap(CompanyEditing.createNew(in: companies))
        XCTAssertEqual(
            [first, second, third].map(\.name),
            [L10n.string("New Company"), L10n.format("New Company %lld", Int64(2)), L10n.format("New Company %lld", Int64(3))]
        )

        // A gap is filled first, and a name taken in another case counts as taken.
        XCTAssertEqual(companies.delete(second.id), .applied)
        XCTAssertEqual(CompanyEditing.defaultName(among: companies.companies), L10n.format("New Company %lld", Int64(2)))
        XCTAssertEqual(companies.rename(first.id, to: L10n.string("New Company").lowercased()), .applied)
        XCTAssertEqual(CompanyEditing.defaultName(among: companies.companies), L10n.format("New Company %lld", Int64(2)))
        XCTAssertEqual(
            CompanyEditing.createNew(in: companies, members: [sonda01])?.members, [sonda01],
            "a new company can start with the login it was made from"
        )
    }

    // MARK: - Deleting

    func testDeletingACompanyReturnsItsLoginsAndThePlacesThatChoseIt() throws {
        let sonda = try XCTUnwrap(companies.create(named: "Sonda", members: [sonda01, sondaCodex]))
        let rinda = try XCTUnwrap(companies.create(named: "Rinda", members: [rinda01]))
        let repository = "/work/sonda/.git"
        let main = project("sonda", folder: "/work/sonda", repository: repository, choice: .company(sonda.id))
        let worktree = project("feature", folder: "/work/sonda-worktrees/feature", repository: repository)
        let none = project("scratch", folder: "/work/scratch", choice: .noCompany)
        let other = project("rinda", folder: "/work/rinda", choice: .company(rinda.id))
        let store = projectStore([main, worktree, none, other])
        XCTAssertEqual(
            ProjectCompanyResolution.answer(forProjectID: worktree.id, in: store, isEnabled: true, companies: companies.companies).company?.id,
            sonda.id
        )

        XCTAssertEqual(CompanyEditing.delete(sonda.id, companies: companies, projects: store), .applied)

        XCTAssertNil(companies.company(withID: sonda.id))
        XCTAssertNil(companies.company(for: sonda01), "its logins belong to no company")
        XCTAssertNil(companies.company(for: sondaCodex))
        XCTAssertEqual(companies.company(for: rinda01)?.id, rinda.id, "another company keeps its logins")
        XCTAssertNil(store.project(withID: main.id)?.company, "the project that chose it is automatic again")
        XCTAssertEqual(store.project(withID: none.id)?.company, .noCompany, "another choice is left alone")
        XCTAssertEqual(store.project(withID: other.id)?.company, .company(rinda.id))
        XCTAssertEqual(
            ProjectCompanyResolution.answer(forProjectID: worktree.id, in: store, isEnabled: true, companies: companies.companies),
            .undecided,
            "a worktree that followed it follows nothing now"
        )
        XCTAssertEqual(CompanyEditing.delete(sonda.id, companies: companies, projects: store), .notFound)
    }

    // MARK: - Suggestions

    func testCreatingASuggestionMakesTheCompanyOrJoinsTheOneOfTheSameFamily() throws {
        let logins = [
            CompanyFixture.account(.claude, .named("rinda01"), "rinda01"),
            CompanyFixture.account(.claude, .named("rinda02"), "rinda02"),
            CompanyFixture.account(.codex, .named("rinda-ventures"), "Rinda Ventures")
        ]
        let suggestion = try XCTUnwrap(CompanySuggestions.suggestions(for: logins, companies: []).first)
        let rinda = try XCTUnwrap(CompanyEditing.adopt(suggestion, in: companies))
        XCTAssertEqual(rinda.name, "Rinda")
        XCTAssertEqual(rinda.members, suggestion.members, "the logins in the order the suggestion lists them")
        XCTAssertEqual(Set(rinda.members), Set(logins.map(\.id)))
        XCTAssertTrue(rinda.switchesOnLimit, "a company made from a suggestion is a new company like any other")

        // Two more logins of the family, after the company exists: they join it.
        let later = [
            CompanyFixture.account(.claude, .named("rinda03"), "rinda03"),
            CompanyFixture.account(.claude, .named("rinda04"), "rinda04")
        ]
        let joining = try XCTUnwrap(CompanySuggestions.suggestions(for: later, companies: companies.companies).first)
        XCTAssertEqual(joining.existingCompanyID, rinda.id)
        XCTAssertEqual(CompanyEditing.adopt(joining, in: companies)?.id, rinda.id)
        XCTAssertEqual(companies.companies.count, 1, "no second Rinda")
        XCTAssertEqual(
            companies.company(withID: rinda.id)?.members,
            suggestion.members + joining.members,
            "the newcomers join after the company's own, which keep their order"
        )
    }

    // MARK: - Every Project At Once

    func testResolvingEveryProjectAtOnceAgreesWithResolvingEachAlone() throws {
        let sonda = Company(name: "Sonda", members: [sonda01, sondaCodex])
        let rinda = Company(name: "Rinda", members: [rinda01])
        let repository = "/work/sonda/.git"
        let other = "/work/other/.git"
        let deleted = CompanyID()
        let projects = [
            project("sonda", folder: "/work/sonda", repository: repository, choice: .company(sonda.id)),
            project("feature", folder: "/work/sonda-worktrees/feature", repository: repository),
            project("hotfix", folder: "/work/sonda-worktrees/hotfix", repository: repository, choice: .company(rinda.id)),
            project("listed", folder: "/work/sonda-worktrees/listed", repository: repository, defaultAccounts: [rinda01]),
            project("other", folder: "/work/other", repository: other, defaultAccounts: [sonda02, sonda01]),
            project("other-feature", folder: "/work/other-worktrees/feature", repository: other),
            project("lone", folder: "/work/lone", defaultAccounts: [rinda01]),
            project("gone", folder: "/work/gone", choice: .company(deleted)),
            project("none", folder: "/work/none", choice: .noCompany),
            project("nothing", folder: "/work/nothing")
        ]
        let all = ProjectCompanyResolution.resolveAll(projects, companies: [sonda, rinda], isEnabled: true)
        XCTAssertEqual(all.count, projects.count)
        for project in projects {
            XCTAssertEqual(
                all[project.id],
                ProjectCompanyResolution.resolve(project, among: projects, companies: [sonda, rinda], isEnabled: true),
                project.name
            )
        }
        XCTAssertEqual(all[projects[1].id]?.source, .repository, "the fixture exercises inheritance")

        let off = ProjectCompanyResolution.resolveAll(projects, companies: [sonda, rinda], isEnabled: false)
        XCTAssertTrue(off.values.allSatisfy { $0 == .undecided })
    }
}
