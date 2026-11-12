import AppKit

/// One Settings page hierarchy for the macOS host and the Linux AppKit shim.
@MainActor
enum SettingsPageStructure {
    /// Spend the decorative glow space before squeezing a card's readable column. The header
    /// and body derive the same inset from their shared page width, including in a sidepane.
    static func gutter(for width: CGFloat) -> CGFloat {
        min(Design.Size.glowGutter, max(Design.Spacing.small, (width - 360) / 2))
    }

    static func scrolling(_ sections: [NSView]) -> NSView {
        let stack = NSStackView(views: sections)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.Spacing.large
        stack.translatesAutoresizingMaskIntoConstraints = false

        let document = SettingsFlippedView()
        document.addSubview(stack)

        let scrollView = SettingsScrollingPageView()
        scrollView.hasVerticalScroller = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false

        let leadingGutter = stack.leadingAnchor.constraint(equalTo: document.leadingAnchor,
                                                           constant: Design.Size.glowGutter)
        let trailingGutter = stack.trailingAnchor.constraint(equalTo: document.trailingAnchor,
                                                             constant: -Design.Size.glowGutter)
        scrollView.leadingGutter = leadingGutter
        scrollView.trailingGutter = trailingGutter
        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor,
                                       constant: Design.Spacing.large),
            leadingGutter,
            trailingGutter,
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor,
                                          constant: -Design.Spacing.large)
        ])
        for section in sections {
            section.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return scrollView
    }

    static func section(caption: NSView?, content: NSView) -> NSView {
        let views = (caption.map { [$0] } ?? []) + [content]
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.Spacing.small
        content.translatesAutoresizingMaskIntoConstraints = false
        content.leadingAnchor.constraint(equalTo: stack.leadingAnchor).isActive = true
        content.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true
        return stack
    }

    static func caption(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text.localizedUppercase)
        label.applyFont(.caption)
        label.textColor = Design.Text.tertiary
        return label
    }

    static func header(title: String, summary: String?, actions: [NSView])
        -> (view: NSView, summaryField: NSTextField?) {
        let heading = NSTextField(labelWithString: title)
        heading.applyFont(.heading)
        heading.textColor = Design.Text.label
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var labelViews: [NSView] = [heading]
        var summaryField: NSTextField?
        if let summary {
            let line = NSTextField(labelWithString: summary)
            line.applyFont(.subheading)
            line.textColor = Design.Text.secondary
            line.lineBreakMode = .byTruncatingTail
            line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            labelViews.append(line)
            summaryField = line
        }

        let labels = NSStackView(views: labelViews)
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = Design.Spacing.hairline
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
        labels.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = Design.Spacing.medium
        row.addArrangedSubview(labels)
        for action in actions {
            action.setContentHuggingPriority(.required, for: .horizontal)
            row.addArrangedSubview(action)
        }
        return (row, summaryField)
    }
}

private final class SettingsScrollingPageView: ThemedScrollView {
    var leadingGutter: NSLayoutConstraint?
    var trailingGutter: NSLayoutConstraint?

    override func layout() {
        if bounds.width > 0 {
            let gutter = SettingsPageStructure.gutter(for: bounds.width)
            if leadingGutter?.constant != gutter { leadingGutter?.constant = gutter }
            if trailingGutter?.constant != -gutter { trailingGutter?.constant = -gutter }
        }
        super.layout()
    }
}

/// The fixed title band above the scrolling Settings body.
final class SettingsPageView: NSView {
    private let summaryField: NSTextField?
    private var leadingGutter: NSLayoutConstraint?
    private var trailingGutter: NSLayoutConstraint?

    init(header: NSView, summaryField: NSTextField?, body: NSView) {
        self.summaryField = summaryField
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let separator = SeparatorView()
        for child in [header, separator, body] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
        }

        let leadingGutter = header.leadingAnchor.constraint(equalTo: leadingAnchor,
                                                           constant: Design.Size.glowGutter)
        let trailingGutter = header.trailingAnchor.constraint(equalTo: trailingAnchor,
                                                             constant: -Design.Size.glowGutter)
        self.leadingGutter = leadingGutter
        self.trailingGutter = trailingGutter
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: Design.Spacing.large),
            leadingGutter,
            trailingGutter,
            separator.topAnchor.constraint(equalTo: header.bottomAnchor,
                                           constant: Design.Spacing.medium),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            body.topAnchor.constraint(equalTo: separator.bottomAnchor),
            body.leadingAnchor.constraint(equalTo: leadingAnchor),
            body.trailingAnchor.constraint(equalTo: trailingAnchor),
            body.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    override func layout() {
        if bounds.width > 0 {
            let gutter = SettingsPageStructure.gutter(for: bounds.width)
            if leadingGutter?.constant != gutter { leadingGutter?.constant = gutter }
            if trailingGutter?.constant != -gutter { trailingGutter?.constant = -gutter }
        }
        super.layout()
    }

    func updateSummary(_ text: String) {
        summaryField?.stringValue = text
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// Top-left origin so a short Settings page remains at the top of its scroll view.
final class SettingsFlippedView: NSView {
    override var isFlipped: Bool { true }
}
