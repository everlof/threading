import CoreGraphics
import ThreadingRemoteKit
import XCTest
@testable import Threading

/// What a phone may do with a Mac's simulator is decided in the center, for every message —
/// never by what the phone shows. These drive it with a fake device and a fake socket.
@MainActor
final class SimulatorShareCenterTests: XCTestCase {
    private var suite = ""
    private var store: UserDefaults!
    private var grants: SimulatorPhoneControlGrants!
    private var notifications: NotificationCenter!
    private var resolver: FakeShareResolver!
    private var consent: Bool?
    private var visible = true
    private var center: SimulatorShareCenter!
    private let sessionID = SessionID()
    private let device = SimulatorDeviceID("AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!

    override func setUp() async throws {
        suite = "SimulatorShareCenterTests.\(UUID().uuidString)"
        store = UserDefaults(suiteName: suite)
        notifications = NotificationCenter()
        grants = SimulatorPhoneControlGrants(store: store, notificationCenter: notifications)
        resolver = FakeShareResolver()
        consent = true
        visible = true
        center = SimulatorShareCenter(
            grants: grants,
            isSessionVisible: { [weak self] _ in self?.visible ?? false },
            notificationCenter: notifications,
            touchIdleLimit: .milliseconds(150)
        )
        center.install(resolver) { [weak self] _ in self?.consent }
    }

    override func tearDown() async throws {
        store.removePersistentDomain(forName: suite)
    }

    // MARK: Access

    func testAPhoneWatchesUnlessTheMacAllowsControlAndConsents() {
        let source = resolver.add(device, to: sessionID)
        XCTAssertEqual(center.simulators(for: sessionID, canDrive: true).map(\.access), [.view])

        grants.setPhoneControl(true, for: device)
        XCTAssertEqual(center.simulators(for: sessionID, canDrive: true).map(\.access), [.control])
        XCTAssertEqual(center.simulators(for: sessionID, canDrive: false).map(\.access), [.view],
                       "a phone paired view-only never drives")
        consent = nil
        XCTAssertEqual(center.simulators(for: sessionID, canDrive: true).map(\.access), [.view],
                       "without the Mac's own consent no phone drives")
        consent = true
        XCTAssertEqual(center.simulators(for: sessionID, canDrive: true).first?.name, source.shareDeviceName)
    }

    func testAHiddenChatListsNothing() {
        _ = resolver.add(device, to: sessionID)
        visible = false
        XCTAssertTrue(center.simulators(for: sessionID, canDrive: true).isEmpty)
    }

    func testAndroidDevicesAreNotListedAndTheListIsBounded() {
        for index in 0..<6 {
            _ = resolver.add(SimulatorDeviceID(String(format: "AAAAAAAA-AAAA-AAAA-AAAA-%012d", index))!, to: sessionID)
        }
        _ = resolver.add(SimulatorDeviceID("android-avd:Pixel_8")!, to: sessionID)
        let listed = center.simulators(for: sessionID, canDrive: true)
        XCTAssertEqual(listed.count, RemoteSimulatorShare.maximumListedSimulators)
        XCTAssertFalse(listed.contains { $0.id.hasPrefix("android") })
    }

    // MARK: Physical iPhones

    private let cabledPhone = SharedDeviceID.iPhone(PhysicalDeviceID("00008140-000C208C1108801C")!)

    func testSharedDeviceIDsKeepTheSimulatorWireFormAndPrefixAnIPhone() {
        XCTAssertEqual(SharedDeviceID(device.rawValue), .simulator(device),
                       "a phone built before iPhones were shared still addresses its Simulator")
        XCTAssertEqual(SharedDeviceID("android-avd:Pixel_8"), .simulator(SimulatorDeviceID("android-avd:Pixel_8")!))
        XCTAssertEqual(cabledPhone.rawValue, "iphone:00008140-000C208C1108801C")
        XCTAssertEqual(SharedDeviceID(cabledPhone.rawValue), cabledPhone)
        XCTAssertNil(SharedDeviceID("iphone:"))
        XCTAssertNil(SharedDeviceID("iphone:../../etc"))
        XCTAssertNil(SharedDeviceID("00008140-000C208C1108801C"), "a bare UDID is neither form")
    }

    func testACabledIPhoneIsListedAsAnIPhoneThatIsOnlyWatched() {
        _ = resolver.add(device, to: sessionID)
        _ = resolver.add(cabledPhone, to: sessionID)
        grants.setPhoneControl(true, for: device)

        let listed = center.simulators(for: sessionID, canDrive: true)

        XCTAssertEqual(listed.map(\.id), [device.rawValue, cabledPhone.rawValue])
        XCTAssertEqual(listed.map(\.kind), [.simulator, .iPhone])
        XCTAssertEqual(listed.map(\.access), [.control, .view],
                       "no grant, consent or credential lets a phone drive a physical iPhone")
    }

    func testAnIPhoneViewerWatchesAndEveryTouchIsRefused() throws {
        let source = resolver.add(cabledPhone, to: sessionID)
        let channel = FakeShareChannel()
        XCTAssertTrue(attach(channel, to: cabledPhone, canDrive: true))
        source.show(try picture(width: 60, height: 120, shade: 0.4))
        try waitUntil { channel.frames.count == 1 }

        center.receiveSimulatorMessage(.tap(x: 0.5, y: 0.5), from: channel, canDrive: true)
        center.receiveSimulatorMessage(.touch(.began, x: 0.5, y: 0.5), from: channel, canDrive: true)
        center.drainMessagesForTesting()

        XCTAssertEqual(channel.states.last?.access, .view)
        XCTAssertEqual(channel.refusals, [.viewOnly, .viewOnly])
        XCTAssertTrue(source.taps.isEmpty)
        XCTAssertTrue(source.touches.isEmpty)
    }

    // MARK: Viewing

    func testAViewerHearsItsStateAndGetsPicturesUntilItLeaves() throws {
        let source = resolver.add(device, to: sessionID)
        let channel = FakeShareChannel()
        XCTAssertTrue(attach(channel, canDrive: true))
        center.drainMessagesForTesting()
        XCTAssertEqual(channel.states.last?.status, .live)
        XCTAssertEqual(channel.states.last?.access, .view)
        XCTAssertEqual(source.observers.count, 1, "the viewer keeps the device's frames flowing")

        source.show(try picture(width: 60, height: 120, shade: 0.4))
        try waitUntil { channel.frames.count == 1 }
        XCTAssertEqual(channel.frames.first?.tag, .jpeg)

        center.detachSimulatorViewer(channel)
        XCTAssertTrue(source.observers.isEmpty, "a closed socket gives the frames back")
    }

    func testAViewerThatDecodesVideoGetsAKeyframeAndCanAskForAnother() throws {
        let source = resolver.add(device, to: sessionID)
        let channel = FakeShareChannel()
        XCTAssertTrue(attach(channel, canDrive: false, codecs: [.unknown("av1"), .h264]))
        let still = try picture(width: 120, height: 240, shade: 0.4)
        source.show(still)
        try waitUntil { channel.frames.count == 1 }
        XCTAssertEqual(channel.frames.first?.tag, .h264Key, "video starts with a keyframe")
        let first = try XCTUnwrap(channel.frames.first)
        center.receiveSimulatorMessage(.ack(frame: first.sequence), from: channel, canDrive: false)

        center.receiveSimulatorMessage(.keyframeRequest, from: channel, canDrive: false)
        try waitUntil { channel.frames.contains { $0.sequence != first.sequence && $0.tag == .h264Key } }
        center.detachSimulatorViewer(channel)
    }

    func testAViewerThatListsNoVideoGetsStills() throws {
        let source = resolver.add(device, to: sessionID)
        let channel = FakeShareChannel()
        XCTAssertTrue(attach(channel, canDrive: false, codecs: [.unknown("av1")]))
        source.show(try picture(width: 120, height: 240, shade: 0.4))
        try waitUntil { channel.frames.count == 1 }
        XCTAssertEqual(channel.frames.first?.tag, .jpeg)
        center.receiveSimulatorMessage(.keyframeRequest, from: channel, canDrive: false)
        center.drainMessagesForTesting()
        center.detachSimulatorViewer(channel)
    }

    func testAnUnknownDeviceIsRefusedWithAReason() {
        let channel = FakeShareChannel()
        XCTAssertFalse(attach(channel, canDrive: true))
        center.drainMessagesForTesting()
        XCTAssertEqual(channel.states.last?.status, .ended)
        XCTAssertEqual(channel.states.last?.reason, .removed)
        XCTAssertEqual(channel.closeCodes, [RemoteSimulatorShareClose.ended])
    }

    func testADeviceServesALimitedNumberOfViewers() {
        _ = resolver.add(device, to: sessionID)
        for _ in 0..<SimulatorShareCenter.maximumViewersPerDevice {
            XCTAssertTrue(attach(FakeShareChannel(), canDrive: true))
        }
        let refused = FakeShareChannel()
        XCTAssertFalse(attach(refused, canDrive: true))
        center.drainMessagesForTesting()
        XCTAssertEqual(refused.states.last?.reason, .tooManyViewers)
    }

    func testAViewerEndsWhenItsDeviceLeavesTheWorkspace() {
        let source = resolver.add(device, to: sessionID)
        let channel = FakeShareChannel()
        attach(channel, canDrive: true)
        source.goAway()
        center.drainMessagesForTesting()
        XCTAssertEqual(channel.states.last?.status, .ended)
        XCTAssertEqual(channel.states.last?.reason, .removed)
        XCTAssertEqual(channel.closeCodes, [RemoteSimulatorShareClose.ended])
        XCTAssertTrue(source.observers.isEmpty)
    }

    func testAViewerEndsWhenThePaneSwitchesToAnotherDevice() {
        let source = resolver.add(device, to: sessionID)
        let channel = FakeShareChannel()
        attach(channel, canDrive: true)
        source.shareDeviceID = SimulatorDeviceID("BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB").map(SharedDeviceID.simulator)
        source.changed()
        center.drainMessagesForTesting()
        XCTAssertEqual(channel.states.last?.reason, .removed)
    }

    func testABusyDevicePausesItsViewers() {
        let source = resolver.add(device, to: sessionID)
        let channel = FakeShareChannel()
        attach(channel, canDrive: true)
        source.shareStatus = .busy
        source.changed()
        center.drainMessagesForTesting()
        XCTAssertEqual(channel.states.last?.status, .paused)
        XCTAssertEqual(channel.states.last?.reason, .deviceBusy)
        let count = channel.states.count
        source.changed()
        center.drainMessagesForTesting()
        XCTAssertEqual(channel.states.count, count, "an unchanged state is not sent again")
    }

    // MARK: Touching

    func testAWatchingPhonesTouchIsRefusedOnTheMac() {
        let source = resolver.add(device, to: sessionID)
        let channel = FakeShareChannel()
        attach(channel, canDrive: true)
        center.receiveSimulatorMessage(.tap(x: 0.5, y: 0.5), from: channel, canDrive: true)
        center.receiveSimulatorMessage(.touch(.began, x: 0.5, y: 0.5), from: channel, canDrive: true)
        center.drainMessagesForTesting()
        XCTAssertTrue(source.taps.isEmpty)
        XCTAssertTrue(source.touches.isEmpty)
        XCTAssertEqual(channel.refusals, [.viewOnly, .viewOnly])
    }

    func testAControllingPhoneTapsAndDragsThroughTheSource() {
        grants.setPhoneControl(true, for: device)
        let source = resolver.add(device, to: sessionID)
        let channel = FakeShareChannel()
        attach(channel, canDrive: true)
        center.receiveSimulatorMessage(.tap(x: 0.25, y: 0.75), from: channel, canDrive: true)
        XCTAssertEqual(source.taps, [CGPoint(x: 0.25, y: 0.75)])

        center.receiveSimulatorMessage(.touch(.began, x: 0.1, y: 0.2), from: channel, canDrive: true)
        center.receiveSimulatorMessage(.touch(.moved, x: 0.1, y: 0.4), from: channel, canDrive: true)
        center.receiveSimulatorMessage(.touch(.ended, x: 0.1, y: 0.6), from: channel, canDrive: true)
        XCTAssertEqual(source.touches.map(\.phase), [.began, .moved, .ended])
        XCTAssertNil(source.shareTouchOwner)
        center.drainMessagesForTesting()
        XCTAssertTrue(channel.refusals.isEmpty)
    }

    func testTheCredentialIsCheckedOnEveryMessage() {
        grants.setPhoneControl(true, for: device)
        let source = resolver.add(device, to: sessionID)
        let channel = FakeShareChannel()
        attach(channel, canDrive: true)
        center.receiveSimulatorMessage(.tap(x: 0.5, y: 0.5), from: channel, canDrive: false)
        center.drainMessagesForTesting()
        XCTAssertTrue(source.taps.isEmpty)
        XCTAssertEqual(channel.refusals, [.viewOnly])
        XCTAssertEqual(channel.states.last?.access, .view)
    }

    func testAPointOutsideThePictureIsIgnored() {
        grants.setPhoneControl(true, for: device)
        let source = resolver.add(device, to: sessionID)
        let channel = FakeShareChannel()
        attach(channel, canDrive: true)
        center.receiveSimulatorMessage(.tap(x: 1.5, y: 0.5), from: channel, canDrive: true)
        center.receiveSimulatorMessage(.touch(.began, x: .nan, y: 0.5), from: channel, canDrive: true)
        XCTAssertTrue(source.taps.isEmpty)
        XCTAssertTrue(source.touches.isEmpty)
    }

    func testOneFingerAtATimeAndEveryViewerSeesWhoHoldsIt() {
        grants.setPhoneControl(true, for: device)
        let source = resolver.add(device, to: sessionID)
        let first = FakeShareChannel()
        let second = FakeShareChannel()
        attach(first, canDrive: true)
        attach(second, canDrive: true)

        center.receiveSimulatorMessage(.touch(.began, x: 0.5, y: 0.5), from: first, canDrive: true)
        center.receiveSimulatorMessage(.touch(.began, x: 0.2, y: 0.2), from: second, canDrive: true)
        center.receiveSimulatorMessage(.tap(x: 0.2, y: 0.2), from: second, canDrive: true)
        center.drainMessagesForTesting()
        XCTAssertEqual(second.refusals, [.touchHeld, .touchHeld])
        XCTAssertEqual(first.states.last?.touchHolder, .viewer)
        XCTAssertEqual(second.states.last?.touchHolder, .someoneElse)

        center.receiveSimulatorMessage(.touch(.moved, x: 0.9, y: 0.9), from: second, canDrive: true)
        XCTAssertEqual(source.touches.map(\.phase), [.began, .began],
                       "a move from someone without the finger never reaches the device")
        center.receiveSimulatorMessage(.touch(.ended, x: 0.5, y: 0.6), from: first, canDrive: true)
        center.drainMessagesForTesting()
        XCTAssertEqual(second.states.last?.touchHolder, .nobody)
    }

    func testTakingControlBackLiftsTheFingerAndDowngradesTheViewer() {
        grants.setPhoneControl(true, for: device)
        let source = resolver.add(device, to: sessionID)
        let channel = FakeShareChannel()
        attach(channel, canDrive: true)
        center.receiveSimulatorMessage(.touch(.began, x: 0.5, y: 0.5), from: channel, canDrive: true)
        XCTAssertNotNil(source.shareTouchOwner)

        grants.setPhoneControl(false, for: device)
        center.drainMessagesForTesting()
        XCTAssertNil(source.shareTouchOwner, "the finger is lifted, never left pressed")
        XCTAssertEqual(source.touches.last?.phase, .cancelled)
        XCTAssertEqual(channel.states.last?.access, .view)
    }

    func testAFingerThatStopsMovingIsLiftedByTheMac() async throws {
        grants.setPhoneControl(true, for: device)
        let source = resolver.add(device, to: sessionID)
        let channel = FakeShareChannel()
        attach(channel, canDrive: true)
        center.receiveSimulatorMessage(.touch(.began, x: 0.5, y: 0.5), from: channel, canDrive: true)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(source.shareTouchOwner)
        XCTAssertEqual(source.touches.last?.phase, .cancelled)
    }

    func testLeavingWithAFingerDownLiftsIt() {
        grants.setPhoneControl(true, for: device)
        let source = resolver.add(device, to: sessionID)
        let channel = FakeShareChannel()
        attach(channel, canDrive: true)
        center.receiveSimulatorMessage(.touch(.began, x: 0.5, y: 0.5), from: channel, canDrive: true)
        center.detachSimulatorViewer(channel)
        XCTAssertNil(source.shareTouchOwner)
    }

    func testAcknowledgementsLetTheNextPictureThrough() throws {
        let source = resolver.add(device, to: sessionID)
        let channel = FakeShareChannel()
        attach(channel, canDrive: false)
        source.show(try picture(width: 40, height: 80, shade: 0.1))
        try waitUntil { channel.frames.count == 1 }
        source.show(try picture(width: 40, height: 80, shade: 0.2))
        try waitUntil { channel.frames.count == 2 }

        source.show(try picture(width: 40, height: 80, shade: 0.3))
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(channel.frames.count, 2, "two unacknowledged pictures: the third waits")

        let first = try XCTUnwrap(channel.frames.first)
        center.receiveSimulatorMessage(.ack(frame: first.sequence), from: channel, canDrive: false)
        try waitUntil { channel.frames.count == 3 }
    }

    // MARK: Helpers

    @discardableResult
    private func attach(
        _ channel: FakeShareChannel,
        to deviceID: SharedDeviceID? = nil,
        canDrive: Bool,
        codecs: [RemoteSimulatorCodec] = []
    ) -> Bool {
        center.attachSimulatorViewer(
            channel, sessionID: sessionID, deviceID: deviceID ?? .simulator(device),
            canDrive: canDrive, pixelLongSide: 400, codecs: codecs
        )
    }

    private func waitUntil(timeout: TimeInterval = 3, _ condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out") }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }
}

// MARK: - Fakes

@MainActor
private final class FakeShareResolver: SimulatorShareSourceResolving {
    private var sources: [SessionID: [FakeShareSource]] = [:]

    func add(_ deviceID: SimulatorDeviceID, to sessionID: SessionID) -> FakeShareSource {
        add(SharedDeviceID.simulator(deviceID), to: sessionID)
    }

    func add(_ deviceID: SharedDeviceID, to sessionID: SessionID) -> FakeShareSource {
        let source = FakeShareSource(deviceID: deviceID)
        sources[sessionID, default: []].append(source)
        return source
    }

    func simulatorShareSources(for sessionID: SessionID) -> [any SimulatorShareSource] {
        sources[sessionID] ?? []
    }
}

@MainActor
private final class FakeShareSource: SimulatorShareSource {
    var shareDeviceID: SharedDeviceID?
    var shareDeviceName = "iPhone 17 Pro"
    var shareRuntimeName: String? = "iOS 26.5"
    var shareStatus: SimulatorShareSourceStatus = .live
    var shareTouchOwner: SimulatorShareTouchOwner?
    var observers: [SimulatorShareViewerID: any SimulatorShareSourceObserver] = [:]
    var taps: [CGPoint] = []
    var touches: [(phase: RemoteSimulatorTouchPhase, point: CGPoint)] = []

    init(deviceID: SharedDeviceID) {
        shareDeviceID = deviceID
    }

    func addShareViewer(_ viewer: SimulatorShareViewerID, observer: any SimulatorShareSourceObserver) {
        observers[viewer] = observer
    }

    func removeShareViewer(_ viewer: SimulatorShareViewerID) {
        observers[viewer] = nil
        if shareTouchOwner == .viewer(viewer) { shareTouchOwner = nil }
    }

    func shareTap(
        at point: CGPoint,
        from viewer: SimulatorShareViewerID,
        completion: @escaping @MainActor (SimulatorShareInputOutcome) -> Void
    ) {
        taps.append(point)
        completion(.accepted)
    }

    func shareTouch(
        _ phase: RemoteSimulatorTouchPhase,
        at point: CGPoint,
        from viewer: SimulatorShareViewerID
    ) -> SimulatorShareInputOutcome {
        touches.append((phase, point))
        switch phase {
        case .began:
            if let owner = shareTouchOwner, owner != .viewer(viewer) { return .refused(.touchHeld) }
            shareTouchOwner = .viewer(viewer)
            return .accepted
        case .moved:
            return shareTouchOwner == .viewer(viewer) ? .accepted : .ignored
        case .ended, .cancelled:
            guard shareTouchOwner == .viewer(viewer) else { return .ignored }
            shareTouchOwner = nil
            return .accepted
        case .unknown:
            return .ignored
        }
    }

    func show(_ image: CGImage) {
        observers.values.forEach { $0.shareSource(self, didShow: image) }
    }

    func changed() {
        Array(observers.values).forEach { $0.shareSourceDidChange(self) }
    }

    func goAway() {
        Array(observers.values).forEach { $0.shareSourceDidGoAway(self) }
    }
}

private final class FakeShareChannel: SimulatorShareChannel, @unchecked Sendable {
    private let lock = NSLock()
    private var sentTexts: [String] = []
    private var sentBinaries: [Data] = []
    private var closes: [UInt16] = []

    func sendText(_ text: String) {
        lock.lock(); sentTexts.append(text); lock.unlock()
    }

    func sendBinary(_ data: Data) {
        lock.lock(); sentBinaries.append(data); lock.unlock()
    }

    func sendClose(code: UInt16, reason: String) {
        lock.lock(); closes.append(code); lock.unlock()
    }

    var states: [RemoteSimulatorStateDTO] {
        texts.compactMap { try? JSONDecoder().decode(RemoteSimulatorStateDTO.self, from: Data($0.utf8)) }
            .filter { $0.type == RemoteSimulatorMessageType.state.rawValue }
    }

    var refusals: [RemoteSimulatorRefusal] {
        texts.compactMap { try? JSONDecoder().decode(RemoteSimulatorRefusedDTO.self, from: Data($0.utf8)) }
            .filter { $0.type == RemoteSimulatorMessageType.refused.rawValue }
            .map(\.refusal)
    }

    var frames: [RemoteSimulatorFrame] {
        lock.lock(); defer { lock.unlock() }
        return sentBinaries.compactMap(RemoteSimulatorFrame.init(data:))
    }

    var closeCodes: [UInt16] {
        lock.lock(); defer { lock.unlock() }
        return closes
    }

    private var texts: [String] {
        lock.lock(); defer { lock.unlock() }
        return sentTexts
    }
}
