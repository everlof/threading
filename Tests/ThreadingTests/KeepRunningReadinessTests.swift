import XCTest
@testable import Threading

/// The Keep Running guide's answers, from values alone.
///
/// Each check is held to the code it predicts: `SessionKeepAwakePolicy` for which chats are kept,
/// `LimitRecoveryResolution` for the governing answer, and the candidate choice
/// `LimitRecoveryCoordinator` makes before it moves a conversation. A guide that disagreed with
/// any of them would tell the user a chat is safe the night it stops.
final class KeepRunningReadinessTests: XCTestCase {

    // MARK: - Fixture

    private let personal = AccountID(provider: .claude, handle: .standard)
    private let work = AccountID(provider: .claude, handle: .named("work"))
    private let spare = AccountID(provider: .claude, handle: .named("spare"))
    private let codexLogin = AccountID(provider: .codex, handle: .named("codex-work"))

    private func login(_ id: AccountID, _ name: String, enabled: Bool = true) -> KeepRunningReadiness.Login {
        KeepRunningReadiness.Login(id: id, name: name, isEnabled: enabled)
    }

    /// A Claude chat on the standard login with two others signed in, set up all the way.
    private func inputs(
        pinned: Bool = true,
        keepsAwake: Bool = true,
        runtime: AgentKind = .claude,
        policy: LimitRecoveryPolicy = .resumeOnBestAccount,
        scope: LimitRecoveryScope = .session,
        logins: [KeepRunningReadiness.Login]? = nil,
        current: AccountHandle = .standard,
        projectAccounts: [AccountID]? = nil,
        pick: ProjectAccountPick = .inOrder
    ) -> KeepRunningReadiness.Inputs {
        KeepRunningReadiness.Inputs(
            isPinned: pinned,
            keepsPinnedSessionsAwake: keepsAwake,
            runtime: runtime,
            limitRecovery: LimitRecoveryResolution.Answer(scope: scope, policy: policy),
            currentLogin: current,
            logins: logins ?? [
                login(personal, "Personal"),
                login(work, "Work"),
                login(spare, "Spare")
            ],
            projectAccounts: projectAccounts,
            projectPick: pick
        )
    }

    // MARK: - Ready

    func testAChatWithEveryStepInPlaceIsReady() {
        let readiness = KeepRunningReadiness(inputs())

        XCTAssertEqual(readiness.summary, .ready)
        XCTAssertTrue(readiness.isReady)
        XCTAssertEqual(readiness.statusWord, L10n.string("Ready"))
        XCTAssertEqual(
            readiness.items.map(\.check),
            [.pinned, .keepPinnedSessionsRunning, .agentMovesLogins, .terminalSurface,
             .movesAtLimit, .anotherLogin, .backgroundHost],
            "the steps read in order, the optional one last"
        )
        for item in readiness.items where item.check != .backgroundHost {
            XCTAssertEqual(item.state, .done, "\(item.check) is not done")
            XCTAssertNil(item.fix, "\(item.check) offers a fix for nothing")
        }
    }

    /// The background host is a recommendation: off, on, or refused by the chat, the chat is
    /// as ready as its required steps make it.
    func testTheBackgroundHostNeverDecidesReadiness() throws {
        var off = inputs()
        off.backgroundHostEnabled = false
        let offItem = try XCTUnwrap(KeepRunningReadiness(off).item(.backgroundHost))
        XCTAssertEqual(offItem.state, .optional)
        XCTAssertEqual(offItem.fix?.action, .turnOnBackgroundHost)
        XCTAssertTrue(KeepRunningReadiness(off).isReady)

        var on = inputs()
        on.backgroundHostEnabled = true
        let onItem = try XCTUnwrap(KeepRunningReadiness(on).item(.backgroundHost))
        XCTAssertEqual(onItem.state, .done)
        XCTAssertNil(onItem.fix)

        var refused = on
        refused.refusesBackgroundHost = true
        let refusedItem = try XCTUnwrap(KeepRunningReadiness(refused).item(.backgroundHost))
        XCTAssertEqual(refusedItem.state, .optional)
        XCTAssertNil(refusedItem.fix, "nothing here can undo the chat's own refusal")
        XCTAssertTrue(KeepRunningReadiness(refused).isReady)

        var notReady = inputs(pinned: false)
        notReady.backgroundHostEnabled = true
        XCTAssertFalse(KeepRunningReadiness(notReady).isReady)
    }

    // MARK: - Kept Awake

    func testANewChatOffersAFixForEveryMissingStep() throws {
        let readiness = KeepRunningReadiness(inputs(
            pinned: false,
            keepsAwake: false,
            policy: .flagOnly,
            scope: .app
        ))

        XCTAssertEqual(readiness.summary, .toDo)
        XCTAssertFalse(readiness.isReady)
        XCTAssertEqual(readiness.statusWord, L10n.string("Not set up"))

        let pinned = try XCTUnwrap(readiness.item(.pinned))
        XCTAssertEqual(pinned.state, .toDo)
        XCTAssertEqual(pinned.fix, .init(action: .pin, title: L10n.string("Pin")))

        let keep = try XCTUnwrap(readiness.item(.keepPinnedSessionsRunning))
        XCTAssertEqual(keep.state, .toDo)
        XCTAssertEqual(keep.fix?.action, .turnOnKeepPinnedSessionsRunning)
        XCTAssertEqual(keep.detail, L10n.string("Off in Settings ▸ General."))

        let moves = try XCTUnwrap(readiness.item(.movesAtLimit))
        XCTAssertEqual(moves.state, .toDo)
        XCTAssertEqual(moves.fix?.action, .moveToBestLogin)
        XCTAssertEqual(moves.detail, L10n.string("Now it stops and waits for you."))
    }

    // MARK: - The Agent

    /// A runtime that cannot be moved makes its surface, its policy and its destinations moot,
    /// so the guide offers no fix that would arm a recovery that never runs.
    func testAnAgentThatCannotMoveLoginsIsBlockedAndLeavesOutTheMoveSteps() throws {
        let readiness = KeepRunningReadiness(inputs(
            runtime: .codex,
            logins: [login(codexLogin, "Codex Work")],
            current: codexLogin.handle
        ))

        let agent = try XCTUnwrap(readiness.item(.agentMovesLogins))
        XCTAssertEqual(agent.state, .blocked)
        XCTAssertNil(agent.fix)
        XCTAssertEqual(
            agent.detail,
            L10n.format("%@ chats stop when their login runs out.", AgentKind.codex.displayName)
        )
        XCTAssertNil(readiness.item(.terminalSurface))
        XCTAssertNil(readiness.item(.movesAtLimit))
        XCTAssertNil(readiness.item(.anotherLogin))
        XCTAssertEqual(readiness.summary, .blocked)
        XCTAssertEqual(readiness.statusWord, L10n.string("Blocked"))

        // A runtime with no logins at all is the same answer, by capability rather than name.
        XCTAssertEqual(
            KeepRunningReadiness(inputs(runtime: .openCode, logins: [])).item(.agentMovesLogins)?.state,
            .blocked
        )
    }

    func testAChatOnARemoteHostIsBlocked() throws {
        var remote = inputs()
        remote.runsOnRemoteHost = true
        let readiness = KeepRunningReadiness(remote)

        XCTAssertEqual(readiness.item(.agentMovesLogins)?.state, .blocked)
        XCTAssertEqual(
            readiness.item(.agentMovesLogins)?.detail,
            L10n.string("Chats on a remote host use that host's own login.")
        )
        XCTAssertNil(readiness.item(.anotherLogin))
        XCTAssertEqual(readiness.summary, .blocked)
    }

    // MARK: - The Surface

    func testARenderedChatIsOfferedTheTerminal() throws {
        var native = inputs()
        native.usesNativeUI = true
        let switchable = try XCTUnwrap(KeepRunningReadiness(native).item(.terminalSurface))
        XCTAssertEqual(switchable.state, .toDo)
        XCTAssertEqual(switchable.fix, .init(action: .useTerminal, title: L10n.string("Use Terminal")))

        native.canSwitchSurface = false
        let stuck = try XCTUnwrap(KeepRunningReadiness(native).item(.terminalSurface))
        XCTAssertEqual(stuck.state, .blocked)
        XCTAssertNil(stuck.fix)
    }

    // MARK: - The Answer At The Limit

    func testWaitingForTheResetIsNotAMove() throws {
        let item = try XCTUnwrap(KeepRunningReadiness(inputs(policy: .waitForReset)).item(.movesAtLimit))
        XCTAssertEqual(item.state, .toDo)
        XCTAssertEqual(item.detail, L10n.string("Now it waits for the usage window to reset."))
        XCTAssertEqual(item.fix?.action, .moveToBestLogin)
    }

    /// The resolved answer decides, wherever it was set, and the line says where.
    func testTheAnswerSaysWhereItWasChosen() {
        let details = [LimitRecoveryScope.session, .project, .app].map {
            KeepRunningReadiness(inputs(scope: $0)).item(.movesAtLimit)?.detail
        }
        XCTAssertEqual(details, [
            L10n.string("Chosen for this chat."),
            L10n.string("Chosen for this project."),
            L10n.string("Chosen in Settings for every chat.")
        ])
        XCTAssertEqual(
            KeepRunningReadiness(inputs(policy: .resumeVia(work))).item(.movesAtLimit)?.state,
            .done,
            "a named login is a move too"
        )
    }

    // MARK: - Where It Moves

    func testWithoutAListEveryOtherEnabledLoginIsADestination() throws {
        let readiness = KeepRunningReadiness(inputs())
        let item = try XCTUnwrap(readiness.item(.anotherLogin))
        XCTAssertEqual(item.state, .done)
        XCTAssertEqual(
            item.detail,
            L10n.format(
                "%@, whichever has the most room",
                L10n.format("%@ or %@", "Work", "Spare")
            )
        )

        let destinations = KeepRunningReadiness.destinations(
            for: inputs(),
            policy: .resumeOnBestAccount
        )
        XCTAssertEqual(destinations.source, .everyOtherLogin)
        XCTAssertEqual(destinations.logins.map(\.id), [work, spare], "the chat's own login is excluded")

        let oneLeft = KeepRunningReadiness(inputs(logins: [
            login(personal, "Personal"),
            login(work, "Work"),
            login(spare, "Spare", enabled: false)
        ]))
        XCTAssertEqual(oneLeft.item(.anotherLogin)?.detail, "Work", "a switched-off login is not one")
    }

    func testTheCurrentLoginIsNeverADestinationWhereverItSits() {
        let onWork = inputs(current: work.handle, projectAccounts: [work, spare, personal])
        XCTAssertEqual(
            KeepRunningReadiness.destinations(for: onWork, policy: .resumeOnBestAccount).logins.map(\.id),
            [spare, personal]
        )
        XCTAssertEqual(
            KeepRunningReadiness(onWork).item(.anotherLogin)?.detail,
            L10n.format("%@, then %@", "Spare", "Personal")
        )
    }

    /// A project that lists logins of this runtime has said which may be spent next, in its
    /// order; logins of another runtime in the same list are no answer for this chat.
    func testTheProjectsListIsReadInItsOrderAndOnlyForThisRuntime() {
        let listed = inputs(projectAccounts: [codexLogin, spare, personal, work])
        let destinations = KeepRunningReadiness.destinations(for: listed, policy: .resumeOnBestAccount)
        XCTAssertEqual(destinations.source, .projectList(.inOrder))
        XCTAssertEqual(destinations.logins.map(\.id), [spare, work])
        XCTAssertEqual(
            KeepRunningReadiness(listed).item(.anotherLogin)?.detail,
            L10n.format("%@, then %@", "Spare", "Work")
        )

        let pool = inputs(projectAccounts: [spare, work], pick: .mostRoom)
        XCTAssertEqual(
            KeepRunningReadiness(pool).item(.anotherLogin)?.detail,
            L10n.format("%@, whichever has the most room", L10n.format("%@ or %@", "Spare", "Work"))
        )

        let otherRuntimeOnly = inputs(projectAccounts: [codexLogin])
        XCTAssertEqual(
            KeepRunningReadiness.destinations(for: otherRuntimeOnly, policy: .resumeOnBestAccount).source,
            .everyOtherLogin,
            "a list naming no login of this runtime does not narrow its moves"
        )
    }

    func testAListWithNoOtherLoginOffersDefaultAccounts() throws {
        let item = try XCTUnwrap(
            KeepRunningReadiness(inputs(projectAccounts: [personal])).item(.anotherLogin)
        )
        XCTAssertEqual(item.state, .toDo)
        XCTAssertEqual(item.detail, L10n.string("The project's list has no other login."))
        XCTAssertEqual(item.fix?.action, .chooseDefaultAccounts)
        XCTAssertEqual(item.fix?.title, L10n.string("Default Accounts…"))
    }

    func testNoOtherLoginOffersTheAccountsPage() throws {
        let alone = try XCTUnwrap(
            KeepRunningReadiness(inputs(logins: [login(personal, "Personal")])).item(.anotherLogin)
        )
        XCTAssertEqual(alone.state, .toDo)
        XCTAssertEqual(alone.fix?.action, .openAccounts)
        XCTAssertEqual(
            alone.detail,
            L10n.format("No other %@ login is signed in.", AgentKind.claude.displayName)
        )

        let switchedOff = try XCTUnwrap(KeepRunningReadiness(inputs(logins: [
            login(personal, "Personal"),
            login(work, "Work", enabled: false)
        ])).item(.anotherLogin))
        XCTAssertEqual(
            switchedOff.detail,
            L10n.format("Other %@ logins are switched off.", AgentKind.claude.displayName)
        )
        XCTAssertEqual(KeepRunningReadiness(inputs(logins: [login(personal, "Personal")])).summary, .toDo)
    }

    /// A named login is the user's explicit answer: it ignores the project's list, and it is the
    /// only login ever tried.
    func testAPinnedLoginIgnoresTheList() {
        let pinned = inputs(policy: .resumeVia(spare), projectAccounts: [work])
        let destinations = KeepRunningReadiness.destinations(for: pinned, policy: .resumeVia(spare))
        XCTAssertEqual(destinations.source, .pinned(spare))
        XCTAssertEqual(destinations.logins.map(\.id), [spare])
        XCTAssertEqual(KeepRunningReadiness(pinned).item(.anotherLogin)?.detail, L10n.format("Only %@", "Spare"))
    }

    /// After one move a named login is the login the chat is on, and the answer can never move
    /// it again. The guide says so and offers the ranked answer instead.
    func testAPinnedLoginItIsAlreadyOnHasNowhereToGo() throws {
        let item = try XCTUnwrap(KeepRunningReadiness(inputs(
            policy: .resumeVia(work),
            current: work.handle
        )).item(.anotherLogin))
        XCTAssertEqual(item.state, .toDo)
        XCTAssertEqual(item.detail, L10n.format("It is already on %@.", "Work"))
        XCTAssertEqual(item.fix, .init(action: .moveToBestLogin, title: L10n.string("Use Best Login")))

        let gone = try XCTUnwrap(KeepRunningReadiness(inputs(
            policy: .resumeVia(spare),
            logins: [login(personal, "Personal"), login(spare, "Spare", enabled: false)]
        )).item(.anotherLogin))
        XCTAssertEqual(gone.detail, L10n.format("%@ is not available.", "Spare"))
    }

    /// A chat that does not move yet is shown the logins the fix would arm, under the ranked
    /// answer the fix writes, rather than nothing until it is pressed.
    func testTheLoginsShownBeforeTheFixAreTheOnesItWouldArm() throws {
        let item = try XCTUnwrap(KeepRunningReadiness(inputs(
            policy: .flagOnly,
            projectAccounts: [spare, work]
        )).item(.anotherLogin))
        XCTAssertEqual(item.state, .done)
        XCTAssertEqual(item.detail, L10n.format("%@, then %@", "Spare", "Work"))
    }

    // MARK: - What Leaves It Stopped

    func testWhatLeavesAKeptChatStoppedAppearsOnlyWhenPresent() {
        let clear = KeepRunningReadiness(inputs())
        XCTAssertNil(clear.item(.curfew))
        XCTAssertNil(clear.item(.launchFailure))
        XCTAssertNil(clear.item(.archived))

        var held = inputs()
        held.curfewHolds = true
        held.lastLaunchFailed = true
        held.isArchived = true
        let readiness = KeepRunningReadiness(held)

        XCTAssertEqual(
            readiness.items.map(\.check),
            [.pinned, .keepPinnedSessionsRunning, .agentMovesLogins, .terminalSurface,
             .movesAtLimit, .anotherLogin, .curfew, .launchFailure, .archived, .backgroundHost],
            "what stops it reads after the steps and before the optional one"
        )
        for check in [KeepRunningReadiness.Check.curfew, .launchFailure, .archived] {
            XCTAssertEqual(readiness.item(check)?.state, .blocked, "\(check)")
            XCTAssertNil(readiness.item(check)?.fix, "\(check)")
        }
        XCTAssertEqual(readiness.summary, .blocked)
        XCTAssertEqual(readiness.statusLine, L10n.string("Something below will stop it."))
    }

    // MARK: - The Help's Numbers

    /// The "?" states the restart backoff and the move budget in words; these are the policies
    /// those words describe, so changing either fails here first.
    func testTheHelpStatesThePoliciesItDescribes() {
        XCTAssertEqual(SessionKeepAwakePolicy.restartDelays.first, 2, "\"from 2 seconds\"")
        XCTAssertEqual(SessionKeepAwakePolicy.restartDelays.last, 5 * 60, "\"up to 5 minutes\"")
        XCTAssertEqual(SessionKeepAwakePolicy.restartDelays.count, 5, "\"after five restarts\"")
        XCTAssertEqual(LimitRecoveryDefaults.automaticMigrationWindow, 60 * 60, "\"an hour\"")
        XCTAssertEqual(LimitRecoveryDefaults.automaticMigrationAllowance, 3)
    }
}
