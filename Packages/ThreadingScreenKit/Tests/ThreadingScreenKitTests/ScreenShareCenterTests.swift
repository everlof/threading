import CoreGraphics
import ThreadingRemoteKit
import XCTest
@testable import ThreadingScreenKit

/// What a viewer may do with a screen is decided in the center, for every message, never by what
/// the viewer shows. These drive it with a fake screen, a fake socket and a fake host whose answer
/// for control is a set of screens.
@MainActor
final class ScreenShareCenterTests: XCTestCase {
    private var resolver: FakeScreenResolver!
    /// The host's half of control: the screens it lets viewers drive.
    private var hostAllowsControl: Set<SharedScreenID> = []
    private var center: ScreenShareCenter!
    private let owner = ScreenOwnerID("chat")
    private let screen = SharedScreenID.simulator("AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")
    private let cabledPhone = SharedScreenID.iPhone("00008140-000C208C1108801C")

    override func setUp() async throws {
        resolver = FakeScreenResolver()
        hostAllowsControl = []
        center = ScreenShareCenter(touchIdleLimit: .milliseconds(150))
        center.install(resolver) { [weak self] in self?.hostAllowsControl.contains($0) ?? false }
    }

    // MARK: Access

    func testAViewerWatchesUnlessTheHostAllowsControlAndTheCredentialDrives() {
        let source = resolver.add(screen, to: owner)
        XCTAssertEqual(center.screens(for: owner, canDrive: true).map(\.access), [.view])

        hostAllowsControl.insert(screen)
        XCTAssertEqual(center.screens(for: owner, canDrive: true).map(\.access), [.control])
        XCTAssertEqual(center.screens(for: owner, canDrive: false).map(\.access), [.view],
                       "a phone paired view-only never drives")
        XCTAssertEqual(center.screens(for: owner, canDrive: true).first?.name, source.shareScreenName)
    }

    func testAnOwnerWithNoScreensListsNothingAndServesNothing() {
        let channel = FakeShareChannel()
        XCTAssertTrue(center.screens(for: owner, canDrive: true).isEmpty)
        XCTAssertFalse(attach(channel, canDrive: true))
        center.drainMessagesForTesting()
        XCTAssertEqual(channel.states.last?.reason, .removed)
    }

    func testScreensNoViewerIsOfferedAreNotListedAndTheListIsBounded() {
        for index in 0..<6 {
            _ = resolver.add(.simulator(String(format: "AAAAAAAA-AAAA-AAAA-AAAA-%012d", index)), to: owner)
        }
        _ = resolver.add(.android("android-avd:Pixel_8"), to: owner)
        let listed = center.screens(for: owner, canDrive: true)
        XCTAssertEqual(listed.count, RemoteSimulatorShare.maximumListedSimulators)
        XCTAssertFalse(listed.contains { $0.id.hasPrefix("android") })
    }

    // MARK: Screens that take no input

    func testAScreenThatTakesNoInputIsListedForWatchingOnly() {
        _ = resolver.add(screen, to: owner)
        _ = resolver.add(cabledPhone, to: owner, traits: SharedScreenTraits(input: .none))
        hostAllowsControl = [screen, cabledPhone]

        let listed = center.screens(for: owner, canDrive: true)

        XCTAssertEqual(listed.map(\.id), [screen.rawValue, "iphone:00008140-000C208C1108801C"])
        XCTAssertEqual(listed.map(\.kind), [.simulator, .iPhone])
        XCTAssertEqual(listed.map(\.access), [.control, .view],
                       "no host answer or credential lets a viewer drive a screen that takes no input")
    }

    func testEveryTouchOnAScreenThatTakesNoInputIsRefused() throws {
        hostAllowsControl = [cabledPhone]
        let source = resolver.add(cabledPhone, to: owner, traits: SharedScreenTraits(input: .none))
        let channel = FakeShareChannel()
        XCTAssertTrue(attach(channel, to: cabledPhone, canDrive: true))
        source.show(try picture(width: 60, height: 120, shade: 0.4))
        try waitUntil { channel.frames.count == 1 }

        center.receive(.tap(x: 0.5, y: 0.5), from: channel, canDrive: true)
        center.receive(.touch(.began, x: 0.5, y: 0.5), from: channel, canDrive: true)
        center.drainMessagesForTesting()

        XCTAssertEqual(channel.states.last?.access, .view)
        XCTAssertEqual(channel.refusals, [.viewOnly, .viewOnly])
        XCTAssertTrue(source.taps.isEmpty)
        XCTAssertTrue(source.touches.isEmpty)
    }

    // MARK: Viewing

    func testAViewerHearsItsStateAndGetsPicturesUntilItLeaves() throws {
        let source = resolver.add(screen, to: owner)
        let channel = FakeShareChannel()
        XCTAssertTrue(attach(channel, canDrive: true))
        center.drainMessagesForTesting()
        XCTAssertEqual(channel.states.last?.status, .live)
        XCTAssertEqual(channel.states.last?.access, .view)
        XCTAssertEqual(source.consumers.count, 1, "the viewer keeps the screen's pictures flowing")

        source.show(try picture(width: 60, height: 120, shade: 0.4))
        try waitUntil { channel.frames.count == 1 }
        XCTAssertEqual(channel.frames.first?.tag, .jpeg)

        center.detachViewer(channel)
        XCTAssertTrue(source.consumers.isEmpty, "a closed socket gives the pictures back")
    }

    func testAViewerThatDecodesVideoGetsAKeyframeAndCanAskForAnother() throws {
        let source = resolver.add(screen, to: owner)
        let channel = FakeShareChannel()
        XCTAssertTrue(attach(channel, canDrive: false, codecs: [.unknown("av1"), .h264]))
        let still = try picture(width: 120, height: 240, shade: 0.4)
        source.show(still)
        try waitUntil { channel.frames.count == 1 }
        XCTAssertEqual(channel.frames.first?.tag, .h264Key, "video starts with a keyframe")
        let first = try XCTUnwrap(channel.frames.first)
        center.receive(.ack(frame: first.sequence), from: channel, canDrive: false)

        center.receive(.keyframeRequest, from: channel, canDrive: false)
        try waitUntil { channel.frames.contains { $0.sequence != first.sequence && $0.tag == .h264Key } }
        center.detachViewer(channel)
    }

    func testAViewerThatListsNoVideoGetsStills() throws {
        let source = resolver.add(screen, to: owner)
        let channel = FakeShareChannel()
        XCTAssertTrue(attach(channel, canDrive: false, codecs: [.unknown("av1")]))
        source.show(try picture(width: 120, height: 240, shade: 0.4))
        try waitUntil { channel.frames.count == 1 }
        XCTAssertEqual(channel.frames.first?.tag, .jpeg)
        center.receive(.keyframeRequest, from: channel, canDrive: false)
        center.drainMessagesForTesting()
        center.detachViewer(channel)
    }

    func testAScreenTheHostExcludesIsNeitherListedNorServedToThatViewer() {
        _ = resolver.add(screen, to: owner)
        _ = resolver.add(cabledPhone, to: owner, traits: SharedScreenTraits(input: .none))

        XCTAssertEqual(center.screens(for: owner, canDrive: true, excluding: [cabledPhone]).map(\.id), [screen.rawValue])
        let excluded = FakeShareChannel()
        XCTAssertFalse(center.attachViewer(
            excluded, owner: owner, screen: cabledPhone, canDrive: true, pixelLongSide: 400, excluding: [cabledPhone]
        ))
        center.drainMessagesForTesting()
        XCTAssertEqual(excluded.states.last?.reason, .removed, "refused as a screen the owner does not show")
        XCTAssertEqual(excluded.closeCodes, [RemoteSimulatorShareClose.ended])

        XCTAssertEqual(center.screens(for: owner, canDrive: true).map(\.id), [screen.rawValue, cabledPhone.rawValue],
                       "another viewer still sees it")
        let other = FakeShareChannel()
        XCTAssertTrue(attach(other, to: cabledPhone, canDrive: true))
        center.detachViewer(other)
    }

    func testAnUnknownScreenIsRefusedWithAReason() {
        let channel = FakeShareChannel()
        XCTAssertFalse(attach(channel, canDrive: true))
        center.drainMessagesForTesting()
        XCTAssertEqual(channel.states.last?.status, .ended)
        XCTAssertEqual(channel.states.last?.reason, .removed)
        XCTAssertEqual(channel.closeCodes, [RemoteSimulatorShareClose.ended])
    }

    func testAScreenServesALimitedNumberOfViewers() {
        _ = resolver.add(screen, to: owner)
        for _ in 0..<ScreenShareCenter.maximumViewersPerScreen {
            XCTAssertTrue(attach(FakeShareChannel(), canDrive: true))
        }
        let refused = FakeShareChannel()
        XCTAssertFalse(attach(refused, canDrive: true))
        center.drainMessagesForTesting()
        XCTAssertEqual(refused.states.last?.reason, .tooManyViewers)
    }

    func testAViewerEndsWhenItsScreenGoesAway() {
        let source = resolver.add(screen, to: owner)
        let channel = FakeShareChannel()
        attach(channel, canDrive: true)
        source.goAway()
        center.drainMessagesForTesting()
        XCTAssertEqual(channel.states.last?.status, .ended)
        XCTAssertEqual(channel.states.last?.reason, .removed)
        XCTAssertEqual(channel.closeCodes, [RemoteSimulatorShareClose.ended])
        XCTAssertTrue(source.consumers.isEmpty)
    }

    func testAViewerEndsWhenThePaneSwitchesToAnotherScreen() {
        let source = resolver.add(screen, to: owner)
        let channel = FakeShareChannel()
        attach(channel, canDrive: true)
        source.shareScreenID = .simulator("BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")
        source.changed()
        center.drainMessagesForTesting()
        XCTAssertEqual(channel.states.last?.reason, .removed)
    }

    func testAViewerEndsWhenItsScreenChangesWhatItTakes() {
        let source = resolver.add(screen, to: owner)
        let channel = FakeShareChannel()
        attach(channel, canDrive: true)
        source.shareTraits = SharedScreenTraits(input: .none)
        source.changed()
        center.drainMessagesForTesting()
        XCTAssertEqual(channel.states.last?.status, .ended)
        XCTAssertEqual(channel.states.last?.reason, .removed)
    }

    func testABusyScreenPausesItsViewers() {
        let source = resolver.add(screen, to: owner)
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

    func testAWatchingViewersTouchIsRefused() {
        let source = resolver.add(screen, to: owner)
        let channel = FakeShareChannel()
        attach(channel, canDrive: true)
        center.receive(.tap(x: 0.5, y: 0.5), from: channel, canDrive: true)
        center.receive(.touch(.began, x: 0.5, y: 0.5), from: channel, canDrive: true)
        center.drainMessagesForTesting()
        XCTAssertTrue(source.taps.isEmpty)
        XCTAssertTrue(source.touches.isEmpty)
        XCTAssertEqual(channel.refusals, [.viewOnly, .viewOnly])
    }

    func testAControllingViewerTapsAndDragsThroughTheSource() {
        hostAllowsControl.insert(screen)
        let source = resolver.add(screen, to: owner)
        let channel = FakeShareChannel()
        attach(channel, canDrive: true)
        center.receive(.tap(x: 0.25, y: 0.75), from: channel, canDrive: true)
        XCTAssertEqual(source.taps, [CGPoint(x: 0.25, y: 0.75)])

        center.receive(.touch(.began, x: 0.1, y: 0.2), from: channel, canDrive: true)
        center.receive(.touch(.moved, x: 0.1, y: 0.4), from: channel, canDrive: true)
        center.receive(.touch(.ended, x: 0.1, y: 0.6), from: channel, canDrive: true)
        XCTAssertEqual(source.touches.map(\.phase), [.began, .moved, .ended])
        XCTAssertNil(source.shareTouchOwner)
        center.drainMessagesForTesting()
        XCTAssertTrue(channel.refusals.isEmpty)
    }

    func testTheCredentialIsCheckedOnEveryMessage() {
        hostAllowsControl.insert(screen)
        let source = resolver.add(screen, to: owner)
        let channel = FakeShareChannel()
        attach(channel, canDrive: true)
        center.receive(.tap(x: 0.5, y: 0.5), from: channel, canDrive: false)
        center.drainMessagesForTesting()
        XCTAssertTrue(source.taps.isEmpty)
        XCTAssertEqual(channel.refusals, [.viewOnly])
        XCTAssertEqual(channel.states.last?.access, .view)
    }

    func testAPointOutsideThePictureIsIgnored() {
        hostAllowsControl.insert(screen)
        let source = resolver.add(screen, to: owner)
        let channel = FakeShareChannel()
        attach(channel, canDrive: true)
        center.receive(.tap(x: 1.5, y: 0.5), from: channel, canDrive: true)
        center.receive(.touch(.began, x: .nan, y: 0.5), from: channel, canDrive: true)
        XCTAssertTrue(source.taps.isEmpty)
        XCTAssertTrue(source.touches.isEmpty)
    }

    func testOneFingerAtATimeAndEveryViewerSeesWhoHoldsIt() {
        hostAllowsControl.insert(screen)
        let source = resolver.add(screen, to: owner)
        let first = FakeShareChannel()
        let second = FakeShareChannel()
        attach(first, canDrive: true)
        attach(second, canDrive: true)

        center.receive(.touch(.began, x: 0.5, y: 0.5), from: first, canDrive: true)
        center.receive(.touch(.began, x: 0.2, y: 0.2), from: second, canDrive: true)
        center.receive(.tap(x: 0.2, y: 0.2), from: second, canDrive: true)
        center.drainMessagesForTesting()
        XCTAssertEqual(second.refusals, [.touchHeld, .touchHeld])
        XCTAssertEqual(first.states.last?.touchHolder, .viewer)
        XCTAssertEqual(second.states.last?.touchHolder, .someoneElse)

        center.receive(.touch(.moved, x: 0.9, y: 0.9), from: second, canDrive: true)
        XCTAssertEqual(source.touches.map(\.phase), [.began, .began],
                       "a move from someone without the finger never reaches the screen")
        center.receive(.touch(.ended, x: 0.5, y: 0.6), from: first, canDrive: true)
        center.drainMessagesForTesting()
        XCTAssertEqual(second.states.last?.touchHolder, .nobody)
    }

    func testTakingControlBackLiftsTheFingerDowngradesTheViewerAndTellsItsOwner() {
        hostAllowsControl.insert(screen)
        let source = resolver.add(screen, to: owner)
        let channel = FakeShareChannel()
        var changedOwners: [ScreenOwnerID] = []
        center.onScreensChanged = { changedOwners.append($0) }
        attach(channel, canDrive: true)
        center.receive(.touch(.began, x: 0.5, y: 0.5), from: channel, canDrive: true)
        XCTAssertNotNil(source.shareTouchOwner)

        hostAllowsControl.remove(screen)
        center.viewerControlChanged(for: screen)
        center.drainMessagesForTesting()
        XCTAssertNil(source.shareTouchOwner, "the finger is lifted, never left pressed")
        XCTAssertEqual(source.touches.last?.phase, .cancelled)
        XCTAssertEqual(channel.states.last?.access, .view)
        XCTAssertEqual(changedOwners, [owner])
    }

    func testAFingerThatStopsMovingIsLifted() async throws {
        hostAllowsControl.insert(screen)
        let source = resolver.add(screen, to: owner)
        let channel = FakeShareChannel()
        attach(channel, canDrive: true)
        center.receive(.touch(.began, x: 0.5, y: 0.5), from: channel, canDrive: true)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(source.shareTouchOwner)
        XCTAssertEqual(source.touches.last?.phase, .cancelled)
    }

    func testLeavingWithAFingerDownLiftsIt() {
        hostAllowsControl.insert(screen)
        let source = resolver.add(screen, to: owner)
        let channel = FakeShareChannel()
        attach(channel, canDrive: true)
        center.receive(.touch(.began, x: 0.5, y: 0.5), from: channel, canDrive: true)
        center.detachViewer(channel)
        XCTAssertNil(source.shareTouchOwner)
    }

    func testAcknowledgementsLetTheNextPictureThrough() throws {
        let source = resolver.add(screen, to: owner)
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
        center.receive(.ack(frame: first.sequence), from: channel, canDrive: false)
        try waitUntil { channel.frames.count == 3 }
    }

    // MARK: Helpers

    @discardableResult
    private func attach(
        _ channel: FakeShareChannel,
        to screen: SharedScreenID? = nil,
        canDrive: Bool,
        codecs: [RemoteSimulatorCodec] = []
    ) -> Bool {
        center.attachViewer(
            channel, owner: owner, screen: screen ?? self.screen,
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
private final class FakeScreenResolver: SharedScreenResolving {
    private var sources: [ScreenOwnerID: [FakeScreenSource]] = [:]

    func add(
        _ screen: SharedScreenID,
        to owner: ScreenOwnerID,
        traits: SharedScreenTraits = SharedScreenTraits(input: .oneFinger)
    ) -> FakeScreenSource {
        let source = FakeScreenSource(screen: screen, traits: traits)
        sources[owner, default: []].append(source)
        return source
    }

    func sharedScreens(for owner: ScreenOwnerID) -> [any SharedScreenSource] {
        sources[owner] ?? []
    }
}

@MainActor
private final class FakeScreenSource: SharedScreenSource {
    var shareScreenID: SharedScreenID?
    var shareScreenName = "iPhone 17 Pro"
    var shareRuntimeName: String? = "iOS 26.5"
    var shareStatus: SharedScreenStatus = .live
    var shareTraits: SharedScreenTraits
    var shareTouchOwner: SharedScreenTouchOwner?
    var consumers: [SharedScreenConsumerID: any SharedScreenConsumer] = [:]
    var taps: [CGPoint] = []
    var touches: [(phase: RemoteSimulatorTouchPhase, point: CGPoint)] = []

    init(screen: SharedScreenID, traits: SharedScreenTraits) {
        shareScreenID = screen
        shareTraits = traits
    }

    func addShareConsumer(_ viewer: SharedScreenConsumerID, consumer: any SharedScreenConsumer) {
        consumers[viewer] = consumer
    }

    func removeShareConsumer(_ viewer: SharedScreenConsumerID) {
        consumers[viewer] = nil
        if shareTouchOwner == .viewer(viewer) { shareTouchOwner = nil }
    }

    func shareTap(
        at point: CGPoint,
        from viewer: SharedScreenConsumerID,
        completion: @escaping @MainActor (SharedScreenInputOutcome) -> Void
    ) {
        taps.append(point)
        completion(.accepted)
    }

    func shareTouch(
        _ phase: RemoteSimulatorTouchPhase,
        at point: CGPoint,
        from viewer: SharedScreenConsumerID
    ) -> SharedScreenInputOutcome {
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
        consumers.values.forEach { $0.shareSource(self, didShow: image, at: .now) }
    }

    func changed() {
        Array(consumers.values).forEach { $0.shareSourceDidChange(self) }
    }

    func goAway() {
        Array(consumers.values).forEach { $0.shareSourceDidGoAway(self) }
    }
}

private final class FakeShareChannel: ScreenShareChannel, @unchecked Sendable {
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
