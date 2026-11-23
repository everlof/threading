import AppKit

/// A short compound reading — `12% · 248 MB` — that would rather say **fewer** of its parts
/// than say one of them half.
///
/// `UsageReadingLabel` learned the rule first: a tail-truncated reading is not a shorter
/// reading, it is a number whose units went missing. That label is welded to
/// `AccountUsage.Reading` and shares its composition with the toolbar pill, so this is the same
/// policy for plain segments: given room for some it states them complete, from the head; given
/// room for none it draws nothing. The full line stays on the accessibility value and on
/// whatever tooltip the host set.
///
/// The intrinsic width is always the **whole** line, which keeps the choice stable — a dropped
/// segment comes back when the row widens. One face per reading, because a compound reading is
/// one quiet fact. The one exception is the table face, where each segment is a cell of its own:
/// there a figure's unit steps back so the column reads as numbers (`Face.numericBody`).
final class CompoundValueLabel: NSView {

    // MARK: - Types

    /// The face a whole reading is set in.
    ///
    /// A process reading (`12% · 248 MB`) is code-shaped and sits quietly in the compact code
    /// face at the tertiary tier. A receipt (`3.0M tokens · $2.99 est.`) is a number in prose —
    /// on a receipt the number *is* the content, not a fact beside it — so it takes fixed-width
    /// digits at the secondary tier, the same digits the Activity card's counts use.
    enum Face {
        case code
        case numeric
        /// A table cell in a card: the body size in fixed-width digits and the label ink, because
        /// the figure is what the row is read for — at the secondary tier it was the faintest
        /// thing on a row whose whole point it was. A figure's unit, the word after its number
        /// ("MB", "hour", "est."), takes the secondary ink, so the column reads as numbers.
        case numericBody
        /// A column header over a table — Settings' caption, uppercase and tertiary.
        case caption
    }

    // MARK: - Properties

    private var themeRedraw: ThemeRedraw?

    /// The parts to state, in print order. Dropped only whole, from the tail.
    var segments: [String] = [] {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    var face: Face = .code {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    /// Where the drawn line sits when the view is wider than it — a trailing value hangs from
    /// its right edge.
    var alignment: NSTextAlignment = .left {
        didSet { needsDisplay = true }
    }

    /// Draws segment *n* right-aligned in column *n*, the columns packed against the trailing
    /// edge with a gap between them — so one kind of reading lines up down a card instead of
    /// being joined to the next with "·". An empty segment leaves its cell blank: a row with only
    /// a cost keeps it under the cost column. Nil draws the joined line.
    ///
    /// The widths come from the host, which measures every row of the table at once
    /// (`columnWidths(titles:rows:face:)`); a cell cannot know how wide its neighbours are. A
    /// label too narrow for every column leaves whole columns out from the tail, the same rule
    /// as the joined line.
    var columnWidths: [CGFloat]? {
        didSet {
            guard columnWidths != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    /// A host that speaks for its whole row (a row that is itself the accessibility element)
    /// turns this off so the reading is not announced twice.
    var isAccessibilityExposed = true

    /// Every segment, whether or not there was room to draw them all.
    var plainValue: String {
        segments.filter { !$0.isEmpty }.joined(separator: CompoundValueDefaults.separator)
    }

    override var intrinsicContentSize: NSSize {
        if let widths = columnWidths {
            guard !widths.isEmpty else { return .zero }
            let height = ceil(attributed("0").size().height)
            return NSSize(width: ceil(Self.width(of: widths, count: widths.count)), height: height)
        }
        guard !segments.isEmpty else { return .zero }
        let size = line(count: segments.count).size()
        return NSSize(width: ceil(size.width), height: ceil(size.height))
    }

    // MARK: - Initialization

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        themeRedraw = ThemeRedraw(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Public Methods

    /// The width each column of a table needs: the widest of its cells in `face`, or of its
    /// title in the caption face a `PanelColumnHeader` sets it in, whichever is wider. A host
    /// whose cells change on every poll passes a widest-plausible template row too, so the
    /// columns hold still while the numbers move.
    static func columnWidths(titles: [String], rows: [[String]], face: Face) -> [CGFloat] {
        let count = max(titles.count, rows.map(\.count).max() ?? 0)
        return (0..<count).map { column in
            let title = titles.indices.contains(column) ? measuredWidth(titles[column], face: .caption) : 0
            let cells = rows.compactMap { $0.indices.contains(column) ? $0[column] : nil }
                .map { measuredWidth($0, face: face) }
            return max(title, cells.max() ?? 0)
        }
    }

    /// How many complete segments fit the width on offer — measured, with half a point of slack
    /// for the integral widths a stack view hands out.
    func drawableSegmentCount(in width: CGFloat) -> Int {
        if let widths = columnWidths {
            return Self.fittingColumnCount(widths, in: width)
        }
        for count in stride(from: segments.count, through: 1, by: -1)
        where line(count: count).size().width <= width + 0.5 {
            return count
        }
        return 0
    }

    // MARK: - Drawing

    /// A width change is a *content* change here: it decides how many segments are stated.
    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        if let widths = columnWidths {
            drawColumns(widths)
            return
        }
        let count = drawableSegmentCount(in: bounds.width)
        guard count > 0 else { return }

        let text = line(count: count)
        let size = text.size()
        let x = alignment == .right ? bounds.width - size.width : 0
        text.draw(at: NSPoint(x: x, y: ((bounds.height - size.height) / 2).rounded()))
    }

    /// The columns that fit, packed against the trailing edge, each cell hanging from its
    /// column's right edge.
    private func drawColumns(_ widths: [CGFloat]) {
        let fitting = Self.fittingColumnCount(widths, in: bounds.width)
        guard fitting > 0 else { return }

        var columnEnd = bounds.width - Self.width(of: widths, count: fitting)
        for index in 0..<fitting {
            if index > 0 { columnEnd += CompoundValueDefaults.columnGap }
            columnEnd += widths[index]
            guard segments.indices.contains(index), !segments[index].isEmpty else { continue }
            let text = attributed(segments[index])
            let size = text.size()
            text.draw(at: NSPoint(x: columnEnd - size.width, y: ((bounds.height - size.height) / 2).rounded()))
        }
    }

    private func line(count: Int) -> NSAttributedString {
        attributed(segments.prefix(count).joined(separator: CompoundValueDefaults.separator))
    }

    private func attributed(_ string: String) -> NSAttributedString {
        Self.attributed(string, face: face)
    }

    private static func attributed(_ string: String, face: Face) -> NSAttributedString {
        let text = face == .caption ? string.localizedUppercase : string
        let result = NSMutableAttributedString(
            string: text,
            attributes: [.font: font(for: face), .foregroundColor: ink(for: face)]
        )
        if face == .numericBody, let unit = unitRange(in: text) {
            result.addAttribute(.foregroundColor, value: Design.Text.secondary, range: unit)
        }
        return result
    }

    /// The unit of a figure — the word after the last space of a reading that starts with its
    /// number or a currency sign — or nil for a reading that is not a figure ("Opus 5.5").
    private static func unitRange(in text: String) -> NSRange? {
        guard let first = text.unicodeScalars.first,
              CharacterSet.decimalDigits.contains(first) || first.properties.generalCategory == .currencySymbol,
              let space = text.lastIndex(of: " ")
        else { return nil }
        let unit = text[space...]
        guard unit.unicodeScalars.contains(where: { !CharacterSet.whitespaces.contains($0) }),
              !unit.unicodeScalars.contains(where: CharacterSet.decimalDigits.contains)
        else { return nil }
        return NSRange(space..<text.endIndex, in: text)
    }

    private static func measuredWidth(_ string: String, face: Face) -> CGFloat {
        ceil(attributed(string, face: face).size().width)
    }

    private static func width(of widths: [CGFloat], count: Int) -> CGFloat {
        let used = widths.prefix(count)
        return used.reduce(0, +) + CGFloat(max(0, used.count - 1)) * CompoundValueDefaults.columnGap
    }

    private static func fittingColumnCount(_ widths: [CGFloat], in width: CGFloat) -> Int {
        var fitting = widths.count
        while fitting > 0, Self.width(of: widths, count: fitting) > width + 0.5 {
            fitting -= 1
        }
        return fitting
    }

    private static func font(for face: Face) -> NSFont {
        switch face {
        case .code: return Design.Typography.compactCode()
        case .numeric: return Design.Typography.numericDetail()
        case .numericBody: return Design.Typography.numericBody()
        case .caption: return Design.Typography.caption()
        }
    }

    private static func ink(for face: Face) -> NSColor {
        switch face {
        case .code: return Design.Text.tertiary
        case .numeric: return Design.Text.secondary
        case .numericBody: return Design.Text.label
        case .caption: return Design.Text.tertiary
        }
    }

    // MARK: - Accessibility

    /// The whole reading, however much of it there was room to draw.
    override func isAccessibilityElement() -> Bool {
        isAccessibilityExposed && !segments.isEmpty
    }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityValue() -> Any? { plainValue }
}

// MARK: - Defaults

enum CompoundValueDefaults {
    static let separator = " · "
    /// The air between two columns of a table: enough that "186K" and "$1.42" read as two
    /// readings, not one number with a stray symbol.
    static let columnGap = Design.Spacing.large
}
