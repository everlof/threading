import Foundation

/// Short-lived discovery results, separated from presentation preferences so editing an
/// account name or emoji is reflected immediately without forcing another filesystem scan.
final class AgentAccountDiscoveryCache: @unchecked Sendable {

    private struct Entry {
        let accounts: [AgentAccount]
        let expiresAt: Date
    }

    private let lifetime: TimeInterval
    private let entries = LockedState(initialState: [AgentKind: Entry]())

    init(lifetime: TimeInterval) {
        self.lifetime = lifetime
    }

    func accounts(
        for provider: AgentKind,
        at now: Date = Date(),
        discover: () -> [AgentAccount]
    ) -> [AgentAccount] {
        if let cached = entries.withLock({ $0[provider] }), cached.expiresAt > now {
            return cached.accounts
        }

        // Discovery performs disk I/O, so do it outside the lock. Two callers can race into
        // the first scan, but either complete result is valid and later reads are lock-cheap.
        let discovered = discover()
        return entries.withLock { entries in
            if let cached = entries[provider], cached.expiresAt > now {
                return cached.accounts
            }

            entries[provider] = Entry(
                accounts: discovered,
                expiresAt: now.addingTimeInterval(lifetime)
            )
            return discovered
        }
    }

    func invalidate() {
        entries.withLock { $0.removeAll() }
    }
}

/// Discovers the agent accounts configured on this machine.
///
/// Accounts are found by scanning for config directories rather than by parsing shell
/// aliases, so they are found whether or not the user has an alias for them. Aliases are
/// consulted only to label an account with the name the user already calls it by.
///
/// Directories are admitted only when they carry proof of a real login, which keeps
/// agent-shaped state that is not an account — notably Claude Science's data root — out of
/// the list.
@MainActor
enum AgentAccountDiscovery {

    private static let cache = AgentAccountDiscoveryCache(
        lifetime: AgentAccountDiscoveryDefaults.cacheLifetime
    )

    private actor DiscoveryWorker {
        static let shared = DiscoveryWorker()

        func accounts(
            for provider: AgentKind,
            records: [AgentAccountLocationRecord],
            cache: AgentAccountDiscoveryCache
        ) -> [AgentAccount] {
            cache.accounts(for: provider) {
                switch provider {
                case .claude: return discoverClaudeAccounts(records: records)
                case .codex: return discoverCodexAccounts(records: records)
                case .grok, .openCode, .cursor, .antigravity: return []
                }
            }
        }
    }

    // MARK: - Public Methods

    /// The accounts a provider *offers*, the default account first.
    ///
    /// Switched-off logins are left out here rather than at each of the thirty call sites that
    /// list accounts, because the failure mode of the other arrangement is silent: one menu
    /// keeps offering the account the user turned off, and nothing says which menu was missed.
    /// The places that must see a disabled account — this pane, and any lookup for a session
    /// already on one — ask for `allAccounts` or go through `account(for:handle:)`.
    static func accounts(for provider: AgentKind) -> [AgentAccount] {
        allAccounts(for: provider).filter(\.isEnabled)
    }

    /// Every account Threading lists for a provider, switched off or not.
    ///
    /// A login the user removed from Threading is left out here as well, at the same seam and for
    /// the same reason: every list — the usage pages, the fleet, the limits, the project editors,
    /// the phone's catalogue — draws from this one, so none of them can miss it. Only the
    /// lookup for a session already on it (`account(for:handle:)`) and the places that must tell
    /// a removed login from a gone one (`everyAccount(for:)`) still see it.
    static func allAccounts(for provider: AgentKind) -> [AgentAccount] {
        everyAccount(for: provider).filter { !$0.isRemoved }
    }

    /// Background readers await real discovery instead of making a cold cache perform a home
    /// directory walk on main. One worker owns these scans; presentation preferences are still
    /// resolved on main after the immutable filesystem result arrives.
    static func allAccountsAfterDiscovery(for provider: AgentKind) async -> [AgentAccount] {
        await everyAccountAfterDiscovery(for: provider).filter { !$0.isRemoved }
    }

    static func discoverAccount(for provider: AgentKind, handle: AccountHandle) async -> AgentAccount? {
        guard provider.supportsAccounts else { return nil }
        let discovered = await everyAccountAfterDiscovery(for: provider)
        return account(for: provider, handle: handle, among: discovered)
    }

    /// Everything discovered for a provider, removed from Threading or not — for the few places
    /// that must tell a removed login from one that is gone: the Accounts page's card of removed
    /// logins, and a project list that still names one.
    static func everyAccount(for provider: AgentKind) -> [AgentAccount] {
        let discovered = cache.accounts(for: provider) {
            switch provider {
            case .claude: return claudeAccounts()
            case .codex: return codexAccounts()
            case .grok, .openCode, .cursor, .antigravity: return []
            }
        }

        return resolvingPresentation(discovered, provider: provider)
    }

    private static func everyAccountAfterDiscovery(for provider: AgentKind) async -> [AgentAccount] {
        guard provider.supportsAccounts else { return [] }
        let records = AgentAccountLocationRegistry.shared.records(for: provider)
        let discovered = await DiscoveryWorker.shared.accounts(
            for: provider, records: records, cache: cache
        )
        return resolvingPresentation(discovered, provider: provider)
    }

    private static func resolvingPresentation(_ discovered: [AgentAccount], provider: AgentKind) -> [AgentAccount] {
        let membership = CompanyStore.activeMembership()
        let accounts = discovered.map { applyingPreferences(to: $0, membership: membership) }
        // A removed login no longer competes for a name with the logins still listed, so taking
        // one of two same-named logins away gives the other its plain name back. It still needs
        // a name of its own for the sessions it carries, resolved against everything.
        let listed = accounts.filter { !$0.isRemoved }
        var names = AccountName.names(for: listed)
        if listed.count < accounts.count {
            for (id, name) in AccountName.names(for: accounts) where names[id] == nil {
                names[id] = name
            }
        }
        AccountPresentationLabels.publish(names, provider: provider)
        return accounts.map { account in
            AgentAccount(
                provider: account.provider, handle: account.handle, configPath: account.configPath,
                displayName: names[account.id] ?? account.displayName,
                discoveredName: account.discoveredName,
                displayNameOverride: account.displayNameOverride, emoji: account.emoji,
                isEnabled: account.isEnabled, isRemoved: account.isRemoved,
                presentationNameIsResolved: true,
                companyID: account.companyID
            )
        }
    }

    /// Looks up an account by handle, falling back to the provider's default.
    ///
    /// Searches everything discovered: a session records the account it was started on, and a
    /// resume has to route back to it or the conversation id will not be found there. Switching
    /// a login off — or removing it from Threading — withdraws it from new work, not from the
    /// sessions already living on it.
    ///
    /// A runtime without account routing answers nil *quietly*. Nil was already the answer —
    /// nothing is discovered for one — but it arrived through the not-found warning below, and
    /// the sidebar looks an account up every time it reconfigures a row, which is on every tick
    /// of a working agent. So a Grok or OpenCode session filled the log with the absence of a
    /// feature, in the words Threading uses for a session whose real login has gone missing.
    static func account(for provider: AgentKind, handle: AccountHandle) -> AgentAccount? {
        guard provider.supportsAccounts else { return nil }
        let discovered = everyAccount(for: provider)
        return account(for: provider, handle: handle, among: discovered)
    }

    static func account(
        for provider: AgentKind, handle: AccountHandle, among discovered: [AgentAccount]
    ) -> AgentAccount? {
        if let match = discovered.first(where: { $0.handle == handle }) {
            return match
        }

        ThreadingLogger.agent.warning(
            "Account \(handle, privacy: .private(mask: .hash)) not found for \(provider.rawValue, privacy: .public); using default"
        )
        return preferred(among: discovered)
            ?? discovered.first { $0.isDefault }
            ?? discovered.first
    }

    /// The account a new session starts on when the user has not picked one: the standard login
    /// while it is switched on, else the first that is.
    ///
    /// Without this a disabled default is still what a fresh composer launches, since the
    /// composer's own starting point is the standard handle — the login the user just said to
    /// stop using.
    static func preferredAccount(for provider: AgentKind) -> AgentAccount? {
        preferred(among: allAccounts(for: provider))
    }

    /// The rule on its own, so it can be exercised without a home directory to scan.
    static func preferred(among discovered: [AgentAccount]) -> AgentAccount? {
        let offered = discovered.filter(\.isEnabled)
        return offered.first { $0.isDefault } ?? offered.first
    }

    /// The account a fresh composer should offer: the enabled login this runtime most recently
    /// used, then the ordinary standard-login preference.
    ///
    /// The session pass is deliberately linear and allocation-free. It runs only when a composer
    /// needs a fresh default, never while laying out or rebuilding the account menu. Filtering by
    /// offered handles *before* choosing the newest session matters: if the latest login was
    /// switched off, the next-most-recent enabled login is a better continuation than jumping
    /// straight back to the standard account.
    static func preferred<S: Sequence>(
        among discovered: [AgentAccount],
        for provider: AgentKind,
        recentlyUsedIn sessions: S
    ) -> AgentAccount? where S.Element == AgentSession {
        let offered = discovered.filter(\.isEnabled)
        let offeredHandles = Set(offered.map(\.handle))
        var latest: (usedAt: Date, handle: AccountHandle)?

        for session in sessions where session.kind == provider && !session.isArchived {
            guard offeredHandles.contains(session.accountHandle) else { continue }
            if let latest, session.lastUsedAt <= latest.usedAt { continue }
            latest = (session.lastUsedAt, session.accountHandle)
        }

        if let handle = latest?.handle,
           let account = offered.first(where: { $0.handle == handle }) {
            return account
        }
        return offered.first { $0.isDefault } ?? offered.first
    }

    /// The handle `preferredAccount` names, or the standard one when a provider offers nothing.
    static func preferredHandle(for provider: AgentKind) -> AccountHandle {
        preferredAccount(for: provider)?.handle ?? .standard
    }

    /// The handle form of the fresh-composer rule, using all currently discovered logins.
    static func preferredHandle<S: Sequence>(
        for provider: AgentKind,
        recentlyUsedIn sessions: S
    ) -> AccountHandle where S.Element == AgentSession {
        preferred(
            among: allAccounts(for: provider),
            for: provider,
            recentlyUsedIn: sessions
        )?.handle ?? .standard
    }

    /// Drops the short filesystem cache after an in-app login has created or reverified a
    /// provider home. Preference edits do not need this because they are layered after reads.
    static func invalidate() {
        cache.invalidate()
    }

    // MARK: - Every Provider

    /// Every provider's logins in one roster: providers in `AgentKind` order, each provider's
    /// logins in discovery's order, only runtimes that route accounts at all.
    ///
    /// The one spelling of what several call sites still write inline as
    /// `AgentKind.allCases.flatMap { … }`, with the list they mean named by `scope` and any
    /// capability they need as `includes`.
    static func roster(
        _ scope: AccountRosterScope = .offered,
        includes: (AgentKind) -> Bool = { _ in true }
    ) -> [AgentAccount] {
        AgentKind.allCases
            .filter { $0.supportsAccounts && includes($0) }
            .flatMap { provider -> [AgentAccount] in
                switch scope {
                case .offered: return accounts(for: provider)
                case .listed: return allAccounts(for: provider)
                case .discovered: return everyAccount(for: provider)
                }
            }
    }

    // MARK: - Claude

    /// The standard `~/.claude` directory plus any `~/.claude-*` directory holding a config
    /// file, excluding Claude Science data roots.
    private static func claudeAccounts() -> [AgentAccount] {
        discoverClaudeAccounts(records: AgentAccountLocationRegistry.shared.records(for: .claude))
    }

    nonisolated private static func discoverClaudeAccounts(
        records: [AgentAccountLocationRecord], directories: [URL]? = nil
    ) -> [AgentAccount] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let aliases = ShellAliasReader.accountAliasesByConfigPath()
        let verified = records.map {
            ClaudeAccountLocation(handle: $0.handle, configPath: $0.configPath)
        }
        return ClaudeAccountLocations.discover(
            home: home,
            candidates: directories ?? alternateDirectories(prefix: AgentAccountDefaults.claudeDirectoryPrefix),
            verified: verified
        ).map {
            makeAccount(provider: .claude, handle: $0.handle,
                        directory: URL(fileURLWithPath: $0.configPath, isDirectory: true),
                        aliases: aliases)
        }
    }

    /// Whether a directory is Claude Science's data root rather than a Claude Code login.
    ///
    /// The reserved name matches outright. A custom root must show every structural marker,
    /// so an ordinary config directory is never excluded merely for holding common files.
    nonisolated static func isClaudeScienceDataDirectory(_ directory: URL) -> Bool {
        ClaudeAccountLocations.isScienceDataDirectory(directory)
    }

    // MARK: - Codex

    /// The standard `~/.codex` home plus any verified alternate. The default launch clears
    /// CODEX_HOME, so an inherited override cannot redefine the standard account here.
    private static func codexAccounts() -> [AgentAccount] {
        discoverCodexAccounts(records: AgentAccountLocationRegistry.shared.records(for: .codex))
    }

    /// Explicit refreshes scan on a worker. The registry and presentation preferences remain
    /// main-actor values; no filesystem discovery is added to command/menu validation.
    static func codexAccountsForModelRefresh() async -> [AgentAccount] {
        let records = AgentAccountLocationRegistry.shared.records(for: .codex)
        let discovered = await Task.detached(priority: .userInitiated) {
            discoverCodexAccounts(records: records)
        }.value
        return resolvingPresentation(discovered, provider: .codex).filter(\.isEnabled)
    }

    nonisolated private static func discoverCodexAccounts(
        records: [AgentAccountLocationRecord], directories: [URL]? = nil
    ) -> [AgentAccount] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let aliases = ShellAliasReader.accountAliasesByConfigPath()
        let verified = records.filter { $0.provider == .codex }.map {
            CodexAccountLocation(handle: $0.handle, configPath: $0.configPath)
        }
        return CodexAccountLocations.discover(
            home: home,
            candidates: directories ?? alternateDirectories(prefix: AgentAccountDefaults.codexDirectoryPrefix),
            verified: verified
        ).map {
            makeAccount(provider: .codex, handle: $0.handle,
                        directory: URL(fileURLWithPath: $0.configPath, isDirectory: true),
                        aliases: aliases)
        }
    }

    /// One utility worker scans at most 4,096 home entries. Capacity never discovers accounts
    /// from a socket callback or from WidgetKit, and excessive discovery reports unavailable.
    static func accountsForCapacity() async throws -> (accounts: [AgentAccount], omitted: Int) {
        let claudeRecords = AgentAccountLocationRegistry.shared.records(for: .claude)
        let codexRecords = AgentAccountLocationRegistry.shared.records(for: .codex)
        let discovered = try await Task.detached(priority: .utility) {
            try capacityCandidates(claudeRecords: claudeRecords, codexRecords: codexRecords)
        }.value
        // Preference reads are scalar and actor-owned. File-based email discovery is primed
        // separately before the existing name resolver reads its cache.
        let candidates = discovered.prefix(128)
        let membership = CompanyStore.activeMembership()
        let admitted = candidates
            .map { applyingPreferences(to: $0, membership: membership) }
            .filter(\.isEnabled)
        await AccountAvatarStore.primeEmails(for: admitted)
        let names = AccountName.names(for: admitted)
        let resolved = admitted.map { account in
            AgentAccount(
                provider: account.provider, handle: account.handle, configPath: account.configPath,
                displayName: names[account.id] ?? account.displayName,
                discoveredName: account.discoveredName,
                displayNameOverride: account.displayNameOverride, emoji: account.emoji,
                isEnabled: account.isEnabled, isRemoved: account.isRemoved,
                presentationNameIsResolved: true,
                companyID: account.companyID
            )
        }
        return (resolved, max(0, discovered.count - candidates.count))
    }

    nonisolated private static func capacityCandidates(
        claudeRecords: [AgentAccountLocationRecord], codexRecords: [AgentAccountLocationRecord]
    ) throws -> [AgentAccount] {
        var enumerationFailed = false
        guard let enumeration = FileManager.default.enumerator(
            at: FileManager.default.homeDirectoryForCurrentUser,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsSubdirectoryDescendants],
            errorHandler: { _, _ in enumerationFailed = true; return false }
        ) else { throw CapacityDiscoveryError.unavailable }
        var entries: [URL] = []
        for case let entry as URL in enumeration {
            guard entries.count < 4_096 else { throw CapacityDiscoveryError.tooManyEntries }
            entries.append(entry)
        }
        guard !enumerationFailed else { throw CapacityDiscoveryError.unavailable }
        let claude = entries.filter {
            $0.lastPathComponent.hasPrefix(AgentAccountDefaults.claudeDirectoryPrefix)
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let codex = entries.filter {
            $0.lastPathComponent.hasPrefix(AgentAccountDefaults.codexDirectoryPrefix)
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        return discoverClaudeAccounts(records: claudeRecords, directories: claude)
            + discoverCodexAccounts(records: codexRecords, directories: codex)
    }

    private enum CapacityDiscoveryError: Error { case unavailable, tooManyEntries }

    // MARK: - Private Methods

    /// Home-directory entries matching a prefix, in a stable order.
    nonisolated private static func alternateDirectories(prefix: String) -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser

        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: home,
            includingPropertiesForKeys: [.isDirectoryKey]
        ) else { return [] }

        return entries
            .filter { $0.lastPathComponent.hasPrefix(prefix) }
            .filter { isDirectory($0) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    nonisolated private static func makeAccount(
        provider: AgentKind,
        handle: AccountHandle,
        directory: URL,
        aliases: [String: String]
    ) -> AgentAccount {
        let path = directory.standardizedFileURL.path
        let isDefault = handle.isStandard
        // The cached value contains only discovery-derived presentation. Explicit user
        // preferences are layered onto it after every cache read.
        let displayName = aliases[path]
            ?? (isDefault ? AgentAccountDefaults.defaultDisplayName : handle.name)

        return AgentAccount(
            provider: provider,
            handle: handle,
            configPath: path,
            displayName: displayName
        )
    }

    /// Layers the user's choices over a discovered login: its name, icon and switches, and the
    /// company it is in. `membership` is `CompanyStore.activeMembership()`, read once per roster
    /// and empty while companies are switched off, so the switch is read once and no company is
    /// stamped on anything then.
    ///
    /// Internal rather than private for its tests: the rule has to be assertable without a home
    /// directory to scan.
    static func applyingPreferences(
        to account: AgentAccount,
        preferences: AccountPreferencesStore = .shared,
        membership: [AccountID: CompanyID]
    ) -> AgentAccount {
        let displayNameOverride = preferences.displayNameOverride(for: account.id)
        return AgentAccount(
            provider: account.provider,
            handle: account.handle,
            configPath: account.configPath,
            displayName: account.displayName,
            displayNameOverride: displayNameOverride,
            emoji: preferences.emoji(for: account.id),
            isEnabled: preferences.isEnabled(account.id),
            isRemoved: preferences.isRemoved(account.id),
            companyID: membership[account.id]
        )
    }

    nonisolated private static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }
}

enum AgentAccountDiscoveryDefaults {
    static let cacheLifetime: TimeInterval = 7
}

/// Which of discovery's three per-provider lists a roster across every provider is made of.
enum AccountRosterScope: Sendable {
    /// Switched on and listed: what a login is offered from (`accounts(for:)`).
    case offered
    /// Listed, switched on or off (`allAccounts(for:)`).
    case listed
    /// Everything discovered, removed from Threading or not (`everyAccount(for:)`).
    case discovered
}
