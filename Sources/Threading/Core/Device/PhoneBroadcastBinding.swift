import Foundation
import ThreadingRemoteKit

/// Which iPhone a broadcast comes from.
///
/// The iPhone tab knows a phone by its hardware UDID from CoreDevice, and an iOS app cannot read
/// its own, so a broadcast says only its model (`utsname.machine`, CoreDevice's `productType`) and
/// its iOS version. This is the live-video binding rule (`PhysicalDeviceLiveScreenBinding`)
/// applied to a broadcast: bind only when nothing else could be the phone. The phone's word is
/// never taken for a UDID, since one paired phone could then take another's screen and its agent
/// grant, and there is no name check, because iOS gives an app only a generic name.
enum PhoneBroadcastBinding {
    /// The phone `remembered` from an earlier broadcast keeps the binding while it is still the
    /// model the broadcast says, whatever its iOS version is now. Otherwise exactly one iPhone this
    /// Mac knows must have both the model and the version.
    static func resolve(
        machine: String,
        osVersion: String,
        catalogue: [PhysicalDevice],
        remembered: PhysicalDeviceID?
    ) -> Result<PhysicalDevice, RemoteBroadcastRefusal> {
        guard !machine.isEmpty, !osVersion.isEmpty else { return .failure(.phoneUnknown) }
        if let remembered,
           let phone = catalogue.first(where: { $0.id == remembered }),
           phone.productType == machine {
            return .success(phone)
        }
        let matching = catalogue.filter { $0.productType == machine && $0.osVersion == osVersion }
        guard let phone = matching.first else { return .failure(.phoneUnknown) }
        guard matching.count == 1 else { return .failure(.phoneAmbiguous) }
        return .success(phone)
    }
}
