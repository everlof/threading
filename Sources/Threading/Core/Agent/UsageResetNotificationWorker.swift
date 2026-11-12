import Foundation
@preconcurrency import UserNotifications

protocol UsageResetNotificationTransport: Sendable {
    func pendingIDs() async -> Set<String>
    func deliveredIDs() async -> Set<String>
    func removePending(_ ids: [String]) async
    func removeDelivered(_ ids: [String]) async
    func authorize() async -> Bool
    func add(_ plan: UsageResetNotificationPlan) async throws
}

/// One serial drain calls this actor. Defaults codecs and notification APIs stay off main.
actor UsageResetNotificationWorker {
    private let transport: any UsageResetNotificationTransport
    private let suiteName: String?
    private var persistence: RecoverableDefaultsStore<UsageResetNotificationLedger>?
    private var ledger = UsageResetNotificationLedger()

    init(
        transport: any UsageResetNotificationTransport = NativeUsageResetNotificationTransport(),
        suiteName: String? = nil
    ) {
        self.transport = transport
        self.suiteName = suiteName
    }

    /// Returns the next reset so the host can refill the bounded OS queue as windows expire.
    func process(
        snapshots: [UsageResetNotificationSnapshot],
        accountIDs: Set<String>,
        settings: UsageResetNotificationSettings,
        now: Date = Date()
    ) async -> Date? {
        loadIfNeeded()
        ledger.retainAccounts(accountIDs)
        let arrivals = snapshots.prefix(UsageResetNotificationDefaults.maximumAccounts).compactMap { snapshot in
            guard accountIDs.contains(snapshot.accountID) else { return nil as UsageResetNotificationPlan? }
            return ledger.observe(snapshot, settings: settings, now: now)
        }
        // Save before delivery: a refresh/relaunch must never replay an already observed grant.
        persistence?.save(ledger)
        let scheduled = ledger.scheduled(settings: settings, now: now)
        let pending = await transport.pendingIDs()
        let delivered = await transport.deliveredIDs()
        let desired = Set(scheduled.map(\.id))
        let stale = pending.filter {
            ($0.hasPrefix(UsageResetNotificationDefaults.windowPrefix) && !desired.contains($0))
                || (!settings.banked && $0.hasPrefix(UsageResetNotificationDefaults.bankedPrefix))
        }
        await transport.removePending(Array(stale))
        let disabledDelivered = delivered.filter {
            (!settings.windows && $0.hasPrefix(UsageResetNotificationDefaults.windowPrefix))
                || (!settings.banked && $0.hasPrefix(UsageResetNotificationDefaults.bankedPrefix))
        }
        await transport.removeDelivered(Array(disabledDelivered))
        let additions = (scheduled + arrivals).filter {
            !pending.contains($0.id) && !delivered.contains($0.id)
        }
        if !additions.isEmpty, await transport.authorize() {
            for plan in additions {
                do {
                    try await transport.add(plan)
                } catch {
                    ThreadingLogger.agent.warning(
                        "Could not schedule a usage reset notification: \(error.localizedDescription, privacy: .private(mask: .hash))"
                    )
                }
            }
        }
        return scheduled.first?.fireAt
    }

    private func loadIfNeeded() {
        guard persistence == nil else { return }
        let defaults = suiteName.flatMap(UserDefaults.init(suiteName:)) ?? PreferenceStore.shared
        let store = RecoverableDefaultsStore<UsageResetNotificationLedger>(
            defaults: defaults, key: UsageResetNotificationDefaults.ledgerKey,
            criticality: .rebuildableCache, sizePolicy: .compactMetadata
        )
        ledger = store.load(defaultValue: UsageResetNotificationLedger()) { try $0.validate() }.value
        persistence = store
    }
}

actor NativeUsageResetNotificationTransport: UsageResetNotificationTransport {
    func pendingIDs() async -> Set<String> {
        await Set(UNUserNotificationCenter.current().pendingNotificationRequests().map(\.identifier))
    }

    func deliveredIDs() async -> Set<String> {
        await Set(UNUserNotificationCenter.current().deliveredNotifications().map(\.request.identifier))
    }

    func removePending(_ ids: [String]) async {
        guard !ids.isEmpty else { return }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
    }

    func removeDelivered(_ ids: [String]) async {
        guard !ids.isEmpty else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
    }

    func authorize() async -> Bool {
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: return (try? await center.requestAuthorization(options: [.alert])) ?? false
        case .denied: return false
        default: return true
        }
    }

    func add(_ plan: UsageResetNotificationPlan) async throws {
        // Permission can sit open while the user changes Settings. Recheck the owning choice
        // immediately before handing a request to macOS, after that asynchronous boundary.
        let choice = plan.fireAt == nil
            ? AppSettingDefinitions.notifiesOnBankedReset : AppSettingDefinitions.notifiesOnUsageWindowReset
        guard choice.read(from: PreferenceStore.shared) != false else { return }
        guard let request = Self.request(for: plan, now: Date()) else { return }
        try await UNUserNotificationCenter.current().add(request)
    }

    nonisolated static func request(for plan: UsageResetNotificationPlan, now: Date) -> UNNotificationRequest? {
        let content = UNMutableNotificationContent()
        content.title = plan.title
        content.subtitle = plan.subtitle
        content.body = plan.body
        content.sound = nil
        content.userInfo = [UsageResetNotificationDefaults.accountKey: plan.accountID]
        content.threadIdentifier = UsageResetNotificationDefaults.threadIdentifier
        let trigger: UNNotificationTrigger?
        if let fireAt = plan.fireAt {
            guard fireAt > now else { return nil }
            let components = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute, .second, .timeZone], from: fireAt
            )
            trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        } else {
            trigger = nil
        }
        return UNNotificationRequest(identifier: plan.id, content: content, trigger: trigger)
    }
}
