import AppKit
import ThreadingExtensionKit
import UniformTypeIdentifiers

// MARK: - Performance diagnostics

#if DEBUG
/// Phase timings from the most recent sidebar reload.
///
/// The production recorder keeps the always-on coarse spans. This Debug-only value lets the
/// deterministic stress fixture print the same reload's internal phases without exporting and
/// reparsing a trace, so a cold-load regression can be assigned to model projection, indexing,
/// or AppKit rather than hidden inside one controller-load number.
struct ProjectSidebarReloadPerformance {
    var totalNanoseconds: UInt64 = 0
    var treeNanoseconds: UInt64 = 0
    var shapeNanoseconds: UInt64 = 0
    var adoptionNanoseconds: UInt64 = 0
    var indexingNanoseconds: UInt64 = 0
    var outlineNanoseconds: UInt64 = 0

    var unclassifiedNanoseconds: UInt64 {
        let classified = treeNanoseconds
            &+ shapeNanoseconds
            &+ adoptionNanoseconds
            &+ indexingNanoseconds
            &+ outlineNanoseconds
        return totalNanoseconds >= classified ? totalNanoseconds - classified : 0
    }
}
#endif

// MARK: - Project Sidebar View Controller

/// Source list of projects and the agent sessions inside them.
final class ProjectSidebarViewController: NSViewController {

    typealias RegisteredFactChoicesProvider = (
        ExtensionFactUsage,
        ExtensionFactKey?
    ) -> [WorkspaceNavigatorRegisteredFactChoice]
    typealias FactSnapshotPatchProvider = (
        ExtensionFactSnapshot,
        Set<ExtensionFactCell>,
        Set<ExtensionFactKey>
    ) -> ExtensionFactSnapshotPatch?

    // MARK: - Properties

    private let navigatorContent = SidebarNavigatorContentView()
    private lazy var outlineView: ThemedOutlineView = {
        let outline = ThemedOutlineView()
        outline.style = .inset
        outline.headerView = nil
        outline.rowSizeStyle = .default
        outline.floatsGroupRows = false
        outline.indentationPerLevel = SidebarDefaults.indentationPerLevel
        outline.dataSource = self
        outline.delegate = self
        outline.onContextMenu = { [weak self] row, anchor in
            self?.presentRowContextMenu(row: row, anchor: anchor) ?? false
        }
        outline.registerForDraggedTypes([.fileURL])
        // A session row drags out as a reference (`SessionReferencePasteboard`) — a copy of a
        // name, never a move — and only within the app: nothing outside it reads the type.
        outline.setDraggingSourceOperationMask(.copy, forLocal: true)
        outline.setDraggingSourceOperationMask([], forLocal: false)
        let column = NSTableColumn(identifier: SidebarIdentifiers.mainColumn)
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        return outline
    }()
    private lazy var scrollView: NSScrollView = {
        let scroll = ThemedScrollView()
        scroll.surfaceRole = .sidebarNavigator
        scroll.documentView = outlineView
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.automaticallyAdjustsContentInsets = false
        // Inside the well, not as a layout gap above it: outside the scroll view the pane's
        // ground shows, and it is the same colour as the header's — a sliver of it below the
        // header's rule read as the band bleeding through its own border.
        scroll.contentBreathing = NSEdgeInsets(
            top: SidebarDefaults.contentTopInset, left: 0, bottom: 0, right: 0
        )
        return scroll
    }()
    private var scrollViewBottomConstraint: NSLayoutConstraint?
    private var emptyStateView: NSView?
    /// The default-accounts editor while it is open, so a second request replaces it.
    private var defaultAccountsPopover: ThemedPopover?
    /// The Keep Running guide while it is open, so a second request replaces it. See
    /// `ProjectSidebarKeepRunning.swift`.
    var keepRunningGuide: KeepRunningGuidePresenter?

    private let appEvents = AppEventObservations()

    /// The persisted tree this controller presents. Production uses the app-wide store; an
    /// injected store lets deterministic UI workloads exercise the real outline controller
    /// without reading or mutating the user's projects.
    let projectStore: ProjectStore
    let decorateAccountUsage: AccountUsageMenu.Decorator
    let scheduledMessageStore: ScheduledMessageStore
    private let triggerStore: TriggerStore
    private var automationCounts: [ProjectID: Int] = [:]
    private var automationRefreshRunning = false
    private var automationRefreshPending = false
    let canAskAgentToRename: (SessionID) -> Bool
    let canAskForReportBack: (SessionID) -> Bool
    private let registeredFactChoicesProvider: RegisteredFactChoicesProvider
    private let factSnapshotProvider: (Set<ExtensionFactKey>) -> ExtensionFactSnapshot?
    private let factSnapshotPatchProvider: FactSnapshotPatchProvider

    /// Whether the first tree waits for its host to finish establishing window geometry.
    ///
    /// `MainWindowController` attaches native chrome and restores the saved frame before the
    /// window can be shown. Mounting cells while those transient sizes pass through AppKit made
    /// the same visible rows lay out once under toolbar installation and again at their final
    /// width. Standalone sidebars keep the ordinary eager behavior; the main window explicitly
    /// crosses this boundary after its final frame is in force.
    private let defersInitialTreeMount: Bool
    private var hasMountedInitialTree = false

    /// Retained so settings mode can mark it as the open page.
    private lazy var settingsButton: ThemedButton = {
        let button = SidebarFooterControls.settings()
        button.target = self
        button.action = #selector(settingsClicked)
        return button
    }()
    private lazy var triggersButton: ThemedIconButton = {
        let button = ThemedIconButton(symbolName: "bolt.badge.clock", accessibility: L10n.string("Automations"),
                                      target: .inline, inkSource: .chrome)
        button.toolTip = L10n.string("Automations")
        button.onPress = { (NSApp.delegate as? AppDelegate)?.invokePanelCommand(AppCommands.ID.triggers) }
        return button
    }()
    private var appliedHiddenProjectsState: Bool?
    private lazy var hiddenProjectsButton: ThemedIconButton = {
        let button = ThemedIconButton(symbolName: "eye.slash", accessibility: L10n.string("Show Hidden Projects"),
                                      target: .inline, inkSource: .chrome)
        button.setAccessibilityIdentifier("sidebar.show-hidden-projects")
        button.onPress = { (NSApp.delegate as? AppDelegate)?.invokePanelCommand(AppCommands.ID.showHiddenProjects) }
        return button
    }()

    private var visibleProjects: [Project] {
        ProjectVisibility.visible(projectStore.projects, showHidden: AppSettings.shared.showsHiddenProjects)
    }

    private func applyHiddenProjectsState() {
        let shown = AppSettings.shared.showsHiddenProjects
        guard appliedHiddenProjectsState != shown else { return }
        let hadState = appliedHiddenProjectsState != nil
        appliedHiddenProjectsState = shown
        let title = shown ? L10n.string("Hide Hidden Projects") : L10n.string("Show Hidden Projects")
        hiddenProjectsButton.setSymbol(shown ? "eye" : "eye.slash", accessibility: title)
        hiddenProjectsButton.toolTip = title
        hiddenProjectsButton.isSelected = shown
        if hadState { reload() }
    }

    /// The global silence gate, at the band's trailing edge.
    ///
    /// The speaker becomes slashed while the gate holds, and the selected surface reinforces
    /// that it is one toggle rather than two adjacent actions. Pressing it writes one Boolean
    /// and no override anywhere, so releasing it gives every scope back the answer it already
    /// had.
    private var appliedSilenceState: Bool?
    private lazy var silenceButton: ThemedIconButton = {
        let button = ThemedIconButton(
            symbolName: SidebarDefaults.silenceSymbol(isSilenced: false),
            accessibility: SidebarStrings.silenceSounds,
            target: .inline,
            inkSource: .chrome
        )
        button.onPress = { [weak self] in self?.silenceClicked() }
        return button
    }()
    /// The sidebar's standing global destinations. Surfaces that live in the *trailing* panel
    /// are opened from that panel — see `DisplayPaneController.newTabEntries(for:)` — so this
    /// column never carries a permanent door to something it does not show.
    /// The trailing silence gate is not a counterexample: it opens nothing and goes nowhere,
    /// it reports and changes one piece of the app's own live state, and the rule is about
    /// destinations rather than about controls.
    // A non-release build carries its channel mark beside Settings — see `BuildChannelBadge`.
    private lazy var footer = PaneFooterView(
        leading: [settingsButton, BuildChannelBadge.make()].compactMap { $0 },
        trailing: [triggersButton, silenceButton, hiddenProjectsButton],
        // Settings yields title width before the three trailing icon actions lose their targets.
        compressing: settingsButton,
        margin: .paneEdge
    )

    /// Where a receipt for something the list just did appears — above the footer, in the
    /// column the row left from. See `present(_:)`.
    private lazy var toasts = ToastPresenter(host: view, above: footer.topAnchor)

    /// The band above the list: the brand row at its leading edge, the list's own controls
    /// at its trailing one. The list starts at its bottom. In settings mode the *controls*
    /// hide — they act on the list, which is not on screen — while the band and the brand
    /// stay, because the brand is the window's, not the list's.
    private lazy var header = PaneHeaderView(
        leading: [brand],
        trailing: [addButton, arrangeButton],
        margin: .paneEdge
    )
    /// The Threading mark and wordmark — or whatever the current chrome's sidebar brand says.
    private lazy var brand = SidebarBrandView()
    /// Adds a project — the `+` at the sidebar's top.
    private lazy var addButton: ThemedIconButton = {
        let button = ThemedIconButton(
            symbolName: "plus",
            accessibility: L10n.string("Add Project"),
            target: .inline,
            inkSource: .chrome
        )
        button.toolTip = L10n.string("Add Project")
        button.presentsMenu = true
        button.onPress = { [weak self] in self?.presentAddProjectMenu() }
        return button
    }()
    /// Opens the grouping and sorting menu — the sidebar's own view options, kept beside
    /// the list they arrange rather than in Settings.
    private lazy var arrangeButton: ThemedIconButton = {
        let button = ThemedIconButton(
            symbolName: SidebarDefaults.arrangementSymbol,
            accessibility: SidebarStrings.arrangementOptions,
            target: .inline,
            inkSource: .chrome
        )
        button.toolTip = SidebarStrings.arrangementOptions
        button.presentsMenu = true
        button.onPress = { [weak self] in self?.showArrangementOptions() }
        return button
    }()

    /// The launch flourish plays once per app run, not once per window or per settings
    /// round-trip.
    private static var hasPlayedLaunchAnimation = false

    /// The density the outline is currently *drawn* at — not the setting's live value, which
    /// is what lets `applyTreeDensity` answer only the changes that move a frame. See
    /// `NativeSidebarPipelineOptions.compactTree` for what the compact tree is.
    private var presentedTreeIsCompact = false

    /// The gutters and depth step the presented rows are stamped with, for the width the column
    /// had at the last layout pass — see `SidebarDensity` and `applyWidthDensity`.
    private var presentedDensity = SidebarDensity.relaxed
    /// The list columns the header and footer were last stood on — see `alignBandsToListColumns`.
    private var alignedListColumns: PaneBandColumns?
    private var alignedTextColumn: CGFloat?

    /// The narrowest the column can actually be dragged to, where the tightening bottoms out.
    ///
    /// Told to the sidebar rather than read from a constant, because the split view's minimum is
    /// *measured*: `MainWindowController.updateSidebarMinimumThickness` raises it to clear the
    /// window controls floating over the column, and a toolbar item added later moves it again.
    /// The band ran to `SidebarDefaults.tightDensityWidth` while the column stopped some 28pt
    /// above it, so the tight end of every metric was unreachable — the list at its narrowest
    /// drew a depth step of 11 where 6 was the answer, which is what "still so much inset per
    /// level in the most compact form" was. Unset, the constant stands: a list with no window
    /// controller over it has nothing better to go on.
    var densityFloor: CGFloat = SidebarDefaults.tightDensityWidth {
        didSet {
            guard densityFloor != oldValue else { return }
            applyWidthDensity()
        }
    }

    /// The settings section list, shown in place of the projects when settings is open — so
    /// the window never grows a second sidebar.
    private var settingsSidebar: SettingsSidebar?

    /// Builds the Theme submenu for the row menus; retained because the items target it.
    let themeMenuBuilder = ThemeMenuBuilder()

    /// The same for the Sounds submenu, retained for the same reason: its rows carry a closure
    /// back to it, and a builder made per menu would be gone before the first click.
    let soundMenuBuilder = SoundMenuBuilder()

    /// The sidebar's ground, under every theme — see `applySidebarSurface`.
    private var themeBackdrop: SidebarBackdropView?

    /// The plane an extension may dress through `sidebar.backdrop@1`, above the theme's
    /// ground and beneath everything else — see `applySidebarSurface`.
    private(set) var extensionBackdrop: ExtensionBackdropPlaneView?
    /// The theme's band behind the header, when it states one.
    private(set) var brandBand: SidebarBrandBandView?
    /// The theme's mascot at the column's foot, beneath the list (`ThemeMascot`).
    private(set) var mascotStrip: SidebarMascotView?

    /// Where the backdrop plane asks what has been published for it, and how it resolves a
    /// picture. Injected only by tests; the app reads the shared provider slot and the
    /// package-contained resource resolver.
    private let extensionBackdropLookup: ComponentCustomizationHost.Lookup?
    private let extensionBackdropImageResolver: ComponentCustomizationHost.ImageResolver?
    private(set) var isSettingsMode = false

    /// Top level of the tree: a `RepoGroupNode` for repositories with several checkouts,
    /// a bare `ProjectNode` for everything else.
    private var rootNodes: [NSObject] = []

    /// A per-window presentation choice. The attention view is the default; Snoozed is a
    /// discoverable alternate view over the same project hierarchy, not a second flat model.
    private var sessionVisibility: SidebarSessionVisibility = .attention

    /// The shape the outline is currently showing, so a change that leaves it alone can refresh
    /// the rows rather than rebuild them — and one that does not can be told to the outline as
    /// the rows that arrived, left and moved. See `reload`.
    private var renderedShape = SidebarTreeShape()
    private var presentedFactSnapshot: ExtensionFactSnapshot?

    /// Every presented node by identity, so a step naming a parent can find the object the
    /// outline was handed. Rebuilt with the other indexes.
    private var nodesByKey: [SidebarNodeKey: NSObject] = [:]

    /// The latest insertion fade scheduled for each identity. macOS 26 can leave an off-screen
    /// `.effectFade` row at alpha zero; one batched callback per structural pass repairs only the
    /// identities whose fade has not since been superseded by another insertion.
    private var pendingInsertFadeFinalizations: [SidebarNodeKey: UUID] = [:]
    private var pendingRegisteredFactCells: Set<ExtensionFactCell> = []
    private var needsRegisteredFactFullReload = false
    private var isRegisteredFactRefreshScheduled = false

    /// A reload arriving while one is in flight, held until it is over.
    ///
    /// Nothing reaches here today: store events are delivered synchronously, but no path inside
    /// a reload edits the store. It is guarded anyway, for the reason the tree builder refuses a
    /// cycle nothing can create (see `attachChildChats`). `reload` now opens an update block and
    /// hands the outline indexes into the tree it is holding, so a second pass rebuilding that
    /// tree underneath is not a wrong-looking row but an AppKit exception — and this reload is
    /// reached from a dozen call sites, including a notification posted from anywhere in the app.
    private var isReloading = false
    private var needsReloadAfterCurrent = false

    /// The outline reports programmatic expansion through the same delegate methods as a user's
    /// disclosure click. During a structural apply, `expandStandingRows` already owns the whole
    /// descendant walk and persistence is already authoritative; letting the callback enter that
    /// route again recursively enumerated the same large project a second time at cold launch.
    private var isApplyingStandingExpansion = false

    /// Stable indexes over the rendered node objects. Row refresh and navigation are frequent;
    /// neither should allocate a flattened tree or recursively search thousands of unrelated
    /// sessions just to find one identity.
    private var allProjectNodes: [ProjectNode] = []
    private var projectNodesByID: [ProjectID: ProjectNode] = [:]
    private var sessionNodesByID: [SessionID: SessionNode] = [:]
    private var projectNodesBySessionID: [SessionID: ProjectNode] = [:]
    private var ancestorsBySessionID: [SessionID: [NSObject]] = [:]
    private var terminalNodesByID: [TerminalID: TerminalNode] = [:]
    private var projectNodesByTerminalID: [TerminalID: ProjectNode] = [:]
    private var ancestorsByTerminalID: [TerminalID: [NSObject]] = [:]

    /// How far each project's chat preview has been opened, by "Show 5 more" or by revealing a
    /// chat past the first page. Absent means the first page. Kept for the window's life rather
    /// than persisted, as on the phone: a relaunch starts every project folded to what is recent.
    private var chatPreviewStages: [ProjectID: SidebarChatPreviewStage] = [:]

    weak var delegate: ProjectSidebarViewControllerDelegate?

    /// Suppresses the selection delegate callback during programmatic selection.
    private var suppressSelectionCallback = false

    /// Which rows are spinning and why. Kept at controller level so a reused row gets the same
    /// state when it scrolls out and back into view.
    private var loadingState = SessionLoadingState()

    /// Archive requests that have left the visible list while process/provider work continues.
    /// This is presentation state only: the durable store remains authoritative, and a failed
    /// request removes the identity so the row returns from that same store value.
    private var optimisticallyArchivedSessionIDs = Set<SessionID>()

    /// Sweeps loading raises nobody lowered — see `SessionLoadingState.lowerExpired`. Alive
    /// only while something is spinning, so an idle sidebar schedules nothing.
    private var loadingWatchdog: Timer?

    /// Invalidates a deferred presentation when the user makes another selection first.
    private var selectionRequestGeneration = 0

    /// The session a hover-menu action applies to, set when the menu is opened. Read by the
    /// row-action handlers, which live in `ProjectSidebarSessionActions.swift`.
    var actionSessionID: SessionID?

    /// Pins the row a hover-button menu targets, since a button click does not set the
    /// outline view's `clickedRow`. Non-nil only while such a menu is up.
    private var overrideContextRow: Int?

    /// Whichever sidebar dropdown or context menu is up — one at a time, released from its
    /// own dismissal.
    private var activeMenuSession: AnyObject?

    /// Branch groups the user collapsed, keyed `projectID:branch`, kept for this run only.
    /// Branch groups are transient — they come and go as sessions move — so persisting
    /// their expansion the way projects persist theirs would outlive the thing it describes.
    private var collapsedBranchKeys: Set<String> = []
    private var collapsedRegisteredFactGroupKeys: Set<SidebarNodeKey> = []

    /// Repository roots the user folded away, by repository identity, remembered across
    /// launches.
    ///
    /// Kept *unlike* `collapsedBranchKeys` because a repository is not transient: it is a
    /// directory on disk that outlives every chat under it, and folding one away is the one
    /// gesture that puts a whole repository out of sight. A root that reopened itself on every
    /// launch would make that gesture worth nothing. It is stored through `PreferenceStore`
    /// rather than `.standard` because it records a *user's choice* — see `themes.md` for the
    /// line, and `persistence.md` for what a hosted test would otherwise write into the
    /// developer's own sidebar.
    private var collapsedRepositoryIdentities: Set<String> {
        get {
            Set(
                PreferenceStore.shared.stringArray(
                    forKey: SidebarDefaults.collapsedRepositoriesKey
                ) ?? []
            )
        }
        set {
            PreferenceStore.shared.set(
                Array(newValue),
                forKey: SidebarDefaults.collapsedRepositoriesKey
            )
        }
    }

    /// Sessions whose side chats the user folded away, for this run only — kept transient
    /// for the same reason as `collapsedBranchKeys`, and because a session with no side
    /// chats has no disclosure triangle to remember a state for.
    private var collapsedSideChatParents: Set<SessionID> = []

    /// The row views AppKit currently owns. Structural edits need to restamp compact group
    /// rules on survivors, but asking the outline for every logical row to discover these views
    /// made a one-row edit O(total sessions). The weak table follows AppKit's reuse lifecycle and
    /// keeps that pass proportional to mounted rows.
    private let instantiatedHoverRowViews = NSHashTable<SidebarHoverRowView>.weakObjects()

    /// The one row currently wearing the activity beam, kept so moving the beam clears the old
    /// wearer in O(1) rather than by asking every mounted row. Weak because AppKit discards row
    /// views with their rows; `didRemove` also drops it so a recycled view cannot be cleared late.
    private weak var activityBeamRow: SidebarHoverRowView?

    #if DEBUG
    private(set) var lastReloadPerformance = ProjectSidebarReloadPerformance()
    private(set) var lastProjectStructureNanoseconds: UInt64 = 0
    private(set) var lastProjectStructurePerformance = ProjectSidebarReloadPerformance()
    private(set) var lastGroupRuleRefreshCandidateCount = 0
    #endif

    // MARK: - Lifecycle

    init(
        projectStore: ProjectStore = .shared,
        scheduledMessageStore: ScheduledMessageStore = .shared,
        triggerStore: TriggerStore = .shared,
        canAskAgentToRename: @escaping (SessionID) -> Bool = { _ in false },
        canAskForReportBack: @escaping (SessionID) -> Bool = { _ in false },
        registeredFactChoicesProvider: @escaping RegisteredFactChoicesProvider = { _, selected in
            selected.map { [.unavailable($0)] } ?? []
        },
        factSnapshotProvider: @escaping (Set<ExtensionFactKey>) -> ExtensionFactSnapshot? = {
            _ in nil
        },
        factSnapshotPatchProvider: @escaping FactSnapshotPatchProvider = { _, _, _ in nil },
        defersInitialTreeMount: Bool = false,
        decorateAccountUsage: @escaping AccountUsageMenu.Decorator = AccountUsageMenu.decorate,
        extensionBackdropLookup: ComponentCustomizationHost.Lookup? = nil,
        extensionBackdropImageResolver: ComponentCustomizationHost.ImageResolver? = nil
    ) {
        self.extensionBackdropLookup = extensionBackdropLookup
        self.extensionBackdropImageResolver = extensionBackdropImageResolver
        self.projectStore = projectStore
        self.scheduledMessageStore = scheduledMessageStore
        self.triggerStore = triggerStore
        self.canAskAgentToRename = canAskAgentToRename
        self.canAskForReportBack = canAskForReportBack
        self.registeredFactChoicesProvider = registeredFactChoicesProvider
        self.factSnapshotProvider = factSnapshotProvider
        self.factSnapshotPatchProvider = factSnapshotPatchProvider
        self.defersInitialTreeMount = defersInitialTreeMount
        self.decorateAccountUsage = decorateAccountUsage
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = navigatorContent
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // The bands first: the list ends at the footer's top and starts at the header's
        // bottom, so both have to exist to be constrained against.
        setupFooter()
        setupHeader()
        setupOutlineView()
        observeStoreChanges()
        requestAutomationProjectRefresh()
        applySidebarSurface()
        if !defersInitialTreeMount {
            mountInitialTreeIfNeeded()
        }
        // Selection is restored by the window controller once the terminal pane exists.
    }

    override func viewDidLayout() {
        super.viewDidLayout()

        // The single column does not track the sidebar's width on its own, so names would
        // truncate while empty space remained beside them.
        outlineView.sizeLastColumnToFit()

        // Then the list is fitted to the width it just took — see `applyWidthDensity`. Every
        // width the divider passes through arrives here, so the tightening rides the drag.
        applyWidthDensity()
        alignBandsToListColumns()
    }

    override func viewDidAppear() {
        super.viewDidAppear()

        // The launch flourish: the mark stitches itself in the first time the sidebar is on
        // screen this run. Once per run, not per appearance — a settings round-trip or a
        // window re-open replaying it would turn a greeting into a tic.
        if !Self.hasPlayedLaunchAnimation {
            Self.hasPlayedLaunchAnimation = true
            brand.playLaunchAnimation()
        }
    }

}

// MARK: - Setup

private extension ProjectSidebarViewController {

    private func setupOutlineView() {
        // `.inset`, not `.sourceList`, and the difference is a *material*.
        //
        // The two styles draw the same rows and the same inset selection capsule; what
        // `.sourceList` adds is a vibrant background of its own, drawn by the table. That was
        // invisible while the split item wrapped the whole pane in the same material — two
        // identical translucencies stacked — and became the sidebar's whole appearance the
        // moment the pane stopped supplying one: the list sampled the *desktop* through the
        // window, so the column carried a blue-grey wash off whatever wallpaper was behind it
        // and the theme's own ground showed only in the strips the table did not cover.
        //
        // Proven by filling the ground with a flat red: everything the list covered stayed
        // grey-blue, everything it did not turned red.
        // The list already starts below the toolbar, because it is pinned to the safe area two
        // lines down. Left automatic, AppKit insets it a second time for the same titlebar —
        // and on macOS 26 it also installs a scroll-edge-effect material *inside* the scroll
        // view to fade content passing under chrome that this content never reaches. A system
        // material inside app-owned content is precisely what the theme boundary forbids, and
        // the audit caught it the moment the sidebar stopped being wrapped in a material of
        // its own. One pane, one answer about its own insets.
        // The sidebar fills the window's full height; the list starts below the header band —
        // which itself starts below the traffic lights via the safe area. Still no app-name
        // label or section heading: the band holds controls that act on the list, not a
        // repetition of what the list already shows.
        // Flush to the header's rule: the first row's breathing is the scroll view's own
        // `contentBreathing`, inside the navigator well.
        scrollViewBottomConstraint = navigatorContent.mountOutline(
            scrollView, below: header, bottom: footer.topAnchor)

        // Before the first `reload()`, so the first tree is drawn at the chosen density
        // rather than arriving indented and snapping flat. The width is not known yet — the
        // first layout pass answers that, and the same call there fits what has been built.
        // A heading's content sits in the band below its spacing — see `contentTopInset(forRow:)`.
        outlineView.rowContentTopInset = { [weak self] row in
            self?.contentTopInset(forRow: row) ?? 0
        }

        applyTreeDensity(initial: true)
        applyWidthDensity(initial: true)
    }

    /// Shows the prompt centred in the list area while no project has been added.
    ///
    /// The ordinary launch already has projects, so constructing and theming these labels in
    /// `viewDidLoad` spent launch time on a branch that contributed no pixels. Keep absence
    /// cheap: hiding an unbuilt prompt is a no-op, and the first genuinely empty tree installs
    /// it exactly once.
    private func setEmptyStateVisible(_ visible: Bool) {
        guard visible else {
            emptyStateView?.isHidden = true
            return
        }

        if let emptyStateView {
            emptyStateView.isHidden = false
            return
        }

        let stack = SidebarEmptyState.makeView()
        emptyStateView = stack
        navigatorContent.mountEmptyState(
            stack, over: scrollView, inset: SidebarDefaults.emptyStateInset)
        stack.isHidden = false
    }

    /// The global destination at the leading edge — icon *and* word, because it is a place the
    /// sidebar reaches rather than an action on the project list. The band's hairline, height
    /// and insets remain `PaneFooterView`'s to state.
    ///
    /// `.paneEdge`, because the sidebar's margin is the list's: the platform's corner
    /// clearance is stated for the whole band's width, and Settings sits well above the
    /// window's bottom curve, so taking it put the gear two steps inboard of every row above
    /// it. See `PaneBandMargin`.
    private func setupFooter() {
        applyHiddenProjectsState()
        navigatorContent.mountFooter(footer)

        applySilenceState()
        _ = toasts
    }

    /// Header holding the brand row at the leading edge and the list's two controls — add,
    /// then arrangement — at the trailing one. The band itself — the hairline, the height,
    /// the insets — is `PaneHeaderView`'s to state.
    ///
    /// `.paneEdge`, for the footer's reason and then some: the band runs the sidebar's full
    /// width, so the platform reports the clearance the *traffic lights* need even though the
    /// band begins below them at the safe area. Measured on the running window, the brand was
    /// starting some eighty points in — under the toolbar's sidebar toggle rather than over
    /// the list it names.
    ///
    /// The brand went here rather than staying absent (the band long said "no app-name label")
    /// because the top-left of the sidebar is now a *themed* surface: a chrome may restate the
    /// logo, the name and the face, so the row earns its place as the one thing a chrome can
    /// sign. Adding a project moved up with it — a `+` beside the list it adds to, in the slot
    /// every source-list app puts it.
    private func setupHeader() {
        // The `+` opens its two ways in — existing folder or new — on the press, which is the
        // platform's menu gesture.
        navigatorContent.mountHeader(header, top: view.safeAreaLayoutGuide.topAnchor)
    }

    @objc private func settingsClicked() {
        delegate?.projectSidebarDidToggleSettings(self)
    }

    @objc private func triggersClicked() {
        delegate?.projectSidebarDidSelectTriggers(self)
    }

    /// Toggles the gate and nothing else. The button is not set here: the setting's own change
    /// event is what moves it, so this window, a second window, the Settings row and the menu
    /// item all follow the same one signal rather than each other.
    @objc private func silenceClicked() {
        AppSettings.shared.silencesAllSounds.toggle()
    }

    /// Wears the gate's current state — slashed, filled and bordered while it holds; audible and
    /// quiet otherwise — and says which state that is in words the pointer and VoiceOver can
    /// both reach.
    ///
    /// Called on every settings change rather than only on the press, because the same Boolean
    /// is written from three surfaces and a control that only followed its own presses would be
    /// wrong the first time one of the other two was used.
    private func applySilenceState() {
        let silenced = AppSettings.shared.silencesAllSounds
        guard appliedSilenceState != silenced else { return }
        appliedSilenceState = silenced
        silenceButton.setSymbol(
            SidebarDefaults.silenceSymbol(isSilenced: silenced),
            accessibility: SidebarStrings.silenceSounds
        )
        silenceButton.isSelected = silenced
        silenceButton.toolTip = silenced
            ? SidebarStrings.silencedHint
            : SidebarStrings.silenceSoundsHint
    }

    private func observeStoreChanges() {
        appEvents.observe(RemoteHostAvailabilityDidChange.self) { [weak self] event in
            guard let self, event.coordinator == ObjectIdentifier(RemoteExecutionHosts.shared) else { return }
            let check = RemoteExecutionHosts.shared.availability(for: event.destination)
            outlineView.enumerateAvailableRowViews { row, _ in
                for case let cell as ProjectRowView in row.subviews {
                    cell.refreshRemoteHostAvailability(for: event.destination, check: check)
                }
            }
        }
        appEvents.observe(.triggersDidChange) { [weak self] in
            self?.requestAutomationProjectRefresh()
        }
        appEvents.observe(ProjectsDidChange.self) { [weak self] change in
            self?.projectsDidChange(change)
        }
        appEvents.observe(SessionWorkDidChange.self) { [weak self] event in
            // A chat past its project's preview is not a row, but under Recent Activity the work
            // that just happened in it is exactly what moves it onto the page.
            guard let self,
                  projectNodesBySessionID[event.sessionID] != nil
                    || previewedProjectNode(owningHiddenSessionID: event.sessionID) != nil
            else { return }
            if NativeSidebarPipelineOptions.current.sessionOrder == .recentActivity {
                applySessionOrderChange(event.sessionID)
            }
        }
        appEvents.observe(NativeSidebarArrangementDidChange.self) { [weak self] _ in
            self?.reload()
        }
        appEvents.observe(ExtensionFactsDidChange.self) { [weak self] event in
            self?.registeredFactsDidChange(event.change)
        }
        // Scheduling changes no tree geometry after the reservation is present. Only the
        // mounted row's durable state label and actions need to be restamped.
        appEvents.observe(ScheduledMessagesDidChange.self) { [weak self] _ in
            self?.refreshRows()
        }
        // An account's name or icon changes what a row's account chip announces and what its
        // hover popover reads, and changes no tree geometry either. This used to arrive as
        // `ProjectsDidChange(.structure)` posted by the Accounts settings page, which rebuilt
        // the whole outline — for a rename.
        appEvents.observe(AccountPreferencesDidChange.self) { [weak self] _ in
            self?.refreshRows()
        }
        // No theme observer for the ground: `SidebarBackdropView` re-decides what it shows on
        // every theme change itself, so the controller cannot forget to tell it.
        appEvents.observe(ExtensionIdentityResolversDidChange.self) { [weak self] _ in
            self?.reload()
        }
        appEvents.observe(ExtensionSettingsRegistryDidChange.self) { [weak self] _ in
            self?.extensionSettingsDidChange()
        }
        appEvents.observe(ArtifactCleanupDidChange.self) { [weak self] event in
            self?.presentToast(StorageCleanupToast.request(for: event.progress))
        }
        // Session rows have two independently customizable surfaces. Watching each one made
        // every visible row install two notification observers before extensions had published
        // any content. The list owns visibility, so it owns the one observer and wakes only
        // rows that AppKit has actually materialized.
        appEvents.observe(ComponentCustomizationDidChange.self) { [weak self] event in
            self?.refreshVisibleSessionCustomizations(changedTargets: event.targets)
        }
        // The one settings observer this list carries, and it is value-guarded inside: the
        // event fires for every setting, and every other sidebar-shaping setting rebuilds the
        // *tree* and so arrives as `ProjectsDidChange`. Density changes no node — `reload()`
        // would compare shapes, find them equal, and refresh contents without moving a frame —
        // so it takes its own route to a wholesale re-layout.
        appEvents.observe(AppSettingsDidChange.self) { [weak self] _ in
            self?.applyTreeDensity()
            // The footer's silence gate is written from three surfaces, so it follows the
            // setting rather than its own press. It repaints only on a real change —
            // `ThemedIconButton.isSelected` guards that for it.
            self?.applySilenceState()
            self?.applyHiddenProjectsState()
        }
        appEvents.observe(ControlGrantsDidChange.self) { [weak self] event in
            self?.refreshRow(sessionID: event.sessionID)
        }
        appEvents.observe(SupervisionDidChange.self) { [weak self] event in
            self?.refreshRow(sessionID: event.managerID)
            self?.refreshRow(sessionID: event.childID)
        }
    }

    /// One in-flight projection plus one pending refresh coalesces bursts of run/store events.
    private func requestAutomationProjectRefresh() {
        automationRefreshPending = true
        guard !automationRefreshRunning else { return }
        automationRefreshRunning = true
        Task { [weak self] in
            guard let self else { return }
            defer { automationRefreshRunning = false }
            while automationRefreshPending {
                automationRefreshPending = false
                do { try await refreshAutomationProjects() }
                catch {
                    ThreadingLogger.session.error("Could not refresh automation navigation: \(error.localizedDescription, privacy: .private(mask: .hash))")
                }
            }
        }
    }

    private func registeredFactSnapshot(
        for optionValues: NativeSidebarPipelineOptionValues
    ) -> ExtensionFactSnapshot? {
        let keys = Set([optionValues.groupByFact, optionValues.sortByFact].compactMap { $0 })
        guard !keys.isEmpty else { return nil }
        return factSnapshotProvider(keys)
    }

    /// Coalesces provider edges to one run-loop turn. Exact value changes rebuild only the
    /// projects reached by the frozen snapshot's public subject joins; provider/definition and
    /// join changes take the complete path because they can alter availability or membership.
    private func registeredFactsDidChange(_ change: ExtensionFactChange) {
        let optionValues = NativeSidebarPipelineOptions.current
        let selectedKeys = Set([
            optionValues.groupByFact,
            optionValues.sortByFact,
        ].compactMap { $0 })
        guard !selectedKeys.isEmpty else { return }

        switch change {
        case .all:
            needsRegisteredFactFullReload = true
        case .exact(let cells):
            let relevantKeys = selectedKeys.union(ExtensionFactRegistry.snapshotStructuralKeys)
            let relevantCells = Set(cells.filter { relevantKeys.contains($0.key) })
            guard !relevantCells.isEmpty else { return }
            if relevantCells.contains(where: {
                ExtensionFactRegistry.snapshotStructuralKeys.contains($0.key)
            }) {
                needsRegisteredFactFullReload = true
            } else {
                pendingRegisteredFactCells.formUnion(relevantCells)
            }
        }

        guard !isRegisteredFactRefreshScheduled else { return }
        isRegisteredFactRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isRegisteredFactRefreshScheduled = false
            if self.needsRegisteredFactFullReload {
                self.needsRegisteredFactFullReload = false
                self.pendingRegisteredFactCells.removeAll(keepingCapacity: true)
                self.reload()
                return
            }
            let current = NativeSidebarPipelineOptions.current
            let selectedKeys = Set([current.groupByFact, current.sortByFact].compactMap { $0 })
            let cells = Set(self.pendingRegisteredFactCells.filter {
                selectedKeys.contains($0.key)
            })
            self.pendingRegisteredFactCells.removeAll(keepingCapacity: true)
            guard !cells.isEmpty,
                  let presentedSnapshot = self.presentedFactSnapshot,
                  let patch = self.factSnapshotPatchProvider(
                      presentedSnapshot,
                      cells,
                      selectedKeys
                  ) else {
                if !cells.isEmpty { self.reload() }
                return
            }
            self.presentedFactSnapshot = patch.snapshot
            var sourceSessionIDs = patch.affectedSourceSessionIDs
            for cell in cells {
                if case .session(let id) = cell.subject { sourceSessionIDs.insert(id) }
            }
            let projectIDs = Set(sourceSessionIDs.compactMap { id -> ProjectID? in
                guard let sessionID = SessionID(uuidString: id) else { return nil }
                return self.projectStore.project(forSessionID: sessionID)?.id
            })
            for projectID in projectIDs {
                self.applyProjectStructureChange(
                    projectID,
                    optionValues: current,
                    factSnapshot: patch.snapshot
                )
            }
        }
    }

    /// Installs the sidebar's own ground, under every theme including System.
    ///
    /// The pane is a plain split item (see `MainWindowController.setupSplitViewController`), so
    /// the sidebar supplies its own column and the seam is the split view's hairline rather than
    /// an absence of one. What that column *is* — the platform's sidebar material under the
    /// identity theme, an opaque themed surface under a style — is `SidebarBackdropView`'s own
    /// decision; this controller only says that the sidebar has a ground.
    ///
    /// The backdrop stays a *subview* rather than a fill on the controller's own view, because
    /// the outline view, its scroll view and the footer are all layered over it — one view whose
    /// only job is the ground is what keeps the ordering obvious.
    ///
    /// Directly above it, and still beneath everything else, sits the plane an extension may
    /// dress (`sidebar.backdrop@1`). Two views rather than one because they answer to different
    /// owners: the theme's ground is the user's standing choice, and the extension's plane is
    /// published by a process that may go away — and when it does, the theme's dressing is
    /// exactly what was underneath all along.
    private func applySidebarSurface() {
        guard themeBackdrop == nil else { return }

        let backdrop = SidebarBackdropView()
        view.addSubview(backdrop, positioned: .below, relativeTo: nil)

        let extensionPlane = ExtensionBackdropPlaneView(
            placement: .sidebar,
            lookup: extensionBackdropLookup ?? {
                ComponentCustomizationProviderSlot.shared.customization(for: $0)
            },
            imageResolver: extensionBackdropImageResolver
                ?? ExtensionComponentResourceResolver.image
        )
        view.addSubview(extensionPlane, positioned: .above, relativeTo: backdrop)

        // The theme's header band sits over both grounds and under the header it colours,
        // ending at the header's rule so the rows below keep the column's ground.
        let band = SidebarBrandBandView()
        view.addSubview(band, positioned: .above, relativeTo: extensionPlane)
        band.onApply = { [weak self] shows in self?.applyHeaderGround(onBand: shows) }

        // The theme's mascot stands on the footer, over both grounds and beneath the list, so
        // rows scroll over it; the list keeps its foot clear by as much as the mascot needs.
        let mascot = SidebarMascotView()
        view.addSubview(mascot, positioned: .above, relativeTo: extensionPlane)
        mascot.onReservedHeightChange = { [weak self] height in
            self?.reserveListFoot(height)
        }
        NSLayoutConstraint.activate([
            mascot.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            mascot.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            mascot.bottomAnchor.constraint(equalTo: footer.topAnchor),
            mascot.topAnchor.constraint(equalTo: header.bottomAnchor)
        ])
        mascotStrip = mascot

        NSLayoutConstraint.activate([
            band.topAnchor.constraint(equalTo: view.topAnchor),
            band.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            band.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            band.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            backdrop.topAnchor.constraint(equalTo: view.topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            backdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            extensionPlane.topAnchor.constraint(equalTo: view.topAnchor),
            extensionPlane.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            extensionPlane.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            extensionPlane.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])

        themeBackdrop = backdrop
        extensionBackdrop = extensionPlane
        brandBand = band
    }

    /// Room at the list's foot for the theme's mascot, inside the scroll view so the last row
    /// can be scrolled clear of it while rows above still pass over it.
    private func reserveListFoot(_ height: CGFloat) {
        guard let scroll = scrollView as? ThemedScrollView else { return }
        var breathing = scroll.contentBreathing
        guard breathing.bottom != height else { return }
        breathing.bottom = height
        scroll.contentBreathing = breathing
    }

    /// The header's controls read their ink from the band while the theme states one: the
    /// chrome's label was measured against the column's ground, not against a band the theme
    /// painted under it.
    private func applyHeaderGround(onBand: Bool) {
        let ground: InkSource? = onBand ? .brandBand : nil
        addButton.hostGround = ground
        arrangeButton.hostGround = ground
    }

}

@MainActor
enum StorageCleanupToast {
    private static let formatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    static func request(for progress: ArtifactCleanupProgress) -> ToastRequest {
        switch progress.phase {
        case .removing:
            let position = L10n.format(
                "%d of %d checked",
                progress.completedCount,
                progress.totalCount
            )
            let detail = [position, progress.currentName].compactMap { $0 }.joined(separator: " · ")
            return ToastRequest(
                message: L10n.string("Removing build output…"),
                detail: detail,
                identifier: "sidebar.toast.storage-cleanup",
                progress: progress.fraction,
                persistsUntilDismissed: true,
                replacementID: "storage.cleanup"
            )

        case .completed:
            var consequences: [String] = []
            if progress.removedCount > 0 {
                consequences.append(L10n.format(
                    "Freed %@ from %d directories.",
                    formatter.string(fromByteCount: progress.reclaimedBytes),
                    progress.removedCount
                ))
            } else {
                consequences.append(L10n.string("No directories were removed."))
            }

            let notRemoved = progress.refusedCount + progress.failedCount
            if notRemoved > 0 {
                consequences.append(L10n.format("%d could not be removed.", notRemoved))
            }
            switch progress.persistenceRecovery {
            case .notNeeded:
                break
            case .restored:
                consequences.append(L10n.string("Saving is available again."))
            case .stillBlocked:
                consequences.append(L10n.string("Saving is still paused; try recovery again."))
            }

            return ToastRequest(
                message: progress.failedCount > 0
                    ? L10n.string("Cleanup finished with errors")
                    : L10n.string("Cleanup complete"),
                detail: consequences.joined(separator: " "),
                dwell: ToastDefaults.unattendedDwell,
                identifier: "sidebar.toast.storage-cleanup",
                progress: 1,
                replacementID: "storage.cleanup"
            )
        }
    }
}

// MARK: - Public Methods

extension ProjectSidebarViewController {

    func refreshAutomationProjects() async throws {
        let counts = try await triggerStore.projectAutomationCounts()
        guard counts != automationCounts else { return }
        let changedProjects = Set(counts.keys).union(automationCounts.keys).filter {
            counts[$0] != automationCounts[$0]
        }
        automationCounts = counts
        // Apply only the affected checkout subtrees; unrelated sessions keep their rows.
        for projectID in changedProjects where projectNodesByID[projectID] != nil {
            applyProjectStructureChange(projectID)
        }
    }

    /// Installs the persisted tree exactly once, after a host that requested deferral has put
    /// its permanent geometry in force. Idempotence lets a host state the lifecycle point
    /// directly without coupling it to whether AppKit happened to load the view earlier.
    func mountInitialTreeIfNeeded() {
        _ = view
        guard !hasMountedInitialTree else { return }
        hasMountedInitialTree = true

        // A correctly sized live viewport makes every programmatic disclosure materialize and
        // retain rows from each intermediate tree height. None of those intermediate states is
        // presented: the complete first tree lands synchronously in this call. Replace only the
        // list's bottom constraint while constructing it, keeping the final width and the rest
        // of the window in force, then restore the real viewport before the next display pass.
        //
        // The scroll view itself cannot be literally zero-height: AppKit constrains its document
        // to the clip view inside `contentInsets`, so a zero frame contradicts any themed edge or
        // content breathing. Keep the *content viewport* at zero by retaining those chrome insets
        // in the temporary frame. That preserves the virtualization boundary without asking
        // Auto Layout to break one of the scroll view's internal constraints.
        guard let bottomConstraint = scrollViewBottomConstraint,
              scrollView.frame.height > 0 else {
            reload()
            return
        }

        let insets = scrollView.contentInsets
        let suppressedFrameHeight = max(0, insets.top + insets.bottom)
        let suppressedHeight = scrollView.heightAnchor.constraint(
            equalToConstant: suppressedFrameHeight
        )
        bottomConstraint.isActive = false
        suppressedHeight.isActive = true
        view.layoutSubtreeIfNeeded()
        reload()
        suppressedHeight.isActive = false
        bottomConstraint.isActive = true
        view.needsLayout = true
    }

    /// Shows a receipt for something the list just did, with the way back on it.
    ///
    /// It appears **here**, at the bottom of this column, because this is the column the change
    /// happened in: an archived row leaves the sidebar and the undo puts it back into the
    /// sidebar, so the eye is already on the pane the band arrives in. The other two placements
    /// fail for the same reason from opposite ends — a band centred on the window covers the
    /// composer, and one in the content pane's corner reports a sidebar change somewhere the
    /// sidebar is not.
    func presentToast(_ toast: ToastRequest) {
        toasts.present(toast)
    }

    /// Hands live receipts to a replacement navigator shell without firing or dropping Undo.
    func takePresentedToastsForTransfer() -> [ToastRequest] {
        toasts.takeRequestsForTransfer()
    }

    /// Brings the outline up to date with the store, preserving expansion and selection.
    ///
    /// A change that leaves the tree's *shape* alone refreshes the rows in place instead.
    /// `ProjectsDidChange` fires for content edits as well as structural ones — a rename is
    /// the common case — and rebuilding for those is not merely wasteful: it hands every
    /// row back to the reuse pool, and a recycled cell has no memory of the name it is
    /// replacing, which is exactly what the title's morph animates from.
    ///
    /// A change that *does* move rows is told to the outline as the rows that arrived, left and
    /// moved, rather than as `reloadData`. Both end at the same list; only one of them is a
    /// list that can be watched changing. See `applyStructure`.
    func reload() {
        // Re-entrancy: see `isReloading`.
        guard !isReloading else {
            needsReloadAfterCurrent = true
            return
        }
        isReloading = true
        #if DEBUG
        let reloadStarted = DispatchTime.now().uptimeNanoseconds
        var measuredReload = ProjectSidebarReloadPerformance()
        #endif
        defer {
            #if DEBUG
            measuredReload.totalNanoseconds = DispatchTime.now().uptimeNanoseconds - reloadStarted
            lastReloadPerformance = measuredReload
            #endif
            isReloading = false
            if needsReloadAfterCurrent {
                needsReloadAfterCurrent = false
                reload()
            }
        }

        let projects = visibleProjects
        let reloadSpan = PerformanceRecorder.shared.begin(
            "sidebar.reload",
            category: "sidebar",
            metadata: [
                "projects": String(projects.count),
                "sessions": String(projects.reduce(0) { $0 + $1.sessions.count })
            ]
        )
        var reloadKind = "structural"
        defer {
            reloadSpan.end(metadata: [
                "kind": reloadKind,
                "rows": String(outlineView.numberOfRows)
            ])
        }

        #if DEBUG
        let treeStarted = DispatchTime.now().uptimeNanoseconds
        #endif
        let treeSpan = PerformanceRecorder.shared.begin(
            "sidebar.tree.build",
            category: "sidebar",
            metadata: ["projects": String(projects.count)]
        )
        let optionValues = NativeSidebarPipelineOptions.current
        let factSnapshot = registeredFactSnapshot(for: optionValues)
        presentedFactSnapshot = factSnapshot
        let rebuilt = SidebarTreeBuilder.rootNodes(
            from: projects,
            visibility: sessionVisibility,
            excludingSessionIDs: optimisticallyArchivedSessionIDs,
            optionValues: optionValues,
            factSnapshot: factSnapshot,
            chatPreviewStages: chatPreviewStages,
            revealingSessionIDs: sessionIDsToReveal(),
            automationCounts: automationCounts
        )
        treeSpan.end(metadata: ["roots": String(rebuilt.count)])
        #if DEBUG
        measuredReload.treeNanoseconds = DispatchTime.now().uptimeNanoseconds - treeStarted
        let shapeStarted = DispatchTime.now().uptimeNanoseconds
        #endif
        let shape = SidebarTreeShape(roots: rebuilt)
        #if DEBUG
        measuredReload.shapeNanoseconds = DispatchTime.now().uptimeNanoseconds - shapeStarted
        #endif

        if shape == renderedShape, !rootNodes.isEmpty {
            // The presented nodes are kept deliberately: the outline identifies rows by
            // object identity, and replacing equivalent nodes would invalidate every row
            // for nothing. A fact bucket's provider-owned label is the one exception to content
            // read from stores at configure time, so adopt equal-shape content while preserving
            // those same objects before repainting.
            if optionValues.groupByFact != nil {
                rootNodes = SidebarOutlineUpdate.adopt(rebuilt, reusing: rootNodes)
            } else {
                // A disclosure row's words are node content too: a chat arriving past the page
                // changes "Show remaining (7)" without moving a row. One look per project.
                adoptChatDisclosureContent(from: rebuilt)
            }
            reloadKind = "content"
            refreshRows()
            return
        }

        let selectedSessionID = selectedNode()?.sessionID ?? projectStore.selectedSessionID
        let selectedTerminalID = selectedTerminalNode()?.terminalID
        let selectedAutomationProjectID = (outlineView.item(atRow: outlineView.selectedRow) as? ProjectAutomationsNode)?.projectID

        let previousShape = renderedShape
        // A checkout that moved between branches relabels the heading over rows that did not
        // move at all. Resolved before anything else reads the two shapes, so the adoption, the
        // diff and the collapsed-group state all treat that heading as the row it already is.
        let renames = SidebarOutlineUpdate.branchRenames(from: previousShape, to: shape)
        // The rebuild's *content*, on the rows already on screen wherever the identity
        // survived — see `SidebarOutlineUpdate.adopt`.
        #if DEBUG
        let adoptionStarted = DispatchTime.now().uptimeNanoseconds
        #endif
        rootNodes = SidebarOutlineUpdate.adopt(rebuilt, reusing: rootNodes, renaming: renames)
        #if DEBUG
        measuredReload.adoptionNanoseconds = DispatchTime.now().uptimeNanoseconds
            - adoptionStarted
        #endif
        renderedShape = shape
        collapsedRegisteredFactGroupKeys.formIntersection(shape.keys)
        #if DEBUG
        let indexingStarted = DispatchTime.now().uptimeNanoseconds
        #endif
        rebuildNodeIndexes()
        #if DEBUG
        measuredReload.indexingNanoseconds = DispatchTime.now().uptimeNanoseconds
            - indexingStarted
        #endif
        allProjectNodes.forEach(recordChatPreviewStage(of:))
        migrateCollapsedBranchKeys(renames)

        setEmptyStateVisible(rootNodes.isEmpty)

        #if DEBUG
        let outlineStarted = DispatchTime.now().uptimeNanoseconds
        #endif
        let outlineSpan = PerformanceRecorder.shared.begin(
            "sidebar.outline.apply-structure",
            category: "sidebar",
            metadata: ["roots": String(rootNodes.count)]
        )

        // A list nobody has seen yet has nothing to animate *from*: the first tree arrives
        // whole, as does one whose every row was dropped while the outline showed none.
        //
        // Deliberately not "no steps means reload": a shape that changed always has steps —
        // barring a pure rename, which is a change to what a row *says* — and reloading whenever
        // it does not would turn a diff that missed something into a blink nobody can see
        // instead of a failing test.
        let isFirstList = previousShape.isEmpty || outlineView.numberOfRows == 0
        let steps = isFirstList
            ? []
            : SidebarOutlineUpdate.steps(from: previousShape.renamingKeys(renames), to: shape)
        applyStructure(
            steps: steps,
            wholesale: isFirstList,
            recursivelyExpandStandingRows: isFirstList
        )

        // A renamed heading moves no row, so nothing above would have redrawn it. The whole
        // viewport rather than the heading alone: a grouped checkout's project row is named by
        // its branch too, and the switch that renamed the heading moved that name as well.
        if !renames.isEmpty, !isFirstList {
            refreshRows()
        }

        if let selectedTerminalID {
            select(terminalID: selectedTerminalID, notifyDelegate: false)
        } else if let selectedAutomationProjectID {
            selectAutomations(projectID: selectedAutomationProjectID)
        } else if let selectedSessionID {
            select(sessionID: selectedSessionID, notifyDelegate: false)
        }
        outlineSpan.end(metadata: [
            "rows": String(outlineView.numberOfRows),
            "steps": String(steps.count)
        ])
        #if DEBUG
        measuredReload.outlineNanoseconds = DispatchTime.now().uptimeNanoseconds
            - outlineStarted
        #endif
    }

    /// Reorders the one project whose title or work clock changed under the active ordering.
    ///
    /// A title cannot add a row, change repository grouping, move a terminal, or change a
    /// session's branch/lineage. Rebuilding all projects for it made one 5,000-session title
    /// event sort thousands of unrelated names. Rebuild the affected project's projection,
    /// preserve every presented node identity, then apply the same outline diff as `reload`.
    /// Unexpected identity drift falls back to the complete path rather than leaving indexes
    /// that do not describe the tree.
    private func applySessionOrderChange(_ sessionID: SessionID) {
        let optionValues = NativeSidebarPipelineOptions.current
        let factSnapshot = registeredFactSnapshot(for: optionValues)
        presentedFactSnapshot = factSnapshot
        // A chat past its project's preview has no node, but it still belongs to a presented
        // project whose page it can move onto — or whose disclosure row it is counted by.
        guard let presentedProject = projectNodesBySessionID[sessionID]
                ?? previewedProjectNode(owningHiddenSessionID: sessionID),
              let rebuiltProject = SidebarTreeBuilder.projectNode(
                  for: presentedProject.projectID,
                  from: visibleProjects,
                  visibility: sessionVisibility,
                  excludingSessionIDs: optimisticallyArchivedSessionIDs,
                  optionValues: optionValues,
                  factSnapshot: factSnapshot,
                  chatPreviewStage: chatPreviewStage(for: presentedProject.projectID),
                  revealingSessionIDs: sessionIDsToReveal(),
                  automationCounts: automationCounts
              )
        else {
            reload()
            return
        }

        let presentedProjectShape = SidebarTreeShape(roots: [presentedProject])
        let rebuiltProjectShape = SidebarTreeShape(roots: [rebuiltProject])
        guard presentedProjectShape.keys == rebuiltProjectShape.keys else {
            // Under a preview, a reorder legitimately changes which chats are on the page — the
            // one worked on now arrives and the fifth leaves. That is one project's structure,
            // not identity drift, so it stays proportional to the project.
            if rebuiltProject.chatDisclosureNode != nil
                || presentedProject.chatDisclosureNode != nil {
                applyProjectStructureChange(
                    presentedProject.projectID,
                    optionValues: optionValues,
                    factSnapshot: factSnapshot
                )
            } else {
                reload()
            }
            return
        }

        let span = PerformanceRecorder.shared.begin(
            "sidebar.session-order.apply",
            category: "sidebar",
            metadata: ["project_sessions": String(rebuiltProject.sessionNodes.count)]
        )
        let steps = SidebarOutlineUpdate.steps(
            from: presentedProjectShape,
            to: rebuiltProjectShape
        )
        _ = SidebarOutlineUpdate.adopt([rebuiltProject], reusing: [presentedProject])
        renderedShape.replaceSubtreeOrdering(with: rebuiltProjectShape)

        guard !steps.isEmpty else {
            refreshRow(sessionID: sessionID)
            span.end(metadata: ["steps": "0"])
            return
        }

        applyStructure(steps: steps, wholesale: false)
        refreshRow(sessionID: sessionID)
        span.end(metadata: ["steps": String(steps.count)])
    }

    /// Rebuilds one project's descendants after a session is permanently removed.
    ///
    /// Repository grouping and every other project stand unchanged, so a complete tree build,
    /// shape walk, adoption pass, and index rebuild made deletion scale with unrelated chats.
    /// The same outline diff remains authoritative; only its input is the affected subtree.
    private func applyProjectStructureChange(_ projectID: ProjectID) {
        let optionValues = NativeSidebarPipelineOptions.current
        let factSnapshot = registeredFactSnapshot(for: optionValues)
        presentedFactSnapshot = factSnapshot
        applyProjectStructureChange(
            projectID,
            optionValues: optionValues,
            factSnapshot: factSnapshot
        )
    }

    private func applyProjectStructureChange(
        _ projectID: ProjectID,
        optionValues: NativeSidebarPipelineOptionValues,
        factSnapshot: ExtensionFactSnapshot?,
        revealing: SessionID? = nil
    ) {
        let selectedSessionID = selectedNode()?.sessionID
        let selectedTerminalID = selectedTerminalNode()?.terminalID
        let selectedAutomationProjectID = (outlineView.item(atRow: outlineView.selectedRow) as? ProjectAutomationsNode)?.projectID
        #if DEBUG
        let updateStarted = DispatchTime.now().uptimeNanoseconds
        var measuredUpdate = ProjectSidebarReloadPerformance()
        defer {
            measuredUpdate.totalNanoseconds = DispatchTime.now().uptimeNanoseconds - updateStarted
            lastProjectStructureNanoseconds = measuredUpdate.totalNanoseconds
            lastProjectStructurePerformance = measuredUpdate
        }
        let treeStarted = DispatchTime.now().uptimeNanoseconds
        #endif
        guard let presentedProject = projectNodesByID[projectID],
              let rebuiltProject = SidebarTreeBuilder.projectNode(
                  for: projectID,
                  from: visibleProjects,
                  visibility: sessionVisibility,
                  excludingSessionIDs: optimisticallyArchivedSessionIDs,
                  optionValues: optionValues,
                  factSnapshot: factSnapshot,
                  chatPreviewStage: chatPreviewStage(for: projectID),
                  revealingSessionIDs: sessionIDsToReveal(including: revealing),
                  automationCounts: automationCounts
              )
        else {
            reload()
            return
        }
        #if DEBUG
        measuredUpdate.treeNanoseconds = DispatchTime.now().uptimeNanoseconds - treeStarted
        let shapeStarted = DispatchTime.now().uptimeNanoseconds
        #endif

        let span = PerformanceRecorder.shared.begin(
            "sidebar.project-structure.apply",
            category: "sidebar",
            metadata: ["project_sessions": String(rebuiltProject.sessionNodes.count)]
        )
        let presentedProjectShape = SidebarTreeShape(roots: [presentedProject])
        let rebuiltProjectShape = SidebarTreeShape(roots: [rebuiltProject])
        #if DEBUG
        measuredUpdate.shapeNanoseconds = DispatchTime.now().uptimeNanoseconds - shapeStarted
        #endif
        let steps = SidebarOutlineUpdate.steps(
            from: presentedProjectShape,
            to: rebuiltProjectShape
        )
        #if DEBUG
        let adoptionStarted = DispatchTime.now().uptimeNanoseconds
        #endif
        guard let adoptedProject = SidebarOutlineUpdate.adopt(
            [rebuiltProject],
            reusing: [presentedProject]
        ).first as? ProjectNode else {
            span.end(metadata: ["fallback": "adoption"])
            reload()
            return
        }
        #if DEBUG
        measuredUpdate.adoptionNanoseconds = DispatchTime.now().uptimeNanoseconds
            - adoptionStarted
        #endif

        guard renderedShape.replaceSubtree(
            presentedProjectShape,
            with: rebuiltProjectShape
        ) else {
            span.end(metadata: ["fallback": "shape"])
            reload()
            return
        }
        collapsedRegisteredFactGroupKeys.formIntersection(renderedShape.keys)
        #if DEBUG
        let indexingStarted = DispatchTime.now().uptimeNanoseconds
        #endif
        replaceIndexes(
            for: adoptedProject,
            removing: presentedProjectShape.keys
        )
        recordChatPreviewStage(of: adoptedProject)
        #if DEBUG
        measuredUpdate.indexingNanoseconds = DispatchTime.now().uptimeNanoseconds
            - indexingStarted
        let outlineStarted = DispatchTime.now().uptimeNanoseconds
        #endif
        applyStructure(steps: steps, wholesale: false)
        var refreshedRows = IndexSet()
        if let row = projectRow(for: projectID) { refreshedRows.insert(row) }
        // A retained automation destination can change count without changing tree shape.
        if let automations = adoptedProject.childNodes.first as? ProjectAutomationsNode {
            let row = outlineView.row(forItem: automations)
            if row >= 0 { refreshedRows.insert(row) }
        }
        // A disclosure row that stayed a row can still have changed what it offers.
        if let disclosure = adoptedProject.chatDisclosureNode {
            let row = outlineView.row(forItem: disclosure)
            if row >= 0 { refreshedRows.insert(row) }
        }
        if optionValues.groupByFact != nil {
            for case let group as RegisteredFactGroupNode in adoptedProject.childNodes {
                let row = outlineView.row(forItem: group)
                if row >= 0 { refreshedRows.insert(row) }
            }
        }
        if !refreshedRows.isEmpty {
            outlineView.reloadData(forRowIndexes: refreshedRows, columnIndexes: [0])
        }
        if let selectedTerminalID {
            select(terminalID: selectedTerminalID, notifyDelegate: false)
        } else if let selectedAutomationProjectID {
            selectAutomations(projectID: selectedAutomationProjectID)
        } else if let selectedSessionID {
            select(sessionID: selectedSessionID, notifyDelegate: false)
        }
        #if DEBUG
        measuredUpdate.outlineNanoseconds = DispatchTime.now().uptimeNanoseconds - outlineStarted
        #endif
        span.end(metadata: ["steps": String(steps.count)])
    }

    /// Inserts the ordinary newly-created leaf without rebuilding its standing siblings.
    ///
    /// Manual forward order is the creation order, so a new unpinned top-level chat belongs at
    /// the end of its session/branch parent. Branch creation or dissolution can legitimately
    /// regroup several rows; those uncommon boundaries retain the authoritative project-local
    /// builder instead of duplicating its policy here.
    private func applySessionAddition(_ sessionID: SessionID, to projectID: ProjectID) {
        let optionValues = NativeSidebarPipelineOptions.current
        guard sessionVisibility == .attention,
              optionValues.groupByFact == nil,
              optionValues.sortByFact == nil,
              optionValues.sessionOrder == .manual,
              !optionValues.sessionOrderReversed,
              let session = projectStore.session(withID: sessionID),
              !session.isArchived,
              !session.isSnoozed(at: Date()),
              !session.isPinned,
              session.nestingParentID == nil,
              let projectNode = projectNodesByID[projectID],
              sessionNodesByID[sessionID] == nil,
              // An append at the end of a project the preview cuts lands past the page — or is
              // the chat that makes the page overflow. The builder owns that boundary.
              !optionValues.chatPreview || !SidebarChatPreview.isWorthShowing(
                  totalCount: projectNode.sessionNodes.count + 1
              )
        else {
            applyProjectStructureChange(projectID)
            return
        }

        let parent: any SidebarOutlineNode
        let childIndex: Int
        let firstTerminalOnlyChild = projectNode.childNodes.firstIndex { child in
            child is TerminalNode
                || ((child as? BranchGroupNode)?.sessionNodes.isEmpty == true)
        }
        // A row on the branch its checkout is standing on earns no heading — the checkout row
        // already says it. The tree builder's rule, asked here rather than restated, because
        // this path has to reach the same shape without building the project.
        if optionValues.branchGrouping,
           let branch = session.branch,
           branch != checkoutBranch(ofProjectWithID: projectID) {
            if let group = projectNode.childNodes.compactMap({ $0 as? BranchGroupNode })
                .first(where: { $0.branch == branch }) {
                parent = group
                // Manual order presents sessions before any terminals in their branch group.
                childIndex = group.sessionNodes.count
            } else {
                let standingSessionSharesBranch = projectNode.childNodes
                    .compactMap { $0 as? SessionNode }
                    .contains { node in
                        projectStore.session(withID: node.sessionID)?.branch == branch
                    }
                let standingTerminalSharesBranch = projectNode.childNodes
                    .compactMap { $0 as? TerminalNode }
                    .contains { node in
                        projectStore.terminal(withID: node.terminalID)?.branch == branch
                    }
                let loneBranchWouldEarnAGroup = optionValues.loneBranchHeadings
                    && projectNode.childNodes.contains { $0 is BranchGroupNode }
                guard !standingSessionSharesBranch,
                      !standingTerminalSharesBranch,
                      !loneBranchWouldEarnAGroup else {
                    applyProjectStructureChange(projectID)
                    return
                }
                parent = projectNode
                childIndex = firstTerminalOnlyChild ?? projectNode.childNodes.endIndex
            }
        } else {
            parent = projectNode
            childIndex = firstTerminalOnlyChild ?? projectNode.childNodes.endIndex
        }

        let parentKey = parent.sidebarKey
        let key = SidebarNodeKey.session(sessionID)
        guard renderedShape.insertLeaf(key, into: parentKey, at: childIndex) else {
            applyProjectStructureChange(projectID)
            return
        }

        #if DEBUG
        let updateStarted = DispatchTime.now().uptimeNanoseconds
        var measuredUpdate = ProjectSidebarReloadPerformance()
        defer {
            measuredUpdate.totalNanoseconds = DispatchTime.now().uptimeNanoseconds - updateStarted
            lastProjectStructureNanoseconds = measuredUpdate.totalNanoseconds
            lastProjectStructurePerformance = measuredUpdate
        }
        let indexingStarted = DispatchTime.now().uptimeNanoseconds
        #endif
        let node = SessionNode(sessionID: sessionID)
        projectNode.sessionNodes.append(node)
        switch parent {
        case let project as ProjectNode:
            project.childNodes.insert(node, at: childIndex)
        case let group as BranchGroupNode:
            group.sessionNodes.append(node)
        default:
            preconditionFailure("Validated sidebar session parent changed type")
        }

        let projectAncestors: [NSObject] = rootNodes.compactMap { root in
            guard let repository = root as? RepoGroupNode,
                  repository.projectNodes.contains(where: { $0 === projectNode }) else {
                return nil
            }
            return repository
        }
        nodesByKey[key] = node
        sessionNodesByID[sessionID] = node
        projectNodesBySessionID[sessionID] = projectNode
        var ancestors = projectAncestors + [projectNode]
        if let group = parent as? BranchGroupNode { ancestors.append(group) }
        ancestorsBySessionID[sessionID] = ancestors
        #if DEBUG
        measuredUpdate.indexingNanoseconds = DispatchTime.now().uptimeNanoseconds
            - indexingStarted
        let outlineStarted = DispatchTime.now().uptimeNanoseconds
        #endif

        let span = PerformanceRecorder.shared.begin(
            "sidebar.session-add.apply",
            category: "sidebar",
            metadata: ["project_sessions": String(projectNode.sessionNodes.count)]
        )
        applyStructure(
            steps: [.insert(parent: parentKey, indexes: IndexSet(integer: childIndex))],
            wholesale: false
        )
        if let row = projectRow(for: projectID) {
            outlineView.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: [0])
        }
        #if DEBUG
        measuredUpdate.outlineNanoseconds = DispatchTime.now().uptimeNanoseconds - outlineStarted
        #endif
        span.end(metadata: ["steps": "1"])
    }

    /// Inserts one new standalone terminal without rebuilding the project's standing sessions.
    ///
    /// A terminal that creates a branch heading changes several rows and retains the
    /// project-local builder. The ordinary ungrouped leaf and an append into a standing branch
    /// group change one child array, one shape entry, three identity maps and one outline row.
    private func applyTerminalAddition(_ terminalID: TerminalID, to projectID: ProjectID) {
        guard sessionVisibility == .attention else { return }

        let optionValues = NativeSidebarPipelineOptions.current
        guard optionValues.groupByFact == nil,
              optionValues.sortByFact == nil,
              let terminal = projectStore.terminal(withID: terminalID),
              let project = projectStore.project(withID: projectID),
              let projectNode = projectNodesByID[projectID],
              terminalNodesByID[terminalID] == nil,
              // The disclosure row stays the project's last child; the builder places the
              // terminal ahead of it.
              projectNode.chatDisclosureNode == nil else {
            applyProjectStructureChange(projectID)
            return
        }

        let terminalsFirst = optionValues.sessionOrder == .type
            && optionValues.sessionOrderReversed
        let firstSessionOnlyChild = projectNode.childNodes.firstIndex { child in
            child is SessionNode
                || ((child as? BranchGroupNode)?.terminalNodes.isEmpty == true)
        }
        let parent: any SidebarOutlineNode
        let childIndex: Int
        // The same rule as the session path above.
        if optionValues.branchGrouping,
           let branch = terminal.branch,
           branch != checkoutBranch(ofProjectWithID: projectID) {
            if let group = projectNode.childNodes.compactMap({ $0 as? BranchGroupNode })
                .first(where: { $0.branch == branch }) {
                parent = group
                childIndex = terminalsFirst
                    ? group.terminalNodes.count
                    : group.sidebarOutlineChildCount
            } else {
                let standingSessionSharesBranch = projectNode.childNodes
                    .compactMap { $0 as? SessionNode }
                    .contains { node in
                        projectStore.session(withID: node.sessionID)?.branch == branch
                    }
                let standingTerminalSharesBranch = projectNode.childNodes
                    .compactMap { $0 as? TerminalNode }
                    .contains { node in
                        projectStore.terminal(withID: node.terminalID)?.branch == branch
                    }
                let loneBranchWouldEarnAGroup = optionValues.loneBranchHeadings
                    && projectNode.childNodes.contains { $0 is BranchGroupNode }
                guard !standingSessionSharesBranch,
                      !standingTerminalSharesBranch,
                      !loneBranchWouldEarnAGroup else {
                    applyProjectStructureChange(projectID)
                    return
                }
                parent = projectNode
                childIndex = terminalsFirst
                    ? firstSessionOnlyChild ?? projectNode.childNodes.endIndex
                    : projectNode.childNodes.endIndex
            }
        } else {
            parent = projectNode
            childIndex = terminalsFirst
                ? firstSessionOnlyChild ?? projectNode.childNodes.endIndex
                : projectNode.childNodes.endIndex
        }

        let parentKey = parent.sidebarKey
        let key = SidebarNodeKey.terminal(terminalID)
        guard renderedShape.insertLeaf(key, into: parentKey, at: childIndex) else {
            applyProjectStructureChange(projectID)
            return
        }

        #if DEBUG
        let updateStarted = DispatchTime.now().uptimeNanoseconds
        var measuredUpdate = ProjectSidebarReloadPerformance()
        defer {
            measuredUpdate.totalNanoseconds = DispatchTime.now().uptimeNanoseconds - updateStarted
            lastProjectStructureNanoseconds = measuredUpdate.totalNanoseconds
            lastProjectStructurePerformance = measuredUpdate
        }
        let indexingStarted = DispatchTime.now().uptimeNanoseconds
        #endif
        let node = TerminalNode(
            terminalID: terminalID,
            projectFolderPath: project.folderPath
        )
        projectNode.terminalNodes.append(node)
        switch parent {
        case let project as ProjectNode:
            project.childNodes.insert(node, at: childIndex)
        case let group as BranchGroupNode:
            group.terminalNodes.append(node)
        default:
            preconditionFailure("Validated sidebar terminal parent changed type")
        }

        let projectAncestors: [NSObject] = rootNodes.compactMap { root in
            guard let repository = root as? RepoGroupNode,
                  repository.projectNodes.contains(where: { $0 === projectNode }) else {
                return nil
            }
            return repository
        }
        nodesByKey[key] = node
        terminalNodesByID[terminalID] = node
        projectNodesByTerminalID[terminalID] = projectNode
        var ancestors = projectAncestors + [projectNode]
        if let group = parent as? BranchGroupNode { ancestors.append(group) }
        ancestorsByTerminalID[terminalID] = ancestors
        #if DEBUG
        measuredUpdate.indexingNanoseconds = DispatchTime.now().uptimeNanoseconds
            - indexingStarted
        let outlineStarted = DispatchTime.now().uptimeNanoseconds
        #endif

        let span = PerformanceRecorder.shared.begin(
            "sidebar.terminal-add.apply",
            category: "sidebar",
            metadata: ["project_terminals": String(projectNode.terminalNodes.count)]
        )
        applyStructure(
            steps: [.insert(parent: parentKey, indexes: IndexSet(integer: childIndex))],
            wholesale: false
        )
        if let row = projectRow(for: projectID) {
            outlineView.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: [0])
        }
        #if DEBUG
        measuredUpdate.outlineNanoseconds = DispatchTime.now().uptimeNanoseconds - outlineStarted
        #endif
        span.end(metadata: ["steps": "1"])
    }

    /// Removes one rendered leaf without rebuilding every sibling in its project.
    ///
    /// A deletion that changes grouping still takes the complete project-local path: a parent
    /// with children becoming orphaned, or a two-item branch losing the level it had earned, can
    /// move several rows. The overwhelmingly common leaf under a stable project/branch/session
    /// parent changes one child array, one shape entry, three identity maps and one outline row.
    private func applySessionRemoval(_ sessionID: SessionID, from projectID: ProjectID) {
        let optionValues = NativeSidebarPipelineOptions.current
        guard optionValues.groupByFact == nil, optionValues.sortByFact == nil else {
            applyProjectStructureChange(projectID)
            return
        }
        // A project the preview cuts pulls its next chat onto the page when one leaves it, and
        // its disclosure row counts a hidden one leaving — neither of which a leaf removal says.
        guard projectNodesByID[projectID]?.chatDisclosureNode == nil else {
            applyProjectStructureChange(projectID)
            return
        }
        guard let sessionNode = sessionNodesByID[sessionID] else {
            // Archived or filtered into the other attention scope: no presented row changed.
            return
        }
        guard let projectNode = projectNodesByID[projectID],
              projectNodesBySessionID[sessionID] === projectNode,
              sessionNode.childNodes.isEmpty,
              let parent = ancestorsBySessionID[sessionID]?.last as? any SidebarOutlineNode
        else {
            applyProjectStructureChange(projectID)
            return
        }

        // At one remaining item, branch grouping may dissolve or stay because another shared
        // branch keeps lone headings enabled. Rebuild that uncommon boundary rather than copy
        // the tree builder's grouping policy into the mutation path.
        if let branch = parent as? BranchGroupNode,
           branch.sidebarOutlineChildCount <= 2 {
            applyProjectStructureChange(projectID)
            return
        }

        guard let flatIndex = projectNode.sessionNodes.firstIndex(where: { $0 === sessionNode })
        else {
            applyProjectStructureChange(projectID)
            return
        }

        let parentKey = parent.sidebarKey
        let childIndex: Int?
        switch parent {
        case let project as ProjectNode:
            childIndex = project.childNodes.firstIndex(where: { $0 === sessionNode })
        case let branch as BranchGroupNode:
            childIndex = branch.sessionNodes.firstIndex(where: { $0 === sessionNode })
        case let ancestor as SessionNode:
            childIndex = ancestor.childNodes.firstIndex(where: { $0 === sessionNode })
        default:
            childIndex = nil
        }

        guard let childIndex,
              renderedShape.children(of: parentKey).indices.contains(childIndex),
              renderedShape.children(of: parentKey)[childIndex] == .session(sessionID),
              renderedShape.children(of: .session(sessionID)).isEmpty else {
            // No presentation mutation has happened yet. Rebuild from the authoritative store
            // if a damaged presented tree did not agree with its own indexes.
            applyProjectStructureChange(projectID)
            return
        }

        // Begin the exact-path measurement only after every invariant that can choose the
        // project-local fallback. Starting sooner made the cheap abandoned attempt overwrite
        // the fallback's real tree/shape/adoption timings in the stress ledger.
        #if DEBUG
        let updateStarted = DispatchTime.now().uptimeNanoseconds
        var measuredUpdate = ProjectSidebarReloadPerformance()
        defer {
            measuredUpdate.totalNanoseconds = DispatchTime.now().uptimeNanoseconds - updateStarted
            lastProjectStructureNanoseconds = measuredUpdate.totalNanoseconds
            lastProjectStructurePerformance = measuredUpdate
        }
        let indexingStarted = DispatchTime.now().uptimeNanoseconds
        #endif

        projectNode.sessionNodes.remove(at: flatIndex)
        switch parent {
        case let project as ProjectNode:
            project.childNodes.remove(at: childIndex)
        case let branch as BranchGroupNode:
            branch.sessionNodes.remove(at: childIndex)
        case let ancestor as SessionNode:
            ancestor.childNodes.remove(at: childIndex)
        default:
            preconditionFailure("Validated sidebar session parent changed type")
        }
        let removedShapeIndex = renderedShape.removeLeaf(
            .session(sessionID),
            from: parentKey
        )
        precondition(removedShapeIndex == childIndex)

        nodesByKey.removeValue(forKey: .session(sessionID))
        sessionNodesByID.removeValue(forKey: sessionID)
        projectNodesBySessionID.removeValue(forKey: sessionID)
        ancestorsBySessionID.removeValue(forKey: sessionID)
        #if DEBUG
        measuredUpdate.indexingNanoseconds = DispatchTime.now().uptimeNanoseconds
            - indexingStarted
        let outlineStarted = DispatchTime.now().uptimeNanoseconds
        #endif

        applyStructure(
            steps: [.remove(parent: parentKey, indexes: IndexSet(integer: childIndex))],
            wholesale: false
        )
        if let row = projectRow(for: projectID) {
            outlineView.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: [0])
        }
        #if DEBUG
        measuredUpdate.outlineNanoseconds = DispatchTime.now().uptimeNanoseconds - outlineStarted
        #endif
    }

    /// Replaces only the identity maps owned by one project subtree.
    private func replaceIndexes(
        for projectNode: ProjectNode,
        removing oldKeys: Set<SidebarNodeKey>
    ) {
        for key in oldKeys where key != .project(projectNode.projectID) {
            nodesByKey.removeValue(forKey: key)
            switch key {
            case .session(let sessionID):
                sessionNodesByID.removeValue(forKey: sessionID)
                projectNodesBySessionID.removeValue(forKey: sessionID)
                ancestorsBySessionID.removeValue(forKey: sessionID)
            case .terminal(let terminalID):
                terminalNodesByID.removeValue(forKey: terminalID)
                projectNodesByTerminalID.removeValue(forKey: terminalID)
                ancestorsByTerminalID.removeValue(forKey: terminalID)
            case .repository, .project, .branch, .registeredFactGroup, .chatDisclosure, .automations:
                break
            }
        }

        let projectAncestors: [NSObject] = rootNodes.compactMap { root in
            guard let repository = root as? RepoGroupNode,
                  repository.projectNodes.contains(where: { $0 === projectNode }) else {
                return nil
            }
            return repository
        }

        func index(_ node: NSObject, ancestors: [NSObject]) {
            guard let outlineNode = node as? any SidebarOutlineNode else { return }
            nodesByKey[outlineNode.sidebarKey] = node
            switch node {
            case let branch as BranchGroupNode:
                for child in branch.childNodes {
                    index(child, ancestors: ancestors + [branch])
                }
            case let group as RegisteredFactGroupNode:
                for child in group.sessionNodes {
                    index(child, ancestors: ancestors + [group])
                }
            case let session as SessionNode:
                sessionNodesByID[session.sessionID] = session
                projectNodesBySessionID[session.sessionID] = projectNode
                ancestorsBySessionID[session.sessionID] = ancestors
                for child in session.childNodes {
                    index(child, ancestors: ancestors + [session])
                }
            case let terminal as TerminalNode:
                terminalNodesByID[terminal.terminalID] = terminal
                projectNodesByTerminalID[terminal.terminalID] = projectNode
                ancestorsByTerminalID[terminal.terminalID] = ancestors
            default:
                break
            }
        }

        nodesByKey[.project(projectNode.projectID)] = projectNode
        for child in projectNode.childNodes {
            index(child, ancestors: projectAncestors + [projectNode])
        }
    }

    /// Tells the outline what moved, then opens whatever should be open.
    ///
    /// **`.effectFade`, and nothing else.** The slide options were measured against this list:
    /// they park the arriving row at the very top of the view for the whole animation and snap
    /// it into place at the end, and `.effectGap` holds it invisible and then pops it in. The
    /// fade is the only one that moves the row it names; the rows *below* it slide either way,
    /// animated by AppKit as a `position` animation on their layers, which is the motion the
    /// eye actually follows.
    ///
    /// Unlike `PaneTransition`, this does not stand down for a window nobody can see. That rule
    /// exists because a pane's completion carries real work and AppKit withholds it off-screen;
    /// nothing here waits on a completion, row animations were measured running and settling in
    /// an unshown window, and standing down would make every hosted fixture assert a motion the
    /// app does not perform.
    private func applyStructure(
        steps: [SidebarOutlineStep],
        wholesale: Bool,
        recursivelyExpandStandingRows: Bool = false
    ) {
        let animated = !Design.Motion.reducesMotion && !wholesale
        let animation: NSTableView.AnimationOptions = animated ? [.effectFade] : []
        let insertedKeys = steps.flatMap { step -> [SidebarNodeKey] in
            guard case let .insert(parent, indexes) = step else { return [] }
            let children = renderedShape.children(of: parent)
            return indexes.compactMap { children.indices.contains($0) ? children[$0] : nil }
        }
        let needsExpansionPass = wholesale || !insertedKeys.isEmpty

        NSAnimationContext.runAnimationGroup { context in
            context.duration = animated ? Design.Motion.standard : Design.Motion.immediate
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)

            if wholesale {
                outlineView.reloadData()
            } else {
                outlineView.beginUpdates()
                for step in steps {
                    switch step {
                    case .remove(let parent, let indexes):
                        outlineView.removeItems(
                            at: indexes,
                            inParent: parent.flatMap { nodesByKey[$0] },
                            withAnimation: animation
                        )

                    case .move(let parent, let from, let to):
                        let node = parent.flatMap { nodesByKey[$0] }
                        outlineView.moveItem(at: from, inParent: node, to: to, inParent: node)

                    case .insert(let parent, let indexes):
                        outlineView.insertItems(
                            at: indexes,
                            inParent: parent.flatMap { nodesByKey[$0] },
                            withAnimation: animation
                        )
                    }
                }
                outlineView.endUpdates()
            }

            if needsExpansionPass {
                expandStandingRows(
                    animated: animated,
                    recursively: recursivelyExpandStandingRows
                )
            }
        }

        if animated, !insertedKeys.isEmpty {
            // AppKit owns this fade, including its presentation frames. On macOS 26 an unshown
            // outline can retire those frames without restoring the row view's model alpha from
            // zero. Its animation-group completion is withheld in the same state, so normalize
            // one frame after the measured duration. A per-key token prevents an older pass from
            // cutting short a newer fade if the same identity is removed and reinserted quickly.
            let token = UUID()
            for key in insertedKeys { pendingInsertFadeFinalizations[key] = token }
            let delay = Design.Motion.standard + (1.0 / 60.0)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                for key in insertedKeys where self.pendingInsertFadeFinalizations[key] == token {
                    self.pendingInsertFadeFinalizations.removeValue(forKey: key)
                    self.presentedRowView(of: key)?.alphaValue = 1
                }
            }
        }

        // A move can change which root stands first, and a moved row keeps its view — so the
        // compact tree's rules are re-stamped after every structural pass rather than only
        // where a row view is born (`didAdd`).
        refreshGroupRules()
    }

    /// Opens the rows that are meant to be open. Idempotent — `expandItem` on a row that is
    /// already open does nothing — so this runs after every structural change and only the rows
    /// that just arrived actually move.
    private func expandStandingRows(animated: Bool, recursively: Bool = false) {
        let wasApplyingStandingExpansion = isApplyingStandingExpansion
        isApplyingStandingExpansion = true
        defer { isApplyingStandingExpansion = wasApplyingStandingExpansion }

        let outline = animated ? outlineView.animator() : outlineView

        // A repository root reopens unless the user folded it away, which is remembered across
        // launches — see `collapsedRepositoryIdentities`. A project can also be a root, when its
        // folder is outside any repository, but its persisted state is handled below; expanding
        // every root here silently reopened those standalone projects on launch.
        let foldedAway = collapsedRepositoryIdentities
        for case let repository as RepoGroupNode in rootNodes {
            if foldedAway.contains(repository.identity) {
                outline.collapseItem(repository)
            } else {
                outline.expandItem(repository)
            }
        }

        for node in allProjectNodes {
            let project = projectStore.project(withID: node.projectID)
            if project?.isExpanded ?? true {
                // The first tree has no transient disclosure choices to preserve. Asking AppKit
                // once per project to expand its descendants avoids hundreds of live row-count
                // mutations and keeps that expansion batched whether or not the host arrived
                // with a live viewport.
                if recursively,
                   collapsedBranchKeys.isEmpty,
                   collapsedRegisteredFactGroupKeys.isEmpty,
                   collapsedSideChatParents.isEmpty {
                    outline.expandItem(node, expandChildren: true)
                    continue
                }
                outline.expandItem(node)
                expandStandingDescendants(of: node, in: outline)
            }
        }
    }

    /// Opens one project's default-open groups after the project itself is visible. AppKit does
    /// not remember an expansion request made beneath a closed ancestor, so this same path runs
    /// both during reload and when the user later opens a project persisted as closed.
    private func expandStandingDescendants(of project: ProjectNode, in outline: NSOutlineView) {
        func expandSideChat(_ session: SessionNode) {
            guard !session.childNodes.isEmpty,
                  !collapsedSideChatParents.contains(session.sessionID)
            else { return }
            outline.expandItem(session)
            for child in session.childNodes {
                expandSideChat(child)
            }
        }

        // Branch groups open with their project; only ones collapsed by hand stay shut.
        for case let branchNode as BranchGroupNode in project.childNodes
        where !collapsedBranchKeys.contains(Self.branchKey(branchNode)) {
            outline.expandItem(branchNode)
        }
        for case let group as RegisteredFactGroupNode in project.childNodes
        where !collapsedRegisteredFactGroupKeys.contains(group.sidebarKey) {
            outline.expandItem(group)
        }

        // Side chats do the same beneath the session they were forked from. Walk the presented
        // tree rather than `sessionNodes`' flat sort order: recent/name ordering can put a
        // descendant before its parent, and AppKit cannot expand an item whose ancestor has not
        // made it into the outline yet.
        for child in project.childNodes {
            if let branch = child as? BranchGroupNode,
               !collapsedBranchKeys.contains(Self.branchKey(branch)) {
                for session in branch.sessionNodes {
                    expandSideChat(session)
                }
            } else if let group = child as? RegisteredFactGroupNode,
                      !collapsedRegisteredFactGroupKeys.contains(group.sidebarKey) {
                for session in group.sessionNodes {
                    expandSideChat(session)
                }
            } else if let session = child as? SessionNode {
                expandSideChat(session)
            }
        }
    }

    /// Draws the outline at the density the setting asks for: the ordinary indented tree, or
    /// the compact one — every row starting at `SidebarDefaults.compactCellLeading`, groups
    /// told apart by vertical spacing and a rule instead of depth.
    ///
    /// Density is presentation, not shape: `SidebarTreeBuilder` never reads it and the nodes
    /// are untouched, which is why this cannot ride `reload()` — the shapes would compare
    /// equal and the refresh would move no frame. The wholesale pass re-lays out every row at
    /// its new frame and height and reopens what should be open; `initial` skips it, because
    /// at setup the first `reload()` has not drawn anything to re-lay out.
    func applyTreeDensity(initial: Bool = false) {
        let compact = NativeSidebarPipelineOptions.current.compactTree
        guard initial || compact != presentedTreeIsCompact else { return }

        presentedTreeIsCompact = compact
        applyOutlineIndentation()

        guard !initial else { return }
        applyStructure(steps: [], wholesale: true)
    }

    /// Fits the list to the width the column currently has — see `SidebarDensity`.
    ///
    /// Runs from every layout pass, so a divider drag tightens the gutters and the depth step
    /// continuously rather than at a threshold. The guard is on the *drawn* metrics, not on the
    /// width: two widths a point apart usually round to the same geometry, and those passes cost
    /// one comparison.
    ///
    /// When they do differ the work is O(rows on screen): a constant on each visible row's two
    /// gutter constraints, and `refitIndentedRows()` for the halves AppKit owns. Nothing is
    /// rebuilt and nothing is reloaded — a wholesale pass per drag frame is exactly what this
    /// route exists to avoid. Rows built later read the new geometry themselves, and are stamped
    /// with the current density as they are dequeued.
    func applyWidthDensity(initial: Bool = false) {
        let width = view.bounds.width
        guard width > 0 else { return }

        let density = SidebarDensity(width: width, floor: densityFloor)
        guard initial || density != presentedDensity else { return }

        presentedDensity = density
        applyOutlineIndentation()

        guard !initial else { return }
        outlineView.enumerateAvailableRowViews { rowView, row in
            // Both halves: the cell's own gutters, and the capsule the row view draws under it.
            (rowView as? SidebarDensityAdopting)?.applySidebarDensity(density)
            let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false)
            (cell as? SidebarDensityAdopting)?.applySidebarDensity(density)
        }
        outlineView.refitIndentedRows()
    }

    /// States the outline's own half of the density: the per-level step of the ordinary tree or
    /// the single edge the compact one flattens to, and how much of the style's trailing padding
    /// the cells take back. Both densities feed it — the setting decides *which* geometry, the
    /// column's width decides how tight it is drawn.
    ///
    /// The reclaim is bounded by this list's own selection capsule: content may move out into the
    /// band the `.inset` style keeps, but not past the shape a selected row fills
    /// (`SidebarDensity.selectionInsetX`, which `SidebarHoverRowView.highlightPath` draws to).
    /// The two close together with the drag, so the clearance between them narrows and never
    /// inverts; `SidebarDefaults.tightTrailingCellReclaim` is measured against the tight end.
    private func applyOutlineIndentation() {
        outlineView.indentationPerLevel = presentedDensity.indentationPerLevel
        outlineView.trailingCellReclaim = presentedDensity.trailingCellReclaim
        // The chevron's press target runs up to where the row's content begins, and no further,
        // so the icon and the title keep selecting the row.
        outlineView.disclosureHitOutsets = .init(
            beforeChevron: SidebarDefaults.disclosureLeadingHitOutset,
            intoCell: presentedDensity.rowLeadingInset
        )
        outlineView.flattenedIndentation = presentedTreeIsCompact
            ? .init(
                cellLeading: SidebarDefaults.compactCellLeading,
                markerLeading: SidebarDefaults.compactMarkerLeading
            )
            : nil
    }

    /// Whether the compact tree draws its rule above this row: a top-level group opening
    /// while another stands above it. The first root has the header band's own hairline
    /// above it, and a second line under that one would read as a mistake.
    private func showsGroupRule(forRow row: Int) -> Bool {
        guard presentedTreeIsCompact,
              let item = outlineView.item(atRow: row) as? NSObject,
              outlineView.parent(forItem: item) == nil
        else { return false }
        return rootNodes.first !== item
    }

    /// Re-answers `showsGroupRule` for every row view the outline currently owns.
    private func refreshGroupRules() {
        let rowViews = instantiatedHoverRowViews.allObjects
        #if DEBUG
        lastGroupRuleRefreshCandidateCount = rowViews.count
        #endif
        for rowView in rowViews {
            let row = outlineView.row(for: rowView)
            guard row >= 0 else { continue }
            rowView.showsGroupRule = showsGroupRule(forRow: row)
            rowView.contentTopInset = contentTopInset(forRow: row)
        }
    }

    // MARK: - One Grid For The Column

    /// How much of a row's height is the break above its content. A heading's row carries the
    /// space before its group, and that space stands **above** it: its content takes the
    /// ordinary row's band at the row's foot, where the outline places the cell and the chevron
    /// and the row view draws the plate. Centred, a project's name sat as far from its own chats
    /// as from the rule over it, and its hover plate swallowed the gap and the rule. A branch
    /// heading is lowered by its own small drop for the same reason.
    private func contentTopInset(forRow row: Int) -> CGFloat {
        guard let item = outlineView.item(atRow: row) else { return 0 }
        if item is BranchGroupNode || item is RegisteredFactGroupNode {
            return SidebarDefaults.branchHeadingContentDrop
        }
        guard item is ProjectNode || item is RepoGroupNode else { return 0 }
        return max(0, outlineView(outlineView, heightOfRowByItem: item) - SidebarDefaults.rowHeight)
    }

    /// Stands the header's and the footer's outer controls on the list's own columns, so the
    /// column reads as one grid from the brand to Settings: the logo and Settings' gear centred
    /// on the marks' column, the wordmark on the titles' column, and the bands' last icons on
    /// the column a chat's status and archive button share. Measured from a top-level row as
    /// the outline places it, so the bands follow the compact tree, the indented one and every
    /// width the divider passes through. O(1), and it moves constraints only when a column did.
    private func alignBandsToListColumns() {
        guard outlineView.numberOfRows > 0 else { return }
        let cell = outlineView.convert(outlineView.frameOfCell(atColumn: 0, row: 0), to: view)
        guard cell.width > 0 else { return }

        let markStart = cell.minX + presentedDensity.rowLeadingInset
        let markCentre = markStart + SidebarRowDefaults.iconSlotWidth / 2
        let textColumn = markStart + SidebarRowDefaults.iconSlotWidth + SidebarRowDefaults.horizontalSpacing
        // A row insets its trailing slot by the gutter less its inline button's own padding
        // (`SessionRowView.trailingSlotInset`); the bands' icons are that same inline control.
        let slotInset = max(0, presentedDensity.rowTrailingInset - hiddenProjectsButton.opticalHorizontalInset)
        let statusCentre = cell.maxX - slotInset - SidebarRowDefaults.trailingSlotSize / 2
        // Spaced as a row's hover pair is, so the bands' second icons stand on the column a
        // project's + and a chat's ⋯ take under the pointer.
        let columns = PaneBandColumns(
            leadingMarkCentre: markCentre,
            trailingCentre: view.bounds.maxX - statusCentre,
            trailingSpacing: SidebarRowDefaults.hoverButtonSpacing
        )
        guard columns != alignedListColumns || textColumn != alignedTextColumn else { return }
        alignedListColumns = columns
        alignedTextColumn = textColumn
        header.alignOuterControls(to: columns)
        footer.alignOuterControls(to: columns)
        brand.alignWordmark(toTextColumn: textColumn, markCentre: markCentre)
    }

    /// Rebuilds all identity and ancestry indexes in one walk whenever the outline's shape
    /// changes. The arrays contain the exact objects handed to `NSOutlineView`.
    private func rebuildNodeIndexes() {
        allProjectNodes.removeAll(keepingCapacity: true)
        projectNodesByID.removeAll(keepingCapacity: true)
        sessionNodesByID.removeAll(keepingCapacity: true)
        projectNodesBySessionID.removeAll(keepingCapacity: true)
        ancestorsBySessionID.removeAll(keepingCapacity: true)
        terminalNodesByID.removeAll(keepingCapacity: true)
        projectNodesByTerminalID.removeAll(keepingCapacity: true)
        ancestorsByTerminalID.removeAll(keepingCapacity: true)
        nodesByKey.removeAll(keepingCapacity: true)

        func walk(
            _ node: NSObject,
            ancestors: [NSObject],
            projectNode: ProjectNode?
        ) {
            if let node = node as? any SidebarOutlineNode {
                nodesByKey[node.sidebarKey] = node
            }

            switch node {
            case let repo as RepoGroupNode:
                for child in repo.projectNodes {
                    walk(child, ancestors: ancestors + [repo], projectNode: nil)
                }

            case let project as ProjectNode:
                allProjectNodes.append(project)
                projectNodesByID[project.projectID] = project
                for child in project.childNodes {
                    walk(child, ancestors: ancestors + [project], projectNode: project)
                }

            case let branch as BranchGroupNode:
                for child in branch.childNodes {
                    walk(child, ancestors: ancestors + [branch], projectNode: projectNode)
                }

            case let group as RegisteredFactGroupNode:
                for child in group.sessionNodes {
                    walk(child, ancestors: ancestors + [group], projectNode: projectNode)
                }

            case let session as SessionNode:
                sessionNodesByID[session.sessionID] = session
                ancestorsBySessionID[session.sessionID] = ancestors
                if let projectNode {
                    projectNodesBySessionID[session.sessionID] = projectNode
                }
                for child in session.childNodes {
                    walk(child, ancestors: ancestors + [session], projectNode: projectNode)
                }

            case let terminal as TerminalNode:
                terminalNodesByID[terminal.terminalID] = terminal
                ancestorsByTerminalID[terminal.terminalID] = ancestors
                if let projectNode {
                    projectNodesByTerminalID[terminal.terminalID] = projectNode
                }

            default:
                break
            }
        }

        for root in rootNodes {
            walk(root, ancestors: [], projectNode: nil)
        }
    }

    /// The branch the project's own row states, so an arriving row can be told apart from one
    /// on a branch the checkout has left.
    private func checkoutBranch(ofProjectWithID projectID: ProjectID) -> String? {
        projectStore.project(withID: projectID).flatMap(SidebarTreeBuilder.checkoutBranch(of:))
    }

    private static func branchKey(_ node: BranchGroupNode) -> String {
        branchKey(projectID: node.projectID, branch: node.branch)
    }

    private static func branchKey(projectID: ProjectID, branch: String) -> String {
        "\(projectID):\(branch)"
    }

    /// Carries a hand-collapsed heading across a branch switch.
    ///
    /// The collapsed set is keyed by name because that is what a heading is called; a group the
    /// user shut stays shut when the checkout it gathers moves, which is the whole point of the
    /// row surviving the switch rather than being replaced by a freshly opened one.
    private func migrateCollapsedBranchKeys(_ renames: [SidebarNodeKey: SidebarNodeKey]) {
        guard !collapsedBranchKeys.isEmpty else { return }

        for (from, to) in renames {
            guard let was = from.branchGroup, let now = to.branchGroup,
                  collapsedBranchKeys.remove(
                      Self.branchKey(projectID: was.projectID, branch: was.branch)
                  ) != nil else { continue }

            collapsedBranchKeys.insert(
                Self.branchKey(projectID: now.projectID, branch: now.branch)
            )
        }
    }

    /// Removes a session and its terminal. Shared by the row's context menu and its hover
    /// `⋯` actions (in `ProjectSidebarSessionActions.swift`), so it lives in the internal
    /// extension both files can reach.
    /// Deleting asks whatever the session is doing, unlike close and archive, which ask only
    /// when there is a running agent to interrupt: those two keep the session, and this one is
    /// the row itself going. It shipped for a long time with no confirmation at all next to a
    /// Close that had one, which read as Delete being the lesser of the two.
    ///
    /// Both callers are an explicit "delete this row" — the row menu and the outline's Remove.
    /// Removing a *project* does not come through here; it discards its sessions itself, under
    /// its own single confirmation, so this cannot ask a second time per session.
    ///
    /// `confirming: false` is the menu's Option alternate, "Delete Session Without Asking": the
    /// held key and the title it produced are the confirmation, so asking again would make the
    /// alternate a second route to the same dialog.
    func removeSession(_ sessionID: SessionID, confirming: Bool = true) {
        guard let session = projectStore.session(withID: sessionID) else { return }

        if confirming {
            let request = Self.deleteConfirmation(
                for: session,
                isRunning: AgentRuntime.shared.isRunning(sessionID: sessionID)
            )
            guard ConfirmationAlert.ask(request) else { return }
        }

        guard projectStore.removeSession(id: sessionID) == .applied else {
            presentToast(ToastRequest(
                message: L10n.format("Couldn’t delete “%@”", session.displayTitle),
                detail: L10n.string(
                    "The project data could not be saved. Its running agent was left alone."
                ),
                identifier: "sidebar.toast.delete.persistence.failed"
            ))
            return
        }
        // Deleting the durable owner is the commitment point. A refused database write must not
        // kill a process whose row and resumable record still stand.
        AgentRuntime.shared.discardDeletedSession(sessionID)
        // `removeSession` posts its project-scoped structural event synchronously. That pass has
        // already removed the row; another reload here rebuilt and refreshed the same list.
        delegate?.projectSidebar(self, didRemoveSession: sessionID)
    }

    /// Built separately from being asked, the same seam the close and archive requests offer.
    ///
    /// It says what survives, because "Delete" alone reads as the conversation going with the
    /// row — and it does not: the agent's own transcript stays on disk and can be imported
    /// again. That is the one thing worth knowing before pressing the button, and it is the
    /// same sentence the archived-session delete already says.
    static func deleteConfirmation(
        for session: AgentSession,
        isRunning: Bool
    ) -> ConfirmationRequest {
        ConfirmationRequest(
            prompt: .deleteSession,
            title: L10n.format("Delete “%@”?", session.displayTitle),
            message: isRunning
                ? L10n.string(
                    "The agent will stop and the session is removed from Threading. The saved "
                        + "conversation on disk is not deleted, so it could still be imported "
                        + "again later."
                )
                : L10n.string(
                    "It is removed from Threading. The saved conversation on disk is not deleted, "
                        + "so it could still be imported again later."
                ),
            confirmTitle: L10n.string("Delete")
        )
    }

    /// Removing a project deletes every chat in it from Threading, and this is where that is
    /// said. It used to say the chats were "removed from the sidebar", which reads as filing
    /// them away — on a row Threading adopted for a worktree, which looks like clutter, that
    /// sentence cost chats nobody meant to delete. A project with no chats keeps the old wording,
    /// which is true for it. Built separately from being asked, like `deleteConfirmation`.
    static func removeProjectConfirmation(
        for project: Project,
        runningCount: Int
    ) -> ConfirmationRequest {
        let deletesChats = !project.sessions.isEmpty
        let message: String
        switch (deletesChats, runningCount > 0) {
        case (true, true):
            message = L10n.format(
                "%lld running chats or terminals will be terminated. Its chats are deleted from "
                    + "Threading, and so are this project's visual baselines. Each agent's "
                    + "transcript stays on disk, so a chat can be imported again.",
                Int64(runningCount)
            )
        case (true, false):
            message = L10n.string(
                "Its chats are deleted from Threading, and so are this project's visual "
                    + "baselines. Each agent's transcript stays on disk, so a chat can be "
                    + "imported again."
            )
        case (false, true):
            message = L10n.format(
                "%lld running chats or terminals will be terminated. Saved conversations are not deleted, but this project's visual baselines are.",
                Int64(runningCount)
            )
        case (false, false):
            message = L10n.string(
                "Its chats and terminals are removed from the sidebar. Saved conversations are not deleted, but this project's visual baselines are."
            )
        }
        return ConfirmationRequest(
            prompt: .removeProject,
            title: deletesChats
                ? L10n.format("Remove “%@” and its chats?", project.name)
                : L10n.format("Remove “%@”?", project.name),
            message: message,
            confirmTitle: L10n.string("Remove")
        )
    }

    /// Prompts for a new name.
    ///
    /// When `allowsEmpty` is set, clearing the field is meaningful — it drops a custom name
    /// so the automatic one applies again — and is passed through rather than ignored.
    ///
    /// That used to be *said*: "Leave empty to follow the agent's own name for the
    /// conversation" was a sentence describing a gesture, in a sheet that had room for the
    /// gesture itself. It is a button now, and only when there is a custom name to drop —
    /// a session already following its agent has nothing to be returned to.
    func promptRename(
        title: String,
        current: String,
        placeholder: String = "",
        allowsEmpty: Bool = false,
        completion: @escaping (String) -> Void
    ) {
        promptForText(
            title: title,
            confirmTitle: "Rename",
            clearTitle: allowsEmpty && !current.isEmpty ? "Use Agent's Name" : nil,
            current: current,
            placeholder: placeholder,
            allowsEmpty: allowsEmpty,
            completion: completion
        )
    }

    /// A one-field modal prompt, shared by every "type a short string" action on these rows —
    /// the renames and the side chat's opening question — so they behave alike.
    func promptForText(
        title: String,
        message: String? = nil,
        confirmTitle: String,
        clearTitle: String? = nil,
        current: String = "",
        placeholder: String = "",
        allowsEmpty: Bool = false,
        completion: @escaping (String) -> Void
    ) {
        let request = TextPromptRequest(
            title: title,
            message: message,
            confirmTitle: confirmTitle,
            clearTitle: clearTitle,
            current: current,
            placeholder: placeholder,
            allowsEmpty: allowsEmpty,
            fieldSize: NSSize(
                width: SidebarDefaults.renameFieldWidth,
                height: SidebarDefaults.renameFieldHeight
            )
        )

        // The clear button answers with the empty string, which is what the callers already
        // read as "drop the custom name" — the field's contents are beside the point.
        // A rename asks for no accelerated affirmative, so `.immediate` cannot arrive — and if
        // one were ever added, what was typed is still what was typed.
        switch TextPromptAlert.ask(request) {
        case .text(let typed), .immediate(let typed): completion(typed)
        case .cleared: completion("")
        case nil: return
        }
    }

    /// Refreshes a single session's row, used for frequent updates such as title changes.
    func refreshRow(sessionID: SessionID) {
        if let parentID = projectStore.session(withID: sessionID)?.subagentParentID,
           let parentNode = sessionNode(for: parentID) {
            let parentRow = outlineView.row(forItem: parentNode)
            if parentRow >= 0 { reconfigureRow(at: parentRow) }
        }
        // Loading raises and activity edges both funnel through here, and the selected
        // session's beam is a fact derived from exactly those two — restated even when the
        // row itself has no live view, because a beam can need clearing after its wearer left.
        defer {
            if sessionID == selectedSessionID { refreshSelectedSessionBeam() }
        }

        guard let node = sessionNode(for: sessionID) else {
            // A chat past the preview has no row of its own, but its disclosure row speaks for
            // its activity — a hidden chat starting work or asking for you changes that line.
            if let disclosure = previewedProjectNode(owningHiddenSessionID: sessionID)?
                .chatDisclosureNode {
                let row = outlineView.row(forItem: disclosure)
                if row >= 0 { reconfigureRow(at: row) }
            }
            return
        }

        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return }

        reconfigureRow(at: row)
        outlineView.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row))
    }

    /// Keeps the activity beam on exactly one row: the selected session's, while that session
    /// is loading or working. Selection is what scopes it — the beam says "the chat you are
    /// looking at is busy", which is also the row whose status mark the pointer most often
    /// covers, since hovering it is how its archive button is reached. Every input funnels
    /// here (selection moves, loading raises, activity edges, the row view's own lifecycle),
    /// and the answer is restated from current truth rather than diffed against events.
    private func refreshSelectedSessionBeam() {
        var wearer: SidebarHoverRowView?
        defer {
            if let activityBeamRow, activityBeamRow !== wearer {
                activityBeamRow.setActivityBeam(workload: .none)
            }
            activityBeamRow = wearer
        }

        guard let sessionID = selectedSessionID,
              loadingState.isLoading(sessionID)
                || AgentRuntime.shared.activity(sessionID: sessionID) == .working,
              let session = projectStore.session(withID: sessionID),
              let node = sessionNode(for: sessionID)
        else { return }

        let row = outlineView.row(forItem: node)
        guard row >= 0,
              let rowView = outlineView.rowView(atRow: row, makeIfNecessary: false)
                  as? SidebarHoverRowView
        else { return }

        // One session's workload, measured by the same rule as the composer's aggregate:
        // the ring escalates to colorful only when *this* chat runs at the top of its
        // provider's ladder. Account discovery behind this is cached, and the beam ignores
        // equal restatements, so title-churn reconfigures cost a lookup and no drawing.
        rowView.setActivityBeam(
            workload: AgentWorkload.measure(workingSessions: [session]) {
                AgentAccountDiscovery.account(for: $0, handle: $1)
            }
        )
        wearer = rowView
    }

    func refreshRow(terminalID: TerminalID) {
        guard let node = terminalNodesByID[terminalID] else { return }
        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return }
        reconfigureRow(at: row)
    }

    /// Re-applies a row's content to the view already on screen.
    ///
    /// `reloadData(forRowIndexes:)` does the same job by handing the row back to the reuse
    /// pool and asking for it again, which loses the one thing a title's morph needs: the
    /// name being replaced, held by the very view that was showing it. A recycled cell
    /// would morph from whichever row it last served.
    ///
    /// A row with no live view needs nothing done — the outline builds it from the store
    /// when it next asks, which is already current.
    private func reconfigureRow(at row: Int) {
        guard let item = outlineView.item(atRow: row),
              let view = outlineView.view(
                  atColumn: 0,
                  row: row,
                  makeIfNecessary: false
              ) as? NSTableCellView
        else { return }

        apply(item, to: view)
    }

    /// Refreshes the project row owning a session, re-reading its branch.
    ///
    /// Agents switch branches, so the row is refreshed when a session stops working — the
    /// moment it is most likely to have just changed — rather than by polling. The branch
    /// itself now shows in the hover popover, whose data the reconfigure refreshes; a grouped
    /// checkout is also named by its branch, so its title follows too.
    func refreshProjectRow(forSessionID sessionID: SessionID) {
        guard let project = projectNodesBySessionID[sessionID] else { return }

        let row = outlineView.row(forItem: project)
        guard row >= 0 else { return }

        reconfigureRow(at: row)
    }

    /// Refreshes row contents without rebuilding, used when running state changes.
    func refreshRows() {
        let visibleRows = outlineView.rows(in: outlineView.visibleRect)
        guard visibleRows.location != NSNotFound, visibleRows.length > 0 else { return }

        let upperBound = min(NSMaxRange(visibleRows), outlineView.numberOfRows)
        for row in visibleRows.location..<upperBound {
            reconfigureRow(at: row)
        }
    }

    /// Removes a row at the archive press edge, before the bounded process stop and optional
    /// provider command finish. Success leaves it absent through the durable `isArchived` flag;
    /// failure drops the presentation filter and rebuilds only its owning project.
    func setArchivePresentationPending(_ pending: Bool, for sessionID: SessionID) {
        guard let projectID = projectStore.project(forSessionID: sessionID)?.id else { return }
        if pending {
            guard optimisticallyArchivedSessionIDs.insert(sessionID).inserted else { return }
            applySessionRemoval(sessionID, from: projectID)
            return
        }

        guard optimisticallyArchivedSessionIDs.remove(sessionID) != nil else { return }
        applyProjectStructureChange(projectID)
    }

    private func refreshVisibleSessionCustomizations(
        changedTargets: Set<ExtensionComponentTarget>?
    ) {
        let visibleRows = outlineView.rows(in: outlineView.visibleRect)
        guard visibleRows.location != NSNotFound, visibleRows.length > 0 else { return }

        let upperBound = min(NSMaxRange(visibleRows), outlineView.numberOfRows)
        for row in visibleRows.location..<upperBound {
            guard let view = outlineView.view(
                atColumn: 0,
                row: row,
                makeIfNecessary: false
            ) as? SessionRowView else { continue }
            view.refreshCustomizations(changedTargets: changedTargets)
        }
    }

    /// Aggregate outline state used by the deterministic sidebar workload. Keeping this seam
    /// here lets the test use the production data source, delegate, row reuse and layout path
    /// without exposing the outline view itself.
    var initialTreeIsMounted: Bool { hasMountedInitialTree }

    /// Whether the no-project prompt paid its construction cost. A populated startup should
    /// never cross this branch; deterministic lifecycle tests keep that scaling rule explicit.
    var emptyStateIsMaterialized: Bool { emptyStateView != nil }

    var outlineRowCount: Int { outlineView.numberOfRows }

    var instantiatedRowCount: Int {
        (0..<outlineView.numberOfRows).reduce(into: 0) { count, row in
            if outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) != nil {
                count += 1
            }
        }
    }

    /// The rows the outline is presenting, top to bottom.
    ///
    /// Beside `outlineRowCount` for the same reason: the outline view stays private, and a test
    /// asking what the list says goes through the production data source and delegate rather
    /// than a parallel model of its own.
    var presentedRowKeys: [SidebarNodeKey] {
        (0..<outlineView.numberOfRows).compactMap {
            (outlineView.item(atRow: $0) as? any SidebarOutlineNode)?.sidebarKey
        }
    }

    /// The disclosure row's press: the next page, the rest, or back to the first page.
    ///
    /// Internal so a test can press the row the way the button does without presenting a window.
    func advanceChatPreview(ofProjectID projectID: ProjectID) {
        guard let disclosure = projectNodesByID[projectID]?.chatDisclosureNode else { return }
        let next = disclosure.preview.nextStage
        if next == .compact {
            chatPreviewStages.removeValue(forKey: projectID)
        } else {
            chatPreviewStages[projectID] = next
        }
        applyProjectStructureChange(projectID)
    }

    /// What a project's disclosure row is offering, or nil when its chats fit the page or the
    /// preview is off. Beside `presentedRowKeys` for the same reason: a test reads the production
    /// node rather than re-deriving the stage.
    func presentedChatPreview(ofProjectID projectID: ProjectID) -> SidebarChatPreview? {
        projectNodesByID[projectID]?.chatDisclosureNode?.preview
    }

    /// Where a row is now, or nil when nothing is showing it.
    func presentedRow(of key: SidebarNodeKey) -> Int? {
        guard let node = nodesByKey[key] else { return nil }
        let row = outlineView.row(forItem: node)
        return row >= 0 ? row : nil
    }

    /// Where a popover about a row points: the row, scrolled into view, while the outline is
    /// showing it, and the sidebar itself when it is not.
    func popoverAnchor(for key: SidebarNodeKey) -> (rect: NSRect, view: NSView, row: Int?) {
        guard let row = presentedRow(of: key) else { return (view.bounds, view, nil) }
        outlineView.scrollRowToVisible(row)
        return (outlineView.rect(ofRow: row), outlineView, row)
    }

    /// The live row view a structural change is happening *to* — where an arriving row's fade
    /// and a displaced row's slide can be watched. Nil for a row the outline has not built.
    func presentedRowView(of key: SidebarNodeKey) -> NSTableRowView? {
        guard let row = presentedRow(of: key) else { return nil }
        return outlineView.rowView(atRow: row, makeIfNecessary: false)
    }

    var selectedSessionID: SessionID? { selectedNode()?.sessionID }
    var selectedTerminalID: TerminalID? { selectedTerminalNode()?.terminalID }

    /// The identity of the row the outline currently selects.
    ///
    /// Reveal is a navigation operation, so its caller needs to know whether the destination
    /// really exists before opening the column or moving keyboard focus into it. Keeping that
    /// answer here also prevents the window controller from reaching through the sidebar's
    /// private outline view and rebuilding node identity from project/session state.
    var selectedRowKey: SidebarNodeKey? {
        let row = outlineView.selectedRow
        guard row >= 0 else { return nil }
        return (outlineView.item(atRow: row) as? any SidebarOutlineNode)?.sidebarKey
    }

    /// Whether keyboard navigation is currently routed to the selected sidebar list.
    var selectionHasKeyboardFocus: Bool {
        outlineView.window?.firstResponder === outlineView
    }

    /// Gives the selected row the keyboard after a reveal.
    ///
    /// A selection is required: focusing an empty outline would move the keyboard without a
    /// destination for its arrows. The window remains the owner of key status; this only moves
    /// its first responder, which is the same operation an ordinary click on a row performs.
    @discardableResult
    func focusSelection() -> Bool {
        guard outlineView.selectedRow >= 0, let window = outlineView.window else { return false }
        scrollSelectionIntoView()
        return window.makeFirstResponder(outlineView)
    }

    func setExpanded(_ expanded: Bool, forProject projectID: ProjectID) {
        guard let node = projectNodesByID[projectID] else { return }
        if expanded {
            outlineView.expandItem(node)
        } else {
            outlineView.collapseItem(node)
        }
    }

    #if DEBUG
    /// Exact pre-virtualization refresh path, retained only in Debug so the opt-in workload can
    /// compare both algorithms against the same warm outline in one process.
    func refreshAllRowsForPerformanceComparison() {
        for row in 0..<outlineView.numberOfRows {
            reconfigureRow(at: row)
        }
    }

    /// Exact pre-index single-row path for the same controlled comparison.
    func refreshRowByScanningForPerformanceComparison(sessionID: SessionID) {
        guard let node = allProjectNodes
            .flatMap(\.sessionNodes)
            .first(where: { $0.sessionID == sessionID })
        else { return }

        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return }

        reconfigureRow(at: row)
        outlineView.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row))
    }
    #endif

    /// Shows or clears a row's spinner for one reason.
    ///
    /// The reason is what makes the spinner endable: whoever raises one lowers the same one,
    /// and a row keeps spinning while any other still holds it. Refreshing just the rows
    /// `SessionLoadingState` reports as changed avoids rebuilding the complete outline during
    /// navigation.
    func setSessionLoading(
        _ isLoading: Bool,
        reason: SessionLoadingState.Reason,
        for sessionID: SessionID
    ) {
        for affectedSessionID in loadingState.set(isLoading, reason: reason, for: sessionID) {
            refreshRow(sessionID: affectedSessionID)
        }
        updateLoadingWatchdog()
    }

    /// Keeps the expiry sweep scheduled exactly while any row is spinning.
    ///
    /// The sweep is the failsafe under the reasons: a raise whose lower gets dropped — a
    /// completion dying with its owner, a callback guarded on a selection that has moved on —
    /// used to spin its row for the rest of the app's life, and nothing on screen said whose
    /// raise it was. Now it ends after `SessionLoadingDefaults.maxHold`, and the journal names
    /// the owner that leaked it.
    private func updateLoadingWatchdog() {
        if loadingState.isEmpty {
            loadingWatchdog?.invalidate()
            loadingWatchdog = nil
            return
        }

        guard loadingWatchdog == nil else { return }

        let timer = Timer.scheduledTimer(
            withTimeInterval: SessionLoadingDefaults.sweepInterval,
            repeats: true
        ) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            MainActor.assumeIsolated { self.sweepExpiredLoadingReasons() }
        }
        timer.tolerance = SessionLoadingDefaults.sweepInterval / 2
        loadingWatchdog = timer
    }

    private func sweepExpiredLoadingReasons() {
        let cutoff = Date().addingTimeInterval(-SessionLoadingDefaults.maxHold)

        for (sessionID, reason) in loadingState.lowerExpired(raisedBefore: cutoff) {
            // An expiry is a raiser that dropped its lower — a bug, and this is its only trace.
            ThreadingLogger.session.error(
                """
                Lowered a loading spinner nobody ended: \(reason.rawValue, privacy: .public) \
                for \(sessionID.uuidString, privacy: .public)
                """
            )
            EventLog.shared.record(.session, "Lowered a loading spinner nobody ended", [
                "session": sessionID.uuidString,
                "reason": reason.rawValue
            ])
            refreshRow(sessionID: sessionID)
        }

        updateLoadingWatchdog()
    }

    /// Selects a project row, which is what puts its composer on screen.
    ///
    /// Starting a session goes through here rather than creating one outright: the composer
    /// is the only place agent, account, model and checkout are actually chosen.
    func select(projectID: ProjectID) {
        guard let node = projectNodesByID[projectID] else { return }

        if let group = outlineView.parent(forItem: node) {
            outlineView.expandItem(group)
        }

        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return }

        suppressSelectionCallback = true
        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        suppressSelectionCallback = false

        cancelPendingSessionPresentation()
        projectStore.selectedSessionID = nil
        delegate?.projectSidebar(self, didSelectProject: projectID)
    }

    /// Selects a session row, optionally without informing the delegate.
    ///
    /// The delegate is invoked directly rather than via the selection notification, which
    /// does not fire when the requested row is already selected.
    /// Shows *where* a session is: selects its row, opening whatever groups hide it, and scrolls
    /// it into view.
    ///
    /// Separate from `select` because it answers a different question. Selecting is how a session
    /// is *opened*, and it tells the delegate so the pane follows. Revealing is for something
    /// already on screen — the toolbar's page tab — where the pane must not change and the only
    /// thing wanted is the row brought into sight.
    func reveal(sessionID: SessionID) {
        select(sessionID: sessionID, notifyDelegate: false)
        scrollSelectionIntoView()
    }

    func reveal(terminalID: TerminalID) {
        select(terminalID: terminalID, notifyDelegate: false)
        scrollSelectionIntoView()
    }

    /// The same, for a project — the row behind an open composer.
    func reveal(projectID: ProjectID) {
        guard let node = projectNodesByID[projectID] else { return }

        if let group = outlineView.parent(forItem: node) {
            outlineView.expandItem(group)
        }

        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return }

        suppressSelectionCallback = true
        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        suppressSelectionCallback = false
        scrollSelectionIntoView()
    }

    private func scrollSelectionIntoView() {
        let row = outlineView.selectedRow
        guard row >= 0 else { return }
        outlineView.scrollRowToVisible(row)
    }

    func select(sessionID: SessionID, notifyDelegate: Bool = true) {
        if !AppSettings.shared.showsHiddenProjects,
           projectStore.project(forSessionID: sessionID)?.isHidden == true,
           projectStore.session(withID: sessionID)?.isArchived == false {
            guard notifyDelegate else { return }
            suppressSelectionCallback = true
            outlineView.deselectAll(nil)
            suppressSelectionCallback = false
            requestSessionPresentation(sessionID, requiresVisibleRow: false)
            return
        }
        guard let node = sessionNode(for: sessionID) ?? revealPreviewedSession(sessionID) else {
            return
        }

        // Expand the whole chain, outermost first, so each level's children are loaded before
        // the next is asked for. The chain used to be spelled out here as repository →
        // project → branch, which missed the level below: a **side chat** hangs off the
        // session it was forked from, so one the user had folded away had no row, and
        // selecting it silently did nothing — including when the request came from a clicked
        // notification, which then left the pane on whatever session it was already showing.
        for ancestor in ancestorsBySessionID[sessionID] ?? [] {
            outlineView.expandItem(ancestor)
        }

        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return }

        suppressSelectionCallback = true
        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        suppressSelectionCallback = false

        guard notifyDelegate else { return }

        requestSessionPresentation(sessionID)
    }

    func select(terminalID: TerminalID, notifyDelegate: Bool = true) {
        guard let node = terminalNodesByID[terminalID] else { return }
        for ancestor in ancestorsByTerminalID[terminalID] ?? [] {
            outlineView.expandItem(ancestor)
        }

        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return }

        suppressSelectionCallback = true
        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        suppressSelectionCallback = false

        cancelPendingSessionPresentation()
        projectStore.selectedSessionID = nil
        if notifyDelegate {
            delegate?.projectSidebar(self, didSelectTerminal: terminalID)
        }
    }

    /// Clears the transient page selection without stopping the session behind it.
    ///
    /// The active-page tab uses this for its close button: closing a view is not deleting a
    /// persisted session and is not stopping an agent that may still be working in the
    /// background. Selecting the row again reopens the same page.
    func clearSelection() {
        suppressSelectionCallback = true
        outlineView.deselectAll(nil)
        suppressSelectionCallback = false
        cancelPendingSessionPresentation()
        projectStore.selectedSessionID = nil
    }

    /// Returns to the event loop before constructing or swapping the session surface. That one
    /// turn lets AppKit paint the selection and start the layer-backed spinner immediately.
    private func requestSessionPresentation(_ sessionID: SessionID, requiresVisibleRow: Bool = true) {
        projectStore.selectedSessionID = sessionID
        setSessionLoading(true, reason: .presentation, for: sessionID)

        selectionRequestGeneration += 1
        let generation = selectionRequestGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }

            // Lowered on **every** path out, including the two that abandon the presentation.
            // A spinner raised for work that then does not happen is the case that left a row
            // spinning for the rest of the app's life, because the only thing that used to
            // clear it was an unrelated git load finishing for whatever session was on screen.
            defer { self.setSessionLoading(false, reason: .presentation, for: sessionID) }

            guard self.selectionRequestGeneration == generation,
                  (requiresVisibleRow
                    ? self.selectedNode()?.sessionID == sessionID
                    : self.projectStore.selectedSessionID == sessionID) else { return }
            self.delegate?.projectSidebar(self, didSelectSession: sessionID)
        }
    }

    private func cancelPendingSessionPresentation() {
        selectionRequestGeneration += 1
        for sessionID in loadingState.loadingSessions {
            setSessionLoading(false, reason: .presentation, for: sessionID)
        }
    }

    /// Swaps the sidebar between the project list and the settings section list, so opening
    /// settings replaces the sidebar rather than adding a second one beside it.
    /// Highlights a settings row, for doors that land on a specific page rather than the
    /// first. A no-op outside settings mode, where there is no list to highlight.
    func selectSettingsPage(id: String) {
        settingsSidebar?.select(id: id)
    }

    /// The cogwheel marks settings by **raising its ink**, not by taking the accent.
    ///
    /// It was accent-tinted, which spends the one colour that means "this wants you" — the
    /// sidebar's attention dot is the same colour — on the fact that a page happens to be open.
    /// The design system already states this for tabs ("a tab's icon takes the label's colour,
    /// never the accent") and the cog is the same kind of thing: a destination, not a summons.
    /// Secondary at rest and label-coloured while it is the page on screen reads as selected
    /// without saying anything is waiting.
    func setSettingsMode(_ on: Bool) {
        isSettingsMode = on

        if on {
            let sidebar = settingsSidebar ?? makeSettingsSidebar()
            sidebar.isHidden = false
            sidebar.select(id: SettingsPages.generalID)
            scrollView.isHidden = true
            setEmptyStateVisible(false)
            // The list's controls go with the list: they add to and arrange the projects,
            // which are not on screen. The band and the brand stay — the brand is the
            // window's signature, not a list control, and a header that vanished took the
            // logo with it.
            addButton.isHidden = true
            arrangeButton.isHidden = true
            settingsButton.contentTintColor = Design.Text.label
            triggersButton.isSelected = false
        } else {
            // The query leaves with the visit that asked it — `SettingsSidebar.resetSearch`
            // says why. Cleared on the way *out* rather than on the way in, so nothing about
            // reopening Settings is spent undoing the last visit.
            settingsSidebar?.resetSearch()
            settingsSidebar?.isHidden = true
            scrollView.isHidden = false
            setEmptyStateVisible(rootNodes.isEmpty)
            addButton.isHidden = false
            arrangeButton.isHidden = false
            settingsButton.contentTintColor = Design.Text.secondary
        }
    }

    func setTriggersMode(_ on: Bool) {
        triggersButton.isSelected = on
        if on, isSettingsMode { setSettingsMode(false) }
        // Automations is a destination of its own, not any row's. A session left selected
        // claimed the pane was still showing it, and clicking that row to go back changed no
        // selection, so no notification fired and the page stayed put.
        if on { clearSelection() }
    }

    func selectAutomations(projectID: ProjectID) {
        guard let project = projectNodesByID[projectID] else { return }
        guard let destination = project.childNodes.first(where: { $0 is ProjectAutomationsNode }) else {
            cancelPendingSessionPresentation()
            projectStore.selectedSessionID = nil
            reveal(projectID: projectID)
            return
        }
        if let group = outlineView.parent(forItem: project) { outlineView.expandItem(group) }
        outlineView.expandItem(project)
        let row = outlineView.row(forItem: destination)
        guard row >= 0 else { return }
        suppressSelectionCallback = true
        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        suppressSelectionCallback = false
        cancelPendingSessionPresentation()
        projectStore.selectedSessionID = nil
        scrollSelectionIntoView()
    }

    private func makeSettingsSidebar() -> SettingsSidebar {
        let sidebar = SettingsSidebar(items: SettingsPages.sidebarItems)
        sidebar.onSelect = { [weak self] pageID in
            guard let self else { return }
            self.delegate?.projectSidebar(self, didSelectSettingsPage: pageID)
        }
        sidebar.onOpenSetting = { [weak self] pageID, anchorTitle in
            guard let self else { return }
            self.delegate?.projectSidebar(
                self,
                didSelectSettingsPage: pageID,
                revealing: anchorTitle
            )
        }
        // Read once as the sidebar is built: availability is a filesystem scan for logins,
        // which a per-keystroke rebuild must not repeat.
        sidebar.isAskAIAvailable = SettingsSearchResearch.provider != nil
        sidebar.onAskAI = { [weak self] query in
            guard let self else { return }
            self.delegate?.projectSidebar(self, askAIAboutSettings: query)
        }
        view.addSubview(sidebar)

        NSLayoutConstraint.activate([
            // Below the header band, which stays on screen in settings mode carrying the
            // brand row.
            sidebar.topAnchor.constraint(
                equalTo: header.bottomAnchor,
                constant: SidebarDefaults.contentTopInset + Design.Spacing.small
            ),
            sidebar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Design.Spacing.medium),
            sidebar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Design.Spacing.medium),
            // Pinned rather than merely bounded: the sidebar's results scroll, so it owns the
            // whole run down to the footer instead of sizing to however few rows survive.
            sidebar.bottomAnchor.constraint(equalTo: footer.topAnchor)
        ])

        settingsSidebar = sidebar
        return sidebar
    }

    private func extensionSettingsDidChange() {
        guard let sidebar = settingsSidebar else { return }
        let previous = sidebar.selectedID
        let selected = previous.flatMap(SettingsPages.page(id:)) == nil
            ? SettingsPages.generalID
            : previous ?? SettingsPages.generalID
        sidebar.rebuild(items: SettingsPages.sidebarItems, selecting: selected)
        if isSettingsMode, selected != previous {
            delegate?.projectSidebar(self, didSelectSettingsPage: selected)
        }
    }

}

// MARK: - Actions & Menus

/// Everything the sidebar does in response to clicks: toolbar-less footer actions, context
/// menu commands, and the per-row hover menu. Split from the class body purely for size.
private extension ProjectSidebarViewController {

    /// The `+` button offers both ways into a project — a folder that exists, or one made on
    /// the spot — and, below the rule, the one place that is not a project at all.
    ///
    /// The separator is doing work: the first two items add a checkout and ask for a folder,
    /// the third adds neither and asks for nothing.
    private func presentAddProjectMenu() {
        presentSidebarMenu(
            [
                .item(ThemedMenuItem(
                    title: L10n.string("Start New Project…"),
                    shortcut: ShortcutOverrideStore.shared.shortcut(
                        forID: AppCommands.ID.newProject
                    ),
                    image: ThemedMenuIcon.symbol("plus"),
                    onChoose: { [weak self] in self?.startNewProjectClicked() }
                )),
                .item(ThemedMenuItem(
                    title: L10n.string("Use an Existing Folder…"),
                    shortcut: ShortcutOverrideStore.shared.shortcut(
                        forID: AppCommands.ID.addProject
                    ),
                    image: ThemedMenuIcon.symbol("folder"),
                    onChoose: { [weak self] in self?.useExistingFolderClicked() }
                )),
                .separator,
                .item(ThemedMenuItem(
                    title: L10n.string("New Scratchpad"),
                    image: ThemedMenuIcon.symbol(SidebarDefaults.scratchpadSymbol),
                    onChoose: { [weak self] in self?.newScratchpadClicked() }
                ))
            ],
            from: addButton
        )
    }

    @objc private func startNewProjectClicked() {
        ProjectFolderPrompt.createNewFolder { [weak self] url in
            self?.addProject(folderURL: url)
        }
    }

    /// Opens the scratchpad, making it on the way if this is the first one.
    ///
    /// No folder prompt and no naming step is the entire point — the scratchpad is where a
    /// thought goes *before* it has somewhere to belong, and a dialog in front of it would put
    /// the ceremony back.
    ///
    /// The provisioning runs here on the main actor, as `ManagedGitWorkspace.provision` does
    /// from the composer: it is a handful of git calls behind an explicit click, and the
    /// alternative is a progress affordance in front of a folder that is usually already there.
    @objc private func newScratchpadClicked() {
        let scratchpad = L10n.string("Scratchpad")
        let folderURL: URL
        do {
            folderURL = try ScratchpadWorkspace.prepare()
        } catch {
            presentProjectNotice(
                (error as? LocalizedError)?.errorDescription ?? error.localizedDescription,
                title: scratchpad
            )
            return
        }

        guard let project = projectStore.ensureScratchpadProject(at: folderURL) else {
            presentProjectNotice(
                L10n.string("The scratchpad could not be saved."),
                title: scratchpad
            )
            return
        }
        reload()
        delegate?.projectSidebar(self, didAddProject: project)
    }

    @objc private func useExistingFolderClicked() {
        ProjectFolderPrompt.chooseExistingFolder { [weak self] url in
            self?.addProject(folderURL: url)
        }
    }

    private func addProject(folderURL: URL) {
        guard let project = projectStore.addProject(folderURL: folderURL) else {
            presentProjectNotice(L10n.string("The project could not be saved."))
            return
        }
        reload()
        delegate?.projectSidebar(self, didAddProject: project)
    }

    @objc private func renameClicked() {
        guard let row = contextRow() else { return }

        if let node = outlineView.item(atRow: row) as? ProjectNode {
            promptRename(
                title: L10n.string("Rename Project"),
                current: projectStore.project(withID: node.projectID)?.name ?? ""
            ) { newName in
                guard self.projectStore.renameProject(id: node.projectID, to: newName).succeeded
                else {
                    self.reload()
                    self.presentProjectNotice(L10n.string("The project data could not be saved."))
                    return
                }
            }
        } else if let node = outlineView.item(atRow: row) as? SessionNode {
            promptToRenameSession(node.sessionID)
        } else if let node = outlineView.item(atRow: row) as? TerminalNode {
            let terminal = projectStore.terminal(withID: node.terminalID)
            promptRename(
                title: L10n.string("Rename Terminal"),
                current: terminal?.customTitle ?? "",
                placeholder: terminal.map { ProjectTerminalTitle.displayTitle(for: $0) }
                    ?? L10n.string("Terminal"),
                allowsEmpty: true
            ) { newTitle in
                guard self.projectStore.renameTerminal(id: node.terminalID, to: newTitle).succeeded
                else {
                    self.reload()
                    self.presentProjectNotice(L10n.string("The project data could not be saved."))
                    return
                }
            }
        }
    }

    @objc private func removeClicked() {
        guard let row = contextRow() else { return }

        if let node = outlineView.item(atRow: row) as? ProjectNode {
            removeProject(node.projectID)
        } else if let node = outlineView.item(atRow: row) as? SessionNode {
            removeSession(node.sessionID)
        } else if let node = outlineView.item(atRow: row) as? TerminalNode {
            closeTerminal(node.terminalID)
        }
    }

    /// `confirming: false` is the menu's Option alternate — see `removeSession(_:confirming:)`.
    private func removeProject(_ projectID: ProjectID, confirming: Bool = true) {
        guard let project = projectStore.project(withID: projectID) else { return }

        if confirming {
            let runningSessionCount = project.sessions.filter {
                AgentRuntime.shared.isRunning(sessionID: $0.id)
            }.count
            let runningTerminalCount = project.terminals.filter {
                ProjectTerminalRuntime.shared.isRunning(terminalID: $0.id)
            }.count
            let request = Self.removeProjectConfirmation(
                for: project,
                runningCount: runningSessionCount + runningTerminalCount
            )
            guard ConfirmationAlert.ask(request) else { return }
        }

        guard projectStore.removeProject(id: projectID) == .applied else {
            reload()
            presentToast(ToastRequest(
                message: L10n.format("Couldn’t remove “%@”", project.name),
                detail: L10n.string(
                    "The project data could not be saved. Its running processes were left alone."
                ),
                identifier: "sidebar.toast.remove-project.persistence.failed"
            ))
            return
        }
        // As with a surface switch, process teardown follows the durable graph mutation. A store
        // refusal leaves every running chat and terminal untouched and still reachable.
        for session in project.sessions {
            AgentRuntime.shared.discardDeletedSession(session.id)
        }
        for terminal in project.terminals {
            RemoteAccessCoordinator.shared.revokeTerminalShares(terminal.id)
        }
        ProjectTerminalRuntime.shared.discard(terminalsIn: project)
        delegate?.projectSidebar(self, didRemoveProject: project)
    }

    private func closeTerminal(_ terminalID: TerminalID) {
        guard projectStore.removeTerminal(id: terminalID) == .applied else {
            reload()
            presentToast(ToastRequest(
                message: L10n.string("Couldn’t close the terminal"),
                detail: L10n.string(
                    "The project data could not be saved. The terminal was left running."
                ),
                identifier: "sidebar.toast.close-terminal.persistence.failed"
            ))
            return
        }
        RemoteAccessCoordinator.shared.revokeTerminalShares(terminalID)
        ProjectTerminalRuntime.shared.discard(terminalID: terminalID)
        delegate?.projectSidebar(self, didCloseTerminal: terminalID)
    }

    @objc private func closeTerminalClicked() {
        guard let terminalID = contextTerminalID() else { return }
        closeTerminal(terminalID)
    }

    @objc private func shareTerminalClicked() {
        guard let terminalID = contextTerminalID() else { return }
        ShareTerminalSheet.run(for: terminalID)
    }

    @objc private func stopSharingTerminalClicked() {
        guard let terminalID = contextTerminalID() else { return }
        RemoteAccessCoordinator.shared.revokeTerminalShares(terminalID)
    }

    /// Opens Storage, which reports every project rather than only this one.
    ///
    /// Reached from a project because that is where the question occurs to someone — but not
    /// scoped to it, since the build output worth finding is usually in a worktree they were
    /// not thinking about.
    @objc private func reclaimDiskSpaceClicked() {
        delegate?.projectSidebar(self, didSelectSettingsPage: SettingsPages.storageID)
    }

    @objc private func revealInFinderClicked() {
        guard let row = contextRow(),
              let node = outlineView.item(atRow: row) as? ProjectNode,
              let project = projectStore.project(withID: node.projectID) else { return }

        NSWorkspace.shared.activateFileViewerSelecting([project.folderURL])
    }

    private func projectsDidChange(_ change: ProjectsDidChange) {
        if !AppSettings.shared.showsHiddenProjects {
            let projectID: ProjectID?
            switch change.sidebarImpact {
            case .projectStructure(let id), .projectRow(let id),
                 .sessionAdded(let id, _), .sessionRemoved(let id, _),
                 .sessionStructure(let id, _), .terminalAdded(let id, _): projectID = id
            case .sessionTitle(let id, _), .sessionRow(let id):
                projectID = projectStore.project(forSessionID: id)?.id
            default: projectID = nil
            }
            if let projectID, projectStore.project(withID: projectID)?.isHidden == true { return }
        }
        switch change.sidebarImpact {
        case .structure, .projectRemoved:
            // Archive, add, remove, reorder, branch and grouping changes add, drop or move rows.
            // `reload` preserves selection and expansion around that structural rebuild.
            reload()
        case .projectStructure(let projectID):
            applyProjectStructureChange(projectID)
        case .projectRow(let projectID):
            refreshRow(projectID: projectID)
        case .sessionAdded(let projectID, let sessionID):
            applySessionAddition(sessionID, to: projectID)
        case .terminalAdded(let projectID, let terminalID):
            applyTerminalAddition(terminalID, to: projectID)
        case .sessionRemoved(let projectID, let sessionID):
            applySessionRemoval(sessionID, from: projectID)
        case .sessionStructure(let projectID, _):
            applyProjectStructureChange(projectID)
        case .sessionTitle(let sessionID, let reorders):
            if reorders { applySessionOrderChange(sessionID) }
            else { refreshRow(sessionID: sessionID) }
        case .sessionRow(let sessionID):
            refreshRow(sessionID: sessionID)
        case .terminalRow(let terminalID):
            refreshRow(terminalID: terminalID)
        }
    }

    // MARK: - Private Methods

    private func selectedNode() -> SessionNode? {
        outlineView.item(atRow: outlineView.selectedRow) as? SessionNode
    }

    private func selectedTerminalNode() -> TerminalNode? {
        outlineView.item(atRow: outlineView.selectedRow) as? TerminalNode
    }

    private func sessionNode(for sessionID: SessionID) -> SessionNode? {
        sessionNodesByID[sessionID]
    }

    // MARK: Chat Preview

    /// The chats no project's preview may cut, whatever its stage: the selected one, so a rebuild
    /// never removes the row it is about to restore the selection to — plus one a caller is about
    /// to select.
    private func sessionIDsToReveal(including extra: SessionID? = nil) -> Set<SessionID> {
        var revealed = Set<SessionID>()
        if let selected = selectedNode()?.sessionID ?? projectStore.selectedSessionID {
            revealed.insert(selected)
        }
        if let extra { revealed.insert(extra) }
        return revealed
    }

    private func chatPreviewStage(for projectID: ProjectID) -> SidebarChatPreviewStage {
        chatPreviewStages[projectID] ?? .compact
    }

    /// Keeps a stage a reveal raised. Without it the chats opened to show a selection would fold
    /// away at the next unrelated rebuild once the selection moved on; only the disclosure row
    /// folds a project back.
    private func recordChatPreviewStage(of projectNode: ProjectNode) {
        guard let stage = projectNode.chatDisclosureNode?.preview.stage,
              stage.rawValue > chatPreviewStage(for: projectNode.projectID).rawValue
        else { return }
        chatPreviewStages[projectNode.projectID] = stage
    }

    /// The presented project whose preview is hiding this chat, or nil when the chat is on a page,
    /// in no presented project, or excluded for another reason (archived, snoozed).
    private func previewedProjectNode(owningHiddenSessionID sessionID: SessionID) -> ProjectNode? {
        guard let projectID = projectStore.project(forSessionID: sessionID)?.id,
              let projectNode = projectNodesByID[projectID],
              projectNode.chatDisclosureNode?.preview.hiddenSessionIDs.contains(sessionID) == true
        else { return nil }
        return projectNode
    }

    /// Opens a project's preview just far enough to show one chat, for a caller selecting a chat
    /// past it — a notification, search, or the window restoring its last session.
    private func revealPreviewedSession(_ sessionID: SessionID) -> SessionNode? {
        guard let projectNode = previewedProjectNode(owningHiddenSessionID: sessionID) else {
            return nil
        }
        let optionValues = NativeSidebarPipelineOptions.current
        let factSnapshot = registeredFactSnapshot(for: optionValues)
        presentedFactSnapshot = factSnapshot
        applyProjectStructureChange(
            projectNode.projectID,
            optionValues: optionValues,
            factSnapshot: factSnapshot,
            revealing: sessionID
        )
        return sessionNode(for: sessionID)
    }

    /// Hands a rebuild's disclosure content to the rows on screen when the tree kept its shape —
    /// a chat arriving or leaving past the page changes the row's words, not the rows. Bounded by
    /// the projects, since a disclosure row is always its project's last child.
    private func adoptChatDisclosureContent(from rebuilt: [NSObject]) {
        let noSubstitution = SidebarNodeSubstitution(nodesByRebuilt: [:])
        for root in rebuilt {
            let projects = (root as? RepoGroupNode)?.projectNodes
                ?? [root as? ProjectNode].compactMap { $0 }
            for project in projects {
                guard let rebuiltDisclosure = project.chatDisclosureNode,
                      let presented = nodesByKey[rebuiltDisclosure.sidebarKey]
                          as? ChatDisclosureNode
                else { continue }
                presented.adoptContent(of: rebuiltDisclosure, substituting: noSubstitution)
            }
        }
    }

    /// What the chats past a preview are doing that the user would want to know about.
    ///
    /// Walks the running sessions rather than the hidden ones: a chat with no process is dormant
    /// by definition, so the live set is the whole answer, and it is bounded by process retention
    /// where a project's hidden chats are not bounded at all.
    private func hiddenChatActivity(
        of preview: SidebarChatPreview
    ) -> SidebarChatDisclosureRowView.HiddenActivity {
        var activity = SidebarChatDisclosureRowView.HiddenActivity()
        let runtime = AgentRuntime.shared
        for sessionID in runtime.runningSessionIDs
        where preview.hiddenSessionIDs.contains(sessionID) {
            switch runtime.activity(sessionID: sessionID) {
            case .needsAttention, .awaitingUser, .limitReached:
                activity.attentionCount += 1
            case .working:
                activity.workingCount += 1
            case .dormant, .idle, .readyWithBackgroundWork:
                break
            }
        }
        return activity
    }

    /// The row a context menu action applies to: a hover button's pinned row, else the
    /// clicked row, else the selected row.
    private func contextRow() -> Int? {
        if let overrideContextRow { return overrideContextRow }
        let clicked = outlineView.clickedRow
        let row = clicked >= 0 ? clicked : outlineView.selectedRow
        return row >= 0 ? row : nil
    }

    /// The session a context menu action applies to, when one was clicked.
    ///
    /// Internal rather than private: the theme menu is built in `ProjectSidebarThemeMenu` and
    /// serves the right-click menu as well as the row's `⋯` button.
    func contextSessionID() -> SessionID? {
        guard let row = contextRow(),
              let node = outlineView.item(atRow: row) as? SessionNode else { return nil }
        return node.sessionID
    }

    func contextTerminalID() -> TerminalID? {
        guard let row = contextRow(),
              let node = outlineView.item(atRow: row) as? TerminalNode else { return nil }
        return node.terminalID
    }

    /// The project a context menu action applies to, whether a project or session was clicked.
    func contextProjectID() -> ProjectID? {
        guard let row = contextRow() else { return nil }

        if let node = outlineView.item(atRow: row) as? ProjectNode {
            return node.projectID
        }
        if let node = outlineView.item(atRow: row) as? BranchGroupNode {
            return node.projectID
        }
        if let node = outlineView.item(atRow: row) as? RegisteredFactGroupNode {
            return node.projectID
        }
        // A repository is not a place a chat can run — a checkout is — so a root row answers
        // with the checkout that stands for it. See `RepoGroupNode.representativeProjectID`.
        if let node = outlineView.item(atRow: row) as? RepoGroupNode {
            return node.representativeProjectID
        }
        if let node = outlineView.item(atRow: row) as? SessionNode {
            return projectNodesBySessionID[node.sessionID]?.projectID
        }
        if let node = outlineView.item(atRow: row) as? TerminalNode {
            return projectNodesByTerminalID[node.terminalID]?.projectID
        }
        return nil
    }

    // MARK: - Project Actions

    /// The `+` button: the project's new-session choices, split out from its `⋯` menu.
    /// The `⋯` button: everything a project offers but starting a session.
    private func showProjectActions(for projectID: ProjectID, from anchor: NSView) {
        guard let row = projectRow(for: projectID) else { return }
        presentSidebarMenu(projectMenuEntries(row: row), from: anchor)
    }

    /// What a project's `+` can make, offered on its press. The press used to make a chat
    /// directly with this menu on the secondary click, but selecting the row already puts the
    /// composer on screen — the press duplicated a click the pointer was one row-height from,
    /// while hiding the terminal behind a gesture nothing advertised.
    @discardableResult
    private func showProjectCreationMenu(
        for projectID: ProjectID,
        from source: NSView,
        anchor: ThemedMenuAnchor = .control
    ) -> Bool {
        guard let row = projectRow(for: projectID) else { return false }
        return presentSidebarMenu(
            creationEntries(pinnedTo: row),
            from: source,
            anchor: anchor
        )
    }

    /// The repository root's `+`: the same three things a checkout can start, run in the
    /// checkout that stands for the repository, and then the one act only a repository can
    /// perform.
    ///
    /// `New Worktree…` belongs here and nowhere else in the sidebar. It makes a *sibling* of
    /// every row under this one, so offering it from a checkout would have it read as something
    /// that happens inside that checkout; and it closes the list rather than opening it because
    /// it is the row that both makes a place and goes there — the same reasoning, and the same
    /// position, the composer's location menu already uses.
    @discardableResult
    private func showRepositoryCreationMenu(
        for identity: String,
        checkout projectID: ProjectID,
        from source: NSView,
        anchor: ThemedMenuAnchor = .control
    ) -> Bool {
        guard let node = nodesByKey[.repository(identity)] else { return false }
        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return false }

        return presentSidebarMenu(
            creationEntries(pinnedTo: row) + [
                .separator,
                .item(ThemedMenuItem(
                    title: L10n.string("New Worktree…"),
                    image: ThemedMenuIcon.symbol("arrow.branch"),
                    onChoose: pinnedAction(row) { $0.createWorktree(from: projectID) }
                ))
            ],
            from: source,
            anchor: anchor
        )
    }

    /// What a `+` offers wherever it appears, bound to the row it was pressed on.
    private func creationEntries(pinnedTo row: Int) -> [ThemedMenuEntry] {
        [
            .item(ThemedMenuItem(
                title: L10n.string("New Chat…"),
                shortcut: ShortcutOverrideStore.shared.shortcut(
                    forID: AppCommands.ID.newSession
                ),
                image: ThemedMenuIcon.symbol("bubble.left"),
                onChoose: pinnedAction(row) { $0.newProjectChatClicked() }
            )),
            .item(ThemedMenuItem(
                title: L10n.string("New Manager…"),
                shortcut: ShortcutOverrideStore.shared.shortcut(
                    forID: AppCommands.ID.newManager
                ),
                image: ThemedMenuIcon.symbol("person.3"),
                onChoose: pinnedAction(row) { $0.newProjectManagerClicked() }
            )),
            .item(ThemedMenuItem(
                title: L10n.string("New Terminal"),
                image: ThemedMenuIcon.symbol("terminal"),
                onChoose: pinnedAction(row) { $0.newProjectTerminalClicked() }
            ))
        ]
    }

    /// Makes a worktree of `projectID`'s repository and adds it, so the new checkout appears
    /// under the same root as the one it was made from.
    ///
    /// The checkout is only where git is *run*: a worktree is added to the repository, and
    /// `GitWorktree` needs some checkout of it to run in. Which one makes no difference to the
    /// result, which is why the root can hand it the representative.
    private func createWorktree(from projectID: ProjectID) {
        guard let project = projectStore.project(withID: projectID),
              let created = WorktreeCreation.requestWorktree(from: project),
              let added = projectStore.addProject(folderURL: created) else { return }

        reload()
        select(projectID: added.id)
    }

    private func projectRow(for projectID: ProjectID) -> Int? {
        guard let node = projectNodesByID[projectID] else { return nil }
        let row = outlineView.row(forItem: node)
        return row >= 0 ? row : nil
    }

    /// Reconfigures one project's visible row from the store. A project rename or icon change
    /// cannot alter its descendants, so rebuilding their nodes would make Enter scale with every
    /// conversation nested below the edited row.
    private func refreshRow(projectID: ProjectID) {
        guard let row = projectRow(for: projectID) else { return }
        reconfigureRow(at: row)
        outlineView.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row))
    }

    @objc private func newProjectChatClicked() {
        guard let projectID = contextProjectID() else { return }
        select(projectID: projectID)
    }

    @objc private func newProjectManagerClicked() {
        guard let projectID = contextProjectID() else { return }
        delegate?.projectSidebar(self, newManagerIn: projectID)
    }

    @objc private func newProjectTerminalClicked() {
        guard let projectID = contextProjectID(),
              let terminal = projectStore.addTerminal(to: projectID) else { return }
        select(terminalID: terminal.id)
    }

    private func showTerminalActions(for terminalID: TerminalID, from anchor: NSView) {
        guard let node = terminalNodesByID[terminalID] else { return }
        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return }

        presentSidebarMenu(terminalMenuEntries(for: terminalID, row: row), from: anchor)
    }

    // MARK: - Branch Grouping Options

    /// The menu behind a branch heading's hover gear: the grouping rules — the settings
    /// that govern the row it hangs from — and the door to the rest of Settings.
    private func showBranchGroupingOptions(from anchor: NSView) {
        let optionValues = NativeSidebarPipelineOptions.current
        presentSidebarMenu(
            [
                branchGroupingEntry(optionValues),
                loneBranchHeadingsEntry(optionValues),
                .separator,
                .item(ThemedMenuItem(
                    title: L10n.string("All Settings…"),
                    onChoose: { [weak self] in self?.settingsClicked() }
                ))
            ],
            from: anchor
        )
    }

    /// The menu behind the header's arrangement control: how the list groups, then how it
    /// orders. Rebuilt on every open so the checks always say what is currently true.
    private func showArrangementOptions() {
        presentSidebarMenu(arrangementMenuEntries(), from: arrangeButton)
    }

    private func snoozedSessionsEntry() -> ThemedMenuEntry {
        .item(ThemedMenuItem(
            title: L10n.string("Snoozed Sessions"),
            isSelected: sessionVisibility == .snoozed,
            onChoose: { [weak self] in self?.toggleSnoozedSessionsClicked() }
        ))
    }

    /// The grouping toggle, its check showing the current state.
    private func branchGroupingEntry(
        _ optionValues: NativeSidebarPipelineOptionValues
    ) -> ThemedMenuEntry {
        .item(ThemedMenuItem(
            title: L10n.string("Group Sessions by Branch"),
            shortcut: ShortcutOverrideStore.shared.shortcut(forID: AppCommands.ID.groupByBranch),
            isSelected: optionValues.groupByFact == nil && optionValues.branchGrouping,
            onChoose: { [weak self] in self?.toggleBranchGroupingClicked() }
        ))
    }

    /// The lone-branch refinement, disabled while grouping is off — it refines the grouping
    /// rule, so without grouping there is nothing for it to say.
    private func loneBranchHeadingsEntry(
        _ optionValues: NativeSidebarPipelineOptionValues
    ) -> ThemedMenuEntry {
        .item(ThemedMenuItem(
            title: L10n.string("Headings for Lone Branches"),
            shortcut: ShortcutOverrideStore.shared.shortcut(forID: AppCommands.ID.loneBranchHeadings),
            isSelected: optionValues.loneBranchHeadings,
            isEnabled: optionValues.groupByFact == nil && optionValues.branchGrouping,
            onChoose: { [weak self] in self?.toggleLoneBranchHeadingsClicked() }
        ))
    }

    private func groupByEntry(
        _ option: ExtensionWorkspaceNavigatorRegisteredFactOption,
        optionValues: NativeSidebarPipelineOptionValues
    ) -> ThemedMenuEntry {
        let selectedKey = optionValues.groupByFact
        let choices = registeredFactChoicesProvider(.groupable, selectedKey)
        let selectedChoice = selectedKey.flatMap { key in
            choices.first { $0.key == key }
        }
        let subtitle: String = switch selectedChoice {
        case .available(let definition): definition.displayName
        case .unavailable(let key): workspaceNavigatorUnavailableFactTitle(key)
        case nil: optionValues.branchGrouping ? L10n.string("Branch") : L10n.string("None")
        }

        var submenu: [ThemedMenuEntry] = [
            .item(ThemedMenuItem(
                title: L10n.string("None"),
                isSelected: selectedKey == nil && !optionValues.branchGrouping,
                onChoose: { [weak self] in self?.groupByNoneChosen() }
            )),
            .item(ThemedMenuItem(
                title: L10n.string("Branch"),
                isSelected: selectedKey == nil && optionValues.branchGrouping,
                onChoose: { [weak self] in self?.groupByBranchChosen() }
            )),
        ]
        if !choices.isEmpty {
            submenu.append(.separator)
            submenu.append(contentsOf: workspaceNavigatorRegisteredFactChoiceEntries(
                selectedKey: selectedKey,
                choices: choices,
                includesNone: false,
                onSelect: { [weak self] key in self?.registeredGroupFactChosen(key) }
            ))
        }
        return .item(ThemedMenuItem(
            title: option.title,
            subtitle: subtitle,
            submenu: submenu
        ))
    }

    private func sortByEntry(
        _ option: ExtensionWorkspaceNavigatorRegisteredFactOption,
        optionValues: NativeSidebarPipelineOptionValues
    ) -> ThemedMenuEntry {
        let selectedKey = optionValues.sortByFact
        let choices = registeredFactChoicesProvider(.sortable, selectedKey)
        let selectedChoice = selectedKey.flatMap { key in
            choices.first { $0.key == key }
        }
        let subtitle: String = switch selectedChoice {
        case .available(let definition): definition.displayName
        case .unavailable(let key): workspaceNavigatorUnavailableFactTitle(key)
        case nil: optionValues.sessionOrder.menuTitle
        }

        var submenu = SidebarSessionOrder.allCases.map { order in
            orderEntry(order, optionValues: optionValues)
        }
        if !choices.isEmpty {
            submenu.append(.separator)
            submenu.append(contentsOf: workspaceNavigatorRegisteredFactChoiceEntries(
                selectedKey: selectedKey,
                choices: choices,
                includesNone: false,
                onSelect: { [weak self] key in self?.registeredSortFactChosen(key) }
            ))
        }
        return .item(ThemedMenuItem(
            title: option.title,
            subtitle: subtitle,
            submenu: submenu
        ))
    }

    /// The compact tree, in the menu that owns how the list presents itself. Grouped with the
    /// grouping toggles rather than the orders: all three say what the tree *is*, where an
    /// order says what comes first.
    private func compactTreeEntry(
        _ optionValues: NativeSidebarPipelineOptionValues
    ) -> ThemedMenuEntry {
        .item(ThemedMenuItem(
            title: L10n.string("Compact Tree"),
            shortcut: ShortcutOverrideStore.shared.shortcut(forID: AppCommands.ID.compactTree),
            isSelected: optionValues.compactTree,
            onChoose: { [weak self] in self?.toggleCompactTreeClicked() }
        ))
    }

    /// The chat preview, beside the compact tree: both decide how much of the list is drawn
    /// rather than what comes first.
    private func chatPreviewEntry(
        _ optionValues: NativeSidebarPipelineOptionValues
    ) -> ThemedMenuEntry {
        .item(ThemedMenuItem(
            title: L10n.string("Show Five Chats per Project"),
            shortcut: ShortcutOverrideStore.shared.shortcut(forID: AppCommands.ID.chatPreview),
            isSelected: optionValues.chatPreview,
            onChoose: { NativeSidebarPipelineOptions.toggleChatPreview() }
        ))
    }

    /// One order as a checkable row; the chosen one carries the check.
    private func orderEntry(
        _ order: SidebarSessionOrder,
        optionValues: NativeSidebarPipelineOptionValues
    ) -> ThemedMenuEntry {
        .item(ThemedMenuItem(
            title: order.menuTitle,
            isSelected: optionValues.sortByFact == nil && optionValues.sessionOrder == order,
            onChoose: { [weak self] in self?.sessionOrderChosen(order) }
        ))
    }

    /// One direction as a checkable row, worded for the order it applies to — a second radio
    /// group under the orders rather than a modifier on each of them, so three sorts stay three
    /// rows instead of six. The wording follows the chosen order because "Descending" describes
    /// a comparator, not a list of sessions.
    private func directionEntry(
        isReversed: Bool,
        optionValues: NativeSidebarPipelineOptionValues
    ) -> ThemedMenuEntry {
        let order = optionValues.sessionOrder
        let title = if optionValues.sortByFact != nil {
            isReversed ? L10n.string("Descending") : L10n.string("Ascending")
        } else {
            isReversed ? order.reversedDirectionTitle : order.naturalDirectionTitle
        }
        return .item(ThemedMenuItem(
            title: title,
            isSelected: optionValues.sessionOrderReversed == isReversed,
            onChoose: { [weak self] in self?.sessionOrderDirectionChosen(isReversed) }
        ))
    }

    @objc private func toggleBranchGroupingClicked() {
        let hadRegisteredGroup = NativeSidebarPipelineOptions.current.groupByFact != nil
        if hadRegisteredGroup {
            NativeSidebarPipelineOptions.setBranchGrouping(true)
            NativeSidebarPipelineOptions.setRegisteredFactSelection(nil, for: .groupByFact)
        } else {
            NativeSidebarPipelineOptions.toggleBranchGrouping()
            // The sidebar rebuilds its tree on this, which is what adds or removes the level.
            NotificationCenter.default.post(ProjectsDidChange())
        }
    }

    @objc private func toggleSnoozedSessionsClicked() {
        sessionVisibility = sessionVisibility == .snoozed ? .attention : .snoozed
        reload()
    }

    @objc private func toggleLoneBranchHeadingsClicked() {
        NativeSidebarPipelineOptions.toggleLoneBranchHeadings()
        NotificationCenter.default.post(ProjectsDidChange())
    }

    @objc private func toggleCompactTreeClicked() {
        // No `ProjectsDidChange`: the tree's shape is unchanged, so that route would answer
        // with a content refresh that moves no frame. The setter's own settings event reaches
        // `applyTreeDensity`, here and in every other window.
        NativeSidebarPipelineOptions.toggleCompactTree()
    }

    private func sessionOrderChosen(_ order: SidebarSessionOrder) {
        NativeSidebarPipelineOptions.chooseSessionOrder(order)
    }

    private func groupByNoneChosen() {
        let hadRegisteredGroup = NativeSidebarPipelineOptions.current.groupByFact != nil
        NativeSidebarPipelineOptions.setBranchGrouping(false)
        NativeSidebarPipelineOptions.setRegisteredFactSelection(nil, for: .groupByFact)
        if !hadRegisteredGroup { NotificationCenter.default.post(ProjectsDidChange()) }
    }

    private func groupByBranchChosen() {
        let hadRegisteredGroup = NativeSidebarPipelineOptions.current.groupByFact != nil
        NativeSidebarPipelineOptions.setBranchGrouping(true)
        NativeSidebarPipelineOptions.setRegisteredFactSelection(nil, for: .groupByFact)
        if !hadRegisteredGroup { NotificationCenter.default.post(ProjectsDidChange()) }
    }

    private func registeredGroupFactChosen(_ key: ExtensionFactKey?) {
        guard let key else { return }
        NativeSidebarPipelineOptions.setRegisteredFactSelection(key, for: .groupByFact)
    }

    private func registeredSortFactChosen(_ key: ExtensionFactKey?) {
        guard let key else { return }
        guard NativeSidebarPipelineOptions.current.sortByFact != key else { return }
        NativeSidebarPipelineOptions.setSessionOrderReversed(false)
        NativeSidebarPipelineOptions.setRegisteredFactSelection(key, for: .sortByFact)
    }

    private func sessionOrderDirectionChosen(_ isReversed: Bool) {
        NativeSidebarPipelineOptions.chooseSessionOrderReversed(isReversed)
    }
}

// MARK: - NSOutlineViewDataSource

extension ProjectSidebarViewController: NSOutlineViewDataSource {

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let item else { return rootNodes.count }
        return (item as? any SidebarOutlineNode)?.sidebarOutlineChildCount ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let item else { return rootNodes[index] }
        guard let node = item as? any SidebarOutlineNode else { return rootNodes[index] }
        return node.sidebarOutlineChild(at: index)
    }

    /// A session is expandable only once something was forked from it, so the disclosure
    /// triangle appears on the few rows that have side chats rather than on every row.
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        if let session = item as? SessionNode { return !session.childNodes.isEmpty }
        return item is ProjectNode
            || item is RepoGroupNode
            || item is BranchGroupNode
            || item is RegisteredFactGroupNode
    }

    // Drag and drop lives in `ProjectSidebarDragDrop.swift`, split purely for size.
}

// MARK: - NSOutlineViewDelegate

extension ProjectSidebarViewController: NSOutlineViewDelegate {

    /// Reuses a cell of the given type, creating it on first use.
    ///
    /// Every cell leaves here at the density the column is currently drawn at, whether it was
    /// just made or has been sitting in the reuse pool since before the last drag — a row that
    /// scrolls in has no other moment to learn how wide its column is.
    private func dequeueCell<Cell: NSTableCellView>(
        _ identifier: NSUserInterfaceItemIdentifier,
        make: () -> Cell
    ) -> Cell {
        let cell = outlineView.makeView(withIdentifier: identifier, owner: self) as? Cell
            ?? {
                let made = make()
                made.identifier = identifier
                return made
            }()
        (cell as? SidebarDensityAdopting)?.applySidebarDensity(presentedDensity)
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        if item is RepoGroupNode || item is ProjectNode {
            let identifier = item is RepoGroupNode
                ? SidebarIdentifiers.repoCell
                : SidebarIdentifiers.projectCell
            let cell = dequeueCell(identifier) { ProjectRowView() }
            return apply(item, to: cell) ? cell : nil
        }

        if let node = item as? ProjectAutomationsNode {
            let cell = dequeueCell(NSUserInterfaceItemIdentifier("ProjectAutomationsCell")) { ProjectRowView() }
            cell.configureAsBranch(named: L10n.string("Automations"), collapsedSessionCount: node.count)
            cell.onHoverAction = nil
            cell.setAccessibilityIdentifier("project.automations.\(node.projectID.uuidString)")
            return cell
        }
        if item is BranchGroupNode {
            let cell = dequeueCell(SidebarIdentifiers.branchCell) { ProjectRowView() }
            return apply(item, to: cell) ? cell : nil
        }

        if item is RegisteredFactGroupNode {
            let cell = dequeueCell(SidebarIdentifiers.branchCell) { ProjectRowView() }
            return apply(item, to: cell) ? cell : nil
        }

        if item is SessionNode {
            let cell = dequeueCell(SidebarIdentifiers.sessionCell) { SessionRowView() }
            return apply(item, to: cell) ? cell : nil
        }

        if item is TerminalNode {
            let cell = dequeueCell(SidebarIdentifiers.terminalCell) { ProjectTerminalRowView() }
            return apply(item, to: cell) ? cell : nil
        }

        if item is ChatDisclosureNode {
            let cell = dequeueCell(SidebarIdentifiers.chatDisclosureCell) {
                SidebarChatDisclosureRowView()
            }
            return apply(item, to: cell) ? cell : nil
        }

        return nil
    }

    /// Fills a row view from its node, reading current state from the stores.
    ///
    /// Split out of `viewFor` so a row already on screen can be brought up to date without
    /// being handed back to the reuse pool first — see `reconfigureRow(at:)`. Returns false
    /// for a node whose record has gone, which is the outline asking about something the
    /// store has already dropped.
    @discardableResult
    private func apply(_ item: Any, to view: NSTableCellView) -> Bool {
        if let groupNode = item as? RepoGroupNode, let cell = view as? ProjectRowView {
            // A collapsed repository says how many checkouts it is hiding, the same promise a
            // collapsed project makes about its chats.
            let hiddenCheckouts = outlineView.isItemExpanded(groupNode)
                ? 0
                : groupNode.projectNodes.count

            cell.configureAsRepository(
                named: groupNode.name,
                count: hiddenCheckouts,
                representing: groupNode.representativeProjectID
                    .flatMap { projectStore.project(withID: $0) }
            )
            cell.onCreateMenuAction = { [weak self] projectID, anchor, menuAnchor in
                self?.showRepositoryCreationMenu(
                    for: groupNode.identity,
                    checkout: projectID,
                    from: anchor,
                    anchor: menuAnchor
                ) ?? false
            }
            return true
        }

        if let projectNode = item as? ProjectNode, let cell = view as? ProjectRowView {
            guard let project = projectStore.project(withID: projectNode.projectID) else {
                return false
            }

            // Inside a group the repository name is already above, so the checkout is
            // identified by its branch instead of repeating the folder name.
            let isGrouped = outlineView.parent(forItem: projectNode) is RepoGroupNode

            // A collapsed project says how many sessions it is hiding; expanded, the
            // sessions speak for themselves.
            let hiddenItems = outlineView.isItemExpanded(projectNode)
                ? 0
                : projectNode.sessionNodes.count + projectNode.terminalNodes.count

            cell.configure(
                with: project,
                style: isGrouped ? .checkout : .standalone,
                collapsedSessionCount: hiddenItems,
                // Summarised here, from *this* sidebar's store: a row must not reach for the
                // singleton to answer a question about the records it was handed.
                conduct: RowConductSummary.forProject(project),
                executionHost: project.executionHost?.destination,
                hostAvailability: project.executionHost.map { RemoteExecutionHosts.shared.availability(for: $0.sshDestination) }
                    ?? RemoteHostAvailabilityCheck()
            )
            cell.onHoverAction = { [weak self] anchor in
                self?.showProjectActions(for: projectNode.projectID, from: anchor)
            }
            cell.onCreateMenuAction = { [weak self] projectID, anchor, menuAnchor in
                self?.showProjectCreationMenu(
                    for: projectID,
                    from: anchor,
                    anchor: menuAnchor
                ) ?? false
            }
            return true
        }

        if let node = item as? ProjectAutomationsNode, let cell = view as? ProjectRowView {
            cell.configureAsBranch(named: L10n.string("Automations"), collapsedSessionCount: node.count)
            cell.onHoverAction = nil
            cell.setAccessibilityIdentifier("project.automations.\(node.projectID.uuidString)")
            return true
        }

        if let branchNode = item as? BranchGroupNode, let cell = view as? ProjectRowView {
            let hiddenItems = outlineView.isItemExpanded(branchNode)
                ? 0
                : branchNode.childNodes.count

            cell.configureAsBranch(
                named: branchNode.branch,
                collapsedSessionCount: hiddenItems
            )
            cell.onHoverAction = { [weak self] anchor in
                self?.showBranchGroupingOptions(from: anchor)
            }
            return true
        }

        if let group = item as? RegisteredFactGroupNode,
           let cell = view as? ProjectRowView {
            let hiddenItems = outlineView.isItemExpanded(group) ? 0 : group.sessionNodes.count
            cell.configureAsFactGroup(
                named: group.title,
                collapsedSessionCount: hiddenItems
            )
            cell.onHoverAction = nil
            return true
        }


        if let terminalNode = item as? TerminalNode,
           let cell = view as? ProjectTerminalRowView {
            guard let terminal = projectStore.terminal(withID: terminalNode.terminalID) else {
                return false
            }
            cell.configure(
                with: terminal,
                running: ProjectTerminalRuntime.shared.isRunning(terminalID: terminal.id),
                busy: ProjectTerminalRuntime.shared.isBusy(terminalID: terminal.id),
                projectRoot: terminalNode.projectFolderPath
            )
            cell.onAction = { [weak self] terminalID, anchor in
                self?.showTerminalActions(for: terminalID, from: anchor)
            }
            return true
        }

        if let disclosure = item as? ChatDisclosureNode,
           let cell = view as? SidebarChatDisclosureRowView {
            guard let project = projectStore.project(withID: disclosure.projectID) else {
                return false
            }
            let projectID = disclosure.projectID
            cell.configure(
                with: disclosure.preview,
                hiddenActivity: hiddenChatActivity(of: disclosure.preview),
                projectName: project.name
            )
            cell.onPress = { [weak self] in
                self?.advanceChatPreview(ofProjectID: projectID)
            }
            return true
        }

        if let sessionNode = item as? SessionNode, let cell = view as? SessionRowView {
            guard let session = projectStore.session(withID: sessionNode.sessionID) else {
                return false
            }

            let scheduledStart = scheduledMessageStore.scheduledStart(for: session.id)
            cell.configure(
                with: session,
                activity: AgentRuntime.shared.activity(sessionID: sessionNode.sessionID),
                isLoading: loadingState.isLoading(sessionNode.sessionID),
                conduct: RowConductSummary.forSession(session, in: projectStore),
                executionHost: projectStore.project(forSessionID: session.id)?.executionHost?.destination,
                isScheduledStart: scheduledStart != nil,
                subagentParentTitle: session.subagentParentID.flatMap {
                    projectStore.session(withID: $0)?.displayTitle
                },
                subagentIsLastChild: (outlineView.parent(forItem: sessionNode) as? SessionNode).map {
                    $0.childNodes.last?.sessionID == session.id
                }
            )
            // Admission permits four live subagents. The count is precomputed during tree
            // construction; viewport refreshes inspect at most that many runtime values.
            let childActivity = sessionNode.subagentIDs.prefix(SubagentChatDefaults.maximumLiveSubagents)
                .map { AgentRuntime.shared.activity(sessionID: $0) }
            cell.setSubagentSummary(
                count: sessionNode.subagentIDs.count,
                working: childActivity.filter { $0 == .working }.count,
                attention: childActivity.filter {
                    $0 == .awaitingUser || $0 == .needsAttention || $0 == .limitReached
                }.count,
                collapsed: !outlineView.isItemExpanded(sessionNode)
            )
            cell.onAction = { [weak self] sessionID, anchor in
                self?.showRowActions(for: sessionID, from: anchor)
            }
            cell.onArchive = scheduledStart == nil ? { [weak self] sessionID in
                self?.archiveSession(sessionID)
            } : nil
            return true
        }

        return false
    }

    /// Clickable rows highlight under the pointer; group headings do not, since they only
    /// respond at their disclosure triangle.
    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        // The disclosure row takes the same hover capsule: the whole row is its press.
        if item is ProjectNode || item is SessionNode || item is TerminalNode
            || item is ChatDisclosureNode || item is ProjectAutomationsNode {
            return SidebarHoverRowView()
        }

        // In the compact tree a repository heading can open a group, and the rule above a
        // group is the row's to draw — so the heading takes the same row class with the
        // hover wash off, keeping the promise above.
        if presentedTreeIsCompact, item is RepoGroupNode {
            let rowView = SidebarHoverRowView()
            rowView.isHoverEnabled = false
            return rowView
        }

        return nil
    }

    /// The compact tree's rule rides the row view, so it is stamped where the view is born;
    /// `refreshGroupRules()` re-stamps the survivors after each structural pass.
    func outlineView(_ outlineView: NSOutlineView, didAdd rowView: NSTableRowView, forRow row: Int) {
        guard let rowView = rowView as? SidebarHoverRowView else { return }
        instantiatedHoverRowViews.add(rowView)
        rowView.showsGroupRule = showsGroupRule(forRow: row)
        rowView.contentTopInset = contentTopInset(forRow: row)
        // The row's own half of the density, for the same reason `dequeueCell` stamps the cell:
        // a row arriving after a drag has no other moment to learn how wide its column is.
        rowView.applySidebarDensity(presentedDensity)

        // A selected working row that scrolled away and back arrives as a *new* row view,
        // which owes its beam a restamp nothing else would deliver.
        if row == outlineView.selectedRow {
            refreshSelectedSessionBeam()
        }
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        didRemove rowView: NSTableRowView,
        forRow row: Int
    ) {
        guard let rowView = rowView as? SidebarHoverRowView else { return }
        instantiatedHoverRowViews.remove(rowView)
        // The discarded view dies with its beam; forgetting it here keeps a later clear from
        // reaching a view AppKit has already handed to another row.
        if rowView === activityBeamRow {
            activityBeamRow = nil
        }
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        // In the compact tree, the space indentation used to put *beside* a group goes above
        // it instead: every top-level row adds the group gap. Uniformly — first root included —
        // so a root moving to or from the top never changes a height mid-diff.
        let groupSpacing = presentedTreeIsCompact ? SidebarDefaults.compactGroupSpacing : 0

        // Project rows are a single line — the branch that used to add a second one now lives
        // in the hover popover — so they take the compact height.
        if item is ProjectNode {
            let isRoot = outlineView.parent(forItem: item) == nil
            return SidebarDefaults.projectCompactRowHeight + (isRoot ? groupSpacing : 0)
        }

        // Headings get extra height, which reads as space between groups.
        if item is RepoGroupNode {
            return SidebarDefaults.headingRowHeight + groupSpacing
        }

        // A branch heading labels the chats under it rather than being one: shorter than a chat,
        // its label lowered so the air stands above it (`contentTopInset(forRow:)`).
        if item is BranchGroupNode || item is RegisteredFactGroupNode {
            return SidebarDefaults.branchHeadingRowHeight
        }

        return SidebarDefaults.rowHeight
    }

    /// Chats and terminals open their page; projects open the composer. Repository headings group
    /// their checkouts and select nothing themselves.
    /// The chat preview's disclosure row selects nothing either: it is a button, and a selection
    /// moving onto it would take the pane away from the chat the user is reading.
    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        item is SessionNode || item is TerminalNode || item is ProjectNode || item is ProjectAutomationsNode
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        // Before the suppression gate: the beam follows the selection itself, and a
        // programmatic re-select moves the selection exactly as a click does.
        refreshSelectedSessionBeam()

        guard !suppressSelectionCallback else { return }

        let item = outlineView.item(atRow: outlineView.selectedRow)

        if let node = item as? ProjectAutomationsNode {
            cancelPendingSessionPresentation()
            projectStore.selectedSessionID = nil
            delegate?.projectSidebar(self, didSelectAutomations: node.projectID)
            return
        }
        if let node = item as? SessionNode {
            requestSessionPresentation(node.sessionID)
            return
        }

        if let node = item as? TerminalNode {
            cancelPendingSessionPresentation()
            projectStore.selectedSessionID = nil
            delegate?.projectSidebar(self, didSelectTerminal: node.terminalID)
            return
        }

        if let node = item as? ProjectNode {
            cancelPendingSessionPresentation()
            projectStore.selectedSessionID = nil
            delegate?.projectSidebar(self, didSelectProject: node.projectID)
        }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        // `expandStandingRows` is the authoritative programmatic pass. AppKit synchronously
        // reflects it here, but this callback is the *user* disclosure route: entering it would
        // repeat descendant expansion and issue persistence work for state that already matches.
        guard !isApplyingStandingExpansion else { return }

        if let branchNode = notification.userInfo?["NSObject"] as? BranchGroupNode {
            collapsedBranchKeys.remove(Self.branchKey(branchNode))
            reloadRow(for: branchNode)
            return
        }

        if let group = notification.userInfo?["NSObject"] as? RegisteredFactGroupNode {
            collapsedRegisteredFactGroupKeys.remove(group.sidebarKey)
            reloadRow(for: group)
            return
        }

        if let sessionNode = notification.userInfo?["NSObject"] as? SessionNode {
            collapsedSideChatParents.remove(sessionNode.sessionID)
            reloadRow(for: sessionNode)
            return
        }

        if let repository = notification.userInfo?["NSObject"] as? RepoGroupNode {
            collapsedRepositoryIdentities.remove(repository.identity)
            reloadRow(for: repository)
            return
        }

        guard let node = notification.userInfo?["NSObject"] as? ProjectNode else { return }
        projectStore.setProject(id: node.projectID, expanded: true)
        expandStandingDescendants(of: node, in: outlineView)
        reloadRow(for: node)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !isApplyingStandingExpansion else { return }

        if let branchNode = notification.userInfo?["NSObject"] as? BranchGroupNode {
            collapsedBranchKeys.insert(Self.branchKey(branchNode))
            reloadRow(for: branchNode)
            return
        }

        if let group = notification.userInfo?["NSObject"] as? RegisteredFactGroupNode {
            collapsedRegisteredFactGroupKeys.insert(group.sidebarKey)
            reloadRow(for: group)
            return
        }

        if let sessionNode = notification.userInfo?["NSObject"] as? SessionNode {
            collapsedSideChatParents.insert(sessionNode.sessionID)
            reloadRow(for: sessionNode)
            return
        }

        if let repository = notification.userInfo?["NSObject"] as? RepoGroupNode {
            collapsedRepositoryIdentities.insert(repository.identity)
            reloadRow(for: repository)
            return
        }

        guard let node = notification.userInfo?["NSObject"] as? ProjectNode else { return }
        projectStore.setProject(id: node.projectID, expanded: false)
        reloadRow(for: node)
    }

    /// Refreshes a single row's cell, used when its count badge changes with expansion.
    private func reloadRow(for item: NSObject) {
        let row = outlineView.row(forItem: item)
        guard row >= 0 else { return }

        outlineView.reloadData(
            forRowIndexes: IndexSet(integer: row),
            columnIndexes: IndexSet(integer: 0)
        )
    }
}

// MARK: - Row Context Menus

extension ProjectSidebarViewController {

    /// Presents the context menu for whichever row a secondary click (or an accessibility
    /// "show menu") landed on. The anchor came with the gesture: a click carries its pointer,
    /// a pointerless request hangs from the row.
    func presentRowContextMenu(row: Int, anchor: ThemedMenuAnchor) -> Bool {
        guard row >= 0, let item = outlineView.item(atRow: row) else { return false }

        let entries: [ThemedMenuEntry]
        if item is ProjectNode {
            entries = projectMenuEntries(row: row)
        } else if let group = item as? BranchGroupNode {
            entries = branchHeadingMenuEntries(for: group.branch)
        } else if item is RegisteredFactGroupNode || item is ChatDisclosureNode {
            // The disclosure row is the arrangement's own output, so its right-click is where
            // the preview is switched off or the order changed.
            entries = arrangementMenuEntries()
        } else if let node = item as? SessionNode,
                  let session = projectStore.session(withID: node.sessionID) {
            // The right-click menu offers exactly what the row's `⋯` button does, built from
            // the one place both share. `actionSessionID` is what every handler reads, set as
            // the menu is built.
            actionSessionID = node.sessionID
            entries = sessionActionEntries(for: session)
        } else if let node = item as? TerminalNode {
            entries = terminalMenuEntries(for: node.terminalID, row: row)
        } else {
            return false
        }

        let source = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false)
            ?? outlineView
        return presentSidebarMenu(entries, from: source, anchor: anchor)
    }

    /// A branch heading's right-click: its name for the pasteboard, then the display options
    /// that created it. Nothing to open or reveal — it is a grouping, not a place — but its
    /// label is the string most often retyped elsewhere. The name is captured at build, so a
    /// checkout switching branch under the open menu still copies the name that was shown.
    /// Built separately from shown, so a test can choose Copy against a private pasteboard.
    func branchHeadingMenuEntries(
        for branch: String,
        pasteboard: NSPasteboard = .general
    ) -> [ThemedMenuEntry] {
        let optionValues = NativeSidebarPipelineOptions.current
        return [
            .item(ThemedMenuItem(
                title: L10n.string("Copy Branch Name"),
                image: ThemedMenuIcon.symbol("doc.on.doc"),
                onChoose: { Self.copyToPasteboard(branch, pasteboard: pasteboard) }
            )),
            .separator,
            branchGroupingEntry(optionValues),
            loneBranchHeadingsEntry(optionValues),
        ]
    }

    func terminalMenuEntries(for terminalID: TerminalID, row: Int) -> [ThemedMenuEntry] {
        // Capture the terminal identity, while resolving its owning project on the click: a
        // move under an open menu must copy the current path. The shared content owns the fold.
        let actions = SidebarTerminalMenuContent.Actions(
            rename: pinnedAction(row) { $0.renameClicked() },
            copyThreadingID: {
                Self.copyToPasteboard(terminalID.uuidString.lowercased())
            },
            copyWorktreePath: { [weak self] in
                guard let project = self?.projectStore
                    .homeProject(forTerminalID: terminalID) else { return }
                Self.copyToPasteboard(project.folderPath)
            },
            close: pinnedAction(row) { $0.closeTerminalClicked() }
        )
        var sharing: [ThemedMenuEntry] = []
        if AppSettings.shared.remoteAccessEnabled {
            sharing.append(.item(ThemedMenuItem(
                title: L10n.string("Share Terminal…"),
                image: ThemedMenuIcon.symbol("square.and.arrow.up"),
                onChoose: pinnedAction(row) { $0.shareTerminalClicked() }
            )))
            if RemoteAccessCoordinator.shared.hasTerminalShares(terminalID) {
                sharing.append(.item(ThemedMenuItem(
                    title: L10n.string("Stop Sharing Terminal"),
                    image: ThemedMenuIcon.symbol("eye.slash"),
                    onChoose: pinnedAction(row) { $0.stopSharingTerminalClicked() }
                )))
            }
        }
        return SidebarTerminalMenuContent.entries(
            actions: actions,
            theme: terminalThemeEntry(for: terminalID),
            sounds: terminalSoundEntry(for: terminalID),
            sharing: sharing)
    }

    /// Everything a project offers — its right-click and its `⋯` button alike. Sessions are
    /// started by selecting the project, which opens its composer. `pasteboard` is where Copy
    /// Path writes, injectable for the same reason `branchHeadingMenuEntries` takes one.
    func projectMenuEntries(row: Int, pasteboard: NSPasteboard = .general) -> [ThemedMenuEntry] {
        let projectID = (outlineView.item(atRow: row) as? ProjectNode)?.projectID
        let optionValues = NativeSidebarPipelineOptions.current

        var entries: [ThemedMenuEntry] = [
            .item(ThemedMenuItem(
                title: L10n.string("Rename Project…"),
                image: ThemedMenuIcon.symbol("pencil"),
                onChoose: pinnedAction(row) { $0.renameClicked() }
            ))
        ]
        // The way out to an editor sits above the Finder reveal, because it is the one people
        // reach for: a checkout is opened in the app they work in far more often than it is
        // looked at in a file manager. Finder is in that submenu too, and stays here in its own
        // right — it is one press either way, and the one press is what the item is for.
        if let projectID,
           let project = projectStore.project(withID: projectID),
           let openIn = OpenInMenu.submenuEntry(for: .folder(project.folderURL)) {
            entries.append(openIn)
        }
        if let projectID,
           let project = projectStore.project(withID: projectID),
           !project.isTheScratchpad,
           project.lastKnownRepositoryIdentity == nil,
           GitInfo.repositoryIdentity(for: project.folderPath) == nil {
            entries.append(.item(ThemedMenuItem(
                title: L10n.string("Group Under Repository…"),
                image: ThemedMenuIcon.symbol("folder.badge.plus"),
                onChoose: { [weak self] in
                    self?.chooseRepositoryForUnavailableCheckout(projectID)
                }
            )))
        }
        var reveal = ThemedMenuItem(
            title: L10n.string("Reveal in Finder"),
            image: ThemedMenuIcon.symbol("magnifyingglass"),
            onChoose: pinnedAction(row) { $0.revealInFinderClicked() }
        )
        // Finder's own Option alternate beside its reveal: the path, for pasting elsewhere.
        // Resolved on the click, so a project moved under the open menu copies where it is now.
        if let projectID {
            reveal.alternate = ThemedMenuAlternate(
                title: L10n.string("Copy Path"),
                image: ThemedMenuIcon.symbol("doc.on.doc")
            ) { [weak self] in
                guard let project = self?.projectStore.project(withID: projectID) else { return }
                Self.copyToPasteboard(project.folderPath, pasteboard: pasteboard)
            }
        }
        entries.append(.item(reveal))
        entries.append(projectIconEntry(row: row))
        if let projectID {
            entries.append(.item(ThemedMenuItem(
                title: L10n.string("Automations"),
                image: ThemedMenuIcon.symbol("bolt"),
                representedValue: AppCommands.ID.projectAutomations,
                onChoose: { [weak self] in
                    guard let self else { return }
                    delegate?.projectSidebar(self, didSelectAutomations: projectID)
                }
            )))
            entries.append(projectThemeEntry(for: projectID))
            // Beside Theme, not beside Mute below it: presentation, not delivery.
            entries.append(projectSoundEntry(for: projectID))
            entries.append(projectChangeRequestEntry(for: projectID))
            entries.append(projectMuteEntry(for: projectID, row: row))
            let hidden = projectStore.project(withID: projectID)?.isHidden ?? false
            entries.append(.item(ThemedMenuItem(
                title: hidden ? L10n.string("Show Project") : L10n.string("Hide Project"),
                image: ThemedMenuIcon.symbol(hidden ? "eye" : "eye.slash"),
                representedValue: AppCommands.ID.hideProject,
                onChoose: { [weak self] in
                    guard let self else { return }
                    if !projectStore.setProjectHidden(!hidden, projectID: projectID).succeeded {
                        presentProjectNotice(L10n.string("The project data could not be saved."))
                    }
                }
            )))
            entries.append(projectLimitRecoveryEntry(for: projectID, row: row))
            entries.append(projectDefaultAccountsEntry(for: projectID, row: row))
            if let curfew = projectCurfewEntry(for: projectID, row: row) {
                entries.append(curfew)
            }
            if let remoteHost = projectRemoteHostEntry(for: projectID) {
                entries.append(remoteHost)
            }
        }
        entries.append(.item(ThemedMenuItem(
            title: L10n.string("Reclaim Disk Space…"),
            image: ThemedMenuIcon.symbol("internaldrive"),
            onChoose: pinnedAction(row) { $0.reclaimDiskSpaceClicked() }
        )))
        entries.append(.separator)
        entries.append(branchGroupingEntry(optionValues))
        // Only while grouping is on: a refinement with nothing to refine would read as live
        // here. The arrangement control and the View menu carry the disabled-but-visible form.
        if optionValues.groupByFact == nil && optionValues.branchGrouping {
            entries.append(loneBranchHeadingsEntry(optionValues))
        }
        entries.append(.separator)
        var remove = ThemedMenuItem(
            title: L10n.string("Remove Project"),
            image: ThemedMenuIcon.symbol("minus.circle"),
            onChoose: pinnedAction(row) { $0.removeClicked() }
        )
        if let projectID {
            remove.alternate = ThemedMenuAlternate(
                title: L10n.string("Remove Project Without Asking")
            ) { [weak self] in
                self?.removeProject(projectID, confirming: false)
            }
        }
        entries.append(.item(remove))

        if let projectID {
            entries.append(contentsOf: extensionCommandEntries(
                placement: .projectRow,
                context: ExtensionCommandContext(
                    projectID: projectID.uuidString.lowercased()
                )
            ))
        }
        return entries
    }

    /// Repairs the sidebar relationship of a checkout saved before repository affiliation was
    /// persisted. Choosing an already-added repository never changes where its chats execute.
    private func chooseRepositoryForUnavailableCheckout(_ projectID: ProjectID) {
        ProjectFolderPrompt.chooseExistingFolder(
            prompt: L10n.string("Group"),
            message: L10n.string("Choose a repository already in the sidebar.")
        ) { [weak self] url in
            guard let self else { return }
            let chosenPath = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard let identity = GitInfo.repositoryIdentity(for: chosenPath),
                  projectStore.projects.contains(where: {
                      GitInfo.repositoryIdentity(for: $0.folderPath) == identity
                  }) else {
                presentProjectNotice(L10n.string("Choose a repository already in the sidebar."))
                return
            }
            if !projectStore.associateUnavailableCheckout(projectID, withRepository: identity) {
                presentProjectNotice(L10n.string("The project data could not be saved."))
            }
        }
    }

    /// The icon submenu: choose one, take a site's favicon, re-run the free discovery,
    /// optionally spend a Codex run on it, and clear it. Research appears only when a Codex
    /// login exists, and is menu-only on purpose — each run costs the user's own usage, so
    /// each is an explicit click, never a background default. A run in flight shows as a
    /// disabled "Researching…", and the last run's full output stays openable from here.
    private func projectIconEntry(row: Int) -> ThemedMenuEntry {
        let project = (outlineView.item(atRow: row) as? ProjectNode)
            .flatMap { projectStore.project(withID: $0.projectID) }

        var submenu: [ThemedMenuEntry] = [
            .item(ThemedMenuItem(
                title: L10n.string("Choose Icon…"),
                onChoose: pinnedAction(row) { $0.chooseProjectIconClicked() }
            )),
            .item(ThemedMenuItem(
                title: L10n.string("Use Website Favicon…"),
                onChoose: pinnedAction(row) { $0.useWebsiteFaviconClicked() }
            )),
            .item(ThemedMenuItem(
                title: L10n.string("Find Icon Automatically"),
                onChoose: pinnedAction(row) { $0.findProjectIconClicked() }
            ))
        ]

        let isResearching = project.map {
            ProjectIconResearch.runningProjectIDs.contains($0.id)
        } ?? false

        if isResearching {
            submenu.append(.item(ThemedMenuItem(
                title: L10n.string("Researching…"),
                isEnabled: false
            )))
        } else if !AgentAccountDiscovery.accounts(for: .codex).isEmpty {
            submenu.append(.item(ThemedMenuItem(
                title: L10n.string("Research Icon with Codex"),
                onChoose: pinnedAction(row) { $0.researchProjectIconClicked() }
            )))
        }

        if let project, FileManager.default.fileExists(
            atPath: ProjectIconResearch.recordURL(for: project.id).path
        ) {
            submenu.append(.item(ThemedMenuItem(
                title: L10n.string("Open Last Research Log"),
                onChoose: pinnedAction(row) { $0.openResearchLogClicked() }
            )))
        }

        if project?.icon != nil {
            submenu.append(.separator)
            submenu.append(.item(ThemedMenuItem(
                title: L10n.string("Remove Icon"),
                onChoose: pinnedAction(row) { $0.removeProjectIconClicked() }
            )))
        }

        return .item(ThemedMenuItem(title: L10n.string("Project Icon"), submenu: submenu))
    }

    /// Silences a whole checkout, or lets it speak again.
    ///
    /// A project is where "this repository is busy and I do not want to hear from it" is
    /// actually said — muting its sessions one at a time would have to be repeated for every
    /// session started afterwards, which is the case that makes the setting worth having at
    /// all. Sessions follow unless they answered for themselves.
    private func projectMuteEntry(for projectID: ProjectID, row: Int) -> ThemedMenuEntry {
        let muted = projectStore.project(withID: projectID)?.notificationsMuted ?? false
        return .item(ThemedMenuItem(
            title: muted
                ? L10n.string("Unmute Notifications")
                : L10n.string("Mute Notifications"),
            onChoose: pinnedAction(row) { $0.toggleProjectMuteClicked() }
        ))
    }

    /// Where this checkout's sessions run. Offered in builds that can run remote sessions, and in
    /// any other build only while a host is set, so it can be removed there too. The title names
    /// the host, so the menu states the setting before anyone opens it.
    private func projectRemoteHostEntry(for projectID: ProjectID) -> ThemedMenuEntry? {
        let host = projectStore.project(withID: projectID)?.executionHost
        guard RemoteExecutionHostRoute.buildSupportsRemoteHosts || host != nil else { return nil }
        return .item(ThemedMenuItem(
            title: host.map { L10n.format("Remote Host: %@…", $0.destination) }
                ?? L10n.string("Remote Host…"),
            image: ThemedMenuIcon.symbol(RemoteExecutionHostMark.symbol),
            representedValue: AppCommands.ID.projectRemoteHost,
            onChoose: { [weak self] in
                guard let self else { return }
                if let failure = ProjectExecutionHostEditor.edit(projectID: projectID, store: projectStore) {
                    presentProjectNotice(failure)
                }
                reload()
            }
        ))
    }

    /// What every chat in this checkout does when refused, unless it answered for itself. The
    /// session item's twin — same words, same checkmark-reads-the-resolved-answer rule, same
    /// nil-means-follow writer one scope out.
    ///
    /// **It names no login, and cannot.** A login belongs to exactly one runtime while a checkout
    /// hosts chats of several, so "continue as Nova Hartley" is only a well-formed answer one scope
    /// in, on a chat that runs Claude. What a checkout can say is the runtime-neutral version —
    /// continue on whichever of *that chat's* logins has room — which is why this list is
    /// `LimitRecoveryPolicy.runtimeNeutralChoices` rather than the session menu's.
    private func projectLimitRecoveryEntry(for projectID: ProjectID, row: Int) -> ThemedMenuEntry {
        // While a company switches, a checkout with no answer of its own lets each chat follow
        // its login's company (`companies.md` D6), so following is a row of its own and the
        // concrete rows are checked by the checkout's own answer alone.
        let companiesMayAnswer = LimitRecoveryResolution.companiesMayAnswer()
        let own = projectStore.project(withID: projectID)?.limitRecoveryPolicy
        let resolved: LimitRecoveryPolicy? = companiesMayAnswer
            ? own
            : LimitRecoveryResolution.answer(forProjectID: projectID, in: projectStore).policy

        var submenu: [ThemedMenuEntry] = []
        if companiesMayAnswer {
            submenu.append(.item(ThemedMenuItem(
                title: SessionActionMenuDefaults.limitRecoveryFollowCompaniesTitle,
                help: SessionActionMenuDefaults.limitRecoveryFollowCompaniesHelp,
                isSelected: own == nil,
                onChoose: pinnedAction(row) { $0.chooseProjectLimitRecovery(nil) }
            )))
            submenu.append(.separator)
        }
        submenu += LimitRecoveryPolicy.runtimeNeutralChoices.map { policy in
            .item(ThemedMenuItem(
                title: SessionActionMenuDefaults.limitRecoveryChoiceTitle(policy),
                isSelected: resolved == policy,
                onChoose: pinnedAction(row) { $0.chooseProjectLimitRecovery(policy) }
            ))
        }

        return .item(ThemedMenuItem(
            title: SessionActionMenuDefaults.limitRecoveryMenuTitle,
            image: ThemedMenuIcon.symbol(SessionActionMenuDefaults.limitRecoverySymbol),
            submenu: submenu
        ))
    }

    /// Whether this checkout's chats follow the standing quiet hours, one scope out from the
    /// session fold that asks the same thing.
    ///
    /// **Two rows rather than the session's list, and absent entirely without a window.** A
    /// checkout cannot name a moment — `ProjectStore.setCurfewRule(_:forProjectID:)` refuses
    /// `.until`, because a wall-clock time written here would keep ending chats created weeks
    /// later at an hour nobody chose — so the only thing left to say about a checkout is whether
    /// its chats sit under the standing window. With no window configured there is no rule to
    /// follow or be exempt from, and a fold offering both would name one that does not exist;
    /// `CurfewMenu` collapses to "No curfew" for the same reason, which is an answer a *session*
    /// can still meaningfully be shown and a checkout cannot act on.
    private func projectCurfewEntry(for projectID: ProjectID, row: Int) -> ThemedMenuEntry? {
        guard CurfewSettings.shared.preferences.quietHours.isEnabled else { return nil }

        // The resolved answer, not the record: a checkout that says nothing while the window is
        // on is going to hold its chats tonight, and an unmarked pair would state the opposite.
        let answer = CurfewResolution.answer(forProjectID: projectID, in: projectStore)
        let submenu: [ThemedMenuEntry] = [
            .item(ThemedMenuItem(
                title: L10n.string("Follow quiet hours"),
                representedValue: CurfewMenu.RowID.inherit,
                isSelected: answer.scope == .app && answer.curfew != nil,
                onChoose: pinnedAction(row) { $0.chooseProjectCurfew(nil) }
            )),
            .item(ThemedMenuItem(
                title: L10n.string("Exempt from quiet hours"),
                representedValue: CurfewMenu.RowID.exempt,
                isSelected: answer.curfew == nil && answer.scope != .app,
                onChoose: pinnedAction(row) { $0.chooseProjectCurfew(.exempt) }
            ))
        ]

        return .item(ThemedMenuItem(
            title: SessionActionMenuDefaults.curfewMenuTitle,
            image: ThemedMenuIcon.symbol(CurfewDefaults.symbol),
            submenu: submenu
        ))
    }

    /// Nil where the answer already matches what would have been inherited, so a checkout keeps
    /// following Settings and switching the window on later still reaches it — the rule
    /// `chooseProjectLimitRecovery` above follows, and the reason the field is optional.
    private func chooseProjectCurfew(_ rule: CurfewRule?) {
        guard let projectID = contextProjectID() else { return }

        let inherited = CurfewResolution.inherited(beyondProjectID: projectID)
        let stored: CurfewRule? = rule == .exempt && inherited == nil ? nil : rule

        guard projectStore.setCurfewRule(stored, forProjectID: projectID).succeeded else {
            reload()
            presentProjectNotice(L10n.string("The project data could not be saved."))
            return
        }
        reload()
    }

    /// Beside usage-limit recovery, because both answer what happens to this checkout's chats
    /// when an account runs out: one before the chat starts, the other after it is refused.
    ///
    /// While companies are switched on it is the **Company** submenu instead
    /// (`ProjectCompanyMenu`), whose Custom List… is this same editor; off, it is exactly the
    /// editor's item.
    private func projectDefaultAccountsEntry(for projectID: ProjectID, row: Int) -> ThemedMenuEntry {
        if CompanySettings.isEnabled, let company = projectCompanyEntry(for: projectID, row: row) {
            return company
        }
        return .item(ThemedMenuItem(
            title: L10n.string("Default Accounts…"),
            image: ThemedMenuIcon.symbol("person.2.badge.gearshape"),
            representedValue: AppCommands.ID.projectDefaultAccounts,
            onChoose: { [weak self] in
                self?.presentDefaultAccounts(for: projectID, atRow: row)
            }
        ))
    }

    /// The project's **Company** submenu: Automatic (naming what it follows), each company, No
    /// Company, Custom List… and Edit Companies…. Nil for a project the store no longer has.
    private func projectCompanyEntry(for projectID: ProjectID, row: Int) -> ThemedMenuEntry? {
        guard let project = projectStore.project(withID: projectID) else { return nil }
        let submenu = ProjectCompanyMenu.entries(
            for: project,
            companies: CompanyStore.shared.companies,
            automatic: ProjectCompanyResolution.automaticAnswer(forProjectID: projectID, in: projectStore),
            actions: ProjectCompanyMenu.Actions(
                choose: { [weak self] choice in
                    self?.pinnedAction(row) { $0.chooseProjectCompany(choice) }()
                },
                openCustomList: { [weak self] in
                    self?.presentDefaultAccounts(for: projectID, atRow: row)
                },
                openCompanies: { [weak self] in
                    guard let self else { return }
                    delegate?.projectSidebar(self, didSelectSettingsPage: SettingsPages.companiesID)
                }
            )
        )
        return .item(ThemedMenuItem(
            title: L10n.string("Company"),
            image: ThemedMenuIcon.symbol("building.2"),
            submenu: submenu
        ))
    }

    /// Nil where the choice is what the project would follow anyway, so it keeps following its
    /// repository or its list — the rule `chooseProjectCurfew` and `chooseProjectLimitRecovery`
    /// follow (`ProjectCompanyMenu.storedChoice`).
    private func chooseProjectCompany(_ choice: ProjectCompanyChoice?) {
        guard let projectID = contextProjectID() else { return }

        let automatic = ProjectCompanyResolution.automaticAnswer(forProjectID: projectID, in: projectStore)
        let stored = ProjectCompanyMenu.storedChoice(choice, automatic: automatic)

        guard projectStore.setCompany(stored, forProjectID: projectID).succeeded else {
            reload()
            presentProjectNotice(L10n.string("The project data could not be saved."))
            return
        }
        reload()
    }

    /// Opens the default-accounts editor beside the project's row.
    func presentDefaultAccounts(for projectID: ProjectID, atRow row: Int? = nil) {
        guard projectStore.project(withID: projectID) != nil else { return }
        defaultAccountsPopover?.close()

        let editor = ProjectDefaultAccountsViewController(projectID: projectID, store: projectStore)
        editor.onSaveFailure = { [weak self] in
            self?.presentProjectNotice(L10n.string("The project data could not be saved."))
        }
        let popover = HostPopoverFactory.make(.projectDefaultAccounts)
        popover.behavior = .transient
        popover.contentViewController = editor
        popover.onClose = { [weak self] in self?.defaultAccountsPopover = nil }
        defaultAccountsPopover = popover

        let anchorRow = nodesByKey[.project(projectID)].map { outlineView.row(forItem: $0) } ?? row
        if let anchorRow, anchorRow >= 0, anchorRow < outlineView.numberOfRows {
            popover.show(relativeTo: outlineView.rect(ofRow: anchorRow), of: outlineView, preferredEdge: .maxX)
        } else {
            popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxX)
        }
    }

    /// Nil follows: each chat's company, or Settings. A concrete choice is stored as itself
    /// whenever a company could answer in between (`LimitRecoveryResolution.projectRecord`).
    private func chooseProjectLimitRecovery(_ policy: LimitRecoveryPolicy?) {
        guard let projectID = contextProjectID() else { return }

        let inherited = LimitRecoveryResolution.inherited(beyondProjectID: projectID)
        let record = policy.flatMap {
            LimitRecoveryResolution.projectRecord(
                for: $0,
                app: inherited,
                companiesMayAnswer: LimitRecoveryResolution.companiesMayAnswer()
            )
        }

        guard projectStore.setLimitRecoveryPolicy(
            record,
            forProjectID: projectID
        ).succeeded else {
            reload()
            presentProjectNotice(L10n.string("The project data could not be saved."))
            return
        }
        reload()
    }

    @objc private func toggleProjectMuteClicked() {
        guard let projectID = contextProjectID(),
              let project = projectStore.project(withID: projectID) else { return }

        guard projectStore.setNotificationsMuted(
            !(project.notificationsMuted ?? false),
            forProjectID: projectID
        ).succeeded else {
            reload()
            presentProjectNotice(L10n.string("The project data could not be saved."))
            return
        }
        // The store has no idea notifications exist, so what it has just silenced is still on
        // screen until this asks. Muting is not a settings change, which is why the alert
        // center's own observation does not cover it.
        AttentionAlertCenter.shared.preferencesChanged()
    }

    // MARK: - Project Icon Actions

    @objc private func chooseProjectIconClicked() {
        guard let projectID = contextProjectID() else { return }

        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.message = L10n.string("Choose an image to use as the project's icon.")

        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }

            guard let data = ProjectIconStore.candidateData(at: url) else {
                self?.presentIconNotice(
                    L10n.string("The file could not be read as an image.")
                )
                return
            }

            guard let self else { return }
            switch self.projectStore.setIcon(
                imageData: data,
                source: .custom,
                for: projectID
            ) {
            case .success:
                break
            case .failure(.unusableImage):
                self.presentIconNotice(L10n.string("The file could not be read as an image."))
            case .failure:
                self.presentIconNotice(L10n.string("The project icon could not be saved."))
            }
        }
    }

    @objc private func findProjectIconClicked() {
        guard let projectID = contextProjectID() else { return }

        ProjectIconDiscovery.shared.rediscover(projectID: projectID) { [weak self] found in
            if !found {
                self?.presentIconNotice(
                    L10n.string("No icon was found for this project.")
                )
            }
        }
    }

    @objc private func researchProjectIconClicked() {
        guard let projectID = contextProjectID(),
              let project = projectStore.project(withID: projectID) else { return }

        ProjectIconResearch.run(for: project) { [weak self] result in
            guard case .failure(let error) = result else { return }

            // The record answers "what did it actually do?" — point at it when there is one.
            var message = error.message
            let record = ProjectIconResearch.recordURL(for: projectID)
            if FileManager.default.fileExists(atPath: record.path) {
                message += L10n.string(
                    "\n\nThe run's full output: Project Icon > Open Last Research Log."
                )
            }
            self?.presentIconNotice(message)
        }
    }

    @objc private func useWebsiteFaviconClicked() {
        guard let projectID = contextProjectID() else { return }

        promptForWebsite { [weak self] input in
            guard let origin = ProjectIconDiscovery.origin(fromWebsite: input) else {
                self?.presentIconNotice(
                    L10n.format("“%@” is not a usable web address.", input)
                )
                return
            }

            // Fetched off the main queue; everything that touches the store hops back.
            DispatchQueue.global(qos: .userInitiated).async {
                let data = ProjectIconDiscovery.websiteIcon(atOrigin: origin)

                DispatchQueue.main.async {
                    guard let data else {
                        self?.presentIconNotice(
                            L10n.format(
                                "No favicon was found at %@.",
                                origin.absoluteString
                            )
                        )
                        return
                    }

                    // The user named the site, so this is their choice — never replaced
                    // automatically, exactly like a file they picked.
                    guard let self else { return }
                    switch self.projectStore.setIcon(
                        imageData: data,
                        source: .custom,
                        for: projectID
                    ) {
                    case .success:
                        break
                    case .failure(.unusableImage):
                        self.presentIconNotice(
                            L10n.format("No favicon was found at %@.", origin.absoluteString)
                        )
                    case .failure:
                        self.presentIconNotice(L10n.string("The project icon could not be saved."))
                    }
                }
            }
        }
    }

    @objc private func openResearchLogClicked() {
        guard let projectID = contextProjectID() else { return }
        NSWorkspace.shared.open(ProjectIconResearch.recordURL(for: projectID))
    }

    /// Asks for the site whose favicon to take, e.g. `sonda.io`.
    private func promptForWebsite(completion: @escaping (String) -> Void) {
        let request = TextPromptRequest(
            title: L10n.string("Use Website Favicon"),
            message: L10n.string("The site's touch icon or favicon becomes the project's icon."),
            confirmTitle: L10n.string("Use Favicon"),
            placeholder: L10n.string("example.com"),
            fieldSize: NSSize(
                width: SidebarDefaults.renameFieldWidth,
                height: SidebarDefaults.renameFieldHeight
            )
        )

        guard case .text(let host)? = TextPromptAlert.ask(request) else { return }
        completion(host)
    }

    @objc private func removeProjectIconClicked() {
        guard let projectID = contextProjectID() else { return }
        projectStore.setIcon(nil, for: projectID)
    }

    /// A quiet informational alert; icon actions have no state worth a warning style.
    private func presentIconNotice(_ message: String) {
        let alert = ThemedAlert()
        alert.messageText = L10n.string("Project Icon")
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.runModal()
    }

    /// The title is a parameter because the `+` menu no longer only adds projects: heading a
    /// failed scratchpad with "Project" names the wrong thing.
    func presentProjectNotice(_ message: String, title: String? = nil) {
        let alert = ThemedAlert()
        alert.messageText = title ?? L10n.string("Project")
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.runModal()
    }
}

// MARK: - Sidebar Identifiers

enum SidebarIdentifiers {
    static let mainColumn = NSUserInterfaceItemIdentifier("SidebarMainColumn")
    static let projectCell = NSUserInterfaceItemIdentifier("SidebarProjectCell")
    static let repoCell = NSUserInterfaceItemIdentifier("SidebarRepoCell")
    static let branchCell = NSUserInterfaceItemIdentifier("SidebarBranchCell")
    static let sessionCell = NSUserInterfaceItemIdentifier("SidebarSessionCell")
    static let terminalCell = NSUserInterfaceItemIdentifier("SidebarTerminalCell")
    static let chatDisclosureCell = NSUserInterfaceItemIdentifier("SidebarChatDisclosureCell")
}

// MARK: - ProjectSidebarViewControllerDelegate

@MainActor
protocol ProjectSidebarViewControllerDelegate: AnyObject {
    func projectSidebar(
        _ sidebar: ProjectSidebarViewController,
        startScheduledMessageNow id: ScheduledMessageID
    )
    func projectSidebar(
        _ sidebar: ProjectSidebarViewController,
        cancelScheduledMessage id: ScheduledMessageID
    )
    /// A scheduled row's Edit: open the waiting record in its project's composer.
    func projectSidebar(
        _ sidebar: ProjectSidebarViewController,
        editScheduledMessage id: ScheduledMessageID
    )
    func projectSidebar(_ sidebar: ProjectSidebarViewController, didSelectSession sessionID: SessionID)
    func projectSidebar(_ sidebar: ProjectSidebarViewController, didSelectTerminal terminalID: TerminalID)
    func projectSidebar(_ sidebar: ProjectSidebarViewController, didSelectProject projectID: ProjectID)
    func projectSidebar(_ sidebar: ProjectSidebarViewController, didAddProject project: Project)
    func projectSidebar(
        _ sidebar: ProjectSidebarViewController,
        newManagerIn projectID: ProjectID
    )
    func projectSidebar(
        _ sidebar: ProjectSidebarViewController,
        setArchived archived: Bool,
        for sessionID: SessionID
    )
    /// `confirming: false` skips the running-session question — the menu's Option alternate.
    func projectSidebar(
        _ sidebar: ProjectSidebarViewController,
        closeSession sessionID: SessionID,
        confirming: Bool
    )
    func projectSidebar(_ sidebar: ProjectSidebarViewController, restartTerminal sessionID: SessionID)
    /// Stops the chat between turns and starts it again on the same conversation, on whichever
    /// surface it uses, so a launch value chosen while it ran applies now.
    func projectSidebar(_ sidebar: ProjectSidebarViewController, restartChat sessionID: SessionID)
    func projectSidebar(
        _ sidebar: ProjectSidebarViewController,
        askAgentToRename sessionID: SessionID
    )
    func projectSidebar(
        _ sidebar: ProjectSidebarViewController,
        sendResultToParentOf sessionID: SessionID
    )
    func projectSidebar(
        _ sidebar: ProjectSidebarViewController,
        setUsesNativeUI usesNative: Bool,
        for sessionID: SessionID
    )
    func projectSidebar(
        _ sidebar: ProjectSidebarViewController,
        showAttachmentsFor sessionID: SessionID
    )
    func projectSidebar(
        _ sidebar: ProjectSidebarViewController,
        moveSession sessionID: SessionID,
        toAccount account: AgentAccount
    )
    func projectSidebar(
        _ sidebar: ProjectSidebarViewController,
        continueSession sessionID: SessionID,
        withAccount account: AgentAccount
    )
    func projectSidebar(
        _ sidebar: ProjectSidebarViewController,
        createSideChatOf sessionID: SessionID,
        prompt: String?
    )
    func projectSidebar(_ sidebar: ProjectSidebarViewController, didRemoveSession sessionID: SessionID)
    func projectSidebar(_ sidebar: ProjectSidebarViewController, didRemoveProject project: Project)
    func projectSidebar(_ sidebar: ProjectSidebarViewController, didCloseTerminal terminalID: TerminalID)
    func projectSidebarDidToggleSettings(_ sidebar: ProjectSidebarViewController)
    func projectSidebar(_ sidebar: ProjectSidebarViewController, didSelectAutomations projectID: ProjectID)
    func projectSidebarDidSelectTriggers(_ sidebar: ProjectSidebarViewController)
    func projectSidebar(_ sidebar: ProjectSidebarViewController, didSelectSettingsPage pageID: String)
    /// A search result named a setting: open its page and scroll to the row `anchorTitle`
    /// names, marking it — see `SettingsRowReveal`.
    func projectSidebar(
        _ sidebar: ProjectSidebarViewController,
        didSelectSettingsPage pageID: String,
        revealing anchorTitle: String
    )
    func projectSidebar(_ sidebar: ProjectSidebarViewController, askAIAboutSettings query: String)
}

// MARK: - Arrangement Menu

extension ProjectSidebarViewController {

    /// Built separately from shown, so a test can assert the entries without presenting —
    /// internal for exactly that caller, the same seam the theme menu builders offer. Lives
    /// outside the private extension because a private extension's members are fileprivate
    /// no matter what they intend.
    func arrangementMenuEntries() -> [ThemedMenuEntry] {
        let optionValues = NativeSidebarPipelineOptions.current
        let registeredOptions = Dictionary(
            uniqueKeysWithValues: NativeSidebarPipelineOptions.registeredFactDeclarations.map {
                ($0.id, $0)
            }
        )
        guard let groupBy = registeredOptions[NativeSidebarPipelineOptionID.groupByFact.rawValue],
              let sortBy = registeredOptions[NativeSidebarPipelineOptionID.sortByFact.rawValue]
        else { return [] }
        return [
            snoozedSessionsEntry(),
            .separator,
            groupByEntry(groupBy, optionValues: optionValues),
            loneBranchHeadingsEntry(optionValues),
            compactTreeEntry(optionValues),
            chatPreviewEntry(optionValues),
            .separator,
            sortByEntry(sortBy, optionValues: optionValues),
            .separator,
            directionEntry(isReversed: false, optionValues: optionValues),
            directionEntry(isReversed: true, optionValues: optionValues),
        ]
    }
}

// MARK: - Themed Menu Presentation

extension ProjectSidebarViewController {

    /// Presents one sidebar menu at a time, keeping the token until the menu lets go.
    /// The shared door for every sidebar entrance — row context menus, hover buttons, the
    /// header controls — so they cannot drift in width, anchoring, or retention.
    @discardableResult
    func presentSidebarMenu(
        _ entries: [ThemedMenuEntry],
        from source: NSView,
        anchor: ThemedMenuAnchor = .control
    ) -> Bool {
        guard entries.contains(where: \.isItem) else { return false }
        activeMenuSession = ThemedMenuPresenter.present(
            ThemedMenuPresentation(entries: entries, minimumWidth: SidebarDefaults.menuWidth),
            from: source,
            anchor: anchor,
            selectedEntryIndex: nil,
            onChoose: { _, item in item.onChoose?() },
            onDismiss: { [weak self] in self?.activeMenuSession = nil }
        )
        return activeMenuSession != nil
    }

    /// Wraps a menu action so it runs with `row` pinned as the context row — the
    /// closure-world equivalent of the pin the old modal `popUp` held for its whole life.
    /// Every ambient `contextRow()` reader then answers for the row the menu was actually
    /// opened on, not for whatever was last clicked by the time the action fired.
    func pinnedAction(
        _ row: Int,
        _ body: @escaping (ProjectSidebarViewController) -> Void
    ) -> () -> Void {
        { [weak self] in
            guard let self else { return }
            self.overrideContextRow = row
            body(self)
            self.overrideContextRow = nil
        }
    }
}

extension ProjectSidebarViewControllerDelegate {
    func projectSidebar(_ sidebar: ProjectSidebarViewController, didSelectAutomations projectID: ProjectID) {}
}
