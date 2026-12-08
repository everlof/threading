import XCTest
@testable import Threading

/// Subagents start inside their parent's company (`companies.md` D5, D12), through the real
/// tool service: which login a child gets, when the owner's card asks, and when it does not.
///
/// Companies, logins and readings are stated: the service takes its companies and discovery as
/// closures and a usage service of the test's own, so nothing reads the user's companies or home.
@MainActor
final class SubagentCompanyTests: HostedStoreTestCase {

    // MARK: - Fixtures

    private static let sonda01 = account(.claude, "sonda-01", "Sonda01")
    private static let sonda02 = account(.claude, "sonda-02", "Sonda02")
    private static let sonda03 = account(.claude, "sonda03", "Sonda03")
    private static let sondaCodex = account(.codex, "sondacodex", "Sonda Codex")
    private static let rinda01 = account(.claude, "rinda01", "Rinda01")
    private static let logins = [sonda01, sonda02, sonda03, sondaCodex, rinda01]

    private static func account(_ provider: AgentKind, _ handle: String, _ name: String) -> AgentAccount {
        AgentAccount(provider: provider, handle: .named(handle),
                     configPath: "/nonexistent/\(provider.rawValue)/\(handle)", displayName: name)
    }

    private static func company(switches: Bool = true, startsOtherAgent: Bool = false) -> Company {
        Company(name: "Sonda", members: [sonda01.id, sonda02.id, sonda03.id, sondaCodex.id],
                switchesOnLimit: switches, startsOtherAgent: startsOtherAgent)
    }

    private static let rinda = Company(name: "Rinda", members: [rinda01.id])

    /// What the starts did: the plans launched, the cards put to the owner and the last answer.
    /// Every callback that records into it runs on the main thread.
    private final class Outcome: @unchecked Sendable {
        var launched: [ScheduledSessionPlan] = []
        var cards: [SubagentAccountApproval] = []
        var answer: MCPToolResult?
    }

    private struct Fixture {
        let parent: AgentSession
        let control: WorkspaceControlPlane
        let service: SupervisionCommandService
        let usage: AccountUsageService
        let outcome: Outcome
    }

    /// A Claude parent on sonda-01 running Opus, its project, and a service whose readings are
    /// `fractions` by handle: what each login's five-hour window is at.
    private func fixture(
        companies: [Company],
        fractions: [String: Double],
        denyCards: Bool = true
    ) throws -> Fixture {
        let projects = ProjectStore.shared
        let project = try XCTUnwrap(projects.addProject(folderURL: URL(fileURLWithPath: NSTemporaryDirectory())))
        let parent = try XCTUnwrap(projects.addSession(
            to: project.id, kind: .claude, accountHandle: Self.sonda01.handle,
            model: "claude-opus-5-5", usesNativeUI: true, title: "Parent"
        ))
        let control = WorkspaceControlPlane(dependencies: .init(
            session: { projects.session(withID: $0) }, projectForSession: { projects.project(forSessionID: $0) },
            activity: { _ in .working }, surface: { _ in .chat },
            deliver: { _, _, done in done(.sentNow) }, steer: { _, _ in .steered },
            armWatch: { _, _, timeout in .armed(awaiting: .turnSettled, expiresAfter: timeout) },
            grants: { ControlGrantStore.shared.storedGrants(for: $0) }))
        let usage = AccountUsageService(observesActivity: false, fetcher: { account in
            let now = Date()
            return AccountUsage(windows: [.init(id: "5h", label: "Five hours",
                fraction: fractions[account.handle.name] ?? 0.2,
                resetsAt: now.addingTimeInterval(3_600), windowDuration: 18_000)],
                planLabel: nil, observedAt: now, source: .api)
        })
        let outcome = Outcome()
        let actions = SupervisionActionRegistry()
        actions.register(.init(
            spawn: { _, _, _, _ in .failure(.init("Unused")) },
            spawnSubagent: { plan, _, _, _ in
                outcome.launched.append(plan)
                return .success(AgentSession(kind: plan.kind, title: "Child", accountHandle: plan.accountHandle))
            },
            resume: { _ in false }, move: { _, _, _ in .failure(.init("Unused")) },
            finish: { _, _ in false },
            approveSubagentAccount: { request in
                outcome.cards.append(request)
                if denyCards { request.deny() }
            }
        ))
        let service = SupervisionCommandService(projects: projects, control: control,
            grants: .shared, subscriptions: .shared, usage: usage, transcriptUsage: .shared,
            actions: actions, accounts: { kind in Self.logins.filter { $0.provider == kind } },
            companies: { companies }, refreshPosture: { _, done in done() })
        return Fixture(parent: parent, control: control, service: service, usage: usage, outcome: outcome)
    }

    private func start(_ json: String, in fixture: Fixture) async throws -> MCPToolResult {
        let arguments = try JSONDecoder().decode(StartSubagentArguments.self, from: Data(json.utf8))
        let finished = expectation(description: "start answered")
        let outcome = fixture.outcome
        outcome.answer = nil
        fixture.service.startSubagent(arguments, for: fixture.parent.id) { result in
            outcome.answer = result
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 5)
        return try XCTUnwrap(outcome.answer)
    }

    // MARK: - D5: The Company's Pick

    func testASpentParentLoginsSubagentStartsOnTheCompanysPickWithoutACard() async throws {
        let fixture = try fixture(companies: [Self.company(), Self.rinda],
                                  fractions: ["sonda-01": 0.97, "sonda-02": 0.2, "rinda01": 0.01])

        let result = try await start(#"{"brief":"Review the login API"}"#, in: fixture)

        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(fixture.outcome.cards.isEmpty, "the company's switch is the owner's consent")
        XCTAssertEqual(fixture.outcome.launched.map(\.accountHandle), [Self.sonda02.handle])
        XCTAssertEqual(fixture.outcome.launched.first?.model, "claude-opus-5-5")
        XCTAssertTrue(result.text.contains("company “Sonda”"), result.text)
    }

    func testWithoutACompanyTheSubagentKeepsItsParentsLogin() async throws {
        let fixture = try fixture(companies: [], fractions: ["sonda-01": 0.5, "sonda-02": 0.01])

        let result = try await start(#"{"brief":"Review"}"#, in: fixture)

        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(fixture.outcome.launched.map(\.accountHandle), [Self.sonda01.handle])
    }

    func testACompanyThatDoesNotSwitchKeepsTheParentsLoginAndItsCard() async throws {
        let fixture = try fixture(companies: [Self.company(switches: false)],
                                  fractions: ["sonda-01": 0.5, "sonda-02": 0.01])

        let inherited = try await start(#"{"brief":"Review"}"#, in: fixture)
        XCTAssertFalse(inherited.isError, inherited.text)
        XCTAssertEqual(fixture.outcome.launched.map(\.accountHandle), [Self.sonda01.handle])

        let named = try await start(#"{"brief":"Review","plan":{"account":"sonda-02"}}"#, in: fixture)
        XCTAssertTrue(named.isError)
        XCTAssertEqual(fixture.outcome.cards.map(\.plan.accountHandle), [Self.sonda02.handle])
        XCTAssertEqual(fixture.outcome.launched.count, 1)
    }

    // MARK: - Approval

    func testASameCompanyLoginNeedsNoCardAndAnotherCompanysDoes() async throws {
        let fixture = try fixture(companies: [Self.company(), Self.rinda],
                                  fractions: ["sonda-01": 0.5, "sonda03": 0.3, "rinda01": 0.1])

        let sameCompany = try await start(#"{"brief":"Review","plan":{"account":"sonda03"}}"#, in: fixture)
        XCTAssertFalse(sameCompany.isError, sameCompany.text)
        XCTAssertTrue(fixture.outcome.cards.isEmpty)
        XCTAssertEqual(fixture.outcome.launched.map(\.accountHandle), [Self.sonda03.handle])

        let otherCompany = try await start(#"{"brief":"Review","plan":{"account":"rinda01"}}"#, in: fixture)
        XCTAssertTrue(otherCompany.isError, "the owner denied the card")
        XCTAssertEqual(fixture.outcome.cards.map(\.plan.accountHandle), [Self.rinda01.handle])
        XCTAssertEqual(fixture.outcome.launched.count, 1)
    }

    func testAnotherAgentStillAsksAndProposesTheCompanysLoginOfIt() async throws {
        let fixture = try fixture(companies: [Self.company(), Self.rinda], fractions: [:])

        let result = try await start(#"{"brief":"Second opinion","plan":{"kind":"codex"}}"#, in: fixture)

        XCTAssertTrue(result.isError, "denied")
        XCTAssertEqual(fixture.outcome.cards.map(\.plan.kind), [.codex])
        XCTAssertEqual(fixture.outcome.cards.map(\.plan.accountHandle), [Self.sondaCodex.handle])
        XCTAssertTrue(fixture.outcome.launched.isEmpty)
    }

    func testTheOwnersBlockStillWinsOverTheCompanysConsent() async throws {
        let fixture = try fixture(companies: [Self.company(), Self.rinda],
                                  fractions: ["sonda-01": 0.97, "sonda-02": 0.01, "sonda03": 0.3])
        XCTAssertTrue(ControlGrantStore.shared.blockDelegationAccount(
            sessionID: fixture.parent.id, provider: .claude, handle: Self.sonda02.handle))

        let named = try await start(#"{"brief":"Review","plan":{"account":"sonda-02"}}"#, in: fixture)
        XCTAssertTrue(named.isError)
        XCTAssertEqual(named.text, ControlRefusal.accountBlocked.toolWords)
        XCTAssertTrue(fixture.outcome.cards.isEmpty)
        XCTAssertTrue(fixture.outcome.launched.isEmpty)

        let picked = try await start(#"{"brief":"Review"}"#, in: fixture)
        XCTAssertFalse(picked.isError, picked.text)
        XCTAssertEqual(fixture.outcome.launched.map(\.accountHandle), [Self.sonda03.handle],
                       "the company's pick never lands on a login the owner blocked")
    }

    func testBestRanksOnlyInsideTheParentsCompany() async throws {
        let fixture = try fixture(companies: [Self.company(), Self.rinda],
                                  fractions: ["sonda-01": 0.6, "sonda-02": 0.4, "sonda03": 0.5, "rinda01": 0.01])

        let result = try await start(#"{"brief":"Review","plan":{"account":"best"}}"#, in: fixture)

        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(fixture.outcome.cards.isEmpty)
        XCTAssertEqual(fixture.outcome.launched.map(\.accountHandle), [Self.sonda02.handle],
                       "Rinda's emptier login is outside the company")
    }

    // MARK: - D12

    func testEverySpentLoginOfTheAgentMovesANoProviderSubagentOnlyWhenTheCompanyLetsIt() async throws {
        let spent = ["sonda-01": 0.97, "sonda-02": 0.97, "sonda03": 0.98, "sondacodex": 0.1, "rinda01": 0.01]

        let moving = try fixture(companies: [Self.company(startsOtherAgent: true), Self.rinda], fractions: spent)
        let moved = try await start(#"{"brief":"Review"}"#, in: moving)
        XCTAssertFalse(moved.isError, moved.text)
        XCTAssertTrue(moving.outcome.cards.isEmpty, "the company's setting is the owner's consent")
        XCTAssertEqual(moving.outcome.launched.map(\.kind), [.codex])
        XCTAssertEqual(moving.outcome.launched.map(\.accountHandle), [Self.sondaCodex.handle])
        XCTAssertNil(moving.outcome.launched.first?.model, "a Claude model never reaches Codex")

        let named = try fixture(companies: [Self.company(startsOtherAgent: true), Self.rinda], fractions: spent)
        let kept = try await start(#"{"brief":"Review","plan":{"kind":"claude"}}"#, in: named)
        XCTAssertTrue(kept.isError, "a named agent is never moved; its own logins are spent")
        XCTAssertTrue(named.outcome.launched.isEmpty)

        let off = try fixture(companies: [Self.company(), Self.rinda], fractions: spent)
        let stayed = try await start(#"{"brief":"Review"}"#, in: off)
        XCTAssertTrue(stayed.isError, "off by default: the work stays on Claude, which is spent")
        XCTAssertTrue(off.outcome.launched.isEmpty)
        XCTAssertTrue(off.outcome.cards.isEmpty)
    }

    // MARK: - list_accounts

    func testListingAccountsNamesEachLoginsCompanyAndRanksOnlyInsideTheCallers() throws {
        let fixture = try fixture(companies: [Self.company(), Self.rinda], fractions: [:])
        XCTAssertNotNil(ControlGrantStore.shared.conferManager(sessionID: fixture.parent.id,
                                                               origin: .user(command: "test")))
        // Fresh readings, so the ranking has something to rank: Rinda's is the emptiest.
        let now = Date()
        for (login, fraction) in [(Self.sonda01, 0.5), (Self.sonda02, 0.3), (Self.sonda03, 0.4), (Self.rinda01, 0.01)] {
            fixture.usage.acceptAuthoritative(AccountUsage(windows: [.init(id: "5h", label: "Five hours",
                fraction: fraction, resetsAt: now.addingTimeInterval(3_600), windowDuration: 18_000)],
                planLabel: nil, observedAt: now, source: .api), for: login)
        }

        let listed = fixture.service.listAccounts(ListAccountsArguments(model: nil, kind: .claude),
                                                  for: fixture.parent.id)
        XCTAssertFalse(listed.isError, listed.text)
        let lines = listed.text.components(separatedBy: "\n")
        XCTAssertTrue(lines.first?.contains("company “Sonda”") == true, listed.text)
        let rinda = try XCTUnwrap(lines.first { $0.contains(Self.rinda01.id.rawValue) })
        XCTAssertTrue(rinda.contains("company “Rinda”"), rinda)
        XCTAssertFalse(rinda.contains("best rank"), "best never leaves the caller's company")
        XCTAssertTrue(rinda.contains("owner consent required"), rinda)
        let sonda02 = try XCTUnwrap(lines.first { $0.contains(Self.sonda02.id.rawValue) })
        XCTAssertTrue(sonda02.contains("company “Sonda”"), sonda02)
        XCTAssertTrue(sonda02.contains("best rank"), sonda02)
        XCTAssertTrue(sonda02.contains("without asking"), sonda02)

        let off = try self.fixture(companies: [], fractions: [:])
        XCTAssertNotNil(ControlGrantStore.shared.conferManager(sessionID: off.parent.id,
                                                               origin: .user(command: "test")))
        let plain = off.service.listAccounts(ListAccountsArguments(model: nil, kind: .claude), for: off.parent.id)
        XCTAssertFalse(plain.text.contains("company"), "companies off: the listing is as before")
    }
}
