import AppKit

// MARK: - Themed Token

/// One named member of a set, as a token in a `ThemedTokenFlowView`: a project in a company.
///
/// The outline says how it got there. **Solid** is a choice someone made, and pressing it opens
/// what can be done about that choice; **dashed** is a membership that follows from something
/// else, quieter, with the reason in its tooltip. A token with no menu reads but does not press.
struct ThemedToken {

    enum Outline: Equatable {
        case solid
        case dashed
    }

    let title: String
    let outline: Outline
    /// Where a dashed token's membership comes from, or anything else the title leaves out.
    /// Also what VoiceOver reads as the token's help.
    let toolTip: String?
    let accessibilityIdentifier: String?
    /// Built when the token is pressed, so the menu reflects the moment. Nil makes the token a
    /// word on a plate rather than a control.
    let menu: (() -> [ThemedMenuEntry])?

    init(
        title: String,
        outline: Outline,
        toolTip: String? = nil,
        accessibilityIdentifier: String? = nil,
        menu: (() -> [ThemedMenuEntry])? = nil
    ) {
        self.title = title
        self.outline = outline
        self.toolTip = toolTip
        self.accessibilityIdentifier = accessibilityIdentifier
        self.menu = menu
    }
}

// MARK: - Themed Token Flow View

/// A run of tokens that wraps at its width, at most `maximumLines` lines, and folds the rest
/// behind a last **+N** token whose menu lists them.
///
/// A company's projects are why this exists: a payer can hold fifteen worktrees, and a list of
/// every name would push the company's own settings off the card. Two lines say which projects
/// these are; the count says how many more there are, and one press lists them.
///
/// **Bounded by the lines, not by the tokens.** Placement is measured from the titles alone
/// (`ThemedTokenFlowView.plan`), and a token view is made only for a token that is shown, so a
/// set of a hundred builds the dozen that fit. Re-planned when the width or the tokens change,
/// never on hover; a press builds its menu then and there.
final class ThemedTokenFlowView: NSView {

    // MARK: - Layout

    enum Layout {
        /// A token's height: a word in the control face with a little air, the height of a
        /// status badge, so a token never reads taller than the line of text it stands in.
        static let height: CGFloat = 20
        static let horizontalPadding: CGFloat = Design.Spacing.small + 2
        static let gap: CGFloat = Design.Spacing.small
        static let lineGap: CGFloat = Design.Spacing.tight
        static let dash: [CGFloat] = [3, 2]
    }

    /// Where the tokens stand for one width.
    struct Plan: Equatable {
        /// How many of the tokens, from the first, are shown.
        let visibleCount: Int
        /// The shown tokens' frames, in a flipped coordinate space starting at the top left.
        let frames: [NSRect]
        /// The +N token's frame, when some tokens are not shown.
        let overflowFrame: NSRect?
        let height: CGFloat
    }

    // MARK: - Properties

    /// The most lines the tokens take before the rest fold behind +N.
    var maximumLines = 2 {
        didSet { if maximumLines != oldValue { needsLayout = true } }
    }

    /// Names the +N token for a test or a UI script; each token names itself.
    var overflowAccessibilityIdentifier: String? {
        didSet { overflowChip.setAccessibilityIdentifier(overflowAccessibilityIdentifier) }
    }

    private(set) var tokens: [ThemedToken] = []
    private var widths: [CGFloat] = []
    private var chips: [Int: ThemedTokenChip] = [:]
    private lazy var overflowChip: ThemedTokenChip = {
        let chip = ThemedTokenChip(token: ThemedToken(title: "", outline: .solid))
        chip.isHidden = true
        addSubview(chip)
        return chip
    }()
    private var plannedHeight: CGFloat = 0
    private var plannedWidth: CGFloat = -1
    /// A theme, a typeface or a text size changes the face every width is measured in.
    private let appEvents = AppEventObservations()

    /// How many tokens are folded behind +N now, for a test to read.
    var overflowCountForTesting: Int { overflowChip.isHidden ? 0 : tokens.count - shownCount }
    /// The token views that exist, shown or not: never more than were ever shown at once.
    var builtTokenCountForTesting: Int { chips.count }
    var overflowChipForTesting: ThemedControl { overflowChip }
    private var shownCount = 0

    // MARK: - Initialization

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(false)
        appEvents.observe(AppThemeDidChange.self) { [weak self] _ in self?.remeasure() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    // MARK: - Public Methods

    func setTokens(_ tokens: [ThemedToken]) {
        self.tokens = tokens
        chips.values.forEach { $0.removeFromSuperview() }
        chips = [:]
        remeasure()
    }

    /// Lays the tokens out for `width` from their titles alone: each line filled in order, a
    /// token too wide for a line given the whole line, and once the tokens need more than
    /// `maximumLines` lines, as many as leave room for the +N token on the last one.
    ///
    /// O(tokens), whatever the width. `overflowWidth` is asked for the +N token's width at the
    /// count it would carry.
    static func plan(
        widths: [CGFloat],
        width: CGFloat,
        maximumLines: Int,
        overflowWidth: (Int) -> CGFloat
    ) -> Plan {
        guard !widths.isEmpty, width > 0, maximumLines > 0 else {
            return Plan(visibleCount: 0, frames: [], overflowFrame: nil, height: 0)
        }
        // Each token's line and leading edge, filling lines in order.
        var lines: [Int] = []
        var origins: [CGFloat] = []
        var clamped: [CGFloat] = []
        var line = 0
        var x: CGFloat = 0
        for tokenWidth in widths {
            let fitted = min(tokenWidth, width)
            if x > 0, x + fitted > width {
                line += 1
                x = 0
            }
            lines.append(line)
            origins.append(x)
            clamped.append(fitted)
            x += fitted + Layout.gap
        }

        func frame(line: Int, x: CGFloat, width: CGFloat) -> NSRect {
            NSRect(
                x: x,
                y: CGFloat(line) * (Layout.height + Layout.lineGap),
                width: width,
                height: Layout.height
            )
        }
        func height(lines count: Int) -> CGFloat {
            CGFloat(count) * Layout.height + CGFloat(max(0, count - 1)) * Layout.lineGap
        }

        guard line >= maximumLines else {
            let frames = widths.indices.map { frame(line: lines[$0], x: origins[$0], width: clamped[$0]) }
            return Plan(visibleCount: widths.count, frames: frames, overflowFrame: nil, height: height(lines: line + 1))
        }

        // Too many lines: keep what the allowed lines hold, then give back tokens from the end
        // until the +N token, at the count it would then carry, fits beside the last one kept.
        var kept = lines.firstIndex { $0 >= maximumLines } ?? widths.count
        let lastLine = maximumLines - 1
        while true {
            let overflow = min(overflowWidth(widths.count - kept), width)
            let start: CGFloat
            if kept > 0, lines[kept - 1] == lastLine {
                start = origins[kept - 1] + clamped[kept - 1] + Layout.gap
            } else {
                start = 0
            }
            if start + overflow <= width || kept == 0 || lines[kept - 1] < lastLine {
                let frames = (0..<kept).map { frame(line: lines[$0], x: origins[$0], width: clamped[$0]) }
                return Plan(
                    visibleCount: kept,
                    frames: frames,
                    overflowFrame: frame(line: lastLine, x: start, width: overflow),
                    height: height(lines: maximumLines)
                )
            }
            kept -= 1
        }
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        let width = bounds.width
        guard width > 0 else { return }
        let plan = Self.plan(widths: widths, width: width, maximumLines: maximumLines) {
            ThemedTokenChip.width(for: Self.overflowTitle($0))
        }
        plannedWidth = width
        apply(plan)
        if plan.height != plannedHeight {
            plannedHeight = plan.height
            invalidateIntrinsicContentSize()
        }
    }

    override var intrinsicContentSize: NSSize {
        // Before the first width arrives, one line: the least the tokens can take.
        NSSize(
            width: NSView.noIntrinsicMetric,
            height: plannedWidth < 0 && !tokens.isEmpty ? Layout.height : plannedHeight
        )
    }

    // MARK: - Private Methods

    private func remeasure() {
        widths = tokens.map { ThemedTokenChip.width(for: $0.title) }
        plannedWidth = -1
        needsLayout = true
        invalidateIntrinsicContentSize()
    }

    private func apply(_ plan: Plan) {
        shownCount = plan.visibleCount
        for index in tokens.indices {
            guard index < plan.visibleCount else {
                chips[index]?.isHidden = true
                continue
            }
            let chip = chips[index] ?? makeChip(for: index)
            chip.isHidden = false
            chip.frame = plan.frames[index]
        }

        guard let overflowFrame = plan.overflowFrame else {
            overflowChip.isHidden = true
            return
        }
        let hidden = Array(tokens[plan.visibleCount...])
        overflowChip.configure(ThemedToken(
            title: Self.overflowTitle(hidden.count),
            outline: .solid,
            accessibilityIdentifier: overflowAccessibilityIdentifier,
            menu: { Self.overflowMenu(listing: hidden) }
        ))
        overflowChip.setAccessibilityLabel(L10n.format("%lld more", Int64(hidden.count)))
        overflowChip.isHidden = false
        overflowChip.frame = overflowFrame
    }

    private func makeChip(for index: Int) -> ThemedTokenChip {
        let chip = ThemedTokenChip(token: tokens[index])
        addSubview(chip, positioned: .below, relativeTo: overflowChip)
        chips[index] = chip
        return chip
    }

    private static func overflowTitle(_ count: Int) -> String {
        "+\(count)"
    }

    /// The folded tokens, each as it would have answered a press: its own menu as a submenu, or
    /// its name and reason for one that does not press.
    private static func overflowMenu(listing hidden: [ThemedToken]) -> [ThemedMenuEntry] {
        hidden.map { token in
            if let entries = token.menu?(), entries.contains(where: \.isItem) {
                return .item(ThemedMenuItem(title: token.title, help: token.toolTip, submenu: entries))
            }
            return .item(ThemedMenuItem(title: token.title, help: token.toolTip, isEnabled: false))
        }
    }
}

// MARK: - Token Chip

/// One token: its title on a pill, solid or dashed, and its menu on a press.
///
/// Drawn rather than built from a button, because the outline is the meaning and no button
/// draws a dashed one. A token without a menu takes no keyboard focus and reads as text.
private final class ThemedTokenChip: ThemedControl, ThemedMenuPresentationObserving {

    private var token: ThemedToken
    private var menuSession: AnyObject?
    private var isPresentingMenu = false {
        didSet { if isPresentingMenu != oldValue { needsDisplay = true } }
    }

    init(token: ThemedToken) {
        self.token = token
        super.init(frame: .zero)
        configure(token)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(_ token: ThemedToken) {
        self.token = token
        toolTip = token.toolTip
        setAccessibilityIdentifier(token.accessibilityIdentifier)
        setAccessibilityLabel(token.title)
        setAccessibilityHelp(token.toolTip)
        needsDisplay = true
    }

    /// The width a token needs for `title`, measured in the face it is drawn in.
    static func width(for title: String) -> CGFloat {
        let text = (title as NSString).size(withAttributes: [.font: Design.Typography.controlRegular()])
        return ceil(text.width) + ThemedTokenFlowView.Layout.horizontalPadding * 2
    }

    private var isInteractive: Bool { token.menu != nil }

    override var acceptsFirstResponder: Bool { isEnabled && isInteractive }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        let ink: NSColor
        let shape: ThemedSurface.Shape
        let lineWidth = Design.Radius.controlBorder
        let rect = bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
        let radius = Design.Radius.pill(height: bounds.height)
        switch token.outline {
        case .solid:
            let raised = isInteractive && (isHovered || isPresentingMenu)
            shape = ThemedSurface.draw(
                bounds,
                fill: raised ? Design.Surface.controlHover : Design.Surface.controlResting,
                border: Design.Surface.border,
                radius: radius,
                bevel: .none
            )
            ink = raised ? Design.Text.label : Design.Text.secondary
        case .dashed:
            shape = ThemedSurface.Shape(rect: rect, radius: max(0, radius - lineWidth / 2))
            let outline = shape.path
            outline.lineWidth = lineWidth
            outline.setLineDash(ThemedTokenFlowView.Layout.dash, count: ThemedTokenFlowView.Layout.dash.count, phase: 0)
            Design.Text.tertiary.setStroke()
            outline.stroke()
            ink = Design.Text.secondary
        }
        drawTitle(ink: ink)
        drawKeyboardFocus(around: shape)
    }

    private func drawTitle(ink: NSColor) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = .center
        let font = Design.Typography.controlRegular()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: ink,
            .paragraphStyle: paragraph
        ]
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        let inset = ThemedTokenFlowView.Layout.horizontalPadding
        let rect = NSRect(
            x: inset,
            y: (bounds.height - lineHeight) / 2,
            width: max(0, bounds.width - inset * 2),
            height: lineHeight
        )
        (token.title as NSString).draw(in: rect, withAttributes: attributes)
    }

    // MARK: - Interaction

    /// A token that does not press leaves the click to nothing: it is a word, not a target.
    override func mouseDown(with event: NSEvent) {
        guard isEnabled, isInteractive else { return }
        presentMenu()
    }

    override func performPrimaryAction() -> Bool {
        presentMenu()
    }

    @discardableResult
    private func presentMenu() -> Bool {
        guard isEnabled, menuSession == nil, let entries = token.menu?(),
              entries.contains(where: \.isItem) else { return false }
        menuSession = ThemedMenuPresenter.present(
            ThemedMenuPresentation(entries: entries, minimumWidth: bounds.width),
            from: self,
            selectedEntryIndex: nil,
            onChoose: { _, item in item.onChoose?() },
            onDismiss: { [weak self] in self?.menuSession = nil }
        )
        return menuSession != nil
    }

    func themedMenuPresentationDidChange(isPresented: Bool) {
        isPresentingMenu = isPresented
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { ThemedMenuPresenter.dismiss(menuSession) }
        super.viewWillMove(toWindow: newWindow)
    }

    // MARK: - Accessibility

    override func accessibilityRole() -> NSAccessibility.Role? {
        isInteractive ? .menuButton : .staticText
    }

    override func accessibilityPerformPress() -> Bool {
        presentMenu()
    }

    override func accessibilityPerformShowMenu() -> Bool {
        presentMenu()
    }
}
