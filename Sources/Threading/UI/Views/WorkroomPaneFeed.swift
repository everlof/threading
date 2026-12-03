import AppKit
import ThreadingController
import ThreadingRemoteKit

// MARK: - Workroom Pane Feed

/// Reads one chat's Linked Workrooms for its `WorkroomPaneViewController`, and does what the
/// owner asks there.
///
/// The pane's action handler is the only owner of the feed, and the feed holds the pane weakly,
/// so the tab that holds the pane decides how long both live.
///
/// **Bounded before anything is drawn.** The rooms are the chat's ties (the store's first 100)
/// and its repository's newest rooms, shown up to `WorkroomPaneFeedDefaults.rooms`; the chat's
/// questions are read in at most `questionPages` pages, and each room shows its newest
/// `questionsPerRoom`; the people are the ones those rooms are open to and those questions went
/// to; one question's conversation is the detail the store already bounds. Every read is the
/// store actor's; the main actor only turns finished records into words.
@MainActor
final class WorkroomPaneFeed {

    // MARK: - Properties

    let sessionID: SessionID
    private weak var pane: WorkroomPaneViewController?
    private let projects: ProjectStore
    private let appEvents = AppEventObservations()
    private var reading: Task<Void, Never>?
    private var openQuestion: QuestionID?
    /// A comment that could not be stored, said under the composer until the next one is sent or
    /// the question is left.
    private var commentFailure: String?

    // MARK: - Initialization

    /// The pane, with the feed behind it.
    static func makePane(for sessionID: SessionID, projects: ProjectStore = .shared) -> WorkroomPaneViewController {
        let pane = WorkroomPaneViewController()
        let feed = WorkroomPaneFeed(sessionID: sessionID, pane: pane, projects: projects)
        pane.onAction = { feed.perform($0) }
        pane.onRefresh = { [weak feed] in feed?.refresh() }
        // The chat's own renderer, so a question reads here as a reply reads in the chat.
        pane.makeMarkdownView = { MarkdownView(markdown: $0) }
        return pane
    }

    private init(sessionID: SessionID, pane: WorkroomPaneViewController, projects: ProjectStore) {
        self.sessionID = sessionID
        self.pane = pane
        self.projects = projects
        appEvents.observe(WorkroomStatusDidChange.self) { [weak self] _ in self?.refresh() }
        // An invitation accepted on a phone, or a person signed out.
        appEvents.observe(SessionSharingDidChange.self) { [weak self] _ in self?.refresh() }
        appEvents.observe(AppSettingsDidChange.self) { [weak self] change in
            guard change.affects(AppSettingIdentity.workroomsEnabled.rawValue,
                                 AppSettingIdentity.workroomOwnerHandle.rawValue,
                                 AppSettingIdentity.workroomChatMarkStyle.rawValue) else { return }
            self?.refresh()
        }
    }

    // MARK: - Reading

    /// Reads the chat's workrooms again; a read still running is abandoned for this one.
    func refresh() {
        reading?.cancel()
        let chatTitle = projects.session(withID: sessionID)?.displayTitle ?? ""
        guard AppSettings.shared.workroomsEnabled else {
            pane?.apply(WorkroomPanePresentation(chatTitle: chatTitle, notice: .off))
            return
        }
        guard !projects.sessionRunsOnRemoteHost(sessionID), let project = projects.project(forSessionID: sessionID) else {
            pane?.apply(WorkroomPanePresentation(chatTitle: chatTitle, notice: .elsewhere))
            return
        }
        let request = Request(sessionID: sessionID, scope: WorkroomAgentCommandService.scope(for: project),
                              chatTitle: chatTitle, openQuestion: openQuestion, commentFailure: commentFailure,
                              ownerHandle: AppSettings.shared.workroomOwnerHandle)
        reading = Task { [weak self] in
            let presentation = await Self.read(request)
            guard !Task.isCancelled, let self else { return }
            self.pane?.apply(presentation)
        }
    }

    private struct Request {
        let sessionID: SessionID
        let scope: String
        let chatTitle: String
        let openQuestion: QuestionID?
        let commentFailure: String?
        let ownerHandle: String?
    }

    private static func read(_ request: Request) async -> WorkroomPanePresentation {
        var result = WorkroomPanePresentation(chatTitle: request.chatTitle)
        result.markStyle = AppSettings.shared.workroomChatMarkStyle
        do {
            let store = try await MacMailbox.shared.controllerStore()
            let address = try await MacMailbox.shared.address(for: request.sessionID)
            result.chatMark = try await store.workroomChatMark(address).map(WorkroomRemoteBridge.mark)

            // This chat's own rooms first, then its repository's newest that it has not tied.
            var rooms = try await store.workroomTies(address)
            var repository: [LinkedWorkroom] = []
            var after: Int64 = 0
            for _ in 0..<WorkroomPaneFeedDefaults.roomPages {
                let page = try await store.workrooms(scope: request.scope, after: after,
                                                     limit: WorkroomPaneFeedDefaults.pageSize)
                repository += page.items
                guard page.items.count == WorkroomPaneFeedDefaults.pageSize else { break }
                after = page.next
            }
            let tied = Set(rooms.map(\.id))
            rooms += repository.reversed().filter { !tied.contains($0.id) }
            var summaries: [WorkroomSummary] = []
            for room in rooms {
                guard summaries.count < WorkroomPaneFeedDefaults.rooms else { break }
                let summary = try await store.workroomSummary(room.id)
                // A closed room the chat never worked in is history, not something to act on.
                guard summary.publication.state != .closed || tied.contains(room.id) else { continue }
                summaries.append(summary)
            }

            // The chat's questions, oldest first, as the store pages them.
            var asked: [WorkroomQuestion] = []
            after = 0
            for _ in 0..<WorkroomPaneFeedDefaults.questionPages {
                let page = try await store.workroomAsks(asker: address, after: after,
                                                        limit: WorkroomPaneFeedDefaults.pageSize)
                asked += page.items
                guard page.items.count == WorkroomPaneFeedDefaults.pageSize else { break }
                after = page.next
            }
            let seen = try await store.workroomQuestionsSeen(asked.map(\.id)).compactMapValues(date)

            // Everyone the rooms are open to, then anyone else the chat asked.
            var people: [WorkroomPerson] = []
            var known = Set<WorkroomPersonID>()
            for person in summaries.flatMap(\.people) where person.handle != request.ownerHandle {
                if known.insert(person.id).inserted { people.append(person) }
            }
            for question in asked where known.insert(question.person).inserted {
                people.append(try await store.workroomPerson(question.person))
            }
            let names = Dictionary(people.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            let now = Date()
            for person in people {
                let isOwner = person.handle == request.ownerHandle
                let app = RemoteAccessCoordinator.shared.access(forWorkroomPerson: person.id)
                result.people.append(Self.person(
                    id: person.id.description, name: person.name, isOwner: isOwner, app: app,
                    browsers: try await store.workroomDevices(person: person.id),
                    account: try await store.workroomAccountBinding(person.id),
                    reach: RemoteNotificationService.shared.workroomReach(person: person.id),
                    notice: try await store.workroomNotice(person: person.id),
                    reminder: try await store.workroomReminder(person: person.id),
                    waiting: asked.filter { $0.person == person.id && $0.state == .open },
                    now: now
                ))
            }

            let shownRooms = Set(summaries.map(\.room.id))
            for summary in summaries {
                let here = asked.filter { $0.roomID == summary.room.id }
                let told = summary.people.filter {
                    $0.handle != request.ownerHandle
                        && !RemoteAccessCoordinator.shared.workroomAuthorizations(for: $0.id).isEmpty
                }.map(\.name)
                result.rooms.append(Self.room(summary, questions: here, seen: seen, names: names,
                                              ownerHandle: request.ownerHandle, told: told, now: now))
            }
            result.otherQuestions = asked.filter { !shownRooms.contains($0.roomID) }
                .suffix(WorkroomPaneFeedDefaults.questionsPerRoom)
                .map { Self.question($0, seen: seen[$0.id], names: names, manyPeople: true) }

            if let open = request.openQuestion {
                var shown = Self.detail(try await store.workroomQuestionDetail(open), seen: seen[open])
                shown.failure = request.commentFailure
                result.detail = shown
            }
        } catch {
            result.notice = .failure(MacMailbox.describe(error))
        }
        return result
    }

    // MARK: - People

    /// Everything the pane says about one person: whether they are in the app, how they would
    /// hear about a question, what they were told last, and the one thing the owner can do —
    /// invite them, show the invitation again, or remind them of what waits. Settings ▸ Workrooms
    /// says the same badge.
    static func person(id: String, name: String, isOwner: Bool, app: RemoteAccessCoordinator.SessionAccess,
                       browsers: [WorkroomDevice], account: WorkroomAccountBinding?,
                       reach: WorkroomNotificationReach, notice: WorkroomNotice?, reminder: WorkroomReminder?,
                       waiting: [WorkroomQuestion], now: Date = Date()) -> WorkroomPanePresentation.Person {
        typealias Person = WorkroomPanePresentation.Person
        let standing = Self.standing(app: app, browsers: browsers, account: account, isOwner: isOwner, now: now)
        var facts: [WorkroomPanePresentation.Fact] = []
        var hint: String?
        var action: Person.Action?
        switch standing {
        case .owner:
            hint = L10n.string("Your paired iPhone shows every question.")
        case .joined(let lastActive):
            facts.append(.init(label: L10n.string("Last active"), value: Self.when(lastActive, now: now)))
            facts.append(Self.notifications(reach))
            if let notice, let at = date(notice.at) {
                facts.append(.init(label: L10n.string("Last notice"), value: Self.when(at, now: now),
                                   detail: L10n.format("“%@”", notice.title)))
            }
            if !waiting.isEmpty {
                let reminded = reminder.flatMap { date($0.at) }
                    .flatMap { now.timeIntervalSince($0) < WorkroomLimits.reminderInterval ? $0 : nil }
                action = .remind(enabled: reminded == nil)
                if let reminded {
                    hint = L10n.format("Reminded %@.", Self.when(reminded, now: now))
                } else if let asked = waiting.compactMap({ date($0.askedAt) }).min(), lastActive < asked {
                    hint = L10n.string("Has not opened the app since these questions were asked.")
                }
            }
        case .signedIn:
            hint = L10n.string("Sees the questions as soon as Threading opens on one of their devices.")
        case .invited(let until):
            facts.append(.init(label: L10n.string("Valid until"), value: Self.when(until, now: now)))
            action = .showInvitation
        case .browser(let lastActive, let count):
            facts.append(.init(label: L10n.string("Last active"), value: Self.when(lastActive, now: now)))
            facts.append(.init(label: L10n.string("Browsers"), value: String(count)))
            facts.append(.init(label: L10n.string("Notifications"),
                               value: L10n.string("None, a browser cannot receive them"), caution: true))
            action = .invite
        case .notJoined:
            hint = L10n.string("No questions or notifications reach them before they join the app.")
            action = .invite
        }
        return Person(id: id, name: name, badge: standing.badge, facts: facts, hint: hint, action: action)
    }

    /// Where a person stands with this Mac: the app first, since that is where they are told
    /// about a question, then the account they signed in with or the invitation they have not
    /// yet signed in to accept, then an unused single-device invitation, then a browser.
    enum Standing: Equatable {
        case owner
        case joined(lastActive: Date)
        case signedIn
        case invited(until: Date)
        case browser(lastActive: Date, count: Int)
        case notJoined

        var badge: WorkroomPanePresentation.Badge {
            switch self {
            case .owner: return .init(text: L10n.string("You"), tone: .neutral)
            case .joined: return .init(text: L10n.string("Joined"), tone: .positive)
            case .signedIn: return .init(text: L10n.string("Signed in"), tone: .caution)
            case .invited: return .init(text: L10n.string("Invited"), tone: .caution)
            case .browser: return .init(text: L10n.string("Browser"), tone: .neutral)
            case .notJoined: return .init(text: L10n.string("Not joined"), tone: .caution)
            }
        }
    }

    static func standing(app: RemoteAccessCoordinator.SessionAccess, browsers: [WorkroomDevice],
                         account: WorkroomAccountBinding?, isOwner: Bool, now: Date = Date()) -> Standing {
        if isOwner { return .owner }
        if let seen = app.members.map({ $0.lastSeenAt ?? $0.joinedAt }).max() { return .joined(lastActive: seen) }
        if account?.state == .bound { return .signedIn }
        if let expiry = account?.invitationExpiresAt.flatMap(date), expiry > now { return .invited(until: expiry) }
        if let link = app.links.max(by: { $0.expiresAt < $1.expiresAt }) { return .invited(until: link.expiresAt) }
        if let browser = browsers.compactMap({ date($0.lastSeenAt) }).max() {
            return .browser(lastActive: browser, count: browsers.count)
        }
        return .notJoined
    }

    /// How their phone would hear a question now, from what its registration chose.
    static func notifications(_ reach: WorkroomNotificationReach) -> WorkroomPanePresentation.Fact {
        let label = L10n.string("Notifications")
        if reach.devices == 0 { return .init(label: label, value: L10n.string("Off"), caution: true) }
        if reach.pushable == 0 {
            return .init(label: label, value: L10n.string("Only while the app is open"), caution: true)
        }
        if reach.silenced.contains(.question) {
            return .init(label: label, value: L10n.string("Off for new questions"), caution: true)
        }
        let value = reach.devices == 1 ? L10n.string("On") : L10n.format("On, %d devices", reach.devices)
        guard !reach.silenced.isEmpty else { return .init(label: label, value: value) }
        let kinds = ListFormatter.localizedString(byJoining: reach.silenced.map(Self.newsName))
        return .init(label: label, value: value, detail: L10n.format("Not for %@", kinds))
    }

    private static func newsName(_ news: RemoteWorkroomNotificationEvent) -> String {
        switch news {
        case .question: return L10n.string("new questions")
        case .message: return L10n.string("messages")
        case .change: return L10n.string("changed questions")
        case .closure: return L10n.string("withdrawn questions and closed rooms")
        case .reminder: return L10n.string("reminders")
        case .unknown(let raw): return raw
        }
    }

    // MARK: - Rooms

    /// One room as this chat sees it: reachable or not and until when, who it is open to, how
    /// many of the chat's questions there are answered and opened, the newest of them, and what
    /// closing it would do.
    static func room(_ summary: WorkroomSummary, questions: [WorkroomQuestion], seen: [QuestionID: Date],
                     names: [WorkroomPersonID: String], ownerHandle: String?, told: [String],
                     now: Date = Date()) -> WorkroomPanePresentation.Room {
        let publication = summary.publication
        let badge: WorkroomPanePresentation.Badge
        var facts: [WorkroomPanePresentation.Fact] = []
        let openTo = summary.people.filter { $0.handle != ownerHandle }.map(\.name)
        if !openTo.isEmpty, publication.state != .private {
            facts.append(.init(label: L10n.string("Open to"), value: ListFormatter.localizedString(byJoining: openTo)))
        }
        switch publication.state {
        case .private:
            badge = .init(text: L10n.string("Not opened"), tone: .caution)
        case .closed:
            badge = .init(text: L10n.string("Closed"), tone: .neutral)
            if let closed = publication.closedAt.flatMap(date) {
                facts.append(.init(label: L10n.string("Closed"), value: Self.when(closed, now: now)))
            }
        case .open:
            if publication.isOpen(at: now) {
                badge = .init(text: L10n.string("Open"), tone: .positive)
                facts.append(.init(label: L10n.string("Closes"),
                                   value: publication.expiresAt.flatMap(date).map { Self.when($0, now: now) }
                                       ?? L10n.string("No end date")))
            } else {
                badge = .init(text: L10n.string("Expired"), tone: .neutral)
                if let expired = publication.expiresAt.flatMap(date) {
                    facts.append(.init(label: L10n.string("Expired"), value: Self.when(expired, now: now)))
                }
            }
        }
        if !questions.isEmpty {
            let answered = questions.filter { $0.state == .answered }.count
            let opened = questions.filter { seen[$0.id] != nil }.count
            facts.append(.init(label: L10n.string("Answered"), value: L10n.format("%d of %d", answered, questions.count)))
            facts.append(.init(label: L10n.string("Opened"), value: L10n.format("%d of %d", opened, questions.count)))
        }
        let manyPeople = Set(questions.map(\.person)).count > 1
        let shown = questions.suffix(WorkroomPaneFeedDefaults.questionsPerRoom)
        var note: String?
        if questions.isEmpty {
            note = publication.state == .private
                ? L10n.string("Nobody sees it until you approve an agent’s request to open it.")
                : L10n.string("No questions from this chat.")
        } else if shown.count < questions.count {
            note = L10n.format("The newest %d of %d questions", shown.count, questions.count)
        }
        return WorkroomPanePresentation.Room(
            id: summary.room.id.description, title: summary.room.title, badge: badge, facts: facts,
            questions: shown.map { question($0, seen: seen[$0.id], names: names, manyPeople: manyPeople) },
            note: note,
            closing: publication.state == .open
                ? closing(summary.room.title, withdraws: summary.openQuestions, told: told) : nil
        )
    }

    /// What the owner is asked before closing a room, in the words of what it does.
    static func closing(_ title: String, withdraws: Int, told: [String]) -> WorkroomPanePresentation.Room.Closing {
        var sentences: [String] = []
        switch withdraws {
        case 0: sentences.append(L10n.string("Nothing in it waits for an answer."))
        case 1: sentences.append(L10n.string("Its one unanswered question is withdrawn."))
        default: sentences.append(L10n.format("Its %d unanswered questions are withdrawn.", withdraws))
        }
        if !told.isEmpty {
            sentences.append(L10n.format("The app tells %@.", ListFormatter.localizedString(byJoining: told)))
        }
        sentences.append(L10n.string("Answers and conversations stay here, and an agent can ask to open the room again."))
        return .init(title: L10n.format("Close “%@”?", title), message: sentences.joined(separator: " "))
    }

    static func question(_ question: WorkroomQuestion, seen: Date?, names: [WorkroomPersonID: String],
                         manyPeople: Bool, now: Date = Date()) -> WorkroomPanePresentation.Question {
        let name = names[question.person] ?? ""
        let detail: String?
        switch (seen, manyPeople) {
        case let (seen?, false): detail = L10n.format("Opened %@", when(seen, now: now))
        case let (seen?, true): detail = L10n.format("%@ opened it %@", name, when(seen, now: now))
        case (nil, true): detail = name.isEmpty ? nil : L10n.format("To %@", name)
        case (nil, false): detail = nil
        }
        return .init(id: question.id.description, title: question.draft.title, badge: stateBadge(question.state),
                     detail: detail)
    }

    /// A question's state once it has moved on from waiting; waiting is where every question
    /// starts, and the room already says how many do.
    static func stateBadge(_ state: WorkroomQuestionState) -> WorkroomPanePresentation.Badge? {
        switch state {
        case .open: return nil
        case .answered: return .init(text: L10n.string("Answered"), tone: .positive)
        case .declined: return .init(text: L10n.string("Declined"), tone: .caution)
        case .withdrawn: return .init(text: L10n.string("Withdrawn"), tone: .neutral)
        }
    }

    // MARK: - Words

    /// One question as the owner reads it — the same projection the owner's phone gets, so the
    /// two cannot disagree about who said what.
    static func detail(_ record: WorkroomQuestionDetail, seen: Date?, now: Date = Date()) -> WorkroomPanePresentation.Detail {
        let question = WorkroomRemoteBridge.project(record, viewer: .owner(canComment: true), next: nil)
        let entries = question.entries.map { entry in
            let heading: String
            switch entry.kind {
            // Whose words the answer is, and that the agent put them on record.
            case .answer where entry.recordedBy == .agent:
                heading = L10n.format("%@ answered in free text, saved by the agent", entry.authorName)
            case .answer:
                heading = (entry.revision ?? 1) > 1
                    ? L10n.format("%@ changed the answer", entry.authorName) : L10n.format("%@ answered", entry.authorName)
            case .decline: heading = L10n.format("%@ declined", entry.authorName)
            case .withdrawal: heading = L10n.format("%@ withdrew the question", entry.authorName)
            // A message the person or the agent wrote to the owner says so, here where the owner reads it.
            default: heading = entry.to == .owner ? L10n.format("%@ to you", entry.authorName) : entry.authorName
            }
            return WorkroomPanePresentation.Entry(
                id: entry.id, heading: heading,
                time: Date(timeIntervalSince1970: entry.at).formatted(date: .abbreviated, time: .shortened),
                lines: entry.shown.map { shownLine(label: $0.label, value: $0.value) },
                text: entry.text,
                isMarkdown: entry.author != .person
            )
        }
        let state = record.question.state
        return WorkroomPanePresentation.Detail(
            id: question.id, title: question.title,
            badge: stateBadge(state) ?? .init(text: L10n.string("Waiting for an answer"), tone: .neutral),
            facts: [
                .init(label: L10n.string("Room"), value: question.roomTitle),
                .init(label: L10n.string("To"), value: question.personName),
                .init(label: L10n.string("Opened"), value: seen.map { when($0, now: now) } ?? L10n.string("Not yet"))
            ],
            prompt: question.prompt, entries: entries,
            commentReaders: question.canMessage
                ? L10n.format("%@ sees your comment, and this chat gets it as mail.", question.personName) : nil,
            failure: nil
        )
    }

    /// A field and what was chosen in it, as one line: "Belopp: 120 kr", but "Stämmer det? Ja" —
    /// a label that already ends on its own punctuation takes no colon after it.
    static func shownLine(label: String, value: String) -> String {
        let separator = label.last.map(WorkroomPaneFeedDefaults.closingPunctuation.contains) == true
            ? WorkroomPaneFeedDefaults.spaceSeparator : WorkroomPaneFeedDefaults.labelSeparator
        return label + separator + value
    }

    /// A moment as a reading: the time alone today, the day and time otherwise.
    static func when(_ date: Date, now: Date = Date()) -> String {
        Calendar.current.isDate(date, inSameDayAs: now)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(date: .abbreviated, time: .shortened)
    }

    private static func date(_ iso: String) -> Date? {
        ISO8601DateFormatter().date(from: iso)
    }

    // MARK: - Actions

    private func perform(_ action: WorkroomPaneAction) {
        switch action {
        case .openQuestion(let id):
            openQuestion = try? QuestionID(id)
            commentFailure = nil
            refresh()
        case .showQuestions:
            openQuestion = nil
            commentFailure = nil
            refresh()
        case .openSettings:
            WorkroomOpeningSheet.revealSettings()
        case .inviteToApp(let id):
            guard let person = try? WorkroomPersonID(id) else { return }
            let name = pane?.presentation.people.first { $0.id == id }?.name ?? ""
            let window = pane?.view.window
            Task { [weak self] in
                await WorkroomAppInvitationAlert.invite(person, name: name, in: window)
                self?.refresh()
            }
        case .remind(let id):
            guard let person = try? WorkroomPersonID(id) else { return }
            Task { [weak self] in
                await WorkroomAppNotifier.remind(person)
                self?.refresh()
            }
        case .closeRoom(let id):
            // As Settings ▸ Workrooms closes a room, once the pane has asked: its open questions
            // are withdrawn, the chats that asked them and the people in it told; answers stay,
            // and an agent can ask to open it again.
            guard let room = try? WorkroomID(id) else { return }
            Task { [weak self] in
                await WorkroomHost.shared.close(room)
                self?.refresh()
            }
        case let .comment(id, text):
            guard let question = try? QuestionID(id) else { return }
            Task { [weak self] in
                do {
                    let store = try await MacMailbox.shared.controllerStore()
                    try await WorkroomRemoteBridge.ownerComment(on: question, text: text, store: store)
                    self?.commentFailure = nil
                    self?.pane?.commentDidSend()
                } catch {
                    self?.commentFailure = L10n.format("The comment was not saved: %@", MacMailbox.describe(error))
                    self?.pane?.commentDidFail()
                }
                self?.refresh()
            }
        }
    }
}

// MARK: - Defaults

enum WorkroomPaneFeedDefaults {
    static let rooms = 6
    static let roomPages = 2
    /// Questions one room card lists, newest kept; its facts count all the chat asked there.
    static let questionsPerRoom = 20
    static let questionPages = 4
    static let pageSize = 50
    static let labelSeparator = ": " // localization-ignore: punctuation between a field and its value
    static let spaceSeparator = " " // localization-ignore: between a question-shaped field and its value
    /// Marks a field label already closes with, in the languages questions are written in.
    static let closingPunctuation: Set<Character> = ["?", ":", "!", ".", "？", "："]
}
