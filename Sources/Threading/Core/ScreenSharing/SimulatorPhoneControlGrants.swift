import Foundation

/// Which simulators the owner's paired phones may drive, remembered per exact device.
///
/// A phone may always watch the simulators in a chat it can see, as it can follow the chat's
/// browser tabs. Driving one is this separate grant, given at the Mac where the person sits, and
/// it lasts across launches until it is taken back there: Threading relaunches on every install,
/// so a grant forgotten on relaunch would be given again all day. It never floats from one device
/// to another, and it does not replace the Mac's own control consent
/// (`SimulatorInputConsentController`), which every phone touch also needs.
@MainActor
final class SimulatorPhoneControlGrants {
    static let shared = SimulatorPhoneControlGrants()
    /// Posted with the device in `deviceIDKey` whenever a grant is given or taken back.
    nonisolated static let didChange = Notification.Name("codes.threading.simulator.phoneControlDidChange")
    nonisolated static let deviceIDKey = "deviceID"

    private enum Storage {
        /// The UDIDs a phone may drive, most recently granted last.
        static let grantedDeviceIDsKey = "codes.threading.simulator.phoneControlDeviceIDs"
        /// Bounded like the Mac's own control grants, so a machine that churns simulators does
        /// not grow the list without end.
        static let maximumRememberedGrants = 64
    }

    private let store: UserDefaults
    private let notificationCenter: NotificationCenter

    /// `store` defaults to `PreferenceStore.shared` so a hosted test writes a scratch suite rather
    /// than the developer's own preferences, as every stored user choice does.
    init(store: UserDefaults = PreferenceStore.shared, notificationCenter: NotificationCenter = .default) {
        self.store = store
        self.notificationCenter = notificationCenter
    }

    func allowsPhoneControl(of deviceID: SimulatorDeviceID) -> Bool {
        grantedDeviceIDs().contains(deviceID.rawValue)
    }

    func setPhoneControl(_ allowed: Bool, for deviceID: SimulatorDeviceID) {
        let granted = grantedDeviceIDs()
        var updated = granted.filter { $0 != deviceID.rawValue }
        if allowed {
            updated.append(deviceID.rawValue)
            if updated.count > Storage.maximumRememberedGrants {
                updated.removeFirst(updated.count - Storage.maximumRememberedGrants)
            }
        }
        guard updated != granted else { return }
        store.set(updated, forKey: Storage.grantedDeviceIDsKey)
        notificationCenter.post(
            name: Self.didChange,
            object: self,
            userInfo: [Self.deviceIDKey: deviceID.rawValue]
        )
    }

    private func grantedDeviceIDs() -> [String] {
        store.stringArray(forKey: Storage.grantedDeviceIDsKey) ?? []
    }
}
