import AppKit

/// What a session is actually running: where it is, the processes it has spawned, and the ports
/// those processes are listening on.
///
/// The panel exists because the terminal answers none of this. An agent that started a dev
/// server three turns ago has scrolled the port out of view, and "is it on 3000 or 5173, and can
/// the phone on my desk reach it" is a question the scrollback can only answer by being read
/// backwards. The bind address is half that answer and the half a port number omits.
///
/// Two things shape the implementation:
///
/// - **It polls, and only while it is on screen.** Processes and ports raise no filesystem
///   event, so unlike the review pane there is nothing to watch — the only honest option is to
///   ask again. `WindowAwareView` gates that on the tab being visible, so a panel nobody is
///   looking at costs nothing.
/// - **A poll rebuilds rows only when the *shape* changed.** CPU and memory move every tick, so
///   rebuilding on every reading would throw away the hover under the pointer and the scroll
///   position several times a second. The row set is rebuilt when a process or port appears or
///   goes away; otherwise the numbers are written into the rows already on screen.
final class SessionInfoViewController: NSViewController {

    private enum UsageRowID: Hashable {
        case total
        case mainAgent
        case subagents
        case input
        case cache
        case output
        case cost
        case pending
        case model(String)
    }

    private struct UsageRowPresentation {
        let id: UsageRowID
        let primary: String
        let secondary: String
        /// One cell per column of the table — tokens, then cost — "" where the row has nothing
        /// to say in a column, so a cost-only row keeps its figure under Cost.
        let values: [String]
        /// The same readings with their units, which the column titles carry for the eye.
        let spoken: [String]

        var accessibilityLabel: String {
            ([primary, secondary] + spoken)
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
        }
    }

    private struct UsagePresentation {
        let leading: [UsageRowPresentation]
        let breakdown: [UsageRowPresentation]
        let models: [UsageRowPresentation]
        let remainingModelCount: Int

        var rows: [UsageRowPresentation] { leading + breakdown + models }
    }

    // MARK: - Properties

    let sessionID: SessionID
    private let folderPath: String

    /// The shell drawer's root pid. It lives on the terminal container rather than in any
    /// singleton, so it is injected rather than reached for across the window.
    var shellRootProvider: (() -> pid_t?)?

    /// Opening a port hands the URL back to the pane, which has a browser tab to put it in.
    var onOpenURL: ((URL) -> Void)?

    /// Restart Chat Now: the window owns the coordinator that stops and resumes a chat, so the
    /// panel asks rather than reaching across the split for it.
    var onRestartChat: (() -> Void)?

    /// Deterministic render seam for Session Settings. Production builds it from the store.
    var settingsSource: (() -> SessionSettingsPresentation?)?

    /// Test seams at the user-decision boundary, the Sharing pane's pattern. Production leaves
    /// both nil: the alert goes through `ConfirmationAlert` and the signal through
    /// `SessionProcessTerminator`.
    var confirmStop: ((ConfirmationRequest) -> Bool)?
    var onStopProcess: ((pid_t, ProcessStartTime) -> Void)?

    private let reader = SessionInfoReader()
    private let pollTimer = MainRunLoopTimer()
    private let appEvents = AppEventObservations()

    /// What the rows currently on screen are drawn from. A reading with the same shape updates
    /// them in place; a different one rebuilds.
    private var renderedShape: String?
    private var processRows: [pid_t: SessionInfoRowView] = [:]
    private var lastSnapshot: SessionInfoSnapshot?
    private var lastIsRunning = false
    private var usageSnapshot: SessionUsageSnapshot?
    /// The session's mail, as last read off the main actor. Nil until the first read answers.
    private var mailPresentation: SessionMailPresentation?
    /// What the chat runs with, as last read. Nil for a runtime with nothing to show.
    private var settingsPresentation: SessionSettingsPresentation?
    /// The context meter under the auto-compact row, written in place as the context moves.
    private weak var contextMeter: ContextMeterView?
    /// The menu a Session Settings row opened, kept alive while it is on screen.
    private var settingsMenu: AnyObject?
    /// The rows of the section card being built. While it is open every row goes into it, in the
    /// card's placement; closing it adds one `SettingsCard` to the list.
    private var openCard: [NSView]?
    /// The value columns of the Usage and Processes cards, shared by every row in each and
    /// rewritten in place when a reading outgrows them.
    private var usageColumns: [CGFloat]?
    private var processColumns: [CGFloat]?
    private var usageColumnHeader: PanelListView.ColumnHeader?
    private var processColumnHeader: PanelListView.ColumnHeader?
    private var usageHeading: PanelListView.SectionHeading?
    private var usageRows: [UsageRowID: SessionInfoRowView] = [:]
    private weak var remainingModelsNote: NSTextField?
    private weak var usageIndexNote: NSTextField?

    /// The processes whose rows are unfolded. Kept here rather than only on the rows because a
    /// rebuild replaces the rows: a person reading a launch command while a sibling process
    /// exits must not have it fold under them.
    private var expandedProcessIDs: Set<pid_t> = []

    private lazy var directoryLabel: NSTextField = {
        let label = NSTextField(labelWithString: "")
        label.applyFont(.compactCode)
        label.textColor = Design.Text.label
        label.lineBreakMode = .byTruncatingMiddle
        // A session path is unbounded input inside an edge pane. `fittingSize` resolves at
        // `.fittingSizeCompression`, so the ordinary label resistance still lends the split
        // item the whole path width. AppKit then grows the *window* when the pane is revealed,
        // moving the trailing toggle away from the pointer that revealed it. The line already
        // truncates in the middle; put that promise below the fitting-size pass as well.
        label.setContentCompressionResistancePriority(
            Design.Priority.belowFittingSize,
            for: .horizontal
        )
        return label
    }()
    /// The branch under the path, in the detail face: a qualifier of the line above it, not a
    /// heading of its own — caption's semibold made the branch louder than the path.
    private lazy var metaLabel: NSTextField = {
        let label = NSTextField(labelWithString: "")
        label.applyFont(.detail())
        label.textColor = Design.Text.tertiary
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(
            Design.Priority.belowFittingSize,
            for: .horizontal
        )
        return label
    }()

    /// The two things to do with the directory, as quiet icon buttons trailing the path on its
    /// own line. Two titled, bordered buttons on a row of their own were the loudest thing in a
    /// panel whose content is a receipt and a process list, and cost a row that the receipt
    /// below could use.
    private lazy var revealButton: ThemedIconButton = {
        let title = L10n.string("Show this folder in Finder")
        let button = ThemedIconButton(
            symbolName: SessionInfoSymbols.reveal,
            accessibility: title,
            target: .inline,
            inkSource: .chrome
        )
        button.toolTip = title
        button.onPress = { [weak self] in self?.revealInFinder() }
        return button
    }()
    private lazy var copyButton: ThemedIconButton = {
        let title = L10n.string("Copy the folder path")
        let button = ThemedIconButton(
            symbolName: SessionInfoSymbols.copy,
            accessibility: title,
            target: .inline,
            inkSource: .chrome
        )
        button.toolTip = title
        button.onPress = { [weak self] in self?.copyDirectory() }
        return button
    }()
    private let list = PanelListView(rowSpacing: Design.Spacing.hairline)

    /// The list hangs from the branch line when there is one and from the path when there is
    /// not: a folder outside git has no second line, and an empty label still holds its height.
    private var listBelowMeta: NSLayoutConstraint?
    private var listBelowPath: NSLayoutConstraint?

    // MARK: - Initialization

    init(sessionID: SessionID, folderPath: String) {
        self.sessionID = sessionID
        self.folderPath = folderPath
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Lifecycle

    override func loadView() {
        let root = WindowAwareView()
        root.onWindowChange = { [weak self] window in
            window == nil ? self?.stopPolling() : self?.startPolling()
        }
        root.wantsLayer = true
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupHeader()
        setupBody()
        setupConstraints()
        appEvents.observe(SessionUsageDidChange.self) { [weak self] event in
            guard let self, event.sessionID == self.sessionID else { return }
            self.applyUsage(self.currentUsageSnapshot)
        }
        SessionUsageService.shared.refresh(sessionID)
        applyUsage(currentUsageSnapshot)
        // Only this chat's own record: the store announces every title an agent rewrites, and
        // none of those can move a launch value.
        appEvents.observe(ProjectsDidChange.self) { [weak self] change in
            guard let self else { return }
            switch change.sidebarImpact {
            case .sessionRow(let id) where id == self.sessionID:
                self.refreshSettings()
            case .sessionStructure(_, let id) where id == self.sessionID:
                self.refreshSettings()
            case .structure:
                self.refreshSettings()
            default:
                break
            }
        }
        refresh()
    }

    // MARK: - Setup

    private func setupHeader() {
        [directoryLabel, metaLabel, revealButton, copyButton].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview($0)
        }
    }

    private func setupBody() {
        view.addSubview(list)
    }

    private func setupConstraints() {
        let inset = Design.Spacing.inset

        NSLayoutConstraint.activate([
            // The toolbar insets the safe area; pinning to the view's own top slides the header
            // underneath it. The buttons' frames carry invisible padding, so the top and
            // trailing margins are measured to their glyphs (`OpticalInsetProviding`), which
            // keeps the copy glyph on the pane's trailing ink column and the path's line where
            // the section headings under it start.
            directoryLabel.topAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.topAnchor,
                constant: Design.Spacing.medium
            ),
            directoryLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: inset),
            directoryLabel.trailingAnchor.constraint(
                equalTo: revealButton.leadingAnchor,
                constant: -(Design.Spacing.small - revealButton.opticalHorizontalInset)
            ),

            revealButton.centerYAnchor.constraint(equalTo: directoryLabel.centerYAnchor),
            copyButton.centerYAnchor.constraint(equalTo: directoryLabel.centerYAnchor),
            copyButton.leadingAnchor.constraint(
                equalTo: revealButton.trailingAnchor,
                constant: Design.Spacing.tight - revealButton.opticalHorizontalInset
                    - copyButton.opticalHorizontalInset
            ),
            copyButton.trailingAnchor.constraint(
                equalTo: view.trailingAnchor,
                constant: -(inset - copyButton.opticalHorizontalInset)
            ),

            metaLabel.topAnchor.constraint(equalTo: directoryLabel.bottomAnchor, constant: Design.Spacing.hairline),
            metaLabel.leadingAnchor.constraint(equalTo: directoryLabel.leadingAnchor),
            metaLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -inset),

            list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        let belowMeta = list.topAnchor.constraint(
            equalTo: metaLabel.bottomAnchor,
            constant: Design.Spacing.small
        )
        let belowPath = list.topAnchor.constraint(
            equalTo: directoryLabel.bottomAnchor,
            constant: Design.Spacing.small
        )
        listBelowMeta = belowMeta
        listBelowPath = belowPath
        belowMeta.isActive = true
    }

    // MARK: - Public Methods

    /// Test seam at the reading boundary: when set, `refresh()` asks this for its snapshot
    /// instead of resolving live roots and walking the machine — so the poll re-applies the
    /// fixture rather than racing it with real processes. Production leaves it nil.
    var readSource: ((@escaping @MainActor (SessionInfoSnapshot) -> Void) -> Void)?

    /// Deterministic render seam. Production reads the shared off-main projection.
    var usageSource: (() -> SessionUsageSnapshot?)? {
        didSet {
            if isViewLoaded { applyUsage(currentUsageSnapshot) }
        }
    }

    /// The grant and contact forms for this session's mailbox.
    private lazy var mailAccess = SessionMailAccessForm(
        sessionID: sessionID,
        window: { [weak self] in self?.view.window },
        changed: { [weak self] in self?.refreshMail() }
    )

    /// Deterministic render seam for the Mail section. Production reads `MacMailbox` off-main on
    /// each poll.
    var mailSource: (() -> SessionMailPresentation?)?

    /// Re-reads now, whatever the poll was going to do. Called when the tab is shown and when the
    /// session stops working, which is when an agent has most likely just started or killed
    /// something — and when Session Settings' Restart Chat Now may have become available.
    func refresh() {
        guard isViewLoaded else { return }
        refreshSettings()
        poll()
    }

    /// One tick of the process poll. Settings files are not re-read here: they raise no event,
    /// and a stat of every layer every tick would buy nothing the tab's reappearance does not.
    private func poll() {
        guard isViewLoaded else { return }

        updateHeader()
        refreshMail()

        if let readSource {
            readSource { [weak self] snapshot in
                self?.apply(snapshot, isRunning: !snapshot.processes.isEmpty)
            }
            return
        }

        let agentRoot = agentRootPid
        let shellRoot = shellRootProvider?()

        reader.read(agentRoot: agentRoot, shellRoot: shellRoot) { [weak self] snapshot in
            // Whether the session is running is answered by what was *found*, not by whether a
            // root pid existed to look under. A pid can outlive its process — and a session
            // holding a stale one would otherwise draw "Processes 0" over empty sections, which
            // reads as "nothing is running here" while claiming to have looked properly.
            self?.apply(snapshot, isRunning: !snapshot.processes.isEmpty)
        }
    }

    /// The mailbox read is two bounded queries on the mailbox actor; the panel applies the
    /// value it returns and rebuilds only when a row appeared, left or changed state.
    private func refreshMail() {
        if let mailSource {
            applyMail(mailSource())
            return
        }
        let sessionID = sessionID
        let title: @MainActor (SessionID) -> String? = { ProjectStore.shared.session(withID: $0)?.displayTitle }
        let location = RemoteSessionMailboxes.shared.location(for: sessionID)
        Task { @MainActor [weak self] in
            let presentation: SessionMailPresentation?
            switch location {
            case .host:
                // Kept on the session's host; read over owner SSH, stale with its age when away.
                presentation = await RemoteSessionMailboxes.shared.read(sessionID, sessionTitle: title)
            case .thisMac, .thisMacForHost:
                let snapshot = try? await MacMailbox.shared.snapshot(for: sessionID, limit: MacMailDefaults.snapshotRows)
                var local = snapshot.map { SessionMailPresentation($0, sessionTitle: title) }
                if case .thisMacForHost(let host) = location {
                    local = (local ?? SessionMailPresentation(received: [], sent: [])).located(L10n.format(
                        "Kept on this Mac: %@ has no controller set up on the Remote automations page.", host
                    ))
                }
                presentation = local
            }
            let grants = (try? await MailAccessService.shared.grants(
                for: sessionID, name: title(sessionID) ?? ""
            )) ?? []
            self?.applyMail((presentation ?? SessionMailPresentation(received: [], sent: [])).granting(grants))
        }
    }

    func applyMail(_ presentation: SessionMailPresentation?) {
        guard presentation != mailPresentation else { return }
        mailPresentation = presentation
        guard let lastSnapshot else { return }
        apply(lastSnapshot, isRunning: lastIsRunning)
    }

    // MARK: - Polling

    private func startPolling() {
        guard !pollTimer.isInstalled else { return }

        // A fresh rate measurement: the gap while the tab was hidden is not a sample.
        reader.reset()
        refresh()

        let timer = Timer(timeInterval: SessionInfoDefaults.refreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.poll()
            }
        }
        // `.common`, or the panel stops updating for as long as a menu is open or a scroll is
        // in progress — which is exactly when someone is reading it.
        RunLoop.main.add(timer, forMode: .common)
        pollTimer.install(timer)
    }

    private func stopPolling() {
        pollTimer.invalidate()
    }

    // MARK: - Rendering

    /// The path with the home directory folded to `~`: the forty characters every path on this
    /// machine starts with are not what anyone reads it for. The tooltip and the Copy button
    /// keep the real thing.
    private func updateHeader() {
        let directory = currentDirectory
        directoryLabel.stringValue = (directory.path as NSString).abbreviatingWithTildeInPath
        directoryLabel.toolTip = directory.path

        let description = gitDescription(for: directory)
        metaLabel.stringValue = description
        metaLabel.isHidden = description.isEmpty
        if description.isEmpty {
            listBelowMeta?.isActive = false
            listBelowPath?.isActive = true
        } else {
            listBelowPath?.isActive = false
            listBelowMeta?.isActive = true
        }
    }

    /// Installs a known reading. Kept internal for behavior/render tests — live refreshes use
    /// the exact same path after the reader walks the real machine.
    func apply(_ snapshot: SessionInfoSnapshot, isRunning: Bool) {
        lastSnapshot = snapshot
        lastIsRunning = isRunning
        let shape = self.shape(of: snapshot, isRunning: isRunning)

        guard shape != renderedShape else {
            updateValues(snapshot)
            return
        }

        renderedShape = shape
        rebuild(snapshot, isRunning: isRunning)
    }

    func applyUsage(_ snapshot: SessionUsageSnapshot?) {
        guard snapshot != usageSnapshot else { return }
        usageSnapshot = snapshot
        guard let lastSnapshot else { return }

        let shape = self.shape(of: lastSnapshot, isRunning: lastIsRunning)
        guard shape != renderedShape else {
            updateUsageValues(snapshot)
            return
        }

        renderedShape = shape
        rebuild(lastSnapshot, isRunning: lastIsRunning)
    }

    /// Re-reads what the chat runs with: on load, when its own record changes, when the tab is
    /// shown, when a turn ends and when its transcript grows — never on the process poll.
    private func refreshSettings() {
        guard isViewLoaded else { return }
        if let settingsSource {
            applySettings(settingsSource())
            return
        }
        guard let session = ProjectStore.shared.session(withID: sessionID) else {
            applySettings(nil)
            return
        }
        applySettings(SessionSettingsPresentation.make(
            for: session,
            in: ProjectStore.shared.executionProject(forSessionID: sessionID),
            onContextChange: { [weak self] in self?.refreshSettings() }
        ))
    }

    /// Installs a reading. A changed context alone is written into the meter on screen, so a
    /// growing conversation does not cost the panel its hover and scroll position every turn.
    func applySettings(_ presentation: SessionSettingsPresentation?) {
        guard presentation != settingsPresentation else { return }
        let reshaped = presentation?.shape != settingsPresentation?.shape
        settingsPresentation = presentation
        guard reshaped else {
            updateContextMeter(presentation?.context)
            return
        }
        guard let lastSnapshot else { return }
        apply(lastSnapshot, isRunning: lastIsRunning)
    }

    /// Everything about a reading except the facts that move. Two readings with the same shape
    /// describe the same rows. Depth is part of a row's identity — its indent is a constraint,
    /// set at construction — while state, readings and tooltips deliberately are not: a process
    /// stopping must not cost the pointer its hover or the panel its scroll position.
    private func shape(of snapshot: SessionInfoSnapshot, isRunning: Bool) -> String {
        var parts = [
            "running:\(isRunning)",
            "s/\(settingsPresentation?.shape ?? "")",
            usageShape(of: usageSnapshot),
            "m/\(mailPresentation?.shape ?? "")"
        ]

        for group in snapshot.processGroups {
            let pids = group.processes.map { "\($0.pid):\($0.depth):\($0.command)" }.joined(separator: ",")
            parts.append("p/\(group.origin.rawValue)/\(pids)")
        }

        for group in snapshot.portGroups {
            let ports = group.ports.map { "\($0.port):\($0.address):\($0.pid)" }.joined(separator: ",")
            parts.append("n/\(group.origin.rawValue)/\(ports)")
        }

        return parts.joined(separator: "|")
    }

    /// Row identity only. Counts, tokens, costs, provenance and freshness are values written
    /// into those rows; treating them as shape is what rebuilt the scroll document on every
    /// usage event.
    private func usageShape(of snapshot: SessionUsageSnapshot?) -> String {
        guard let snapshot else { return "u/indexing" }
        guard !snapshot.total.isEmpty else { return "u/empty" }

        var rows = ["u/full", "total"]
        if Self.hasDelegatedWork(snapshot) {
            rows.append(contentsOf: ["main", "subagents"])
        }
        rows.append(contentsOf: ["input", "cache", "output", "cost"])
        if snapshot.total.unindexedTokens > 0 { rows.append("pending") }
        if Self.listsModels(snapshot) {
            rows.append(contentsOf: snapshot.total.models.map { "model:\($0.name)" })
            rows.append("remaining:\(snapshot.total.remainingModelCount > 0)")
        }
        return rows.joined(separator: "/")
    }

    /// Whether the receipt has anything to split: without delegated work the main agent *is*
    /// the total, and a row restating the same numbers under a different name reads as two
    /// facts where there is one.
    private static func hasDelegatedWork(_ snapshot: SessionUsageSnapshot) -> Bool {
        !snapshot.children.isEmpty || !snapshot.subagents.isEmpty
    }

    /// A single model repeats the total's numbers as well, so it is named on the Total row
    /// instead; the Models section exists for a session that used more than one.
    private static func listsModels(_ snapshot: SessionUsageSnapshot) -> Bool {
        snapshot.total.models.count > 1 || snapshot.total.remainingModelCount > 0
    }

    private func updateValues(_ snapshot: SessionInfoSnapshot) {
        // A reading wider than the template widens the whole table at once, in place.
        let columns = Self.processColumnWidths(snapshot.processes)
        if columns != processColumns {
            processColumns = columns
            processColumnHeader?.setColumnWidths(columns)
            processRows.values.forEach { $0.setValueColumns(columns) }
        }
        for process in snapshot.processes {
            processRows[process.pid]?.update(reading(for: process))
        }
    }

    /// One poll's moving facts for one process: the readings, the state the dot must not
    /// overstate, and the tooltip's fact lines.
    private func reading(for process: SessionProcess) -> SessionInfoRowView.Reading {
        var facts: [String] = []
        if process.state == .stopped {
            facts.append(L10n.string("Stopped"))
        }
        if let started = process.startDate {
            facts.append(L10n.format(
                "Started %@",
                Self.startFormatter.localizedString(for: started, relativeTo: Date())
            ))
        }
        if let directory = process.workingDirectory {
            facts.append(L10n.format(
                "Working directory: %@",
                PathAbbreviation.abbreviatingHome(in: directory)
            ))
        }
        if let path = process.executablePath {
            facts.append(L10n.format("Program: %@", PathAbbreviation.abbreviatingHome(in: path)))
        }

        let readings = [process.formattedCPU, process.formattedMemory]
        let spoken = process.state == .stopped
            ? [L10n.string("Stopped")] + readings
            : readings

        // A stopped process holds its memory and its ports while running nothing — the one
        // state the filled "alive" dot must not claim. Hollow, in the warning role: paused is a
        // fact worth noticing, not a failure.
        return SessionInfoRowView.Reading(
            valueSegments: readings,
            dotSymbolName: process.state == .stopped ? "circle" : SessionInfoSymbols.process,
            dotColor: process.state == .stopped ? Design.Status.warning : Design.Status.positive,
            factLines: facts,
            accessibilityValue: spoken.joined(separator: " · ")
        )
    }

    /// Relative, because "8 min ago" answers "did the agent just start this or is it left
    /// over" without the reader doing arithmetic against a clock.
    private static let startFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    private func rebuild(_ snapshot: SessionInfoSnapshot, isRunning: Bool) {
        list.clear()
        processRows.removeAll()
        usageRows.removeAll()
        remainingModelsNote = nil
        usageIndexNote = nil
        usageHeading = nil
        usageColumnHeader = nil
        processColumnHeader = nil
        usageColumns = nil
        processColumns = nil
        openCard = nil
        // A pid that left the tree is forgotten with it, so the set stays as small as the list.
        expandedProcessIDs.formIntersection(snapshot.processes.map(\.pid))

        // First: what the chat runs with is the question the panel is most often opened for, and
        // the receipt below is what that configuration cost.
        addSessionSettings(settingsPresentation)
        addUsage(usageSnapshot)
        // Last, whatever else the panel shows: mail outlives the process that will read it.
        defer { addMail(mailPresentation) }

        guard isRunning else {
            list.addNote(L10n.string("This session isn’t running."))
            return
        }

        list.addSection(L10n.string("Processes"))
        processColumns = Self.processColumnWidths(snapshot.processes)
        openCardSection()
        let processHeader = PanelListView.ColumnHeader(
            titles: Self.processColumnTitles,
            columnWidths: processColumns ?? [],
            trailingInset: Design.Spacing.inset
        )
        processColumnHeader = processHeader
        place(processHeader)
        for (index, group) in snapshot.processGroups.enumerated() {
            if snapshot.namesProcessOrigins {
                add(originTitle: group.origin, breathes: index > 0)
            }
            group.processes.forEach(add(process:))
        }
        closeCard(divided: false)

        list.addSection(L10n.string("Ports"))
        openCardSection()
        if snapshot.ports.isEmpty {
            place(PanelListView.CardNote(L10n.string("Nothing listening."), continuesRowAbove: false))
        }
        for (index, group) in snapshot.portGroups.enumerated() {
            if snapshot.namesPortOrigins {
                add(originTitle: group.origin, breathes: index > 0)
            }
            group.ports.forEach(add(port:))
        }
        closeCard(divided: false)
    }

    // MARK: - Cards

    /// Where a row goes: into the open card, or straight into the list.
    private func place(_ view: NSView) {
        if openCard != nil {
            openCard?.append(view)
        } else {
            list.addRow(view)
        }
    }

    private var rowPlacement: SessionInfoRowView.Placement { openCard == nil ? .list : .card }

    /// The column a subheading or meter stands on: the card's ink column inside a card.
    private var rowInset: CGFloat { openCard == nil ? Design.Spacing.small : Design.Spacing.inset }

    private func openCardSection() {
        openCard = []
    }

    private func closeCard(divided: Bool) {
        guard let rows = openCard else { return }
        openCard = nil
        list.addCard(rows, divided: divided)
    }

    // MARK: - Session Settings

    /// A fixed form: at most one row per launch value, each with where it came from.
    private func addSessionSettings(_ presentation: SessionSettingsPresentation?) {
        contextMeter = nil
        guard let presentation else { return }

        list.addSection(L10n.string("Session Settings"))
        openCardSection()
        for row in presentation.rows {
            addSettingsRow(row)
            guard row.id == .autoCompact else { continue }

            if let context = presentation.context, context.spokenValue != nil {
                addContextMeter(context)
            }
            // A window chosen since this process started: say it is waiting, and offer the
            // restart only between turns.
            if presentation.isAutoCompactPending {
                place(PanelListView.CardNote(AutoCompactPresentation.nextStartNote))
                if presentation.canRestart, onRestartChat != nil {
                    addSettingsActionRow(
                        title: AutoCompactPresentation.restartTitle,
                        symbol: AutoCompactPresentation.restartSymbol
                    ) { [weak self] in self?.onRestartChat?() }
                }
            }
        }
        closeCard(divided: true)
    }

    /// A receipt row like the usage lines under it; an editable one raises on hover and opens
    /// the session menu's own choices from the row.
    private func addSettingsRow(_ row: SessionSettingsPresentation.Row) {
        weak var anchor: SessionInfoRowView?
        let view = SessionInfoRowView(
            symbolName: nil,
            symbolColor: Design.Text.secondary,
            primary: row.title,
            secondary: row.detail,
            valueSegments: [row.value],
            face: .receipt,
            placement: rowPlacement,
            opensMenu: row.isEditable,
            accessibilityLabel: row.accessibilityLabel,
            action: row.isEditable ? { [weak self] in
                guard let self, let anchor else { return }
                self.presentSettingsMenu(for: row.id, from: anchor)
            } : nil
        )
        anchor = view
        if row.isEditable { view.toolTip = L10n.string("Click to change") }
        place(view)
    }

    private func addSettingsActionRow(title: String, symbol: String, action: @escaping () -> Void) {
        place(SessionInfoRowView(
            symbolName: symbol,
            symbolColor: Design.Text.secondary,
            primary: title,
            secondary: "",
            valueSegments: [],
            face: .receipt,
            placement: rowPlacement,
            accessibilityLabel: title,
            action: action
        ))
    }

    /// The context against the window, under the auto-compact row and lined up with its text.
    private func addContextMeter(_ context: SessionSettingsPresentation.Context) {
        // Inside the card a receipt row keeps no glyph slot, so its text — and this gauge under
        // it — starts on the card's own column.
        let meter = ContextMeterView(
            leadingInset: rowInset,
            trailingInset: rowInset,
            accessibilityLabel: L10n.string("Context")
        )
        meter.setAccessibilityIdentifier(SessionSettingsDefaults.contextMeterIdentifier)
        place(meter)
        contextMeter = meter
        updateContextMeter(context)
    }

    private func updateContextMeter(_ context: SessionSettingsPresentation.Context?) {
        guard let contextMeter else { return }
        // The composer's own warning point, measured against where compaction fires rather than
        // against the window: that is the line this meter exists to show approaching.
        let nearlyFull = context.map { reading in
            guard let tokens = reading.tokens, let threshold = reading.threshold, threshold > 0
            else { return false }
            return Double(tokens) / Double(threshold) >= TurnStatusText.contextWarningFraction
        } ?? false
        contextMeter.apply(ContextMeterView.Reading(
            fraction: context?.fraction,
            mark: context?.thresholdMark,
            leadingText: context?.usedText ?? "",
            trailingText: context?.thresholdText ?? "",
            isNearlyFull: nearlyFull,
            spokenValue: context?.spokenValue
        ))
    }

    private func presentSettingsMenu(for id: SessionSettingsPresentation.RowID, from anchor: NSView) {
        guard let session = ProjectStore.shared.session(withID: sessionID) else { return }
        let project = ProjectStore.shared.executionProject(forSessionID: sessionID)
        let sessionID = sessionID
        let restart: (() -> Void)? = settingsPresentation?.canRestart == true && onRestartChat != nil
            ? { [weak self] in self?.onRestartChat?() }
            : nil

        let entries: [ThemedMenuEntry]
        switch id {
        case .autoCompact:
            guard let reading = AutoCompactPresentation.reading(for: session, in: project) else { return }
            entries = AutoCompactPresentation.rows(
                for: reading,
                note: AutoCompactPresentation.nextStartNote,
                onChoose: { [weak self] window in self?.setAutoCompactWindow(window, for: sessionID) },
                onOtherSize: { [weak self] in
                    switch AutoCompactPresentation.askForWindow(reading: reading, chatTitle: nil) {
                    case .cancelled: break
                    case .follow: self?.setAutoCompactWindow(nil, for: sessionID)
                    case .window(let window): self?.setAutoCompactWindow(window, for: sessionID)
                    }
                },
                onRestart: restart
            )
        case .permissionMode:
            let account = AgentAccountDiscovery.account(for: session.kind, handle: session.accountHandle)
            entries = PermissionModePresentation.rows(
                for: session.kind,
                selected: session.permissionMode,
                inherited: ResolvedPermissionMode.inherited(
                    for: session.kind,
                    account: account,
                    projectDirectory: project.map { session.workingDirectory(in: $0) },
                    observed: AgentRuntime.shared.isRunning(sessionID: sessionID)
                        ? project.flatMap { ObservedPermissionMode.known(for: session, in: $0) }
                        : nil
                ),
                timing: .whenTheChatRestarts,
                onChoose: { [weak self] mode in self?.setPermissionMode(mode, for: sessionID) }
            )
        case .model, .effort, .promptCache, .speed, .account:
            return
        }

        settingsMenu = ThemedMenuPresenter.present(
            ThemedMenuPresentation(entries: entries, minimumWidth: anchor.bounds.width),
            from: anchor,
            selectedEntryIndex: nil,
            onChoose: { _, item in item.onChoose?() },
            onDismiss: { [weak self] in self?.settingsMenu = nil }
        )
    }

    private func setAutoCompactWindow(_ window: ClaudeAutoCompactWindow?, for sessionID: SessionID) {
        guard ProjectStore.shared.setAutoCompactWindow(window, for: sessionID).succeeded else {
            presentSaveFailure()
            return
        }
    }

    private func setPermissionMode(_ mode: AgentPermissionMode?, for sessionID: SessionID) {
        guard ProjectStore.shared.setPermissionMode(mode, for: sessionID).succeeded else {
            presentSaveFailure()
            return
        }
    }

    private func presentSaveFailure() {
        let alert = ThemedAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.string("The project data could not be saved.")
        alert.runModal()
    }

    /// A fixed form over a bounded read: at most `snapshotRows` received and sent rows.
    private func addMail(_ presentation: SessionMailPresentation?) {
        list.addSection(L10n.string("Mail"))
        openCardSection()
        defer {
            if let presentation, !presentation.grants.isEmpty {
                addUsageSubheading(L10n.string("Who can write"))
                presentation.grants.forEach(addMailGrantRow)
            }
            addMailActionRow(
                title: L10n.string("Grant access…"),
                symbol: SessionInfoSymbols.mailGrant,
                action: { [weak self] in self?.mailAccess.presentGrant() }
            )
            addMailActionRow(
                title: L10n.string("Add contact…"),
                symbol: SessionInfoSymbols.mailContact,
                action: { [weak self] in self?.mailAccess.presentContact() }
            )
            closeCard(divided: true)
            if let note = presentation?.note { _ = list.addFootnote(note) }
        }
        guard let presentation, !presentation.isEmpty else {
            place(PanelListView.CardNote(L10n.string("No mail."), continuesRowAbove: false))
            return
        }
        if !presentation.received.isEmpty {
            addUsageSubheading(L10n.string("Waiting to be read"))
            presentation.received.forEach(addMailRow)
        }
        if !presentation.sent.isEmpty {
            addUsageSubheading(L10n.string("Sent"))
            presentation.sent.forEach(addMailRow)
        }
    }

    private func addMailGrantRow(_ grant: SessionMailPresentation.Grant) {
        let mode = SessionMailPresentation.words(for: grant.mode)
        let view = SessionInfoRowView(
            symbolName: SessionInfoSymbols.mailGrant,
            symbolColor: Design.Text.secondary,
            primary: grant.sender,
            secondary: "",
            valueSegments: [mode],
            face: .receipt,
            placement: rowPlacement,
            accessibilityLabel: [grant.sender, mode].joined(separator: ", "),
            action: { [weak self] in self?.mailAccess.presentRevoke(sender: grant.sender) }
        )
        view.toolTip = L10n.string("Revoke this access")
        place(view)
    }

    private func addMailActionRow(title: String, symbol: String, action: @escaping () -> Void) {
        place(SessionInfoRowView(
            symbolName: symbol,
            symbolColor: Design.Text.secondary,
            primary: title,
            secondary: "",
            valueSegments: [],
            face: .receipt,
            placement: rowPlacement,
            accessibilityLabel: title,
            action: action
        ))
    }

    private func addMailRow(_ row: SessionMailPresentation.Row) {
        var values = [row.state]
        if row.isUrgent { values.insert(L10n.string("Urgent"), at: 0) }
        let secondary = L10n.format("on %@", row.host)
        let view = SessionInfoRowView(
            symbolName: row.direction == .received ? SessionInfoSymbols.mailReceived : SessionInfoSymbols.mailSent,
            symbolColor: row.isProblem ? Design.Status.negative : Design.Text.secondary,
            primary: row.party,
            secondary: secondary,
            valueSegments: values,
            face: .receipt,
            placement: rowPlacement,
            accessibilityLabel: ([row.party, secondary] + values).joined(separator: ", ")
        )
        place(view)
    }

    private var currentUsageSnapshot: SessionUsageSnapshot? {
        usageSource?() ?? SessionUsageService.shared.snapshot(for: sessionID)
    }

    /// A fixed form over an unbounded ledger: the projector has already aggregated the full
    /// session and capped model rows before this method constructs any views.
    private func addUsage(_ snapshot: SessionUsageSnapshot?) {
        usageHeading = list.addSection(L10n.string("Usage"), aside: snapshot.map(usageFreshnessText) ?? "")
        guard let snapshot else {
            list.addNote(L10n.string("Session usage is being indexed."))
            return
        }

        let total = snapshot.total
        guard !total.isEmpty else {
            list.addNote(L10n.string("No usage recorded yet"))
            usageIndexNote = list.addFootnote(usageIndexText(snapshot))
            return
        }

        let presentation = usagePresentation(for: snapshot)
        usageColumns = Self.usageColumnWidths(presentation)
        openCardSection()
        let usageHeader = PanelListView.ColumnHeader(
            titles: Self.usageColumnTitles,
            columnWidths: usageColumns ?? [],
            trailingInset: Design.Spacing.inset
        )
        usageColumnHeader = usageHeader
        place(usageHeader)
        presentation.leading.forEach { addUsageRow($0) }

        addUsageSubheading(L10n.string("Token breakdown"))
        presentation.breakdown.forEach { addUsageRow($0, indentLevel: 1) }

        if !presentation.models.isEmpty {
            addUsageSubheading(L10n.string("Models"))
            presentation.models.forEach { addUsageRow($0, indentLevel: 1) }
            // Under the models it is about, inside their card.
            if presentation.remainingModelCount > 0 {
                let note = PanelListView.CardNote(L10n.format(
                    "%lld more models are included in the total.",
                    Int64(presentation.remainingModelCount)
                ))
                remainingModelsNote = note.label
                place(note)
            }
        }
        closeCard(divided: false)
        usageIndexNote = list.addFootnote(usageIndexText(snapshot))
    }

    /// The receipt says each thing once. A session without delegated work has one reading, so
    /// Main agent and Subagents rows appear only when there is a split to show; a session on
    /// one model names it beside the total instead of repeating the total under "Models".
    private func usagePresentation(for snapshot: SessionUsageSnapshot) -> UsagePresentation {
        let total = snapshot.total
        let listsModels = Self.listsModels(snapshot)

        var totalSecondary = SessionUsageFormat.responseCount(total.records)
        if !listsModels, let model = total.models.first {
            totalSecondary += SessionInfoLayout.detailSeparator + ModelName.display(for: model.name)
        }

        var leading = [
            usageRow(.total, L10n.string("Total"), totalSecondary, reading: total)
        ]
        if Self.hasDelegatedWork(snapshot) {
            leading.append(usageRow(
                .mainAgent,
                L10n.string("Main agent"),
                SessionUsageFormat.responseCount(snapshot.main.records),
                reading: snapshot.main
            ))
            leading.append(usageRow(
                .subagents,
                L10n.string("Subagents"),
                SessionUsageFormat.responseCount(snapshot.subagents.records),
                reading: snapshot.subagents
            ))
        }

        var breakdown = [
            tokenRow(.input, L10n.string("Input"), L10n.string("Uncached input"), tokens: total.tokens.uncachedInput),
            tokenRow(
                .cache,
                L10n.string("Cache"),
                L10n.format(
                    "%@ read · %@ written",
                    UsageFormat.tokens(total.tokens.cachedInput),
                    UsageFormat.tokens(total.tokens.cacheWrite)
                ),
                tokens: total.tokens.cachedInput + total.tokens.cacheWrite
            ),
            tokenRow(
                .output,
                L10n.string("Output"),
                total.tokens.reasoning > 0
                    ? L10n.format("%@ reasoning", UsageFormat.tokens(total.tokens.reasoning))
                    : "",
                tokens: total.tokens.output
            ),
            UsageRowPresentation(
                id: .cost,
                primary: L10n.string("Cost"),
                secondary: SessionUsageFormat.costProvenance(total),
                values: ["", SessionUsageFormat.costAmount(total)],
                spoken: [SessionUsageFormat.costAmount(total)]
            )
        ]
        if total.unindexedTokens > 0 {
            breakdown.append(tokenRow(
                .pending,
                L10n.string("Awaiting index"),
                L10n.string("Live child total; category and cost not available yet"),
                tokens: total.unindexedTokens
            ))
        }

        let models = listsModels ? total.models.map { model in
            usageRow(
                .model(model.name),
                ModelName.display(for: model.name),
                SessionUsageFormat.responseCount(model.records),
                reading: SessionUsageSnapshot.Reading(tokens: model.tokens, cost: model.cost, records: model.records)
            )
        } : []
        return UsagePresentation(
            leading: leading,
            breakdown: breakdown,
            models: models,
            remainingModelCount: listsModels ? total.remainingModelCount : 0
        )
    }

    /// A reading with both columns: its tokens, and its cost when anything priced it.
    private func usageRow(
        _ id: UsageRowID,
        _ primary: String,
        _ secondary: String,
        reading: SessionUsageSnapshot.Reading
    ) -> UsageRowPresentation {
        let cost = SessionUsageFormat.compactCost(reading)
        return UsageRowPresentation(
            id: id,
            primary: primary,
            secondary: secondary,
            values: [UsageFormat.tokens(max(0, reading.processedTokens)), cost ?? ""],
            spoken: [SessionUsageFormat.tokenCount(reading.processedTokens), cost ?? ""]
        )
    }

    /// A line of the token breakdown, which has nothing to say under Cost.
    private func tokenRow(_ id: UsageRowID, _ primary: String, _ secondary: String, tokens: Int64) -> UsageRowPresentation {
        UsageRowPresentation(
            id: id,
            primary: primary,
            secondary: secondary,
            values: [UsageFormat.tokens(max(0, tokens)), ""],
            spoken: [SessionUsageFormat.tokenCount(tokens)]
        )
    }

    private static var usageColumnTitles: [String] { [L10n.string("Tokens"), L10n.string("Cost")] }

    private static func usageColumnWidths(_ presentation: UsagePresentation) -> [CGFloat] {
        CompoundValueLabel.columnWidths(
            titles: usageColumnTitles,
            rows: presentation.rows.map(\.values),
            face: .numericBody
        )
    }

    private static var processColumnTitles: [String] { [L10n.string("CPU"), L10n.string("Memory")] }

    /// Measured against a widest-plausible reading as well as the real ones, so the columns hold
    /// still while CPU and memory move on every poll.
    private static func processColumnWidths(_ processes: [SessionProcess]) -> [CGFloat] {
        CompoundValueLabel.columnWidths(
            titles: processColumnTitles,
            rows: [SessionInfoLayout.processReadingTemplate]
                + processes.map { [$0.formattedCPU, $0.formattedMemory] },
            face: .numericBody
        )
    }

    /// A receipt row: no glyph — a different little symbol beside every line of a receipt was
    /// decoration the eye had to step over — but the glyph's slot kept, so the receipt's text
    /// stands on the same column as the process names under it.
    private func addUsageRow(_ presentation: UsageRowPresentation, indentLevel: Int = 0) {
        let row = SessionInfoRowView(
            symbolName: nil,
            symbolColor: Design.Text.secondary,
            primary: presentation.primary,
            secondary: presentation.secondary,
            valueSegments: presentation.values,
            face: .receipt,
            placement: rowPlacement,
            columnWidths: usageColumns,
            indentLevel: indentLevel,
            accessibilityLabel: presentation.accessibilityLabel
        )
        usageRows[presentation.id] = row
        place(row)
    }

    private func updateUsageValues(_ snapshot: SessionUsageSnapshot?) {
        guard let snapshot else { return }
        usageIndexNote?.stringValue = usageIndexText(snapshot)
        usageHeading?.setAside(usageFreshnessText(snapshot))
        guard !snapshot.total.isEmpty else { return }

        let presentation = usagePresentation(for: snapshot)
        let columns = Self.usageColumnWidths(presentation)
        if columns != usageColumns {
            usageColumns = columns
            usageColumnHeader?.setColumnWidths(columns)
            usageRows.values.forEach { $0.setValueColumns(columns) }
        }
        for value in presentation.rows {
            guard let row = usageRows[value.id] else {
                assertionFailure("Usage shape matched without row \(value.id)")
                continue
            }
            row.updateSummary(
                secondary: value.secondary,
                valueSegments: value.values,
                accessibilityLabel: value.accessibilityLabel
            )
        }
        if presentation.remainingModelCount > 0 {
            remainingModelsNote?.stringValue = L10n.format(
                "%lld more models are included in the total.",
                Int64(presentation.remainingModelCount)
            )
        }
    }

    private func addUsageSubheading(_ text: String) {
        place(PanelListView.Subheading(text, leadingInset: rowInset))
    }

    /// How fresh the receipt is, on the heading's own line: the one fact about the whole section
    /// that changes while it is read.
    private func usageFreshnessText(_ snapshot: SessionUsageSnapshot) -> String {
        snapshot.builtAt.map { L10n.format("Updated %@", UsageFormat.age(of: $0)) } ?? ""
    }

    /// Where the receipt came from, under its card.
    private func usageIndexText(_ snapshot: SessionUsageSnapshot) -> String {
        var parts: [String] = []
        switch snapshot.indexedRange {
        case .lifetime:
            parts.append(L10n.string("Lifetime transcript index"))
        case .lastNinetyDays:
            parts.append(L10n.string("Last 90 days; rebuilding lifetime index"))
        case .unavailable:
            parts.append(L10n.string("Transcript index unavailable"))
        }
        if let version = snapshot.pricingCatalogVersion {
            parts.append(L10n.format("Price catalog %@", version))
        }
        if let coverage = snapshot.coverage, coverage.state != .complete {
            parts.append(coverage.detail ?? L10n.string("Partial"))
        }
        guard let scope = parts.first else { return "" }
        let provenance = parts.dropFirst().joined(separator: " · ")
        return [scope, provenance].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private func add(process: SessionProcess) {
        // The positive status role, not the accent: a running process is a *state*, and the
        // accent already means "this session wants you" in the sidebar it sits beside. A column
        // of accent dots said that about four processes doing nothing but running.
        let row = SessionInfoRowView(
            symbolName: SessionInfoSymbols.process,
            symbolColor: Design.Status.positive,
            primary: process.command,
            secondary: "\(process.pid)",
            valueSegments: [process.formattedCPU, process.formattedMemory],
            placement: rowPlacement,
            columnWidths: processColumns,
            indentLevel: process.depth,
            commandLine: commandLine(for: process),
            isExpandable: true,
            accessibilityLabel: L10n.format("%@ · process %lld", process.command, Int64(process.pid))
        )
        row.update(reading(for: process))
        row.setAccessibilityIdentifier(SessionInfoDefaults.processRowIdentifier(process.pid))

        // The fold outlives the row: restored here after a rebuild, recorded when the user
        // changes it.
        let pid = process.pid
        row.setExpanded(expandedProcessIDs.contains(pid))
        row.onExpansionChange = { [weak self] expanded in
            if expanded {
                self?.expandedProcessIDs.insert(pid)
            } else {
                self?.expandedProcessIDs.remove(pid)
            }
        }

        // Never on a root — session teardown owns those — and never without the start identity
        // that authorises the signal: no identity, no kill.
        if !process.isRoot, let startTime = process.startTime {
            let command = process.command
            row.offerStop(titled: L10n.format("Stop %@", command)) { [weak self] in
                self?.requestStop(of: pid, command: command, startTime: startTime)
            }
        }

        processRows[process.pid] = row
        place(row)
    }

    /// Asks, signals, and lets the next poll show the truth. A skipped kill — the process
    /// already gone, or the pid meaning somebody else by now — is deliberately silent in the
    /// UI: the journal records it, and the refreshed list *is* the answer.
    private func requestStop(of pid: pid_t, command: String, startTime: ProcessStartTime) {
        let request = ConfirmationRequest(
            prompt: .stopSessionProcess,
            title: L10n.format("Stop %@?", command),
            message: L10n.format(
                "Process %lld receives a terminate signal. The session itself keeps running.",
                Int64(pid)
            ),
            confirmTitle: L10n.string("Stop")
        )

        let proceed: @MainActor (Bool) -> Void = { [weak self] allowed in
            guard allowed, let self else { return }
            if let onStopProcess = self.onStopProcess {
                onStopProcess(pid, startTime)
            } else {
                SessionProcessTerminator.terminate(pid: pid, expectedStart: startTime)
            }
            self.refresh()
        }

        if let confirmStop {
            proceed(confirmStop(request))
        } else {
            ConfirmationAlert.ask(request, in: view.window) { proceed($0) }
        }
    }

    /// What the row shows and what it can reveal. Display lines omit `argv[0]` — the primary
    /// label already names the process — while the tooltip carries the whole line. Secrets are
    /// hidden by `CommandLineRedactor` before anything is drawn; the raw vector survives only
    /// inside the row, behind its reveal.
    private func commandLine(for process: SessionProcess) -> SessionInfoRowView.CommandLine? {
        SessionInfoRowView.CommandLine(processArguments: process.arguments)
    }

    private func add(port: ListeningPort) {
        // Only a port localhost can actually reach is offered as a link; handing over a URL that
        // cannot connect would be worse than showing none.
        let url = port.localURL
        let row = SessionInfoRowView(
            symbolName: SessionInfoSymbols.port,
            symbolColor: Design.Text.secondary,
            primary: "\(port.port)",
            secondary: port.command,
            valueSegments: [port.interface.displayName],
            placement: rowPlacement,
            accessibilityLabel: L10n.format("Port %lld · %@", Int64(port.port), port.command),
            action: url.map { url in { [weak self] in self?.onOpenURL?(url) } }
        )
        row.toolTip = url.map {
            L10n.format(
                "Open %@ — bound to %@",
                $0.absoluteString,
                port.address
            )
        } ?? L10n.format(
            "Listening on %@:%lld",
            port.address,
            Int64(port.port)
        )
        place(row)
    }

    /// A sub-heading under a section: which of the session's two roots contributed the rows
    /// that follow. The section's own regular face — caption's semibold made "Agent" louder
    /// than the "Processes" over it, which read as the hierarchy inverted — one shade brighter
    /// than the section, and subordinated by *position*: indented one step onto the glyph
    /// column, with a breath above a second group so the division is felt before it is read.
    private func add(originTitle origin: SessionInfoOrigin, breathes: Bool) {
        place(PanelListView.Subheading(L10n.string(origin.rawValue), leadingInset: rowInset, breathes: breathes))
    }

    // MARK: - Session State

    /// The session's live root process, whichever surface it runs on.
    ///
    /// A terminal session's root is the login shell that `exec`s the agent. A natively rendered
    /// one has no PTY at all — its process belongs to the stream transport — and asking only the
    /// terminal runtime is why the panel first reported every native conversation as "not
    /// running", which is the surface most of these sessions actually use.
    ///
    /// A terminal controller that exists but has not yet captured its child reads as pid 0, so
    /// that is treated as absent rather than passed on as a root.
    private var agentRootPid: pid_t? {
        if let terminal = AgentRuntime.shared.controller(for: sessionID)?.session.localShellPid, terminal > 0 {
            return terminal
        }
        return AgentRuntime.shared.conversation(for: sessionID)?.stream.rootProcessIdentifier
    }

    /// Where the agent is *now*, not where the session began — the same rule the shell drawer
    /// follows, and for the same reason: an agent that has spent ten minutes inside a subpackage
    /// is running its servers from there.
    private var currentDirectory: URL {
        AgentRuntime.shared.controller(for: sessionID)?.session.effectiveWorkingDirectory()
            ?? URL(fileURLWithPath: folderPath)
    }

    private func gitDescription(for directory: URL) -> String {
        guard let branch = GitInfo.currentBranch(for: directory.path) else { return "" }
        guard let worktree = GitInfo.worktreeName(for: directory.path) else { return branch }
        return "\(branch) · \(worktree)"
    }

    // MARK: - Actions

    private func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([currentDirectory])
    }

    private func copyDirectory() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(currentDirectory.path, forType: .string)
    }
}

// MARK: - Defaults

extension SessionInfoDefaults {
    /// The stable identity of a process row, for tests and assistive tooling. The spoken label
    /// is localized and groups the pid's digits, which is right for a person and wrong for a
    /// lookup.
    static func processRowIdentifier(_ pid: pid_t) -> String {
        "session-info.process.\(pid)"
    }
}

enum SessionInfoSymbols {
    /// The header's two directory actions: the folder in Finder, the path on the pasteboard.
    static let reveal = "folder"
    static let copy = "doc.on.doc"

    /// A process is a running thing, not a file — the filled dot is the status vocabulary the
    /// sidebar already uses for "alive".
    static let process = "circle.fill"

    /// A listening socket is reachable over the network, which is what the globe says.
    static let port = "globe"

    /// Mail waiting for the session, and mail it sent.
    static let mailReceived = "envelope"
    static let mailSent = "paperplane"
    static let mailGrant = "person.badge.key"
    static let mailContact = "person.crop.circle.badge.plus"
}

// MARK: - Session Settings Defaults

enum SessionSettingsDefaults {
    static let contextMeterIdentifier = "session-info.settings.context-meter"
}
