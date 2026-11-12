import AppKit

/// One fixed-size fact beside the usage windows. Its parent owns hover, keyboard and
/// accessibility interaction, so this adds no second control inside the usage button.
final class UsageResetCountView: NSView {
    private let symbol = NSImageView()
    private let value = NSTextField(labelWithString: "—")

    var text: String { value.stringValue }

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        symbol.image = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: nil)
        symbol.translatesAutoresizingMaskIntoConstraints = false
        symbol.setAccessibilityElement(false)
        value.applyFont(.control)
        value.setAccessibilityElement(false)
        value.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = NSStackView(views: [symbol, value])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = Design.Spacing.tight
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            symbol.widthAnchor.constraint(equalToConstant: AccountUsageItemDefaults.ringSize),
            symbol.heightAnchor.constraint(equalTo: symbol.widthAnchor),
        ])
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    convenience init() { self.init(frame: .zero) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(count: Int?, ink: Design.Ink) {
        value.stringValue = count.map(String.init) ?? "—"
        value.textColor = ink.secondary
        symbol.contentTintColor = ink.secondary
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(
            width: AccountUsageItemDefaults.ringSize + Design.Spacing.tight
                + value.intrinsicContentSize.width,
            height: max(AccountUsageItemDefaults.ringSize, value.intrinsicContentSize.height)
        )
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}


/// The banked-resets heading in the usage list. It states the section's name and total on the
/// name-and-value line a usage window states, so one column of values runs down the popover,
/// and draws a rule above itself: below the windows the list stops measuring what was spent and
/// starts counting what is held in reserve. Without the rule the heading read as a fourth window
/// that had lost its bar.
final class UsageResetSummaryRow: UsageResetListRow {

    /// A nil `count` is inventory the provider did not report, which is never zero; `note` says
    /// why the grants beneath add up to less than the count. `separated` is false only when the
    /// row heads the list, where a rule would divide it from nothing.
    init(count: Int?, note: String?, separated: Bool, width: CGFloat) {
        super.init(width: width)
        let name = line(L10n.string("Banked resets"), font: .control, color: Design.Text.secondary)
        let value = line(
            count.map(String.init) ?? UsageDefaults.unknownValue,
            font: .control,
            color: Design.Text.label
        )
        var lines: [NSView] = [nameAndValue(name, value)]
        if let note {
            lines.append(wrappedLine(note, font: .detail(), color: Design.Text.tertiary))
        }
        if separated {
            let rule = SeparatorView()
            lines.insert(rule, at: 0)
            stack(lines).setCustomSpacing(Design.Spacing.medium, after: rule)
        } else {
            stack(lines)
        }
        setAccessibilityIdentifier("usage.bankedResets")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// One banked grant: the provider's own name for it, wrapped rather than cut short — the words
/// that tell a full reset from one model's tend to come last — over when it lapses.
///
/// A grant holding several uses counts them in the value column. A single use is what a row
/// already says, and printing `1` beside every grant put a column of ones under the total they
/// added up to. A grant that cannot be spent right now steps back a tier and says why.
final class UsageResetGrantRow: UsageResetListRow {

    init(credit: AccountUsage.ResetCredit, now: Date, identifier: String, width: CGFloat) {
        super.init(width: width)
        let usable = credit.usableNow != false
        let title = wrappedLine(
            credit.title,
            font: .controlRegular,
            color: usable ? Design.Text.label : Design.Text.secondary
        )
        var lines: [NSView] = [title]
        if credit.remainingCount > 1 {
            let uses = line(
                L10n.format("%@×", String(credit.remainingCount)),
                font: .control,
                color: usable ? Design.Text.label : Design.Text.secondary
            )
            lines = [nameAndValue(title, uses)]
        }
        lines.append(wrappedLine(
            Self.expiry(of: credit, at: now),
            font: .detail(),
            color: Self.expiresSoon(credit, at: now) ? Design.Status.warning : Design.Text.tertiary
        ))
        if !usable {
            lines.append(wrappedLine(
                L10n.string("Not usable right now"),
                font: .detail(),
                color: Design.Text.secondary
            ))
        }
        stack(lines)
        setAccessibilityIdentifier(identifier)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// When the grant lapses, in the vocabulary the window rows use for a reset: a time, a
    /// weekday or `tomorrow` within the coming week, and past that the date alone — with its
    /// year only once it is not this one. A minute and a time zone a month out was precision
    /// nobody plans by, and the zone was the one clause on the popover no other line carried.
    static func expiry(of credit: AccountUsage.ResetCredit, at now: Date) -> String {
        guard let expiry = credit.expiresAt else { return L10n.string("Expiry not reported") }
        guard expiry.timeIntervalSince(now) >= UsageResetRowDefaults.datedHorizon else {
            return L10n.format("Expires %@", UsageFormat.absolute(expiry, from: now))
        }
        let date = Calendar.current.isDate(expiry, equalTo: now, toGranularity: .year)
            ? expiry.formatted(.dateTime.day().month(.abbreviated))
            : expiry.formatted(.dateTime.day().month(.abbreviated).year())
        return L10n.format("Expires %@", date)
    }

    /// A use that lapses within the day is the one thing in this section worth acting on now.
    static func expiresSoon(_ credit: AccountUsage.ResetCredit, at now: Date) -> Bool {
        guard let expiry = credit.expiresAt else { return false }
        return expiry.timeIntervalSince(now) < UsageResetRowDefaults.cautionHorizon
    }
}

/// The anatomy the reset section's rows share: stacked lines at the window rows' spacing, a
/// name-and-value line, and wrapping lines measured at the width the list was laid out at.
/// The list measures a row before the table has placed it, so a wrapping line cannot wait for a
/// layout pass to learn how wide it is — it would measure as one unbroken line and clip.
class UsageResetListRow: NSView {
    private let measure: CGFloat
    private var wrapping: [(label: NSTextField, inset: CGFloat)] = []

    init(width: CGFloat) {
        measure = max(1, width)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func line(_ text: String, font: Design.FontRole, color: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.applyFont(font)
        label.textColor = color
        label.setAccessibilityElement(false)
        return label
    }

    func wrappedLine(_ text: String, font: Design.FontRole, color: NSColor) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.applyFont(font)
        label.textColor = color
        label.isSelectable = false
        label.setAccessibilityElement(false)
        label.preferredMaxLayoutWidth = measure
        wrapping.append((label, 0))
        return label
    }

    /// `leading` takes what `trailing` leaves; a wrapping name re-measures to that remainder.
    func nameAndValue(_ leading: NSTextField, _ trailing: NSTextField) -> NSStackView {
        trailing.setContentHuggingPriority(.required, for: .horizontal)
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
        leading.setContentHuggingPriority(.defaultLow, for: .horizontal)
        leading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let inset = trailing.intrinsicContentSize.width + Design.Spacing.small
        if let index = wrapping.firstIndex(where: { $0.label === leading }) {
            wrapping[index].inset = inset
            leading.preferredMaxLayoutWidth = max(1, measure - inset)
        }
        let row = NSStackView(views: [leading, trailing])
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.distribution = .fill
        row.spacing = Design.Spacing.small
        return row
    }

    @discardableResult
    func stack(_ lines: [NSView]) -> NSStackView {
        let column = NSStackView(views: lines)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Design.Spacing.tight
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        for line in lines {
            line.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        return column
    }

    /// A column narrower than the one measured — a legacy scroller taking its width — wraps
    /// again at what it was given rather than clipping the last word.
    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        for (label, inset) in wrapping {
            let available = max(1, bounds.width - inset)
            guard abs(label.preferredMaxLayoutWidth - available) >= 0.5 else { continue }
            label.preferredMaxLayoutWidth = available
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityValue() -> Any? {
        texts(in: self).joined(separator: "\n")
    }

    private func texts(in view: NSView) -> [String] {
        if let label = view as? NSTextField { return label.stringValue.isEmpty ? [] : [label.stringValue] }
        return view.subviews.flatMap(texts(in:))
    }
}

enum UsageResetRowDefaults {
    /// Past a week out an expiry is a date; inside it, the time and weekday the window rows use.
    static let datedHorizon = UsageDefaults.sevenDaySeconds

    /// Within a day of lapsing, the expiry line takes the caution ink.
    static let cautionHorizon: TimeInterval = 24 * 60 * 60
}
