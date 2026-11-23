import XCTest
@testable import Threading

/// The popover that orders a project's default logins.
///
/// Driven through the buttons a person presses, with the logins stated rather than discovered, so
/// the order the store ends up holding is the order the presses made. Every control names its
/// login, which is what VoiceOver reads and what keeps three identical arrows apart.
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

    private static func account(_ provider: AgentKind, _ handle: AccountHandle) -> AgentAccount {
        AgentAccount(
            provider: provider,
            handle: handle,
            configPath: "/nonexistent/\(handle.name)",
            displayName: handle.isStandard ? "Personal" : handle.name,
            presentationNameIsResolved: true
        )
    }

    private let accounts = [
        account(.claude, .standard),
        account(.claude, .named("claude-work")),
        account(.codex, .named("codex-spare"))
    ]

    private func makeEditor() throws -> (ProjectDefaultAccountsViewController, ProjectID) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("default-accounts-editor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let project = try XCTUnwrap(ProjectStore.shared.addProject(folderURL: folder))
        addTeardownBlock { ProjectStore.shared.removeProject(id: project.id) }
        let editor = ProjectDefaultAccountsViewController(
            projectID: project.id,
            store: .shared,
            accountsProvider: { [accounts] in accounts }
        )
        _ = editor.view
        return (editor, project.id)
    }

    private func button(_ identifier: String, in view: NSView) throws -> ThemedIconButton {
        try XCTUnwrap(
            descendants(of: view)
                .compactMap { $0 as? ThemedIconButton }
                .first { $0.accessibilityIdentifier() == identifier },
            "no control \(identifier)"
        )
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

    private func press(_ identifier: String, in view: NSView) throws {
        try button(identifier, in: view).onPress?()
    }

    // MARK: - Behavior

    func testAddingReorderingAndRemovingWritesTheOrderThePressesMade() throws {
        let (editor, projectID) = try makeEditor()
        let work = AccountID(provider: .claude, handle: .named("claude-work"))
        let spare = AccountID(provider: .codex, handle: .named("codex-spare"))

        try press("project-default-accounts.add.\(work.rawValue)", in: editor.view)
        try press("project-default-accounts.add.\(spare.rawValue)", in: editor.view)
        XCTAssertEqual(ProjectStore.shared.project(withID: projectID)?.defaultAccounts, [work, spare])

        try press("project-default-accounts.up.1", in: editor.view)
        XCTAssertEqual(ProjectStore.shared.project(withID: projectID)?.defaultAccounts, [spare, work])

        try press("project-default-accounts.remove.0", in: editor.view)
        XCTAssertEqual(ProjectStore.shared.project(withID: projectID)?.defaultAccounts, [work])

        try press("project-default-accounts.remove.0", in: editor.view)
        XCTAssertNil(
            ProjectStore.shared.project(withID: projectID)?.defaultAccounts,
            "an emptied order is no order, so the app-wide rule applies again"
        )
    }

    func testTheEndsOfTheOrderCannotMoveFurtherAndEveryControlNamesItsLogin() throws {
        let (editor, _) = try makeEditor()
        let work = AccountID(provider: .claude, handle: .named("claude-work"))
        let personal = AccountID(provider: .claude, handle: .standard)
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

    func testReadingTheListAsAPoolKeepsItAndDropsOnlyTheOrderControls() throws {
        let (editor, projectID) = try makeEditor()
        let work = AccountID(provider: .claude, handle: .named("claude-work"))
        let spare = AccountID(provider: .codex, handle: .named("codex-spare"))
        editor.add(work)
        editor.add(spare)

        editor.setPick(.mostRoom)
        let project = try XCTUnwrap(ProjectStore.shared.project(withID: projectID))
        XCTAssertEqual(project.defaultAccountsPick, .mostRoom)
        XCTAssertEqual(project.defaultAccounts, [work, spare], "the pick never edits the list")
        XCTAssertNil(control("project-default-accounts.up.1", in: editor.view), "a pool has no order")
        XCTAssertNotNil(control("project-default-accounts.remove.1", in: editor.view))
        XCTAssertEqual(editor.next, work, "nothing is known, so the list decides")

        editor.setPick(.inOrder)
        XCTAssertNil(
            ProjectStore.shared.project(withID: projectID)?.defaultAccountsPick,
            "in order is stored as nothing, the answer before there was a choice"
        )
        XCTAssertTrue(try button("project-default-accounts.up.1", in: editor.view).isEnabled)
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
    }

    func testAPhoneThatPredatesThePickCannotResetIt() throws {
        let (editor, projectID) = try makeEditor()
        let work = AccountID(provider: .claude, handle: .named("claude-work"))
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
        editor.add(AccountID(provider: .claude, handle: .named("claude-work")))
        let before = descendants(of: editor.view).count

        AppThemePalette.set(AppThemeStyles.cyberpunk)
        defer { AppThemePalette.set(.system) }
        NotificationCenter.default.post(AppThemeDidChange(themeID: AppThemeStyles.cyberpunk.id))

        XCTAssertEqual(descendants(of: editor.view).count, before)
        XCTAssertEqual(editor.list, [AccountID(provider: .claude, handle: .named("claude-work"))])
    }

    // MARK: - Rendered State

    func testRendersTheEditorToImages() throws {
        let (editor, _) = try makeEditor()
        editor.add(AccountID(provider: .claude, handle: .named("claude-work")))
        editor.add(AccountID(provider: .codex, handle: .named("codex-spare")))
        editor.add(AccountID(provider: .claude, handle: .named("claude-gone")))

        try FileManager.default.createDirectory(at: Render.directory, withIntermediateDirectories: true)
        for (prefix, pick) in [("", ProjectAccountPick.inOrder), ("pool-", .mostRoom)] {
            editor.setPick(pick)
            for (name, appearanceName) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
                editor.view.appearance = appearance
                var data: Data?
                appearance.performAsCurrentDrawingAppearance {
                    editor.rebuild()
                    editor.view.layoutSubtreeIfNeeded()
                    editor.view.setFrameSize(editor.view.fittingSize)
                    editor.view.layoutSubtreeIfNeeded()
                    guard let rep = editor.view.bitmapImageRepForCachingDisplay(
                        in: editor.view.bounds
                    ) else { return }
                    editor.view.wantsLayer = true
                    editor.view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
                    editor.view.cacheDisplay(in: editor.view.bounds, to: rep)
                    data = rep.representation(using: .png, properties: [:])
                }
                let url = Render.directory
                    .appendingPathComponent("project-default-accounts-\(prefix)\(name).png")
                try XCTUnwrap(data, "the editor did not render in \(prefix)\(name)").write(to: url)
            }
            // What the first render of this showed: a row whose badge and order controls had
            // dropped under its words, because the popover left them too little room.
            let title = pick == .inOrder ? "1. claude-work" : "claude-work"
            try assertNextChatBadgeSitsBesideItsWords(titled: title, in: editor.view)
        }
        XCTAssertGreaterThan(editor.view.fittingSize.height, 0)
    }

    private func assertNextChatBadgeSitsBesideItsWords(titled title: String, in root: NSView) throws {
        let badge = try XCTUnwrap(descendants(of: root).compactMap { $0 as? ThemedStatusBadge }.first)
        let titleField = try XCTUnwrap(
            descendants(of: root)
                .compactMap { $0 as? NSTextField }
                .first { $0.stringValue == title }
        )
        let words = try XCTUnwrap(titleField.superview)
        let badgeFrame = badge.convert(badge.bounds, to: root)
        let wordsFrame = words.convert(words.bounds, to: root)
        XCTAssertTrue(
            (wordsFrame.minY...wordsFrame.maxY).contains(badgeFrame.midY),
            "the Next chat badge fell under \(title)'s words: \(badgeFrame) vs \(wordsFrame)"
        )

        // Every row's last control ends at the same edge, wherever its words end.
        let removes = descendants(of: root)
            .compactMap { $0 as? ThemedIconButton }
            .filter { $0.accessibilityIdentifier().hasPrefix("project-default-accounts.remove.") }
            .map { $0.convert($0.bounds, to: root).maxX }
        XCTAssertGreaterThan(removes.count, 1)
        XCTAssertLessThan((removes.max() ?? 0) - (removes.min() ?? 0), 1, "controls at \(removes)")
    }
}
