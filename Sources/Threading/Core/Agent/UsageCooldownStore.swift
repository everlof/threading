import Foundation

// MARK: - Usage Cooldown

/// A pause a usage endpoint asked for, in the form kept across launches: the moment before which
/// no request may run, and how many refusals in a row produced it, so the refusal that follows a
/// relaunch keeps doubling the wait instead of starting again from the first step.
struct UsageCooldown: Codable, Equatable, Sendable {
    let notBefore: Date
    let consecutiveRateLimits: Int
}

// MARK: - Usage Cooldown Ledger

/// Every account's standing pause, as one bounded value.
///
/// Keyed by the account's raw identifier — its provider and the login's stored name, never a
/// token or a path. Account cardinality comes from the filesystem, so the ledger keeps the latest
/// pauses of at most `UsageCooldownDefaults.maximumAccounts`, and forgets a refusal sequence once
/// it lies `sequenceMemory` past its deadline: a relaunch soon after a pause continues the
/// backoff, one long after it has no sequence left to continue.
struct UsageCooldownLedger: Codable, Equatable, Sendable {
    private(set) var cooldowns: [String: UsageCooldown] = [:]

    init() {}

    /// The pauses still worth keeping at `now`, latest deadlines first when there are too many.
    init(_ cooldowns: [AccountID: UsageCooldown], at now: Date) {
        let kept = cooldowns
            .filter { Self.isRetained($0.value, at: now) }
            .sorted { $0.value.notBefore > $1.value.notBefore }
            .prefix(UsageCooldownDefaults.maximumAccounts)
        // Two handles can spell one raw identifier (`.named("default")` and `.standard`); the
        // later pause is the one still owed.
        self.cooldowns = Dictionary(
            kept.map { ($0.key.rawValue, $0.value) },
            uniquingKeysWith: { $0.notBefore >= $1.notBefore ? $0 : $1 }
        )
    }

    /// The same pauses keyed by account again, less any that lapsed since they were written.
    func restored(at now: Date) -> [AccountID: UsageCooldown] {
        var restored: [AccountID: UsageCooldown] = [:]
        for (rawValue, cooldown) in cooldowns {
            guard let accountID = AccountID(rawValue: rawValue),
                  Self.isRetained(cooldown, at: now) else { continue }
            restored[accountID] = cooldown
        }
        return restored
    }

    func validate() throws {
        guard cooldowns.count <= UsageCooldownDefaults.maximumAccounts else {
            throw CocoaError(.coderInvalidValue)
        }
        for (rawValue, cooldown) in cooldowns {
            guard rawValue.utf8.count <= UsageCooldownDefaults.maximumIdentifierBytes,
                  AccountID(rawValue: rawValue) != nil,
                  cooldown.notBefore.timeIntervalSince1970.isFinite,
                  (1...UsageCooldownDefaults.maximumConsecutiveRateLimits)
                      .contains(cooldown.consecutiveRateLimits)
            else { throw CocoaError(.coderInvalidValue) }
        }
    }

    /// Kept until the sequence is `sequenceMemory` past its deadline, and only while the deadline
    /// is no further out than one refusal can set: a later one was not written by this schedule
    /// against the clock it is read with now, and would silence the account across relaunches.
    static func isRetained(_ cooldown: UsageCooldown, at now: Date) -> Bool {
        cooldown.notBefore > now.addingTimeInterval(-UsageCooldownDefaults.sequenceMemory)
            && cooldown.notBefore <= now.addingTimeInterval(UsageRetrySchedule.longestDelay)
    }
}

// MARK: - Usage Cooldown Store

/// Keeps the usage endpoints' pauses across launches, so quitting Threading is not a way to spend
/// a pause the server asked for. The defaults codec runs here, never on the main actor.
actor UsageCooldownStore {
    private let suiteName: String?
    private var persistence: RecoverableDefaultsStore<UsageCooldownLedger>?

    /// `suiteName` is for tests; the app keeps its pauses in `PreferenceStore`, which a hosted
    /// test redirects away from the developer's own defaults.
    init(suiteName: String? = nil) {
        self.suiteName = suiteName
    }

    /// The pauses still standing at `now`. A stored copy holding lapsed or excess entries is
    /// rewritten without them, so the blob never grows past what it still has to say.
    func load(at now: Date) -> [AccountID: UsageCooldown] {
        let store = persistenceStore()
        let stored = store.load(defaultValue: UsageCooldownLedger()) { try $0.validate() }.value
        let restored = stored.restored(at: now)
        let pruned = UsageCooldownLedger(restored, at: now)
        if pruned != stored { store.save(pruned) }
        return restored
    }

    func save(_ ledger: UsageCooldownLedger) {
        persistenceStore().save(ledger)
    }

    private func persistenceStore() -> RecoverableDefaultsStore<UsageCooldownLedger> {
        if let persistence { return persistence }
        let defaults = suiteName.flatMap(UserDefaults.init(suiteName:)) ?? PreferenceStore.shared
        let store = RecoverableDefaultsStore<UsageCooldownLedger>(
            defaults: defaults, key: UsageCooldownDefaults.ledgerKey,
            criticality: .rebuildableCache, sizePolicy: .compactMetadata
        )
        persistence = store
        return store
    }
}

// MARK: - Usage Cooldown Defaults

enum UsageCooldownDefaults {
    static let ledgerKey = "usageRateLimitCooldowns"

    /// Accounts come from the filesystem; the stored pauses are bounded however many there are.
    static let maximumAccounts = 128
    static let maximumIdentifierBytes = 512

    /// Past the refusal whose step reaches `rateLimitBackoffCap`, counting further changes no
    /// wait, so the count stops long before it could mean anything odd in storage.
    static let maximumConsecutiveRateLimits = 32

    /// How long past its deadline a refusal sequence is still continued after a relaunch.
    static let sequenceMemory = UsageDefaults.rateLimitBackoffCap

    /// The longest pause honoured from a server's own `Retry-After`. Past a day it is a broken
    /// header rather than a rate limit, and a pause now outlives relaunches.
    static let longestServerPause: TimeInterval = 24 * 60 * 60
}
