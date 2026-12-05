import Foundation

// MARK: - App Group

/// The App Group Threading Remote shares with its extensions.
///
/// One identifier with two uses. It names the container the usage widget reads
/// (`UsageGlanceStore`), and on iOS an App Group is also a Keychain access group that every target
/// in it can read, which is how the broadcast extension reads the app's pairing without a
/// credential of its own. Each target's entitlements name it as well.
public enum RemoteAppGroup {
    public static let identifier = "group.codes.threading.mobile"
}

// MARK: - Shared Keychain items

/// A Keychain item the iPhone app keeps in the App Group's access group, where its extensions can
/// read it.
///
/// The app is the only writer. An extension reads an item with `RemoteAppGroup.identifier` as its
/// access group and never writes one: a device id an extension minted would be one no Mac knows,
/// and a pairing it rewrote could lose the app's newer one.
public struct RemoteSharedKeychainItem: Equatable, Hashable, Sendable {
    public let service: String
    public let account: String

    public init(service: String, account: String) {
        self.service = service
        self.account = account
    }

    /// The paired Macs: one JSON array of the app's records, which `RemoteSharedPairing` reads.
    public static let pairedHosts = Self(
        service: "codes.threading.mobile.remote-hosts",
        account: "paired-hosts-v1"
    )

    /// This iPhone's device id, as UTF-8. Every grant a Mac holds for the phone is bound to it.
    public static let deviceIdentity = Self(
        service: "codes.threading.mobile.device-identity",
        account: "device-id-v1"
    )
}

// MARK: - The pairing an extension reads

/// One paired Mac, as an app extension reads it from the shared Keychain.
///
/// The app's record also carries the hosted route's credential, whose type comes with WebRTC, and
/// an extension living inside a memory limit of about 50 MB cannot link that. So this decodes the
/// same JSON for the parts an extension needs and ignores every other key: the Mac's address and
/// bearer, the LAN doors it advertised and the policy that admits them, and the pins its
/// certificate is checked against. It is never encoded, because the app is the item's only
/// writer.
public struct RemoteSharedPairing: Decodable, Equatable, Sendable {
    /// The record's own id. One Mac can hold an owner pairing and guest capabilities beside it,
    /// so this, not `hostID`, names one pairing.
    public let id: String
    /// The Mac's stable identity. Nil for a record from before the Mac first answered `/api/me`.
    public let hostID: String?
    public let name: String
    /// The share scope the bearer was issued for. Nil, or `all`, is this iPhone's own pairing.
    public let scope: String?
    /// The address the pairing was made at, and the bearer every request presents.
    public let link: RemoteConnectionLink
    /// Every route the Mac advertised. Nil for a record from before Macs advertised them, and for
    /// a guest capability, which is told only the door it was minted against.
    public let endpoints: [RemoteHostEndpointDTO]?
    public let connectionPolicy: RemoteHostConnectionPolicy?
    /// The Mac's certificate fingerprint as `/api/me` gave it, 64 lower-case hex characters.
    public let pinnedFingerprint: String?
    /// The successor the Mac announced over a pinned connection, in the same spelling.
    public let nextPinnedFingerprint: String?

    /// Whether this is the iPhone's own pairing rather than a guest's capability. Only an owner
    /// device may broadcast its screen to the Mac.
    public var isOwnerDevice: Bool {
        scope == nil || scope == RemoteShareScope.all.rawValue
    }

    /// The pins the Mac's certificate is checked against, as the app's record answers them: what
    /// the Mac said over a channel that had already proved its key, and otherwise the code
    /// scanned off its screen. Nil for a record that was never given anything to check.
    public var pinSet: RemoteHostPinSet? {
        if let pinnedFingerprint, let current = RemoteHostPin(hex: pinnedFingerprint) {
            return RemoteHostPinSet(
                current: current,
                next: nextPinnedFingerprint.flatMap(RemoteHostPin.init(hex:))
            )
        }
        guard let code = link.pinnedFingerprintCode,
              let scanned = RemoteHostPin(pairingCode: code) else { return nil }
        return RemoteHostPinSet(current: scanned)
    }

    /// The Mac's LAN doors this pairing admits, in the order the app tries them: the same
    /// fail-closed selection, with every other kind of route left out.
    public var lanEndpoints: [RemoteHostEndpointDTO] {
        guard let endpoints else { return [] }
        return RemoteHostEndpointSelection.ordered(
            endpoints,
            policy: connectionPolicy ?? .privateOnly,
            currentBaseURL: link.baseURL
        ).filter { $0.kind == RemoteHostEndpointKind.lan }
    }

    /// The pairings in the shared item's bytes, which are one JSON array as the app wrote it.
    public static func list(from data: Data) throws -> [RemoteSharedPairing] {
        try JSONDecoder().decode([RemoteSharedPairing].self, from: data)
    }
}
