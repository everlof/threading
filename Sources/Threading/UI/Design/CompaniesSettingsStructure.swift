import AppKit

// MARK: - Companies Settings Structure

/// The parts of Settings ▸ Companies that are layout: a company card's header with its name
/// editable in place, the fleet table inside a card, the projects row and a suggestion.
///
/// The page's controller keeps the state and the actions; everything here is views and the
/// constraints between them, built from the settings kit (`SettingsRowStructure`,
/// `SettingsAdaptiveControlRow`, `SettingsProposalCard`) and the All Accounts fleet's own table
/// parts, so the page reads as the rest of Settings and its logins as they do everywhere else.
@MainActor
enum CompaniesSettingsStructure {

    // MARK: - The Page

    /// The part of the page that follows the switch, refilled whole on every change. Its
    /// sections stand the page's own distance apart.
    static func contentStack() -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.Spacing.large
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setHuggingPriority(.defaultHigh, for: .vertical)
        return stack
    }

    /// Replaces everything `stack` holds with `views`, each as wide as the stack.
    static func replace(_ views: [NSView], in stack: NSStackView) {
        for old in stack.arrangedSubviews {
            stack.removeArrangedSubview(old)
            old.removeFromSuperview()
        }
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    // MARK: - A Company's Header

    /// A company card's first row: its name, editable where it stands, a refusal line that is
    /// shown only while a name is being refused, a quiet count line, and the company's controls
    /// on the trailing edge.
    ///
    /// **The name is placed by its ink.** At rest the field is only its text
    /// (`ThemedTextField.SurfacePresentation.onInteraction`), so its words have to stand on the
    /// card's label column with every other row's; the field's frame starts as far before the
    /// column as its own text inset, measured from its cell rather than restated here. The plate
    /// it raises under the pointer and while editing reaches into the card's margin by that much,
    /// as an action row's plate does.
    static func header(
        nameField: ThemedTextField,
        count: String?,
        controls: NSView
    ) -> (row: NSView, refusal: NSTextField) {
        nameField.translatesAutoresizingMaskIntoConstraints = false
        nameField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        nameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let refusal = NSTextField(labelWithString: "")
        refusal.applyFont(.subheading)
        refusal.textColor = Design.Status.negative
        refusal.lineBreakMode = .byTruncatingTail
        refusal.isHidden = true
        refusal.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let countLine = NSTextField(labelWithString: count ?? "")
        countLine.applyFont(.subheading)
        countLine.textColor = Design.Text.secondary
        countLine.lineBreakMode = .byTruncatingTail
        countLine.isHidden = (count ?? "").isEmpty
        countLine.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let lines = NSStackView(views: [refusal, countLine])
        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = Design.Spacing.hairline
        lines.translatesAutoresizingMaskIntoConstraints = false

        let offset = textOffset(of: nameField)
        // The compact height the controls beside it stand at, rather than a form field's: at rest
        // the name is a heading, and a full field's air would stand between it and its count line.
        nameField.heightAnchor.constraint(equalToConstant: Design.Size.choiceHeight).isActive = true
        let column = NSView()
        column.translatesAutoresizingMaskIntoConstraints = false
        column.addSubview(nameField)
        column.addSubview(lines)
        column.setContentHuggingPriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            nameField.topAnchor.constraint(equalTo: column.topAnchor),
            nameField.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            nameField.trailingAnchor.constraint(equalTo: column.trailingAnchor),
            lines.topAnchor.constraint(equalTo: nameField.bottomAnchor, constant: Design.Spacing.hairline),
            lines.leadingAnchor.constraint(equalTo: column.leadingAnchor, constant: offset),
            lines.trailingAnchor.constraint(lessThanOrEqualTo: column.trailingAnchor),
            lines.bottomAnchor.constraint(equalTo: column.bottomAnchor)
        ])

        SettingsRowStructure.holdsItsWidth(controls)
        let adaptive = SettingsAdaptiveControlRow(labels: column, control: controls)
        return (rowPadding(adaptive, leadingLess: offset), refusal)
    }

    /// How far a field's words stand inside its frame beyond where a label's stand inside its
    /// own: what the field's frame has to start before the label column by. Both are horizontal
    /// paddings of the cells, which the face does not change.
    static func textOffset(of field: ThemedTextField) -> CGFloat {
        let probe = NSRect(x: 0, y: 0, width: 200, height: Design.Size.fieldHeight)
        let label = NSTextField(labelWithString: field.stringValue)
        let fieldInset = field.cell?.drawingRect(forBounds: probe).minX ?? 0
        let labelInset = label.cell?.drawingRect(forBounds: probe).minX ?? 0
        return max(0, fieldInset - labelInset)
    }

    // MARK: - The Fleet Table

    /// Fleet rows as one row of a card: the line of window names over them, then the rows, each
    /// as wide as the table. Inset so a row's own inset puts its mark and name on the card's label
    /// column, and held clear of a broad corner as a card's rows are.
    ///
    /// `lines` is the stack the rows stand in, whose width is the width the rows are laid out on.
    static func fleetBlock(
        header: AccountUsageFleetHeaderView?,
        lines rows: [NSView]
    ) -> (row: NSView, lines: NSStackView) {
        let lines = NSStackView()
        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = 0
        lines.translatesAutoresizingMaskIntoConstraints = false
        for row in ([header].compactMap { $0 } + rows) {
            AccountUsageFleetTableStructure.append(row, to: lines)
        }
        // The headings' rule is the table's top edge, so the first row starts directly under it.
        if let header { lines.setCustomSpacing(0, after: header) }

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(lines)
        let rowInset = Design.AccountUsageFleet.rowInset
        let sides = [
            lines.leadingAnchor.constraint(
                equalTo: container.leadingAnchor,
                constant: Design.Spacing.inset - rowInset
            ),
            lines.trailingAnchor.constraint(
                equalTo: container.trailingAnchor,
                constant: -(Design.Spacing.inset - rowInset)
            )
        ]
        NSLayoutConstraint.activate(sides + [
            lines.topAnchor.constraint(equalTo: container.topAnchor, constant: Design.Spacing.small),
            lines.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -Design.Spacing.small)
        ])
        container.holdAtContentInset(sides, less: rowInset)
        return (container, lines)
    }

    /// How wide the fleet's rows can be in a card `cardWidth` wide, before a layout pass has
    /// said: the card's content less the table's own inset on each side.
    static func fleetRowWidth(inCardWidth cardWidth: CGFloat) -> CGFloat {
        let inset = Design.Spacing.inset(inside: .panel, from: Design.Spacing.inset)
        return max(0, cardWidth - 2 * (inset - Design.AccountUsageFleet.rowInset))
    }

    // MARK: - Projects

    /// The projects row: its title and "?", the tokens under it — or one quiet line while there
    /// are none — and the pull-down that adds one on the trailing edge.
    static func projectsRow(
        title: String,
        help: HelpTopic,
        tokens: ThemedTokenFlowView?,
        emptyLine: String,
        control: NSView
    ) -> NSView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.applyFont(.body)
        titleLabel.textColor = Design.Text.label
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let titleLine = SettingsRowStructure.titleLine(titleLabel, helpButton: HelpPopoverButton(topic: help))

        let second: NSView = tokens ?? SettingsRowStructure.wrappingSubtitle(emptyLine)
        let labels = NSStackView(views: [titleLine, second])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = tokens == nil ? Design.Spacing.hairline : Design.Spacing.small
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
        labels.translatesAutoresizingMaskIntoConstraints = false
        if let tokens {
            tokens.widthAnchor.constraint(equalTo: labels.widthAnchor).isActive = true
        } else {
            SettingsRowStructure.fill(labels)
        }

        SettingsRowStructure.holdsItsWidth(control)
        let row = SettingsRowStructure.padded(SettingsAdaptiveControlRow(labels: labels, control: control))
        SettingsRowAnchor.tag(row, title: title)
        return row
    }

    // MARK: - A Suggestion

    /// A suggested company, on a proposal's dashed card: what it is, the name it would have, its
    /// logins in a sentence and the one button that makes it.
    static func suggestion(
        caption: String,
        name: String,
        sentence: String,
        action: NSView
    ) -> NSView {
        let kind = SettingsPageStructure.caption(caption)
        let nameLabel = NSTextField(labelWithString: name)
        nameLabel.applyFont(.emphasizedBody)
        nameLabel.textColor = Design.Text.label
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let logins = SettingsRowStructure.wrappingSubtitle(sentence)

        let labels = NSStackView(views: [kind, nameLabel, logins])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = Design.Spacing.hairline
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
        labels.setCustomSpacing(Design.Spacing.tight, after: kind)
        SettingsRowStructure.fill(labels)

        SettingsRowStructure.holdsItsWidth(action)
        let row = SettingsRowStructure.padded(SettingsAdaptiveControlRow(labels: labels, control: action))
        return SettingsProposalCard(rows: [row])
    }

    // MARK: - Private Methods

    /// A card row's padding, as `SettingsRowStructure.padded` gives it, with the leading edge
    /// `leadingLess` short of the card's inset for content placed by its ink.
    private static func rowPadding(_ content: NSView, leadingLess: CGFloat) -> NSView {
        let container = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(content)
        let leading = content.leadingAnchor.constraint(
            equalTo: container.leadingAnchor,
            constant: max(Design.Spacing.hairline, Design.Spacing.inset - leadingLess)
        )
        let trailing = content.trailingAnchor.constraint(
            equalTo: container.trailingAnchor,
            constant: -Design.Spacing.inset
        )
        NSLayoutConstraint.activate([
            leading,
            trailing,
            content.topAnchor.constraint(equalTo: container.topAnchor, constant: Design.Spacing.medium),
            content.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -Design.Spacing.medium),
            container.heightAnchor.constraint(greaterThanOrEqualToConstant: SettingsUIDefaults.rowHeight)
        ])
        container.holdAtContentInset([leading], less: leadingLess)
        container.holdAtContentInset([trailing])
        return container
    }
}
