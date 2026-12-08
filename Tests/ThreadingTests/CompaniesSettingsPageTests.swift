import XCTest
@testable import Threading

/// Settings ▸ Companies, driven through the controls a person presses.
///
/// The logins and their readings are stated rather than discovered or fetched; the companies live
/// in a store over a suite of this test's own and a notification center of its own, and the
/// projects in a store over a directory of its own, so nothing reaches the developer's defaults,
/// the account lists live in the host, or the hosted project store.
///
/// The rows are the All Accounts fleet's (`AccountUsageFleetRowView`), so what a row prints about
/// a reading is the fleet's to test; these test what the page adds: the switch, the cards in name
/// order, the Next chat markers, the controls, the projects and how each got there, the
/// suggestions, the logins in no company, names nobody else has, and columns shared across cards.
@MainActor
final class CompaniesSettingsPageTests: HostedStoreTestCase {

    // MARK: - Fixture

    private enum Render {
        static var directory: URL {
            if let override = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"],
               !override.isEmpty {
                return URL(fileURLWithPath: override)
            }
            return URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("ThreadingRenders", isDirectory: true)
        }
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var center: NotificationCenter!
    private var companies: CompanyStore!
    private var directory: URL!
    private var manager: StateManager?
    private var projects: ProjectStore!
    private var isOn = true
    private var refreshed: [AccountID] = []

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "CompaniesSettingsPageTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        center = NotificationCenter()
        companies = CompanyStore(defaults: defaults, notificationCenter: center)
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("companies-page-\(UUID().uuidString)", isDirectory: true)
        isOn = true
        refreshed = []
    }

    override func tearDown() async throws {
        manager?.closeDatabase()
        defaults?.removePersistentDomain(forName: suiteName)
        if let directory { try? FileManager.default.removeItem(at: directory) }
        try await super.tearDown()
    }

    private static func account(
        _ provider: AgentKind,
        _ handle: String,
        _ name: String,
        isEnabled: Bool = true
    ) -> AgentAccount {
        AgentAccount(
            provider: provider,
            handle: .named(handle),
            configPath: "/nonexistent/\(handle)",
            displayName: name,
            isEnabled: isEnabled,
            presentationNameIsResolved: true
        )
    }

    /// The approved mockup's logins.
    private let logins: [AgentAccount] = [
        account(.claude, "sonda01", "Sonda01"),
        account(.claude, "sonda02", "Sonda02"),
        account(.claude, "sonda03", "Sonda03"),
        account(.codex, "sondacodex", "SondaCodex"),
        account(.claude, "rinda01", "rinda01"),
        account(.claude, "rinda02", "rinda02"),
        account(.claude, "daniel", "Daniel Block"),
        account(.claude, "gmail", "everlof@gmail.com"),
        account(.codex, "david", "David"),
        account(.codex, "everlof", "Everlof")
    ]

    private func id(_ handle: String) -> AccountID {
        logins.first { $0.handle.name == handle }!.id
    }

    // MARK: - Readings

    private func usage(_ windows: [AccountUsage.Window], fable: Double? = nil) -> AccountUsageReading {
        var usage = AccountUsage(windows: windows, planLabel: "Max", observedAt: now, source: .api)
        if let fable {
            usage.modelWindows = [AccountUsage.Window(
                id: "Fable",
                label: "Weekly · Fable",
                fraction: fable,
                resetsAt: now.addingTimeInterval(2 * 86_400 + 4 * 3_600),
                windowDuration: UsageDefaults.sevenDaySeconds,
                scopeName: "Fable"
            )]
        }
        return .current(usage)
    }

    private func fiveHour(_ fraction: Double, resetsIn: TimeInterval = 4 * 3_600) -> AccountUsage.Window {
        AccountUsage.Window(
            id: UsageDefaults.fiveHourWindowID,
            label: UsageDefaults.fiveHourLabel,
            fraction: fraction,
            resetsAt: now.addingTimeInterval(resetsIn),
            windowDuration: UsageDefaults.fiveHourSeconds
        )
    }

    private func weekly(_ fraction: Double, resetsIn: TimeInterval = 3 * 86_400 + 7_200) -> AccountUsage.Window {
        AccountUsage.Window(
            id: UsageDefaults.weeklyWindowID,
            label: UsageDefaults.weeklyLabel,
            fraction: fraction,
            resetsAt: now.addingTimeInterval(resetsIn),
            windowDuration: UsageDefaults.sevenDaySeconds
        )
    }

    /// Readings that put every state a row has on screen: room, a week spent, five hours spent,
    /// a model's week spent, and the codex logins.
    private var readings: [AccountID: AccountUsageReading] {
        [
            id("sonda01"): usage([fiveHour(0.34, resetsIn: 3 * 3_600), weekly(0.58)], fable: 1.0),
            id("sonda02"): usage([fiveHour(0.12, resetsIn: 2 * 3_600), weekly(0.31)], fable: 0.44),
            id("sonda03"): usage([fiveHour(1.0, resetsIn: 42 * 60), weekly(0.66)], fable: 0.71),
            id("sondacodex"): usage([fiveHour(0.12, resetsIn: 3 * 3_600), weekly(0.40)]),
            id("rinda01"): usage([fiveHour(0.55), weekly(0.78)]),
            id("rinda02"): usage([fiveHour(1.0, resetsIn: 3 * 3_600 + 10 * 60), weekly(0.49)]),
            id("daniel"): usage([fiveHour(0.08), weekly(0.22)]),
            id("gmail"): usage([fiveHour(0.20, resetsIn: 3 * 3_600), weekly(1.0, resetsIn: 2 * 86_400 + 4 * 3_600)]),
            id("david"): usage([fiveHour(0.0), weekly(0.05)]),
            id("everlof"): usage([fiveHour(0.30), weekly(0.61)])
        ]
    }

    // MARK: - Projects

    private static let sondaRepository = "/work/sonda/.git"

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

    private func worktree(_ name: String) -> Project {
        project(name, folder: "/work/sonda-worktrees/\(name)", repository: Self.sondaRepository)
    }

    private func makeProjectStore(_ list: [Project]) -> ProjectStore {
        let manager = StateManager(appSupportDirectory: directory)
        self.manager = manager
        XCTAssertTrue(manager.saveProjectsState(ProjectsState(projects: list)))
        let store = ProjectStore(stateManager: manager)
        projects = store
        return store
    }

    /// A page over this test's stores, with `logins` standing in for discovery and `readings`
    /// for the usage service. Nothing is fetched.
    private func makePage(
        logins: [AgentAccount]? = nil,
        readings: [AccountID: AccountUsageReading]? = nil,
        projects list: [Project] = []
    ) -> CompaniesPreferencesViewController {
        let logins = logins ?? self.logins
        let readings = readings ?? self.readings
        let now = now
        let page = CompaniesPreferencesViewController(
            companyStore: companies,
            projectStore: projects ?? makeProjectStore(list),
            enabledSwitch: .init(
                isOn: { [weak self] in self?.isOn ?? false },
                set: { [weak self] in self?.isOn = $0 }
            ),
            accountsProvider: { logins },
            readingProvider: { readings[$0] ?? .notFetched },
            refreshProvider: { [weak self] in self?.refreshed.append($0.id) },
            limitsProvider: { _ in [] },
            nowProvider: { now },
            notificationCenter: center
        )
        _ = page.view
        return page
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { descendants(of: $0) }
    }

    private func words(in view: NSView) -> [String] {
        descendants(of: view).compactMap { ($0 as? NSTextField)?.stringValue }
    }

    private func control<T: NSView>(_ identifier: String, in view: NSView, as type: T.Type = T.self) throws -> T {
        try XCTUnwrap(
            descendants(of: view).compactMap { $0 as? T }.first { $0.accessibilityIdentifier() == identifier },
            "no \(T.self) \(identifier)"
        )
    }

    /// The same lookup without the failure, for asserting a control is absent.
    private func find<T: NSView>(_ identifier: String, in view: NSView, as type: T.Type = T.self) -> T? {
        descendants(of: view).compactMap { $0 as? T }.first { $0.accessibilityIdentifier() == identifier }
    }

    private func press(_ identifier: String, in view: NSView) throws {
        try XCTUnwrap(control(identifier, in: view, as: ThemedIconButton.self).onPress)()
    }

    /// An unshown window parked off every display, wide enough for the Settings canvas, so the
    /// keyboard and layout questions have a window to ask.
    private func parkedWindow(holding view: NSView, height: CGFloat = 2_400) -> NSWindow {
        let size = NSSize(width: SettingsUIDefaults.pageWidth + Design.Spacing.large * 2, height: height)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let host = NSView(frame: NSRect(origin: .zero, size: size))
        window.contentView = host
        SettingsUI.install(page: view, in: host)
        host.layoutSubtreeIfNeeded()
        return window
    }

    // MARK: - The Switch

    func testSwitchedOffThePageIsTheSwitchAloneAndForgetsNothing() throws {
        let sonda = try XCTUnwrap(companies.create(named: "Sonda", members: [id("sonda01"), id("sonda02")]))
        isOn = false
        let page = makePage()

        XCTAssertFalse(page.model.isEnabled)
        XCTAssertTrue(page.contentForTesting.isHidden, "off, nothing but the switch")
        XCTAssertTrue(descendants(of: page.view).compactMap { $0 as? AccountUsageFleetRowView }.isEmpty)
        let toggle = try control("companies.switch", in: page.view, as: ThemedToggle.self)
        XCTAssertEqual(toggle.state, .off)
        XCTAssertTrue(try control("companies.new", in: page.view, as: ThemedButton.self).isHidden)
        XCTAssertTrue(words(in: page.view).contains(L10n.string("Group accounts by company")))
        XCTAssertEqual(companies.company(withID: sonda.id)?.members.count, 2, "off forgets nothing")

        XCTAssertTrue(toggle.accessibilityPerformPress())
        XCTAssertTrue(isOn)
        XCTAssertFalse(page.contentForTesting.isHidden)
        XCTAssertEqual(page.model.cards.map(\.company.id), [sonda.id])
        XCTAssertFalse(try control("companies.new", in: page.view, as: ThemedButton.self).isHidden)
    }

    func testThePageStandsRightAfterAgentsAndAccountsAndItsSwitchCanBeFound() throws {
        let ids = SettingsPages.builtIn.map(\.id)
        let accounts = try XCTUnwrap(ids.firstIndex(of: SettingsPages.accountsID))
        XCTAssertEqual(ids[accounts + 1], SettingsPages.companiesID)
        let page = try XCTUnwrap(SettingsPages.page(id: SettingsPages.companiesID))
        XCTAssertEqual(page.group, SettingsPages.agentsGroup)
        XCTAssertNil(page.hostPage, "no extension adds a field to who pays for what")
        XCTAssertEqual(page.entries.map(\.title), [L10n.string("Group accounts by company")])
        for term in ["payer", "company", "switch account", "usage runs out"] {
            XCTAssertTrue(
                SettingsSearch.matches(query: term, text: page.searchableText),
                "\(term) does not find the page"
            )
        }
    }

    // MARK: - Cards

    func testCardsStandByNameWithTheirLoginsInTheCompanysOrderAndACount() throws {
        let sonda = try XCTUnwrap(companies.create(named: "Sonda", members: [id("sonda03"), id("sonda01"), id("sondacodex")]))
        let mjukis = try XCTUnwrap(companies.create(named: "Mjukis", members: [id("david")]))
        let page = makePage(projects: [project("sonda", folder: "/work/sonda", choice: .company(sonda.id))])

        XCTAssertEqual(page.model.cards.map(\.company.name), ["Mjukis", "Sonda"])
        XCTAssertEqual(
            page.model.cards[1].members.map(\.accountID),
            [id("sonda03"), id("sonda01"), id("sondacodex")],
            "a company's logins stand in its own order, the order new work reads them in"
        )
        XCTAssertEqual(page.memberRowsForTesting[sonda.id]?.count, 3)
        XCTAssertEqual(page.memberRowsForTesting[mjukis.id]?.count, 1)
        XCTAssertEqual(
            CompaniesPageModel.countLine(accounts: 3, projects: 1),
            ListFormatter.localizedString(byJoining: [L10n.format("%lld accounts", Int64(3)), L10n.string("1 project")])
        )
        XCTAssertNil(CompaniesPageModel.countLine(accounts: 0, projects: 0))
        let card = try control("companies.card.\(sonda.id)", in: page.view, as: SettingsCard.self)
        XCTAssertTrue(words(in: card).contains(CompaniesPageModel.countLine(accounts: 3, projects: 1)!))
        for text in words(in: page.view) {
            XCTAssertFalse(text.contains("·"), "one fact per label: \(text)")
            XCTAssertFalse(text.contains("—"), "no em dash in the copy: \(text)")
        }
    }

    func testNextChatMarksOneLoginPerAgentThatHasAChoiceHere() throws {
        // Sonda01 has room; Sonda02's week is spent; SondaCodex is its agent's only login here.
        var readings = self.readings
        readings[id("sonda02")] = usage([fiveHour(0.10), weekly(1.0, resetsIn: 18 * 3_600)])
        let sonda = try XCTUnwrap(companies.create(
            named: "Sonda",
            members: [id("sonda02"), id("sonda01"), id("sondacodex")]
        ))
        let page = makePage(readings: readings)
        let marker = L10n.string("Next chat")

        XCTAssertEqual(page.model.cards[0].nextChat, [id("sonda01")], "the first Claude login with room, and no Codex choice")
        let rows = try XCTUnwrap(page.memberRowsForTesting[sonda.id])
        XCTAssertEqual(rows.map { words(in: $0).contains(marker) }, [false, true, false])
        XCTAssertTrue((rows[1].accessibilityLabel() ?? "").contains(marker), "the row is read out with its marker")

        // Read for most room: the roomiest Claude login, and only Remove on each row.
        let pick = try control("companies.pick.\(sonda.id)", in: page.view, as: ThemedSegmentedControl.self)
        pick.onSelect?(1)
        XCTAssertEqual(companies.company(withID: sonda.id)?.pick, .mostRoom)
        XCTAssertEqual(page.model.cards[0].nextChat, [id("sonda01")])
        for index in 0..<3 {
            XCTAssertNil(find("companies.up.\(sonda.id).\(index)", in: page.view, as: ThemedIconButton.self), "a pool has no order")
            XCTAssertNil(find("companies.down.\(sonda.id).\(index)", in: page.view, as: ThemedIconButton.self))
            XCTAssertNotNil(find("companies.remove.\(sonda.id).\(index)", in: page.view, as: ThemedIconButton.self))
        }
    }

    func testMoveUpMoveDownAndRemoveEditTheCompanysOrder() throws {
        let sonda = try XCTUnwrap(companies.create(named: "Sonda", members: [id("sonda01"), id("sonda02"), id("sonda03")]))
        let page = makePage()

        XCTAssertFalse(try control("companies.up.\(sonda.id).0", in: page.view, as: ThemedIconButton.self).isEnabled)
        XCTAssertFalse(try control("companies.down.\(sonda.id).2", in: page.view, as: ThemedIconButton.self).isEnabled)

        try press("companies.down.\(sonda.id).0", in: page.view)
        XCTAssertEqual(companies.company(withID: sonda.id)?.members, [id("sonda02"), id("sonda01"), id("sonda03")])
        try press("companies.up.\(sonda.id).2", in: page.view)
        XCTAssertEqual(companies.company(withID: sonda.id)?.members, [id("sonda02"), id("sonda03"), id("sonda01")])
        try press("companies.remove.\(sonda.id).0", in: page.view)
        XCTAssertEqual(companies.company(withID: sonda.id)?.members, [id("sonda03"), id("sonda01")])
        XCTAssertTrue(page.model.others.map(\.account.id).contains(id("sonda02")), "a removed login is in no company")

        let labels = descendants(of: page.view).compactMap { $0 as? ThemedIconButton }
            .filter { $0.accessibilityIdentifier().hasPrefix("companies.") && !$0.accessibilityIdentifier().hasPrefix("companies.actions") }
            .compactMap { $0.accessibilityTitle() }
        XCTAssertEqual(Set(labels).count, labels.count, "two controls read the same to VoiceOver")
    }

    func testTheKeyboardStaysOnTheLoginItMoved() throws {
        let sonda = try XCTUnwrap(companies.create(named: "Sonda", members: [id("sonda01"), id("sonda02"), id("sonda03")]))
        let page = makePage()
        let window = parkedWindow(holding: page.view)

        let down = try control("companies.down.\(sonda.id).0", in: page.view, as: ThemedIconButton.self)
        XCTAssertTrue(window.makeFirstResponder(down))
        XCTAssertTrue(down.performPrimaryAction())
        XCTAssertEqual(
            (window.firstResponder as? ThemedIconButton)?.accessibilityIdentifier(),
            "companies.down.\(sonda.id).1",
            "the next press moves the same login again"
        )
        withExtendedLifetime(window) {}
    }

    // MARK: - Other Accounts

    func testAnAccountInNoCompanyJoinsOneOrANewOneFromItsPullDown() throws {
        let sonda = try XCTUnwrap(companies.create(named: "Sonda", members: [id("sonda01")]))
        let page = makePage()
        XCTAssertFalse(page.model.others.map(\.account.id).contains(id("sonda01")))
        XCTAssertEqual(page.otherRowsForTesting.count, page.model.others.count)

        let daniel = try control("companies.add-to.\(id("daniel").rawValue)", in: page.view, as: ThemedPopUp.self)
        XCTAssertEqual(daniel.item(at: 0)?.title, L10n.string("Add to"), "a pull-down shows its label")
        XCTAssertEqual(daniel.item(at: 1)?.title, "Sonda")
        daniel.chooseItem(at: 1)
        XCTAssertEqual(companies.company(withID: sonda.id)?.members, [id("sonda01"), id("daniel")])

        let david = try control("companies.add-to.\(id("david").rawValue)", in: page.view, as: ThemedPopUp.self)
        david.chooseItem(at: david.numberOfItems - 1)
        let made = try XCTUnwrap(companies.companies.first { $0.id != sonda.id })
        XCTAssertEqual(made.name, L10n.string("New Company"))
        XCTAssertEqual(made.members, [id("david")])
    }

    func testASuggestionIsMadeInPlaceWithItsLogins() throws {
        let page = makePage()
        let suggestion = try XCTUnwrap(page.model.suggestions.first { $0.familyWord == "rinda" })
        XCTAssertEqual(suggestion.name, "Rinda")
        XCTAssertEqual(
            CompaniesPageModel.sentence(for: suggestion),
            ListFormatter.localizedString(byJoining: ["rinda01", "rinda02"])
        )
        let card = try control("companies.suggestion.rinda", in: page.view, as: SettingsProposalCard.self)
        XCTAssertTrue(words(in: card).contains(L10n.string("Suggested").localizedUppercase))

        try control("companies.suggestion.create.rinda", in: page.view, as: ThemedButton.self).performClick()
        let rinda = try XCTUnwrap(companies.companies.first { $0.name == "Rinda" })
        XCTAssertEqual(rinda.members, [id("rinda01"), id("rinda02")])
        XCTAssertFalse(page.model.suggestions.contains { $0.familyWord == "rinda" }, "a made suggestion is a company")
        XCTAssertTrue(page.model.cards.contains { $0.company.id == rinda.id })
    }

    // MARK: - Projects

    func testProjectsAreSolidWhenChosenAndDashedWhenFollowedAndARemovedOneFollowsAgain() throws {
        let sonda = try XCTUnwrap(companies.create(named: "Sonda", members: [id("sonda01")]))
        let mjukis = try XCTUnwrap(companies.create(named: "Mjukis", members: [id("david"), id("everlof")]))
        let main = project("sonda", folder: "/work/sonda", repository: Self.sondaRepository, choice: .company(sonda.id))
        let feature = worktree("sonda-feature")
        let site = project("mjukis-site", folder: "/work/mjukis-site", defaultAccounts: [id("david"), id("everlof")])
        let scratch = project("scratch", folder: "/work/scratch")
        let page = makePage(projects: [main, feature, site, scratch])

        let card = try XCTUnwrap(page.model.cards.first { $0.company.id == sonda.id })
        XCTAssertEqual(card.projects.map(\.name), ["sonda", "sonda-feature"])
        XCTAssertEqual(card.projects.map(\.source), [.explicit, .repository])
        XCTAssertEqual(card.addableProjects.map(\.name), ["mjukis-site", "scratch"])
        XCTAssertEqual(
            page.model.cards.first { $0.company.id == mjukis.id }?.projects.map(\.source),
            [.defaultAccounts]
        )

        let tokens = try XCTUnwrap(page.tokenFlowsForTesting[sonda.id]?.tokens)
        XCTAssertEqual(tokens.map(\.outline), [.solid, .dashed])
        XCTAssertNil(tokens[1].menu, "a followed project is not removed from here")
        XCTAssertEqual(tokens[1].toolTip, L10n.string("Follows another checkout of its repository."))
        let remove = try XCTUnwrap(tokens[0].menu?().compactMap(\.item).first)
        XCTAssertEqual(remove.title, L10n.format("Remove from %@", "Sonda"))

        try XCTUnwrap(remove.onChoose)()
        XCTAssertNil(projects.project(withID: main.id)?.company, "back to automatic")
        XCTAssertFalse(
            page.model.cards.first { $0.company.id == sonda.id }!.projects.contains { $0.projectID == feature.id },
            "the worktree followed the choice, so it follows nothing now"
        )

        let add = try control("companies.add-project.\(sonda.id)", in: page.view, as: ThemedPopUp.self)
        XCTAssertEqual(add.item(at: 0)?.title, L10n.string("Add Project…"))
        let scratchIndex = try XCTUnwrap((1..<add.numberOfItems).first { add.item(at: $0)?.title == "scratch" })
        add.chooseItem(at: scratchIndex)
        XCTAssertEqual(projects.project(withID: scratch.id)?.company, .company(sonda.id), "added explicitly")
    }

    func testAProjectListPastTwoLinesFoldsTheRestBehindACountAndBuildsOnlyWhatShows() throws {
        let widths: [CGFloat] = Array(repeating: 90, count: 20)
        let plan = ThemedTokenFlowView.plan(widths: widths, width: 300, maximumLines: 2) { _ in 30 }
        XCTAssertLessThan(plan.visibleCount, widths.count)
        XCTAssertEqual(plan.frames.count, plan.visibleCount)
        let overflow = try XCTUnwrap(plan.overflowFrame)
        XCTAssertLessThanOrEqual(overflow.maxX, 300, "the count fits on the last line")
        XCTAssertEqual(Set(plan.frames.map(\.minY) + [overflow.minY]).count, 2, "two lines, no more")

        let fits = ThemedTokenFlowView.plan(widths: [90, 90], width: 300, maximumLines: 2) { _ in 30 }
        XCTAssertEqual(fits.visibleCount, 2)
        XCTAssertNil(fits.overflowFrame)

        let flow = ThemedTokenFlowView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        flow.setTokens((0..<40).map { ThemedToken(title: "sonda-worktree-\($0)", outline: .dashed) })
        flow.layoutSubtreeIfNeeded()
        flow.layout()
        XCTAssertGreaterThan(flow.overflowCountForTesting, 0)
        XCTAssertLessThan(flow.builtTokenCountForTesting, 40, "tokens past two lines are never built")
        XCTAssertEqual(flow.builtTokenCountForTesting + flow.overflowCountForTesting, 40)
    }

    // MARK: - A Company's Menu

    func testDeletingACompanyFromItsMenuAsksNothingAndReturnsItsLoginsAndProjects() throws {
        let sonda = try XCTUnwrap(companies.create(named: "Sonda", members: [id("sonda01"), id("sonda02")]))
        let main = project("sonda", folder: "/work/sonda", repository: Self.sondaRepository, choice: .company(sonda.id))
        let page = makePage(projects: [main])

        let entries = page.actionEntries(for: sonda.id).compactMap(\.item)
        XCTAssertEqual(entries.map(\.title), [L10n.string("Rename"), L10n.string("Delete Company")])
        try XCTUnwrap(entries[1].onChoose)()

        XCTAssertNil(companies.company(withID: sonda.id))
        XCTAssertNil(projects.project(withID: main.id)?.company)
        XCTAssertTrue(page.model.cards.isEmpty)
        XCTAssertTrue(page.model.others.map(\.account.id).contains(id("sonda01")))
    }

    // MARK: - Names

    func testANewCompanyTakesAFreeNameAndOpensItsNameForEditing() throws {
        let page = makePage()
        let window = parkedWindow(holding: page.view)
        let new = try control("companies.new", in: page.view, as: ThemedButton.self)

        new.performClick()
        let first = try XCTUnwrap(companies.companies.first)
        XCTAssertEqual(first.name, L10n.string("New Company"))
        let field = try XCTUnwrap(page.nameFieldForTesting(first.id))
        XCTAssertNotNil(field.currentEditor(), "its name is in edit mode, ready to be typed over")

        window.makeFirstResponder(nil)
        new.performClick()
        XCTAssertEqual(companies.companies.map(\.name).last, L10n.format("New Company %lld", Int64(2)))
        withExtendedLifetime(window) {}
    }

    func testANameAnotherCompanyHasOrNoNameIsRefusedWithALineAndEscapePutsItBack() throws {
        _ = try XCTUnwrap(companies.create(named: "Sonda"))
        let rinda = try XCTUnwrap(companies.create(named: "Rinda"))
        let page = makePage()
        let field = try XCTUnwrap(page.nameFieldForTesting(rinda.id))
        let refusal = try XCTUnwrap(page.refusalForTesting(rinda.id))
        XCTAssertTrue(refusal.isHidden)

        field.stringValue = "sonda"
        XCTAssertTrue(page.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertFalse(refusal.isHidden)
        XCTAssertEqual(refusal.stringValue, L10n.string("Another company has that name."))
        XCTAssertEqual(companies.company(withID: rinda.id)?.name, "Rinda", "refused, never stored")

        field.stringValue = "  "
        XCTAssertFalse(page.commitName(of: rinda.id, from: field))
        XCTAssertEqual(refusal.stringValue, L10n.string("A company needs a name."))

        XCTAssertTrue(page.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(field.stringValue, "Rinda", "Escape puts the name back")
        XCTAssertTrue(refusal.isHidden)

        field.stringValue = "Rinda Ventures"
        XCTAssertTrue(page.commitName(of: rinda.id, from: field))
        XCTAssertEqual(companies.company(withID: rinda.id)?.name, "Rinda Ventures")
        XCTAssertTrue(refusal.isHidden)
    }

    // MARK: - Columns And Readings

    func testBarsStandInOneColumnFromCardToCard() throws {
        let sonda = try XCTUnwrap(companies.create(named: "Sonda", members: [id("sonda01"), id("sondacodex")]))
        let mjukis = try XCTUnwrap(companies.create(named: "Mjukis", members: [id("david")]))
        let page = makePage()
        let window = parkedWindow(holding: page.view)

        let rows = [page.memberRowsForTesting[sonda.id]?.first, page.memberRowsForTesting[mjukis.id]?.first,
                    page.otherRowsForTesting.first].compactMap { $0 }
        XCTAssertEqual(rows.count, 3)
        for windowID in [UsageDefaults.fiveHourWindowID, UsageDefaults.weeklyWindowID] {
            let bars = try rows.map { row -> CGFloat in
                let cell = try XCTUnwrap(
                    descendants(of: row).compactMap { $0 as? UsageWindowGlanceCell }.first { $0.windowID == windowID }
                )
                let bar = try XCTUnwrap(cell.barForTesting)
                return bar.convert(bar.bounds, to: page.view).minX
            }
            XCTAssertLessThan((bars.max() ?? 0) - (bars.min() ?? 0), 0.5, "\(windowID) bars stand at \(bars)")
        }
        withExtendedLifetime(window) {}
    }

    func testOnlyAShownLoginsReadingOrAProjectChangeThatMattersRebuildsThePage() throws {
        _ = try XCTUnwrap(companies.create(named: "Sonda", members: [id("sonda01")]))
        let page = makePage(projects: [project("sonda", folder: "/work/sonda")])
        var count = page.rebuildCountForTesting

        center.post(AccountUsageDidChange(accountID: AccountID(provider: .claude, handle: .named("elsewhere"))))
        XCTAssertEqual(page.rebuildCountForTesting, count, "a login not on the page")
        center.post(AccountUsageDidChange(accountID: id("sonda01")))
        XCTAssertEqual(page.rebuildCountForTesting, count + 1, "a shown login's reading restates the page")

        count = page.rebuildCountForTesting
        center.post(ProjectsDidChange(sidebarImpact: .sessionTitle(SessionID(), reorders: false)))
        center.post(ProjectsDidChange(sidebarImpact: .structure))
        XCTAssertEqual(page.rebuildCountForTesting, count, "nothing the page shows changed")
    }

    func testEveryShownLoginIsReadAgainAsThePageAppears() throws {
        _ = try XCTUnwrap(companies.create(named: "Sonda", members: [id("sonda01"), id("sondacodex")]))
        let switchedOff = Self.account(.claude, "off", "Switched Off", isEnabled: false)
        let page = makePage(logins: logins + [switchedOff])
        page.viewWillAppear()
        XCTAssertTrue(refreshed.contains(id("sonda01")))
        XCTAssertTrue(refreshed.contains(id("daniel")), "the logins in no company too")
        XCTAssertFalse(refreshed.contains(switchedOff.id), "a switched-off login is not read")
    }

    // MARK: - Rendered State

    /// The approved mockup's page: Sonda with a spent week, a spent model week and a Next chat
    /// marker, a second company, inherited worktrees past two lines, a suggestion, and the logins
    /// in no company.
    private func mockupPage() throws -> CompaniesPreferencesViewController {
        let sonda = try XCTUnwrap(companies.create(
            named: "Sonda",
            members: [id("sonda01"), id("sonda02"), id("sonda03"), id("sondacodex")]
        ))
        let mjukis = try XCTUnwrap(companies.create(named: "Mjukis", members: [id("david"), id("everlof")]))
        companies.setPick(.mostRoom, for: mjukis.id)
        companies.setStartsOtherAgent(true, for: mjukis.id)
        let worktrees = ["sonda-automations", "sonda-klart-k57", "sonda-review", "sonda-web", "sonda-ios",
                         "sonda-docs", "sonda-infra", "sonda-billing", "sonda-search", "sonda-mail",
                         "sonda-design", "sonda-api", "sonda-android", "sonda-onboarding", "sonda-payments",
                         "sonda-reports", "sonda-sync", "sonda-widgets", "sonda-admin", "sonda-export"].map(worktree)
        let list = [
            project("sonda", folder: "/work/sonda", repository: Self.sondaRepository, choice: .company(sonda.id)),
            project("threading", folder: "/work/threading", choice: .company(mjukis.id)),
            project("mjukis-site", folder: "/work/mjukis-site", defaultAccounts: [id("david")]),
            project("scratch", folder: "/work/scratch")
        ] + worktrees
        return makePage(projects: list)
    }

    func testRendersThePageToImages() throws {
        try FileManager.default.createDirectory(at: Render.directory, withIntermediateDirectories: true)
        let previousTheme = AppThemePalette.current
        defer { AppThemePalette.set(previousTheme) }
        let passes: [(name: String, theme: AppTheme, appearance: NSAppearance.Name)] = [
            ("light", .system, .aqua),
            ("dark", .system, .darkAqua),
            ("cyberpunk", AppThemeStyles.cyberpunk, .darkAqua)
        ]
        for pass in passes {
            AppThemePalette.set(pass.theme)

            isOn = false
            try write(makePage(), appearance: pass.appearance, to: "companies-off-\(pass.name).png")
            resetStores()

            isOn = true
            let page = try mockupPage()
            let sonda = try XCTUnwrap(companies.companies.first { $0.name == "Sonda" })
            try write(page, appearance: pass.appearance, to: "companies-on-\(pass.name).png") { window in
                // The first login of the first company and one in no company as the pointer
                // rests on them, so their controls are in the picture.
                for row in [page.memberRowsForTesting[sonda.id]?.first, page.otherRowsForTesting.first].compactMap({ $0 }) {
                    try XCTUnwrap(self.descendants(of: row).compactMap { $0 as? HoverTrackingView }.first)
                        .onHoverChange?(true)
                }
                _ = window
            }
            assertNothingTruncatesOrOverlaps(in: page)
            resetStores()

            let editing = try mockupPage()
            try write(editing, appearance: pass.appearance, to: "companies-editing-\(pass.name).png") { _ in
                editing.newCompany()
            }
            resetStores()

            let refusing = try mockupPage()
            try write(refusing, appearance: pass.appearance, to: "companies-refusal-\(pass.name).png") { _ in
                let mjukis = try XCTUnwrap(self.companies.companies.first { $0.name == "Mjukis" })
                refusing.beginEditingName(of: mjukis.id)
                let field = try XCTUnwrap(refusing.nameFieldForTesting(mjukis.id))
                field.currentEditor()?.string = "Sonda"
                field.stringValue = "Sonda"
                XCTAssertTrue(refusing.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
            }
            resetStores()
        }
    }

    /// A fresh company store and project store for the next picture.
    private func resetStores() {
        defaults.removePersistentDomain(forName: suiteName)
        companies = CompanyStore(defaults: defaults, notificationCenter: center)
        manager?.closeDatabase()
        manager = nil
        projects = nil
        try? FileManager.default.removeItem(at: directory)
    }

    /// Draws the page the way Settings shows it: installed in a pane by the shell's own call, in
    /// an unshown window, the picture trimmed to what the page holds.
    private func write(
        _ page: CompaniesPreferencesViewController,
        appearance name: NSAppearance.Name,
        to file: String,
        prepare: ((NSWindow) throws -> Void)? = nil
    ) throws {
        let appearance = try XCTUnwrap(NSAppearance(named: name))
        var data: Data?
        var failure: Error?
        // Everything under the pass's appearance, so a colour frozen onto a layer as the page is
        // built is the one the picture is of.
        appearance.performAsCurrentDrawingAppearance {
            let width = SettingsUIDefaults.pageWidth + Design.Spacing.large * 2
            let window = NSWindow(
                contentRect: NSRect(x: -10_000, y: -10_000, width: width, height: 3_000),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = appearance
            let host = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 3_000))
            host.appearance = appearance
            host.applySurface(fill: Design.Surface.ground, radius: .fixed(0))
            window.contentView = host
            page.view.appearance = appearance
            SettingsUI.install(page: page.view, in: host)
            page.rebuild()
            AppThemeRefresh.repaint(host)
            host.layoutSubtreeIfNeeded()
            // A refit the first layout asked for runs on the next turn of the main loop.
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            do { try prepare?(window) } catch { failure = error }
            host.layoutSubtreeIfNeeded()
            // A revealed row fades its controls in; let the fade finish before the picture.
            RunLoop.current.run(until: Date().addingTimeInterval(Design.Motion.quick + 0.1))
            AppThemeRefresh.repaint(host)
            host.layoutSubtreeIfNeeded()

            if let scroll = descendants(of: page.view).compactMap({ $0 as? NSScrollView }).first,
               let document = scroll.documentView {
                let chrome = page.view.frame.height - scroll.frame.height
                let needed = (chrome + document.fittingSize.height).rounded(.up)
                if needed > 0, needed < host.frame.height {
                    host.setFrameSize(NSSize(width: host.frame.width, height: needed))
                    host.layoutSubtreeIfNeeded()
                }
            }
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
            window.orderOut(nil)
        }
        if let failure { throw failure }
        try XCTUnwrap(data, "the page did not render \(file)")
            .write(to: Render.directory.appendingPathComponent(file))
    }

    /// What a picture of this would show first if it went wrong: a name cut short beside its
    /// marker, a control over a reading, or a row wider than its card.
    private func assertNothingTruncatesOrOverlaps(
        in page: CompaniesPreferencesViewController,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let root = page.view
        let rows = page.memberRowsForTesting.values.flatMap { $0 } + page.otherRowsForTesting
        for row in rows {
            let labels = descendants(of: row)
                .compactMap { $0 as? NSTextField }
                .filter { !$0.isHiddenOrHasHiddenAncestor && !$0.stringValue.isEmpty }
            for label in labels {
                XCTAssertGreaterThanOrEqual(
                    ceil(label.frame.width) + 0.5,
                    ceil(label.intrinsicContentSize.width),
                    "\"\(label.stringValue)\" is cut short",
                    file: file,
                    line: line
                )
            }
            let content = (labels.map { $0 as NSView } + descendants(of: row).compactMap { $0 as? UsageWindowGlanceCell })
                .map { $0.convert($0.bounds, to: root) }
            let controls = descendants(of: row).compactMap { $0 as? ThemedControl }
                .filter { !($0 is HelpPopoverButton) }
                .map { $0.convert($0.bounds, to: root) }
            for control in controls {
                XCTAssertFalse(
                    content.contains { $0.intersects(control.insetBy(dx: 1, dy: 1)) },
                    "a control stands over what its row reads out",
                    file: file,
                    line: line
                )
            }
            let cells = descendants(of: row).compactMap { $0 as? UsageWindowGlanceCell }
            for cell in cells {
                XCTAssertLessThanOrEqual(
                    cell.convert(cell.bounds, to: row).maxX,
                    row.bounds.width + 0.5,
                    "a reading runs past its row",
                    file: file,
                    line: line
                )
            }
        }
    }
}
