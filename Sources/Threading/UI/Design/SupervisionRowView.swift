import AppKit

/// One virtualized row in a manager's Chats surface.
final class SupervisionRowView: ThemedControl {
    struct Model {
        let title: String
        let agentImage: NSImage?
        let activity: String
        let brief: String
        let event: String
        let accessibility: String
    }

    private let agent = ThemedIconTile(image: nil)
    private let titleLabel = NSTextField(labelWithString: "")
    private let activityBadge = ThemedStatusBadge("", tone: .neutral)
    private let briefLabel = NSTextField(labelWithString: "")
    private let eventLabel = NSTextField(labelWithString: "")
    private let actions = NSStackView()
    private let openButton = ThemedIconButton(
        symbolName: "arrow.up.forward.app",
        accessibility: L10n.string("Open chat"),
        target: .inline
    )
    private let messageButton = ThemedIconButton(
        symbolName: "bubble.left",
        accessibility: L10n.string("Message chat"),
        target: .inline
    )
    private let archiveButton = ThemedIconButton(
        symbolName: "archivebox",
        accessibility: L10n.string("Archive chat"),
        target: .inline
    )
    private let releaseButton = ThemedIconButton(
        symbolName: "person.badge.minus",
        accessibility: L10n.string("Release chat"),
        target: .inline
    )

    var onOpen: (() -> Void)?
    var onMessage: (() -> Void)?
    var onArchive: (() -> Void)?
    var onRelease: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        build()
    }

    convenience init() { self.init(frame: .zero) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ model: Model) {
        agent.setImage(model.agentImage)
        titleLabel.stringValue = model.title
        activityBadge.text = model.activity
        briefLabel.stringValue = model.brief
        eventLabel.stringValue = model.event
        setAccessibilityLabel(model.accessibility)
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityPerformPress() -> Bool {
        guard let onOpen else { return false }
        onOpen()
        return true
    }

    private func build() {
        titleLabel.applyFont(.subheading)
        titleLabel.textColor = Design.Text.label
        titleLabel.lineBreakMode = .byTruncatingTail
        briefLabel.applyFont(.detail())
        briefLabel.textColor = Design.Text.secondary
        briefLabel.lineBreakMode = .byTruncatingTail
        eventLabel.applyFont(.caption)
        eventLabel.textColor = Design.Text.quaternary
        eventLabel.lineBreakMode = .byTruncatingTail

        let text = NSStackView(views: [titleLabel, briefLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = Design.Spacing.hairline
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        briefLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let summary = SettingsFeatureSummary(tile: agent, words: text, badge: activityBadge)
        actions.orientation = .horizontal
        actions.alignment = .centerY
        actions.spacing = Design.Spacing.hairline
        [openButton, messageButton, archiveButton, releaseButton].forEach(actions.addArrangedSubview)
        // Actions remain discoverable to keyboard and pointer users, including in a narrow pane.
        SettingsRowStructure.holdsItsWidth(actions)
        let footer = SettingsAdaptiveControlRow(labels: eventLabel, control: actions)
        let column = NSStackView(views: [summary, footer])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Design.Spacing.small
        let padded = SettingsRowStructure.padded(column)
        padded.translatesAutoresizingMaskIntoConstraints = false
        addSubview(padded)
        NSLayoutConstraint.activate([
            padded.topAnchor.constraint(equalTo: topAnchor),
            padded.leadingAnchor.constraint(equalTo: leadingAnchor),
            padded.trailingAnchor.constraint(equalTo: trailingAnchor),
            padded.bottomAnchor.constraint(equalTo: bottomAnchor),
            summary.widthAnchor.constraint(equalTo: column.widthAnchor),
            footer.widthAnchor.constraint(equalTo: column.widthAnchor)
        ])

        openButton.onPress = { [weak self] in self?.onOpen?() }
        messageButton.onPress = { [weak self] in self?.onMessage?() }
        archiveButton.onPress = { [weak self] in self?.onArchive?() }
        releaseButton.onPress = { [weak self] in self?.onRelease?() }
    }
}
