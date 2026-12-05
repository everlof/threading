import Foundation

// MARK: - Broadcast handoff

/// What Threading Remote tells its broadcast extension just before it opens the system's broadcast
/// picker: which paired Mac, and which chat on it.
///
/// Nothing can be handed to a broadcast extension directly. The person starts it from the system's
/// picker, and ReplayKit starts it in a process of its own, so the app writes this into the App
/// Group's defaults (`UserDefaults(suiteName: RemoteAppGroup.identifier)`) under one key and the
/// extension reads it when the broadcast starts. The pairing it names is read from the shared
/// Keychain (`RemoteSharedPairing`), so the handoff carries no credential.
///
/// It is not consumed. A broadcast started again soon after, from the picker or from Control
/// Center, goes to the same chat, and a handoff older than `freshness` is not believed, so a
/// broadcast started long after the person chose a chat asks them to choose one again. A newer
/// handoff replaces the older one.
public struct RemoteBroadcastHandoff: Codable, Equatable, Sendable {
    /// The one key it is written under in the App Group's defaults.
    public static let defaultsKey = "broadcast-handoff-v1"
    /// How long after it was written a handoff is believed. The picker opens right after the
    /// write; this leaves room for a person who reads the system's sheet before starting.
    public static let freshness: TimeInterval = 10 * 60
    /// A handoff dated this far ahead of the clock is believed too: the clock it was written by
    /// is this one, so only a clock set back can make one, and a short step back is forgiven.
    public static let clockSkew: TimeInterval = 60

    /// The pairing record's own id (`RemoteSharedPairing.id`), not the Mac's: one Mac can hold an
    /// owner pairing and guest capabilities beside it.
    public let pairingID: String
    /// The chat the broadcast belongs to, as the Mac names it in `/ws/broadcast/<session>`.
    public let sessionID: String
    public let writtenAt: Date

    public init(pairingID: String, sessionID: String, writtenAt: Date = Date()) {
        self.pairingID = pairingID
        self.sessionID = sessionID
        self.writtenAt = writtenAt
    }

    /// Whether the handoff names a pairing and a chat, and was written recently enough to believe.
    public func isFresh(at now: Date) -> Bool {
        guard !pairingID.isEmpty, !sessionID.isEmpty else { return false }
        let age = now.timeIntervalSince(writtenAt)
        return age >= -Self.clockSkew && age <= Self.freshness
    }

    /// Writes the handoff, replacing the one before.
    public func write(to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    /// The handoff in `defaults`, when there is one that reads and is fresh at `now`.
    public static func read(from defaults: UserDefaults, now: Date = Date()) -> RemoteBroadcastHandoff? {
        guard let data = defaults.data(forKey: defaultsKey),
              let handoff = try? JSONDecoder().decode(RemoteBroadcastHandoff.self, from: data),
              handoff.isFresh(at: now) else { return nil }
        return handoff
    }
}
