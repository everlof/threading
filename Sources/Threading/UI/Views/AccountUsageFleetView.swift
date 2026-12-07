import AppKit

/// One account in the live-capacity fleet.
///
/// Kept as a value so discovery and usage reads happen once per refresh. The table can then ask
/// for any visible row without touching the filesystem or a provider endpoint.
///
/// A host that shows logins for a purpose of its own (a project's default accounts) says what
/// that purpose adds through `marker` and `unavailableReason`, and the row stays the fleet's: the
/// same login looks the same wherever it is listed.
struct AccountUsageFleetItem: Equatable {
    /// A word a host has the row say beside a login's name, in the place the fleet itself
    /// prints "Current".
    enum Marker: Equatable {
        /// The login a fresh draft in a project would start on, in that project's default
        /// accounts.
        case nextChat

        /// The word, as the row prints it and reads it out.
        var title: String {
            switch self {
            case .nextChat: return L10n.string("Next chat")
            }
        }
    }

    let account: AgentAccount
    let reading: AccountUsageReading
    let isCurrent: Bool
    let allowsHandoff: Bool
    /// What the row says beside the name on its host's behalf. Nil in the fleet, and never set
    /// beside `isCurrent`: the identity column has one slot at its end.
    var marker: Marker? = nil
    /// Why the host cannot use this login at all, in a few words ("Switched off"), or nil. The
    /// row prints it where the cells would be and recedes as an out login does: whatever its
    /// reading says, it is not a login that can take work there.
    var unavailableReason: String? = nil

    /// The name a row leads with. The provider is the mark beside it, so it is not repeated.
    @MainActor var visibleName: String { account.presentation(in: .usage).visibleName }

    /// The name a login is listed and spoken of by: the one its row prints, or its alias when
    /// its appearance hides the name.
    @MainActor var listedName: String {
        let printed = visibleName
        return printed.isEmpty ? account.displayName : printed
    }

    /// Whose login this is and how far to trust the reading, `Current · Max · 11m ago`, for what
    /// the row is read out as. The row itself prints only what departs from the ordinary: see
    /// `freshnessNote`.
    func status(at now: Date) -> String {
        let usage = reading.usage
        var parts: [String] = []
        if isCurrent { parts.append(L10n.string("Current")) }
        if let marker { parts.append(marker.title) }
        if let unavailableReason {
            // The reading is beside the point for a login nothing can start on.
            parts.append(unavailableReason)
            return parts.joined(separator: UsageDefaults.segmentSeparator)
        }
        if let plan = usage?.planLabel, !plan.isEmpty { parts.append(plan) }
        if let usage { parts.append(UsageFormat.age(of: usage.observedAt, at: now)) }
        if case .stale = reading { parts.append(L10n.string("stale")) }
        return parts.joined(separator: UsageDefaults.segmentSeparator)
    }

    /// How old the reading is, when that is worth a place in the row.
    ///
    /// Every login is read again as the fleet opens, so a fresh reading is the ordinary case, and
    /// saying so on every row was most of what the rows said. An age is printed once it is old
    /// enough that the refresh evidently did not land (a login waiting on its keychain item shows
    /// a snapshot days old), and a reading kept after a failed fetch says that as well.
    func freshnessNote(at now: Date) -> String? {
        guard let usage = reading.usage else { return nil }
        var isStale = false
        if case .stale = reading { isStale = true }
        let isAged = now.timeIntervalSince(usage.observedAt)
            >= AccountUsageFleetDefaults.agedReadingInterval
        guard isStale || isAged else { return nil }
        return ([UsageFormat.age(of: usage.observedAt, at: now)]
            + (isStale ? [L10n.string("stale")] : []))
            .joined(separator: UsageDefaults.segmentSeparator)
    }

    /// The windows still running, account-wide before model-scoped.
    func activeWindows(at now: Date) -> [AccountUsage.Window] {
        reading.usage?.allWindows.filter { !$0.isExpired(at: now) } ?? []
    }

    /// What the login's row says about those windows. Nil while there is no reading.
    func row(at now: Date) -> AccountUsageFleetRow? {
        reading.usage.map { AccountUsageFleetRow(usage: $0, now: now) }
    }
}

/// What one login's row says about its active windows.
///
/// A window with room is a gauge. A spent one has nothing left to gauge: a full bar beside
/// `100%` says only that it is full, and the one fact a reader still wants is how long until it
/// ends, so the row prints that wait instead. Either is followed by the moment the window resets.
///
/// A login spent on an *account-wide* window is out altogether until that window resets, and
/// every other window that resets by then is settled by it: how full they are cannot matter
/// before they are empty again. Such a login's row therefore says one thing, in the column of
/// the window that holds it out. A window spent for one model leaves the login usable, so it
/// never settles the others.
struct AccountUsageFleetRow: Equatable {
    enum Cell: Equatable {
        /// Room to read: the bar and the percentage.
        case gauge
        /// Spent: the moment it resets.
        case returns(Date)
        /// Settled by the window holding the login out, so not drawn.
        case settled
    }

    struct Entry: Equatable {
        let window: AccountUsage.Window
        let cell: Cell
    }

    /// One entry per active window, account-wide before model-scoped.
    let entries: [Entry]
    /// Whether an account-wide window is spent, so the login cannot take work at all.
    let isOut: Bool
    /// When an out login can be used again. Nil for a usable login, and for one whose spent
    /// window states no reset.
    let returnsAt: Date?

    init(usage: AccountUsage, now: Date) {
        let accountWide = usage.windows.filter { !$0.isExpired(at: now) }
        let scoped = usage.modelWindows.filter { !$0.isExpired(at: now) }
        let spent = accountWide.filter(Self.isSpent)
        isOut = !spent.isEmpty
        // The login is back when its last spent window resets. One that states no reset leaves
        // that moment unknown, and then nothing can be called settled by it.
        let holding = spent.contains { $0.resetsAt == nil } ? nil : spent.max(by: Self.resetsEarlier)
        let returnsAt = holding?.resetsAt
        self.returnsAt = returnsAt
        entries = accountWide.map { window in
            Entry(
                window: window,
                cell: Self.cell(for: window, settledBy: window.id == holding?.id ? nil : returnsAt)
            )
        } + scoped.map { Entry(window: $0, cell: Self.cell(for: $0, settledBy: returnsAt)) }
    }

    private static func cell(for window: AccountUsage.Window, settledBy returnsAt: Date?) -> Cell {
        if let returnsAt, let resetsAt = window.resetsAt, resetsAt <= returnsAt { return .settled }
        if isSpent(window), let resetsAt = window.resetsAt { return .returns(resetsAt) }
        return .gauge
    }

    /// Spent is the *printed* figure reaching 100%, so a row never draws a full bar beside a
    /// reset it could have stated instead.
    private static func isSpent(_ window: AccountUsage.Window) -> Bool {
        (window.percent ?? 0) >= AccountUsageFleetDefaults.spentPercent
    }

    /// By reset, and by length where two reset together, so the longer window is the one named
    /// as holding the login out.
    private static func resetsEarlier(_ lhs: AccountUsage.Window, _ rhs: AccountUsage.Window) -> Bool {
        let (left, right) = (lhs.resetsAt ?? .distantPast, rhs.resetsAt ?? .distantPast)
        if left != right { return left < right }
        return (lhs.windowDuration ?? 0) < (rhs.windowDuration ?? 0)
    }
}

/// Aggregate language for unlike provider windows.
///
/// There is deliberately no average percentage: averaging a five-hour window with a weekly or
/// model-scoped window manufactures a number no provider enforces. The aggregate says how many
/// accounts are usable, under pressure, or not yet known, and names the login that is out and
/// back soonest. It named the fleet's next reset of any window before, which was nearly always
/// the short window of a login with most of it left: a moment nobody was waiting for.
struct AccountUsageFleetSummary: Equatable {
    /// An out login and the moment it can take work again.
    struct Return: Equatable {
        let accountID: AccountID
        let date: Date
    }

    let accountCount: Int
    let readyCount: Int
    let constrainedCount: Int
    let unknownCount: Int
    let nextReturn: Return?

    init(items: [AccountUsageFleetItem], now: Date = Date()) {
        accountCount = items.count
        var ready = 0
        var constrained = 0
        var unknown = 0
        var returns: [Return] = []

        for item in items {
            guard let usage = item.reading.usage else {
                unknown += 1
                continue
            }
            let active = usage.allWindows.filter { !$0.isExpired(at: now) }
            if let date = AccountUsageFleetRow(usage: usage, now: now).returnsAt {
                returns.append(Return(accountID: item.account.id, date: date))
            }
            let known = active.compactMap(\.fraction)
            guard !known.isEmpty else {
                unknown += 1
                continue
            }
            if known.contains(where: { $0 >= UsageDefaults.warningFraction }) {
                constrained += 1
            } else {
                ready += 1
            }
        }

        readyCount = ready
        constrainedCount = constrained
        unknownCount = unknown
        nextReturn = returns.min(by: Self.returnsSooner)
    }

    /// By moment, and by identity where two are back together, so the answer does not depend
    /// on the order the logins were read in.
    fileprivate static func returnsSooner(_ lhs: Return, _ rhs: Return) -> Bool {
        if lhs.date != rhs.date { return lhs.date < rhs.date }
        return lhs.accountID.rawValue < rhs.accountID.rawValue
    }

    fileprivate init(
        accountCount: Int,
        readyCount: Int,
        constrainedCount: Int,
        unknownCount: Int,
        nextReturn: Return?
    ) {
        self.accountCount = accountCount
        self.readyCount = readyCount
        self.constrainedCount = constrainedCount
        self.unknownCount = unknownCount
        self.nextReturn = nextReturn
    }

    var statusText: String {
        var parts: [String] = []
        if readyCount > 0 { parts.append(L10n.format("%d ready", readyCount)) }
        if constrainedCount > 0 {
            parts.append(L10n.format("%d constrained", constrainedCount))
        }
        if unknownCount > 0 { parts.append(L10n.format("%d unknown", unknownCount)) }
        return parts.isEmpty ? L10n.string("No enabled accounts") : parts.joined(separator: " · ")
    }
}

/// Identity-indexed aggregate state for live fleet updates.
///
/// Counts change in O(1), while the next return lives in an indexed min-heap and changes in
/// O(log n). A single account notification therefore cannot turn into another fleet-wide scan.
private struct AccountUsageFleetSummaryIndex {
    private enum Status { case ready, constrained, unknown }

    private struct Contribution {
        let status: Status
        let returnsAt: Date?
    }

    private typealias ReturnNode = AccountUsageFleetSummary.Return

    private var contributions: [AccountID: Contribution] = [:]
    private var returnHeap: [ReturnNode] = []
    private var returnPositions: [AccountID: Int] = [:]
    private(set) var readyCount = 0
    private(set) var constrainedCount = 0
    private(set) var unknownCount = 0

    var summary: AccountUsageFleetSummary {
        AccountUsageFleetSummary(
            accountCount: contributions.count,
            readyCount: readyCount,
            constrainedCount: constrainedCount,
            unknownCount: unknownCount,
            nextReturn: returnHeap.first
        )
    }

    mutating func rebuild(items: [AccountUsageFleetItem], now: Date) {
        self = AccountUsageFleetSummaryIndex()
        for item in items { update(item: item, now: now) }
    }

    mutating func update(item: AccountUsageFleetItem, now: Date) {
        let id = item.account.id
        if let previous = contributions[id] { remove(previous.status) }

        let contribution = Self.contribution(for: item, now: now)
        contributions[id] = contribution
        add(contribution.status)
        setReturn(contribution.returnsAt, for: id)
    }

    private static func contribution(
        for item: AccountUsageFleetItem,
        now: Date
    ) -> Contribution {
        guard let usage = item.reading.usage else {
            return Contribution(status: .unknown, returnsAt: nil)
        }
        let active = usage.allWindows.filter { !$0.isExpired(at: now) }
        let known = active.compactMap(\.fraction)
        let status: Status
        if known.isEmpty {
            status = .unknown
        } else if known.contains(where: { $0 >= UsageDefaults.warningFraction }) {
            status = .constrained
        } else {
            status = .ready
        }
        return Contribution(
            status: status,
            returnsAt: AccountUsageFleetRow(usage: usage, now: now).returnsAt
        )
    }

    private mutating func add(_ status: Status) {
        switch status {
        case .ready: readyCount += 1
        case .constrained: constrainedCount += 1
        case .unknown: unknownCount += 1
        }
    }

    private mutating func remove(_ status: Status) {
        switch status {
        case .ready: readyCount -= 1
        case .constrained: constrainedCount -= 1
        case .unknown: unknownCount -= 1
        }
    }

    private mutating func setReturn(_ date: Date?, for accountID: AccountID) {
        if let index = returnPositions[accountID] {
            guard let date else {
                removeReturn(at: index)
                return
            }
            let previous = returnHeap[index].date
            returnHeap[index] = ReturnNode(accountID: accountID, date: date)
            if date < previous { siftUp(from: index) } else { siftDown(from: index) }
        } else if let date {
            returnHeap.append(ReturnNode(accountID: accountID, date: date))
            let index = returnHeap.index(before: returnHeap.endIndex)
            returnPositions[accountID] = index
            siftUp(from: index)
        }
    }

    private mutating func removeReturn(at index: Int) {
        let removedID = returnHeap[index].accountID
        let last = returnHeap.index(before: returnHeap.endIndex)
        if index != last { swapNodes(index, last) }
        returnHeap.removeLast()
        returnPositions.removeValue(forKey: removedID)
        guard index < returnHeap.count else { return }
        let parent = (index - 1) / 2
        if index > 0, isSooner(returnHeap[index], than: returnHeap[parent]) {
            siftUp(from: index)
        } else {
            siftDown(from: index)
        }
    }

    private mutating func siftUp(from start: Int) {
        var child = start
        while child > 0 {
            let parent = (child - 1) / 2
            guard isSooner(returnHeap[child], than: returnHeap[parent]) else { break }
            swapNodes(child, parent)
            child = parent
        }
    }

    private mutating func siftDown(from start: Int) {
        var parent = start
        while true {
            let left = parent * 2 + 1
            guard left < returnHeap.count else { return }
            let right = left + 1
            let child = right < returnHeap.count
                && isSooner(returnHeap[right], than: returnHeap[left]) ? right : left
            guard isSooner(returnHeap[child], than: returnHeap[parent]) else { return }
            swapNodes(parent, child)
            parent = child
        }
    }

    private func isSooner(_ lhs: ReturnNode, than rhs: ReturnNode) -> Bool {
        AccountUsageFleetSummary.returnsSooner(lhs, rhs)
    }

    private mutating func swapNodes(_ lhs: Int, _ rhs: Int) {
        returnHeap.swapAt(lhs, rhs)
        returnPositions[returnHeap[lhs].accountID] = lhs
        returnPositions[returnHeap[rhs].accountID] = rhs
    }
}

/// A virtualized table of every enabled account's live usage windows.
///
/// Usage settings and the Option-click toolbar popover share this exact hierarchy. The summary
/// and the line of column headings are retained because they are constant-size; logins are table
/// rows of one height, so provider/account cardinality affects cheap values and scroll extent
/// rather than view construction at open. The popover supplies a bounded viewport, while Settings
/// exposes the table's full logical height to the page's existing scroll view.
final class AccountUsageFleetView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    typealias LimitsProvider = @MainActor (AccountID) -> [CustomLimit]

    enum ScrollHost: Equatable {
        /// The fleet is the only vertical viewport, as in the pinned toolbar popover. Its host
        /// is sized to it, so the columns it shows are bounded by `maximumWidth`.
        case standalone
        /// The enclosing Settings page owns the only vertical viewport. The table contributes
        /// its complete logical height while that outer clip remains its cell viewport, and
        /// shows the columns the page's width has room for.
        case nestedPage
    }

    private let maximumHeight: CGFloat
    private let maximumWidth: CGFloat
    private let scrollHost: ScrollHost
    private let limitsProvider: LimitsProvider
    private let summaryTitle = NSTextField(labelWithString: "")
    private let summaryStatus = NSTextField(labelWithString: "")
    private let summaryReturn = NSTextField(labelWithString: "")
    private let columnHeader = AccountUsageFleetHeaderView()
    private let keychainNotice = NSTextField(labelWithString: "")
    private lazy var keychainButton = ThemedButton(
        title: UsageFormat.keychainGrantAction,
        target: self,
        action: #selector(allowKeychainClicked)
    )
    private let keychainRow = NSStackView()
    private let limitLegend = UsageLimitLegendView()
    private let table = ThemedTableView()
    private var scroll: ThemedScrollView?
    private var contentHeightConstraint: NSLayoutConstraint?
    private var items: [AccountUsageFleetItem] = []
    private var indexByAccountID: [AccountID: Int] = [:]
    private var limitsByAccountID: [AccountID: [CustomLimit]] = [:]
    /// The logins whose keychain item still refuses Threading. The fleet asks for all of them
    /// with one **Allow…** under the rows rather than a notice inside each one: on a glance
    /// surface the same sentence repeated per login was most of what there was to read.
    private var waitingGrantAccountIDs: Set<AccountID> = []
    private var columns = AccountUsageFleetColumns.empty
    private var summaryIndex = AccountUsageFleetSummaryIndex()
    private var contentHeight: CGFloat = 0
    private var now = Date()
    private var tableIsBound = false
    private let keychainAccess: ClaudeKeychainAccess
    private let appEvents = AppEventObservations()

    var onHandoff: ((AgentAccount) -> Void)?

    /// Called when a theme or font switch changes the width the rows need. A host sized to the
    /// fleet follows it; `show` and `update` are the host's own calls, so it sizes after those
    /// itself.
    var onPreferredWidthChange: (() -> Void)?

    /// The width the fleet needs for every column it shows, with a scroller's track once the
    /// rows scroll under one that owns layout space.
    var preferredWidth: CGFloat { columns.rowWidth + reservedScrollerWidth }

    var itemCountForTesting: Int { items.count }
    var visibleCellCountForTesting: Int {
        guard !table.visibleRect.isEmpty else { return 0 }
        return table.rows(in: table.visibleRect).length
    }
    var materializedAccountIDsForTesting: [AccountID] {
        items.indices.compactMap { row in
            table.view(atColumn: 0, row: row, makeIfNecessary: false) == nil
                ? nil
                : items[row].account.id
        }
    }
    var viewportHeightForTesting: CGFloat { contentHeightConstraint?.constant ?? 0 }
    var summaryForTesting: AccountUsageFleetSummary { summaryIndex.summary }
    var orderedAccountIDsForTesting: [AccountID] { items.map(\.account.id) }
    var verticalScrollHandoffForTesting: ThemedScrollView.VerticalScrollHandoff {
        scroll?.verticalScrollHandoff ?? .always
    }
    var hasInternalScrollViewForTesting: Bool { scroll?.superview != nil }
    var showsLimitLegendForTesting: Bool { !limitLegend.isHidden }
    /// The logins the fleet's one **Allow…** asks for, in fleet order. Empty while it is hidden.
    var keychainGrantAccountIDsForTesting: [AccountID] {
        keychainRow.isHidden ? [] : waitingGrantAccounts().map(\.id)
    }
    var keychainNoticeForTesting: String { keychainNotice.stringValue }
    var summaryReturnForTesting: String { summaryReturn.stringValue }
    var columnsForTesting: AccountUsageFleetColumns { columns }
    var columnHeaderForTesting: AccountUsageFleetHeaderView { columnHeader }
    /// The login's row in `row`, materializing it if it is not on screen.
    func rowViewForTesting(row: Int) -> AccountUsageFleetRowView? {
        table.view(atColumn: 0, row: row, makeIfNecessary: true)?.subviews
            .compactMap { $0 as? AccountUsageFleetRowView }.first
    }
    /// The window cells of the login in `row`, in the order its windows are reported.
    func glanceCellsForTesting(row: Int) -> [UsageWindowGlanceCell] {
        rowViewForTesting(row: row)?.subviews.compactMap { $0 as? UsageWindowGlanceCell } ?? []
    }

    init(
        maximumHeight: CGFloat = Design.AccountUsageFleet.settingsMaximumHeight,
        maximumWidth: CGFloat = .greatestFiniteMagnitude,
        scrollHost: ScrollHost = .standalone,
        limitsProvider: @escaping LimitsProvider = {
            CustomLimitSettings.shared.rules(for: $0)
        },
        keychainAccess: ClaudeKeychainAccess = .shared
    ) {
        self.maximumHeight = maximumHeight
        self.maximumWidth = maximumWidth
        self.scrollHost = scrollHost
        self.limitsProvider = limitsProvider
        self.keychainAccess = keychainAccess
        super.init(frame: .zero)
        setupViews()
        // A login's keychain answer changes without its reading changing — a grant in flight,
        // a refusal learnt by the fetcher — so the fleet listens for it itself rather than
        // asking every host to forward a second event.
        appEvents.observe(ClaudeKeychainAccessDidChange.self) { [weak self] event in
            self?.keychainAccessChanged(configPath: event.configPath)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ newItems: [AccountUsageFleetItem], at now: Date = Date()) {
        self.now = now
        items = Self.stablyOrdered(newItems)
        indexByAccountID = Dictionary(
            uniqueKeysWithValues: items.enumerated().map { ($0.element.account.id, $0.offset) }
        )
        limitsByAccountID = Dictionary(uniqueKeysWithValues: items.map {
            ($0.account.id, limitsProvider($0.account.id))
        })
        waitingGrantAccountIDs = Set(items.lazy
            .filter { self.keychainAccess.offersGrant(for: $0.account) }
            .map(\.account.id))
        // One login is one row of one height, so the fleet's height is its count.
        contentHeight = CGFloat(items.count) * Design.AccountUsageFleet.rowHeight
        columns = AccountUsageFleetColumns.measured(for: items, now: now)
        columns.fit(rowWidth: availableRowWidth)
        summaryIndex.rebuild(items: items, now: now)
        applySummary()
        columnHeader.show(columns)
        applyKeychainGrant()
        applyLimitLegend()
        updateTableBindingForCurrentHost()
        if tableIsBound { table.reloadData() }
        applyContentHeight()
    }

    /// Replaces one identity's reading without rediscovering, sorting, or rebuilding the fleet.
    /// Returns false when the account is not part of this presentation generation.
    @discardableResult
    func update(reading: AccountUsageReading, for accountID: AccountID) -> Bool {
        guard let index = indexByAccountID[accountID], items.indices.contains(index) else {
            return false
        }

        let previous = items[index]
        let updated = AccountUsageFleetItem(
            account: previous.account,
            reading: reading,
            isCurrent: previous.isCurrent,
            allowsHandoff: previous.allowsHandoff,
            marker: previous.marker,
            unavailableReason: previous.unavailableReason
        )
        items[index] = updated
        if keychainAccess.offersGrant(for: updated.account) {
            waitingGrantAccountIDs.insert(accountID)
        } else {
            waitingGrantAccountIDs.remove(accountID)
        }
        let widened = columns.widen(toFit: updated, now: now)
        if widened { columns.fit(rowWidth: availableRowWidth) }
        summaryIndex.update(item: updated, now: now)
        applySummary()
        applyKeychainGrant()
        applyLimitLegend()

        if widened { columnHeader.show(columns) }
        if tableIsBound {
            // A wider or a new column moves every bar, so the rows already on screen take the
            // new positions too; the rest pick them up when they are materialized.
            let rows = IndexSet(integer: index)
            reloadRows(widened ? rows.union(visibleRows()) : rows)
        }
        return true
    }

    /// Re-draws the one row whose login's keychain answer changed, and the fleet's **Allow…**
    /// with it, without rebuilding the fleet.
    private func keychainAccessChanged(configPath: String) {
        guard let index = items.firstIndex(where: { $0.account.configPath == configPath })
        else { return }
        let reading = items[index].reading
        update(reading: reading, for: items[index].account.id)
    }

    private func applySummary() {
        let summary = summaryIndex.summary
        summaryTitle.stringValue = L10n.format("All Accounts · %d", summary.accountCount)
        summaryStatus.stringValue = summary.statusText
        guard let next = summary.nextReturn, let index = indexByAccountID[next.accountID] else {
            summaryReturn.stringValue = ""
            summaryReturn.toolTip = nil
            return
        }
        summaryReturn.stringValue = L10n.format(
            "%@ back in %@",
            items[index].listedName,
            UsageFormat.remaining(until: next.date, from: now)
        )
        summaryReturn.toolTip = UsageFormat.absolute(next.date, from: now)
    }

    /// One notice and one **Allow…** for every login still waiting on its keychain item. The
    /// tooltip names them; the button asks macOS for each in fleet order, one prompt per login.
    private func applyKeychainGrant() {
        let waiting = waitingGrantAccounts()
        keychainRow.isHidden = waiting.isEmpty
        guard !waiting.isEmpty else { return }
        keychainNotice.stringValue = waiting.count == 1
            ? UsageFormat.keychainGrantNotice
            : L10n.format("Live usage needs keychain access for %d logins.", waiting.count)
        keychainRow.toolTip = ListFormatter.localizedString(byJoining: waiting.map {
            $0.presentation(in: .usage).visibleName
        })
    }

    /// The waiting logins in fleet order. Bounded by how many are waiting, not by the fleet.
    private func waitingGrantAccounts() -> [AgentAccount] {
        waitingGrantAccountIDs
            .compactMap { id in indexByAccountID[id].map { (id, $0) } }
            .sorted { $0.1 < $1.1 }
            .map { items[$0.1].account }
    }

    @objc private func allowKeychainClicked() {
        keychainAccess.requestAccess(for: waitingGrantAccounts())
    }

    private func visibleRows() -> IndexSet {
        let range = table.rows(in: table.visibleRect)
        return IndexSet(integersIn: range.location..<(range.location + range.length))
    }

    private func reloadRows(_ rows: IndexSet) {
        let rows = rows.filteredIndexSet { items.indices.contains($0) }
        guard !rows.isEmpty else { return }
        table.reloadData(
            forRowIndexes: rows,
            columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns)
        )
    }

    /// The legend keys a line some row actually draws: on a gauge, under a heading that is shown.
    private func applyLimitLegend() {
        let shown = columns.visibleWindowNames
        limitLegend.isHidden = !items.contains { item in
            guard let rules = limitsByAccountID[item.account.id], !rules.isEmpty,
                  let row = item.row(at: now) else { return false }
            let gauged = row.entries
                .filter { $0.cell == .gauge && shown.contains($0.window.compactName) }
                .map(\.window)
            return CustomLimitBounds.hasDrawableLine(in: gauged, rules: rules, at: now)
        }
    }

    /// The width a row may take: what a host sized to the fleet may grow to, or what the page
    /// that holds the fleet gives it.
    private var availableRowWidth: CGFloat {
        switch scrollHost {
        case .standalone:
            return maximumWidth - reservedScrollerWidth
        case .nestedPage:
            return bounds.width > 0 ? bounds.width : .greatestFiniteMagnitude
        }
    }

    /// A scroller that owns layout space takes its track out of the rows once they scroll.
    private var reservedScrollerWidth: CGFloat {
        guard let scroll, contentHeight > maximumHeight else { return 0 }
        return scroll.verticalScrollerReservation
    }

    /// The order the fleet is read in: by the name each row prints, the way Finder orders files,
    /// so case is set aside and digits count as numbers.
    ///
    /// A numbered family then runs in sequence (`work01`, `work02`, `work10`) and stays in one
    /// piece. Nothing else is allowed to break it: the chat's own login is marked where it stands
    /// rather than lifted to the top, and providers are not separated, because the mark beside
    /// each name already says which one it is and no heading explained the second alphabet that
    /// started halfway down. Provider and identity only settle logins that print the same name.
    static func stablyOrdered(_ items: [AccountUsageFleetItem]) -> [AccountUsageFleetItem] {
        stablyOrdered(items) { $0.visibleName }
    }

    /// `printedName` is asked once per login rather than once per comparison: the name a row
    /// prints resolves through the login's appearance.
    static func stablyOrdered(
        _ items: [AccountUsageFleetItem],
        printedName: (AccountUsageFleetItem) -> String
    ) -> [AccountUsageFleetItem] {
        items
            .map { item -> (item: AccountUsageFleetItem, name: String) in
                let name = printedName(item)
                // A login whose appearance hides its name still has a place among the rest.
                return (item, name.isEmpty ? item.account.displayName : name)
            }
            .sorted { lhs, rhs in
                let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
                if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
                let providerOrder = lhs.item.account.provider.displayName
                    .localizedStandardCompare(rhs.item.account.provider.displayName)
                if providerOrder != .orderedSame { return providerOrder == .orderedAscending }
                return lhs.item.account.id.rawValue < rhs.item.account.id.rawValue
            }
            .map(\.item)
    }

    private func setupViews() {
        translatesAutoresizingMaskIntoConstraints = false
        let fleet = Design.AccountUsageFleet.self

        summaryTitle.applyFont(.body)
        summaryTitle.textColor = Design.Text.label
        summaryStatus.applyFont(.subheading)
        summaryStatus.textColor = Design.Text.secondary
        summaryReturn.applyFont(.caption)
        summaryReturn.textColor = Design.Text.tertiary
        summaryReturn.lineBreakMode = .byTruncatingTail
        summaryReturn.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let summaryLabels = NSStackView(views: [summaryTitle, summaryStatus])
        summaryLabels.orientation = .vertical
        summaryLabels.alignment = .leading
        summaryLabels.spacing = Design.Spacing.hairline
        summaryLabels.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let summaryRow = NSStackView(views: [summaryLabels, spacer, summaryReturn])
        summaryRow.orientation = .horizontal
        summaryRow.alignment = .centerY
        summaryRow.spacing = Design.Spacing.medium

        // This view is asked for a fitting size before the popover has appeared in a window.
        // Seed the document at a real viewport width so AppKit's first pass has a column to lay
        // rows out in. The autoresizing mask below takes over as soon as a settings page or the
        // popover's own width supplies a different clip width.
        table.frame = NSRect(
            x: 0,
            y: 0,
            width: fleet.popoverMinimumWidth - Design.Spacing.inset * 2,
            height: fleet.rowHeight
        )
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("UsageFleetAccount"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        // Rows own their insets and the current login's plate, and their columns are offsets
        // from the row's own edge. Any style that pads its content, `.fullWidth` included,
        // moves every row along by that padding and out from under the headings; say that the
        // row is the whole surface so the shared fitting rule does not subtract one either.
        table.style = .plain
        table.soleColumnFillsBoundsExactly = true
        table.selectionHighlightStyle = .none
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.intercellSpacing = .zero
        // Every login is one line of one height, so the table is told it and never measures a
        // row to learn it.
        table.rowHeight = fleet.rowHeight
        table.usesAutomaticRowHeights = false
        // An NSTableView installed as a scroll view's document view does not inherit the clip
        // width through Auto Layout. Keep the document and its sole column tracking the viewport;
        // otherwise its launch-time fitting width becomes permanent.
        let accountRows: NSView
        switch scrollHost {
        case .standalone:
            table.autoresizingMask = [.width]
            let scroll = ThemedScrollView()
            scroll.documentView = table
            scroll.hasVerticalScroller = true
            // A fleet that fits shows no track: under a scroller that owns layout space an
            // idle one would take its width out of every row for nothing.
            scroll.autohidesScrollers = true
            scroll.drawsBackground = false
            scroll.automaticallyAdjustsContentInsets = false
            scroll.verticalScrollHandoff = .never
            self.scroll = scroll
            accountRows = scroll
            bindTableIfNeeded(force: true)
        case .nestedPage:
            // This is the ChangedFilesCard pattern at Settings scale: an embedded table has its
            // full logical height, while NSView.visibleRect still intersects the outer page's
            // clip. AppKit therefore constructs only the rows on screen without introducing a
            // second scroller or a second owner for the trackpad gesture.
            table.translatesAutoresizingMaskIntoConstraints = false
            accountRows = table
        }

        keychainNotice.applyFont(.caption)
        keychainNotice.textColor = Design.Text.secondary
        keychainNotice.lineBreakMode = .byTruncatingTail
        keychainNotice.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        keychainButton.emphasis = .secondary
        keychainButton.setAccessibilityIdentifier(AccountUsageFleetDefaults.keychainGrantIdentifier)
        keychainButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        keychainRow.setViews([keychainNotice, keychainButton], in: .leading)
        keychainRow.orientation = .horizontal
        keychainRow.alignment = .centerY
        keychainRow.spacing = Design.Spacing.small
        keychainRow.isHidden = true

        let sections = [summaryRow, columnHeader, accountRows, keychainRow, limitLegend]
        let content = NSStackView(views: sections)
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = Design.Spacing.small
        // The headings' rule is the table's top edge, so the first row starts directly under it.
        content.setCustomSpacing(0, after: columnHeader)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)

        let rowsHeight = accountRows.heightAnchor.constraint(equalToConstant: 0)
        contentHeightConstraint = rowsHeight

        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
            rowsHeight
            // A leading-aligned stack gives each section its fitting width; every one of these
            // spans the fleet.
        ] + sections.map { $0.widthAnchor.constraint(equalTo: content.widthAnchor) })

        show([])
        setAccessibilityIdentifier("usage.current-capacity")
    }

    private func applyContentHeight() {
        switch scrollHost {
        case .standalone:
            contentHeightConstraint?.constant = min(contentHeight, maximumHeight)
        case .nestedPage:
            contentHeightConstraint?.constant = contentHeight
        }
    }

    private func bindTableIfNeeded(force: Bool) {
        guard !tableIsBound, force else { return }
        tableIsBound = true
        table.delegate = self
        table.dataSource = self
        table.reloadData()
    }

    private func unbindLargeDetachedTableIfNeeded() {
        guard tableIsBound,
              scrollHost == .nestedPage,
              window == nil,
              items.count > Design.AccountUsageFleet.embeddedEagerRowCap else { return }
        tableIsBound = false
        table.delegate = nil
        table.dataSource = nil
        table.reloadData()
    }

    private func updateTableBindingForCurrentHost() {
        switch scrollHost {
        case .standalone:
            bindTableIfNeeded(force: true)
        case .nestedPage:
            if window != nil || (!items.isEmpty
                && items.count <= Design.AccountUsageFleet.embeddedEagerRowCap) {
                bindTableIfNeeded(force: true)
            } else {
                unbindLargeDetachedTableIfNeeded()
            }
        }
    }

    override func layout() {
        super.layout()
        table.fitSoleColumnToWidth()
        // The headings stand over the rows, which start where the scroll view puts its
        // document: at its own edge, or past a scroller a theme draws on the leading side.
        columnHeader.contentOffset = scroll?.contentView.frame.minX ?? 0
        // A page's width decides how many columns its rows have room for. The count changes
        // at a handful of widths, so a resize is a comparison except at those.
        guard scrollHost == .nestedPage, columns.fit(rowWidth: availableRowWidth) else { return }
        columnHeader.show(columns)
        applyLimitLegend()
        if tableIsBound { reloadRows(visibleRows()) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard scrollHost == .nestedPage else { return }
        if window != nil, !tableIsBound {
            // Let Settings commit the outer clip before the table asks which rows are visible.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                self.bindTableIfNeeded(force: true)
            }
        } else if window == nil {
            unbindLargeDetachedTableIfNeeded()
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(
        _ tableView: NSTableView,
        viewFor tableColumn: NSTableColumn?,
        row: Int
    ) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("UsageFleetVirtualAccount")
        let host = tableView.makeView(withIdentifier: identifier, owner: self)
            as? ThemedVirtualTableCell ?? ThemedVirtualTableCell()
        host.identifier = identifier
        let item = items[row]
        let line = AccountUsageFleetRowView(
            item: item,
            now: now,
            limits: limitsByAccountID[item.account.id] ?? [],
            columns: columns,
            showsRule: showsRule(above: row)
        )
        line.onHandoff = { [weak self] account in self?.onHandoff?(account) }
        host.install(
            line,
            columnWidth: tableView.tableColumns.first?.width ?? tableView.bounds.width
        )
        return host
    }

    /// A hairline between two logins, except against the current login's plate, whose edge
    /// already divides them.
    private func showsRule(above row: Int) -> Bool {
        row > 0 && !items[row].isCurrent && !items[row - 1].isCurrent
    }
}

// MARK: - ThemeDerivedContent

extension AccountUsageFleetView: ThemeDerivedContent {
    /// A theme or a font override changes what every column measures. The fleet measures again
    /// and redraws the rows on screen; the rest take the new positions when they are
    /// materialized.
    func rederiveThemedContent() {
        var remeasured = AccountUsageFleetColumns.measured(for: items, now: now)
        remeasured.fit(rowWidth: availableRowWidth)
        guard remeasured != columns else { return }
        columns = remeasured
        columnHeader.show(columns)
        if tableIsBound { reloadRows(visibleRows()) }
        onPreferredWidthChange?()
    }
}
