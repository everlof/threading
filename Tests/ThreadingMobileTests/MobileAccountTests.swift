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
        XCTAssertEqual(service.calls, ["signIn nonce", "listHosts"])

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
        XCTAssertEqual(service.calls, ["link mac th_link_code", "listHosts"])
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
        XCTAssertEqual(service.calls, ["listHosts", "device mac this-phone", "claim mac this-phone"])

        do {
            _ = try await account.pairingLink(hostID: "unshared", deviceID: "this-phone")
            XCTFail("A Mac nobody vouched for was paired")
        } catch MobileAccount.Failure.noIdentity {}
        XCTAssertEqual(service.calls.count, 3, "nothing is asked of the service without a verified identity")
    }

    /// The account screen signed in — a Mac on this iPhone, one another phone shared, one that
    /// needs its code — and signed out, drawn for review.
    func testRendersTheAccountScreen() async throws {
        guard let out = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"], !out.isEmpty else {
            throw XCTSkip("Set THREADING_RENDER_OUT to draw the account screen")
        }
        let paired = try host(id: "studio", fingerprint: fingerprint, paired: true)
        let suite = "MobileAccountTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let data = try JSONEncoder().encode([paired])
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

    private let fingerprint = String(repeating: "a", count: 64)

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
    private var storedHosts: [PeerAccountHost] = []

    init(session: PeerControlPlaneSession?) { self.session = session }

    var calls: [String] { lock.withLock { recorded } }
    var refusal: PeerControlPlaneError? {
        get { lock.withLock { storedRefusal } }
        set { lock.withLock { storedRefusal = newValue } }
    }
    var hosts: [PeerAccountHost] {
        get { lock.withLock { storedHosts } }
        set { lock.withLock { storedHosts = newValue } }
    }

    private func record(_ call: String) throws {
        try lock.withLock {
            recorded.append(call)
            if let storedRefusal { throw storedRefusal }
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
