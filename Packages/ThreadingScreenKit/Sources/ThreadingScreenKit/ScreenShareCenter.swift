import CoreGraphics
import Foundation
import ThreadingRemoteKit

/// Screen sharing: who may watch which screen, who may touch it, and the pictures in between.
///
/// It knows nothing about the places that show a shared screen (the iPhone Workspace now, a Linked
/// Workroom later) and nothing about its host's chats, windows or grants. A consumer asks what an
/// owner's screens are and what one viewer may do with them, attaches a socket, and forwards what
/// the viewer sends. Access is decided here for every message: a viewer may always watch, and may
/// drive a screen only when the screen takes input, its host allows viewers to drive it, and the
/// viewer's credential is interactive.
@MainActor
public final class ScreenShareCenter {
    /// One person rarely watches a screen from more than one phone; four is every owner device.
    public static let maximumViewersPerScreen = 4
    public static let maximumViewers = 8

    /// Called with each owner that has a viewer of a screen whose control changed, so its host can
    /// tell the owner's viewers that the list's access changed.
    public var onScreensChanged: ((ScreenOwnerID) -> Void)?

    private weak var resolver: (any SharedScreenResolving)?
    /// The host's half of control: whether viewers may drive this screen at all. Until the host
    /// supplies it, nothing may be driven.
    private var allowsViewerControl: @MainActor (SharedScreenID) -> Bool = { _ in false }
    private let touchIdleLimit: Duration
    private var viewers: [SharedScreenConsumerID: Viewer] = [:]
    private var viewerIDsByChannel: [ObjectIdentifier: SharedScreenConsumerID] = [:]
    /// State text is encoded off the main actor, one message after another.
    private let messageQueue = DispatchQueue(label: "codes.threading.screen-share.messages", qos: .userInitiated)

    public init(touchIdleLimit: Duration = .seconds(RemoteSimulatorShare.touchIdleLimit)) {
        self.touchIdleLimit = touchIdleLimit
    }

    /// The host finds an owner's screens, and says whether viewers may drive each one.
    public func install(
        _ resolver: any SharedScreenResolving,
        allowsViewerControl: @escaping @MainActor (SharedScreenID) -> Bool
    ) {
        self.resolver = resolver
        self.allowsViewerControl = allowsViewerControl
    }

    // MARK: Viewers

    /// The owner's screens, each with what a viewer holding this credential may do.
    ///
    /// `excluded` are screens the host will not show this viewer, such as the screen of the phone
    /// it is watching from: they are not listed, and `attachViewer` refuses them.
    public func screens(
        for owner: ScreenOwnerID,
        canDrive: Bool,
        excluding excluded: Set<SharedScreenID> = []
    ) -> [RemoteSimulatorDTO] {
        guard let resolver else { return [] }
        var seen: Set<SharedScreenID> = []
        var listed: [RemoteSimulatorDTO] = []
        for source in resolver.sharedScreens(for: owner) {
            guard let screen = source.shareScreenID,
                  let kind = screen.listedKind,
                  !excluded.contains(screen),
                  seen.insert(screen).inserted else { continue }
            listed.append(RemoteSimulatorDTO(
                id: screen.rawValue,
                name: source.shareScreenName,
                runtime: source.shareRuntimeName,
                access: access(to: screen, traits: source.shareTraits, canDrive: canDrive),
                kind: kind
            ))
            if listed.count == RemoteSimulatorShare.maximumListedSimulators { break }
        }
        return listed
    }

    /// Serves one screen to the socket. False when the owner does not offer that screen, the host
    /// will not show it to this viewer (`excluded`, as `screens(for:canDrive:excluding:)` takes
    /// it), or the screen has as many viewers as it serves; the socket is told why and closed.
    @discardableResult
    public func attachViewer(
        _ channel: any ScreenShareChannel,
        owner: ScreenOwnerID,
        screen: SharedScreenID,
        canDrive: Bool,
        pixelLongSide: Int,
        codecs: [RemoteSimulatorCodec] = [],
        excluding excluded: Set<SharedScreenID> = []
    ) -> Bool {
        let key = ObjectIdentifier(channel)
        guard viewerIDsByChannel[key] == nil else { return true }
        guard !excluded.contains(screen),
              let source = resolver?.sharedScreens(for: owner).first(where: { $0.shareScreenID == screen }) else {
            refuse(channel, screen: screen, reason: .removed)
            return false
        }
        guard viewers.count < Self.maximumViewers,
              viewers.values.filter({ $0.screen == screen }).count < Self.maximumViewersPerScreen else {
            refuse(channel, screen: screen, reason: .tooManyViewers)
            return false
        }

        let id = SharedScreenConsumerID()
        let stream = ScreenShareViewerStream(
            pixelLongSide: RemoteSimulatorShare.clampedPixelLongSide(pixelLongSide),
            codec: codecs.contains(.h264) ? .h264 : .jpeg
        ) { [weak channel] frame in
            channel?.sendBinary(frame.encoded)
        }
        let viewer = Viewer(
            id: id,
            owner: owner,
            screen: screen,
            traits: source.shareTraits,
            source: source,
            channel: channel,
            stream: stream,
            canDrive: canDrive,
            center: self
        )
        viewers[id] = viewer
        viewerIDsByChannel[key] = id
        source.addShareConsumer(id, consumer: viewer)
        publishState(of: viewer)
        return true
    }

    /// One message from an attached viewer, checked against the credential it arrived on.
    public func receive(
        _ message: RemoteSimulatorClientMessage,
        from channel: any ScreenShareChannel,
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

    public func detachViewer(_ channel: any ScreenShareChannel) {
        guard let id = viewerIDsByChannel.removeValue(forKey: ObjectIdentifier(channel)),
              let viewer = viewers.removeValue(forKey: id) else { return }
        viewer.touchWatchdog?.cancel()
        viewer.stream.stop()
        viewer.source?.removeShareConsumer(id)
        notifyViewersChanged(viewer.screen)
    }

    /// The host's answer for this screen may have changed. A viewer that may no longer drive it
    /// has its finger lifted, and every viewer of it hears what it may do now.
    public func viewerControlChanged(for screen: SharedScreenID) {
        var owners: Set<ScreenOwnerID> = []
        for viewer in viewers.values where viewer.screen == screen {
            owners.insert(viewer.owner)
            if access(of: viewer) != .control,
               viewer.source?.shareTouchOwner == .viewer(viewer.id) {
                _ = viewer.source?.shareTouch(.cancelled, at: CGPoint(x: 0.5, y: 0.5), from: viewer.id)
            }
            publishState(of: viewer)
        }
        owners.forEach { onScreensChanged?($0) }
    }

    /// Waits until every state and refusal handed to a socket so far has been sent. Tests only.
    public nonisolated func drainMessagesForTesting() {
        messageQueue.sync {}
    }

    // MARK: Viewer events

    fileprivate func viewerSourceChanged(_ viewer: Viewer) {
        guard viewers[viewer.id] === viewer else { return }
        // A viewer watches one screen as it was when it attached; a source that now shows another,
        // or changed what it is, has left it.
        guard let source = viewer.source,
              source.shareScreenID == viewer.screen,
              source.shareTraits == viewer.traits else {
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

    /// What a viewer may do with a screen. `canDrive` is the credential's half; the screen must
    /// take input, and its host must let viewers give it.
    private func access(to screen: SharedScreenID, traits: SharedScreenTraits, canDrive: Bool) -> RemoteSimulatorAccess {
        guard canDrive, traits.input == .oneFinger, allowsViewerControl(screen) else { return .view }
        return .control
    }

    private func access(of viewer: Viewer) -> RemoteSimulatorAccess {
        access(to: viewer.screen, traits: viewer.traits, canDrive: viewer.canDrive)
    }

    private func admittedPoint(_ message: RemoteSimulatorClientMessage, for viewer: Viewer) -> CGPoint? {
        guard access(of: viewer).allowsInput else {
            send(.viewOnly, to: viewer)
            return nil
        }
        guard let point = message.point else { return nil }
        return CGPoint(x: point.x, y: point.y)
    }

    private func apply(_ outcome: SharedScreenInputOutcome, phase: RemoteSimulatorTouchPhase, to viewer: Viewer) {
        switch outcome {
        case .accepted:
            switch phase {
            case .began:
                armTouchWatchdog(for: viewer)
                notifyViewersChanged(viewer.screen)
            case .moved:
                armTouchWatchdog(for: viewer)
            case .ended, .cancelled:
                viewer.touchWatchdog?.cancel()
                notifyViewersChanged(viewer.screen)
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
    /// route. The center lifts it rather than leave the device pressed.
    private func armTouchWatchdog(for viewer: Viewer) {
        viewer.touchWatchdog?.cancel()
        let limit = touchIdleLimit
        viewer.touchWatchdog = Task { [weak self, weak viewer] in
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled, let self, let viewer,
                  viewer.source?.shareTouchOwner == .viewer(viewer.id) else { return }
            _ = viewer.source?.shareTouch(.cancelled, at: CGPoint(x: 0.5, y: 0.5), from: viewer.id)
            self.notifyViewersChanged(viewer.screen)
        }
    }

    /// Every viewer of the screen sees who holds its finger.
    private func notifyViewersChanged(_ screen: SharedScreenID) {
        for viewer in viewers.values where viewer.screen == screen {
            publishState(of: viewer)
        }
    }

    private func end(_ viewer: Viewer, reason: RemoteSimulatorReason) {
        let state = RemoteSimulatorStateDTO(
            deviceID: viewer.screen.rawValue,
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
        detachViewer(channel)
    }

    private func refuse(_ channel: any ScreenShareChannel, screen: SharedScreenID, reason: RemoteSimulatorReason) {
        let state = RemoteSimulatorStateDTO(
            deviceID: screen.rawValue,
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
            deviceID: viewer.screen.rawValue,
            deviceName: source.shareScreenName,
            access: access(of: viewer),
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

// MARK: - Viewer

@MainActor
private final class Viewer: SharedScreenConsumer {
    let shareRole = SharedScreenConsumerRole.viewer
    let id: SharedScreenConsumerID
    let owner: ScreenOwnerID
    let screen: SharedScreenID
    /// What the screen said it was when this viewer attached.
    let traits: SharedScreenTraits
    weak var source: (any SharedScreenSource)?
    let channel: any ScreenShareChannel
    let stream: ScreenShareViewerStream
    var canDrive: Bool
    var lastState: RemoteSimulatorStateDTO?
    var touchWatchdog: Task<Void, Never>?
    /// When the last move was passed on; a faster stream of moves is thinned.
    var lastMoveAt: TimeInterval?
    private weak var center: ScreenShareCenter?

    init(
        id: SharedScreenConsumerID,
        owner: ScreenOwnerID,
        screen: SharedScreenID,
        traits: SharedScreenTraits,
        source: any SharedScreenSource,
        channel: any ScreenShareChannel,
        stream: ScreenShareViewerStream,
        canDrive: Bool,
        center: ScreenShareCenter
    ) {
        self.id = id
        self.owner = owner
        self.screen = screen
        self.traits = traits
        self.source = source
        self.channel = channel
        self.stream = stream
        self.canDrive = canDrive
        self.center = center
    }

    func shareSource(_ source: any SharedScreenSource, didShow image: CGImage, at time: SharedScreenTime) {
        stream.offer(image)
    }

    func shareSourceDidChange(_ source: any SharedScreenSource) {
        center?.viewerSourceChanged(self)
    }

    func shareSourceDidGoAway(_ source: any SharedScreenSource) {
        center?.viewerSourceWentAway(self)
    }
}
