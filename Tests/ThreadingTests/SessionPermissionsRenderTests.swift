import AppKit
import XCTest
@testable import Threading

@MainActor
final class SessionPermissionsRenderTests: HostedStoreTestCase {
    func testPermissionsInShippingShell() async throws {
        let store = ProjectStore.shared
        let project = try XCTUnwrap(store.addProject(folderURL: URL(fileURLWithPath: NSTemporaryDirectory())))
        let parent = try XCTUnwrap(store.addSession(to: project.id, kind: .claude, usesNativeUI: true, title: "VERIFICATION"))
        XCTAssertNotNil(ControlGrantStore.shared.conferManager(sessionID: parent.id, origin: .user(command: "fixture")))
        XCTAssertTrue(ControlGrantStore.shared.setDelegationAccount(sessionID: parent.id,
            provider: .codex, handle: .standard, maximumPermissionMode: .plan))
        let colleague = AccountHandle(storedName: "colleague")
        XCTAssertTrue(ControlGrantStore.shared.blockDelegationAccount(sessionID: parent.id,
            provider: .claude, handle: colleague))
        for (kind, title, brief) in [
            (AgentKind.codex, "Independent review", "Check the implementation and report regressions."),
            (AgentKind.claude, "Verification", "Run the focused checks and keep the results for review.")
        ] {
            let child = try XCTUnwrap(store.addSession(to: project.id, kind: kind, usesNativeUI: true, title: title))
            guard case .adopted = ControlGrantStore.shared.adopt(childID: child.id, by: parent.id, brief: brief) else {
                return XCTFail("Could not create the managed-chat fixture")
            }
        }
        let accounts = [
            AgentAccount(provider: .claude, handle: .standard, configPath: "/tmp/permissions-claude", displayName: "Sonda"),
            AgentAccount(provider: .codex, handle: .standard, configPath: "/tmp/permissions-codex", displayName: "Independent reviews"),
            AgentAccount(provider: .claude, handle: colleague, configPath: "/tmp/permissions-colleague", displayName: "Colleague")
        ]
        let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"] ?? NSTemporaryDirectory())
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let oldTheme = AppThemePalette.current
        let oldAppearance = NSApp.appearance
        let oldMotion = Design.Motion.reduceMotionOverrideForTesting
        defer {
            AppThemePalette.set(oldTheme)
            NSApp.appearance = oldAppearance
            Design.Motion.reduceMotionOverrideForTesting = oldMotion
        }
        Design.Motion.reduceMotionOverrideForTesting = true
        for (name, theme, appearanceName) in [
            ("light", AppTheme.system, NSAppearance.Name.aqua),
            ("dark", AppTheme.system, NSAppearance.Name.darkAqua),
            ("cyberpunk", AppThemeStyles.cyberpunk, NSAppearance.Name.darkAqua)
        ] {
            AppThemePalette.set(theme)
            let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
            NSApp.appearance = appearance
            let main = makeMainWindowController(initialFramePlan: .useDefaultFrame)
            let window = try XCTUnwrap(main.window)
            window.appearance = appearance
            window.setContentSize(NSSize(width: 1_360, height: 920))
            let root = try XCTUnwrap(window.contentView)
            let chat = requireConversationViewController(agentSession: parent, project: project, customizationLookup: { _ in .empty })
            main.containerViewController.setCurrentSessionForTesting(parent.id)
            main.containerViewController.attachConversation(chat)
            main.sidebarViewController.mountInitialTreeIfNeeded()
            main.sidebarViewController.select(sessionID: parent.id, notifyDelegate: false)
            let panel = main.displayPaneController
            panel.permissionAccounts = { kind in accounts.filter { $0.provider == kind } }
            panel.showSession(parent.id)
            XCTAssertTrue(panel.performPanelCommand(.permissions, title: "Permissions", for: parent.id))
            let permissions = panel.activatePermissions(for: parent.id)
            XCTAssertTrue(permissions === panel.activatePermissions(for: parent.id), "One pane per chat")
            await permissions.prepareAccounts()
            // Discovery yields to the main loop, including the window's initial restoration.
            // Establish the selected workspace after that handoff, just as selection does.
            main.containerViewController.setCurrentSessionForTesting(parent.id)
            main.syncDisplayPane(to: parent.id)
            window.setContentSize(NSSize(width: 1_360, height: 920))
            main.setDisplayPaneVisible(true, animated: false)
            for width: CGFloat in [440, 360] {
                _ = panel.activatePermissions(for: parent.id)
                root.layoutSubtreeIfNeeded()
                let split = main.contentSplitController.splitView
                split.setPosition(split.bounds.width - width - split.dividerThickness, ofDividerAt: 0)
                for feature in descendants(permissions.view).compactMap({ $0 as? SettingsFeatureView }) {
                    if ["chat.permissions.feature.codex:default", "chat.permissions.feature.claude:colleague"]
                        .contains(feature.disclosure.accessibilityIdentifier()) {
                        feature.setExpanded(true)
                    }
                }
                AppThemeRefresh.repaint(root)
                root.layoutSubtreeIfNeeded()
                root.layoutSubtreeIfNeeded()
                XCTAssertTrue(panel.view.isDescendant(of: root))
                XCTAssertFalse(panel.view.isHiddenOrHasHiddenAncestor)
                XCTAssertEqual(panel.view.bounds.width, width, accuracy: 2)
                XCTAssertEqual(root.bounds.width, 1_360, accuracy: 2)
                XCTAssertTrue(permissions.view.isDescendant(of: panel.view))
                let bitmap = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: root.bounds))
                root.cacheDisplay(in: root.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(to: output.appendingPathComponent("session-permissions-\(name)-\(Int(width)).png"))
                let buttons = descendants(permissions.view).compactMap { $0 as? ThemedButton }.filter { !$0.isHidden }
                XCTAssertFalse(buttons.isEmpty)
                for button in buttons {
                    let rect = button.convert(button.bounds, to: permissions.view)
                    XCTAssertGreaterThanOrEqual(rect.minX, -1)
                    XCTAssertLessThanOrEqual(rect.maxX, permissions.view.bounds.width + 1)
                }
                XCTAssertNotNil(panel.activateSupervision(for: parent.id))
                AppThemeRefresh.repaint(root)
                root.layoutSubtreeIfNeeded()
                root.layoutSubtreeIfNeeded()
                XCTAssertEqual(panel.view.bounds.width, width, accuracy: 2)
                let managed = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: root.bounds))
                root.cacheDisplay(in: root.bounds, to: managed)
                try XCTUnwrap(managed.representation(using: .png, properties: [:]))
                    .write(to: output.appendingPathComponent("manager-role-chats-shell-\(name)-\(Int(width)).png"))
            }
            chat.terminate()
            window.orderOut(nil)
            window.delegate = nil
            window.contentViewController = nil
            main.window = nil
        }
    }

    private func descendants(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(descendants) }
}
