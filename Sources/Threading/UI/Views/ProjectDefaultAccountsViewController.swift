import AppKit

/// Edits one project's default logins, in a popover from its sidebar row.
///
/// **One table, made of the All Accounts fleet's rows** (`AccountUsageFleetRowView`), so a login
/// looks the same here as in the fleet: its mark and name, then a cell under each window column,
/// a spent window's wait and the moment it is back, and an out login's name in the quietest ink.
/// One line of column headings stands over every row, measured over every login shown
/// (`AccountUsageFleetColumns`), so the bars line up from the first login to the last.
///
/// Two groups, the shape the app-wide account order is planned to take too. First the logins a
/// new chat here may start on, in the stored order, read **In order** (first to last) or as a
/// pool that starts each chat on the one with **Most room**. Then, under a divider, **Other
/// accounts**, which are never chosen for this project on the user's behalf, in the order of the
/// names their rows print, as the fleet orders them. The list is not numbered and has no heading
/// of its own: the order is the list itself, and the control above already says how it is read.
/// The login a fresh draft would start on now says **Next chat** where the fleet says "Current",
/// in both modes, because in a pool nothing else says it.
///
/// A row's controls (Move up, Move down and Remove; Remove alone in a pool; Add for the others)
/// stand at its end and show while the pointer is on the row or the keyboard is on one of them.
/// They are always in the key loop and the accessibility tree. Reordering is by buttons rather
/// than by drag, so every move is a press VoiceOver and the keyboard reach the same way a pointer
/// does, and the keyboard stays on the login it moved. A pool has no order to edit, so its rows
/// carry only Remove; the order they were added in still breaks ties and ranks the logins whose
/// usage is unknown.
///
/// Each change is saved as it is made. There is no Done: the list is short, each step is
/// undoable by the opposite press, and a popover that loses its edits on an outside click would
/// be the one surprise this surface could cause.
///
/// **Scaling.** At most 32 listed logins (discovery's admission cap) and the other enabled ones:
/// a small fixed set, so the rows are a retained stack, rebuilt whole from in-memory values when
/// the list, a shown login's reading, an account's appearance or the theme changes, and never on
/// hover, which only changes an alpha. Past the fleet popover's height the rows scroll under
/// fixed column headings rather than running off the screen.
final class ProjectDefaultAccountsViewController: NSViewController {

    // MARK: - Types

    typealias AccountsProvider = @MainActor () -> [AgentAccount]
    typealias ReadingProvider = @MainActor (AccountID) -> AccountUsageReading
    typealias RefreshProvider = @MainActor (AgentAccount) -> Void
    typealias LimitsProvider = @MainActor (AccountID) -> [CustomLimit]
    typealias NowProvider = @MainActor () -> Date

    /// What one of a row's controls does. With its login it names the control across a
    /// rebuild, which is how the keyboard stays on the login it was moving.
    private enum Action: CaseIterable {
        case moveUp, moveDown, remove, add
    }

    private struct ControlKey: Hashable {
        let accountID: AccountID
        let action: Action
    }

    // MARK: - Properties

    let projectID: ProjectID
    private let store: ProjectStore
    private let accountsProvider: AccountsProvider
    private let readingProvider: ReadingProvider
    private let refreshProvider: RefreshProvider
    private let limitsProvider: LimitsProvider
    private let nowProvider: NowProvider

    /// Called when the store refused a write, so the sidebar can say so in its own voice.
    var onSaveFailure: (() -> Void)?

    private let content = NSStackView()
    private let pickControl = ThemedSegmentedControl()
    private lazy var pickNote = SettingsUI.note("", localizes: false)
    /// What the Most room sentence means, beside it while the list is read that way.
    private lazy var mostRoomHelp = HelpPopoverButton(topic: SettingsUI.help(
        "Most room",
        "Most room compares how far each account's tightest usage window is behind its own pace, measured against your own limit where you set one. It is the same measure limit recovery uses to choose an account.",
        "Accounts whose usage is not known yet come after those that have room, in the order they were added."
    ))
    private let columnHeader = AccountUsageFleetHeaderView()
    /// The rows, scrolling under the headings past the fleet popover's height.
    private let table = AccountUsageFleetTableStructure.scrollingLines()
    private var widthConstraint: NSLayoutConstraint?
    private var rowsHeightConstraint: NSLayoutConstraint?
    private let appEvents = AppEventObservations()

    /// Every control the rows carry now, by login and action.
    private var controls: [ControlKey: ThemedIconButton] = [:]
    /// The logins on screen. A reading for any other login is no reason to rebuild.
    private var shownAccountIDs: Set<AccountID> = []
    /// The shown logins that can be read: every enabled one.
    private var readableAccounts: [AgentAccount] = []

    /// The list as it stands, read back from the store after every write.
    private(set) var list: [AccountID] = []

    /// How the list is read, as the store holds it.
    private(set) var pick: ProjectAccountPick = .inOrder

    /// The login a fresh draft here would start on now, marked on its row.
    private(set) var next: AccountID?

    /// The other enabled logins, in the order their rows stand.
    private(set) var otherAccountIDs: [AccountID] = []

    /// The listed logins' rows in the stored order, and the others' in name order.
    private(set) var listedRowsForTesting: [AccountUsageFleetRowView] = []
    private(set) var otherRowsForTesting: [AccountUsageFleetRowView] = []
    /// The columns every row is laid out on.
    private(set) var columnsForTesting = AccountUsageFleetColumns.empty
    var columnHeaderForTesting: AccountUsageFleetHeaderView { columnHeader }
    var rowsViewportHeightForTesting: CGFloat { rowsHeightConstraint?.constant ?? 0 }
    var showsMostRoomHelpForTesting: Bool { !mostRoomHelp.isHidden }

    // MARK: - Initialization

    init(
        projectID: ProjectID,
        store: ProjectStore = .shared,
        accountsProvider: @escaping AccountsProvider = {
            // Removed logins too, so a listed one reads as removed rather than as gone; only
            // enabled logins are ever offered to add.
            AgentKind.allCases
                .filter(\.supportsAccounts)
                .flatMap { AgentAccountDiscovery.everyAccount(for: $0) }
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
        nowProvider: @escaping NowProvider = { Date() }
    ) {
        self.projectID = projectID
        self.store = store
        self.accountsProvider = accountsProvider
        self.readingProvider = readingProvider
        self.refreshProvider = refreshProvider
        self.limitsProvider = limitsProvider
        self.nowProvider = nowProvider
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Lifecycle

    override func loadView() {
        let root = NSView()
        let fleet = Design.AccountUsageFleet.self

        content.orientation = .vertical
        // Centred, with every line's width stated below: the words above the table start and
        // end where a row's own ink does, and the table spans the content.
        content.alignment = .centerX
        content.spacing = Design.Spacing.medium
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(content)

        configurePickControl()
        let heading = SettingsUI.heading("Default Accounts")
        let pickCaption = SettingsRowStructure.titleLine(pickNote, helpButton: mostRoomHelp)
        // At the line's own width, so the "?" stands beside the sentence it explains rather
        // than at the far end of the popover (`SettingsUI.caption(_:help:)` does the same).
        (pickCaption as? NSStackView)?.distribution = .gravityAreas
        let words: [NSView] = [heading, pickControl, pickCaption]
        let tableParts: [NSView] = [columnHeader, table.viewport]
        (words + tableParts).forEach(content.addArrangedSubview)
        content.setCustomSpacing(Design.Spacing.small, after: pickControl)
        // The headings' rule is the table's top edge, so the first row starts directly under it.
        content.setCustomSpacing(0, after: columnHeader)

        // On the content, not on the root: once `preferredContentSize` is set, AppKit sizes the
        // controller's own view with a pair of its own (priority 501), and a width constraint
        // stated on that view was found inactive from the second rebuild on, which left the
        // table as narrow as the caption's single line and cut the last row control off.
        let width = content.widthAnchor.constraint(
            equalToConstant: ProjectDefaultAccountsEditorDefaults.minimumRowWidth
        )
        widthConstraint = width
        let rowsHeight = table.viewport.heightAnchor.constraint(equalToConstant: 0)
        rowsHeightConstraint = rowsHeight
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: Design.Spacing.inset),
            content.leadingAnchor.constraint(
                equalTo: root.leadingAnchor,
                constant: Design.Spacing.inset
            ),
            content.trailingAnchor.constraint(
                equalTo: root.trailingAnchor,
                constant: -Design.Spacing.inset
            ),
            content.bottomAnchor.constraint(
                equalTo: root.bottomAnchor,
                constant: -Design.Spacing.inset
            ),
            width,
            rowsHeight
        ] + words.map {
            $0.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -2 * fleet.rowInset)
        } + tableParts.map {
            $0.widthAnchor.constraint(equalTo: content.widthAnchor)
        })
        view = root
        view.setAccessibilityIdentifier("project-default-accounts")

        appEvents.observe(AppThemeDidChange.self) { [weak self] _ in self?.rebuild() }
        appEvents.observe(AccountPreferencesDidChange.self) { [weak self] _ in self?.rebuild() }
        appEvents.observe(AccountUsageDidChange.self) { [weak self] event in
            guard let self, self.shownAccountIDs.contains(event.accountID) else { return }
            self.rebuild()
        }
        rebuild()
        // Every login on screen is read again as the editor opens, as the All Accounts popover
        // does, so the bars and the Next chat marker stand on the newest numbers pacing allows.
        // The answers arrive as `AccountUsageDidChange`; nothing polls.
        readableAccounts.forEach { refreshProvider($0) }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // The headings stand over the rows, which start where the scroll view puts its
        // document: at its own edge, or past a scroller a theme draws on the leading side.
        columnHeader.contentOffset = table.viewport.contentView.frame.minX
    }

    // MARK: - Public Methods

    /// Moves the login at `index` one place towards the top (`-1`) or the bottom (`+1`).
    func move(at index: Int, by offset: Int) {
        let target = index + offset
        guard list.indices.contains(index), list.indices.contains(target) else { return }
        var reordered = list
        reordered.swapAt(index, target)
        save(reordered)
    }

    /// Takes a login out of the order. It joins the other accounts and is no longer chosen here.
    func remove(at index: Int) {
        guard list.indices.contains(index) else { return }
        var reordered = list
        reordered.remove(at: index)
        save(reordered)
    }

    /// Puts a login at the end of the order.
    func add(_ accountID: AccountID) {
        guard !list.contains(accountID) else { return }
        save(list + [accountID])
    }

    /// Reads the list in order, or as a pool that starts each chat on the login with the most
    /// room. The list itself is kept either way, so switching back restores the order.
    func setPick(_ pick: ProjectAccountPick) {
        guard pick != self.pick else { return }
        let result = store.setDefaultAccountsPick(pick, forProjectID: projectID)
        if !result.succeeded { onSaveFailure?() }
        rebuild()
    }

    /// Restates every row from the store and the current readings, keeping the keyboard on the
    /// login it was on.
    func rebuild() {
        guard isViewLoaded else { return }
        let refocus = keyboardFocusedControl()
        let now = nowProvider()
        let project = store.project(withID: projectID)
        list = project?.defaultAccounts ?? []
        pick = project?.defaultAccountsPick ?? .inOrder
        let accounts = accountsProvider()
        let byID = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let resolution = ProjectAccountOrder.resolve(
            ProjectDefaultAccounts.candidates(
                list,
                accounts: byID,
                reading: { self.readingProvider($0) }
            ),
            pick: pick,
            at: now
        )
        next = resolution.chosen
        let states = Dictionary(
            resolution.entries.map { ($0.accountID, $0.state) },
            uniquingKeysWith: { first, _ in first }
        )

        let listed = list.map { accountID in
            listedItem(
                accountID,
                account: byID[accountID],
                state: states[accountID] ?? .unavailable(.missing),
                now: now
            )
        }
        let others = AccountUsageFleetView.stablyOrdered(
            accounts
                .filter { $0.isEnabled && !list.contains($0.id) }
                .map { account in
                    AccountUsageFleetItem(
                        account: account,
                        reading: readingProvider(account.id),
                        isCurrent: false,
                        allowsHandoff: false
                    )
                }
        )
        otherAccountIDs = others.map(\.account.id)
        shownAccountIDs = Set(list + otherAccountIDs)
        readableAccounts = (listed + others).map(\.account).filter(\.isEnabled)

        applyPick()
        layOutTable(listed: listed, others: others, now: now)
        if let refocus { restoreFocus(refocus) }
    }

    // MARK: - Private Methods

    private func save(_ accounts: [AccountID]) {
        let result = store.setDefaultAccounts(accounts, forProjectID: projectID)
        if !result.succeeded { onSaveFailure?() }
        rebuild()
    }

    private func configurePickControl() {
        let picks = ProjectAccountPick.allCases
        pickControl.configure(
            titles: picks.map(ProjectDefaultAccountsPresentation.pickTitle),
            selectedIndex: picks.firstIndex(of: pick) ?? 0
        )
        pickControl.setAccessibilityLabel(L10n.string("How new chats choose an account"))
        pickControl.setAccessibilityIdentifier("project-default-accounts.pick")
        pickControl.onSelect = { [weak self] index in
            guard picks.indices.contains(index) else { return }
            self?.setPick(picks[index])
        }
    }

    private func applyPick() {
        pickControl.selectedIndex = ProjectAccountPick.allCases.firstIndex(of: pick) ?? 0
        pickNote.stringValue = ProjectDefaultAccountsPresentation.pickNote(pick)
        mostRoomHelp.isHidden = pick != .mostRoom
    }

    /// Measures the columns over every login shown, then states the rows on them.
    private func layOutTable(
        listed: [AccountUsageFleetItem],
        others: [AccountUsageFleetItem],
        now: Date
    ) {
        let fleet = Design.AccountUsageFleet.self
        // Every line of the table is one row tall: an empty list's note and the divider too.
        let lineCount = max(listed.count, 1) + (others.isEmpty ? 0 : 1 + others.count)
        let documentHeight = CGFloat(lineCount) * fleet.rowHeight
        let scroller = documentHeight > fleet.popoverMaximumHeight
            ? table.viewport.verticalScrollerReservation
            : 0

        // Any listed login can become the next chat, as readings arrive or the pick flips, so the
        // names are measured as if each carried the marker: the table keeps its width when the
        // marker moves, and the pick control does not shift under the pointer that flipped it.
        let measuredListed = listed.map { item -> AccountUsageFleetItem in
            var marked = item
            marked.marker = .nextChat
            return marked
        }
        var columns = AccountUsageFleetColumns.measured(for: measuredListed + others, now: now)
        columns.controls = AccountUsageFleetColumns.controlColumnWidth(
            holding: ProjectDefaultAccountsEditorDefaults.controlsPerRow
        )
        columns.fit(rowWidth: ProjectDefaultAccountsEditorDefaults.maximumRowWidth - scroller)
        columnsForTesting = columns
        columnHeader.show(columns)

        table.lines.arrangedSubviews.forEach { $0.removeFromSuperview() }
        controls = [:]
        listedRowsForTesting = listed.enumerated().map { index, item in
            listedRow(item, at: index, columns: columns, now: now)
        }
        otherRowsForTesting = others.enumerated().map { index, item in
            otherRow(item, at: index, columns: columns, now: now)
        }
        var lines: [NSView] = listedRowsForTesting.isEmpty
            ? [AccountUsageFleetTableStructure.placeholder(
                L10n.string("None yet. New chats follow the app's own choice.")
            )]
            : listedRowsForTesting
        if !otherRowsForTesting.isEmpty {
            lines.append(otherAccountsDivider())
            lines += otherRowsForTesting
        }
        lines.forEach { AccountUsageFleetTableStructure.append($0, to: table.lines) }

        rowsHeightConstraint?.constant = min(documentHeight, fleet.popoverMaximumHeight)
        let tableWidth = max(columns.rowWidth, ProjectDefaultAccountsEditorDefaults.minimumRowWidth)
        widthConstraint?.constant = tableWidth + scroller
        // The popover follows: a login added, removed or read can change the table's size.
        // Measured on the content rather than the root, which carries AppKit's pair for the size
        // set here last: measured there, a list that got shorter kept the height it had, with
        // the slack spread through its caption.
        view.layoutSubtreeIfNeeded()
        let fitting = content.fittingSize
        preferredContentSize = NSSize(
            width: fitting.width + 2 * Design.Spacing.inset,
            height: fitting.height + 2 * Design.Spacing.inset
        )
    }

    private func listedItem(
        _ accountID: AccountID,
        account: AgentAccount?,
        state: ProjectAccountOrder.State,
        now: Date
    ) -> AccountUsageFleetItem {
        var reason: String?
        if case .unavailable = state {
            reason = ProjectDefaultAccountsPresentation.stateLine(state, at: now)
        }
        return AccountUsageFleetItem(
            account: account ?? Self.undiscovered(accountID),
            reading: readingProvider(accountID),
            isCurrent: false,
            allowsHandoff: false,
            marker: accountID == next ? .nextChat : nil,
            unavailableReason: reason
        )
    }

    /// A listed login discovery no longer finds, under the handle it was listed by. Its name is
    /// the handle's, as stated, so naming it walks no sibling logins.
    private static func undiscovered(_ accountID: AccountID) -> AgentAccount {
        AgentAccount(
            provider: accountID.provider,
            handle: accountID.handle,
            configPath: "",
            displayName: accountID.handle.name,
            isEnabled: false,
            presentationNameIsResolved: true
        )
    }

    private func listedRow(
        _ item: AccountUsageFleetItem,
        at index: Int,
        columns: AccountUsageFleetColumns,
        now: Date
    ) -> AccountUsageFleetRowView {
        let defaults = ProjectDefaultAccountsEditorDefaults.self
        let accountID = list[index]
        let name = item.listedName
        let remove = control(
            .remove,
            for: accountID,
            symbol: defaults.removeSymbol,
            accessibility: pick == .inOrder
                ? L10n.format("Remove %@ from the order", name)
                : L10n.format("Remove %@ from this project's accounts", name),
            identifier: "project-default-accounts.remove.\(index)"
        ) { [weak self] in self?.remove(at: index) }

        var rowControls = [remove]
        if pick == .inOrder {
            let up = control(
                .moveUp,
                for: accountID,
                symbol: defaults.moveUpSymbol,
                accessibility: L10n.format("Move %@ up", name),
                identifier: "project-default-accounts.up.\(index)"
            ) { [weak self] in self?.move(at: index, by: -1) }
            up.isEnabled = index > 0
            let down = control(
                .moveDown,
                for: accountID,
                symbol: defaults.moveDownSymbol,
                accessibility: L10n.format("Move %@ down", name),
                identifier: "project-default-accounts.down.\(index)"
            ) { [weak self] in self?.move(at: index, by: 1) }
            down.isEnabled = index < list.count - 1
            rowControls = [up, down, remove]
        }

        let row = AccountUsageFleetRowView(
            item: item,
            now: now,
            limits: limitsProvider(accountID),
            columns: columns,
            showsRule: index > 0,
            controls: rowControls
        )
        row.setAccessibilityIdentifier("project-default-accounts.listed.\(index)")
        return row
    }

    private func otherRow(
        _ item: AccountUsageFleetItem,
        at index: Int,
        columns: AccountUsageFleetColumns,
        now: Date
    ) -> AccountUsageFleetRowView {
        let accountID = item.account.id
        let add = control(
            .add,
            for: accountID,
            symbol: ProjectDefaultAccountsEditorDefaults.addSymbol,
            accessibility: L10n.format("Add %@ to the order", item.listedName),
            identifier: "project-default-accounts.add.\(accountID.rawValue)"
        ) { [weak self] in self?.add(accountID) }
        let row = AccountUsageFleetRowView(
            item: item,
            now: now,
            limits: limitsProvider(accountID),
            columns: columns,
            showsRule: index > 0,
            controls: [add]
        )
        row.setAccessibilityIdentifier("project-default-accounts.other.\(accountID.rawValue)")
        return row
    }

    /// The break before the logins outside the list, and what being outside it means.
    private func otherAccountsDivider() -> NSView {
        let divider = AccountUsageFleetTableStructure.divider(
            L10n.string("Other accounts"),
            help: SettingsUI.help(
                "Other accounts",
                "An account that is not in the order is never chosen for this project on your behalf. You can still pick it for one chat in the composer.",
                "An account counts as out when a window that meters the chat's model is at 92% of its limit — or of your own limit, when you set a tighter one. An account whose usage is not known yet keeps its place."
            )
        )
        divider.setAccessibilityIdentifier("project-default-accounts.other-accounts")
        return divider
    }

    private func control(
        _ action: Action,
        for accountID: AccountID,
        symbol: String,
        accessibility: String,
        identifier: String,
        perform: @escaping () -> Void
    ) -> ThemedIconButton {
        let button = ThemedIconButton(
            symbolName: symbol,
            accessibility: accessibility,
            target: .inline,
            inkSource: .chrome
        )
        button.toolTip = accessibility
        button.setAccessibilityIdentifier(identifier)
        button.onPress = perform
        controls[ControlKey(accountID: accountID, action: action)] = button
        return button
    }

    /// The control the keyboard is on, by login and action, so a rebuild can find it again.
    private func keyboardFocusedControl() -> ControlKey? {
        guard isViewLoaded,
              let focused = view.window?.firstResponder as? ThemedIconButton else { return nil }
        return controls.first { $0.value === focused }?.key
    }

    /// Puts the keyboard back on the login it was on: on the same control when it is still
    /// there and can be pressed, else on that login's first one that can (a login moved to the
    /// top loses Move up, a removed one gains Add).
    private func restoreFocus(_ key: ControlKey) {
        let preference = [key.action] + Action.allCases.filter { $0 != key.action }
        guard isViewLoaded,
              let window = view.window,
              let control = preference
                .compactMap({ controls[ControlKey(accountID: key.accountID, action: $0)] })
                .first(where: \.isEnabled) else { return }
        window.makeFirstResponder(control)
        control.scrollToVisible(control.bounds)
    }
}

// MARK: - Defaults

enum ProjectDefaultAccountsEditorDefaults {
    /// The most controls a row carries: Move up, Move down and Remove. Every row's control
    /// column is this wide, so Remove and Add end on one line, and switching to Most room, which
    /// drops the arrows, does not narrow the popover under the pointer that chose it.
    static let controlsPerRow = 3
    static let moveUpSymbol = "chevron.up"
    static let moveDownSymbol = "chevron.down"
    static let removeSymbol = "xmark"
    static let addSymbol = "plus"

    /// The table is as wide as its columns, between the bounds the All Accounts popover keeps;
    /// past the ceiling, the windows that do not fit are counted at the end of each row.
    static var minimumRowWidth: CGFloat {
        Design.AccountUsageFleet.popoverMinimumWidth - 2 * Design.Spacing.inset
    }

    static var maximumRowWidth: CGFloat {
        Design.AccountUsageFleet.popoverMaximumWidth - 2 * Design.Spacing.inset
    }
}
