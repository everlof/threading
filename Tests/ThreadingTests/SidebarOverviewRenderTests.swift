import AppKit
import XCTest
@testable import Threading

/// Draws the whole chat sidebar at a realistic size — three projects, branch groups, pinned
/// chats, a Codex chat and chats with settings of their own — and writes it out in both
/// appearances.
///
/// The row storybook (`SidebarRowRenderTests`) reviews one row at a time, which is where the
/// trailing slot's states belong. What it cannot show is the list as a person reads it: the
/// rhythm between project headings, branch groups and rows, how many chats fit in a column, and
/// whether the hierarchy reads at a glance. This is that picture, built through the production
/// store and outline rather than drawn to look like them.
@MainActor
final class SidebarOverviewRenderTests: XCTestCase {

    private var windows: [NSWindow] = []
    private var stateManagers: [StateManager] = []
    private var directories: [URL] = []

    override func tearDown() {
        for window in windows { window.orderOut(nil) }
        windows.removeAll()
        stateManagers.removeAll()
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        directories.removeAll()
        super.tearDown()
    }

    func testRendersARealisticSidebar() throws {
        // Both trees the app offers, at the width it opens at, and the compact tree a step wider.
        try render(named: "tree", compactTree: false, width: SidebarDefaults.relaxedDensityWidth)
        try render(named: "compact", compactTree: true, width: SidebarDefaults.relaxedDensityWidth)
        try render(named: "compact-wide", compactTree: true, width: SidebarOverviewDefaults.wideWidth)
        try render(named: "tree-wide", compactTree: false, width: SidebarOverviewDefaults.wideWidth)
    }

    private func render(named name: String, compactTree: Bool, width: CGFloat) throws {
        let previous = AppSettings.shared.compactsSidebarTree
        NativeSidebarPipelineOptions.setCompactTree(compactTree)
        defer { NativeSidebarPipelineOptions.setCompactTree(previous) }

        let (controller, store) = try makeSidebar(width: width)
        let selected = try XCTUnwrap(
            store.projects.first?.sessions.first { $0.title == SidebarOverviewDefaults.selectedTitle }
        )
        controller.select(sessionID: selected.id, notifyDelegate: false)
        let window = try XCTUnwrap(windows.last)
        let view = try XCTUnwrap(window.contentView)

        let directory = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"]
            .flatMap { $0.isEmpty ? nil : $0 }
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("ThreadingRenders", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        for (appearanceName, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            AppThemeRefresh.repaint(view)
            view.layoutSubtreeIfNeeded()

            // At twice the point size, as a Retina display draws it: the window is never shown,
            // so its own backing scale is 1 and a 1x picture blurs every glyph being reviewed.
            let bitmap = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(view.bounds.width * SidebarOverviewDefaults.renderScale),
                pixelsHigh: Int(view.bounds.height * SidebarOverviewDefaults.renderScale),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ))
            bitmap.size = view.bounds.size
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: directory.appendingPathComponent("sidebar-overview-\(name)-\(appearanceName).png"))
        }
    }

    // MARK: - Fixture

    private func makeSidebar(width: CGFloat) throws -> (ProjectSidebarViewController, ProjectStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "threading-sidebar-overview-\(UUID().uuidString)",
            isDirectory: true
        )
        directories.append(root)

        // The shape of a working sidebar, not of a demo: chats named with one upper-case word
        // (what most chats are renamed to), Claude and Codex in equal measure, projects from
        // one chat to more than the preview's five, and one chat with a setting of its own.
        // Newest first, a minute apart, so the recent-activity order — and which five chats the
        // preview keeps — is the same on every run.
        let projects: [(String, [(String, AgentKind, String)])] = [
            ("AnotherTerminal", [
                (SidebarOverviewDefaults.selectedTitle, .claude, "master"),
                ("WORKROOM", .codex, "master"),
                ("SIDEBAR", .claude, "master"),
                ("PAIRING", .codex, "master"),
                ("SPARKLE", .codex, "master"),
                ("MIRROR", .claude, "master"),
                ("LIMITS", .codex, "master")
            ]),
            ("sonda", [
                ("RELEASE", .claude, "develop"),
                ("LOGIN", .codex, "develop"),
                ("QUOTEFLOW", .claude, "feature/quote-flow"),
                ("QUOTEPDF", .codex, "feature/quote-flow")
            ]),
            ("takto", [
                ("SUPPORT", .codex, "support-tickets"),
                ("INVOICES", .claude, "main")
            ]),
            ("klarinett", [("MOMENTUM", .claude, "main")]),
            ("wordy", [("BOARDPAR", .codex, "main")])
        ]
        let now = Date()
        var built: [Project] = []
        for (offset, (name, chats)) in projects.enumerated() {
            var project = Project(name: name, folderURL: root.appendingPathComponent(name))
            project.sessions = chats.enumerated().map { index, entry in
                var chat = self.session(
                    entry.0,
                    kind: entry.1,
                    branch: entry.2,
                    autoCompact: entry.0 == SidebarOverviewDefaults.selectedTitle ? .tokens(300_000) : nil
                )
                chat.lastActiveAt = now.addingTimeInterval(
                    -Double(offset * 100 + index) * SidebarOverviewDefaults.activityStep
                )
                return chat
            }
            built.append(project)
        }

        let manager = StateManager(appSupportDirectory: root)
        stateManagers.append(manager)
        XCTAssertTrue(manager.saveProjectsState(ProjectsState(projects: built)))
        let store = ProjectStore(stateManager: manager)
        let controller = ProjectSidebarViewController(projectStore: store)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 760),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        windows.append(window)
        window.setContentSize(NSSize(width: width, height: 760))
        controller.view.frame = NSRect(x: 0, y: 0, width: width, height: 760)
        controller.view.layoutSubtreeIfNeeded()
        return (controller, store)
    }

    private func session(
        _ title: String,
        kind: AgentKind = .claude,
        branch: String,
        pinned: Bool = false,
        muted: Bool = false,
        autoCompact: ClaudeAutoCompactWindow? = nil
    ) -> AgentSession {
        var session = AgentSession(kind: kind, title: title)
        session.branch = branch
        session.isPinned = pinned
        session.autoCompactWindow = autoCompact
        if muted { session.notificationsMuted = true }
        return session
    }
}

private enum SidebarOverviewDefaults {
    static let selectedTitle = "AUTOCOMPACT"
    /// The width a working sidebar was measured at, against the 240 it opens at.
    static let wideWidth: CGFloat = 258
    static let activityStep: TimeInterval = 60
    static let renderScale: CGFloat = 2
}
