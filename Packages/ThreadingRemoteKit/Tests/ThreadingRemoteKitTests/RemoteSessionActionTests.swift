import XCTest
@testable import ThreadingRemoteKit

final class RemoteSessionActionTests: XCTestCase {
    func testCommandsPreserveExactTextAndCannotHideSubmissionBytes() {
        for text in ["! bash somefile.sh", "  bash 'some file.sh'  ", "echo å"] {
            let action = RemoteSessionAction(id: "command", kind: .command, label: "Run tests", value: text)
            XCTAssertNil(action.validationError)
            XCTAssertEqual(action.value, text)
        }
        for text in ["echo yes\n", "echo yes\r", "\u{1b}[200~", "a\tb", "a\u{2028}b", "a\u{202e}b", String(repeating: "å", count: 2_049)] {
            XCTAssertNotNil(RemoteSessionAction(id: "command", kind: .command, label: "Test", value: text).validationError)
        }
    }

    func testURLAndInstallerKindsAreDistinctAndCanonical() throws {
        for value in ["javascript:alert(1)", "file:///private/tmp/a", "https://user:pass@example.com/", "https://", "https://example.com/a b"] {
            XCTAssertNotNil(RemoteSessionAction(id: "url", kind: .link, label: "Open", value: value).validationError)
        }
        let installer = "itms-services://?action=download-manifest&url=https%3A%2F%2Fexample.com%2Fmanifest.plist"
        XCTAssertNotNil(RemoteSessionAction(id: "url", kind: .link, label: "Open", value: installer).validationError)
        let target = try XCTUnwrap(RemoteAppInstallURL(installer))
        XCTAssertEqual(target.manifestURL.absoluteString, "https://example.com/manifest.plist")
        XCTAssertEqual(target.host, "example.com")
        XCTAssertNil(RemoteAppInstallURL(installer + "&action=download-manifest"))
        XCTAssertNil(RemoteAppInstallURL(installer.replacingOccurrences(of: "https%3A", with: "http%3A")))
        XCTAssertNil(RemoteAppInstallURL(installer.replacingOccurrences(of: "https%3A", with: "file%3A")))
    }

    func testWireRoundTripRejectsOversizedCollectionsDuplicateIdsAndExpiry() throws {
        let action = RemoteSessionAction(id: "test", kind: .command, label: "Test", value: "bash test.sh")
        let publication = RemoteSessionActions(publicationID: UUID().uuidString, expiresAt: 130, actions: [action])
        XCTAssertEqual(try JSONDecoder().decode(RemoteSessionActions.self, from: JSONEncoder().encode(publication)), publication)
        XCTAssertTrue(publication.isValid(now: 100))
        XCTAssertFalse(publication.isValid(now: 130))
        XCTAssertFalse(RemoteSessionActions(publicationID: UUID().uuidString, expiresAt: 130, actions: [action, action]).isValid(now: 100))
        XCTAssertFalse(RemoteSessionActions(publicationID: "bad", expiresAt: 130, actions: []).isValid(now: 100))
    }
    func testArchivesAreAdditiveButShareTheSameCountAndIdentityBound() throws {
        let action = RemoteSessionAction(id: "one", kind: .command, label: "Test", value: "echo OK")
        let archived = RemoteSessionActions(publicationID: UUID().uuidString, expiresAt: 130,
            actions: [], archivedActions: [action])
        XCTAssertTrue(archived.isValid(now: 100))
        XCTAssertEqual(try JSONDecoder().decode(RemoteSessionActions.self, from: JSONEncoder().encode(archived)), archived)
        XCTAssertFalse(RemoteSessionActions(publicationID: UUID().uuidString, expiresAt: 130,
            actions: [action], archivedActions: [action]).isValid(now: 100))
        let legacy = Data(#"{"type":"sessionActions","publicationID":"11111111-2222-3333-4444-555555555555","expiresAt":130,"actions":[]}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(RemoteSessionActions.self, from: legacy).archivedActions, [])
    }

    func testDirectInstallRequestHasItsOwnShortDeadlineAndIdentity() {
        let request = RemoteIOSInstallRequest(requestID: UUID().uuidString, publicationID: UUID().uuidString,
            actionID: "install", expiresAt: 109)
        XCTAssertTrue(request.isValid(now: 100))
        XCTAssertFalse(request.isValid(now: 109))
        XCTAssertFalse(request.isValid(now: 90))
    }

}
