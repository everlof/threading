import Foundation

/// A project's glanceable metrics finished, or one of its cached readings changed.
struct ProjectStatsDidChange: AppEvent {
    static let name = Notification.Name("projectStatsDidChange")
    let projectID: ProjectID
}

/// The transcript usage report was rebuilt.
struct TranscriptUsageDidChange: AppEvent {
    static let name = Notification.Name("transcriptUsageDidChange")
}

/// One session's parent/child projection changed after a usage scan or live child update.
struct SessionUsageDidChange: AppEvent {
    static let name = Notification.Name("sessionUsageDidChange")
    let sessionID: SessionID
}

/// A usage scan moved. Separate from `TranscriptUsageDidChange` because this arrives many times
/// for one report and only the dashboard's own placeholder is interested: a listener that rebuilt
/// a page from it would rebuild that page for every tick of a progress bar.
struct TranscriptUsageScanProgressDidChange: AppEvent {
    static let name = Notification.Name("transcriptUsageScanProgressDidChange")
}

struct AccountUsageDidChange: AppEvent {
    static let name = Notification.Name("ThreadingAccountUsageDidChange")
    let accountID: AccountID
}

struct UsageResetNotificationOpened: AppEvent {
    static let name = Notification.Name("ThreadingUsageResetNotificationOpened")
    let accountID: AccountID
}

struct UsageLimitHistoryDidChange: AppEvent {
    static let name = Notification.Name.usageLimitHistoryDidChange
    /// Newly observed material reset evidence for exact-window curfews. This can include an
    /// uncredited Codex provider clear that the historical dashboard deliberately declines to
    /// retain. Ordinary samples, seed recovery and deletion publish an empty list so
    /// high-frequency observers can remain O(changed) rather than rescanning the journal.
    let resetEvents: [UsageLimitResetEvent]

    init(resetEvents: [UsageLimitResetEvent] = []) {
        self.resetEvents = resetEvents
    }
}

/// A user-authored limit was added, edited or removed, app-wide or on one account — the signal
/// the settings page and the alert center re-evaluate on, since a rule created now must be able
/// to speak before the next reading arrives.
struct CustomLimitsDidChange: AppEvent {
    static let name = Notification.Name("ThreadingCustomLimitsDidChange")
}

/// One of the user's account thresholds crossed and was durably entered in the fired ledger.
struct CustomLimitDidFire: AppEvent {
    static let name = Notification.Name("ThreadingCustomLimitDidFire")
    let accountID: AccountID
}

/// The usage-window poke's schedule was edited.
struct UsageWindowScheduleDidChange: AppEvent {
    static let name = Notification.Name("ThreadingUsageWindowScheduleDidChange")
}

/// A poke fired, failed, or the standing reason it is holding changed — the signal the settings
/// page refreshes those accounts and its bounded ledger from. The identities are payload rather
/// than an invitation to rediscover every account and redraw the whole page.
struct UsageWindowPokeDidChange: AppEvent {
    static let name = Notification.Name("ThreadingUsageWindowPokeDidChange")
    let accountIDs: Set<AccountID>
}
