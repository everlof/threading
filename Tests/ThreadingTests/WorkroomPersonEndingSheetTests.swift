import AppKit
import XCTest
@testable import Threading

/// Settings ▸ Workrooms' **Sign Out…** and **Remove…** sheets, and the `ConsequenceListView`
/// they state their consequences in.
///
/// An owner choosing between the two to get a person's phone back in had only the button names
/// to go on, and the difference that mattered — Sign Out keeps the person and leads to a new
/// invitation, Remove does not — was in the user guide (2026-11-24). The behavioural half pins
/// what each sheet says ends and stays, and that Sign Out offers the invitation in the same
/// sheet; the render half writes both sheets light and dark.
@MainActor
final class WorkroomPersonEndingSheetTests: XCTestCase {

    // MARK: - Sheets

    func testSignOutSaysWhatEndsAndWhatStaysAndOffersANewInvitation() throws {
        let request = WorkroomsPreferencesViewController.signOutRequest(name: "Viktor Lundborg")
        let alert = ConfirmationAlert.makeAlert(request)

        XCTAssertEqual(alert.messageText, L10n.format("Sign out %@?", "Viktor Lundborg"))
        XCTAssertEqual(alert.buttons.map(\.title),
                       [L10n.string("Sign Out"), L10n.string("Sign Out and Invite Again…"), L10n.string("Cancel")])
        XCTAssertEqual(WorkroomPersonEnding.signOut, 0)
        XCTAssertEqual(WorkroomPersonEnding.signOutAndInvite, 1)
        XCTAssertEqual(alert.buttons.last?.keyEquivalent, "\r",
                       "Return answers Cancel beside a button that ends a person's access")

        let list = try XCTUnwrap(request.accessory as? ConsequenceListView)
        XCTAssertEqual(list.columns.map(\.tone), [.ends, .stays])
        XCTAssertEqual(list.columns[0].lines, [L10n.string("The app on every device"),
                                               L10n.string("Their sign-in and browsers"),
                                               L10n.string("Links that were never used")])
        XCTAssertEqual(list.columns[1].lines, [L10n.string("The person"),
                                               L10n.string("Their rooms, questions and answers"),
                                               L10n.string("Chats shared with them")])
    }

    func testRemovePointsBackToSignOutForAnOwnerWhoOnlyWantedANewInvitation() throws {
        let request = WorkroomsPreferencesViewController.removeRequest(name: "Viktor Lundborg")
        let alert = ConfirmationAlert.makeAlert(request)

        XCTAssertEqual(alert.messageText, L10n.format("Remove %@ from Workrooms?", "Viktor Lundborg"))
        XCTAssertTrue(alert.informativeText.contains(L10n.string("Sign Out")), alert.informativeText)
        XCTAssertEqual(alert.buttons.map(\.title), [L10n.string("Remove"), L10n.string("Cancel")])
        XCTAssertEqual(alert.buttons.last?.keyEquivalent, "\r")

        let list = try XCTUnwrap(request.accessory as? ConsequenceListView)
        XCTAssertEqual(list.columns[0].lines.first, L10n.string("Everything Sign Out ends"))
        XCTAssertTrue(list.columns[0].lines.contains(L10n.string("Agents can no longer ask them")))
        XCTAssertEqual(list.columns[1].lines, [L10n.string("Questions and answers in the rooms"),
                                               L10n.string("Chats shared with them")])
    }

    func testSigningOutIsAskedEveryTime() {
        guard case .alwaysAsks(.irreversible) = ConfirmationPrompt.signOutWorkroomPerson.policy else {
            return XCTFail("Sign Out ends a person's access, so it is asked every time with Return on Cancel")
        }
    }

    // MARK: - Consequence list

    func testEachColumnShowsItsHeadingThenItsLinesInOrder() {
        let list = ConsequenceListView(ends: ["One", "Two"], stays: ["Three"])
        list.layoutSubtreeIfNeeded()

        XCTAssertEqual(Self.texts(in: list), [L10n.string("What ends"), "One", "Two", L10n.string("What stays"), "Three"])
        XCTAssertEqual(list.frame.width, ConsequenceListView.Layout.alertWidth)
        XCTAssertGreaterThan(list.fittingSize.height, 0)
    }

    func testEachColumnIsOneAccessibilityGroupNamedByItsHeading() {
        let list = ConsequenceListView(ends: ["One"], stays: ["Two"])
        let groups = Self.descendants(of: list).filter { $0.isAccessibilityElement() && $0.accessibilityRole() == .group }

        XCTAssertEqual(groups.map { $0.accessibilityLabel() }, [L10n.string("What ends"), L10n.string("What stays")])
        XCTAssertFalse(list.isAccessibilityElement(), "the columns speak for themselves")
    }

    func testTheHeadingsTakeTheStatusTonesAndFollowALiveThemeSwitch() throws {
        let previous = AppThemePalette.current
        defer { AppThemePalette.set(previous) }
        let list = ConsequenceListView(ends: ["One"], stays: ["Two"])
        let ends = try XCTUnwrap(Self.label("consequences.ends.title", in: list))
        let stays = try XCTUnwrap(Self.label("consequences.stays.title", in: list))

        AppThemePalette.set(AppThemeStyles.cyberpunk)
        AppThemeRefresh.repaint(list)
        let endsUnderCyberpunk = Self.hex(ends.textColor, in: list)
        XCTAssertEqual(endsUnderCyberpunk, Self.hex(Design.Status.negative, in: list))
        XCTAssertEqual(Self.hex(stays.textColor, in: list), Self.hex(Design.Status.positive, in: list))

        AppThemePalette.set(AppThemeStyles.swissMinimalist)
        AppThemeRefresh.repaint(list)
        XCTAssertEqual(Self.hex(ends.textColor, in: list), Self.hex(Design.Status.negative, in: list))
        XCTAssertNotEqual(Self.hex(ends.textColor, in: list), endsUnderCyberpunk,
                          "the heading kept the first theme's ink")
    }

    // MARK: - Render

    func testRendersBothSheetsLightAndDark() throws {
        // Empty, not absent, is the case to guard: the test plan forwards `$(THREADING_RENDER_OUT)`,
        // and an empty path is the read-only volume root.
        let override = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"] ?? ""
        let directory = override.isEmpty
            ? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ThreadingRenders", isDirectory: true)
            : URL(fileURLWithPath: override)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let previous = AppThemePalette.current
        defer { AppThemePalette.set(previous) }

        let sheets: [(String, ThemedAlert)] = [
            ("sign-out", ConfirmationAlert.makeAlert(WorkroomsPreferencesViewController.signOutRequest(name: "Viktor Lundborg"))),
            ("remove", ConfirmationAlert.makeAlert(WorkroomsPreferencesViewController.removeRequest(name: "Viktor Lundborg"))),
        ]
        var written = 0
        for (themeName, theme) in [("system", AppTheme.system), ("swiss", AppThemeStyles.swissMinimalist)] {
            AppThemePalette.set(theme)
            for (appearanceName, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                for (sheetName, alert) in sheets {
                    let data = try XCTUnwrap(Self.image(of: alert, appearance: appearance), "\(sheetName) \(themeName) \(appearanceName)")
                    try data.write(to: directory.appendingPathComponent(
                        "workroom-person-\(sheetName)-\(themeName)-\(appearanceName).png"))
                    written += 1
                }
            }
        }
        XCTAssertEqual(written, 8)
    }

    // MARK: - Helpers

    private static func image(of alert: ThemedAlert, appearance name: NSAppearance.Name) -> Data? {
        guard let appearance = NSAppearance(named: name) else { return nil }
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            MainActor.assumeIsolated {
                let content = alert.makeContentView()
                content.appearance = appearance
                content.layoutSubtreeIfNeeded()
                content.frame = NSRect(origin: .zero, size: content.fittingSize)
                AppThemeRefresh.repaint(content)
                content.layoutSubtreeIfNeeded()
                guard let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
                content.cacheDisplay(in: content.bounds, to: rep)
                data = rep.representation(using: .png, properties: [:])
            }
        }
        return data
    }

    private static func hex(_ color: NSColor?, in view: NSView) -> String? {
        var hex: String?
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            hex = color?.usingColorSpace(.sRGB)?.hexString
        }
        return hex
    }

    private static func descendants(of root: NSView) -> [NSView] {
        root.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    private static func texts(in root: NSView) -> [String] {
        descendants(of: root).compactMap { ($0 as? NSTextField)?.stringValue }
    }

    private static func label(_ identifier: String, in root: NSView) -> NSTextField? {
        descendants(of: root).first { $0.accessibilityIdentifier() == identifier } as? NSTextField
    }
}
