import XCTest
import UserNotifications
@testable import Threading

final class UsageResetNotificationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testFirstObservationIsSilentAndUnknownDoesNotMeanZero() throws {
        var ledger = UsageResetNotificationLedger()
        XCTAssertNil(ledger.observe(snapshot(count: nil), settings: .init(), now: now))
        XCTAssertNil(ledger.observe(snapshot(count: 2), settings: .init(), now: now))
        XCTAssertNil(ledger.observe(snapshot(count: nil, seconds: 1), settings: .init(), now: now + 1))
        XCTAssertNil(ledger.observe(snapshot(count: 2, seconds: 2), settings: .init(), now: now + 2))
        let arrival = try XCTUnwrap(ledger.observe(snapshot(count: 3, seconds: 3), settings: .init(), now: now + 3))
        XCTAssertTrue(arrival.id.hasPrefix(UsageResetNotificationDefaults.bankedPrefix))
        XCTAssertNil(arrival.fireAt)
        XCTAssertEqual(arrival.accountID, "claude:one")
    }

    func testGrantReplacementAndAdditionalUsesAreArrivalsEvenWithSameTotal() {
        var ledger = UsageResetNotificationLedger()
        let full = credit("full", type: "claudeLimit")
        let fable = credit("fable", type: "claudeFable")
        XCTAssertNil(ledger.observe(snapshot(count: 1, credits: [full]), settings: .init(), now: now))
        XCTAssertNotNil(ledger.observe(snapshot(count: 1, credits: [fable], seconds: 1), settings: .init(), now: now + 1))
        XCTAssertNotNil(ledger.observe(
            snapshot(count: 2, credits: [credit("fable", type: "claudeFable", remaining: 2)], seconds: 2),
            settings: .init(), now: now + 2
        ))
    }

    func testExpirySpendingAndTemporaryLossOfDetailsDoNotAnnounceArrivals() {
        var ledger = UsageResetNotificationLedger()
        let expiring = credit("first", expires: now + 1)
        let lasting = credit("second")
        _ = ledger.observe(snapshot(count: 2, credits: [expiring, lasting]), settings: .init(), now: now)
        XCTAssertNil(ledger.observe(snapshot(count: 1, credits: [lasting], seconds: 2), settings: .init(), now: now + 2))
        XCTAssertNil(ledger.observe(snapshot(count: 1, seconds: 3), settings: .init(), now: now + 3))
        XCTAssertNil(ledger.observe(snapshot(count: 1, credits: [lasting], seconds: 4), settings: .init(), now: now + 4))
        XCTAssertNil(ledger.observe(snapshot(count: 0, seconds: 5), settings: .init(), now: now + 5))
    }

    func testStaleOutOfOrderAndLocalReadingsCannotInventBankedArrivals() {
        var ledger = UsageResetNotificationLedger()
        _ = ledger.observe(snapshot(count: 1), settings: .init(), now: now)
        XCTAssertNil(ledger.observe(snapshot(count: 2, seconds: -1), settings: .init(), now: now))
        XCTAssertNil(ledger.observe(snapshot(count: 2, seconds: 1, source: .profileSnapshot), settings: .init(), now: now + 1))
        XCTAssertNil(ledger.observe(snapshot(count: 2, seconds: 2, source: .localCache), settings: .init(), now: now + 2))
        XCTAssertNil(ledger.observe(snapshot(count: 2, seconds: 3), settings: .init(), now: now + 600))
        XCTAssertNil(ledger.observe(snapshot(count: 1, seconds: 601), settings: .init(), now: now + 601))
    }

    func testDisabledBankedNotificationsKeepTheBaselineAndPersistencePreventsReplay() throws {
        var ledger = UsageResetNotificationLedger()
        _ = ledger.observe(snapshot(count: 1), settings: .init(), now: now)
        XCTAssertNil(ledger.observe(snapshot(count: 2, seconds: 1), settings: .init(banked: false), now: now + 1))
        let data = try JSONEncoder().encode(ledger)
        var restored = try JSONDecoder().decode(UsageResetNotificationLedger.self, from: data)
        XCTAssertNil(restored.observe(snapshot(count: 2, seconds: 2), settings: .init(), now: now + 2))
        XCTAssertNotNil(restored.observe(snapshot(count: 3, seconds: 3), settings: .init(), now: now + 3))
    }

    func testWindowPlansRespectThresholdScopeExpiryAndStableIdentity() throws {
        var ledger = UsageResetNotificationLedger()
        let windows = [window("5h", percent: 100), window("7d", percent: 84), window("Fable", percent: 85)]
        _ = ledger.observe(snapshot(count: nil, windows: windows), settings: .init(), now: now)
        let plans = ledger.scheduled(settings: .init(minimumPercent: 85), now: now)
        XCTAssertEqual(plans.count, 2)
        XCTAssertTrue(plans.allSatisfy { $0.fireAt == now + 600 })
        XCTAssertEqual(ledger.scheduled(settings: .init(minimumPercent: 0), now: now).count, 3)
        XCTAssertEqual(ledger.scheduled(settings: .init(minimumPercent: 100), now: now).count, 1)
        XCTAssertTrue(ledger.scheduled(settings: .init(windows: false), now: now).isEmpty)
        XCTAssertTrue(ledger.scheduled(settings: .init(), now: now + 600).isEmpty)
        _ = ledger.observe(snapshot(count: nil, windows: windows, seconds: 1), settings: .init(), now: now + 1)
        XCTAssertEqual(ledger.scheduled(settings: .init(minimumPercent: 85), now: now + 1), plans)
        let restored = try JSONDecoder().decode(UsageResetNotificationLedger.self, from: JSONEncoder().encode(ledger))
        XCTAssertEqual(restored.scheduled(settings: .init(minimumPercent: 85), now: now), plans)
    }

    func testDefaultSchedulesEveryUsedWindowAndNativeRequestsCarryTheAbsoluteTime() throws {
        var ledger = UsageResetNotificationLedger()
        let windows = [window("empty", percent: 0), window("5h", percent: 1), window("7d", percent: 70)]
        _ = ledger.observe(snapshot(count: 0, windows: windows), settings: .init(), now: now)
        let plans = ledger.scheduled(settings: .init(), now: now)
        XCTAssertEqual(plans.count, 2)
        let plan = try XCTUnwrap(plans.first)
        let request = try XCTUnwrap(NativeUsageResetNotificationTransport.request(for: plan, now: now))
        let trigger = try XCTUnwrap(request.trigger as? UNCalendarNotificationTrigger)
        XCTAssertFalse(trigger.repeats)
        XCTAssertEqual(Calendar.current.date(from: trigger.dateComponents), plan.fireAt)
        XCTAssertEqual(request.identifier, plan.id)
        XCTAssertEqual(request.content.userInfo[UsageResetNotificationDefaults.accountKey] as? String, plan.accountID)
        XCTAssertEqual(request.content.body, plan.body)
        XCTAssertNil(NativeUsageResetNotificationTransport.request(for: plan, now: now + 600))
        let gained = try XCTUnwrap(ledger.observe(snapshot(count: 1, seconds: 1), settings: .init(), now: now + 1))
        XCTAssertNil(try XCTUnwrap(NativeUsageResetNotificationTransport.request(for: gained, now: now + 1)).trigger)
    }

    func testStressBoundsQueueAndEncodedLedgerWithoutRetainingProviderGrantIDs() throws {
        let started = Date()
        var ledger = UsageResetNotificationLedger()
        let credits = (0..<128).map { credit("private-provider-grant-\($0)", remaining: 1_000_000) }
        let windows = (0..<32).map {
            AccountUsage.Window(id: "window-\($0)", label: String(repeating: "🪟", count: 160),
                                fraction: 1, resetsAt: now + 600, windowDuration: 18000)
        }
        for index in 0..<256 {
            let reading = snapshot(count: 128_000_000, credits: credits, windows: windows).usage
            _ = ledger.observe(
                UsageResetNotificationSnapshot(
                    accountID: "codex:" + String(repeating: "a", count: 500) + "\(index)",
                    accountName: String(repeating: "🪟", count: 160),
                    providerName: String(repeating: "🪟", count: 160), usage: reading
                ),
                settings: .init(), now: now
            )
        }
        XCTAssertEqual(ledger.accounts.count, UsageResetNotificationDefaults.maximumAccounts)
        XCTAssertTrue(ledger.accounts.values.allSatisfy { $0.windows.count <= 16 })
        let planned = ledger.scheduled(settings: .init(), now: now)
        XCTAssertEqual(planned.count, 64)
        XCTAssertEqual(Set(planned.map(\.id)).count, 64)
        let encoded = try JSONEncoder().encode(ledger)
        try ledger.validate()
        XCTAssertLessThan(encoded.count, RecoverableDefaultsSizePolicy.compactMetadata.maximumBytes)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("private-provider-grant"))
        print("RESET_NOTIFICATIONS accounts=256 retained=\(ledger.accounts.count) pending=\(planned.count) bytes=\(encoded.count) preparation_ms=\(Date().timeIntervalSince(started) * 1000)")
    }

    func testWorkerReschedulesCancelsAndRestoresWithoutReplayingOrTouchingOtherNotifications() async throws {
        let suite = "codes.threading.test.reset-notifications.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let transport = ResetNotificationTestTransport()
        let worker = UsageResetNotificationWorker(transport: transport, suiteName: suite)
        let ids: Set<String> = ["claude:one"]
        let initial = snapshot(count: 1, windows: [window("5h", percent: 100)])
        _ = await worker.process(snapshots: [initial], accountIDs: ids, settings: .init(), now: now)
        _ = await worker.process(snapshots: [initial], accountIDs: ids, settings: .init(), now: now)
        var posted = await transport.added
        XCTAssertEqual(posted.count, 1)
        XCTAssertNotNil(posted.first?.fireAt)

        let updated = snapshot(count: 2, windows: [window("5h", percent: 100, resets: now + 1200)], seconds: 1)
        _ = await worker.process(snapshots: [updated], accountIDs: ids, settings: .init(), now: now + 1)
        posted = await transport.added
        XCTAssertEqual(posted.count, 3, "one replacement window plus one new banked reset")
        let pending = await transport.pendingIDs()
        XCTAssertFalse(pending.contains(posted[0].id))

        let restored = UsageResetNotificationWorker(transport: transport, suiteName: suite)
        _ = await restored.process(snapshots: [updated], accountIDs: ids, settings: .init(), now: now + 2)
        let afterRestore = await transport.added.count
        XCTAssertEqual(afterRestore, 3)
        _ = await restored.process(snapshots: [], accountIDs: ids, settings: .init(banked: false, windows: false), now: now + 3)
        let afterDisable = await transport.pendingIDs()
        XCTAssertEqual(afterDisable, ["unrelated-session-alert"])
        _ = await restored.process(snapshots: [], accountIDs: ids, settings: .init(), now: now + 4)
        let afterReenable = await transport.pendingIDs()
        XCTAssertEqual(afterReenable.count, 2, "the future window is scheduled again")
        _ = await restored.process(snapshots: [], accountIDs: [], settings: .init(), now: now + 5)
        let afterRemoval = await transport.pendingIDs()
        XCTAssertEqual(afterRemoval, ["unrelated-session-alert"])
    }

    @MainActor
    func testDefaultsAreEnabledAndLiveCenterRefusesToStartInTestHost() {
        XCTAssertEqual(AppSettingDefinitions.notifiesOnBankedReset.read(from: PreferenceStore.shared), true)
        XCTAssertEqual(AppSettingDefinitions.notifiesOnUsageWindowReset.read(from: PreferenceStore.shared), true)
        XCTAssertEqual(AppSettingDefinitions.usageResetNotificationMinimumPercent.read(from: PreferenceStore.shared), 0)
        let center = UsageResetNotificationCenter()
        center.start()
        XCTAssertFalse(center.isStarted)
        XCTAssertTrue(PreferenceStore.isRedirected)
    }

    private func snapshot(
        account: String = "claude:one", count: Int?, credits: [AccountUsage.ResetCredit] = [],
        windows: [AccountUsage.Window] = [], seconds: TimeInterval = 0, source: AccountUsage.Source = .api
    ) -> UsageResetNotificationSnapshot {
        var usage = AccountUsage(windows: windows, planLabel: nil, observedAt: now + seconds, source: source)
        usage.resetCredits = count
        usage.resetCreditDetails = credits
        return UsageResetNotificationSnapshot(accountID: account, accountName: "One", providerName: "Claude Code", usage: usage)
    }

    private func credit(_ id: String, type: String = "codexRateLimits", remaining: Int = 1, expires: Date? = nil) -> AccountUsage.ResetCredit {
        AccountUsage.ResetCredit(id: id, title: "Reset", grantedAt: now - 60, expiresAt: expires,
                                 status: "available", resetType: type, remainingCount: remaining)
    }

    private func window(_ id: String, percent: Int, resets: Date? = nil) -> AccountUsage.Window {
        AccountUsage.Window(id: id, label: id, fraction: Double(percent) / 100, resetsAt: resets ?? now + 600, windowDuration: 18000)
    }
}

private actor ResetNotificationTestTransport: UsageResetNotificationTransport {
    private var pending: Set<String> = ["unrelated-session-alert"]
    private(set) var added: [UsageResetNotificationPlan] = []
    func pendingIDs() async -> Set<String> { pending }
    func deliveredIDs() async -> Set<String> { [] }
    func removePending(_ ids: [String]) async { pending.subtract(ids) }
    func removeDelivered(_ ids: [String]) async {}
    func authorize() async -> Bool { true }
    func add(_ plan: UsageResetNotificationPlan) async throws {
        pending.insert(plan.id)
        added.append(plan)
    }
}
