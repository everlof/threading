import AppKit

enum SidebarBrandLayout {
    /// The logo slot, sized to the band it lives in.
    ///
    /// 24 rather than 20: the mark is six strands and a hexagonal rim inside its own box,
    /// so it carries more detail per point than an SF Symbol does, and at 20 its strokes
    /// came out barely a point wide — thin enough that the whole thing read as soft even
    /// once it was rasterising at the right scale. Four points is the difference between
    /// a logo and a smudge, and the band has the room.
    static let logoSide = SidebarDefaults.brandLogoSide
}

/// One brand row arrangement for both hosts. Theme-specific artwork is supplied as optional
/// leaves; the mark and wordmark keep their shared order, spacing and edge constraints.
@MainActor
final class SidebarBrandContentView: NSStackView {
    /// The views the wordmark follows — the mark, or a theme's logo in its place.
    private let marks: [NSView]

    init(mark: NSView, wordmark: NSView, customLogo: NSView? = nil,
         workloadAnalyzer: NSView? = nil, audioAnalyzer: NSView? = nil) {
        marks = [mark] + (customLogo.map { [$0] } ?? [])
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = Design.Spacing.small
        translatesAutoresizingMaskIntoConstraints = false
        addArrangedSubview(mark)
        if let customLogo { addArrangedSubview(customLogo) }
        addArrangedSubview(wordmark)
        if let workloadAnalyzer { addArrangedSubview(workloadAnalyzer) }
        if let audioAnalyzer { addArrangedSubview(audioAnalyzer) }
        NSLayoutConstraint.activate([
            mark.widthAnchor.constraint(equalToConstant: SidebarBrandLayout.logoSide),
            mark.heightAnchor.constraint(equalToConstant: SidebarBrandLayout.logoSide)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The air between the mark and the wordmark — set by a host that stands the wordmark on a
    /// text column shared with the content below (`SidebarBrandView.alignWordmark`).
    func setWordmarkGap(_ gap: CGFloat) {
        for mark in marks { setCustomSpacing(gap, after: mark) }
    }

    func mount(in host: NSView) {
        host.addSubview(self)
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: host.leadingAnchor),
            trailingAnchor.constraint(lessThanOrEqualTo: host.trailingAnchor),
            topAnchor.constraint(equalTo: host.topAnchor),
            bottomAnchor.constraint(equalTo: host.bottomAnchor)
        ])
    }
}

// MARK: - Sidebar Brand View

/// The brand row at the sidebar's top: the Threading mark beside the app's name — unless the
/// current theme's `SidebarStyle.Brand` says otherwise, in which case it is whatever that
/// says: another logo, another name, another face, or a logo standing alone.
///
/// Self-wired to `AppThemeDidChange` the way `SidebarBackdropView` is, and for the same
/// reason: a brand row still wearing the previous chrome's wordmark is invisible from every
/// call site. The wordmark is a `MorphingTitleLabel`, so a theme switch that renames the row
/// morphs it — the same character-by-character transition every session title makes, which is
/// what makes changing chromes feel like the app changing clothes rather than flickering.
///
/// A spectrum material replaces those identity pixels with the app-wide workload analyzer. The
/// selection is thematic, but the facts remain host-owned: exact working count, recent semantic
/// activity, and whether any worker is at the top of its provider's effort ladder.
///
/// One accessibility element. Every child is decorative; the row reads as the brand in ordinary
/// materials and states the workload in a spectrum material.
final class SidebarBrandView: NSView, ThemedComponent, PaneBandColumnMarking {

    // MARK: - Properties

    /// Weave is the compact treatment: its dots stay on the actual shield and thread paths,
    /// so the 24pt mark remains recognisable while the whole row is under the pointer.
    private let mark = ThreadingMarkView(frame: .zero)
    private let wordmark = MorphingTitleLabel()
    #if os(Linux)
    private lazy var stack = SidebarBrandContentView(mark: mark, wordmark: wordmark)
    #else
    /// A theme-supplied logo — still, or moving and fizzing when the theme states motion.
    private let customLogo = ThemeLogoView()
    private let workloadAnalyzer = AgentWorkloadAnalyzerView()
    private let audioAnalyzer = AudioSpectrumView()
    private lazy var stack = SidebarBrandContentView(
        mark: mark, wordmark: wordmark, customLogo: customLogo,
        workloadAnalyzer: workloadAnalyzer, audioAnalyzer: audioAnalyzer)
    private let appEvents = AppEventObservations()
    private var pointerTracking: NSTrackingArea?
    private var workloadIntensity = AgentWorkloadMonitor.shared.intensity

    /// What the row currently shows, kept so a theme change that moves nothing skips the
    /// morph — `AppThemeDidChange` also fires for font-override sweeps, and a wordmark that
    /// re-morphs its own unchanged name on those reads as a tic.
    private var shownTitle: String?
    #endif

    // MARK: - Columns

    /// The logo leads the row at the mark's fixed side, so its centre is half that in.
    var columnMarkCentreOffset: CGFloat { SidebarBrandLayout.logoSide / 2 }

    /// Puts the wordmark on `textColumn` when the logo is centred on `markCentre`, both measured
    /// from the band's leading edge — the list's mark and title columns, so the brand reads as
    /// the column's first row. Never tighter than a hairline: a theme's wider column keeps air.
    func alignWordmark(toTextColumn textColumn: CGFloat, markCentre: CGFloat) {
        let gap = textColumn - markCentre - SidebarBrandLayout.logoSide / 2
        stack.setWordmarkGap(max(Design.Spacing.hairline, gap))
    }

    // MARK: - Initialization

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false

        #if !os(Linux)
        mark.particleMotion = .weave
        #endif
        stack.mount(in: self)

        #if !os(Linux)
        NSLayoutConstraint.activate([
            customLogo.widthAnchor.constraint(equalToConstant: SidebarBrandLayout.logoSide),
            customLogo.heightAnchor.constraint(equalToConstant: SidebarBrandLayout.logoSide),
            workloadAnalyzer.widthAnchor.constraint(equalToConstant: Design.WorkloadAnalyzer.size.width),
            workloadAnalyzer.heightAnchor.constraint(equalToConstant: Design.WorkloadAnalyzer.size.height),
            audioAnalyzer.widthAnchor.constraint(equalToConstant: Design.AudioSpectrum.size.width),
            audioAnalyzer.heightAnchor.constraint(equalToConstant: Design.AudioSpectrum.size.height)
        ])
        #endif

        mark.setAccessibilityElement(false)
        #if !os(Linux)
        customLogo.setAccessibilityElement(false)
        audioAnalyzer.setAccessibilityElement(false)
        #endif
        wordmark.setAccessibilityElement(false)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)

        #if os(Linux)
        wordmark.font = SidebarAppearance.brandFont
        // localization-ignore: Threading is the product trademark.
        wordmark.setStringValue("Threading", animated: false)
        wordmark.useAutomaticTextColor()
        wordmark.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        // localization-ignore: Threading is the product trademark.
        setAccessibilityLabel("Threading")
        #else
        configure(animated: false)

        appEvents.observe(AppThemeDidChange.self) { [weak self] _ in
            self?.configure(animated: true)
        }
        appEvents.observe(AgentIntensityDidChange.self) { [weak self] event in
            guard let self else { return }
            self.workloadIntensity = event.intensity
            self.customLogo.setWorkingIntensity(Self.logoIntensity(event.intensity))
            self.updateAccessibility()
        }
        appEvents.observe(AudioSpectrumDidChange.self) { [weak self] _ in self?.updateAccessibility() }
        #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    #if !os(Linux)
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // An adaptive theme may state different brands per appearance; a light/dark flip is
        // a brand change the theme notification never fires for.
        configure(animated: false)
    }

    // MARK: - Pointer

    /// The whole row is the target, not the logo alone: a 24pt mark is a hard thing to put a
    /// pointer on deliberately, and the name beside it is part of the same signature. The
    /// tracking area is rebuilt on every layout because the row's width follows the sidebar's.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTracking {
            removeTrackingArea(pointerTracking)
        }
        let tracking = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(tracking)
        pointerTracking = tracking
    }

    override func mouseEntered(with event: NSEvent) {
        guard workloadAnalyzer.isHidden, audioAnalyzer.isHidden else { return }
        mark.setHovered(true)
        customLogo.setHovered(true)
    }

    override func mouseExited(with event: NSEvent) {
        guard workloadAnalyzer.isHidden, audioAnalyzer.isHidden else { return }
        mark.setHovered(false)
        customLogo.setHovered(false)
    }

    /// The press turns the mark and does nothing else. The brand is a signature, not a control:
    /// it names the window rather than opening anything, and a logo that acknowledges being
    /// pressed is the whole of what was asked of it.
    override func mouseDown(with event: NSEvent) {
        guard workloadAnalyzer.isHidden, audioAnalyzer.isHidden else { return }
        if customLogo.isHidden {
            mark.playPress()
        } else {
            customLogo.playPress()
        }
    }

    // MARK: - Public Methods

    /// A stable held-hover frame for the product-shell evidence catalogue. Pointer interaction
    /// still owns production state; this only lets a render show the real 24pt mark after its
    /// dwell without racing Core Animation's clock.
    func setHoverPresentation(weavePhase: CGFloat, heldHoverPhase: CGFloat) {
        mark.setParticlePresentation(
            phase: weavePhase,
            heldHoverPhase: heldHoverPhase
        )
    }

    /// The launch flourish: the mark stitches itself in while the wordmark fades up under it.
    /// One-shot, host-invoked, and a no-op under Reduce Motion — the reduced launch is the
    /// finished row simply being there.
    func playLaunchAnimation() {
        guard workloadAnalyzer.isHidden, audioAnalyzer.isHidden, !Design.Motion.reducesMotion else { return }

        if customLogo.isHidden {
            mark.playDrawIn()
        } else {
            customLogo.playLaunch()
        }

        wordmark.alphaValue = 0
        let delay = Design.Motion.brandOutlineDraw * 0.4
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Design.Motion.brandStrandDraw
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                self.wordmark.animator().alphaValue = 1
            }
        }
    }

    // MARK: - Private Methods

    override func accessibilityValue() -> Any? {
        if !audioAnalyzer.isHidden { return audioAnalyzer.accessibilityValue() }
        return super.accessibilityValue()
    }

    private func configure(animated: Bool) {
        let brand = SidebarAppearance.brand(for: effectiveAppearance)
        let analyzer = brand.analyzer ?? (Design.Chart.style == .spectrum ? .workload : nil)
        let showsWorkloadAnalyzer = analyzer == .workload

        workloadAnalyzer.setPresented(showsWorkloadAnalyzer)
        audioAnalyzer.setPresented(analyzer == .audio)

        if analyzer != nil {
            mark.isHidden = true
            mark.setHovered(false)
            customLogo.isHidden = true
            customLogo.configure(image: nil, motion: nil)
            wordmark.isHidden = true
            updateAccessibility()
            return
        }

        switch brand.logo {
        case .mark:
            mark.isHidden = false
            customLogo.isHidden = true
            customLogo.configure(image: nil, motion: nil)
        case .image(let image):
            mark.isHidden = true
            customLogo.isHidden = false
            customLogo.configure(image: image, motion: brand.motion)
            customLogo.setWorkingIntensity(Self.logoIntensity(workloadIntensity))
        case .hidden:
            mark.isHidden = true
            customLogo.isHidden = true
            customLogo.configure(image: nil, motion: nil)
        }
        // The mark reads its ink per draw; a band arriving or leaving is a new answer.
        mark.needsDisplay = true

        wordmark.isHidden = brand.title == nil
        wordmark.applyFont(brand.titleRole)
        // A stated ink — the title's own colour, or the band's — is re-read on every draw
        // through the provider, so a live switch lands without this row restating it.
        if brand.titleColor != nil {
            wordmark.setTextColor {
                SidebarAppearance.brand(for: NSAppearance.currentDrawing()).titleColor
                    ?? Design.Text.label
            }
        } else {
            wordmark.setTextColor { Design.Text.label }
        }
        if let title = brand.title, title != shownTitle {
            wordmark.setStringValue(title, animated: animated && shownTitle != nil)
        }
        shownTitle = brand.title

        // The row is the brand whichever parts of it are drawn.
        setAccessibilityLabel(brand.title ?? AppInfo.name)
        setAccessibilityValue(nil)
        toolTip = nil
    }

    /// How busy the agents are as one 0…1 reading — the same envelope the workload analyzer
    /// draws, read at the moment it was reported.
    private static func logoIntensity(_ intensity: AgentIntensity) -> Double {
        intensity.level(at: intensity.measuredAt)
    }

    private func updateAccessibility() {
        if !audioAnalyzer.isHidden {
            setAccessibilityLabel(L10n.string("Audio spectrum"))
            setAccessibilityValue(audioAnalyzer.accessibilityValue())
            toolTip = L10n.string("Live audio spectrum")
            return
        }
        guard !workloadAnalyzer.isHidden else { return }

        let count = workloadIntensity.workload.workingCount
        let countSummary: String
        switch count {
        case 0:
            countSummary = L10n.string("No agents working")
        case 1:
            countSummary = L10n.string("One agent working")
        default:
            countSummary = L10n.format("%lld agents working", Int64(count))
        }
        let summary = workloadIntensity.workload.anyAtTopEffort
            ? L10n.format("%@, top effort active", countSummary)
            : countSummary

        setAccessibilityLabel(AppInfo.name)
        setAccessibilityValue(summary)
        toolTip = summary
    }
    #endif
}
