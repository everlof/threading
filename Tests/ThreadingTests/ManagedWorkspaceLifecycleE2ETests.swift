import XCTest
@testable import Threading

/// Process-level managed-workspace coverage with no developer repository and no network.
///
/// Every test builds a source checkout and, where needed, a bare remote under one temporary
/// container. `ManagedWorkspaceFixtureAgent` is an external process with deterministic output:
/// it stands in for Claude/Codex only after Threading has chosen the execution directory. That
/// keeps the fixture out of `AgentKind` and the Draft UI while still proving that real process
/// work lands in the detached checkout production code later validates and disposes.
final class ManagedWorkspaceLifecycleE2ETests: HostedStoreTestCase {

    /// Native chat must receive the same per-session fixture boundary as terminal sessions.
    /// Otherwise a UI scenario that looks isolated can silently launch the developer's real
    /// provider as soon as the conversation controller materializes.
    @MainActor
    func testFixtureLaunchPlanReachesNativeConversation() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let store = ProjectStore.shared
        let project = try XCTUnwrap(store.addProject(folderURL: directory))
        let session = try XCTUnwrap(store.addSession(
            to: project.id,
            kind: .codex,
            usesNativeUI: true,
            title: "Native fixture boundary"
        ))
        XCTAssertTrue(store.update(sessionID: session.id) {
            // This test proves the injected executable reaches native composition. Hosting it
            // would change the boundary under test and make the developer's preference an input.
            $0.backgroundHost = false
        }.succeeded)
        defer {
            AgentRuntime.shared.discard(sessionID: session.id)
            store.removeProject(id: project.id)
            try? FileManager.default.removeItem(at: directory)
        }

        let planRequested = expectation(description: "native conversation requests fixture plan")
        XCTAssertTrue(AgentRuntime.shared.installFixtureLaunchPlan(for: session.id) { _, _, _ in
            planRequested.fulfill()
            return AgentLaunchPlan(
                executable: "/usr/bin/true",
                arguments: [],
                resumeState: .awaitingIdentifier
            )
        })

        let conversation = try XCTUnwrap(
            AgentRuntime.shared.makeConversation(for: session, in: project)
        )
        conversation.launch()

        wait(for: [planRequested], timeout: 3)
    }

    /// The boundary the process-only scenarios below intentionally do not cross: this launches
    /// the fixture through the ordinary terminal runtime, addresses the real loopback MCP server
    /// with this session's token, and lets the production lifecycle relay, archive scheduler and
    /// session coordinator finish the managed checkout.
    @MainActor
    func testRunningFixtureUsesSessionMCPThenCoordinatorIntegratesArchivesAndDisposes() throws {
        let fixture = try ManagedWorkspaceScenarioRepository()
        let store = ProjectStore.shared
        let sessionID = SessionID()
        let workspace = try fixture.provision(sessionID: sessionID)
        let project = try XCTUnwrap(store.addProject(folderURL: fixture.project))
        let session = try XCTUnwrap(store.addSession(
            to: project.id,
            kind: .claude,
            usesNativeUI: false,
            title: "Whole-app fixture",
            managedWorkspace: workspace,
            id: sessionID
        ))
        XCTAssertTrue(store.update(sessionID: session.id) {
            // The fixture deliberately exercises the app-owned terminal and its loopback MCP
            // server. Keep that ownership explicit when the background host is enabled locally.
            $0.backgroundHost = false
        }.succeeded)
        let checkpointStore = GitTurnBaselineStore(
            directory: fixture.container.appendingPathComponent("checkpoint-state"),
            contextProvider: { requestedSessionID in
                guard requestedSessionID == sessionID,
                      let location = GitInfo.worktreeLocation(
                        for: workspace.executionURL.path
                      ) else { return nil }
                return GitTurnCaptureContext(
                    projectID: project.id,
                    logicalProjectPath: fixture.project.path,
                    root: location.root,
                    repositoryIdentity: location.repositoryIdentity,
                    worktreeIdentity: location.worktreeIdentity
                )
            }
        )

        let priorHandler = MCPServer.shared.handler
        let priorCheckpointStoreProvider = MCPServer.shared.gitTurnCheckpointStoreProvider
        let priorLifecycleObserver = HookLifecycleRelay.observe
        let priorSettleDelay = SessionArchiveScheduler.shared.settleDelay
        let priorSessionTools = AppSettings.shared.isToolGroupEnabled(MCPToolCatalog.session.id)
        let serverWasRunning = MCPServer.shared.port != nil
        defer {
            SessionArchiveScheduler.shared.cancel(sessionID: sessionID)
            AgentRuntime.shared.discard(sessionID: sessionID)
            AgentRuntime.shared.removeFixtureLaunchPlan(for: sessionID)
            MCPServer.shared.handler = priorHandler
            MCPServer.shared.gitTurnCheckpointStoreProvider = priorCheckpointStoreProvider
            HookLifecycleRelay.observe = priorLifecycleObserver
            SessionArchiveScheduler.shared.settleDelay = priorSettleDelay
            AppSettings.shared.setToolGroup(
                MCPToolCatalog.session.id,
                enabled: priorSessionTools
            )
            if !serverWasRunning { MCPServer.shared.stop() }
            checkpointStore.remove(sessionID: session.id)
            _ = waitForMainRunLoop(timeout: 5) {
                checkpointStore.checkpoints(forSessionID: session.id).isEmpty
            }
            store.removeProject(id: project.id)
            fixture.remove()
        }

        let listenerReady = expectation(description: "real MCP listener is ready")
        MCPServer.shared.start { listenerReady.fulfill() }
        wait(for: [listenerReady], timeout: 3)

        let endpoint = try XCTUnwrap(MCPSessionRegistry.endpointURL(
            for: sessionID,
            port: MCPServer.shared.port
        ))
        let token = MCPSessionRegistry.token(for: sessionID)
        let lifecycleBase = "http://\(MCPDefaults.host):\(try XCTUnwrap(MCPServer.shared.port))"
            + "\(MCPDefaults.lifecyclePathPrefix)\(token)"
        let responseURL = fixture.container.appendingPathComponent("fixture-mcp-response.json")

        let sidebar = ProjectSidebarViewController()
        let container = TerminalContainerViewController(recovery: false)
        let sessionCoordinator = SessionCoordinator(
            sidebar: sidebar,
            container: container,
            environment: .live,
            onPresentationChanged: {}
        )
        let toolCoordinator = AgentToolCoordinator(
            displayPaneController: DisplayPaneController(),
            visibleSessionID: { container.currentSessionID },
            setPaneVisible: { _ in },
            windowProvider: { nil }
        )
        MCPServer.shared.handler = toolCoordinator
        MCPServer.shared.gitTurnCheckpointStoreProvider = { checkpointStore }
        HookLifecycleRelay.observe = { AgentRuntime.shared.applyLifecycle($0) }
        SessionArchiveScheduler.shared.settleDelay = 0.05
        AppSettings.shared.setToolGroup(MCPToolCatalog.session.id, enabled: true)

        XCTAssertTrue(AgentRuntime.shared.installFixtureLaunchPlan(for: session.id) { _, _, _ in
            ManagedWorkspaceFixtureAgent.launchPlan(
                in: workspace.executionURL,
                endpoint: endpoint,
                lifecycleBase: lifecycleBase,
                responseURL: responseURL
            )
        })

        _ = sidebar.view
        _ = container.view
        container.view.frame = NSRect(x: 0, y: 0, width: 900, height: 620)
        container.view.layoutSubtreeIfNeeded()
        container.show(sessionID: session.id)

        // The pane says which checkout it is working in and where that work is going to land.
        // Asserted here rather than only against the card in isolation, because the row's whole
        // reason to exist is that it cannot come from Git: `HEAD` is detached in a managed
        // worktree, so the branch line is structurally absent and a card fed only by the checkout
        // had nothing at all to say about the session on screen.
        func firstDescendant(of view: NSView, identifier: String) -> NSView? {
            if view.accessibilityIdentifier() == identifier { return view }
            return view.subviews.lazy.compactMap { firstDescendant(of: $0, identifier: identifier) }
                .first
        }
        let statusCard = try XCTUnwrap(
            firstDescendant(of: container.view, identifier: "git.status.overlay"),
            "the pane has no status card to report the managed checkout on"
        )
        XCTAssertTrue(
            statusCard.accessibilityLabel()?.hasPrefix(
                "Isolated worktree · merges into \(workspace.targetBranch)"
            ) ?? false,
            "the card said \(statusCard.accessibilityLabel() ?? "nothing") about a managed session"
        )

        XCTAssertTrue(
            waitForMainRunLoop(timeout: 10) {
                // The durable archive bit is committed before ProviderArchiveSync invokes its
                // completion. AppKit can spin a nested run loop while the sidebar removes that
                // row, so observing the bit alone is not evidence that SessionCoordinator has
                // crossed its presentation boundary yet. Wait for the complete externally
                // visible transaction that this end-to-end scenario is intended to prove.
                store.session(withID: session.id)?.isArchived == true
                    && container.currentSessionID == nil
            },
            "the real MCP request never reached the archive coordinator"
        )

        let response = try String(contentsOf: responseURL, encoding: .utf8)
        XCTAssertTrue(response.contains(#""id":"fixture-archive""#))
        XCTAssertTrue(response.contains(#""isError":false"#))
        XCTAssertTrue(response.contains("will be archived when this turn ends"))

        let completed = try XCTUnwrap(store.session(withID: session.id)?.managedWorkspace)
        XCTAssertEqual(completed.state, .integrated)
        XCTAssertNotNil(completed.finalCommit)
        XCTAssertTrue(store.session(withID: session.id)?.isArchived == true)
        XCTAssertFalse(AgentRuntime.shared.hasTerminal(sessionID: session.id))
        XCTAssertNil(
            container.currentSessionID,
            "the archived session remained open after its receipt appeared"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.worktreeRoot))
        XCTAssertEqual(
            try String(contentsOf: fixture.project.appendingPathComponent("agent-change.txt")),
            ManagedWorkspaceFixtureAgent.changeContents + "\n"
        )
        XCTAssertFalse(
            try fixture.output("worktree", "list", "--porcelain")
                .contains(workspace.worktreeRoot)
        )

        // This is the terminal admission path, not a direct store fixture: the external process
        // crossed the real blocking lifecycle endpoint before writing and crossed Stop before
        // the coordinator integrated its checkout. Both app-owned refs must therefore survive
        // disposal of the managed worktree and still describe exactly that provider turn.
        let checkpoint = try XCTUnwrap(
            checkpointStore.latestCheckpoint(forSessionID: session.id)
        )
        XCTAssertEqual(checkpoint.status, .complete)
        XCTAssertEqual(checkpoint.providerTurnID, "fixture-turn")
        let checkpointRoot = try XCTUnwrap(
            checkpointStore.repositoryRoot(for: checkpoint)
        )
        var checkpointPatch: Result<String, GitFailure>?
        GitReviewReader.rawDiff(.turnCheckpoint(checkpoint), in: checkpointRoot) {
            checkpointPatch = $0
        }
        XCTAssertTrue(
            waitForMainRunLoop(timeout: 5) { checkpointPatch != nil },
            "the terminal turn checkpoint diff did not complete"
        )
        let patch = try XCTUnwrap(checkpointPatch).get()
        XCTAssertTrue(patch.contains("agent-change.txt"))
        XCTAssertTrue(patch.contains(ManagedWorkspaceFixtureAgent.changeContents))

        // Let the asynchronous ref transaction finish while the temporary logical checkout is
        // still present. The deferred fixture removal deliberately erases that checkout.
        checkpointStore.remove(sessionID: session.id)
        XCTAssertTrue(waitForMainRunLoop(timeout: 5) {
            checkpointStore.checkpoint(id: checkpoint.id) == nil
        })
        withExtendedLifetime((sessionCoordinator, toolCoordinator)) {}
    }

    func testFixtureAgentCommitsThenLocalDeliveryIntegratesAndDisposes() throws {
        let fixture = try ManagedWorkspaceScenarioRepository()
        defer { fixture.remove() }

        let sourceHead = try fixture.output("rev-parse", "HEAD")
        let branchesBefore = try fixture.output("branch", "--format=%(refname:short)")
        let sessionID = SessionID()
        let workspace = try fixture.provision(sessionID: sessionID)

        XCTAssertEqual(workspace.state, .active)
        XCTAssertEqual(
            try fixture.output("rev-parse", "--abbrev-ref", "HEAD", in: workspace.executionURL),
            "HEAD"
        )

        let agent = try ManagedWorkspaceFixtureAgent.run(.commit, in: workspace.executionURL)
        XCTAssertEqual(agent.output, [
            "fixture-agent: started",
            "fixture-agent: committed",
            "fixture-agent: archive_session"
        ])

        guard case .completed(let completed) =
                ManagedGitWorkspace.finishLocalDelivery(workspace) else {
            return XCTFail("a clean committed fixture run should complete")
        }

        XCTAssertEqual(completed.state, .integrated)
        XCTAssertNotEqual(try fixture.output("rev-parse", "HEAD"), sourceHead)
        XCTAssertEqual(
            try String(contentsOf: fixture.project.appendingPathComponent("agent-change.txt")),
            ManagedWorkspaceFixtureAgent.changeContents + "\n"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.worktreeRoot))
        XCTAssertEqual(try fixture.output("branch", "--format=%(refname:short)"), branchesBefore)
        XCTAssertFalse(
            try fixture.output("worktree", "list", "--porcelain")
                .contains(workspace.worktreeRoot)
        )
    }

    /// The checkout the agent is handed is named after the work, not after the session's UUID —
    /// and Git, which is the thing that has to find it again, is registered against that name.
    func testProvisioningNamesTheCheckoutAfterTheSessionAndGitAgrees() throws {
        let fixture = try ManagedWorkspaceScenarioRepository()
        defer { fixture.remove() }

        let sessionID = SessionID()
        let workspace = try fixture.provision(
            sessionID: sessionID,
            title: "Rename the worktree"
        )

        let name = URL(fileURLWithPath: workspace.worktreeRoot, isDirectory: true)
            .lastPathComponent
        XCTAssertEqual(
            name,
            "rename-the-worktree-\(sessionID.uuidString.lowercased().prefix(8))"
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: workspace.worktreeRoot))
        XCTAssertTrue(
            try fixture.output("worktree", "list", "--porcelain")
                .contains(workspace.worktreeRoot)
        )
        // Execution still routes to the project's own folder inside the renamed checkout, and
        // the lock reason keeps the whole id the short group in the name is a prefix of.
        XCTAssertEqual(
            workspace.executionURL.lastPathComponent,
            fixture.project.lastPathComponent
        )
        XCTAssertTrue(workspace.executionURL.path.hasPrefix(workspace.worktreeRoot + "/"))
        XCTAssertTrue(
            try fixture.output("worktree", "list", "--porcelain")
                .contains("locked Threading managed session \(sessionID.uuidString.lowercased())")
        )
    }

    /// The default placement end to end: the checkout is a sibling of the source, named after
    /// it and the work, outside the source's working tree — so the source stays clean — and it
    /// carries the same lock, merges the same way and is disposed of the same way as anywhere.
    func testBesideTheRepositoryTheCheckoutIsASiblingThatMergesAndDisposes() throws {
        let fixture = try ManagedWorkspaceScenarioRepository()
        defer { fixture.remove() }

        let sessionID = SessionID()
        let workspace = try ManagedGitWorkspace.provision(
            sessionID: sessionID,
            from: Project(name: "Fixture Package", folderURL: fixture.project),
            plan: ManagedWorkspacePlan(),
            title: "Fix the login crash",
            placement: .preferred(.besideRepository)
        )

        XCTAssertEqual(
            workspace.worktreeRoot,
            fixture.container.appendingPathComponent(
                "source-fix-the-login-crash-\(sessionID.uuidString.lowercased().prefix(8))"
            ).path
        )
        XCTAssertEqual(
            workspace.executionURL.lastPathComponent,
            fixture.project.lastPathComponent
        )
        XCTAssertEqual(try fixture.output("status", "--porcelain", "--untracked-files=all"), "")
        let location = try XCTUnwrap(
            GitInfo.worktreeLocation(for: workspace.worktreeRoot, refresh: true)
        )
        XCTAssertTrue(ManagedGitWorkspace.isLockedByThreading(location))

        _ = try ManagedWorkspaceFixtureAgent.run(.commit, in: workspace.executionURL)
        guard case .completed(let completed) =
                ManagedGitWorkspace.finishLocalDelivery(workspace) else {
            return XCTFail("a clean committed fixture run should complete beside its repository")
        }

        XCTAssertEqual(completed.state, .integrated)
        XCTAssertEqual(
            try String(contentsOf: fixture.project.appendingPathComponent("agent-change.txt")),
            ManagedWorkspaceFixtureAgent.changeContents + "\n"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.worktreeRoot))
    }

    func testKeepForReviewRetainsTheExactWorkspaceAndRestoreMakesItActive() throws {
        let fixture = try ManagedWorkspaceScenarioRepository()
        defer { fixture.remove() }

        let workspace = try fixture.provision(
            sessionID: SessionID(),
            plan: ManagedWorkspacePlan(delivery: .keepForReview)
        )
        _ = try ManagedWorkspaceFixtureAgent.run(.commit, in: workspace.executionURL)

        guard case .completed(let kept) =
                ManagedGitWorkspace.finishLocalDelivery(workspace) else {
            return XCTFail("keep-for-review should be a completed local delivery")
        }

        XCTAssertEqual(kept.state, .kept)
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.worktreeRoot))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: fixture.project.appendingPathComponent("agent-change.txt").path
            ),
            "retaining an isolated checkout must not modify the source checkout"
        )

        let restored = try ManagedGitWorkspace.restore(kept)
        XCTAssertEqual(restored.state, .active)
        XCTAssertEqual(restored.worktreeRoot, kept.worktreeRoot)
        XCTAssertTrue(FileManager.default.fileExists(atPath: restored.worktreeRoot))
    }

    func testDirtyFixtureAgentBecomesNeedsAttentionAndNothingIsDisposed() throws {
        let fixture = try ManagedWorkspaceScenarioRepository()
        defer { fixture.remove() }

        let sourceHead = try fixture.output("rev-parse", "HEAD")
        let workspace = try fixture.provision(sessionID: SessionID())
        let agent = try ManagedWorkspaceFixtureAgent.run(.leaveDirty, in: workspace.executionURL)
        XCTAssertEqual(agent.output, [
            "fixture-agent: started",
            "fixture-agent: left dirty",
            "fixture-agent: archive_session"
        ])

        guard case .needsAttention(let failed) =
                ManagedGitWorkspace.finishLocalDelivery(workspace) else {
            return XCTFail("an uncommitted handoff must be retained for attention")
        }

        XCTAssertEqual(failed.state, .needsAttention)
        XCTAssertNotNil(failed.lastError)
        XCTAssertTrue(FileManager.default.fileExists(atPath: failed.worktreeRoot))
        XCTAssertEqual(try fixture.output("rev-parse", "HEAD"), sourceHead)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: fixture.project.appendingPathComponent("agent-change.txt").path
            )
        )
    }

    /// Work in progress is the *reason* to isolate, not a reason to refuse.
    ///
    /// Provisioning used to run `status --porcelain --untracked-files=all` over the source and
    /// refuse on any output, so one untracked scratch file stopped a session whose entire point
    /// was to run somewhere else. Nothing about the checkout needs it: the worktree is cut from
    /// `HEAD`, a commit, so uncommitted work can neither reach it nor be endangered by it. The
    /// clean-source requirement belongs to the merge, which asks about the tree that exists then
    /// rather than the one that existed an hour earlier — and refusing there keeps the checkout.
    func testADirtySourceIsIsolatedAndTheMergeStillWaitsForItToBeClean() throws {
        let fixture = try ManagedWorkspaceScenarioRepository()
        defer { fixture.remove() }

        let sourceHead = try fixture.output("rev-parse", "HEAD")
        let seed = fixture.project.appendingPathComponent("seed.txt")
        let scratch = fixture.project.appendingPathComponent("scratch.txt")
        // Both kinds of dirt the preflight counted: an edit to a tracked file, and an untracked
        // file, which `--untracked-files=all` weighed exactly as heavily.
        try "seed, half-rewritten\n".write(to: seed, atomically: true, encoding: .utf8)
        try "not committed\n".write(to: scratch, atomically: true, encoding: .utf8)

        let workspace = try fixture.provision(sessionID: SessionID())

        XCTAssertEqual(
            try fixture.output("rev-parse", "HEAD", in: workspace.worktreeURL),
            sourceHead,
            "the isolated checkout must start from the commit, not from the working tree"
        )
        XCTAssertEqual(
            try String(
                contentsOf: workspace.executionURL.appendingPathComponent("seed.txt"),
                encoding: .utf8
            ),
            "seed\n",
            "uncommitted work in the source leaked into the isolated checkout"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: workspace.executionURL.appendingPathComponent("scratch.txt").path
            ),
            "an untracked source file leaked into the isolated checkout"
        )

        _ = try ManagedWorkspaceFixtureAgent.run(.commit, in: workspace.executionURL)

        guard case .needsAttention(let refused) =
                ManagedGitWorkspace.finishLocalDelivery(workspace) else {
            return XCTFail("a merge into a dirty checkout must be refused, not performed")
        }
        XCTAssertEqual(refused.state, .needsAttention)
        XCTAssertNotNil(refused.lastError)
        XCTAssertTrue(FileManager.default.fileExists(atPath: refused.worktreeRoot))
        XCTAssertEqual(try fixture.output("rev-parse", "HEAD"), sourceHead)
        XCTAssertEqual(
            try String(contentsOf: seed, encoding: .utf8),
            "seed, half-rewritten\n",
            "the refused merge must leave the work in progress exactly as it was"
        )

        // Committing or stashing is the whole of what the merge was ever waiting for.
        try "seed\n".write(to: seed, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: scratch)

        guard case .completed(let integrated) =
                ManagedGitWorkspace.finishLocalDelivery(workspace) else {
            return XCTFail("a clean checkout must merge when the finish is retried")
        }
        XCTAssertEqual(integrated.state, .integrated)
        XCTAssertFalse(FileManager.default.fileExists(atPath: integrated.worktreeRoot))
        XCTAssertEqual(try fixture.output("rev-parse", "HEAD"), integrated.finalCommit)
        XCTAssertEqual(
            try String(
                contentsOf: fixture.project.appendingPathComponent("agent-change.txt"),
                encoding: .utf8
            ),
            ManagedWorkspaceFixtureAgent.changeContents + "\n"
        )
    }

    /// Keeping and publishing never write to the source checkout at all, so its state is not
    /// theirs to have an opinion about: the old preflight refused these two for a dirtiness that
    /// nothing downstream would ever read.
    func testADirtySourceAlsoProvisionsForTheDeliveriesThatNeverTouchIt() throws {
        let fixture = try ManagedWorkspaceScenarioRepository(withRemote: true)
        defer { fixture.remove() }

        try "seed, half-rewritten\n".write(
            to: fixture.project.appendingPathComponent("seed.txt"),
            atomically: true,
            encoding: .utf8
        )

        for plan in [
            ManagedWorkspacePlan(delivery: .keepForReview),
            ManagedWorkspacePlan(publication: .draft)
        ] {
            let workspace = try fixture.provision(sessionID: SessionID(), plan: plan)
            XCTAssertTrue(FileManager.default.fileExists(atPath: workspace.worktreeRoot))
            XCTAssertEqual(workspace.state, .active)
        }
    }

    func testFixtureAgentPublishesLocallyAndAnOpenReviewRetainsItsBranch() async throws {
        let published = try await makePublishedFixture()
        defer { published.repository.remove() }

        XCTAssertEqual(published.workspace.state, .published)
        XCTAssertEqual(
            published.workspace.remoteBranchState,
            .awaitingReviewCompletion
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: published.workspace.worktreeRoot)
        )
        let publishedRevision = try await published.repository.remoteRevision(
            of: published.branch
        )
        XCTAssertEqual(publishedRevision, published.finalCommit)

        let cleaner = ManagedWorkspaceRemoteCleaner(
            providers: .githubFixture(published.github(state: "open"))
        )
        let outcome = await cleaner.reconcile(
            sessionID: published.sessionID,
            workspace: published.workspace
        )
        XCTAssertEqual(outcome, .waiting)
        let retainedRevision = try await published.repository.remoteRevision(
            of: published.branch
        )
        XCTAssertEqual(retainedRevision, published.finalCommit)
    }

    func testGitLabManagedPublicationPushesDeterministicallyAndCreatesOneMergeRequest() async throws {
        let gitlabRemote = "git@gitlab.com:fixture/managed-workspace.git"
        let repository = try ManagedWorkspaceScenarioRepository(
            withRemote: true,
            remoteIdentity: gitlabRemote
        )
        defer { repository.remove() }

        let sessionID = SessionID()
        let workspace = try repository.provision(
            sessionID: sessionID,
            plan: ManagedWorkspacePlan(publication: .draft)
        )
        _ = try ManagedWorkspaceFixtureAgent.run(.commit, in: workspace.executionURL)
        let snapshot = try ManagedGitWorkspace.publicationSnapshot(for: workspace)
        XCTAssertEqual(snapshot.repository.provider, .gitlab)

        let recorder = GitLabInvocationRecorder()
        let gitlab = GitLabChangeRequestClient { invocation in
            recorder.record(invocation)
            if invocation.arguments.first == "auth" {
                return GitLabCLIResult(status: 0, output: Data(), diagnostic: "")
            }
            let endpoint = invocation.arguments.last ?? ""
            let methodIndex = invocation.arguments.firstIndex(of: "--method")
            let method = methodIndex.flatMap { index in
                invocation.arguments.indices.contains(index + 1)
                    ? invocation.arguments[index + 1]
                    : nil
            } ?? ""
            let output: Data
            switch (method, endpoint) {
            case ("GET", "projects/fixture%2Fmanaged-workspace"):
                output = Data(#"{"default_branch":"main","http_url_to_repo":"https://gitlab.com/fixture/managed-workspace.git","ssh_url_to_repo":"git@gitlab.com:fixture/managed-workspace.git"}"#.utf8)
            case ("GET", "projects/fixture%2Fmanaged-workspace/merge_requests"):
                output = Data("[]".utf8)
            case ("GET", "projects/fixture%2Fmanaged-workspace/repository/commits/\(snapshot.finalCommit)/statuses"):
                output = Data("[]".utf8)
            case ("POST", "projects/fixture%2Fmanaged-workspace/merge_requests"):
                output = Data("""
                {
                  "iid": 42,
                  "title": "Draft: Fixture agent change",
                  "description": "Deterministic managed-workspace fixture",
                  "web_url": "https://gitlab.com/fixture/managed-workspace/-/merge_requests/42",
                  "state": "opened",
                  "draft": true,
                  "source_branch": "\(snapshot.branch)",
                  "target_branch": "main",
                  "sha": "\(snapshot.finalCommit)",
                  "merged_at": null,
                  "reviewers": []
                }
                """.utf8)
            default:
                return GitLabCLIResult(status: 1, output: Data(), diagnostic: "missing fixture")
            }
            return GitLabCLIResult(status: 0, output: output, diagnostic: "")
        }
        let github = Self.github(
            branch: snapshot.branch,
            revision: snapshot.finalCommit,
            state: "open"
        )
        let providers = ChangeRequestProviderRegistry(github: github, gitlab: gitlab)

        let result = try await ManagedWorkspacePublisher(providers: providers).publish(workspace)

        XCTAssertTrue(result.wasCreated)
        XCTAssertEqual(result.finalCommit, snapshot.finalCommit)
        XCTAssertEqual(result.changeRequest.provider, "gitlab")
        XCTAssertEqual(result.changeRequest.repository, "fixture/managed-workspace")
        XCTAssertEqual(result.changeRequest.branch, snapshot.branch)
        XCTAssertEqual(result.changeRequest.number, 42)
        XCTAssertEqual(result.credentialSource, .glabCLI)
        XCTAssertEqual(
            recorder.snapshot().filter { $0.arguments.contains("POST") }.count,
            1
        )
        let remoteRevision = try await repository.remoteRevision(of: snapshot.branch)
        XCTAssertEqual(remoteRevision, snapshot.finalCommit)
    }

    func testClosedReviewLeaseDeletesItsExactGeneratedBranch() async throws {
        let published = try await makePublishedFixture()
        defer { published.repository.remove() }

        let cleaner = ManagedWorkspaceRemoteCleaner(
            providers: .githubFixture(published.github(state: "closed"))
        )
        let outcome = await cleaner.reconcile(
            sessionID: published.sessionID,
            workspace: published.workspace
        )

        XCTAssertEqual(outcome, .disposed(.deleted))
        let remainingRevision = try await published.repository.remoteRevision(
            of: published.branch
        )
        XCTAssertNil(remainingRevision)
    }

    func testClosedReviewRecordsAnAlreadyAbsentGeneratedBranch() async throws {
        let published = try await makePublishedFixture()
        defer { published.repository.remove() }

        try await ChangeRequestGit.deleteRemoteBranch(
            published.branch,
            ifRevisionIs: published.finalCommit,
            in: published.repository.source
        )
        let cleaner = ManagedWorkspaceRemoteCleaner(
            providers: .githubFixture(published.github(state: "closed"))
        )
        let outcome = await cleaner.reconcile(
            sessionID: published.sessionID,
            workspace: published.workspace
        )

        XCTAssertEqual(outcome, .disposed(.alreadyAbsent))
        let remainingRevision = try await published.repository.remoteRevision(
            of: published.branch
        )
        XCTAssertNil(remainingRevision)
    }

    func testClosedReviewPreservesAGeneratedBranchThatSomeoneAdvanced() async throws {
        let published = try await makePublishedFixture()
        defer { published.repository.remove() }

        let tree = try published.repository.output("rev-parse", "\(published.finalCommit)^{tree}")
        let advanced = try published.repository.output(
            "commit-tree", tree,
            "-p", published.finalCommit,
            "-m", "Advance generated branch"
        )
        _ = try published.repository.output(
            "push", "origin", "\(advanced):refs/heads/\(published.branch)"
        )

        let cleaner = ManagedWorkspaceRemoteCleaner(
            providers: .githubFixture(published.github(
                state: "closed",
                reportedRevision: published.finalCommit
            ))
        )
        let outcome = await cleaner.reconcile(
            sessionID: published.sessionID,
            workspace: published.workspace
        )

        guard case .ownershipLost = outcome else {
            return XCTFail("a moved generated branch must leave Threading's ownership")
        }
        let retainedRevision = try await published.repository.remoteRevision(
            of: published.branch
        )
        XCTAssertEqual(retainedRevision, advanced)
    }

    // MARK: - Publication fixture

    private func makePublishedFixture() async throws -> PublishedManagedWorkspaceFixture {
        let repository = try ManagedWorkspaceScenarioRepository(withRemote: true)
        do {
            let sessionID = SessionID()
            let workspace = try repository.provision(
                sessionID: sessionID,
                plan: ManagedWorkspacePlan(publication: .draft)
            )
            _ = try ManagedWorkspaceFixtureAgent.run(.commit, in: workspace.executionURL)
            let snapshot = try ManagedGitWorkspace.publicationSnapshot(for: workspace)
            let github = Self.github(
                branch: snapshot.branch,
                revision: snapshot.finalCommit,
                state: "open"
            )
            let result = try await ManagedWorkspacePublisher(
                providers: .githubFixture(github)
            ).publish(workspace)

            var recorded = workspace
            recorded.finalCommit = result.finalCommit
            recorded.changeRequest = result.changeRequest
            recorded.remoteBranchState = .awaitingReviewCompletion
            let completed = try ManagedGitWorkspace.cleanPublished(recorded)

            return PublishedManagedWorkspaceFixture(
                repository: repository,
                sessionID: sessionID,
                workspace: completed,
                branch: snapshot.branch,
                finalCommit: snapshot.finalCommit
            )
        } catch {
            repository.remove()
            throw error
        }
    }

    fileprivate static func github(
        branch: String,
        revision: String,
        state: String,
        reportedRevision: String? = nil
    ) -> GitHubPullRequestClient {
        let resolver = GitHubCredentialResolver(
            appConnection: FakeAppTokens(token: "fixture-token"),
            ghSource: FakeTokenSource(token: nil),
            gitSource: FakeTokenSource(token: nil)
        )
        return GitHubPullRequestClient(resolver: resolver) { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            let data: Data
            let status: Int

            switch (method, path) {
            case ("GET", "/repos/fixture/managed-workspace"):
                data = Data(#"{"default_branch":"main"}"#.utf8)
                status = 200
            case ("GET", "/repos/fixture/managed-workspace/pulls"):
                data = Data("[]".utf8)
                status = 200
            case ("GET", let value) where value.hasSuffix("/check-runs"):
                data = Data(#"{"check_runs":[]}"#.utf8)
                status = 200
            case ("POST", "/repos/fixture/managed-workspace/pulls"),
                 ("GET", "/repos/fixture/managed-workspace/pulls/42"):
                data = pullResponse(
                    branch: branch,
                    revision: reportedRevision ?? revision,
                    state: state
                )
                status = method == "POST" ? 201 : 200
            default:
                data = Data(#"{"message":"missing fixture"}"#.utf8)
                status = 404
            }

            return (
                data,
                HTTPURLResponse(
                    url: request.url ?? URL(fileURLWithPath: "/"),
                    statusCode: status,
                    httpVersion: nil,
                    headerFields: nil
                )!
            )
        }
    }

    private static func pullResponse(
        branch: String,
        revision: String,
        state: String
    ) -> Data {
        Data("""
        {
          "number": 42,
          "title": "Fixture agent change",
          "body": "Deterministic managed-workspace fixture",
          "html_url": "https://github.com/fixture/managed-workspace/pull/42",
          "state": "\(state)",
          "draft": true,
          "merged_at": null,
          "base": {"ref":"main","sha":"base"},
          "head": {"ref":"\(branch)","sha":"\(revision)"},
          "requested_reviewers": []
        }
        """.utf8)
    }

    @MainActor
    private func waitForMainRunLoop(
        timeout: TimeInterval,
        condition: () -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.main.run(until: min(deadline, Date().addingTimeInterval(0.02)))
        }
        return condition()
    }
}

private struct PublishedManagedWorkspaceFixture {
    let repository: ManagedWorkspaceScenarioRepository
    let sessionID: SessionID
    let workspace: ManagedWorkspace
    let branch: String
    let finalCommit: String

    func github(state: String, reportedRevision: String? = nil) -> GitHubPullRequestClient {
        ManagedWorkspaceLifecycleE2ETests.github(
            branch: branch,
            revision: finalCommit,
            state: state,
            reportedRevision: reportedRevision
        )
    }
}

private final class ManagedWorkspaceScenarioRepository {
    static let remoteIdentity = "git@github.com:fixture/managed-workspace.git"

    let container: URL
    let source: URL
    let project: URL
    let workspaces: URL
    let remote: URL

    init(
        withRemote: Bool = false,
        remoteIdentity: String = ManagedWorkspaceScenarioRepository.remoteIdentity
    ) throws {
        container = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ThreadingManagedLifecycle-\(UUID().uuidString)",
            isDirectory: true
        )
        source = container.appendingPathComponent("source", isDirectory: true)
        project = source.appendingPathComponent("Package", isDirectory: true)
        workspaces = container.appendingPathComponent("workspaces", isDirectory: true)
        remote = container.appendingPathComponent("remote.git", isDirectory: true)

        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        _ = try GitProcess.run(["init", "--quiet", "--initial-branch=main"], in: source)
        _ = try GitProcess.run(["config", "user.email", "fixture-agent@invalid.example"], in: source)
        _ = try GitProcess.run(["config", "user.name", "Threading Fixture Agent"], in: source)
        _ = try GitProcess.run(["config", "commit.gpgsign", "false"], in: source)
        let emptyHooks = container.appendingPathComponent("empty-hooks", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyHooks, withIntermediateDirectories: true)
        _ = try GitProcess.run(["config", "core.hooksPath", emptyHooks.path], in: source)
        try "seed\n".write(
            to: project.appendingPathComponent("seed.txt"),
            atomically: true,
            encoding: .utf8
        )
        _ = try GitProcess.run(["add", "Package/seed.txt"], in: source)
        _ = try GitProcess.run(["commit", "--quiet", "--message", "Seed fixture"], in: source)

        if withRemote {
            _ = try GitProcess.run(["init", "--quiet", "--bare", remote.path], in: container)
            _ = try GitProcess.run(["remote", "add", "origin", remoteIdentity], in: source)
            _ = try GitProcess.run([
                "config",
                "url.\(remote.absoluteString).insteadOf",
                remoteIdentity
            ], in: source)
            _ = try GitProcess.run(["push", "--quiet", "-u", "origin", "main"], in: source)
        }
    }

    func provision(
        sessionID: SessionID,
        plan: ManagedWorkspacePlan = ManagedWorkspacePlan(),
        title: String? = nil
    ) throws -> ManagedWorkspace {
        try ManagedGitWorkspace.provision(
            sessionID: sessionID,
            from: Project(name: "Fixture Package", folderURL: project),
            plan: plan,
            title: title,
            placement: .inside(workspaces)
        )
    }

    @discardableResult
    func output(_ arguments: String..., in directory: URL? = nil) throws -> String {
        GitDiffParser.decode(try GitProcess.run(arguments, in: directory ?? source))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func remoteRevision(of branch: String) async throws -> String? {
        try await ChangeRequestGit.remoteRevision(of: branch, in: source)
    }

    func remove() {
        try? FileManager.default.removeItem(at: container)
    }
}

private enum ManagedWorkspaceFixtureAgent {
    enum Scenario {
        case commit
        case leaveDirty
    }

    struct Result {
        let output: [String]
    }

    static let changeContents = "change written by deterministic fixture agent"

    /// A fake agent process, not a fake app bridge. Its only special treatment is how its
    /// executable is chosen; every callback it makes uses the same HTTP endpoints as a real CLI.
    static func launchPlan(
        in directory: URL,
        endpoint: String,
        lifecycleBase: String,
        responseURL: URL
    ) -> AgentLaunchPlan {
        let turnStarted = lifecycleBase
            + "?\(MCPDefaults.lifecycleEventParameter)=\(HookLifecycleEvent.turnStarted.rawValue)"
        let turnFinished = lifecycleBase
            + "?\(MCPDefaults.lifecycleEventParameter)=\(HookLifecycleEvent.turnFinished.rawValue)"
        // The duplicate Stop pins retry convergence too: the first one must publish `after`;
        // the second lets the activity ledger recognize the standing work as carried over and
        // release the archive scheduler without moving that already-complete checkpoint.
        let script = """
        set -eu
        cd \(shellQuoted(directory.path))
        /usr/bin/curl --fail --silent --show-error --request POST \\
          --header 'Content-Type: application/json' --data '{"turn_id":"fixture-turn"}' \\
          \(shellQuoted(turnStarted)) >/dev/null
        printf '%s\\n' 'fixture-agent: started'
        printf '%s\\n' \(shellQuoted(changeContents)) > agent-change.txt
        git add -- agent-change.txt
        git -c commit.gpgsign=false commit --quiet --message 'Fixture agent change'
        printf '%s\\n' 'fixture-agent: committed'
        /usr/bin/curl --fail --silent --show-error --request POST \\
          --header 'Content-Type: application/json' \\
          --data '{"jsonrpc":"2.0","id":"fixture-archive","method":"tools/call","params":{"name":"archive_session","arguments":{"reason":"fixture committed its managed change"}}}' \\
          \(shellQuoted(endpoint)) > \(shellQuoted(responseURL.path))
        printf '%s\\n' 'fixture-agent: archive_session returned'
        printf '%s\\n' 'fixture-agent: final reply complete'
        /usr/bin/curl --fail --silent --show-error --request POST \\
          --header 'Content-Type: application/json' --data '{"turn_id":"fixture-turn","background_tasks":[{"id":"fixture-background","type":"shell","status":"running"}]}' \\
          \(shellQuoted(turnFinished)) >/dev/null
        /usr/bin/curl --fail --silent --show-error --request POST \\
          --header 'Content-Type: application/json' --data '{"turn_id":"fixture-turn","background_tasks":[{"id":"fixture-background","type":"shell","status":"running"}]}' \\
          \(shellQuoted(turnFinished)) >/dev/null
        /bin/sleep 30
        """
        return AgentLaunchPlan(
            executable: "/bin/sh",
            arguments: ["-c", script],
            resumeState: .unavailable
        )
    }

    static func run(_ scenario: Scenario, in directory: URL) throws -> Result {
        let script: String
        switch scenario {
        case .commit:
            script = """
            set -eu
            printf '%s\\n' 'fixture-agent: started'
            printf '%s\\n' "$THREADING_FIXTURE_CHANGE" > agent-change.txt
            git add -- agent-change.txt
            git -c commit.gpgsign=false commit --quiet --message 'Fixture agent change'
            printf '%s\\n' 'fixture-agent: committed'
            printf '%s\\n' 'fixture-agent: archive_session'
            """
        case .leaveDirty:
            script = """
            set -eu
            printf '%s\\n' 'fixture-agent: started'
            printf '%s\\n' "$THREADING_FIXTURE_CHANGE" > agent-change.txt
            printf '%s\\n' 'fixture-agent: left dirty'
            printf '%s\\n' 'fixture-agent: archive_session'
            """
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        environment["THREADING_FIXTURE_CHANGE"] = changeContents
        process.environment = environment

        let standardOutput = Pipe()
        let standardError = Pipe()
        process.standardOutput = standardOutput
        process.standardError = standardError
        try process.run()
        let outputData = standardOutput.fileHandleForReading.readDataToEndOfFile()
        let errorData = standardError.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            throw FixtureAgentFailure.failed(
                String(decoding: errorData, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        let output = String(decoding: outputData, as: UTF8.self)
            .split(separator: "\n")
            .map(String.init)
        return Result(output: output)
    }

    enum FixtureAgentFailure: LocalizedError {
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .failed(let message): message.isEmpty ? "Fixture agent failed." : message
            }
        }
    }

    private static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}

private extension ManagedWorkspace {
    var executionURL: URL {
        URL(fileURLWithPath: executionPath, isDirectory: true)
    }

    var worktreeURL: URL {
        URL(fileURLWithPath: worktreeRoot, isDirectory: true)
    }
}
