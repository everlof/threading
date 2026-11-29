import XCTest
@testable import Threading

/// An automation run starts on its approved login unless the project's Default Accounts offer a
/// substitute for a login proven out of usage — the composer's rule, applied at the run's start.
@MainActor
final class TriggerLaunchLoginTests: XCTestCase {

    private static func account(_ provider: AgentKind, _ handle: AccountHandle) -> AgentAccount {
        AgentAccount(
            provider: provider,
            handle: handle,
            configPath: "/nonexistent/\(handle.name)",
            displayName: handle.name,
            presentationNameIsResolved: true
        )
    }

    private let spent = account(.claude, .named("claude-spent"))
    private let spare = account(.claude, .named("claude-spare"))

    private func revision(
        kind: AgentKind = .claude,
        account: String? = "claude-spent",
        model: String? = "claude-opus-5-5",
        effort: String? = "high"
    ) -> TriggerRevision {
        TriggerRevision(id: TriggerRevisionID(), triggerID: TriggerID(), sequence: 1,
            sourceInstallationID: TriggerSourceInstallationID(), eventKind: "probe.event", conditions: [],
            projectID: ProjectID(), instructions: "Triage", agentKind: kind, accountHandleName: account,
            model: model, reasoningEffort: effort, executionMode: .taskLocalEdits,
            checkoutPolicy: .managedWorktree, limits: .conservative, quietHours: nil,
            notifications: .standard, allowSourceResources: false, proposedBySessionID: nil,
            createdAt: Date())
    }

    /// Sources over two fixed logins, where `moves` decides whether the project offers the spare.
    private func sources(
        moves: Bool,
        asked: (@MainActor (ProjectID, AccountID, String?) -> Void)? = nil
    ) -> TriggerLaunchLogin.Sources {
        let known = [spent, spare]
        let spare = spare
        return TriggerLaunchLogin.Sources(
            substitution: { projectID, current, model in
                asked?(projectID, current, model)
                guard moves else { return nil }
                return ProjectDefaultAccounts.Substitution(
                    from: current,
                    to: spare.id,
                    fromState: .spent(until: Date(timeIntervalSince1970: 1_796_302_800), cause: .provider),
                    toState: .usable
                )
            },
            account: { accountID in known.first { $0.id == accountID } }
        )
    }

    func testARunWhoseLoginHasRoomStartsAsApproved() {
        let revision = revision()
        var asked: (ProjectID, AccountID, String?)?
        let choice = TriggerLaunchLogin.choice(
            for: revision,
            sources: sources(moves: false) { asked = ($0, $1, $2) }
        )

        XCTAssertEqual(choice, .init(
            accountHandle: .named("claude-spent"),
            model: "claude-opus-5-5",
            reasoningEffort: "high",
            substitution: nil
        ))
        // The project is asked about the approved login, metered against the revision's model.
        XCTAssertEqual(asked?.0, revision.projectID)
        XCTAssertEqual(asked?.1, spent.id)
        XCTAssertEqual(asked?.2, "claude-opus-5-5")
    }

    func testASpentLoginMovesToTheSubstituteTheProjectOffers() {
        let choice = TriggerLaunchLogin.choice(for: revision(), sources: sources(moves: true))

        XCTAssertEqual(choice.accountHandle, .named("claude-spare"))
        XCTAssertEqual(choice.substitution?.from, spent.id)
        XCTAssertEqual(choice.substitution?.to, spare.id)
        XCTAssertEqual(choice.substitution?.fromResetsAt, Date(timeIntervalSince1970: 1_796_302_800))
        // The run's choices travel the composer's way, kept where the substitute can honour them.
        let carried = ProjectDefaultAccounts.carriedRunChoice(
            model: "claude-opus-5-5", reasoningEffort: "high", fastMode: nil, to: spare
        )
        XCTAssertEqual(choice.model, carried.model)
        XCTAssertEqual(choice.reasoningEffort, carried.reasoningEffort)
    }

    func testASubstituteThisMacCannotFindKeepsTheApprovedLogin() {
        let gone = TriggerLaunchLogin.Sources(
            substitution: { _, current, _ in
                ProjectDefaultAccounts.Substitution(
                    from: current,
                    to: AccountID(provider: .claude, handle: .named("claude-removed")),
                    fromState: .spent(until: nil, cause: .provider)
                )
            },
            account: { _ in nil }
        )

        let choice = TriggerLaunchLogin.choice(for: revision(), sources: gone)

        XCTAssertEqual(choice.accountHandle, .named("claude-spent"))
        XCTAssertNil(choice.substitution)
    }

    func testARuntimeWithoutLoginsIsNeverAsked() {
        XCTAssertFalse(AgentKind.grok.supportsAccounts)
        var asked = false
        let choice = TriggerLaunchLogin.choice(
            for: revision(kind: .grok, account: nil, model: nil, effort: nil),
            sources: sources(moves: true) { _, _, _ in asked = true }
        )

        XCTAssertFalse(asked)
        XCTAssertNil(choice.substitution)
        XCTAssertEqual(choice.accountHandle, AccountHandle(storedName: nil))
    }
}
