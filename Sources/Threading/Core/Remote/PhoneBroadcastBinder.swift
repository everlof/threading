import Foundation
import ThreadingRemoteKit

// MARK: - Seams

/// The iPhone each paired owner device broadcasts from, kept on its pairing record so a broadcast
/// binds to the same phone after an iOS update. `RemoteOwnerDeviceRegistry` keeps it.
@MainActor
protocol PhoneBroadcastPhoneMemory: AnyObject, Sendable {
    /// The iPhone this owner device's broadcasts were last bound to, if any.
    func broadcastPhone(ofDevice deviceID: String) -> PhysicalDeviceID?
    /// Keeps the iPhone this owner device broadcasts from. False when it could not be kept.
    @discardableResult
    func rememberBroadcastPhone(_ phone: PhysicalDeviceID, ofDevice deviceID: String) -> Bool
}

/// Where a bound broadcast is shown: its chat's iPhone tab. The window installs one at launch
/// through `PhoneBroadcastPresentation`; Core never reaches a pane.
@MainActor
protocol PhoneBroadcastPresenting: AnyObject {
    /// The chat's iPhone tab shows `phone`, opened when the chat has none, as the header's iPhone
    /// button opens it. The panel comes forward only when the chat is the one on screen.
    func showBroadcast(from phone: PhysicalDeviceID, in sessionID: SessionID)
}

/// The window's half of a bound broadcast, installed at launch beside the screen-sharing host.
@MainActor
enum PhoneBroadcastPresentation {
    private static weak var presenter: (any PhoneBroadcastPresenting)?

    static func install(_ presenter: any PhoneBroadcastPresenting) {
        self.presenter = presenter
    }

    /// A broadcast was bound to the chat: its iPhone tab shows the phone, and the chat's screens
    /// changed for the phones watching it, since the one broadcasting is no longer shown its own.
    static func show(_ phone: PhysicalDeviceID, in sessionID: SessionID) {
        presenter?.showBroadcast(from: phone, in: sessionID)
        ScreenSharingHost.shared.screensChanged(in: sessionID)
    }
}

// MARK: - Binder

/// Decides which iPhone a broadcast comes from, keeps the answer, and shows the broadcast in its
/// chat.
///
/// The hello says the phone's model and iOS version, CoreDevice says which iPhones this Mac knows,
/// and the sending device's pairing record says which phone it broadcast from before;
/// `PhoneBroadcastBinding` decides from those three. CoreDevice is asked off the main actor, once
/// per broadcast. A Mac that knows no iPhone, or whose CoreDevice cannot answer, knows no phone the
/// broadcast could be, so it is refused as `phoneUnknown`. A bound phone is remembered on the
/// pairing record when it changed, and its chat's iPhone tab opens on it.
///
/// One binder serves every broadcast socket; the server hands each session a `bind` closure that
/// names the device the socket authenticated as and the chat its route named.
final class PhoneBroadcastBinder: Sendable {
    typealias Discover = @Sendable () async throws -> [PhysicalDevice]
    typealias ChatVisibility = @MainActor @Sendable (SessionID) -> Bool
    typealias Show = @MainActor @Sendable (PhysicalDeviceID, SessionID) -> Void

    private let phones: any PhoneBroadcastPhoneMemory
    private let discover: Discover
    private let isChatVisible: ChatVisibility
    private let show: Show

    /// `discover`, `isChatVisible` and `show` are replaced by tests only: CoreDevice's catalogue,
    /// the chats the remote door may show, and the window's tab.
    init(
        phones: any PhoneBroadcastPhoneMemory,
        discover: @escaping Discover = { try await DevicectlPhysicalDeviceControl().availableDevices() },
        isChatVisible: @escaping ChatVisibility = {
            RemoteSessionAccess.isVisible(ProjectStore.shared.session(withID: $0))
        },
        show: @escaping Show = { PhoneBroadcastPresentation.show($0, in: $1) }
    ) {
        self.phones = phones
        self.discover = discover
        self.isChatVisible = isChatVisible
        self.show = show
    }

    /// Which iPhone the broadcast `ownerDevice` sends to `sessionID` comes from. Called once per
    /// broadcast, from the session's binding task, which is cancelled when the broadcast ends;
    /// one that ended while CoreDevice answered remembers nothing and opens no tab.
    func bind(
        _ hello: RemoteBroadcastHello,
        ownerDevice: String,
        sessionID: SessionID
    ) async -> Result<PhysicalDevice, RemoteBroadcastRefusal> {
        // `availableDevices` throws when there is no iPhone at all; that is an empty catalogue.
        let catalogue = (try? await discover()) ?? []
        return await MainActor.run { [phones, isChatVisible, show] () -> Result<PhysicalDevice, RemoteBroadcastRefusal> in
            let remembered = phones.broadcastPhone(ofDevice: ownerDevice)
            // A chat archived since the socket opened takes no broadcast and gets no tab.
            let result: Result<PhysicalDevice, RemoteBroadcastRefusal> = isChatVisible(sessionID)
                ? PhoneBroadcastBinding.resolve(
                    machine: hello.machine,
                    osVersion: hello.osVersion,
                    catalogue: catalogue,
                    remembered: remembered
                )
                : .failure(.chatNotFound)
            switch result {
            case .success(let phone):
                guard !Task.isCancelled else { return result }
                if phone.id != remembered {
                    phones.rememberBroadcastPhone(phone.id, ofDevice: ownerDevice)
                }
                ThreadingLogger.remote.info(
                    "Phone broadcast bound remembered=\(phone.id == remembered, privacy: .public) catalogue=\(catalogue.count, privacy: .public)"
                )
                show(phone.id, sessionID)
            case .failure(let refusal):
                ThreadingLogger.remote.notice(
                    "Phone broadcast not bound refusal=\(refusal.rawValue, privacy: .public) catalogue=\(catalogue.count, privacy: .public)"
                )
            }
            return result
        }
    }
}
