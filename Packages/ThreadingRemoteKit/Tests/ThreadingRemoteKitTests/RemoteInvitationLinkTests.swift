import XCTest
@testable import ThreadingRemoteKit

final class RemoteInvitationLinkTests: XCTestCase {
    private let fingerprint = String(repeating: "A", count: 26)

    private func makeLink(
        _ origin: String = "https://192.168.1.181:8760",
        token: String = "bearer-token",
        pinned: Bool = true
    ) -> RemoteConnectionLink {
        guard let url = URL(string: origin),
              let link = RemoteConnectionLink(
                  baseURL: url,
                  token: token,
                  pinnedFingerprintCode: pinned ? fingerprint : nil
              ) else {
            preconditionFailure("fixture origin must parse")
        }
        return link
    }

    // MARK: - One parser

    func testJoinPayloadRoundTripsToTheSameLinkAsTheHTTPSForm() throws {
        let link = makeLink()

        let fromWeb = RemoteInvitation(payload: link.shareURL.absoluteString)
        let fromApp = RemoteInvitation(payload: link.appOpenPayload)

        guard case .connection(let web)? = fromWeb, case .connection(let app)? = fromApp else {
            return XCTFail("both forms must resolve to a connection invitation")
        }
        XCTAssertEqual(web, app)
        XCTAssertEqual(app, link)
        XCTAssertEqual(app.pinnedFingerprintCode, fingerprint)
        XCTAssertEqual(app.token, "bearer-token")
    }

    func testJoinPayloadCarriesTheFragmentAndNotTheBearerInTheClear() {
        let link = makeLink()
        let payload = link.appOpenPayload

        XCTAssertTrue(payload.hasPrefix("threading://join#"))
        XCTAssertFalse(payload.contains("bearer-token"))
        XCTAssertFalse(payload.contains("192.168.1.181"))
    }

    func testUnpinnedInvitationAlsoRoundTrips() throws {
        let link = makeLink(pinned: false)

        guard case .connection(let parsed)? = RemoteInvitation(payload: link.appOpenPayload) else {
            return XCTFail("an unpinned invitation still routes to the app")
        }
        XCTAssertEqual(parsed, link)
        XCTAssertNil(parsed.pinnedFingerprintCode)
    }

    func testHostedPairingPayloadStillResolvesThroughTheSameParser() throws {
        let hosted = try XCTUnwrap(HostedPairingLink(
            serviceURL: try XCTUnwrap(URL(string: "https://rendezvous.example")),
            hostID: "host-1",
            deviceID: "device-1",
            rendezvousCredential: "credential",
            bootstrapToken: "bootstrap",
            // Whole seconds: the payload carries the instant as a JSON number, and a fractional
            // date comes back a few microseconds away from the one that went in.
            expiresAt: Date(
                timeIntervalSince1970: Date().addingTimeInterval(600).timeIntervalSince1970
                    .rounded(.down)
            )
        ))

        guard case .hostedPairing(let parsed)? = RemoteInvitation(
            payload: hosted.scannablePayload
        ) else {
            return XCTFail("the QR pairing payload must still parse")
        }
        XCTAssertEqual(parsed, hosted)
    }

    func testRefusesPayloadsThatAreNotInvitations() {
        XCTAssertNil(RemoteInvitation(payload: ""))
        XCTAssertNil(RemoteInvitation(payload: "   "))
        XCTAssertNil(RemoteInvitation(payload: "https://example.com"))
        XCTAssertNil(RemoteInvitation(payload: "threading://join#not-base64url!!"))
        XCTAssertNil(RemoteInvitation(payload: "threading://join"))
        XCTAssertNil(RemoteInvitation(payload: "threading://elsewhere#abc"))
        XCTAssertNil(RemoteInvitation(payload: "threading://join?x=1#abc"))
    }

    func testRefusesAJoinPayloadWrappingSomethingOtherThanAnInvitation() {
        let wrapped = Data("https://example.com/without-a-fragment".utf8)
            .base64URLEncodedString()
        XCTAssertNil(RemoteInvitation(payload: "threading://join#\(wrapped)"))
    }

    func testRefusesAJoinPayloadLargerThanTheCeiling() {
        let oversized = String(repeating: "A", count: RemoteInvitation.maximumEncodedBytes + 1)
        XCTAssertNil(RemoteInvitation(payload: "threading://join#\(oversized)"))
    }

    func testAppSchemeIsRecognisedInEitherCase() {
        XCTAssertTrue(RemoteInvitation.isAppScheme("threading://join#abc"))
        XCTAssertTrue(RemoteInvitation.isAppScheme("THREADING://PAIR#abc"))
        XCTAssertFalse(RemoteInvitation.isAppScheme("https://192.168.1.181:8760/#abc"))
    }

    // MARK: - One composition

    func testSharedTextIsOnePublicHTTPSLink() throws {
        let link = makeLink()
        let text = RemoteInvitationShare.text(for: link, guidance: "ignored")
        let url = try XCTUnwrap(URL(string: text))
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "remote.threading.codes")
        XCTAssertEqual(url.path, "/join")
        XCTAssertNil(url.query)
        XCTAssertFalse(text.contains("\n"))
        XCTAssertEqual(RemoteInvitation(payload: text), .connection(link))
    }

    func testHostedGuestInvitationRoundTripsOnBothAssociatedDomains() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for origin in [RemoteInvitationWebLink.productionOrigin, RemoteInvitationWebLink.developmentOrigin] {
            let hosted = try XCTUnwrap(HostedPairingLink(serviceURL: origin, hostID: "host",
                deviceID: "invite-123", rendezvousCredential: "transport-secret",
                bootstrapToken: "one-chat-secret", expiresAt: now.addingTimeInterval(3600), now: now))
            let url = try XCTUnwrap(RemoteInvitationWebLink.url(appPayload: hosted.scannablePayload, origin: origin))
            XCTAssertEqual(RemoteInvitation(payload: url.absoluteString, now: now), .hostedPairing(hosted))
            XCTAssertNil(RemoteInvitation(payload: url.absoluteString, now: now.addingTimeInterval(3601)))
            XCTAssertEqual(RemoteInvitationShare.text(shareURL: url, guidance: "ignored"), url.absoluteString)
        }
    }

    // MARK: - Member invitations

    private static let memberCode = "th_invite_" + String(repeating: "a", count: 43)

    private func memberInvitation(
        expiresAt: Date,
        hostName: String? = "David's MacBook",
        now: Date
    ) throws -> HostedMemberInvitation {
        try XCTUnwrap(HostedMemberInvitation(
            serviceURL: RemoteInvitationWebLink.productionOrigin, hostID: "host-1", hostName: hostName,
            invitation: Self.memberCode, expiresAt: expiresAt, pinnedFingerprintCode: fingerprint, now: now))
    }

    /// A member invitation is claimed by signing in, so it carries a code and the Mac's pin but
    /// no credential, and it arrives through the same `/join` web link as every other invitation.
    func testAMemberInvitationRoundTripsThroughTheWebLink() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let invitation = try memberInvitation(expiresAt: now.addingTimeInterval(7 * 24 * 3600), now: now)
        XCTAssertEqual(HostedMemberInvitation(string: invitation.scannablePayload, now: now), invitation)

        let url = try XCTUnwrap(RemoteInvitationWebLink.url(appPayload: invitation.scannablePayload))
        XCTAssertEqual(RemoteInvitation(payload: url.absoluteString, now: now), .memberInvitation(invitation))
        XCTAssertEqual(RemoteInvitation(payload: invitation.scannablePayload, now: now), .memberInvitation(invitation))
        XCTAssertNil(RemoteInvitation(payload: url.absoluteString, now: now.addingTimeInterval(8 * 24 * 3600)),
                     "an expired invitation still parsed")

        let nameless = try memberInvitation(expiresAt: now.addingTimeInterval(60), hostName: nil, now: now)
        XCTAssertEqual(HostedMemberInvitation(string: nameless.scannablePayload, now: now), nameless)
    }

    /// The payload is the pairing link's shape at version 3, so the page and the universal link
    /// need nothing new — and an app built before member invitations refuses it outright instead
    /// of reading it as a pairing link with an empty credential.
    func testAnOlderPairingParserRefusesAMemberInvitation() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let invitation = try memberInvitation(expiresAt: now.addingTimeInterval(600), now: now)
        XCTAssertTrue(invitation.scannablePayload.hasPrefix("THREADING://PAIR#"))
        XCTAssertNil(HostedPairingLink(string: invitation.scannablePayload, now: now))
        let pairing = try XCTUnwrap(HostedPairingLink(
            serviceURL: RemoteInvitationWebLink.productionOrigin, hostID: "host-1", deviceID: "invite-1",
            rendezvousCredential: "transport-secret", bootstrapToken: "bootstrap",
            expiresAt: now.addingTimeInterval(600), pinnedFingerprintCode: fingerprint, purpose: .workroom, now: now))
        XCTAssertNil(HostedMemberInvitation(string: pairing.scannablePayload, now: now))
    }

    func testAMemberInvitationNeedsItsCodeAndPin() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expiry = now.addingTimeInterval(600)
        let origin = RemoteInvitationWebLink.productionOrigin
        for code in ["th_invite_short", "th_claim_" + String(repeating: "a", count: 43),
                     "th_invite_" + String(repeating: "!", count: 43), ""] {
            XCTAssertNil(HostedMemberInvitation(serviceURL: origin, hostID: "host-1", hostName: nil, invitation: code,
                                                expiresAt: expiry, pinnedFingerprintCode: fingerprint, now: now), code)
        }
        XCTAssertNil(HostedMemberInvitation(serviceURL: origin, hostID: "host-1", hostName: nil,
                                            invitation: Self.memberCode, expiresAt: expiry,
                                            pinnedFingerprintCode: "not-a-pin", now: now))
        XCTAssertNil(HostedMemberInvitation(serviceURL: origin, hostID: "host 1", hostName: nil,
                                            invitation: Self.memberCode, expiresAt: expiry,
                                            pinnedFingerprintCode: fingerprint, now: now))
        XCTAssertNil(HostedMemberInvitation(serviceURL: origin, hostID: "host-1", hostName: "line\nbreak",
                                            invitation: Self.memberCode, expiresAt: expiry,
                                            pinnedFingerprintCode: fingerprint, now: now))
        XCTAssertNil(HostedMemberInvitation(serviceURL: try! XCTUnwrap(URL(string: "http://remote.example")),
                                            hostID: "host-1", hostName: nil, invitation: Self.memberCode,
                                            expiresAt: expiry, pinnedFingerprintCode: fingerprint, now: now))
        XCTAssertNil(HostedMemberInvitation(serviceURL: origin, hostID: "host-1", hostName: nil,
                                            invitation: Self.memberCode, expiresAt: now,
                                            pinnedFingerprintCode: fingerprint, now: now))
    }

    #if canImport(Darwin)
    /// The invitation page offers a workroom invitation only to the app, so the link says what
    /// it is for. Every link minted before that carries no purpose and still reads as a chat, and
    /// a purpose this build does not know is ignored rather than refused.
    func testAWorkroomInvitationSaysWhatItIsForAndOtherLinksStillRead() throws {
        let expiry = Date(timeIntervalSince1970: Date().addingTimeInterval(600).timeIntervalSince1970.rounded(.down))
        let workroom = try XCTUnwrap(HostedPairingLink(
            serviceURL: RemoteInvitationWebLink.productionOrigin, hostID: "host", deviceID: "invite-1",
            rendezvousCredential: "transport-secret", bootstrapToken: "workroom-secret",
            expiresAt: expiry, pinnedFingerprintCode: fingerprint, purpose: .workroom))
        let decoded = try XCTUnwrap(HostedPairingLink(string: workroom.scannablePayload))
        XCTAssertEqual(decoded, workroom)
        XCTAssertEqual(decoded.purpose, .workroom)

        let chat = try XCTUnwrap(HostedPairingLink(
            serviceURL: RemoteInvitationWebLink.productionOrigin, hostID: "host", deviceID: "invite-2",
            rendezvousCredential: "transport-secret", bootstrapToken: "chat-secret",
            expiresAt: expiry, pinnedFingerprintCode: fingerprint))
        XCTAssertFalse(chat.scannablePayload.contains(Self.purposeKey), "a chat link grew a purpose")
        XCTAssertNil(try XCTUnwrap(HostedPairingLink(string: chat.scannablePayload)).purpose)

        let future = try Self.payload(of: workroom, settingPurpose: "something-later")
        let read = try XCTUnwrap(HostedPairingLink(string: future), "an unknown purpose refused the link")
        XCTAssertNil(read.purpose)
        XCTAssertEqual(read.bootstrapToken, "workroom-secret")
    }

    private static let purposeKey = "\"k\""

    /// The link's own payload with its purpose replaced, as a later build might write it.
    private static func payload(of link: HostedPairingLink, settingPurpose purpose: String) throws -> String {
        let prefix = "THREADING://PAIR#"
        let encoded = String(link.scannablePayload.dropFirst(prefix.count))
        var padded = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while padded.count % 4 != 0 { padded += "=" }
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: XCTUnwrap(Data(base64Encoded: padded))) as? [String: Any])
        object["k"] = purpose
        let data = try JSONSerialization.data(withJSONObject: object)
        let base64URL = data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return prefix + base64URL
    }

    func testHostedInvitationRemainsOneDetectedURLInsideAMessage() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let introduction = "Your invitation:\n"
        let detector = try NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        for credentialLength in [43, 4096] {
            let hosted = try XCTUnwrap(HostedPairingLink(
                serviceURL: RemoteInvitationWebLink.productionOrigin,
                hostID: "11111111-2222-3333-4444-555555555555",
                deviceID: "invite-11111111-2222-3333-4444-555555555555",
                rendezvousCredential: String(repeating: "r", count: credentialLength),
                bootstrapToken: String(repeating: "b", count: 43),
                expiresAt: now.addingTimeInterval(3600), now: now))
            let minted = try XCTUnwrap(RemoteInvitationWebLink.url(appPayload: hosted.scannablePayload))
            var legacy = try XCTUnwrap(URLComponents(url: minted, resolvingAgainstBaseURL: false))
            let unescapedFragment = legacy.fragment
            legacy.fragment = unescapedFragment

            for url in [minted, try XCTUnwrap(legacy.url)] {
                let copied = RemoteInvitationShare.text(shareURL: url, guidance: "ignored")
                let message = introduction + copied
                let match = try XCTUnwrap(detector.firstMatch(
                    in: message, range: NSRange(location: 0, length: message.utf16.count)))
                XCTAssertEqual(match.range, NSRange(
                    location: introduction.utf16.count, length: copied.utf16.count))
                let detected = try XCTUnwrap(match.url)
                XCTAssertEqual(RemoteInvitation(payload: detected.absoluteString, now: now), .hostedPairing(hosted))
            }
        }
    }
    #endif

    func testPublicWrapperRejectsUnknownDomainsCredentialsQueriesAndOversizedInput() throws {
        let url = try XCTUnwrap(RemoteInvitationWebLink.url(appPayload: makeLink().appOpenPayload))
        for bad in [
            url.absoluteString.replacingOccurrences(of: "remote.threading.codes", with: "evil.example"),
            url.absoluteString.replacingOccurrences(of: "https://", with: "https://user@"),
            url.absoluteString.replacingOccurrences(of: "/join#", with: "/join?token=bad#"),
            url.absoluteString.replacingOccurrences(of: "/join#", with: ":443/join#"),
            "https://remote.threading.codes/join#" + String(repeating: "A", count: 8192)
        ] { XCTAssertNil(RemoteInvitationWebLink.appPayload(from: bad)) }
        XCTAssertNil(RemoteInvitation(payload: "https://remote.threading.codes/join#broken"))
        XCTAssertNil(RemoteInvitationWebLink.url(appPayload: "javascript:alert(1)"))
    }

    func testComposingFromAMintedShareURLMatchesComposingFromTheLink() {
        let link = makeLink()
        let guidance = "Open in the Threading app."

        XCTAssertEqual(
            RemoteInvitationShare.text(shareURL: link.shareURL, guidance: guidance),
            RemoteInvitationShare.text(for: link, guidance: guidance)
        )
    }

    func testAShareURLThatCannotBeReadBackIsStillHandedOver() {
        let url = URL(string: "https://example.com/no-fragment")!
        XCTAssertEqual(
            RemoteInvitationShare.text(shareURL: url, guidance: "ignored"),
            url.absoluteString
        )
    }

    func testSharedTextParsesBackIntoTheSameInvitation() throws {
        let link = makeLink()
        let text = RemoteInvitationShare.text(for: link, guidance: "Open in the Threading app.")

        guard case .connection(let parsed)? = RemoteInvitation(payload: text) else {
            return XCTFail("the shared link must parse")
        }
        XCTAssertEqual(parsed, link)
    }
}
