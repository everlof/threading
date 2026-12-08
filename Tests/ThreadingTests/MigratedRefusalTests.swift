import XCTest
@testable import Threading

/// A conversation moved to another account carries the refused account's 429 at the tail of its
/// copy, and the destination reads it as output it has already seen: whatever the relaunched CLI
/// appends before its first answer, and whichever spelling of the file its hook reports.
///
/// The sequence is session `67F2EEF0`'s on 2026-12-05, moved from `claude-sonda03` to
/// `claude-rinda02` from the iPhone at 19:47:08: relaunched at 19:47:09, its hook reported the
/// copy at 19:47:11.321, and 0.27 s later the poll read "You've hit your weekly limit · resets
/// Dec 10 at 12am" as the new login's refusal, flagged the chat and offered it another move. The
/// same happened 2–22 s after eighteen other moves that fortnight, from the Mac more often than
/// from the iPhone, and never with a prompt in between. The move is the one routine every path
/// shares (`SessionMigration.move` installs the copy with `TranscriptMigrationWorker`, then hands
/// it to `ObservedUsageLimit.transcriptWasMigrated`); the relaunch is the metadata Claude Code
/// 2.1.304 re-appends on `--resume`; the poll is the reader the recovery coordinator asks.
@MainActor
final class MigratedRefusalTests: XCTestCase {

    // MARK: - Fixture

    private enum Fixture {
        static let conversation = "67f2eef0-1086-410c-86b6-b36cd5b57f6e"
        static let projectSlug = "-Users-david-repo-sonda-worktree-2026-11-17"
        static let observedCheckoutSlug = "-Users-david-repo-sonda-1103"
        static let copiedRefusalID = "copied-refusal"
        static let weeklyRefusal =
            "You've hit your weekly limit · resets Dec 10 at 12am (Europe/Stockholm)"

        /// The refused conversation as the source account left it.
        static let refusedConversation = [
            #"{"type":"user","uuid":"prompt-1","message":{"role":"user","content":"Fix the stale tonnage answers"}}"#,
            #"{"type":"assistant","uuid":"answer-1","message":{"role":"assistant","content":[{"type":"text","text":"Working on it"}],"stop_reason":"end_turn"}}"#,
            #"{"type":"user","uuid":"prompt-2","message":{"role":"user","content":"continue"}}"#,
            refusal(id: copiedRefusalID, text: weeklyRefusal),
            #"{"type":"system","subtype":"turn_duration","durationMs":812}"#
        ]

        /// What Claude Code 2.1.304 writes when it resumes a conversation, before it has answered
        /// anything (`reAppendSessionMetadata`, called from its resume path): none of it is an
        /// assistant record, so none of it says the conversation has spoken since the refusal.
        static let resumeMetadata = [
            #"{"type":"last-prompt","lastPrompt":"continue","sessionId":"\#(conversation)"}"#,
            #"{"type":"custom-title","customTitle":"Stale tonnage answers","sessionId":"\#(conversation)"}"#,
            #"{"type":"permission-mode","permissionMode":"auto","sessionId":"\#(conversation)"}"#
        ]

        static func refusal(id: String, text: String) -> String {
            #"{"type":"assistant","uuid":"\#(id)","isApiErrorMessage":true,"error":"rate_limit","apiErrorStatus":429,"message":{"model":"<synthetic>","role":"assistant","content":[{"type":"text","text":"\#(text)"}]}}"#
        }
    }

    private var root: URL!

    override func setUp() async throws {
        try await super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MigratedRefusalTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        ClaudeTranscriptUsageLimit.forgetAll()
    }

    override func tearDown() async throws {
        ClaudeTranscriptUsageLimit.forgetAll()
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    // MARK: - Move, Relaunch, Poll

    func testTheRelaunchedCLIsMetadataDoesNotReannounceTheCopiedRefusal() async throws {
        let source = try refusedTranscript(account: "claude-sonda03")
        let destination = transcript(account: "claude-rinda02")

        // The source account's own poll flagged it, which is where the move was made from.
        let flagged = expectation(description: "the source account's refusal is read")
        ClaudeTranscriptUsageLimit.revalidateObservation(at: source) { observation in
            XCTAssertEqual(observation?.stop.recordID, Fixture.copiedRefusalID)
            flagged.fulfill()
        }
        await fulfillment(of: [flagged], timeout: 5)

        try await move(source, to: destination)
        try append(Fixture.resumeMetadata, to: destination)

        XCTAssertEqual(
            ClaudeTranscriptUsageLimit.newestObservation(at: destination)?.stop.recordID,
            Fixture.copiedRefusalID,
            "the copied refusal is still the newest outcome in the file"
        )
        XCTAssertNil(
            ClaudeTranscriptUsageLimit.standingObservation(at: destination),
            "and it is the account the conversation left that it belongs to"
        )
        try await assertNoRefusalIsAnnounced(at: destination)

        // The destination's own refusal, a new record, is read the moment it is written.
        try append(
            [#"{"type":"user","uuid":"prompt-3","message":{"role":"user","content":"continue"}}"#,
             Fixture.refusal(id: "destination-refusal", text: Fixture.weeklyRefusal)],
            to: destination
        )
        let refused = expectation(description: "the destination's own refusal is read")
        ClaudeTranscriptUsageLimit.revalidateObservation(at: destination) { observation in
            XCTAssertEqual(observation?.stop.recordID, "destination-refusal")
            XCTAssertEqual(observation?.stop.message, Fixture.weeklyRefusal)
            refused.fulfill()
        }
        await fulfillment(of: [refused], timeout: 5)
    }

    /// The hook names the file the relaunched CLI writes, and nothing makes that the spelling the
    /// copy was installed at: a symlinked account directory, or the checkout the chat was last
    /// observed working in rather than its project folder (`67F2EEF0` was in `sonda-1103`).
    func testTheCopiedRefusalStaysHistoryWhicheverSpellingTheHookReports() async throws {
        let source = try refusedTranscript(account: "claude-sonda03")
        let destination = transcript(account: "claude-rinda02")
        try await move(source, to: destination)
        try append(Fixture.resumeMetadata, to: destination)

        let alias = root.appendingPathComponent("rinda02-alias", isDirectory: true)
        try FileManager.default.createSymbolicLink(
            at: alias,
            withDestinationURL: root.appendingPathComponent("claude-rinda02", isDirectory: true)
        )
        let reported = alias
            .appendingPathComponent("projects", isDirectory: true)
            .appendingPathComponent(Fixture.projectSlug, isDirectory: true)
            .appendingPathComponent("\(Fixture.conversation).jsonl")
        XCTAssertNotEqual(reported.path, destination.path)
        XCTAssertNil(ClaudeTranscriptUsageLimit.standingObservation(at: reported))
        try await assertNoRefusalIsAnnounced(at: reported)

        let otherCheckout = transcript(account: "claude-rinda02", slug: Fixture.observedCheckoutSlug)
        try FileManager.default.createDirectory(
            at: otherCheckout.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.copyItem(at: destination, to: otherCheckout)
        XCTAssertNil(ClaudeTranscriptUsageLimit.standingObservation(at: otherCheckout))
        try await assertNoRefusalIsAnnounced(at: otherCheckout)
    }

    /// `67F2EEF0` was moved again 23 seconds later. A conversation that has not spoken since is
    /// still carrying the first account's refusal, and the second destination did not refuse it.
    func testAConversationMovedAgainBeforeItSpokeStillReadsTheRefusalAsHistory() async throws {
        let source = try refusedTranscript(account: "claude-sonda03")
        let first = transcript(account: "claude-rinda02")
        try await move(source, to: first)
        try append(Fixture.resumeMetadata, to: first)

        let second = transcript(account: "claude-sonda-02")
        try await move(first, to: second)
        try append(Fixture.resumeMetadata, to: second)

        XCTAssertNil(ClaudeTranscriptUsageLimit.standingObservation(at: second))
        try await assertNoRefusalIsAnnounced(at: second)
    }

    /// A line that named neither a uuid nor a timestamp shares the reader's stand-in identity with
    /// every other such line, so remembering it would hide the conversation's next unnamed refusal.
    func testARefusalWithNoIdentityOfItsOwnIsNotRemembered() {
        let unnamed = UsageLimitObservation(
            stop: UsageLimitStop(
                message: Fixture.weeklyRefusal,
                recordID: ClaudeAPIErrorDefaults.unidentifiedRecord
            ),
            evidence: .providerRefusal
        )

        XCTAssertNil(MigratedUsageLimit(observation: unnamed, at: transcript(account: "claude-rinda02")))
    }

    // MARK: - Helpers

    private func transcript(account: String, slug: String = Fixture.projectSlug) -> URL {
        root.appendingPathComponent(account, isDirectory: true)
            .appendingPathComponent("projects", isDirectory: true)
            .appendingPathComponent(slug, isDirectory: true)
            .appendingPathComponent("\(Fixture.conversation).jsonl")
    }

    private func refusedTranscript(account: String) throws -> URL {
        let url = transcript(account: account)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try (Fixture.refusedConversation.joined(separator: "\n") + "\n")
            .write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// What `SessionMigration.move` does to the files: the worker installs the complete copy and
    /// reports its size, and the observation seam is told before anything relaunches.
    private func move(_ source: URL, to destination: URL) async throws {
        let copiedByteCount = try await TranscriptMigrationWorker.shared.install(
            source: source,
            destination: destination,
            includesSubagents: true,
            journalURL: root.appendingPathComponent("recovery-\(UUID().uuidString).json")
        ) { true }
        await ObservedUsageLimit.transcriptWasMigrated(
            for: .claude,
            to: destination,
            copiedByteCount: copiedByteCount
        )
    }

    private func append(_ lines: [String], to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
    }

    /// The poll: a changed-only read that must stay silent, and nothing cached to say otherwise.
    private func assertNoRefusalIsAnnounced(
        at url: URL,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let announced = expectation(description: "a refusal is announced at \(url.lastPathComponent)")
        announced.isInverted = true
        ClaudeTranscriptUsageLimit.revalidateObservation(at: url) { observation in
            XCTFail(
                "announced \(observation?.stop.recordID ?? "nil") after the move",
                file: file,
                line: line
            )
            announced.fulfill()
        }
        await fulfillment(of: [announced], timeout: MigratedRefusalTestDefaults.silenceWindow)
        XCTAssertNil(ClaudeTranscriptUsageLimit.knownObservation(at: url), file: file, line: line)
    }
}

private enum MigratedRefusalTestDefaults {
    /// How long a changed-only read is given to announce something it should not. The scan is a
    /// single 64 KiB tail read, so the defect showed in milliseconds.
    static let silenceWindow: TimeInterval = 1
}
