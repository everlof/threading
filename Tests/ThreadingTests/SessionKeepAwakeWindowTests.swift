import AppKit
import XCTest
@testable import Threading

/// Keeping a pinned session awake through the shipping window rather than through closures: the
/// coordinator's start crosses `SessionCoordinator.performKeepAwakeStart`, the container's
/// background launch, a real PTY and the runtime's exit edge, with a fixture process standing in
/// for the agent. The clock is the test's, so the restart delay costs nothing.
@MainActor
final class SessionKeepAwakeWindowTests: HostedStoreTestCase {

    func testAPinnedTerminalWhoseAgentExitsOnItsOwnIsStartedAgain() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keep-awake-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = ProjectStore.shared
        let project = try XCTUnwrap(store.addProject(folderURL: directory))
        let session = try XCTUnwrap(store.addSession(
            to: project.id, kind: .claude, usesNativeUI: false, title: "RELAY"
        ))
        XCTAssertTrue(store.update(sessionID: session.id) { $0.backgroundHost = false }.succeeded)
        XCTAssertTrue(store.setPinned(true, for: session.id).succeeded)

        let triggers = TriggerStore(url: directory.appendingPathComponent("triggers.db"))
        addTeardownBlock { await triggers.close() }
        let shell = makeMainWindowController(initialFramePlan: .useDefaultFrame, triggerStore: triggers)
        let window = try XCTUnwrap(shell.window)
        defer {
            window.orderOut(nil)
            AgentRuntime.shared.discard(sessionID: session.id)
        }

        var starts = 0
        var started = expectation(description: "the pinned session is started")
        // Exit status 0 on purpose: a quick non-zero exit is recorded as a launch failure, which
        // keep-awake deliberately leaves alone. The runtime forgets a fixture when the exit
        // discards the surface, so it is installed again before each start.
        func installAgentFixture() {
            XCTAssertTrue(AgentRuntime.shared.installFixtureLaunchPlan(for: session.id) {
                stored, _, _ in
                starts += 1
                started.fulfill()
                return AgentLaunchPlan(
                    executable: "/bin/sh",
                    arguments: ["-c", "sleep 0.2"],
                    resumeState: stored.resumeState
                )
            })
        }

        var now = Date(timeIntervalSince1970: 1_000_000)
        let coordinator = SessionKeepAwakeCoordinator(dependencies: .init(
            keptSessionIDs: { [session.id] },
            isKept: { $0 == session.id },
            isAwake: { AgentRuntime.shared.hasAgentRunningOrStarting(sessionID: $0) },
            hold: { _ in nil },
            start: { shell.sessionCoordinator.performKeepAwakeStart($0) },
            now: { now },
            journal: { _, _ in }
        ))
        defer { coordinator.stop() }

        installAgentFixture()
        coordinator.start()
        let ended = expectation(forNotification: TerminalSessionDidEnd.name, object: nil)
        now = now.addingTimeInterval(StartupSessionRelaunch.staggerInterval)
        coordinator.performDueStart()
        wait(for: [started, ended], timeout: 10)
        XCTAssertFalse(
            AgentRuntime.shared.hasTerminal(sessionID: session.id),
            "the exit discards the terminal, so nothing stands in the restart's way"
        )

        let restartDelay = SessionKeepAwakePolicy.restartDelays[0]
        XCTAssertEqual(coordinator.nextStartAt, now.addingTimeInterval(restartDelay))
        started = expectation(description: "the pinned session is started again")
        installAgentFixture()
        now = now.addingTimeInterval(restartDelay)
        coordinator.performDueStart()
        wait(for: [started], timeout: 10)
        XCTAssertEqual(starts, 2)
    }

    /// A login move discards the agent on purpose, so no exit is announced and the drop edge
    /// cannot see it. The coordinator's replacement announcement is what puts a pinned session
    /// that is not on screen back, through the same background launch a drop uses.
    func testAPinnedTerminalReplacedOffScreenIsStartedAgain() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keep-awake-replaced-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = ProjectStore.shared
        let project = try XCTUnwrap(store.addProject(folderURL: directory))
        let session = try XCTUnwrap(store.addSession(
            to: project.id, kind: .claude, usesNativeUI: false, title: "RELAY"
        ))
        XCTAssertTrue(store.update(sessionID: session.id) { $0.backgroundHost = false }.succeeded)
        XCTAssertTrue(store.setPinned(true, for: session.id).succeeded)

        let triggers = TriggerStore(url: directory.appendingPathComponent("triggers.db"))
        addTeardownBlock { await triggers.close() }
        let shell = makeMainWindowController(initialFramePlan: .useDefaultFrame, triggerStore: triggers)
        let window = try XCTUnwrap(shell.window)
        defer {
            window.orderOut(nil)
            AgentRuntime.shared.discard(sessionID: session.id)
        }

        var starts = 0
        var started = expectation(description: "the pinned session is started")
        func installAgentFixture() {
            XCTAssertTrue(AgentRuntime.shared.installFixtureLaunchPlan(for: session.id) {
                stored, _, _ in
                starts += 1
                started.fulfill()
                return AgentLaunchPlan(
                    executable: "/bin/sh",
                    arguments: ["-c", "sleep 30"],
                    resumeState: stored.resumeState
                )
            })
        }

        var now = Date(timeIntervalSince1970: 1_000_000)
        let coordinator = SessionKeepAwakeCoordinator(dependencies: .init(
            keptSessionIDs: { [session.id] },
            isKept: { $0 == session.id },
            isAwake: { AgentRuntime.shared.hasAgentRunningOrStarting(sessionID: $0) },
            hold: { _ in nil },
            start: { shell.sessionCoordinator.performKeepAwakeStart($0) },
            now: { now },
            journal: { _, _ in }
        ))
        defer { coordinator.stop() }

        installAgentFixture()
        coordinator.start()
        now = now.addingTimeInterval(StartupSessionRelaunch.staggerInterval)
        coordinator.performDueStart()
        wait(for: [started], timeout: 10)
        XCTAssertNotEqual(shell.containerViewController.currentSessionID, session.id)

        // What `SessionMigration.move` does to the old login's process before copying.
        AgentRuntime.shared.discard(sessionID: session.id)
        XCTAssertNil(coordinator.nextStartAt, "a purposeful stop is not a drop")

        started = expectation(description: "the replaced session is started again")
        installAgentFixture()
        shell.sessionCoordinator.restoreReplacedAgent(session.id)
        XCTAssertEqual(
            coordinator.nextStartAt,
            now.addingTimeInterval(StartupSessionRelaunch.staggerInterval)
        )
        now = now.addingTimeInterval(StartupSessionRelaunch.staggerInterval)
        coordinator.performDueStart()
        wait(for: [started], timeout: 10)
        XCTAssertEqual(starts, 2)
    }

    /// A rendered conversation is kept after its agent exits, and a just-launched one is not
    /// running yet either. Only the first may be replaced by a wake.
    func testAConversationKeptAfterItsAgentExitedIsToldApartFromOneStarting() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keep-awake-native-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = ProjectStore.shared
        let project = try XCTUnwrap(store.addProject(folderURL: directory))
        let session = try XCTUnwrap(store.addSession(
            to: project.id, kind: .claude, usesNativeUI: true, title: "RELAY"
        ))
        let controller = try XCTUnwrap(ConversationViewController(
            agentSession: session,
            project: project,
            currentSessionProjection: .projectStore(.shared)
        ))
        controller.view.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        XCTAssertTrue(AgentRuntime.shared.registerConversationRuntimeSurface(controller, for: session.id))
        defer { AgentRuntime.shared.discard(sessionID: session.id) }

        XCTAssertTrue(
            AgentRuntime.shared.hasAgentRunningOrStarting(sessionID: session.id),
            "allocated and never ended is a launch on its way up"
        )
        XCTAssertFalse(AgentRuntime.shared.hasEndedConversation(sessionID: session.id))

        controller.handleExit(0)
        XCTAssertTrue(AgentRuntime.shared.hasEndedConversation(sessionID: session.id))
        XCTAssertFalse(AgentRuntime.shared.hasAgentRunningOrStarting(sessionID: session.id))

        AgentRuntime.shared.discard(sessionID: session.id)
        XCTAssertFalse(
            AgentRuntime.shared.hasEndedConversation(sessionID: session.id),
            "a discard forgets it, so the next surface for this session starts unmarked"
        )
    }
}
