import XCTest
@testable import Threading

/// Companies proposed from the families login names already fall into.
///
/// The roster is David's, as discovery named it on 2026-12-07: two payers' families and a
/// handful of logins that belong to nobody's company, one of which shares a surname with another.
final class CompanySuggestionsTests: XCTestCase {

    private static let roster: [AgentAccount] = [
        CompanyFixture.account(.claude, .named("claude-sonda-01"), "Sonda01"),
        CompanyFixture.account(.claude, .named("claude-sonda-02"), "Sonda02"),
        CompanyFixture.account(.claude, .named("claude-sonda03"), "Sonda03"),
        CompanyFixture.account(.codex, .named("codex-sondacodex"), "SondaCodex"),
        CompanyFixture.account(.claude, .named("claude-rinda01"), "rinda01"),
        CompanyFixture.account(.claude, .named("claude-rinda02"), "rinda02"),
        CompanyFixture.account(.claude, .named("claude-rinda03"), "rinda03"),
        CompanyFixture.account(.codex, .named("codex-openai-01-rinda-ventures"), "Rinda Ventures"),
        CompanyFixture.account(.claude, .named("claude-dblock"), "Daniel Block"),
        CompanyFixture.account(.claude, .standard, "David"),
        CompanyFixture.account(.codex, .standard, "Everlof"),
        CompanyFixture.account(.claude, .named("claude-everlof-gmail-com"), "everlof@gmail.com"),
        CompanyFixture.account(.claude, .named("claude-science"), "science"),
        CompanyFixture.account(.claude, .named("claude-vlundborg"), "vlundborg"),
        CompanyFixture.account(.codex, .named("codex-festina"), "festina")
    ]

    private static func logins(_ names: String...) -> [AgentAccount] {
        names.map { name in roster.first { $0.displayName == name }! }
    }

    // MARK: - The Roster

    func testTheRosterSuggestsSondaAndRindaAndNothingElse() {
        let suggestions = CompanySuggestions.suggestions(for: Self.roster, companies: [])

        XCTAssertEqual(suggestions.map(\.name), ["Rinda", "Sonda"])
        XCTAssertEqual(suggestions.map(\.familyWord), ["rinda", "sonda"])
        let rinda = Self.logins("rinda01", "rinda02", "rinda03", "Rinda Ventures")
        let sonda = Self.logins("Sonda01", "Sonda02", "Sonda03", "SondaCodex")
        XCTAssertEqual(
            suggestions.first?.accounts,
            AccountGrouping.ordered(rinda, account: { $0 }, printedName: { $0.displayName }),
            "Codex's rinda-ventures login joins the Claude rinda logins, in the order lists read"
        )
        XCTAssertEqual(
            suggestions.last?.accounts,
            AccountGrouping.ordered(sonda, account: { $0 }, printedName: { $0.displayName })
        )
        XCTAssertEqual(suggestions.map(\.existingCompanyID), [nil, nil])
    }

    func testUnrelatedLoginsAreNeverLumpedTogether() {
        let suggested = Set(
            CompanySuggestions.suggestions(for: Self.roster, companies: []).flatMap(\.members)
        )
        let unrelated = Self.logins(
            "Daniel Block", "David", "Everlof", "everlof@gmail.com", "science", "vlundborg", "festina"
        )
        for login in unrelated {
            XCTAssertFalse(suggested.contains(login.id), "\(login.displayName) was put in a family")
        }
        XCTAssertTrue(
            CompanySuggestions.suggestions(for: unrelated, companies: []).isEmpty,
            "an address at a public mailbox shares no family with the surname before its @"
        )
    }

    func testTheSuggestionsDoNotDependOnTheOrderLoginsArriveIn() {
        let expected = CompanySuggestions.suggestions(for: Self.roster, companies: [])
        let permutations: [[AgentAccount]] = [
            Array(Self.roster.reversed()),
            Array(Self.roster[7...]) + Array(Self.roster[..<7])
        ]
        for permutation in permutations {
            XCTAssertEqual(CompanySuggestions.suggestions(for: permutation, companies: []), expected)
        }
    }

    // MARK: - Logins Already In A Company

    func testALoginInACompanyIsNeverSuggestedAgainAndASameNamedCompanyIsOffered() throws {
        let sonda = Company(name: "Sonda AB", members: Self.logins("Sonda01", "Sonda02").map(\.id))

        let suggestions = CompanySuggestions.suggestions(for: Self.roster, companies: [sonda])
        let sondaFamily = try XCTUnwrap(suggestions.first { $0.familyWord == "sonda" })
        XCTAssertEqual(Set(sondaFamily.members), Set(Self.logins("Sonda03", "SondaCodex").map(\.id)))
        XCTAssertEqual(sondaFamily.existingCompanyID, sonda.id, "the rest of the family joins Sonda AB")

        var whole = sonda
        whole.members += Self.logins("Sonda03").map(\.id)
        XCTAssertNil(
            CompanySuggestions.suggestions(for: Self.roster, companies: [whole])
                .first { $0.familyWord == "sonda" },
            "one login left over is a login, not a family"
        )
    }

    // MARK: - One Login's Family

    func testHowOneLoginsNamesAreRead() {
        let cases: [(name: String, handle: AccountHandle, family: String?, spelling: String?)] = [
            ("Sonda01", .named("claude-sonda-01"), "sonda", "Sonda"),
            ("SondaCodex", .named("codex-sondacodex"), "sonda", "Sonda"),
            ("sondacodex", .named("codex-sondacodex"), "sonda", "sonda"),
            ("Claude Sonda 04", .named("claude-x"), "sonda", "Sonda"),
            ("Rinda Ventures", .named("codex-openai-01-rinda-ventures"), "rinda", "Rinda"),
            ("codex-openai-01-rinda-ventures", .named("codex-openai-01-rinda-ventures"), "rinda", "rinda"),
            ("david@sonda.se", .named("claude-david-sonda-se"), "sonda", "sonda"),
            ("nova@mail.acme.co.uk", .named("claude-nova"), "acme", "acme"),
            ("everlof@gmail.com", .named("claude-everlof-gmail-com"), nil, nil),
            ("claude-everlof-gmail-com", .named("claude-everlof-gmail-com"), nil, nil),
            ("Everlöf", .standard, "everlof", "Everlöf"),
            ("Default", .standard, nil, nil),
            ("Default", .named("claude-sonda-04"), "sonda", nil),
            ("Codex", .named("codex-rinda04"), "rinda", nil),
            ("OpenAI", .named("codex-openai-01-rinda-ventures"), "rinda", nil),
            ("Q", .named("claude-q"), nil, nil),
            ("AIWork", .named("claude-aiwork"), "ai", "AI")
        ]
        for testCase in cases {
            let account = CompanyFixture.account(.claude, testCase.handle, testCase.name)
            let family = CompanySuggestions.family(of: account, printedName: testCase.name)
            XCTAssertEqual(family?.word, testCase.family, "\(testCase.name) / \(testCase.handle)")
            XCTAssertEqual(family?.spelling, testCase.spelling, "\(testCase.name) / \(testCase.handle)")
        }
    }

    func testAFamilyIsNamedTheWayItsLoginsMostOftenSpellIt() {
        let lowercase = [
            CompanyFixture.account(.claude, .named("claude-acme01"), "acme01"),
            CompanyFixture.account(.claude, .named("claude-acme02"), "acme02"),
            CompanyFixture.account(.codex, .named("codex-acme"), "ACME Codex")
        ]
        XCTAssertEqual(
            CompanySuggestions.suggestions(for: lowercase, companies: []).map(\.name), ["Acme"],
            "written mostly in lowercase, a family still heads a list with a capital"
        )

        let handlesOnly = [
            CompanyFixture.account(.claude, .named("claude-orbit-01"), "Default"),
            CompanyFixture.account(.codex, .named("codex-orbit"), "Codex")
        ]
        XCTAssertEqual(CompanySuggestions.suggestions(for: handlesOnly, companies: []).map(\.name), ["Orbit"])

        let printed = [
            CompanyFixture.account(.claude, .named("claude-one"), "x1"),
            CompanyFixture.account(.claude, .named("claude-two"), "x2")
        ]
        XCTAssertEqual(
            CompanySuggestions.suggestions(for: printed, companies: [], printedName: { _ in "Nova" })
                .map(\.name),
            ["Nova"],
            "the family is read from the name a list prints, not the alias"
        )
    }
}
