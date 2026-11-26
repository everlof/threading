import CoreGraphics
import ThreadingRemoteKit
import ThreadingScreenKit
import XCTest
@testable import Threading

/// Threading's half of screen sharing: what a phone addresses is checked against Threading's own
/// ids, a chat the door may not show offers nothing, and a viewer drives a Simulator only while
/// the Mac's phone control grant and its own control consent both allow it. The core's rules are
/// tested in `ThreadingScreenKitTests`.
@MainActor
final class ScreenSharingHostTests: XCTestCase {
    private var suite = ""
    private var store: UserDefaults!
    private var grants: SimulatorPhoneControlGrants!
    private var notifications: NotificationCenter!
    private var windows: FakeSessionScreens!
    private var consent: Bool?
    private var visible = true
    private var host: ScreenSharingHost!
    private let sessionID = SessionID()
    private let device = SimulatorDeviceID("AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!
    private let phone = PhysicalDeviceID("00008140-000C208C1108801C")!

    override func setUp() async throws {
        suite = "ScreenSharingHostTests.\(UUID().uuidString)"
        store = UserDefaults(suiteName: suite)
        notifications = NotificationCenter()
        grants = SimulatorPhoneControlGrants(store: store, notificationCenter: notifications)
        windows = FakeSessionScreens()
        consent = true
        visible = true
        host = ScreenSharingHost(
            grants: grants,
            isSessionVisible: { [weak self] _ in self?.visible ?? false },
            notificationCenter: notifications
        )
        host.install(windows) { [weak self] _ in self?.consent }
    }

    override func tearDown() async throws {
        store.removePersistentDomain(forName: suite)
    }

    // MARK: Ids

    func testAddressesKeepTheSimulatorWireFormAndPrefixAnIPhone() {
        XCTAssertEqual(SharedScreenID(validating: device.rawValue), .simulator(device.rawValue),
                       "a phone built before iPhones were shared still addresses its Simulator")
        XCTAssertEqual(SharedScreenID(validating: device.rawValue.lowercased()), SharedScreenID(simulator: device),
                       "a UDID is read the way the workspace stores it")
        XCTAssertEqual(SharedScreenID(validating: "android-avd:Pixel_8"), .android("android-avd:Pixel_8"))
        XCTAssertNil(SharedScreenID(validating: "android-avd:Pixel_8").flatMap(\.listedKind),
                     "an Android member is addressable and offered to no phone yet")
        XCTAssertEqual(SharedScreenID(iPhone: phone).rawValue, "iphone:00008140-000C208C1108801C")
        XCTAssertEqual(SharedScreenID(validating: "iphone:00008140-000C208C1108801C"), SharedScreenID(iPhone: phone))
        XCTAssertNil(SharedScreenID(validating: "iphone:"))
        XCTAssertNil(SharedScreenID(validating: "iphone:../../etc"))
        XCTAssertNil(SharedScreenID(validating: "00008140-000C208C1108801C"), "a bare UDID is neither form")
    }

    func testAScreenGivesBackTheWorkspaceMemberItIs() {
        XCTAssertEqual(SharedScreenID(simulator: device).simulatorDeviceID, device)
        XCTAssertEqual(SharedScreenID(validating: "android-usb:R5CT1234")?.simulatorDeviceID,
                       SimulatorDeviceID("android-usb:R5CT1234"))
        XCTAssertNil(SharedScreenID(iPhone: phone).simulatorDeviceID, "a physical iPhone is never a member")
        XCTAssertEqual(SessionID(ScreenOwnerID(sessionID)), sessionID)
    }

    // MARK: Access

    func testAPhoneDrivesOnlyWhileTheMacAllowsPhoneControlAndConsents() {
        _ = windows.add(SharedScreenID(simulator: device), to: sessionID)
        XCTAssertEqual(host.screens(for: sessionID, canDrive: true).map(\.access), [.view])

        grants.setPhoneControl(true, for: device)
        XCTAssertEqual(host.screens(for: sessionID, canDrive: true).map(\.access), [.control])
        consent = nil
        XCTAssertEqual(host.screens(for: sessionID, canDrive: true).map(\.access), [.view],
                       "without the Mac's own consent no phone drives")
        consent = true
        XCTAssertEqual(host.screens(for: sessionID, canDrive: false).map(\.access), [.view],
                       "a phone paired view-only never drives")
    }

    func testACabledIPhoneIsOnlyWatched() {
        _ = windows.add(SharedScreenID(iPhone: phone), to: sessionID, traits: SharedScreenTraits(input: .none))
        let listed = host.screens(for: sessionID, canDrive: true)
        XCTAssertEqual(listed.map(\.kind), [.iPhone])
        XCTAssertEqual(listed.map(\.access), [.view])
    }

    func testAChatTheDoorMayNotShowOffersNothing() {
        _ = windows.add(SharedScreenID(simulator: device), to: sessionID)
        visible = false
        XCTAssertTrue(host.screens(for: sessionID, canDrive: true).isEmpty)
        let channel = RecordingChannel()
        XCTAssertFalse(host.attachScreenViewer(
            channel, sessionID: sessionID, screenID: SharedScreenID(simulator: device),
            canDrive: true, pixelLongSide: 400, codecs: []
        ))
        host.drainMessagesForTesting()
        XCTAssertEqual(channel.states.last?.reason, .removed)
    }

    func testTakingPhoneControlBackLiftsTheFingerAndTellsTheChat() {
        grants.setPhoneControl(true, for: device)
        let source = windows.add(SharedScreenID(simulator: device), to: sessionID)
        var changed: [SessionID] = []
        host.onScreensChanged = { changed.append($0) }
        let channel = RecordingChannel()
        XCTAssertTrue(host.attachScreenViewer(
            channel, sessionID: sessionID, screenID: SharedScreenID(simulator: device),
            canDrive: true, pixelLongSide: 400, codecs: []
        ))
        host.receiveScreenMessage(.touch(.began, x: 0.5, y: 0.5), from: channel, canDrive: true)
        XCTAssertNotNil(source.shareTouchOwner)

        grants.setPhoneControl(false, for: device)
        host.drainMessagesForTesting()
        XCTAssertNil(source.shareTouchOwner, "the finger is lifted, never left pressed")
        XCTAssertEqual(channel.states.last?.access, .view)
        XCTAssertEqual(changed, [sessionID])
        host.detachScreenViewer(channel)
    }

    func testAChatsScreensChangingReachesTheDoor() {
        var changed: [SessionID] = []
        host.onScreensChanged = { changed.append($0) }
        host.screensChanged(in: sessionID)
        XCTAssertEqual(changed, [sessionID])
    }
}

// MARK: - Fakes

@MainActor
private final class FakeSessionScreens: SessionScreensResolving {
    private var sources: [SessionID: [FakeScreen]] = [:]

    func add(
        _ screen: SharedScreenID,
        to sessionID: SessionID,
        traits: SharedScreenTraits = SharedScreenTraits(input: .oneFinger)
    ) -> FakeScreen {
        let source = FakeScreen(screen: screen, traits: traits)
        sources[sessionID, default: []].append(source)
        return source
    }

    func sharedScreens(in sessionID: SessionID) -> [any SharedScreenSource] {
        sources[sessionID] ?? []
    }
}

@MainActor
private final class FakeScreen: SharedScreenSource {
    let shareScreenID: SharedScreenID?
    let shareScreenName = "iPhone 17 Pro"
    let shareRuntimeName: String? = "iOS 26.5"
    let shareStatus: SharedScreenStatus = .live
    let shareTraits: SharedScreenTraits
    var shareTouchOwner: SharedScreenTouchOwner?

    init(screen: SharedScreenID, traits: SharedScreenTraits) {
        shareScreenID = screen
        shareTraits = traits
    }

    func addShareConsumer(_ viewer: SharedScreenConsumerID, consumer: any SharedScreenConsumer) {}

    func removeShareConsumer(_ viewer: SharedScreenConsumerID) {
        if shareTouchOwner == .viewer(viewer) { shareTouchOwner = nil }
    }

    func shareTap(
        at point: CGPoint,
        from viewer: SharedScreenConsumerID,
        completion: @escaping @MainActor (SharedScreenInputOutcome) -> Void
    ) {
        completion(.accepted)
    }

    func shareTouch(
        _ phase: RemoteSimulatorTouchPhase,
        at point: CGPoint,
        from viewer: SharedScreenConsumerID
    ) -> SharedScreenInputOutcome {
        switch phase {
        case .began:
            shareTouchOwner = .viewer(viewer)
        case .ended, .cancelled:
            shareTouchOwner = nil
        case .moved, .unknown:
            break
        }
        return .accepted
    }
}

private final class RecordingChannel: ScreenShareChannel, @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []

    func sendText(_ text: String) {
        lock.lock(); texts.append(text); lock.unlock()
    }

    func sendBinary(_ data: Data) {}

    func sendClose(code: UInt16, reason: String) {}

    var states: [RemoteSimulatorStateDTO] {
        lock.lock(); defer { lock.unlock() }
        return texts.compactMap { try? JSONDecoder().decode(RemoteSimulatorStateDTO.self, from: Data($0.utf8)) }
            .filter { $0.type == RemoteSimulatorMessageType.state.rawValue }
    }
}
