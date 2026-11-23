import AppKit

// MARK: - Context Meter View

/// How full a conversation's context is against the window it compacts in: a flat gauge whose
/// fill is the context and whose mark is where compaction fires, with one fact under each end.
///
/// One fact per label, so the two readings sit under the two things they name — the amount under
/// the fill's start, the threshold under the end where its mark is drawn — rather than joined into
/// one line with a dot that cannot be styled or read aloud in parts.
///
/// A component rather than rows the Info panel lays out itself: a meter's layout is the design
/// system's to own, and the panel only says what it reads (`apply(_:)`).
final class ContextMeterView: NSView, SettingsCardContinuation {

    // MARK: - Types

    struct Reading: Equatable {
        /// The fill, 0…1, or nil to draw an empty track.
        var fraction: Double?
        /// Where compaction fires along the track, 0…1, or nil for no mark.
        var mark: Double?
        var leadingText: String
        var trailingText: String
        /// Past the warning point: the fill takes the warning role.
        var isNearlyFull: Bool
        /// Both readings for VoiceOver, which reads the gauge as one level indicator.
        var spokenValue: String?
    }

    // MARK: - Properties

    private let bar = UsageBarView()
    /// The amount keeps its text width and gives way first in a pane too narrow for both: the
    /// threshold is the fact the meter exists to show, and takes the rest of the line.
    private let leadingLabel = ContextMeterView.makeLabel(
        alignment: .left,
        compressionResistance: ContextMeterDefaults.amountCompressionResistance,
        hugging: .defaultHigh
    )
    private let trailingLabel = ContextMeterView.makeLabel(
        alignment: .right,
        compressionResistance: ContextMeterDefaults.thresholdCompressionResistance,
        hugging: .defaultLow
    )

    /// What is drawn, for tests that read the gauge rather than the request.
    var drawnFraction: Double { bar.fraction }
    var drawnMark: Double? { bar.capMark }
    var leadingReading: String { leadingLabel.stringValue }
    var trailingReading: String { trailingLabel.stringValue }

    /// Whether a reading is drawn narrower than its own text — the truncation a render first
    /// showed, kept as a question a test can ask. Measured by the cell that draws it, with no
    /// width limit: the label's own intrinsic width agreed with its frame while the text was
    /// visibly cut, so it is not the witness here.
    var truncatesAReading: Bool {
        [leadingLabel, trailingLabel].contains { label in
            guard let cell = label.cell else { return false }
            let needed = cell.cellSize(forBounds: NSRect(
                x: 0,
                y: 0,
                width: CGFloat.greatestFiniteMagnitude,
                height: label.frame.height
            )).width
            return label.frame.width + ContextMeterDefaults.truncationTolerance < needed
        }
    }

    /// Under the reading it measures, inside that reading's row.
    var continuesRowAbove: Bool { true }

    // MARK: - Initialization

    /// `leadingInset` lines the gauge up with the text column of the row it belongs under, and
    /// `trailingInset` with that row's value — a card's own inset on both sides.
    init(
        leadingInset: CGFloat,
        trailingInset: CGFloat = Design.Spacing.small,
        accessibilityLabel: String
    ) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        // A gauge has no width of its own to insist on: it takes the row it is given, wide or
        // narrow, and offers its natural width only where nothing else decides.
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(Design.Priority.belowFittingSize, for: .horizontal)

        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.setAccessibilityElement(true)
        bar.setAccessibilityRole(.levelIndicator)
        bar.setAccessibilityLabel(accessibilityLabel)

        [bar, leadingLabel, trailingLabel].forEach(addSubview)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: topAnchor, constant: Design.Spacing.hairline),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: leadingInset),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -trailingInset),
            bar.heightAnchor.constraint(equalToConstant: UsageBarDefaults.height),

            leadingLabel.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: Design.Spacing.tight),
            leadingLabel.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            leadingLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Design.Spacing.tight),

            // The threshold takes every point the amount leaves, right-aligned to the gauge's
            // end — its width is the row's, not its own measurement of its text.
            trailingLabel.firstBaselineAnchor.constraint(equalTo: leadingLabel.firstBaselineAnchor),
            trailingLabel.leadingAnchor.constraint(
                equalTo: leadingLabel.trailingAnchor,
                constant: Design.Spacing.small
            ),
            trailingLabel.trailingAnchor.constraint(equalTo: bar.trailingAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: ContextMeterDefaults.naturalWidth, height: NSView.noIntrinsicMetric)
    }

    // MARK: - Public Methods

    func apply(_ reading: Reading) {
        bar.fraction = reading.fraction ?? 0
        bar.capMark = reading.mark
        bar.tint = reading.isNearlyFull ? Design.Status.warning : Design.Surface.accent
        leadingLabel.stringValue = reading.leadingText
        trailingLabel.stringValue = reading.trailingText
        bar.setAccessibilityValue(reading.spokenValue)
    }

    // MARK: - Private Methods

    /// Ordinary low priorities rather than the below-fitting-size one the gauge itself uses: the
    /// threshold first drew as "Compacts at about 46…" in a row three times its width. Both
    /// readings are a few words, well inside the narrowest pane, so they cannot widen it.
    private static func makeLabel(
        alignment: NSTextAlignment,
        compressionResistance: NSLayoutConstraint.Priority,
        hugging: NSLayoutConstraint.Priority
    ) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.applyFont(.detail())
        label.textColor = Design.Text.tertiary
        label.alignment = alignment
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(compressionResistance, for: .horizontal)
        label.setContentHuggingPriority(hugging, for: .horizontal)
        return label
    }
}

// MARK: - Defaults

enum ContextMeterDefaults {
    static let thresholdCompressionResistance = NSLayoutConstraint.Priority.defaultLow
    /// Half a point: layout rounds to the backing grid, which is not a cut.
    static let truncationTolerance: CGFloat = 0.5
    static let amountCompressionResistance = NSLayoutConstraint.Priority(
        NSLayoutConstraint.Priority.defaultLow.rawValue - 1
    )

    /// The width a meter offers where its container does not decide — a gallery column, a
    /// popover — about the width of the Info panel's text column.
    static let naturalWidth: CGFloat = 280
}
