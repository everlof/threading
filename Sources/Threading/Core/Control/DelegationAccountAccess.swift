import Foundation

/// Independent of the manager role: only the owner can authorize spending on another login.
struct DelegationAccountAccess: Codable, Equatable, Sendable {
    let provider: AgentKind
    let handle: AccountHandle
    let expiresAt: Date?

    init(provider: AgentKind, handle: AccountHandle, expiresAt: Date?) {
        self.provider = provider
        self.handle = handle
        self.expiresAt = expiresAt
    }

    private enum CodingKeys: String, CodingKey { case provider, handle, expiresAt }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        provider = try values.decode(AgentKind.self, forKey: .provider)
        handle = AccountHandle(storedName: try values.decode(String.self, forKey: .handle))
        expiresAt = try values.decodeIfPresent(Date.self, forKey: .expiresAt)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(provider, forKey: .provider)
        try values.encode(handle.name, forKey: .handle)
        try values.encodeIfPresent(expiresAt, forKey: .expiresAt)
    }
}

extension ControlGrant {
    func matchesDelegationAccount(parentID: SessionID, provider: AgentKind,
                                  handle: AccountHandle, at now: Date) -> Bool {
        guard isActive, actor == .agentSession(parentID), scope == .sessions([parentID]),
              operations.isEmpty, let access = delegationAccount,
              access.provider == provider, access.handle == handle else { return false }
        return access.expiresAt.map { $0 > now } ?? true
    }

    /// An explicit read-only grant cannot be bypassed by omitting the launch mode.
    func permitsDelegationMode(_ mode: AgentPermissionMode?) -> Bool {
        guard let mode else { return false }
        return mode.controlAuthorityRank <= maximumPermissionMode.controlAuthorityRank
    }
}

extension AgentPermissionMode {
    /// Declaration order is menu order, not authority: Manual can request writes, while Plan
    /// must remain read-only. Keep every control-plane ceiling on the same explicit ordering.
    var controlAuthorityRank: Int {
        switch self {
        case .plan: 0
        case .manual: 1
        case .acceptEdits: 2
        case .auto: 3
        case .dontAsk: 4
        case .bypassPermissions: 5
        }
    }
}
