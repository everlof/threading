import AppKit
import XCTest
@testable import Threading

@MainActor
final class UsageResetNotificationRenderTests: HostedStoreTestCase {
    func testResetPreferencesInTheShippingSettingsShell() throws {
        let settings = AppSettings.shared
        let oldBanked = settings.notifiesOnBankedReset
        let oldWindows = settings.notifiesOnUsageWindowReset
        let oldThreshold = settings.usageResetNotificationMinimumPercent
        let oldTheme = AppThemePalette.current
        defer {
            settings.notifiesOnBankedReset = oldBanked
            settings.notifiesOnUsageWindowReset = oldWindows
            settings.usageResetNotificationMinimumPercent = oldThreshold
            AppThemePalette.set(oldTheme)
        }
        settings.notifiesOnBankedReset = true
        settings.notifiesOnUsageWindowReset = true
        settings.usageResetNotificationMinimumPercent = 0
        let shell = makeMainWindowController(initialFramePlan: .useDefaultFrame)
        let window = try XCTUnwrap(shell.window)
        window.setContentSize(NSSize(width: 1280, height: 900))
        shell.showSettingsPage(id: SettingsPages.notificationsID)
        let content = try XCTUnwrap(window.contentView)
        let banked = try XCTUnwrap(find("settings.notifications.banked-resets", in: content) as? ThemedToggle)
        let windows = try XCTUnwrap(find("settings.notifications.window-resets", in: content) as? ThemedToggle)
        let threshold = try XCTUnwrap(find("settings.notifications.reset-threshold", in: content) as? ThemedPopUp)
        XCTAssertEqual(banked.state, .on)
        XCTAssertEqual(windows.state, .on)
        XCTAssertEqual(threshold.selectedItem?.representedValue as? Int, 0)
        XCTAssertEqual((0..<threshold.numberOfItems).compactMap {
            threshold.item(at: $0)?.representedValue as? Int
        }, [0, 85, 100])

        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"]
                            ?? NSTemporaryDirectory() + "ThreadingRenders", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let variants: [(String, AppTheme, NSAppearance.Name)] = [
            ("system-light", .system, .aqua), ("system-dark", .system, .darkAqua),
            ("cappuccino", AppThemeStyles.cappuccino, .aqua), ("win98", AppThemeStyles.win98, .aqua)
        ]
        for (name, theme, appearance) in variants {
            AppThemePalette.set(theme)
            content.appearance = NSAppearance(named: appearance)
            AppThemeRefresh.repaint(content)
            content.layoutSubtreeIfNeeded()
            SettingsRowReveal.reveal(title: L10n.string("Notify when a banked reset arrives"), in: content)
            content.layoutSubtreeIfNeeded()
            try capture(content, to: directory.appendingPathComponent("notifications-resets-\(name).png"))
        }

        // Drive the shipping target/actions, then prove changes from another surface also sync.
        XCTAssertTrue(windows.performPrimaryAction())
        XCTAssertFalse(settings.notifiesOnUsageWindowReset)
        XCTAssertFalse(threshold.isEnabled)
        XCTAssertTrue(settings.notifiesOnBankedReset)
        XCTAssertTrue(banked.performPrimaryAction())
        XCTAssertFalse(settings.notifiesOnBankedReset)
        settings.notifiesOnUsageWindowReset = true
        XCTAssertEqual(windows.state, .on)
        XCTAssertTrue(threshold.isEnabled)
        threshold.selectItem(at: 2)
        NSApp.sendAction(try XCTUnwrap(threshold.action), to: threshold.target, from: threshold)
        XCTAssertEqual(settings.usageResetNotificationMinimumPercent, 100)
    }

    private func find(_ id: String, in view: NSView) -> NSView? {
        if view.accessibilityIdentifier() == id { return view }
        for child in view.subviews {
            if let match = find(id, in: child) { return match }
        }
        return nil
    }

    private func capture(_ view: NSView, to url: URL) throws {
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
    }
}
