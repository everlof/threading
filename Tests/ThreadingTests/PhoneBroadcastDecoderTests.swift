@testable import Threading
import ThreadingRemoteKit
import XCTest

/// A broadcast's H.264 decoded on the Mac: the real VideoToolbox encoder makes the phone's frames,
/// packaged as the wire carries them, and every picture must come out upright on an IOSurface.
final class PhoneBroadcastDecoderTests: XCTestCase {
    private typealias Corner = PhoneBroadcastTestEncoder.Corner

    /// A phone's screen, upright, and the same screen lying on its side.
    private let portrait = (width: 192, height: 320)
    private let landscape = (width: 320, height: 192)

    func testAKeyframeDecodesAtItsSizeAndTheDeltasAfterIt() throws {
        let encoder = try PhoneBroadcastTestEncoder(width: portrait.width, height: portrait.height)
        let decoder = PhoneBroadcastDecoder()
        let keyframe = try encoder.frame(marker: .topLeft, keyframe: true)
        XCTAssertEqual(keyframe.tag, .h264Key)

        let picture = try XCTUnwrap(decoder.decode(keyframe, orientation: .up, arrivedUptimeNanoseconds: 42).picture)
        XCTAssertEqual(picture.image.width, portrait.width)
        XCTAssertEqual(picture.image.height, portrait.height)
        XCTAssertEqual(picture.arrivedUptimeNanoseconds, 42, "a picture keeps the time it reached the Mac")
        XCTAssertEqual(try PhoneBroadcastTestEncoder.redCorners(of: picture), [.topLeft])

        for step in 1...3 {
            let delta = try encoder.frame(marker: .topLeft, step: step, keyframe: false)
            XCTAssertEqual(delta.tag, .h264Delta)
            let next = try XCTUnwrap(decoder.decode(delta, orientation: .up, arrivedUptimeNanoseconds: 42).picture)
            XCTAssertEqual(next.image.width, portrait.width)
            XCTAssertEqual(try PhoneBroadcastTestEncoder.redCorners(of: next), [.topLeft])
        }
    }

    /// Each picture is the upright screen (red at its top left) stored as ReplayKit tags it.
    func testEveryOrientationIsTurnedUpright() throws {
        let stored: [(RemoteBroadcastOrientation, width: Int, height: Int, marker: Corner)] = [
            (.up, portrait.width, portrait.height, .topLeft),
            (.down, portrait.width, portrait.height, .bottomRight),
            // Turned 90° counter-clockwise, so the top left went to the bottom left.
            (.right, landscape.width, landscape.height, .bottomLeft),
            // Turned 90° clockwise, so the top left went to the top right.
            (.left, landscape.width, landscape.height, .topRight),
        ]
        for (orientation, width, height, marker) in stored {
            let encoder = try PhoneBroadcastTestEncoder(width: width, height: height)
            let decoder = PhoneBroadcastDecoder()
            let frame = try encoder.frame(marker: marker, keyframe: true)
            let picture = try XCTUnwrap(
                decoder.decode(frame, orientation: orientation, arrivedUptimeNanoseconds: 1).picture,
                "\(orientation)"
            )
            XCTAssertEqual(picture.image.width, portrait.width, "\(orientation)")
            XCTAssertEqual(picture.image.height, portrait.height, "\(orientation)")
            XCTAssertEqual(try PhoneBroadcastTestEncoder.redCorners(of: picture), [.topLeft], "\(orientation)")

            // The deltas after it are turned the same way, from the pool kept for them.
            let delta = try encoder.frame(marker: marker, step: 1, keyframe: false)
            let next = try XCTUnwrap(decoder.decode(delta, orientation: orientation, arrivedUptimeNanoseconds: 2).picture)
            XCTAssertEqual(try PhoneBroadcastTestEncoder.redCorners(of: next), [.topLeft], "\(orientation)")
        }
    }

    func testAnOrientationThisBuildDoesNotKnowIsShownAsStored() throws {
        let encoder = try PhoneBroadcastTestEncoder(width: landscape.width, height: landscape.height)
        let picture = try XCTUnwrap(PhoneBroadcastDecoder().decode(
            encoder.frame(marker: .bottomRight, keyframe: true),
            orientation: .unknown("upMirrored"),
            arrivedUptimeNanoseconds: 1
        ).picture)
        XCTAssertEqual(picture.image.width, landscape.width)
        XCTAssertEqual(try PhoneBroadcastTestEncoder.redCorners(of: picture), [.bottomRight])
    }

    func testADeltaBeforeAnyKeyframeAsksForOneUntilAKeyframeDecodes() throws {
        let encoder = try PhoneBroadcastTestEncoder(width: portrait.width, height: portrait.height)
        let keyframe = try encoder.frame(marker: .topLeft, keyframe: true)
        let delta = try encoder.frame(marker: .topLeft, step: 1, keyframe: false)
        let decoder = PhoneBroadcastDecoder()

        XCTAssertTrue(decoder.decode(delta, orientation: .up, arrivedUptimeNanoseconds: 1).needsKeyframe)
        XCTAssertTrue(decoder.decode(delta, orientation: .up, arrivedUptimeNanoseconds: 2).needsKeyframe,
                      "still waiting")
        XCTAssertNotNil(decoder.decode(keyframe, orientation: .up, arrivedUptimeNanoseconds: 3).picture)
        XCTAssertNotNil(decoder.decode(delta, orientation: .up, arrivedUptimeNanoseconds: 4).picture)
    }

    func testAFrameThatDoesNotDecodeWaitsForTheNextKeyframe() throws {
        let encoder = try PhoneBroadcastTestEncoder(width: portrait.width, height: portrait.height)
        let decoder = PhoneBroadcastDecoder()
        XCTAssertNotNil(decoder.decode(
            try encoder.frame(marker: .topLeft, keyframe: true), orientation: .up, arrivedUptimeNanoseconds: 1
        ).picture)

        let broken = RemoteSimulatorFrame(tag: .h264Key, sequence: 99, payload: Data([1, 0, 2, 0x67]))
        XCTAssertTrue(decoder.decode(broken, orientation: .up, arrivedUptimeNanoseconds: 2).needsKeyframe)
        let delta = try encoder.frame(marker: .topLeft, step: 1, keyframe: false)
        XCTAssertTrue(decoder.decode(delta, orientation: .up, arrivedUptimeNanoseconds: 3).needsKeyframe,
                      "a delta after a lost frame is not drawn wrong")
        XCTAssertNotNil(decoder.decode(
            try encoder.frame(marker: .topLeft, step: 2, keyframe: true), orientation: .up, arrivedUptimeNanoseconds: 4
        ).picture)
    }

    func testAFrameLetGoLeavesTheDeltasAfterItWaitingForAKeyframe() throws {
        let encoder = try PhoneBroadcastTestEncoder(width: portrait.width, height: portrait.height)
        let decoder = PhoneBroadcastDecoder()
        XCTAssertNotNil(decoder.decode(
            try encoder.frame(marker: .topLeft, keyframe: true), orientation: .up, arrivedUptimeNanoseconds: 1
        ).picture)
        _ = try encoder.frame(marker: .topLeft, step: 1, keyframe: false)
        decoder.skip()
        XCTAssertTrue(decoder.decode(
            try encoder.frame(marker: .topLeft, step: 2, keyframe: false), orientation: .up, arrivedUptimeNanoseconds: 2
        ).needsKeyframe)
    }

    func testANewSizeDecodesAfterItsKeyframe() throws {
        let decoder = PhoneBroadcastDecoder()
        let first = try PhoneBroadcastTestEncoder(width: portrait.width, height: portrait.height)
        XCTAssertNotNil(decoder.decode(
            try first.frame(marker: .topLeft, keyframe: true), orientation: .up, arrivedUptimeNanoseconds: 1
        ).picture)

        let resized = try PhoneBroadcastTestEncoder(width: 256, height: 144)
        let keyframe = try XCTUnwrap(decoder.decode(
            try resized.frame(marker: .bottomLeft, keyframe: true), orientation: .up, arrivedUptimeNanoseconds: 2
        ).picture, "new parameter sets make a new session")
        XCTAssertEqual(keyframe.image.width, 256)
        XCTAssertEqual(keyframe.image.height, 144)
        XCTAssertEqual(try PhoneBroadcastTestEncoder.redCorners(of: keyframe), [.bottomLeft])
        let delta = try XCTUnwrap(decoder.decode(
            try resized.frame(marker: .bottomLeft, step: 1, keyframe: false), orientation: .up, arrivedUptimeNanoseconds: 3
        ).picture)
        XCTAssertEqual(delta.image.width, 256)
    }

    func testAStillIsRefused() {
        let still = RemoteSimulatorFrame(tag: .jpeg, sequence: 1, payload: Data([0xFF, 0xD8, 0xFF]))
        XCTAssertTrue(PhoneBroadcastDecoder().decode(still, orientation: .up, arrivedUptimeNanoseconds: 1).isRefused)
    }

    func testAResetDecoderStartsAgainAtAKeyframe() throws {
        let encoder = try PhoneBroadcastTestEncoder(width: portrait.width, height: portrait.height)
        let decoder = PhoneBroadcastDecoder()
        XCTAssertNotNil(decoder.decode(
            try encoder.frame(marker: .topLeft, keyframe: true), orientation: .right, arrivedUptimeNanoseconds: 1
        ).picture)
        decoder.reset()
        XCTAssertTrue(decoder.decode(
            try encoder.frame(marker: .topLeft, step: 1, keyframe: false), orientation: .right, arrivedUptimeNanoseconds: 2
        ).needsKeyframe)
        XCTAssertNotNil(decoder.decode(
            try encoder.frame(marker: .topLeft, step: 2, keyframe: true), orientation: .right, arrivedUptimeNanoseconds: 3
        ).picture)
    }
}
