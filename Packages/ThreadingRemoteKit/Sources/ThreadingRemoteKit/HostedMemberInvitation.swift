import Foundation

/// An invitation to a Linked Workroom that a person accepts by signing in, not by holding it.
///
/// A `HostedPairingLink` carries a rendezvous credential and a bearer, so whoever opens it first
/// is in, on that one phone, while the Mac is awake to answer. This carries neither. Its code is
/// registered with the hosted service for one of the Mac's workroom people; the person signs in
/// with Apple and claims it there, which binds their account to that person. From then on any
/// device signed into that account asks the service for its own credential and a one-use claim,
/// and the Mac redeems the claim and checks the binding before it lets the device in.
///
/// So the code is delivery, not access: it works once, only with a sign-in, and the Mac need not
/// be awake when it is claimed. It still travels in a fragment, like every other invitation, and
/// it carries the Mac's identity pin, which is how the first device verifies the Mac it reaches.
///
/// The payload shares `THREADING://PAIR#…` with `HostedPairingLink` so the invitation page and
/// the universal link need nothing new; version 3 is what tells them apart. An older app refuses
/// version 3 as an invalid link rather than misreading it.
public struct HostedMemberInvitation: Equatable, Hashable, Sendable {
    public static let payloadVersion = 3
    public static let invitationPrefix = "th_invite_"
    /// The Mac's name as the person will read it. Bounded because it is shown before anything
    /// about the invitation has been checked.
    public static let maximumHostNameBytes = 128

    public let serviceURL: URL
    public let hostID: String
    public let hostName: String?
    public let invitation: String
    public let expiresAt: Date
    public let pinnedFingerprintCode: String

    private struct Payload: Codable {
        let v: Int
        let s: String
        let h: String
        let n: String?
        let i: String
        let e: Double
        let p: String
        /// Always `workroom`: the invitation page reads it to say what the link is for.
        let k: String
    }

    public init?(
        serviceURL: URL,
        hostID: String,
        hostName: String?,
        invitation: String,
        expiresAt: Date,
        pinnedFingerprintCode: String,
        now: Date = Date()
    ) {
        guard RemoteHostPin(pairingCode: pinnedFingerprintCode) != nil,
              let serviceURL = HostedPairingLink.normalizedServiceURL(serviceURL),
              HostedPairingLink.isIdentifier(hostID),
              Self.isInvitation(invitation),
              hostName.map(Self.isHostName) ?? true,
              expiresAt > now,
              expiresAt <= now.addingTimeInterval(370 * 24 * 60 * 60) else {
            return nil
        }
        self.serviceURL = serviceURL
        self.hostID = hostID
        self.hostName = hostName
        self.invitation = invitation
        self.expiresAt = expiresAt
        self.pinnedFingerprintCode = pinnedFingerprintCode
    }

    public init?(string: String, now: Date = Date()) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= HostedPairingLink.maximumEncodedBytes,
              let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == RemoteInvitation.scheme,
              components.host?.lowercased() == RemoteInvitation.pairHost,
              components.user == nil,
              components.password == nil,
              components.port == nil,
              components.path.isEmpty,
              components.query == nil,
              let fragment = components.fragment,
              let data = Data(
                  base64URLEncoded: fragment,
                  maximumBytes: HostedPairingLink.maximumEncodedBytes
              ),
              let payload = try? JSONDecoder().decode(Payload.self, from: data),
              payload.v == Self.payloadVersion,
              payload.k == HostedPairingLink.Purpose.workroom.rawValue,
              let serviceURL = URL(string: payload.s),
              let validated = Self(
                  serviceURL: serviceURL,
                  hostID: payload.h,
                  hostName: payload.n,
                  invitation: payload.i,
                  expiresAt: Date(timeIntervalSince1970: payload.e),
                  pinnedFingerprintCode: payload.p,
                  now: now
              ) else {
            return nil
        }
        self = validated
    }

    /// Upper case for the same reason as `HostedPairingLink`'s: a QR code in alphanumeric mode.
    public var scannablePayload: String {
        let payload = Payload(
            v: Self.payloadVersion,
            s: serviceURL.absoluteString,
            h: hostID,
            n: hostName,
            i: invitation,
            e: expiresAt.timeIntervalSince1970,
            p: pinnedFingerprintCode,
            k: HostedPairingLink.Purpose.workroom.rawValue
        )
        guard let data = try? JSONEncoder().encode(payload) else { return "" }
        return "THREADING://PAIR#\(data.base64URLEncodedString())"
    }

    public var isExpired: Bool { expiresAt <= Date() }

    /// `th_invite_` and 43 characters of base64url, exactly what the service issues.
    public static func isInvitation(_ value: String) -> Bool {
        guard value.hasPrefix(invitationPrefix) else { return false }
        let body = value.dropFirst(invitationPrefix.count)
        return body.count == 43 && body.unicodeScalars.allSatisfy { scalar in
            switch scalar.value {
            case 45, 48...57, 65...90, 95, 97...122: true
            default: false
            }
        }
    }

    private static func isHostName(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= maximumHostNameBytes
            && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}
