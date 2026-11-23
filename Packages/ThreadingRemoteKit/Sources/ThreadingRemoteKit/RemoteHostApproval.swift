import Foundation

/// What on the Mac is asking a host-owned approval (`RemoteBrowserPermissionDTO`).
///
/// The request itself is already generic — a title, a message, up to three affirmative answers and
/// a way out — so the source is only a routing fact: the phone keeps browser grants in
/// Workspace → Browser and shows every other source over the chat alone. A string token, so a
/// newer Mac's source reaches an older phone as `unknown`, which is shown over the chat like any
/// other request rather than failing the whole Workspace read. Absent from a Mac that predates the
/// field, which only ever asked about the browser.
public enum RemoteHostApprovalSource: RemoteLosslessStringToken {
    case browser
    case simulator
    case deviceLogs
    case checkout
    case storage
    case proxy
    case systemGrant
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "browser": self = .browser
        case "simulator": self = .simulator
        case "deviceLogs": self = .deviceLogs
        case "checkout": self = .checkout
        case "storage": self = .storage
        case "proxy": self = .proxy
        case "systemGrant": self = .systemGrant
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .browser: "browser"
        case .simulator: "simulator"
        case .deviceLogs: "deviceLogs"
        case .checkout: "checkout"
        case .storage: "storage"
        case .proxy: "proxy"
        case .systemGrant: "systemGrant"
        case .unknown(let value): value
        }
    }
}

public extension RemoteBrowserPermissionDTO {
    /// Whether this request belongs in Workspace → Browser. A request with no source came from a
    /// Mac that could only ask about the browser.
    var isBrowserGrant: Bool { (source ?? .browser) == .browser }
}
