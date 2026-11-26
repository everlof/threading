import Foundation
import ThreadingController
import ThreadingRemoteKit
import ThreadingWorkroomPortal

/// Tells a workroom person's phone what changed for them: a question asked, rewritten or
/// withdrawn, a message from the agent that asked, the owner's comment, a room opened or closed.
///
/// Only a person who accepted an app invitation has a phone to tell, and only about a question
/// in a room open to them — the same visibility the portal and the app apply on every read —
/// except that a closed room is announced, since its questions leave their app with it. Each
/// notice is one kind of news (`RemoteWorkroomNotificationEvent`), and goes only to the devices
/// where the person chose to hear that kind. The words are in the person's language; the badge
/// is everything that waits for them.
///
/// **Questions asked in a row are one notice.** An agent asks a review batch in seconds, and a
/// notice each was six buzzes for six questions, or 211 for a review. The first is told at once;
/// whatever follows within `WorkroomAppNotifierDefaults.burstWindow` is held and told as one
/// ("5 new questions from …"), and the window stays open while a stream continues, so a stream
/// costs one notice a window. Withdrawals are held the same way. What is held lives in memory:
/// a quit inside the window loses the summary, never the questions, which the inbox and the next
/// badge still count.
@MainActor
enum WorkroomAppNotifier {
    enum Moment: Equatable {
        case asked
        case agentMessage(text: String)
        case ownerComment(name: String, text: String)
        /// The agent rewrote a question the person had not answered yet.
        case changed
        /// The agent withdrew a question that was waiting for the person.
        case withdrawn
    }

    /// One question held for a burst's summary: only what the summary says about it.
    private struct Held {
        let id: QuestionID
        let title: String
        let askerName: String
    }

    private enum BurstKind { case asked, withdrawn }

    private struct BurstKey: Hashable {
        let person: WorkroomPersonID
        let kind: BurstKind
    }

    private static var bursts = WorkroomNoticeBursts<BurstKey, Held>()

    // MARK: - Questions

    static func notify(_ moment: Moment, about question: WorkroomQuestion) async {
        let person = question.person
        guard hasApp(person) else { return }
        switch moment {
        case .asked: return await hold(.asked, question)
        case .withdrawn: return await hold(.withdrawn, question)
        case .agentMessage, .ownerComment, .changed: break
        }
        do {
            let store = try await MacMailbox.shared.controllerStore()
            // Throws not-found for a question the person cannot see yet; it is announced when
            // its room opens instead.
            _ = try await store.participantQuestionVersion(person: person, id: question.id)
            let language = try await store.workroomPerson(person).language
            let title: String
            let body: String
            let news: RemoteWorkroomNotificationEvent
            var writer: Set<String> = []
            switch moment {
            case let .agentMessage(text):
                (title, body, news) = (WorkroomNotificationText.message(from: question.askerName, language: language),
                                       text, .message)
            case let .ownerComment(name, text):
                (title, body, news) = (WorkroomNotificationText.comment(from: name, language: language), text, .message)
                // A membership on a phone paired as the owner's is the owner trying the app as a
                // person: told there, they got their own comment back.
                writer = RemoteAccessCoordinator.shared.ownerDeviceIDs
            case .changed, .asked, .withdrawn:
                (title, body, news) = (WorkroomNotificationText.changed(language: language), question.draft.title, .change)
            }
            await deliver(title: title, body: body, slot: question.id.description, person: person, news: news,
                          sparing: writer, store: store)
        } catch {
            skipped(error)
        }
    }

    // MARK: - Rooms

    /// A room opened to a person: one notice for everything that waits in it, opening their first
    /// question there — or, with nothing asked yet, that the room is theirs now.
    static func roomOpened(_ room: WorkroomID, to person: WorkroomPersonID) async {
        guard hasApp(person) else { return }
        do {
            let store = try await MacMailbox.shared.controllerStore()
            let language = try await store.workroomPerson(person).language
            let linked = try await store.workroom(room)
            let waiting = try await store.openWorkroomQuestionCount(room, person: person)
            if waiting > 0, let first = try await store.firstOpenWorkroomQuestion(room, person: person) {
                await deliver(title: WorkroomNotificationText.waiting(waiting, language: language), body: linked.title,
                              slot: first.description, person: person, news: .question, store: store)
            } else {
                await deliver(title: WorkroomNotificationText.roomOpened(linked.title, language: language),
                              body: linked.purpose.isEmpty ? WorkroomNotificationText.roomOpenedBody(language: language)
                                  : linked.purpose,
                              slot: WorkroomAppNotifierDefaults.roomSlot(room), person: person, news: .question,
                              store: store)
            }
        } catch {
            skipped(error)
        }
    }

    /// A room closed: everyone with a question in it is told, with how many of theirs closing
    /// withdrew, since the room and its questions leave their app.
    static func roomClosed(_ closing: WorkroomClosing) async {
        let room = closing.publication.roomID
        do {
            let store = try await MacMailbox.shared.controllerStore()
            let linked = try await store.workroom(room)
            for person in try await store.workroomQuestionPeople(room) where hasApp(person) {
                let language = try await store.workroomPerson(person).language
                let withdrawn = closing.withdrawn.filter { $0.person == person }.count
                await deliver(title: WorkroomNotificationText.roomClosed(language: language),
                              body: WorkroomNotificationText.roomClosedBody(linked.title, withdrawn: withdrawn,
                                                                            language: language),
                              slot: WorkroomAppNotifierDefaults.roomSlot(room), person: person, news: .closure,
                              store: store)
            }
        } catch {
            skipped(error)
        }
    }

    // MARK: - Reminders

    /// The owner reminds a person of what waits for them — their open questions and unread
    /// messages — opening the first. At most once an hour (`admitWorkroomReminder`); true when it
    /// reached one of their devices.
    @discardableResult
    static func remind(_ person: WorkroomPersonID) async -> Bool {
        guard hasApp(person) else { return false }
        do {
            let store = try await MacMailbox.shared.controllerStore()
            let waiting = try await store.participantWaitingCount(person: person)
            var first = try await store.participantInbox(person: person, filter: .open, limit: 1).items.first
            if first == nil { first = try await store.participantInbox(person: person, filter: .replies, limit: 1).items.first }
            guard waiting > 0, let first, try await store.admitWorkroomReminder(person: person).admitted else { return false }
            let language = try await store.workroomPerson(person).language
            let owner = try await WorkroomRemoteBridge.ownerName(store)
            let devices = await deliver(title: WorkroomNotificationText.reminder(from: owner, language: language),
                                        body: WorkroomNotificationText.waiting(waiting, language: language),
                                        slot: first.question.id.description, person: person, news: .reminder,
                                        store: store)
            NotificationCenter.default.post(WorkroomStatusDidChange())
            return devices > 0
        } catch {
            skipped(error)
            return false
        }
    }

    /// Rooms whose time runs out within a day: each person with questions still open in one is
    /// told once (`admitWorkroomClosingReminder`), opening their first question there. The host
    /// asks on every refresh, at least every five minutes, so the notice comes about a day ahead.
    static func remindRoomsClosingSoon(now: Date = Date()) async {
        do {
            let store = try await MacMailbox.shared.controllerStore()
            for publication in try await store.workroomsClosingSoon(within: WorkroomLimits.closingReminderWindow,
                                                                    now: now) {
                let room = try await store.workroom(publication.roomID)
                for (person, open) in try await store.workroomOpenQuestionPeople(publication.roomID) where hasApp(person) {
                    // Only a question they can still see in the room is worth the reminder.
                    guard let first = try await store.firstOpenWorkroomQuestion(publication.roomID, person: person),
                          (try? await store.participantQuestionVersion(person: person, id: first)) != nil,
                          try await store.admitWorkroomClosingReminder(room: publication.roomID, person: person)
                    else { continue }
                    let language = try await store.workroomPerson(person).language
                    await deliver(title: WorkroomNotificationText.closingSoon(language: language),
                                  body: WorkroomNotificationText.closingSoonBody(room.title, waiting: open,
                                                                                 language: language),
                                  slot: first.description, person: person, news: .reminder, store: store)
                }
            }
        } catch {
            skipped(error)
        }
    }

    // MARK: - Bursts

    /// Tells the first of a run at once and holds the rest for the window's summary.
    private static func hold(_ kind: BurstKind, _ question: WorkroomQuestion) async {
        let key = BurstKey(person: question.person, kind: kind)
        let held = Held(id: question.id, title: question.draft.title, askerName: question.askerName)
        guard bursts.admit(held, for: key) else { return }
        scheduleFlush(key)
        await tell(kind, [held], person: question.person)
    }

    private static func scheduleFlush(_ key: BurstKey) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(WorkroomAppNotifierDefaults.burstWindow))
            guard let held = bursts.flush(key) else { return }
            scheduleFlush(key)
            await tell(key.kind, held, person: key.person)
        }
    }

    /// One notice for one question, or a summary for several.
    private static func tell(_ kind: BurstKind, _ held: [Held], person: WorkroomPersonID) async {
        guard let first = held.first, hasApp(person) else { return }
        do {
            let store = try await MacMailbox.shared.controllerStore()
            if kind == .asked, held.count == 1 {
                // A question asked in a room not open to them is announced when it opens.
                _ = try await store.participantQuestionVersion(person: person, id: first.id)
            }
            let language = try await store.workroomPerson(person).language
            let askers = Set(held.map(\.askerName))
            let title = kind == .asked
                ? WorkroomNotificationText.newQuestions(held.count, from: askers.count == 1 ? first.askerName : nil,
                                                         language: language)
                : WorkroomNotificationText.withdrawn(held.count, language: language)
            await deliver(title: title,
                          body: WorkroomNotificationText.andMore(first.title, more: held.count - 1, language: language),
                          slot: first.id.description, person: person, news: kind == .asked ? .question : .closure,
                          store: store)
        } catch {
            skipped(error)
        }
    }

    // MARK: - Delivery

    private static func hasApp(_ person: WorkroomPersonID) -> Bool {
        !RemoteAccessCoordinator.shared.workroomAuthorizations(for: person).isEmpty
    }

    /// Sends one notice to the person's devices that hear this kind of news, except those of
    /// whoever wrote it, and remembers it for the owner's pane when it reached any. Returns how
    /// many devices it reached.
    @discardableResult
    private static func deliver(title: String, body: String, slot: String, person: WorkroomPersonID,
                                news: RemoteWorkroomNotificationEvent, sparing writer: Set<String> = [],
                                store: ControllerStore) async -> Int {
        let event = RemoteNotificationEventDTO(
            kind: .workroom,
            hostID: RemoteHostIdentity.current.id,
            sessionID: slot,
            title: clipped(title),
            body: clipped(body)
        )
        let badge = (try? await store.participantWaitingCount(person: person)) ?? 0
        let devices = RemoteNotificationService.shared.deliverWorkroom(event, person: person, badge: badge, news: news,
                                                                       sparing: writer)
        guard devices > 0 else { return 0 }
        _ = try? await store.recordWorkroomNotice(person: person, title: event.title, body: event.body, devices: devices)
        NotificationCenter.default.post(WorkroomStatusDidChange())
        return devices
    }

    private static func skipped(_ error: Error) {
        ThreadingLogger.remote.notice(
            "Workroom app notice skipped: \(error.localizedDescription, privacy: .private(mask: .hash))"
        )
    }

    /// Lock-screen copy is one bounded line; the broker refuses an oversized payload.
    static func clipped(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard line.utf8.count > WorkroomAppNotifierDefaults.textBytes else { return line }
        var result = ""
        for character in line {
            guard result.utf8.count + character.utf8.count < WorkroomAppNotifierDefaults.textBytes else { break }
            result.append(character)
        }
        return result + "…"
    }
}

/// Which notices wait for a burst's summary. A value, so the rule is tested without a clock or a
/// phone: the first of a run is told at once (`admit` answers true), what follows within the
/// window is held, and a window that held something stays open for another, so a steady stream
/// is one summary a window; an empty window closes.
struct WorkroomNoticeBursts<Key: Hashable, Item> {
    private var held: [Key: [Item]] = [:]

    /// True for the first of a run, which is told now; false when the item is held.
    mutating func admit(_ item: Item, for key: Key) -> Bool {
        if held[key] != nil {
            held[key]?.append(item)
            return false
        }
        held[key] = []
        return true
    }

    /// The window ended: what was held, to be told as one, or nil when nothing was and the
    /// window closes.
    mutating func flush(_ key: Key) -> [Item]? {
        guard let items = held[key] else { return nil }
        guard !items.isEmpty else {
            held[key] = nil
            return nil
        }
        held[key] = []
        return items
    }
}

/// How a workroom person's devices would hear their news now (`RemoteNotificationService.workroomReach`).
struct WorkroomNotificationReach: Equatable {
    /// Devices registered for workroom notifications.
    let devices: Int
    /// Of those, the ones a push reaches while the app is closed.
    let pushable: Int
    /// Kinds of news every registered device turned off.
    let silenced: [RemoteWorkroomNotificationEvent]
}

enum WorkroomAppNotifierDefaults {
    /// Bytes of a notification's title or body; the whole APNs payload must fit 4 KiB.
    static let textBytes = 300
    /// How long questions asked after a notice are held for one summary notice.
    static let burstWindow: TimeInterval = 60

    /// A notice about a room rather than one question: the phone opens the person's questions.
    /// Not a question id, so an older phone that only knows question ids opens its inbox.
    static func roomSlot(_ room: WorkroomID) -> String {
        roomSlotPrefix + room.description.lowercased()
    }

    static let roomSlotPrefix = "room-" // localization-ignore: notification routing token, not copy
}
