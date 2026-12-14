import XCTest
import os
@testable import Threading

/// A start on a login nobody has used for hours was refused although the login worked: its token
/// had expired, or its Keychain item did not list Threading, so the only reading left was a
/// snapshot the CLI wrote hours before, and a start acts only on one two minutes old. These pin
/// the repair: a decision asks the login's own CLI to renew it and reads again, once, paced, and
/// never for a figure that was already fresh.
@MainActor
final class AccountUsageRenewalTests: HostedStoreTestCase {

    private let maximumAge = SubagentAccountApproval.maximumReadingAge
    private let idle: TimeInterval = 9 * 3_600

    // MARK: - Decision Refresh

    func testAFreshReadingIsActedOnWithoutAskingTheLogin() async {
        let account = claudeAccount("fresh")
        let renewals = OSAllocatedUnfairLock(initialState: 0)
        let service = AccountUsageService(
            observesActivity: false,
            renewer: { _ in renewals.withLock { $0 += 1 }; return true },
            fetcher: { _ in Self.usage(observedAt: Date()) }
        )

        await decide(service, account)

        XCTAssertEqual(renewals.withLock { $0 }, 0, "a reading Threading could fetch itself needs no CLI")
    }

    func testAnIdleLoginIsRenewedThroughItsOwnCLIAndReadAgain() async throws {
        let account = claudeAccount("idle")
        let renewed = OSAllocatedUnfairLock(initialState: false)
        let fetches = OSAllocatedUnfairLock(initialState: 0)
        let idle = self.idle
        let service = AccountUsageService(
            observesActivity: false,
            renewer: { _ in renewed.withLock { $0 = true }; return true },
            fetcher: { _ in
                fetches.withLock { $0 += 1 }
                return Self.usage(observedAt: renewed.withLock { $0 } ? Date() : Date() - idle)
            }
        )

        await decide(service, account)

        XCTAssertTrue(renewed.withLock { $0 })
        XCTAssertEqual(fetches.withLock { $0 }, 2, "the reading is fetched again after the CLI renewed it")
        let usage = try XCTUnwrap(service.usage(for: account))
        XCTAssertLessThan(Date().timeIntervalSince(usage.observedAt), maximumAge)
    }

    func testDecisionsAboutOneLoginWaitForOneRenewal() async throws {
        let account = claudeAccount("shared")
        let renewals = OSAllocatedUnfairLock(initialState: 0)
        let renewed = OSAllocatedUnfairLock(initialState: false)
        let idle = self.idle
        let service = AccountUsageService(
            observesActivity: false,
            renewer: { _ in
                renewals.withLock { $0 += 1 }
                try? await Task.sleep(for: .milliseconds(50))
                renewed.withLock { $0 = true }
                return true
            },
            fetcher: { _ in Self.usage(observedAt: renewed.withLock { $0 } ? Date() : Date() - idle) }
        )

        let maximumAge = self.maximumAge
        async let first: Void = Self.decide(service, account, maximumAge: maximumAge)
        async let second: Void = Self.decide(service, account, maximumAge: maximumAge)
        _ = await (first, second)

        XCTAssertEqual(renewals.withLock { $0 }, 1)
        let usage = try XCTUnwrap(service.usage(for: account))
        XCTAssertLessThan(Date().timeIntervalSince(usage.observedAt), maximumAge,
                          "the second decision settled before the renewal it joined")
    }

    func testAFailedRenewalLeavesTheOldReadingAndIsNotRepeatedAtOnce() async throws {
        let account = claudeAccount("failing")
        let renewals = OSAllocatedUnfairLock(initialState: 0)
        let idle = self.idle
        let service = AccountUsageService(
            observesActivity: false,
            renewer: { _ in renewals.withLock { $0 += 1 }; return false },
            fetcher: { _ in Self.usage(observedAt: Date() - idle) }
        )

        await decide(service, account)
        await decide(service, account)

        XCTAssertEqual(renewals.withLock { $0 }, 1, "a refused start retried at once must not start another CLI")
        let usage = try XCTUnwrap(service.usage(for: account))
        XCTAssertGreaterThan(Date().timeIntervalSince(usage.observedAt), maximumAge)
    }

    func testTheServersPauseHoldsTheRenewal() async {
        let account = claudeAccount("paused")
        let renewals = OSAllocatedUnfairLock(initialState: 0)
        let service = AccountUsageService(
            observesActivity: false,
            renewer: { _ in renewals.withLock { $0 += 1 }; return true },
            fetcher: { _ in throw UsageFetchError.rateLimited(retryAfter: 600) }
        )

        await decide(service, account)

        XCTAssertEqual(renewals.withLock { $0 }, 0, "the CLI asks the endpoint that asked for the pause")
    }

    func testARuntimeThatCannotRenewIsNeverAsked() async throws {
        let kind = try XCTUnwrap(AgentKind.allCases.first {
            $0.supportsAccounts && !$0.supports(.usageQueryRenewsLogin)
        })
        let account = AgentAccount(provider: kind, handle: AccountHandle(storedName: "renewal-other"),
                                   configPath: "/fixtures/renewal-other", displayName: "Other")
        let renewals = OSAllocatedUnfairLock(initialState: 0)
        let idle = self.idle
        let service = AccountUsageService(
            observesActivity: false,
            renewer: { _ in renewals.withLock { $0 += 1 }; return true },
            fetcher: { _ in Self.usage(observedAt: Date() - idle) }
        )

        await decide(service, account)

        XCTAssertEqual(renewals.withLock { $0 }, 0)
    }

    /// Account cardinality comes from the filesystem, and a company's `best` refreshes every login
    /// it may choose, so the CLI processes queue behind a bound rather than fanning out.
    func testRenewalsRunAtMostTheBoundAtOnce() async {
        let accounts = (1...5).map { claudeAccount("queued-\($0)") }
        let running = OSAllocatedUnfairLock(initialState: (now: 0, peak: 0, total: 0))
        let idle = self.idle
        let service = AccountUsageService(
            observesActivity: false,
            renewer: { _ in
                running.withLock { $0.now += 1; $0.peak = max($0.peak, $0.now); $0.total += 1 }
                try? await Task.sleep(for: .milliseconds(100))
                running.withLock { $0.now -= 1 }
                return false
            },
            fetcher: { _ in Self.usage(observedAt: Date() - idle) }
        )

        let maximumAge = self.maximumAge
        await withTaskGroup(of: Void.self) { group in
            for account in accounts {
                group.addTask { await Self.decide(service, account, maximumAge: maximumAge) }
            }
        }

        let counts = running.withLock { $0 }
        XCTAssertEqual(counts.total, accounts.count)
        XCTAssertLessThanOrEqual(counts.peak, AccountUsageRenewalDefaults.maximumConcurrent)
    }

    // MARK: - The Command

    /// `AccountUsageService` gates on the capability, never on a runtime's name, so granting it to
    /// a runtime with no branch in `usageRenewalCommand` would renew nothing and refuse anyway.
    func testARenewalCommandExistsExactlyWhereTheRuntimeClaimsIt() {
        for kind in AgentKind.allCases {
            let account = AgentAccount(provider: kind, handle: .standard, configPath: "/tmp/\(kind.rawValue)")
            let command = AgentLauncher.usageRenewalCommand(kind: kind, account: account)

            XCTAssertEqual(command != nil, kind.supports(.usageQueryRenewsLogin), "\(kind)")
        }
    }

    /// The renewal is the named login's, asks for no model turn, and leaves no conversation behind
    /// in that login's store to be listed or imported.
    func testARenewalIsRoutedToItsLoginAsksNoModelAndKeepsNoSession() throws {
        let kind = try XCTUnwrap(AgentKind.allCases.first { $0.supports(.usageQueryRenewsLogin) })
        let accountKey = try XCTUnwrap(kind.accountEnvironmentKey)
        let account = AgentAccount(provider: kind, handle: AccountHandle(storedName: "spare"),
                                   configPath: "/Users/somebody/.claude-spare")

        let source = try XCTUnwrap(AgentLauncher.usageRenewalCommand(kind: kind, account: account)).source

        XCTAssertTrue(source.contains("\(accountKey)=/Users/somebody/.claude-spare"), source)
        XCTAssertTrue(source.contains(AgentDefaults.claudeUsageCommand), source)
        XCTAssertTrue(source.contains(AgentDefaults.claudeNoSessionPersistenceFlag), source)
        XCTAssertFalse(source.contains(AgentDefaults.claudeModelFlag), "a renewal names no model: \(source)")
        XCTAssertFalse(source.contains("--mcp-config"), "a renewal loads no MCP servers: \(source)")
        XCTAssertNil(AgentLauncher.usageRenewalCommand(
            kind: kind,
            account: AgentAccount(provider: try XCTUnwrap(AgentKind.allCases.first { $0 != kind }),
                                  handle: .standard, configPath: "/tmp/other")
        ), "an account from another runtime is refused rather than routed with the wrong key")
    }

    // MARK: - Starting a Subagent

    /// The reported case: a login the owner preapproved, idle for hours, and a start that used to
    /// be refused as "no longer available" now renews the login and starts on it, without a card.
    func testAPreapprovedStartOnAnIdleLoginRenewsItAndStarts() async throws {
        let spare = claudeAccount("spare")
        let renewed = OSAllocatedUnfairLock(initialState: false)
        let idle = self.idle
        let usage = AccountUsageService(
            observesActivity: false,
            renewer: { _ in renewed.withLock { $0 = true }; return true },
            fetcher: { _ in Self.usage(observedAt: renewed.withLock { $0 } ? Date() : Date() - idle) }
        )
        let (service, parent, launched) = try startFixture(spare, usage: usage)

        let result = await start(service, parent: parent, on: spare)

        XCTAssertFalse(result.isError, "\(result)")
        XCTAssertTrue(renewed.withLock { $0 })
        XCTAssertEqual(launched().map(\.accountHandle), [spare.handle])
    }

    /// When the CLI cannot renew the login either, the refusal says so, rather than pointing the
    /// owner at a permission that was never lost.
    func testAStartTheCLICouldNotRenewSaysWhyAndBlamesNoPermission() async throws {
        let spare = claudeAccount("unrenewable")
        let idle = self.idle
        let usage = AccountUsageService(
            observesActivity: false,
            renewer: { _ in false },
            fetcher: { _ in Self.usage(observedAt: Date() - idle) }
        )
        let (service, parent, launched) = try startFixture(spare, usage: usage)

        let result = await start(service, parent: parent, on: spare)

        XCTAssertTrue(result.isError)
        let words = "\(result)"
        XCTAssertTrue(words.contains("could not get a usage reading"), words)
        XCTAssertTrue(words.contains("No subagent was started"), words)
        XCTAssertFalse(words.contains("permission"), words)
        XCTAssertTrue(launched().isEmpty)
    }

    // MARK: - Fixtures

    private func decide(_ service: AccountUsageService, _ account: AgentAccount) async {
        await Self.decide(service, account, maximumAge: maximumAge)
    }

    private static func decide(
        _ service: AccountUsageService,
        _ account: AgentAccount,
        maximumAge: TimeInterval
    ) async {
        await withCheckedContinuation { continuation in
            service.refreshForDecision(account, maximumAge: maximumAge) { continuation.resume() }
        }
    }

    private func claudeAccount(_ name: String) -> AgentAccount {
        AgentAccount(provider: .claude, handle: AccountHandle(storedName: "renewal-\(name)"),
                     configPath: "/fixtures/renewal-\(name)", displayName: name)
    }

    /// One window with room to spare. It carries its own stamp, which keeps it out of the
    /// developer's real usage history (`UsageHistoryStore.record` files only unstamped windows).
    nonisolated private static func usage(observedAt: Date) -> AccountUsage {
        AccountUsage(
            windows: [.init(id: "7d", label: "Seven days", fraction: 0.1,
                            resetsAt: Date().addingTimeInterval(86_400), windowDuration: 604_800,
                            observedAt: observedAt)],
            planLabel: nil,
            observedAt: observedAt,
            source: .api
        )
    }

    private func startFixture(
        _ account: AgentAccount,
        usage: AccountUsageService
    ) throws -> (SupervisionCommandService, AgentSession, () -> [ScheduledSessionPlan]) {
        let projects = ProjectStore.shared
        let project = try XCTUnwrap(projects.addProject(folderURL: URL(fileURLWithPath: NSTemporaryDirectory())))
        let parent = try XCTUnwrap(projects.addSession(to: project.id, kind: .claude,
                                                       usesNativeUI: true, title: "ORCHESTRATOR"))
        let control = WorkspaceControlPlane(dependencies: .init(
            session: { projects.session(withID: $0) }, projectForSession: { projects.project(forSessionID: $0) },
            activity: { _ in .working }, surface: { _ in .chat },
            deliver: { _, _, done in done(.sentNow) }, steer: { _, _ in .steered },
            armWatch: { _, _, timeout in .armed(awaiting: .turnSettled, expiresAfter: timeout) },
            grants: { ControlGrantStore.shared.storedGrants(for: $0) }))
        XCTAssertTrue(ControlGrantStore.shared.setDelegationAccount(sessionID: parent.id,
            provider: account.provider, handle: account.handle, maximumPermissionMode: .auto))

        var launched: [ScheduledSessionPlan] = []
        let actions = SupervisionActionRegistry()
        actions.register(.init(spawn: { _, _, _, _ in .failure(.init("Unused")) },
            spawnSubagent: { plan, _, _, _ in
                launched.append(plan)
                return .success(AgentSession(kind: plan.kind, title: "Builder", accountHandle: plan.accountHandle))
            }, resume: { _ in false }, move: { _, _, _ in .failure(.init("Unused")) },
            finish: { _, _ in false },
            approveSubagentAccount: { _ in XCTFail("The owner already preapproved this login") }))
        let service = SupervisionCommandService(projects: .shared, control: control,
            grants: .shared, subscriptions: .shared, usage: usage, transcriptUsage: .shared,
            actions: actions, accounts: { _ in [account] }, companies: { [] },
            refreshPosture: { _, done in done() })
        return (service, parent, { launched })
    }

    private func start(
        _ service: SupervisionCommandService,
        parent: AgentSession,
        on account: AgentAccount
    ) async -> MCPToolResult {
        let json = #"{"brief":"Build version 7","plan":{"kind":"claude","account":"\#(account.id.rawValue)"}}"#
        guard let arguments = try? JSONDecoder().decode(StartSubagentArguments.self, from: Data(json.utf8)) else {
            XCTFail("The arguments did not decode")
            return .failure("")
        }
        return await withCheckedContinuation { continuation in
            service.startSubagent(arguments, for: parent.id) { continuation.resume(returning: $0) }
        }
    }
}
