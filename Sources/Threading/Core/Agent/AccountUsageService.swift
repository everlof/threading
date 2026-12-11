import Foundation

// MARK: - Usage Fetch Error

enum UsageFetchError: Error, Equatable, Sendable {
    case noCredential(String)
    case tokenExpired
    /// The usage endpoint itself said "too fast". Carries its `Retry-After` when one was
    /// sent, so the service can wait exactly as long as it was told to.
    case rateLimited(retryAfter: TimeInterval?)
    case http(status: Int)
    case network(String)
    case decoding

    /// One line for the pill's tooltip. Recovery is always "let the CLI sort it out":
    /// Threading only ever reads the tokens the official CLIs maintain, so a stale login is
    /// theirs to refresh.
    var message: String {
        switch self {
        case .noCredential(let detail):
            return detail
        case .tokenExpired:
            return "The account's login has expired. Run the CLI to refresh it."
        case .rateLimited:
            return "The usage service asked for a pause. Trying again later."
        case .http(let status):
            return "The usage service answered with status \(status)."
        case .network(let detail):
            return "Usage could not be fetched: \(detail)"
        case .decoding:
            return "The usage response was not in a recognized shape."
        }
    }
}

// MARK: - Cached Reading

/// The result currently known for one account.
///
/// The last good value deliberately survives a failed refresh, but that is not the same state
/// as either a fresh value or a first fetch that failed. Naming all four states keeps consumers
/// from reconstructing them from two independent optionals.
enum AccountUsageReading: Equatable {
    case notFetched
    case current(AccountUsage)
    case stale(AccountUsage, error: UsageFetchError)
    case failed(UsageFetchError)

    var usage: AccountUsage? {
        switch self {
        case .notFetched, .failed: nil
        case .current(let usage), .stale(let usage, _): usage
        }
    }

    var error: UsageFetchError? {
        switch self {
        case .notFetched, .current: nil
        case .stale(_, let error), .failed(let error): error
        }
    }

    var hasResult: Bool {
        if case .notFetched = self { return false }
        return true
    }

    /// The reading after one fetch. A success is reconciled with the reading it replaces
    /// (`AccountUsage.reconciled`), so a model-scoped window never trades newer evidence for
    /// older: every surface, ranking and pick reads this one value, which is why the rule lives
    /// here rather than in any of them.
    func recording(
        _ result: Result<AccountUsage, UsageFetchError>
    ) -> AccountUsageReading {
        switch result {
        case .success(let usage):
            return .current(usage.reconciled(after: self.usage))
        case .failure(let error):
            guard let usage else { return .failed(error) }
            return .stale(usage, error: error)
        }
    }
}

// MARK: - Account Usage Service

/// Fetches and caches rate-limit usage per agent account.
///
/// The design follows `~/repo/claudex`: read whatever short-lived access token the official
/// CLI already keeps, use it read-only, and when it is stale say so rather than refreshing
/// it — the CLI owns the login. A decision that needs a fresh figure asks the CLI itself to
/// renew it (`refreshForDecision`). On-disk tokens are read freely; the Keychain only with the
/// user's standing opt-in (`readsClaudeLoginFromKeychain`), and never with a prompt — see
/// `ClaudeKeychainCredentials` for both halves of that promise.
///
/// Refreshes are paced from three directions so the usage endpoints are never hammered:
/// a per-account floor however eagerly the UI asks, a `notBefore` the endpoint itself sets
/// through 429/`Retry-After` (which even `force` respects — a user clicking refresh must not
/// be a way to spend a rate limit faster), and an event-driven path that asks *when a turn
/// ends*, which is the only moment the numbers actually move. The last is what CodexBar calls
/// agent-aware refresh, done with certainty instead of guesswork: Threading is told about the
/// turn boundary rather than inferring one.
///
/// The shared service keeps each `notBefore` and its refusal count in `UsageCooldownStore`, and
/// admits no provider read until they are back after a launch: a relaunch must not be the one
/// request a pause the server asked for did not cover.
///
/// State is touched only on the main queue, like everything else stateful in the app.
/// Fetches run detached and hop back to publish.
@MainActor
final class AccountUsageService {

    typealias Fetcher = @Sendable (AgentAccount) async throws -> AccountUsage

    /// Asks a login's own CLI to renew it and reports whether the CLI finished
    /// (`AccountUsageRenewal`). Injected so a test can stand in for the CLI.
    typealias Renewer = @Sendable (AgentAccount) async -> Bool

    // MARK: - Properties

    static let shared = AccountUsageService(cooldownStore: UsageCooldownStore())

    /// A cached reading beside its bookkeeping. A failed fetch keeps the last good value —
    /// stale usage beside an error message beats a pill that blanks on every network blip.
    private struct Entry {
        var reading: AccountUsageReading = .notFetched
        var lastAttemptAt: Date?
        /// Set when the endpoint answered 429: no request before this moment, forced or not.
        var notBefore: Date?
        /// Consecutive 429s, which the next refusal's backoff step doubles from.
        var consecutiveRateLimits = 0

        /// Whether this entry carries anything the cooldown store has to hear about.
        var holdsCooldown: Bool { notBefore != nil || consecutiveRateLimits > 0 }

        var cooldown: UsageCooldown? {
            guard let notBefore, consecutiveRateLimits > 0 else { return nil }
            return UsageCooldown(notBefore: notBefore, consecutiveRateLimits: consecutiveRateLimits)
        }
    }

    private var entries: [AccountID: Entry] = [:]
    /// Scheduled and active work share this set, so another caller joins the one promised result
    /// even when that account is waiting behind the global concurrency gate.
    private var inFlight: Set<AccountID> = []
    private var activeRefreshes: Set<AccountID> = []
    private var pendingAccounts: [AccountID: AgentAccount] = [:]
    private var pendingOrder: [AccountID] = []
    private var nextPendingIndex = 0
    private let maximumConcurrentRefreshes: Int
    private let fetcher: Fetcher

    /// Logins whose CLI is renewing them for a decision, queued or running, each with the
    /// decisions waiting on it. A second decision about the same login joins the one renewal.
    private var renewalWaiters: [AccountID: [@MainActor () -> Void]] = [:]
    private var pendingRenewals: [AgentAccount] = []
    private var nextPendingRenewal = 0
    private var activeRenewals = 0
    private var lastRenewalAt: [AccountID: Date] = [:]
    private let renewer: Renewer

    /// Where the endpoints' pauses outlive the process, or nil to keep them in memory only —
    /// every instance but the shared one, so a test's 429 stays that test's.
    private let cooldownStore: UsageCooldownStore?

    /// True until the stored pauses are back in `entries`. Requests queue meanwhile; none starts.
    private var isRestoringCooldowns = false
    private var cooldownRestore: Task<Void, Never>?

    /// The last write handed to the store. Each waits for the one before it, so the stored copy
    /// follows the refusals in the order they landed.
    private var cooldownWrite: Task<Void, Never>?

    /// Callers waiting for an account's reading to be as fresh as it is going to get.
    ///
    /// Only a caller that has to *decide* on the number needs this — the usage-limit escape
    /// refuses to move a conversation onto a login on the strength of a cached figure. Everyone
    /// else draws whatever is cached and redraws on `AccountUsageDidChange`, which stays the
    /// ordinary way to follow a reading.
    private var settlementWaiters: [AccountID: [@MainActor () -> Void]] = [:]

    /// Accounts whose history has already been recovered from disk this launch. The recovery is
    /// a filesystem walk and its answer does not change between readings.
    private var seededHistory: Set<AccountID> = []

    /// Invalidates provider reads that began before an authoritative mutation result landed.
    /// Without this, a slow pre-reset fetch can finish after the post-reset app-server read and
    /// put the spent window back on screen.
    private var authoritativeGenerations: [AccountID: UInt64] = [:]

    /// Last known open-turn fact per session, retained only for the process-exit fallback.
    private let observations = AppEventObservations()
    private var lastOpenTurn: [SessionID: Bool] = [:]

    // MARK: - Initialization

    init(
        maximumConcurrentRefreshes: Int = UsageDefaults.maximumConcurrentRefreshes,
        observesActivity: Bool = true,
        cooldownStore: UsageCooldownStore? = nil,
        renewer: @escaping Renewer = { await AccountUsageRenewal.run($0) },
        fetcher: @escaping Fetcher = { try await AccountUsageService.fetchUsage(for: $0) }
    ) {
        self.maximumConcurrentRefreshes = max(1, maximumConcurrentRefreshes)
        self.cooldownStore = cooldownStore
        self.renewer = renewer
        self.fetcher = fetcher

        if let cooldownStore {
            isRestoringCooldowns = true
            cooldownRestore = Task { [weak self] in
                let restored = await cooldownStore.load(at: Date())
                self?.restoreCooldowns(restored)
            }
        }

        guard observesActivity else { return }
        // A turn ending is the freshest possible moment to ask — and the cheapest, because
        // every pacing rule above still applies: the floor, the endpoint's own notBefore,
        // and single-flight. An idle app stops generating turn boundaries and therefore
        // stops generating these refreshes, which is the back-off half of "adaptive".
        observations.observe(SessionRuntimeDidChange.self) { [weak self] event in
            Task { @MainActor in self?.runtimeChanged(event) }
        }
        observations.observe(TerminalSessionDidEnd.self) { [weak self] event in
            Task { @MainActor in self?.sessionEnded(event.sessionID) }
        }
    }

    // MARK: - Public Methods

    func reading(for account: AgentAccount) -> AccountUsageReading {
        reading(for: account.id)
    }

    /// Cache-only lookup for armed usage conditions; never rediscovers account files.
    func reading(for accountID: AccountID) -> AccountUsageReading {
        entries[accountID]?.reading ?? .notFetched
    }

    func usage(for account: AgentAccount) -> AccountUsage? {
        reading(for: account).usage
    }

    func errorMessage(for account: AgentAccount) -> String? {
        reading(for: account).error?.message
    }

    /// Publishes a provider-authoritative reading produced as part of an account mutation.
    ///
    /// This deliberately bypasses ordinary refresh pacing: the mutation already paid for the
    /// read, and every consumer must see the result before recovery continuations are released.
    func acceptAuthoritative(_ usage: AccountUsage, for account: AgentAccount) {
        let accountID = account.id
        authoritativeGenerations[accountID, default: 0] &+= 1

        var entry = entries[accountID] ?? Entry()
        let heldCooldown = entry.holdsCooldown
        entry.reading = .current(usage)
        entry.lastAttemptAt = Date()
        entry.notBefore = nil
        entry.consecutiveRateLimits = 0
        entries[accountID] = entry
        if heldCooldown { persistCooldowns() }

        UsageHistoryStore.shared.record(usage, for: account)
        seedHistoryIfThin(account, usage: usage)
        NotificationCenter.default.post(AccountUsageDidChange(accountID: accountID))
    }

    /// Fetches when the cached value has aged out, or sooner when `force` asks — though
    /// never more often than the per-account floor, so an eager UI cannot hammer the APIs,
    /// and never before a `notBefore` the endpoint set by answering 429: a pause the server
    /// asked for is not the UI's to decline, forced or not.
    func refresh(_ account: AgentAccount, force: Bool = false) {
        refresh(account, force: force, settled: nil)
    }

    /// A refresh for the moment a login's credential has just become readable — the user
    /// answered the keychain prompt. The per-account floor exists so an eager UI cannot ask
    /// twice for the same number; a newly readable source is a different question, and the
    /// reading on screen is the stale one the user just acted on. So the floor is waived for
    /// this one call. A server's own `notBefore` is not: a 429 pause is never the UI's to waive.
    func refreshAfterCredentialChange(_ account: AgentAccount) {
        entries[account.id]?.lastAttemptAt = nil
        refresh(account, force: true)
    }

    /// The same refresh, with a receipt: `settled` runs once the cached reading is as current as
    /// this account's pacing allows it to be.
    ///
    /// It fires **immediately** when no fetch was started — a floor, a `notBefore` the endpoint
    /// set, or nothing to fetch with. That is not a failure and must not be reported as one: the
    /// pacing rules are deliberate, `force` already respects the server's own pause, and the
    /// answer for the caller is "this is the freshest reading you may have right now". A caller
    /// that must not act on a stale figure reads `AccountUsageReading` afterwards and decides;
    /// this only says when to look.
    func refresh(
        _ account: AgentAccount,
        force: Bool = false,
        settled: (@MainActor () -> Void)?
    ) {
        let id = account.id
        guard !inFlight.contains(id) else {
            // A fetch is already on its way to the same account. Joining it is both cheaper and
            // more correct than declining: the caller wants the value that lands, not a second
            // request for it.
            if let settled { settlementWaiters[id, default: []].append(settled) }
            return
        }

        let now = Date()
        if let notBefore = entries[id]?.notBefore, now < notBefore {
            settled?()
            return
        }
        if let lastAttempt = entries[id]?.lastAttemptAt,
           now.timeIntervalSince(lastAttempt) < spacing(for: id, force: force) {
            settled?()
            return
        }

        if let settled { settlementWaiters[id, default: []].append(settled) }
        inFlight.insert(id)
        pendingAccounts[id] = account
        pendingOrder.append(id)
        drainRefreshQueue()
    }

    /// A refresh for a decision that may not act on a figure older than `maximumAge`: a start,
    /// a move, an approval.
    ///
    /// The ordinary forced refresh first. When what it lands is still older than that, because
    /// the login's token expired while it sat idle or its Keychain item does not list Threading,
    /// so only a snapshot the CLI wrote hours ago was left, the login's own CLI is asked for its
    /// usage (`AccountUsageRenewal`). That renews the token and rewrites the snapshot, and the
    /// reading is fetched again. `settled` runs once, and the caller reads the reading and
    /// decides, as after `refresh`: a renewal that failed leaves the old figure for it to refuse.
    ///
    /// Paced like every other read here: never inside a 429 pause, since the CLI asks the same
    /// endpoint; at most one renewal of a login per `AccountUsageRenewalDefaults.minimumSpacing`;
    /// and at most `AccountUsageRenewalDefaults.maximumConcurrent` CLI processes at once.
    func refreshForDecision(
        _ account: AgentAccount,
        maximumAge: TimeInterval,
        settled: @escaping @MainActor () -> Void
    ) {
        refresh(account, force: true) { [weak self] in
            guard let self, self.needsRenewal(account, maximumAge: maximumAge, at: Date()) else {
                return settled()
            }
            self.renew(account, settled: settled)
        }
    }

    // MARK: - Private Methods

    /// Admits a bounded number of provider reads from the unbounded account queue.
    ///
    /// `pendingOrder` advances an index rather than removing its first element, keeping a fleet
    /// open O(n) instead of making queue maintenance O(n²). It is compacted only after a complete
    /// drain, when no queued identity can still refer to the old storage.
    private func drainRefreshQueue() {
        guard !isRestoringCooldowns else { return }

        while activeRefreshes.count < maximumConcurrentRefreshes,
              nextPendingIndex < pendingOrder.count {
            let id = pendingOrder[nextPendingIndex]
            nextPendingIndex += 1
            guard let account = pendingAccounts.removeValue(forKey: id) else { continue }

            // Queued before a restored pause was known. The server's pause wins, and the waiters
            // hear what `refresh` would have told them: this is the freshest reading allowed.
            if let notBefore = entries[id]?.notBefore, Date() < notBefore {
                inFlight.remove(id)
                for settled in settlementWaiters.removeValue(forKey: id) ?? [] { settled() }
                continue
            }

            activeRefreshes.insert(id)
            entries[id, default: Entry()].lastAttemptAt = Date()
            let fetcher = self.fetcher
            let generation = authoritativeGenerations[id, default: 0]

            Task.detached(priority: .utility) { [self] in
                let result: Result<AccountUsage, UsageFetchError>
                do {
                    result = .success(try await fetcher(account))
                } catch let error as UsageFetchError {
                    result = .failure(error)
                } catch {
                    result = .failure(.network(error.localizedDescription))
                }

                await finish(account: account, result: result, generation: generation)
            }
        }

        if nextPendingIndex == pendingOrder.count {
            pendingOrder.removeAll(keepingCapacity: true)
            nextPendingIndex = 0
        }
    }

    private func needsRenewal(_ account: AgentAccount, maximumAge: TimeInterval, at now: Date) -> Bool {
        if case .current(let usage) = reading(for: account),
           now.timeIntervalSince(usage.observedAt) <= maximumAge {
            return false
        }
        guard account.provider.supports(.usageQueryRenewsLogin) else { return false }
        if let notBefore = entries[account.id]?.notBefore, now < notBefore { return false }
        // One already on its way is joined: its result is the fresh reading this caller wants.
        if renewalWaiters[account.id] != nil { return true }
        if let last = lastRenewalAt[account.id],
           now.timeIntervalSince(last) < AccountUsageRenewalDefaults.minimumSpacing {
            return false
        }
        return true
    }

    private func renew(_ account: AgentAccount, settled: @escaping @MainActor () -> Void) {
        let id = account.id
        guard renewalWaiters[id] == nil else {
            renewalWaiters[id]?.append(settled)
            return
        }
        renewalWaiters[id] = [settled]
        lastRenewalAt[id] = Date()
        pendingRenewals.append(account)
        drainRenewalQueue()
    }

    /// Admits a bounded number of CLI renewals, advancing an index as `drainRefreshQueue` does.
    private func drainRenewalQueue() {
        while activeRenewals < AccountUsageRenewalDefaults.maximumConcurrent,
              nextPendingRenewal < pendingRenewals.count {
            let account = pendingRenewals[nextPendingRenewal]
            nextPendingRenewal += 1
            activeRenewals += 1
            let renewer = self.renewer

            Task.detached(priority: .utility) { [self] in
                let renewed = await renewer(account)
                await finishRenewal(account, renewed: renewed)
            }
        }

        if nextPendingRenewal == pendingRenewals.count {
            pendingRenewals.removeAll(keepingCapacity: true)
            nextPendingRenewal = 0
        }
    }

    private func finishRenewal(_ account: AgentAccount, renewed: Bool) {
        activeRenewals -= 1
        let waiters = renewalWaiters.removeValue(forKey: account.id) ?? []
        let settle: @MainActor () -> Void = { for settled in waiters { settled() } }
        if renewed {
            readAfterRenewal(account, settled: settle)
        } else {
            settle()
        }
        drainRenewalQueue()
    }

    /// The CLI has just rewritten what a fetch reads. The per-account floor exists so an eager UI
    /// cannot ask twice for the same number, and this is a different number, so it is waived as
    /// in `refreshAfterCredentialChange`. A fetch that began before the renewal finished read the
    /// old snapshot, so it is waited out first. A server's own `notBefore` still holds.
    private func readAfterRenewal(_ account: AgentAccount, settled: @escaping @MainActor () -> Void) {
        guard !inFlight.contains(account.id) else {
            settlementWaiters[account.id, default: []].append { [weak self] in
                guard let self else { return settled() }
                self.readAfterRenewal(account, settled: settled)
            }
            return
        }
        entries[account.id]?.lastAttemptAt = nil
        refresh(account, force: true, settled: settled)
    }

    /// How long the current entry satisfies requests before another fetch runs. A local
    /// file re-reads cheaply and often; a network reading is held longer; `force` only
    /// tightens either to the shared floor.
    private func spacing(for accountID: AccountID, force: Bool) -> TimeInterval {
        if force { return UsageDefaults.minimumRefreshSpacing }

        return entries[accountID]?.reading.usage?.source.isLocalFile == true
            ? UsageDefaults.localCacheRefreshInterval
            : UsageDefaults.refreshInterval
    }

    private func finish(
        account: AgentAccount,
        result: Result<AccountUsage, UsageFetchError>,
        generation: UInt64
    ) {
        let accountID = account.id
        activeRefreshes.remove(accountID)
        inFlight.remove(accountID)

        guard generation == authoritativeGenerations[accountID, default: 0] else {
            for settled in settlementWaiters.removeValue(forKey: accountID) ?? [] { settled() }
            drainRefreshQueue()
            return
        }

        var entry = entries[accountID] ?? Entry()
        let heldCooldown = entry.holdsCooldown
        entry.reading = entry.reading.recording(result)
        switch result {
        case .success(let usage):
            entry.notBefore = nil
            entry.consecutiveRateLimits = 0

            // Every reading joins the history, which is the only place a *rate* can come
            // from — a snapshot can say 85% and never say how fast it got there. The reading
            // as held, so a window carried from older evidence is not filed as a new sample.
            UsageHistoryStore.shared.record(entry.reading.usage ?? usage, for: account)
            seedHistoryIfThin(account, usage: usage)
        case .failure(let error):
            if case .rateLimited(let retryAfter) = error {
                entry.consecutiveRateLimits = min(
                    entry.consecutiveRateLimits + 1,
                    UsageCooldownDefaults.maximumConsecutiveRateLimits
                )
                entry.notBefore = Date().addingTimeInterval(
                    UsageRetrySchedule.delay(
                        retryAfter: retryAfter,
                        consecutiveRateLimits: entry.consecutiveRateLimits
                    )
                )
            } else {
                // These counters describe consecutive 429 responses, not consecutive failures.
                // Any other response breaks the sequence; an expired not-before has no reason
                // to leak into the next refusal's backoff calculation.
                entry.notBefore = nil
                entry.consecutiveRateLimits = 0
            }

            ThreadingLogger.agent.info(
                "Usage fetch failed for \(accountID, privacy: .private(mask: .hash)): \(error.message, privacy: .private(mask: .hash))"
            )
        }
        entries[accountID] = entry
        if heldCooldown || entry.holdsCooldown { persistCooldowns() }

        NotificationCenter.default.post(AccountUsageDidChange(accountID: accountID))

        // After the announcement, so a waiter reading the cache sees exactly what every other
        // observer has already been shown.
        for settled in settlementWaiters.removeValue(forKey: accountID) ?? [] { settled() }
        drainRefreshQueue()
    }

    // MARK: - Cooldown Persistence

    /// Folds the stored pauses into the cache and opens the queue they were holding shut.
    ///
    /// An account something already happened to this launch keeps its own state. With the queue
    /// shut, only an authoritative reading can have landed, and a success is newer than any
    /// pause written before it — so the stored copy is rewritten without that pause.
    ///
    /// A pause still standing becomes the account's reading: it is what a read would have been
    /// told, and without it a relaunched pill stays hidden until the pause ends.
    private func restoreCooldowns(_ restored: [AccountID: UsageCooldown]) {
        let now = Date()
        var superseded = false
        var paused: [AccountID] = []
        for (accountID, cooldown) in restored {
            guard entries[accountID]?.lastAttemptAt == nil else {
                superseded = true
                continue
            }
            var entry = entries[accountID] ?? Entry()
            entry.notBefore = cooldown.notBefore
            entry.consecutiveRateLimits = cooldown.consecutiveRateLimits
            if cooldown.notBefore > now, !entry.reading.hasResult {
                entry.reading = .failed(.rateLimited(retryAfter: nil))
                paused.append(accountID)
            }
            entries[accountID] = entry
        }
        isRestoringCooldowns = false
        if superseded { persistCooldowns() }
        for accountID in paused {
            NotificationCenter.default.post(AccountUsageDidChange(accountID: accountID))
        }
        drainRefreshQueue()
    }

    /// Hands every standing pause to the store, behind any write already on its way. Called only
    /// when one was set or cleared, which is a refusal or the success after one — never per read.
    private func persistCooldowns() {
        guard let cooldownStore, !isRestoringCooldowns else { return }
        var cooldowns: [AccountID: UsageCooldown] = [:]
        for (accountID, entry) in entries {
            if let cooldown = entry.cooldown { cooldowns[accountID] = cooldown }
        }
        let ledger = UsageCooldownLedger(cooldowns, at: Date())
        let previous = cooldownWrite
        cooldownWrite = Task {
            await previous?.value
            await cooldownStore.save(ledger)
        }
    }

    /// The transition out of `.working` is a turn boundary: tokens were just spent, so the
    /// server's number moved and a refresh right now is worth the most it will ever be.
    /// Everything else — `working → working`, a session waking up — changes nothing upstream
    /// and asks for nothing.
    private func runtimeChanged(_ event: SessionRuntimeDidChange) {
        lastOpenTurn[event.sessionID] = event.transition.current.hasOpenTurn
        if event.transition.endedTurn { refreshAccount(of: event.sessionID) }
    }

    /// An exiting agent is the end of whatever it was doing — the same boundary, minus the
    /// session to keep watching.
    private func sessionEnded(_ sessionID: SessionID) {
        let hadOpenTurn = lastOpenTurn.removeValue(forKey: sessionID) == true
        if hadOpenTurn { refreshAccount(of: sessionID) }
    }

    private func refreshAccount(of sessionID: SessionID) {
        guard let session = ProjectStore.shared.session(withID: sessionID),
              let account = AgentAccountDiscovery.account(
                  for: session.kind,
                  handle: session.accountHandle
              )
        else { return }

        refresh(account)
    }

    /// Recovers a Codex account's past week from its own rollouts, once, when the history is
    /// too thin to project from.
    ///
    /// Only Codex: it writes rate limits into its transcripts, so its history exists before
    /// Threading ever looked. Claude's does not, and necessarily starts now.
    private func seedHistoryIfThin(_ account: AgentAccount, usage: AccountUsage) {
        guard account.provider == .codex,
              let window = usage.peakWindow(),
              !seededHistory.contains(account.id),
              UsageHistoryStore.shared.samples(for: account, windowID: window.id).count
                  < UsageHistoryDefaults.thinHistory else { return }

        seededHistory.insert(account.id)

        let configPath = account.configPath
        let windowID = window.id

        DispatchQueue.global(qos: .utility).async {
            let samples = CodexUsageBackfill.samples(forAccountAt: configPath)
            guard !samples.isEmpty else { return }

            Task { @MainActor in
                UsageHistoryStore.shared.seed(samples, for: account, windowID: windowID)
                NotificationCenter.default.post(AccountUsageDidChange(accountID: account.id))
            }
        }
    }

    // MARK: - Testing

    func cooldownForTesting(_ accountID: AccountID) -> UsageCooldown? {
        entries[accountID]?.cooldown
    }

    /// Returns once the stored pauses have been read back and every write handed to the store
    /// so far has landed.
    func cooldownStorageSettledForTesting() async {
        await cooldownRestore?.value
        await cooldownWrite?.value
    }

    nonisolated private static func fetchUsage(
        for account: AgentAccount
    ) async throws -> AccountUsage {
        switch account.provider {
        case .claude: return try await ClaudeUsageFetcher.fetch(account: account)
        case .codex: return try await CodexUsageFetcher.fetch(account: account)
        case .grok:
            throw UsageFetchError.noCredential("Grok manages usage in its own TUI.")
        case .openCode:
            throw UsageFetchError.noCredential("OpenCode manages provider usage in its own TUI.")
        case .cursor:
            throw UsageFetchError.noCredential("Cursor reports no usage to Threading.")
        case .antigravity:
            // `agy usage --json` reports quota, but no account reaches this fetcher yet.
            throw UsageFetchError.noCredential("Antigravity's quota is not read by Threading yet.")
        }
    }
}

// MARK: - Retry Schedule

/// When the next attempt may run after the endpoint said "too fast". Pure, so the arithmetic
/// is testable without a clock or a network.
enum UsageRetrySchedule {

    /// The longer of an exponential step and the server's own `Retry-After`. The step starts at
    /// the ordinary interval and doubles with each consecutive refusal, to the cap. A named wait
    /// can lengthen a pause but never shorten one: the endpoint does answer `Retry-After: 0`,
    /// and a wait taken from that number alone stayed at the one-minute floor however many
    /// refusals arrived in a row. A named wait is honoured up to `longestServerPause`, because a
    /// pause outlives relaunches. Jitter stretches the wait by up to a tenth and never shortens
    /// it: three accounts refused together must not come back together.
    static func delay(
        retryAfter: TimeInterval?,
        consecutiveRateLimits: Int,
        jitter: Double = Double.random(in: 0...1)
    ) -> TimeInterval {
        let doublings = max(0, consecutiveRateLimits - 1)
        let step = min(
            UsageDefaults.refreshInterval * pow(2, Double(doublings)),
            UsageDefaults.rateLimitBackoffCap
        )
        let named = min(max(0, retryAfter ?? 0), UsageCooldownDefaults.longestServerPause)
        let stretch = 1 + UsageDefaults.rateLimitJitterFraction * min(max(jitter, 0), 1)

        return max(step, named) * stretch
    }

    /// The longest wait `delay` can produce, and so the furthest out a stored pause may stand.
    static var longestDelay: TimeInterval {
        max(UsageDefaults.rateLimitBackoffCap, UsageCooldownDefaults.longestServerPause)
            * (1 + UsageDefaults.rateLimitJitterFraction)
    }

    /// `Retry-After` arrives as delta-seconds or as an HTTP-date; both mean a wait from now.
    static func retryAfter(fromHeader value: String?, now: Date = Date()) -> TimeInterval? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty
        else { return nil }

        if let seconds = TimeInterval(value) { return max(0, seconds) }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: value) else { return nil }

        return max(0, date.timeIntervalSince(now))
    }
}

// MARK: - Shared HTTP

enum UsageHTTP {

    /// One ephemeral session for all usage calls: nothing here is worth a cookie or a cache.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = UsageDefaults.requestTimeout
        return URLSession(configuration: configuration)
    }()

    static func getJSON<Response: Decodable>(
        _ request: URLRequest,
        as type: Response.Type,
        decoder: JSONDecoder
    ) async throws -> Response {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw UsageFetchError.network(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw UsageFetchError.network("No HTTP response.")
        }

        switch http.statusCode {
        case 200...299:
            break
        case 401, 403:
            throw UsageFetchError.tokenExpired
        case 429:
            throw UsageFetchError.rateLimited(
                retryAfter: UsageRetrySchedule.retryAfter(
                    fromHeader: http.value(forHTTPHeaderField: "Retry-After")
                )
            )
        default:
            throw UsageFetchError.http(status: http.statusCode)
        }

        guard let decoded = try? decoder.decode(Response.self, from: data) else {
            throw UsageFetchError.decoding
        }
        return decoded
    }

    static func snakeCaseDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    /// `resets_at` arrives ISO-8601, sometimes with fractional seconds.
    static func parseISO8601(_ string: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: string) { return date }

        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: string)
    }
}
