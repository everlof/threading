import ThreadingRemoteKit
import XCTest
@testable import Threading

@MainActor
final class SessionActionTests: XCTestCase {
    private let command = RemoteSessionAction(id: "tests", kind: .command, label: "Project tests", value: "! bash 'some file.sh'")

    func testPublicationReplacementDismissalAndExpiryAreSessionScoped() throws {
        let store = SessionActionStore()
        let chat = SessionID(), other = SessionID()
        let first = try store.publish([command], for: chat, lifetime: 30, now: 100)
        XCTAssertEqual(store.current(for: chat, now: 101)?.actions.first?.value, command.value)
        XCTAssertNil(store.current(for: other, now: 101))
        let replacement = try store.publish([command], for: chat, lifetime: 30, now: 101)
        XCTAssertNil(store.dismiss(publicationID: first.publicationID, actionID: command.id, for: chat, now: 102))
        XCTAssertNotNil(store.current(for: chat, now: 102))
        XCTAssertEqual(store.dismiss(publicationID: replacement.publicationID, actionID: command.id, for: chat, now: 102)?.actions, [])
        XCTAssertEqual(store.current(for: chat, now: 102)?.archivedActions, [command])
        XCTAssertNil(store.current(for: chat, now: 131), "Archived actions retain the original expiry")
        _ = try store.publish([command], for: chat, lifetime: 1, now: 103)
        XCTAssertNil(store.current(for: chat, now: 104))
        _ = try store.publish([command], for: chat, lifetime: 30, now: 105)
        _ = try store.publish([], for: chat, lifetime: 30, now: 106)
        XCTAssertNil(store.current(for: chat, now: 106))
    }

    func testThousandPublicationsHaveAnAggregateBoundAndCanRecoverAfterExpiry() throws {
        let store = SessionActionStore()
        var refused = 0
        for _ in 0..<1_000 {
            do { _ = try store.publish([command], for: SessionID(), lifetime: 30, now: 100) }
            catch { refused += 1 }
        }
        XCTAssertEqual(store.count, 64)
        XCTAssertEqual(refused, 936)
        _ = try store.publish([command], for: SessionID(), lifetime: 30, now: 131)
        XCTAssertEqual(store.count, 1)
    }

    func testInvalidReplacementLeavesTheCurrentTrayIntact() throws {
        let store = SessionActionStore(), chat = SessionID()
        let original = try store.publish([command], for: chat, lifetime: 30, now: 100)
        for actions in [[command, command], [RemoteSessionAction(id: "bad", kind: .command, label: "Bad", value: "echo OK\nrm bad")]] {
            XCTAssertThrowsError(try store.publish(actions, for: chat, lifetime: 30, now: 101))
            XCTAssertEqual(store.current(for: chat, now: 101), original)
        }
        XCTAssertThrowsError(try store.publish([command], for: chat, lifetime: .infinity, now: 101))
        XCTAssertThrowsError(try store.publish([command], for: chat, lifetime: 3_601, now: 101))
    }

    func testToolDiscoveryExplainsInsertionScopeReplacementAndNoExecutionReceipt() throws {
        let data = Data(#"{"name":"show_actions","arguments":{"actions":[{"id":"tests","kind":"command","label":"Run tests","value":"! bash somefile.sh"}],"expires_in_seconds":300}}"#.utf8)
        let call = try JSONDecoder().decode(MCPToolCallParameters.self, from: data)
        let arguments: ShowActionsArguments = try requireToolArguments(call.call, tool: .showActions)
        XCTAssertEqual(arguments.actions?.first?.value, "! bash somefile.sh")
        XCTAssertEqual(arguments.expiresInSeconds, 300)
        XCTAssertTrue(MCPTools.sessionTools.contains("show_actions"))
        XCTAssertTrue(MCPRemoteSessionToolScope.reaches(.showActions))
        XCTAssertTrue(MCPBuiltInToolRegistry.issues.isEmpty)
        let descriptor = try XCTUnwrap(MCPBuiltInToolRegistry.descriptor(for: .showActions))
        let description = descriptor.definition.description
        for phrase in ["NEVER presses Enter", "actions=[]", "not native", "Example:", "not this Mac", "never a click"] {
            XCTAssertTrue(description.contains(phrase), phrase)
        }
        XCTAssertFalse(descriptor.annotations.readOnlyHint)
        XCTAssertFalse(descriptor.annotations.openWorldHint, "Publishing does not execute the offered external action")
    }
}
