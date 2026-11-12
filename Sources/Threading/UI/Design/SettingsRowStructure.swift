import AppKit

/// The ordinary Settings row on both desktop hosts. The caller supplies state and actions;
/// this component owns the label column, adaptive control placement, and card insets.
@MainActor
enum SettingsRowStructure {
    /// - Parameter lines: wrapping lines after the subtitle that the caller keeps and writes into.
    static func make(title: String, subtitle: String?, lines: [NSTextField] = [],
                     control: NSView?, helpButton: NSView? = nil) -> NSView {
        if let control, control.accessibilityLabel()?.isEmpty != false {
            control.setAccessibilityLabel(title)
        }
        let name = NSTextField(labelWithString: title)
        name.applyFont(.body)
        name.textColor = Design.Text.label
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        name.lineBreakMode = .byTruncatingTail

        var labels: [NSView] = [helpButton.map { titleLine(name, helpButton: $0) } ?? name]
        if let subtitle { labels.append(wrappingSubtitle(subtitle)) }
        return assemble(labels + lines, control: control)
    }

    /// The same row without a card row's insets, for a row standing in a column that already has
    /// them — a feature's detail. The control keeps the trailing edge, and moves under the words
    /// in a pane too narrow for both, as on every other row.
    static func nested(title: String, subtitle: String?, helpButton: NSView? = nil,
                       control: NSView?) -> NSView {
        if let control, control.accessibilityLabel()?.isEmpty != false {
            control.setAccessibilityLabel(title)
        }
        let name = NSTextField(labelWithString: title)
        name.applyFont(.body)
        name.textColor = Design.Text.label
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        name.lineBreakMode = .byTruncatingTail

        var labelViews: [NSView] = [helpButton.map { titleLine(name, helpButton: $0) } ?? name]
        if let subtitle { labelViews.append(wrappingSubtitle(subtitle)) }
        let labels = NSStackView(views: labelViews)
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = Design.Spacing.hairline
        fill(labels)
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
        guard let control else { return labels }
        holdsItsWidth(control)
        return SettingsAdaptiveControlRow(labels: labels, control: control)
    }

    static func titleLine(_ title: NSView, helpButton: NSView) -> NSView {
        let line = NSStackView(views: [title, helpButton])
        line.orientation = .horizontal
        line.alignment = .centerY
        line.distribution = .fill
        let inset = (helpButton as? OpticalInsetProviding)?.opticalHorizontalInset ?? 0
        line.spacing = max(0, Design.Spacing.small - inset)
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return line
    }

    static func assemble(_ labelViews: [NSView], highlighted: [NSView] = [],
                         control: NSView?) -> NSView {
        let labels = NSStackView(views: labelViews)
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = Design.Spacing.hairline
        fill(labels)
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for view in highlighted {
            view.trailingAnchor.constraint(lessThanOrEqualTo: labels.trailingAnchor).isActive = true
        }

        guard let control else {
            let row = NSStackView(views: [labels])
            row.orientation = .horizontal
            row.distribution = .fill
            return padded(row)
        }
        holdsItsWidth(control)
        return padded(SettingsAdaptiveControlRow(labels: labels, control: control))
    }

    static func wrappingSubtitle(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.applyFont(.subheading)
        label.textColor = Design.Text.secondary
        label.setContentHuggingPriority(.init(1), for: .horizontal)
        // Wrapping copy takes the column it is given. Its previous measured width must not
        // outrank a split item's divider position on the next layout.
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    static func fill(_ labels: NSStackView) {
        for view in labels.arrangedSubviews {
            guard let field = view as? NSTextField, field.cell?.wraps == true else { continue }
            let pin = field.widthAnchor.constraint(equalTo: labels.widthAnchor)
            pin.priority = NSLayoutConstraint.Priority(
                NSLayoutConstraint.Priority.defaultLow.rawValue + 1
            )
            let floor = field.widthAnchor.constraint(
                greaterThanOrEqualToConstant: SettingsAdaptiveControlMetrics.minimumTextWidth
            )
            // Let the pane become narrow enough for the adaptive row/summary to stack. A
            // floor above the split item's holding priority prevents that first layout from
            // ever seeing the narrower width and permanently holds the badge beside the text.
            floor.priority = NSLayoutConstraint.Priority(
                NSLayoutConstraint.Priority.defaultLow.rawValue + 2
            )
            NSLayoutConstraint.activate([pin, floor])
        }
    }

    static func holdsItsWidth(_ control: NSView) {
        control.setContentHuggingPriority(.required, for: .horizontal)
        (control as? NSStackView)?.setHuggingPriority(.required, for: .horizontal)
    }

    static func padded(_ content: NSView) -> NSView {
        let container = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(content)
        let sideMargins = [
            content.leadingAnchor.constraint(equalTo: container.leadingAnchor,
                                             constant: Design.Spacing.inset),
            content.trailingAnchor.constraint(equalTo: container.trailingAnchor,
                                              constant: -Design.Spacing.inset)
        ]
        NSLayoutConstraint.activate(sideMargins + [
            content.topAnchor.constraint(equalTo: container.topAnchor,
                                           constant: Design.Spacing.medium),
            content.bottomAnchor.constraint(equalTo: container.bottomAnchor,
                                              constant: -Design.Spacing.medium),
            container.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
        container.holdAtContentInset(sideMargins)
        return container
    }

    /// A column of detail that starts `leading` points in — under a feature row's title rather
    /// than its tile — every view as wide as the column.
    static func indentedColumn(_ views: [NSView], leading: CGFloat) -> NSView {
        let column = NSStackView(views: views)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Design.Spacing.medium
        column.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.addSubview(column)
        NSLayoutConstraint.activate(views.map { $0.widthAnchor.constraint(equalTo: column.widthAnchor) } + [
            column.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: leading),
            column.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -Design.Spacing.inset),
            column.topAnchor.constraint(equalTo: container.topAnchor, constant: Design.Spacing.tight),
            column.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -Design.Spacing.medium)
        ])
        return container
    }

    /// A control that is the whole row — an action row's button — placed by its ink, so its words
    /// start on the card's inset like every row title above it.
    static func spanningControl(_ control: NSView & OpticalInsetProviding) -> NSView {
        control.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.addSubview(control)
        let edge = Design.Spacing.inset - control.opticalHorizontalInset
        NSLayoutConstraint.activate([
            control.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: edge),
            control.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -edge),
            control.topAnchor.constraint(equalTo: container.topAnchor, constant: Design.Spacing.tight),
            control.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -Design.Spacing.tight)
        ])
        return container
    }
}
