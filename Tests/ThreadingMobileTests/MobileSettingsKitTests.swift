import SwiftUI
import ThreadingRemoteKit
import UIKit
import XCTest
@testable import ThreadingMobile

/// The settings kit (`MobileSettingsKit.swift`) and the pages assembled from it.
///
/// What is asserted is what the pages promise a reader and the kit exists to keep: every row a
/// whole tap target, an explanation moved behind a "?" still spoken in full, a switch heard once,
/// a state read by its word. What is drawn — `THREADING_RENDER_OUT` — is every page whole, in a
/// dark, a light and a square theme, because spacing and alignment are reviewed in a picture.
@MainActor
final class MobileSettingsKitTests: XCTestCase {

    // MARK: - Words

    func testHelpSpeaksEveryParagraphInOrder() {
        let help = MobileSettingsHelp(.verbatim("First."), .verbatim("Second."))
        XCTAssertEqual(help.paragraphs, ["First.", "Second."])
        XCTAssertEqual(help.spokenSummary, "First. Second.")
    }

    // MARK: - Rows

    /// The smallest row is still a whole tap target, whatever it ends with.
    func testEveryKindOfRowStandsAtLeastATapTargetTall() {
        let rows: [(String, AnyView)] = [
            ("plain", AnyView(MobileSettingsRow(title: .verbatim("Status")))),
            ("value", AnyView(MobileSettingsValueRow(title: .verbatim("Reused"), value: .verbatim("31")))),
            ("switch", AnyView(MobileSettingsToggleRow(title: .verbatim("Theme motion"), isOn: .constant(true)))),
            ("action", AnyView(MobileSettingsActionRow(title: .verbatim("Sign Out")) {})),
            ("badge", AnyView(MobileSettingsRow(title: .verbatim("Status")) {
                MobileStatusBadge(text: "Online", tone: .positive)
            })),
        ]
        for (name, row) in rows {
            let host = UIHostingController(rootView: row.mobileTheme(RemoteThemePalette(nil)))
            let size = host.sizeThatFits(in: CGSize(width: 393, height: CGFloat.greatestFiniteMagnitude))
            XCTAssertGreaterThanOrEqual(size.height, MobileDesign.Size.minimumTapTarget, name)
        }
    }

    /// A tiled card's hairline starts where its words do, not at the card's edge or the tile's.
    func testATiledDividerStartsWhereTheWordsDo() {
        XCTAssertEqual(
            MobileSettingsMetrics.textAfterTile,
            MobileSettingsMetrics.rowInset + MobileSettingsMetrics.tile + MobileDesign.Spacing.medium
        )
    }

    // MARK: - Accessibility

    /// Moving a paragraph behind a press must not take it from anybody: the "?" is named for
    /// what it explains and speaks the whole explanation as its hint.
    func testTheHelpButtonSpeaksItsSubjectAndTheWholeExplanation() throws {
        let restore = try MobileAccessibilityTestRuntime.enableAutomation()
        defer { restore() }
        let help = MobileSettingsHelp(.verbatim("The code under a Mac is the identity this iPhone pins."))
        let window = try mount(MobileSettingsSection(.verbatim("Macs"), help: help) {
            MobileSettingsRow(title: .verbatim("Studio"))
        })
        defer { window.isHidden = true }

        let button = try XCTUnwrap(MobileAccessibilityTestRuntime.element(
            labelled: MobileL10n.string("About %@", "Macs"),
            in: window
        ))
        XCTAssertEqual(button.accessibilityHint, help.spokenSummary)
        XCTAssertTrue(button.accessibilityTraits.contains(.button))
    }

    /// A switch that cannot be changed right now is when its explanation is wanted most, so the
    /// row's `disabled` stops at the switch and leaves the "?" working.
    func testTheHelpOfADisabledRowCanStillBeOpened() throws {
        let restore = try MobileAccessibilityTestRuntime.enableAutomation()
        defer { restore() }
        let window = try mount(MobileSettingsSection {
            MobileSettingsToggleRow(
                title: .verbatim("Use this Mac for widgets"),
                help: MobileSettingsHelp(.verbatim("Add a Threading widget from the Home Screen.")),
                isOn: .constant(false)
            )
            .disabled(true)
        })
        defer { window.isHidden = true }

        let help = try XCTUnwrap(MobileAccessibilityTestRuntime.element(
            labelled: MobileL10n.string("About %@", "Use this Mac for widgets"),
            in: window
        ))
        XCTAssertFalse(help.accessibilityTraits.contains(.notEnabled))
        let toggle = try XCTUnwrap(MobileAccessibilityTestRuntime.element(
            labelled: "Use this Mac for widgets",
            in: window
        ))
        XCTAssertTrue(toggle.accessibilityTraits.contains(.notEnabled))
    }

    /// A switch is heard once, as a switch named by its title — not the title, then a switch
    /// with no name.
    func testASwitchRowIsOneSwitchNamedByItsTitle() throws {
        let restore = try MobileAccessibilityTestRuntime.enableAutomation()
        defer { restore() }
        let window = try mount(MobileSettingsSection {
            MobileSettingsToggleRow(
                title: .verbatim("Theme motion"),
                detail: .verbatim("Animates the backdrop"),
                isOn: .constant(true)
            )
        })
        defer { window.isHidden = true }

        let named = elements(labelled: "Theme motion", in: window)
        XCTAssertEqual(named.count, 1, "the title is spoken by the switch alone")
        XCTAssertEqual(named.first?.accessibilityHint, "Animates the backdrop")
    }

    /// A state is read by its word; the dot and the plate say nothing of their own.
    func testABadgeIsReadAsItsWord() throws {
        let restore = try MobileAccessibilityTestRuntime.enableAutomation()
        defer { restore() }
        let window = try mount(MobileSettingsSection {
            MobileSettingsRow(title: .verbatim("Status")) {
                MobileStatusBadge(text: "Online", tone: .positive)
            }
        })
        defer { window.isHidden = true }

        XCTAssertEqual(elements(labelled: "Online", in: window).count, 1)
    }

    /// Presence and typing are Collaboration's; Notifications no longer repeats them, because
    /// they never notify.
    func testCollaborationSwitchesLiveOnCollaborationAlone() throws {
        let restore = try MobileAccessibilityTestRuntime.enableAutomation()
        defer { restore() }
        let defaults = try scratchDefaults()
        let model = demoModel(defaults: defaults)
        let notifications = try mount(
            NavigationStack { NotificationSettingsView() },
            model: model,
            defaults: defaults,
            height: 2_000
        )
        defer { notifications.isHidden = true }
        XCTAssertTrue(elements(labelled: MobileL10n.string("People in open sessions"), in: notifications).isEmpty)

        let collaboration = try mount(
            NavigationStack { CollaborationSettingsView() },
            model: model,
            defaults: defaults
        )
        defer { collaboration.isHidden = true }
        XCTAssertEqual(elements(labelled: MobileL10n.string("People in open sessions"), in: collaboration).count, 1)
        XCTAssertEqual(elements(labelled: MobileL10n.string("Typing indicators"), in: collaboration).count, 1)
    }

    // MARK: - Pages

    /// Every settings page whole, for review: the demo Mac's dark theme, the light demo theme
    /// and Swiss Minimalist's square corners.
    func testRendersEverySettingsPage() throws {
        guard let out = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"], !out.isEmpty else {
            throw XCTSkip("Set THREADING_RENDER_OUT to draw every settings page")
        }
        let directory = URL(fileURLWithPath: out, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let defaults = try scratchDefaults()
        let model = demoModel(defaults: defaults)
        let session = try XCTUnwrap(model.me?.sessions.first)
        let themes: [(String, RemoteThemePalette)] = [
            ("dark", RemoteThemePalette(model.appTheme)),
            ("light", RemoteThemePalette(RemoteAppModel.demoLightTheme)),
            ("square", RemoteThemePalette(try XCTUnwrap(
                RemoteAppModel.demoCatalogThemes.first { $0.id == "swiss-minimalist" }
            ))),
        ]
        let pages: [(String, CGFloat, AnyView)] = [
            ("settings", 2_300, AnyView(MobileSettingsView())),
            ("collaboration", 700, AnyView(NavigationStack { CollaborationSettingsView() })),
            ("advanced", 2_700, AnyView(NavigationStack {
                AdvancedConnectionSettingsView(pool: .evidenceFixture())
            })),
            ("local-diagnostics", 1_000, AnyView(NavigationStack { MobileDiagnosticsView() })),
            ("app-diagnostics", 900, AnyView(NavigationStack {
                SentryDiagnosticsSettingsView(status: .evidenceFixture(isEnabled: true))
            })),
            ("diagnostics", 1_300, AnyView(NavigationStack { RemoteDiagnosticsView() })),
            ("notifications", 1_900, AnyView(NavigationStack { NotificationSettingsView() })),
            ("terminal-keys", 900, AnyView(NavigationStack { TerminalKeyboardAgentList() })),
            ("terminal-key-editor", 1_300, AnyView(NavigationStack {
                TerminalKeyboardEditorContent(agentKind: "claude")
            })),
            ("app-icon", 1_900, AnyView(NavigationStack { MobileAppIconSettingsView() })),
            ("face-id-ready", 900, AnyView(NavigationStack { MobileSecretApprovals(preview: .ready) })),
            ("face-id-enroll", 1_000, AnyView(NavigationStack { MobileSecretApprovals(preview: .enroll) })),
            ("chat-settings", 900, AnyView(MobileSessionSettingsView(
                sessionID: session.id,
                onAccountMoved: {},
                onContinued: { _ in }
            ))),
        ]
        for (themeName, theme) in themes {
            for (name, height, page) in pages {
                let window = try mount(page, model: model, defaults: defaults, theme: theme, height: height)
                let host = try XCTUnwrap(window.rootViewController)
                let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
                    host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
                }
                try XCTUnwrap(image.pngData())
                    .write(to: directory.appendingPathComponent("settings-\(name)-\(themeName).png"))
                window.isHidden = true
            }
        }
    }

    // MARK: - Fixture

    /// A defaults suite of this test's own, erased when it ends, so nothing it stores reaches the
    /// host app's preferences or the next test.
    private func scratchDefaults() throws -> UserDefaults {
        let suite = "MobileSettingsKitTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func demoModel(defaults: UserDefaults) -> RemoteAppModel {
        let model = RemoteAppModel(continuity: MobileSessionContinuityStore(defaults: defaults))
        model.startDemo()
        return model
    }

    /// Mounts `page` in a window with the demo Mac — a scratch one unless `model` is given.
    private func mount<Page: View>(
        _ page: Page,
        model: RemoteAppModel? = nil,
        defaults: UserDefaults? = nil,
        theme: RemoteThemePalette = RemoteThemePalette(nil),
        height: CGFloat = 844
    ) throws -> UIWindow {
        let defaults = try defaults ?? scratchDefaults()
        let model = model ?? demoModel(defaults: defaults)
        let host = UIHostingController(rootView: page
            .environmentObject(model)
            .environmentObject(RemoteNotificationManager())
            .environmentObject(MobileTerminalKeyboardStore(defaults: defaults))
            .mobileTheme(theme))
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: .zero)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: height)
        window.rootViewController = host
        window.makeKeyAndVisible()
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        window.layoutIfNeeded()
        return window
    }

    /// Every accessibility element labelled `label` under `root`, leaves included.
    private func elements(labelled label: String, in root: NSObject) -> [NSObject] {
        var found: [NSObject] = []
        var pending = [root]
        var visited = Set<ObjectIdentifier>()
        while let element = pending.popLast() {
            guard visited.insert(ObjectIdentifier(element)).inserted,
                  (element as? UIView)?.isHidden != true else { continue }
            if element.accessibilityLabel == label, element.isAccessibilityElement {
                found.append(element)
                continue
            }
            guard !element.isAccessibilityElement else { continue }
            let children = (element.automationElements as? [NSObject])
                ?? (element.accessibilityElements as? [NSObject]) ?? []
            pending.append(contentsOf: children)
            if children.isEmpty {
                let count = element.accessibilityElementCount()
                if count > 0, count != NSNotFound {
                    pending.append(contentsOf: (0..<count).compactMap {
                        element.accessibilityElement(at: $0) as? NSObject
                    })
                }
            }
            pending.append(contentsOf: (element as? UIView)?.subviews ?? [])
        }
        return found
    }
}
