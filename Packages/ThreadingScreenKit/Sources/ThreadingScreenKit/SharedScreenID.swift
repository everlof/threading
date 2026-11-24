import Foundation
import ThreadingRemoteKit

/// A screen a host can share with a viewer: a member of a chat's Simulator workspace or a cabled
/// physical iPhone, by the id its host gives it.
///
/// On the wire a Simulator keeps the id it has always had, so a phone built before physical
/// iPhones were shared still addresses one. An iPhone is `iphone:` and its hardware UDID, a form no
/// Simulator id can take. The kit names the forms and never parses one: its host makes these from
/// identities it has already checked, and checks what a viewer sends before the kit sees it.
public enum SharedScreenID: Hashable, Sendable, CustomStringConvertible {
    /// An iOS Simulator, by its CoreSimulator UDID.
    case simulator(String)
    /// An Android emulator or USB Android device in a Simulator workspace, by its host id, which
    /// carries its own `android-avd:` or `android-usb:` form. No viewer is offered one yet.
    case android(String)
    /// A physical iPhone, by its hardware UDID.
    case iPhone(String)

    public static let iPhonePrefix = "iphone:"

    /// The id on the wire: what a viewer's list carries and its socket addresses.
    public var rawValue: String {
        switch self {
        case .simulator(let id), .android(let id): return id
        case .iPhone(let id): return Self.iPhonePrefix + id
        }
    }

    /// How a viewer's list names the screen, or nil for one no viewer is offered yet.
    public var listedKind: RemoteSimulatorDeviceKind? {
        switch self {
        case .simulator: return .simulator
        case .android: return nil
        case .iPhone: return .iPhone
        }
    }

    public var description: String { rawValue }
}

/// Whose screens these are, as the host names them: in Threading, a chat. The kit only compares
/// one with another and hands it back.
public struct ScreenOwnerID: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue }
}
