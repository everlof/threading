import Foundation
import ThreadingRemoteKit
import XCTest
@testable import ThreadingBroadcastKit

/// What the extension makes of what the app shares, before it opens a socket: the chat, the
/// pairing, its doors and its pins, and the words a closed socket ends in.
final class BroadcastSetupTests: XCTestCase {
    private let token = String(repeating: "t", count: 43)
    private let fingerprint = String(repeating: "ab", count: 32)
    private let session = "4B7E0C52-31F4-4E0B-9C41-7B1D2E3F4A5B"
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func testAFreshHandoffAndThePhonesOwnPairingGiveItsLANDoorsInTheAppsOrder() throws {
        let setup = try resolve(owner, try pairings()).get()
        XCTAssertEqual(setup.sessionID, session)
        XCTAssertEqual(setup.deviceID, "phone-1")
        XCTAssertEqual(setup.token, token)
        XCTAssertEqual(setup.pins, RemoteHostPinSet(current: try XCTUnwrap(RemoteHostPin(hex: fingerprint))))
        XCTAssertEqual(setup.routes.map(\.url.absoluteString), [
            "wss://10.0.0.5:8443/ws/broadcast/\(session)",
            "wss://192.168.1.20:8443/ws/broadcast/\(session)",
        ], "the stable door first, then the remembered one; never the tailnet or a cleartext door")
        XCTAssertEqual(setup.routes.map(\.host), ["10.0.0.5", "192.168.1.20"])
    }

    func testAMissingOrStaleHandoffAsksForAChat() throws {
        XCTAssertEqual(resolve(nil, try pairings()), .failure(.notStartedFromChat))
        let stale = RemoteBroadcastHandoff(
            pairingID: "owner",
            sessionID: session,
            writtenAt: now.addingTimeInterval(-RemoteBroadcastHandoff.freshness - 1)
        )
        XCTAssertEqual(resolve(stale, try pairings()), .failure(.notStartedFromChat))
    }

    func testOnlyThePhonesOwnPairingBroadcasts() throws {
        XCTAssertEqual(resolve(handoff(pairingID: "guest"), try pairings()), .failure(.notPaired),
                       "a guest's capability is somebody else's chat")
        XCTAssertEqual(resolve(handoff(pairingID: "forgotten"), try pairings()), .failure(.notPaired))
    }

    func testAPairingWithNothingToCheckTheMacAgainstIsNotUsed() throws {
        XCTAssertEqual(resolve(owner, try pairings(pinned: false)), .failure(.notPaired),
                       "the bearer never goes to a certificate nobody checked")
    }

    func testAPairingWithNoLANDoorHasNoLocalAddress() throws {
        XCTAssertEqual(resolve(owner, try pairings(endpoints: "[]")), .failure(.noLocalAddress))
        XCTAssertEqual(resolve(owner, try pairings(endpoints: nil)), .failure(.noLocalAddress),
                       "a record from before Macs advertised their doors")
    }

    func testWithoutADeviceIDThePairingCannotBeShown() throws {
        XCTAssertEqual(resolve(owner, try pairings(), deviceID: ""), .failure(.credentialsUnavailable))
    }

    func testTheAuthMessageCarriesTheBearerTheDeviceAndTheVersions() throws {
        let setup = try resolve(owner, try pairings()).get()
        let text = try XCTUnwrap(setup.authMessage(deviceName: "iPhone"))
        let message = try JSONDecoder().decode(RemoteClientMessage.self, from: Data(text.utf8))
        XCTAssertEqual(message.type, "auth")
        XCTAssertEqual(message.token, token)
        XCTAssertEqual(message.device, "phone-1")
        XCTAssertEqual(message.deviceName, "iPhone")
        XCTAssertEqual(message.protocolVersion, RemoteProtocol.current)
        XCTAssertEqual(message.protocolMinimum, RemoteProtocol.minimumSupported)
    }

    func testASocketTheMacClosedEndsInItsOwnWords() {
        XCTAssertEqual(BroadcastEnding.closed(code: 4001), .unauthorized)
        XCTAssertEqual(BroadcastEnding.closed(code: 4003), .unauthorized)
        XCTAssertEqual(BroadcastEnding.closed(code: 4002), .updateNeeded)
        XCTAssertEqual(BroadcastEnding.closed(code: 4008), .rateLimited)
        XCTAssertEqual(BroadcastEnding.closed(code: Int(RemoteSimulatorShareClose.ended)), .refused(.endedOnMac))
        for lost in [0, 1000, 1001, 1006, 1011] {
            XCTAssertEqual(BroadcastEnding.closed(code: lost), .lost, "\(lost)")
        }
    }

    // MARK: Helpers

    private var owner: RemoteBroadcastHandoff { handoff(pairingID: "owner") }

    private func resolve(
        _ handoff: RemoteBroadcastHandoff?,
        _ pairings: [RemoteSharedPairing],
        deviceID: String = "phone-1"
    ) -> Result<BroadcastSetup, BroadcastEnding> {
        BroadcastSetup.resolve(handoff: handoff, pairings: pairings, deviceID: deviceID, now: now)
    }

    private func handoff(pairingID: String) -> RemoteBroadcastHandoff {
        RemoteBroadcastHandoff(pairingID: pairingID, sessionID: session, writtenAt: now.addingTimeInterval(-30))
    }

    private func pairings(
        pinned: Bool = true,
        endpoints: String? = """
        [{"kind": "lan", "baseURL": "https://192.168.1.20:8443/", "isStable": false, "identity": "pinned"},
         {"kind": "lan", "baseURL": "http://10.0.0.8:8080/", "isStable": true},
         {"kind": "tailscale", "baseURL": "https://studio.tailnet.ts.net/", "isStable": true, "identity": "pinned"},
         {"kind": "lan", "baseURL": "https://10.0.0.5:8443/", "isStable": true, "identity": "pinned"}]
        """
    ) throws -> [RemoteSharedPairing] {
        let pin = pinned ? #""pinnedFingerprint": "\#(fingerprint)","# : ""
        let doors = endpoints.map { #""endpoints": \#($0), "connectionPolicy": "privateOnly","# } ?? ""
        let data = Data("""
        [{"id": "owner", "name": "Studio Mac", \(pin) \(doors)
          "link": {"baseURL": "https://192.168.1.20:8443/", "token": "\(token)"}},
         {"id": "guest", "shareID": "share-7", "scope": "session", "name": "A Friend's Mac",
          "link": {"baseURL": "https://192.168.1.30:8443/", "token": "\(token)"}}]
        """.utf8)
        return try RemoteSharedPairing.list(from: data)
    }
}
