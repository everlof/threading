import CoreGraphics
import Foundation
import ThreadingRemoteKit

// MARK: - Seams

/// One attached viewer, minted by the center for each socket it serves.
struct SimulatorShareViewerID: Hashable, Sendable {
    let rawValue: UUID

    init(_ rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }
}

/// Who holds a simulator's one finger. A device takes a single contact, so whoever put it down
/// keeps it until it lifts; anyone else's touch is refused rather than allowed to lift theirs.
enum SimulatorShareTouchOwner: Equatable, Sendable {
    /// The person at the Mac, in the pane or its presenter window.
    case local
    case viewer(SimulatorShareViewerID)
}

/// Where a shared device stands, as the pane knows it.
enum SimulatorShareSourceStatus: Equatable, Sendable {
    /// Adopting the device or opening its stream.
    case connecting
    case live
    /// A public `simctl` transaction (install, launch, capture) holds the device.
    case busy
    /// The direct stream dropped; the pane is reconnecting or showing slow fallback pictures.
    case reconnecting
    /// The device failed to start or is no longer available.
    case unavailable
}

/// What became of a touch a viewer sent.
enum SimulatorShareInputOutcome: Equatable, Sendable {
    case accepted
    /// The touch belongs to a gesture the viewer does not hold; nothing to report.
    case ignored
    case refused(RemoteSimulatorRefusal)
}

/// The socket a viewer's pictures and state travel on. `RemoteConnection` is one.
protocol SimulatorShareChannel: AnyObject, Sendable {
    func sendText(_ text: String)
    func sendBinary(_ data: Data)
    func sendClose(code: UInt16, reason: String)
}

/// A device a chat shows, which viewers may watch and, when allowed, touch. The simulator pane and
/// the iPhone pane are the sources: each already owns its stream, its consent and its one finger,
/// so a viewer is a presenter that happens to be on a phone — it holds frames flowing and never
/// owns the device.
@MainActor
protocol SimulatorShareSource: AnyObject {
    /// The exact device this source shows, adopted or about to be.
    var shareDeviceID: SharedDeviceID? { get }
    var shareDeviceName: String { get }
    var shareRuntimeName: String? { get }
    var shareStatus: SimulatorShareSourceStatus { get }
    var shareTouchOwner: SimulatorShareTouchOwner? { get }
    /// Starts frames for the viewer, adopting the device first when nothing has yet. The
    /// observer hears every picture and every change until `removeShareViewer`.
    func addShareViewer(_ viewer: SimulatorShareViewerID, observer: any SimulatorShareSourceObserver)
    /// Stops the viewer's frames and lifts any finger it still holds.
    func removeShareViewer(_ viewer: SimulatorShareViewerID)
    func shareTap(
        at point: CGPoint,
        from viewer: SimulatorShareViewerID,
        completion: @escaping @MainActor (SimulatorShareInputOutcome) -> Void
    )
    func shareTouch(
        _ phase: RemoteSimulatorTouchPhase,
        at point: CGPoint,
        from viewer: SimulatorShareViewerID
    ) -> SimulatorShareInputOutcome
}

@MainActor
protocol SimulatorShareSourceObserver: AnyObject {
    /// Every upright picture the source shows. Called on the main actor at the stream's rate, so
    /// it must only hand the image on.
    func shareSource(_ source: any SimulatorShareSource, didShow image: CGImage)
    /// The status, the touch owner, the device or its name changed.
    func shareSourceDidChange(_ source: any SimulatorShareSource)
    /// The tab closed or the pane was torn down.
    func shareSourceDidGoAway(_ source: any SimulatorShareSource)
}

/// Finds the devices a chat shows. The window installs one; Core never reaches into panes.
@MainActor
protocol SimulatorShareSourceResolving: AnyObject {
    func simulatorShareSources(for sessionID: SessionID) -> [any SimulatorShareSource]
}

// MARK: - Center

/// Simulator sharing: who may watch which device, who may touch it, and the pictures in between.
///
/// It knows nothing about the places that show a shared device — the iPhone Workspace now, a
/// Linked Workroom later. A consumer asks what a chat's simulators are and what one viewer may do
/// with them, attaches a socket, and forwards what the phone sends. Access is decided here for
/// every message: an owner's paired phone may always watch; it may drive a device only when the
/// Mac allows phones to (`SimulatorPhoneControlGrants`), the Mac's own control consent has been
/// given, and the phone's credential is interactive.
@MainActor
final class SimulatorShareCenter: RemoteSimulatorSharing {
    static let shared = SimulatorShareCenter()

    /// One person rarely watches a device from more than one phone; four is every owner device.
    static let maximumViewersPerDevice = 4
    static let maximumViewers = 8

    /// A chat's simulators, or what may be done with one, changed. The remote door turns this
    /// into a `workspaceChanged` for the chat's owner devices.
    var onSimulatorsChanged: ((SessionID) -> Void)?

    private weak var resolver: (any SimulatorShareSourceResolving)?
    private let grants: SimulatorPhoneControlGrants
    /// The Mac's own control decision for a device. Until the app supplies it, nothing may be
    /// driven from a phone.
    private var consent: @MainActor (SimulatorDeviceID) -> Bool?
    private let isSessionVisible: @MainActor (SessionID) -> Bool
    private let touchIdleLimit: Duration
    private var viewers: [SimulatorShareViewerID: Viewer] = [:]
    private var viewerIDsByChannel: [ObjectIdentifier: SimulatorShareViewerID] = [:]
    private var grantObserver: NSObjectProtocol?
    /// State text is encoded off the main actor, one message after another.
    private let messageQueue = DispatchQueue(label: "codes.threading.simulator-share.messages", qos: .userInitiated)

    init(
        grants: SimulatorPhoneControlGrants = .shared,
        consent: @escaping @MainActor (SimulatorDeviceID) -> Bool? = { _ in nil },
        isSessionVisible: @escaping @MainActor (SessionID) -> Bool = {
            RemoteSessionAccess.isVisible(ProjectStore.shared.session(withID: $0))
        },
        notificationCenter: NotificationCenter = .default,
        touchIdleLimit: Duration = .seconds(RemoteSimulatorShare.touchIdleLimit)
    ) {
        self.grants = grants
        self.consent = consent
        self.isSessionVisible = isSessionVisible
        self.touchIdleLimit = touchIdleLimit
        // The grants post on the main actor; heard on the posting thread, a change lands before
        // the menu that made it returns.
        grantObserver = notificationCenter.addObserver(
            forName: SimulatorPhoneControlGrants.didChange,
            object: grants,
            queue: nil
        ) { [weak self] notification in
            let rawDeviceID = notification.userInfo?[SimulatorPhoneControlGrants.deviceIDKey] as? String
            MainActor.assumeIsolated {
                guard let rawDeviceID, let deviceID = SimulatorDeviceID(rawDeviceID) else { return }
                self?.controlDidChange(for: deviceID)
            }
        }
    }

    /// The window finds a chat's devices; `consent` is the Mac's own control decision per device.
    func install(
        _ resolver: any SimulatorShareSourceResolving,
        consent: @escaping @MainActor (SimulatorDeviceID) -> Bool?
    ) {
        self.resolver = resolver
        self.consent = consent
    }

    // MARK: Access

    /// What a viewer may do with a shared device. A physical iPhone is only watched: touching
    /// one from another phone would need an authority of its own, and nothing grants it yet.
    func access(to deviceID: SharedDeviceID, canDrive: Bool) -> RemoteSimulatorAccess {
        guard let simulatorID = deviceID.simulatorID else { return .view }
        return access(to: simulatorID, canDrive: canDrive)
    }

    /// What a viewer may do with a device. `canDrive` is the credential's half: an interactive
    /// owner device. The rest is the Mac's.
    func access(to deviceID: SimulatorDeviceID, canDrive: Bool) -> RemoteSimulatorAccess {
        guard canDrive,
              grants.allowsPhoneControl(of: deviceID),
              consent(deviceID) == true else { return .view }
        return .control
    }

    /// Whether phones may drive this device, as its menus show it.
    func allowsPhoneControl(of deviceID: SimulatorDeviceID) -> Bool {
        grants.allowsPhoneControl(of: deviceID)
    }

    // MARK: RemoteSimulatorSharing

    func simulators(for sessionID: SessionID, canDrive: Bool) -> [RemoteSimulatorDTO] {
        guard isSessionVisible(sessionID), let resolver else { return [] }
        var seen: Set<SharedDeviceID> = []
        var listed: [RemoteSimulatorDTO] = []
        for source in resolver.simulatorShareSources(for: sessionID) {
            guard let deviceID = source.shareDeviceID,
                  let kind = deviceID.listedKind,
                  seen.insert(deviceID).inserted else { continue }
            listed.append(RemoteSimulatorDTO(
                id: deviceID.rawValue,
                name: source.shareDeviceName,
                runtime: source.shareRuntimeName,
                access: access(to: deviceID, canDrive: canDrive),
                kind: kind
            ))
            if listed.count == RemoteSimulatorShare.maximumListedSimulators { break }
        }
        return listed
    }

    @discardableResult
    func attachSimulatorViewer(
        _ channel: any SimulatorShareChannel,
        sessionID: SessionID,
        deviceID: SharedDeviceID,
        canDrive: Bool,
        pixelLongSide: Int,
        codecs: [RemoteSimulatorCodec] = []
    ) -> Bool {
        let key = ObjectIdentifier(channel)
        guard viewerIDsByChannel[key] == nil else { return true }
        guard isSessionVisible(sessionID),
              let source = resolver?.simulatorShareSources(for: sessionID)
                .first(where: { $0.shareDeviceID == deviceID }) else {
            refuse(channel, deviceID: deviceID, reason: .removed)
            return false
        }
        guard viewers.count < Self.maximumViewers,
              viewers.values.filter({ $0.deviceID == deviceID }).count < Self.maximumViewersPerDevice else {
            refuse(channel, deviceID: deviceID, reason: .tooManyViewers)
            return false
        }

        let id = SimulatorShareViewerID()
        let stream = SimulatorShareViewerStream(
            pixelLongSide: RemoteSimulatorShare.clampedPixelLongSide(pixelLongSide),
            codec: codecs.contains(.h264) ? .h264 : .jpeg
        ) { [weak channel] frame in
            channel?.sendBinary(frame.encoded)
        }
        let viewer = Viewer(
            id: id,
            sessionID: sessionID,
            deviceID: deviceID,
            source: source,
            channel: channel,
            stream: stream,
            canDrive: canDrive,
            center: self
        )
        viewers[id] = viewer
        viewerIDsByChannel[key] = id
        source.addShareViewer(id, observer: viewer)
        publishState(of: viewer)
        return true
    }

    func receiveSimulatorMessage(
        _ message: RemoteSimulatorClientMessage,
        from channel: any SimulatorShareChannel,
        canDrive: Bool
    ) {
        guard let id = viewerIDsByChannel[ObjectIdentifier(channel)],
              let viewer = viewers[id] else { return }
        if viewer.canDrive != canDrive {
            viewer.canDrive = canDrive
            publishState(of: viewer)
        }
        switch RemoteSimulatorMessageType(rawValue: message.type) {
        case .ack:
            if let frame = message.frame { viewer.stream.acknowledge(frame) }
        case .keyframe:
            viewer.stream.requestKeyframe()
        case .tap:
            guard let point = admittedPoint(message, for: viewer) else { return }
            guard viewer.source?.shareTouchOwner == nil else {
                send(.touchHeld, to: viewer)
                return
            }
            viewer.source?.shareTap(at: point, from: id) { [weak self, weak viewer] outcome in
                guard let self, let viewer, case .refused(let refusal) = outcome else { return }
                self.send(refusal, to: viewer)
            }
        case .touch:
            guard let phase = message.phase, let source = viewer.source else { return }
            switch phase {
            case .began:
                guard let point = admittedPoint(message, for: viewer) else { return }
                apply(source.shareTouch(.began, at: point, from: id), phase: .began, to: viewer)
            case .moved, .ended, .cancelled:
                // A finger already down may always be moved and lifted, even after control was
                // taken back, so it is never left pressed on the device.
                guard source.shareTouchOwner == .viewer(id) else { return }
                if case .moved = phase {
                    let now = ProcessInfo.processInfo.systemUptime
                    if let last = viewer.lastMoveAt, now - last < RemoteSimulatorShare.minimumMoveInterval {
                        return
                    }
                    viewer.lastMoveAt = now
                }
                if let point = message.point {
                    apply(source.shareTouch(phase, at: CGPoint(x: point.x, y: point.y), from: id),
                          phase: phase, to: viewer)
                } else if case .moved = phase {
                    return
                } else {
                    // No usable point to lift at: lift where the finger is.
                    apply(source.shareTouch(.cancelled, at: CGPoint(x: 0.5, y: 0.5), from: id),
                          phase: .cancelled, to: viewer)
                }
            case .unknown:
                break
            }
        case .state, .refused, nil:
            break
        }
    }

    func detachSimulatorViewer(_ channel: any SimulatorShareChannel) {
        guard let id = viewerIDsByChannel.removeValue(forKey: ObjectIdentifier(channel)),
              let viewer = viewers.removeValue(forKey: id) else { return }
        viewer.touchWatchdog?.cancel()
        viewer.stream.stop()
        viewer.source?.removeShareViewer(id)
        notifyViewersChanged(viewer.deviceID)
    }

    /// The chat's simulators changed: a device joined or left its workspace, or the person at
    /// the Mac gave or took back phone control of one.
    func simulatorsChanged(in sessionID: SessionID) {
        onSimulatorsChanged?(sessionID)
    }

    /// Waits until every state and refusal handed to a socket so far has been sent. Tests only.
    nonisolated func drainMessagesForTesting() {
        messageQueue.sync {}
    }

    // MARK: Viewer events

    fileprivate func viewerSourceChanged(_ viewer: Viewer) {
        guard viewers[viewer.id] === viewer else { return }
        guard let source = viewer.source, source.shareDeviceID == viewer.deviceID else {
            end(viewer, reason: .removed)
            return
        }
        publishState(of: viewer)
    }

    fileprivate func viewerSourceWentAway(_ viewer: Viewer) {
        guard viewers[viewer.id] === viewer else { return }
        end(viewer, reason: .removed)
    }

    // MARK: Private

    private func controlDidChange(for deviceID: SimulatorDeviceID) {
        var sessions: Set<SessionID> = []
        for viewer in viewers.values where viewer.deviceID == .simulator(deviceID) {
            sessions.insert(viewer.sessionID)
            if access(to: deviceID, canDrive: viewer.canDrive) != .control,
               viewer.source?.shareTouchOwner == .viewer(viewer.id) {
                _ = viewer.source?.shareTouch(.cancelled, at: CGPoint(x: 0.5, y: 0.5), from: viewer.id)
            }
            publishState(of: viewer)
        }
        sessions.forEach { onSimulatorsChanged?($0) }
    }

    private func admittedPoint(_ message: RemoteSimulatorClientMessage, for viewer: Viewer) -> CGPoint? {
        guard access(to: viewer.deviceID, canDrive: viewer.canDrive).allowsInput else {
            send(.viewOnly, to: viewer)
            return nil
        }
        guard let point = message.point else { return nil }
        return CGPoint(x: point.x, y: point.y)
    }

    private func apply(_ outcome: SimulatorShareInputOutcome, phase: RemoteSimulatorTouchPhase, to viewer: Viewer) {
        switch outcome {
        case .accepted:
            switch phase {
            case .began:
                armTouchWatchdog(for: viewer)
                notifyViewersChanged(viewer.deviceID)
            case .moved:
                armTouchWatchdog(for: viewer)
            case .ended, .cancelled:
                viewer.touchWatchdog?.cancel()
                notifyViewersChanged(viewer.deviceID)
            case .unknown:
                break
            }
        case .ignored:
            break
        case .refused(let refusal):
            send(refusal, to: viewer)
        }
    }

    /// A finger that stops moving and never lifts most likely belongs to a phone that lost its
    /// route. The Mac lifts it rather than leave the device pressed.
    private func armTouchWatchdog(for viewer: Viewer) {
        viewer.touchWatchdog?.cancel()
        let limit = touchIdleLimit
        viewer.touchWatchdog = Task { [weak self, weak viewer] in
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled, let self, let viewer,
                  viewer.source?.shareTouchOwner == .viewer(viewer.id) else { return }
            _ = viewer.source?.shareTouch(.cancelled, at: CGPoint(x: 0.5, y: 0.5), from: viewer.id)
            self.notifyViewersChanged(viewer.deviceID)
        }
    }

    /// Every viewer of the device sees who holds its finger.
    private func notifyViewersChanged(_ deviceID: SharedDeviceID) {
        for viewer in viewers.values where viewer.deviceID == deviceID {
            publishState(of: viewer)
        }
    }

    private func end(_ viewer: Viewer, reason: RemoteSimulatorReason) {
        let state = RemoteSimulatorStateDTO(
            deviceID: viewer.deviceID.rawValue,
            deviceName: viewer.lastState?.deviceName ?? "",
            access: .view,
            status: .ended,
            reason: reason
        )
        let channel = viewer.channel
        messageQueue.async {
            guard let data = try? JSONEncoder().encode(state) else { return }
            channel.sendText(String(decoding: data, as: UTF8.self))
            channel.sendClose(code: RemoteSimulatorShareClose.ended, reason: reason.rawValue)
        }
        detachSimulatorViewer(channel)
    }

    private func refuse(_ channel: any SimulatorShareChannel, deviceID: SharedDeviceID, reason: RemoteSimulatorReason) {
        let state = RemoteSimulatorStateDTO(
            deviceID: deviceID.rawValue,
            deviceName: "",
            access: .view,
            status: .ended,
            reason: reason
        )
        messageQueue.async {
            guard let data = try? JSONEncoder().encode(state) else { return }
            channel.sendText(String(decoding: data, as: UTF8.self))
            channel.sendClose(code: RemoteSimulatorShareClose.ended, reason: reason.rawValue)
        }
    }

    private func publishState(of viewer: Viewer) {
        guard let source = viewer.source else { return }
        let status: RemoteSimulatorStatus
        let reason: RemoteSimulatorReason?
        switch source.shareStatus {
        case .connecting: (status, reason) = (.connecting, nil)
        case .live: (status, reason) = (.live, nil)
        case .busy: (status, reason) = (.paused, .deviceBusy)
        case .reconnecting: (status, reason) = (.paused, .reconnecting)
        case .unavailable: (status, reason) = (.paused, .deviceUnavailable)
        }
        let holder: RemoteSimulatorTouchHolder = switch source.shareTouchOwner {
        case nil: .nobody
        case .viewer(let owner) where owner == viewer.id: .viewer
        case .viewer, .local: .someoneElse
        }
        let state = RemoteSimulatorStateDTO(
            deviceID: viewer.deviceID.rawValue,
            deviceName: source.shareDeviceName,
            access: access(to: viewer.deviceID, canDrive: viewer.canDrive),
            status: status,
            reason: reason,
            touchHolder: holder
        )
        guard state != viewer.lastState else { return }
        viewer.lastState = state
        let channel = viewer.channel
        messageQueue.async {
            guard let data = try? JSONEncoder().encode(state) else { return }
            channel.sendText(String(decoding: data, as: UTF8.self))
        }
    }

    private func send(_ refusal: RemoteSimulatorRefusal, to viewer: Viewer) {
        let channel = viewer.channel
        messageQueue.async {
            guard let data = try? JSONEncoder().encode(RemoteSimulatorRefusedDTO(refusal: refusal)) else { return }
            channel.sendText(String(decoding: data, as: UTF8.self))
        }
    }
}

private extension SharedDeviceID {
    /// How a phone's Workspace names the device, or nil for one it does not list: an Android
    /// device has no viewer on the phone yet.
    var listedKind: RemoteSimulatorDeviceKind? {
        switch self {
        case .simulator(let id): return id.platform == .iOSSimulator ? .simulator : nil
        case .iPhone: return .iPhone
        }
    }
}

/// The close codes a simulator socket ends with, beside the remote door's own (4001 unauthorized,
/// 4003 forbidden, 4004 unknown).
enum RemoteSimulatorShareClose {
    /// The viewer ended for the reason its last `simulatorState` gave.
    static let ended: UInt16 = 4010
}

// MARK: - Viewer

@MainActor
private final class Viewer: SimulatorShareSourceObserver {
    let id: SimulatorShareViewerID
    let sessionID: SessionID
    let deviceID: SharedDeviceID
    weak var source: (any SimulatorShareSource)?
    let channel: any SimulatorShareChannel
    let stream: SimulatorShareViewerStream
    var canDrive: Bool
    var lastState: RemoteSimulatorStateDTO?
    var touchWatchdog: Task<Void, Never>?
    /// When the last move was passed on; a faster stream of moves is thinned.
    var lastMoveAt: TimeInterval?
    private weak var center: SimulatorShareCenter?

    init(
        id: SimulatorShareViewerID,
        sessionID: SessionID,
        deviceID: SharedDeviceID,
        source: any SimulatorShareSource,
        channel: any SimulatorShareChannel,
        stream: SimulatorShareViewerStream,
        canDrive: Bool,
        center: SimulatorShareCenter
    ) {
        self.id = id
        self.sessionID = sessionID
        self.deviceID = deviceID
        self.source = source
        self.channel = channel
        self.stream = stream
        self.canDrive = canDrive
        self.center = center
    }

    func shareSource(_ source: any SimulatorShareSource, didShow image: CGImage) {
        stream.offer(image)
    }

    func shareSourceDidChange(_ source: any SimulatorShareSource) {
        center?.viewerSourceChanged(self)
    }

    func shareSourceDidGoAway(_ source: any SimulatorShareSource) {
        center?.viewerSourceWentAway(self)
    }
}
