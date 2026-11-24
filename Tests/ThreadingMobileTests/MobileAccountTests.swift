import AuthenticationServices
import Foundation
import SwiftUI
import UIKit
import XCTest
@testable import ThreadingMobile
import ThreadingPeerTransport
import ThreadingRemoteKit

@MainActor
final class MobileAccountTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let identities = MemoryIdentities()

    func testASignedInSessionIsKeptAndFoundAgainAfterARestart() async throws {
        let store = MemorySessionStore()
        let service = AccountServiceDouble(session: try session(expiringIn: 900))
        let account = MobileAccount(service: service, store: store, identities: identities, now: { self.now })
        XCTAssertEqual(account.phase, .signedOut)
        await account.signIn(identityToken: "apple-token", authorizationCode: "code", rawNonce: "nonce")
        XCTAssertEqual(account.phase, .signedIn(accountID: "acct_owner"))
        XCTAssertNil(account.failure)
        XCTAssertEqual(service.calls, ["signIn nonce", "listHosts", "listMemberships"])

        let restarted = MobileAccount(service: service, store: store, identities: identities, now: { self.now })
        XCTAssertEqual(restarted.phase, .signedIn(accountID: "acct_owner"))
    }

    func testAnAccessTokenAboutToExpireIsRefreshedFirst() async throws {
        let store = MemorySessionStore(session: try session(expiringIn: 30))
        let service = AccountServiceDouble(session: try session(expiringIn: 900, access: "th_access_new"))
        let account = MobileAccount(service: service, store: store, identities: identities, now: { self.now })
        let token = try await account.accessToken()
        XCTAssertEqual(token, try PeerControlPlaneBearer("th_access_new"))
        XCTAssertEqual(service.calls, ["refresh"])
        // The refreshed session is the one kept, and it is not refreshed again.
        XCTAssertEqual(try store.load()?.accessToken, try PeerControlPlaneBearer("th_access_new"))
        _ = try await account.accessToken()
        XCTAssertEqual(service.calls, ["refresh"])
    }

    func testASessionTheServiceEndedSignsThisIPhoneOut() async throws {
        let store = MemorySessionStore(session: try session(expiringIn: 0))
        let service = AccountServiceDouble(session: try session(expiringIn: 900))
        service.refusal = .rejected(status: 401, code: "unauthorized")
        let account = MobileAccount(service: service, store: store, identities: identities, now: { self.now })
        do {
            _ = try await account.accessToken()
            XCTFail("An ended session still produced a token")
        } catch MobileAccount.Failure.notSignedIn {}
        XCTAssertEqual(account.phase, .signedOut)
        XCTAssertNil(try store.load())
    }

    func testSigningOutWorksOfflineButDeletingWaitsForTheService() async throws {
        let store = MemorySessionStore(session: try session(expiringIn: 900))
        let service = AccountServiceDouble(session: try session(expiringIn: 900))
        service.refusal = .transport("offline")
        let account = MobileAccount(service: service, store: store, identities: identities, now: { self.now })

        let deleted = await account.deleteAccount()
        XCTAssertFalse(deleted)
        XCTAssertEqual(account.phase, .signedIn(accountID: "acct_owner"))
        XCTAssertNotNil(account.failure)

        await account.signOut()
        XCTAssertEqual(account.phase, .signedOut)
        XCTAssertNil(try store.load())
        XCTAssertEqual(service.calls, ["deleteAccount", "signOut"])

        let signedIn = MobileAccount(service: AccountServiceDouble(session: try session(expiringIn: 900)),
                                     store: MemorySessionStore(session: try session(expiringIn: 900)), identities: identities,
                                     now: { self.now })
        let removed = await signedIn.deleteAccount()
        XCTAssertTrue(removed)
        XCTAssertEqual(signedIn.phase, .signedOut)
    }

    func testAMacIsLinkedOnlyThroughThisAccountsService() async throws {
        let store = MemorySessionStore(session: try session(expiringIn: 900))
        let service = AccountServiceDouble(session: try session(expiringIn: 900))
        let account = MobileAccount(service: service, store: store, identities: identities, now: { self.now })

        let elsewhere = RemoteHostedLinkCodeDTO(serviceURL: "https://dev.remote.threading.codes", hostID: "mac",
                                                linkCode: "th_link_code", expiresAt: 0)
        do {
            try await account.link(elsewhere)
            XCTFail("A Mac on another service was linked")
        } catch MobileAccount.Failure.otherService {}
        XCTAssertTrue(service.calls.isEmpty)

        service.hosts = [PeerAccountHost(hostID: "mac", displayName: "Studio", linkedToAccount: true)]
        let code = RemoteHostedLinkCodeDTO(serviceURL: MobileAccountDefaults.serviceURL.absoluteString, hostID: "mac",
                                           linkCode: "th_link_code", expiresAt: 0)
        try await account.link(code)
        XCTAssertEqual(service.calls, ["link mac th_link_code", "listHosts", "listMemberships"])
        XCTAssertTrue(account.isLinked(hostID: "mac"))
        XCTAssertFalse(account.isLinked(hostID: "other"))
    }

    func testALockedKeychainIsUnavailableRatherThanSignedOut() {
        let store = MemorySessionStore()
        store.locked = true
        let account = MobileAccount(service: AccountServiceDouble(session: nil), store: store, identities: identities, now: { self.now })
        XCTAssertEqual(account.phase, .unavailable)
    }

    func testTheAppleRequestCarriesTheHashOfTheNonceAndAsksForNothingElse() {
        let account = MobileAccount(service: nil, store: MemorySessionStore(), identities: identities)
        let request = ASAuthorizationAppleIDProvider().createRequest()
        account.prepare(request)
        XCTAssertEqual(request.nonce?.count, 64)
        XCTAssertEqual(request.requestedScopes ?? [], [])
        XCTAssertEqual(MobileAccount.sha256("abc"),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testOnlyASignedInPhoneSharesTheMacsItVerified() async throws {
        let verified = try host(id: "mac", fingerprint: fingerprint, paired: true)
        let unverified = try host(id: "other", fingerprint: fingerprint, paired: false)
        var guest = try host(id: "mac:share:chat", fingerprint: fingerprint, paired: true)
        guest.scope = "session"

        let signedOut = MobileAccount(service: AccountServiceDouble(session: nil), store: MemorySessionStore(),
                                      identities: identities, now: { self.now })
        signedOut.publishIdentities(from: [verified])
        let account = MobileAccount(service: AccountServiceDouble(session: nil),
                                    store: MemorySessionStore(session: try session(expiringIn: 900)),
                                    identities: identities, now: { self.now })
        account.publishIdentities(from: [verified, unverified, guest])
        try await waitUntil { self.identities.publishCount == 1 }
        XCTAssertEqual(identities.identity(hostID: "mac")?.fingerprint, fingerprint)
        XCTAssertNil(identities.identity(hostID: "other"))
        // Saved again unchanged, nothing is written; a replaced certificate is.
        account.publishIdentities(from: [verified])
        var rotated = verified
        rotated.pinnedFingerprint = String(repeating: "b", count: 64)
        account.publishIdentities(from: [rotated])
        try await waitUntil { self.identities.publishCount == 2 }
        XCTAssertEqual(identities.identity(hostID: "mac")?.fingerprint, String(repeating: "b", count: 64))
    }

    func testAMacSharedByAnotherPhoneIsPairedWithAClaimAndItsVerifiedPin() async throws {
        let service = AccountServiceDouble(session: nil)
        service.hosts = [PeerAccountHost(hostID: "mac", displayName: "Studio", linkedToAccount: true),
                         PeerAccountHost(hostID: "unshared", displayName: "Attic", linkedToAccount: true)]
        identities.publish(MobileSyncedMacIdentity(hostID: "mac", name: "Studio", fingerprint: fingerprint,
                                                   serviceURL: MobileAccountDefaults.serviceURL))
        let account = MobileAccount(service: service, store: MemorySessionStore(session: try session(expiringIn: 900)),
                                    identities: identities, now: { self.now })
        await account.refreshHosts()
        XCTAssertEqual(account.addableHostIDs, ["mac"])

        let link = try await account.pairingLink(hostID: "mac", deviceID: "this-phone")
        XCTAssertEqual(link.hostID, "mac")
        XCTAssertEqual(link.deviceID, "this-phone")
        XCTAssertEqual(link.bootstrapToken, "th_claim_for-this-phone")
        XCTAssertEqual(link.rendezvousCredential, "th_device_for-this-phone")
        XCTAssertEqual(link.pinnedFingerprintCode, RemoteHostFingerprint(hex: fingerprint)?.pairingCode)
        XCTAssertEqual(service.calls, ["listHosts", "listMemberships", "device mac this-phone", "claim mac this-phone"])

        do {
            _ = try await account.pairingLink(hostID: "unshared", deviceID: "this-phone")
            XCTFail("A Mac nobody vouched for was paired")
        } catch MobileAccount.Failure.noIdentity {}
        XCTAssertEqual(service.calls.count, 4, "nothing is asked of the service without a verified identity")
    }

    /// The account screen signed in — a Mac on this iPhone, one another phone shared, one that
    /// needs its code, and a Linked Workroom in each of the same three places — and signed out,
    /// drawn for review.
    func testRendersTheAccountScreen() async throws {
        guard let out = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"], !out.isEmpty else {
            throw XCTSkip("Set THREADING_RENDER_OUT to draw the account screen")
        }
        let paired = try host(id: "studio", fingerprint: fingerprint, paired: true)
        let member = try membership(id: "school:share:m1", hostID: "school", accountID: "acct_owner")
        let suite = "MobileAccountTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let data = try JSONEncoder().encode([paired, member])
        let model = RemoteAppModel(
            continuity: MobileSessionContinuityStore(defaults: defaults),
            newSessionDefaults: MobileNewSessionDefaultsStore(defaults: defaults),
            themeCache: MobileThemeCacheStore(defaults: defaults),
            dashboardCache: MobileDashboardCacheStore(suiteName: suite),
            hostStore: RemoteHostStore(reader: { .success(data) }),
            protectedDataAvailable: { true }
        )
        _ = await model.restorePairedHostsIfNeeded()

        let service = AccountServiceDouble(session: nil)
        service.hosts = [PeerAccountHost(hostID: "mac", displayName: "Studio", linkedToAccount: true),
                         PeerAccountHost(hostID: "attic", displayName: "Attic mini", linkedToAccount: true),
                         PeerAccountHost(hostID: "office", displayName: "Office iMac", linkedToAccount: true)]
        identities.publish(MobileSyncedMacIdentity(hostID: "attic", name: "Attic mini", fingerprint: fingerprint,
                                                   serviceURL: MobileAccountDefaults.serviceURL))
        service.memberships = [PeerAccountMembership(hostID: "school", displayName: "School iMac", personID: "p1"),
                               PeerAccountMembership(hostID: "lab", displayName: "Lab Mac mini", personID: "p2"),
                               PeerAccountMembership(hostID: "club", displayName: "Club MacBook", personID: "p3")]
        identities.publish(MobileSyncedMacIdentity(hostID: "lab", name: "Lab Mac mini", fingerprint: fingerprint,
                                                   serviceURL: MobileAccountDefaults.serviceURL))
        let signedIn = MobileAccount(service: service, store: MemorySessionStore(session: try session(expiringIn: 900)),
                                     identities: identities, now: { self.now })
        await signedIn.refreshHosts()
        let signedOut = MobileAccount(service: service, store: MemorySessionStore(), identities: identities)

        for (name, account) in [("account-signed-in", signedIn), ("account-signed-out", signedOut)] {
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
            let host = UIHostingController(rootView: NavigationStack { MobileAccountView(account: account) }
                .environment(\.colorScheme, .dark)
                .environmentObject(model))
            window.rootViewController = host
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(800))
            host.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            try XCTUnwrap(image.pngData()).write(to: URL(fileURLWithPath: out).appendingPathComponent("\(name).png"))
            window.isHidden = true
        }
    }

    /// A tapped Linked Workroom invitation on an iPhone nobody is signed in on: the pairing screen
    /// holds it for the sign-in, in place of the scanner. Drawn for review.
    func testRendersTheInvitationsSignIn() async throws {
        guard let out = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"], !out.isEmpty else {
            throw XCTSkip("Set THREADING_RENDER_OUT to draw the invitation's sign-in")
        }
        let invitation = try XCTUnwrap(HostedMemberInvitation(
            serviceURL: MobileAccountDefaults.serviceURL, hostID: "mac", hostName: "David’s MacBook Pro",
            invitation: "th_invite_" + String(repeating: "A", count: 43),
            expiresAt: Date().addingTimeInterval(600), pinnedFingerprintCode: try code()))
        let url = try XCTUnwrap(RemoteInvitationWebLink.url(appPayload: invitation.scannablePayload))
        let (model, cleanup) = try makeModel(holding: [], saved: SavedRecords())
        defer { cleanup() }
        XCTAssertTrue(model.open(url))
        let signedOut = MobileAccount(service: AccountServiceDouble(session: nil), store: MemorySessionStore(),
                                      identities: identities)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        let host = UIHostingController(rootView: PairingView(account: signedOut)
            .environment(\.colorScheme, .dark)
            .environmentObject(model))
        window.rootViewController = host
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(800))
        host.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
            host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
        }
        try XCTUnwrap(image.pngData()).write(to: URL(fileURLWithPath: out).appendingPathComponent("invitation-sign-in.png"))
        window.isHidden = true
        XCTAssertNil(model.pendingInvitation, "the screen took the invitation")
    }

    // MARK: - Linked Workroom memberships

    func testAcceptingAnInvitationClaimsItThenPairsFromTheAccountAsThisIPhone() async throws {
        let service = AccountServiceDouble(session: nil)
        let account = MobileAccount(service: service, store: MemorySessionStore(session: try session(expiringIn: 900)),
                                    identities: identities, now: { self.now })
        let invitation = try memberInvitation()
        let device = RemoteDeviceIdentity.current

        let pairing = try await account.memberPairing(accepting: invitation, deviceID: device)

        XCTAssertEqual(service.calls, ["claimInvitation mac \(invitation.invitation)", "memberClaim mac \(device)",
                                       "device mac \(device)"],
                       "the account is bound first, and a credential is issued only once the claim says it is")
        XCTAssertEqual(pairing.link.hostID, "mac")
        XCTAssertEqual(pairing.link.deviceID, device)
        XCTAssertEqual(pairing.link.rendezvousCredential, "th_device_for-this-phone")
        XCTAssertEqual(pairing.link.bootstrapToken, "th_member_for-this-phone")
        XCTAssertEqual(pairing.link.pinnedFingerprintCode, invitation.pinnedFingerprintCode)
        XCTAssertEqual(pairing.link.purpose, .workroom)
        XCTAssertEqual(pairing.link.serviceURL, MobileAccountDefaults.serviceURL)
        XCTAssertEqual(pairing.credential.deviceID, device, "the record keeps the account's credential as its own")
        XCTAssertEqual(pairing.credential.hostID, "mac")
        XCTAssertEqual(pairing.accountID, "acct_owner")
        XCTAssertEqual(account.memberships, [PeerAccountMembership(hostID: "mac", displayName: "Studio",
                                                                   personID: "person-1")])

        // A second device of the same account opens the same invitation: the claim is the
        // account's already, and the service answers it again.
        let again = try await account.memberPairing(accepting: invitation, deviceID: device)
        XCTAssertEqual(again.link.hostID, "mac")
        XCTAssertEqual(account.memberships.count, 1)
    }

    func testAnInvitationIsRefusedBeforeTheServiceWhenItCannotBeClaimedHere() async throws {
        let service = AccountServiceDouble(session: nil)
        let later = now.addingTimeInterval(3600)
        let account = MobileAccount(service: service, store: MemorySessionStore(session: try session(expiringIn: 90_000)),
                                    identities: identities, now: { later })
        do {
            try await account.claim(try memberInvitation())
            XCTFail("An expired invitation was claimed")
        } catch MobileAccount.Failure.invitationExpired {}

        let elsewhere = try memberInvitation(service: RemoteInvitationWebLink.developmentOrigin)
        do {
            try await account.claim(elsewhere)
            XCTFail("An invitation on another service was claimed")
        } catch MobileAccount.Failure.otherService {}

        let signedOut = MobileAccount(service: service, store: MemorySessionStore(), identities: identities,
                                      now: { self.now })
        do {
            try await signedOut.claim(try memberInvitation())
            XCTFail("An invitation was claimed with nobody signed in")
        } catch MobileAccount.Failure.notSignedIn {}
        XCTAssertTrue(service.calls.isEmpty)
    }

    func testTheServicesRefusalsAreSaidPlainly() async throws {
        let service = AccountServiceDouble(session: nil)
        let account = MobileAccount(service: service, store: MemorySessionStore(session: try session(expiringIn: 900)),
                                    identities: identities, now: { self.now })
        let refusals: [(PeerControlPlaneError, String)] = [
            (.rejected(status: 404, code: "invitationInvalid"),
             "This invitation has expired or was withdrawn. Ask for a new one."),
            (.rejected(status: 409, code: "invitationClaimed"),
             "This invitation was already accepted with another Apple Account."),
            (.rejected(status: 409, code: "ownerAccount"),
             "This invitation is to your own Mac, which your account already reaches."),
            (.rejected(status: 409, code: "accountBound"), "Your account already answers on this Mac as someone else."),
            (.rejected(status: 429, code: "membershipLimit"),
             "This account or this Mac has reached its Linked Workroom limit."),
            (.rejected(status: 403, code: "accountRequired"), "Sign in with Apple first."),
        ]
        for (refusal, words) in refusals {
            service.refuse("claimInvitation", with: refusal)
            do {
                try await account.claim(try memberInvitation())
                XCTFail("\(refusal) was not thrown")
            } catch {
                XCTAssertEqual(MobileAccount.words(for: error), MobileL10n.string(words))
            }
        }
        service.refuse("claimInvitation", with: nil)

        let deviceRefusals: [(PeerControlPlaneError, String)] = [
            (.rejected(status: 409, code: "deviceTaken"), "This iPhone is already paired with this Mac."),
            (.rejected(status: 429, code: "memberDeviceLimit"),
             "You answer on this Mac from as many devices as it allows. Sign out on one you no longer use."),
            (.rejected(status: 429, code: "deviceLimit"), "This Mac has no room for another device. Its owner can remove one."),
        ]
        for (refusal, words) in deviceRefusals {
            service.refuse("device", with: refusal)
            do {
                _ = try await account.memberPairingLink(hostID: "mac", deviceID: "this-phone",
                                                        pinnedFingerprintCode: try code())
                XCTFail("\(refusal) was not thrown")
            } catch {
                XCTAssertEqual(MobileAccount.words(for: error), MobileL10n.string(words))
            }
        }
        // A Mac's linking refusals keep their own words.
        XCTAssertEqual(MobileAccount.words(for: PeerControlPlaneError.rejected(status: 409, code: "hostLinked")),
                       MobileL10n.string("This Mac is already linked to an account."))
    }

    func testAMembershipTheMacEndedIsSaidSoAndLeavesTheList() async throws {
        let service = AccountServiceDouble(session: nil)
        service.memberships = [PeerAccountMembership(hostID: "mac", displayName: "Studio", personID: "person-1")]
        let account = MobileAccount(service: service, store: MemorySessionStore(session: try session(expiringIn: 900)),
                                    identities: identities, now: { self.now })
        await account.refreshHosts()
        XCTAssertEqual(account.memberships.count, 1)
        service.refuse("memberClaim", with: .rejected(status: 404, code: "hostNotFound"))
        do {
            _ = try await account.memberPairingLink(hostID: "mac", deviceID: "this-phone",
                                                    pinnedFingerprintCode: try code())
            XCTFail("A claim was presented for a binding that is gone")
        } catch MobileAccount.Failure.membershipEnded {}
        XCTAssertTrue(account.memberships.isEmpty)
        XCTAssertEqual(service.calls, ["listHosts", "listMemberships", "memberClaim mac this-phone"],
                       "no credential is issued, so none this iPhone holds is replaced")
    }

    /// Issuing a member's device credential replaces the one the service held for that device,
    /// so a membership already on this iPhone has to take the new one even when the pairing it
    /// was issued for does not get through — or it would hold a revoked credential for a month.
    func testAMembershipAlreadyHereTakesTheReissuedCredentialEvenIfItsPairingFails() async throws {
        let device = RemoteDeviceIdentity.current
        var held = try membership(id: "lab:share:member", hostID: "lab", accountID: "acct_owner")
        held.hostedCredential = PeerDeviceServiceCredential(
            hostID: "lab", deviceID: device, credential: try PeerControlPlaneBearer("th_device_old"),
            expiresAt: Date().addingTimeInterval(20 * 24 * 3600))
        let saved = SavedRecords()
        let (model, cleanup) = try makeModel(holding: [held], saved: saved)
        defer { cleanup() }
        _ = await model.restorePairedHostsIfNeeded()
        let reissued = PeerDeviceServiceCredential(
            hostID: "lab", deviceID: device, credential: try PeerControlPlaneBearer("th_device_new"),
            expiresAt: Date().addingTimeInterval(30 * 24 * 3600))
        // A claim that ran out before the pairing began: the pairing stops before any network.
        let lapsed = try XCTUnwrap(HostedPairingLink(
            serviceURL: MobileAccountDefaults.serviceURL, hostID: "lab", deviceID: device,
            rendezvousCredential: "th_device_new", bootstrapToken: "th_member_x",
            expiresAt: Date().addingTimeInterval(-1), pinnedFingerprintCode: try code(), purpose: .workroom,
            now: Date().addingTimeInterval(-120)))

        do {
            try await model.pair(MobileAccountMemberPairing(link: lapsed, credential: reissued, accountID: "acct_owner"),
                                 displayName: "iPhone")
            XCTFail("A lapsed claim was presented")
        } catch PeerControlPlaneError.invalidCredential {}

        XCTAssertEqual(model.hosts.map(\.hostedCredential), [reissued])
        XCTAssertEqual(try saved.last().map(\.hostedCredential), [reissued])
    }

    func testMembershipsAreReadWithTheHostsAndThoseVouchedForCanBeAddedHere() async throws {
        let service = AccountServiceDouble(session: nil)
        service.memberships = [
            PeerAccountMembership(hostID: "lab", displayName: "Lab", personID: "p1"),
            PeerAccountMembership(hostID: "school", displayName: "School", personID: "p2"),
            PeerAccountMembership(hostID: "studio", displayName: "Studio", personID: "p3"),
        ]
        for hostID in ["lab", "studio"] {
            identities.publish(MobileSyncedMacIdentity(hostID: hostID, name: hostID, fingerprint: fingerprint,
                                                       serviceURL: MobileAccountDefaults.serviceURL))
        }
        let account = MobileAccount(service: service, store: MemorySessionStore(session: try session(expiringIn: 900)),
                                    identities: identities, now: { self.now })
        await account.refreshHosts()
        XCTAssertEqual(service.calls, ["listHosts", "listMemberships"])
        XCTAssertEqual(account.memberships, service.memberships)
        XCTAssertEqual(account.addableMembershipHostIDs, ["lab", "studio"])

        // A single-device membership of the same Mac is not this account's: it does not count.
        let paired = [try membership(id: "studio:share:m1", hostID: "studio", accountID: "acct_owner"),
                      try membership(id: "school:share:g1", hostID: "school", accountID: nil)]
        let placements = account.memberships.map { account.placement(of: $0, paired: paired) }
        XCTAssertEqual(placements, [.addable, .needsInvitation, .here])

        // Without the iCloud identity, only the invitation can add it, and nothing is asked.
        service.forgetCalls()
        do {
            _ = try await account.memberPairingLink(hostID: "school", deviceID: "this-phone")
            XCTFail("A membership nobody vouched for was paired")
        } catch MobileAccount.Failure.invitationNeeded {}
        XCTAssertTrue(service.calls.isEmpty)
        let added = try await account.memberPairingLink(hostID: "lab", deviceID: "this-phone")
        XCTAssertEqual(added.link.pinnedFingerprintCode, try code(), "pinned to what another phone verified")
        XCTAssertEqual(added.link.purpose, .workroom)
    }

    func testAServiceThatCannotListMembershipsLeavesTheAccountReadable() async throws {
        let service = AccountServiceDouble(session: nil)
        service.hosts = [PeerAccountHost(hostID: "mac", displayName: "Studio", linkedToAccount: true)]
        service.refuse("listMemberships", with: .rejected(status: 404, code: "notFound"))
        let account = MobileAccount(service: service, store: MemorySessionStore(session: try session(expiringIn: 900)),
                                    identities: identities, now: { self.now })
        await account.refreshHosts()
        XCTAssertEqual(account.hosts.count, 1)
        XCTAssertTrue(account.memberships.isEmpty)
        XCTAssertNil(account.failure, "an older service is not an unreachable one")
    }

    func testOnlyTheAccountThatHoldsAMembershipRenewsOrGivesBackItsCredential() async throws {
        let service = AccountServiceDouble(session: nil)
        let account = MobileAccount(service: service, store: MemorySessionStore(session: try session(expiringIn: 900)),
                                    identities: identities, now: { self.now })
        let renewed = try await account.renewedMembershipCredential(accountID: "acct_owner", hostID: "mac",
                                                                    deviceID: "this-phone")
        XCTAssertEqual(renewed?.deviceID, "this-phone")
        let elsewhere = try await account.renewedMembershipCredential(accountID: "acct_other", hostID: "mac",
                                                                      deviceID: "this-phone")
        XCTAssertNil(elsewhere)
        await account.revokeMembershipCredential(accountID: "acct_other", hostID: "mac", deviceID: "this-phone")
        await account.revokeMembershipCredential(accountID: "acct_owner", hostID: "mac", deviceID: "this-phone")
        XCTAssertEqual(service.calls, ["device mac this-phone", "revokeDevice mac this-phone"])
    }

    func testSigningOutForgetsOnlyTheMembershipsHeldThroughTheAccountAndGivesTheirCredentialsBack() async throws {
        let owner = try host(id: "mac", fingerprint: fingerprint, paired: true)
        let guest = try membership(id: "other:share:guest", hostID: "other", accountID: nil)
        let member = try membership(id: "lab:share:member", hostID: "lab", accountID: "acct_owner")
        let saved = SavedRecords()
        let (model, cleanup) = try makeModel(holding: [owner, guest, member], saved: saved)
        defer { cleanup() }
        _ = await model.restorePairedHostsIfNeeded()
        let service = AccountServiceDouble(session: nil)
        let account = MobileAccount(service: service, store: MemorySessionStore(session: try session(expiringIn: 900)),
                                    identities: identities, now: { self.now })
        model.membershipCredentials = account
        account.endMemberships = { await model.endAccountMemberships() }

        await account.signOut()

        XCTAssertEqual(model.hosts.map(\.id), ["mac", "other:share:guest"])
        XCTAssertEqual(try saved.last().map(\.id), ["mac", "other:share:guest"])
        XCTAssertEqual(service.calls, ["revokeDevice lab \(RemoteDeviceIdentity.current)", "signOut"],
                       "the credential goes back while the session can still do that")
        XCTAssertEqual(account.phase, .signedOut)
    }

    /// A report has to say what left this iPhone and from where. On 2026-11-23 a workroom
    /// membership left a phone and its journal said only that a pairing had gone.
    func testForgettingRecordsWhatKindOfPairingWentAndWhereItWasForgottenFrom() async throws {
        let guest = try membership(id: "lab:share:guest", hostID: "lab", accountID: nil)
        let member = try membership(id: "lab:share:member", hostID: "lab", accountID: "acct_owner")
        let (model, cleanup) = try makeModel(holding: [guest, member], saved: SavedRecords())
        defer { cleanup() }
        _ = await model.restorePairedHostsIfNeeded()

        await model.forget(guest, from: .workroomEnded)
        await model.endAccountMemberships()

        let removed = MobileDiagnostics.journal.records().filter { $0.event == .hostRemoved }.suffix(2)
        XCTAssertEqual(removed.map { $0.fields["kind"] }, ["workroom", "workroomAccount"])
        XCTAssertEqual(removed.map { $0.fields["surface"] }, ["workroomEnded", "account"])
        XCTAssertTrue(model.hosts.isEmpty)
    }

    func testDeletingTheAccountForgetsItsMembershipsWithoutAskingAgain() async throws {
        let member = try membership(id: "lab:share:member", hostID: "lab", accountID: "acct_owner")
        let (model, cleanup) = try makeModel(holding: [member], saved: SavedRecords())
        defer { cleanup() }
        _ = await model.restorePairedHostsIfNeeded()
        let service = AccountServiceDouble(session: nil)
        let account = MobileAccount(service: service, store: MemorySessionStore(session: try session(expiringIn: 900)),
                                    identities: identities, now: { self.now })
        model.membershipCredentials = account
        account.endMemberships = { await model.endAccountMemberships() }

        let deleted = await account.deleteAccount()

        XCTAssertTrue(deleted)
        XCTAssertTrue(model.hosts.isEmpty)
        XCTAssertEqual(service.calls, ["deleteAccount"], "the service removed the credentials with the account")
    }

    func testAMembershipHeldThroughTheAccountIsThisIPhoneAndVouchesForItsMac() async throws {
        let member = try membership(id: "lab:share:member", hostID: "lab", accountID: "acct_owner")
        let guest = try membership(id: "lab:share:guest", hostID: "lab", accountID: nil)
        XCTAssertTrue(member.isWorkroomParticipant, "it is still a membership: the inbox, badge and Leave apply")
        XCTAssertEqual(member.hostedDeviceID, RemoteDeviceIdentity.current)
        XCTAssertEqual(guest.hostedDeviceID, "guest-guest")
        XCTAssertEqual(MobileSyncedMacIdentity.vouched(by: member)?.fingerprint, fingerprint)
        XCTAssertNil(MobileSyncedMacIdentity.vouched(by: guest), "a single-device bearer never vouches")

        let account = MobileAccount(service: AccountServiceDouble(session: nil),
                                    store: MemorySessionStore(session: try session(expiringIn: 900)),
                                    identities: identities, now: { self.now })
        account.publishIdentities(from: [member, guest])
        try await waitUntil { self.identities.identity(hostID: "lab") != nil }
        XCTAssertEqual(identities.publishCount, 1)
    }

    func testTheHandshakeKeepsTheWholeFingerprintOnlyOfTheCertificateThePinNames() throws {
        let certificate = Data("the Mac's certificate".utf8)
        let whole = RemoteHostFingerprint(certificateDER: certificate)
        let pinned = RemoteHostPinSet(current: try XCTUnwrap(RemoteHostPin(pairingCode: whole.pairingCode)))
        XCTAssertEqual(MobileMacIdentityProbe.verified(leafCertificate: certificate, pins: pinned), whole)
        let other = RemoteHostPinSet(current: RemoteHostFingerprint(certificateDER: Data("another".utf8)).pin)
        XCTAssertNil(MobileMacIdentityProbe.verified(leafCertificate: certificate, pins: other))
        XCTAssertNil(MobileMacIdentityProbe.verified(leafCertificate: nil, pins: pinned))
    }

    func testAMemberPairingForAnotherDeviceIsRefusedBeforeAnythingIsAsked() async throws {
        let credential = PeerDeviceServiceCredential(hostID: "mac", deviceID: "someone-else",
                                                     credential: try PeerControlPlaneBearer("th_device_x"),
                                                     expiresAt: Date().addingTimeInterval(3600))
        let link = try XCTUnwrap(HostedPairingLink(
            serviceURL: MobileAccountDefaults.serviceURL, hostID: "mac", deviceID: "someone-else",
            rendezvousCredential: "th_device_x", bootstrapToken: "th_member_x",
            expiresAt: Date().addingTimeInterval(120), pinnedFingerprintCode: try code(), purpose: .workroom))
        let model = RemoteAppModel()
        do {
            try await model.pair(MobileAccountMemberPairing(link: link, credential: credential, accountID: "acct_owner"),
                                 displayName: "iPhone")
            XCTFail("A credential for another device was kept")
        } catch RemoteClientError.invalidResponse {}
        XCTAssertTrue(model.hosts.isEmpty)
    }

    private let fingerprint = String(repeating: "a", count: 64)

    private func code() throws -> String {
        try XCTUnwrap(RemoteHostFingerprint(hex: fingerprint)).pairingCode
    }

    private func memberInvitation(service: URL = MobileAccountDefaults.serviceURL) throws -> HostedMemberInvitation {
        try XCTUnwrap(HostedMemberInvitation(
            serviceURL: service, hostID: "mac", hostName: "Studio",
            invitation: "th_invite_" + String(repeating: "A", count: 43),
            expiresAt: now.addingTimeInterval(600), pinnedFingerprintCode: try code(), now: now))
    }

    /// A Linked Workroom record reached through the hosted tunnel: one held through the account
    /// when `accountID` is given, a single-device bearer's otherwise.
    private func membership(id: String, hostID: String, accountID: String?) throws -> PairedRemoteHost {
        PairedRemoteHost(
            id: id, hostID: hostID, shareID: String(id.split(separator: ":").last ?? ""),
            scope: RemoteShareScope.workroom.rawValue, name: hostID.capitalized,
            link: try XCTUnwrap(RemoteConnectionLink(
                baseURL: try XCTUnwrap(URL(string: "https://127.0.0.1:52000")),
                token: String(repeating: "m", count: 43),
                pinnedFingerprintCode: try code())),
            lastConnectedAt: now,
            hostedServiceURL: MobileAccountDefaults.serviceURL,
            pinnedFingerprint: accountID == nil ? nil : fingerprint,
            accountID: accountID
        )
    }

    /// A model over `hosts`, saving to `saved` instead of the Keychain.
    private func makeModel(holding hosts: [PairedRemoteHost], saved: SavedRecords) throws
        -> (RemoteAppModel, () -> Void) {
        let suite = "MobileAccountTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let data = try JSONEncoder().encode(hosts)
        let model = RemoteAppModel(
            continuity: MobileSessionContinuityStore(defaults: defaults),
            newSessionDefaults: MobileNewSessionDefaultsStore(defaults: defaults),
            themeCache: MobileThemeCacheStore(defaults: defaults),
            dashboardCache: MobileDashboardCacheStore(suiteName: suite),
            hostStore: RemoteHostStore(reader: { .success(data) }, writer: { saved.save($0) }),
            protectedDataAvailable: { true }
        )
        return (model, { defaults.removePersistentDomain(forName: suite) })
    }

    private func host(id: String, fingerprint: String, paired: Bool) throws -> PairedRemoteHost {
        PairedRemoteHost(
            id: id, hostID: "mac", name: "Studio",
            link: try XCTUnwrap(RemoteConnectionLink(string: "https://saved.invalid:8443/#\(String(repeating: "a", count: 43))")),
            lastConnectedAt: now,
            hostedServiceURL: MobileAccountDefaults.serviceURL,
            pinnedFingerprint: fingerprint,
            identityWasPaired: paired
        )
    }

    private func waitUntil(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition())
    }

    private func session(expiringIn seconds: TimeInterval, access: String = "th_access_old") throws
        -> PeerControlPlaneSession {
        PeerControlPlaneSession(
            accountID: "acct_owner",
            accessToken: try PeerControlPlaneBearer(access),
            accessTokenExpiresAt: now.addingTimeInterval(seconds),
            refreshToken: try PeerControlPlaneBearer("th_refresh_token"),
            refreshTokenExpiresAt: now.addingTimeInterval(30 * 24 * 3600)
        )
    }
}

/// The Keychain, in memory; lock-owned state.
private final class MemorySessionStore: MobileAccountSessionStoring, @unchecked Sendable {
    struct Locked: Error {}
    private let lock = NSLock()
    private var stored: PeerControlPlaneSession?
    private var isLocked = false

    init(session: PeerControlPlaneSession? = nil) { stored = session }

    var locked: Bool {
        get { lock.withLock { isLocked } }
        set { lock.withLock { isLocked = newValue } }
    }

    func load() throws -> PeerControlPlaneSession? {
        try lock.withLock {
            if isLocked { throw Locked() }
            return stored
        }
    }

    func save(_ session: PeerControlPlaneSession) throws { lock.withLock { stored = session } }
    func delete() { lock.withLock { stored = nil } }
}

/// The hosted service, recording what it was asked; lock-owned state.
private final class AccountServiceDouble: MobileAccountService, @unchecked Sendable {
    private let lock = NSLock()
    private let session: PeerControlPlaneSession?
    private var recorded: [String] = []
    private var storedRefusal: PeerControlPlaneError?
    private var storedCallRefusals: [String: PeerControlPlaneError] = [:]
    private var storedHosts: [PeerAccountHost] = []
    private var storedMemberships: [PeerAccountMembership] = []

    init(session: PeerControlPlaneSession?) { self.session = session }

    var calls: [String] { lock.withLock { recorded } }
    /// Refuses every call.
    var refusal: PeerControlPlaneError? {
        get { lock.withLock { storedRefusal } }
        set { lock.withLock { storedRefusal = newValue } }
    }
    var hosts: [PeerAccountHost] {
        get { lock.withLock { storedHosts } }
        set { lock.withLock { storedHosts = newValue } }
    }
    var memberships: [PeerAccountMembership] {
        get { lock.withLock { storedMemberships } }
        set { lock.withLock { storedMemberships = newValue } }
    }

    /// Refuses one kind of call, named by the first word it is recorded with.
    func refuse(_ call: String, with refusal: PeerControlPlaneError?) {
        lock.withLock { storedCallRefusals[call] = refusal }
    }

    func forgetCalls() { lock.withLock { recorded = [] } }

    private func record(_ call: String) throws {
        try lock.withLock {
            recorded.append(call)
            if let storedRefusal { throw storedRefusal }
            if let name = call.split(separator: " ").first, let refusal = storedCallRefusals[String(name)] {
                throw refusal
            }
        }
    }

    func signIn(identityToken: String, authorizationCode: String, rawNonce: String) async throws
        -> PeerControlPlaneSession {
        try record("signIn \(rawNonce)")
        return try XCTUnwrap(session)
    }

    func refresh(_ refreshToken: PeerControlPlaneBearer) async throws -> PeerControlPlaneSession {
        try record("refresh")
        return try XCTUnwrap(session)
    }

    func signOut(_ refreshToken: PeerControlPlaneBearer) async throws { try record("signOut") }
    func deleteAccount(_ accessToken: PeerControlPlaneBearer) async throws { try record("deleteAccount") }

    func listHosts(_ accessToken: PeerControlPlaneBearer) async throws -> [PeerAccountHost] {
        try record("listHosts")
        return hosts
    }

    func linkHost(_ accessToken: PeerControlPlaneBearer, hostID: String, linkCode: String) async throws {
        try record("link \(hostID) \(linkCode)")
    }

    func deviceCredential(_ accessToken: PeerControlPlaneBearer, hostID: String, deviceID: String) async throws
        -> PeerDeviceServiceCredential {
        try record("device \(hostID) \(deviceID)")
        return try PeerDeviceServiceCredential(hostID: hostID, deviceID: deviceID,
                                               credential: PeerControlPlaneBearer("th_device_for-this-phone"),
                                               expiresAt: Date(timeIntervalSince1970: 1_800_003_600))
    }

    func ownerClaim(_ accessToken: PeerControlPlaneBearer, hostID: String, deviceID: String) async throws
        -> (claim: String, expiresAt: Date) {
        try record("claim \(hostID) \(deviceID)")
        return ("th_claim_for-this-phone", Date(timeIntervalSince1970: 1_800_000_120))
    }

    func claimInvitation(_ accessToken: PeerControlPlaneBearer, hostID: String, invitation: String) async throws
        -> PeerAccountMembership {
        try record("claimInvitation \(hostID) \(invitation)")
        return PeerAccountMembership(hostID: hostID, displayName: "Studio", personID: "person-1")
    }

    func listMemberships(_ accessToken: PeerControlPlaneBearer) async throws -> [PeerAccountMembership] {
        try record("listMemberships")
        return memberships
    }

    func memberClaim(_ accessToken: PeerControlPlaneBearer, hostID: String, deviceID: String) async throws
        -> (claim: String, expiresAt: Date) {
        try record("memberClaim \(hostID) \(deviceID)")
        return ("th_member_for-this-phone", Date(timeIntervalSince1970: 1_800_000_120))
    }

    func revokeDevice(_ accessToken: PeerControlPlaneBearer, hostID: String, deviceID: String) async throws {
        try record("revokeDevice \(hostID) \(deviceID)")
    }
}

/// The paired records' Keychain item, in memory: what the model last saved.
@MainActor
private final class SavedRecords {
    private(set) var writes: [Data] = []

    func save(_ data: Data) { writes.append(data) }

    func last() throws -> [PairedRemoteHost] {
        try JSONDecoder().decode([PairedRemoteHost].self, from: XCTUnwrap(writes.last))
    }
}

/// iCloud Keychain, in memory; lock-owned state.
private final class MemoryIdentities: MobileMacIdentitySyncing, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String: MobileSyncedMacIdentity] = [:]
    private var writes = 0

    var publishCount: Int { lock.withLock { writes } }

    func identity(hostID: String) -> MobileSyncedMacIdentity? { lock.withLock { stored[hostID] } }

    func publish(_ identity: MobileSyncedMacIdentity) {
        lock.withLock {
            stored[identity.hostID] = identity
            writes += 1
        }
    }
}
