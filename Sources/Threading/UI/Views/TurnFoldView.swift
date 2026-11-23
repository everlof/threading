import AppKit
#if os(Linux)
@testable import CoreSlice
#endif

/// The one-line fold a settled turn collapses behind — "Worked for 42s".
///
/// t3code's turn fold, drawn in this app's quiet-row language: once a turn has settled,
/// everything between its user message and its final assistant reply is hidden behind this
/// line, so a conversation reads as its exchanges rather than as the work that carried them
/// out. A presentation owner can handle disclosure through the callback (the virtualized
/// conversation does); simpler standalone callers may still toggle an existing group of views.
final class TurnFoldView: NSView, OpticalInsetProviding {

    // MARK: - Properties

    private var label: String
    private var attention: String?
    private var running: ToolRunSummary.Running?
    private let foldedViews: [NSView]
    private let onExpansionChanged: ((TurnFoldView, Bool) -> Void)?

    private let title = NSTextField(labelWithString: "")
    private let failure = NSTextField(labelWithString: "")

    private lazy var words: NSStackView = {
        title.applyFont(.body, in: .conversation)
        title.textColor = Design.Text.secondary
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        failure.applyFont(.body, in: .conversation)
        failure.textColor = Design.Status.negative
        let words = NSStackView(views: [title, failure])
        words.orientation = .horizontal
        words.alignment = .firstBaseline
        words.spacing = Design.Spacing.small
        // A failure can arrive after the fold was drawn, and so can a call in flight, so their
        // views take no room until there is something to say.
        words.detachesHiddenViews = true
        return words
    }()

    /// Built the first time the run has a call in flight, so a settled run — nearly every fold in
    /// a long conversation — never constructs a spinner it will not turn.
    private var liveCall: LiveCall?

    private lazy var disclosure: ThemedDisclosureRow = {
        let control = ThemedDisclosureRow(content: words, isExpanded: isExpanded, density: .conversation)
        control.setAccessibilityIdentifier("conversation.work-disclosure")
        control.onToggle = { [weak self] expanded in self?.setExpanded(expanded) }
        return control
    }()
    private var isExpanded = false

    /// The call a live run is waiting on: the mark that says it is running, then the call named
    /// the way its own row names it, so the run and the row it hides cannot describe it apart.
    /// More words of the summary's own stack, standing on its baseline.
    private struct LiveCall {
        let mark: InFlightLabel
        let tool: NSTextField
        let subject: NSTextField
        let alongside: NSTextField

        var views: [NSView] { [mark, tool, subject, alongside] }
    }

    // MARK: - Initialization

    /// `duration` is the turn's measured length, when its terminal event carried one.
    /// `outcome` decides the verb — t3code's rule, so an abandoned turn does not claim to have
    /// worked, and a broken one does not claim the user abandoned it.
    init(
        duration: TimeInterval?,
        outcome: TurnOutcome,
        folding views: [NSView],
        expanded: Bool = false,
        onExpansionChanged: ((TurnFoldView, Bool) -> Void)? = nil
    ) {
        self.foldedViews = views
        self.onExpansionChanged = onExpansionChanged
        self.label = Self.title(duration: duration, outcome: outcome)
        self.attention = nil
        self.running = nil
        self.isExpanded = expanded
        super.init(frame: .zero)
        setupViews()
    }

    /// A semantic disclosure for another already-ordered run, such as adjacent tool calls in a
    /// child transcript. The caller owns the label because this fold does not describe a turn.
    ///
    /// `running` names the call the run is waiting on while its agent works; nil draws the run
    /// at rest.
    init(
        label: String,
        attention: String? = nil,
        running: ToolRunSummary.Running? = nil,
        folding views: [NSView],
        expanded: Bool = false,
        onExpansionChanged: ((TurnFoldView, Bool) -> Void)? = nil
    ) {
        self.foldedViews = views
        self.onExpansionChanged = onExpansionChanged
        self.label = label
        self.attention = attention
        self.running = running
        self.isExpanded = expanded
        super.init(frame: .zero)
        setupViews()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Setup

    private func setupViews() {
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(disclosure)
        NSLayoutConstraint.activate([
            disclosure.leadingAnchor.constraint(equalTo: leadingAnchor),
            // Hugs its words: the plate that rises under the pointer is the size of what it names,
            // not a slab the width of the column around one short phrase.
            disclosure.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            disclosure.topAnchor.constraint(equalTo: topAnchor),
            disclosure.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        applyWords()
    }

    /// The call in flight, after the summary: a spinner, the tool, and its subject. Arranged in
    /// the summary's own stack — `InFlightLabel` reports a baseline, so the spinner sits on the
    /// line beside the words rather than hanging from it.
    private func makeLiveCall() -> LiveCall {
        let mark = InFlightLabel(role: .body, inFlightDescription: L10n.string("running"))
        mark.text = L10n.string("running")
        mark.isInFlight = true

        let tool = NSTextField(labelWithString: "")
        tool.applyFont(.body, in: .conversation)
        tool.textColor = Design.Text.secondary

        let subject = NSTextField(labelWithString: "")
        subject.applyFont(.code(), in: .conversation)
        subject.textColor = Design.Text.tertiary
        subject.lineBreakMode = .byTruncatingMiddle
        subject.usesSingleLineMode = true
        // The subject is the long part, and the first to give way: the summary says what the run
        // has done, and is worth more of a narrow pane than the tail of one command.
        subject.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)

        let alongside = NSTextField(labelWithString: "")
        alongside.applyFont(.body, in: .conversation)
        alongside.textColor = Design.Text.tertiary

        let live = LiveCall(mark: mark, tool: tool, subject: subject, alongside: alongside)
        live.views.forEach(words.addArrangedSubview)
        liveCall = live
        return live
    }

    // MARK: - OpticalInsetProviding

    var opticalHorizontalInset: CGFloat { disclosure.opticalHorizontalInset }

    func opticalVerticalInset(forFrameHeight frameHeight: CGFloat) -> CGFloat {
        disclosure.opticalVerticalInset(forFrameHeight: frameHeight)
    }

    // MARK: - Private Methods

    /// Three readings, not two. A turn the user stopped and a turn that broke both end early,
    /// and while the fold carried one `stopped` flag they were drawn identically — a network
    /// fault said "Stopped after 42s", which reads as something the user did.
    ///
    /// "for" against "after" is the whole distinction between a turn that spent its time and one
    /// whose time simply elapsed before it was cut short.
    private static func title(duration: TimeInterval?, outcome: TurnOutcome) -> String {
        let verb = switch outcome {
        case .completed: "Worked"
        case .stopped: "Stopped"
        case .failed: "Failed"
        }
        guard let duration else { return verb }
        return outcome == .completed
            ? "\(verb) for \(TurnStatusText.duration(duration))"
            : "\(verb) after \(TurnStatusText.duration(duration))"
    }

    /// Restates a run's words in place — a call joined it, one answered, one failed — so a row
    /// already on screen keeps its spinner turning and the pointer's plate under it. Rebuilding
    /// the row for each call restarted the one and dropped the other every second or two.
    func update(label: String, attention: String?, running: ToolRunSummary.Running?) {
        guard label != self.label || attention != self.attention || running != self.running else { return }
        self.label = label
        self.attention = attention
        self.running = running
        applyWords()
    }

    private func applyWords() {
        title.stringValue = label
        failure.stringValue = attention ?? ""
        failure.isHidden = attention == nil

        if let running {
            let live = liveCall ?? makeLiveCall()
            let style = ToolPresentation.forTool(running.tool)
            live.tool.stringValue = style.label
            live.subject.stringValue = style.displaySubject(running.subject)
            live.alongside.stringValue = running.alongside > 0
                ? L10n.format("+%lld more", Int64(running.alongside))
                : ""
            live.mark.isHidden = false
            live.mark.isInFlight = true
            live.tool.isHidden = false
            live.subject.isHidden = live.subject.stringValue.isEmpty
            live.alongside.isHidden = running.alongside == 0
        } else if let live = liveCall {
            live.mark.isInFlight = false
            live.views.forEach { $0.isHidden = true }
        }
        // A clause of its own rather than more of the summary's sentence: a wider step before the
        // mark, from whichever word the summary ends on.
        words.setCustomSpacing(
            running != nil && attention == nil ? Design.Spacing.medium : Design.Spacing.small,
            after: title
        )
        words.setCustomSpacing(Design.Spacing.medium, after: failure)
        disclosure.setAccessibilityLabel(accessibilityText)
    }

    /// What the row says, in the order it says it — the label alone was all a run had to read
    /// while its words were fixed at construction.
    private var accessibilityText: String {
        var parts = [label]
        if let attention { parts.append(attention) }
        if let running {
            let style = ToolPresentation.forTool(running.tool)
            let subject = style.displaySubject(running.subject)
            let call = subject.isEmpty ? style.label : "\(style.label) \(subject)"
            parts.append(L10n.format("running %@", call))
            if running.alongside > 0 {
                parts.append(L10n.format("+%lld more", Int64(running.alongside)))
            }
        }
        return parts.joined(separator: ", ")
    }

    /// Disclosure state stays with the transcript identity across recycled row hosts.
    func setExpanded(_ expanded: Bool) {
        guard expanded != isExpanded else { return }
        isExpanded = expanded
        disclosure.isExpanded = expanded
        if let onExpansionChanged {
            onExpansionChanged(self, expanded)
        } else {
            foldedViews.forEach { $0.isHidden = !expanded }
        }
    }
}
