import AppKit

/// One rate-limit window on a single line of the all-account fleet: its short name, the bar with
/// its time mark, the percentage, the countdown and the moment it resets —
/// `7d ▕██████│░░░▏ 62%  2d 22h  Wed 10:00`.
///
/// The fleet is read *across* accounts, so the line's columns belong to the fleet rather than to
/// the line: `AccountUsageFleetColumns` measures the widest name, value, countdown and moment
/// once per presentation and every line takes those widths. What is left is the bar, which then
/// starts and ends in the same place on every line — so one account's fill can be compared with
/// the next by eye, and each fill with its own time mark.
///
/// The reading is `UsageWindowRow`'s: the same printed percentage, the same severity against the
/// user's own line, the same bar with the same marks. Only the arrangement differs, so the two
/// rows can never disagree about one window.
final class UsageWindowGlanceRow: NSView {

    // MARK: - Properties

    /// Which window this line stands for.
    let windowID: String

    private let nameLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "")
    private let countdownLabel = NSTextField(labelWithString: "")
    private let momentLabel = NSTextField(labelWithString: "")
    private let bar = UsageBarView()

    var nameTextForTesting: String { nameLabel.stringValue }
    var valueTextForTesting: String { valueLabel.stringValue }
    var countdownTextForTesting: String { countdownLabel.stringValue }
    var momentTextForTesting: String { momentLabel.stringValue }
    var barForTesting: UsageBarView { bar }

    // MARK: - Initialization

    init(
        window: AccountUsage.Window,
        now: Date = Date(),
        limits: [CustomLimit] = [],
        columns: AccountUsageFleetColumns
    ) {
        windowID = window.id
        super.init(frame: .zero)
        setupViews(columns: columns)
        apply(window: window, now: now, limits: limits)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Private Methods

    private func setupViews(columns: AccountUsageFleetColumns) {
        // Regular weight: the line's emphasis is its reading, and the account's name above it
        // already carries the card's.
        nameLabel.applyFont(.controlRegular)
        nameLabel.textColor = Design.Text.secondary
        valueLabel.applyFont(.numericControl())
        valueLabel.alignment = .right
        // The countdown answers "how soon", the moment "when exactly"; the first is the one a
        // glance is for, so it carries the stronger ink.
        countdownLabel.applyFont(.numericDetail())
        countdownLabel.textColor = Design.Text.secondary
        countdownLabel.alignment = .right
        momentLabel.applyFont(.numericDetail())
        momentLabel.textColor = Design.Text.tertiary

        // The line is read out as one sentence (see `apply`), so its parts are not read again
        // one by one after it.
        let labels = [nameLabel, valueLabel, countdownLabel, momentLabel]
        for label in labels {
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            label.setAccessibilityElement(false)
            addSubview(label)
        }
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.setAccessibilityElement(false)
        addSubview(bar)

        // The moment holds its column only as long as the line can afford it: in a card too
        // narrow for every column it truncates, rather than the bar being asked for a negative
        // width.
        let momentWidth = momentLabel.widthAnchor.constraint(equalToConstant: columns.moment)
        momentWidth.priority = .defaultHigh
        // The bar takes what the columns leave, up to a reach: on a page as wide as Settings an
        // unbounded fill carried each reading most of a page away from its name. Every line of a
        // fleet is the same width, so a capped bar is still the same bar on every card.
        let barReach = bar.widthAnchor.constraint(
            equalToConstant: Design.AccountUsageFleet.maximumBarWidth
        )
        barReach.priority = .defaultLow

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Design.AccountUsageFleet.lineHeight),

            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            nameLabel.widthAnchor.constraint(equalToConstant: columns.windowName),

            bar.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: Design.Spacing.small),
            bar.centerYAnchor.constraint(equalTo: centerYAnchor),
            bar.widthAnchor.constraint(greaterThanOrEqualToConstant: 0),
            bar.widthAnchor.constraint(lessThanOrEqualToConstant: Design.AccountUsageFleet.maximumBarWidth),
            barReach,

            valueLabel.leadingAnchor.constraint(equalTo: bar.trailingAnchor, constant: Design.Spacing.small),
            valueLabel.widthAnchor.constraint(equalToConstant: columns.value),

            countdownLabel.leadingAnchor.constraint(equalTo: valueLabel.trailingAnchor, constant: Design.Spacing.medium),
            countdownLabel.widthAnchor.constraint(equalToConstant: columns.countdown),

            momentLabel.leadingAnchor.constraint(equalTo: countdownLabel.trailingAnchor, constant: Design.Spacing.small),
            momentLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            momentWidth
        ] + labels.map { $0.centerYAnchor.constraint(equalTo: centerYAnchor) })
    }

    private func apply(window: AccountUsage.Window, now: Date, limits: [CustomLimit]) {
        let expired = window.isExpired(at: now)
        let severity = CustomLimitBounds.severity(
            of: expired ? nil : window.fraction,
            on: window.id,
            in: limits,
            window: window,
            at: now
        )
        let rule = CustomLimitBounds.tightest(on: window.id, in: limits, window: window, at: now)
        let cap = rule.flatMap {
            CustomLimitBounds.resolvedBound(of: $0, window: window, at: now)
        }
        let reset = UsageWindowRow.reset(for: window, expired: expired, now: now)

        nameLabel.stringValue = window.compactName
        valueLabel.stringValue = UsageWindowRow.value(for: window, expired: expired)
        valueLabel.textColor = severity == .normal ? Design.Text.label : severity.glyphColor
        if !expired, let resetsAt = window.resetsAt {
            countdownLabel.stringValue = UsageFormat.remaining(until: resetsAt, from: now)
            momentLabel.stringValue = UsageFormat.glanceMoment(resetsAt, from: now)
        }

        // The line abbreviates; the tooltip and what the line is read out as do not. Both carry
        // the full reset sentence — with its "tomorrow" — and the exact rule a drawn line stands
        // for, which neither colour nor position can say.
        let ruleName = rule.map { CustomLimitReceipt.name(for: $0, windowName: window.label) }
        toolTip = [ruleName, reset.isEmpty ? nil : reset].compactMap { $0 }.joined(separator: "\n")
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel([
            UsageWindowRow.spoken(window: window, expired: expired, rule: rule),
            reset
        ].filter { !$0.isEmpty }.joined(separator: UsageDefaults.segmentSeparator))

        bar.apply(
            fraction: expired ? 0 : (window.fraction ?? 0),
            tint: severity.barColor,
            timeMark: expired ? nil : window.elapsedFraction(at: now),
            capMark: cap,
            animated: false
        )
    }
}
