import os
@testable import Threading
import ThreadingRemoteKit
import XCTest

/// Which way a phone's live video opens: the cable's first, and the phone's broadcast only when
/// the cable has no picture. A phone that is both cabled and broadcasting is one screen, the
/// cable's, and its broadcast is not asked for pictures. A test has no cable, so it stands in for
/// the cable's answer and keeps broadcasts of its own.
final class PhysicalDeviceLiveRouteTests: XCTestCase {
    private let phone = PhysicalDevice(
        id: PhysicalDeviceID("00008140-000C208C1108801C")!, coreDeviceIdentifier: UUID(),
        name: "David’s 16 Pro", productType: "iPhone17,1", osVersion: "27.0.1",
        connection: .usb, developerModeEnabled: true, developerServicesAvailable: true
    )
    private let otherPhone = PhysicalDevice(
        id: PhysicalDeviceID("00008120-001C0C2C02EB401E")!, coreDeviceIdentifier: UUID(),
        name: "Linas iPhone", productType: "iPhone15,2", osVersion: "26.6.2",
        connection: .localNetwork, developerModeEnabled: true, developerServicesAvailable: true
    )
    private let center = NotificationCenter()

    func testTheCableWinsAndTheBroadcastIsNotAskedForPictures() async throws {
        let registry = PhoneBroadcasts(notificationCenter: center)
        let broadcasting = try await liveBroadcast(from: phone, registry: registry)
        let cable = PhysicalDeviceLiveScreen(frames: AsyncStream { $0.finish() }, stop: {})
        let control = PersistentPhysicalDeviceControl(broadcasts: registry, openCable: { _, _ in .live(cable) })

        guard case .live(let screen) = await control.openLiveScreen(of: phone, among: [phone]) else {
            return XCTFail("The cable's video did not open")
        }
        XCTAssertTrue(screen === cable)
        XCTAssertEqual(screen.route, .cable)
        XCTAssertEqual(broadcasting.messages, [], "a phone whose cable won is not asked to encode")
        XCTAssertTrue(registry.isBroadcasting(phone.id), "its broadcast goes on, resting")
    }

    func testABroadcastShowsAPhoneTheCableCannot() async throws {
        let registry = PhoneBroadcasts(notificationCenter: center)
        let broadcasting = try await liveBroadcast(from: phone, registry: registry)
        let control = PersistentPhysicalDeviceControl(
            broadcasts: registry, openCable: { _, _ in .unavailable(.noCaptureDevice) }
        )

        guard case .live(let screen) = await control.openLiveScreen(of: phone, among: [phone]) else {
            return XCTFail("The broadcast did not open")
        }
        XCTAssertEqual(screen.route, .broadcast)
        XCTAssertEqual(broadcasting.messages, [
            .demand(RemoteBroadcastDemand(wanted: true)), .keyframe(RemoteBroadcastKeyframeRequest()),
        ], "the open screen is the demand")
        screen.stop()
        XCTAssertEqual(broadcasting.messages.last, .demand(RemoteBroadcastDemand(wanted: false)),
                       "stopping the pane's screen lets the phone rest")
    }

    func testWithoutItsOwnBroadcastThePhoneKeepsTheCablesRefusal() async throws {
        let registry = PhoneBroadcasts(notificationCenter: center)
        let control = PersistentPhysicalDeviceControl(
            broadcasts: registry, openCable: { _, _ in .unavailable(.notUSB) }
        )
        guard case .unavailable(.notUSB) = await control.openLiveScreen(of: otherPhone, among: [otherPhone]) else {
            return XCTFail("A phone with neither route opened live video")
        }

        let broadcasting = try await liveBroadcast(from: phone, registry: registry)
        guard case .unavailable(.notUSB) = await control.openLiveScreen(
            of: otherPhone, among: [phone, otherPhone]
        ) else {
            return XCTFail("One phone was shown by another phone's broadcast")
        }
        XCTAssertEqual(broadcasting.messages, [], "the broadcasting phone was not asked for pictures")
    }

    /// The pane gave up on an opening while the cable was still answering, as it does when it asks
    /// again. That opening must not wake the phone's encoder.
    func testAnOpeningGivenUpOnLeavesTheBroadcastResting() async throws {
        let registry = PhoneBroadcasts(notificationCenter: center)
        let broadcasting = try await liveBroadcast(from: phone, registry: registry)
        let (cableAsked, asking) = AsyncStream.makeStream(of: Void.self)
        let control = PersistentPhysicalDeviceControl(broadcasts: registry, openCable: { _, _ in
            asking.yield()
            // The cable takes its time, as it does while a capture device settles.
            try? await Task.sleep(for: .seconds(5))
            return .unavailable(.noCaptureDevice)
        })

        let phone = self.phone
        let opening = Task { await control.openLiveScreen(of: phone, among: [phone]) }
        for await _ in cableAsked { break }
        opening.cancel()
        guard case .unavailable(.noCaptureDevice) = await opening.value else {
            return XCTFail("An opening given up on still opened the broadcast")
        }
        XCTAssertEqual(broadcasting.messages, [])
    }

    // MARK: - Fixture

    /// A broadcast from `device` that said hello and was bound to it, resting until a screen opens.
    private func liveBroadcast(from device: PhysicalDevice, registry: PhoneBroadcasts) async throws -> BroadcastingPhone {
        let far = BroadcastingPhone()
        let session = PhoneBroadcastSession(
            ownerDevice: "phone-pairing",
            send: { far.hear($0) }, close: { _ in }, bind: { _ in .success(device) }, registry: registry
        )
        // Every broadcast ends with its test, so no screen outlives it.
        addTeardownBlock { session.end() }
        let joined = expectation(forNotification: PhoneBroadcastDidChange.name, object: nil, notificationCenter: center)
        session.receiveText(try JSONEncoder().encode(
            RemoteBroadcastHello(machine: device.productType, osVersion: device.osVersion, orientation: .up)
        ))
        await fulfillment(of: [joined], timeout: 5)
        return far
    }
}

/// The far end of a broadcast: everything the Mac asked of the phone.
private final class BroadcastingPhone: Sendable {
    private let heard = OSAllocatedUnfairLock<[RemoteBroadcastMessage]>(initialState: [])

    var messages: [RemoteBroadcastMessage] { heard.withLock { $0 } }

    func hear(_ text: String) {
        guard let message = RemoteBroadcastMessage(data: Data(text.utf8)) else {
            return XCTFail("The Mac sent a message no phone could read: \(text)")
        }
        heard.withLock { $0.append(message) }
    }
}
