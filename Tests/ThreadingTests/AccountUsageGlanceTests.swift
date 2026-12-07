import AppKit
import XCTest
@testable import Threading

/// The all-account fleet read as a glance: one line per login, one column per window, every
/// column's bars and resets in one place, and a spent window saying how long until it is back
/// rather than how full it is.
@MainActor
final class AccountUsageGlanceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - The window cell

    func testACellReadsUsageAgainstTimeAndSaysWhenItsWindowResets() throws {
        let resetsAt = now.addingTimeInterval(9_000)
        let cell = UsageWindowGlanceCell(
            window: fiveHour(0.10, resetsIn: 9_000),
            now: now,
            columns: .measured(for: [], now: now)
        )

        XCTAssertEqual(cell.valueTextForTesting, "10%")
        XCTAssertEqual(
            cell.momentTextForTesting,
            UsageFormat.glanceMoment(resetsAt, from: now),
            "a window with room says when it resets, not only a spent one"
        )
        XCTAssertEqual(cell.countdownTextForTesting, "", "the wait is a spent window's reading")
        // Two and a half hours of five are gone: the time mark stands half way along the bar,
        // well ahead of a tenth of the fill.
        let bar = try XCTUnwrap(cell.barForTesting)
        XCTAssertEqual(bar.fraction, 0.10, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(bar.timeMark), 0.5, accuracy: 0.001)
        XCTAssertEqual(
            cell.toolTip,
            "5-hour 10%\nResets in 2h 30m · \(UsageFormat.absolute(resetsAt, from: now))",
            "the tooltip names the window its column heads and carries the reset in full"
        )
    }

    func testAWindowThatStatesNoResetLeavesItsMomentEmpty() {
        let unstated = AccountUsage.Window(
            id: UsageDefaults.weeklyWindowID,
            label: UsageDefaults.weeklyLabel,
            fraction: 0.40,
            resetsAt: nil,
            windowDuration: UsageDefaults.sevenDaySeconds
        )
        let cell = UsageWindowGlanceCell(
            window: unstated,
            now: now,
            columns: .measured(for: [], now: now)
        )

        XCTAssertEqual(cell.valueTextForTesting, "40%")
        XCTAssertEqual(cell.momentTextForTesting, "", "a reset nobody stated is not invented")
        XCTAssertNil(cell.momentForTesting)
    }

    func testACellIsReadOutOnceAsOneSentence() {
        let cell = UsageWindowGlanceCell(
            window: fiveHour(0.10, resetsIn: 9_000),
            now: now,
            columns: .measured(for: [], now: now)
        )

        XCTAssertTrue(cell.isAccessibilityElement())
        XCTAssertEqual(
            cell.accessibilityLabel(),
            "5-hour 10% · Resets in 2h 30m · \(UsageFormat.absolute(now.addingTimeInterval(9_000), from: now))"
        )
        XCTAssertFalse(
            cell.subviews.contains { $0.isAccessibilityElement() },
            "a cell read as one sentence must not read its parts again after it"
        )
    }

    func testASpentWindowSaysWhenItIsBackInsteadOfHowFullItIs() {
        let resetsAt = now.addingTimeInterval(2 * 86_400 - 3_600)
        let spent = weekly(1.0, resetsIn: 2 * 86_400 - 3_600)
        let cell = UsageWindowGlanceCell(
            window: spent,
            reading: .returns(resetsAt),
            now: now,
            columns: .measured(for: [item("out", windows: [spent])], now: now)
        )

        XCTAssertNil(cell.barForTesting, "a full bar says only that the window is full")
        XCTAssertEqual(cell.valueTextForTesting, "")
        XCTAssertEqual(cell.countdownTextForTesting, "1d 23h")
        XCTAssertEqual(cell.momentTextForTesting, UsageFormat.glanceMoment(resetsAt, from: now))
        XCTAssertEqual(
            cell.accessibilityLabel(),
            "Weekly 100% · Resets in 1d 23h · \(UsageFormat.absolute(resetsAt, from: now))",
            "what the cell stops drawing is still what it is read out as"
        )
    }

    func testASettledWindowDrawsNothingAndIsStillOneHoverAway() {
        let cell = UsageWindowGlanceCell(
            window: scoped("Fable", 0.70, resetsIn: 86_400),
            reading: .settled,
            now: now,
            columns: .measured(for: [], now: now)
        )

        XCTAssertNil(cell.barForTesting)
        XCTAssertEqual(cell.valueTextForTesting, "")
        XCTAssertEqual(cell.countdownTextForTesting, "")
        XCTAssertEqual(cell.momentTextForTesting, "", "it is empty again before the login is back")
        XCTAssertEqual(cell.toolTip?.hasPrefix("Weekly · Fable 70%"), true)
    }

    func testTheResetMomentLeavesTomorrowToTheCountdown() {
        let time = DateFormatter()
        time.timeStyle = .short
        time.dateStyle = .none
        let weekday = DateFormatter()
        weekday.dateFormat = "EEE"

        let overnight = now.addingTimeInterval(21 * 3_600)
        XCTAssertEqual(UsageFormat.glanceMoment(overnight, from: now), time.string(from: overnight))

        let later = now.addingTimeInterval(3 * 86_400)
        XCTAssertEqual(
            UsageFormat.glanceMoment(later, from: now),
            "\(weekday.string(from: later)) \(time.string(from: later))"
        )
    }

    // MARK: - What a row says

    func testALoginSpentOnAnAccountWideWindowSaysOnlyWhenItIsBack() {
        let back = now.addingTimeInterval(2 * 86_400)
        let row = AccountUsageFleetRow(usage: usage([
            fiveHour(0.20, resetsIn: 3_600),
            weekly(1.0, resetsIn: 2 * 86_400),
            scoped("Fable", 0.70, resetsIn: 2 * 86_400)
        ]), now: now)

        XCTAssertTrue(row.isOut)
        XCTAssertEqual(row.returnsAt, back)
        // The short window and the model's reset by then, so how full they are cannot matter.
        XCTAssertEqual(row.entries.map(\.cell), [.settled, .returns(back), .settled])
    }

    func testAWindowSpentForOneModelLeavesTheLoginUsable() {
        let back = now.addingTimeInterval(3 * 86_400)
        // 99.6% prints as 100%, and a row never draws a full bar beside a reset it could state.
        let row = AccountUsageFleetRow(usage: usage([
            fiveHour(0.02, resetsIn: 3_600),
            weekly(0.87, resetsIn: 3 * 86_400),
            scoped("Fable", 0.996, resetsIn: 3 * 86_400)
        ]), now: now)

        XCTAssertFalse(row.isOut)
        XCTAssertNil(row.returnsAt)
        XCTAssertEqual(row.entries.map(\.cell), [.gauge, .gauge, .returns(back)])
    }

    func testAWindowThatOutlastsTheOneHoldingTheLoginOutIsStillRead() {
        let back = now.addingTimeInterval(3_600)
        let row = AccountUsageFleetRow(usage: usage([
            fiveHour(1.0, resetsIn: 3_600),
            weekly(0.60, resetsIn: 3 * 86_400)
        ]), now: now)

        XCTAssertTrue(row.isOut)
        XCTAssertEqual(row.returnsAt, back)
        // In an hour the login is back with whatever the week has left, so that is still read.
        XCTAssertEqual(row.entries.map(\.cell), [.returns(back), .gauge])
    }

    func testALoginSpentOnTwoAccountWideWindowsIsBackWithTheLaterOne() {
        let back = now.addingTimeInterval(2 * 86_400)
        let row = AccountUsageFleetRow(usage: usage([
            fiveHour(1.0, resetsIn: 3_600),
            weekly(1.0, resetsIn: 2 * 86_400)
        ]), now: now)

        XCTAssertEqual(row.returnsAt, back)
        XCTAssertEqual(row.entries.map(\.cell), [.settled, .returns(back)])
    }

    func testASpentWindowThatStatesNoResetIsStillGauged() {
        let unstated = AccountUsage.Window(
            id: UsageDefaults.weeklyWindowID,
            label: UsageDefaults.weeklyLabel,
            fraction: 1.0,
            resetsAt: nil,
            windowDuration: UsageDefaults.sevenDaySeconds
        )
        let row = AccountUsageFleetRow(usage: usage([
            fiveHour(0.20, resetsIn: 3_600), unstated
        ]), now: now)

        XCTAssertTrue(row.isOut)
        XCTAssertNil(row.returnsAt, "a return nobody stated is not invented")
        XCTAssertEqual(row.entries.map(\.cell), [.gauge, .gauge])
    }

    // MARK: - The fleet's columns

    func testColumnsReadAccountWideBeforeModelScopedAndShorterBeforeLonger() {
        // Reported in no particular order, across two providers.
        let items = [
            item("one", windows: [scoped("Sonnet", 0.1, resetsIn: 90_000), weekly(0.2, resetsIn: 90_000)]),
            item("two", provider: .codex, windows: [weekly(0.3, resetsIn: 80_000), fiveHour(0.4, resetsIn: 9_000)]),
            item("three", windows: [scoped("Fable", 0.5, resetsIn: 90_000)])
        ]

        XCTAssertEqual(
            AccountUsageFleetColumns.measured(for: items, now: now).visibleWindowNames,
            ["5h", "7d", "7d Fable", "7d Sonnet"]
        )
    }

    func testEveryBarInAColumnStartsAndEndsInTheSamePlaceUnderItsHeading() throws {
        // Names of different lengths, a login the chat can move to, the chat's own, one with a
        // window no other has, one with a single window, and one not read yet.
        let items = [
            item("rinda01", isCurrent: true, windows: [
                fiveHour(0.10, resetsIn: 9_000), weekly(0.62, resetsIn: 254_000)
            ]),
            item("everlof@example.com", allowsHandoff: true, windows: [
                fiveHour(0.02, resetsIn: 17_400), weekly(0, resetsIn: 518_000),
                scoped("Opus", 0.41, resetsIn: 345_600)
            ]),
            item("solo", provider: .codex, windows: [weekly(0.52, resetsIn: 90_000)]),
            item("Nova Hartley", reading: .notFetched)
        ]
        let fleet = popoverFleet(items)

        let header = fleet.columnHeaderForTesting
        XCTAssertEqual(header.namesForTesting, ["5h", "7d", "7d Opus"])
        let cells = (0..<items.count).flatMap { fleet.glanceCellsForTesting(row: $0) }
        fleet.layoutSubtreeIfNeeded()
        XCTAssertEqual(cells.count, 6)

        var barsByWindow: [String: [NSRect]] = [:]
        for cell in cells {
            let bar = try XCTUnwrap(cell.barForTesting)
            barsByWindow[cell.windowID, default: []].append(bar.convert(bar.bounds, to: fleet))
        }
        XCTAssertEqual(barsByWindow["5h"]?.count, 2)
        XCTAssertEqual(barsByWindow["7d"]?.count, 3, "a login with one window puts it under its own heading")
        for (index, window) in ["5h", "7d", "Opus"].enumerated() {
            let bars = try XCTUnwrap(barsByWindow[window])
            let first = try XCTUnwrap(bars.first)
            XCTAssertGreaterThanOrEqual(
                first.width,
                Design.AccountUsageFleet.minimumBarWidth,
                "the columns left no bar worth comparing"
            )
            for bar in bars {
                XCTAssertEqual(bar.minX, first.minX, accuracy: 0.5)
                XCTAssertEqual(bar.width, first.width, accuracy: 0.5)
            }
            let heading = header.convert(header.headingRectForTesting(index), to: fleet)
            XCTAssertEqual(heading.minX, first.minX, accuracy: 0.5, "\(window) is not under its heading")
        }
        let starts = ["5h", "7d", "Opus"].compactMap { barsByWindow[$0]?.first?.minX }
        XCTAssertEqual(starts, starts.sorted())
        XCTAssertEqual(Set(starts).count, 3)
    }

    func testEveryResetInAColumnStartsInOnePlaceAfterABarOrAWait() throws {
        // Under the week: a login with room, one nearly spent, and one out until its week
        // resets. Under the model's week: one with room beside one spent for that model.
        let items = [
            item("roomy", windows: [
                weekly(0.12, resetsIn: 254_000), scoped("Fable", 0.30, resetsIn: 254_000)
            ]),
            item("tight", windows: [
                weekly(0.97, resetsIn: 90_000), scoped("Fable", 1.0, resetsIn: 90_000)
            ]),
            item("out", windows: [weekly(1.0, resetsIn: 2 * 86_400 - 3_600)])
        ]
        let fleet = popoverFleet(items)
        let cells = (0..<items.count).flatMap { fleet.glanceCellsForTesting(row: $0) }
        fleet.layoutSubtreeIfNeeded()

        var readingEnds: [String: [CGFloat]] = [:]
        var momentStarts: [String: [CGFloat]] = [:]
        for cell in cells {
            let figure = try XCTUnwrap(cell.figureForTesting, "a \(cell.windowID) cell read nothing")
            let moment = try XCTUnwrap(cell.momentForTesting, "a \(cell.windowID) cell left out its reset")
            XCTAssertEqual(figure.alignment, .right, "a percentage and a wait end where the column's do")
            XCTAssertGreaterThanOrEqual(
                moment.frame.width,
                moment.intrinsicContentSize.width - 0.5,
                "\(moment.stringValue) was cut short"
            )
            let figureFrame = cell.convert(figure.frame, to: fleet)
            let momentFrame = cell.convert(moment.frame, to: fleet)
            XCTAssertLessThan(figureFrame.maxX, momentFrame.minX, "the reset ran into the reading")
            readingEnds[cell.windowID, default: []].append(figureFrame.maxX)
            momentStarts[cell.windowID, default: []].append(momentFrame.minX)
        }
        XCTAssertEqual(readingEnds[UsageDefaults.weeklyWindowID]?.count, 3)
        XCTAssertEqual(readingEnds["Fable"]?.count, 2)
        for window in [UsageDefaults.weeklyWindowID, "Fable"] {
            let ends = try XCTUnwrap(readingEnds[window])
            let starts = try XCTUnwrap(momentStarts[window])
            for end in ends { XCTAssertEqual(end, ends[0], accuracy: 0.5, "\(window) readings end apart") }
            for start in starts {
                XCTAssertEqual(start, starts[0], accuracy: 0.5, "\(window) resets start apart")
            }
        }
    }

    func testAWindowNoLoginHadBeforeAddsAColumnToEveryRowOnScreen() throws {
        let plain = [
            item("alpha", windows: [fiveHour(0.10, resetsIn: 9_000), weekly(0.40, resetsIn: 90_000)]),
            item("beta", windows: [fiveHour(0.20, resetsIn: 9_000), weekly(0.50, resetsIn: 90_000)])
        ]
        let fleet = popoverFleet(plain)
        let before = fleet.columnsForTesting
        let widthBefore = fleet.preferredWidth

        // A model-scoped window arrives for one login after the fleet opened.
        let replacement = AccountUsageReading.current(usage([
            fiveHour(0.10, resetsIn: 9_000), weekly(0.40, resetsIn: 90_000),
            scoped("Sonnet", 0.30, resetsIn: 90_000)
        ]))
        XCTAssertTrue(fleet.update(reading: replacement, for: plain[0].account.id))

        let after = fleet.columnsForTesting
        XCTAssertEqual(after.visibleWindowNames, ["5h", "7d", "7d Sonnet"])
        XCTAssertEqual(fleet.columnHeaderForTesting.namesForTesting, ["5h", "7d", "7d Sonnet"])
        XCTAssertEqual(
            fleet.preferredWidth - widthBefore,
            after.cell + Design.AccountUsageFleet.columnGap,
            accuracy: 0.5,
            "a host sized to the fleet has to grow by exactly the column"
        )
        XCTAssertEqual(after.cell, before.cell, accuracy: 0.5)
        XCTAssertEqual(fleet.glanceCellsForTesting(row: 0).count, 3)
        XCTAssertEqual(fleet.glanceCellsForTesting(row: 1).count, 2)
    }

    func testWindowsPastTheHostsWidthAreCountedAtTheEndOfTheRow() throws {
        let items = [
            item("many", windows: [
                fiveHour(0.10, resetsIn: 9_000), weekly(0.40, resetsIn: 90_000),
                scoped("Fable", 0.30, resetsIn: 90_000), scoped("Opus", 0.20, resetsIn: 90_000),
                scoped("Sonnet", 0.10, resetsIn: 90_000)
            ]),
            item("few", windows: [weekly(0.40, resetsIn: 90_000)])
        ]
        let roomy = AccountUsageFleetColumns.measured(for: items, now: now)
        XCTAssertEqual(roomy.visibleWindowNames.count, 5)

        // Room for three columns and the count of the rest, but not for a fourth.
        var cramped = roomy
        let threeColumns = roomy.rowWidth - 2 * (roomy.cell + Design.AccountUsageFleet.columnGap)
        XCTAssertTrue(cramped.fit(rowWidth: threeColumns + 60))
        XCTAssertEqual(cramped.visibleWindowNames, ["5h", "7d", "7d Fable"])
        XCTAssertLessThanOrEqual(cramped.rowWidth, threeColumns + 60)
        XCTAssertEqual(AccountUsageFleetColumns.note(for: items[0], columns: cramped, now: now), "+2")
        XCTAssertEqual(AccountUsageFleetColumns.note(for: items[1], columns: cramped, now: now), "")
        XCTAssertGreaterThan(cramped.note, 0)

        // A fleet told how wide its host may grow asks for no more than that.
        let fleet = AccountUsageFleetView(
            maximumHeight: 600,
            maximumWidth: threeColumns + 60,
            limitsProvider: { _ in [] }
        )
        fleet.show(items, at: now)
        XCTAssertEqual(fleet.columnsForTesting.visibleWindowNames, ["5h", "7d", "7d Fable"])
        XCTAssertLessThanOrEqual(fleet.preferredWidth, threeColumns + 60)
        fleet.frame = NSRect(x: 0, y: 0, width: fleet.preferredWidth, height: 200)
        fleet.layoutSubtreeIfNeeded()
        XCTAssertEqual(fleet.rowViewForTesting(row: 1)?.noteTextForTesting, "+2")
    }

    func testThreeWindowsAndTheirResetsFitThePopoverBesideTheLongestName() {
        // The widest ordinary row: a name past the identity column's ceiling, the move beside
        // it, a reading old enough to say its age, and the three windows a Claude login reports,
        // one of them spent. Its resets name weekdays, the widest moment a week prints.
        let longest = item(
            "a login whose name runs past the column",
            allowsHandoff: true,
            observedAgo: 2 * 3_600,
            windows: [
                fiveHour(0.10, resetsIn: 9_000), weekly(0.62, resetsIn: 254_000),
                scoped("Fable", 1.0, resetsIn: 6 * 86_400 + 82_800)
            ]
        )
        let rowWidth = Design.AccountUsageFleet.popoverMaximumWidth - Design.Spacing.inset * 2
        var columns = AccountUsageFleetColumns.measured(for: [longest], now: now)
        columns.fit(rowWidth: rowWidth)
        XCTAssertEqual(columns.visibleWindowNames, ["5h", "7d", "7d Fable"])
        XCTAssertGreaterThan(columns.note, 0, "the fixture lost the age it is sized with")

        // A project's default accounts edit the same rows, with controls at each one's end.
        let fresh = item("a login whose name runs past the column", windows: [
            fiveHour(0.10, resetsIn: 9_000), weekly(0.62, resetsIn: 254_000),
            scoped("Fable", 0.40, resetsIn: 254_000)
        ])
        var edited = AccountUsageFleetColumns.measured(for: [fresh], now: now)
        edited.controls = AccountUsageFleetColumns.controlColumnWidth(
            holding: ProjectDefaultAccountsEditorDefaults.controlsPerRow
        )
        edited.fit(rowWidth: ProjectDefaultAccountsEditorDefaults.maximumRowWidth)
        XCTAssertEqual(
            edited.visibleWindowNames,
            ["5h", "7d", "7d Fable"],
            "an editor's controls pushed a window out of its rows"
        )
    }

    func testASettingsPageShowsTheColumnsItsWidthHasRoomFor() {
        let items = [
            item("many", windows: [
                fiveHour(0.10, resetsIn: 9_000), weekly(0.40, resetsIn: 90_000),
                scoped("Fable", 0.30, resetsIn: 90_000), scoped("Opus", 0.20, resetsIn: 90_000)
            ])
        ]
        let fleet = AccountUsageFleetView(scrollHost: .nestedPage, limitsProvider: { _ in [] })
        fleet.show(items, at: now)
        let all = fleet.columnsForTesting
        XCTAssertEqual(all.visibleWindowNames.count, 4)

        fleet.frame = NSRect(x: 0, y: 0, width: all.rowWidth + 200, height: 200)
        fleet.layoutSubtreeIfNeeded()
        XCTAssertEqual(fleet.columnsForTesting.visibleWindowNames.count, 4, "a wide page hid a column")

        fleet.frame = NSRect(x: 0, y: 0, width: all.rowWidth - 60, height: 200)
        fleet.layoutSubtreeIfNeeded()
        XCTAssertLessThan(fleet.columnsForTesting.visibleWindowNames.count, 4)
        XCTAssertLessThanOrEqual(fleet.columnsForTesting.rowWidth, all.rowWidth - 60)
        XCTAssertEqual(
            fleet.columnHeaderForTesting.namesForTesting,
            fleet.columnsForTesting.visibleWindowNames
        )
    }

    // MARK: - Height

    func testEveryLoginIsOneLineHoweverManyWindowsItHas() {
        let fleet = AccountUsageFleetView(scrollHost: .nestedPage, limitsProvider: { _ in [] })
        let rowHeight = Design.AccountUsageFleet.rowHeight
        fleet.show([item("two", windows: [
            fiveHour(0.1, resetsIn: 9_000), weekly(0.2, resetsIn: 90_000)
        ])], at: now)
        XCTAssertEqual(fleet.viewportHeightForTesting, rowHeight, accuracy: 0.5)

        fleet.show([item("three", windows: [
            fiveHour(0.1, resetsIn: 9_000), weekly(0.2, resetsIn: 90_000),
            scoped("Opus", 0.3, resetsIn: 90_000)
        ])], at: now)
        XCTAssertEqual(fleet.viewportHeightForTesting, rowHeight, accuracy: 0.5)

        fleet.show([item("unread", reading: .notFetched), item("also unread", reading: .notFetched)], at: now)
        XCTAssertEqual(fleet.viewportHeightForTesting, 2 * rowHeight, accuracy: 0.5)
    }

    func testEighteenLoginsFitThePopoverWithoutScrolling() {
        let items = (0..<18).map { index in
            item("login-\(index)", windows: [
                fiveHour(Double(index) / 20, resetsIn: 9_000),
                weekly(Double(index) / 19, resetsIn: 254_000),
                scoped("Fable", Double(index) / 18, resetsIn: 254_000)
            ])
        }
        let fleet = AccountUsageFleetView(
            maximumHeight: Design.AccountUsageFleet.popoverMaximumHeight,
            limitsProvider: { _ in [] }
        )
        fleet.show(items, at: now)

        XCTAssertEqual(
            fleet.viewportHeightForTesting,
            18 * Design.AccountUsageFleet.rowHeight,
            accuracy: 0.5,
            "eighteen logins with three windows each had to be scrolled to"
        )
        XCTAssertLessThanOrEqual(
            fleet.viewportHeightForTesting,
            Design.AccountUsageFleet.popoverMaximumHeight
        )
    }

    // MARK: - Identity, actions and the summary

    func testARowIsReadAsWhoseItIsAndHowFresh() {
        let current = item("rinda01", isCurrent: true, windows: [fiveHour(0.10, resetsIn: 9_000)])
        let row = AccountUsageFleetRowView(
            item: current,
            now: now,
            limits: [],
            columns: .measured(for: [current], now: now)
        )

        XCTAssertEqual(
            row.accessibilityLabel(),
            "\(current.account.provider.displayName), rinda01, Current · Max · just now"
        )
        XCTAssertTrue(
            descendants(of: row).contains { ($0 as? NSTextField)?.stringValue == "Current" },
            "the chat's own login is marked where its name puts it"
        )
    }

    func testALoginThatIsOutRecedesSoTheOnesWithRoomReadFirst() {
        let out = item("out", windows: [weekly(1.0, resetsIn: 90_000)])
        let modelOnly = item("model", windows: [
            weekly(0.40, resetsIn: 90_000), scoped("Fable", 1.0, resetsIn: 90_000)
        ])
        let columns = AccountUsageFleetColumns.measured(for: [out, modelOnly], now: now)

        let outRow = AccountUsageFleetRowView(item: out, now: now, limits: [], columns: columns)
        let modelRow = AccountUsageFleetRowView(item: modelOnly, now: now, limits: [], columns: columns)

        XCTAssertEqual(outRow.nameColorForTesting, Design.Text.tertiary)
        XCTAssertEqual(
            modelRow.nameColorForTesting,
            Design.Text.label,
            "a login out for one model can still take work"
        )
    }

    func testARowSaysHowOldItsReadingIsOnlyOnceThatMatters() {
        let fresh = item("fresh", windows: [weekly(0.40, resetsIn: 90_000)])
        let aged = item("aged", observedAgo: 2 * 86_400, windows: [weekly(0.40, resetsIn: 90_000)])
        let kept = AccountUsageFleetItem(
            account: fresh.account,
            reading: .stale(usage([weekly(0.40, resetsIn: 90_000)]), error: .noCredential("fixture")),
            isCurrent: false,
            allowsHandoff: false
        )

        XCTAssertNil(fresh.freshnessNote(at: now), "every row saying \"just now\" was most of what the rows said")
        XCTAssertEqual(aged.freshnessNote(at: now), "2d ago")
        XCTAssertEqual(kept.freshnessNote(at: now), "just now · stale")

        XCTAssertEqual(AccountUsageFleetColumns.measured(for: [fresh], now: now).note, 0)
        let columns = AccountUsageFleetColumns.measured(for: [fresh, aged], now: now)
        XCTAssertGreaterThan(columns.note, 0)
        let row = AccountUsageFleetRowView(item: aged, now: now, limits: [], columns: columns)
        XCTAssertEqual(row.noteTextForTesting, "2d ago")
    }

    func testTheMoveButtonMovesTheChatToThatLogin() throws {
        let destination = item("everlof", allowsHandoff: true, windows: [fiveHour(0.02, resetsIn: 9_000)])
        let row = AccountUsageFleetRowView(
            item: destination,
            now: now,
            limits: [],
            columns: .measured(for: [destination], now: now)
        )
        var moved: [AccountID] = []
        row.onHandoff = { moved.append($0.id) }

        let button = try XCTUnwrap(descendants(of: row).compactMap { $0 as? ThemedIconButton }.first {
            $0.accessibilityIdentifier() == "usage.handoff.\(destination.account.id.rawValue)"
        })
        XCTAssertEqual(button.toolTip, "Move to Account")
        XCTAssertTrue(button.performPrimaryAction())
        XCTAssertEqual(moved, [destination.account.id])
    }

    func testTheSummaryNamesTheLoginThatIsBackFirst() {
        let fleet = AccountUsageFleetView(maximumHeight: 300, limitsProvider: { _ in [] })
        fleet.show([
            item("ready", windows: [fiveHour(0.4, resetsIn: 1_800)])
        ], at: now)
        XCTAssertEqual(fleet.summaryReturnForTesting, "", "nobody is out, so there is nothing to wait for")

        fleet.show([
            item("ready", windows: [fiveHour(0.4, resetsIn: 1_800)]),
            item("later", windows: [weekly(1.0, resetsIn: 3 * 86_400)]),
            item("sooner", windows: [weekly(1.0, resetsIn: 2 * 86_400 - 3_600)])
        ], at: now)
        XCTAssertEqual(fleet.summaryReturnForTesting, "sooner back in 1d 23h")
    }

    // MARK: - Live theme switch

    func testALiveThemeSwitchMeasuresTheColumnsAgain() throws {
        let previous = AppThemePalette.current
        defer { AppThemePalette.set(previous) }
        AppThemePalette.set(.system)
        // Long enough to clear the identity column's floor in both themes and short enough to
        // stay under its ceiling, so the column can only come out the same if nothing measured
        // it again.
        let items = [
            item("a rather wide name", windows: [
                fiveHour(0.10, resetsIn: 9_000), weekly(0.62, resetsIn: 254_000)
            ]),
            item("short", windows: [fiveHour(0.30, resetsIn: 3_000)])
        ]
        let fleet = popoverFleet(items)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: fleet.frame.width, height: fleet.frame.height),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        defer { window.orderOut(nil) }
        window.contentView?.addSubview(fleet)
        let systemColumns = fleet.columnsForTesting
        var widthChanges = 0
        fleet.onPreferredWidthChange = { widthChanges += 1 }

        // Cyberpunk sets prose in a monospaced face, so every name measures differently.
        AppThemePalette.set(AppThemeStyles.cyberpunk)
        AppThemeRefresh.repaint(fleet)

        XCTAssertEqual(fleet.columnsForTesting, AccountUsageFleetColumns.measured(for: items, now: now))
        XCTAssertNotEqual(fleet.columnsForTesting, systemColumns)
        XCTAssertGreaterThan(widthChanges, 0, "a host sized to the fleet was not told its width moved")
        let cells = (0..<items.count).flatMap { fleet.glanceCellsForTesting(row: $0) }
        fleet.layoutSubtreeIfNeeded()
        let fiveHourBars = try cells.filter { $0.windowID == UsageDefaults.fiveHourWindowID }.map {
            let bar = try XCTUnwrap($0.barForTesting)
            return bar.convert(bar.bounds, to: fleet)
        }
        XCTAssertEqual(fiveHourBars.count, 2)
        let first = try XCTUnwrap(fiveHourBars.first)
        for bar in fiveHourBars {
            XCTAssertEqual(bar.minX, first.minX, accuracy: 0.5)
            XCTAssertEqual(bar.width, first.width, accuracy: 0.5)
        }
    }

    // MARK: - Fixtures

    /// The fleet at the width its own columns ask for, the way the popover sizes it.
    private func popoverFleet(_ items: [AccountUsageFleetItem]) -> AccountUsageFleetView {
        let fleet = AccountUsageFleetView(maximumHeight: 600, limitsProvider: { _ in [] })
        fleet.show(items, at: now)
        fleet.frame = NSRect(x: 0, y: 0, width: fleet.preferredWidth, height: 600)
        fleet.layoutSubtreeIfNeeded()
        return fleet
    }

    private func item(
        _ name: String,
        provider: AgentKind = .claude,
        isCurrent: Bool = false,
        allowsHandoff: Bool = false,
        observedAgo: TimeInterval = 0,
        windows: [AccountUsage.Window] = [],
        reading: AccountUsageReading? = nil
    ) -> AccountUsageFleetItem {
        AccountUsageFleetItem(
            account: AgentAccount(
                provider: provider,
                handle: AccountHandle(storedName: name),
                configPath: "/tmp/usage-glance-\(name)",
                displayName: name
            ),
            reading: reading ?? .current(usage(windows, observedAgo: observedAgo)),
            isCurrent: isCurrent,
            allowsHandoff: allowsHandoff
        )
    }

    private func usage(_ windows: [AccountUsage.Window], observedAgo: TimeInterval = 0) -> AccountUsage {
        var usage = AccountUsage(
            windows: windows.filter { $0.scopeName == nil },
            planLabel: "Max",
            observedAt: now.addingTimeInterval(-observedAgo),
            source: .api
        )
        usage.modelWindows = windows.filter { $0.scopeName != nil }
        return usage
    }

    private func fiveHour(_ fraction: Double, resetsIn: TimeInterval) -> AccountUsage.Window {
        AccountUsage.Window(
            id: UsageDefaults.fiveHourWindowID,
            label: UsageDefaults.fiveHourLabel,
            fraction: fraction,
            resetsAt: now.addingTimeInterval(resetsIn),
            windowDuration: UsageDefaults.fiveHourSeconds
        )
    }

    private func weekly(_ fraction: Double, resetsIn: TimeInterval) -> AccountUsage.Window {
        AccountUsage.Window(
            id: UsageDefaults.weeklyWindowID,
            label: UsageDefaults.weeklyLabel,
            fraction: fraction,
            resetsAt: now.addingTimeInterval(resetsIn),
            windowDuration: UsageDefaults.sevenDaySeconds
        )
    }

    private func scoped(_ model: String, _ fraction: Double, resetsIn: TimeInterval) -> AccountUsage.Window {
        AccountUsage.Window(
            id: model,
            label: "Weekly · \(model)",
            fraction: fraction,
            resetsAt: now.addingTimeInterval(resetsIn),
            windowDuration: UsageDefaults.sevenDaySeconds,
            scopeName: model
        )
    }

    private func descendants(of root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap(descendants(of:))
    }
}
