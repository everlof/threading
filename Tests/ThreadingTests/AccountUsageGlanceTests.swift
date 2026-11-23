import AppKit
import XCTest
@testable import Threading

/// The all-account fleet read as a glance: one compact card per login, every window on one line,
/// and every line's bar in the same place as every other's.
@MainActor
final class AccountUsageGlanceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - The window line

    func testAWindowLineReadsUsageAgainstTimeAndWhenItResets() throws {
        let resetsAt = now.addingTimeInterval(9_000)
        let line = UsageWindowGlanceRow(
            window: fiveHour(0.10, resetsIn: 9_000),
            now: now,
            columns: .measured(for: [], now: now)
        )

        XCTAssertEqual(line.nameTextForTesting, "5h")
        XCTAssertEqual(line.valueTextForTesting, "10%")
        XCTAssertEqual(line.countdownTextForTesting, "2h 30m")
        XCTAssertEqual(line.momentTextForTesting, UsageFormat.glanceMoment(resetsAt, from: now))
        // Two and a half hours of five are gone: the time mark stands half way along the bar,
        // well ahead of a tenth of the fill.
        XCTAssertEqual(line.barForTesting.fraction, 0.10, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(line.barForTesting.timeMark), 0.5, accuracy: 0.001)
        XCTAssertEqual(
            line.toolTip,
            "Resets in 2h 30m · \(UsageFormat.absolute(resetsAt, from: now))",
            "the tooltip carries the full sentence the line abbreviates"
        )
    }

    func testAWindowLineIsReadOutOnceAsOneSentence() {
        let line = UsageWindowGlanceRow(
            window: fiveHour(0.10, resetsIn: 9_000),
            now: now,
            columns: .measured(for: [], now: now)
        )

        XCTAssertTrue(line.isAccessibilityElement())
        XCTAssertEqual(line.accessibilityLabel(), "5-hour 10% · Resets in 2h 30m · \(UsageFormat.absolute(now.addingTimeInterval(9_000), from: now))")
        XCTAssertFalse(
            line.subviews.contains { $0.isAccessibilityElement() },
            "a line read as one sentence must not read its parts again after it"
        )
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

    // MARK: - The fleet's columns

    func testEveryBarInTheFleetStartsAndEndsInTheSamePlace() throws {
        // Names of different lengths, a model-scoped window that widens the name column, a login
        // the chat can move to — a button in its identity column — and one not read yet.
        let items = [
            item("rinda01", isCurrent: true, windows: [
                fiveHour(0.10, resetsIn: 9_000), weekly(0.62, resetsIn: 254_000)
            ]),
            item("everlof@gmail.com", allowsHandoff: true, windows: [
                fiveHour(0.02, resetsIn: 17_400), weekly(0, resetsIn: 518_000),
                scoped("Opus", 0.41, resetsIn: 345_600)
            ]),
            item("Daniel Block", reading: .notFetched)
        ]
        let fleet = popoverFleet(items)

        let lines = (0..<items.count).flatMap { fleet.glanceRowsForTesting(row: $0) }
        fleet.layoutSubtreeIfNeeded()
        XCTAssertEqual(lines.count, 5)
        let bars = lines.map { $0.barForTesting.convert($0.barForTesting.bounds, to: fleet) }
        let first = try XCTUnwrap(bars.first)
        XCTAssertGreaterThan(first.width, 60, "the columns left no bar worth comparing")
        for bar in bars {
            XCTAssertEqual(bar.minX, first.minX, accuracy: 0.5)
            XCTAssertEqual(bar.width, first.width, accuracy: 0.5)
        }
    }

    func testOnAWidePageTheBarStopsGrowingAndStillLinesUp() throws {
        let items = [
            item("alpha", windows: [fiveHour(0.10, resetsIn: 9_000), weekly(0.40, resetsIn: 90_000)]),
            item("beta", windows: [fiveHour(0.20, resetsIn: 9_000)])
        ]
        let fleet = AccountUsageFleetView(scrollHost: .nestedPage, limitsProvider: { _ in [] })
        fleet.show(items, at: now)
        fleet.frame = NSRect(x: 0, y: 0, width: 1_200, height: 400)
        fleet.layoutSubtreeIfNeeded()

        let lines = (0..<items.count).flatMap { fleet.glanceRowsForTesting(row: $0) }
        fleet.layoutSubtreeIfNeeded()
        let bars = lines.map { $0.barForTesting.convert($0.barForTesting.bounds, to: fleet) }
        XCTAssertEqual(bars.count, 3)
        let first = try XCTUnwrap(bars.first)
        for bar in bars {
            XCTAssertEqual(bar.width, Design.AccountUsageFleet.maximumBarWidth, accuracy: 0.5)
            XCTAssertEqual(bar.minX, first.minX, accuracy: 0.5)
        }
    }

    func testAWiderReadingWidensEveryCardOnScreen() throws {
        let plain = [
            item("alpha", windows: [fiveHour(0.10, resetsIn: 9_000), weekly(0.40, resetsIn: 90_000)]),
            item("beta", windows: [fiveHour(0.20, resetsIn: 9_000), weekly(0.50, resetsIn: 90_000)])
        ]
        let fleet = popoverFleet(plain)
        let before = fleet.columnsForTesting

        // A model-scoped window arrives for one login after the fleet opened.
        let replacement = AccountUsageReading.current(usage([
            fiveHour(0.10, resetsIn: 9_000), weekly(0.40, resetsIn: 90_000),
            scoped("Sonnet", 0.30, resetsIn: 90_000)
        ]))
        XCTAssertTrue(fleet.update(reading: replacement, for: plain[0].account.id))
        XCTAssertGreaterThan(fleet.columnsForTesting.windowName, before.windowName)

        let lines = (0..<plain.count).flatMap { fleet.glanceRowsForTesting(row: $0) }
        fleet.layoutSubtreeIfNeeded()
        XCTAssertEqual(lines.count, 5)
        let bars = lines.map { $0.barForTesting.convert($0.barForTesting.bounds, to: fleet) }
        let first = try XCTUnwrap(bars.first)
        for bar in bars {
            XCTAssertEqual(bar.minX, first.minX, accuracy: 0.5, "a card kept the old column")
            XCTAssertEqual(bar.width, first.width, accuracy: 0.5)
        }
    }

    func testEightTypicalLoginsFitThePopoverWithoutScrolling() {
        let items = (0..<8).map { index in
            item("login-\(index)", windows: [
                fiveHour(Double(index) / 10, resetsIn: 9_000),
                weekly(Double(index) / 9, resetsIn: 254_000)
            ])
        }
        let fleet = AccountUsageFleetView(
            maximumHeight: Design.AccountUsageFleet.popoverMaximumHeight,
            limitsProvider: { _ in [] }
        )
        fleet.show(items, at: now)

        XCTAssertLessThan(
            fleet.viewportHeightForTesting,
            Design.AccountUsageFleet.popoverMaximumHeight,
            "eight logins with a five-hour and a weekly window each had to be scrolled to"
        )
    }

    // MARK: - Card height

    func testACardIsAsTallAsItsLines() {
        let fleet = AccountUsageFleetView(scrollHost: .nestedPage, limitsProvider: { _ in [] })
        fleet.show([item("two", windows: [
            fiveHour(0.1, resetsIn: 9_000), weekly(0.2, resetsIn: 90_000)
        ])], at: now)
        let two = fleet.viewportHeightForTesting
        fleet.show([item("three", windows: [
            fiveHour(0.1, resetsIn: 9_000), weekly(0.2, resetsIn: 90_000),
            scoped("Opus", 0.3, resetsIn: 90_000)
        ])], at: now)
        let three = fleet.viewportHeightForTesting
        fleet.show([item("unread", reading: .notFetched)], at: now)
        let unread = fleet.viewportHeightForTesting

        let fleetMetrics = Design.AccountUsageFleet.self
        XCTAssertEqual(three - two, fleetMetrics.lineHeight + fleetMetrics.lineGap, accuracy: 0.5)
        XCTAssertEqual(unread, two, accuracy: 0.5, "a card is never shorter than its name and status")
        XCTAssertEqual(
            two,
            2 * fleetMetrics.lineHeight + fleetMetrics.lineGap
                + 2 * fleetMetrics.cardVerticalInset + 2 * fleetMetrics.cellInset,
            accuracy: 0.5
        )
    }

    // MARK: - Identity, actions and the summary

    func testACardIsReadAsWhoseItIsAndHowFresh() {
        let current = item("rinda01", isCurrent: true, windows: [fiveHour(0.10, resetsIn: 9_000)])
        let card = AccountUsageFleetCardView(
            item: current,
            now: now,
            limits: [],
            columns: .measured(for: [current], now: now)
        )

        XCTAssertEqual(
            card.accessibilityLabel(),
            "\(current.account.provider.displayName), rinda01, Current · Max · just now"
        )
    }

    func testTheMoveButtonMovesTheChatToThatLogin() throws {
        let destination = item("everlof", allowsHandoff: true, windows: [fiveHour(0.02, resetsIn: 9_000)])
        let card = AccountUsageFleetCardView(
            item: destination,
            now: now,
            limits: [],
            columns: .measured(for: [destination], now: now)
        )
        var moved: [AccountID] = []
        card.onHandoff = { moved.append($0.id) }

        let button = try XCTUnwrap(descendants(of: card).compactMap { $0 as? ThemedIconButton }.first {
            $0.accessibilityIdentifier() == "usage.handoff.\(destination.account.id.rawValue)"
        })
        XCTAssertEqual(button.toolTip, "Move to Account")
        XCTAssertTrue(button.performPrimaryAction())
        XCTAssertEqual(moved, [destination.account.id])
    }

    func testTheSummarySaysWhenTheNextResetIsAsWellAsHowSoon() {
        let fleet = AccountUsageFleetView(maximumHeight: 300, limitsProvider: { _ in [] })
        fleet.show([
            item("soon", windows: [fiveHour(0.4, resetsIn: 1_800)]),
            item("later", windows: [fiveHour(0.1, resetsIn: 9_000)])
        ], at: now)

        XCTAssertEqual(
            fleet.summaryResetForTesting,
            "Next reset in 30m · \(UsageFormat.glanceMoment(now.addingTimeInterval(1_800), from: now))"
        )
    }

    // MARK: - Live theme switch

    func testALiveThemeSwitchMeasuresTheColumnsAgain() throws {
        let previous = AppThemePalette.current
        defer { AppThemePalette.set(previous) }
        AppThemePalette.set(.system)
        // Short enough that neither theme's measurement reaches the identity column's bounds,
        // so the column can only come out the same if nothing measured it again.
        let items = [
            item("wide name", windows: [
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

        // Cyberpunk sets prose in a monospaced face, so every name measures differently.
        AppThemePalette.set(AppThemeStyles.cyberpunk)
        AppThemeRefresh.repaint(fleet)

        XCTAssertEqual(fleet.columnsForTesting, AccountUsageFleetColumns.measured(for: items, now: now))
        XCTAssertNotEqual(fleet.columnsForTesting, systemColumns)
        let lines = (0..<items.count).flatMap { fleet.glanceRowsForTesting(row: $0) }
        fleet.layoutSubtreeIfNeeded()
        let bars = lines.map { $0.barForTesting.convert($0.barForTesting.bounds, to: fleet) }
        let first = try XCTUnwrap(bars.first)
        for bar in bars {
            XCTAssertEqual(bar.minX, first.minX, accuracy: 0.5)
            XCTAssertEqual(bar.width, first.width, accuracy: 0.5)
        }
    }

    // MARK: - Fixtures

    private func popoverFleet(_ items: [AccountUsageFleetItem]) -> AccountUsageFleetView {
        let fleet = AccountUsageFleetView(maximumHeight: 600, limitsProvider: { _ in [] })
        fleet.show(items, at: now)
        fleet.frame = NSRect(
            x: 0,
            y: 0,
            width: Design.AccountUsageFleet.popoverWidth - Design.Spacing.inset * 2,
            height: 600
        )
        fleet.layoutSubtreeIfNeeded()
        return fleet
    }

    private func item(
        _ name: String,
        isCurrent: Bool = false,
        allowsHandoff: Bool = false,
        windows: [AccountUsage.Window] = [],
        reading: AccountUsageReading? = nil
    ) -> AccountUsageFleetItem {
        AccountUsageFleetItem(
            account: AgentAccount(
                provider: .claude,
                handle: AccountHandle(storedName: name),
                configPath: "/tmp/usage-glance-\(name)",
                displayName: name
            ),
            reading: reading ?? .current(usage(windows)),
            isCurrent: isCurrent,
            allowsHandoff: allowsHandoff
        )
    }

    private func usage(_ windows: [AccountUsage.Window]) -> AccountUsage {
        var usage = AccountUsage(
            windows: windows.filter { $0.scopeName == nil },
            planLabel: "Max",
            observedAt: now,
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
