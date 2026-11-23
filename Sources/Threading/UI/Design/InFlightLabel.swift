import AppKit

/// A short status word that a spinner stands in for while the work it describes is in flight.
///
/// A tool row's size line reads "running…" until its call answers, and the run that folds such
/// rows names the call it is waiting on; both say "this is happening now" with the same mark, the
/// accent spinner the sidebar turns for a working session. The word stays the label's at rest —
/// "12 lines", "stopped", "+7 −3" — and the spinner takes its place while in flight.
///
/// It reports its word's baselines in both states, so a host places it as it places any label: a
/// baseline constraint, or one more view in a baseline-aligned stack. The spinner then sits centred
/// on the line the word would stand on. A bare spinner has no baseline, so a baseline-aligned
/// stack hung it from the line, and every host that wanted one beside text was doing its own
/// centring arithmetic — constraint work feature code is not meant to own.
///
/// The spinner is built the first time the label goes in flight, so a row that only ever reads
/// "12 lines" never constructs one.
final class InFlightLabel: NSView, ThemedComponent {

    // MARK: - Layout

    private enum Layout {
        /// The sidebar's working mark at the sidebar's size, so one mark means one thing at both
        /// scales.
        static let mark = StatusIndicatorDefaults.spinnerSize
    }

    // MARK: - Properties

    /// The word shown at rest. Kept while in flight too: its line is what the spinner centres on.
    var text: String {
        get { label.stringValue }
        set {
            guard label.stringValue != newValue else { return }
            label.stringValue = newValue
        }
    }

    var textColor: NSColor? {
        get { label.textColor }
        set { label.textColor = newValue }
    }

    /// Whether the work is happening now: the spinner turns where the word was.
    var isInFlight = false {
        didSet {
            guard isInFlight != oldValue else { return }
            applyState()
        }
    }

    private let label = NSTextField(labelWithString: "")
    private let inFlightDescription: String
    private var spinner: ThemedSpinner?

    /// Which edge the label ends on: the word's own at rest, the spinner's in flight.
    private lazy var wordEnds = label.trailingAnchor.constraint(equalTo: trailingAnchor)
    private var markEnds: NSLayoutConstraint?

    // MARK: - Initialization

    /// `inFlightDescription` is what assistive technology reads while the spinner stands in for
    /// the word — the word itself may be blank, or say something no longer true.
    init(
        role: Design.FontRole,
        in surface: Design.Typography.FontSurface = .conversation,
        inFlightDescription: String
    ) {
        self.inFlightDescription = inFlightDescription
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        label.applyFont(role, in: surface)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.maximumNumberOfLines = 1
        // A status word hugs what it says; a longer subject beside it is what gives way.
        label.setContentHuggingPriority(.required, for: .horizontal)
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.topAnchor.constraint(equalTo: topAnchor),
            label.bottomAnchor.constraint(equalTo: bottomAnchor),
            wordEnds
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Baselines

    /// The word's, in either state — the label is pinned to this view's top and bottom.
    override var firstBaselineOffsetFromTop: CGFloat { label.firstBaselineOffsetFromTop }
    override var lastBaselineOffsetFromBottom: CGFloat { label.lastBaselineOffsetFromBottom }

    // MARK: - Accessibility

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? {
        isInFlight ? .progressIndicator : .staticText
    }

    override func accessibilityLabel() -> String? {
        isInFlight ? inFlightDescription : text
    }

    /// One element, whichever state it is in: the word and the spinner are its drawing, not two
    /// further things to visit.
    override func accessibilityChildren() -> [Any]? { [] }

    // MARK: - Private Methods

    private func applyState() {
        if isInFlight {
            let mark = spinner ?? makeSpinner()
            label.isHidden = true
            mark.isAnimating = true
            // One edge at a time: both at once would ask the word and the mark to end together.
            wordEnds.isActive = false
            markEnds?.isActive = true
        } else {
            spinner?.isAnimating = false
            label.isHidden = false
            markEnds?.isActive = false
            wordEnds.isActive = true
        }
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    /// Centred on the word's line box, as a tool row's chevron centres on its title.
    private func makeSpinner() -> ThemedSpinner {
        let mark = ThemedSpinner()
        mark.translatesAutoresizingMaskIntoConstraints = false
        addSubview(mark)
        let ends = mark.trailingAnchor.constraint(equalTo: trailingAnchor)
        NSLayoutConstraint.activate([
            mark.leadingAnchor.constraint(equalTo: leadingAnchor),
            mark.centerYAnchor.constraint(equalTo: label.centerYAnchor),
            mark.widthAnchor.constraint(equalToConstant: Layout.mark),
            mark.heightAnchor.constraint(equalToConstant: Layout.mark)
        ])
        markEnds = ends
        spinner = mark
        return mark
    }
}
