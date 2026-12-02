import ThreadingRemoteKit
import XCTest
@testable import Threading

@MainActor
final class SessionIOSInstallTests: XCTestCase {
    private let action = RemoteSessionAction(id: "install", kind: .install, label: "Test app",
        value: "itms-services://?action=download-manifest&url=https%3A%2F%2Fexample.com%2Fmanifest.plist")

    func testMatchingPhoneReceiptIsRequiredAndOnlyOneRequestCanBeInFlight() throws {
        let service = SessionIOSInstallService()
        let phone = NSObject(), stranger = NSObject(), chat = SessionID(), store = SessionActionStore()
        var requests: [RemoteIOSInstallRequest] = []
        var receipts: [MCPToolResult] = []
        let endpoint = SessionIOSInstallService.Endpoint(id: ObjectIdentifier(phone), participantID: "owner",
            isCurrent: { true }, send: { requests.append($0) })
        func open() {
            service.open(sessionID: chat, participantID: "owner", endpoints: [endpoint], publish: {
                try store.publish([self.action], for: chat, lifetime: 300)
            }, completion: { receipts.append($0) })
        }
        open()
        let request = try XCTUnwrap(requests.first)
        XCTAssertTrue(receipts.isEmpty)
        open()
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(try XCTUnwrap(receipts.last).isError)
        service.receive(requestID: request.requestID, result: .opened, endpointID: ObjectIdentifier(stranger), sessionID: chat)
        service.receive(requestID: request.requestID, result: .opened, endpointID: ObjectIdentifier(phone), sessionID: SessionID())
        XCTAssertEqual(receipts.count, 1)
        service.receive(requestID: request.requestID, result: .opened, endpointID: ObjectIdentifier(phone), sessionID: chat)
        XCTAssertEqual(receipts.count, 2)
        XCTAssertFalse(try XCTUnwrap(receipts.last).isError)
        XCTAssertTrue(try XCTUnwrap(receipts.last).text.contains("NOT confirmed"))
        service.receive(requestID: request.requestID, result: .opened, endpointID: ObjectIdentifier(phone), sessionID: chat)
        XCTAssertEqual(receipts.count, 2)
    }

    func testUnavailableAmbiguousAndWrongParticipantNeverPublishOrQueue() {
        let service = SessionIOSInstallService(), phone = NSObject(), other = NSObject()
        func endpoint(_ object: NSObject, participant: String, current: Bool = true) -> SessionIOSInstallService.Endpoint {
            .init(id: ObjectIdentifier(object), participantID: participant, isCurrent: { current }, send: { _ in XCTFail() })
        }
        for candidates in [[], [endpoint(phone, participant: "guest")],
                           [endpoint(phone, participant: "owner", current: false)],
                           [endpoint(phone, participant: "owner"), endpoint(other, participant: "owner")]] {
            var receipt: MCPToolResult?
            service.open(sessionID: SessionID(), participantID: "owner", endpoints: candidates, publish: {
                XCTFail("No publication without exactly one intended phone")
                throw SessionActionStore.Refusal(message: "Unexpected")
            }, completion: { receipt = $0 })
            XCTAssertEqual(receipt?.isError, true)
        }
    }

    func testTimeoutIsUnconfirmedAndDoesNotResend() async throws {
        let service = SessionIOSInstallService(receiptTimeout: .milliseconds(5)), phone = NSObject()
        let done = expectation(description: "timeout")
        var sends = 0
        service.open(sessionID: SessionID(), participantID: "owner", endpoints: [
            .init(id: ObjectIdentifier(phone), participantID: "owner", isCurrent: { true }, send: { _ in sends += 1 })
        ], publish: {
            RemoteSessionActions(publicationID: UUID().uuidString,
                expiresAt: Date().timeIntervalSince1970 + 300, actions: [self.action])
        }, completion: { result in
            XCTAssertTrue(result.isError)
            XCTAssertTrue(result.text.contains("unconfirmed"))
            done.fulfill()
        })
        await fulfillment(of: [done], timeout: 1)
        XCTAssertEqual(sends, 1)
    }

    func testThousandRequestsKeepOnlySixteenPendingReceipts() {
        let service = SessionIOSInstallService()
        let phones = (0..<1_000).map { _ in NSObject() }
        var sends = 0, publications = 0, completions = 0
        for phone in phones {
            service.open(sessionID: SessionID(), participantID: "owner", endpoints: [
                .init(id: ObjectIdentifier(phone), participantID: "owner", isCurrent: { true }, send: { _ in sends += 1 })
            ], publish: {
                publications += 1
                return RemoteSessionActions(publicationID: UUID().uuidString,
                    expiresAt: Date().timeIntervalSince1970 + 300, actions: [self.action])
            }, completion: { _ in completions += 1 })
        }
        XCTAssertEqual(sends, 16)
        XCTAssertEqual(publications, 16)
        XCTAssertEqual(completions, 984)
        for phone in phones { service.disconnect(ObjectIdentifier(phone)) }
        XCTAssertEqual(completions, 1_000, "Disconnect releases every pending receipt exactly once")
    }

    func testToolDiscoveryMakesBuildLinkAndInstallIntentsDistinct() throws {
        let data = Data(#"{"name":"open_ios_install","arguments":{"label":"Test app","install_url":"itms-services://?action=download-manifest&url=https%3A%2F%2Fexample.com%2Fmanifest.plist","expires_in_seconds":300}}"#.utf8)
        let call = try JSONDecoder().decode(MCPToolCallParameters.self, from: data)
        let arguments: OpenIOSInstallArguments = try requireToolArguments(call.call, tool: .openIOSInstall)
        XCTAssertEqual(arguments.label, "Test app")
        XCTAssertTrue(MCPTools.sessionTools.contains("open_ios_install"))
        XCTAssertTrue(MCPRemoteSessionToolScope.reaches(.openIOSInstall))
        XCTAssertTrue(MCPBuiltInToolRegistry.issues.isEmpty)
        let descriptor = try XCTUnwrap(MCPBuiltInToolRegistry.descriptor(for: .openIOSInstall))
        for phrase in ["build only", "explicitly asks", "do not automatically retry", "NEVER completed installation"] {
            XCTAssertTrue(descriptor.definition.description.contains(phrase), phrase)
        }
    }
}
