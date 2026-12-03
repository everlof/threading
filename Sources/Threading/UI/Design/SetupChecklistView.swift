import AppKit

// MARK: - Setup Checklist

/// What one thing needs before it runs on its own, as a short list: each step with its state,
/// one line, and the press that does it where there is one, under a heading whose badge says
/// whether all of it is in place.
///
/// Written for the Keep Running guide, where a pin, a General setting, a surface, a limit policy
/// and a project's accounts each decide whether a chat survives the night, and shaped for any
/// surface that has to say "these things, and this one is missing". The host owns the steps, the
/// words and what a press does; this owns how a step reads:
///
/// - **The state is shape, word and colour at once.** A filled check, an open circle, a crossed
///   circle and a dashed one, each in its status role, and the state word in the row's
///   accessibility value, so no reader depends on the hue.
/// - **One line under each title**, the settings kit's rule (`design-system.md`, "A settings row
///   is one line"); the rest of the explanation is the heading's "?".
/// - **A step's press sits at its trailing edge**, a secondary button that names the act ("Pin",
///   "Turn On"), and nothing confirms it: the label is the whole statement of what happens.
/// - **A captioned group is quieter by placement.** The host puts what is optional under its own
///   caption after the rest, the way Settings sets a card apart.
///
/// Rows are a small fixed set rebuilt wholesale when the host's answer changes, and not at all
/// when it does not, so a press that changes nothing leaves the focus and hover where they were.
final class SetupChecklistView: NSView, ThemedComponent {

    // MARK: - Types

    /// Where one step stands.
    enum State: Equatable {
        case done
        case toDo
        /// Nothing here can fix it.
        case blocked
        /// A recommendation not taken. Drawn quietly; it does not count against the status.
        case optional
    }

    struct Step: Equatable {
        /// The host's name for the step, handed back when its press is used.
        let id: String
        let state: State
        let title: String
        let detail: String
        /// The press that does this step, or nil when nothing here can.
        let actionTitle: String?
    }

    struct Group: Equatable {
        /// A settings caption above the steps; nil for an uncaptioned run.
        let caption: String?
        let steps: [Step]
    }

    struct Status: Equatable {
        let word: String
        let tone: ThemedStatusBadge.Tone
        /// What the state means, in one line under the heading.
        let line: String
    }

    enum Layout {
        /// The mark's column, the width of an icon slot in a tab or a settings row.
        static let markSlot: CGFloat = Design.Size.tabIconSlot
    }

    // MARK: - Properties

    /// Called with a step's `id` when its press is used.
    var onAction: ((String) -> Void)?

    private(set) var status: Status?
    private(set) var groups: [Group] = []

    private let column = NSStackView()
    private let titleLabel: NSTextField
    private let badge = ThemedStatusBadge("", tone: .neutral)
    private let statusLine = SettingsRowStructure.wrappingSubtitle("")
    private let body = NSStackView()
    private var actionStepIDs: [ObjectIdentifier: String] = [:]
    private var actionButtons: [String: ThemedButton] = [:]

    // MARK: - Initialization

    /// - Parameters:
    ///   - width: the whole view's width, insets included. A popover sizes to it.
    ///   - insets: the margin on every side, for a host that is nothing but this list.
    init(title: String, help: HelpTopic? = nil, width: CGFloat, insets: CGFloat = 0) {
        titleLabel = NSTextField(labelWithString: title)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setupViews(help: help, width: width, insets: insets)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Public Methods

    /// Restates the status and every step. Nothing is rebuilt when nothing changed.
    func update(status: Status, groups: [Group]) {
        if status != self.status {
            self.status = status
            badge.text = status.word
            badge.tone = status.tone
            statusLine.stringValue = status.line
        }
        guard groups != self.groups else { return }
        self.groups = groups
        rebuildGroups()
    }

    /// The press a step shows, for a host or test that drives it.
    func actionButton(forStep id: String) -> ThemedButton? {
        actionButtons[id]
    }

    /// The word a state reads as, to VoiceOver and to a test.
    static func stateWord(_ state: State) -> String {
        switch state {
        case .done: return L10n.string("Done")
        case .toDo: return L10n.string("To do")
        case .blocked: return L10n.string("Blocked")
        case .optional: return L10n.string("Optional")
        }
    }

    /// The symbol a state draws, so shape carries what colour does.
    static func symbol(for state: State) -> String {
        switch state {
        case .done: return "checkmark.circle.fill"
        case .toDo: return "circle"
        case .blocked: return "xmark.circle.fill"
        case .optional: return "circle.dashed"
        }
    }

    // MARK: - Private Methods

    private func setupViews(help: HelpTopic?, width: CGFloat, insets: CGFloat) {
        titleLabel.applyFont(.heading)
        titleLabel.textColor = Design.Text.label
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // The "?" stays beside the words and the badge on the trailing edge: gravity areas keep
        // each at its own width, where a filling stack would hand the slack to the title and push
        // the "?" a line's width from what it explains.
        let header = NSStackView()
        header.orientation = .horizontal
        header.alignment = .centerY
        header.distribution = .gravityAreas
        header.spacing = Design.Spacing.medium
        let titleLine = help.map {
            SettingsRowStructure.titleLine(titleLabel, helpButton: HelpPopoverButton(topic: $0))
        } ?? titleLabel
        header.addView(titleLine, in: .leading)
        header.addView(badge, in: .trailing)

        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = Design.Spacing.large

        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Design.Spacing.tight
        column.edgeInsets = NSEdgeInsets(top: insets, left: insets, bottom: insets, right: insets)
        column.translatesAutoresizingMaskIntoConstraints = false
        for view in [header, statusLine, body] as [NSView] {
            column.addArrangedSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        column.setCustomSpacing(Design.Spacing.large, after: statusLine)
        addSubview(column)

        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor),
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthAnchor.constraint(equalToConstant: width),
            header.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -2 * insets),
            statusLine.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -2 * insets),
            body.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -2 * insets)
        ])
    }

    private func rebuildGroups() {
        body.arrangedSubviews.forEach { $0.removeFromSuperview() }
        actionStepIDs.removeAll()
        actionButtons.removeAll()

        for group in groups where !group.steps.isEmpty {
            let rows = NSStackView()
            rows.orientation = .vertical
            rows.alignment = .leading
            rows.spacing = Design.Spacing.inset
            for step in group.steps {
                let row = makeRow(for: step)
                rows.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
            }

            let section = group.caption.map {
                SettingsPageStructure.section(
                    caption: SettingsPageStructure.caption($0),
                    content: rows
                )
            } ?? rows
            body.addArrangedSubview(section)
            section.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
        }
    }

    private func makeRow(for step: Step) -> NSView {
        let mark = GlyphView()
        mark.setSymbol(Self.symbol(for: step.state), slot: Layout.markSlot, role: .toolbar)
        mark.tint = Self.ink(for: step.state)
        NSLayoutConstraint.activate([
            mark.widthAnchor.constraint(equalToConstant: Layout.markSlot),
            mark.heightAnchor.constraint(equalToConstant: Layout.markSlot)
        ])

        let title = NSTextField(labelWithString: step.title)
        title.applyFont(.body)
        title.textColor = Design.Text.label
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let detail = SettingsRowStructure.wrappingSubtitle(step.detail)

        // One element per step: the title, then the state and its line, read together. The two
        // labels inside are its parts, not elements of their own, or VoiceOver reads each twice.
        let words = NSStackView(views: [title, detail])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = Design.Spacing.hairline
        words.setContentHuggingPriority(.defaultLow, for: .horizontal)
        SettingsRowStructure.fill(words)
        title.setAccessibilityElement(false)
        detail.setAccessibilityElement(false)
        words.setAccessibilityElement(true)
        words.setAccessibilityRole(.staticText)
        words.setAccessibilityLabel(step.title)
        words.setAccessibilityValue(L10n.format(
            "%@. %@",
            Self.stateWord(step.state),
            step.detail
        ))
        words.setAccessibilityIdentifier("setup-checklist.step.\(step.id)")

        let line = NSStackView(views: [mark, words])
        line.orientation = .horizontal
        line.alignment = .centerY
        line.distribution = .fill
        line.spacing = Design.Spacing.medium

        if let actionTitle = step.actionTitle {
            let button = ThemedButton(
                title: actionTitle,
                target: self,
                action: #selector(actionPressed(_:))
            )
            button.translatesAutoresizingMaskIntoConstraints = false
            // The press names the act; the step it belongs to is what VoiceOver adds after it.
            button.setAccessibilityHelp(step.title)
            button.setAccessibilityIdentifier("setup-checklist.action.\(step.id)")
            SettingsRowStructure.holdsItsWidth(button)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            actionStepIDs[ObjectIdentifier(button)] = step.id
            actionButtons[step.id] = button
            line.addArrangedSubview(button)
        }
        return line
    }

    @objc private func actionPressed(_ sender: ThemedButton) {
        guard let stepID = actionStepIDs[ObjectIdentifier(sender)] else { return }
        onAction?(stepID)
    }

    private static func ink(for state: State) -> NSColor {
        switch state {
        case .done: return Design.Status.positive
        case .toDo: return Design.Status.warning
        case .blocked: return Design.Status.negative
        case .optional: return Design.Text.tertiary
        }
    }
}

// MARK: - Defaults

enum SetupChecklistDefaults {
    /// A checklist that is a whole popover takes the Default Accounts editor's measure and
    /// margin, so the popovers a project row and a chat row open read as one family.
    static let popoverWidth: CGFloat = 460
    static let popoverInsets: CGFloat = Design.Spacing.large
}
