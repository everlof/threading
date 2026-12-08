import AppKit
import XCTest
@testable import Threading

// MARK: - Fixture

/// Two companies and a login in neither, on two runtimes: the shapes `companies.md` D6 to D10
/// are decided over. Every value here is stated, never read from the developer's own companies,
/// logins or readings.
private enum CompanyRecoveryFixture {

    static let now = Date(timeIntervalSince1970: 1_770_000_000)

    static func login(_ name: String, _ provider: AgentKind = .claude) -> AccountID {
        AccountID(provider: provider, handle: .named(name))
    }

    static let sonda01 = login("sonda01")
    static let sonda02 = login("sonda02")
    static let sonda03 = login("sonda03")
    static let sondaCodex = login("sonda-codex", .codex)
    static let rinda01 = login("rinda01")
    static let rinda02 = login("rinda02")
    static let personal = login("personal")

    static let sondaID = CompanyID()
    static let rindaID = CompanyID()

    static func sonda(
        members: [AccountID] = [sonda01, sondaCodex, sonda02, sonda03],
        pick: ProjectAccountPick? = nil,
        switches: Bool = true
    ) -> Company {
        Company(id: sondaID, name: "Sonda", members: members, pick: pick, switchesOnLimit: switches)
    }

    static func rinda(switches: Bool = true) -> Company {
        Company(id: rindaID, name: "Rinda", members: [rinda01, rinda02], switchesOnLimit: switches)
    }

    @MainActor
    static func companies(_ stored: [Company], enabled: Bool = true) -> ProjectDefaultAccounts.Companies {
        ProjectDefaultAccounts.Companies(isEnabled: enabled, stored: { stored })
    }

    static func account(_ id: AccountID) -> AgentAccount {
        AgentAccount(provider: id.provider, handle: id.handle, configPath: "/tmp/.\(id.handle.name)")
    }

    // MARK: Readings

    static func window(
        _ id: String,
        fraction: Double?,
        resetsIn: TimeInterval?,
        length: TimeInterval = UsageDefaults.fiveHourSeconds,
        scopeName: String? = nil
    ) -> AccountUsage.Window {
        AccountUsage.Window(
            id: id,
            label: id,
            fraction: fraction,
            resetsAt: resetsIn.map { now.addingTimeInterval($0) },
            windowDuration: length,
            scopeName: scopeName
        )
    }

    static func usage(_ windows: [AccountUsage.Window]) -> AccountUsage {
        AccountUsage(windows: windows, planLabel: "Max", observedAt: now, source: .api)
    }

    /// A login out of usage until `resetsIn` from now.
    static func spent(_ id: AccountID, resetsIn: TimeInterval = 3600) -> LimitEscapeRanking.Candidate {
        LimitEscapeRanking.Candidate(
            accountID: id,
            usage: usage([window("5h", fraction: 1.0, resetsIn: resetsIn)])
        )
    }

    /// A login with room: `used` of a five-hour window that turns over in two hours.
    static func room(_ id: AccountID, used: Double = 0.1) -> LimitEscapeRanking.Candidate {
        LimitEscapeRanking.Candidate(
            accountID: id,
            usage: usage([window("5h", fraction: used, resetsIn: 2 * 3600)])
        )
    }

    static func unread(_ id: AccountID) -> LimitEscapeRanking.Candidate {
        LimitEscapeRanking.Candidate(accountID: id, usage: nil)
    }
}

// MARK: - The Chain

/// Session, checkout, the company of the chat's login, Settings (`companies.md` D6).
@MainActor
final class CompanyLimitRecoveryChainTests: XCTestCase {

    private typealias F = CompanyRecoveryFixture

    func testEachScopeAnswersInOrder() {
        struct Case {
            let name: String
            let session: LimitRecoveryPolicy?
            let project: LimitRecoveryPolicy?
            let company: Company?
            let app: LimitRecoveryPolicy
            let scope: LimitRecoveryScope
            let policy: LimitRecoveryPolicy
        }
        let sonda = F.sonda()
        let quiet = F.sonda(switches: false)
        let cases = [
            Case(name: "the chat's own answer wins", session: .waitForReset, project: .flagOnly,
                 company: sonda, app: .flagOnly, scope: .session, policy: .waitForReset),
            Case(name: "the checkout answers before the company", session: nil, project: .flagOnly,
                 company: sonda, app: .waitForReset, scope: .project, policy: .flagOnly),
            Case(name: "a switching company answers before Settings", session: nil, project: nil,
                 company: sonda, app: .flagOnly, scope: .company, policy: .resumeOnBestAccount),
            Case(name: "a company that does not switch answers nothing", session: nil, project: nil,
                 company: quiet, app: .waitForReset, scope: .app, policy: .waitForReset),
            Case(name: "a login in no company keeps today's chain", session: nil, project: nil,
                 company: nil, app: .flagOnly, scope: .app, policy: .flagOnly),
            Case(name: "a chat's named login is kept under a company", session: .resumeVia(F.sonda03),
                 project: nil, company: sonda, app: .flagOnly, scope: .session, policy: .resumeVia(F.sonda03)),
            Case(name: "a checkout's named login is kept over the company", session: nil,
                 project: .resumeVia(F.sonda02), company: sonda, app: .flagOnly, scope: .project,
                 policy: .resumeVia(F.sonda02))
        ]

        for row in cases {
            let answer = LimitRecoveryResolution.resolve(
                session: row.session,
                project: row.project,
                company: row.company,
                app: row.app
            )
            XCTAssertEqual(answer.scope, row.scope, row.name)
            XCTAssertEqual(answer.policy, row.policy, row.name)
            XCTAssertEqual(answer.company, row.scope == .company ? row.company : nil, row.name)
        }
    }

    /// Companies off, or the login in none: nothing holds it, so the chain is the three it was.
    func testCompaniesOffOrALoginInNoneLeaveTheChainAsItWas() {
        let sonda = F.sonda()
        let on = F.companies([sonda])
        let off = F.companies([sonda], enabled: false)

        XCTAssertEqual(on.holding(F.sonda01), sonda)
        XCTAssertNil(off.holding(F.sonda01), "switched off, no company answers")
        XCTAssertNil(on.holding(F.personal), "a login in no company")
        XCTAssertFalse(LimitRecoveryResolution.companiesMayAnswer(companies: off))
        XCTAssertTrue(LimitRecoveryResolution.companiesMayAnswer(companies: on))

        // A company whose switch is off still holds its logins (the boundary keeps the chat
        // among them) but answers nothing, and no checkout menu offers to follow it.
        let quiet = F.companies([F.sonda(switches: false)])
        XCTAssertEqual(quiet.holding(F.sonda01)?.id, F.sondaID)
        XCTAssertNil(quiet.switching(holding: F.sonda01))
        XCTAssertFalse(LimitRecoveryResolution.companiesMayAnswer(companies: quiet))
    }

    /// What each Inherit row names: the chat's names the company, the checkout's names the
    /// company for its chats on company logins, and nothing past the company names it.
    func testInheritRowsNameTheCompanyThatWouldAnswer() {
        struct Case {
            let name: String
            let beyond: LimitRecoveryScope
            let project: LimitRecoveryPolicy?
            let scope: LimitRecoveryScope
        }
        let sonda = F.sonda()
        let cases = [
            Case(name: "a chat follows its login's company", beyond: .session, project: nil, scope: .company),
            Case(name: "a chat follows its checkout first", beyond: .session, project: .waitForReset, scope: .project),
            Case(name: "a checkout's chats follow the company", beyond: .project, project: .waitForReset, scope: .company),
            Case(name: "past the company is Settings", beyond: .company, project: nil, scope: .app)
        ]
        for row in cases {
            let answer = LimitRecoveryResolution.inheritedAnswer(
                beyond: row.beyond,
                project: row.project,
                company: sonda,
                app: .flagOnly
            )
            XCTAssertEqual(answer.scope, row.scope, row.name)
            XCTAssertEqual(answer.company?.name, row.scope == .company ? "Sonda" : nil, row.name)
        }
    }

    /// Under a company a concrete row is the chat's own answer even where it matches the
    /// company's: the company can switch itself off. Elsewhere a match is still stored as nil.
    func testWritersKeepAConcreteChoiceUnderACompany() {
        let underCompany = LimitRecoveryResolution.Answer(
            scope: .company,
            policy: .resumeOnBestAccount,
            company: F.sonda()
        )
        let underSettings = LimitRecoveryResolution.Answer(scope: .app, policy: .flagOnly)

        XCTAssertEqual(
            LimitRecoveryResolution.sessionRecord(for: .resumeOnBestAccount, inheriting: underCompany),
            .resumeOnBestAccount
        )
        XCTAssertEqual(LimitRecoveryResolution.sessionRecord(for: .flagOnly, inheriting: underCompany), .flagOnly)
        XCTAssertNil(LimitRecoveryResolution.sessionRecord(for: .flagOnly, inheriting: underSettings))
        XCTAssertEqual(
            LimitRecoveryResolution.sessionRecord(for: .waitForReset, inheriting: underSettings),
            .waitForReset
        )

        XCTAssertNil(LimitRecoveryResolution.projectRecord(for: .flagOnly, app: .flagOnly, companiesMayAnswer: false))
        XCTAssertEqual(
            LimitRecoveryResolution.projectRecord(for: .flagOnly, app: .flagOnly, companiesMayAnswer: true),
            .flagOnly,
            "once a company could answer, a checkout's Settings-equal choice is its own"
        )
    }
}

// MARK: - The Boundary

/// Which logins an automatic move may try (`LimitRecoveryBoundary.resolve`).
final class CompanyLimitRecoveryBoundaryTests: XCTestCase {

    private typealias F = CompanyRecoveryFixture

    func testTheBoundaryTable() {
        struct Case {
            let name: String
            var current: AccountID = F.sonda01
            var destinations: [AccountID] = [F.sonda02, F.rinda01, F.personal, F.sonda03]
            var projectList: [AccountID]?
            var projectPick: ProjectAccountPick = .inOrder
            var company: Company?
            let source: LimitRecoveryBoundary.Source
            let accounts: [AccountID]
            let pick: ProjectAccountPick
        }
        let sonda = F.sonda()
        let pooled = F.sonda(pick: .mostRoom)
        let alone = F.sonda(members: [F.sonda01, F.sondaCodex])
        let cases = [
            Case(name: "only the company's logins of the chat's runtime, in its order", company: sonda,
                 source: .company(sonda, narrowedByProjectList: false),
                 accounts: [F.sonda02, F.sonda03], pick: .inOrder),
            Case(name: "the company's own pick", company: pooled,
                 source: .company(pooled, narrowedByProjectList: false),
                 accounts: [F.sonda02, F.sonda03], pick: .mostRoom),
            Case(name: "the project's own list narrows the company, in the list's order and pick",
                 projectList: [F.personal, F.sonda03, F.rinda01, F.sonda02], projectPick: .mostRoom,
                 company: sonda, source: .company(sonda, narrowedByProjectList: true),
                 accounts: [F.sonda03, F.sonda02], pick: .mostRoom),
            Case(name: "a list naming none of the company's logins never widens it",
                 projectList: [F.personal, F.rinda01], company: sonda,
                 source: .company(sonda, narrowedByProjectList: false),
                 accounts: [F.sonda02, F.sonda03], pick: .inOrder),
            Case(name: "a company login no move can reach is left out", destinations: [F.sonda03, F.personal],
                 company: sonda, source: .company(sonda, narrowedByProjectList: false),
                 accounts: [F.sonda03], pick: .inOrder),
            Case(name: "a company with no other login of this runtime names nothing", company: alone,
                 source: .company(alone, narrowedByProjectList: false), accounts: [], pick: .inOrder),
            Case(name: "no company: the project's own list", current: F.personal,
                 destinations: [F.sonda02, F.rinda01, F.sonda03],
                 projectList: [F.sonda02, F.personal, F.rinda01], projectPick: .inOrder,
                 source: .projectList, accounts: [F.sonda02, F.rinda01], pick: .inOrder),
            Case(name: "no company and no list: every other login by most room", current: F.personal,
                 destinations: [F.sonda02, F.rinda01], source: .everyOtherLogin,
                 accounts: [F.sonda02, F.rinda01], pick: .mostRoom),
            Case(name: "no company, a list of another runtime only: every other login", current: F.personal,
                 destinations: [F.sonda02, F.rinda01], projectList: [F.sondaCodex], source: .everyOtherLogin,
                 accounts: [F.sonda02, F.rinda01], pick: .mostRoom)
        ]

        for row in cases {
            let boundary = LimitRecoveryBoundary.resolve(
                current: row.current,
                destinations: row.destinations,
                projectList: row.projectList,
                projectPick: row.projectPick,
                company: row.company
            )
            XCTAssertEqual(boundary.source, row.source, row.name)
            XCTAssertEqual(boundary.accountIDs, row.accounts, row.name)
            XCTAssertEqual(boundary.pick, row.pick, row.name)
            XCTAssertFalse(boundary.accountIDs.contains(row.current), row.name)
        }
    }

    /// The journal records the list's kind and the company's id, never its name.
    func testTheJournalFieldsNameTheKindAndTheIDOnly() {
        let boundary = LimitRecoveryBoundary.resolve(
            current: F.sonda01,
            destinations: [F.sonda02],
            projectList: nil,
            projectPick: .inOrder,
            company: F.sonda()
        )
        XCTAssertEqual(boundary.recordFields, ["list": "company", "company": F.sondaID.uuidString])
        XCTAssertFalse(boundary.recordFields.values.contains("Sonda"))

        let outside = LimitRecoveryBoundary.resolve(
            current: F.personal,
            destinations: [F.sonda02],
            projectList: [F.sonda02],
            projectPick: .inOrder,
            company: nil
        )
        XCTAssertEqual(outside.recordFields, ["list": "project", "company": ""])
    }

    /// The boundary chooses where a move may go; the budget still decides whether it may go at
    /// all. Three moves a chat per rolling hour, company or not.
    func testTheBudgetStillApplies() {
        var budget = LimitRecoveryBudget()
        let sessionID = SessionID()
        for minute in 0..<LimitRecoveryDefaults.automaticMigrationAllowance {
            XCTAssertTrue(budget.admitMigration(for: sessionID, at: F.now.addingTimeInterval(Double(minute) * 60)))
        }
        XCTAssertEqual(LimitRecoveryDefaults.automaticMigrationAllowance, 3)
        XCTAssertEqual(LimitRecoveryDefaults.automaticMigrationWindow, 3600)
        XCTAssertFalse(budget.admitMigration(for: sessionID, at: F.now.addingTimeInterval(600)))
    }
}

// MARK: - The Login's Company Against The Project's

/// The conversation's content stays with the payer whose login it ran on: where the project's
/// company and the login's differ, the login's company bounds the move and answers the chain.
@MainActor
final class CompanyLimitRecoveryLiveBoundaryTests: HostedStoreTestCase {

    private typealias F = CompanyRecoveryFixture

    private var directory: URL?
    private var manager: StateManager?

    override func tearDown() async throws {
        manager?.closeDatabase()
        if let directory { try? FileManager.default.removeItem(at: directory) }
        try await super.tearDown()
    }

    private func store(holding session: AgentSession, projectCompany: CompanyID) -> (ProjectStore, Project) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("company-boundary-\(UUID().uuidString)", isDirectory: true)
        self.directory = directory
        var project = Project(name: "Rinda work", folderURL: URL(fileURLWithPath: "/tmp/company-boundary"))
        project.company = .company(projectCompany)
        project.sessions = [session]
        let manager = StateManager(appSupportDirectory: directory)
        self.manager = manager
        XCTAssertTrue(manager.saveProjectsState(ProjectsState(projects: [project])))
        return (ProjectStore(stateManager: manager), project)
    }

    func testTheLoginsCompanyWinsOverTheProjectsCompany() throws {
        let session = AgentSession(kind: .claude, title: "Sweep", accountHandle: F.sonda01.handle)
        let (store, project) = store(holding: session, projectCompany: F.rindaID)
        let destinations = [F.sonda02, F.rinda01, F.rinda02, F.personal].map(F.account)

        struct Case {
            let name: String
            let sondaSwitches: Bool
            let rindaSwitches: Bool
            let scope: LimitRecoveryScope
        }
        let cases = [
            Case(name: "the login's company answers", sondaSwitches: true, rindaSwitches: true, scope: .company),
            Case(name: "the project's company never answers for a login it does not hold",
                 sondaSwitches: false, rindaSwitches: true, scope: .app)
        ]
        for row in cases {
            let sonda = F.sonda(switches: row.sondaSwitches)
            let rinda = F.rinda(switches: row.rindaSwitches)
            let companies = F.companies([sonda, rinda])

            // The project's company is real here: it is where new work in this checkout starts.
            XCTAssertEqual(
                ProjectDefaultAccounts.list(forProjectID: project.id, in: store, companies: companies)?.source,
                .company(rinda),
                row.name
            )

            let boundary = LimitRecoveryBoundary.live(
                for: session,
                destinations: destinations,
                in: store,
                companies: companies
            )
            XCTAssertEqual(boundary.company?.id, F.sondaID, row.name)
            XCTAssertEqual(boundary.accountIDs, [F.sonda02], row.name)

            let answer = LimitRecoveryResolution.answer(forSessionID: session.id, in: store, companies: companies)
            XCTAssertEqual(answer.scope, row.scope, row.name)
            if row.scope == .company { XCTAssertEqual(answer.company?.id, F.sondaID, row.name) }
        }
    }
}

// MARK: - Waiting For The First Login Back

/// When the whole company is out (`companies.md` D8).
final class CompanyLimitRecoveryWaitTests: XCTestCase {

    private typealias F = CompanyRecoveryFixture

    func testTheSoonestKnownResetAcrossTheCompanyCurrentLoginIncluded() {
        struct Case {
            let name: String
            let current: LimitEscapeRanking.Candidate
            let others: [LimitEscapeRanking.Candidate]
            let login: AccountID?
            let resetsIn: TimeInterval?
        }
        let cases = [
            Case(name: "another login comes back first", current: F.spent(F.sonda01, resetsIn: 3 * 3600),
                 others: [F.spent(F.sonda02, resetsIn: 3600), F.spent(F.sonda03, resetsIn: 2 * 3600)],
                 login: F.sonda02, resetsIn: 3600),
            Case(name: "the current login comes back first", current: F.spent(F.sonda01, resetsIn: 1800),
                 others: [F.spent(F.sonda02, resetsIn: 3600)], login: F.sonda01, resetsIn: 1800),
            Case(name: "a tie keeps the current login", current: F.spent(F.sonda01, resetsIn: 3600),
                 others: [F.spent(F.sonda02, resetsIn: 3600)], login: F.sonda01, resetsIn: 3600),
            Case(name: "a tie among the others keeps the boundary's order", current: F.unread(F.sonda01),
                 others: [F.spent(F.sonda03, resetsIn: 3600), F.spent(F.sonda02, resetsIn: 3600)],
                 login: F.sonda03, resetsIn: 3600),
            Case(name: "an unread login is never waited on", current: F.spent(F.sonda01, resetsIn: 3 * 3600),
                 others: [F.unread(F.sonda02)], login: F.sonda01, resetsIn: 3 * 3600),
            Case(name: "no known reset anywhere is nothing to wait for", current: F.unread(F.sonda01),
                 others: [F.unread(F.sonda02),
                          LimitEscapeRanking.Candidate(accountID: F.sonda03, usage: F.usage([
                              F.window("5h", fraction: nil, resetsIn: 600)
                          ]))],
                 login: nil, resetsIn: nil)
        ]

        for row in cases {
            let plan = LimitRecoveryWait.firstBack(current: row.current, others: row.others, metering: nil, at: F.now)
            XCTAssertEqual(plan?.accountID, row.login, row.name)
            XCTAssertEqual(plan?.resetsAt, row.resetsIn.map { F.now.addingTimeInterval($0) }, row.name)
        }
    }

    /// Fail-closed for another login: any window it cannot state, or a spent one with no reset
    /// ahead, leaves it out; a login with room is not waited on; several spent windows wait for
    /// the last of them.
    func testAnotherLoginsReturnIsOnlyWhatIsKnown() {
        struct Case {
            let name: String
            let windows: [AccountUsage.Window]
            let resetsIn: TimeInterval?
        }
        let week: TimeInterval = 7 * 24 * 3600
        let cases = [
            Case(name: "every spent window back: the last reset",
                 windows: [F.window("5h", fraction: 1.0, resetsIn: 3600),
                           F.window("7d", fraction: 0.9, resetsIn: 2 * 24 * 3600, length: week)],
                 resetsIn: 2 * 24 * 3600),
            Case(name: "a window under the line does not hold it back",
                 windows: [F.window("5h", fraction: 1.0, resetsIn: 3600),
                           F.window("7d", fraction: 0.2, resetsIn: 3 * 24 * 3600, length: week)],
                 resetsIn: 3600),
            Case(name: "a login with room is the ranking's, not a wait's",
                 windows: [F.window("5h", fraction: 0.2, resetsIn: 3600)], resetsIn: nil),
            Case(name: "a window with no number is unknown",
                 windows: [F.window("5h", fraction: 1.0, resetsIn: 3600),
                           F.window("7d", fraction: nil, resetsIn: 600, length: week)], resetsIn: nil),
            Case(name: "a reset that has passed describes the window before",
                 windows: [F.window("5h", fraction: 1.0, resetsIn: -60)], resetsIn: nil),
            Case(name: "a spent window with no reset cannot be waited on",
                 windows: [F.window("5h", fraction: 1.0, resetsIn: nil)], resetsIn: nil)
        ]
        for row in cases {
            let candidate = LimitEscapeRanking.Candidate(accountID: F.sonda02, usage: F.usage(row.windows))
            let plan = LimitRecoveryWait.returnOf(candidate, metering: nil, at: F.now)
            XCTAssertEqual(plan?.resetsAt, row.resetsIn.map { F.now.addingTimeInterval($0) }, row.name)
        }
    }

    /// When the wait comes due: a wait for another login moves first, and only onto a login whose
    /// fresh reading has room, then continues; still out, it waits again for a known reset while
    /// the re-arm allowance lasts, else it ends and the chat flags.
    func testWhenTheWaitComesDueItMovesThenContinues() {
        XCTAssertTrue(LimitRecoveryWait.movesFirst(waitedFor: F.sonda02, current: F.sonda01))
        XCTAssertFalse(
            LimitRecoveryWait.movesFirst(waitedFor: F.sonda01, current: F.sonda01),
            "a wait for its own login continues in place"
        )
        XCTAssertFalse(
            LimitRecoveryWait.movesFirst(waitedFor: nil, current: F.sonda01),
            "a plain wait continues in place"
        )

        enum Expected: Equatable {
            case move
            case waitAgain(resetsIn: TimeInterval)
            case end
        }
        struct Case {
            let name: String
            let candidate: LimitEscapeRanking.Candidate
            let mayWaitAgain: Bool
            let expected: Expected
        }
        let noReset = LimitEscapeRanking.Candidate(
            accountID: F.sonda02,
            usage: F.usage([F.window("5h", fraction: 1.0, resetsIn: nil)])
        )
        let cases = [
            Case(name: "back with room: move, then continue", candidate: F.room(F.sonda02),
                 mayWaitAgain: true, expected: .move),
            Case(name: "room needs no re-arm allowance", candidate: F.room(F.sonda02),
                 mayWaitAgain: false, expected: .move),
            Case(name: "still out with a reset ahead waits again", candidate: F.spent(F.sonda02, resetsIn: 1800),
                 mayWaitAgain: true, expected: .waitAgain(resetsIn: 1800)),
            Case(name: "still out with no re-arm left ends", candidate: F.spent(F.sonda02, resetsIn: 1800),
                 mayWaitAgain: false, expected: .end),
            Case(name: "still out with no known reset ends", candidate: noReset,
                 mayWaitAgain: true, expected: .end),
            Case(name: "no reading is never room", candidate: F.unread(F.sonda02),
                 mayWaitAgain: true, expected: .end)
        ]
        for row in cases {
            let step = LimitRecoveryWait.dueStep(
                for: row.candidate,
                metering: nil,
                mayWaitAgain: row.mayWaitAgain,
                at: F.now
            )
            let observed: Expected
            switch step {
            case .moveThenContinue: observed = .move
            case .waitAgain(let plan):
                XCTAssertEqual(plan.accountID, F.sonda02, row.name)
                observed = .waitAgain(resetsIn: plan.resetsAt.timeIntervalSince(F.now))
            case .end: observed = .end
            }
            XCTAssertEqual(observed, row.expected, row.name)
        }
    }

    /// The wait's own send is the plan: it carries the login to move to before continuing,
    /// survives a relaunch and a re-arm, and an unreadable login costs only the move.
    func testTheContinuationCarriesTheLoginItWaitsFor() throws {
        let message = ScheduledMessage(
            dueAt: F.now.addingTimeInterval(3600),
            target: .session(SessionID()),
            text: "Continue",
            purpose: .limitRecovery,
            limitRecoveryAccountID: F.sonda02
        )
        let data = try JSONEncoder().encode(message)
        let decoded = try JSONDecoder().decode(ScheduledMessage.self, from: data)
        XCTAssertEqual(decoded.limitRecoveryAccountID, F.sonda02)
        XCTAssertEqual(
            message.rescheduled(to: F.now.addingTimeInterval(7200), countingRearm: true).limitRecoveryAccountID,
            F.sonda02
        )

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "limitRecoveryAccountID")
        let older = try JSONDecoder().decode(
            ScheduledMessage.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        XCTAssertNil(older.limitRecoveryAccountID, "a send filed before this continues where it is")

        object["limitRecoveryAccountID"] = "a-runtime-from-the-future:login"
        let unreadable = try JSONDecoder().decode(
            ScheduledMessage.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        XCTAssertNil(unreadable.limitRecoveryAccountID)
        XCTAssertEqual(unreadable.purpose, .limitRecovery, "the send itself is kept")
    }
}

// MARK: - The Strip

/// The one-press offer and its warming stay inside the login's company (`companies.md` D10).
final class CompanyLimitEscapeStripTests: XCTestCase {

    private typealias F = CompanyRecoveryFixture

    private let destinations = [F.sonda02, F.sonda03, F.personal]

    private func boundary(company: Company?, projectList: [AccountID]? = nil) -> LimitRecoveryBoundary {
        LimitRecoveryBoundary.resolve(
            current: F.sonda01,
            destinations: destinations,
            projectList: projectList,
            projectPick: .inOrder,
            company: company
        )
    }

    func testTheOfferIsRestrictedToTheCompany() {
        let inside = boundary(company: F.sonda())
        XCTAssertNil(
            LimitEscapeSuggestion.offered(
                within: inside,
                candidates: [F.spent(F.sonda02), F.spent(F.sonda03), F.room(F.personal)],
                metering: nil,
                at: F.now
            ),
            "a login outside the company is never offered, however much room it has"
        )
        XCTAssertEqual(
            LimitEscapeSuggestion.offered(
                within: inside,
                candidates: [F.spent(F.sonda02), F.room(F.sonda03), F.room(F.personal, used: 0.0)],
                metering: nil,
                at: F.now
            )?.accountID,
            F.sonda03
        )
        XCTAssertEqual(
            LimitEscapeSuggestion.warmed(within: inside, destinations: destinations.map(F.account)).map(\.id),
            [F.sonda02, F.sonda03],
            "a refusal spends no other payer's usage endpoint"
        )
    }

    /// With companies off the offer is what it was: the project's list read its way, else the
    /// best of every login.
    func testTheOfferIsUnchangedWithCompaniesOff() {
        struct Case {
            let name: String
            let projectList: [AccountID]?
            let candidates: [LimitEscapeRanking.Candidate]
        }
        let cases = [
            Case(name: "the list's login has room", projectList: [F.sonda03],
                 candidates: [F.room(F.sonda02, used: 0.0), F.room(F.sonda03, used: 0.3), F.room(F.personal)]),
            Case(name: "the list's login is out: the best of every login", projectList: [F.sonda02],
                 candidates: [F.spent(F.sonda02), F.room(F.sonda03, used: 0.4), F.room(F.personal, used: 0.1)]),
            Case(name: "no list: the best of every login", projectList: nil,
                 candidates: [F.room(F.sonda02, used: 0.5), F.room(F.sonda03, used: 0.2), F.spent(F.personal)])
        ]
        for row in cases {
            let outside = boundary(company: nil, projectList: row.projectList)
            let listed = row.candidates.filter { outside.accountIDs.contains($0.accountID) }
            let before = LimitEscapeRanking.listed(listed, pick: outside.pick, metering: nil, at: F.now)
                ?? LimitEscapeRanking.best(among: row.candidates, metering: nil, at: F.now)
            XCTAssertEqual(
                LimitEscapeSuggestion.offered(within: outside, candidates: row.candidates, metering: nil, at: F.now),
                before,
                row.name
            )
            XCTAssertEqual(
                LimitEscapeSuggestion.warmed(within: outside, destinations: destinations.map(F.account)).map(\.id),
                destinations,
                row.name
            )
        }
    }
}

// MARK: - Keep Running

/// The guide names the logins the move would try, and says whose they are.
final class CompanyKeepRunningTests: XCTestCase {

    private typealias F = CompanyRecoveryFixture

    private func inputs(
        company: Company?,
        scope: LimitRecoveryScope = .session,
        projectAccounts: [AccountID]? = nil
    ) -> KeepRunningReadiness.Inputs {
        KeepRunningReadiness.Inputs(
            isPinned: true,
            keepsPinnedSessionsAwake: true,
            runtime: .claude,
            limitRecovery: LimitRecoveryResolution.Answer(
                scope: scope,
                policy: .resumeOnBestAccount,
                company: scope == .company ? company : nil
            ),
            currentLogin: F.sonda01.handle,
            logins: [
                KeepRunningReadiness.Login(id: F.sonda01, name: "Sonda01", isEnabled: true),
                KeepRunningReadiness.Login(id: F.personal, name: "Personal", isEnabled: true),
                KeepRunningReadiness.Login(id: F.sonda02, name: "Sonda02", isEnabled: true),
                KeepRunningReadiness.Login(id: F.sonda03, name: "Sonda03", isEnabled: true)
            ],
            projectAccounts: projectAccounts,
            company: company
        )
    }

    func testItNamesOnlyTheCompanysLogins() throws {
        let sonda = F.sonda()
        let destinations = KeepRunningReadiness.destinations(for: inputs(company: sonda), policy: .resumeOnBestAccount)
        XCTAssertEqual(destinations.source, .company(name: "Sonda", pick: .inOrder))
        XCTAssertEqual(destinations.logins.map(\.id), [F.sonda02, F.sonda03])
        XCTAssertEqual(
            KeepRunningReadiness(inputs(company: sonda)).item(.anotherLogin)?.detail,
            L10n.format("%@, then %@", "Sonda02", "Sonda03")
        )
        XCTAssertEqual(
            KeepRunningReadiness(inputs(company: sonda, scope: .company)).item(.movesAtLimit)?.detail,
            L10n.format("Chosen by %@ for its logins.", "Sonda")
        )
    }

    func testACompanyWithNoOtherLoginSaysItsAccountsHaveNone() throws {
        let alone = F.sonda(members: [F.sonda01])
        let item = try XCTUnwrap(KeepRunningReadiness(inputs(company: alone)).item(.anotherLogin))
        XCTAssertEqual(item.state, .toDo)
        XCTAssertEqual(
            item.detail,
            L10n.format("%@'s accounts have no other %@ login.", "Sonda", AgentKind.claude.displayName)
        )
        XCTAssertEqual(item.fix?.action, .openCompanies)
        XCTAssertEqual(item.fix?.title, L10n.string("Companies…"))
    }

    func testWithoutACompanyTheProjectsOwnListIsStillNamed() throws {
        let item = try XCTUnwrap(
            KeepRunningReadiness(inputs(company: nil, projectAccounts: [F.sonda01])).item(.anotherLogin)
        )
        XCTAssertEqual(item.detail, L10n.string("The project's list has no other login."))
        XCTAssertEqual(item.fix?.action, .chooseDefaultAccounts)
    }
}

// MARK: - The Automation Setting

/// When the limit is reached: Follow Company or Stop (`companies.md` D7).
final class AutomationLimitChoiceTests: XCTestCase {

    private typealias F = CompanyRecoveryFixture

    private struct Stored: Codable {
        var whenLimitReached: AutomationLimitChoice?
    }

    func testDecodingOldNewAndUnknownValues() throws {
        let cases: [(name: String, json: String, stored: AutomationLimitChoice?)] = [
            ("written before the choice existed", "{}", nil),
            ("Follow Company", #"{"whenLimitReached":"followCompany"}"#, .followCompany),
            ("Stop", #"{"whenLimitReached":"stop"}"#, .stop),
            ("a newer build's value fails closed", #"{"whenLimitReached":"somethingNewer"}"#, .stop)
        ]
        for row in cases {
            let decoded = try JSONDecoder().decode(Stored.self, from: Data(row.json.utf8))
            XCTAssertEqual(decoded.whenLimitReached, row.stored, row.name)
        }
    }

    private func revision() -> TriggerRevision {
        TriggerRevision(
            id: TriggerRevisionID(), triggerID: TriggerID(), sequence: 1,
            sourceInstallationID: TriggerSourceInstallationID(), eventKind: "test", conditions: [],
            projectID: ProjectID(), instructions: "Sweep", agentKind: .claude, accountHandleName: nil,
            model: nil, reasoningEffort: nil, executionMode: .taskReadOnly, checkoutPolicy: .projectCheckout,
            limits: .conservative, quietHours: nil, notifications: .standard, allowSourceResources: false,
            proposedBySessionID: nil, createdAt: F.now
        )
    }

    func testARevisionStoresStopAndFollowsTheCompanyOtherwise() throws {
        let plain = revision()
        let data = try JSONEncoder().encode(plain)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(object["whenLimitReached"], "Follow Company is stored as nothing")
        XCTAssertEqual(
            try JSONDecoder().decode(TriggerRevision.self, from: data).effectiveWhenLimitReached,
            .followCompany
        )

        var stopping = plain
        stopping.whenLimitReached = .stop
        let decoded = try JSONDecoder().decode(TriggerRevision.self, from: JSONEncoder().encode(stopping))
        XCTAssertEqual(decoded.effectiveWhenLimitReached, .stop)

        var configuration = AutomationConfiguration(projectID: ProjectID())
        configuration.whenLimitReached = .stop
        XCTAssertEqual(
            ProjectAutomation(id: "sweep", configuration: configuration, source: nil).whenLimitReached,
            .stop,
            "a project's automation file keeps the choice"
        )
    }

    /// How a run settles under each choice. Stop gives the run's chat `flagOnly` as its own
    /// answer, so nothing carries it and it settles on the refusal; Follow Company keeps a run
    /// open while recovery carries its chat, until its maximum runtime.
    func testHowARunSettlesUnderEachChoice() {
        XCTAssertEqual(TriggerRunLimitHold.sessionPolicy(for: .stop), .flagOnly)
        XCTAssertNil(TriggerRunLimitHold.sessionPolicy(for: .followCompany))

        let started = F.now
        let deadline = TriggerRunLimitHold.deadline(startedAt: started, maximumRuntimeMinutes: 60)
        XCTAssertEqual(deadline, started.addingTimeInterval(3600))

        struct Case {
            let name: String
            let choice: AutomationLimitChoice
            let carrying: Bool
            let at: TimeInterval
            let keepsOpen: Bool
        }
        let cases = [
            Case(name: "moved or parked under Follow Company: stays open", choice: .followCompany,
                 carrying: true, at: 600, keepsOpen: true),
            Case(name: "recovery gave up or never started: settles", choice: .followCompany,
                 carrying: false, at: 600, keepsOpen: false),
            Case(name: "past its maximum runtime: settles", choice: .followCompany,
                 carrying: true, at: 3600, keepsOpen: false),
            Case(name: "Stop settles on the refusal", choice: .stop, carrying: true, at: 600, keepsOpen: false)
        ]
        for row in cases {
            XCTAssertEqual(
                TriggerRunLimitHold.keepsOpen(
                    row.choice,
                    recoveryCarriesChat: row.carrying,
                    deadline: deadline,
                    now: started.addingTimeInterval(row.at)
                ),
                row.keepsOpen,
                row.name
            )
        }
    }
}

// MARK: - Wording

/// The receipts, the hover line and the advice that names whose accounts to change.
@MainActor
final class CompanyLimitRecoveryWordingTests: XCTestCase {

    private typealias F = CompanyRecoveryFixture

    func testReceiptLines() {
        let sessionID = SessionID()
        let until = F.now.addingTimeInterval(2 * 3600)
        struct Case {
            let name: String
            let kind: LimitRecoveryReceipt.Kind
            let window: String?
            let line: String
        }
        let cases = [
            Case(name: "moved, then continued", kind: .moved(continued: true), window: "Fable",
                 line: L10n.format("Moved to %@ after %@ ran out of %@ usage.", "Sonda02", "Sonda01", "Fable")
                    + " " + L10n.string("Continued on its own.")),
            Case(name: "moved, waiting for its pane", kind: .moved(continued: false), window: "Fable",
                 line: L10n.format("Moved to %@ after %@ ran out of %@ usage.", "Sonda02", "Sonda01", "Fable")),
            Case(name: "moved with no window known", kind: .moved(continued: false), window: nil,
                 line: L10n.format("Moved to %@ after %@ ran out of usage.", "Sonda02", "Sonda01")),
            Case(name: "every login out", kind: .waits(until: until), window: "5h",
                 line: L10n.format("Every %@ login is out.", "Sonda") + " "
                    + L10n.format("Waits for %@ at %@.", "Sonda02", UsageFormat.glanceMoment(until, from: F.now)))
        ]
        for row in cases {
            let receipt = LimitRecoveryReceipt(
                sessionID: sessionID,
                kind: row.kind,
                companyName: "Sonda",
                fromName: "Sonda01",
                toName: "Sonda02",
                windowName: row.window
            )
            XCTAssertEqual(receipt.line(at: F.now), row.line, row.name)
            XCTAssertFalse(receipt.line(at: F.now).contains("—"), row.name)
        }

        // The brief's own sentences, where the catalogue reads in English.
        if L10n.string("Continued on its own.") == "Continued on its own." {
            XCTAssertEqual(
                cases[0].line,
                "Moved to Sonda02 after Sonda01 ran out of Fable usage. Continued on its own."
            )
            XCTAssertTrue(cases[3].line.hasPrefix("Every Sonda login is out. Waits for Sonda02 at "))
        }
    }

    func testTheDepartureNamesTheUsageAndOnlyACompanyMoveGetsAReceipt() {
        XCTAssertEqual(
            LimitSwitchDeparture.usageName(of: F.window("7d", fraction: 1, resetsIn: 60, scopeName: "Fable")),
            "Fable"
        )
        XCTAssertEqual(LimitSwitchDeparture.usageName(of: F.window("5h", fraction: 1, resetsIn: 60)), "5h")

        let inCompany = LimitSwitchDeparture(from: F.sonda01, fromName: "Sonda01", company: F.sonda(), windowName: "5h")
        let outside = LimitSwitchDeparture(from: F.personal, fromName: "Personal", company: nil, windowName: "5h")
        XCTAssertNotNil(inCompany.movedReceipt(sessionID: SessionID(), toName: "Sonda02"))
        XCTAssertNil(outside.movedReceipt(sessionID: SessionID(), toName: "Sonda02"))
        XCTAssertEqual(inCompany.record(to: F.sonda02, at: F.now).companyID, F.sondaID)
        XCTAssertNil(outside.record(to: F.sonda02, at: F.now).companyID)
    }

    func testTheHoverLineSaysWhereFromAndWhen() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Stockholm") ?? .current
        let name: (AccountID) -> String = { $0 == F.sonda01 ? "Sonda01" : $0.handle.name }

        let today = LimitSwitchRecord(from: F.sonda01, to: F.sonda02, at: F.now.addingTimeInterval(-600))
        XCTAssertEqual(
            today.hoverLine(name: name, now: F.now, calendar: calendar),
            L10n.format(
                "Switched from %@ at %@",
                "Sonda01",
                LimitSwitchRecord.moment(today.at, now: F.now, calendar: calendar)
            )
        )

        let earlier = LimitSwitchRecord(from: F.sonda01, to: F.sonda02, at: F.now.addingTimeInterval(-3 * 24 * 3600))
        XCTAssertEqual(
            earlier.hoverLine(name: name, now: F.now, calendar: calendar),
            L10n.format(
                "Switched from %@ on %@",
                "Sonda01",
                LimitSwitchRecord.moment(earlier.at, now: F.now, calendar: calendar)
            )
        )
    }

    /// Persisted on the session, the last switch only and bounded, and a record this build
    /// cannot read costs the record, never the session.
    func testTheRecordSurvivesARelaunchBoundedAndAlone() throws {
        let long = String(repeating: "x", count: 200)
        let record = LimitSwitchRecord(
            from: F.sonda01,
            to: F.sonda02,
            at: F.now,
            windowName: long,
            companyID: F.sondaID
        )
        XCTAssertEqual(record.windowName?.count, LimitSwitchRecordDefaults.maximumNameLength)

        var session = AgentSession(kind: .claude, title: "Sweep", accountHandle: F.sonda02.handle)
        session.lastLimitSwitch = record
        let data = try JSONEncoder().encode(session)
        let relaunched = try JSONDecoder().decode(AgentSession.self, from: data)
        XCTAssertEqual(relaunched.lastLimitSwitch, record)

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var stored = try XCTUnwrap(object["lastLimitSwitch"] as? [String: Any])
        stored["windowName"] = long
        stored["from"] = "a-runtime-from-the-future:login"
        object["lastLimitSwitch"] = stored
        let unreadable = try JSONDecoder().decode(
            AgentSession.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        XCTAssertNil(unreadable.lastLimitSwitch)
        XCTAssertEqual(unreadable.id, session.id, "the session itself is kept")

        stored["from"] = F.sonda01.rawValue
        object["lastLimitSwitch"] = stored
        let capped = try JSONDecoder().decode(
            AgentSession.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        XCTAssertEqual(capped.lastLimitSwitch?.windowName?.count, LimitSwitchRecordDefaults.maximumNameLength)

        object.removeValue(forKey: "lastLimitSwitch")
        let older = try JSONDecoder().decode(AgentSession.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(older.lastLimitSwitch)
    }

    func testTheRunAdviceNamesTheCompanysAccounts() {
        let login = TriggerRunDiagnostic.Login(provider: .claude, name: "sonda01")
        let failure = AgentTurnFailure.usageLimit(resetsAt: nil, ranTools: false)
        XCTAssertEqual(
            TriggerRunDiagnostic.unreported(state: .running, failure: failure, login: login, listCompany: "Sonda", now: F.now),
            L10n.format(
                "The %@ login “%@” is out of usage. Add a login with room to %@’s accounts so its automation runs can start there.",
                AgentKind.claude.displayName,
                "sonda01",
                "Sonda"
            )
        )
        let until = F.now.addingTimeInterval(3600)
        XCTAssertEqual(
            TriggerRunDiagnostic.unreported(
                state: .running,
                failure: .usageLimit(resetsAt: until, ranTools: false),
                login: login,
                listCompany: "Sonda",
                now: F.now
            ),
            L10n.format(
                "The %@ login “%@” is out of usage until %@. Add a login with room to %@’s accounts so its automation runs can start there.",
                AgentKind.claude.displayName,
                "sonda01",
                UsageFormat.absolute(until, from: F.now),
                "Sonda"
            )
        )
        XCTAssertEqual(
            TriggerRunDiagnostic.unreported(state: .running, failure: failure, login: login, now: F.now),
            L10n.format(
                "The %@ login “%@” is out of usage. Add a login with room to the project’s Default Accounts so its automation runs can start there.",
                AgentKind.claude.displayName,
                "sonda01"
            ),
            "a project with its own list is still told to change that list"
        )
    }
}

// MARK: - Rendered Evidence

/// The ribbon's two company receipts and the hover card's switch line, light and dark.
@MainActor
final class CompanyLimitRecoveryRenderTests: XCTestCase {

    private typealias F = CompanyRecoveryFixture

    private enum Layout {
        static let ribbonWidth: CGFloat = 620
    }

    private var directory: URL {
        if let override = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ThreadingRenders", isDirectory: true)
    }

    override func tearDown() {
        AppThemePalette.set(.system)
        super.tearDown()
    }

    private func receipt(_ kind: LimitRecoveryReceipt.Kind) -> LimitRecoveryReceipt {
        LimitRecoveryReceipt(
            sessionID: SessionID(),
            kind: kind,
            companyName: "Sonda",
            fromName: "Sonda01",
            toName: "Sonda02",
            windowName: "Fable"
        )
    }

    private func switchLine(now: Date) -> String {
        LimitSwitchRecord(from: F.sonda01, to: F.sonda02, at: now.addingTimeInterval(-25 * 60))
            .hoverLine(name: { $0 == F.sonda01 ? "Sonda01" : "Sonda02" }, now: now)
    }

    private func card(switchLine: String) -> SessionInfoCardView {
        SessionInfoCardView(info: SessionInfoCardView.Info(
            title: "Nightly dependency sweep",
            agentLine: "Claude on Sonda02",
            agentIcon: nil,
            handoffLine: nil,
            roleLine: nil,
            path: "~/work/sonda-api",
            branch: "main",
            worktree: nil,
            elsewhere: nil,
            soundLine: nil,
            conductLine: nil,
            executionHost: nil,
            stateText: "Working",
            stateSymbol: "circle.fill",
            dormancyReason: nil,
            switchLine: switchLine
        ))
    }

    /// A host standing in for the pane or the popover: its width stated the way a split item
    /// states it, its height whatever the content asks for, on the app's own ground.
    private func hosted(_ content: NSView, width: CGFloat, appearance: NSAppearance?) -> NSView {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 200))
        host.appearance = appearance
        host.applySurface(fill: Design.Surface.ground, radius: .fixed(0), pattern: .backdrop)
        content.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            content.topAnchor.constraint(equalTo: host.topAnchor)
        ])
        AppThemeRefresh.repaint(host)
        host.layoutSubtreeIfNeeded()
        let height = ceil(content.fittingSize.height)
        host.setFrameSize(NSSize(width: width, height: height))
        host.layoutSubtreeIfNeeded()
        return host
    }

    private func write(_ host: NSView, appearance: NSAppearance?, name: String) throws {
        var data: Data?
        let draw = {
            guard let representation = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: representation)
            data = representation.representation(using: .png, properties: [:])
        }
        if let appearance { appearance.performAsCurrentDrawingAppearance(draw) } else { draw() }
        let payload = try XCTUnwrap(data, "\(name) drew nothing")
        try payload.write(to: directory.appendingPathComponent(name))
    }

    func testRendersTheCompanyReceiptsAndTheHoverLine() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        AppThemePalette.set(.system)
        let now = Date()

        var written = 0
        for (variant, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let appearance = NSAppearance(named: name)

            for (label, kind) in [
                ("moved", LimitRecoveryReceipt.Kind.moved(continued: true)),
                ("waits", .waits(until: now.addingTimeInterval(2 * 3600)))
            ] {
                let receipt = receipt(kind)
                let strip = LimitEscapeStripView()
                strip.setOffer(.receipt(receipt, now: now))
                let host = hosted(strip, width: Layout.ribbonWidth, appearance: appearance)

                // What the picture is reviewed for, asserted: the receipt is the sentence, the
                // provider's triangle is gone, one mark stands in for it, and nothing is offered.
                let sentence = try XCTUnwrap(strip.subviews.compactMap { $0 as? NSTextField }.first)
                XCTAssertEqual(sentence.stringValue, receipt.line(at: now), label)
                XCTAssertTrue(
                    strip.subviews.compactMap { $0 as? ThemedWarningMark }.allSatisfy(\.isHidden),
                    "\(label): a receipt is not the provider's refusal"
                )
                let marks = strip.subviews.compactMap { $0 as? NSImageView }.filter { !$0.isHidden }
                XCTAssertEqual(marks.count, 1, label)
                XCTAssertEqual(marks.first?.accessibilityLabel(), receipt.line(at: now), label)
                XCTAssertGreaterThan(host.bounds.height, 0, label)

                try write(host, appearance: appearance, name: "company-recovery-ribbon-\(label)-\(variant).png")
                written += 1
            }

            let line = switchLine(now: now)
            let card = card(switchLine: line)
            let host = hosted(card, width: SessionPopoverDefaults.width, appearance: appearance)
            XCTAssertTrue(
                card.subviews.flatMap(\.allDescendants).compactMap { $0 as? NSTextField }
                    .contains { $0.stringValue == line },
                "the hover card states the last switch"
            )
            try write(host, appearance: appearance, name: "company-recovery-hover-\(variant).png")
            written += 1
        }

        XCTAssertEqual(written, 6)
        print("Rendered company recovery receipts to \(directory.path)")
    }
}

private extension NSView {
    /// Every view under this one, depth first.
    var allDescendants: [NSView] {
        subviews + subviews.flatMap(\.allDescendants)
    }
}
