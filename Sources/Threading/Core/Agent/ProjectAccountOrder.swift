import Foundation

/// Chooses which of a project's listed logins a new chat starts on: the first one that is not
/// out of usage, or — for a project that reads its list as a pool — the one with the most room.
///
/// Pure, so the rule can be read and tested without a home directory, a usage service or a
/// store. `ProjectDefaultAccounts` gathers the live inputs.
///
/// **The user's order outranks how much is known about each login.** A login is skipped only on
/// positive evidence that it is out, which is deliberately the opposite of `LimitEscapeRanking`:
///
/// - **A stale reading can prove exhaustion, never headroom.** Usage only grows inside a window,
///   so an old 95% is still at least 95%, while an old 40% may be anything now. Stale-and-high
///   is therefore `spent`, and stale-and-low is `unverified`.
/// - **Unknown is pickable, but never shown as room.** A new chat moves no transcript and is on
///   screen before it is sent; if the provider does refuse it, the project's limit recovery takes
///   over. Skipping the user's first choice because nothing had fetched its reading yet would be
///   the commoner failure, since nothing polls a login that is not on screen.
///
/// **Most room ranks what is known and keeps the order for the rest.** Only a `usable` login has a
/// room to compare — a stale reading's room is the one thing it cannot prove — so known room comes
/// first, furthest behind its burn first; logins whose usage is unknown follow in list order, and
/// the list breaks ties. The measure is `LimitEscapeRanking`'s pace deficit, so "most room" means
/// the same thing when a chat starts as when a refused one is moved.
///
/// The move of a conversation that already exists stays fail-closed, in `LimitEscapeRanking`.
enum ProjectAccountOrder {

    // MARK: - Types

    /// Whether a listed login is there to be chosen at all.
    enum Presence: Equatable, Sendable {
        case enabled
        /// Switched off in Settings ▸ Accounts: withdrawn from new work.
        case disabled
        /// Removed from Threading in Settings ▸ Accounts. Kept in the list, as a switched-off login
        /// is, so putting it back restores the list as it was.
        case removed
        /// No longer discovered — its folder was removed or renamed.
        case missing
    }

    /// Why a listed login counts as out.
    enum SpentCause: Equatable, Sendable {
        /// The provider's own window is at the line.
        case provider
        /// A line the user drew is, while the provider's window still has room.
        case ownLimit
    }

    /// What one listed login looks like right now.
    enum State: Equatable, Sendable {
        /// A current reading shows room on every window that meters the model.
        case usable
        /// Present and enabled, with nothing that proves it out: no reading, a failed or stale
        /// one below the line, a window whose reset has passed, or a hold that cannot see.
        case unverified
        /// Proven out. `until` is when the last of its spent windows resets, when known.
        case spent(until: Date?, cause: SpentCause)
        /// Not a login a new chat can start on.
        case unavailable(Presence)

        /// Whether the order may stop here.
        var isPickable: Bool {
            switch self {
            case .usable, .unverified: true
            case .spent, .unavailable: false
            }
        }
    }

    /// One listed login and the facts its state is decided from.
    struct Candidate: Equatable {
        let accountID: AccountID
        let presence: Presence
        let reading: AccountUsageReading
        /// The rules in force on this login (`CustomLimitSettings.rules(for:)`).
        let limits: [CustomLimit]
        /// The model a chat started on this login would run on, which decides which scoped
        /// windows meter it.
        let model: String?

        init(
            accountID: AccountID,
            presence: Presence,
            reading: AccountUsageReading,
            limits: [CustomLimit] = [],
            model: String? = nil
        ) {
            self.accountID = accountID
            self.presence = presence
            self.reading = reading
            self.limits = limits
            self.model = model
        }
    }

    /// A listed login with its state, in list order.
    struct Entry: Equatable {
        let accountID: AccountID
        let state: State
    }

    /// The answer for one draft.
    struct Resolution: Equatable {
        /// Every candidate considered, in list order.
        let entries: [Entry]
        /// The login to start on, or nil when nothing listed is available at all.
        let chosen: AccountID?
        /// How the list was read to reach `chosen`.
        var pick: ProjectAccountPick = .inOrder
        /// Whose logins these are. Set by whoever gathered the list; the order itself never reads it.
        var source: ProjectAccountListSource = .project

        /// The chosen login's state.
        var chosenState: State? {
            guard let chosen else { return nil }
            return entries.first { $0.accountID == chosen }?.state
        }

        /// True when every available listed login is out, so the choice is the one that comes
        /// back soonest rather than one that has room.
        var isEverythingSpent: Bool {
            guard case .spent = chosenState else { return false }
            return true
        }

        /// The listed logins that were passed over because they could not start a chat, for the
        /// sentence that says why: those ahead of the chosen one in order, or every one in a pool,
        /// where the whole list was looked at.
        var skipped: [Entry] {
            guard let chosen,
                  let index = entries.firstIndex(where: { $0.accountID == chosen }) else {
                return entries
            }
            switch pick {
            case .inOrder: return Array(entries[..<index])
            case .mostRoom: return entries.filter { !$0.state.isPickable }
            }
        }

        /// Whether the chosen login won on known room rather than on its place in the list.
        var choseOnRoom: Bool {
            pick == .mostRoom && chosenState == .usable
        }
    }

    // MARK: - Public Methods

    static func normalized(_ accounts: [AccountID]?) -> [AccountID]? {
        ProjectAccountList.normalized(accounts)
    }

    /// The listed logins of one runtime, in list order — or all of them when `runtime` is nil.
    static func entries(_ list: [AccountID], for runtime: AgentKind?) -> [AccountID] {
        guard let runtime else { return list }
        return list.filter { $0.provider == runtime }
    }

    /// What one login looks like right now. See the type's notes for the asymmetry.
    static func state(of candidate: Candidate, at now: Date = Date()) -> State {
        guard candidate.accountID.provider.supportsAccounts else {
            return .unavailable(.missing)
        }
        guard candidate.presence == .enabled else {
            return .unavailable(candidate.presence)
        }

        let usage = candidate.reading.usage
        let hold = CustomLimitBounds.hold(on: usage, in: candidate.limits, at: now)

        var spentUntil: [Date?] = []
        var cause = SpentCause.provider
        let windows = usage?.windows(metering: candidate.model) ?? []
        for window in windows {
            guard !window.isExpired(at: now), let fraction = window.fraction else { continue }
            let bound = CustomLimitBounds.effectiveBound(
                on: window.id,
                in: candidate.limits,
                window: window,
                at: now
            )
            let consumed = CustomLimitBounds.consumedOfBound(fraction: fraction, bound: bound)
            guard consumed >= ProjectAccountDefaults.spentFraction else { continue }
            spentUntil.append(window.resetsAt)
            if fraction < ProjectAccountDefaults.spentFraction { cause = .ownLimit }
        }

        if case .overLine(let rule, _) = hold {
            let window = usage?.allWindows.first { $0.id == rule.windowID }
            spentUntil.append(window?.resetsAt)
            if spentUntil.count == 1 { cause = .ownLimit }
        }

        if !spentUntil.isEmpty {
            return .spent(until: latest(spentUntil), cause: cause)
        }

        guard case .current = candidate.reading,
              hold == .clear,
              !windows.isEmpty,
              windows.allSatisfy({ !$0.isExpired(at: now) && $0.fraction != nil }) else {
            return .unverified
        }
        return .usable
    }

    /// How much room a login has: the pace deficit of its tightest window metering the model,
    /// against the line that applies. Nil unless every one of those windows has a live number,
    /// which is what `usable` already requires.
    static func room(of candidate: Candidate, at now: Date = Date()) -> Double? {
        guard let usage = candidate.reading.usage else { return nil }
        let windows = usage.windows(metering: candidate.model)
        guard !windows.isEmpty else { return nil }

        var tightest: Double?
        for window in windows {
            guard !window.isExpired(at: now), let fraction = window.fraction else { return nil }
            let bound = CustomLimitBounds.effectiveBound(
                on: window.id,
                in: candidate.limits,
                window: window,
                at: now
            )
            let deficit = window.paceDeficit(fraction: fraction, bound: bound, at: now)
            tightest = min(tightest ?? deficit, deficit)
        }
        return tightest
    }

    /// The pickable login `pick` names; when every available one is out, the one that comes back
    /// soonest, ties going to the list; nil when nothing listed is available.
    static func resolve(
        _ candidates: [Candidate],
        pick: ProjectAccountPick = .inOrder,
        at now: Date = Date()
    ) -> Resolution {
        let entries = candidates.map { Entry(accountID: $0.accountID, state: state(of: $0, at: now)) }

        if let index = pickableIndex(entries, candidates: candidates, pick: pick, at: now) {
            return Resolution(entries: entries, chosen: entries[index].accountID, pick: pick)
        }

        var soonest: (accountID: AccountID, until: Date)?
        for entry in entries {
            guard case .spent(let until, _) = entry.state else { continue }
            let comesBack = until ?? .distantFuture
            if let standing = soonest, standing.until <= comesBack { continue }
            soonest = (entry.accountID, comesBack)
        }
        return Resolution(entries: entries, chosen: soonest?.accountID, pick: pick)
    }

    /// A list that may name several runtimes, read for new work that named no runtime of its own:
    /// a company's logins standing in for a project's list, or chosen for a subagent
    /// (`companies.md` D12).
    ///
    /// Unlike a project's own mixed list, which chooses the runtime by its order, this keeps
    /// `runtime` (the one the app's rule, or the parent, already chose) and reads only its logins.
    /// With `mayChangeRuntime` (the company's *Start new work on another agent*) it reads the
    /// other runtimes' logins too, but only once every available login of `runtime` is proven
    /// spent: unknown keeps its place here as everywhere in this type, so an unread login never
    /// hands the work to another agent. When none of theirs can start a chat either, the work
    /// stays on `runtime`'s login that comes back first, since another agent would gain nothing.
    ///
    /// Moving on lists `runtime`'s entries first, so `skipped` names the spent logins the work
    /// moved away from. Nil when the list names no login of `runtime`: nothing proves that runtime
    /// spent, so the caller keeps its own rule.
    static func resolve(
        _ candidates: [Candidate],
        runtime: AgentKind,
        mayChangeRuntime: Bool,
        pick: ProjectAccountPick = .inOrder,
        at now: Date = Date()
    ) -> Resolution? {
        let own = candidates.filter { $0.accountID.provider == runtime }
        guard !own.isEmpty else { return nil }
        let first = resolve(own, pick: pick, at: now)
        guard mayChangeRuntime, first.isEverythingSpent else { return first }

        let others = candidates.filter { $0.accountID.provider != runtime }
        guard !others.isEmpty else { return first }
        let second = resolve(others, pick: pick, at: now)
        guard second.chosenState?.isPickable == true else { return first }
        return Resolution(entries: first.entries + second.entries, chosen: second.chosen, pick: pick)
    }

    /// The login a send should move to instead of `current`, or nil to keep it.
    ///
    /// Only positive evidence moves a send: `current` must be `spent`, and the replacement must
    /// be pickable — the next in order, or the roomiest in a pool. The pick changes *where* a send
    /// goes, never *whether* it moves. The candidates are expected to be one runtime's, because a
    /// send that changed runtime would carry a model, an effort and a surface chosen for another
    /// agent.
    static func substitute(
        for current: Candidate,
        among candidates: [Candidate],
        pick: ProjectAccountPick = .inOrder,
        at now: Date = Date()
    ) -> Entry? {
        guard case .spent = state(of: current, at: now) else { return nil }
        let others = candidates.filter {
            $0.accountID != current.accountID && $0.accountID.provider == current.accountID.provider
        }
        let entries = others.map { Entry(accountID: $0.accountID, state: state(of: $0, at: now)) }
        return pickableIndex(entries, candidates: others, pick: pick, at: now).map { entries[$0] }
    }

    // MARK: - Private Methods

    /// Which pickable entry `pick` names, or nil when none is pickable. `entries` and
    /// `candidates` run in step.
    private static func pickableIndex(
        _ entries: [Entry],
        candidates: [Candidate],
        pick: ProjectAccountPick,
        at now: Date
    ) -> Int? {
        let firstPickable = entries.firstIndex { $0.state.isPickable }
        guard pick == .mostRoom else { return firstPickable }

        var roomiest: (index: Int, room: Double)?
        for (index, entry) in entries.enumerated() where entry.state == .usable {
            guard let room = room(of: candidates[index], at: now) else { continue }
            if let standing = roomiest, standing.room >= room { continue }
            roomiest = (index, room)
        }
        return roomiest?.index ?? firstPickable
    }

    /// When a login whose spent windows each reset at their own time comes back: the latest of
    /// them, or unknown when any one of them does not say.
    private static func latest(_ dates: [Date?]) -> Date? {
        var latest: Date?
        for date in dates {
            guard let date else { return nil }
            latest = max(latest ?? date, date)
        }
        return latest
    }
}
