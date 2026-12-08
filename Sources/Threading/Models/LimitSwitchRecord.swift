import Foundation

// MARK: - Limit Switch Record

/// The last time a conversation moved to another login because its own ran out: which login it
/// left, when, and which usage had run out. Kept on the session so the chat row's hover card can
/// still say it after a relaunch (`companies.md`, "Receipts and records").
///
/// **The last switch only, and bounded.** One record replaces the one before it, and every field
/// is a fixed-size value or a short name capped at `LimitSwitchRecordDefaults.maximumNameLength`,
/// so a session that hops all week stores no more than one that hopped once.
struct LimitSwitchRecord: Codable, Equatable, Sendable {

    // MARK: - Properties

    /// The login the conversation left.
    let from: AccountID

    /// The login it moved to.
    let to: AccountID

    /// When the move landed.
    let at: Date

    /// The window that had run out on `from`, in its compact name (`7d Fable`), when known.
    let windowName: String?

    /// The company the move stayed inside, when one bounded it. Its id, never its name, so a
    /// renamed company is read back under its current name.
    let companyID: CompanyID?

    // MARK: - Initialization

    init(
        from: AccountID,
        to: AccountID,
        at: Date,
        windowName: String? = nil,
        companyID: CompanyID? = nil
    ) {
        self.from = from
        self.to = to
        self.at = at
        self.windowName = windowName.map {
            String($0.prefix(LimitSwitchRecordDefaults.maximumNameLength))
        }
        self.companyID = companyID
    }

    // MARK: - Codable

    private enum CodingKeys: String, CodingKey {
        case from, to, at, windowName, companyID
    }

    /// Through the memberwise initialiser, so a stored name is capped on the way back in as well
    /// as on the way out. A login this build cannot parse fails the record alone: `AgentSession`
    /// decodes it with `try?`.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            from: try container.decode(AccountID.self, forKey: .from),
            to: try container.decode(AccountID.self, forKey: .to),
            at: try container.decode(Date.self, forKey: .at),
            windowName: try container.decodeIfPresent(String.self, forKey: .windowName),
            companyID: try container.decodeIfPresent(CompanyID.self, forKey: .companyID)
        )
    }
}

// MARK: - Defaults

enum LimitSwitchRecordDefaults {
    /// Long enough for any compact window name a provider reports (`7d Opus 4.5`), short enough
    /// that a malformed one cannot grow the session record.
    static let maximumNameLength = 40
}
