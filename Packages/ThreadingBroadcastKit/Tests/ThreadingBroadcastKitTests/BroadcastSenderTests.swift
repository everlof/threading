import Foundation
import ThreadingRemoteKit
import XCTest
@testable import ThreadingBroadcastKit

/// The phone's rules for a broadcast socket, each against the Mac's own: demand, credit, one frame
/// at a time, keyframes, the screen's orientation and the frame-rate cap.
final class BroadcastSenderTests: XCTestCase {
    private let frameInterval = 1.0 / Double(RemoteSimulatorShare.maximumVideoFramesPerSecond)

    // MARK: Demand

    func testNothingIsEncodedUntilTheMacAsksForPictures() {
        var sender = BroadcastSender()
        XCTAssertEqual(sender.decide(at: 0, orientation: .up), .skip(.noDemand))
        XCTAssertFalse(sender.isBusy)

        XCTAssertEqual(sender.receive(.demand(RemoteBroadcastDemand(wanted: true))), .none)
        XCTAssertEqual(sender.decide(at: 1, orientation: .up), .encode(keyframe: true),
                       "the first frame the Mac sees is one it can start from")
    }

    func testDemandEndingStopsEncodingAndItsReturnStartsWithAKeyframe() throws {
        var sender = demanded()
        try send(&sender, .keyframe(bytes(100)), at: 0)
        try send(&sender, .delta(bytes(100)), at: 1)

        _ = sender.receive(.demand(RemoteBroadcastDemand(wanted: false)))
        XCTAssertEqual(sender.decide(at: 2, orientation: .up), .skip(.noDemand))

        _ = sender.receive(.demand(RemoteBroadcastDemand(wanted: true)))
        XCTAssertEqual(sender.decide(at: 3, orientation: .up), .encode(keyframe: true))
    }

    func testAFrameThatOutlivedItsDemandIsNotSentAndTheNextIsAKeyframe() {
        var sender = demanded()
        XCTAssertEqual(sender.decide(at: 0, orientation: .up), .encode(keyframe: true))
        _ = sender.receive(.demand(RemoteBroadcastDemand(wanted: false)))

        XCTAssertNil(sender.encoded(.keyframe(bytes(100))), "nothing on the Mac takes it any more")
        XCTAssertFalse(sender.isBusy)
        XCTAssertEqual(sender.unacknowledgedFrames, 0)

        _ = sender.receive(.demand(RemoteBroadcastDemand(wanted: true)))
        XCTAssertEqual(sender.decide(at: 1, orientation: .up), .encode(keyframe: true))
    }

    // MARK: Keyframes and the chain

    func testTheFirstFrameIsAKeyframeAndDeltasFollowWithRisingSequences() throws {
        var sender = demanded()
        XCTAssertEqual(sender.decide(at: 0, orientation: .up), .encode(keyframe: true))
        let first = try XCTUnwrap(sender.encoded(.keyframe(bytes(500))))
        XCTAssertEqual(first.frame.tag, .h264Key)
        XCTAssertEqual(first.frame.sequence, 1)
        XCTAssertEqual(first.frame.payload, bytes(500))
        XCTAssertNil(first.orientation, "the hello already said how pictures are stored")
        sender.sent()

        XCTAssertEqual(sender.decide(at: 1, orientation: .up), .encode(keyframe: false))
        let second = try XCTUnwrap(sender.encoded(.delta(bytes(40))))
        XCTAssertEqual(second.frame.tag, .h264Delta)
        XCTAssertEqual(second.frame.sequence, 2)
    }

    func testAKeyframeRequestMakesTheNextFrameAKeyframe() throws {
        var sender = demanded()
        try send(&sender, .keyframe(bytes(100)), at: 0)
        XCTAssertEqual(sender.receive(.keyframe(RemoteBroadcastKeyframeRequest())), .none)
        XCTAssertEqual(sender.decide(at: 1, orientation: .up), .encode(keyframe: true))
    }

    func testAKeyframeAskedForWhileADeltaIsEncodingIsTheFrameAfterIt() throws {
        var sender = demanded()
        try send(&sender, .keyframe(bytes(100)), at: 0)
        XCTAssertEqual(sender.decide(at: 1, orientation: .up), .encode(keyframe: false))
        _ = sender.receive(.keyframe(RemoteBroadcastKeyframeRequest()))
        XCTAssertNotNil(sender.encoded(.delta(bytes(30))), "the delta still continues the chain")
        sender.sent()
        XCTAssertEqual(sender.decide(at: 2, orientation: .up), .encode(keyframe: true))
    }

    func testAFrameOverTheCeilingOrAFailedOneIsNotSentAndTheNextIsAKeyframe() throws {
        let unsent: [BroadcastEncoder.Output] = [
            .tooLarge,
            .failed,
            .delta(bytes(RemoteBroadcast.maximumFrameBytes + 1)),
            .delta(Data()),
        ]
        for output in unsent {
            var sender = demanded()
            try send(&sender, .keyframe(bytes(100)), at: 0)
            XCTAssertEqual(sender.decide(at: 1, orientation: .up), .encode(keyframe: false))
            XCTAssertNil(sender.encoded(output), "\(output) is not sent")
            XCTAssertFalse(sender.isBusy)
            XCTAssertEqual(sender.decide(at: 2, orientation: .up), .encode(keyframe: true), "after \(output)")
            let next = try XCTUnwrap(sender.encoded(.keyframe(bytes(100))))
            XCTAssertEqual(next.frame.sequence, 2, "a frame that was not sent takes no sequence number")
        }
    }

    func testAPictureTheEncoderDidNotTakeLeavesTheChainWhole() throws {
        var sender = demanded()
        try send(&sender, .keyframe(bytes(100)), at: 0)
        XCTAssertEqual(sender.decide(at: 1, orientation: .up), .encode(keyframe: false))
        sender.notEncoded()
        XCTAssertFalse(sender.isBusy)
        XCTAssertEqual(sender.decide(at: 2, orientation: .up), .encode(keyframe: false))
    }

    // MARK: One at a time

    func testOnePictureIsEncodedOrSentAtATime() throws {
        var sender = demanded()
        XCTAssertEqual(sender.decide(at: 0, orientation: .up), .encode(keyframe: true))
        XCTAssertEqual(sender.decide(at: 1, orientation: .up), .skip(.busy), "still encoding")

        _ = try XCTUnwrap(sender.encoded(.keyframe(bytes(100))))
        XCTAssertEqual(sender.decide(at: 2, orientation: .up), .skip(.busy), "still being sent")
        XCTAssertNil(sender.encoded(.delta(bytes(10))), "a second answer for one picture is ignored")

        sender.sent()
        XCTAssertEqual(sender.decide(at: 3, orientation: .up), .encode(keyframe: false))
    }

    // MARK: Credit

    func testCreditIsCheckedBeforeEveryFrameAndAnAcknowledgementIsCumulative() throws {
        var sender = demanded()
        for index in 0..<RemoteBroadcast.maximumUnacknowledgedFrames {
            try send(&sender, index == 0 ? .keyframe(bytes(1_000)) : .delta(bytes(1_000)), at: Double(index))
        }
        XCTAssertEqual(sender.unacknowledgedFrames, RemoteBroadcast.maximumUnacknowledgedFrames)
        XCTAssertEqual(sender.decide(at: 10, orientation: .up), .skip(.noCredit))

        _ = sender.receive(.ack(RemoteBroadcastAck(frame: 4)))
        XCTAssertEqual(sender.unacknowledgedFrames, 2, "frames 1 to 4 are consumed")
        XCTAssertEqual(sender.unacknowledgedBytes, 2_000)
        XCTAssertEqual(sender.decide(at: 11, orientation: .up), .encode(keyframe: false))
    }

    func testOneFrameMayTakeTheBytesPastTheCreditAndNothingFollowsItUntilAcknowledged() throws {
        var sender = demanded()
        let large = RemoteBroadcast.maximumUnacknowledgedBytes + 50_000
        try send(&sender, .keyframe(bytes(large)), at: 0)
        XCTAssertEqual(sender.unacknowledgedBytes, large)
        XCTAssertEqual(sender.decide(at: 1, orientation: .up), .skip(.noCredit))

        _ = sender.receive(.ack(RemoteBroadcastAck(frame: 1)))
        XCTAssertEqual(sender.unacknowledgedBytes, 0)
        XCTAssertEqual(sender.decide(at: 2, orientation: .up), .encode(keyframe: false))
    }

    func testTheCreditIsTheMacs() {
        XCTAssertEqual(RemoteBroadcast.maximumUnacknowledgedFrames, 6)
        XCTAssertEqual(RemoteBroadcast.maximumUnacknowledgedBytes, 256 * 1_024)
    }

    // MARK: Orientation

    func testATurnedScreenIsAKeyframeAndItsOrientationIsSaidJustBeforeIt() throws {
        var sender = demanded()
        let hello = sender.hello(machine: "iPhone17,1", osVersion: "27.0.1", orientation: .up)
        XCTAssertEqual(hello, RemoteBroadcastHello(machine: "iPhone17,1", osVersion: "27.0.1", orientation: .up))
        try send(&sender, .keyframe(bytes(100)), at: 0)
        try send(&sender, .delta(bytes(10)), at: 1)

        XCTAssertEqual(sender.decide(at: 2, orientation: .right), .encode(keyframe: true))
        let turned = try XCTUnwrap(sender.encoded(.keyframe(bytes(100))))
        XCTAssertEqual(turned.orientation, RemoteBroadcastOrientationChange(orientation: .right))
        sender.sent()

        XCTAssertEqual(sender.decide(at: 3, orientation: .right), .encode(keyframe: false))
        XCTAssertNil(try XCTUnwrap(sender.encoded(.delta(bytes(10)))).orientation, "said once")
    }

    func testTheHelloSaysHowPicturesAreStoredSoTheFirstFrameNeedsNoChange() throws {
        var sender = BroadcastSender()
        _ = sender.hello(machine: "iPhone16,2", osVersion: "26.1", orientation: .left)
        _ = sender.receive(.demand(RemoteBroadcastDemand(wanted: true)))
        XCTAssertEqual(sender.decide(at: 0, orientation: .left), .encode(keyframe: true))
        XCTAssertNil(try XCTUnwrap(sender.encoded(.keyframe(bytes(100)))).orientation)
    }

    func testATurnedPictureThatWasNotSentIsSaidWithTheNextOne() throws {
        var sender = demanded()
        try send(&sender, .keyframe(bytes(100)), at: 0)
        XCTAssertEqual(sender.decide(at: 1, orientation: .down), .encode(keyframe: true))
        XCTAssertNil(sender.encoded(.tooLarge))

        XCTAssertEqual(sender.decide(at: 2, orientation: .down), .encode(keyframe: true))
        XCTAssertEqual(try XCTUnwrap(sender.encoded(.keyframe(bytes(100)))).orientation,
                       RemoteBroadcastOrientationChange(orientation: .down))
    }

    // MARK: The frame-rate cap

    func testASixtyHertzScreenIsEncodedThirtyTimesASecond() throws {
        var sender = demanded()
        var encoded = 0
        for index in 0..<120 {
            if case .encode = sender.decide(at: Double(index) / 60, orientation: .up) {
                encoded += 1
                _ = sender.encoded(.delta(bytes(10)))
                sender.sent()
                _ = sender.receive(.ack(RemoteBroadcastAck(frame: UInt32.max)))
            }
        }
        XCTAssertEqual(encoded, 60, "every other picture, two seconds at the cap")
    }

    func testJitterIsForgivenButARunOfEarlyPicturesIsNot() throws {
        var sender = demanded()
        var encoded = 0
        // Forty pictures a second, each a little early or late, for three seconds.
        for index in 0..<120 {
            let jitter = (index % 2 == 0 ? 1.0 : -1.0) * 0.003
            if case .encode = sender.decide(at: Double(index) / 40 + jitter, orientation: .up) {
                encoded += 1
                _ = sender.encoded(.delta(bytes(10)))
                sender.sent()
                _ = sender.receive(.ack(RemoteBroadcastAck(frame: UInt32.max)))
            }
        }
        XCTAssertLessThanOrEqual(encoded, 91, "never faster than the cap over a stretch")
        XCTAssertGreaterThanOrEqual(encoded, 85, "and not far below it")
    }

    func testAPictureSoonerThanTheCapIsSkippedAndAClockThatGoesBackStartsAgain() throws {
        var sender = demanded()
        try send(&sender, .keyframe(bytes(100)), at: 100)
        XCTAssertEqual(sender.decide(at: 100 + frameInterval / 2, orientation: .up), .skip(.tooSoon))
        XCTAssertEqual(sender.decide(at: 100 + frameInterval, orientation: .up), .encode(keyframe: false))
        _ = sender.encoded(.delta(bytes(10)))
        sender.sent()

        XCTAssertEqual(sender.decide(at: 5, orientation: .up), .encode(keyframe: false),
                       "a clock that jumped back is not waited out")
    }

    // MARK: Ending

    func testARefusalEndsTheBroadcastForGood() {
        var sender = demanded()
        XCTAssertEqual(sender.receive(.refused(RemoteBroadcastRefused(refusal: .phoneUnknown))),
                       .ended(.phoneUnknown))
        XCTAssertEqual(sender.refusal, .phoneUnknown)
        XCTAssertEqual(sender.decide(at: 0, orientation: .up), .skip(.ended))
        XCTAssertEqual(sender.receive(.refused(RemoteBroadcastRefused(refusal: .replaced))), .none,
                       "the first reason stands")
        _ = sender.receive(.demand(RemoteBroadcastDemand(wanted: true)))
        XCTAssertEqual(sender.decide(at: 1, orientation: .up), .skip(.ended))
    }

    func testAFrameEncodedAfterTheEndIsNotSent() {
        var sender = demanded()
        XCTAssertEqual(sender.decide(at: 0, orientation: .up), .encode(keyframe: true))
        sender.end()
        XCTAssertNil(sender.encoded(.keyframe(bytes(100))))
        XCTAssertEqual(sender.decide(at: 1, orientation: .up), .skip(.ended))
    }

    func testAPausedBroadcastEncodesNothingAndResumesWithAKeyframe() throws {
        var sender = demanded()
        try send(&sender, .keyframe(bytes(100)), at: 0)
        sender.pause()
        XCTAssertEqual(sender.decide(at: 1, orientation: .up), .skip(.paused))
        sender.resume()
        XCTAssertEqual(sender.decide(at: 2, orientation: .up), .encode(keyframe: true))
    }

    func testThePhonesOwnMessagesComingBackChangeNothing() {
        var sender = BroadcastSender()
        XCTAssertEqual(sender.receive(.hello(RemoteBroadcastHello(machine: "x", osVersion: "1", orientation: .up))), .none)
        XCTAssertEqual(sender.receive(.orientation(RemoteBroadcastOrientationChange(orientation: .left))), .none)
        XCTAssertFalse(sender.wantsPictures)
    }

    // MARK: Helpers

    private func demanded() -> BroadcastSender {
        var sender = BroadcastSender()
        _ = sender.receive(.demand(RemoteBroadcastDemand(wanted: true)))
        return sender
    }

    /// Decides, encodes and sends one picture at `time`, which must be chosen.
    private func send(
        _ sender: inout BroadcastSender,
        _ output: BroadcastEncoder.Output,
        at time: TimeInterval,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        guard case .encode = sender.decide(at: time, orientation: .up) else {
            XCTFail("the picture is chosen", file: file, line: line)
            return
        }
        _ = try XCTUnwrap(sender.encoded(output), file: file, line: line)
        sender.sent()
    }

    private func bytes(_ count: Int) -> Data {
        Data(repeating: 0x5A, count: count)
    }
}
