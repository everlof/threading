import XCTest
@testable import Threading

@MainActor
final class ViewedImageAttachmentTests: HostedStoreTestCase {
    private var root: URL!
    private var payloads: [SessionID: String] = [:]
    private var allowsOutside = false

    override func setUp() async throws {
        try await super.setUp()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("viewed-image-attachments-\(UUID())")
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        root = directory
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
    }

    private func store() -> SessionAttachmentStore {
        SessionAttachmentStore(
            loadPayload: { [weak self] in self?.payloads[$0] },
            savePayload: { [weak self] in self?.payloads[$1] = $0 },
            copiesDirectory: { [root] in root!.appendingPathComponent("custody") },
            referenceRoot: { [root] _ in root },
            allowsFilesOutsideProject: { [weak self] in self?.allowsOutside ?? false }
        )
    }

    private func file(_ path: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("image fixture".utf8).write(to: url)
        return url
    }

    private func quoted(_ text: String) throws -> String {
        String(decoding: try JSONEncoder().encode(text), as: UTF8.self)
    }

    private func wrapper(_ source: String) -> [String: Any] {
        ["type": "response_item", "payload": ["type": "custom_tool_call",
         "name": "exec", "call_id": "images", "input": source]]
    }

    private func viewedImage(_ path: String) -> [String: Any] {
        ["type": "event_msg", "payload": ["type": "item_completed",
         "item": ["type": "ImageView", "id": UUID().uuidString, "path": path]]]
    }

    private func transcript(_ records: [[String: Any]]) throws -> URL {
        let url = root.appendingPathComponent("rollout.jsonl")
        var data = Data()
        for record in records {
            data.append(try JSONSerialization.data(withJSONObject: record))
            data.append(10)
        }
        try data.write(to: url)
        return url
    }

    private func eventually(_ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(3)
        while !predicate(), Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(predicate())
    }

    func testTerminalObserverRecordsBothImagesFromAParallelWrapperAndDeduplicatesRetries() async throws {
        let light = try file("build/screenshots/android-form-empty-sv-light.png")
        let dark = try file("build/screenshots/android-form-table-sv-dark.png")
        _ = try file("old-turn.png")
        let source = """
        const r=await Promise.allSettled([
        tools.view_image({path:\(try quoted(light.path))}),
        tools.view_image({path:\(try quoted(dark.path))})
        ]);for(const x of r){if(x.status==="fulfilled") image(x.value.image_url);}
        """
        let url = try transcript([
            wrapper(#"await tools.view_image({path:"old-turn.png"})"#),
            viewedImage("old-turn.png"),
            ["type": "event_msg", "payload": ["type": "item_completed", "item": [
                "type": "UserMessage", "content": [["type": "text", "text": "inspect"]]
            ]]],
            wrapper(source), viewedImage(light.path), viewedImage(dark.path)
        ])
        let session = SessionID()
        let store = store()
        let observer = TerminalTranscriptAttachmentObserver(
            sessionID: session, kind: .codex, projectRoot: { self.root },
            currentDirectory: { nil }, transcriptURL: { url }, store: store
        )
        defer { observer.invalidate() }
        observer.noteTurnFinished()
        try await eventually { store.attachments(for: session).count == 2 }
        let rows = store.attachments(for: session)
        XCTAssertEqual(Set(rows.map(\.url)), Set([light, dark]))
        observer.noteTurnFinished()
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(store.attachments(for: session).map(\.id), rows.map(\.id))
    }

    func testDirectAndCompletedReadsKeepLiteralPathsAndExcludeIncidentalContent() async throws {
        let direct = try file("screenshots/quote\" percent% space.png")
        let wrapped = try file("screenshots/wrapped.png")
        let ignored = try file("ignored.png")
        let arguments = try quoted(direct.path)
        let url = try transcript([
            ["type": "response_item", "payload": ["type": "function_call", "call_id": "direct",
             "name": "view_image", "arguments": "{\"local_path\":\(arguments)}"]],
            wrapper("""
                text(await tools.exec_command({cmd:"echo ignored.png"}));
                await tools.view_image({path:dangerous()});
                await tools.view_image({path:resolvedPath});
                """),
            viewedImage(wrapped.path),
            ["type": "response_item", "payload": ["type": "function_call_output", "call_id": "direct",
             "output": ignored.path]],
            ["type": "event_msg", "payload": ["type": "agent_reasoning", "text": ignored.path]]
        ])
        let prepared = await AttachmentDetectionWorker().transcriptReferences(
            at: url, lookup: nil, kind: .codex, isChild: false, lastAssistantMessage: nil,
            projectRoot: root, currentDirectory: nil
        )
        XCTAssertEqual(Set(prepared.resolution.insideProject), Set([direct, wrapped]))
    }

    func testRunningTerminalDiscoversViewedImagesBeforeTheTurnFinishes() async throws {
        let first = try file("dist/film/review-v2/pointer-motion.jpg")
        let second = try file("dist/film/review-v2/checkout-end.png")
        let url = try transcript([
            ["type": "event_msg", "payload": ["type": "task_started", "turn_id": "active"]],
            viewedImage(first.absoluteString)
        ])
        let project = try XCTUnwrap(ProjectStore.shared.addProject(folderURL: root))
        let session = try XCTUnwrap(ProjectStore.shared.addSession(to: project.id, kind: .codex))
        _ = ProjectStore.shared.update(sessionID: session.id) { $0.backgroundHost = false }
        let controller = AgentSessionViewController(agentSession: session, launchPlanProvider: { _, _, _ in
            AgentLaunchPlan(executable: "/bin/cat", arguments: [], resumeState: .unavailable)
        })
        controller.view.frame = NSRect(x: 0, y: 0, width: 640, height: 400)
        controller.view.layoutSubtreeIfNeeded()
        controller.launch()
        defer { controller.terminate() }
        try await eventually { controller.isRunning }
        controller.activityTracker.noteTurnStarted(turnID: "active")
        let adoptionStarted = Date()
        controller.adoptCodexTranscriptURL(url)

        let store = SessionAttachmentStore.shared
        try await eventually { store.attachments(for: session.id).contains { $0.url == first } }
        let adoptionMilliseconds = Date().timeIntervalSince(adoptionStarted) * 1_000
        let firstRow = try XCTUnwrap(store.attachments(for: session.id).first)

        // The existing file watcher must wake attachment discovery even with no PTY output,
        // Stop hook or task_complete. Codex writes file URLs in actual ImageView records.
        let appendStarted = Date()
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: JSONSerialization.data(withJSONObject: viewedImage(second.absoluteString)))
        try handle.write(contentsOf: Data([10]))
        try handle.close()
        try await eventually { store.attachments(for: session.id).count == 2 }
        XCTAssertTrue(controller.runtimeSnapshot.hasOpenTurn)
        XCTAssertEqual(store.attachments(for: session.id).first { $0.url == first }?.id, firstRow.id)
        XCTAssertEqual(Set(store.attachments(for: session.id).map(\.url)), Set([first, second]))
        print("THREADING_PERF live-viewed-image-terminal initial_ms=\(adoptionMilliseconds) append_ms=\(Date().timeIntervalSince(appendStarted) * 1_000)")
    }

    func testTranscriptGrowthUsesFreshMetadataEvenWhenTheURLHasCachedResourceValues() async throws {
        let first = try file("screenshots/first.png")
        let second = try file("screenshots/second.png")
        let url = try transcript([viewedImage(first.absoluteString)])
        _ = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let worker = AttachmentDetectionWorker()
        let before = await worker.transcriptReferences(
            at: url, lookup: nil, kind: .codex, isChild: false, lastAssistantMessage: nil,
            projectRoot: root, currentDirectory: nil
        )
        _ = try transcript([viewedImage(first.absoluteString), viewedImage(second.absoluteString)])
        let after = await worker.transcriptReferences(
            at: url, lookup: nil, kind: .codex, isChild: false, lastAssistantMessage: nil,
            projectRoot: root, currentDirectory: nil, previousSignature: before.signature
        )
        XCTAssertTrue(after.didReadTranscript)
        XCTAssertGreaterThan(try XCTUnwrap(after.signature).size, try XCTUnwrap(before.signature).size)
        XCTAssertEqual(Set(after.resolution.insideProject), Set([first, second]))
    }

    func testLiveTranscriptBurstKeepsTheNewestImageAndDeduplicatesEarlierReads() async throws {
        let first = try file("screenshots/first.png")
        let last = try file("screenshots/last.png")
        let url = try transcript([viewedImage(first.absoluteString)])
        let session = SessionID()
        let store = store()
        var transcriptRequests = 0
        let observer = TerminalTranscriptAttachmentObserver(
            sessionID: session, kind: .codex, projectRoot: { self.root },
            currentDirectory: { nil }, transcriptURL: {
                transcriptRequests += 1
                return url
            }, store: store
        )
        defer { observer.invalidate() }
        observer.noteTranscriptChanged()
        try await eventually { store.attachments(for: session).count == 1 }
        let firstRow = try XCTUnwrap(store.attachments(for: session).first)

        let count = 4_096
        let started = Date()
        for _ in 0..<count { observer.noteTranscriptChanged() }
        let schedulingMilliseconds = Date().timeIntervalSince(started) * 1_000
        _ = try transcript([viewedImage(first.absoluteString), viewedImage(last.absoluteString)])
        observer.noteTranscriptChanged()
        try await eventually { store.attachments(for: session).count == 2 }
        XCTAssertEqual(store.attachments(for: session).first { $0.url == first }?.id, firstRow.id)
        XCTAssertEqual(Set(store.attachments(for: session).map(\.url)), Set([first, last]))
        XCTAssertEqual(transcriptRequests, 2, "A burst must share one source lookup and read request")
        print("THREADING_PERF live-viewed-images events=\(count) requests=\(transcriptRequests) scheduling_ms=\(schedulingMilliseconds) discovery_ms=\(Date().timeIntervalSince(started) * 1_000)")

        _ = try transcript([
            ["type": "event_msg", "payload": ["type": "user_message", "message": "view again"]],
            viewedImage(first.absoluteString)
        ])
        observer.noteTurnStarted()
        try await eventually {
            guard let row = store.attachments(for: session).first(where: { $0.url == first }) else {
                return false
            }
            return row.referencedAt > firstRow.referencedAt
        }
        XCTAssertEqual(store.attachments(for: session).first?.id, firstRow.id)
    }

    func testCompletedNativeImageViewUsesTheSharedAdmissionPath() async throws {
        let image = try file("screenshots/native image.png")
        let item: [String: Any] = ["type": "imageView", "id": "view-1", "path": image.path]
        XCTAssertTrue(CodexAppServerEvent.streamEvents(method: "item/started",
            parameters: ["item": item]).isEmpty)
        let events = CodexAppServerEvent.streamEvents(method: "item/completed",
            parameters: ["item": item])
        let session = SessionID()
        let store = store()
        for event in events {
            await AttachmentDetection.record(texts: AttachmentDetection.assistantTexts(in: event),
                sessionID: session, projectRoot: root, store: store, shouldAdmit: { true })
        }
        XCTAssertEqual(store.attachments(for: session).map(\.url), [image])
        guard case .toolResults(let results) = events.last else {
            return XCTFail("The native read row must finish rather than remain running")
        }
        XCTAssertEqual(results.first?.toolUseID, "view-1")
        XCTAssertEqual(results.first?.isError, false)
    }

    func testImageReadsRespectDetectionAndOutsideProjectScope() async throws {
        let image = try file("outside/render.png")
        let project = root.appendingPathComponent("checkout")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let event = StreamEvent.assistantMessage(blocks: [
            .toolUse(id: "view", tool: .read, input: ["path": .string(image.path)])
        ])
        let texts = AttachmentDetection.assistantTexts(in: event)
        let session = SessionID()
        let store = store()
        await AttachmentDetection.record(texts: texts, sessionID: session, projectRoot: project,
                                         store: store, shouldAdmit: { false })
        XCTAssertTrue(store.withheldReferences(for: session).isEmpty)
        await AttachmentDetection.record(texts: texts, sessionID: session, projectRoot: project,
                                         store: store, shouldAdmit: { true })
        XCTAssertTrue(store.attachments(for: session).isEmpty)
        XCTAssertEqual(store.withheldReferences(for: session).count, 1)
        allowsOutside = true
        _ = await store.admitWithheldFilesOutsideProjectAsync(for: session)
        let row = try XCTUnwrap(store.attachments(for: session).first)
        XCTAssertTrue(row.isOutsideProject)
        XCTAssertNotEqual(row.url, image)
        XCTAssertEqual(try Data(contentsOf: row.url), try Data(contentsOf: image))
    }

    func testOtherToolInputsAndNonImageReadsStayExcluded() {
        for tool in [ToolIdentity.bash, .write, .mcp("mcp__files__read")] {
            XCTAssertTrue(AttachmentDetection.assistantTexts(in: .assistantMessage(blocks: [
                .toolUse(id: "other", tool: tool, input: ["path": .string("incidental.png")])
            ])).isEmpty)
        }
        for path in ["data.json", "report.pdf", "source.swift", "", "bad\0.png",
                     String(repeating: "x", count: 4_096) + ".png"] {
            XCTAssertTrue(AttachmentDetection.assistantTexts(in: .assistantMessage(blocks: [
                .toolUse(id: "read", tool: .read, input: ["path": .string(path)])
            ])).isEmpty)
        }
    }

    func testViewedImageRecoveryStaysWithinTheTranscriptTailBudget() async throws {
        let count = 4_096
        let scanBytes = 8 * 1024
        let url = try transcript((0..<count).map { viewedImage("screen-\($0).png") })
        let started = Date()
        let texts = await Task.detached {
            TranscriptReplay.latestAssistantTexts(at: url, kind: .codex,
                scanLimit: scanBytes)
        }.value
        XCTAssertFalse(texts.isEmpty)
        XCTAssertLessThan(texts.count, count)
        XCTAssertFalse(texts.contains("screen-0.png"))
        XCTAssertEqual(texts.last, "screen-\(count - 1).png")
        print("THREADING_PERF viewed-image-recovery records=\(count) scan_bytes=\(scanBytes) references=\(texts.count) scan_ms=\(Date().timeIntervalSince(started) * 1_000)")
    }
}
