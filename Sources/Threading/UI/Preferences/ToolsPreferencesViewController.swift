import AppKit

/// The Tools page: what Threading exposes to the agents it launches over MCP, grouped, with a
/// switch per group.
///
/// The switch is per group rather than per tool on purpose — several tools only make sense as a
/// set (clicking a page you never opened, activating a tab you never listed) — and each group
/// lists the tools it carries so the page doubles as documentation of what an agent can reach.
///
/// Each group is a **collapsed card**: the decision (the switch) and the group's size sit on
/// the header, the per-tool documentation unfolds on demand. Fully unfolded, ten groups listed
/// seventy-odd tool rows and the browser group alone was a screen and a half — the page read
/// as a wall, and Website Access at its foot was effectively unreachable.
@MainActor
final class ToolsPreferencesViewController: NSViewController {

    // MARK: - Properties

    /// The groups whose tool documentation the user has unfolded, by group id. A view state,
    /// not a preference — the same session-only fold Storage keeps for its checkouts.
    private var expandedGroups: Set<String> = []
    private var proxyAccessForgotten = false
    private let appEvents = AppEventObservations()
    private var pageView: SettingsPageView?
    private let groupOverride: [MCPToolGroup]?
    private let browserAccessStore: BrowserAccessStore
    private let chromeAutomationProfile: ChromeAutomationProfile
    private var persistentOriginKeys: [String] = []
    private var persistentSessionIDs: [SessionID] = []
    private let credentialStore: BrowserCredentialStore
    private let projects: ProjectStore
    private let networkCaptureSettings: BrowserNetworkCaptureSettings
    private let mailPolicyController: MailPolicySettingsController
    private var credentialProvider: BrowserCredentialProvider = .fallback
    private var storedCredentials: [BrowserCredentialIdentity] = []
    private var onePasswordItems: [BrowserCredentialIdentity] = []
    private var exemptSubmissions: [BrowserSubmissionExemptions.Grant] = []
    private var extensionSections: [ExtensionSettingsSectionModel] = []

    /// The complete page ordering is cheap value state. AppKit owns only the cells around the
    /// viewport, so an expanded Browser group no longer leaves hundreds of views and constraints
    /// alive after it scrolls away.
    private enum PresentationRow {
        case groupsCaption
        case group(Int)
        case tool(group: Int, tool: Int)
        case groupFooter(Int)
        case browserSignInCaption
        case policyCaption
        case proxyClientAccess
        case mailChainLimit
        case browserNetworkCaption
        case browserNetworkField(BrowserNetworkCaptureField)
        case browserSignInProvider
        case browserSignInOnePasswordEmpty
        case browserSignInOnePasswordIdentity(Int)
        case browserSignInOnePasswordAdd
        case browserSignInVaultEmpty
        case browserSignInVaultIdentity(Int)
        case browserSignInVaultAdd
        case browserSignInSubmissionExemption(Int)
        case chromeAutomationCaption
        case chromeAutomation
        case websiteAccessCaption
        case websiteAccessEmpty
        case websiteAccessOrigin(Int)
        case websiteAccessSession(Int)
        case websiteAccessRevokeAll
        case extensionCaption(Int)
        case extensionField(section: Int, field: Int)
    }

    private var presentationRows: [PresentationRow] = []

    private lazy var tableView: ThemedGroupedTableView = {
        let table = ThemedGroupedTableView()
        let column = NSTableColumn(
            identifier: NSUserInterfaceItemIdentifier("ToolsSettingsContent")
        )
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.selectionHighlightStyle = .none
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.intercellSpacing = .zero
        table.rowHeight = ToolsPreferencesDefaults.estimatedRowHeight
        table.usesAutomaticRowHeights = true
        table.autoresizingMask = [.width]
        table.delegate = self
        table.dataSource = self
        return table
    }()

    private lazy var scrollView: ThemedScrollView = {
        let scroll = ThemedScrollView()
        scroll.hasVerticalScroller = true
        scroll.setAccessibilityIdentifier("settings.tools.content")
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = tableView
        return scroll
    }()

    /// Hosts whose accounts are worth more than a vault without a biometric gate protects.
    ///
    /// Deliberately short and honestly incomplete: it catches the mistake someone makes while
    /// hurrying, not a determined user, and a long list would imply a completeness it cannot have.
    static let wellKnownIdentityHosts = [
        "google.com", "apple.com", "icloud.com", "github.com", "gitlab.com",
        "microsoftonline.com", "live.com", "okta.com", "amazon.com", "facebook.com"
    ]

    convenience init(groups: [MCPToolGroup]? = nil) {
        self.init(groups: groups, browserAccessStore: BrowserAccessStore())
    }

    init(
        groups: [MCPToolGroup]?,
        browserAccessStore: BrowserAccessStore,
        chromeAutomationProfile: ChromeAutomationProfile = .shared,
        credentialStore: BrowserCredentialStore = BrowserCredentialStore(),
        projects: ProjectStore = .shared,
        networkCaptureSettings: BrowserNetworkCaptureSettings = .shared,
        mailbox: MacMailbox = .shared
    ) {
        groupOverride = groups
        self.browserAccessStore = browserAccessStore
        self.chromeAutomationProfile = chromeAutomationProfile
        self.credentialStore = credentialStore
        self.projects = projects
        self.networkCaptureSettings = networkCaptureSettings
        mailPolicyController = MailPolicySettingsController(mailbox: mailbox)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var displayedGroups: [MCPToolGroup] {
        groupOverride ?? MCPToolCatalog.allGroups
    }

    // MARK: - Lifecycle

    override func loadView() {
        let root = ToolsSettingsRootView()
        root.onReveal = { [weak self] title in
            self?.prepareToRevealSettingsRow(title) ?? false
        }
        view = root
        render()
        Task { await mailPolicyController.load() }
        appEvents.observe(MCPExternalToolsDidChange.self) { [weak self] _ in
            self?.render()
        }
        appEvents.observe(BrowserNetworkCaptureDidChange.self) { [weak self] _ in self?.render() }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let width = tableView.tableColumns.first?.width ?? tableView.bounds.width
        tableView.enumerateAvailableRowViews { rowView, _ in
            for cell in rowView.subviews {
                (cell as? ThemedVirtualTableCell)?.setColumnWidth(width)
            }
        }
    }

    // MARK: - Setup

    private func render() {
        guard isViewLoaded else { return }
        extensionSections = ExtensionSettingsRenderer.hostSectionModels(for: .tools)
        credentialProvider = BrowserCredentialPreference.provider
        onePasswordItems = credentialProvider == .onePassword && OnePasswordCLI.isInstalled
            ? OnePasswordItemStore.identities()
            : []
        storedCredentials = credentialProvider == .threadingVault
            ? credentialStore.identities()
            : []
        exemptSubmissions = BrowserSubmissionExemptions.shared.grants
        persistentOriginKeys = browserAccessStore.allowedOrigins.sorted()
        persistentSessionIDs = browserAccessStore.allowedSessions.sorted {
            $0.uuidString < $1.uuidString
        }
        presentationRows = makePresentationRows()
        updateCardDecorations()

        if let pageView {
            pageView.updateSummary(enabledSummary)
            tableView.reloadData()
            return
        }

        let page = SettingsUI.listPage(
            title: "Tools",
            summary: enabledSummary,
            body: scrollView
        )
        pageView = page
        page.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: view.topAnchor),
            page.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            page.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
    }

    private var enabledSummary: String {
        let enabled = displayedGroups.filter { MCPToolCatalog.isEnabled($0) }.count
        return L10n.format(
            "%lld of %lld tool groups enabled",
            Int64(enabled),
            Int64(displayedGroups.count)
        )
    }

    private func makePresentationRows() -> [PresentationRow] {
        var rows: [PresentationRow] = [.groupsCaption]
        for (groupIndex, group) in displayedGroups.enumerated() {
            rows.append(.group(groupIndex))
            if expandedGroups.contains(group.id) {
                rows.append(contentsOf: group.tools.indices.map {
                    .tool(group: groupIndex, tool: $0)
                })
                if hasFooter(group) {
                    rows.append(.groupFooter(groupIndex))
                }
            }
        }
        rows.append(contentsOf: [.policyCaption, .mailChainLimit, .proxyClientAccess])
        rows.append(.browserNetworkCaption)
        rows.append(contentsOf: BrowserNetworkCaptureField.allCases.map(PresentationRow.browserNetworkField))
        rows.append(contentsOf: [.browserSignInCaption, .browserSignInProvider])
        switch credentialProvider {
        case .systemAutoFill:
            break
        case .onePassword where OnePasswordCLI.isInstalled:
            if onePasswordItems.isEmpty {
                rows.append(.browserSignInOnePasswordEmpty)
            } else {
                rows.append(contentsOf: onePasswordItems.indices.map(
                    PresentationRow.browserSignInOnePasswordIdentity
                ))
                rows.append(.browserSignInOnePasswordAdd)
            }
        case .onePassword:
            break
        case .threadingVault:
            if storedCredentials.isEmpty {
                rows.append(.browserSignInVaultEmpty)
            } else {
                rows.append(contentsOf: storedCredentials.indices.map(
                    PresentationRow.browserSignInVaultIdentity
                ))
                rows.append(.browserSignInVaultAdd)
            }
        }
        rows.append(contentsOf: exemptSubmissions.indices.map(
            PresentationRow.browserSignInSubmissionExemption
        ))
        rows.append(contentsOf: [.chromeAutomationCaption, .chromeAutomation, .websiteAccessCaption])
        if persistentOriginKeys.isEmpty && persistentSessionIDs.isEmpty {
            rows.append(.websiteAccessEmpty)
        } else {
            rows.append(contentsOf: persistentOriginKeys.indices.map(
                PresentationRow.websiteAccessOrigin
            ))
            rows.append(contentsOf: persistentSessionIDs.indices.map(
                PresentationRow.websiteAccessSession
            ))
            rows.append(.websiteAccessRevokeAll)
        }
        for (sectionIndex, section) in extensionSections.enumerated() {
            if section.visibleTitle != nil {
                rows.append(.extensionCaption(sectionIndex))
            }
            rows.append(contentsOf: section.fields.indices.map {
                .extensionField(section: sectionIndex, field: $0)
            })
        }
        return rows
    }

    /// The card a row is painted in; `nil` for a caption, which stands above its card.
    private enum Card: Equatable {
        case groups, policy, signIn, network, chrome, websites
        case extensionSection(Int)
    }

    private func card(for row: PresentationRow) -> Card? {
        switch row {
        case .groupsCaption, .policyCaption, .browserSignInCaption, .browserNetworkCaption,
             .chromeAutomationCaption, .websiteAccessCaption, .extensionCaption:
            return nil
        case .group, .tool, .groupFooter:
            return .groups
        case .mailChainLimit, .proxyClientAccess:
            return .policy
        case .browserSignInProvider, .browserSignInOnePasswordEmpty,
             .browserSignInOnePasswordIdentity, .browserSignInOnePasswordAdd,
             .browserSignInVaultEmpty, .browserSignInVaultIdentity,
             .browserSignInVaultAdd, .browserSignInSubmissionExemption:
            return .signIn
        case .browserNetworkField:
            return .network
        case .chromeAutomation:
            return .chrome
        case .websiteAccessEmpty, .websiteAccessOrigin, .websiteAccessSession,
             .websiteAccessRevokeAll:
            return .websites
        case .extensionField(let section, _):
            return .extensionSection(section)
        }
    }

    /// Every card on the page is the table's to paint: one per run of rows that share a card,
    /// inset by exactly the run's outer row insets so the surface starts where its first row's
    /// content does and ends where its last row's does. The tool groups are one card — twenty
    /// cards of one row each read as twenty sections, and the gaps between them were half the
    /// page.
    private func updateCardDecorations() {
        var decorations: [ThemedTableCardDecoration] = []
        var runStart: Int?
        for index in presentationRows.indices {
            guard let current = card(for: presentationRows[index]) else { continue }
            let first = runStart ?? index
            runStart = first
            let next = presentationRows.indices.contains(index + 1)
                ? card(for: presentationRows[index + 1])
                : nil
            guard next != current else { continue }
            decorations.append(ThemedTableCardDecoration(
                rows: first...index,
                topInset: topInset(forRowAt: first),
                bottomInset: bottomInset(forRowAt: index)
            ))
            runStart = nil
        }
        tableView.cardDecorations = decorations
    }

    /// One group, folded: the switch and the group's size on the header, the per-tool
    /// documentation as detail rows only while unfolded.
    private func groupHeader(_ group: MCPToolGroup, index: Int) -> NSView {
        let enabled = MCPToolCatalog.isEnabled(group)
        let available = MCPToolCatalog.isAvailable(group)

        let toggle = ThemedToggle()
        toggle.state = enabled ? .on : .off
        toggle.isEnabled = available
        toggle.tag = index
        toggle.target = self
        toggle.action = #selector(groupToggled(_:))
        toggle.setAccessibilityLabel(group.title)

        let expanded = expandedGroups.contains(group.id)
        let groupID = group.id
        return SettingsUI.disclosureHeader(
            title: group.title,
            subtitle: group.summary,
            summary: toolCount(group.tools.count),
            control: toggle,
            isExpanded: expanded,
            accessibilityIdentifier: "settings.tools.group.\(groupID)",
            onToggle: { [weak self] nowExpanded in
                self?.setGroup(groupID, expanded: nowExpanded)
            }
        )
    }

    /// Inserts or removes only this group's tool rows. The table keeps the scroll position and
    /// every unrelated visible control in place; an offscreen group changes as model state only.
    func setGroup(_ groupID: String, expanded: Bool) {
        guard let header = presentationRows.firstIndex(where: {
            guard case .group(let index) = $0,
                  displayedGroups.indices.contains(index) else { return false }
            return displayedGroups[index].id == groupID
        }), case .group(let groupIndex) = presentationRows[header] else { return }

        let group = displayedGroups[groupIndex]
        let wasExpanded = expandedGroups.contains(groupID)
        guard wasExpanded != expanded else { return }

        if expanded {
            expandedGroups.insert(groupID)
            let rows: [PresentationRow] = group.tools.indices.map {
                .tool(group: groupIndex, tool: $0)
            } + (hasFooter(group) ? [.groupFooter(groupIndex)] : [])
            if !rows.isEmpty {
                let range = (header + 1)..<(header + 1 + rows.count)
                presentationRows.insert(contentsOf: rows, at: header + 1)
                tableView.insertRows(at: IndexSet(integersIn: range), withAnimation: [])
            }
        } else {
            expandedGroups.remove(groupID)
            let count = group.tools.count + (hasFooter(group) ? 1 : 0)
            if count > 0 {
                let range = (header + 1)..<(header + 1 + count)
                presentationRows.removeSubrange(range)
                tableView.removeRows(at: IndexSet(integersIn: range), withAnimation: [])
            }
        }

        updateCardDecorations()
        tableView.reloadData(forRowIndexes: IndexSet(integer: header), columnIndexes: IndexSet(integer: 0))
    }

    private func toolCount(_ count: Int) -> String {
        count == 1
            ? L10n.string("1 tool")
            : L10n.format("%lld tools", Int64(count))
    }

    /// One tool: its glyph, its name and one-line description, and the raw tool name an agent
    /// actually calls, in monospace on the trailing edge.
    private func toolRow(_ tool: MCPToolInfo) -> NSView {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: nil)
        icon.contentTintColor = Design.Text.secondary
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.widthAnchor.constraint(equalToConstant: ToolsPreferencesDefaults.iconWidth).isActive = true

        let title = NSTextField(labelWithString: tool.title)
        title.applyFont(.body)
        title.textColor = Design.Text.label

        // Wrapping, not a truncating single line: a non-wrapping label's full width is a
        // demand the stack passes outward, and under a monospace theme the longest detail
        // pushed the whole page 126pt past its pane — the pane's own pins were what broke.
        let detail = NSTextField(wrappingLabelWithString: tool.detail)
        detail.applyFont(.subheading)
        detail.textColor = Design.Text.secondary

        let labels = NSStackView(views: [title, detail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = Design.Spacing.hairline
        // The labels take the row's slack, not a spacer: a wrapping detail has no intrinsic
        // width to argue with, and against a spacer willing to grow it collapsed to its
        // narrowest wrap — five short lines in a row that was mostly empty. The same fix
        // `SettingsUI.row` documents.
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let name = NSTextField(labelWithString: tool.name)
        name.applyFont(.compactToolName)
        name.textColor = Design.Text.tertiary
        name.setContentHuggingPriority(.required, for: .horizontal)
        name.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = NSStackView(views: [icon, labels, name])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = Design.Spacing.medium
        return row
    }

    private func supervisionFooter() -> NSView {
        let label = NSTextField(wrappingLabelWithString: L10n.string(
            "This switch is the global master. Manager grants stay stored but are inert while "
                + "it is off. Start a manager from a project's + menu, or make and revoke one "
                + "from a chat's menu."
        ))
        label.applyFont(.subheading)
        label.textColor = Design.Text.secondary
        return SettingsUI.fullRow(label)
    }

    private func hasFooter(_ group: MCPToolGroup) -> Bool {
        group.id == MCPToolCatalog.supervision.id || group.id == MCPToolCatalog.project.id
    }

    private func projectFooter() -> NSView {
        let policies = SessionCheckoutAuthorityPolicy.allCases
        let control = ThemedSegmentedControl()
        control.configure(
            titles: [
                L10n.string("Always Ask"),
                L10n.string("Explicit Requests"),
                L10n.string("Same Repository")
            ],
            selectedIndex: policies.firstIndex(
                of: AppSettings.shared.sessionCheckoutAuthorityPolicy
            ) ?? 1
        )
        control.onSelect = { index in
            guard policies.indices.contains(index) else { return }
            AppSettings.shared.sessionCheckoutAuthorityPolicy = policies[index]
        }
        control.setAccessibilityIdentifier("settings.tools.project.checkout-move-policy")
        return SettingsUI.row(
            title: L10n.string("Agents may move chats between checkouts"),
            subtitle: L10n.string(
                "Explicit Requests lets an agent carry out a move the user asked for, while "
                    + "agent-initiated moves still require approval."
            ),
            control: control
        )
    }

    /// A catalogue result may name the Project footer while its tool group is folded and its
    /// virtual row does not exist. Match against the footer's actual built anchor, then unfold
    /// only that group and ask the table to vend the destination before reveal searches again.
    private func prepareToRevealSettingsRow(_ title: String) -> Bool {
        if title == L10n.string(MailPolicySettingsController.title), let row = presentationRows.firstIndex(where: {
            if case .mailChainLimit = $0 { return true }
            return false
        }) {
            tableView.scrollRowToVisible(row)
            _ = tableView.view(atColumn: 0, row: row, makeIfNecessary: true)
            tableView.layoutSubtreeIfNeeded()
            return true
        }
        if title == L10n.string("Proxy client access"), let row = presentationRows.firstIndex(where: {
            if case .proxyClientAccess = $0 { return true }
            return false
        }) {
            tableView.scrollRowToVisible(row)
            _ = tableView.view(atColumn: 0, row: row, makeIfNecessary: true)
            tableView.layoutSubtreeIfNeeded()
            return true
        }
        if let field = BrowserNetworkCaptureField.allCases.first(where: {
            L10n.string($0.title) == title
        }), let row = presentationRows.firstIndex(where: {
            if case .browserNetworkField(let value) = $0 { return value == field }
            return false
        }) {
            tableView.scrollRowToVisible(row)
            _ = tableView.view(atColumn: 0, row: row, makeIfNecessary: true)
            tableView.layoutSubtreeIfNeeded()
            return true
        }
        guard SettingsRowAnchor.find(title: title, in: projectFooter()) != nil,
              let groupIndex = displayedGroups.firstIndex(where: {
                $0.id == MCPToolCatalog.project.id
              }) else { return false }

        let group = displayedGroups[groupIndex]
        if !expandedGroups.contains(group.id) {
            setGroup(group.id, expanded: true)
        }
        guard let row = presentationRows.firstIndex(where: {
            guard case .groupFooter(let index) = $0 else { return false }
            return index == groupIndex
        }) else { return false }

        tableView.scrollRowToVisible(row)
        _ = tableView.view(atColumn: 0, row: row, makeIfNecessary: true)
        tableView.layoutSubtreeIfNeeded()
        return true
    }

    /// The one place the signed-in Chrome profile can be created, because creating it is the one
    /// part of that feature an agent must not be able to do.
    ///
    /// It sits on Tools rather than on Privacy: what it grants is not a permission Threading
    /// holds, it is a browser an agent can be pointed at — the same question the switches above
    /// and Website Access below answer.
    private func chromeAutomationRow() -> NSView {
        let badge: ThemedStatusBadge
        let subtitle: String
        let help: HelpTopic
        var button: NSView?
        switch chromeAutomationProfile.state {
        case .chromeMissing:
            badge = ThemedStatusBadge(L10n.string("Chrome not installed"), tone: .neutral)
            subtitle = "Needs Google Chrome."
            help = SettingsUI.help(
                "Automation profile",
                "Agents can still use Threading's own browser and the isolated test browser. "
                    + "A signed-in automation profile needs real Chrome."
            )
        case .notSetUp:
            badge = ThemedStatusBadge(L10n.string("Not set up"), tone: .neutral)
            subtitle = "A separate Chrome profile for sites you sign in to."
            help = SettingsUI.help(
                "Automation profile",
                "Opens a separate Chrome on a profile of Threading's own. Sign in to the sites "
                    + "you want agents to reach and install your password manager's extension there.",
                "Threading never reads a password, a cookie, or a Keychain item."
            )
            button = SettingsUI.button(
                "Set Up Automation Profile",
                target: self,
                action: #selector(setUpChromeAutomationProfile)
            )
        case .ready:
            badge = ThemedStatusBadge(L10n.string("Ready"), tone: .positive)
            subtitle = "Agents use it only for websites you allow."
            help = SettingsUI.help(
                "Automation profile",
                "Agents may use this profile only for websites you allow, one run at a time, and "
                    + "it opens visibly so you can see what it does.",
                "Sign in to another site by opening it again."
            )
            button = SettingsUI.button(
                "Open Automation Profile",
                target: self,
                action: #selector(setUpChromeAutomationProfile)
            )
        }
        return SettingsUI.row(
            title: "Automation profile",
            subtitle: subtitle,
            help: help,
            control: SettingsUI.controlGroup([badge] + [button].compactMap { $0 })
        )
    }

    /// Where an agent's sign-in values come from, and the test accounts it may use.
    ///
    /// Called **Browser Sign-In** and its entries **test credentials**, never "password manager".
    /// The naming is a guardrail, not decoration: the dominant failure mode of a deliberately
    /// weaker vault is people putting real credentials in it because it was convenient, and what
    /// the screen calls itself is most of what prevents that.
    private func browserSignInProviderRow() -> NSView {
        let picker = SettingsUI.popUp(target: self, action: #selector(credentialProviderChanged(_:)))
        for provider in BrowserCredentialProvider.allCases {
            picker.addItem(withTitle: Self.providerTitle(provider))
        }
        picker.selectItem(at: BrowserCredentialProvider.allCases.firstIndex(
            of: credentialProvider
        ) ?? 0)

        return SettingsUI.row(
            title: L10n.string("Sign-in values come from"),
            subtitle: Self.providerSummary(credentialProvider),
            help: HelpTopic(
                title: Self.providerTitle(credentialProvider),
                paragraphs: [Self.providerExplanation(credentialProvider)]
            ),
            control: picker,
            localizes: false
        )
    }

    private func browserNetworkRow(_ field: BrowserNetworkCaptureField) -> NSView {
        let toggle = ThemedToggle()
        toggle.state = networkCaptureSettings.options[field] ? .on : .off
        toggle.tag = field.rawValue
        toggle.target = self
        toggle.action = #selector(networkCaptureToggled(_:))
        toggle.setAccessibilityLabel(L10n.string(field.title))
        toggle.setAccessibilityIdentifier("settings.tools.network.\(field.rawValue)")
        return SettingsUI.row(
            title: field.title,
            subtitle: field == .requestBody || field == .responseBody
                ? "Text payloads up to 8 KiB, readable to agents once captured."
                : "Page-visible fetch/XHR headers, with sensitive values redacted.",
            control: toggle
        )
    }

    @objc private func networkCaptureToggled(_ sender: ThemedToggle) {
        guard let field = BrowserNetworkCaptureField(rawValue: sender.tag) else { return }
        var options = networkCaptureSettings.options
        options[field] = sender.state == .on
        networkCaptureSettings.options = options
    }

    private func browserSignInOnePasswordEmptyRow() -> NSView {
        SettingsUI.row(
            title: "No 1Password items linked",
            subtitle: """
                Point an origin at a 1Password item and agents can sign in to it without you \
                typing anything.
                """,
            control: SettingsUI.button(
                "Link…",
                target: self,
                action: #selector(addOnePasswordItem)
            )
        )
    }

    private func browserSignInOnePasswordIdentityRow(at index: Int) -> NSView {
        guard onePasswordItems.indices.contains(index) else { return NSView() }
        let identity = onePasswordItems[index]
        let remove = SettingsUI.button(
            "Remove",
            target: self,
            action: #selector(removeOnePasswordItem(_:))
        )
        remove.tag = index
        return SettingsUI.row(
            title: "\(identity.label) — \(identity.originKey)",
            subtitle: OnePasswordItemStore.reference(for: identity) ?? "",
            control: remove,
            localizes: false
        )
    }

    private func browserSignInOnePasswordAddRow() -> NSView {
        SettingsUI.row(
            title: "Another 1Password item",
            subtitle: "Threading stores the reference only. 1Password holds the value.",
            control: SettingsUI.button(
                "Link…",
                target: self,
                action: #selector(addOnePasswordItem)
            )
        )
    }

    private func browserSignInVaultEmptyRow() -> NSView {
        SettingsUI.row(
            title: "No test credentials stored",
            subtitle: """
                Add a throwaway account and agents can sign in to that exact origin without you \
                typing it. Never store a real account here.
                """,
            control: SettingsUI.button(
                "Add…",
                target: self,
                action: #selector(addTestCredential)
            )
        )
    }

    private func browserSignInVaultIdentityRow(at index: Int) -> NSView {
        guard storedCredentials.indices.contains(index) else { return NSView() }
        let identity = storedCredentials[index]
        let remove = SettingsUI.button(
            "Remove",
            target: self,
            action: #selector(removeTestCredential(_:))
        )
        remove.tag = index
        return SettingsUI.row(
            title: "\(identity.label) — \(identity.originKey)",
            subtitle: "Agents may fill this account on this exact origin.",
            control: remove
        )
    }

    private func browserSignInVaultAddRow() -> NSView {
        SettingsUI.row(
            title: L10n.string("Another test account"),
            subtitle: KeychainStoragePolicy.storageDescription(
                isShellReachable: BrowserCredentialStore.isShellReachable
            ),
            control: SettingsUI.button(
                "Add…",
                target: self,
                action: #selector(addTestCredential)
            ),
            localizes: false
        )
    }

    private func browserSignInSubmissionExemptionRow(at index: Int) -> NSView {
        guard exemptSubmissions.indices.contains(index) else { return NSView() }
        let exemption = exemptSubmissions[index]
        let sessionName = projects.session(withID: exemption.sessionID)?.displayTitle
            ?? L10n.string("This session")
        let revoke = SettingsUI.button(
            "Ask Again",
            target: self,
            action: #selector(revokeSubmissionExemption(_:))
        )
        revoke.tag = index
        return SettingsUI.row(
            title: "\(sessionName) — \(exemption.originKey)",
            subtitle: L10n.string("""
                Forms submit here without asking. This lasts until you quit Threading and is \
                never written to disk.
                """),
            control: revoke,
            localizes: false
        )
    }

    private static func providerTitle(_ provider: BrowserCredentialProvider) -> String {
        switch provider {
        case .systemAutoFill: return L10n.string("macOS AutoFill and password managers")
        case .threadingVault: return L10n.string("Threading test credentials")
        case .onePassword: return L10n.string("1Password")
        }
    }

    /// The chosen source in one line, for the row; `providerExplanation` is its "?".
    private static func providerSummary(_ provider: BrowserCredentialProvider) -> String {
        switch provider {
        case .systemAutoFill:
            return L10n.string("Threading never sees a password.")
        case .threadingVault:
            return L10n.string("Agents fill the test accounts stored below.")
        case .onePassword:
            return OnePasswordCLI.isInstalled
                ? L10n.string("Agents fill the 1Password items listed below.")
                : L10n.string("Needs the 1Password command line.")
        }
    }

    private static func providerExplanation(_ provider: BrowserCredentialProvider) -> String {
        switch provider {
        case .systemAutoFill:
            return L10n.string("""
                Threading never sees a password. When an agent reaches a sign-in field the \
                browser is revealed with that field focused, and you complete it.
                """)
        case .threadingVault:
            return L10n.string("""
                Agents may fill test accounts you store below, without asking, on the exact \
                origin each is stored for. Deliberately less protected than a password manager: \
                store only throwaway accounts. Everything else still asks.
                """)
        case .onePassword:
            return OnePasswordCLI.isInstalled
                ? L10n.string("""
                    Agents may fill the 1Password items you point at below, on the exact origin \
                    each is stored for. 1Password still authorizes every read, so it may ask you \
                    to unlock. Threading stores only the item reference, never the value.
                    """)
                : L10n.string("""
                    The 1Password command line (op) is not installed, so sign-in falls back to \
                    revealing the field for you. Install it from 1Password's developer settings.
                    """)
        }
    }

    private func websiteAccessEmptyRow() -> NSView {
        SettingsUI.row(
            title: "No persistent browser access",
            subtitle: """
                Agents can still ask for one-time access. Persistent website and chat grants \
                will appear here.
                """
        )
    }

    private func websiteAccessOriginRow(at index: Int) -> NSView {
        guard persistentOriginKeys.indices.contains(index) else { return NSView() }
        let revoke = SettingsUI.button(
            "Revoke",
            target: self,
            action: #selector(revokeWebsiteAccess(_:))
        )
        revoke.tag = index
        // The origin alone. Every row in this run means the same thing — agents may use this
        // origin in the signed-in browser — and the caption already says it; a list of sites
        // is read by scanning their names, which a repeated second line under each one hid.
        return SettingsUI.row(
            title: persistentOriginKeys[index],
            control: revoke,
            localizes: false
        )
    }

    private func websiteAccessSessionRow(at index: Int) -> NSView {
        guard persistentSessionIDs.indices.contains(index) else { return NSView() }
        let sessionID = persistentSessionIDs[index]
        let revoke = SettingsUI.button(
            "Revoke",
            target: self,
            action: #selector(revokeSessionWebsiteAccess(_:))
        )
        revoke.tag = index
        return SettingsUI.row(
            title: projects.session(withID: sessionID)?.displayTitle ?? sessionID.uuidString,
            subtitle: "This chat's agent may use every website in Threading's signed-in browser.",
            control: revoke
        )
    }

    private func websiteAccessRevokeAllRow() -> NSView {
        SettingsUI.row(
            title: "All persistent access",
            subtitle: "Website and chat grants are listed above. One-time grants end with the app.",
            control: SettingsUI.button(
                "Revoke All…",
                target: self,
                action: #selector(revokeAllWebsiteAccess)
            )
        )
    }

    // MARK: - Actions

    @objc private func forgetProxyClientIPs(_ sender: ThemedButton) {
        sender.isEnabled = false
        Task { [weak self] in
            await ProxyCaptureService.shared.revokeSavedClientAccess()
            self?.proxyAccessForgotten = true
            self?.render()
        }
    }

    @objc private func groupToggled(_ sender: ThemedToggle) {
        guard displayedGroups.indices.contains(sender.tag) else { return }
        let group = displayedGroups[sender.tag]
        AppSettings.shared.setToolGroup(group.id, enabled: sender.state == .on)
        if group.id == MCPToolCatalog.supervision.id {
            // Existing connections receive tools/list_changed and the plane's next admission
            // reads the switch directly. Stored role presentation deliberately remains intact.
            for sessionID in StateManager.shared.activeManagerSessionIDs() ?? [] {
                NotificationCenter.default.post(ControlGrantsDidChange(sessionID: sessionID))
            }
        }
        pageView?.updateSummary(enabledSummary)

        guard let header = presentationRows.firstIndex(where: {
            if case .group(let index) = $0 { return index == sender.tag }
            return false
        }) else { return }
        let end = expandedGroups.contains(group.id)
            ? min(header + group.tools.count, presentationRows.count - 1)
            : header
        tableView.reloadData(
            forRowIndexes: IndexSet(integersIn: header...end),
            columnIndexes: IndexSet(integer: 0)
        )
    }

    @objc private func setUpChromeAutomationProfile() {
        chromeAutomationProfile.openForSetup()
        // Chrome writes its profile the moment it opens, so the page's own state line is stale
        // as soon as the window appears. Rebuilding is this page's one update path.
        render()
    }

    @objc private func credentialProviderChanged(_ sender: ThemedPopUp) {
        let providers = BrowserCredentialProvider.allCases
        guard providers.indices.contains(sender.indexOfSelectedItem) else { return }
        BrowserCredentialPreference.provider = providers[sender.indexOfSelectedItem]
        render()
    }

    /// Adds one test credential.
    ///
    /// The origin is typed by the user and parsed through `BrowserOrigin`, so what is stored is
    /// the same key the fill compares against — a host typed with a path or a trailing slash
    /// cannot become an entry that never matches anything.
    ///
    /// A non-loopback origin needs the throwaway acknowledgement ticked. Loopback does not,
    /// because `localhost:3000` is the case this feature exists for and asking there would train
    /// people to tick it everywhere.
    @objc private func addTestCredential() {
        guard let window = view.window else { return }

        let originField = ThemedTextField()
        originField.placeholderString = L10n.string("http://localhost:3000")
        let labelField = ThemedTextField()
        labelField.placeholderString = L10n.string("admin")
        let usernameField = ThemedTextField()
        usernameField.placeholderString = L10n.string("Username or email (optional)")
        let passwordField = ThemedSecureField()
        passwordField.placeholderString = L10n.string("Test account password")

        let acknowledgement = ThemedCheckbox(
            title: L10n.string("This is a throwaway test account"),
            changed: { _ in }
        )

        let fields = NSStackView(views: [
            originField, labelField, usernameField, passwordField, acknowledgement
        ] as [NSView])
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.spacing = Design.Spacing.small
        for field in [originField, labelField, usernameField, passwordField] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: ToolsPreferencesDefaults.sheetFieldWidth)
                .isActive = true
        }

        // Through `ConfirmationAlert` rather than a bare `ThemedAlert`: this asks a question
        // whose answer grants a capability, and the registry is what states that it may never be
        // switched off.
        let request = ConfirmationRequest(
            prompt: .storeTestCredential,
            title: L10n.string("Add a Test Credential"),
            message: L10n.string("""
                Agents may fill this account, without asking, on this exact origin only. \
                Threading stores it in your Keychain without a Touch ID prompt, which is what \
                makes unattended filling possible — so store only an account you would not mind \
                losing.
                """),
            confirmTitle: L10n.string("Add"),
            accessory: fields
        )

        ConfirmationAlert.ask(request, in: window) { [weak self] confirmed in
            guard let self, confirmed else { return }
            self.saveTestCredential(
                origin: originField.stringValue,
                label: labelField.stringValue,
                username: usernameField.stringValue,
                password: passwordField.stringValue,
                acknowledged: acknowledgement.state == .on
            )
        }
    }

    private func saveTestCredential(
        origin rawOrigin: String,
        label rawLabel: String,
        username: String,
        password: String,
        acknowledged: Bool
    ) {
        let label = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        func refuse(_ reason: String) {
            // A plain themed alert, not a `ConfirmationRequest`: this states an outcome and
            // asks nothing, so it reads no response and needs no registered prompt.
            let alert = ThemedAlert()
            alert.alertStyle = .warning
            alert.messageText = L10n.string("The test credential was not added")
            alert.informativeText = reason
            alert.addButton(withTitle: L10n.string("OK"))
            if let window = view.window { alert.beginSheetModal(for: window) }
        }

        guard let url = URL(string: rawOrigin.trimmingCharacters(in: .whitespacesAndNewlines)),
              let origin = BrowserOrigin(url: url), !origin.host.isEmpty else {
            refuse(L10n.string("""
                Enter the origin as a full URL, for example http://localhost:3000 or \
                https://staging.example.com.
                """))
            return
        }
        guard !label.isEmpty else {
            refuse(L10n.string("Give the account a name so an agent can ask for it by name."))
            return
        }
        guard !password.isEmpty else {
            refuse(L10n.string("A test credential needs a password."))
            return
        }
        guard origin.isLocal || acknowledged else {
            refuse(L10n.format("""
                %@ is not on this machine. Tick “This is a throwaway test account” to store a \
                credential for it.
                """, origin.displayName))
            return
        }
        if Self.wellKnownIdentityHosts.contains(where: {
            origin.host == $0 || origin.host.hasSuffix("." + $0)
        }) {
            refuse(L10n.format("""
                %@ looks like a real account provider. Threading's test credentials are stored \
                without a Touch ID prompt so agents can use them unattended, which is not safe \
                for an account you care about.
                """, origin.displayName))
            return
        }

        do {
            let identity = BrowserCredentialIdentity(originKey: origin.key, label: label)
            try credentialStore.save(
                username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password,
                for: identity
            )
            ThreadingLogger.browser.info(
                "Browser test credential saved origin=\(identity.originKey, privacy: .private(mask: .hash)) label=\(identity.label, privacy: .private(mask: .hash))"
            )
            render()
        } catch {
            ThreadingLogger.browser.error(
                "Browser test credential save failed origin=\(origin.key, privacy: .private(mask: .hash)) label=\(label, privacy: .private(mask: .hash)) error=\(error.localizedDescription, privacy: .private(mask: .hash))"
            )
            refuse(error.localizedDescription)
        }
    }

    /// Links one origin to a 1Password item.
    ///
    /// The reference is validated before it is stored, so a typo is a settings error now rather
    /// than a sign-in that quietly hands back to the user weeks later.
    @objc private func addOnePasswordItem() {
        guard let window = view.window else { return }

        let originField = ThemedTextField()
        originField.placeholderString = L10n.string("http://localhost:3000")
        let labelField = ThemedTextField()
        labelField.placeholderString = L10n.string("admin")
        let referenceField = ThemedTextField()
        referenceField.placeholderString = L10n.string("op://Private/staging-admin")

        let fields = NSStackView(views: [originField, labelField, referenceField] as [NSView])
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.spacing = Design.Spacing.small
        for field in [originField, labelField, referenceField] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: ToolsPreferencesDefaults.sheetFieldWidth)
                .isActive = true
        }

        let request = ConfirmationRequest(
            prompt: .storeTestCredential,
            title: L10n.string("Link a 1Password Item"),
            message: L10n.string("""
                Agents may sign in with this item on this exact origin. Threading stores only the \
                reference — 1Password keeps the value and authorizes every read, so it may ask \
                you to unlock.
                """),
            confirmTitle: L10n.string("Link"),
            accessory: fields
        )

        ConfirmationAlert.ask(request, in: window) { [weak self] confirmed in
            guard let self, confirmed else { return }
            self.saveOnePasswordItem(
                origin: originField.stringValue,
                label: labelField.stringValue,
                reference: referenceField.stringValue
            )
        }
    }

    private func saveOnePasswordItem(origin rawOrigin: String, label rawLabel: String, reference: String) {
        let label = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        func refuse(_ reason: String) {
            let alert = ThemedAlert()
            alert.alertStyle = .warning
            alert.messageText = L10n.string("The 1Password item was not linked")
            alert.informativeText = reason
            alert.addButton(withTitle: L10n.string("OK"))
            if let window = view.window { alert.beginSheetModal(for: window) }
        }

        guard let url = URL(string: rawOrigin.trimmingCharacters(in: .whitespacesAndNewlines)),
              let origin = BrowserOrigin(url: url), !origin.host.isEmpty else {
            refuse(L10n.string("""
                Enter the origin as a full URL, for example http://localhost:3000 or \
                https://staging.example.com.
                """))
            return
        }
        guard !label.isEmpty else {
            refuse(L10n.string("Give the account a name so an agent can ask for it by name."))
            return
        }
        guard OnePasswordCLI.isValidItemReference(reference) else {
            refuse(L10n.string("""
                A 1Password reference names a vault and an item, like op://Private/staging-admin. \
                Do not include a field.
                """))
            return
        }

        OnePasswordItemStore.setReference(
            reference,
            for: BrowserCredentialIdentity(originKey: origin.key, label: label)
        )
        render()
    }

    @objc private func revokeSubmissionExemption(_ sender: ThemedButton) {
        guard exemptSubmissions.indices.contains(sender.tag) else { return }
        BrowserSubmissionExemptions.shared.revoke(exemptSubmissions[sender.tag])
        render()
    }

    @objc private func removeOnePasswordItem(_ sender: ThemedButton) {
        guard onePasswordItems.indices.contains(sender.tag) else { return }
        OnePasswordItemStore.remove(onePasswordItems[sender.tag])
        render()
    }

    @objc private func removeTestCredential(_ sender: ThemedButton) {
        guard storedCredentials.indices.contains(sender.tag) else { return }
        let identity = storedCredentials[sender.tag]
        do {
            try credentialStore.delete(identity)
            ThreadingLogger.browser.info(
                "Browser test credential removed origin=\(identity.originKey, privacy: .private(mask: .hash)) label=\(identity.label, privacy: .private(mask: .hash))"
            )
            render()
        } catch {
            ThreadingLogger.browser.error(
                "Browser test credential removal failed origin=\(identity.originKey, privacy: .private(mask: .hash)) label=\(identity.label, privacy: .private(mask: .hash)) error=\(error.localizedDescription, privacy: .private(mask: .hash))"
            )
            ThemedAlert(error: error).runModal()
        }
    }

    @objc private func revokeWebsiteAccess(_ sender: ThemedButton) {
        guard persistentOriginKeys.indices.contains(sender.tag) else { return }
        browserAccessStore.revoke(key: persistentOriginKeys[sender.tag])
        render()
    }

    @objc private func revokeSessionWebsiteAccess(_ sender: ThemedButton) {
        guard persistentSessionIDs.indices.contains(sender.tag) else { return }
        browserAccessStore.revoke(sessionID: persistentSessionIDs[sender.tag])
        render()
    }

    @objc private func revokeAllWebsiteAccess() {
        let request = ConfirmationRequest(
            prompt: .revokeAllWebsiteAccess,
            title: L10n.string("Revoke Persistent Website Access?"),
            message: L10n.string("""
                Agents will need to ask again before using these websites in Threading's signed-in \
                browser. Chat-wide grants are also revoked. One-time grants are unaffected.
                """),
            confirmTitle: L10n.string("Revoke All")
        )
        ConfirmationAlert.ask(request, in: view.window) { [weak self] confirmed in
            guard confirmed else { return }
            self?.browserAccessStore.revokeAll()
            self?.render()
        }
    }

}

/// The Tools page's answer to a settings search naming a row inside a folded virtual group.
private final class ToolsSettingsRootView: NSView, SettingsRowRevealing {
    var onReveal: ((String) -> Bool)?

    func prepareToReveal(title: String) -> Bool {
        onReveal?(title) ?? false
    }
}

// MARK: - Virtualized Page

extension ToolsPreferencesViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        presentationRows.count
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        false
    }

    func tableView(
        _ tableView: NSTableView,
        viewFor tableColumn: NSTableColumn?,
        row tableRow: Int
    ) -> NSView? {
        guard presentationRows.indices.contains(tableRow) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("ToolsSettingsVirtualRow")
        let host = tableView.makeView(
            withIdentifier: identifier,
            owner: self
        ) as? ThemedVirtualTableCell ?? ThemedVirtualTableCell()
        host.identifier = identifier

        let content = content(for: presentationRows[tableRow])
        host.install(
            content,
            columnWidth: tableView.tableColumns.first?.width ?? tableView.bounds.width,
            horizontalInset: Design.Size.glowGutter,
            topInset: topInset(forRowAt: tableRow),
            bottomInset: bottomInset(forRowAt: tableRow)
        )
        return host
    }

    private func bottomInset(forRowAt row: Int) -> CGFloat {
        row == presentationRows.count - 1 ? Design.Spacing.large : 0
    }

    /// A caption carries its section's breathing room; the first row under it sits `small`
    /// below it, as a card does under its caption on a retained page; rows inside a card touch.
    private func topInset(forRowAt index: Int) -> CGFloat {
        guard presentationRows.indices.contains(index) else { return 0 }
        let row = presentationRows[index]
        if Self.isCaption(row) { return Design.Spacing.large }
        if index > 0, Self.isCaption(presentationRows[index - 1]) { return Design.Spacing.small }
        if case .extensionField(let sectionIndex, let fieldIndex) = row, fieldIndex == 0,
           extensionSections.indices.contains(sectionIndex),
           extensionSections[sectionIndex].visibleTitle == nil {
            return Design.Spacing.large
        }
        return 0
    }

    private static func isCaption(_ row: PresentationRow) -> Bool {
        switch row {
        case .groupsCaption, .policyCaption, .browserNetworkCaption, .browserSignInCaption,
             .chromeAutomationCaption, .websiteAccessCaption, .extensionCaption:
            return true
        default:
            return false
        }
    }

    private func content(for row: PresentationRow) -> NSView {
        switch row {
        case .groupsCaption:
            return SettingsUI.caption("Tool Groups", help: SettingsUI.help(
                "Tool groups",
                "Threading exposes these tools to the Claude and Codex sessions it launches, so an "
                    + "agent can reach the app it is running inside. Turn a group off to hide its "
                    + "tools from agents. Changes apply to sessions started afterwards."
            ))
        case .policyCaption:
            return SettingsUI.caption("Mail & Proxy")
        case .chromeAutomationCaption:
            return SettingsUI.caption("Signed-in Chrome")
        case .group(let groupIndex):
            guard displayedGroups.indices.contains(groupIndex) else { return NSView() }
            return groupHeader(displayedGroups[groupIndex], index: groupIndex)
        case .tool(let groupIndex, let toolIndex):
            guard displayedGroups.indices.contains(groupIndex),
                  displayedGroups[groupIndex].tools.indices.contains(toolIndex) else {
                return NSView()
            }
            let group = displayedGroups[groupIndex]
            let content = toolRow(group.tools[toolIndex])
            content.alphaValue = MCPToolCatalog.isEnabled(group) && MCPToolCatalog.isAvailable(group)
                ? 1
                : ToolsPreferencesDefaults.disabledAlpha
            return SettingsUI.fullRow(content)
        case .groupFooter(let groupIndex):
            guard displayedGroups.indices.contains(groupIndex) else { return NSView() }
            return displayedGroups[groupIndex].id == MCPToolCatalog.project.id
                ? projectFooter()
                : supervisionFooter()
        case .browserSignInCaption:
            return SettingsUI.caption("Browser Sign-In")
        case .mailChainLimit:
            return mailPolicyController.makeRow()
        case .proxyClientAccess:
            return SettingsUI.row(
                title: "Proxy client access",
                subtitle: proxyAccessForgotten
                    ? "Saved IPs forgotten. Device captures stopped."
                    : "Devices you approved connect without asking.",
                help: SettingsUI.help(
                    "Proxy client access",
                    "Forget saved IP addresses and stop captures that use connection approval. New device connections will ask again."
                ),
                control: SettingsUI.button("Forget Saved IPs", target: self, action: #selector(forgetProxyClientIPs(_:)))
            )
        case .browserNetworkCaption:
            return SettingsUI.caption("Browser Network Capture", help: SettingsUI.help(
                "Browser Network Capture",
                "These opt-ins apply to all in-app browser tabs. Changes affect future requests without reloading, and clear existing captured payloads.",
                "Capture covers main-frame fetch/XHR text payloads and page-visible headers. Document/resource bodies, cross-origin frames, binary data and streaming responses are excluded. Agents can inspect the configuration and ask you to approve changes."
            ))
        case .browserNetworkField(let field):
            return browserNetworkRow(field)
        case .browserSignInProvider:
            return browserSignInProviderRow()
        case .browserSignInOnePasswordEmpty:
            return browserSignInOnePasswordEmptyRow()
        case .browserSignInOnePasswordIdentity(let index):
            return browserSignInOnePasswordIdentityRow(at: index)
        case .browserSignInOnePasswordAdd:
            return browserSignInOnePasswordAddRow()
        case .browserSignInVaultEmpty:
            return browserSignInVaultEmptyRow()
        case .browserSignInVaultIdentity(let index):
            return browserSignInVaultIdentityRow(at: index)
        case .browserSignInVaultAdd:
            return browserSignInVaultAddRow()
        case .browserSignInSubmissionExemption(let index):
            return browserSignInSubmissionExemptionRow(at: index)
        case .chromeAutomation:
            return chromeAutomationRow()
        case .websiteAccessCaption:
            return SettingsUI.caption("Website Access")
        case .websiteAccessEmpty:
            return websiteAccessEmptyRow()
        case .websiteAccessOrigin(let index):
            return websiteAccessOriginRow(at: index)
        case .websiteAccessSession(let index):
            return websiteAccessSessionRow(at: index)
        case .websiteAccessRevokeAll:
            return websiteAccessRevokeAllRow()
        case .extensionCaption(let index):
            guard extensionSections.indices.contains(index),
                  let title = extensionSections[index].visibleTitle else { return NSView() }
            let caption = SettingsUI.caption(title, localizes: false)
            caption.setAccessibilityIdentifier(extensionSections[index].accessibilityIdentifier)
            return caption
        case .extensionField(let sectionIndex, let fieldIndex):
            guard extensionSections.indices.contains(sectionIndex) else { return NSView() }
            return ExtensionSettingsRenderer.fieldRow(
                in: extensionSections[sectionIndex],
                fieldIndex: fieldIndex
            )
        }
    }

    /// Values used by the command-line stress fixture to assert that expansion grows the cheap
    /// model without retaining the whole expanded page as views.
    var virtualRowCount: Int { presentationRows.count }

    var materializedRowCount: Int {
        var count = 0
        tableView.enumerateAvailableRowViews { _, _ in count += 1 }
        return count
    }
}

// MARK: - Tools Preferences Defaults

enum ToolsPreferencesDefaults {
    static let iconWidth: CGFloat = 20
    static let toolNameFontSize: CGFloat = 10.5
    static let disabledAlpha: CGFloat = 0.45
    static let sheetFieldWidth: CGFloat = 260
    static let estimatedRowHeight: CGFloat = 64
}
