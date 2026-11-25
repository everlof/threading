import XCTest
@testable import Threading

/// A rendered conversation tells the process observer when its agent is working, because its
/// stream is silent while a tool runs and gives the observer nothing to sample on.
///
/// The ownership rule is what these tests exist for. An outgoing process outlives the start of
/// its replacement after a checkout move, in the checkout the chat has just left, and reading its
/// tools there is the reversal that once moved one chat 88 times in under five minutes.
@MainActor
final class ConversationExecutionObservationTests: HostedStoreTestCase {

    func testOnlyTheSurfaceTheSessionOwnsDeclaresWork() throws {
        let observer = makeObserver()
        let runtime = AgentRuntime(
            currentSessionProjection: CurrentSessionProjection { _ in nil },
            processObserver: observer
        )
        let (session, project) = fixture()
        let owned = try XCTUnwrap(runtime.makeConversation(for: session, in: project))
        defer { runtime.discard(sessionID: session.id) }
        let outgoing = requireConversationViewController(agentSession: session, project: project)

        runtime.conversationExecutionDidChange(outgoing, sessionID: session.id, workingBeneath: 4242)
        XCTAssertNil(observer.workingRoots[session.id], "a surface the session no longer owns declared work")

        runtime.conversationExecutionDidChange(owned, sessionID: session.id, workingBeneath: 4242)
        XCTAssertEqual(observer.workingRoots[session.id], 4242)

        runtime.conversationExecutionDidChange(outgoing, sessionID: session.id, workingBeneath: nil)
        XCTAssertEqual(observer.workingRoots[session.id], 4242, "an outgoing surface ended its replacement's observation")

        runtime.conversationExecutionDidChange(owned, sessionID: session.id, workingBeneath: nil)
        XCTAssertNil(observer.workingRoots[session.id])
    }

    func testDiscardingTheRuntimeEndsItsObservation() throws {
        let observer = makeObserver()
        let runtime = AgentRuntime(
            currentSessionProjection: CurrentSessionProjection { _ in nil },
            processObserver: observer
        )
        let (session, project) = fixture()
        let owned = try XCTUnwrap(runtime.makeConversation(for: session, in: project))
        runtime.conversationExecutionDidChange(owned, sessionID: session.id, workingBeneath: 4242)

        runtime.discard(sessionID: session.id)

        XCTAssertNil(observer.workingRoots[session.id])
    }

    /// Work the agent backgrounded is still running somewhere after its turn ends; a build it
    /// left going in a sibling checkout is exactly the work worth locating.
    func testTheAgentExecutesWhileATurnRunsOrItsBackgroundedWorkDoes() {
        let (session, project) = fixture()
        let controller = requireConversationViewController(agentSession: session, project: project)
        _ = controller.view
        XCTAssertFalse(controller.isAgentExecuting)

        controller.apply(.status(.working(word: "Working")))
        XCTAssertTrue(controller.isAgentExecuting)

        controller.backgroundWorkInFlight = [BackgroundTask(id: "build", kind: .shell)]
        controller.apply(.status(.ready(model: nil, lastTurn: nil)))
        XCTAssertTrue(controller.isAgentExecuting)

        controller.backgroundWorkInFlight = []
        XCTAssertFalse(controller.isAgentExecuting)
    }

    func testReplayIsNeverExecution() {
        let (session, project) = fixture()
        let controller = requireConversationViewController(agentSession: session, project: project)
        _ = controller.view

        controller.isReplaying = true
        controller.apply(.status(.working(word: "Working")))

        XCTAssertFalse(controller.isAgentExecuting)
        controller.apply(.status(.ready(model: nil, lastTurn: nil)))
        controller.isReplaying = false
    }

    // MARK: - Fixture

    private func fixture() -> (AgentSession, Project) {
        let session = AgentSession(kind: .claude, title: "Execution observation")
        var project = Project(
            name: "Observation",
            folderURL: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        )
        project.sessions = [session]
        return (session, project)
    }

    /// Reads no real process table and delivers to no tracker: these tests are about who may
    /// declare work, not what a sample finds.
    private func makeObserver() -> SessionExecutionProcessObserver {
        SessionExecutionProcessObserver(
            tableReader: { [:] },
            workingDirectoryReader: { _ in nil },
            deliver: { _, _, _ in }
        )
    }
}
