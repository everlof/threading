import XCTest

@testable import ThreadingRemoteKit

/// A broadcast socket's bytes are read by a Mac and a phone extension released apart, so these
/// tests spell them out: the message types and keys, the tokens a newer build may add, and the
/// bounds both ends keep.
final class RemoteBroadcastTests: XCTestCase {
    // MARK: Messages

    func testEveryMessageRoundTripsWithItsType() throws {
        let messages: [(RemoteBroadcastMessage, String)] = [
            (.hello(RemoteBroadcastHello(machine: "iPhone17,1", osVersion: "27.0.1", orientation: .right)),
             "broadcastHello"),
            (.orientation(RemoteBroadcastOrientationChange(orientation: .left)), "broadcastOrientation"),
            (.ack(RemoteBroadcastAck(frame: 0x0102_0304)), "broadcastAck"),
            (.demand(RemoteBroadcastDemand(wanted: true)), "broadcastDemand"),
            (.keyframe(RemoteBroadcastKeyframeRequest()), "broadcastKeyframe"),
            (.refused(RemoteBroadcastRefused(refusal: .phoneAmbiguous)), "broadcastRefused"),
        ]
        XCTAssertEqual(Set(messages.map(\.1)), Set(RemoteBroadcastMessageType.allCases.map(\.rawValue)),
                       "every type is covered")
        for (message, type) in messages {
            let data = try encoded(message)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(object["type"] as? String, type)
            XCTAssertEqual(RemoteBroadcastMessage(data: data), message, type)
        }
    }

    func testMessagesKeepTheirKeys() throws {
        let hello = try object(.hello(RemoteBroadcastHello(machine: "iPhone17,1", osVersion: "27.0.1", orientation: .up)))
        XCTAssertEqual(hello as? [String: String],
                       ["type": "broadcastHello", "machine": "iPhone17,1", "osVersion": "27.0.1", "orientation": "up"])
        let orientation = try object(.orientation(RemoteBroadcastOrientationChange(orientation: .down)))
        XCTAssertEqual(orientation as? [String: String], ["type": "broadcastOrientation", "orientation": "down"])
        let ack = try object(.ack(RemoteBroadcastAck(frame: 42)))
        XCTAssertEqual(ack["frame"] as? Int, 42)
        XCTAssertEqual(ack.count, 2)
        let demand = try object(.demand(RemoteBroadcastDemand(wanted: false)))
        XCTAssertEqual(demand["wanted"] as? Bool, false)
        XCTAssertEqual(demand.count, 2)
        let keyframe = try object(.keyframe(RemoteBroadcastKeyframeRequest()))
        XCTAssertEqual(keyframe as? [String: String], ["type": "broadcastKeyframe"])
        let refused = try object(.refused(RemoteBroadcastRefused(refusal: .creditExceeded)))
        XCTAssertEqual(refused as? [String: String], ["type": "broadcastRefused", "refusal": "creditExceeded"])
    }

    func testTheMacsMessagesAvoidTheSessionEnvelopeKeys() throws {
        let fromMac: [RemoteBroadcastMessage] = [
            .ack(RemoteBroadcastAck(frame: 1)),
            .demand(RemoteBroadcastDemand(wanted: true)),
            .keyframe(RemoteBroadcastKeyframeRequest()),
            .refused(RemoteBroadcastRefused(refusal: .replaced)),
        ]
        for message in fromMac {
            let keys = try object(message).keys
            for reserved in ["session", "revision", "streamID", "sequence", "terminal"] {
                XCTAssertFalse(keys.contains(reserved), "\(reserved) is decoded with a fixed shape by the session socket")
            }
        }
    }

    func testTokensFromANewerBuildSurvive() throws {
        let json = Data(#"""
        {"type":"broadcastHello","machine":"iPhone19,2","osVersion":"28.0","orientation":"upMirrored","codecs":["hevc"]}
        """#.utf8)
        guard case .hello(let hello) = RemoteBroadcastMessage(data: json) else {
            return XCTFail("A hello with an orientation this build does not know is still a hello")
        }
        XCTAssertEqual(hello.orientation, .unknown("upMirrored"))
        XCTAssertEqual(RemoteBroadcastMessage(data: try encoded(.hello(hello))), .hello(hello))

        let refused = Data(#"{"type":"broadcastRefused","refusal":"phoneTooHot"}"#.utf8)
        guard case .refused(let message) = RemoteBroadcastMessage(data: refused) else {
            return XCTFail("A refusal this build does not know is still a refusal")
        }
        XCTAssertEqual(message.refusal, .unknown("phoneTooHot"))
        XCTAssertEqual(try object(.refused(message))["refusal"] as? String, "phoneTooHot")
    }

    func testTokensKeepTheirWireSpelling() {
        let orientations: [(RemoteBroadcastOrientation, String)] = [
            (.up, "up"), (.down, "down"), (.left, "left"), (.right, "right"),
        ]
        for (orientation, spelling) in orientations {
            XCTAssertEqual(orientation.rawValue, spelling)
            XCTAssertEqual(RemoteBroadcastOrientation(rawValue: spelling), orientation)
        }
        let refusals: [(RemoteBroadcastRefusal, String)] = [
            (.notOwnerDevice, "notOwnerDevice"), (.chatNotFound, "chatNotFound"),
            (.notIntroduced, "notIntroduced"), (.phoneUnknown, "phoneUnknown"),
            (.phoneAmbiguous, "phoneAmbiguous"), (.creditExceeded, "creditExceeded"),
            (.frameRefused, "frameRefused"), (.replaced, "replaced"), (.endedOnMac, "endedOnMac"),
        ]
        for (refusal, spelling) in refusals {
            XCTAssertEqual(refusal.rawValue, spelling)
            XCTAssertEqual(RemoteBroadcastRefusal(rawValue: spelling), refusal)
        }
    }

    func testAMessageThisBuildCannotReadIsNoMessage() {
        XCTAssertNil(RemoteBroadcastMessage(data: Data("not json".utf8)))
        XCTAssertNil(RemoteBroadcastMessage(data: Data(#"{"type":"broadcastWave"}"#.utf8)), "an unknown type")
        XCTAssertNil(RemoteBroadcastMessage(data: Data(#"{"type":"simulatorAck","frame":1}"#.utf8)),
                     "another socket's message")
        XCTAssertNil(RemoteBroadcastMessage(data: Data(#"{"type":"broadcastHello","machine":"iPhone17,1"}"#.utf8)),
                     "a hello without its version and orientation")
        XCTAssertNil(RemoteBroadcastMessage(data: Data(#"{"type":"broadcastAck","frame":-1}"#.utf8)),
                     "a frame no sequence can be")
    }

    // MARK: Bounds

    func testAPhonesMessagesFitItsBound() throws {
        let hello = RemoteBroadcastHello(machine: "iPhone17,1", osVersion: "27.0.1", orientation: .right)
        XCTAssertLessThan(try encoded(.hello(hello)).count, RemoteBroadcast.maximumClientMessageBytes)
        let rotation = RemoteBroadcastOrientationChange(orientation: .left)
        XCTAssertLessThan(try encoded(.orientation(rotation)).count, RemoteBroadcast.maximumClientMessageBytes)
        XCTAssertEqual(RemoteBroadcast.maximumClientMessageBytes, 1_024)
        XCTAssertEqual(RemoteBroadcast.helloDeadline, 5)
    }

    func testAFrameIsTheSharesOwnAndOnlyVideo() {
        XCTAssertTrue(RemoteBroadcast.carries(.h264Key))
        XCTAssertTrue(RemoteBroadcast.carries(.h264Delta))
        XCTAssertFalse(RemoteBroadcast.carries(.jpeg), "the phone encodes once, as video")
        XCTAssertEqual(RemoteBroadcast.maximumFrameBytes, RemoteSimulatorShare.maximumFrameBytes)
    }

    func testTheCreditIsTheSharesVideoCreditTurnedRound() {
        XCTAssertEqual(RemoteBroadcast.maximumUnacknowledgedBytes, RemoteSimulatorShare.maximumUnacknowledgedVideoBytes)
        XCTAssertEqual(RemoteBroadcast.maximumUnacknowledgedFrames, RemoteSimulatorShare.maximumUnacknowledgedVideoFrames)
        XCTAssertTrue(RemoteBroadcast.hasCredit(unacknowledgedFrames: 0, unacknowledgedBytes: 0))
        XCTAssertTrue(RemoteBroadcast.hasCredit(
            unacknowledgedFrames: RemoteBroadcast.maximumUnacknowledgedFrames - 1,
            unacknowledgedBytes: RemoteBroadcast.maximumUnacknowledgedBytes - 1
        ), "a frame may leave while anything is left, so a keyframe larger than the credit still goes")
        XCTAssertFalse(RemoteBroadcast.hasCredit(
            unacknowledgedFrames: RemoteBroadcast.maximumUnacknowledgedFrames, unacknowledgedBytes: 0
        ))
        XCTAssertFalse(RemoteBroadcast.hasCredit(
            unacknowledgedFrames: 1, unacknowledgedBytes: RemoteBroadcast.maximumUnacknowledgedBytes
        ))
    }

    // MARK: The feature

    func testThePhoneLooksForTheFeatureByItsSpellingAndAnOlderPhoneReadsPastIt() throws {
        XCTAssertEqual(RemoteRESTFeature.phoneBroadcast.rawValue, "phone-broadcast")
        // Features travel as strings, so a phone built before this one decodes the list with it
        // and finds only the names it looks for.
        let me = RemoteMeDTO(
            serverProtocol: RemoteProtocolInfo(),
            share: .init(label: "owner", scope: .all, capability: .interact, expiresAt: nil),
            sessions: [],
            features: [RemoteRESTFeature.simulatorSharing.rawValue, RemoteRESTFeature.phoneBroadcast.rawValue,
                       "a-feature-from-a-newer-mac"]
        )
        let decoded = try JSONDecoder().decode(RemoteMeDTO.self, from: JSONEncoder().encode(me))
        XCTAssertEqual(decoded.features?.contains(RemoteRESTFeature.phoneBroadcast.rawValue), true)
        XCTAssertEqual(decoded.features?.contains(RemoteRESTFeature.simulatorSharing.rawValue), true)
    }

    // MARK: Helpers

    private func encoded(_ message: RemoteBroadcastMessage) throws -> Data {
        let encoder = JSONEncoder()
        switch message {
        case .hello(let hello): return try encoder.encode(hello)
        case .orientation(let change): return try encoder.encode(change)
        case .ack(let ack): return try encoder.encode(ack)
        case .demand(let demand): return try encoder.encode(demand)
        case .keyframe(let request): return try encoder.encode(request)
        case .refused(let refused): return try encoder.encode(refused)
        }
    }

    private func object(_ message: RemoteBroadcastMessage) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: encoded(message)) as? [String: Any])
    }
}
