import XCTest
@testable import Threading

/// The popover that orders a project's default logins.
///
/// Driven through the buttons a person presses, with the logins and their readings stated rather
/// than discovered or fetched, so the order the store ends up holding is the order the presses
/// made, and the login marked **Next chat** is the one the readings choose. Every control names
/// its login, which is what VoiceOver reads and what keeps three identical arrows apart.
///
/// The rows are the All Accounts fleet's (`AccountUsageFleetRowView`), so what a row prints about
/// a reading is the fleet's to test; these test what the editor adds: the order, the marker, the
/// controls, the name order of the other logins and the shared columns.
@MainActor
final class ProjectDefaultAccountsEditorTests: HostedStoreTestCase {

    // MARK: - Fixture

    private enum Render {
        static var directory: URL {
            if let override = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"],
               !override.isEmpty {
                return URL(fileURLWithPath: override)
            }
            return URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("ThreadingRenders", isDirectory: true)
        }
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private static func account(
        _ provider: AgentKind,
        _ handle: AccountHandle,
        named name: String? = nil,
        isEnabled: Bool = true
    ) -> AgentAccount {
        AgentAccount(
            provider: provider,
            handle: handle,
            configPath: "/nonexistent/\(handle.name)",
            displayName: name ?? (handle.isStandard ? "Personal" : handle.name),
            isEnabled: isEnabled,
            presentationNameIsResolved: true
        )
    }

    private let accounts = [
        account(.claude, .standard),
        account(.claude, .named("claude-work")),
        account(.codex, .named("codex-spare"))
    ]

    private let personal = AccountID(provider: .claude, handle: .standard)
    private let work = AccountID(provider: .claude, handle: .named("claude-work"))
    private let spare = AccountID(provider: .codex, handle: .named("codex-spare"))

    /// An editor over a fresh project, with `logins` standing in for discovery and `readings`
    /// for the usage service. Nothing is fetched.
    private func makeEditor(
        logins: [AgentAccount]? = nil,
        readings: [AccountID: AccountUsageReading] = [:]
    ) throws -> (ProjectDefaultAccountsViewController, ProjectID) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("default-accounts-editor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let project = try XCTUnwrap(ProjectStore.shared.addProject(folderURL: folder))
        addTeardownBlock { ProjectStore.shared.removeProject(id: project.id) }
        let logins = logins ?? accounts
        let now = now
        let editor = ProjectDefaultAccountsViewController(
            projectID: project.id,
            store: .shared,
            accountsProvider: { logins },
            readingProvider: { readings[$0] ?? .notFetched },
            refreshProvider: { _ in },
            limitsProvider: { _ in [] },
            nowProvider: { now }
        )
        _ = editor.view
        return (editor, project.id)
    }

    private func button(_ identifier: String, in view: NSView) throws -> ThemedIconButton {
        try XCTUnwrap(control(identifier, in: view), "no control \(identifier)")
    }

    /// The same lookup without the failure, for asserting a control is absent.
    private func control(_ identifier: String, in view: NSView) -> ThemedIconButton? {
        descendants(of: view)
            .compactMap { $0 as? ThemedIconButton }
            .first { $0.accessibilityIdentifier() == identifier }
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { descendants(of: $0) }
    }

    private func words(in view: NSView) -> [String] {
        descendants(of: view).compactMap { ($0 as? NSTextField)?.stringValue }
    }

    private func press(_ identifier: String, in view: NSView) throws {
        try button(identifier, in: view).onPress?()
    }

    /// An unshown window parked far off every display, so a key-view question has a window to
    /// ask and the real pointer can never be over one of its rows.
    private func parkedWindow(holding view: NSView) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 900, height: 900),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 900))
        window.contentView = host
        view.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: host.topAnchor),
            view.leadingAnchor.constraint(equalTo: host.leadingAnchor)
        ])
        host.layoutSubtreeIfNeeded()
        return window
    }

    // MARK: - Readings

    private func usage(_ windows: [AccountUsage.Window]) -> AccountUsageReading {
        .current(AccountUsage(windows: windows, planLabel: "Max", observedAt: now, source: .api))
    }

    private func fiveHour(_ fraction: Double, resetsIn: TimeInterval = 4 * 3_600) -> AccountUsage.Window {
        AccountUsage.Window(
            id: UsageDefaults.fiveHourWindowID,
            label: UsageDefaults.fiveHourLabel,
            fraction: fraction,
            resetsAt: now.addingTimeInterval(resetsIn),
            windowDuration: UsageDefaults.fiveHourSeconds
        )
    }

    private func weekly(_ fraction: Double, resetsIn: TimeInterval = 3 * 86_400 + 7_200) -> AccountUsage.Window {
        AccountUsage.Window(
            id: UsageDefaults.weeklyWindowID,
            label: UsageDefaults.weeklyLabel,
            fraction: fraction,
            resetsAt: now.addingTimeInterval(resetsIn),
            windowDuration: UsageDefaults.sevenDaySeconds
        )
    }

    // MARK: - Behavior

    func testAddingReorderingAndRemovingWritesTheOrderThePressesMade() throws {
        let (editor, projectID) = try makeEditor()

        try press("project-default-accounts.add.\(work.rawValue)", in: editor.view)
        try press("project-default-accounts.add.\(spare.rawValue)", in: editor.view)
        XCTAssertEqual(ProjectStore.shared.project(withID: projectID)?.defaultAccounts, [work, spare])

        try press("project-default-accounts.up.1", in: editor.view)
        XCTAssertEqual(ProjectStore.shared.project(withID: projectID)?.defaultAccounts, [spare, work])

        try press("project-default-accounts.down.0", in: editor.view)
        XCTAssertEqual(ProjectStore.shared.project(withID: projectID)?.defaultAccounts, [work, spare])

        try press("project-default-accounts.remove.0", in: editor.view)
        XCTAssertEqual(ProjectStore.shared.project(withID: projectID)?.defaultAccounts, [spare])

        try press("project-default-accounts.remove.0", in: editor.view)
        XCTAssertNil(
            ProjectStore.shared.project(withID: projectID)?.defaultAccounts,
            "an emptied order is no order, so the app-wide rule applies again"
        )
    }

    func testTheEndsOfTheOrderCannotMoveFurtherAndEveryControlNamesItsLogin() throws {
        let (editor, _) = try makeEditor()
        editor.add(work)
        editor.add(personal)

        XCTAssertFalse(try button("project-default-accounts.up.0", in: editor.view).isEnabled)
        XCTAssertTrue(try button("project-default-accounts.down.0", in: editor.view).isEnabled)
        XCTAssertTrue(try button("project-default-accounts.up.1", in: editor.view).isEnabled)
        XCTAssertFalse(try button("project-default-accounts.down.1", in: editor.view).isEnabled)

        let labels = descendants(of: editor.view)
            .compactMap { $0 as? ThemedIconButton }
            .compactMap { $0.accessibilityTitle() }
        XCTAssertEqual(labels.count, 7, "two listed rows of three controls, and one add")
        XCTAssertEqual(Set(labels).count, labels.count, "two controls read the same to VoiceOver")
        XCTAssertTrue(labels.contains { $0.contains("claude-work") })
    }

    func testTheListIsTheFleetsRowsWithoutNumbersOrAHeadingThatRepeatsThePick() throws {
        let (editor, _) = try makeEditor()
        editor.add(work)
        editor.add(spare)

        for pick in [ProjectAccountPick.inOrder, .mostRoom] {
            editor.setPick(pick)
            let printed = words(in: editor.view)
            XCTAssertFalse(
                printed.contains { $0.hasPrefix("1. ") || $0.hasPrefix("2. ") },
                "the order is the list itself, so it is not numbered: \(printed)"
            )
            for heading in ["In order", "Accounts"] {
                XCTAssertFalse(
                    printed.contains(L10n.string(heading).localizedUppercase),
                    "a heading over the list repeated the control above it: \(heading)"
                )
            }
            XCTAssertEqual(editor.listedRowsForTesting.count, 2)
            XCTAssertEqual(
                descendants(of: editor.view).compactMap { $0 as? AccountUsageFleetRowView }.count,
                editor.list.count + editor.otherAccountIDs.count,
                "every login is one of the fleet's rows"
            )
            XCTAssertEqual(
                descendants(of: editor.view).compactMap { $0 as? AccountUsageFleetHeaderView }.count,
                1,
                "both groups stand under one line of headings"
            )
        }
    }

    func testReadingTheListAsAPoolKeepsItAndLeavesEveryRowOnlyItsRemove() throws {
        let (editor, projectID) = try makeEditor()
        editor.add(work)
        editor.add(spare)
        XCTAssertFalse(editor.showsMostRoomHelpForTesting)

        editor.setPick(.mostRoom)
        let project = try XCTUnwrap(ProjectStore.shared.project(withID: projectID))
        XCTAssertEqual(project.defaultAccountsPick, .mostRoom)
        XCTAssertEqual(project.defaultAccounts, [work, spare], "the pick never edits the list")
        for index in editor.list.indices {
            XCTAssertNil(control("project-default-accounts.up.\(index)", in: editor.view), "a pool has no order")
            XCTAssertNil(control("project-default-accounts.down.\(index)", in: editor.view))
            XCTAssertNotNil(control("project-default-accounts.remove.\(index)", in: editor.view))
        }
        XCTAssertEqual(editor.next, work, "nothing is known, so the list decides")
        XCTAssertTrue(editor.showsMostRoomHelpForTesting, "what most room means is one press away")

        editor.setPick(.inOrder)
        XCTAssertNil(
            ProjectStore.shared.project(withID: projectID)?.defaultAccountsPick,
            "in order is stored as nothing, the answer before there was a choice"
        )
        XCTAssertTrue(try button("project-default-accounts.up.1", in: editor.view).isEnabled)
    }

    func testNextChatMarksTheLoginEachPickWouldStartOn() throws {
        // Both have room; work comes first, and spare is further behind its pace.
        let (editor, _) = try makeEditor(readings: [
            work: usage([fiveHour(0.70)]),
            spare: usage([fiveHour(0.05)])
        ])
        editor.add(work)
        editor.add(spare)
        let marker = L10n.string("Next chat")

        XCTAssertEqual(editor.next, work, "in order, the first login with room")
        XCTAssertEqual(markedRows(in: editor), [0])

        editor.setPick(.mostRoom)
        XCTAssertEqual(editor.next, spare, "in a pool, the login with the most room")
        XCTAssertEqual(markedRows(in: editor), [1])
        let row = editor.listedRowsForTesting[1]
        XCTAssertTrue(
            (row.accessibilityLabel() ?? "").contains(marker),
            "the row is read out with its marker"
        )
        XCTAssertTrue(
            editor.otherRowsForTesting.allSatisfy { !words(in: $0).contains(marker) },
            "a login outside the list is never the next chat"
        )

        // The marker is measured with the name it stands beside, so neither gives way.
        let window = parkedWindow(holding: editor.view)
        window.contentView?.layoutSubtreeIfNeeded()
        let labels = descendants(of: row).compactMap { $0 as? NSTextField }
        let name = try XCTUnwrap(labels.first { $0.stringValue == "codex-spare" })
        let word = try XCTUnwrap(labels.first { $0.stringValue == marker })
        XCTAssertGreaterThanOrEqual(ceil(name.frame.width) + 0.5, ceil(name.intrinsicContentSize.width))
        XCTAssertLessThan(
            name.convert(name.bounds, to: row).maxX,
            word.convert(word.bounds, to: row).minX,
            "the name runs into its marker"
        )
    }

    func testTheTableKeepsItsWidthWhenTheMarkerMovesToALongerName() throws {
        let short = Self.account(.claude, .named("w"), named: "W")
        let long = Self.account(.codex, .named("spare"), named: "Spare with a longer name")
        let (editor, _) = try makeEditor(logins: [short, long], readings: [
            short.id: usage([fiveHour(0.70)]),
            long.id: usage([fiveHour(0.05)])
        ])
        editor.add(short.id)
        editor.add(long.id)
        let inOrder = editor.preferredContentSize.width
        XCTAssertEqual(editor.next, short.id)

        editor.setPick(.mostRoom)
        XCTAssertEqual(editor.next, long.id)
        XCTAssertEqual(
            editor.preferredContentSize.width,
            inOrder,
            "flipping the pick moved the control under the pointer that flipped it"
        )
    }

    private func markedRows(in editor: ProjectDefaultAccountsViewController) -> [Int] {
        let marker = L10n.string("Next chat")
        return editor.listedRowsForTesting.indices.filter {
            words(in: editor.listedRowsForTesting[$0]).contains(marker)
        }
    }

    func testOtherLoginsStandInTheOrderOfTheirPrintedNamesAcrossProviders() throws {
        // The order they came out in before: by provider, then however discovery listed them.
        let logins = [
            Self.account(.claude, .named("daniel"), named: "Daniel Block"),
            Self.account(.claude, .named("gmail"), named: "everlof@gmail.com"),
            Self.account(.claude, .named("rinda01"), named: "rinda01"),
            Self.account(.claude, .named("rinda02"), named: "rinda02"),
            Self.account(.codex, .named("everlof"), named: "Everlof"),
            Self.account(.codex, .named("david"), named: "David"),
            Self.account(.claude, .named("off"), named: "Aardvark", isEnabled: false)
        ]
        let (editor, _) = try makeEditor(logins: logins)

        let names = editor.otherRowsForTesting.map { row in
            logins.first { "project-default-accounts.other.\($0.id.rawValue)" == row.accessibilityIdentifier() }?
                .displayName ?? "?"
        }
        XCTAssertEqual(
            names,
            ["Daniel Block", "David", "Everlof", "everlof@gmail.com", "rinda01", "rinda02"],
            "by the name each row prints, Finder's way, with no provider split and nothing switched off"
        )
        XCTAssertEqual(editor.otherAccountIDs, logins[..<6].sorted {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }.map(\.id))
    }

    func testControlsShowForThePointerAndTheKeyboardAndAreAlwaysThereForVoiceOver() throws {
        let (editor, _) = try makeEditor()
        editor.add(work)
        editor.add(personal)
        let row = editor.listedRowsForTesting[0]
        let remove = try button("project-default-accounts.remove.0", in: row)

        XCTAssertFalse(row.presentsControls)
        XCTAssertEqual(remove.alphaValue, 0, "quiet until the row is relevant")
        XCTAssertFalse(remove.isHidden, "a hidden control leaves the key loop and VoiceOver")
        XCTAssertTrue(remove.isAccessibilityElement())
        XCTAssertEqual(remove.accessibilityTitle(), L10n.format("Remove %@ from the order", "claude-work"))

        // The pointer, as the row's sensor reports it. Revealing builds nothing.
        let rowsBefore = editor.listedRowsForTesting.map(ObjectIdentifier.init)
        let sensor = try XCTUnwrap(descendants(of: row).compactMap { $0 as? HoverTrackingView }.first)
        sensor.onHoverChange?(true)
        XCTAssertTrue(row.presentsControls)
        XCTAssertFalse(editor.listedRowsForTesting[1].presentsControls, "only the row under the pointer")
        XCTAssertEqual(editor.listedRowsForTesting.map(ObjectIdentifier.init), rowsBefore, "hover rebuilt the rows")
        sensor.onHoverChange?(false)
        XCTAssertFalse(row.presentsControls)

        // The keyboard, on a control of the row: shown at once, and gone when it leaves.
        let window = parkedWindow(holding: editor.view)
        XCTAssertTrue(window.makeFirstResponder(remove))
        XCTAssertTrue(row.presentsControls)
        XCTAssertEqual(remove.alphaValue, 1)
        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertFalse(row.presentsControls)
        XCTAssertEqual(remove.alphaValue, 0)
    }

    func testTheKeyboardStaysOnTheLoginItMoved() throws {
        let (editor, projectID) = try makeEditor()
        editor.add(work)
        editor.add(personal)
        editor.add(spare)
        let window = parkedWindow(holding: editor.view)

        XCTAssertTrue(window.makeFirstResponder(try button("project-default-accounts.down.0", in: editor.view)))
        XCTAssertTrue(try button("project-default-accounts.down.0", in: editor.view).performPrimaryAction())
        XCTAssertEqual(ProjectStore.shared.project(withID: projectID)?.defaultAccounts, [personal, work, spare])
        XCTAssertEqual(
            (window.firstResponder as? ThemedIconButton)?.accessibilityIdentifier(),
            "project-default-accounts.down.1",
            "the next press moves the same login again"
        )
        XCTAssertTrue(editor.listedRowsForTesting[1].presentsControls)

        // At the bottom it can go no further, so the keyboard takes the login's next control.
        XCTAssertTrue(try button("project-default-accounts.down.1", in: editor.view).performPrimaryAction())
        XCTAssertEqual(
            (window.firstResponder as? ThemedIconButton)?.accessibilityIdentifier(),
            "project-default-accounts.up.2"
        )

        // Removed, the login joins the others, and the keyboard goes with it to its Add.
        XCTAssertTrue(try button("project-default-accounts.remove.2", in: editor.view).performPrimaryAction())
        XCTAssertEqual(
            (window.firstResponder as? ThemedIconButton)?.accessibilityIdentifier(),
            "project-default-accounts.add.\(work.rawValue)"
        )
    }

    func testAListedLoginThatCannotBeUsedSaysWhyWhereItsCellsWouldBe() throws {
        let logins = [
            Self.account(.claude, .standard),
            Self.account(.claude, .named("claude-work"), isEnabled: false)
        ]
        let gone = AccountID(provider: .claude, handle: .named("claude-gone"))
        let (editor, _) = try makeEditor(logins: logins, readings: [work: usage([fiveHour(0.10)])])
        editor.add(work)
        editor.add(gone)
        editor.add(personal)

        let switchedOff = editor.listedRowsForTesting[0]
        XCTAssertEqual(switchedOff.captionTextForTesting, L10n.string("Switched off"))
        XCTAssertTrue(
            descendants(of: switchedOff).compactMap { $0 as? UsageWindowGlanceCell }.isEmpty,
            "a reading is beside the point for a login nothing can start on"
        )
        XCTAssertEqual(switchedOff.nameColorForTesting, Design.Text.tertiary, "it recedes as an out login does")
        XCTAssertEqual(editor.listedRowsForTesting[1].captionTextForTesting, L10n.string("Login not found"))
        XCTAssertEqual(
            editor.listedRowsForTesting[2].captionTextForTesting,
            L10n.string("Fetching usage…"),
            "a login not read yet says so, as in the fleet"
        )
        XCTAssertEqual(editor.next, personal, "the first login that can start a chat")
        XCTAssertNotNil(control("project-default-accounts.up.1", in: editor.view), "it keeps its place and its controls")

        // No login here has a window column, so nothing stands between a row's name and its
        // controls but its words. AppKit once broke a control's own width to make them fit.
        let window = parkedWindow(holding: editor.view)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(editor.columnHeaderForTesting.namesForTesting.isEmpty)
        for row in editor.listedRowsForTesting {
            let controls = descendants(of: row).compactMap { $0 as? ThemedIconButton }
            XCTAssertEqual(controls.count, 3)
            for control in controls {
                XCTAssertEqual(control.frame.width, Design.Size.inlineButtonTarget, accuracy: 0.5)
            }
            let caption = try XCTUnwrap(
                descendants(of: row).compactMap { $0 as? NSTextField }
                    .first { $0.stringValue == row.captionTextForTesting }
            )
            let firstControl = try XCTUnwrap(controls.map { $0.convert($0.bounds, to: row).minX }.min())
            XCTAssertLessThanOrEqual(caption.convert(caption.bounds, to: row).maxX, firstControl)
        }
    }

    func testBothGroupsShareOneSetOfColumnsAndEveryRowsControlsEndOnOneLine() throws {
        let rinda = Self.account(.claude, .named("rinda01"), named: "rinda01")
        let logins = accounts + [rinda]
        let (editor, _) = try makeEditor(logins: logins, readings: [
            work: usage([fiveHour(0.34), weekly(0.58)]),
            // A long name and a spent week in the other group: the columns are measured over both.
            spare: usage([weekly(1.0, resetsIn: 18 * 3_600)]),
            rinda.id: usage([fiveHour(0.55), weekly(0.78)])
        ])
        editor.add(work)
        let window = parkedWindow(holding: editor.view)
        window.contentView?.layoutSubtreeIfNeeded()

        XCTAssertEqual(editor.columnHeaderForTesting.namesForTesting, ["5h", "7d"])
        let listed = try XCTUnwrap(editor.listedRowsForTesting.first)
        let other = try XCTUnwrap(editor.otherRowsForTesting.first { $0.accessibilityIdentifier().hasSuffix(rinda.id.rawValue) })
        for windowID in [UsageDefaults.fiveHourWindowID, UsageDefaults.weeklyWindowID] {
            let bars = try [listed, other].map { row -> CGFloat in
                let cell = try XCTUnwrap(
                    descendants(of: row).compactMap { $0 as? UsageWindowGlanceCell }
                        .first { $0.windowID == windowID }
                )
                let bar = try XCTUnwrap(cell.barForTesting)
                return bar.convert(bar.bounds, to: editor.view).minX
            }
            XCTAssertEqual(bars[0], bars[1], accuracy: 0.5, "\(windowID) bars stand in two places")
        }

        let ends = descendants(of: editor.view)
            .compactMap { $0 as? ThemedIconButton }
            .filter {
                let id = $0.accessibilityIdentifier()
                return id.hasPrefix("project-default-accounts.remove.") || id.hasPrefix("project-default-accounts.add.")
            }
            .map { $0.convert($0.bounds, to: editor.view).maxX }
        XCTAssertEqual(ends.count, logins.count)
        XCTAssertLessThan((ends.max() ?? 0) - (ends.min() ?? 0), 0.5, "controls end at \(ends)")
        XCTAssertLessThanOrEqual(
            ends.max() ?? 0,
            editor.view.bounds.width - Design.Spacing.inset,
            "the controls stay inside the popover"
        )
    }

    func testThePopoverFollowsTheTablesHeightBothWays() throws {
        let row = Design.AccountUsageFleet.rowHeight
        let (editor, _) = try makeEditor()
        // An empty list's note, the divider and three other logins.
        let empty = editor.preferredContentSize.height

        editor.add(work)
        XCTAssertEqual(editor.preferredContentSize.height, empty - row, accuracy: 0.5)
        editor.add(personal)
        editor.add(spare)
        XCTAssertEqual(
            editor.preferredContentSize.height,
            empty - 2 * row,
            accuracy: 0.5,
            "with every login listed there is no divider either"
        )
        editor.remove(at: 2)
        XCTAssertEqual(
            editor.preferredContentSize.height,
            empty - row,
            accuracy: 0.5,
            "a list that got shorter kept the height it had"
        )
    }

    func testTheMostRoomQuestionMarkStandsBesideTheSentenceItExplains() throws {
        let (editor, _) = try makeEditor()
        editor.setPick(.mostRoom)
        let window = parkedWindow(holding: editor.view)
        window.contentView?.layoutSubtreeIfNeeded()

        let sentence = try XCTUnwrap(
            descendants(of: editor.view).compactMap { $0 as? NSTextField }
                .first { $0.stringValue == ProjectDefaultAccountsPresentation.pickNote(.mostRoom) }
        )
        let help = try XCTUnwrap(
            descendants(of: editor.view).compactMap { $0 as? HelpPopoverButton }
                .first { $0.accessibilityLabel() == L10n.format("%@, help", L10n.string("Most room")) }
        )
        let words = sentence.convert(sentence.bounds, to: editor.view)
        let mark = help.convert(help.bounds, to: editor.view)
        XCTAssertGreaterThanOrEqual(mark.minX, words.maxX - 0.5)
        XCTAssertLessThanOrEqual(
            mark.minX - words.maxX,
            Design.Spacing.medium,
            "the \"?\" stood at the far end of the line, away from what it explains"
        )
    }

    func testALongListScrollsUnderFixedHeadingsRatherThanRunningOffScreen() throws {
        let logins = (0..<40).map { Self.account(.claude, .named("login\($0)")) }
        let (editor, _) = try makeEditor(logins: logins)
        for login in logins.prefix(32) { editor.add(login.id) }

        XCTAssertEqual(editor.list.count, 32)
        XCTAssertEqual(editor.rowsViewportHeightForTesting, Design.AccountUsageFleet.popoverMaximumHeight)
        XCTAssertLessThan(
            editor.preferredContentSize.height,
            Design.AccountUsageFleet.popoverMaximumHeight + 200,
            "the popover is bounded by its viewport, not by its rows"
        )
    }

    func testThePickControlSaysWhatItChooses() throws {
        let (editor, _) = try makeEditor()
        let control = try XCTUnwrap(
            descendants(of: editor.view)
                .compactMap { $0 as? ThemedSegmentedControl }
                .first { $0.accessibilityIdentifier() == "project-default-accounts.pick" }
        )
        XCTAssertEqual(control.selectedIndex, 0)
        XCTAssertEqual(control.accessibilityLabel(), L10n.string("How new chats choose an account"))

        control.onSelect?(1)
        XCTAssertEqual(editor.pick, .mostRoom)
        XCTAssertEqual(control.selectedIndex, 1)
    }

    func testAPhoneThatPredatesThePickCannotResetIt() throws {
        let (editor, projectID) = try makeEditor()
        editor.add(work)
        editor.setPick(.mostRoom)

        XCTAssertEqual(
            ProjectStore.shared.setDefaultAccounts([work], pick: nil, forProjectID: projectID),
            .unchanged
        )
        ProjectStore.shared.setDefaultAccounts(nil, forProjectID: projectID)
        XCTAssertEqual(
            ProjectStore.shared.project(withID: projectID)?.defaultAccountsPick,
            .mostRoom,
            "clearing the list keeps how it is read"
        )
    }

    func testAThemeChangeRestatesTheRowsInPlace() throws {
        let (editor, _) = try makeEditor()
        editor.add(work)
        let before = descendants(of: editor.view).count

        let previous = AppThemePalette.current
        AppThemePalette.set(AppThemeStyles.cyberpunk)
        defer { AppThemePalette.set(previous) }
        NotificationCenter.default.post(AppThemeDidChange(themeID: AppThemeStyles.cyberpunk.id))

        XCTAssertEqual(descendants(of: editor.view).count, before)
        XCTAssertEqual(editor.list, [work])
    }

    func testAReadingForALoginNotShownLeavesTheRowsAlone() throws {
        let (editor, _) = try makeEditor()
        editor.add(work)
        let rows = editor.listedRowsForTesting.map(ObjectIdentifier.init)

        NotificationCenter.default.post(AccountUsageDidChange(
            accountID: AccountID(provider: .claude, handle: .named("elsewhere"))
        ))
        XCTAssertEqual(editor.listedRowsForTesting.map(ObjectIdentifier.init), rows)

        NotificationCenter.default.post(AccountUsageDidChange(accountID: work))
        XCTAssertNotEqual(editor.listedRowsForTesting.map(ObjectIdentifier.init), rows, "a shown login's reading restates it")
    }

    // MARK: - Rendered State

    /// The logins of the approved mockup, with readings that put every state a row has on screen:
    /// room, a week spent (the five hours settled by it), five hours spent, and a codex login.
    private func mockupLogins() -> (logins: [AgentAccount], readings: [AccountID: AccountUsageReading], listed: [AccountID]) {
        let claude: [(String, String)] = [
            ("sonda01", "Sonda01"), ("sonda02", "Sonda02"), ("sonda03", "Sonda03"),
            ("daniel", "Daniel Block"), ("gmail", "everlof@gmail.com"),
            ("rinda01", "rinda01"), ("rinda02", "rinda02")
        ]
        let codex: [(String, String)] = [("sondacodex", "SondaCodex"), ("david", "David"), ("everlof", "Everlof")]
        let logins = claude.map { Self.account(.claude, .named($0.0), named: $0.1) }
            + codex.map { Self.account(.codex, .named($0.0), named: $0.1) }
        func id(_ handle: String) -> AccountID {
            logins.first { $0.handle.name == handle }!.id
        }
        let readings: [AccountID: AccountUsageReading] = [
            id("sonda01"): usage([fiveHour(0.34, resetsIn: 3 * 3_600), weekly(0.58)]),
            id("sonda02"): usage([fiveHour(0.10, resetsIn: 2 * 3_600), weekly(1.0, resetsIn: 18 * 3_600 + 42 * 60)]),
            id("sonda03"): usage([fiveHour(1.0, resetsIn: 42 * 60), weekly(0.66)]),
            id("sondacodex"): usage([fiveHour(0.12, resetsIn: 3 * 3_600), weekly(0.40)]),
            id("daniel"): usage([fiveHour(0.08), weekly(0.22)]),
            id("david"): usage([fiveHour(0.0), weekly(0.05)]),
            id("everlof"): usage([fiveHour(0.30), weekly(0.61)]),
            id("gmail"): usage([fiveHour(0.20, resetsIn: 3 * 3_600), weekly(1.0, resetsIn: 2 * 86_400 + 4 * 3_600)]),
            id("rinda01"): usage([fiveHour(0.55), weekly(0.78)]),
            id("rinda02"): usage([fiveHour(1.0, resetsIn: 3 * 3_600 + 10 * 60), weekly(0.49)])
        ]
        return (logins, readings, ["sonda01", "sonda02", "sonda03", "sondacodex"].map(id))
    }

    func testRendersTheEditorToImages() throws {
        let fixture = mockupLogins()
        try FileManager.default.createDirectory(at: Render.directory, withIntermediateDirectories: true)
        let previousTheme = AppThemePalette.current
        defer { AppThemePalette.set(previousTheme) }

        let passes: [(name: String, theme: AppTheme, appearance: NSAppearance.Name)] = [
            ("light", .system, .aqua),
            ("dark", .system, .darkAqua),
            ("cyberpunk", AppThemeStyles.cyberpunk, .darkAqua),
            ("win98", AppThemeStyles.win98, .aqua)
        ]
        for pass in passes {
            AppThemePalette.set(pass.theme)
            let (editor, _) = try makeEditor(logins: fixture.logins, readings: fixture.readings)
            fixture.listed.forEach(editor.add)
            for (mode, pick) in [("in-order", ProjectAccountPick.inOrder), ("most-room", .mostRoom)] {
                editor.setPick(pick)
                // The first row as the pointer leaves it, so its controls are in the picture.
                let first = try XCTUnwrap(editor.listedRowsForTesting.first)
                try XCTUnwrap(descendants(of: first).compactMap { $0 as? HoverTrackingView }.first)
                    .onHoverChange?(true)
                try write(editor, appearance: pass.appearance, to: "project-default-accounts-\(mode)-\(pass.name).png")
                assertNothingTruncatesOrOverlaps(in: editor)
            }
        }
    }

    func testRendersTheStatesARowCanBeInToImages() throws {
        let logins = [
            Self.account(.claude, .named("sonda01"), named: "Sonda01"),
            Self.account(.claude, .named("sonda02"), named: "Sonda02", isEnabled: false),
            Self.account(.codex, .named("sondacodex"), named: "SondaCodex")
        ]
        let gone = AccountID(provider: .claude, handle: .named("sonda04"))
        try FileManager.default.createDirectory(at: Render.directory, withIntermediateDirectories: true)
        // The system theme, whatever the host was left on: a render is compared with the last.
        let previousTheme = AppThemePalette.current
        AppThemePalette.set(.system)
        defer { AppThemePalette.set(previousTheme) }
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let (editor, _) = try makeEditor(logins: logins, readings: [
                logins[0].id: usage([fiveHour(0.34), weekly(0.58)])
            ])
            [logins[0].id, logins[1].id, gone, logins[2].id].forEach(editor.add)
            try write(editor, appearance: appearance, to: "project-default-accounts-states-\(name).png")

            let (empty, _) = try makeEditor(logins: logins, readings: [
                logins[0].id: usage([fiveHour(0.34), weekly(0.58)])
            ])
            try write(empty, appearance: appearance, to: "project-default-accounts-empty-\(name).png")
        }
    }

    /// Draws the editor the way its popover shows it: on the elevated surface the popover's
    /// chrome supplies, in an unshown window parked off every display.
    private func write(
        _ editor: ProjectDefaultAccountsViewController,
        appearance name: NSAppearance.Name,
        to file: String
    ) throws {
        let appearance = try XCTUnwrap(NSAppearance(named: name))
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            let content = editor.view
            let host = NSView(frame: NSRect(origin: .zero, size: editor.preferredContentSize))
            host.appearance = appearance
            // System's panel token is a translucent wash; the popover's own chrome is the opaque
            // elevated surface under it.
            host.applySurface(fill: Design.Surface.elevated, radius: .fixed(0))
            content.removeFromSuperview()
            content.appearance = appearance
            content.translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(content)
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: host.topAnchor),
                content.bottomAnchor.constraint(equalTo: host.bottomAnchor),
                content.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: host.trailingAnchor)
            ])
            let window = NSWindow(
                contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: host.bounds.size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = appearance
            window.contentView = host
            AppThemeRefresh.repaint(host)
            host.layoutSubtreeIfNeeded()
            // A revealed row fades its controls in; let the fade finish before the picture.
            RunLoop.current.run(until: Date().addingTimeInterval(Design.Motion.quick + 0.1))
            AppThemeRefresh.repaint(host)
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        let url = Render.directory.appendingPathComponent(file)
        try XCTUnwrap(data, "the editor did not render \(file)").write(to: url)
    }

    /// What a render of this would show first if it went wrong: a name cut short beside its
    /// marker, a control over a reading, or the table wider than the popover.
    private func assertNothingTruncatesOrOverlaps(
        in editor: ProjectDefaultAccountsViewController,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let root = editor.view
        for row in editor.listedRowsForTesting + editor.otherRowsForTesting {
            let labels = descendants(of: row)
                .compactMap { $0 as? NSTextField }
                .filter { !$0.isHiddenOrHasHiddenAncestor && !$0.stringValue.isEmpty }
            for label in labels {
                XCTAssertGreaterThanOrEqual(
                    ceil(label.frame.width) + 0.5,
                    ceil(label.intrinsicContentSize.width),
                    "\"\(label.stringValue)\" is cut short",
                    file: file,
                    line: line
                )
            }
            let controls = descendants(of: row).compactMap { $0 as? ThemedIconButton }
                .map { $0.convert($0.bounds, to: root) }
            let content = (labels.map { $0 as NSView } + descendants(of: row).compactMap { $0 as? UsageWindowGlanceCell })
                .map { $0.convert($0.bounds, to: root) }
            for control in controls {
                XCTAssertFalse(
                    content.contains { $0.intersects(control.insetBy(dx: 1, dy: 1)) },
                    "a control stands over what its row reads out",
                    file: file,
                    line: line
                )
                XCTAssertLessThanOrEqual(control.maxX, root.bounds.width, file: file, line: line)
            }
        }
    }
}
