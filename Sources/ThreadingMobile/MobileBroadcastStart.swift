import ReplayKit
import SwiftUI
import ThreadingRemoteKit
import UIKit

// MARK: - Show This iPhone

/// **Show This iPhone**, from a chat's Workspace row to the system's own Start Broadcast sheet.
///
/// The phone says once, before its first picker, what a broadcast sends: everything on the
/// screen, notifications included, until the person stops it from the red indicator or Control
/// Center (`MobileBroadcastNotice`). Then the chat is handed to the broadcast extension through
/// the App Group's defaults (`RemoteBroadcastHandoff`) and the picker opens with Threading's
/// extension chosen. iOS's sheet, its countdown and its red indicator are the consent, so nothing
/// here starts a broadcast: the person does, in system UI the app cannot draw or press.
@MainActor
final class MobileBroadcastStart: ObservableObject {
    /// Whether the one-time notice is up. Its two answers are `acceptNotice()` and
    /// `declineNotice()`.
    @Published var isShowingNotice = false
    /// What opens the picker: the one `MobileBroadcastPickerHost` keeps in the Workspace.
    weak var picker: (any MobileBroadcastPickerOpening)?
    /// The defaults suite the handoff is written to: the App Group's, which the extension reads.
    let handoffSuite: String

    private let notice: MobileBroadcastNotice
    private let now: () -> Date
    /// The chat the notice was shown for, waiting for its answer.
    private var pending: (pairingID: String, sessionID: String)?
    /// The handoff being written and the picker it opens, so a second tap opens nothing twice.
    private var opening: Task<Void, Never>?

    init(
        notice: MobileBroadcastNotice = .shared,
        handoffSuite: String = RemoteAppGroup.identifier,
        now: @escaping () -> Date = Date.init
    ) {
        self.notice = notice
        self.handoffSuite = handoffSuite
        self.now = now
    }

    /// The row was tapped for this chat on this pairing: the notice the first time, the picker
    /// after that. Returns the opening, when there is one, for a test to wait on.
    @discardableResult
    func begin(pairingID: String, sessionID: String) -> Task<Void, Never>? {
        guard notice.hasBeenSeen else {
            pending = (pairingID, sessionID)
            isShowingNotice = true
            return nil
        }
        return open(pairingID: pairingID, sessionID: sessionID)
    }

    /// The notice's Continue: it has been read, so it is not shown again, and the picker opens.
    @discardableResult
    func acceptNotice() -> Task<Void, Never>? {
        isShowingNotice = false
        guard let chosen = pending else { return nil }
        pending = nil
        notice.markSeen()
        return open(pairingID: chosen.pairingID, sessionID: chosen.sessionID)
    }

    /// The notice's Not now: nothing is written, nothing opens, and the notice comes again.
    func declineNotice() {
        isShowingNotice = false
        pending = nil
    }

    // MARK: - Private Methods

    /// Writes the handoff, then opens the picker. The handoff is in the App Group's defaults before
    /// the picker opens, so the extension finds it when the person starts the broadcast. It is
    /// encoded and written off the main actor, and the picker opens on it once that is done.
    private func open(pairingID: String, sessionID: String) -> Task<Void, Never>? {
        guard opening == nil else { return nil }
        let handoff = RemoteBroadcastHandoff(pairingID: pairingID, sessionID: sessionID, writtenAt: now())
        let suite = handoffSuite
        let task = Task { [weak self] in
            await Task.detached(priority: .userInitiated) {
                guard let defaults = UserDefaults(suiteName: suite) else { return }
                handoff.write(to: defaults)
            }.value
            guard let self else { return }
            _ = self.picker?.openPicker()
            self.opening = nil
        }
        opening = task
        return task
    }
}

// MARK: - The notice

/// That everything on the screen goes to the Mac, notifications included, is said once per phone,
/// before its first picker. Declining keeps it for next time; only Continue marks it read.
@MainActor
final class MobileBroadcastNotice {
    static let shared = MobileBroadcastNotice(defaults: .standard)
    private static let seenKey = "threading.mobile.show-this-iphone.notice-seen.v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    var hasBeenSeen: Bool {
        defaults.bool(forKey: Self.seenKey)
    }

    func markSeen() {
        defaults.set(true, forKey: Self.seenKey)
    }
}

// MARK: - The picker

/// ReplayKit's system broadcast picker, with Threading's extension chosen.
///
/// iOS has no call that opens the picker. `RPSystemBroadcastPickerView` is a button, and an app
/// whose own control should open it sends that button the touch it answers. What opens is the
/// system's Start Broadcast sheet, which the person still has to press.
enum MobileBroadcastPicker {
    /// The broadcast extension's bundle identifier, the one the picker shows chosen.
    static let extensionIdentifier = "codes.threading.mobile.broadcast"
    /// The extension's bundle, among the app's plug-ins.
    static let extensionBundleName = "ThreadingBroadcast.appex"
    /// The touch the picker's button answers: its one action is registered for this event
    /// (iOS 27.2, read off the simulator). `MobileShowThisIPhoneTests` checks it on every run.
    static let pressEvent: UIControl.Event = .touchUpInside
    /// Small and unseen: the picker is pressed for the person, never by them.
    static let side = MobileDesign.Size.minimumTapTarget

    /// Whether this build carries the extension. A build without it offers no Show This iPhone,
    /// since the picker would have nothing to start. Read once: the bundle does not change while
    /// the app runs.
    static let isEmbedded = embedsExtension(in: .main)

    static func embedsExtension(in bundle: Bundle) -> Bool {
        guard let plugins = bundle.builtInPlugInsURL else { return false }
        return Bundle(url: plugins.appendingPathComponent(extensionBundleName)) != nil
    }

    /// A picker that offers Threading's extension and no microphone: a broadcast sends the screen
    /// and nothing else. It is drawn by no one and read by no one.
    @MainActor
    static func makeView() -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: side, height: side))
        picker.preferredExtension = extensionIdentifier
        picker.showsMicrophoneButton = false
        picker.alpha = 0
        picker.accessibilityElementsHidden = true
        return picker
    }

    /// The picker's own button, which a picker carries from the moment it is made.
    @MainActor
    static func button(in picker: RPSystemBroadcastPickerView) -> UIButton? {
        picker.subviews.lazy.compactMap { $0 as? UIButton }.first
    }

    /// Presses the picker's button as a finger would, which opens the system's sheet. False when
    /// the picker has no button to press.
    @MainActor
    static func press(_ picker: RPSystemBroadcastPickerView) -> Bool {
        guard let button = button(in: picker) else { return false }
        button.sendActions(for: pressEvent)
        return true
    }
}

/// What opens the system's broadcast picker: the picker hosted in the Workspace, or a test's
/// stand-in, which opens no system UI.
@MainActor
protocol MobileBroadcastPickerOpening: AnyObject {
    /// Opens the picker; false when there was nothing to open it with.
    func openPicker() -> Bool
}

extension RPSystemBroadcastPickerView: MobileBroadcastPickerOpening {
    func openPicker() -> Bool {
        MobileBroadcastPicker.press(self)
    }
}

/// The picker, kept unseen in the Workspace's own hierarchy, where Show This iPhone presses it.
///
/// What opens does not hang on the controller around it. On iOS 27 the press hands the preferred
/// extension and the microphone setting to ReplayKit's daemon and asks it for the system's
/// recording view, out of the app's process: the simulator logs `buttonPressed:` and then
/// `openControlCenterSystemRecordingView` from this host inside a presented controller, as in the
/// drawer, though it draws no sheet. A representable, because a picker added to a hosting
/// controller's view straight is a layout SwiftUI warns it does not support.
struct MobileBroadcastPickerHost: UIViewRepresentable {
    let start: MobileBroadcastStart

    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = MobileBroadcastPicker.makeView()
        start.picker = picker
        return picker
    }

    func updateUIView(_ picker: RPSystemBroadcastPickerView, context: Context) {
        start.picker = picker
    }
}
