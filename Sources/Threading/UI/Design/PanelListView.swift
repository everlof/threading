import AppKit

/// The display panel's list vocabulary: a scrolling stack of full-width rows under quiet
/// section headings, with notes for what a section has to say when it has no rows to say it
/// with.
///
/// Extracted because the Info and Sharing panes had each built it by hand — same scroll, same
/// clip, same width constraint — with the insets silently different, which is how one pane's
/// headings stopped lining up with anything above them. Geometry a second pane can repeat is a
/// component's to own, so it is stated once here: content ink sits at `Spacing.inset`, on the
/// same column as the pane's own header block.
///
/// A heading never carries the count of the rows under it. The rows themselves make the count
/// apparent; the number was another visual token that helped no decision (decided in the
/// Sharing pane first, and the vocabulary keeps panes from re-deciding it apart).
final class PanelListView: NSView {

    // MARK: - Properties

    private let stack = NSStackView()
    private let scrollView = ThemedScrollView()

    /// The arranged content in order, for tests that assert what a rebuild produced.
    var rows: [NSView] { stack.arrangedSubviews }

    // MARK: - Initialization

    /// `rowSpacing` is the one density decision a pane keeps: a reference list of readings sits
    /// tighter than a list of people.
    init(rowSpacing: CGFloat) {
        super.init(frame: .zero)

        translatesAutoresizingMaskIntoConstraints = false

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = rowSpacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.edgeInsets = NSEdgeInsets(
            top: Design.Spacing.small,
            left: Design.Spacing.inset,
            bottom: Design.Spacing.inset,
            right: Design.Spacing.inset
        )

        let clipView = FlippedClipView()
        clipView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.contentView = clipView
        scrollView.documentView = stack
        scrollView.hasVerticalScroller = true
        // A legacy scroller — a mouse attached, or "Always show scroll bars" — otherwise stays
        // up with nothing to scroll: a full-height empty trough beside a list of two lines.
        // The stack's width follows the scroll view rather than the clip, so the scroller
        // coming and going cannot re-wrap the rows and flip itself back.
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        addSubview(scrollView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.widthAnchor.constraint(equalTo: scrollView.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Public Methods

    /// Back to the first row. A host that replaces the whole list with a different page — a
    /// list with one of its items, or the way back — starts the reader at the top of it rather
    /// than at the offset the previous page was scrolled to.
    func scrollToTop() {
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    func clear() {
        stack.arrangedSubviews.forEach {
            stack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
    }

    /// A heading over the rows that follow, in Settings' own caption — uppercase, the caption
    /// face, tertiary ink — so a group reads the same in a side panel as on a settings page. It
    /// was sentence case in the quaternary ink, the faintest text in the panel, and every row
    /// under it was louder than the word naming the group: the hierarchy read upside down.
    ///
    /// `aside` is one quiet fact about the whole group on the heading's own line — "updated just
    /// now" — rather than a footnote under it. Never a count: the rows make the count apparent.
    /// A second section takes a group's breath above it, so the break is felt before it is read.
    ///
    /// The gaps are Settings' too, whatever row spacing the pane chose: a section's breath above
    /// the heading, and a caption's step between the heading and what it names.
    @discardableResult
    func addSection(_ title: String, aside: String? = nil) -> SectionHeading {
        if !stack.arrangedSubviews.isEmpty {
            let spacer = NSView()
            spacer.translatesAutoresizingMaskIntoConstraints = false
            // The stack's own spacing stands on both sides of the spacer; the breath is the total.
            spacer.heightAnchor.constraint(
                equalToConstant: max(0, PanelListDefaults.sectionBreath - 2 * stack.spacing)
            ).isActive = true
            addRow(spacer)
        }
        let heading = SectionHeading(title: title, aside: aside)
        addRow(heading)
        stack.setCustomSpacing(max(stack.spacing, PanelListDefaults.captionGap), after: heading)
        return heading
    }

    /// Rows grouped the way Settings groups them: one `SettingsCard`, so a section reads as one
    /// thing however long the panel gets. `divided` draws the card's hairlines between rows — a
    /// list of settings; a table of readings leaves them out, its columns already align it.
    @discardableResult
    func addCard(_ rows: [NSView], divided: Bool = true) -> SettingsCard? {
        guard !rows.isEmpty else { return nil }
        let card = SettingsCard(rows: rows, divided: divided)
        addRow(card)
        return card
    }

    /// What a section says when it has no rows: wrapped, quiet, on the content ink column.
    @discardableResult
    func addNote(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.applyFont(.subheading)
        label.textColor = Design.Text.tertiary
        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        addRow(label)
        return label
    }

    /// Provenance under a section's rows — where a reading came from and how fresh it is. A
    /// note speaks *for* a section that has nothing else to say; a footnote speaks *about* rows
    /// that are already there, so it is set a step quieter, in the detail face, and stands on
    /// the same column.
    @discardableResult
    func addFootnote(_ text: String) -> NSTextField {
        // Under a card it stands a caption's step below the card's edge, not on it.
        if let card = stack.arrangedSubviews.last as? SettingsCard {
            stack.setCustomSpacing(max(stack.spacing, PanelListDefaults.captionGap), after: card)
        }
        let label = NSTextField(labelWithString: text)
        label.applyFont(.detail())
        label.textColor = Design.Text.tertiary
        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        addRow(label)
        return label
    }

    /// Any full-width content: a row view, a control strip, a spacer.
    func addRow(_ view: NSView) {
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(
            equalTo: stack.widthAnchor,
            constant: -(stack.edgeInsets.left + stack.edgeInsets.right)
        ).isActive = true
    }
}

// MARK: - Parts

/// The pieces a panel section is built from. Nested because they mean nothing outside a
/// panel list: a host adds a heading through `addSection`, and builds the rest into the
/// rows it hands `addCard`. The list's gallery story shows them together.
extension PanelListView {

    // MARK: - Panel Section Heading

    /// A section's caption and its optional aside on one baseline: the caption leading in Settings'
    /// face, the aside trailing in the detail face.
    final class SectionHeading: NSView {

        let titleLabel: NSTextField
        let asideLabel: NSTextField?
        private let title: String

        /// A heading built with an aside keeps one, so a host can say how fresh its readings are
        /// on every poll without rebuilding the section.
        init(title: String, aside: String?) {
            self.title = title
            titleLabel = SettingsPageStructure.caption(title)
            asideLabel = aside.map { text in
                let label = NSTextField(labelWithString: text)
                label.applyFont(.detail())
                label.textColor = Design.Text.tertiary
                label.alignment = .right
                label.lineBreakMode = .byTruncatingTail
                return label
            }
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false

            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            titleLabel.lineBreakMode = .byTruncatingTail
            addSubview(titleLabel)
            var constraints = [
                titleLabel.topAnchor.constraint(equalTo: topAnchor),
                titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor),
                titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor)
            ]
            if let asideLabel {
                asideLabel.translatesAutoresizingMaskIntoConstraints = false
                asideLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                addSubview(asideLabel)
                constraints += [
                    asideLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),
                    asideLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
                    asideLabel.leadingAnchor.constraint(
                        greaterThanOrEqualTo: titleLabel.trailingAnchor,
                        constant: Design.Spacing.small
                    )
                ]
            } else {
                constraints.append(titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor))
            }
            NSLayoutConstraint.activate(constraints)

            setAccessibilityElement(true)
            setAccessibilityRole(.staticText)
            titleLabel.setAccessibilityElement(false)
            asideLabel?.setAccessibilityElement(false)
            updateAccessibilityLabel()
        }

        func setAside(_ text: String) {
            guard let asideLabel, asideLabel.stringValue != text else { return }
            asideLabel.stringValue = text
            updateAccessibilityLabel()
        }

        private func updateAccessibilityLabel() {
            let aside = asideLabel?.stringValue ?? ""
            setAccessibilityLabel(aside.isEmpty ? title : title + ", " + aside)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
    }

    // MARK: - Subheading

    /// A group inside a section — "Token breakdown", "Agent" — in the detail face and tertiary ink,
    /// subordinate to the section's caption by size and placed on the column of the rows it heads.
    final class Subheading: NSView {

        let label: NSTextField

        /// `leadingInset` is the column of the rows below; `breathes` adds a step of air above a
        /// second group, so the division is felt before it is read.
        init(_ text: String, leadingInset: CGFloat, breathes: Bool = false) {
            label = NSTextField(labelWithString: text)
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            label.applyFont(.detail())
            label.textColor = Design.Text.tertiary
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: leadingInset),
                label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -leadingInset),
                label.topAnchor.constraint(
                    equalTo: topAnchor,
                    constant: breathes ? Design.Spacing.small : Design.Spacing.tight
                ),
                label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Design.Spacing.hairline)
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
    }

    // MARK: - Panel Card Note

    /// A sentence inside a card, on the card's text column.
    ///
    /// Two kinds: a note about the row above it — "Applies the next time this chat starts." — in the
    /// detail face, which continues that row and so takes no divider; and what a card says when it
    /// has no rows — "Nothing listening." — padded like a row of its own, so an empty section still
    /// reads as the same card a full one is.
    final class CardNote: NSView, SettingsCardContinuation {

        let label: NSTextField
        let continuesRowAbove: Bool

        init(_ text: String, continuesRowAbove: Bool = true) {
            self.continuesRowAbove = continuesRowAbove
            label = NSTextField(wrappingLabelWithString: text)
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            label.applyFont(continuesRowAbove ? .detail() : .subheading)
            label.textColor = Design.Text.tertiary
            label.translatesAutoresizingMaskIntoConstraints = false
            label.setContentCompressionResistancePriority(Design.Priority.belowFittingSize, for: .horizontal)
            addSubview(label)
            let padding = continuesRowAbove ? 0 : PanelListDefaults.cardRowPadding
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Design.Spacing.inset),
                label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Design.Spacing.inset),
                label.topAnchor.constraint(equalTo: topAnchor, constant: padding),
                label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Design.Spacing.small)
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
    }

    // MARK: - Panel Column Header

    /// The names of a card's value columns — "TOKENS  COST" — in Settings' caption, each over the
    /// column it names: the same widths and trailing inset the rows' values are drawn with.
    final class ColumnHeader: NSView {

        let columns = CompoundValueLabel()

        /// `trailingInset` is where the rows' values end, so each title stands over its column.
        init(titles: [String], columnWidths: [CGFloat], trailingInset: CGFloat) {
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            columns.face = .caption
            columns.segments = titles
            columns.columnWidths = columnWidths
            columns.alignment = .right
            columns.isAccessibilityExposed = false
            addSubview(columns)
            NSLayoutConstraint.activate([
                columns.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -trailingInset),
                columns.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: trailingInset),
                columns.topAnchor.constraint(equalTo: topAnchor, constant: Design.Spacing.small),
                columns.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Design.Spacing.hairline)
            ])
            // The header names columns a person reads row by row; VoiceOver hears each value with
            // its row instead, so the header stays out of the way.
            setAccessibilityElement(false)
        }

        /// The table's columns after a reading widened one, so the titles move with their values.
        func setColumnWidths(_ widths: [CGFloat]) {
            columns.columnWidths = widths
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
    }
}

// MARK: - Defaults

enum PanelListDefaults {
    /// The breath above a section's heading: a group's gap, larger than any row gap, so the
    /// break between two cards is felt before the next caption is read.
    static let sectionBreath = Design.Spacing.large
    /// Between a caption and the card it names, and between a card and its footnote: Settings'
    /// own step.
    static let captionGap = Design.Spacing.small
    /// The air above and below a card row's text: half a Settings row's, because a panel's
    /// readings are a reference list rather than a form.
    static let cardRowPadding = Design.Spacing.small
}
