import AppKit

/// The header of a collapsible run of rows: a full-width control that shows and hides the
/// detail beneath it.
///
/// Exists because the settings pages had grown into walls. Tools listed every MCP tool of every
/// group and Extensions every manifest field of every package, so the decision-level control sat
/// somewhere inside the inventory documenting it. This row carries the decision — the caller
/// places its own control *beside* this view, never inside it — and the inventory folds away
/// until asked for. Storage's fold row was the hand-rolled first draft of the shape: a plain
/// view with a click gesture, which no keyboard and no assistive technology could operate.
///
/// The chevron leads, outline-style, so the state is readable at the row's start where the eye
/// begins, and every header's title starts on the same line whether or not its card is open. In a
/// conversation it follows the words instead: the row stands on the same edge as the sentences
/// around it, and a leading chevron would give that column a second edge one glyph inboard.
///
/// The caller's interactive accessory stays a **sibling** on purpose: this control is one
/// accessibility element (the labels inside it are content, not children VoiceOver should walk),
/// and a toggle nested inside it would disappear from the accessibility tree entirely.
final class ThemedDisclosureRow: ThemedControl, OpticalInsetProviding {

    enum Density {
        /// A section decision in a settings-style inventory.
        case standard
        /// An inline structural heading, such as one hunk inside a source diff.
        case compact
        /// Work inside a conversation; quiet at rest, with a full keyboard target.
        case conversation

        var minimumHeight: CGFloat {
            switch self {
            case .standard: 44
            case .compact: 27
            case .conversation: Design.Size.choiceHeight
            }
        }

        var edgeInset: CGFloat {
            switch self {
            case .standard: Design.Spacing.inset
            case .compact, .conversation: Design.Spacing.small
            }
        }

        var verticalInset: CGFloat {
            switch self {
            case .standard: Design.Spacing.medium
            case .compact, .conversation: Design.Spacing.tight
            }
        }

        /// A standard row rests on bare card ground, while a compact source heading already
        /// sits on its own filled band. The latter must climb to the next surface step or its
        /// hover is the same colour as what it covers.
        @MainActor var hoverFill: NSColor {
            switch self {
            case .standard: Design.Surface.controlResting
            case .compact: Design.Surface.controlHover
            case .conversation: Design.Chat.toolRowActive
            }
        }
    }

    // MARK: - Properties

    /// Whether the detail below this header is currently shown. Setting it moves the chevron
    /// and the reported accessibility value; it does not fire `onToggle`, so an owner can set
    /// the initial state without re-entrancy.
    var isExpanded: Bool {
        didSet {
            guard isExpanded != oldValue else { return }
            updateChevron(animated: true)
            needsDisplay = true
        }
    }

    /// Called with the new state after a click, Space/Return, or an accessibility press.
    var onToggle: ((Bool) -> Void)?

    /// A short state read after the title — the badge a feature row shows. Asked each time the
    /// label is read, so a state that changes after the row was built is never read stale; the
    /// row is one accessibility element, so the badge inside its content is not walked on its own.
    var accessibilityStatus: (() -> String?)?

    private let density: Density
    private let isCollapsible: Bool
    private let chevron = GlyphView()
    private var isPressed = false {
        didSet { needsDisplay = true }
    }

    // MARK: - Initialization

    init(
        content: NSView,
        isExpanded: Bool = false,
        isCollapsible: Bool = true,
        density: Density = .standard
    ) {
        self.isExpanded = isExpanded
        self.isCollapsible = isCollapsible
        self.density = density
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        chevron.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(chevron)
        addSubview(content)

        let chevronFollows = density == .conversation
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: density.minimumHeight),

            chevron.widthAnchor.constraint(equalToConstant: Layout.chevronSlot),
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor),

            content.topAnchor.constraint(equalTo: topAnchor, constant: density.verticalInset),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -density.verticalInset)
        ] + (chevronFollows ? [
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: density.edgeInset),
            chevron.leadingAnchor.constraint(equalTo: content.trailingAnchor),
            chevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Design.Spacing.tight)
        ] : [
            chevron.leadingAnchor.constraint(equalTo: leadingAnchor, constant: density.edgeInset),
            content.leadingAnchor.constraint(
                equalTo: chevron.trailingAnchor,
                constant: Design.Spacing.small
            ),
            content.trailingAnchor.constraint(
                equalTo: trailingAnchor,
                constant: -density.edgeInset
            )
        ]))

        updateChevron()
        chevron.isHidden = !isCollapsible
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - OpticalInsetProviding

    /// Where a conversation row's words begin inside its frame. Under any other density the first
    /// thing on the edge is a chevron slot, which is its own ink question and no caller asks it.
    var opticalHorizontalInset: CGFloat { density.edgeInset }

    func opticalVerticalInset(forFrameHeight frameHeight: CGFloat) -> CGFloat {
        density.verticalInset
    }

    // MARK: - Interaction

    /// The one semantic operation, shared by pointer, keyboard and accessibility.
    override func performPrimaryAction() -> Bool {
        guard isEnabled, isCollapsible else { return false }
        isExpanded.toggle()
        onToggle?(isExpanded)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, isCollapsible else { return }
        isPressed = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled, isCollapsible else { return }
        isPressed = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        if inside, isEnabled, isCollapsible {
            _ = performPrimaryAction()
        }
    }

    /// A pointing hand, so the row reads as clickable before it is clicked.
    /// The whole row is the press, and it is set in text — so the hand. See `PointerClaiming`.
    override var restingPointer: NSCursor? { isCollapsible ? .pointingHand : .arrow }

    override var acceptsFirstResponder: Bool {
        isCollapsible && super.acceptsFirstResponder
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        // Re-tinted at draw time, the same way `ThemedIconButton` keeps its glyph, so a live
        // theme switch reaches the chevron without anything being recorded on it.
        chevron.tint = Design.Text.tertiary

        if case .conversation = density, isExpanded || isHovered || isPressed {
            ThemedSurface.draw(bounds, fill: Design.Chat.toolRowActive, radius: Design.Radius.control)
        } else if isCollapsible, isPressed {
            ThemedSurface.draw(bounds, fill: Design.Surface.controlHover, radius: 0)
        } else if isCollapsible, isHovered {
            ThemedSurface.draw(bounds, fill: density.hoverFill, radius: 0)
        }

        // The row is a rectangle spanning its card, so the ring restates that silhouette; the
        // card's own layer corner clips the ring where the first and last rows meet it.
        let radius = density == .conversation ? Design.Radius.control : 0
        drawKeyboardFocus(around: ThemedSurface.Shape(rect: bounds, radius: radius))
    }

    private func updateChevron(animated: Bool = false) {
        chevron.setSymbol(
            isExpanded ? "chevron.down" : "chevron.right",
            slot: Layout.chevronSlot,
            role: .chevron,
            weight: .semibold
        )
        // A local transition only: expanding work never animates the height of the transcript
        // or shifts the reader through intermediate row geometry. Reduce Motion is immediate.
        if density == .conversation, animated, window != nil, !Design.Motion.reducesMotion {
            chevron.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Design.Motion.quick
                chevron.animator().alphaValue = 1
            }
        } else {
            chevron.alphaValue = 1
        }
    }

    // MARK: - Accessibility

    override func accessibilityRole() -> NSAccessibility.Role? {
        isCollapsible ? .disclosureTriangle : .group
    }

    override func accessibilityValue() -> Any? { isCollapsible ? isExpanded : nil }

    override func accessibilityLabel() -> String? {
        let title = super.accessibilityLabel()
        guard let status = accessibilityStatus?(), !status.isEmpty else { return title }
        return title.map { "\($0), \(status)" } ?? status
    }

    override func accessibilityPerformPress() -> Bool {
        isCollapsible && performPrimaryAction()
    }

    /// Where a standard row's content begins, measured from the row's leading edge: past the edge
    /// inset and the chevron's slot. Detail that folds out beneath a header lines up on this, so it
    /// reads as the header's own rather than as the next row.
    static var standardContentInset: CGFloat {
        Density.standard.edgeInset + Layout.chevronSlot + Design.Spacing.small
    }

    // MARK: - Layout Constants

    private enum Layout {
        /// A fixed slot rather than the chevron's own width, so every header's title starts on
        /// one line whichever way its chevron points.
        static let chevronSlot: CGFloat = 16

    }
}
