import XCTest
@testable import Threading

/// The one rule that turns logins into the sections an account list shows.
@MainActor
final class AccountGroupingTests: XCTestCase {

    private let sonda01 = CompanyFixture.account(.claude, .named("claude-sonda-01"), "Sonda01")
    private let sonda02 = CompanyFixture.account(.claude, .named("claude-sonda-02"), "Sonda02")
    private let sonda10 = CompanyFixture.account(.claude, .named("claude-sonda-10"), "Sonda10")
    private let sondaCodex = CompanyFixture.account(.codex, .named("codex-sondacodex"), "SondaCodex")
    private let rinda01 = CompanyFixture.account(.claude, .named("claude-rinda01"), "rinda01")
    private let rindaVentures = CompanyFixture.account(
        .codex, .named("codex-openai-01-rinda-ventures"), "Rinda Ventures"
    )
    private let david = CompanyFixture.account(.claude, .standard, "David")
    private let festina = CompanyFixture.account(.codex, .named("codex-festina"), "festina")

    private var everyone: [AgentAccount] {
        [festina, sondaCodex, rinda01, david, sonda10, rindaVentures, sonda02, sonda01]
    }

    // MARK: - Sections

    func testCompaniesComeByNameTheWayFinderOrdersThemAndOtherAccountsComeLast() {
        let second = Company(name: "Sonda2", members: [sonda02.id])
        let tenth = Company(name: "Sonda10", members: [sonda10.id])
        let acme = Company(name: "acme", members: [rinda01.id])

        let sections = AccountGrouping.sections(
            for: [sonda10, david, rinda01, sonda02],
            companies: [tenth, second, acme],
            isEnabled: true
        )

        XCTAssertEqual(sections.map(\.company?.name), ["acme", "Sonda2", "Sonda10", nil])
        XCTAssertEqual(sections.map { $0.accounts.map(\.displayName) }, [
            ["rinda01"], ["Sonda02"], ["Sonda10"], ["David"]
        ])
    }

    func testInsideASectionLoginsReadByPrintedNameWithProvidersMixed() {
        let sonda = Company(name: "Sonda", members: [sondaCodex.id, sonda10.id, sonda02.id, sonda01.id])
        let rinda = Company(name: "Rinda", members: [rindaVentures.id, rinda01.id])

        let sections = AccountGrouping.sections(for: everyone, companies: [sonda, rinda], isEnabled: true)

        XCTAssertEqual(sections.map(\.company?.id), [rinda.id, sonda.id, nil])
        XCTAssertEqual(
            sections[1].accounts.map(\.displayName),
            ["Sonda01", "Sonda02", "Sonda10", "SondaCodex"],
            "the company's own order is for choosing a login, not for listing them"
        )
        XCTAssertEqual(
            sections[0].accounts.map(\.id),
            AccountGrouping.ordered([rinda01, rindaVentures], account: { $0 }, printedName: { $0.displayName }).map(\.id)
        )
        XCTAssertEqual(sections[2].accounts.map(\.displayName), ["David", "festina"])
    }

    func testAnEmptySectionIsLeftOut() {
        let absent = Company(name: "Absent", members: [CompanyFixture.id("claude-somebody-else")])
        let sonda = Company(name: "Sonda", members: [sonda01.id, sonda02.id])

        XCTAssertEqual(
            AccountGrouping.sections(for: [sonda02, sonda01], companies: [absent, sonda], isEnabled: true),
            [AccountSection(company: sonda, accounts: [sonda01, sonda02])],
            "no company without logins here, and no Other accounts when every login has a company"
        )
        XCTAssertEqual(AccountGrouping.sections(for: [], companies: [sonda], isEnabled: true), [])
        XCTAssertEqual(AccountGrouping.sections(for: [], companies: [sonda], isEnabled: false), [])
    }

    func testMembershipIsTheCompaniesListsNotAStampALoginCarries() {
        let sonda = Company(name: "Sonda", members: [sonda01.id])
        let unstamped = sonda01
        let staleStamp = CompanyFixture.account(.claude, .named("claude-rinda02"), "rinda02", companyID: CompanyID())

        let sections = AccountGrouping.sections(for: [staleStamp, unstamped], companies: [sonda], isEnabled: true)

        XCTAssertEqual(sections.map(\.company?.id), [sonda.id, nil])
        XCTAssertEqual(sections.map { $0.accounts.map(\.id) }, [[unstamped.id], [staleStamp.id]])
    }

    // MARK: - Switched Off

    func testSwitchedOffIsOneSectionInTheOrderTheFleetReadsToday() {
        let sonda = Company(name: "Sonda", members: [sonda01.id, sondaCodex.id])
        let items = everyone.map {
            AccountUsageFleetItem(account: $0, reading: .notFetched, isCurrent: false, allowsHandoff: false)
        }
        let fleetOrder = AccountUsageFleetView.stablyOrdered(items) { $0.account.displayName }.map(\.account.id)

        for (companies, isEnabled) in [([sonda], false), ([], true), ([], false)] {
            let sections = AccountGrouping.sections(for: everyone, companies: companies, isEnabled: isEnabled)
            XCTAssertEqual(sections.count, 1)
            XCTAssertNil(sections.first?.company)
            XCTAssertEqual(sections.first?.accounts.map(\.id), fleetOrder)
        }
    }

    func testTheListsOwnConvenienceReadsTheSwitchBeforeTheStore() {
        let wasEnabled = CompanySettings.isEnabled
        defer { CompanySettings.isEnabled = wasEnabled }
        CompanySettings.isEnabled = false

        let sections = AccountGrouping.sections(for: everyone) { $0.displayName }

        XCTAssertEqual(sections.count, 1)
        XCTAssertNil(sections.first?.company)
    }

    // MARK: - The Order Every List Reads In

    func testTheSharedOrderIsTheFleetsOrderDigitsCountAndAHiddenNameKeepsItsPlace() {
        let names = ["work10", "work9", "Work2", "work01", "alias-c"]
        let logins = names.map { CompanyFixture.account(.claude, .named("claude-\($0)"), $0) }
        // A card whose appearance hides its name prints nothing; it keeps its alias's place.
        let printed: (AgentAccount) -> String = { $0.displayName == "alias-c" ? "" : $0.displayName }

        let ordered = AccountGrouping.ordered(logins, account: { $0 }, printedName: printed)

        XCTAssertEqual(ordered.map(\.displayName), ["alias-c", "work01", "Work2", "work9", "work10"])
        let items = logins.map {
            AccountUsageFleetItem(account: $0, reading: .notFetched, isCurrent: false, allowsHandoff: false)
        }
        XCTAssertEqual(
            AccountUsageFleetView.stablyOrdered(items) { printed($0.account) }.map(\.account.id),
            ordered.map(\.id)
        )
    }

    func testOnePrintedNameIsSettledByProviderThenIdentity() {
        let codex = CompanyFixture.account(.codex, .named("codex-work"), "Work")
        let claude = CompanyFixture.account(.claude, .named("claude-work"), "Work")
        let expected = [claude, codex].sorted {
            $0.provider.displayName < $1.provider.displayName
        }.map(\.id)

        for input in [[codex, claude], [claude, codex]] {
            XCTAssertEqual(
                AccountGrouping.ordered(input, account: { $0 }, printedName: { $0.displayName }).map(\.id),
                expected
            )
        }
    }
}
