import Foundation

// MARK: - Trigger Launch Login

/// The login an automation run starts on.
///
/// The one its revision names, unless that login is proven out of usage and the run's project
/// lists another of the same runtime with room in its Default Accounts. That is the rule a send
/// from the composer follows (`ProjectDefaultAccounts.substitution`), applied where a run starts
/// instead of a person: only positive evidence moves a run, so a login with no reading starts as
/// configured, and a project with no list keeps every run on the login its approval named.
///
/// With companies on, a project with no list of its own reads its company's logins instead
/// (`ProjectDefaultAccounts.list`, `companies.md` D4), so a spent run moves to another of the
/// company's logins of the same runtime. The runtime itself is never the company's to change: an
/// automation names its agent in every revision, so the company's *Start new work on another
/// agent* (D12) does not apply to a run.
///
/// Before this, a run whose login was spent was refused within a second, settled as needing
/// attention and left an empty chat behind — 72 of one hourly triage automation's runs between
/// 2026-11-15 and 2026-11-29, while the escape strip named a login with three quarters of its
/// week left.
///
/// The move does not widen what the run may do: its permissions are registered against the
/// session (`UnattendedRunPermissions`), not the login, and the substitute is one the project
/// already lists for its own chats.
@MainActor
enum TriggerLaunchLogin {

    // MARK: - Types

    struct Choice: Equatable {
        let accountHandle: AccountHandle
        let model: String?
        let reasoningEffort: String?
        /// The move, when the run left its configured login; nil for a run that starts as approved.
        let substitution: ProjectDefaultAccounts.Substitution?
    }

    /// What a choice reads, injected so it can be decided without real logins or readings.
    struct Sources {
        var substitution: @MainActor (
            _ projectID: ProjectID,
            _ current: AccountID,
            _ model: String?
        ) -> ProjectDefaultAccounts.Substitution?
        /// The login an ID names as a launch would use it, switched off or not.
        var account: @MainActor (AccountID) -> AgentAccount?

        static var live: Sources {
            Sources(
                substitution: { projectID, current, model in
                    ProjectDefaultAccounts.substitution(projectID: projectID, current: current, model: model)
                },
                account: { AgentAccountDiscovery.account(for: $0.provider, handle: $0.handle) }
            )
        }
    }

    // MARK: - Public Methods

    /// Reads fresh usage for the configured login and the project's list, then chooses.
    ///
    /// Awaited rather than warmed, unlike the composer's send: nobody is watching to notice a
    /// decision made on an hour-old reading, and a run has no person to press the escape after.
    static func choose(
        for revision: TriggerRevision,
        in store: ProjectStore = .shared
    ) async -> Choice {
        await refreshReadings(for: revision, in: store)
        return choice(for: revision)
    }

    /// The choice on the readings already cached.
    static func choice(for revision: TriggerRevision, sources: Sources = .live) -> Choice {
        let handle = AccountHandle(storedName: revision.accountHandleName)
        let asApproved = Choice(
            accountHandle: handle,
            model: revision.model,
            reasoningEffort: revision.reasoningEffort,
            substitution: nil
        )
        guard revision.agentKind.supportsAccounts else { return asApproved }

        let current = AccountID(provider: revision.agentKind, handle: handle)
        // Metered against the model the run would start on, as a send is: a login spent only for
        // one model still has room for the others.
        let model = revision.model ?? ProjectDefaultAccounts.defaultModel(for: sources.account(current))
        guard let found = sources.substitution(revision.projectID, current, model),
              let replacement = sources.account(found.to) else { return asApproved }

        let carried = ProjectDefaultAccounts.carriedRunChoice(
            model: revision.model,
            reasoningEffort: revision.reasoningEffort,
            fastMode: nil,
            to: replacement
        )
        return Choice(
            accountHandle: replacement.handle,
            model: carried.model,
            reasoningEffort: carried.reasoningEffort,
            substitution: found
        )
    }

    // MARK: - Private Methods

    /// Forced readings of every enabled login the choice may weigh, returning once each has
    /// settled. `AccountUsageService` paces and times out its own requests, so a login that cannot
    /// be read costs at most one request timeout and then decides on the reading it has.
    private static func refreshReadings(for revision: TriggerRevision, in store: ProjectStore) async {
        guard revision.agentKind.supportsAccounts else { return }
        let configured = AccountID(
            provider: revision.agentKind,
            handle: AccountHandle(storedName: revision.accountHandleName)
        )
        // The project's own list, or its company standing in for one: whatever `substitution` reads.
        let listed = ProjectDefaultAccounts.list(forProjectID: revision.projectID, in: store)?.accounts ?? []
        // Without a list of this runtime's logins there is nothing to move to, so nothing to read.
        let sameRuntime = ProjectAccountOrder.entries(listed, for: revision.agentKind)
        guard !sameRuntime.isEmpty else { return }

        var accounts: [AgentAccount] = []
        for accountID in [configured] + sameRuntime where !accounts.contains(where: { $0.id == accountID }) {
            guard let account = AgentAccountDiscovery.account(for: accountID.provider, handle: accountID.handle),
                  account.isEnabled else { continue }
            accounts.append(account)
        }
        guard !accounts.isEmpty else { return }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var remaining = accounts.count
            for account in accounts {
                AccountUsageService.shared.refresh(account, force: true) {
                    remaining -= 1
                    if remaining == 0 { continuation.resume() }
                }
            }
        }
    }
}
