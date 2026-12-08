import AppKit
import ImageIO
import ThreadingExtensionKit
import ThinkingOrbs
import ThreadingUsage

/// A live catalogue of the application's design-system components.
///
/// Theme selection is intentionally app-wide, matching the real setting. Appearance is scoped
/// to this window, so a light theme under dark AppKit chrome (and the reverse) can be inspected
/// without disturbing the main window.
final class ComponentGalleryWindowController: ThemedWindowController {

    private enum Defaults {
        static let frameName = "ThreadingComponentGalleryWindowFrame"
        static let size = NSSize(width: 1_020, height: 780)
        static let minimumSize = NSSize(width: 780, height: 580)
    }

    /// Stated rather than left to a defaulted parameter: an argument-less call prefers the
    /// `init()` every `NSWindowController` inherits over a defaulted one, and that builds no
    /// window — the Component Gallery menu item opened nothing.
    convenience init() {
        self.init(initialGreeting: nil)
    }

    convenience init(initialGreeting: String?) {
        let content = ComponentGalleryViewController(initialGreeting: initialGreeting)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Defaults.size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.string("Component Gallery")
        window.minSize = Defaults.minimumSize
        window.isReleasedWhenClosed = false
        window.contentViewController = content

        self.init(window: window)

        if !window.setFrameUsingName(Defaults.frameName) {
            // Installing a content controller replaces the content rect with its fitting size.
            // Restore the intended first-open size afterwards, as the main window does.
            window.setContentSize(Defaults.size)
            window.center()
        }
        window.setFrameAutosaveName(Defaults.frameName)
        window.delegate = self
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
    }
}

/// The gallery's Mermaid story reads a real file, as the Attachments pane does.
private enum MermaidGallerySample {
    static let fileName = "threading-component-gallery.mmd"
    static let source = """
    graph LR
      Agent["Agent"] -->|writes| File["architecture.mmd"]
      File --> Pane["Attachments"]
      Pane --> Reader["Mermaid reader"]
      Reader -->|Diagram| Canvas["Offline canvas"]
      Reader -->|Source| Text["Read-only source"]
    """
}

extension ComponentGalleryWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        (contentViewController as? ComponentGalleryViewController)?
            .stopExtensionProcess()
    }
}

// MARK: - Gallery

@MainActor
final class ComponentGalleryViewController: NSViewController {

    enum AppearanceMode: String, CaseIterable {
        case light = "Light"
        case dark = "Dark"

        var appearance: NSAppearance? {
            NSAppearance(named: self == .dark ? .darkAqua : .aqua)
        }

        var localizedName: String {
            switch self {
            case .light: L10n.string("Light")
            case .dark: L10n.string("Dark")
            }
        }
    }

    /// The concrete visual vocabulary represented by the gallery.
    ///
    /// Keeping this explicit makes additions reviewable and gives the tests one place to detect
    /// a story silently disappearing during a refactor.
    static let componentNames: Set<String> = [
        "AudioSpectrumView",
        "ConsequenceListView",
        "FactSheetView",
        "SettingsFeatureView",
        "SettingsFormSection",
        "SettingsProposalCard",
        "SetupChecklistView",
        "ThemedIconTile",
        "ThemedStatusBadge",
        "ThemedTokenFlowView",
        "AnnotationSendBar",
        "KeyEquivalentScopeView",
        "AgentActivityBeamView",
        "AgentWorkSummaryView",
        "AgentWorkloadAnalyzerView",
        "BackdropOverlay",
        "BackdropThemedControl",
        "BrowserAnnotationEditor",
        "BrowserAnnotationOverlay",
        "BrowserAnnotationSurfaceView",
        "BrowserBaselineOverlay",
        "BrowserBaselineOverlayHandle",
        "BrowserDeviceToolbar",
        "BrowserFindBar",
        "BrowserViewportClipView",
        "ChipView",
        "ColorPairSpecimenView",
        "ConversationChoiceRow",
        "ConversationContextRailView",
        "ConversationVirtualRowHost",
        "DiffView",
        "PromptTextScrollView",
        "PromptTextView",
        "ThemedMenuRowView",
        "ThemedMenuSurfaceView",
        "ThemedMenuHeaderView",
        "ThemedProjectRowView",
        "ThemedSessionRowContentView",
        "ThemedTerminalRowContentView",
        "ConversationDecisionHeader",
        "ConversationHandoffView",
        "ConversationQuestionCard",
        "ConversationOutboxRailView",
        "ConversationOutboxRowView",
        "ConversationSearchWindowViewController",
        "ScheduledSessionPlaceholderView",
        "ScheduledMessageStripView",
        "ScheduledMessageRowView",
        "CompareInspectorView",
        "CodeContextPreviewView",
        "CommandPaletteViewController",
        "CompoundValueLabel",
        "ControlRowView",
        "DiffSkeletonView",
        "ExecutionAuditEventView",
        "FileActivityMapView",
        "GlyphView",
        "HostedServiceSignInButton",
        "HelpPopoverButton",
        "HoverPopoverScheduler",
        "HoverTrackingView",
        "ImageCompareCanvas",
        "ImageCompareView",
        "LimitEscapeStripView",
        "MediaInspectorCanvas",
        "MediaInspectorDocumentView",
        "MediaDocumentCanvasView",
        "MediaDocumentPlayerView",
        "MediaInspectorView",
        "MediaPlaybackOverlayView",
        "MermaidPreviewView",
        "MediaTransportView",
        "ModelEffortMatrixControl",
        "ModelEffortPickerContentView",
        "ModelEffortPickerViewController",
        "MorphingMultilineTitleLabel",
        "MorphingTitleLabel",
        "NativePluginPresentationBoundaryView",
        "NavigatorGridItemView",
        "PageTitleView",
        "PaneFoldDivider",
        "WorkspaceDockPreview",
        "PaneFooterView",
        "PaneHeaderView",
        "LaunchFailureView",
        "PaneNoticeView",
        "PanelListView",
        "PromptCompletionPresenter",
        "PromptView",
        "ProseLabel",
        "ProjectTextSearchPreviewViewController",
        "RevealHighlightView",
        "RunPlanDisclosureView",
        "SearchMatchLabel",
        "SearchResultRowView",
        "ScannableCodeView",
        "ScreenshotReportDropTargetView",
        "SemanticHierarchySceneView",
        "SemanticSceneView",
        "SeparatorView",
        "ShortcutRecorderView",
        "SidebarBackdropView",
        "SidebarBrandBandView",
        "SidebarBrandView",
        "SidebarEdgeRevealCoordinator",
        "SimulatorRecordingBadge",
        "SimulatorRecoveryView",
        "SimulatorScreenView",
        "SimulatorWorkspaceCanvas",
        "SimulatorHardwareControlsView",
        "SplitButtonView",
        "SplitIconButtonView",
        "StorageProposalOutlineView",
        "SubagentNavigatorRowView",
        "SubagentSummaryView",
        "SubagentTranscriptHeadingView",
        "SupervisionRowView",
        "SubmissionStatusView",
        "TerminalStatusBanner",
        "ThreadingMarkView",
        "ThemeLogoView",
        "ThemeMascotView",
        "SidebarMascotView",
        "ThemeWelcomeGroundView",
        "ThemeWelcomeMarkView",
        "ThemeWelcomeScrimView",
        "ThemeSwatchImage",
        "ThemeSwatchView",
        "ThemeTransitionOverlayView",
        "ThemedActionPopoverViewController",
        "ThemedButton",
        "ThemedAlert",
        "ThemedChartPlaceholderView",
        "ThemedCheckbox",
        "ThemedRadioButton",
        "ThemedClipView",
        "ThemedControl",
        "ThemedDisclosureRow",
        "ThemedDocumentTableView",
        "ThemedFileIconView",
        "ThemedFloatingGlyphView",
        "ThemedGroupedTableView",
        "ThemedOutlineView",
        "ThemedPopUp",
        "ThemedPopover",
        "ThemedPopoverChromeView",
        "ThemedProgressBar",
        "ThemedScroller",
        "ThemedScrollView",
        "ThemedScrubber",
        "ThemedSegmentedControl",
        "ThemedLedgerTableView",
        "ThemedSpinner",
        "ThemedSplitView",
        "ThemedStatusReceiptButton",
        "ThemedStickerBadge",
        "ThemedBarSparklineView",
        "ThemedStackedBandChartView",
        "ThemedTimeSeriesChartView",
        "ChartCardView",
        "ListSelectionStrength",
        "ThemedTableHeaderView",
        "ThemedTableRowView",
        "ThemedTableView",
        "ThemedTabItemView",
        "ThemedTabStripView",
        "ThemedTextField",
        "ThemedSearchField",
        "ThemedSecureField",
        "ThemedTextScrollView",
        "ThemedTextView",
        "ThemedToggle",
        "ThemedVirtualTableCell",
        "ThemedWarningMark",
        "ThemedSurface",
        "ThemedSurfaceView",
        "ThemeRedraw",
        "ThemedIconButton",
        "ThemedImagePreview",
        "ThemedMultilineTitleLabel",
        "AnnotatedImageView",
        "ImageAnnotationRailView",
        "ImageAnnotationPaneView",
        "ImageAnnotationReceiptView",
        "ImageAnnotationCountView",
        "ToastPresenter",
        "ToastView",
        "ControlButtonGroupView",
        "ToolbarButtonGroupView",
        "UsageDashboardView",
        "UsageLimitLegendView",
        "ContextMeterView",
        "UsageReadingLabel",
        "UniversalSearchOverlayViewController",
        "WorkspaceNavigatorPipelinePlaceholderView",
        "WorkspaceNavigatorPipelineResultsView",
        "WorkspaceNavigatorPipelineSearchBandView",
        "WorkspaceNavigatorPipelineTemplateView",
        "WorkingOrbView",
        "WindowBackdrop",
        "WindowChromeButton",
        "WindowCommandBandView",
        "WindowChromeFrameView",
        "WindowTitleBandView",
        "WorkroomPaneViewController",
        "WorkspaceNavigatorPipelinePlaceholderView",
        "WorkspaceNavigatorPipelineResultsView",
        "WorkspaceNavigatorPipelineSearchBandView",
        "WorkspaceNavigatorPipelineTemplateView"
    ]

    /// The toast story's presenter, retained so the button beside the pane can send a band into
    /// it more than once.
    private var toastPresenter: ToastPresenter?

    /// The notice story's pane, kept so the band can be put up and taken down after the pass
    /// that built it — the push it performs is the component, and a still one shows none of it.
    private var paneNoticeHost: NSView?
    private var paneNoticeHeaderBottom: NSLayoutYAxisAnchor?
    private var paneNoticeContent: NSView?
    private var paneNoticeContentTop: NSLayoutConstraint?
    private weak var galleryNotice: PaneNoticeView?

    private var galleryPopover: ThemedPopover?
    private let galleryCompletionPresenter = PromptCompletionPresenter()
    private var galleryCommandPalette: CommandPaletteViewController?
    private var galleryActionPopover: ThemedActionPopoverViewController?
    private var galleryModelEffortPicker: ModelEffortPickerViewController?
    private var gallerySearchDestinationControllers: [NSViewController] = []
    private var gallerySidebarEdgeRevealCoordinator: SidebarEdgeRevealCoordinator?

    /// The hover-policy story's demos, retained so their schedulers and popovers outlive the
    /// pass that built the section.
    private var hoverPolicyDemos: [GalleryHoverPolicyDemo] = []

    private let themePopUp = ThemedPopUp()
    /// The mark stories' views, retained so the replay control can reach them.
    private var markSamples: [ThreadingMarkView] = []
    private var particleMarkSamples: [ThreadingMarkView] = []
    private var themeLogoSample: ThemeLogoView?
    private var themeMascotSample: ThemeMascotView?
    private var welcomeScrimSample: ThemeWelcomeScrimView?
    private var themeLogoSampleHovered = false
    private var arrivalStage: ThemedSurfaceView?
    private let appearanceToggle = ThemedToggle()
    private let receiptLabel = NSTextField(
        labelWithString: L10n.string("Ready — interact with any story.")
    )
    private let spinner = ThemedSpinner()
    /// The submission story's line, retained so the three buttons beside it can re-state it.
    private let submissionStatus = SubmissionStatusView()
    private let workingOrbs = OrbState.allCases.map { WorkingOrbView(state: $0) }
    private let morphingTitle = MorphingTitleLabel()

    /// The block story's sample and which of the two values it is holding. Both values are the
    /// composer's own, because the transition this component exists for is that screen's: a
    /// greeting on one line against a manager's brief on three.
    private let morphingBlock = MorphingMultilineTitleLabel()
    private var morphingBlockShowsBrief = false
    /// Evidence supplies the initial sample; ordinary galleries still choose a fresh greeting.
    /// This does not change the interactive preview's subsequent random greetings.
    private let initialGreeting: String?

    /// The highlight story's field and the lines it marks, retained so typing re-marks them.
    /// A search's answer is the one thing here that cannot be shown at rest: the component's
    /// whole job is what a *query* does to a line, so the story hands the reader the query.
    private let matchQueryField = ThemedSearchField()
    private let matchSamples: [SearchMatchLabel] = [
        SearchMatchLabel(role: .body),
        SearchMatchLabel(role: .subheading, ink: { Design.Text.secondary }),
        SearchMatchLabel(role: .code(), ink: { Design.Text.quaternary })
    ]

    /// The result-row story's samples, re-marked by the same live query as `matchSamples`.
    private var resultRowSamples: [SearchResultRowView] = []
    /// The row the RevealHighlightView story flashes over.
    private weak var revealSampleRow: NSView?

    /// The tab strip's live model, so its story can be driven rather than looked at: closing
    /// and dragging mutate this and the strip re-renders from it, exactly as a host would.
    private let tabStrip = ThemedTabStripView(inkSource: .chrome)
    private var stripTabs: [(id: UUID, title: String, symbolName: String)] = [
        (UUID(), L10n.string("Terminal"), "terminal"),
        (UUID(), L10n.string("Browser"), "globe"),
        (UUID(), L10n.string("Review"), "plus.forwardslash.minus"),
        (UUID(), L10n.string("Activity"), "folder")
    ]
    private var stripActiveTabID: UUID?
    private let activityMapView = FileActivityMapView()
    private let galleryActivityBeam = AgentActivityBeamView()
    private let galleryUsageChart = ThemedTimeSeriesChartView()
    private let galleryStackedUsageChart = ThemedStackedBandChartView(frame: .zero)
    private let gallerySparkline = ThemedBarSparklineView(
        values: [1, 2, 0, 3, 4, 2, 7, 5, 8, 4, 10, 12],
        accessibilityLabel: "Commits by week, oldest to newest"
    )
    private var galleryUsageChartShowsAlternateData = false
    private var activityDemoFiles: [String] = []
    private var activityDemoCursor = 0
    private var activityBeamDemoCursor = 2
    private let progressBar = ThemedProgressBar()
    private let progressLabel = NSTextField(labelWithString: "42%")
    /// The scrubber's own story, retained so the receipt can tell the travel from its end —
    /// the distinction the component exists for.
    private let galleryScrubber = ThemedScrubber(frame: .zero)
    private let galleryTransport = MediaTransportView(frame: .zero)
    private let galleryPlaybackOverlay = MediaPlaybackOverlayView(frame: .zero)
    /// The player's story runs a real document through the real registry — a synthesized
    /// animated GIF, so the story exercises the decoder, the clock and the transport together
    /// rather than a canvas holding a still.
    private lazy var galleryMediaPlayer = MediaDocumentPlayerView(loader: { _ in
        await MainActor.run {
            ComponentGalleryViewController.demonstrationAnimation()
                .map { Result<Data, MediaDocumentFailure>.success($0) }
                ?? .failure(.invalidDocument("The gallery could not synthesize an animation."))
        }
    })
    private let themeImageView = NSImageView()
    private let galleryScrollView = ThemedScrollView()
    private let tableModel = ComponentGalleryTableModel()
    private let extensionLoadButton = ThemedButton()
    private let extensionProcessStatus = NSTextField(
        wrappingLabelWithString: L10n.string(
            "Choose an extension directory to start its interactive process."
        )
    )
    private let extensionProcessPreview = NSStackView()
    private var extensionProcessSession: ExtensionProcessSession?
    private var extensionLoadGeneration = 0

    private var progress = 0.42
    private var clickCount = 0
    private var morphDemoCursor = 0
    private var didSetInitialScrollPosition = false
    private var didPrepareDataFixtures = false
    private(set) var appearanceMode: AppearanceMode

    init(initialGreeting: String? = nil) {
        self.initialGreeting = initialGreeting
        let currentAppearance = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        appearanceMode = currentAppearance == .darkAqua ? .dark : .light
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        extensionProcessSession?.terminate()
    }

    func stopExtensionProcess() {
        extensionLoadGeneration += 1
        extensionProcessSession?.terminate()
        extensionProcessSession = nil
        guard isViewLoaded else { return }
        extensionProcessStatus.textColor = Design.Text.secondary
        extensionProcessStatus.stringValue = L10n.string(
            "Choose an extension directory to start its interactive process."
        )
        replaceExtensionProcessPreview(with: nil)
    }

    override func loadView() {
        let root = NSView()
        root.applySurface(
            fill: Design.Surface.ground,
            radius: .fixed(0),
            pattern: .backdrop
        )
        root.appearance = appearanceMode.appearance
        view = root

        let header = makeHeader()
        let separator = SeparatorView()
        let gallery = makeGallery()

        for child in [header, separator, gallery] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
        }

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            separator.topAnchor.constraint(equalTo: header.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            gallery.topAnchor.constraint(equalTo: separator.bottomAnchor),
            gallery.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            gallery.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            gallery.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if !didPrepareDataFixtures {
            didPrepareDataFixtures = true
            prepareDataFixtures(in: view)
        }
        if !didSetInitialScrollPosition {
            didSetInitialScrollPosition = true
            galleryScrollView.contentView.scroll(to: .zero)
            galleryScrollView.reflectScrolledClipView(galleryScrollView.contentView)
        }
    }

    /// AppKit does not create table cells until a table has both entered a laid-out hierarchy
    /// and been reloaded. Reloading while the gallery is assembled produces a header and blank
    /// body in off-screen evidence, even though the model already has rows. Prepare every bounded
    /// fixture once at the first real layout so the catalogue proves cell reuse and hierarchy,
    /// rather than merely proving that an empty table can draw its frame.
    private func prepareDataFixtures(in root: NSView) {
        func tables(below view: NSView) -> [NSTableView] {
            view.subviews.flatMap { child in
                ((child as? NSTableView).map { [$0] } ?? []) + tables(below: child)
            }
        }
        for table in tables(below: root) {
            table.reloadData()
            if let outline = table as? NSOutlineView {
                outline.expandItem(nil, expandChildren: true)
            }
            table.layoutSubtreeIfNeeded()
        }
    }

    // MARK: Header

    private func makeHeader() -> NSView {
        let title = NSTextField(labelWithString: L10n.string("Component Gallery"))
        title.applyFont(.heading)
        title.textColor = Design.Text.label

        let subtitle = NSTextField(
            labelWithString: L10n.string(
                "Theme is app-wide · Light/Dark is scoped to this window"
            )
        )
        subtitle.applyFont(.subheading)
        subtitle.textColor = Design.Text.secondary

        let heading = NSStackView(views: [title, subtitle])
        heading.orientation = .vertical
        heading.alignment = .leading
        heading.spacing = Design.Spacing.hairline

        configureThemePopUp()
        configureAppearanceToggle()

        let themeControl = labelledControl("Theme", control: themePopUp)

        let light = smallLabel("Light")
        let dark = smallLabel("Dark")
        let appearanceControls = NSStackView(views: [light, appearanceToggle, dark])
        appearanceControls.orientation = .horizontal
        appearanceControls.alignment = .centerY
        appearanceControls.spacing = Design.Spacing.small
        let appearanceControl = labelledControl("Appearance", control: appearanceControls)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [heading, spacer, themeControl, appearanceControl])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = Design.Spacing.large
        row.edgeInsets = NSEdgeInsets(
            top: Design.Spacing.medium,
            left: Design.Spacing.pane,
            bottom: Design.Spacing.medium,
            right: Design.Spacing.pane
        )
        return row
    }

    private func configureThemePopUp() {
        // The stock catalogue as it files itself, so the gallery's picker gains a section the
        // day the catalogue does — the drift `AppThemeStyles.takeovers` exists to prevent, one
        // list along. Stock only: this chooses what to *draw the gallery in*, and every story
        // here is a stock surface.
        for section in AppThemeLibrary.stockSections {
            if let title = section.title { themePopUp.addHeader(title) }
            for theme in section.themes {
                themePopUp.addItem(
                    ThemedMenuItem(
                        title: theme.name,
                        image: ThemeSwatchImage.menuSwatch(for: theme.terminalPalette),
                        representedValue: theme.id.rawValue
                    )
                )
            }
        }
        themePopUp.selectItem(
            at: themePopUp.indexOfItem {
                $0.representedValue as? String == AppThemePalette.current.id.rawValue
            } ?? themePopUp.indexOfFirstItem ?? -1
        )
        themePopUp.target = self
        themePopUp.action = #selector(themeChanged)
        themePopUp.setAccessibilityLabel(L10n.string("Gallery theme"))
    }

    private func configureAppearanceToggle() {
        appearanceToggle.state = appearanceMode == .dark ? .on : .off
        appearanceToggle.target = self
        appearanceToggle.action = #selector(appearanceChanged)
        appearanceToggle.setAccessibilityLabel(L10n.string("Dark appearance"))
    }

    // MARK: Stories

    private func makeGallery() -> NSView {
        let sections = NSStackView(views: [
            makeButtonsAndChoicesSection(),
            makeTextSection(),
            makeFeedbackSection(),
            makeUsageAnalyticsSection(),
            makePresentationSection(),
            makeContainersSection(),
            makeSharedAnatomySection(),
            makeBrowserChromeSection(),
            makeWindowChromeSection(),
            makeColourSection(),
            makeExtensionSection(),
            makeInfrastructureSection()
        ])
        sections.orientation = .vertical
        sections.alignment = .leading
        sections.spacing = Design.Spacing.large
        sections.translatesAutoresizingMaskIntoConstraints = false

        let document = ComponentGalleryFlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(sections)

        let scroll = galleryScrollView
        scroll.setAccessibilityIdentifier("gallery.catalogue")
        scroll.hasVerticalScroller = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = document
        scroll.applySurface(
            fill: Design.Surface.ground,
            radius: .fixed(0),
            pattern: .backdrop
        )

        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),

            sections.topAnchor.constraint(equalTo: document.topAnchor, constant: Design.Spacing.large),
            sections.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: Design.Spacing.pane),
            sections.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -Design.Spacing.pane),
            sections.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -Design.Spacing.large)
        ])

        for section in sections.arrangedSubviews {
            section.widthAnchor.constraint(equalTo: sections.widthAnchor).isActive = true
        }
        return scroll
    }

    private func makeButtonsAndChoicesSection() -> NSView {
        let ordinary = button("Ordinary", action: #selector(buttonPressed))
        ordinary.setAccessibilityIdentifier("gallery.button.ordinary")

        let prominent = button("Prominent", action: #selector(buttonPressed))
        prominent.isProminent = true
        prominent.setAccessibilityIdentifier("gallery.button.prominent")

        let icon = ThemedButton(
            symbol: "sparkles",
            accessibility: L10n.string("Icon button"),
            target: self,
            action: #selector(buttonPressed)
        )
        icon.setAccessibilityIdentifier("gallery.button.icon")

        let disabled = button("Disabled", action: #selector(buttonPressed))
        disabled.isEnabled = false

        let buttonRow = row([ordinary, prominent, icon, disabled])

        let helpLabel = NSTextField(labelWithString: L10n.string("Tailscale"))
        helpLabel.applyFont(.body)
        helpLabel.textColor = Design.Text.label
        let help = HelpPopoverButton(topic: HelpTopic(
            title: L10n.string("Tailscale"),
            lines: [
                HelpTopic.Line(
                    term: L10n.string("Who can reach it"),
                    detail: L10n.string("devices your tailnet ACLs allow")
                ),
                HelpTopic.Line(
                    term: L10n.string("Who can see the traffic"),
                    detail: L10n.string(
                        "nobody reads it. Tailscale may relay it encrypted when a direct "
                            + "connection is not possible"
                    )
                ),
                HelpTopic.Line(
                    term: L10n.string("After a restart"),
                    detail: L10n.string("the address stays the same")
                ),
                HelpTopic.Line(
                    term: L10n.string("Away from home"),
                    detail: L10n.string("yes")
                )
            ],
            paragraphs: [
                L10n.string(
                    "Turning this on does not put Threading on any other network. Each way in is "
                        + "separate."
                )
            ]
        ))
        help.setAccessibilityIdentifier("gallery.button.help")
        let helpRow = row([helpLabel, help])

        let hostedSignIn = HostedServiceSignInButton()
        hostedSignIn.configure(target: self, action: #selector(buttonPressed))
        hostedSignIn.setAccessibilityIdentifier("gallery.button.hosted-sign-in")

        let toggle = ThemedToggle()
        toggle.target = self
        toggle.action = #selector(sampleToggleChanged)
        toggle.setAccessibilityLabel(L10n.string("Interactive toggle"))

        let onToggle = ThemedToggle()
        onToggle.state = .on
        onToggle.target = self
        onToggle.action = #selector(sampleToggleChanged)
        onToggle.setAccessibilityLabel(L10n.string("On toggle"))

        let disabledToggle = ThemedToggle()
        disabledToggle.state = .on
        disabledToggle.isEnabled = false
        disabledToggle.setAccessibilityLabel(L10n.string("Disabled toggle"))

        let toggleRow = row([
            labelledInline("Off", toggle),
            labelledInline("On", onToggle),
            labelledInline("Disabled", disabledToggle)
        ])

        let checkbox = ThemedCheckbox(title: L10n.string("Include this one")) { [weak self] state in
            self?.showReceipt(L10n.format(
                "ThemedCheckbox is now %@.",
                state == .on ? L10n.string("on") : L10n.string("off")
            ))
        }
        let mixedCheckbox = ThemedCheckbox(
            title: L10n.string("Some of these"),
            state: .mixed
        ) { _ in }
        let disabledCheckbox = ThemedCheckbox(
            title: L10n.string("Unavailable"),
            state: .on
        ) { _ in }
        disabledCheckbox.isEnabled = false
        let checkboxRow = row([checkbox, mixedCheckbox, disabledCheckbox])

        let selectedRadio = ThemedRadioButton(
            title: L10n.string("On"),
            state: .on
        ) { [weak self] _ in
            self?.showReceipt(L10n.string("On"))
        }
        let emptyRadio = ThemedRadioButton(title: L10n.string("Off")) { _ in }
        let disabledRadio = ThemedRadioButton(
            title: L10n.string("Unavailable"),
            state: .on
        ) { _ in }
        disabledRadio.isEnabled = false
        let radioRow = row([selectedRadio, emptyRadio, disabledRadio])

        let disclosureTitle = NSTextField(labelWithString: L10n.string("Advanced details"))
        disclosureTitle.applyFont(.control)
        disclosureTitle.textColor = Design.Text.label
        let disclosureSummary = NSTextField(
            labelWithString: L10n.string("A full-width keyboard and VoiceOver control")
        )
        disclosureSummary.applyFont(.subheading)
        disclosureSummary.textColor = Design.Text.secondary
        let disclosureContent = NSStackView(views: [disclosureTitle, disclosureSummary])
        disclosureContent.orientation = .vertical
        disclosureContent.alignment = .leading
        disclosureContent.spacing = Design.Spacing.hairline
        let disclosure = ThemedDisclosureRow(content: disclosureContent)
        disclosure.setAccessibilityLabel(L10n.string("Advanced details"))
        let disclosureDetail = smallLabel(
            L10n.string("Expanded content remains owned by the surrounding settings card.")
        )
        disclosureDetail.isHidden = true
        disclosure.onToggle = { [weak self, weak disclosureDetail] isExpanded in
            disclosureDetail?.isHidden = !isExpanded
            self?.showReceipt(L10n.string(
                isExpanded ? "Expanded advanced details." : "Collapsed advanced details."
            ))
        }
        let disclosureStory = NSStackView(views: [disclosure, disclosureDetail])
        disclosureStory.orientation = .vertical
        disclosureStory.alignment = .leading
        disclosureStory.spacing = Design.Spacing.small
        disclosure.widthAnchor.constraint(equalTo: disclosureStory.widthAnchor).isActive = true
        disclosureStory.widthAnchor.constraint(equalToConstant: 420).isActive = true

        let segmented = ThemedSegmentedControl()
        let segmentTitles = [
            L10n.string("List"),
            L10n.string("Outline"),
            L10n.string("Grid")
        ]
        segmented.configure(titles: segmentTitles, selectedIndex: 1)
        segmented.onSelect = { [weak self] index in
            self?.showReceipt(L10n.format(
                "ThemedSegmentedControl selected %@.",
                segmentTitles[index]
            ))
        }

        // The same run carrying state marks. A run hides every panel but one, so a choice you are
        // not on needs a way to say where it stands; the glyph is that, and it is a glyph rather
        // than a coloured dot so it survives Differentiate Without Colour.
        let markedTitles = [
            L10n.string("This network"),
            L10n.string("Tailscale"),
            L10n.string("Threading Direct")
        ]
        let markedSegmented = ThemedSegmentedControl()
        markedSegmented.configure(
            titles: markedTitles,
            marks: [.ready, .attention, .idle],
            selectedIndex: 0
        )
        markedSegmented.onSelect = { [weak self] index in
            self?.showReceipt(L10n.format(
                "ThemedSegmentedControl selected %@.",
                markedTitles[index]
            ))
        }
        let segmentedStory = NSStackView(views: [segmented, markedSegmented])
        segmentedStory.orientation = .vertical
        segmentedStory.alignment = .leading
        segmentedStory.spacing = Design.Spacing.medium

        let navigatorCellLabel = NSTextField(
            labelWithString: L10n.string("Navigator cell")
        )
        navigatorCellLabel.applyFont(.control)
        navigatorCellLabel.textColor = Design.Text.label
        let navigatorCell = NavigatorGridItemView(content: navigatorCellLabel)
        navigatorCell.isSelected = true
        navigatorCell.setAccessibilityLabel(
            L10n.string("Selected navigator grid item.")
        )
        navigatorCell.onActivate = { [weak self, weak navigatorCell] in
            navigatorCell?.isSelected.toggle()
            self?.showReceipt(L10n.string("Activated the navigator grid item."))
        }
        navigatorCell.widthAnchor.constraint(equalToConstant: 160).isActive = true
        navigatorCell.heightAnchor.constraint(equalToConstant: 72).isActive = true

        let popUp = ThemedPopUp()
        [
            L10n.string("First choice"),
            L10n.string("Second choice"),
            L10n.string("Third choice")
        ].forEach(popUp.addItem)
        popUp.target = self
        popUp.action = #selector(samplePopUpChanged)

        let disabledPopUp = ThemedPopUp()
        disabledPopUp.addItem(withTitle: L10n.string("Disabled"))
        disabledPopUp.isEnabled = false

        let chip = ChipView()
        chip.configure(symbolName: "paintpalette", title: L10n.string("Open chip menu"))
        chip.setAccessibilityIdentifier("gallery.menu.chip")
        chip.itemsProvider = {
            [
                .item(ThemedMenuItem(
                    title: L10n.string("Alpha"),
                    subtitle: L10n.string("Selected item with supporting text"),
                    representedValue: "Alpha",
                    isSelected: chip.selectedItem?.title == "Alpha"
                )),
                .item(ThemedMenuItem(
                    title: L10n.string("Beta"),
                    representedValue: "Beta",
                    isSelected: chip.selectedItem?.title == "Beta"
                )),
                .separator,
                .item(ThemedMenuItem(
                    title: L10n.string("Unavailable"),
                    subtitle: L10n.string("Disabled state"),
                    isEnabled: false
                ))
            ]
        }
        chip.onSelect = { [weak self] item in
            chip.configure(symbolName: "paintpalette", title: item.title)
            self?.showReceipt(L10n.format("ChipView selected “%@”.", item.title))
        }

        let activeTab = ThemedTabItemView(
            title: L10n.string("Terminal"),
            symbolName: "terminal",
            placement: .horizontal,
            showsClose: true,
            inkSource: .chrome
        )
        activeTab.isSelected = true
        activeTab.onSelect = { [weak self] in
            self?.showReceipt(L10n.string("Selected the Terminal tab."))
        }
        activeTab.onClose = { [weak self] in
            self?.showReceipt(L10n.string("Closed the Terminal tab."))
        }

        let inactiveTab = ThemedTabItemView(
            title: L10n.string("Browser"),
            symbolName: "globe",
            placement: .horizontal,
            showsClose: true,
            inkSource: .chrome
        )
        inactiveTab.onSelect = { [weak self] in
            self?.showReceipt(L10n.string("Selected the Browser tab."))
        }

        let sidebarTab = ThemedTabItemView(
            title: L10n.string("Themes"),
            symbolName: "paintpalette",
            placement: .sidebar,
            inkSource: .chrome
        )
        sidebarTab.isSelected = true
        sidebarTab.widthAnchor.constraint(equalToConstant: 180).isActive = true

        let selectedToolbarButton = ThemedIconButton(
            symbolName: "sidebar.trailing",
            accessibility: L10n.string("Selected toolbar action")
        )
        selectedToolbarButton.isSelected = true
        selectedToolbarButton.onPress = { [weak self] in
            self?.showReceipt(L10n.string("Pressed the selected toolbar action."))
        }

        // The content pane's header: not a tab, and shown beside them so the difference is
        // visible rather than argued. It inks from the backdrop because the header floats over
        // the terminal's own palette.
        let activeSession = PageTitleView(
            symbolName: "chevron.left.forwardslash.chevron.right",
            inkSource: .backdrop
        )
        activeSession.update(
            title: L10n.string("Active session"),
            symbolName: "chevron.left.forwardslash.chevron.right",
            identity: 0
        )
        activeSession.onReveal = { [weak self] in
            self?.showReceipt(L10n.string("Revealed the active page in the sidebar."))
        }
        activeSession.onActions = { [weak self] _ in
            self?.showReceipt(L10n.string("Opened the page's actions."))
        }

        let groupedActions = ToolbarButtonGroupView(buttons: [
            galleryToolbarButton(symbol: "ellipsis", label: "Session options"),
            galleryToolbarButton(
                symbol: "rectangle.bottomthird.inset.filled",
                label: "Shell drawer"
            ),
            galleryToolbarButton(symbol: "sidebar.trailing", label: "Display panel")
        ])

        return section(
            "Buttons & choices",
            note: "Hover, press, disable, toggle, and open both menu-based controls.",
            rows: [
                story("ThemedButton", "Bordered, prominent, icon-only, and disabled.", buttonRow),
                story(
                    L10n.string("HostedServiceSignInButton"),
                    L10n.string(
                        "Apple's system-authored sign-in workflow, contained by the design boundary."
                    ),
                    hostedSignIn
                ),
                story(
                    "HelpPopoverButton",
                    "A quiet mark beside a name, the themed panel it opens, and the same words on the button for a screen reader.",
                    helpRow
                ),
                story("ThemedToggle", "Off, on, disabled, target/action, and accessibility.", toggleRow),
                story(
                    "ThemedCheckbox",
                    "Off, on, mixed for a group that disagrees, and disabled.",
                    checkboxRow
                ),
                story(
                    "ThemedRadioButton",
                    "Selected, empty, disabled, and radio-group accessibility.",
                    radioRow
                ),
                story(
                    "ThemedDisclosureRow",
                    "A full-width collapsible header with hover, focus, keyboard, and accessibility states.",
                    disclosureStory
                ),
                story(
                    "SettingsFeatureView",
                    "A way in as one row: its badge, its “?” and its switch, and the facts that "
                        + "fold out under its name.",
                    makeFeatureSample()
                ),
                story(
                    "SettingsFormSection",
                    "A small fixed editor section in the Settings vocabulary: a titled card whose "
                        + "fields share one label column, as the automation editor builds them.",
                    makeFormSectionSample()
                ),
                story(
                    "ThemedTokenFlowView",
                    "A company's projects as tokens: solid where one was chosen, dashed where it "
                        + "follows its repository. Two lines, then a count whose menu lists the rest.",
                    makeTokenFlowSample()
                ),
                story(
                    "SettingsProposalCard",
                    "Something the page can make in one press, on a dashed card that reads as an "
                        + "offer beside the cards that are already yours.",
                    makeProposalCardSample()
                ),
                story(
                    "SetupChecklistView",
                    "What something needs before it runs on its own: each step's state by shape "
                        + "and word, one line, and the press that does it. This is the Keep "
                        + "Running guide for a chat that is not set up yet.",
                    makeSetupChecklistSample()
                ),
                story(
                    "ThemedSegmentedControl",
                    "Two or three fixed choices with selection, arrows, and radio-group "
                        + "accessibility. The second run carries a state mark per choice, so the "
                        + "panel you are not looking at still says where it stands.",
                    segmentedStory
                ),
                story(
                    "ThemedLedgerTableView",
                    "A ledger of measured columns in tabular figures under headings: a remote "
                        + "worker's spend by day. A partial receipt is drawn in the warning role and "
                        + "says why when spoken. Past its visible rows it scrolls and hands an "
                        + "ended flick back to the page.",
                    makeLedgerTableStory()
                ),
                story(
                    "ModelEffortPickerViewController & ModelEffortMatrixControl",
                    "A provider-sized model-by-effort catalogue in its bounded shipping body. "
                        + "Click a valid combination or use the arrow keys and Return; unavailable "
                        + "pairs stay visibly unavailable and Ultra keeps its accent treatment.",
                    makeModelEffortPickerStory()
                ),
                story(
                    "NavigatorGridItemView",
                    "A selectable navigator cell with hover, focus, press, and host-owned chrome.",
                    navigatorCell
                ),
                story(
                    "ThemedPopUp & ChipView",
                    "Fully app-owned dropdowns: selection, subtitle, separator, disabled state, and keyboard navigation.",
                    row([popUp, disabledPopUp, chip])
                ),
                story(
                    "ThemedTabItemView",
                    "The same selected destination language in horizontal strips and sidebars.",
                    row([activeTab, inactiveTab, sidebarTab])
                ),
                story(
                    "ThemedTabStripView",
                    "The strip those tabs live in: select, close, drag a chip along it, or reorder from its secondary-click menu.",
                    makeTabStripStory()
                ),
                story(
                    "PageTitleView",
                    "How the content pane names what it is showing: a mark, the page's name, and "
                        + "the one menu that acts on it. Plain until the pointer is on it — it is "
                        + "a label that answers a press, not a tab.",
                    row([activeSession])
                ),
                story(
                    "ThemedMultilineTitleLabel",
                    "A theme-owned heading whose authored line break remains visible and "
                        + "meaningful.",
                    makeMultilineTitleStory()
                ),
                story(
                    "SupervisionRowView",
                    "A manager's virtualized chat row: hover for direct actions or press "
                        + "anywhere to open it.",
                    makeSupervisionRowStory()
                ),
                story(
                    "ThemedIconButton",
                    "A selected pane action, filled while its pane is on screen.",
                    row([selectedToolbarButton])
                ),
                story(
                    "ToolbarButtonGroupView",
                    "Related toolbar actions spaced as a set, the way the window's own trailing controls are.",
                    groupedActions
                ),
                story(
                    "ControlButtonGroupView",
                    "The same run inside a content control row rather than a toolbar. The space "
                        + "within a related run is tighter than the space between separate "
                        + "decisions, and the whole run takes the theme's row height in one "
                        + "step — switch the style above and every icon in it follows.",
                    makeControlButtonGroupStory()
                ),
                story(
                    "ControlRowView",
                    "One height across every control in the row, the two runs held at opposite "
                        + "edges, and the outer two aligned by ink. The height is the theme's: "
                        + "switch the style above and every member follows the chooser.",
                    makeControlRowStory()
                ),
                story(
                    "SplitIconButtonView",
                    "One plate, two halves: hover each in turn — the raise stays inside the shared silhouette.",
                    makeSplitButtonStory()
                ),
                story(
                    "SplitButtonView",
                    "The same weld for a titled press on the pane's ground — a neutral secondary "
                        + "and its menu chevron. A primary cannot weld: its accent against the "
                        + "chevron's neutral would be a permanent seam.",
                    makeTitledSplitStory()
                ),
                story(
                    "ExecutionAuditEventView",
                    "One audit row per source, resting and selected: the ledger's fixed grid of category, phase, operation and fidelity.",
                    ExecutionAuditEventGalleryStory.makeView()
                ),
                story(
                    "ConversationHandoffView",
                    "A continuation path across runtimes: the direct source is offered as an action, the older stops stay as provenance.",
                    ConversationHandoffGalleryStory.makeView()
                )
            ]
        )
    }

    /// Narrow enough that the sample wraps, so the leading between its lines is on show.
    private enum ProseStory {
        static let width: CGFloat = 420
    }

    /// The control row story's own width, for the reason the audit row states below: both of the
    /// row's edges are what it demonstrates, and a row sized to its contents has no gap to hold.
    private enum ControlRowStory {
        static let width: CGFloat = 460
    }

    private func makeLedgerTableStory() -> NSView {
        let ledger = ThemedLedgerTableView()
        let days = ["2026-09-28", "2026-09-29", "2026-09-30", "2026-10-01", "2026-10-02", "2026-10-03", "2026-10-04", "2026-10-05"]
        ledger.show(
            columns: [
                .init(title: "Day", width: Design.Size.readableWidth / 4, alignment: .leading),
                .init(title: "Tasks", width: Design.Size.readableWidth / 8),
                .init(title: "Tokens", width: Design.Size.readableWidth / 6),
                .init(title: "Cost", width: Design.Size.readableWidth / 6)
            ],
            rows: days.enumerated().map { index, day in
                ThemedLedgerTableView.Row(
                    values: [day, "\(index + 2)", "\((index + 3) * 41_200)", String(format: "$%.2f", Double(index + 3) * 0.61)],
                    warningColumns: index == 3 ? [2] : [],
                    accessibilityDetail: index == 3 ? "One receipt is partial: a transcript could not be read." : nil
                )
            },
            accessibilityLabel: "Worker spend by day"
        )
        return ledger
    }

    private func makeModelEffortPickerStory() -> NSView {
        let presentation = ModelEffortPickerPresentation(
            models: [
                .init(
                    id: "sol",
                    name: "GPT-5.6 Sol · Default",
                    representedValue: nil,
                    supportedEffortIDs: ["medium", "high", "xhigh", "max", "ultra"]
                ),
                .init(
                    id: "terra",
                    name: "GPT-5.6 Terra",
                    representedValue: "terra",
                    supportedEffortIDs: ["low", "medium", "high", "xhigh", "max", "ultra"]
                ),
                .init(
                    id: "luna",
                    name: "GPT-5.6 Luna",
                    representedValue: "luna",
                    supportedEffortIDs: ["low", "medium", "high", "xhigh", "max"]
                )
            ],
            efforts: [
                .init(
                    id: ModelEffortPickerPresentation.automaticEffortID,
                    name: L10n.string("Auto"),
                    representedValue: nil
                ),
                .init(id: "low", name: "Light", representedValue: "low"),
                .init(id: "medium", name: "Medium", representedValue: "medium"),
                .init(id: "high", name: "High", representedValue: "high"),
                .init(id: "xhigh", name: "Extra High", representedValue: "xhigh"),
                .init(id: "max", name: "Max", representedValue: "max"),
                .init(id: "ultra", name: "Ultra", representedValue: "ultra")
            ],
            selectedModelID: "sol",
            selectedEffortID: "ultra"
        )
        let controller = ModelEffortPickerViewController(presentation: presentation) {
            [weak self] _, _ in
            self?.showReceipt(L10n.string("Model and effort"))
        }
        // The view outlives a local controller once the gallery retains its story card. Keep the
        // owner too, so responder routing and the selection callback remain the shipping ones.
        galleryModelEffortPicker = controller
        return controller.view
    }

    /// The notice story's pane. Wider than the sidebar's stories because the band it holds is a
    /// *content* pane's, and at the sidebar's width the sentence would truncate on every theme —
    /// which is the one state this story is not about.
    private enum GalleryNotice {
        static let paneWidth: CGFloat = 560
        @MainActor static var paneHeight: CGFloat { PaneHeaderView.bandHeight * 3 }
    }

    private func makeMultilineTitleStory() -> NSView {
        let title = ThemedMultilineTitleLabel()
        title.stringValue = L10n.string(
            "Coordinate this project\nStart and guide chats\nStop when the brief is done"
        )
        title.alignment = .center
        title.applyFont(.heading)
        title.widthAnchor.constraint(equalToConstant: 360).isActive = true

        let compact = ThemedCheckbox(title: L10n.string("Use compact title")) {
            [weak self, weak title] state in
            title?.stringValue = state == .on
                ? L10n.string("Manager roles")
                : L10n.string(
                    "Coordinate this project\nStart and guide chats\nStop when the brief is done"
                )
            self?.showReceipt(title?.stringValue ?? "")
        }

        let stack = NSStackView(views: [title, compact])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = Design.Spacing.medium
        return stack
    }

    private func makeSupervisionRowStory() -> NSView {
        let supervision = SupervisionRowView()
        let title = L10n.string("Chats")
        let activity = L10n.string("Working")
        let brief = L10n.string(
            "Briefs and events are read from Threading's supervision record, not this "
                + "manager's transcript."
        )
        let event = L10n.string("Assigned")
        supervision.configure(.init(
            title: title,
            agentImage: NSImage(
                systemSymbolName: "person.crop.circle",
                accessibilityDescription: L10n.string("Agent")
            ),
            activity: activity,
            brief: brief,
            event: event,
            accessibility: L10n.format(
                "%1$@, %2$@, brief: %3$@, last event: %4$@",
                title,
                activity,
                brief,
                event
            )
        ))
        supervision.onOpen = { [weak self] in self?.showReceipt(L10n.string("Open chat")) }
        supervision.onMessage = { [weak self] in self?.showReceipt(L10n.string("Message chat")) }
        supervision.onArchive = { [weak self] in self?.showReceipt(L10n.string("Archive chat")) }
        supervision.onRelease = { [weak self] in self?.showReceipt(L10n.string("Release chat")) }
        NSLayoutConstraint.activate([
            supervision.widthAnchor.constraint(equalToConstant: 560),
            supervision.heightAnchor.constraint(equalToConstant: 76),
        ])
        return supervision
    }

    /// The strip wired to its live model: every gesture mutates `stripTabs` and re-renders,
    /// which is also what proves chip reuse — the dragged chip survives its own re-render.
    private func makeTabStripStory() -> NSView {
        stripActiveTabID = stripTabs.first?.id

        tabStrip.onSelect = { [weak self] id in
            guard let self else { return }
            stripActiveTabID = id
            renderTabStripStory()
            let title = stripTabs.first { $0.id == id }?.title ?? ""
            showReceipt(L10n.format("Selected the %@ tab.", title))
        }
        tabStrip.onClose = { [weak self] id in
            guard let self, let index = stripTabs.firstIndex(where: { $0.id == id }) else {
                return
            }
            let removed = stripTabs.remove(at: index)
            if stripActiveTabID == id {
                let neighbour = stripTabs.indices.contains(index)
                    ? stripTabs[index] : stripTabs.last
                stripActiveTabID = neighbour?.id
            }
            renderTabStripStory()
            showReceipt(L10n.format("Closed the %@ tab.", removed.title))
        }
        tabStrip.onReorder = { [weak self] id, index in
            guard let self else { return }
            moveStripTab(id: id, toIndex: index)
        }
        tabStrip.contextEntries = { [weak self] id in
            guard let self, let index = stripTabs.firstIndex(where: { $0.id == id }) else {
                return []
            }
            return [
                .item(ThemedMenuItem(
                    title: L10n.string("Move Left"),
                    isEnabled: index > 0,
                    onChoose: { [weak self] in self?.moveStripTab(id: id, toIndex: index - 1) }
                )),
                .item(ThemedMenuItem(
                    title: L10n.string("Move Right"),
                    isEnabled: index < stripTabs.count - 1,
                    onChoose: { [weak self] in self?.moveStripTab(id: id, toIndex: index + 1) }
                ))
            ]
        }

        renderTabStripStory()
        NSLayoutConstraint.activate([
            tabStrip.widthAnchor.constraint(equalToConstant: 420)
        ])
        return tabStrip
    }

    private func moveStripTab(id: UUID, toIndex index: Int) {
        guard let from = stripTabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = stripTabs.remove(at: from)
        let target = min(max(index, 0), stripTabs.count)
        stripTabs.insert(tab, at: target)
        renderTabStripStory()
        showReceipt(L10n.format("Moved the %@ tab to slot %d.", tab.title, target + 1))
    }

    private func renderTabStripStory() {
        tabStrip.update(items: stripTabs.map {
            TabStripItem(
                id: $0.id,
                title: $0.title,
                symbolName: $0.symbolName,
                isActive: $0.id == stripActiveTabID
            )
        })
    }

    /// A toolbar button whose only job is to report that it was pressed.
    /// The Open In control as the pane header carries it: the app's own icon on the press, and a
    /// narrower chevron welded to it for the day the answer is different.
    ///
    /// Here because the thing worth looking at is what happens *between* the halves — each raises
    /// inside the plate's own silhouette rather than drawing a rounded rect of its own, so
    /// pointing at one does not cut the control in two. Finder stands in because every Mac has
    /// it; in the header this is whichever editor was reached for last.
    private func makeSplitButtonStory() -> NSView {
        let open = ThemedIconButton(
            symbolName: OpenInToolbarDefaults.fallbackSymbol,
            accessibility: L10n.string("Open in external app")
        )
        if let finder = ExternalApps.app(id: ExternalApps.finderID),
           let icon = ExternalAppLauncher.shared.icon(for: finder) {
            open.setImage(icon, accessibility: L10n.format("Open in %@", finder.name))
        }
        open.onPress = { [weak self] in
            self?.showReceipt(L10n.format("Pressed %@.", L10n.string("Open in external app")))
        }

        let choose = ThemedIconButton(
            symbolName: DesignSymbols.chevron,
            accessibility: L10n.string("Choose an app to open in"),
            target: .splitMenu
        )
        choose.onPress = { [weak self] in
            self?.showReceipt(
                L10n.format("Pressed %@.", L10n.string("Choose an app to open in"))
            )
        }

        return row([SplitIconButtonView(action: open, chevron: choose)])
    }

    /// The titled counterpart on the pane's own ground — the attachments footer's press. Here
    /// for the same reason as the icon plate above: what matters is the join, and both emphases
    /// are drawn side by side because that join is the whole component. The primary is the one
    /// worth looking at under every theme: its plate is a block of the theme's primary role, and
    /// the chevron on it is a glyph built for the chrome standing on a ground the chrome's roles
    /// were never measured against (`InkSource.primaryAction`).
    private func makeTitledSplitStory() -> NSView {
        row([
            titledSplit(
                title: L10n.string("Copy Path"),
                accessibility: L10n.string("Attachment actions"),
                emphasis: .secondary
            ),
            titledSplit(
                title: L10n.string("Send to Developer"),
                accessibility: L10n.string("Other ways to send"),
                emphasis: .primary
            ),
        ])
    }

    private func titledSplit(
        title: String,
        accessibility: String,
        emphasis: ThemedButton.Emphasis
    ) -> SplitButtonView {
        let press = ThemedButton(title: title, target: self, action: #selector(titledSplitPressed))
        press.emphasis = emphasis

        let chevron = ThemedIconButton(
            symbolName: DesignSymbols.chevron,
            accessibility: accessibility,
            target: .titledSplitMenu
        )
        chevron.onPress = { [weak self] in
            self?.showReceipt(L10n.format("Pressed %@.", accessibility))
        }

        return SplitButtonView(action: press, chevron: chevron)
    }

    @objc private func titledSplitPressed() {
        showReceipt(L10n.format("Pressed %@.", L10n.string("Copy Path")))
    }

    /// The compare header's own shape, since that is the row this component was written for: a
    /// mode chooser, a caption that doubles as the run's compressible member, and the actions at
    /// the far edge. Given a width because both edges are the point — at the story stack's
    /// natural width there would be no gap for the runs to hold apart.
    private func makeControlRowStory() -> NSView {
        let mode = ChipView()
        mode.configure(symbolName: "rectangle.split.2x1", title: L10n.string("Wipe ↔"))
        mode.itemsProvider = {
            ImageCompareMode.allCases.map { candidate in
                .item(ThemedMenuItem(
                    title: ImageCompareView.name(for: candidate),
                    representedValue: candidate,
                    isSelected: candidate == .wipeHorizontal
                ))
            }
        }
        mode.onSelect = { [weak self] item in
            self?.showReceipt(L10n.format("Pressed %@.", item.title))
        }

        // localization-ignore: A fixture's two file names, which are data rather than copy.
        let caption = NSTextField(labelWithString: "one.png → two.png")
        caption.applyFont(.caption)
        caption.textColor = Design.Text.secondary
        caption.lineBreakMode = .byTruncatingMiddle
        caption.setContentHuggingPriority(.defaultLow, for: .horizontal)
        caption.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let accept = ThemedButton(
            title: L10n.string("Accept"),
            target: self,
            action: #selector(buttonPressed)
        )
        let export = ThemedIconButton(
            symbolName: "square.and.arrow.up",
            accessibility: L10n.string("Export comparison"),
            target: .inline,
            inkSource: .chrome
        )
        export.onPress = { [weak self] in
            self?.showReceipt(L10n.format("Pressed %@.", L10n.string("Export comparison")))
        }
        let expand = ThemedIconButton(
            symbolName: "arrow.up.left.and.arrow.down.right",
            accessibility: L10n.string("Open comparison"),
            target: .inline,
            inkSource: .chrome
        )
        expand.onPress = { [weak self] in
            self?.showReceipt(L10n.format("Pressed %@.", L10n.string("Open comparison")))
        }

        let controlRow = ControlRowView(
            leading: [mode, caption],
            trailing: [accept, export, expand]
        )
        controlRow.widthAnchor.constraint(
            equalToConstant: ControlRowStory.width
        ).isActive = true
        return row([controlRow])
    }

    private func galleryToolbarButton(symbol: String, label: String) -> ThemedIconButton {
        let button = ThemedIconButton(symbolName: symbol, accessibility: L10n.string(label))
        button.onPress = { [weak self] in
            self?.showReceipt(L10n.format("Pressed %@.", L10n.string(label)))
        }
        return button
    }

    private func makeTextSection() -> NSView {
        let field = ThemedTextField(string: L10n.string("Editable text"))
        field.placeholderString = L10n.string("Type here")
        field.target = self
        field.action = #selector(textCommitted)

        let search = ThemedSearchField()
        search.placeholderString = L10n.string("Filter components")
        search.target = self
        search.action = #selector(searchCommitted)

        let disabled = ThemedTextField(string: L10n.string("Disabled"))
        disabled.isEnabled = false

        let secure = ThemedSecureField()
        secure.placeholderString = L10n.string("Test account password")
        secure.target = self
        secure.action = #selector(textCommitted)

        matchQueryField.placeholderString = L10n.string("Type a word, or paste the whole ID")
        matchQueryField.delegate = self
        matchQueryField.setAccessibilityIdentifier("gallery.search-match.query")

        for field in [field, search, disabled, secure, matchQueryField] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 190).isActive = true
        }

        markSampleLines()
        let matchLines = NSStackView(views: matchSamples)
        matchLines.orientation = .vertical
        matchLines.alignment = .leading
        matchLines.spacing = Design.Spacing.hairline
        let matchStory = NSStackView(views: [matchQueryField, matchLines])
        matchStory.orientation = .vertical
        matchStory.alignment = .leading
        matchStory.spacing = Design.Spacing.small

        // The result rows follow the same live query field as the match samples above them.
        resultRowSamples = Self.resultRowSampleData.map { sample in
            let row = SearchResultRowView(
                title: sample.title,
                path: sample.path,
                matching: matchQueryField.stringValue,
                leadingInset: Design.Spacing.inset,
                inkSource: .chrome
            )
            row.onSelect = { [weak self] in
                self?.showReceipt(L10n.format("Pressed %@.", sample.title))
            }
            return row
        }
        let resultRows = NSStackView(views: resultRowSamples)
        resultRows.orientation = .vertical
        resultRows.alignment = .leading
        resultRows.spacing = Design.Spacing.hairline
        for row in resultRowSamples {
            row.widthAnchor.constraint(equalTo: resultRows.widthAnchor).isActive = true
        }

        let revealDemoRow = NSView()
        revealDemoRow.applySurface(
            fill: Design.Surface.panel,
            radius: .control,
            border: Design.Surface.border
        )
        let revealDemoTitle = NSTextField(labelWithString: L10n.string("Alert sound"))
        revealDemoTitle.applyFont(.body)
        revealDemoTitle.textColor = Design.Text.label
        revealDemoTitle.translatesAutoresizingMaskIntoConstraints = false
        revealDemoRow.translatesAutoresizingMaskIntoConstraints = false
        revealDemoRow.addSubview(revealDemoTitle)
        NSLayoutConstraint.activate([
            revealDemoRow.heightAnchor.constraint(equalToConstant: 44),
            revealDemoTitle.leadingAnchor.constraint(
                equalTo: revealDemoRow.leadingAnchor,
                constant: Design.Spacing.inset
            ),
            revealDemoTitle.centerYAnchor.constraint(equalTo: revealDemoRow.centerYAnchor)
        ])
        revealSampleRow = revealDemoRow
        let flash = button("Flash", action: #selector(replayReveal))
        let revealStory = NSStackView(views: [revealDemoRow, flash])
        revealStory.orientation = .vertical
        revealStory.alignment = .leading
        revealStory.spacing = Design.Spacing.small
        revealDemoRow.widthAnchor.constraint(equalTo: revealStory.widthAnchor).isActive = true

        let scrollingText = ThemedTextView.scrolling()
        scrollingText.translatesAutoresizingMaskIntoConstraints = false
        scrollingText.heightAnchor.constraint(equalToConstant: 100).isActive = true
        scrollingText.applySurface(
            fill: Design.Surface.controlResting,
            radius: .control,
            border: Design.Surface.border
        )
        let text = scrollingText.textView
        text.string = L10n.string(
            "ThemedTextView preserves AppKit editing while the text, insertion point, and "
                + "scroll surface follow the selected theme.\n\n"
                + "Try selecting, editing, and scrolling this text."
        )
        text.applyFont(.body)
        text.textContainerInset = NSSize(width: Design.Spacing.medium, height: Design.Spacing.medium)

        let prompt = PromptView()
        prompt.showsImageAttachments = true
        prompt.showsMovieAttachments = true
        prompt.placeholder = L10n.string("Write a multi-line prompt; Return submits")
        prompt.minimumHeight = 72
        let previewPaths = [
            AgentIconDefaults.claudeResource,
            AgentIconDefaults.codexResource
        ].compactMap { name -> String? in
            guard let url = Bundle.main.url(
                forResource: name,
                withExtension: AgentIconDefaults.resourceExtension,
                subdirectory: AgentIconDefaults.resourceSubdirectory
            ) else { return nil }
            return url.path
        }
        prompt.attachFiles(at: previewPaths)
        prompt.onChange = { [weak self] text in
            let message = text.count == 1
                ? L10n.string("PromptView contains 1 character.")
                : L10n.format("PromptView contains %lld characters.", Int64(text.count))
            self?.showReceipt(message)
        }
        prompt.onSubmit = { [weak self] text in
            self?.showReceipt(
                L10n.format("PromptView submitted “%@”.", String(text.prefix(80)))
            )
        }

        // The chat surface's shape, which the growing-composer story above cannot show: what a
        // message is sent *with* lives on a row inside the box, and the send closes that row.
        let replyPrompt = PromptView()
        replyPrompt.fontSurface = .conversation
        replyPrompt.showsImageAttachments = true
        replyPrompt.showsMovieAttachments = true
        replyPrompt.submitPlacement = .footer
        replyPrompt.placeholder = L10n.string("Reply to the agent")

        let galleryModelChip = ChipView()
        galleryModelChip.configure(symbolName: "cpu", title: L10n.string("Opus · 1M"))
        galleryModelChip.itemsProvider = { [] }
        let gallerySpeedChip = ChipView()
        // The pairing, not a pairing: this story showed a bolt over the word "Standard" for as
        // long as the chip did, which is how a mark that means Fast went unnoticed on the state
        // that is not.
        gallerySpeedChip.configure(
            symbolName: ConversationSpeedPresentation.ordinarySymbol,
            title: ConversationSpeedPresentation.standardTitle
        )
        gallerySpeedChip.itemsProvider = { [] }
        let galleryContextMeter = NSTextField(labelWithString: L10n.string("37% context"))
        galleryContextMeter.applyFont(.subheading)
        galleryContextMeter.textColor = Design.Text.tertiary

        replyPrompt.setFooterControls(
            leading: [galleryModelChip, gallerySpeedChip],
            trailing: [galleryContextMeter]
        )
        replyPrompt.onSubmit = { [weak self] text in
            self?.showReceipt(
                L10n.format("PromptView submitted “%@”.", String(text.prefix(80)))
            )
        }

        let contextRail = ConversationContextRailView(mode: .composer)
        let galleryProjectID = ProjectID()
        contextRail.setAttachments([
            ConversationContextAttachment(
                kind: .reference,
                source: .code,
                title: "PromptView.swift:42",
                excerpt: "guard canSend else { return }",
                locator: "Sources/Threading/UI/Design/PromptView.swift",
                lineStart: 42,
                lineEnd: 42
            ),
            ConversationContextAttachment(
                kind: .comment,
                source: .attachment,
                title: "layout.png",
                comment: "Reduce the space above the toolbar.",
                locator: "attachments/layout.png"
            ),
            // A sidebar session dropped on the composer: its own chip under the row's title,
            // ahead of the count pills, with the Threading id under it in the menu.
            SessionReferenceBrief.contextAttachment(
                for: SessionReference(
                    sessionID: SessionID(),
                    title: "Fix parser crash",
                    kind: .claude,
                    projectID: galleryProjectID,
                    projectName: "Threading",
                    projectPath: "/Users/threading/repo/Threading"
                ),
                reader: SessionReferenceReader(
                    sessionID: nil,
                    projectID: galleryProjectID,
                    hasSessionTools: true
                )
            )
        ])
        contextRail.onComment = { [weak self] attachment in
            self?.showReceipt(L10n.format("Comment on %@.", attachment.title))
        }
        contextRail.onRemove = { [weak self] attachment in
            self?.showReceipt(L10n.format("Removed %@ from the prompt.", attachment.title))
        }

        // Three states at once, because the difference between them is the whole component: two
        // waiting rows the user can still reorder and edit, and one already handed to the agent
        // that they cannot.
        // Three states at once again, and the third is the point: a row simply waiting for
        // its moment, one whose session stayed busy, and one the clock passed while the app was
        // closed. Only the last two offer Send now — a schedule doing what it was asked to needs
        // no rescue.
        let scheduledStrip = ScheduledMessageStripView()
        var scheduledRows: [ScheduledMessageStripView.Row] = [
            ScheduledMessageStripView.Row(
                id: ScheduledMessageID(),
                summary: "Pick the importer back up where we left it.",
                timing: "tomorrow 09:00 · in 16h",
                problem: nil
            ),
            ScheduledMessageStripView.Row(
                id: ScheduledMessageID(),
                summary: "Run the full suite before you write the note.",
                timing: "13:20 · in 2h",
                problem: "Waiting for the session to be free"
            ),
            ScheduledMessageStripView.Row(
                id: ScheduledMessageID(),
                summary: "Draft the release note for the scheduling work.",
                timing: "09:00 · in 1d",
                problem: "Missed while Threading was closed"
            )
        ]
        scheduledStrip.setRows(scheduledRows)
        scheduledStrip.onRemove = { id in
            scheduledRows.removeAll { $0.id == id }
            scheduledStrip.setRows(scheduledRows)
        }

        let scheduledSessionPlaceholder = ScheduledSessionPlaceholderView()
        scheduledSessionPlaceholder.configure(
            ScheduledSessionPlaceholderView.Model(
                trigger: "Starts tomorrow at 09:00",
                problem: "Waiting for the selected account's weekly window to reset",
                brief: "Run the full test suite, fix any failures at their source, and leave "
                    + "the checkout committed and ready for review.",
                configuration: "Codex · GPT-5 · Full access · Standard speed"
            )
        )
        scheduledSessionPlaceholder.onStartNow = { [weak self] in
            self?.showReceipt(L10n.string("Scheduled session started now."))
        }
        scheduledSessionPlaceholder.onEdit = { [weak self] in
            self?.showReceipt(L10n.string("Scheduled session opened for editing."))
        }
        scheduledSessionPlaceholder.onCancel = { [weak self] in
            self?.showReceipt(L10n.string("Scheduled session cancelled."))
        }
        scheduledSessionPlaceholder.widthAnchor.constraint(equalToConstant: 480).isActive = true
        scheduledSessionPlaceholder.heightAnchor.constraint(equalToConstant: 400).isActive = true

        // The states of one strip, stacked: both answers as they arrive, the wait alone — which
        // is what somebody with a single login sees, and the shape the row has to hold together
        // without the control its sentence was sized against — the offer while the migration
        // runs, and the one that was pressed and could not be taken. The last is the state worth
        // looking at: the button keeps its numbers and dims rather than being replaced by a
        // different login nobody chose.
        let limitEscapeOffers: [LimitEscapeStripView.Offer] = [
            LimitEscapeStripView.Offer(
                accountName: "Nova Hartley",
                reading: "5h 12% · 7d 40%",
                offersWaitForReset: true,
                resetHint: "9:40pm (Europe/Rome)"
            ),
            LimitEscapeStripView.Offer(
                offersWaitForReset: true,
                resetHint: "9:40pm (Europe/Rome)"
            ),
            LimitEscapeStripView.Offer(
                accountName: "Nova Hartley",
                reading: "5h 12% · 7d 40%",
                offersWaitForReset: true,
                resetHint: "9:40pm (Europe/Rome)",
                busy: .moveAccount
            ),
            LimitEscapeStripView.Offer(
                accountName: "Nova Hartley",
                reading: "5h 94% · 7d 40%",
                offersWaitForReset: true,
                resetHint: "9:40pm (Europe/Rome)",
                problem: "Nova Hartley is close to its own limit now."
            ),
            // The user's own line, which wears the conduct mark rather than the triangle and
            // carries a Lift instead of a ✕. Three of them, because the ledger is the point: the
            // hold on its own, the hold after the ladder has run, and the honest one where
            // Threading can stop delivering but cannot tell whether anything is running.
            .curfew(line: "Curfew since 04:00 · wrap-up sent 03:50"),
            .curfew(
                line: "Curfew since 04:00 · wrap-up sent 03:50 · interrupted 04:05 ×2"
            ),
            .curfew(
                line: "Curfew since 04:00 · Threading cannot tell whether this session is "
                    + "working, so it only stops delivering messages."
            )
        ]
        let limitEscapeStrips = NSStackView(views: limitEscapeOffers.map { offer in
            let strip = LimitEscapeStripView()
            strip.setOffer(offer)
            strip.onDismiss = { [weak self] in
                self?.showReceipt(L10n.string("Escape suggestion dismissed."))
            }
            strip.onContinue = { [weak self] in
                self?.showReceipt(L10n.string("Continuing on the other login."))
            }
            strip.onWaitForReset = { [weak self] in
                self?.showReceipt(L10n.string("Continuing when the window resets."))
            }
            strip.onLiftCurfew = { [weak self] in
                self?.showReceipt(L10n.string("Curfew lifted."))
            }
            return strip
        })
        limitEscapeStrips.orientation = .vertical
        limitEscapeStrips.alignment = .leading
        limitEscapeStrips.spacing = Design.Spacing.small

        // Both scopes and both notes, because the outline's whole job is to stay legible when a
        // proposal names more than a couple of directories: a project checkout whose rows share a
        // prefix, and a temporary cache whose heading is the reason it is safe.
        let storageProposalOutline = StorageProposalOutlineView(
            outline: StorageCleanupOutline(sections: [
                StorageCleanupOutline.Section(
                    heading: "Threading · main checkout",
                    subheading: "~/repo/AnotherTerminal",
                    byteCount: 41_000_000_000,
                    rows: [
                        StorageCleanupOutline.Row(
                            depth: 0,
                            label: "web",
                            byteCount: 3_400_000_000,
                            note: nil,
                            isDirectory: false
                        ),
                        StorageCleanupOutline.Row(
                            depth: 1,
                            label: "node_modules",
                            byteCount: 3_400_000_000,
                            note: nil,
                            isDirectory: true
                        ),
                        StorageCleanupOutline.Row(
                            depth: 0,
                            label: ".build",
                            byteCount: 37_600_000_000,
                            note: "written 2 minutes ago",
                            isDirectory: true
                        ),
                    ]
                ),
                StorageCleanupOutline.Section(
                    heading: "Left over from deleted workspaces",
                    subheading: "/private/tmp",
                    byteCount: 13_400_000_000,
                    rows: [
                        StorageCleanupOutline.Row(
                            depth: 0,
                            label: "verify-dd",
                            byteCount: 9_100_000_000,
                            note: "built for App.xcodeproj, which no longer exists",
                            isDirectory: true
                        ),
                        StorageCleanupOutline.Row(
                            depth: 0,
                            label: "dd-snap",
                            byteCount: 4_300_000_000,
                            note: "built for Old.xcodeproj, which no longer exists",
                            isDirectory: true
                        ),
                    ]
                ),
            ]),
            accessibilityLabel: "Proposed cleanup"
        )

        let outboxRail = ConversationOutboxRailView()
        var outboxRows: [ConversationOutboxRailView.Row] = [
            ConversationOutboxRailView.Row(
                id: ConversationMessageID(),
                summary: "Then run the tests and fix whatever fails.",
                state: .started
            ),
            ConversationOutboxRailView.Row(
                id: ConversationMessageID(),
                summary: "Add a rendered-state test for the new rail.",
                state: .queued
            ),
            ConversationOutboxRailView.Row(
                id: ConversationMessageID(),
                summary: "Update the architecture note when it settles.",
                state: .queued
            )
        ]
        outboxRail.setRows(outboxRows)
        outboxRail.onMove = { [weak self] from, to in
            let pending = outboxRows.indices.filter { outboxRows[$0].state.isPending }
            guard pending.indices.contains(from), pending.indices.contains(to) else { return }
            outboxRows.swapAt(pending[from], pending[to])
            outboxRail.setRows(outboxRows)
            self?.showReceipt(L10n.string("Reordered the queue."))
        }
        outboxRail.onRemove = { [weak self] id in
            outboxRows.removeAll { $0.id == id }
            outboxRail.setRows(outboxRows)
            self?.showReceipt(L10n.string("Removed a queued message."))
        }
        outboxRail.onEdit = { [weak self] _ in
            self?.showReceipt(L10n.string("Opened a queued message for editing."))
        }

        // Armed, it swallows key equivalents, so a chord that is already a menu shortcut can be
        // pressed here and captured rather than firing its command — which is the behaviour worth
        // being able to try by hand.
        let recorder = ShortcutRecorderView(
            shortcut: KeyboardShortcut(key: "r", modifiers: [.command, .shift])
        )
        recorder.onRecord = { [weak self] shortcut in
            self?.showReceipt(
                L10n.format(
                    "ShortcutRecorderView captured %@.",
                    shortcut?.displayString ?? L10n.string("no shortcut")
                )
            )
        }

        let unboundRecorder = ShortcutRecorderView(shortcut: nil)
        let disabledRecorder = ShortcutRecorderView(
            shortcut: KeyboardShortcut(key: "q", modifiers: .command)
        )
        disabledRecorder.isEnabled = false

        return section(
            "Text input",
            note: "Focus rings, placeholders, selection, multiline growth, Return, and scrolling are live.",
            rows: [
                story(
                    "ThemedTextField & ThemedSearchField",
                    "Editable, search-shaped, and disabled states.",
                    row([field, search, disabled])
                ),
                story(
                    "ThemedSecureField",
                    "The same well with AppKit's secure cell inside it, so masking, the "
                        + "pasteboard rules and the input-method log stay where the system puts "
                        + "them. Deliberately no reveal control: a field that can be un-masked "
                        + "puts a password on screen while an agent may be driving the app "
                        + "beside it.",
                    row([secure])
                ),
                story(
                    "SearchMatchLabel",
                    "The run a query accounts for takes weight and a ground — both, so a match "
                        + "survives Differentiate Without Colour. Paste the whole ID to see a "
                        + "line shorter than the query still answer for itself.",
                    matchStory
                ),
                story(
                    "ProseLabel",
                    "Conversation prose — a message, a reply while it streams — in the reading "
                        + "size and its leading, rebuilt when the theme or text size moves. "
                        + "Switch Text size in Settings to watch it re-set.",
                    proseSample()
                ),
                story(
                    "SearchResultRowView",
                    "One destination a search turned up: the matched words marked on the "
                        + "title, the path underneath. These rows follow the query field "
                        + "above; hover, press, Space and the focus ring are live.",
                    resultRows
                ),
                story(
                    "RevealHighlightView",
                    "The wash a search leaves on the row it scrolled to — the search-match "
                        + "ground fading in, standing a beat, and leaving. Flash replays it; "
                        + "the hold survives Reduce Motion because a hold is not movement.",
                    revealStory
                ),
                story(
                    "ShortcutRecorderView",
                    "Click one and press a chord. Escape cancels, Delete clears; the third is fixed.",
                    row([recorder, unboundRecorder, disabledRecorder])
                ),
                story(
                    "ThemedTextView, ThemedScrollView & ThemedClipView",
                    "The scroll factory composes all three boundaries.",
                    scrollingText
                ),
                story(
                    "PromptView",
                    "Growing composer, submission, paste, and file-drop behavior.",
                    prompt
                ),
                story(
                    "PromptView · control row",
                    "The chat reply's shape: what the message is sent with sits inside the box, "
                        + "and the send finishes the row.",
                    replyPrompt
                ),
                story(
                    "ConversationContextRailView",
                    "Reference and comment receipts. Open either chip to comment or remove it.",
                    contextRail
                ),
                story(
                    "ConversationQuestionCard, ConversationChoiceRow & ConversationDecisionHeader",
                    "Choose or write an answer, review the next page, then send explicitly. "
                        + "Cancel declines the request; selecting a choice alone sends nothing.",
                    makeConversationQuestionStory()
                ),
                story(
                    "ConversationOutboxRailView",
                    "Messages waiting to be sent. Drag a waiting row to reorder it, click one to "
                        + "edit it, ⌘↑/⌘↓ from the keyboard. The row already handed to the agent "
                        + "offers neither, because it is no longer ours to withdraw.",
                    outboxRail
                ),
                story(
                    "ScheduledMessageStripView",
                    "Messages waiting for a later moment, above the queue waiting only for this "
                        + "turn. Ordered by the clock rather than by hand, so no row drags — "
                        + "click one to open it, ✕ to unschedule it, and Send now where the "
                        + "clock has stopped being the thing to say.",
                    scheduledStrip
                ),
                story(
                    "ScheduledSessionPlaceholderView",
                    "The frozen brief and launch decisions for a conversation waiting on its "
                        + "trigger. Start now and Cancel schedule exercise the two exits.",
                    scheduledSessionPlaceholder
                ),
                story(
                    "StorageProposalOutlineView",
                    "What a cleanup proposal actually says, folded twice: by the heading a "
                        + "directory belongs to, then by the path segments its rows share. A "
                        + "level naming one thing is an indent rather than a line of its own, "
                        + "and a branch carries the total underneath it without being counted "
                        + "as a directory. The two notes that change the decision — something "
                        + "writing there now, and the workspace a cache was built for — sit "
                        + "beside the rows that carry them.",
                    storageProposalOutline
                ),
                story(
                    "LimitEscapeStripView",
                    "One ribbon for every standing reason a conversation has stopped. Four "
                        + "provider states first: the offer, the offer with no login to move to, "
                        + "the same offer being carried out, and one that could not be taken. "
                        + "Then three curfews — the user's own line, which wears the conduct mark "
                        + "rather than the triangle, ends with Lift rather than a ✕, and states "
                        + "plainly where Threading cannot tell whether the session is working. "
                        + "The button names the whole action, which is why pressing it asks "
                        + "nothing further.",
                    limitEscapeStrips
                )
            ]
        )
    }

    private func makeConversationQuestionStory() -> NSView {
        let request = ConversationQuestionRequest(id: UUID(), questions: [
            .init(id: "density", header: "Density",
                  prompt: "How much work detail should the chat show?",
                  options: [
                    .init(label: "Compact", detail: "Keep completed work behind a disclosure."),
                    .init(label: "Expanded", detail: "Show every step in the transcript.")
                  ], allowsOther: true),
            .init(id: "review", header: "Review",
                  prompt: "What should we check first?",
                  options: [
                    .init(label: "Interactions", detail: "Check scrolling and keyboard behavior."),
                    .init(label: "Appearance", detail: "Check the light and dark themes.")
                  ], allowsOther: false)
        ], blocksTurn: true)
        return ConversationQuestionCard(request: request) { [weak self] answers in
            self?.showReceipt(answers?.sorted { $0.key < $1.key }
                .map { $0.value }.joined(separator: " · ") ?? L10n.string("Cancel"))
        }
    }

    private func makeSpectrumStory() -> NSView {
        let reading = AudioSpectrumView()
        reading.freezePresentationForTesting(AudioSpectrum(
            level: 0.65, bands: [0.2, 0.45, 0.8, 1, 0.7, 0.5, 0.3, 0.1]
        ))
        let unavailable = AudioSpectrumView()
        unavailable.freezePresentationForTesting(nil)
        return row([reading, unavailable])
    }

    private func makeFeedbackSection() -> NSView {
        spinner.isAnimating = true
        spinner.setAccessibilityLabel(L10n.string("Working"))

        let spinnerButton = button("Stop spinner", action: #selector(toggleSpinner))
        spinnerButton.setAccessibilityIdentifier("gallery.spinner.toggle")

        for orb in workingOrbs {
            orb.setAccessibilityLabel(
                L10n.format("%@ orb", orb.state.localizedLabel)
            )
        }
        let orbButton = button("Hide orbs", action: #selector(toggleWorkingOrb))
        orbButton.setAccessibilityIdentifier("gallery.working-orb.toggle")
        let orbVariantRows = stride(from: 0, to: workingOrbs.count, by: 3).map { start in
            row(workingOrbs[start..<min(start + 3, workingOrbs.count)].map { orb in
                labelledControl(orb.state.localizedLabel, control: orb)
            })
        }
        let orbVariants = NSStackView(views: orbVariantRows)
        orbVariants.orientation = .vertical
        orbVariants.alignment = .leading
        orbVariants.spacing = Design.Spacing.medium

        morphingTitle.applyFont(.emphasizedBody)
        morphingTitle.setStringValue("Rename this conversation", animated: false)
        morphingTitle.translatesAutoresizingMaskIntoConstraints = false
        morphingTitle.widthAnchor.constraint(equalToConstant: 260).isActive = true
        let morphButton = button("Preview rename", action: #selector(previewTitleMorph))

        morphingBlock.applyFont(.emphasizedBody)
        morphingBlock.setStringValue(initialGreeting ?? ComposerGreeting.message(), animated: false)
        // A floor rather than a width: the block is as wide as its widest line, and a story whose
        // button slid left and right with the greeting it was previewing would be demonstrating
        // the row rather than the component.
        morphingBlock.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        let blockButton = button("Preview block", action: #selector(previewBlockMorph))

        progressBar.progress = progress
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true

        let less = button("−10%", action: #selector(decreaseProgress))
        let more = button("+10%", action: #selector(increaseProgress))

        configureActivityMap()
        let reads = button("Agent reads", action: #selector(demoAgentReads))
        reads.setAccessibilityIdentifier("gallery.activity-map.reads")
        let edits = button("Agent edits", action: #selector(demoAgentEdits))
        edits.setAccessibilityIdentifier("gallery.activity-map.edits")
        let activityButtons = NSStackView(views: [reads, edits])
        activityButtons.orientation = .vertical
        activityButtons.alignment = .leading
        activityButtons.spacing = Design.Spacing.small

        let horizontal = SeparatorView()
        horizontal.translatesAutoresizingMaskIntoConstraints = false
        horizontal.widthAnchor.constraint(equalToConstant: 180).isActive = true

        let vertical = SeparatorView(.vertical)
        vertical.translatesAutoresizingMaskIntoConstraints = false
        vertical.heightAnchor.constraint(equalToConstant: 34).isActive = true

        submissionStatus.show(L10n.string("Filing the issue on GitHub…"), tone: .working)
        let submitted = SubmissionStatusView()
        submitted.show(L10n.format("Filed as issue #%lld.", 42), tone: .done)
        let refused = SubmissionStatusView()
        refused.show(L10n.format("GitHub refused the report (%lld).", 403), tone: .failed)
        let submissionSamples = NSStackView(views: [submissionStatus, submitted, refused])
        submissionSamples.orientation = .vertical
        submissionSamples.alignment = .leading
        submissionSamples.spacing = Design.Spacing.small
        submissionSamples.setAccessibilityIdentifier("gallery.preview.submission-statuses")

        let runPlan = RunPlanDisclosureView()
        runPlan.update(RunProgress(steps: [
            .init(id: "inspect", title: L10n.string("Inspect the current state"), status: .completed),
            .init(id: "repair", title: L10n.string("Repair the loading path"), status: .inProgress),
            .init(id: "verify", title: L10n.string("Verify every surface"), status: .pending),
        ]))
        runPlan.widthAnchor.constraint(equalToConstant: 360).isActive = true

        let statusReceipt = ThemedStatusReceiptButton(
            target: self,
            action: #selector(buttonPressed)
        )
        statusReceipt.fragments = [
            L10n.string("6 passed"),
            L10n.string("2 skipped"),
            L10n.string("1 running"),
            L10n.string("1 timed out"),
        ]
        statusReceipt.image = ThemedStatusProgressRing.image(
            positive: 6,
            nonBlocking: 2,
            active: 1,
            negative: 1
        )
        statusReceipt.setAccessibilityHelp(L10n.string("Open checks"))
        statusReceipt.widthAnchor.constraint(equalToConstant: 360).isActive = true

        return section(
            "Feedback & separation",
            note: "Animation, determinate progress, and theme-weighted rules.",
            rows: [
                story(
                    "AudioSpectrumView",
                    "Eight bounded bands: a held reading beside unavailable audio. No capture is started.",
                    makeSpectrumStory()
                ),
                story(
                    "FactSheetView",
                    "Aligned facts with wrapped detail and a caution reading; text remains selectable.",
                    FactSheetView(facts: [
                        .init(label: L10n.string("Project"), value: L10n.string("Theme gallery"), detail: "/Projects/ThemeGallery"),
                        .init(label: L10n.string("Account"), value: L10n.string("Default account"), detail: L10n.string("No account was chosen."), tone: .caution),
                        .init(label: L10n.string("Permissions"), value: L10n.string("Read files and propose changes"))
                    ], width: 420)
                ),
                story(
                    "ConsequenceListView",
                    "What an action ends beside what it leaves: two short columns under tinted "
                        + "headings, as the Workroom Sign Out and Remove sheets show them.",
                    ConsequenceListView(
                        ends: [L10n.string("The app on every device"),
                               L10n.string("Their sign-in and browsers"),
                               L10n.string("Links that were never used")],
                        stays: [L10n.string("The person"),
                                L10n.string("Their rooms, questions and answers"),
                                L10n.string("Chats shared with them")]
                    )
                ),
                story(
                    "ThemedSpinner",
                    "Indeterminate activity with a real start/stop state.",
                    row([spinner, spinnerButton])
                ),
                story(
                    "RunPlanDisclosureView",
                    "A live plan summary whose full-row button opens the reusable checklist.",
                    runPlan
                ),
                story(
                    "ThemedStatusReceiptButton",
                    "Complete provider outcomes wrap as units; press the receipt like its card row.",
                    statusReceipt
                ),
                story(
                    "ThemedStatusBadge",
                    "A state in a word or two on its tone's quiet plate, with a dot for anyone "
                        + "who does not read colour.",
                    makeStatusBadgeSample()
                ),
                story(
                    "ThemedIconTile",
                    "The mark a feature row leads with, so a list scans by shape before it is read.",
                    makeIconTileSample()
                ),
                story(
                    "ThemedStickerBadge",
                    "A count or a branch name set as a tilted price sticker — what a theme "
                        + "whose badges are stickers shows in place of a quiet mark.",
                    makeStickerBadgeSample()
                ),
                story(
                    "DiffSkeletonView",
                    "The ghost a review row holds while its diff is deferred. Each file's "
                        + "own added and removed counts split the changed run, so the "
                        + "silhouette never invents a removal the file does not have.",
                    row(galleryDiffSkeletons())
                ),
                story(
                    "WorkingOrbView",
                    "All nine theme-accented variants. A conversation chooses one per turn; "
                        + "visibility starts and idles its animation.",
                    row([orbVariants, orbButton])
                ),
                story(
                    "MorphingTitleLabel",
                    "The selected chat-name effect with fixed, app-owned timing.",
                    row([morphingTitle, morphButton])
                ),
                story(
                    "MorphingMultilineTitleLabel",
                    "A block of authored lines that morphs one line at a time. These are the "
                        + "composer's own two values: a greeting on one line against a manager's "
                        + "brief on three, so the block gains and loses lines as it goes.",
                    row([morphingBlock, blockButton])
                ),
                story(
                    "ThemedProgressBar",
                    "Clamped determinate progress without a stock slider.",
                    row([less, progressBar, progressLabel, more])
                ),
                story(
                    "ThemedScrubber",
                    "A position the user sets. Drag it, or traverse to it and use the arrow "
                        + "keys — Shift for the fine step. The receipt below tells the travel "
                        + "from the commit: a seek happens once, at the end.",
                    makeScrubberSample()
                ),
                story(
                    "MediaDocumentPlayerView",
                    "A document that varies over time, drawn by the host. The registry decodes "
                        + "it, the player owns the clock, and the clock stops the moment nothing "
                        + "can see it — another tab, a collapsed pane, an occluded window.",
                    makeMediaPlayerSample()
                ),
                story(
                    "MediaDocumentCanvasView",
                    "The bounded surface a document is drawn on. Its three grounds: the pane’s "
                        + "own surface, the checkerboard that says the document has "
                        + "transparency, and nothing at all.",
                    row(makeMediaCanvasSamples())
                ),
                story(
                    "MediaPlaybackOverlayView",
                    "The movie's centred Play action. Start it and the control clears from the "
                        + "frame; hover the movie to bring Pause back.",
                    makePlaybackOverlaySample()
                ),
                story(
                    "MediaTransportView",
                    "The transport a host-owned media player wears: play/pause, the scrubber "
                        + "and a monospaced-digit reading. It owns no clock — it states what it "
                        + "was told and raises what the user did.",
                    makeTransportSample()
                ),
                story(
                    "FileActivityMapView",
                    "Every tracked file as a mark: reads glow in the secondary tier, edits in "
                        + "the accent, both fading to a residual. Hover names the file.",
                    row([activityMapView, activityButtons])
                ),
                story(
                    "AgentWorkSummaryView",
                    "The bounded Activity overview above the filesystem tree: the "
                        + "repository atlas, action ribbon, counts, and recent agents share one "
                        + "stable file axis even when the checkout has thousands of files.",
                    AgentWorkSummaryGalleryStory.makeView()
                ),
                story(
                    "AgentActivityBeamView",
                    "The System-theme activity ring around a live surface. Cycle idle, one agent, "
                        + "and three agents at top effort; styled themes intentionally decline it.",
                    makeAgentActivityBeamSample()
                ),
                story(
                    "SeparatorView",
                    "Horizontal and vertical orientations use the theme’s divider and border weight.",
                    row([horizontal, vertical])
                ),
                story(
                    "ThemedWarningMark",
                    "A stop nobody typed — the mark a session wears when its account’s usage "
                        + "limit is spent. Negative and warning roles, and corners taken from "
                        + "the theme: square a style’s panels and this squares with them.",
                    row(warningMarkSamples())
                ),
                story(
                    "GlyphView",
                    "Tinted template glyphs drawn on the device pixel grid; a slot caps foreign artwork.",
                    row(glyphSamples())
                ),
                story(
                    "ThemedFloatingGlyphView",
                    "The marks app-owned floating content names semantically. Switch to a period "
                        + "theme: every one of them drops its SF Symbol for the one-bit mark that "
                        + "material draws instead.",
                    row(floatingGlyphSamples())
                ),
                story(
                    "SubmissionStatusView",
                    "How a submitted thing ended. Press each: the wording and the glyph carry "
                        + "the outcome, so it survives Differentiate Without Colour — and every "
                        + "change announces itself to VoiceOver.",
                    row([submissionSamples, submissionButtons()])
                ),
                story(
                    "TerminalStatusBanner",
                    "What a terminal cannot say itself — here, a remote host out of reach while "
                        + "its agent keeps running. Inked from the backdrop it floats on, capped "
                        + "in width, and read by VoiceOver as one element.",
                    galleryTerminalStatusBanner()
                )
            ]
        )
    }

    private func galleryTerminalStatusBanner() -> NSView {
        let banner = TerminalStatusBanner(symbol: "server.rack", identifier: "gallery.preview.terminal-status-banner")
        banner.show(
            title: L10n.format("Reconnecting to %@…", "raspberrypi"),
            detail: L10n.format("Couldn’t reach it. Trying again in %lld s.", 5)
        )
        return banner
    }

    private func makeUsageAnalyticsSection() -> NSView {
        galleryUsageChart.setModel(
            galleryChartModel(alternate: galleryUsageChartShowsAlternateData),
            animated: false
        )
        galleryStackedUsageChart.setModel(
            galleryStackedChartModel(alternate: galleryUsageChartShowsAlternateData),
            animated: false
        )
        galleryUsageChart.translatesAutoresizingMaskIntoConstraints = false
        galleryUsageChart.widthAnchor.constraint(equalToConstant: 820).isActive = true
        galleryStackedUsageChart.translatesAutoresizingMaskIntoConstraints = false
        galleryStackedUsageChart.widthAnchor.constraint(equalToConstant: 820).isActive = true
        gallerySparkline.widthAnchor.constraint(equalToConstant: 360).isActive = true

        let switchData = button("Switch data", action: #selector(toggleGalleryUsageChart))
        let chartSample = NSStackView(views: [galleryUsageChart, switchData])
        chartSample.orientation = .vertical
        chartSample.alignment = .leading
        chartSample.spacing = Design.Spacing.small

        let switchStackedData = button("Switch data", action: #selector(toggleGalleryUsageChart))
        let stackedChartSample = NSStackView(views: [galleryStackedUsageChart, switchStackedData])
        stackedChartSample.orientation = .vertical
        stackedChartSample.alignment = .leading
        stackedChartSample.spacing = Design.Spacing.small

        let switchSparklineData = button(
            "Switch data",
            action: #selector(toggleGalleryUsageChart)
        )
        let sparklineSample = NSStackView(views: [gallerySparkline, switchSparklineData])
        sparklineSample.orientation = .vertical
        sparklineSample.alignment = .leading
        sparklineSample.spacing = Design.Spacing.small

        let dashboard = galleryUsageDashboardFixture()
        dashboard.translatesAutoresizingMaskIntoConstraints = false
        dashboard.widthAnchor.constraint(equalToConstant: 820).isActive = true

        return section(
            "Usage analytics",
            note: "Provider-neutral charts and the retained dashboard they compose.",
            rows: [
                story(
                    "ThemedBarSparklineView",
                    "A compact accessible trend for a card; switch the fixed-size aggregate in place.",
                    sparklineSample
                ),
                story(
                    "ThemedTimeSeriesChartView",
                    "Hover or arrow through points, then switch data to inspect the interrupted morph animation.",
                    chartSample
                ),
                story(
                    "ThemedStackedBandChartView",
                    "Hover or arrow through points, then switch data to inspect the interrupted morph animation.",
                    stackedChartSample
                ),
                story(
                    "ChartCardView",
                    "What an agent's display_chart call draws: grouped bars, a stacked breakdown, and a horizontal ranking, all on the same renderer.",
                    galleryChartCards()
                ),
                story(
                    "ThemedChartPlaceholderView",
                    "What a chart says with no series: work in flight on the left, a finished empty answer on the right.",
                    galleryChartPlaceholders()
                ),
                story(
                    "UsageReadingLabel",
                    "Narrow the row and the reading gives up whole windows rather than characters: everything, then one complete window, then nothing.",
                    galleryUsageReadings()
                ),
                story(
                    "UsageLimitLegendView",
                    "One footer key names the user-authored marker shared by a group of provider "
                        + "gauges. Toggle it to verify that the line and its legend appear and "
                        + "leave as one semantic state.",
                    galleryUsageLimitLegend()
                ),
                story(
                    "ContextMeterView",
                    "How full a chat's context is against its auto-compact window: the fill is "
                        + "the context, the mark is where compaction fires, and one fact sits under "
                        + "each end. The second gauge has passed the warning point.",
                    galleryContextMeter()
                ),
                story(
                    "CompoundValueLabel",
                    "The same rule for plain segments — the info panel's CPU · memory reading: "
                        + "both parts, then one complete part, then nothing, never a number "
                        + "whose unit went missing.",
                    galleryCompoundValues()
                ),
                story(
                    "UsageDashboardView",
                    "Overview and Limit History are separate tabs; switch ranges or metrics to inspect the retained chart morph.",
                    dashboard
                )
            ]
        )
    }

    /// Three files whose counts pull the changed run three different ways. Side by side is the
    /// only way to see that the silhouette follows the numstat rather than repeating one shape.
    private func galleryDiffSkeletons() -> [NSView] {
        [(added: 180, removed: 4), (added: 6, removed: 140), (added: 64, removed: 58)]
            .map { counts in
                let skeleton = DiffSkeletonView(added: counts.added, removed: counts.removed)
                skeleton.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    skeleton.widthAnchor.constraint(equalToConstant: 190),
                    skeleton.heightAnchor.constraint(equalToConstant: 150)
                ])
                return skeleton
            }
    }

    /// The two states side by side, which is the only way to see that they do not look alike.
    private func galleryChartPlaceholders() -> NSView {
        let loading = ThemedStackedBandChartView(frame: .zero)
        loading.setModel(ThemedChartModel(
            title: L10n.string("Daily usage"),
            accessibilitySummary: L10n.string("Reading usage sources…"),
            series: [],
            emptyMessage: L10n.string("Reading usage sources…"),
            emptyDetail: L10n.format(
                "%@ · %@",
                "Claude Code",
                L10n.format("%lld sources read", 128)
            ),
            placeholder: .loading(progress: 0.42)
        ), animated: false)

        let empty = ThemedTimeSeriesChartView(frame: .zero)
        empty.setModel(ThemedChartModel(
            title: L10n.string("Daily usage"),
            accessibilitySummary: L10n.string("No usage recorded yet"),
            series: [],
            emptyMessage: L10n.string("No usage recorded yet"),
            emptyDetail: L10n.string("Cost and tokens appear here once an agent session has run.")
        ), animated: false)

        let row = NSStackView(views: [loading, empty])
        row.orientation = .horizontal
        row.distribution = .fillEqually
        row.spacing = Design.Spacing.medium
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: 820).isActive = true
        return row
    }

    @objc private func toggleGalleryUsageChart() {
        galleryUsageChartShowsAlternateData.toggle()
        galleryUsageChart.setModel(
            galleryChartModel(alternate: galleryUsageChartShowsAlternateData),
            animated: true
        )
        galleryStackedUsageChart.setModel(
            galleryStackedChartModel(alternate: galleryUsageChartShowsAlternateData),
            animated: true
        )
        let values = galleryUsageChartShowsAlternateData
            ? [8, 6, 7, 5, 3, 0, 9, 4, 2, 6, 1, 5]
            : [1, 2, 0, 3, 4, 2, 7, 5, 8, 4, 10, 12]
        gallerySparkline.setValues(
            values.map(Double.init),
            accessibilityLabel: L10n.string("Commits by week, oldest to newest")
        )
        showReceipt(L10n.string("Switched the chart data."))
    }

    private func galleryChartModel(alternate: Bool) -> ThemedChartModel {
        let calendar = Calendar.autoupdatingCurrent
        let today = calendar.startOfDay(for: Date())
        let start = calendar.date(byAdding: .day, value: -20, to: today) ?? today
        var primary: [ThemedChartPoint] = []
        primary.reserveCapacity(21)
        for index in 0...20 {
            let date = calendar.date(byAdding: .day, value: index, to: start) ?? start
            let value: Double = alternate
                ? 12.0 + Double((index * 11 + 7) % 25)
                : 8.0 + Double((index * 7 + 3) % 19)
            primary.append(
                ThemedChartPoint(
                    at: date,
                    value: value,
                    label: L10n.format("%lld requests", Int64(index + 12)),
                    detail: L10n.string("Observed")
                )
            )
        }

        var comparison: [ThemedChartPoint] = []
        comparison.reserveCapacity(11)
        for index in stride(from: 0, through: 20, by: 2) {
            let date = calendar.date(byAdding: .day, value: index, to: start) ?? start
            let value: Double = alternate
                ? 6.0 + Double((index * 5 + 9) % 14)
                : 10.0 + Double((index * 3 + 1) % 16)
            comparison.append(
                ThemedChartPoint(
                    at: date,
                    value: value,
                    label: L10n.format("%lld requests", Int64(index + 6)),
                    detail: L10n.string("Comparison")
                )
            )
        }
        let resetAt = calendar.date(byAdding: .day, value: 7, to: start) ?? start
        return ThemedChartModel(
            title: L10n.string("Usage over time"),
            accessibilitySummary: L10n.string("Two provider series with one recorded reset."),
            series: [
                ThemedChartSeries(
                    id: "gallery-primary",
                    title: L10n.string("Claude Code"),
                    points: primary,
                    style: .categorical(0),
                    fillsArea: true
                ),
                ThemedChartSeries(
                    id: "gallery-comparison",
                    title: L10n.string("Codex"),
                    points: comparison,
                    style: .categorical(1),
                    // A second translucent area turns the overlap into an unlabeled third
                    // colour. Keep the primary as the area and the comparison as a line, the
                    // same grammar the limit chart uses for measured versus projected data.
                    fillsArea: false
                )
            ],
            markers: [ThemedChartMarker(
                id: "gallery-reset",
                at: resetAt,
                title: L10n.string("Reset"),
                detail: L10n.string("Recorded reset boundary"),
                kind: .reset
            )],
            xRange: start...today,
            valueFormat: .number,
            showsLegend: true
        )
    }

    /// The three shapes an agent's chart takes, side by side, because they share one renderer
    /// and the only way to see that they agree is to see them together.
    private func galleryChartCards() -> NSView {
        let specs = [
            ChartSpec(
                title: L10n.string("Cold start by phase"),
                summary: nil,
                kind: .bar,
                categories: ["parse", "layout", "first paint"],
                series: [
                    ChartSpec.Series(
                        name: L10n.string("Before"),
                        values: [42, 31, 68],
                        details: nil,
                        emphasis: .negative
                    ),
                    ChartSpec.Series(
                        name: L10n.string("After"),
                        values: [26, 24, 39],
                        details: nil,
                        emphasis: .positive
                    )
                ],
                stacked: false,
                valueFormat: .number,
                unit: "ms",
                maximumValue: nil
            ),
            ChartSpec(
                title: L10n.string("Turn cost by part"),
                summary: nil,
                kind: .bar,
                categories: ["plan", "edit", "review"],
                series: [
                    ChartSpec.Series(
                        name: L10n.string("Input"), values: [0.4, 1.1, 0.6],
                        details: nil, emphasis: nil
                    ),
                    ChartSpec.Series(
                        name: L10n.string("Output"), values: [0.2, 0.9, 0.3],
                        details: nil, emphasis: nil
                    ),
                    ChartSpec.Series(
                        name: L10n.string("Cache"), values: [0.1, 0.2, 0.1],
                        details: nil, emphasis: nil
                    )
                ],
                stacked: true,
                valueFormat: .currency,
                unit: nil,
                maximumValue: nil
            ),
            ChartSpec(
                title: L10n.string("Slowest tests"),
                summary: nil,
                kind: .ranking,
                categories: [
                    "ReflowTests", "ConversationRenderTests", "GitReviewTests", "ThemeTests"
                ],
                series: [
                    ChartSpec.Series(
                        name: L10n.string("Duration"), values: [12.4, 9.1, 4.6, 1.2],
                        details: nil, emphasis: nil
                    )
                ],
                stacked: false,
                valueFormat: .number,
                unit: "s",
                maximumValue: nil
            )
        ]

        let stack = NSStackView(views: specs.map(ChartCardView.init(spec:)))
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.Spacing.large
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.widthAnchor.constraint(equalToConstant: 520).isActive = true
        return stack
    }

    private func galleryStackedChartModel(alternate: Bool) -> ThemedChartModel {
        let calendar = Calendar.autoupdatingCurrent
        let today = calendar.startOfDay(for: Date())
        let start = calendar.date(byAdding: .day, value: -20, to: today) ?? today
        let titles = [
            L10n.string("Claude Code"),
            L10n.string("Codex"),
            L10n.string("Grok")
        ]
        let series = titles.enumerated().map { seriesIndex, title in
            ThemedChartSeries(
                id: "gallery-stacked-\(seriesIndex)",
                title: title,
                points: (0...20).map { pointIndex in
                    let shiftedIndex = pointIndex + seriesIndex * 3 + (alternate ? 5 : 0)
                    let value = 3 + Double((shiftedIndex * (seriesIndex + 4)) % 13)
                    return ThemedChartPoint(
                        at: calendar.date(byAdding: .day, value: pointIndex, to: start) ?? start,
                        value: value,
                        label: L10n.format("%lld requests", Int64(value)),
                        detail: L10n.string("Observed")
                    )
                },
                style: .categorical(seriesIndex),
                fillsArea: true
            )
        }
        return ThemedChartModel(
            title: L10n.string("Usage over time"),
            accessibilitySummary: L10n.string("Usage over time"),
            series: series,
            xRange: start...today,
            valueFormat: .number
        )
    }

    /// The info panel's shape in miniature: sections as Settings-style cards on one ink column —
    /// a heading with its aside, a table under its column titles with a subheading and an
    /// indented line, the footnote under a card, a process row in the same columns' terms, and
    /// the note an empty card speaks with.
    private func makePanelListSample() -> NSView {
        let list = PanelListView(rowSpacing: Design.Spacing.hairline)

        let usageTitles = [L10n.string("Tokens"), L10n.string("Cost")]
        let usageCells = [["186K", "$1.42 est."], ["72K", ""]]
        let usageColumns = CompoundValueLabel.columnWidths(titles: usageTitles, rows: usageCells, face: .numericBody)
        list.addSection(L10n.string("Usage"), aside: L10n.format("Updated %@", UsageFormat.age(of: Date())))
        list.addCard([
            PanelListView.ColumnHeader(
                titles: usageTitles,
                columnWidths: usageColumns,
                trailingInset: Design.Spacing.inset
            ),
            galleryReceiptRow(
                L10n.string("Total"),
                L10n.format("%lld requests", Int64(8)),
                cells: usageCells[0],
                columns: usageColumns
            ),
            PanelListView.Subheading(L10n.string("Token breakdown"), leadingInset: Design.Spacing.inset),
            galleryReceiptRow(
                L10n.string("Input"),
                L10n.string("Uncached input"),
                cells: usageCells[1],
                columns: usageColumns,
                indentLevel: 1
            )
        ], divided: false)
        list.addFootnote(L10n.string("Lifetime transcript index"))

        let processTitles = [L10n.string("CPU"), L10n.string("Memory")]
        let processCells = ["3%", "96 MB"]
        list.addSection(L10n.string("Processes"))
        list.addCard([
            PanelListView.ColumnHeader(
                titles: processTitles,
                columnWidths: CompoundValueLabel.columnWidths(
                    titles: processTitles,
                    rows: [processCells],
                    face: .numericBody
                ),
                trailingInset: Design.Spacing.inset
            ),
            SessionInfoRowView(
                symbolName: "circle.fill",
                symbolColor: Design.Status.positive,
                primary: "node",
                secondary: "50301",
                valueSegments: processCells,
                placement: .card,
                columnWidths: CompoundValueLabel.columnWidths(
                    titles: processTitles,
                    rows: [processCells],
                    face: .numericBody
                ),
                accessibilityLabel: L10n.format("%@ · process %lld", "node", Int64(50301))
            )
        ], divided: false)

        list.addSection(L10n.string("Ports"))
        list.addCard([PanelListView.CardNote(L10n.string("Nothing listening."), continuesRowAbove: false)])

        list.widthAnchor.constraint(equalToConstant: PanelListStory.width).isActive = true
        list.heightAnchor.constraint(equalToConstant: PanelListStory.height).isActive = true
        return list
    }

    private func galleryReceiptRow(
        _ title: String,
        _ detail: String,
        cells: [String],
        columns: [CGFloat],
        indentLevel: Int = 0
    ) -> SessionInfoRowView {
        SessionInfoRowView(
            symbolName: nil,
            symbolColor: Design.Text.secondary,
            primary: title,
            secondary: detail,
            valueSegments: cells,
            face: .receipt,
            placement: .card,
            columnWidths: columns,
            indentLevel: indentLevel,
            accessibilityLabel: ([title, detail] + cells).filter { !$0.isEmpty }.joined(separator: ", ")
        )
    }

    private enum PanelListStory {
        static let width: CGFloat = 320
        static let height: CGFloat = 400
    }

    /// The pane over a fixed reading. Its controller is the gallery's child, so its buttons keep
    /// a target; what they ask for is shown as a receipt rather than performed.
    private func makeWorkroomPaneSample() -> NSView {
        let pane = WorkroomPaneViewController()
        addChild(pane)
        let host = pane.fixedSizeHost(GalleryWorkroomSample.size)
        pane.onAction = { [weak self] action in
            self?.showReceipt(L10n.format("Workroom pane asked for %@", String(describing: action)))
        }
        pane.apply(GalleryWorkroomSample.presentation)
        return host
    }

    /// The reading at three widths: whole, one complete segment, nothing.
    private func galleryCompoundValues() -> NSView {
        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Design.Spacing.small

        for width in [110.0, 40.0, 8.0] as [CGFloat] {
            let value = CompoundValueLabel()
            value.segments = ["12%", "248 MB"]
            value.widthAnchor.constraint(equalToConstant: width).isActive = true
            value.heightAnchor.constraint(
                equalToConstant: value.intrinsicContentSize.height
            ).isActive = true
            column.addArrangedSubview(value)
        }
        return column
    }

    /// One reading at three widths, which is the whole of what this component decides: the row
    /// it stands in is what varies in the app, and a still of it at one width says nothing.
    private func galleryUsageReadings() -> NSView {
        let readings = [
            AccountUsage.Reading(name: "5h", value: "86%", severity: .warning, fraction: 0.86),
            AccountUsage.Reading(name: "7d", value: "41%", severity: .normal, fraction: 0.41)
        ]

        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Design.Spacing.small

        for width in [160.0, 60.0, 24.0] as [CGFloat] {
            let line = UsageReadingLabel()
            line.readings = readings
            line.widthAnchor.constraint(equalToConstant: width).isActive = true
            line.heightAnchor.constraint(
                equalToConstant: line.intrinsicContentSize.height
            ).isActive = true
            column.addArrangedSubview(line)
        }
        return column
    }

    private func galleryContextMeter() -> NSView {
        let window = 500_000
        let threshold = window - ClaudeAutoCompactWindow.compactionReserve
        let meters = [38_300, 431_000].map { tokens -> ContextMeterView in
            let meter = ContextMeterView(leadingInset: 0, accessibilityLabel: L10n.string("Context"))
            meter.apply(ContextMeterView.Reading(
                fraction: Double(tokens) / Double(window),
                mark: Double(threshold) / Double(window),
                leadingText: L10n.format("%@ in context", ClaudeAutoCompactWindow.label(tokens: tokens)),
                trailingText: L10n.format(
                    "Compacts at about %@",
                    ClaudeAutoCompactWindow.label(tokens: threshold)
                ),
                isNearlyFull: Double(tokens) / Double(threshold) >= TurnStatusText.contextWarningFraction,
                spokenValue: nil
            ))
            return meter
        }

        let column = NSStackView(views: meters)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Design.Spacing.medium
        return column
    }

    private func galleryUsageLimitLegend() -> NSView {
        let bar = UsageBarView()
        bar.fraction = 0.68
        bar.tint = Design.Status.warning
        bar.timeMark = 0.42
        bar.capMark = 0.55
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.widthAnchor.constraint(equalToConstant: 280).isActive = true
        bar.heightAnchor.constraint(equalToConstant: bar.intrinsicContentSize.height).isActive = true

        let legend = UsageLimitLegendView()
        let toggle = ThemedCheckbox(title: L10n.string("Your limit")) { state in
            let showsLimit = state == .on
            bar.capMark = showsLimit ? 0.55 : nil
            legend.isHidden = !showsLimit
        }
        toggle.state = .on

        let column = NSStackView(views: [bar, legend, toggle])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Design.Spacing.small
        return column
    }

    private func galleryUsageDashboardFixture() -> UsageDashboardView {
        let dashboard = UsageDashboardView()
        let calendar = Calendar.autoupdatingCurrent
        let today = calendar.startOfDay(for: Date())
        let origins: [UsageOrigin] = [
            .direct(.claude),
            .direct(.codex),
            .direct(.grok),
            .direct(.openCode),
            .openCode(providerID: "openrouter")
        ]
        var cells: [TranscriptUsageReport.Cell] = []
        for dayIndex in 0..<35 {
            let day = calendar.date(byAdding: .day, value: -dayIndex, to: today) ?? today
            for (routeIndex, origin) in origins.enumerated() {
                let wave = 0.45 + Double((dayIndex * (routeIndex + 2)) % 9) / 10
                let cost = wave * Double(routeIndex + 1) * 0.72
                cells.append(TranscriptUsageReport.Cell(
                    day: day,
                    origin: origin,
                    accountID: "\(origin.runtimeID):gallery",
                    accountName: L10n.string("Personal"),
                    model: galleryModelName(for: origin),
                    checkoutPath: "/component-gallery/project-\(dayIndex % 12)",
                    checkoutLabel: L10n.format("Project %lld", Int64(dayIndex % 12 + 1)),
                    tokens: UsageTokenCounts(
                        uncachedInput: Int64(cost * 110_000),
                        cachedInput: Int64(cost * 360_000),
                        cacheWrite: Int64(cost * 24_000),
                        output: Int64(cost * 58_000),
                        reasoning: Int64(cost * 8_000)
                    ),
                    providerReportedCostUSD: origin.billingProviderID == "openrouter" ? cost : 0,
                    catalogCostUSD: origin.billingProviderID == "openrouter" ? 0 : cost,
                    unpricedTokens: origin.runtimeID == AgentKind.grok.rawValue
                        ? Int64(cost * 18_000) : 0,
                    cacheSavingsUSD: cost * 2.1,
                    records: 5 + (dayIndex + routeIndex) % 16
                ))
            }
        }
        var scan = TranscriptUsageReport.ScanStatistics()
        scan.sourceFiles = 96
        scan.cacheHits = 91
        scan.cacheMisses = 5
        scan.rawRecords = 8_240
        scan.distinctRecords = 8_019
        let report = TranscriptUsageReport(
            cells: cells,
            coverage: galleryUsageCoverage,
            scan: scan,
            builtAt: Date()
        )
        dashboard.update(
            report: report,
            limits: [galleryUsageLimitFixture(now: Date())],
            isBuilding: false,
            animated: false
        )
        return dashboard
    }

    private var galleryUsageCoverage: [UsageSourceCoverage] {
        [
            UsageSourceCoverage(runtimeID: "claude", runtimeName: "Claude Code", state: .complete, sourceCount: 31, recordCount: 3_182, detail: "Local transcripts"),
            UsageSourceCoverage(runtimeID: "codex", runtimeName: "Codex", state: .complete, sourceCount: 24, recordCount: 2_954, detail: "Local rollout files"),
            UsageSourceCoverage(runtimeID: "grok", runtimeName: "Grok", state: .partial, sourceCount: 0, recordCount: 0, detail: "Context occupancy only"),
            UsageSourceCoverage(runtimeID: "opencode", runtimeName: "OpenCode", state: .complete, sourceCount: 41, recordCount: 1_883, detail: "Supported local exports"),
            UsageSourceCoverage(runtimeID: "openrouter", runtimeName: "OpenRouter via OpenCode", state: .complete, sourceCount: 12, recordCount: 734, detail: "Billing route from OpenCode")
        ]
    }

    private func galleryModelName(for origin: UsageOrigin) -> String {
        switch origin.billingProviderID {
        case "anthropic": return "claude-opus-4"
        case "openai": return "gpt-5.6-sol"
        case "xai": return "grok-4"
        case "openrouter": return "openrouter/auto"
        default: return "opencode/zen"
        }
    }

    private func galleryUsageLimitFixture(now: Date) -> UsageLimitDashboardSeries {
        let day: TimeInterval = 86_400
        let start = now.addingTimeInterval(-25 * day)
        let samples = (0...25).map { index -> UsageSample in
            let cycle = index / 7
            let step = index % 7
            let at = start.addingTimeInterval(Double(index) * day)
            let reset = start.addingTimeInterval(Double((cycle + 1) * 7) * day)
            return UsageSample(
                at: at,
                fraction: min(0.97, 0.10 + Double(step) * 0.145),
                resetsAt: reset,
                runtimeID: AgentKind.codex.rawValue,
                accountID: "codex:gallery",
                accountName: L10n.string("Personal"),
                windowID: "weekly",
                windowLabel: L10n.string("Weekly"),
                windowDuration: 7 * day,
                source: .codexAPI,
                nextResetCreditExpiresAt: now.addingTimeInterval(1.4 * day),
                resetCreditCount: 3
            )
        }
        let resets = [7, 14, 21].map { index in
            let detected = start.addingTimeInterval(Double(index) * day)
            return UsageLimitResetEvent(
                id: "gallery-reset-\(index)",
                runtimeID: AgentKind.codex.rawValue,
                accountID: "codex:gallery",
                accountName: L10n.string("Personal"),
                windowID: "weekly",
                windowLabel: L10n.string("Weekly"),
                previousObservedAt: detected.addingTimeInterval(-day),
                detectedAt: detected,
                oldScheduledResetAt: detected,
                newScheduledResetAt: detected.addingTimeInterval(7 * day),
                restoredFraction: 0.97,
                elapsedFraction: 1,
                secondsEarly: 0,
                cause: .scheduled
            )
        }
        let projection = UsageLimitProjection(
            observedAt: now,
            observedFraction: 0.68,
            resetsAt: now.addingTimeInterval(3 * day),
            projectedFractionAtReset: 1,
            projectedExhaustionAt: now.addingTimeInterval(2.2 * day),
            resetCreditExpiresAt: now.addingTimeInterval(1.4 * day)
        )
        return UsageLimitDashboardSeries(
            id: "codex|gallery|weekly",
            runtimeName: L10n.string("Codex"),
            accountName: L10n.string("Personal"),
            windowLabel: L10n.string("Weekly"),
            samples: samples,
            resets: resets,
            projection: projection,
            currentFraction: 0.68,
            resetsAt: projection.resetsAt,
            resetCreditCount: 3,
            nextResetCreditExpiresAt: projection.resetCreditExpiresAt
        )
    }

    /// The three states in the order a submission moves through them.
    private func submissionButtons() -> NSView {
        let working = button("Working", action: #selector(showWorkingStatus))
        working.setAccessibilityIdentifier("gallery.submission-status.working")
        let done = button("Done", action: #selector(showDoneStatus))
        done.setAccessibilityIdentifier("gallery.submission-status.done")
        let failed = button("Failed", action: #selector(showFailedStatus))
        failed.setAccessibilityIdentifier("gallery.submission-status.failed")

        let stack = NSStackView(views: [working, done, failed])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.Spacing.small
        return stack
    }

    @objc private func showWorkingStatus() {
        submissionStatus.show(L10n.string("Filing the issue on GitHub…"), tone: .working)
    }

    @objc private func showDoneStatus() {
        submissionStatus.show(L10n.format("Filed as issue #%lld.", 42), tone: .done)
    }

    @objc private func showFailedStatus() {
        submissionStatus.show(L10n.format("GitHub refused the report (%lld).", 403), tone: .failed)
    }

    /// One glyph per role, plus foreign artwork under the slot cap — the three ways the view
    /// is used in the app's own chrome.
    /// Both roles, each beside the session mark it is ranked against, since the whole argument
    /// for a triangle is that it does not read as a third dot.
    private func warningMarkSamples() -> [NSView] {
        let negative = ThemedWarningMark()
        negative.setAccessibilityLabel(L10n.string("Session stopped at its usage limit"))

        let warning = ThemedWarningMark()
        warning.severity = .warning
        warning.setAccessibilityLabel(L10n.string("Session needs attention"))

        let blocked = SessionStatusIndicator()
        blocked.update(for: .awaitingUser)

        let unread = SessionStatusIndicator()
        unread.update(for: .needsAttention)

        return [negative, warning, blocked, unread]
    }

    private func glyphSamples() -> [NSView] {
        let inline = GlyphView()
        inline.image = Design.Symbol.image(
            "gearshape",
            slot: Design.Size.inlineButtonGlyph,
            pointSize: Design.Symbol.control
        )
        inline.tint = Design.Text.secondary

        let toolbar = GlyphView()
        toolbar.image = Design.Symbol.image(
            "gearshape",
            slot: Design.Size.tabIconSlot,
            pointSize: Design.Symbol.toolbar
        )
        toolbar.tint = Design.Text.secondary

        let capped = GlyphView()
        capped.slot = NSSize(width: Design.Size.tabIconSlot, height: Design.Size.tabIconSlot)
        capped.image = NSApp.applicationIconImage
        return [inline, toolbar, capped]
    }

    /// The whole semantic set, in the pairings the popover and the corner card already use, so a
    /// theme's period marks can be read against each other rather than one at a time in the app.
    /// `.plan` is drawn here before a feature names it: the gallery is where a mark that does not
    /// hold up is meant to be found.
    private func floatingGlyphSamples() -> [NSView] {
        let marks: [(String, ThemedFloatingGlyphView.ClassicGlyph)] = [
            ("folder", .folder),
            ("arrow.triangle.branch", .branch),
            ("arrow.left.arrow.right", .handoff),
            ("circle.fill", .status),
            ("plusminus", .changes),
            ("cpu", .model),
            ("list.bullet.rectangle", .plan),
            ("bolt.fill", .speed)
        ]
        return marks.map { symbolName, classicGlyph in
            let mark = ThemedFloatingGlyphView(
                systemSymbolName: symbolName,
                classicGlyph: classicGlyph,
                pointSize: Design.Symbol.toolbar
            )
            mark.tintColor = Design.Text.secondary
            return mark
        }
    }

    private func makePresentationSection() -> NSView {
        let alert = button("Open alert", action: #selector(showGalleryAlert(_:)))
        alert.setAccessibilityIdentifier("gallery.presentation.alert")
        let popover = button("Open popover", action: #selector(showGalleryPopover(_:)))
        popover.setAccessibilityIdentifier("gallery.presentation.popover")
        let completions = button(
            "Open completions",
            action: #selector(showGalleryCompletions(_:))
        )
        completions.setAccessibilityIdentifier("gallery.presentation.completions")
        let commandPalette = button(
            "Command Palette",
            action: #selector(showGalleryCommandPalette(_:))
        )
        commandPalette.setAccessibilityIdentifier("gallery.presentation.commandPalette")
        let hoverPolicies = makeHoverPolicySample()

        return section(
            "Presentation",
            note: "Open each surface, switch the theme while it is visible, and dismiss it with Escape.",
            rows: [
                story(
                    "ThemedAlert",
                    "App-owned transient surfaces with themed chrome, Escape, focus return, and accessibility.",
                    previewWithLauncher(makeInlineAlertPreview(), launcher: alert)
                ),
                story(
                    "ThemedPopover & ThemedPopoverChromeView",
                    "App-owned transient surfaces with themed chrome, Escape, focus return, and accessibility.",
                    previewWithLauncher(makeInlinePopoverPreview(), launcher: popover)
                ),
                story(
                    "PromptCompletionPresenter",
                    "Non-key command and skill suggestions that keep the composer focused while keyboard selection moves.",
                    previewWithLauncher(
                        galleryCompletionPresenter.makeInlinePreview(
                            items: galleryCompletionRows(),
                            selectedIndex: 0
                        ),
                        launcher: completions
                    )
                ),
                story(
                    "Command Palette",
                    "Searches every currently available app and extension command.",
                    commandPalette
                ),
                story(
                    "SimulatorScreenView",
                    "The adopted device framebuffer: click, drag, focus, and type while the "
                        + "surrounding feature remains the sole owner of transport and consent.",
                    makeSimulatorScreenSample()
                ),
                story(
                    "SimulatorWorkspaceCanvas",
                    "Select a device and compare Auto, Row, Column, Grid and Focus without opening a Simulator.",
                    makeSimulatorWorkspaceSample()
                ),
                story(
                    "SimulatorHardwareControlsView",
                    "Full-size device targets wrap together in a narrow viewport.",
                    makeSimulatorHardwareSample()
                ),
                story(
                    "SimulatorRecoveryView",
                    "An unavailable device keeps Retry and Choose Simulator reachable; switch the device kind to review both labels.",
                    makeSimulatorRecoverySample()
                ),
                story(
                    "SimulatorRecordingBadge",
                    "A running recording over the device it records, and its stop control; "
                        + "saving refuses a second stop.",
                    makeRecordingBadgeSample()
                ),
                story(
                    "HoverPopoverScheduler",
                    "Hover timing as configured policy: instant, dwell, and dwell with a grace that holds.",
                    hoverPolicies
                ),
                story(
                    "ThemedActionPopoverViewController",
                    "The anatomy inside a hover popover: a bounded preview, one group rule, and full-cell action rows.",
                    makeActionPopoverSample()
                ),
                story(
                    "HoverTrackingView",
                    "Reports the pointer arriving and leaving without drawing anything, so a surface can count the crossing onto it as staying.",
                    makeHoverTrackingSample()
                ),
                story(
                    "ConversationSearchWindowViewController, ProjectTextSearchPreviewViewController & UniversalSearchOverlayViewController",
                    "The three bounded search landings. Switch destinations, type or change scope, scroll the virtualized results, and use their close controls.",
                    makeSearchDestinationSample()
                ),
                story(
                    "SidebarEdgeRevealCoordinator",
                    "Dwell over the enlarged edge target, cross onto the sidebar, then leave both surfaces. The coordinator holds the temporary reveal across that crossing and dismisses it after its grace.",
                    makeSidebarEdgeRevealSample()
                )
            ]
        )
    }

    private func makeSearchDestinationSample() -> NSView {
        let universal = UniversalSearchOverlayViewController()
        universal.apply(UniversalSearchOverlayState(
            query: "auth",
            scopes: [
                UniversalSearchScopeOption(id: "view", title: L10n.string("View")),
                UniversalSearchScopeOption(id: "project", title: L10n.string("Project")),
                UniversalSearchScopeOption(id: "everywhere", title: L10n.string("Everywhere")),
            ],
            selectedScopeID: "project",
            rows: [
                .group(id: "destinations", title: L10n.string("Destinations")),
                .result(UniversalSearchResultRow(
                    id: SearchHitID(rawValue: "gallery-session"),
                    title: L10n.string("Fix auth callback"),
                    detail: L10n.string("Threading › Codex › auth")
                )),
                .group(id: "conversations", title: L10n.string("Conversations")),
                .result(UniversalSearchResultRow(
                    id: SearchHitID(rawValue: "gallery-conversation"),
                    title: L10n.string("OAuth redirect investigation"),
                    detail: L10n.string(
                        "Threading › Claude › The auth callback now rejects mismatched state."
                    )
                )),
                .group(id: "files", title: L10n.string("Files")),
                .result(UniversalSearchResultRow(
                    id: SearchHitID(rawValue: "gallery-file"),
                    title: L10n.string("CallbackHandler.swift:84"),
                    detail: "Sources/Auth/CallbackHandler.swift"
                )),
            ],
            selectedHitID: SearchHitID(rawValue: "gallery-conversation"),
            status: L10n.string("Some conversation history is still indexing."),
            queryError: nil
        ))
        universal.onQueryChange = { [weak self] query in
            self?.showReceipt(L10n.format("Universal search query changed to %@.", query))
        }
        universal.onScopeChange = { [weak self] scope in
            self?.showReceipt(L10n.format("Universal search scope changed to %@.", scope))
        }
        universal.onActivate = { [weak self] hit in
            self?.showReceipt(L10n.format("Universal search opened %@.", hit.rawValue))
        }
        universal.onDismiss = { [weak self] in
            self?.showReceipt(L10n.string("Closed universal search."))
        }

        let conversation = ConversationSearchWindowViewController()
        conversation.apply(ConversationSearchWindowPresentation(
            title: L10n.string("OAuth redirect investigation"),
            subtitle: L10n.string("Nearby conversation history"),
            rows: [
                ConversationSearchWindowRowPresentation(
                    id: SearchSourceRecordID(rawValue: "gallery-conversation-before"),
                    eyebrow: L10n.string("You · 10:42"),
                    title: nil,
                    body: L10n.string("Can we prove which callback state reached the app?"),
                    match: nil,
                    isAnchor: false
                ),
                ConversationSearchWindowRowPresentation(
                    id: SearchSourceRecordID(rawValue: "gallery-conversation-anchor"),
                    eyebrow: L10n.string("Claude · 10:43"),
                    title: L10n.string("Matched message"),
                    body: L10n.string(
                        "The auth callback now rejects mismatched state before exchanging a token."
                    ),
                    match: SearchTextRange(utf16Location: 4, utf16Length: 4),
                    isAnchor: true
                ),
                ConversationSearchWindowRowPresentation(
                    id: SearchSourceRecordID(rawValue: "gallery-conversation-after"),
                    eyebrow: L10n.string("You · 10:45"),
                    title: nil,
                    body: L10n.string(
                        "Add the regression case beside the existing redirect tests."
                    ),
                    match: nil,
                    isAnchor: false
                ),
            ],
            anchorRowID: SearchSourceRecordID(rawValue: "gallery-conversation-anchor"),
            hasEarlier: true,
            hasLater: true
        ))
        conversation.onClose = { [weak self] in
            self?.showReceipt(L10n.string("Closed conversation history."))
        }

        let project = ProjectTextSearchPreviewViewController()
        project.apply(ProjectTextSearchPreviewPresentation(
            path: "Sources/Auth/CallbackHandler.swift",
            project: "Threading",
            lines: [
                ProjectTextSearchPreviewLinePresentation(
                    number: 82,
                    text: "let expected = pendingCallback.state",
                    match: nil,
                    isAnchor: false
                ),
                ProjectTextSearchPreviewLinePresentation(
                    number: 83,
                    text: "guard authState == expected else {",
                    match: SearchTextRange(utf16Location: 6, utf16Length: 9),
                    isAnchor: true
                ),
                ProjectTextSearchPreviewLinePresentation(
                    number: 84,
                    text: "    throw CallbackError.mismatchedState",
                    match: nil,
                    isAnchor: false
                ),
                ProjectTextSearchPreviewLinePresentation(
                    number: 85,
                    text: "}",
                    match: nil,
                    isAnchor: false
                ),
            ],
            anchorLine: 83,
            hasEarlier: true,
            hasLater: true
        ))
        project.onClose = { [weak self] in
            self?.showReceipt(L10n.string("Closed project text preview."))
        }

        let controllers: [NSViewController] = [universal, conversation, project]
        gallerySearchDestinationControllers = controllers
        for controller in controllers { addChild(controller) }

        let host = NSView()
        host.translatesAutoresizingMaskIntoConstraints = false
        for (index, controller) in controllers.enumerated() {
            let destination = controller.view
            destination.translatesAutoresizingMaskIntoConstraints = false
            destination.isHidden = index != 0
            host.addSubview(destination)
            NSLayoutConstraint.activate([
                destination.topAnchor.constraint(equalTo: host.topAnchor),
                destination.bottomAnchor.constraint(equalTo: host.bottomAnchor),
                destination.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                destination.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            host.widthAnchor.constraint(equalToConstant: 760),
            host.heightAnchor.constraint(equalToConstant: 440),
        ])

        let chooser = ThemedSegmentedControl()
        chooser.configure(
            titles: [
                L10n.string("Universal"),
                L10n.string("Conversation"),
                L10n.string("Project file"),
            ],
            selectedIndex: 0
        )
        chooser.setAccessibilityLabel(L10n.string("Search destination preview"))
        chooser.onSelect = { [weak self, weak host] selected in
            guard let self, let host else { return }
            for (index, destination) in host.subviews.enumerated() {
                destination.isHidden = index != selected
            }
            host.layoutSubtreeIfNeeded()
            self.showReceipt(L10n.string("Changed the search destination preview."))
        }

        let sample = NSStackView(views: [chooser, host])
        sample.orientation = .vertical
        sample.alignment = .leading
        sample.spacing = Design.Spacing.small
        return sample
    }

    private func makeSidebarEdgeRevealSample() -> NSView {
        let state = NSTextField(labelWithString: L10n.string("Sidebar is collapsed"))
        state.applyFont(.control)
        state.textColor = Design.Text.secondary

        func trackedSurface(_ title: String, width: CGFloat) -> HoverTrackingView {
            let label = NSTextField(labelWithString: L10n.string(title))
            label.applyFont(.control)
            label.textColor = Design.Text.label
            label.translatesAutoresizingMaskIntoConstraints = false

            let surface = ThemedSurfaceView()
            surface.translatesAutoresizingMaskIntoConstraints = false
            surface.applySurface(
                fill: Design.Surface.elevated,
                radius: .control,
                border: Design.Surface.border
            )
            surface.addSubview(label)

            let tracker = HoverTrackingView()
            tracker.translatesAutoresizingMaskIntoConstraints = false
            tracker.addSubview(surface)
            NSLayoutConstraint.activate([
                tracker.widthAnchor.constraint(equalToConstant: width),
                tracker.heightAnchor.constraint(equalToConstant: 92),
                surface.topAnchor.constraint(equalTo: tracker.topAnchor),
                surface.bottomAnchor.constraint(equalTo: tracker.bottomAnchor),
                surface.leadingAnchor.constraint(equalTo: tracker.leadingAnchor),
                surface.trailingAnchor.constraint(equalTo: tracker.trailingAnchor),
                label.centerXAnchor.constraint(equalTo: surface.centerXAnchor),
                label.centerYAnchor.constraint(equalTo: surface.centerYAnchor),
            ])
            return tracker
        }

        let edge = trackedSurface("Window edge", width: 96)
        edge.setAccessibilityIdentifier("gallery.presentation.sidebarEdge")
        let sidebar = trackedSurface("Temporarily revealed sidebar", width: 340)
        sidebar.setAccessibilityIdentifier("gallery.presentation.revealedSidebar")
        sidebar.alphaValue = 0.42

        let coordinator = SidebarEdgeRevealCoordinator()
        gallerySidebarEdgeRevealCoordinator = coordinator
        edge.onHoverChange = { [weak coordinator] hovering in
            coordinator?.edgeHoverChanged(hovering)
        }
        sidebar.onHoverChange = { [weak coordinator] hovering in
            coordinator?.sidebarHoverChanged(hovering)
        }
        coordinator.onReveal = { [weak sidebar, weak state] in
            sidebar?.alphaValue = 1
            state?.stringValue = L10n.string("Sidebar is temporarily revealed")
            state?.textColor = Design.Status.positive
        }
        coordinator.onDismiss = { [weak sidebar, weak state] in
            sidebar?.alphaValue = 0.42
            state?.stringValue = L10n.string("Sidebar is collapsed")
            state?.textColor = Design.Text.secondary
        }

        let surfaces = NSStackView(views: [edge, sidebar])
        surfaces.orientation = .horizontal
        surfaces.alignment = .centerY
        surfaces.spacing = Design.Spacing.small
        let sample = NSStackView(views: [state, surfaces])
        sample.orientation = .vertical
        sample.alignment = .leading
        sample.spacing = Design.Spacing.small
        return sample
    }

    private func makeActionPopoverSample() -> NSView {
        let preview = ThemedSurfaceView()
        preview.translatesAutoresizingMaskIntoConstraints = false
        preview.applySurface(
            fill: Design.Surface.panel,
            radius: .control,
            border: Design.Surface.border
        )

        let controller = ThemedActionPopoverViewController(
            preview: preview,
            previewHeight: 88,
            entries: [
                .action(ThemedActionPopoverAction(
                    title: L10n.string("Open in Finder"),
                    systemSymbolName: "folder"
                ) {}),
                .action(ThemedActionPopoverAction(
                    title: L10n.string("Copy image"),
                    systemSymbolName: "doc.on.doc"
                ) {}),
                .separator,
                .action(ThemedActionPopoverAction(
                    title: L10n.string("Remove attachment"),
                    systemSymbolName: "trash",
                    isEnabled: false
                ) {})
            ],
            contentWidth: 260,
            onHoverChange: { _ in }
        )
        // The view outlives its controller otherwise: a superview retains the view, nothing
        // retains the controller, and the rows stop answering once it goes.
        galleryActionPopover = controller
        let content = controller.view
        content.setAccessibilityIdentifier("gallery.presentation.actionPopover")
        content.layoutSubtreeIfNeeded()
        return content
    }

    /// A framebuffer-shaped fixture with no Simulator dependency. The component gallery owns
    /// only pixels and interaction callbacks, matching the design component's production
    /// boundary; device selection, transport, and input consent remain feature-owned.
    private func makeSimulatorScreenSample() -> NSView {
        let size = NSSize(width: 390, height: 844)
        let frame = NSImage(size: size, flipped: false) { bounds in
            Design.Surface.background.setFill()
            bounds.fill()

            Design.Surface.accent.withAlphaComponent(0.34).setFill()
            NSBezierPath(
                roundedRect: NSRect(x: 28, y: 610, width: 334, height: 150),
                xRadius: 28,
                yRadius: 28
            ).fill()

            Design.Text.label.setFill()
            NSBezierPath(
                roundedRect: NSRect(x: 130, y: 790, width: 130, height: 24),
                xRadius: 12,
                yRadius: 12
            ).fill()
            Design.Text.secondary.setFill()
            NSRect(x: 52, y: 704, width: 184, height: 18).fill()
            NSRect(x: 52, y: 672, width: 270, height: 12).fill()

            let tileSize = NSSize(width: 68, height: 68)
            let tileOrigins = [
                NSPoint(x: 44, y: 492), NSPoint(x: 161, y: 492), NSPoint(x: 278, y: 492),
                NSPoint(x: 44, y: 374), NSPoint(x: 161, y: 374), NSPoint(x: 278, y: 374)
            ]
            for (index, origin) in tileOrigins.enumerated() {
                let colour = index.isMultiple(of: 3)
                    ? Design.Surface.accent
                    : (index.isMultiple(of: 2) ? Design.Status.positive : Design.Status.warning)
                colour.withAlphaComponent(0.82).setFill()
                NSBezierPath(
                    roundedRect: NSRect(origin: origin, size: tileSize),
                    xRadius: 16,
                    yRadius: 16
                ).fill()
            }

            Design.Surface.elevated.setFill()
            NSBezierPath(
                roundedRect: NSRect(x: 24, y: 28, width: 342, height: 92),
                xRadius: 28,
                yRadius: 28
            ).fill()
            return true
        }

        let screen = SimulatorScreenView()
        screen.image = frame
        screen.interactionState = .ready(touch: true, keyboard: true)
        screen.setAccessibilityIdentifier("gallery.presentation.simulatorScreen")
        screen.onTap = { [weak self] point in
            self?.showReceipt(
                L10n.format(
                    "SimulatorScreenView tapped at %.2f, %.2f.",
                    Double(point.x),
                    Double(point.y)
                )
            )
        }
        screen.onTouchBegan = { [weak self] point in
            self?.showReceipt(
                L10n.format(
                    "SimulatorScreenView touch began at %.2f, %.2f.",
                    Double(point.x),
                    Double(point.y)
                )
            )
        }
        screen.onTouchEnded = { [weak self] point in
            self?.showReceipt(
                L10n.format(
                    "SimulatorScreenView touch ended at %.2f, %.2f.",
                    Double(point.x),
                    Double(point.y)
                )
            )
        }
        screen.onText = { [weak self] text in
            self?.showReceipt(
                L10n.format("SimulatorScreenView typed %@.", text)
            )
        }
        NSLayoutConstraint.activate([
            screen.widthAnchor.constraint(equalToConstant: 180),
            screen.heightAnchor.constraint(equalToConstant: 390)
        ])
        return screen
    }

    private func makeSimulatorRecoverySample() -> NSView {
        let recovery = SimulatorRecoveryView()
        recovery.detail = L10n.string("The device disconnected. Retry the connection or choose another device.")
        recovery.onRetry = { [weak self] in
            self?.showReceipt(L10n.string("SimulatorRecoveryView asked to retry."))
        }
        recovery.onChoose = { [weak self] in
            self?.showReceipt(L10n.string("SimulatorRecoveryView asked to choose a device."))
        }
        let deviceKind = ThemedCheckbox(title: L10n.string("Android device")) { [weak recovery] state in
            recovery?.namesDevice = state == .on
        }
        let column = NSStackView(views: [recovery, deviceKind])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Design.Spacing.small
        NSLayoutConstraint.activate([
            recovery.widthAnchor.constraint(equalToConstant: 320),
            recovery.heightAnchor.constraint(equalToConstant: 210)
        ])
        return column
    }

    private func makeSimulatorWorkspaceSample() -> NSView {
        let canvas = SimulatorWorkspaceCanvas()
        var tiles: [SimulatorWorkspaceCanvas.Tile] = []
        for _ in 0..<2 {
            let screen = makeSimulatorScreenSample()
            NSLayoutConstraint.deactivate(screen.constraints.filter {
                $0.firstAttribute == .width || $0.firstAttribute == .height
            })
            let id = UUID()
            if let screen = screen as? SimulatorScreenView {
                screen.onFocus = { [weak canvas] in canvas?.selectedID = id }
            }
            tiles.append(.init(id: id, content: screen, aspect: SimulatorWorkspaceGeometry.defaultPortraitAspect))
        }
        canvas.setTiles(tiles)
        canvas.selectedID = tiles.first?.id
        let picker = ChipView()
        picker.configure(symbolName: SimulatorWorkspaceLayout.automatic.symbolName,
                         title: SimulatorWorkspaceLayout.automatic.displayTitle)
        picker.itemsProvider = { [weak canvas] in
            SimulatorWorkspaceLayout.allCases.map { layout in
                .item(ThemedMenuItem(title: layout.displayTitle, representedValue: layout.rawValue,
                                     isSelected: canvas?.arrangement == layout))
            }
        }
        picker.onSelect = { [weak canvas, weak picker] item in
            guard let raw = item.representedValue as? String, let layout = SimulatorWorkspaceLayout(rawValue: raw) else { return }
            canvas?.arrangement = layout
            picker?.configure(symbolName: layout.symbolName, title: layout.displayTitle)
        }
        canvas.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            canvas.widthAnchor.constraint(equalToConstant: 360),
            canvas.heightAnchor.constraint(equalToConstant: 280),
        ])
        let content = NSStackView(views: [picker, canvas])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = Design.Spacing.medium
        return content
    }

    private func makeSimulatorHardwareSample() -> NSView {
        let symbols = ["house", "lock", "power", "speaker.minus", "speaker.plus", "circle.lefthalf.filled"]
        let titles = ["Home", "Lock", "Side button", "Volume down", "Volume up", "Toggle appearance"]
        let controls = zip(symbols, titles).map { symbol, title in
            let button = ThemedIconButton(symbolName: symbol, accessibility: L10n.string(title), target: .device, inkSource: .chrome)
            button.onPress = { [weak self] in self?.showReceipt(L10n.string(title)) }
            return button
        }
        let bar = SimulatorHardwareControlsView(buttons: controls)
        bar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            bar.widthAnchor.constraint(equalToConstant: 180),
            bar.heightAnchor.constraint(equalToConstant: bar.preferredHeight(for: 180)),
        ])
        return bar
    }

    private func makeStatusBadgeSample() -> NSView {
        let row = NSStackView(views: [
            ThemedStatusBadge(L10n.string("Reachable"), tone: .positive),
            ThemedStatusBadge(L10n.string("May be blocked"), tone: .caution),
            ThemedStatusBadge(L10n.string("Off"), tone: .neutral),
            ThemedStatusBadge(L10n.string("Couldn’t start"), tone: .negative)
        ])
        row.orientation = .horizontal
        row.spacing = Design.Spacing.medium
        return row
    }

    /// The Keep Running guide's own words for a pinned chat whose setting is off and whose limit
    /// answer still stops, so every state but blocked is on screen. The logins are data.
    private func makeSetupChecklistSample() -> NSView {
        let current = AccountID(provider: .claude, handle: .named("gallery-one"))
        let readiness = KeepRunningReadiness(KeepRunningReadiness.Inputs(
            isPinned: true,
            keepsPinnedSessionsAwake: false,
            runtime: .claude,
            limitRecovery: LimitRecoveryResolution.Answer(scope: .app, policy: .flagOnly),
            currentLogin: current.handle,
            logins: [
                .init(id: current, name: "Sonda01"),
                .init(id: AccountID(provider: .claude, handle: .named("gallery-two")), name: "Sonda02"),
                .init(id: AccountID(provider: .claude, handle: .named("gallery-three")), name: "Sonda03")
            ]
        ))
        let checklist = SetupChecklistView(
            title: KeepRunningGuidePresentation.title,
            help: KeepRunningGuidePresentation.help,
            width: SetupChecklistDefaults.popoverWidth - 2 * SetupChecklistDefaults.popoverInsets
        )
        checklist.update(
            status: KeepRunningGuidePresentation.status(for: readiness),
            groups: KeepRunningGuidePresentation.groups(for: readiness)
        )
        // A press is answered the way every other sample's is: the gallery's receipt names it.
        checklist.onAction = { [weak self, weak checklist] stepID in
            self?.buttonPressed(checklist?.actionButton(forStep: stepID))
        }
        return checklist
    }

    /// Eight projects in a row too narrow for them: the chosen ones solid and pressable, the
    /// followed ones dashed with their reason as a tooltip, and the rest behind +N.
    private func makeTokenFlowSample() -> NSView {
        let flow = ThemedTokenFlowView()
        let names: [(String, ThemedToken.Outline)] = [
            ("sonda", .solid), ("sonda-automations", .dashed), ("sonda-klart", .dashed),
            ("sonda-review", .dashed), ("sonda-web", .solid), ("sonda-ios", .dashed),
            ("sonda-docs", .dashed), ("sonda-infra", .dashed)
        ]
        flow.setTokens(names.map { name, outline in
            ThemedToken(
                title: name,
                outline: outline,
                toolTip: outline == .dashed ? L10n.string("Follows another checkout of its repository.") : nil,
                menu: outline == .solid ? { [weak self] in
                    [.item(ThemedMenuItem(title: L10n.format("Remove from %@", "Sonda"), onChoose: {
                        self?.showReceipt(L10n.string("ThemedTokenFlowView removed the project."))
                    }))]
                } : nil
            )
        })
        SettingsUI.preferControlWidth(flow, width: 300)
        return flow
    }

    /// A suggested company as Settings ▸ Companies offers it.
    private func makeProposalCardSample() -> NSView {
        let create = SettingsUI.button("Create", target: self, action: #selector(buttonPressed(_:)))
        let card = CompaniesSettingsStructure.suggestion(
            caption: L10n.string("Suggested"),
            name: "Rinda",
            sentence: ListFormatter.localizedString(byJoining: ["rinda01", "rinda02", "Rinda Ventures"]),
            action: create
        )
        SettingsUI.preferControlWidth(card, width: SettingsUIDefaults.wideSegmentedControlWidth + 140)
        return card
    }

    private func makeIconTileSample() -> NSView {
        let symbols = ["wifi", "point.3.connected.trianglepath.dotted", "icloud"]
        let row = NSStackView(views: symbols.map { ThemedIconTile(symbol: $0) })
        row.orientation = .horizontal
        row.spacing = Design.Spacing.medium
        return row
    }

    /// One section of the automation editor: its title and symbol over the fields it groups.
    private func makeFormSectionSample() -> NSView {
        let section = SettingsFormSection(title: L10n.string("When"), symbol: "clock")
        let cadence = ThemedTextField()
        cadence.stringValue = L10n.string("Every day")
        section.addField("Repeat", control: cadence, preferredWidth: SettingsUIDefaults.controlWidth)
        return section
    }

    /// Two ways in as Remote Access sets them: one open on its facts, one folded.
    private func makeFeatureSample() -> NSView {
        let network = SettingsUI.feature(
            symbol: "wifi",
            title: "This network",
            subtitle: "Your phone reaches this Mac when both are on the same Wi-Fi.",
            help: HelpTopic(
                title: L10n.string("This network"),
                paragraphs: [L10n.string("Your phone reaches this Mac when both are on the same Wi-Fi.")]
            ),
            badge: ThemedStatusBadge(L10n.string("Reachable"), tone: .positive),
            control: SettingsUI.toggle(isOn: true, target: self, action: #selector(sampleToggleChanged)),
            detail: [SettingsUI.facts([
                .init(label: L10n.string("Address"), value: "192.168.1.42:8760"),
                .init(label: L10n.string("Also"), value: "10.0.0.7:8760")
            ])],
            isExpanded: true
        )
        let tailnet = SettingsUI.feature(
            symbol: "point.3.connected.trianglepath.dotted",
            title: "Tailscale",
            subtitle: "Reach this Mac from anywhere on your tailnet while it is awake. Needs "
                + "Tailscale installed and signed in on both devices.",
            badge: ThemedStatusBadge(L10n.string("Off"), tone: .neutral),
            control: SettingsUI.toggle(isOn: false, target: self, action: #selector(sampleToggleChanged)),
            detail: [SettingsUI.facts([
                .init(label: L10n.string("Status"),
                      value: L10n.string("Off. Threading is not published on your tailnet."))
            ])]
        )
        let card = SettingsCard(rows: [network, tailnet])
        SettingsUI.preferControlWidth(card, width: SettingsUIDefaults.wideSegmentedControlWidth + 140)
        return card
    }

    private func makeStickerBadgeSample() -> NSView {
        let row = NSStackView(views: ["3", "12", "main"].map { ThemedStickerBadge(text: $0) })
        row.orientation = .horizontal
        row.spacing = Design.Spacing.medium
        return row
    }

    private func makeRecordingBadgeSample() -> NSView {
        let recording = SimulatorRecordingBadge()
        recording.phase = .recording(elapsedSeconds: 72)
        recording.onPress = { [weak self] in
            self?.showReceipt(L10n.string("SimulatorRecordingBadge stopped the recording."))
        }
        let saving = SimulatorRecordingBadge()
        saving.phase = .finishing
        let row = NSStackView(views: [recording, saving])
        row.orientation = .horizontal
        row.spacing = Design.Spacing.medium
        return row
    }

    private func makeHoverTrackingSample() -> NSView {
        let label = NSTextField(labelWithString: L10n.string("The pointer is elsewhere"))
        label.applyFont(.control)
        label.textColor = Design.Text.secondary
        label.translatesAutoresizingMaskIntoConstraints = false

        let surface = ThemedSurfaceView()
        surface.translatesAutoresizingMaskIntoConstraints = false
        surface.applySurface(
            fill: Design.Surface.panel,
            radius: .panel,
            border: Design.Surface.border
        )
        surface.addSubview(label)

        let tracker = HoverTrackingView()
        tracker.translatesAutoresizingMaskIntoConstraints = false
        tracker.setAccessibilityIdentifier("gallery.presentation.hoverTracking")
        tracker.addSubview(surface)
        tracker.onHoverChange = { [weak label] isInside in
            label?.stringValue = isInside
                ? L10n.string("The pointer is on this surface")
                : L10n.string("The pointer is elsewhere")
            label?.textColor = isInside ? Design.Text.label : Design.Text.secondary
        }

        NSLayoutConstraint.activate([
            tracker.widthAnchor.constraint(equalToConstant: 320),
            tracker.heightAnchor.constraint(equalToConstant: 72),
            surface.leadingAnchor.constraint(equalTo: tracker.leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: tracker.trailingAnchor),
            surface.topAnchor.constraint(equalTo: tracker.topAnchor),
            surface.bottomAnchor.constraint(equalTo: tracker.bottomAnchor),
            label.centerXAnchor.constraint(equalTo: surface.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: surface.centerYAnchor)
        ])
        return tracker
    }

    private func previewWithLauncher(_ preview: NSView, launcher: NSView) -> NSView {
        let stack = NSStackView(views: [preview, launcher])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.Spacing.small
        return stack
    }

    private func makeInlineAlertPreview() -> NSView {
        let content = makeGalleryAlert().makeContentView()
        content.setAccessibilityIdentifier("gallery.preview.alert")
        content.layoutSubtreeIfNeeded()
        content.frame = NSRect(origin: .zero, size: content.fittingSize)
        return content
    }

    private func makeInlinePopoverPreview() -> NSView {
        let contentSize = NSSize(width: 292, height: 126)
        let material = AppThemePalette.current.material(for: view.effectiveAppearance)
        let placement = ThemedPopoverLayout.place(
            anchor: NSRect(x: 150, y: 24, width: 40, height: 20),
            contentSize: contentSize,
            visibleFrame: NSRect(x: 0, y: 0, width: 360, height: 220),
            preferredEdge: .maxY,
            style: material.popoverStyle,
            hasMaterialShadow: material.glow != nil,
            bevelWidth: material.bevel?.width
        )
        let chrome = ThemedPopoverChromeView(
            frame: NSRect(origin: .zero, size: placement.panelFrame.size)
        )
        chrome.translatesAutoresizingMaskIntoConstraints = false
        chrome.placement = placement
        chrome.contentView = makeGalleryPopoverContent()
        chrome.setAccessibilityIdentifier("gallery.preview.popover")
        NSLayoutConstraint.activate([
            chrome.widthAnchor.constraint(equalToConstant: placement.panelFrame.width),
            chrome.heightAnchor.constraint(equalToConstant: placement.panelFrame.height)
        ])
        return chrome
    }

    /// The three shipped hover policies, each on its own live anchor.
    private func makeHoverPolicySample() -> NSView {
        let demos = [
            GalleryHoverPolicyDemo(
                title: L10n.string("Instant (usage pill)"),
                message: L10n.string("Grants a grace to cross the gap, and holds while the pointer rests here."),
                policy: AccountUsageItemDefaults.popoverPolicy
            ),
            GalleryHoverPolicyDemo(
                title: L10n.string("Dwell (sidebar cards)"),
                message: L10n.string("Waits out a dwell, then closes the instant the pointer leaves."),
                policy: SessionPopoverDefaults.hoverPolicy
            ),
            GalleryHoverPolicyDemo(
                title: L10n.string("Held (extension detail)"),
                message: L10n.string("Grants a grace to cross the gap, and holds while the pointer rests here."),
                policy: ExtensionDisclosureDefaults.popoverPolicy
            )
        ]
        hoverPolicyDemos = demos

        let stack = NSStackView(views: demos.map(\.anchor))
        stack.orientation = .horizontal
        stack.spacing = Design.Spacing.medium
        return stack
    }

    private func makeContainersSection() -> NSView {
        let table = ThemedTableView()
        table.addTableColumn(column("component", title: "Component", width: 180))
        table.addTableColumn(column("state", title: "State", width: 120))
        table.headerView = ThemedTableHeaderView()
        table.rowHeight = 26
        table.delegate = tableModel
        table.dataSource = tableModel

        let tableScroll = ThemedScrollView()
        tableScroll.documentView = table
        tableScroll.hasVerticalScroller = true
        tableScroll.translatesAutoresizingMaskIntoConstraints = false
        tableScroll.heightAnchor.constraint(equalToConstant: 132).isActive = true
        tableScroll.applySurface(
            fill: Design.Surface.panel,
            radius: .control,
            border: Design.Surface.border
        )

        let outline = ThemedOutlineView()
        let outlineColumn = column("outline", title: "Hierarchy", width: 300)
        outline.addTableColumn(outlineColumn)
        outline.outlineTableColumn = outlineColumn
        outline.headerView = nil
        outline.rowHeight = 25
        outline.delegate = tableModel
        outline.dataSource = tableModel

        let outlineScroll = ThemedScrollView()
        outlineScroll.documentView = outline
        outlineScroll.hasVerticalScroller = true
        outlineScroll.translatesAutoresizingMaskIntoConstraints = false
        outlineScroll.heightAnchor.constraint(equalToConstant: 132).isActive = true
        outlineScroll.applySurface(
            fill: Design.Surface.panel,
            radius: .control,
            border: Design.Surface.border
        )

        outline.reloadData()
        outline.expandItem(nil, expandChildren: true)

        let groupedTable = ThemedGroupedTableView()
        let groupedColumn = column("virtual", title: "Virtual rows", width: 420)
        groupedColumn.resizingMask = .autoresizingMask
        groupedTable.addTableColumn(groupedColumn)
        groupedTable.headerView = nil
        groupedTable.style = .plain
        groupedTable.selectionHighlightStyle = .none
        groupedTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        groupedTable.intercellSpacing = .zero
        groupedTable.rowHeight = 48
        groupedTable.usesAutomaticRowHeights = true
        groupedTable.delegate = tableModel
        groupedTable.dataSource = tableModel
        groupedTable.cardDecorations = [ThemedTableCardDecoration(rows: 0...3)]

        let groupedScroll = ThemedScrollView()
        groupedScroll.documentView = groupedTable
        groupedScroll.hasVerticalScroller = true
        groupedScroll.translatesAutoresizingMaskIntoConstraints = false
        groupedScroll.heightAnchor.constraint(equalToConstant: 156).isActive = true
        groupedTable.reloadData()

        let documentTable = makeDocumentTableSample()

        return section(
            "Data containers",
            note: "The table, outline, header, scroll, and clip boundaries are real AppKit views.",
            rows: [
                story(
                    "SubagentSummaryView",
                    "Working and completed child agents; select a row to inspect its bounded activity.",
                    makeSubagentSummarySample()
                ),
                story(
                    "SubagentNavigatorRowView",
                    "The Subagents pane's navigator: selectable rows, the child on screen drawn selected, a row that leads nowhere disabled, and the heading that names whose transcript follows.",
                    makeSubagentNavigatorSample()
                ),
                story(
                    "PanelListView",
                    "The display panel's list vocabulary — sections, notes and full-width rows "
                        + "on one ink column, the geometry the Info and Sharing panes share "
                        + "instead of each stating their own insets.",
                    makePanelListSample()
                ),
                story(
                    "WorkroomPaneViewController",
                    "One chat's Linked Workrooms in the display panel: who answers its questions, "
                        + "whether they joined the app and how they would hear, and each room as a "
                        + "card with its state, progress and questions, closed only after asking. "
                        + "Click a question for its conversation and a comment box.",
                    makeWorkroomPaneSample()
                ),
                story(
                    "ScannableCodeView",
                    "A code a phone's camera reads, with one line under it the owner can change — "
                        + "Invite to App's invitation. Drawn at the side it is shown at, and again "
                        + "when the theme changes.",
                    ScannableCodeView(
                        payload: GalleryWorkroomSample.invitationPayload,
                        caption: L10n.format("One person · Single use · Accept before %@",
                                             Date().addingTimeInterval(GalleryWorkroomSample.invitationLifetime)
                                                .formatted(date: .omitted, time: .shortened)),
                        side: GalleryWorkroomSample.codeSide,
                        accessibilityLabel: L10n.string("Invitation code")
                    )
                ),
                story(
                    "ImageCompareView & CompareInspectorView",
                    "Two renderings of one asset. Drag the seam or arrow-key it, and pick a "
                        + "mode from the chip: Fade held at the middle is the onion skin, "
                        + "Difference answers whether anything changed at all. The button "
                        + "beside the chip opens the same comparison at the window's size, "
                        + "where Escape closes it and hands back the mode and the scrub it "
                        + "was left at.",
                    makeImageCompareSample()
                ),
                story(
                    "MermaidPreviewView",
                    "The Attachments reader for a Mermaid file, offline: the diagram fitted to "
                        + "the width, with Diagram/Source and zoom around a canvas that reads a "
                        + "real file. Zoom in, scroll, and switch to Source and back; in the pane, "
                        + "a hidden reader releases its canvas but keeps all three for when it "
                        + "returns.",
                    makeMermaidPreviewSample()
                ),
                story(
                    "ThemedImagePreview",
                    "A picture that takes the size it is given rather than lending its own: "
                        + "scaled down to fit, never up, hung from the top. Tab to it for the "
                        + "focus ring, then Space — or double-click — to open the file in "
                        + "the media inspector. The one below has no file behind it, so it refuses and "
                        + "stays out of the key loop; that refusal is the state to check.",
                    makeImagePreviewSample()
                ),
                story(
                    "AnnotatedImageView / ImageAnnotationRailView",
                    "A picture you can point at. Click it anywhere to drop a numbered pin and "
                        + "a field for it appears beside it; click a pin to put the caret in "
                        + "its field, and put the caret in a field to light its pin. The tie "
                        + "runs both ways because the question is always which mark is this "
                        + "one. Space opens the picture full size, where the same marks are "
                        + "editable over the zoomed image. The pin is the browser overlay's "
                        + "pin, deliberately.",
                    makeImageAnnotationSample()
                ),
                story(
                    "ImageAnnotationPaneView",
                    "The whole sidecar the inspector hangs beside a picture: the list, how many "
                        + "of the twenty are used, what the chat has already been given, and the "
                        + "one press that gives it the rest. The inspector supplies the pixels "
                        + "and the mutations; the pane owns the layout.",
                    makeImageAnnotationPaneStory()
                ),
                story(
                    "ImageAnnotationReceiptView",
                    "What is left where the picture lives once the inspector is closed: how many "
                        + "marks were saved, whether the chat has this revision, and the way back "
                        + "in. Shown beside the source image rather than inside the inspector.",
                    makeImageAnnotationReceiptStory()
                ),
                story(
                    "ImageAnnotationCountView",
                    "The same fact at row size, for the attachments chronology — a pin and a "
                        + "number, read as one glance down a column.",
                    makeImageAnnotationCountStory()
                ),
                story(
                    "ThemedFileIconView",
                    "Native Finder artwork under System; semantic, theme-owned file kinds under authored themes.",
                    makeFileIconSample()
                ),
                story(
                    "ThemedTableView, ThemedTableRowView & ThemedTableHeaderView",
                    "Select rows and resize the themed header columns. The selected row is the "
                        + "theme's, not AppKit's: switch the theme above and the fill follows it, "
                        + "except under System, where the row hands the highlight back.",
                    tableScroll
                ),
                story(
                    "ThemedGroupedTableView & ThemedVirtualTableCell",
                    "One continuous themed card whose repeating rows are recycled at the "
                        + "viewport boundary. Scroll it to exercise real cell reuse rather than "
                        + "a retained stack disguised as a list.",
                    groupedScroll
                ),
                story(
                    "ThemedDocumentTableView",
                    "A fixed semantic grid for transcript content. Narrow the gallery to make "
                        + "cells wrap; the horizontal scroller appears only after the columns "
                        + "reach their readable floor, and every value remains selectable.",
                    documentTable
                ),
                story(
                    "CodeContextPreviewView",
                    "A bounded diff-shaped slice for a code comment: target rows keep their "
                        + "marker, additions and removals keep theirs, and a large source never "
                        + "turns into a large sheet.",
                    makeCodeContextPreviewSample()
                ),
                story(
                    "ThemedOutlineView",
                    "Expand, collapse, select, and scroll a hierarchy — selected rows themed by "
                        + "the same row view the table above uses.",
                    outlineScroll
                ),
                story(
                    "ThemedSplitView",
                    "Drag the divider: the seam is inked against the window's backdrop, not the chrome's ground.",
                    makeSplitViewSample()
                ),
                story(
                    "ThemedSurfaceView",
                    "A pane's ground. Switch the gallery between Light and Dark: this keeps its "
                        + "role, where a plain view would keep the colour it was first handed.",
                    makeSurfaceViewSample()
                ),
                story(
                    "SidebarBackdropView",
                    "The sidebar's ground: the platform's material under System, the theme's "
                        + "own opaque surface under a style — plus whatever gradient or image "
                        + "the style's sidebar block states. Switch the theme above to watch it "
                        + "trade one for the other.",
                    makeSidebarBackdropSample()
                ),
                story(
                    "ThreadingMarkView",
                    "The Threading mark drawn live: brand threads under System, the theme's "
                        + "accent under a style. Rest, then Weave, Breathe and Orbit from left "
                        + "to right; Weave is held at one box-tumble pose, Preview plays the "
                        + "whole route, and Replay "
                        + "shows the launch stitch.",
                    makeThreadingMarkSample()
                ),
                story(
                    "SidebarBrandView",
                    "The sidebar's brand row: the mark beside the app's name — or the logo, "
                        + "wordmark and face the current chrome's sidebar brand states instead.",
                    makeSidebarBrandSample()
                ),
                story(
                    "SidebarBrandBandView",
                    "The header's own ground when a theme states a band: its gradient runs from "
                        + "the column's top edge to the header's bottom, and the header's controls "
                        + "and wordmark take the band's ink. Empty under a theme without one — "
                        + "switch the theme above to compare.",
                    makeSidebarBrandBandSample()
                ),
                story(
                    "ThemeLogoView",
                    "A theme's logo that moves. Fizz holds its hover lift and lets particles "
                        + "stream from its top, Press plays its beat with a burst, Launch plays "
                        + "the first-appearance beat. Reduce Motion and the Theme animations "
                        + "setting leave it still.",
                    makeThemeLogoSample()
                ),
                story(
                    "ThemeMascotView",
                    "A theme's mascot in its box. Each button shows that mood's pose: the "
                        + "picture changes under a short fade and the pose's motion loops from "
                        + "rest. Reduce Motion and the Theme animations setting keep the pose but "
                        + "hold it still.",
                    makeThemeMascotSample()
                ),
                story(
                    "SidebarMascotView",
                    "The strip at the sidebar's foot where the current theme's mascot stands, "
                        + "following what the app's agents are doing. Empty, and reserving no "
                        + "room, under a theme without a mascot — switch the theme above to compare.",
                    makeSidebarMascotSample()
                ),
                story(
                    "ThemeWelcomeGroundView",
                    "The new-session composer's ground: the theme's welcome backdrop — wash, "
                        + "picture and particles — beneath everything the composer holds, the "
                        + "extension plane included. This sample previews a wash in the theme's "
                        + "own roles with snow; Reduce Motion and the Theme animations setting "
                        + "leave the snow still.",
                    makeThemeWelcomeGroundSample()
                ),
                story(
                    "ThemeWelcomeMarkView",
                    "What stands above the composer's greeting: the Threading mark, the theme's "
                        + "logo, its mascot in the window's mood, or nothing — each at the "
                        + "theme's size. A logo or mascot the theme cannot draw is the mark.",
                    makeThemeWelcomeMarkSample()
                ),
                story(
                    "ThemeWelcomeScrimView",
                    "Soft veils in the theme's ground colour behind the hero and the prompt "
                        + "box, reaching a pane margin past each, so busy art never sits straight "
                        + "under the words. Veils turns them off and on.",
                    makeThemeWelcomeScrimSample()
                ),
                story(
                    "ThemeTransitionOverlayView",
                    "How a theme arrives: particles in the incoming theme's colours cross the "
                        + "window while a wash rises to hide the swap and lifts off the new "
                        + "chrome. Play runs it over this card with the current theme's "
                        + "transition, or a sparkle in its accent when it states none.",
                    makeThemeArrivalSample()
                ),
                story(
                    "AgentWorkloadAnalyzerView",
                    "The spectrum material's workload reading in place of the brand: seven "
                        + "fixed bands off the shared AgentIntensity envelope, the working "
                        + "count in one-bit figures, and MAX at provider-relative top effort. "
                        + "Decorative, and it drives no timer while hidden, idle, or under "
                        + "Reduce Motion.",
                    makeAgentWorkloadAnalyzerSample()
                ),
                story(
                    "ScreenshotReportDropTargetView",
                    "The native titlebar's accepted-image state: a quiet wash and one exact "
                        + "sentence beside the traffic lights. It is transient, has no resting "
                        + "surface, and never takes titlebar hit-testing.",
                    makeScreenshotReportDropTargetSample()
                ),
                story(
                    "PaneFooterView",
                    "The bottom band of a pane: hairline, band height, and controls whose ink "
                        + "sits on the stated margin — corner-adapted when the band meets a "
                        + "rounded window corner.",
                    makePaneFooterSample()
                ),
                story(
                    "PaneHeaderView",
                    "The footer's mirror at the top of a pane: the same band height, the same "
                        + "align-by-ink margin, hairline below instead of above. Shown over a "
                        + "footer so the two bands can be checked against each other — the "
                        + "height is one measure, and a pane wearing both should read as a "
                        + "matched pair.",
                    makePaneHeaderSample()
                ),
                story(
                    "PaneFoldDivider",
                    "The fold between a pane's two halves, and the grip that moves it. Drag it: "
                        + "the seam takes the accent wherever a drag would attach, the band under "
                        + "the rule is the part the pointer can hold, and the arrow keys move it "
                        + "too. Double-click hands the position back to the pane. Its leading end "
                        + "reaches the pane's own edge, and that corner holds both seams — drag it "
                        + "diagonally to move the fold and the split beside it at once.",
                    makePaneFoldDividerSample()
                ),
                story(
                    "WorkspaceDockPreview",
                    "Choose a scope to preview a bottom split across the workspace, conversation, or side panel. The region glides between scopes and leaves pointer events with the content beneath it.",
                    makeWorkspaceDockPreviewSample()
                ),
                story(
                    "PaneNoticeView",
                    "The pane's third band: a standing condition it found on its own, with the "
                        + "ways to answer it and the way out on the same line. Press Show to put "
                        + "one up — the content below moves down by the band's height rather "
                        + "than disappearing under it. Restore and ✕ both take it away; a notice "
                        + "waits as long as it takes to be read, since nobody clicked for it.",
                    makePaneNoticeSample()
                ),
                story(
                    "LaunchFailureView",
                    "What a session shows when its agent died on the way up. The well is the "
                        + "point: an agent that refuses to start prints its reason to a terminal "
                        + "that is then torn down, and on the specimen this was built against "
                        + "the message was legible for one frame. Select the text — copying it "
                        + "is most of what this surface is for. It does not wrap, because a "
                        + "wrapped stack trace stops looking like the thing the terminal showed.",
                    makeLaunchFailureSample()
                ),
                story(
                    "ToastView",
                    "A receipt for something already done, with the way back on it. Press Show "
                        + "to send one into the pane below: it slides in above the footer, holds "
                        + "while the pointer is on it, and leaves by itself otherwise. Press it "
                        + "again before that one leaves and the second waits its turn behind the "
                        + "first, as a card edge above it. Agent sends the same receipt for an "
                        + "archive nobody clicked — it names who did it, carries their reason, "
                        + "and holds more than twice as long.",
                    makeToastSample()
                ),
                story(
                    "ToastView · operation progress",
                    "A standing cleanup report at half progress. Its determinate bar is content, "
                        + "not the dwell countdown on the card edge; completion updates this same "
                        + "band and starts the ordinary receipt clock.",
                    makeToastProgressSample()
                )
            ]
        )
    }

    private func makeLaunchFailureSample() -> NSView {
        let view = LaunchFailureView()
        view.configure(
            title: L10n.string("ADOPTION couldn’t start"),
            summary: L10n.string(
                "Codex could not read this conversation's saved file, so it stopped instead of resuming."
            ),
            output: [
                "Error: Failed to resume session from ~/.codex/sessions/2026/08/20/rollout.jsonl:",
                "thread/resume failed during TUI bootstrap: thread/resume failed: error resuming",
                "thread: Fatal error: Failed to initialize session: thread-store internal error:",
                "failed to resume local thread recorder: final paginated rollout record is",
                "missing an ordinal (code -32603)"
            ].map { L10n.string($0) },
            actions: [
                LaunchFailureAction(title: L10n.string("Try Again"), emphasis: .primary) {},
                LaunchFailureAction(title: L10n.string("Copy Details")) {},
                LaunchFailureAction(title: L10n.string("Report a Problem…")) {},
                LaunchFailureAction(title: L10n.string("Try Recovering with an Agent")) {}
            ]
        )
        view.heightAnchor.constraint(equalToConstant: 420).isActive = true
        return view
    }

    private func makeDocumentTableSample() -> NSView {
        func value(_ string: String, weight: NSFont.Weight = .regular) -> NSAttributedString {
            NSAttributedString(
                string: L10n.string(string),
                attributes: [
                    .font: weight == .regular
                        ? Design.Typography.body()
                        : Design.Typography.emphasizedBody(),
                    .foregroundColor: Design.Text.secondary
                ]
            )
        }

        return ThemedDocumentTableView(
            headers: [
                value("Surface", weight: .semibold),
                value("Owner", weight: .semibold),
                value("State", weight: .semibold)
            ],
            rows: [
                [value("Conversation"), value("Agent"), value("Streaming")],
                [value("Git Review"), value("Checkout"), value("1 changed file")],
                [value("Display panel"), value("Session"), value("Ready")]
            ],
            alignments: [.left, .left, .right],
            availableWidth: 520,
            minimumColumnWidth: 120
        )
    }

    private func makeAgentActivityBeamSample() -> NSView {
        let surface = ThemedSurfaceView()
        surface.translatesAutoresizingMaskIntoConstraints = false
        surface.applySurface(
            fill: Design.Surface.panel,
            radius: .panel,
            border: Design.Surface.border
        )
        surface.widthAnchor.constraint(equalToConstant: 320).isActive = true
        surface.heightAnchor.constraint(equalToConstant: 72).isActive = true

        let label = NSTextField(labelWithString: L10n.string("Three agents are working"))
        label.applyFont(.emphasizedBody)
        label.textColor = Design.Text.label
        label.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(label)
        surface.addSubview(galleryActivityBeam)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: surface.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: surface.centerYAnchor),
            galleryActivityBeam.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            galleryActivityBeam.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            galleryActivityBeam.topAnchor.constraint(equalTo: surface.topAnchor),
            galleryActivityBeam.bottomAnchor.constraint(equalTo: surface.bottomAnchor)
        ])
        galleryActivityBeam.update(
            workload: AgentWorkload(workingCount: 3, anyAtTopEffort: true)
        )
        let cycle = button("Cycle workload", action: #selector(cycleActivityBeam))
        return row([surface, cycle])
    }

    private func makeScrubberSample() -> NSView {
        galleryScrubber.value = 0.35
        galleryScrubber.setAccessibilityLabel(L10n.string("Playback position"))
        galleryScrubber.onChange = { [weak self] value in
            self?.showReceipt(L10n.format(
                "ThemedScrubber travelled to %lld%%.",
                Int64((value * 100).rounded())
            ))
        }
        galleryScrubber.onScrubEnd = { [weak self] value in
            self?.showReceipt(L10n.format(
                "ThemedScrubber committed %lld%%.",
                Int64((value * 100).rounded())
            ))
        }
        galleryScrubber.widthAnchor.constraint(equalToConstant: 260).isActive = true

        let disabled = ThemedScrubber(frame: .zero)
        disabled.value = 0.65
        disabled.isEnabled = false
        disabled.widthAnchor.constraint(equalToConstant: 120).isActive = true
        return row([galleryScrubber, disabled])
    }

    private func makeTransportSample() -> NSView {
        galleryTransport.documentDuration = 100
        galleryTransport.progress = 0.12
        galleryTransport.onPlayPause = { [weak self] in
            guard let self else { return }
            self.galleryTransport.isPlaying.toggle()
            self.showReceipt(
                self.galleryTransport.isPlaying
                    ? L10n.string("MediaTransportView asked to play.")
                    : L10n.string("MediaTransportView asked to pause.")
            )
        }
        galleryTransport.onScrubEnd = { [weak self] value in
            self?.showReceipt(L10n.format(
                "MediaTransportView sought to %lld%%.",
                Int64((value * 100).rounded())
            ))
        }
        galleryTransport.widthAnchor.constraint(equalToConstant: 360).isActive = true

        let unknown = MediaTransportView(frame: .zero)
        unknown.widthAnchor.constraint(equalToConstant: 300).isActive = true

        let stack = NSStackView(views: [galleryTransport, unknown])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.Spacing.small
        return stack
    }

    private func makePlaybackOverlaySample() -> NSView {
        let canvas = ThemedSurfaceView()
        canvas.translatesAutoresizingMaskIntoConstraints = false
        canvas.applySurface(
            fill: Design.Surface.ground,
            radius: .panel,
            border: Design.Surface.border
        )
        canvas.addSubview(galleryPlaybackOverlay)
        NSLayoutConstraint.activate([
            canvas.widthAnchor.constraint(equalToConstant: 320),
            canvas.heightAnchor.constraint(equalToConstant: 180),
            galleryPlaybackOverlay.leadingAnchor.constraint(equalTo: canvas.leadingAnchor),
            galleryPlaybackOverlay.trailingAnchor.constraint(equalTo: canvas.trailingAnchor),
            galleryPlaybackOverlay.topAnchor.constraint(equalTo: canvas.topAnchor),
            galleryPlaybackOverlay.bottomAnchor.constraint(equalTo: canvas.bottomAnchor)
        ])
        galleryPlaybackOverlay.onToggle = { [weak self] in
            guard let self else { return }
            self.galleryPlaybackOverlay.isPlaying.toggle()
            self.showReceipt(
                self.galleryPlaybackOverlay.isPlaying
                    ? L10n.string("MediaPlaybackOverlayView asked to play.")
                    : L10n.string("MediaPlaybackOverlayView asked to pause.")
            )
        }
        return canvas
    }

    private func makeMediaPlayerSample() -> NSView {
        galleryMediaPlayer.onStateReport = { [weak self] report in
            self?.showReceipt(L10n.format(
                "MediaDocumentPlayerView reported “%@”.",
                report.phase.rawValue
            ))
        }
        galleryMediaPlayer.update(document: ExtensionMediaDocument(
            id: "gallery-animation",
            source: .extensionResource("gallery/demo.gif"),
            format: .animatedImage,
            playback: ExtensionMediaPlayback(
                isPlaying: true,
                loop: .loop,
                speed: 1,
                background: .checkerboard
            ),
            allowsFrameCopy: true,
            accessibilityLabel: L10n.string("A demonstration animation"),
            stateActionID: "gallery-media-state"
        ))
        galleryMediaPlayer.widthAnchor.constraint(equalToConstant: 320).isActive = true
        return galleryMediaPlayer
    }

    private func makeMediaCanvasSamples() -> [NSView] {
        [ExtensionMediaBackground.surface, .checkerboard, .transparent].map { background in
            let canvas = MediaDocumentCanvasView()
            canvas.background = background
            canvas.widthAnchor.constraint(equalToConstant: 96).isActive = true
            canvas.heightAnchor.constraint(equalToConstant: 64).isActive = true
            return labelledControl(background.rawValue, control: canvas)
        }
    }

    /// A four-frame animated GIF built in memory, so the player's story needs no bundled asset
    /// and still exercises the whole decode-and-present path.
    static func demonstrationAnimation() -> Data? {
        let side = 64
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            "com.compuserve.gif" as CFString,
            4,
            nil
        ) else { return nil }
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ] as CFDictionary)

        for step in 0..<4 {
            guard let context = CGContext(
                data: nil,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            context.setFillColor(
                red: CGFloat(step) / 3,
                green: 0.3,
                blue: 1 - CGFloat(step) / 3,
                alpha: 1
            )
            let inset = CGFloat(step) * 6
            context.fillEllipse(in: CGRect(
                x: inset,
                y: inset,
                width: CGFloat(side) - inset * 2,
                height: CGFloat(side) - inset * 2
            ))
            guard let frame = context.makeImage() else { return nil }
            CGImageDestinationAddImage(destination, frame, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.25]
            ] as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    private func makeCodeContextPreviewSample() -> NSView {
        let lines = [
            "func render(_ project: Project) {",
            "    let agents = project.activeAgents",
            "    sidebar.show(work: agents)",
            "    sidebar.refreshSelection()",
            "    metrics.record(agents.count)",
            "}"
        ]
        let preview = CodeContextPreview.make(
            totalLineCount: lines.count,
            target: 2...3
        ) { index in
            let change: CodeContextPreview.Change = index == 2
                ? .added
                : (index == 4 ? .removed : .context)
            return CodeContextPreview.SourceLine(
                number: index + 1,
                change: change,
                text: lines[index]
            )
        }!
        let view = CodeContextPreviewView(preview: preview)
        view.widthAnchor.constraint(equalToConstant: 560).isActive = true
        return view
    }

    /// The toast in the pane it is used in rather than on its own, because both things this
    /// component has to get right are relationships: whether a card floating over a column still
    /// reads as floating, and whether it clears the footer band under it. Driven rather than
    /// looked at — the dwell and the pointer hold are the component, and a still picture of a
    /// band says nothing about either.
    private func makeToastSample() -> NSView {
        let pane = ThemedSurfaceView()
        pane.applySurface(fill: Design.Surface.background, radius: .control)
        pane.translatesAutoresizingMaskIntoConstraints = false

        let footer = PaneFooterView()
        pane.addSubview(footer)
        let previewToast = ToastView(request: makeGalleryToastRequest())
        previewToast.setAccessibilityIdentifier("gallery.preview.toast")
        pane.addSubview(previewToast, positioned: .above, relativeTo: footer)

        NSLayoutConstraint.activate([
            pane.widthAnchor.constraint(equalToConstant: SidebarDefaults.defaultWidth),
            pane.heightAnchor.constraint(equalToConstant: 170),
            footer.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: pane.bottomAnchor),
            previewToast.leadingAnchor.constraint(
                equalTo: pane.leadingAnchor,
                constant: ToastDefaults.hostInset
            ),
            previewToast.trailingAnchor.constraint(
                equalTo: pane.trailingAnchor,
                constant: -ToastDefaults.hostInset
            ),
            previewToast.bottomAnchor.constraint(
                equalTo: footer.topAnchor,
                constant: -ToastDefaults.hostInset
            ),
            previewToast.topAnchor.constraint(
                greaterThanOrEqualTo: pane.topAnchor,
                constant: ToastDefaults.hostInset
            )
        ])

        toastPresenter = ToastPresenter(host: pane, above: footer.topAnchor)

        let show = ThemedButton()
        show.title = L10n.string("Show")
        show.applyFont(.controlRegular)
        show.target = self
        show.action = #selector(showGalleryToast(_:))

        // The second receipt is here because it is the one the eye has to find unprompted: it
        // arrives with no click behind it, so its attribution and its longer clock are the whole
        // difference, and both are only visible beside the band they differ from.
        let showAgent = ThemedButton()
        showAgent.title = L10n.string("Agent")
        showAgent.applyFont(.controlRegular)
        showAgent.target = self
        showAgent.action = #selector(showGalleryAgentToast(_:))

        // The deck is the one part of this component a single receipt cannot show: it takes a
        // burst to have a queue at all, and what the deck does — fanning out under the pointer
        // with a way back on every card — is only reviewable with something waiting in it.
        let burst = ThemedButton()
        burst.title = L10n.string("Burst")
        burst.applyFont(.controlRegular)
        burst.target = self
        burst.action = #selector(showGalleryToastBurst(_:))

        let buttons = NSStackView(views: [show, showAgent, burst])
        buttons.orientation = .vertical
        buttons.alignment = .leading
        buttons.spacing = Design.Spacing.small

        let row = NSStackView(views: [pane, buttons])
        row.orientation = .horizontal
        row.alignment = .bottom
        row.spacing = Design.Spacing.inset
        return row
    }

    private func makeToastProgressSample() -> NSView {
        let pane = ThemedSurfaceView()
        pane.applySurface(fill: Design.Surface.background, radius: .control)
        pane.translatesAutoresizingMaskIntoConstraints = false

        let footer = PaneFooterView()
        pane.addSubview(footer)
        let progress = ArtifactCleanupProgress(
            phase: .removing,
            totalCount: 4,
            completedCount: 2,
            removedCount: 2,
            refusedCount: 0,
            failedCount: 0,
            reclaimedBytes: 8_000_000_000,
            currentName: "DerivedData",
            persistenceRecovery: .notNeeded
        )
        let toast = ToastView(request: StorageCleanupToast.request(for: progress))
        pane.addSubview(toast, positioned: .above, relativeTo: footer)

        NSLayoutConstraint.activate([
            pane.widthAnchor.constraint(equalToConstant: SidebarDefaults.defaultWidth),
            pane.heightAnchor.constraint(equalToConstant: 170),
            footer.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: pane.bottomAnchor),
            toast.leadingAnchor.constraint(
                equalTo: pane.leadingAnchor,
                constant: ToastDefaults.hostInset
            ),
            toast.trailingAnchor.constraint(
                equalTo: pane.trailingAnchor,
                constant: -ToastDefaults.hostInset
            ),
            toast.bottomAnchor.constraint(
                equalTo: footer.topAnchor,
                constant: -ToastDefaults.hostInset
            ),
            toast.topAnchor.constraint(
                greaterThanOrEqualTo: pane.topAnchor,
                constant: ToastDefaults.hostInset
            )
        ])
        return pane
    }

    /// The archive receipt as the app actually builds it, rather than a second copy of its
    /// wording that could drift from the one that ships.
    @objc private func showGalleryToast(_ sender: NSButton) {
        toastPresenter?.present(
            makeGalleryToastRequest()
        )
    }

    private func makeGalleryToastRequest() -> ToastRequest {
        SessionCoordinator.archiveToast(
            for: Self.gallerySession,
            wasRunning: true
        ) { [weak self] in
            self?.showReceipt(L10n.string("Undo"))
        }
    }

    /// Enough receipts to fill the queue behind the band, so the deck can be opened and driven.
    /// Named for what they are rather than repeated, since a fan of one line three times over
    /// says nothing about whether a card names the receipt it stands for.
    @objc private func showGalleryToastBurst(_ sender: NSButton) {
        for title in ["Refactor the parser", "Empty state", "Rollout discovery", "Usage window"] {
            toastPresenter?.present(
                SessionCoordinator.archiveToast(
                    for: AgentSession(kind: .claude, title: title),
                    wasRunning: true
                ) { [weak self] in
                    self?.showReceipt(L10n.string("Undo"))
                }
            )
        }
    }

    /// The same archive, performed by the agent whose session it is.
    @objc private func showGalleryAgentToast(_ sender: NSButton) {
        toastPresenter?.present(
            SessionCoordinator.agentArchiveToast(
                for: Self.gallerySession,
                reason: "committed and pushed the parser fix",
                wasRunning: true
            ) { [weak self] in
                self?.showReceipt(L10n.string("Undo"))
            }
        )
    }

    private static var gallerySession: AgentSession {
        AgentSession(kind: .claude, title: "Refactor the parser")
    }

    /// A before and an after of the same little scene, drawn here so the story needs no asset
    /// files: the circle moves and changes colour, which gives every mode something to show.
    private func makeImageCompareSample() -> NSView {
        func scene(circle: NSColor, at x: CGFloat) -> NSImage {
            let size = NSSize(width: 260, height: 150)
            let image = NSImage(size: size)
            image.lockFocus()
            Design.Surface.background.setFill()
            NSRect(origin: .zero, size: size).fill()
            Design.Text.tertiary.setFill()
            NSRect(x: 16, y: 118, width: 160, height: 10).fill()
            NSRect(x: 16, y: 98, width: 120, height: 8).fill()
            circle.setFill()
            NSBezierPath(ovalIn: NSRect(x: x, y: 20, width: 60, height: 60)).fill()
            image.unlockFocus()
            return image
        }

        let compare = ImageCompareView(frame: .zero)
        compare.translatesAutoresizingMaskIntoConstraints = false
        compare.configure(
            old: .init(image: scene(circle: Design.Status.negative, at: 40), title: "before.png"),
            new: .init(image: scene(circle: Design.Surface.accent, at: 120), title: "after.png")
        )
        compare.onModeChange = { [weak self] mode in
            self?.showReceipt(
                L10n.format("Compare mode: %@.", ImageCompareView.name(for: mode))
            )
        }
        NSLayoutConstraint.activate([
            compare.widthAnchor.constraint(equalToConstant: 520),
            compare.heightAnchor.constraint(
                equalToConstant: compare.preferredHeight(forWidth: 520)
            )
        ])
        return compare
    }

    /// A real file, because the reader's authority is a file: it reads, fingerprints and
    /// renders it exactly as the Attachments pane does. Written off the main actor.
    private func makeMermaidPreviewSample() -> NSView {
        let preview = MermaidPreviewView()
        NSLayoutConstraint.activate([
            preview.widthAnchor.constraint(equalToConstant: 420),
            preview.heightAnchor.constraint(equalToConstant: 300)
        ])
        let source = MermaidGallerySample.source
        Task { [weak preview] in
            let file = await Task.detached { () -> URL? in
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent(MermaidGallerySample.fileName)
                return (try? Data(source.utf8).write(to: url)) == nil ? nil : url
            }.value
            guard let preview, let file else { return }
            preview.display(file)
        }
        return preview
    }

    /// Two of them side by side at one height: a picture wider than its box and one far
    /// smaller. The pair is the story — the wide one fills the width, the small one keeps its
    /// own size and centres, and neither makes the row any wider than it was given.
    private func makeImagePreviewSample() -> NSView {
        func plate(_ size: NSSize, tint: NSColor) -> NSImage {
            let image = NSImage(size: size)
            image.lockFocus()
            tint.setFill()
            NSRect(origin: .zero, size: size).fill()
            Design.Surface.background.setFill()
            NSRect(x: size.width / 4, y: size.height / 4,
                   width: size.width / 2, height: size.height / 2).fill()
            image.unlockFocus()
            return image
        }

        let wide = ThemedImagePreview()
        wide.image = plate(NSSize(width: 900, height: 400), tint: Design.Surface.accent)
        // The inspector begins from the exact in-memory pixels above; this stable, existing URL
        // supplies only the file identity/actions that a production image gets from its asset.
        wide.fileURL = Bundle.main.bundleURL

        let small = ThemedImagePreview()
        small.image = plate(NSSize(width: 48, height: 48), tint: Design.Status.positive)

        let row = NSStackView(views: [wide, small])
        row.orientation = .horizontal
        row.distribution = .fillEqually
        row.spacing = Design.Spacing.medium
        row.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            row.widthAnchor.constraint(equalToConstant: 520),
            row.heightAnchor.constraint(equalToConstant: 160)
        ])
        return row
    }

    /// The picture and its rail, wired to each other exactly as the report sheet wires them —
    /// this story is the one place the two halves can be exercised without filing a report.
    /// Three related icon actions as one run, plus the same run again with a single member, so
    /// the spacing *inside* a run can be compared against the spacing between the two groups.
    private func makeControlButtonGroupStory() -> NSView {
        let run = ControlButtonGroupView(buttons: [
            galleryToolbarButton(symbol: "arrow.uturn.backward", label: "Step back"),
            galleryToolbarButton(symbol: "arrow.uturn.forward", label: "Step forward"),
            galleryToolbarButton(symbol: "arrow.clockwise", label: "Reload")
        ])
        let single = ControlButtonGroupView(buttons: [
            galleryToolbarButton(symbol: "square.and.arrow.up", label: "Share")
        ])
        return row([run, single])
    }

    /// The pane at the size the inspector gives it, holding a list that is neither empty nor at
    /// its cap, and a chat that has an older revision — the state the footer has most to say about.
    private func makeImageAnnotationPaneStory() -> NSView {
        let pane = ImageAnnotationPaneView()
        pane.setAnnotations(
            galleryAnnotationFixture(),
            sharingState: .changedInChat,
            showsChatActions: true,
            canShare: true
        )
        pane.onShare = { [weak self] in
            self?.showReceipt(L10n.string("Added the current revision to the chat."))
        }
        pane.onRemoveFromChat = { [weak self] in
            self?.showReceipt(L10n.string("Took the revision back out of the chat."))
        }
        NSLayoutConstraint.activate([
            pane.widthAnchor.constraint(equalToConstant: 260),
            pane.heightAnchor.constraint(equalToConstant: 240)
        ])
        return pane
    }

    /// Two receipts side by side, because the sentence under the count is the whole component:
    /// one chat holds this exact revision, the other holds an older one.
    private func makeImageAnnotationReceiptStory() -> NSView {
        let current = ImageAnnotationReceiptView()
        current.configure(count: 3, state: .currentInChat, canShare: false)
        current.onEdit = { [weak self] in
            self?.showReceipt(L10n.string("Reopened the picture for editing."))
        }
        current.onPrimaryAction = { [weak self] in
            self?.showReceipt(L10n.string("Took the receipt's action."))
        }

        let stale = ImageAnnotationReceiptView()
        stale.configure(count: 1, state: .changedSinceShared, canShare: true)
        stale.onEdit = { [weak self] in
            self?.showReceipt(L10n.string("Reopened the picture for editing."))
        }
        stale.onPrimaryAction = { [weak self] in
            self?.showReceipt(L10n.string("Took the receipt's action."))
        }

        let column = NSStackView(views: [current, stale])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Design.Spacing.medium
        column.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([column.widthAnchor.constraint(equalToConstant: 380)])
        return column
    }

    /// One, a handful, and the cap — the three widths the column has to stay legible at.
    private func makeImageAnnotationCountStory() -> NSView {
        row([
            ImageAnnotationCountView(count: 1),
            ImageAnnotationCountView(count: 7),
            ImageAnnotationCountView(count: ImageAnnotationDefaults.maximumCount)
        ])
    }

    /// Notes rather than placeholder text: an empty note and a written one lay out differently,
    /// and the pane is the component that has to hold both.
    private func galleryAnnotationFixture() -> [ImageAnnotation] {
        [
            ImageAnnotation(
                point: CGPoint(x: 0.28, y: 0.34),
                note: L10n.string("The row loses its highlight before the capture is taken.")
            ),
            ImageAnnotation(
                point: CGPoint(x: 0.66, y: 0.58),
                note: L10n.string("This label wraps one word early at this width.")
            ),
            ImageAnnotation(point: CGPoint(x: 0.44, y: 0.80))
        ]
    }

    private func makeImageAnnotationSample() -> NSView {
        let size = NSSize(width: 900, height: 500)
        let plate = NSImage(size: size)
        plate.lockFocus()
        Design.Surface.panel.setFill()
        NSRect(origin: .zero, size: size).fill()
        Design.Surface.accent.setFill()
        NSRect(x: 60, y: 60, width: 240, height: 120).fill()
        Design.Status.positive.setFill()
        NSRect(x: 420, y: 260, width: 300, height: 90).fill()
        plate.unlockFocus()

        let picture = AnnotatedImageView()
        picture.image = plate

        let rail = ImageAnnotationRailView()
        var annotations: [ImageAnnotation] = []

        func apply(_ updated: [ImageAnnotation]) {
            annotations = updated
            picture.annotations = updated
            rail.setAnnotations(updated)
        }

        picture.onAddAnnotation = { point in
            guard annotations.count < ImageAnnotationDefaults.maximumCount else { return }
            let annotation = ImageAnnotation(point: point)
            apply(annotations + [annotation])
            picture.selectedAnnotationID = annotation.id
            rail.selectedAnnotationID = annotation.id
            rail.focusNote(for: annotation.id)
        }
        picture.onSelectAnnotation = { id in
            rail.selectedAnnotationID = id
            if let id { rail.focusNote(for: id) }
        }
        rail.onFocus = { id in picture.selectedAnnotationID = id }
        rail.onRemove = { id in apply(annotations.filter { $0.id != id }) }
        rail.onNoteChange = { id, note in
            apply(annotations.map { $0.id == id ? ImageAnnotation(id: id, point: $0.point, note: note) : $0 })
        }

        let row = NSStackView(views: [picture, rail])
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = Design.Spacing.large
        row.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            row.widthAnchor.constraint(equalToConstant: 620),
            row.heightAnchor.constraint(equalToConstant: 240),
            rail.widthAnchor.constraint(equalToConstant: 220)
        ])
        return row
    }

    /// A path-only corpus covering every semantic class. The names are fixture data rather than
    /// prose: switching between System and an authored theme above is the interaction under test.
    private func makeFileIconSample() -> NSView {
        let fixtures: [(name: String, isDirectory: Bool)] = [
            ("Sources", true),
            ("Parser.swift", false),
            ("README.md", false),
            ("theme.json", false),
            ("preview.png", false),
            ("voice.mp3", false),
            ("demo.mov", false),
            ("release.zip", false),
            ("Threading.xcodeproj", false),
            ("build.sh", false),
            ("NOTICE", false)
        ]

        let samples = fixtures.map { fixture -> NSView in
            let url = URL(fileURLWithPath: "/component-gallery/\(fixture.name)")
            let icon = ThemedFileIconView(url: url, isDirectory: fixture.isDirectory)
            let label = smallLabel(fixture.name)
            let sample = NSStackView(views: [icon, label])
            sample.orientation = .vertical
            sample.alignment = .centerX
            sample.spacing = Design.Spacing.hairline
            return sample
        }
        return row(samples)
    }

    private func makeSubagentSummarySample() -> NSView {
        let summary = SubagentSummaryView()
        summary.update(
            items: [
                SubagentSummaryItem(
                    id: "cargo-ffi",
                    title: "Cargo enrollment ffi",
                    subtitle: "Audit the retained-parent capacity regressions.",
                    state: .working,
                    statusDetail: "Read · 1m 42s · 14 tools · 24.2K tokens",
                    detailLines: [
                        "Started",
                        "Edited rust_target_pipeline.rs",
                        "Running the remaining native Cargo fixtures"
                    ]
                ),
                SubagentSummaryItem(
                    id: "unicode",
                    title: "Unicode audit",
                    subtitle: "Check format controls and display-byte behavior.",
                    state: .completed,
                    statusDetail: "28s · 6 tools · 8.1K tokens",
                    detailLines: ["Found and corrected two format-control comparisons."]
                )
            ],
            workingCount: 1,
            doneCount: 1
        )
        summary.setSelection("cargo-ffi")
        summary.onSelect = { [weak self] threadID in
            self?.showReceipt(
                threadID.map { "Selected subagent \($0)." } ?? "Collapsed subagent activity."
            )
        }
        summary.widthAnchor.constraint(equalToConstant: 520).isActive = true
        return summary
    }

    private func makeSubagentNavigatorSample() -> NSView {
        let navigator = SubagentSummaryView()
        navigator.selectionStyle = .navigation
        navigator.update(
            items: [
                SubagentSummaryItem(
                    id: "storybook",
                    title: "Storybook foundation for the design system",
                    subtitle: nil,
                    role: "default",
                    configurationDetail: "gpt-5.6-sol · Reasoning: xhigh",
                    state: .completed,
                    statusDetail: "4m 12s · 31 tools",
                    usageDetail: "3.1M tokens",
                    detailLines: ["Implemented the Storybook foundation with autodocs and browser tests."],
                    transcriptAvailability: .onDisk(
                        URL(fileURLWithPath: "/component-gallery/agent-storybook.jsonl")
                    )
                ),
                SubagentSummaryItem(
                    id: "docs",
                    title: "Documentation and governance slice",
                    subtitle: nil,
                    role: "default",
                    configurationDetail: "gpt-5.6-sol · Reasoning: xhigh",
                    state: .working,
                    statusDetail: "48s · 6 tools",
                    detailLines: ["Reading docs/ui-implementation-guidance.md"]
                ),
                SubagentSummaryItem(
                    id: "aws",
                    title: "Harden the AWS scaffold",
                    subtitle: nil,
                    role: "default",
                    state: .stopped,
                    statusDetail: nil,
                    detailLines: [],
                    transcriptAvailability: .unavailable
                )
            ],
            workingCount: 1,
            doneCount: 2,
            selectedID: "storybook",
            usageText: "3.8M tokens"
        )
        navigator.onSelect = { [weak self] threadID in
            self?.showReceipt(
                threadID.map { "Selected subagent \($0)." } ?? "Collapsed subagent activity."
            )
        }

        let heading = SubagentTranscriptHeadingView()
        heading.update(title: "Storybook foundation for the design system", state: .completed)

        let stack = NSStackView(views: [navigator, heading])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.Spacing.medium
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.widthAnchor.constraint(equalToConstant: 520),
            navigator.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            navigator.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            heading.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            heading.trailingAnchor.constraint(equalTo: stack.trailingAnchor)
        ])
        return stack
    }

    /// The header at sidebar width, above the footer it mirrors: a titled action at the leading
    /// margin, an icon-only twin at the trailing one. Paired deliberately — the bug the shared
    /// component exists to prevent is the two bands disagreeing about height or margin, and that
    /// is only visible when they are seen together.
    private func makePaneHeaderSample() -> NSView {
        let title = ThemedButton()
        title.title = L10n.string("Projects")
        title.isBordered = false
        title.applyFont(.controlRegular)
        title.target = self
        title.action = #selector(buttonPressed(_:))

        let arrange = ThemedButton()
        arrange.image = NSImage(
            systemSymbolName: "line.3.horizontal.decrease",
            accessibilityDescription: L10n.string("Arrange")
        )?.withSymbolConfiguration(Design.Symbol.configuration(Design.Symbol.control))
        arrange.isBordered = false
        arrange.toolTip = L10n.string("Arrange")
        arrange.target = self
        arrange.action = #selector(buttonPressed(_:))

        let header = PaneHeaderView(leading: [title], trailing: [arrange])

        let pane = ThemedSurfaceView()
        pane.applySurface(fill: Design.Surface.background, radius: .control)
        pane.translatesAutoresizingMaskIntoConstraints = false
        pane.addSubview(header)

        NSLayoutConstraint.activate([
            pane.widthAnchor.constraint(equalToConstant: SidebarDefaults.defaultWidth),
            pane.heightAnchor.constraint(equalToConstant: PaneHeaderView.bandHeight * 2),
            header.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            header.topAnchor.constraint(equalTo: pane.topAnchor)
        ])

        return pane
    }

    /// The notice in the position it ships in rather than on its own, because the thing it has to
    /// get right is a relationship: it is stacked between a pane's header and the pane's content,
    /// and it **pushes** that content down instead of covering it. Driven rather than looked at —
    /// a still picture of a band cannot say whether what was underneath moved.
    private func makePaneNoticeSample() -> NSView {
        let title = NSTextField(labelWithString: L10n.string("Session"))
        title.applyFont(.control)
        let header = PaneHeaderView(leading: [title])

        let content = NSTextField(labelWithString: L10n.string("The pane's content."))
        content.applyFont(.control)
        content.translatesAutoresizingMaskIntoConstraints = false

        let pane = ThemedSurfaceView()
        pane.applySurface(fill: Design.Surface.background, radius: .control)
        pane.translatesAutoresizingMaskIntoConstraints = false
        pane.addSubview(header)
        pane.addSubview(content)

        NSLayoutConstraint.activate([
            pane.widthAnchor.constraint(equalToConstant: GalleryNotice.paneWidth),
            pane.heightAnchor.constraint(equalToConstant: GalleryNotice.paneHeight),
            header.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            header.topAnchor.constraint(equalTo: pane.topAnchor),
            content.leadingAnchor.constraint(
                equalTo: pane.leadingAnchor,
                constant: Design.Spacing.medium
            )
        ])

        paneNoticeHost = pane
        paneNoticeHeaderBottom = header.bottomAnchor
        paneNoticeContent = content
        pinPaneNoticeContent(to: header.bottomAnchor)

        let show = ThemedButton()
        show.title = L10n.string("Show")
        show.applyFont(.controlRegular)
        show.target = self
        show.action = #selector(showGalleryNotice(_:))

        let row = NSStackView(views: [pane, show])
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = Design.Spacing.inset
        return row
    }

    /// The band the launch after a crash puts up, built with the copy that ships rather than a
    /// second version of it that could drift.
    @objc private func showGalleryNotice(_ sender: NSControl) {
        guard let host = paneNoticeHost, let anchor = paneNoticeHeaderBottom else { return }
        dismissGalleryNotice()

        let notice = PaneNoticeView(
            tone: .attention,
            message: L10n.string(
                "Threading quit unexpectedly last time. Its open session and browser windows were not reopened."
            ),
            actions: [
                PaneNoticeAction(title: L10n.string("Restore")) { [weak self] in
                    self?.dismissGalleryNotice()
                },
                PaneNoticeAction(title: L10n.string("Send to Developer"), emphasis: .secondary) {
                    [weak self] in self?.showReceipt(L10n.string("Send to Developer"))
                },
                PaneNoticeAction(title: L10n.string("Show Crash Report"), emphasis: .tertiary) {
                    [weak self] in self?.showReceipt(L10n.string("Show Crash Report"))
                }
            ],
            onDismiss: { [weak self] in self?.dismissGalleryNotice() }
        )

        host.addSubview(notice)
        NSLayoutConstraint.activate([
            notice.topAnchor.constraint(equalTo: anchor),
            notice.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            notice.trailingAnchor.constraint(equalTo: host.trailingAnchor)
        ])
        galleryNotice = notice
        pinPaneNoticeContent(to: notice.bottomAnchor)
    }

    private func dismissGalleryNotice() {
        guard let galleryNotice, let anchor = paneNoticeHeaderBottom else { return }
        galleryNotice.removeFromSuperview()
        self.galleryNotice = nil
        pinPaneNoticeContent(to: anchor)
    }

    /// The pane's content hangs off whichever band is currently its top edge, which is the whole
    /// of "pushes rather than covers" — the same single re-pinned constraint the real pane uses.
    private func pinPaneNoticeContent(to anchor: NSLayoutYAxisAnchor) {
        guard let paneNoticeContent else { return }
        paneNoticeContentTop?.isActive = false
        let constraint = paneNoticeContent.topAnchor.constraint(
            equalTo: anchor,
            constant: Design.Spacing.medium
        )
        constraint.isActive = true
        paneNoticeContentTop = constraint
    }

    /// The sidebar's own ground, at gallery scale — and beside it the plain view it replaced, so
    /// the appearance toggle above shows the difference rather than describing it.
    /// The sidebar footer's shape at the sidebar's width: the titled Settings button alone at
    /// the leading margin, its ink landing on the stated inset.
    private func makePaneFooterSample() -> NSView {
        let gear = ThemedButton()
        gear.title = L10n.string("Settings")
        gear.image = NSImage(
            systemSymbolName: "gearshape",
            accessibilityDescription: L10n.string("Settings")
        )?
            .withSymbolConfiguration(Design.Symbol.configuration(Design.Symbol.control))
        gear.isBordered = false
        gear.applyFont(.controlRegular)
        gear.target = self
        gear.action = #selector(buttonPressed(_:))

        let footer = PaneFooterView(leading: [gear])

        let pane = ThemedSurfaceView()
        pane.applySurface(fill: Design.Surface.background, radius: .control)
        pane.translatesAutoresizingMaskIntoConstraints = false
        pane.addSubview(footer)

        NSLayoutConstraint.activate([
            pane.widthAnchor.constraint(equalToConstant: SidebarDefaults.defaultWidth),
            pane.heightAnchor.constraint(equalToConstant: Design.Size.footerHeight * 2),
            footer.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: pane.bottomAnchor)
        ])

        return pane
    }

    private func makeSidebarBackdropSample() -> NSView {
        let backdrop = SidebarBackdropView()

        NSLayoutConstraint.activate([
            backdrop.widthAnchor.constraint(equalToConstant: 120),
            backdrop.heightAnchor.constraint(equalToConstant: 72)
        ])

        return backdrop
    }

    private func makeScreenshotReportDropTargetSample() -> NSView {
        let target = ScreenshotReportDropTargetView()
        target.translatesAutoresizingMaskIntoConstraints = false
        target.setPresented(true, animated: false)
        NSLayoutConstraint.activate([
            target.widthAnchor.constraint(equalToConstant: 440),
            target.heightAnchor.constraint(equalToConstant: 32)
        ])
        return target
    }

    /// The mark at rest and in all three particle treatments. They are deliberately shown at
    /// inspection size here; the real sidebar exercises Weave at 24pt.
    private func makeThreadingMarkSample() -> NSView {
        let small = ThreadingMarkView()
        let particleMarks = ThreadingMarkParticleMotion.allCases.map {
            ThreadingMarkView(particleMotion: $0)
        }

        var constraints = [
            small.widthAnchor.constraint(equalToConstant: 20),
            small.heightAnchor.constraint(equalToConstant: 20)
        ]
        for (motion, mark) in zip(ThreadingMarkParticleMotion.allCases, particleMarks) {
            constraints += [
                mark.widthAnchor.constraint(equalToConstant: 44),
                mark.heightAnchor.constraint(equalToConstant: 44)
            ]
            mark.setParticlePresentation(
                phase: 0.34,
                heldHoverPhase: motion == .weave ? 0.58 : nil
            )
        }
        NSLayoutConstraint.activate(constraints)

        let replay = ThemedButton()
        replay.title = L10n.string("Replay")
        replay.isBordered = false
        replay.applyFont(.controlRegular)
        replay.target = self
        replay.action = #selector(replayMarkDrawIn(_:))

        let preview = ThemedButton()
        preview.title = L10n.string("Preview")
        preview.isBordered = false
        preview.applyFont(.controlRegular)
        preview.target = self
        preview.action = #selector(previewMarkParticles(_:))

        markSamples = [small] + particleMarks
        particleMarkSamples = particleMarks

        let row = NSStackView(views: [small] + particleMarks + [preview, replay])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = Design.Spacing.medium
        return row
    }

    @objc private func replayMarkDrawIn(_ sender: Any?) {
        particleMarkSamples.forEach { $0.setParticlePresentation(phase: nil) }
        markSamples.forEach { $0.playDrawIn() }
        showReceipt(L10n.string("Mark draw-in replayed."))
    }

    @objc private func previewMarkParticles(_ sender: Any?) {
        particleMarkSamples.forEach {
            $0.setParticlePresentation(phase: nil)
            $0.setHovered(true)
        }
        DispatchQueue.main.asyncAfter(
            deadline: .now()
                + Design.Motion.brandParticleHoverHold
                + Design.Motion.brandParticleBoxTumbleCycle
        ) { [weak self] in
            self?.particleMarkSamples.forEach { $0.setHovered(false) }
        }
        showReceipt(L10n.string("Particle marks previewed."))
    }

    private func makeSidebarBrandSample() -> NSView {
        let brand = SidebarBrandView()

        let pane = ThemedSurfaceView()
        pane.applySurface(fill: Design.Surface.background, radius: .control)
        pane.translatesAutoresizingMaskIntoConstraints = false
        pane.addSubview(brand)

        NSLayoutConstraint.activate([
            pane.widthAnchor.constraint(equalToConstant: SidebarDefaults.defaultWidth),
            pane.heightAnchor.constraint(equalToConstant: PaneHeaderView.bandHeight),
            brand.leadingAnchor.constraint(
                equalTo: pane.leadingAnchor,
                constant: Design.Spacing.inset
            ),
            brand.centerYAnchor.constraint(equalTo: pane.centerYAnchor)
        ])

        return pane
    }

    private func makeSidebarBrandBandSample() -> NSView {
        let band = SidebarBrandBandView()

        let pane = ThemedSurfaceView()
        pane.applySurface(fill: Design.Surface.background, radius: .control)
        pane.translatesAutoresizingMaskIntoConstraints = false
        pane.addSubview(band)

        NSLayoutConstraint.activate([
            pane.widthAnchor.constraint(equalToConstant: SidebarDefaults.defaultWidth),
            pane.heightAnchor.constraint(equalToConstant: PaneHeaderView.bandHeight),
            band.topAnchor.constraint(equalTo: pane.topAnchor),
            band.bottomAnchor.constraint(equalTo: pane.bottomAnchor),
            band.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
            band.trailingAnchor.constraint(equalTo: pane.trailingAnchor)
        ])

        return pane
    }

    /// The app's own icon dressed as a theme logo, so the story moves under every theme rather
    /// than only under one that ships a logo. Shown at the mark samples' inspection size; the
    /// sidebar wears it at 24pt.
    private func makeThemeLogoSample() -> NSView {
        let logo = ThemeLogoView()
        themeLogoSample = logo
        configureThemeLogoSample()

        NSLayoutConstraint.activate([
            logo.widthAnchor.constraint(equalToConstant: 44),
            logo.heightAnchor.constraint(equalToConstant: 44)
        ])

        let row = NSStackView(views: [
            logo,
            button("Fizz", action: #selector(toggleThemeLogoFizz(_:))),
            button("Press", action: #selector(pressThemeLogo(_:))),
            button("Launch", action: #selector(launchThemeLogo(_:)))
        ])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = Design.Spacing.large
        return row
    }

    /// Restated before every gesture: the particles' inks are the current theme's, and the
    /// gallery's theme can change between two presses.
    private func configureThemeLogoSample() {
        guard let logo = themeLogoSample else { return }
        let spec = SidebarStyle.Brand.LogoMotion(
            hover: .lift,
            press: .pop,
            launch: .bounce,
            particles: ThemeParticles(style: .fizz, colors: [.role(.accent)], density: 0.8)
        )
        let particles = spec.particles.map {
            ThemeBackdropAppearance.particles(
                $0,
                theme: AppThemePalette.current,
                appearance: logo.effectiveAppearance
            )
        }
        logo.configure(
            image: NSImage(named: NSImage.applicationIconName),
            motion: SidebarAppearance.Brand.LogoMotion(spec: spec, particles: particles)
        )
        if themeLogoSampleHovered { logo.setHovered(true) }
    }

    @objc private func toggleThemeLogoFizz(_ sender: Any?) {
        themeLogoSampleHovered.toggle()
        configureThemeLogoSample()
        themeLogoSample?.setHovered(themeLogoSampleHovered)
        showReceipt(
            themeLogoSampleHovered ? L10n.string("Logo fizzing.") : L10n.string("Logo at rest.")
        )
    }

    @objc private func pressThemeLogo(_ sender: Any?) {
        configureThemeLogoSample()
        themeLogoSample?.playPress()
        showReceipt(L10n.string("Logo press played."))
    }

    @objc private func launchThemeLogo(_ sender: Any?) {
        configureThemeLogoSample()
        themeLogoSample?.playLaunch()
        showReceipt(L10n.string("Logo launch played."))
    }

    /// The app's own icon in every pose, so the story moves under every theme: what changes
    /// between moods is the motion and the stream, which is what this story is for.
    private func makeThemeMascotSample() -> NSView {
        let mascot = ThemeMascotView()
        themeMascotSample = mascot
        NSLayoutConstraint.activate([
            mascot.widthAnchor.constraint(equalToConstant: 72),
            mascot.heightAnchor.constraint(equalToConstant: 72)
        ])
        configureThemeMascotSample(mood: .idle)

        let moods: [(String, Selector)] = [
            ("Resting", #selector(showMascotResting(_:))),
            ("Idle", #selector(showMascotIdle(_:))),
            ("Working", #selector(showMascotWorking(_:))),
            ("Attention", #selector(showMascotAttention(_:))),
            ("Celebrating", #selector(showMascotCelebrating(_:)))
        ]
        let row = NSStackView(views: [mascot] + moods.map { button($0.0, action: $0.1) })
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = Design.Spacing.medium
        return row
    }

    /// Restated before every mood: the particles' inks are the current theme's.
    private func configureThemeMascotSample(mood: ThemeMascotMood) {
        guard let mascot = themeMascotSample,
              let image = NSImage(named: NSImage.applicationIconName) else { return }
        let theme = AppThemePalette.current
        let appearance = mascot.effectiveAppearance
        func pose(
            _ motion: ThemeMascot.Motion,
            every: Double? = nil,
            particles: ThemeParticles? = nil
        ) -> SidebarAppearance.Mascot.Pose {
            let spec = ThemeMascot.Pose(asset: "sample", motion: motion, every: every, particles: particles)
            return SidebarAppearance.Mascot.Pose(
                spec: spec,
                image: image,
                particles: particles.map {
                    ThemeBackdropAppearance.particles($0, theme: theme, appearance: appearance)
                }
            )
        }
        let poses: [ThemeMascotMood: SidebarAppearance.Mascot.Pose] = [
            .resting: pose(.breathe, every: 3),
            .idle: pose(.bob),
            .working: pose(.hop, particles: ThemeParticles(style: .embers, colors: [.role(.accent)])),
            .attention: pose(.sway),
            .celebrating: pose(.pop, every: 1, particles: ThemeParticles(
                style: .confetti,
                colors: [.role(.accent), .role(.label)],
                density: 0.8
            ))
        ]
        let resolved = SidebarAppearance.Mascot(
            spec: ThemeMascot(poses: poses.mapValues(\.spec)),
            poses: poses
        )
        mascot.configure(resolved, mood: mood, fallbackMood: mood)
    }

    private func showMascot(_ mood: ThemeMascotMood) {
        configureThemeMascotSample(mood: mood)
        showReceipt(L10n.string("Mascot pose changed."))
    }

    @objc private func showMascotResting(_ sender: Any?) { showMascot(.resting) }
    @objc private func showMascotIdle(_ sender: Any?) { showMascot(.idle) }
    @objc private func showMascotWorking(_ sender: Any?) { showMascot(.working) }
    @objc private func showMascotAttention(_ sender: Any?) { showMascot(.attention) }
    @objc private func showMascotCelebrating(_ sender: Any?) { showMascot(.celebrating) }

    /// The real strip on a sidebar ground, at a column's width.
    private func makeSidebarMascotSample() -> NSView {
        let column = NSView()
        column.translatesAutoresizingMaskIntoConstraints = false
        let ground = SidebarBackdropView()
        let strip = SidebarMascotView()
        column.addSubview(ground)
        column.addSubview(strip)
        NSLayoutConstraint.activate([
            column.widthAnchor.constraint(equalToConstant: 240),
            column.heightAnchor.constraint(equalToConstant: 140),
            ground.topAnchor.constraint(equalTo: column.topAnchor),
            ground.bottomAnchor.constraint(equalTo: column.bottomAnchor),
            ground.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            ground.trailingAnchor.constraint(equalTo: column.trailingAnchor),
            strip.topAnchor.constraint(equalTo: column.topAnchor),
            strip.bottomAnchor.constraint(equalTo: column.bottomAnchor),
            strip.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: column.trailingAnchor)
        ])
        return column
    }

    /// A wash in the current theme's own roles, with snow over it. Dynamic role colours, so
    /// the sample follows a theme switch the way a theme's own stops would.
    private static var welcomeSample: ThemeWelcome {
        ThemeWelcome(
            backdrop: ThemeBackdrop(
                gradient: ThemeBackdrop.Gradient(
                    stops: [
                        .init(color: Design.Surface.ground, position: 0),
                        .init(color: Design.Surface.accentMuted, position: 1)
                    ],
                    angleDegrees: 160
                ),
                particles: ThemeParticles(style: .snow, colors: [.role(.label)], density: 0.6)
            ),
            scrim: ThemeWelcome.Scrim(hero: 0.6, prompt: 0.75)
        )
    }

    private func makeThemeWelcomeGroundSample() -> NSView {
        let ground = ThemeWelcomeGroundView()
        ground.translatesAutoresizingMaskIntoConstraints = false
        ground.preview = Self.welcomeSample
        NSLayoutConstraint.activate([
            ground.widthAnchor.constraint(equalToConstant: 360),
            ground.heightAnchor.constraint(equalToConstant: 140)
        ])
        return ground
    }

    /// The four marks side by side, the logo and mascot drawn from the app's own icon so the
    /// story shows each under every theme.
    private func makeThemeWelcomeMarkSample() -> NSView {
        let icon = NSImage(named: NSImage.applicationIconName) ?? NSImage()
        let pose = SidebarAppearance.Mascot.Pose(
            spec: ThemeMascot.Pose(asset: "sample", motion: .bob),
            image: icon,
            particles: nil
        )
        let mascot = SidebarAppearance.Mascot(
            spec: ThemeMascot(poses: [.idle: pose.spec]),
            poses: [.idle: pose]
        )
        let marks: [(String, ThemeWelcomeAppearance.Mark)] = [
            ("App", .app),
            ("Logo", .logo(icon)),
            ("Mascot", .mascot(mascot)),
            ("None", .hidden)
        ]
        return row(marks.map { title, mark in
            let view = ThemeWelcomeMarkView(defaultSide: ComposerDefaults.heroMarkSide)
            view.previewSide = 56
            view.preview = mark
            return labelledControl(title, control: view)
        })
    }

    /// A hero and a box over a snowy wash, veiled — the composer's arrangement in miniature.
    private func makeThemeWelcomeScrimSample() -> NSView {
        let stage = ThemeWelcomeGroundView()
        stage.translatesAutoresizingMaskIntoConstraints = false
        stage.preview = Self.welcomeSample

        let scrim = ThemeWelcomeScrimView()
        scrim.preview = Self.welcomeSample
        welcomeScrimSample = scrim
        stage.addSubview(scrim)
        NSLayoutConstraint.activate([
            scrim.topAnchor.constraint(equalTo: stage.topAnchor),
            scrim.bottomAnchor.constraint(equalTo: stage.bottomAnchor),
            scrim.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            scrim.trailingAnchor.constraint(equalTo: stage.trailingAnchor)
        ])

        let greeting = NSTextField(labelWithString: L10n.string("Good evening."))
        greeting.applyFont(.heading)
        greeting.textColor = Design.Text.label
        greeting.translatesAutoresizingMaskIntoConstraints = false
        let box = ThemedSurfaceView()
        box.applySurface(fill: Design.Surface.panel, radius: .panel, border: Design.Surface.border)
        box.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(greeting)
        stage.addSubview(box)
        NSLayoutConstraint.activate([
            stage.widthAnchor.constraint(equalToConstant: 360),
            stage.heightAnchor.constraint(equalToConstant: 200),
            greeting.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            greeting.topAnchor.constraint(equalTo: stage.topAnchor, constant: Design.Spacing.pane),
            box.leadingAnchor.constraint(equalTo: stage.leadingAnchor, constant: Design.Spacing.pane),
            box.trailingAnchor.constraint(equalTo: stage.trailingAnchor, constant: -Design.Spacing.pane),
            box.bottomAnchor.constraint(equalTo: stage.bottomAnchor, constant: -Design.Spacing.large),
            box.heightAnchor.constraint(equalToConstant: 56)
        ])
        stage.layoutSubtreeIfNeeded()
        scrim.heroRegion = greeting.frame
        scrim.promptRegion = box.frame

        let column = NSStackView(views: [
            stage,
            button("Veils", action: #selector(toggleWelcomeVeils(_:)))
        ])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Design.Spacing.small
        return column
    }

    @objc private func toggleWelcomeVeils(_ sender: Any?) {
        guard let scrim = welcomeScrimSample else { return }
        scrim.preview = scrim.preview?.scrim == nil
            ? Self.welcomeSample
            : ThemeWelcome(backdrop: Self.welcomeSample.backdrop)
        showReceipt(L10n.string(scrim.isHidden ? "Veils off." : "Veils on."))
    }

    private func makeThemeArrivalSample() -> NSView {
        let stage = ThemedSurfaceView()
        stage.applySurface(fill: Design.Surface.background, radius: .control)
        stage.translatesAutoresizingMaskIntoConstraints = false
        arrivalStage = stage

        NSLayoutConstraint.activate([
            stage.widthAnchor.constraint(equalToConstant: SidebarDefaults.defaultWidth * 1.5),
            stage.heightAnchor.constraint(equalToConstant: PaneHeaderView.bandHeight * 3)
        ])

        let column = NSStackView(views: [
            stage,
            button("Play", action: #selector(playThemeArrival(_:)))
        ])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Design.Spacing.small
        return column
    }

    @objc private func playThemeArrival(_ sender: Any?) {
        guard let stage = arrivalStage else { return }
        guard ThemeParticleHold.motionAllowed else {
            showReceipt(L10n.string("Theme animations are off."))
            return
        }
        let sample = ThemeTransition(
            particles: ThemeParticles(style: .sparkle, colors: [.role(.accent)], density: 0.8),
            shimmer: true
        )
        guard let palette = ThemeTransitionPresenter.palette(
            for: AppThemeLibrary.current,
            fallback: sample
        ) else { return }
        stage.subviews.compactMap { $0 as? ThemeTransitionOverlayView }
            .forEach { $0.removeFromSuperview() }
        let overlay = ThemeTransitionOverlayView(frame: stage.bounds)
        stage.addSubview(overlay)
        overlay.play(palette) {}
        showReceipt(L10n.string("Arrival played."))
    }

    private func makeAgentWorkloadAnalyzerSample() -> NSView {
        let row = NSStackView(views: [
            makeWorkloadAnalyzerSpecimen(workingCount: 0, atTopEffort: false),
            makeWorkloadAnalyzerSpecimen(workingCount: 3, atTopEffort: false),
            makeWorkloadAnalyzerSpecimen(workingCount: 12, atTopEffort: true)
        ])
        row.orientation = .horizontal
        row.spacing = Design.Spacing.medium
        return row
    }

    /// Presented rather than frozen, because the analyzer is a live reading and the gallery is
    /// where its real cadence is reviewed. It starts no frame timer at an idle workload and none
    /// under Reduce Motion, so the resting specimen stays still on the component's own terms
    /// rather than on a test seam's.
    private func makeWorkloadAnalyzerSpecimen(workingCount: Int, atTopEffort: Bool) -> NSView {
        let analyzer = AgentWorkloadAnalyzerView()
        analyzer.update(intensity: AgentIntensity(
            workload: AgentWorkload(workingCount: workingCount, anyAtTopEffort: atTopEffort),
            recentActivity: 0,
            measuredAt: 0
        ))
        analyzer.setPresented(true)
        return analyzer
    }

    private func makeSurfaceViewSample() -> NSView {
        let themed = ThemedSurfaceView()
        themed.applySurface(fill: Design.Surface.background, radius: .panel)

        let row = NSStackView(views: [themed, makeSurfaceLabel()])
        row.orientation = .horizontal
        row.spacing = Design.Spacing.medium

        NSLayoutConstraint.activate([
            themed.widthAnchor.constraint(equalToConstant: 120),
            themed.heightAnchor.constraint(equalToConstant: 72)
        ])

        return row
    }

    private func makeSurfaceLabel() -> NSView {
        // localization-ignore: This is the literal design-token API being demonstrated.
        let label = NSTextField(labelWithString: "Surface.background")
        label.applyFont(.code())
        label.textColor = Design.Text.secondary
        return label
    }

    /// Two panes and the seam between them, which is the whole of what this component draws.
    private func makeSplitViewSample() -> NSView {
        let split = ThemedSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.translatesAutoresizingMaskIntoConstraints = false

        for fill in [Design.Surface.panel, Design.Surface.elevated] {
            let pane = NSView()
            pane.applySurface(fill: fill, radius: .fixed(0))
            split.addArrangedSubview(pane)
        }

        NSLayoutConstraint.activate([
            split.widthAnchor.constraint(equalToConstant: 260),
            split.heightAnchor.constraint(equalToConstant: 72)
        ])

        return split
    }

    private func makeWorkspaceDockPreviewSample() -> NSView {
        let width: CGFloat = 340
        let height: CGFloat = 140
        let preview = WorkspaceDockPreview()
        preview.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            preview.widthAnchor.constraint(equalToConstant: width),
            preview.heightAnchor.constraint(equalToConstant: height)
        ])

        let scopes = [L10n.string("Whole workspace"), L10n.string("Conversation"), L10n.string("Side panel")]
        let landings = [
            NSRect(x: 0, y: height / 2, width: width, height: height / 2),
            NSRect(x: 0, y: height / 2, width: width * 0.6, height: height / 2),
            NSRect(x: width * 0.6, y: height / 2, width: width * 0.4, height: height / 2)
        ]
        let chooser = ChipView()
        var selected = 0
        let select: (Int) -> Void = { [weak chooser, weak preview] index in
            selected = index
            chooser?.configure(symbolName: nil, title: scopes[index])
            preview?.present(landings[index], title: L10n.string("Split Below") + " · " + scopes[index])
        }
        chooser.itemsProvider = {
            scopes.enumerated().map { index, title in
                .item(ThemedMenuItem(title: title, representedValue: index, isSelected: index == selected))
            }
        }
        chooser.onSelect = { item in
            guard let index = item.representedValue as? Int, scopes.indices.contains(index) else { return }
            select(index)
        }
        select(0)

        let stack = NSStackView(views: [chooser, preview])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.Spacing.small
        return stack
    }

    /// Two halves and the fold between them, wired the way a pane wires it: the travel moves the
    /// upper half's height constraint between a floor and a ceiling, and the double-click puts it
    /// back where the sample opened.
    ///
    /// Inside a split view, because half of what the fold answers for only exists there. The fold
    /// runs edge to edge, so its leading end lands on the seam beside its pane, and that corner
    /// holds both — a fold in a bare host has no seam to offer and the gesture could not be tried.
    /// The pane on the left is the thing the corner moves.
    private func makePaneFoldDividerSample() -> NSView {
        let opening: CGFloat = 36
        let floor: CGFloat = 12
        let ceiling: CGFloat = 108

        let upper = NSView()
        upper.applySurface(fill: Design.Surface.panel, radius: .fixed(0))
        upper.translatesAutoresizingMaskIntoConstraints = false
        let lower = NSView()
        lower.applySurface(fill: Design.Surface.elevated, radius: .fixed(0))
        lower.translatesAutoresizingMaskIntoConstraints = false

        let upperHeight = upper.heightAnchor.constraint(equalToConstant: opening)
        let fold = PaneFoldDivider()
        fold.onDrag = { travel in
            upperHeight.constant = min(max(upperHeight.constant + travel, floor), ceiling)
        }
        fold.onReset = { upperHeight.constant = opening }

        // Placed by the split view, so it states no size of its own — the pane it stands in is
        // what has a width here, and it is the divider beside it that decides what that is.
        let host = NSView()
        for half in [upper, fold, lower] { host.addSubview(half) }

        NSLayoutConstraint.activate([
            upper.topAnchor.constraint(equalTo: host.topAnchor),
            upper.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            upper.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            upperHeight,

            fold.topAnchor.constraint(equalTo: upper.bottomAnchor),
            fold.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            fold.trailingAnchor.constraint(equalTo: host.trailingAnchor),

            lower.topAnchor.constraint(equalTo: fold.bottomAnchor),
            lower.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            lower.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            lower.bottomAnchor.constraint(equalTo: host.bottomAnchor)
        ])

        let neighbour = NSView()
        neighbour.applySurface(fill: Design.Surface.background, radius: .fixed(0))

        let split = ThemedSplitView()
        split.translatesAutoresizingMaskIntoConstraints = false
        split.addArrangedSubview(neighbour)
        split.addArrangedSubview(host)

        NSLayoutConstraint.activate([
            split.widthAnchor.constraint(equalToConstant: 340),
            split.heightAnchor.constraint(equalToConstant: ceiling + Design.Spacing.large)
        ])

        return split
    }

    /// The three components that dress a live web view.
    ///
    /// They are the hardest ones in the vocabulary to review in place: each appears only over a
    /// real page, two of them fold their own controls away below a width threshold, and the
    /// third declines hit testing entirely unless it has been switched on. A story is the only
    /// place all of that can be driven without a browser — which is the argument the catalogue
    /// test makes for every component, and why it went red the moment these landed.
    // MARK: Shared row anatomy

    /// The production views conversation and navigator rows are assembled from, each shown
    /// outside the controller or sidebar that normally hosts it.
    private func makeSharedAnatomySection() -> NSView {
        section(
            "Shared row anatomy",
            note: "The pieces conversation and navigator rows are built from, each shown without its usual host.",
            rows: [
                story(
                    "PromptTextView & PromptTextScrollView",
                    "The composer's text network on its own: the editor and the scroll view that "
                        + "carries it, as a host mounts it directly. Type, select and scroll; "
                        + "Return submits.",
                    makePromptTextStory()
                ),
                story(
                    "DiffView",
                    "An edit as the conversation shows it, built from the same old and new text "
                        + "a tool call carries. Select and copy any line.",
                    makeDiffViewStory()
                ),
                story(
                    "ConversationVirtualRowHost",
                    "Two hosts stating different column widths. The content keeps its side "
                        + "insets, centres in the column and stops at the readable measure; the "
                        + "narrower one wraps rather than overflowing.",
                    makeRowHostStory()
                ),
                story(
                    "ThemedMenuRowView",
                    "Rows from one menu plan: a checked choice, one with a shortcut and a "
                        + "disabled one. Hover to highlight; click to choose.",
                    makeMenuRowStory()
                ),
                story(
                    "ThemedMenuSurfaceView & ThemedMenuHeaderView",
                    "The menu panel, section heading, scrolling and choices as one live view. "
                        + "Hover or click a choice.",
                    makeMenuSurfaceStory()
                ),
                story(
                    "ThemedProjectRowView, ThemedSessionRowContentView & ThemedTerminalRowContentView",
                    "The navigator's row shells — a project with its count, a checkout with its "
                        + "actions shown, a conversation and a running terminal — outside the "
                        + "sidebar that owns their selection and hover.",
                    makeNavigatorRowStory()
                )
            ]
        )
    }

    private func makePromptTextStory() -> NSView {
        let editor = PromptTextView.scrollingPrompt()
        editor.textView.placeholder = L10n.string("Type a prompt; Return submits")
        editor.textView.onSubmit = { [weak self, weak editor] _ in
            guard let text = editor?.textView.string else { return }
            self?.showReceipt(L10n.format("PromptTextView submitted “%@”.", String(text.prefix(80))))
        }
        editor.applySurface(fill: Design.Surface.elevated, radius: .control)
        editor.fixSize(width: 360, height: 72)
        return editor
    }

    private func makeDiffViewStory() -> NSView {
        // localization-ignore: sample source code shown in the diff.
        let lines = EditDiff.lines(forTool: "Edit", input: [
            "file_path": "/tmp/greeting.swift",
            "old_string": "func greeting() -> String {\n    return \"Hello\"\n}\n",
            "new_string": "func greeting() -> String {\n    // Unicode é and 👩🏽‍🚀\n    return \"Hello, gallery\"\n}\n"
        ]) ?? []
        let diff = DiffView(lines: lines, path: "greeting.swift")
        diff.fixSize(width: 420)
        return diff
    }

    private func makeRowHostStory() -> NSView {
        func host(width: CGFloat) -> NSView {
            let host = ConversationVirtualRowHost()
            host.translatesAutoresizingMaskIntoConstraints = false
            let text = NSTextField(wrappingLabelWithString: L10n.string(
                "A row's content sits inside the column its host states, centred and capped at the readable measure."
            ))
            text.applyFont(.body, in: .conversation)
            text.textColor = Design.Text.label
            host.install(text, topInset: Design.Spacing.small, bottomInset: Design.Spacing.small, onRelease: nil)
            host.setColumnWidth(width)
            host.applySurface(fill: Design.Surface.elevated, radius: .control)
            return host
        }
        let stack = NSStackView(views: [host(width: 420), host(width: 220)])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.Spacing.medium
        return stack
    }

    private func makeMenuRowStory() -> NSView {
        let entries: [ThemedMenuEntry] = [
            .item(ThemedMenuItem(title: L10n.string("Compact"), isSelected: true)),
            .item(ThemedMenuItem(title: L10n.string("Expanded"),
                                 shortcut: KeyboardShortcut(key: "e", modifiers: .command))),
            .separator,
            .item(ThemedMenuItem(title: L10n.string("Unavailable"), isEnabled: false))
        ]
        let plan = ThemedMenuRowPlan(entries: entries)
        let rows = entries.indices.compactMap { index -> NSView? in
            guard let row = plan.row(at: index) else { return nil }
            row.onChoose = { [weak self] _, item in
                self?.showReceipt(L10n.format("ThemedMenuRowView chose “%@”.", item.title))
            }
            row.fixSize(width: 240, height: plan.heights[index])
            return row
        }
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.applySurface(fill: Design.Surface.elevated, radius: .control)
        return stack
    }

    private func makeMenuSurfaceStory() -> NSView {
        let entries: [ThemedMenuEntry] = [
            .header(L10n.string("Layout")),
            .item(ThemedMenuItem(title: L10n.string("Compact"), isSelected: true)),
            .item(ThemedMenuItem(title: L10n.string("Expanded"))),
            .separator,
            .header(L10n.string("Actions")),
            .item(ThemedMenuItem(title: L10n.string("Rename…")))
        ]
        let surface = ThemedMenuSurfaceView(
            frame: NSRect(x: 0, y: 0, width: 260, height: 180),
            entries: entries,
            selectedEntryIndex: 1
        )
        surface.onHighlight = { [weak surface] index in
            surface?.highlight(index, scrollIntoView: false)
        }
        surface.onChoose = { [weak self] _, item in
            self?.showReceipt(L10n.format("ThemedMenuSurfaceView chose “%@”.", item.title))
        }
        surface.fixSize(width: 260, height: 180)
        return surface
    }

    private func makeNavigatorRowStory() -> NSView {
        let project = ThemedProjectRowView(frame: .zero)
        // localization-ignore: sample project name.
        project.configure(.project(name: "Threading"), count: 3)
        let checkout = ThemedProjectRowView(frame: .zero)
        // localization-ignore: sample branch, project and path names.
        checkout.configure(.checkout(branch: "linux-appkit", fallbackName: "Threading",
                                     abbreviatedPath: "~/repo/Threading"), count: 1)
        checkout.setHoverControlsVisible(true, animated: false)
        let session = ThemedSessionRowContentView()
        session.setTitle(L10n.string("Native conversation"))
        session.setIcon(AgentBrandIcons.claude)
        let terminal = ThemedTerminalRowContentView()
        terminal.setTitle(L10n.string("Project terminal"))
        terminal.setIcon(NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)?
            .withSymbolConfiguration(Design.Symbol.configuration(SidebarRowDefaults.iconSize, weight: .regular)))
        terminal.setInk(selected: false, running: true)
        let rows: [NSView] = [project, checkout, session, terminal]
        for row in rows { row.fixSize(width: 260, height: SidebarDefaults.rowHeight) }
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.Spacing.hairline
        return stack
    }

    private func makeBrowserChromeSection() -> NSView {
        let findBar = BrowserFindBar()
        // The app's own name, which is a plausible query, the same word in every language, and
        // read from the bundle rather than written down — see `AppInfo`.
        findBar.queryField.stringValue = AppInfo.name
        findBar.setMatchFound(true)
        findBar.onFind = { [weak self] query, backwards in
            self?.showReceipt(L10n.format(
                backwards ? "BrowserFindBar searched back for “%@”."
                    : "BrowserFindBar searched for “%@”.",
                query
            ))
        }
        findBar.onDismiss = { [weak self] in
            self?.showReceipt(L10n.string("BrowserFindBar asked to close."))
        }

        let deviceToolbar = BrowserDeviceToolbar()
        deviceToolbar.setViewport(
            CGSize(width: 390, height: 844),
            preset: BrowserViewportPreset.catalog.last
        )
        deviceToolbar.onChoosePreset = { [weak self] preset in
            self?.showReceipt(L10n.format(
                "BrowserDeviceToolbar chose %@.",
                preset?.title ?? L10n.string("Responsive")
            ))
        }
        deviceToolbar.onApplyCustomSize = { [weak self] width, height in
            self?.showReceipt(L10n.format(
                "BrowserDeviceToolbar applied %lld×%lld.",
                Int64(width),
                Int64(height)
            ))
            return true
        }
        deviceToolbar.onRotate = { [weak self] in
            self?.showReceipt(L10n.string("BrowserDeviceToolbar rotated the viewport."))
        }
        deviceToolbar.onDismiss = { [weak self] in
            self?.showReceipt(L10n.string("BrowserDeviceToolbar asked to hide."))
        }

        // Switched on, because an overlay in its resting state is a component that deliberately
        // draws and answers nothing — a blank card would be an accurate and useless story.
        let overlay = BrowserAnnotationOverlay()
        overlay.translatesAutoresizingMaskIntoConstraints = false
        let annotationScope = KeyEquivalentScopeView()
        annotationScope.translatesAutoresizingMaskIntoConstraints = false
        annotationScope.addSubview(overlay)
        annotationScope.onKeyEquivalent = { [weak self] event in
            guard event.modifierFlags.intersection(KeyboardShortcut.eventModifierMask) == .command,
                  event.keyCode == 15 else { return false }
            self?.showReceipt(L10n.string("KeyEquivalentScopeView handled Reload inside the annotation story."))
            return true
        }
        overlay.setPendingSend(count: 2, sending: false)
        overlay.onSend = { [weak self, weak overlay] in
            overlay?.setPendingSend(count: 0, sending: false)
            self?.showReceipt(L10n.string("AnnotationSendBar sent the pending notes."))
        }
        overlay.isAnnotating = true
        overlay.markers = [
            BrowserAnnotationMarker(id: 1, point: CGPoint(x: 54, y: 34)),
            BrowserAnnotationMarker(id: 2, point: CGPoint(x: 168, y: 66))
        ]
        // A stand-in for what the live browser reports under the pointer. Deliberately not
        // localized: at runtime this text is the *page's* own, and no page is translated by us.
        overlay.hoveredTarget = BrowserAnnotationTarget(
            rect: CGRect(x: 232, y: 24, width: 190, height: 56),
            label: "button \u{201C}Sign in\u{201D}"
        )
        overlay.onAdd = { [weak self] point in
            guard let self else { return }
            let next = (overlay.markers.map(\.id).max() ?? 0) + 1
            overlay.markers.append(BrowserAnnotationMarker(id: next, point: point))
            overlay.setPendingSend(count: overlay.markers.count, sending: false)
            self.showReceipt(L10n.format("BrowserAnnotationOverlay placed pin %lld.", Int64(next)))
        }
        overlay.onSelect = { [weak self] id in
            self?.showReceipt(L10n.format("BrowserAnnotationOverlay selected pin %lld.", Int64(id)))
        }
        overlay.onDismiss = { [weak self] in
            self?.showReceipt(L10n.string("BrowserAnnotationOverlay left annotation mode."))
        }
        overlay.applySurface(
            fill: Design.Surface.ground,
            radius: .control,
            border: Design.Surface.border
        )

        // The baseline overlay's story needs something under it to be a story at all: the whole
        // point of the component is that the surface beneath stays reachable, so the card puts a
        // real button behind it and the receipt says which of the two took the click.
        let underlying = ThemedButton(
            title: L10n.string("A control on the page beneath"),
            target: self,
            action: #selector(baselineOverlayPassThroughClicked)
        )
        underlying.translatesAutoresizingMaskIntoConstraints = false

        let baselineOverlay = BrowserBaselineOverlay()
        baselineOverlay.translatesAutoresizingMaskIntoConstraints = false
        baselineOverlay.content = BrowserBaselineOverlayContent(
            image: Self.baselineOverlaySample(),
            name: "Signed-in dashboard",
            captureKind: .viewport,
            capturedScroll: .zero,
            captureSize: CGSize(width: 460, height: 120)
        )
        baselineOverlay.onDismiss = { [weak self] in
            self?.showReceipt(L10n.string("BrowserBaselineOverlay stopped holding its baseline."))
        }

        let baselineCard = NSView()
        baselineCard.translatesAutoresizingMaskIntoConstraints = false
        baselineCard.addSubview(underlying)
        baselineCard.addSubview(baselineOverlay)

        // An existing annotation, so Delete is present: the editor hides that button for a pin
        // being placed for the first time, and the story with it would be the smaller of the two.
        let editor = BrowserAnnotationEditor(
            identifier: 2,
            note: L10n.string("The sign-in button loses its label under 380 pt."),
            isExisting: true
        )
        editor.onSave = { [weak self] in
            self?.showReceipt(L10n.string("BrowserAnnotationEditor saved the note."))
        }
        editor.onCancel = { [weak self] in
            self?.showReceipt(L10n.string("BrowserAnnotationEditor dismissed without saving."))
        }
        editor.onDelete = { [weak self] in
            self?.showReceipt(L10n.string("BrowserAnnotationEditor deleted the annotation."))
        }

        // The plate on its own, over something mid-toned. Its whole job is to stay visible against
        // a page the theme does not control, which only a story with a page under it can show.
        let surfaceCard = NSView()
        surfaceCard.translatesAutoresizingMaskIntoConstraints = false
        surfaceCard.wantsLayer = true
        surfaceCard.applySurface(fill: Design.Surface.ground, radius: .control, border: Design.Surface.border)
        let pageStandIn = annotationPageStandIn()
        let annotationSurface = BrowserAnnotationSurfaceView(frame: .zero)
        surfaceCard.addSubview(pageStandIn)
        surfaceCard.addSubview(annotationSurface)

        for bar in [findBar, deviceToolbar] as [NSView] {
            bar.widthAnchor.constraint(equalToConstant: 460).isActive = true
        }
        NSLayoutConstraint.activate([
            editor.widthAnchor.constraint(equalToConstant: 320),
            surfaceCard.widthAnchor.constraint(equalToConstant: 460),
            surfaceCard.heightAnchor.constraint(equalToConstant: 120),
            pageStandIn.topAnchor.constraint(equalTo: surfaceCard.topAnchor),
            pageStandIn.bottomAnchor.constraint(equalTo: surfaceCard.bottomAnchor),
            pageStandIn.leadingAnchor.constraint(equalTo: surfaceCard.leadingAnchor),
            pageStandIn.trailingAnchor.constraint(equalTo: surfaceCard.trailingAnchor),
            annotationSurface.centerXAnchor.constraint(equalTo: surfaceCard.centerXAnchor),
            annotationSurface.centerYAnchor.constraint(equalTo: surfaceCard.centerYAnchor),
            annotationSurface.widthAnchor.constraint(equalToConstant: 220),
            annotationSurface.heightAnchor.constraint(equalToConstant: 72),
            overlay.widthAnchor.constraint(equalToConstant: 460),
            overlay.heightAnchor.constraint(equalToConstant: 120),
            overlay.leadingAnchor.constraint(equalTo: annotationScope.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: annotationScope.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: annotationScope.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: annotationScope.bottomAnchor),
            baselineCard.widthAnchor.constraint(equalToConstant: 460),
            baselineCard.heightAnchor.constraint(equalToConstant: 120),
            underlying.centerXAnchor.constraint(equalTo: baselineCard.centerXAnchor),
            underlying.centerYAnchor.constraint(equalTo: baselineCard.centerYAnchor),
            baselineOverlay.topAnchor.constraint(equalTo: baselineCard.topAnchor),
            baselineOverlay.bottomAnchor.constraint(equalTo: baselineCard.bottomAnchor),
            baselineOverlay.leadingAnchor.constraint(equalTo: baselineCard.leadingAnchor),
            baselineOverlay.trailingAnchor.constraint(equalTo: baselineCard.trailingAnchor)
        ])

        return section(
            "Browser chrome",
            note: "The bars fold their labels below their own width thresholds; drag the gallery narrower to see it.",
            rows: [
                story(
                    "BrowserFindBar",
                    "Find in page, with the match count folded away when the bar is narrow.",
                    findBar
                ),
                story(
                    "BrowserDeviceToolbar",
                    "CSS viewport presets and a custom size; no touch or device emulation.",
                    deviceToolbar
                ),
                story(
                    "BrowserViewportClipView",
                    "Pan the oversized responsive canvas. Turning panning off returns it to its origin, as a fitted browser does.",
                    makeBrowserViewportSample()
                ),
                story(
                    "BrowserAnnotationOverlay / AnnotationSendBar / KeyEquivalentScopeView",
                    "Place pins and send notes. With focus inside, ⌘R reports the scoped Reload action.",
                    annotationScope
                ),
                story(
                    "BrowserAnnotationSurfaceView",
                    "The annotation plate. Fixed opaque extremes, so it holds its own edge over a page whose colours the theme does not choose.",
                    surfaceCard
                ),
                story(
                    "BrowserAnnotationEditor",
                    "The nonmodal note form. Return saves, Escape cancels, and Save stays disabled while the note is empty.",
                    editor
                ),
                story(
                    "BrowserBaselineOverlay",
                    "An approved picture held over a live page. Drag the handle; click anywhere else and the button underneath answers.",
                    baselineCard
                )
            ]
        )
    }

    private func makeBrowserViewportSample() -> NSView {
        let clip = BrowserViewportClipView()
        clip.allowsPanning = true
        let scroll = ThemedScrollView()
        scroll.contentView = clip
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let canvas = ThemedSurfaceView()
        canvas.translatesAutoresizingMaskIntoConstraints = true
        canvas.frame = NSRect(x: 0, y: 0, width: 600, height: 320)
        canvas.applySurface(fill: Design.Surface.background, radius: .fixed(0))
        let origin = smallLabel(L10n.string("Canvas origin"))
        let edge = smallLabel(L10n.string("Far edge"))
        for label in [origin, edge] {
            label.translatesAutoresizingMaskIntoConstraints = false
            canvas.addSubview(label)
        }
        scroll.documentView = canvas
        let panning = ThemedCheckbox(title: L10n.string("Allow panning"), state: .on) { [weak clip, weak scroll] state in
            guard let clip else { return }
            clip.allowsPanning = state == .on
            scroll?.reflectScrolledClipView(clip)
        }
        let column = NSStackView(views: [panning, scroll])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Design.Spacing.small
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalToConstant: 320),
            scroll.heightAnchor.constraint(equalToConstant: 160),
            origin.leadingAnchor.constraint(equalTo: canvas.leadingAnchor, constant: Design.Spacing.inset),
            origin.bottomAnchor.constraint(equalTo: canvas.bottomAnchor, constant: -Design.Spacing.inset),
            edge.trailingAnchor.constraint(equalTo: canvas.trailingAnchor, constant: -Design.Spacing.inset),
            edge.topAnchor.constraint(equalTo: canvas.topAnchor, constant: Design.Spacing.inset)
        ])
        return column
    }

    @objc private func baselineOverlayPassThroughClicked() {
        showReceipt(L10n.string("The control under BrowserBaselineOverlay took the click."))
    }

    /// A stand-in for the page under an annotation. The plate's contract is that it keeps its own
    /// edge over colours the theme does not choose, so the bands run to both opaque extremes and
    /// through a midtone: a plate that only read well against one of them would look correct over
    /// a third of this card and wrong on a real page.
    private func annotationPageStandIn() -> NSImageView {
        let bands: [NSColor] = [
            Design.Annotation.lightEdge,
            Design.Surface.panel,
            Design.Annotation.darkEdge
        ]
        let view = NSImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.imageScaling = .scaleAxesIndependently
        view.image = NSImage(size: NSSize(width: 460, height: 120), flipped: false) { bounds in
            let height = bounds.height / CGFloat(bands.count)
            for (index, colour) in bands.enumerated() {
                colour.setFill()
                NSRect(
                    x: bounds.minX,
                    y: bounds.minY + CGFloat(index) * height,
                    width: bounds.width,
                    height: height
                ).fill()
            }
            return true
        }
        return view
    }

    /// A stand-in capture: two bands, so a seam dragged across it is visibly a seam.
    private static func baselineOverlaySample() -> NSImage {
        NSImage(size: NSSize(width: 460, height: 120), flipped: false) { bounds in
            Design.Surface.panel.setFill()
            bounds.fill()
            Design.Surface.accent.withAlphaComponent(0.35).setFill()
            bounds.insetBy(dx: 24, dy: 24).fill()
            return true
        }
    }

    private func makeColourSection() -> NSView {
        let editable = ThemeSwatchView(size: 34)
        editable.isEditable = true
        editable.setColor(Design.Surface.accent, name: "Accent")
        editable.onChange = { [weak self] colour in
            self?.showReceipt(L10n.format("ThemeSwatchView chose %@.", colour.hexString))
        }

        let fixed = ThemeSwatchView(size: 34)
        fixed.setColor(Design.Status.positive, name: "Positive")

        themeImageView.imageScaling = .scaleProportionallyUpOrDown
        themeImageView.translatesAutoresizingMaskIntoConstraints = false
        themeImageView.widthAnchor.constraint(equalToConstant: 88).isActive = true
        themeImageView.heightAnchor.constraint(equalToConstant: 56).isActive = true
        updateThemeImage()

        let tokenSwatches = [
            ("Ground", Design.Surface.ground),
            ("Panel", Design.Surface.panel),
            ("Accent", Design.Surface.accent),
            ("Positive", Design.Status.positive),
            ("Warning", Design.Status.warning),
            ("Negative", Design.Status.negative)
        ].map { name, colour -> NSView in
            let swatch = ThemeSwatchView(size: 28)
            swatch.setColor(colour, name: name)
            return labelledInline(name, swatch)
        }

        // Readable, the reported near-collapse, and the exact collision. The third one is the
        // case the component exists for and the one worth checking under a new theme: it must
        // stay a shape, and it must stay empty.
        let colourPairSpecimens = [
            ("Readable", NSColor(srgbRed: 0.87, green: 0.87, blue: 0.87, alpha: 1),
             NSColor(srgbRed: 0.11, green: 0.11, blue: 0.11, alpha: 1)),
            ("1.17:1", NSColor(srgbRed: 0x50 / 255, green: 0x50 / 255, blue: 0x50 / 255, alpha: 1),
             NSColor(srgbRed: 0x46 / 255, green: 0x46 / 255, blue: 0x46 / 255, alpha: 1)),
            ("1.00:1", .white, .white)
        ].map { name, ink, ground -> NSView in
            labelledInline(name, ColorPairSpecimenView(
                ink: ink,
                ground: ground,
                accessibilityLabel: L10n.format(
                    "Text color %@ shown on background color %@",
                    ink.hexString,
                    ground.hexString
                )
            ))
        }

        return section(
            "Colour & theme",
            note: "The first swatch opens the system colour panel; the rest are read-only truth samples.",
            rows: [
                story(
                    "ThemeSwatchView",
                    "Editable and read-only containment of the system colour picker.",
                    row([labelledInline("Editable", editable), labelledInline("Read-only", fixed)])
                ),
                story(
                    "ThemeSwatchImage",
                    "The compact terminal-palette preview used in menus and theme lists.",
                    themeImageView
                ),
                story(
                    "ColorPairSpecimenView",
                    "A reported text/background pair shown touching, for the diagnostic that "
                        + "has to say two colours are the same colour. Nothing is drawn between "
                        + "the halves: the third sample is one white on the same white, and it "
                        + "has to read as one field with its specimen gone.",
                    row(colourPairSpecimens)
                ),
                story(
                    "Semantic roles",
                    "A quick visual checksum of the active palette.",
                    row(tokenSwatches)
                )
            ]
        )
    }

    private func makeInfrastructureSection() -> NSView {
        let backdrop = ComponentGalleryBackdropSample()
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        backdrop.widthAnchor.constraint(equalToConstant: 260).isActive = true
        backdrop.heightAnchor.constraint(equalToConstant: 42).isActive = true

        let surface = NSView()
        surface.translatesAutoresizingMaskIntoConstraints = false
        surface.widthAnchor.constraint(equalToConstant: 260).isActive = true
        surface.heightAnchor.constraint(equalToConstant: 42).isActive = true
        surface.applySurface(
            fill: Design.Surface.elevated,
            radius: .panel,
            border: Design.Surface.border,
            glow: true
        )

        // localization-ignore: These are the literal API type and method being demonstrated.
        let surfaceLabel = NSTextField(labelWithString: "ThemedSurface / applySurface")
        surfaceLabel.applyFont(.control)
        surfaceLabel.textColor = Design.Text.label
        surfaceLabel.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(surfaceLabel)
        NSLayoutConstraint.activate([
            surfaceLabel.centerXAnchor.constraint(equalTo: surface.centerXAnchor),
            surfaceLabel.centerYAnchor.constraint(equalTo: surface.centerYAnchor)
        ])

        return section(
            "Infrastructure",
            note: "Abstract contracts are represented by a concrete live example rather than fake controls.",
            rows: [
                story(
                    "BackdropOverlay & WindowBackdrop",
                    "Ink is measured against the window backdrop, including appearance changes.",
                    backdrop
                ),
                story(
                    "ThemedSurface, ThemeRedraw & recorded layers",
                    "Surface geometry and live colour refresh shared by the components above.",
                    surface
                ),
                story(
                    "Interaction receipt",
                    "The last action taken anywhere in the gallery.",
                    receiptLabel
                )
            ]
        )
    }

    private func makeExtensionSection() -> NSView {
        let panel = ExtensionExperimentFixture.registration.panels[0]
        let rendered: NSView

        do {
            rendered = try ExtensionNodeRenderer.render(panel.root) { [weak self] action in
                self?.showReceipt(
                    L10n.format("Extension action “%@” was invoked.", action)
                )
            }
            rendered.setAccessibilityIdentifier("gallery.extension.panel")
        } catch {
            let failure = NSTextField(wrappingLabelWithString: error.localizedDescription)
            failure.applyFont(.body)
            failure.textColor = Design.Status.negative
            rendered = failure
        }

        extensionLoadButton.title = L10n.string("Load Extension Directory…")
        extensionLoadButton.target = self
        extensionLoadButton.action = #selector(chooseExtensionDirectory)
        extensionLoadButton.setAccessibilityIdentifier("gallery.extension.load")

        extensionProcessStatus.applyFont(.detail())
        extensionProcessStatus.textColor = Design.Text.secondary
        extensionProcessStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        extensionProcessPreview.orientation = .vertical
        extensionProcessPreview.alignment = .leading
        extensionProcessPreview.spacing = Design.Spacing.small
        extensionProcessPreview.setAccessibilityIdentifier("gallery.extension.process-preview")

        let processExperiment = NSStackView(
            views: [extensionLoadButton, extensionProcessStatus, extensionProcessPreview]
        )
        processExperiment.orientation = .vertical
        processExperiment.alignment = .leading
        processExperiment.spacing = Design.Spacing.small
        extensionProcessStatus.widthAnchor.constraint(
            lessThanOrEqualTo: processExperiment.widthAnchor
        ).isActive = true
        extensionProcessPreview.widthAnchor.constraint(
            lessThanOrEqualTo: processExperiment.widthAnchor
        ).isActive = true

        let semanticScene = makeSemanticSceneStory()
        let semanticHierarchy = makeSemanticHierarchySceneStory()
        var rows = [
            story(
                "Native UI",
                "A deliberately custom native subtree may use AppKit chrome inside the narrow "
                    + "host boundary; its colours come from the public semantic plugin palette.",
                makeNativePluginPresentationBoundaryStory()
            ),
            story(
                "Workspace Navigator Pipeline",
                "The persistent search band, bounded realized rows, overflow copy, and empty "
                    + "state. Type a query that misses to transition the populated result in place.",
                WorkspaceNavigatorPipelineGalleryStory.makeView()
            ),
            story(
                "SemanticSceneView",
                "Normalized, interactive marks for treemaps, heatmaps, timelines, scatter plots, and bubbles.",
                semanticScene
            ),
            story(
                "SemanticHierarchySceneView",
                "One rooted branch of the same marks: click a circle to zoom it, the breadcrumb or Escape to come back out.",
                semanticHierarchy
            ),
            story(
                "Workspace navigator",
                "The host-owned search band, virtualized results frame, realized semantic rows, "
                    + "row intents, overflow notice, and zero-result answer used by focused "
                    + "extension sidebars.",
                makeWorkspaceNavigatorPipelineStory()
            ),
            story(
                "ExtensionNode renderer",
                "Text, status, separation, layout, actions, disabled state, and semantic roles.",
                rendered
            ),
            story(
                "Live out-of-process extension",
                "Inspect a manifest, supervise its process, validate every JSONL value, route actions, and render returned panel state.",
                processExperiment
            )
        ]
        rows.append(contentsOf: ComponentCustomizationGalleryFixture.stories().map {
            story($0.title, $0.detail, $0.view)
        })

        return section(
            "Extension rendering",
            note: "Semantic values cross the extension boundary; the same themed controls render them.",
            rows: rows
        )
    }

    private func makeNativePluginPresentationBoundaryStory() -> NSView {
        let title = NSTextField(labelWithString: L10n.string("Native UI"))
        title.applyFont(.control)
        title.textColor = Design.Text.label

        let field = ThemedSearchField()
        field.placeholderString = L10n.string("Search")
        field.setAccessibilityLabel(L10n.string("Search"))

        let content = NSStackView(views: [title, field])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = Design.Spacing.small
        content.edgeInsets = NSEdgeInsets(
            top: Design.Spacing.small,
            left: Design.Spacing.small,
            bottom: Design.Spacing.small,
            right: Design.Spacing.small
        )
        field.widthAnchor.constraint(equalToConstant: 260).isActive = true

        let boundary = NativePluginPresentationBoundaryView()
        boundary.install(content)
        NSLayoutConstraint.activate([
            boundary.widthAnchor.constraint(equalToConstant: 300),
            boundary.heightAnchor.constraint(equalToConstant: 76),
        ])
        return boundary
    }

    private func makeWorkspaceNavigatorPipelineStory() -> NSView {
        func row(
            _ node: WorkspaceNavigatorRealizedTemplateNode
        ) -> WorkspaceNavigatorPipelineTemplateView {
            let view = WorkspaceNavigatorPipelineTemplateView(
                node: node,
                imageResolver: { _ in nil },
                onIntent: { [weak self] intent in
                    self?.showReceipt(intent.presentationName)
                }
            )
            view.setIntentControlsPresented(true)
            view.heightAnchor.constraint(equalToConstant: 34).isActive = true
            return view
        }

        let activeRows = [
            row(.text(L10n.string("Review"), role: .compactDetail)),
            row(.stack(axis: .horizontal, spacing: .small, children: [
                .text(L10n.string("Review before publishing"), role: .compactBody),
                .flexibleSpacer,
                .status(L10n.string("Waiting for you"), role: .warning),
                .intent(.pin),
            ])),
            row(.stack(axis: .horizontal, spacing: .small, children: [
                .text(L10n.string("Working conversations"), role: .body),
                .flexibleSpacer,
                .activityIndicator(accessibilityLabel: L10n.string("Working")),
                .intent(.archive),
            ])),
        ]
        let activeRowsStack = NSStackView(views: activeRows)
        activeRowsStack.orientation = .vertical
        activeRowsStack.alignment = .leading
        activeRowsStack.spacing = Design.Spacing.hairline
        for activeRow in activeRows {
            activeRow.widthAnchor.constraint(equalTo: activeRowsStack.widthAnchor).isActive = true
        }
        let activeContent = NSView()
        activeRowsStack.translatesAutoresizingMaskIntoConstraints = false
        activeContent.addSubview(activeRowsStack)
        NSLayoutConstraint.activate([
            activeRowsStack.topAnchor.constraint(
                equalTo: activeContent.topAnchor,
                constant: Design.Spacing.small
            ),
            activeRowsStack.leadingAnchor.constraint(
                equalTo: activeContent.leadingAnchor,
                constant: Design.Spacing.medium
            ),
            activeRowsStack.trailingAnchor.constraint(
                equalTo: activeContent.trailingAnchor,
                constant: -Design.Spacing.medium
            ),
            activeRowsStack.bottomAnchor.constraint(
                lessThanOrEqualTo: activeContent.bottomAnchor,
                constant: -Design.Spacing.small
            ),
        ])

        let activeSearch = WorkspaceNavigatorPipelineSearchBandView()
        activeSearch.configure(
            placeholder: L10n.string("Search conversations"),
            accessibilityLabel: L10n.string("Search conversations"),
            // localization-ignore: fixed gallery query entered as fixture data.
            query: "review"
        )
        activeSearch.setPresented(true)
        let activeResults = WorkspaceNavigatorPipelineResultsView(
            content: activeContent,
            overflowText: L10n.format("%lld more sessions are not shown.", 2)
        )

        let emptySearch = WorkspaceNavigatorPipelineSearchBandView()
        emptySearch.configure(
            placeholder: L10n.string("Search conversations"),
            accessibilityLabel: L10n.string("Search conversations"),
            // localization-ignore: fixed gallery query entered as fixture data.
            query: "quiet"
        )
        emptySearch.setPresented(true)
        let emptyResults = WorkspaceNavigatorPipelineResultsView(
            content: NSView(),
            overflowText: nil
        )
        emptyResults.setEmptyState(
            title: L10n.string("No sessions match this navigator."),
            detail: L10n.string("Clear Search")
        )

        func panel(
            search: WorkspaceNavigatorPipelineSearchBandView,
            results: WorkspaceNavigatorPipelineResultsView
        ) -> NSView {
            let separator = SeparatorView()
            let panel = NSStackView(views: [search, separator, results])
            panel.orientation = .vertical
            panel.alignment = .leading
            panel.spacing = 0
            panel.applySurface(
                fill: Design.Surface.ground,
                radius: .control,
                border: Design.Surface.border
            )
            for child in [search, separator, results] {
                child.widthAnchor.constraint(equalTo: panel.widthAnchor).isActive = true
            }
            NSLayoutConstraint.activate([
                panel.widthAnchor.constraint(equalToConstant: 360),
                results.heightAnchor.constraint(equalToConstant: 150),
            ])
            return panel
        }

        let comparison = NSStackView(views: [
            panel(search: activeSearch, results: activeResults),
            panel(search: emptySearch, results: emptyResults),
        ])
        comparison.orientation = .horizontal
        comparison.alignment = .top
        comparison.spacing = Design.Spacing.large
        return comparison
    }

    private func makeSemanticSceneStory() -> NSView {
        let activate: (String) -> Void = { [weak self] itemID in
            self?.showReceipt(
                L10n.format("Extension action “%@” was invoked.", itemID)
            )
        }
        let scene = SemanticSceneView(
            accessibilityLabel: L10n.string("Installed-size map for iOS 26.5"),
            items: [
                .init(
                    id: "system-library",
                    normalizedFrame: NSRect(x: 0, y: 0, width: 0.62, height: 1),
                    shape: .roundedRectangle,
                    color: .category(0),
                    label: L10n.string("System Library"),
                    detail: L10n.string("4.82 GB · +114 MB"),
                    accessibilityLabel: L10n.string("System Library"),
                    accessibilityValue: L10n.string("4.82 GB · +114 MB"),
                    isEnabled: true,
                    isSelected: true,
                    onActivate: { activate("system-library") }
                ),
                .init(
                    id: "dyld-cache",
                    normalizedFrame: NSRect(x: 0.62, y: 0, width: 0.38, height: 0.58),
                    shape: .roundedRectangle,
                    color: .category(1),
                    label: L10n.string("dyld cache"),
                    detail: L10n.string("2.31 GB · +92 MB"),
                    accessibilityLabel: L10n.string("dyld cache"),
                    accessibilityValue: L10n.string("2.31 GB · +92 MB"),
                    isEnabled: true,
                    isSelected: false,
                    onActivate: { activate("dyld-cache") }
                ),
                .init(
                    id: "frameworks",
                    normalizedFrame: NSRect(x: 0.62, y: 0.58, width: 0.38, height: 0.42),
                    shape: .roundedRectangle,
                    color: .category(2),
                    label: L10n.string("Frameworks"),
                    detail: L10n.string("1.18 GB"),
                    accessibilityLabel: L10n.string("Frameworks"),
                    accessibilityValue: L10n.string("1.18 GB"),
                    isEnabled: true,
                    isSelected: false,
                    onActivate: { activate("frameworks") }
                )
            ]
        )
        NSLayoutConstraint.activate([
            scene.widthAnchor.constraint(equalToConstant: 420),
            scene.heightAnchor.constraint(equalToConstant: 210)
        ])
        return scene
    }

    /// The hierarchy half: a real circle packing, because that is the geometry the component's
    /// contract is written about — every circle inside its parent's and clear of its siblings'.
    /// Two levels deep, so zooming a branch has somewhere to go and the breadcrumb has something
    /// to say.
    private func makeSemanticHierarchySceneStory() -> NSView {
        let activate: (String) -> Void = { [weak self] itemID in
            self?.showReceipt(
                L10n.format("Extension action “%@” was invoked.", itemID)
            )
        }
        func packed(
            _ id: String,
            parent: String?,
            _ frame: NSRect,
            _ color: SemanticSceneView.Item.Color,
            _ label: String,
            _ detail: String,
            actionable: Bool
        ) -> SemanticSceneView.Item {
            SemanticSceneView.Item(
                id: id,
                parentID: parent,
                normalizedFrame: frame,
                shape: .ellipse,
                color: color,
                label: label,
                detail: detail,
                accessibilityLabel: label,
                accessibilityValue: detail,
                isEnabled: true,
                isSelected: false,
                onActivate: actionable ? { activate(id) } : nil
            )
        }
        let hierarchy = SemanticHierarchySceneView(
            accessibilityLabel: L10n.string("Checkout size by folder"),
            rootID: "checkout",
            preferredAspectRatio: 1,
            items: [
                packed(
                    "checkout",
                    parent: nil,
                    NSRect(x: 0, y: 0, width: 1, height: 1),
                    .category(3),
                    L10n.string("Checkout"),
                    L10n.string("57.0 GiB"),
                    actionable: false
                ),
                packed(
                    "build",
                    parent: "checkout",
                    NSRect(x: 0.18, y: 0.34, width: 0.32, height: 0.32),
                    .category(0),
                    L10n.string("Build"),
                    L10n.string("32.4 GiB"),
                    actionable: false
                ),
                packed(
                    "products",
                    parent: "build",
                    NSRect(x: 0.23, y: 0.39, width: 0.14, height: 0.14),
                    .category(1),
                    L10n.string("Products"),
                    L10n.string("11.7 GiB"),
                    actionable: true
                ),
                packed(
                    "index",
                    parent: "build",
                    NSRect(x: 0.34, y: 0.50, width: 0.10, height: 0.10),
                    .category(4),
                    L10n.string("Index"),
                    L10n.string("6.1 GiB"),
                    actionable: true
                ),
                packed(
                    "sources",
                    parent: "checkout",
                    NSRect(x: 0.54, y: 0.28, width: 0.28, height: 0.28),
                    .category(1),
                    L10n.string("Sources"),
                    L10n.string("14.2 GiB"),
                    actionable: true
                ),
                packed(
                    "documents",
                    parent: "checkout",
                    NSRect(x: 0.40, y: 0.64, width: 0.24, height: 0.24),
                    .category(5),
                    L10n.string("Documents"),
                    L10n.string("9.8 GiB"),
                    actionable: true
                )
            ]
        )
        NSLayoutConstraint.activate([
            hierarchy.widthAnchor.constraint(equalToConstant: 320)
        ])
        return hierarchy
    }

    // MARK: Actions

    /// By id rather than by position: the picker carries section heads, so its row indices stop
    /// matching the catalogue's the moment a head sits above the row that was clicked.
    @objc private func themeChanged() {
        guard let raw = themePopUp.selectedItem?.representedValue as? String,
              let theme = AppThemeLibrary.theme(withID: AppThemeID(raw)) else { return }
        setTheme(theme)
        showReceipt(L10n.format("Applied the %@ theme app-wide.", theme.name))
    }

    /// Applies a gallery theme and keeps the selector honest.
    ///
    /// The public interaction reaches this through `themeChanged`; the render harness uses the
    /// same path so every captured fixture names and displays the theme it actually renders.
    func setTheme(_ theme: AppTheme) {
        if let index = themePopUp.indexOfItem(
            where: { $0.representedValue as? String == theme.id.rawValue }
        ) {
            themePopUp.selectItem(at: index)
        }
        AppThemeLibrary.apply(theme)
        updateThemeImage()
    }

    @objc private func appearanceChanged() {
        setAppearance(appearanceToggle.state == .on ? .dark : .light)
        showReceipt(
            L10n.format("Gallery appearance is %@.", appearanceMode.localizedName)
        )
    }

    func setAppearance(_ mode: AppearanceMode) {
        appearanceMode = mode
        appearanceToggle.state = mode == .dark ? .on : .off
        view.appearance = mode.appearance
        AppThemeRefresh.repaint(view)
    }

    @objc private func buttonPressed(_ sender: Any?) {
        clickCount += 1
        let button = sender as? ThemedButton
        let name = button?.accessibilityTitle() ?? L10n.string("Button")
        showReceipt(L10n.format("%@ pressed · %lld total.", name, Int64(clickCount)))
    }

    @objc private func cycleActivityBeam() {
        activityBeamDemoCursor = (activityBeamDemoCursor + 1) % 3
        let workload: AgentWorkload
        let sentence: String
        switch activityBeamDemoCursor {
        case 0:
            workload = .none
            sentence = L10n.string("Activity beam is idle.")
        case 1:
            workload = AgentWorkload(workingCount: 1, anyAtTopEffort: false)
            sentence = L10n.string("Activity beam shows one working agent.")
        default:
            workload = AgentWorkload(workingCount: 3, anyAtTopEffort: true)
            sentence = L10n.string("Activity beam shows three agents, including top effort.")
        }
        galleryActivityBeam.update(workload: workload)
        showReceipt(sentence)
    }

    @objc private func showGalleryAlert(_ sender: ThemedButton) {
        let alert = makeGalleryAlert()
        if let window = view.window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    private func makeGalleryAlert() -> ThemedAlert {
        let alert = ThemedAlert()
        alert.messageText = L10n.string("Presentation chrome")
        alert.informativeText = L10n.string(
            "This alert follows the app theme and always gives Escape back to its source."
        )
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.string("Continue"))
        alert.addButton(withTitle: L10n.string("Cancel"))
        return alert
    }

    @objc private func showGalleryPopover(_ sender: ThemedButton) {
        if galleryPopover?.isShown == true {
            galleryPopover?.close()
            return
        }

        let stack = makeGalleryPopoverContent()
        stack.frame = NSRect(x: 0, y: 0, width: 292, height: 126)

        let controller = NSViewController()
        controller.view = stack
        controller.preferredContentSize = stack.frame.size

        let popover = ThemedPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.onClose = { [weak self, weak popover] in
            guard self?.galleryPopover === popover else { return }
            self?.galleryPopover = nil
        }
        galleryPopover = popover
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
    }

    private func makeGalleryPopoverContent() -> NSView {
        let title = NSTextField(labelWithString: L10n.string("Popover"))
        title.applyFont(.heading)
        title.textColor = Design.Text.label
        let message = NSTextField(
            wrappingLabelWithString: L10n.string(
                "This anchored surface flips at screen edges and follows live theme changes."
            )
        )
        message.applyFont(.body)
        message.textColor = Design.Text.secondary
        message.preferredMaxLayoutWidth = 260
        let close = button("Close", action: #selector(closeGalleryPopover(_:)))

        let stack = NSStackView(views: [title, message, close])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.Spacing.medium
        stack.edgeInsets = NSEdgeInsets(
            top: Design.Spacing.inset,
            left: Design.Spacing.inset,
            bottom: Design.Spacing.inset,
            right: Design.Spacing.inset
        )
        stack.frame = NSRect(x: 0, y: 0, width: 292, height: 126)
        return stack
    }

    @objc private func closeGalleryPopover(_ sender: ThemedButton) {
        galleryPopover?.close()
    }

    @objc private func showGalleryCompletions(_ sender: ThemedButton) {
        if galleryCompletionPresenter.isVisible {
            galleryCompletionPresenter.dismiss()
            return
        }
        galleryCompletionPresenter.present(
            items: galleryCompletionRows(),
            selectedIndex: 0,
            from: sender,
            onChoose: { [weak self] _ in self?.galleryCompletionPresenter.dismiss() },
            onDismiss: {}
        )
    }

    /// The fixture is written as capabilities, because that is what the composer feeds the
    /// panel; the story and its launcher both preview the rows those capabilities become.
    private func galleryCompletionRows() -> [PromptCompletionItem] {
        galleryCompletionItems().map(PromptCompletionItem.init(capability:))
    }

    private func galleryCompletionItems() -> [ComposerCapability] {
        [
            ComposerCapability(
                id: "gallery.command:compact",
                name: "compact",
                description: L10n.string("Compact the conversation context"),
                kind: .command,
                trigger: .slash,
                presentation: .command
            ),
            ComposerCapability(
                id: "gallery.skill:release",
                name: "release",
                displayName: L10n.string("Release"),
                description: L10n.string("Browse skills available in this conversation"),
                argumentHint: "[version]",
                kind: .skill,
                trigger: .dollar,
                presentation: .turn
            )
        ]
    }

    @objc private func showGalleryCommandPalette(_ sender: ThemedButton) {
        guard galleryCommandPalette == nil, let window = view.window else { return }
        let commands = [
            HostCommandDescriptor(
                id: "gallery.command.available",
                title: L10n.string("Activity"),
                detail: L10n.string("Searches every currently available app and extension command."),
                group: "View",
                shortcut: "⌘P",
                origin: .builtIn,
                scope: .session,
                risk: .ordinary,
                availability: .available
            ),
            HostCommandDescriptor(
                id: "gallery.command.unavailable",
                title: L10n.string("Git Review"),
                detail: nil,
                group: "View",
                shortcut: "⇧⌘R",
                origin: .extensionCommand(
                    identifier: "codes.threading.gallery",
                    name: L10n.string("Extensions"),
                    localID: "review"
                ),
                scope: .session,
                risk: .ordinary,
                availability: .unavailable(reason: L10n.string("Select a session first."))
            )
        ]
        let controller = CommandPaletteViewController(
            catalog: { commands },
            invoke: { [weak self] id in
                self?.showReceipt(L10n.format("%@ pressed · %lld total.", id, Int64(1)))
                return .invoked(commandID: id)
            }
        )
        galleryCommandPalette = controller
        controller.onDismiss = { [weak self, weak controller] in
            guard self?.galleryCommandPalette === controller else { return }
            self?.galleryCommandPalette = nil
        }
        controller.present(in: window)
    }

    @objc private func chooseExtensionDirectory() {
        let panel = NSOpenPanel()
        panel.title = L10n.string("Load Threading Extension")
        panel.message = L10n.string(
            "Choose a directory containing threading-extension.json."
        )
        panel.prompt = L10n.string("Load Extension")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let directory = panel.url else { return }

        extensionLoadGeneration += 1
        let loadGeneration = extensionLoadGeneration
        extensionProcessSession?.terminate()
        extensionProcessSession = nil
        extensionLoadButton.isEnabled = false
        extensionProcessStatus.textColor = Design.Text.secondary
        extensionProcessStatus.stringValue = L10n.format(
            "Inspecting and starting %@…",
            directory.lastPathComponent
        )
        replaceExtensionProcessPreview(with: nil)

        DispatchQueue.global(qos: .userInitiated).async { [directory, weak self] in
            let result: Result<
                (ExtensionManifest, ExtensionProcessSession.Started),
                Error
            >
            do {
                let bundle = try ExtensionBundleInspector.inspect(at: directory)
                let started = try ExtensionProcessSession.start(bundle: bundle)
                result = .success((bundle.manifest, started))
            } catch {
                result = .failure(error)
            }

            DispatchQueue.main.async { [weak self] in
                self?.presentStartedExtension(result, generation: loadGeneration)
            }
        }
    }

    private func presentStartedExtension(
        _ result: Result<
            (ExtensionManifest, ExtensionProcessSession.Started),
            Error
        >,
        generation: Int
    ) {
        guard generation == extensionLoadGeneration else {
            if case .success((_, let started)) = result {
                started.session.terminate()
            }
            return
        }

        extensionLoadButton.isEnabled = true

        switch result {
        case .failure(let error):
            extensionProcessStatus.stringValue = error.localizedDescription
            extensionProcessStatus.textColor = Design.Status.negative
            showReceipt(L10n.string("Extension failed to start."))

        case .success(let (manifest, started)):
            extensionProcessSession = started.session
            extensionProcessStatus.textColor = Design.Status.positive
            extensionProcessStatus.stringValue = L10n.format(
                "%@ is running · %lld commands, %lld panels.",
                manifest.name,
                Int64(started.registration.commands.count),
                Int64(started.registration.panels.count)
            )

            guard let panel = started.registration.panels.first else {
                let empty = NSTextField(
                    labelWithString: L10n.string(
                        "The extension registered no panels."
                    )
                )
                empty.applyFont(.detail())
                empty.textColor = Design.Text.tertiary
                replaceExtensionProcessPreview(with: empty)
                showReceipt(L10n.format("Loaded extension “%@”.", manifest.name))
                return
            }

            if renderExtensionPanel(
                panel,
                manifest: manifest,
                session: started.session
            ) {
                showReceipt(
                    L10n.format(
                        "Loaded extension “%@” and rendered “%@”.",
                        manifest.name,
                        panel.title
                    )
                )
            }
        }
    }

    @discardableResult
    private func renderExtensionPanel(
        _ panel: ExtensionPanel,
        manifest: ExtensionManifest,
        session: ExtensionProcessSession
    ) -> Bool {
        do {
            let rendered = try ExtensionNodeRenderer.render(panel.root) { [weak self, weak session] action in
                guard let self, let session,
                      self.extensionProcessSession === session else { return }
                self.extensionProcessStatus.textColor = Design.Text.secondary
                self.extensionProcessStatus.stringValue = L10n.format(
                    "Running “%@”…",
                    action
                )
                session.invoke(panelID: panel.id, actionID: action) { [weak self, weak session] result in
                    guard let self, let session,
                          self.extensionProcessSession === session else { return }
                    self.presentExtensionAction(
                        result,
                        manifest: manifest,
                        session: session
                    )
                }
            }
            rendered.setAccessibilityIdentifier("gallery.extension.live-panel")
            replaceExtensionProcessPreview(with: rendered)
            return true
        } catch {
            extensionProcessStatus.textColor = Design.Status.negative
            extensionProcessStatus.stringValue = error.localizedDescription
            replaceExtensionProcessPreview(with: nil)
            showReceipt(L10n.string("Extension panel rendering failed."))
            return false
        }
    }

    private func presentExtensionAction(
        _ result: Result<ExtensionActionResponse, Error>,
        manifest: ExtensionManifest,
        session: ExtensionProcessSession
    ) {
        switch result {
        case .failure(let error):
            extensionProcessStatus.textColor = Design.Status.negative
            extensionProcessStatus.stringValue = error.localizedDescription
            showReceipt(L10n.string("Extension action failed."))

        case .success(let response):
            if let error = response.error {
                extensionProcessStatus.textColor = Design.Status.negative
                extensionProcessStatus.stringValue = error
                showReceipt(L10n.string("Extension declined the action."))
                return
            }

            if let panel = response.panel {
                guard renderExtensionPanel(panel, manifest: manifest, session: session) else {
                    return
                }
            }

            let message = response.message ?? L10n.string("Extension action completed.")
            extensionProcessStatus.textColor = Design.Status.positive
            extensionProcessStatus.stringValue = message
            showReceipt(message)
        }
    }

    private func replaceExtensionProcessPreview(with view: NSView?) {
        for arranged in extensionProcessPreview.arrangedSubviews {
            extensionProcessPreview.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }
        if let view {
            extensionProcessPreview.addArrangedSubview(view)
        }
    }

    @objc private func sampleToggleChanged(_ sender: ThemedToggle) {
        let state = sender.state == .on ? L10n.string("on") : L10n.string("off")
        showReceipt(L10n.format("ThemedToggle is %@.", state))
    }

    @objc private func samplePopUpChanged(_ sender: ThemedPopUp) {
        showReceipt(
            L10n.format(
                "ThemedPopUp selected “%@”.",
                sender.selectedItem?.title ?? L10n.string("Nothing")
            )
        )
    }

    @objc private func textCommitted(_ sender: ThemedTextField) {
        showReceipt(L10n.format("ThemedTextField committed “%@”.", sender.stringValue))
    }

    @objc private func searchCommitted(_ sender: ThemedSearchField) {
        showReceipt(L10n.format("ThemedSearchField searched for “%@”.", sender.stringValue))
    }

    /// Re-marks the highlight story's three lines against whatever is in its field.
    ///
    /// Three roles rather than three copies of one: prose, its quieter second line, and an
    /// identifier in code — the three the app actually highlights, each of which resolves its
    /// own emphasis. The third is deliberately a real session id, because the interesting case
    /// is a query *longer* than the line it is being matched against.
    private func markSampleLines() {
        let query = matchQueryField.stringValue
        for (label, line) in zip(matchSamples, Self.matchSampleLines) {
            label.show(line, matching: query)
        }
        for (row, sample) in zip(resultRowSamples, Self.resultRowSampleData) {
            row.show(title: sample.title, path: sample.path, matching: query)
        }
    }

    private static var matchSampleLines: [String] {
        [
            L10n.string("Notifications · Mute · Sound"),
            L10n.string("Play a sound when a session needs attention"),
            "9f3c1a20-77b4-4e6d-9c02-5a1e8b3d40ff"
        ]
    }

    private static var resultRowSampleData: [(title: String, path: String?)] {
        [
            (L10n.string("Alert sound"), L10n.string("Notifications")),
            (L10n.string("Silence every sound"), nil)
        ]
    }

    /// Replays the reveal wash over the sample row — the whole presence transition, exactly
    /// as `SettingsRowReveal` stands it on a real settings row.
    @objc private func replayReveal() {
        guard let target = revealSampleRow else { return }
        let wash = RevealHighlightView(frame: target.bounds)
        wash.autoresizingMask = [.width, .height]
        target.addSubview(wash, positioned: .above, relativeTo: nil)
        wash.flash { [weak wash] in
            wash?.removeFromSuperview()
        }
    }

    private func configureActivityMap() {
        activityMapView.setFiles(Self.activityDemoUniverse())
        // The map sorts its universe; cycling in *its* order keeps each press touching a
        // contiguous directory run, which is the pattern the strip exists to show.
        activityDemoFiles = activityMapView.map.entries.map(\.path)
        activityMapView.setAccessibilityLabel(
            L10n.string("File activity map sample")
        )
        activityMapView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            activityMapView.widthAnchor.constraint(equalToConstant: 300),
            activityMapView.heightAnchor.constraint(equalToConstant: 160)
        ])
    }

    /// A compact repo-shaped universe, so the story shows directory runs without reading
    /// anything off disk.
    private static func activityDemoUniverse() -> [String] {
        var files = ["CLAUDE.md", "README.md", "USER_GUIDE.md"]
        let directories = [
            ("App", 4), ("Core/Agent", 24), ("Core/Session", 16), ("Core/MCP", 12),
            ("Models", 10), ("UI/Design", 28), ("UI/Views", 22), ("UI/Windows", 8),
            ("Tests", 30)
        ]
        for (directory, count) in directories {
            for index in 1...count {
                files.append("\(directory)/File\(String(format: "%02d", index)).swift")
            }
        }
        return files
    }

    @objc private func demoAgentReads() {
        showReceipt(
            L10n.format("FileActivityMapView read %@.", touchDemoFiles(count: 12, tool: .read))
        )
    }

    @objc private func demoAgentEdits() {
        showReceipt(
            L10n.format("FileActivityMapView edited %@.", touchDemoFiles(count: 5, tool: .edit))
        )
    }

    /// Touches a contiguous run from the demo cursor through the real classifier, and
    /// answers with the neighbourhood it landed in for the receipt.
    private func touchDemoFiles(count: Int, tool: ToolIdentity) -> String {
        guard !activityDemoFiles.isEmpty else { return L10n.string("nothing") }

        var lastPath = ""
        for _ in 0..<count {
            lastPath = activityDemoFiles[activityDemoCursor % activityDemoFiles.count]
            activityDemoCursor += 1
            activityMapView.recordTouches(tool: tool, input: ["file_path": lastPath])
        }
        let directory = lastPath.split(separator: "/").dropLast().joined(separator: "/")
        return L10n.format(
            "%lld files around %@",
            Int64(count),
            directory.isEmpty ? L10n.string("the repo root") : directory
        )
    }

    @objc private func toggleSpinner(_ sender: ThemedButton) {
        spinner.isAnimating.toggle()
        sender.title = spinner.isAnimating
            ? L10n.string("Stop spinner")
            : L10n.string("Start spinner")
        let state = spinner.isAnimating ? L10n.string("started") : L10n.string("stopped")
        showReceipt(L10n.format("ThemedSpinner %@.", state))
    }

    @objc private func toggleWorkingOrb(_ sender: ThemedButton) {
        let shouldHide = !(workingOrbs.first?.isHidden ?? false)
        workingOrbs.forEach { $0.isHidden = shouldHide }
        sender.title = shouldHide ? L10n.string("Show orbs") : L10n.string("Hide orbs")
        let state = shouldHide
            ? L10n.string("hidden and idling")
            : L10n.string("visible and animating")
        showReceipt(L10n.format("WorkingOrbView variants %@.", state))
    }

    @objc private func previewTitleMorph() {
        let samples = [
            L10n.string("Rename this conversation"),
            L10n.string("Polish the release notes"),
            L10n.string("Trace the session lifecycle")
        ]
        morphDemoCursor = (morphDemoCursor + 1) % samples.count
        morphingTitle.setStringValue(samples[morphDemoCursor], animated: true)
        showReceipt(
            L10n.format(
                "MorphingTitleLabel previewed %@.",
                AppSettings.shared.chatNameMorphStyle.displayName
            )
        )
    }

    @objc private func previewBlockMorph() {
        morphingBlockShowsBrief.toggle()
        // A fresh greeting each time it comes back, which is what the composer does too — so the
        // one-line end of the transition is a different line each pass rather than a rehearsal.
        morphingBlock.setStringValue(
            morphingBlockShowsBrief ? ComposerDefaults.managerGreeting : ComposerGreeting.message(),
            animated: true
        )
        showReceipt(
            L10n.format(
                "MorphingMultilineTitleLabel previewed %@.",
                AppSettings.shared.chatNameMorphStyle.displayName
            )
        )
    }

    @objc private func decreaseProgress() {
        setProgress(progress - 0.1)
    }

    @objc private func increaseProgress() {
        setProgress(progress + 0.1)
    }

    private func setProgress(_ value: Double) {
        progress = min(max(value, 0), 1)
        progressBar.progress = progress
        // localization-ignore: A locale-neutral integer percentage with no language.
        progressLabel.stringValue = "\(Int((progress * 100).rounded()))%"
        showReceipt(L10n.format("ThemedProgressBar is %@.", progressLabel.stringValue))
    }

    private func showReceipt(_ text: String) {
        receiptLabel.stringValue = text
        receiptLabel.toolTip = text
    }

    private func updateThemeImage() {
        themeImageView.image = ThemeSwatchImage.listSwatch(
            for: AppThemePalette.current.terminalPalette
        )
    }

    // MARK: Building blocks

    /// The chrome a takeover theme draws in place of the window frame, previewed through the
    /// components' fixture seam — the styles here are stated, never taken from the active
    /// theme, so the story reads the same whatever the gallery is wearing.
    private func makeWindowChromeSection() -> NSView {
        func style(
            _ glyphs: WindowChromeStyle.TitleBar.ButtonGlyphStyle
        ) -> WindowChromeAppearance.Resolved {
            WindowChromeAppearance.resolved(from: WindowChromeStyle(
                titleBar: .init(
                    activeGradient: .init(stops: [
                        .init(color: NSColor(hex: "#000080")!, position: 0),
                        .init(color: NSColor(hex: "#1084D0")!, position: 1)
                    ], angleDegrees: 90),
                    ink: .white,
                    buttonGlyphStyle: glyphs
                ),
                frame: .init(width: 4)
            ))
        }

        let squares = style(.squares)
        let band = WindowTitleBandView()
        band.fixtureStyle = squares
        band.setTitle(AppInfo.name)
        NSLayoutConstraint.activate([
            band.widthAnchor.constraint(equalToConstant: 420),
            band.heightAnchor.constraint(equalToConstant: squares.bandHeight)
        ])

        // Every stock takeover theme's real band, driven by the model's own list rather
        // than restated by hand — this section had already drifted once (Aqua and Tiger
        // were absent) while it named each theme itself. A new takeover theme appears
        // here by existing.
        let takeoverBands: [NSView] = AppThemeStyles.takeovers.map { theme in
            let chrome = theme.variant(.light)?.chrome
                ?? theme.variants.values.compactMap(\.chrome).first
            precondition(chrome != nil, "a takeover theme must state window chrome")
            let resolved = WindowChromeAppearance.resolved(from: chrome!)
            let themeBand = WindowTitleBandView()
            themeBand.fixtureStyle = resolved
            themeBand.setTitle(Self.chromeStoryTitle(for: theme))
            // A theme that seats the window's commands in its caption has no second row, so a
            // band previewed without them is not that theme's caption — it is the empty half
            // of one. Same reasoning as the list itself: the story follows what the model says.
            if resolved.commands == .inTitleBar {
                themeBand.setLeadingControls(Self.chromeStoryCommands())
            }
            NSLayoutConstraint.activate([
                themeBand.widthAnchor.constraint(equalToConstant: 420),
                themeBand.heightAnchor.constraint(equalToConstant: resolved.bandHeight)
            ])
            return themeBand
        }

        let plain = style(.plain)
        let plainButtons = NSStackView(views: [
            WindowChromeButton.Role.minimize, .zoom, .close
        ].map { role in
            let button = WindowChromeButton(role: role)
            button.fixtureStyle = plain
            return button
        })
        plainButtons.orientation = .horizontal
        plainButtons.spacing = Design.Spacing.hairline
        let backplate = NSView()
        backplate.translatesAutoresizingMaskIntoConstraints = false
        backplate.applyLayerBackground(NSColor(hex: "#000080")!)
        backplate.addSubview(plainButtons)
        plainButtons.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            plainButtons.centerXAnchor.constraint(equalTo: backplate.centerXAnchor),
            plainButtons.centerYAnchor.constraint(equalTo: backplate.centerYAnchor),
            backplate.widthAnchor.constraint(
                equalTo: plainButtons.widthAnchor,
                constant: Design.Spacing.large
            ),
            backplate.heightAnchor.constraint(equalToConstant: squares.bandHeight)
        ])

        let frame = WindowChromeFrameView()
        frame.fixtureStyle = squares
        frame.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            frame.widthAnchor.constraint(equalToConstant: 220),
            frame.heightAnchor.constraint(equalToConstant: 96)
        ])

        let bandRow = NSStackView(
            views: [band] + takeoverBands + [backplate]
        )
        bandRow.orientation = .vertical
        bandRow.alignment = .leading
        bandRow.spacing = Design.Spacing.small

        let commandBand = WindowCommandBandView()
        commandBand.setLeadingControls([
            ThemedIconButton(
                symbolName: "sidebar.leading",
                accessibility: L10n.string("Show or hide sidebar"),
                inkSource: .chrome
            ),
            ThemedIconButton(
                symbolName: "chevron.left",
                accessibility: L10n.string("Go back"),
                inkSource: .chrome
            )
        ])
        NSLayoutConstraint.activate([
            commandBand.widthAnchor.constraint(equalToConstant: 420),
            commandBand.heightAnchor.constraint(equalToConstant: WindowCommandBandView.bandHeight)
        ])

        return section(
            "Window chrome",
            note: "A takeover theme's frame, drawn by the app. The band drags this very window, and its buttons really close, minimize, and zoom it.",
            rows: [
                story(
                    "WindowTitleBandView & WindowChromeButton",
                    "The title band with square-plate buttons, and the bare-glyph style on its own ground.",
                    bandRow
                ),
                story(
                    "WindowCommandBandView",
                    "Application navigation stays on its own chrome row below the title band.",
                    commandBand
                ),
                story(
                    "WindowChromeFrameView",
                    "The border drawn around a takeover window's edges, seated by the theme's border role.",
                    frame
                )
            ]
        )
    }

    /// The window's own commands as a merged caption carries them — the same three the takeover
    /// hands its band, built here so the story shows the real row rather than a mock of it.
    private static func chromeStoryCommands() -> [NSView] {
        [
            ("sidebar.leading", L10n.string("Show or hide sidebar")),
            ("chevron.left", L10n.string("Go back")),
            ("chevron.right", L10n.string("Go forward"))
        ].map { symbol, accessibility in
            ThemedIconButton(
                symbolName: symbol,
                accessibility: accessibility,
                inkSource: .chrome
            )
        }
    }

    /// Demo titles are presentation, not vocabulary. Workbench titled its windows with disk
    /// gauges, and generalising the band list must not flatten that into the app's name —
    /// the gallery should stay as characterful as the systems it reproduces.
    private static func chromeStoryTitle(for theme: AppTheme) -> String {
        theme.id == AppThemeStyles.amiga.id
            ? "hd02  50% full, 2,047M free, 2,048M in use"
            : AppInfo.name
    }

    private func section(_ title: String, note: String, rows: [NSView]) -> NSView {
        let heading = NSTextField(labelWithString: L10n.string(title))
        heading.applyFont(.heading)
        heading.textColor = Design.Text.label

        let explanation = NSTextField(
            wrappingLabelWithString: L10n.string(note)
        )
        explanation.applyFont(.subheading)
        explanation.textColor = Design.Text.secondary

        let cards = NSStackView(views: rows)
        cards.orientation = .vertical
        cards.alignment = .leading
        cards.spacing = Design.Spacing.medium

        let result = NSStackView(views: [heading, explanation, cards])
        result.orientation = .vertical
        result.alignment = .leading
        result.spacing = Design.Spacing.small
        cards.widthAnchor.constraint(equalTo: result.widthAnchor).isActive = true
        for row in rows {
            row.widthAnchor.constraint(equalTo: cards.widthAnchor).isActive = true
        }
        return result
    }

    private func proseSample() -> NSView {
        let prose = ProseLabel(
            text: "The transcript keeps your request and the answer easy to find. Work stays "
                + "available in the disclosure above, including commands, results and the exact edit."
        )
        prose.widthAnchor.constraint(equalToConstant: ProseStory.width).isActive = true
        return prose
    }

    private func story(_ name: String, _ summary: String, _ sample: NSView) -> NSView {
        let nameLabel = NSTextField(labelWithString: L10n.string(name))
        nameLabel.applyFont(.control)
        nameLabel.textColor = Design.Text.label

        let summaryLabel = NSTextField(
            wrappingLabelWithString: L10n.string(summary)
        )
        summaryLabel.applyFont(.subheading)
        summaryLabel.textColor = Design.Text.secondary

        let heading = NSStackView(views: [nameLabel, summaryLabel])
        heading.orientation = .vertical
        heading.alignment = .leading
        heading.spacing = Design.Spacing.hairline

        sample.translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView(views: [heading, sample])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.Spacing.small
        stack.translatesAutoresizingMaskIntoConstraints = false

        let card = NSView()
        card.setAccessibilityIdentifier("gallery.story.\(name)")
        card.applySurface(
            fill: Design.Surface.panel,
            radius: .panel,
            border: Design.Surface.border,
            glow: true
        )
        card.addSubview(stack)

        let padding = [
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: Design.Spacing.inset),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -Design.Spacing.inset),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: Design.Spacing.inset),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -Design.Spacing.inset)
        ]
        NSLayoutConstraint.activate(
            padding + [sample.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor)]
        )
        card.holdAtContentInset(padding)
        return card
    }

    private func row(_ views: [NSView]) -> NSView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = Design.Spacing.medium
        return stack
    }

    private func labelledControl(_ title: String, control: NSView) -> NSView {
        let label = smallLabel(L10n.string(title).uppercased())
        let stack = NSStackView(views: [label, control])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.Spacing.hairline
        return stack
    }

    private func labelledInline(_ title: String, _ control: NSView) -> NSView {
        let label = smallLabel(L10n.string(title))
        let stack = NSStackView(views: [label, control])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = Design.Spacing.small
        return stack
    }

    private func smallLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.applyFont(.caption)
        label.textColor = Design.Text.tertiary
        return label
    }

    private func button(_ title: String, action: Selector) -> ThemedButton {
        ThemedButton(title: L10n.string(title), target: self, action: action)
    }

    private func column(_ identifier: String, title: String, width: CGFloat) -> NSTableColumn {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
        column.title = L10n.string(title)
        column.width = width
        column.minWidth = 80
        return column
    }
}

// MARK: - NSTextFieldDelegate

extension ComponentGalleryViewController: NSTextFieldDelegate {

    /// The highlight story is the one that has to answer *while* the reader types — its
    /// component draws a query's effect, and a query committed with Return is a query nobody
    /// watched land.
    func controlTextDidChange(_ notification: Notification) {
        guard notification.object as? NSTextField === matchQueryField else { return }
        markSampleLines()
    }
}

// MARK: - Table and outline fixtures

@MainActor
private final class ComponentGalleryTableModel: NSObject,
    NSTableViewDataSource,
    NSTableViewDelegate,
    NSOutlineViewDataSource,
    NSOutlineViewDelegate {

    private struct TableRow {
        let component: String
        let state: String
    }

    private final class Node {
        let title: String
        let children: [Node]

        init(_ title: String, children: [Node] = []) {
            self.title = title
            self.children = children
        }
    }

    private let rows = [
        TableRow(component: "ThemedButton", state: "Ready"),
        TableRow(component: "ThemedTextField", state: "Focused"),
        TableRow(component: "ThemedSpinner", state: "Working"),
        TableRow(component: "ThemedProgressBar", state: "42%")
    ]

    private let roots = [
        Node("Controls", children: [
            Node("Buttons"),
            Node("Choices"),
            Node("Text input")
        ]),
        Node("Containers", children: [
            Node("Scroll views"),
            Node("Tables")
        ])
    ]

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(
        _ tableView: NSTableView,
        viewFor tableColumn: NSTableColumn?,
        row: Int
    ) -> NSView? {
        guard let tableColumn, rows.indices.contains(row) else { return nil }
        if tableView is ThemedGroupedTableView {
            let identifier = NSUserInterfaceItemIdentifier("GalleryVirtualRow")
            let host = tableView.makeView(
                withIdentifier: identifier,
                owner: self
            ) as? ThemedVirtualTableCell ?? ThemedVirtualTableCell()
            host.identifier = identifier
            host.install(
                groupedContent(for: rows[row]),
                columnWidth: tableColumn.width,
                horizontalInset: Design.Size.glowGutter,
                topInset: row == 0 ? Design.Spacing.small : 0,
                bottomInset: row == rows.count - 1 ? Design.Spacing.small : 0
            )
            return host
        }
        let value = tableColumn.identifier.rawValue == "component"
            ? rows[row].component
            : rows[row].state
        return cell(value)
    }

    private func groupedContent(for row: TableRow) -> NSView {
        let title = NSTextField(labelWithString: row.component)
        title.applyFont(.emphasizedBody)
        title.textColor = Design.Text.label
        let detail = NSTextField(labelWithString: row.state)
        detail.applyFont(.subheading)
        detail.textColor = Design.Text.secondary
        let stack = NSStackView(views: [title, detail])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.Spacing.tight
        stack.edgeInsets = NSEdgeInsets(
            top: Design.Spacing.small,
            left: Design.Spacing.inset,
            bottom: Design.Spacing.small,
            right: Design.Spacing.inset
        )
        return stack
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? Node)?.children.count ?? roots.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? Node)?.children[index] ?? roots[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? Node else { return false }
        return !node.children.isEmpty
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        viewFor tableColumn: NSTableColumn?,
        item: Any
    ) -> NSView? {
        guard let node = item as? Node else { return nil }
        return cell(node.title)
    }

    private func cell(_ text: String) -> NSView {
        let label = NSTextField(labelWithString: text)
        label.applyFont(.body)
        label.textColor = Design.Text.label
        label.translatesAutoresizingMaskIntoConstraints = false

        let cell = NSTableCellView()
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Design.Spacing.small),
            label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }
}

// MARK: - Infrastructure fixtures

private final class ComponentGalleryFlippedView: NSView {
    override var isFlipped: Bool { true }
}

private extension Collection {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

// MARK: - Hover Policy Demo

/// One `HoverPopoverScheduler` policy made hoverable: a labelled anchor that presents a small
/// themed popover under the policy's timing, including the popover-side hold when the policy
/// grants one. The gallery shows the shipped policies rather than invented ones, so what is
/// felt here is what the product does.
@MainActor
private final class GalleryHoverPolicyDemo {

    let anchor: HoverTrackingView

    private let scheduler: HoverPopoverScheduler
    private let message: String
    private var popover: ThemedPopover?

    init(title: String, message: String, policy: HoverPopoverScheduler.Policy) {
        self.message = message
        scheduler = HoverPopoverScheduler(policy: policy)

        let label = NSTextField(labelWithString: title)
        label.applyFont(.subheading)
        label.textColor = Design.Text.secondary
        label.translatesAutoresizingMaskIntoConstraints = false

        anchor = HoverTrackingView()
        anchor.translatesAutoresizingMaskIntoConstraints = false
        anchor.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: anchor.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: anchor.trailingAnchor),
            label.topAnchor.constraint(equalTo: anchor.topAnchor),
            label.bottomAnchor.constraint(equalTo: anchor.bottomAnchor)
        ])

        anchor.onHoverChange = { [weak self] hovering in
            if hovering {
                self?.scheduler.pointerEntered()
            } else {
                self?.scheduler.pointerExited()
            }
        }
        scheduler.onPresent = { [weak self] in self?.present() }
        scheduler.onDismiss = { [weak self] in self?.dismiss() }
    }

    private func present() {
        guard anchor.window != nil, popover?.isShown != true else { return }

        let text = NSTextField(wrappingLabelWithString: message)
        text.applyFont(.subheading)
        text.textColor = Design.Text.secondary
        text.preferredMaxLayoutWidth = 220
        text.translatesAutoresizingMaskIntoConstraints = false

        // The popover's own hover feeds the scheduler, so a policy that holds can be felt.
        let content = HoverTrackingView()
        content.onHoverChange = { [weak self] hovering in
            self?.scheduler.popoverHoverChanged(hovering)
        }
        content.addSubview(text)
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(
                equalTo: content.leadingAnchor, constant: Design.Spacing.inset
            ),
            text.trailingAnchor.constraint(
                equalTo: content.trailingAnchor, constant: -Design.Spacing.inset
            ),
            text.topAnchor.constraint(equalTo: content.topAnchor, constant: Design.Spacing.inset),
            text.bottomAnchor.constraint(
                equalTo: content.bottomAnchor, constant: -Design.Spacing.inset
            )
        ])

        let controller = NSViewController()
        controller.view = content

        let presented = ThemedPopover()
        presented.behavior = .applicationDefined
        presented.animates = false
        presented.contentViewController = controller
        presented.onClose = { [weak self, weak presented] in
            guard let self, self.popover === presented else { return }
            self.popover = nil
        }
        presented.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        popover = presented
    }

    private func dismiss() {
        scheduler.cancelPendingWork()
        popover?.close()
        popover = nil
    }
}

/// The Workroom stories' fixed reading: one person in the app with questions waiting and one who
/// has not joined, an open room with an answered and a waiting question, and a closed one.
private enum GalleryWorkroomSample {
    static let size = NSSize(width: 360, height: 620)
    static let codeSide: CGFloat = 160
    static let invitationLifetime: TimeInterval = 24 * 60 * 60
    /// Not an invitation anything can redeem: the app's scheme around a word.
    static let invitationPayload = "THREADING://PAIR#GALLERY" // localization-ignore: a sample payload, not copy

    @MainActor static var presentation: WorkroomPanePresentation {
        let now = Date()
        let week = now.addingTimeInterval(7 * 24 * 60 * 60)
        let yesterday = now.addingTimeInterval(-24 * 60 * 60)
        return WorkroomPanePresentation(
            chatTitle: "MOMS", // localization-ignore: a sample chat's name
            people: [
                .init(id: "viktor", name: "Viktor", // localization-ignore: a sample person's name
                      badge: .init(text: L10n.string("Joined"), tone: .positive),
                      facts: [.init(label: L10n.string("Last active"), value: WorkroomPaneFeed.when(yesterday, now: now)),
                              .init(label: L10n.string("Notifications"), value: L10n.string("On"))],
                      hint: L10n.string("Has not opened the app since these questions were asked."),
                      action: .remind(enabled: true)),
                .init(id: "anna", name: "Anna", // localization-ignore: a sample person's name
                      badge: .init(text: L10n.string("Not joined"), tone: .caution), facts: [],
                      hint: L10n.string("No questions or notifications reach them before they join the app."),
                      action: .invite)
            ],
            rooms: [
                .init(id: "open", title: "Sonda", // localization-ignore: a sample room's name
                      badge: .init(text: L10n.string("Open"), tone: .positive),
                      facts: [.init(label: L10n.string("Open to"), value: "Viktor"), // localization-ignore: a sample name
                              .init(label: L10n.string("Closes"), value: WorkroomPaneFeed.when(week, now: now)),
                              .init(label: L10n.string("Answered"), value: L10n.format("%d of %d", 1, 2)),
                              .init(label: L10n.string("Opened"), value: L10n.format("%d of %d", 1, 2))],
                      questions: [
                        .init(id: "q", title: "Hur avrundas momsen?", // localization-ignore: a sample question
                              badge: .init(text: L10n.string("Answered"), tone: .positive),
                              detail: L10n.format("Opened %@", WorkroomPaneFeed.when(yesterday, now: now))),
                        .init(id: "q2", title: "Gäller det även kvitton?", // localization-ignore: a sample question
                              badge: nil, detail: nil)
                      ],
                      note: nil,
                      closing: WorkroomPaneFeed.closing("Sonda", withdraws: 1, told: ["Viktor"])), // localization-ignore: sample names
                .init(id: "closed", title: "Avstämning", // localization-ignore: a sample room's name
                      badge: .init(text: L10n.string("Closed"), tone: .neutral), facts: [],
                      questions: [], note: L10n.string("No questions from this chat."), closing: nil)
            ]
        )
    }
}
