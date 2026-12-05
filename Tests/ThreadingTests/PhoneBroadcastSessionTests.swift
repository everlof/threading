import os
@testable import Threading
import ThreadingRemoteKit
import XCTest

/// The Mac's end of a broadcast socket, driven the way the remote server drives it: text and
/// binary messages in, text messages and a refusal out. VideoToolbox's own H.264 stands in for the
/// phone wherever a picture has to decode.
final class PhoneBroadcastSessionTests: XCTestCase {
    private let phone = PhysicalDevice(
        id: PhysicalDeviceID("00008140-000C208C1108801C")!, coreDeviceIdentifier: UUID(),
        name: "David’s 16 Pro", productType: "iPhone17,1", osVersion: "27.0.1",
        connection: .localNetwork, developerModeEnabled: true, developerServicesAvailable: true
    )
    private let center = NotificationCenter()

    // MARK: - The hello

    func testTheHelloBindsTheBroadcastAndItJoins() throws {
        let registry = PhoneBroadcasts(notificationCenter: center)
        let hellos = OSAllocatedUnfairLock<[RemoteBroadcastHello]>(initialState: [])
        let broadcast = makeBroadcast(registry: registry, hellos: hellos)
        let joined = expectation(forNotification: PhoneBroadcastDidChange.name, object: nil, notificationCenter: center)
        let hello = RemoteBroadcastHello(machine: "iPhone17,1", osVersion: "27.0.1", orientation: .left)

        broadcast.session.receiveText(try JSONEncoder().encode(hello))
        wait(for: [joined], timeout: 5)
        XCTAssertEqual(hellos.withLock { $0 }, [hello], "the hello is what decides which iPhone it is")
        XCTAssertTrue(registry.isBroadcasting(phone.id))
        XCTAssertEqual(broadcast.session.device, phone.id)
        XCTAssertEqual(registry.phones(broadcastBy: "phone-1"), [phone.id], "it joins under the device that sent it")
        XCTAssertEqual(registry.phones(broadcastBy: "phone-2"), [])
        XCTAssertEqual(broadcast.socket.messages, [], "nothing is asked of a phone nobody watches")

        broadcast.session.receiveText(try JSONEncoder().encode(
            RemoteBroadcastHello(machine: "iPhone15,2", osVersion: "26.0", orientation: .up)
        ))
        XCTAssertEqual(hellos.withLock { $0.count }, 1, "a phone introduces itself once")
    }

    func testAFrameBeforeTheHelloEndsTheBroadcast() throws {
        let hellos = OSAllocatedUnfairLock<[RemoteBroadcastHello]>(initialState: [])
        let broadcast = makeBroadcast(registry: PhoneBroadcasts(notificationCenter: center), hellos: hellos)

        broadcast.session.receiveBinary(delta(1).encoded)
        XCTAssertEqual(broadcast.socket.refusals, [.notIntroduced])
        XCTAssertEqual(broadcast.socket.messages, [.refused(RemoteBroadcastRefused(refusal: .notIntroduced))])

        broadcast.session.receiveText(try JSONEncoder().encode(
            RemoteBroadcastHello(machine: "iPhone17,1", osVersion: "27.0.1", orientation: .up)
        ))
        XCTAssertEqual(hellos.withLock { $0 }, [], "an ended broadcast binds nothing")
    }

    func testAPhoneThatNeverSaysHelloIsEndedAtItsDeadline() throws {
        let registry = PhoneBroadcasts(notificationCenter: center)
        let silent = makeBroadcast(registry: registry)
        silent.session.endUnlessIntroduced()
        XCTAssertEqual(silent.socket.refusals, [.notIntroduced])

        let introduced = try liveBroadcast(registry: registry)
        introduced.session.endUnlessIntroduced()
        XCTAssertEqual(introduced.socket.refusals, [])
    }

    func testARefusedBindingClosesTheSocketWithItsRefusal() throws {
        let registry = PhoneBroadcasts(notificationCenter: center)
        let closed = expectation(description: "the socket closed")
        let broadcast = makeBroadcast(registry: registry, binding: .failure(.phoneAmbiguous), closed: closed)

        broadcast.session.receiveText(try JSONEncoder().encode(
            RemoteBroadcastHello(machine: "iPhone17,1", osVersion: "27.0.1", orientation: .up)
        ))
        wait(for: [closed], timeout: 5)
        XCTAssertEqual(broadcast.socket.messages, [.refused(RemoteBroadcastRefused(refusal: .phoneAmbiguous))])
        XCTAssertEqual(broadcast.socket.refusals, [.phoneAmbiguous])
        XCTAssertFalse(registry.isBroadcasting(phone.id))
        XCTAssertNil(broadcast.session.device)
    }

    func testTextThePhoneHasNoReasonToSendIsIgnored() throws {
        let registry = PhoneBroadcasts(notificationCenter: center)
        let broadcast = try liveBroadcast(registry: registry)
        broadcast.session.receiveText(Data(repeating: 0x20, count: RemoteBroadcast.maximumClientMessageBytes + 1))
        broadcast.session.receiveText(Data(#"{"type":"broadcastWave"}"#.utf8))
        broadcast.session.receiveText(Data("not json".utf8))
        broadcast.session.receiveText(try JSONEncoder().encode(RemoteBroadcastDemand(wanted: true)))
        broadcast.session.receiveText(try JSONEncoder().encode(RemoteBroadcastAck(frame: 9)))
        XCTAssertEqual(broadcast.socket.refusals, [])
        XCTAssertEqual(broadcast.socket.messages, [])
        XCTAssertTrue(registry.isBroadcasting(phone.id))
    }

    func testAStillOrAnOversizedFrameIsRefused() throws {
        let registry = PhoneBroadcasts(notificationCenter: center)
        let stills = try liveBroadcast(registry: registry)
        stills.session.receiveBinary(RemoteSimulatorFrame(tag: .jpeg, sequence: 1, payload: Data([0xFF, 0xD8])).encoded)
        XCTAssertEqual(stills.socket.refusals, [.frameRefused])

        let oversized = try liveBroadcast(registry: registry)
        var bytes = Data([RemoteSimulatorFrameTag.h264Delta.rawValue, 0, 0, 0, 1])
        bytes.append(Data(count: RemoteBroadcast.maximumFrameBytes + 1))
        oversized.session.receiveBinary(bytes)
        XCTAssertEqual(oversized.socket.refusals, [.frameRefused])
    }

    // MARK: - Credit

    func testAFrameIsAcknowledgedOnceItHasBeenDecoded() throws {
        let registry = PhoneBroadcasts(notificationCenter: center)
        let broadcast = try liveBroadcast(registry: registry)
        let screen = try XCTUnwrap(registry.liveScreen(for: phone.id))
        defer { screen.stop() }
        let encoder = try PhoneBroadcastTestEncoder(width: 192, height: 320)
        let keyframe = try encoder.frame(marker: .topLeft, keyframe: true)

        broadcast.decodeQueue.suspend()
        broadcast.session.receiveBinary(keyframe.encoded)
        XCTAssertEqual(broadcast.socket.acknowledged, [], "a frame waiting to decode still holds its credit")
        broadcast.decodeQueue.resume()
        broadcast.decodeQueue.sync {}
        XCTAssertEqual(broadcast.socket.acknowledged, [keyframe.sequence])

        let delta = try encoder.frame(marker: .topLeft, step: 1, keyframe: false)
        broadcast.session.receiveBinary(delta.encoded)
        broadcast.decodeQueue.sync {}
        XCTAssertEqual(broadcast.socket.acknowledged, [keyframe.sequence, delta.sequence])
        XCTAssertEqual(
            broadcast.socket.messages.filter { if case .keyframe = $0 { return true }; return false }.count, 1,
            "both frames decoded, so the only keyframe asked for is the one the screen opened with"
        )
    }

    func testAPhoneThatSendsPastItsFrameCreditIsClosed() throws {
        let registry = PhoneBroadcasts(notificationCenter: center)
        let broadcast = try liveBroadcast(registry: registry)
        broadcast.decodeQueue.suspend()
        defer { broadcast.decodeQueue.resume() }

        for sequence in 1...UInt32(RemoteBroadcast.maximumUnacknowledgedFrames) {
            broadcast.session.receiveBinary(delta(sequence).encoded)
        }
        XCTAssertEqual(broadcast.socket.refusals, [], "the credit's frames are all allowed")
        broadcast.session.receiveBinary(delta(UInt32(RemoteBroadcast.maximumUnacknowledgedFrames) + 1).encoded)
        XCTAssertEqual(broadcast.socket.refusals, [.creditExceeded])
        XCTAssertEqual(broadcast.socket.messages.last, .refused(RemoteBroadcastRefused(refusal: .creditExceeded)))
        XCTAssertFalse(registry.isBroadcasting(phone.id))
    }

    func testOneFrameMayTakeTheBytesPastTheCreditButNotTheNext() throws {
        let registry = PhoneBroadcasts(notificationCenter: center)
        let broadcast = try liveBroadcast(registry: registry)
        broadcast.decodeQueue.suspend()
        defer { broadcast.decodeQueue.resume() }

        broadcast.session.receiveBinary(delta(1, bytes: RemoteBroadcast.maximumUnacknowledgedBytes + 1).encoded)
        XCTAssertEqual(broadcast.socket.refusals, [], "a keyframe larger than the credit still goes")
        broadcast.session.receiveBinary(delta(2).encoded)
        XCTAssertEqual(broadcast.socket.refusals, [.creditExceeded])
    }

    // MARK: - Demand

    func testDemandIsSentOnlyWhenItChanges() throws {
        let registry = PhoneBroadcasts(notificationCenter: center)
        let broadcast = try liveBroadcast(registry: registry)

        let first = try XCTUnwrap(registry.liveScreen(for: phone.id))
        XCTAssertEqual(broadcast.socket.takeMessages(), [
            .demand(RemoteBroadcastDemand(wanted: true)), .keyframe(RemoteBroadcastKeyframeRequest()),
        ])
        let second = try XCTUnwrap(registry.liveScreen(for: phone.id))
        XCTAssertEqual(broadcast.socket.takeMessages(), [],
                       "a newer screen keeps the demand, and the keyframe asked for is still on its way")
        first.stop()
        XCTAssertEqual(broadcast.socket.takeMessages(), [], "a screen that was replaced changes nothing")
        second.stop()
        XCTAssertEqual(broadcast.socket.takeMessages(), [.demand(RemoteBroadcastDemand(wanted: false))])
        second.stop()
        XCTAssertEqual(broadcast.socket.takeMessages(), [])
    }

    func testAKeyframeIsAskedForOnceUntilOneArrivesOrASecondPasses() throws {
        let registry = PhoneBroadcasts(notificationCenter: center)
        let clock = TestClock()
        let broadcast = try liveBroadcast(registry: registry, clock: clock)
        let screen = try XCTUnwrap(registry.liveScreen(for: phone.id))
        defer { screen.stop() }
        XCTAssertEqual(broadcast.socket.takeMessages(), [
            .demand(RemoteBroadcastDemand(wanted: true)), .keyframe(RemoteBroadcastKeyframeRequest()),
        ])

        // Deltas with nothing to build on each want a keyframe, and the one asked for is coming.
        broadcast.session.receiveBinary(delta(1).encoded)
        broadcast.session.receiveBinary(delta(2).encoded)
        broadcast.decodeQueue.sync {}
        XCTAssertEqual(broadcast.socket.takeMessages(), [
            .ack(RemoteBroadcastAck(frame: 1)), .ack(RemoteBroadcastAck(frame: 2)),
        ])

        clock.advance(seconds: 1)
        broadcast.session.receiveBinary(delta(3).encoded)
        broadcast.decodeQueue.sync {}
        XCTAssertEqual(broadcast.socket.takeMessages(), [
            .keyframe(RemoteBroadcastKeyframeRequest()), .ack(RemoteBroadcastAck(frame: 3)),
        ], "a keyframe that has not come in a second is asked for again")

        // A keyframe that arrives ends the wait, even one that will not decode.
        let broken = RemoteSimulatorFrame(tag: .h264Key, sequence: 4, payload: Data([1, 0, 2, 0x67]))
        broadcast.session.receiveBinary(broken.encoded)
        broadcast.decodeQueue.sync {}
        XCTAssertEqual(broadcast.socket.takeMessages(), [
            .keyframe(RemoteBroadcastKeyframeRequest()), .ack(RemoteBroadcastAck(frame: 4)),
        ])
    }

    // MARK: - The live screen

    func testPicturesReachTheLiveScreenUprightAfterARotation() throws {
        let registry = PhoneBroadcasts(notificationCenter: center)
        let clock = TestClock()
        let broadcast = try liveBroadcast(registry: registry, clock: clock)
        let screen = try XCTUnwrap(registry.liveScreen(for: phone.id))
        let arrived = expectation(description: "a picture reached the screen")
        let viewer = ScreenViewer(screen, arrived: arrived)

        // The phone turned on its side: the orientation, then the keyframe that follows it.
        broadcast.session.receiveText(try JSONEncoder().encode(RemoteBroadcastOrientationChange(orientation: .right)))
        let encoder = try PhoneBroadcastTestEncoder(width: 320, height: 192)
        broadcast.session.receiveBinary(try encoder.frame(marker: .bottomLeft, keyframe: true).encoded)
        wait(for: [arrived], timeout: 5)

        let picture = try XCTUnwrap(viewer.pictures.first)
        XCTAssertEqual(picture.image.width, 192)
        XCTAssertEqual(picture.image.height, 320)
        XCTAssertEqual(try PhoneBroadcastTestEncoder.redCorners(of: picture), [.topLeft])
        XCTAssertEqual(picture.arrivedUptimeNanoseconds, clock.read(), "stamped as it reached the Mac")
        screen.stop()
    }

    func testStoppingTheScreenLetsThePhoneRestAndLetsLateFramesGo() throws {
        let registry = PhoneBroadcasts(notificationCenter: center)
        let broadcast = try liveBroadcast(registry: registry)
        let screen = try XCTUnwrap(registry.liveScreen(for: phone.id))
        let ended = expectation(description: "the screen's frames ended")
        let viewer = ScreenViewer(screen, ended: ended)
        _ = broadcast.socket.takeMessages()

        screen.stop()
        wait(for: [ended], timeout: 5)
        XCTAssertEqual(broadcast.socket.takeMessages(), [.demand(RemoteBroadcastDemand(wanted: false))])

        // A keyframe already on its way is acknowledged and let go, and nothing more is asked.
        let encoder = try PhoneBroadcastTestEncoder(width: 192, height: 320)
        let keyframe = try encoder.frame(marker: .topLeft, keyframe: true)
        broadcast.session.receiveBinary(keyframe.encoded)
        broadcast.decodeQueue.sync {}
        XCTAssertEqual(broadcast.socket.takeMessages(), [.ack(RemoteBroadcastAck(frame: keyframe.sequence))])
        XCTAssertTrue(viewer.pictures.isEmpty)
        XCTAssertTrue(registry.isBroadcasting(phone.id), "the broadcast goes on, resting")
    }

    func testANewerBroadcastFromThePhoneReplacesTheOlder() throws {
        let registry = PhoneBroadcasts(notificationCenter: center)
        let older = try liveBroadcast(registry: registry)
        let screen = try XCTUnwrap(registry.liveScreen(for: phone.id))
        let ended = expectation(description: "the older broadcast's screen ended")
        let viewer = ScreenViewer(screen, ended: ended)

        let newer = try liveBroadcast(registry: registry)
        wait(for: [ended], timeout: 5)
        XCTAssertEqual(older.socket.refusals, [.replaced])
        XCTAssertEqual(older.socket.messages.last, .refused(RemoteBroadcastRefused(refusal: .replaced)))
        XCTAssertNil(older.session.device)
        XCTAssertEqual(newer.session.device, phone.id)
        XCTAssertTrue(registry.isBroadcasting(phone.id), "the older one leaving does not take the newer with it")

        let newerScreen = try XCTUnwrap(registry.liveScreen(for: phone.id))
        XCTAssertEqual(newer.socket.messages, [
            .demand(RemoteBroadcastDemand(wanted: true)), .keyframe(RemoteBroadcastKeyframeRequest()),
        ], "a screen opened now is the newer broadcast's")
        XCTAssertTrue(viewer.pictures.isEmpty)
        newerScreen.stop()
    }

    func testAScreenLetGoWithoutStoppingLetsThePhoneRestToo() throws {
        let registry = PhoneBroadcasts(notificationCenter: center)
        let broadcast = try liveBroadcast(registry: registry)
        _ = registry.liveScreen(for: phone.id)
        XCTAssertEqual(broadcast.socket.messages, [
            .demand(RemoteBroadcastDemand(wanted: true)), .keyframe(RemoteBroadcastKeyframeRequest()),
            .demand(RemoteBroadcastDemand(wanted: false)),
        ], "a pane that drops its screen ends its demand, as one that stops iterating does")
    }

    func testEndFinishesTheScreenAndLeavesTheRegistry() throws {
        let registry = PhoneBroadcasts(notificationCenter: center)
        let broadcast = try liveBroadcast(registry: registry)
        let screen = try XCTUnwrap(registry.liveScreen(for: phone.id))
        let ended = expectation(description: "the screen's frames ended")
        let viewer = ScreenViewer(screen, ended: ended)
        let left = expectation(forNotification: PhoneBroadcastDidChange.name, object: nil, notificationCenter: center)
        let said = broadcast.socket.messages

        broadcast.session.end()
        wait(for: [ended, left], timeout: 5)
        XCTAssertFalse(registry.isBroadcasting(phone.id))
        XCTAssertNil(registry.liveScreen(for: phone.id))
        XCTAssertEqual(registry.phones(broadcastBy: "phone-1"), [])
        XCTAssertEqual(broadcast.socket.messages, said, "the socket is gone; nothing more is said")
        XCTAssertEqual(broadcast.socket.refusals, [])

        broadcast.session.receiveBinary(delta(1).encoded)
        broadcast.session.end(.endedOnMac)
        XCTAssertEqual(broadcast.socket.refusals, [], "an ended broadcast stays ended")
        XCTAssertTrue(viewer.pictures.isEmpty)
    }

    func testEndingOnTheMacTellsThePhoneWhy() throws {
        let registry = PhoneBroadcasts(notificationCenter: center)
        let broadcast = try liveBroadcast(registry: registry)
        broadcast.session.end(.endedOnMac)
        XCTAssertEqual(broadcast.socket.messages, [.refused(RemoteBroadcastRefused(refusal: .endedOnMac))])
        XCTAssertEqual(broadcast.socket.refusals, [.endedOnMac])
        XCTAssertFalse(registry.isBroadcasting(phone.id))
        XCTAssertNil(registry.liveScreen(for: phone.id))
    }

    // MARK: - Fixture

    private struct Broadcast {
        let session: PhoneBroadcastSession
        let socket: BroadcastSocket
        /// Serial, as the session's own is; a test suspends it to keep frames waiting.
        let decodeQueue: DispatchQueue
    }

    private func makeBroadcast(
        registry: PhoneBroadcasts,
        clock: TestClock = TestClock(),
        binding: Result<PhysicalDevice, RemoteBroadcastRefusal>? = nil,
        hellos: OSAllocatedUnfairLock<[RemoteBroadcastHello]>? = nil,
        closed: XCTestExpectation? = nil
    ) -> Broadcast {
        let socket = BroadcastSocket(closed: closed)
        let decodeQueue = DispatchQueue(label: "PhoneBroadcastSessionTests.decode", qos: .userInitiated)
        let result = binding ?? .success(phone)
        let session = PhoneBroadcastSession(
            ownerDevice: "phone-1",
            send: { socket.send($0) },
            close: { socket.close($0) },
            bind: { hello in
                hellos?.withLock { $0.append(hello) }
                return result
            },
            registry: registry,
            decodeQueue: decodeQueue,
            clock: { clock.read() }
        )
        // Every broadcast's screen ends with its test, so no reader outlives it.
        addTeardownBlock { session.end() }
        return Broadcast(session: session, socket: socket, decodeQueue: decodeQueue)
    }

    /// A broadcast that said hello and was bound to `phone`.
    private func liveBroadcast(registry: PhoneBroadcasts, clock: TestClock = TestClock()) throws -> Broadcast {
        let broadcast = makeBroadcast(registry: registry, clock: clock)
        let joined = expectation(forNotification: PhoneBroadcastDidChange.name, object: nil, notificationCenter: center)
        broadcast.session.receiveText(try JSONEncoder().encode(
            RemoteBroadcastHello(machine: phone.productType, osVersion: phone.osVersion, orientation: .up)
        ))
        wait(for: [joined], timeout: 5)
        return broadcast
    }

    /// A delta frame; any bytes do, since nothing decodes before a keyframe.
    private func delta(_ sequence: UInt32, bytes: Int = 16) -> RemoteSimulatorFrame {
        RemoteSimulatorFrame(tag: .h264Delta, sequence: sequence, payload: Data(repeating: 0x41, count: bytes))
    }
}

/// The far end of a broadcast socket: everything the session said, and the refusals it closed with.
private final class BroadcastSocket: Sendable {
    private let sent = OSAllocatedUnfairLock<[RemoteBroadcastMessage]>(initialState: [])
    private let closes = OSAllocatedUnfairLock<[RemoteBroadcastRefusal]>(initialState: [])
    private let closed: XCTestExpectation?

    init(closed: XCTestExpectation?) {
        self.closed = closed
    }

    var messages: [RemoteBroadcastMessage] { sent.withLock { $0 } }
    var refusals: [RemoteBroadcastRefusal] { closes.withLock { $0 } }

    var acknowledged: [UInt32] {
        messages.compactMap { message in
            if case .ack(let ack) = message { return ack.frame }
            return nil
        }
    }

    func send(_ text: String) {
        guard let message = RemoteBroadcastMessage(data: Data(text.utf8)) else {
            return XCTFail("The Mac sent a message no phone could read: \(text)")
        }
        sent.withLock { $0.append(message) }
    }

    func close(_ refusal: RemoteBroadcastRefusal) {
        closes.withLock { $0.append(refusal) }
        closed?.fulfill()
    }

    /// The messages sent since the last time they were taken.
    func takeMessages() -> [RemoteBroadcastMessage] {
        sent.withLock { sent in
            defer { sent = [] }
            return sent
        }
    }
}

/// This Mac's uptime clock, moved by the test.
private final class TestClock: Sendable {
    private let now = OSAllocatedUnfairLock<UInt64>(initialState: 5_000_000_000)

    func read() -> UInt64 { now.withLock { $0 } }

    func advance(seconds: Double) {
        now.withLock { $0 += UInt64(seconds * 1_000_000_000) }
    }
}

/// A live screen read the way a pane reads one, on a task of its own.
private final class ScreenViewer: Sendable {
    private let received: OSAllocatedUnfairLock<[PhysicalDeviceLiveFrame]>
    private let task: Task<Void, Never>

    init(_ screen: PhysicalDeviceLiveScreen, arrived: XCTestExpectation? = nil, ended: XCTestExpectation? = nil) {
        let received = OSAllocatedUnfairLock<[PhysicalDeviceLiveFrame]>(initialState: [])
        arrived?.assertForOverFulfill = false
        self.received = received
        task = Task {
            for await picture in screen.frames {
                received.withLock { $0.append(picture) }
                arrived?.fulfill()
            }
            ended?.fulfill()
        }
    }

    var pictures: [PhysicalDeviceLiveFrame] { received.withLock { $0 } }
}
