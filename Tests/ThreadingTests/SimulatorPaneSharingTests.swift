import AppKit
import ThreadingRemoteKit
import ThreadingScreenKit
import ThreadingSimulatorKit
import XCTest
@testable import Threading

/// A phone watching a device is one more viewer of the pane's own stream: it holds frames flowing
/// while the pane is hidden, reaches the device only through the pane's input path, and holds the
/// device's one finger the way the person at the Mac does.
@MainActor
final class SimulatorPaneSharingTests: HostedStoreTestCase {
    func testAPhoneKeepsAHiddenPanesStreamAndGivesItBack() async throws {
        let (pane, stream) = try await readyPane()
        let watcher = FakeShareObserver()
        let viewer = ScreenShareViewerID()

        pane.addShareViewer(viewer, consumer: watcher)
        pane.setPresented(false)
        try await eventually { pane.shareStatus == .live }
        XCTAssertEqual(stream.session.lastVisibility, true, "a phone is still watching")

        pane.removeShareViewer(viewer)
        try await eventually { stream.session.lastVisibility == false }
    }

    func testEveryPictureReachesTheWatchingPhone() async throws {
        let (pane, stream) = try await readyPane()
        let watcher = FakeShareObserver()
        pane.addShareViewer(ScreenShareViewerID(), consumer: watcher)
        let shown = watcher.pictures.count
        stream.session.yield(try picture(width: 30, height: 60, shade: 0.4))
        try await eventually { watcher.pictures.count == shown + 1 }
    }

    func testAPhonesFingerIsNeverLiftedByAnotherTouchOrAnAgent() async throws {
        let (pane, stream) = try await readyPane()
        let phone = ScreenShareViewerID()
        let other = ScreenShareViewerID()
        pane.addShareViewer(phone, consumer: FakeShareObserver())
        pane.addShareViewer(other, consumer: FakeShareObserver())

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
        let phone = ScreenShareViewerID()
        pane.addShareViewer(phone, consumer: FakeShareObserver())
        XCTAssertEqual(pane.shareTouch(.began, at: CGPoint(x: 0.5, y: 0.5), from: phone), .accepted)
        try await eventually { stream.session.inputs.contains("touch.began") }

        pane.removeShareViewer(phone)
        XCTAssertNil(pane.shareTouchOwner)
        try await eventually { stream.session.inputs.contains("touch.cancelled") }
    }

    func testHidingThePaneOnTheMacLeavesAPhonesFingerDown() async throws {
        let (pane, _) = try await readyPane()
        let phone = ScreenShareViewerID()
        pane.addShareViewer(phone, consumer: FakeShareObserver())
        XCTAssertEqual(pane.shareTouch(.began, at: CGPoint(x: 0.5, y: 0.5), from: phone), .accepted)
        pane.setPresented(false)
        XCTAssertEqual(pane.shareTouchOwner, .viewer(phone), "switching tabs on the Mac is not the phone lifting")
    }

    func testAPhoneTapGoesThroughThePanesConsentedPath() async throws {
        let (pane, stream) = try await readyPane()
        let phone = ScreenShareViewerID()
        pane.addShareViewer(phone, consumer: FakeShareObserver())
        let tapped = expectation(description: "accepted")
        pane.shareTap(at: CGPoint(x: 0.3, y: 0.7), from: phone) { outcome in
            if outcome == .accepted { tapped.fulfill() }
        }
        await fulfillment(of: [tapped], timeout: 2)
        XCTAssertTrue(stream.session.inputs.contains("tap"))
    }

    func testClosingTheTabTellsThePhone() async throws {
        let (pane, _) = try await readyPane()
        let watcher = FakeShareObserver()
        pane.addShareViewer(ScreenShareViewerID(), consumer: watcher)
        pane.terminate()
        XCTAssertTrue(watcher.wentAway)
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

@MainActor
private final class FakeShareObserver: SharedScreenConsumer {
    var pictures: [CGImage] = []
    var changes = 0
    var wentAway = false

    func shareSource(_ source: any SharedScreenSource, didShow image: CGImage) { pictures.append(image) }
    func shareSourceDidChange(_ source: any SharedScreenSource) { changes += 1 }
    func shareSourceDidGoAway(_ source: any SharedScreenSource) { wentAway = true }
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

    func yield(_ image: CGImage) {
        lock.lock(); sequence += 1; let next = sequence; lock.unlock()
        continuation.yield(.frame(SimulatorLiveFrame(
            sequence: next, image: image, codec: .h264, presentationTimeNanoseconds: next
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
