import XCTest
@testable import Threading

/// Which company a project's work belongs to, and which fact said so.
///
/// The chain is asserted as a pure function over values. The store round trip and the
/// `@MainActor` conveniences run over a store of this test's own, never `ProjectStore.shared`;
/// the class still inherits the hosted-store teardown so nothing could outlive it if one did.
@MainActor
final class ProjectCompanyResolutionTests: HostedStoreTestCase {

    // MARK: - Fixtures

    private let sonda01 = CompanyFixture.id("claude-sonda-01")
    private let sondaCodex = CompanyFixture.id("codex-sondacodex", .codex)
    private let rinda01 = CompanyFixture.id("claude-rinda01")
    private let personal = CompanyFixture.id("claude-vlundborg")

    private lazy var sonda = Company(name: "Sonda", members: [sonda01, sondaCodex])
    private lazy var rinda = Company(name: "Rinda", members: [rinda01])
    private lazy var companies = [sonda, rinda]

    /// One repository, its main working tree and two linked worktrees, the way their identities
    /// are recorded.
    private static let repository = "/work/sonda/.git"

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

    private func main(choice: ProjectCompanyChoice? = nil, defaultAccounts: [AccountID]? = nil) -> Project {
        project("sonda", folder: "/work/sonda", repository: Self.repository, choice: choice, defaultAccounts: defaultAccounts)
    }

    private func worktree(
        _ name: String,
        choice: ProjectCompanyChoice? = nil,
        defaultAccounts: [AccountID]? = nil
    ) -> Project {
        project(name, folder: "/work/sonda-worktrees/\(name)", repository: Self.repository,
                choice: choice, defaultAccounts: defaultAccounts)
    }

    private func answer(_ company: Company?, _ source: ProjectCompanySource) -> ProjectCompanyResolution.Answer {
        ProjectCompanyResolution.Answer(company: company, source: source)
    }

    // MARK: - The Chain

    func testEachSourceInTurnAndTheNarrowestWins() {
        let deleted = CompanyID()
        let cases: [(name: String, project: Project, others: [Project], expected: ProjectCompanyResolution.Answer)] = [
            (
                "the project's own company",
                main(choice: .company(sonda.id)), [], answer(sonda, .explicit)
            ),
            (
                "the project's own no company beats its list and its repository",
                worktree("feature", choice: .noCompany, defaultAccounts: [sonda01]),
                [main(choice: .company(sonda.id))], answer(nil, .explicit)
            ),
            (
                "a chosen company deleted since is no company, never a guess",
                worktree("feature", choice: .company(deleted), defaultAccounts: [rinda01]),
                [main(choice: .company(sonda.id))], answer(nil, .explicit)
            ),
            (
                "a worktree follows its main checkout's choice",
                worktree("feature"), [main(choice: .company(sonda.id))], answer(sonda, .repository)
            ),
            (
                "a worktree follows the company of its main checkout's list",
                worktree("feature"), [main(defaultAccounts: [rinda01, personal])], answer(rinda, .repository)
            ),
            (
                "the repository comes before the worktree's own list",
                worktree("feature", defaultAccounts: [rinda01]),
                [main(choice: .company(sonda.id))], answer(sonda, .repository)
            ),
            (
                "checkouts that disagree yield to the main working tree",
                worktree("feature"),
                [worktree("hotfix", choice: .company(rinda.id)), main(choice: .company(sonda.id))],
                answer(sonda, .repository)
            ),
            (
                "checkouts that disagree without the main working tree decide nothing",
                worktree("feature", defaultAccounts: [rinda01]),
                [worktree("hotfix", choice: .company(sonda.id)), worktree("spike", choice: .company(rinda.id)), main()],
                answer(rinda, .defaultAccounts)
            ),
            (
                "the main checkout's no company is inherited as one",
                worktree("feature", defaultAccounts: [sonda01]), [main(choice: .noCompany)], answer(nil, .repository)
            ),
            (
                "a checkout's deleted company passes on as no company",
                worktree("feature"), [main(choice: .company(deleted))], answer(nil, .repository)
            ),
            (
                "checkouts with nothing of their own lend each other nothing",
                worktree("feature"), [worktree("hotfix"), main()], answer(nil, .none)
            ),
            (
                "another repository is no source",
                worktree("feature"),
                [project("rinda", folder: "/work/rinda", repository: "/work/rinda/.git", choice: .company(rinda.id))],
                answer(nil, .none)
            ),
            (
                "every company login of the list in one company, logins in none not objecting",
                project("scratch", folder: "/work/scratch", defaultAccounts: [personal, sondaCodex, sonda01]),
                [], answer(sonda, .defaultAccounts)
            ),
            (
                "a list split across companies names none",
                project("scratch", folder: "/work/scratch", defaultAccounts: [sonda01, rinda01]),
                [], answer(nil, .none)
            ),
            (
                "a list of logins in no company names none",
                project("scratch", folder: "/work/scratch", defaultAccounts: [personal]),
                [], answer(nil, .none)
            ),
            (
                "nothing at all",
                project("scratch", folder: "/work/scratch"), [], answer(nil, .none)
            )
        ]
        for testCase in cases {
            XCTAssertEqual(
                ProjectCompanyResolution.resolve(
                    testCase.project,
                    among: testCase.others + [testCase.project],
                    companies: companies,
                    isEnabled: true
                ),
                testCase.expected,
                testCase.name
            )
        }
    }

    func testSwitchedOffEveryProjectResolvesToNone() {
        let explicit = main(choice: .company(sonda.id))
        let inheriting = worktree("feature")
        let listed = project("scratch", folder: "/work/scratch", defaultAccounts: [sonda01])

        for project in [explicit, inheriting, listed] {
            XCTAssertEqual(
                ProjectCompanyResolution.resolve(
                    project, among: [explicit, inheriting, listed], companies: companies, isEnabled: false
                ),
                .undecided
            )
        }
    }

    // MARK: - The Main Working Tree, From Stored Facts

    func testTheStoredMainWorkingTreeRuleReadsOnlyTheRecordedIdentity() {
        let cases: [(folder: String, identity: String?, isMain: Bool)] = [
            ("/work/sonda", "/work/sonda/.git", true),
            ("/work/sonda/", "/work/sonda/.git", true),
            ("/work/sonda-worktrees/feature", "/work/sonda/.git", false),
            ("/work/sonda/packages/api", "/work/sonda/.git", false),
            ("/work/parent/module", "/work/parent/.git/modules/module", false),
            ("/work/sonda", nil, false)
        ]
        for testCase in cases {
            XCTAssertEqual(
                GitInfo.isMainWorkingTree(folderPath: testCase.folder, repositoryIdentity: testCase.identity),
                testCase.isMain,
                "\(testCase.folder) recorded as \(testCase.identity ?? "nothing")"
            )
        }
    }

    func testTheStoredRuleAgreesWithGitForACheckoutItsWorktreeAndAFolderInside() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("project-company-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let main = root.appendingPathComponent("sonda", isDirectory: true)
        let worktree = root.appendingPathComponent("feature", isDirectory: true)
        let package = main.appendingPathComponent("packages/api", isDirectory: true)
        let gitDirectory = main.appendingPathComponent(".git", isDirectory: true)
        try FileManager.default.createDirectory(
            at: gitDirectory.appendingPathComponent("worktrees/feature", isDirectory: true),
            withIntermediateDirectories: true
        )
        try "ref: refs/heads/main\n".write(
            to: gitDirectory.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8
        )
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        try "gitdir: \(gitDirectory.path)/worktrees/feature\n".write(
            to: worktree.appendingPathComponent(".git"), atomically: true, encoding: .utf8
        )
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)

        for folder in [main, worktree, package] {
            let path = ProjectDirectory.canonicalURL(folder).path
            let identity = GitInfo.repositoryIdentity(for: path)
            XCTAssertNotNil(identity, path)
            XCTAssertEqual(
                GitInfo.isMainWorkingTree(folderPath: path, repositoryIdentity: identity),
                GitInfo.isMainWorkingTree(path),
                path
            )
        }
        XCTAssertTrue(GitInfo.isMainWorkingTree(ProjectDirectory.canonicalURL(main).path))
    }

    // MARK: - Stored On The Project

    func testTheChoiceIsStoredInThePayloadAndAnUnreadableOneIsNoChoice() throws {
        var project = self.project("sonda", folder: "/work/sonda")
        for choice in [ProjectCompanyChoice.company(sonda.id), .noCompany] {
            project.company = choice
            let decoded = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
            XCTAssertEqual(decoded.company, choice)
        }

        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(project)) as? [String: Any]
        )
        XCTAssertEqual(object["company"] as? String, "none")
        project.company = .company(sonda.id)
        object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(project)) as? [String: Any]
        )
        XCTAssertEqual(object["company"] as? String, sonda.id.uuidString)

        let unreadableValues: [Any] = ["a-company-from-the-future", 42, ["id": "x"]]
        for unreadable in unreadableValues {
            object["company"] = unreadable
            let read = try JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: object))
            XCTAssertNil(read.company, "\(unreadable) reads as automatic and never costs the checkout")
            XCTAssertEqual(read.name, "sonda")
        }
        object.removeValue(forKey: "company")
        let older = try JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(older.company, "a project written before companies is automatic")

        project.company = nil
        let automatic = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(project)) as? [String: Any]
        )
        XCTAssertNil(automatic["company"], "automatic writes nothing, so an older payload is unchanged")
    }

    func testTheStoreWritesTheChoiceAndTheConveniencesReadIt() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("project-company-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let main = self.main(defaultAccounts: [rinda01])
        let feature = worktree("feature")
        let manager = StateManager(appSupportDirectory: directory)
        defer { manager.closeDatabase() }
        XCTAssertTrue(manager.saveProjectsState(ProjectsState(projects: [main, feature])))
        let store = ProjectStore(stateManager: manager)
        let companies = self.companies

        func resolved(_ id: ProjectID, enabled: Bool = true) -> ProjectCompanyResolution.Answer {
            ProjectCompanyResolution.answer(forProjectID: id, in: store, isEnabled: enabled, companies: companies)
        }

        XCTAssertEqual(resolved(feature.id), answer(rinda, .repository))
        XCTAssertEqual(store.setCompany(.company(sonda.id), forProjectID: main.id), .applied)
        XCTAssertEqual(store.setCompany(.company(sonda.id), forProjectID: main.id), .unchanged)
        XCTAssertEqual(store.setCompany(.noCompany, forProjectID: ProjectID()), .targetNotFound)
        XCTAssertEqual(resolved(main.id), answer(sonda, .explicit))
        XCTAssertEqual(resolved(feature.id), answer(sonda, .repository))
        XCTAssertEqual(
            ProjectCompanyResolution.automaticAnswer(
                forProjectID: main.id, in: store, isEnabled: true, companies: companies
            ),
            answer(rinda, .defaultAccounts),
            "what Automatic would say, beside the explicit choice"
        )
        XCTAssertEqual(resolved(main.id, enabled: false), .undecided)
        XCTAssertEqual(resolved(ProjectID()), .undecided)

        manager.closeDatabase()
        let reopenedManager = StateManager(appSupportDirectory: directory)
        defer { reopenedManager.closeDatabase() }
        let reopened = ProjectStore(stateManager: reopenedManager)
        XCTAssertEqual(reopened.project(withID: main.id)?.company, .company(sonda.id))
        XCTAssertEqual(reopened.setCompany(nil, forProjectID: main.id), .applied)
        XCTAssertNil(reopened.project(withID: main.id)?.company)
    }
}
