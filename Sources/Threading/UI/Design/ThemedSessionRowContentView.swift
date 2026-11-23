import AppKit

/// The native icon and title of a sidebar session row. The host cell owns selection,
/// activity, actions and extension resolution; this is the default content that an extension
/// may replace. Linux mounts this same stack for visible saved sessions.
final class ThemedSessionRowContentView: NSStackView {
    let nativeIdentityContent = NSView()
    let iconView = GlyphView()
    let titleLabel = MorphingTitleLabel()
    private(set) var accountChipView: NSImageView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setTitle(_ title: String, animated: Bool = false) {
        titleLabel.setStringValue(title, animated: animated)
    }

    /// Sets the title in the design system's emphasis of its own face — the weight a search match
    /// takes, at the same size so the line does not move — for a session that wants its reader:
    /// waiting on an answer, or finished while it was off screen. Weight, as Mail and Slack mark
    /// what is unread, so the eye finds those rows among hundreds without reaching for the dot
    /// at the far end of the line. A role rather than a font, so a theme's typeface and a live
    /// theme switch are answered like every other label's.
    func setTitleEmphasized(_ emphasized: Bool) {
        guard emphasized != isTitleEmphasized else { return }
        isTitleEmphasized = emphasized
        titleLabel.applyFont(emphasized ? Self.titleRole.emphasized : Self.titleRole)
    }

    private(set) var isTitleEmphasized = false
    private static let titleRole: Design.FontRole = .controlRegular

    func setIcon(_ image: NSImage?) {
        guard iconView.image !== image else { return }
        iconView.image = image
    }

    /// The alternate-account mark rides the provider mark rather than taking another slot.
    /// Rows without one never create its image view or constraints.
    func accountChipViewForPresentation(size: CGFloat, cornerOverhang: CGFloat) -> NSImageView {
        if let accountChipView { return accountChipView }

        let chip = NSImageView()
        chip.imageScaling = .scaleProportionallyDown
        chip.translatesAutoresizingMaskIntoConstraints = false
        chip.setAccessibilityIdentifier("sidebar.session.account")
        nativeIdentityContent.addSubview(chip)
        NSLayoutConstraint.activate([
            chip.widthAnchor.constraint(equalToConstant: size),
            chip.heightAnchor.constraint(equalToConstant: size),
            chip.trailingAnchor.constraint(equalTo: iconView.trailingAnchor,
                                           constant: cornerOverhang),
            chip.bottomAnchor.constraint(equalTo: iconView.bottomAnchor,
                                         constant: cornerOverhang)
        ])
        accountChipView = chip
        return chip
    }

    #if os(Linux)
    /// The diagnostic shell's fixed palette is supplied by its Design boundary. Mac rows
    /// continue to resolve live theme and selection ink from their table cell.
    func setSelection(_ selected: Bool, dormant: Bool = false, on ground: NSColor? = nil) {
        let face = ground ?? (selected ? Design.Surface.selectionFill : Design.Surface.background)
        let ink = Design.Text.on(face)
        titleLabel.textColor = dormant && !selected ? ink.secondary : ink.label
        iconView.tint = selected
            ? ink.label
            : (dormant ? ink.tertiary : ink.secondary)
        iconView.alphaValue = dormant && iconView.image?.isTemplate == false
            ? SidebarRowDefaults.dormantBrandAlpha : 1
    }
    #endif

    private func setup() {
        orientation = .horizontal
        alignment = .centerY
        spacing = SidebarRowDefaults.horizontalSpacing
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityIdentifier("sidebar.session.default-content")
        setContentHuggingPriority(SidebarRowDefaults.stretchableHugging, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        iconView.slot = NSSize(width: SidebarRowDefaults.iconSlotWidth, height: SidebarRowDefaults.iconSlotWidth)
        iconView.contrastGround = { [weak self] in self?.resolvedGround() ?? Design.Surface.background }
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.setAccessibilityElement(true)
        iconView.setAccessibilityRole(.image)
        iconView.setAccessibilityIdentifier("sidebar.session.identity")

        nativeIdentityContent.translatesAutoresizingMaskIntoConstraints = false
        nativeIdentityContent.addSubview(iconView)
        nativeIdentityContent.setAccessibilityIdentifier("sidebar.session.identity.default-content")
        NSLayoutConstraint.activate([
            nativeIdentityContent.widthAnchor.constraint(
                equalToConstant: SidebarRowDefaults.iconSlotWidth),
            nativeIdentityContent.heightAnchor.constraint(
                equalToConstant: SidebarRowDefaults.iconSlotWidth),
            iconView.topAnchor.constraint(equalTo: nativeIdentityContent.topAnchor),
            iconView.bottomAnchor.constraint(equalTo: nativeIdentityContent.bottomAnchor),
            iconView.leadingAnchor.constraint(equalTo: nativeIdentityContent.leadingAnchor),
            iconView.trailingAnchor.constraint(equalTo: nativeIdentityContent.trailingAnchor)
        ])

        titleLabel.applyFont(Self.titleRole)
        titleLabel.setAccessibilityIdentifier("sidebar.session.title")
        titleLabel.setContentHuggingPriority(SidebarRowDefaults.stretchableHugging,
                                             for: .horizontal)

        addArrangedSubview(nativeIdentityContent)
        addArrangedSubview(titleLabel)
    }
}
