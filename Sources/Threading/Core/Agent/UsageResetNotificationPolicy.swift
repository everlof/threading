import CryptoKit
import Foundation

struct UsageResetNotificationSettings: Sendable {
    var banked = true
    var windows = true
    var minimumPercent = 0
}

struct UsageResetNotificationSnapshot: Sendable {
    let accountID: String
    let accountName: String
    let providerName: String
    let usage: AccountUsage
}

struct UsageResetNotificationPlan: Equatable, Sendable {
    let id: String
    let accountID: String
    let title: String
    let subtitle: String
    let body: String
    /// Nil means a newly observed banked reset; a date is a provider's scheduled window reset.
    let fireAt: Date?
}

/// Value-only bookkeeping, evaluated and encoded by the notification worker, never on main.
/// First observations establish a baseline. Unknown inventory never becomes a zero baseline.
struct UsageResetNotificationLedger: Codable {
    struct Grant: Codable {
        let remaining: Int
        let expiresAt: Date?
    }

    struct Inventory: Codable {
        let observedAt: Date
        let count: Int
        let grants: [String: Grant]
        let complete: Bool

        func count(at now: Date) -> Int {
            let expired = grants.values.reduce(0) { total, grant in
                total + ((grant.expiresAt.map { $0 <= now } ?? false) ? grant.remaining : 0)
            }
            return max(0, count - expired)
        }
    }

    struct Window: Codable {
        let id: String
        let name: String
        let percent: Int
        let resetsAt: Date
    }

    struct Account: Codable {
        var name: String
        var provider: String
        var observedAt: Date
        var inventory: Inventory?
        var windows: [Window]
    }

    private(set) var accounts: [String: Account] = [:]

    mutating func retainAccounts(_ ids: Set<String>) {
        accounts = accounts.filter { ids.contains($0.key) }
    }

    func validate() throws {
        guard accounts.count <= UsageResetNotificationDefaults.maximumAccounts else {
            throw CocoaError(.coderInvalidValue)
        }
        for (id, account) in accounts {
            guard id.utf8.count <= 512, account.name.utf8.count <= 163,
                  account.provider.utf8.count <= 163,
                  account.observedAt.timeIntervalSince1970.isFinite,
                  account.windows.count <= UsageResetNotificationDefaults.maximumWindows,
                  account.windows.allSatisfy({
                      $0.id.count == 24 && $0.name.utf8.count <= 163
                          && (0...100).contains($0.percent) && $0.resetsAt.timeIntervalSince1970.isFinite
                  }) else { throw CocoaError(.coderInvalidValue) }
            guard let inventory = account.inventory else { continue }
            guard inventory.observedAt.timeIntervalSince1970.isFinite,
                  (0...(UsageResetDefaults.maximumUsesPerGrant * UsageResetDefaults.maximumGrants)).contains(inventory.count),
                  inventory.grants.count <= UsageResetDefaults.maximumGrants,
                  inventory.grants.allSatisfy({
                      $0.key.count == 24 && (1...UsageResetDefaults.maximumUsesPerGrant).contains($0.value.remaining)
                          && ($0.value.expiresAt?.timeIntervalSince1970.isFinite ?? true)
                  }) else { throw CocoaError(.coderInvalidValue) }
        }
    }

    mutating func observe(
        _ snapshot: UsageResetNotificationSnapshot,
        settings: UsageResetNotificationSettings,
        now: Date
    ) -> UsageResetNotificationPlan? {
        let usage = snapshot.usage
        guard snapshot.accountID.utf8.count <= 512,
              usage.observedAt <= now.addingTimeInterval(60),
              accounts[snapshot.accountID] != nil
                || accounts.count < UsageResetNotificationDefaults.maximumAccounts else { return nil }
        var account = accounts[snapshot.accountID] ?? Account(
            name: "", provider: "", observedAt: .distantPast, inventory: nil, windows: []
        )
        account.name = Self.boundedText(snapshot.accountName)
        account.provider = Self.boundedText(snapshot.providerName)
        if usage.observedAt >= account.observedAt {
            account.observedAt = usage.observedAt
            let limit = UsageResetNotificationDefaults.maximumWindows
            account.windows = (Array(usage.windows.prefix(limit)) + usage.modelWindows.prefix(limit)).prefix(limit)
                .compactMap { window in
                    guard window.id.utf8.count <= 512,
                          let fraction = window.fraction, fraction.isFinite, fraction > 0,
                          let reset = window.resetsAt, reset > now,
                          reset.timeIntervalSince(now) <= 90 * 24 * 60 * 60 else { return nil }
                    return Window(
                        id: Self.fingerprint(window.id),
                        name: Self.boundedText(window.label),
                        percent: Int((min(1, fraction) * 100).rounded()), resetsAt: reset
                    )
                }
        }

        var arrival: UsageResetNotificationPlan?
        // A cached profile can be days old. Only fresh API inventory can establish an arrival.
        if usage.source == .api,
           now.timeIntervalSince(usage.observedAt) <= UsageResetNotificationDefaults.maximumInventoryAge,
           usage.observedAt > (account.inventory?.observedAt ?? .distantPast),
           let inventory = Self.inventory(usage, now: now) {
            if let previous = account.inventory {
                let gained = Self.gained(from: previous, to: inventory, now: now)
                if settings.banked, gained > 0 {
                    arrival = UsageResetNotificationPlan(
                        id: UsageResetNotificationDefaults.bankedPrefix
                            + Self.fingerprint(snapshot.accountID + "|\(usage.observedAt.timeIntervalSince1970)"),
                        accountID: snapshot.accountID, title: account.name,
                        subtitle: account.provider,
                        body: gained == 1
                            ? L10n.format("1 new banked reset. %lld available.", inventory.count)
                            : L10n.format("%lld new banked resets. %lld available.", gained, inventory.count),
                        fireAt: nil
                    )
                }
            }
            // Keep tracking while disabled, so enabling cannot replay arrivals already seen.
            account.inventory = inventory
        }
        accounts[snapshot.accountID] = account
        return arrival
    }

    func scheduled(settings: UsageResetNotificationSettings, now: Date) -> [UsageResetNotificationPlan] {
        guard settings.windows else { return [] }
        return accounts.flatMap { accountID, account in
            account.windows.compactMap { window -> UsageResetNotificationPlan? in
                guard window.percent >= settings.minimumPercent, window.resetsAt > now,
                      window.resetsAt.timeIntervalSince(now) <= 90 * 24 * 60 * 60 else { return nil }
                let minute = Int(window.resetsAt.timeIntervalSince1970 / 60)
                return UsageResetNotificationPlan(
                    id: UsageResetNotificationDefaults.windowPrefix
                        + Self.fingerprint("\(accountID)|\(window.id)|\(minute)"),
                    accountID: accountID, title: account.name,
                    subtitle: account.provider,
                    body: L10n.format("The %@ window was at %lld%%. Its scheduled reset has arrived.", window.name, window.percent),
                    fireAt: window.resetsAt
                )
            }
        }.sorted {
            if $0.fireAt == $1.fireAt { return $0.id < $1.id }
            return ($0.fireAt ?? .distantFuture) < ($1.fireAt ?? .distantFuture)
        }.prefix(UsageResetNotificationDefaults.maximumPendingWindows).map { $0 }
    }

    private static func inventory(_ usage: AccountUsage, now: Date) -> Inventory? {
        guard let count = usage.bankedResetCount(at: now),
              count <= UsageResetDefaults.maximumUsesPerGrant * UsageResetDefaults.maximumGrants else { return nil }
        var grants: [String: Grant] = [:]
        for credit in usage.resetCreditDetails where credit.isAvailable(at: now) {
            guard credit.remainingCount <= UsageResetDefaults.maximumUsesPerGrant else { return nil }
            let key = fingerprint(credit.id)
            guard grants[key] == nil else { return nil }
            grants[key] = Grant(remaining: credit.remainingCount, expiresAt: credit.expiresAt)
        }
        let detailedCount = grants.values.reduce(0) { $0 + $1.remaining }
        guard detailedCount <= count else { return nil }
        return Inventory(
            observedAt: usage.observedAt, count: count, grants: grants,
            complete: detailedCount == count
        )
    }

    private static func gained(from old: Inventory, to new: Inventory, now: Date) -> Int {
        if old.complete, new.complete {
            // A spent full reset and a new Fable reset can leave the total unchanged.
            return new.grants.reduce(0) { total, entry in
                let previous = old.grants[entry.key]?.remaining ?? 0
                return total + max(0, entry.value.remaining - previous)
            }
        }
        return max(0, new.count - old.count(at: now))
    }

    static func fingerprint(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private static func boundedText(_ value: String) -> String {
        String(decoding: value.utf8.prefix(UsageResetDefaults.maximumTextLength), as: UTF8.self)
    }
}

enum UsageResetNotificationDefaults {
    static let maximumAccounts = 64
    static let maximumWindows = 16
    static let maximumPendingWindows = 64
    static let maximumInventoryAge: TimeInterval = 5 * 60
    /// The idle check for every enabled account. Three times the visible surfaces' own
    /// `UsageDefaults.refreshInterval`: the usage endpoint is shared with Claude Code and every
    /// other usage tool on the machine, and their combined polling is what saturates it. Only
    /// discovering a newly banked reset waits on this; a window's scheduled alert is handed to
    /// macOS with its absolute time, and the account being used still refreshes on its turns
    /// and on the pill's own cadence.
    static let refreshInterval: TimeInterval = 15 * 60
    static let windowPrefix = "codes.threading.usage-reset.window."
    static let bankedPrefix = "codes.threading.usage-reset.banked."
    static let accountKey = "usageResetAccountID"
    static let threadIdentifier = "codes.threading.usage-resets"
    static let ledgerKey = "usageResetNotificationLedger"
}
