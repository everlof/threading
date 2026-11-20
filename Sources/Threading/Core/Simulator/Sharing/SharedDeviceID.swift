import Foundation

/// A device a chat can share with a viewer: a Simulator the Simulator pane shows, or a cabled
/// physical iPhone the iPhone pane shows.
///
/// On the wire a Simulator keeps the id it has always had, so a phone built before physical
/// iPhones were shared still addresses one. An iPhone is `iphone:` and its hardware UDID, a form
/// no Simulator or Android id can take.
enum SharedDeviceID: Hashable, Sendable, CustomStringConvertible {
    case simulator(SimulatorDeviceID)
    case iPhone(PhysicalDeviceID)

    static let iPhonePrefix = "iphone:"

    init?(_ rawValue: String) {
        if rawValue.hasPrefix(Self.iPhonePrefix) {
            guard let id = PhysicalDeviceID(String(rawValue.dropFirst(Self.iPhonePrefix.count))) else {
                return nil
            }
            self = .iPhone(id)
        } else if let id = SimulatorDeviceID(rawValue) {
            self = .simulator(id)
        } else {
            return nil
        }
    }

    var rawValue: String {
        switch self {
        case .simulator(let id): return id.rawValue
        case .iPhone(let id): return Self.iPhonePrefix + id.rawValue
        }
    }

    /// The Simulator, when this is one. Phone control and the Mac's control consent are kept per
    /// Simulator; a physical iPhone has neither here.
    var simulatorID: SimulatorDeviceID? {
        if case .simulator(let id) = self { return id }
        return nil
    }

    var description: String { rawValue }
}
