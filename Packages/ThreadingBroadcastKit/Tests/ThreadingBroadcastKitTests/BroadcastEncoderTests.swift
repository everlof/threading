import CoreVideo
import Foundation
import ThreadingRemoteKit
import XCTest
@testable import ThreadingBroadcastKit

/// The phone's encoder against the Mac's decoding steps: every frame it makes must be one the Mac's
/// `PhoneBroadcastDecoder` takes, from bi-planar pictures as ReplayKit hands them over.
final class BroadcastEncoderTests: XCTestCase {
    private let width = 240
    private let height = 520

    func testTheFirstFrameIsAKeyframeWithItsParameterSetsAndDeltasFollow() throws {
        let encoder = BroadcastEncoder()
        let decoder = BroadcastTestDecoder()

        let first = try encode(encoder, try picture(.topLeft), keyframe: false)
        guard case .keyframe(let payload) = first else { return XCTFail("the first frame is a keyframe: \(first)") }
        let keyframe = try XCTUnwrap(RemoteSimulatorVideoKeyframe(payload: payload))
        XCTAssertGreaterThanOrEqual(keyframe.parameterSets.count, 2, "a sequence and a picture parameter set")
        let decoded = try decoder.decode(wire(.h264Key, 1, payload))
        XCTAssertEqual(CVPixelBufferGetWidth(decoded), width)
        XCTAssertEqual(CVPixelBufferGetHeight(decoded), height)
        XCTAssertEqual(try BroadcastTestPicture.brightCorners(of: decoded), [.topLeft])

        for step in 1...3 {
            let output = try encode(encoder, try picture(.bottomRight, step: step), keyframe: false)
            guard case .delta(let delta) = output else { return XCTFail("frame \(step + 1) is a delta: \(output)") }
            let picture = try decoder.decode(wire(.h264Delta, UInt32(step + 1), delta))
            XCTAssertEqual(try BroadcastTestPicture.brightCorners(of: picture), [.bottomRight])
        }
        XCTAssertEqual(decoder.sessionsMade, 1, "deltas decode on the session their keyframe made")
    }

    func testAKeyframeIsForcedOnRequest() throws {
        let encoder = BroadcastEncoder()
        let decoder = BroadcastTestDecoder()
        _ = try decoder.decode(wire(.h264Key, 1, try keyframe(of: encode(encoder, try picture(.topLeft), keyframe: false))))
        guard case .delta = try encode(encoder, try picture(.topLeft, step: 1), keyframe: false) else {
            return XCTFail("a delta follows")
        }

        let forced = try encode(encoder, try picture(.topRight, step: 2), keyframe: true)
        guard case .keyframe(let payload) = forced else { return XCTFail("a keyframe was asked for: \(forced)") }
        // A viewer that lost its place starts again from this frame alone.
        let fresh = BroadcastTestDecoder()
        XCTAssertEqual(try BroadcastTestPicture.brightCorners(of: try fresh.decode(wire(.h264Key, 3, payload))), [.topRight])
    }

    func testANewSizeStartsANewSessionWithAKeyframe() throws {
        let encoder = BroadcastEncoder()
        let decoder = BroadcastTestDecoder()
        _ = try decoder.decode(wire(.h264Key, 1, try keyframe(of: encode(encoder, try picture(.topLeft), keyframe: false))))

        let turned = try BroadcastTestPicture.make(width: height, height: width, marker: .bottomLeft)
        let output = try encode(encoder, turned, keyframe: false)
        guard case .keyframe(let payload) = output else { return XCTFail("a new size starts with a keyframe: \(output)") }
        let decoded = try decoder.decode(wire(.h264Key, 2, payload))
        XCTAssertEqual(decoder.sessionsMade, 2, "new parameter sets make a new session on the Mac")
        XCTAssertEqual(CVPixelBufferGetWidth(decoded), height)
        XCTAssertEqual(CVPixelBufferGetHeight(decoded), width)
        XCTAssertEqual(try BroadcastTestPicture.brightCorners(of: decoded), [.bottomLeft])
    }

    func testAFrameOverTheCeilingIsNotSentTheRateComesDownAndTheNextIsAKeyframe() throws {
        let encoder = BroadcastEncoder(maximumBytes: 64)
        let decoder = BroadcastTestDecoder()
        // Large enough that the rule's rate sits above its floor, so there is room to come down.
        let size = (width: 720, height: 1_560)
        let rate = BroadcastEncoder.bitRate(width: size.width, height: size.height)
        XCTAssertGreaterThan(rate, BroadcastEncoder.Rate.minimumBitRate)

        let large = try BroadcastTestPicture.make(width: size.width, height: size.height, marker: .topLeft)
        XCTAssertEqual(try encode(encoder, large, keyframe: false), .tooLarge)
        XCTAssertEqual(encoder.averageBitRate, rate / 2, "the next keyframe is given half the bits")

        encoder.maximumBytes = RemoteBroadcast.maximumFrameBytes
        let next = try encode(encoder, try BroadcastTestPicture.make(
            width: size.width, height: size.height, marker: .bottomRight, step: 1
        ), keyframe: false)
        guard case .keyframe(let payload) = next else {
            return XCTFail("the Mac never saw the dropped frame, so the next must stand alone: \(next)")
        }
        XCTAssertEqual(try BroadcastTestPicture.brightCorners(of: try decoder.decode(wire(.h264Key, 1, payload))),
                       [.bottomRight])
    }

    func testThePhonesWholeScreenEncodesAtItsOwnSizeInsideTheCeiling() throws {
        // An iPhone 15 Pro Max's screen, which no scaling pool shrinks first.
        let encoder = BroadcastEncoder()
        let decoder = BroadcastTestDecoder()
        let screen = try BroadcastTestPicture.make(width: 1_290, height: 2_796, marker: .topRight)

        let output = try encode(encoder, screen, keyframe: false)
        guard case .keyframe(let payload) = output else { return XCTFail("a keyframe: \(output)") }
        XCTAssertLessThanOrEqual(payload.count, RemoteBroadcast.maximumFrameBytes)
        let decoded = try decoder.decode(wire(.h264Key, 1, payload))
        XCTAssertEqual(CVPixelBufferGetWidth(decoded), 1_290)
        XCTAssertEqual(CVPixelBufferGetHeight(decoded), 2_796)
        XCTAssertEqual(try BroadcastTestPicture.brightCorners(of: decoded), [.topRight])
        XCTAssertEqual(BroadcastEncoder.bitRate(width: 1_290, height: 2_796), 6_000_000, "the Mac's ceiling")
    }

    /// A picture offered while another is encoding, or while its frame is being handed over, is
    /// refused rather than queued; once the frame has been handed over the next one is taken.
    func testABusyEncoderRefusesAPictureInsteadOfQueuingIt() throws {
        let encoder = BroadcastEncoder()
        let handingOver = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        // Handed to one other thread and not touched here again.
        nonisolated(unsafe) let first = try picture(.topLeft)
        let second = try picture(.topRight, step: 1)

        // Started elsewhere, in case VideoToolbox answers on the calling thread.
        DispatchQueue.global().async {
            encoder.encode(first, keyframe: false) { _ in
                handingOver.signal()
                release.wait()
            }
        }
        XCTAssertEqual(handingOver.wait(timeout: .now() + 5), .success, "the first frame comes back")
        XCTAssertFalse(encoder.encode(second, keyframe: false) { _ in XCTFail("never encoded") },
                       "one picture at a time")
        release.signal()

        let inbox = BroadcastTestInbox<BroadcastEncoder.Output>()
        let deadline = Date().addingTimeInterval(5)
        var started = false
        while !started, Date() < deadline {
            started = encoder.encode(second, keyframe: false) { inbox.put($0) }
            if !started { Thread.sleep(forTimeInterval: 0.01) }
        }
        XCTAssertTrue(started, "the next picture is taken once the frame has been handed over")
        guard case .delta = try inbox.next() else { return XCTFail("it continues the stream") }
    }

    func testAnInvalidatedEncoderTakesNothing() throws {
        let encoder = BroadcastEncoder()
        encoder.invalidate()
        XCTAssertFalse(encoder.encode(try picture(.topLeft), keyframe: true) { _ in XCTFail("never encoded") })
    }

    // MARK: Helpers

    private func picture(_ corner: BroadcastTestPicture.Corner, step: Int = 0) throws -> CVPixelBuffer {
        try BroadcastTestPicture.make(width: width, height: height, marker: corner, step: step)
    }

    private func encode(_ encoder: BroadcastEncoder, _ picture: CVPixelBuffer, keyframe: Bool) throws -> BroadcastEncoder.Output {
        let inbox = BroadcastTestInbox<BroadcastEncoder.Output>()
        XCTAssertTrue(encoder.encode(picture, keyframe: keyframe) { inbox.put($0) }, "the encoder takes the picture")
        return try inbox.next()
    }

    private func keyframe(of output: BroadcastEncoder.Output) throws -> Data {
        guard case .keyframe(let payload) = output else {
            XCTFail("a keyframe: \(output)")
            throw BroadcastTestDecoder.Failure.keyframeUnreadable
        }
        return payload
    }

    private func wire(_ tag: RemoteSimulatorFrameTag, _ sequence: UInt32, _ payload: Data) -> Data {
        RemoteSimulatorFrame(tag: tag, sequence: sequence, payload: payload).encoded
    }
}
