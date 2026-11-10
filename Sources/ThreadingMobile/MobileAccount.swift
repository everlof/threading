import AuthenticationServices
import CryptoKit
import Foundation
import Security
import ThreadingPeerTransport
import ThreadingRemoteKit

// MARK: - Threading account

/// This iPhone's Threading account: who signed in with Apple, which Macs that account owns, and
/// which Macs' Linked Workrooms it answers in.
///
/// Signing in does not reach a Mac by itself. A Mac joins the account when its owner links it
/// from a phone already paired with it (`link(_:)`), and from then on the account can reach it
/// (`docs/feature-drafts/threading-accounts.md`, slice 1). A workroom person's invitation is
/// claimed by signing in (`claim(_:)`, slice 2), and from then on every device of the account
/// can answer there. Local network and Tailscale pairing never need an account.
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
    /// Binds this account to the Mac's workroom person the invitation names. Claiming one this
    /// account already claimed answers the same membership.
    func claimInvitation(_ accessToken: PeerControlPlaneBearer, hostID: String, invitation: String) async throws
        -> PeerAccountMembership
    func listMemberships(_ accessToken: PeerControlPlaneBearer) async throws -> [PeerAccountMembership]
    /// A one-use, two-minute claim for this device on a Mac whose person this account is.
    func memberClaim(_ accessToken: PeerControlPlaneBearer, hostID: String, deviceID: String) async throws
        -> (claim: String, expiresAt: Date)
    /// Gives back a device credential the account was issued.
    func revokeDevice(_ accessToken: PeerControlPlaneBearer, hostID: String, deviceID: String) async throws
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

    func claimInvitation(_ accessToken: PeerControlPlaneBearer, hostID: String, invitation: String) async throws
        -> PeerAccountMembership {
        try await client.claimMemberInvitation(accessToken: accessToken, hostID: hostID, invitation: invitation)
    }

    func listMemberships(_ accessToken: PeerControlPlaneBearer) async throws -> [PeerAccountMembership] {
        try await client.listMemberships(accessToken: accessToken)
    }

    func memberClaim(_ accessToken: PeerControlPlaneBearer, hostID: String, deviceID: String) async throws
        -> (claim: String, expiresAt: Date) {
        try await client.issueMemberClaim(accessToken: accessToken, hostID: hostID, deviceID: deviceID)
    }

    /// The same route the host's credential revokes a device on, which the account may take for
    /// a credential it was issued.
    func revokeDevice(_ accessToken: PeerControlPlaneBearer, hostID: String, deviceID: String) async throws {
        try await client.revokeDeviceCredential(hostCredential: accessToken, hostID: hostID, deviceID: deviceID)
    }
}

/// What `MobileAccount` hands `RemoteAppModel.pair` for one of its Linked Workroom memberships:
/// the hosted pairing a scanned code would have produced, presenting a member claim instead of a
/// bootstrap, and the device credential the account was issued, which the record keeps as its own
/// hosted credential. The Mac issues such a record none.
struct MobileAccountMemberPairing: Sendable {
    let link: HostedPairingLink
    let credential: PeerDeviceServiceCredential
    /// The account the membership, and therefore the record, belongs to.
    let accountID: String
}

/// What an account-backed Linked Workroom record asks of the account that holds it: a new device
/// credential before the old one runs out, and giving one back when the record goes. Nil, or an
/// account other than the record's, leaves the record as it is. `MobileAccount` in the app.
@MainActor
protocol MobileMembershipCredentialSource: AnyObject, Sendable {
    func renewedMembershipCredential(accountID: String, hostID: String, deviceID: String) async throws
        -> PeerDeviceServiceCredential?
    func revokeMembershipCredential(accountID: String, hostID: String, deviceID: String) async
}

/// Where one of the account's Linked Workroom memberships stands on this iPhone.
enum MobileMembershipPlacement: Equatable, Sendable {
    /// This iPhone answers there through the account.
    case here
    /// Another iPhone of this person vouched for the Mac through iCloud Keychain, so it can be
    /// added here without the invitation.
    case addable
    /// Nothing on this iPhone can pin that Mac yet; opening its invitation here adds it.
    case needsInvitation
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
        /// The Linked Workroom invitation's time ran out before it was accepted.
        case invitationExpired
        /// No phone of this person has shared that Linked Workroom's Mac, so only its invitation
        /// can pin it here.
        case invitationNeeded
        /// The Mac no longer has this account as its workroom person.
        case membershipEnded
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
    /// The Macs whose Linked Workroom this account answers in, as last read from the service.
    @Published private(set) var memberships: [PeerAccountMembership] = []
    /// Those whose Mac another phone of this person vouched for through iCloud Keychain, so this
    /// iPhone can add them without their invitation. Whether one is here already is
    /// `placement(of:paired:)`'s question.
    @Published private(set) var addableMembershipHostIDs: Set<String> = []
    /// Set by the app: forgets this iPhone's account-backed Linked Workroom memberships
    /// (`RemoteAppModel.endAccountMemberships`). Signing out runs it while the session can still
    /// give their credentials back; deleting the account runs it once the service has removed
    /// them with the account.
    var endMemberships: (@MainActor () async -> Void)?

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

    /// Reads the Keychain again when it could not be read at launch, before the first unlock. A
    /// tapped invitation is the moment that matters: by then the phone is in somebody's hand.
    func restoreIfUnavailable() {
        guard phase == .unavailable, let restored = try? store.load() else { return }
        session = restored
        phase = .signedIn(accountID: restored.accountID)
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

    /// Ends this iPhone's session. Its Linked Workroom memberships go first, while the session can
    /// still give back the credentials they hold — each bounded, as forgetting a record is. The
    /// service is told when it can be; the phone forgets the session either way, so signing out
    /// always works offline.
    func signOut() async {
        isWorking = true
        defer { isWorking = false }
        await endMemberships?()
        if let service, let refreshToken = session?.refreshToken {
            try? await service.signOut(refreshToken)
        }
        forget()
    }

    /// Deletes the account and everything the service holds for it: its Macs leave it and become
    /// accountless again, and the Linked Workrooms it joined end. Apple requires this to be
    /// possible in the app.
    func deleteAccount() async -> Bool {
        guard let service else { return false }
        isWorking = true
        defer { isWorking = false }
        do {
            try await service.deleteAccount(try await accessToken())
            forget()
            // The service removed their credentials with the account; only the records are left.
            await endMemberships?()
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
        await refreshMemberships()
        let identities = self.identities
        let hostIDs = hosts.map(\.hostID)
        let membershipHostIDs = memberships.map(\.hostID)
        let (addableHosts, addableMemberships) = await Task.detached(priority: .userInitiated) {
            (Self.vouched(hostIDs, by: identities), Self.vouched(membershipHostIDs, by: identities))
        }.value
        addableHostIDs = addableHosts
        addableMembershipHostIDs = addableMemberships
    }

    /// The account's Linked Workroom memberships. Quiet when the service cannot say: one that
    /// does not know the route yet must not make the whole account read as unreachable, and the
    /// last list read stays until a newer one arrives.
    private func refreshMemberships() async {
        guard let service, let token = try? await accessToken(),
              let listed = try? await service.listMemberships(token) else { return }
        memberships = listed
    }

    /// The Macs among `hostIDs` another phone of this person shared through iCloud Keychain, on
    /// this account's service. Keychain reads, so callers run it off the main actor.
    nonisolated private static func vouched(_ hostIDs: [String], by identities: MobileMacIdentitySyncing)
        -> Set<String> {
        Set(hostIDs.filter { hostID in
            identities.identity(hostID: hostID)?.serviceURL.host == MobileAccountDefaults.serviceURL.host
        })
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

    // MARK: - Linked Workroom memberships

    /// Claims a Linked Workroom invitation for this account: from now on the account is that
    /// Mac's workroom person, on every device it signs in on. Claiming one this account already
    /// claimed answers the same membership, which is how a second device without a synced
    /// identity joins — by opening the same invitation.
    @discardableResult
    func claim(_ invitation: HostedMemberInvitation) async throws -> PeerAccountMembership {
        guard let service else { throw Failure.service("unavailable") }
        guard invitation.serviceURL.host == MobileAccountDefaults.serviceURL.host else { throw Failure.otherService }
        guard invitation.expiresAt > now() else { throw Failure.invitationExpired }
        let membership = try await service.claimInvitation(try await accessToken(), hostID: invitation.hostID,
                                                           invitation: invitation.invitation)
        guard membership.hostID == invitation.hostID else { throw Failure.service("invalid") }
        memberships.removeAll { $0.hostID == membership.hostID }
        memberships.append(membership)
        return membership
    }

    /// An invitation, accepted: claimed for this account, then paired from the account with the
    /// Mac's identity the invitation carried as its pin.
    func memberPairing(accepting invitation: HostedMemberInvitation, deviceID: String) async throws
        -> MobileAccountMemberPairing {
        try await claim(invitation)
        return try await memberPairingLink(hostID: invitation.hostID, deviceID: deviceID,
                                           pinnedFingerprintCode: invitation.pinnedFingerprintCode)
    }

    /// One of the account's memberships, added on this iPhone without its invitation: pinned to
    /// the identity another phone of this person verified and shared through iCloud Keychain.
    func memberPairingLink(hostID: String, deviceID: String) async throws -> MobileAccountMemberPairing {
        let identities = self.identities
        let identity = await Task.detached(priority: .userInitiated) {
            identities.identity(hostID: hostID)
        }.value
        guard let identity, let code = identity.pairingCode else { throw Failure.invitationNeeded }
        guard identity.serviceURL.host == MobileAccountDefaults.serviceURL.host else { throw Failure.otherService }
        return try await memberPairingLink(hostID: hostID, deviceID: deviceID, pinnedFingerprintCode: code)
    }

    /// The pairing a member's device presents, made from the account the way `pairingLink`
    /// makes an owner's: a one-use member claim the Mac redeems with its own credential, and a
    /// device credential the account is issued for this iPhone. The tunnel is pinned to
    /// `pinnedFingerprintCode`, and the record keeps the credential as its own.
    ///
    /// The claim is asked for first. It changes nothing until it is redeemed, while a new device
    /// credential replaces the one the service holds for this iPhone on that Mac — so that is
    /// asked for only once the claim says the membership stands, and a record already here takes
    /// it at once (`RemoteAppModel.pair`).
    func memberPairingLink(hostID: String, deviceID: String, pinnedFingerprintCode: String) async throws
        -> MobileAccountMemberPairing {
        guard let service else { throw Failure.service("unavailable") }
        guard case .signedIn(let accountID) = phase else { throw Failure.notSignedIn }
        let token = try await accessToken()
        let claim: (claim: String, expiresAt: Date)
        do {
            claim = try await service.memberClaim(token, hostID: hostID, deviceID: deviceID)
        } catch PeerControlPlaneError.rejected(status: 404, code: "hostNotFound") {
            memberships.removeAll { $0.hostID == hostID }
            throw Failure.membershipEnded
        }
        let credential = try await service.deviceCredential(token, hostID: hostID, deviceID: deviceID)
        let link = credential.credential.withValue { rendezvous in
            HostedPairingLink(serviceURL: MobileAccountDefaults.serviceURL, hostID: hostID, deviceID: deviceID,
                              rendezvousCredential: rendezvous, bootstrapToken: claim.claim,
                              expiresAt: claim.expiresAt, pinnedFingerprintCode: pinnedFingerprintCode,
                              purpose: .workroom, now: now())
        }
        guard let link, credential.hostID == hostID, credential.deviceID == deviceID else {
            throw Failure.service("invalid")
        }
        return MobileAccountMemberPairing(link: link, credential: credential, accountID: accountID)
    }

    /// Where a membership stands on this iPhone, given the records it holds.
    func placement(of membership: PeerAccountMembership, paired hosts: [PairedRemoteHost])
        -> MobileMembershipPlacement {
        if hosts.contains(where: { $0.isAccountMembership && $0.hostID == membership.hostID }) { return .here }
        return addableMembershipHostIDs.contains(membership.hostID) ? .addable : .needsInvitation
    }

    // MARK: - Private Methods

    private func forget() {
        store.delete()
        session = nil
        hosts = []
        addableHostIDs = []
        memberships = []
        addableMembershipHostIDs = []
        phase = .signedOut
    }

    /// One short sentence for what went wrong. The service's codes for a Linked Workroom are
    /// read before the status alone, which is what a Mac's linking refusals are told apart by.
    nonisolated static func words(for error: Error) -> String {
        switch error {
        case Failure.notSignedIn: return MobileL10n.string("Sign in with Apple first.")
        case Failure.otherService: return MobileL10n.string("This Mac uses a different hosted service.")
        case Failure.alreadyLinked: return MobileL10n.string("This Mac is already linked to an account.")
        case Failure.noIdentity:
            return MobileL10n.string("Open Threading on an iPhone already paired with this Mac, signed in to the same Apple Account, or scan the Mac’s code here.")
        case Failure.invitationExpired: return MobileL10n.string("This invitation has expired. Ask for a new one.")
        case Failure.invitationNeeded: return MobileL10n.string("Open the invitation on this iPhone to add it here.")
        case Failure.membershipEnded: return MobileL10n.string("This Linked Workroom no longer includes you.")
        case PeerControlPlaneError.rejected(status: 404, code: "invitationInvalid"):
            return MobileL10n.string("This invitation has expired or was withdrawn. Ask for a new one.")
        case PeerControlPlaneError.rejected(status: 409, code: "invitationClaimed"):
            return MobileL10n.string("This invitation was already accepted with another Apple Account.")
        case PeerControlPlaneError.rejected(status: 409, code: "ownerAccount"):
            return MobileL10n.string("This invitation is to your own Mac, which your account already reaches.")
        case PeerControlPlaneError.rejected(status: 409, code: "accountBound"):
            return MobileL10n.string("Your account already answers on this Mac as someone else.")
        case PeerControlPlaneError.rejected(status: 409, code: "deviceTaken"):
            return MobileL10n.string("This iPhone is already paired with this Mac.")
        case PeerControlPlaneError.rejected(status: 429, code: "membershipLimit"):
            return MobileL10n.string("This account or this Mac has reached its Linked Workroom limit.")
        case PeerControlPlaneError.rejected(status: 429, code: "memberDeviceLimit"):
            return MobileL10n.string("You answer on this Mac from as many devices as it allows. Sign out on one you no longer use.")
        case PeerControlPlaneError.rejected(status: 429, code: "deviceLimit"):
            return MobileL10n.string("This Mac has no room for another device. Its owner can remove one.")
        case PeerControlPlaneError.rejected(status: 403, code: "accountRequired"):
            return MobileL10n.string("Sign in with Apple first.")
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

// MARK: - MobileMembershipCredentialSource

extension MobileAccount: MobileMembershipCredentialSource {
    /// Signed out, or signed in as another account, there is nobody to ask: nil.
    func renewedMembershipCredential(accountID: String, hostID: String, deviceID: String) async throws
        -> PeerDeviceServiceCredential? {
        guard let service, phase == .signedIn(accountID: accountID) else { return nil }
        return try await service.deviceCredential(try await accessToken(), hostID: hostID, deviceID: deviceID)
    }

    /// Best effort: a credential that is not given back still expires on its own, and the Mac
    /// stops admitting the device once its person is signed out or removed there.
    func revokeMembershipCredential(accountID: String, hostID: String, deviceID: String) async {
        guard let service, phase == .signedIn(accountID: accountID),
              let token = try? await accessToken() else { return }
        try? await service.revokeDevice(token, hostID: hostID, deviceID: deviceID)
    }
}
