import AppKit
import XCTest
@testable import Threading

@MainActor
final class DelegationPermissionsTests: HostedStoreTestCase {
    private func fixture() throws -> (Project, AgentSession, WorkspaceControlPlane) {
        let projects = ProjectStore.shared
        let project = try XCTUnwrap(projects.addProject(folderURL: URL(fileURLWithPath: NSTemporaryDirectory())))
        let parent = try XCTUnwrap(projects.addSession(to: project.id, kind: .claude,
                                                       usesNativeUI: true, title: "VERIFICATION"))
        let control = WorkspaceControlPlane(dependencies: .init(
            session: { projects.session(withID: $0) }, projectForSession: { projects.project(forSessionID: $0) },
            activity: { _ in .working }, surface: { _ in .chat },
            deliver: { _, _, done in done(.sentNow) }, steer: { _, _ in .steered },
            armWatch: { _, _, timeout in .armed(awaiting: .turnSettled, expiresAfter: timeout) },
            grants: { ControlGrantStore.shared.storedGrants(for: $0) }))
        return (project, parent, control)
    }

    private func plan(_ project: Project, mode: AgentPermissionMode? = .plan,
                      provider: AgentKind = .codex, handle: AccountHandle = .standard) -> ScheduledSessionPlan {
        ScheduledSessionPlan(projectID: project.id, kind: provider, accountHandle: handle,
            model: nil, reasoningEffort: nil, branch: nil, usesNativeUI: true,
            permissionMode: mode, managedWorkspacePlan: nil)
    }

    func testDurableExactAccountConsentDoesNotConferManagerAndRevokesImmediately() throws {
        let (project, parent, control) = try fixture()
        let store = ControlGrantStore.shared
        XCTAssertNotNil(control.delegationAccountRefusal(provider: .codex, handle: .standard,
            permissionMode: .plan, parentID: parent.id))
        XCTAssertTrue(store.setDelegationAccount(sessionID: parent.id, provider: .codex,
            handle: .standard, maximumPermissionMode: .plan))
        store.invalidateGrant(parent.id)
        let grant = try XCTUnwrap(store.delegationGrant(for: parent.id, provider: .codex, handle: .standard))
        XCTAssertTrue(grant.operations.isEmpty)
        XCTAssertFalse(store.isManager(parent.id))
        XCTAssertNil(control.delegationAccountRefusal(provider: .codex, handle: .standard,
            permissionMode: .plan, parentID: parent.id))
        XCTAssertNil(control.admitSubagent(plan(project), from: .agentSession(parent.id), recordStart: false))
        XCTAssertNotNil(control.admitSubagent(plan(project, mode: .auto), from: .agentSession(parent.id), recordStart: false))
        XCTAssertNotNil(control.admitSubagent(plan(project, mode: .manual), from: .agentSession(parent.id), recordStart: false))
        XCTAssertNotNil(control.admitSubagent(plan(project, mode: nil), from: .agentSession(parent.id), recordStart: false))
        XCTAssertNotNil(control.delegationAccountRefusal(provider: .codex, handle: AccountHandle(storedName: "other"),
            permissionMode: .plan, parentID: parent.id))
        XCTAssertNil(store.delegationGrant(for: SessionID(), provider: .codex, handle: .standard))
        XCTAssertTrue(store.revokeDelegationAccount(sessionID: parent.id, grantID: grant.id))
        XCTAssertNil(control.delegationGrant(for: plan(project), parentID: parent.id))
        XCTAssertNotNil(control.delegationAccountRefusal(provider: .codex, handle: .standard,
            permissionMode: .plan, parentID: parent.id))
    }

    func testManagerRoleAloneDoesNotAllowAnotherProviderAndExpiryIsCheckedAtAdmission() throws {
        let (project, parent, control) = try fixture()
        let store = ControlGrantStore.shared
        XCTAssertNotNil(store.conferManager(sessionID: parent.id, origin: .user(command: "test")))
        XCTAssertNotNil(control.admitSpawn(plan(project, mode: .manual), from: .agentSession(parent.id)))
        let expiry = Date().addingTimeInterval(60)
        XCTAssertTrue(store.setDelegationAccount(sessionID: parent.id, provider: .codex,
            handle: .standard, maximumPermissionMode: .auto, expiresAt: expiry))
        XCTAssertNil(control.admitSpawn(plan(project, mode: .auto), from: .agentSession(parent.id)))
        XCTAssertNil(control.delegationGrant(for: plan(project), parentID: parent.id, at: expiry))
        XCTAssertNotNil(control.delegationAccountRefusal(provider: .codex, handle: .standard,
            permissionMode: .auto, parentID: parent.id, at: expiry))
        XCTAssertTrue(store.setDelegationAccount(sessionID: parent.id, provider: .codex,
            handle: .standard, maximumPermissionMode: .plan))
        XCTAssertNotNil(control.admitSpawn(plan(project, mode: .auto), from: .agentSession(parent.id)))
        XCTAssertEqual(store.activeGrants(for: .agentSession(parent.id)).filter { $0.delegationAccount != nil }.count, 1)
    }

    func testStaleManagerScopeNeedsAnExplicitOwnerRepairBeforeSpawning() throws {
        let (project, parent, control) = try fixture()
        let old = ControlGrant.manager(sessionID: parent.id, projectID: ProjectID(),
            maximumPermissionMode: .manual, origin: .user(command: "old checkout"))
        XCTAssertTrue(StateManager.shared.saveControlGrant(old))
        ControlGrantStore.shared.invalidateGrant(parent.id)
        let child = plan(project, mode: .manual, provider: .claude)
        XCTAssertNotNil(control.admitSpawn(child, from: .agentSession(parent.id)))
        XCTAssertTrue(ControlGrantStore.shared.moveManagerScopeToCurrentProject(sessionID: parent.id))
        let repaired = try XCTUnwrap(ControlGrantStore.shared.managerGrant(for: parent.id))
        XCTAssertEqual(repaired.scope, .project(project.id))
        XCTAssertEqual(repaired.operations, old.operations)
        XCTAssertEqual(repaired.maximumPermissionMode, old.maximumPermissionMode)
        XCTAssertNil(control.admitSpawn(child, from: .agentSession(parent.id)))
    }

    func testRememberingRequiresSuccessfulPersistenceAndCannotRememberCredits() throws {
        let (_, parent, _) = try fixture()
        var saves = 0
        var finishes = 0
        let request = SubagentAccountApproval(parentID: parent.id,
            plan: SubagentAccountApprovalTests.plan(), brief: "Review",
            accountName: "Work", account: SubagentAccountApprovalTests.account,
            read: { _ in .current(SubagentAccountApprovalTests.usage()) }, refresh: { _, done in done() },
            limits: { _ in [] }, now: { SubagentAccountApprovalTests.now },
            remember: { _ in saves += 1; return false }, completion: { _ in finishes += 1 })
        request.approve(rememberAccount: true)
        XCTAssertEqual(saves, 1)
        XCTAssertEqual(finishes, 0)
        XCTAssertTrue(request.saveFailed)
        request.approve()
        XCTAssertEqual(finishes, 1)
        var spent = SubagentAccountApprovalTests.usage(fraction: 1)
        spent.creditBalance = "20"
        let creditRequest = SubagentAccountApproval(parentID: parent.id,
            plan: SubagentAccountApprovalTests.plan(), brief: "Review",
            accountName: "Work", account: SubagentAccountApprovalTests.account,
            read: { _ in .current(spent) }, refresh: { _, done in done() }, limits: { _ in [] },
            now: { SubagentAccountApprovalTests.now },
            remember: { _ in XCTFail("Purchased-credit consent cannot be saved"); return true }, completion: { _ in })
        creditRequest.approve(funding: .credits, rememberAccount: true)
        XCTAssertFalse(creditRequest.isResolved)
        creditRequest.approve(funding: .credits)
        XCTAssertTrue(creditRequest.isResolved)
    }

    func testRevocationDuringUsageRefreshPreventsThePreapprovedStart() async throws {
        let (_, parent, control) = try fixture()
        let parentID = parent.id
        let grants = ControlGrantStore.shared
        XCTAssertTrue(grants.setDelegationAccount(sessionID: parent.id, provider: .codex,
            handle: .standard, maximumPermissionMode: .plan))
        let grantID = try XCTUnwrap(grants.delegationGrant(for: parent.id, provider: .codex, handle: .standard)).id
        let account = AgentAccount(provider: .codex, handle: .standard, configPath: "/tmp/delegation-revoked")
        let usage = AccountUsageService(observesActivity: false, fetcher: { _ in
            await MainActor.run {
                XCTAssertTrue(ControlGrantStore.shared.revokeDelegationAccount(sessionID: parentID, grantID: grantID))
            }
            let now = Date()
            return AccountUsage(windows: [.init(id: "5h", label: "Five hours", fraction: 0.2,
                resetsAt: now.addingTimeInterval(3_600), windowDuration: 18_000)],
                planLabel: nil, observedAt: now, source: .api)
        })
        let actions = SupervisionActionRegistry()
        actions.register(.init(spawn: { _, _, _, _ in .failure(.init("Unused")) },
            spawnSubagent: { _, _, _, _ in XCTFail("A revoked account grant launched work"); return .failure(.init("Refused")) },
            resume: { _ in false }, move: { _, _, _ in .failure(.init("Unused")) },
            finish: { _, _ in false }, approveSubagentAccount: { _ in XCTFail("Revocation must not turn into a new prompt") }))
        let service = SupervisionCommandService(projects: .shared, control: control,
            grants: grants, subscriptions: .shared, usage: usage, transcriptUsage: .shared,
            actions: actions, accounts: { _ in [account] },
            refreshPosture: { _, done in done() })
        let args = try JSONDecoder().decode(StartSubagentArguments.self,
            from: Data(#"{"brief":"Review","plan":{"kind":"codex","account":"default"}}"#.utf8))
        let refused = expectation(description: "Revoked before launch")
        service.startSubagent(args, for: parent.id) { result in
            XCTAssertTrue(result.isError)
            refused.fulfill()
        }
        await fulfillment(of: [refused], timeout: 5)
    }

    func testPreapprovedCrossProviderStartUsesExactAccountAndOwnerModeWithoutPrompting() async throws {
        let (project, parent, control) = try fixture()
        let account = AgentAccount(provider: .codex, handle: .standard, configPath: "/tmp/delegation-codex", displayName: "Codex review")
        let now = Date()
        let reading = AccountUsage(windows: [.init(id: "5h", label: "Five hours", fraction: 0.2,
            resetsAt: now.addingTimeInterval(3_600), windowDuration: 18_000)],
            planLabel: nil, observedAt: now, source: .api)
        let usage = AccountUsageService(observesActivity: false, fetcher: { _ in reading })
        usage.acceptAuthoritative(reading, for: account)
        XCTAssertTrue(ControlGrantStore.shared.setDelegationAccount(sessionID: parent.id,
            provider: .codex, handle: .standard, maximumPermissionMode: .auto))
        let actions = SupervisionActionRegistry()
        var launched: [ScheduledSessionPlan] = []
        actions.register(.init(spawn: { _, _, _, _ in .failure(.init("Unused")) },
            spawnSubagent: { plan, _, _, _ in
                launched.append(plan)
                return .success(AgentSession(kind: plan.kind, title: "Review", accountHandle: plan.accountHandle))
            }, resume: { _ in false }, move: { _, _, _ in .failure(.init("Unused")) },
            finish: { _, _ in false }, approveSubagentAccount: { _ in XCTFail("The exact account was already authorized") }))
        let service = SupervisionCommandService(projects: .shared, control: control,
            grants: .shared, subscriptions: .shared, usage: usage, transcriptUsage: .shared,
            actions: actions, accounts: { _ in [account] },
            refreshPosture: { _, done in done() })
        let args = try JSONDecoder().decode(StartSubagentArguments.self,
            from: Data(#"{"brief":"Independent review","plan":{"kind":"codex","account":"default"}}"#.utf8))
        let complete = expectation(description: "Started")
        service.startSubagent(args, for: parent.id) { result in
            XCTAssertFalse(result.isError, "\(result)")
            complete.fulfill()
        }
        await fulfillment(of: [complete], timeout: 5)
        XCTAssertEqual(launched.count, 1)
        XCTAssertEqual(launched.first?.permissionMode, .auto)
        XCTAssertEqual(launched.first?.projectID, project.id)
        XCTAssertEqual(launched.first?.accountHandle, .standard)
    }

    func testAccountRowsAreBoundedBeforeCreatingViews() async throws {
        let (_, parent, _) = try fixture()
        let accounts = (0..<1_000).map { AgentAccount(provider: .codex,
            handle: AccountHandle(storedName: "review-\($0)"), configPath: "/tmp/review-\($0)", displayName: "Review \($0)") }
        let pane = SessionPermissionsViewController(sessionID: parent.id, discover: { kind in kind == .codex ? accounts : [] })
        _ = pane.view
        await pane.prepareAccounts()
        XCTAssertEqual(descendants(pane.view).compactMap { $0 as? SettingsFeatureView }.count,
                       SessionPermissionsViewController.pageSize + 2)
        XCTAssertLessThan(descendants(pane.view).count, 1_000)
    }

    private func descendants(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(descendants) }
}
