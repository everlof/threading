import AppKit

/// One rate-limit window in one login's row of the all-account fleet: the bar with its time and
/// limit marks beside the percentage, `▕██████│░░░▏ 62%`, or, once the window is spent, the wait
/// and the moment it is back, `1d 23h  Tue 20:00`.
///
/// The fleet is read *down* a column: every login's weekly window stands under the same heading,
/// so the question "who has room on this one" is one run of the eye. That only works if every
/// cell puts its bar in the same place, which no cell can decide alone, so the widths are the
/// fleet's (`AccountUsageFleetColumns`) and the window's name is the column's heading rather
/// than something each cell repeats.
///
/// **A spent window prints when it ends instead of how full it is.** A full bar beside `100%`
/// says only that it is full, twice, and loudest on the logins that matter least right now. The
/// one fact still worth a glance is the reset, so that takes the cell. A window settled by the
/// one holding its login out draws nothing at all (see `AccountUsageFleetRow`).
///
/// The reading is `UsageWindowRow`'s: the same printed percentage, the same severity against the
/// user's own line, the same bar with the same marks. Only the arrangement differs, so the two
/// can never disagree about one window. What the cell abbreviates or leaves out is in its
/// tooltip and in what it is read out as, in full.
final class UsageWindowGlanceCell: NSView {

    // MARK: - Properties

    /// Which window this cell stands for.
    let windowID: String

    private let reading: AccountUsageFleetRow.Cell
    private let valueLabel = NSTextField(labelWithString: "")
    private let countdownLabel = NSTextField(labelWithString: "")
    private let momentLabel = NSTextField(labelWithString: "")
    private let bar = UsageBarView()

    var readingForTesting: AccountUsageFleetRow.Cell { reading }
    var valueTextForTesting: String { valueLabel.isHidden ? "" : valueLabel.stringValue }
    var countdownTextForTesting: String { countdownLabel.isHidden ? "" : countdownLabel.stringValue }
    var momentTextForTesting: String { momentLabel.isHidden ? "" : momentLabel.stringValue }
    /// The gauge, while the cell draws one.
    var barForTesting: UsageBarView? { bar.isHidden ? nil : bar }

    // MARK: - Initialization

    init(
        window: AccountUsage.Window,
        reading: AccountUsageFleetRow.Cell = .gauge,
        now: Date = Date(),
        limits: [CustomLimit] = [],
        columns: AccountUsageFleetColumns
    ) {
        windowID = window.id
        self.reading = reading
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
        valueLabel.applyFont(.numericControl())
        valueLabel.alignment = .right
        // The wait takes the percentage's place and its weight: it is the cell's reading now.
        // The moment is the same fact as a clock time, for whoever is planning around it.
        countdownLabel.applyFont(.numericControl())
        countdownLabel.textColor = UsageSeverity.critical.glyphColor
        momentLabel.applyFont(.numericDetail())
        momentLabel.textColor = Design.Text.tertiary

        // The cell is read out as one sentence (see `apply`), so its parts are not read again
        // one by one after it.
        let labels = [valueLabel, countdownLabel, momentLabel]
        for label in labels {
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            label.setAccessibilityElement(false)
            addSubview(label)
        }
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.setAccessibilityElement(false)
        addSubview(bar)

        let showsGauge = reading == .gauge
        var showsReturn = false
        if case .returns = reading { showsReturn = true }
        bar.isHidden = !showsGauge
        valueLabel.isHidden = !showsGauge
        countdownLabel.isHidden = !showsReturn
        momentLabel.isHidden = !showsReturn

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: columns.cell),
            heightAnchor.constraint(equalToConstant: Design.AccountUsageFleet.rowHeight),

            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.centerYAnchor.constraint(equalTo: centerYAnchor),
            valueLabel.leadingAnchor.constraint(equalTo: bar.trailingAnchor, constant: Design.Spacing.small),
            valueLabel.widthAnchor.constraint(equalToConstant: columns.value),
            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor),

            // The wait holds a column of its own inside the cell, so the moments beside it
            // start in one place down the fleet whatever each wait measures.
            countdownLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            countdownLabel.widthAnchor.constraint(equalToConstant: columns.countdown),
            momentLabel.leadingAnchor.constraint(equalTo: countdownLabel.trailingAnchor, constant: Design.Spacing.small),
            momentLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor)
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
        let reset = UsageWindowRow.reset(for: window, expired: expired, now: now)

        // The cell abbreviates or stands empty; the tooltip and what it is read out as do not.
        // Both carry the window's own name, which the cell leaves to its column's heading, the
        // full reset sentence with its "tomorrow", and the exact rule a drawn line stands for,
        // which neither colour nor position can say.
        let spoken = UsageWindowRow.spoken(window: window, expired: expired, rule: rule)
        toolTip = [spoken, reset].filter { !$0.isEmpty }.joined(separator: "\n")
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(
            [spoken, reset].filter { !$0.isEmpty }.joined(separator: UsageDefaults.segmentSeparator)
        )

        switch reading {
        case .gauge:
            let cap = rule.flatMap {
                CustomLimitBounds.resolvedBound(of: $0, window: window, at: now)
            }
            valueLabel.stringValue = UsageWindowRow.value(for: window, expired: expired)
            valueLabel.textColor = severity == .normal ? Design.Text.label : severity.glyphColor
            bar.apply(
                fraction: expired ? 0 : (window.fraction ?? 0),
                tint: severity.barColor,
                timeMark: expired ? nil : window.elapsedFraction(at: now),
                capMark: cap,
                animated: false
            )
        case .returns(let resetsAt):
            countdownLabel.stringValue = UsageFormat.remaining(until: resetsAt, from: now)
            momentLabel.stringValue = UsageFormat.glanceMoment(resetsAt, from: now)
        case .settled:
            break
        }
    }
}
