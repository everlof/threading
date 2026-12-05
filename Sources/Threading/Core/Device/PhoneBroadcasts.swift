import Foundation
import os

/// A broadcast from this iPhone started or ended, so a pane that shows the phone can ask for live
/// video again.
struct PhoneBroadcastDidChange: AppEvent {
    static let name = Notification.Name("PhoneBroadcastDidChange")
    let device: PhysicalDeviceID
}

/// The iPhones broadcasting to this Mac, each under the hardware identity its broadcast was bound
/// to.
///
/// A broadcast joins once the Mac has decided which iPhone it is and leaves when it ends. A phone
/// broadcasts once at a time: a newer broadcast from the same phone is that phone starting again,
/// so it ends the older one with `replaced`.
///
/// A pane opens a broadcast as it opens the cable's video, as a `PhysicalDeviceLiveScreen`, and an
/// open screen is the demand: the phone encodes only while one is open. Each broadcast also knows
/// the paired owner device it came from, so screen sharing never lists a phone its own screen.
///
/// Thread-safe, without the main actor: broadcasts join and leave from the remote server's queue
/// and their decoding, and a pane asks from wherever it captures.
final class PhoneBroadcasts: Sendable {
    static let shared = PhoneBroadcasts()

    private let broadcasts = OSAllocatedUnfairLock<[PhysicalDeviceID: PhoneBroadcastSession]>(initialState: [:])
    /// Where `PhoneBroadcastDidChange` is posted.
    private let notificationCenter: NotificationCenter

    init(notificationCenter: NotificationCenter = .default) {
        self.notificationCenter = notificationCenter
    }

    /// Whether the phone is broadcasting to this Mac. Asking starts nothing.
    func isBroadcasting(_ device: PhysicalDeviceID) -> Bool {
        broadcasts.withLock { $0[device] != nil }
    }

    /// The iPhones this paired owner device is broadcasting from: the screens it is never shown,
    /// since it would watch itself, a mirror of a mirror. In practice one phone at most.
    func phones(broadcastBy ownerDevice: String) -> Set<PhysicalDeviceID> {
        broadcasts.withLock { broadcasts in
            Set(broadcasts.lazy.filter { $0.value.ownerDevice == ownerDevice }.map(\.key))
        }
    }

    /// The phone's broadcast as a live screen, or nil when it is not broadcasting. The phone sends
    /// pictures while the screen is open, and `stop` lets it rest.
    func liveScreen(for device: PhysicalDeviceID) -> PhysicalDeviceLiveScreen? {
        broadcasts.withLock { $0[device] }?.liveScreen()
    }

    /// A bound broadcast joins, ending one from the same phone that was here before it.
    func register(_ broadcast: PhoneBroadcastSession, for device: PhysicalDeviceID) {
        let replaced = broadcasts.withLock { broadcasts -> PhoneBroadcastSession? in
            defer { broadcasts[device] = broadcast }
            return broadcasts[device]
        }
        replaced?.end(.replaced)
        notificationCenter.post(PhoneBroadcastDidChange(device: device))
    }

    /// An ended broadcast leaves, unless a newer one from the phone has taken its place.
    func remove(_ broadcast: PhoneBroadcastSession, for device: PhysicalDeviceID) {
        let removed = broadcasts.withLock { broadcasts -> Bool in
            guard broadcasts[device] === broadcast else { return false }
            broadcasts[device] = nil
            return true
        }
        if removed { notificationCenter.post(PhoneBroadcastDidChange(device: device)) }
    }
}
