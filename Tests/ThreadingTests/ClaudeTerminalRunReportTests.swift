import XCTest
@testable import Threading

/// Covers how a relaunch learns that a Claude terminal changed its own model or effort.
///
/// The report this answers: a chat stored `model: "sonnet"` and `reasoningEffort: "xhigh"`, was
/// switched to Opus with `/model` and to `max` with `/effort`, and went back to Sonnet and `xhigh`
/// at every relaunch, because `--model sonnet --effort xhigh` outranks what `/model` saves. About
/// 1,050 replies ran on the model the user had left. The command that writes the report is
/// covered beside the usage feed in `ClaudeStatusLineSettingsTests`.
@MainActor
final class ClaudeTerminalRunReportTests: HostedStoreTestCase {

    private struct StopBeforeLaunch: Error {}

    private let pinned = ClaudeTerminalRunReport.Choice(model: "sonnet", reasoningEffort: "xhigh")

    // MARK: - Correction

    /// The reported case: the pinned model is dropped, so the relaunch states no `--model` and
    /// resumes on what `/model` saved, while the effort `/effort` set for this session is kept.
    func testAChatSwitchedInItsTerminalDropsTheModelPinAndKeepsItsEffort() {
        XCTAssertEqual(
            ClaudeTerminalRunReport.correctedChoice(
                stored: pinned,
                report: reading(launch: pinned, model: "claude-opus-5-5", effort: "max")
            ),
            ClaudeTerminalRunReport.Choice(model: nil, reasoningEffort: "max")
        )
    }

    /// A pin and the id the status line reports for it are rarely spelled alike: an alias pins
    /// a tier, the status line drops `[1m]`, and a dated snapshot drops nothing anyone uses.
    func testThePinnedModelInAnotherSpellingIsNoChange() {
        let spellings = [
            ("sonnet", "claude-sonnet-5-5"),
            ("opus[1m]", "claude-opus-5-5"),
            ("claude-opus-4-1", "claude-opus-4-1-20250805"),
            ("fable", "claude-fable-5-2"),
        ]
        for (pin, running) in spellings {
            let stored = ClaudeTerminalRunReport.Choice(model: pin, reasoningEffort: nil)
            XCTAssertNil(
                ClaudeTerminalRunReport.correctedChoice(
                    stored: stored,
                    report: reading(launch: stored, model: running, effort: "high")
                ),
                "\(pin) running as \(running)"
            )
        }
    }

    func testAnotherVersionOfAPinnedVersionIsAChange() {
        let stored = ClaudeTerminalRunReport.Choice(model: "claude-opus-4-6", reasoningEffort: nil)
        XCTAssertEqual(
            ClaudeTerminalRunReport.correctedChoice(
                stored: stored,
                report: reading(launch: stored, model: "claude-opus-5-5", effort: nil)
            ),
            ClaudeTerminalRunReport.Choice(model: nil, reasoningEffort: nil)
        )
    }

    /// `opusplan` runs Opus while planning and Sonnet otherwise; reading that as a switch would
    /// drop a pin the chat is following exactly.
    func testAModelThisCannotReadIsNeverJudged() {
        let stored = ClaudeTerminalRunReport.Choice(model: "opusplan", reasoningEffort: nil)
        XCTAssertNil(ClaudeTerminalRunReport.correctedChoice(
            stored: stored,
            report: reading(launch: stored, model: "claude-sonnet-5-5", effort: "high")
        ))
    }

    /// With nothing pinned, no flag overrides the chat, and the CLI's own defaults already decide.
    func testNothingPinnedIsNothingToCorrect() {
        let stored = ClaudeTerminalRunReport.Choice(model: nil, reasoningEffort: nil)
        XCTAssertNil(ClaudeTerminalRunReport.correctedChoice(
            stored: stored,
            report: reading(launch: stored, model: "claude-haiku-4-5", effort: "max")
        ))
    }

    /// The native surface's picker can replace the choice between two terminal runs. The report
    /// from before that is about a choice that no longer stands.
    func testAReportFromAReplacedChoiceIsNotEvidence() {
        let replaced = ClaudeTerminalRunReport.Choice(model: "haiku", reasoningEffort: "xhigh")
        XCTAssertNil(ClaudeTerminalRunReport.correctedChoice(
            stored: replaced,
            report: reading(launch: pinned, model: "claude-opus-5-5", effort: "max")
        ))
    }

    func testAnEffortTheCLIDoesNotDocumentIsIgnored() {
        XCTAssertNil(ClaudeTerminalRunReport.correctedChoice(
            stored: pinned,
            report: reading(launch: pinned, model: "claude-sonnet-5-5", effort: "ultra")
        ))
    }

    // MARK: - Relaunch

    /// The reported path: a relaunched chat is planned on what its terminal switched to, and
    /// the record says so too, so the next relaunch starts from it.
    func testARelaunchIsPlannedOnTheModelAndEffortTheTerminalSwitchedTo() throws {
        let session = try launchedSession()
        try saveReport(for: session, running: "claude-opus-5-5", effort: "max")

        let planned = try plannedRelaunch(of: session)

        XCTAssertNil(planned.model, "no --model, so the relaunch resumes on what /model saved")
        XCTAssertEqual(planned.reasoningEffort, "max")
        let stored = try XCTUnwrap(ProjectStore.shared.session(withID: session.id))
        XCTAssertNil(stored.model)
        XCTAssertEqual(stored.reasoningEffort, "max")
    }

    func testARelaunchKeepsAChoiceMadeSinceTheReportedRun() throws {
        let session = try launchedSession()
        try saveReport(for: session, running: "claude-opus-5-5", effort: "max")
        ProjectStore.shared.update(sessionID: session.id) { $0.model = "haiku" }

        let planned = try plannedRelaunch(of: session)

        XCTAssertEqual(planned.model, "haiku")
        XCTAssertEqual(planned.reasoningEffort, "xhigh")
    }

    /// A first launch has no run that could have changed anything, so it is planned at once
    /// rather than after a queue hop.
    func testAFirstLaunchIsPlannedWithoutReadingAReport() throws {
        let project = try XCTUnwrap(
            ProjectStore.shared.addProject(folderURL: FileManager.default.temporaryDirectory)
        )
        let session = try XCTUnwrap(ProjectStore.shared.addSession(
            to: project.id, kind: .claude, model: "sonnet", reasoningEffort: "xhigh",
            usesNativeUI: false
        ))
        var planned: AgentSession?
        let controller = AgentSessionViewController(agentSession: session, launchPlanProvider: {
            session, _, _ in
            planned = session
            throw StopBeforeLaunch()
        })
        defer { controller.terminate() }

        controller.launch()

        XCTAssertEqual(planned?.model, "sonnet")
    }

    // MARK: - Helpers

    private func reading(
        launch: ClaudeTerminalRunReport.Choice,
        model: String?,
        effort: String?
    ) -> ClaudeTerminalRunReport.Reading {
        ClaudeTerminalRunReport.Reading(launch: launch, model: model, reasoningEffort: effort)
    }

    /// A Claude terminal chat pinned the way the reported one was, that has run before.
    private func launchedSession() throws -> AgentSession {
        let project = try XCTUnwrap(
            ProjectStore.shared.addProject(folderURL: FileManager.default.temporaryDirectory)
        )
        let session = try XCTUnwrap(ProjectStore.shared.addSession(
            to: project.id, kind: .claude, model: pinned.model,
            reasoningEffort: pinned.reasoningEffort, usesNativeUI: false
        ))
        XCTAssertTrue(
            ProjectStore.shared.update(sessionID: session.id) { $0.hasLaunched = true }.succeeded
        )
        return try XCTUnwrap(ProjectStore.shared.session(withID: session.id))
    }

    /// The file the session's status line writes, in the shape its command writes it: this
    /// launch's stamp around the input Claude hands the line.
    private func saveReport(for session: AgentSession, running model: String, effort: String) throws {
        let destination = ClaudeTerminalRunReport.destination(for: session)
        addTeardownBlock { try? FileManager.default.removeItem(at: destination.file) }
        let launch = ClaudeTerminalRunReport.launchJSON(destination.launch)
        let status = #"{"session_id":"s","model":{"id":"\#(model)"},"effort":{"level":"\#(effort)"}}"#
        let envelope = #"{"launch":\#(launch),"status":\#(status)}"#
        try FileManager.default.createDirectory(
            at: destination.file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(envelope.utf8).write(to: destination.file)
        XCTAssertNotNil(ClaudeTerminalRunReport.read(from: destination.file))
    }

    /// The session the relaunch's plan is built from, read where the launch hands it over.
    private func plannedRelaunch(of session: AgentSession) throws -> AgentSession {
        let planBuilt = expectation(description: "plan built")
        var planned: AgentSession?
        let controller = AgentSessionViewController(agentSession: session, launchPlanProvider: {
            session, _, _ in
            planned = session
            planBuilt.fulfill()
            throw StopBeforeLaunch()
        })
        defer { controller.terminate() }

        controller.launch()
        wait(for: [planBuilt], timeout: 5)

        return try XCTUnwrap(planned)
    }
}
