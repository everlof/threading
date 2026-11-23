import Foundation

/// When the transcript usage index is rebuilt, and for whom.
///
/// A rebuild re-totals every record the index holds, so its cost follows the whole history rather
/// than the turn that asked for it. On the developer machine on 2026-11-16 one took nine to
/// thirteen seconds over 365,000 records, and eight ran in twelve minutes: every turn any agent
/// finished forced one, whether or not anybody could see the receipt it refreshed. Only a receipt
/// on screen needs a finished turn in it at once, so a turn now only notes a change, and a rebuild
/// is owed to:
///
/// - a receipt someone can see, now or when it is next shown, whose session finished a turn no
///   completed rebuild covers. These are served one at a time, never dropped, and spaced
///   `spacing` from the previous rebuild, so a session turning quickly cannot keep a core busy;
/// - any other reader once the report is older than `staleAfter`, or older than
///   `rebuildAfterChangeAge` with a change it does not cover.
///
/// Changes are numbered rather than timed: a rebuild covers every change noted before it began,
/// whatever the clocks say. Pure, so the schedule is tested without scanning anything.
struct UsageIndexSchedule {
    enum FollowUp: Equatable {
        case none
        case now
        case at(Date)
    }

    let spacing: TimeInterval
    let staleAfter: TimeInterval
    let rebuildAfterChangeAge: TimeInterval

    /// The newest change noted, and the newest one a completed rebuild covers.
    private(set) var latestChange: UInt64 = 0
    private(set) var indexedChange: UInt64 = 0
    /// The newest change a receipt waits for.
    private var requestedChange: UInt64 = 0
    /// What the running rebuild will cover, while one runs.
    private var runningChange: UInt64?
    private var lastFinishedAt: Date?

    init(
        spacing: TimeInterval = UsageReportDefaults.receiptRebuildSpacing,
        staleAfter: TimeInterval = UsageReportDefaults.staleAfter,
        rebuildAfterChangeAge: TimeInterval = UsageReportDefaults.rebuildAfterChangeAge
    ) {
        self.spacing = spacing
        self.staleAfter = staleAfter
        self.rebuildAfterChangeAge = rebuildAfterChangeAge
    }

    /// Notes a change to the transcripts and returns its number.
    mutating func noteChange() -> UInt64 {
        latestChange += 1
        return latestChange
    }

    func isIndexed(_ change: UInt64) -> Bool {
        change <= indexedChange
    }

    /// Whether a reader waiting on no particular change should rebuild a report built at `builtAt`.
    func needsRebuild(builtAt: Date?, now: Date) -> Bool {
        guard let builtAt else { return true }
        let age = now.timeIntervalSince(builtAt)
        if age >= staleAfter { return true }
        return latestChange > indexedChange && age >= rebuildAfterChangeAge
    }

    /// Records that a receipt waits for `change`, and says when to rebuild for it.
    mutating func request(_ change: UInt64, now: Date) -> FollowUp {
        requestedChange = max(requestedChange, change)
        return followUp(now: now)
    }

    /// When the rebuild a waiting receipt is owed may start: never beside a running one, which
    /// is asked again when it ends, and not sooner than `spacing` after the last one ended.
    func followUp(now: Date) -> FollowUp {
        guard requestedChange > indexedChange, runningChange == nil else { return .none }
        guard let lastFinishedAt else { return .now }
        let due = lastFinishedAt.addingTimeInterval(spacing)
        return due <= now ? .now : .at(due)
    }

    mutating func began() {
        runningChange = latestChange
    }

    /// Ends the running rebuild and says when the next one is owed.
    mutating func finished(at now: Date) -> FollowUp {
        if let runningChange {
            indexedChange = max(indexedChange, runningChange)
        }
        runningChange = nil
        lastFinishedAt = now
        return followUp(now: now)
    }
}
