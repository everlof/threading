import Darwin
import Foundation
import ThreadingRemoteKit

// MARK: - Defaults

enum SecretApprovalLocalDefaults {
    /// Owner-only, like the MCP bridge: the directory is the boundary, the socket's own mode is
    /// defence in depth.
    static let directoryName = "approvals"
    static let directoryPermissions = 0o700
    static let socketFileName = "approvals.sock"
    static let socketPermissions: mode_t = 0o600
    static let maximumSocketPathBytes = 103
    static let backlog: Int32 = 8
    /// One line of JSON. An envelope, a title and a dozen lines fit many times over.
    static let maximumRequestBytes = 32 * 1024
    /// A client has this long to send its one line; the wait for the phone is not bounded here.
    static let receiveTimeoutSeconds = 5
    static let requesterDepth = 5
    static let queueLabel = "codes.threading.secret-approval.local"
    /// What `status` reports, so a client can tell this build from one that answers protocol 1.
    static let protocolVersion = 2
    /// How often a waiting request or a notice repeats its state line. Measured on macOS 26:
    /// `nc -U` shuts its write side down as soon as its input ends, so the server reads EOF at
    /// once from a client that is very much alive; a write that fails is the only sign one has
    /// gone, and this is how soon a withdrawn request leaves the phone.
    static let keepalive: Duration = .seconds(5)
}

// MARK: - Wire

/// What a local client (keyvault) sends: one JSON object on one line.
struct SecretApprovalLocalRequest: Decodable, Sendable {
    enum Operation: String, Decodable, Sendable { case status, wrap, unwrap, notice }
    let op: Operation
    let secret: Data?
    let client: String?
    let title: String?
    let lines: [String]?
    let envelope: RemoteSecretApproval.Envelope?
    /// Protocol 2: how long to wait for the person, in seconds.
    let lifetime: Int64?
    /// Protocol 2: the asking chat's `THREADING_SESSION_TOKEN`, which decides where the phone
    /// shows the request and which chat reads as waiting. Never whether it may be approved.
    let session: String?
    /// Protocol 2: send `state` lines while waiting, the first as soon as the phone is told.
    let progress: Bool?
}

/// One JSON object per line back; the connection closes after the last.
struct SecretApprovalLocalResponse: Encodable, Sendable {
    var ok: Bool
    var error: String?
    var enabled: Bool?
    var enrolled: Bool?
    var fingerprint: String?
    var envelope: RemoteSecretApproval.Envelope?
    var secret: Data?
    var protocolVersion: Int?
    /// `mac` while the owner is using this Mac, `away` otherwise.
    var presence: String?
    var maxLifetime: Int64?
    var maxNotice: Int64?
    /// `waiting` (an unwrap the phone was told about) or `shown` (a notice that is up).
    var state: String?
    var id: UUID?

    enum CodingKeys: String, CodingKey {
        case ok, error, enabled, enrolled, fingerprint, envelope, secret
        case protocolVersion = "protocol"
        case presence, maxLifetime, maxNotice, state, id
    }

    static func failure(_ error: Error) -> Self {
        let name: String
        switch error as? SecretApprovalBroker.Failure {
        case .disabled?: name = "disabled"
        case .notEnrolled?: name = "not-enrolled"
        case .busy?: name = "busy"
        case .expired?: name = "expired"
        case .denied?: name = "denied"
        case .wrongDevice?: name = "wrong-device"
        case .malformed?: name = "malformed"
        default: name = "refused"
        }
        return .init(ok: false, error: name)
    }
}

// MARK: - Server

/// A unix socket for local clients of `SecretApprovalBroker`, in a `0700` directory beside the
/// MCP bridge's.
///
/// Plain BSD sockets rather than `NWListener` for one reason: the kernel's `LOCAL_PEERPID` tells
/// the broker which process is asking, and that chain — not anything the client claims — is what
/// the phone shows under "requested by". Same-user processes can all connect; the person deciding
/// on the phone is the boundary, as the Touch ID prompt is for keyvault today, but with the
/// request and its requester in front of them.
final class SecretApprovalLocalServer: @unchecked Sendable {
    /// `errno` exactly as the call left it: no guessing which POSIX case it was meant to be.
    enum Failure: Error, Equatable { case pathTooLong, socket(errno: Int32) }

    /// What the server asks of the rest of the app, injectable so the socket is testable alone.
    struct Environment: Sendable {
        /// Whether the owner is using this Mac now (`RemoteNotificationService.ownerIsUsingMac`).
        var isOwnerUsingMac: @Sendable () async -> Bool
        /// The chat a session token belongs to, or nil for an unknown or absent one.
        var attribute: @Sendable (String?) async -> SecretApprovalBroker.Attribution?
        /// How often a waiting request or a notice repeats its state line.
        var keepalive: Duration = SecretApprovalLocalDefaults.keepalive

        static let app = Environment(
            isOwnerUsingMac: { await MainActor.run { RemoteNotificationService.shared.ownerIsUsingMac() } },
            attribute: { token in
                guard let token, !token.isEmpty, let sessionID = MCPSessionRegistry.session(forToken: token) else {
                    return nil
                }
                return await MainActor.run {
                    ProjectStore.shared.session(withID: sessionID).map {
                        SecretApprovalBroker.Attribution(sessionID: sessionID, chat: $0.presentedTitle)
                    }
                }
            }
        )
    }

    // MARK: Properties

    static var directory: URL {
        (StateManager.isHostedTest ? StateManager.hostedTestDirectory() : AppDataLocations.supportDirectory)
            .appendingPathComponent(SecretApprovalLocalDefaults.directoryName, isDirectory: true)
    }

    static var socketPath: String {
        directory.appendingPathComponent(SecretApprovalLocalDefaults.socketFileName).path
    }

    private let path: String
    private let broker: SecretApprovalBroker
    private let environment: Environment
    private let queue = DispatchQueue(label: SecretApprovalLocalDefaults.queueLabel)
    private let lock = NSLock()
    private var descriptor: Int32 = -1
    private var source: DispatchSourceRead?

    // MARK: Initialization

    init(path: String = SecretApprovalLocalServer.socketPath, broker: SecretApprovalBroker = .shared,
         environment: Environment = .app) {
        self.path = path
        self.broker = broker
        self.environment = environment
    }

    deinit { stop() }

    // MARK: Public Methods

    var isRunning: Bool { lock.withLock { descriptor >= 0 } }

    func start() throws {
        guard !isRunning else { return }
        guard path.utf8.count <= SecretApprovalLocalDefaults.maximumSocketPathBytes else {
            throw Failure.pathTooLong
        }
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: SecretApprovalLocalDefaults.directoryPermissions])
        try FileManager.default.setAttributes(
            [.posixPermissions: SecretApprovalLocalDefaults.directoryPermissions], ofItemAtPath: directory.path)

        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { throw Failure.socket(errno: errno) }
        // Closed on exec, like every long-lived descriptor here (see `EventLog`): terminals'
        // shells are forked with `forkpty`, which copies the whole descriptor table, and a shell
        // holding the listener could accept a client's `wrap`, which carries a secret in the clear.
        _ = fcntl(listener, F_SETFD, FD_CLOEXEC)
        unlink(path)     // a socket file left by a previous run of this app
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            path.utf8CString.withUnsafeBytes { buffer.copyMemory(from: $0) }
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, chmod(path, SecretApprovalLocalDefaults.socketPermissions) == 0,
              listen(listener, SecretApprovalLocalDefaults.backlog) == 0 else {
            let failure = Failure.socket(errno: errno)
            close(listener)
            throw failure
        }
        let readable = DispatchSource.makeReadSource(fileDescriptor: listener, queue: queue)
        readable.setEventHandler { [weak self] in self?.acceptOne(listener) }
        readable.setCancelHandler { close(listener) }
        lock.withLock {
            descriptor = listener
            source = readable
        }
        readable.resume()
    }

    func stop() {
        let readable: DispatchSourceRead? = lock.withLock {
            defer {
                source = nil
                descriptor = -1
            }
            return source
        }
        guard let readable else { return }
        readable.cancel()
        unlink(path)
    }

    // MARK: Private Methods

    private func acceptOne(_ listener: Int32) {
        let client = accept(listener, nil, nil)
        guard client >= 0 else { return }
        _ = fcntl(client, F_SETFD, FD_CLOEXEC)     // not inherited from the listener: per descriptor
        var timeout = timeval(tv_sec: SecretApprovalLocalDefaults.receiveTimeoutSeconds, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var noSignal: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        // At accept time, while the asker's ancestors are all still alive: a client that hands
        // its wait to a detached process waits for the first `state` line before it exits.
        let requester = Self.requester(of: client)
        let connection = Connection(client)
        // Reading and the wait for a person happen off the accept queue.
        DispatchQueue.global(qos: .userInitiated).async { [broker, environment] in
            guard let line = Self.readLine(client) else {
                connection.finish(.init(ok: false, error: "malformed"))
                return
            }
            Task {
                await Self.serve(line, requester: requester, broker: broker, environment: environment,
                                 connection: connection)
            }
        }
    }

    static func serve(_ line: Data, requester: String, broker: SecretApprovalBroker,
                      environment: Environment, connection: Connection) async {
        guard let request = try? JSONDecoder().decode(SecretApprovalLocalRequest.self, from: line) else {
            connection.finish(.init(ok: false, error: "malformed"))
            return
        }
        switch request.op {
        case .unwrap where request.progress == true:
            await waitWithProgress(request, requester: requester, broker: broker, environment: environment,
                                   connection: connection)
        case .notice:
            await holdNotice(request, requester: requester, broker: broker, environment: environment,
                             connection: connection)
        default:
            connection.finish(await respond(to: request, requester: requester, broker: broker,
                                            environment: environment))
        }
    }

    /// The one-line exchanges: everything protocol 1 knew, and `status`'s protocol-2 facts.
    static func respond(to line: Data, requester: String, broker: SecretApprovalBroker,
                        environment: Environment = .app) async -> SecretApprovalLocalResponse {
        guard let request = try? JSONDecoder().decode(SecretApprovalLocalRequest.self, from: line) else {
            return .init(ok: false, error: "malformed")
        }
        return await respond(to: request, requester: requester, broker: broker, environment: environment)
    }

    private static func respond(to request: SecretApprovalLocalRequest, requester: String,
                                broker: SecretApprovalBroker,
                                environment: Environment) async -> SecretApprovalLocalResponse {
        do {
            switch request.op {
            case .status:
                let status = await broker.status()
                return .init(ok: true, enabled: status.enabled, enrolled: status.enrollment != nil,
                             fingerprint: status.enrollment?.fingerprint,
                             protocolVersion: SecretApprovalLocalDefaults.protocolVersion,
                             presence: await environment.isOwnerUsingMac() ? "mac" : "away",
                             maxLifetime: RemoteSecretApproval.maximumLifetime,
                             maxNotice: RemoteSecretApproval.maximumNoticeLifetime)
            case .wrap:
                guard let secret = request.secret else { return .init(ok: false, error: "malformed") }
                return .init(ok: true, envelope: try await broker.wrap(secret))
            case .unwrap:
                guard let client = request.client, let title = request.title,
                      let envelope = request.envelope else { return .init(ok: false, error: "malformed") }
                let secret = try await broker.unwrap(
                    client: client, title: title, lines: request.lines ?? [], requester: requester,
                    envelope: envelope, lifetime: request.lifetime ?? RemoteSecretApproval.approvalLifetime,
                    attribution: await environment.attribute(request.session))
                return .init(ok: true, secret: secret)
            case .notice:
                return .init(ok: false, error: "malformed")     // always served by `holdNotice`
            }
        } catch {
            return .failure(error)
        }
    }

    /// An unwrap whose client wants to hear as soon as the phone has been told, and then every
    /// `keepalive` until the answer. A write that fails means the client is gone, and the request
    /// is withdrawn before anyone can approve it.
    private static func waitWithProgress(_ request: SecretApprovalLocalRequest, requester: String,
                                         broker: SecretApprovalBroker, environment: Environment,
                                         connection: Connection) async {
        guard let client = request.client, let title = request.title, let envelope = request.envelope else {
            connection.finish(.init(ok: false, error: "malformed"))
            return
        }
        let attribution = await environment.attribute(request.session)
        let work = Task {
            try await broker.unwrap(
                client: client, title: title, lines: request.lines ?? [], requester: requester,
                envelope: envelope, lifetime: request.lifetime ?? RemoteSecretApproval.approvalLifetime,
                attribution: attribution
            ) { id in
                _ = connection.send(.init(ok: true, state: "waiting", id: id))
            }
        }
        let keepalive = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: environment.keepalive)
                guard !Task.isCancelled else { return }
                if !connection.send(.init(ok: true, state: "waiting")) {
                    work.cancel()
                    return
                }
            }
        }
        let result = await work.result
        keepalive.cancel()
        switch result {
        case .success(let secret): connection.finish(.init(ok: true, secret: secret))
        case .failure(let error) where error is CancellationError: connection.close()
        case .failure(let error): connection.finish(.failure(error))
        }
    }

    /// Something only the Mac can answer, shown on the phone while the client keeps the
    /// connection: it closes it once its own prompt is answered.
    private static func holdNotice(_ request: SecretApprovalLocalRequest, requester: String,
                                   broker: SecretApprovalBroker, environment: Environment,
                                   connection: Connection) async {
        guard let client = request.client, let title = request.title else {
            connection.finish(.init(ok: false, error: "malformed"))
            return
        }
        let id: UUID
        do {
            id = try await broker.hold(
                client: client, title: title, lines: request.lines ?? [], requester: requester,
                lifetime: request.lifetime ?? RemoteSecretApproval.maximumNoticeLifetime,
                attribution: await environment.attribute(request.session))
        } catch {
            connection.finish(.failure(error))
            return
        }
        var line = SecretApprovalLocalResponse(ok: true, state: "shown", id: id)
        while connection.send(line) {
            line = .init(ok: true, state: "shown")
            try? await Task.sleep(for: environment.keepalive)
            guard await broker.isHeld(id) else {
                connection.finish(.init(ok: false, error: "expired"))
                return
            }
        }
        await broker.release(id)
        connection.close()
    }

    private static func readLine(_ client: Int32) -> Data? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while buffer.count <= SecretApprovalLocalDefaults.maximumRequestBytes {
            let count = read(client, &chunk, chunk.count)
            guard count > 0 else { return nil }
            if let newline = chunk[0..<count].firstIndex(of: UInt8(ascii: "\n")) {
                buffer.append(contentsOf: chunk[0..<newline])
                return buffer
            }
            buffer.append(contentsOf: chunk[0..<count])
        }
        return nil
    }

    /// `nc<keyvault<claude<zsh`: the connecting process and its ancestors, named by what they run
    /// (a script's name rather than `bash`), as the kernel reports them.
    static func requester(of client: Int32) -> String {
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(client, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0, pid > 0 else { return "?" }
        return requester(startingAt: pid)
    }

    static func requester(startingAt pid: pid_t) -> String {
        var names: [String] = []
        var current = pid
        while names.count < SecretApprovalLocalDefaults.requesterDepth, current > 1,
              let details = ProcessUtility.getProcessInfo(forPid: current) {
            names.append(displayName(pid: current, fallback: details.command))
            current = details.parentPid
        }
        let chain = names.isEmpty ? "?" : names.joined(separator: "<")
        return String(decoding: chain.utf8.prefix(RemoteSecretApproval.maximumRequesterBytes), as: UTF8.self)
    }

    private static let interpreters: Set<String> = ["bash", "sh", "zsh", "env", "python3", "perl"]

    private static func displayName(pid: pid_t, fallback: String) -> String {
        guard let arguments = ProcessUtility.commandLine(forPid: pid)?.arguments, let first = arguments.first else {
            return fallback
        }
        let program = (first as NSString).lastPathComponent
        if interpreters.contains(program.hasPrefix("-") ? String(program.dropFirst()) : program),
           let script = arguments.dropFirst().first(where: { !$0.hasPrefix("-") }) {
            return (script as NSString).lastPathComponent
        }
        return program.isEmpty ? fallback : program
    }
}

// MARK: - Connection

extension SecretApprovalLocalServer {
    /// One client's socket, written from whichever task has something to say. Lines never
    /// interleave, nothing is written after the close, and a failed write closes it.
    final class Connection: @unchecked Sendable {
        private let lock = NSLock()
        private var descriptor: Int32

        init(_ descriptor: Int32) {
            self.descriptor = descriptor
        }

        deinit { close() }

        /// Writes one line; false once the client has gone, after which the connection is closed.
        @discardableResult
        func send(_ response: SecretApprovalLocalResponse) -> Bool {
            guard var data = try? JSONEncoder().encode(response) else { return false }
            data.append(UInt8(ascii: "\n"))
            return lock.withLock {
                guard descriptor >= 0 else { return false }
                let written = data.withUnsafeBytes { bytes -> Bool in
                    var offset = 0
                    while offset < bytes.count {
                        let count = write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                        guard count > 0 else { return false }
                        offset += count
                    }
                    return true
                }
                if !written {
                    Darwin.close(descriptor)
                    descriptor = -1
                }
                return written
            }
        }

        func finish(_ response: SecretApprovalLocalResponse) {
            send(response)
            close()
        }

        func close() {
            lock.withLock {
                guard descriptor >= 0 else { return }
                Darwin.close(descriptor)
                descriptor = -1
            }
        }
    }
}
