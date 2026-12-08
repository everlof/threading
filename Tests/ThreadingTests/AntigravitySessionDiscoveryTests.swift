import Foundation
import XCTest
@testable import Threading

/// The conversation store measured against `agy` 1.5.26 (findings §6.12): one `<id>.db` per
/// conversation, holding the directory it runs in as a length-prefixed `file://` string.
final class AntigravitySessionDiscoveryTests: XCTestCase {
    private var store: URL!

    override func setUpWithError() throws {
        store = FileManager.default.temporaryDirectory
            .appendingPathComponent("antigravity-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: store)
    }

    func testFindsTheConversationThisLaunchCreatedInItsDirectory() throws {
        let launchedAt = Date()
        try writeConversation(Fixture.mine, directory: Fixture.project)
        try writeConversation(Fixture.other, directory: Fixture.project + "-two")

        XCTAssertEqual(
            AntigravitySessionDiscovery.sessionID(in: store, projectPath: Fixture.project, launchedAt: launchedAt),
            TranscriptID(Fixture.mine)
        )
    }

    /// The length prefix is part of the match: `…/project-two` contains `…/project` as text but
    /// is a different string on the wire.
    func testADirectoryThatOnlyStartsWithThisOneNeverMatches() throws {
        try writeConversation(Fixture.other, directory: Fixture.project + "-two")

        XCTAssertNil(
            AntigravitySessionDiscovery.sessionID(in: store, projectPath: Fixture.project, launchedAt: Date())
        )
    }

    func testAConversationFromBeforeTheLaunchIsNotThisOne() throws {
        try writeConversation(Fixture.mine, directory: Fixture.project, created: Date().addingTimeInterval(-60))

        XCTAssertNil(
            AntigravitySessionDiscovery.sessionID(in: store, projectPath: Fixture.project, launchedAt: Date())
        )
    }

    /// Two launches in one checkout at once cannot be told apart, so neither claims an id yet.
    func testTwoNewConversationsInOneDirectoryStayPending() throws {
        let launchedAt = Date()
        try writeConversation(Fixture.mine, directory: Fixture.project)
        try writeConversation(Fixture.other, directory: Fixture.project)

        XCTAssertNil(
            AntigravitySessionDiscovery.sessionID(in: store, projectPath: Fixture.project, launchedAt: launchedAt)
        )
    }

    func testAPathWithASpaceMatchesInEitherSpelling() throws {
        let launchedAt = Date()
        let spaced = "/Users/me/My Project"
        try writeConversation(Fixture.mine, directory: "/Users/me/My%20Project")

        XCTAssertEqual(
            AntigravitySessionDiscovery.sessionID(in: store, projectPath: spaced, launchedAt: launchedAt),
            TranscriptID(Fixture.mine)
        )
    }

    // MARK: - Fixtures

    private enum Fixture {
        static let mine = "583addba-4606-43b2-8042-ed9bfdf2c756"
        static let other = "fa366044-2f2a-45b4-974e-7cb1914e6baa"
        static let project = "/Users/me/project"
    }

    /// A conversation file with the directory record between unrelated bytes, the way the
    /// measured file holds it: field 12, then the length, then `file://<directory>`.
    private func writeConversation(_ id: String, directory: String, created: Date = Date()) throws {
        let uri = Data(("file://" + directory).utf8)
        var bytes = Data("SQLite format 3\u{0}".utf8)
        bytes.append(contentsOf: [0x62])
        bytes.append(contentsOf: varint(uri.count))
        bytes.append(uri)
        bytes.append(contentsOf: [0x92, 0x01, 0x0A])
        let file = store.appendingPathComponent("\(id).db")
        try bytes.write(to: file)
        try FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: file.path)
    }

    private func varint(_ value: Int) -> [UInt8] {
        var remaining = value
        var bytes: [UInt8] = []
        repeat {
            var byte = UInt8(remaining & 0x7F)
            remaining >>= 7
            if remaining != 0 { byte |= 0x80 }
            bytes.append(byte)
        } while remaining != 0
        return bytes
    }
}
