import XCTest

@testable import ThreadingRemoteKit

/// A simulator socket's bytes are read by two builds released apart, so these tests spell them
/// out: the frame header, the message keys and the tokens a newer Mac may add.
final class RemoteSimulatorShareTests: XCTestCase {
    // MARK: Frames

    func testFrameHeaderIsATagAndABigEndianSequence() throws {
        let frame = RemoteSimulatorFrame(tag: .jpeg, sequence: 0x0102_0304, payload: Data([0xFF, 0xD8, 0xFF]))
        let bytes = [UInt8](frame.encoded)
        XCTAssertEqual(bytes, [1, 0x01, 0x02, 0x03, 0x04, 0xFF, 0xD8, 0xFF])
        XCTAssertEqual(RemoteSimulatorFrame(data: frame.encoded), frame)
    }

    func testFrameDecodesFromASliceOfALargerBuffer() throws {
        let frame = RemoteSimulatorFrame(tag: .jpeg, sequence: 7, payload: Data(repeating: 0xAB, count: 32))
        let buffer = Data([0, 0, 0]) + frame.encoded
        let slice = buffer.dropFirst(3)
        XCTAssertEqual(RemoteSimulatorFrame(data: Data(slice)), frame)
        XCTAssertEqual(RemoteSimulatorFrame(data: slice), frame)
    }

    func testFramesANewerMacMightSendAreSkippedNotMisread() {
        XCTAssertNil(RemoteSimulatorFrame(data: Data([9, 0, 0, 0, 1, 0xFF])), "an unknown tag is not a picture")
        XCTAssertNil(RemoteSimulatorFrame(data: Data([1, 0, 0, 0, 1])), "a header with no picture")
        XCTAssertNil(RemoteSimulatorFrame(data: Data([1, 0, 0])), "a cut-off header")
        let oversized = Data([1, 0, 0, 0, 1]) + Data(count: RemoteSimulatorShare.maximumFrameBytes + 1)
        XCTAssertNil(RemoteSimulatorFrame(data: oversized), "over the frame ceiling")
    }

    func testTwoFramesInFlightStayUnderTheServerSendBacklog() {
        let backlog = 2 * 1_024 * 1_024
        let worstCase = RemoteSimulatorShare.maximumUnacknowledgedFrames
            * (RemoteSimulatorShare.maximumFrameBytes + RemoteSimulatorFrame.headerBytes + 14)
        XCTAssertLessThan(worstCase, backlog)
    }

    func testVideoCreditStaysUnderTheServerSendBacklog() {
        // The Mac sends while it is under the byte credit, so the most in flight is just under the
        // credit, plus one frame at the ceiling, plus every frame's header.
        let backlog = 2 * 1_024 * 1_024
        let worstCase = RemoteSimulatorShare.maximumUnacknowledgedVideoBytes
            + RemoteSimulatorShare.maximumFrameBytes
            + RemoteSimulatorShare.maximumUnacknowledgedVideoFrames * (RemoteSimulatorFrame.headerBytes + 14)
        XCTAssertLessThan(worstCase, backlog)
    }

    func testVideoFramesKeepTheirTags() throws {
        XCTAssertEqual(RemoteSimulatorFrameTag.h264Key.rawValue, 2)
        XCTAssertEqual(RemoteSimulatorFrameTag.h264Delta.rawValue, 3)
        let delta = RemoteSimulatorFrame(tag: .h264Delta, sequence: 9, payload: Data([0, 0, 0, 1, 0x41]))
        XCTAssertEqual(RemoteSimulatorFrame(data: delta.encoded), delta)
    }

    func testAKeyframeCarriesItsParameterSetsBeforeThePicture() throws {
        let sps = Data([0x67, 0x64, 0x00, 0x1F])
        let pps = Data([0x68, 0xEE, 0x3C, 0x80])
        let picture = Data([0, 0, 0, 2, 0x65, 0x88])
        let keyframe = RemoteSimulatorVideoKeyframe(parameterSets: [sps, pps], sample: picture)
        let payload = try XCTUnwrap(keyframe.payload)
        XCTAssertEqual([UInt8](payload), [2, 0, 4] + [UInt8](sps) + [0, 4] + [UInt8](pps) + [UInt8](picture))
        XCTAssertEqual(RemoteSimulatorVideoKeyframe(payload: payload), keyframe)
        XCTAssertEqual(RemoteSimulatorVideoKeyframe(payload: payload.dropFirst(0)), keyframe,
                       "a slice reads like the bytes it holds")
    }

    func testAKeyframeThatCannotBeReadIsNoKeyframe() {
        XCTAssertNil(RemoteSimulatorVideoKeyframe(payload: Data()), "empty")
        XCTAssertNil(RemoteSimulatorVideoKeyframe(payload: Data([0, 1, 2])), "no parameter sets")
        XCTAssertNil(RemoteSimulatorVideoKeyframe(payload: Data([9] + [UInt8](repeating: 1, count: 40))),
                     "more parameter sets than a stream has")
        XCTAssertNil(RemoteSimulatorVideoKeyframe(payload: Data([1, 0, 9, 0x67])), "a cut-off set")
        XCTAssertNil(RemoteSimulatorVideoKeyframe(payload: Data([1, 0, 0, 0x65])), "an empty set")
        XCTAssertNil(RemoteSimulatorVideoKeyframe(payload: Data([1, 0, 1, 0x67])), "no picture after the sets")
        XCTAssertNil(RemoteSimulatorVideoKeyframe(parameterSets: [], sample: Data([1])).payload)
        XCTAssertNil(RemoteSimulatorVideoKeyframe(parameterSets: [Data()], sample: Data([1])).payload)
        XCTAssertNil(RemoteSimulatorVideoKeyframe(parameterSets: [Data([1])], sample: Data()).payload)
    }

    func testCodecsAreAShortListAndUnknownOnesSurvive() {
        XCTAssertEqual(RemoteSimulatorCodec.list(fromQuery: "h264,jpeg"), [.h264, .jpeg])
        XCTAssertEqual(RemoteSimulatorCodec.list(fromQuery: "av1, h264"), [.unknown("av1"), .h264])
        XCTAssertEqual(RemoteSimulatorCodec.list(fromQuery: nil), [])
        let long = Array(repeating: "x", count: 50).joined(separator: ",")
        XCTAssertEqual(RemoteSimulatorCodec.list(fromQuery: long).count, RemoteSimulatorShare.maximumListedCodecs)
        XCTAssertEqual(RemoteSimulatorCodec.query([.h264, .unknown("av1")]), "h264,av1")
    }

    // MARK: Messages

    func testStateKeepsItsWireShapeAndAvoidsTheSessionEnvelopeKeys() throws {
        let state = RemoteSimulatorStateDTO(
            deviceID: "A1B2", deviceName: "iPhone 17 Pro", access: .control,
            status: .paused, reason: .deviceBusy, touchHolder: .someoneElse
        )
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any]
        )
        XCTAssertEqual(object["type"] as? String, "simulatorState")
        XCTAssertEqual(object["access"] as? String, "control")
        XCTAssertEqual(object["status"] as? String, "paused")
        XCTAssertEqual(object["reason"] as? String, "deviceBusy")
        XCTAssertEqual(object["touchHolder"] as? String, "someoneElse")
        for reserved in ["session", "revision", "streamID", "sequence", "terminal"] {
            XCTAssertNil(object[reserved], "\(reserved) is decoded with a fixed shape by the session socket")
        }
        XCTAssertEqual(try JSONDecoder().decode(RemoteSimulatorStateDTO.self, from: JSONEncoder().encode(state)), state)
    }

    func testTokensFromANewerMacSurviveAndNeverAllowInput() throws {
        let json = Data(#"""
        {"type":"simulatorState","deviceID":"A","deviceName":"iPad","access":"drive","status":"recording",
         "reason":"cosmicRays","touchHolder":"agent"}
        """#.utf8)
        let state = try JSONDecoder().decode(RemoteSimulatorStateDTO.self, from: json)
        XCTAssertEqual(state.access, .unknown("drive"))
        XCTAssertFalse(state.access.allowsInput, "a token this build does not know is watched, not driven")
        XCTAssertEqual(state.status, .unknown("recording"))
        XCTAssertEqual(state.reason, .unknown("cosmicRays"))
        XCTAssertEqual(state.touchHolder, .unknown("agent"))
    }

    func testOnlyControlAllowsInput() {
        XCTAssertTrue(RemoteSimulatorAccess.control.allowsInput)
        XCTAssertFalse(RemoteSimulatorAccess.view.allowsInput)
    }

    func testAKeyframeRequestIsATypeAndNothingElse() throws {
        let data = try JSONEncoder().encode(RemoteSimulatorClientMessage.keyframeRequest)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object as? [String: String], ["type": "simulatorKeyframe"])
    }

    func testClientMessagesKeepTheirKeys() throws {
        let touch = RemoteSimulatorClientMessage.touch(.moved, x: 0.25, y: 0.75)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(touch)) as? [String: Any]
        )
        XCTAssertEqual(object["type"] as? String, "simulatorTouch")
        XCTAssertEqual(object["phase"] as? String, "moved")
        XCTAssertEqual(object["x"] as? Double, 0.25)
        XCTAssertEqual(object["y"] as? Double, 0.75)

        let ack = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(RemoteSimulatorClientMessage.ack(frame: 42))
        ) as? [String: Any]
        XCTAssertEqual(ack?["type"] as? String, "simulatorAck")
        XCTAssertEqual(ack?["frame"] as? Int, 42)
        XCTAssertLessThan(
            try JSONEncoder().encode(RemoteSimulatorClientMessage.touch(.began, x: 0.123456789, y: 0.987654321)).count,
            RemoteSimulatorShare.maximumClientMessageBytes
        )
    }

    func testAPointOutsideThePictureIsNoPoint() {
        XCTAssertNotNil(RemoteSimulatorClientMessage.tap(x: 0, y: 1).point)
        XCTAssertNil(RemoteSimulatorClientMessage.tap(x: -0.01, y: 0.5).point)
        XCTAssertNil(RemoteSimulatorClientMessage.tap(x: 0.5, y: 1.01).point)
        XCTAssertNil(RemoteSimulatorClientMessage.tap(x: .nan, y: 0.5).point)
        XCTAssertNil(RemoteSimulatorClientMessage.tap(x: .infinity, y: 0.5).point)
        XCTAssertNil(RemoteSimulatorClientMessage(type: .tap).point)
    }

    // MARK: Workspace

    func testAnOlderMacsWorkspaceHasNoSimulators() throws {
        let workspace = try JSONDecoder().decode(
            RemoteWorkspaceDTO.self,
            from: Data(#"{"browserTabs":[]}"#.utf8)
        )
        XCTAssertNil(workspace.simulators)
    }

    func testWorkspaceListsSimulatorsWithTheirAccess() throws {
        let workspace = RemoteWorkspaceDTO(
            browserTabs: [],
            simulators: [RemoteSimulatorDTO(id: "UDID-1", name: "iPhone 17 Pro", runtime: "iOS 26.5", access: .view)]
        )
        let decoded = try JSONDecoder().decode(RemoteWorkspaceDTO.self, from: JSONEncoder().encode(workspace))
        XCTAssertEqual(decoded, workspace)
        XCTAssertEqual(decoded.simulators?.first?.access, .view)
    }

    func testAnOlderPhoneIgnoresASimulatorWorkspaceChangeInsteadOfMisreadingIt() throws {
        let change = RemoteWorkspaceChangedDTO(kind: .simulator)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(change)) as? [String: Any]
        )
        XCTAssertEqual(object["type"] as? String, "workspaceChanged")
        XCTAssertEqual(object["kind"] as? String, "simulator")
    }

    // MARK: Bounds

    func testRequestedSizeIsClampedAndDefaulted() {
        XCTAssertEqual(RemoteSimulatorShare.clampedPixelLongSide(nil), RemoteSimulatorShare.defaultPixelLongSide)
        XCTAssertEqual(RemoteSimulatorShare.clampedPixelLongSide(10), RemoteSimulatorShare.minimumPixelLongSide)
        XCTAssertEqual(RemoteSimulatorShare.clampedPixelLongSide(100_000), RemoteSimulatorShare.maximumPixelLongSide)
        XCTAssertEqual(RemoteSimulatorShare.clampedPixelLongSide(1_179), 1_179)
    }

    func testNamesAreOneBoundedLine() {
        XCTAssertEqual(RemoteSimulatorShare.boundedName("iPhone 17 Pro\nsecond line"), "iPhone 17 Pro")
        let long = String(repeating: "å", count: 200)
        let bounded = RemoteSimulatorShare.boundedName(long)
        XCTAssertLessThanOrEqual(bounded.utf8.count, RemoteSimulatorShare.maximumNameBytes)
        XCTAssertTrue(bounded.hasSuffix("…"))
    }
}
