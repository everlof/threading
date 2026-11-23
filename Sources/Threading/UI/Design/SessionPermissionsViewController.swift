import AppKit

/// Owner-only control surface attached to one chat. Accounts are discovered on the existing
/// serial worker; only one bounded page is materialized, including its disclosure details.
@MainActor
final class SessionPermissionsViewController: NSViewController {
    static let pageSize = 12
    let sessionID: SessionID
    private let projects: ProjectStore
    private let grants: ControlGrantStore
    private let discover: @MainActor (AgentKind) async -> [AgentAccount]
    private let events = AppEventObservations()
    private var accounts: [AgentAccount] = []
    private var discovery: Task<Void, Never>?
    private var expiryRefresh: Task<Void, Never>?
    private var page = 0
    private var actions: [() -> Void] = []
    private var content: NSView?
    private var message: String?
    private var expanded: Set<String> = []
    private var loaded = false

    init(sessionID: SessionID, projects: ProjectStore = .shared, grants: ControlGrantStore = .shared,
         discover: @escaping @MainActor (AgentKind) async -> [AgentAccount] = {
             await AgentAccountDiscovery.allAccountsAfterDiscovery(for: $0)
         }) {
        self.sessionID = sessionID
        self.projects = projects
        self.grants = grants
        self.discover = discover
        super.init(nibName: nil, bundle: nil)
        events.observe(ControlGrantsDidChange.self) { [weak self] event in
            guard let self, event.sessionID == self.sessionID else { return }
            // A grant can be written inside a button callback; retire its views next turn.
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = ThemedSurfaceView()
        view.setAccessibilityIdentifier("chat.permissions")
        refresh()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        refresh()
        loadAccounts()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        expiryRefresh?.cancel()
        expiryRefresh = nil
    }

    func loadAccounts() {
        guard discovery == nil else { return }
        discovery = Task { [weak self] in
            guard let self else { return }
            var found: [AgentAccount] = []
            for provider in AgentKind.allCases where provider.supportsAccounts {
                found += await discover(provider)
                guard !Task.isCancelled else { return }
            }
            accounts = found
            loaded = true
            discovery = nil
            refresh()
        }
    }

    /// Evidence uses the shipping asynchronous discovery path with bounded fixture values.
    func prepareAccounts() async { loadAccounts(); await discovery?.value }

    func refresh() {
        guard isViewLoaded else { return }
        actions.removeAll()
        content?.removeFromSuperview()
        guard let session = projects.session(withID: sessionID) else {
            let empty = SettingsUI.page(title: "Permissions", summary: "This chat is unavailable.", sections: [])
            content = empty
            SettingsUI.install(page: empty, in: view)
            return
        }
        var sections: [NSView] = [managerSection(session)]
        if session.isSubagent {
            sections.append(SettingsCard(rows: [SettingsUI.row(title: "Subagent",
                subtitle: "Subagents cannot start their own children or grant themselves more access.")]))
        } else {
            sections.append(accountSection(session))
        }
        sections.append(SettingsCard(rows: [SettingsUI.feature(symbol: "clock.badge.checkmark",
            title: "Limits stay in effect", subtitle: "Credits require a separate approval.",
            detail: [SettingsUI.subrow(title: "Before every start",
                subtitle: "Threading checks the exact account, fresh usage, your limits and this chat’s curfew."),
                SettingsUI.subrow(title: "Child limits",
                    subtitle: "Up to four subagents per chat and six starts in ten minutes. Managers may supervise up to eight chats. Subagents keep work for review.")])]))
        if let message { sections.append(SettingsUI.row(title: message, localizes: false)) }
        let pageView = SettingsUI.page(title: L10n.string("Permissions"), summary: session.displayTitle,
                                      sections: sections, localizes: false)
        content = pageView
        SettingsUI.install(page: pageView, in: view)
    }

    private func managerSection(_ session: AgentSession) -> NSView {
        let grant = grants.managerGrant(for: sessionID)
        var detail: [NSView] = []
        if let grant {
            let scope: String
            switch grant.scope {
            case .project(let id): scope = projects.project(withID: id)?.name ?? id.uuidString
            case .projects(let ids): scope = L10n.format("%lld projects", Int64(ids.count))
            case .sessions(let ids): scope = L10n.format("%lld selected chats", Int64(ids.count))
            case .subagentsOf: scope = L10n.string("Own subagents")
            }
            detail.append(SettingsUI.subrow(title: L10n.string("Scope"), subtitle: scope, localizes: false))
            detail.append(SettingsUI.subrow(title: "Authority",
                subtitle: "Start and supervise chats in this scope, including their permission requests. Account access is decided separately below."))
            detail.append(SettingsUI.subrow(title: L10n.string("Default child ceiling"),
                subtitle: grant.maximumPermissionMode.displayName, localizes: false))
            if let project = projects.project(forSessionID: sessionID), grant.scope != .project(project.id) {
                detail.append(SettingsUI.subrow(title: "Different checkout",
                    subtitle: "This role still names its original scope. Moving the chat did not move its authority."))
                detail.append(actionRow("Use current checkout") { [weak self] in
                    guard let self else { return }
                    report(grants.moveManagerScopeToCurrentProject(sessionID: sessionID))
                })
            }
            detail.append(actionRow("Remove manager role") { [weak self] in
                guard let self else { return }
                report(grants.revokeManager(sessionID: sessionID))
            })
        } else {
            detail.append(SettingsUI.subrow(title: "Ordinary chat",
                subtitle: "May start bounded subagents. A manager may also start, resume and supervise chats in its project. Only you can grant the role or account access."))
            if !session.isSubagent && !session.isArchived {
                detail.append(actionRow("Make manager for this project") { [weak self] in
                    guard let self else { return }
                    report(grants.conferManager(sessionID: sessionID,
                        origin: .user(command: "chat.permissions.manager")) != nil)
                })
            }
        }
        return SettingsCard(rows: [feature(key: "manager", symbol: "person.3",
            title: L10n.string("Manager authority"), subtitle: L10n.string("Role and project scope"),
            badge: ThemedStatusBadge(L10n.string(grant == nil ? "Ordinary chat" : "Manager"),
                                     tone: grant == nil ? .neutral : .positive), detail: detail)])
    }

    private struct AccountRow {
        let provider: AgentKind
        let handle: AccountHandle
        let name: String
        let enabled: Bool
        let grant: ControlGrant?
        var key: String { provider.rawValue + ":" + handle.name }
    }

    private func accountSection(_ session: AgentSession) -> NSView {
        let stored = grants.activeGrants(for: .agentSession(sessionID)).filter(\.isDelegationAccountDecision)
        let byAccount = Dictionary(stored.compactMap { grant -> (String, ControlGrant)? in
            guard let access = grant.decidedDelegationAccount else { return nil }
            return (access.provider.rawValue + ":" + access.handle.name, grant)
        }, uniquingKeysWith: { _, latest in latest })
        scheduleExpiryRefresh(stored)
        var rows = accounts.map { account in
            AccountRow(provider: account.provider, handle: account.handle, name: account.displayName,
                enabled: account.isEnabled,
                grant: byAccount[account.provider.rawValue + ":" + account.handle.name])
        }
        let known = Set(rows.map(\.key))
        for grant in stored {
            guard let access = grant.decidedDelegationAccount else { continue }
            let row = AccountRow(provider: access.provider, handle: access.handle, name: access.handle.name,
                                 enabled: false, grant: grant)
            if !known.contains(row.key) { rows.append(row) }
        }
        page = min(page, max(0, (rows.count - 1) / Self.pageSize))
        var views = rows.dropFirst(page * Self.pageSize).prefix(Self.pageSize).map { accountRow($0, session: session) }
        if views.isEmpty {
            views = [SettingsUI.row(title: loaded ? "No accounts available" : "Loading accounts…",
                subtitle: "Connect a login in Settings → Agents & Accounts before granting access.")]
        }
        if rows.count > Self.pageSize {
            let previous = button("Previous") { [weak self] in self?.page -= 1; self?.refresh() }
            previous.isEnabled = page > 0
            let next = button("Next") { [weak self] in self?.page += 1; self?.refresh() }
            next.isEnabled = (page + 1) * Self.pageSize < rows.count
            views.append(SettingsUI.row(title: L10n.format("Page %lld", Int64(page + 1)),
                control: ControlRowView(leading: [previous], trailing: [next]), localizes: false))
        }
        return SettingsUI.section("Accounts for child chats", SettingsCard(rows: views))
    }

    private func scheduleExpiryRefresh(_ grants: [ControlGrant]) {
        expiryRefresh?.cancel()
        expiryRefresh = nil
        let now = Date()
        guard let expiry = grants.compactMap({ $0.delegationAccount?.expiresAt })
            .filter({ $0 > now }).min() else { return }
        expiryRefresh = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(expiry.timeIntervalSince(now))) }
            catch { return }
            self?.refresh()
        }
    }

    private func accountRow(_ row: AccountRow, session: AgentSession) -> NSView {
        let grant = row.grant
        if let grant, grant.blocksDelegationAccount(parentID: sessionID, provider: row.provider, handle: row.handle) {
            return blockedAccountRow(row, grant: grant)
        }
        let valid = grant?.matchesDelegationAccount(parentID: sessionID, provider: row.provider,
            handle: row.handle, at: Date()) == true
        let inherited = session.kind == row.provider && session.accountHandle == row.handle
        let status = !row.enabled ? "Unavailable" : valid ? "Allowed" : grant != nil ? "Expired" : inherited ? "Inherited" : "Ask"
        let mode = ThemedPopUp()
        let modes: [AgentPermissionMode] = [.plan, .manual, .acceptEdits, .auto]
        for value in modes { mode.addItem(withTitle: value.displayName(for: row.provider)) }
        // The inherited login's ceiling is the mode this chat is running in, as admission reads it.
        let inheritedCeiling: AgentPermissionMode = !inherited ? .plan
            : projects.project(forSessionID: sessionID).map { DelegationPosture.current(of: session, in: $0) }
                ?? session.permissionMode ?? .manual
        mode.selectItem(at: modes.firstIndex(of: grant?.maximumPermissionMode ?? inheritedCeiling) ?? 0)
        let duration = ThemedPopUp()
        duration.addItem(withTitle: L10n.string("Until revoked"))
        duration.addItem(withTitle: L10n.string("24 hours"))
        duration.selectItem(at: grant?.delegationAccount?.expiresAt == nil ? 0 : 1)
        var details: [NSView] = [SettingsUI.subrow(title: L10n.string("Login"), subtitle: row.handle.name, localizes: false),
            SettingsUI.subrow(title: "Child permission ceiling", control: mode),
            SettingsUI.subrow(title: "Allow for", control: duration)]
        if let expiry = grant?.delegationAccount?.expiresAt {
            details.append(SettingsUI.subrow(title: L10n.string("Expires"),
                subtitle: expiry.formatted(date: .abbreviated, time: .shortened), localizes: false))
        }
        details.append(SettingsUI.subrow(title: "This chat only",
            subtitle: "The grant covers this exact provider and login for future children. It is not inherited by those children. Plan is read-only; Auto may edit and review its own approvals."))
        let save = button(valid ? "Save account permission" : "Allow this account") { [weak self, weak mode, weak duration] in
            guard let self, let mode, let duration else { return }
            report(grants.setDelegationAccount(sessionID: sessionID, provider: row.provider, handle: row.handle,
                maximumPermissionMode: modes[mode.indexOfSelectedItem],
                expiresAt: duration.indexOfSelectedItem == 1 ? Date().addingTimeInterval(86_400) : nil))
        }
        save.isEnabled = row.enabled && !session.isArchived
        save.setAccessibilityIdentifier("chat.permissions.allow." + row.key)
        details.append(ControlRowView(leading: [save]))
        if let grant {
            details.append(actionRow("Revoke account permission") { [weak self] in
                guard let self else { return }
                report(grants.revokeDelegationAccount(sessionID: sessionID, grantID: grant.id))
            })
        } else if inherited {
            details.append(SettingsUI.subrow(title: "Same account",
                subtitle: "Ordinary delegation already uses this chat’s own account. Removing a saved grant returns to that rule."))
        }
        // Narrowing is never held back by the login being disabled: a block made now still holds
        // when it is enabled again.
        let block = button("Block this account") { [weak self] in
            guard let self else { return }
            report(grants.blockDelegationAccount(sessionID: sessionID, provider: row.provider, handle: row.handle))
        }
        block.isEnabled = !session.isArchived
        block.setAccessibilityIdentifier("chat.permissions.block." + row.key)
        details.append(ControlRowView(leading: [block]))
        return feature(key: row.key, symbol: "person.crop.circle", title: row.provider.displayName,
            subtitle: row.name, badge: ThemedStatusBadge(L10n.string(status), tone: valid && row.enabled ? .positive : .neutral),
            detail: details)
    }

    /// No ceiling or duration to choose: the only decision left is to stop blocking.
    private func blockedAccountRow(_ row: AccountRow, grant: ControlGrant) -> NSView {
        let unblock = button("Unblock this account") { [weak self] in
            guard let self else { return }
            report(grants.revokeDelegationAccount(sessionID: sessionID, grantID: grant.id))
        }
        unblock.setAccessibilityIdentifier("chat.permissions.unblock." + row.key)
        return feature(key: row.key, symbol: "person.crop.circle", title: row.provider.displayName,
            subtitle: row.name, badge: ThemedStatusBadge(L10n.string("Blocked"), tone: .negative),
            detail: [SettingsUI.subrow(title: L10n.string("Login"), subtitle: row.handle.name, localizes: false),
                SettingsUI.subrow(title: "Blocked for child chats",
                    subtitle: "This chat’s subagents and managed chats are not offered this login, cannot ask for it and cannot start on it, even when it is this chat’s own. Unblocking returns it to the ordinary rule."),
                ControlRowView(leading: [unblock])])
    }

    private func feature(key: String, symbol: String, title: String, subtitle: String,
                         badge: ThemedStatusBadge, detail: [NSView]) -> SettingsFeatureView {
        let feature = SettingsUI.feature(symbol: symbol, title: title, subtitle: subtitle, badge: badge,
            detail: detail, isExpanded: expanded.contains(key), localizes: false,
            accessibilityIdentifier: "chat.permissions.feature." + key)
        feature.onToggle = { [weak self] open in
            if open { self?.expanded.insert(key) } else { self?.expanded.remove(key) }
        }
        return feature
    }

    private func actionRow(_ title: String, action: @escaping () -> Void) -> NSView {
        ControlRowView(leading: [button(title, action: action)])
    }

    private func button(_ title: String, action: @escaping () -> Void) -> ThemedButton {
        let button = SettingsUI.button(title, target: self, action: #selector(performAction))
        button.tag = actions.count
        actions.append(action)
        return button
    }

    @objc private func performAction(_ sender: ThemedButton) {
        guard actions.indices.contains(sender.tag) else { return }
        actions[sender.tag]()
    }

    private func report(_ success: Bool) {
        message = L10n.string(success ? "Permission saved." : "Permission could not be saved. Try again.")
        refresh()
    }
}
