import AppKit
import XCTest
@testable import Threading

/// The banked-resets section of the account usage popover: its heading and one row per grant.
/// Each claim here was a defect in the first version — a provider name cut off before the
/// words that said what it reset, a `1` printed beside every single-use grant, an expiry
/// spelled to the minute and time zone a month out, and a heading indistinguishable from a
/// window that had lost its bar.
@MainActor
final class UsageResetRowsTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let width = UsagePopoverDefaults.contentWidth

    func testALongProviderNameWrapsWholeInsteadOfTruncating() throws {
        let name = "New model launch: one Fable reset for your weekly Fable limit"
        let row = UsageResetGrantRow(
            credit: credit(title: name, expiresIn: 10_090_740),
            now: now, identifier: "usage.reset.1", width: width
        )
        let host = laidOut(row)
        let title = try XCTUnwrap(fields(in: host).first { $0.stringValue == name })
        let oneLine = title.font.map { NSLayoutManager().defaultLineHeight(for: $0) } ?? 0
        XCTAssertGreaterThan(title.frame.height, oneLine * 1.5, "the name must take a second line")
        // A label's frame overhangs its text by the cell's inset; the ink is the alignment rect.
        XCTAssertLessThanOrEqual(title.alignmentRect(forFrame: title.frame).maxX, row.bounds.maxX + 0.5)
        XCTAssertTrue(title.attributedStringValue.size().width > width, "fixture must overflow one line")
    }

    func testASingleUsePrintsNoCountAndSeveralUsesAreCounted() {
        let single = UsageResetGrantRow(
            credit: credit(title: "Full reset", expiresIn: 2_455_200),
            now: now, identifier: "usage.reset.1", width: width
        )
        XCTAssertEqual(fields(in: laidOut(single)).map(\.stringValue), ["Full reset", expiry(2_455_200)])

        let several = UsageResetGrantRow(
            credit: credit(title: "Fable reset", expiresIn: 2_455_200, uses: 3),
            now: now, identifier: "usage.reset.2", width: width
        )
        XCTAssertTrue(fields(in: laidOut(several)).map(\.stringValue)
            .contains(L10n.format("%@×", "3")))
    }

    func testExpiryUsesTheWindowVocabularyWithinAWeekAndTheDateBeyondIt() {
        let soon = credit(title: "Full reset", expiresIn: 20_000)
        XCTAssertEqual(
            UsageResetGrantRow.expiry(of: soon, at: now),
            L10n.format("Expires %@", UsageFormat.absolute(now.addingTimeInterval(20_000), from: now))
        )
        let month = credit(title: "Full reset", expiresIn: 2_455_200)
        let monthText = UsageResetGrantRow.expiry(of: month, at: now)
        XCTAssertEqual(monthText, expiry(2_455_200))
        XCTAssertFalse(monthText.contains(":"), "a date a month out carries no time of day")
        XCTAssertFalse(monthText.contains(yearOf(now)), "this year's date leaves the year out")

        let nextYear = credit(title: "Fable reset", expiresIn: 34_958_400)
        XCTAssertTrue(UsageResetGrantRow.expiry(of: nextYear, at: now)
            .contains(yearOf(now.addingTimeInterval(34_958_400))))

        let open = AccountUsage.ResetCredit(
            id: "open", title: "Limit reset", grantedAt: nil, expiresAt: nil, status: "available"
        )
        XCTAssertEqual(UsageResetGrantRow.expiry(of: open, at: now), L10n.string("Expiry not reported"))
    }

    func testOnlyAnExpiryWithinTheDayTakesTheCautionInk() {
        XCTAssertTrue(UsageResetGrantRow.expiresSoon(credit(title: "Full reset", expiresIn: 20_000), at: now))
        XCTAssertFalse(UsageResetGrantRow.expiresSoon(credit(title: "Full reset", expiresIn: 90_000), at: now))
        let open = AccountUsage.ResetCredit(
            id: "open", title: "Limit reset", grantedAt: nil, expiresAt: nil, status: "available"
        )
        XCTAssertFalse(UsageResetGrantRow.expiresSoon(open, at: now))

        let row = laidOut(UsageResetGrantRow(
            credit: credit(title: "Full reset", expiresIn: 20_000),
            now: now, identifier: "usage.reset.1", width: width
        ))
        let line = fields(in: row).first { $0.stringValue.hasPrefix(L10n.format("Expires %@", "")) }
        XCTAssertEqual(line?.textColor, Design.Status.warning)
    }

    func testAGrantThatCannotBeSpentNowStepsBackAndSaysWhy() throws {
        let paused = laidOut(UsageResetGrantRow(
            credit: credit(title: "Full reset", expiresIn: 2_455_200, usableNow: false),
            now: now, identifier: "usage.reset.1", width: width
        ))
        let title = try XCTUnwrap(fields(in: paused).first { $0.stringValue == "Full reset" })
        XCTAssertEqual(title.textColor, Design.Text.secondary)
        XCTAssertEqual(fields(in: paused).last?.stringValue, L10n.string("Not usable right now"))

        let usable = laidOut(UsageResetGrantRow(
            credit: credit(title: "Full reset", expiresIn: 2_455_200, usableNow: nil),
            now: now, identifier: "usage.reset.1", width: width
        ))
        XCTAssertEqual(fields(in: usable).first?.textColor, Design.Text.label,
                       "unreported usability is not a refusal")
        XCTAssertFalse(fields(in: usable).contains { $0.stringValue == L10n.string("Not usable right now") })
    }

    func testTheHeadingStatesTheTotalBelowARuleAndExplainsWhatIsMissing() {
        let separated = laidOut(UsageResetSummaryRow(count: 2, note: nil, separated: true, width: width))
        XCTAssertEqual(fields(in: separated).map(\.stringValue), [L10n.string("Banked resets"), "2"])
        XCTAssertEqual(separated.subviewsRecursive.filter { $0 is SeparatorView }.count, 1)

        let leading = laidOut(UsageResetSummaryRow(count: 0, note: nil, separated: false, width: width))
        XCTAssertTrue(leading.subviewsRecursive.filter { $0 is SeparatorView }.isEmpty,
                      "heading the list, a rule would divide it from nothing")

        let unknown = laidOut(UsageResetSummaryRow(
            count: nil, note: L10n.string("Reset-credit count was not reported"),
            separated: true, width: width
        ))
        XCTAssertEqual(fields(in: unknown).map(\.stringValue), [
            L10n.string("Banked resets"), UsageDefaults.unknownValue,
            L10n.string("Reset-credit count was not reported")
        ], "unreported inventory is a dash, never zero")
    }

    func testEachRowIsOneSpokenElementCarryingEveryLine() {
        let row = laidOut(UsageResetGrantRow(
            credit: credit(title: "Fable reset", expiresIn: 2_455_200, uses: 3, usableNow: false),
            now: now, identifier: "usage.reset.4", width: width
        ))
        XCTAssertTrue(row.isAccessibilityElement())
        XCTAssertEqual(row.accessibilityRole(), .staticText)
        XCTAssertEqual(row.accessibilityIdentifier(), "usage.reset.4")
        XCTAssertEqual(row.accessibilityValue() as? String, [
            "Fable reset", L10n.format("%@×", "3"), expiry(2_455_200),
            L10n.string("Not usable right now")
        ].joined(separator: "\n"))
        XCTAssertTrue(fields(in: row).allSatisfy { !$0.isAccessibilityElement() },
                      "the row speaks once rather than once per line")

        let heading = laidOut(UsageResetSummaryRow(count: 2, note: nil, separated: true, width: width))
        XCTAssertEqual(heading.accessibilityIdentifier(), "usage.bankedResets")
        XCTAssertEqual(heading.accessibilityValue() as? String,
                       [L10n.string("Banked resets"), "2"].joined(separator: "\n"))
    }

    /// The reported reading — three windows and two grants, one named past the popover's width —
    /// must open whole, without a scroll range, at the popover's shipping width.
    func testTheReportedReadingOpensWithoutScrolling() throws {
        var usage = AccountUsage(
            windows: [
                .init(id: "5h", label: "5-hour", fraction: 0.02,
                      resetsAt: now.addingTimeInterval(13_740), windowDuration: 18_000),
                .init(id: "7d", label: "Weekly", fraction: 0.13,
                      resetsAt: now.addingTimeInterval(504_000), windowDuration: 604_800)
            ],
            planLabel: "Max", observedAt: now, source: .api
        )
        usage.modelWindows = [.init(
            id: "Fable", label: "Weekly Fable", fraction: 0,
            resetsAt: now.addingTimeInterval(504_060), windowDuration: 604_800, scopeName: "Fable"
        )]
        usage.resetCredits = 2
        usage.resetCreditDetails = [
            credit(title: "One full limit reset (November 2026)", expiresIn: 2_455_200),
            credit(title: "New model launch: one Fable reset for your weekly Fable limit",
                   expiresIn: 10_090_740, id: "fable")
        ]
        let reading = usage
        let controller = AccountUsagePopoverViewController(
            account: AgentAccount(
                provider: .claude, handle: AccountHandle(storedName: "reset-rows"),
                configPath: "/tmp/reset-rows", displayName: "Reported"
            ),
            isEmbedded: true,
            readingProvider: { _ in .current(reading) },
            limitsProvider: { _ in [] },
            nowProvider: { self.now }
        )
        // Pinned by two edges only, so the popover's content decides its own height.
        let host = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 800))
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        let content = controller.view
        content.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: host.topAnchor),
            content.leadingAnchor.constraint(equalTo: host.leadingAnchor)
        ])
        host.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(content.subviewsRecursive.first {
            ($0 as? ThemedScrollView)?.documentView is ThemedTableView
        } as? ThemedScrollView)
        let table = try XCTUnwrap(scroll.documentView as? ThemedTableView)
        XCTAssertEqual(table.numberOfRows, 6, "three windows, the heading and two grants")
        XCTAssertEqual(scroll.contentView.bounds.height,
                       table.rect(ofRow: table.numberOfRows - 1).maxY, accuracy: 0.5,
                       "the reported reading must fit without a scroll range")
    }

    // MARK: - Fixtures

    private func credit(
        title: String,
        expiresIn interval: TimeInterval,
        uses: Int = 1,
        usableNow: Bool? = true,
        id: String = "grant"
    ) -> AccountUsage.ResetCredit {
        .init(id: id, title: title, grantedAt: nil, expiresAt: now.addingTimeInterval(interval),
              status: "available", resetType: "claudeLimit", remainingCount: uses,
              usableNow: usableNow)
    }

    private func expiry(_ interval: TimeInterval) -> String {
        UsageResetGrantRow.expiry(of: credit(title: "", expiresIn: interval), at: now)
    }

    private func yearOf(_ date: Date) -> String {
        String(Calendar.current.component(.year, from: date))
    }

    private func laidOut(_ row: NSView) -> NSView {
        row.widthAnchor.constraint(equalToConstant: width).isActive = true
        row.frame.size = row.fittingSize
        row.layoutSubtreeIfNeeded()
        return row
    }

    private func fields(in view: NSView) -> [NSTextField] {
        view.subviewsRecursive.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }
    }
}

private extension NSView {
    /// Depth first, so text reads in the order the row stacks it.
    var subviewsRecursive: [NSView] { subviews.flatMap { [$0] + $0.subviewsRecursive } }
}
