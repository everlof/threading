import AppKit
import XCTest
@testable import Threading

/// The Keep Running guide as the app wires it: its two entrances, its fixes against a store and
/// settings of its own, the presenter following a fix live, and the popover's content rendered.
///
/// Everything here writes to a scratch store and a scratch defaults suite. `keepsPinnedSessionsAwake`
/// and `ptyHostEnabled` are behavioural settings on `.standard`, which inside a hosted test is the
/// developer's own app: a fix pressed against `AppSettings.shared` here would start every pinned
/// chat the next time they open Threading.
@MainActor
final class KeepRunningGuideTests: XCTestCase {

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

    private struct Fixture {
        let store: ProjectStore
        let settings: AppSettings
        let projectID: ProjectID
        let sessionID: SessionID
    }

    private var testDirectory: URL!

    /// The async hooks, on the main actor that owns the store and the palette, as
    /// `HostedStoreTestCase` overrides them.
    @MainActor
    override func setUp() async throws {
        try await super.setUp()
        testDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeepRunningGuideTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: testDirectory, withIntermediateDirectories: true)
    }

    @MainActor
    override func tearDown() async throws {
        PreferenceStore.shared.removeObject(forKey: LimitRecoverySettings.storageKey)
        AppThemePalette.set(.system)
        try? FileManager.default.removeItem(at: testDirectory)
        try await super.tearDown()
    }

    /// The logins discovery would hand the guide, stated rather than discovered.
    private let accounts = [
        AgentAccount(provider: .claude, handle: .standard, configPath: "/nonexistent/default",
                     displayName: "Sonda01", presentationNameIsResolved: true),
        AgentAccount(provider: .claude, handle: .named("sonda02"), configPath: "/nonexistent/sonda02",
                     displayName: "Sonda02", presentationNameIsResolved: true),
        AgentAccount(provider: .claude, handle: .named("sonda03"), configPath: "/nonexistent/sonda03",
                     displayName: "Sonda03", presentationNameIsResolved: true)
    ]

    private func makeFixture(kind: AgentKind = .claude) throws -> Fixture {
        let store = ProjectStore(stateManager: StateManager(
            appSupportDirectory: testDirectory.appendingPathComponent("state", isDirectory: true)
        ))
        let folder = testDirectory.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try XCTUnwrap(store.addProject(folderURL: folder))
        let session = try XCTUnwrap(store.addSession(to: project.id, kind: kind))

        let suite = "KeepRunningGuideTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return Fixture(
            store: store,
            settings: AppSettings(defaults: defaults),
            projectID: project.id,
            sessionID: session.id
        )
    }

    private func inputs(_ fixture: Fixture) -> KeepRunningReadiness.Inputs? {
        KeepRunningReadiness.Inputs.live(
            sessionID: fixture.sessionID,
            store: fixture.store,
            settings: fixture.settings,
            canSwitchSurface: SessionSurfaceTogglePresentation.canSwitchSurface,
            logins: { [accounts] kind in accounts.filter { $0.provider == kind } }
        )
    }

    private func fixes(
        _ fixture: Fixture,
        useTerminal: @escaping (SessionID) -> Void = { _ in },
        chooseDefaultAccounts: @escaping (ProjectID) -> Void = { _ in },
        openAccounts: @escaping () -> Void = {}
    ) -> KeepRunningFixes {
        KeepRunningFixes(
            store: fixture.store,
            settings: fixture.settings,
            useTerminal: useTerminal,
            chooseDefaultAccounts: chooseDefaultAccounts,
            openAccounts: openAccounts,
            saveFailed: { XCTFail("a fix's write was refused") }
        )
    }

    private func presenter(_ fixture: Fixture) -> KeepRunningGuidePresenter {
        let fixes = self.fixes(fixture)
        return KeepRunningGuidePresenter(
            sessionID: fixture.sessionID,
            inputs: { [weak self] in self?.inputs(fixture) },
            perform: { fixes.perform($0, for: fixture.sessionID) }
        )
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { descendants(of: $0) }
    }

    // MARK: - Entrances

    /// Beside Pin, because a pin is the switch the guide starts from; offered for every agent
    /// chat, since the guide is also what explains why one cannot move logins.
    func testTheRowMenuOffersKeepRunningBesidePin() throws {
        let sidebar = ProjectSidebarViewController()
        for kind in [AgentKind.claude, .codex] {
            let entries = sidebar.sessionActionEntries(for: AgentSession(kind: kind, title: "Chat"))
            XCTAssertEqual(
                Array(entries.compactMap { $0.item?.title }.prefix(3)),
                [L10n.string("Pin"), SessionActionMenuDefaults.keepRunningTitle, L10n.string("Snooze")],
                "\(kind)"
            )
            let item = try XCTUnwrap(
                entries.compactMap(\.item).first { $0.title == SessionActionMenuDefaults.keepRunningTitle }
            )
            XCTAssertNotNil(item.onChoose, "the item opens nothing")
            XCTAssertNil(item.submenu)
            XCTAssertEqual(
                item.shortcut,
                ShortcutOverrideStore.shared.shortcut(forID: AppCommands.ID.keepRunning),
                "the row menu must show the command's live binding"
            )
        }
    }

    /// A reservation has no agent and no conversation yet; its menu is Start now, Edit and Cancel.
    func testAScheduledChatIsNotOfferedTheGuide() throws {
        let scheduled = ScheduledMessageStore(
            directory: testDirectory.appendingPathComponent("scheduled", isDirectory: true)
        )
        let reserved = SessionID()
        _ = try scheduled.add(ScheduledMessage(
            dueAt: Date().addingTimeInterval(3_600),
            target: .newSession(ScheduledSessionPlan(
                reservedSessionID: reserved,
                projectID: ProjectID(),
                kind: .claude,
                accountHandle: .standard,
                model: nil,
                reasoningEffort: nil,
                fastMode: nil,
                branch: nil,
                usesNativeUI: false,
                permissionMode: nil
            )),
            text: "Start on the importer"
        )).get()

        let sidebar = ProjectSidebarViewController(scheduledMessageStore: scheduled)
        let titles = sidebar.sessionActionEntries(
            for: AgentSession(kind: .claude, title: "Later", id: reserved)
        ).compactMap { $0.item?.title }
        XCTAssertFalse(titles.isEmpty)
        XCTAssertFalse(titles.contains(SessionActionMenuDefaults.keepRunningTitle))
    }

    func testTheCommandIsRegisteredForSessions() throws {
        let command = try XCTUnwrap(AppCommands.command(id: AppCommands.ID.keepRunning))
        XCTAssertEqual(command.id, "session.keepRunning")
        XCTAssertEqual(command.title, SessionActionMenuDefaults.keepRunningTitle)
        XCTAssertEqual(command.group, .session)
        XCTAssertEqual(command.scope, .session)
        XCTAssertEqual(command.risk, .ordinary, "it opens a guide; every change in it is its own press")
        XCTAssertTrue(command.isEditable)
        XCTAssertNil(command.defaultShortcut)
        XCTAssertNotNil(CommandRegistry.shared.command(id: AppCommands.ID.keepRunning))

        let descriptor = command.hostDescriptor(shortcut: nil, availability: .available)
        XCTAssertEqual(
            HostCommandSearch.results(in: [descriptor], matching: "keep running").map(\.id),
            [AppCommands.ID.keepRunning]
        )
    }

    // MARK: - Fixes

    func testPinningFromTheGuideWritesThePin() throws {
        let fixture = try makeFixture()
        XCTAssertTrue(fixes(fixture).perform(.pin, for: fixture.sessionID))
        XCTAssertEqual(fixture.store.session(withID: fixture.sessionID)?.isPinned, true)
        XCTAssertTrue(SessionKeepAwakePolicy.keepsAwake(
            try XCTUnwrap(fixture.store.session(withID: fixture.sessionID)),
            isEnabled: true
        ))
    }

    func testTurningOnWritesTheSettingsTheStepsName() throws {
        let fixture = try makeFixture()
        XCTAssertFalse(fixture.settings.keepsPinnedSessionsAwake)
        XCTAssertFalse(fixture.settings.ptyHostEnabled)

        fixes(fixture).perform(.turnOnKeepPinnedSessionsRunning, for: fixture.sessionID)
        XCTAssertTrue(fixture.settings.keepsPinnedSessionsAwake)

        fixes(fixture).perform(.turnOnBackgroundHost, for: fixture.sessionID)
        XCTAssertTrue(fixture.settings.ptyHostEnabled)
    }

    /// The chat menu's rule: nil where the wanted answer is what the chat would inherit, so it
    /// keeps following its project and Settings; written only where it differs.
    func testMovingToTheBestLoginStoresNothingWhenThatIsInherited() throws {
        let fixture = try makeFixture()
        PreferenceStore.shared.set(
            LimitRecoveryPolicy.resumeOnBestAccount.rawValue,
            forKey: LimitRecoverySettings.storageKey
        )
        let named = AccountID(provider: .claude, handle: .named("sonda02"))
        fixture.store.setLimitRecoveryPolicy(.resumeVia(named), forSessionID: fixture.sessionID)

        XCTAssertTrue(fixes(fixture).perform(.moveToBestLogin, for: fixture.sessionID))
        XCTAssertNil(fixture.store.session(withID: fixture.sessionID)?.limitRecoveryPolicy)
        XCTAssertEqual(
            LimitRecoveryResolution.answer(forSessionID: fixture.sessionID, in: fixture.store),
            .init(scope: .app, policy: .resumeOnBestAccount)
        )

        PreferenceStore.shared.set(
            LimitRecoveryPolicy.flagOnly.rawValue,
            forKey: LimitRecoverySettings.storageKey
        )
        XCTAssertTrue(fixes(fixture).perform(.moveToBestLogin, for: fixture.sessionID))
        XCTAssertEqual(
            fixture.store.session(withID: fixture.sessionID)?.limitRecoveryPolicy,
            .resumeOnBestAccount,
            "an answer that differs from the inherited one is the chat's own"
        )
    }

    func testTheFixesThatOpenSomethingGoThroughTheHostsRoutes() throws {
        let fixture = try makeFixture()
        var terminal: [SessionID] = []
        var editors: [ProjectID] = []
        var accountsPages = 0
        let fixes = self.fixes(
            fixture,
            useTerminal: { terminal.append($0) },
            chooseDefaultAccounts: { editors.append($0) },
            openAccounts: { accountsPages += 1 }
        )

        fixes.perform(.useTerminal, for: fixture.sessionID)
        fixes.perform(.chooseDefaultAccounts, for: fixture.sessionID)
        fixes.perform(.openAccounts, for: fixture.sessionID)

        XCTAssertEqual(terminal, [fixture.sessionID])
        XCTAssertEqual(editors, [fixture.projectID], "the chat's own project's editor")
        XCTAssertEqual(accountsPages, 1)
    }

    // MARK: - The Guide, Live

    func testTheGuideFollowsAFixAndAChangeMadeElsewhere() throws {
        let fixture = try makeFixture()
        let guide = presenter(fixture)
        guide.refresh()

        XCTAssertEqual(guide.readiness?.item(.pinned)?.state, .toDo)
        XCTAssertEqual(guide.checklist.status?.word, L10n.string("Not set up"))
        let pin = try XCTUnwrap(guide.checklist.actionButton(forStep: "pinned"))
        XCTAssertEqual(pin.title, L10n.string("Pin"))
        XCTAssertEqual(pin.accessibilityHelp(), L10n.string("Pinned"), "the press names its step")

        XCTAssertTrue(pin.performPrimaryAction())
        XCTAssertEqual(fixture.store.session(withID: fixture.sessionID)?.isPinned, true)
        XCTAssertEqual(guide.readiness?.item(.pinned)?.state, .done)
        XCTAssertNil(guide.checklist.actionButton(forStep: "pinned"), "a done step offers no press")

        // A change made anywhere else reaches the open guide.
        guide.startObserving()
        fixture.settings.keepsPinnedSessionsAwake = true
        XCTAssertEqual(guide.readiness?.item(.keepPinnedSessionsRunning)?.state, .done)

        PreferenceStore.shared.set(
            LimitRecoveryPolicy.resumeOnBestAccount.rawValue,
            forKey: LimitRecoverySettings.storageKey
        )
        NotificationCenter.default.post(AppSettingsDidChange())
        XCTAssertEqual(guide.readiness?.summary, .ready)
        XCTAssertEqual(guide.checklist.status?.word, L10n.string("Ready"))
        XCTAssertEqual(guide.checklist.status?.tone, .positive)
    }

    /// Each step is one element: its title, then its state word and its line, so VoiceOver never
    /// depends on the mark's colour or shape. The press beside it is a sibling, not a child.
    func testEachStepReadsAsOneElementWithItsState() throws {
        let fixture = try makeFixture()
        let guide = presenter(fixture)
        guide.refresh()

        let pinned = try XCTUnwrap(descendants(of: guide.checklist).first {
            $0.accessibilityIdentifier() == "setup-checklist.step.pinned"
        })
        XCTAssertTrue(pinned.isAccessibilityElement())
        XCTAssertEqual(pinned.accessibilityRole(), .staticText)
        XCTAssertEqual(pinned.accessibilityLabel(), L10n.string("Pinned"))
        XCTAssertEqual(
            pinned.accessibilityValue() as? String,
            L10n.format("%@. %@", L10n.string("To do"), L10n.string("Only pinned chats are kept running."))
        )
        let press = try XCTUnwrap(guide.checklist.actionButton(forStep: "pinned"))
        XCTAssertFalse(pinned.subviews.contains { $0 === press }, "the press must stay reachable")

        let badge = try XCTUnwrap(descendants(of: guide.checklist).compactMap { $0 as? ThemedStatusBadge }.first)
        XCTAssertEqual(badge.accessibilityValue() as? String, L10n.string("Not set up"))
    }

    /// An open guide is not rebuilt by a theme switch; the sweep re-resolves its type in place.
    func testAThemeSwitchReachesTheOpenGuideInPlace() throws {
        let fixture = try makeFixture()
        let guide = presenter(fixture)
        guide.refresh()
        let title = try XCTUnwrap(descendants(of: guide.checklist).compactMap { $0 as? NSTextField }
            .first { $0.stringValue == L10n.string("Pinned") })
        let systemFace = title.font?.fontName
        let views = descendants(of: guide.checklist).count

        AppThemePalette.set(AppThemeStyles.cyberpunk)
        AppThemeRefresh.repaint(guide.checklist)

        XCTAssertNotEqual(title.font?.fontName, systemFace, "the theme's typeface never reached a step")
        XCTAssertEqual(descendants(of: guide.checklist).count, views)
    }

    func testTheGuideForAChatThatIsGoneClosesItself() throws {
        var closed = 0
        let guide = KeepRunningGuidePresenter(
            sessionID: SessionID(),
            inputs: { nil },
            perform: { _ in XCTFail("nothing to fix") }
        )
        guide.onClose = { closed += 1 }
        XCTAssertFalse(guide.show())
        XCTAssertEqual(closed, 1)
        XCTAssertFalse(guide.isShown)
    }

    /// The logins the guide names are the ones recovery would try: one rule
    /// (`LimitRecoveryBoundary`) decides them for both.
    func testTheGuideNamesTheLoginsRecoveryWouldTry() throws {
        let fixture = try makeFixture()
        let sonda02 = AccountID(provider: .claude, handle: .named("sonda02"))
        let sonda03 = AccountID(provider: .claude, handle: .named("sonda03"))
        let codex = AccountID(provider: .codex, handle: .named("codex"))
        fixture.store.setDefaultAccounts(
            [codex, sonda03, AccountID(provider: .claude, handle: .standard), sonda02],
            forProjectID: fixture.projectID
        )
        let session = try XCTUnwrap(fixture.store.session(withID: fixture.sessionID))
        // `SessionMigration.destinations`'s rule over the stated logins: every enabled login of
        // the runtime but the chat's own.
        let destinations = accounts.filter { $0.isEnabled && $0.handle != session.accountHandle }
        let boundary = LimitRecoveryBoundary.live(
            for: session,
            destinations: destinations,
            in: fixture.store
        )

        let guide = KeepRunningReadiness.destinations(
            for: try XCTUnwrap(inputs(fixture)),
            policy: .resumeOnBestAccount
        )
        XCTAssertEqual(guide.logins.map(\.id), boundary.accountIDs)
        XCTAssertEqual(guide.logins.map(\.id), [sonda03, sonda02])
        XCTAssertEqual(boundary.source, .projectList)
        XCTAssertEqual(guide.source, .projectList(boundary.pick))
    }

    // MARK: - Rendered State

    /// The popover's content, not set up, ready and blocked, light and dark, and under a theme with
    /// its own popover surface and typeface. Each is drawn on the popover's own body fill.
    func testRendersTheGuideToImages() throws {
        try FileManager.default.createDirectory(at: Render.directory, withIntermediateDirectories: true)
        let claude = try makeFixture()
        // A Codex chat in the same project: its agent cannot move logins, so the guide is blocked.
        let codexSession = try XCTUnwrap(claude.store.addSession(to: claude.projectID, kind: .codex))
        let codex = Fixture(
            store: claude.store,
            settings: claude.settings,
            projectID: claude.projectID,
            sessionID: codexSession.id
        )
        let looks: [(String, AppTheme, NSAppearance.Name)] = [
            ("light", .system, .aqua),
            ("dark", .system, .darkAqua),
            ("cyberpunk", AppThemeStyles.cyberpunk, .darkAqua)
        ]

        for state in ["not-ready", "ready", "blocked"] {
            if state == "ready" {
                claude.store.setPinned(true, for: claude.sessionID)
                claude.settings.keepsPinnedSessionsAwake = true
                SessionLimitRecoveryChoice.choose(
                    .resumeOnBestAccount,
                    forSessionID: claude.sessionID,
                    in: claude.store
                )
            }
            let fixture = state == "blocked" ? codex : claude
            for (look, theme, appearanceName) in looks {
                AppThemePalette.set(theme)
                let guide = presenter(fixture)
                guide.refresh()
                XCTAssertEqual(guide.readiness?.isReady, state == "ready", state)
                XCTAssertEqual(guide.readiness?.summary == .blocked, state == "blocked", state)

                let (data, host) = try render(guide.checklist, appearanceName: appearanceName)
                try data.write(to: Render.directory.appendingPathComponent(
                    "keep-running-guide-\(state)-\(look).png"
                ))
                try assertTheLayoutHolds(in: host, readiness: try XCTUnwrap(guide.readiness), look: look)
                guide.checklist.removeFromSuperview()
            }
            AppThemePalette.set(.system)
        }
    }

    // MARK: - Rendering

    private func render(
        _ content: NSView,
        appearanceName: NSAppearance.Name
    ) throws -> (Data, NSView) {
        let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
        var data: Data?
        var hostView: NSView?
        appearance.performAsCurrentDrawingAppearance {
            content.appearance = appearance
            content.layoutSubtreeIfNeeded()
            let size = content.fittingSize
            let host = NSView(frame: NSRect(origin: .zero, size: size))
            host.appearance = appearance
            host.addSubview(content)
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: host.topAnchor),
                content.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                host.widthAnchor.constraint(equalToConstant: size.width),
                host.heightAnchor.constraint(equalToConstant: size.height)
            ])
            let window = NSWindow(
                contentRect: host.bounds,
                styleMask: .borderless,
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = appearance
            window.contentView = host
            AppThemeRefresh.repaint(host)
            host.layoutSubtreeIfNeeded()

            // The popover's own body, as its chrome fills it under this theme and appearance.
            let style = AppThemePalette.current.material(for: appearance).popoverStyle
            let fill = AppThemePalette.color(style.surfaceRole)
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds),
                  let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            fill.setFill()
            NSBezierPath(rect: NSRect(origin: .zero, size: host.bounds.size)).fill()
            host.displayIgnoringOpacity(host.bounds, in: context)
            NSGraphicsContext.restoreGraphicsState()
            data = withExtendedLifetime(window) { rep.representation(using: .png, properties: [:]) }
            hostView = host
        }
        return (try XCTUnwrap(data, "the guide did not render"), try XCTUnwrap(hostView))
    }

    /// What a render of this has to show: every press on one trailing edge inside the margin,
    /// no step title cut short, and the badge on the heading's line at the same edge.
    private func assertTheLayoutHolds(
        in host: NSView,
        readiness: KeepRunningReadiness,
        look: String
    ) throws {
        let margin = SetupChecklistDefaults.popoverInsets
        let buttons = descendants(of: host).compactMap { $0 as? ThemedButton }
            .filter { $0.accessibilityIdentifier().hasPrefix("setup-checklist.action.") }
        XCTAssertEqual(buttons.count, readiness.items.filter { $0.fix != nil }.count, look)
        let trailing = buttons.map { $0.convert($0.bounds, to: host).maxX }
        if let first = trailing.first {
            for edge in trailing {
                XCTAssertEqual(edge, first, accuracy: 1, "\(look): presses do not share an edge")
            }
            XCTAssertLessThanOrEqual(first, host.bounds.maxX - margin + 1, look)
        }

        let titles = Set(readiness.items.map(\.title))
        let titleFields = descendants(of: host).compactMap { $0 as? NSTextField }
            .filter { titles.contains($0.stringValue) }
        XCTAssertEqual(titleFields.count, readiness.items.count, look)
        for field in titleFields {
            XCTAssertGreaterThanOrEqual(
                field.frame.width + 0.5,
                field.intrinsicContentSize.width,
                "\(look): “\(field.stringValue)” is cut short"
            )
        }

        let badge = try XCTUnwrap(descendants(of: host).compactMap { $0 as? ThemedStatusBadge }.first)
        let badgeFrame = badge.convert(badge.bounds, to: host)
        XCTAssertEqual(badgeFrame.maxX, host.bounds.maxX - margin, accuracy: 1, look)
        XCTAssertGreaterThan(badgeFrame.width, 0, look)
    }
}
