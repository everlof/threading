import Foundation

// MARK: - Limit Recovery Receipt

/// What an automatic recovery inside a company did while nobody was watching, for the recovery
/// ribbon (`limit-recovery.md`, "The recovery ribbon"): the move it made, or the login it waits
/// for when every login of the company is out.
///
/// A receipt rather than an offer. The standing refusal offers answers; once the company's own
/// rule has answered, the ribbon says what that answer was and offers nothing but putting the
/// sentence away. **In memory only**, like the offer it replaces: what survives a relaunch is the
/// hover line (`LimitSwitchRecord`) and the scheduled continuation itself.
struct LimitRecoveryReceipt: Equatable, Sendable {

    // MARK: - Types

    enum Kind: Equatable, Sendable {
        /// The conversation moved to another login of its company. `continued` once the word that
        /// carries it on was delivered, which a chat whose pane is not showing waits for.
        case moved(continued: Bool)
        /// Every login of the company is out: it waits for the first one back.
        case waits(until: Date)
    }

    // MARK: - Properties

    let sessionID: SessionID
    var kind: Kind
    let companyName: String
    /// The login the conversation left (a move) or is on (a wait).
    let fromName: String
    /// The login it moved to, or waits for, which may be its own.
    let toName: String
    /// The window that ran out, in its compact name, when known. Read only for a move.
    let windowName: String?

    // MARK: - Words

    /// The ribbon's sentence.
    func line(at now: Date = Date()) -> String {
        switch kind {
        case .moved(let continued):
            let moved: String
            if let windowName, !windowName.isEmpty {
                moved = L10n.format(
                    "Moved to %@ after %@ ran out of %@ usage.",
                    toName,
                    fromName,
                    windowName
                )
            } else {
                moved = L10n.format("Moved to %@ after %@ ran out of usage.", toName, fromName)
            }
            guard continued else { return moved }
            return moved + " " + L10n.string("Continued on its own.")

        case .waits(let until):
            return L10n.format("Every %@ login is out.", companyName)
                + " "
                + L10n.format(
                    "Waits for %@ at %@.",
                    toName,
                    UsageFormat.glanceMoment(until, from: now)
                )
        }
    }
}

// MARK: - What A Move Leaves Behind

/// The login a limit-driven move leaves, captured before it runs: the move rewrites the
/// session's login, after which nothing can say where it came from or what had run out there.
struct LimitSwitchDeparture: Equatable, Sendable {

    // MARK: - Properties

    let from: AccountID
    let fromName: String
    /// The company holding the login it leaves, switching or not.
    let company: Company?
    /// The usage that ran out on it, as the receipt names it (`Fable`, else `5h` or `7d`).
    let windowName: String?

    // MARK: - Capturing

    /// Reads the session's login, its company and its stopping window from what is cached: the
    /// refusal has already said the login is out, so no fetch is spent on naming it.
    @MainActor
    static func capture(
        for session: AgentSession,
        model: String?,
        companies: ProjectDefaultAccounts.Companies = .live,
        now: Date = Date()
    ) -> LimitSwitchDeparture? {
        guard let account = AgentAccountDiscovery.account(
            for: session.kind,
            handle: session.accountHandle
        ) else { return nil }
        let window = AccountUsageService.shared.usage(for: account)?
            .bindingWindow(at: now, metering: model)
        return LimitSwitchDeparture(
            from: account.id,
            fromName: AccountName.display(for: account),
            company: companies.holding(account.id),
            windowName: window.map(usageName(of:))
        )
    }

    /// The name a sentence gives a window's usage: the model it meters when it meters one, which
    /// is what ran out for a conversation on that model, else the window's own short name.
    static func usageName(of window: AccountUsage.Window) -> String {
        guard let scope = window.scopeName, !scope.isEmpty else { return window.compactName }
        return scope
    }

    /// The record the hover card keeps for this move.
    func record(to destination: AccountID, at date: Date = Date()) -> LimitSwitchRecord {
        LimitSwitchRecord(
            from: from,
            to: destination,
            at: date,
            windowName: windowName,
            companyID: company?.id
        )
    }

    /// The ribbon's receipt for an automatic move out of a company login. Nil outside a company:
    /// there the ribbon keeps saying what it always said, which is nothing once the move is filed.
    func movedReceipt(sessionID: SessionID, toName: String) -> LimitRecoveryReceipt? {
        guard let company else { return nil }
        return LimitRecoveryReceipt(
            sessionID: sessionID,
            kind: .moved(continued: false),
            companyName: company.name,
            fromName: fromName,
            toName: toName,
            windowName: windowName
        )
    }
}

// MARK: - The Hover Line

extension LimitSwitchRecord {

    /// The chat row's hover line for the last switch: where it switched from, and when. One
    /// short line, like every other row on the card; the ribbon said what had run out at the time.
    ///
    /// `name` resolves a login to the name every list uses for it; it is a parameter so the
    /// wording is asserted without discovery.
    func hoverLine(
        name: (AccountID) -> String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let when = Self.moment(at, now: now, calendar: calendar)
        return calendar.isDate(at, inSameDayAs: now)
            ? L10n.format("Switched from %@ at %@", name(from), when)
            : L10n.format("Switched from %@ on %@", name(from), when)
    }

    /// The time alone on the same day, else the day and the time, both in the Mac's own form.
    static func moment(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        if calendar.isDate(date, inSameDayAs: now) {
            formatter.timeStyle = .short
            formatter.dateStyle = .none
        } else {
            formatter.setLocalizedDateFormatFromTemplate(LimitSwitchRecordDefaults.dayAndTimeTemplate)
        }
        return formatter.string(from: date)
    }
}

extension LimitSwitchRecordDefaults {
    /// Month, day and the locale's own hour cycle: "Dec 8, 14:32" here, "8 dec. 14:32" in Swedish.
    static let dayAndTimeTemplate = "MMMdjmm"
}
