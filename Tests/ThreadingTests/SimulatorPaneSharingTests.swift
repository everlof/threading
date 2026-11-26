import AppKit
import ThreadingRemoteKit
import ThreadingScreenKit
import ThreadingSimulatorKit
import XCTest
@testable import Threading

/// A phone watching a device is one more viewer of the pane's own stream: it holds frames flowing
/// while the pane is hidden, reaches the device only through the pane's input path, and holds the
/// device's one finger the way the person at the Mac does. What every screen promises its
/// consumers is `SharedScreenSourceContract`'s; the rest is the Simulator's own.
@MainActor
final class SimulatorPaneSharingTests: HostedStoreTestCase {
    func testTheSimulatorPaneKeepsTheSharedScreenContract() async throws {
        try await SharedScreenSourceContract.verify(SimulatorPaneFixture())
    }

    func testTheLastSecondsFollowRecordingInTheMenuAndShowInTheStatusLine() async throws {
        let (pane, _) = try await readyPane()
        let titles = pane.screenMenuEntries(
            for: SimulatorScreenView.ContextMenuRequest(anchor: .control, point: nil, noteID: nil),
            includesNotes: true
        ).menuTitles
        let keep = try XCTUnwrap(titles.firstIndex(of: "Keep the Last 30 Seconds"))
        XCTAssertEqual(titles[keep + 1], "Send Last 30 Seconds")

        pane.toggleKeepingLastSeconds()
        defer { if pane.isKeepingLastSeconds { pane.toggleKeepingLastSeconds() } }
        XCTAssertTrue(pane.isKeepingLastSeconds)
        XCTAssertTrue(pane.statusForTesting.contains("Keeping the last 30 seconds"))
        pane.toggleKeepingLastSeconds()
        XCTAssertFalse(pane.statusForTesting.contains("Keeping the last 30 seconds"))
    }

    func testALiveFrameKeepsTheTimeTheHelperCapturedIt() async throws {
        let (pane, stream) = try await readyPane()
        let watcher = RecordingScreenConsumer()
        pane.addShareConsumer(SharedScreenConsumerID(), consumer: watcher)
        let captured = SharedScreenTime(uptimeNanoseconds: DispatchTime.now().uptimeNanoseconds - 40_000_000)
        stream.session.yield(try picture(width: 30, height: 60, shade: 0.4), capturedAt: captured)
        try await eventually { watcher.pictures.last?.time == captured }

        let shown = watcher.pictures.count
        let future = SharedScreenTime(uptimeNanoseconds: DispatchTime.now().uptimeNanoseconds + 10_000_000_000)
        stream.session.yield(try picture(width: 30, height: 60, shade: 0.5), capturedAt: future)
        try await eventually { watcher.pictures.count > shown }
        XCTAssertLessThanOrEqual(try XCTUnwrap(watcher.pictures.last?.time), .now,
                                 "a stamp from the future is not a capture time")
    }

    func testAPhonesFingerIsNeverLiftedByAnotherTouchOrAnAgent() async throws {
        let (pane, stream) = try await readyPane()
        let phone = SharedScreenConsumerID()
        let other = SharedScreenConsumerID()
        pane.addShareConsumer(phone, consumer: RecordingScreenConsumer())
        pane.addShareConsumer(other, consumer: RecordingScreenConsumer())

        XCTAssertEqual(pane.shareTraits.input, .oneFinger)
        XCTAssertEqual(pane.shareTouch(.began, at: CGPoint(x: 0.5, y: 0.5), from: phone), .accepted)
        XCTAssertEqual(pane.shareTouchOwner, .viewer(phone))
        XCTAssertEqual(pane.shareTouch(.began, at: CGPoint(x: 0.2, y: 0.2), from: other), .refused(.touchHeld))
        XCTAssertEqual(pane.shareTouch(.moved, at: CGPoint(x: 0.2, y: 0.2), from: other), .ignored)

        let agent = expectation(description: "the agent hears why")
        pane.sendInputForAgent(.tap(x: 0.1, y: 0.1)) { result in
            if case .failure(let message) = result, message.contains("touching") { agent.fulfill() }
        }
        await fulfillment(of: [agent], timeout: 2)

        try await eventually { stream.session.inputs.contains { $0 == "touch.began" } }
        XCTAssertEqual(pane.shareTouch(.ended, at: CGPoint(x: 0.5, y: 0.6), from: phone), .accepted)
        XCTAssertNil(pane.shareTouchOwner)
        try await eventually { stream.session.inputs.contains { $0 == "touch.ended" } }
        XCTAssertFalse(stream.session.inputs.contains("tap"), "the agent's tap never reached the device")
    }

    func testAPhoneThatLeavesWithItsFingerDownLiftsIt() async throws {
        let (pane, stream) = try await readyPane()
        let phone = SharedScreenConsumerID()
        pane.addShareConsumer(phone, consumer: RecordingScreenConsumer())
        XCTAssertEqual(pane.shareTouch(.began, at: CGPoint(x: 0.5, y: 0.5), from: phone), .accepted)
        try await eventually { stream.session.inputs.contains("touch.began") }

        pane.removeShareConsumer(phone)
        XCTAssertNil(pane.shareTouchOwner)
        try await eventually { stream.session.inputs.contains("touch.cancelled") }
    }

    func testHidingThePaneOnTheMacLeavesAPhonesFingerDown() async throws {
        let (pane, _) = try await readyPane()
        let phone = SharedScreenConsumerID()
        pane.addShareConsumer(phone, consumer: RecordingScreenConsumer())
        XCTAssertEqual(pane.shareTouch(.began, at: CGPoint(x: 0.5, y: 0.5), from: phone), .accepted)
        pane.setPresented(false)
        XCTAssertEqual(pane.shareTouchOwner, .viewer(phone), "switching tabs on the Mac is not the phone lifting")
    }

    func testAPhoneTapGoesThroughThePanesConsentedPath() async throws {
        let (pane, stream) = try await readyPane()
        let phone = SharedScreenConsumerID()
        pane.addShareConsumer(phone, consumer: RecordingScreenConsumer())
        let tapped = expectation(description: "accepted")
        pane.shareTap(at: CGPoint(x: 0.3, y: 0.7), from: phone) { outcome in
            if outcome == .accepted { tapped.fulfill() }
        }
        await fulfillment(of: [tapped], timeout: 2)
        XCTAssertTrue(stream.session.inputs.contains("tap"))
    }

    // MARK: Fixture

    private func readyPane() async throws -> (SimulatorPaneViewController, SharingStreamCoordinatorFake) {
        let stream = SharingStreamCoordinatorFake()
        let pane = SimulatorPaneViewController(
            control: SharingControlFake(),
            streamCoordinator: stream,
            inputAuthorizer: GrantingAuthorizer()
        )
        _ = pane.view
        pane.setPresented(true)
        try await eventually { pane.shareStatus == .live }
        return (pane, stream)
    }

    private func eventually(
        timeout: TimeInterval = 3,
        _ condition: @MainActor () async -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !(await condition()) {
            guard Date() < deadline else { return XCTFail("Timed out waiting for the pane.") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}

// MARK: - Fakes

/// The Simulator pane as the shared-screen contract drives it: a ready device, the pane hidden.
@MainActor
private final class SimulatorPaneFixture: SharedScreenSourceFixture {
    private struct NotLive: Error {}
    private var streams: [ObjectIdentifier: SharingStreamCoordinatorFake] = [:]

    func makeHiddenSource() async throws -> SimulatorPaneViewController {
        let stream = SharingStreamCoordinatorFake()
        let pane = SimulatorPaneViewController(
            control: SharingControlFake(),
            streamCoordinator: stream,
            inputAuthorizer: GrantingAuthorizer()
        )
        _ = pane.view
        pane.setPresented(true)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while pane.shareStatus != .live {
            guard ContinuousClock.now < deadline else { throw NotLive() }
            try await Task.sleep(for: .milliseconds(10))
        }
        pane.setPresented(false)
        streams[ObjectIdentifier(pane)] = stream
        return pane
    }

    func isCapturing(_ source: SimulatorPaneViewController) async -> Bool {
        streams[ObjectIdentifier(source)]?.session.lastVisibility == true
    }

    func showNewPicture(on source: SimulatorPaneViewController) async throws {
        streams[ObjectIdentifier(source)]?.session.yield(try picture(width: 30, height: 60, shade: 0.4))
    }

    func close(_ source: SimulatorPaneViewController) {
        source.terminate()
        streams[ObjectIdentifier(source)] = nil
    }
}

@MainActor
private final class GrantingAuthorizer: SimulatorInputAuthorizing {
    func decision(for deviceID: SimulatorDeviceID) -> Bool? { true }
    func authorize(device: SimulatorDevice, in window: NSWindow?, completion: @escaping @MainActor (Bool) -> Void) {
        completion(true)
    }
}

private actor SharingStreamCoordinatorFake: SimulatorLiveStreamCoordinating {
    nonisolated let session = SharingStreamSessionFake()

    func openStream(for deviceID: SimulatorDeviceID) async throws -> any SimulatorLiveStreamSession {
        session
    }
}

private final class SharingStreamSessionFake: SimulatorLiveStreamSession, @unchecked Sendable {
    let events: AsyncStream<SimulatorLiveStreamEvent>
    private let continuation: AsyncStream<SimulatorLiveStreamEvent>.Continuation
    private let lock = NSLock()
    private var visibility: [Bool] = []
    private var received: [String] = []
    private var sequence: UInt64 = 0

    init() {
        let pair = AsyncStream<SimulatorLiveStreamEvent>.makeStream(bufferingPolicy: .bufferingNewest(8))
        events = pair.stream
        continuation = pair.continuation
        continuation.yield(.ready(
            backend: .direct(codec: .h264),
            capabilities: SimulatorBridgeCapabilities(
                codecs: [.h264, .jpeg],
                supportsTouch: true,
                supportsKeyboard: true,
                supportsButtons: true,
                maximumFramesPerSecond: 60
            ),
            coreSimulatorVersion: "1065",
            simulatorKitVersion: "1065"
        ))
    }

    var lastVisibility: Bool? {
        lock.lock(); defer { lock.unlock() }
        return visibility.last
    }

    /// What reached the device, as `tap` or `touch.<phase>`.
    var inputs: [String] {
        lock.lock(); defer { lock.unlock() }
        return received
    }

    /// A frame the helper captured now, or at `capturedAt`, stamped as the helper stamps them.
    func yield(_ image: CGImage, capturedAt: SharedScreenTime = .now) {
        lock.lock(); sequence += 1; let next = sequence; lock.unlock()
        continuation.yield(.frame(SimulatorLiveFrame(
            sequence: next, image: image, codec: .h264, presentationTimeNanoseconds: capturedAt.uptimeNanoseconds
        )))
    }

    func setVisible(_ visible: Bool) {
        lock.lock(); visibility.append(visible); lock.unlock()
    }

    func sendInput(_ input: SimulatorBridgeInput) async throws {
        record(input)
    }

    func streamInput(_ input: SimulatorBridgeInput) {
        record(input)
    }

    func stop() { continuation.finish() }

    private func record(_ input: SimulatorBridgeInput) {
        let name: String
        switch input {
        case .tap: name = "tap"
        case .touch(let phase, _, _): name = "touch.\(phase)"
        default: name = "other"
        }
        lock.lock(); received.append(name); lock.unlock()
    }
}

private actor SharingControlFake: SimulatorControlling {
    func availableDevices() async throws -> [SimulatorDevice] { [sharingTestDevice] }

    func prepare(deviceID: SimulatorDeviceID?) async throws -> SimulatorDeviceLease {
        SimulatorDeviceLease(device: sharingTestDevice, bootOwnership: .user)
    }

    func installAndLaunch(
        applicationURL: URL,
        bundleIdentifier: String,
        on deviceID: SimulatorDeviceID,
        arguments: [String]
    ) async throws -> SimulatorLaunchReceipt {
        SimulatorLaunchReceipt(deviceID: deviceID, bundleIdentifier: bundleIdentifier, processIdentifier: nil)
    }

    func screenshot(of deviceID: SimulatorDeviceID) async throws -> Data {
        throw SimulatorControlError.invalidScreenshot
    }

    func release(_ lease: SimulatorDeviceLease) async throws {}
}

private let sharingTestDevice = SimulatorDevice(
    id: SimulatorDeviceID("CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC")!,
    name: "iPhone 17 Pro",
    runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-26-5",
    runtimeName: "iOS 26.5",
    deviceTypeIdentifier: "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro",
    family: .iPhone,
    state: .booted,
    lastBootedAt: nil
)
