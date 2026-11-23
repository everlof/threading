import AppKit
#if os(Linux)
@testable import CoreSlice
#endif

/// One tool call and its result, as a single collapsible row on a quiet surface.
///
/// Collapsed by default, and the call and its result are one view rather than two: a directory
/// listing or a file read is usually far longer than everything said around it, and left open
/// it buries the conversation it was part of. What stays visible is the tool and the one line that
/// says what it did, standing on the same edge as the sentences around it; the output is there
/// when it is wanted.
///
/// An edit is the exception worth opening for: its body is a rendered diff, and its size line
/// reads `+7 −3` rather than a line count, because for an edit the change *is* the point.
final class ToolCallView: NSView, OpticalInsetProviding {

    // MARK: - Properties

    private let tool: ToolIdentity
    private let diffLines: [DiffLine]?
    private let summary: String
    private lazy var style = ToolPresentation.forTool(tool)

    private lazy var titleLabel = makeLabel(style.label, role: .body)
    private lazy var detailLabel = makeLabel(style.displaySubject(summary), role: .code())
    /// The size line, which a call still running gives over to a spinner (`setRunning(_:)`).
    private lazy var metaLabel: InFlightLabel = {
        let label = InFlightLabel(role: .body, inFlightDescription: Self.runningText)
        label.text = Self.runningText
        return label
    }()
    private lazy var chevron: NSImageView = {
        let image = NSImageView()
        image.translatesAutoresizingMaskIntoConstraints = false
        image.image = NSImage(
            systemSymbolName: "chevron.right",
            accessibilityDescription: nil
        )
        image.contentTintColor = Design.Text.quaternary
        image.symbolConfiguration = Design.Symbol.configuration(
            Design.Symbol.chevron,
            weight: .semibold
        )
        image.isHidden = true
        image.alphaValue = 0
        return image
    }()

    /// Whichever body this row expands to show — a diff for an edit, plain text otherwise.
    /// A cold table jump can materialize a viewport of collapsed tools at once; building hidden
    /// diffs there made navigation pay for content the user had not asked to see.
    private var bodyView: NSView?
    private var textBody: NSTextField?
    private var resultText: String?
    private var resultOutcome: ToolOutcome?
    private weak var contextDiff: DiffView?

    var onAddContextAttachment: ((ConversationContextAttachment) -> Void)? {
        didSet { contextDiff?.onAddContextAttachment = onAddContextAttachment }
    }
    var onRequestContextComment: ((ConversationContextAttachment, CodeContextPreview?) -> Void)? {
        didSet { contextDiff?.onRequestComment = onRequestContextComment }
    }

    private var isExpanded = false
    private var canExpand = false
    private var isHovered = false

    /// Whether a result — or the turn ending around the call — has answered it, after which
    /// nothing about it is running whatever the owner says.
    private var isSettled = false

    private static var runningText: String { L10n.string("running") + "…" }

    /// Recyclable conversation rows persist this state in their controller and invalidate the
    /// table's cached height. Standalone renderers can leave it nil.
    var onExpansionChanged: ((Bool) -> Void)?

    // MARK: - Initialization

    init(tool: ToolIdentity, summary: String, diff: [DiffLine]? = nil) {
        self.tool = tool
        self.diffLines = diff
        self.summary = summary
        super.init(frame: .zero)
        setupViews(summary: summary)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Setup

    private func setupViews(summary: String) {
        translatesAutoresizingMaskIntoConstraints = false
        applySurface(fill: Design.Chat.toolRowResting, radius: .control)

        titleLabel.textColor = Design.Text.secondary
        if case .mcp = tool { titleLabel.toolTip = tool.rawName }

        detailLabel.textColor = Design.Text.tertiary
        detailLabel.lineBreakMode = .byTruncatingMiddle
        // The subject arrives already flattened, but a label that *can* grow on a newline is a
        // row whose height depends on its content — belt and braces, since the whole treatment
        // rests on every collapsed row being the same height.
        detailLabel.usesSingleLineMode = true
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)

        // Reads while a call is still running, so the row is not blank until the result lands.
        metaLabel.textColor = Design.Text.tertiary
        [titleLabel, detailLabel, metaLabel, chevron].forEach(addSubview)
        setupConstraints()

        // A diff is known from the call's arguments, so an edit is expandable at once — its
        // result only confirms the change went through.
        if let diffLines {
            let (added, removed) = EditDiff.counts(diffLines)
            metaLabel.text = "+\(added) −\(removed)"
            enableExpansion()
        }

#if os(Linux)
        let click = NSClickGestureRecognizer(target: self, action: { [weak self] in self?.toggle() })
#else
        let click = NSClickGestureRecognizer(target: self, action: #selector(toggle))
#endif
        click.delegate = self
        addGestureRecognizer(click)
    }

    /// The body is decided by the tool: a diff for an edit, a scrollable text field otherwise.
    private func makeBody(summary: String) -> NSView {
        if let diffLines {
            // For an editing tool the one-line subject *is* the path, which is what says which
            // language the diff is in. Anything else fails the extension lookup and renders
            // plain, so a subject that is not a path costs nothing.
            let diff = DiffView(lines: diffLines, path: summary)
            diff.onAddContextAttachment = onAddContextAttachment
            diff.onRequestComment = onRequestContextComment
            contextDiff = diff
            return diff
        }

        let field = makeLabel("", role: .code())
        field.stringValue = resultText ?? ""
        field.textColor = resultOutcome == .failed
            ? Design.Status.negative
            : Design.Text.secondary
        field.isSelectable = true
        textBody = field
        return field
    }

    /// Every label in a tool row, carrying its **role** rather than a resolved font.
    ///
    /// A tool row is transcript, so its prose is set in the conversation's own font; the command
    /// stays code, which neither a surface nor a theme moves. Taking an `NSFont` here was the bug:
    /// the sweep re-resolves a *recorded role*, and a font argument has none, so these labels sat
    /// out every live theme switch.
    private func makeLabel(
        _ text: String,
        role: Design.FontRole,
        surface: Design.Typography.FontSurface = .conversation
    ) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.applyFont(role, in: surface)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.maximumNumberOfLines = text.isEmpty ? 0 : 1
        return label
    }

    private lazy var headerBottom = titleLabel.bottomAnchor.constraint(
        equalTo: bottomAnchor,
        constant: -Design.Spacing.tight
    )
    private var bodyBottom: NSLayoutConstraint?

    private func setupConstraints() {
        let inset = Design.Spacing.small
        headerBottom.isActive = true

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: Design.Spacing.tight),

            detailLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: Design.Spacing.small),
            detailLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),

            // The size follows the words it is about, and the chevron follows the size, so a
            // wider column does not push them to the far side of it, away from their subject.
            metaLabel.leadingAnchor.constraint(
                equalTo: detailLabel.trailingAnchor,
                constant: Design.Spacing.small
            ),
            metaLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),

            chevron.leadingAnchor.constraint(equalTo: metaLabel.trailingAnchor, constant: Design.Spacing.tight),
            chevron.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -inset),
            chevron.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor)
        ])
    }

    // MARK: - Public Methods

    /// Attaches the result once the tool has run — or marks the row stopped when the turn
    /// ended around a call that never reported back.
    ///
    /// Failure leads with a destructive `✗`: the title still names the tool, and a row that went
    /// wrong is the one place per-row ink is relevant rather than noise. Success stays quiet —
    /// twenty check marks down a working turn would be exactly the slab-ink the resting-fill rule
    /// was written against.
    func setResult(_ text: String, outcome: ToolOutcome) {
        isSettled = true
        metaLabel.isInFlight = false
        if outcome == .interrupted {
            metaLabel.text = L10n.string("stopped")
            return
        }

        let failed = outcome == .failed
        let tint: NSColor = failed ? Design.Status.negative : Design.Text.secondary
        titleLabel.textColor = tint
        titleLabel.stringValue = failed
            ? "\(ToolPresentation.failureSymbol) \(L10n.format("%@ · failed", style.label))"
            : style.label

        // An edit already shows its diff and its `+/−` line; the result only settles whether
        // the change landed. A plain tool instead reveals its output here.
        if diffLines != nil {
            if failed { metaLabel.text = L10n.string("failed") }
            return
        }

        resultText = text
        resultOutcome = outcome
        if let textBody {
            textBody.stringValue = text
            textBody.textColor = failed ? Design.Status.negative : Design.Text.secondary
        }

        let hasText = !text.isEmpty
        metaLabel.text = hasText
            ? sizeSummary(text)
            : (failed ? L10n.string("failed") : L10n.string("done"))
        if hasText { enableExpansion() }
    }

    /// Whether the agent is at work on this call now.
    ///
    /// A call still waiting for its result may equally be held at a permission prompt, or left by
    /// an agent that exited mid-call, and only the row's owner can tell those apart. So the row
    /// reads "running…" until told, and is then given a spinner where the word was: the one mark
    /// the app has for work in progress, and the only part of a waiting row that moves.
    ///
    /// An edit is left alone. Its size line is known from its arguments, and it is the one call
    /// whose meta slot already says something worth keeping.
    func setRunning(_ running: Bool) {
        guard diffLines == nil, !isSettled else { return }
        metaLabel.isInFlight = running
    }

    // MARK: - OpticalInsetProviding

    var opticalHorizontalInset: CGFloat { Design.Spacing.small }

    func opticalVerticalInset(forFrameHeight frameHeight: CGFloat) -> CGFloat {
        Design.Spacing.tight
    }

    // MARK: - Private Methods

    private func sizeSummary(_ text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
        return lines == 1
            ? L10n.string("1 line")
            : L10n.format("%lld lines", Int64(lines))
    }

    private func enableExpansion() {
        canExpand = true
        chevron.isHidden = false
    }

    func setExpanded(_ expanded: Bool, notifying: Bool = true) {
        guard canExpand, expanded != isExpanded else { return }
        if expanded { installBodyIfNeeded() }
        guard let bodyView, let bodyBottom else { return }

        isExpanded = expanded
        bodyView.isHidden = !isExpanded
        headerBottom.isActive = !isExpanded
        bodyBottom.isActive = isExpanded

        chevron.image = NSImage(
            systemSymbolName: isExpanded ? "chevron.down" : "chevron.right",
            accessibilityDescription: nil
        )
        updateSurface()
        invalidateIntrinsicContentSize()
        superview?.needsLayout = true
        if notifying { onExpansionChanged?(isExpanded) }
    }

    /// Installs expansion content only on the first open. The body remains with this materialized
    /// row for cheap close/reopen, then leaves with the row when the table recycles its host.
    private func installBodyIfNeeded() {
        guard bodyView == nil else { return }

        let body = makeBody(summary: summary)
        body.translatesAutoresizingMaskIntoConstraints = false
        body.isHidden = true
        addSubview(body)

        let inset = Design.Spacing.small
        let bottom = body.bottomAnchor.constraint(
            equalTo: bottomAnchor,
            constant: -inset
        )
        bodyView = body
        bodyBottom = bottom
        NSLayoutConstraint.activate([
            body.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: inset),
            body.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset)
        ])
    }

#if canImport(ObjectiveC)
    @objc
#endif
    private func toggle() {
        setExpanded(!isExpanded)
    }

    // MARK: - Hover

    /// The row has no fill at rest, so hover is the only thing that says it can be clicked.
    /// Without it a collapsed row reads as text rather than as a control.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        ))

        // A transcript re-lays out constantly under a still pointer — a row that moved away
        // never heard it was left. See `NSView.hoverIsStale`.
        if hoverIsStale(isHovered) {
            isHovered = false
            updateSurface()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateSurface()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateSurface()
    }

    private func updateSurface() {
        // An open row keeps its fill: it is holding content, which needs a surface to sit on
        // whether or not the pointer is still over it.
        let isActive = isHovered || isExpanded
        applyLayerBackground(isActive ? Design.Chat.toolRowActive : Design.Chat.toolRowResting)
        // The chevron is an affordance, so it arrives with the pointer. Alpha, not `isHidden`, so
        // the row's words do not move when it does.
        chevron.alphaValue = isActive ? 1 : 0
    }
}

// MARK: - Gesture Delegate

extension ToolCallView: NSGestureRecognizerDelegate {

    /// A click inside the opened body belongs to the body — it is selectable output or a diff
    /// with its own line actions, and a click that placed a caret also folded the row shut.
    /// Only the header line is the toggle; `GitReviewFileRow` holds the same rule.
    func gestureRecognizer(
        _ recognizer: NSGestureRecognizer,
        shouldAttemptToRecognizeWith event: NSEvent
    ) -> Bool {
        guard let bodyView, !bodyView.isHidden else { return true }
        return !bodyView.frame.contains(convert(event.locationInWindow, from: nil))
    }
}

// MARK: - Tool Presentation

/// The name a tool row shows, so a call reads at a glance rather than by parsing its raw name.
enum ToolPresentation {

    struct Style {
        let label: String
        let action: String?

        init(label: String, action: String? = nil) {
            self.label = label
            self.action = action
        }

        func displaySubject(_ subject: String) -> String {
            guard let action else { return subject }
            return subject.isEmpty ? action : "\(action) · \(subject)"
        }
    }

    /// The built-in catalogue already owns the user-facing names. Keep an exact lookup so a
    /// foreign server or an unrecognised future Threading tool retains its original identity.
    /// Rows can number in the hundreds, so descriptor discovery is paid once, not per view.
#if !os(Linux)
    private static let threadingActions: [String: String] = Dictionary(
        uniqueKeysWithValues: MCPBuiltInToolRegistry.descriptors.map {
            ($0.definition.name, $0.presentation.title)
        }
    )
#endif

    /// Leads a call that failed — t3code's destructive-✗ cascade. Success has no counterpart:
    /// it stays quiet.
    static let failureSymbol = "✗"

    static func forTool(_ name: String) -> Style {
        forTool(ToolIdentity(name))
    }

    /// Exhaustive on semantic identity so a newly understood tool cannot silently inherit the
    /// generic presentation. Only truly provider-defined names take the fallback row.
    static func forTool(_ tool: ToolIdentity) -> Style {
        switch tool {
        case .bash:
            return Style(label: "Bash")
        case .read:
            return Style(label: "Read")
        case .write:
            return Style(label: "Write")
        case .edit, .multiEdit:
            return Style(label: "Edit")
        case .glob:
            return Style(label: "Glob")
        case .grep:
            return Style(label: "Grep")
        case .webFetch:
            return Style(label: "Fetch")
        case .webSearch:
            return Style(label: "Search")
        case .task:
            return Style(label: "Task")
        case .todoWrite, .taskCreate, .taskUpdate:
            return Style(label: "Todo")
        case .taskList, .taskGet:
            return Style(label: tool.rawName)
        case .mcp(let name):
#if !os(Linux)
            // The Linux host serves no Threading MCP tools, so it names every server's tool alike.
            let prefix = "mcp__\(MCPDefaults.serverName)__"
            if name.hasPrefix(prefix),
               let action = threadingActions[String(name.dropFirst(prefix.count))] {
                return Style(label: "Threading", action: action)
            }
#endif
            return Style(label: name.components(separatedBy: "__").last ?? name)
        case .notebookEdit, .notebookRead, .todoRead, .toolSearch, .plan:
            return Style(label: tool.rawName)
        case .unknown(let name):
            return Style(label: name)
        }
    }
}

// MARK: - Tool Call Defaults

enum ToolCallDefaults {
    static let fontSize: CGFloat = 11
}
