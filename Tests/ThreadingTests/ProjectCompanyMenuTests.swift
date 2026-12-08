import XCTest
@testable import Threading

/// The project row's **Company** submenu: which rows it offers, which is checked, and what a
/// choice is stored as.
///
/// The menu is a value built from the project, the companies and the automatic answer, so every
/// state is asserted on values. One case drives the real sidebar, with companies switched on in
/// the hosted test's own preferences, to show the submenu takes the place of Default Accounts…
/// there and gives it back when they are off.
@MainActor
final class ProjectCompanyMenuTests: HostedStoreTestCase {

    private let sonda = Company(name: "Sonda", members: [CompanyFixture.id("claude-sonda-01")])
    private let rinda = Company(name: "Rinda", members: [CompanyFixture.id("claude-rinda01")])

    private var chosen: [ProjectCompanyChoice?] = []
    private var openedCustomList = 0
    private var openedCompanies = 0

    private var actions: ProjectCompanyMenu.Actions {
        ProjectCompanyMenu.Actions(
            choose: { [weak self] in self?.chosen.append($0) },
            openCustomList: { [weak self] in self?.openedCustomList += 1 },
            openCompanies: { [weak self] in self?.openedCompanies += 1 }
        )
    }

    private func project(choice: ProjectCompanyChoice? = nil, defaultAccounts: [AccountID]? = nil) -> Project {
        var project = Project(name: "sonda-feature", folderURL: URL(fileURLWithPath: "/work/sonda-feature"))
        project.company = choice
        project.defaultAccounts = defaultAccounts
        return project
    }

    private func entries(
        _ project: Project,
        automatic: ProjectCompanyResolution.Answer = .undecided
    ) -> [ThemedMenuItem] {
        ProjectCompanyMenu.entries(
            for: project,
            companies: [sonda, rinda],
            automatic: automatic,
            actions: actions
        ).compactMap(\.item)
    }

    private func checked(_ items: [ThemedMenuItem]) -> [String] {
        items.filter(\.isSelected).map(\.title)
    }

    // MARK: - The Rows

    func testTheMenuOffersAutomaticEachCompanyByNameNoCompanyAndTheList() {
        let items = entries(project(), automatic: .init(company: sonda, source: .repository))
        XCTAssertEqual(items.map(\.title), [
            L10n.string("Automatic"), "Rinda", "Sonda", L10n.string("No Company"),
            L10n.string("Custom List…"), L10n.string("Edit Companies…")
        ])
        XCTAssertEqual(items[0].titleDetail, "Sonda", "Automatic names what it follows, as a quiet word")
        XCTAssertEqual(items[0].help, L10n.string("Follows another checkout of its repository."))
        XCTAssertFalse(items[0].title.contains("·"), "one fact per label")
        XCTAssertEqual(
            items[4].representedValue as? String, AppCommands.ID.projectDefaultAccounts,
            "Custom List… is the Default Accounts command, shortcut and all"
        )

        let plain = entries(project())
        XCTAssertNil(plain[0].titleDetail, "nothing to follow is plain Automatic")
    }

    func testTheCheckmarkReadsWhatTheProjectSaid() {
        let deleted = CompanyID()
        let cases: [(name: String, project: Project, checked: [String])] = [
            ("inherited", project(), [L10n.string("Automatic")]),
            ("explicit", project(choice: .company(rinda.id)), ["Rinda"]),
            ("explicitly none", project(choice: .noCompany), [L10n.string("No Company")]),
            ("a company deleted since", project(choice: .company(deleted)), [L10n.string("No Company")]),
            (
                "its own list beside its company",
                project(choice: .company(sonda.id), defaultAccounts: [CompanyFixture.id("claude-sonda-01")]),
                ["Sonda", L10n.string("Custom List…")]
            )
        ]
        for testCase in cases {
            XCTAssertEqual(
                checked(entries(testCase.project, automatic: .init(company: sonda, source: .repository))),
                testCase.checked,
                testCase.name
            )
        }
    }

    func testEachRowAsksForItsOwnAnswer() throws {
        let items = entries(project(), automatic: .init(company: sonda, source: .repository))
        for item in items { try XCTUnwrap(item.onChoose, item.title)() }
        XCTAssertEqual(chosen, [nil, .company(rinda.id), .company(sonda.id), .noCompany])
        XCTAssertEqual(openedCustomList, 1)
        XCTAssertEqual(openedCompanies, 1)
    }

    // MARK: - What Is Stored

    func testAChoiceTheProjectWouldFollowAnywayIsStoredAsNothing() {
        let followingSonda = ProjectCompanyResolution.Answer(company: sonda, source: .repository)
        XCTAssertNil(ProjectCompanyMenu.storedChoice(nil, automatic: followingSonda))
        XCTAssertNil(
            ProjectCompanyMenu.storedChoice(.company(sonda.id), automatic: followingSonda),
            "choosing what it follows keeps it following its repository"
        )
        XCTAssertEqual(ProjectCompanyMenu.storedChoice(.company(rinda.id), automatic: followingSonda), .company(rinda.id))
        XCTAssertEqual(ProjectCompanyMenu.storedChoice(.noCompany, automatic: followingSonda), .noCompany)

        XCTAssertNil(
            ProjectCompanyMenu.storedChoice(.noCompany, automatic: .undecided),
            "no company where it would follow none is nothing to say"
        )
        XCTAssertEqual(ProjectCompanyMenu.storedChoice(.company(sonda.id), automatic: .undecided), .company(sonda.id))
    }

    // MARK: - In The Sidebar

    func testTheProjectRowSwapsDefaultAccountsForCompanyOnlyWhileCompaniesAreOn() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("project-company-menu-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertNotNil(ProjectStore.shared.addProject(folderURL: folder))
        let wasOn = CompanySettings.isEnabled
        defer { CompanySettings.isEnabled = wasOn }

        let controller = ProjectSidebarViewController()
        controller.view.frame = NSRect(x: 0, y: 0, width: 320, height: 480)
        controller.view.layoutSubtreeIfNeeded()
        controller.mountInitialTreeIfNeeded()

        CompanySettings.isEnabled = false
        let off = controller.projectMenuEntries(row: 0).compactMap(\.item)
        let defaultAccounts = try XCTUnwrap(off.first { $0.title == L10n.string("Default Accounts…") })
        XCTAssertEqual(defaultAccounts.representedValue as? String, AppCommands.ID.projectDefaultAccounts)
        XCTAssertNil(off.first { $0.title == L10n.string("Company") }, "off, the menu is exactly as before")

        CompanySettings.isEnabled = true
        let on = controller.projectMenuEntries(row: 0).compactMap(\.item)
        XCTAssertNil(on.first { $0.title == L10n.string("Default Accounts…") })
        let company = try XCTUnwrap(on.first { $0.title == L10n.string("Company") })
        let rows = try XCTUnwrap(company.submenu).compactMap(\.item)
        XCTAssertEqual(rows.first?.title, L10n.string("Automatic"))
        XCTAssertEqual(rows.first?.isSelected, true, "a new project follows")
        XCTAssertEqual(
            Array(rows.suffix(3)).map(\.title),
            [L10n.string("No Company"), L10n.string("Custom List…"), L10n.string("Edit Companies…")]
        )
    }
}
