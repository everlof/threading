import ThreadingPeerTransport
import ThreadingRemoteKit
import SwiftUI
import UIKit
import UserNotifications

enum MobilePushEnvironment {
    static var current: RemoteNotificationEnvironment {
        resolve(Bundle.main.object(forInfoDictionaryKey: "ThreadingAPNSEnvironment") as? String)
    }

    /// Optimization and signing are independent: a local Release install still uses sandbox APNs.
    static func resolve(_ signingEnvironment: String?) -> RemoteNotificationEnvironment {
        switch signingEnvironment {
        case "development": return .sandbox
        case "production": return .production
        default:
#if DEBUG
            return .sandbox
#else
            return .production
#endif
        }
    }
}

enum RemoteNotificationBridge {
    static let eventNotification = Notification.Name("ThreadingRemoteNotificationEvent")
    static let retractionNotification = Notification.Name(
        "ThreadingRemoteNotificationRetraction"
    )
    static let deviceTokenNotification = Notification.Name("ThreadingRemotePushToken")

    static func received(_ event: RemoteNotificationEventDTO, connectionID: String) {
        NotificationCenter.default.post(
            name: eventNotification,
            object: event,
            userInfo: ["connectionID": connectionID]
        )
    }

    static func received(
        _ retraction: RemoteNotificationRetractionDTO,
        connectionID: String
    ) {
        NotificationCenter.default.post(
            name: retractionNotification,
            object: retraction,
            userInfo: ["connectionID": connectionID]
        )
    }

}

/// Decodes both forms the iPhone can receive: the APNs payload nests the authenticated event
/// under `event`, while the live Remote Access socket delivers the event object itself.
///
/// Keeping this UIKit-free seam internal lets the iOS test bundle exercise the exact production
/// decoder without constructing private `UNNotification` implementation objects.
enum RemoteNotificationPayloadDecoder {
    static func event(from userInfo: [AnyHashable: Any]) -> RemoteNotificationEventDTO? {
        let source: Any
        if let nested = userInfo["event"] {
            source = nested
        } else {
            source = userInfo
        }
        guard JSONSerialization.isValidJSONObject(source),
              let data = try? JSONSerialization.data(withJSONObject: source) else {
            return nil
        }
        guard let event = try? JSONDecoder().decode(RemoteNotificationEventDTO.self, from: data),
              RemoteNotificationPayloadValidation.accepts(event) else { return nil }
        return event
    }


    static func retraction(
        from userInfo: [AnyHashable: Any]
    ) -> RemoteNotificationRetractionDTO? {
        let source = userInfo["retraction"] ?? userInfo
        guard JSONSerialization.isValidJSONObject(source),
              let data = try? JSONSerialization.data(withJSONObject: source),
              let retraction = try? JSONDecoder().decode(
                  RemoteNotificationRetractionDTO.self,
                  from: data
              ),
              RemoteNotificationPayloadValidation.accepts(retraction) else { return nil }
        return retraction
    }
}

/// Structural validation shared by APNs and the authenticated live socket. Codable proves only
/// that fields have the expected Swift types; it does not enforce the bounds or discriminators
/// that make those fields safe routing input.
enum RemoteNotificationPayloadValidation {
    private static let maximumIdentifierBytes = 128
    private static let maximumDestinationIdentifierBytes = 512
    private static let maximumTitleBytes = 160
    private static let maximumBodyBytes = 1_500
    private static let maximumLocalizationArguments = 8

    static func accepts(_ event: RemoteNotificationEventDTO) -> Bool {
        event.type == "notification"
            && machineToken(event.id, maximumBytes: maximumIdentifierBytes)
            && machineToken(event.hostID, maximumBytes: maximumIdentifierBytes)
            && machineToken(event.sessionID, maximumBytes: maximumIdentifierBytes)
            && safeText(event.title, maximumBytes: maximumTitleBytes)
            && safeText(event.body, maximumBytes: maximumBodyBytes)
            && event.createdAt.isFinite
            && accepts(event.titleLocalization)
            && accepts(event.bodyLocalization)
            && accepts(event.destination)
    }

    static func accepts(_ retraction: RemoteNotificationRetractionDTO) -> Bool {
        retraction.type == "notificationRetraction"
            && retraction.kind.supportsRetraction
            && machineToken(retraction.hostID, maximumBytes: maximumIdentifierBytes)
            && machineToken(retraction.sessionID, maximumBytes: maximumIdentifierBytes)
            && machineToken(retraction.eventID, maximumBytes: maximumIdentifierBytes)
    }

    private static func accepts(_ localization: RemoteLocalizedTextDTO?) -> Bool {
        guard let localization else { return true }
        return safeText(localization.key, maximumBytes: maximumTitleBytes)
            && localization.arguments.count <= maximumLocalizationArguments
            && localization.arguments.allSatisfy {
                safeText($0, maximumBytes: maximumTitleBytes)
            }
    }

    private static func accepts(_ destination: RemoteNotificationDestinationDTO) -> Bool {
        guard destination.isValid else { return false }
        return [
            destination.attachmentID,
            destination.browserTabID,
            destination.extensionIdentifier,
            destination.extensionPanelID,
        ].compactMap { $0 }.allSatisfy {
            machineToken($0, maximumBytes: maximumDestinationIdentifierBytes)
        }
    }

    private static func machineToken(_ value: String, maximumBytes: Int) -> Bool {
        !value.isEmpty
            && value.utf8.count <= maximumBytes
            && value.unicodeScalars.allSatisfy { scalar in
                switch scalar.value {
                case 45, 46, 48...58, 65...90, 95, 97...122: return true
                default: return false
                }
            }
    }

    private static func safeText(_ value: String, maximumBytes: Int) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && value.utf8.count <= maximumBytes
            && !value.unicodeScalars.contains {
                CharacterSet.controlCharacters.contains($0)
            }
    }
}

/// A retraction is also a short-lived tombstone. Live socket callbacks and notification-center
/// writes are asynchronous, so removal alone cannot prevent an older event arriving a moment
/// later from recreating the alert.
struct RemoteNotificationRetractionTombstones {
    private struct Key: Hashable {
        let hostID: String
        let sessionID: String
        let eventID: String
        let kind: RemoteNotificationKind
    }

    static let maximumEntries = 256
    static let lifetime: TimeInterval = 24 * 60 * 60

    private var expirations: [Key: Date] = [:]

    var count: Int { expirations.count }

    mutating func insert(
        _ retraction: RemoteNotificationRetractionDTO,
        now: Date = Date()
    ) {
        prune(now: now)
        let key = Key(
            hostID: retraction.hostID,
            sessionID: retraction.sessionID,
            eventID: retraction.eventID,
            kind: retraction.kind
        )
        if expirations[key] == nil, expirations.count >= Self.maximumEntries,
           let oldest = expirations.min(by: { $0.value < $1.value })?.key {
            expirations[oldest] = nil
        }
        expirations[key] = now.addingTimeInterval(Self.lifetime)
    }

    mutating func contains(
        _ event: RemoteNotificationEventDTO,
        now: Date = Date()
    ) -> Bool {
        prune(now: now)
        return expirations[Key(
            hostID: event.hostID,
            sessionID: event.sessionID,
            eventID: event.id,
            kind: event.kind
        )] != nil
    }

    private mutating func prune(now: Date) {
        expirations = expirations.filter { $0.value > now }
    }
}

enum RemoteNotificationRemovalPolicy {
    static func matches(
        _ event: RemoteNotificationEventDTO,
        retraction: RemoteNotificationRetractionDTO
    ) -> Bool {
        event.hostID == retraction.hostID
            && event.sessionID == retraction.sessionID
            && event.id == retraction.eventID
            && event.kind == retraction.kind
    }

    static func matchesSession(
        _ event: RemoteNotificationEventDTO,
        hostID: String,
        sessionID: String
    ) -> Bool {
        // A chat's own state alerts. A Mirror invite is retractable too, but its session slot
        // names a mirror, never a chat, so opening a chat has nothing of its to clear.
        let lifecycle = event.kind.lifecycle
        return event.hostID == hostID && event.sessionID == sessionID
            && (lifecycle == .completedTurn || lifecycle == .responseRequest)
    }

    /// A workroom alert for one question; its session slot is the question's id.
    static func matchesWorkroomQuestion(_ event: RemoteNotificationEventDTO, questionID: String) -> Bool {
        event.kind == .workroom && event.sessionID.lowercased() == questionID.lowercased()
    }

    /// What one paired record was sent. A Mac can be paired twice — as its owner and through a
    /// workroom membership — and each record registers its own kinds: the membership the
    /// workroom's alone, the owner the rest and the workroom messages written to them.
    static func matchesRecord(_ event: RemoteNotificationEventDTO, host: PairedRemoteHost) -> Bool {
        guard event.hostID == (host.hostID ?? host.id) else { return false }
        if host.isWorkroomParticipant { return event.kind == .workroom }
        return event.kind != .workroom || host.isOwnerDevice
    }

    static func matchesApplicationActivation(_ event: RemoteNotificationEventDTO) -> Bool {
        event.kind == .turnCompleted
    }
}

/// Whether a failed hosted push refresh should leave the Mac's existing push binding in place.
///
/// The phone refreshes its hosted APNs recipient before it registers notification preferences
/// with a Mac, and a failure there used to make that registration Live-only: a service outage
/// replaced a working push target with none. Asking the Mac to keep the old binding is right
/// only while nothing says the binding is dead — a network fault, a timeout, a rate limit or a
/// server error. A missing or expired device credential, a request the service refused, or an
/// endpoint that is not valid is a standing answer; keeping the binding then would report push
/// delivery the phone can no longer refresh.
enum HostedPushRefreshFailurePolicy {
    static func preservesExistingRegistration(after error: Error) -> Bool {
        if error is URLError || error is CancellationError { return true }
        guard let failure = error as? PeerControlPlaneError else { return false }
        switch failure {
        case .transport, .invalidResponse, .responseTooLarge:
            return true
        case .rejected(let status, _):
            return retryableStatuses.contains(status) || (500...599).contains(status)
        case .invalidEndpoint, .invalidRequest, .invalidCredential:
            return false
        }
    }

    /// Request Timeout, Too Early and Too Many Requests: the service asked to be tried again.
    private static let retryableStatuses: Set<Int> = [408, 425, 429]
}

/// Live delivery and APNs must make the same foreground decision or one transport can show a
/// banner that the other suppresses. Only a milestone explicitly requested from an agent is
/// worth interrupting while the app itself is already on screen; ordinary state changes already
/// have an in-app representation.
enum RemoteNotificationPresentationPolicy {
    static func presentsInForeground(_ kind: RemoteNotificationKind) -> Bool {
        // A Face ID approval lives two minutes; it has to reach whoever is looking at the app.
        // A workroom question is addressed to this person, who may be reading another one.
        kind == .agentMessage || kind == .secretApproval || kind == .workroom
    }
}

@main
@MainActor
final class ThreadingMobileAppDelegate: NSObject, UIApplicationDelegate,
    UNUserNotificationCenterDelegate {

    private let continuity: MobileSessionContinuityStore
    private let keyboards: MobileTerminalKeyboardStore
    private let model: RemoteAppModel
    private let notifications: RemoteNotificationManager

    override init() {
        SentryDiagnostics.startIfEnabled()
        let continuity: MobileSessionContinuityStore
#if DEBUG
        if MobileTerminalWireFixtureConfiguration.current != nil,
           let defaults = UserDefaults(suiteName: "codes.threading.mobile.terminal-wire-fixture") {
            // Simulator fixture drafts and viewport positions must not replace the developer's
            // ordinary app continuity. The isolated suite is disposable on every lab launch.
            defaults.removePersistentDomain(forName: "codes.threading.mobile.terminal-wire-fixture")
            continuity = MobileSessionContinuityStore(defaults: defaults)
        } else {
            continuity = MobileSessionContinuityStore()
        }
#else
        continuity = MobileSessionContinuityStore()
#endif
        self.continuity = continuity
        keyboards = MobileTerminalKeyboardStore()
        model = RemoteAppModel(continuity: continuity)
        notifications = RemoteNotificationManager()
        super.init()
        if NSClassFromString("XCTestCase") == nil, !model.isDemo, !model.isEphemeralTerminalWireFixture {
            model.installUsageGlancePublisher(MobileUsageGlancePublisher())
        }
        notifications.routePlanner = { [weak model] host in
            await model?.registrationRoutes(for: host)
        }
        notifications.hostedRoutePreparer = { [weak model] host in
            await model?.hostedRegistrationRoute(for: host)
        }
        model.notificationWithdrawal = { [weak notifications] host, origin in
            await notifications?.withdrawRegistration(for: host, reason: origin.rawValue)
        }
        // Mirror's Live Activity **End** may launch the app in the background just to run.
        _ = model.mirror
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [
            UIApplication.LaunchOptionsKey: Any
        ]? = nil
    ) -> Bool {
#if DEBUG
        // Catalogue captures exercise the shipping view tree, but motion makes two otherwise
        // identical frames differ forever. Disable UIKit animation before the root controller is
        // built; the capture coordinator still waits for asynchronous fixture data and several
        // identical rendered frames before accepting an image.
        if MobileUIEvidenceCapture.isRequested {
            UIView.setAnimationsEnabled(false)
        }
#endif
        MobileDiagnostics.record(.appLaunched, fields: [
            .protocolVersion: String(RemoteProtocol.current),
            .minimumProtocolVersion: String(RemoteProtocol.minimumSupported),
        ])
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: "THREADING_PERMISSION",
                actions: [],
                intentIdentifiers: [],
                options: [.customDismissAction]
            ),
            UNNotificationCategory(
                identifier: "THREADING_SESSION",
                actions: [],
                intentIdentifiers: [],
                options: []
            ),
        ])
        return true
    }

    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        Task { @MainActor [model] in
            guard model.needsHostStorageRecovery else { return }
            await model.refresh(reason: .foreground)
        }
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        guard let retraction = RemoteNotificationPayloadDecoder.retraction(from: userInfo) else {
            completionHandler(.noData)
            return
        }
        Task { @MainActor [notifications] in
            let processed = await notifications.receiveRetraction(retraction, transport: "apns")
            completionHandler(processed ? .newData : .noData)
        }
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(
            name: "Threading",
            sessionRole: connectingSceneSession.role
        )
        configuration.delegateClass = ThreadingMobileSceneDelegate.self
        return configuration
    }

    /// Hands a delivered URL to the model, answering whether it was one of ours.
    @discardableResult
    func open(_ url: URL) -> Bool {
        model.open(url)
    }

    func makeRootViewController() -> UIViewController {
#if DEBUG
        if ProcessInfo.processInfo.environment[MobileDemoScene.environmentKey]?
            .hasPrefix("conversation") == true {
            let connection = RemoteSessionConnection.demoConversation()
            let theme = RemoteThemePalette(connection.theme ?? model.me?.theme)
            let controller = RemoteConversationViewController(
                connection: connection,
                model: model,
                continuity: continuity,
                notifications: notifications,
                inheritedTheme: theme
            )
            let rootController: UIViewController = if connection.runPlan != nil {
                // Plan evidence must include the same SwiftUI disclosure that wraps the
                // shipping UIKit conversation. This small fixture host preserves the direct
                // conversation controller and its real navigation title underneath it.
                DemoConversationRunPlanHostController(
                    connection: connection,
                    conversation: controller,
                    theme: theme
                )
            } else {
                controller
            }
            rootController.title = connection.mirroredCaption
            let navigationController = UINavigationController(rootViewController: rootController)
            configure(navigationController, theme: theme)
            return navigationController
        }
#endif
        let root = ThreadingMobileHostedRoot(
            model: model,
            continuity: continuity,
            keyboards: keyboards,
            notifications: notifications
        )
        return UIHostingController(rootView: root)
    }

    private func configure(
        _ navigationController: UINavigationController,
        theme: RemoteThemePalette
    ) {
        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = theme.uiGround
        appearance.shadowColor = theme.uiDivider
        appearance.titleTextAttributes = [.foregroundColor: theme.uiLabel]
        navigationController.navigationBar.standardAppearance = appearance
        navigationController.navigationBar.compactAppearance = appearance
        navigationController.navigationBar.scrollEdgeAppearance = appearance
        navigationController.navigationBar.tintColor = theme.uiAccent
        navigationController.overrideUserInterfaceStyle = theme.colorScheme == .light
            ? .light : .dark
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        let pushEnvironment = MobilePushEnvironment.current
        MobileDiagnostics.record(.apnsRegistrationSucceeded, fields: [
            .environment: pushEnvironment.rawValue
        ])
        NotificationCenter.default.post(
            name: RemoteNotificationBridge.deviceTokenNotification,
            object: token
        )
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        MobileDiagnostics.record(
            .apnsRegistrationFailed,
            level: .error,
            fields: [.code: MobileDiagnostics.errorCode(error)]
        )
        NotificationCenter.default.post(
            name: RemoteNotificationBridge.deviceTokenNotification,
            object: ""
        )
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        guard let event = RemoteNotificationPayloadDecoder.event(
            from: notification.request.content.userInfo
        ) else {
            return []
        }
        let suppressionReason = await MainActor.run {
            notifications.apnsSuppressionReason(for: event)
        }
        if let suppressionReason {
            await MainActor.run {
                MobileDiagnostics.record(.notificationSuppressed, fields: [
                    .trace: event.id,
                    .reason: suppressionReason,
                ])
            }
            return []
        }
        return [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        guard let event = RemoteNotificationPayloadDecoder.event(
            from: response.notification.request.content.userInfo
        ) else {
            completionHandler()
            return
        }

        // Finish UserNotifications' callback on the queue that invoked us. The async delegate
        // bridge may resume on a cooperative executor; on iOS 26 UIKit then tries to update its
        // scene-restoration archive from that executor and aborts. Navigation belongs to the
        // main actor, but it does not need to hold the notification callback open.
        completionHandler()
        Task { @MainActor [weak self] in
            self?.openNotification(event, origin: .notificationCenter)
        }
    }

    func openNotification(
        from response: UNNotificationResponse,
        origin: RemoteNotificationOpenOrigin
    ) {
        guard let event = RemoteNotificationPayloadDecoder.event(
            from: response.notification.request.content.userInfo
        ) else {
            return
        }
        openNotification(event, origin: origin)
    }

    private func openNotification(
        _ event: RemoteNotificationEventDTO,
        origin: RemoteNotificationOpenOrigin
    ) {
        // Not a chat: a Face ID approval opens Face ID Approvals for the Mac that sent it, and a
        // Mirror invite opens the stage.
        let opened = switch event.kind {
        case .secretApproval: model.openSecretApprovalFromNotification(event)
        case .mirrorInvite: model.openMirrorFromNotification(event)
        case .workroom: model.openWorkroomFromNotification(event)
        default: model.openSessionFromNotification(event, origin: origin)
        }
        guard opened else { return }
        MobileDiagnostics.record(.notificationOpened, fields: [
            .trace: event.id,
            .kind: event.kind.rawValue,
            .transport: "apns",
        ])
    }

}

#if DEBUG
/// Fixture-only containment for the plan states photographed from the direct UIKit demo route.
private final class DemoConversationRunPlanHostController: UIViewController {
    private let conversation: RemoteConversationViewController
    private let disclosure: UIHostingController<AnyView>
    private let theme: RemoteThemePalette

    var evidenceShowsRunPlan: Bool {
        isViewLoaded && disclosure.view.window != nil && disclosure.view.bounds.height > 0
    }

    init(
        connection: RemoteSessionConnection,
        conversation: RemoteConversationViewController,
        theme: RemoteThemePalette
    ) {
        self.conversation = conversation
        self.theme = theme
        disclosure = UIHostingController(rootView: AnyView(
            MobileRunPlanDisclosure(connection: connection).mobileTheme(theme)
        ))
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.uiGround

        addChild(disclosure)
        addChild(conversation)
        disclosure.view.translatesAutoresizingMaskIntoConstraints = false
        conversation.view.translatesAutoresizingMaskIntoConstraints = false
        disclosure.view.backgroundColor = .clear
        view.addSubview(disclosure.view)
        view.addSubview(conversation.view)
        NSLayoutConstraint.activate([
            disclosure.view.topAnchor.constraint(equalTo: view.topAnchor),
            disclosure.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            disclosure.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            conversation.view.topAnchor.constraint(equalTo: disclosure.view.bottomAnchor),
            conversation.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            conversation.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            conversation.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        disclosure.didMove(toParent: self)
        conversation.didMove(toParent: self)
    }
}
#endif

@MainActor
final class ThreadingMobileSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene,
              let appDelegate = UIApplication.shared.delegate as? ThreadingMobileAppDelegate
        else { return }
        if let response = connectionOptions.notificationResponse {
            // Admit the deep link before the root starts its catalogue refresh. Otherwise that
            // refresh can restore the previous chat and the notification then pushes its target
            // on top, constructing two detail controllers for one scene connection.
            appDelegate.openNotification(from: response, origin: .connectingScene)
        }
        open(connectionOptions.urlContexts)
        for activity in connectionOptions.userActivities { open(activity) }
        // A touch anywhere in the app tells Mirror the phone is in use.
        let window = MobileInteractionWindow(windowScene: windowScene)
        window.rootViewController = appDelegate.makeRootViewController()
        self.window = window
        MobileInteractionMonitor.shared.track(window)
        window.makeKeyAndVisible()
#if DEBUG
        MobileUIEvidenceCapture.startIfRequested(in: window)
#endif
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        open(URLContexts)
    }

    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        open(userActivity)
    }

    private func open(_ activity: NSUserActivity) {
        guard activity.activityType == NSUserActivityTypeBrowsingWeb,
              let url = activity.webpageURL,
              let delegate = UIApplication.shared.delegate as? ThreadingMobileAppDelegate else { return }
        _ = delegate.open(url)
    }

    /// Where a tapped `threading://` invitation arrives.
    ///
    /// SwiftUI's `onOpenURL` never fires in this app: the scene is UIKit's and the SwiftUI tree
    /// lives inside a hosting controller rather than in a `WindowGroup`, so the modifier has no
    /// scene to observe. This is that delivery point, and it covers the cold launch too, where
    /// the URL arrives with the scene's connection options rather than through the callback.
    private func open(_ contexts: Set<UIOpenURLContext>) {
        guard !contexts.isEmpty,
              let appDelegate = UIApplication.shared.delegate as? ThreadingMobileAppDelegate
        else { return }
        for context in contexts where appDelegate.open(context.url) {
            return
        }
    }
}

#if DEBUG
extension Notification.Name {
    static let mobileUIEvidenceFocusRequested = Notification.Name(
        "ThreadingMobileUIEvidenceFocusRequested"
    )
    static let mobileUIEvidenceDismissRequested = Notification.Name(
        "ThreadingMobileUIEvidenceDismissRequested"
    )
}

/// Captures deterministic, app-only simulator evidence for the browsable iOS catalogue.
///
/// The host script never guesses that a launch is ready. This coordinator renders the real key
/// window repeatedly and publishes its marker only after the pixels have remained identical over
/// several layout cycles. Output stays inside the app's temporary container; the host resolves
/// that exact container through `simctl` and copies only the named run.
@MainActor
private enum MobileUIEvidenceCapture {
    private enum Environment {
        static let run = "THREADING_MOBILE_UI_EVIDENCE_RUN"
        static let identifier = "THREADING_MOBILE_UI_EVIDENCE_ID"
        static let demo = MobileDemoScene.environmentKey
        static let keyboardState = "THREADING_MOBILE_UI_EVIDENCE_KEYBOARD_STATE"
        static let captureMode = "THREADING_MOBILE_UI_EVIDENCE_CAPTURE_MODE"
        static let keyboardLayout = "THREADING_MOBILE_UI_EVIDENCE_KEYBOARD_LAYOUT"
        static let hostInteraction = "THREADING_MOBILE_UI_EVIDENCE_HOST_INTERACTION"
    }

    private enum Contract {
        static let schemaVersion = 1
        static let kind = "threading-mobile-ui-evidence"
        static let directoryName = "threading-ui-evidence"
        static let maximumSegmentLength = 96
        static let sampleInterval = Duration.milliseconds(200)
        static let maximumSamples = 75
        // Observe the fixture for more than one ordinary caret-blink interval before accepting
        // it, then require the same pixels twice. Requiring four identical samples made a focused
        // text field impossible to capture: its UIKit-owned caret is expected to blink forever,
        // even with application animation disabled. Two adjacent frames still prove the view has
        // stopped laying itself out, while the minimum observation window prevents an empty
        // launch frame from winning early.
        static let minimumSamples = 8
        static let stableSamplesRequired = 2
        static let minimumPNGBytes = 8_000
    }

    private struct Request {
        let run: String
        let identifier: String
        let demo: String
        let keyboardState: KeyboardState?
        let captureMode: CaptureMode
        let keyboardLayout: KeyboardLayoutContract
        let waitsForHostInteraction: Bool

        static func current() -> Request? {
            let environment = ProcessInfo.processInfo.environment
            guard let run = safeSegment(environment[Environment.run]),
                  let identifier = safeSegment(environment[Environment.identifier]) else {
                return nil
            }
            return Request(
                run: run,
                identifier: identifier,
                demo: environment[Environment.demo] ?? "standard",
                keyboardState: environment[Environment.keyboardState]
                    .flatMap(KeyboardState.init(rawValue:)),
                captureMode: environment[Environment.captureMode]
                    .flatMap(CaptureMode.init(rawValue:)) ?? .app,
                keyboardLayout: environment[Environment.keyboardLayout]
                    .flatMap(KeyboardLayoutContract.init(rawValue:)) ?? .frame,
                waitsForHostInteraction: environment[Environment.hostInteraction] == "semantic-tap"
            )
        }

        private static func safeSegment(_ value: String?) -> String? {
            guard let value, !value.isEmpty, value.count <= Contract.maximumSegmentLength,
                  value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
            else { return nil }
            return value
        }
    }

    private struct Marker: Encodable {
        let schemaVersion: Int
        let kind: String
        let identifier: String
        let demo: String
        let image: String
        let pointWidth: Double
        let pointHeight: Double
        let pixelWidth: Int
        let pixelHeight: Int
        let sampleCount: Int
        let stabilized: Bool
        let keyboardState: String?
        let checks: [String: Bool]
    }

    /// A semantic keyboard state from the evidence manifest. The capture coordinator drives the
    /// real first editable control instead of asking each fixture to grow its own timer and focus
    /// implementation.
    private enum KeyboardState: String {
        case closed
        case open
        case dismissedAfterOpen = "dismissed-after-open"
    }

    /// App and stable-display captures prove static app pixels before publishing their marker.
    /// Plain display captures are reserved for OS-owned animated pixels such as the software
    /// keyboard, whose caret and suggestion views cannot satisfy an app-window comparison.
    private enum CaptureMode: String {
        case app
        case display
        case stableDisplay = "stable-display"
    }

    /// Fixed composers recover their whole frame. A platform Form editor can retain a different
    /// private text-container width after focus while its visible row remains correctly anchored.
    private enum KeyboardLayoutContract: String {
        case frame
        case origin
    }

    static var isRequested: Bool { Request.current() != nil }

    static func startIfRequested(in window: UIWindow) {
        guard let request = Request.current() else { return }
        Task { @MainActor in
            await capture(request, window: window)
        }
    }

    private static func capture(_ request: Request, window: UIWindow) async {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(Contract.directoryName, isDirectory: true)
            .appendingPathComponent(request.run, isDirectory: true)
        let imageURL = directory.appendingPathComponent("\(request.identifier).png")
        let markerURL = directory.appendingPathComponent("\(request.identifier).json")

        do {
            guard try await prepareOutputDirectory(
                directory,
                imageURL: imageURL,
                markerURL: markerURL
            ) else {
                return
            }

            var evidenceChecks = try await prepareKeyboard(
                request.keyboardState,
                layoutContract: request.keyboardLayout,
                in: window
            )
            if request.waitsForHostInteraction {
                let readyURL = directory.appendingPathComponent(
                    "\(request.identifier).interaction-ready"
                )
                let preparedURL = directory.appendingPathComponent(
                    "\(request.identifier).interaction-prepared"
                )
                try Data().write(to: readyURL, options: .atomic)
                guard await waitForMarker(preparedURL, attempts: 400) else {
                    throw EvidenceError.hostInteractionTimedOut
                }
                evidenceChecks["hostInteractionPrepared"] = true
            }

            if request.identifier == "theme-system-shader-dashboard" {
                let ready = await waitUntil({
                    themeSurfaces(in: window).contains {
                        $0.hasPreparedPipeline && !$0.isHidden && $0.completedFrameCount > 0
                    }
                }, attempts: 400)
                guard ready else { throw EvidenceError.themeSurfaceDidNotDraw }
            }
            let last: Data
            let sampleCount: Int
            let stabilized: Bool
            if request.captureMode == .display {
                // The host captures the complete Simulator display after this marker appears.
                // By this point the keyboard contract above has proved readiness, so waiting for
                // the blinking UIKit caret to become pixel-identical would only add fragility.
                try await Task.sleep(for: .milliseconds(200))
                window.layoutIfNeeded()
                last = try png(of: window)
                sampleCount = 1
                stabilized = true
            } else {
                var previous: Data?
                var latest: Data?
                var stableCount = 0
                var samples = 0
                var reachedStability = false

                while samples < Contract.maximumSamples, !Task.isCancelled {
                    try await Task.sleep(for: Contract.sampleInterval)
                    window.layoutIfNeeded()
                    let data = try png(of: window)
                    samples += 1
                    latest = data

                    if data == previous {
                        stableCount += 1
                    } else {
                        stableCount = 1
                        previous = data
                    }
                    if samples >= Contract.minimumSamples,
                       stableCount >= Contract.stableSamplesRequired {
                        reachedStability = true
                        break
                    }
                }
                guard let latest else { return }
                last = latest
                sampleCount = samples
                stabilized = reachedStability
            }

            if request.demo == MobileDemoFixture.conversationRunPlan.rawValue
                || request.demo == MobileDemoFixture.conversationRunPlanExpanded.rawValue {
                let host = (window.rootViewController as? UINavigationController)?
                    .topViewController as? DemoConversationRunPlanHostController
                evidenceChecks["runPlanVisible"] = host?.evidenceShowsRunPlan == true
                if request.demo == MobileDemoFixture.conversationRunPlanExpanded.rawValue {
                    evidenceChecks["runPlanExpanded"] = hasPresentedController(
                        window.rootViewController
                    )
                }
            }

            if request.identifier == "theme-system-shader-dashboard" {
                let surfaces = themeSurfaces(in: window)
                evidenceChecks["shaderSourceLoaded"] = MobileThemeAssets.shared.surfaceSource != nil
                evidenceChecks["shaderMounted"] = !surfaces.isEmpty
                evidenceChecks["shaderPrepared"] = surfaces.contains { $0.hasPreparedPipeline }
                evidenceChecks["shaderVisible"] = surfaces.contains { !$0.isHidden && !$0.bounds.isEmpty }
                evidenceChecks["shaderDrew"] = surfaces.contains { $0.completedFrameCount > 0 }
                evidenceChecks["shaderWithinBudget"] = surfaces.allSatisfy { !$0.exceedsFrameBudget }
            }
            try last.write(to: imageURL, options: .atomic)
            let scale = window.screen.scale
            let marker = Marker(
                schemaVersion: Contract.schemaVersion,
                kind: Contract.kind,
                identifier: request.identifier,
                demo: request.demo,
                image: imageURL.lastPathComponent,
                pointWidth: window.bounds.width,
                pointHeight: window.bounds.height,
                pixelWidth: Int((window.bounds.width * scale).rounded()),
                pixelHeight: Int((window.bounds.height * scale).rounded()),
                sampleCount: sampleCount,
                stabilized: stabilized,
                keyboardState: request.keyboardState?.rawValue,
                checks: evidenceChecks
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(marker).write(to: markerURL, options: .atomic)
        } catch {
            // Absence of the marker is the failure contract. The host retains stdout/stderr and
            // reports the exact fixture whose app-owned capture did not complete.
            let failureURL = directory.appendingPathComponent(
                "\(request.identifier).failure.txt"
            )
            try? "UI evidence failed: \(String(reflecting: error))\n".write(
                to: failureURL,
                atomically: true,
                encoding: .utf8
            )
            return
        }
    }

    private static func themeSurfaces(in window: UIWindow) -> [MobileThemeMetalSurface] {
        var pending: [UIView] = [window]
        var surfaces: [MobileThemeMetalSurface] = []
        var visited = 0
        while let view = pending.popLast(), visited < 4_096 {
            visited += 1
            if let surface = view as? MobileThemeMetalSurface { surfaces.append(surface) }
            pending.append(contentsOf: view.subviews)
        }
        return surfaces
    }

    private static func hasPresentedController(_ controller: UIViewController?) -> Bool {
        guard let controller else { return false }
        if controller.presentedViewController != nil { return true }
        return controller.children.contains(where: hasPresentedController)
    }

    private static func prepareKeyboard(
        _ state: KeyboardState?,
        layoutContract: KeyboardLayoutContract,
        in window: UIWindow
    ) async throws -> [String: Bool] {
        guard let state else { return [:] }
        let keyboard = KeyboardVisibilityObserver(window: window)

        // SwiftUI may still be mounting its platform text control when the scene becomes key.
        // Poll the shipping hierarchy rather than sleeping for a device-dependent magic delay.
        guard let editor = await waitForEditableControl(in: window) else {
            throw EvidenceError.editableControlMissing(editableHierarchy(in: window))
        }

        if let responder = firstResponder(in: window) {
            _ = responder.resignFirstResponder()
            window.endEditing(true)
            _ = await waitUntil { firstResponder(in: window) == nil }
        }
        let baselineFrame = await stableFrame(of: editor, in: window)
        let baselineSafeArea = window.safeAreaInsets

        if state == .closed {
            return [
                "keyboardHidden": firstResponder(in: window) == nil,
                "noFirstResponder": firstResponder(in: window) == nil,
            ]
        }

        var didFocusThroughView = false
        for _ in 0..<10 where !didFocusThroughView {
            NotificationCenter.default.post(
                name: .mobileUIEvidenceFocusRequested,
                object: window
            )
            didFocusThroughView = await waitUntil({ editor.isFirstResponder }, attempts: 2)
        }
        if !didFocusThroughView {
            // UIKit-owned editors (the native conversation and SwiftTerm) do not need a SwiftUI
            // focus binding. Focus them directly after giving a SwiftUI host one bounded chance
            // to handle the semantic request.
            if let field = editor as? UITextField {
                field.isEnabled = true
                field.isUserInteractionEnabled = true
            }
            guard editor.becomeFirstResponder() else {
                throw EvidenceError.editorRejectedFocus
            }
            editor.reloadInputViews()
        }
        guard await waitUntil({ keyboard.isVisible }) else {
            throw EvidenceError.keyboardDidNotShow
        }
        window.layoutIfNeeded()

        var checks = [
            "editorFocused": editor.isFirstResponder,
            "keyboardShown": keyboard.isVisible,
            "keyboardShownOnce": keyboard.didShow,
        ]
        if state == .open {
            return checks
        }

        NotificationCenter.default.post(
            name: .mobileUIEvidenceDismissRequested,
            object: window
        )
        // Let SwiftUI commit FocusState=false before touching UIKit. Resigning the platform
        // editor in the same synchronous turn leaves SwiftUI's previous `true` transaction as
        // the winner on complex containers such as Form, which immediately reopens the keyboard.
        // `endEditing` remains a bounded fallback for UIKit-owned editors with no FocusState.
        if !(await waitUntil({ firstResponder(in: window) == nil }, attempts: 20)) {
            window.endEditing(true)
        }
        guard await waitUntil({ !keyboard.isVisible }) else {
            throw EvidenceError.keyboardDidNotHide
        }
        guard await waitUntil({ firstResponder(in: window) == nil }) else {
            throw EvidenceError.editorKeptFocus
        }
        // Keyboard animations and a SwiftUI Form's scroll transaction do not necessarily finish
        // in the same frame. Poll the actual pre-keyboard geometry instead of baking an animation
        // duration into the evidence contract.
        let editorLayoutRestored = await waitUntil({
            window.layoutIfNeeded()
            let frame = editor.convert(editor.bounds, to: window)
            switch layoutContract {
            case .frame:
                return approximatelyEqual(frame, baselineFrame)
            case .origin:
                return approximatelyEqual(frame.origin, baselineFrame.origin)
            }
        }, attempts: 40)
        let safeAreaRestored = await waitUntil({
            window.layoutIfNeeded()
            return approximatelyEqual(window.safeAreaInsets, baselineSafeArea)
        }, attempts: 40)
        checks["keyboardHidden"] = !keyboard.isVisible
        checks["noFirstResponder"] = firstResponder(in: window) == nil
        checks["safeAreaRestored"] = safeAreaRestored
        switch layoutContract {
        case .frame:
            checks["editorFrameRestored"] = editorLayoutRestored
        case .origin:
            checks["editorOriginRestored"] = editorLayoutRestored
        }
        return checks
    }

    private static func waitForEditableControl(in window: UIWindow) async -> UIView? {
        for _ in 0..<100 {
            window.layoutIfNeeded()
            if let editor = editableControl(in: window, window: window) {
                return editor
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    /// SwiftUI may expose the backing editor before a Form has completed its first sizing pass.
    /// Taking that transient frame as the baseline makes ordinary initial layout look like failed
    /// keyboard restoration. Require several unchanged layout cycles before focus changes state.
    private static func stableFrame(of view: UIView, in window: UIWindow) async -> CGRect {
        var previous: CGRect?
        var latest = view.convert(view.bounds, to: window)
        var stableCount = 0
        for sample in 0..<40 {
            try? await Task.sleep(for: .milliseconds(50))
            window.layoutIfNeeded()
            latest = view.convert(view.bounds, to: window)
            if let previous, approximatelyEqual(latest, previous) {
                stableCount += 1
            } else {
                stableCount = 1
            }
            previous = latest
            if sample >= 3, stableCount >= 3 { break }
        }
        return latest
    }

    private static func editableControl(in view: UIView, window: UIWindow) -> UIView? {
        // A SwiftUI platform host may have zero bounds while a hosted UIKit control has a real,
        // visible frame. Test visibility on the candidate and its ancestors, but never prune a
        // subtree from an intermediate host's empty geometry.
        let visibleFrame = view.convert(view.bounds, to: window)
        let isVisibleCandidate = view.window != nil
            && !visibleFrame.isEmpty
            && visibleFrame.intersects(window.bounds)
            && ancestorsAreVisible(from: view, through: window)
        // SwiftUI owns focus outside this backing field. The coordinator asks the shipping view's
        // FocusState to activate it before falling back to direct UIKit focus.
        if isVisibleCandidate, let field = view as? UITextField {
            return field
        }
        if isVisibleCandidate, let textView = view as? UITextView,
           textView.isEditable, textView.isUserInteractionEnabled {
            return textView
        }
        if isVisibleCandidate,
           view.accessibilityLabel == MobileL10n.string("Remote terminal"),
           view.canBecomeFirstResponder {
            return view
        }
        for subview in view.subviews.reversed() {
            if let match = editableControl(in: subview, window: window) { return match }
        }
        return nil
    }

    private static func ancestorsAreVisible(from view: UIView, through window: UIWindow) -> Bool {
        var candidate: UIView? = view
        while let current = candidate {
            if current.isHidden || current.alpha <= 0.01 { return false }
            if current === window { return true }
            candidate = current.superview
        }
        return false
    }

    private static func firstResponder(in view: UIView) -> UIView? {
        if view.isFirstResponder { return view }
        for subview in view.subviews {
            if let responder = firstResponder(in: subview) { return responder }
        }
        return nil
    }

    private static func editableHierarchy(in root: UIView) -> String {
        var matches: [String] = []
        func visit(_ view: UIView) {
            let name = NSStringFromClass(type(of: view))
            if name.localizedCaseInsensitiveContains("text")
                || name.localizedCaseInsensitiveContains("field")
                || name.localizedCaseInsensitiveContains("input") {
                let frame = view.convert(view.bounds, to: root)
                matches.append(
                    "\(name) frame=\(frame.debugDescription) hidden=\(view.isHidden) "
                        + "alpha=\(view.alpha) window=\(view.window != nil)"
                )
            }
            view.subviews.forEach(visit)
        }
        visit(root)
        return matches.prefix(30).joined(separator: " | ")
    }

    private nonisolated static func waitForMarker(_ url: URL, attempts: Int) async -> Bool {
        await Task.detached(priority: .utility) {
            for _ in 0..<attempts {
                if FileManager.default.fileExists(atPath: url.path) { return true }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return FileManager.default.fileExists(atPath: url.path)
        }.value
    }

    private nonisolated static func prepareOutputDirectory(
        _ directory: URL,
        imageURL: URL,
        markerURL: URL
    ) async throws -> Bool {
        try await Task.detached(priority: .utility) {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            return !FileManager.default.fileExists(atPath: imageURL.path)
                && !FileManager.default.fileExists(atPath: markerURL.path)
        }.value
    }

    private static func waitUntil(
        _ condition: @MainActor () -> Bool,
        attempts: Int = 100
    ) async -> Bool {
        for _ in 0..<attempts {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    /// UIKit owns the keyboard in a separate window, so an app window's keyboard layout guide is
    /// not a reliable visibility oracle under every SwiftUI hosting arrangement. The lifecycle
    /// notifications are the platform contract: frame changes cover floating/undocked keyboards,
    /// while explicit show/hide events keep the semantic state unambiguous.
    @MainActor
    private final class KeyboardVisibilityObserver: NSObject {
        private(set) var isVisible = false
        private(set) var didShow = false
        private weak var window: UIWindow?

        init(window: UIWindow) {
            self.window = window
            super.init()
            let center = NotificationCenter.default
            center.addObserver(
                self,
                selector: #selector(willShow(_:)),
                name: UIResponder.keyboardWillShowNotification,
                object: nil
            )
            center.addObserver(
                self,
                selector: #selector(willHide(_:)),
                name: UIResponder.keyboardWillHideNotification,
                object: nil
            )
            center.addObserver(
                self,
                selector: #selector(willChangeFrame(_:)),
                name: UIResponder.keyboardWillChangeFrameNotification,
                object: nil
            )
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        @objc private func willShow(_ notification: Notification) {
            isVisible = true
            didShow = true
        }

        @objc private func willHide(_ notification: Notification) {
            isVisible = false
        }

        @objc private func willChangeFrame(_ notification: Notification) {
            guard let window,
                  let value = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey]
                    as? NSValue else { return }
            let frame = window.convert(value.cgRectValue, from: window.screen.coordinateSpace)
            let visible = !window.bounds.intersection(frame).isNull
                && window.bounds.intersection(frame).height > 1
            isVisible = visible
            didShow = didShow || visible
        }
    }

    private static func approximatelyEqual(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) <= 2
            && abs(lhs.minY - rhs.minY) <= 2
            && abs(lhs.width - rhs.width) <= 2
            && abs(lhs.height - rhs.height) <= 2
    }

    private static func approximatelyEqual(_ lhs: CGPoint, _ rhs: CGPoint) -> Bool {
        abs(lhs.x - rhs.x) <= 2 && abs(lhs.y - rhs.y) <= 2
    }

    private static func approximatelyEqual(_ lhs: UIEdgeInsets, _ rhs: UIEdgeInsets) -> Bool {
        abs(lhs.top - rhs.top) <= 1
            && abs(lhs.left - rhs.left) <= 1
            && abs(lhs.bottom - rhs.bottom) <= 1
            && abs(lhs.right - rhs.right) <= 1
    }

    private enum EvidenceError: Error {
        case editableControlMissing(String)
        case editorRejectedFocus
        case keyboardDidNotShow
        case keyboardDidNotHide
        case editorKeptFocus
        case hostInteractionTimedOut
        case themeSurfaceDidNotDraw
    }

    private static func png(of window: UIWindow) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = window.screen.scale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds, format: format)
        let image = renderer.image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let data = image.pngData(), data.count >= Contract.minimumPNGBytes else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }
}
#endif

extension View {
    /// DEBUG evidence asks a shipping editor to traverse its normal SwiftUI focus boundary.
    /// Production builds erase the observers entirely.
    @ViewBuilder
    func mobileUIEvidenceKeyboardFocus(_ focus: FocusState<Bool>.Binding) -> some View {
#if DEBUG
        onReceive(NotificationCenter.default.publisher(
            for: .mobileUIEvidenceFocusRequested
        )) { _ in
            focus.wrappedValue = true
        }
        .onReceive(NotificationCenter.default.publisher(
            for: .mobileUIEvidenceDismissRequested
        )) { _ in
            focus.wrappedValue = false
        }
#else
        self
#endif
    }

    /// A UIKit editor hosted by SwiftUI owns first responder directly, so its evidence seam is a
    /// plain binding rather than a `FocusState` with no SwiftUI focus target to register against.
    @ViewBuilder
    func mobileUIEvidenceKeyboardFocus(_ focus: Binding<Bool>) -> some View {
#if DEBUG
        onReceive(NotificationCenter.default.publisher(
            for: .mobileUIEvidenceFocusRequested
        )) { _ in
            focus.wrappedValue = true
        }
        .onReceive(NotificationCenter.default.publisher(
            for: .mobileUIEvidenceDismissRequested
        )) { _ in
            focus.wrappedValue = false
        }
#else
        self
#endif
    }
}

/// The registration each paired Mac (by connection id) last accepted this launch. One entry per
/// host, replaced rather than accumulated: the Mac holds only the latest registration, so a theme
/// edit and back (sound receipts are part of the signature) must register again.
struct RemoteNotificationRegistrationLedger {
    private var signatures: [String: String] = [:]

    func needsRegistration(_ signature: String, for hostID: String) -> Bool {
        signatures[hostID] != signature
    }

    mutating func record(_ signature: String, for hostID: String) {
        signatures[hostID] = signature
    }

    mutating func reset() {
        signatures.removeAll()
    }
}

/// Serializes notification-registration refreshes while retaining the newest request that
/// arrived during an in-flight refresh. Launch, APNs-token, host and foreground callbacks can
/// all legitimately ask for the same refresh; letting those requests overlap can revoke the
/// hosted registration whose opaque id an older request later writes back to the Mac.
@MainActor
final class RemoteNotificationSyncGate<Value> {

    typealias Operation = @MainActor (Value) async -> Void

    private let operation: Operation
    private var pendingValue: Value?
    private var drainTask: Task<Void, Never>?

    init(operation: @escaping Operation) {
        self.operation = operation
    }

    /// Returns the one task draining this request and any newer value submitted before it ends.
    /// The synchronous enqueue makes tests and callers independent of task scheduling order.
    func request(_ value: Value) -> Task<Void, Never> {
        pendingValue = value
        if let drainTask { return drainTask }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            while let value = self.takePendingValue() {
                await self.operation(value)
            }
            self.drainTask = nil
        }
        drainTask = task
        return task
    }

    private func takePendingValue() -> Value? {
        defer { pendingValue = nil }
        return pendingValue
    }
}

@MainActor
final class RemoteNotificationManager: ObservableObject {

    /// The walk a registration takes to a Mac, in the model's order: the route that answered last
    /// first and the hosted tunnel where a mutation would take it, joined to any refresh in
    /// flight. Set by the app; without it a registration walks the record's own direct order.
    var routePlanner: (@MainActor (PairedRemoteHost) async -> MobileRouteWalkPlan.Plan<RemoteHostConnectionCandidate>?)?
    /// Prepares the hosted tunnel to a Mac when a registration's walk reaches it.
    var hostedRoutePreparer: (@MainActor (PairedRemoteHost) async -> HostedRemoteRoute?)?

    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    /// Whether `authorizationStatus` is iOS's answer yet rather than the launch's placeholder. A
    /// card that offers to turn notifications on waits for it, or it flashes at every launch for
    /// someone who said yes long ago.
    @Published private(set) var hasReadAuthorization = false
    @Published private(set) var deviceToken: String?
    @Published private(set) var deliveryByConnection: [String: RemoteNotificationDelivery] = [:]
    @Published var scenePhase: ScenePhase = .active

    @Published var sharedChatsEnabled: Bool {
        didSet { defaults.set(sharedChatsEnabled, forKey: Keys.sharedChats) }
    }
    @Published var permissionsEnabled: Bool {
        didSet { defaults.set(permissionsEnabled, forKey: Keys.permissions) }
    }
    @Published var agentQuestionsEnabled: Bool {
        didSet { defaults.set(agentQuestionsEnabled, forKey: Keys.agentQuestions) }
    }
    @Published var turnCompletionsEnabled: Bool {
        didSet { defaults.set(turnCompletionsEnabled, forKey: Keys.turnCompletions) }
    }
    @Published var includesResponsePreviews: Bool {
        didSet { defaults.set(includesResponsePreviews, forKey: Keys.responsePreviews) }
    }
    @Published var agentUpdatesEnabled: Bool {
        didSet { defaults.set(agentUpdatesEnabled, forKey: Keys.agentUpdates) }
    }
    @Published var attentionRequestsEnabled: Bool {
        didSet { defaults.set(attentionRequestsEnabled, forKey: Keys.attentionRequests) }
    }
    @Published var secretApprovalsEnabled: Bool {
        didSet { defaults.set(secretApprovalsEnabled, forKey: Keys.secretApprovals) }
    }
    @Published var peoplePresenceEnabled: Bool {
        didSet { defaults.set(peoplePresenceEnabled, forKey: Keys.peoplePresence) }
    }
    @Published var typingIndicatorsEnabled: Bool {
        didSet { defaults.set(typingIndicatorsEnabled, forKey: Keys.typingIndicators) }
    }
    @Published var notificationSoundsEnabled: Bool {
        didSet { defaults.set(notificationSoundsEnabled, forKey: Keys.notificationSounds) }
    }
    @Published var permissionSoundsEnabled: Bool {
        didSet { defaults.set(permissionSoundsEnabled, forKey: Keys.permissionSounds) }
    }
    @Published var questionSoundsEnabled: Bool {
        didSet { defaults.set(questionSoundsEnabled, forKey: Keys.questionSounds) }
    }
    @Published var turnCompletionSoundsEnabled: Bool {
        didSet {
            defaults.set(turnCompletionSoundsEnabled, forKey: Keys.turnCompletionSounds)
        }
    }
    @Published var attentionSoundsEnabled: Bool {
        didSet { defaults.set(attentionSoundsEnabled, forKey: Keys.attentionSounds) }
    }
    @Published var updateSoundsEnabled: Bool {
        didSet { defaults.set(updateSoundsEnabled, forKey: Keys.updateSounds) }
    }
    @Published var sharedChatSoundsEnabled: Bool {
        didSet { defaults.set(sharedChatSoundsEnabled, forKey: Keys.sharedChatSounds) }
    }
    @Published var secretApprovalSoundsEnabled: Bool {
        didSet { defaults.set(secretApprovalSoundsEnabled, forKey: Keys.secretApprovalSounds) }
    }
    /// Linked Workroom news for this person, one switch per kind: questions asked and rooms
    /// opened, messages, rewritten questions, withdrawn questions and closed rooms, reminders.
    /// Registered only with a workroom membership, which reaches nothing else, so each is on by
    /// default; the Mac sends a kind only to the devices that chose it.
    @Published var workroomQuestionsEnabled: Bool {
        didSet { defaults.set(workroomQuestionsEnabled, forKey: Keys.workroomQuestions) }
    }
    @Published var workroomMessagesEnabled: Bool {
        didSet { defaults.set(workroomMessagesEnabled, forKey: Keys.workroomMessages) }
    }
    @Published var workroomChangesEnabled: Bool {
        didSet { defaults.set(workroomChangesEnabled, forKey: Keys.workroomChanges) }
    }
    @Published var workroomClosuresEnabled: Bool {
        didSet { defaults.set(workroomClosuresEnabled, forKey: Keys.workroomClosures) }
    }
    @Published var workroomRemindersEnabled: Bool {
        didSet { defaults.set(workroomRemindersEnabled, forKey: Keys.workroomReminders) }
    }
    /// Sound for the news that waits on the person — questions, messages and reminders. A
    /// rewritten or withdrawn question and a closed room are always quiet.
    @Published var workroomSoundsEnabled: Bool {
        didSet { defaults.set(workroomSoundsEnabled, forKey: Keys.workroomSounds) }
    }

    private let center = UNUserNotificationCenter.current()
    private let defaults: UserDefaults
    private var observers: [NSObjectProtocol] = []
    private var registrations = RemoteNotificationRegistrationLedger()
    private var deliveredEventIDs: [String] = []
    private var retractionTombstones = RemoteNotificationRetractionTombstones()
    private lazy var syncGate = RemoteNotificationSyncGate<[PairedRemoteHost]> {
        [weak self] hosts in
        await self?.performSync(hosts: hosts)
    }

    private enum Keys {
        static let onboardingDeferred = "remoteNotificationsOnboardingDeferred"
        static let sharedChats = "remoteNotificationsSharedChats"
        static let permissions = "remoteNotificationsPermissions"
        static let agentQuestions = "remoteNotificationsAgentQuestions"
        static let turnCompletions = "remoteNotificationsTurnCompletions"
        static let responsePreviews = "remoteNotificationResponsePreviews"
        static let agentUpdates = "remoteNotificationsAgentUpdates"
        static let attentionRequests = "remoteNotificationsAttentionRequests"
        static let peoplePresence = "remoteCollaborationPeoplePresence"
        static let typingIndicators = "remoteCollaborationTypingIndicators"
        static let notificationSounds = "remoteNotificationSounds"
        static let permissionSounds = "remoteNotificationPermissionSounds"
        static let questionSounds = "remoteNotificationQuestionSounds"
        static let turnCompletionSounds = "remoteNotificationTurnCompletionSounds"
        static let attentionSounds = "remoteNotificationAttentionSounds"
        static let updateSounds = "remoteNotificationUpdateSounds"
        static let sharedChatSounds = "remoteNotificationSharedChatSounds"
        static let secretApprovals = "remoteNotificationsSecretApprovals"
        static let secretApprovalSounds = "remoteNotificationSecretApprovalSounds"
        static let workroomQuestions = "remoteNotificationsWorkroomQuestions"
        static let workroomMessages = "remoteNotificationsWorkroomMessages"
        static let workroomChanges = "remoteNotificationsWorkroomChanges"
        static let workroomClosures = "remoteNotificationsWorkroomClosures"
        static let workroomReminders = "remoteNotificationsWorkroomReminders"
        /// Set once the old single switch's answer has been carried to the kinds after it.
        static let workroomKindsMigrated = "remoteNotificationsWorkroomKindsMigrated"
        static let workroomSounds = "remoteNotificationWorkroomSounds"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // "Questions for me" used to be the only switch, for everything. Someone who turned it off
        // wanted none of it, so the kinds that came after it start off for them too — once, by a
        // marker that is never registered: registered defaults belong to the whole process, so
        // "this key was never stored" cannot be read off a key that has one.
        if !defaults.bool(forKey: Keys.workroomKindsMigrated) {
            if (defaults.object(forKey: Keys.workroomQuestions) as? Bool) == false {
                for key in [Keys.workroomMessages, Keys.workroomChanges, Keys.workroomClosures, Keys.workroomReminders] {
                    defaults.set(false, forKey: key)
                }
            }
            defaults.set(true, forKey: Keys.workroomKindsMigrated)
        }
        defaults.register(defaults: [
            Keys.sharedChats: true,
            Keys.permissions: true,
            Keys.agentQuestions: true,
            Keys.turnCompletions: true,
            Keys.responsePreviews: false,
            Keys.agentUpdates: true,
            Keys.attentionRequests: true,
            Keys.peoplePresence: true,
            Keys.typingIndicators: true,
            Keys.notificationSounds: true,
            Keys.permissionSounds: true,
            Keys.questionSounds: true,
            Keys.turnCompletionSounds: false,
            Keys.attentionSounds: true,
            Keys.updateSounds: false,
            Keys.sharedChatSounds: false,
            Keys.secretApprovals: true,
            Keys.secretApprovalSounds: true,
            Keys.workroomQuestions: true,
            Keys.workroomMessages: true,
            Keys.workroomChanges: true,
            Keys.workroomClosures: true,
            Keys.workroomReminders: true,
            Keys.workroomSounds: true,
        ])
        sharedChatsEnabled = defaults.bool(forKey: Keys.sharedChats)
        permissionsEnabled = defaults.bool(forKey: Keys.permissions)
        agentQuestionsEnabled = defaults.bool(forKey: Keys.agentQuestions)
        turnCompletionsEnabled = defaults.bool(forKey: Keys.turnCompletions)
        includesResponsePreviews = defaults.bool(forKey: Keys.responsePreviews)
        agentUpdatesEnabled = defaults.bool(forKey: Keys.agentUpdates)
        attentionRequestsEnabled = defaults.bool(forKey: Keys.attentionRequests)
        peoplePresenceEnabled = defaults.bool(forKey: Keys.peoplePresence)
        typingIndicatorsEnabled = defaults.bool(forKey: Keys.typingIndicators)
        notificationSoundsEnabled = defaults.bool(forKey: Keys.notificationSounds)
        permissionSoundsEnabled = defaults.bool(forKey: Keys.permissionSounds)
        questionSoundsEnabled = defaults.bool(forKey: Keys.questionSounds)
        turnCompletionSoundsEnabled = defaults.bool(forKey: Keys.turnCompletionSounds)
        attentionSoundsEnabled = defaults.bool(forKey: Keys.attentionSounds)
        updateSoundsEnabled = defaults.bool(forKey: Keys.updateSounds)
        sharedChatSoundsEnabled = defaults.bool(forKey: Keys.sharedChatSounds)
        secretApprovalsEnabled = defaults.bool(forKey: Keys.secretApprovals)
        secretApprovalSoundsEnabled = defaults.bool(forKey: Keys.secretApprovalSounds)
        workroomQuestionsEnabled = defaults.bool(forKey: Keys.workroomQuestions)
        workroomMessagesEnabled = defaults.bool(forKey: Keys.workroomMessages)
        workroomChangesEnabled = defaults.bool(forKey: Keys.workroomChanges)
        workroomClosuresEnabled = defaults.bool(forKey: Keys.workroomClosures)
        workroomRemindersEnabled = defaults.bool(forKey: Keys.workroomReminders)
        workroomSoundsEnabled = defaults.bool(forKey: Keys.workroomSounds)

        observers.append(NotificationCenter.default.addObserver(
            forName: RemoteNotificationBridge.deviceTokenNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let token = (note.object as? String)?.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            Task { @MainActor in
                self?.deviceToken = token?.isEmpty == false ? token : nil
                self?.registrations.reset()
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: RemoteNotificationBridge.retractionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let retraction = note.object as? RemoteNotificationRetractionDTO else { return }
            Task { @MainActor in
                _ = await self?.receiveRetraction(retraction, transport: "live")
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: RemoteNotificationBridge.eventNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let event = note.object as? RemoteNotificationEventDTO else { return }
            let connectionID = note.userInfo?["connectionID"] as? String
            Task { @MainActor in
                self?.receiveLive(event, connectionID: connectionID)
            }
        })
    }

    isolated deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    var shouldOfferOnboarding: Bool {
        hasReadAuthorization && authorizationStatus == .notDetermined
            && !defaults.bool(forKey: Keys.onboardingDeferred)
    }

    var enabledKinds: [RemoteNotificationKind] {
        var result: [RemoteNotificationKind] = []
        if sharedChatsEnabled { result.append(.sharedSession) }
        if permissionsEnabled { result.append(.permissionRequest) }
        if agentQuestionsEnabled { result.append(.agentQuestion) }
        if turnCompletionsEnabled { result.append(.turnCompleted) }
        if agentUpdatesEnabled { result.append(.agentMessage) }
        if attentionRequestsEnabled { result.append(.attentionRequest) }
        if secretApprovalsEnabled { result.append(.secretApproval) }
        return result
    }

    var soundEnabledKinds: [RemoteNotificationKind] {
        guard notificationSoundsEnabled else { return [] }
        var result: [RemoteNotificationKind] = []
        if sharedChatSoundsEnabled { result.append(.sharedSession) }
        if permissionSoundsEnabled { result.append(.permissionRequest) }
        if questionSoundsEnabled { result.append(.agentQuestion) }
        if turnCompletionSoundsEnabled { result.append(.turnCompleted) }
        if updateSoundsEnabled { result.append(.agentMessage) }
        if attentionSoundsEnabled { result.append(.attentionRequest) }
        if secretApprovalSoundsEnabled { result.append(.secretApproval) }
        return result
    }

    /// The Linked Workroom news this person wants on this phone, sent with each membership's
    /// registration.
    var workroomEvents: [RemoteWorkroomNotificationEvent] {
        var result: [RemoteWorkroomNotificationEvent] = []
        if workroomQuestionsEnabled { result.append(.question) }
        if workroomMessagesEnabled { result.append(.message) }
        if workroomChangesEnabled { result.append(.change) }
        if workroomClosuresEnabled { result.append(.closure) }
        if workroomRemindersEnabled { result.append(.reminder) }
        return result
    }

    var hasLiveOnlyConnections: Bool {
        deliveryByConnection.values.contains(.live)
    }

    func prepare() async {
        await refreshAuthorization()
        if isAuthorized {
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    func refreshAuthorization() async {
        authorizationStatus = await center.notificationSettings().authorizationStatus
        hasReadAuthorization = true
        MobileDiagnostics.record(.notificationAuthorization, fields: [
            .status: String(authorizationStatus.rawValue)
        ])
    }

    func requestAuthorization() async {
        do {
            _ = try await center.requestAuthorization(options: [.alert, .badge, .sound])
        } catch {
            // The settings refresh below produces the durable state and recovery UI.
        }
        await refreshAuthorization()
        if isAuthorized {
            defaults.set(false, forKey: Keys.onboardingDeferred)
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    func deferOnboarding() {
        defaults.set(true, forKey: Keys.onboardingDeferred)
        objectWillChange.send()
    }

    func sync(hosts: [PairedRemoteHost]) async {
        await syncGate.request(hosts).value
    }

    private func performSync(hosts: [PairedRemoteHost]) async {
        guard isAuthorized else {
            MobileDiagnostics.record(
                .notificationRegistrationFailed,
                level: .warning,
                fields: [.reason: "authorization"]
            )
            return
        }
        guard let deviceToken else {
            MobileDiagnostics.record(
                .notificationRegistrationFailed,
                level: .warning,
                fields: [.reason: "deviceToken"]
            )
            return
        }
        let sharedKinds = enabledKinds
        let soundKinds = soundEnabledKinds
        let pushEnvironment = MobilePushEnvironment.current
        // An empty list is a launch still loading its pairings, not an unpairing.
        if !hosts.isEmpty {
            MobileThemeAssets.shared.retainSoundReceipts(forHostIDs: Set(hosts.map { $0.hostID ?? $0.id }))
        }
        for host in hosts {
            // Invites only from a Mac this phone takes mirrors from, and only as its owner. A
            // workroom membership reaches no chat, so it registers its own kind and nothing else.
            let workroomEvents = host.isWorkroomParticipant ? self.workroomEvents : []
            var kinds: [RemoteNotificationKind] = if host.isWorkroomParticipant {
                workroomEvents.isEmpty ? [] : [.workroom]
            } else if host.isOwnerDevice
                && MobileMirrorPreferences.shared.isEnabled(hostID: MobileMirrorController.macID(host)) {
                sharedKinds + [.mirrorInvite]
            } else {
                sharedKinds
            }
            var hostSoundKinds = host.isWorkroomParticipant
                ? (notificationSoundsEnabled && workroomSoundsEnabled ? [.workroom] : [])
                : soundKinds
            // As the owner, a workroom message is a request for this person's input: a person
            // wrote to them instead of the agent, or an agent brought them in.
            if host.isOwnerDevice, attentionRequestsEnabled {
                kinds.append(.workroom)
                if notificationSoundsEnabled, attentionSoundsEnabled { hostSoundKinds.append(.workroom) }
            }
            let themeSoundNames = MobileThemeAssets.shared.confirmedSounds(for: host.hostID ?? host.id)
            let signature = [
                host.id,
                deviceToken,
                pushEnvironment.rawValue,
                kinds.map(\.rawValue).sorted().joined(separator: ","),
                hostSoundKinds.map(\.rawValue).sorted().joined(separator: ","),
                workroomEvents.map(\.rawValue).joined(separator: ","),
                includesResponsePreviews.description,
                themeSoundNames.sorted { $0.key < $1.key }.map { $0.key + "=" + $0.value }.joined(separator: ","),
                host.link.token,
                host.hostedServiceURL?.absoluteString ?? "",
                host.hostedCredential?.expiresAt.timeIntervalSince1970.description ?? "",
            ].joined(separator: ":")
            guard registrations.needsRegistration(signature, for: host.id) else { continue }
            let peer = MobileDiagnostics.pseudonym(host.id, prefix: "peer")
            MobileDiagnostics.record(.notificationRegistrationStarted, fields: [
                .peer: peer,
                .enabledKindCount: String(kinds.count),
            ])

            var hostedRegistrationID: String?
            var hostedRegistrationSucceeded = true
            var preservesHostedRegistration = false
            if host.hostedServiceURL != nil || host.hostedCredential != nil {
                do {
                    hostedRegistrationID = try await registerHostedPushRecipient(
                        deviceToken: deviceToken,
                        environment: pushEnvironment,
                        host: host
                    )
                } catch {
                    hostedRegistrationSucceeded = false
                    preservesHostedRegistration = HostedPushRefreshFailurePolicy
                        .preservesExistingRegistration(after: error)
                    MobileDiagnostics.record(
                        .notificationRegistrationFailed,
                        level: .warning,
                        fields: [
                            .peer: peer,
                            .reason: "hostedRecipient",
                            .code: MobileDiagnostics.errorCode(error),
                        ]
                    )
                }
            }
            // Register the established kinds first. An older Mac cannot decode a newly added
            // enum case, so sending a newer kind in the only registration would also turn off
            // otherwise-compatible notifications. The second registration upgrades the
            // preference atomically on hosts that know the optional features.
            let optionalKinds: Set<RemoteNotificationKind> = [
                .attentionRequest, .agentQuestion, .turnCompleted, .secretApproval, .mirrorInvite,
                .workroom,
            ]
            let baselineKinds = kinds.filter { !optionalKinds.contains($0) }
            let baselineRegistration = RemoteNotificationRegistrationDTO(
                deviceToken: deviceToken,
                hostedRegistrationID: hostedRegistrationID,
                preserveHostedRegistration: preservesHostedRegistration ? true : nil,
                environment: pushEnvironment,
                enabledKinds: baselineKinds,
                soundEnabledKinds: hostSoundKinds.filter { baselineKinds.contains($0) }
            )
            do {
                var result = try await registerNotifications(
                    baselineRegistration,
                    with: host
                )
                if !optionalKinds.isDisjoint(with: kinds) || !themeSoundNames.isEmpty || includesResponsePreviews {
                    let extendedRegistration = RemoteNotificationRegistrationDTO(
                        deviceToken: deviceToken,
                        hostedRegistrationID: hostedRegistrationID,
                        preserveHostedRegistration: preservesHostedRegistration ? true : nil,
                        environment: pushEnvironment,
                        enabledKinds: kinds,
                        soundEnabledKinds: hostSoundKinds,
                        capabilities: [.turnCompletionPreview, .notificationRetraction],
                        includesResponsePreviews: includesResponsePreviews,
                        themeSoundNames: themeSoundNames.isEmpty ? nil : themeSoundNames,
                        workroomEvents: host.isWorkroomParticipant ? workroomEvents : nil
                    )
                    do {
                        result = try await registerNotifications(
                            extendedRegistration,
                            with: host
                        )
                    } catch let error as RemoteClientError {
                        if case .server(let status, _, _) = error,
                           (400...499).contains(status) {
                            // The baseline registration is already active. Remember this result
                            // for this launch instead of repeatedly probing an older host.
                            MobileDiagnostics.record(
                                .notificationRegistrationFailed,
                                level: .warning,
                                fields: [
                                    .peer: peer,
                                    .reason: "optionalNotificationKindsUnsupported",
                                ]
                            )
                        } else {
                            throw error
                        }
                    }
                }
                deliveryByConnection[host.id] = result.delivery
                if hostedRegistrationSucceeded {
                    registrations.record(signature, for: host.id)
                }
                MobileDiagnostics.record(.notificationRegistrationSucceeded, fields: [
                    .peer: peer,
                    .transport: result.delivery.rawValue,
                    .environment: pushEnvironment.rawValue,
                ])
            } catch {
                MobileDiagnostics.record(
                    .notificationRegistrationFailed,
                    level: .error,
                    fields: [
                        .peer: peer,
                        .code: MobileDiagnostics.errorCode(error),
                    ]
                )
                // The ordinary refresh will retry once the Mac is reachable again.
            }
        }
    }

    private func registerHostedPushRecipient(
        deviceToken: String,
        environment: RemoteNotificationEnvironment,
        host: PairedRemoteHost
    ) async throws -> String {
        // A guest membership's credential is issued to its own device identity, not the owner
        // pairing's, so the check is against the identity this record's credential belongs to.
        guard let serviceURL = host.hostedServiceURL,
              let credential = host.hostedCredential,
              credential.hostID == host.hostID,
              credential.deviceID == host.hostedDeviceID,
              credential.expiresAt > Date().addingTimeInterval(60) else {
            throw PeerControlPlaneError.invalidCredential
        }
        let endpoint = try PeerControlPlaneServiceEndpoint(serviceURL)
        let registration = try await PeerControlPlaneClient(endpoint: endpoint)
            .registerPushRecipient(
                deviceCredential: credential,
                deviceToken: deviceToken,
                environment: environment.rawValue
            )
        return registration.registrationID
    }

    /// The mutation walk, hosted tunnel included and prepared only when the walk reaches it. The
    /// walk used to leave the tunnel out: a membership accepted through the hosted service has no
    /// direct route at all, and a phone away from the Mac's network has none that answers, so
    /// their registration never reached the Mac and it had no phone to tell — no push for a
    /// workroom question, ever.
    private func registerNotifications(
        _ registration: RemoteNotificationRegistrationDTO,
        with host: PairedRemoteHost
    ) async throws -> RemoteNotificationRegistrationResponseDTO {
        let requestID = UUID().uuidString.lowercased()
        let peer = MobileDiagnostics.pseudonym(host.id, prefix: "peer")
        var lastError: Error = RemoteClientError.invalidResponse
        let plan = await routePlanner?(host) ?? MobileRouteWalkPlan.Plan(
            direct: host.candidates,
            steps: host.candidates.indices.map(MobileRouteWalkPlan.Step.direct)
        )
        let total = plan.steps.count

        /// One attempt: the response, or nil to try the next route. Throws what no other route
        /// could change.
        func attempt(_ link: RemoteConnectionLink, kind: RemoteHostEndpointKind, index: Int)
            async throws -> RemoteNotificationRegistrationResponseDTO? {
            let timeout = total > 1 && index < total - 1 ? 8 : RemoteClient.defaultRequestTimeout
            let startedAt = MobileDiagnostics.monotonicNow()
            let fields: [RemoteDiagnosticField: String] = [
                .trace: requestID,
                .peer: peer,
                .transport: kind.rawValue,
                .origin: MobileDiagnostics.originDigest(link.baseURL),
                .phase: "notificationRegistration.request",
                .timeoutMS: MobileDiagnostics.milliseconds(timeout),
                .attempt: String(index + 1),
                .total: String(total),
            ]
            MobileDiagnostics.recordConnectivity(
                .hostRouteStarted,
                fields: fields.merging([.result: "started"]) { _, new in new }
            )
            do {
                let response = try await RemoteClient(
                    link: link,
                    requestTimeout: timeout,
                    endpointKind: kind,
                    replaysLostResponse: MobileRouteWalkPlan.replaysLostResponse(at: index, of: total)
                ).registerNotifications(registration, requestID: requestID)
                MobileDiagnostics.recordConnectivity(
                    .hostRouteEnded,
                    fields: fields.merging([
                        .result: "succeeded",
                        .durationMS: MobileDiagnostics.elapsedMilliseconds(since: startedAt),
                    ]) { _, new in new }
                )
                return response
            } catch is CancellationError {
                MobileDiagnostics.recordConnectivity(
                    .hostRouteEnded,
                    fields: fields.merging([
                        .result: "cancelled",
                        .code: "swift.cancelled",
                        .durationMS: MobileDiagnostics.elapsedMilliseconds(since: startedAt),
                    ]) { _, new in new }
                )
                throw CancellationError()
            } catch let error as RemoteClientError {
                var failedFields = fields.merging([
                    .result: "failed",
                    .code: MobileDiagnostics.errorCode(error),
                    .durationMS: MobileDiagnostics.elapsedMilliseconds(since: startedAt),
                ]) { _, new in new }
                if case .server(let status, _, _) = error {
                    failedFields[.status] = String(status)
                }
                MobileDiagnostics.recordConnectivity(.hostRouteEnded, level: .warning, fields: failedFields)
                guard error.allowsMutationRouteFailover else { throw error }
                lastError = error
                return nil
            } catch {
                MobileDiagnostics.recordConnectivity(
                    .hostRouteEnded,
                    level: .warning,
                    fields: fields.merging([
                        .result: "failed",
                        .code: MobileDiagnostics.errorCode(error),
                        .durationMS: MobileDiagnostics.elapsedMilliseconds(since: startedAt),
                    ]) { _, new in new }
                )
                lastError = error
                return nil
            }
        }

        for (index, step) in plan.steps.enumerated() {
            switch step {
            case .direct(let position):
                let candidate = plan.direct[position]
                if let response = try await attempt(candidate.link, kind: candidate.kind, index: index) {
                    return response
                }
            case .hosted:
                guard let route = await hostedRoutePreparer?(host) else { continue }
                let response = try await attempt(route.link, kind: .hosted, index: index)
                // Held to the end of the request: the route owns the tunnel its link goes through.
                withExtendedLifetime(route) {}
                if let response { return response }
            }
        }
        throw lastError
    }

    func settingsChanged(hosts: [PairedRemoteHost]) {
        registrations.reset()
        Task { await sync(hosts: hosts) }
    }

    func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    @discardableResult
    func receiveRetraction(
        _ retraction: RemoteNotificationRetractionDTO,
        transport: String
    ) async -> Bool {
        guard RemoteNotificationPayloadValidation.accepts(retraction) else { return false }
        retractionTombstones.insert(retraction)
        MobileDiagnostics.record(.notificationRetractionReceived, fields: [
            .trace: retraction.eventID,
            .host: MobileDiagnostics.pseudonym(retraction.hostID, prefix: "peer"),
            .peer: MobileDiagnostics.pseudonym(
                RemoteDeviceIdentity.current,
                prefix: "device"
            ),
            .kind: retraction.kind.rawValue,
            .transport: transport,
            .session: MobileDiagnostics.pseudonym(retraction.sessionID, prefix: "session"),
        ])
        let identifiers = await matchingNotificationIdentifiers {
            RemoteNotificationRemovalPolicy.matches($0, retraction: retraction)
        }
        // Recording the tombstone is new data even when the alert has not reached
        // UNUserNotificationCenter yet. Reporting `.noData` here invites iOS to deprioritize the
        // background work that closes precisely that delivery race.
        guard !identifiers.isEmpty else { return true }
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        deliveredEventIDs.removeAll { identifiers.contains($0) }
        recordLocalClear(retraction, count: identifiers.count, reason: "retraction")
        return true
    }

    func clearSessionStateNotifications(hostID: String, sessionID: String) async {
        let identifiers = await matchingNotificationIdentifiers {
            RemoteNotificationRemovalPolicy.matchesSession(
                $0,
                hostID: hostID,
                sessionID: sessionID
            )
        }
        guard !identifiers.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        deliveredEventIDs.removeAll { identifiers.contains($0) }
        MobileDiagnostics.record(.notificationLocallyCleared, fields: [
            .host: MobileDiagnostics.pseudonym(hostID, prefix: "peer"),
            .peer: MobileDiagnostics.pseudonym(
                RemoteDeviceIdentity.current,
                prefix: "device"
            ),
            .session: MobileDiagnostics.pseudonym(sessionID, prefix: "session"),
            .reason: "sessionOpened",
            .total: String(identifiers.count),
        ])
    }

    /// A workroom question's alerts, once its page is open: what they announced is in front of the
    /// person, and Notification Center otherwise fills with questions already answered.
    func clearWorkroomNotifications(questionID: String) async {
        let identifiers = await matchingNotificationIdentifiers {
            RemoteNotificationRemovalPolicy.matchesWorkroomQuestion($0, questionID: questionID)
        }
        guard !identifiers.isEmpty else { return }
        removeNotifications(identifiers, reason: "workroomQuestionOpened")
    }

    /// Tells `host`'s Mac that this phone wants nothing more from that record — a registration
    /// with no kinds — and takes away the alerts it delivered. Called before the record is
    /// forgotten, while its pins can still reach the Mac: a forgotten record's registration
    /// otherwise outlives it, and the Mac goes on pushing chats or questions to a phone that can
    /// no longer open them. `reason` says where it was forgotten from, for the Mac's log.
    func withdrawRegistration(for host: PairedRemoteHost, reason: String) async {
        let identifiers = await matchingNotificationIdentifiers {
            RemoteNotificationRemovalPolicy.matchesRecord($0, host: host)
        }
        if !identifiers.isEmpty { removeNotifications(identifiers, reason: "hostForgotten") }
        deliveryByConnection[host.id] = nil
        guard let deviceToken else { return }
        let peer = MobileDiagnostics.pseudonym(host.id, prefix: "peer")
        let withdrawal = RemoteNotificationRegistrationDTO(
            deviceToken: deviceToken,
            environment: MobilePushEnvironment.current,
            enabledKinds: [],
            soundEnabledKinds: [],
            withdrawalReason: reason
        )
        do {
            _ = try await registerNotifications(withdrawal, with: host)
            MobileDiagnostics.record(.notificationRegistrationSucceeded, fields: [
                .peer: peer,
                .reason: "withdrawn",
            ])
        } catch {
            MobileDiagnostics.record(.notificationRegistrationFailed, level: .warning, fields: [
                .peer: peer,
                .reason: "withdrawal",
                .code: MobileDiagnostics.errorCode(error),
            ])
        }
    }

    private func removeNotifications(_ identifiers: [String], reason: String) {
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        deliveredEventIDs.removeAll { identifiers.contains($0) }
        MobileDiagnostics.record(.notificationLocallyCleared, fields: [
            .peer: MobileDiagnostics.pseudonym(RemoteDeviceIdentity.current, prefix: "device"),
            .reason: reason,
            .total: String(identifiers.count),
        ])
    }

    /// App presence can acknowledge a completion, but cannot answer an outstanding question.
    /// Response alerts clear only by exact retraction or opening their actual chat.
    func clearTurnCompletionsOnApplicationActivation() async {
        await clearAllTurnCompletions(reason: "appActive")
    }

    /// These preferences are device-local authority. Clear existing routine alerts immediately
    /// instead of waiting for the compatibility registration round-trip to reach the Mac.
    func clearTurnCompletionsAfterPreferenceRevocation() async {
        await clearAllTurnCompletions(reason: "preferenceChanged")
    }

    private func clearAllTurnCompletions(reason: String) async {
        let delivered = await center.deliveredNotifications()
        let pending = await center.pendingNotificationRequests()
        var matches: [String: RemoteNotificationEventDTO] = [:]
        for request in delivered.map(\.request) + pending {
            guard let event = RemoteNotificationPayloadDecoder.event(
                from: request.content.userInfo
            ), RemoteNotificationRemovalPolicy.matchesApplicationActivation(event) else {
                continue
            }
            matches[request.identifier] = event
        }
        guard !matches.isEmpty else { return }
        let identifiers = Array(matches.keys)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        deliveredEventIDs.removeAll { matches[$0] != nil }
        for event in matches.values {
            MobileDiagnostics.record(.notificationLocallyCleared, fields: [
                .trace: event.id,
                .host: MobileDiagnostics.pseudonym(event.hostID, prefix: "peer"),
                .peer: MobileDiagnostics.pseudonym(
                    RemoteDeviceIdentity.current,
                    prefix: "device"
                ),
                .session: MobileDiagnostics.pseudonym(event.sessionID, prefix: "session"),
                .kind: event.kind.rawValue,
                .reason: reason,
                .total: String(matches.count),
            ])
        }
    }

    private func matchingNotificationIdentifiers(
        _ predicate: @escaping (RemoteNotificationEventDTO) -> Bool
    ) async -> [String] {
        let delivered = await center.deliveredNotifications()
        let pending = await center.pendingNotificationRequests()
        let notifications = delivered.map(\.request) + pending
        return Array(Set(notifications.compactMap { request in
            guard let event = RemoteNotificationPayloadDecoder.event(
                from: request.content.userInfo
            ), predicate(event) else { return nil }
            return request.identifier
        }))
    }

    private func recordLocalClear(
        _ retraction: RemoteNotificationRetractionDTO,
        count: Int,
        reason: String
    ) {
        MobileDiagnostics.record(.notificationLocallyCleared, fields: [
            .trace: retraction.eventID,
            .host: MobileDiagnostics.pseudonym(retraction.hostID, prefix: "peer"),
            .peer: MobileDiagnostics.pseudonym(
                RemoteDeviceIdentity.current,
                prefix: "device"
            ),
            .session: MobileDiagnostics.pseudonym(retraction.sessionID, prefix: "session"),
            .kind: retraction.kind.rawValue,
            .reason: reason,
            .total: String(count),
        ])
    }

    var isAuthorized: Bool {
        authorizationStatus == .authorized || authorizationStatus == .provisional
    }

    private func receiveLive(
        _ event: RemoteNotificationEventDTO,
        connectionID: String?
    ) {
        MobileDiagnostics.record(.notificationReceived, fields: [
            .trace: event.id,
            .kind: event.kind.rawValue,
            .transport: "live",
        ])
        guard isEnabled(event.kind) else {
            MobileDiagnostics.record(.notificationSuppressed, fields: [
                .trace: event.id,
                .reason: "preference",
            ])
            return
        }
        guard !retractionTombstones.contains(event) else {
            MobileDiagnostics.record(.notificationSuppressed, fields: [
                .trace: event.id,
                .reason: "retracted",
            ])
            return
        }
        guard !deliveredEventIDs.contains(event.id) else {
            MobileDiagnostics.record(.notificationSuppressed, fields: [
                .trace: event.id,
                .reason: "duplicate",
            ])
            return
        }
        remember(event.id)

        // APNs owns system presentation once the Mac reports push delivery. Scheduling the live
        // mirror too would produce two banners for one permission request.
        if let connectionID, deliveryByConnection[connectionID] == .push {
            MobileDiagnostics.record(.notificationSuppressed, fields: [
                .trace: event.id,
                .reason: "apnsOwnsPresentation",
            ])
            return
        }
        // Ordinary state changes have an in-app card/dot. An agent update is an explicit
        // milestone the user asked to receive, including while looking at another chat.
        guard scenePhase != .active
                || RemoteNotificationPresentationPolicy.presentsInForeground(event.kind) else {
            MobileDiagnostics.record(.notificationSuppressed, fields: [
                .trace: event.id,
                .reason: "foreground",
            ])
            return
        }

        let content = UNMutableNotificationContent()
        content.title = localizedText(event.titleLocalization, fallback: event.title)
        content.body = localizedText(event.bodyLocalization, fallback: event.body)
        if playsSound(for: event.kind) {
            let names = MobileThemeAssets.shared.confirmedSounds(for: event.hostID)
            let name = includesResponsePreviews ? RemoteThemeSound.slot(for: event.kind).flatMap { names[$0] } : nil
            content.sound = name.map { UNNotificationSound(named: UNNotificationSoundName(rawValue: $0)) } ?? .default
        }
        content.threadIdentifier = event.sessionID
        content.categoryIdentifier = event.kind == .permissionRequest
            ? "THREADING_PERMISSION"
            : "THREADING_SESSION"
        if let data = try? JSONEncoder().encode(event),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            content.userInfo = object
        }
        center.add(UNNotificationRequest(
            identifier: event.id,
            content: content,
            trigger: nil
        ))
        MobileDiagnostics.record(.notificationPresented, fields: [
            .trace: event.id,
            .transport: "live",
        ])
    }

    private func localizedText(
        _ localization: RemoteLocalizedTextDTO?,
        fallback: String
    ) -> String {
        guard let localization else { return fallback }
        return MobileL10n.string(localization.key, arguments: localization.arguments)
    }

    private func isEnabled(_ kind: RemoteNotificationKind) -> Bool {
        switch kind {
        case .sharedSession: return sharedChatsEnabled
        case .permissionRequest: return permissionsEnabled
        case .agentQuestion: return agentQuestionsEnabled
        case .turnCompleted: return turnCompletionsEnabled
        case .agentMessage: return agentUpdatesEnabled
        case .attentionRequest: return attentionRequestsEnabled
        case .secretApproval: return secretApprovalsEnabled
        // Governed per Mac by the Mirror switch, which decides whether the kind is registered.
        case .mirrorInvite: return true
        case .workroom: return !workroomEvents.isEmpty || attentionRequestsEnabled
        }
    }

    private func playsSound(for kind: RemoteNotificationKind) -> Bool {
        if kind == .workroom { return notificationSoundsEnabled && workroomSoundsEnabled }
        return notificationSoundsEnabled && soundEnabledKinds.contains(kind)
    }

    func apnsSuppressionReason(for event: RemoteNotificationEventDTO) -> String? {
        MobileDiagnostics.record(.notificationReceived, fields: [
            .trace: event.id,
            .kind: event.kind.rawValue,
            .transport: "apns",
        ])
        if retractionTombstones.contains(event) { return "retracted" }
        if !isEnabled(event.kind) { return "preference" }
        if scenePhase == .active
            && !RemoteNotificationPresentationPolicy.presentsInForeground(event.kind) {
            return "foreground"
        }
        return nil
    }

    private func remember(_ id: String) {
        deliveredEventIDs.append(id)
        if deliveredEventIDs.count > 128 {
            deliveredEventIDs.removeFirst(deliveredEventIDs.count - 128)
        }
    }
}

struct NotificationOnboardingCard: View {
    @EnvironmentObject private var notifications: RemoteNotificationManager
    @EnvironmentObject private var model: RemoteAppModel
    @Environment(\.remoteTheme) private var theme
    @State private var isRequesting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "bell.badge.fill")
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(theme.accent)
                    .frame(width: 44, height: 44)
                    .background(theme.accentMuted, in: RoundedRectangle(cornerRadius: 13))

                VStack(alignment: .leading, spacing: 5) {
                    Text("Know when your code needs you")
                        .font(.headline)
                    Text("Get a quiet heads-up for permission requests, shared chats, human input requests, and updates you ask an agent to send.")
                        .font(.subheadline)
                        .foregroundStyle(theme.secondaryLabel)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 10) {
                Button("Not now") {
                    notifications.deferOnboarding()
                }
                .buttonStyle(.bordered)

                Spacer()

                Button {
                    isRequesting = true
                    Task {
                        await notifications.requestAuthorization()
                        await notifications.sync(hosts: model.hosts)
                        isRequesting = false
                    }
                } label: {
                    if isRequesting {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Turn on", systemImage: "bell")
                    }
                }
                .buttonStyle(MobileThemedActionButtonStyle(
                    kind: .primary,
                    theme: theme,
                    width: .intrinsic
                ))
                .disabled(isRequesting)
                .accessibilityLabel(MobileL10n.string("Turn on notifications"))
            }
        }
        .padding(18)
        .background(theme.panel, in: RoundedRectangle(cornerRadius: theme.panelRadius))
        .overlay(
            RoundedRectangle(cornerRadius: theme.panelRadius)
                .stroke(theme.accent.opacity(0.45), lineWidth: theme.borderWidth)
        )
        .remoteThemeGlow(theme)
    }
}

struct NotificationSettingsView: View {
    @EnvironmentObject private var notifications: RemoteNotificationManager
    @EnvironmentObject private var model: RemoteAppModel
    @State private var isRequesting = false

    var body: some View {
        MobileSettingsPage("Notifications") {
            statusSection
            // A phone that only answers Linked Workroom questions has none of the owner's chats,
            // permissions or agents to hear about, so those switches would only be noise.
            if !isWorkroomOnly { kindsSection }
            if hasWorkroomMembership { workroomSection }
            soundsSection
            #if DEBUG
            developmentSection
            #endif
        }
        .onChange(of: notifications.sharedChatsEnabled) { _, _ in sync() }
        .onChange(of: notifications.permissionsEnabled) { _, _ in sync() }
        .onChange(of: notifications.agentQuestionsEnabled) { _, _ in sync() }
        .onChange(of: notifications.turnCompletionsEnabled) { _, enabled in
            if !enabled { clearTurnCompletionsForRevokedPreference() }
            sync()
        }
        .onChange(of: notifications.includesResponsePreviews) { _, enabled in
            if !enabled { clearTurnCompletionsForRevokedPreference() }
            sync()
        }
        .onChange(of: notifications.agentUpdatesEnabled) { _, _ in sync() }
        .onChange(of: notifications.attentionRequestsEnabled) { _, _ in sync() }
        .onChange(of: notifications.notificationSoundsEnabled) { _, _ in sync() }
        .onChange(of: notifications.permissionSoundsEnabled) { _, _ in sync() }
        .onChange(of: notifications.questionSoundsEnabled) { _, _ in sync() }
        .onChange(of: notifications.turnCompletionSoundsEnabled) { _, _ in sync() }
        .onChange(of: notifications.attentionSoundsEnabled) { _, _ in sync() }
        .onChange(of: notifications.updateSoundsEnabled) { _, _ in sync() }
        .onChange(of: notifications.sharedChatSoundsEnabled) { _, _ in sync() }
        .onChange(of: notifications.secretApprovalsEnabled) { _, _ in sync() }
        .onChange(of: notifications.secretApprovalSoundsEnabled) { _, _ in sync() }
    }

    /// Split out of `body` so the page type-checks in reasonable time.
    private var hasWorkroomMembership: Bool {
        model.hosts.contains(where: \.isWorkroomParticipant)
    }

    /// Every pairing on this phone is a Linked Workroom membership: the person answers questions
    /// and owns no Mac here.
    private var isWorkroomOnly: Bool {
        !model.hosts.isEmpty && model.hosts.allSatisfy(\.isWorkroomParticipant)
    }

    private var isDenied: Bool {
        notifications.authorizationStatus == .denied
    }

    /// Whether iOS lets this app notify, in a badge, beside the one thing that changes it.
    private var statusSection: some View {
        MobileSettingsSection {
            MobileSettingsRow(title: "Notifications") {
                switch notifications.authorizationStatus {
                case .notDetermined:
                    MobileStatusBadge(text: MobileL10n.string("Off"), tone: .neutral)
                    MobileSettingsButton(isRequesting ? "Turning on…" : "Turn On") {
                        isRequesting = true
                        Task {
                            await notifications.requestAuthorization()
                            await notifications.sync(hosts: model.hosts)
                            isRequesting = false
                        }
                    }
                    .disabled(isRequesting)
                case .denied:
                    MobileStatusBadge(text: MobileL10n.string("Off"), tone: .caution)
                    MobileSettingsButton("Open Settings") {
                        notifications.openSystemSettings()
                    }
                case .authorized, .provisional, .ephemeral:
                    MobileStatusBadge(text: MobileL10n.string("On"), tone: .positive)
                @unknown default:
                    MobileStatusBadge(text: MobileL10n.string("Unavailable"), tone: .neutral)
                }
            }
            if notifications.hasLiveOnlyConnections {
                MobileSettingsDivider()
                MobileSettingsRow(
                    title: "Only while connected",
                    detail: "Push delivery is not set up on this Mac",
                    detailStyle: .caution,
                    help: MobileSettingsHelp(
                        "This Mac can currently deliver while the live connection is open, but APNs provider delivery is not configured."
                    )
                )
            }
        }
    }

    private var kindsSection: some View {
        MobileSettingsSection(
            "Notify me about",
            help: MobileSettingsHelp(
                "Permission notifications open the exact chat for review. They never put Allow or Deny on the lock screen."
            )
        ) {
            MobileSettingsToggleRow(title: "Chats shared with me", isOn: $notifications.sharedChatsEnabled)
            MobileSettingsDivider()
            MobileSettingsToggleRow(title: "Permission requests", isOn: $notifications.permissionsEnabled)
            MobileSettingsDivider()
            MobileSettingsToggleRow(title: "Agent needs my response", isOn: $notifications.agentQuestionsEnabled)
            MobileSettingsDivider()
            MobileSettingsToggleRow(title: "Agent finishes a turn", isOn: $notifications.turnCompletionsEnabled)
            MobileSettingsDivider()
            // Under the switch it qualifies, the way iOS puts Show Previews under its alerts.
            MobileSettingsToggleRow(
                title: "Include response previews",
                detail: "An excerpt shows on the lock screen",
                help: MobileSettingsHelp(
                    "When enabled, a short excerpt leaves your Mac through the selected hosted service and Apple Push Notification service. It may appear on your lock screen according to iOS settings. Obsolete completion alerts are removed when possible, but iOS may delay removal, especially after a force quit."
                ),
                isOn: $notifications.includesResponsePreviews
            )
            .disabled(!notifications.turnCompletionsEnabled)
            MobileSettingsDivider()
            MobileSettingsToggleRow(title: "Requests for my input", isOn: $notifications.attentionRequestsEnabled)
            MobileSettingsDivider()
            MobileSettingsToggleRow(title: "Agent updates I request", isOn: $notifications.agentUpdatesEnabled)
            MobileSettingsDivider()
            MobileSettingsToggleRow(
                title: "Face ID approvals for keyvault",
                isOn: $notifications.secretApprovalsEnabled
            )
        }
        .disabled(isDenied)
    }

    /// What a Linked Workroom membership tells this person, one switch per kind of news. The Mac
    /// sends each kind only to the devices that chose it.
    private var workroomSection: some View {
        MobileSettingsSection(
            "Linked Workroom",
            help: MobileSettingsHelp(
                "New questions and rooms: a room is opened to you, or you are asked something. Questions asked in a row arrive as one notification.",
                "Messages: the agent that asked, or the Mac’s owner, writes on one of your questions.",
                "Changed questions: a question you have not answered yet is rewritten.",
                "Withdrawn and closed: a question is withdrawn, or a room is closed and its questions leave the app.",
                "Reminders: the Mac’s owner reminds you, or a room closes within a day while questions wait for you."
            )
        ) {
            MobileSettingsToggleRow(title: "New questions and rooms", isOn: $notifications.workroomQuestionsEnabled)
            MobileSettingsDivider()
            MobileSettingsToggleRow(title: "Messages", isOn: $notifications.workroomMessagesEnabled)
            MobileSettingsDivider()
            MobileSettingsToggleRow(title: "Changed questions", isOn: $notifications.workroomChangesEnabled)
            MobileSettingsDivider()
            MobileSettingsToggleRow(title: "Withdrawn and closed", isOn: $notifications.workroomClosuresEnabled)
            MobileSettingsDivider()
            MobileSettingsToggleRow(title: "Reminders", isOn: $notifications.workroomRemindersEnabled)
        }
        .disabled(isDenied)
        // Here rather than on `body`, whose chain of observers is already at the type
        // checker's limit.
        .onChange(of: notifications.workroomQuestionsEnabled) { _, _ in sync() }
        .onChange(of: notifications.workroomMessagesEnabled) { _, _ in sync() }
        .onChange(of: notifications.workroomChangesEnabled) { _, _ in sync() }
        .onChange(of: notifications.workroomClosuresEnabled) { _, _ in sync() }
        .onChange(of: notifications.workroomRemindersEnabled) { _, _ in sync() }
        .onChange(of: notifications.workroomSoundsEnabled) { _, _ in sync() }
    }

    /// A workroom's news that waits on the person may sound; the rest never does.
    private var workroomCanSound: Bool {
        notifications.workroomQuestionsEnabled || notifications.workroomMessagesEnabled
            || notifications.workroomRemindersEnabled
    }

    private var soundsSection: some View {
        MobileSettingsSection(
            "Sounds",
            help: isWorkroomOnly
                ? MobileSettingsHelp(
                    "New questions, messages and reminders can sound. A changed or withdrawn question and a closed room are always quiet."
                )
                : MobileSettingsHelp(
                    "Blocking questions and requests from people sound by default; routine updates stay quiet."
                )
        ) {
            MobileSettingsToggleRow(
                title: "Play notification sounds",
                isOn: $notifications.notificationSoundsEnabled
            )
            if notifications.notificationSoundsEnabled, isWorkroomOnly {
                soundRow("New questions and messages", isOn: $notifications.workroomSoundsEnabled,
                         enabled: workroomCanSound)
            } else if notifications.notificationSoundsEnabled {
                soundRow("Permission requests", isOn: $notifications.permissionSoundsEnabled,
                         enabled: notifications.permissionsEnabled)
                soundRow("Agent needs my response", isOn: $notifications.questionSoundsEnabled,
                         enabled: notifications.agentQuestionsEnabled)
                soundRow("Completed turns", isOn: $notifications.turnCompletionSoundsEnabled,
                         enabled: notifications.turnCompletionsEnabled)
                soundRow("Requests from people", isOn: $notifications.attentionSoundsEnabled,
                         enabled: notifications.attentionRequestsEnabled)
                soundRow("Requested agent updates", isOn: $notifications.updateSoundsEnabled,
                         enabled: notifications.agentUpdatesEnabled)
                soundRow("Newly shared chats", isOn: $notifications.sharedChatSoundsEnabled,
                         enabled: notifications.sharedChatsEnabled)
                soundRow("Face ID approvals", isOn: $notifications.secretApprovalSoundsEnabled,
                         enabled: notifications.secretApprovalsEnabled)
                if hasWorkroomMembership {
                    soundRow("New questions and messages", isOn: $notifications.workroomSoundsEnabled,
                             enabled: workroomCanSound)
                }
            }
        }
        .disabled(isDenied)
    }

    /// One kind's sound, under the switch that plays any: off while that kind is not notified.
    @ViewBuilder
    private func soundRow(_ title: MobileSettingsText, isOn: Binding<Bool>, enabled: Bool) -> some View {
        MobileSettingsDivider()
        MobileSettingsToggleRow(title: title, isOn: isOn)
            .disabled(!enabled)
    }

    #if DEBUG
    @ViewBuilder
    private var developmentSection: some View {
        if let deviceToken = notifications.deviceToken {
            MobileSettingsSection(
                "Development",
                help: MobileSettingsHelp(
                    "Available only in debug builds. Use this sandbox token with the opt-in notification end-to-end tests."
                )
            ) {
                MobileSettingsRow(
                    title: "APNs test token",
                    detail: .verbatim(String(deviceToken.suffix(8))),
                    detailStyle: .code
                ) {
                    MobileSettingsButton("Copy") {
                        UIPasteboard.general.string = deviceToken
                    }
                }
            }
        }
    }
    #endif

    private func sync() {
        notifications.settingsChanged(hosts: model.hosts)
    }

    private func clearTurnCompletionsForRevokedPreference() {
        Task {
            await notifications.clearTurnCompletionsAfterPreferenceRevocation()
        }
    }
}
