import AuthenticationServices
import CryptoKit
import Foundation
import Security
import ThreadingPeerTransport
import ThreadingRemoteKit

// MARK: - Threading account

/// This iPhone's Threading account: who signed in with Apple, and which Macs that account owns.
///
/// Signing in does not reach a Mac by itself. A Mac joins the account when its owner links it
/// from a phone already paired with it (`link(_:)`), and from then on the account can reach it
/// (`docs/feature-drafts/threading-accounts.md`, slice 1). Local network and Tailscale pairing
/// never need an account.
enum MobileAccountDefaults {
    /// The hosted service every Hosted Direct Mac enrolls with.
    static let serviceURL = URL(string: "https://remote.threading.codes")!
    /// An access token this close to expiring is refreshed before it is used.
    static let refreshLeadTime: TimeInterval = 60
}

/// What the account talks to. The hosted service in the app; a double in tests.
protocol MobileAccountService: Sendable {
    func signIn(identityToken: String, authorizationCode: String, rawNonce: String) async throws
        -> PeerControlPlaneSession
    func refresh(_ refreshToken: PeerControlPlaneBearer) async throws -> PeerControlPlaneSession
    func signOut(_ refreshToken: PeerControlPlaneBearer) async throws
    func deleteAccount(_ accessToken: PeerControlPlaneBearer) async throws
    func listHosts(_ accessToken: PeerControlPlaneBearer) async throws -> [PeerAccountHost]
    func linkHost(_ accessToken: PeerControlPlaneBearer, hostID: String, linkCode: String) async throws
    func deviceCredential(_ accessToken: PeerControlPlaneBearer, hostID: String, deviceID: String) async throws
        -> PeerDeviceServiceCredential
    func ownerClaim(_ accessToken: PeerControlPlaneBearer, hostID: String, deviceID: String) async throws
        -> (claim: String, expiresAt: Date)
}

struct HostedMobileAccountService: MobileAccountService {
    let client: PeerControlPlaneClient

    static var production: HostedMobileAccountService? {
        (try? PeerControlPlaneServiceEndpoint(MobileAccountDefaults.serviceURL))
            .map { HostedMobileAccountService(client: PeerControlPlaneClient(endpoint: $0)) }
    }

    func signIn(identityToken: String, authorizationCode: String, rawNonce: String) async throws
        -> PeerControlPlaneSession {
        try await client.signInWithApple(identityToken: identityToken, authorizationCode: authorizationCode,
                                         rawNonce: rawNonce)
    }

    func refresh(_ refreshToken: PeerControlPlaneBearer) async throws -> PeerControlPlaneSession {
        try await client.refresh(refreshToken: refreshToken)
    }

    func signOut(_ refreshToken: PeerControlPlaneBearer) async throws {
        try await client.signOut(refreshToken: refreshToken)
    }

    func deleteAccount(_ accessToken: PeerControlPlaneBearer) async throws {
        try await client.deleteAccount(accessToken: accessToken)
    }

    func listHosts(_ accessToken: PeerControlPlaneBearer) async throws -> [PeerAccountHost] {
        try await client.listHosts(accessToken: accessToken)
    }

    func linkHost(_ accessToken: PeerControlPlaneBearer, hostID: String, linkCode: String) async throws {
        try await client.linkHost(accessToken: accessToken, hostID: hostID, linkCode: linkCode)
    }

    /// The service issues a device credential to any bearer that owns the host, a signed-in
    /// account included; the parameter's name is the host's half of that route.
    func deviceCredential(_ accessToken: PeerControlPlaneBearer, hostID: String, deviceID: String) async throws
        -> PeerDeviceServiceCredential {
        try await client.issueDeviceCredential(hostCredential: accessToken, hostID: hostID, deviceID: deviceID)
    }

    func ownerClaim(_ accessToken: PeerControlPlaneBearer, hostID: String, deviceID: String) async throws
        -> (claim: String, expiresAt: Date) {
        try await client.issueOwnerClaim(accessToken: accessToken, hostID: hostID, deviceID: deviceID)
    }
}

/// Where the session is kept: the Keychain, readable after the first unlock and never synced, like
/// the paired records it will reach.
protocol MobileAccountSessionStoring: Sendable {
    /// Nil when nothing is stored; throws when the Keychain cannot be read just now.
    func load() throws -> PeerControlPlaneSession?
    func save(_ session: PeerControlPlaneSession) throws
    func delete()
}

struct KeychainMobileAccountSessionStore: MobileAccountSessionStoring {
    struct Unavailable: Error {}
    private static let service = "codes.threading.mobile.account"
    private static let account = "session-v1"

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: Self.account]
    }

    func load() throws -> PeerControlPlaneSession? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw Unavailable() }
        return try JSONDecoder().decode(PeerControlPlaneSession.self, from: data)
    }

    func save(_ session: PeerControlPlaneSession) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(session),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Unavailable() }
    }

    func delete() {
        SecItemDelete(query as CFDictionary)
    }
}

@MainActor
final class MobileAccount: ObservableObject {
    enum Phase: Equatable {
        case signedOut
        case signedIn(accountID: String)
        /// The Keychain could not be read yet, before the first unlock. Nothing is replaced.
        case unavailable
    }

    enum Failure: Error, Equatable {
        case notSignedIn
        case otherService
        case alreadyLinked
        /// No phone of this person has shared the Mac's identity through iCloud Keychain.
        case noIdentity
        case service(String)
    }

    static let shared = MobileAccount(service: HostedMobileAccountService.production,
                                      store: KeychainMobileAccountSessionStore(),
                                      identities: ICloudKeychainMacIdentities())

    @Published private(set) var phase: Phase
    @Published private(set) var isWorking = false
    @Published var failure: String?
    /// The Macs this account owns, as last read from the service.
    @Published private(set) var hosts: [PeerAccountHost] = []
    /// Those this iPhone can add without their code: another phone of this person shared the
    /// Mac's identity through iCloud Keychain.
    @Published private(set) var addableHostIDs: Set<String> = []

    private let service: MobileAccountService?
    private let store: MobileAccountSessionStoring
    private let identities: MobileMacIdentitySyncing
    private let now: () -> Date
    /// What this process last shared, so a host record saved again unchanged writes nothing.
    private var published: [String: MobileSyncedMacIdentity] = [:]
    private var session: PeerControlPlaneSession?
    /// The nonce whose SHA-256 the pending Apple request carries; the service checks the raw one.
    private var pendingNonce: String?

    init(service: MobileAccountService?, store: MobileAccountSessionStoring,
         identities: MobileMacIdentitySyncing, now: @escaping () -> Date = Date.init) {
        self.service = service
        self.store = store
        self.identities = identities
        self.now = now
        do {
            session = try store.load()
            phase = session.map { .signedIn(accountID: $0.accountID) } ?? .signedOut
        } catch {
            phase = .unavailable
        }
    }

    // MARK: - Sign in with Apple

    /// Fills Apple's request. No name or email is asked for: the account is never found by either.
    func prepare(_ request: ASAuthorizationAppleIDRequest) {
        let nonce = Self.rawNonce()
        pendingNonce = nonce
        request.requestedScopes = []
        request.nonce = Self.sha256(nonce)
    }

    func completeSignIn(_ result: Result<ASAuthorization, Error>) async {
        guard let nonce = pendingNonce else { return }
        pendingNonce = nil
        switch result {
        case .failure(let error):
            // Closing Apple's sheet is a choice, not a failure.
            if (error as? ASAuthorizationError)?.code == .canceled { return }
            failure = MobileL10n.string("Sign in with Apple didn’t finish. Try again.")
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let (identityToken, code) = Self.credentialStrings(credential)
            else {
                failure = MobileL10n.string("Sign in with Apple didn’t finish. Try again.")
                return
            }
            await signIn(identityToken: identityToken, authorizationCode: code, rawNonce: nonce)
        }
    }

    func signIn(identityToken: String, authorizationCode: String, rawNonce: String) async {
        guard let service else {
            failure = Self.words(for: Failure.service("unavailable"))
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            let signedIn = try await service.signIn(identityToken: identityToken, authorizationCode: authorizationCode,
                                                    rawNonce: rawNonce)
            try store.save(signedIn)
            session = signedIn
            phase = .signedIn(accountID: signedIn.accountID)
            failure = nil
            await refreshHosts()
        } catch {
            failure = Self.words(for: error)
        }
    }

    // MARK: - Session

    /// A current access token, refreshed first when it is about to expire.
    func accessToken() async throws -> PeerControlPlaneBearer {
        guard let service, let current = session else { throw Failure.notSignedIn }
        if current.accessTokenExpiresAt.timeIntervalSince(now()) > MobileAccountDefaults.refreshLeadTime {
            return current.accessToken
        }
        let refreshed: PeerControlPlaneSession
        do {
            refreshed = try await service.refresh(current.refreshToken)
        } catch PeerControlPlaneError.rejected(status: 401, _) {
            // The service ended the session — signed out elsewhere, or Apple consent revoked.
            forget()
            throw Failure.notSignedIn
        }
        try store.save(refreshed)
        session = refreshed
        return refreshed.accessToken
    }

    /// Ends this iPhone's session. The service is told when it can be; the phone forgets the
    /// session either way, so signing out always works offline.
    func signOut() async {
        if let service, let refreshToken = session?.refreshToken {
            try? await service.signOut(refreshToken)
        }
        forget()
    }

    /// Deletes the account and everything the service holds for it: its Macs leave it and become
    /// accountless again. Apple requires this to be possible in the app.
    func deleteAccount() async -> Bool {
        guard let service else { return false }
        isWorking = true
        defer { isWorking = false }
        do {
            try await service.deleteAccount(try await accessToken())
            forget()
            return true
        } catch {
            failure = Self.words(for: error)
            return false
        }
    }

    func refreshHosts() async {
        guard let service, session != nil else { return }
        do {
            hosts = try await service.listHosts(try await accessToken())
        } catch {
            failure = Self.words(for: error)
            return
        }
        let identities = self.identities
        let hostIDs = hosts.map(\.hostID)
        addableHostIDs = await Task.detached(priority: .userInitiated) {
            Set(hostIDs.filter { hostID in
                identities.identity(hostID: hostID)?.serviceURL.host == MobileAccountDefaults.serviceURL.host
            })
        }.value
    }

    // MARK: - Linking a Mac

    /// Links a Mac to this account with the code it issued to this iPhone over their owner
    /// connection (`/api/hosted-link-code`). The Mac's installation secret never leaves it.
    func link(_ code: RemoteHostedLinkCodeDTO) async throws {
        guard let service else { throw Failure.service("unavailable") }
        guard URL(string: code.serviceURL)?.host == MobileAccountDefaults.serviceURL.host else {
            throw Failure.otherService
        }
        isWorking = true
        defer { isWorking = false }
        try await service.linkHost(try await accessToken(), hostID: code.hostID, linkCode: code.linkCode)
        await refreshHosts()
    }

    // MARK: - Reaching the account's Macs

    /// Shares, through iCloud Keychain, the identity of every Mac this iPhone has verified, while
    /// signed in. Called whenever the paired records are saved, so a Mac's replaced certificate
    /// reaches the other phones too. Keychain work runs off the main actor.
    func publishIdentities(from hosts: [PairedRemoteHost]) {
        guard case .signedIn = phase else { return }
        let changed = hosts.compactMap(MobileSyncedMacIdentity.vouched(by:)).filter { published[$0.hostID] != $0 }
        guard !changed.isEmpty else { return }
        for identity in changed { published[identity.hostID] = identity }
        let identities = self.identities
        Task.detached(priority: .utility) {
            for identity in changed { identities.publish(identity) }
        }
    }


    /// The pairing a scanned code would have produced, made from the account instead: a device
    /// credential and a one-use claim from the service, and the Mac's identity from iCloud
    /// Keychain. `RemoteAppModel.pair` runs it like any other, so the Mac redeems the claim with
    /// its own credential and the tunnel is pinned to the identity another phone verified.
    func pairingLink(hostID: String, deviceID: String) async throws -> HostedPairingLink {
        guard let service else { throw Failure.service("unavailable") }
        guard let identity = identities.identity(hostID: hostID), let code = identity.pairingCode else {
            throw Failure.noIdentity
        }
        guard identity.serviceURL.host == MobileAccountDefaults.serviceURL.host else { throw Failure.otherService }
        let token = try await accessToken()
        let credential = try await service.deviceCredential(token, hostID: hostID, deviceID: deviceID)
        let claim = try await service.ownerClaim(token, hostID: hostID, deviceID: deviceID)
        let link = credential.credential.withValue { rendezvous in
            HostedPairingLink(serviceURL: identity.serviceURL, hostID: hostID, deviceID: deviceID,
                              rendezvousCredential: rendezvous, bootstrapToken: claim.claim,
                              expiresAt: claim.expiresAt, pinnedFingerprintCode: code, now: now())
        }
        guard let link else { throw Failure.service("invalid") }
        return link
    }

    func isLinked(hostID: String?) -> Bool {
        guard let hostID else { return false }
        return hosts.contains { $0.hostID == hostID && $0.linkedToAccount }
    }

    // MARK: - Private Methods

    private func forget() {
        store.delete()
        session = nil
        hosts = []
        addableHostIDs = []
        phase = .signedOut
    }

    static func words(for error: Error) -> String {
        switch error {
        case Failure.notSignedIn: return MobileL10n.string("Sign in with Apple first.")
        case Failure.otherService: return MobileL10n.string("This Mac uses a different hosted service.")
        case Failure.alreadyLinked: return MobileL10n.string("This Mac is already linked to an account.")
        case Failure.noIdentity:
            return MobileL10n.string("Open Threading on an iPhone already paired with this Mac, signed in to the same Apple Account, or scan the Mac’s code here.")
        case PeerControlPlaneError.rejected(status: 409, _):
            return MobileL10n.string("This Mac is already linked to an account.")
        case PeerControlPlaneError.rejected(status: 429, _):
            return MobileL10n.string("Too many tries. Wait a moment and try again.")
        case PeerControlPlaneError.rejected(status: 401, _):
            return MobileL10n.string("Apple didn’t confirm the sign-in. Try again.")
        default:
            return MobileL10n.string("The Threading service couldn’t be reached. Try again.")
        }
    }

    /// Apple's identity token and authorization code, as the service reads them. Two short
    /// UTF-8 strings, decoded off the main actor's bookkeeping like every other decode.
    nonisolated private static func credentialStrings(_ credential: ASAuthorizationAppleIDCredential)
        -> (String, String)? {
        guard let token = credential.identityToken, let code = credential.authorizationCode,
              let identityToken = String(data: token, encoding: .utf8),
              let authorizationCode = String(data: code, encoding: .utf8) else { return nil }
        return (identityToken, authorizationCode)
    }

    private static func rawNonce() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func sha256(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
