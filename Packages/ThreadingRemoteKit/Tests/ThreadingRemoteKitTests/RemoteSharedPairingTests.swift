import XCTest

@testable import ThreadingRemoteKit

/// The iPhone app writes its paired Macs and an extension built apart from it reads them, so these
/// tests spell out what the two agree on: the Keychain names, and the record's keys the extension
/// reads while it ignores the rest.
final class RemoteSharedPairingTests: XCTestCase {
    private let current = String(repeating: "ab", count: 32)
    private let next = String(repeating: "cd", count: 32)
    private let scanned = String(repeating: "ef", count: 32)
    private let token = String(repeating: "t", count: 43)

    // MARK: Names

    /// On-device storage: changing one of these strands every pairing an installed phone holds.
    func testTheNamesTheAppAndItsExtensionsShareStayPut() {
        XCTAssertEqual(RemoteAppGroup.identifier, "group.codes.threading.mobile")
        XCTAssertEqual(RemoteSharedKeychainItem.pairedHosts.service, "codes.threading.mobile.remote-hosts")
        XCTAssertEqual(RemoteSharedKeychainItem.pairedHosts.account, "paired-hosts-v1")
        XCTAssertEqual(RemoteSharedKeychainItem.deviceIdentity.service, "codes.threading.mobile.device-identity")
        XCTAssertEqual(RemoteSharedKeychainItem.deviceIdentity.account, "device-id-v1")
    }

    // MARK: Decoding

    func testAPairingReadsTheAppsRecordAndIgnoresEveryOtherKey() throws {
        let code = try XCTUnwrap(RemoteHostFingerprint(hex: scanned)).pairingCode
        let data = Data("""
        [{
          "id": "owner-pairing", "hostID": "mac-1", "name": "Studio Mac",
          "link": {"baseURL": "https://192.168.1.20:8443/", "token": "\(token)", "pinnedFingerprintCode": "\(code)"},
          "lastConnectedAt": 786000000.5,
          "endpoints": [{"kind": "lan", "baseURL": "https://192.168.1.20:8443/", "isStable": true, "identity": "pinned"}],
          "connectionPolicy": "privateOnly",
          "activeEndpointKind": "lan",
          "hostedServiceURL": "https://remote.threading.codes/",
          "hostedCredential": {"hostID": "mac-1", "deviceID": "phone", "credential": "th_device_x", "expiresAt": 786000001},
          "pinnedFingerprint": "\(current)", "nextPinnedFingerprint": "\(next)",
          "identityWasPaired": true,
          "aKeyFromALaterBuild": {"anything": [1, 2, 3]}
        }, {
          "id": "guest-pairing", "shareID": "share-7", "scope": "session", "name": "A Friend's Mac",
          "link": {"baseURL": "https://friend.example.ts.net/", "token": "\(token)"},
          "lastConnectedAt": 786000000
        }]
        """.utf8)

        let pairings = try RemoteSharedPairing.list(from: data)

        XCTAssertEqual(pairings.count, 2)
        let owner = pairings[0]
        XCTAssertEqual(owner.id, "owner-pairing")
        XCTAssertEqual(owner.hostID, "mac-1")
        XCTAssertEqual(owner.name, "Studio Mac")
        XCTAssertTrue(owner.isOwnerDevice)
        XCTAssertEqual(owner.link.baseURL.absoluteString, "https://192.168.1.20:8443/")
        XCTAssertEqual(owner.link.token, token)
        XCTAssertEqual(owner.link.pinnedFingerprintCode, code)
        XCTAssertEqual(owner.connectionPolicy, .privateOnly)
        XCTAssertEqual(owner.lanEndpoints.map(\.baseURL.absoluteString), ["https://192.168.1.20:8443/"])
        XCTAssertEqual(owner.pinnedFingerprint, current)
        XCTAssertEqual(owner.nextPinnedFingerprint, next)

        let guest = pairings[1]
        XCTAssertEqual(guest.id, "guest-pairing")
        XCTAssertNil(guest.hostID)
        XCTAssertFalse(guest.isOwnerDevice)
        XCTAssertNil(guest.endpoints)
        XCTAssertEqual(guest.lanEndpoints, [])
        XCTAssertNil(guest.pinSet)
    }

    func testAPairingWhoseLinkIsNotALinkIsRefusedLikeTheApps() {
        let data = Data("""
        [{"id": "broken", "name": "Mac", "link": {"baseURL": "ftp://mac.local/", "token": "\(token)"}}]
        """.utf8)
        XCTAssertThrowsError(try RemoteSharedPairing.list(from: data))
    }

    // MARK: What an extension asks of it

    func testOnlyAnOwnersOwnScopeIsAnOwnerDevice() throws {
        XCTAssertTrue(try pairing(scope: nil).isOwnerDevice)
        XCTAssertTrue(try pairing(scope: "all").isOwnerDevice)
        XCTAssertFalse(try pairing(scope: "session").isOwnerDevice)
        XCTAssertFalse(try pairing(scope: "workroom").isOwnerDevice)
    }

    func testTheMacsOwnFingerprintLeadsTheScannedCode() throws {
        let scannedPin = try XCTUnwrap(RemoteHostFingerprint(hex: scanned))
        let code = scannedPin.pairingCode

        let learned = try pairing(code: code, pinned: current, nextPinned: next)
        XCTAssertEqual(learned.pinSet, RemoteHostPinSet(
            current: try XCTUnwrap(RemoteHostPin(hex: current)),
            next: try XCTUnwrap(RemoteHostPin(hex: next))
        ))

        let scannedOnly = try pairing(code: code)
        XCTAssertEqual(scannedOnly.pinSet, RemoteHostPinSet(current: try XCTUnwrap(RemoteHostPin(pairingCode: code))))
        XCTAssertTrue(try XCTUnwrap(scannedOnly.pinSet).matches(digest: scannedPin.digest))

        let unreadable = try pairing(code: code, pinned: "not a fingerprint")
        XCTAssertEqual(unreadable.pinSet, scannedOnly.pinSet, "an unreadable stored pin falls back to the code")

        XCTAssertNil(try pairing().pinSet, "a record that was never given anything to check pins nothing")
    }

    /// The same fail-closed selection the app walks: `https` only, the policy's kinds only, stable
    /// doors before the remembered one, and then only the LAN doors among them.
    func testLANEndpointsAreTheAppsSelectionNarrowedToTheLAN() throws {
        let endpoints = """
        [{"kind": "lan", "baseURL": "https://10.0.0.9:8443/", "isStable": false, "identity": "pinned"},
         {"kind": "lan", "baseURL": "http://10.0.0.8:8080/", "isStable": true},
         {"kind": "tailscale", "baseURL": "https://studio.tailnet.ts.net/", "isStable": true},
         {"kind": "vpn", "baseURL": "https://172.16.0.4:8443/", "isStable": true, "identity": "pinned"},
         {"kind": "hosted", "baseURL": "https://remote.threading.codes/", "isStable": true},
         {"kind": "aKindFromALaterMac", "baseURL": "https://10.0.0.7:8443/", "isStable": true},
         {"kind": "lan", "baseURL": "https://10.0.0.5:8443/", "isStable": true, "identity": "pinned"}]
        """
        let record = try pairing(baseURL: "https://10.0.0.9:8443/", endpoints: endpoints)
        XCTAssertEqual(record.lanEndpoints.map(\.baseURL.absoluteString),
                       ["https://10.0.0.5:8443/", "https://10.0.0.9:8443/"])
        XCTAssertTrue(record.lanEndpoints.allSatisfy(\.expectsPinnedIdentity))

        XCTAssertEqual(try pairing(endpoints: "[]").lanEndpoints, [],
                       "an empty list is a Mac that admits no door, never a reason to guess one")
    }

    // MARK: Helpers

    private func pairing(
        scope: String? = nil,
        baseURL: String = "https://192.168.1.20:8443/",
        code: String? = nil,
        pinned: String? = nil,
        nextPinned: String? = nil,
        endpoints: String? = nil
    ) throws -> RemoteSharedPairing {
        var fields = [
            "\"id\": \"record\"",
            "\"name\": \"Mac\"",
            "\"lastConnectedAt\": 786000000",
        ]
        let codeField = code.map { ", \"pinnedFingerprintCode\": \"\($0)\"" } ?? ""
        fields.append("\"link\": {\"baseURL\": \"\(baseURL)\", \"token\": \"\(token)\"\(codeField)}")
        if let scope { fields.append("\"scope\": \"\(scope)\"") }
        if let pinned { fields.append("\"pinnedFingerprint\": \"\(pinned)\"") }
        if let nextPinned { fields.append("\"nextPinnedFingerprint\": \"\(nextPinned)\"") }
        if let endpoints { fields.append("\"endpoints\": \(endpoints)") }
        let data = Data("[{\(fields.joined(separator: ", "))}]".utf8)
        return try XCTUnwrap(RemoteSharedPairing.list(from: data).first)
    }
}
