import Foundation
import XCTest
@testable import Threading

/// How a terminal launch finds the conversation `agy` minted for it, against the layout measured
/// on `agy` 1.5.26 (findings §6.13): the TUI's `history.jsonl` and one `<id>.db` per conversation.
final class AntigravitySessionDiscoveryTests: XCTestCase {
    private var root: URL!
    private var store: URL!
    private var history: URL!
    private let launchedAt = Date()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("antigravity-discovery-\(UUID().uuidString)", isDirectory: true)
        store = root.appendingPathComponent("conversations", isDirectory: true)
        history = root.appendingPathComponent("history.jsonl")
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - History

    /// The opening is not in the history, but the first message typed in this directory names its
    /// conversation, whatever the store's timing says.
    func testAMessageTypedInThisDirectoryNamesTheConversation() throws {
        try writeHistory([
            (Fixture.mine, Fixture.project, launchedAt.addingTimeInterval(240))
        ])

        XCTAssertEqual(discovered(), TranscriptID(Fixture.mine))
    }

    /// `/resume` into an older conversation is recorded the same way, so a relaunch that lost its id
    /// picks up the conversation the user went back to.
    func testTheHistoryFollowsAResumeIntoAnOlderConversation() throws {
        try writeConversation(Fixture.older, created: launchedAt.addingTimeInterval(-86_400))
        try writeHistory([(Fixture.older, Fixture.project, launchedAt.addingTimeInterval(20))])

        XCTAssertEqual(discovered(), TranscriptID(Fixture.older))
    }

    func testOtherDirectoriesAndEarlierMessagesAreIgnored() throws {
        try writeHistory([
            (Fixture.other, Fixture.project + "-two", launchedAt.addingTimeInterval(5)),
            (Fixture.older, Fixture.project, launchedAt.addingTimeInterval(-60))
        ])

        XCTAssertNil(discovered())
    }

    func testTwoConversationsTypedIntoFromThisDirectoryStayPending() throws {
        try writeHistory([
            (Fixture.mine, Fixture.project, launchedAt.addingTimeInterval(5)),
            (Fixture.other, Fixture.project, launchedAt.addingTimeInterval(6))
        ])

        XCTAssertNil(discovered())
    }

    // MARK: - Conversation Files

    /// Measured: a launch with an opening message created its conversation file two seconds in.
    func testTheOneFileCreatedRightAfterTheLaunchIsItsConversation() throws {
        try writeConversation(Fixture.older, created: launchedAt.addingTimeInterval(-600))
        try writeConversation(Fixture.mine, created: launchedAt.addingTimeInterval(2))

        XCTAssertEqual(discovered(), TranscriptID(Fixture.mine))
    }

    func testAFileCreatedLongAfterTheLaunchWaitsForTheHistory() throws {
        try writeConversation(Fixture.mine, created: launchedAt.addingTimeInterval(120))

        XCTAssertNil(discovered())
    }

    /// A Chat conversation opened at the same moment already belongs to its own session.
    func testAConversationAnotherSessionHoldsIsNeverACandidate() throws {
        try writeConversation(Fixture.mine, created: launchedAt.addingTimeInterval(2))
        try writeConversation(Fixture.other, created: launchedAt.addingTimeInterval(3))

        XCTAssertNil(discovered())
        XCTAssertEqual(discovered(excluding: [Fixture.other]), TranscriptID(Fixture.mine))
    }

    // MARK: - Fixtures

    private enum Fixture {
        static let mine = "a5ddc7fe-9c26-4d0b-9ea3-b9c735fb4a0a"
        static let other = "384a7f98-a3d4-4aa5-8992-6ff91600346a"
        static let older = "583addba-4606-43b2-8042-ed9bfdf2c756"
        static let project = "/Users/me/project"
    }

    private func discovered(excluding claimed: Set<String> = []) -> TranscriptID? {
        AntigravitySessionDiscovery.sessionID(
            history: history, store: store, projectPath: Fixture.project,
            launchedAt: launchedAt, excluding: claimed
        )
    }

    /// Lines in the measured shape: a numeric millisecond timestamp beside the workspace and id.
    private func writeHistory(_ entries: [(id: String, workspace: String, at: Date)]) throws {
        let lines = try entries.map { entry -> String in
            let object: [String: Any] = [
                "display": "a message",
                "timestamp": Int64(entry.at.timeIntervalSince1970 * 1_000),
                "workspace": entry.workspace,
                "conversationId": entry.id
            ]
            return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        }
        try (lines.joined(separator: "\n") + "\n").write(to: history, atomically: true, encoding: .utf8)
    }

    private func writeConversation(_ id: String, created: Date) throws {
        let file = store.appendingPathComponent("\(id).db")
        try Data("SQLite format 3\u{0}".utf8).write(to: file)
        try FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: file.path)
    }
}
