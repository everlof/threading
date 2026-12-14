import CryptoKit
import Foundation

/// The independently published, signed compatibility feed is the authority for automatic
/// updates. An upstream `latest` tag alone never authorizes a client in Threading.
struct ManagedAgentReleaseResolver: Sendable {
    private let transport: AgentCLIUpdateChecker.Transport
    private let publicKey: Data?

    init(transport: @escaping AgentCLIUpdateChecker.Transport = { request in
        try await AgentCLIUpdateChecker.liveTransport(request)
    },
         publicKey: Data? = nil) {
        self.transport = transport
        self.publicKey = publicKey ?? (Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String)
            .flatMap { Data(base64Encoded: $0) }
    }

    static func usesIndependentCatalog(_ kind: AgentKind) -> Bool {
        switch kind {
        case .claude, .codex: return true
        case .grok, .openCode, .cursor, .antigravity: return false
        }
    }

    func latest(for kind: AgentKind) async throws -> ManagedAgentRelease {
        let bundled = ManagedAgentCatalog.release(for: kind)
        guard Self.usesIndependentCatalog(kind) else { return bundled }
        try Task.checkCancellation()
        var request = URLRequest(url: Self.catalogURL, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: Self.requestTimeout)
        request.setValue("Threading-AgentTools/1.0", forHTTPHeaderField: "User-Agent")
        let response = try await transport(request)
        try Task.checkCancellation()
        // Bootstrapping the feed is independent of shipping its reader. Until it is published,
        // the embedded tested catalog remains the only approved choice.
        if response.statusCode == 404 { return bundled }
        guard (200...299).contains(response.statusCode) else { throw Failure.httpStatus(response.statusCode) }
        let releases = try Self.verify(response.data, publicKey: publicKey)
        return releases.first { $0.kind == kind } ?? bundled
    }

    static func verify(_ data: Data, publicKey: Data?, now: Date = Date()) throws -> [ManagedAgentRelease] {
        guard data.count <= maximumMetadataBytes else { throw Failure.responseTooLarge }
        guard let publicKey, let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey),
              let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.payload.count <= maximumPayloadBytes, envelope.signature.count == 64,
              key.isValidSignature(envelope.signature, for: envelope.payload),
              let payload = try? JSONDecoder().decode(Payload.self, from: envelope.payload),
              payload.schemaVersion == 1,
              payload.publishedAt <= now.timeIntervalSince1970 + clockSkew,
              payload.expiresAt > now.timeIntervalSince1970,
              payload.expiresAt > payload.publishedAt,
              payload.expiresAt - payload.publishedAt <= maximumLifetime,
              payload.tracks.count <= maximumTracks,
              Set(payload.tracks.map(\.compatibilityVersion)).count == payload.tracks.count
        else { throw Failure.invalidSourceResponse }
        guard let track = payload.tracks.first(where: { $0.compatibilityVersion == compatibilityVersion }) else {
            return [] // An old app never borrows a newer adapter's approval.
        }
        guard track.releases.count <= AgentKind.allCases.count,
              Set(track.releases.map(\.provider)).count == track.releases.count else {
            throw Failure.invalidSourceResponse
        }
        return try track.releases.map { entry in
            guard let kind = AgentKind(rawValue: entry.provider), usesIndependentCatalog(kind),
                  isStableVersion(entry.version) else { throw Failure.invalidSourceResponse }
            let bundled = ManagedAgentCatalog.release(for: kind)
            let archive = try archiveURL(for: kind, version: entry.version)
            guard entry.archiveURL == archive,
                  entry.integrity.hasPrefix(integrityPrefix),
                  let digest = Data(base64Encoded: String(entry.integrity.dropFirst(integrityPrefix.count))),
                  digest.count == 64 else { throw Failure.invalidSourceResponse }
            // Publishing a lower supported ceiling withdraws an update; it does not automatically
            // downgrade an installed client. Recovery is an explicit user action.
            return ManagedAgentRelease(kind: kind, version: entry.version, executable: bundled.executable,
                                       archiveURL: archive, integrity: entry.integrity)
        }
    }

    static func archiveURL(for kind: AgentKind, version: String) throws -> URL {
        guard isStableVersion(version) else { throw Failure.invalidSourceResponse }
        let package: String
        let nativeVersion: String
        switch kind {
        case .claude: package = "@anthropic-ai/claude-code-darwin-arm64"; nativeVersion = version
        case .codex: package = "@openai/codex"; nativeVersion = version + "-darwin-arm64"
        case .grok, .openCode, .cursor, .antigravity: throw Failure.invalidSourceResponse
        }
        return URL(string: "https://registry.npmjs.org/\(package)/-/\(package.split(separator: "/").last!)-\(nativeVersion).tgz")!
    }

    private static func isStableVersion(_ version: String) -> Bool {
        guard version.utf8.count <= maximumVersionBytes else { return false }
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy {
            !$0.isEmpty && ($0.count == 1 || $0.first != "0")
                && $0.utf8.allSatisfy { $0 >= 48 && $0 <= 57 } && Int($0) != nil
        }
    }

    private struct Envelope: Decodable { let payload: Data; let signature: Data }
    private struct Payload: Decodable {
        let schemaVersion: Int
        let publishedAt: TimeInterval
        let expiresAt: TimeInterval
        let tracks: [Track]
    }
    private struct Track: Decodable {
        let compatibilityVersion: Int
        let releases: [Entry]
    }
    private struct Entry: Decodable {
        let provider: String
        let version: String
        let archiveURL: URL
        let integrity: String
    }

    /// Advance when the native/terminal integration requires a different supported client range.
    static let compatibilityVersion = 1
    static let catalogURL = URL(string:
        "https://github.com/everlof/threading/releases/download/agent-clients/managed-agents.json")!
    private typealias Failure = AgentCLIUpdateFailure.Reason
    private static let integrityPrefix = "sha512-"
    private static let maximumVersionBytes = 100
    static let maximumMetadataBytes = 64 * 1_024
    private static let maximumPayloadBytes = 48 * 1_024
    private static let maximumTracks = 32
    private static let clockSkew: TimeInterval = 5 * 60
    private static let maximumLifetime: TimeInterval = 90 * 24 * 60 * 60
    private static let requestTimeout: TimeInterval = 10
}
