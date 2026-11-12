import AppKit

// MARK: - Themed Icon Tile

/// The mark a settings row leads with: a symbol in the accent on a small plate of the muted
/// accent, so a list of features scans by shape before it is read.
///
/// Decoration, not a control: it takes no pointer and is hidden from accessibility, because the
/// row's title already says what the symbol shows. The plate and the glyph's tint are resolved at
/// draw time, so a theme switch or an appearance flip repaints both without anything recorded.
final class ThemedIconTile: NSView, ThemedComponent {

    enum Layout {
        static let side: CGFloat = 26
        static let glyphSlot: CGFloat = 15
    }

    private let glyph = GlyphView()
    private var themeRedraw: ThemeRedraw?

    // MARK: - Initialization

    convenience init(symbol: String) {
        self.init(image: nil)
        setSymbol(symbol)
    }

    /// A mark that is already artwork — an agent's own icon. A template image takes the accent
    /// like a symbol does; a coloured one keeps its colours.
    init(image: NSImage?) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        themeRedraw = ThemeRedraw(self)
        glyph.translatesAutoresizingMaskIntoConstraints = false
        glyph.image = image
        addSubview(glyph)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Layout.side),
            heightAnchor.constraint(equalToConstant: Layout.side),
            glyph.centerXAnchor.constraint(equalTo: centerXAnchor),
            glyph.centerYAnchor.constraint(equalTo: centerYAnchor),
            glyph.widthAnchor.constraint(equalToConstant: Layout.glyphSlot),
            glyph.heightAnchor.constraint(equalToConstant: Layout.glyphSlot)
        ])
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Public Methods

    func setImage(_ image: NSImage?) {
        glyph.clearSymbol()
        glyph.image = image
    }

    func setSymbol(_ symbol: String) {
        glyph.setSymbol(symbol, slot: Layout.glyphSlot, role: .toolbar, weight: .semibold)
    }

    override func draw(_ dirtyRect: NSRect) {
        glyph.tint = Design.Surface.accent
        ThemedSurface.draw(bounds, fill: Design.Surface.accentMuted, radius: Design.Radius.control)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
