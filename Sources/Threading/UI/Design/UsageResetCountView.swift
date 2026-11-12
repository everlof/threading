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


/// A virtual usage-list row: the reset's name and count, with its expiry beneath. Provider
/// names truncate within the row instead of widening a fact sheet's label column.
final class UsageResetDetailRow: NSView {
    private let fact: FactSheetView.Fact

    init(fact: FactSheetView.Fact) {
        self.fact = fact
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let title = NSTextField(labelWithString: fact.label)
        title.applyFont(.caption)
        title.textColor = Design.Text.secondary
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        title.toolTip = fact.label
        let count = NSTextField(labelWithString: fact.value)
        count.applyFont(.control)
        count.textColor = Design.Text.label
        count.setContentCompressionResistancePriority(.required, for: .horizontal)
        count.setContentHuggingPriority(.required, for: .horizontal)
        let header = NSStackView(views: [title, count])
        header.orientation = .horizontal
        header.distribution = .fill
        header.alignment = .firstBaseline
        header.spacing = Design.Spacing.small
        let stack = NSStackView(views: [header])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.Spacing.tight
        stack.translatesAutoresizingMaskIntoConstraints = false
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        if let detail = fact.detail {
            let label = NSTextField(wrappingLabelWithString: detail)
            label.applyFont(.caption)
            label.textColor = Design.Text.tertiary
            label.setAccessibilityElement(false)
            stack.addArrangedSubview(label)
            label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        title.setAccessibilityElement(false)
        count.setAccessibilityElement(false)
        setAccessibilityIdentifier(fact.identifier)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityValue() -> Any? {
        [fact.label, fact.value, fact.detail].compactMap { $0 }.joined(separator: "\n")
    }
}
