import Foundation

// MARK: - The Company Holding A Login

extension ProjectDefaultAccounts.Companies {

    /// The active company holding a login, whether or not it moves its logins' work on its own.
    ///
    /// The boundary reads this and the recovery chain reads `switching(holding:)`: a company whose
    /// switch is off still keeps its conversations among its own logins, it only stops answering
    /// the policy question (`companies.md` D6). A login is in at most one company.
    @MainActor
    func holding(_ accountID: AccountID) -> Company? {
        active.first { $0.members.contains(accountID) }
    }
}

// MARK: - Limit Recovery Boundary

/// Which logins an automatic move may carry a refused conversation to, and how they are read.
///
/// **The one owner of `companies.md` D6's boundary.** Every automatic destination asks here: the
/// policy's move (`LimitRecoveryCoordinator.resolveResumeTarget`), the wait for the first login
/// back (`LimitRecoveryWait`), the strip's offer and its warming (`LimitEscapeSuggestion`), and
/// the Keep Running guide's prediction (`KeepRunningReadiness.destinations`). Four copies of the
/// rule were how a guide would come to name a login the move never tries.
///
/// The rule, narrowest first:
///
/// - **The session's login is in an active company.** Only that company's logins of the
///   session's runtime. When the project's *own* Default Accounts list names some of them, the
///   list's order and pick decide among those; otherwise the company's pick decides. The company
///   is the one holding the **session's login**, never the project's company: the conversation's
///   content stays with the payer whose login it ran on, so where the two differ the login's
///   company wins.
/// - **No company holds the login.** The project's own list when it names logins of this
///   runtime, else every other login of it by most room: the rule before companies existed. A
///   company standing in for a missing list (`ProjectDefaultAccounts.list`) chooses where *new*
///   work starts; it does not move a conversation that ran on nobody's company login.
///
/// A pinned answer (`resumeVia`) is the user naming one login and never asks this.
///
/// Pure in `resolve`, like `LimitEscapeRanking` beside it: a rule that decides where somebody's
/// conversation goes is asserted with no store, discovery or company settings behind it.
struct LimitRecoveryBoundary: Equatable, Sendable {

    // MARK: - Types

    /// Whose logins these are.
    enum Source: Equatable, Sendable {
        /// The company holding the session's login. `narrowedByProjectList` when the project's
        /// own list named some of its logins and those alone are tried.
        case company(Company, narrowedByProjectList: Bool)
        /// No company holds the login; the project's own list names logins of this runtime.
        case projectList
        /// Nothing narrows it: every other login of the runtime.
        case everyOtherLogin
    }

    // MARK: - Properties

    let source: Source

    /// The logins a move may try, in the order they are read. Never the session's own login, and
    /// only logins a move can reach. Empty is an answer: the boundary names nothing to move to.
    let accountIDs: [AccountID]

    /// How `accountIDs` is read: the first with room, or the most room among them.
    let pick: ProjectAccountPick

    /// The company bounding the move, when one does.
    var company: Company? {
        guard case .company(let company, _) = source else { return nil }
        return company
    }

    /// The journal's word for the kind of list, never a name: step 4's convention of recording
    /// the list's kind and the company's id.
    var listKind: String {
        switch source {
        case .company: return LimitRecoveryBoundaryDefaults.companyKind
        case .projectList: return LimitRecoveryBoundaryDefaults.projectKind
        case .everyOtherLogin: return LimitRecoveryBoundaryDefaults.everyLoginKind
        }
    }

    // MARK: - The Rule

    /// The boundary for one conversation, from values.
    ///
    /// - Parameters:
    ///   - current: the login the conversation runs on now.
    ///   - destinations: the logins a move can reach, in discovery order: the runtime's enabled
    ///     logins other than `current` (`SessionMigration.destinations`).
    ///   - projectList: the project's **own** Default Accounts, never a company standing in.
    ///   - company: the active company holding `current`, switching or not.
    static func resolve(
        current: AccountID,
        destinations: [AccountID],
        projectList: [AccountID]?,
        projectPick: ProjectAccountPick,
        company: Company?
    ) -> LimitRecoveryBoundary {
        let reachable = destinations.filter { $0 != current && $0.provider == current.provider }
        let sameRuntimeList = projectList.map {
            ProjectAccountOrder.entries($0, for: current.provider)
        } ?? []

        if let company {
            let members = ProjectAccountOrder.entries(company.members, for: current.provider)
                .filter { reachable.contains($0) }
            let listed = sameRuntimeList.filter { members.contains($0) }
            guard listed.isEmpty else {
                return LimitRecoveryBoundary(
                    source: .company(company, narrowedByProjectList: true),
                    accountIDs: listed,
                    pick: projectPick
                )
            }
            return LimitRecoveryBoundary(
                source: .company(company, narrowedByProjectList: false),
                accountIDs: members,
                pick: company.pick ?? .inOrder
            )
        }

        guard sameRuntimeList.isEmpty else {
            return LimitRecoveryBoundary(
                source: .projectList,
                accountIDs: sameRuntimeList.filter { reachable.contains($0) },
                pick: projectPick
            )
        }
        return LimitRecoveryBoundary(source: .everyOtherLogin, accountIDs: reachable, pick: .mostRoom)
    }

    /// The boundary's logins as the accounts a move needs, in its order.
    func accounts(in destinations: [AgentAccount]) -> [AgentAccount] {
        accountIDs.compactMap { id in destinations.first { $0.id == id } }
    }

    /// The journal fields every boundary decision carries: the list's kind and, for a company,
    /// its id.
    var recordFields: [String: String] {
        [
            LimitRecoveryBoundaryDefaults.listField: listKind,
            LimitRecoveryBoundaryDefaults.companyField: company?.id.uuidString ?? ""
        ]
    }
}

// MARK: - Reading The Live App

extension LimitRecoveryBoundary {

    /// The boundary for a session as the app holds it now: its login, its project's own list,
    /// and the company holding the login.
    ///
    /// `companies` is injectable for `ProjectDefaultAccounts.Companies`' reason: a test states its
    /// companies rather than reading the developer's own.
    @MainActor
    static func live(
        for session: AgentSession,
        destinations: [AgentAccount],
        in store: ProjectStore = .shared,
        companies: ProjectDefaultAccounts.Companies = .live
    ) -> LimitRecoveryBoundary {
        let current = AccountID(provider: session.kind, handle: session.accountHandle)
        let project = store.project(forSessionID: session.id)
        return resolve(
            current: current,
            destinations: destinations.map(\.id),
            projectList: project?.defaultAccounts,
            projectPick: project?.defaultAccountsPick ?? .inOrder,
            company: companies.holding(current)
        )
    }
}

// MARK: - Limit Recovery Wait

/// When the whole company is out, which login comes back first (`companies.md` D8).
///
/// Pure, for `LimitEscapeRanking`'s reason, and read against the same arithmetic: a login is
/// back when every window metering the session's model is under the headroom line again. Three
/// rules keep it fail-closed, the same direction step 1's readings fail:
///
/// - **A reset nobody knows cannot be waited on.** No reading, a window with no percentage, a
///   window whose reset has already passed (its number describes the window before it), or a
///   spent window with no reset at all: that login is left out of the comparison.
/// - **A login fenced off by one of the user's own limits is left out.** Their line is a
///   statement about spending, and waiting for it would be deciding when it ends.
/// - **The session's own login is read the way the plain wait reads it** (`bindingWindow`): the
///   provider has just refused it, which outranks any number saying it has room.
enum LimitRecoveryWait {

    /// The login to wait for, the window whose reset is awaited, and when it turns over.
    struct Plan: Equatable, Sendable {
        let accountID: AccountID
        let windowID: String
        let windowName: String
        let resetsAt: Date
    }

    /// The soonest known return among `current` and `others`. Ties keep the session's own login,
    /// then the boundary's order, so an unchanged set of readings cannot choose differently.
    static func firstBack(
        current: LimitEscapeRanking.Candidate,
        others: [LimitEscapeRanking.Candidate],
        metering model: String?,
        at now: Date = Date()
    ) -> Plan? {
        var best = ownReturn(current, metering: model, at: now)
        for candidate in others {
            guard let plan = returnOf(candidate, metering: model, at: now) else { continue }
            if let standing = best, standing.resetsAt <= plan.resetsAt { continue }
            best = plan
        }
        return best
    }

    /// When the session's own login comes back: the window that stops it, as the plain wait
    /// chooses it. Nil without a reading, or when that window states no reset ahead.
    static func ownReturn(
        _ candidate: LimitEscapeRanking.Candidate,
        metering model: String?,
        at now: Date = Date()
    ) -> Plan? {
        guard let window = candidate.usage?.bindingWindow(at: now, metering: model),
              let resetsAt = window.resetsAt, resetsAt > now else { return nil }
        return Plan(
            accountID: candidate.accountID,
            windowID: window.id,
            windowName: window.compactName,
            resetsAt: resetsAt
        )
    }

    /// When another login comes back: the latest reset among its windows at or over the line.
    /// Nil wherever that is not known, and nil for a login with no window over the line, which is
    /// one the ranking would already have chosen rather than one to wait for.
    static func returnOf(
        _ candidate: LimitEscapeRanking.Candidate,
        metering model: String?,
        at now: Date = Date()
    ) -> Plan? {
        guard let usage = candidate.usage else { return nil }
        guard !CustomLimitBounds.hold(on: usage, in: candidate.limits, at: now).isHolding else {
            return nil
        }
        let windows = usage.windows(metering: model)
        guard !windows.isEmpty else { return nil }

        var latest: AccountUsage.Window?
        for window in windows {
            guard !window.isExpired(at: now), let fraction = window.fraction else { return nil }
            let bound = CustomLimitBounds.effectiveBound(
                on: window.id,
                in: candidate.limits,
                window: window,
                at: now
            )
            guard fraction / bound >= LimitEscapeDefaults.headroomFraction else { continue }
            guard let resetsAt = window.resetsAt, resetsAt > now else { return nil }
            if let standing = latest?.resetsAt, standing >= resetsAt { continue }
            latest = window
        }
        guard let window = latest, let resetsAt = window.resetsAt else { return nil }
        return Plan(
            accountID: candidate.accountID,
            windowID: window.id,
            windowName: window.compactName,
            resetsAt: resetsAt
        )
    }

    // MARK: When The Wait Comes Due

    /// Whether a due wait moves the conversation before continuing: it waited for another login.
    /// A wait for the conversation's own login, or one filed before waits named a login,
    /// continues in place like any plain wait.
    static func movesFirst(waitedFor login: AccountID?, current: AccountID) -> Bool {
        guard let login else { return false }
        return login != current
    }

    /// What a due wait does once the login it waited for has a fresh reading
    /// (`SessionCoordinator.moveBeforeLimitRecoveryContinuation`).
    enum DueStep: Equatable, Sendable {
        /// It has room: move there, then continue.
        case moveThenContinue
        /// Still out, with a reset ahead that the re-arm allowance lets it wait for again.
        case waitAgain(Plan)
        /// Still out with nothing known to wait for, or no re-arm left: the wait ends and the
        /// chat flags.
        case end
    }

    /// Fail-closed like the ranking: a login with no settled reading has neither room nor a known
    /// return, so a wait for it ends rather than moving onto a login that may still be out.
    static func dueStep(
        for candidate: LimitEscapeRanking.Candidate,
        metering model: String?,
        mayWaitAgain: Bool,
        at now: Date = Date()
    ) -> DueStep {
        if LimitEscapeRanking.hasHeadroom(candidate, metering: model, at: now) {
            return .moveThenContinue
        }
        guard mayWaitAgain, let again = returnOf(candidate, metering: model, at: now) else {
            return .end
        }
        return .waitAgain(again)
    }

    // MARK: Deciding Again Across The Company

    /// What a due wait does when the login it waited for is still out: the whole boundary is
    /// tried again before the wait is filed again or ends, because hours later another login of
    /// the company may have room, or come back sooner than the one first chosen.
    enum Redecision: Equatable, Sendable {
        /// The conversation's own login has room again: continue where it is.
        case continueInPlace
        /// Another login of the company has room now: move there, then continue.
        case moveTo(AccountID)
        /// Everyone is still out: wait for whichever comes back first, the re-arm bound allowing.
        case waitAgain(Plan)
        /// Nothing has room and nothing known to wait for, or no re-arm is left.
        case end
    }

    /// The same order every automatic move keeps: the conversation's own login before a move,
    /// the boundary's pick among the others, then the first known return. Fail-closed on
    /// readings like the rest: a login with no settled reading has neither room nor a return.
    static func redecide(
        current: LimitEscapeRanking.Candidate,
        others: [LimitEscapeRanking.Candidate],
        pick: ProjectAccountPick,
        metering model: String?,
        mayWaitAgain: Bool,
        at now: Date = Date()
    ) -> Redecision {
        if LimitEscapeRanking.hasHeadroom(current, metering: model, at: now) {
            return .continueInPlace
        }
        if let best = LimitEscapeRanking.listed(others, pick: pick, metering: model, at: now) {
            return .moveTo(best.accountID)
        }
        guard mayWaitAgain,
              let plan = firstBack(current: current, others: others, metering: model, at: now)
        else { return .end }
        return .waitAgain(plan)
    }
}

// MARK: - Defaults

enum LimitRecoveryBoundaryDefaults {
    static let companyKind = "company"
    static let projectKind = "project"
    static let everyLoginKind = "every-login"
    static let listField = "list"
    static let companyField = "company"
}
