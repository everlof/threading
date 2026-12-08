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

// MARK: - Copied Refusal Record

/// A provider refusal an account move carried with the conversation, remembered on the session so
/// an app relaunch does not read it back as the destination login's own refusal and move the
/// conversation again. The memory of it in `ClaudeTranscriptUsageLimit` dies with the app; the
/// copied transcript does not, and its newest outcome stays that refusal until the conversation
/// speaks again on the new login.
///
/// **Bounded.** A session keeps its last `CopiedRefusalRecordDefaults.memory` and every field is
/// capped, so a conversation that moves all week stores no more than one that moved a few times.
struct CopiedRefusalRecord: Codable, Equatable, Sendable {

    /// The conversation's transcript name, lowercased, as the reader keys it.
    let conversation: String

    /// The refusal record's identity inside that transcript.
    let recordID: String

    init(conversation: String, recordID: String) {
        self.conversation = String(conversation.prefix(CopiedRefusalRecordDefaults.maximumFieldLength))
        self.recordID = String(recordID.prefix(CopiedRefusalRecordDefaults.maximumFieldLength))
    }

    private enum CodingKeys: String, CodingKey {
        case conversation, recordID
    }

    /// Through the initialiser, so a stored field is capped on the way back in as well.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            conversation: try container.decode(String.self, forKey: .conversation),
            recordID: try container.decode(String.self, forKey: .recordID)
        )
    }

    /// `list` with `record` remembered last, once, and the oldest dropped past the bound.
    static func remembering(_ record: CopiedRefusalRecord, in list: [CopiedRefusalRecord]) -> [CopiedRefusalRecord] {
        var updated = list.filter { $0 != record }
        updated.append(record)
        return Array(updated.suffix(CopiedRefusalRecordDefaults.memory))
    }
}

enum CopiedRefusalRecordDefaults {
    /// A conversation moves once per refusal, and only its newest copied refusal can still be the
    /// transcript's newest outcome. A few are kept so a move straight back keeps both.
    static let memory = 4

    /// Far longer than any record identity a provider writes (a UUID, or a timestamp), short
    /// enough that a malformed one cannot grow the session record.
    static let maximumFieldLength = 256
}
