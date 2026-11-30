import AppKit

/// The pinned all-account presentation behind Option-clicking the toolbar usage pill.
///
/// It shares the fleet view used by Usage settings, while this controller owns the transient
/// operational parts: discovery, refresh pacing, live usage events, and move-to-account actions.
final class AccountUsageFleetPopoverViewController: NSViewController {
    typealias AccountsProvider = @MainActor () -> [AgentAccount]
    typealias ReadingProvider = @MainActor (AgentAccount) -> AccountUsageReading
    typealias RefreshProvider = @MainActor (AgentAccount) -> Void
    typealias LimitsProvider = AccountUsageFleetView.LimitsProvider
    typealias NowProvider = @MainActor () -> Date

    private let currentAccountID: AccountID?
    private let handoffAccountIDs: Set<AccountID>
    private let accountsProvider: AccountsProvider
    private let readingProvider: ReadingProvider
    private let refreshProvider: RefreshProvider
    private let nowProvider: NowProvider
    private let fleet: AccountUsageFleetView
    private let appEvents = AppEventObservations()
    private var accountsByID: [AccountID: AgentAccount] = [:]
    private var widthConstraint: NSLayoutConstraint?

    var onHandoff: ((AgentAccount) -> Void)?
    var fleetVerticalScrollHandoffForTesting: ThemedScrollView.VerticalScrollHandoff {
        fleet.verticalScrollHandoffForTesting
    }
    var showsLimitLegendForTesting: Bool { fleet.showsLimitLegendForTesting }

    init(
        currentAccountID: AccountID?,
        handoffAccountIDs: Set<AccountID>,
        accountsProvider: @escaping AccountsProvider = {
            AgentKind.allCases.flatMap { AgentAccountDiscovery.accounts(for: $0) }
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
        self.currentAccountID = currentAccountID
        self.handoffAccountIDs = handoffAccountIDs
        self.accountsProvider = accountsProvider
        self.readingProvider = readingProvider
        self.refreshProvider = refreshProvider
        self.nowProvider = nowProvider
        fleet = AccountUsageFleetView(
            maximumHeight: Design.AccountUsageFleet.popoverMaximumHeight,
            maximumWidth: Design.AccountUsageFleet.popoverMaximumWidth - Design.Spacing.inset * 2,
            scrollHost: .standalone,
            limitsProvider: limitsProvider
        )
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let container = NSView()
        fleet.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(fleet)
        let width = container.widthAnchor.constraint(
            equalToConstant: Design.AccountUsageFleet.popoverMinimumWidth
        )
        widthConstraint = width
        NSLayoutConstraint.activate([
            fleet.topAnchor.constraint(equalTo: container.topAnchor, constant: Design.Spacing.inset),
            fleet.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -Design.Spacing.inset),
            fleet.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: Design.Spacing.inset),
            fleet.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -Design.Spacing.inset),
            width
        ])
        fleet.onHandoff = { [weak self] account in self?.onHandoff?(account) }
        view = container
        fleet.onPreferredWidthChange = { [weak self] in self?.applyContentSize() }
        view.setAccessibilityIdentifier("toolbar.all-account-usage-popover")

        appEvents.observe(AccountUsageDidChange.self) { [weak self] event in
            self?.usageChanged(event)
        }
        appEvents.observe(AccountPreferencesDidChange.self) { [weak self] _ in self?.reload() }
        reload()
    }

    private func reload() {
        let accounts = accountsProvider()
        accountsByID = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
        render(accounts)
        accounts.forEach(refreshProvider)
    }

    private func usageChanged(_ event: AccountUsageDidChange) {
        guard let account = accountsByID[event.accountID] else { return }
        fleet.update(reading: readingProvider(account), for: event.accountID)
        applyContentSize()
    }

    private func render(_ accounts: [AgentAccount]? = nil) {
        let accounts = accounts ?? accountsProvider()
        fleet.show(accounts.map {
            AccountUsageFleetItem(
                account: $0,
                reading: readingProvider($0),
                isCurrent: $0.id == currentAccountID,
                allowsHandoff: handoffAccountIDs.contains($0.id)
            )
        }, at: nowProvider())
        applyContentSize()
    }

    /// The popover is as wide as the fleet's columns, within its bounds, and as tall as the
    /// fleet then is. A reading can add a column or a notice, so this follows every one.
    private func applyContentSize() {
        let fleetMetrics = Design.AccountUsageFleet.self
        widthConstraint?.constant = min(
            max(fleet.preferredWidth + Design.Spacing.inset * 2, fleetMetrics.popoverMinimumWidth),
            fleetMetrics.popoverMaximumWidth
        )
        view.layoutSubtreeIfNeeded()
        preferredContentSize = view.fittingSize
    }
}
