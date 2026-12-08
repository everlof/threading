import AppKit

// MARK: - Keep Running Guide Presentation

/// How a `KeepRunningReadiness` reads as a checklist: its badge, its line, the steps in order and
/// the optional one apart under its own caption, plus the longer explanation behind the "?".
///
/// Separate from the presenter so the Component Gallery can show the guide's real words without
/// a chat, a store or a popover.
@MainActor
enum KeepRunningGuidePresentation {

    static var title: String { L10n.string("Keep This Chat Running") }

    static func status(for readiness: KeepRunningReadiness) -> SetupChecklistView.Status {
        let tone: ThemedStatusBadge.Tone
        switch readiness.summary {
        case .ready: tone = .positive
        case .toDo: tone = .caution
        case .blocked: tone = .negative
        }
        return SetupChecklistView.Status(
            word: readiness.statusWord,
            tone: tone,
            line: readiness.statusLine
        )
    }

    /// Every check but the optional one in the first, uncaptioned run; the optional one alone
    /// after it, so a recommendation never reads as a step the chat is waiting on.
    static func groups(for readiness: KeepRunningReadiness) -> [SetupChecklistView.Group] {
        let required = readiness.items.filter { $0.check != .backgroundHost }
        let optional = readiness.items.filter { $0.check == .backgroundHost }
        var groups = [SetupChecklistView.Group(caption: nil, steps: required.map(step))]
        if !optional.isEmpty {
            groups.append(SetupChecklistView.Group(
                caption: L10n.string("Optional"),
                steps: optional.map(step)
            ))
        }
        return groups
    }

    /// What the heading's "?" holds: everything a chat that must keep running depends on that is
    /// not a switch in the list. The numbers are the policies' own, held to them by tests.
    static var help: HelpTopic {
        HelpTopic(
            title: title,
            lines: [
                .init(
                    term: L10n.string("Websites"),
                    detail: L10n.string(
                        "Sign in to websites in this project's browser. Sign-ins belong to the project, so they last through restarts and login moves."
                    )
                ),
                .init(
                    term: L10n.string("Project"),
                    detail: L10n.string(
                        "Keep the chat in this project. Another project has its own browser and its own sign-ins."
                    )
                ),
                .init(
                    term: L10n.string("Restarts"),
                    detail: L10n.string(
                        "When the agent exits on its own, Threading starts it again, waiting longer each time, from 2 seconds up to 5 minutes. After five restarts that each end quickly, it stops trying."
                    )
                ),
                .init(
                    term: L10n.string("Usage limit"),
                    detail: L10n.format(
                        "When its login runs out, Threading moves the conversation to another login of the same agent and carries on there, at most %lld times an hour. A project with Default Accounts moves it only between the logins it lists.",
                        Int64(LimitRecoveryDefaults.automaticMigrationAllowance)
                    )
                ),
                .init(
                    term: L10n.string("Stops"),
                    detail: L10n.string(
                        "Closing the chat, a curfew or a failed start leaves it stopped. Quitting Threading stops it too, unless the background host runs it."
                    )
                ),
                .init(
                    term: L10n.string("Sleep"),
                    detail: L10n.string(
                        "A sleeping Mac pauses every agent. Remote Access can keep the Mac awake while it is on."
                    )
                )
            ]
        )
    }

    /// The step a check is drawn as. Its `id` is the check's own name, which is what a press
    /// hands back.
    static func step(_ item: KeepRunningReadiness.Item) -> SetupChecklistView.Step {
        let state: SetupChecklistView.State
        switch item.state {
        case .done: state = .done
        case .toDo: state = .toDo
        case .blocked: state = .blocked
        case .optional: state = .optional
        }
        return SetupChecklistView.Step(
            id: item.check.rawValue,
            state: state,
            title: item.title,
            detail: item.detail,
            actionTitle: item.fix?.title
        )
    }
}

// MARK: - Keep Running Guide Presenter

/// The guide for one chat while it is open: the checklist, the popover beside the chat's row,
/// and the observation that keeps both current as fixes land.
///
/// **Live, and cheap to be.** It recomputes on the events that can move a check — a setting, the
/// chat or its project, a login switched on or off, the curfew window — and every recomputation
/// is in-memory reads over a handful of logins. An unchanged answer touches no view.
///
/// **It follows the row it points at.** Pinning moves a chat to the top of its project, so after
/// any change the popover is pointed at the row again on the next turn, when the sidebar has
/// placed it; an unmoved row only re-measures.
@MainActor
final class KeepRunningGuidePresenter {

    /// Where a popover about the chat's row points, and the row it is (nil when not showing).
    struct Anchor {
        let rect: NSRect
        let view: NSView
        let row: Int?
    }

    // MARK: - Properties

    let sessionID: SessionID
    let checklist: SetupChecklistView
    let viewController = NSViewController()
    private(set) var readiness: KeepRunningReadiness?

    /// Called once, when the guide closes for any reason.
    var onClose: (() -> Void)?

    var isShown: Bool { popover?.isShown == true }

    private let inputs: () -> KeepRunningReadiness.Inputs?
    private let perform: (KeepRunningReadiness.Fix.Action) -> Void
    private let anchor: () -> Anchor?
    private let appEvents = AppEventObservations()
    private var popover: ThemedPopover?
    private var anchorRow: Int?
    private var reanchorPending = false

    // MARK: - Initialization

    init(
        sessionID: SessionID,
        inputs: @escaping () -> KeepRunningReadiness.Inputs?,
        perform: @escaping (KeepRunningReadiness.Fix.Action) -> Void,
        anchor: @escaping () -> Anchor? = { nil }
    ) {
        self.sessionID = sessionID
        self.inputs = inputs
        self.perform = perform
        self.anchor = anchor
        checklist = SetupChecklistView(
            title: KeepRunningGuidePresentation.title,
            help: KeepRunningGuidePresentation.help,
            width: SetupChecklistDefaults.popoverWidth,
            insets: SetupChecklistDefaults.popoverInsets
        )
        checklist.setAccessibilityIdentifier("keep-running-guide")
        viewController.view = checklist
        checklist.onAction = { [weak self] stepID in self?.performStep(stepID) }
    }

    // MARK: - Public Methods

    /// Restates the guide and opens it beside the chat's row. False when there is nothing to
    /// show it about, or nowhere to show it.
    @discardableResult
    func show() -> Bool {
        startObserving()
        refresh()
        guard readiness != nil else { return false }
        present(animated: true)
        return isShown
    }

    func close() {
        guard let popover else { return finish() }
        popover.close()
    }

    /// Recomputes every check and redraws what changed. Closes the guide when the chat is gone.
    func refresh() {
        guard let inputs = self.inputs() else {
            readiness = nil
            close()
            return
        }
        let readiness = KeepRunningReadiness(inputs)
        guard readiness != self.readiness else { return }
        self.readiness = readiness
        checklist.update(
            status: KeepRunningGuidePresentation.status(for: readiness),
            groups: KeepRunningGuidePresentation.groups(for: readiness)
        )
        scheduleReanchor()
    }

    /// Listens for every change that can move a check. Internal so a test can drive the guide's
    /// live half without a popover on screen; `show()` is the app's only caller.
    func startObserving() {
        appEvents.removeAll()
        appEvents.observe(AppSettingsDidChange.self) { [weak self] _ in self?.refresh() }
        appEvents.observe(ProjectsDidChange.self) { [weak self] event in
            switch event.sidebarImpact {
            case .sessionTitle, .terminalAdded, .terminalRow:
                return
            default:
                self?.refresh()
            }
        }
        appEvents.observe(AccountPreferencesDidChange.self) { [weak self] _ in self?.refresh() }
        appEvents.observe(CurfewSettingsDidChange.self) { [weak self] _ in self?.refresh() }
    }

    // MARK: - Private Methods

    private func performStep(_ stepID: String) {
        guard let fix = readiness?.items.first(where: { $0.check.rawValue == stepID })?.fix else {
            return
        }
        perform(fix.action)
        // A fix that lands synchronously has already been heard; one that did not change the
        // answer (a write refused, a switch that asked first) still leaves the guide current.
        refresh()
    }

    /// A replacement popover rather than a moved one: `ThemedPopover` keeps the rect it was
    /// shown against, and showing it again is what re-reads one.
    private func present(animated: Bool) {
        guard let anchor = self.anchor() else {
            finish()
            return
        }
        let previous = self.popover
        previous?.onClose = nil
        previous?.close()

        let popover = HostPopoverFactory.make(.sessionKeepRunning)
        popover.behavior = .transient
        popover.animates = animated
        popover.contentViewController = viewController
        popover.onClose = { [weak self, weak popover] in
            guard let self, let popover, self.popover === popover else { return }
            self.finish()
        }
        self.popover = popover
        anchorRow = anchor.row
        popover.show(relativeTo: anchor.rect, of: anchor.view, preferredEdge: .maxX)
        if !popover.isShown { finish() }
    }

    private func scheduleReanchor() {
        guard isShown, !reanchorPending else { return }
        reanchorPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.reanchorPending = false
            guard self.isShown else { return }
            if let anchor = self.anchor(), anchor.row != self.anchorRow {
                self.present(animated: false)
            } else {
                self.popover?.reposition()
            }
        }
    }

    private func finish() {
        appEvents.removeAll()
        popover = nil
        let callback = onClose
        onClose = nil
        callback?()
    }
}

// MARK: - Keep Running Fixes

/// What each fix does, against the stores the app uses and the host's own routes for the two
/// that open something else.
///
/// Nothing here asks first. Each press is named for exactly what it does, and the user rejects
/// consent prompts; the one switch that can interrupt a working agent, the surface, keeps the
/// coordinator's own question because that question belongs to the switch wherever it is made.
@MainActor
struct KeepRunningFixes {
    let store: ProjectStore
    let settings: AppSettings
    var useTerminal: (SessionID) -> Void
    var chooseDefaultAccounts: (ProjectID) -> Void
    var openAccounts: () -> Void
    var saveFailed: () -> Void
    /// Settings ▸ Companies. Defaulted, so a host with no Settings window to open does nothing.
    var openCompanies: () -> Void = {}

    /// Carries out one fix. False when the store refused it or there was nothing to act on.
    @discardableResult
    func perform(_ action: KeepRunningReadiness.Fix.Action, for sessionID: SessionID) -> Bool {
        switch action {
        case .pin:
            return report(store.setPinned(true, for: sessionID))
        case .turnOnKeepPinnedSessionsRunning:
            settings.keepsPinnedSessionsAwake = true
            return true
        case .useTerminal:
            useTerminal(sessionID)
            return true
        case .moveToBestLogin:
            return report(SessionLimitRecoveryChoice.choose(
                .resumeOnBestAccount,
                forSessionID: sessionID,
                in: store
            ))
        case .chooseDefaultAccounts:
            guard let projectID = store.project(forSessionID: sessionID)?.id else { return false }
            chooseDefaultAccounts(projectID)
            return true
        case .openAccounts:
            openAccounts()
            return true
        case .openCompanies:
            openCompanies()
            return true
        case .turnOnBackgroundHost:
            settings.ptyHostEnabled = true
            return true
        }
    }

    private func report(_ result: ProjectMutationResult) -> Bool {
        guard result.succeeded else {
            saveFailed()
            return false
        }
        return true
    }
}
