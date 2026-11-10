import AppKit

// MARK: - Settings Feature Summary

/// What a feature row says before it is opened: its tile, its name and one line, and its badge —
/// beside the words while both fit, and under them when they do not.
///
/// The same choice `SettingsAdaptiveControlRow` makes for a control, made for the badge: in a
/// 420-point pane the tile, the badge, the "?" and the switch left the words fifty points, so the
/// name truncated to "This…" and its one line ran down the card a word at a time. The badge is
/// the one member that can move without leaving the row it belongs to, so it drops under the
/// words and the switch keeps the trailing edge every row's switch is on.
///
/// It turns one run rather than moving the badge between two: a view handed to another stack in
/// the middle of a layout pass keeps the frame it had in the old one until a later pass, while a
/// run that changes orientation is laid out again at once — the way the adaptive row does it. The
/// summary's width is the disclosure's, which the card and the controls beside it decide, so the
/// badge's place cannot feed back into the width it was chosen for. Structural only: it draws
/// nothing and chooses no styling.
final class SettingsFeatureSummary: NSView {

    // MARK: - Properties

    private let row = NSStackView()
    /// The words and the badge: across while both fit, down when they do not.
    private let run = NSStackView()
    private let badge: NSView?
    private let wordsSpanTheRun: NSLayoutConstraint
    /// Whether the badge stands under the words rather than beside them.
    private(set) var isBadgeUnderWords = false

    // MARK: - Initialization

    init(tile: NSView, words: NSView, badge: NSView?) {
        self.badge = badge
        wordsSpanTheRun = words.widthAnchor.constraint(equalTo: run.widthAnchor)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        run.distribution = .fill
        run.translatesAutoresizingMaskIntoConstraints = false
        run.setHuggingPriority(.defaultLow, for: .horizontal)
        run.addArrangedSubview(words)
        if let badge { run.addArrangedSubview(badge) }

        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = Design.Spacing.medium
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addArrangedSubview(tile)
        row.addArrangedSubview(run)
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        arrange(badgeUnderWords: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Layout

    /// The narrowest this summary can be with the badge beside words that keep the readable
    /// floor every settings row keeps.
    var besideWidth: CGFloat {
        guard let badge else { return 0 }
        return ThemedIconTile.Layout.side + Design.Spacing.medium * 2
            + SettingsAdaptiveControlMetrics.minimumTextWidth + badge.intrinsicContentSize.width
    }

    override func layout() {
        // A summary not yet given a width has nothing to decide with.
        if bounds.width > 0, badge != nil {
            let under = bounds.width < besideWidth
            if under != isBadgeUnderWords {
                arrange(badgeUnderWords: under)
                needsLayout = true
            }
        }
        super.layout()
    }

    /// Down, the words take the run's width and the badge sits under their first edge; across,
    /// the words take what the badge leaves. The span is made only once the vertical run's own
    /// constraints exist, and dropped before it turns back, for the reason
    /// `SettingsAdaptiveControlRow.arrange(stacked:)` gives.
    private func arrange(badgeUnderWords under: Bool) {
        isBadgeUnderWords = under
        if under {
            run.orientation = .vertical
            run.alignment = .leading
            run.spacing = Design.Spacing.tight
            run.updateConstraintsForSubtreeIfNeeded()
            wordsSpanTheRun.isActive = true
        } else {
            wordsSpanTheRun.isActive = false
            run.orientation = .horizontal
            run.alignment = .centerY
            run.spacing = Design.Spacing.medium
        }
    }
}
