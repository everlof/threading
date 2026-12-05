import Foundation
import ThreadingRemoteKit

/// Classifies a remote request into a static asset, a WebSocket upgrade, an API call, or a
/// 404 — the `ExtensionHostService.route` shape: a **known-route allowlist first**, so an
/// unrecognised path is refused before any auth or dispatch logic runs.
///
/// The router itself serves only the self-contained web client (no data, no auth). Auth and the
/// `/api/me` main-queue hop are the server's job, because they need the store and the session
/// list; the router just says what kind of request this is.
struct RemoteRouter {
    let bundle: Bundle
    private let assetCache: StaticAssetCache

    init(
        bundle: Bundle = .main,
        loadAssetData: @escaping (URL) -> Data? = { try? Data(contentsOf: $0) }
    ) {
        self.bundle = bundle
        assetCache = StaticAssetCache(bundle: bundle, loadData: loadAssetData)
    }

    // MARK: - Static assets

    /// The one page and its assets, keyed by request path. An allowlist rather than a directory
    /// walk: only these files are ever served, so a path-traversal attempt matches nothing.
    private struct Asset {
        let file: String
        let contentType: String
        let isDocument: Bool
    }

    /// The asset schema is fixed at five, while request frequency is unbounded. Keep one
    /// response per allowlisted path for this server's lifetime so a reload performs dictionary
    /// lookups rather than synchronous bundle reads. The lock also keeps the router safe outside
    /// `RemoteAccessServer`'s serial queue without turning this into a process-global bundle cache.
    private final class StaticAssetCache {
        private let bundle: Bundle
        private let loadData: (URL) -> Data?
        private let lock = NSLock()
        private var responses: [String: HTTPResponse] = [:]

        init(bundle: Bundle, loadData: @escaping (URL) -> Data?) {
            self.bundle = bundle
            self.loadData = loadData
        }

        func response(forPath path: String, asset: Asset) -> HTTPResponse {
            lock.withLock {
                if let response = responses[path] { return response }

                let response: HTTPResponse
                if let url = bundle.url(
                    forResource: asset.file,
                    withExtension: nil,
                    subdirectory: RemoteRouter.clientDirectory
                ), let data = loadData(url) {
                    response = RemoteRouter.harden(
                        HTTPResponse(
                            status: 200,
                            reason: "OK",
                            contentType: asset.contentType,
                            body: data
                        ),
                        isDocument: asset.isDocument
                    )
                } else {
                    ThreadingLogger.remote.fault(
                        "Remote client asset missing from the bundle: \(asset.file, privacy: .public)"
                    )
                    response = RemoteRouter.harden(
                        HTTPResponse.status(404, "Not Found"),
                        isDocument: false
                    )
                }
                responses[path] = response
                return response
            }
        }
    }

    private static let assets: [String: Asset] = [
        "/": Asset(file: "index.html", contentType: "text/html; charset=utf-8", isDocument: true),
        "/app.js": Asset(file: "app.js", contentType: "text/javascript; charset=utf-8", isDocument: false),
        "/app.css": Asset(file: "app.css", contentType: "text/css; charset=utf-8", isDocument: false),
        "/xterm.js": Asset(file: "xterm.js", contentType: "text/javascript; charset=utf-8", isDocument: false),
        "/xterm.css": Asset(file: "xterm.css", contentType: "text/css; charset=utf-8", isDocument: false),
    ]

    static let clientDirectory = "RemoteClient"

    /// A hardened static response for a known asset path, or nil if the path is not an asset.
    func staticResponse(forPath path: String) -> HTTPResponse? {
        guard let asset = Self.assets[path] else { return nil }
        return assetCache.response(forPath: path, asset: asset)
    }

    // MARK: - Path classification

    /// Strips the query and fragment, leaving just the path for allowlist matching.
    static func normalizedPath(_ raw: String) -> String {
        var path = raw
        if let hash = path.firstIndex(of: "#") { path = String(path[path.startIndex ..< hash]) }
        if let query = path.firstIndex(of: "?") { path = String(path[path.startIndex ..< query]) }
        return path.isEmpty ? "/" : path
    }

    /// The session id for a `/ws/session/<id>` upgrade path, else nil.
    ///
    /// An id is one path segment. A slash is refused rather than read back as part of the id,
    /// the same way every other id matcher here refuses one: the alternative is that
    /// `/ws/session/a/b` upgrades a connection routed to the id `"a/b"`, which is a route
    /// nothing builds and nothing serves.
    static func webSocketSessionID(forPath path: String) -> String? {
        let prefix = RemoteSocketRoute.session.prefix
        guard path.hasPrefix(prefix) else { return nil }
        let id = String(path.dropFirst(prefix.count))
        return id.isEmpty || id.contains("/") ? nil : id
    }

    /// The terminal id for a `/ws/terminal/<id>` upgrade path, else nil.
    static func webSocketTerminalID(forPath path: String) -> String? {
        let prefix = RemoteSocketRoute.terminal.prefix
        guard path.hasPrefix(prefix) else { return nil }
        let id = String(path.dropFirst(prefix.count))
        return id.isEmpty || id.contains("/") ? nil : id
    }

    /// The session id for a `/ws/broadcast/<id>` upgrade path, else nil.
    static func webSocketBroadcastSessionID(forPath path: String) -> String? {
        let prefix = RemoteSocketRoute.broadcast.prefix
        guard path.hasPrefix(prefix) else { return nil }
        let id = String(path.dropFirst(prefix.count))
        return id.isEmpty || id.contains("/") ? nil : id
    }

    /// The session, device and asked-for size of a `/ws/simulator/<session>?device=<id>&px=<n>`
    /// upgrade, else nil. `rawPath` is the request target with its query.
    static func webSocketSimulatorTarget(forPath path: String, rawPath: String) -> RemoteSimulatorSocketTarget? {
        let prefix = RemoteSocketRoute.simulator.prefix
        guard path.hasPrefix(prefix) else { return nil }
        let sessionID = String(path.dropFirst(prefix.count))
        guard !sessionID.isEmpty, !sessionID.contains("/"),
              let deviceID = queryValue(named: RemoteSimulatorShare.deviceQueryName, in: rawPath),
              !deviceID.isEmpty else { return nil }
        let pixels = queryValue(named: RemoteSimulatorShare.pixelLongSideQueryName, in: rawPath).flatMap { Int($0) }
        return RemoteSimulatorSocketTarget(
            sessionID: sessionID,
            deviceID: deviceID,
            pixelLongSide: RemoteSimulatorShare.clampedPixelLongSide(pixels),
            codecs: RemoteSimulatorCodec.list(
                fromQuery: queryValue(named: RemoteSimulatorShare.codecsQueryName, in: rawPath)
            )
        )
    }

    // Spelled once, in `ThreadingRemoteKit`: the client appends the same `RemoteRoute` raw
    // values onto its base URL, so a rename cannot move one end without the other.
    static let apiSessionsPath = RemoteRoute.me.absolutePath
    static let searchPath = RemoteRoute.search.absolutePath
    static let searchResolvePath = RemoteRoute.search.prefix + "resolve"
    static let usageCapacityPath = RemoteRoute.usageCapacity.absolutePath
    static let usagePath = RemoteRoute.usage.absolutePath
    static let usageLimitPath = RemoteRoute.usageLimit.absolutePath
    static let usageResetPath = RemoteRoute.usageReset.absolutePath
    static let createSessionPath = RemoteRoute.session.absolutePath
    static let notificationRegistrationPath = RemoteRoute.notifications.absolutePath
    static let diagnosticUploadPath = RemoteRoute.diagnostics.absolutePath
    static let mobileDiagnosticsCaptureUploadPath = RemoteRoute.localDiagnosticsCapture.absolutePath
    static let invitationAcceptancePath = RemoteRoute.invitationAcceptance.absolutePath
    static let hostedDeviceCredentialPath = RemoteRoute.hostedDeviceCredential.absolutePath
    static let hostedLinkCodePath = RemoteRoute.hostedLinkCode.absolutePath
    static let projectVisibilityPath = RemoteRoute.projectVisibility.absolutePath
    static let projectDefaultAccountsPath = RemoteRoute.projectDefaultAccounts.absolutePath
    static let mirrorEndPath = RemoteRoute.mirrorEnd.absolutePath
    static let appThemePath = RemoteRoute.theme.absolutePath
    private static let appSettingPrefix = RemoteRoute.settings.prefix
    static let themeEventsPath = RemoteSocketRoute.events.absolutePath
    /// Stored in `RemoteConnection.routedSessionID` to avoid a second upgrade-state field.
    static let themeEventsRouteID = "__theme_events__"

    /// The session id in `/api/session/<id>/resume`, else nil.
    static func resumeSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .resume)
    }

    /// The terminal id in `/api/terminal/<id>/resume`, else nil.
    static func resumeTerminalID(forPath path: String) -> String? {
        terminalID(forPath: path, action: .resume)
    }

    static func shareTerminalID(forPath path: String) -> String? {
        terminalID(forPath: path, action: .share)
    }

    static func unshareTerminalID(forPath path: String) -> String? {
        terminalID(forPath: path, action: .unshare)
    }

    /// The session id in `/api/session/<id>/theme`, else nil.
    static func themeSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .theme)
    }

    /// The stable setting identity in `/api/settings/<identity>`, else nil. The identity is
    /// still authorized by its descriptor; this only keeps the route allowlist structural.
    static func appSettingIdentity(forPath path: String) -> String? {
        guard path.hasPrefix(appSettingPrefix) else { return nil }
        let identity = path.dropFirst(appSettingPrefix.count)
        return identity.isEmpty || identity.contains("/") ? nil : String(identity)
    }

    static func renameSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .rename)
    }

    static func pinnedSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .pinned)
    }

    static func archivedSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .archived)
    }

    static func snoozedSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .snoozed)
    }

    static func surfaceSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .surface)
    }

    static func accountSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .account)
    }

    static func continuationSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .continuation)
    }

    static func limitRecoverySessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .limitRecovery)
    }

    static func shareSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .share)
    }

    static func unshareSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .unshare)
    }

    struct GitReviewRoute: Equatable {
        let sessionID: String
        let mode: RemoteGitReviewMode
    }

    static func gitReviewRoute(forPath path: String) -> GitReviewRoute? {
        let prefix = RemoteRoute.session.prefix
        let marker = "/\(RemoteSessionRouteAction.gitReview.rawValue)/"
        guard path.hasPrefix(prefix),
              let markerRange = path.range(of: marker, options: .backwards)
        else {
            return nil
        }
        let id = String(path[path.index(path.startIndex, offsetBy: prefix.count) ..< markerRange.lowerBound])
        let rawMode = String(path[markerRange.upperBound...])
        guard !id.isEmpty, !id.contains("/"),
              !rawMode.isEmpty, !rawMode.contains("/"),
              let mode = RemoteGitReviewMode(rawValue: rawMode)
        else {
            return nil
        }
        return GitReviewRoute(sessionID: id, mode: mode)
    }

    static func repositoryFilesSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .repositoryFiles)
    }

    static func repositoryFileSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .repositoryFile)
    }

    static func attachmentsSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .attachments)
    }

    static func attachmentSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .attachment)
    }

    static func attachmentUploadSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .attachmentUpload)
    }

    static func attachmentThumbnailSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .attachmentThumbnail)
    }

    static func workspaceSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .workspace)
    }

    static func browserPermissionSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .browserPermission)
    }

    static func browserPreviewSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .browserPreview)
    }

    static func browserLinkSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .browserLink)
    }

    static func browserTunnelSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .browserTunnel)
    }

    static func extensionPanelSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .extensionPanel)
    }

    static func extensionPanelResourceSessionID(forPath path: String) -> String? {
        sessionID(forPath: path, action: .extensionPanelResource)
    }

    static func queryValue(named name: String, in rawPath: String) -> String? {
        guard var components = URLComponents(string: rawPath) else { return nil }
        // A request target is commonly relative, while URLComponents is most predictable
        // against an absolute URL. Retry with a throwaway origin if needed.
        if components.queryItems == nil {
            components = URLComponents(string: "http://localhost" + rawPath) ?? components
        }
        return components.queryItems?.first(where: { $0.name == name })?.value
    }

    private static func sessionID(
        forPath path: String,
        action: RemoteSessionRouteAction
    ) -> String? {
        let prefix = RemoteRoute.session.prefix
        let suffix = "/\(action.rawValue)"
        guard path.hasPrefix(prefix), path.hasSuffix(suffix) else { return nil }
        let id = path.dropFirst(prefix.count).dropLast(suffix.count)
        return id.isEmpty || id.contains("/") ? nil : String(id)
    }

    private static func terminalID(
        forPath path: String,
        action: RemoteTerminalRouteAction
    ) -> String? {
        let prefix = RemoteRoute.terminal.prefix
        let suffix = "/\(action.rawValue)"
        guard path.hasPrefix(prefix), path.hasSuffix(suffix) else { return nil }
        let id = path.dropFirst(prefix.count).dropLast(suffix.count)
        return id.isEmpty || id.contains("/") ? nil : String(id)
    }

    // MARK: - Hardening

    /// The bearer token from an `Authorization: Bearer …` header, or nil.
    static func bearerToken(from request: HTTPRequest) -> String? {
        guard let header = request.header("authorization"),
              let separator = header.firstIndex(of: " "),
              String(header[..<separator]).caseInsensitiveCompare("Bearer") == .orderedSame
        else {
            return nil
        }
        let token = String(header[header.index(after: separator)...])
            .trimmingCharacters(in: .whitespaces)
        return token.isEmpty ? nil : token
    }

    static let deviceHeader = RemoteHeader.device.rawValue
    static let clientHeader = RemoteHeader.client.rawValue
    static let requestIDHeader = RemoteHeader.requestID.rawValue

    /// Headers a client uses to declare the protocol version pair it speaks, so the server can
    /// answer a mismatch with a clear "please update" rather than a broken response.
    static let protocolHeader = RemoteHeader.protocolVersion.rawValue
    static let protocolMinimumHeader = RemoteHeader.protocolMinimum.rawValue

    /// Applies the headers that matter for a server behind a public tunnel: no sniffing, no
    /// framing, no referrer leakage, and — for the page itself — a restrictive CSP that keeps
    /// scripts to same-origin files (no inline script) while allowing the styles xterm.js sets.
    static func harden(_ response: HTTPResponse, isDocument: Bool) -> HTTPResponse {
        var headers = response.extraHeaders
        headers["X-Content-Type-Options"] = "nosniff"
        headers["X-Frame-Options"] = "DENY"
        headers["Referrer-Policy"] = "no-referrer"
        // Session titles and project names are private, and the client has unversioned asset
        // URLs. Never leave either in a shared browser cache; a reload must also fetch the
        // client that matches the server's protocol.
        headers["Cache-Control"] = "no-store"
        if isDocument {
            headers["Content-Security-Policy"] = [
                "default-src 'self'",
                "script-src 'self'",
                "style-src 'self' 'unsafe-inline'",
                "connect-src 'self'",
                "img-src 'self' data:",
                "base-uri 'none'",
                "frame-ancestors 'none'",
            ].joined(separator: "; ")
        }
        var hardened = response
        hardened.extraHeaders = headers
        return hardened
    }

    static func json<Value: Encodable>(
        _ value: Value,
        status: Int = 200,
        reason: String = "OK",
        maximumBytes: Int? = nil
    ) -> HTTPResponse {
        let body: Data
        do {
            body = try JSONEncoder().encode(value)
        } catch {
            ThreadingLogger.remote.error(
                "Remote JSON response encoding failed: \(error.localizedDescription, privacy: .private(mask: .hash))"
            )
            return harden(
                HTTPResponse(
                    status: 500,
                    reason: "Internal Server Error",
                    contentType: "application/json",
                    body: Data(#"{"error":"Response encoding failed."}"#.utf8)
                ),
                isDocument: false
            )
        }
        if let maximumBytes, body.count > maximumBytes {
            ThreadingLogger.remote.error(
                "Remote JSON response exceeded its encoded ceiling bytes=\(body.count, privacy: .public) maximum=\(maximumBytes, privacy: .public)"
            )
            return error(503, "Response Too Large", code: .responseTooLarge)
        }
        return harden(
            HTTPResponse(status: status, reason: reason, contentType: "application/json", body: body),
            isDocument: false
        )
    }

    /// A JSON body that was encoded elsewhere — on a worker, or earlier for another device —
    /// served under its catalogue validator, compressed when the client said it could inflate.
    ///
    /// `Cache-Control: no-store` still applies through `harden`: the validator lets a client
    /// ask "is it still this one?" and be told `304`; it does not license anything to keep the
    /// body. `Vary` is set so that a proxy which ignored that would at least not hand a gzip
    /// body to a client that never asked for one.
    static func encodedJSON(
        _ encoded: RemoteMeEncodedResponse,
        acceptsGzip: Bool
    ) -> HTTPResponse {
        var response = HTTPResponse(
            status: 200,
            reason: "OK",
            contentType: "application/json",
            body: acceptsGzip ? (encoded.gzip ?? encoded.json) : encoded.json
        )
        response.extraHeaders[Header.entityTag] = encoded.revision.entityTag
        response.extraHeaders[Header.vary] = Header.acceptEncoding
        if acceptsGzip, encoded.gzip != nil {
            response.extraHeaders[Header.contentEncoding] = Header.gzip
        }
        return harden(response, isDocument: false)
    }

    /// The answer to a conditional request whose validator still names the current catalogue.
    static func notModified(_ revision: RemoteCatalogueRevisionDTO) -> HTTPResponse {
        var response = HTTPResponse(
            status: 304,
            reason: "Not Modified",
            contentType: nil,
            body: Data()
        )
        response.extraHeaders[Header.entityTag] = revision.entityTag
        response.extraHeaders[Header.vary] = Header.acceptEncoding
        return harden(response, isDocument: false)
    }

    /// Whether the client can inflate a gzip body. `URLSession` and every browser say so by
    /// default; a bare `curl` does not, and receives the plain bytes.
    static func acceptsGzip(_ request: HTTPRequest) -> Bool {
        guard let header = request.header(Header.acceptEncoding) else { return false }
        return header
            .split(separator: ",")
            .map { $0.split(separator: ";", maxSplits: 1)[0].trimmingCharacters(in: .whitespaces) }
            .contains { $0.lowercased() == Header.gzip }
    }

    /// The catalogue revision a client says it already holds, if it sent one.
    static func requestedCatalogueRevision(_ request: HTTPRequest) -> String? {
        request.header(Header.ifNoneMatch)
    }

    private enum Header {
        static let entityTag = "ETag"
        static let ifNoneMatch = "If-None-Match"
        static let acceptEncoding = "Accept-Encoding"
        static let contentEncoding = "Content-Encoding"
        static let vary = "Vary"
        static let gzip = "gzip"
    }

    /// One file-backed body. A whole attachment retires its connection afterwards; a small
    /// derived body such as a thumbnail keeps it, so a ledger of thirty asks over a few pooled
    /// connections rather than opening, closing and reopening one per picture.
    static func data(
        _ body: Data,
        contentType: String,
        closesConnection: Bool = true
    ) -> HTTPResponse {
        var response = HTTPResponse(
            status: 200,
            reason: "OK",
            contentType: contentType,
            body: body
        )
        // A visual file can be much larger than the live WebSocket backlog ceiling. Send it as
        // one bounded HTTP response and retire this connection after the body is processed.
        response.closesConnection = closesConnection
        return harden(response, isDocument: false)
    }

    /// One bounded piece of a file-backed movie. The resource loader authenticates every request;
    /// keeping the connection reusable avoids paying another TCP/TLS handshake for each piece.
    static func byteRange(
        _ body: Data,
        contentType: String,
        range: Range<Int64>,
        totalBytes: Int64
    ) -> HTTPResponse {
        let response = HTTPResponse(
            status: 206,
            reason: "Partial Content",
            contentType: contentType,
            body: body,
            extraHeaders: [
                "Accept-Ranges": "bytes",
                "Content-Range": "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(totalBytes)",
            ]
        )
        return harden(response, isDocument: false)
    }

    static func rangeNotSatisfiable(totalBytes: Int64) -> HTTPResponse {
        var response = error(416, "Range Not Satisfiable")
        response.extraHeaders["Accept-Ranges"] = "bytes"
        response.extraHeaders["Content-Range"] = "bytes */\(totalBytes)"
        return response
    }

    /// Every REST refusal has a bounded machine-readable body. HTTP reason phrases are not
    /// surfaced by URLSession, which used to reduce distinct host decisions to only "HTTP 422"
    /// on iPhone. Callers name business refusals; deliberately opaque failures use the generic
    /// status-derived code.
    static func error(
        _ status: Int,
        _ reason: String,
        code: RemoteRESTErrorCode? = nil,
        detail: String? = nil
    ) -> HTTPResponse {
        json(
            RemoteErrorDTO(code: code ?? genericErrorCode(for: status), detail: detail),
            status: status,
            reason: reason
        )
    }

    private static func genericErrorCode(for status: Int) -> RemoteRESTErrorCode {
        switch status {
        case 400: return .badRequest
        case 401: return .unauthorized
        case 403: return .forbidden
        case 404: return .notFound
        case 409: return .conflict
        case 422: return .unprocessableRequest
        case 429: return .rateLimited
        case 503: return .serviceUnavailable
        case 500 ... 599: return .serverFailure
        default: return .serverFailure
        }
    }
}
