import Foundation

// A person's questions as the chats that asked them. Each asking chat gets a mark the first time
// it asks anyone — a colour, a shape and a texture from palettes every client draws alike, chosen
// so the person's chats differ — and its agent may give it a symbol for its subject. The person's
// app lists the chats with what waits in each, and opens one chat's questions by its key, which is
// opaque: nothing about the chat's own id or this Mac reaches the phone.

/// How a chat that asks people questions is told apart on their phones and in the owner's pane.
public struct WorkroomChatMark: Codable, Equatable, Sendable {
    /// What a phone groups by and asks for one chat's questions with; never the chat's own id.
    public let key: String
    /// Indices into the palette, the shapes and the textures every client draws with
    /// (`WorkroomChatMarkLimits`); a client that knows fewer wraps them.
    public let colour: Int
    public let shape: Int
    public let texture: Int
    /// The agent's symbol for the chat's subject, one emoji, drawn instead of the initial.
    public internal(set) var symbol: String?

    public init(key: String, colour: Int, shape: Int, texture: Int, symbol: String? = nil) {
        self.key = key
        self.colour = colour
        self.shape = shape
        self.texture = texture
        self.symbol = symbol
    }

    /// One emoji — a single character that draws as a picture — or nil.
    public static func validSymbol(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 1, trimmed.utf8.count <= WorkroomChatMarkLimits.symbolBytes,
              let scalars = trimmed.first?.unicodeScalars,
              scalars.contains(where: { $0.properties.isEmojiPresentation })
                || (scalars.first?.properties.isEmoji == true && scalars.contains { $0.value == 0xFE0F })
        else { return nil }
        return trimmed
    }
}

public enum WorkroomChatMarkLimits {
    public static let colours = 12
    public static let shapes = 6
    public static let textures = 5
    public static let symbolBytes = 32
    /// Rooms one chat's entry names, newest first.
    public static let roomsPerChat = 3
}

/// A room a chat asked the person in, with what the agent said it is for.
public struct WorkroomChatRoom: Equatable, Sendable {
    public let title: String
    public let purpose: String
    public let expiresAt: String?
}

/// One chat as a person sees it: its mark and name, the rooms it asked them in, and what waits.
public struct WorkroomChatSummary: Equatable, Sendable {
    public let mark: WorkroomChatMark
    public let name: String
    public let rooms: [WorkroomChatRoom]
    /// Open questions and unread messages, each counted once: the chat's share of the app's badge.
    public let waiting: Int
    /// Questions with a message the person has not opened.
    public let unread: Int
}

extension ControllerStore {
    static let chatKind = "workroomChat"

    // MARK: - Marks

    /// The asking chat's mark, chosen the first time it asks: the colour and shape its key points
    /// to, unless the person's other chats already have them, then the least used. Stored, so it
    /// never changes afterwards, whatever the chat is renamed to. `person` is nil for a chat that
    /// marks itself before asking anyone; then nothing is avoided.
    @discardableResult
    func ensureChatMark(_ asker: MailAddress, person: WorkroomPersonID?) throws -> WorkroomChatMark {
        if let existing: WorkroomChatMark = try optional(Self.chatKind, asker.description) { return existing }
        let key = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let hash = Self.fnv(key)
        var colours: [Int: Int] = [:]
        var shapes: [Int: Int] = [:]
        if let person {
            let askers = try db.rows("""
                SELECT DISTINCT asker FROM (
                    SELECT asker FROM workroom_ask INDEXED BY workroom_ask_person_all
                    WHERE person=? ORDER BY sequence DESC LIMIT ?
                )
                """, [.text(person.description), .integer(Int64(WorkroomLimits.inboxScan))],
                rowLimit: WorkroomLimits.inboxScan)
            for row in askers {
                guard let other: WorkroomChatMark = try optional(Self.chatKind, try row.text(0)) else { continue }
                colours[other.colour, default: 0] += 1
                shapes[other.shape, default: 0] += 1
            }
        }
        let mark = WorkroomChatMark(
            key: key,
            colour: Self.leastUsed(Int(hash % UInt64(WorkroomChatMarkLimits.colours)), count: WorkroomChatMarkLimits.colours,
                                   used: colours),
            shape: Self.leastUsed(Int((hash >> 8) % UInt64(WorkroomChatMarkLimits.shapes)), count: WorkroomChatMarkLimits.shapes,
                                  used: shapes),
            texture: Int((hash >> 16) % UInt64(WorkroomChatMarkLimits.textures))
        )
        try insert(Self.chatKind, asker.description, key: key, value: mark)
        return mark
    }

    /// The marks of the chats that asked these questions, chosen now for a chat that asked before
    /// marks existed. One indexed read per distinct chat.
    public func workroomChatMarks(_ questions: [WorkroomQuestion]) throws -> [MailAddress: WorkroomChatMark] {
        var marks: [MailAddress: WorkroomChatMark] = [:]
        let missing = try Set(questions.map(\.asker)).filter { asker in
            guard let mark: WorkroomChatMark = try optional(Self.chatKind, asker.description) else { return true }
            marks[asker] = mark
            return false
        }
        guard !missing.isEmpty else { return marks }
        try db.transaction {
            for asker in missing {
                marks[asker] = try ensureChatMark(asker, person: questions.first { $0.asker == asker }?.person)
            }
        }
        return marks
    }

    /// The agent's symbol for its chat's subject, or nil to go back to the initial. Refused unless
    /// it is one emoji.
    @discardableResult
    public func setWorkroomChatSymbol(_ asker: MailAddress, symbol: String?) throws -> WorkroomChatMark {
        let cleaned: String?
        if let symbol {
            guard let valid = WorkroomChatMark.validSymbol(symbol) else { throw ControllerError.invalidInput("chat_symbol") }
            cleaned = valid
        } else {
            cleaned = nil
        }
        return try db.transaction {
            var mark = try ensureChatMark(asker, person: nil)
            guard mark.symbol != cleaned else { return mark }
            mark.symbol = cleaned
            try update(Self.chatKind, asker.description, value: mark)
            return mark
        }
    }

    /// The chat a phone names by its key, or nil for a key this Mac never gave out.
    public func workroomChatAsker(key: String) throws -> MailAddress? {
        guard key.utf8.count <= 64, key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        guard let row = try db.rows("SELECT id FROM record WHERE kind=? AND key=? LIMIT 1",
                                    [.text(Self.chatKind), .text(key)]).first else { return nil }
        return try MailAddress(row.text(0))
    }

    /// The mark of one chat, if it has asked anyone yet.
    public func workroomChatMark(_ asker: MailAddress) throws -> WorkroomChatMark? {
        try optional(Self.chatKind, asker.description)
    }

    // MARK: - A person's chats

    /// The chats that asked this person, in rooms open to them: those with something waiting
    /// first, newest activity first within each. Reads the person's newest
    /// `WorkroomLimits.inboxScan` questions and as many unread marks, decodes one question per
    /// chat for its name, and marks a chat that asked before marks existed.
    public func participantChats(person: WorkroomPersonID, now: Date = Date()) throws -> [WorkroomChatSummary] {
        struct Group {
            var newest: String
            var sequence: Int64
            var open = 0
            var unreadClosed = 0
            var unread = 0
            var rooms: [WorkroomID] = []
        }
        var visible: [WorkroomID: Bool] = [:]
        func usable(_ room: WorkroomID) throws -> Bool {
            if let known = visible[room] { return known }
            let allowed = try participantMayUse(room, person: person, now: now)
            visible[room] = allowed
            return allowed
        }
        var groups: [String: Group] = [:]
        let rows = try db.rows("""
            SELECT a.sequence,a.room,a.question,a.state,a.asker FROM workroom_ask AS a INDEXED BY workroom_ask_person_all
            WHERE a.person=? ORDER BY a.sequence DESC LIMIT ?
            """, [.text(person.description), .integer(Int64(WorkroomLimits.inboxScan))], rowLimit: WorkroomLimits.inboxScan)
        for row in rows {
            let room = try WorkroomID(row.text(1))
            guard try usable(room) else { continue }
            let asker = try row.text(4)
            let question = try row.text(2)
            var group = groups[asker] ?? Group(newest: question, sequence: row.integers[0])
            if try row.text(3) == WorkroomQuestionState.open.rawValue { group.open += 1 }
            if !group.rooms.contains(room), group.rooms.count < WorkroomChatMarkLimits.roomsPerChat { group.rooms.append(room) }
            groups[asker] = group
        }
        let marked = try db.rows("""
            SELECT a.asker,a.room,a.state FROM record AS m INDEXED BY record_parent JOIN workroom_ask AS a ON a.question=m.id
            WHERE m.kind='\(Self.replyKind)' AND m.parent=? LIMIT ?
            """, [.text(person.description), .integer(Int64(WorkroomLimits.inboxScan))], rowLimit: WorkroomLimits.inboxScan)
        for row in marked {
            let asker = try row.text(0)
            guard groups[asker] != nil, try usable(WorkroomID(row.text(1))) else { continue }
            groups[asker]?.unread += 1
            if try row.text(2) != WorkroomQuestionState.open.rawValue { groups[asker]?.unreadClosed += 1 }
        }

        let newest: [MailAddress: WorkroomQuestion] = try Dictionary(uniqueKeysWithValues: groups.values.map {
            let question: WorkroomQuestion = try required("workroomAsk", $0.newest)
            return (question.asker, question)
        })
        let marks = try workroomChatMarks(Array(newest.values))
        var chats: [(summary: WorkroomChatSummary, sequence: Int64)] = []
        for (asker, group) in groups {
            let address = try MailAddress(asker)
            guard let question = newest[address], let mark = marks[address] else { continue }
            let rooms = try group.rooms.map { room -> WorkroomChatRoom in
                let linked: LinkedWorkroom = try required("workroom", room.description)
                return WorkroomChatRoom(title: linked.title, purpose: linked.purpose,
                                        expiresAt: try workroomPublication(room).expiresAt)
            }
            chats.append((WorkroomChatSummary(mark: mark, name: question.askerName, rooms: rooms,
                                              waiting: group.open + group.unreadClosed, unread: group.unread),
                          group.sequence))
        }
        return chats.sorted {
            ($0.summary.waiting > 0 ? 1 : 0, $0.sequence) > ($1.summary.waiting > 0 ? 1 : 0, $1.sequence)
        }.map(\.summary)
    }

    /// Where a question stands among the person's questions in its room, oldest first: "3 of 6".
    /// Reads at most `WorkroomLimits.inboxScan` rows of the room's index.
    public func participantQuestionPosition(person: WorkroomPersonID, id: QuestionID) throws -> (index: Int, count: Int)? {
        guard let row = try db.rows("SELECT room,sequence FROM workroom_ask WHERE question=? AND person=? LIMIT 1",
                                    [.text(id.description), .text(person.description)]).first else { return nil }
        let sequence = row.integers[1]
        let rows = try db.rows("""
            SELECT sequence FROM (
                SELECT sequence,person FROM workroom_ask INDEXED BY workroom_ask_room WHERE room=? ORDER BY sequence LIMIT ?
            ) WHERE person=?
            """, [.text(try row.text(0)), .integer(Int64(WorkroomLimits.inboxScan)), .text(person.description)],
            rowLimit: WorkroomLimits.inboxScan)
        guard let index = rows.firstIndex(where: { $0.integers[0] == sequence }) else { return nil }
        return (index + 1, rows.count)
    }

    // MARK: - Helpers

    private static func leastUsed(_ preferred: Int, count: Int, used: [Int: Int]) -> Int {
        var chosen = preferred
        var fewest = Int.max
        for step in 0..<count {
            let candidate = (preferred + step) % count
            let uses = used[candidate] ?? 0
            if uses < fewest {
                fewest = uses
                chosen = candidate
            }
        }
        return chosen
    }

    /// FNV-1a: stable across launches and platforms, which `Hasher` is not.
    static func fnv(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }
}
