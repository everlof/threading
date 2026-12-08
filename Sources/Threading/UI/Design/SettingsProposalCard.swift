import AppKit

// MARK: - Settings Proposal Card

/// A card for something not made yet — a suggestion the page can make in one press: the same
/// rows and padding as a `SettingsCard`, inside a dashed outline on no fill.
///
/// A suggestion standing in a solid card read as one more thing the person already had. The
/// dashed edge says it is an offer, and it stays quieter than the cards around it: no plate, no
/// glow, and an outline in the quietest ink that still reads, never an accent.
///
/// Drawn in `draw(_:)` from roles, so a theme switch or Increase Contrast redraws it; the corner
/// is the theme's panel corner, and the rows keep clear of it as a card's do.
final class SettingsProposalCard: NSView, ThemedComponent {

    // MARK: - Layout

    enum Layout {
        static let dash: [CGFloat] = [4, 3]
    }

    private var themeRedraw: ThemeRedraw?

    // MARK: - Initialization

    init(rows: [NSView]) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        themeRedraw = ThemeRedraw(self)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        // The same ends a `SettingsCard` keeps, so a proposal beside a card holds its rows at
        // the same distance from its edge, under every corner a theme states.
        let endPadding = Design.Spacing.inset - Design.Spacing.medium
        let ends = [
            stack.topAnchor.constraint(equalTo: topAnchor, constant: endPadding),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -endPadding)
        ]
        NSLayoutConstraint.activate(ends + [
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        holdAtContentInset(ends, less: Design.Spacing.medium)

        for row in rows {
            row.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: stack.trailingAnchor)
            ])
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        let width = Design.Radius.controlBorder
        let rect = bounds.insetBy(dx: width / 2, dy: width / 2)
        let shape = ThemedSurface.Shape(rect: rect, radius: max(0, Design.Radius.panel - width / 2))
        let outline = shape.path
        outline.lineWidth = width
        outline.setLineDash(Layout.dash, count: Layout.dash.count, phase: 0)
        Design.Text.tertiary.setStroke()
        outline.stroke()
    }
}
