import CoreTransferable
import Foundation
import ThreadingPeerTransport
import ThreadingRemoteKit
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import ThreadingMobile

/// A shared chat has to open in the app that holds the pin.
///
/// The invitation points at a private door on somebody's LAN or tailnet and carries this Mac's
/// certificate fingerprint in its fragment. Sent as the bare `https` URL it opened in Safari,
/// which can only offer the certificate interstitial, because the pin lives in this app. These
/// assertions hold the three things that make the app route work: the scheme is registered, the
/// two payload forms mean the same thing, and a delivered URL reaches the accept path.
@MainActor
final class MobileInvitationRouteTests: XCTestCase {
    /// A 26-character base32 pairing code. `A` is zero in that alphabet, so the two bits left
    /// over from 130 are zero and the code decodes to the 16 bytes `RemoteHostPin` requires.
    private let fingerprint = String(repeating: "A", count: 26)

    func testUsedHostedInvitationShowsAnInvitationMessage() {
        for error: Error in [
            PeerRendezvousError.unauthorized,
            PeerRendezvousError.invalidCredential,
            PeerControlPlaneError.invalidCredential,
        ] {
            XCTAssertEqual(
                MobileInvitationFailureMessage.text(for: error, hostedInvitation: true),
                MobileL10n.string("This invitation is expired or already used.")
            )
        }
        XCTAssertEqual(
            MobileInvitationFailureMessage.text(
                for: PeerRendezvousError.hostOffline,
                hostedInvitation: true
            ),
            PeerRendezvousError.hostOffline.localizedDescription
        )
    }

    private func makeLink(
        origin: String = "https://192.168.1.181:8760",
        token: String = "invitation-bearer"
    ) throws -> RemoteConnectionLink {
        try XCTUnwrap(RemoteConnectionLink(
            baseURL: try XCTUnwrap(URL(string: origin)),
            token: token,
            pinnedFingerprintCode: fingerprint
        ))
    }

    func testCellularHintAppliesOnlyToPrivateAddressWithoutWiFi() throws {
        let cellular = MobileNetworkPathSummary(status: .satisfied, usesCellular: true)
        let wifi = MobileNetworkPathSummary(
            status: .satisfied, usesWiFi: true, usesCellular: true
        )
        let local = MobileInvitationRoute(payload: try makeLink().appOpenPayload)
        let publicHost = MobileInvitationRoute(payload: try makeLink(
            origin: "https://example.com:8760"
        ).shareURL.absoluteString)

        XCTAssertNotNil(MobilePairingNetworkHint.text(for: local, path: cellular))
        XCTAssertNil(MobilePairingNetworkHint.text(for: local, path: wifi))
        XCTAssertNil(MobilePairingNetworkHint.text(for: local, path: nil))
        XCTAssertNil(MobilePairingNetworkHint.text(for: local, path: .init(status: .unsatisfied)))
        XCTAssertNil(MobilePairingNetworkHint.text(for: publicHost, path: cellular))
    }

    // MARK: - The scheme the invitation is addressed to

    func testTheBuiltAppRegistersTheThreadingScheme() throws {
        let types = try XCTUnwrap(
            Bundle.main.infoDictionary?["CFBundleURLTypes"] as? [[String: Any]],
            "without a registered scheme a tapped invitation opens nothing"
        )
        let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }

        XCTAssertTrue(
            schemes.contains("threading"),
            "the QR payloads already say THREADING://PAIR; a tap has to reach the same app"
        )
    }

    // MARK: - One parser, two forms

    func testTheAppFormAndTheWebFormResolveToTheSameInvitation() throws {
        let link = try makeLink()

        let fromWeb = try XCTUnwrap(MobileInvitationRoute(payload: link.shareURL.absoluteString))
        let fromApp = try XCTUnwrap(MobileInvitationRoute(payload: link.appOpenPayload))

        guard case .connection(let web) = fromWeb, case .connection(let app) = fromApp else {
            return XCTFail("both forms name a private door")
        }
        XCTAssertEqual(web, app, "the wrapper carries the same URL, fragment and all")
        XCTAssertEqual(app.pinnedFingerprintCode, fingerprint)
        XCTAssertEqual(app.token, "invitation-bearer")
    }

    func testTheQRPairingPayloadStillReachesTheSameRoute() throws {
        let hosted = try XCTUnwrap(HostedPairingLink(
            serviceURL: try XCTUnwrap(URL(string: "https://rendezvous.example")),
            hostID: "host-1",
            deviceID: "device-1",
            rendezvousCredential: "credential",
            bootstrapToken: "bootstrap",
            expiresAt: Date().addingTimeInterval(600)
        ))

        guard case .hostedPairing? = MobileInvitationRoute(payload: hosted.scannablePayload) else {
            return XCTFail("the scanner and a tapped link share one parser")
        }
    }

    /// The application's own rule, not the wire's: pairing over plain HTTP would hand the bearer
    /// to the network the invitation crossed.
    func testAPlainHTTPDoorIsRefused() throws {
        let insecure = try XCTUnwrap(RemoteConnectionLink(
            baseURL: try XCTUnwrap(URL(string: "http://192.168.1.181:8760")),
            token: "invitation-bearer"
        ))

        XCTAssertNil(MobileInvitationRoute(payload: insecure.shareURL.absoluteString))
        XCTAssertNil(MobileInvitationRoute(payload: insecure.appOpenPayload))
    }

    func testSomethingThatIsNotAnInvitationIsNotRouted() throws {
        XCTAssertNil(MobileInvitationRoute(payload: "https://example.com"))
        XCTAssertNil(MobileInvitationRoute(payload: "threading://join#not-base64url!!"))
        XCTAssertNil(MobileInvitationRoute(url: try XCTUnwrap(URL(string: "mailto:a@b.c"))))
    }

    // MARK: - A delivered URL reaches the accept path

    func testADeliveredInvitationOpensThePairingScreenCarryingItsPayload() throws {
        let link = try makeLink()
        let model = RemoteAppModel()
        XCTAssertFalse(model.isPairing)

        let handled = model.open(try XCTUnwrap(URL(string: link.appOpenPayload)))

        XCTAssertTrue(handled, "the scene stops at the first URL that was ours")
        XCTAssertTrue(model.isPairing, "the pairing screen is where an invitation is accepted")
        XCTAssertEqual(
            model.pendingInvitation,
            link.appOpenPayload,
            "the payload waits for the screen rather than being accepted invisibly"
        )
    }

    func testAnInvitationIsHandedOverExactlyOnce() throws {
        let link = try makeLink()
        let model = RemoteAppModel()
        model.open(try XCTUnwrap(URL(string: link.appOpenPayload)))

        XCTAssertEqual(model.takePendingInvitation(), link.appOpenPayload)
        XCTAssertNil(model.takePendingInvitation(), "a consumed invitation is not paired twice")
        XCTAssertNil(model.pendingInvitation)
    }

    func testAURLThatIsNotOursIsLeftAlone() throws {
        let model = RemoteAppModel()

        XCTAssertFalse(model.open(try XCTUnwrap(URL(string: "https://example.com"))))
        XCTAssertFalse(model.isPairing)
        XCTAssertNil(model.pendingInvitation)
    }

    // MARK: - What the recipient is sent

    func testSharingAndCopyingUseOneURLWithTheCompleteInvitationFragment() throws {
        let link = try makeLink(token: String(repeating: "aB09-_", count: 8))
        let url = SharedSessionLinkCopy.sharedURL(for: link.shareURL)
        XCTAssertEqual(url.absoluteString, SharedSessionLinkCopy.sharedText(for: link.shareURL))
        XCTAssertEqual(url.host, "remote.threading.codes")
        guard case .connection(let parsed)? = MobileInvitationRoute(url: url) else {
            return XCTFail("the shared URL must carry the complete pinned invitation")
        }
        XCTAssertEqual(parsed, link)

        let pasteboard = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: pasteboard.name) }
        pasteboard.url = url

        XCTAssertTrue(pasteboard.hasURLs)
        XCTAssertEqual(pasteboard.url, url)
        let copied = try XCTUnwrap(pasteboard.string)
        XCTAssertEqual(copied, url.absoluteString)
        XCTAssertEqual(RemoteInvitation(payload: copied), .connection(link))
    }

    func testHostedInvitationSharingExportsAURLWithTheWholeEnvelope() async throws {
        let hosted = try XCTUnwrap(HostedPairingLink(
            serviceURL: RemoteInvitationWebLink.developmentOrigin,
            hostID: "mac", deviceID: "invite-1",
            rendezvousCredential: String(repeating: "transport-_", count: 16),
            bootstrapToken: String(repeating: "chat-only-_", count: 8),
            expiresAt: Date(timeIntervalSince1970:
                Date().addingTimeInterval(600).timeIntervalSince1970.rounded(.down))))
        let minted = try XCTUnwrap(RemoteInvitationWebLink.url(
            appPayload: hosted.scannablePayload, origin: RemoteInvitationWebLink.developmentOrigin))
        let shared = SharedSessionLinkCopy.sharedURL(for: minted)
        XCTAssertEqual(shared, minted)
        guard case .hostedPairing(let parsed)? = MobileInvitationRoute(url: shared) else {
            return XCTFail("the shared URL must carry the complete hosted invitation")
        }
        XCTAssertEqual(parsed, hosted)

        let provider = NSItemProvider()
        provider.register(shared)
        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(UTType.url.identifier))
        let exported: URL = try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadTransferable(type: URL.self) { continuation.resume(with: $0) }
        }
        XCTAssertEqual(exported, minted)
        XCTAssertEqual(RemoteInvitation(payload: exported.absoluteString), .hostedPairing(hosted))
    }

    func testSharedHostedInvitationRemainsOneDetectedLinkInsideAMessage() throws {
        let hosted = try XCTUnwrap(HostedPairingLink(
            serviceURL: RemoteInvitationWebLink.productionOrigin,
            hostID: "11111111-2222-3333-4444-555555555555",
            deviceID: "invite-11111111-2222-3333-4444-555555555555",
            rendezvousCredential: String(repeating: "r", count: 43),
            bootstrapToken: String(repeating: "b", count: 43),
            expiresAt: Date(timeIntervalSince1970:
                Date().addingTimeInterval(600).timeIntervalSince1970.rounded(.down))))
        let minted = try XCTUnwrap(RemoteInvitationWebLink.url(appPayload: hosted.scannablePayload))
        var legacy = try XCTUnwrap(URLComponents(url: minted, resolvingAgainstBaseURL: false))
        let unescapedFragment = legacy.fragment
        legacy.fragment = unescapedFragment
        let introduction = "Your invitation:\n"
        let detector = try NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

        for invitation in [minted, try XCTUnwrap(legacy.url)] {
            let shared = SharedSessionLinkCopy.sharedURL(for: invitation)
            let message = introduction + shared.absoluteString
            let match = try XCTUnwrap(detector.firstMatch(
                in: message, range: NSRange(location: 0, length: message.utf16.count)))
            XCTAssertEqual(match.range, NSRange(
                location: introduction.utf16.count, length: shared.absoluteString.utf16.count))
            let detected = try XCTUnwrap(match.url)
            guard case .hostedPairing(let parsed)? = MobileInvitationRoute(url: detected) else {
                return XCTFail("the detected URL must carry the complete hosted invitation")
            }
            XCTAssertEqual(parsed, hosted)
        }
    }

    func testSharedHTTPSLinkOpensThePairingScreenAndPreservesThePin() throws {
        let link = try makeLink()
        let text = SharedSessionLinkCopy.sharedText(for: link.shareURL)
        XCTAssertFalse(text.contains("\n"))
        let url = try XCTUnwrap(URL(string: text))
        XCTAssertEqual(url.scheme, "https")
        guard case .connection(let parsed)? = MobileInvitationRoute(url: url) else {
            return XCTFail("the universal link must resolve to the pinned invitation")
        }
        XCTAssertEqual(parsed, link)
        let model = RemoteAppModel()
        XCTAssertTrue(model.open(url))
        XCTAssertTrue(model.isPairing)
        XCTAssertEqual(model.takePendingInvitation(), text)
        XCTAssertNil(model.takePendingInvitation())
    }

    func testHostedGuestUniversalLinkReachesHostedAcceptance() throws {
        let hosted = try XCTUnwrap(HostedPairingLink(serviceURL: RemoteInvitationWebLink.developmentOrigin,
            hostID: "mac", deviceID: "invite-1", rendezvousCredential: "transport",
            bootstrapToken: "chat-only", expiresAt: Date().addingTimeInterval(600)))
        let url = try XCTUnwrap(RemoteInvitationWebLink.url(appPayload: hosted.scannablePayload,
            origin: RemoteInvitationWebLink.developmentOrigin))
        guard case .hostedPairing(let route)? = MobileInvitationRoute(url: url) else {
            return XCTFail("guest invitations must negotiate Hosted Direct before redeeming")
        }
        XCTAssertEqual(route.bootstrapToken, "chat-only")
        XCTAssertEqual(route.deviceID, "invite-1")
        let model = RemoteAppModel()
        XCTAssertTrue(model.open(url))
        XCTAssertEqual(model.pendingInvitation, url.absoluteString)
    }

    func testGuestTransportIdentitySurvivesPersistenceAndIsSeparatePerMembership() throws {
        let guest = PairedRemoteHost(id: "mac:share:membership", hostID: "mac", shareID: "membership",
            scope: "session", name: "Mac", link: try makeLink(), lastConnectedAt: Date())
        let restored = try JSONDecoder().decode(PairedRemoteHost.self, from: JSONEncoder().encode(guest))
        XCTAssertFalse(restored.isOwnerDevice)
        XCTAssertEqual(restored.hostedDeviceID, "guest-membership")
        var other = restored
        other.shareID = "other"
        XCTAssertNotEqual(other.hostedDeviceID, restored.hostedDeviceID)
        var owner = restored
        owner.scope = "all"
        XCTAssertEqual(owner.hostedDeviceID, RemoteDeviceIdentity.current)
        XCTAssertNotEqual(owner.hostedDeviceID, restored.hostedDeviceID)
    }

    // MARK: - A Linked Workroom invitation answered by signing in

    private func memberInvitation(
        expiresAt: Date = Date(timeIntervalSince1970: Date().addingTimeInterval(600).timeIntervalSince1970.rounded(.down)),
        now: Date = Date(),
        hostName: String? = "Studio"
    ) throws -> HostedMemberInvitation {
        try XCTUnwrap(HostedMemberInvitation(
            serviceURL: RemoteInvitationWebLink.productionOrigin, hostID: "mac", hostName: hostName,
            invitation: "th_invite_" + String(repeating: "A", count: 43), expiresAt: expiresAt,
            pinnedFingerprintCode: fingerprint, now: now))
    }

    func testAMemberInvitationReachesThePairingScreenFromTheAppAndTheWebForm() throws {
        let invitation = try memberInvitation()
        guard case .memberInvitation(let scanned)? = MobileInvitationRoute(payload: invitation.scannablePayload) else {
            return XCTFail("a scanned member invitation is a member invitation")
        }
        XCTAssertEqual(scanned, invitation)

        let web = try XCTUnwrap(RemoteInvitationWebLink.url(appPayload: invitation.scannablePayload))
        guard case .memberInvitation(let tapped)? = MobileInvitationRoute(url: web) else {
            return XCTFail("the /join link carries the same invitation")
        }
        XCTAssertEqual(tapped, invitation)

        let model = RemoteAppModel()
        XCTAssertTrue(model.open(web))
        XCTAssertTrue(model.isPairing)
        XCTAssertEqual(model.takePendingInvitation(), web.absoluteString)
    }

    /// The wire refuses an expired invitation outright. The person was sent it, though, so the
    /// app still recognises it and says it expired instead of calling the link invalid.
    func testAnExpiredMemberInvitationIsStillRoutedSoItCanBeRefusedInWords() throws {
        let expired = try memberInvitation(expiresAt: Date().addingTimeInterval(-60),
                                           now: Date().addingTimeInterval(-3600))
        XCTAssertNil(RemoteInvitation(payload: expired.scannablePayload))
        guard case .memberInvitation(let routed)? = MobileInvitationRoute(payload: expired.scannablePayload) else {
            return XCTFail("an expired invitation still opens the pairing screen")
        }
        XCTAssertTrue(routed.isExpired)
        let model = RemoteAppModel()
        XCTAssertTrue(model.open(try XCTUnwrap(URL(string: expired.scannablePayload))))

        let ancient = try memberInvitation(expiresAt: Date().addingTimeInterval(-380 * 24 * 3600),
                                           now: Date().addingTimeInterval(-400 * 24 * 3600))
        XCTAssertNil(MobileInvitationRoute(payload: ancient.scannablePayload),
                     "older than any invitation could last, it is just an invalid link")
        XCTAssertEqual(MobileAccount.words(for: MobileAccount.Failure.invitationExpired),
                       MobileL10n.string("This invitation has expired. Ask for a new one."))
    }

    func testTheSignInStepNamesWhoIsAsking() throws {
        XCTAssertEqual(PairingView.signInTitle(for: try memberInvitation(hostName: "Studio")),
                       MobileL10n.string("Sign in to answer questions from %@", "Studio"))
        XCTAssertEqual(PairingView.signInTitle(for: try memberInvitation(hostName: nil)),
                       MobileL10n.string("Sign in to answer questions from this Mac"))
    }

    func testAMemberInvitationFailsInTheAccountsWordsThenAHostedPairings() {
        XCTAssertEqual(
            MobileInvitationFailureMessage.text(
                forMemberInvitation: PeerControlPlaneError.rejected(status: 409, code: "invitationClaimed")
            ),
            MobileL10n.string("This invitation was already accepted with another Apple Account.")
        )
        XCTAssertEqual(MobileInvitationFailureMessage.text(forMemberInvitation: MobileAccount.Failure.membershipEnded),
                       MobileL10n.string("This Linked Workroom no longer includes you."))
        XCTAssertEqual(MobileInvitationFailureMessage.text(forMemberInvitation: PeerRendezvousError.unauthorized),
                       MobileL10n.string("This invitation is expired or already used."))
    }

    /// The three readers of `hostedDeviceID` — the tunnel, push registration and renewal — agree
    /// because they read this one value: an account-held membership is this iPhone itself.
    func testAMembershipHeldThroughTheAccountIsThisIPhoneAndAnOlderRecordStillReads() throws {
        let older = """
        [{"id":"mac:share:member","hostID":"mac","shareID":"member","scope":"workroom","name":"Studio",
          "link":{"baseURL":"https://127.0.0.1:52000/","token":"\(String(repeating: "t", count: 43))",
                  "pinnedFingerprintCode":"\(fingerprint)"},
          "lastConnectedAt":800000000,"hostedServiceURL":"https://remote.threading.codes",
          "hostedCredential":{"hostID":"mac","deviceID":"guest-member","credential":"th_device_x",
                              "expiresAt":800003600},
          "identityWasPaired":true}]
        """
        let restored = try XCTUnwrap(JSONDecoder().decode([PairedRemoteHost].self, from: Data(older.utf8)).first)
        XCTAssertNil(restored.accountID)
        XCTAssertFalse(restored.isAccountMembership)
        XCTAssertTrue(restored.isWorkroomParticipant)
        XCTAssertEqual(restored.hostedDeviceID, "guest-member")

        var held = restored
        held.accountID = "acct_owner"
        let reread = try JSONDecoder().decode(PairedRemoteHost.self, from: JSONEncoder().encode(held))
        XCTAssertEqual(reread.accountID, "acct_owner")
        XCTAssertTrue(reread.isAccountMembership)
        XCTAssertTrue(reread.isWorkroomParticipant, "the switcher, inbox, badge and Leave treat it as before")
        XCTAssertEqual(reread.hostedDeviceID, RemoteDeviceIdentity.current)
    }

    // MARK: - The words on the link-ready sheet

    /// The closing line used to be built by concatenating two literals, which is a `String`
    /// expression rather than a literal, so SwiftUI chose `Text(verbatim:)` and the sentence
    /// appeared in English inside a Swedish app while its translation sat in the catalog unused.
    func testTheSheetsSentencesAreTranslatedRatherThanEnglishSourceText() throws {
        let swedish = try XCTUnwrap(Bundle.main.path(forResource: "sv", ofType: "lproj").map {
            Bundle(path: $0)
        } ?? nil)

        for key in [
            "The invite works once. After acceptance, access lasts until you stop sharing "
                + "and never extends to another chat.",
            "Open in the Threading app. Works for someone on your Wi-Fi or tailnet.",
            "Can view “%@”",
            "Can collaborate in “%@”",
            "Can collaborate in “%@” and approve requests",
        ] {
            let translated = swedish.localizedString(
                forKey: key,
                value: key,
                table: "Localizable"
            )
            XCTAssertNotEqual(translated, key, "missing Swedish for: \(key)")
        }
    }

    func testTheGrantLineNamesTheChatItGrants() {
        XCTAssertTrue(
            SharedSessionLinkCopy.grant(
                chatTitle: "LANDING",
                capability: .view,
                canApprovePermissions: false
            ).contains("LANDING")
        )
        XCTAssertNotEqual(
            SharedSessionLinkCopy.grant(
                chatTitle: "LANDING",
                capability: .interact,
                canApprovePermissions: true
            ),
            SharedSessionLinkCopy.grant(
                chatTitle: "LANDING",
                capability: .interact,
                canApprovePermissions: false
            ),
            "approval is a separate right and the sheet has to say so"
        )
    }
}
