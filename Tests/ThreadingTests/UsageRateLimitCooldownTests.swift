import XCTest
import os
@testable import Threading

/// The usage endpoint is shared with Claude Code and every other usage tool on the machine, and
/// their combined polling is what saturates it. These pin the pauses that keep Threading's share
/// small: a zero `Retry-After` still lengthens the backoff, a pause outlives a relaunch, a success
/// ends it, and the idle reset check runs slower than the visible refresh.
@MainActor
final class UsageRateLimitCooldownTests: XCTestCase {

    private var suites: [String] = []

    override func tearDown() async throws {
        for suite in suites { UserDefaults().removePersistentDomain(forName: suite) }
        suites.removeAll()
        try await super.tearDown()
    }

    // MARK: - Schedule

    /// The endpoint answers `Retry-After: 0`; taken literally, every refusal waited the same
    /// minute and the backoff never grew.
    func testZeroRetryAfterStillDoublesTheStep() {
        let waits = (1...4).map {
            UsageRetrySchedule.delay(retryAfter: 0, consecutiveRateLimits: $0, jitter: 0)
        }

        XCTAssertEqual(waits, [1, 2, 4, 8].map { UsageDefaults.refreshInterval * $0 })
    }

    func testALongerRetryAfterWinsAndAShorterOneCannotUndercutTheStep() {
        let step = UsageDefaults.refreshInterval * 2

        XCTAssertEqual(
            UsageRetrySchedule.delay(retryAfter: step + 1, consecutiveRateLimits: 2, jitter: 0),
            step + 1
        )
        XCTAssertEqual(
            UsageRetrySchedule.delay(retryAfter: step - 1, consecutiveRateLimits: 2, jitter: 0),
            step
        )
    }

    /// The cap bounds Threading's own step; it does not shorten a longer pause the server named.
    /// A named pause is bounded too, because a broken header would otherwise persist forever.
    func testTheCapHoldsTheStepButNotALongerServerPause() {
        XCTAssertEqual(
            UsageRetrySchedule.delay(retryAfter: 0, consecutiveRateLimits: 30, jitter: 0),
            UsageDefaults.rateLimitBackoffCap
        )
        XCTAssertEqual(
            UsageRetrySchedule.delay(retryAfter: nil, consecutiveRateLimits: .max, jitter: 0),
            UsageDefaults.rateLimitBackoffCap
        )

        let longPause = UsageDefaults.rateLimitBackoffCap * 2
        XCTAssertEqual(
            UsageRetrySchedule.delay(retryAfter: longPause, consecutiveRateLimits: 30, jitter: 0),
            longPause
        )
        XCTAssertEqual(
            UsageRetrySchedule.delay(retryAfter: Double.infinity, consecutiveRateLimits: 1, jitter: 0),
            UsageCooldownDefaults.longestServerPause
        )
        XCTAssertEqual(
            UsageRetrySchedule.delay(retryAfter: Double.infinity, consecutiveRateLimits: 1, jitter: 1),
            UsageRetrySchedule.longestDelay
        )
    }

    // MARK: - Cadence

    /// Only discovering a newly banked reset waits on the idle check. The account being used keeps
    /// the ordinary five-minute spacing, re-asked by the pill every minute and after every turn.
    func testIdleResetChecksRunSlowerThanTheVisibleRefresh() {
        XCTAssertEqual(UsageResetNotificationDefaults.refreshInterval, 15 * 60)
        XCTAssertEqual(UsageDefaults.refreshInterval, 5 * 60)
        XCTAssertEqual(UsageDefaults.refreshTimerInterval, 60)
    }

    // MARK: - Persistence

    func testAPauseOutlivesARelaunchAndHoldsEvenAForcedRead() async throws {
        let suite = scratchSuite()
        let account = fixture("relaunch")
        let refusals = OSAllocatedUnfairLock(initialState: 0)
        let first = AccountUsageService(
            observesActivity: false,
            cooldownStore: UsageCooldownStore(suiteName: suite),
            fetcher: { _ in
                refusals.withLock { $0 += 1 }
                throw UsageFetchError.rateLimited(retryAfter: 0)
            }
        )

        await settle(first, account)
        await first.cooldownStorageSettledForTesting()
        XCTAssertEqual(refusals.withLock { $0 }, 1)
        let held = try XCTUnwrap(first.cooldownForTesting(account.id))
        XCTAssertEqual(held.consecutiveRateLimits, 1)
        XCTAssertGreaterThan(held.notBefore.timeIntervalSinceNow, UsageDefaults.refreshInterval - 30)

        let reads = OSAllocatedUnfairLock(initialState: 0)
        let usage = emptyUsage()
        let relaunched = AccountUsageService(
            observesActivity: false,
            cooldownStore: UsageCooldownStore(suiteName: suite),
            fetcher: { _ in
                reads.withLock { $0 += 1 }
                return usage
            }
        )

        await settle(relaunched, account, force: true)
        XCTAssertEqual(reads.withLock { $0 }, 0, "a relaunch spent the server's pause")
        XCTAssertEqual(
            relaunched.reading(for: account),
            .failed(.rateLimited(retryAfter: nil)),
            "a relaunched pill must say it is paused rather than stay hidden"
        )
        let restored = try XCTUnwrap(relaunched.cooldownForTesting(account.id))
        XCTAssertEqual(restored.consecutiveRateLimits, held.consecutiveRateLimits)
        XCTAssertEqual(
            restored.notBefore.timeIntervalSince1970,
            held.notBefore.timeIntervalSince1970,
            accuracy: 0.001
        )
    }

    /// A relaunch soon after a pause continues the sequence rather than starting again from the
    /// first step, and a zero `Retry-After` does not stop it growing.
    func testARefusalAfterARelaunchContinuesTheSequence() async throws {
        let suite = scratchSuite()
        let account = fixture("continued")
        await seed(suite, account, UsageCooldown(
            notBefore: Date().addingTimeInterval(-60),
            consecutiveRateLimits: 3
        ))
        let service = AccountUsageService(
            observesActivity: false,
            cooldownStore: UsageCooldownStore(suiteName: suite),
            fetcher: { _ in
                throw UsageFetchError.rateLimited(retryAfter: 0)
            }
        )

        let before = Date()
        await settle(service, account)
        await service.cooldownStorageSettledForTesting()

        let cooldown = try XCTUnwrap(service.cooldownForTesting(account.id))
        XCTAssertEqual(cooldown.consecutiveRateLimits, 4)
        let step = UsageDefaults.refreshInterval * 8
        let wait = cooldown.notBefore.timeIntervalSince(before)
        XCTAssertGreaterThanOrEqual(wait, step)
        XCTAssertLessThanOrEqual(wait, step * (1 + UsageDefaults.rateLimitJitterFraction) + 5)

        let stored = await UsageCooldownStore(suiteName: suite).load(at: Date())
        XCTAssertEqual(stored[account.id]?.consecutiveRateLimits, 4)
    }

    func testASuccessClearsTheStoredPause() async {
        let suite = scratchSuite()
        let account = fixture("cleared")
        await seed(suite, account, UsageCooldown(
            notBefore: Date().addingTimeInterval(-60),
            consecutiveRateLimits: 3
        ))
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let usage = emptyUsage()
        let service = AccountUsageService(
            observesActivity: false,
            cooldownStore: UsageCooldownStore(suiteName: suite),
            fetcher: { _ in
                reads.withLock { $0 += 1 }
                return usage
            }
        )

        await settle(service, account)
        await service.cooldownStorageSettledForTesting()

        XCTAssertEqual(reads.withLock { $0 }, 1, "a pause that has passed must not hold a read")
        XCTAssertNil(service.cooldownForTesting(account.id))
        let stored = await UsageCooldownStore(suiteName: suite).load(at: Date())
        XCTAssertTrue(stored.isEmpty, "the success left its pause in storage")
    }

    /// Account cardinality comes from the filesystem, so the stored map is bounded; a sequence
    /// long past its deadline, or a deadline no refusal could have set, is not restored.
    func testTheLedgerForgetsLapsedAndImpossiblePausesAndBoundsItsAccounts() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var cooldowns: [AccountID: UsageCooldown] = [:]
        let count = UsageCooldownDefaults.maximumAccounts + 40
        for index in 0..<count {
            cooldowns[fixture("bounded-\(index)").id] = UsageCooldown(
                notBefore: now.addingTimeInterval(Double(index + 1)),
                consecutiveRateLimits: 1
            )
        }
        let lapsed = fixture("lapsed").id
        cooldowns[lapsed] = UsageCooldown(
            notBefore: now.addingTimeInterval(-UsageCooldownDefaults.sequenceMemory - 1),
            consecutiveRateLimits: 2
        )
        let impossible = fixture("impossible").id
        cooldowns[impossible] = UsageCooldown(
            notBefore: now.addingTimeInterval(UsageRetrySchedule.longestDelay + 60),
            consecutiveRateLimits: 1
        )

        let ledger = UsageCooldownLedger(cooldowns, at: now)
        XCTAssertNoThrow(try ledger.validate())
        let restored = ledger.restored(at: now)
        XCTAssertEqual(restored.count, UsageCooldownDefaults.maximumAccounts)
        XCTAssertNil(restored[lapsed])
        XCTAssertNil(restored[impossible])
        XCTAssertNotNil(restored[fixture("bounded-\(count - 1)").id], "the latest pause was dropped")
        XCTAssertNil(restored[fixture("bounded-0").id])

        let remembered = fixture("remembered").id
        let recent = UsageCooldownLedger(
            [remembered: UsageCooldown(notBefore: now.addingTimeInterval(-60), consecutiveRateLimits: 2)],
            at: now
        )
        XCTAssertEqual(recent.restored(at: now)[remembered]?.consecutiveRateLimits, 2)
    }

    func testAnUnreadableStoredCopyIsDiscardedRatherThanTrusted() async throws {
        let suite = scratchSuite()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let corrupt = #"{"formatVersion":1,"value":{"cooldowns":{"claude:x":{"notBefore":0,"consecutiveRateLimits":0}}}}"#
        defaults.set(Data(corrupt.utf8), forKey: UsageCooldownDefaults.ledgerKey)

        let restored = await UsageCooldownStore(suiteName: suite).load(at: Date())

        XCTAssertTrue(restored.isEmpty)
        XCTAssertNil(defaults.data(forKey: UsageCooldownDefaults.ledgerKey))
    }

    // MARK: - Fixtures

    private func scratchSuite() -> String {
        let suite = "codes.threading.test.usage-cooldowns.\(UUID().uuidString)"
        suites.append(suite)
        return suite
    }

    private func seed(_ suite: String, _ account: AgentAccount, _ cooldown: UsageCooldown) async {
        await UsageCooldownStore(suiteName: suite).save(
            UsageCooldownLedger([account.id: cooldown], at: Date())
        )
    }

    private func settle(
        _ service: AccountUsageService,
        _ account: AgentAccount,
        force: Bool = false
    ) async {
        await withCheckedContinuation { continuation in
            service.refresh(account, force: force) { continuation.resume() }
        }
    }

    private func fixture(_ name: String) -> AgentAccount {
        AgentAccount(
            provider: .claude,
            handle: AccountHandle(storedName: "cooldown-\(name)"),
            configPath: "/fixtures/cooldown-\(name)",
            displayName: name
        )
    }

    /// No windows, so a success records nothing into the developer's own usage history.
    private func emptyUsage() -> AccountUsage {
        AccountUsage(windows: [], planLabel: nil, observedAt: Date(), source: .api)
    }
}
