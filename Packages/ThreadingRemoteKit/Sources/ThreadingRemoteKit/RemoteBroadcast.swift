import Foundation

// MARK: - Broadcast

/// An iPhone's own screen, sent to the paired Mac by Threading's broadcast extension.
///
/// Every other screen's pictures start on the Mac and leave it on `/ws/simulator`. A broadcast's
/// pictures start on the phone, so it has a route of its own that runs the other way: the phone opens
/// `/ws/broadcast/<session>`, authenticates with the ordinary first `auth` frame, introduces itself
/// with `broadcastHello`, and then sends its screen as the share's own binary frames
/// (`RemoteSimulatorFrame`): an `h264Key` that carries the stream's parameter sets, then
/// `h264Delta`s. The phone encodes once and never sends a JPEG still.
///
/// The share's video credit is turned round as well. The phone may send a frame while less than
/// the credit is unacknowledged (`hasCredit`), the Mac answers every frame it has decoded or let go
/// with a cumulative `broadcastAck`, and a phone that sends past its credit is closed. The Mac asks
/// for pictures only while something on it takes them (`broadcastDemand`). A phone starts without
/// demand and encodes nothing until asked, so a broadcast nobody watches costs it no battery.
/// `broadcastKeyframe` asks for a keyframe next.
///
/// Which iPhone it is, the Mac decides: the hello says the phone's model and iOS version, and the
/// Mac binds the broadcast only to a phone nothing else could be. The phone's word never names a
/// device. When the Mac refuses or ends a broadcast it says why in `broadcastRefused`, then closes
/// the socket, and the phone does not reconnect.
public enum RemoteBroadcast {
    /// The largest frame payload a phone may send: the share's own ceiling.
    public static let maximumFrameBytes = RemoteSimulatorShare.maximumFrameBytes
    /// The phone's credit: payload bytes and frames it may have sent that the Mac has not
    /// acknowledged. The share's video credit, turned round.
    public static let maximumUnacknowledgedBytes = RemoteSimulatorShare.maximumUnacknowledgedVideoBytes
    public static let maximumUnacknowledgedFrames = RemoteSimulatorShare.maximumUnacknowledgedVideoFrames
    /// The largest text message a phone sends: a hello or an orientation.
    public static let maximumClientMessageBytes = 1_024
    /// How long after `auth` a phone has to say hello; the Mac closes a socket that stays silent.
    public static let helloDeadline: TimeInterval = 5

    /// Whether a frame with this tag may travel on a broadcast socket: H.264, never a still.
    public static func carries(_ tag: RemoteSimulatorFrameTag) -> Bool {
        switch tag {
        case .h264Key, .h264Delta: return true
        case .jpeg: return false
        }
    }

    /// Whether the phone may send another frame while this much is unacknowledged. It is the rule
    /// the Mac sends its own video by, so one frame may take the bytes past the credit, and no
    /// frame may follow it until the Mac has acknowledged enough.
    public static func hasCredit(unacknowledgedFrames: Int, unacknowledgedBytes: Int) -> Bool {
        unacknowledgedFrames < maximumUnacknowledgedFrames && unacknowledgedBytes < maximumUnacknowledgedBytes
    }
}

/// How a phone's pictures are stored, compared with upright.
///
/// ReplayKit hands the broadcast its screen in the sensor's orientation and tags every picture
/// with a `CGImagePropertyOrientation` (`RPVideoSampleOrientationKey`), whose meaning these follow.
/// The phone sends the tag rather than turning the picture, and the Mac turns every picture
/// upright, since everything that shows one assumes it is.
public enum RemoteBroadcastOrientation: RemoteLosslessStringToken {
    /// Stored upright.
    case up
    /// Stored turned 180°.
    case down
    /// Stored turned 90° clockwise from upright, so it is shown by turning it 90° counter-clockwise.
    case left
    /// Stored turned 90° counter-clockwise from upright, so it is shown by turning it 90° clockwise.
    case right
    /// An orientation this build does not know. It is shown as stored.
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "up": self = .up
        case "down": self = .down
        case "left": self = .left
        case "right": self = .right
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .up: return "up"
        case .down: return "down"
        case .left: return "left"
        case .right: return "right"
        case let .unknown(value): return value
        }
    }
}

/// Why the Mac refused or ended a broadcast. They are tokens rather than sentences: each side says
/// them in its own words. An `Error`, so the Mac's decision about a broadcast can be a `Result`.
public enum RemoteBroadcastRefusal: RemoteLosslessStringToken, Error {
    /// The credential is not an owner device's. Only the person's own phones broadcast to the Mac.
    case notOwnerDevice
    /// The Mac has no such chat, or this device cannot see it.
    case chatNotFound
    /// A frame came before the hello, or no hello came within `helloDeadline`.
    case notIntroduced
    /// No iPhone this Mac knows through Xcode has the hello's model and iOS version. Plugging the
    /// phone in once makes it known.
    case phoneUnknown
    /// More than one iPhone this Mac knows has the hello's model and iOS version.
    case phoneAmbiguous
    /// The phone sent a frame past its credit.
    case creditExceeded
    /// A frame that is not H.264, or larger than a frame or a phone's screen may be.
    case frameRefused
    /// A newer broadcast from the same phone took this one's place.
    case replaced
    /// The broadcast was ended on the Mac.
    case endedOnMac
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "notOwnerDevice": self = .notOwnerDevice
        case "chatNotFound": self = .chatNotFound
        case "notIntroduced": self = .notIntroduced
        case "phoneUnknown": self = .phoneUnknown
        case "phoneAmbiguous": self = .phoneAmbiguous
        case "creditExceeded": self = .creditExceeded
        case "frameRefused": self = .frameRefused
        case "replaced": self = .replaced
        case "endedOnMac": self = .endedOnMac
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .notOwnerDevice: return "notOwnerDevice"
        case .chatNotFound: return "chatNotFound"
        case .notIntroduced: return "notIntroduced"
        case .phoneUnknown: return "phoneUnknown"
        case .phoneAmbiguous: return "phoneAmbiguous"
        case .creditExceeded: return "creditExceeded"
        case .frameRefused: return "frameRefused"
        case .replaced: return "replaced"
        case .endedOnMac: return "endedOnMac"
        case let .unknown(value): return value
        }
    }
}

/// Every text message type on a broadcast socket, in both directions.
public enum RemoteBroadcastMessageType: String, CaseIterable, Sendable {
    // Phone → Mac
    case hello = "broadcastHello"
    case orientation = "broadcastOrientation"
    // Mac → phone
    case ack = "broadcastAck"
    case demand = "broadcastDemand"
    case keyframe = "broadcastKeyframe"
    case refused = "broadcastRefused"
}

/// The phone's first message after `auth`: what it says it is, and how its pictures are stored.
public struct RemoteBroadcastHello: Codable, Equatable, Sendable {
    public let type: String
    /// The model as `utsname.machine` gives it, such as "iPhone17,1": CoreDevice's `productType`.
    public let machine: String
    /// The iOS version, such as "27.0.1".
    public let osVersion: String
    public let orientation: RemoteBroadcastOrientation

    public init(machine: String, osVersion: String, orientation: RemoteBroadcastOrientation) {
        type = RemoteBroadcastMessageType.hello.rawValue
        self.machine = machine
        self.osVersion = osVersion
        self.orientation = orientation
    }
}

/// The phone's pictures are stored another way from now on. Sent after a rotation, before the
/// keyframe that follows it.
public struct RemoteBroadcastOrientationChange: Codable, Equatable, Sendable {
    public let type: String
    public let orientation: RemoteBroadcastOrientation

    public init(orientation: RemoteBroadcastOrientation) {
        type = RemoteBroadcastMessageType.orientation.rawValue
        self.orientation = orientation
    }
}

/// The Mac has consumed `frame` and every frame sent before it: decoded, or let go while nothing
/// on the Mac took pictures.
///
/// The Mac's messages avoid the session socket's envelope names (`session`, `revision`,
/// `sequence`, `streamID`, `terminal`), as `simulatorState` does, so the sequence is `frame`, the
/// key `simulatorAck` uses.
public struct RemoteBroadcastAck: Codable, Equatable, Sendable {
    public let type: String
    public let frame: UInt32

    public init(frame: UInt32) {
        type = RemoteBroadcastMessageType.ack.rawValue
        self.frame = frame
    }
}

/// Whether something on the Mac takes pictures. A phone without demand encodes nothing.
public struct RemoteBroadcastDemand: Codable, Equatable, Sendable {
    public let type: String
    public let wanted: Bool

    public init(wanted: Bool) {
        type = RemoteBroadcastMessageType.demand.rawValue
        self.wanted = wanted
    }
}

/// The next frame the phone sends must be a keyframe.
public struct RemoteBroadcastKeyframeRequest: Codable, Equatable, Sendable {
    public let type: String

    public init() {
        type = RemoteBroadcastMessageType.keyframe.rawValue
    }
}

/// Why the Mac ended the broadcast. It closes the socket after this.
public struct RemoteBroadcastRefused: Codable, Equatable, Sendable {
    public let type: String
    public let refusal: RemoteBroadcastRefusal

    public init(refusal: RemoteBroadcastRefusal) {
        type = RemoteBroadcastMessageType.refused.rawValue
        self.refusal = refusal
    }
}

/// One text message on a broadcast socket, read by its `type`, so both ends parse with one
/// definition.
public enum RemoteBroadcastMessage: Equatable, Sendable {
    case hello(RemoteBroadcastHello)
    case orientation(RemoteBroadcastOrientationChange)
    case ack(RemoteBroadcastAck)
    case demand(RemoteBroadcastDemand)
    case keyframe(RemoteBroadcastKeyframeRequest)
    case refused(RemoteBroadcastRefused)

    /// Nil for anything this build does not read: not JSON, a type it does not know, or a known
    /// type without its fields. Either end ignores those.
    public init?(data: Data) {
        struct Envelope: Decodable { let type: String }
        let decoder = JSONDecoder()
        guard let envelope = try? decoder.decode(Envelope.self, from: data),
              let type = RemoteBroadcastMessageType(rawValue: envelope.type) else { return nil }
        do {
            switch type {
            case .hello: self = .hello(try decoder.decode(RemoteBroadcastHello.self, from: data))
            case .orientation:
                self = .orientation(try decoder.decode(RemoteBroadcastOrientationChange.self, from: data))
            case .ack: self = .ack(try decoder.decode(RemoteBroadcastAck.self, from: data))
            case .demand: self = .demand(try decoder.decode(RemoteBroadcastDemand.self, from: data))
            case .keyframe: self = .keyframe(try decoder.decode(RemoteBroadcastKeyframeRequest.self, from: data))
            case .refused: self = .refused(try decoder.decode(RemoteBroadcastRefused.self, from: data))
            }
        } catch {
            return nil
        }
    }
}
