import Foundation

// MARK: - Keep Running Readiness

/// Whether one chat is set up to keep running on its own: started and restarted while Threading
/// runs, and moved to another login when its own login runs out.
///
/// Threading has every piece already, but they live in five places: the chat's pin, a setting
/// on General, the surface the chat is drawn on, its limit recovery and its project's Default
/// Accounts. A chat that misses one of them stops at exactly the moment nobody is watching, and
/// nothing on any one of those five surfaces says that the other four are missing. This answers
/// the whole question at once, as the ordered list the Keep Running guide draws.
///
/// **Pure, and fed values.** Every rule is assertable with no store, runtime, discovery or clock;
/// `Inputs.live` beside it is the only part that knows where the facts are kept. The rules are
/// the ones the app already acts on, restated here only as far as a guide must predict them:
/// `SessionKeepAwakePolicy.keepsAwake` for which chats are kept, `LimitRecoveryResolution` for
/// the answer that governs the chat, and the candidate choice `LimitRecoveryCoordinator`
/// makes before a move (a pinned login alone; else the project's listed logins of this runtime;
/// else every other enabled login of it). A guide that disagreed with the code it describes
/// would be worse than no guide.
struct KeepRunningReadiness: Equatable {

    // MARK: - Types

    /// Where one check stands.
    enum State: Equatable {
        case done
        case toDo
        /// Cannot be fixed from the guide: the chat will stop for a reason no button here moves.
        case blocked
        /// A recommendation not yet followed. It never makes the chat "not ready".
        case optional
    }

    /// The checks, in the order they are read.
    enum Check: String, Equatable, CaseIterable {
        case pinned
        case keepPinnedSessionsRunning
        case agentMovesLogins
        case terminalSurface
        case movesAtLimit
        case anotherLogin
        case curfew
        case launchFailure
        case archived
        case backgroundHost
    }

    /// The press that puts a check right, as the host performs it.
    struct Fix: Equatable {
        enum Action: Equatable {
            case pin
            case turnOnKeepPinnedSessionsRunning
            case useTerminal
            /// Writes "move to the login with the most room" as the chat's own answer.
            case moveToBestLogin
            case chooseDefaultAccounts
            case openAccounts
            /// Settings ▸ Companies, where a company's logins are chosen.
            case openCompanies
            case turnOnBackgroundHost
        }

        let action: Action
        let title: String
    }

    struct Item: Equatable {
        let check: Check
        let state: State
        let title: String
        /// One short line: what is true now, or what is missing.
        let detail: String
        let fix: Fix?
    }

    enum Summary: Equatable {
        case ready
        /// Every remaining step has a fix in the guide.
        case toDo
        /// At least one step does not, so the chat will stop whatever is pressed here.
        case blocked
    }

    /// One login as recovery sees it: the name the chooser prints and whether it may be spent.
    struct Login: Equatable {
        let id: AccountID
        let name: String
        var isEnabled: Bool = true
    }

    /// The logins a move would try, and why those.
    struct Destinations: Equatable {
        enum Source: Equatable {
            /// The chat named one login (`resumeVia`), and only that one is ever tried.
            case pinned(AccountID)
            /// The project lists logins of this runtime, read in this order or by most room.
            case projectList(ProjectAccountPick)
            /// The chat's login is in a company, and only that company's logins are tried, read
            /// the way the company (or the project's list, where it names some) reads them.
            case company(name: String, pick: ProjectAccountPick)
            /// Nothing narrows it: every other enabled login of the runtime, by most room.
            case everyOtherLogin
        }

        let source: Source
        /// In the order a project's list states, or discovery order where the order is "most
        /// room" and decided only when the limit is reached.
        let logins: [Login]
    }

    /// Everything the checks read, as values.
    struct Inputs: Equatable {
        var isPinned: Bool
        var isArchived: Bool = false
        var keepsPinnedSessionsAwake: Bool
        var runtime: AgentKind
        /// A chat on a remote execution host uses the host's login, which no move on this Mac
        /// reaches (`SessionMigration.canMigrate`).
        var runsOnRemoteHost: Bool = false
        var usesNativeUI: Bool = false
        /// Whether this runtime offers the other surface at all. The rule is
        /// `SessionSurfaceTogglePresentation.canSwitchSurface`, which the caller owns.
        var canSwitchSurface: Bool = true
        /// The governing answer, already resolved narrowest first.
        var limitRecovery: LimitRecoveryResolution.Answer
        var currentLogin: AccountHandle = .standard
        /// The runtime's logins as discovery lists them, switched off ones included and removed
        /// ones not, in discovery order.
        var logins: [Login] = []
        /// The project's **own** Default Accounts. Never a company standing in for a missing
        /// list: that chooses where new work starts, not where a refused chat moves.
        var projectAccounts: [AccountID]? = nil
        var projectPick: ProjectAccountPick = .inOrder
        /// The active company holding the chat's current login, switching or not. It bounds the
        /// logins a move tries (`LimitRecoveryBoundary`).
        var company: Company? = nil
        /// Whether the background host is on for this chat: the app setting, and the chat not
        /// refusing it.
        var backgroundHostEnabled: Bool = false
        var refusesBackgroundHost: Bool = false
        var curfewHolds: Bool = false
        var lastLaunchFailed: Bool = false
    }

    // MARK: - Properties

    /// The required checks first, then anything that will stop the chat, then the optional one.
    let items: [Item]
    let summary: Summary

    var isReady: Bool { summary == .ready }

    // MARK: - Initialization

    init(_ inputs: Inputs) {
        var items = Self.keepAwakeItems(inputs)
        items.append(contentsOf: Self.limitItems(inputs))
        items.append(contentsOf: Self.blockerItems(inputs))
        items.append(Self.backgroundHostItem(inputs))
        self.items = items

        if items.contains(where: { $0.state == .blocked }) {
            summary = .blocked
        } else if items.contains(where: { $0.state == .toDo }) {
            summary = .toDo
        } else {
            summary = .ready
        }
    }

    // MARK: - Public Methods

    func item(_ check: Check) -> Item? {
        items.first { $0.check == check }
    }

    /// The state in one or two words, for the guide's badge.
    var statusWord: String {
        switch summary {
        case .ready: return L10n.string("Ready")
        case .toDo: return L10n.string("Not set up")
        case .blocked: return L10n.string("Blocked")
        }
    }

    /// What the state means for this chat, in one line under the heading.
    var statusLine: String {
        switch summary {
        case .ready:
            return L10n.string(
                "It keeps running and moves to another login when this one runs out."
            )
        case .toDo:
            return L10n.string("Finish the steps below to keep it running.")
        case .blocked:
            return L10n.string("Something below will stop it.")
        }
    }

    /// The logins recovery would try under `policy`, chosen by the one rule
    /// `LimitRecoveryCoordinator` chooses its candidates by (`LimitRecoveryBoundary`): a named
    /// login alone, whatever the project lists; else the company holding the chat's login, when
    /// one does; else the project's listed logins of this runtime, when it lists any; else every
    /// other enabled login of the runtime. The chat's own login is never a destination.
    static func destinations(for inputs: Inputs, policy: LimitRecoveryPolicy) -> Destinations {
        let others = inputs.logins.filter { $0.isEnabled && $0.id.handle != inputs.currentLogin }
        if let pinned = policy.pinnedAccountID {
            return Destinations(
                source: .pinned(pinned),
                logins: others.filter { $0.id == pinned }.prefix(1).map { $0 }
            )
        }
        let boundary = LimitRecoveryBoundary.resolve(
            current: AccountID(provider: inputs.runtime, handle: inputs.currentLogin),
            destinations: others.map(\.id),
            projectList: inputs.projectAccounts,
            projectPick: inputs.projectPick,
            company: inputs.company
        )
        let logins = boundary.accountIDs.compactMap { id in others.first { $0.id == id } }
        switch boundary.source {
        case .company(let company, _):
            return Destinations(source: .company(name: company.name, pick: boundary.pick), logins: logins)
        case .projectList:
            return Destinations(source: .projectList(boundary.pick), logins: logins)
        case .everyOtherLogin:
            return Destinations(source: .everyOtherLogin, logins: logins)
        }
    }

    // MARK: - Private Methods — Kept Awake

    private static func keepAwakeItems(_ inputs: Inputs) -> [Item] {
        [
            Item(
                check: .pinned,
                state: inputs.isPinned ? .done : .toDo,
                title: L10n.string("Pinned"),
                detail: L10n.string("Only pinned chats are kept running."),
                fix: inputs.isPinned ? nil : Fix(action: .pin, title: L10n.string("Pin"))
            ),
            Item(
                check: .keepPinnedSessionsRunning,
                state: inputs.keepsPinnedSessionsAwake ? .done : .toDo,
                title: L10n.string("Keep pinned sessions running"),
                detail: inputs.keepsPinnedSessionsAwake
                    ? L10n.string("On in Settings ▸ General.")
                    : L10n.string("Off in Settings ▸ General."),
                fix: inputs.keepsPinnedSessionsAwake
                    ? nil
                    : Fix(action: .turnOnKeepPinnedSessionsRunning, title: L10n.string("Turn On"))
            )
        ]
    }

    // MARK: - Private Methods — The Limit

    /// The agent's own check, and the three that only mean something once it passes: a runtime
    /// that cannot be moved makes its surface, its policy and its destinations moot, and listing
    /// fixes for them would arm a recovery that never runs.
    private static func limitItems(_ inputs: Inputs) -> [Item] {
        let runtime = inputs.runtime.displayName
        let movable = inputs.runtime.supports(.transcriptUsageLimitRecord)
            && inputs.runtime.supportsAccounts

        guard movable else {
            return [Item(
                check: .agentMovesLogins,
                state: .blocked,
                title: L10n.string("Agent can move logins"),
                detail: L10n.format("%@ chats stop when their login runs out.", runtime),
                fix: nil
            )]
        }
        guard !inputs.runsOnRemoteHost else {
            return [Item(
                check: .agentMovesLogins,
                state: .blocked,
                title: L10n.string("Agent can move logins"),
                detail: L10n.string("Chats on a remote host use that host's own login."),
                fix: nil
            )]
        }

        return [
            Item(
                check: .agentMovesLogins,
                state: .done,
                title: L10n.string("Agent can move logins"),
                detail: L10n.format("%@ reports when a login runs out.", runtime),
                fix: nil
            ),
            terminalItem(inputs),
            movesAtLimitItem(inputs),
            anotherLoginItem(inputs)
        ]
    }

    /// Recovery reads the refusal out of a terminal session; a rendered conversation is the
    /// `flagOnly` case with a strip, whatever its policy says (`limit-recovery.md`).
    private static func terminalItem(_ inputs: Inputs) -> Item {
        let title = L10n.string("Uses the terminal")
        guard inputs.usesNativeUI else {
            return Item(
                check: .terminalSurface,
                state: .done,
                title: title,
                detail: L10n.string("Usage limits are handled in the terminal."),
                fix: nil
            )
        }
        guard inputs.canSwitchSurface else {
            return Item(
                check: .terminalSurface,
                state: .blocked,
                title: title,
                detail: L10n.format("%@ chats have no terminal here.", inputs.runtime.displayName),
                fix: nil
            )
        }
        return Item(
            check: .terminalSurface,
            state: .toDo,
            title: title,
            detail: L10n.string("Usage limits are handled only in the terminal."),
            fix: Fix(action: .useTerminal, title: L10n.string("Use Terminal"))
        )
    }

    private static func movesAtLimitItem(_ inputs: Inputs) -> Item {
        let title = L10n.string("Moves to another login at the limit")
        let answer = inputs.limitRecovery
        guard answer.policy.movesToAnotherAccount else {
            return Item(
                check: .movesAtLimit,
                state: .toDo,
                title: title,
                detail: answer.policy == .waitForReset
                    ? L10n.string("Now it waits for the usage window to reset.")
                    : L10n.string("Now it stops and waits for you."),
                fix: Fix(action: .moveToBestLogin, title: L10n.string("Turn On"))
            )
        }

        let detail: String
        switch answer.scope {
        case .session: detail = L10n.string("Chosen for this chat.")
        case .project: detail = L10n.string("Chosen for this project.")
        case .company:
            detail = answer.company.map { L10n.format("Chosen by %@ for its logins.", $0.name) }
                ?? L10n.string("Chosen for this company's logins.")
        case .app: detail = L10n.string("Chosen in Settings for every chat.")
        }
        return Item(check: .movesAtLimit, state: .done, title: title, detail: detail, fix: nil)
    }

    /// Read under the policy the fix above would write when the chat does not move yet, so the
    /// guide names the logins a press would arm rather than saying nothing until it is pressed.
    private static func anotherLoginItem(_ inputs: Inputs) -> Item {
        let title = L10n.string("Another login to move to")
        let policy = inputs.limitRecovery.policy.movesToAnotherAccount
            ? inputs.limitRecovery.policy
            : .resumeOnBestAccount
        let destinations = Self.destinations(for: inputs, policy: policy)
        let names = destinations.logins.map(\.name)

        if !names.isEmpty {
            let detail: String
            switch destinations.source {
            case .pinned:
                detail = L10n.format("Only %@", names[0])
            case .projectList(.inOrder), .company(_, .inOrder):
                detail = names.dropFirst().reduce(names[0]) {
                    L10n.format("%@, then %@", $0, $1)
                }
            case .projectList(.mostRoom), .company(_, .mostRoom), .everyOtherLogin:
                detail = names.count == 1
                    ? names[0]
                    : L10n.format("%@, whichever has the most room", eitherOf(names))
            }
            return Item(check: .anotherLogin, state: .done, title: title, detail: detail, fix: nil)
        }

        switch destinations.source {
        case .pinned(let accountID):
            let name = inputs.logins.first { $0.id == accountID }?.name ?? accountID.handle.name
            return Item(
                check: .anotherLogin,
                state: .toDo,
                title: title,
                detail: accountID.handle == inputs.currentLogin
                    ? L10n.format("It is already on %@.", name)
                    : L10n.format("%@ is not available.", name),
                fix: Fix(action: .moveToBestLogin, title: L10n.string("Use Best Login"))
            )
        case .projectList:
            return Item(
                check: .anotherLogin,
                state: .toDo,
                title: title,
                detail: L10n.string("The project's list has no other login."),
                fix: Fix(action: .chooseDefaultAccounts, title: L10n.string("Default Accounts…"))
            )
        case .company(let name, _):
            // The company's logins are the whole of where it may go, so the answer is in the
            // company, not in the project's list or among every login.
            return Item(
                check: .anotherLogin,
                state: .toDo,
                title: title,
                detail: L10n.format(
                    "%@'s accounts have no other %@ login.",
                    name,
                    inputs.runtime.displayName
                ),
                fix: Fix(action: .openCompanies, title: L10n.string("Companies…"))
            )
        case .everyOtherLogin:
            let runtime = inputs.runtime.displayName
            let switchedOff = inputs.logins.contains {
                !$0.isEnabled && $0.id.handle != inputs.currentLogin
            }
            return Item(
                check: .anotherLogin,
                state: .toDo,
                title: title,
                detail: switchedOff
                    ? L10n.format("Other %@ logins are switched off.", runtime)
                    : L10n.format("No other %@ login is signed in.", runtime),
                fix: Fix(action: .openAccounts, title: L10n.string("Accounts…"))
            )
        }
    }

    /// "A or B", "A, B or C": the logins a "most room" choice is made among.
    private static func eitherOf(_ names: [String]) -> String {
        guard let last = names.last, names.count > 1 else { return names.first ?? "" }
        return L10n.format("%@ or %@", names.dropLast().joined(separator: ", "), last)
    }

    // MARK: - Private Methods — What Leaves It Stopped

    /// Only what is present. Each is a reason `SessionKeepAwakeCoordinator` leaves a kept chat
    /// stopped on purpose, or a reason it is not kept at all.
    private static func blockerItems(_ inputs: Inputs) -> [Item] {
        var items: [Item] = []
        if inputs.curfewHolds {
            items.append(Item(
                check: .curfew,
                state: .blocked,
                title: L10n.string("Curfew"),
                detail: L10n.string("A curfew holds it stopped."),
                fix: nil
            ))
        }
        if inputs.lastLaunchFailed {
            items.append(Item(
                check: .launchFailure,
                state: .blocked,
                title: L10n.string("Last start failed"),
                detail: L10n.string("It stays stopped until it starts from the chat."),
                fix: nil
            ))
        }
        if inputs.isArchived {
            items.append(Item(
                check: .archived,
                state: .blocked,
                title: L10n.string("Archived"),
                detail: L10n.string("Archived chats are not kept running."),
                fix: nil
            ))
        }
        return items
    }

    // MARK: - Private Methods — Optional

    private static func backgroundHostItem(_ inputs: Inputs) -> Item {
        let title = L10n.string("Runs while Threading is closed")
        if inputs.backgroundHostEnabled, !inputs.refusesBackgroundHost {
            return Item(
                check: .backgroundHost,
                state: .done,
                title: title,
                detail: L10n.string("The background host keeps it going."),
                fix: nil
            )
        }
        if inputs.backgroundHostEnabled {
            return Item(
                check: .backgroundHost,
                state: .optional,
                title: title,
                detail: L10n.string("This chat does not use the background host."),
                fix: nil
            )
        }
        return Item(
            check: .backgroundHost,
            state: .optional,
            title: title,
            detail: L10n.string("Needs the background host, still experimental."),
            fix: Fix(action: .turnOnBackgroundHost, title: L10n.string("Turn On"))
        )
    }
}
