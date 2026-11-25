import XCTest
@testable import Threading

// MARK: - Posture

/// The mode a subagent starts under is the one its parent is running in now. The order is held
/// here as a pure function, because the bug it replaced was an order: the launch record, which
/// is nil for a chat left to its CLI's default and never sees Shift+Tab, stood in for the posture.
@MainActor
final class DelegationPostureTests: XCTestCase {

    func testTheRunningRecordOutranksTheLaunchRecordWhichOutranksWhatTheLaunchInherited() {
        XCTAssertEqual(
            DelegationPosture.resolve(observed: .auto, record: .manual, appDefault: .plan, configured: .acceptEdits),
            .auto
        )
        XCTAssertEqual(
            DelegationPosture.resolve(observed: nil, record: .manual, appDefault: .plan, configured: .acceptEdits),
            .manual
        )
        XCTAssertEqual(
            DelegationPosture.resolve(observed: nil, record: nil, appDefault: .plan, configured: .acceptEdits),
            .plan,
            "Threading's own default is on the launch line, so it outranks the CLI's configuration"
        )
        XCTAssertEqual(
            DelegationPosture.resolve(observed: nil, record: nil, appDefault: nil, configured: .acceptEdits),
            .acceptEdits
        )
    }

    func testNothingNamedIsManualTheClosedEnd() {
        XCTAssertEqual(
            DelegationPosture.resolve(observed: nil, record: nil, appDefault: nil, configured: nil),
            .manual
        )
    }

    /// Nothing is read on the main actor: before a refresh, the CLI's configuration is unknown
    /// here and the order falls through it to Manual, and a runtime without modes is Manual.
    func testACurrentReadingTouchesOnlyWhatIsAlreadyInMemory() throws {
        var chat = AgentSession(kind: .codex, title: "Parent", usesNativeUI: true)
        let project = Project(name: "Alpha", folderURL: URL(fileURLWithPath: "/tmp/alpha-posture"))
        chat.permissionMode = .acceptEdits
        XCTAssertEqual(DelegationPosture.current(of: chat, in: project), .acceptEdits)

        let cursor = AgentSession(kind: .cursor, title: "No modes", usesNativeUI: true)
        XCTAssertEqual(DelegationPosture.current(of: cursor, in: project), .manual)
    }
}

// MARK: - Checkout

/// `checkout_path` names an existing checkout by its root, and only one of the parent's own
/// repository. Driven against real Git checkouts in a temporary directory.
final class SubagentCheckoutTests: XCTestCase {

    private var root: URL!
    private var main: URL!
    private var feature: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("subagent-checkout-\(UUID().uuidString)", isDirectory: true)
        main = root.appendingPathComponent("main", isDirectory: true)
        feature = root.appendingPathComponent("feature", isDirectory: true)
        try FileManager.default.createDirectory(at: main, withIntermediateDirectories: true)
        try Self.makeRepository(at: main)
        _ = try GitProcess.run(["worktree", "add", "--quiet", "-b", "feature", feature.path], in: main)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
        try super.tearDownWithError()
    }

    func testAnExistingWorktreeOfTheParentsRepositoryIsAccepted() throws {
        let checkout = try SubagentCheckout.validate(
            path: feature.path,
            parentFolder: main.path,
            managedRoot: root.appendingPathComponent("managed", isDirectory: true)
        ).get()

        XCTAssertEqual(checkout.path, feature.resolvingSymlinksInPath().path)
        XCTAssertEqual(checkout.branch, "feature")
        XCTAssertTrue(checkout.worktreeIdentity.hasSuffix("/worktrees/feature"))
    }

    func testThePathMustNameTheRootOfARealCheckout() throws {
        let file = root.appendingPathComponent("notes.txt")
        try Data("notes".utf8).write(to: file)
        let plain = root.appendingPathComponent("plain", isDirectory: true)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let inside = feature.appendingPathComponent("Sources", isDirectory: true)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)

        XCTAssertEqual(refusal("feature"), .pathMustBeAbsolute)
        XCTAssertEqual(refusal(root.appendingPathComponent("gone").path), .missing)
        XCTAssertEqual(refusal(file.path), .notDirectory)
        XCTAssertEqual(refusal(plain.path), .notCheckout)
        XCTAssertEqual(refusal(inside.path), .notCheckoutRoot)
    }

    func testACheckoutOfAnotherRepositoryIsRefused() throws {
        let other = root.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Self.makeRepository(at: other)

        XCTAssertEqual(refusal(other.path), .otherRepository)
        XCTAssertTrue(SubagentCheckout.Refusal.otherRepository.words.contains("this chat's own repository"))
    }

    func testADetachedCheckoutIsRefused() throws {
        let detached = root.appendingPathComponent("detached", isDirectory: true)
        _ = try GitProcess.run(["worktree", "add", "--quiet", "--detach", detached.path, "HEAD"], in: main)

        XCTAssertEqual(refusal(detached.path), .detachedHead)
    }

    /// A workspace a session records is refused wherever it sits, as the checkout coordinator
    /// refuses it, not only under the default root.
    func testAManagedWorkspaceASessionRecordsIsRefusedOutsideTheDefaultRoot() throws {
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        _ = try GitProcess.run(["worktree", "add", "--quiet", "-b", "elsewhere", elsewhere.path], in: main)

        let result = SubagentCheckout.validate(
            path: elsewhere.path,
            parentFolder: main.path,
            managedRoot: root.appendingPathComponent("managed", isDirectory: true),
            managedWorktreeRoots: [elsewhere.path]
        )
        guard case .failure(.managedWorkspace) = result else { return XCTFail("\(result)") }
    }

    /// A managed workspace belongs to the session it was provisioned for.
    func testAThreadingManagedWorkspaceIsRefused() throws {
        let managed = root.appendingPathComponent("managed", isDirectory: true)
        let workspace = managed.appendingPathComponent("review", isDirectory: true)
        try FileManager.default.createDirectory(at: managed, withIntermediateDirectories: true)
        _ = try GitProcess.run(["worktree", "add", "--quiet", "-b", "review", workspace.path], in: main)

        XCTAssertEqual(refusal(workspace.path), .managedWorkspace)
    }

    /// Beside its repository a managed checkout sits under no managed root, and once its session
    /// is gone no record names it either. The lock Threading wrote on it still does — the one
    /// provisioning writes and the one Archive Undo writes alike.
    func testAWorktreeThreadingLockedIsRefusedWithNoRootOrRecordNamingIt() throws {
        for (branch, reason) in [
            ("provisioned", ManagedGitWorkspace.lockReason(for: SessionID())),
            ("restored", ManagedWorkspaceLockDefaults.restoredReason)
        ] {
            let sibling = root.appendingPathComponent("main-\(branch)", isDirectory: true)
            _ = try GitProcess.run(["worktree", "add", "--quiet", "-b", branch, sibling.path], in: main)
            _ = try GitProcess.run(["worktree", "lock", "--reason", reason, sibling.path], in: main)

            XCTAssertEqual(refusal(sibling.path), .managedWorkspace, branch)
        }
    }

    /// The lock is Threading's mark only when Threading wrote it: a worktree a person locked
    /// for a reason of their own is still somewhere a subagent may run.
    func testAWorktreeLockedForAnotherReasonIsAccepted() throws {
        _ = try GitProcess.run(["worktree", "lock", "--reason", "on a USB disk", feature.path], in: main)

        XCTAssertNil(refusal(feature.path))
    }

    // MARK: - Helpers

    private func refusal(_ path: String) -> SubagentCheckout.Refusal? {
        let result = SubagentCheckout.validate(
            path: path,
            parentFolder: main.path,
            managedRoot: root.appendingPathComponent("managed", isDirectory: true)
        )
        guard case .failure(let refusal) = result else { return nil }
        return refusal
    }

    private static func makeRepository(at url: URL) throws {
        _ = try GitProcess.run(["init", "--quiet", "-b", "main"], in: url)
        _ = try GitProcess.run([
            "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
            "commit", "--quiet", "--allow-empty", "-m", "Fixture",
        ], in: url)
    }
}

// MARK: - Start

/// `start_subagent` end to end through the real command service and plane, with a parent on a
/// runtime that has no separate logins, so no account question or usage reading is involved.
@MainActor
final class SubagentStartTests: HostedStoreTestCase {

    private struct Launch {
        let plan: ScheduledSessionPlan
        let checkoutPath: String?
    }

    /// The reported failure: a parent running in Auto started subagents in Manual, because its
    /// launch record said nothing. The subagent now starts in the mode its parent is running in.
    func testASubagentStartsInTheModeItsParentIsRunningIn() async throws {
        let fixture = try Fixture()
        XCTAssertNil(fixture.parent.permissionMode)

        let words = try await start(fixture, #"{"brief":"Port the parser"}"#)

        XCTAssertEqual(fixture.launches.map(\.plan.permissionMode), [.auto])
        XCTAssertTrue(words.contains("permission mode auto"), words)
    }

    func testANamedModeAboveTheParentsIsRefusedBeforeAnythingStarts() async throws {
        let fixture = try Fixture()

        let words = try await start(fixture, 
            #"{"brief":"Port the parser","plan":{"permission_mode":"bypassPermissions"}}"#,
            expectsFailure: true
        )

        XCTAssertTrue(fixture.launches.isEmpty)
        XCTAssertEqual(words, ControlRefusal.planExceedsParent(field: "permission_mode").toolWords)
    }

    func testAValidatedCheckoutReachesTheLaunchAndTheReply() async throws {
        let fixture = try Fixture()

        let words = try await start(fixture, #"{"brief":"Port the parser","checkout_path":"/tmp/alpha-feature"}"#)

        XCTAssertEqual(fixture.launches.map(\.checkoutPath), ["/tmp/alpha-feature"])
        XCTAssertTrue(words.contains("/tmp/alpha-feature"), words)
        XCTAssertTrue(words.contains("feature"), words)
    }

    func testACheckoutThatFailsValidationStartsNothingAndSaysWhy() async throws {
        let fixture = try Fixture(validation: .failure(.otherRepository))

        let words = try await start(fixture, 
            #"{"brief":"Port the parser","checkout_path":"/tmp/elsewhere"}"#,
            expectsFailure: true
        )

        XCTAssertTrue(fixture.launches.isEmpty)
        XCTAssertEqual(words, SubagentCheckout.Refusal.otherRepository.words)
    }

    func testACheckoutPathAndABranchTogetherAreRefusedAsAmbiguous() async throws {
        let fixture = try Fixture()

        let words = try await start(fixture, 
            #"{"brief":"Port the parser","checkout_path":"/tmp/alpha-feature","plan":{"branch":"feature"}}"#,
            expectsFailure: true
        )

        XCTAssertTrue(fixture.launches.isEmpty)
        XCTAssertTrue(words.contains("not both"), words)
    }

    // MARK: - Fixture

    @MainActor
    private final class Fixture {
        let parent: AgentSession
        private(set) var launches: [Launch] = []
        private var service: SupervisionCommandService!

        init(
            validation: Result<ValidatedSessionCheckout, SubagentCheckout.Refusal>? = nil
        ) throws {
            let store = ProjectStore.shared
            let project = try XCTUnwrap(store.addProject(folderURL: URL(fileURLWithPath: NSTemporaryDirectory())))
            let parent = try XCTUnwrap(store.addSession(
                to: project.id, kind: .grok, usesNativeUI: true, title: "Parent"
            ))
            self.parent = parent
            let parentID = parent.id
            let control = WorkspaceControlPlane(dependencies: .init(
                session: { store.session(withID: $0) },
                projectForSession: { store.project(forSessionID: $0) },
                activity: { _ in .working },
                surface: { _ in .chat },
                deliver: { _, _, done in done(.sentNow) },
                steer: { _, _ in .steered },
                armWatch: { _, _, timeout in .armed(awaiting: .turnSettled, expiresAfter: timeout) },
                permissionPosture: { $0 == parentID ? .auto : nil }
            ))
            let actions = SupervisionActionRegistry()
            actions.register(.init(
                spawn: { _, _, _, _ in .failure(.init("Unused")) },
                spawnSubagent: { [weak self] plan, _, _, checkoutPath in
                    self?.launches.append(Launch(plan: plan, checkoutPath: checkoutPath))
                    var child = AgentSession(kind: plan.kind, title: "Port the parser", usesNativeUI: plan.usesNativeUI)
                    child.permissionMode = plan.permissionMode
                    return .success(child)
                },
                resume: { _ in false },
                move: { _, _, _ in .failure(.init("Unused")) },
                finish: { _, _ in false },
                approveSubagentAccount: { _ in XCTFail("an inherited standard login needs no approval") }
            ))
            service = SupervisionCommandService(
                projects: store, control: control, grants: .shared, subscriptions: .shared,
                usage: .shared, transcriptUsage: .shared, actions: actions,
                accounts: { _ in [] },
                refreshPosture: { _, done in done() },
                validateCheckout: { path, _, _ in
                    validation ?? .success(ValidatedSessionCheckout(
                        path: path,
                        repositoryIdentity: "/tmp/alpha/.git",
                        worktreeIdentity: "/tmp/alpha/.git/worktrees/feature",
                        branch: "feature"
                    ))
                }
            )
        }

        func call(_ arguments: StartSubagentArguments, completion: @escaping @MainActor @Sendable (MCPToolResult) -> Void) {
            service.startSubagent(arguments, for: parent.id, completion: completion)
        }
    }

    /// Runs one call through the fixture's service and returns the words it answered with.
    private func start(_ fixture: Fixture, _ json: String, expectsFailure: Bool = false) async throws -> String {
        let arguments = try JSONDecoder().decode(StartSubagentArguments.self, from: Data(json.utf8))
        let answered = expectation(description: "start_subagent answered")
        let answer = Answer()
        fixture.call(arguments) { result in
            XCTAssertEqual(result.isError, expectsFailure, result.text)
            answer.words = result.text
            answered.fulfill()
        }
        await fulfillment(of: [answered], timeout: 5)
        return answer.words
    }

    @MainActor
    private final class Answer {
        var words = ""
    }
}

// MARK: - Escape Gate

/// Escape reaches an agent's terminal through one gate, whoever presses it — the curfew ladder or
/// a parent stopping its subagent — so neither can put a second one at the idle prompt the first
/// left, where Claude opens its rewind chooser.
@MainActor
final class TerminalInterruptGateTests: XCTestCase {

    func testASecondPressInsideTheSpacingIsRefusedWhoeverAsks() {
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let gate = TerminalInterruptGate(now: { clock })
        let surface = RecordingSurface()
        let sessionID = SessionID()

        XCTAssertEqual(gate.press(surface, sessionID: sessionID), .pressed)
        clock = clock.addingTimeInterval(5)
        XCTAssertEqual(
            gate.press(surface, sessionID: sessionID),
            .tooSoon(retryAfter: CurfewDefaults.reinterruptSpacing - 5)
        )
        XCTAssertEqual(gate.press(surface, sessionID: SessionID()), .pressed, "another terminal is its own")

        clock = clock.addingTimeInterval(CurfewDefaults.reinterruptSpacing)
        XCTAssertEqual(gate.press(surface, sessionID: sessionID), .pressed)
        XCTAssertEqual(surface.typed, Array(repeating: TerminalDefaults.interruptSequence, count: 3))
    }

    private final class RecordingSurface: AgentTerminalInputSurface {
        var typed: [String] = []
        func pasteTerminalText(_ text: String) { typed.append(text) }
        func insertTerminalText(_ text: String) { typed.append(text) }
    }
}
