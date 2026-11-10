import Foundation
import Security
import ThreadingRemoteKit

// MARK: - Mac identities through iCloud Keychain

/// A Mac's certificate fingerprint, carried to this person's other iPhones by iCloud Keychain.
///
/// A phone reaching an account's Mac through a claim has no QR code, and the code is what pins
/// the Mac: without a pin, whoever relays the tunnel could stand in for the Mac. So the phone that
/// scanned the code publishes the fingerprint it verified, and a phone signed in to the same Apple
/// Account reads it from iCloud Keychain — end-to-end encrypted by Apple, never through the
/// Threading service, which therefore cannot vouch for a Mac it does not run. A fingerprint is no
/// secret; what matters is that nobody else can write it. Without iCloud Keychain a new phone scans
/// the Mac's code once, as before.
struct MobileSyncedMacIdentity: Codable, Equatable, Sendable {
    let hostID: String
    let name: String
    /// The Mac's certificate SHA-256, 64 lower-case hex characters, as `/api/me` reports it.
    let fingerprint: String
    let serviceURL: URL

    /// The code the pairing flow pins, derived from the full fingerprint.
    var pairingCode: String? { RemoteHostFingerprint(hex: fingerprint)?.pairingCode }

    /// What a phone can vouch for: an owner pairing over Hosted Direct whose identity it verified
    /// by scanning, or by a synced identity that was verified the same way; and a Linked Workroom
    /// membership held through the account, whose pairing verified the Mac against the code its
    /// invitation carried and kept the whole fingerprint that code names.
    static func vouched(by host: PairedRemoteHost) -> MobileSyncedMacIdentity? {
        guard host.isOwnerDevice || host.isAccountMembership, host.hasPairedIdentity, let hostID = host.hostID,
              let fingerprint = host.pinnedFingerprint, RemoteHostFingerprint(hex: fingerprint) != nil,
              let serviceURL = host.hostedServiceURL else { return nil }
        return MobileSyncedMacIdentity(hostID: hostID, name: host.name, fingerprint: fingerprint,
                                       serviceURL: serviceURL)
    }
}

/// Reads the whole fingerprint of the certificate a pinned origin presents.
///
/// A membership held through the account is pinned by the 128 bits of the Mac's fingerprint its
/// invitation carried, and a Mac tells a guest nothing about its identity, but vouching for the
/// Mac to this person's other iPhones takes the whole digest. So the pairing reads it off one more
/// handshake through the same tunnel, checked against the same pin, and abandons the connection
/// once the certificate is read: nothing is sent to the Mac. Bounded by `timeout`; nil when the
/// handshake does not come, or presents a certificate the pin does not name.
enum MobileMacIdentityProbe {
    static let timeout: TimeInterval = 5

    static func fingerprint(
        origin: URL,
        pins: RemoteHostPinSet,
        timeout: TimeInterval = MobileMacIdentityProbe.timeout
    ) async -> RemoteHostFingerprint? {
        let capture = LeafCapture(pins: pins)
        let session = URLSession(configuration: .ephemeral, delegate: capture, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: origin, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "HEAD"
        _ = try? await session.data(for: request)
        return capture.fingerprint
    }

    /// The decision, apart from the session: the leaf's whole digest when it is the pinned one.
    static func verified(leafCertificate: Data?, pins: RemoteHostPinSet) -> RemoteHostFingerprint? {
        guard let leafCertificate,
              RemoteCertificatePinning.evaluate(certificateDER: leafCertificate, against: pins) == .accepted
        else { return nil }
        return RemoteHostFingerprint(certificateDER: leafCertificate)
    }

    /// Lock-owned state: the session calls back on its own queue.
    private final class LeafCapture: NSObject, URLSessionDelegate, @unchecked Sendable {
        private let pins: RemoteHostPinSet
        private let lock = NSLock()
        private var captured: RemoteHostFingerprint?

        init(pins: RemoteHostPinSet) {
            self.pins = pins
        }

        var fingerprint: RemoteHostFingerprint? { lock.withLock { captured } }

        func urlSession(
            _ session: URLSession,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
               let trust = challenge.protectionSpace.serverTrust {
                let verified = MobileMacIdentityProbe.verified(
                    leafCertificate: RemoteCertificatePinning.leafCertificateData(in: trust),
                    pins: pins
                )
                lock.withLock { captured = verified }
            }
            // The certificate is what was wanted; the request itself is never sent.
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}

protocol MobileMacIdentitySyncing: Sendable {
    func identity(hostID: String) -> MobileSyncedMacIdentity?
    func publish(_ identity: MobileSyncedMacIdentity)
}

/// Synchronizable Keychain items, one per Mac. iCloud Keychain needs them readable after the
/// first unlock rather than this-device-only, which is what lets them travel.
struct ICloudKeychainMacIdentities: MobileMacIdentitySyncing {
    private static let service = "codes.threading.mobile.mac-identity"

    private func query(hostID: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: hostID,
         kSecAttrSynchronizable as String: kCFBooleanTrue as Any]
    }

    func identity(hostID: String) -> MobileSyncedMacIdentity? {
        var lookup = query(hostID: hostID)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
              let identity = try? JSONDecoder().decode(MobileSyncedMacIdentity.self, from: data),
              identity.hostID == hostID, RemoteHostFingerprint(hex: identity.fingerprint) != nil
        else { return nil }
        return identity
    }

    func publish(_ identity: MobileSyncedMacIdentity) {
        guard let data = try? JSONEncoder().encode(identity) else { return }
        let lookup = query(hostID: identity.hostID)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        if SecItemUpdate(lookup as CFDictionary, attributes as CFDictionary) == errSecItemNotFound {
            SecItemAdd(lookup.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
    }
}
