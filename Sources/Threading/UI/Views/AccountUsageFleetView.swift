import AppKit

/// One account in the live-capacity fleet.
///
/// Kept as a value so discovery and usage reads happen once per refresh. The table can then ask
/// for any visible row without touching the filesystem or a provider endpoint.
struct AccountUsageFleetItem: Equatable {
    let account: AgentAccount
    let reading: AccountUsageReading
    let isCurrent: Bool
    let allowsHandoff: Bool

    /// The name a card leads with. The provider is the mark beside it, so it is not repeated.
    @MainActor var visibleName: String { account.presentation(in: .usage).visibleName }

    /// The line under the name: whether this is the chat's own login, its plan and how old the
    /// reading is — `Current · Max · 11m ago`. Where the reading came from is the tooltip's.
    func status(at now: Date) -> String {
        let usage = reading.usage
        var parts: [String] = []
        if isCurrent { parts.append(L10n.string("Current")) }
        if let plan = usage?.planLabel, !plan.isEmpty { parts.append(plan) }
        if let usage { parts.append(UsageFormat.age(of: usage.observedAt, at: now)) }
        if case .stale = reading { parts.append(L10n.string("stale")) }
        return parts.joined(separator: UsageDefaults.segmentSeparator)
    }

    /// The active windows a card draws, at most `maximumWindowsPerAccount` of them.
    @MainActor func visibleWindows(at now: Date) -> [AccountUsage.Window] {
        guard let usage = reading.usage else { return [] }
        return Array(usage.allWindows.lazy
            .filter { !$0.isExpired(at: now) }
            .prefix(Design.AccountUsageFleet.maximumWindowsPerAccount))
    }
}

/// Aggregate language for unlike provider windows.
///
/// There is deliberately no average percentage: averaging a five-hour window with a weekly or
/// model-scoped window manufactures a number no provider enforces. The aggregate says how many
/// accounts are usable, under pressure, or not yet known, and names the next real reset.
struct AccountUsageFleetSummary: Equatable {
    let accountCount: Int
    let readyCount: Int
    let constrainedCount: Int
    let unknownCount: Int
    let nextReset: Date?

    init(items: [AccountUsageFleetItem], now: Date = Date()) {
        accountCount = items.count
        var ready = 0
        var constrained = 0
        var unknown = 0
        var resets: [Date] = []

        for item in items {
            guard let usage = item.reading.usage else {
                unknown += 1
                continue
            }
            let active = usage.allWindows.filter { !$0.isExpired(at: now) }
            resets.append(contentsOf: active.compactMap(\.resetsAt))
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
        nextReset = resets.min()
    }

    fileprivate init(
        accountCount: Int,
        readyCount: Int,
        constrainedCount: Int,
        unknownCount: Int,
        nextReset: Date?
    ) {
        self.accountCount = accountCount
        self.readyCount = readyCount
        self.constrainedCount = constrainedCount
        self.unknownCount = unknownCount
        self.nextReset = nextReset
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
/// Counts change in O(1), while the next reset lives in an indexed min-heap and changes in
/// O(log n). A single account notification therefore cannot turn into another fleet-wide scan.
private struct AccountUsageFleetSummaryIndex {
    private enum Status { case ready, constrained, unknown }

    private struct Contribution {
        let status: Status
        let nextReset: Date?
    }

    private struct ResetNode {
        let accountID: AccountID
        var date: Date
    }

    private var contributions: [AccountID: Contribution] = [:]
    private var resetHeap: [ResetNode] = []
    private var resetPositions: [AccountID: Int] = [:]
    private(set) var readyCount = 0
    private(set) var constrainedCount = 0
    private(set) var unknownCount = 0

    var summary: AccountUsageFleetSummary {
        AccountUsageFleetSummary(
            accountCount: contributions.count,
            readyCount: readyCount,
            constrainedCount: constrainedCount,
            unknownCount: unknownCount,
            nextReset: resetHeap.first?.date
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
        setReset(contribution.nextReset, for: id)
    }

    private static func contribution(
        for item: AccountUsageFleetItem,
        now: Date
    ) -> Contribution {
        guard let usage = item.reading.usage else {
            return Contribution(status: .unknown, nextReset: nil)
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
            nextReset: active.compactMap(\.resetsAt).min()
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

    private mutating func setReset(_ date: Date?, for accountID: AccountID) {
        if let index = resetPositions[accountID] {
            guard let date else {
                removeReset(at: index)
                return
            }
            let previous = resetHeap[index].date
            resetHeap[index].date = date
            if date < previous { siftUp(from: index) } else { siftDown(from: index) }
        } else if let date {
            resetHeap.append(ResetNode(accountID: accountID, date: date))
            let index = resetHeap.index(before: resetHeap.endIndex)
            resetPositions[accountID] = index
            siftUp(from: index)
        }
    }

    private mutating func removeReset(at index: Int) {
        let removedID = resetHeap[index].accountID
        let last = resetHeap.index(before: resetHeap.endIndex)
        if index != last { swapNodes(index, last) }
        resetHeap.removeLast()
        resetPositions.removeValue(forKey: removedID)
        guard index < resetHeap.count else { return }
        let parent = (index - 1) / 2
        if index > 0, isEarlier(resetHeap[index], than: resetHeap[parent]) {
            siftUp(from: index)
        } else {
            siftDown(from: index)
        }
    }

    private mutating func siftUp(from start: Int) {
        var child = start
        while child > 0 {
            let parent = (child - 1) / 2
            guard isEarlier(resetHeap[child], than: resetHeap[parent]) else { break }
            swapNodes(child, parent)
            child = parent
        }
    }

    private mutating func siftDown(from start: Int) {
        var parent = start
        while true {
            let left = parent * 2 + 1
            guard left < resetHeap.count else { return }
            let right = left + 1
            let child = right < resetHeap.count
                && isEarlier(resetHeap[right], than: resetHeap[left]) ? right : left
            guard isEarlier(resetHeap[child], than: resetHeap[parent]) else { return }
            swapNodes(parent, child)
            parent = child
        }
    }

    private func isEarlier(_ lhs: ResetNode, than rhs: ResetNode) -> Bool {
        if lhs.date != rhs.date { return lhs.date < rhs.date }
        return lhs.accountID.rawValue < rhs.accountID.rawValue
    }

    private mutating func swapNodes(_ lhs: Int, _ rhs: Int) {
        resetHeap.swapAt(lhs, rhs)
        resetPositions[resetHeap[lhs].accountID] = lhs
        resetPositions[resetHeap[rhs].accountID] = rhs
    }
}

/// A virtualized run of every enabled account's live usage windows.
///
/// Usage settings and the Option-click toolbar popover share this exact hierarchy. The header is
/// retained because it is constant-size; account cards are table rows, so provider/account
/// cardinality affects cheap values and scroll extent rather than view construction at open. The
/// popover supplies a bounded viewport, while Settings exposes the table's full logical height to
/// the page's existing scroll view.
final class AccountUsageFleetView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    typealias LimitsProvider = @MainActor (AccountID) -> [CustomLimit]

    enum ScrollHost: Equatable {
        /// The fleet is the only vertical viewport, as in the pinned toolbar popover.
        case standalone
        /// The enclosing Settings page owns the only vertical viewport. The table contributes
        /// its complete logical height while that outer clip remains its cell viewport.
        case nestedPage
    }

    private let maximumHeight: CGFloat
    private let scrollHost: ScrollHost
    private let limitsProvider: LimitsProvider
    private let summaryTitle = NSTextField(labelWithString: "")
    private let summaryStatus = NSTextField(labelWithString: "")
    private let summaryReset = NSTextField(labelWithString: "")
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
    /// with one **Allow…** under the cards rather than a notice inside each one: on a glance
    /// surface the same sentence repeated per card was most of what there was to read.
    private var waitingGrantAccountIDs: Set<AccountID> = []
    private var columns = AccountUsageFleetColumns(
        identity: 0,
        windowName: 0,
        value: 0,
        countdown: 0,
        moment: 0
    )
    private var summaryIndex = AccountUsageFleetSummaryIndex()
    private var estimatedContentHeight: CGFloat = 0
    private var now = Date()
    private var tableIsBound = false
    private let keychainAccess: ClaudeKeychainAccess
    private let appEvents = AppEventObservations()

    var onHandoff: ((AgentAccount) -> Void)?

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
    /// The logins the fleet's one **Allow…** asks for, in fleet order — empty while it is hidden.
    var keychainGrantAccountIDsForTesting: [AccountID] {
        keychainRow.isHidden ? [] : waitingGrantAccounts().map(\.id)
    }
    var keychainNoticeForTesting: String { keychainNotice.stringValue }
    var summaryResetForTesting: String { summaryReset.stringValue }
    var columnsForTesting: AccountUsageFleetColumns { columns }
    /// The window lines of the card in `row`, materializing it if it is not on screen.
    func glanceRowsForTesting(row: Int) -> [UsageWindowGlanceRow] {
        guard let host = table.view(atColumn: 0, row: row, makeIfNecessary: true) else { return [] }
        func lines(in view: NSView) -> [UsageWindowGlanceRow] {
            view.subviews.flatMap { ($0 as? UsageWindowGlanceRow).map { [$0] } ?? lines(in: $0) }
        }
        return lines(in: host)
    }

    init(
        maximumHeight: CGFloat = Design.AccountUsageFleet.settingsMaximumHeight,
        scrollHost: ScrollHost = .standalone,
        limitsProvider: @escaping LimitsProvider = {
            CustomLimitSettings.shared.rules(for: $0)
        },
        keychainAccess: ClaudeKeychainAccess = .shared
    ) {
        self.maximumHeight = maximumHeight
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
        columns = AccountUsageFleetColumns.measured(for: items, now: now)
        summaryIndex.rebuild(items: items, now: now)
        estimatedContentHeight = items.reduce(CGFloat.zero) { partial, item in
            partial + estimatedHeight(for: item)
        } + CGFloat(max(items.count - 1, 0)) * Design.AccountUsageFleet.accountGap
        applySummary()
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
            allowsHandoff: previous.allowsHandoff
        )
        let previousHeight = estimatedHeight(for: previous)
        items[index] = updated
        if keychainAccess.offersGrant(for: updated.account) {
            waitingGrantAccountIDs.insert(accountID)
        } else {
            waitingGrantAccountIDs.remove(accountID)
        }
        let widened = columns.widen(toFit: updated, now: now)
        summaryIndex.update(item: updated, now: now)
        estimatedContentHeight += estimatedHeight(for: updated) - previousHeight
        applySummary()
        applyKeychainGrant()
        applyLimitLegend()
        applyContentHeight()

        if tableIsBound {
            let rows = IndexSet(integer: index)
            table.noteHeightOfRows(withIndexesChanged: rows)
            // A wider column moves every bar, so the cards already on screen take the new
            // widths too; the rest pick them up when they are materialized.
            reloadCards(widened ? rows.union(visibleRows()) : rows)
        }
        return true
    }

    /// Re-draws the one card whose login's keychain answer changed, and the fleet's **Allow…**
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
        summaryReset.stringValue = summary.nextReset.map {
            [
                L10n.format("Next reset in %@", UsageFormat.remaining(until: $0, from: now)),
                UsageFormat.glanceMoment($0, from: now)
            ].joined(separator: UsageDefaults.segmentSeparator)
        } ?? ""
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

    private func reloadCards(_ rows: IndexSet) {
        let rows = rows.filteredIndexSet { items.indices.contains($0) }
        guard !rows.isEmpty else { return }
        table.reloadData(
            forRowIndexes: rows,
            columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns)
        )
    }

    private func applyLimitLegend() {
        limitLegend.isHidden = !items.contains { item in
            guard let usage = item.reading.usage else { return false }
            let visible = Array(usage.allWindows.lazy
                .filter { !$0.isExpired(at: self.now) }
                .prefix(Design.AccountUsageFleet.maximumWindowsPerAccount))
            return CustomLimitBounds.hasDrawableLine(
                in: visible,
                rules: limitsByAccountID[item.account.id] ?? [],
                at: now
            )
        }
    }

    static func stablyOrdered(_ items: [AccountUsageFleetItem]) -> [AccountUsageFleetItem] {
        items.sorted {
            if $0.isCurrent != $1.isCurrent { return $0.isCurrent }
            let providerOrder = $0.account.provider.displayName.localizedStandardCompare(
                $1.account.provider.displayName
            )
            if providerOrder != .orderedSame { return providerOrder == .orderedAscending }
            let nameOrder = $0.account.displayName.localizedStandardCompare($1.account.displayName)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return $0.account.id.rawValue < $1.account.id.rawValue
        }
    }

    private func setupViews() {
        translatesAutoresizingMaskIntoConstraints = false

        summaryTitle.applyFont(.body)
        summaryTitle.textColor = Design.Text.label
        summaryStatus.applyFont(.subheading)
        summaryStatus.textColor = Design.Text.secondary
        summaryReset.applyFont(.caption)
        summaryReset.textColor = Design.Text.tertiary

        let summaryLabels = NSStackView(views: [summaryTitle, summaryStatus])
        summaryLabels.orientation = .vertical
        summaryLabels.alignment = .leading
        summaryLabels.spacing = Design.Spacing.hairline
        summaryLabels.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let summaryRow = NSStackView(views: [summaryLabels, spacer, summaryReset])
        summaryRow.orientation = .horizontal
        summaryRow.alignment = .centerY
        summaryRow.spacing = Design.Spacing.medium

        // This view is asked for a fitting size before the popover has appeared in a window.
        // Seed the document at that known viewport width so AppKit's first automatic-height pass
        // measures the same lines it will actually paint. The autoresizing mask below takes over
        // as soon as a settings page or resized popover supplies a different clip width.
        table.frame = NSRect(
            x: 0,
            y: 0,
            width: Design.AccountUsageFleet.popoverWidth - Design.Spacing.inset * 2,
            height: Design.AccountUsageFleet.minimumViewportHeight
        )
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("UsageFleetAccount"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        // Account cards own their own insets and rounded surface. A plain/inset table adds a
        // second platform gutter around each recycled row, making this compact popover read like
        // a narrow list inside a list.
        table.style = .fullWidth
        table.selectionHighlightStyle = .none
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.intercellSpacing = NSSize(width: 0, height: Design.AccountUsageFleet.accountGap)
        table.rowHeight = AccountUsageFleetCardView.minimumHeight + Design.AccountUsageFleet.cellInset * 2
        // Every child has a bounded, fixed line shape. Returning that height from the cheap item
        // value avoids AppKit retaining an automatic-height measured at the table's pre-popover
        // fitting width, which otherwise leaves phantom space between recycled cards.
        table.usesAutomaticRowHeights = false
        // An NSTableView installed as a scroll view's document view does not inherit the clip
        // width through Auto Layout. Keep the document and its sole column tracking the viewport;
        // otherwise its launch-time fitting width becomes permanent, cards render too narrow,
        // and AppKit's automatic-height cache spaces later rows using those wrapped measurements.
        let accountRows: NSView
        switch scrollHost {
        case .standalone:
            table.autoresizingMask = [.width]
            let scroll = ThemedScrollView()
            scroll.documentView = table
            scroll.hasVerticalScroller = true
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

        let content = NSStackView(views: [summaryRow, accountRows, keychainRow, limitLegend])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = Design.Spacing.small
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)

        let initialHeight = scrollHost == .standalone
            ? Design.AccountUsageFleet.minimumViewportHeight
            : 0
        let contentHeight = accountRows.heightAnchor.constraint(equalToConstant: initialHeight)
        contentHeightConstraint = contentHeight

        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
            summaryRow.widthAnchor.constraint(equalTo: content.widthAnchor),
            accountRows.widthAnchor.constraint(equalTo: content.widthAnchor),
            keychainRow.widthAnchor.constraint(equalTo: content.widthAnchor),
            limitLegend.widthAnchor.constraint(equalTo: content.widthAnchor),
            contentHeight
        ])

        show([])
        setAccessibilityIdentifier("usage.current-capacity")
    }

    private func applyContentHeight() {
        switch scrollHost {
        case .standalone:
            contentHeightConstraint?.constant = min(
                max(estimatedContentHeight, Design.AccountUsageFleet.minimumViewportHeight),
                maximumHeight
            )
        case .nestedPage:
            contentHeightConstraint?.constant = estimatedContentHeight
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

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard items.indices.contains(row) else { return table.rowHeight }
        return estimatedHeight(for: items[row])
    }

    /// Exact rather than estimated: every line of a card is `lineHeight`, so its height is its
    /// line count, and the table never measures a card to learn it.
    private func estimatedHeight(for item: AccountUsageFleetItem) -> CGFloat {
        AccountUsageFleetCardView.height(for: item, at: now) + Design.AccountUsageFleet.cellInset * 2
    }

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
        let card = AccountUsageFleetCardView(
            item: item,
            now: now,
            limits: limitsByAccountID[item.account.id] ?? [],
            columns: columns
        )
        card.onHandoff = { [weak self] account in self?.onHandoff?(account) }
        host.install(
            card,
            columnWidth: tableView.tableColumns.first?.width ?? tableView.bounds.width,
            // These cards deliberately use a non-glowing panel surface, so the 48-point halo
            // clearance used by glowing settings panels would only become empty row padding.
            horizontalInset: Design.AccountUsageFleet.cellInset,
            topInset: Design.AccountUsageFleet.cellInset,
            bottomInset: Design.AccountUsageFleet.cellInset
        )
        return host
    }
}

// MARK: - ThemeDerivedContent

extension AccountUsageFleetView: ThemeDerivedContent {
    /// A theme or a font override changes what every column measures. The fleet measures again
    /// and redraws the cards on screen; the rest take the new widths when they are materialized.
    func rederiveThemedContent() {
        let remeasured = AccountUsageFleetColumns.measured(for: items, now: now)
        guard remeasured != columns else { return }
        columns = remeasured
        if tableIsBound { reloadCards(visibleRows()) }
    }
}
