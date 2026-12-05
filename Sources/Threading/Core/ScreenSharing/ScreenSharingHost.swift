import Foundation
import ThreadingScreenKit

/// Screen sharing as the remote door reaches it. The door authenticates and forwards; what a
/// viewer may see and touch is decided behind this, for every message.
///
/// `viewerDevice` is the device id the viewer's credential is bound to. A phone is never shown
/// the screen it is broadcasting itself, so that screen is neither listed to that device nor
/// served to it.
@MainActor
protocol RemoteScreenSharing: AnyObject {
    /// The chat's screens, each with what a viewer holding this credential may do.
    func screens(for sessionID: SessionID, canDrive: Bool, viewerDevice: String?) -> [RemoteSimulatorDTO]
    /// Serves one screen to the socket. False when the chat does not show that screen to this
    /// device or the screen has as many viewers as it serves; the socket is told why and closed.
    @discardableResult
    func attachScreenViewer(
        _ channel: any ScreenShareChannel,
        sessionID: SessionID,
        screenID: SharedScreenID,
        canDrive: Bool,
        viewerDevice: String?,
        pixelLongSide: Int,
        codecs: [RemoteSimulatorCodec]
    ) -> Bool
    func receiveScreenMessage(
        _ message: RemoteSimulatorClientMessage,
        from channel: any ScreenShareChannel,
        canDrive: Bool
    )
    func detachScreenViewer(_ channel: any ScreenShareChannel)
    /// The chat's screens changed for its phones, as a broadcast to it ending changes them.
    func screensChanged(in sessionID: SessionID)
}

/// Finds the screens a chat shows. The window installs one; Core never reaches into panes.
@MainActor
protocol SessionScreensResolving: AnyObject {
    func sharedScreens(in sessionID: SessionID) -> [any SharedScreenSource]
}

/// Threading's half of screen sharing. The core in `ThreadingScreenKit` knows no chat, window or
/// grant; this holds the one center the app shares and answers what only Threading can: which
/// screens a chat shows, only while the door may show that chat, and whether a viewer may drive a
/// Simulator, which takes the Mac's phone control grant for that device and its own control
/// consent (`SimulatorPhoneControlGrants`, `SimulatorInputConsentController`). It also keeps a
/// broadcasting phone from its own screen (`PhoneBroadcasts`).
@MainActor
final class ScreenSharingHost {
    static let shared = ScreenSharingHost()

    /// A chat's screens, or what may be done with one, changed. The remote door turns this into a
    /// `workspaceChanged` for the chat's owner devices.
    var onScreensChanged: ((SessionID) -> Void)?

    private let center: ScreenShareCenter
    private weak var windows: (any SessionScreensResolving)?
    private let grants: SimulatorPhoneControlGrants
    /// The Mac's own control decision for a device. Until the app supplies it, nothing may be
    /// driven from a phone.
    private var consent: @MainActor (SimulatorDeviceID) -> Bool?
    private let isSessionVisible: @MainActor (SessionID) -> Bool
    /// Which phones each paired device is broadcasting from.
    private let broadcasts: PhoneBroadcasts
    private var grantObserver: NSObjectProtocol?

    init(
        grants: SimulatorPhoneControlGrants = .shared,
        consent: @escaping @MainActor (SimulatorDeviceID) -> Bool? = { _ in nil },
        isSessionVisible: @escaping @MainActor (SessionID) -> Bool = {
            RemoteSessionAccess.isVisible(ProjectStore.shared.session(withID: $0))
        },
        broadcasts: PhoneBroadcasts = .shared,
        notificationCenter: NotificationCenter = .default,
        touchIdleLimit: Duration = .seconds(RemoteSimulatorShare.touchIdleLimit)
    ) {
        center = ScreenShareCenter(touchIdleLimit: touchIdleLimit)
        self.grants = grants
        self.consent = consent
        self.isSessionVisible = isSessionVisible
        self.broadcasts = broadcasts
        center.install(self) { [weak self] screen in self?.allowsViewerControl(of: screen) ?? false }
        center.onScreensChanged = { [weak self] owner in
            guard let sessionID = SessionID(owner) else { return }
            self?.onScreensChanged?(sessionID)
        }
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
                self?.center.viewerControlChanged(for: SharedScreenID(simulator: deviceID))
            }
        }
    }

    /// The window finds a chat's screens; `consent` is the Mac's own control decision per device.
    func install(
        _ windows: any SessionScreensResolving,
        consent: @escaping @MainActor (SimulatorDeviceID) -> Bool?
    ) {
        self.windows = windows
        self.consent = consent
    }

    /// The chat's screens changed: a device joined or left its workspace, the person at the Mac
    /// gave or took back phone control of one, or a phone began or stopped broadcasting to it.
    func screensChanged(in sessionID: SessionID) {
        onScreensChanged?(sessionID)
    }

    /// Waits until every state and refusal handed to a socket so far has been sent. Tests only.
    func drainMessagesForTesting() {
        center.drainMessagesForTesting()
    }

    /// Whether viewers may drive this screen at all; the credential is the center's to ask. Only a
    /// Simulator workspace member can be allowed, per device, at the Mac.
    private func allowsViewerControl(of screen: SharedScreenID) -> Bool {
        guard let deviceID = screen.simulatorDeviceID else { return false }
        return grants.allowsPhoneControl(of: deviceID) && consent(deviceID) == true
    }

    /// The screens a viewer on this device is not shown: the iPhone it is broadcasting from, which
    /// it would otherwise watch as a mirror of a mirror. Every other device still sees it.
    private func ownBroadcasts(of viewerDevice: String?) -> Set<SharedScreenID> {
        guard let viewerDevice else { return [] }
        return Set(broadcasts.phones(broadcastBy: viewerDevice).map(SharedScreenID.init(iPhone:)))
    }
}

// MARK: - SharedScreenResolving

extension ScreenSharingHost: SharedScreenResolving {
    /// A chat the door may not show offers no screens, so it lists none and serves none.
    func sharedScreens(for owner: ScreenOwnerID) -> [any SharedScreenSource] {
        guard let sessionID = SessionID(owner), isSessionVisible(sessionID), let windows else { return [] }
        return windows.sharedScreens(in: sessionID)
    }
}

// MARK: - RemoteScreenSharing

extension ScreenSharingHost: RemoteScreenSharing {
    func screens(for sessionID: SessionID, canDrive: Bool, viewerDevice: String?) -> [RemoteSimulatorDTO] {
        center.screens(
            for: ScreenOwnerID(sessionID),
            canDrive: canDrive,
            excluding: ownBroadcasts(of: viewerDevice)
        )
    }

    @discardableResult
    func attachScreenViewer(
        _ channel: any ScreenShareChannel,
        sessionID: SessionID,
        screenID: SharedScreenID,
        canDrive: Bool,
        viewerDevice: String?,
        pixelLongSide: Int,
        codecs: [RemoteSimulatorCodec]
    ) -> Bool {
        center.attachViewer(
            channel,
            owner: ScreenOwnerID(sessionID),
            screen: screenID,
            canDrive: canDrive,
            pixelLongSide: pixelLongSide,
            codecs: codecs,
            excluding: ownBroadcasts(of: viewerDevice)
        )
    }

    func receiveScreenMessage(
        _ message: RemoteSimulatorClientMessage,
        from channel: any ScreenShareChannel,
        canDrive: Bool
    ) {
        center.receive(message, from: channel, canDrive: canDrive)
    }

    func detachScreenViewer(_ channel: any ScreenShareChannel) {
        center.detachViewer(channel)
    }
}
