import AppKit

/// One account in the fleet, as a glance: who it is in a column of its own on the left, one line
/// per active window on the right.
///
/// Every line is `lineHeight` tall, so a card's height is its line count — the identity column's
/// two, or the window lines when there are more — and the table is told it without measuring.
/// The column widths are the fleet's (`AccountUsageFleetColumns`), which is what puts every
/// card's bars, percentages and resets in the same place as every other card's.
///
/// What the earlier card wrote out in full is one hover away rather than gone: the provider, the
/// email, the plan, how old the reading is and where it came from are the identity column's
/// tooltip, and each window line's tooltip says when it resets in words.
final class AccountUsageFleetCardView: NSView {
    private let item: AccountUsageFleetItem
    private let now: Date
    private let limits: [CustomLimit]
    private let columns: AccountUsageFleetColumns
    var onHandoff: ((AgentAccount) -> Void)?

    /// A card with no more lines than its identity column.
    static var minimumHeight: CGFloat { height(lines: Design.AccountUsageFleet.identityLines) }

    static func height(for item: AccountUsageFleetItem, at now: Date) -> CGFloat {
        height(lines: max(
            Design.AccountUsageFleet.identityLines,
            windowLineCount(for: item, at: now)
        ))
    }

    private static func height(lines: Int) -> CGFloat {
        let fleet = Design.AccountUsageFleet.self
        return CGFloat(lines) * fleet.lineHeight
            + CGFloat(max(lines - 1, 0)) * fleet.lineGap
            + fleet.cardVerticalInset * 2
    }

    /// One line per drawn window and one more when some are left out — or the single caption
    /// that stands in when there is no window to draw.
    private static func windowLineCount(for item: AccountUsageFleetItem, at now: Date) -> Int {
        guard let usage = item.reading.usage else { return 1 }
        let active = usage.allWindows.lazy.filter { !$0.isExpired(at: now) }.count
        let drawn = min(active, Design.AccountUsageFleet.maximumWindowsPerAccount)
        guard drawn > 0 else { return 1 }
        return drawn + (active > drawn ? 1 : 0)
    }

    init(
        item: AccountUsageFleetItem,
        now: Date,
        limits: [CustomLimit],
        columns: AccountUsageFleetColumns
    ) {
        self.item = item
        self.now = now
        self.limits = limits
        self.columns = columns
        super.init(frame: .zero)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupViews() {
        wantsLayer = true
        applySurface(fill: Design.Surface.panel, radius: .panel, border: Design.Surface.border)

        let fleet = Design.AccountUsageFleet.self
        let identity = identityColumn()
        let windows = windowColumn()
        addSubview(identity)
        addSubview(windows)
        NSLayoutConstraint.activate([
            identity.leadingAnchor.constraint(equalTo: leadingAnchor, constant: fleet.cardHorizontalInset),
            identity.topAnchor.constraint(equalTo: topAnchor, constant: fleet.cardVerticalInset),
            identity.widthAnchor.constraint(equalToConstant: columns.identity),
            windows.leadingAnchor.constraint(equalTo: identity.trailingAnchor, constant: fleet.columnGap),
            windows.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -fleet.cardHorizontalInset),
            windows.topAnchor.constraint(equalTo: topAnchor, constant: fleet.cardVerticalInset)
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(
            ["\(item.account.provider.displayName), \(item.visibleName)", item.status(at: now)]
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
        )
    }

    /// The name over its plan and freshness, with the move-here button beside both when the
    /// chat can move to this login.
    private func identityColumn() -> NSView {
        let fleet = Design.AccountUsageFleet.self
        let column = NSView()
        column.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView(image: AccountBadge.mark(for: item.account, surface: .usage) ?? NSImage())
        icon.imageScaling = .scaleProportionallyDown
        icon.contentTintColor = Design.Text.secondary
        icon.translatesAutoresizingMaskIntoConstraints = false

        let name = NSTextField(labelWithString: item.visibleName)
        name.applyFont(.body)
        name.textColor = Design.Text.label

        let status = NSTextField(labelWithString: item.status(at: now))
        status.applyFont(.detail())
        status.textColor = Design.Text.tertiary

        for label in [name, status] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.translatesAutoresizingMaskIntoConstraints = false
        }
        for view in [icon, name, status] as [NSView] { column.addSubview(view) }

        let firstLine = fleet.lineHeight / 2
        let secondLine = fleet.lineHeight + fleet.lineGap + fleet.lineHeight / 2
        var constraints = [
            column.heightAnchor.constraint(equalToConstant: secondLine + fleet.lineHeight / 2),
            icon.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            icon.widthAnchor.constraint(equalToConstant: fleet.accountIconSize),
            icon.heightAnchor.constraint(equalToConstant: fleet.accountIconSize),
            icon.centerYAnchor.constraint(equalTo: column.topAnchor, constant: firstLine),
            name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Design.Spacing.tight),
            name.centerYAnchor.constraint(equalTo: column.topAnchor, constant: firstLine),
            // Under the name rather than under the mark: aligned by ink.
            status.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            status.centerYAnchor.constraint(equalTo: column.topAnchor, constant: secondLine)
        ]

        var trailing = column.trailingAnchor
        if item.allowsHandoff {
            let button = handoffButton()
            column.addSubview(button)
            constraints += [
                button.trailingAnchor.constraint(equalTo: column.trailingAnchor),
                button.centerYAnchor.constraint(
                    equalTo: column.topAnchor,
                    constant: (firstLine + secondLine) / 2
                )
            ]
            trailing = button.leadingAnchor
        }
        let gap = item.allowsHandoff ? Design.Spacing.tight : 0
        constraints += [
            name.trailingAnchor.constraint(lessThanOrEqualTo: trailing, constant: -gap),
            status.trailingAnchor.constraint(lessThanOrEqualTo: trailing, constant: -gap)
        ]
        NSLayoutConstraint.activate(constraints)

        column.toolTip = details
        return column
    }

    /// What the glance leaves out, for the moment someone wants it: whose account this is in
    /// full, and how far to trust the reading.
    private var details: String {
        var lines = [L10n.format("%@ — %@", item.account.provider.displayName, item.visibleName)]
        let account = [item.account.presentation(in: .usage).email, item.reading.usage?.planLabel]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: UsageDefaults.segmentSeparator)
        if !account.isEmpty { lines.append(account) }
        if let usage = item.reading.usage {
            var freshness = [L10n.format("Updated %@", UsageFormat.age(of: usage.observedAt, at: now))]
            if let note = UsageFormat.sourceNote(usage.source) { freshness.append(note) }
            if case .stale = item.reading { freshness.append(L10n.string("stale")) }
            lines.append(freshness.joined(separator: UsageDefaults.segmentSeparator))
        }
        return lines.joined(separator: "\n")
    }

    private func handoffButton() -> ThemedIconButton {
        let button = ThemedIconButton(
            symbolName: AccountUsageFleetDefaults.handoffSymbol,
            accessibility: L10n.string("Move to Account"),
            target: .inline,
            inkSource: .chrome
        )
        button.toolTip = L10n.string("Move to Account")
        button.onPress = { [weak self] in
            guard let self else { return }
            self.onHandoff?(self.item.account)
        }
        button.setAccessibilityIdentifier("usage.handoff.\(item.account.id.rawValue)")
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    private func windowColumn() -> NSView {
        var lines: [NSView] = []
        if let usage = item.reading.usage {
            let drawn = item.visibleWindows(at: now)
            lines = drawn.map {
                UsageWindowGlanceRow(window: $0, now: now, limits: limits, columns: columns)
            }
            if drawn.isEmpty {
                lines.append(caption(L10n.string("No active windows")))
            }
            let hidden = usage.allWindows.lazy.filter { !$0.isExpired(at: self.now) }.count
                - drawn.count
            if hidden > 0 {
                lines.append(caption(L10n.format("%d more windows", hidden)))
            }
        } else {
            lines.append(caption(item.reading.error?.message ?? L10n.string("Fetching usage…")))
        }

        let stack = NSStackView(views: lines)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.AccountUsageFleet.lineGap
        stack.translatesAutoresizingMaskIntoConstraints = false
        for line in lines {
            line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
    }

    /// A line of words where a window would be, centred on the line like the readings it
    /// stands in for. The tooltip carries a message the line had to truncate.
    private func caption(_ text: String) -> NSView {
        let label = NSTextField(labelWithString: text)
        label.applyFont(.detail())
        label.textColor = Design.Text.tertiary
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false

        let line = NSView()
        line.toolTip = text
        line.addSubview(label)
        NSLayoutConstraint.activate([
            line.heightAnchor.constraint(equalToConstant: Design.AccountUsageFleet.lineHeight),
            label.leadingAnchor.constraint(equalTo: line.leadingAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: line.trailingAnchor),
            label.centerYAnchor.constraint(equalTo: line.centerYAnchor)
        ])
        return line
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        AppThemeRefresh.repaint(self)
    }
}

/// The fleet's shared column widths, so every card's lines line up.
///
/// A fleet is read across accounts: the eye runs down a column of names, a column of bars, a
/// column of percentages. That only works if every card puts each column in the same place,
/// which no card can decide alone — so the fleet measures what it will actually print (the
/// longest name, the widest window name, countdown and reset moment) and hands every card the
/// same widths. The bar takes whatever is left, and so is the same length on every line.
///
/// The numeric columns use tabular figures, so their width depends on a string's *shape* rather
/// than its digits; they are measured once per shape, which keeps opening a large fleet to a
/// handful of text measurements beyond one name and one status per account. Widening for a
/// changed account is O(that account); only `measured` walks the fleet.
struct AccountUsageFleetColumns: Equatable {
    var identity: CGFloat
    var windowName: CGFloat
    var value: CGFloat
    var countdown: CGFloat
    var moment: CGFloat

    /// The narrowest each column may be: what a full window prints.
    @MainActor static func floor() -> Self {
        var measure = Measure()
        return Self(
            identity: Design.AccountUsageFleet.minimumIdentityWidth,
            windowName: measure.width(UsageDefaults.fiveHourWindowID, .controlRegular),
            value: measure.numericWidth(ColumnTemplate.fullValue, .numericControl()),
            countdown: max(
                measure.numericWidth(ColumnTemplate.longestHours, .numericDetail()),
                measure.numericWidth(ColumnTemplate.longestDays, .numericDetail())
            ),
            moment: 0
        )
    }

    @MainActor static func measured(for items: [AccountUsageFleetItem], now: Date) -> Self {
        var columns = floor()
        var measure = Measure()
        for item in items { columns.widen(toFit: item, now: now, measure: &measure) }
        return columns
    }

    /// Grows any column this account needs more of; returns whether one grew.
    @MainActor @discardableResult
    mutating func widen(toFit item: AccountUsageFleetItem, now: Date) -> Bool {
        var measure = Measure()
        return widen(toFit: item, now: now, measure: &measure)
    }

    @MainActor @discardableResult
    private mutating func widen(
        toFit item: AccountUsageFleetItem,
        now: Date,
        measure: inout Measure
    ) -> Bool {
        let before = self
        let fleet = Design.AccountUsageFleet.self
        // The status line starts under the name rather than under the mark, and both lines end
        // before the handoff button when the card has one.
        let lead = fleet.accountIconSize + Design.Spacing.tight
        let trail = item.allowsHandoff ? Design.Spacing.tight + Design.Size.inlineButtonTarget : 0
        let wanted = lead + trail + max(
            measure.width(item.visibleName, .body),
            measure.width(item.status(at: now), .detail())
        )
        identity = min(max(identity, wanted), fleet.maximumIdentityWidth)

        for window in item.visibleWindows(at: now) {
            windowName = max(windowName, measure.width(window.compactName, .controlRegular))
            value = max(value, measure.numericWidth(
                UsageWindowRow.value(for: window, expired: false),
                .numericControl()
            ))
            guard let resetsAt = window.resetsAt else { continue }
            countdown = max(countdown, measure.numericWidth(
                UsageFormat.remaining(until: resetsAt, from: now),
                .numericDetail()
            ))
            moment = max(moment, measure.numericWidth(
                UsageFormat.glanceMoment(resetsAt, from: now),
                .numericDetail()
            ))
        }
        return self != before
    }

    private enum ColumnTemplate {
        static let fullValue = "100%"
        static let longestHours = "23h 59m"
        static let longestDays = "6d 23h"
    }

    /// Text widths in the fonts the card draws with, resolved once per pass.
    @MainActor private struct Measure {
        private var fonts: [String: NSFont] = [:]
        private var numericWidths: [String: CGFloat] = [:]

        mutating func width(_ text: String, _ role: Design.FontRole) -> CGFloat {
            guard !text.isEmpty else { return 0 }
            let font = resolved(role)
            return ceil((text as NSString).size(withAttributes: [.font: font]).width)
        }

        /// Tabular figures make every digit one width, so one measurement answers for every
        /// string of the same shape.
        mutating func numericWidth(_ text: String, _ role: Design.FontRole) -> CGFloat {
            let shape = String(text.map { $0.isNumber ? "0" : $0 }) + "\u{0}\(role)"
            if let known = numericWidths[shape] { return known }
            let measured = width(text, role)
            numericWidths[shape] = measured
            return measured
        }

        private mutating func resolved(_ role: Design.FontRole) -> NSFont {
            let key = "\(role)"
            if let font = fonts[key] { return font }
            let font = role.resolved()
            fonts[key] = font
            return font
        }
    }
}

enum AccountUsageFleetDefaults {
    static let keychainGrantIdentifier = "usage.keychainGrant.fleet"
    static let handoffSymbol = "arrow.right.circle"
}
