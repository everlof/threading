import ThreadingRemoteKit
import XCTest
@testable import ThreadingMobile

@MainActor
final class MobileSessionActionTests: XCTestCase {
    private let command = RemoteSessionAction(id: "tests", kind: .command, label: "Run tests", value: "! bash 'some file.sh'")
    private let link = RemoteSessionAction(id: "preview", kind: .link, label: "Preview", value: "https://example.com/")

    private func readyTerminal() async throws -> RemoteSessionConnection {
        let connection = RemoteSessionConnection.demoTerminal()
        connection.onTerminalOutput = { _ in }
        connection.updateTerminalViewport(cols: 48, rows: 30)
        for _ in 0..<200 {
            if !connection.isTerminalHydrating { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(connection.canUseSessionActions)
        return connection
    }

    private func publish(_ actions: [RemoteSessionAction], to connection: RemoteSessionConnection) throws -> RemoteSessionActions {
        let publication = RemoteSessionActions(publicationID: UUID().uuidString,
            expiresAt: Date().timeIntervalSince1970 + 300, actions: actions)
        connection.receiveServerTextForTesting(String(decoding: try JSONEncoder().encode(publication), as: UTF8.self))
        return publication
    }

    func testShippingWireDoesNothingUntilTapThenInsertsExactCommandOnlyOnce() async throws {
        let connection = try await readyTerminal()
        defer { connection.disconnect(markEnded: false) }
        var inserted: [String] = []
        let offer = try publish([command, link], to: connection)
        XCTAssertEqual(connection.sessionActions, offer)
        XCTAssertTrue(inserted.isEmpty)
        let insert: (String) -> Bool = { inserted.append($0); return true }
        XCTAssertFalse(connection.performSessionAction(command, publicationID: offer.publicationID, isActive: false,
            insert: insert, open: { _, _ in XCTFail("Command must not open a URL") }))
        XCTAssertTrue(connection.performSessionAction(command, publicationID: offer.publicationID, isActive: true,
            insert: insert, open: { _, _ in XCTFail("Command must not open a URL") }))
        XCTAssertFalse(connection.performSessionAction(command, publicationID: offer.publicationID, isActive: true,
            insert: insert, open: { _, _ in XCTFail() }))
        XCTAssertEqual(inserted, ["! bash 'some file.sh'"])
        XCTAssertEqual(connection.sessionActions?.actions, [link])
        // An already-enqueued host update cannot resurrect a consumed row.
        connection.receiveServerTextForTesting(String(decoding: try JSONEncoder().encode(offer), as: UTF8.self))
        XCTAssertEqual(connection.sessionActions?.actions, [link])
    }

    func testDirectInputUsesTheExistingTerminalWireWithoutReturn() async throws {
        let connection = RemoteSessionConnection(
            session: RemoteSessionSummaryDTO(id: UUID().uuidString, title: "Actions", agentKind: "codex",
                surface: .terminal, state: .idle, projectName: "Fixture"),
            client: RemoteClient(link: DemoExperience.link)
        )
        var output = Data()
        connection.onTerminalOutput = { output.append($0) }
        connection.connect()
        defer { connection.disconnect(markEnded: false) }
        connection.updateTerminalViewport(cols: 48, rows: 30)
        for _ in 0..<200 {
            if connection.canInsertSessionAction { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(connection.canInsertSessionAction)
        output = Data()
        let publication = try publish([command], to: connection)
        XCTAssertTrue(connection.performSessionAction(command, publicationID: publication.publicationID, isActive: true,
            insert: { connection.insertSuggestedTerminalCommand($0, bracketedPaste: false) },
            open: { _, _ in XCTFail() }))
        for _ in 0..<100 {
            if !output.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(String(decoding: output, as: UTF8.self), command.value,
            "The demo echoes actual input frames and answers Return; only the exact command should arrive")
    }

    func testReplacedExpiredDismissedAndDisconnectedOffersCannotAct() async throws {
        let connection = try await readyTerminal()
        let old = try publish([command], to: connection)
        let newer = try publish([link], to: connection)
        XCTAssertFalse(connection.performSessionAction(command, publicationID: old.publicationID, isActive: true,
            insert: { _ in XCTFail(); return true }, open: { _, _ in XCTFail() }))
        connection.expireSessionActions(now: newer.expiresAt)
        XCTAssertNil(connection.sessionActions)
        _ = try publish([command], to: connection)
        connection.dismissSessionActions()
        XCTAssertNil(connection.sessionActions)
        let final = try publish([command], to: connection)
        connection.disconnect(markEnded: false)
        XCTAssertFalse(connection.performSessionAction(command, publicationID: final.publicationID, isActive: true,
            insert: { _ in XCTFail(); return true }, open: { _, _ in XCTFail() }))
    }

    func testURLFailureAllowsRetryAndLateCallbackCannotConsumeAReplacement() async throws {
        let connection = try await readyTerminal()
        defer { connection.disconnect(markEnded: false) }
        let first = try publish([link], to: connection)
        var completion: (@MainActor (Bool) -> Void)?
        var urls: [URL] = []
        let open: (URL, @escaping @MainActor (Bool) -> Void) -> Void = { url, callback in
            urls.append(url); completion = callback
        }
        XCTAssertTrue(connection.performSessionAction(link, publicationID: first.publicationID, isActive: true,
            insert: { _ in XCTFail(); return false }, open: open))
        XCTAssertFalse(connection.performSessionAction(link, publicationID: first.publicationID, isActive: true,
            insert: { _ in false }, open: open))
        completion?(false)
        XCTAssertNotNil(connection.sessionActionNotice)
        XCTAssertEqual(connection.sessionActions?.actions, [link])
        XCTAssertTrue(connection.performSessionAction(link, publicationID: first.publicationID, isActive: true,
            insert: { _ in false }, open: open))
        let replacement = try publish([command], to: connection)
        XCTAssertFalse(connection.performSessionAction(command, publicationID: replacement.publicationID, isActive: true,
            insert: { _ in XCTFail("Replacement cannot bypass an in-flight handoff"); return true },
            open: { _, _ in XCTFail() }))
        completion?(true)
        XCTAssertEqual(connection.sessionActions, replacement)
        XCTAssertEqual(urls.map(\.absoluteString), [link.value, link.value])
    }

    func testDismissingOnePillKeepsOthersAndCannotDismissAReplacement() async throws {
        let connection = try await readyTerminal()
        defer { connection.disconnect(markEnded: false) }
        let offer = try publish([command, link], to: connection)
        connection.dismissSessionAction(command, publicationID: offer.publicationID)
        XCTAssertEqual(connection.sessionActions?.actions, [link])
        connection.receiveServerTextForTesting(String(decoding: try JSONEncoder().encode(offer), as: UTF8.self))
        XCTAssertEqual(connection.sessionActions?.actions, [link], "Queued updates cannot restore a dismissed pill")
        let replacement = try publish([command, link], to: connection)
        connection.dismissSessionAction(command, publicationID: offer.publicationID)
        XCTAssertEqual(connection.sessionActions, replacement, "A stale close button cannot dismiss a new offer")
        connection.dismissSessionAction(link, publicationID: replacement.publicationID)
        XCTAssertEqual(connection.sessionActions?.actions, [command])
        connection.dismissSessionAction(command, publicationID: replacement.publicationID)
        XCTAssertNil(connection.sessionActions)
    }

    func testDismissingAnOpeningPillDoesNotRestoreItsFailureNotice() async throws {
        let connection = try await readyTerminal()
        defer { connection.disconnect(markEnded: false) }
        let offer = try publish([command, link], to: connection)
        var completion: (@MainActor (Bool) -> Void)?
        XCTAssertTrue(connection.performSessionAction(link, publicationID: offer.publicationID, isActive: true,
            insert: { _ in XCTFail(); return false }, open: { _, callback in completion = callback }))
        connection.dismissSessionAction(link, publicationID: offer.publicationID)
        completion?(false)
        XCTAssertNil(connection.sessionActionOpeningID)
        XCTAssertNil(connection.sessionActionNotice)
        XCTAssertEqual(connection.sessionActions?.actions, [command])
        XCTAssertTrue(connection.performSessionAction(command, publicationID: offer.publicationID, isActive: true,
            insert: { _ in true }, open: { _, _ in XCTFail() }))
    }

    func testArchiveSurvivesUpdatesCanBeRetriedAndExpiresWithoutVisiblePills() async throws {
        let connection = try await readyTerminal()
        defer { connection.disconnect(markEnded: false) }
        let publication = try publish([link], to: connection)
        connection.dismissSessionAction(link, publicationID: publication.publicationID)
        XCTAssertNil(connection.sessionActions)
        XCTAssertEqual(connection.savedSessionActions?.actions, [link])
        connection.showsSavedSessionActions = true
        var opened = 0
        XCTAssertTrue(connection.performSessionAction(link, publicationID: publication.publicationID, isActive: true,
            fromArchive: true, insert: { _ in false }, open: { _, completion in opened += 1; completion(true) }))
        XCTAssertEqual(opened, 1)
        XCTAssertFalse(connection.showsSavedSessionActions)
        XCTAssertEqual(connection.savedSessionActions?.actions, [link])
        connection.expireSessionActions(now: publication.expiresAt)
        XCTAssertNil(connection.savedSessionActions)
        XCTAssertNil(connection.displayedSessionActions)
    }

    func testFreshConnectionRestoresHostArchiveWithoutOpeningIt() async throws {
        let connection = try await readyTerminal()
        defer { connection.disconnect(markEnded: false) }
        let publication = RemoteSessionActions(publicationID: UUID().uuidString,
            expiresAt: Date().timeIntervalSince1970 + 300, actions: [], archivedActions: [link])
        connection.receiveServerTextForTesting(String(decoding: try JSONEncoder().encode(publication), as: UTF8.self))
        XCTAssertNil(connection.sessionActions)
        XCTAssertEqual(connection.savedSessionActions?.actions, [link])
        XCTAssertFalse(connection.showsSavedSessionActions)
        XCTAssertNil(connection.sessionActionOpeningID)
    }

    func testExplicitInstallRequiresVisibleActiveChatAndDoesNotReplay() async throws {
        let connection = try await readyTerminal()
        defer { connection.disconnect(markEnded: false) }
        let install = RemoteSessionAction(id: "install", kind: .install, label: "Test app",
            value: "itms-services://?action=download-manifest&url=https%3A%2F%2Fexample.com%2Fmanifest.plist")
        let publication = try publish([install], to: connection)
        func request(expiresAt: TimeInterval = Date().timeIntervalSince1970 + 9) -> RemoteIOSInstallRequest {
            RemoteIOSInstallRequest(requestID: UUID().uuidString, publicationID: publication.publicationID,
                actionID: install.id, expiresAt: expiresAt)
        }
        var results: [RemoteIOSInstallResult] = []
        var opened = 0
        let open: (URL, @escaping @MainActor (Bool) -> Void) -> Void = { _, completion in opened += 1; completion(true) }
        connection.receiveIOSInstallRequest(request(), isActive: true, open: open, completion: { results.append($0) })
        XCTAssertEqual(results, [.inactive], "A connected background chat cannot open an installer")
        connection.sessionActionSurfaceIsVisible = true
        connection.receiveIOSInstallRequest(request(), isActive: false, open: open, completion: { results.append($0) })
        connection.receiveIOSInstallRequest(request(expiresAt: 1), isActive: true, open: open, completion: { results.append($0) })
        XCTAssertEqual(results, [.inactive, .inactive, .expired])
        XCTAssertEqual(opened, 0)
        let valid = request()
        connection.receiveIOSInstallRequest(valid, isActive: true, open: open, completion: { results.append($0) })
        connection.receiveIOSInstallRequest(valid, isActive: true, open: open, completion: { results.append($0) })
        XCTAssertEqual(opened, 1)
        XCTAssertEqual(results.last, .opened)
        XCTAssertNil(connection.sessionActions)
        XCTAssertEqual(connection.savedSessionActions?.actions, [install])
        XCTAssertFalse(connection.showsSavedSessionActions)
    }

    func testExplicitInstallCannotOpenAnOrdinaryLinkOrReplacement() async throws {
        let connection = try await readyTerminal()
        defer { connection.disconnect(markEnded: false) }
        connection.sessionActionSurfaceIsVisible = true
        let publication = try publish([link], to: connection)
        let request = RemoteIOSInstallRequest(requestID: UUID().uuidString, publicationID: publication.publicationID,
            actionID: link.id, expiresAt: Date().timeIntervalSince1970 + 9)
        var result: RemoteIOSInstallResult?
        connection.receiveIOSInstallRequest(request, isActive: true, open: { _, _ in XCTFail() }, completion: { result = $0 })
        XCTAssertEqual(result, .invalid)
    }

    func testUntrustedWireCannotCreateExecutableOrOversizedOffers() async throws {
        let connection = try await readyTerminal()
        defer { connection.disconnect(markEnded: false) }
        for invalid in [
            RemoteSessionAction(id: "bad", kind: .command, label: "Run", value: "echo OK\r"),
            RemoteSessionAction(id: "bad", kind: .link, label: "Open", value: "file:///private/tmp/file"),
            RemoteSessionAction(id: "bad", kind: .install, label: "Install", value: "itms-services://?action=delete")
        ] {
            _ = try publish([invalid], to: connection)
            XCTAssertNil(connection.sessionActions)
        }
        _ = try publish([command, command], to: connection)
        XCTAssertNil(connection.sessionActions)
    }
}
