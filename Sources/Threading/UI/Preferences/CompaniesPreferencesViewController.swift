import AppKit

/// Settings ▸ Companies: the switch that groups accounts by who pays for them, and, while it is
/// on, one card per company, the suggestions the login names make, and the logins in no company.
///
/// **A company's logins are the All Accounts fleet's rows** (`AccountUsageFleetRowView`), built
/// the way the project Default Accounts editor builds its table: mark and name, a cell per
/// window, a spent window's wait and return, a login that cannot be used in the quietest ink. The
/// columns are measured over every login on the page, so bars stand in one place from the first
/// card to the last. The login new work would start on says **Next chat**, for each agent that has
/// a choice to make here, read with `ProjectAccountOrder` exactly as a project's list is read.
/// Move up, Move down and Remove show on hover and keyboard focus (Remove alone when the company
/// is read for most room); every edit is saved as it is made, with nothing to confirm.
///
/// **Off, the page is the switch alone.** The companies are kept, and nothing below the switch
/// is read until it is turned back on.
///
/// **Scaling.** At most 32 logins (discovery's admission cap), so at most 32 companies, and the
/// projects: a small, fixed form, so the cards are a retained stack rebuilt whole from in-memory
/// values when the companies, a shown login's reading, an account's appearance, the projects or
/// the theme change (CLAUDE.md: "A small fixed form may still use a retained stack"). Projects
/// are resolved once per build (`CompaniesPageModel`), and a project's tokens past two lines are
/// never built. Hover only changes an alpha, and nothing polls: readings are asked for, forced
/// and still paced, as the page appears.
final class CompaniesPreferencesViewController: NSViewController {

    // MARK: - Types

    typealias AccountsProvider = @MainActor () -> [AgentAccount]
    typealias ReadingProvider = @MainActor (AccountID) -> AccountUsageReading
    typealias RefreshProvider = @MainActor (AgentAccount) -> Void
    typealias LimitsProvider = @MainActor (AccountID) -> [CustomLimit]
    typealias NowProvider = @MainActor () -> Date

    /// The switch, read and written in the domain the caller names: the user's preferences in the
    /// app, a suite of a test's own in a test.
    struct Switch {
        let isOn: @MainActor () -> Bool
        let set: @MainActor (Bool) -> Void

        @MainActor static func preferences(notificationCenter: NotificationCenter = .default) -> Switch {
            Switch(
                isOn: { CompanySettings.isEnabled },
                set: { CompanySettings.setEnabled($0, in: PreferenceStore.shared, notificationCenter: notificationCenter) }
            )
        }
    }

    /// What one of a member row's controls does. With its login and company it names the control
    /// across a rebuild, which is how the keyboard stays on the login it was moving.
    private enum MemberAction: CaseIterable {
        case moveUp, moveDown, remove
    }

    /// A control the keyboard can be on, named so a rebuild can find its replacement.
    private enum FocusKey: Hashable {
        case member(CompanyID, AccountID, MemberAction)
        case addTo(AccountID)
        case pick(CompanyID)
        case actions(CompanyID)
        case switchesOnLimit(CompanyID)
        case startsOtherAgent(CompanyID)
        case addProject(CompanyID)
    }

    // MARK: - Properties

    private let companyStore: CompanyStore
    private let projectStore: ProjectStore
    private let enabledSwitch: Switch
    private let accountsProvider: AccountsProvider
    private let readingProvider: ReadingProvider
    private let refreshProvider: RefreshProvider
    private let limitsProvider: LimitsProvider
    private let nowProvider: NowProvider
    private let appEvents: AppEventObservations

    private lazy var enabledToggle: ThemedToggle = {
        let toggle = SettingsUI.toggle(isOn: enabledSwitch.isOn(), target: self, action: #selector(enabledChanged(_:)))
        toggle.setAccessibilityIdentifier("companies.switch")
        return toggle
    }()
    private lazy var newCompanyButton: ThemedButton = {
        let button = SettingsUI.button("New Company", target: self, action: #selector(newCompanyClicked))
        button.setAccessibilityIdentifier("companies.new")
        return button
    }()
    /// Everything below the switch, refilled whole on every change.
    private let content = CompaniesSettingsStructure.contentStack()

    /// What the page shows now.
    private(set) var model = CompaniesPageModel.switchedOff
    /// The columns every fleet row on the page is laid out on.
    private(set) var columnsForTesting = AccountUsageFleetColumns.empty
    private var columns = AccountUsageFleetColumns.empty
    /// The width a fleet row has on this page, as last laid out, or as the canvas says before.
    private var availableRowWidth = CompaniesSettingsStructure.fleetRowWidth(
        inCardWidth: Design.Size.settingsContentWidth
    )
    /// The stacks the fleet rows stand in, whose width is the rows' width.
    private var fleetLines: [NSStackView] = []
    private var focusables: [FocusKey: NSView] = [:]
    private var nameFields: [CompanyID: ThemedTextField] = [:]
    private var refusals: [CompanyID: NSTextField] = [:]
    private var companyOfToggle: [ObjectIdentifier: CompanyID] = [:]
    private var suggestionOfButton: [ObjectIdentifier: CompanySuggestion] = [:]
    /// Set while AppKit is handing a name field's edit back, when the field must not be taken
    /// away from it yet; a rebuild asked for meanwhile runs once the edit is over.
    private var isEndingNameEdit = false
    private var rebuildsAfterEditing = false
    private var cancellingEdit = false
    private var refitScheduled = false
    /// The project facts the page was last built from, so a project change that cannot touch it
    /// (a session's title, a chat's activity) rebuilds nothing.
    private var projectSignature: Int?

    /// The fleet rows each card shows, in its company's order, by company.
    private(set) var memberRowsForTesting: [CompanyID: [AccountUsageFleetRowView]] = [:]
    private(set) var otherRowsForTesting: [AccountUsageFleetRowView] = []
    private(set) var tokenFlowsForTesting: [CompanyID: ThemedTokenFlowView] = [:]
    private(set) var rebuildCountForTesting = 0
    var contentForTesting: NSStackView { content }
    func nameFieldForTesting(_ id: CompanyID) -> ThemedTextField? { nameFields[id] }
    func refusalForTesting(_ id: CompanyID) -> NSTextField? { refusals[id] }

    // MARK: - Initialization

    init(
        companyStore: CompanyStore = .shared,
        projectStore: ProjectStore = .shared,
        enabledSwitch: Switch? = nil,
        accountsProvider: @escaping AccountsProvider = {
            // Removed and switched-off logins too, so a member that cannot be used says why
            // rather than vanishing from its company.
            AgentAccountDiscovery.roster(.discovered)
        },
        readingProvider: @escaping ReadingProvider = {
            AccountUsageService.shared.reading(for: $0)
        },
        refreshProvider: @escaping RefreshProvider = {
            AccountUsageService.shared.refresh($0, force: true)
        },
        limitsProvider: @escaping LimitsProvider = {
            CustomLimitSettings.shared.rules(for: $0)
        },
        nowProvider: @escaping NowProvider = { Date() },
        notificationCenter: NotificationCenter = .default
    ) {
        self.companyStore = companyStore
        self.projectStore = projectStore
        self.enabledSwitch = enabledSwitch ?? .preferences(notificationCenter: notificationCenter)
        self.accountsProvider = accountsProvider
        self.readingProvider = readingProvider
        self.refreshProvider = refreshProvider
        self.limitsProvider = limitsProvider
        self.nowProvider = nowProvider
        self.appEvents = AppEventObservations(center: notificationCenter)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Lifecycle

    override func loadView() {
        let switchRow = SettingsUI.row(
            title: "Group accounts by company",
            subtitle: "Accounts that share a payer, kept together.",
            help: SettingsUI.help(
                "Companies",
                "A company is the accounts one payer pays for. Every account list groups its accounts by company, new work in a company's projects starts on one of its accounts, and a chat that runs out of usage switches only to another account of the same company.",
                "Turning this off forgets nothing. Every list goes back to how it was, and your companies are kept for when you turn it on again."
            ),
            control: enabledToggle
        )
        view = SettingsUI.page(
            title: "Companies",
            actions: [newCompanyButton],
            sections: [SettingsUI.section(nil, SettingsCard(rows: [switchRow])), content]
        )
        view.setAccessibilityIdentifier("settings.companies")

        appEvents.observe(CompaniesDidChange.self) { [weak self] _ in self?.rebuild() }
        appEvents.observe(AccountPreferencesDidChange.self) { [weak self] _ in self?.rebuild() }
        appEvents.observe(AppThemeDidChange.self) { [weak self] _ in self?.rebuild() }
        appEvents.observe(AccountUsageDidChange.self) { [weak self] event in
            guard let self, self.model.shownAccountIDs.contains(event.accountID) else { return }
            self.rebuild()
        }
        appEvents.observe(ProjectsDidChange.self) { [weak self] event in
            self?.projectsChanged(event)
        }
        rebuild()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        rebuild()
        // Every login on the page is read again as it appears, as the All Accounts popover and
        // the Default Accounts editor do, so the bars and the Next chat markers stand on the
        // newest numbers pacing allows. The answers arrive as `AccountUsageDidChange`.
        model.readableAccounts.forEach { refreshProvider($0) }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // A page's width decides how many window columns its rows have room for. The count
        // changes at a handful of widths, so a resize is a comparison except at those, and the
        // rows are rebuilt after the pass rather than inside it.
        guard let width = fleetLines.first?.bounds.width, width > 0,
              abs(width - availableRowWidth) > 0.5 else { return }
        availableRowWidth = width
        var refitted = columns
        guard refitted.fit(rowWidth: width) else { return }
        scheduleRefit()
    }

    // MARK: - Public Methods

    /// Restates the page from the stores and the current readings, keeping the keyboard where it
    /// was. While a company's name is being edited it waits, and runs once the edit ends.
    func rebuild() {
        guard isViewLoaded else { return }
        guard !isEditingName else {
            rebuildsAfterEditing = true
            return
        }
        rebuildCountForTesting += 1
        let refocus = focusedKey()
        let isOn = enabledSwitch.isOn()
        enabledToggle.state = isOn ? .on : .off
        newCompanyButton.isHidden = !isOn
        projectSignature = Self.signature(of: projectStore.projects)

        focusables = [:]
        nameFields = [:]
        refusals = [:]
        companyOfToggle = [:]
        suggestionOfButton = [:]
        fleetLines = []
        memberRowsForTesting = [:]
        otherRowsForTesting = []
        tokenFlowsForTesting = [:]

        guard isOn else {
            model = .switchedOff
            CompaniesSettingsStructure.replace([], in: content)
            content.isHidden = true
            return
        }

        let now = nowProvider()
        model = CompaniesPageModel.build(CompaniesPageModel.Inputs(
            isEnabled: true,
            companies: companyStore.companies,
            accounts: accountsProvider(),
            projects: projectStore.projects,
            reading: readingProvider,
            now: now
        ))
        columns = measuredColumns(now: now)
        columnsForTesting = columns

        var sections: [NSView] = []
        if model.cards.isEmpty {
            sections.append(emptySection())
        }
        sections += model.cards.map { companySection($0, now: now) }
        sections += model.suggestions.map { suggestionSection($0) }
        if !model.others.isEmpty {
            sections.append(otherAccountsSection(now: now))
        }
        content.isHidden = false
        CompaniesSettingsStructure.replace(sections, in: content)
        if let refocus { restoreFocus(refocus) }
    }

    /// Makes a company under a name nobody has, then scrolls to it and puts its name in edit
    /// mode, so the next keystrokes name it.
    func newCompany(with members: [AccountID] = []) {
        guard let company = CompanyEditing.createNew(in: companyStore, members: members) else { return }
        rebuild()
        beginEditingName(of: company.id)
    }

    /// Puts a company's name in edit mode, every letter selected. Needs the page in a window,
    /// because the keyboard is a window's.
    func beginEditingName(of id: CompanyID) {
        guard let field = nameFields[id] else { return }
        field.scrollToVisible(field.bounds)
        guard let window = field.window, window.makeFirstResponder(field) else { return }
        field.currentEditor()?.selectAll(nil)
    }

    /// Deletes a company in place: its logins return to Other Accounts and the projects that
    /// chose it to automatic (`CompanyEditing.delete`).
    func deleteCompany(_ id: CompanyID) {
        CompanyEditing.delete(id, companies: companyStore, projects: projectStore)
        rebuild()
    }

    // MARK: - Actions

    @objc private func enabledChanged(_ sender: ThemedToggle) {
        enabledSwitch.set(sender.state == .on)
        rebuild()
    }

    @objc private func newCompanyClicked() {
        newCompany()
    }

    @objc private func switchesOnLimitChanged(_ sender: ThemedToggle) {
        guard let id = companyOfToggle[ObjectIdentifier(sender)] else { return }
        companyStore.setSwitchesOnLimit(sender.state == .on, for: id)
    }

    @objc private func startsOtherAgentChanged(_ sender: ThemedToggle) {
        guard let id = companyOfToggle[ObjectIdentifier(sender)] else { return }
        companyStore.setStartsOtherAgent(sender.state == .on, for: id)
    }

    @objc private func suggestionClicked(_ sender: ThemedButton) {
        guard let suggestion = suggestionOfButton[ObjectIdentifier(sender)] else { return }
        CompanyEditing.adopt(suggestion, in: companyStore)
        rebuild()
    }

    private func setPick(_ pick: ProjectAccountPick, of id: CompanyID) {
        companyStore.setPick(pick, for: id)
        rebuild()
    }

    /// One place towards the top (`-1`) or the bottom (`+1`) of the company's order, as it is
    /// stored now.
    private func move(_ accountID: AccountID, in id: CompanyID, by offset: Int) {
        guard let index = companyStore.company(withID: id)?.members.firstIndex(of: accountID) else { return }
        companyStore.move(accountID, in: id, to: index + offset)
        rebuild()
    }

    private func remove(_ accountID: AccountID, from id: CompanyID) {
        companyStore.remove(accountID, from: id)
        rebuild()
    }

    private func add(_ accountID: AccountID, to id: CompanyID) {
        companyStore.add(accountID, to: id)
        rebuild()
    }

    /// A project chosen for this company, explicitly, from **Add Project…**.
    private func addProject(_ projectID: ProjectID, to id: CompanyID) {
        projectStore.setCompany(.company(id), forProjectID: projectID)
        rebuild()
    }

    /// Back to automatic: the project follows its repository or its default accounts again.
    private func removeProject(_ projectID: ProjectID) {
        projectStore.setCompany(nil, forProjectID: projectID)
        rebuild()
    }

    /// Rebuilds for a project change that can touch the page: membership, names, a project's
    /// own company or list, or where it lives. A session's title or activity cannot.
    private func projectsChanged(_ event: ProjectsDidChange) {
        switch event.sidebarImpact {
        case .structure, .projectRemoved, .projectStructure, .projectRow:
            guard Self.signature(of: projectStore.projects) != projectSignature else { return }
            rebuild()
        case .sessionAdded, .terminalAdded, .sessionRemoved, .sessionStructure, .sessionTitle,
             .sessionRow, .terminalRow:
            return
        }
    }

    private func scheduleRefit() {
        guard !refitScheduled else { return }
        refitScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refitScheduled = false
            self.rebuild()
        }
    }

    // MARK: - Building

    private func measuredColumns(now: Date) -> AccountUsageFleetColumns {
        var columns = AccountUsageFleetColumns.measured(for: model.measuredItems, now: now)
        var controls = AccountUsageFleetColumns.controlColumnWidth(
            holding: ProjectDefaultAccountsEditorDefaults.controlsPerRow
        )
        if !model.others.isEmpty {
            controls = max(controls, ceil(addToPullDown(for: nil).intrinsicContentSize.width))
        }
        columns.controls = controls
        columns.fit(rowWidth: availableRowWidth)
        return columns
    }

    private func emptySection() -> NSView {
        SettingsUI.section(nil, SettingsCard(rows: [SettingsUI.row(
            title: "No companies yet",
            subtitle: "Make one with New Company, or from a suggestion."
        )]))
    }

    private func companySection(_ card: CompaniesPageModel.Card, now: Date) -> NSView {
        let company = card.company
        let header = CompaniesSettingsStructure.header(
            nameField: nameField(for: company),
            count: CompaniesPageModel.countLine(accounts: company.members.count, projects: card.projects.count),
            controls: SettingsUI.controlGroup(
                [pickControl(for: company), actionsButton(for: company)],
                spacing: Design.Spacing.small
            )
        )
        refusals[company.id] = header.refusal

        let rows = memberRows(card, now: now)
        memberRowsForTesting[company.id] = rows
        let table = CompaniesSettingsStructure.fleetBlock(
            header: columnHeader(),
            lines: rows.isEmpty
                ? [AccountUsageFleetTableStructure.placeholder(L10n.string("No accounts yet."))]
                : rows
        )
        fleetLines.append(table.lines)

        let switches = toggle(
            isOn: company.switchesOnLimit,
            for: company.id,
            key: .switchesOnLimit(company.id),
            action: #selector(switchesOnLimitChanged(_:)),
            identifier: "companies.switches-on-limit.\(company.id)"
        )
        let otherAgent = toggle(
            isOn: company.startsOtherAgent,
            for: company.id,
            key: .startsOtherAgent(company.id),
            action: #selector(startsOtherAgentChanged(_:)),
            identifier: "companies.starts-other-agent.\(company.id)"
        )
        let cardView = SettingsCard(rows: [
            header.row,
            table.row,
            SettingsUI.row(
                title: L10n.string("Switch account when usage runs out"),
                subtitle: L10n.format("Within %@, on the same agent.", company.name),
                help: SettingsUI.help(
                    "Switch account when usage runs out",
                    "When a chat on one of these accounts runs out of usage, it moves to another of them that has room, on the same agent and with the same model, and carries on by itself. It never moves to an account of another company.",
                    "When every one of them is out, the chat waits for whichever comes back first and carries on there by itself.",
                    "A chat or an automation can still choose otherwise for itself."
                ),
                control: switches,
                localizes: false
            ),
            SettingsUI.row(
                title: "Start new work on another agent",
                subtitle: "Only once every account of the usual agent here is spent.",
                help: SettingsUI.help(
                    "Start new work on another agent",
                    "Only for new work where no agent was chosen: a new chat that follows its project, a subagent started without one, or an automation on the project's default. Once every account of the usual agent in this company is spent, it starts on another agent's account here.",
                    "A running chat never changes agent, and an agent someone chose is always kept."
                ),
                control: otherAgent
            ),
            projectsRow(card)
        ])
        cardView.setAccessibilityIdentifier("companies.card.\(company.id)")
        return cardView
    }

    private func nameField(for company: Company) -> ThemedTextField {
        let field = ThemedTextField(surfacePresentation: .onInteraction)
        field.stringValue = company.name
        field.applyFont(.emphasizedBody)
        field.delegate = self
        field.toolTip = L10n.string("Rename")
        field.setAccessibilityLabel(L10n.string("Company name"))
        field.setAccessibilityIdentifier("companies.name.\(company.id)")
        nameFields[company.id] = field
        return field
    }

    private func pickControl(for company: Company) -> ThemedSegmentedControl {
        let picks = ProjectAccountPick.allCases
        let control = ThemedSegmentedControl()
        // As wide as its two titles, beside the name rather than across the card.
        control.sizesToTitles = true
        control.configure(
            titles: picks.map(ProjectDefaultAccountsPresentation.pickTitle),
            selectedIndex: picks.firstIndex(of: company.pick ?? .inOrder) ?? 0
        )
        control.setAccessibilityLabel(L10n.format("How new work in %@ chooses an account", company.name))
        control.setAccessibilityIdentifier("companies.pick.\(company.id)")
        control.onSelect = { [weak self] index in
            guard picks.indices.contains(index) else { return }
            self?.setPick(picks[index], of: company.id)
        }
        focusables[.pick(company.id)] = control
        return control
    }

    private func actionsButton(for company: Company) -> ThemedIconButton {
        let title = L10n.format("Actions for %@", company.name)
        let button = ThemedIconButton(symbolName: "ellipsis", accessibility: title, target: .inline, inkSource: .chrome)
        button.toolTip = title
        button.presentsMenu = true
        button.setAccessibilityIdentifier("companies.actions.\(company.id)")
        button.onPress = { [weak self, weak button] in
            guard let self, let button else { return }
            ThemedMenuPresenter.present(
                ThemedMenuPresentation(entries: self.actionEntries(for: company.id), minimumWidth: 0),
                from: button,
                selectedEntryIndex: nil,
                onChoose: { _, item in item.onChoose?() },
                onDismiss: {}
            )
        }
        focusables[.actions(company.id)] = button
        return button
    }

    /// A company card's `⋯`: Rename, and Delete Company, which asks nothing — the logins go back
    /// to Other Accounts and the projects to automatic, and both can be put back by hand.
    func actionEntries(for id: CompanyID) -> [ThemedMenuEntry] {
        [
            .item(ThemedMenuItem(title: L10n.string("Rename"), onChoose: { [weak self] in
                self?.beginEditingName(of: id)
            })),
            .separator,
            .item(ThemedMenuItem(title: L10n.string("Delete Company"), onChoose: { [weak self] in
                self?.deleteCompany(id)
            }))
        ]
    }

    private func columnHeader() -> AccountUsageFleetHeaderView {
        let header = AccountUsageFleetHeaderView()
        header.show(columns)
        return header
    }

    private func memberRows(_ card: CompaniesPageModel.Card, now: Date) -> [AccountUsageFleetRowView] {
        let company = card.company
        let defaults = ProjectDefaultAccountsEditorDefaults.self
        return card.members.enumerated().map { index, member in
            let name = member.item.listedName
            let id = member.accountID
            let remove = memberControl(
                .remove, of: id, in: company.id,
                symbol: defaults.removeSymbol,
                accessibility: L10n.format("Remove %@ from %@", name, company.name),
                identifier: "companies.remove.\(company.id).\(index)"
            ) { [weak self] in self?.remove(id, from: company.id) }
            var controls: [ThemedControl] = [remove]
            if (company.pick ?? .inOrder) == .inOrder {
                let up = memberControl(
                    .moveUp, of: id, in: company.id,
                    symbol: defaults.moveUpSymbol,
                    accessibility: L10n.format("Move %@ up", name),
                    identifier: "companies.up.\(company.id).\(index)"
                ) { [weak self] in self?.move(id, in: company.id, by: -1) }
                up.isEnabled = index > 0
                let down = memberControl(
                    .moveDown, of: id, in: company.id,
                    symbol: defaults.moveDownSymbol,
                    accessibility: L10n.format("Move %@ down", name),
                    identifier: "companies.down.\(company.id).\(index)"
                ) { [weak self] in self?.move(id, in: company.id, by: 1) }
                down.isEnabled = index < card.members.count - 1
                controls = [up, down, remove]
            }
            let row = AccountUsageFleetRowView(
                item: member.item,
                now: now,
                limits: limitsProvider(id),
                columns: columns,
                showsRule: index > 0,
                controls: controls
            )
            row.setAccessibilityIdentifier("companies.member.\(company.id).\(index)")
            return row
        }
    }

    private func memberControl(
        _ action: MemberAction,
        of accountID: AccountID,
        in companyID: CompanyID,
        symbol: String,
        accessibility: String,
        identifier: String,
        perform: @escaping () -> Void
    ) -> ThemedIconButton {
        let button = ThemedIconButton(symbolName: symbol, accessibility: accessibility, target: .inline, inkSource: .chrome)
        button.toolTip = accessibility
        button.setAccessibilityIdentifier(identifier)
        button.onPress = perform
        focusables[.member(companyID, accountID, action)] = button
        return button
    }

    private func toggle(
        isOn: Bool,
        for id: CompanyID,
        key: FocusKey,
        action: Selector,
        identifier: String
    ) -> ThemedToggle {
        let toggle = SettingsUI.toggle(isOn: isOn, target: self, action: action)
        toggle.setAccessibilityIdentifier(identifier)
        companyOfToggle[ObjectIdentifier(toggle)] = id
        focusables[key] = toggle
        return toggle
    }

    private func projectsRow(_ card: CompaniesPageModel.Card) -> NSView {
        let company = card.company
        var tokens: ThemedTokenFlowView?
        if !card.projects.isEmpty {
            let flow = ThemedTokenFlowView()
            flow.overflowAccessibilityIdentifier = "companies.projects.more.\(company.id)"
            flow.setTokens(card.projects.map { token(for: $0, of: company) })
            tokenFlowsForTesting[company.id] = flow
            tokens = flow
        }

        let add = ThemedPopUp()
        add.pullsDown = true
        add.addItem(ThemedMenuItem(title: L10n.string("Add Project…")))
        for project in card.addableProjects {
            add.addItem(ThemedMenuItem(title: project.name, onChoose: { [weak self] in
                self?.addProject(project.projectID, to: company.id)
            }))
        }
        add.isEnabled = !card.addableProjects.isEmpty
        add.setAccessibilityLabel(L10n.format("Add a project to %@", company.name))
        add.setAccessibilityIdentifier("companies.add-project.\(company.id)")
        focusables[.addProject(company.id)] = add

        return CompaniesSettingsStructure.projectsRow(
            title: L10n.string("Projects"),
            help: SettingsUI.help(
                "Projects",
                "A solid project was chosen for this company. A dashed one follows another checkout of its repository, or its own default accounts, and its tooltip says which.",
                "Remove a chosen project to let it follow again, or add one to choose it here. A project with its own default accounts starts new chats on that list."
            ),
            tokens: tokens,
            emptyLine: L10n.string("None yet."),
            control: add
        )
    }

    private func token(for project: CompaniesPageModel.ProjectEntry, of company: Company) -> ThemedToken {
        let identifier = "companies.project.\(company.id).\(project.projectID.uuidString)"
        switch project.source {
        case .explicit:
            return ThemedToken(
                title: project.name,
                outline: .solid,
                accessibilityIdentifier: identifier,
                menu: { [weak self] in
                    [.item(ThemedMenuItem(
                        title: L10n.format("Remove from %@", company.name),
                        onChoose: { self?.removeProject(project.projectID) }
                    ))]
                }
            )
        case .repository, .defaultAccounts, .none:
            return ThemedToken(
                title: project.name,
                outline: .dashed,
                toolTip: ProjectCompanyMenu.followsLine(project.source),
                accessibilityIdentifier: identifier
            )
        }
    }

    private func suggestionSection(_ suggestion: CompanySuggestion) -> NSView {
        let title = suggestion.existingCompanyID
            .flatMap { companyStore.company(withID: $0)?.name }
            .map { L10n.format("Add to %@", $0) }
            ?? L10n.string("Create")
        let button = SettingsUI.button(title, target: self, action: #selector(suggestionClicked(_:)), localizes: false)
        button.setAccessibilityIdentifier("companies.suggestion.create.\(suggestion.familyWord)")
        suggestionOfButton[ObjectIdentifier(button)] = suggestion
        let card = CompaniesSettingsStructure.suggestion(
            caption: L10n.string("Suggested"),
            name: suggestion.name,
            sentence: CompaniesPageModel.sentence(for: suggestion),
            action: button
        )
        card.setAccessibilityIdentifier("companies.suggestion.\(suggestion.familyWord)")
        return card
    }

    private func otherAccountsSection(now: Date) -> NSView {
        otherRowsForTesting = model.others.enumerated().map { index, item in
            let accountID = item.account.id
            let row = AccountUsageFleetRowView(
                item: item,
                now: now,
                limits: limitsProvider(accountID),
                columns: columns,
                showsRule: index > 0,
                controls: [addToPullDown(for: item)]
            )
            row.setAccessibilityIdentifier("companies.other.\(accountID.rawValue)")
            return row
        }
        let table = CompaniesSettingsStructure.fleetBlock(header: columnHeader(), lines: otherRowsForTesting)
        fleetLines.append(table.lines)
        return SettingsUI.section(
            "Other Accounts",
            SettingsCard(rows: [table.row]),
            help: SettingsUI.help(
                "Other Accounts",
                "Accounts in no company. Add one to a company, or make a new company with it.",
                "An account is in at most one company, so adding it to one takes it out of any other."
            )
        )
    }

    /// The pull-down at the end of an account in no company: each company by name, then a new
    /// company holding just this account. Nil builds one to measure the column it needs.
    private func addToPullDown(for item: AccountUsageFleetItem?) -> ThemedPopUp {
        let popUp = ThemedPopUp()
        popUp.pullsDown = true
        popUp.addItem(ThemedMenuItem(title: L10n.string("Add to")))
        guard let item else { return popUp }
        let accountID = item.account.id
        for card in model.cards {
            popUp.addItem(ThemedMenuItem(title: card.company.name, onChoose: { [weak self] in
                self?.add(accountID, to: card.company.id)
            }))
        }
        if !model.cards.isEmpty { popUp.addSeparator() }
        popUp.addItem(ThemedMenuItem(title: L10n.string("New Company with This Account"), onChoose: { [weak self] in
            self?.newCompany(with: [accountID])
        }))
        popUp.setAccessibilityLabel(L10n.format("Add %@ to a company", item.listedName))
        popUp.setAccessibilityIdentifier("companies.add-to.\(accountID.rawValue)")
        focusables[.addTo(accountID)] = popUp
        return popUp
    }

    // MARK: - Focus

    /// Whether a company's name is being edited, so a rebuild waits until it is done rather than
    /// taking the field away under the caret.
    private var isEditingName: Bool {
        isEndingNameEdit || nameFields.values.contains { $0.currentEditor() != nil }
    }

    private func focusedKey() -> FocusKey? {
        guard let responder = view.window?.firstResponder as? NSView else { return nil }
        return focusables.first { $0.value === responder }?.key
    }

    /// Puts the keyboard back on what it was on: the same control when it is still there and
    /// can be pressed, else the same login's next one (a login moved to the top loses Move up,
    /// one removed gains Add to).
    private func restoreFocus(_ key: FocusKey) {
        var candidates = [key]
        if case .member(let company, let account, let action) = key {
            candidates += MemberAction.allCases.filter { $0 != action }.map { .member(company, account, $0) }
            candidates.append(.addTo(account))
        }
        guard let window = view.window,
              let control = candidates.lazy.compactMap({ self.focusables[$0] })
                .first(where: { ($0 as? NSControl)?.isEnabled ?? true }) else { return }
        window.makeFirstResponder(control)
        control.scrollToVisible(control.bounds)
    }

    private func companyID(of field: NSControl) -> CompanyID? {
        nameFields.first { $0.value === field }?.key
    }

    private static func signature(of projects: [Project]) -> Int {
        var hasher = Hasher()
        for project in projects {
            hasher.combine(project.id)
            hasher.combine(project.name)
            hasher.combine(project.company)
            hasher.combine(project.defaultAccounts)
            hasher.combine(project.lastKnownRepositoryIdentity)
            hasher.combine(project.folderPath)
            hasher.combine(project.isTheScratchpad)
        }
        return hasher.finalize()
    }
}

// MARK: - Naming A Company

extension CompaniesPreferencesViewController: NSTextFieldDelegate {

    /// Return keeps a name the store accepts, and refuses one it would not with a short line
    /// under the field, which stays in edit mode. Escape puts the name back. Neither asks anything.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard let field = control as? ThemedTextField, let id = companyID(of: field) else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if commitName(of: id, from: field) {
                view.window?.makeFirstResponder(nil)
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            cancellingEdit = true
            field.stringValue = companyStore.company(withID: id)?.name ?? field.stringValue
            showRefusal(nil, for: id)
            view.window?.makeFirstResponder(nil)
            return true
        default:
            return false
        }
    }

    /// Leaving the field any other way keeps a good name and quietly puts back one that would
    /// be refused: the refusal line is for the Return that asked.
    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? ThemedTextField, let id = companyID(of: field) else { return }
        isEndingNameEdit = true
        if !cancellingEdit, !commitName(of: id, from: field) {
            field.stringValue = companyStore.company(withID: id)?.name ?? field.stringValue
            showRefusal(nil, for: id)
        }
        cancellingEdit = false
        isEndingNameEdit = false
        guard rebuildsAfterEditing else { return }
        rebuildsAfterEditing = false
        // After AppKit has finished ending the edit: rebuilding now would take the field away
        // from the field editor still handing it back.
        DispatchQueue.main.async { [weak self] in self?.rebuild() }
    }

    /// Stores the field's name, or shows why not. True when the company now has that name.
    @discardableResult
    func commitName(of id: CompanyID, from field: ThemedTextField) -> Bool {
        guard let company = companyStore.company(withID: id) else { return true }
        if let problem = companyStore.nameProblem(field.stringValue, renaming: id) {
            showRefusal(problem, for: id)
            return false
        }
        showRefusal(nil, for: id)
        guard company.name != field.stringValue else { return true }
        if companyStore.rename(id, to: field.stringValue).succeeded,
           let renamed = companyStore.company(withID: id) {
            field.stringValue = renamed.name
            return true
        }
        return false
    }

    private func showRefusal(_ problem: CompanyNameProblem?, for id: CompanyID) {
        guard let line = refusals[id] else { return }
        switch problem {
        case .empty: line.stringValue = L10n.string("A company needs a name.")
        case .taken: line.stringValue = L10n.string("Another company has that name.")
        case nil: line.stringValue = ""
        }
        line.isHidden = problem == nil
    }
}
