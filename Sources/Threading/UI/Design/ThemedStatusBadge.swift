import AppKit

// MARK: - Themed Status Badge

/// A state in one or two words — **Reachable**, **Off**, **Linked to your account** — set on a
/// quiet plate of its own tone, with a dot that carries the tone for anyone who does not read
/// colour.
///
/// It replaces the four mark vocabularies a settings page had grown for the same question (a
/// green dot, a check, a dash, a bell) and the sentences that said a state and a fact at once
/// ("Ready · no account required"). A state is this badge; a fact beside it is a fact row; the
/// two are never one label (`docs/architecture/design-system.md`, "One fact per label").
///
/// The plate and the word are drawn in one pass so a theme switch, an appearance flip or Increase
/// Contrast repaints both together; nothing is cached as a layer colour.
final class ThemedStatusBadge: NSView, ThemedComponent {

    /// What the state means. Colour follows meaning, never the other way round.
    enum Tone: Equatable {
        /// Working as asked: reachable, linked, on.
        case positive
        /// Needs the person: a way in that cannot be reached, a step left to do.
        case caution
        /// Neither good nor bad: off, not set up, not linked.
        case neutral
        /// Broken or refused.
        case negative
    }

    // MARK: - Properties

    var text: String {
        didSet {
            guard text != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
            NSAccessibility.post(element: self, notification: .valueChanged)
        }
    }

    var tone: Tone {
        didSet {
            guard tone != oldValue else { return }
            needsDisplay = true
        }
    }

    private var themeRedraw: ThemeRedraw?

    enum Layout {
        static let height: CGFloat = 20
        static let horizontalPadding: CGFloat = Design.Spacing.medium
        static let dotDiameter: CGFloat = 6
        static let dotGap: CGFloat = Design.Spacing.tight
    }

    // MARK: - Initialization

    init(_ text: String, tone: Tone) {
        self.text = text
        self.tone = tone
        super.init(frame: .zero)
        themeRedraw = ThemeRedraw(self)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Public Methods

    override var intrinsicContentSize: NSSize {
        let word = (text as NSString).size(withAttributes: attributes(ink: Design.Text.label))
        return NSSize(
            width: ceil(Layout.horizontalPadding * 2 + Layout.dotDiameter + Layout.dotGap + word.width),
            height: Layout.height
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !text.isEmpty else { return }
        let ink = toneInk
        let plateRect = NSRect(x: 0, y: (bounds.height - Layout.height) / 2,
                               width: bounds.width, height: Layout.height)
        // A pill unless the theme squares its pills, as it squares its cards.
        let radius = Design.Radius.pill(height: Layout.height)
        Design.Status.badgeWash(ink).setFill()
        NSBezierPath(roundedRect: plateRect, xRadius: radius, yRadius: radius).fill()

        let dot = NSRect(x: plateRect.minX + Layout.horizontalPadding,
                         y: plateRect.midY - Layout.dotDiameter / 2,
                         width: Layout.dotDiameter, height: Layout.dotDiameter)
        ink.setFill()
        NSBezierPath(ovalIn: dot).fill()

        let attributes = attributes(ink: ink)
        let word = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(
            at: NSPoint(x: dot.maxX + Layout.dotGap, y: plateRect.midY - word.height / 2),
            withAttributes: attributes
        )
    }

    /// The word is the value; the tone is said in words by the word itself, never by colour
    /// alone, so VoiceOver reads exactly what is printed.
    override func accessibilityValue() -> Any? { text }

    // MARK: - Private Methods

    private var toneInk: NSColor {
        switch tone {
        case .positive: Design.Status.positive
        case .caution: Design.Status.warning
        case .neutral: Design.Text.secondary
        case .negative: Design.Status.negative
        }
    }

    private func attributes(ink: NSColor) -> [NSAttributedString.Key: Any] {
        [.font: Design.Typography.caption(), .foregroundColor: ink]
    }
}
