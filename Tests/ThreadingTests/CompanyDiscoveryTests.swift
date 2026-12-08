import XCTest
@testable import Threading

/// The real discovery path: it reads this Mac's logins without changing them, while the company
/// switch and the companies live in the hosted-test preference redirect, which teardown restores.
///
/// `CompanyStoreTests` pins the rule (`AgentAccountDiscovery.applyingPreferences`); this proves
/// the rosters every list is built from carry it, which a value test of the rule cannot see.
@MainActor
final class CompanyDiscoveryTests: XCTestCase {

    private var createdCompanies: [CompanyID] = []
    private var wasEnabled = false

    override func setUp() async throws {
        try await super.setUp()
        try XCTSkipUnless(
            PreferenceStore.isRedirected,
            "the company switch must never be written to the developer's own preferences"
        )
        wasEnabled = CompanySettings.isEnabled
    }

    override func tearDown() async throws {
        for id in createdCompanies { CompanyStore.shared.delete(id) }
        createdCompanies.removeAll()
        if PreferenceStore.isRedirected { CompanySettings.isEnabled = wasEnabled }
        try await super.tearDown()
    }

    func testTheRosterIsEveryProvidersListInProviderOrder() {
        let providers = AgentKind.allCases.filter(\.supportsAccounts)
        XCTAssertEqual(
            AgentAccountDiscovery.roster(),
            providers.flatMap { AgentAccountDiscovery.accounts(for: $0) }
        )
        XCTAssertEqual(
            AgentAccountDiscovery.roster(.listed),
            providers.flatMap { AgentAccountDiscovery.allAccounts(for: $0) }
        )
        XCTAssertEqual(
            AgentAccountDiscovery.roster(.discovered),
            providers.flatMap { AgentAccountDiscovery.everyAccount(for: $0) }
        )
        XCTAssertEqual(
            AgentAccountDiscovery.roster(.listed) { $0.supports(.anchoredUsageWindow) },
            providers
                .filter { $0.supports(.anchoredUsageWindow) }
                .flatMap { AgentAccountDiscovery.allAccounts(for: $0) }
        )
    }

    func testDiscoveredLoginsCarryTheirCompanyOnlyWhileCompaniesAreOn() throws {
        guard let login = AgentAccountDiscovery.roster(.discovered).first else {
            throw XCTSkip("this Mac has no login for discovery to find")
        }
        func stamped() -> AgentAccount? {
            AgentAccountDiscovery.everyAccount(for: login.provider).first { $0.id == login.id }
        }

        CompanySettings.isEnabled = false
        let company = try XCTUnwrap(CompanyStore.shared.create(named: "Discovery Fixture", members: [login.id]))
        createdCompanies.append(company.id)
        XCTAssertNotNil(stamped())
        XCTAssertNil(stamped()?.companyID, "switched off, no login carries a company")

        CompanySettings.isEnabled = true
        XCTAssertEqual(stamped()?.companyID, company.id)
        XCTAssertEqual(
            AgentAccountDiscovery.account(for: login.provider, handle: login.handle)?.companyID,
            company.id,
            "the lookup a session's login goes through carries it too"
        )
        XCTAssertEqual(
            AgentAccountDiscovery.roster(.discovered).filter { $0.companyID != nil }.map(\.id),
            [login.id]
        )

        CompanySettings.isEnabled = false
        XCTAssertNil(stamped()?.companyID)
    }
}
