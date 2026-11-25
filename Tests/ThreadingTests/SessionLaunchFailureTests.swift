import XCTest
@testable import Threading

/// The record that keeps a failed launch's own account of itself.
///
/// The bug this answers is not subtle and is worth restating where it will be read: an agent
/// that refuses to start prints why, exits, and Threading tore the terminal down — the message
/// was legible in one frame of a 60fps recording. Everything here exists so that the words
/// survive the teardown, and so that an ordinary exit is not mistaken for one of these.
final class SessionLaunchFailureTests: XCTestCase {

    // MARK: - Telling A Failure From An Ending

    func testAQuickNonZeroExitReadsAsAFailedLaunch() {
        XCTAssertTrue(SessionLaunchFailure.looksLikeLaunchFailure(exitCode: 1, ranFor: 0.4))
    }

    func testAgentsThatRanAndThenExitedNonZeroAreNotLaunchFailures() {
        // A session the user worked in for an hour and then quit with a non-zero status has
        // ended, not failed. Treating it as a failure would put an error surface over the
        // conversation they just finished.
        XCTAssertFalse(SessionLaunchFailure.looksLikeLaunchFailure(exitCode: 130, ranFor: 3_600))
    }

    func testACleanQuickExitIsNotAFailure() {
        // `--version`-shaped launches and an agent the user opened and immediately closed both
        // land here. Nothing went wrong, so nothing is recorded.
        XCTAssertFalse(SessionLaunchFailure.looksLikeLaunchFailure(exitCode: 0, ranFor: 0.2))
    }

    func testAnUnknownExitStatusIsNotGuessedAt() {
        // A PTY that closed before a status could be read says nothing about whether the launch
        // worked, and inventing a failure from it would put a band over a healthy session.
        XCTAssertFalse(SessionLaunchFailure.looksLikeLaunchFailure(exitCode: nil, ranFor: 0.1))
    }

    // MARK: - What It Keeps

    func testTheCaptureKeepsTheEndOfTheOutputRatherThanTheStart() {
        // A program that prints a banner and then fails puts the reason last. The banner is the
        // part already visible everywhere else.
        let lines = (1...200).map { "line \($0)" }
        let failure = SessionLaunchFailure(
            origin: .processExit,
            summary: "stopped",
            detail: lines
        )

        XCTAssertEqual(failure.detail.count, SessionLaunchFailureDefaults.capturedLineCount)
        XCTAssertEqual(failure.detail.last, "line 200")
    }

    func testBlankTerminalRowsAreDroppedRatherThanCounted() {
        // A terminal screen is mostly empty. Without this the budget is spent on the blank rows
        // under a four-line error and the error itself falls out of the record.
        let screen = ["Error: something went wrong"] + Array(repeating: "   ", count: 60)
        let failure = SessionLaunchFailure(
            origin: .processExit,
            summary: "stopped",
            detail: screen
        )

        XCTAssertEqual(failure.detail, ["Error: something went wrong"])
    }

    func testOneEnormousLineCannotSpendTheWholeBudget() {
        let failure = SessionLaunchFailure(
            origin: .processExit,
            summary: "stopped",
            detail: [String(repeating: "e", count: 5_000), "the real reason"]
        )

        XCTAssertEqual(failure.detail.count, 2)
        XCTAssertLessThanOrEqual(
            failure.detail[0].count,
            SessionLaunchFailureDefaults.capturedLineLength
                + SessionLaunchFailureDefaults.clipMarker.count
        )
        XCTAssertEqual(failure.detail[1], "the real reason")
    }

    func testTheReportCarriesEverythingSomebodyWouldNeedToAskAboutIt() {
        let failure = SessionLaunchFailure(
            origin: .processExit,
            exitCode: 1,
            ranFor: 0.3,
            summary: "Codex refused to resume this conversation.",
            detail: ["Error: missing an ordinal"],
            transcriptPath: "/Users/someone/.codex/sessions/rollout.jsonl"
        )

        let report = failure.report
        XCTAssertTrue(report.contains("Codex refused to resume this conversation."))
        XCTAssertTrue(report.contains("1"), "the exit status belongs in a report about an exit")
        XCTAssertTrue(report.contains("rollout.jsonl"))
        XCTAssertTrue(report.contains("Error: missing an ordinal"))
    }

    /// The report that started this: "Codex stopped right after starting", an empty screen, and
    /// a day of questions to learn it was a resumed terminal chat in Accept Edits on 0.163.0.
    func testTheReportNamesTheLaunchItCameFrom() {
        let report = Self.contextualFailure.report
        XCTAssertTrue(report.contains("Ran for: 2.0 s"), report)
        XCTAssertTrue(report.contains("Client: Codex 0.163.0, installed by Threading"), report)
        XCTAssertTrue(report.contains("Chat: terminal, resumed conversation"), report)
        XCTAssertTrue(report.contains(
            "Permission mode: \(AgentPermissionMode.acceptEdits.displayName(for: .codex)), set on this chat; "
            + "not sent, the conversation keeps its own"), report)
        XCTAssertTrue(report.contains("Account: the default login"), report)
        XCTAssertTrue(report.contains("Runs in: a managed workspace (active)"), report)
        XCTAssertTrue(report.contains("Launcher log: ~/threading-codex/one.log"), report)
        XCTAssertTrue(report.contains("Threading: Codex exited with status 1 right after starting."))
    }

    func testAPathUnderTheHomeFolderIsWrittenFromTheTilde() {
        XCTAssertFalse(Self.contextualFailure.report.contains(NSHomeDirectory()))
        XCTAssertEqual(SessionLaunchFailure.homeRelative(NSHomeDirectory() + "/a/b"), "~/a/b")
        XCTAssertEqual(SessionLaunchFailure.homeRelative(NSHomeDirectory() + "other/b"),
                       NSHomeDirectory() + "other/b", "a sibling folder sharing the prefix is not home")
        XCTAssertEqual(SessionLaunchFailure.homeRelative("/tmp/x.sock"), "/tmp/x.sock")
    }

    func testAReportSaysItsSummaryOnce() {
        let session = AgentSession(kind: .codex, title: "t")
        let body = LaunchFailureReport.body(Self.contextualFailure, session: session)
        XCTAssertEqual(body.components(separatedBy: Self.contextualFailure.summary).count, 2, body)
        XCTAssertFalse(body.contains("Agent: "), "the context already names the agent")

        let older = SessionLaunchFailure(origin: .processExit, exitCode: 1, summary: "It stopped.")
        let olderBody = LaunchFailureReport.body(older, session: session)
        XCTAssertTrue(olderBody.hasPrefix("Agent: Codex\nIt stopped."), olderBody)
        XCTAssertEqual(olderBody.components(separatedBy: "It stopped.").count, 2, olderBody)
    }

    func testARefusalTakesTheLaunchContextOnlyWhenItHasNone() {
        let refusal = SessionLaunchFailure(origin: .preflight, summary: "No.")
        let context = Self.contextualFailure.context
        XCTAssertEqual(refusal.with(context: context).context, context)
        XCTAssertNil(refusal.with(context: nil).context)
        let other = SessionLaunchContext(
            runtime: .claude, client: .remoteHost, clientVersion: nil, surface: .native, start: .new,
            permissionMode: nil, permissionModeSource: nil, permissionModeWithheld: false,
            model: nil, reasoningEffort: nil, fastMode: nil, usesAlternateAccount: true,
            place: .projectFolder, workspaceState: nil, launcherLog: nil
        )
        XCTAssertEqual(Self.contextualFailure.with(context: other).context, context,
                       "the launch a failure came from is never replaced")
    }

    // MARK: - Persistence

    func testARecordWithItsLaunchSurvivesTheStoredForm() throws {
        let decoded = try JSONDecoder().decode(
            SessionLaunchFailure.self,
            from: JSONEncoder().encode(Self.contextualFailure)
        )
        XCTAssertEqual(decoded, Self.contextualFailure)
    }

    /// Records written before the launch was kept carry no `context` key at all.
    func testARecordSavedBeforeTheLaunchWasKeptStillOpens() throws {
        let stored = Data("""
        {"origin":"processExit","exitCode":1,"ranFor":0.5,"detectedAt":0,\
        "summary":"Codex stopped right after starting.","detail":[]}
        """.utf8)
        let decoded = try JSONDecoder().decode(SessionLaunchFailure.self, from: stored)
        XCTAssertNil(decoded.context)
        XCTAssertEqual(decoded.summary, "Codex stopped right after starting.")
    }

    private static let contextualFailure = SessionLaunchFailure(
        origin: .processExit,
        exitCode: 1,
        ranFor: 2.04,
        summary: "Codex stopped right after starting.",
        detail: ["Threading: Codex exited with status 1 right after starting."],
        context: SessionLaunchContext(
            runtime: .codex, client: .managed, clientVersion: "0.163.0", surface: .terminal,
            start: .resume, permissionMode: .acceptEdits, permissionModeSource: .chat,
            permissionModeWithheld: true, model: nil, reasoningEffort: nil, fastMode: nil,
            usesAlternateAccount: false, place: .managedWorkspace, workspaceState: "active",
            launcherLog: NSHomeDirectory() + "/threading-codex/one.log"
        )
    )

    func testARecordSurvivesTheRoundTripThroughASessionsStoredForm() throws {
        // The record has to outlive the app: a failure the user comes back to tomorrow must
        // still say what happened, which a live terminal buffer could never do.
        let failure = SessionLaunchFailure(
            origin: .preflight,
            summary: "The saved file cannot be reopened.",
            detail: ["one", "two"],
            transcriptPath: "/tmp/rollout.jsonl",
            knownCause: SessionLaunchDiagnosis.Cause.transcriptUnreadable
        )

        let decoded = try JSONDecoder().decode(
            SessionLaunchFailure.self,
            from: JSONEncoder().encode(failure)
        )
        XCTAssertEqual(decoded, failure)
    }
}

// MARK: - Diagnosis

/// The rules that turn a runtime's own words into a sentence the user can act on.
final class SessionLaunchDiagnosisTests: XCTestCase {

    /// The specimen, as it appeared on screen.
    private let codexOrdinalRefusal = [
        "Error: Failed to resume session from /Users/x/.codex/sessions/2026/08/20/rollout.jsonl:",
        "thread/resume failed during TUI bootstrap: thread/resume failed: error resuming thread:",
        "Fatal error: Failed to initialize session: thread-store internal error: failed to",
        "resume local thread recorder: final paginated rollout record at /Users/x/.codex/",
        "sessions/2026/08/20/rollout.jsonl is missing an ordinal (code -32603)",
    ]

    func testTheSpecimenIsRecognisedAsAnUnreadableConversation() {
        let match = SessionLaunchDiagnosis.classify(lines: codexOrdinalRefusal, kind: .codex)

        XCTAssertEqual(match?.knownCause, SessionLaunchDiagnosis.Cause.transcriptUnreadable)
        XCTAssertEqual(match?.isRecoverable, true)
        XCTAssertEqual(match?.summary.contains("Codex"), true)
    }

    func testARecognisedTranscriptFaultIsWhatOffersTheRecoveryRoute() {
        // The two halves of the offer's gate, held together: a cause about the file, and a file
        // to work on. Either alone must not put an agent to work in the user's home directory.
        let recognised = SessionLaunchFailure(
            origin: .processExit,
            summary: "refused",
            transcriptPath: "/tmp/rollout.jsonl",
            knownCause: SessionLaunchDiagnosis.Cause.transcriptUnreadable
        )
        XCTAssertTrue(LaunchRecoveryBrief.canAttempt(recognised))

        let noFile = SessionLaunchFailure(
            origin: .processExit,
            summary: "refused",
            knownCause: SessionLaunchDiagnosis.Cause.transcriptUnreadable
        )
        XCTAssertFalse(LaunchRecoveryBrief.canAttempt(noFile))

        let notAboutTheFile = SessionLaunchFailure(
            origin: .processExit,
            summary: "no such command",
            transcriptPath: "/tmp/rollout.jsonl",
            knownCause: SessionLaunchDiagnosis.Cause.executableMissing
        )
        XCTAssertFalse(LaunchRecoveryBrief.canAttempt(notAboutTheFile))

        let unrecognised = SessionLaunchFailure(
            origin: .processExit,
            summary: "stopped right after starting",
            transcriptPath: "/tmp/rollout.jsonl"
        )
        XCTAssertFalse(LaunchRecoveryBrief.canAttempt(unrecognised))
    }

    func testAMissingExecutableIsDiagnosedButNotOfferedForRepair() {
        let match = SessionLaunchDiagnosis.classify(
            lines: ["bash: line 1: codex: command not found"],
            kind: .codex
        )

        XCTAssertEqual(match?.knownCause, SessionLaunchDiagnosis.Cause.executableMissing)
        XCTAssertEqual(match?.isRecoverable, false)
    }

    func testUnrecognisedOutputProducesNoDiagnosisRatherThanAGuess() {
        // A wrong cause is worse than none: a user told the wrong reason stops reading the lines
        // that say the right one.
        XCTAssertNil(SessionLaunchDiagnosis.classify(
            lines: ["Something nobody has written a rule for"],
            kind: .codex
        ))
        XCTAssertNil(SessionLaunchDiagnosis.classify(lines: [], kind: .codex))
    }
}
