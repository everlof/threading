import XCTest
@testable import Threading

/// A model-scoped window's number is only as fresh as the evidence it was read from, and every
/// reader gets that from the reading itself rather than from a rule of its own.
///
/// The fixtures follow two real logins as `UsageLimitHistory` recorded them.
/// `claude-everlof-gmail-com` on 2026-11-25: the API read its Fable week at 84% at 04:01; at 06:37
/// the keychain read fell through to the status-line feed, the CLI's saved snapshot backfilled
/// Fable at 0% for the same week, and at 10:44 the limit strip offered the login to a refused
/// Fable chat as `7d 54% · 7d Fable 0%`. `claude-sonda03` on 2026-11-30: the API reported Fable at
/// 100% until 00:19, the feed took over at 00:28 with a snapshot the CLI had saved at 0% on the
/// week's first day, and the login read as a measured 0% for the rest of that week. The everlof
/// snapshot's own stamp was not recorded, so it is placed on its week's first day, which is all a
/// 0% beside that week's reset can mean.
@MainActor
final class UsageEvidenceAgeTests: XCTestCase {

    // MARK: - Fixture

    private enum Fixture {
        static let fable = "Fable"
        static let fableModel = "claude-fable-5-2"
        static let account = AccountID(
            provider: .claude,
            handle: AccountHandle(storedName: "claude-everlof-gmail-com")
        )

        /// The everlof week: it reset on 2026-11-26 at 14:00 Stockholm time.
        static let weekResets = date("2026-11-26T13:00:00Z")
        /// The CLI's saved snapshot, placed on the week's first day.
        static let snapshotAt = date("2026-11-19T19:00:00Z")
        static let apiAt = date("2026-11-25T03:01:58Z")
        static let feedAt = date("2026-11-25T05:37:58Z")

        static func date(_ text: String) -> Date {
            ISO8601DateFormatter().date(from: text)!
        }

        static func weekly(_ fraction: Double?) -> AccountUsage.Window {
            AccountUsage.Window(
                id: UsageDefaults.weeklyWindowID,
                label: UsageDefaults.weeklyLabel,
                fraction: fraction,
                resetsAt: weekResets,
                windowDuration: UsageDefaults.sevenDaySeconds
            )
        }

        static func fableWeek(_ fraction: Double?, resetsAt: Date? = weekResets) -> AccountUsage.Window {
            AccountUsage.Window(
                id: fable,
                label: "\(UsageDefaults.weeklyLabel)\(UsageDefaults.segmentSeparator)\(fable)",
                fraction: fraction,
                resetsAt: resetsAt,
                windowDuration: UsageDefaults.sevenDaySeconds,
                scopeName: fable
            )
        }

        static func reading(
            at observedAt: Date,
            source: AccountUsage.Source,
            weekly: Double,
            fable: Double? = nil
        ) -> AccountUsage {
            var usage = AccountUsage(
                windows: [Self.weekly(weekly)],
                planLabel: nil,
                observedAt: observedAt,
                source: source
            )
            if let fable { usage.modelWindows = [fableWeek(fable)] }
            return usage
        }

        /// The status-line feed, which carries no scoped window, with the CLI's snapshot behind it.
        static func feedWithSnapshot(fable: Double, savedAt: Date = snapshotAt) -> AccountUsage? {
            ClaudeUsageFetcher.newestLocalReading(
                feeds: [reading(at: feedAt, source: .localCache, weekly: 0.46)],
                profile: reading(at: savedAt, source: .profileSnapshot, weekly: 0, fable: fable),
                at: feedAt
            )
        }

        static func escapeCandidate(_ usage: AccountUsage?) -> LimitEscapeRanking.Candidate {
            LimitEscapeRanking.Candidate(accountID: account, usage: usage)
        }

        static func orderCandidate(_ reading: AccountUsageReading) -> ProjectAccountOrder.Candidate {
            ProjectAccountOrder.Candidate(
                accountID: account,
                presence: .enabled,
                reading: reading,
                model: fableModel
            )
        }
    }

    // MARK: - A Number Older Than Its Reading

    /// The regression: a snapshot's 0% from the first day of the week, carried onto the feed,
    /// read as a fresh measurement and made a spent login the strip's best offer.
    func testASnapshotsLowScopedNumberOnAFresherFeedIsUnknownNotRoom() throws {
        let reading = try XCTUnwrap(Fixture.feedWithSnapshot(fable: 0))
        let fable = try XCTUnwrap(reading.modelWindows.first)

        XCTAssertEqual(fable.id, Fixture.fable, "the window stays on screen")
        XCTAssertNil(fable.fraction, "a 0% saved days earlier is not a measurement")
        XCTAssertEqual(fable.observedAt, Fixture.snapshotAt)
        XCTAssertEqual(
            reading.compactSummary(at: Fixture.feedAt, metering: Fixture.fableModel),
            "7d 46% · 7d Fable \(UsageDefaults.unknownValue)"
        )

        // The strip's ranking and the policy's eligibility refuse a login nothing proves has room.
        let candidate = Fixture.escapeCandidate(reading)
        XCTAssertFalse(LimitEscapeRanking.hasHeadroom(candidate, metering: Fixture.fableModel, at: Fixture.feedAt))
        XCTAssertNil(LimitEscapeRanking.best(among: [candidate], metering: Fixture.fableModel, at: Fixture.feedAt))

        // A project's pick may still start there, but never on the strength of that room.
        let order = Fixture.orderCandidate(.current(reading))
        XCTAssertEqual(ProjectAccountOrder.state(of: order, at: Fixture.feedAt), .unverified)
        XCTAssertNil(ProjectAccountOrder.room(of: order, at: Fixture.feedAt))
    }

    /// The shipped asymmetry, kept: a saved number at the spent line still proves the login out.
    func testASnapshotsScopedNumberAtTheSpentLineStillProvesTheLoginOut() throws {
        let reading = try XCTUnwrap(Fixture.feedWithSnapshot(fable: 1))
        let fable = try XCTUnwrap(reading.modelWindows.first)

        XCTAssertEqual(fable.fraction, 1)
        XCTAssertEqual(fable.observedAt, Fixture.snapshotAt)
        XCTAssertEqual(
            ProjectAccountOrder.state(of: Fixture.orderCandidate(.current(reading)), at: Fixture.feedAt),
            .spent(until: Fixture.weekResets, cause: .provider)
        )
        XCTAssertFalse(LimitEscapeRanking.hasHeadroom(
            Fixture.escapeCandidate(reading),
            metering: Fixture.fableModel,
            at: Fixture.feedAt
        ))
    }

    /// The rule must not turn every backfill into an unknown: a snapshot the CLI saved as recently
    /// as a fetched reading is served is as good as the feed beside it.
    func testASnapshotAsRecentAsTheFeedStatesItsNumber() throws {
        let savedAt = Fixture.feedAt.addingTimeInterval(-UsageDefaults.evidenceTolerance / 2)
        let reading = try XCTUnwrap(Fixture.feedWithSnapshot(fable: 0.3, savedAt: savedAt))

        XCTAssertEqual(reading.modelWindows.first?.fraction, 0.3)
        XCTAssertTrue(LimitEscapeRanking.hasHeadroom(
            Fixture.escapeCandidate(reading),
            metering: Fixture.fableModel,
            at: Fixture.feedAt
        ))
        XCTAssertEqual(
            ProjectAccountOrder.state(of: Fixture.orderCandidate(.current(reading)), at: Fixture.feedAt),
            .usable
        )
    }

    // MARK: - A Newer Reading Is Not Overridden

    /// The cached reading is replaced wholesale on every fetch, so the API's newer number for the
    /// window was thrown away for the snapshot's older one. It is kept now, as the floor it is.
    func testANewerAPIReadingOfAScopedWindowOutlivesAnOlderBackfill() throws {
        let api = Fixture.reading(at: Fixture.apiAt, source: .api, weekly: 0.45, fable: 1)
        let feed = try XCTUnwrap(Fixture.feedWithSnapshot(fable: 0))

        let held = AccountUsageReading.current(api).recording(.success(feed))

        guard case .current(let usage) = held else { return XCTFail("a success reads as current") }
        let fable = try XCTUnwrap(usage.modelWindows.first)
        XCTAssertEqual(fable.fraction, 1, "the API's 100% is not traded for the snapshot's 0%")
        XCTAssertEqual(fable.observedAt, Fixture.apiAt)
        XCTAssertEqual(usage.windows, feed.windows, "the account's own windows are the feed's")
        XCTAssertEqual(
            ProjectAccountOrder.state(of: Fixture.orderCandidate(held), at: Fixture.feedAt),
            .spent(until: Fixture.weekResets, cause: .provider)
        )
        XCTAssertFalse(LimitEscapeRanking.hasHeadroom(
            Fixture.escapeCandidate(usage),
            metering: Fixture.fableModel,
            at: Fixture.feedAt
        ))
    }

    /// The everlof morning itself: 84% from the API two and a half hours earlier is no longer a
    /// number this reading can state, and it is certainly not the snapshot's 0%.
    func testAnOlderAPINumberBelowTheSpentLineIsUnknownRatherThanReplaced() throws {
        let api = Fixture.reading(at: Fixture.apiAt, source: .api, weekly: 0.45, fable: 0.84)
        let feed = try XCTUnwrap(Fixture.feedWithSnapshot(fable: 0))

        let usage = try XCTUnwrap(AccountUsageReading.current(api).recording(.success(feed)).usage)
        let fable = try XCTUnwrap(usage.modelWindows.first)

        XCTAssertNil(fable.fraction)
        XCTAssertEqual(fable.observedAt, Fixture.apiAt, "the newer evidence is the one kept")
        XCTAssertFalse(LimitEscapeRanking.hasHeadroom(
            Fixture.escapeCandidate(usage),
            metering: Fixture.fableModel,
            at: Fixture.feedAt
        ))
    }

    /// A feed with no snapshot behind it states no scoped window at all. Dropping the API's would
    /// read as a login with no Fable limit, judged on its account windows alone.
    func testAWindowTheFeedCannotStateIsCarriedRatherThanDropped() throws {
        let api = Fixture.reading(at: Fixture.apiAt, source: .api, weekly: 0.45, fable: 1)
        let feed = Fixture.reading(at: Fixture.feedAt, source: .localCache, weekly: 0.46)

        let usage = feed.reconciled(after: api)

        XCTAssertEqual(usage.modelWindows.map(\.id), [Fixture.fable])
        XCTAssertEqual(usage.modelWindows.first?.fraction, 1)
        XCTAssertEqual(usage.modelWindows.first?.observedAt, Fixture.apiAt)
    }

    /// A source that states scoped windows itself is believed when it names none, and a fresh
    /// API number replaces an older one in either direction.
    func testAReadingThatStatesItsScopedWindowsIsBelieved() {
        let earlier = Fixture.reading(at: Fixture.apiAt, source: .api, weekly: 0.45, fable: 1)

        let withoutFable = Fixture.reading(at: Fixture.feedAt, source: .api, weekly: 0.46)
        XCTAssertTrue(withoutFable.reconciled(after: earlier).modelWindows.isEmpty)

        let reset = Fixture.reading(at: Fixture.feedAt, source: .api, weekly: 0.1, fable: 0.02)
        XCTAssertEqual(reset.reconciled(after: earlier), reset, "the newer measurement wins")
    }

    /// A floor means nothing past the end of the window it was measured in.
    func testACarriedWindowEndsWithItsWeek() {
        var api = Fixture.reading(at: Fixture.apiAt, source: .api, weekly: 0.45)
        api.modelWindows = [Fixture.fableWeek(1, resetsAt: Fixture.apiAt.addingTimeInterval(60))]
        let feed = Fixture.reading(at: Fixture.feedAt, source: .localCache, weekly: 0.46)

        XCTAssertTrue(feed.reconciled(after: api).modelWindows.isEmpty)
    }

    // MARK: - History

    /// History files observations. A window restated from older evidence is not one, and filing
    /// it under the feed's moment is how a snapshot's 0% sat in `UsageLimitHistory` as a fresh
    /// `claudeLocalCache` sample beside the API's 100%.
    func testACarriedWindowIsNotFiledAsANewSample() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("UsageEvidenceAgeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let history = UsageHistoryStore(directory: directory)
        let account = AgentAccount(
            provider: .claude,
            handle: Fixture.account.handle,
            configPath: directory.path
        )
        let feed = try XCTUnwrap(Fixture.feedWithSnapshot(fable: 1))

        history.record(feed, for: account)

        XCTAssertEqual(history.samples(for: account, windowID: UsageDefaults.weeklyWindowID).count, 1)
        XCTAssertTrue(history.samples(for: account, windowID: Fixture.fable).isEmpty)
    }
}
