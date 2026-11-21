import XCTest
@testable import Threading

/// Subagents: a chat starting a chat of its own, on any provider, without the Manager role.
///
/// Admission and reach are the control plane's, so they are driven through the real plane with
/// fakes. Report-back and lifecycle are driven through their owners with injected dependencies,
/// posting the same events the app posts.
@MainActor
final class SubagentAdmissionTests: XCTestCase {

    // MARK: - Admission

    func testAnyChatMayStartASubagentWithoutAGrant() {
        let fixture = Fixture()

        XCTAssertNil(fixture.plane().admitSubagent(fixture.plan(), from: fixture.actor))
    }

    func testASubagentCannotStartSubagentsOfItsOwn() {
        var fixture = Fixture()
        let child = fixture.addSubagent()

        XCTAssertEqual(
            fixture.plane().admitSubagent(fixture.plan(), from: .agentSession(child.id)),
            .subagentCannotDelegate
        )
    }

    func testLiveSubagentsAreCappedAndArchivedOnesDoNotCount() {
        var fixture = Fixture()
        for _ in 0..<SubagentChatDefaults.maximumLiveSubagents { fixture.addSubagent() }

        XCTAssertEqual(
            fixture.plane().admitSubagent(fixture.plan(), from: fixture.actor),
            .subagentsAtCapacity(limit: SubagentChatDefaults.maximumLiveSubagents)
        )

        fixture.project.sessions[fixture.project.sessions.count - 1].isArchived = true
        XCTAssertNil(fixture.plane().admitSubagent(fixture.plan(), from: fixture.actor))
    }

    func testTheParentsOwnPermissionModeIsTheCeiling() {
        var fixture = Fixture()
        fixture.project.sessions[0].permissionMode = .acceptEdits
        let plane = fixture.plane()

        XCTAssertNil(plane.admitSubagent(fixture.plan(permission: .acceptEdits), from: fixture.actor))
        XCTAssertEqual(
            plane.admitSubagent(fixture.plan(permission: .bypassPermissions), from: fixture.actor),
            .planExceedsParent(field: "permission_mode")
        )
    }

    func testASubagentNeverMergesItsWorkspaceOnItsOwn() {
        let fixture = Fixture()

        XCTAssertEqual(
            fixture.plane().admitSubagent(
                fixture.plan(delivery: .mergeAndCleanUp),
                from: fixture.actor
            ),
            .planExceedsParent(field: "managed_workspace_plan.delivery")
        )
        XCTAssertNil(
            fixture.plane().admitSubagent(fixture.plan(delivery: .keepForReview), from: fixture.actor)
        )
    }

    func testARuntimeThatCannotReportBackIsRefusedInItsOwnWords() {
        let fixture = Fixture()
        let refusal = fixture.plane().admitSubagent(
            fixture.plan(kind: .openCode, native: false),
            from: fixture.actor
        )

        XCTAssertEqual(refusal, .subagentCannotReportBack(.openCode))
        XCTAssertTrue(refusal?.toolWords.contains("OpenCode") == true)
    }

    // MARK: - Surfaces

    /// Claude's `Stop` hook hands Threading `last_assistant_message`, and `CompletedTurnSnapshotStore`
    /// captures it at the boundary, so its terminal can report back exactly as a native chat does.
    func testAClaudeTerminalIsAdmittedBecauseItsStopHookCarriesTheReply() {
        let fixture = Fixture()

        XCTAssertNil(fixture.plane().admitSubagent(
            fixture.plan(kind: .claude, native: false),
            from: fixture.actor
        ))
    }

    func testATerminalWhoseHookCarriesNoReplyIsRefusedWithTheNativeChatAsTheWayOut() {
        let fixture = Fixture()
        let refusal = fixture.plane().admitSubagent(
            fixture.plan(kind: .codex, native: false),
            from: fixture.actor
        )

        XCTAssertEqual(refusal, .subagentCannotReportBack(.codex))
        XCTAssertTrue(refusal?.toolWords.contains("uses_native_ui") == true)
    }

    /// The reply capability is a claim about a *terminal*'s hook, so only a runtime with a
    /// terminal may make it; Codex's hooks are installed per account and only when the user says
    /// so, which is why it is not claimed there.
    func testOnlyATerminalRuntimeClaimsAHookReportedReply() {
        for kind in AgentKind.allCases where kind.supports(.lifecycleReportedFinalReply) {
            XCTAssertTrue(kind.supports(.terminalUI), "\(kind) claims a terminal reply without a terminal")
        }
        XCTAssertTrue(AgentKind.claude.supports(.lifecycleReportedFinalReply))
        XCTAssertFalse(AgentKind.codex.supports(.lifecycleReportedFinalReply))
    }

    // MARK: - Posture

    /// The parent's *running* mode decides, not the mode it was launched with: a chat left to the
    /// CLI's own default and switched to Auto inside its terminal has no record at all.
    func testTheParentsRunningModeIsTheCeilingNotItsLaunchRecord() {
        let fixture = Fixture()
        let plane = fixture.plane(posture: { $0 == fixture.parent.id ? .auto : nil })

        XCTAssertNil(fixture.parent.permissionMode)
        XCTAssertEqual(plane.subagentPermissionCeiling(for: fixture.parent.id), .auto)
        XCTAssertNil(plane.admitSubagent(fixture.plan(permission: .auto), from: fixture.actor))
        XCTAssertEqual(
            plane.admitSubagent(fixture.plan(permission: .bypassPermissions), from: fixture.actor),
            .planExceedsParent(field: "permission_mode")
        )
    }

    func testAnObservedModeBelowTheLaunchRecordLowersTheCeiling() {
        var fixture = Fixture()
        fixture.project.sessions[0].permissionMode = .bypassPermissions
        let plane = fixture.plane(posture: { _ in .manual })

        XCTAssertEqual(
            plane.admitSubagent(fixture.plan(permission: .bypassPermissions), from: fixture.actor),
            .planExceedsParent(field: "permission_mode")
        )
    }

    func testWithNothingObservedTheLaunchRecordAndThenManualStillCap() {
        var fixture = Fixture()
        XCTAssertEqual(fixture.plane().subagentPermissionCeiling(for: fixture.parent.id), .manual)

        fixture.project.sessions[0].permissionMode = .acceptEdits
        XCTAssertEqual(fixture.plane().subagentPermissionCeiling(for: fixture.parent.id), .acceptEdits)
        XCTAssertNil(fixture.plane().subagentPermissionCeiling(for: SessionID()))
    }

    // MARK: - Checkouts

    /// A subagent started in another worktree is filed under that checkout's project; it is the
    /// parent's all the same, so it counts against the same four.
    func testSubagentsFiledUnderAnotherCheckoutCountAgainstTheParent() {
        let fixture = Fixture()
        var checkout = Project(name: "Alpha worktree", folderURL: URL(fileURLWithPath: "/tmp/alpha-worktree"))
        for _ in 0..<SubagentChatDefaults.maximumLiveSubagents {
            var child = AgentSession(kind: .claude, title: "Elsewhere", usesNativeUI: false)
            child.lineage = .subagent(of: fixture.parent.id)
            checkout.sessions.append(child)
        }

        XCTAssertEqual(
            fixture.plane(others: [checkout]).admitSubagent(fixture.plan(), from: fixture.actor),
            .subagentsAtCapacity(limit: SubagentChatDefaults.maximumLiveSubagents)
        )
        XCTAssertNil(
            fixture.plane(others: [checkout]).authorize(
                fixture.actor,
                operation: .stopSubagentTurn,
                target: checkout.sessions[0].id
            ),
            "the lineage reaches a subagent wherever it is filed"
        )
    }

    // MARK: - Stopping

    func testAParentStopsItsOwnSubagentsTurnAndItsChatStaysOpen() {
        var fixture = Fixture()
        let child = fixture.addSubagent()
        var stopped: [SessionID] = []
        let plane = fixture.plane(
            runtime: { _ in .test(activity: .working) },
            stopTurn: { id, done in stopped.append(id); done(.stopped) }
        )

        var outcome: ControlStopOutcome?
        plane.stopSubagentTurn(child.id, from: fixture.actor) { outcome = $0 }

        XCTAssertEqual(stopped, [child.id])
        guard case .stopped(let row) = outcome else { return XCTFail("\(String(describing: outcome))") }
        XCTAssertEqual(row.id, child.id)
    }

    /// A terminal's Escape is a keystroke, not a receipt: its own report settles the turn.
    func testATerminalStopIsReportedAsTheKeyPressItWas() {
        var fixture = Fixture()
        let child = fixture.addSubagent()
        let plane = fixture.plane(
            runtime: { _ in .test(activity: .working) },
            stopTurn: { _, done in done(.interruptSent) }
        )

        var outcome: ControlStopOutcome?
        plane.stopSubagentTurn(child.id, from: fixture.actor) { outcome = $0 }

        guard case .interruptSent = outcome else { return XCTFail("\(String(describing: outcome))") }
    }

    /// Inside the Escape spacing the gate answers `.tooSoon`, and the parent hears that in words —
    /// never a key press that did not happen, since the turn now running may be a new one the
    /// first Escape never reached.
    func testAStopInsideTheEscapeSpacingIsRefusedRatherThanPretended() {
        var fixture = Fixture()
        let child = fixture.addSubagent()
        var receipts: [SessionTurnStopReceipt] = [.interruptSent, .tooSoon(retryAfter: 24.2)]
        let plane = fixture.plane(
            runtime: { _ in .test(activity: .working) },
            stopTurn: { _, done in done(receipts.removeFirst()) }
        )
        var outcomes: [ControlStopOutcome] = []

        plane.stopSubagentTurn(child.id, from: fixture.actor) { outcomes.append($0) }
        plane.stopSubagentTurn(child.id, from: fixture.actor) { outcomes.append($0) }

        guard case .interruptSent = outcomes.first else { return XCTFail("\(outcomes)") }
        XCTAssertEqual(outcomes.last, .refused(.terminalStopTooSoon(retryAfterSeconds: 25)))
        XCTAssertTrue(ControlRefusal.terminalStopTooSoon(retryAfterSeconds: 25).toolWords.contains("25 s"))
    }

    /// A pending archive can be an ordinary one made while the subagent was settled; when the
    /// parent then archives it mid-turn, the turn is still stopped before the archive lands.
    func testArchivingAWorkingSubagentStopsItEvenWithAnEarlierRequestPending() {
        var fixture = Fixture()
        let child = fixture.addSubagent()
        var stopped: [SessionID] = []
        let plane = fixture.plane(
            runtime: { _ in .test(activity: .working) },
            stoppingArchive: { _, _, _ in .alreadyPending },
            stopTurn: { id, done in stopped.append(id); done(.stopped) }
        )

        guard case .stoppingTurn(_, waitsForSettle: false) = plane.archive(child.id, reason: nil, from: fixture.actor) else {
            return XCTFail("a working subagent's archive was not admitted")
        }
        XCTAssertEqual(stopped, [child.id])
    }

    /// A managed workspace is delivered as its archive lands, so a working subagent with one is
    /// stopped and archived only once the stopped turn has settled — never delivered while its
    /// agent may still be writing.
    func testAWorkingSubagentWithAManagedWorkspaceIsArchivedOnlyOnceItSettles() {
        var fixture = Fixture()
        var child = fixture.addSubagent()
        child.managedWorkspace = ManagedWorkspace(
            repositoryRoot: "/tmp/alpha",
            sourceCheckoutPath: "/tmp/alpha",
            worktreeRoot: "/tmp/alpha-review",
            executionPath: "/tmp/alpha-review",
            targetBranch: "main",
            baseCommit: String(repeating: "b", count: 40),
            delivery: .keepForReview,
            publication: nil,
            remoteBranch: nil,
            state: .active
        )
        fixture.project.sessions[fixture.project.sessions.count - 1] = child
        var settling: [SessionID] = []
        var stopped: [SessionID] = []
        let plane = fixture.plane(
            runtime: { _ in .test(activity: .working) },
            managerArchive: { id, _, _ in settling.append(id); return .scheduled },
            stoppingArchive: { _, _, _ in XCTFail("a managed workspace was archived out from under its agent"); return .scheduled },
            stopTurn: { id, done in stopped.append(id); done(.stopped) }
        )

        guard case .stoppingTurn(_, waitsForSettle: true) = plane.archive(child.id, reason: nil, from: fixture.actor) else {
            return XCTFail("a working subagent's archive was not admitted")
        }
        XCTAssertEqual(settling, [child.id])
        XCTAssertEqual(stopped, [child.id])
    }

    func testNothingIsPressedWhenNoTurnIsInFlight() {
        var fixture = Fixture()
        let child = fixture.addSubagent()
        let plane = fixture.plane(
            runtime: { _ in .test(activity: .idle) },
            stopTurn: { _, _ in XCTFail("an idle subagent was interrupted") }
        )

        var outcome: ControlStopOutcome?
        plane.stopSubagentTurn(child.id, from: fixture.actor) { outcome = $0 }

        guard case .nothingRunning = outcome else { return XCTFail("\(String(describing: outcome))") }
    }

    func testOnlyTheParentsOwnSubagentsTurnMayBeStopped() {
        let fixture = Fixture()
        // A manager may archive the sibling, but stopping a turn is not a manager operation.
        let grant = ControlGrant.manager(
            sessionID: fixture.parent.id,
            projectID: fixture.project.id,
            maximumPermissionMode: .manual,
            origin: .newManagerTemplate
        )
        let plane = fixture.plane(
            runtime: { _ in .test(activity: .working) },
            grants: { _ in [grant] },
            stopTurn: { _, _ in XCTFail("another chat's turn was interrupted") }
        )

        var sibling: ControlStopOutcome?
        plane.stopSubagentTurn(fixture.sibling.id, from: fixture.actor) { sibling = $0 }
        XCTAssertEqual(sibling, .refused(.notPermitted(.stopSubagentTurn)))

        var itself: ControlStopOutcome?
        plane.stopSubagentTurn(fixture.parent.id, from: fixture.actor) { itself = $0 }
        XCTAssertEqual(itself, .refused(.targetIsCaller))
    }

    /// *A turn started in front of the user is theirs.*
    func testATurnTheUserTypedIsTheirsToStop() {
        var fixture = Fixture()
        let child = fixture.addSubagent()
        let plane = fixture.plane(
            runtime: { _ in .test(activity: .working) },
            stopTurn: { _, _ in XCTFail("the user's own turn was interrupted") },
            typedByUser: { $0 == child.id }
        )

        var outcome: ControlStopOutcome?
        plane.stopSubagentTurn(child.id, from: fixture.actor) { outcome = $0 }

        XCTAssertEqual(outcome, .refused(.subagentTurnBelongsToUser))
    }

    func testATerminalThatCannotSafelyTakeEscapeIsRefusedInWords() {
        var fixture = Fixture()
        let child = fixture.addSubagent()
        let plane = fixture.plane(
            runtime: { _ in .test(activity: .working) },
            stopTurn: { _, done in done(.terminalNotInterruptible) }
        )

        var outcome: ControlStopOutcome?
        plane.stopSubagentTurn(child.id, from: fixture.actor) { outcome = $0 }

        XCTAssertEqual(outcome, .refused(.terminalTurnCannotBeStopped))
        XCTAssertTrue(ControlRefusal.terminalTurnCannotBeStopped.toolWords.contains("archive_session"))
    }

    // MARK: - Archiving a Working Subagent

    /// The failure this exists for: archiving a subagent mid-turn answered "That terminal is
    /// mid-turn or still starting" and filed nothing. Now its turn is stopped and the archive is
    /// armed to land after the settle grace whether or not that turn honours the stop.
    func testArchivingAWorkingSubagentStopsItsTurnAndArmsAnArchiveThatLandsAnyway() {
        var fixture = Fixture()
        let child = fixture.addSubagent()
        let parentID = fixture.parent.id
        var stopped: [SessionID] = []
        var armed: [SessionID] = []
        let plane = fixture.plane(
            runtime: { _ in .test(activity: .working) },
            stoppingArchive: { id, _, requester in
                XCTAssertEqual(requester, parentID)
                armed.append(id)
                return .scheduled
            },
            stopTurn: { id, done in stopped.append(id); done(.stopped) }
        )

        guard case .stoppingTurn(let row, waitsForSettle: false) = plane.archive(child.id, reason: "Superseded", from: fixture.actor) else {
            return XCTFail("a working subagent's archive was not admitted")
        }
        XCTAssertEqual(row.id, child.id)
        XCTAssertEqual(armed, [child.id])
        XCTAssertEqual(stopped, [child.id])
    }

    /// A manager's child is still refused mid-turn: the manager did not start that work.
    func testAWorkingChatThatIsNotTheCallersSubagentIsStillRefused() {
        let fixture = Fixture()
        let grant = ControlGrant.manager(
            sessionID: fixture.parent.id,
            projectID: fixture.project.id,
            maximumPermissionMode: .manual,
            origin: .newManagerTemplate
        )
        let plane = fixture.plane(
            runtime: { _ in .test(activity: .working) },
            grants: { _ in [grant] },
            stoppingArchive: { _, _, _ in XCTFail("a managed child was stopped"); return .scheduled }
        )

        XCTAssertEqual(
            plane.archive(fixture.sibling.id, reason: nil, from: fixture.actor),
            .refused(.targetBusy)
        )
    }

    func testTheUsersOwnTurnHoldsTheArchiveOfASubagentToo() {
        var fixture = Fixture()
        let child = fixture.addSubagent()
        let plane = fixture.plane(
            runtime: { _ in .test(activity: .working) },
            stoppingArchive: { _, _, _ in XCTFail("the user's turn was archived away"); return .scheduled },
            typedByUser: { $0 == child.id }
        )

        XCTAssertEqual(
            plane.archive(child.id, reason: nil, from: fixture.actor),
            .refused(.subagentTurnBelongsToUser)
        )
    }

    func testStartsAreRateLimitedAndARefusalSpendsNothing() {
        let fixture = Fixture()
        let plane = fixture.plane()
        let now = Date(timeIntervalSince1970: 1_000_000)
        for _ in 0..<20 {
            XCTAssertNil(plane.admitSubagent(fixture.plan(), from: fixture.actor, at: now, recordStart: false))
        }

        // A refused start must not count against the window.
        XCTAssertNotNil(plane.admitSubagent(fixture.plan(delivery: .mergeAndCleanUp), from: fixture.actor, at: now))
        for _ in 0..<SubagentChatDefaults.maximumStartsPerWindow {
            XCTAssertNil(plane.admitSubagent(fixture.plan(), from: fixture.actor, at: now))
        }
        XCTAssertEqual(
            plane.admitSubagent(fixture.plan(), from: fixture.actor, at: now),
            .subagentStartRateReached(
                limit: SubagentChatDefaults.maximumStartsPerWindow,
                minutes: Int(SubagentChatDefaults.startWindow / 60)
            )
        )
        let later = now.addingTimeInterval(SubagentChatDefaults.startWindow + 1)
        XCTAssertNil(plane.admitSubagent(fixture.plan(), from: fixture.actor, at: later))
    }

    func testTheParentsCurfewHoldsItsSubagentsToo() {
        let fixture = Fixture()
        let plane = fixture.plane(heldByCurfew: { $0 == fixture.parent.id ? "Curfew" : nil })

        XCTAssertEqual(
            plane.admitSubagent(fixture.plan(), from: fixture.actor),
            .targetHeldByCurfew(reason: "Curfew")
        )
    }

    // MARK: - Reach

    func testAParentMayArchiveItsOwnSubagentButNotASibling() {
        var fixture = Fixture()
        let child = fixture.addSubagent()
        let plane = fixture.plane()

        XCTAssertNil(plane.authorize(fixture.actor, operation: .archiveSession, target: child.id))
        XCTAssertEqual(
            plane.authorize(fixture.actor, operation: .archiveSession, target: fixture.sibling.id),
            .notPermitted(.archiveSession)
        )
    }

    func testAManagerGrantNeverPersistsAnImplicitOnlyOperation() throws {
        let grant = ControlGrant.manager(
            sessionID: SessionID(),
            projectID: ProjectID(),
            maximumPermissionMode: .manual,
            origin: .newManagerTemplate
        )

        XCTAssertTrue(grant.operations.isDisjoint(with: ControlOperation.implicitOnlyOperations))
        XCTAssertEqual(
            ControlOperation.managerOperations.subtracting([.respondToPermission]),
            ControlOperation.prePermissionResponseManagerOperations,
            "a new manager operation needs its own historical upgrade step"
        )
    }

    // MARK: - Fixture

    private struct Fixture {
        var project: Project
        var parent: AgentSession { project.sessions[0] }
        var sibling: AgentSession { project.sessions[1] }
        var actor: ControlActor { .agentSession(parent.id) }

        init() {
            let parent = AgentSession(kind: .claude, title: "Parent", usesNativeUI: true)
            let sibling = AgentSession(kind: .codex, title: "Sibling", usesNativeUI: true)
            project = Project(name: "Alpha", folderURL: URL(fileURLWithPath: "/tmp/alpha"))
            project.sessions = [parent, sibling]
        }

        @discardableResult
        mutating func addSubagent() -> AgentSession {
            var child = AgentSession(kind: .codex, title: "Subagent", usesNativeUI: true)
            child.lineage = .subagent(of: parent.id)
            project.sessions.append(child)
            return child
        }

        func plan(
            kind: AgentKind = .codex,
            native: Bool = true,
            permission: AgentPermissionMode? = nil,
            delivery: ManagedWorkspaceDelivery? = nil
        ) -> ScheduledSessionPlan {
            ScheduledSessionPlan(
                projectID: project.id,
                kind: kind,
                accountHandle: .standard,
                model: nil,
                reasoningEffort: nil,
                branch: nil,
                usesNativeUI: native,
                permissionMode: permission,
                managedWorkspacePlan: delivery.map { ManagedWorkspacePlan(delivery: $0) }
            )
        }

        /// `others` are further checkouts of the same repository; giving any turns the plane's
        /// project list on, which is what the cross-checkout rules read.
        @MainActor
        func plane(
            heldByCurfew: @escaping (SessionID) -> String? = { _ in nil },
            runtime: @escaping (SessionID) -> SessionRuntimeSnapshot = { _ in .dormant },
            others: [Project] = [],
            grants: @escaping (ControlActor) -> [ControlGrant] = { _ in [] },
            managerArchive: @escaping (SessionID, String?, SessionID) -> SessionArchiveRequestOutcome = {
                _, _, _ in .scheduled
            },
            stoppingArchive: @escaping (SessionID, String?, SessionID) -> SessionArchiveRequestOutcome = {
                _, _, _ in .scheduled
            },
            stopTurn: @escaping @MainActor (SessionID, @escaping @MainActor (SessionTurnStopReceipt) -> Void) -> Void = {
                _, done in done(.stopped)
            },
            typedByUser: @escaping (SessionID) -> Bool = { _ in false },
            posture: @escaping (SessionID) -> AgentPermissionMode? = { _ in nil }
        ) -> WorkspaceControlPlane {
            let projects = [project] + others
            let listed = others.isEmpty ? [] : projects
            return WorkspaceControlPlane(dependencies: WorkspaceControlPlane.Dependencies(
                session: { id in projects.lazy.flatMap(\.sessions).first { $0.id == id } },
                projectForSession: { id in projects.first { $0.sessions.contains { $0.id == id } } },
                activity: { _ in .idle },
                runtime: runtime,
                surface: { _ in .chat },
                deliver: { _, _, done in done(.sentNow) },
                steer: { _, _ in .steered },
                armWatch: { _, _, timeout in .armed(awaiting: .turnSettled, expiresAfter: timeout) },
                heldByCurfew: heldByCurfew,
                grants: grants,
                allProjects: { listed },
                requestManagerArchive: managerArchive,
                requestStoppingArchive: stoppingArchive,
                stopTurn: stopTurn,
                turnTypedByUser: typedByUser,
                permissionPosture: posture
            ))
        }
    }
}

// MARK: - Lineage

final class SessionLineageTests: XCTestCase {

    func testLineageRoundTripsAndNestsTheRowUnderItsParent() throws {
        let parentID = SessionID()
        var session = AgentSession(kind: .codex, title: "Subagent")
        session.lineage = .subagent(of: parentID)

        let decoded = try JSONDecoder().decode(
            AgentSession.self,
            from: JSONEncoder().encode(session)
        )

        XCTAssertEqual(decoded.lineage, .subagent(of: parentID))
        XCTAssertEqual(decoded.subagentParentID, parentID)
        XCTAssertEqual(decoded.nestingParentID, parentID)
        XCTAssertFalse(decoded.isSideChat, "a subagent is not a fork; its row keeps its agent mark")
    }

    func testALineageThisBuildCannotReadLeavesTheRowStanding() throws {
        let session = AgentSession(kind: .codex, title: "From a later build")
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(session)) as? [String: Any]
        )
        object["lineage"] = ["laterCase": ["of": UUID().uuidString]]

        let decoded = try JSONDecoder().decode(
            AgentSession.self,
            from: JSONSerialization.data(withJSONObject: object)
        )

        XCTAssertNil(decoded.lineage)
    }

    func testALineageNamingTheRowItselfIsDropped() throws {
        var session = AgentSession(kind: .codex, title: "Its own parent")
        session.lineage = .subagent(of: session.id)

        let decoded = try JSONDecoder().decode(
            AgentSession.self,
            from: JSONEncoder().encode(session)
        )

        XCTAssertNil(decoded.lineage)
    }
}

// MARK: - Report-Back

@MainActor
final class SubagentReportBackTests: XCTestCase {

    func testACompletedBriefTurnIsMailedFromTheSubagentToItsParent() {
        let fixture = ReportFixture()

        fixture.completeTurn()

        XCTAssertEqual(fixture.mailed.map(\.text), ["Found it: the cache key omits the locale."])
        XCTAssertEqual(fixture.mailed.first?.parent, fixture.parentID)
        XCTAssertEqual(fixture.mailed.first?.child, fixture.child.id)
        XCTAssertEqual(fixture.reports, 1)
    }

    func testATurnTheUserTypedIsNotMailed() {
        let fixture = ReportFixture()

        fixture.reporter.turnStarted(sessionID: fixture.child.id, prompt: "What did you change?")
        fixture.completeTurn()

        XCTAssertTrue(fixture.mailed.isEmpty)
    }

    func testATurnOpenedByMailOrTheBriefIsMailed() {
        let fixture = ReportFixture()

        fixture.reporter.turnStarted(sessionID: fixture.child.id, prompt: "What did you change?")
        fixture.reporter.turnStarted(
            sessionID: fixture.child.id,
            prompt: "[Cross-session message from “Parent” — Threading session x in this project.]\n\nGo on."
        )
        fixture.completeTurn()

        XCTAssertEqual(fixture.mailed.count, 1, "the later, agent-opened turn is the one that ran")
    }

    func testNothingIsMailedOnceTheParentsTenureHasEnded() {
        let fixture = ReportFixture()
        fixture.supervision = nil

        fixture.completeTurn()

        XCTAssertTrue(fixture.mailed.isEmpty)
    }

    func testATurnWithoutACapturedReplyMailsNothing() {
        let fixture = ReportFixture()
        fixture.reply = nil

        fixture.completeTurn()

        XCTAssertTrue(fixture.mailed.isEmpty, "a limit or an exit is watch_session's to report")
    }

    func testATurnThatCapturesNothingDoesNotMailTheLastReplyAgain() {
        let fixture = ReportFixture()

        fixture.completeTurn()
        fixture.completeTurn(captures: false)

        XCTAssertEqual(fixture.mailed.count, 1)
    }

    func testAReplyOverMailsBoundIsCutOnACharacterWithAMarkedNote() throws {
        let reply = String(repeating: "å", count: SubagentReportBack.maximumMailUTF8Bytes)

        let body = try XCTUnwrap(SubagentReportBack.mailBody(for: reply))

        XCTAssertLessThanOrEqual(body.utf8.count, SubagentReportBack.maximumMailUTF8Bytes)
        XCTAssertTrue(body.hasSuffix(SubagentReportBack.cutNotice))
        XCTAssertNil(SubagentReportBack.mailBody(for: "  \n"))
    }

    // MARK: - Fixture

    @MainActor
    private final class ReportFixture {
        let center = NotificationCenter()
        let parentID = SessionID()
        let child: AgentSession
        var supervision: Supervision?
        var reply: String? = "Found it: the cache key omits the locale."
        /// The capture store's value: a turn that captures nothing leaves the previous one.
        var capture: CompletedTurnSnapshot?
        private var generation: UInt64 = 0
        var mailed: [(text: String, parent: SessionID, child: SessionID)] = []
        var reports = 0
        private(set) var reporter: SubagentReportBack!

        init() {
            var child = AgentSession(kind: .codex, title: "Subagent", usesNativeUI: true)
            child.lineage = .subagent(of: parentID)
            self.child = child
            supervision = Supervision(managerID: parentID, childID: child.id, brief: "Find the bug")
            reporter = SubagentReportBack(center: center, dependencies: .init(
                session: { [unowned self] id in id == self.child.id ? self.child : nil },
                supervision: { [unowned self] _ in self.supervision },
                snapshot: { [unowned self] _ in self.capture },
                mail: { [unowned self] text, parent, child in self.mailed.append((text, parent, child)) },
                recordReport: { [unowned self] _ in self.reports += 1 }
            ))
            reporter.start()
        }

        /// A whole turn: it starts, the provider captures `reply` (or nothing), and it settles.
        func completeTurn(captures: Bool = true) {
            post(from: .idle, to: .working)
            if captures {
                generation += 1
                capture = CompletedTurnSnapshot(
                    sessionID: child.id,
                    generation: generation,
                    finalAssistantText: reply
                )
            }
            post(from: .working, to: .idle)
        }

        private func post(from previous: SessionActivity, to current: SessionActivity) {
            center.post(SessionRuntimeDidChange(
                sessionID: child.id,
                transition: SessionRuntimeTransition(
                    previous: .test(activity: previous),
                    current: .test(activity: current)
                ),
                cause: nil
            ))
        }
    }
}

// MARK: - Lifecycle

@MainActor
final class SubagentLifecycleTests: XCTestCase {

    func testArchivingAParentArchivesItsSubagentsAndUndoBringsThemBack() {
        let center = NotificationCenter()
        let parentID = SessionID()
        let first = SessionID()
        let second = SessionID()
        var live: [SessionID] = [first, second]
        var archived: [SessionID: Bool] = [:]
        var readopted: [SessionID] = []
        let lifecycle = SubagentLifecycle(center: center, dependencies: .init(
            liveSubagents: { $0 == parentID ? live : [] },
            setArchived: { archived[$1] = $0 },
            readopt: { child, parent in
                XCTAssertEqual(parent, parentID)
                readopted.append(child)
            }
        ))
        lifecycle.start()

        center.post(SessionArchivedStateDidChange(sessionID: parentID, isArchived: true))
        XCTAssertEqual(archived, [first: true, second: true])

        // Something archived the subagents with it; nothing else is touched on restore.
        live = []
        center.post(SessionArchivedStateDidChange(sessionID: parentID, isArchived: false))
        XCTAssertEqual(archived, [first: false, second: false])
        XCTAssertEqual(readopted, [first, second])
    }

    func testRestoringAParentRestoresOnlyWhatItsArchiveTook() {
        let center = NotificationCenter()
        let parentID = SessionID()
        var calls = 0
        let lifecycle = SubagentLifecycle(center: center, dependencies: .init(
            liveSubagents: { _ in [] },
            setArchived: { _, _ in calls += 1 },
            readopt: { _, _ in calls += 1 }
        ))
        lifecycle.start()

        center.post(SessionArchivedStateDidChange(sessionID: parentID, isArchived: true))
        center.post(SessionArchivedStateDidChange(sessionID: parentID, isArchived: false))

        XCTAssertEqual(calls, 0, "a subagent the user archived earlier stays archived")
    }
}

// MARK: - Catalogue

final class SubagentCatalogTests: XCTestCase {

    func testTheSubagentToolsShareTheirOwnSwitchableGroup() {
        XCTAssertEqual(MCPToolCatalog.subagents.tools.map(\.name), ["start_subagent", "stop_subagent"])
        for name in ["start_subagent", "stop_subagent"] {
            XCTAssertFalse(
                MCPTools.supervisionTools.contains(name),
                "delegating is every chat's; \(name) must not hide behind a manager grant"
            )
        }
    }

    func testThePrefixNamesTheToolWithinItsBudget() {
        let everything = MCPToolCatalog.decisionPrefix(for: MCPToolCatalog.groups)
        XCTAssertTrue(everything.contains("start_subagent"))
        XCTAssertLessThanOrEqual(everything.count, MCPInstructionDefaults.decisionPrefixCharacterLimit)

        let delegationOnly = MCPToolCatalog.decisionPrefix(for: [MCPToolCatalog.subagents])
        XCTAssertTrue(delegationOnly.contains("start_subagent"))
        XCTAssertFalse(delegationOnly.contains("mail_send"))
    }

    func testARemoteSessionIsNotOfferedIt() {
        XCTAssertFalse(MCPRemoteSessionToolScope.reaches(toolNamed: "start_subagent"))
        XCTAssertFalse(MCPRemoteSessionToolScope.reaches(toolNamed: "stop_subagent"))
    }

    func testAWorktreeIsNamedByItsPathAtTheTopOfTheCall() throws {
        let arguments = try JSONDecoder().decode(
            StartSubagentArguments.self,
            from: Data(#"{"brief":"Port it","checkout_path":"/tmp/alpha-wt","plan":{"uses_native_ui":false}}"#.utf8)
        )

        XCTAssertEqual(arguments.checkoutPath, "/tmp/alpha-wt")
        XCTAssertEqual(arguments.plan?.usesNativeUI, false)
    }
}
