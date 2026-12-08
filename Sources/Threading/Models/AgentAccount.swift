import Foundation

/// A distinct login for an agent CLI.
///
/// Both CLIs support multiple accounts by pointing an environment variable at an alternate
/// config directory (`CLAUDE_CONFIG_DIR`, `CODEX_HOME`). Each such directory is its own
/// account with its own conversation history.
struct AgentAccount: Equatable, Identifiable, Sendable {

    // MARK: - Properties

    let provider: AgentKind

    /// Directory name minus its leading dot, or `.standard` for the CLI's standard location.
    let handle: AccountHandle

    /// Absolute path of the config directory backing this account.
    let configPath: String

    /// Name shown in menus. A user override wins, then the user's own shell alias.
    let displayName: String
    let discoveredName: String
    let presentationNameIsResolved: Bool

    /// The explicit name the user chose, before falling back to discovery.
    ///
    /// Keep the provenance as well as the resolved `displayName`: account choice surfaces may
    /// derive a person's name from the login email, and that automatic answer must never outrank
    /// a name the user typed in Settings.
    let displayNameOverride: String?

    /// Emoji shown in place of the agent's symbol, when the user has chosen one.
    let emoji: String?

    /// Whether the account is offered for new work.
    ///
    /// A switched-off login is still discovered, still named, and still resolves for the
    /// sessions already on it — a conversation is stored per account, so hiding the account
    /// would orphan its transcripts. What it no longer does is appear anywhere an account is
    /// *chosen*.
    let isEnabled: Bool

    /// Whether the user removed the login from Threading. A removed login is never enabled, is
    /// left out of every list — `AgentAccountDiscovery.allAccounts` included — and still resolves
    /// through `account(for:handle:)` for the sessions already on it, for the reason above.
    let isRemoved: Bool

    /// The company this login belongs to, or nil when it is in none — and nil for every login
    /// while companies are switched off, so no consumer can act on one then.
    ///
    /// Stamped by discovery from `CompanyStore` whenever it layers the user's preferences over a
    /// login, so it is as fresh as the login's name; anything that rebuilds an account from
    /// another carries it across.
    let companyID: CompanyID?

    var id: AccountID { AccountID(provider: provider, handle: handle) }

    /// Whether this is the CLI's standard config location rather than an alternate home.
    var isDefault: Bool { handle.isStandard }

    // MARK: - Initialization

    init(
        provider: AgentKind,
        handle: AccountHandle,
        configPath: String,
        displayName: String? = nil,
        discoveredName: String? = nil,
        displayNameOverride: String? = nil,
        emoji: String? = nil,
        isEnabled: Bool = true,
        isRemoved: Bool = false,
        presentationNameIsResolved: Bool = false,
        companyID: CompanyID? = nil
    ) {
        self.presentationNameIsResolved = presentationNameIsResolved
        self.provider = provider
        self.handle = handle
        self.configPath = configPath
        self.discoveredName = discoveredName ?? displayName ?? handle.name
        self.displayNameOverride = displayNameOverride
        self.displayName = displayNameOverride ?? displayName ?? handle.name
        self.emoji = emoji
        self.isEnabled = isEnabled && !isRemoved
        self.isRemoved = isRemoved
        self.companyID = companyID
    }

}
