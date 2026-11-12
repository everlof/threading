import XCTest
@testable import Threading

final class ClaudeResetInventoryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testMixedGrantsCountUsesAndPreserveIndependentExpiries() throws {
        let usage = try decode("""
        {"eligible": true, "grants": [
          {"id":"full", "label":"Full reset", "resets_left":1,
           "clears":["five_hour","seven_day"], "ends_at":"2027-12-10T22:00:00Z"},
          {"id":"fable", "label":"Fable reset", "resets_left":3,
           "clears":["seven_day_overage_included"], "ends_at":"2028-03-08T22:00:00Z",
           "usable_now":false}
        ]}
        """)
        XCTAssertEqual(usage.resetCredits, 4)
        XCTAssertEqual(usage.resetCreditDetails.map(\.remainingCount), [1, 3])
        XCTAssertEqual(usage.resetCreditDetails.map(\.resetType), ["claudeLimit", "claudeFable"])
        XCTAssertEqual(usage.resetCreditDetails.last?.usableNow, false)
        XCTAssertEqual(usage.nextExpiringResetCredit?.id, "full")
        let afterFullExpiry = try XCTUnwrap(UsageHTTP.parseISO8601("2027-12-11T00:00:00Z"))
        XCTAssertEqual(usage.bankedResetCount(at: afterFullExpiry), 3)
    }

    func testMissingMalformedAndOversizedInventoryDoNotEraseUsageOrClaimZero() throws {
        let grant = """
        {"id":"duplicate", "resets_left":1, "clears":[]}
        """
        for block in [
            "null", "{}", "42", "{\"eligible\":true}",
            "{\"eligible\":true,\"grants\":[\(grant),\(grant)]}",
            "{\"eligible\":true,\"grants\":[{\"id\":\"bad\",\"resets_left\":-1,\"clears\":[]}]}",
            "{\"eligible\":true,\"grants\":[{\"id\":\"bad\",\"resets_left\":1,\"clears\":[],\"ends_at\":\"invalid\"}]}"
        ] {
            let usage = try decode(block)
            XCTAssertNil(usage.resetCredits, block)
            XCTAssertEqual(usage.windows.first?.fraction, 0.88)
        }
        let grants = (0...UsageResetDefaults.maximumGrants).map {
            "{\"id\":\"grant-\($0)\",\"resets_left\":1,\"clears\":[]}"
        }.joined(separator: ",")
        XCTAssertNil(try decode("{\"eligible\":true,\"grants\":[\(grants)]}").resetCredits)
    }

    func testZeroExpiredAndPausedGrantsHaveDifferentMeanings() throws {
        XCTAssertEqual(try decode("{\"eligible\":false}").resetCredits, 0)
        XCTAssertEqual(try decode("{\"eligible\":true,\"grants\":[]}").resetCredits, 0)
        let usage = try decode("""
        {"eligible":true,"grants":[
          {"id":"expired","resets_left":2,"clears":[],"ends_at":"2020-01-01T00:00:00Z"},
          {"id":"used","resets_left":0,"clears":[]},
          {"id":"paused","resets_left":3,"clears":[],"paused":true}
        ]}
        """)
        XCTAssertEqual(usage.bankedResetCount(at: now), 3)
        XCTAssertEqual(usage.resetCreditDetails.filter { $0.isAvailable(at: now) }.map(\.id), ["paused"])
        XCTAssertEqual(usage.resetCreditDetails.last?.usableNow, false)
    }

    func testCodexCountOnlyAndExpiredDetailPreserveUnknownVersusZero() {
        var usage = AccountUsage(windows: [], planLabel: nil, observedAt: now, source: .api)
        XCTAssertNil(usage.bankedResetCount(at: now))
        usage.resetCredits = 3
        XCTAssertEqual(usage.bankedResetCount(at: now), 3)
        usage.resetCreditDetails = [.init(
            id: "expires", title: "Full reset", grantedAt: nil,
            expiresAt: now + 60, status: "available"
        )]
        XCTAssertEqual(usage.bankedResetCount(at: now + 60), 2)
    }

    func testRequestOptsIntoReadOnlyResetInventory() throws {
        let url = try XCTUnwrap(URLComponents(string: ClaudeUsageDefaults.usageEndpoint))
        XCTAssertEqual(url.host, "api.anthropic.com")
        XCTAssertEqual(url.path, "/api/oauth/usage")
        XCTAssertEqual(url.queryItems?.first { $0.name == "cedar_ember" }?.value, "1")
        XCTAssertEqual(url.queryItems?.first { $0.name == "skip_spend" }?.value, "1")
        XCTAssertEqual(ClaudeUsageDefaults.userAgent, "claude-code/2.1.312")
    }

    func testShippingFallbackFetchCarriesResetInventoryFromTheCLIProfile() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stamp = Date().addingTimeInterval(-60).timeIntervalSince1970 * 1_000
        try """
        {"cachedUsageUtilization":{"fetchedAtMs":\(stamp),"utilization":{
          "five_hour":{"utilization":88},
          "cedar_ember":{"eligible":true,"grants":[
            {"id":"full","label":"Full reset","resets_left":1,"clears":["seven_day"]},
            {"id":"fable","label":"Fable reset","resets_left":3,"clears":["seven_day_overage_included"]}
          ]}
        }}}
        """.write(to: directory.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)
        let account = AgentAccount(provider: .claude, handle: AccountHandle(storedName: "reset-fixture"),
                                   configPath: directory.path)
        let usage = try await ClaudeUsageFetcher.fetch(account: account)
        XCTAssertEqual(usage.source, .profileSnapshot)
        XCTAssertEqual(usage.resetCredits, 4)
        XCTAssertEqual(usage.resetCreditDetails.map(\.title), ["Full reset", "Fable reset"])
    }

    private func decode(_ block: String) throws -> AccountUsage {
        let data = Data("""
        {"five_hour":{"utilization":88},"cedar_ember":\(block)}
        """.utf8)
        let document = try UsageHTTP.snakeCaseDecoder().decode(ClaudeUtilization.self, from: data)
        var usage = AccountUsage(
            windows: document.accountWindows(), planLabel: nil, observedAt: now, source: .api
        )
        document.cedarEmber?.apply(to: &usage, at: now)
        return usage
    }
}
