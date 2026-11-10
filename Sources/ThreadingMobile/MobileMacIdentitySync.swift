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
    /// by scanning, or by a synced identity that was verified the same way.
    static func vouched(by host: PairedRemoteHost) -> MobileSyncedMacIdentity? {
        guard host.isOwnerDevice, host.hasPairedIdentity, let hostID = host.hostID,
              let fingerprint = host.pinnedFingerprint, RemoteHostFingerprint(hex: fingerprint) != nil,
              let serviceURL = host.hostedServiceURL else { return nil }
        return MobileSyncedMacIdentity(hostID: hostID, name: host.name, fingerprint: fingerprint,
                                       serviceURL: serviceURL)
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
