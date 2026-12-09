import Foundation

// What a workroom person's devices were last told, who a room's news reaches, when a person
// first opened each question, and when the owner last reminded them. The owner's pane says these
// beside the person and the room, so the owner can see what reached them without asking. Each is
// one small record replaced in place, since nothing reads history.

/// The newest notification sent to a workroom person's devices.
public struct WorkroomNotice: Codable, Equatable, Sendable {
    public let person: WorkroomPersonID
    public let title: String
    public let body: String
    /// How many of their devices it was sent to. Zero is kept too: it says nothing reached them.
    public let devices: Int
    public let at: String

    public init(person: WorkroomPersonID, title: String, body: String, devices: Int, at: String) {
        self.person = person
        self.title = title
        self.body = body
        self.devices = devices
        self.at = at
    }
}

/// The first time a person opened one of their questions, from the app or the browser. The owner
/// sees it; the person is told the owner does.
public struct WorkroomSeen: Codable, Equatable, Sendable {
    public let question: QuestionID
    public let person: WorkroomPersonID
    public let at: String

    public init(question: QuestionID, person: WorkroomPersonID, at: String) {
        self.question = question
        self.person = person
        self.at = at
    }
}

/// The owner's newest reminder to a person.
public struct WorkroomReminder: Codable, Equatable, Sendable {
    public let person: WorkroomPersonID
    public let at: String

    public init(person: WorkroomPersonID, at: String) {
        self.person = person
        self.at = at
    }
}

extension ControllerStore {
    static let noticeKind = "workroomNotice"
    static let seenKind = "workroomSeen"
    static let reminderKind = "workroomReminder"
    static let closingReminderKind = "workroomClosingReminder"

    /// Remembers the newest notification sent to a person, replacing the one before.
    @discardableResult
    public func recordWorkroomNotice(person: WorkroomPersonID, title: String, body: String,
                                     devices: Int) throws -> WorkroomNotice {
        let notice = WorkroomNotice(person: person, title: Self.clipped(title, to: WorkroomLimits.noticeBytes),
                                    body: Self.clipped(body, to: WorkroomLimits.noticeBytes),
                                    devices: max(devices, 0), at: Self.now())
        try db.transaction {
            let existing: WorkroomNotice? = try optional(Self.noticeKind, person.description)
            if existing == nil {
                try insert(Self.noticeKind, person.description, parent: person.description, value: notice)
            } else {
                try update(Self.noticeKind, person.description, value: notice)
            }
        }
        return notice
    }

    /// The newest notification sent to a person, or nil when none has been.
    public func workroomNotice(person: WorkroomPersonID) throws -> WorkroomNotice? {
        try optional(Self.noticeKind, person.description)
    }

    /// Everyone with a question in a room, whatever its state: who hears that it closed, since
    /// its questions leave their app with it. Reads at most `WorkroomLimits.inboxScan` rows of
    /// the room's index, so a room with a long history costs the same as a short one.
    public func workroomQuestionPeople(_ roomID: WorkroomID) throws -> [WorkroomPersonID] {
        let rows = try db.rows("""
            SELECT DISTINCT person FROM (
                SELECT person FROM workroom_ask INDEXED BY workroom_ask_room WHERE room=? ORDER BY sequence DESC LIMIT ?
            )
            """, [.text(roomID.description), .integer(Int64(WorkroomLimits.inboxScan))], rowLimit: WorkroomLimits.inboxScan)
        return try rows.map { try WorkroomPersonID($0.text(0)) }
    }

    /// The person's first open question in a room, which a notice about the room opens. Reads
    /// the room's open questions through their index, at most `openQuestionsPerRoom` of them.
    public func firstOpenWorkroomQuestion(_ roomID: WorkroomID, person: WorkroomPersonID) throws -> QuestionID? {
        let rows = try db.rows("""
            SELECT question FROM (
                SELECT question, person, sequence FROM workroom_ask INDEXED BY workroom_ask_room_state
                WHERE room=? AND state='open' ORDER BY sequence LIMIT ?
            ) WHERE person=? ORDER BY sequence LIMIT 1
            """, [.text(roomID.description), .integer(Int64(WorkroomLimits.openQuestionsPerRoom)),
                  .text(person.description)])
        return try rows.first.map { try QuestionID($0.text(0)) }
    }

    // MARK: - Opened questions

    func hasSeen(_ id: QuestionID) throws -> Bool {
        try !db.rows("SELECT 1 FROM record WHERE kind=? AND id=? LIMIT 1",
                     [.text(Self.seenKind), .text(id.description)]).isEmpty
    }

    func markSeen(_ question: WorkroomQuestion) throws {
        try insert(Self.seenKind, question.id.description, parent: question.person.description,
                   value: WorkroomSeen(question: question.id, person: question.person, at: Self.now()))
    }

    /// When each question was first opened by its person, for those that were. One indexed
    /// lookup per id, read in pages of `WorkroomLimits.seenLookup`, so the pane's bounded list
    /// costs its own length.
    public func workroomQuestionsSeen(_ ids: [QuestionID]) throws -> [QuestionID: String] {
        var seen: [QuestionID: String] = [:]
        var start = 0
        while start < ids.count {
            let chunk = ids[start ..< min(start + WorkroomLimits.seenLookup, ids.count)]
            let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let rows = try db.rows("SELECT payload FROM record WHERE kind=? AND id IN (\(marks))",
                                   [.text(Self.seenKind)] + chunk.map { .text($0.description) })
            for row in rows {
                let record: WorkroomSeen = try decode(row.text(0))
                seen[record.question] = record.at
            }
            start += WorkroomLimits.seenLookup
        }
        return seen
    }

    // MARK: - Reminders

    /// The owner's newest reminder to a person, or nil.
    public func workroomReminder(person: WorkroomPersonID) throws -> WorkroomReminder? {
        try optional(Self.reminderKind, person.description)
    }

    /// Records a reminder to the person now, unless the owner sent one within
    /// `WorkroomLimits.reminderInterval`; then nothing is recorded and the earlier one is
    /// returned as the refusal.
    public func admitWorkroomReminder(person: WorkroomPersonID, now: Date = Date()) throws
        -> (admitted: Bool, reminder: WorkroomReminder) {
        try db.transaction {
            let previous: WorkroomReminder? = try optional(Self.reminderKind, person.description)
            if let previous, let at = Self.date(previous.at),
               now.timeIntervalSince(at) < WorkroomLimits.reminderInterval {
                return (false, previous)
            }
            let reminder = WorkroomReminder(person: person, at: ISO8601DateFormatter().string(from: now))
            if previous == nil {
                try insert(Self.reminderKind, person.description, parent: person.description, value: reminder)
            } else {
                try update(Self.reminderKind, person.description, value: reminder)
            }
            return (true, reminder)
        }
    }

    // MARK: - Rooms about to close

    /// Rooms open now whose time runs out within `window`: the ones whose people are reminded of
    /// what waits for them before it disappears. Reads the open publications through their index,
    /// at most `WorkroomLimits.ownerRoomPages` pages of `ownerRoomPageSize`.
    public func workroomsClosingSoon(within window: TimeInterval, now: Date = Date()) throws -> [WorkroomPublication] {
        var closing: [WorkroomPublication] = []
        var after: Int64 = 0
        for _ in 0 ..< WorkroomLimits.ownerRoomPages {
            let rows = try db.rows("""
                SELECT sequence,payload FROM record INDEXED BY record_ready
                WHERE kind='workroomPublication' AND parent IS NULL AND state='open' AND sequence>?
                ORDER BY sequence LIMIT ?
                """, [.integer(after), .integer(Int64(WorkroomLimits.ownerRoomPageSize))])
            for row in rows {
                let publication: WorkroomPublication = try decode(row.text(1))
                guard publication.isOpen(at: now), let expiry = publication.expiresAt.flatMap(Self.date),
                      expiry.timeIntervalSince(now) <= window else { continue }
                closing.append(publication)
            }
            guard rows.count == WorkroomLimits.ownerRoomPageSize, let last = rows.last else { break }
            after = last.integers[0]
        }
        return closing
    }

    /// Who has open questions in a room, and how many each: whom its closing reminder tells.
    /// Reads the room's open questions through their index, at most `openQuestionsPerRoom`.
    public func workroomOpenQuestionPeople(_ roomID: WorkroomID) throws -> [(person: WorkroomPersonID, open: Int)] {
        let rows = try db.rows("""
            SELECT person, COUNT(*) FROM (
                SELECT person FROM workroom_ask INDEXED BY workroom_ask_room_state
                WHERE room=? AND state='open' LIMIT ?
            ) GROUP BY person
            """, [.text(roomID.description), .integer(Int64(WorkroomLimits.openQuestionsPerRoom))],
            rowLimit: WorkroomLimits.openQuestionsPerRoom)
        return try rows.map { (try WorkroomPersonID($0.text(0)), Int($0.integers[1])) }
    }

    /// True the first time a room's closing is told to a person, false every time after: one
    /// reminder per room and person, however often the host looks.
    public func admitWorkroomClosingReminder(room: WorkroomID, person: WorkroomPersonID) throws -> Bool {
        let id = "\(room)|\(person)"
        return try db.transaction {
            guard try db.rows("SELECT 1 FROM record WHERE kind=? AND id=? LIMIT 1",
                              [.text(Self.closingReminderKind), .text(id)]).isEmpty else { return false }
            try insert(Self.closingReminderKind, id, parent: person.description,
                       value: WorkroomReminder(person: person, at: Self.now()))
            return true
        }
    }
}
