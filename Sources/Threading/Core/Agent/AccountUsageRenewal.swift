import Foundation

/// Asks a login's own CLI for its usage, so a decision that may not act on an old figure can have
/// a fresh one for a login Threading cannot read live itself.
///
/// Threading reads the short-lived token a CLI keeps and never refreshes it (`AccountUsageService`):
/// the CLI owns the login. So a login nobody has used for hours holds an expired token, and one
/// whose Keychain item does not list Threading holds none Threading may read. Either way the
/// newest reading is whatever the CLI last wrote to disk, hours old, and a start that needs a
/// reading two minutes old is refused on a login that would have worked. Running the CLI's own
/// usage command renews the token the CLI's own way and rewrites the snapshot Threading falls
/// back on (`ClaudeUsageProfileCache`), so the next read is current either way.
///
/// Only a decision asks for this (`AccountUsageService.refreshForDecision`): a pill or a fleet
/// draws whatever is cached, and a CLI process per idle login on every redraw would be the
/// polling the usage endpoint's 429s exist to stop.
enum AccountUsageRenewal {

    /// Runs the renewal and reports whether the CLI finished it. Waits on a child process, so
    /// it is only ever called from a detached task.
    static func run(_ account: AgentAccount) async -> Bool {
        // A test host must never start the developer's own CLI on one of their logins.
        guard NSClassFromString("XCTestCase") == nil,
              let plan = await AgentLauncher.usageRenewalPlan(kind: account.provider, account: account)
        else { return false }

        let result: BoundedChildResult
        do {
            result = try BoundedChildProcess.run(
                executable: plan.executable,
                arguments: plan.arguments,
                environment: plan.launchEnvironment(),
                timeout: AccountUsageRenewalDefaults.timeout,
                maximumOutputBytes: AccountUsageRenewalDefaults.maximumOutputBytes
            )
        } catch {
            ThreadingLogger.agent.error(
                "Usage renewal could not start for \(account.id, privacy: .private(mask: .hash)): \(error.localizedDescription, privacy: .private(mask: .hash))"
            )
            return false
        }

        switch result.termination {
        case .exited(0):
            return true
        case .exited(let status):
            ThreadingLogger.agent.error(
                "Usage renewal exited with status \(status, privacy: .public) for \(account.id, privacy: .private(mask: .hash))"
            )
            return false
        case .timedOut:
            ThreadingLogger.agent.error(
                "Usage renewal timed out for \(account.id, privacy: .private(mask: .hash))"
            )
            return false
        }
    }
}

// MARK: - Account Usage Renewal Defaults

enum AccountUsageRenewalDefaults {
    /// The measured run took 5 s. A start waits on this, so a CLI that hangs must not hold it
    /// for longer than a person would wait on a button.
    static let timeout: TimeInterval = 60

    /// The output is never read; only enough is kept for the runner to drain the pipe.
    static let maximumOutputBytes = 4 * 1024

    /// Floor between renewals of one login, so a loop of refused starts cannot become a loop of
    /// CLI processes. Shorter than `SubagentAccountApproval.maximumReadingAge`, so a renewal is
    /// always allowed by the time a reading it produced has aged past a decision's bound.
    static let minimumSpacing: TimeInterval = 60

    /// Renewals running at once. Each is a CLI process, and account cardinality comes from the
    /// filesystem, so a company's `best` over every stale login must queue rather than fan out.
    static let maximumConcurrent = 2
}
