import Foundation

/// A small, explicit offer from an agent. Receiving this frame never performs an action.
public enum RemoteSessionActionPolicy {
    public static let readyType = "sessionActionsReady"
    public static let updateType = "sessionActions"
    public static let dismissType = "sessionActionDismiss"
    public static let maximumActions = 3
    public static let maximumValueBytes = 4_096
    public static let maximumFrameBytes = 64 * 1_024
    public static let defaultLifetime: TimeInterval = 900
    public static let maximumLifetime: TimeInterval = 3_600

    public static func isVisibleText(_ text: String) -> Bool {
        !text.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0)
                || CharacterSet.newlines.contains($0)
                || [0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069].contains($0.value)
        }
    }

    public static func webURL(_ value: String) -> URL? {
        guard value.utf8.count <= maximumValueBytes, isVisibleText(value),
              !value.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.contains),
              let parts = URLComponents(string: value),
              ["https", "http"].contains(parts.scheme?.lowercased() ?? ""),
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil else { return nil }
        return parts.url
    }
}

public struct RemoteSessionAction: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case command, link, install }
    public let id: String
    public let kind: Kind
    public let label: String
    public let value: String

    public init(id: String, kind: Kind, label: String, value: String) {
        self.id = id
        self.kind = kind
        self.label = label
        self.value = value
    }

    public var validationError: String? {
        guard !id.isEmpty, id.utf8.count <= 48,
              id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                  || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else {
            return "id must be 1–48 ASCII letters, digits, hyphens or underscores."
        }
        guard !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              label.utf8.count <= 160, RemoteSessionActionPolicy.isVisibleText(label) else {
            return "label must be visible single-line text, at most 160 UTF-8 bytes."
        }
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.utf8.count <= RemoteSessionActionPolicy.maximumValueBytes else {
            return "value must contain 1–4096 UTF-8 bytes."
        }
        switch kind {
        case .command:
            guard RemoteSessionActionPolicy.isVisibleText(value) else {
                return "A command must be one visible line without Return, tabs, escape sequences or direction overrides."
            }
        case .link:
            guard RemoteSessionActionPolicy.webURL(value) != nil else {
                return "A link must be an absolute HTTP(S) URL without embedded credentials."
            }
        case .install:
            guard RemoteAppInstallURL(value) != nil else {
                return "An install must be an itms-services download-manifest URL with one HTTPS manifest."
            }
        }
        return nil
    }

    public var destinationURL: URL? {
        switch kind {
        case .command: nil
        case .link: RemoteSessionActionPolicy.webURL(value)
        case .install: RemoteAppInstallURL(value)?.url
        }
    }

    public var destinationHost: String? {
        kind == .install ? RemoteAppInstallURL(value)?.host : destinationURL?.host
    }
}

public struct RemoteSessionActions: Codable, Equatable, Sendable {
    public let type: String
    public let publicationID: String
    public let expiresAt: TimeInterval
    public let actions: [RemoteSessionAction]

    public init(publicationID: String, expiresAt: TimeInterval, actions: [RemoteSessionAction]) {
        type = RemoteSessionActionPolicy.updateType
        self.publicationID = publicationID
        self.expiresAt = expiresAt
        self.actions = actions
    }

    public func isValid(now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        type == RemoteSessionActionPolicy.updateType && UUID(uuidString: publicationID) != nil
            && expiresAt.isFinite && expiresAt > now
            && expiresAt <= now + RemoteSessionActionPolicy.maximumLifetime + 60
            && actions.count <= RemoteSessionActionPolicy.maximumActions
            && Set(actions.map(\.id)).count == actions.count
            && actions.allSatisfy { $0.validationError == nil }
    }
}

/// Shared by the native result card and explicit MCP offers. Never fetches a manifest.
public struct RemoteAppInstallURL: Equatable, Sendable {
    public let manifestURL: URL
    public let url: URL
    public let host: String

    public init?(_ destination: String) {
        let forbidden = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        guard destination.utf8.count <= RemoteSessionActionPolicy.maximumValueBytes,
              RemoteSessionActionPolicy.isVisibleText(destination),
              !destination.unicodeScalars.contains(where: forbidden.contains),
              let parts = URLComponents(string: destination), parts.scheme?.lowercased() == "itms-services",
              parts.host?.isEmpty != false, parts.path.isEmpty,
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              let items = parts.queryItems, items.count == 2,
              items.filter({ $0.name == "action" }).count == 1,
              items.first(where: { $0.name == "action" })?.value == "download-manifest",
              items.filter({ $0.name == "url" }).count == 1,
              let manifest = items.first(where: { $0.name == "url" })?.value,
              let manifestURL = RemoteSessionActionPolicy.webURL(manifest),
              manifestURL.scheme?.lowercased() == "https", manifestURL.fragment == nil,
              let host = manifestURL.host else { return nil }
        var command = URLComponents()
        command.scheme = "itms-services"
        command.host = ""
        command.queryItems = [.init(name: "action", value: "download-manifest"), .init(name: "url", value: manifestURL.absoluteString)]
        guard let url = command.url else { return nil }
        self.manifestURL = manifestURL
        self.url = url
        self.host = host
    }
}
