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

    override func tearDown() async throws {
        await MainActor.run {
            for window in windows { window.orderOut(nil) }
            windows.removeAll()
            stateManagers.removeAll()
            for directory in directories { try? FileManager.default.removeItem(at: directory) }
            directories.removeAll()
        }
        try await super.tearDown()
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
        // The app's own theme, so a before and an after are drawn alike whatever an earlier test
        // in the same process left applied.
        let previousTheme = AppThemeLibrary.current
        AppThemeLibrary.apply(AppThemeLibrary.defaultTheme)
        defer { AppThemeLibrary.apply(previousTheme) }

        let (controller, store) = try makeSidebar(width: width)
        let selected = try XCTUnwrap(
            store.projects.first?.sessions.first { $0.title == SidebarOverviewDefaults.selectedTitle }
        )
        controller.select(sessionID: selected.id, notifyDelegate: false)
        let window = try XCTUnwrap(windows.last)
        let view = try XCTUnwrap(window.contentView)
        view.layoutSubtreeIfNeeded()
        // The pointer on a project and on a chat, so the picture shows both plates and the
        // controls they reveal — the hover is part of the grid it is reviewed against.
        // The controls a hover reveals fade in; with motion reduced they arrive at once, so the
        // picture holds them without waiting on a run loop that would notice no real pointer.
        let previousMotion = Design.Motion.reduceMotionOverrideForTesting
        Design.Motion.reduceMotionOverrideForTesting = true
        defer { Design.Motion.reduceMotionOverrideForTesting = previousMotion }
        let hovered = try hover(titles: ["takto", "WORKROOM"], in: controller, window: window)
        defer {
            if let exit = Self.pointerEvent(.mouseExited, in: window) {
                hovered.forEach { $0.mouseExited(with: exit) }
            }
        }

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

    /// The column is one grid: the brand's logo, every project badge, branch symbol and agent
    /// mark, and Settings' gear centre on one column; the wordmark and every name and title start
    /// on one; the header's and the footer's last icons centre on the column a chat's status and
    /// archive button share. Asked of the views as laid out, at the opening width and a narrow
    /// one, because the columns move with the density.
    func testTheColumnIsOneGrid() throws {
        let previous = AppSettings.shared.compactsSidebarTree
        NativeSidebarPipelineOptions.setCompactTree(true)
        defer { NativeSidebarPipelineOptions.setCompactTree(previous) }

        for width in [SidebarOverviewDefaults.wideWidth, SidebarOverviewDefaults.narrowWidth] {
            let (controller, _) = try makeSidebar(width: width)
            let root = controller.view
            root.layoutSubtreeIfNeeded()
            func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: root) }

            let outline = try XCTUnwrap(descendants(of: NSOutlineView.self, in: root).first)
            var marks: [(String, CGFloat)] = []
            var texts: [(String, CGFloat)] = []
            for row in 0..<outline.numberOfRows {
                guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) else { continue }
                if let visual = descendants(of: ThemedProjectRowView.self, in: cell).first,
                   !visual.iconView.isHidden {
                    marks.append((visual.titleLabel.stringValue, frame(visual.iconView).midX))
                    texts.append((visual.titleLabel.stringValue, frame(visual.titleLabel).minX))
                }
                if let visual = descendants(of: ThemedSessionRowContentView.self, in: cell).first {
                    marks.append((visual.titleLabel.stringValue, frame(visual.iconView).midX))
                    texts.append((visual.titleLabel.stringValue, frame(visual.titleLabel).minX))
                }
            }
            let brand = try XCTUnwrap(descendants(of: SidebarBrandView.self, in: root).first)
            let logo = try XCTUnwrap(descendants(of: ThreadingMarkView.self, in: brand).first)
            let wordmark = try XCTUnwrap(descendants(of: MorphingTitleLabel.self, in: brand).first)
            marks.append(("brand", frame(logo).midX))
            texts.append(("wordmark", frame(wordmark).minX))
            let settings = try XCTUnwrap(view(identified: "sidebar.settings", in: root) as? ThemedButton)
            marks.append(("Settings", frame(settings).minX + settings.columnMarkCentreOffset))

            let markColumn = try XCTUnwrap(marks.first?.1)
            for (name, x) in marks {
                XCTAssertEqual(x, markColumn, accuracy: SidebarOverviewDefaults.tolerance,
                               "\(width)pt: \(name)'s mark is off the mark column")
            }
            let textColumn = try XCTUnwrap(texts.first?.1)
            for (name, x) in texts {
                XCTAssertEqual(x, textColumn, accuracy: SidebarOverviewDefaults.tolerance,
                               "\(width)pt: \(name) is off the text column")
            }

            let status = try XCTUnwrap(view(identified: "sidebar.session.status", in: root))
            let statusCentre = frame(status).midX
            // The second column is where a row's hover pair puts its other control — a project's
            // +, a chat's ⋯ — one button and the pair's spacing in from the status column.
            let secondCentre = statusCentre - SidebarRowDefaults.trailingSlotSize - SidebarRowDefaults.hoverButtonSpacing
            for band in descendants(of: PaneHeaderView.self, in: root) + descendants(of: PaneFooterView.self, in: root) {
                let icons = descendants(of: ThemedIconButton.self, in: band).sorted { frame($0).maxX > frame($1).maxX }
                let last = try XCTUnwrap(icons.first)
                XCTAssertEqual(frame(last).midX, statusCentre, accuracy: SidebarOverviewDefaults.tolerance,
                               "\(width)pt: a band's last icon is off the status column")
                if icons.count > 1 {
                    XCTAssertEqual(frame(icons[1]).midX, secondCentre, accuracy: SidebarOverviewDefaults.tolerance,
                                   "\(width)pt: a band's second icon is off the hover pair's second column")
                }
            }
        }
    }

    /// A heading sits with the rows it heads: the space a group carries stands above its
    /// project's name, so the name is nearer its first chat than the rule over it, and the
    /// row's plate is a chat's height rather than the gap and the rule as well.
    func testAHeadingSitsWithItsRowsAndItsPlateIsARowsHeight() throws {
        let previous = AppSettings.shared.compactsSidebarTree
        NativeSidebarPipelineOptions.setCompactTree(true)
        defer { NativeSidebarPipelineOptions.setCompactTree(previous) }

        let (controller, _) = try makeSidebar(width: SidebarOverviewDefaults.wideWidth)
        let root = controller.view
        root.layoutSubtreeIfNeeded()
        func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: root) }
        let outline = try XCTUnwrap(descendants(of: NSOutlineView.self, in: root).first)

        var checkedHeadings = 0
        for row in 1..<max(1, outline.numberOfRows - 1) {
            guard let rowView = outline.rowView(atRow: row, makeIfNecessary: false) as? SidebarHoverRowView,
                  rowView.showsGroupRule,
                  let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false),
                  let heading = descendants(of: ThemedProjectRowView.self, in: cell).first?.titleLabel,
                  let next = outline.view(atColumn: 0, row: row + 1, makeIfNecessary: false),
                  let nextTitle = (descendants(of: ThemedSessionRowContentView.self, in: next).first?.titleLabel
                                   ?? descendants(of: ThemedProjectRowView.self, in: next).first?.titleLabel)
            else { continue }
            checkedHeadings += 1

            let ruleBottom = frame(rowView).minY + SidebarDefaults.compactGroupRuleOffset
                + SidebarDefaults.compactGroupRuleHeight
            let above = frame(heading).minY - ruleBottom
            let below = frame(nextTitle).minY - frame(heading).maxY
            XCTAssertGreaterThan(above, below, "\(heading.stringValue) sits nearer the rule than its first row")

            XCTAssertEqual(rowView.contentTopInset, rowView.bounds.height - SidebarDefaults.rowHeight,
                           accuracy: 0.5, "\(heading.stringValue)'s plate spans its group's gap")
            XCTAssertEqual(frame(cell).height, SidebarDefaults.rowHeight, accuracy: 0.5,
                           "\(heading.stringValue)'s content band is not a row's height")
        }
        XCTAssertGreaterThan(checkedHeadings, 0, "the fixture showed no heading below a rule")
    }

    // MARK: - Hover

    private func hover(titles: [String], in controller: ProjectSidebarViewController, window: NSWindow) throws -> [NSView] {
        let outline = try XCTUnwrap(descendants(of: NSOutlineView.self, in: controller.view).first)
        var hovered: [NSView] = []
        for row in 0..<outline.numberOfRows {
            guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false),
                  let rowView = outline.rowView(atRow: row, makeIfNecessary: false) else { continue }
            let title = descendants(of: ThemedSessionRowContentView.self, in: cell).first?.titleLabel.stringValue
                ?? descendants(of: ThemedProjectRowView.self, in: cell).first?.titleLabel.stringValue
            guard let title, titles.contains(title),
                  let event = Self.pointerEvent(.mouseEntered, in: window) else { continue }
            rowView.mouseEntered(with: event)
            cell.mouseEntered(with: event)
            hovered += [rowView, cell]
        }
        return hovered
    }

    private static func pointerEvent(_ type: NSEvent.EventType, in window: NSWindow) -> NSEvent? {
        NSEvent.enterExitEvent(
            with: type,
            location: NSPoint(x: -100, y: -100),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            trackingNumber: 0,
            userData: nil
        )
    }

    private func view(identified identifier: String, in root: NSView) -> NSView? {
        if root.accessibilityIdentifier() == identifier { return root }
        for child in root.subviews {
            if let found = view(identified: identifier, in: child) { return found }
        }
        return nil
    }

    private func descendants<T: NSView>(of type: T.Type, in view: NSView) -> [T] {
        view.subviews.flatMap { ($0 as? T).map { [$0] } ?? [] } + view.subviews.flatMap { descendants(of: type, in: $0) }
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
    /// The column dragged narrow, where the density tightens every gutter.
    static let narrowWidth: CGFloat = 200
    /// Layout rounds to the backing grid; a column is a column to within this.
    static let tolerance: CGFloat = 0.75
}
