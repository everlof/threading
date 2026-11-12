import AppKit
import XCTest
@testable import Threading

/// Drive the shipping toolbar anchor, customization shell and child popover together. A
/// grant button tested only in its content controller cannot catch dismissal on anchor exit.
@MainActor
final class AccountUsageHoverInteractionTests: HostedStoreTestCase {

    func testHoverGrantCanBeReachedAndClickedInMainWindow() async throws {
        let refreshed = expectation(description: "clicked grant refreshed this account")
        let fixture = try makeFixture { refreshed.fulfill() }
        let panel = try openByHover(fixture)
        defer { fixture.item.configure(account: nil) }
        let tracking = try XCTUnwrap(descendants(in: panel.contentView!).first {
            $0 is HoverTrackingView
        } as? HoverTrackingView)
        let button = try XCTUnwrap(descendants(in: panel.contentView!).first {
            $0.accessibilityIdentifier() == "usage.keychainGrant"
        } as? ThemedButton)

        fixture.item.mouseExited(with: hoverEvent(.mouseExited, in: fixture.window))
        XCTAssertTrue(panel.parent === fixture.window, "leaving the badge dismissed Allow…")
        tracking.mouseEntered(with: hoverEvent(.mouseEntered, in: panel))
        await elapseCloseGrace()
        XCTAssertTrue(panel.parent === fixture.window, "resting on the popup must hold it open")

        let root = try XCTUnwrap(panel.contentView)
        let center = NSPoint(x: button.bounds.midX, y: button.bounds.midY)
        XCTAssertTrue(root.hitTest(button.convert(center, to: root)) === button)
        button.mouseDown(with: try clickEvent(.leftMouseDown, on: button))
        button.mouseUp(with: try clickEvent(.leftMouseUp, on: button))
        await fulfillment(of: [refreshed], timeout: 2)

        tracking.mouseExited(with: hoverEvent(.mouseExited, in: panel))
        await elapseCloseGrace()
        XCTAssertNil(panel.parent, "leaving the popup must still dismiss an unpinned reading")
    }

    func testClickPinsTheSameHoverPopoverUntilEscape() async throws {
        let fixture = try makeFixture()
        let panel = try openByHover(fixture)
        defer { fixture.item.configure(account: nil) }

        XCTAssertTrue(fixture.item.performPrimaryAction())
        XCTAssertTrue(fixture.window.childWindows?.contains(panel) == true)
        fixture.item.mouseExited(with: hoverEvent(.mouseExited, in: fixture.window))
        await elapseCloseGrace()
        XCTAssertTrue(panel.parent === fixture.window, "clicking the badge must keep it pinned")

        panel.cancelOperation(nil)
        XCTAssertNil(panel.parent, "Escape must close the pinned popup")
    }

    func testShortWindowListsFitWithoutScrollingInMainWindowPopover() throws {
        let previousTheme = AppThemeLibrary.current
        defer { AppThemeLibrary.apply(previousTheme) }
        for theme in [AppTheme.system, AppThemeStyles.cappuccino, AppThemeStyles.win98] {
            AppThemeLibrary.apply(theme)
            for windowCount in [1, 2] {
                let fixture = try makeFixture(windowCount: windowCount)
                defer { fixture.item.configure(account: nil) }
                let panel = try openByHover(fixture)
                let root = try XCTUnwrap(panel.contentView)
                root.layoutSubtreeIfNeeded()
                let content = try XCTUnwrap((root as? ThemedPopoverChromeView)?.contentView)
                XCTAssertEqual(
                    content.frame.height, content.fittingSize.height, accuracy: 0.5,
                    "the popover must open at its final content height"
                )
                let scroll = try XCTUnwrap(descendants(in: root).first {
                    ($0 as? ThemedScrollView)?.documentView is ThemedTableView
                } as? ThemedScrollView)
                let table = try XCTUnwrap(scroll.documentView as? ThemedTableView)
                XCTAssertEqual(table.numberOfRows, windowCount + 1, "usage windows plus reset inventory")
                XCTAssertEqual(
                    scroll.contentView.bounds.height,
                    table.rect(ofRow: table.numberOfRows - 1).maxY,
                    accuracy: 0.5,
                    "a short list must fit its rows without retaining estimated empty space"
                )
                let overflow = max(0, table.frame.height - scroll.contentView.bounds.height)
                XCTAssertEqual(overflow, 0, accuracy: 0.5,
                               "\(theme.id.rawValue), \(windowCount) windows: rows \(table.frame.height), viewport \(scroll.contentView.bounds.height)")
                XCTAssertTrue(scroll.verticalScroller?.isHidden == true,
                              "a list that fits must not keep a scrollbar")
            }
        }
    }

    /// Capture the popup through its real chrome and toolbar placement in the main shell.
    func testRendersNativeGrantInMainWindowPopover() throws {
        let directory = try XCTUnwrap(ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"])
        let previousTheme = AppThemeLibrary.current
        defer { AppThemeLibrary.apply(previousTheme) }
        for (name, theme, appearanceName, windowCount) in [
            ("system-light", AppTheme.system, NSAppearance.Name.aqua, 1),
            ("system-dark", AppTheme.system, NSAppearance.Name.darkAqua, 1),
            ("cyberpunk", AppThemeStyles.cyberpunk, NSAppearance.Name.darkAqua, 1),
            ("cappuccino-two-windows", AppThemeStyles.cappuccino, NSAppearance.Name.darkAqua, 2)
        ] {
            AppThemeLibrary.apply(theme)
            let fixture = try makeFixture(windowCount: windowCount)
            fixture.window.appearance = NSAppearance(named: appearanceName)
            AppThemeRefresh.repaint(fixture.window.contentView!)
            // The theme sweep refreshes the reading before the pointer opens it.
            fixture.item.isHidden = false
            let panel = try openByHover(fixture)
            defer { fixture.item.configure(account: nil) }
            let root = try XCTUnwrap(panel.contentView)
            root.layoutSubtreeIfNeeded()
            XCTAssertEqual(ThemeBoundaryAudit.violations(in: root), [])
            let bitmap = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: root.bounds))
            root.cacheDisplay(in: root.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
                to: URL(fileURLWithPath: directory).appendingPathComponent(
                    "account-usage-hover-grant-\(name).png"
                )
            )
        }
    }

    func testResetCountTracksAccountChangesAndRemainsVisibleInNarrowHeader() throws {
        let fixture = try makeFixture(windowCount: 2, resetCount: 4, resetDetails: resetGrants)
        defer { fixture.item.configure(account: nil) }
        XCTAssertEqual(fixture.item.resetCountForTesting, "4")
        XCTAssertTrue((fixture.item.accessibilityValue() as? String)?.contains(
            L10n.format("Banked resets: %lld", 4)
        ) == true)
        let panel = try openByHover(fixture)
        let fields = descendants(in: try XCTUnwrap(panel.contentView)).compactMap { $0 as? NSTextField }
        XCTAssertTrue(fields.contains { $0.stringValue == "Fable reset" })
        XCTAssertTrue(fields.contains { $0.stringValue.contains("2028") })
        XCTAssertTrue(fields.contains { $0.stringValue == "Full reset" })

        fixture.window.setContentSize(NSSize(width: 700, height: 600))
        fixture.window.contentView?.layoutSubtreeIfNeeded()
        let count = try XCTUnwrap(descendants(in: fixture.item).first { $0 is UsageResetCountView })
        XCTAssertGreaterThanOrEqual(count.bounds.width, count.intrinsicContentSize.width - 0.5)
        XCTAssertTrue(fixture.item.bounds.contains(count.convert(count.bounds, to: fixture.item)))

        var zero = AccountUsage(windows: [], planLabel: nil, observedAt: Date(), source: .api)
        zero.resetCredits = 0
        fixture.item.show(usage: zero, limits: [])
        XCTAssertEqual(fixture.item.resetCountForTesting, "0")
        fixture.item.show(usage: nil, limits: [])
        XCTAssertEqual(fixture.item.resetCountForTesting, "—")
    }

    func testRendersBankedResetsInMainWindowHeaderAndHover() throws {
        let directory = try XCTUnwrap(ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"])
        let previousTheme = AppThemeLibrary.current
        defer { AppThemeLibrary.apply(previousTheme) }
        let stories: [(String, AgentKind, Int?, [AccountUsage.ResetCredit])] = [
            ("claude", .claude, 4, resetGrants),
            ("codex", .codex, 2, [
                .init(id: "codex-first", title: "Full reset", grantedAt: nil,
                      expiresAt: Date(timeIntervalSince1970: 1_827_096_000), status: "available"),
                .init(id: "codex-second", title: "Full reset", grantedAt: nil,
                      expiresAt: Date(timeIntervalSince1970: 1_834_958_400), status: "available")
            ]),
            ("zero", .claude, 0, []),
            ("unknown", .claude, nil, [])
        ]
        for (themeName, theme, appearance) in [
            ("system-light", AppTheme.system, NSAppearance.Name.aqua),
            ("system-dark", AppTheme.system, NSAppearance.Name.darkAqua),
            ("cappuccino", AppThemeStyles.cappuccino, NSAppearance.Name.aqua),
            ("win98", AppThemeStyles.win98, NSAppearance.Name.aqua)
        ] {
            AppThemeLibrary.apply(theme)
            for (name, provider, count, details) in stories {
                let fixture = try makeFixture(
                    windowCount: 2, provider: provider, resetCount: count, resetDetails: details,
                    needsKeychainGrant: false
                )
                fixture.window.appearance = NSAppearance(named: appearance)
                let root = try XCTUnwrap(fixture.window.contentView)
                AppThemeRefresh.repaint(root)
                fixture.item.isHidden = false
                root.layoutSubtreeIfNeeded()
                let header = try XCTUnwrap(fixture.item.superview)
                let headerRect = header.convert(header.bounds, to: root)
                let region = NSRect(
                    x: 0, y: max(0, headerRect.minY - 10),
                    width: root.bounds.width, height: headerRect.height + 20
                ).intersection(root.bounds)
                try writeCapture(root, rect: region, to: directory,
                                 name: "account-reset-header-\(themeName)-\(name)")
                let panel = try openByHover(fixture)
                let popup = try XCTUnwrap(panel.contentView)
                popup.layoutSubtreeIfNeeded()
                let accountName = try XCTUnwrap(descendants(in: popup).first {
                    $0.accessibilityIdentifier() == "usage.accountName"
                })
                let wrapper = try XCTUnwrap(descendants(in: popup).first {
                    $0.accessibilityIdentifier() == "toolbar.account-usage-popover"
                })
                let titleFrame = accountName.convert(accountName.bounds, to: wrapper)
                let topInset = wrapper.isFlipped ? titleFrame.minY
                    : wrapper.bounds.maxY - titleFrame.maxY
                XCTAssertLessThanOrEqual(topInset, Design.Spacing.inset + 2,
                                         "mixed reset rows must not leave blank space above the account")
                XCTAssertEqual(ThemeBoundaryAudit.violations(in: popup), [])
                try writeCapture(popup, rect: popup.bounds, to: directory,
                                 name: "account-reset-hover-\(themeName)-\(name)")
                fixture.item.configure(account: nil)
            }
        }
    }

    /// The reading that prompted the reset section's layout: three windows, one of them scoped to
    /// a model, beside grants whose provider names run longer than the popover is wide — and a
    /// second story holding every grant state the section has to say something about.
    func testRendersProviderNamedResetGrantsInMainWindowPopover() throws {
        let directory = try XCTUnwrap(ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"])
        let previousTheme = AppThemeLibrary.current
        defer { AppThemeLibrary.apply(previousTheme) }
        for (story, usage) in [("reported", reportedReading), ("states", grantStatesReading)] {
            for (themeName, theme, appearance) in [
                ("system-dark", AppTheme.system, NSAppearance.Name.darkAqua),
                ("system-light", AppTheme.system, NSAppearance.Name.aqua),
                ("win98", AppThemeStyles.win98, NSAppearance.Name.aqua)
            ] {
                AppThemeLibrary.apply(theme)
                let fixture = try makeFixture(usage: usage, needsKeychainGrant: false)
                fixture.window.appearance = NSAppearance(named: appearance)
                AppThemeRefresh.repaint(try XCTUnwrap(fixture.window.contentView))
                fixture.item.isHidden = false
                let panel = try openByHover(fixture)
                let popup = try XCTUnwrap(panel.contentView)
                popup.layoutSubtreeIfNeeded()
                XCTAssertEqual(ThemeBoundaryAudit.violations(in: popup), [])
                try writeCapture(popup, rect: popup.bounds, to: directory,
                                 name: "account-reset-grants-\(story)-\(themeName)")
                fixture.item.configure(account: nil)
            }
        }
    }

    private static let fixtureNow = Date(timeIntervalSince1970: 1_800_000_000)

    private var reportedReading: AccountUsage {
        let now = Self.fixtureNow
        var usage = AccountUsage(
            windows: [
                AccountUsage.Window(id: "5h", label: "5-hour", fraction: 0.02,
                                    resetsAt: now.addingTimeInterval(13_740), windowDuration: 18_000),
                AccountUsage.Window(id: "7d", label: "Weekly", fraction: 0.13,
                                    resetsAt: now.addingTimeInterval(504_000), windowDuration: 604_800)
            ],
            planLabel: "Max",
            observedAt: now,
            source: .api
        )
        usage.modelWindows = [
            AccountUsage.Window(
                id: "Fable",
                label: "\(UsageDefaults.weeklyLabel)\(UsageDefaults.segmentSeparator)Fable",
                fraction: 0, resetsAt: now.addingTimeInterval(504_060), windowDuration: 604_800,
                scopeName: "Fable"
            )
        ]
        usage.resetCredits = 2
        usage.resetCreditDetails = [
            .init(id: "full", title: "One full limit reset (November 2026)", grantedAt: nil,
                  expiresAt: now.addingTimeInterval(2_455_200), status: "available",
                  resetType: "claudeLimit", usableNow: true),
            .init(id: "fable", title: "New model launch: one Fable reset for your weekly Fable limit",
                  grantedAt: nil, expiresAt: now.addingTimeInterval(10_090_740), status: "available",
                  resetType: "claudeFable", usableNow: true)
        ]
        return usage
    }

    private var grantStatesReading: AccountUsage {
        var usage = reportedReading
        usage.resetCredits = 6
        usage.resetCreditDetails = [
            .init(id: "soon", title: "Full reset", grantedAt: nil,
                  expiresAt: Self.fixtureNow.addingTimeInterval(20_000), status: "available",
                  resetType: "claudeLimit", usableNow: true),
            .init(id: "several", title: "Fable reset", grantedAt: nil,
                  expiresAt: Self.fixtureNow.addingTimeInterval(500_000), status: "available",
                  resetType: "claudeFable", remainingCount: 3, usableNow: true),
            .init(id: "paused", title: "One full limit reset (November 2026)", grantedAt: nil,
                  expiresAt: Self.fixtureNow.addingTimeInterval(2_455_200), status: "available",
                  resetType: "claudeLimit", usableNow: false),
            .init(id: "open-ended", title: "Limit reset", grantedAt: nil, expiresAt: nil,
                  status: "available", resetType: "claudeLimit")
        ]
        return usage
    }

    private var resetGrants: [AccountUsage.ResetCredit] {
        [
            .init(id: "full", title: "Full reset", grantedAt: nil,
                  expiresAt: Date(timeIntervalSince1970: 1_827_096_000), status: "available",
                  resetType: "claudeLimit"),
            .init(id: "fable", title: "Fable reset", grantedAt: nil,
                  expiresAt: Date(timeIntervalSince1970: 1_834_958_400), status: "available",
                  resetType: "claudeFable", remainingCount: 3)
        ]
    }

    private func writeCapture(_ view: NSView, rect: NSRect, to directory: String, name: String) throws {
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: rect))
        view.cacheDisplay(in: rect, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
            to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png")
        )
    }

    private struct Fixture {
        let window: NSWindow
        let item: AccountUsageItemView
    }

    private func makeFixture(
        windowCount: Int = 1,
        provider: AgentKind = .claude,
        resetCount: Int? = nil,
        resetDetails: [AccountUsage.ResetCredit] = [],
        usage custom: AccountUsage? = nil,
        needsKeychainGrant: Bool = true,
        onRefresh: @escaping () -> Void = {}
    ) throws -> Fixture {
        let suite = "account-usage-hover-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        settings.readsClaudeLoginFromKeychain = true
        let account = AgentAccount(
            provider: provider,
            handle: AccountHandle(storedName: suite),
            configPath: "/fixtures/\(suite)",
            displayName: needsKeychainGrant ? "Waiting login" : "Personal"
        )
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var usage = AccountUsage(
            windows: (0..<windowCount).map { index in
                AccountUsage.Window(
                    id: index == 0 ? "5h" : "7d",
                    label: index == 0 ? "5-hour" : "Weekly",
                    fraction: index == 0 ? (windowCount == 1 ? 0.51 : 0.97) : 0.90,
                    resetsAt: now.addingTimeInterval(3_600),
                    windowDuration: index == 0 ? 18_000 : 604_800
                )
            },
            planLabel: nil,
            observedAt: now,
            source: resetCount != nil ? .api : (windowCount == 1 ? .profileSnapshot : .localCache)
        )
        usage.resetCredits = resetCount
        usage.resetCreditDetails = resetDetails
        let reading = custom ?? usage
        AccountUsageService.shared.acceptAuthoritative(reading, for: account)
        let access = ClaudeKeychainAccess(
            settings: settings,
            observedAvailability: { _ in needsKeychainGrant ? .needsGrant : .granted },
            probe: { _ in needsKeychainGrant ? .needsGrant : .granted },
            grant: { _ in true },
            refreshUsage: {
                XCTAssertEqual($0.id, account.id)
                onRefresh()
            }
        )
        let item = AccountUsageItemView(
            customizationLookup: { _ in .empty },
            usagePopoverContentProvider: {
                AccountUsagePopoverViewController(
                    account: $0, isEmbedded: true,
                    readingProvider: { _ in .current(reading) },
                    limitsProvider: { _ in [] },
                    nowProvider: { now },
                    keychainAccess: access
                )
            }
        )
        let shell = makeMainWindowController(initialFramePlan: .useDefaultFrame)
        let window = try XCTUnwrap(shell.window)
        window.setContentSize(NSSize(width: 1_100, height: 700))
        let original = shell.accountUsageItemView
        let stack = try XCTUnwrap(shell.paneHeaderStackView)
        let index = try XCTUnwrap(stack.arrangedSubviews.firstIndex(of: original))
        stack.removeArrangedSubview(original)
        original.removeFromSuperview()
        stack.insertArrangedSubview(item, at: index)
        shell.materializedAccountUsageItemView = item
        item.configure(account: account)
        window.contentView?.layoutSubtreeIfNeeded()
        return Fixture(window: window, item: item)
    }

    private func openByHover(_ fixture: Fixture) throws -> NSWindow {
        fixture.item.mouseEntered(with: hoverEvent(.mouseEntered, in: fixture.window))
        return try XCTUnwrap(fixture.window.childWindows?.last)
    }

    private func elapseCloseGrace() async {
        try? await Task.sleep(for: .seconds(AccountUsageItemDefaults.popoverPolicy.closeGrace + 0.1))
    }

    private func hoverEvent(_ type: NSEvent.EventType, in window: NSWindow) -> NSEvent {
        NSEvent.enterExitEvent(
            with: type, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, trackingNumber: 0, userData: nil
        )!
    }

    private func clickEvent(_ type: NSEvent.EventType, on button: ThemedButton) throws -> NSEvent {
        let window = try XCTUnwrap(button.window)
        return try XCTUnwrap(NSEvent.mouseEvent(
            with: type,
            location: button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1
        ))
    }

    private func descendants(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants(in: $0) }
    }
}
