import AppKit
import XCTest
@testable import Threading

/// A working turn drawn the way a long agent run actually arrives: a sentence of narration, a run
/// of calls, a thought, another sentence, at every pane width the three-pane window can give it.
///
/// `ConversationRenderTests` draws recorded fixtures, and their turns have settled, so they fold
/// into one line and never show this shape. It is the shape a reader spends a run looking at.
@MainActor
final class ConversationWorkingTurnRenderTests: XCTestCase {

    // MARK: - Fixture

    private static let widths: [CGFloat] = [480, 720, 1000, 1418, 1800, 2300]
    private static let viewportHeight: CGFloat = 1000

    private static func call(_ id: String, _ tool: ToolIdentity, _ subject: String) -> ContentBlock {
        let key: String
        switch tool {
        case .bash: key = "command"
        case .grep, .glob: key = "pattern"
        default: key = "file_path"
        }
        return .toolUse(id: id, tool: tool, input: [key: .string(subject)])
    }

    /// The agent's next step: a sentence, then its calls. The fixture ends on a run of calls, and
    /// calls that follow it with nothing between join that run, so a test about a new run says
    /// something first, as an agent does.
    private static func nextStep(_ calls: ContentBlock...) -> StreamEvent {
        .assistantMessage(blocks: [ContentBlock.text("Nu kör jag kontrollerna.")] + calls)
    }

    private static func results(_ ids: [String]) -> StreamEvent {
        .toolResults(ids.map { ToolResult(toolUseID: $0, text: "line one\nline two\nline three", isError: false) })
    }

    private static var events: [StreamEvent] {
        var events: [StreamEvent] = [
            .userMessage("Kan du kolla hur HCH-summan hanteras när labbet saknar en kongener?"),
            .assistantMessage(blocks: [
                call("s1", .read, "crates/sonda-core/src/xylene_sum.rs"),
                call("s2", .grep, "hch_sum"),
                .text(
                    "Summan räknas som ofullständig när en kongener saknas, och kontrollen hamnar "
                        + "i granskning snarare än klarering.\n\n"
                        + "- Bevisen ligger i `aggregate_synthesis_rejections`\n"
                        + "- Kundtexten finns redan i `i18n.rs`"
                )
            ]),
            .toolResults([
                ToolResult(toolUseID: "s1", text: "48 lines", isError: false),
                ToolResult(toolUseID: "s2", text: "12 matches", isError: false)
            ]),
            .turnFinished(text: nil, outcome: .completed, metrics: TurnMetrics(duration: 42)),
            .userMessage(
                "Implementera SONDA-746: en ofullständig HCH-summa ska ge granskning med varning, "
                    + "inte klarering. Läs ärendet och skriv den källbaserade granskningen först."
            )
        ]
        let narration: [(String?, [(ToolIdentity, String)], String?)] = [
            (
                "Nu spårar jag hur `aggregate_synthesis_rejections` och intervallbevisen används i "
                    + "screeningexekveringen.",
                [
                    (.bash, "cd /Users/david/repo/sonda-746 && wc -l crates/sonda-core/src/xylene_sum.rs"),
                    (.read, "crates/sonda-core/src/screening.rs"),
                    (.read, "crates/sonda-core/src/pop_hch_sum.rs"),
                    (.grep, "aggregate_synthesis_rejections")
                ],
                nil
            ),
            (
                "Infrastrukturen finns: avvisningar i `aggregate_synthesis_rejections` blir redan "
                    + "granskningskontroller i POP-screeningen. Nu kollar jag var HCH förekommer i "
                    + "regler och register.",
                [
                    (.grep, "hch_sum"),
                    (.read, "docs/regulatory-playbooks/pop-annex-iv.md"),
                    (.bash, "sed -n 30,160p docs/regulatory-playbooks/pop-annex-iv.md")
                ],
                "Snapshot-kontraktet validerar redan `Derived`-bevis generiskt, så HCH kräver ingen "
                    + "formändring om det använder befintliga varianter. Nu kollar jag korpusverktygen "
                    + "och vad labben faktiskt redovisar för HCH."
            ),
            (
                nil,
                [
                    (.bash, "cargo run -p corpus-tools -- labs --analyte hch"),
                    (.read, "crates/corpus-tools/src/labs.rs")
                ],
                "5 jordrapporter har full HCH-uppsättning utan labbsumma, och 56 har både PCB-7 och "
                    + "alla sju kongener, så SONDA-745 berör många prov. Nu läser jag "
                    + "`screening_result` för att se hur osäkra och enhetslösa kontroller slutbehandlas."
            ),
            (
                "Jag kontrollerar vilka regelfamiljer som riktar sig mot `hch_sum` (utöver POP), "
                    + "eftersom bevis och avvisningar också läses av tröskelvägen.",
                [
                    (.read, "crates/sonda-core/src/screening_result.rs"),
                    (.edit, "docs/reviews/SONDA-746.md")
                ],
                nil
            ),
            (
                "Nu skriver jag den källbaserade granskningen för SONDA-746 innan implementationen, "
                    + "enligt `_CHANGE-REVIEW.md`.",
                [(.bash, "cargo test -p sonda-core hch")],
                nil
            ),
            (
                "SONDA-745 berör HP-motorn (`clp/component_sum_proxy.rs`, troligen `clp/speciation.rs`, "
                    + "där SONDA-644 arbetar). Jag läser hur PCB-7-proxyn tillämpas idag.",
                [
                    (.read, "clp/component_sum_proxy.rs"),
                    (.read, "clp/speciation.rs"),
                    (.grep, "pcb_7_proxy")
                ],
                nil
            )
        ]
        for (step, (say, tools, thought)) in narration.enumerated() {
            let ids = tools.indices.map { "w\(step)-\($0)" }
            var blocks: [ContentBlock] = []
            if let say { blocks.append(.text(say)) }
            for (id, tool) in zip(ids, tools) { blocks.append(call(id, tool.0, tool.1)) }
            events.append(.assistantMessage(blocks: blocks))
            events.append(results(ids))
            if let thought { events.append(.assistantMessage(blocks: [.thinking(thought)])) }
        }
        return events
    }

    // MARK: - Render

    private func livePane(width: CGFloat) -> (ConversationViewController, NSView) {
        let controller = requireConversationViewController(
            agentSession: AgentSession(kind: .claude, title: "Look", usesNativeUI: true),
            project: Project(
                name: "Look",
                folderURL: URL(fileURLWithPath: NSTemporaryDirectory())
            ),
            customizationLookup: { _ in .empty }
        )
        _ = controller.view
        let host = NSView(frame: NSRect(x: 0, y: 0, width: width, height: Self.viewportHeight))
        host.addSubview(controller.view)
        controller.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            host.widthAnchor.constraint(equalToConstant: width),
            host.heightAnchor.constraint(equalToConstant: Self.viewportHeight),
            controller.view.topAnchor.constraint(equalTo: host.topAnchor),
            controller.view.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            controller.view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            controller.view.trailingAnchor.constraint(equalTo: host.trailingAnchor)
        ])
        for event in Self.events {
            for change in controller.timeline.apply(event) { controller.apply(change) }
        }
        host.layoutSubtreeIfNeeded()
        return (controller, host)
    }

    func testRendersAWorkingTurnAtEveryPaneWidth() throws {
        let environment = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"]
        let directory = URL(fileURLWithPath: environment ?? NSTemporaryDirectory())
            .appendingPathComponent("working-turn", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let previousTheme = AppThemePalette.current
        let previousTerminalTheme = ThemeAssignments.defaultTheme
        let previousAppearance = NSApp.appearance
        let previousBackdrop = WindowBackdrop.ground
        defer {
            AppThemePalette.set(previousTheme)
            ThemeAssignments.setDefaultTheme(previousTerminalTheme)
            NSApp.appearance = previousAppearance
            WindowBackdrop.set(previousBackdrop)
        }

        for (name, appearanceName) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
            NSApp.appearance = appearance
            AppThemePalette.set(AppThemeStyles.threading)
            let terminal = AppThemeStyles.threading.terminalPalette(for: appearance)
            ThemeAssignments.setDefaultTheme(terminal)
            WindowBackdrop.set(.terminal(terminal.background))

            for width in Self.widths {
                var data: Data?
                appearance.performAsCurrentDrawingAppearance {
                    let (controller, host) = livePane(width: width)
                    host.appearance = appearance
                    AppThemeRefresh.repaint(host)
                    let clip = controller.scrollView.contentView
                    let overflow = max(
                        0,
                        (clip.documentView?.bounds.height ?? 0) - controller.scrollView.contentSize.height
                    )
                    clip.setBoundsOrigin(NSPoint(x: 0, y: overflow))
                    controller.scrollView.reflectScrolledClipView(clip)
                    host.layoutSubtreeIfNeeded()
                    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                    host.wantsLayer = true
                    host.layer?.backgroundColor = terminal.background.cgColor
                    host.cacheDisplay(in: host.bounds, to: rep)
                    data = rep.representation(using: .png, properties: [:])
                }
                try XCTUnwrap(data, "the pane drew nothing at \(Int(width))pt").write(
                    to: directory.appendingPathComponent("turn-\(Int(width))-\(name).png")
                )
            }
        }
        print("Rendered working turns to \(directory.path)")
    }

    /// The same pane with its disclosures opened and a failure in a run, which are the states a
    /// resting image cannot show: nested rows on their rule, the open chevron, the failure count.
    func testRendersOpenedWork() throws {
        let environment = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"]
        let directory = URL(fileURLWithPath: environment ?? NSTemporaryDirectory())
            .appendingPathComponent("working-turn", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        for width in [CGFloat(480), 1000] {
            let (controller, host) = livePane(width: width)
            let runs = controller.presentationItems.compactMap { item -> [Int]? in
                guard case .toolFold(let indices) = item.content else { return nil }
                return indices
            }
            let run = try XCTUnwrap(runs.dropFirst().first)
            controller.scrollToTimelineRow(run[0], animated: false)
            let row = try XCTUnwrap(controller.presentationRow(forTimelineIndex: run[0]))
            let cell = try XCTUnwrap(controller.tableView.view(atColumn: 0, row: row, makeIfNecessary: true))
            let tool = try XCTUnwrap(Self.toolView(in: cell))
            tool.setExpanded(true)
            host.layoutSubtreeIfNeeded()

            // The pointer over one reply and one bubble, so their floating actions are drawn too.
            let event = try XCTUnwrap(NSEvent.enterExitEvent(
                with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
            ))
            for row in 0..<controller.tableView.numberOfRows {
                guard let cell = controller.tableView.view(atColumn: 0, row: row, makeIfNecessary: false),
                      let message = cell.subviews.first as? ConversationMessageContextView else { continue }
                message.mouseEntered(with: event)
            }
            host.layoutSubtreeIfNeeded()

            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.wantsLayer = true
            host.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
            host.cacheDisplay(in: host.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(
                to: directory.appendingPathComponent("opened-\(Int(width)).png")
            )
        }
    }

    // MARK: - Assertions

    func testAColumnGrowsWithARoomyPaneAndStopsAtItsCeiling() {
        let base = Design.Chat.columnWidth
        let ceiling = (base * Design.Chat.columnGrowth).rounded()

        XCTAssertEqual(Design.Chat.columnWidth(inPane: 480), base, "a narrow pane keeps the base cap")
        XCTAssertEqual(Design.Chat.columnWidth(inPane: 1000), base)
        XCTAssertGreaterThan(Design.Chat.columnWidth(inPane: 1400), base)
        XCTAssertLessThan(Design.Chat.columnWidth(inPane: 1400), ceiling)
        XCTAssertEqual(Design.Chat.columnWidth(inPane: 2300), ceiling, "prose has a longest line")
        XCTAssertEqual(Design.Chat.columnWidth(inPane: 6000), ceiling)

        var previous: CGFloat = 0
        for pane in stride(from: CGFloat(300), through: 3000, by: 7) {
            let column = Design.Chat.columnWidth(inPane: pane)
            XCTAssertGreaterThanOrEqual(column, previous, "the column shrank as \(pane)pt grew")
            previous = column
        }
    }

    func testRowsAndReplyBoxTakeTheColumnThePaneGives() throws {
        for width in [CGFloat(480), 1000, 1418, 2300] {
            let (controller, _) = livePane(width: width)
            let measure = Design.Chat.columnWidth(inPane: width)
            let column = min(measure, width - Design.Chat.columnMargin * 2)

            var prose: NSRect?
            for row in 0..<controller.tableView.numberOfRows {
                guard case .timeline(let index) = controller.presentationItems[row].content,
                      case .assistant = controller.timeline.rows[index],
                      let cell = controller.tableView.view(atColumn: 0, row: row, makeIfNecessary: true),
                      let content = cell.subviews.first else { continue }
                prose = content.convert(content.bounds, to: controller.view)
                break
            }
            XCTAssertEqual(try XCTUnwrap(prose).width, column, accuracy: 1, "at \(Int(width))pt")
            XCTAssertEqual(
                ConversationPaneLayout.measuredComposerWidth(in: width),
                min(measure + Design.Spacing.inset * 2, width - Design.Spacing.inset * 2),
                accuracy: 0.5
            )
        }
    }

    func testAToolRunSaysWhatItDidInTheOrderItDidIt() {
        func call(_ id: String, _ tool: ToolIdentity, _ summary: String, failed: Bool = false)
            -> ConversationTimeline.ToolCall {
            var timeline = ConversationTimeline(sessionID: SessionID())
            let key = tool == .bash ? "command" : "file_path"
            _ = timeline.apply(.assistantMessage(blocks: [
                .toolUse(id: id, tool: tool, input: [key: .string(summary)])
            ]))
            if failed {
                _ = timeline.apply(.toolResults([ToolResult(toolUseID: id, text: "no", isError: true)]))
            }
            guard case .toolCall(let result) = timeline.rows[0] else {
                XCTFail("no call")
                fatalError("unreachable")
            }
            return result
        }

        let summary = ToolRunSummary(calls: [
            call("1", .bash, "swift build"),
            call("2", .read, "a.swift"),
            call("3", .read, "b.swift"),
            call("4", .read, "a.swift"),
            call("5", .grep, "needle")
        ])
        XCTAssertEqual(
            summary.text,
            "Ran 1 command, read 2 files, searched once",
            "ordered by first appearance, and a file read twice is one file"
        )
        XCTAssertNil(summary.attention)

        let failing = ToolRunSummary(calls: [
            call("1", .bash, "swift build", failed: true),
            call("2", .bash, "swift test")
        ])
        XCTAssertEqual(failing.text, "Ran 2 commands")
        XCTAssertEqual(failing.attention, "1 failed", "a fold is the only place a failure can show")
    }

    func testARunThatFailsAfterItsFoldWasDrawnSaysSo() throws {
        let (controller, _) = livePane(width: 1000)
        let events: [StreamEvent] = [
            .assistantMessage(blocks: [
                Self.call("late-1", .bash, "swift build"),
                Self.call("late-2", .bash, "swift test")
            ])
        ]
        for event in events {
            for change in controller.timeline.apply(event) { controller.apply(change) }
        }
        let foldRow = try XCTUnwrap(controller.presentationItems.lastIndex {
            if case .toolFold = $0.content { return true }
            return false
        })
        controller.view.layoutSubtreeIfNeeded()
        _ = controller.tableView.view(atColumn: 0, row: foldRow, makeIfNecessary: true)
        for change in controller.timeline.apply(.toolResults([
            ToolResult(toolUseID: "late-2", text: "boom", isError: true)
        ])) { controller.apply(change) }

        let cell = try XCTUnwrap(controller.tableView.view(atColumn: 0, row: foldRow, makeIfNecessary: true))
        XCTAssertTrue(
            Self.labels(in: cell).contains("1 failed"),
            "the fold still reads as clean: \(Self.labels(in: cell))"
        )
    }

    func testARunThatFailsWhileOpenStillSaysSoOnItsDisclosure() throws {
        let (controller, _) = livePane(width: 1000)
        for change in controller.timeline.apply(.assistantMessage(blocks: [
            Self.call("open-1", .bash, "swift build"),
            Self.call("open-2", .bash, "swift test"),
            Self.call("open-3", .bash, "swift run")
        ])) { controller.apply(change) }
        let run = try XCTUnwrap(controller.presentationItems.compactMap { item -> [Int]? in
            guard case .toolFold(let indices) = item.content else { return nil }
            return indices
        }.last)
        controller.scrollToTimelineRow(run[2], animated: false)
        controller.view.layoutSubtreeIfNeeded()

        for change in controller.timeline.apply(.toolResults([
            ToolResult(toolUseID: "open-3", text: "boom", isError: true)
        ])) { controller.apply(change) }

        let foldRow = try XCTUnwrap(controller.presentationItems.firstIndex {
            $0.id == .toolFold(firstIndex: run[0])
        })
        let cell = try XCTUnwrap(controller.tableView.view(atColumn: 0, row: foldRow, makeIfNecessary: true))
        XCTAssertTrue(
            Self.labels(in: cell).contains("1 failed"),
            "the open run's own rows stopped the walk short of its disclosure"
        )
    }

    // MARK: - Calls In Flight

    func testARunNamesTheNewestCallItIsStillWaitingOn() {
        let summary = ToolRunSummary(calls: [
            Self.toolCall("1", .bash, "swift build", answered: true),
            Self.toolCall("2", .read, "a.swift"),
            Self.toolCall("3", .bash, "swift test")
        ])
        XCTAssertEqual(
            summary.running,
            ToolRunSummary.Running(tool: .bash, subject: "swift test", alongside: 1),
            "the newest waiting call is what the agent is doing now; the other is beside it"
        )
        XCTAssertEqual(summary.text, "Ran 2 commands, read 1 file", "the summary still counts it")

        let settled = ToolRunSummary(calls: [
            Self.toolCall("1", .bash, "swift build", answered: true),
            Self.toolCall("2", .bash, "swift test", failed: true)
        ])
        XCTAssertNil(settled.running, "every call answered, so nothing is in flight")
    }

    /// The report: a working turn whose last row "isn't doing anything". The fold names the call
    /// in flight beside a turning spinner, follows each answer to the next call still out, and
    /// does all of it on the view already on screen — rebuilt, the spinner restarted at each call.
    func testALiveRunNamesItsCallInFlightAndFollowsEachAnswerInPlace() throws {
        let (controller, _) = livePane(width: 1000)
        controller.apply(.status(.working(word: "Testing")))
        for change in controller.timeline.apply(Self.nextStep(
            Self.call("live-1", .bash, "swift build"),
            Self.call("live-2", .bash, "swift test"),
            Self.call("live-3", .read, "Sources/App.swift")
        )) { controller.apply(change) }

        let (foldRow, cell, fold) = try tailFold(in: controller)
        let spinner = try XCTUnwrap(Self.firstDescendant(ThemedSpinner.self, in: fold))

        XCTAssertTrue(spinner.isAnimating, "a run with a call out is drawn working")
        XCTAssertTrue(Self.visibleLabels(in: fold).contains("Sources/App.swift"), "\(Self.visibleLabels(in: fold))")
        XCTAssertTrue(Self.visibleLabels(in: fold).contains("+2 more"), "\(Self.visibleLabels(in: fold))")

        func answer(_ id: String) {
            for change in controller.timeline.apply(.toolResults([
                ToolResult(toolUseID: id, text: "ok", isError: false)
            ])) { controller.apply(change) }
        }

        answer("live-3")
        XCTAssertTrue(Self.visibleLabels(in: fold).contains("swift test"), "it moved on to the newest call still out")
        XCTAssertTrue(Self.visibleLabels(in: fold).contains("+1 more"))
        XCTAssertTrue(spinner.isAnimating)

        answer("live-2")
        answer("live-1")
        XCTAssertFalse(spinner.isAnimating, "every call answered: nothing is running")
        XCTAssertEqual(Self.visibleLabels(in: fold), ["Ran 2 commands, read 1 file"])

        let after = try XCTUnwrap(controller.tableView.view(atColumn: 0, row: foldRow, makeIfNecessary: false))
        XCTAssertTrue(after === cell, "the row was rebuilt instead of told")
        XCTAssertTrue(Self.firstDescendant(TurnFoldView.self, in: after) === fold)
    }

    func testACallAddedToALiveRunIsNamedOnTheRowAlreadyShown() throws {
        let (controller, _) = livePane(width: 1000)
        controller.apply(.status(.working(word: "Testing")))
        for change in controller.timeline.apply(Self.nextStep(
            Self.call("grow-1", .bash, "swift build"),
            Self.call("grow-2", .bash, "swift test")
        )) { controller.apply(change) }
        let (foldRow, cell, fold) = try tailFold(in: controller)

        for change in controller.timeline.apply(.assistantMessage(blocks: [
            Self.call("grow-3", .grep, "needle")
        ])) { controller.apply(change) }

        XCTAssertTrue(
            controller.tableView.view(atColumn: 0, row: foldRow, makeIfNecessary: false) === cell,
            "extending the run rebuilt its row"
        )
        let words = Self.visibleLabels(in: fold)
        XCTAssertEqual(words.first, "Ran 2 commands, searched once", "\(words)")
        XCTAssertTrue(words.contains("needle"), "the call just started is the one named: \(words)")
    }

    /// A call also waits behind a permission prompt, or under an agent that exited mid-call. Only
    /// the conversation knows which, so nothing spins unless it says the agent is working.
    func testAWaitingCallSpinsOnlyWhileTheAgentIsWorking() throws {
        let (controller, _) = livePane(width: 1000)
        for change in controller.timeline.apply(Self.nextStep(
            Self.call("held-1", .bash, "swift build"),
            Self.call("held-2", .bash, "swift test")
        )) { controller.apply(change) }
        let (_, _, fold) = try tailFold(in: controller)
        XCTAssertNil(Self.firstDescendant(ThemedSpinner.self, in: fold), "no turn in flight, so no spinner is built")
        XCTAssertEqual(Self.visibleLabels(in: fold), ["Ran 2 commands"])

        controller.apply(.status(.working(word: "Testing")))
        let spinner = try XCTUnwrap(Self.firstDescendant(ThemedSpinner.self, in: fold))
        XCTAssertTrue(spinner.isAnimating, "the turn started: the row already on screen says so")
        XCTAssertTrue(Self.visibleLabels(in: fold).contains("swift test"))

        controller.apply(.status(.ended(code: 0)))
        XCTAssertFalse(spinner.isAnimating, "an agent that has exited is not running anything")
        XCTAssertEqual(Self.visibleLabels(in: fold), ["Ran 2 commands"])
    }

    func testALoneRunningCallTurnsASpinnerWhereItsWordWas() throws {
        let row = ToolCallView(tool: .bash, summary: "swift build")
        XCTAssertTrue(Self.visibleLabels(in: row).contains("running…"), "untold, a waiting call reads as before")
        XCTAssertNil(Self.firstDescendant(ThemedSpinner.self, in: row), "and builds no spinner")

        row.setRunning(true)
        let spinner = try XCTUnwrap(Self.firstDescendant(ThemedSpinner.self, in: row))
        XCTAssertTrue(spinner.isAnimating)
        XCTAssertFalse(Self.visibleLabels(in: row).contains("running…"), "the spinner stands where the word was")

        row.setRunning(false)
        XCTAssertFalse(spinner.isAnimating)
        XCTAssertTrue(Self.visibleLabels(in: row).contains("running…"), "held, it reads as waiting again")

        row.setRunning(true)
        row.setResult("one\ntwo", outcome: .succeeded)
        XCTAssertFalse(spinner.isAnimating, "an answer stops it")
        XCTAssertTrue(Self.visibleLabels(in: row).contains("2 lines"))
        row.setRunning(true)
        XCTAssertFalse(spinner.isAnimating, "an answered call never runs again")

        let edit = ToolCallView(
            tool: .edit,
            summary: "a.swift",
            diff: [DiffLine(kind: .added, text: "let x = 1")]
        )
        edit.setRunning(true)
        XCTAssertNil(Self.firstDescendant(ThemedSpinner.self, in: edit), "an edit keeps its +/− line")
    }

    func testTheConversationsLoneCallSpinsWithTheTurn() throws {
        let (controller, _) = livePane(width: 1000)
        controller.apply(.status(.working(word: "Testing")))
        for change in controller.timeline.apply(.assistantMessage(blocks: [
            .text("Building it now."),
            Self.call("solo-1", .bash, "xcodebuild -scheme Threading build")
        ])) { controller.apply(change) }
        let index = controller.timeline.rows.count - 1
        let row = try XCTUnwrap(controller.presentationRow(forTimelineIndex: index))
        controller.view.layoutSubtreeIfNeeded()
        let cell = try XCTUnwrap(controller.tableView.view(atColumn: 0, row: row, makeIfNecessary: true))
        let tool = try XCTUnwrap(Self.toolView(in: cell))
        let spinner = try XCTUnwrap(Self.firstDescendant(ThemedSpinner.self, in: tool))
        XCTAssertTrue(spinner.isAnimating)

        controller.apply(.status(.ready(model: nil, lastTurn: nil)))
        XCTAssertFalse(spinner.isAnimating, "the turn is over, whatever the call never said")
        XCTAssertTrue(Self.visibleLabels(in: tool).contains("running…"))
    }

    /// The live run drawn, light and dark, at a narrow and an ordinary pane — the state no settled
    /// fixture can show.
    func testRendersALiveRun() throws {
        let environment = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"]
        let directory = URL(fileURLWithPath: environment ?? NSTemporaryDirectory())
            .appendingPathComponent("working-turn", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let previousTheme = AppThemePalette.current
        let previousAppearance = NSApp.appearance
        defer {
            AppThemePalette.set(previousTheme)
            NSApp.appearance = previousAppearance
        }

        for (name, appearanceName) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
            NSApp.appearance = appearance
            AppThemePalette.set(AppThemeStyles.threading)
            for width in [CGFloat(480), 1000] {
                var data: Data?
                appearance.performAsCurrentDrawingAppearance {
                    let (controller, host) = livePane(width: width)
                    host.appearance = appearance
                    controller.apply(.status(.working(word: "Testing")))
                    for change in controller.timeline.apply(.assistantMessage(blocks: [
                        Self.call("render-1", .read, "crates/sonda-core/src/screening.rs"),
                        Self.call("render-2", .bash, "cargo test -p sonda-core hch -- --nocapture")
                    ])) { controller.apply(change) }
                    for change in controller.timeline.apply(.toolResults([
                        ToolResult(toolUseID: "render-1", text: "48 lines", isError: false)
                    ])) { controller.apply(change) }
                    AppThemeRefresh.repaint(host)
                    let clip = controller.scrollView.contentView
                    let overflow = max(
                        0,
                        (clip.documentView?.bounds.height ?? 0) - controller.scrollView.contentSize.height
                    )
                    clip.setBoundsOrigin(NSPoint(x: 0, y: overflow))
                    controller.scrollView.reflectScrolledClipView(clip)
                    host.layoutSubtreeIfNeeded()
                    host.wantsLayer = true
                    host.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
                    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds),
                          let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
                    host.cacheDisplay(in: host.bounds, to: rep)
                    // A spinner's ring is a shape layer, which `cacheDisplay` does not draw, so
                    // each visible one is laid over the picture where it stands.
                    for spinner in Self.descendants(ThemedSpinner.self, in: host)
                    where !spinner.isHiddenOrHasHiddenAncestor {
                        guard let layer = spinner.layer else { continue }
                        let frame = spinner.convert(spinner.bounds, to: host)
                        context.cgContext.saveGState()
                        context.cgContext.translateBy(x: frame.minX, y: frame.minY)
                        layer.render(in: context.cgContext)
                        context.cgContext.restoreGState()
                    }
                    data = rep.representation(using: .png, properties: [:])
                }
                try XCTUnwrap(data, "the pane drew nothing at \(Int(width))pt").write(
                    to: directory.appendingPathComponent("live-run-\(Int(width))-\(name).png")
                )
            }
        }
        print("Rendered live runs to \(directory.path)")
    }

    func testOpenedCallsHangFromARuleOneStepIn() throws {
        let (controller, host) = livePane(width: 1000)
        let run = try XCTUnwrap(controller.presentationItems.compactMap { item -> [Int]? in
            guard case .toolFold(let indices) = item.content else { return nil }
            return indices
        }.first)
        controller.scrollToTimelineRow(run[1], animated: false)
        host.layoutSubtreeIfNeeded()

        let foldRow = try XCTUnwrap(controller.presentationItems.firstIndex {
            $0.id == .toolFold(firstIndex: run[0])
        })
        let foldCell = try XCTUnwrap(controller.tableView.view(atColumn: 0, row: foldRow, makeIfNecessary: true))
        let fold = try XCTUnwrap(foldCell.subviews.first)
        let childRow = try XCTUnwrap(controller.presentationRow(forTimelineIndex: run[1]))
        let childCell = try XCTUnwrap(controller.tableView.view(atColumn: 0, row: childRow, makeIfNecessary: true))
        let child = try XCTUnwrap(childCell.subviews.first)
        host.layoutSubtreeIfNeeded()

        XCTAssertEqual(
            child.convert(child.bounds, to: host).minX - fold.convert(fold.bounds, to: host).minX,
            Design.Chat.nestedRowIndent,
            accuracy: 0.5,
            "a call under an open run does not stand one step in from the run's own words"
        )
        XCTAssertEqual(childCell.subviews.count, 2, "the nested row has no rule")
        XCTAssertEqual(foldCell.subviews.count, 1, "the disclosure itself is not nested")
    }

    /// A label's run of a fold is the fold's business; the assertions read what it ended up saying.
    private static func labels(in root: NSView) -> [String] {
        var found: [String] = []
        if let label = root as? NSTextField { found.append(label.stringValue) }
        for child in root.subviews { found += labels(in: child) }
        return found
    }

    private static func toolView(in root: NSView) -> ToolCallView? {
        if let tool = root as? ToolCallView { return tool }
        return root.subviews.lazy.compactMap { toolView(in: $0) }.first
    }

    /// The run at the live end, as a reader watching it would have it: the pane at its end, and the
    /// fold's row materialized there, so the table keeps that row's view rather than building a
    /// fresh one each time it is asked. Scrolling to one of its calls instead would open it.
    private func tailFold(
        in controller: ConversationViewController
    ) throws -> (row: Int, cell: NSView, fold: TurnFoldView) {
        let row = try XCTUnwrap(controller.presentationItems.lastIndex {
            if case .toolFold = $0.content { return true }
            return false
        })
        controller.view.layoutSubtreeIfNeeded()
        let clip = controller.scrollView.contentView
        let overflow = max(
            0,
            (clip.documentView?.bounds.height ?? 0) - controller.scrollView.contentSize.height
        )
        clip.setBoundsOrigin(NSPoint(x: 0, y: overflow))
        controller.scrollView.reflectScrolledClipView(clip)
        controller.view.layoutSubtreeIfNeeded()
        let cell = try XCTUnwrap(controller.tableView.view(atColumn: 0, row: row, makeIfNecessary: true))
        let fold = try XCTUnwrap(Self.firstDescendant(TurnFoldView.self, in: cell))
        return (row, cell, fold)
    }

    /// What a reader can actually see: a label that is hidden, or empty, says nothing.
    private static func visibleLabels(in root: NSView) -> [String] {
        guard !root.isHidden else { return [] }
        var found: [String] = []
        if let label = root as? NSTextField, !label.stringValue.isEmpty { found.append(label.stringValue) }
        for child in root.subviews { found += visibleLabels(in: child) }
        return found
    }

    private static func firstDescendant<T: NSView>(_ type: T.Type, in root: NSView) -> T? {
        if let match = root as? T { return match }
        for child in root.subviews {
            if let match = firstDescendant(type, in: child) { return match }
        }
        return nil
    }

    private static func descendants<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
        var found = (root as? T).map { [$0] } ?? []
        for child in root.subviews { found += descendants(type, in: child) }
        return found
    }

    /// One call as the timeline makes it, optionally answered.
    private static func toolCall(
        _ id: String,
        _ tool: ToolIdentity,
        _ summary: String,
        answered: Bool = false,
        failed: Bool = false
    ) -> ConversationTimeline.ToolCall {
        var timeline = ConversationTimeline(sessionID: SessionID())
        let key = tool == .bash ? "command" : "file_path"
        _ = timeline.apply(.assistantMessage(blocks: [
            .toolUse(id: id, tool: tool, input: [key: .string(summary)])
        ]))
        if answered || failed {
            _ = timeline.apply(.toolResults([ToolResult(toolUseID: id, text: failed ? "no" : "ok", isError: failed)]))
        }
        guard case .toolCall(let call) = timeline.rows[0] else {
            preconditionFailure("the timeline did not make a call")
        }
        return call
    }
}
