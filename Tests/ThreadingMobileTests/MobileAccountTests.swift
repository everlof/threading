import AuthenticationServices
import Foundation
import XCTest
@testable import ThreadingMobile
import ThreadingPeerTransport
import ThreadingRemoteKit

@MainActor
final class MobileAccountTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testASignedInSessionIsKeptAndFoundAgainAfterARestart() async throws {
        let store = MemorySessionStore()
        let service = AccountServiceDouble(session: try session(expiringIn: 900))
        let account = MobileAccount(service: service, store: store, now: { self.now })
        XCTAssertEqual(account.phase, .signedOut)
        await account.signIn(identityToken: "apple-token", authorizationCode: "code", rawNonce: "nonce")
        XCTAssertEqual(account.phase, .signedIn(accountID: "acct_owner"))
        XCTAssertNil(account.failure)
        XCTAssertEqual(service.calls, ["signIn nonce", "listHosts"])

        let restarted = MobileAccount(service: service, store: store, now: { self.now })
        XCTAssertEqual(restarted.phase, .signedIn(accountID: "acct_owner"))
    }

    func testAnAccessTokenAboutToExpireIsRefreshedFirst() async throws {
        let store = MemorySessionStore(session: try session(expiringIn: 30))
        let service = AccountServiceDouble(session: try session(expiringIn: 900, access: "th_access_new"))
        let account = MobileAccount(service: service, store: store, now: { self.now })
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
        let account = MobileAccount(service: service, store: store, now: { self.now })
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
        let account = MobileAccount(service: service, store: store, now: { self.now })

        let deleted = await account.deleteAccount()
        XCTAssertFalse(deleted)
        XCTAssertEqual(account.phase, .signedIn(accountID: "acct_owner"))
        XCTAssertNotNil(account.failure)

        await account.signOut()
        XCTAssertEqual(account.phase, .signedOut)
        XCTAssertNil(try store.load())
        XCTAssertEqual(service.calls, ["deleteAccount", "signOut"])

        let signedIn = MobileAccount(service: AccountServiceDouble(session: try session(expiringIn: 900)),
                                     store: MemorySessionStore(session: try session(expiringIn: 900)), now: { self.now })
        let removed = await signedIn.deleteAccount()
        XCTAssertTrue(removed)
        XCTAssertEqual(signedIn.phase, .signedOut)
    }

    func testAMacIsLinkedOnlyThroughThisAccountsService() async throws {
        let store = MemorySessionStore(session: try session(expiringIn: 900))
        let service = AccountServiceDouble(session: try session(expiringIn: 900))
        let account = MobileAccount(service: service, store: store, now: { self.now })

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
        let account = MobileAccount(service: AccountServiceDouble(session: nil), store: store, now: { self.now })
        XCTAssertEqual(account.phase, .unavailable)
    }

    func testTheAppleRequestCarriesTheHashOfTheNonceAndAsksForNothingElse() {
        let account = MobileAccount(service: nil, store: MemorySessionStore())
        let request = ASAuthorizationAppleIDProvider().createRequest()
        account.prepare(request)
        XCTAssertEqual(request.nonce?.count, 64)
        XCTAssertEqual(request.requestedScopes ?? [], [])
        XCTAssertEqual(MobileAccount.sha256("abc"),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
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
}
