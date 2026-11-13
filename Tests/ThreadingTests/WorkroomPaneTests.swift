import AppKit
import ThreadingController
import ThreadingRemoteKit
import XCTest
@testable import Threading

/// The chat's Workroom pane: what it says, what its controls ask for, what survives a refresh,
/// what it looks like, and the words its feed reads out of real workroom records.
@MainActor
final class WorkroomPaneTests: HostedStoreTestCase {

    private enum Render {
        static var directory: URL {
            if let override = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"], !override.isEmpty {
                return URL(fileURLWithPath: override)
            }
            return URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ThreadingRenders", isDirectory: true)
        }
        /// The display panel's narrowest useful width, beside a chat on a laptop.
        static let narrow: CGFloat = 300
        static let width: CGFloat = 380
        static let height: CGFloat = 560
    }

    /// The windows of this test's panes, kept until the test ends so their layout holds.
    private var windows: [NSWindow] = []

    override func setUp() {
        super.setUp()
        AppThemePalette.set(.system)
    }

    override func tearDown() {
        AppThemePalette.set(.system)
        super.tearDown()
    }

    // MARK: - The overview

    /// The chat's mark stands beside its name once it has asked anyone, drawn as the person's
    /// phone draws it.
    func testTheChatsMarkStandsBesideItsName() throws {
        let (pane, _) = mounted(Self.overview)
        let mark = try XCTUnwrap(pane.view.workroomDescendants(ofType: NSImageView.self)
            .first { $0.accessibilityIdentifier() == WorkroomPaneIdentifiers.mark })
        XCTAssertFalse(mark.isHidden)
        XCTAssertNotNil(mark.image)
        let (unmarked, _) = mounted(WorkroomPanePresentation(chatTitle: "MOMS"))
        XCTAssertTrue(unmarked.view.workroomDescendants(ofType: NSImageView.self)
            .first { $0.accessibilityIdentifier() == WorkroomPaneIdentifiers.mark }?.isHidden == true)
    }

    func testAChatWithoutAWorkroomSaysHowToGetOne() {
        let (pane, _) = mounted(WorkroomPanePresentation(chatTitle: "MOMS"))
        XCTAssertTrue(texts(in: pane).contains { $0.hasPrefix(String(L10n.string(
            "This chat has no workroom yet. Ask the agent to create one, for example “Make a workroom and ask our accountant how VAT is rounded.” Nobody outside this Mac sees anything until you approve opening it."
        ).prefix(20))) })
        XCTAssertTrue(texts(in: pane).contains("MOMS"), "the pane does not say which chat it is about")
    }

    /// Someone already in the app is offered no invitation — the button that only failed — and
    /// a person outside it is; the states are badges, and the one action each is a real button.
    func testOnlyAPersonOutsideTheAppIsInvitedAndOneWithQuestionsWaitingCanBeReminded() throws {
        var actions: [WorkroomPaneAction] = []
        let (pane, _) = mounted(Self.overview)
        pane.onAction = { actions.append($0) }

        let badges = pane.view.workroomDescendants(ofType: ThemedStatusBadge.self).map(\.text)
        XCTAssertTrue(badges.contains(L10n.string("Joined")))
        XCTAssertTrue(badges.contains(L10n.string("Not joined")))
        let buttons = pane.view.workroomDescendants(ofType: ThemedButton.self)
        let invites = buttons.filter { $0.title == L10n.string("Invite to App…") }
        XCTAssertEqual(invites.count, 1, "Viktor is in the app and was offered an invitation anyway, or Anna was not")
        XCTAssertEqual(invites.first?.toolTip, L10n.format("Invite %@ to the Threading app", "Anna"))
        XCTAssertEqual(invites.first?.emphasis, .secondary, "an action has a surface, so it reads as a button")
        let remind = try XCTUnwrap(buttons.first { $0.title == L10n.string("Remind") })
        XCTAssertTrue(texts(in: pane).contains(L10n.string("Has not opened the app since these questions were asked.")))

        XCTAssertTrue(try XCTUnwrap(invites.first).performPrimaryAction())
        XCTAssertTrue(remind.performPrimaryAction())
        let settings = try XCTUnwrap(buttons.first { $0.accessibilityIdentifier() == WorkroomPaneIdentifiers.settings })
        XCTAssertTrue(settings.performPrimaryAction())
        XCTAssertEqual(actions, [.inviteToApp(person: "anna-id"), .remind(person: "viktor-id"), .openSettings])
    }

    /// Closing withdraws what waits and tells the people in the room, so it asks first, saying
    /// so; only an open room offers it.
    func testClosingARoomAsksFirstAndOnlyAnOpenRoomOffersIt() throws {
        var actions: [WorkroomPaneAction] = []
        var asked: [ConfirmationRequest] = []
        var answer = false
        let (pane, _) = mounted(Self.overview)
        pane.onAction = { actions.append($0) }
        pane.confirm = { request in
            asked.append(request)
            return answer
        }

        let closes = pane.view.workroomDescendants(ofType: ThemedButton.self).filter { $0.title == L10n.string("Close Room…") }
        XCTAssertEqual(closes.count, 1, "a closed room offered closing")
        let close = try XCTUnwrap(closes.first)
        XCTAssertTrue(close.performPrimaryAction())
        XCTAssertEqual(actions, [], "the room closed without asking, or after the owner said no")
        XCTAssertEqual(asked.first?.prompt, .closeWorkroom)
        XCTAssertEqual(asked.first?.title, L10n.format("Close “%@”?", "Sonda: beslut"))
        XCTAssertTrue(asked.first?.message.contains(L10n.format("The app tells %@.", "Viktor")) == true)

        answer = true
        XCTAssertTrue(close.performPrimaryAction())
        XCTAssertEqual(actions, [.closeRoom("open-room")])
    }

    func testAQuestionOpensItsConversationAndTheWayBack() throws {
        var actions: [WorkroomPaneAction] = []
        let (pane, _) = mounted(Self.overview)
        pane.onAction = { actions.append($0) }

        let rows = pane.view.workroomDescendants(ofType: SearchResultRowView.self)
        XCTAssertEqual(rows.count, 2, "the room card lists both of its questions")
        let row = try XCTUnwrap(rows.first)
        XCTAssertTrue(row.performPrimaryAction())
        XCTAssertEqual(actions, [.openQuestion("q1")])

        pane.apply(Self.conversation())
        let shown = texts(in: pane)
        XCTAssertTrue(shown.contains("Stämmer det? Ja"), "the answer's choice is missing")
        XCTAssertTrue(shown.contains("Avrunda per rad."), "the answer's comment is missing")
        XCTAssertTrue(shown.contains("Viktor svarade"))
        XCTAssertTrue(shown.contains("7 nov. 2026 14:20"), "who and when are one line, but two labels")
        let back = try XCTUnwrap(pane.view.workroomDescendants(ofType: ThemedButton.self)
            .first { $0.accessibilityIdentifier() == WorkroomPaneIdentifiers.back })
        XCTAssertTrue(back.performPrimaryAction())
        XCTAssertEqual(actions, [.openQuestion("q1"), .showQuestions])
    }

    /// A reading that changed nothing is not drawn again: the rows on screen are the same views,
    /// so a scroll position, a hover and a selection in them survive the refresh.
    func testARefreshThatChangedNothingKeepsTheRows() {
        let (pane, _) = mounted(Self.overview)
        let before = pane.rows.map(ObjectIdentifier.init)
        pane.apply(Self.overview)
        XCTAssertEqual(pane.rows.map(ObjectIdentifier.init), before)
    }

    // MARK: - Commenting

    func testTheCommentBeingWrittenSurvivesANewEntryAndIsSentTrimmed() throws {
        var actions: [WorkroomPaneAction] = []
        let (pane, _) = mounted(Self.conversation())
        pane.onAction = { actions.append($0) }
        let composer = try XCTUnwrap(pane.view.workroomDescendants(ofType: PromptView.self).first)
        composer.stringValue = "Kolla bilagan"

        // Viktor writes while the owner is typing: the conversation grows, the draft stays.
        pane.apply(Self.conversation(extra: true))
        XCTAssertTrue(pane.view.workroomDescendants(ofType: PromptView.self).first === composer)
        XCTAssertEqual(composer.stringValue, "Kolla bilagan")
        XCTAssertTrue(texts(in: pane).contains("En sak till."))

        composer.onSubmit?("  Kolla bilagan \n")
        XCTAssertEqual(actions, [.comment(question: "q1", text: "Kolla bilagan")])
        XCTAssertFalse(composer.isSubmissionEnabled, "a second Return could send it twice")
        pane.commentDidFail()
        XCTAssertEqual(composer.stringValue, "Kolla bilagan", "a failed comment lost what was written")
        XCTAssertTrue(composer.isSubmissionEnabled)
        pane.commentDidSend()
        XCTAssertEqual(composer.stringValue, "")

        // A different question starts with an empty composer.
        composer.stringValue = "Till fel fråga"
        pane.apply(Self.conversation(id: "q2"))
        XCTAssertEqual(composer.stringValue, "")
    }

    func testAQuestionThatTakesNoCommentHasNoComposer() {
        var closed = Self.conversation()
        closed.detail = WorkroomPanePresentation.Detail(
            id: "q1", title: "Hur avrundas momsen?", badge: .init(text: L10n.string("Declined"), tone: .caution),
            facts: [], prompt: "", entries: [], commentReaders: nil)
        let (pane, _) = mounted(closed)
        XCTAssertTrue(pane.view.workroomDescendants(ofType: PromptView.self).isEmpty)
        XCTAssertTrue(texts(in: pane).contains(L10n.string("No answer yet.")))
    }

    // MARK: - Layout and rendering

    /// The verbs stay inside their row in a narrow panel in every stock theme: the words before
    /// them give way first. Measured against the row rather than the pane, because where the
    /// list's own scroller sits is the list's business — a leading legacy scroller moves the
    /// whole document over — and this is about the row not pushing its own buttons out.
    func testTheVerbsFitANarrowPaneInEveryStockTheme() throws {
        for theme in AppThemeLibrary.stock {
            AppThemePalette.set(theme)
            let (pane, _) = mounted(Self.overview, width: Render.narrow)
            AppThemeRefresh.repaint(pane.view)
            pane.view.layoutSubtreeIfNeeded()
            for button in pane.view.workroomDescendants(ofType: ThemedButton.self) {
                let container = pane.rows.first { button.isDescendant(of: $0) } ?? pane.view
                let frame = button.convert(button.bounds, to: container)
                XCTAssertLessThanOrEqual(frame.maxX, container.bounds.width + 0.5, "\(theme.name): \(button.title)")
                XCTAssertGreaterThanOrEqual(frame.minX, -0.5, "\(theme.name): \(button.title)")
                XCTAssertGreaterThanOrEqual(frame.width, button.intrinsicContentSize.width - 0.5,
                                            "\(theme.name): \(button.title) was squeezed")
            }
        }
    }

    func testRendersTheOverviewAndAConversationLightAndDark() throws {
        try FileManager.default.createDirectory(at: Render.directory, withIntermediateDirectories: true)
        for theme in [AppTheme.system, AppThemeStyles.cyberpunk] {
            AppThemePalette.set(theme)
            for (name, presentation) in [("overview", Self.overview), ("conversation", Self.conversation(extra: true))] {
                for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                    let (pane, _) = mounted(presentation)
                    let image = try XCTUnwrap(rendered(pane, appearance: appearance))
                    let url = Render.directory.appendingPathComponent(
                        "workroom-pane-\(name)-\(theme.id.rawValue)-\(appearance == .aqua ? "light" : "dark").png")
                    try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: url)
                }
            }
        }
    }

    /// A pane already on screen follows a theme switch: the same views, drawn in the new roles.
    func testAPaneOnScreenFollowsAThemeSwitch() throws {
        let (pane, _) = mounted(Self.overview)
        let before = try XCTUnwrap(rendered(pane, appearance: .darkAqua)?.representation(using: .png, properties: [:]))
        let rows = pane.rows.map(ObjectIdentifier.init)
        AppThemePalette.set(AppThemeStyles.cyberpunk)
        NotificationCenter.default.post(AppThemeDidChange(themeID: AppThemeStyles.cyberpunk.id))
        AppThemeRefresh.repaint(pane.view)
        let after = try XCTUnwrap(rendered(pane, appearance: .darkAqua)?.representation(using: .png, properties: [:]))
        XCTAssertNotEqual(before, after, "the pane kept the colours it was built in")
        XCTAssertEqual(pane.rows.map(ObjectIdentifier.init), rows, "a theme switch rebuilt the pane")
    }

    // MARK: - The tab

    func testTheTabIsOnePerChatStaysInThePanelAndIsNeverSaved() throws {
        let sessionID = SessionID()
        let panel = DisplayPaneController()
        let first = try XCTUnwrap(panel.activateWorkroom(for: sessionID))
        XCTAssertTrue(panel.activateWorkroom(for: sessionID) === first)
        let tab = try XCTUnwrap(panel.tabs(for: sessionID).first { $0.workroom != nil })
        XCTAssertEqual(panel.tabs(for: sessionID).filter { $0.workroom != nil }.count, 1)
        XCTAssertFalse(tab.canLiveInDetachedWindow)
        XCTAssertEqual(tab.title, L10n.string("Workroom"))

        panel.addContentTab(DisplayContent(body: .html("<p>plan</p>"), title: "Plan", subtitle: ""), for: sessionID)
        let layout = try XCTUnwrap(DisplayPaneStore.shared.loadLayout(for: sessionID))
        XCTAssertEqual(layout.panelTabs.map(\.kind), [.html], "the Workroom tab reached the saved layout")
    }

    func testTheCommandIsInThePlusMenu() {
        let entry = PanelCommands.entries.first { $0.target == .workroom }
        XCTAssertEqual(entry?.id, "panel.workroom")
        XCTAssertTrue(AppCommands.all.contains { $0.id == "panel.workroom" && $0.scope == .session })
    }

    // MARK: - The feed's words

    func testARoomSaysWhetherItIsReachableHowFarItsQuestionsCameAndWhatClosingDoes() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let summary = try await fixture.store.workroomSummary(fixture.room)
        let open = WorkroomPaneFeed.room(summary, questions: [fixture.question], seen: [:], names: [:],
                                         ownerHandle: nil, told: ["Viktor"])
        XCTAssertEqual(open.badge.text, L10n.string("Open"))
        XCTAssertEqual(open.facts.map(\.label), [L10n.string("Open to"), L10n.string("Closes"),
                                                 L10n.string("Answered"), L10n.string("Opened")])
        XCTAssertEqual(open.facts[1].value, L10n.string("No end date"))
        XCTAssertEqual(open.facts[2].value, L10n.format("%d of %d", 0, 1))
        XCTAssertNil(open.questions.first?.badge, "a waiting question repeats what the room already says")
        XCTAssertEqual(open.closing?.message, [L10n.string("Its one unanswered question is withdrawn."),
                                                L10n.format("The app tells %@.", "Viktor"),
                                                L10n.string("Answers and conversations stay here, and an agent can ask to open the room again.")]
            .joined(separator: " "))

        _ = try await fixture.store.closeWorkroom(fixture.room)
        let closed = WorkroomPaneFeed.room(try await fixture.store.workroomSummary(fixture.room), questions: [],
                                           seen: [:], names: [:], ownerHandle: nil, told: [])
        XCTAssertEqual(closed.badge.text, L10n.string("Closed"))
        XCTAssertNil(closed.closing, "a closed room offered closing")
        XCTAssertEqual(closed.note, L10n.string("No questions from this chat."))
    }

    func testAQuestionSaysWhenItWasFirstOpenedAndToWhomWhenTheRoomHasSeveral() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let names = [fixture.person.id: "Viktor"]
        let now = Date()
        let seen = now.addingTimeInterval(-60)
        XCTAssertNil(WorkroomPaneFeed.question(fixture.question, seen: nil, names: names, manyPeople: false).detail)
        XCTAssertEqual(WorkroomPaneFeed.question(fixture.question, seen: seen, names: names, manyPeople: false, now: now).detail,
                       L10n.format("Opened %@", WorkroomPaneFeed.when(seen, now: now)))
        XCTAssertEqual(WorkroomPaneFeed.question(fixture.question, seen: nil, names: names, manyPeople: true).detail,
                       L10n.format("To %@", "Viktor"))
        XCTAssertEqual(WorkroomPaneFeed.question(fixture.question, seen: seen, names: names, manyPeople: true, now: now).detail,
                       L10n.format("%@ opened it %@", "Viktor", WorkroomPaneFeed.when(seen, now: now)))
    }

    func testTheConversationReadsAsTheOwnerSeesIt() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let (store, person, question) = (fixture.store, fixture.person, fixture.question)
        _ = try await store.participantAnswer(person: person.id, id: question.id,
                                              answers: [WorkroomFieldAnswer(field: "ok", values: [WorkroomYesNo.yes.rawValue])],
                                              comment: "Per rad.")
        _ = try await store.ownerCommentOnWorkroomQuestion(question.id, ownerName: "David", text: "Tack.")

        let detail = WorkroomPaneFeed.detail(try await store.workroomQuestionDetail(question.id), seen: nil)
        XCTAssertEqual(detail.id, question.id.description)
        XCTAssertEqual(detail.entries.count, 2)
        XCTAssertEqual(detail.entries[0].heading, L10n.format("%@ answered", "Viktor"))
        XCTAssertFalse(detail.entries[0].time.isEmpty)
        XCTAssertEqual(detail.entries[0].lines, ["Stämmer det? Ja"])
        XCTAssertEqual(WorkroomPaneFeed.shownLine(label: "Belopp", value: "120 kr"), "Belopp: 120 kr")
        XCTAssertEqual(detail.entries[0].text, "Per rad.")
        XCTAssertTrue(detail.entries[1].heading.hasPrefix("David"))
        XCTAssertEqual(detail.commentReaders,
                       L10n.format("%@ sees your comment, and this chat gets it as mail.", "Viktor"))
        XCTAssertEqual(detail.badge.text, L10n.string("Answered"))
        XCTAssertEqual(detail.facts.map(\.value), ["Sonda", "Viktor", L10n.string("Not yet")])
    }

    func testAWithdrawnQuestionTakesNoComment() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let open = WorkroomPaneFeed.detail(try await fixture.store.workroomQuestionDetail(fixture.question.id), seen: nil)
        XCTAssertNotNil(open.commentReaders)
        XCTAssertTrue(open.entries.isEmpty)
        XCTAssertEqual(open.badge.text, L10n.string("Waiting for an answer"))
        _ = try await fixture.store.withdrawWorkroomQuestion(fixture.question.id, asker: fixture.session, reason: "Löst")
        let withdrawn = WorkroomPaneFeed.detail(try await fixture.store.workroomQuestionDetail(fixture.question.id), seen: nil)
        XCTAssertNil(withdrawn.commentReaders, "a withdrawn question still offered a comment")
        XCTAssertEqual(withdrawn.badge.text, L10n.string("Withdrawn"))
    }

    /// Where a person stands decides the badge and the one thing the owner can do: an invitation
    /// only for someone it would help, a reminder only for someone something waits on.
    func testAPersonIsDescribedByWhereTheyStandAndWhatTheOwnerCanDo() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let now = Date()
        let reach = WorkroomNotificationReach(devices: 1, pushable: 1, silenced: [])
        func person(_ app: RemoteAccessCoordinator.SessionAccess, isOwner: Bool = false,
                    reminder: WorkroomReminder? = nil, waiting: [WorkroomQuestion] = []) -> WorkroomPanePresentation.Person {
            WorkroomPaneFeed.person(id: "viktor", name: "Viktor", isOwner: isOwner, app: app, browsers: [], account: nil,
                                    reach: reach, notice: nil, reminder: reminder, waiting: waiting, now: now)
        }
        var app = RemoteAccessCoordinator.SessionAccess()
        let outside = person(app)
        XCTAssertEqual(outside.badge.text, L10n.string("Not joined"))
        XCTAssertEqual(outside.action, .invite)
        XCTAssertEqual(person(app, isOwner: true).badge.text, L10n.string("You"))
        XCTAssertNil(person(app, isOwner: true).action, "the owner was offered an invitation")

        let lastActive = now.addingTimeInterval(-86_400)
        app.members.append(.init(id: "m", displayName: "Viktor", deviceID: "d", capability: .interact,
                                 canApprovePermissions: false, joinedAt: lastActive, lastSeenAt: lastActive))
        let idle = person(app)
        XCTAssertEqual(idle.badge.text, L10n.string("Joined"))
        XCTAssertNil(idle.action, "nothing waits, so there is nothing to invite to or remind about")
        XCTAssertEqual(idle.facts.map(\.label), [L10n.string("Last active"), L10n.string("Notifications")])

        let waiting = person(app, waiting: [fixture.question])
        XCTAssertEqual(waiting.action, .remind(enabled: true))
        XCTAssertEqual(waiting.hint, L10n.string("Has not opened the app since these questions were asked."))

        let reminder = WorkroomReminder(person: fixture.person.id,
                                        at: ISO8601DateFormatter().string(from: now.addingTimeInterval(-60)))
        let reminded = person(app, reminder: reminder, waiting: [fixture.question])
        XCTAssertEqual(reminded.action, .remind(enabled: false), "a second reminder within the hour")
        XCTAssertTrue(reminded.hint?.hasPrefix(String(L10n.format("Reminded %@.", "").prefix(4))) == true)
    }

    func testNotificationsSayWhatTheirPhoneChose() {
        let label = L10n.string("Notifications")
        XCTAssertEqual(WorkroomPaneFeed.notifications(.init(devices: 0, pushable: 0, silenced: [])),
                       .init(label: label, value: L10n.string("Off"), caution: true))
        XCTAssertEqual(WorkroomPaneFeed.notifications(.init(devices: 1, pushable: 0, silenced: [])),
                       .init(label: label, value: L10n.string("Only while the app is open"), caution: true))
        XCTAssertEqual(WorkroomPaneFeed.notifications(.init(devices: 1, pushable: 1, silenced: [.question])),
                       .init(label: label, value: L10n.string("Off for new questions"), caution: true))
        XCTAssertEqual(WorkroomPaneFeed.notifications(.init(devices: 2, pushable: 2, silenced: [])),
                       .init(label: label, value: L10n.format("On, %d devices", 2)))
        let some = WorkroomPaneFeed.notifications(.init(devices: 1, pushable: 1, silenced: [.change]))
        XCTAssertEqual(some.value, L10n.string("On"))
        XCTAssertEqual(some.detail, L10n.format("Not for %@", L10n.string("changed questions")))
    }

    /// Through the hosted service a person is first invited to sign in, then signed in; once a
    /// device of theirs is in the app, that is what is said, as for any membership.
    func testAnAccountInvitationAndItsSignInAreDescribed() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ControllerStore(path: directory.appendingPathComponent("controller.db").path)
        let person = WorkroomPersonID()
        _ = try await store.addWorkroomPerson(id: person, handle: "viktor", name: "Viktor", language: "sv")
        let now = Date()
        let invited = try await store.inviteWorkroomAccount(person, expiresAt: now.addingTimeInterval(3_600))
        let expiry = try XCTUnwrap(invited.invitationExpiresAt.flatMap(ISO8601DateFormatter().date(from:)))
        var app = RemoteAccessCoordinator.SessionAccess()
        XCTAssertEqual(WorkroomPaneFeed.standing(app: app, browsers: [], account: invited, isOwner: false, now: now),
                       .invited(until: expiry))
        XCTAssertEqual(WorkroomPaneFeed.standing(app: app, browsers: [], account: invited, isOwner: false,
                                                 now: now.addingTimeInterval(7_200)),
                       .notJoined, "a lapsed invitation was still described as waiting")

        let bound = try await store.bindWorkroomAccount(person, member: "wm_" + String(repeating: "a", count: 43))
        XCTAssertEqual(WorkroomPaneFeed.standing(app: app, browsers: [], account: bound, isOwner: false), .signedIn)
        let seen = Date(timeIntervalSince1970: 1_794_000_000)
        app.members.append(.init(id: "m", displayName: "Viktor", deviceID: "d", capability: .interact,
                                 canApprovePermissions: false, joinedAt: seen, lastSeenAt: seen))
        XCTAssertEqual(WorkroomPaneFeed.standing(app: app, browsers: [], account: bound, isOwner: false),
                       .joined(lastActive: seen))
    }

    // MARK: - Fixtures

    private static let overview = WorkroomPanePresentation(
        chatTitle: "MOMS",
        chatMark: RemoteWorkroomChatMarkDTO(key: "moms", colour: 4, shape: 0, texture: 1),
        people: [
            .init(id: "viktor-id", name: "Viktor", badge: .init(text: L10n.string("Joined"), tone: .positive),
                  facts: [.init(label: L10n.string("Last active"), value: "11 nov. 2026 21:08"),
                          .init(label: L10n.string("Notifications"), value: L10n.string("On"))],
                  hint: L10n.string("Has not opened the app since these questions were asked."),
                  action: .remind(enabled: true)),
            .init(id: "anna-id", name: "Anna", badge: .init(text: L10n.string("Not joined"), tone: .caution),
                  facts: [], hint: L10n.string("No questions or notifications reach them before they join the app."),
                  action: .invite)
        ],
        rooms: [
            .init(id: "open-room", title: "Sonda: beslut", badge: .init(text: L10n.string("Open"), tone: .positive),
                  facts: [.init(label: L10n.string("Open to"), value: "Viktor"),
                          .init(label: L10n.string("Closes"), value: "28 nov. 2026 08:00"),
                          .init(label: L10n.string("Answered"), value: L10n.format("%d of %d", 1, 2))],
                  questions: [
                    .init(id: "q1", title: "Hur avrundas momsen?", badge: .init(text: L10n.string("Answered"), tone: .positive),
                          detail: L10n.format("Opened %@", "7 nov. 2026 14:02")),
                    .init(id: "q2", title: "Gäller det kvitton?", badge: nil, detail: nil)
                  ],
                  note: nil,
                  closing: WorkroomPaneFeed.closing("Sonda: beslut", withdraws: 1, told: ["Viktor"])),
            .init(id: "closed-room", title: "Gamla frågor", badge: .init(text: L10n.string("Closed"), tone: .neutral),
                  facts: [], questions: [], note: L10n.string("No questions from this chat."), closing: nil)
        ]
    )

    private static func conversation(id: String = "q1", extra: Bool = false) -> WorkroomPanePresentation {
        var entries = [
            WorkroomPanePresentation.Entry(id: "a1", heading: "Viktor svarade", time: "7 nov. 2026 14:20",
                                           lines: ["Stämmer det? Ja"], text: "Avrunda per rad.")
        ]
        if extra {
            entries.append(.init(id: "n1", heading: "Viktor", time: "7 nov. 2026 14:22", lines: [], text: "En sak till."))
        }
        var presentation = overview
        presentation.detail = .init(
            id: id, title: "Hur avrundas momsen?", badge: .init(text: L10n.string("Answered"), tone: .positive),
            facts: [.init(label: L10n.string("Room"), value: "Sonda: beslut"), .init(label: L10n.string("To"), value: "Viktor")],
            prompt: "Avrundas momsen per rad eller på totalen?", entries: entries,
            commentReaders: "Viktor sees your comment, and this chat gets it as mail.")
        return presentation
    }

    /// A pane in an unshown window, on the panel's own ground, at the panel's size.
    private func mounted(_ presentation: WorkroomPanePresentation,
                         width: CGFloat = Render.width) -> (WorkroomPaneViewController, NSWindow) {
        let pane = WorkroomPaneViewController()
        let host = ThemedSurfaceView()
        host.frame = NSRect(x: 0, y: 0, width: width, height: Render.height)
        host.applySurface(fill: Design.Surface.background, radius: .fixed(0))
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        pane.view.frame = host.bounds
        pane.view.autoresizingMask = [.width, .height]
        host.addSubview(pane.view)
        windows.append(window)
        pane.apply(presentation)
        host.layoutSubtreeIfNeeded()
        return (pane, window)
    }

    private func rendered(_ pane: WorkroomPaneViewController, appearance: NSAppearance.Name) -> NSBitmapImageRep? {
        guard let host = pane.view.superview else { return nil }
        var result: NSBitmapImageRep?
        let drawing = NSAppearance(named: appearance)
        host.appearance = drawing
        drawing?.performAsCurrentDrawingAppearance {
            AppThemeRefresh.repaint(host)
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            result = bitmap
        }
        return result
    }

    private func texts(in pane: WorkroomPaneViewController) -> [String] {
        pane.view.workroomDescendants(ofType: NSTextField.self).map(\.stringValue)
    }

    private struct Fixture {
        let directory: URL
        let store: ControllerStore
        let session: MailAddress
        let room: WorkroomID
        let person: WorkroomPerson
        let question: WorkroomQuestion

        init() async throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("workroom-pane-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            store = try ControllerStore(path: directory.appendingPathComponent("controller.db").path)
            session = MailAddress(host: try await store.host().id, kind: .session, id: UUID())
            _ = try await store.registerMailbox(session, name: "MOMS")
            room = try await store.createWorkroom(id: WorkroomID(), scope: "p", title: "Sonda", purpose: "",
                                                  createdBy: session).id
            person = try await store.addWorkroomPerson(id: WorkroomPersonID(), handle: "viktor", name: "Viktor",
                                                       language: "sv")
            _ = try await store.openWorkroom(room, people: [person.id], expiresAt: nil)
            question = try await store.askWorkroom(
                id: QuestionID(), roomID: room, scope: "p", asker: session, personHandle: "viktor",
                draft: WorkroomQuestionDraft(
                    title: "Hur avrundas momsen?", prompt: "Per rad eller på totalen?", language: "sv",
                    form: WorkroomForm(fields: [WorkroomField(id: "ok", kind: .yesNo, label: "Stämmer det?")])
                ),
                gitContext: nil)
        }

        func remove() { try? FileManager.default.removeItem(at: directory) }
    }
}

private extension NSView {
    func workroomDescendants<T: NSView>(ofType type: T.Type) -> [T] {
        subviews.flatMap { view -> [T] in
            ((view as? T).map { [$0] } ?? []) + view.workroomDescendants(ofType: type)
        }
    }
}
