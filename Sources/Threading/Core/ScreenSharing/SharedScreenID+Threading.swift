import Foundation
import ThreadingScreenKit

/// Threading's identities, as the share core holds them. The kit names a screen's wire forms and
/// never parses one; what a phone sends is checked against Threading's own ids here first.
extension SharedScreenID {
    /// A member of a chat's Simulator workspace. An Android member keeps its own form, which no
    /// phone is offered yet.
    init(simulator id: SimulatorDeviceID) {
        self = id.platform == .iOSSimulator ? .simulator(id.rawValue) : .android(id.rawValue)
    }

    /// A cabled physical iPhone. It is a sharing identity only: a physical iPhone never becomes a
    /// `SimulatorDeviceID`, which reaches workspace membership, `simctl` and the agent's tools.
    init(iPhone id: PhysicalDeviceID) {
        self = .iPhone(id.rawValue)
    }

    /// The screen a viewer's socket names, or nil when it is neither form.
    init?(validating rawValue: String) {
        if rawValue.hasPrefix(Self.iPhonePrefix) {
            guard let id = PhysicalDeviceID(String(rawValue.dropFirst(Self.iPhonePrefix.count))) else {
                return nil
            }
            self.init(iPhone: id)
        } else if let id = SimulatorDeviceID(rawValue) {
            self.init(simulator: id)
        } else {
            return nil
        }
    }

    /// The workspace member, when this screen is one. Phone control and the Mac's control consent
    /// are kept per member; a physical iPhone has neither.
    var simulatorDeviceID: SimulatorDeviceID? {
        switch self {
        case .simulator(let id), .android(let id): return SimulatorDeviceID(id)
        case .iPhone: return nil
        }
    }
}

extension ScreenOwnerID {
    /// A chat, the owner of the screens its panel shows.
    init(_ sessionID: SessionID) {
        self.init(sessionID.uuidString)
    }
}

extension SessionID {
    init?(_ owner: ScreenOwnerID) {
        self.init(uuidString: owner.rawValue)
    }
}
