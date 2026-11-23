import CryptoKit
import XCTest
import ThreadingRemoteKit
@testable import ThreadingMobile

@MainActor
final class MobileSecretApprovalsTests: XCTestCase {
    /// The phone and the Mac show one fingerprint for the enrolled key, so a person can compare
    /// them by eye. Same bytes in, same sixteen hex digits out, grouped in fours.
    func testTheCodeFieldKeepsEightDigitsInTwoGroups() {
        XCTAssertEqual(MobileSecretApprovals.formatted("12345678"), "1234 5678")
        XCTAssertEqual(MobileSecretApprovals.formatted("1234 5678"), "1234 5678")
        XCTAssertEqual(MobileSecretApprovals.formatted("12a34-5678 99"), "1234 5678")
        XCTAssertEqual(MobileSecretApprovals.formatted("123"), "123")
        XCTAssertEqual(MobileSecretApprovals.digits("1234 5678"), "12345678")
    }

    /// keyvault writes `label: value` lines; the phone shows those as rows and anything else whole,
    /// so a value with its own colons, or a sentence that happens to hold one, is never split.
    func testOnlyAShortLabelBeforeTheFirstColonBecomesARow() {
        XCTAssertEqual(MobileSecretApprovals.labelled("reason: sign the 1.4 update")?.label, "reason")
        XCTAssertEqual(MobileSecretApprovals.labelled("reason: sign the 1.4 update")?.value, "sign the 1.4 update")
        XCTAssertEqual(MobileSecretApprovals.labelled("runs: sh -c 'a: b'")?.value, "sh -c 'a: b'")
        XCTAssertEqual(MobileSecretApprovals.labelled("asked by: bash<claude")?.label, "asked by")
        XCTAssertNil(MobileSecretApprovals.labelled("AuthKey_ABCDE12345.p8"))
        XCTAssertNil(MobileSecretApprovals.labelled("a sentence long enough to be prose: not a label"))
        XCTAssertNil(MobileSecretApprovals.labelled("item: "))
    }

    func testTheCountdownNeverGoesBelowZero() {
        let now = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(MobileSecretApprovals.remaining(until: 1_095, now: now), "1:35")
        XCTAssertEqual(MobileSecretApprovals.remaining(until: 990, now: now), "0:00")
    }

    func testEveryEvidenceStateResolves() {
        XCTAssertEqual(MobileSecretApprovals.Preview.demo("secret-approvals-enroll"), .enroll)
        XCTAssertEqual(MobileSecretApprovals.Preview.demo("secret-approvals-ready"), .ready)
        XCTAssertEqual(MobileSecretApprovals.Preview.demo("secret-approvals-approved"), .approved)
        guard case .request(let request) = MobileSecretApprovals.Preview.demo("secret-approvals-request") else {
            return XCTFail("the request state needs a request")
        }
        XCTAssertTrue(request.isWellFormed, "the evidence request must be one the app would show")
    }

    func testTheFingerprintIsTheMacsFormat() throws {
        let key = try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 0x11, count: 32))
        let fingerprint = MobileSecretApprovalKeys.fingerprint(key.publicKey.x963Representation)
        let expected = SHA256.hash(data: key.publicKey.x963Representation).prefix(8)
            .map { String(format: "%02X", $0) }.joined()
        XCTAssertEqual(fingerprint.replacingOccurrences(of: " ", with: ""), expected)
        XCTAssertEqual(fingerprint.split(separator: " ").count, 4)
    }

    /// Every refusal says that nothing was opened, or what to change; none claims success.
    func testFailuresSayWhatHappenedWithoutClaimingAnApproval() {
        let failures: [Error] = [
            MobileSecretApprovalFailure.preview, MobileSecretApprovalFailure.pairFirst,
            MobileSecretApprovalFailure.directConnectionRequired, MobileSecretApprovalFailure.pinnedConnectionRequired,
            MobileSecretApprovalFailure.invalidCode, MobileSecretApprovalKeys.Failure.faceIDRequired,
            MobileSecretApprovalKeys.Failure.invalidRequest, URLError(.timedOut)
        ]
        let messages = failures.map { MobileSecretApprovals.message(for: $0) }
        XCTAssertEqual(Set(messages).count, messages.count, "each failure has its own explanation")
        for message in messages {
            XCTAssertFalse(message.localizedCaseInsensitiveContains("approved"), message)
        }
    }

    /// An approval needs TLS pinned to this Mac: its network, Tailscale, or native Threading Direct,
    /// whose pin is held for the tunnel's origin. A relay, or any route without a pin, refuses.
    func testOnlyAPinnedRouteMayCarryAnApproval() throws {
        let pins = RemoteHostPinSet(current: RemoteHostFingerprint(certificateDER: Data("this Mac".utf8)).pin)
        let direct = try XCTUnwrap(URL(string: "https://127.0.0.1:59123"))
        let unpinnedDirect = try XCTUnwrap(URL(string: "https://127.0.0.1:59124"))
        let relay = try XCTUnwrap(URL(string: "https://example.trycloudflare.com"))
        // The tunnel's registration holds the pin for as long as it lives, as a tunnel's does.
        let lease = try XCTUnwrap(RemoteClient.pinningDelegate.register(pins, forOrigin: direct))
        let hosted = RemoteClient(link: try XCTUnwrap(RemoteConnectionLink(baseURL: direct, token: "t")),
                                  endpointKind: .hosted)
        try withExtendedLifetime(lease) {
            XCTAssertNoThrow(try hosted.validateSecretApprovalTransport(), "Threading Direct is pinned end to end")
        }

        let unpinned = RemoteClient(link: try XCTUnwrap(RemoteConnectionLink(baseURL: unpinnedDirect, token: "t")),
                                    endpointKind: .hosted)
        XCTAssertThrowsError(try unpinned.validateSecretApprovalTransport()) {
            XCTAssertEqual($0 as? MobileSecretApprovalFailure, .pinnedConnectionRequired)
        }
        let relayed = RemoteClient(link: try XCTUnwrap(RemoteConnectionLink(baseURL: relay, token: "t")),
                                   endpointKind: .relay)
        XCTAssertThrowsError(try relayed.validateSecretApprovalTransport()) {
            XCTAssertEqual($0 as? MobileSecretApprovalFailure, .directConnectionRequired)
        }
    }

    /// The phone refuses to show or sign what the Mac should never have sent.
    func testAnOversizedOrForeignRequestIsNotWellFormed() throws {
        let envelope = try RemoteSecretEnvelope.seal(Data("x".utf8), to: P256.KeyAgreement.PrivateKey().publicKey)
        let oversized = RemoteSecretApproval.Pending(
            id: UUID(), deviceID: "d", expiresAt: 1, client: "keyvault",
            title: String(repeating: "x", count: RemoteSecretApproval.maximumTitleBytes + 1),
            lines: [], requester: "r", envelope: envelope)
        XCTAssertFalse(oversized.isWellFormed)
    }
}
