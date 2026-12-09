import Foundation

// Structured questions in a Linked Workroom, asked by an agent's mailbox of one person. A
// question is mail to the person's local-only mailbox; every answer, clarification request or
// decline is a reply from it, committed in the same transaction as the record. So the asking
// session hears about it through ordinary mail delivery (notices, stop hooks, wakes), while the
// typed answer lives here, where the form that validated it does.

public enum WorkroomQuestionState: String, Codable, Sendable { case open, answered, withdrawn, declined }

/// What the agent supplies. The asker, room scope, person and git context are the host's.
public struct WorkroomQuestionDraft: Codable, Equatable, Sendable {
    public let title: String
    public let prompt: String
    public let background: String
    public let language: String
    public let form: WorkroomForm
    public let evidence: [WorkroomEvidence]

    public init(title: String, prompt: String, background: String = "", language: String,
                form: WorkroomForm = WorkroomForm(), evidence: [WorkroomEvidence] = []) {
        self.title = title
        self.prompt = prompt
        self.background = background
        self.language = language
        self.form = form
        self.evidence = evidence
    }

    func validate() throws {
        try Limits.text(title, field: "title", maximum: WorkroomLimits.titleBytes)
        guard !title.contains(where: \.isNewline) else { throw ControllerError.invalidInput("title") }
        try Limits.text(prompt, field: "prompt", maximum: WorkroomLimits.promptBytes)
        try Limits.text(background, field: "background", maximum: WorkroomLimits.backgroundBytes, empty: true)
        try WorkroomLimits.language(language)
        try form.validate()
        guard evidence.count <= WorkroomLimits.evidence else { throw ControllerError.invalidInput("evidence") }
        for item in evidence { try item.validate() }
    }
}

public struct WorkroomQuestion: Codable, Equatable, Sendable {
    public let id: QuestionID
    public let roomID: WorkroomID
    public let asker: MailAddress
    public let askerName: String
    public let person: WorkroomPersonID
    /// What is asked now; the agent may change it until the question is answered
    /// (`editWorkroomQuestion`).
    public internal(set) var draft: WorkroomQuestionDraft
    public let gitContext: WorkroomGitContext?
    public let askedAt: String
    public internal(set) var state: WorkroomQuestionState
    public internal(set) var answerRevision: Int
    public internal(set) var noteCount: Int
    public internal(set) var updatedAt: String

    /// The question's own mail to the person; every reply from the person answers this one.
    public var mailID: UUID { id.rawValue }

    /// Changes whenever the person's page of this question would: its state, an answer revision
    /// or a message. A rendered page carries it, and polls `participantQuestionVersion` for it.
    public var pageVersion: String { "\(state.rawValue).\(answerRevision).\(noteCount)" }
}

public struct WorkroomAnswer: Codable, Equatable, Sendable {
    public let questionID: QuestionID
    public let revision: Int
    public let person: WorkroomPersonID
    public let answers: [WorkroomFieldAnswer]
    public let comment: String
    public let at: String
    /// `agent` when the asking agent put on record an answer given in words rather than the form;
    /// the comment is then those words. Nil on every answer the person gave through the form, and
    /// absent from every answer stored before agents could record one, which older readers ignore.
    public var recordedBy: WorkroomNoteAuthor? = nil
    /// The message the agent read it from: the owner's comment or the person's own message.
    public var from: UUID? = nil
}

/// `owner` is whoever owns this Mac, commenting from a paired device; it is not a person of the
/// room and never answers or declines.
public enum WorkroomNoteAuthor: String, Codable, Sendable { case person, agent, owner }
public enum WorkroomNoteKind: String, Codable, Sendable { case clarification, response, decline, withdrawal, comment }

public struct WorkroomNote: Codable, Equatable, Sendable {
    public let id: UUID
    public let questionID: QuestionID
    public let author: WorkroomNoteAuthor
    public let kind: WorkroomNoteKind
    public let text: String
    public let at: String
    /// The owner's name on a comment, as it was when written. Nil for the person and the agent,
    /// whose names the question already carries.
    public var name: String? = nil
    /// Who a message is for when it is not the conversation's other side: `owner` when the person
    /// or the agent wrote to whoever owns this Mac. Nil for every other note, and absent from every
    /// note written before messages could be addressed, which older readers simply ignore.
    public var to: WorkroomNoteAuthor? = nil
}

/// One page of the owner's view: questions newest first, across every room.
public struct WorkroomOwnerPage: Codable, Equatable, Sendable {
    public let items: [WorkroomOwnerItem]
    public let next: Int64
    public let more: Bool
}

public struct WorkroomOwnerItem: Codable, Equatable, Sendable {
    public let question: WorkroomQuestion
    public let roomTitle: String
    public let personName: String
}

/// What waits for an answer, by the person it waits on: the head of the owner's list, so the
/// owner sees who has to act before the history of every question.
public struct WorkroomOwnerWaiting: Equatable, Sendable {
    public struct Person: Equatable, Sendable {
        public let id: WorkroomPersonID
        public let name: String
        /// Every question the scan found waiting on them; a lower bound unless `complete`.
        public let waiting: Int
        /// The newest of them, newest first; the rest stay in the history below.
        public let shown: [QuestionID]
    }

    /// In the order of each person's newest waiting question.
    public let people: [Person]
    /// The scan read every open question of every open room; false when it stopped at its bound,
    /// which makes each count a lower bound.
    public let complete: Bool

    /// Every shown question, person by person.
    public var shown: [QuestionID] { people.flatMap(\.shown) }
}

public struct WorkroomQuestionDetail: Codable, Equatable, Sendable {
    public let question: WorkroomQuestion
    public let room: LinkedWorkroom
    public let personName: String
    public let answers: [WorkroomAnswer]
    public let notes: [WorkroomNote]
    /// `answers` and `notes` interleaved in the order they were stored. Their times have whole
    /// seconds, so a quick exchange cannot be ordered by time alone. Not encoded: a reader of the
    /// JSON has both lists and their times.
    public internal(set) var timeline: [WorkroomTimelineEntry] = []

    enum CodingKeys: String, CodingKey { case question, room, personName, answers, notes }
}

/// One step of a question's conversation: an index into its detail's `answers` or `notes`.
public enum WorkroomTimelineEntry: Equatable, Sendable {
    case answer(Int)
    case note(Int)
}

/// The result of a person's write: what changed, and the session mailbox that now has mail,
/// so the host can deliver it (`MacMailDelivery.arrived`).
public struct WorkroomParticipantReceipt: Codable, Equatable, Sendable {
    public let question: WorkroomQuestion
    public let notified: MailAddress
}

/// One page of a person's questions. `next` resumes the scan and `more` says it stopped at its
/// examination bound rather than at the end.
public struct WorkroomInboxPage: Codable, Equatable, Sendable {
    public let items: [WorkroomInboxItem]
    public let next: Int64
    public let more: Bool
}

public struct WorkroomInboxItem: Codable, Equatable, Sendable {
    public let question: WorkroomQuestion
    public let roomTitle: String
    /// The start of the agent's newest message, when the person has not opened it yet.
    public var reply: String? = nil
}

/// Each question is in exactly one: an unseen agent reply puts it in `replies`, whatever its
/// state; otherwise an open question is `open` and the rest are `recent`.
public enum WorkroomInboxFilter: Sendable { case replies, open, recent }

/// The agent wrote on a question since its person last opened it. One per question, parented by
/// the person so an inbox reads a person's through `record_parent`. Each reply writes it again,
/// so the newest sorts first; opening the question or acting on it removes it.
struct WorkroomReplyMark: Codable {
    let question: QuestionID
    let preview: String
    let at: String
}

extension ControllerStore {
    // MARK: - Asking (on behalf of an agent's mailbox)

    /// `scope` is the asking session's project: a room in another project is not found. The
    /// person must be an active person the owner added; the room need not be open yet, and the
    /// question waits, invisible, until it is. A retry with the same id returns the original.
    public func askWorkroom(id: QuestionID, roomID: WorkroomID, scope: String, asker: MailAddress,
                            personHandle: String, draft: WorkroomQuestionDraft,
                            gitContext: WorkroomGitContext?) throws -> WorkroomQuestion {
        try draft.validate()
        try gitContext?.validate()
        return try db.transaction {
            let room: LinkedWorkroom = try required("workroom", roomID.description)
            guard room.scope == scope else { throw ControllerError.notFound }
            guard let person = try workroomPerson(handle: personHandle) else { throw ControllerError.invalidInput("person") }
            if let prior: WorkroomQuestion = try optional("workroomAsk", id.description) {
                guard prior.roomID == roomID, prior.asker == asker, prior.person == person.id,
                      prior.draft == draft else { throw ControllerError.conflict }
                return prior
            }
            guard try openWorkroomQuestionCount(roomID) < WorkroomLimits.openQuestionsPerRoom else {
                throw ControllerError.invalidInput("room_full")
            }
            let askerName = try localMailboxName(asker)
            let now = Self.now()
            let question = WorkroomQuestion(id: id, roomID: roomID, asker: asker, askerName: askerName, person: person.id,
                                            draft: draft, gitContext: gitContext, askedAt: now, state: .open,
                                            answerRevision: 0, noteCount: 0, updatedAt: now)
            let summary = "Workroom question “\(Self.fenced(draft.title))” to \(Self.fenced(person.name)) in “\(Self.fenced(room.title))”:\n\(draft.prompt)"
            _ = try workroomMail(from: asker, senderName: askerName, to: person.mailAddress(host: try host().id),
                                 id: question.mailID, text: Self.clipped(summary), replyTo: nil)
            try insert("workroomAsk", id.description, parent: roomID.description, state: question.state.rawValue,
                       scope: asker.description, value: question)
            guard let sequence = try db.rows("SELECT sequence FROM record WHERE kind='workroomAsk' AND id=? LIMIT 1",
                                             [.text(id.description)]).first?.integers[0] else { throw ControllerError.notFound }
            try db.run("INSERT INTO workroom_ask(question,room,asker,person,state,sequence) VALUES(?,?,?,?,?,?)",
                       [.text(id.description), .text(roomID.description), .text(asker.description),
                        .text(person.id.description), .text(question.state.rawValue), .integer(sequence)])
            try tie(asker, to: roomID)
            // The chat's mark is chosen the first time it asks anyone, against this person's other
            // chats, so their app can tell the two apart at a glance.
            try ensureChatMark(asker, person: person.id)
            try event("workroom.asked", id.description)
            return question
        }
    }

    /// The agent changes a question nobody has answered yet — title, prompt, background, fields,
    /// evidence — in place, and `message` tells the person what changed: it is the conversation's
    /// record of the edit and reaches them as any agent message does. Only while the question is
    /// open, since an answer was given to the words it had then; the room and the person stay. The
    /// same draft again changes nothing and sends nothing, so a retry is safe.
    public func editWorkroomQuestion(_ id: QuestionID, asker: MailAddress, roomID: WorkroomID, personHandle: String,
                                     draft: WorkroomQuestionDraft, message: String) throws
        -> (question: WorkroomQuestion, changed: Bool) {
        try draft.validate()
        try Limits.text(message, field: "note", maximum: WorkroomLimits.noteBytes)
        return try db.transaction {
            var question = try askedBy(id, asker: asker)
            guard question.roomID == roomID, try workroomPerson(handle: personHandle)?.id == question.person else {
                throw ControllerError.invalidInput("question_target")
            }
            guard question.state == .open else { throw ControllerError.conflict }
            guard question.draft != draft else { return (question, false) }
            question.draft = draft
            _ = try addNote(&question, author: .agent, kind: .response, text: message)
            try saveQuestion(question)
            try markReply(question, text: message)
            try event("workroom.edited", id.description)
            return (question, true)
        }
    }

    /// The agent answers a clarification request. Recorded for the person; no mail goes to them.
    public func respondToWorkroomQuestion(_ id: QuestionID, asker: MailAddress, text: String) throws -> WorkroomNote {
        try Limits.text(text, field: "note", maximum: WorkroomLimits.noteBytes)
        return try db.transaction {
            var question = try askedBy(id, asker: asker)
            guard question.state == .open || question.state == .answered else { throw ControllerError.conflict }
            let note = try addNote(&question, author: .agent, kind: .response, text: text)
            try saveQuestion(question)
            try markReply(question, text: text)
            try event("workroom.responded", id.description)
            return note
        }
    }

    /// The answer came in words instead of the form: the owner's comment or the person's own
    /// message. The agent that asked reads it and puts it on record, so the question is answered
    /// rather than left waiting on a form nobody will fill in. `answers` are the form's values it
    /// read from the words, validated as the person's own would be; the comment is the words
    /// themselves, from the newest such message. A message the person wrote to the owner is not
    /// one, and an answer the person gave through the form after it leaves nothing to record.
    /// `message`, the agent's own words about it, joins the conversation without marking the
    /// question: what the person wrote is answered, and the record already says so. Recording
    /// the same values from the same message again changes nothing.
    public func recordWorkroomAnswer(_ id: QuestionID, asker: MailAddress, answers: [WorkroomFieldAnswer],
                                     message: String) throws -> (answer: WorkroomAnswer, changed: Bool) {
        try Limits.text(message, field: "note", maximum: WorkroomLimits.noteBytes, empty: true)
        return try db.transaction {
            var question = try askedBy(id, asker: asker)
            guard question.state == .open || question.state == .answered else { throw ControllerError.conflict }
            guard let source = try answeringMessage(question) else { throw ControllerError.invalidInput("answer_message") }
            try question.draft.form.validate(answers: answers)
            if question.answerRevision > 0,
               let latest: WorkroomAnswer = try optional("workroomAnswer", "\(id)/\(question.answerRevision)"),
               latest.from == source.id, latest.answers == answers {
                return (latest, false)
            }
            guard question.answerRevision < WorkroomLimits.answerRevisions else { throw ControllerError.invalidInput("answer_revisions") }
            var answer = WorkroomAnswer(questionID: id, revision: question.answerRevision + 1, person: question.person,
                                        answers: answers, comment: source.text, at: Self.now())
            answer.recordedBy = .agent
            answer.from = source.id
            try insert("workroomAnswer", "\(id)/\(answer.revision)", parent: id.description, value: answer)
            if !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                _ = try addNote(&question, author: .agent, kind: .response, text: message)
            }
            question.answerRevision = answer.revision
            question.state = .answered
            try saveQuestion(question)
            try settleQuestionMail(question)
            try clearReply(id)
            try event("workroom.recorded", id.description)
            return (answer, true)
        }
    }

    public func withdrawWorkroomQuestion(_ id: QuestionID, asker: MailAddress, reason: String) throws -> WorkroomQuestion {
        try Limits.text(reason, field: "note", maximum: WorkroomLimits.noteBytes, empty: true)
        return try db.transaction {
            var question = try askedBy(id, asker: asker)
            guard question.state != .withdrawn else { return question }
            guard question.state != .declined else { throw ControllerError.conflict }
            if !reason.isEmpty { _ = try addNote(&question, author: .agent, kind: .withdrawal, text: reason) }
            question.state = .withdrawn
            try saveQuestion(question)
            try settleQuestionMail(question)
            try clearReply(id)
            try event("workroom.withdrawn", id.description)
            return question
        }
    }

    /// The owner closed `room`, so nobody can answer its open questions: each is withdrawn, and
    /// its asker hears it as a reply on the question's mail. With `askedBefore`, only questions
    /// asked before then — one asked in a closed room waits for it to open again. Bounded by the
    /// room's open set. A person since removed, or a chat whose mailbox is gone, has no mail to
    /// send or receive, so closing does not depend on it.
    func withdrawOpenQuestions(in room: LinkedWorkroom, askedBefore: Date?) throws -> [WorkroomQuestion] {
        let rows = try db.rows("""
            SELECT question FROM workroom_ask INDEXED BY workroom_ask_room_state
            WHERE room=? AND state='open' ORDER BY sequence LIMIT ?
            """, [.text(room.id.description), .integer(Int64(WorkroomLimits.openQuestionsPerRoom))],
            rowLimit: WorkroomLimits.openQuestionsPerRoom)
        var withdrawn: [WorkroomQuestion] = []
        for row in rows {
            var question: WorkroomQuestion = try required("workroomAsk", row.text(0))
            guard question.state == .open else { continue }
            if let askedBefore, let asked = Self.date(question.askedAt), asked >= askedBefore { continue }
            question.state = .withdrawn
            try saveQuestion(question)
            try settleQuestionMail(question)
            try clearReply(question.id)
            let person = try workroomPerson(question.person)
            if person.state == .active, (try? localMailboxName(question.asker)) != nil {
                try replyAsPerson(person, question: question, text: Self.clipped("""
                    The owner of this Mac closed “\(Self.fenced(room.title))”, so “\(Self.fenced(question.draft.title))” \
                    (question \(question.id)) was withdrawn before \(Self.fenced(person.name)) answered it. If you \
                    still need the answer, ask again with workroom_ask, and use workroom_request_opening when the \
                    user wants them to answer.
                    """))
            }
            try event("workroom.withdrawn", question.id.description)
            withdrawn.append(question)
        }
        return withdrawn
    }

    /// The owner comments on a question from a paired device. The person sees it as a new
    /// message; the asking session hears it as a reply on the question's mail, written as from
    /// the owner, so an agent following the exchange knows the owner joined it. Only while the
    /// question is open or answered.
    public func ownerCommentOnWorkroomQuestion(_ id: QuestionID, ownerName: String, text: String) throws -> WorkroomNote {
        try Limits.text(text, field: "note", maximum: WorkroomLimits.noteBytes)
        try Limits.text(ownerName, field: "name", maximum: 128)
        return try db.transaction {
            var question: WorkroomQuestion = try required("workroomAsk", id.description)
            guard question.state == .open || question.state == .answered else { throw ControllerError.conflict }
            let note = try addNote(&question, author: .owner, kind: .comment, text: text, name: ownerName)
            try saveQuestion(question)
            try markReply(question, text: "\(ownerName): \(text)")
            let person = try workroomPerson(question.person)
            try replyAsPerson(person, question: question, text: Self.clipped("""
                “\(Self.fenced(ownerName))”, who owns this Mac, commented on “\(Self.fenced(question.draft.title))” \
                (question \(id)); \(Self.fenced(person.name)) sees it too:
                \(text)
                Reply with workroom_respond, action message, if it changes what you ask them.
                \(Self.answeredHint)
                """))
            try event("workroom.commented", id.description)
            return note
        }
    }

    // MARK: - Reading (owner and agents)

    /// Every question, newest first, for the owner's phone — or, with `asker`, the questions one
    /// chat asked, to whoever. Reads the record table's page index, or the asker index, so a page
    /// costs `limit` rows whatever the history holds. The two lists page in their own sequences.
    /// `skipping` leaves out what the list already shows above it — what waits, by person — and
    /// the scan then examines at most `WorkroomLimits.inboxScan` index rows, whatever it returns.
    public func ownerWorkroomQuestions(before cursor: Int64 = 0, limit: Int = 20, asker: MailAddress? = nil,
                                       skipping: Set<QuestionID> = []) throws -> WorkroomOwnerPage {
        try Limits.page(max(cursor, 0), limit)
        let skipped = Set(skipping.map(\.description))
        // Index columns only; a payload is decoded for a row that is shown.
        var shown: [(sequence: Int64, id: String)] = []
        var position = cursor
        var examined = 0
        var exhausted = false
        let pageSize = 100
        while !exhausted, shown.count <= limit, examined < WorkroomLimits.inboxScan {
            let batch = min(limit + 1 + skipped.count, pageSize, WorkroomLimits.inboxScan - examined)
            let rows: [ControllerDatabase.Row]
            if let asker {
                rows = try db.rows("""
                    SELECT sequence,question FROM workroom_ask INDEXED BY workroom_ask_asker
                    WHERE asker=? AND (?=0 OR sequence<?) ORDER BY sequence DESC LIMIT ?
                    """, [.text(asker.description), .integer(position), .integer(position), .integer(Int64(batch))])
            } else {
                rows = try db.rows("""
                    SELECT sequence,id FROM record INDEXED BY record_page
                    WHERE kind='workroomAsk' AND (?=0 OR sequence<?) ORDER BY sequence DESC LIMIT ?
                    """, [.integer(position), .integer(position), .integer(Int64(batch))])
            }
            exhausted = rows.count < batch
            for row in rows {
                examined += 1
                position = row.integers[0]
                let id = try row.text(1)
                if skipped.contains(id) { continue }
                shown.append((position, id))
                if shown.count > limit { break }
            }
        }
        // More when a row past the page was found, or when the scan stopped at its bound first;
        // then the next page resumes after the last row examined, skipped rows included.
        let page = shown.prefix(limit)
        let stoppedAtBound = shown.count <= limit && !exhausted && examined >= WorkroomLimits.inboxScan
        let next = stoppedAtBound ? position : page.last?.sequence ?? cursor
        return WorkroomOwnerPage(items: try ownerWorkroomItems(page.map { try QuestionID($0.id) }), next: next,
                                 more: shown.count > limit || stoppedAtBound)
    }

    /// Questions as the owner's list shows them, with their room's title and their person's
    /// name, each room and person read once. The caller bounds `ids`.
    public func ownerWorkroomItems(_ ids: [QuestionID]) throws -> [WorkroomOwnerItem] {
        var rooms: [WorkroomID: String] = [:]
        var people: [WorkroomPersonID: String] = [:]
        return try ids.map { id in
            let question: WorkroomQuestion = try required("workroomAsk", id.description)
            if rooms[question.roomID] == nil {
                rooms[question.roomID] = (try optional("workroom", question.roomID.description) as LinkedWorkroom?)?.title ?? ""
            }
            if people[question.person] == nil { people[question.person] = try workroomPerson(question.person).name }
            return WorkroomOwnerItem(question: question, roomTitle: rooms[question.roomID] ?? "",
                                     personName: people[question.person] ?? "")
        }
    }

    /// What waits for an answer — open questions in rooms open now, as `ownerOpenQuestionCount`
    /// counts them; with `asker`, the ones that chat asked — by the person it waits on. Reads
    /// index columns only: the rooms as the count reads them, then each open room's open
    /// questions through the room-and-state index, at most `WorkroomLimits.inboxScan` rows in
    /// all. Shows each person's newest `WorkroomLimits.ownerWaitingPerPerson`, and at most
    /// `ownerWaitingCap` in all: never more rows than the count the list is opened from.
    public func ownerWaitingWorkroomQuestions(asker: MailAddress? = nil, now: Date = Date()) throws
        -> WorkroomOwnerWaiting {
        var rooms: [WorkroomID] = []
        var after: Int64 = 0
        for _ in 0 ..< WorkroomLimits.ownerRoomPages {
            let page = try allWorkrooms(after: after, limit: WorkroomLimits.ownerRoomPageSize)
            for room in page.items where try workroomPublication(room.id).isOpen(at: now) { rooms.append(room.id) }
            guard page.items.count == WorkroomLimits.ownerRoomPageSize else { break }
            after = page.next
        }
        var waiting: [(sequence: Int64, id: String, person: String)] = []
        var examined = 0
        var complete = true
        let pageSize = 100
        scan: for room in rooms {
            var position: Int64 = 0
            while true {
                // One row past the page says whether the room holds more than was read; once the
                // budget is spent, that row is all that is asked. The asker is matched outside the
                // index range, so what is bounded is the range itself.
                let batch = min(pageSize, WorkroomLimits.inboxScan - examined)
                let rows = try db.rows("""
                    SELECT sequence,question,person,asker FROM workroom_ask INDEXED BY workroom_ask_room_state
                    WHERE room=? AND state='open' AND (?=0 OR sequence<?) ORDER BY sequence DESC LIMIT ?
                    """, [.text(room.description), .integer(position), .integer(position), .integer(Int64(batch + 1))])
                for row in rows.prefix(batch) {
                    examined += 1
                    position = row.integers[0]
                    if let asker, try row.text(3) != asker.description { continue }
                    waiting.append((row.integers[0], try row.text(1), try row.text(2)))
                }
                guard rows.count > batch else { break }
                guard examined < WorkroomLimits.inboxScan else {
                    complete = false
                    break scan
                }
            }
        }
        // Newest first across rooms; a person's place is their newest question's.
        waiting.sort { $0.sequence > $1.sequence }
        var order: [String] = []
        var counts: [String: Int] = [:]
        var shown: [String: [String]] = [:]
        var shownInAll = 0
        for row in waiting {
            if counts[row.person] == nil { order.append(row.person) }
            counts[row.person, default: 0] += 1
            let theirs = shown[row.person, default: []]
            if theirs.count < WorkroomLimits.ownerWaitingPerPerson, shownInAll < WorkroomLimits.ownerWaitingCap {
                shown[row.person] = theirs + [row.id]
                shownInAll += 1
            }
        }
        let people = try order.map { key in
            let id = try WorkroomPersonID(key)
            return WorkroomOwnerWaiting.Person(id: id, name: try workroomPerson(id).name, waiting: counts[key] ?? 0,
                                               shown: try (shown[key] ?? []).map { try QuestionID($0) })
        }
        return WorkroomOwnerWaiting(people: people, complete: complete)
    }

    /// What waits for a person in rooms open to them: open questions and unread messages,
    /// each counted once. The badge on their phone. Examines at most `inboxScan` rows of each.
    public func participantWaitingCount(person: WorkroomPersonID) throws -> Int {
        var rooms: [WorkroomID: Bool] = [:]
        func visible(_ room: String) throws -> Bool {
            let id = try WorkroomID(room)
            if let known = rooms[id] { return known }
            let allowed = try participantMayUse(id, person: person)
            rooms[id] = allowed
            return allowed
        }
        var count = 0
        let open = try db.rows("""
            SELECT room FROM workroom_ask INDEXED BY workroom_ask_person WHERE person=? AND state='open' LIMIT ?
            """, [.text(person.description), .integer(Int64(WorkroomLimits.inboxScan))], rowLimit: WorkroomLimits.inboxScan)
        for row in open where try visible(row.text(0)) { count += 1 }
        let marked = try db.rows("""
            SELECT a.room FROM record AS m INDEXED BY record_parent JOIN workroom_ask AS a ON a.question=m.id
            WHERE m.kind='\(Self.replyKind)' AND m.parent=? AND a.state<>'open' LIMIT ?
            """, [.text(person.description), .integer(Int64(WorkroomLimits.inboxScan))], rowLimit: WorkroomLimits.inboxScan)
        for row in marked where try visible(row.text(0)) { count += 1 }
        return count
    }

    /// Questions someone can answer now — open questions in rooms open now: the count beside
    /// Linked Workroom on the owner's phone. One in a room not opened yet, expired or closed
    /// waits on nobody, so it is not counted. Reads at most `WorkroomLimits.ownerRoomPages` pages
    /// of rooms and, in each open one, only its open questions through the room-and-state index,
    /// and stops at `WorkroomLimits.ownerWaitingCap` — the phone shows that as "99+", so no more
    /// is examined.
    public func ownerOpenQuestionCount(now: Date = Date()) throws -> Int {
        var count = 0
        var after: Int64 = 0
        for _ in 0 ..< WorkroomLimits.ownerRoomPages {
            let page = try allWorkrooms(after: after, limit: WorkroomLimits.ownerRoomPageSize)
            for room in page.items {
                let remaining = WorkroomLimits.ownerWaitingCap - count
                guard remaining > 0 else { return count }
                guard try workroomPublication(room.id).isOpen(at: now) else { continue }
                let rows = try db.rows("""
                    SELECT COUNT(*) FROM (
                        SELECT 1 FROM workroom_ask INDEXED BY workroom_ask_room_state
                        WHERE room=? AND state='open' LIMIT ?
                    )
                    """, [.text(room.id.description), .integer(Int64(remaining))])
                count += Int(rows.first?.integers[0] ?? 0)
            }
            guard page.items.count == WorkroomLimits.ownerRoomPageSize else { break }
            after = page.next
        }
        return count
    }

    /// Counts the bounded open set through its index, without loading question payloads or
    /// scanning historical questions. Owner approval can restrict the count to one person.
    public func openWorkroomQuestionCount(_ roomID: WorkroomID, person: WorkroomPersonID? = nil) throws -> Int {
        let column = person == nil ? "1" : "person"
        let filter = person == nil ? "" : "WHERE person=?"
        var values: [ControllerDatabase.Value] = [
            .text(roomID.description), .integer(Int64(WorkroomLimits.openQuestionsPerRoom))
        ]
        if let person { values.append(.text(person.description)) }
        let count = try db.rows("""
            SELECT COUNT(*) FROM (
                SELECT \(column) FROM workroom_ask INDEXED BY workroom_ask_room_state
                WHERE room=? AND state='open' LIMIT ?
            ) \(filter)
            """, values).first?.integers[0] ?? 0
        return Int(count)
    }

    /// Questions in one room, oldest first. The caller has already checked the room's scope.
    public func workroomAsks(roomID: WorkroomID, after: Int64 = 0, limit: Int = 50) throws -> ControllerPage<WorkroomQuestion> {
        try Limits.page(after, limit)
        let rows = try db.rows("""
            SELECT a.sequence,q.payload FROM workroom_ask AS a INDEXED BY workroom_ask_room
            JOIN record AS q ON q.kind='workroomAsk' AND q.id=a.question
            WHERE a.room=? AND a.sequence>? ORDER BY a.sequence LIMIT ?
            """, [.text(roomID.description), .integer(after), .integer(Int64(limit))], pageByteLimit: 1_048_576)
        return ControllerPage(items: try rows.map { try decode($0.text(1)) }, next: rows.last?.integers[0] ?? after)
    }

    /// Questions one mailbox asked, across rooms, oldest first.
    public func workroomAsks(asker: MailAddress, after: Int64 = 0, limit: Int = 50) throws -> ControllerPage<WorkroomQuestion> {
        try Limits.page(after, limit)
        let rows = try db.rows("""
            SELECT a.sequence,q.payload FROM workroom_ask AS a INDEXED BY workroom_ask_asker
            JOIN record AS q ON q.kind='workroomAsk' AND q.id=a.question
            WHERE a.asker=? AND a.sequence>? ORDER BY a.sequence LIMIT ?
            """, [.text(asker.description), .integer(after), .integer(Int64(limit))], pageByteLimit: 1_048_576)
        return ControllerPage(items: try rows.map { try decode($0.text(1)) }, next: rows.last?.integers[0] ?? after)
    }

    public func workroomQuestionDetail(_ id: QuestionID) throws -> WorkroomQuestionDetail {
        let question: WorkroomQuestion = try required("workroomAsk", id.description)
        return try detail(question)
    }

    // MARK: - Participant (an authenticated person in the portal)

    /// A person's questions in rooms that are open to them. Examines at most
    /// `WorkroomLimits.inboxScan` index rows per call, whatever it returns.
    /// `asker` narrows the page to the questions one chat asked; the scan bound is the same, so a
    /// chat's page costs what the whole inbox's does.
    public func participantInbox(person: WorkroomPersonID, filter: WorkroomInboxFilter,
                                 cursor: Int64 = 0, limit: Int = 20, asker: MailAddress? = nil) throws -> WorkroomInboxPage {
        try Limits.page(max(cursor, 0), limit)
        var items: [WorkroomInboxItem] = []
        var rooms: [WorkroomID: LinkedWorkroom?] = [:]
        var position = cursor
        var examined = 0
        let pageSize = 100
        while examined < WorkroomLimits.inboxScan, items.count < limit {
            // The scan reads index columns only; a payload is decoded for a row that is shown.
            // Column 0 is the cursor: the reply mark's position for `replies`, the question's
            // otherwise. Column 4 says whether the question has an unseen reply, so it shows
            // only there.
            let rows: [ControllerDatabase.Row]
            let marked = "EXISTS(SELECT 1 FROM record AS r WHERE r.kind='\(Self.replyKind)' AND r.id=a.question)"
            let chat = asker == nil ? "" : " AND a.asker=?"
            let chatValue: [ControllerDatabase.Value] = asker.map { [.text($0.description)] } ?? []
            switch filter {
            case .replies:
                // Newest reply first; a zero cursor means "from the newest".
                rows = try db.rows("""
                    SELECT m.sequence,a.room,a.question,a.state,1,m.payload FROM record AS m INDEXED BY record_parent
                    JOIN workroom_ask AS a ON a.question=m.id
                    WHERE m.kind='\(Self.replyKind)' AND m.parent=? AND (?=0 OR m.sequence<?)\(chat)
                    ORDER BY m.sequence DESC LIMIT ?
                    """, [.text(person.description), .integer(position), .integer(position)] + chatValue
                        + [.integer(Int64(pageSize))])
            case .open:
                rows = try db.rows("""
                    SELECT a.sequence,a.room,a.question,a.state,\(marked) FROM workroom_ask AS a INDEXED BY workroom_ask_person
                    WHERE a.person=? AND a.state='open' AND a.sequence>?\(chat) ORDER BY a.sequence LIMIT ?
                    """, [.text(person.description), .integer(position)] + chatValue + [.integer(Int64(pageSize))])
            case .recent:
                // Newest first; a zero cursor means "from the newest".
                rows = try db.rows("""
                    SELECT a.sequence,a.room,a.question,a.state,\(marked) FROM workroom_ask AS a INDEXED BY workroom_ask_person_all
                    WHERE a.person=? AND (?=0 OR a.sequence<?)\(chat) ORDER BY a.sequence DESC LIMIT ?
                    """, [.text(person.description), .integer(position), .integer(position)] + chatValue
                        + [.integer(Int64(pageSize))])
            }
            for row in rows {
                examined += 1
                position = row.integers[0]
                if filter != .replies, row.integers[4] != 0 { continue }
                if filter == .recent, try row.text(3) == WorkroomQuestionState.open.rawValue { continue }
                let roomID = try WorkroomID(row.text(1))
                if rooms[roomID] == nil {
                    rooms[roomID] = try participantMayUse(roomID, person: person)
                        ? (try required("workroom", roomID.description) as LinkedWorkroom) : nil
                }
                guard let room = rooms[roomID] ?? nil else { continue }
                let reply = filter == .replies ? (try decode(row.text(5)) as WorkroomReplyMark).preview : nil
                let question: WorkroomQuestion = try required("workroomAsk", try row.text(2))
                items.append(WorkroomInboxItem(question: question, roomTitle: room.title, reply: reply))
                if items.count == limit { break }
            }
            if rows.count < pageSize, items.count < limit { return WorkroomInboxPage(items: items, next: position, more: false) }
        }
        return WorkroomInboxPage(items: items, next: position, more: true)
    }

    /// One question, if it is addressed to this person in a room open to them. Anything else is
    /// the same not-found, so a person cannot probe for questions that are not theirs.
    public func participantQuestion(person: WorkroomPersonID, id: QuestionID) throws -> WorkroomQuestionDetail {
        let question = try participantOwned(id, person: person)
        // Opening a question is reading its replies, and the first opening is kept for the
        // owner. Written only when there is a mark or no opening yet, so an ordinary page view
        // stays a read.
        let marked = try hasReplyMark(id)
        let seen = try hasSeen(id)
        if marked || !seen {
            try db.transaction {
                if marked { try clearReply(id) }
                if !seen { try markSeen(question) }
            }
        }
        return try detail(question)
    }

    /// The person's next open question after this one, wrapping to the first, in a room open to
    /// them; nil when this was the last. Examines at most `WorkroomLimits.nextQuestionScan` rows.
    public func participantNextQuestion(person: WorkroomPersonID, after id: QuestionID) throws -> QuestionID? {
        let current = try db.rows("SELECT sequence FROM workroom_ask WHERE question=? LIMIT 1",
                                  [.text(id.description)]).first?.integers[0] ?? 0
        var rooms: [WorkroomID: Bool] = [:]
        var examined = 0
        for (lower, upper) in [(current, Int64.max), (Int64(0), current)] where examined < WorkroomLimits.nextQuestionScan {
            let rows = try db.rows("""
                SELECT room,question FROM workroom_ask INDEXED BY workroom_ask_person
                WHERE person=? AND state='open' AND sequence>? AND sequence<? ORDER BY sequence LIMIT ?
                """, [.text(person.description), .integer(lower), .integer(upper),
                      .integer(Int64(WorkroomLimits.nextQuestionScan - examined))])
            for row in rows {
                examined += 1
                let roomID = try WorkroomID(row.text(0))
                if rooms[roomID] == nil { rooms[roomID] = try participantMayUse(roomID, person: person) }
                if rooms[roomID] == true { return try QuestionID(row.text(1)) }
            }
        }
        return nil
    }

    /// A fingerprint of what this person's inbox shows. It changes when a question arrives, is
    /// answered or closed, when the agent replies, and when the owner grants or revokes a room;
    /// an open page polls it rather than re-rendering. Every count is bounded.
    public func participantInboxVersion(person: WorkroomPersonID) throws -> String {
        let id = ControllerDatabase.Value.text(person.description)
        let scan = ControllerDatabase.Value.integer(Int64(WorkroomLimits.inboxScan))
        let asks = try db.rows("""
            SELECT (SELECT IFNULL(MAX(sequence),0) FROM workroom_ask INDEXED BY workroom_ask_person_all WHERE person=?),
                   (SELECT COUNT(*) FROM (SELECT 1 FROM workroom_ask INDEXED BY workroom_ask_person
                                          WHERE person=? AND state='open' LIMIT ?))
            """, [id, id, scan]).first?.integers ?? []
        let replies = try db.rows("""
            SELECT COUNT(*),IFNULL(MAX(sequence),0) FROM (SELECT sequence FROM record INDEXED BY record_parent
                WHERE kind='\(Self.replyKind)' AND parent=? ORDER BY sequence DESC LIMIT ?)
            """, [id, scan]).first?.integers ?? []
        let access = try db.rows("""
            SELECT COUNT(*),IFNULL(SUM(revision),0) FROM (SELECT revision FROM workroom_access INDEXED BY workroom_access_person
                WHERE person=? LIMIT ?)
            """, [id, scan]).first?.integers ?? []
        return (asks + replies + access).map(String.init).joined(separator: ".")
    }

    /// A fingerprint of one question's page: its state, answer revision and conversation length.
    public func participantQuestionVersion(person: WorkroomPersonID, id: QuestionID) throws -> String {
        try participantOwned(id, person: person).pageVersion
    }

    /// An answer revision. Re-submitting what the latest revision already says returns it, so a
    /// double-posted form does not add a revision. An answer the agent recorded from a message is
    /// not one they gave, so confirming it through the form is their own revision.
    public func participantAnswer(person: WorkroomPersonID, id: QuestionID, answers: [WorkroomFieldAnswer],
                                  comment: String) throws -> WorkroomParticipantReceipt {
        try Limits.text(comment, field: "comment", maximum: WorkroomLimits.commentBytes, empty: true)
        return try db.transaction {
            var question = try participantOwned(id, person: person)
            guard question.state == .open || question.state == .answered else { throw ControllerError.conflict }
            try question.draft.form.validate(answers: answers)
            if question.draft.form.fields.isEmpty, comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw ControllerError.invalidInput("answer_required")
            }
            if question.answerRevision > 0,
               let latest: WorkroomAnswer = try optional("workroomAnswer", "\(id)/\(question.answerRevision)"),
               latest.recordedBy == nil, latest.answers == answers, latest.comment == comment {
                return WorkroomParticipantReceipt(question: question, notified: question.asker)
            }
            guard question.answerRevision < WorkroomLimits.answerRevisions else { throw ControllerError.invalidInput("answer_revisions") }
            let answer = WorkroomAnswer(questionID: id, revision: question.answerRevision + 1, person: person,
                                        answers: answers, comment: comment, at: Self.now())
            try insert("workroomAnswer", "\(id)/\(answer.revision)", parent: id.description, value: answer)
            question.answerRevision = answer.revision
            question.state = .answered
            try saveQuestion(question)
            try settleQuestionMail(question)
            try clearReply(id)
            let personRecord = try workroomPerson(person)
            try replyAsPerson(personRecord, question: question, text: answerSummary(question, answer: answer, name: personRecord.name))
            try event("workroom.answered", id.description)
            return WorkroomParticipantReceipt(question: question, notified: question.asker)
        }
    }

    /// The person writes to the agent in the question's conversation: a request for
    /// clarification, extra facts, or a reply to the agent's message. The question's state is
    /// unchanged. Stored with the v12 kind `clarification`, which every reader decodes.
    public func participantClarify(person: WorkroomPersonID, id: QuestionID, text: String) throws -> WorkroomParticipantReceipt {
        try Limits.text(text, field: "note", maximum: WorkroomLimits.noteBytes)
        return try db.transaction {
            var question = try participantOwned(id, person: person)
            guard question.state == .open || question.state == .answered else { throw ControllerError.conflict }
            _ = try addNote(&question, author: .person, kind: .clarification, text: text)
            try saveQuestion(question)
            try clearReply(id)
            let personRecord = try workroomPerson(person)
            try replyAsPerson(personRecord, question: question, text: Self.clipped("""
                “\(Self.fenced(personRecord.name))” wrote about “\(Self.fenced(question.draft.title))” \
                (question \(id), \(question.state == .open ? "not answered yet" : "answered")):
                \(text)
                Reply with workroom_respond, action message; they see it in the question's conversation.
                \(Self.answeredHint)
                \(Self.ownerHint)
                """))
            try event("workroom.clarification", id.description)
            return WorkroomParticipantReceipt(question: question, notified: question.asker)
        }
    }

    /// The person writes to whoever owns this Mac instead of the agent: "this is David's call".
    /// Stored in the question's conversation addressed to the owner, so the agent reads it with
    /// the question, but it is not mail: the host announces it on the owner's devices instead.
    /// Only while the question is open or answered, as any message.
    public func participantWriteToOwner(person: WorkroomPersonID, id: QuestionID, text: String) throws -> WorkroomQuestion {
        try Limits.text(text, field: "note", maximum: WorkroomLimits.noteBytes)
        return try db.transaction {
            var question = try participantOwned(id, person: person)
            guard question.state == .open || question.state == .answered else { throw ControllerError.conflict }
            _ = try addNote(&question, author: .person, kind: .clarification, text: text, to: .owner)
            try saveQuestion(question)
            try clearReply(id)
            try event("workroom.owner_message", id.description)
            return question
        }
    }

    /// The agent brings the owner in: the person asked for them, or the decision is theirs. Stored
    /// as the agent's message addressed to the owner, which the person sees in the conversation
    /// but is not told about; the host announces it on the owner's devices. Also on a declined
    /// question, since "ask David instead" is a decline.
    public func agentWriteToOwner(_ id: QuestionID, asker: MailAddress, text: String) throws -> WorkroomQuestion {
        try Limits.text(text, field: "note", maximum: WorkroomLimits.noteBytes)
        return try db.transaction {
            var question = try askedBy(id, asker: asker)
            guard question.state != .withdrawn else { throw ControllerError.conflict }
            _ = try addNote(&question, author: .agent, kind: .response, text: text, to: .owner)
            try saveQuestion(question)
            try event("workroom.owner_message", id.description)
            return question
        }
    }

    /// The person's own words reach the agent as mail; this tells it how to bring the owner in when
    /// they ask for them, however they put it.
    static let ownerHint = """
        If they ask for the user who owns this Mac, by name or role, bring the user in with \
        workroom_respond, action owner.
        """

    /// An answer in words is still an answer: without this, a question the agent had its answer
    /// to stayed open and waiting in the person's inbox while the agent said thank you.
    static let answeredHint = """
        If these words answer the question, record them with workroom_respond, action answered, \
        and the form's values you read from them, instead of a thank-you message.
        """

    /// "I am not the right person" or "I cannot answer this". Closes the question.
    public func participantDecline(person: WorkroomPersonID, id: QuestionID, reason: String) throws -> WorkroomParticipantReceipt {
        try Limits.text(reason, field: "note", maximum: WorkroomLimits.noteBytes)
        return try db.transaction {
            var question = try participantOwned(id, person: person)
            guard question.state == .open else { throw ControllerError.conflict }
            _ = try addNote(&question, author: .person, kind: .decline, text: reason)
            question.state = .declined
            try saveQuestion(question)
            try settleQuestionMail(question)
            try clearReply(id)
            let personRecord = try workroomPerson(person)
            try replyAsPerson(personRecord, question: question, text: Self.clipped("""
                “\(Self.fenced(personRecord.name))” declined “\(Self.fenced(question.draft.title))” (question \(id)):
                \(reason)
                \(Self.ownerHint)
                """))
            try event("workroom.declined", id.description)
            return WorkroomParticipantReceipt(question: question, notified: question.asker)
        }
    }

    // MARK: - Helpers

    static let replyKind = "workroomReply"

    private func markReply(_ question: WorkroomQuestion, text: String) throws {
        try clearReply(question.id)
        let mark = WorkroomReplyMark(question: question.id, preview: Self.clipped(text, to: WorkroomLimits.replyPreviewBytes),
                                     at: Self.now())
        try insert(Self.replyKind, question.id.description, parent: question.person.description, value: mark)
    }

    private func clearReply(_ id: QuestionID) throws {
        try db.run("DELETE FROM record WHERE kind=? AND id=?", [.text(Self.replyKind), .text(id.description)])
    }

    private func hasReplyMark(_ id: QuestionID) throws -> Bool {
        try !db.rows("SELECT 1 FROM record WHERE kind=? AND id=? LIMIT 1",
                     [.text(Self.replyKind), .text(id.description)]).isEmpty
    }

    private func askedBy(_ id: QuestionID, asker: MailAddress) throws -> WorkroomQuestion {
        let question: WorkroomQuestion = try required("workroomAsk", id.description)
        guard question.asker == asker else { throw ControllerError.notFound }
        return question
    }

    private func participantOwned(_ id: QuestionID, person: WorkroomPersonID) throws -> WorkroomQuestion {
        guard let question: WorkroomQuestion = try optional("workroomAsk", id.description), question.person == person,
              try participantMayUse(question.roomID, person: person),
              try workroomPerson(person).state == .active else { throw ControllerError.notFound }
        return question
    }

    private func detail(_ question: WorkroomQuestion) throws -> WorkroomQuestionDetail {
        // Both kinds in one pass, in the order they were stored; each is bounded by its own limit.
        let rows = try db.rows("""
            SELECT kind,payload FROM record WHERE kind IN ('workroomAnswer','workroomNote') AND parent=?
            ORDER BY sequence LIMIT ?
            """, [.text(question.id.description), .integer(Int64(WorkroomLimits.answerRevisions + WorkroomLimits.notes + 2))])
        var answers: [WorkroomAnswer] = []
        var notes: [WorkroomNote] = []
        var timeline: [WorkroomTimelineEntry] = []
        for row in rows {
            if try row.text(0) == "workroomAnswer" {
                timeline.append(.answer(answers.count))
                answers.append(try decode(row.text(1)))
            } else {
                timeline.append(.note(notes.count))
                notes.append(try decode(row.text(1)))
            }
        }
        var detail = WorkroomQuestionDetail(question: question, room: try required("workroom", question.roomID.description),
                                            personName: try workroomPerson(question.person).name, answers: answers, notes: notes)
        detail.timeline = timeline
        return detail
    }

    /// The newest message that can be an answer in words: the owner's comment, or the person's own
    /// message to the agent. Newest first through the conversation, bounded as `detail` is; an
    /// answer the person gave through the form ends the search, since it is newer than any
    /// message before it, while an answer an agent recorded is read past to the words it came from.
    private func answeringMessage(_ question: WorkroomQuestion) throws -> WorkroomNote? {
        let rows = try db.rows("""
            SELECT kind,payload FROM record WHERE kind IN ('workroomAnswer','workroomNote') AND parent=?
            ORDER BY sequence DESC LIMIT ?
            """, [.text(question.id.description), .integer(Int64(WorkroomLimits.answerRevisions + WorkroomLimits.notes + 2))])
        for row in rows {
            if try row.text(0) == "workroomAnswer" {
                let answer: WorkroomAnswer = try decode(row.text(1))
                if answer.recordedBy == nil { return nil }
                continue
            }
            let note: WorkroomNote = try decode(row.text(1))
            switch (note.author, note.kind) {
            case (.owner, .comment): return note
            case (.person, .clarification) where note.to == nil: return note
            default: continue
            }
        }
        return nil
    }

    private func addNote(_ question: inout WorkroomQuestion, author: WorkroomNoteAuthor, kind: WorkroomNoteKind,
                         text: String, name: String? = nil, to: WorkroomNoteAuthor? = nil) throws -> WorkroomNote {
        // A closing note (decline, withdrawal) is always allowed, so a full thread can still end.
        let closing = kind == .decline || kind == .withdrawal
        guard closing || question.noteCount < WorkroomLimits.notes else { throw ControllerError.invalidInput("notes") }
        var note = WorkroomNote(id: UUID(), questionID: question.id, author: author, kind: kind, text: text, at: Self.now())
        note.name = name
        note.to = to
        try insert("workroomNote", note.id.uuidString.lowercased(), parent: question.id.description, value: note)
        question.noteCount += 1
        return note
    }

    private func saveQuestion(_ question: WorkroomQuestion) throws {
        var question = question
        question.updatedAt = Self.now()
        try update("workroomAsk", question.id.description, state: question.state.rawValue, value: question)
        try db.run("UPDATE workroom_ask SET state=? WHERE question=?", [.text(question.state.rawValue), .text(question.id.description)])
    }

    /// The question's mail no longer counts as open in the person's mailbox once it is
    /// answered or closed; nothing reads that mailbox as an inbox.
    private func settleQuestionMail(_ question: WorkroomQuestion) throws {
        let id = question.mailID.uuidString.lowercased()
        guard var message: MailMessage = try optional("mail", id), message.state == .inbox || message.state == .noticed else { return }
        message.state = .acked
        message.ackedAt = Self.now()
        try update("mail", id, state: message.state.rawValue, value: message)
    }

    private func replyAsPerson(_ person: WorkroomPerson, question: WorkroomQuestion, text: String) throws {
        _ = try workroomMail(from: person.mailAddress(host: try host().id), senderName: person.name, to: question.asker,
                             id: UUID(), text: text, replyTo: question.mailID)
    }

    private func answerSummary(_ question: WorkroomQuestion, answer: WorkroomAnswer, name: String) -> String {
        var lines = ["“\(Self.fenced(name))” answered “\(Self.fenced(question.draft.title))” (question \(question.id), revision \(answer.revision))."]
        for field in question.draft.form.fields {
            guard let values = answer.answers.first(where: { $0.field == field.id })?.values, !values.isEmpty else { continue }
            let shown = values.map { value in
                field.options?.first(where: { $0.id == value }).map { "\($0.label) [\($0.id)]" } ?? value
            }.joined(separator: "; ")
            lines.append("- \(field.label): \(Self.clipped(shown, to: 600))")
        }
        if !answer.comment.isEmpty {
            lines.append("Comment: \(Self.clipped(answer.comment, to: 4_000))")
            lines.append(Self.ownerHint)
        }
        lines.append("Read the full record with workroom_questions; ask a follow-up with workroom_respond, action message.")
        return Self.clipped(lines.joined(separator: "\n"))
    }

    /// Mail text is bounded by `Limits.text`'s default; a summary is cut to fit, never refused.
    static func clipped(_ text: String, to maximum: Int = 30_000) -> String {
        guard text.utf8.count > maximum else { return text }
        var result = ""
        for character in text {
            guard result.utf8.count + String(character).utf8.count <= maximum - 3 else { break }
            result.append(character)
        }
        return result + "…"
    }
}
