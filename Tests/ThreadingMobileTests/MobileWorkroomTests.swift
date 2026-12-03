import SwiftUI
import XCTest
import ThreadingRemoteKit
@testable import ThreadingMobile

/// The phone's half of Linked Workrooms that needs no Mac: what a membership is shown as, what
/// the form lets through before a round trip, how paged sections grow, and what a refusal says.
final class MobileWorkroomTests: XCTestCase {
    // MARK: Markdown

    /// A table cell that wraps makes its row as tall as its text. Measured at its ideal size —
    /// the size a sideways-scrolling table is given — the grid reported every row on one line,
    /// and drew a two-line cell's second line over the next row. The table with long cells has
    /// to measure taller than the same table with short ones by more than a line, and the
    /// drawing is written out for review.
    @MainActor
    func testATableRowGrowsWithItsWrappedCell() throws {
        let short = """
            | Prov | Beslut |
            |---|---|
            | A1 | Godkänt |
            | A2 | Granskas |
            """
        let long = """
            | Prov | Beslut |
            |---|---|
            | A1 | Godkänt |
            | A2 (`A-rg-as-over-mrr`), arsenik <10, koppar <80 och en förklaring som inte får plats på en rad | **Granskas** eftersom hela gränsen lyfter provet över MRR |
            """
        func render(_ text: String) throws -> UIImage {
            let renderer = ImageRenderer(content: MobileMarkdownView(text, scrollsTables: false)
                .fixedSize().padding().background(Color.black).environment(\.colorScheme, .dark))
            renderer.scale = 2
            return try XCTUnwrap(renderer.uiImage)
        }
        let shortImage = try render(short)
        let longImage = try render(long)
        let line = UIFont.preferredFont(forTextStyle: .subheadline).lineHeight
        XCTAssertGreaterThan(longImage.size.height, shortImage.size.height + line * 1.5,
                             "a wrapped cell did not make its row taller")
        if let out = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"], !out.isEmpty,
           let data = longImage.pngData() {
            try data.write(to: URL(fileURLWithPath: out).appendingPathComponent("mobile-markdown-table.png"))
        }
    }

    /// The sideways-scrolling box is exactly as tall as the table, and the table draws at the
    /// height it measured: `Grid` measured 210 points and drew its rows taller, so the last row
    /// was cut off at the box's edge with no way to scroll down to it.
    @MainActor
    func testATableScrollsSidewaysWithoutLosingItsLastRow() throws {
        let text = """
            | Syntetiskt prov | Utveckling | Familj 1 | Varför |
            |---|---|---|---|
            | Prov B (`A-rg-bly-200`) | IFA, granskas | preliminär MKM, ej 17 05 04 | 1,3 b |
            | Arsenik <15 (`A-rg-as-over-mrr`), arsenik <10, koppar <80 | MKM, MRR, KM | preliminär MRR | hela gränsen lyfter provet över MRR (**C b**) |
            | Tio fall av ”gräns på nivå” (bly, kadmium, Cr(VI), PFOS…) | granskas | slutlig med anmärkning | bara 0, den mildare räkningen, ger en lägre klass (*B b*) |
            | Prov D (`A-rg-zn-12`) | ~~avförd~~ klar | slutlig | `KM` håller med marginal |
            """
        let whole = try XCTUnwrap(ImageRenderer(content: MobileMarkdownView(text, scrollsTables: false).fixedSize())
            .uiImage).size.height

        // In a window, as the app shows it.
        let width: CGFloat = 358
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: 900))
        window.overrideUserInterfaceStyle = .dark
        let host = UIHostingController(rootView: ScrollView {
            MobileMarkdownView(text).frame(width: width)
        }.background(Color.black).environment(\.colorScheme, .dark))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        host.view.layoutIfNeeded()

        var scrollViews: [UIScrollView] = []
        func collect(_ view: UIView) {
            if let scrollView = view as? UIScrollView { scrollViews.append(scrollView) }
            view.subviews.forEach(collect)
        }
        collect(host.view)
        let sideways = try XCTUnwrap(scrollViews.first { $0.contentSize.width > $0.bounds.width + 1 },
                                     "the wide table does not scroll sideways")
        XCTAssertEqual(sideways.bounds.height, whole, accuracy: 1,
                       "the sideways box is not as tall as its table drawn whole")
        XCTAssertEqual(sideways.contentSize.height, whole, accuracy: 1,
                       "the table inside the box is not drawn at its own height")

        let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
            host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
        }
        // The last row is drawn whole: its band, read up a column of pixels inside the first
        // cell's padding where no text is drawn, is at least a line and its padding tall.
        let box = sideways.convert(sideways.bounds, to: host.view)
        let column = try luminances(of: image, atX: box.minX + MobileDesign.Spacing.medium - 2)
        let scale = image.scale
        let bottom = Int((box.maxY - 4) * scale)
        let band = column[bottom]
        XCTAssertGreaterThan(band, column[Int((box.maxY + 8) * scale)] + 0.03, "the last row's band is not drawn")
        var top = bottom
        while top > 0, abs(column[top - 1] - band) < 0.02 { top -= 1 }
        let line = UIFont.preferredFont(forTextStyle: .subheadline).lineHeight
        XCTAssertGreaterThan(CGFloat(bottom - top) / scale + 4, line + 2 * MobileDesign.Spacing.small - 2,
                             "the last row is cut off at the box's edge")
        if let out = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"], !out.isEmpty,
           let data = image.pngData() {
            try data.write(to: URL(fileURLWithPath: out).appendingPathComponent("mobile-markdown-scrolling-table.png"))
        }
    }

    /// The participant's screens drawn whole from the demo fixtures — the inbox, an open question
    /// with its form and the conversation before it, and an answered one — for review.
    @MainActor
    func testRendersTheWorkroomScreensWhole() throws {
        guard let out = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"], !out.isEmpty else {
            throw XCTSkip("Set THREADING_RENDER_OUT to draw the workroom screens")
        }
        let suite = "MobileWorkroomTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scenes: [(scene: String, name: String, height: CGFloat, view: (RemoteAppModel) -> AnyView)] = [
            ("workroom-inbox", "workroom-inbox", 1_400, { _ in
                AnyView(NavigationStack { WorkroomInboxView(isRoot: true, openSettings: {}) })
            }),
            ("workroom-inbox", "workroom-chat", 1_500, { _ in
                AnyView(NavigationStack {
                    WorkroomInboxView(isRoot: false, openSettings: {}, chat: MobileWorkroomFixture.chats.chats[0])
                })
            }),
            ("workroom-inbox", "workroom-chat-questions", 1_100, { _ in
                AnyView(NavigationStack {
                    WorkroomInboxView(isRoot: false, openSettings: {}, sessionID: UUID().uuidString)
                })
            }),
            ("workroom-question", "workroom-question-open", 2_600, { _ in
                AnyView(NavigationStack { WorkroomQuestionView(questionID: MobileWorkroomFixture.questionID) })
            }),
            ("workroom-question", "workroom-question-answered", 2_200, { _ in
                AnyView(NavigationStack { WorkroomQuestionView(questionID: MobileWorkroomFixture.answeredID) })
            }),
            ("workroom-question", "workroom-question-owner", 1_800, { _ in
                AnyView(NavigationStack { WorkroomQuestionView(questionID: MobileWorkroomFixture.ownerQuestionID) })
            }),
        ]
        for scene in scenes {
            setenv(MobileDemoScene.environmentKey, scene.scene, 1)
            defer { unsetenv(MobileDemoScene.environmentKey) }
            let model = RemoteAppModel(continuity: MobileSessionContinuityStore(defaults: defaults))
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: scene.height))
            // The app's root sets the theme's scheme; without it the form's labels draw in the
            // light scheme's ink on the theme's dark panels, which is not what anyone sees.
            let host = UIHostingController(rootView: scene.view(model)
                .environment(\.colorScheme, .dark)
                .environmentObject(model)
                .environmentObject(RemoteNotificationManager(defaults: defaults)))
            window.rootViewController = host
            window.makeKeyAndVisible()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.5))
            host.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            try XCTUnwrap(image.pngData())
                .write(to: URL(fileURLWithPath: out).appendingPathComponent("\(scene.name).png"))
            window.isHidden = true
        }
    }

    /// The brightness of each pixel row of `image` at `x` points, top to bottom.
    private func luminances(of image: UIImage, atX x: CGFloat) throws -> [CGFloat] {
        let cgImage = try XCTUnwrap(image.cgImage)
        let width = cgImage.width, height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixel = min(width - 1, Int(x * image.scale))
        return (0..<height).map { row in
            let offset = (row * width + pixel) * 4
            return (0.299 * CGFloat(pixels[offset]) + 0.587 * CGFloat(pixels[offset + 1])
                + 0.114 * CGFloat(pixels[offset + 2])) / 255
        }
    }

    // MARK: Notifications

    @MainActor
    func testAPersonChoosesWhichWorkroomNewsReachesThisPhone() throws {
        let suite = "MobileWorkroomTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let notifications = RemoteNotificationManager(defaults: defaults)
        XCTAssertEqual(notifications.workroomEvents, RemoteWorkroomNotificationEvent.known,
                       "every kind is on until the person turns one off")
        notifications.workroomChangesEnabled = false
        notifications.workroomClosuresEnabled = false
        XCTAssertEqual(notifications.workroomEvents, [.question, .message, .reminder])
        XCTAssertEqual(RemoteNotificationManager(defaults: defaults).workroomEvents, [.question, .message, .reminder],
                       "the choice outlives a launch")
    }

    @MainActor
    func testWhoeverTurnedOffTheOldSwitchStartsWithEveryNewKindOff() throws {
        let suite = "MobileWorkroomTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "remoteNotificationsWorkroomQuestions")
        XCTAssertEqual(RemoteNotificationManager(defaults: defaults).workroomEvents, [],
                       "someone who wanted no workroom notifications was given messages and closures")
    }

    // MARK: Membership

    func testAWorkroomMembershipIsNeitherAnOwnerNorAChat() throws {
        let membership = try host(scope: RemoteShareScope.workroom.rawValue)
        XCTAssertTrue(membership.isWorkroomParticipant)
        XCTAssertFalse(membership.isOwnerDevice)
        // In Settings ▸ Macs and the Mac chooser: the Mac's name over what this phone holds
        // there, a workroom's own mark rather than a second laptop, and no second copy of the
        // Mac's identity code under a record that only answers questions.
        let row = try XCTUnwrap(PairedMacPresentation.rows(hosts: [membership], activeHostID: nil).first)
        XCTAssertEqual(row.kind, .workroom)
        XCTAssertEqual(row.title, "Studio Mac")
        XCTAssertEqual(row.role, MobileL10n.string("Linked Workroom"))
        XCTAssertEqual(row.symbol, "questionmark.bubble")
        XCTAssertEqual(row.menuDetail, MobileL10n.string("Linked Workroom"))
        XCTAssertNil(row.identityCode)

        XCTAssertFalse(try host(scope: RemoteShareScope.all.rawValue).isWorkroomParticipant)
        XCTAssertFalse(try host(scope: RemoteShareScope.session.rawValue).isWorkroomParticipant)
    }

    /// The chooser says what waits in each membership, so a badge on the icon can be traced to
    /// the Mac it came from; a Mac and a shared chat carry no count.
    func testTheMacChooserNamesEachRecordByWhatItHolds() throws {
        let owner = try host(id: "o", scope: RemoteShareScope.all.rawValue)
        let chat = try host(id: "c", scope: RemoteShareScope.session.rawValue)
        let workroom = try host(id: "w", scope: RemoteShareScope.workroom.rawValue)
        let rows = PairedMacPresentation.rows(hosts: [owner, chat, workroom], activeHostID: "o",
                                              waiting: ["w": 3, "o": 9, "c": 4])
        XCTAssertEqual(rows.map(\.kind), [.owner, .sharedChat, .workroom])
        XCTAssertEqual(rows.map(\.symbol), ["laptopcomputer", "bubble.left.and.bubble.right", "questionmark.bubble"])
        XCTAssertEqual(rows.map(\.waiting), [0, 0, 3])
        XCTAssertNil(rows[0].menuDetail)
        XCTAssertEqual(rows[1].menuDetail, MobileL10n.string("Shared chat"))
        XCTAssertEqual(rows[2].menuDetail, MobileL10n.string("%ld waiting", 3))
        XCTAssertEqual(rows.map(\.isActive), [true, false, false])
    }

    /// Opening a question takes away its own alerts and no other question's; forgetting a record
    /// takes away what that record was sent, and leaves what the same Mac's other record was.
    func testNotificationsAreClearedForTheQuestionOpenedAndTheRecordForgotten() throws {
        let question = "5d0d2c3e-8f1a-4d6e-9a51-2b7c0e4f9a10"
        let asked = RemoteNotificationEventDTO(kind: .workroom, hostID: "mac", sessionID: question.uppercased(),
                                               title: "Fråga", body: "Hur?")
        let other = RemoteNotificationEventDTO(kind: .workroom, hostID: "mac", sessionID: UUID().uuidString,
                                               title: "Fråga", body: "Vad?")
        let chat = RemoteNotificationEventDTO(kind: .turnCompleted, hostID: "mac", sessionID: question,
                                              title: "Klar", body: "")
        XCTAssertTrue(RemoteNotificationRemovalPolicy.matchesWorkroomQuestion(asked, questionID: question))
        XCTAssertFalse(RemoteNotificationRemovalPolicy.matchesWorkroomQuestion(other, questionID: question))
        XCTAssertFalse(RemoteNotificationRemovalPolicy.matchesWorkroomQuestion(chat, questionID: question))

        let membership = try host(id: "w", scope: RemoteShareScope.workroom.rawValue)
        let owner = try host(id: "o", scope: RemoteShareScope.all.rawValue)
        XCTAssertTrue(RemoteNotificationRemovalPolicy.matchesRecord(asked, host: membership))
        XCTAssertFalse(RemoteNotificationRemovalPolicy.matchesRecord(chat, host: membership))
        XCTAssertTrue(RemoteNotificationRemovalPolicy.matchesRecord(chat, host: owner))
        // The owner is sent the workroom messages written to them.
        XCTAssertTrue(RemoteNotificationRemovalPolicy.matchesRecord(asked, host: owner))
        let stranger = RemoteNotificationEventDTO(kind: .workroom, hostID: "other-mac", sessionID: question,
                                                  title: "Fråga", body: "Hur?")
        XCTAssertFalse(RemoteNotificationRemovalPolicy.matchesRecord(stranger, host: membership))
    }

    /// Forgetting tells the Mac first, but never waits on a Mac that does not answer.
    @MainActor
    func testABoundedWaitReturnsWhenTheTimeRunsOut() async {
        let started = Date()
        await MobileBoundedWait.run(for: .milliseconds(100)) {
            try? await Task.sleep(for: .seconds(30))
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        var finished = false
        await MobileBoundedWait.run(for: .seconds(30)) { finished = true }
        XCTAssertTrue(finished, "an operation that ends first is waited for")
    }

    /// "Couldn't update: A TLS error caused the secure connection to fail" stayed above a
    /// participant's answered questions six minutes after the connection had recovered: only a
    /// moved fingerprint reloaded, and nothing on the Mac moved.
    func testTheInboxReloadsWhenTheMacAnswersAfterAFailedLoad() {
        XCTAssertTrue(WorkroomInboxRefreshPolicy.reloads(answered: "v1", shown: "v1", showsRefreshFailure: true))
        XCTAssertFalse(WorkroomInboxRefreshPolicy.reloads(answered: "v1", shown: "v1", showsRefreshFailure: false))
        XCTAssertTrue(WorkroomInboxRefreshPolicy.reloads(answered: "v2", shown: "v1", showsRefreshFailure: false))
        XCTAssertTrue(WorkroomInboxRefreshPolicy.reloads(answered: "v1", shown: nil, showsRefreshFailure: false))
    }

    /// Online is what the model last concluded, not proof that the route under it stands: Try
    /// Again and a pull reach the Mac first unless the event socket is delivering.
    func testTryAgainReachesTheMacFirstUnlessTheEventSocketProvesTheRoute() {
        XCTAssertTrue(WorkroomInboxRefreshPolicy.reachesMacFirst(isOnline: true, eventSocketHealthy: false))
        XCTAssertTrue(WorkroomInboxRefreshPolicy.reachesMacFirst(isOnline: false, eventSocketHealthy: true))
        XCTAssertTrue(WorkroomInboxRefreshPolicy.reachesMacFirst(isOnline: false, eventSocketHealthy: false))
        XCTAssertFalse(WorkroomInboxRefreshPolicy.reachesMacFirst(isOnline: true, eventSocketHealthy: true))
    }

    func testTheBadgeCountsOnlyWorkroomMembershipsAndNeverGoesNegative() throws {
        let workroom = try host(id: "w", scope: RemoteShareScope.workroom.rawValue)
        let owner = try host(id: "o", scope: RemoteShareScope.all.rawValue)
        let second = try host(id: "w2", scope: RemoteShareScope.workroom.rawValue)
        XCTAssertEqual(MobileWorkroomBadge.total(["w": 3, "o": 9, "w2": 2], hosts: [workroom, owner, second]), 5)
        XCTAssertEqual(MobileWorkroomBadge.total(["w": -1], hosts: [workroom]), 0)
        // A membership that has not reported yet counts nothing rather than a stale guess.
        XCTAssertEqual(MobileWorkroomBadge.total([:], hosts: [workroom]), 0)
    }

    func testAWorkroomEventIsShownEvenWhileTheAppIsOpen() {
        XCTAssertTrue(RemoteNotificationPresentationPolicy.presentsInForeground(.workroom))
    }

    // MARK: Form

    func testTheDraftStartsFromTheLatestAnswerAndBuildsOnlyFilledFields() {
        let question = question(latest: [RemoteWorkroomFieldAnswerDTO(field: "rule", values: ["review"])],
                                comment: "Alltid")
        var draft = WorkroomAnswerDraft(question: question)
        XCTAssertEqual(draft.single("rule"), "review")
        XCTAssertEqual(draft.comment, "Alltid")

        draft.setText(" 0,5 ", in: "limit")
        draft.choose(RemoteWorkroomConfirmation.agree.rawValue, in: "summary")
        draft.setText("   ", in: "note")
        let request = draft.request(for: question.fields)
        XCTAssertEqual(request.answers, [
            RemoteWorkroomFieldAnswerDTO(field: "rule", values: ["review"]),
            RemoteWorkroomFieldAnswerDTO(field: "limit", values: ["0,5"]),
            RemoteWorkroomFieldAnswerDTO(field: "summary", values: [RemoteWorkroomConfirmation.agree.rawValue]),
        ])
        XCTAssertEqual(request.comment, "Alltid")
    }

    @MainActor
    func testRequiredFieldsAndNumbersAreCheckedBeforeSending() {
        let fields = question().fields
        var draft = WorkroomAnswerDraft()
        // The check names the field it stopped at, so the form can mark it and go there.
        XCTAssertEqual(draft.problem(for: fields), .missing(field: "rule", label: "Regel", isChoice: true))
        XCTAssertEqual(WorkroomQuestionView.text(for: .missing(field: "rule", label: "Regel", isChoice: true)),
                       MobileL10n.string("Choose an answer to “%@”.", "Regel"))

        draft.choose("review", in: "rule")
        XCTAssertEqual(draft.problem(for: fields), .missing(field: "summary", label: "Stämmer det?", isChoice: true))
        draft.choose(RemoteWorkroomConfirmation.unsure.rawValue, in: "summary")
        XCTAssertNil(draft.problem(for: fields), "an optional number may stay empty")

        draft.setText("mycket", in: "limit")
        XCTAssertEqual(draft.problem(for: fields), .number(field: "limit", label: "Gräns"))
        XCTAssertEqual(draft.problem(for: fields)?.field, "limit")
        draft.setText("1001", in: "limit")
        XCTAssertEqual(draft.problem(for: fields), .number(field: "limit", label: "Gräns"))
        draft.setText("12,5", in: "limit")
        XCTAssertNil(draft.problem(for: fields), "a Swedish decimal comma is a number")
    }

    /// A draft kept while the agent edited the question: a choice it no longer offers is neither
    /// sent nor taken as an answer, so the form asks again instead of the Mac refusing it.
    func testAChoiceTheQuestionNoLongerOffersIsNotSent() {
        let fields = question().fields
        var draft = WorkroomAnswerDraft()
        draft.choose("withdrawn-option", in: "rule")
        draft.choose(RemoteWorkroomConfirmation.agree.rawValue, in: "summary")
        XCTAssertEqual(draft.problem(for: fields), .missing(field: "rule", label: "Regel", isChoice: true))
        XCTAssertNil(draft.request(for: fields).answers.first { $0.field == "rule" })
        draft.choose("review", in: "rule")
        XCTAssertEqual(draft.request(for: fields).answers.first { $0.field == "rule" }?.values, ["review"])
    }

    func testMultipleChoiceTogglesAndAFreeTextQuestionNeedsItsComment() {
        var draft = WorkroomAnswerDraft()
        draft.toggle("a", in: "labs")
        draft.toggle("b", in: "labs")
        draft.toggle("a", in: "labs")
        XCTAssertEqual(draft.values["labs"], ["b"])

        XCTAssertEqual(WorkroomAnswerDraft().problem(for: []), .emptyAnswer)
        var text = WorkroomAnswerDraft()
        text.comment = String(repeating: "å", count: RemoteWorkroomLimits.commentBytes)
        XCTAssertEqual(text.problem(for: []), .tooLong(field: nil))
        XCTAssertNil(text.problem(for: [])?.field, "the comment is where a too-long comment is")
        text.comment = "Ja, det stämmer."
        XCTAssertNil(text.problem(for: []))
    }

    /// What was chosen and typed survives leaving the question, goes once it is empty, stays per
    /// pairing, and the store never keeps more than its capacity.
    @MainActor
    func testDraftsAreKeptPerQuestionAndBounded() throws {
        let suite = "MobileWorkroomTests.drafts.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkroomDraftStore(defaults: defaults)

        var answer = WorkroomAnswerDraft()
        answer.choose("review", in: "rule")
        answer.comment = "Alltid"
        store.save(.init(answer: answer, message: "Gäller det 2023?"), pairing: "w", question: "q1")
        XCTAssertEqual(store.load(pairing: "w", question: "q1"), .init(answer: answer, message: "Gäller det 2023?"))
        XCTAssertNil(store.load(pairing: "other", question: "q1"), "another pairing's question is another draft")

        store.save(.init(answer: nil, message: "Bara meddelandet"), pairing: "w", question: "q1")
        XCTAssertEqual(store.load(pairing: "w", question: "q1"), .init(answer: nil, message: "Bara meddelandet"))
        store.save(.init(answer: nil, message: ""), pairing: "w", question: "q1")
        XCTAssertNil(store.load(pairing: "w", question: "q1"), "a sent draft is forgotten")

        let start = Date(timeIntervalSince1970: 1_000)
        for index in 0 ..< WorkroomDraftStore.capacity + 5 {
            store.save(.init(answer: nil, message: "m\(index)"), pairing: "w", question: "q\(index)",
                       now: start.addingTimeInterval(Double(index)))
        }
        XCTAssertNil(store.load(pairing: "w", question: "q0"), "the oldest drafts go first")
        XCTAssertNotNil(store.load(pairing: "w", question: "q\(WorkroomDraftStore.capacity + 4)"))
        let kept = (0 ..< WorkroomDraftStore.capacity + 5).filter { store.load(pairing: "w", question: "q\($0)") != nil }
        XCTAssertEqual(kept.count, WorkroomDraftStore.capacity)

        store.forget(pairing: "w")
        XCTAssertTrue((0 ..< WorkroomDraftStore.capacity + 5).allSatisfy { store.load(pairing: "w", question: "q\($0)") == nil })
    }

    func testNumbersFollowTheMacsRule() {
        XCTAssertEqual(WorkroomAnswerDraft.number("0,5"), 0.5)
        XCTAssertEqual(WorkroomAnswerDraft.number(" 12.25 "), 12.25)
        XCTAssertNil(WorkroomAnswerDraft.number("inf"))
        XCTAssertNil(WorkroomAnswerDraft.number(""))
    }

    // MARK: Inbox pages

    func testPagingOneSectionAppendsOnlyThatSectionWithoutDuplicates() {
        var pages = WorkroomInboxPages()
        pages.replace(with: inbox(open: [summary("q1"), summary("q2")], openNext: 7, openMore: true))
        XCTAssertEqual(pages.cursors(advancing: .open), MobileWorkroomInboxCursors(replies: 0, open: 7, recent: 0))
        // What a refresh pages back to: how far each section reached, and whether it goes on.
        XCTAssertEqual(pages.count(of: .open), 2)
        XCTAssertTrue(pages.hasMore(.open))
        XCTAssertFalse(pages.hasMore(.recent))

        pages.append(RemoteWorkroomSectionDTO(kind: .open, items: [summary("q2"), summary("q3")], next: 9, more: false))
        let open = pages.sections.first { $0.kind == .open }
        XCTAssertEqual(open?.items.map(\.id), ["q1", "q2", "q3"])
        XCTAssertEqual(open?.more, false)
        XCTAssertEqual(pages.sections.first { $0.kind == .replies }?.items.map(\.id), ["r1"])
    }

    func testTheOwnersLatestSectionPagesWithTheRecentCursor() {
        var pages = WorkroomInboxPages()
        pages.replace(with: RemoteWorkroomInboxDTO(
            viewer: .owner, personName: nil, language: nil,
            sections: [RemoteWorkroomSectionDTO(kind: .latest, items: [summary("q1")], next: 42, more: true)],
            state: RemoteWorkroomStateDTO(version: "1", waiting: 0)
        ))
        XCTAssertEqual(pages.cursors(advancing: .latest), MobileWorkroomInboxCursors(replies: 0, open: 0, recent: 42))
    }

    /// The owner's list mixed questions to two people and named the recipient only on the first
    /// row of a run. What waits now comes person by person, cut by the Mac's counts, not by names.
    func testTheOwnersWaitingSectionIsCutIntoPeopleByTheMacsCounts() {
        var pages = WorkroomInboxPages()
        let groups = [RemoteWorkroomWaitingGroupDTO(name: "David (test)", shown: 2, waiting: 3),
                      RemoteWorkroomWaitingGroupDTO(name: "Viktor", shown: 1, waiting: 1)]
        pages.replace(with: RemoteWorkroomInboxDTO(
            viewer: .owner, personName: nil, language: nil,
            sections: [RemoteWorkroomSectionDTO(kind: .open, items: [summary("d1"), summary("d2"), summary("v1")],
                                                next: 0, more: false, groups: groups),
                       RemoteWorkroomSectionDTO(kind: .latest, items: [summary("d3")], next: 5, more: false)],
            state: RemoteWorkroomStateDTO(version: "1", waiting: 4)
        ))
        let waiting = pages.sections.first { $0.kind == .open }?.waitingGroups
        XCTAssertEqual(waiting?.map(\.person.name), ["David (test)", "Viktor"])
        XCTAssertEqual(waiting?.map { $0.items.map(\.id) }, [["d1", "d2"], ["v1"]])
        XCTAssertTrue(pages.showsWaitingByPerson, "the list below is then everything else")
        XCTAssertNil(pages.sections.first { $0.kind == .latest }?.waitingGroups)

        // Counts that do not add up to the rows are shown as one list rather than misattributed.
        let uneven = WorkroomInboxPages.Section(kind: .open, items: [summary("d1")], next: 0, more: false, groups: groups)
        XCTAssertNil(uneven.waitingGroups)
        XCTAssertEqual(WorkroomInboxView.count(500, atLeast: true), "500+")
        XCTAssertEqual(WorkroomInboxView.count(3, atLeast: false), "3")

        // An older Mac's one list: every row says whom it went to, so a run shares only its room.
        var older = WorkroomInboxPages()
        older.replace(with: RemoteWorkroomInboxDTO(
            viewer: .owner, personName: nil, language: nil,
            sections: [RemoteWorkroomSectionDTO(kind: .latest, items: [summary("d1")], next: 0, more: false)],
            state: RemoteWorkroomStateDTO(version: "1", waiting: 1)))
        XCTAssertFalse(older.showsWaitingByPerson)
        let annas = RemoteWorkroomQuestionSummaryDTO(id: "a1", title: "a1", roomTitle: "Rum", askerName: "Agent",
                                                     personName: "Anna", state: .open, unreadPreview: nil,
                                                     askedAt: 0, updatedAt: 0)
        XCTAssertTrue(WorkroomQuestionRow.sameOrigin(summary("v1"), annas))
    }

    /// A chat's Workspace offers its Linked Workroom only to the Mac's owner on a Mac that can
    /// list one chat's questions; an older Mac would answer with all of them.
    @MainActor
    func testAChatOffersItsWorkroomOnlyWhereTheMacCanListOneChatsQuestions() throws {
        let suite = "MobileWorkroomTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = RemoteAppModel(continuity: MobileSessionContinuityStore(defaults: defaults))
        XCTAssertFalse(model.canOpenSessionWorkrooms)
        XCTAssertNil(SessionWorkspaceWorkrooms(model: model, notifications: RemoteNotificationManager(defaults: defaults)))
        XCTAssertThrowsError(try RemoteClient.workroomQuestionID("everything"), "nor can a chat that is not one")
    }

    func testOnlyAQuestionIDCanBecomeAPath() {
        XCTAssertThrowsError(try RemoteClient.workroomQuestionID("../state"))
        XCTAssertEqual(try RemoteClient.workroomQuestionID("5D0D2C3E-8F1A-4D6E-9A51-2B7C0E4F9A10"),
                       "5d0d2c3e-8f1a-4d6e-9a51-2b7c0e4f9a10")
    }

    // MARK: Chats

    func testTheChatListPutsWhatWaitsFirstAndHeadsTheRest() {
        let polish = chat("polish", waiting: 5, unread: 0)
        let klart = chat("klart", waiting: 0, unread: 0)
        let entries = WorkroomChatListEntry.entries([klart, polish])
        XCTAssertEqual(entries, [.chat(polish), .nothingWaiting, .chat(klart)])
        XCTAssertEqual(Set(entries.map(\.id)).count, entries.count, "two lines of the list share an id")
        XCTAssertEqual(WorkroomChatListEntry.entries([polish]), [.chat(polish)], "a heading over nothing")
    }

    /// A chat whose questions were all withdrawn moves under Nothing waiting, and is drawn as it
    /// is now. In the inbox's `LazyVStack` it kept "2" and New message there (2026-12-03), so the
    /// list that changed has to draw exactly what a list built with the new chats draws.
    @MainActor
    func testAChatThatStopsWaitingIsRedrawnUnderNothingWaiting() throws {
        let polish = chat("polish", waiting: 5, unread: 0)
        let now = [polish, chat("klart", waiting: 0, unread: 0)]
        func draw(_ name: String, _ source: WorkroomChatListSource, changing change: () -> Void = {}) throws -> Data {
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 600))
            let host = UIHostingController(rootView: WorkroomChatListHost(source: source)
                .environment(\.colorScheme, .dark))
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
            change()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
            host.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            let data = try XCTUnwrap(image.pngData())
            if let out = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"], !out.isEmpty {
                try data.write(to: URL(fileURLWithPath: out).appendingPathComponent("workroom-chats-\(name).png"))
            }
            return data
        }
        let source = WorkroomChatListSource([polish, chat("klart", waiting: 2, unread: 1)])
        let changed = try draw("changed", source) { source.chats = now }
        XCTAssertEqual(changed, try draw("fresh", WorkroomChatListSource(now)),
                       "the chat that stopped waiting is drawn with what it had before")
    }

    // MARK: Refusals

    func testRefusalsReadAsWhatThePersonCanDoAboutThem() {
        func message(_ status: Int, _ detail: String? = nil) -> String {
            WorkroomRefusal.message(for: RemoteClientError.server(status: status, code: nil, detail: detail))
        }
        XCTAssertEqual(message(400, WorkroomRefusal.answerRequired.rawValue),
                       MobileL10n.string("Fill in every field that is not marked optional."))
        XCTAssertEqual(message(400, WorkroomRefusal.answerNumber.rawValue),
                       MobileL10n.string("Enter a number within the stated range."))
        XCTAssertEqual(message(400, WorkroomRefusal.notes.rawValue), MobileL10n.string("This conversation is full."))
        XCTAssertEqual(message(400, "something_new"), MobileL10n.string("Check your answer and try again."))
        XCTAssertEqual(message(404), MobileL10n.string("This question isn’t available any more."))
        XCTAssertEqual(message(409), MobileL10n.string("This question is closed."))
        XCTAssertEqual(message(403), MobileL10n.string("You can’t do that on this question."))
    }

    // MARK: Fixtures

    private func host(id: String = "mac", scope: String) throws -> PairedRemoteHost {
        PairedRemoteHost(
            id: id, hostID: "mac", shareID: "share", scope: scope, name: "Studio Mac",
            link: try XCTUnwrap(RemoteConnectionLink(baseURL: URL(string: "https://mac.example")!, token: "bearer")),
            lastConnectedAt: Date(timeIntervalSince1970: 0)
        )
    }

    private func question(latest: [RemoteWorkroomFieldAnswerDTO] = [], comment: String = "")
        -> RemoteWorkroomQuestionDTO {
        RemoteWorkroomQuestionDTO(
            id: UUID().uuidString.lowercased(), viewer: .participant, roomTitle: "Rum", askerName: "Agent",
            personName: "Viktor", language: "sv", title: "Fråga", prompt: "Hur?", background: "", evidence: [],
            fields: [
                RemoteWorkroomFieldDTO(id: "rule", kind: .singleChoice, label: "Regel", help: nil, required: true,
                                       options: [RemoteWorkroomOptionDTO(id: "review", label: "Granska", consequence: nil)],
                                       unit: nil, minimum: nil, maximum: nil),
                RemoteWorkroomFieldDTO(id: "limit", kind: .number, label: "Gräns", help: nil, required: false,
                                       options: [], unit: "mg/kg", minimum: 0, maximum: 1_000),
                RemoteWorkroomFieldDTO(id: "summary", kind: .confirm, label: "Stämmer det?", help: nil, required: true,
                                       options: [], unit: nil, minimum: nil, maximum: nil),
                RemoteWorkroomFieldDTO(id: "note", kind: .shortText, label: "Notering", help: nil, required: false,
                                       options: [], unit: nil, minimum: nil, maximum: nil),
            ],
            state: .open, entries: [], latestAnswer: latest, latestComment: comment,
            canAnswer: true, canMessage: true, canDecline: true, nextQuestionID: nil, version: "1"
        )
    }

    private func chat(_ key: String, waiting: Int, unread: Int) -> RemoteWorkroomChatDTO {
        RemoteWorkroomChatDTO(mark: RemoteWorkroomChatMarkDTO(key: key, colour: 1, shape: 0, texture: 0),
                              name: key.uppercased(),
                              rooms: [RemoteWorkroomChatRoomDTO(title: "Rum", purpose: "", closesAt: nil)],
                              waiting: waiting, unread: unread)
    }

    private func summary(_ id: String) -> RemoteWorkroomQuestionSummaryDTO {
        RemoteWorkroomQuestionSummaryDTO(id: id, title: id, roomTitle: "Rum", askerName: "Agent", personName: "Viktor",
                                         state: .open, unreadPreview: nil, askedAt: 0, updatedAt: 0)
    }

    private func inbox(open: [RemoteWorkroomQuestionSummaryDTO], openNext: Int64, openMore: Bool)
        -> RemoteWorkroomInboxDTO {
        RemoteWorkroomInboxDTO(
            viewer: .participant, personName: "Viktor", language: "sv",
            sections: [
                RemoteWorkroomSectionDTO(kind: .replies, items: [summary("r1")], next: 3, more: false),
                RemoteWorkroomSectionDTO(kind: .open, items: open, next: openNext, more: openMore),
                RemoteWorkroomSectionDTO(kind: .recent, items: [], next: 0, more: false),
            ],
            state: RemoteWorkroomStateDTO(version: "1", waiting: 3)
        )
    }
}

/// The chats a `WorkroomChatListHost` draws, changed in place as a refresh changes them.
private final class WorkroomChatListSource: ObservableObject {
    @Published var chats: [RemoteWorkroomChatDTO]

    init(_ chats: [RemoteWorkroomChatDTO]) {
        self.chats = chats
    }
}

/// The chat list as the participant's inbox holds it: rows of a `LazyVStack` in a scroll view.
private struct WorkroomChatListHost: View {
    @ObservedObject var source: WorkroomChatListSource

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MobileDesign.Spacing.medium) {
                WorkroomChatList(chats: source.chats) { _ in }
            }
            .padding(MobileDesign.Spacing.inset)
        }
    }
}
