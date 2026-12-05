import Foundation
import ReplayKit
import SwiftUI
import ThreadingRemoteKit
import UIKit
import XCTest
@testable import ThreadingMobile

/// The iPhone app carries its broadcast upload extension, declared the way ReplayKit's picker and
/// App Store Connect read it. None of this fails a build when it is wrong: the picker simply does
/// not list the extension, or an upload is refused after processing.
final class MobileBroadcastExtensionTests: XCTestCase {
    func testTheBuiltAppEmbedsTheBroadcastExtension() throws {
        let broadcast = try broadcastExtension()
        XCTAssertEqual(broadcast.bundleIdentifier, "codes.threading.mobile.broadcast")
        let declaration = try XCTUnwrap(broadcast.infoDictionary?["NSExtension"] as? [String: Any])
        XCTAssertEqual(declaration["NSExtensionPointIdentifier"] as? String, "com.apple.broadcast-services-upload")
        XCTAssertEqual(declaration["NSExtensionPrincipalClass"] as? String, "ThreadingBroadcast.SampleHandler")
        XCTAssertEqual(declaration["RPBroadcastProcessMode"] as? String, "RPBroadcastProcessModeSampleBuffer")
    }

    /// The system picker lists an extension by its display name.
    func testThePickerCallsItThreading() throws {
        XCTAssertEqual(try broadcastExtension().object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, "Threading")
    }

    /// App Store Connect refuses an extension whose version is not its app's.
    func testItsVersionIsTheApps() throws {
        let broadcast = try broadcastExtension()
        for key in ["CFBundleShortVersionString", "CFBundleVersion"] {
            let app = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: key) as? String)
            XCTAssertEqual(broadcast.object(forInfoDictionaryKey: key) as? String, app, key)
        }
    }

    func testItAsksForTheLocalNetworkInTheAppsWordsAndSpeaksSwedish() throws {
        let broadcast = try broadcastExtension()
        let app = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription") as? String)
        XCTAssertEqual(broadcast.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription") as? String, app)
        XCTAssertNotNil(broadcast.url(forResource: "Localizable", withExtension: "strings", subdirectory: "sv.lproj"))
    }

    /// ITMS-91053: the extension is a binary of its own, so it declares the one required-reason API
    /// it calls, the App Group's defaults, and nothing it does not.
    func testItDeclaresTheOneRequiredReasonAPIItCalls() throws {
        let url = try XCTUnwrap(try broadcastExtension().url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let manifest = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any]
        )
        XCTAssertEqual(manifest["NSPrivacyTracking"] as? Bool, false)
        XCTAssertEqual((manifest["NSPrivacyCollectedDataTypes"] as? [Any])?.count, 0)
        let accessed = try XCTUnwrap(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        XCTAssertEqual(accessed.count, 1)
        XCTAssertEqual(accessed.first?["NSPrivacyAccessedAPIType"] as? String, "NSPrivacyAccessedAPICategoryUserDefaults")
        XCTAssertEqual(accessed.first?["NSPrivacyAccessedAPITypeReasons"] as? [String], ["1C8F.1"])
    }

    // MARK: - Private Methods

    private func broadcastExtension() throws -> Bundle {
        let plugins = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        return try XCTUnwrap(Bundle(url: plugins.appendingPathComponent("ThreadingBroadcast.appex")))
    }
}

/// Show This iPhone, from a chat's Workspace to the system's broadcast picker. Nothing here opens
/// system UI: the picker is made and inspected, and what would press it is a stand-in that reads
/// what the extension would find at that moment.
@MainActor
final class MobileShowThisIPhoneTests: XCTestCase {
    private let advertised = [RemoteRESTFeature.phoneBroadcast.rawValue]

    // MARK: - Which Workspaces list it

    func testTheRowIsListedOnlyWhereTheMacTakesABroadcastAndTheAppCarriesTheExtension() {
        let offered = SessionWorkspaceBroadcast(features: advertised, pairingID: "pairing", embedsExtension: true)
        XCTAssertEqual(offered?.pairingID, "pairing")

        let olderMac = [RemoteRESTFeature.simulatorSharing.rawValue, RemoteRESTFeature.attachmentThumbnails.rawValue]
        XCTAssertNil(
            SessionWorkspaceBroadcast(features: olderMac, pairingID: "pairing", embedsExtension: true),
            "a Mac that lists its other features without this one"
        )
        XCTAssertNil(SessionWorkspaceBroadcast(features: nil, pairingID: "pairing", embedsExtension: true))
        XCTAssertNil(SessionWorkspaceBroadcast(features: [], pairingID: "pairing", embedsExtension: true))
        XCTAssertNil(
            SessionWorkspaceBroadcast(features: advertised, pairingID: "pairing", embedsExtension: false),
            "a build without the extension has nothing for the picker to start"
        )
        XCTAssertNil(SessionWorkspaceBroadcast(features: advertised, pairingID: nil, embedsExtension: true))

        XCTAssertEqual(
            SessionWorkspaceView.listedItems(offers: SessionWorkspaceOffers(broadcast: offered), simulatorCount: 0),
            [.browser, .showThisIPhone, .review, .files, .attachments]
        )
        XCTAssertFalse(
            SessionWorkspaceView.listedItems(offers: SessionWorkspaceOffers(), simulatorCount: 0)
                .contains(.showThisIPhone)
        )
    }

    /// The session screen's drawer and a conversation's result links both present the Workspace
    /// with exactly `SessionWorkspaceOffers(model:notifications:)`, so this is the gate each passes.
    func testBothPresentationsOfferTheRowForTheActivePairing() throws {
        let (suite, defaults) = try scratchDefaults("workspace")
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = RemoteAppModel(continuity: MobileSessionContinuityStore(defaults: defaults))
        let notifications = RemoteNotificationManager(defaults: defaults)
        model.startDemo()
        XCTAssertNil(
            SessionWorkspaceOffers(model: model, notifications: notifications).broadcast,
            "the demo's Mac does not say it takes a broadcast"
        )

        let demo = try XCTUnwrap(model.me)
        XCTAssertTrue(model.adoptRefreshedCatalogueIfChanged(RemoteMeDTO(
            serverProtocol: demo.serverProtocol,
            share: demo.share,
            sessions: demo.sessions,
            terminals: demo.terminals,
            host: demo.host,
            theme: demo.theme,
            themeCatalog: demo.themeCatalog,
            archivedSessions: demo.archivedSessions,
            newSessionCatalog: demo.newSessionCatalog,
            features: (demo.features ?? []) + advertised,
            revision: demo.revision
        )))

        let offers = SessionWorkspaceOffers(model: model, notifications: notifications)
        XCTAssertNotNil(model.activeHostID)
        XCTAssertEqual(offers.broadcast?.pairingID, model.activeHostID)
        XCTAssertEqual(offers.broadcast?.pairingID, DemoExperience.pairedHost.id)
        XCTAssertTrue(SessionWorkspaceView.listedItems(offers: offers, simulatorCount: 0).contains(.showThisIPhone))
        XCTAssertNil(
            SessionWorkspaceOffers(model: model, notifications: notifications, embedsBroadcastExtension: false)
                .broadcast
        )
    }

    // MARK: - The notice and the handoff

    func testTheNoticeComesBeforeTheFirstPickerAndNeverAgain() async throws {
        let (noticeSuite, noticeDefaults) = try scratchDefaults("notice")
        let (handoffSuite, handoffDefaults) = try scratchDefaults("handoff")
        defer {
            noticeDefaults.removePersistentDomain(forName: noticeSuite)
            handoffDefaults.removePersistentDomain(forName: handoffSuite)
        }
        let start = MobileBroadcastStart(notice: MobileBroadcastNotice(defaults: noticeDefaults), handoffSuite: handoffSuite)
        let picker = RecordingBroadcastPicker(suite: handoffSuite)
        start.picker = picker

        XCTAssertNil(start.begin(pairingID: "pairing", sessionID: "chat"))
        XCTAssertTrue(start.isShowingNotice, "the first tap says what is sent")
        XCTAssertTrue(picker.opened.isEmpty)
        XCTAssertNil(handoffDefaults.data(forKey: RemoteBroadcastHandoff.defaultsKey), "nothing is handed over yet")

        start.declineNotice()
        XCTAssertFalse(start.isShowingNotice)
        XCTAssertNil(start.begin(pairingID: "pairing", sessionID: "chat"))
        XCTAssertTrue(start.isShowingNotice, "declined, it comes again")
        XCTAssertTrue(picker.opened.isEmpty)

        await start.acceptNotice()?.value
        XCTAssertFalse(start.isShowingNotice)
        XCTAssertEqual(picker.opened.count, 1, "Continue opens the picker")
        XCTAssertTrue(MobileBroadcastNotice(defaults: noticeDefaults).hasBeenSeen)

        // A later Workspace, on this phone: straight to the picker.
        let later = MobileBroadcastStart(notice: MobileBroadcastNotice(defaults: noticeDefaults), handoffSuite: handoffSuite)
        later.picker = picker
        let opening = try XCTUnwrap(later.begin(pairingID: "pairing", sessionID: "chat"))
        XCTAssertFalse(later.isShowingNotice)
        await opening.value
        XCTAssertEqual(picker.opened.count, 2)
    }

    func testThePickerOpensOnAHandoffNamingThePairingAndTheChat() async throws {
        let (noticeSuite, noticeDefaults) = try scratchDefaults("notice")
        let (handoffSuite, handoffDefaults) = try scratchDefaults("handoff")
        defer {
            noticeDefaults.removePersistentDomain(forName: noticeSuite)
            handoffDefaults.removePersistentDomain(forName: handoffSuite)
        }
        MobileBroadcastNotice(defaults: noticeDefaults).markSeen()
        let start = MobileBroadcastStart(notice: MobileBroadcastNotice(defaults: noticeDefaults), handoffSuite: handoffSuite)
        let picker = RecordingBroadcastPicker(suite: handoffSuite)
        start.picker = picker
        XCTAssertNil(handoffDefaults.data(forKey: "broadcast-handoff-v1"))

        let tapped = Date()
        await start.begin(pairingID: "pairing-record", sessionID: "chat-session")?.value

        XCTAssertEqual(picker.opened.count, 1)
        let handed = try XCTUnwrap(picker.opened.first ?? nil, "the picker opened before the handoff was there")
        XCTAssertEqual(handed.pairingID, "pairing-record")
        XCTAssertEqual(handed.sessionID, "chat-session")
        XCTAssertEqual(handed.writtenAt.timeIntervalSince(tapped), 0, accuracy: 5)
        XCTAssertNotNil(handoffDefaults.data(forKey: "broadcast-handoff-v1"), "under the key the extension reads")

        // On the phone it goes to the App Group's defaults, which the extension reads.
        XCTAssertEqual(MobileBroadcastStart().handoffSuite, RemoteAppGroup.identifier)
    }

    // MARK: - The picker

    func testThePickerOffersThreadingsExtensionAloneWithoutTheMicrophone() throws {
        let picker = MobileBroadcastPicker.makeView()
        XCTAssertEqual(picker.preferredExtension, "codes.threading.mobile.broadcast")
        XCTAssertFalse(picker.showsMicrophoneButton)
        XCTAssertEqual(picker.alpha, 0, "pressed for the person, never seen")
        XCTAssertTrue(picker.accessibilityElementsHidden)

        // What the press sends reaches the picker's own action. Sending it here would open system UI.
        let button = try XCTUnwrap(MobileBroadcastPicker.button(in: picker), "the picker no longer carries a button")
        XCTAssertTrue(button.allControlEvents.contains(MobileBroadcastPicker.pressEvent))
        XCTAssertFalse(button.allTargets.isEmpty)
    }

    func testThePickerNamesTheExtensionThisBuildCarries() throws {
        XCTAssertTrue(MobileBroadcastPicker.isEmbedded)
        let plugins = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        let embedded = try XCTUnwrap(Bundle(url: plugins.appendingPathComponent(MobileBroadcastPicker.extensionBundleName)))
        XCTAssertEqual(embedded.bundleIdentifier, MobileBroadcastPicker.extensionIdentifier)
        XCTAssertFalse(
            MobileBroadcastPicker.embedsExtension(in: Bundle(for: Self.self)),
            "a bundle that does not carry it"
        )
    }

    /// The real Workspace, offering the row: it hosts the picker, and that picker is the one the
    /// row's start opens. Not offering the row, it hosts none. With `THREADING_RENDER_OUT` set it
    /// also draws the row, and the notice the first tap brings up.
    func testTheWorkspaceHostsThePickerItsRowOpens() async throws {
        let (suite, defaults) = try scratchDefaults("notice")
        defer { defaults.removePersistentDomain(forName: suite) }
        let offers = SessionWorkspaceOffers(
            broadcast: SessionWorkspaceBroadcast(features: advertised, pairingID: "pairing", embedsExtension: true)
        )
        let start = MobileBroadcastStart(notice: MobileBroadcastNotice(defaults: defaults), handoffSuite: suite)

        let hosted = try await workspacePickers(offers: offers, start: start, render: "show-this-iphone-row")
        XCTAssertEqual(hosted.count, 1)
        XCTAssertTrue(start.picker === hosted.first, "the row opens the picker its Workspace hosts")
        XCTAssertEqual(hosted.first?.preferredExtension, MobileBroadcastPicker.extensionIdentifier)

        XCTAssertNil(start.begin(pairingID: "pairing", sessionID: "workspace-fixture"))
        _ = try await workspacePickers(offers: offers, start: start, render: "show-this-iphone-notice")
        start.declineNotice()

        let none = try await workspacePickers(offers: SessionWorkspaceOffers(), start: nil, render: nil)
        XCTAssertTrue(none.isEmpty, "a Workspace without the row carries no picker")
    }

    // MARK: - Private Methods

    /// The Workspace a chat presents, in a window, and the broadcast pickers inside it.
    private func workspacePickers(
        offers: SessionWorkspaceOffers,
        start: MobileBroadcastStart?,
        render name: String?
    ) async throws -> [RPSystemBroadcastPickerView] {
        let workspace = SessionWorkspaceView(
            session: RemoteSessionSummaryDTO(
                id: "workspace-fixture", title: "Workspace", agentKind: "codex",
                surface: .conversation, state: .idle, projectName: "Fixture"
            ),
            client: RemoteClient(link: DemoExperience.link),
            activity: MobileWorkspaceActivity(sessionID: "workspace-fixture"),
            offers: offers,
            loadsRemotely: false,
            broadcastStart: start
        )
        let host = UIHostingController(rootView: workspace.mobileTheme(RemoteThemePalette(nil)))
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: .zero)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(700))
        window.layoutIfNeeded()
        if let name, let folder = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"], !folder.isEmpty {
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            try image.pngData()?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
        }
        return descendants(of: RPSystemBroadcastPickerView.self, in: window)
    }

    private func descendants<T: UIView>(of type: T.Type, in root: UIView) -> [T] {
        let own = (root as? T).map { [$0] } ?? []
        return own + root.subviews.flatMap { descendants(of: type, in: $0) }
    }

    private func scratchDefaults(_ name: String) throws -> (String, UserDefaults) {
        let suite = "MobileShowThisIPhoneTests.\(name).\(UUID().uuidString)"
        return (suite, try XCTUnwrap(UserDefaults(suiteName: suite)))
    }
}

/// Stands in for the hosted picker: records what the extension would read from the handoff's
/// suite at the moment the picker would open, and opens nothing.
@MainActor
private final class RecordingBroadcastPicker: MobileBroadcastPickerOpening {
    private let suite: String
    private(set) var opened: [RemoteBroadcastHandoff?] = []

    init(suite: String) {
        self.suite = suite
    }

    func openPicker() -> Bool {
        opened.append(UserDefaults(suiteName: suite).flatMap { RemoteBroadcastHandoff.read(from: $0) })
        return true
    }
}
