import CoreVideo
import Foundation
import ThreadingRemoteKit
import XCTest
@testable import ThreadingBroadcastKit

/// A whole broadcast short of ReplayKit and the socket: pictures in, the Mac's messages in, and
/// the messages the socket would send out, decoded as the Mac decodes them.
final class BroadcastStreamTests: XCTestCase {
    private let width = 240
    private let height = 520

    func testNothingIsEncodedOrSentWithoutDemand() throws {
        let outbox = BroadcastTestInbox<[BroadcastStream.Message]>()
        let stream = BroadcastStream { outbox.put($0) }
        XCTAssertEqual(stream.offer(try picture(.topLeft), orientation: .up, at: 0), .skip(.noDemand))
        XCTAssertTrue(outbox.isEmpty(after: 0.2))
    }

    func testTheMacsDemandBringsAKeyframeAndThenDeltasItDecodes() throws {
        let outbox = BroadcastTestInbox<[BroadcastStream.Message]>()
        let stream = BroadcastStream { outbox.put($0) }
        let decoder = BroadcastTestDecoder()
        let hello = try XCTUnwrap(stream.hello(machine: "iPhone17,1", osVersion: "27.0.1"))
        XCTAssertEqual(RemoteBroadcastMessage(data: Data(hello.utf8)),
                       .hello(RemoteBroadcastHello(machine: "iPhone17,1", osVersion: "27.0.1", orientation: .up)))
        XCTAssertNil(stream.receive(try mac(RemoteBroadcastDemand(wanted: true))))
        XCTAssertNil(stream.receive(try mac(RemoteBroadcastKeyframeRequest())))

        XCTAssertEqual(stream.offer(try picture(.topLeft), orientation: .up, at: 0), .encode(keyframe: true))
        let first = try frame(in: try outbox.next())
        XCTAssertEqual(first.tag, .h264Key)
        XCTAssertEqual(first.sequence, 1)
        XCTAssertEqual(try BroadcastTestPicture.brightCorners(of: try decoder.decode(first.encoded)), [.topLeft])

        XCTAssertEqual(stream.offer(try picture(.topRight, step: 1), orientation: .up, at: 1), .skip(.busy),
                       "nothing more until the socket has written the frame")
        stream.transmitted()
        XCTAssertNil(stream.receive(try mac(RemoteBroadcastAck(frame: 1))))
        XCTAssertEqual(stream.sender.unacknowledgedFrames, 0)

        XCTAssertEqual(stream.offer(try picture(.topRight, step: 2), orientation: .up, at: 2), .encode(keyframe: false))
        let second = try frame(in: try outbox.next())
        XCTAssertEqual(second.tag, .h264Delta)
        XCTAssertEqual(second.sequence, 2)
        XCTAssertEqual(try BroadcastTestPicture.brightCorners(of: try decoder.decode(second.encoded)), [.topRight])
        XCTAssertEqual(stream.sender.unacknowledgedFrames, 1, "until the Mac acknowledges it")
    }

    func testATurnedScreenSaysItsOrientationJustBeforeItsKeyframe() throws {
        let outbox = BroadcastTestInbox<[BroadcastStream.Message]>()
        let stream = BroadcastStream { outbox.put($0) }
        _ = stream.hello(machine: "iPhone17,1", osVersion: "27.0.1")
        _ = stream.receive(try mac(RemoteBroadcastDemand(wanted: true)))
        stream.offer(try picture(.topLeft), orientation: .up, at: 0)
        _ = try outbox.next()
        stream.transmitted()

        XCTAssertEqual(stream.offer(try picture(.topLeft, step: 1), orientation: .right, at: 1), .encode(keyframe: true))
        let messages = try outbox.next()
        XCTAssertEqual(messages.count, 2)
        guard case .text(let text) = messages.first else { return XCTFail("the orientation comes first") }
        XCTAssertEqual(RemoteBroadcastMessage(data: Data(text.utf8)),
                       .orientation(RemoteBroadcastOrientationChange(orientation: .right)))
        XCTAssertEqual(try frame(in: [messages[1]]).tag, .h264Key)
    }

    func testAHelloSaysHowTheLatestPictureIsStored() throws {
        let stream = BroadcastStream { _ in XCTFail("nothing is sent without demand") }
        XCTAssertEqual(stream.offer(try picture(.topLeft), orientation: .left, at: 0), .skip(.noDemand))
        let hello = try XCTUnwrap(stream.hello(machine: "iPhone16,2", osVersion: "26.1"))
        guard case .hello(let said) = RemoteBroadcastMessage(data: Data(hello.utf8)) else {
            return XCTFail("a hello")
        }
        XCTAssertEqual(said.orientation, .left)
    }

    func testARefusalEndsTheStreamForGood() throws {
        let stream = BroadcastStream { _ in XCTFail("nothing is sent after a refusal") }
        _ = stream.receive(try mac(RemoteBroadcastDemand(wanted: true)))
        XCTAssertEqual(stream.receive(try mac(RemoteBroadcastRefused(refusal: .chatNotFound))), .chatNotFound)
        XCTAssertEqual(stream.offer(try picture(.topLeft), orientation: .up, at: 0), .skip(.ended))
    }

    func testAnEndedStreamEncodesNothing() throws {
        let stream = BroadcastStream { _ in XCTFail("nothing is sent after the end") }
        _ = stream.receive(try mac(RemoteBroadcastDemand(wanted: true)))
        stream.end()
        XCTAssertEqual(stream.offer(try picture(.topLeft), orientation: .up, at: 0), .skip(.ended))
    }

    func testWhatTheMacDoesNotSayIsIgnored() throws {
        let stream = BroadcastStream { _ in }
        XCTAssertNil(stream.receive("not a message"))
        XCTAssertNil(stream.receive(#"{"type":"simulatorState"}"#))
        XCTAssertNil(stream.receive(#"{"type":"broadcastRefused","refusal":"chatNotFound","padding":""#
            + String(repeating: " ", count: 8_000) + #""}"#), "far larger than anything the Mac sends here")
        XCTAssertFalse(stream.sender.wantsPictures)
        XCTAssertNil(stream.sender.refusal)
    }

    // MARK: Helpers

    private func picture(_ corner: BroadcastTestPicture.Corner, step: Int = 0) throws -> CVPixelBuffer {
        try BroadcastTestPicture.make(width: width, height: height, marker: corner, step: step)
    }

    private func mac<Message: Encodable>(_ message: Message) throws -> String {
        String(decoding: try JSONEncoder().encode(message), as: UTF8.self)
    }

    /// The one binary frame among the messages the socket was handed.
    private func frame(in messages: [BroadcastStream.Message]) throws -> RemoteSimulatorFrame {
        let frames = messages.compactMap { message -> Data? in
            if case .binary(let data) = message { return data }
            return nil
        }
        XCTAssertEqual(frames.count, 1)
        return try XCTUnwrap(frames.first.flatMap(RemoteSimulatorFrame.init(data:)), "a frame the Mac parses")
    }
}
