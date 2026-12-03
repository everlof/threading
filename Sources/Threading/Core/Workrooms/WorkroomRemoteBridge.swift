import Foundation
import ThreadingController
import ThreadingRemoteKit
import ThreadingWorkroomPortal

/// Who is asking through the remote door, as far as Linked Workrooms is concerned.
///
/// A workroom membership answers as its one person and reaches nothing else. A paired owner
/// device reads every question and may comment; it never answers or declines for a person. Any
/// other authorization — a shared chat, a shared terminal — is not a workroom viewer at all.
enum WorkroomRemoteViewer: Equatable, Sendable {
    case participant(WorkroomPersonID)
    case owner(canComment: Bool)

    @MainActor
    init?(_ authorization: RemoteAuthorization, workroomsEnabled: Bool = AppSettings.shared.workroomsEnabled) {
        guard workroomsEnabled else { return nil }
        if let person = authorization.scope.workroomPerson {
            self = .participant(person)
        } else if authorization.principal == .ownerDevice, authorization.scope == .allSessions {
            self = .owner(canComment: authorization.canManageHost)
        } else {
            return nil
        }
    }

    var wire: RemoteWorkroomViewer {
        switch self {
        case .participant: return .participant
        case .owner: return .owner
        }
    }
}

/// Why an authenticated workroom request is turned away before it is read.
enum RemoteWorkroomRefusal: Error {
    /// The capability was revoked while the request waited for the main actor.
    case revoked
}

/// One `workroom/…` request, parsed — its body decoded too — on the server's queue before
/// anything is read or the main actor is asked. Anything else is a 404.
enum WorkroomRemoteRoute: Equatable, Sendable {
    /// `session`: the owner's list narrowed to the questions that chat asked. `chat`: a
    /// participant's narrowed to one asking chat, by its mark's opaque key. `waiting`: the owner's
    /// list with what waits for an answer first, grouped by person; a participant's ignores it.
    case inbox(replies: Int64, open: Int64, recent: Int64, session: SessionID? = nil, chat: String? = nil,
               waiting: Bool = false)
    /// A participant's questions as the chats that asked them.
    case chats
    case state(session: SessionID? = nil)
    case question(QuestionID)
    case answer(QuestionID, RemoteWorkroomAnswerRequestDTO)
    /// `toOwner`: a participant writes to the Mac's owner instead of the agent that asked.
    case message(QuestionID, String, toOwner: Bool)
    case decline(QuestionID, String)

    /// `subpath` is what follows `/api/workroom/`; `query` reads one query value. A write whose
    /// body does not decode is no request at all.
    init?(method: String, subpath: String, query: (String) -> String?, body: Data = Data()) {
        let parts = subpath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        // Absent is the whole list; present must name a chat, so a typo is not every question.
        var session: SessionID?? {
            guard let raw = query(RemoteWorkroomPath.sessionQuery) else { return .some(nil) }
            return SessionID(uuidString: raw).map { .some($0) }
        }
        switch (method, parts.count) {
        case ("GET", 1) where parts[0] == RemoteWorkroomPath.inbox:
            func cursor(_ key: RemoteWorkroomPath.Cursor) -> Int64? {
                guard let raw = query(key.rawValue), !raw.isEmpty else { return 0 }
                guard let value = Int64(raw), value >= 0 else { return nil }
                return value
            }
            guard let replies = cursor(.replies), let open = cursor(.open), let recent = cursor(.recent),
                  let session else { return nil }
            // A chat key is opaque, but never long or anything but letters and digits.
            let chat = query(RemoteWorkroomPath.chatQuery)
            if let chat, chat.isEmpty || chat.utf8.count > 64
                || !chat.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) { return nil }
            let waiting = query(RemoteWorkroomPath.waitingQuery)
            if let waiting, waiting != RemoteWorkroomPath.waitingValue { return nil }
            self = .inbox(replies: replies, open: open, recent: recent, session: session, chat: chat,
                          waiting: waiting != nil)
        case ("GET", 1) where parts[0] == RemoteWorkroomPath.chats:
            self = .chats
        case ("GET", 1) where parts[0] == RemoteWorkroomPath.state:
            guard let session else { return nil }
            self = .state(session: session)
        case ("GET", 2) where parts[0] == RemoteWorkroomPath.question:
            guard let id = try? QuestionID(parts[1]) else { return nil }
            self = .question(id)
        case ("POST", 3) where parts[0] == RemoteWorkroomPath.question:
            guard let id = try? QuestionID(parts[1]), let action = RemoteWorkroomPath.Action(rawValue: parts[2]) else {
                return nil
            }
            let decoder = JSONDecoder()
            switch action {
            case .answer:
                guard let request = try? decoder.decode(RemoteWorkroomAnswerRequestDTO.self, from: body) else { return nil }
                self = .answer(id, request)
            case .message:
                guard let request = try? decoder.decode(RemoteWorkroomMessageRequestDTO.self, from: body) else { return nil }
                self = .message(id, request.text, toOwner: request.to == .owner)
            case .decline:
                guard let request = try? decoder.decode(RemoteWorkroomMessageRequestDTO.self, from: body) else { return nil }
                self = .decline(id, request.text)
            }
        default:
            return nil
        }
    }

    var isMutation: Bool {
        switch self {
        case .answer, .message, .decline: return true
        case .inbox, .chats, .state, .question: return false
        }
    }
}

/// The Linked Workroom routes of the remote door: the iPhone app's view of the same records the
/// portal serves, through the same participant operations, so an answer from either is the same
/// answer and reaches the asking session the same way.
///
/// Not main-actor: the store is its own actor, and projecting and encoding a question is work for
/// the caller's executor. Only delivery and settings hop to the main actor, briefly.
enum WorkroomRemoteBridge {
    /// `store` is the shared mailbox's unless a test hands one in.
    static func respond(to route: WorkroomRemoteRoute, viewer: WorkroomRemoteViewer,
                        store: ControllerStore? = nil) async -> HTTPResponse {
        do {
            let resolved: ControllerStore
            if let store { resolved = store } else { resolved = try await MacMailbox.shared.controllerStore() }
            let store = resolved
            // A removed person is refused here as well as by the revoked membership, so a grant
            // the Keychain failed to forget still reaches nothing.
            if case let .participant(person) = viewer, try await store.workroomPerson(person).state != .active {
                return RemoteRouter.error(401, "Unauthorized")
            }
            switch (route, viewer) {
            // A participant's list is already one person's; a session's is the owner's view, and
            // a chat key is the participant's.
            case (.inbox(_, _, _, .some, _, _), .participant), (.state(.some), .participant),
                 (.inbox(_, _, _, _, .some, _), .owner), (.chats, .owner):
                return RemoteRouter.error(404, "Not Found")
            case let (.inbox(replies, open, recent, nil, chat, _), .participant(person)):
                var asker: MailAddress?
                if let chat {
                    // A key this Mac never gave out names nothing, rather than every question.
                    guard let named = try await store.workroomChatAsker(key: chat) else { throw ControllerError.notFound }
                    asker = named
                }
                return RemoteRouter.json(try await participantInbox(store, person: person,
                                                                    cursors: (replies, open, recent), asker: asker))
            case let (.inbox(_, _, recent, session, nil, waiting), .owner):
                return RemoteRouter.json(try await ownerInbox(store, before: recent, session: session,
                                                              splitsWaiting: waiting))
            case let (.chats, .participant(person)):
                return RemoteRouter.json(try await participantChats(store, person: person))
            case let (.state(nil), .participant(person)):
                return RemoteRouter.json(try await participantState(store, person: person))
            case let (.state(session), .owner):
                let asker = try await ownerAsker(store, session: session)
                return RemoteRouter.json(try await ownerState(
                    store, asker: asker, waiting: try await store.ownerWaitingWorkroomQuestions(asker: asker)))
            case let (.question(id), _):
                return RemoteRouter.json(try await question(store, id: id, viewer: viewer))
            case (.answer, _), (.message, _), (.decline, _):
                return try await perform(route, viewer: viewer, store: store)
            }
        } catch ControllerError.notFound {
            return RemoteRouter.error(404, "Not Found")
        } catch ControllerError.conflict {
            return RemoteRouter.error(409, "Conflict")
        } catch let ControllerError.invalidInput(field) {
            return RemoteRouter.error(400, "Bad Request", detail: field)
        } catch {
            ThreadingLogger.remote.error(
                "Remote workroom request failed: \(error.localizedDescription, privacy: .private(mask: .hash))"
            )
            return RemoteRouter.error(503, "Service Unavailable")
        }
    }

    // MARK: - Writes

    private static func perform(_ route: WorkroomRemoteRoute, viewer: WorkroomRemoteViewer,
                                store: ControllerStore) async throws -> HTTPResponse {
        let participant = WorkroomPortalBackend()
        let id: QuestionID
        switch (route, viewer) {
        case let (.answer(question, request), .participant(person)):
            id = question
            let detail = try await participant.question(person: person, id: id)
            // The form decides which values count, exactly as the portal's post does: unknown
            // fields are dropped and blank values removed before the store validates the rest.
            let answers = detail.question.draft.form.fields.compactMap { field -> WorkroomFieldAnswer? in
                let values = (request.answers.first { $0.field == field.id }?.values ?? [])
                    .map { field.kind == .longText ? $0 : $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                return values.isEmpty ? nil : WorkroomFieldAnswer(field: field.id, values: values)
            }
            _ = try await participant.answer(person: person, id: id, answers: answers, comment: request.comment)
        case let (.message(question, text, toOwner: true), .participant(person)):
            id = question
            // Offered only while the owner takes messages; a phone that still shows the choice
            // after it was turned off is refused rather than sent to the agent unasked.
            guard await MainActor.run(body: { AppSettings.shared.workroomOwnerMessagesEnabled }) else {
                return RemoteRouter.error(403, "Forbidden")
            }
            let written = try await store.participantWriteToOwner(person: person, id: id, text: text)
            let name = try await store.workroomPerson(person).name
            await MainActor.run {
                NotificationCenter.default.post(WorkroomStatusDidChange())
                WorkroomOwnerNotifier.notify(.personWrote(name), text: text, about: written)
            }
        case let (.message(question, text, toOwner: false), .participant(person)):
            id = question
            _ = try await participant.clarify(person: person, id: id, text: text)
        case let (.decline(question, reason), .participant(person)):
            id = question
            _ = try await participant.decline(person: person, id: id, reason: reason)
        case let (.message(question, text, _), .owner(canComment: true)):
            id = question
            try await ownerComment(on: id, text: text, store: store)
        default:
            // The owner never answers or declines for a person, and a view-only owner device
            // does not comment.
            return RemoteRouter.error(403, "Forbidden")
        }
        return RemoteRouter.json(try await question(store, id: id, viewer: viewer))
    }

    /// The owner's comment on a question, from a paired phone or from the chat's Workroom pane:
    /// stored under the owner's name, delivered to the asking chat as mail, and announced on the
    /// person's phone. One path, so a comment reaches the same three places wherever it was typed.
    static func ownerComment(on id: QuestionID, text: String, store: ControllerStore) async throws {
        let name = try await ownerName(store)
        _ = try await store.ownerCommentOnWorkroomQuestion(id, ownerName: name, text: text)
        let commented = try await store.workroomQuestionDetail(id).question
        await MainActor.run {
            if commented.asker.kind == .session {
                MacMailDelivery.shared.arrived(for: SessionID(commented.asker.id), priority: .normal)
            }
            NotificationCenter.default.post(WorkroomStatusDidChange())
        }
        await WorkroomAppNotifier.notify(.ownerComment(name: name, text: text), about: commented)
    }

    /// The owner's name on a comment: the person chosen for the owner's own questions, else the
    /// macOS account's full name.
    static func ownerName(_ store: ControllerStore) async throws -> String {
        if let handle = await MainActor.run(body: { AppSettings.shared.workroomOwnerHandle }),
           let person = try await store.workroomPerson(handle: handle) {
            return person.name
        }
        let name = NSFullUserName().trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return await MainActor.run { L10n.string("Owner") } }
        return String(name.prefix(128))
    }

    // MARK: - Reads

    private static func participantInbox(_ store: ControllerStore, person: WorkroomPersonID,
                                         cursors: (Int64, Int64, Int64),
                                         asker: MailAddress? = nil) async throws -> RemoteWorkroomInboxDTO {
        let record = try await store.workroomPerson(person)
        let pages: [(RemoteWorkroomSectionKind, WorkroomInboxFilter, Int64)] = [
            (.replies, .replies, cursors.0), (.open, .open, cursors.1), (.recent, .recent, cursors.2)
        ]
        var sections: [RemoteWorkroomSectionDTO] = []
        for (kind, filter, cursor) in pages {
            let page = try await store.participantInbox(person: person, filter: filter, cursor: cursor, asker: asker)
            let marks = try await store.workroomChatMarks(page.items.map(\.question))
            sections.append(RemoteWorkroomSectionDTO(
                kind: kind, items: page.items.map { summary($0.question, roomTitle: $0.roomTitle,
                                                            personName: record.name, unread: $0.reply,
                                                            chat: marks[$0.question.asker].map(mark)) },
                next: page.next, more: page.more
            ))
        }
        return RemoteWorkroomInboxDTO(viewer: .participant, personName: record.name, language: record.language,
                                      sections: sections, state: try await participantState(store, person: person))
    }

    /// The participant's questions as the chats that asked them, with the state the badge reads.
    private static func participantChats(_ store: ControllerStore, person: WorkroomPersonID) async throws
        -> RemoteWorkroomChatsDTO {
        let chats = try await store.participantChats(person: person).map { chat in
            RemoteWorkroomChatDTO(
                mark: mark(chat.mark), name: chat.name,
                rooms: chat.rooms.map { RemoteWorkroomChatRoomDTO(title: $0.title, purpose: $0.purpose,
                                                                   closesAt: $0.expiresAt.map(seconds)) },
                waiting: chat.waiting, unread: chat.unread
            )
        }
        return RemoteWorkroomChatsDTO(chats: chats, state: try await participantState(store, person: person))
    }

    static func mark(_ mark: WorkroomChatMark) -> RemoteWorkroomChatMarkDTO {
        RemoteWorkroomChatMarkDTO(key: mark.key, colour: mark.colour, shape: mark.shape, texture: mark.texture,
                                  symbol: mark.symbol)
    }

    private static func participantState(_ store: ControllerStore, person: WorkroomPersonID) async throws
        -> RemoteWorkroomStateDTO {
        RemoteWorkroomStateDTO(version: try await store.participantInboxVersion(person: person),
                               waiting: try await store.participantWaitingCount(person: person))
    }

    /// Every question on this Mac, or with `session` the ones that chat asked, to whoever. With
    /// `splitsWaiting`, what waits for an answer comes first as the `open` section, grouped by
    /// the person it waits on, and `latest` holds the rest: each question is in one section.
    private static func ownerInbox(_ store: ControllerStore, before cursor: Int64, session: SessionID? = nil,
                                   splitsWaiting: Bool = false) async throws -> RemoteWorkroomInboxDTO {
        let asker = try await ownerAsker(store, session: session)
        let waiting = try await store.ownerWaitingWorkroomQuestions(asker: asker)
        let waitingItems = splitsWaiting ? try await store.ownerWorkroomItems(waiting.shown) : []
        let page = try await store.ownerWorkroomQuestions(before: cursor, asker: asker,
                                                          skipping: splitsWaiting ? Set(waiting.shown) : [])
        let colours = try await personColours(
            store, Set(page.items.map(\.question.person) + (splitsWaiting ? waiting.people.map(\.id) : [])))
        var sections: [RemoteWorkroomSectionDTO] = []
        if splitsWaiting {
            sections.append(RemoteWorkroomSectionDTO(
                kind: .open, items: waitingItems.map { ownerSummary($0, colours: colours) }, next: 0, more: false,
                groups: waiting.people.map {
                    RemoteWorkroomWaitingGroupDTO(name: $0.name, shown: $0.shown.count, waiting: $0.waiting,
                                                  atLeast: !waiting.complete, colour: colours[$0.id])
                }
            ))
        }
        sections.append(RemoteWorkroomSectionDTO(kind: .latest, items: page.items.map { ownerSummary($0, colours: colours) },
                                                 next: page.next, more: page.more))
        return RemoteWorkroomInboxDTO(
            viewer: .owner, personName: nil, language: nil, sections: sections,
            state: try await ownerState(store, asker: asker, waiting: waiting,
                                        newest: cursor == 0 && !splitsWaiting ? page.items : nil)
        )
    }

    /// What the owner's list polls. The fingerprint covers the newest page's identities and page
    /// versions — a question arriving or anything on the first page moving; older pages are read
    /// on demand — and who has what waiting, so a question that stops waiting reloads the list
    /// however far down it is. The inbox and the state compute it alike, split or not, or a poll
    /// would never match what is shown. `waiting` is the whole Mac's count beside Linked
    /// Workroom on the owner's dashboard, bounded by the store (`ownerOpenQuestionCount`).
    /// `newest` is the unskipped first page when the caller already read it.
    private static func ownerState(_ store: ControllerStore, asker: MailAddress?, waiting: WorkroomOwnerWaiting,
                                   newest: [WorkroomOwnerItem]? = nil) async throws -> RemoteWorkroomStateDTO {
        let first: [WorkroomOwnerItem]
        if let newest { first = newest } else { first = try await store.ownerWorkroomQuestions(asker: asker).items }
        let parts = first.map { "\($0.question.id):\($0.question.pageVersion)" }
            + waiting.people.map { "\($0.id):\($0.waiting):\($0.shown.map(\.description).joined(separator: ","))" }
            + [waiting.complete ? "complete" : "partial"]
        return RemoteWorkroomStateDTO(version: fingerprint(parts), waiting: try await store.ownerOpenQuestionCount())
    }

    /// The asking chat's mailbox, for the owner's list of one chat's questions.
    private static func ownerAsker(_ store: ControllerStore, session: SessionID?) async throws -> MailAddress? {
        guard let session else { return nil }
        return MailAddress(host: try await store.host().id, kind: .session, id: session.rawValue)
    }

    private static func ownerSummary(_ item: WorkroomOwnerItem,
                                     colours: [WorkroomPersonID: Int]) -> RemoteWorkroomQuestionSummaryDTO {
        summary(item.question, roomTitle: item.roomTitle, personName: item.personName, unread: nil,
                personColour: colours[item.question.person])
    }

    /// Each person's colour on the owner's devices, from when they were added, so questions to
    /// different people tell apart in one list and the colour never moves.
    private static func personColours(_ store: ControllerStore,
                                      _ people: Set<WorkroomPersonID>) async throws -> [WorkroomPersonID: Int] {
        try await store.workroomPersonRanks(people).mapValues(WorkroomPersonColour.paletteIndex(rank:))
    }

    private static func question(_ store: ControllerStore, id: QuestionID, viewer: WorkroomRemoteViewer) async throws
        -> RemoteWorkroomQuestionDTO {
        let detail: WorkroomQuestionDetail
        let next: QuestionID?
        switch viewer {
        case let .participant(person):
            // Reading it is opening it: the participant's unread mark goes, as in the portal.
            detail = try await WorkroomPortalBackend().question(person: person, id: id)
            next = try await store.participantNextQuestion(person: person, after: id)
        case .owner:
            detail = try await store.workroomQuestionDetail(id)
            next = nil
        }
        let owner = try await ownerName(store)
        let writable = await MainActor.run { AppSettings.shared.workroomOwnerMessagesEnabled }
        var position: (index: Int, count: Int)?
        var colour: Int?
        switch viewer {
        case let .participant(person):
            position = try await store.participantQuestionPosition(person: person, id: id)
        case .owner:
            colour = try await personColours(store, [detail.question.person])[detail.question.person]
        }
        let chat = try await store.workroomChatMarks([detail.question])[detail.question.asker].map(mark)
        return project(detail, viewer: viewer, next: next, ownerName: owner, ownerTakesMessages: writable,
                       chat: chat, position: position, personColour: colour)
    }

    // MARK: - Projection

    /// `ownerName` names the owner on the messages addressed to them; a participant is offered
    /// writing to the owner only while `ownerTakesMessages`.
    static func project(_ detail: WorkroomQuestionDetail, viewer: WorkroomRemoteViewer,
                        next: QuestionID?, ownerName: String? = nil,
                        ownerTakesMessages: Bool = false, chat: RemoteWorkroomChatMarkDTO? = nil,
                        position: (index: Int, count: Int)? = nil, personColour: Int? = nil) -> RemoteWorkroomQuestionDTO {
        let question = detail.question
        let draft = question.draft
        let writable = question.state == .open || question.state == .answered
        let isParticipant: Bool
        let canComment: Bool
        switch viewer {
        case .participant: isParticipant = true; canComment = false
        case let .owner(comment): isParticipant = false; canComment = comment
        }
        let latest = detail.answers.last
        return RemoteWorkroomQuestionDTO(
            id: question.id.description,
            viewer: viewer.wire,
            roomTitle: detail.room.title,
            askerName: question.askerName,
            personName: detail.personName,
            language: draft.language,
            title: draft.title,
            prompt: draft.prompt,
            background: draft.background,
            evidence: draft.evidence.map { RemoteWorkroomEvidenceDTO(label: $0.label, text: $0.text, source: $0.source) },
            fields: draft.form.fields.map(field),
            state: RemoteWorkroomQuestionState(rawValue: question.state.rawValue),
            entries: entries(detail, ownerName: ownerName),
            latestAnswer: (latest?.answers ?? []).map { RemoteWorkroomFieldAnswerDTO(field: $0.field, values: $0.values) },
            // A recorded answer's comment is words from a message, perhaps the owner's: they are
            // not the person's own comment to start their next answer from.
            latestComment: latest?.recordedBy == nil ? latest?.comment ?? "" : "",
            canAnswer: isParticipant && writable,
            canMessage: writable && (isParticipant || canComment),
            canDecline: isParticipant && question.state == .open,
            nextQuestionID: next?.description,
            version: question.pageVersion,
            ownerName: isParticipant && ownerTakesMessages ? ownerName : nil,
            chat: chat,
            roomPurpose: detail.room.purpose,
            position: position?.index,
            positionCount: position?.count,
            personColour: isParticipant ? nil : personColour
        )
    }

    private static func field(_ field: WorkroomField) -> RemoteWorkroomFieldDTO {
        RemoteWorkroomFieldDTO(
            id: field.id, kind: RemoteWorkroomFieldKind(rawValue: field.kind.rawValue), label: field.label,
            help: field.help, required: field.required,
            options: (field.options ?? []).map { RemoteWorkroomOptionDTO(id: $0.id, label: $0.label, consequence: $0.consequence) },
            unit: field.unit, minimum: field.minimum, maximum: field.maximum
        )
    }

    private static func entries(_ detail: WorkroomQuestionDetail, ownerName: String?) -> [RemoteWorkroomEntryDTO] {
        let question = detail.question
        return detail.timeline.compactMap { step in
            switch step {
            case let .answer(index):
                guard detail.answers.indices.contains(index) else { return nil }
                let answer = detail.answers[index]
                let shown = question.draft.form.fields.compactMap { field -> RemoteWorkroomShownAnswerDTO? in
                    guard let values = answer.answers.first(where: { $0.field == field.id })?.values,
                          !values.isEmpty else { return nil }
                    return RemoteWorkroomShownAnswerDTO(
                        label: field.label,
                        value: WorkroomAnswerDisplay.value(field, values: values, language: question.draft.language)
                    )
                }
                // An answer the agent recorded is in the words of whoever wrote them, so it reads
                // as theirs: the owner's comment is the owner's answer, not the person's.
                let writer = answer.from.flatMap { id in detail.notes.first { $0.id == id } }
                let (author, name) = writer.map { Self.speaker(of: $0, in: detail) } ?? (.person, detail.personName)
                return RemoteWorkroomEntryDTO(
                    id: "\(question.id)/\(answer.revision)", kind: .answer, author: author,
                    authorName: name, at: seconds(answer.at), text: answer.comment,
                    shown: shown, revision: answer.revision,
                    recordedBy: answer.recordedBy.map { RemoteWorkroomAuthor(rawValue: $0.rawValue) }
                )
            case let .note(index):
                guard detail.notes.indices.contains(index) else { return nil }
                let note = detail.notes[index]
                let kind: RemoteWorkroomEntryKind
                switch note.kind {
                case .clarification, .response, .comment: kind = .message
                case .decline: kind = .decline
                case .withdrawal: kind = .withdrawal
                }
                let (author, name) = Self.speaker(of: note, in: detail)
                let toOwner = note.to == .owner
                return RemoteWorkroomEntryDTO(
                    id: note.id.uuidString.lowercased(), kind: kind, author: author, authorName: name,
                    at: seconds(note.at), text: note.text, shown: [], revision: nil,
                    to: toOwner ? .owner : nil,
                    toName: toOwner ? ownerName ?? WorkroomRemoteDefaults.ownerFallbackName : nil
                )
            }
        }
    }

    /// Who wrote a note, as the conversation names them.
    private static func speaker(of note: WorkroomNote, in detail: WorkroomQuestionDetail) -> (RemoteWorkroomAuthor, String) {
        switch note.author {
        case .person: return (.person, detail.personName)
        case .agent: return (.agent, detail.question.askerName)
        case .owner: return (.owner, note.name ?? WorkroomRemoteDefaults.ownerFallbackName)
        }
    }

    private static func summary(_ question: WorkroomQuestion, roomTitle: String, personName: String,
                                unread: String?, chat: RemoteWorkroomChatMarkDTO? = nil,
                                personColour: Int? = nil) -> RemoteWorkroomQuestionSummaryDTO {
        RemoteWorkroomQuestionSummaryDTO(
            id: question.id.description, title: question.draft.title, roomTitle: roomTitle,
            askerName: question.askerName, personName: personName,
            state: RemoteWorkroomQuestionState(rawValue: question.state.rawValue),
            unreadPreview: unread, askedAt: seconds(question.askedAt), updatedAt: seconds(question.updatedAt),
            chat: chat, personColour: personColour
        )
    }

    private static func seconds(_ iso: String) -> Double {
        ISO8601DateFormatter().date(from: iso)?.timeIntervalSince1970 ?? 0
    }

    /// FNV-1a over the parts: stable across launches, which `Hasher` is not.
    static func fingerprint(_ parts: [String]) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in parts.joined(separator: "|").utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 36)
    }
}

enum WorkroomRemoteDefaults {
    /// A comment stored without its writer's name, which only an older build could have written.
    static let ownerFallbackName = "Owner" // localization-ignore: a stored record's fallback, not copy
}
