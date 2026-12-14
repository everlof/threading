import AppKit
import os
import XCTest
@testable import Threading

@MainActor
final class AgentCLISettingsTests: HostedStoreTestCase {
    func testRendersManagedUpdateRecoveryInTheShippingFailurePane() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agent-recovery-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "AgentRecovery.\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = ManagedAgentRuntimeStore(root: root.appendingPathComponent("tools"), preferences: preferences)
        let previous = AgentLocalLaunch.store
        AgentLocalLaunch.configure(store)
        let triggers = TriggerStore(url: root.appendingPathComponent("triggers.db"))
        addTeardownBlock {
            await triggers.close()
            try? FileManager.default.removeItem(at: root)
        }
        defer { AgentLocalLaunch.configure(previous); preferences.removePersistentDomain(forName: suite) }
        try store.activate(.init(version: "99.0.0", directory: UUID().uuidString,
                                 executable: "codex", archiveIntegrity: "fixture"), for: .codex)
        let project = try XCTUnwrap(ProjectStore.shared.addProject(folderURL: root))
        let session = try XCTUnwrap(ProjectStore.shared.addSession(to: project.id, kind: .codex, title: "Update recovery"))
        let failure = SessionLaunchFailure(origin: .processExit, exitCode: 1, ranFor: 1,
            summary: "Codex stopped right after starting.", detail: ["The updated client could not start."],
            context: SessionLaunchContext(runtime: .codex, client: .managed, clientVersion: "99.0.0",
                surface: .terminal, start: .resume, permissionMode: nil, permissionModeSource: nil,
                permissionModeWithheld: false, model: nil, reasoningEffort: nil, fastMode: nil,
                usesAlternateAccount: false, place: .projectFolder, workspaceState: nil, launcherLog: nil))
        _ = ProjectStore.shared.update(sessionID: session.id) { $0.lastLaunchFailure = failure }
        let shell = makeMainWindowController(initialFramePlan: .useDefaultFrame, triggerStore: triggers)
        let window = try XCTUnwrap(shell.window)
        window.setContentSize(NSSize(width: 1100, height: 760))
        let container = shell.containerViewController
        container.show(sessionID: session.id)
        let surface = try XCTUnwrap(descendants(container.view, LaunchFailureView.self).first)
        XCTAssertFalse(surface.isHidden)
        XCTAssertEqual(descendants(surface, ThemedButton.self).map(\.title),
                       ["Try Again", "Copy Details", "Restore & Report…"])
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        for button in descendants(surface, ThemedButton.self) {
            let frame = button.convert(button.bounds, to: surface)
            XCTAssertGreaterThanOrEqual(frame.minX, 0)
            XCTAssertLessThanOrEqual(frame.maxX, surface.bounds.width)
        }
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"] ?? NSTemporaryDirectory())
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
            to: directory.appendingPathComponent("agent-tools-launch-failure.png"))
        store.selectExternal("/fixture/external", for: .codex)
        XCTAssertFalse(container.launchFailureActions(failure, sessionID: session.id, kind: .codex)
            .contains { $0.title == "Restore & Report…" })
    }

    func testInstallerResolvesThenWaitsForClickAndInstallsThatExactRelease() async throws {
        let bundled = ManagedAgentCatalog.release(for: .codex)
        let offered = ManagedAgentRelease(kind: .codex, version: "99.0.0", executable: bundled.executable,
                                         archiveURL: bundled.archiveURL, integrity: bundled.integrity)
        let installed = expectation(description: "offered release installed")
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let sheet = AgentCLIInstallViewController(kind: .codex, resolveRelease: { _ in
            return offered
        }, install: { release in
            XCTAssertEqual(release, offered)
            calls.withLock { $0 += 1 }
            installed.fulfill()
            return "/fixture/codex"
        })
        _ = sheet.view
        XCTAssertEqual(sheet.phase, .checking)
        sheet.startForTesting()
        XCTAssertEqual(calls.withLock { $0 }, 0)
        try await waitForLookup(sheet)
        XCTAssertEqual(sheet.phase, .ready)
        XCTAssertEqual(sheet.release, offered)
        XCTAssertTrue(descendants(sheet.view, NSTextField.self).contains { $0.stringValue.contains("99.0.0") })
        XCTAssertEqual(calls.withLock { $0 }, 0, "metadata discovery must not install")
        sheet.startForTesting()
        await fulfillment(of: [installed], timeout: 2)
        XCTAssertEqual(calls.withLock { $0 }, 1)
    }

    func testFailedReleaseLookupRetriesDiscoveryWithoutInstallingTheBundledVersion() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let sheet = AgentCLIInstallViewController(kind: .claude, resolveRelease: { _ in
            calls.withLock { $0 += 1 }
            throw AgentCLIUpdateFailure.Reason.transport
        }, install: { _ in XCTFail("Failed discovery must not install a fallback"); return "" })
        _ = sheet.view
        let failed = AgentCLIInstallViewController.Phase.releaseFailed(
            message: AgentCLIUpdateFailure.Reason.transport.terminalDescription
        )
        try await waitForLookup(sheet)
        XCTAssertEqual(sheet.phase, failed)
        sheet.startForTesting()
        try await waitForLookup(sheet)
        XCTAssertEqual(sheet.phase, failed)
        XCTAssertEqual(calls.withLock { $0 }, 2)
    }

    // The resolver returns before the main actor applies its result and enables the button.
    private func waitForLookup(_ sheet: AgentCLIInstallViewController) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while sheet.phase == .checking, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testManagedSettingsDoesNotOfferANewerInstallationAsADowngrade() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("managed-newer-\(UUID())")
        let suite = "ManagedAgentNewer.\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            preferences.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let store = ManagedAgentRuntimeStore(root: root, preferences: preferences)
        try store.activate(ManagedAgentInstallation(version: "99.0.0", directory: UUID().uuidString,
                                                    executable: "claude", archiveIntegrity: "fixture"), for: .claude)
        let controller = AgentCLISettingsViewController(runtimes: store)
        _ = controller.view
        XCTAssertEqual(control("claude.install", in: controller.view)?.title, "Reinstall…")
        XCTAssertFalse(descendants(controller.view, ThemedStatusBadge.self).contains { $0.text == "Up to date" })
        controller.show(AgentCLIUpdateReport(
            installed: [.init(id: "claude", displayName: "Claude Code", version: "99.0.0")],
            updates: [], failures: [.init(toolID: "claude", stage: .releaseSource, reason: .transport)],
            checkedSourceCount: 0, missingCount: 5))
        XCTAssertTrue(descendants(controller.view, ThemedStatusBadge.self).contains { $0.text == "Couldn’t check" })
        XCTAssertEqual(control("claude.install", in: controller.view)?.title, "Reinstall…")
    }

    func testDocumentedMinimumsRespectBoundariesAndDoNotTreatAliasesAsRequirements() {
        XCTAssertEqual(AgentCLIModelRequirement.unmet(by: "2.1.256").map(\.model),
                       ["Fable 5.1", "Opus 5.5", "Sonnet 5.5"])
        XCTAssertEqual(AgentCLIModelRequirement.unmet(by: "2.1.280-beta.1").map(\.model),
                       ["Opus 5.5", "Sonnet 5.5"])
        XCTAssertEqual(AgentCLIModelRequirement.unmet(by: "2.1.280").map(\.model), ["Sonnet 5.5"])
        XCTAssertTrue(AgentCLIModelRequirement.unmet(by: "2.1.284").isEmpty)
        XCTAssertTrue(AgentCLIModelRequirement.unmet(by: "unknown").isEmpty)
        XCTAssertFalse(AgentCLIModelRequirement.claude.contains { $0.model == "Opus 4.7" },
                       "A release announcement is not evidence of a hard minimum")
        XCTAssertEqual(AgentCLIModelRequirement.enabledBy(update(to: "2.1.280")).map(\.model),
                       ["Fable 5.1", "Opus 5.5"])
    }

    func testModelUpdateReceiptExplainsWhatTheUpdateEnables() {
        let request = AgentCLIUpdateToast.request(for: [update()]) { _ in }
        XCTAssertEqual(request.detail, L10n.format(
            "This Claude Code update supports %@. Restart running agents after updating.",
            "Fable 5.1, Opus 5.5, Sonnet 5.5"
        ))
    }

    func testManualCheckIsIdleUntilPressedAndFailuresAreDistinctFromMissingTools() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let checked = expectation(description: "explicit check")
        let report = mixedReport()
        let controller = AgentCLISettingsViewController(check: {
            calls.withLock { $0 += 1 }
            checked.fulfill()
            return report
        })
        _ = controller.view
        XCTAssertEqual(calls.withLock { $0 }, 0)
        let button = try XCTUnwrap(control("check", in: controller.view))
        XCTAssertTrue(button.performPrimaryAction())
        XCTAssertFalse(try XCTUnwrap(control("check", in: controller.view)).isEnabled)
        await fulfillment(of: [checked], timeout: 2)
        XCTAssertEqual(calls.withLock { $0 }, 1)

        // Each agent's state is its badge; a failed check is told apart from a missing tool.
        let badges = descendants(controller.view, ThemedStatusBadge.self).map(\.text)
        XCTAssertEqual(badges.filter { $0 == "Update available" }.count, 1)
        XCTAssertEqual(badges.filter { $0 == "Couldn’t check" }.count, 1)
        XCTAssertEqual(badges.filter { $0 == "Up to date" }.count, 1)
        // Grok, Cursor and Antigravity are absent from the fixture report.
        XCTAssertEqual(badges.filter { $0 == "Not found" }.count, 3)
        XCTAssertFalse(
            descendants(controller.view, NSTextField.self).contains { $0.stringValue.contains("·") },
            "a row joins two facts with a dot again"
        )
        XCTAssertNil(control("codex.update", in: controller.view))
        XCTAssertNotNil(control("claude.update", in: controller.view))

        // The versions are the row's facts, one press away.
        let claude = try XCTUnwrap(descendants(controller.view, ThemedDisclosureRow.self).first {
            $0.accessibilityIdentifier() == "settings.general.agent-tools.claude"
        })
        XCTAssertTrue(claude.accessibilityPerformPress())
        let facts = descendants(controller.view, NSTextField.self).map(\.stringValue)
        XCTAssertTrue(facts.contains("2.1.220"), "the installed version is not a fact of the row")
        XCTAssertTrue(facts.contains("2.1.284"), "the latest version is not a fact of the row")
    }

    func testInstallationGuideAndUpdateActionsUseTheSelectedToolAndReportLaunchFailure() async throws {
        var opened: URL?
        let ran = expectation(description: "visible updater requested")
        let expected = update()
        let report = mixedReport()
        let controller = AgentCLISettingsViewController(check: { report }, prepare: { updates, _ in
            XCTAssertEqual(updates, [expected])
            return AgentCLIUpdateExecutionPlan(items: [.failed(update: expected, reason: .executableNotFound)])
        }, openURL: { opened = $0 })
        var runs = 0
        controller.runUpdates = { plan in
            XCTAssertEqual(plan.updates, [expected])
            runs += 1
            ran.fulfill()
            return false
        }
        controller.show(mixedReport())
        _ = controller.view
        XCTAssertEqual(runs, 0)
        XCTAssertNil(opened)
        XCTAssertTrue(try XCTUnwrap(control("cursor.guide", in: controller.view)).performPrimaryAction())
        XCTAssertEqual(opened, AgentKind.cursor.cliInstallationGuide)
        XCTAssertTrue(try XCTUnwrap(control("claude.update", in: controller.view)).performPrimaryAction())
        await fulfillment(of: [ran], timeout: 2)
        XCTAssertEqual(runs, 1)
        XCTAssertTrue(descendants(controller.view, NSTextField.self).contains {
            $0.stringValue == "Threading couldn’t open the update terminal. Use the Installation Guide to update."
        })
    }

    func testEveryClientHasAPinnedPublisherArtifactAndInstallationGuide() {
        for kind in AgentKind.allCases {
            let release = ManagedAgentCatalog.release(for: kind)
            XCTAssertEqual(release.kind, kind)
            XCTAssertEqual(release.archiveURL.scheme, "https")
            XCTAssertFalse(release.integrity.isEmpty)
        }
        XCTAssertEqual(Set(AgentKind.allCases.map(\.cliInstallationGuide)).count, AgentKind.allCases.count)
        XCTAssertTrue(AgentKind.allCases.allSatisfy { $0.cliInstallationGuide.scheme == "https" })
    }

    func testRendersAgentToolsInTheProductSettingsShell() throws {
        let runtimeRoot = FileManager.default.temporaryDirectory.appendingPathComponent("managed-render-\(UUID())")
        let suite = "ManagedAgentRender.\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        let runtimes = ManagedAgentRuntimeStore(root: runtimeRoot, preferences: preferences)
        let olderVersions: [AgentKind: String] = [.claude: "2.1.220"]
        for kind in [AgentKind.claude, .codex, .cursor] {
            let release = ManagedAgentCatalog.release(for: kind)
            try runtimes.activate(ManagedAgentInstallation(version: olderVersions[kind] ?? release.version,
                directory: UUID().uuidString, executable: release.executable, archiveIntegrity: release.integrity), for: kind)
        }
        runtimes.selectExternal("/Users/example/tools/opencode", for: .openCode)
        let previousStore = AgentLocalLaunch.store
        AgentLocalLaunch.configure(runtimes)
        defer {
            AgentLocalLaunch.configure(previousStore)
            preferences.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: runtimeRoot)
        }
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"]
                            ?? NSTemporaryDirectory(), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let previous = AppThemePalette.current
        let previousMotion = Design.Motion.reduceMotionOverrideForTesting
        Design.Motion.reduceMotionOverrideForTesting = true
        defer {
            AppThemePalette.set(previous)
            Design.Motion.reduceMotionOverrideForTesting = previousMotion
        }
        let fixtures: [(String, AppTheme, NSAppearance.Name)] = [
            ("system", .system, .aqua),
            ("cyberpunk", AppThemeStyles.cyberpunk, .darkAqua),
            ("neo-brutalism", AppThemeStyles.neoBrutalism, .aqua)
        ]
        for (name, theme, appearance) in fixtures {
            AppThemePalette.set(theme)
            let shell = makeMainWindowController()
            let window = try XCTUnwrap(shell.window)
            window.setContentSize(NSSize(width: 1320, height: 1000))
            shell.showSettingsPage(id: SettingsPages.generalID)
            let root = try XCTUnwrap(window.contentViewController)
            let general = try XCTUnwrap(controllers(root).compactMap {
                $0 as? GeneralPreferencesViewController
            }.first)
            XCTAssertNotNil(general.agentTools.runUpdates, "Shipping settings lost the visible-terminal route")
            general.agentTools.show(mixedReport())
            shell.presentAgentCLIUpdates([update(to: ManagedAgentCatalog.release(for: .claude).version)], didStart: {})
            let content = try XCTUnwrap(window.contentView)
            content.appearance = NSAppearance(named: appearance)
            AppThemeRefresh.repaint(content)
            content.layoutSubtreeIfNeeded()
            SettingsRowReveal.reveal(title: L10n.string("Update supported agents automatically"), in: general.view)
            content.layoutSubtreeIfNeeded()
            let automaticBitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: automaticBitmap)
            try XCTUnwrap(automaticBitmap.representation(using: .png, properties: [:])).write(
                to: directory.appendingPathComponent("agent-tools-automatic-updates-\(name).png"))
            SettingsRowReveal.reveal(title: L10n.string("Model support"), in: general.view)
            content.layoutSubtreeIfNeeded()
            let controls = descendants(general.agentTools.view, ThemedButton.self)
            XCTAssertEqual(controls.filter { $0.accessibilityIdentifier().hasSuffix(".options") }.count,
                           AgentKind.allCases.count)
            for button in controls {
                let frame = button.convert(button.bounds, to: general.agentTools.view)
                XCTAssertGreaterThan(frame.minX, -1)
                XCTAssertLessThanOrEqual(frame.maxX, general.agentTools.view.bounds.maxX + 1)
            }
            let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: directory.appendingPathComponent("agent-tools-\(name).png"))
        }
    }

    func testRendersManagedInstallSheetInProductHost() throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"]
                            ?? NSTemporaryDirectory(), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let previousTheme = AppThemePalette.current
        defer { AppThemePalette.set(previousTheme) }
        let runtimes = ManagedAgentRuntimeStore(
            root: URL(fileURLWithPath: "/Users/example/Library/Application Support/Threading/AgentTools"),
            preferences: PreferenceStore.shared
        )
        let fixtures: [(String, AppTheme, NSAppearance.Name, AgentCLIInstallViewController.Phase)] = [
            ("checking", .system, .aqua, .checking),
            ("release-failed", .system, .darkAqua, .releaseFailed(message: "The release source could not be reached.")),
            ("ready", .system, .aqua, .ready),
            ("restore", .system, .aqua, .ready),
            ("running", AppThemeStyles.cyberpunk, .darkAqua, .running),
            ("failed", .system, .darkAqua, .failed(message: "The download did not match the approved checksum.")),
            ("installed", AppThemeStyles.neoBrutalism, .aqua, .installed(path: "/verified/claude"))
        ]
        for (name, theme, appearance, phase) in fixtures {
            AppThemePalette.set(theme)
            let shell = makeMainWindowController()
            let parent = try XCTUnwrap(shell.window)
            let presenter = try XCTUnwrap(parent.contentViewController)
            let sheet = AgentCLIInstallViewController(kind: .claude, runtimes: runtimes, isRecovery: name == "restore",
                                                     install: { _ in XCTFail("render must not install"); return "" })
            presenter.presentAsSheet(sheet)
            defer { presenter.dismiss(sheet) }
            sheet.setPhaseForTesting(phase)
            let panel = try XCTUnwrap(sheet.view.window)
            XCTAssertEqual(panel.sheetParent, parent)
            panel.appearance = NSAppearance(named: appearance)
            let content = try XCTUnwrap(panel.contentView)
            AppThemeRefresh.repaint(content)
            content.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(sheet.view.bounds.height, 150)
            XCTAssertEqual(ThemeBoundaryAudit.violations(in: sheet.view), [])
            let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(
                to: directory.appendingPathComponent("agent-tools-install-\(name).png"))
        }
    }

    private func update(to target: String = "2.1.284") -> AgentCLIUpdate {
        let definition = AgentKind.claude.cliUpdateDefinition
        return AgentCLIUpdate(id: definition.id, displayName: definition.displayName,
                              executable: definition.executable, versionArguments: definition.versionArguments,
                              comparison: definition.comparison, installedVersion: "2.1.220",
                              latestVersion: target, updateArguments: definition.updateArguments)
    }

    private func mixedReport() -> AgentCLIUpdateReport {
        AgentCLIUpdateReport(installed: [
            .init(id: "claude", displayName: "Claude Code", version: "2.1.220", executablePath: "/fixture/bin/claude"),
            .init(id: "codex", displayName: "Codex", version: "0.148.0"),
            .init(id: AgentKind.openCode.rawValue, displayName: "OpenCode", version: "1.2.0")
        ], updates: [update()], failures: [
            .init(toolID: "codex", stage: .releaseSource, reason: .transport)
        ], checkedSourceCount: 2, missingCount: 3)
    }

    private func control(_ suffix: String, in view: NSView) -> ThemedButton? {
        descendants(view, ThemedButton.self).first {
            $0.accessibilityIdentifier() == "settings.general.agent-tools.\(suffix)"
        }
    }

    private func descendants<T: NSView>(_ view: NSView, _ type: T.Type) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { descendants($0, type) }
    }

    private func controllers(_ root: NSViewController) -> [NSViewController] {
        [root] + root.children.flatMap(controllers)
    }
}
