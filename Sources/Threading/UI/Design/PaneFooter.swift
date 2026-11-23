import AppKit

/// Where a band measures its margins from.
///
/// The platform's clearance is stated per *edge*, not per point: a view spanning the sidebar's
/// full width is told to keep clear of the window's curve and of the controls floating over the
/// column, whether or not the band's own content comes anywhere near either. For a band that
/// does — one drawn hard against the window's corner — that is exactly right. For the sidebar's
/// two bands it is not: both sit a clear ten points inboard of the traffic lights above and the
/// curve below, and taking the clearance anyway indented the brand and Settings some eighty
/// points past the list they head and foot, so the column read as three columns.
public enum PaneBandMargin {
    /// The corner-adapted safe area. The default, and right wherever the band's ink can meet
    /// the window's curve or its floating controls.
    case cornerAdapted
    /// The band's own edges. For a band stacked directly above or below content that starts at
    /// the pane's edge, where the platform's clearance would indent the chrome away from the
    /// column it belongs to.
    case paneEdge
}

/// Columns a band's two outermost controls stand on instead of its margins: the sidebar's, so its
/// brand, Settings and band icons line up with the marks, titles and status of the list between
/// the two bands. Measured from the edges of the band's content guide — the band's own edges
/// under `.paneEdge`, which is what the sidebar's bands use.
public struct PaneBandColumns: Equatable {
    /// From the leading edge to the centre of the leading control's mark.
    public var leadingMarkCentre: CGFloat
    /// From the trailing edge to the centre of the trailing control.
    public var trailingCentre: CGFloat
    /// The air between the trailing controls, when the content's own controls state one — a
    /// row's hover pair — so the band's second icon stands on that pair's second column too.
    /// Nil keeps the band's own spacing.
    public var trailingSpacing: CGFloat?

    public init(leadingMarkCentre: CGFloat, trailingCentre: CGFloat, trailingSpacing: CGFloat? = nil) {
        self.leadingMarkCentre = leadingMarkCentre
        self.trailingCentre = trailingCentre
        self.trailingSpacing = trailingSpacing
    }
}

/// A control whose mark is not its frame's centre — a titled button's glyph, the brand's logo —
/// says where its mark's centre sits, from its own leading edge.
@MainActor
public protocol PaneBandColumnMarking: NSView {
    var columnMarkCentreOffset: CGFloat { get }
}

extension ThemedButton: PaneBandColumnMarking {}

/// The two constraints that hold a band's runs to its edges, and the margin each states when no
/// columns are given. Shared by the header and the footer so both answer `PaneBandColumns` alike.
@MainActor
struct PaneBandOuterConstraints {
    typealias Outer = (view: NSView, constraint: NSLayoutConstraint, marginConstant: CGFloat)

    var leading: Outer?
    var trailing: Outer?
    /// Between the trailing controls, with the spacing each states by default.
    var trailingSiblings: [(constraint: NSLayoutConstraint, spacing: CGFloat)] = []

    func align(to columns: PaneBandColumns?) {
        for sibling in trailingSiblings {
            sibling.constraint.constant = columns?.trailingSpacing ?? sibling.spacing
        }
        if let leading {
            leading.constraint.constant = columns.map {
                $0.leadingMarkCentre - Self.markCentre(of: leading.view)
            } ?? leading.marginConstant
        }
        if let trailing {
            trailing.constraint.constant = columns.map {
                -($0.trailingCentre - Self.halfWidth(of: trailing.view))
            } ?? trailing.marginConstant
        }
    }

    private static func markCentre(of view: NSView) -> CGFloat {
        (view as? PaneBandColumnMarking)?.columnMarkCentreOffset ?? halfWidth(of: view)
    }

    private static func halfWidth(of view: NSView) -> CGFloat {
        let width = view.intrinsicContentSize.width
        return (width == NSView.noIntrinsicMetric ? view.fittingSize.width : width) / 2
    }
}

/// What the footer's outer margin aligns when its first or last control carries internal
/// padding. Textual chrome normally aligns the visible title or glyph; a filled call-to-action
/// aligns its plate so the coloured surface itself keeps clear of the pane edge.
public enum PaneFooterOuterEdgeAlignment: Equatable {
    case visibleContent
    case controlFrame
}

/// The bottom band of a pane: a hairline above, its controls centred in the band, leading
/// actions at one edge and trailing ones at the other.
///
/// The band's whole geometry is stated here so a footer is correct out of the box rather than
/// re-derived per pane — the height, the edge-to-edge rule, the insets, and two decisions that
/// each pane got subtly wrong when it made them itself:
///
/// - **Insets are measured from the corner-adapted region, not the frame.** A pane flush to the
///   window meets the window's rounded bottom corner, and a margin equal on both sides reads
///   unbalanced there: one edge is a straight divider, the other a curve eating into the
///   margin. On macOS 26 the content aligns to
///   `layoutGuide(for: .safeArea(cornerAdaptation: .horizontal))`, which reports clearance only
///   for edges that actually abut a curve — measured for the sidebar's band: 16pt at the window
///   corner, zero at the divider — so "equal spacing" is measured from the region the eye reads
///   as usable. A pane that sits against another pane gets no phantom inset, automatically.
/// - **Controls align by visible content by default.** The outermost view on each side is pulled
///   out by its `OpticalInsetProviding` padding, so a plain button's glyph lands exactly on the
///   stated margin instead of its invisible hover surface doing so. A footer ending in a filled
///   action can opt into control-frame alignment so its plate, rather than its title, keeps that
///   margin. Views that state no padding are identical under both rules.
///
/// The footer draws nothing itself — the hairline is a `SeparatorView`, and the ground beneath
/// is the pane's own. Hosts pin leading, trailing and bottom; the band supplies its height.
public final class PaneFooterView: NSView {

    // MARK: - Geometry

    private enum Layout {
        /// Ink-to-edge distance, measured from the corner-adapted content region.
        static let contentInset: CGFloat = Design.Spacing.inset
        /// Between sibling controls on the same side.
        static let itemSpacing: CGFloat = Design.Spacing.small
    }

    // MARK: - Properties

    /// The region the content insets from: the corner-adapted safe area where the platform can
    /// state one and the band asks for it, the band's own edges otherwise. Exposed so a test can
    /// assert the margin against what the content is actually measured from.
    private let margin: PaneBandMargin
    private let outerEdgeAlignment: PaneFooterOuterEdgeAlignment
    private var outer = PaneBandOuterConstraints()
    private var alignedColumns: PaneBandColumns?
    public private(set) lazy var contentGuide: NSLayoutGuide = makeContentGuide(margin)

    private let separator = SeparatorView()

    // MARK: - Initialization

    /// Both arrays run leading-to-trailing; the first leading view and the last trailing view
    /// touch their margins and are the ones aligned by ink. `compressing` explicitly names the
    /// one member whose content gives way if the two runs no longer fit. A pane's content must
    /// not overrule the holding priority of the split item that owns its width; leaving this nil
    /// is appropriate only when the footer's intrinsic width is itself a real minimum.
    public init(
        leading: [NSView] = [],
        trailing: [NSView] = [],
        compressing: NSView? = nil,
        margin: PaneBandMargin = .cornerAdapted,
        outerEdgeAlignment: PaneFooterOuterEdgeAlignment = .visibleContent
    ) {
        self.margin = margin
        self.outerEdgeAlignment = outerEdgeAlignment
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: Design.Size.footerHeight).isActive = true
        _ = contentGuide
        installSeparator()
        install(leading: leading, trailing: trailing, compressing: compressing)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Private Methods

    private func makeContentGuide(_ margin: PaneBandMargin) -> NSLayoutGuide {
        if #available(macOS 26.0, *), margin == .cornerAdapted {
            return layoutGuide(for: .safeArea(cornerAdaptation: .horizontal))
        }
        let guide = NSLayoutGuide()
        addLayoutGuide(guide)
        NSLayoutConstraint.activate([
            guide.leadingAnchor.constraint(equalTo: leadingAnchor),
            guide.trailingAnchor.constraint(equalTo: trailingAnchor),
            guide.topAnchor.constraint(equalTo: topAnchor),
            guide.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        return guide
    }

    private func installSeparator() {
        addSubview(separator)
        NSLayoutConstraint.activate([
            // Edge to edge: the rule is the pane's own fold, and a rule that stops short of
            // the pane it divides reads as a stray line rather than as a boundary.
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.topAnchor.constraint(equalTo: topAnchor)
        ])
    }

    private func install(
        leading: [NSView],
        trailing: [NSView],
        compressing: NSView?
    ) {
        // One text line per band: controls are centred, and loose text sits on the first
        // titled control's baseline rather than on its own centre — two point sizes centred
        // never share one. See `PaneBandTextAlignment` for the rule and the marks that wore
        // the bug. Every view is mounted before any is constrained: the scope band's label
        // *leads* the control whose line it joins, and a baseline constraint activated
        // against a view not yet in the hierarchy has no common ancestor to hang from.
        let baselineAnchor = PaneBandTextAlignment.anchor(among: leading + trailing)
        for view in leading + trailing {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        if let compressing {
            precondition(
                (leading + trailing).contains { $0 === compressing },
                "PaneFooterView can only compress a member installed in the footer"
            )
            // This member may truncate inside the width the pane owns; it may not make the
            // pane wider. Priority 1 is intentional rather than merely `.defaultLow`: a plain
            // terminal split item holds at 250 and the protected side panes hold at 260, so
            // either would lose to an ordinary control's 750 unless the footer yielded first.
            compressing.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        }
        for view in leading + trailing {
            if let baselineAnchor, PaneBandTextAlignment.joins(view, anchoredBy: baselineAnchor) {
                view.firstBaselineAnchor.constraint(
                    equalTo: baselineAnchor.firstBaselineAnchor
                ).isActive = true
                continue
            }
            // Centred in the band rather than pinned to the bottom, so the air above the row
            // and the air below it are the same air — and both are the band's, stated once.
            view.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }

        if let first = leading.first {
            let margin = Layout.contentInset - opticalInset(of: first)
            let constraint = first.leadingAnchor.constraint(
                equalTo: contentGuide.leadingAnchor,
                constant: margin
            )
            constraint.isActive = true
            outer.leading = (first, constraint, margin)
        }
        for (previous, next) in zip(leading, leading.dropFirst()) {
            next.leadingAnchor.constraint(
                equalTo: previous.trailingAnchor,
                constant: Layout.itemSpacing
            ).isActive = true
        }

        if let last = trailing.last {
            let margin = -(Layout.contentInset - opticalInset(of: last))
            let constraint = last.trailingAnchor.constraint(
                equalTo: contentGuide.trailingAnchor,
                constant: margin
            )
            constraint.isActive = true
            outer.trailing = (last, constraint, margin)
        }
        for (previous, next) in zip(trailing, trailing.dropFirst()) {
            let constraint = next.leadingAnchor.constraint(
                equalTo: previous.trailingAnchor,
                constant: Layout.itemSpacing
            )
            constraint.isActive = true
            outer.trailingSiblings.append((constraint, Layout.itemSpacing))
        }

        // The two runs must not meet — the header's rule, mirrored. When a host can become
        // narrower than the runs' intrinsic measure it names the member that owns that squeeze
        // through `compressing`; the other controls keep their readable widths.
        if let lastLeading = leading.last, let firstTrailing = trailing.first {
            lastLeading.trailingAnchor.constraint(
                lessThanOrEqualTo: firstTrailing.leadingAnchor,
                constant: -Layout.itemSpacing
            ).isActive = true
        }
    }

    /// Stands the first leading control's mark and the last trailing control on `columns`
    /// instead of on the band's margins; nil returns them to the margins. The controls between
    /// keep their spacing from these two.
    public func alignOuterControls(to columns: PaneBandColumns?) {
        guard columns != alignedColumns else { return }
        alignedColumns = columns
        outer.align(to: columns)
    }

    private func opticalInset(of view: NSView) -> CGFloat {
        guard outerEdgeAlignment == .visibleContent else { return 0 }
        return (view as? OpticalInsetProviding)?.opticalHorizontalInset ?? 0
    }
}
