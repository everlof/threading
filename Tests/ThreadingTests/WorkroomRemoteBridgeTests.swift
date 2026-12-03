import XCTest
import ThreadingController
import ThreadingRemoteKit
@testable import Threading

/// Linked Workrooms through the remote door: who may ask, which requests parse, what a phone is
/// shown, and that the two vocabularies a form is spoken in stay one vocabulary.
@MainActor
final class WorkroomRemoteBridgeTests: XCTestCase {

    // MARK: - Viewers

    func testOnlyAWorkroomMembershipOrAnOwnerDeviceIsAViewer() {
        let person = WorkroomPersonID()
        let participant = RemoteAuthorization(shareID: "m", capability: .interact, scope: .workroomPerson(person),
                                              principal: .guest)
        XCTAssertEqual(WorkroomRemoteViewer(participant, workroomsEnabled: true), .participant(person))
        let owner = RemoteAuthorization(shareID: "o", capability: .interact, scope: .allSessions)
        XCTAssertEqual(WorkroomRemoteViewer(owner, workroomsEnabled: true), .owner(canComment: true))
        let viewOnlyOwner = RemoteAuthorization(shareID: "v", capability: .view, scope: .allSessions)
        XCTAssertEqual(WorkroomRemoteViewer(viewOnlyOwner, workroomsEnabled: true), .owner(canComment: false))
        let chatGuest = RemoteAuthorization(shareID: "g", capability: .interact, scope: .session(SessionID()))
        XCTAssertNil(WorkroomRemoteViewer(chatGuest, workroomsEnabled: true))
        // Switching Workrooms off closes the routes to everyone, the person included.
        XCTAssertNil(WorkroomRemoteViewer(participant, workroomsEnabled: false))
        XCTAssertNil(WorkroomRemoteViewer(owner, workroomsEnabled: false))
    }

    func testAWorkroomMembershipReachesNoChatAndNoTerminal() {
        let scope = RemoteScope.workroomPerson(WorkroomPersonID())
        XCTAssertFalse(scope.covers(SessionID()))
        XCTAssertFalse(scope.covers(TerminalID()))
        let authorization = RemoteAuthorization(shareID: "m", capability: .interact, scope: scope, principal: .guest)
        XCTAssertFalse(authorization.canManageHost)
        XCTAssertFalse(authorization.canApprovePermissions)
        XCTAssertFalse(authorization.canUseUniversalSearch)
        XCTAssertFalse(authorization.canReadHostUsage)
    }

    // MARK: - Routes

    func testRoutesParseBeforeAnythingIsRead() {
        let question = QuestionID()
        let none: (String) -> String? = { _ in nil }
        XCTAssertEqual(WorkroomRemoteRoute(method: "GET", subpath: RemoteWorkroomPath.inbox, query: none),
                       .inbox(replies: 0, open: 0, recent: 0))
        XCTAssertEqual(WorkroomRemoteRoute(method: "GET", subpath: RemoteWorkroomPath.inbox, query: {
            $0 == RemoteWorkroomPath.Cursor.open.rawValue ? "40" : nil
        }), .inbox(replies: 0, open: 40, recent: 0))
        XCTAssertNil(WorkroomRemoteRoute(method: "GET", subpath: RemoteWorkroomPath.inbox, query: { _ in "-1" }))
        XCTAssertEqual(WorkroomRemoteRoute(method: "GET", subpath: RemoteWorkroomPath.state, query: none), .state())
        // A chat's list names the chat; a session that is not one is no list rather than all of them.
        let chat = SessionID()
        let named: (String) -> String? = { $0 == RemoteWorkroomPath.sessionQuery ? chat.uuidString.lowercased() : nil }
        XCTAssertEqual(WorkroomRemoteRoute(method: "GET", subpath: RemoteWorkroomPath.inbox, query: named),
                       .inbox(replies: 0, open: 0, recent: 0, session: chat))
        XCTAssertEqual(WorkroomRemoteRoute(method: "GET", subpath: RemoteWorkroomPath.state, query: named),
                       .state(session: chat))
        let garbled: (String) -> String? = { $0 == RemoteWorkroomPath.sessionQuery ? "everything" : nil }
        XCTAssertNil(WorkroomRemoteRoute(method: "GET", subpath: RemoteWorkroomPath.inbox, query: garbled))
        XCTAssertNil(WorkroomRemoteRoute(method: "GET", subpath: RemoteWorkroomPath.state, query: garbled))
        // The owner's list asks for what waits first in one spelling only.
        let waiting: (String) -> String? = { $0 == RemoteWorkroomPath.waitingQuery ? RemoteWorkroomPath.waitingValue : nil }
        XCTAssertEqual(WorkroomRemoteRoute(method: "GET", subpath: RemoteWorkroomPath.inbox, query: waiting),
                       .inbox(replies: 0, open: 0, recent: 0, waiting: true))
        XCTAssertNil(WorkroomRemoteRoute(method: "GET", subpath: RemoteWorkroomPath.inbox, query: {
            $0 == RemoteWorkroomPath.waitingQuery ? "yes" : nil
        }))
        XCTAssertEqual(WorkroomRemoteRoute(method: "GET", subpath: "\(RemoteWorkroomPath.question)/\(question)", query: none),
                       .question(question))
        func post(_ action: RemoteWorkroomPath.Action, _ body: some Encodable) -> WorkroomRemoteRoute? {
            WorkroomRemoteRoute(method: "POST", subpath: "\(RemoteWorkroomPath.question)/\(question)/\(action.rawValue)",
                                query: none, body: (try? JSONEncoder().encode(body)) ?? Data())
        }
        let answer = RemoteWorkroomAnswerRequestDTO(
            answers: [RemoteWorkroomFieldAnswerDTO(field: "ok", values: [RemoteWorkroomYesNo.yes.rawValue])], comment: "")
        XCTAssertEqual(post(.answer, answer), .answer(question, answer))
        XCTAssertEqual(post(.message, RemoteWorkroomMessageRequestDTO(text: "Hej")), .message(question, "Hej", toOwner: false))
        XCTAssertEqual(post(.message, RemoteWorkroomMessageRequestDTO(text: "Hej", to: .owner)),
                       .message(question, "Hej", toOwner: true))
        XCTAssertEqual(post(.decline, RemoteWorkroomMessageRequestDTO(text: "Nej")), .decline(question, "Nej"))
        XCTAssertEqual(post(.message, RemoteWorkroomMessageRequestDTO(text: "Hej"))?.isMutation, true)
        // A write whose body is not its request is no request.
        XCTAssertNil(post(.answer, RemoteWorkroomMessageRequestDTO(text: "Hej")))
        // A read is never a write, an unknown action is nothing, and an id is one segment.
        XCTAssertNil(WorkroomRemoteRoute(method: "POST", subpath: RemoteWorkroomPath.inbox, query: none))
        XCTAssertNil(WorkroomRemoteRoute(method: "GET", subpath: "\(RemoteWorkroomPath.question)/\(question)/answer",
                                         query: none))
        XCTAssertNil(WorkroomRemoteRoute(method: "POST", subpath: "\(RemoteWorkroomPath.question)/\(question)/approve",
                                         query: none))
        XCTAssertNil(WorkroomRemoteRoute(method: "GET", subpath: "\(RemoteWorkroomPath.question)/not-an-id", query: none))
        XCTAssertNil(WorkroomRemoteRoute(method: "GET", subpath: "rooms", query: none))
    }

    // MARK: - Projection

    func testAParticipantAnswersAndTheOwnerOnlyComments() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let detail = try await fixture.store.workroomQuestionDetail(fixture.question.id)
        let participant = WorkroomRemoteBridge.project(detail, viewer: .participant(detail.question.person), next: nil)
        XCTAssertTrue(participant.canAnswer && participant.canMessage && participant.canDecline)
        XCTAssertEqual(participant.viewer, .participant)
        let owner = WorkroomRemoteBridge.project(detail, viewer: .owner(canComment: true), next: nil)
        XCTAssertFalse(owner.canAnswer || owner.canDecline)
        XCTAssertTrue(owner.canMessage)
        XCTAssertFalse(WorkroomRemoteBridge.project(detail, viewer: .owner(canComment: false), next: nil).canMessage)
        _ = try await fixture.store.participantDecline(person: fixture.person.id, id: fixture.question.id, reason: "Nej")
        let closed = WorkroomRemoteBridge.project(try await fixture.store.workroomQuestionDetail(fixture.question.id),
                                                  viewer: .participant(detail.question.person), next: nil)
        XCTAssertFalse(closed.canAnswer || closed.canMessage || closed.canDecline)
    }

    func testTheConversationIsInStoredOrderInThePersonsWords() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let (store, session, person, question) = (fixture.store, fixture.session, fixture.person, fixture.question)
        _ = try await store.participantClarify(person: person.id, id: question.id, text: "Alla labb?")
        _ = try await store.respondToWorkroomQuestion(question.id, asker: session, text: "Ja.")
        _ = try await store.participantAnswer(person: person.id, id: question.id,
                                              answers: [WorkroomFieldAnswer(field: "ok", values: [WorkroomYesNo.yes.rawValue])],
                                              comment: "Granska.")
        _ = try await store.ownerCommentOnWorkroomQuestion(question.id, ownerName: "David", text: "Bra.")

        let dto = WorkroomRemoteBridge.project(try await store.workroomQuestionDetail(question.id),
                                               viewer: .participant(person.id), next: nil)
        XCTAssertEqual(dto.entries.map(\.author), [.person, .agent, .person, .owner])
        XCTAssertEqual(dto.entries.map(\.kind), [.message, .message, .answer, .message])
        XCTAssertEqual(dto.entries[2].shown, [RemoteWorkroomShownAnswerDTO(label: "Stämmer det?", value: "Ja")])
        XCTAssertEqual(dto.entries[2].text, "Granska.")
        XCTAssertEqual(dto.entries[3].authorName, "David")
        XCTAssertEqual(dto.latestAnswer, [RemoteWorkroomFieldAnswerDTO(field: "ok", values: ["yes"])])
        let version = try await store.participantQuestionVersion(person: person.id, id: question.id)
        XCTAssertEqual(dto.version, version)
    }

    /// An answer the agent recorded from the owner's comment reads as the owner's wherever it is
    /// projected, and the owner's words do not start the person's own next answer.
    func testAnAnswerRecordedFromTheOwnersCommentIsTheOwners() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let (store, session, person, question) = (fixture.store, fixture.session, fixture.person, fixture.question)
        _ = try await store.ownerCommentOnWorkroomQuestion(question.id, ownerName: "David", text: "Ja, granska.")
        _ = try await store.recordWorkroomAnswer(
            question.id, asker: session,
            answers: [WorkroomFieldAnswer(field: "ok", values: [WorkroomYesNo.yes.rawValue])], message: "")

        let detail = try await store.workroomQuestionDetail(question.id)
        let dto = WorkroomRemoteBridge.project(detail, viewer: .participant(person.id), next: nil)
        XCTAssertEqual(dto.entries.map(\.kind), [.message, .answer])
        XCTAssertEqual(dto.entries.map(\.author), [.owner, .owner])
        XCTAssertEqual(dto.entries.map(\.recordedBy), [nil, .agent])
        XCTAssertEqual(dto.entries[1].authorName, "David")
        XCTAssertEqual(dto.entries[1].text, "Ja, granska.")
        XCTAssertEqual(dto.latestAnswer, [RemoteWorkroomFieldAnswerDTO(field: "ok", values: ["yes"])])
        XCTAssertEqual(dto.latestComment, "", "the owner's words are not the person's comment")
        let pane = WorkroomPaneFeed.detail(detail, seen: nil)
        XCTAssertEqual(pane.entries.last?.heading, L10n.format("%@ answered in free text, saved by the agent", "David"))
    }

    func testAPersonIsOfferedTheOwnerOnlyWhileTheOwnerTakesMessages() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let (store, session, person, question) = (fixture.store, fixture.session, fixture.person, fixture.question)
        _ = try await store.participantWriteToOwner(person: person.id, id: question.id, text: "Ditt beslut?")
        _ = try await store.agentWriteToOwner(question.id, asker: session, text: "Viktor ber dig titta.")
        let detail = try await store.workroomQuestionDetail(question.id)

        let offered = WorkroomRemoteBridge.project(detail, viewer: .participant(person.id), next: nil,
                                                   ownerName: "David", ownerTakesMessages: true)
        XCTAssertEqual(offered.ownerName, "David")
        XCTAssertEqual(offered.entries.map(\.to), [.owner, .owner])
        XCTAssertEqual(offered.entries.map(\.toName), ["David", "David"])
        XCTAssertEqual(offered.entries.map(\.author), [.person, .agent])
        XCTAssertNil(WorkroomRemoteBridge.project(detail, viewer: .participant(person.id), next: nil,
                                                  ownerName: "David", ownerTakesMessages: false).ownerName,
                     "turned off, the phone offers only the agent")
        XCTAssertNil(WorkroomRemoteBridge.project(detail, viewer: .owner(canComment: true), next: nil,
                                                  ownerName: "David", ownerTakesMessages: true).ownerName,
                     "the owner does not write to themself")
        let pane = WorkroomPaneFeed.detail(detail, seen: nil)
        XCTAssertTrue(pane.entries.first?.heading.hasPrefix(L10n.format("%@ to you", person.name)) == true)
    }

    func testAMessageToTheOwnerIsRefusedWhileTheOwnerTakesNone() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let saved = AppSettings.shared.workroomOwnerMessagesEnabled
        defer { AppSettings.shared.workroomOwnerMessagesEnabled = saved }
        let route = WorkroomRemoteRoute.message(fixture.question.id, "Ditt beslut?", toOwner: true)

        AppSettings.shared.workroomOwnerMessagesEnabled = false
        let refused = await WorkroomRemoteBridge.respond(to: route, viewer: .participant(fixture.person.id),
                                                          store: fixture.store)
        XCTAssertEqual(refused.status, 403)
        let untouched = try await fixture.store.workroomQuestionDetail(fixture.question.id).notes
        XCTAssertTrue(untouched.isEmpty)

        // The reply re-reads the question through the portal backend's own store, which a test does
        // not replace, so what is checked is what the write stored.
        AppSettings.shared.workroomOwnerMessagesEnabled = true
        _ = await WorkroomRemoteBridge.respond(to: route, viewer: .participant(fixture.person.id), store: fixture.store)
        let notes = try await fixture.store.workroomQuestionDetail(fixture.question.id).notes
        XCTAssertEqual(notes.map(\.to), [.owner])
    }

    // MARK: - A chat's questions

    func testTheOwnerReadsOneChatsQuestionsAndAParticipantCannotAskForThem() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let other = MailAddress(host: fixture.session.host, kind: .session, id: UUID())
        _ = try await fixture.store.registerMailbox(other, name: "Other chat")
        let room = try await fixture.store.workroom(fixture.question.roomID)
        _ = try await fixture.store.askWorkroom(
            id: QuestionID(), roomID: room.id, scope: "p", asker: other, personHandle: "viktor",
            draft: WorkroomQuestionDraft(title: "Någon annans?", prompt: "Gäller det?", language: "sv",
                                         form: WorkroomForm(fields: [WorkroomField(id: "ok", kind: .yesNo, label: "Ja?")])),
            gitContext: nil)
        let chat = SessionID(fixture.session.id)
        let owner = WorkroomRemoteViewer.owner(canComment: true)

        func inbox(_ session: SessionID?) async throws -> RemoteWorkroomInboxDTO {
            let response = await WorkroomRemoteBridge.respond(
                to: .inbox(replies: 0, open: 0, recent: 0, session: session), viewer: owner, store: fixture.store)
            XCTAssertEqual(response.status, 200)
            return try JSONDecoder().decode(RemoteWorkroomInboxDTO.self, from: response.body)
        }
        let everything = try await inbox(nil)
        XCTAssertEqual(everything.sections.first?.items.count, 2)
        let mine = try await inbox(chat)
        XCTAssertEqual(mine.sections.first?.items.map(\.id), [fixture.question.id.description])
        XCTAssertEqual(mine.sections.first?.items.first?.personName, "Viktor", "whoever it went to")
        let quiet = try await inbox(SessionID())
        XCTAssertEqual(quiet.sections.first?.items, [], "a chat that asked nothing has an empty list")

        let state = await WorkroomRemoteBridge.respond(to: .state(session: chat), viewer: owner, store: fixture.store)
        XCTAssertEqual(try JSONDecoder().decode(RemoteWorkroomStateDTO.self, from: state.body).version, mine.state.version)
        XCTAssertNotEqual(mine.state.version, everything.state.version)

        let participant = WorkroomRemoteViewer.participant(fixture.person.id)
        for route in [WorkroomRemoteRoute.inbox(replies: 0, open: 0, recent: 0, session: chat), .state(session: chat)] {
            let refused = await WorkroomRemoteBridge.respond(to: route, viewer: participant, store: fixture.store)
            XCTAssertEqual(refused.status, 404, "\(route)")
        }
    }

    // MARK: - What waits, by person

    /// The owner's list could mix questions to two people with the recipient said only on the
    /// first row of a run. Asked for it, the Mac puts what waits first, person by person, and
    /// every other question once below — and the poll's fingerprint is the list's either way.
    func testTheOwnerSeesWhatWaitsFirstByPersonWithTheSameFingerprintEitherWay() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let store = fixture.store
        let room = fixture.question.roomID
        let owner = WorkroomRemoteViewer.owner(canComment: true)
        let tester = try await store.addWorkroomPerson(id: WorkroomPersonID(), handle: "david-test", name: "David (test)",
                                                       language: "sv")
        _ = try await store.openWorkroom(room, people: [tester.id], expiresAt: nil)
        func ask(_ title: String, to handle: String) async throws -> WorkroomQuestion {
            try await store.askWorkroom(
                id: QuestionID(), roomID: room, scope: "p", asker: fixture.session, personHandle: handle,
                draft: WorkroomQuestionDraft(title: title, prompt: "Gäller det?", language: "sv",
                                             form: WorkroomForm(fields: [WorkroomField(id: "ok", kind: .yesNo, label: "Ja?")])),
                gitContext: nil)
        }
        let answered = try await ask("Besvarad", to: "viktor")
        _ = try await store.participantAnswer(person: fixture.person.id, id: answered.id,
                                              answers: [WorkroomFieldAnswer(field: "ok", values: [WorkroomYesNo.yes.rawValue])],
                                              comment: "")
        let mine = try await ask("Till mig", to: "david-test")

        func inbox(waiting: Bool) async throws -> RemoteWorkroomInboxDTO {
            let response = await WorkroomRemoteBridge.respond(
                to: .inbox(replies: 0, open: 0, recent: 0, waiting: waiting), viewer: owner, store: store)
            XCTAssertEqual(response.status, 200)
            return try JSONDecoder().decode(RemoteWorkroomInboxDTO.self, from: response.body)
        }
        func polled() async throws -> String {
            let response = await WorkroomRemoteBridge.respond(to: .state(), viewer: owner, store: store)
            return try JSONDecoder().decode(RemoteWorkroomStateDTO.self, from: response.body).version
        }
        let split = try await inbox(waiting: true)
        XCTAssertEqual(split.sections.map(\.kind), [.open, .latest])
        let waiting = try XCTUnwrap(split.sections.first)
        XCTAssertEqual(waiting.groups?.map(\.name), ["David (test)", "Viktor"], "whoever has the newest comes first")
        XCTAssertEqual(waiting.groups?.map(\.shown), [1, 1])
        XCTAssertEqual(waiting.groups?.map(\.waiting), [1, 1])
        XCTAssertEqual(waiting.items.map(\.id), [mine.id.description, fixture.question.id.description])
        XCTAssertEqual(split.sections.last?.items.map(\.id), [answered.id.description], "each question once")

        // Each person has one colour, from the order they were added, on their group, their rows
        // and the question itself; a participant is never sent one.
        let viktors = WorkroomPersonColour.paletteIndex(rank: 0)
        let testers = WorkroomPersonColour.paletteIndex(rank: 1)
        XCTAssertNotEqual(viktors, testers)
        XCTAssertEqual(waiting.groups?.map(\.colour), [testers, viktors])
        XCTAssertEqual(waiting.items.map(\.personColour), [testers, viktors])
        XCTAssertEqual(split.sections.last?.items.map(\.personColour), [viktors])
        let opened = await WorkroomRemoteBridge.respond(to: .question(mine.id), viewer: owner, store: store)
        XCTAssertEqual(try JSONDecoder().decode(RemoteWorkroomQuestionDTO.self, from: opened.body).personColour, testers)
        let detail = try await store.workroomQuestionDetail(mine.id)
        XCTAssertNil(WorkroomRemoteBridge.project(detail, viewer: .participant(tester.id), next: nil,
                                                  personColour: testers).personColour)

        let flat = try await inbox(waiting: false)
        XCTAssertEqual(flat.sections.map(\.kind), [.latest], "an older phone's list is unchanged")
        XCTAssertNil(flat.sections.first?.groups)
        XCTAssertEqual(flat.sections.first?.items.count, 3)
        let version = try await polled()
        XCTAssertEqual(split.state.version, version, "a poll that never matched would reload forever")
        XCTAssertEqual(flat.state.version, version)

        // A question that stops waiting moves the fingerprint, wherever it is in the list.
        _ = try await store.participantDecline(person: tester.id, id: mine.id, reason: "Inte min fråga")
        let moved = try await polled()
        XCTAssertNotEqual(moved, version)
        let declined = try await inbox(waiting: true)
        XCTAssertEqual(declined.sections.first?.groups?.map(\.name), ["Viktor"])

        // A participant's inbox has its own sections and no groups, asked or not.
        let response = await WorkroomRemoteBridge.respond(to: .inbox(replies: 0, open: 0, recent: 0, waiting: true),
                                                          viewer: .participant(fixture.person.id), store: store)
        let theirs = try JSONDecoder().decode(RemoteWorkroomInboxDTO.self, from: response.body)
        XCTAssertEqual(theirs.viewer, .participant)
        XCTAssertTrue(theirs.sections.allSatisfy { $0.groups == nil })
    }

    // MARK: - Checkouts

    /// Every checkout and worktree of a repository reaches the same rooms, so a chat that moves to
    /// another worktree keeps the rooms it created and asked in.
    func testRoomsBelongToTheRepositoryNotTheCheckout() {
        var main = Project(name: "sonda", folderURL: URL(fileURLWithPath: "/repo/sonda"))
        var worktree = Project(name: "sonda-341", folderURL: URL(fileURLWithPath: "/repo/sonda-341"))
        main.lastKnownRepositoryIdentity = "/repo/sonda/.git"
        worktree.lastKnownRepositoryIdentity = "/repo/sonda/.git"
        XCTAssertEqual(WorkroomAgentCommandService.scope(for: main), WorkroomAgentCommandService.scope(for: worktree))
        let folder = Project(name: "notes", folderURL: URL(fileURLWithPath: "/notes"))
        XCTAssertEqual(WorkroomAgentCommandService.scope(for: folder),
                       WorkroomAgentCommandService.legacyScope(for: folder.id))
        XCTAssertNotEqual(WorkroomAgentCommandService.scope(for: folder), WorkroomAgentCommandService.scope(for: main))
    }

    // MARK: - Invitation code

    /// The code carries the app's own invitation, so the camera opens Threading directly; the
    /// copied link stays the web link. Copy Link keeps the sheet up and says it copied.
    func testTheInvitationCodeOpensTheAppAndCopyingKeepsItOpen() throws {
        let payload = "threading://pair#" + String(repeating: "a", count: 64)
        let web = try XCTUnwrap(RemoteInvitationWebLink.url(appPayload: payload, origin: RemoteInvitationWebLink.productionOrigin))
        XCTAssertEqual(WorkroomAppInvitationAlert.scannedPayload(for: web), payload)
        let other = try XCTUnwrap(URL(string: "https://192.168.1.4:8760#token.code"))
        XCTAssertEqual(WorkroomAppInvitationAlert.scannedPayload(for: other), other.absoluteString)

        let alert = WorkroomAppInvitationAlert.makeAlert(web, personName: "Viktor", expiresAt: Date())
        XCTAssertTrue(alert.messageText.contains("Viktor") && alert.informativeText.contains("Viktor"))
        XCTAssertEqual(alert.buttons.count, 2)
        let code = try XCTUnwrap(alert.accessoryView as? ScannableCodeView)
        XCTAssertTrue(code.hasCode)
        let pasteboard = NSPasteboard.general
        let before = code.caption
        XCTAssertEqual(alert.shouldChooseButton?(WorkroomAppInvitationDefaults.copyButtonIndex), false)
        XCTAssertNotEqual(code.caption, before)
        XCTAssertEqual(pasteboard.string(forType: .string)?.hasPrefix(RemoteInvitationWebLink.productionOrigin.absoluteString), true)
        XCTAssertEqual(alert.shouldChooseButton?(0), true)
    }

    /// An invitation through the hosted service is accepted by signing in, so the sheet says so,
    /// and its date is the invitation's seven-day expiry rather than a time later today.
    func testASignInInvitationSaysTheyAcceptBySigningIn() throws {
        let payload = "threading://pair#" + String(repeating: "b", count: 64)
        let web = try XCTUnwrap(RemoteInvitationWebLink.url(appPayload: payload, origin: RemoteInvitationWebLink.productionOrigin))
        let expiry = Date(timeIntervalSince1970: 1_794_604_800)
        let alert = WorkroomAppInvitationAlert.makeAlert(web, personName: "Viktor", expiresAt: expiry, signsIn: true)
        XCTAssertEqual(alert.informativeText, L10n.format(
            "%@ scans the code with their iPhone camera, or taps the link you send, and signs in with Apple to accept. Then they answer in the app on any of their devices, and see only their questions, never anything else on this Mac.",
            "Viktor"))
        let code = try XCTUnwrap(alert.accessoryView as? ScannableCodeView)
        XCTAssertEqual(code.caption, L10n.format("They sign in to accept it, any time until %@.",
                                                 expiry.formatted(date: .abbreviated, time: .shortened)))
        let single = WorkroomAppInvitationAlert.makeAlert(web, personName: "Viktor", expiresAt: expiry)
        XCTAssertNotEqual(single.informativeText, alert.informativeText, "a single-device invitation spoke of signing in")
    }

    // MARK: - One vocabulary

    func testTheWireAndTheFormSpellAnswersTheSameWay() {
        XCTAssertEqual(RemoteWorkroomYesNo.allCases.map(\.rawValue), WorkroomYesNo.allCases.map(\.rawValue))
        XCTAssertEqual(RemoteWorkroomConfirmation.allCases.map(\.rawValue), WorkroomConfirmation.allCases.map(\.rawValue))
        for kind in WorkroomFieldKind.allCases {
            guard case .unknown = RemoteWorkroomFieldKind(rawValue: kind.rawValue) else { continue }
            XCTFail("the wire has no name for the form's \(kind.rawValue)")
        }
        for state in [WorkroomQuestionState.open, .answered, .declined, .withdrawn] {
            guard case .unknown = RemoteWorkroomQuestionState(rawValue: state.rawValue) else { continue }
            XCTFail("the wire has no name for the state \(state.rawValue)")
        }
    }

    func testOnlyABrokerThatKnowsWorkroomsIsSentOne() {
        let current = RemoteNotificationBrokerCompatibility.workroomVersion
        XCTAssertTrue(RemoteNotificationBrokerCompatibility.delivers(.workroom, brokerVersion: current))
        XCTAssertFalse(RemoteNotificationBrokerCompatibility.delivers(.workroom, brokerVersion: current - 1))
        XCTAssertEqual(RemoteNotificationKind.workroom.lifecycle, .independentEvent)
    }

    func testAWorkroomMembershipSurvivesTheShareStore() throws {
        let person = WorkroomPersonID()
        let record = RemoteGuestShareRecord(
            id: "share-w", targetKind: .workroomPerson, sessionID: person.description,
            invitationToken: String(repeating: "c", count: 43), capability: .interact, canApprovePermissions: false,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000), expiresAt: Date(timeIntervalSince1970: 1_700_086_400),
            members: []
        )
        let store = RemoteGuestShareKeychainStore(dataProtection: false, keychain: InMemoryKeychainItemAccess())
        try store.save([record])
        XCTAssertEqual(try store.load(), [record])
    }

    // MARK: - Fixtures

    /// A real store with one open room, one person and one yes/no question to them.
    // MARK: - Ending a person

    func testARemovedPersonIsRefusedWhateverTheirPhoneStillHolds() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let viewer = WorkroomRemoteViewer.participant(fixture.person.id)
        let before = await WorkroomRemoteBridge.respond(to: .inbox(replies: 0, open: 0, recent: 0), viewer: viewer,
                                                        store: fixture.store)
        XCTAssertEqual(before.status, 200)
        let settings = try scratchSettings()
        settings.workroomOwnerHandle = fixture.person.handle
        // The Keychain refused: the membership survives on the phone, and the bridge refuses it.
        var revoked: [WorkroomPersonID] = []
        var withdrawn: [WorkroomPersonID] = []
        let failure = await WorkroomPersonRevocation.remove(
            fixture.person.id, store: fixture.store, settings: settings,
            revokeAppAccess: { revoked.append($0); return false },
            withdrawAccount: { withdrawn.append($0) }
        )
        XCTAssertEqual(failure, .appAccessKept)
        XCTAssertEqual(revoked, [fixture.person.id])
        XCTAssertEqual(withdrawn, [fixture.person.id], "the hosted service was not asked to withdraw them")
        XCTAssertNil(settings.workroomOwnerHandle)
        for route in [WorkroomRemoteRoute.inbox(replies: 0, open: 0, recent: 0), .state(), .question(fixture.question.id)] {
            let after = await WorkroomRemoteBridge.respond(to: route, viewer: viewer, store: fixture.store)
            XCTAssertEqual(after.status, 401, "\(route)")
        }
        let addressable = try await fixture.store.workroomPerson(handle: fixture.person.handle)
        XCTAssertNil(addressable)
    }

    func testSignOutEndsTheUnusedWebLinkAndKeepsThePerson() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let used = try await fixture.store.issueWorkroomInvitation(person: fixture.person.id)
        _ = try await fixture.store.redeemWorkroomInvitation(used.1, deviceLabel: "Safari")
        let pending = try await fixture.store.issueWorkroomInvitation(person: fixture.person.id)
        var revoked = 0
        var withdrawn = 0
        let failure = await WorkroomPersonRevocation.signOut(
            fixture.person.id, store: fixture.store,
            revokeAppAccess: { _ in revoked += 1; return true },
            withdrawAccount: { _ in withdrawn += 1 }
        )
        XCTAssertNil(failure)
        XCTAssertEqual(revoked, 1)
        XCTAssertEqual(withdrawn, 1)
        let browsers = try await fixture.store.workroomDevices(person: fixture.person.id)
        XCTAssertEqual(browsers, [])
        let invitation = try await fixture.store.latestWorkroomInvitation(person: fixture.person.id)
        XCTAssertEqual(invitation?.state, .revoked)
        do {
            _ = try await fixture.store.redeemWorkroomInvitation(pending.1, deviceLabel: "Safari")
            XCTFail("A signed-out person's unused web link still opened")
        } catch ControllerError.notFound {}
        let after = await WorkroomRemoteBridge.respond(to: .state(), viewer: .participant(fixture.person.id),
                                                       store: fixture.store)
        XCTAssertEqual(after.status, 200)
    }

    private func scratchSettings() throws -> AppSettings {
        let suite = "WorkroomRemoteBridgeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return AppSettings(defaults: defaults)
    }

    // MARK: - Chats

    func testAChatKeyIsParsedOrNoRequestAtAll() {
        let key: (String) -> String? = { $0 == RemoteWorkroomPath.chatQuery ? "abc123" : nil }
        XCTAssertEqual(WorkroomRemoteRoute(method: "GET", subpath: RemoteWorkroomPath.inbox, query: key),
                       .inbox(replies: 0, open: 0, recent: 0, chat: "abc123"))
        XCTAssertEqual(WorkroomRemoteRoute(method: "GET", subpath: RemoteWorkroomPath.chats, query: { _ in nil }), .chats)
        for garbled in ["", "../x", "a b", String(repeating: "a", count: 65)] {
            XCTAssertNil(WorkroomRemoteRoute(method: "GET", subpath: RemoteWorkroomPath.inbox, query: {
                $0 == RemoteWorkroomPath.chatQuery ? garbled : nil
            }), garbled)
        }
    }

    /// A participant's root lists the chats that asked them, each with the mark the Mac chose;
    /// one chat's questions come by its key, and a key this Mac never gave out names nothing.
    func testAParticipantSeesTheirQuestionsAsTheChatsThatAskedThem() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let participant = WorkroomRemoteViewer.participant(fixture.person.id)
        let listed = await WorkroomRemoteBridge.respond(to: .chats, viewer: participant, store: fixture.store)
        XCTAssertEqual(listed.status, 200)
        let chats = try JSONDecoder().decode(RemoteWorkroomChatsDTO.self, from: listed.body)
        let chat = try XCTUnwrap(chats.chats.first)
        XCTAssertEqual(chats.chats.count, 1)
        XCTAssertEqual(chat.name, "Ticket sweep")
        XCTAssertEqual(chat.waiting, 1)
        XCTAssertEqual(chat.rooms.map(\.title), ["Sweep"])
        XCTAssertFalse(chat.mark.key.contains(fixture.session.id.uuidString.lowercased()), "the key gives the chat's id away")

        let mine = await WorkroomRemoteBridge.respond(to: .inbox(replies: 0, open: 0, recent: 0, chat: chat.mark.key),
                                                      viewer: participant, store: fixture.store)
        let inbox = try JSONDecoder().decode(RemoteWorkroomInboxDTO.self, from: mine.body)
        let item = try XCTUnwrap(inbox.sections.first { $0.kind == .open }?.items.first)
        XCTAssertEqual(item.id, fixture.question.id.description)
        XCTAssertEqual(item.chat, chat.mark, "a row carries its chat's mark")
        let unknown = await WorkroomRemoteBridge.respond(to: .inbox(replies: 0, open: 0, recent: 0, chat: "deadbeef"),
                                                         viewer: participant, store: fixture.store)
        XCTAssertEqual(unknown.status, 404)

        // A question carries its chat's mark and its room's purpose; where it stands in the room
        // is the participant's alone (`participantQuestionPosition`, tested with the store).
        let owner = WorkroomRemoteViewer.owner(canComment: true)
        let question = await WorkroomRemoteBridge.respond(to: .question(fixture.question.id), viewer: owner,
                                                          store: fixture.store)
        let shown = try JSONDecoder().decode(RemoteWorkroomQuestionDTO.self, from: question.body)
        XCTAssertEqual(shown.chat, chat.mark)
        XCTAssertEqual(shown.roomPurpose, "")
        XCTAssertNil(shown.position)

        // The owner's phone has its own list; a participant's chat key is not its to use.
        for route in [WorkroomRemoteRoute.chats, .inbox(replies: 0, open: 0, recent: 0, chat: chat.mark.key)] {
            let refused = await WorkroomRemoteBridge.respond(to: route, viewer: owner, store: fixture.store)
            XCTAssertEqual(refused.status, 404, "\(route)")
        }
    }

    private struct Fixture {
        let directory: URL
        let store: ControllerStore
        let session: MailAddress
        let person: WorkroomPerson
        let question: WorkroomQuestion

        init() async throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("workroom-remote-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            store = try ControllerStore(path: directory.appendingPathComponent("controller.db").path)
            session = MailAddress(host: try await store.host().id, kind: .session, id: UUID())
            _ = try await store.registerMailbox(session, name: "Ticket sweep")
            let room = try await store.createWorkroom(id: WorkroomID(), scope: "p", title: "Sweep", purpose: "",
                                                      createdBy: session)
            person = try await store.addWorkroomPerson(id: WorkroomPersonID(), handle: "viktor", name: "Viktor",
                                                       language: "sv")
            _ = try await store.openWorkroom(room.id, people: [person.id], expiresAt: nil)
            question = try await store.askWorkroom(
                id: QuestionID(), roomID: room.id, scope: "p", asker: session, personHandle: "viktor",
                draft: WorkroomQuestionDraft(
                    title: "Granska?", prompt: "Bara summan.", language: "sv",
                    form: WorkroomForm(fields: [WorkroomField(id: "ok", kind: .yesNo, label: "Stämmer det?")])
                ),
                gitContext: nil)
        }

        func remove() { try? FileManager.default.removeItem(at: directory) }
    }
}
