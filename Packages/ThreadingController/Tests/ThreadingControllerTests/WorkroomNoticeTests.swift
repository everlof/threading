import Foundation
import Testing
@testable import ThreadingController

/// What the owner's pane and a person's phone are told about a workroom: the newest notice a
/// person was sent, who a closed room reaches, and which question a room's notice opens.
struct WorkroomNoticeTests {
    private struct Fixture {
        let directory: URL
        let store: ControllerStore
        let session: MailAddress
        let room: LinkedWorkroom
        let person: WorkroomPerson
        let other: WorkroomPerson
    }

    private func fixture() async throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = try ControllerStore(path: directory.appendingPathComponent("controller.db").path)
        let host = try await store.host().id
        let session = MailAddress(host: host, kind: .session, id: UUID())
        _ = try await store.registerMailbox(session, name: "ÅTERVINNING")
        let room = try await store.createWorkroom(id: WorkroomID(), scope: "project-a", title: "Återvunna massor",
                                                  purpose: "En gränslista", createdBy: session)
        let person = try await store.addWorkroomPerson(id: WorkroomPersonID(), handle: "viktor", name: "Viktor",
                                                       language: "sv")
        let other = try await store.addWorkroomPerson(id: WorkroomPersonID(), handle: "anna", name: "Anna",
                                                      language: "sv")
        _ = try await store.openWorkroom(room.id, people: [person.id, other.id], expiresAt: nil)
        return Fixture(directory: directory, store: store, session: session, room: room, person: person, other: other)
    }

    @discardableResult
    private func ask(_ f: Fixture, handle: String = "viktor", title: String) async throws -> WorkroomQuestion {
        try await f.store.askWorkroom(id: QuestionID(), roomID: f.room.id, scope: "project-a", asker: f.session,
                                      personHandle: handle,
                                      draft: WorkroomQuestionDraft(title: title, prompt: "Varför?", language: "sv"),
                                      gitContext: nil)
    }

    @Test func theNewestNoticeReplacesTheOneBefore() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        #expect(try await f.store.workroomNotice(person: f.person.id) == nil)

        _ = try await f.store.recordWorkroomNotice(person: f.person.id, title: "Ny fråga från ÅTERVINNING",
                                                   body: "1. Vad ska listan säga?", devices: 1)
        let newest = try await f.store.recordWorkroomNotice(person: f.person.id, title: "6 frågor väntar på dig",
                                                            body: "Återvunna massor", devices: 2)
        #expect(try await f.store.workroomNotice(person: f.person.id) == newest)
        #expect(newest.devices == 2)
        #expect(try await f.store.workroomNotice(person: f.other.id) == nil, "each person has their own")

        let long = String(repeating: "å", count: 400)
        let clipped = try await f.store.recordWorkroomNotice(person: f.person.id, title: long, body: long, devices: 1)
        #expect(clipped.title.utf8.count <= WorkroomLimits.noticeBytes)
    }

    @Test func aClosedRoomReachesEveryoneWithAQuestionInIt() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        #expect(try await f.store.workroomQuestionPeople(f.room.id).isEmpty)

        try await ask(f, title: "Fråga 1")
        try await ask(f, title: "Fråga 2")
        #expect(try await f.store.workroomQuestionPeople(f.room.id) == [f.person.id],
                "Anna was granted the room but asked nothing, so closing it changes nothing in her app")

        try await ask(f, handle: "anna", title: "Fråga till Anna")
        #expect(Set(try await f.store.workroomQuestionPeople(f.room.id)) == [f.person.id, f.other.id])
    }

    @Test func aRoomsNoticeOpensThePersonsFirstOpenQuestionThere() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        #expect(try await f.store.firstOpenWorkroomQuestion(f.room.id, person: f.person.id) == nil)

        try await ask(f, handle: "anna", title: "Annas fråga")
        let first = try await ask(f, title: "Viktors första")
        try await ask(f, title: "Viktors andra")
        #expect(try await f.store.firstOpenWorkroomQuestion(f.room.id, person: f.person.id) == first.id)

        _ = try await f.store.withdrawWorkroomQuestion(first.id, asker: f.session, reason: "")
        let next = try await f.store.firstOpenWorkroomQuestion(f.room.id, person: f.person.id)
        #expect(next != nil && next != first.id, "a withdrawn question waits on nobody")
    }

    @Test func theFirstOpeningIsKeptAndLaterOpeningsStayReads() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let first = try await ask(f, title: "Fråga 1")
        let second = try await ask(f, title: "Fråga 2")
        #expect(try await f.store.workroomQuestionsSeen([first.id, second.id]).isEmpty)

        _ = try await f.store.participantQuestion(person: f.person.id, id: first.id)
        let seen = try await f.store.workroomQuestionsSeen([first.id, second.id])
        #expect(Array(seen.keys) == [first.id])

        _ = try await f.store.participantQuestion(person: f.person.id, id: first.id)
        #expect(try await f.store.workroomQuestionsSeen([first.id]) == seen, "a second opening keeps the first time")
        await #expect(throws: ControllerError.notFound) {
            try await f.store.participantQuestion(person: f.other.id, id: second.id)
        }
        #expect(try await f.store.workroomQuestionsSeen([second.id]).isEmpty, "someone else's attempt is no opening")
    }

    @Test func theOwnerRemindsAPersonAtMostOnceAnHour() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let now = Date()
        #expect(try await f.store.workroomReminder(person: f.person.id) == nil)

        let first = try await f.store.admitWorkroomReminder(person: f.person.id, now: now)
        #expect(first.admitted)
        let soon = try await f.store.admitWorkroomReminder(person: f.person.id, now: now.addingTimeInterval(600))
        #expect(!soon.admitted)
        #expect(soon.reminder == first.reminder, "the refusal names the reminder that is still fresh")
        #expect(try await f.store.admitWorkroomReminder(person: f.other.id, now: now.addingTimeInterval(600)).admitted)

        let later = try await f.store.admitWorkroomReminder(person: f.person.id,
                                                            now: now.addingTimeInterval(WorkroomLimits.reminderInterval + 1))
        #expect(later.admitted)
        #expect(try await f.store.workroomReminder(person: f.person.id) == later.reminder)
    }

    // MARK: - Chats and their marks

    @Test func aChatIsMarkedTheFirstTimeItAsksAndThePersonsChatsDiffer() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        #expect(try await f.store.workroomChatMark(f.session) == nil)
        try await ask(f, title: "Fråga 1")
        let first = try #require(try await f.store.workroomChatMark(f.session))
        try await ask(f, title: "Fråga 2")
        #expect(try await f.store.workroomChatMark(f.session) == first, "a mark never changes once chosen")

        // Eleven more chats ask Viktor: with twelve colours, no two of his chats share one.
        var colours = [first.colour]
        for index in 0..<11 {
            let other = MailAddress(host: try await f.store.host().id, kind: .session, id: UUID())
            _ = try await f.store.registerMailbox(other, name: "CHATT \(index)")
            _ = try await f.store.askWorkroom(id: QuestionID(), roomID: f.room.id, scope: "project-a", asker: other,
                                              personHandle: "viktor",
                                              draft: WorkroomQuestionDraft(title: "Q", prompt: "?", language: "sv"),
                                              gitContext: nil)
            colours.append(try #require(try await f.store.workroomChatMark(other)).colour)
        }
        #expect(Set(colours).count == WorkroomChatMarkLimits.colours)
        #expect(try await f.store.workroomChatAsker(key: first.key) == f.session)
        #expect(try await f.store.workroomChatAsker(key: "nope") == nil)
        #expect(try await f.store.workroomChatAsker(key: "../etc") == nil)
    }

    @Test func theAgentsSymbolIsOneEmojiOrNothing() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try await ask(f, title: "Fråga 1")
        let marked = try await f.store.setWorkroomChatSymbol(f.session, symbol: "♻️")
        #expect(marked.symbol == "♻️")
        for refused in ["ab", "♻️♻️", "1", "", "x"] {
            await #expect(throws: ControllerError.invalidInput("chat_symbol")) {
                try await f.store.setWorkroomChatSymbol(f.session, symbol: refused)
            }
        }
        #expect(WorkroomChatMark.validSymbol("📦") == "📦")
        #expect(WorkroomChatMark.validSymbol(" 🧪 ") == "🧪")
        #expect(try await f.store.setWorkroomChatSymbol(f.session, symbol: nil).symbol == nil)
    }

    @Test func aPersonsQuestionsAreGroupedByTheChatThatAskedThem() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let other = MailAddress(host: try await f.store.host().id, kind: .session, id: UUID())
        _ = try await f.store.registerMailbox(other, name: "PAKETVAL")
        let first = try await ask(f, title: "Fråga 1")
        try await ask(f, title: "Fråga 2")
        _ = try await f.store.askWorkroom(id: QuestionID(), roomID: f.room.id, scope: "project-a", asker: other,
                                          personHandle: "viktor",
                                          draft: WorkroomQuestionDraft(title: "Paket?", prompt: "?", language: "sv"),
                                          gitContext: nil)
        _ = try await f.store.participantAnswer(person: f.person.id, id: first.id, answers: [], comment: "Ja")

        let chats = try await f.store.participantChats(person: f.person.id)
        #expect(chats.map(\.name) == ["PAKETVAL", "ÅTERVINNING"], "newest activity first among chats that wait")
        let recycling = try #require(chats.first { $0.name == "ÅTERVINNING" })
        #expect(recycling.waiting == 1, "one of its two questions is answered")
        #expect(recycling.rooms.map(\.title) == ["Återvunna massor"])
        #expect(recycling.rooms.first?.purpose == "En gränslista")
        #expect(try await f.store.participantChats(person: f.other.id).isEmpty)

        let only = try await f.store.participantInbox(person: f.person.id, filter: .open, asker: other)
        #expect(only.items.map(\.question.draft.title) == ["Paket?"])
        let all = try await f.store.participantInbox(person: f.person.id, filter: .open)
        #expect(all.items.count == 2)

        _ = try await f.store.closeWorkroom(f.room.id)
        #expect(try await f.store.participantChats(person: f.person.id).isEmpty, "a closed room's chats leave the app")
    }

    @Test func aQuestionKnowsWhereItStandsInItsRoom() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try await ask(f, title: "Fråga 1")
        try await ask(f, handle: "anna", title: "Annas")
        let second = try await ask(f, title: "Fråga 2")
        try await ask(f, title: "Fråga 3")
        let position = try #require(try await f.store.participantQuestionPosition(person: f.person.id, id: second.id))
        #expect(position.index == 2)
        #expect(position.count == 3, "only Viktor's questions count")
        #expect(try await f.store.participantQuestionPosition(person: f.other.id, id: second.id) == nil)
    }

    /// The reads that scan a person's or a room's questions in one query return more rows than a
    /// query may by default, and each names its own bound. A person asked 104 questions saw only
    /// "HTTP 400" where their chats should be (2026-12-09).
    @Test func moreThanAPageOfQuestionsStillListsCountsPlacesAndCloses() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let asked = ControllerDatabase.defaultRowLimit + 1
        var newest: WorkroomQuestion?
        for index in 1...asked { newest = try await ask(f, title: "Fråga \(index)") }
        let last = try #require(newest)

        #expect(try await f.store.participantChats(person: f.person.id).map(\.waiting) == [asked])
        #expect(try await f.store.participantWaitingCount(person: f.person.id) == asked)
        let position = try #require(try await f.store.participantQuestionPosition(person: f.person.id, id: last.id))
        #expect(position.index == asked && position.count == asked)
        #expect(try await f.store.workroomQuestionPeople(f.room.id) == [f.person.id])
        #expect(try await f.store.closeWorkroom(f.room.id).withdrawn.count == asked)
    }

    // MARK: - Rooms about to close

    @Test func aRoomAboutToCloseRemindsEachPersonWithOpenQuestionsOnce() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let now = Date()
        try await ask(f, title: "Fråga 1")
        try await ask(f, title: "Fråga 2")
        #expect(try await f.store.workroomsClosingSoon(within: WorkroomLimits.closingReminderWindow, now: now).isEmpty,
                "a room with no end date never closes on its own")

        _ = try await f.store.openWorkroom(f.room.id, people: [f.person.id, f.other.id],
                                           expiresAt: now.addingTimeInterval(3 * 3_600))
        let closing = try await f.store.workroomsClosingSoon(within: WorkroomLimits.closingReminderWindow, now: now)
        #expect(closing.map(\.roomID) == [f.room.id])
        #expect(try await f.store.workroomsClosingSoon(within: 3_600, now: now).isEmpty, "three hours is not within one")

        let people = try await f.store.workroomOpenQuestionPeople(f.room.id)
        #expect(people.count == 1)
        #expect(people.first?.person == f.person.id)
        #expect(people.first?.open == 2)

        #expect(try await f.store.admitWorkroomClosingReminder(room: f.room.id, person: f.person.id))
        #expect(try await !f.store.admitWorkroomClosingReminder(room: f.room.id, person: f.person.id),
                "the host asks every five minutes; the person hears it once")
        #expect(try await f.store.admitWorkroomClosingReminder(room: f.room.id, person: f.other.id))
    }
}
