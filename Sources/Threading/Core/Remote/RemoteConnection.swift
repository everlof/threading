import Foundation
import Network
import os
import ThreadingRemoteKit

/// The immutable identity established by the first valid authentication frame.
///
/// A connection's parser and socket remain queue-owned, but UI and notification consumers need
/// to inspect the authenticated peer from the main actor. Publishing one value atomically avoids
/// both cross-executor reads of queue-owned fields and partially-observed authentication state.
struct RemoteAuthenticatedPeer: Equatable, Sendable {
    let authorization: RemoteAuthorization
    let deviceID: String?
    let deviceName: String?
    /// The bounded terminal replay this peer asked for, or `nil` when it stated none and is
    /// therefore owed the whole ring.
    let terminalReplayBudget: Int?
    let authenticatedAt: Date
}

/// One remote client socket, from either side of the tunnel. It begins as HTTP/1.1 (reusing
/// `MCPConnection.parseRequest`) and, on a successful WebSocket upgrade, switches its own
/// receive loop into RFC 6455 frame parsing on the same `NWConnection`.
///
/// Everything here runs on the server's single serial queue, which is why there are no locks:
/// the PTY tap and the store live on main and hop *to* this queue to send, and this connection
/// hops to main to reach them.
/// `RemoteConnection` is safe to pass between executors as an identity and send endpoint. All of
/// its mutable socket and parser state is owned by `queue`; public send operations immediately
/// enqueue there. The one cross-executor value, `authenticatedPeer`, is published behind a lock.
final class RemoteConnection: @unchecked Sendable {

    // MARK: - Delegate

    protocol Delegate: AnyObject, Sendable {
        /// Route one HTTP request. `respond` may be called later (after a main-queue hop).
        func route(
            _ request: HTTPRequest,
            from connection: RemoteConnection,
            respond: @escaping @Sendable (RemoteRouteDecision) -> Void
        )
        /// A reassembled, non-control client message arrived on an upgraded socket.
        func handleMessage(_ message: RemoteWebSocket.Message, from connection: RemoteConnection)
        /// The socket closed for any reason.
        func didClose(_ connection: RemoteConnection)
    }

    // MARK: - Properties

    private let authenticatedPeerState = OSAllocatedUnfairLock<RemoteAuthenticatedPeer?>(
        initialState: nil
    )

    /// A single coherent snapshot for consumers outside the network queue.
    var authenticatedPeer: RemoteAuthenticatedPeer? {
        authenticatedPeerState.withLock { $0 }
    }

    /// Queue-side conveniences. These are lock-backed too, so an accidental future read from
    /// another executor remains safe; main-actor code should prefer `authenticatedPeer` so a
    /// multi-field decision observes one snapshot.
    var authorization: RemoteAuthorization? { authenticatedPeer?.authorization }
    var deviceID: String? { authenticatedPeer?.deviceID }
    var deviceName: String? { authenticatedPeer?.deviceName }
    var authenticatedAt: Date? { authenticatedPeer?.authenticatedAt }

    /// The session id parsed from a `/ws/session/<id>` upgrade path, before auth.
    private(set) var routedSessionID: String?
    /// The terminal id parsed from a `/ws/terminal/<id>` upgrade path, before auth.
    private(set) var routedTerminalID: String?
    /// The simulator parsed from a `/ws/simulator/<session>` upgrade, before auth.
    private(set) var routedSimulator: RemoteSimulatorSocketTarget?
    /// The session id parsed from a `/ws/broadcast/<session>` upgrade path, before auth.
    private(set) var routedBroadcastSessionID: String?
    /// The phone's broadcast this socket carries, from its authentication until it closes. Set and
    /// read by the server on `queue`; every message after `auth` goes to it there.
    var phoneBroadcast: PhoneBroadcastSession?

    private let connection: NWConnection
    private let queue: DispatchQueue
    private weak var delegate: Delegate?

    private enum Mode { case http, webSocket, browserTunnel }
    private var mode: Mode = .http
    private var browserUpstream: NWConnection?
    private var browserGrant: RemoteBrowserTunnelGrant?
    private var browserAdmissionID: UUID?
    private var browserPendingBytes = 0

    private var buffer = Data()
    private var isHandling = false
    private var isClosed = false
    /// A final HTTP response has ended our write stream. Keep reading (without routing or
    /// buffering) until the peer closes, so cancelling cannot cut off the response in flight.
    private var isDrainingHTTP = false

    private var reassembler = RemoteWebSocket.Reassembler(maximumBytes: RemoteAccessDefaults.maximumFrameBytes)

    /// Bytes handed to `NWConnection.send` but not yet reported processed. A slow tunnel
    /// consumer is dropped rather than allowed to back up the mirror.
    private var pendingSendBytes = 0

    private var idleTimer: DispatchSourceTimer?
    private var authTimer: DispatchSourceTimer?
    private var pingTimer: DispatchSourceTimer?
    private var missedPongs = 0

    /// How long one silent stretch of the HTTP phase may last; see `armIdleTimer()`.
    /// Injectable so a test can watch the bound land in a fraction of a second.
    private let httpIdleInterval: TimeInterval

    // MARK: - Initialization

    init(
        connection: NWConnection,
        queue: DispatchQueue,
        delegate: Delegate,
        httpIdleInterval: TimeInterval = RemoteAccessDefaults.httpIdleSeconds
    ) {
        self.connection = connection
        self.queue = queue
        self.delegate = delegate
        self.httpIdleInterval = httpIdleInterval
    }

    // MARK: - Lifecycle

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.close()
            default:
                break
            }
        }
        connection.start(queue: queue)
        armIdleTimer()
        receive()
    }

    func cancel() {
        close()
    }

    /// Atomically publishes authentication, cancels its deadline, and begins keepalive pings.
    /// Called on the connection queue after the first frame's token has been verified.
    @discardableResult
    func authenticate(
        authorization: RemoteAuthorization,
        deviceID: String?,
        deviceName: String?,
        terminalReplayBudget: Int?
    ) -> Bool {
        let installed = authenticatedPeerState.withLock { peer in
            guard peer == nil else { return false }
            peer = RemoteAuthenticatedPeer(
                authorization: authorization,
                deviceID: deviceID,
                deviceName: deviceName,
                terminalReplayBudget: terminalReplayBudget,
                authenticatedAt: Date()
            )
            return true
        }
        guard installed else { return false }
        authTimer?.cancel()
        authTimer = nil
        armPingTimer()
        return true
    }

    // MARK: - Sending (any caller; hops to the server queue)

    /// Serial encoding stays off the UI actor and shares the socket's bounded send queue.
    func sendClipboard(_ request: RemoteClipboardWrite) {
        queue.async { [weak self] in
            guard let self,
                  let data = try? JSONEncoder().encode(request) else { return }
            self.sendText(String(decoding: data, as: UTF8.self))
        }
    }

    func sendText(_ text: String) { enqueue(RemoteWebSocket.textFrame(text)) }

    /// Ordered with other socket writes; action publication never runs JSON encoding on UI.
    func sendSessionActions(_ publication: RemoteSessionActions) {
        queue.async { [weak self] in
            guard let self, let data = try? JSONEncoder().encode(publication) else { return }
            self.sendText(String(decoding: data, as: UTF8.self))
        }
    }
    func sendIOSInstall(_ request: RemoteIOSInstallRequest) {
        queue.async { [weak self] in
            guard let self, let data = try? JSONEncoder().encode(request) else { return }
            self.sendText(String(decoding: data, as: UTF8.self))
        }
    }

    func sendBinary(_ data: Data) { enqueue(RemoteWebSocket.binaryFrame(data)) }

    func sendClose(code: UInt16, reason: String = "") {
        queue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            if self.mode == .browserTunnel { self.close(); return }
            self.write(RemoteWebSocket.closeFrame(code: code, reason: reason), thenClose: true)
        }
    }

    private func enqueue(_ frame: Data) {
        queue.async { [weak self] in
            guard let self, !self.isClosed, self.mode == .webSocket else { return }
            self.write(frame, thenClose: false)
        }
    }

    // MARK: - Receiving

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            self?.received(data, isComplete: isComplete, error: error)
        }
    }

    private func received(_ data: Data?, isComplete: Bool, error: NWError?) {
        guard !isClosed else { return }
        if isDrainingHTTP {
            if isComplete || error != nil { close() }
            else { receive() }
            return
        }
        if mode == .browserTunnel {
            guard error == nil else { close(); return }
            sendBrowserBytes(data ?? Data(), isComplete: isComplete)
            return
        }
        if let data, !data.isEmpty {
            buffer.append(data)
            guard buffer.count <= RemoteAccessDefaults.maximumRequestBytes else {
                if mode == .http {
                    // A pipelined peer must not inject a second HTTP head between chunks of
                    // the response already in flight. Its bounded input buffer is exhausted.
                    guard !isHandling else { close(); return }
                    write(HTTPResponse.status(413, "Payload Too Large").serialized, thenClose: true)
                } else {
                    write(RemoteWebSocket.closeFrame(code: RemoteWebSocket.CloseCode.messageTooBig), thenClose: true)
                }
                return
            }
            switch mode {
            case .http: processHTTP()
            case .webSocket: processFrames()
            case .browserTunnel: break
            }
        }

        guard !isComplete, error == nil else {
            close()
            return
        }
        receive()
    }

    // MARK: - HTTP phase

    private func processHTTP() {
        guard !isHandling else { return }

        switch MCPConnection.parseRequest(
            from: buffer,
            maximumBodyBytes: RemoteAccessDefaults.maximumRequestBytes
        ) {
        case .incomplete:
            return
        case .malformed(let status, let reason):
            write(HTTPResponse.status(status, reason).serialized, thenClose: true)
        case .request(let request, let consumed):
            buffer = Data(buffer.dropFirst(consumed))
            isHandling = true
            // A complete head ends the stretch the timer was bounding; the answer gets its own.
            armIdleTimer()
            handle(request)
        }
    }

    private func handle(_ request: HTTPRequest) {
        delegate?.route(request, from: self) { [weak self] decision in
            guard let self else { return }
            self.queue.async {
                guard !self.isClosed else { return }
                switch decision {
                case .browserTunnel(let grant):
                    self.startBrowserTunnel(grant)
                case .respond(let response):
                    self.writeHTTPResponse(response)
                case .upgrade(let sessionID):
                    self.upgrade(toSession: sessionID, request: request)
                case .upgradeTerminal(let terminalID):
                    self.upgrade(toTerminal: terminalID, request: request)
                case .upgradeSimulator(let target):
                    self.routedSimulator = target
                    self.upgrade(request: request)
                case .upgradeBroadcast(let sessionID):
                    self.routedBroadcastSessionID = sessionID
                    self.upgrade(request: request)
                }
            }
        }
    }

    /// A finite catalogue is not a backlog from a slow terminal viewer. Pairing can carry more
    /// than 2 MiB even on a fast LAN; applying the WebSocket high-water mark dropped the accepted
    /// device's response and every retry. Serialize one bounded response, then send one chunk
    /// at a time, keeping pipelined requests queued until every byte of this response is sent.
    private func writeHTTPResponse(_ response: HTTPResponse) {
        let limit = RemoteAccessDefaults.maximumHTTPResponseBytes
        guard response.body.count <= limit else {
            refuseOversizedHTTPResponse()
            return
        }
        let bytes = response.serialized
        guard bytes.count <= limit else {
            refuseOversizedHTTPResponse()
            return
        }
        if response.closesConnection {
            isDrainingHTTP = true
            buffer.removeAll()
        }
        armIdleTimer()
        writeHTTPChunk(bytes, offset: 0, closesConnection: response.closesConnection)
    }

    private func refuseOversizedHTTPResponse() {
        ThreadingLogger.remote.warning("Remote HTTP response exceeded its size limit")
        var refusal = RemoteRouter.error(503, "Response Too Large", code: .responseTooLarge)
        refusal.closesConnection = true
        writeHTTPResponse(refusal)
    }

    private func writeHTTPChunk(_ bytes: Data, offset: Int, closesConnection: Bool) {
        guard !isClosed else { return }
        let end = min(offset + RemoteAccessDefaults.httpResponseChunkBytes, bytes.count)
        let isLastChunk = end == bytes.count
        connection.send(
            content: bytes.subdata(in: offset..<end),
            contentContext: isLastChunk && closesConnection ? .finalMessage : .defaultMessage,
            isComplete: true,
            completion: .contentProcessed { [weak self] error in
                guard let self, !self.isClosed else { return }
                guard error == nil else { self.close(); return }
                self.armIdleTimer()
                if !isLastChunk {
                    self.writeHTTPChunk(bytes, offset: end, closesConnection: closesConnection)
                } else if !closesConnection {
                    self.isHandling = false
                    self.processHTTP()
                }
                // A closing response leaves the read side alive until peer EOF or the idle
                // deadline: contentProcessed is not proof that TLS delivered the final bytes.
            }
        )
    }

    private func upgrade(toSession sessionID: String, request: HTTPRequest) {
        routedSessionID = sessionID
        upgrade(request: request)
    }

    private func upgrade(toTerminal terminalID: String, request: HTTPRequest) {
        routedTerminalID = terminalID
        upgrade(request: request)
    }

    private func upgrade(request: HTTPRequest) {
        guard let response = RemoteWebSocket.upgradeResponseData(for: request) else {
            write(HTTPResponse.status(400, "Bad Request").serialized, thenClose: true)
            return
        }
        mode = .webSocket
        isHandling = false
        idleTimer?.cancel()
        idleTimer = nil
        write(response, thenClose: false)
        armAuthTimer()
        // Any bytes already buffered past the request head are the first frames.
        processFrames()
    }

    // MARK: - WebSocket phase

    /// The CONNECT head is consumed here; neither preview nor owner credentials reach the site.
    /// Each direction waits for its previous write before reading another fixed-size chunk.
    private func startBrowserTunnel(_ grant: RemoteBrowserTunnelGrant) {
        guard let admission = grant.admit(onRevoke: { [weak self] in
            guard let self else { return }
            self.queue.async { self.close() }
        }), let port = NWEndpoint.Port(rawValue: grant.origin.port) else {
            write(HTTPResponse.status(503, "Preview busy").serialized, thenClose: true)
            return
        }
        browserGrant = grant
        browserAdmissionID = admission
        authenticatedPeerState.withLock {
            $0 = RemoteAuthenticatedPeer(
                authorization: grant.authorization, deviceID: grant.authorization.boundDeviceID,
                deviceName: nil, terminalReplayBudget: nil, authenticatedAt: Date()
            )
        }
        mode = .browserTunnel
        idleTimer?.cancel()
        idleTimer = nil
        let parameters = NWParameters.tcp
        // Localhost may be served on IPv4 or IPv6. Let Network choose, while prohibiting any
        // route off loopback even if the machine's hostname resolution has been customized.
        parameters.requiredInterfaceType = .loopback
        let upstream = NWConnection(host: .init(grant.origin.connectHost), port: port, using: parameters)
        browserUpstream = upstream
        upstream.stateUpdateHandler = { [weak self] state in
            guard let self, !self.isClosed else { return }
            switch state {
            case .ready:
                self.connection.send(
                    content: Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8),
                    completion: .contentProcessed { [weak self] error in
                        guard let self else { return }
                        if error != nil { self.close(); return }
                        self.receiveBrowserBytes()
                    }
                )
            case .failed, .cancelled:
                self.close()
            default: break
            }
        }
        upstream.start(queue: queue)
        queue.asyncAfter(deadline: .now() + RemoteBrowserTunnelDefaults.connectTimeout) { [weak self] in
            guard let self, self.browserUpstream?.state != .ready else { return }
            self.close()
        }
        if !buffer.isEmpty {
            let initial = buffer
            buffer.removeAll()
            sendBrowserBytes(initial, isComplete: false, resumesReading: false)
        }
    }

    private func sendBrowserBytes(_ data: Data, isComplete: Bool, resumesReading: Bool = true) {
        guard !isClosed, browserGrant?.isValid == true, let upstream = browserUpstream,
              browserPendingBytes + data.count <= RemoteBrowserTunnelDefaults.chunkBytes * 4 else {
            close(); return
        }
        browserPendingBytes += data.count
        upstream.send(
            content: data, contentContext: isComplete ? .finalMessage : .defaultMessage,
            isComplete: true, completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                self.browserPendingBytes -= data.count
                if error != nil { self.close(); return }
                if resumesReading && !isComplete { self.receive() }
            }
        )
    }

    private func receiveBrowserBytes() {
        guard !isClosed, browserGrant?.isValid == true else { close(); return }
        browserUpstream?.receive(
            minimumIncompleteLength: 1, maximumLength: RemoteBrowserTunnelDefaults.chunkBytes
        ) { [weak self] data, _, complete, error in
            guard let self, !self.isClosed else { return }
            guard error == nil, self.browserGrant?.isValid == true else { self.close(); return }
            self.connection.send(
                content: data, contentContext: complete ? .finalMessage : .defaultMessage,
                isComplete: true, completion: .contentProcessed { [weak self] error in
                    guard let self else { return }
                    if error != nil { self.close(); return }
                    if complete {
                        // Let the downstream drain the final bytes before retiring the socket.
                        self.isDrainingHTTP = true
                        self.queue.asyncAfter(deadline: .now() + RemoteBrowserTunnelDefaults.connectTimeout) {
                            self.close()
                        }
                    } else { self.receiveBrowserBytes() }
                }
            )
        }
    }

    private func processFrames() {
        let start = buffer.startIndex
        var cursor = start
        defer {
            // One compaction per receive, regardless of how many complete frames it contained.
            // Re-basing the whole remainder after every minimal frame makes this loop quadratic.
            if cursor > start {
                buffer.removeSubrange(start..<cursor)
            }
        }
        while !isClosed {
            switch RemoteWebSocket.decodeFrame(
                from: buffer[cursor...],
                maximumPayload: RemoteAccessDefaults.maximumFrameBytes
            ) {
            case .incomplete:
                return
            case .protocolError(let code, let reason):
                write(RemoteWebSocket.closeFrame(code: code, reason: reason), thenClose: true)
                return
            case .frame(let frame, let consumed):
                cursor = buffer.index(cursor, offsetBy: consumed)
                switch reassembler.accept(frame) {
                case .buffered:
                    continue
                case .protocolError(let code, let reason):
                    write(RemoteWebSocket.closeFrame(code: code, reason: reason), thenClose: true)
                    return
                case .message(let message):
                    dispatch(message)
                }
            }
        }
    }

    private func dispatch(_ message: RemoteWebSocket.Message) {
        switch message {
        case .ping(let payload):
            write(RemoteWebSocket.pongFrame(payload), thenClose: false)
        case .pong:
            missedPongs = 0
        case .close(let payload):
            write(RemoteWebSocket.closeFrame(payload: payload), thenClose: true)
        case .text, .binary:
            delegate?.handleMessage(message, from: self)
        }
    }

    // MARK: - Writing

    /// Whether one more write fits without taking the outstanding send backlog past its cap.
    ///
    /// Subtraction after validating `pendingBytes` avoids an integer overflow when the next
    /// frame is unexpectedly large. Equality is admitted: the high-water mark is the largest
    /// valid backlog, not the first invalid one.
    static func canEnqueueOutbound(
        pendingBytes: Int,
        nextBytes: Int,
        limit: Int = RemoteAccessDefaults.outboundHighWaterBytes
    ) -> Bool {
        guard pendingBytes >= 0, nextBytes >= 0, pendingBytes <= limit else { return false }
        return nextBytes <= limit - pendingBytes
    }

    private func write(
        _ data: Data,
        thenClose shouldClose: Bool,
        limit: Int = RemoteAccessDefaults.outboundHighWaterBytes
    ) {
        guard !isClosed, !isDrainingHTTP else { return }

        // Drop a consumer whose unsent backlog has grown past the high-water mark: a live
        // terminal must never back-pressure the mirror that feeds every other viewer.
        guard Self.canEnqueueOutbound(
            pendingBytes: pendingSendBytes,
            nextBytes: data.count,
            limit: limit
        ) else {
            ThreadingLogger.remote.warning(
                "Dropping a slow remote connection over the send high-water mark"
            )
            forceClose()
            return
        }

        let drainsHTTP = shouldClose && mode == .http
        if drainsHTTP {
            isDrainingHTTP = true
            buffer.removeAll()
        }
        pendingSendBytes += data.count
        // `contentProcessed` releases a send buffer; it is not proof that the peer has read
        // the response. Mark the final HTTP write explicitly, then let receive-side EOF or the
        // existing HTTP deadline retire the socket (RFC 9112 §9.6). Cancelling here truncated
        // image previews on the LAN TLS path even though loopback transfers passed.
        connection.send(
            content: data,
            contentContext: drainsHTTP ? .finalMessage : .defaultMessage,
            isComplete: true,
            completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                self.pendingSendBytes = max(0, self.pendingSendBytes - data.count)
                if error != nil || (shouldClose && !drainsHTTP) { self.close() }
            }
        )
    }

    // MARK: - Timers

    /// (Re)starts the bound on the current silent stretch of the HTTP phase.
    ///
    /// Armed at accept and again at each transition, a complete request head and a response
    /// leaving, so it measures how long the connection has gone without progress, never how old
    /// it is. Armed once at accept, it was a 60-second lifetime: a phone's pooled keep-alive
    /// connection was cut off when its sixtieth second fell inside a browser preview capture,
    /// and the phone reported the network connection lost over a page that was fine. A socket
    /// that opens and says nothing, a request nobody answers, and a keep-alive connection nobody
    /// uses again are still closed after one interval each. Partial request bytes do not re-arm
    /// it: a drip-fed head is silence with extra steps.
    private func armIdleTimer() {
        idleTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + httpIdleInterval)
        timer.setEventHandler { [weak self] in
            guard let self, self.mode == .http else { return }
            self.forceClose()
        }
        timer.resume()
        idleTimer = timer
    }

    private func armAuthTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + RemoteAccessDefaults.authDeadlineSeconds)
        timer.setEventHandler { [weak self] in
            guard let self, self.authorization == nil else { return }
            self.write(RemoteWebSocket.closeFrame(code: 4001, reason: "Authentication timeout"), thenClose: true)
        }
        timer.resume()
        authTimer = timer
    }

    private func armPingTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now() + RemoteAccessDefaults.pingIntervalSeconds,
            repeating: RemoteAccessDefaults.pingIntervalSeconds
        )
        timer.setEventHandler { [weak self] in
            guard let self, !self.isClosed else { return }
            self.missedPongs += 1
            if self.missedPongs > RemoteAccessDefaults.missedPongLimit {
                self.write(RemoteWebSocket.closeFrame(code: RemoteWebSocket.CloseCode.goingAway), thenClose: true)
                return
            }
            self.write(RemoteWebSocket.pingFrame(), thenClose: false)
        }
        timer.resume()
        pingTimer = timer
    }

    // MARK: - Closing

    /// Cancels the socket immediately, without a graceful close frame.
    private func forceClose() {
        close()
    }

    private func close() {
        guard !isClosed else { return }
        isClosed = true
        if let browserAdmissionID { browserGrant?.release(browserAdmissionID) }
        browserUpstream?.cancel()
        browserUpstream = nil
        browserGrant = nil
        idleTimer?.cancel(); idleTimer = nil
        authTimer?.cancel(); authTimer = nil
        pingTimer?.cancel(); pingTimer = nil
        connection.cancel()
        delegate?.didClose(self)
    }
}
