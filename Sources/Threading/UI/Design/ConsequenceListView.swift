import AppKit

/// What an action ends beside what it leaves, as two short columns under their headings, so a
/// confirmation names its consequences instead of handing over a paragraph to parse.
///
/// Workroom's **Sign Out** and **Remove…** are why it exists. Both answered in one sentence each,
/// and the difference that mattered — Sign Out keeps the person and is the way to a new
/// invitation, Remove does not — was in the user guide and nowhere on screen (2026-11-24, an
/// owner choosing between the two to get a person's phone back in). The headings carry the
/// status tones, so the column that ends things reads as such before a word of it is read.
@MainActor
final class ConsequenceListView: NSView {
    enum Layout {
        /// The measure a confirmation sheet gives its accessory: inside the alert's text column,
        /// and wide enough for two columns of short phrases.
        static let alertWidth: CGFloat = 400
    }

    struct Column: Equatable {
        enum Tone: Equatable { case ends, stays }
        let tone: Tone
        let title: String
        let lines: [String]
    }

    private(set) var columns: [Column] = []
    private let width: CGFloat

    /// `ends` and `stays` are whole, already localized phrases, one per line.
    convenience init(ends: [String], stays: [String], width: CGFloat = Layout.alertWidth) {
        self.init(columns: [
            Column(tone: .ends, title: L10n.string("What ends"), lines: ends),
            Column(tone: .stays, title: L10n.string("What stays"), lines: stays),
        ], width: width)
    }

    init(columns: [Column], width: CGFloat) {
        self.columns = columns
        self.width = width
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 1))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: width).isActive = true
        setAccessibilityElement(false)
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The ink a column's heading takes: the status tones, resolved from the theme when drawn.
    static func headingColor(for tone: Column.Tone) -> NSColor {
        switch tone {
        case .ends: Design.Status.negative
        case .stays: Design.Status.positive
        }
    }

    private func build() {
        let spacing = Design.Spacing.large
        let columnWidth = max(1, (width - spacing * CGFloat(max(0, columns.count - 1))) / CGFloat(max(1, columns.count)))
        let stacks = columns.map { makeColumn($0, width: columnWidth) }
        let row = NSStackView(views: stacks)
        row.translatesAutoresizingMaskIntoConstraints = false
        row.orientation = .horizontal
        row.alignment = .top
        row.distribution = .fillEqually
        row.spacing = spacing
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        frame.size.height = max(1, fittingSize.height)
    }

    private func makeColumn(_ column: Column, width: CGFloat) -> NSView {
        let heading = NSTextField(labelWithString: column.title)
        heading.applyFont(.caption)
        heading.textColor = Self.headingColor(for: column.tone)
        heading.setAccessibilityRole(.staticText)
        heading.setAccessibilityIdentifier("consequences.\(column.tone).title")

        var views: [NSView] = [heading]
        for (index, text) in column.lines.enumerated() {
            let line = NSTextField(wrappingLabelWithString: text)
            line.applyFont(.subheading)
            line.textColor = Design.Text.secondary
            line.preferredMaxLayoutWidth = width
            line.setAccessibilityIdentifier("consequences.\(column.tone).\(index)")
            views.append(line)
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.Spacing.tight
        stack.setCustomSpacing(Design.Spacing.small, after: heading)
        stack.setAccessibilityElement(true)
        stack.setAccessibilityRole(.group)
        stack.setAccessibilityLabel(column.title)
        return stack
    }
}
