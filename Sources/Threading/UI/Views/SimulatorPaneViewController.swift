import AppKit
import ImageIO
import ThreadingScreenKit
import ThreadingSimulatorKit

enum SimulatorPaneAgentResult<Value: Sendable>: Sendable {
    case success(Value)
    case failure(String)
}

struct SimulatorPaneScreenshot: Sendable {
    let data: Data
    let device: SimulatorDevice
}

struct SimulatorPaneAccessibilitySnapshot: Sendable {
    let root: SimulatorAccessibilityElement
    let device: SimulatorDevice
}

/// Apple Simulator's own chords (its Device and Features menus) for the actions this pane can
/// perform, so the muscle memory carries over. They apply only while keyboard focus is inside the
/// pane: several collide with app commands — ⇧⌘B is Browser — and the app's binding wins
/// everywhere else. Simulator's Rotate (⌘←/→), Shake (⌃⌘Z), Siri (⌥⇧⌘H) and App Switcher
/// (⌃⇧⌘H) have no route in the helper's input vocabulary yet, so they are deliberately absent.
enum SimulatorPaneShortcuts {
    static let home = KeyboardShortcut(key: "h", modifiers: [.command, .shift])
    static let lock = KeyboardShortcut(key: "l", modifiers: .command)
    static let sideButton = KeyboardShortcut(key: "b", modifiers: [.command, .shift])
    static let volumeUp = KeyboardShortcut(key: "\u{F700}", modifiers: .command)
    static let volumeDown = KeyboardShortcut(key: "\u{F701}", modifiers: .command)
    static let toggleAppearance = KeyboardShortcut(key: "a", modifiers: [.command, .shift])
    // Android follows Android Studio's emulator chords.
    static let back = KeyboardShortcut(key: "\u{7F}", modifiers: .command)
    static let overview = KeyboardShortcut(key: "o", modifiers: .command)
    static let power = KeyboardShortcut(key: "p", modifiers: .command)
    static let rotateLeft = KeyboardShortcut(key: "\u{F702}", modifiers: .command)
    static let rotateRight = KeyboardShortcut(key: "\u{F703}", modifiers: .command)
}

/// The pane's glyphs, named once so the toolbar, its menus and the commands agree. Each was chosen
/// against its neighbours: the screenshot is the camera, so the element inspector is not a
/// viewfinder beside it; the touches toggle is the tap, so enabling control is the pointer.
enum SimulatorPaneSymbols {
    static let screenshot = "camera"
    static let copyScreenshot = "doc.on.doc"
    static let record = "record.circle"
    static let stopRecording = "stop.circle"
    static let touches = "hand.tap"
    static let inspect = "accessibility"
    static let presenter = "macwindow.on.rectangle"
    static let control = "cursorarrow.click"
    static let controlDenied = "cursorarrow.slash"
    static let appearance = "circle.lefthalf.filled"
    static let logs = "list.bullet.rectangle"
    /// States the app under development declares for itself: screens with a play mark.
    static let scenarios = "play.rectangle.on.rectangle"
}

/// A session's adopted CoreSimulator device inside the right display pane.
///
/// The signed helper is the default live renderer; bounded `simctl` screenshots remain its public
/// view-only fallback. Both feed this controller so a backend change cannot create another tab
/// kind, device lease or agent-visible identity.
@MainActor
final class SimulatorPaneViewController: NSViewController {

    enum PresentationState: Equatable {
        case idle
        case discovering
        case preparing(SimulatorDeviceID)
        case ready(SimulatorDevice)
        case failed(String)
    }

    private enum Timing {
        /// A public-process fallback, not the eventual live stream. One frame per second makes
        /// progress visible without pretending repeated `simctl` launches are a 30 fps backend.
        static let fallbackFrameInterval: UInt64 = 1_000_000_000
        /// How long a hidden pane keeps its direct helper. A glance at another session and back
        /// stays live; a pane left behind returns its helper and its slot in the app-wide stream
        /// budget. Kept for the life of the tab instead, every session that had ever shown one
        /// held a helper, and the fifth session's pane was refused into the screenshot fallback.
        static let hiddenTransportGrace: Duration = .seconds(15)
        /// How long an agent screenshot waits for the live stream's next frame. The helper
        /// captures continuously at 30 fps, so a frame is normally tens of milliseconds away;
        /// silence past this means the stream is not delivering, and the public capture answers.
        static let liveFrameWait: Duration = .seconds(1)
    }

    private static let maximumDiagnosticCharacters = 1_000
    private static let maximumRecoveryMessageCharacters = 512

    private enum ControlActivity: Equatable {
        case idle
        case connecting
        case failed(String)
    }

    private enum ControlAuthorizationError: LocalizedError {
        case denied(String, SimulatorDevicePlatform)

        var errorDescription: String? {
            switch self {
            case .denied(let deviceName, let platform):
                SimulatorPlatformTraits.traits(for: platform).controlDenied(for: deviceName)
            }
        }
    }

    private let isWorkspaceMember: Bool
    private let control: any SimulatorControlling
    private let leaseManager: any SimulatorLeaseManaging
    private let streamCoordinator: any SimulatorLiveStreamCoordinating
    private let inputAuthorizer: any SimulatorInputAuthorizing
    private var preferredDeviceID: SimulatorDeviceID?
    /// Which platform an automatic device choice comes from; an agent can ask for Android.
    private var automaticChoiceIsAndroid = false
    private var devices: [SimulatorDevice] = [] {
        // The workspace's Add menu and chooser read this catalogue.
        didSet { if devices != oldValue { onWorkspaceIdentityChange?() } }
    }
    private var lease: SimulatorDeviceLease?
    private var preparationTask: Task<Void, Never>?
    private var preparationGeneration = 0
    private var preparationFailureDetail: String?
    private var recoveryView: SimulatorRecoveryView?
    private var recoveryDiscoveryTask: Task<Void, Never>?
    private var recoveryMenuSession: AnyObject?
    var onRecoveryDeviceSelection: ((SimulatorDeviceID) -> Void)?
    private var preparationCompletions: [
        @MainActor @Sendable (SimulatorPaneAgentResult<SimulatorDeviceLease>) -> Void
    ] = []
    private var streamTask: Task<Void, Never>?
    private var streamSession: (any SimulatorLiveStreamSession)?
    private var streamGeneration = 0
    private var fallbackTask: Task<Void, Never>?
    private var fallbackGeneration = 0
    private var liveBackend: SimulatorLiveBackend?
    private var liveCapabilities: SimulatorBridgeCapabilities?
    private var lastStreamFailure: String?
    private var requiresLeaseRefresh = false
    private var controlActivity: ControlActivity = .idle
    private var controlAuthorizationDecisions: [SimulatorDeviceID: Bool] = [:]
    private var agentCommandTasks: [UUID: Task<Void, Never>] = [:]
    private var isPresented = false

    /// Whether anything is showing the device's pixels: the pane, its presenter window, a
    /// touch-inclusive recording that composites every frame it is fed, or a phone watching it.
    /// The stream's demand follows this, not the pane's visibility alone — a person sharing the
    /// presenter window on a call, or recording, keeps a live device while they switch to another
    /// session.
    private var wantsFrames: Bool {
        isPresented || presenter != nil || streamRecorder != nil || !shareConsumers.isEmpty
    }
    private let hiddenTransportGrace: Duration
    private let liveFrameWait: Duration
    private var hiddenTransportReleaseTask: Task<Void, Never>?
    /// Agent screenshots waiting for the next decoded live frame; resumed with nil when the
    /// transport stops or the pane hides, so a waiter never outlives the stream it waits on.
    private var liveFrameWaiters: [UUID: CheckedContinuation<SimulatorLiveFrame?, Never>] = [:]
    /// Public `simctl` device transactions in flight. The private framebuffer stream must not be
    /// opened while one runs (see `installAndLaunchForAgent`).
    private var publicTransactionCount = 0

    private(set) var presentationState: PresentationState = .idle {
        didSet { renderState() }
    }

    var selectedDeviceID: SimulatorDeviceID? {
        lease?.device.id ?? preferredDeviceID
    }

    var adoptedDevice: SimulatorDevice? { lease?.device }
    var canAnnotateNotes: Bool { isPresented && lease != nil && screenView.image != nil }

    var onSelectedDeviceChange: ((SimulatorDeviceID) -> Void)?
    var onFocusRequest: (() -> Void)?
    var onFrameAspectChange: ((CGFloat) -> Void)?
    var onGestureEnd: (() -> Void)?
    /// Actions about this member, appended to its device menus (Remove from Workspace).
    var workspaceMenuExtras: (() -> [ThemedMenuEntry])?
    /// Workspace-wide choices in the shared header when several devices are shown.
    var workspaceLayoutMenu: (() -> [ThemedMenuEntry])?
    /// Workspace-wide entries a narrow header has no room for, such as Scenarios.
    var workspaceOverflowMenu: (() -> [ThemedMenuEntry])?
    /// The member's own actions for the workspace's shared header row.
    var workspaceActions: NSView { workspaceActionButtons }
    var workspaceHardwareControls: NSView { hardwareButtonRow }
    var workspaceDeviceSymbol: String { deviceSymbol(adoptedDevice ?? devices.first { $0.id == selectedDeviceID }) }
    var availableWorkspaceDevices: [SimulatorDevice] { devices }
    var workspaceFrameSize: NSSize? { screenView.image?.size }
    var hasActiveWorkspaceGesture: Bool { touchStreamActive }

    /// How a member presents itself among its peers. A lone member looks exactly like the single
    /// pane; with several, each names its device above its screen and the selected one — the
    /// target of the shared header and hardware controls — wears the selected plate.
    enum WorkspaceRole: Equatable { case solo, selected, unselected }
    var workspaceRole: WorkspaceRole = .solo {
        didSet {
            guard workspaceRole != oldValue, isViewLoaded else { return }
            applyWorkspaceRole()
        }
    }
    var workspaceHeaderShowsLayout = false
    var onOpenDeviceLogs: ((SimulatorDeviceID) -> Void)?
    var onDevicePluginRoutes: ((SimulatorDeviceID) -> [ThemedMenuEntry])?

    private lazy var deviceChip: ChipView = {
        let chip = ChipView()
        chip.configure(symbolName: "iphone", title: L10n.string("Choose Simulator"))
        chip.itemsProvider = { [weak self] in self?.deviceEntries() ?? [] }
        chip.onSelect = { [weak self] item in
            guard let rawValue = item.representedValue as? String,
                  let id = SimulatorDeviceID(rawValue) else { return }
            self?.selectDevice(id)
        }
        chip.setAccessibilityIdentifier("simulator.device")
        return chip
    }()

    private lazy var retryButton: ThemedIconButton = {
        let button = ThemedIconButton(
            symbolName: "arrow.clockwise",
            accessibility: L10n.string("Refresh Simulator"),
            target: .inline,
            inkSource: .chrome
        )
        button.toolTip = L10n.string("Refresh Simulator")
        button.onPress = { [weak self] in self?.retry() }
        button.setAccessibilityIdentifier("simulator.refresh")
        return button
    }()

    private lazy var logsButton: ThemedIconButton = {
        let button = ThemedIconButton(
            symbolName: SimulatorPaneSymbols.logs,
            accessibility: L10n.string("Open Device Logs in Bottom Pane"),
            target: .inline,
            inkSource: .chrome
        )
        button.toolTip = L10n.string("Open Device Logs in Bottom Pane (right-click for plugin actions)")
        button.onPress = { [weak self] in
            guard let self, let deviceID = self.selectedDeviceID else { return }
            self.onOpenDeviceLogs?(deviceID)
        }
        button.onContextMenu = { [weak self] anchor in
            guard let self, let deviceID = self.selectedDeviceID,
                  let entries = self.onDevicePluginRoutes?(deviceID), !entries.isEmpty
            else { return false }
            self.deviceRouteMenuSession = ThemedMenuPresenter.present(
                ThemedMenuPresentation(entries: entries, minimumWidth: Self.menuWidth),
                from: self.logsButton, anchor: anchor, selectedEntryIndex: nil,
                onChoose: { _, item in item.onChoose?() },
                onDismiss: { [weak self] in self?.deviceRouteMenuSession = nil }
            )
            return self.deviceRouteMenuSession != nil
        }
        button.setAccessibilityIdentifier("simulator.logs")
        return button
    }()

    private lazy var controlButton: ThemedIconButton = {
        let button = ThemedIconButton(
            symbolName: SimulatorPaneSymbols.control,
            accessibility: L10n.string("Enable Simulator Control"),
            target: .inline,
            inkSource: .chrome
        )
        button.toolTip = L10n.string("Enable Simulator Control")
        button.onPress = { [weak self] in self?.requestControl() }
        button.setAccessibilityIdentifier("simulator.control")
        return button
    }()

    private lazy var appearanceButton: ThemedIconButton = {
        let button = ThemedIconButton(
            symbolName: SimulatorPaneSymbols.appearance,
            accessibility: L10n.string("Toggle appearance"),
            target: .device,
            inkSource: .chrome
        )
        button.toolTip = L10n.format(
            "%1$@ (%2$@)",
            L10n.string("Toggle appearance"),
            SimulatorPaneShortcuts.toggleAppearance.displayString
        )
        button.onPress = { [weak self] in self?.toggleAppearance() }
        button.setAccessibilityIdentifier("simulator.appearance")
        return button
    }()

    /// Tracked locally because `simctl` does not report the device's current appearance; a press
    /// flips this and applies it, so the toggle stays in step with what the person last did.
    private var appearanceIsDark = false

    private lazy var inspectButton: ThemedIconButton = {
        let button = ThemedIconButton(
            symbolName: SimulatorPaneSymbols.inspect,
            accessibility: L10n.string("Inspect elements"),
            target: .inline,
            inkSource: .chrome
        )
        button.toolTip = L10n.string("Outline the accessibility elements — click one to copy its target")
        button.onPress = { [weak self] in self?.toggleInspection() }
        button.setAccessibilityIdentifier("simulator.inspect")
        return button
    }()

    private lazy var annotateButton: ThemedIconButton = {
        let button = ThemedIconButton(
            symbolName: DesignSymbols.annotate,
            accessibility: L10n.string("Annotate device"),
            target: .inline,
            inkSource: .chrome
        )
        button.toolTip = L10n.string("Annotate device (Option-click to add a note without switching modes)")
        button.onPress = { [weak self] in self?.toggleAnnotating() }
        button.onContextMenu = { [weak self] anchor in
            self?.presentAnnotationMenu(from: anchor) ?? false
        }
        button.setAccessibilityIdentifier("simulator.annotate")
        return button
    }()

    private lazy var captureButton: ThemedIconButton = {
        let button = ThemedIconButton(
            symbolName: SimulatorPaneSymbols.screenshot,
            accessibility: L10n.string("Save Screenshot"),
            target: .inline,
            inkSource: .chrome
        )
        button.onContextMenu = { [weak self] anchor in
            self?.presentCaptureMenu(from: anchor) ?? false
        }
        button.setAccessibilityIdentifier("simulator.capture")
        return button
    }()

    private let captureModifierMonitor = LocalEventMonitor()
    private var captureCopiesSnapshot = false

    private var captureMenuSession: AnyObject?
    private var deviceRouteMenuSession: AnyObject?

    /// Recording has a button of its own. It shared the screenshot button's right-click menu,
    /// which left starting one undiscoverable and a running one visible only as that button's
    /// selected state.
    private lazy var recordButton: ThemedIconButton = {
        let button = ThemedIconButton(
            symbolName: SimulatorPaneSymbols.record,
            accessibility: L10n.string("Record Video"),
            target: .inline,
            inkSource: .chrome
        )
        button.onPress = { [weak self] in self?.toggleRecording() }
        button.onContextMenu = { [weak self] anchor in
            self?.presentRecordMenu(from: anchor) ?? false
        }
        button.setAccessibilityIdentifier("simulator.record")
        return button
    }()

    private var recordMenuSession: AnyObject?
    private let simctlRecorder = SimulatorSimctlRecorder()
    /// Non-nil while recording via the stream engine (composites the touch overlay).
    private var streamRecorder: SimulatorStreamRecorder?
    private var isRecording = false
    /// Between the stop and the finished file: the movie is being written.
    private var isFinishingRecording = false
    private var recordingStartedAt: Date?
    private var recordingTimer: Timer?
    /// Where recordings are written; nil is the Movies ▸ Threading default. A test seam, so a
    /// hosted test never writes into the developer's own Movies folder.
    private let recordingDirectory: URL?
    /// Reveals a saved capture. A test seam for the same reason as the directory above.
    private let revealCapture: @MainActor (URL) -> Void

    /// The "this is being recorded" mark over the device, and its stop control.
    private lazy var recordingBadge: SimulatorRecordingBadge = {
        let badge = SimulatorRecordingBadge()
        badge.onPress = { [weak self] in self?.stopRecording() }
        badge.isHidden = true
        return badge
    }()

    private lazy var showTouchesButton: ThemedIconButton = {
        let button = ThemedIconButton(
            symbolName: SimulatorPaneSymbols.touches,
            accessibility: L10n.string("Show Touches"),
            target: .inline,
            inkSource: .chrome
        )
        button.toolTip = L10n.string("Show taps and swipes on the device (right-click for style)")
        button.onPress = { [weak self] in self?.toggleShowTouches() }
        button.onContextMenu = { [weak self] anchor in
            self?.presentTouchMenu(from: anchor) ?? false
        }
        button.setAccessibilityIdentifier("simulator.showTouches")
        return button
    }()

    private var touchMenuSession: AnyObject?
    private let touchOverlayModel = SimulatorTouchOverlayModel()
    private let touchPreferences: SimulatorTouchPreferences
    private var touchPreferencesObserver: NSObjectProtocol?
    private var showTouches: Bool { touchPreferences.showsLiveTouches }
    private var touchDisplayTimer: Timer?

    /// The device alone in a window of its own, for sharing on a call.
    private lazy var presenterButton: ThemedIconButton = {
        let button = ThemedIconButton(
            symbolName: SimulatorPaneSymbols.presenter,
            accessibility: L10n.string("Open Presenter Window"),
            target: .inline,
            inkSource: .chrome
        )
        button.onPress = { [weak self] in self?.togglePresenterWindow() }
        button.setAccessibilityIdentifier("simulator.presenter")
        return button
    }()

    private var presenter: SimulatorPresenterWindowController?
    /// Phones watching this device through screen sharing (`ScreenShareCenter`). Each keeps
    /// frames flowing the way the presenter window does, and none of them owns the device.
    private var shareConsumers = SharedScreenConsumers()
    /// When the picture on screen was captured, for a phone that arrives while it is shown.
    private var shownFrameTime = SharedScreenTime.now
    /// Shows a presenter window. A test seam: a hosted test builds the window but never orders it
    /// on screen.
    private let showPresenterWindow: @MainActor (SimulatorPresenterWindowController) -> Void
    private var screenMenuSession: AnyObject?

    private var annotationMenuSession: AnyObject?

    /// Whether the person is placing their own note pins on the device.
    private var isAnnotatingNotes = false
    /// The floating note editor while one is open, and the note it edits.
    private var noteEditor: BrowserAnnotationEditor?
    private var editingNoteID: ImageAnnotation.ID?
    private let annotationStore = SimulatorAnnotationStore.shared

    /// The session these notes are handed to when the person presses Send. Set by the display pane.
    var annotationSessionID: SessionID?
    private var isSendingNotes = false
    private var exportConfirmationTimer: Timer?

    /// The band that says annotation mode is on, what a click does in it and how to leave. It
    /// replaced a floating "Annotating · Esc to finish" button over the device's status bar, which
    /// covered device content and read as part of the app under it.
    private var annotationBand: PaneNoticeView?
    /// Whether the band currently offers Clear All — rebuilt only when that changes.
    private var annotationBandOffersClear = false
    private lazy var screenTopToControlRow = screenView.topAnchor.constraint(
        equalTo: isWorkspaceMember ? workspaceContentTop.bottomAnchor : controlRow.bottomAnchor,
        constant: isWorkspaceMember ? 0 : Design.Spacing.medium
    )

    /// Where a member's content starts: under its device name beside peers, at its top alone.
    /// The screen and the annotation band both hang from this, so a role change never has to
    /// know which of them is showing.
    private let workspaceContentTop = NSLayoutGuide()
    /// One band for the name whether or not it wears the selected plate, so selecting a member
    /// never moves its screen relative to its neighbours'.
    private let workspaceTitleBand = NSLayoutGuide()
    private lazy var workspaceTitleBandHeight = workspaceTitleBand.heightAnchor.constraint(
        equalToConstant: Design.Size.choiceHeight
    )
    private var workspaceTitledConstraints: [NSLayoutConstraint] = []
    private var workspaceUntitledConstraints: [NSLayoutConstraint] = []
    private var workspaceAspectConstraint: NSLayoutConstraint?
    private var workspaceScreenAspect: CGFloat = SimulatorWorkspaceGeometry.defaultPortraitAspect
    private var reportedWorkspaceName: String?

    /// The device's name above its screen beside peers. A click selects the member without
    /// sending the device a tap; the selected one wears the control plate.
    private lazy var workspaceTitle: ThemedButton = {
        let button = ThemedButton(title: "", target: self, action: #selector(selectFromWorkspaceTitle))
        button.emphasis = .tertiary
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.setAccessibilityIdentifier("simulator.workspace.member")
        button.isHidden = true
        return button
    }()

    private lazy var workspaceTileMenuButton: ThemedIconButton = {
        let button = ThemedIconButton(symbolName: "chevron.down", accessibility: L10n.string("Device Options"),
                                      target: .besidePrimary, inkSource: .chrome)
        button.presentsMenu = true
        button.toolTip = L10n.string("Device Options")
        button.setAccessibilityIdentifier("simulator.workspace.memberOptions")
        button.isHidden = true
        button.onPress = { [weak self] in self?.showMemberMenu() }
        return button
    }()

    /// Removes this member from its workspace. Set by the workspace; the tile offers it with an
    /// ✕ in its top corner while the pointer is over it.
    var onWorkspaceRemove: (() -> Void)?
    private var workspaceTileIsHovered = false
    private var workspaceHoverArea: NSTrackingArea?

    /// Fades in while the pointer is over the tile, as a tab's close button does. Screen readers
    /// and the device's options menu reach the same action at any time.
    private lazy var workspaceRemoveButton: ThemedIconButton = {
        let title = L10n.format("Remove %@ from Workspace", workspaceDeviceName)
        let button = ThemedIconButton(symbolName: "xmark", accessibility: title,
                                      target: .besidePrimary, inkSource: .chrome)
        button.toolTip = title
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setAccessibilityIdentifier("simulator.workspace.memberRemove")
        button.isHidden = true
        button.alphaValue = 0
        button.onPress = { [weak self] in self?.onWorkspaceRemove?() }
        return button
    }()

    private lazy var workspaceTitleActions: NSStackView = {
        let stack = NSStackView(views: [workspaceTitle, workspaceTileMenuButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = Design.Spacing.hairline
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    /// Called when the name the workspace shows for this member changes.
    var onWorkspaceIdentityChange: (() -> Void)?

    /// The name the workspace shows for this member, whatever state its lease is in.
    var workspaceDeviceName: String {
        switch presentationState {
        case .ready(let device): return device.name
        case .preparing(let id): return devices.first(where: { $0.id == id })?.name ?? platformTraits.placeholderName
        case .idle, .discovering, .failed:
            if let id = selectedDeviceID, let device = devices.first(where: { $0.id == id }) { return device.name }
            if let device = lease?.device { return device.name }
            return L10n.string("Choose Simulator")
        }
    }

    /// Height a member spends beside its screen: its name and status line. The workspace uses it
    /// to compare arrangements by the screen each one would actually leave.
    var workspaceChromeHeight: CGFloat {
        let title = workspaceRole == .solo ? 0 : Design.Size.choiceHeight + Design.Spacing.small
        return title + Design.Spacing.small + statusLabel.intrinsicContentSize.height
    }

    /// The name band follows the theme's control height; the workspace calls this on a switch.
    func refreshWorkspaceMetrics() {
        guard isWorkspaceMember, isViewLoaded else { return }
        if workspaceTitleBandHeight.constant != Design.Size.choiceHeight {
            workspaceTitleBandHeight.constant = Design.Size.choiceHeight
        }
    }

    @objc private func selectFromWorkspaceTitle() { onFocusRequest?() }

    override func mouseEntered(with event: NSEvent) {
        guard event.trackingArea === workspaceHoverArea else { return super.mouseEntered(with: event) }
        workspaceTileIsHovered = true
        applyWorkspaceHover()
    }

    override func mouseExited(with event: NSEvent) {
        guard event.trackingArea === workspaceHoverArea else { return super.mouseExited(with: event) }
        workspaceTileIsHovered = false
        applyWorkspaceHover()
    }

    /// The pointer over the tile, for render and behaviour tests that cannot move one.
    var workspaceTileIsHoveredForTesting: Bool {
        get { workspaceTileIsHovered }
        set { workspaceTileIsHovered = newValue; applyWorkspaceHover() }
    }

    private func applyWorkspaceHover() {
        let shown = workspaceTileIsHovered && !workspaceRemoveButton.isHidden
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Design.Motion.quick
            workspaceRemoveButton.animator().alphaValue = shown ? 1 : 0
        }
    }

    private lazy var noteSendBar: AnnotationSendBar = {
        let bar = AnnotationSendBar()
        bar.onSend = { [weak self] in self?.sendPendingNotes() }
        bar.isHidden = true
        return bar
    }()

    /// Delivered notes are removed; every remaining nonempty note is pending.
    private var pendingNotes: [ImageAnnotation] {
        screenView.noteMarks.filter { !$0.note.isEmpty }
    }

    /// Whether the accessibility inspector overlay is on. Reading the tree is a host-side call, so
    /// this is a manual refresh (toggle) in Phase 1 rather than a per-frame poll.
    private var isInspecting = false

    /// Capture first (screenshot, record), then what draws over the device (touches, notes,
    /// element outlines), then where it is shown (the presenter window), then its diagnostics
    /// and connection (logs, control, refresh). The related icon actions share the compact
    /// toolbar spacing; leaving each as a separate row member makes one added action widen the
    /// protected 420-point display pane. Device settings live with the hardware buttons under
    /// the screen.
    private lazy var actionButtons = ControlButtonGroupView(buttons: [
        captureButton, recordButton, showTouchesButton, annotateButton,
        inspectButton, presenterButton, logsButton, controlButton, retryButton,
    ], spacing: Design.Spacing.hairline)

    private lazy var controlRow = ControlRowView(
        leading: [deviceChip],
        trailing: [actionButtons]
    )

    /// The shared workspace header must also fit the protected 260-point pane. Keep the two
    /// capture controls and Device Logs visible; expose the remaining actions through the menu.
    private lazy var workspaceActionButtons = ControlButtonGroupView(
        buttons: [captureButton, recordButton, logsButton, workspaceMenuButton],
        spacing: Design.Spacing.hairline
    )

    private lazy var workspaceMenuButton: ThemedIconButton = {
        let button = ThemedIconButton(symbolName: "ellipsis", accessibility: L10n.string("Simulator Options"),
                                      target: .inline, inkSource: .chrome)
        button.presentsMenu = true
        button.setAccessibilityIdentifier("simulator.workspace.options")
        button.onPress = { [weak self] in self?.showWorkspaceMenu() }
        return button
    }()

    private var workspaceMenuSession: AnyObject?

    private func showWorkspaceMenu() {
        let entries = workspaceHeaderMenuEntries()
        guard !entries.isEmpty else { return }
        workspaceMenuSession = ThemedMenuPresenter.present(
            ThemedMenuPresentation(entries: entries, minimumWidth: Self.menuWidth),
            from: workspaceMenuButton, selectedEntryIndex: nil,
            onChoose: { _, item in item.onChoose?() },
            onDismiss: { [weak self] in self?.workspaceMenuSession = nil }
        )
    }

    private func showMemberMenu() {
        onFocusRequest?()
        workspaceMenuSession = ThemedMenuPresenter.present(
            ThemedMenuPresentation(entries: memberMenuEntries(), minimumWidth: Self.menuWidth),
            from: workspaceTileMenuButton, selectedEntryIndex: nil,
            onChoose: { _, item in item.onChoose?() },
            onDismiss: { [weak self] in self?.workspaceMenuSession = nil }
        )
    }

    func workspaceHeaderMenuEntries() -> [ThemedMenuEntry] {
        let overflow = workspaceOverflowMenu?() ?? []
        guard workspaceRole != .solo else {
            return overflow.isEmpty ? memberMenuEntries() : overflow + [.separator] + memberMenuEntries()
        }
        var entries: [ThemedMenuEntry] = overflow
        if !entries.isEmpty, !workspaceHeaderShowsLayout { entries.append(.separator) }
        entries += workspaceHeaderShowsLayout ? [] : (workspaceLayoutMenu?() ?? [])
        if !entries.isEmpty { entries.append(.separator) }
        entries += sharedTouchSettingEntries()
        return entries
    }

    func memberMenuEntries() -> [ThemedMenuEntry] {
        if noteEditor != nil { commitNoteEditor() }
        let request = SimulatorScreenView.ContextMenuRequest(anchor: .control, point: nil, noteID: nil)
        var entries = screenMenuEntries(for: request, includesNotes: true, includesWorkspaceActions: false,
                                        includesSharedTouchSettings: workspaceRole == .solo)
        entries.append(.separator)
        // Device Logs keeps its own button in the header; these two have none there.
        for button in [controlButton, retryButton] {
            guard let title = button.accessibilityLabel() else { continue }
            entries.append(.item(ThemedMenuItem(
                title: title,
                isSelected: button.isSelected,
                isEnabled: button.isEnabled,
                onChoose: { [weak button] in button?.onPress?() }
            )))
        }
        if let extras = workspaceMenuExtras?(), !extras.isEmpty {
            entries.append(.separator)
            entries += extras
        }
        return entries
    }

    private func sharedTouchSettingEntries() -> [ThemedMenuEntry] {
        [
            .item(ThemedMenuItem(
                title: L10n.string("Show Touches"), isSelected: showTouches,
                onChoose: { [weak self] in self?.toggleShowTouches() }
            )),
            .item(ThemedMenuItem(title: L10n.string("Touch Style"), submenu: touchStyleEntries())),
        ]
    }

    private func makeHardwareButton(
        symbol: String,
        title: String,
        identifier: String,
        button: SimulatorBridgeButton,
        shortcut: KeyboardShortcut
    ) -> ThemedIconButton {
        let control = ThemedIconButton(
            symbolName: symbol,
            accessibility: title,
            target: .device,
            inkSource: .chrome
        )
        control.toolTip = L10n.format("%1$@ (%2$@)", title, shortcut.displayString)
        control.setAccessibilityIdentifier(identifier)
        control.onPress = { [weak self] in self?.submitInput(.button(button)) }
        return control
    }

    private lazy var homeButton = makeHardwareButton(
        symbol: "house", title: L10n.string("Home"),
        identifier: "simulator.button.home", button: .home,
        shortcut: SimulatorPaneShortcuts.home
    )
    private lazy var lockButton = makeHardwareButton(
        symbol: "lock", title: L10n.string("Lock"),
        identifier: "simulator.button.lock", button: .lock,
        shortcut: SimulatorPaneShortcuts.lock
    )
    private lazy var sideButton = makeHardwareButton(
        symbol: "power", title: L10n.string("Side button"),
        identifier: "simulator.button.side", button: .side,
        shortcut: SimulatorPaneShortcuts.sideButton
    )
    private lazy var volumeDownButton = makeHardwareButton(
        symbol: "speaker.minus", title: L10n.string("Volume down"),
        identifier: "simulator.button.volumeDown", button: .volumeDown,
        shortcut: SimulatorPaneShortcuts.volumeDown
    )
    private lazy var volumeUpButton = makeHardwareButton(
        symbol: "speaker.plus", title: L10n.string("Volume up"),
        identifier: "simulator.button.volumeUp", button: .volumeUp,
        shortcut: SimulatorPaneShortcuts.volumeUp
    )

    private lazy var backButton = makeHardwareButton(
        symbol: "arrow.uturn.backward", title: L10n.string("Back"),
        identifier: "simulator.button.back", button: .back,
        shortcut: SimulatorPaneShortcuts.back
    )
    private lazy var overviewButton = makeHardwareButton(
        symbol: "square.on.square", title: L10n.string("Overview"),
        identifier: "simulator.button.overview", button: .overview,
        shortcut: SimulatorPaneShortcuts.overview
    )
    private lazy var powerButton = makeHardwareButton(
        symbol: "power", title: L10n.string("Power"),
        identifier: "simulator.button.power", button: .lock,
        shortcut: SimulatorPaneShortcuts.power
    )
    private lazy var rotateLeftButton = makeHardwareButton(
        symbol: "rotate.left", title: L10n.string("Rotate Left"),
        identifier: "simulator.button.rotateLeft", button: .rotateLeft,
        shortcut: SimulatorPaneShortcuts.rotateLeft
    )
    private lazy var rotateRightButton = makeHardwareButton(
        symbol: "rotate.right", title: L10n.string("Rotate Right"),
        identifier: "simulator.button.rotateRight", button: .rotateRight,
        shortcut: SimulatorPaneShortcuts.rotateRight
    )

    /// Every platform's buttons in one order that reads correctly for each once the others are
    /// hidden: iOS is Home, Lock, Side, volume; Android is Back, Home, Overview, Power, volume,
    /// then rotation.
    private var allHardwareButtons: [ThemedIconButton] {
        [backButton, homeButton, overviewButton, lockButton, powerButton, sideButton,
         volumeDownButton, volumeUpButton, rotateLeftButton, rotateRightButton]
    }

    /// The buttons the held device actually has.
    private var hardwareButtons: [ThemedIconButton] { allHardwareButtons.filter { !$0.isHidden } }

    var platformTraits: SimulatorPlatformTraits {
        SimulatorPlatformTraits.traits(for: selectedDeviceID?.platform ?? .iOSSimulator)
    }

    /// Shows the held device's own buttons. Lock and Power are the same bridge button; which one
    /// is shown is the platform's name for it.
    private func applyPlatformButtons() {
        let traits = platformTraits
        let shown: [ThemedIconButton: Bool] = [
            backButton: traits.buttons.contains(.back),
            homeButton: traits.buttons.contains(.home),
            overviewButton: traits.buttons.contains(.overview),
            lockButton: traits.buttons.contains(.lock) && !traits.platform.isAndroid,
            powerButton: traits.buttons.contains(.lock) && traits.platform.isAndroid,
            sideButton: traits.buttons.contains(.side),
            volumeDownButton: traits.buttons.contains(.volumeDown),
            volumeUpButton: traits.buttons.contains(.volumeUp),
            rotateLeftButton: traits.buttons.contains(.rotateLeft),
            rotateRightButton: traits.buttons.contains(.rotateRight),
        ]
        var changed = false
        for (button, isShown) in shown where button.isHidden == isShown {
            button.isHidden = !isShown
            changed = true
        }
        guard changed else { return }
        (hardwareButtonRow as? SimulatorHardwareControlsView)?.buttonsChanged()
        logsButton.isHidden = !traits.hasDeviceLogs
    }

    /// Names the pane's own controls for the held device, once per platform change.
    private func applyPlatformWording() {
        let traits = platformTraits
        let namesDevice = traits.platform.isAndroid
        guard screenView.namesDevice != namesDevice else { return }
        screenView.namesDevice = namesDevice
        recoveryView?.namesDevice = namesDevice
        retryButton.setSymbol("arrow.clockwise", accessibility: traits.string(.refresh))
        retryButton.toolTip = traits.string(.refresh)
        workspaceMenuButton.setSymbol("ellipsis", accessibility: traits.string(.options))
        presenter?.screenView.namesDevice = namesDevice
    }

    /// Each chord presses its button rather than calling the action beside it, so a shortcut is
    /// enabled, consented and fails closed exactly as a click on that button would. A button the
    /// held device does not have claims no chord.
    private var shortcutButtons: [(shortcut: KeyboardShortcut, button: ThemedIconButton)] {
        [
            (SimulatorPaneShortcuts.home, homeButton),
            (SimulatorPaneShortcuts.lock, lockButton),
            (SimulatorPaneShortcuts.sideButton, sideButton),
            (SimulatorPaneShortcuts.volumeUp, volumeUpButton),
            (SimulatorPaneShortcuts.volumeDown, volumeDownButton),
            (SimulatorPaneShortcuts.back, backButton),
            (SimulatorPaneShortcuts.overview, overviewButton),
            (SimulatorPaneShortcuts.power, powerButton),
            (SimulatorPaneShortcuts.rotateLeft, rotateLeftButton),
            (SimulatorPaneShortcuts.rotateRight, rotateRightButton),
            (SimulatorPaneShortcuts.toggleAppearance, appearanceButton),
        ].filter { !$0.button.isHidden }
    }

    /// The device's hardware buttons, then its appearance. A press converges on the same consented
    /// input path as a tap, so it asks for control the first time and fails closed when the lease
    /// or consent is gone. Appearance is a device setting rather than HID input, and sits apart.
    private lazy var hardwareButtonRow: NSView = {
        if isWorkspaceMember {
            let group = SimulatorHardwareControlsView(buttons: allHardwareButtons + [appearanceButton])
            group.setAccessibilityIdentifier("simulator.hardwareButtons")
            return group
        }
        let stack = NSStackView(views: allHardwareButtons + [appearanceButton])
        stack.orientation = .horizontal
        stack.spacing = Design.Spacing.large
        stack.setCustomSpacing(Design.Spacing.pane, after: volumeUpButton)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setAccessibilityIdentifier("simulator.hardwareButtons")
        return stack
    }()

    private lazy var screenView: SimulatorScreenView = {
        let preview = SimulatorScreenView()
        preview.onFocus = { [weak self] in self?.onFocusRequest?() }
        preview.setAccessibilityLabel(L10n.string("Simulator screen"))
        preview.setAccessibilityIdentifier("simulator.screen")
        preview.onTap = { [weak self] point in
            self?.submitInput(.tap(x: Double(point.x), y: Double(point.y)))
        }
        preview.onTouchBegan = { [weak self] point in self?.beginTouchStream(at: point) }
        preview.onTouchMoved = { [weak self] point in self?.moveTouchStream(to: point) }
        preview.onTouchEnded = { [weak self] point in self?.endTouchStream(at: point) }
        preview.onScroll = { [weak self] point, deltaX, deltaY in
            self?.onFocusRequest?()
            self?.scrollDevice(at: point, deltaX: deltaX, deltaY: deltaY)
        }
        preview.onText = { [weak self] text in self?.onFocusRequest?(); self?.submitInput(.text(text)) }
        preview.onAddNote = { [weak self] point in self?.addNote(at: point) }
        preview.onSelectNote = { [weak self] id in self?.selectNote(id) }
        preview.onDeleteNote = { [weak self] id in self?.deleteHoveredNote(id) }
        preview.onClearAllNotes = { [weak self] in self?.clearAllNotes() }
        preview.onCommandReturn = { [weak self] in self?.sendPendingNotes() }
        preview.onContextMenu = { [weak self] request in
            guard let self else { return false }
            return self.presentScreenMenu(request, from: self.screenView, includesNotes: true)
        }
        return preview
    }()

    private lazy var statusLabel: NSTextField = {
        let label = NSTextField(labelWithString: "")
        label.translatesAutoresizingMaskIntoConstraints = false
        label.applyFont(.detail())
        label.textColor = Design.Text.tertiary
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setAccessibilityIdentifier("simulator.status")
        return label
    }()

    init(
        preferredDeviceID: SimulatorDeviceID? = nil,
        isWorkspaceMember: Bool = false,
        control: any SimulatorControlling,
        leaseManager: (any SimulatorLeaseManaging)? = nil,
        streamCoordinator: any SimulatorLiveStreamCoordinating = PlatformRoutingStreamCoordinator.shared,
        inputAuthorizer: any SimulatorInputAuthorizing = SimulatorInputConsentController.shared,
        hiddenTransportGrace: Duration? = nil,
        liveFrameWait: Duration? = nil,
        touchPreferences: SimulatorTouchPreferences? = nil,
        recordingDirectory: URL? = nil,
        revealCapture: (@MainActor (URL) -> Void)? = nil,
        showPresenterWindow: (@MainActor (SimulatorPresenterWindowController) -> Void)? = nil
    ) {
        self.isWorkspaceMember = isWorkspaceMember
        self.preferredDeviceID = preferredDeviceID
        self.control = control
        self.leaseManager = leaseManager ?? SimulatorLeaseManager(control: control)
        self.streamCoordinator = streamCoordinator
        self.inputAuthorizer = inputAuthorizer
        self.hiddenTransportGrace = hiddenTransportGrace ?? Timing.hiddenTransportGrace
        self.liveFrameWait = liveFrameWait ?? Timing.liveFrameWait
        self.touchPreferences = touchPreferences ?? .shared
        self.recordingDirectory = recordingDirectory
        self.revealCapture = revealCapture ?? { SimulatorCaptureSaver.reveal($0) }
        self.showPresenterWindow = showPresenterWindow ?? { $0.showWindow(nil) }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = KeyEquivalentScopeView()
        root.setAccessibilityIdentifier("simulator.pane")
        root.onKeyEquivalent = { [weak self] event in self?.performSimulatorShortcut(event) ?? false }
        view = root
    }

    func performSimulatorShortcut(_ event: NSEvent) -> Bool {
        onFocusRequest?()
        let modifiers = event.modifierFlags.intersection(KeyboardShortcut.eventModifierMask)
        if event.keyCode == 53, modifiers.isEmpty {
            if noteEditor != nil { cancelNoteEditor(); return true }
            if isAnnotatingNotes { finishAnnotating(); return true }
        }
        if (event.keyCode == 36 || event.keyCode == 76), modifiers == .command,
           noteEditor != nil || !pendingNotes.isEmpty {
            sendPendingNotes()
            return true
        }
        guard let match = shortcutButtons.first(where: { $0.shortcut.matches(event) }) else {
            return false
        }
        // Claimed even while the button is unavailable: a focused device pane must not hand ⇧⌘B
        // on to the Browser command just because its stream is reconnecting.
        _ = match.button.performPrimaryAction()
        return true
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        touchPreferencesObserver = NotificationCenter.default.addObserver(
            forName: SimulatorTouchPreferences.didChange,
            object: touchPreferences,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyTouchPreferences() }
        }
        applyTouchPreferences()
        refreshCaptureButton()
        refreshRecordingPresentation()
        refreshPresenterButton()
        renderState()
    }

    private func setupUI() {
        if isWorkspaceMember {
            setupWorkspaceMemberUI()
            return
        }
        view.addSubview(controlRow)
        view.addSubview(screenView)
        view.addSubview(hardwareButtonRow)
        view.addSubview(statusLabel)
        view.addSubview(noteSendBar)
        view.addSubview(recordingBadge)

        NSLayoutConstraint.activate([
            // Over the device's top centre — the status bar's quietest spot, and the margin above
            // the device whenever the pane is taller than the device's aspect.
            recordingBadge.centerXAnchor.constraint(equalTo: screenView.centerXAnchor),
            recordingBadge.topAnchor.constraint(equalTo: screenView.topAnchor,
                                                constant: Design.Spacing.small),
            recordingBadge.widthAnchor.constraint(lessThanOrEqualTo: screenView.widthAnchor),
            // Floats over the framebuffer's bottom-trailing while annotating, like the browser's.
            noteSendBar.trailingAnchor.constraint(
                equalTo: screenView.trailingAnchor,
                constant: -Design.Spacing.medium
            ),
            noteSendBar.bottomAnchor.constraint(
                equalTo: screenView.bottomAnchor,
                constant: -Design.Spacing.medium
            ),

            controlRow.topAnchor.constraint(
                equalTo: view.topAnchor,
                constant: Design.Spacing.medium
            ),
            controlRow.leadingAnchor.constraint(
                equalTo: view.leadingAnchor,
                constant: Design.Spacing.inset
            ),
            controlRow.trailingAnchor.constraint(
                equalTo: view.trailingAnchor,
                constant: -Design.Spacing.inset
            ),

            screenTopToControlRow,
            screenView.leadingAnchor.constraint(
                equalTo: view.leadingAnchor,
                constant: Design.Spacing.inset
            ),
            screenView.trailingAnchor.constraint(
                equalTo: view.trailingAnchor,
                constant: -Design.Spacing.inset
            ),
            screenView.bottomAnchor.constraint(
                equalTo: hardwareButtonRow.topAnchor,
                constant: -Design.Spacing.medium
            ),

            hardwareButtonRow.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hardwareButtonRow.bottomAnchor.constraint(
                equalTo: statusLabel.topAnchor,
                constant: -Design.Spacing.medium
            ),

            statusLabel.leadingAnchor.constraint(
                equalTo: view.leadingAnchor,
                constant: Design.Spacing.inset
            ),
            statusLabel.trailingAnchor.constraint(
                equalTo: view.trailingAnchor,
                constant: -Design.Spacing.inset
            ),
            statusLabel.bottomAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.bottomAnchor,
                constant: -Design.Spacing.medium
            )
        ])
    }

    /// A member hugs its device: the screen view is exactly the frame's aspect, as wide as the
    /// tile allows, with the name above it and the status line under it. The pixels are therefore
    /// never letterboxed inside the view, so the status line cannot strand itself at the bottom of
    /// a tall tile and the selected name sits directly over the screen it names.
    private func setupWorkspaceMemberUI() {
        view.addLayoutGuide(workspaceContentTop)
        view.addLayoutGuide(workspaceTitleBand)
        for child in [workspaceTitleActions, workspaceRemoveButton, screenView, statusLabel, noteSendBar, recordingBadge] {
            view.addSubview(child)
        }
        let hoverArea = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self, userInfo: nil)
        view.addTrackingArea(hoverArea)
        workspaceHoverArea = hoverArea
        let fillsWidth = screenView.widthAnchor.constraint(equalTo: view.widthAnchor)
        fillsWidth.priority = .defaultHigh - 10
        // Just below required: a tile briefly smaller than its own chrome clips rather than
        // breaking the aspect, and the width wish yields to it first.
        let staysInside = statusLabel.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor)
        staysInside.priority = .required - 1
        workspaceTitledConstraints = [
            workspaceContentTop.bottomAnchor.constraint(equalTo: workspaceTitleBand.bottomAnchor, constant: Design.Spacing.small),
        ]
        workspaceUntitledConstraints = [workspaceContentTop.heightAnchor.constraint(equalToConstant: 0)]
        NSLayoutConstraint.activate([
            workspaceContentTop.topAnchor.constraint(equalTo: view.topAnchor),
            workspaceTitleBand.topAnchor.constraint(equalTo: view.topAnchor),
            workspaceTitleBandHeight,
            workspaceTitleActions.centerYAnchor.constraint(equalTo: workspaceTitleBand.centerYAnchor),
            workspaceTitleActions.centerXAnchor.constraint(equalTo: screenView.centerXAnchor),
            workspaceTitleActions.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor),
            workspaceTitleActions.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor),
            // The ✕ sits over the screen's top corner; the name gives way to it rather than run under.
            workspaceRemoveButton.centerYAnchor.constraint(equalTo: workspaceTitleBand.centerYAnchor),
            workspaceRemoveButton.trailingAnchor.constraint(equalTo: screenView.trailingAnchor),
            workspaceTitleActions.trailingAnchor.constraint(lessThanOrEqualTo: workspaceRemoveButton.leadingAnchor,
                                                           constant: -Design.Spacing.hairline),
            screenTopToControlRow,
            screenView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            screenView.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor),
            fillsWidth,
            statusLabel.topAnchor.constraint(equalTo: screenView.bottomAnchor, constant: Design.Spacing.small),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            staysInside,
            recordingBadge.centerXAnchor.constraint(equalTo: screenView.centerXAnchor),
            recordingBadge.topAnchor.constraint(equalTo: screenView.topAnchor, constant: Design.Spacing.small),
            recordingBadge.widthAnchor.constraint(lessThanOrEqualTo: screenView.widthAnchor),
            noteSendBar.trailingAnchor.constraint(equalTo: screenView.trailingAnchor, constant: -Design.Spacing.medium),
            noteSendBar.bottomAnchor.constraint(equalTo: screenView.bottomAnchor, constant: -Design.Spacing.medium),
        ])
        applyWorkspaceScreenAspect()
        applyWorkspaceRole()
    }

    private func applyWorkspaceRole() {
        guard isWorkspaceMember else { return }
        let titled = workspaceRole != .solo
        workspaceTitle.isHidden = !titled
        workspaceTileMenuButton.isHidden = !titled
        workspaceRemoveButton.isHidden = !titled || onWorkspaceRemove == nil
        applyWorkspaceHover()
        NSLayoutConstraint.deactivate(titled ? workspaceUntitledConstraints : workspaceTitledConstraints)
        NSLayoutConstraint.activate(titled ? workspaceTitledConstraints : workspaceUntitledConstraints)
        let selected = workspaceRole == .selected
        workspaceTitle.emphasis = selected ? .secondary : .tertiary
        workspaceTitle.setAccessibilityValue(selected ? L10n.string("Selected") : nil)
        refreshWorkspaceMetrics()
        renderState()
    }

    /// Re-made only when the confirmed frame's shape changes (a rotation), never per frame.
    private func applyWorkspaceScreenAspect() {
        guard isWorkspaceMember, isViewLoaded else { return }
        workspaceAspectConstraint?.isActive = false
        let constraint = screenView.heightAnchor.constraint(
            equalTo: screenView.widthAnchor, multiplier: 1 / workspaceScreenAspect
        )
        constraint.isActive = true
        workspaceAspectConstraint = constraint
    }

    /// A workspace yields dormant helpers immediately when another session needs its capacity.
    /// Recording and presenter viewers retain their exact device and are never preempted.
    func relinquishUnwatchedTransport() {
        guard !wantsFrames, agentCommandTasks.isEmpty else { return }
        hiddenTransportReleaseTask?.cancel()
        hiddenTransportReleaseTask = nil
        stopTransport()
    }

    /// The display host states visibility explicitly because AppKit keeps tab controllers as
    /// children while their views are detached. Hidden means zero framebuffer requests.
    func setPresented(_ presented: Bool) {
        guard presented != isPresented else { return }
        isPresented = presented
        if presented {
            updateCaptureModifiers(NSEvent.modifierFlags)
            captureModifierMonitor.install(
                matching: [.flagsChanged, .leftMouseDown, .keyDown, .appKitDefined]
            ) { [weak self] event in
                guard let self else { return event }
                // Activation can follow a Control release in another app, where no local
                // flagsChanged event was delivered. Resample the keyboard on that transition.
                if event.type == .appKitDefined {
                    self.updateCaptureModifiers(NSEvent.modifierFlags)
                } else if event.type == .flagsChanged || event.window === self.view.window {
                    self.updateCaptureModifiers(event.modifierFlags)
                }
                return event
            }
            hiddenTransportReleaseTask?.cancel()
            hiddenTransportReleaseTask = nil
            if requiresLeaseRefresh {
                // A tab switch is not proof that an unavailable device came back.
                renderState()
                return
            } else if let lease {
                presentationState = .ready(lease.device)
                // The stream can drop while the pane is hidden (a helper loss, or a background
                // install/launch), which parks it on the screenshot fallback. Reconnecting the
                // direct transport on the way back in means the returning pane is controllable on
                // the first click, instead of spending that click to reconnect. A healthy hidden
                // stream is not on the fallback, so this is a no-op there and `startFrameLoop`
                // simply re-shows it.
                reconnectTransportForInputIfNeeded(on: lease.device.id)
                startFrameLoop()
            } else if preparationTask == nil {
                prepare(preferredDeviceID)
            }
        } else {
            // Hiding the pane ends the Mac's own gesture; a phone's finger is not the pane's to lift.
            if touchStreamOwner == .local { cancelWorkspaceTouch() }
            captureModifierMonitor.remove()
            releaseFramesIfUnwatched()
        }
        renderState()
    }

    /// The pane, its presenter window and a touch-inclusive recording each hold the stream open;
    /// the last of them to go stops asking for frames and starts the hidden-transport grace.
    private func releaseFramesIfUnwatched() {
        guard !wantsFrames else { return }
        stopFrameLoop()
        scheduleHiddenTransportRelease()
    }

    /// Explicit tab/session teardown. A user-owned boot stays running; a Threading-owned boot is
    /// handed back through the lease capability without retaining this controller.
    func terminate() {
        ThemedMenuPresenter.dismiss(recoveryMenuSession)
        recoveryMenuSession = nil
        recoveryDiscoveryTask?.cancel()
        recoveryDiscoveryTask = nil
        captureModifierMonitor.remove()
        if let touchPreferencesObserver {
            NotificationCenter.default.removeObserver(touchPreferencesObserver)
            self.touchPreferencesObserver = nil
        }
        // A movie left unfinished is unplayable; closing the tab finishes it where it stands.
        if isRecording { stopRecording() }
        closePresenterWindow()
        shareConsumers.goAway(from: self)
        isPresented = false
        hiddenTransportReleaseTask?.cancel()
        hiddenTransportReleaseTask = nil
        preparationTask?.cancel()
        preparationTask = nil
        preparationGeneration += 1
        finishPreparation(.failure("The Simulator pane was closed."))
        agentCommandTasks.values.forEach { $0.cancel() }
        agentCommandTasks.removeAll()
        stopTransport()
        let releasedLease = lease
        if let releasedLease { SimulatorDeviceTransactions.shared.unregister(self, from: releasedLease.device.id) }
        lease = nil
        guard let releasedLease else { return }
        Task { await leaseManager.release(releasedLease) }
    }

    func selectDevice(_ id: SimulatorDeviceID) {
        guard id != selectedDeviceID else { return }
        // A recording is of one device; switching ends it rather than splicing another in.
        if isRecording { stopRecording() }
        if noteEditor != nil { commitNoteEditor() }
        setAnnotatingNotes(false)
        screenView.noteMarks = []
        screenView.selectedNoteID = nil
        updateSendBar()
        controlActivity = .idle
        preferredDeviceID = id
        prepare(id, releasingCurrentLease: true)
    }

    /// Which platform this pane's automatic choice comes from, set before its first preparation so
    /// a tab opened for Android never boots an iPhone on the way.
    func setAutomaticPlatform(android: Bool) {
        automaticChoiceIsAndroid = android
    }

    /// One fresh read of every platform's catalogue, for a workspace adding a member beside this
    /// one. It runs off main like every other discovery, once per explicit request.
    func refreshWorkspaceCatalogue() async throws -> [SimulatorDevice] {
        let devices = try await leaseManager.availableDevices()
        self.devices = devices
        return devices
    }

    /// Agent commands enter through the same lease as the visible pane. This is the adoption
    /// boundary: the agent asks Threading for a device instead of launching Simulator.app and
    /// cannot accidentally create a second, invisible CoreSimulator owner.
    func prepareForAgent(
        deviceID: SimulatorDeviceID?,
        preferAndroid: Bool? = nil,
        completion: @escaping @MainActor @Sendable (
            SimulatorPaneAgentResult<SimulatorDeviceLease>
        ) -> Void
    ) {
        if let preferAndroid, deviceID == nil {
            automaticChoiceIsAndroid = preferAndroid
            // An adopted device of the other platform does not answer a request for this one.
            if let lease, lease.device.platform.isAndroid != preferAndroid {
                preparationCompletions.append(completion)
                preferredDeviceID = nil
                prepare(nil, releasingCurrentLease: true)
                return
            }
        }
        if !requiresLeaseRefresh, let lease, deviceID == nil || lease.device.id == deviceID {
            reconnectTransportForInputIfNeeded(on: lease.device.id)
            completion(.success(lease))
            return
        }

        preparationCompletions.append(completion)
        if preparationTask != nil, deviceID == nil || preferredDeviceID == deviceID {
            return
        }

        let targetID = deviceID ?? selectedDeviceID
        let refresh = requiresLeaseRefresh && lease?.device.id == targetID
        preferredDeviceID = targetID
        prepare(targetID, releasingCurrentLease: lease != nil, refreshingCurrentLease: refresh)
    }

    func installAndLaunchForAgent(
        applicationURL: URL,
        bundleIdentifier: String,
        arguments: [String],
        completion: @escaping @MainActor @Sendable (
            SimulatorPaneAgentResult<SimulatorLaunchReceipt>
        ) -> Void
    ) {
        guard let lease else {
            completion(.failure("Call simulator_prepare before installing an app."))
            return
        }
        let deviceID = lease.device.id
        let control = control
        runAgentCommand { [weak self] in
            guard let self else { return }
            // CoreSimulator does not serialize its public simctl mutations against the private
            // framebuffer service for us. Keeping the adopted stream open while install/launch
            // runs can wedge both services: the helper remains connected but sends no frames,
            // while simctl never answers. Quiesce the one pane-owned transport for the bounded
            // public mutation, then establish a fresh stream against the launched process.
            self.stopTransport()
            SimulatorDeviceTransactions.shared.begin(on: deviceID)
            defer { SimulatorDeviceTransactions.shared.end(on: deviceID) }
            do {
                let receipt = try await control.installAndLaunch(
                    applicationURL: applicationURL,
                    bundleIdentifier: bundleIdentifier,
                    on: deviceID,
                    arguments: arguments
                )
                try Task.checkCancellation()
                guard self.lease?.device.id == deviceID else {
                    completion(.failure("The selected Simulator changed during launch."))
                    return
                }
                completion(.success(receipt))
            } catch is CancellationError {
                completion(.failure("The Simulator launch was cancelled."))
            } catch {
                completion(.failure(error.localizedDescription))
            }
        }
    }

    func screenshotForAgent(
        completion: @escaping @MainActor @Sendable (
            SimulatorPaneAgentResult<SimulatorPaneScreenshot>
        ) -> Void
    ) {
        guard let device = lease?.device else {
            completion(.failure("Call simulator_prepare before capturing the Simulator."))
            return
        }
        let control = control
        runAgentCommand { [weak self] in
            guard let self else { return }
            // A visible pane already holds the device's pixels. Answering from its next live frame
            // costs no public transaction, so the stream keeps running and the agent's following
            // tap or element read finds it connected rather than mid-reconnect.
            if let frame = await self.nextLiveFrame() {
                guard let png = await Self.encodedPNG(frame) else {
                    completion(.failure("The live Simulator frame could not be encoded."))
                    return
                }
                guard self.lease?.device.id == device.id else {
                    completion(.failure("The selected Simulator changed during capture."))
                    return
                }
                completion(.success(SimulatorPaneScreenshot(data: png, device: device)))
                return
            }
            // A public screenshot is another CoreSimulator service transaction. It must not
            // overlap the adopted private framebuffer stream for the same device; after the
            // capture, reconnect so subsequent input stays on the direct pane transport.
            let orientation = self.streamSession?.screenOrientation ?? self.lastConfirmedOrientation
            self.stopTransport()
            SimulatorDeviceTransactions.shared.begin(on: device.id)
            defer { SimulatorDeviceTransactions.shared.end(on: device.id) }
            do {
                let data = try await control.screenshot(of: device.id)
                let takenAt = SharedScreenTime.now
                try Task.checkCancellation()
                guard let capture = await SimulatorUprightCapture.upright(data, orientation: orientation) else {
                    throw SimulatorControlError.invalidScreenshot
                }
                try Task.checkCancellation()
                guard self.lease?.device.id == device.id else {
                    completion(.failure("The selected Simulator changed during capture."))
                    return
                }
                self.showFrame(capture.image, orientation: orientation, at: takenAt)
                completion(.success(SimulatorPaneScreenshot(data: capture.png, device: device)))
            } catch is CancellationError {
                completion(.failure("The Simulator capture was cancelled."))
            } catch {
                completion(.failure(error.localizedDescription))
            }
        }
    }

    /// Read the foreground app's accessibility tree once, over the live direct-pane transport (the
    /// same session that carries frames). Unlike a screenshot this needs no public CoreSimulator
    /// transaction, so the stream is left running. When inspection is on, the overlay is refreshed
    /// with the same tree so the agent's view and the pane's outlines agree.
    func snapshotForAgent(
        completion: @escaping @MainActor @Sendable (
            SimulatorPaneAgentResult<SimulatorPaneAccessibilitySnapshot>
        ) -> Void
    ) {
        guard let device = lease?.device else {
            completion(.failure("Call simulator_prepare before reading the Simulator's elements."))
            return
        }
        runAgentCommand { [weak self] in
            guard let self else { return }
            do {
                let session = try await self.awaitLiveSession(for: device.id)
                let root = try await session.requestAccessibilitySnapshot()
                guard self.lease?.device.id == device.id,
                      self.streamSession === session else {
                    completion(.failure("The selected Simulator changed during the read."))
                    return
                }
                if self.isInspecting {
                    self.screenView.annotations = Self.annotations(from: root)
                }
                completion(.success(SimulatorPaneAccessibilitySnapshot(root: root, device: device)))
            } catch {
                completion(.failure(error.localizedDescription))
            }
        }
    }

    /// Capture just one element by cropping the current live frame to its bounds — no public-path
    /// screenshot and no transport stop. Resolves the locator against a fresh snapshot first.
    func elementScreenshotForAgent(
        locator: SimulatorAgentCommandService.ElementLocator,
        completion: @escaping @MainActor @Sendable (
            SimulatorPaneAgentResult<SimulatorPaneScreenshot>
        ) -> Void
    ) {
        guard let device = lease?.device else {
            completion(.failure("Call simulator_prepare before capturing the Simulator."))
            return
        }
        runAgentCommand { [weak self] in
            guard let self else { return }
            do {
                let session = try await self.awaitLiveSession(for: device.id)
                let root = try await session.requestAccessibilitySnapshot()
                guard self.lease?.device.id == device.id,
                      self.streamSession === session else {
                    completion(.failure("The selected Simulator changed during capture."))
                    return
                }
                switch SimulatorElementResolver.resolveElement(locator, in: root) {
                case .element(let element, let width, let height):
                    guard let image = self.screenView.image else {
                        completion(.failure("No Simulator frame is available yet."))
                        return
                    }
                    let normalized = CGRect(
                        x: element.frame.x / width,
                        y: element.frame.y / height,
                        width: element.frame.width / width,
                        height: element.frame.height / height
                    )
                    guard let png = Self.croppedPNG(image, normalizedFrame: normalized) else {
                        completion(.failure("The element is off-screen or too small to capture."))
                        return
                    }
                    completion(.success(SimulatorPaneScreenshot(data: png, device: device)))
                case .notFound(let message), .ambiguous(let message):
                    completion(.failure(message))
                }
            } catch {
                completion(.failure(error.localizedDescription))
            }
        }
    }

    /// Crop an NSImage to a normalized rect (0…1, top-left origin — matching the framebuffer and the
    /// tap space) and encode PNG. CGImage pixels are top-left origin, so no flip is needed.
    /// `nonisolated`: a pure, bounded transform of a single cropped element, not main-actor work.
    private nonisolated static func croppedPNG(_ image: NSImage, normalizedFrame: CGRect) -> Data? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let width = CGFloat(cgImage.width)
        let height = CGFloat(cgImage.height)
        let pixelRect = CGRect(
            x: normalizedFrame.minX * width,
            y: normalizedFrame.minY * height,
            width: normalizedFrame.width * width,
            height: normalizedFrame.height * height
        ).integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard pixelRect.width >= 1, pixelRect.height >= 1,
              let cropped = cgImage.cropping(to: pixelRect) else { return nil }
        return NSBitmapImageRep(cgImage: cropped).representation(using: .png, properties: [:])
    }

    private func retry() {
        controlActivity = .idle
        if let lease {
            if requiresLeaseRefresh {
                prepare(
                    lease.device.id,
                    refreshingCurrentLease: true
                )
            } else {
                stopTransport()
                presentationState = .ready(lease.device)
                startFrameLoop()
            }
        } else {
            prepare(preferredDeviceID)
        }
    }

    private func prepare(
        _ requestedID: SimulatorDeviceID?,
        releasingCurrentLease: Bool = false,
        refreshingCurrentLease: Bool = false
    ) {
        preparationTask?.cancel()
        ThemedMenuPresenter.dismiss(recoveryMenuSession)
        recoveryMenuSession = nil
        recoveryDiscoveryTask?.cancel()
        recoveryDiscoveryTask = nil
        stopTransport()
        screenView.image = nil
        presenter?.screenView.image = nil
        presentationState = .discovering
        preparationFailureDetail = nil
        let leaseManager = leaseManager
        let currentLease = (releasingCurrentLease || refreshingCurrentLease) ? lease : nil
        if let currentLease {
            SimulatorDeviceTransactions.shared.unregister(self, from: currentLease.device.id)
            lease = nil
        }
        preparationGeneration += 1
        let generation = preparationGeneration

        preparationTask = Task { [weak self] in
            defer {
                if self?.preparationGeneration == generation {
                    self?.preparationTask = nil
                }
            }
            do {
                if let currentLease, !refreshingCurrentLease {
                    await leaseManager.release(currentLease)
                }
                try Task.checkCancellation()
                let devices = try await leaseManager.availableDevices()
                try Task.checkCancellation()
                guard self != nil else { return }
                self?.devices = devices
                // With no device named, the choice stays on the requested platform — iOS unless an
                // agent asked for Android — so a running emulator never displaces the iPhone a
                // pane has always opened.
                let wantsAndroid = self?.automaticChoiceIsAndroid ?? false
                let targetID = requestedID
                    ?? SimulatorAutomaticChoice.deviceID(in: devices, android: wantsAndroid)
                guard let targetID else {
                    throw wantsAndroid ? SimulatorControlError.noAvailableAndroidDevices
                        : SimulatorControlError.noAvailableIOSDevices
                }
                guard devices.contains(where: { $0.id == targetID }) else {
                    throw SimulatorControlError.deviceNotFound(targetID)
                }
                self?.preferredDeviceID = targetID
                self?.presentationState = .preparing(targetID)

                let preparedLease: SimulatorDeviceLease
                if let currentLease, refreshingCurrentLease {
                    preparedLease = try await leaseManager.refresh(currentLease)
                } else {
                    preparedLease = try await leaseManager.acquire(deviceID: targetID)
                }
                guard !Task.isCancelled, let self else {
                    await leaseManager.release(preparedLease)
                    return
                }
                self.lease = preparedLease
                SimulatorDeviceTransactions.shared.register(self, for: preparedLease.device.id)
                self.requiresLeaseRefresh = false
                self.preferredDeviceID = preparedLease.device.id
                self.presentationState = .ready(preparedLease.device)
                self.onSelectedDeviceChange?(preparedLease.device.id)
                self.finishPreparation(.success(preparedLease))
                self.startFrameLoop()
            } catch is CancellationError {
                return
            } catch let error as SimulatorControlError where error == .cancelled {
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                if refreshingCurrentLease, let currentLease {
                    self.lease = currentLease
                    self.requiresLeaseRefresh = true
                }
                self.showFailure(error)
                self.finishPreparation(.failure(error.localizedDescription))
            }
        }
    }

    private func finishPreparation(
        _ result: SimulatorPaneAgentResult<SimulatorDeviceLease>
    ) {
        let completions = preparationCompletions
        preparationCompletions.removeAll()
        completions.forEach { $0(result) }
    }

    private func runAgentCommand(
        _ operation: @escaping @MainActor @Sendable () async -> Void
    ) {
        let id = UUID()
        agentCommandTasks[id] = Task { [weak self] in
            await operation()
            guard let self else { return }
            self.agentCommandTasks[id] = nil
            // A command may have opened the transport of a hidden pane; it goes again once idle.
            if !self.wantsFrames, self.agentCommandTasks.isEmpty {
                self.scheduleHiddenTransportRelease()
            }
        }
    }

    /// A hidden pane captures nothing, but its helper is still a process and a slot in the
    /// app-wide stream budget. Once the pane has stayed hidden for the grace period with no agent
    /// command using it, the transport is released. Showing the pane again, or an agent command
    /// reaching it (its session need not be the one on screen), opens a fresh stream.
    private func scheduleHiddenTransportRelease() {
        hiddenTransportReleaseTask?.cancel()
        hiddenTransportReleaseTask = nil
        guard !wantsFrames,
              streamSession != nil || streamTask != nil || liveBackend != nil else { return }
        let grace = hiddenTransportGrace
        hiddenTransportReleaseTask = Task { [weak self] in
            try? await Task.sleep(for: grace)
            guard !Task.isCancelled, let self else { return }
            self.hiddenTransportReleaseTask = nil
            guard !self.wantsFrames, self.agentCommandTasks.isEmpty else { return }
            self.stopTransport()
        }
    }

    private func startFrameLoop() {
        guard wantsFrames, lease != nil, !requiresLeaseRefresh else { return }
        if let streamSession {
            streamSession.setVisible(true)
            if let capabilities = liveCapabilities {
                setScreenInteraction(.ready(
                    touch: capabilities.supportsTouch,
                    keyboard: capabilities.supportsKeyboard
                ))
            }
            return
        }
        openTransport()
    }

    /// Opens the direct stream for the adopted device. A presented pane asks the helper for frames;
    /// a hidden one, opened for an agent command, asks for none and gains input and element reads.
    /// Returns whether an open was started.
    @discardableResult
    private func openTransport() -> Bool {
        guard let deviceID = lease?.device.id,
              !requiresLeaseRefresh,
              streamSession == nil, streamTask == nil, fallbackTask == nil,
              publicTransactionCount == 0 else { return false }

        liveBackend = nil
        liveCapabilities = nil
        lastStreamFailure = nil
        streamGeneration += 1
        let generation = streamGeneration
        let coordinator = streamCoordinator
        streamTask = Task { [weak self] in
            do {
                let session = try await coordinator.openStream(for: deviceID)
                guard !Task.isCancelled else {
                    session.stop()
                    return
                }
                guard let self,
                      self.streamGeneration == generation,
                      self.lease?.device.id == deviceID else {
                    session.stop()
                    return
                }
                self.streamSession = session
                session.setVisible(self.wantsFrames)

                var geometryChanged = false
                var terminalFailure: String?
                for await event in session.events {
                    guard !Task.isCancelled else { break }
                    guard self.streamGeneration == generation,
                          self.lease?.device.id == deviceID else { break }
                    switch event {
                    case .ready(let backend, let capabilities, _, _):
                        if let orientation = session.screenOrientation { self.lastConfirmedOrientation = orientation }
                        self.liveBackend = backend
                        self.liveCapabilities = capabilities
                        self.setScreenInteraction(.ready(
                            touch: capabilities.supportsTouch,
                            keyboard: capabilities.supportsKeyboard
                        ))
                        if let device = self.lease?.device {
                            self.presentationState = .ready(device)
                        }
                    case .frame(let frame):
                        let orientation = session.screenOrientation ?? .portrait
                        self.lastConfirmedOrientation = orientation
                        self.showFrame(frame.image, orientation: orientation, at: self.captureTime(of: frame))
                        self.feedStreamRecorder(frame.image)
                        self.resumeLiveFrameWaiters(with: frame)
                    case .statistics:
                        break
                    case .geometryChanged:
                        geometryChanged = true
                    case .failed(let message):
                        terminalFailure = message
                        break
                    case .ended:
                        terminalFailure = SimulatorLiveStreamError.disconnected.localizedDescription
                    }
                    if terminalFailure != nil || geometryChanged { break }
                }

                session.stop()
                guard !Task.isCancelled,
                      self.streamGeneration == generation,
                      self.lease?.device.id == deviceID else { return }
                self.streamSession = nil
                self.streamTask = nil
                if geometryChanged {
                    self.cancelWorkspaceTouch()
                    self.liveBackend = nil
                    self.liveCapabilities = nil
                    self.screenView.annotations = []
                    self.setScreenInteraction(.recoverable)
                    self.resumeLiveFrameWaiters(with: nil)
                    // Exactly one renegotiation per confirmed size change. Ordinary failures still
                    // use the fallback, so this cannot turn a refused helper into a retry loop.
                    self.startFrameLoop()
                    return
                }
                let reason = terminalFailure ?? self.platformTraits.string(.streamEnded)
                // A hidden pane takes no fallback; the reason still answers the agent command
                // that is waiting on this transport.
                self.lastStreamFailure = reason
                self.beginFallback(reason: reason)
            } catch is CancellationError {
                return
            } catch {
                guard let self,
                      !Task.isCancelled,
                      self.streamGeneration == generation,
                      self.lease?.device.id == deviceID else { return }
                self.streamTask = nil
                self.lastStreamFailure = error.localizedDescription
                self.beginFallback(reason: error.localizedDescription)
            }
        }
        return true
    }

    private func beginFallback(reason: String) {
        guard wantsFrames, let deviceID = lease?.device.id, fallbackTask == nil else { return }
        liveBackend = .screenshotFallback(reason: reason)
        SimulatorStreamDiagnostics.shared.recordedFallback()
        liveCapabilities = nil
        lastStreamFailure = reason
        setScreenInteraction(.recoverable)
        if let device = lease?.device { presentationState = .ready(device) }

        let control = control
        fallbackGeneration += 1
        let generation = fallbackGeneration
        fallbackTask = Task { [weak self] in
            defer {
                if self?.fallbackGeneration == generation {
                    self?.fallbackTask = nil
                }
            }
            while !Task.isCancelled {
                do {
                    // Another viewer streaming this exact device directly (another session, a
                    // presenter) must not be torn down by a poll: suspending it on every interval
                    // reconnected it forever. Hold the last picture until it lets the device go.
                    guard let gate = self.map({ (
                        orientation: $0.lastConfirmedOrientation,
                        yields: SimulatorDeviceTransactions.shared.hasDirectViewer(of: deviceID, besides: $0)
                    ) }) else { return }
                    if gate.yields {
                        try await Task.sleep(nanoseconds: Timing.fallbackFrameInterval)
                        continue
                    }
                    let orientation = gate.orientation
                    let data = try await control.screenshot(of: deviceID)
                    let takenAt = SharedScreenTime.now
                    try Task.checkCancellation()
                    guard let capture = await SimulatorUprightCapture.upright(data, orientation: orientation) else {
                        throw SimulatorControlError.invalidScreenshot
                    }
                    try Task.checkCancellation()
                    guard let self, self.lease?.device.id == deviceID else { return }
                    self.showFrame(capture.image, orientation: orientation, at: takenAt)
                    if let device = self.lease?.device { self.presentationState = .ready(device) }
                    try await Task.sleep(nanoseconds: Timing.fallbackFrameInterval)
                } catch is CancellationError {
                    return
                } catch let error as SimulatorControlError where error == .cancelled {
                    return
                } catch {
                    guard let self, !Task.isCancelled else { return }
                    self.requiresLeaseRefresh = true
                    self.showFailure(error)
                    return
                }
            }
        }
    }

    private func stopFrameLoop() {
        setScreenInteraction(.unavailable)
        streamSession?.setVisible(false)
        resumeLiveFrameWaiters(with: nil)
        fallbackTask?.cancel()
        fallbackTask = nil
        fallbackGeneration += 1
        if streamSession == nil {
            streamTask?.cancel()
            streamTask = nil
            streamGeneration += 1
        }
    }

    private func stopTransport() {
        cancelWorkspaceTouch()
        scrollGeneration += 1
        scrollAuthorizationInFlight = false
        scrollSession = nil
        pendingScroll = .zero
        fallbackTask?.cancel()
        fallbackTask = nil
        fallbackGeneration += 1
        streamTask?.cancel()
        streamTask = nil
        streamGeneration += 1
        streamSession?.stop()
        streamSession = nil
        resumeLiveFrameWaiters(with: nil)
        liveBackend = nil
        liveCapabilities = nil
        lastStreamFailure = nil
        setScreenInteraction(.unavailable)
        // A stale overlay must not hang over a disconnected screen; a fresh read follows a reconnect.
        screenView.annotations = []
    }

    func suspendDeviceTransaction() {
        publicTransactionCount += 1
        cancelWorkspaceTouch()
        streamTask?.cancel()
        streamTask = nil
        streamGeneration += 1
        streamSession?.stop()
        streamSession = nil
        liveCapabilities = nil
        if fallbackTask == nil { liveBackend = nil }
        resumeLiveFrameWaiters(with: nil)
        setScreenInteraction(.unavailable)
    }

    func resumeDeviceTransaction() {
        guard publicTransactionCount > 0 else { return }
        publicTransactionCount -= 1
        if publicTransactionCount == 0 {
            if fallbackTask != nil { setScreenInteraction(.recoverable) }
            else { startFrameLoop() }
        }
    }

    func clearDeviceTransactions() { publicTransactionCount = 0 }

    /// Whether this viewer holds, or is opening, a direct stream of its device.
    var holdsDirectStream: Bool { streamSession != nil || streamTask != nil }

    // MARK: - Continuous touch streaming

    private var touchStreamActive = false
    /// Who holds the contact while `touchStreamActive`: the person at the Mac or one phone.
    private var touchStreamOwner: SharedScreenTouchOwner = .local
    private var touchStreamGeneration = 0
    /// The latest contact point, in the displayed frame's axes, so a cancellation lifts the finger
    /// where it is and the touch overlay ends the mark it is drawing.
    private var lastTouchPoint: CGPoint?
    private var displayedFrameOrientation: SimulatorScreenOrientation = .portrait
    /// The axes the last helper confirmed. Public `simctl` captures arrive in the framebuffer's
    /// native axes, so they are turned upright by this before the pane or an agent sees them;
    /// otherwise a landscape app's fallback or hidden-pane screenshot comes back sideways while
    /// input and element frames are upright.
    private var lastConfirmedOrientation: SimulatorScreenOrientation = .portrait
    /// The session captured at `began`, so moves stream straight to it — no consent/authorization
    /// path per move, and no per-move round-trip at all.
    private var touchStreamSession: (any SimulatorLiveStreamSession)?
    /// A move that arrived while `began` was still authorizing; sent once the session is captured.
    private var bufferedTouchMove: CGPoint?
    private var scrollSession: (any SimulatorLiveStreamSession)?
    private var pendingScroll: CGPoint = .zero
    private var pendingScrollOrigin = CGPoint(x: 0.5, y: 0.5)
    private var pendingScrollOrientation: SimulatorScreenOrientation = .portrait
    private var scrollAuthorizationInFlight = false
    private var scrollGeneration = 0

    /// One in-flight swipe consumes bounded accumulated deltas from the cursor's latest point.
    /// The native SimulatorKit scroll packet acknowledged input but did not scroll the guest on
    /// Xcode 26.5, and the mouse-target variant reset SpringBoard, so a wheel tick uses the
    /// existing device touch-drag path that scrollable iOS views understand.
    private func scrollDevice(at point: CGPoint, deltaX: Double, deltaY: Double) {
        guard let device = lease?.device else { return }
        guard !touchStreamActive || touchStreamOwner == .local else { return }
        guard effectiveControlDecision != false else { return }
        guard deltaX.isFinite, deltaY.isFinite else { return }
        let delta = CGPoint(
            x: min(64, max(-64, deltaX)),
            y: min(64, max(-64, deltaY))
        )
        guard delta != .zero else { return }
        reconnectTransportForInputIfNeeded(on: device.id)
        pendingScroll.x = min(64, max(-64, pendingScroll.x + delta.x))
        pendingScroll.y = min(64, max(-64, pendingScroll.y + delta.y))
        pendingScrollOrigin = point
        pendingScrollOrientation = displayedFrameOrientation
        guard !scrollAuthorizationInFlight else { return }
        scrollAuthorizationInFlight = true
        let generation = scrollGeneration
        runAgentCommand { [weak self] in
            guard let self else { return }
            defer {
                if self.scrollGeneration == generation { self.scrollAuthorizationInFlight = false }
            }
            do {
                let session: any SimulatorLiveStreamSession
                if let cached = self.scrollSession,
                   self.streamSession === cached,
                   self.effectiveControlDecision == true {
                    session = cached
                } else {
                    session = try await self.authorizedInputSession(for: device)
                }
                guard self.scrollGeneration == generation,
                      self.lease?.device.id == device.id,
                      self.streamSession === session,
                      self.effectiveControlDecision == true else { return }
                if self.controlActivity != .idle {
                    self.controlActivity = .idle
                    self.renderState()
                }
                self.scrollSession = session
                while self.pendingScroll != .zero {
                    let delta = self.pendingScroll
                    let origin = self.pendingScrollOrigin
                    let orientation = self.pendingScrollOrientation
                    self.pendingScroll = .zero
                    try await session.sendInput(Self.wheelDrag(at: origin, delta: delta)
                        .convertingCoordinates(from: orientation, to: session.screenOrientation ?? .portrait))
                    guard self.scrollGeneration == generation,
                          self.lease?.device.id == device.id,
                          self.streamSession === session else { return }
                }
            } catch {
                guard self.scrollGeneration == generation else { return }
                self.pendingScroll = .zero
                if self.effectiveControlDecision != false {
                    self.controlActivity = .failed(error.localizedDescription)
                    self.renderState()
                }
            }
        }
    }

    private static func wheelDrag(at point: CGPoint, delta: CGPoint) -> SimulatorBridgeInput {
        let horizontal = wheelDragAxis(origin: Double(point.x), lines: Double(delta.x))
        let vertical = wheelDragAxis(origin: Double(point.y), lines: Double(delta.y))
        return .drag(
            fromX: horizontal.start, fromY: vertical.start,
            toX: horizontal.end, toY: vertical.end,
            durationMilliseconds: 140
        )
    }

    private static func wheelDragAxis(origin: Double, lines: Double) -> (start: Double, end: Double) {
        let distance = min(0.5, max(-0.5, lines * 0.06))
        let start = min(0.95 - max(0, distance), max(0.05 - min(0, distance), origin))
        return (start, start + distance)
    }

    /// `began` authorizes once — asking for control and recovering a dropped transport, like a tap
    /// — and captures the live session, sent reliably (awaited). Moves then go through the session's
    /// ordered fire-and-forget `streamInput`: a pan is a fast stream of moves, and gating each on a
    /// round-trip ack is what made it lag. The reliable ordered socket guarantees delivery, and a
    /// dropped move is corrected by the next one. `ended` is likewise ordered after the last move.
    /// Returns whether the contact was taken: a device has one finger, and one already held by
    /// someone else — the person at the Mac, or a phone — is never lifted by another's touch.
    @discardableResult
    private func beginTouchStream(at point: CGPoint, owner: SharedScreenTouchOwner = .local) -> Bool {
        guard let device = lease?.device else { return false }
        if touchStreamActive, touchStreamOwner != owner {
            if owner == .local { flashStatus(L10n.string("iPhone is touching")) }
            return false
        }
        feedTouchOverlay { $0.contactBegan(at: point) }
        touchStreamActive = true
        touchStreamOwner = owner
        lastTouchPoint = point
        touchStreamGeneration += 1
        let generation = touchStreamGeneration
        let orientation = displayedFrameOrientation
        touchStreamSession = nil
        bufferedTouchMove = nil
        runAgentCommand { [weak self] in
            guard let self else { return }
            do {
                let session = try await self.authorizedInputSession(for: device)
                guard self.touchStreamActive, self.touchStreamGeneration == generation else { return }
                let began = SimulatorBridgeInput.touch(phase: .began, x: Double(point.x), y: Double(point.y))
                    .convertingCoordinates(from: orientation, to: session.screenOrientation ?? .portrait)
                try await session.sendInput(began)
                guard self.touchStreamActive, self.touchStreamGeneration == generation else {
                    session.streamInput(SimulatorBridgeInput.touch(phase: .cancelled, x: Double(point.x), y: Double(point.y))
                        .convertingCoordinates(from: orientation, to: session.screenOrientation ?? .portrait))
                    return
                }
                self.touchStreamSession = session
                if let buffered = self.bufferedTouchMove {
                    self.bufferedTouchMove = nil
                    session.streamInput(
                        SimulatorBridgeInput.touch(phase: .moved, x: Double(buffered.x), y: Double(buffered.y))
                            .convertingCoordinates(from: orientation, to: session.screenOrientation ?? .portrait)
                    )
                }
            } catch {
                guard self.touchStreamGeneration == generation else { return }
                self.touchStreamActive = false
                self.onGestureEnd?()
                self.touchOwnershipChanged()
            }
        }
        touchOwnershipChanged()
        return true
    }

    private func moveTouchStream(to point: CGPoint, owner: SharedScreenTouchOwner = .local) {
        guard touchStreamActive, touchStreamOwner == owner else { return }
        feedTouchOverlay { $0.contactMoved(to: point) }
        lastTouchPoint = point
        guard let session = touchStreamSession else {
            bufferedTouchMove = point // authorization still in flight; send the latest once ready
            return
        }
        session.streamInput(SimulatorBridgeInput.touch(phase: .moved, x: Double(point.x), y: Double(point.y))
            .convertingCoordinates(from: displayedFrameOrientation, to: session.screenOrientation ?? .portrait))
    }

    private func cancelWorkspaceTouch() {
        guard touchStreamActive else { return }
        let point = lastTouchPoint ?? CGPoint(x: 0.5, y: 0.5)
        if let session = touchStreamSession {
            session.streamInput(SimulatorBridgeInput.touch(phase: .cancelled, x: Double(point.x), y: Double(point.y))
                .convertingCoordinates(from: displayedFrameOrientation, to: session.screenOrientation ?? .portrait))
        }
        feedTouchOverlay { $0.contactEnded(at: point) }
        touchStreamActive = false
        touchStreamGeneration += 1
        touchStreamSession = nil
        bufferedTouchMove = nil
        lastTouchPoint = nil
        onGestureEnd?()
        touchOwnershipChanged()
    }

    private func endTouchStream(at point: CGPoint, owner: SharedScreenTouchOwner = .local) {
        guard touchStreamActive, touchStreamOwner == owner else { return }
        feedTouchOverlay { $0.contactEnded(at: point) }
        lastTouchPoint = nil
        touchStreamActive = false
        touchStreamGeneration += 1
        onGestureEnd?()
        bufferedTouchMove = nil
        let session = touchStreamSession
        touchStreamSession = nil
        if let session {
            session.streamInput(SimulatorBridgeInput.touch(phase: .ended, x: Double(point.x), y: Double(point.y))
                .convertingCoordinates(from: displayedFrameOrientation, to: session.screenOrientation ?? .portrait))
        }
        touchOwnershipChanged()
    }

    private func submitInput(_ input: SimulatorBridgeInput) {
        if case .tap = input, touchStreamActive, touchStreamOwner != .local {
            flashStatus(L10n.string("iPhone is touching"))
            return
        }
        let orientation = displayedFrameOrientation
        showInputInOverlay(input)
        if liveCapabilities == nil || effectiveControlDecision != true {
            controlActivity = .connecting
            renderState()
        }
        sendInput(input, sourceOrientation: orientation) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.controlActivity = .idle
            case .failure(let message):
                if self.effectiveControlDecision == false {
                    self.controlActivity = .idle
                } else {
                    self.controlActivity = .failed(message)
                }
            }
            self.renderState()
        }
    }

    /// The ordinary, retryable route for a person who wants control without spending a tap.
    /// A prior denial is cleared only here; tapping the screen after denial remains fail-closed
    /// and does not ask again.
    private func requestControl() {
        guard let device = lease?.device else { return }
        let retriesDeniedDecision = effectiveControlDecision == false
        controlActivity = .connecting
        renderState()
        runAgentCommand { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.authorizedInputSession(
                    for: device,
                    resettingDeniedDecision: retriesDeniedDecision
                )
                self.controlActivity = .idle
            } catch is ControlAuthorizationError {
                self.controlActivity = .idle
            } catch is CancellationError {
                self.controlActivity = .failed(L10n.string(
                    "The Simulator input was cancelled."
                ))
            } catch {
                self.controlActivity = .failed(error.localizedDescription)
            }
            self.renderState()
        }
    }

    func sendInputForAgent(
        _ input: SimulatorBridgeInput,
        completion: @escaping @MainActor @Sendable (SimulatorPaneAgentResult<Void>) -> Void
    ) {
        // The device has one finger. An agent's input would lift the one a person is holding,
        // at the Mac or from a phone, so it is refused with the reason instead.
        if touchStreamActive {
            completion(.failure(
                "A person is touching this Simulator. Try again when they lift their finger."
            ))
            return
        }
        showInputInOverlay(input)
        sendInput(input, completion: completion)
    }

    private func sendInput(
        _ input: SimulatorBridgeInput,
        sourceOrientation: SimulatorScreenOrientation? = nil,
        completion: @escaping @MainActor @Sendable (SimulatorPaneAgentResult<Void>) -> Void
    ) {
        guard let device = lease?.device else {
            completion(.failure("Call simulator_prepare before controlling the Simulator."))
            return
        }
        runAgentCommand { [weak self] in
            guard let self else { return }
            do {
                let session = try await self.authorizedInputSession(for: device)
                let mapped = sourceOrientation.map {
                    input.convertingCoordinates(from: $0, to: session.screenOrientation ?? .portrait)
                } ?? input
                try await session.sendInput(mapped)
                try Task.checkCancellation()
                guard self.lease?.device.id == device.id,
                      self.streamSession === session else {
                    completion(.failure("The selected Simulator changed while input was sent."))
                    return
                }
                completion(.success(()))
            } catch is CancellationError {
                completion(.failure("The Simulator input was cancelled."))
            } catch {
                completion(.failure(error.localizedDescription))
            }
        }
    }

    private func authorizedInputSession(
        for device: SimulatorDevice,
        resettingDeniedDecision: Bool = false
    ) async throws -> any SimulatorLiveStreamSession {
        if resettingDeniedDecision {
            inputAuthorizer.resetDecision(for: device.id)
            controlAuthorizationDecisions.removeValue(forKey: device.id)
        }
        if inputAuthorizer.decision(for: device.id) == false {
            throw ControlAuthorizationError.denied(device.name, device.platform)
        }
        let session = try await awaitLiveSession(for: device.id)
        let approved = await inputAuthorization(for: device)
        controlAuthorizationDecisions[device.id] = approved
        renderState()
        guard approved else {
            throw ControlAuthorizationError.denied(device.name, device.platform)
        }
        guard lease?.device.id == device.id,
              streamSession === session else {
            throw SimulatorLiveStreamError.helperUnavailable(
                "The selected Simulator changed before input was sent."
            )
        }
        return session
    }

    /// A device install or launch can invalidate an otherwise healthy private framebuffer
    /// connection. The public fallback keeps the pane visible, but an explicit input request is
    /// also a useful one-shot signal to reconnect the direct transport before failing closed.
    /// Stale-device failures still require the stronger lease refresh path owned by Retry.
    private func reconnectTransportForInputIfNeeded(on deviceID: SimulatorDeviceID) {
        guard !requiresLeaseRefresh,
              lease?.device.id == deviceID,
              case .screenshotFallback = liveBackend else { return }
        stopTransport()
        if let device = lease?.device { presentationState = .ready(device) }
        startFrameLoop()
    }

    private func awaitLiveSession(
        for deviceID: SimulatorDeviceID
    ) async throws -> any SimulatorLiveStreamSession {
        // One bounded recovery before inspection or input. Never replay input whose delivery
        // already started: a missing acknowledgement is not proof that a tap did not happen.
        if requiresLeaseRefresh, lease?.device.id == deviceID {
            let result: SimulatorPaneAgentResult<SimulatorDeviceLease> = await withCheckedContinuation { continuation in
                prepareForAgent(deviceID: deviceID) { continuation.resume(returning: $0) }
            }
            if case .failure(let message) = result {
                throw SimulatorLiveStreamError.helperUnavailable(message)
            }
        }
        try Task.checkCancellation()
        reconnectTransportForInputIfNeeded(on: deviceID)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(4))
        var openedOnDemand = false
        while clock.now < deadline {
            try Task.checkCancellation()
            guard lease?.device.id == deviceID else {
                throw SimulatorLiveStreamError.disconnected
            }
            if requiresLeaseRefresh, case .failed(let message) = presentationState {
                throw SimulatorLiveStreamError.helperUnavailable(message)
            }
            if let streamSession, liveCapabilities != nil { return streamSession }
            if case .screenshotFallback(let reason) = liveBackend {
                throw SimulatorLiveStreamError.helperUnavailable(
                    "Direct Simulator control could not recover: \(reason.prefix(Self.maximumDiagnosticCharacters)). "
                        + "Call simulator_prepare with device_id \(deviceID.rawValue) to retry the same device."
                )
            }
            // A hidden pane has no transport once its grace lapses, and nothing else will open one
            // for it. The command opens it once; finding it empty again means that attempt ended.
            if !wantsFrames, streamSession == nil, streamTask == nil, publicTransactionCount == 0 {
                guard !openedOnDemand, !requiresLeaseRefresh else {
                    throw SimulatorLiveStreamError.helperUnavailable(
                        lastStreamFailure ?? SimulatorLiveStreamError.disconnected.localizedDescription
                    )
                }
                openedOnDemand = true
                openTransport()
                continue
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw SimulatorLiveStreamError.handshakeTimedOut
    }

    /// The next frame the live stream delivers, or nil when the pane is not showing a direct stream
    /// or none arrives within the wait. Only a frame decoded after the request counts, so a capture
    /// taken just after an input is not the picture from before it.
    private func nextLiveFrame() async -> SimulatorLiveFrame? {
        guard wantsFrames, streamSession != nil, liveCapabilities != nil else { return nil }
        switch liveBackend {
        case .direct, .sharedMemory, .android: break
        case .screenshotFallback, nil: return nil
        }
        let id = UUID()
        let wait = liveFrameWait
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            self?.liveFrameWaiters.removeValue(forKey: id)?.resume(returning: nil)
        }
        defer { timeout.cancel() }
        return await withCheckedContinuation { continuation in
            liveFrameWaiters[id] = continuation
        }
    }

    private func resumeLiveFrameWaiters(with frame: SimulatorLiveFrame?) {
        guard !liveFrameWaiters.isEmpty else { return }
        let waiters = liveFrameWaiters.values
        liveFrameWaiters.removeAll()
        waiters.forEach { $0.resume(returning: frame) }
    }

    /// PNG-encodes a whole live frame on a worker. A full-resolution iPhone frame is a
    /// multi-megapixel compression, which is not main-actor work.
    private nonisolated static func encodedPNG(_ frame: SimulatorLiveFrame) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                output,
                "public.png" as CFString,
                1,
                nil
            ) else { return nil }
            CGImageDestinationAddImage(destination, frame.image, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return output as Data
        }.value
    }

    private func inputAuthorization(for device: SimulatorDevice) async -> Bool {
        await withCheckedContinuation { continuation in
            inputAuthorizer.authorize(
                device: device, for: annotationSessionID, in: interactionWindow
            ) {
                continuation.resume(returning: $0)
            }
        }
    }

    private var effectiveControlDecision: Bool? {
        guard let deviceID = lease?.device.id else { return nil }
        return controlAuthorizationDecisions[deviceID]
            ?? inputAuthorizer.decision(for: deviceID)
    }

    private func controlStatus() -> String? {
        if effectiveControlDecision == false {
            return L10n.string("Control denied")
        }
        switch controlActivity {
        case .connecting:
            return platformTraits.string(.connectingControl)
        case .failed(let message):
            return message
        case .idle:
            break
        }
        switch liveBackend {
        case .direct, .sharedMemory, .android:
            guard let capabilities = liveCapabilities,
                  capabilities.supportsTouch || capabilities.supportsKeyboard else {
                return L10n.string("View only")
            }
            return effectiveControlDecision == true
                ? nil
                : L10n.string("Click to enable control")
        case .screenshotFallback:
            return L10n.string("Click to reconnect control")
        case nil:
            return nil
        }
    }

    private func configureControlButton(for device: SimulatorDevice?) {
        let decision = effectiveControlDecision
        let hasDirectHumanControl = liveCapabilities.map {
            $0.supportsTouch || $0.supportsKeyboard
        } ?? false
        let traits = platformTraits
        let title: String
        switch controlActivity {
        case .connecting:
            title = traits.string(.connectingControl)
        case .failed:
            title = traits.string(.enableControl)
        case .idle:
            if decision == false {
                title = traits.string(.retryControl)
            } else if decision == true, hasDirectHumanControl {
                title = traits.string(.controlReady)
            } else if case .screenshotFallback = liveBackend {
                title = traits.string(.reconnectControl)
            } else {
                title = traits.string(.enableControl)
            }
        }
        controlButton.setSymbol(
            decision == false ? SimulatorPaneSymbols.controlDenied : SimulatorPaneSymbols.control,
            accessibility: title
        )
        controlButton.toolTip = title
        controlButton.isSelected = decision == true && hasDirectHumanControl
        controlButton.isEnabled = device != nil
            && isPresented
            && !requiresLeaseRefresh
            && controlActivity != .connecting
            && (liveCapabilities == nil || hasDirectHumanControl)
    }

    /// Hardware buttons are live only when a direct session that supports buttons is up. On the
    /// screenshot fallback (`liveCapabilities == nil`) they are disabled, exactly like the screen.
    private func configureHardwareButtons() {
        let enabled = isPresented
            && !requiresLeaseRefresh
            && (liveCapabilities?.supportsButtons ?? false)
        for button in allHardwareButtons {
            button.isEnabled = enabled
        }
    }

    /// Appearance is a `simctl` device setting, not HID input, so it is live whenever a device is
    /// adopted — even on the screenshot fallback — and needs no input consent.
    private func configureAppearanceButton() {
        appearanceButton.isEnabled = isPresented && lease != nil && !requiresLeaseRefresh
    }

    private func toggleAppearance() {
        guard let deviceID = lease?.device.id else { return }
        let dark = !appearanceIsDark
        appearanceIsDark = dark
        let control = control
        runAgentCommand { [weak self] in
            do {
                try await control.setAppearance(dark: dark, on: deviceID)
            } catch {
                // Keep the toggle honest if the command failed.
                self?.appearanceIsDark = !dark
            }
        }
    }

    // MARK: - Accessibility inspector overlay

    private func toggleInspection() {
        isInspecting.toggle()
        inspectButton.setAccessibilityValue(isInspecting ? "on" : "off")
        if isInspecting {
            refreshAccessibilityOverlay()
        } else {
            screenView.annotations = []
        }
    }

    /// Read the foreground app's tree once and outline every element over the framebuffer. Best
    /// effort: a failure (this Xcode's AX path unavailable, automation off, a disconnected helper)
    /// simply leaves the overlay empty rather than surfacing an error over a live device.
    private func refreshAccessibilityOverlay() {
        guard isInspecting, let session = streamSession else {
            screenView.annotations = []
            return
        }
        Task { @MainActor [weak self] in
            guard let self, let root = try? await session.requestAccessibilitySnapshot() else {
                self?.screenView.annotations = []
                return
            }
            guard self.isInspecting, self.streamSession === session else { return }
            self.screenView.annotations = Self.annotations(from: root)
        }
    }

    /// Flatten the tree into normalized outlines. The root frame is the device's logical size, so
    /// every descendant normalizes to `(x/W, y/H, …)` — the same 0…1 space taps use. Off-screen
    /// elements the guest still reports (a horizontally paged list) are dropped.
    private static func annotations(
        from root: SimulatorAccessibilityElement
    ) -> [SimulatorScreenView.ElementAnnotation] {
        let width = root.frame.width
        let height = root.frame.height
        guard width > 0, height > 0 else { return [] }
        var annotations: [SimulatorScreenView.ElementAnnotation] = []
        // Number refs over the same interactive_only listing simulator_snapshot uses, in preorder,
        // so a ref shown in the badge is the same eN the agent tools resolve — even for elements
        // that fall off-screen and get no outline.
        var refIndex = 0
        func visit(_ element: SimulatorAccessibilityElement, isRoot: Bool) {
            if !isRoot {
                var ref: String?
                if SimulatorElementListing.isListed(element, interactiveOnly: true) {
                    refIndex += 1
                    ref = "e\(refIndex)"
                }
                let normalized = CGRect(
                    x: element.frame.x / width,
                    y: element.frame.y / height,
                    width: element.frame.width / width,
                    height: element.frame.height / height
                )
                if normalized.maxX > 0, normalized.minX < 1,
                   normalized.maxY > 0, normalized.minY < 1 {
                    annotations.append(SimulatorScreenView.ElementAnnotation(
                        normalizedFrame: normalized,
                        label: element.label,
                        name: Self.badgeName(ref: ref, element: element),
                        copyText: Self.copyTarget(element: element, normalized: normalized),
                        emphasized: Self.isInteractiveRole(element.role)
                    ))
                }
            }
            for child in element.children { visit(child, isRoot: false) }
        }
        visit(root, isRoot: true)
        return annotations
    }

    /// The hover badge text: `e5 · AXButton · Kronaby`, or the role alone when there is no ref/label.
    static func badgeName(ref: String?, element: SimulatorAccessibilityElement) -> String {
        var parts: [String] = []
        if let ref { parts.append(ref) }
        parts.append(element.role)
        if let label = element.label, !label.isEmpty { parts.append(label) }
        return parts.joined(separator: " · ")
    }

    /// A paste-ready handle for the clipboard: the durable, human-readable target plus the exact
    /// normalized tap point, so it can be dropped straight into a prompt.
    static func copyTarget(
        element: SimulatorAccessibilityElement,
        normalized: CGRect
    ) -> String {
        var target = element.label.map { "\"\($0)\" (\(element.role))" } ?? element.role
        if let identifier = element.identifier, !identifier.isEmpty { target += " #\(identifier)" }
        return String(
            format: "%@ at (%.3f, %.3f)", target, normalized.midX, normalized.midY
        )
    }

    private static func isInteractiveRole(_ role: String) -> Bool {
        [
            "AXButton", "AXTextField", "AXSecureTextField", "AXSearchField", "AXTextArea",
            "AXSwitch", "AXSlider", "AXLink", "AXCell", "AXPopUpButton", "AXCheckBox",
            "AXStepper", "AXMenuButton", "AXSegmentedControl"
        ].contains(role)
    }

    // MARK: - Human note annotations

    private static let noteEditorWidth: CGFloat = 240
    private static let annotationMenuWidth: CGFloat = 220

    private func toggleAnnotating() {
        setAnnotatingNotes(!isAnnotatingNotes)
    }

    /// Shared operation for the toolbar, palette commands and user-assigned shortcuts.
    func setAnnotatingNotes(_ enabled: Bool) {
        guard enabled != isAnnotatingNotes, let device = lease?.device.id,
              !enabled || canAnnotateNotes else { return }
        if noteEditor != nil {
            if noteEditor?.note.isEmpty == true { cancelNoteEditor() }
            else { commitNoteEditor() }
        }
        isAnnotatingNotes = enabled
        screenView.isAnnotatingNotes = enabled
        screenView.noteMarks = annotationStore.annotations(for: device)
        screenView.selectedNoteID = nil
        view.window?.makeFirstResponder(screenView)
        updateSendBar()
    }

    /// The annotate button and the mode band say the same thing: whether the mode is on and how
    /// many notes are waiting to be sent.
    private func refreshAnnotationChrome() {
        let pending = pendingNotes.count
        annotateButton.setSymbol(
            isAnnotatingNotes ? DesignSymbols.annotating : DesignSymbols.annotate,
            accessibility: isAnnotatingNotes
                ? L10n.string("Stop Annotating")
                : L10n.string("Annotate device")
        )
        annotateButton.isSelected = isAnnotatingNotes
        var tip = isAnnotatingNotes
            ? L10n.string("Stop annotating (Esc)")
            : L10n.string("Annotate device (Option-click to add a note without switching modes)")
        if pending > 0 {
            tip += "\n" + L10n.format("%lld notes waiting to be sent (right-click for options)", Int64(pending))
        }
        annotateButton.toolTip = tip
        updateAnnotationBand()
    }

    /// Shown only while annotating: what a click does, how a pin goes away, and the way out.
    /// Rebuilt when Clear All becomes meaningful or stops being so — a small fixed band.
    private func updateAnnotationBand() {
        guard isAnnotatingNotes else {
            guard let band = annotationBand else { return }
            band.removeFromSuperview()
            annotationBand = nil
            screenTopToControlRow.isActive = true
            return
        }
        let offersClear = !screenView.noteMarks.isEmpty
        if annotationBand != nil, offersClear == annotationBandOffersClear { return }
        annotationBand?.removeFromSuperview()
        // The ✕ ends the mode — the band's own way out, where every notice keeps it.
        let band = PaneNoticeView(
            tone: .informational,
            message: L10n.string("Click the device to pin a note. Delete removes the pin under the pointer; Esc finishes."),
            actions: offersClear
                ? [PaneNoticeAction(title: L10n.string("Clear All")) { [weak self] in
                    self?.clearAllNotes()
                  }]
                : [],
            dismissTitle: L10n.string("Stop Annotating"),
            onDismiss: { [weak self] in self?.finishAnnotating() }
        )
        band.setAccessibilityIdentifier("simulator.annotate.band")
        view.addSubview(band)
        screenTopToControlRow.isActive = false
        NSLayoutConstraint.activate([
            band.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            band.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            isWorkspaceMember
                ? band.topAnchor.constraint(equalTo: workspaceContentTop.bottomAnchor)
                : band.topAnchor.constraint(equalTo: controlRow.bottomAnchor, constant: Design.Spacing.medium),
            screenView.topAnchor.constraint(equalTo: band.bottomAnchor, constant: Design.Spacing.medium),
        ])
        annotationBand = band
        annotationBandOffersClear = offersClear
    }

    private func finishAnnotating() {
        setAnnotatingNotes(false)
    }

    private func addNote(at point: CGPoint) {
        guard let device = lease?.device.id, screenView.image != nil else { return }
        if noteEditor != nil { commitNoteEditor() }
        screenView.noteMarks = annotationStore.annotations(for: device)
        guard screenView.noteMarks.count < SimulatorAnnotationStore.maximumCount else { return }
        let annotation = ImageAnnotation(point: point)
        screenView.noteMarks.append(annotation)
        screenView.selectedNoteID = annotation.id
        annotationStore.setAnnotations(screenView.noteMarks, for: device)
        updateSendBar()
        presentNoteEditor(for: annotation.id, isExisting: false)
    }

    private func selectNote(_ id: ImageAnnotation.ID?) {
        if noteEditor != nil { commitNoteEditor() }
        screenView.selectedNoteID = id
        if let id, screenView.noteMarks.contains(where: { $0.id == id }) {
            presentNoteEditor(for: id, isExisting: true)
        } else {
            dismissNoteEditor()
        }
    }

    private func presentNoteEditor(for id: ImageAnnotation.ID, isExisting: Bool) {
        dismissNoteEditor()
        guard let index = screenView.noteMarks.firstIndex(where: { $0.id == id }) else { return }
        let editor = BrowserAnnotationEditor(
            identifier: index + 1,
            note: screenView.noteMarks[index].note,
            isExisting: isExisting
        )
        editor.onSave = { [weak self] in self?.commitNoteEditor() }
        editor.onCancel = { [weak self] in self?.cancelNoteEditor() }
        editor.onDelete = { [weak self] in self?.deleteEditedNote() }
        editingNoteID = id
        noteEditor = editor
        positionNoteEditor()
        view.addSubview(editor)
        editor.focusNote()
    }

    private func positionNoteEditor() {
        guard let editor = noteEditor, let id = editingNoteID,
              let annotation = screenView.noteMarks.first(where: { $0.id == id }) else { return }
        let inset = Design.Spacing.small
        let width = min(Self.noteEditorWidth, max(0, view.bounds.width - inset * 2))
        editor.frame.size.width = width
        let height = editor.fittingSize.height
        let pin = ImageAnnotationGeometry.viewPoint(
            for: annotation, in: screenView.imageRect, isFlipped: false
        )
        let anchor = screenView.convert(pin, to: view)
        var origin = CGPoint(x: anchor.x + inset, y: anchor.y - height - inset)
        origin.x = min(max(view.bounds.minX + inset, origin.x), view.bounds.maxX - width - inset)
        origin.y = min(max(view.bounds.minY + inset, origin.y), view.bounds.maxY - height - inset)
        editor.frame = CGRect(origin: origin, size: CGSize(width: width, height: height))
    }

    private func commitNoteEditor() {
        guard let device = lease?.device.id, let id = editingNoteID, let editor = noteEditor else {
            return
        }
        if let index = screenView.noteMarks.firstIndex(where: { $0.id == id }) {
            screenView.noteMarks[index].note = editor.note
        }
        annotationStore.setAnnotations(screenView.noteMarks, for: device)
        finishNoteEditing()
    }

    private func cancelNoteEditor() {
        // A brand-new note the person never gave text to is discarded rather than left blank.
        if let device = lease?.device.id, let id = editingNoteID,
           let index = screenView.noteMarks.firstIndex(where: { $0.id == id }),
           screenView.noteMarks[index].note.isEmpty {
            screenView.noteMarks.remove(at: index)
            annotationStore.setAnnotations(screenView.noteMarks, for: device)
        }
        finishNoteEditing()
    }

    private func deleteEditedNote() {
        guard let device = lease?.device.id, let id = editingNoteID else { return }
        screenView.noteMarks.removeAll { $0.id == id }
        annotationStore.setAnnotations(screenView.noteMarks, for: device)
        finishNoteEditing()
    }

    private func finishNoteEditing() {
        dismissNoteEditor()
        screenView.selectedNoteID = nil
        view.window?.makeFirstResponder(screenView)
        updateSendBar()
    }

    private func dismissNoteEditor() {
        noteEditor?.removeFromSuperview()
        noteEditor = nil
        editingNoteID = nil
    }

    private func updateSendBar() {
        noteSendBar.setPending(count: pendingNotes.count, sending: isSendingNotes)
        refreshAnnotationChrome()
    }

    /// The annotation actions, shared by the annotate button's menu and the screen's. The button's
    /// menu keeps every row and disables what does not apply; the device's menu, which is about
    /// the whole device, leaves out note actions until there are notes to act on.
    private func annotationEntries(omittingUnavailable: Bool = false) -> [ThemedMenuEntry] {
        let hasNotes = !screenView.noteMarks.isEmpty
        let pending = pendingNotes.count
        let mode: ThemedMenuEntry = .item(ThemedMenuItem(
            title: isAnnotatingNotes ? L10n.string("Stop Annotating") : L10n.string("Annotate Device"),
            isSelected: isAnnotatingNotes,
            isEnabled: isAnnotatingNotes || canAnnotateNotes,
            onChoose: { [weak self] in self?.toggleAnnotating() }
        ))
        if omittingUnavailable, !hasNotes { return [mode] }
        return [
            mode,
            .item(ThemedMenuItem(
                title: pending > 0
                    ? L10n.format("Send %lld Notes", Int64(pending))
                    : L10n.string("Send Notes"),
                shortcut: KeyboardShortcut(key: "\r", modifiers: .command),
                isEnabled: pending > 0 && !isSendingNotes && annotationSessionID != nil,
                onChoose: { [weak self] in self?.sendPendingNotes() }
            )),
            .item(ThemedMenuItem(
                title: L10n.string("Copy Annotated Screenshot"),
                isEnabled: hasNotes,
                onChoose: { [weak self] in self?.exportAnnotatedFrame() }
            )),
            .item(ThemedMenuItem(
                title: L10n.string("Clear All Notes"),
                isEnabled: hasNotes,
                onChoose: { [weak self] in self?.clearAllNotes() }
            )),
        ]
    }

    private func presentAnnotationMenu(from anchor: ThemedMenuAnchor) -> Bool {
        annotationMenuSession = ThemedMenuPresenter.present(
            ThemedMenuPresentation(entries: annotationEntries(), minimumWidth: Self.annotationMenuWidth),
            from: annotateButton,
            anchor: anchor,
            selectedEntryIndex: nil,
            onChoose: { _, item in item.onChoose?() },
            onDismiss: { [weak self] in self?.annotationMenuSession = nil }
        )
        return annotationMenuSession != nil
    }

    private func clearAllNotes() {
        guard let device = lease?.device.id,
              !screenView.noteMarks.isEmpty else { return }
        dismissNoteEditor()
        screenView.noteMarks = []
        screenView.selectedNoteID = nil
        annotationStore.setAnnotations([], for: device)
        updateSendBar()
        flashStatus(L10n.string("Cleared notes"))
    }

    /// Delete the pin the person is pointing at (or has selected) — the simple removal, no editor.
    private func deleteHoveredNote(_ id: ImageAnnotation.ID) {
        guard isAnnotatingNotes else { return }
        deleteNote(id)
    }

    /// Remove one pin, from the keyboard in annotation mode or from its context menu in any mode.
    private func deleteNote(_ id: ImageAnnotation.ID) {
        guard let device = lease?.device.id else { return }
        if editingNoteID == id { dismissNoteEditor() }
        screenView.noteMarks.removeAll { $0.id == id }
        if screenView.selectedNoteID == id { screenView.selectedNoteID = nil }
        annotationStore.setAnnotations(screenView.noteMarks, for: device)
        updateSendBar()
    }

    /// Flatten the current frame with the note pins burned in and copy it to the clipboard, to share
    /// a marked-up screenshot. Reuses the app's shared flattening, so the pins match everywhere.
    private func exportAnnotatedFrame() {
        guard let image = screenView.image, !screenView.noteMarks.isEmpty,
              let flattened = ImageAnnotationFlattening.flattened(
                image, annotations: screenView.noteMarks
              ) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([flattened])
        flashStatus(L10n.string("Copied annotated screenshot"))
    }

    // MARK: - Frame fan-out

    /// When a live frame was captured. The helper stamps its frames on this Mac's uptime clock;
    /// an Android transport stamps on the emulator's own, so its frames count from arrival. A
    /// stamp from the future, or none at all, is not a capture time either.
    private func captureTime(of frame: SimulatorLiveFrame) -> SharedScreenTime {
        let now = SharedScreenTime.now
        switch liveBackend {
        case .direct, .sharedMemory:
            let stamp = SharedScreenTime(uptimeNanoseconds: frame.presentationTimeNanoseconds)
            return stamp.uptimeNanoseconds > 0 && stamp <= now ? stamp : now
        case .android, .screenshotFallback, nil:
            return now
        }
    }

    /// Every picture of the device goes through here, so the pane, its presenter window and the
    /// phones watching it never disagree about what the device shows.
    private func showFrame(
        _ frame: CGImage,
        orientation: SimulatorScreenOrientation = .portrait,
        at time: SharedScreenTime
    ) {
        if orientation != displayedFrameOrientation { cancelWorkspaceTouch() }
        displayedFrameOrientation = orientation
        shownFrameTime = time
        shareConsumers.show(frame, at: time, from: self)
        let image = NSImage(cgImage: frame, size: .zero)
        let previousSize = screenView.image?.size
        screenView.image = image
        if previousSize != image.size, image.size.width > 0, image.size.height > 0 {
            let aspect = image.size.width / image.size.height
            if abs(aspect - workspaceScreenAspect) > 0.001 {
                workspaceScreenAspect = aspect
                applyWorkspaceScreenAspect()
            }
            onFrameAspectChange?(aspect)
        }
        guard let presenter else { return }
        presenter.screenView.image = image
        presenter.adoptFrameSize(image.size)
    }

    private func setScreenInteraction(_ state: SimulatorScreenView.InteractionState) {
        screenView.interactionState = state
        presenter?.screenView.interactionState = state
        notifyShareViewersChanged()
    }

    private func setTouchIndicators(_ indicators: SimulatorTouchIndicators?) {
        screenView.touchIndicators = indicators
        presenter?.screenView.touchIndicators = indicators
    }

    // MARK: - Capture (screenshot)

    private func saveSnapshot() {
        guard let device = lease?.device, let data = currentFramePNG() else { return }
        let name = SimulatorCaptureSaver.suggestedName(device: device, fileExtension: "png")
        guard let url = SimulatorCaptureSaver.write(data, suggestedName: name, video: false) else {
            flashStatus(L10n.string("Could not save the screenshot"))
            return
        }
        revealCapture(url)
        flashStatus(L10n.string("Saved screenshot"))
    }

    private func copySnapshot() {
        guard let image = screenView.image else { return }
        SimulatorCaptureSaver.copyImage(image)
        flashStatus(L10n.string("Copied screenshot"))
    }

    private func saveSnapshotAs() {
        guard let device = lease?.device, let data = currentFramePNG() else { return }
        SimulatorCaptureSaver.saveAs(
            suggestedName: SimulatorCaptureSaver.suggestedName(device: device, fileExtension: "png"),
            contentType: .png,
            video: false,
            from: view.window
        ) { url in SimulatorCaptureSaver.writeData(data, to: url) }
    }

    /// Only one fixed-size control changes; no device/frame work runs on modifier events.
    private func updateCaptureModifiers(_ modifiers: NSEvent.ModifierFlags) {
        let copies = modifiers.contains(.control)
        guard copies != captureCopiesSnapshot else { return }
        captureCopiesSnapshot = copies
        refreshCaptureButton()
    }

    private func refreshCaptureButton() {
        let copies = captureCopiesSnapshot
        let title = copies ? L10n.string("Copy Screenshot") : L10n.string("Save Screenshot")
        captureButton.setSymbol(
            copies ? SimulatorPaneSymbols.copyScreenshot : SimulatorPaneSymbols.screenshot,
            accessibility: title
        )
        captureButton.toolTip = copies ? title
            : L10n.string("Save a screenshot of the device (hold Control to copy; right-click for options)")
        // ThemedIconButton freezes this closure at mouse-down, so releasing Control before
        // mouse-up cannot turn a copy into an unexpected file save.
        captureButton.onPress = { [weak self] in
            guard let self else { return }
            if copies { self.copySnapshot() } else { self.saveSnapshot() }
        }
    }

    private func captureEntries() -> [ThemedMenuEntry] {
        let hasFrame = lease != nil && screenView.image != nil
        return [
            .item(ThemedMenuItem(
                title: L10n.string("Copy Screenshot"),
                isEnabled: hasFrame,
                onChoose: { [weak self] in self?.copySnapshot() }
            )),
            .item(ThemedMenuItem(
                title: L10n.string("Save Screenshot"),
                isEnabled: hasFrame,
                onChoose: { [weak self] in self?.saveSnapshot() }
            )),
            .item(ThemedMenuItem(
                title: L10n.string("Save Screenshot As…"),
                isEnabled: hasFrame,
                onChoose: { [weak self] in self?.saveSnapshotAs() }
            )),
        ]
    }

    private func presentCaptureMenu(from anchor: ThemedMenuAnchor) -> Bool {
        captureMenuSession = ThemedMenuPresenter.present(
            ThemedMenuPresentation(entries: captureEntries(), minimumWidth: Self.menuWidth),
            from: captureButton,
            anchor: anchor,
            selectedEntryIndex: nil,
            onChoose: { _, item in item.onChoose?() },
            onDismiss: { [weak self] in self?.captureMenuSession = nil }
        )
        return captureMenuSession != nil
    }

    private func currentFramePNG() -> Data? {
        guard let image = screenView.image else { return nil }
        return Self.pngData(image)
    }

    /// `nonisolated`: a one-frame PNG encode, not main-actor work.
    private nonisolated static func pngData(_ image: NSImage) -> Data? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        return NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
    }

    // MARK: - Capture (recording)

    private static let menuWidth: CGFloat = 220

    var canRecord: Bool { lease != nil && screenView.image != nil && !isFinishingRecording }
    var isRecordingForCommands: Bool { isRecording }

    /// The record button, its menu, the screen's menu and the palette command all end here.
    /// Starting records what the pane shows, touches included when they are drawn.
    func toggleRecording() {
        if isRecording { stopRecording() } else { startStreamRecording() }
    }

    private func videoURL(for device: SimulatorDevice) -> URL {
        let directory = recordingDirectory ?? SimulatorCaptureSaver.defaultDirectory(video: true)
        return directory.appendingPathComponent(
            SimulatorCaptureSaver.suggestedName(device: device, fileExtension: "mov")
        )
    }

    /// simctl engine — pristine capture, no touch overlay.
    private func startSimctlRecording() {
        guard !isRecording, !isFinishingRecording, let device = lease?.device else { return }
        do {
            try simctlRecorder.start(deviceID: device.id.rawValue, to: videoURL(for: device)) {
                [weak self] finalized in self?.finishRecording(saved: finalized)
            }
            beginRecordingUI()
        } catch {
            flashStatus(L10n.string("Could not start recording"))
        }
    }

    /// Stream engine — records our frames with the touch overlay composited in.
    private func startStreamRecording() {
        guard !isRecording, !isFinishingRecording else { return }
        guard let device = lease?.device, let image = screenView.image,
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            flashStatus(L10n.string("Could not start recording"))
            return
        }
        guard let recorder = SimulatorStreamRecorder(
            url: videoURL(for: device), width: cgImage.width, height: cgImage.height
        ) else {
            flashStatus(L10n.string("Could not start recording"))
            return
        }
        streamRecorder = recorder
        beginRecordingUI()
        // The first frame is the one on screen now, so a still device still makes a movie.
        feedStreamRecorder(cgImage)
    }

    private func feedStreamRecorder(_ image: CGImage) {
        streamRecorder?.append(
            image: image,
            indicators: touchOverlayModel.indicators(),
            style: touchPreferences.style
        )
    }

    func stopRecording() {
        guard isRecording, !isFinishingRecording else { return }
        recordingTimer?.invalidate()
        recordingTimer = nil
        isFinishingRecording = true
        refreshRecordingPresentation()
        if let recorder = streamRecorder {
            streamRecorder = nil
            recorder.finish { [weak self] url in self?.finishRecording(saved: url) }
            // The recording no longer holds the stream open.
            releaseFramesIfUnwatched()
        } else {
            simctlRecorder.stop()  // finishRecording fires from its termination handler
        }
    }

    private func beginRecordingUI() {
        isRecording = true
        recordingStartedAt = Date()
        recordingTimer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshRecordingPresentation() }
        }
        RunLoop.current.add(timer, forMode: .common)
        recordingTimer = timer
        refreshRecordingPresentation()
    }

    private var recordingElapsedSeconds: Int {
        recordingStartedAt.map { max(0, Int(Date().timeIntervalSince($0))) } ?? 0
    }

    /// One place states what recording looks like: the button, the badge over the device, the
    /// screen's ring and the status line all change together.
    private func refreshRecordingPresentation() {
        guard isViewLoaded else { return }
        let elapsed = SimulatorRecordingBadge.elapsedText(recordingElapsedSeconds)
        let title: String
        if isFinishingRecording {
            title = L10n.string("Saving recording…")
        } else if isRecording {
            title = L10n.format("Stop Recording (%@)", elapsed)
        } else {
            title = L10n.string("Record Video")
        }
        recordButton.setSymbol(
            isRecording ? SimulatorPaneSymbols.stopRecording : SimulatorPaneSymbols.record,
            accessibility: title
        )
        recordButton.toolTip = isRecording ? title
            : L10n.string("Record a video of the device with its touches (right-click for options)")
        recordButton.isSelected = isRecording
        recordButton.isEnabled = isRecording ? !isFinishingRecording : canRecord
        recordingBadge.isHidden = !isRecording
        recordingBadge.phase = isFinishingRecording
            ? .finishing
            : .recording(elapsedSeconds: recordingElapsedSeconds)
        screenView.isRecording = isRecording && !isFinishingRecording
        // The status line ticks with the badge, unless it is briefly confirming something else.
        if isRecording, exportConfirmationTimer == nil { showRecordingStatus() }
    }

    /// While recording, the status line says so first — in the live-status colour, the one word
    /// the pane otherwise reserves for a lost device route.
    private func showRecordingStatus() {
        statusLabel.stringValue = isFinishingRecording
            ? L10n.string("Saving recording…")
            : L10n.format("Recording %@", SimulatorRecordingBadge.elapsedText(recordingElapsedSeconds))
        statusLabel.textColor = Design.Status.negative
    }

    private func finishRecording(saved url: URL?) {
        isRecording = false
        isFinishingRecording = false
        recordingStartedAt = nil
        recordingTimer?.invalidate()
        recordingTimer = nil
        refreshRecordingPresentation()
        if let url {
            revealCapture(url)
            flashStatus(L10n.string("Saved recording"))
        } else {
            renderState()
        }
    }

    /// `explained` adds a line under each way to record; the record button's own menu has room
    /// for that, the device's longer menu does not.
    private func recordEntries(explained: Bool = true) -> [ThemedMenuEntry] {
        if isRecording {
            return [.item(ThemedMenuItem(
                title: L10n.format(
                    "Stop Recording (%@)",
                    SimulatorRecordingBadge.elapsedText(recordingElapsedSeconds)
                ),
                isEnabled: !isFinishingRecording,
                onChoose: { [weak self] in self?.stopRecording() }
            ))]
        }
        let stream = ThemedMenuEntry.item(ThemedMenuItem(
            title: L10n.string("Record Video"),
            subtitle: explained ? L10n.string("What the pane shows, touches included") : nil,
            isEnabled: canRecord,
            onChoose: { [weak self] in self?.startStreamRecording() }
        ))
        // Full-resolution recording is CoreSimulator's own; an Android device records the stream.
        guard !platformTraits.platform.isAndroid else { return [stream] }
        return [
            stream,
            .item(ThemedMenuItem(
                title: L10n.string("Record High-Quality Video"),
                subtitle: explained ? L10n.string("Full resolution from Simulator, without touches") : nil,
                isEnabled: lease != nil && !isFinishingRecording,
                onChoose: { [weak self] in self?.startSimctlRecording() }
            )),
        ]
    }

    private func presentRecordMenu(from anchor: ThemedMenuAnchor) -> Bool {
        recordMenuSession = ThemedMenuPresenter.present(
            ThemedMenuPresentation(entries: recordEntries(), minimumWidth: Self.menuWidth),
            from: recordButton,
            anchor: anchor,
            selectedEntryIndex: nil,
            onChoose: { _, item in item.onChoose?() },
            onDismiss: { [weak self] in self?.recordMenuSession = nil }
        )
        return recordMenuSession != nil
    }

    // MARK: - Show touches

    /// The toolbar, the menus and the palette command share this; the choice is remembered, so
    /// a person who presents their device finds touches still on next time.
    func toggleShowTouches() {
        touchPreferences.showsLiveTouches.toggle()
    }

    var showsTouchesForCommands: Bool { showTouches }

    /// Reflects the stored choices everywhere they show. Called on load and whenever any pane or
    /// menu changes them.
    private func applyTouchPreferences() {
        let style = touchPreferences.style
        screenView.touchStyle = style
        presenter?.screenView.touchStyle = style
        let on = showTouches
        let title = on ? L10n.string("Hide Touches") : L10n.string("Show Touches")
        showTouchesButton.setSymbol(SimulatorPaneSymbols.touches, accessibility: title)
        showTouchesButton.isSelected = on
        showTouchesButton.setAccessibilityValue(on ? "on" : "off")
        // The display tick is the live overlay's alone; a recording reads the model per frame, so
        // turning the overlay off mid-recording clears the screen without dropping the movie's marks.
        if !on {
            touchDisplayTimer?.invalidate()
            touchDisplayTimer = nil
            setTouchIndicators(nil)
        }
    }

    private func touchStyleEntries() -> [ThemedMenuEntry] {
        let style = touchPreferences.style
        let colors: [ThemedMenuEntry] = SimulatorTouchStyle.Color.allCases.map { color in
            .item(ThemedMenuItem(
                title: Design.SimulatorTouch.name(color),
                image: Design.SimulatorTouch.swatch(color),
                isSelected: style.color == color,
                onChoose: { [weak self] in self?.updateTouchStyle { $0.color = color } }
            ))
        }
        let sizes: [ThemedMenuEntry] = SimulatorTouchStyle.Size.allCases.map { size in
            .item(ThemedMenuItem(
                title: Design.SimulatorTouch.name(size),
                isSelected: style.size == size,
                onChoose: { [weak self] in self?.updateTouchStyle { $0.size = size } }
            ))
        }
        return [
            .item(ThemedMenuItem(title: L10n.string("Color"), submenu: colors)),
            .item(ThemedMenuItem(title: L10n.string("Size"), submenu: sizes)),
            .item(ThemedMenuItem(
                title: L10n.string("Show Swipe Trail"),
                isSelected: style.showsTrail,
                onChoose: { [weak self] in self?.updateTouchStyle { $0.showsTrail.toggle() } }
            )),
        ]
    }

    private func touchEntries() -> [ThemedMenuEntry] {
        [
            .item(ThemedMenuItem(
                title: L10n.string("Show Touches"),
                help: L10n.string("Draw taps and swipes over the device, yours and the agent's"),
                isSelected: showTouches,
                onChoose: { [weak self] in self?.toggleShowTouches() }
            )),
            .separator,
            .header(L10n.string("Touch Style")),
        ] + touchStyleEntries()
    }

    private func updateTouchStyle(_ change: (inout SimulatorTouchStyle) -> Void) {
        var style = touchPreferences.style
        change(&style)
        touchPreferences.style = style
    }

    private func presentTouchMenu(from anchor: ThemedMenuAnchor) -> Bool {
        touchMenuSession = ThemedMenuPresenter.present(
            ThemedMenuPresentation(entries: touchEntries(), minimumWidth: Self.menuWidth),
            from: showTouchesButton,
            anchor: anchor,
            selectedEntryIndex: nil,
            onChoose: { _, item in item.onChoose?() },
            onDismiss: { [weak self] in self?.touchMenuSession = nil }
        )
        return touchMenuSession != nil
    }

    /// Record an input event into the touch overlay and make sure it is animating. No-op unless the
    /// overlay is on, so it costs nothing when hidden.
    private func feedTouchOverlay(_ apply: (SimulatorTouchOverlayModel) -> Void) {
        // Fed while the overlay is on (for the live view) or while stream-recording (for the movie),
        // so touches reach the recording even when the live overlay is off.
        guard showTouches || streamRecorder != nil else { return }
        apply(touchOverlayModel)
        // The tick only drives the live display; the recorder pulls indicators per frame.
        guard showTouches, touchDisplayTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickTouchOverlay() }
        }
        RunLoop.current.add(timer, forMode: .common)
        touchDisplayTimer = timer
    }

    private func tickTouchOverlay() {
        let indicators = touchOverlayModel.indicators()
        setTouchIndicators(indicators.isEmpty ? nil : indicators)
        if !touchOverlayModel.hasActivity {
            touchDisplayTimer?.invalidate()
            touchDisplayTimer = nil
            setTouchIndicators(nil)
        }
    }

    /// Feed the overlay from an input the pane or an agent sends (both routes converge here).
    private func showInputInOverlay(_ input: SimulatorBridgeInput) {
        switch input {
        case .tap(let x, let y):
            feedTouchOverlay { $0.tap(at: CGPoint(x: x, y: y)) }
        case .drag(let fromX, let fromY, let toX, let toY, _):
            feedTouchOverlay {
                $0.contactBegan(at: CGPoint(x: fromX, y: fromY))
                $0.contactMoved(to: CGPoint(x: toX, y: toY))
                $0.contactEnded(at: CGPoint(x: toX, y: toY))
            }
        case .touch(let phase, let x, let y):
            let point = CGPoint(x: x, y: y)
            feedTouchOverlay {
                switch phase {
                case .began: $0.contactBegan(at: point)
                case .moved: $0.contactMoved(to: point)
                case .ended, .cancelled: $0.contactEnded(at: point)
                }
            }
        case .text, .button:
            break
        }
    }

    // MARK: - Presenter window

    var isPresenterWindowOpen: Bool { presenter != nil }

    /// The toolbar button, the screen's menu and the palette command share this.
    func togglePresenterWindow() {
        if presenter != nil { closePresenterWindow() } else { openPresenterWindow() }
    }

    private func openPresenterWindow() {
        guard presenter == nil, let device = lease?.device else { return }
        let controller = SimulatorPresenterWindowController(deviceName: device.name)
        let mirror = controller.screenView
        mirror.namesDevice = screenView.namesDevice
        mirror.onTap = { [weak self] point in
            self?.submitInput(.tap(x: Double(point.x), y: Double(point.y)))
        }
        mirror.onTouchBegan = { [weak self] point in self?.beginTouchStream(at: point) }
        mirror.onTouchMoved = { [weak self] point in self?.moveTouchStream(to: point) }
        mirror.onTouchEnded = { [weak self] point in self?.endTouchStream(at: point) }
        mirror.onScroll = { [weak self] point, deltaX, deltaY in
            self?.scrollDevice(at: point, deltaX: deltaX, deltaY: deltaY)
        }
        mirror.onText = { [weak self] text in self?.submitInput(.text(text)) }
        mirror.onContextMenu = { [weak self, weak mirror] request in
            guard let self, let mirror else { return false }
            return self.presentScreenMenu(request, from: mirror, includesNotes: false)
        }
        mirror.touchStyle = touchPreferences.style
        mirror.interactionState = screenView.interactionState
        mirror.touchIndicators = screenView.touchIndicators
        if let image = screenView.image {
            mirror.image = image
            controller.adoptFrameSize(image.size)
        }
        controller.content.onKeyEquivalent = { [weak self] event in
            self?.performSimulatorShortcut(event) ?? false
        }
        controller.onClose = { [weak self, weak controller] in
            guard let self, let controller, self.presenter === controller else { return }
            self.presenter = nil
            self.refreshPresenterButton()
            self.releaseFramesIfUnwatched()
        }
        presenter = controller
        controller.placeBeside(view.window)
        refreshPresenterButton()
        // The stream now has a viewer even if this pane is hidden.
        hiddenTransportReleaseTask?.cancel()
        hiddenTransportReleaseTask = nil
        reconnectTransportForInputIfNeeded(on: device.id)
        startFrameLoop()
        showPresenterWindow(controller)
    }

    private func closePresenterWindow() {
        guard let controller = presenter else { return }
        presenter = nil
        controller.onClose = nil
        controller.close()
        refreshPresenterButton()
        releaseFramesIfUnwatched()
    }

    private func refreshPresenterButton() {
        let open = presenter != nil
        let title = open ? L10n.string("Close Presenter Window") : L10n.string("Open Presenter Window")
        presenterButton.setSymbol(SimulatorPaneSymbols.presenter, accessibility: title)
        presenterButton.toolTip = open ? title
            : L10n.string("Open the device alone in its own window, to share in Meet or Zoom")
        presenterButton.isSelected = open
        presenterButton.isEnabled = open || (lease != nil && !requiresLeaseRefresh)
    }

    /// The window a consent sheet belongs to: the presenter's when that is where the person is
    /// working, the pane's otherwise.
    private var interactionWindow: NSWindow? {
        if let window = presenter?.window, window.isKeyWindow || view.window == nil {
            return window
        }
        return view.window
    }

    // MARK: - Screen context menu

    /// Everything the pane does to the device, offered where the device is: capture, recording,
    /// notes, overlays and the presenter window. Built on each open from current state — a fixed
    /// list of about fifteen rows, so there is nothing to cache.
    func screenMenuEntries(
        for request: SimulatorScreenView.ContextMenuRequest,
        includesNotes: Bool,
        includesWorkspaceActions: Bool = true,
        includesSharedTouchSettings: Bool = true
    ) -> [ThemedMenuEntry] {
        var entries: [ThemedMenuEntry] = []

        if includesNotes, let noteID = request.noteID,
           let index = screenView.noteMarks.firstIndex(where: { $0.id == noteID }) {
            entries.append(.header(L10n.format("Note %lld", Int64(index + 1))))
            entries.append(.item(ThemedMenuItem(
                title: L10n.string("Edit Note…"),
                onChoose: { [weak self] in self?.selectNote(noteID) }
            )))
            entries.append(.item(ThemedMenuItem(
                title: L10n.string("Delete Note"),
                onChoose: { [weak self] in self?.deleteNote(noteID) }
            )))
            entries.append(.separator)
        }

        entries += captureEntries()
        entries.append(.separator)
        entries += recordEntries(explained: false)
        entries += lastSecondsMenuEntries()

        if includesNotes {
            entries.append(.separator)
            let canAdd = canAnnotateNotes
                && screenView.noteMarks.count < SimulatorAnnotationStore.maximumCount
            if let point = request.point {
                entries.append(.item(ThemedMenuItem(
                    title: L10n.string("Add Note Here"),
                    isEnabled: canAdd,
                    onChoose: { [weak self] in self?.addNote(at: point) }
                )))
            }
            entries += annotationEntries(omittingUnavailable: true)
        }

        if includesSharedTouchSettings {
            entries.append(.separator)
            entries += sharedTouchSettingEntries()
        }
        if includesNotes {
            if !includesSharedTouchSettings { entries.append(.separator) }
            entries.append(.item(ThemedMenuItem(
                title: L10n.string("Inspect Elements"),
                isSelected: isInspecting,
                isEnabled: streamSession != nil || isInspecting,
                onChoose: { [weak self] in self?.toggleInspection() }
            )))
        }

        entries.append(.separator)
        if includesNotes {
            entries.append(.item(ThemedMenuItem(
                title: presenter == nil
                    ? L10n.string("Open Presenter Window")
                    : L10n.string("Close Presenter Window"),
                isEnabled: presenter != nil || lease != nil,
                onChoose: { [weak self] in self?.togglePresenterWindow() }
            )))
            entries.append(.item(ThemedMenuItem(
                title: L10n.string("Allow Control from iPhone"),
                isSelected: allowsPhoneControl,
                isEnabled: canAllowPhoneControl,
                onChoose: { [weak self] in self?.togglePhoneControl() }
            )))
        } else {
            entries.append(.item(ThemedMenuItem(
                title: L10n.string("Keep on Top"),
                isSelected: presenter?.keepsOnTop == true,
                onChoose: { [weak self] in
                    guard let presenter = self?.presenter else { return }
                    presenter.keepsOnTop.toggle()
                }
            )))
            entries.append(.item(ThemedMenuItem(
                title: L10n.string("Close Presenter Window"),
                onChoose: { [weak self] in self?.closePresenterWindow() }
            )))
        }
        if includesNotes, includesWorkspaceActions,
           let extras = workspaceMenuExtras?(), !extras.isEmpty {
            entries.append(.separator)
            entries += extras
        }
        return entries
    }

    private func presentScreenMenu(
        _ request: SimulatorScreenView.ContextMenuRequest,
        from source: SimulatorScreenView,
        includesNotes: Bool
    ) -> Bool {
        guard lease != nil else { return false }
        if includesNotes, noteEditor != nil { commitNoteEditor() }
        screenMenuSession = ThemedMenuPresenter.present(
            ThemedMenuPresentation(
                entries: screenMenuEntries(for: request, includesNotes: includesNotes),
                minimumWidth: Self.menuWidth
            ),
            from: source,
            anchor: request.anchor,
            selectedEntryIndex: nil,
            onChoose: { _, item in item.onChoose?() },
            onDismiss: { [weak self] in self?.screenMenuSession = nil }
        )
        return screenMenuSession != nil
    }

    /// Briefly show a confirmation in the status line, then restore the normal state.
    private func flashStatus(_ text: String) {
        statusLabel.stringValue = text
        statusLabel.textColor = Design.Text.secondary
        exportConfirmationTimer?.invalidate()
        let timer = Timer(timeInterval: 1.8, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.exportConfirmationTimer = nil
                self?.renderState()
            }
        }
        RunLoop.current.add(timer, forMode: .common)
        exportConfirmationTimer = timer
    }

    /// Hand the pending notes to the session as a message, mirroring the browser's send: save any
    /// open note first, then remove only the unchanged notes acknowledged by delivery.
    private func sendPendingNotes() {
        guard let device = lease?.device,
              let sessionID = annotationSessionID else { return }
        if noteEditor != nil { commitNoteEditor() }
        let pending = pendingNotes
        guard !isSendingNotes, !pending.isEmpty else { return }
        isSendingNotes = true
        updateSendBar()
        let text = Self.annotationMessage(
            allNotes: screenView.noteMarks, pending: pending, device: device
        )
        SessionMessageDelivery.deliver(text, to: sessionID) { [weak self] outcome in
            guard let self else { return }
            self.isSendingNotes = false
            switch outcome {
            case .sentNow, .queuedBehindTurn:
                var delivered = pending
                if self.lease?.device.id == device.id,
                   let editingID = self.editingNoteID, let editor = self.noteEditor {
                    // A newer, unsaved draft belongs to the person still typing. Keep both
                    // its pin and its editor instead of finishing their edit on delivery.
                    delivered.removeAll { $0.id == editingID && $0.note != editor.note }
                    if delivered.contains(where: { $0.id == editingID }) {
                        self.finishNoteEditing()
                    }
                }
                self.annotationStore.removeDelivered(delivered, for: device.id)
                if self.lease?.device.id == device.id {
                    self.screenView.noteMarks = self.annotationStore.annotations(for: device.id)
                    if !self.screenView.noteMarks.contains(where: { $0.id == self.screenView.selectedNoteID }) {
                        self.screenView.selectedNoteID = nil
                    }
                }
            case .noLiveSurface, .busyTerminal, .typedUnconfirmed, .notTaken:
                break  // Stay pending; the person can send again when the chat is ready.
            }
            self.updateSendBar()
        }
    }

    /// The message the agent receives. Notes are numbered by their pin (their position in the full
    /// list) so the text matches what the person sees, and the normalized point feeds `simulator_tap`.
    static func annotationMessage(
        allNotes: [ImageAnnotation],
        pending: [ImageAnnotation],
        device: SimulatorDevice
    ) -> String {
        let pendingIDs = Set(pending.map(\.id))
        let entries = allNotes.enumerated().compactMap { index, note -> String? in
            guard pendingIDs.contains(note.id) else { return nil }
            return """
                Annotation \(index + 1)
                Device: \(device.name) (\(device.id.rawValue))
                Position: (\(note.point.x), \(note.point.y)) normalized
                Note: \(note.note)
                """
        }
        // localization-ignore: message content sent to the agent, matching browser annotations.
        return "Please address these Simulator annotations from me:\n\n"
            + entries.joined(separator: "\n\n")
    }

    private func showFailure(_ error: Error) {
        requiresLeaseRefresh = lease != nil
        stopTransport()
        if isRecording { stopRecording() }
        screenView.image = nil
        presenter?.screenView.image = nil
        let detail = (error as? SimulatorControlError)?.diagnosticDetail
            ?? error.localizedDescription
        preparationFailureDetail = String(detail.prefix(Self.maximumDiagnosticCharacters))
        let message: String
        if case .commandFailed = error as? SimulatorControlError {
            message = platformTraits.string(.unreachable)
        } else {
            message = error.localizedDescription
        }
        presentationState = .failed(String(message.prefix(Self.maximumRecoveryMessageCharacters)))
    }

    private func showRecovery(message: String) {
        let recovery: SimulatorRecoveryView
        if let recoveryView {
            recovery = recoveryView
        } else {
            recovery = SimulatorRecoveryView()
            recovery.namesDevice = screenView.namesDevice
            recovery.onRetry = { [weak self] in self?.retry() }
            recovery.onChoose = { [weak self] in self?.chooseRecoveryDevice() }
            view.addSubview(recovery)
            NSLayoutConstraint.activate([
                recovery.leadingAnchor.constraint(equalTo: screenView.leadingAnchor),
                recovery.trailingAnchor.constraint(equalTo: screenView.trailingAnchor),
                recovery.topAnchor.constraint(equalTo: screenView.topAnchor),
                recovery.bottomAnchor.constraint(equalTo: screenView.bottomAnchor),
            ])
            recoveryView = recovery
        }
        recovery.detail = message
        recovery.toolTip = preparationFailureDetail
        recovery.chooseButton.isEnabled = recoveryDiscoveryTask == nil
        recovery.isHidden = false
    }

    /// Discovery is one bounded asynchronous operation per explicit click, never a failure poll.
    private func chooseRecoveryDevice() {
        guard recoveryDiscoveryTask == nil, let recoveryView else { return }
        recoveryView.chooseButton.isEnabled = false
        let generation = preparationGeneration
        recoveryDiscoveryTask = Task { [weak self, leaseManager] in
            defer {
                if self?.preparationGeneration == generation {
                    self?.recoveryDiscoveryTask = nil
                    self?.recoveryView?.chooseButton.isEnabled = true
                }
            }
            do {
                let devices = try await leaseManager.availableDevices()
                try Task.checkCancellation()
                guard let self, let recovery = self.recoveryView, !recovery.isHidden else { return }
                self.devices = devices
                let entries = SimulatorWorkspaceViewController.groupedDeviceEntries(devices) { device in
                    ThemedMenuItem(title: device.name, subtitle: device.unavailableReason ?? device.runtimeName,
                                   isEnabled: device.isAdoptable,
                                   onChoose: { [weak self] in self?.selectRecoveryDevice(device.id) })
                }
                guard !entries.isEmpty else {
                    recovery.detail = L10n.string("No available iOS Simulator device is installed in Xcode.")
                    return
                }
                self.recoveryMenuSession = ThemedMenuPresenter.present(
                    ThemedMenuPresentation(entries: entries, minimumWidth: Self.menuWidth), from: recovery.chooseButton,
                    selectedEntryIndex: nil, onChoose: { _, item in item.onChoose?() },
                    onDismiss: { [weak self] in self?.recoveryMenuSession = nil }
                )
            } catch {
                guard !Task.isCancelled else { return }
                self?.showFailure(error)
            }
        }
    }

    func selectRecoveryDevice(_ id: SimulatorDeviceID) {
        if id == selectedDeviceID { retry() }
        else if let onRecoveryDeviceSelection { onRecoveryDeviceSelection(id) }
        else { selectDevice(id) }
    }

    private func deviceSymbol(_ device: SimulatorDevice?) -> String {
        SimulatorPlatformTraits.symbolName(
            for: device?.family, platform: device?.platform ?? selectedDeviceID?.platform ?? .iOSSimulator
        )
    }

    private func renderState() {
        guard isViewLoaded else { return }
        applyPlatformButtons()
        applyPlatformWording()
        recoveryView?.isHidden = true
        switch presentationState {
        case .idle:
            deviceChip.configure(symbolName: deviceSymbol(nil), title: L10n.string("Choose Simulator"))
            statusLabel.stringValue = L10n.string("Starting…")
            statusLabel.textColor = Design.Text.tertiary
            retryButton.isEnabled = true
        case .discovering:
            statusLabel.stringValue = L10n.string("Starting…")
            statusLabel.textColor = Design.Text.tertiary
            retryButton.isEnabled = false
        case .preparing(let id):
            let candidate = devices.first(where: { $0.id == id })
            let name = candidate?.name ?? SimulatorPlatformTraits.traits(for: id.platform).placeholderName
            deviceChip.configure(symbolName: deviceSymbol(candidate), title: name)
            statusLabel.stringValue = L10n.format("Preparing %@…", name)
            statusLabel.textColor = Design.Text.tertiary
            retryButton.isEnabled = false
        case .ready(let device):
            deviceChip.configure(symbolName: deviceSymbol(device), title: device.name)
            // The chip already names the device, and a live stream under granted control is the
            // default: the line stays quiet then and speaks up only for what needs attention.
            // Which transport carries the pixels is a diagnostic, so it moves to the tooltip.
            var status: [String] = []
            switch liveBackend {
            case .screenshotFallback: status.append(L10n.string("Disconnected"))
            case nil: status.append(L10n.string("Connecting…"))
            case .direct, .sharedMemory, .android: break
            }
            if let control = controlStatus() { status.append(control) }
            status += shareStatusParts()
            // A tile beside peers is narrow: what needs attention leads, and the runtime (also in
            // the name's tooltip) is the quiet line only when there is nothing else to say.
            if !(isWorkspaceMember && workspaceRole != .solo && !status.isEmpty) {
                status.insert(device.runtimeName, at: 0)
            }
            statusLabel.stringValue = status.joined(separator: " · ")
            statusLabel.textColor = isDisconnected ? Design.Status.negative : Design.Text.tertiary
            retryButton.isEnabled = true
        case .failed(let message):
            statusLabel.stringValue = L10n.string("Unavailable")
            statusLabel.textColor = Design.Text.secondary
            retryButton.isEnabled = true
            showRecovery(message: message)
        }
        if isRecording { showRecordingStatus() }
        let deviceIsReady: Bool
        if case .ready = presentationState { deviceIsReady = true }
        else { deviceIsReady = false }
        logsButton.isEnabled = deviceIsReady && selectedDeviceID != nil
        for button in [captureButton, inspectButton, annotateButton] { button.isEnabled = deviceIsReady }
        recordButton.isEnabled = isRecording ? !isFinishingRecording : canRecord
        refreshPresenterButton()
        // The selected device is useful identity even when it is the only available target.
        // Keeping the chip enabled also lets the user inspect that one-item choice instead of
        // washing the device name out as though Simulator itself were unavailable.
        deviceChip.isEnabled = !devices.isEmpty
        configureControlButton(for: lease?.device)
        configureHardwareButtons()
        configureAppearanceButton()
        var tooltipLines = [statusLabel.stringValue]
        if case .failed(let message) = presentationState { tooltipLines.append(message) }
        if case .ready = presentationState, let backend = liveBackendDescription {
            tooltipLines.append(backend)
        }
        if let lastStreamFailure,
           !lastStreamFailure.isEmpty,
           lastStreamFailure != statusLabel.stringValue {
            tooltipLines.append(lastStreamFailure)
        }
        if case .failed = presentationState, let preparationFailureDetail {
            tooltipLines.append(preparationFailureDetail)
        }
        statusLabel.toolTip = tooltipLines.joined(separator: "\n")
        notifyShareViewersChanged()
        if isWorkspaceMember {
            let name = workspaceDeviceName
            workspaceTitle.title = name
            workspaceTitle.toolTip = [name, adoptedDevice?.runtimeName].compactMap { $0 }.joined(separator: " · ")
            if name != reportedWorkspaceName {
                let optionsTitle = "\(L10n.string("Device Options")): \(name)"
                workspaceTileMenuButton.setSymbol("chevron.down", accessibility: optionsTitle)
                workspaceTileMenuButton.toolTip = optionsTitle
                let removeTitle = L10n.format("Remove %@ from Workspace", name)
                workspaceRemoveButton.setSymbol("xmark", accessibility: removeTitle)
                workspaceRemoveButton.toolTip = removeTitle
                reportedWorkspaceName = name
                onWorkspaceIdentityChange?()
            }
        }
    }

    /// Red is kept for a pane that lost its device route: on the view-only fallback, or when
    /// enabling control failed. Everything else — connecting, a hint to click — is ordinary text.
    private var isDisconnected: Bool {
        if case .screenshotFallback = liveBackend { return true }
        if case .failed = controlActivity { return true }
        return false
    }

    private var liveBackendDescription: String? {
        switch liveBackend {
        case .direct(.h264): L10n.string("Live H.264")
        case .direct(.jpeg): L10n.string("Live JPEG")
        case .sharedMemory: L10n.string("Live shared memory")
        case .android(.emulatorControl): L10n.string("Live emulator gRPC")
        case .android(.screenRecord): L10n.string("Live adb")
        case .screenshotFallback: L10n.string("Preview fallback")
        case nil: nil
        }
    }

    private func deviceEntries() -> [ThemedMenuEntry] {
        SimulatorWorkspaceViewController.groupedDeviceEntries(devices) { device in
            ThemedMenuItem(
                title: device.name,
                subtitle: device.unavailableReason ?? device.runtimeName,
                representedValue: device.id.rawValue,
                isSelected: device.id == selectedDeviceID,
                isEnabled: device.isAdoptable || device.id == selectedDeviceID
            )
        }
    }

    var frameImageForTesting: NSImage? { screenView.image }
    var liveBackendForTesting: SimulatorLiveBackend? { liveBackend }
    var isPresentedForTesting: Bool { isPresented }
    var screenInteractionStateForTesting: SimulatorScreenView.InteractionState {
        screenView.interactionState
    }
    var screenViewForTesting: SimulatorScreenView { screenView }
    var statusForTesting: String { statusLabel.stringValue }
    var recoveryViewForTesting: SimulatorRecoveryView? { recoveryView }
    var statusViewForTesting: NSView { statusLabel }
    var statusTooltipForTesting: String { statusLabel.toolTip ?? "" }
    var controlButtonForTesting: ThemedIconButton { controlButton }
    var logsButtonForTesting: ThemedIconButton { logsButton }
    var recordButtonForTesting: ThemedIconButton { recordButton }
    var recordingBadgeForTesting: SimulatorRecordingBadge { recordingBadge }
    var showTouchesButtonForTesting: ThemedIconButton { showTouchesButton }
    var annotateButtonForTesting: ThemedIconButton { annotateButton }
    var presenterButtonForTesting: ThemedIconButton { presenterButton }
    var annotationBandForTesting: PaneNoticeView? { annotationBand }

    /// Puts the pane's recording presentation on screen without a recorder, so a render can show
    /// it without writing a movie into the developer's Movies folder. The recording path itself
    /// is covered by `SimulatorPaneControlsTests` with an injected directory.
    func showRecordingPresentationForTesting(elapsedSeconds: Int?) {
        isRecording = elapsedSeconds != nil
        isFinishingRecording = false
        recordingStartedAt = elapsedSeconds.map { Date().addingTimeInterval(-TimeInterval($0)) }
        refreshRecordingPresentation()
        renderState()
    }
    func performScreenPrimaryActionForTesting() -> Bool { screenView.performPrimaryAction() }
    func retryForTesting() { retry() }
}

// MARK: - Scenarios

/// A scenario drives the member through the same lease and the same rule for public device
/// mutations as an agent's install: starting the app quiesces the direct stream for the bounded
/// `simctl`/`am` transaction and reconnects after it. A step's link is not a device mutation (see
/// `SimctlSimulatorControl.openAppLink`), so the stream keeps running and the transition is seen.
extension SimulatorPaneViewController: SimulatorScenarioTarget {
    var scenarioDeviceID: SimulatorDeviceID? { lease?.device.id }
    var scenarioDeviceName: String { workspaceDeviceName }

    func launchScenarioApp(_ launch: SimulatorAppLaunch, appearance: SimulatorScenarioAppearance?) async throws {
        guard let deviceID = lease?.device.id else { throw SimulatorScenarioError.noDevice }
        if let appearance {
            try await control.setAppearance(dark: appearance == .dark, on: deviceID)
            appearanceIsDark = appearance == .dark
        }
        stopTransport()
        SimulatorDeviceTransactions.shared.begin(on: deviceID)
        defer {
            SimulatorDeviceTransactions.shared.end(on: deviceID)
            if !wantsFrames, agentCommandTasks.isEmpty { scheduleHiddenTransportRelease() }
        }
        _ = try await control.launchApp(launch, on: deviceID)
        guard lease?.device.id == deviceID else { throw SimulatorScenarioError.deviceNotInWorkspace }
    }

    func openScenarioLink(_ link: SimulatorAppLink) async throws {
        guard let deviceID = lease?.device.id else { throw SimulatorScenarioError.noDevice }
        try await control.openAppLink(link, on: deviceID)
    }
}

// MARK: - Simulator sharing

/// A phone watching this device is one more viewer of the pane's stream, beside the presenter
/// window and a recording: it keeps frames flowing while the pane is hidden, never owns the
/// device, and reaches it only through the pane's own consent, orientation and touch path.
extension SimulatorPaneViewController: SharedScreenSource {
    var shareScreenID: SharedScreenID? { selectedDeviceID.map(SharedScreenID.init(simulator:)) }
    var shareScreenName: String { workspaceDeviceName }

    var shareRuntimeName: String? {
        lease?.device.runtimeName ?? devices.first { $0.id == selectedDeviceID }?.runtimeName
    }

    var shareStatus: SharedScreenStatus {
        if publicTransactionCount > 0 { return .busy }
        if requiresLeaseRefresh { return .unavailable }
        switch presentationState {
        case .failed:
            return .unavailable
        case .idle, .discovering, .preparing:
            return .connecting
        case .ready:
            switch liveBackend {
            case .direct, .sharedMemory, .android:
                return streamSession != nil ? .live : .connecting
            case .screenshotFallback:
                return .reconnecting
            case nil:
                return .connecting
            }
        }
    }

    /// A Simulator takes one finger, through the pane's own consent, orientation and touch path.
    var shareTraits: SharedScreenTraits { SharedScreenTraits(input: .oneFinger) }

    var shareTouchOwner: SharedScreenTouchOwner? { touchStreamActive ? touchStreamOwner : nil }

    func addShareConsumer(_ id: SharedScreenConsumerID, consumer: any SharedScreenConsumer) {
        shareConsumers.add(consumer, as: id)
        // The stream now has a consumer even if this pane is hidden.
        hiddenTransportReleaseTask?.cancel()
        hiddenTransportReleaseTask = nil
        if let device = lease?.device {
            reconnectTransportForInputIfNeeded(on: device.id)
            startFrameLoop()
            // The phone gets the picture already on screen instead of waiting for it to change.
            if let picture = screenView.image?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                consumer.shareSource(self, didShow: picture, at: shownFrameTime)
            }
        } else if let deviceID = selectedDeviceID {
            // A restored pane that was never shown has not adopted its device yet. Watching it
            // adopts it the way showing the pane would.
            prepareForAgent(deviceID: deviceID) { [weak self] _ in
                self?.startFrameLoop()
                self?.notifyShareViewersChanged()
            }
        }
        renderState()
    }

    func removeShareConsumer(_ id: SharedScreenConsumerID) {
        guard shareConsumers.remove(id) else { return }
        if touchStreamActive, touchStreamOwner == .viewer(id) { cancelWorkspaceTouch() }
        releaseFramesIfUnwatched()
        renderState()
    }

    func shareTap(
        at point: CGPoint,
        from viewer: SharedScreenConsumerID,
        completion: @escaping @MainActor (SharedScreenInputOutcome) -> Void
    ) {
        guard lease != nil else {
            completion(.refused(.deliveryFailed))
            return
        }
        guard !touchStreamActive else {
            completion(.refused(.touchHeld))
            return
        }
        let input = SimulatorBridgeInput.tap(x: Double(point.x), y: Double(point.y))
        showInputInOverlay(input)
        sendInput(input, sourceOrientation: displayedFrameOrientation) { result in
            switch result {
            case .success: completion(.accepted)
            case .failure: completion(.refused(.deliveryFailed))
            }
        }
    }

    func shareTouch(
        _ phase: RemoteSimulatorTouchPhase,
        at point: CGPoint,
        from viewer: SharedScreenConsumerID
    ) -> SharedScreenInputOutcome {
        let owner = SharedScreenTouchOwner.viewer(viewer)
        switch phase {
        case .began:
            guard lease != nil else { return .refused(.deliveryFailed) }
            return beginTouchStream(at: point, owner: owner) ? .accepted : .refused(.touchHeld)
        case .moved:
            guard touchStreamActive, touchStreamOwner == owner else { return .ignored }
            moveTouchStream(to: point, owner: owner)
            return .accepted
        case .ended:
            guard touchStreamActive, touchStreamOwner == owner else { return .ignored }
            endTouchStream(at: point, owner: owner)
            return .accepted
        case .cancelled:
            guard touchStreamActive, touchStreamOwner == owner else { return .ignored }
            cancelWorkspaceTouch()
            return .accepted
        case .unknown:
            return .ignored
        }
    }

    // MARK: Phone control

    /// Whether phones may drive this device, as its menu shows it.
    var allowsPhoneControl: Bool {
        guard let deviceID = lease?.device.id else { return false }
        return SimulatorPhoneControlGrants.shared.allowsPhoneControl(of: deviceID)
    }

    /// Phones can watch any simulator; only an adopted iOS Simulator can be handed to one.
    var canAllowPhoneControl: Bool {
        lease?.device.platform == .iOSSimulator && !requiresLeaseRefresh
    }

    /// Lets the owner's paired phones drive this exact device, or takes that back. A phone touch
    /// also needs the Mac's own control consent, so allowing asks for it here, where the person
    /// is — an explicit choice, like the Control button, so it may ask again after a denial.
    func togglePhoneControl() {
        guard let device = lease?.device, canAllowPhoneControl else { return }
        let grants = SimulatorPhoneControlGrants.shared
        guard !grants.allowsPhoneControl(of: device.id) else {
            grants.setPhoneControl(false, for: device.id)
            phoneControlDidChange()
            return
        }
        if inputAuthorizer.decision(for: device.id) == true {
            grants.setPhoneControl(true, for: device.id)
            phoneControlDidChange()
            return
        }
        if inputAuthorizer.decision(for: device.id) == false {
            inputAuthorizer.resetDecision(for: device.id)
            controlAuthorizationDecisions.removeValue(forKey: device.id)
        }
        inputAuthorizer.authorize(device: device, in: interactionWindow) { [weak self] approved in
            guard let self else { return }
            self.controlAuthorizationDecisions[device.id] = approved
            if approved, self.lease?.device.id == device.id {
                grants.setPhoneControl(true, for: device.id)
            }
            self.phoneControlDidChange()
        }
    }

    private func phoneControlDidChange() {
        if let sessionID = annotationSessionID {
            ScreenSharingHost.shared.screensChanged(in: sessionID)
        }
        renderState()
    }

    /// Who holds the finger changed: the status line says when a phone does, and every watching
    /// phone hears it.
    private func touchOwnershipChanged() {
        guard !shareConsumers.isEmpty else { return }
        renderState()
        // `renderState` says nothing while the pane's view has never been loaded.
        notifyShareViewersChanged()
    }

    private func notifyShareViewersChanged() {
        shareConsumers.changed(self)
    }

    /// The pane's quiet line says who is taking its pictures, in the words every screen uses, and
    /// louder when a phone is touching.
    private func shareStatusParts() -> [String] {
        let phoneTouches: Bool
        if touchStreamActive, case .viewer = touchStreamOwner { phoneTouches = true } else { phoneTouches = false }
        return SharedScreenStatusWords.parts(for: shareConsumers.summary, viewerHoldsFinger: phoneTouches)
    }
}

// MARK: - Last 30 seconds

extension SimulatorPaneViewController: ScreenClipKeepingTab {
    var chatSessionID: SessionID? { annotationSessionID }

    func showClipMessage(_ message: String) {
        flashStatus(message)
    }
}
