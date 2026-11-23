import Foundation
import ThreadingPeerTransport
import ThreadingRemoteKit

/// The manager owns a tunnel's lifetime independently of its network implementation.
protocol HostedRemoteTunnel: AnyObject, Sendable {
    var origin: URL { get }
    var isActive: Bool { get }
    func stop()
}

extension PeerHostedDeviceTunnel: HostedRemoteTunnel {}

/// The hosted way in as the app holds it: the loopback origin `URLSession` dials, and the tunnel
/// standing behind it.
///
/// `isActive` is the reason the tunnel travels with the link. The model's route readers are
/// synchronous and the manager is an actor, so the fact "this origin still leads somewhere" has
/// to be part of the value. A tunnel ends on its own when its transport closes or fails, and its
/// origin then refuses every dial: the 2026-09-06 report dialled one every second for as long as
/// its journal reached back, because the app held the origin and nothing held the tunnel.
struct HostedRemoteRoute: Sendable {
    let link: RemoteConnectionLink
    private let tunnel: any HostedRemoteTunnel
    private let trust: RemoteCertificatePinningDelegate.Registration

    fileprivate init(
        link: RemoteConnectionLink,
        tunnel: any HostedRemoteTunnel,
        trust: RemoteCertificatePinningDelegate.Registration
    ) {
        self.link = link
        self.tunnel = tunnel
        self.trust = trust
    }

    /// Whether the tunnel behind the origin is still standing. False once it has stopped, on
    /// request or by itself.
    var isActive: Bool { tunnel.isActive }
}

/// The model's copy of the hosted route the manager last handed out.
///
/// It answers one question, "is there a hosted link standing for this Mac right now", and that
/// is deliberately the only question it can be asked. Until 2026-09-06 the model held the raw
/// link, and three readers chose it by presence alone; a reader that can reach the stored route
/// can dial an ended tunnel again, so none can.
struct HostedRouteMirror {
    private var hostID: String?
    private var route: HostedRemoteRoute?

    mutating func adopt(_ route: HostedRemoteRoute, for hostID: String) {
        self.hostID = hostID
        self.route = route
    }

    mutating func clear(for hostID: String) {
        guard self.hostID == hostID else { return }
        clearAll()
    }

    mutating func clearAll() {
        hostID = nil
        route = nil
    }

    /// The loopback link, only while the tunnel behind it is standing.
    func standingLink(for hostID: String) -> RemoteConnectionLink? {
        guard self.hostID == hostID, let route, route.isActive else { return nil }
        return route.link
    }
}

enum HostedRemoteConnectionLimits {
    /// How long a pairing the app is not showing keeps its tunnel after the last walk asked for
    /// it. Three times the longest request a walk sends once it has the route
    /// (`RemoteClientDefaults.requestTimeoutSeconds`), so a request in flight is never cut, and
    /// short enough that a launch registering every pairing leaves nothing standing behind it.
    static let transientLifetime: Duration = .seconds(RemoteClientDefaults.requestTimeoutSeconds * 3)
    /// Tunnels kept at once for pairings the app is not showing, beside the selected one. A
    /// notification sync walks its pairings one at a time; the second slot is for a withdrawal
    /// that overlaps it. The oldest goes first, and it is never the selected pairing's.
    static let maximumTransientTunnels = 2
}

/// Keeps the selected pairing's iOS loopback proxy alive for as long as the app shows it, and
/// lends every other pairing a short-lived one of its own. The actor also coalesces concurrent
/// callers for one pairing, so a slow ICE negotiation cannot fan out into duplicate sockets,
/// candidate lists, or WebRTC peer connections.
///
/// Each pairing owns its own slot. Until 2026-11-23 there was one slot for all of them: a
/// workroom member's phone that also held a shared chat on the same Mac registered for
/// notifications at every launch, the chat's registration installed a tunnel of its own, and
/// installing it stopped the workroom's tunnel under the inbox — whose request then failed with
/// a TLS error, because the loopback proxy closed the socket mid-handshake. A route for one
/// pairing now never stops, replaces or cancels another pairing's tunnel or negotiation.
///
/// A tunnel that has ended is never handed out. It stops itself when its transport closes or
/// fails, and the next caller finds it inactive here, drops it, and negotiates again.
actor HostedRemoteConnectionManager {
    enum Failure: LocalizedError {
        case pairingRequired
        var errorDescription: String? {
            MobileL10n.string("Pair this Mac again by scanning its current code before using Threading Direct.")
        }
    }
    typealias Connector = @Sendable (
        PeerControlPlaneServiceEndpoint,
        PeerDeviceServiceCredential,
        @escaping @Sendable (PeerHostedDeviceConnectionPhase) -> Void
    ) async throws -> any HostedRemoteTunnel

    /// How long the asker needs the tunnel.
    enum Retention: Sendable {
        /// The pairing the app is showing. Its tunnel carries the dashboard, the event socket and
        /// every session, and it stands until the pairing is invalidated or ends by itself.
        case selected
        /// A pairing the app is not showing, such as a notification registration walking a Mac
        /// the person is not looking at. Its tunnel is stopped once no walk has asked for it for
        /// `HostedRemoteConnectionLimits.transientLifetime`.
        case transient
    }

    private struct RouteKey: Equatable, Sendable {
        let pairingID: String
        let serviceURL: URL
        let credential: PeerDeviceServiceCredential
        let pins: RemoteHostPinSet
    }

    private struct Active {
        let key: RouteKey
        let tunnel: any HostedRemoteTunnel
        let route: HostedRemoteRoute
        /// When a caller last asked for this tunnel; what a transient tunnel's lifetime runs from.
        var lastUse: ContinuousClock.Instant
    }

    private struct Pending {
        let id: UUID
        let key: RouteKey
        let task: Task<HostedRemoteRoute, Error>
    }

    /// Standing tunnels, by local pairing (`PairedRemoteHost.id`).
    private var active: [String: Active] = [:]
    /// Negotiations in flight, by local pairing.
    private var pending: [String: Pending] = [:]
    /// The pairing whose tunnel outlives its callers. Nil until a selected route is asked for.
    private var selectedPairingID: String?
    private var expiry: Task<Void, Never>?
    private let connect: Connector
    private let transientLifetime: Duration
    private let clock = ContinuousClock()

    init(
        transientLifetime: Duration = HostedRemoteConnectionLimits.transientLifetime,
        connect: @escaping Connector = { endpoint, credential, progress in
            try await HostedRemoteConnectionManager.connectTunnel(
                endpoint: endpoint, credential: credential, progress: progress
            )
        }
    ) {
        self.transientLifetime = transientLifetime
        self.connect = connect
    }

    deinit {
        expiry?.cancel()
    }

    /// The tunnel to `host`, negotiated now if none stands. `retention` says whether the app is
    /// showing that pairing; asking for a selected route moves the selection, and the pairing that
    /// had it keeps its tunnel only as long as a transient one would.
    func route(
        for host: PairedRemoteHost,
        retention: Retention = .selected,
        trace: String? = nil
    ) async throws -> HostedRemoteRoute? {
        guard let serviceURL = host.hostedServiceURL,
              let credential = host.hostedCredential,
              credential.hostID == host.hostID,
              credential.deviceID == host.hostedDeviceID,
              credential.expiresAt > Date().addingTimeInterval(60)
        else {
            return nil
        }
        guard host.hasPairedIdentity, let pins = host.pinSet else { throw Failure.pairingRequired }
        let endpoint = try PeerControlPlaneServiceEndpoint(serviceURL)
        let key = RouteKey(
            pairingID: host.id, serviceURL: endpoint.baseURL, credential: credential, pins: pins
        )
        if retention == .selected { select(host.id) }
        if var standing = active[host.id], standing.key == key {
            if standing.tunnel.isActive {
                standing.lastUse = clock.now
                active[host.id] = standing
                scheduleExpiry()
                return standing.route
            }
            // The tunnel ended by itself: its transport closed or failed and it stopped its
            // proxy. It is not a route any more, so it is dropped here and negotiated again
            // rather than handed out for one more dial that cannot connect.
            active[host.id] = nil
        }

        if let pending = pending[host.id], pending.key == key {
            return try await pending.task.value
        }

        // Only this pairing's own negotiation is superseded: its credential or pin changed.
        pending[host.id]?.task.cancel()
        let startedAt = MobileDiagnostics.monotonicNow()
        let peer = MobileDiagnostics.pseudonym(host.id, prefix: "peer")
        let pendingID = UUID()
        let task = Task {
            let tunnel = try await connect(endpoint, credential) { phase in
                guard let trace else { return }
                MobileDiagnostics.recordConnectivity(.hostRouteProgress, fields: [
                    .trace: trace,
                    .peer: peer,
                    .transport: RemoteHostEndpointKind.hosted.rawValue,
                    .phase: "hosted.\(phase.rawValue)",
                    .result: "stage",
                    .durationMS: MobileDiagnostics.elapsedMilliseconds(since: startedAt),
                    .timeoutMS: MobileDiagnostics.milliseconds(
                        PeerTransportBounds.negotiationTimeout
                    ),
                ])
            }
            // The shared task installs once. Its waiters borrow the resulting route; none of
            // them may dispose of the same tunnel as if it were a duplicate connection.
            return try install(tunnel: tunnel, key: key, host: host, pendingID: pendingID)
        }
        pending[host.id] = Pending(id: pendingID, key: key, task: task)
        do {
            return try await task.value
        } catch {
            if pending[host.id]?.id == pendingID { pending[host.id] = nil }
            throw error
        }
    }

    /// Ends one pairing's tunnel and negotiation, or every pairing's when `pairingID` is nil.
    ///
    /// The local pairing owns the tunnel. A guest's pairing ID includes its membership and
    /// differs from the Mac identity carried by the service credential, and another pairing's
    /// tunnel — even to the same Mac — is left standing.
    func invalidate(pairingID: String? = nil) {
        guard let pairingID else {
            active.values.forEach { $0.tunnel.stop() }
            active.removeAll()
            pending.values.forEach { $0.task.cancel() }
            pending.removeAll()
            selectedPairingID = nil
            expiry?.cancel()
            expiry = nil
            return
        }
        active.removeValue(forKey: pairingID)?.tunnel.stop()
        pending.removeValue(forKey: pairingID)?.task.cancel()
        scheduleExpiry()
    }

    private func install(
        tunnel: any HostedRemoteTunnel,
        key: RouteKey,
        host: PairedRemoteHost,
        pendingID: UUID
    ) throws -> HostedRemoteRoute {
        guard pending[key.pairingID]?.id == pendingID,
              tunnel.isActive,
              tunnel.origin.scheme == "https",
              let pins = host.pinSet,
              let link = RemoteConnectionLink(baseURL: tunnel.origin, token: host.link.token),
              let trust = RemoteClient.pinningDelegate.register(pins, forOrigin: tunnel.origin)
        else {
            tunnel.stop()
            throw CancellationError()
        }
        // The tunnel this pairing held before, if its credential or pin changed. Never another
        // pairing's.
        active[key.pairingID]?.tunnel.stop()
        let route = HostedRemoteRoute(link: link, tunnel: tunnel, trust: trust)
        active[key.pairingID] = Active(key: key, tunnel: tunnel, route: route, lastUse: clock.now)
        pending[key.pairingID] = nil
        retireTransientTunnelsBeyondLimit(keeping: key.pairingID)
        scheduleExpiry()
        return route
    }

    /// Moves the selection to `pairingID`. The pairing that had it becomes transient from now,
    /// so a request it has in flight is not cut, and its tunnel goes once nothing asks for it.
    private func select(_ pairingID: String) {
        guard selectedPairingID != pairingID else { return }
        let previous = selectedPairingID
        if let previous, var standing = active[previous] {
            standing.lastUse = clock.now
            active[previous] = standing
        }
        selectedPairingID = pairingID
        if let previous { retireTransientTunnelsBeyondLimit(keeping: previous) }
        scheduleExpiry()
    }

    /// Stops the least recently asked-for transient tunnels beyond
    /// `HostedRemoteConnectionLimits.maximumTransientTunnels`, never the selected pairing's or
    /// `pairingID`'s, the one that just became transient or was just installed.
    private func retireTransientTunnelsBeyondLimit(keeping pairingID: String) {
        let transient = active
            .filter { $0.key != selectedPairingID }
            .sorted { $0.value.lastUse < $1.value.lastUse }
        let excess = transient.count - HostedRemoteConnectionLimits.maximumTransientTunnels
        guard excess > 0 else { return }
        for (id, standing) in transient.filter({ $0.key != pairingID }).prefix(excess) {
            standing.tunnel.stop()
            active[id] = nil
        }
    }

    /// Arms one timer for the transient tunnel that expires first.
    private func scheduleExpiry() {
        expiry?.cancel()
        expiry = nil
        let deadlines = active
            .filter { $0.key != selectedPairingID }
            .map { $0.value.lastUse.advanced(by: transientLifetime) }
        guard let next = deadlines.min() else { return }
        expiry = Task { [weak self, clock] in
            do {
                try await clock.sleep(until: next)
            } catch {
                return
            }
            await self?.expireTransientTunnels()
        }
    }

    private func expireTransientTunnels() {
        let now = clock.now
        for (id, standing) in active where id != selectedPairingID
            && standing.lastUse.advanced(by: transientLifetime) <= now {
            standing.tunnel.stop()
            active[id] = nil
        }
        scheduleExpiry()
    }

    private static func connectTunnel(
        endpoint: PeerControlPlaneServiceEndpoint,
        credential: PeerDeviceServiceCredential,
        progress: @escaping @Sendable (PeerHostedDeviceConnectionPhase) -> Void
    ) async throws -> any HostedRemoteTunnel {
        let rendezvousCredential = try credential.credential.withValue {
            try PeerRendezvousCredential($0)
        }
        return try await PeerHostedDeviceConnector.connect(
            endpoint: endpoint.rendezvousEndpoint,
            hostID: credential.hostID,
            deviceID: credential.deviceID,
            credential: rendezvousCredential,
            service: .https,
            progress: progress
        )
    }
}
