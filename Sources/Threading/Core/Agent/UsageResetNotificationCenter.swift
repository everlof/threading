import Foundation

/// Account alerts have their own settings, independent of session attention and custom limits.
/// Uses the existing paced usage service, including a fifteen-minute idle refresh while enabled.
/// It never refreshes credentials or spends a reset.
@MainActor
final class UsageResetNotificationCenter {
    static let shared = UsageResetNotificationCenter()

    private let observations = AppEventObservations()
    private let worker = UsageResetNotificationWorker()
    private var accounts: [AgentAccount] = []
    private var accountIDs: Set<AccountID> = []
    private var changedIDs: Set<AccountID> = []
    private var needsDiscovery = true
    private var needsSync = false
    private var drain: Task<Void, Never>?
    private var wakeup: Task<Void, Never>?
    private var refreshTimer: Task<Void, Never>?
    private(set) var isStarted = false

    func start() {
        guard NSClassFromString("XCTestCase") == nil, !isStarted else { return }
        isStarted = true
        observations.observe(AccountUsageDidChange.self) { [weak self] event in
            guard let self else { return }
            // Discovery/settings changes populate this set; disabled and other-provider events
            // must not turn a status-line stream into repeated account discovery.
            guard self.accountIDs.contains(event.accountID) else { return }
            if self.changedIDs.count < UsageResetNotificationDefaults.maximumAccounts {
                self.changedIDs.insert(event.accountID)
            }
            self.scheduleReconciliation()
        }
        observations.observe(AccountPreferencesDidChange.self) { [weak self] _ in
            self?.needsDiscovery = true
            self?.scheduleReconciliation()
        }
        observations.observe(AppSettingsDidChange.self) { [weak self] change in
            guard change.affects(
                AppSettingIdentity.notifiesOnBankedReset.rawValue,
                AppSettingIdentity.notifiesOnUsageWindowReset.rawValue,
                AppSettingIdentity.usageResetNotificationMinimumPercent.rawValue
            ) else { return }
            self?.scheduleReconciliation()
        }
        scheduleReconciliation()
    }

    private func scheduleReconciliation() {
        needsSync = true
        guard drain == nil else { return }
        drain = Task { [weak self] in
            guard let self else { return }
            // Coalesce turn/status-line bursts before discovery, codec or OS queue work.
            while self.needsSync {
                try? await Task.sleep(for: .milliseconds(200))
                self.needsSync = false
                if self.needsDiscovery {
                    self.needsDiscovery = false
                    let claude = await AgentAccountDiscovery.allAccountsAfterDiscovery(for: .claude)
                    let codex = await AgentAccountDiscovery.allAccountsAfterDiscovery(for: .codex)
                    self.accounts = Array((claude + codex).filter(\.isEnabled)
                        .prefix(UsageResetNotificationDefaults.maximumAccounts))
                    self.accountIDs = Set(self.accounts.map(\.id))
                    self.changedIDs.formUnion(self.accounts.map(\.id))
                    self.refreshAccounts()
                }
                let changed = self.changedIDs
                self.changedIDs.removeAll()
                let snapshots = self.accounts.compactMap { account -> UsageResetNotificationSnapshot? in
                    guard changed.contains(account.id),
                          case .current(let usage) = AccountUsageService.shared.reading(for: account.id)
                    else { return nil }
                    return UsageResetNotificationSnapshot(
                        accountID: account.id.rawValue,
                        accountName: account.presentation(in: .notifications).visibleName,
                        providerName: account.provider.displayName, usage: usage
                    )
                }
                let next = await self.worker.process(
                    snapshots: snapshots, accountIDs: Set(self.accounts.map { $0.id.rawValue }),
                    settings: UsageResetNotificationSettings(
                        banked: AppSettings.shared.notifiesOnBankedReset,
                        windows: AppSettings.shared.notifiesOnUsageWindowReset,
                        minimumPercent: AppSettings.shared.usageResetNotificationMinimumPercent
                    )
                )
                self.armWakeup(at: next)
                self.updateRefreshSchedule()
            }
            self.drain = nil
        }
    }

    private func armWakeup(at date: Date?) {
        wakeup?.cancel()
        guard let date else { wakeup = nil; return }
        wakeup = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(max(1, date.timeIntervalSinceNow + 1)))
                self?.scheduleReconciliation()
            } catch { /* Rescheduled by a fresher reading or a settings change. */ }
        }
    }

    private var notificationsEnabled: Bool {
        AppSettings.shared.notifiesOnBankedReset || AppSettings.shared.notifiesOnUsageWindowReset
    }

    private func refreshAccounts() {
        guard notificationsEnabled else { return }
        for account in accounts { AccountUsageService.shared.refresh(account) }
    }

    private func updateRefreshSchedule() {
        guard notificationsEnabled else {
            refreshTimer?.cancel()
            refreshTimer = nil
            return
        }
        guard refreshTimer == nil else { return }
        refreshAccounts()
        refreshTimer = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(UsageResetNotificationDefaults.refreshInterval))
                } catch { return }
                guard let self else { return }
                self.needsDiscovery = true
                self.scheduleReconciliation()
            }
        }
    }
}
