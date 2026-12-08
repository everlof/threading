import XCTest
@testable import Threading

/// The choices a manager's spawned child launches with when its plan leaves them out.
///
/// The regression these pin: a manager on one runtime spawning a child on another handed the
/// child its own model, effort, fast mode and login, so a Codex child launched with
/// `--model` set to a Claude model id.
@MainActor
final class SpawnChildChoicesTests: XCTestCase {

    // MARK: - Same runtime

    func testChildOnTheManagersRuntimeInheritsItsChoices() throws {
        let choices = try resolve(nil)

        XCTAssertEqual(choices, SpawnChildChoices(
            kind: .codex,
            account: .named("work"),
            model: "gpt-5.5-codex",
            reasoningEffort: "xhigh",
            fastMode: true,
            usesNativeUI: true,
            permissionMode: .acceptEdits
        ))
    }

    func testTheSameRuntimeNeverAsksForAnotherRuntimesDefaultLogin() throws {
        _ = try resolve(#"{"kind":"codex"}"#) { kind in
            XCTFail("Asked for \(kind)'s default login although the child shares the manager's.")
            return "unused"
        }
    }

    // MARK: - Another runtime

    func testChildOnAnotherRuntimeStartsOnThatRuntimesDefaults() throws {
        var asked: [AgentKind] = []
        let choices = try resolve(#"{"kind":"claude"}"#) { kind in
            asked.append(kind)
            return "claude-team"
        }

        XCTAssertEqual(asked, [.claude])
        XCTAssertEqual(choices, SpawnChildChoices(
            kind: .claude,
            account: .named("claude-team"),
            model: nil,
            reasoningEffort: nil,
            fastMode: nil,
            usesNativeUI: true,
            permissionMode: .acceptEdits
        ))
    }

    func testChoicesThePlanNamesWinOnAnotherRuntime() throws {
        let choices = try resolve(
            #"{"kind":"claude","account":"best","model":"opus","reasoning_effort":"high","fast_mode":false,"permission_mode":"plan"}"#
        )

        XCTAssertEqual(choices.account, .named("best"))
        XCTAssertEqual(choices.model, "opus")
        XCTAssertEqual(choices.reasoningEffort, "high")
        XCTAssertEqual(choices.fastMode, false)
        XCTAssertEqual(choices.permissionMode, .plan)
    }

    // MARK: - Runtimes without logins or surfaces

    func testRuntimeWithoutLoginsStartsOnItsStandardOne() throws {
        let choices = try resolve(#"{"kind":"grok"}"#)

        XCTAssertEqual(choices.account, .standard)
        XCTAssertTrue(choices.usesNativeUI)
        XCTAssertEqual(choices.permissionMode, .acceptEdits)
    }

    func testNamingALoginForARuntimeWithoutLoginsIsRefused() {
        XCTAssertEqual(
            refusal(#"{"kind":"grok","account":"work"}"#),
            "Grok has no separate logins in Threading; omit account."
        )
    }

    func testRuntimeWithoutANativeChatDefaultsToItsTerminal() throws {
        let choices = try resolve(#"{"kind":"opencode"}"#)

        XCTAssertFalse(choices.usesNativeUI)
        XCTAssertEqual(choices.account, .standard)
        XCTAssertNil(choices.permissionMode, "OpenCode has no permission modes to carry.")
    }

    func testAskingForASurfaceTheRuntimeLacksIsRefused() {
        XCTAssertNotNil(refusal(#"{"kind":"opencode","uses_native_ui":true}"#))
        XCTAssertNotNil(refusal(#"{"kind":"cursor","uses_native_ui":false}"#))
    }

    // MARK: - Private Methods

    private func manager() -> AgentSession {
        var session = AgentSession(
            configuration: .codex(reasoningEffort: "xhigh"),
            title: "Manager",
            accountHandle: AccountHandle(storedName: "work"),
            model: "gpt-5.5-codex",
            usesNativeUI: true
        )
        session.fastMode = true
        session.permissionMode = .acceptEdits
        return session
    }

    private func plan(_ json: String?) throws -> SpawnSessionPlanArguments? {
        try json.map { try JSONDecoder().decode(SpawnSessionPlanArguments.self, from: Data($0.utf8)) }
    }

    private func resolve(
        _ json: String?,
        defaultAccountName: (AgentKind) -> String = { _ in "default-login" }
    ) throws -> SpawnChildChoices {
        try SpawnChildChoices.resolve(
            plan: plan(json),
            manager: manager(),
            defaultAccountName: defaultAccountName
        ).get()
    }

    private func refusal(_ json: String) -> String? {
        guard let plan = try? plan(json) else { return "undecodable" }
        guard case .failure(let failure) = SpawnChildChoices.resolve(
            plan: plan,
            manager: manager(),
            defaultAccountName: { _ in "default-login" }
        ) else { return nil }
        return failure.words
    }
}

// MARK: - The Parent's Company

/// A child starts inside its parent's company (`companies.md` D5, D12): the company's answer is
/// stated here, so these pin only when it is asked, with what, and what the child does with it.
extension SpawnChildChoicesTests {

    private static let sonda01 = AccountID(provider: .claude, handle: .named("sonda-01"))
    private static let sonda02 = AccountID(provider: .claude, handle: .named("sonda-02"))
    private static let sondaCodex = AccountID(provider: .codex, handle: .named("sondacodex"))

    /// A Claude parent on sonda-01, running Opus at high effort.
    private func companyParent() -> AgentSession {
        var session = AgentSession(
            configuration: .claude(
                remoteControl: nil,
                fullscreenRenderer: nil,
                reasoningEffort: "high",
                origin: .original
            ),
            title: "Parent",
            accountHandle: Self.sonda01.handle,
            model: "claude-opus-5-5",
            usesNativeUI: true
        )
        session.permissionMode = .auto
        return session
    }

    /// The question the resolver asked the company, and the company it asked.
    private final class Asked {
        var questions: [(runtime: AgentKind, model: String?, mayChangeRuntime: Bool)] = []
        var carried: [(AgentRunChoice, AccountID)] = []
    }

    private func company(
        switches: Bool = true,
        startsOtherAgent: Bool = false,
        asked: Asked,
        answer: @escaping (AgentKind, Bool) -> AccountID?
    ) -> SpawnChildChoices.ParentCompany {
        SpawnChildChoices.ParentCompany(
            company: Company(
                name: "Sonda",
                members: [Self.sonda01, Self.sonda02, Self.sondaCodex],
                switchesOnLimit: switches,
                startsOtherAgent: startsOtherAgent
            ),
            resolve: { runtime, model, mayChangeRuntime in
                asked.questions.append((runtime, model, mayChangeRuntime))
                return answer(runtime, mayChangeRuntime).map {
                    ProjectAccountOrder.Resolution(entries: [.init(accountID: $0, state: .usable)], chosen: $0)
                }
            },
            carry: { choice, login in
                asked.carried.append((choice, login))
                return AgentRunChoice()
            }
        )
    }

    private func resolveInCompany(
        _ json: String?,
        company: SpawnChildChoices.ParentCompany?,
        defaultAccountName: (AgentKind) -> String = { _ in "project-default" }
    ) throws -> SpawnChildChoices {
        try SpawnChildChoices.resolve(
            plan: plan(json),
            manager: companyParent(),
            defaultAccountName: defaultAccountName,
            company: company
        ).get()
    }

    func testWithoutACompanyAChildStillInheritsItsParentsLogin() throws {
        let choices = try resolveInCompany(nil, company: nil)
        XCTAssertEqual(choices.account, .named("sonda-01"))
        XCTAssertNil(choices.companyChoice)
    }

    func testASwitchingCompanyChoosesTheChildsLoginMeteredOnItsModel() throws {
        let asked = Asked()
        let choices = try resolveInCompany(
            #"{"model":"claude-fable-5-2"}"#,
            company: company(asked: asked) { _, _ in Self.sonda02 }
        )

        XCTAssertEqual(choices.kind, .claude)
        XCTAssertEqual(choices.account, .named(Self.sonda02.rawValue))
        XCTAssertEqual(choices.companyChoice, .sameAgent)
        XCTAssertEqual(choices.model, "claude-fable-5-2", "the child's model stays on its own agent")
        XCTAssertEqual(choices.reasoningEffort, "high")
        XCTAssertEqual(asked.questions.map(\.runtime), [.claude])
        XCTAssertEqual(asked.questions.map(\.model), ["claude-fable-5-2"], "metered on the child's model")
        XCTAssertEqual(asked.questions.map(\.mayChangeRuntime), [false], "another agent is off by default")
    }

    func testTheCompanysPickBeingTheParentsOwnLoginIsPlainInheritance() throws {
        let choices = try resolveInCompany(nil, company: company(asked: Asked()) { _, _ in Self.sonda01 })
        XCTAssertEqual(choices.account, .named("sonda-01"), "named exactly as an inherited login is")
        XCTAssertNil(choices.companyChoice)
    }

    func testACompanyThatDoesNotSwitchLeavesTheParentsLogin() throws {
        let asked = Asked()
        let choices = try resolveInCompany(nil, company: company(switches: false, asked: asked) { _, _ in Self.sonda02 })
        XCTAssertEqual(choices.account, .named("sonda-01"))
        XCTAssertNil(choices.companyChoice)
        XCTAssertTrue(asked.questions.isEmpty)
    }

    func testANamedAccountIsNeverTheCompanysToReplace() throws {
        let asked = Asked()
        for account in ["rinda01", "best"] {
            let choices = try resolveInCompany(
                #"{"account":"\#(account)"}"#,
                company: company(startsOtherAgent: true, asked: asked) { _, _ in Self.sondaCodex }
            )
            XCTAssertEqual(choices.account, .named(account))
            XCTAssertEqual(choices.kind, .claude)
            XCTAssertNil(choices.companyChoice)
        }
        XCTAssertTrue(asked.questions.isEmpty)
    }

    func testAnotherRuntimeStartsOnTheCompanysLoginOfItBehindTheCard() throws {
        let asked = Asked()
        var askedDefault = false
        let choices = try resolveInCompany(
            #"{"kind":"codex"}"#,
            company: company(asked: asked) { runtime, _ in runtime == .codex ? Self.sondaCodex : nil },
            defaultAccountName: { _ in askedDefault = true; return "project-default" }
        )
        XCTAssertEqual(choices.kind, .codex)
        XCTAssertEqual(choices.account, .named(Self.sondaCodex.rawValue))
        XCTAssertEqual(choices.companyChoice, .namedAgent)
        XCTAssertNil(choices.model, "nothing crosses from the Claude parent")
        XCTAssertFalse(askedDefault)
        XCTAssertEqual(asked.questions.map(\.mayChangeRuntime), [false])

        let none = try resolveInCompany(
            #"{"kind":"codex"}"#,
            company: company(asked: Asked()) { _, _ in nil }
        )
        XCTAssertEqual(none.account, .named("project-default"), "a company with no Codex login says nothing")
        XCTAssertNil(none.companyChoice)
    }

    /// D12: every login of the parent's agent spent, and the company lets new work start on
    /// another agent, so a child that named no agent starts there with its choices dropped.
    func testAChildThatNamedNoAgentMovesToAnotherAgentOnlyWhenTheCompanyLetsIt() throws {
        let asked = Asked()
        let moved = try resolveInCompany(
            nil,
            company: company(startsOtherAgent: true, asked: asked) { _, mayChange in
                mayChange ? Self.sondaCodex : Self.sonda01
            }
        )
        XCTAssertEqual(moved.kind, .codex)
        XCTAssertEqual(moved.account, .named(Self.sondaCodex.rawValue))
        XCTAssertEqual(moved.companyChoice, .otherAgent)
        XCTAssertTrue(moved.usesNativeUI)
        XCTAssertEqual(moved.permissionMode, .auto, "the shared vocabulary still crosses")
        XCTAssertNil(moved.model)
        XCTAssertEqual(asked.carried.map(\.1), [Self.sondaCodex])
        XCTAssertEqual(asked.carried.first?.0, AgentRunChoice(
            model: "claude-opus-5-5", reasoningEffort: "high", fastMode: nil
        ), "the parent's choices are offered to the new login, which keeps what it can honour")
        XCTAssertEqual(asked.questions.map(\.mayChangeRuntime), [true])

        for json in [#"{"kind":"claude"}"#, #"{"uses_native_ui":false}"#] {
            let pinned = Asked()
            let kept = try resolveInCompany(
                json,
                company: company(startsOtherAgent: true, asked: pinned) { _, mayChange in
                    mayChange ? Self.sondaCodex : Self.sonda02
                }
            )
            XCTAssertEqual(kept.kind, .claude, json)
            XCTAssertEqual(pinned.questions.map(\.mayChangeRuntime), [false], json)
        }
    }
}
