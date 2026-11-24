import Foundation

// MARK: - Simulator sharing

/// A Mac's iOS Simulator seen from a phone, and driven from it when the Mac allows.
///
/// The Mac owns everything: which simulators a viewer may see, whether it may touch them, and
/// every pixel. A viewer opens one socket per simulator,
/// `/ws/simulator/<session>?device=<id>&px=<long side>&codecs=<list>`, authenticates with the
/// ordinary first `auth` frame, and then receives its whole state as `simulatorState` text frames
/// and the screen as tagged binary frames (`RemoteSimulatorFrame`). It answers each frame it has
/// drawn with `simulatorAck`. The Mac keeps only a bounded amount in flight and holds only the
/// newest picture beyond that, so a slow route shows a lower frame rate instead of growing a
/// queue — the server closes a socket whose send backlog passes 2 MiB.
///
/// A viewer that lists `h264` in `codecs` gets video: keyframes that carry their own parameter
/// sets, then deltas. Any other viewer gets JPEG stills, and a viewer that asked for video must
/// still draw a JPEG frame, since the Mac falls back to stills when it cannot encode.
///
/// What a viewer may do is decided on the Mac for every message, never from what the phone
/// shows: input from a `view` viewer is refused.
public enum RemoteSimulatorShare {
    /// The query item naming the simulator, beside the session in the socket's path.
    public static let deviceQueryName = "device"
    /// The query item asking for frames at most this many pixels on their longest side.
    public static let pixelLongSideQueryName = "px"
    /// The query item listing the codecs a viewer decodes, separated by commas.
    public static let codecsQueryName = "codecs"
    /// The most codecs a viewer's list is read for.
    public static let maximumListedCodecs = 8
    /// JPEG stills the Mac may have sent that the phone has not acknowledged.
    public static let maximumUnacknowledgedFrames = 2
    /// Video's credit: bytes the Mac may have sent that the phone has not acknowledged. A video
    /// frame is far smaller than a still, so credit is counted in bytes, with a frame bound
    /// beside it to keep the delay short on a fast route.
    public static let maximumUnacknowledgedVideoBytes = 256 * 1_024
    public static let maximumUnacknowledgedVideoFrames = 6
    /// The most frames a second the Mac encodes as video for one viewer.
    public static let maximumVideoFramesPerSecond = 30
    /// The largest encoded frame. Two in flight stay well under the server's 2 MiB send backlog.
    public static let maximumFrameBytes = 768 * 1_024
    /// The bounds of what a viewer may ask for. The Mac never encodes above the device's own
    /// pixels either.
    public static let minimumPixelLongSide = 320
    public static let maximumPixelLongSide = 2_048
    /// What a viewer that asks for nothing gets.
    public static let defaultPixelLongSide = 1_280
    /// The most frames a second the Mac encodes for one viewer.
    public static let maximumFramesPerSecond = 15
    /// A remote finger that neither moves nor lifts for this long is lifted by the Mac: the
    /// phone that held it has most likely lost its route.
    public static let touchIdleLimit: TimeInterval = 10
    /// The longest device name either side keeps, in bytes.
    public static let maximumNameBytes = 160
    /// The most devices one session lists: a Simulator workspace holds four, and the chat's
    /// iPhone pane adds one.
    public static let maximumListedSimulators = 5
    /// The largest message a phone sends on a simulator socket: an acknowledgement or a touch.
    public static let maximumClientMessageBytes = 1_024
    /// A phone sends moves no faster than this; the Mac drops what arrives faster.
    public static let minimumMoveInterval: TimeInterval = 1.0 / 120

    /// A requested long side clamped into the range the Mac encodes, or the default when the
    /// request is absent or not a number.
    public static func clampedPixelLongSide(_ requested: Int?) -> Int {
        guard let requested else { return defaultPixelLongSide }
        return min(maximumPixelLongSide, max(minimumPixelLongSide, requested))
    }

    /// A name bounded to `maximumNameBytes` on a character boundary, on one line.
    public static func boundedName(_ name: String) -> String {
        let line = name.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.utf8.count > maximumNameBytes else { return trimmed }
        var result = ""
        for character in trimmed {
            guard result.utf8.count + String(character).utf8.count <= maximumNameBytes - 3 else { break }
            result.append(character)
        }
        return result + "…"
    }
}

/// The close codes a simulator socket ends with, beside the remote door's own (4001 unauthorized,
/// 4003 forbidden, 4004 unknown). A viewer never reconnects after one of them.
public enum RemoteSimulatorShareClose {
    /// The viewer ended for the reason its last `simulatorState` gave.
    public static let ended: UInt16 = 4010
}

/// What a viewer may do with a simulator.
///
/// An owner's paired phone may always look at the simulators in a chat it can see. Driving one
/// is a separate grant the Mac gives per device, and a device paired as view-only never gets it.
public enum RemoteSimulatorAccess: RemoteLosslessStringToken {
    /// Watch only. Touches stay on the phone.
    case view
    /// Watch, tap, swipe and type, one finger at a time.
    case control
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "view": self = .view
        case "control": self = .control
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .view: return "view"
        case .control: return "control"
        case let .unknown(value): return value
        }
    }

    /// Only an access this build knows to allow input does; a newer token is treated as view.
    public var allowsInput: Bool {
        if case .control = self { return true }
        return false
    }
}

/// A way of drawing the screen that a viewer can decode.
public enum RemoteSimulatorCodec: RemoteLosslessStringToken {
    /// Complete JPEG stills. Every viewer draws these.
    case jpeg
    /// H.264 video: `h264Key` and `h264Delta` frames.
    case h264
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "jpeg": self = .jpeg
        case "h264": self = .h264
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .jpeg: return "jpeg"
        case .h264: return "h264"
        case let .unknown(value): return value
        }
    }

    /// The codecs a `codecs` query value lists, at most `maximumListedCodecs` of them.
    public static func list(fromQuery value: String?) -> [RemoteSimulatorCodec] {
        guard let value else { return [] }
        return value.split(separator: ",")
            .prefix(RemoteSimulatorShare.maximumListedCodecs)
            .map { RemoteSimulatorCodec(rawValue: $0.trimmingCharacters(in: .whitespaces)) }
    }

    /// The `codecs` query value for a list.
    public static func query(_ codecs: [RemoteSimulatorCodec]) -> String {
        codecs.map(\.rawValue).joined(separator: ",")
    }
}

/// What kind of device a shared screen is. The socket, the frames and the rules are the same for
/// both; only what the phone calls the device differs.
public enum RemoteSimulatorDeviceKind: RemoteLosslessStringToken {
    /// An iOS Simulator on the Mac.
    case simulator
    /// A physical iPhone on the Mac's cable. A viewer only watches it.
    case iPhone
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "simulator": self = .simulator
        case "iPhone": self = .iPhone
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .simulator: return "simulator"
        case .iPhone: return "iPhone"
        case let .unknown(value): return value
        }
    }
}

/// One shared device a chat shows, as the phone's Workspace lists it.
public struct RemoteSimulatorDTO: Codable, Equatable, Identifiable, Sendable {
    /// The exact device, as the Mac names it. It addresses the socket.
    public let id: String
    public let name: String
    /// The runtime, such as "iOS 26.5", when the Mac knows it.
    public let runtime: String?
    /// What this viewer may do, decided for the authorization that asked.
    public let access: RemoteSimulatorAccess
    /// Absent from a Mac that shares only Simulators.
    public let kind: RemoteSimulatorDeviceKind?

    public init(
        id: String,
        name: String,
        runtime: String? = nil,
        access: RemoteSimulatorAccess,
        kind: RemoteSimulatorDeviceKind? = nil
    ) {
        self.id = id
        self.name = RemoteSimulatorShare.boundedName(name)
        self.runtime = runtime.map(RemoteSimulatorShare.boundedName)
        self.access = access
        self.kind = kind
    }

    /// A physical iPhone; anything else, including a kind this build does not know, is shown as
    /// a Simulator.
    public var isIPhone: Bool {
        if case .iPhone = kind { return true }
        return false
    }
}

/// Where a viewer stands.
public enum RemoteSimulatorStatus: RemoteLosslessStringToken {
    /// The Mac is adopting the device or opening its stream; no picture yet.
    case connecting
    /// Frames are flowing.
    case live
    /// The last picture stays while the Mac is busy with the device; `reason` says why. Frames
    /// resume by themselves.
    case paused
    /// The viewer is over; the Mac closes the socket after this. `reason` says why.
    case ended
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "connecting": self = .connecting
        case "live": self = .live
        case "paused": self = .paused
        case "ended": self = .ended
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .connecting: return "connecting"
        case .live: return "live"
        case .paused: return "paused"
        case .ended: return "ended"
        case let .unknown(value): return value
        }
    }
}

/// Why a viewer is paused or ended.
public enum RemoteSimulatorReason: RemoteLosslessStringToken {
    /// The Mac is installing or launching an app, or capturing the screen through `simctl`.
    case deviceBusy
    /// The stream dropped and the Mac is opening it again.
    case reconnecting
    /// The device could not be started or is no longer available on the Mac.
    case deviceUnavailable
    /// The simulator left the chat's workspace, or its tab closed.
    case removed
    /// The chat was archived or deleted, or this viewer can no longer see it.
    case sessionUnavailable
    /// Remote Access turned off, or this device's pairing was revoked.
    case revoked
    /// The Mac has as many viewers of this simulator as it serves.
    case tooManyViewers
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "deviceBusy": self = .deviceBusy
        case "reconnecting": self = .reconnecting
        case "deviceUnavailable": self = .deviceUnavailable
        case "removed": self = .removed
        case "sessionUnavailable": self = .sessionUnavailable
        case "revoked": self = .revoked
        case "tooManyViewers": self = .tooManyViewers
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .deviceBusy: return "deviceBusy"
        case .reconnecting: return "reconnecting"
        case .deviceUnavailable: return "deviceUnavailable"
        case .removed: return "removed"
        case .sessionUnavailable: return "sessionUnavailable"
        case .revoked: return "revoked"
        case .tooManyViewers: return "tooManyViewers"
        case let .unknown(value): return value
        }
    }
}

/// Who holds the simulator's one finger. A simulator takes a single contact, so a touch that
/// begins while someone else holds it is refused rather than allowed to lift their finger.
public enum RemoteSimulatorTouchHolder: RemoteLosslessStringToken {
    case nobody
    /// This viewer.
    case viewer
    /// Someone else: the person at the Mac, or another phone.
    case someoneElse
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "nobody": self = .nobody
        case "viewer": self = .viewer
        case "someoneElse": self = .someoneElse
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .nobody: return "nobody"
        case .viewer: return "viewer"
        case .someoneElse: return "someoneElse"
        case let .unknown(value): return value
        }
    }
}

/// The whole current state of one viewer: sent on attach and on every change.
///
/// Its keys avoid the session socket's envelope names (`session`, `revision`, `sequence`,
/// `streamID`, `terminal`), so a frame that ever strays onto another socket is ignored there
/// rather than dropping it.
public struct RemoteSimulatorStateDTO: Codable, Equatable, Sendable {
    public let type: String
    public let deviceID: String
    public let deviceName: String
    public let access: RemoteSimulatorAccess
    public let status: RemoteSimulatorStatus
    public let reason: RemoteSimulatorReason?
    public let touchHolder: RemoteSimulatorTouchHolder

    public init(
        deviceID: String,
        deviceName: String,
        access: RemoteSimulatorAccess,
        status: RemoteSimulatorStatus,
        reason: RemoteSimulatorReason? = nil,
        touchHolder: RemoteSimulatorTouchHolder = .nobody
    ) {
        type = RemoteSimulatorMessageType.state.rawValue
        self.deviceID = deviceID
        self.deviceName = RemoteSimulatorShare.boundedName(deviceName)
        self.access = access
        self.status = status
        self.reason = reason
        self.touchHolder = touchHolder
    }
}

/// Why the Mac did not act on a touch.
public enum RemoteSimulatorRefusal: RemoteLosslessStringToken {
    /// This viewer may only watch.
    case viewOnly
    /// Someone else holds the simulator's finger.
    case touchHeld
    /// The Mac has not allowed this simulator to be controlled, or the person there denied it.
    case controlNotAllowed
    /// The Mac could not deliver it to the device.
    case deliveryFailed
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "viewOnly": self = .viewOnly
        case "touchHeld": self = .touchHeld
        case "controlNotAllowed": self = .controlNotAllowed
        case "deliveryFailed": self = .deliveryFailed
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .viewOnly: return "viewOnly"
        case .touchHeld: return "touchHeld"
        case .controlNotAllowed: return "controlNotAllowed"
        case .deliveryFailed: return "deliveryFailed"
        case let .unknown(value): return value
        }
    }
}

/// The Mac's answer to a touch it did not act on. A touch that went through is answered by the
/// pictures that follow it.
public struct RemoteSimulatorRefusedDTO: Codable, Equatable, Sendable {
    public let type: String
    public let refusal: RemoteSimulatorRefusal

    public init(refusal: RemoteSimulatorRefusal) {
        type = RemoteSimulatorMessageType.refused.rawValue
        self.refusal = refusal
    }
}

/// Every text message type on a simulator socket, in both directions.
public enum RemoteSimulatorMessageType: String, CaseIterable, Sendable {
    // Mac → phone
    case state = "simulatorState"
    case refused = "simulatorRefused"
    // Phone → Mac
    case ack = "simulatorAck"
    case tap = "simulatorTap"
    case touch = "simulatorTouch"
    /// The phone cannot decode the video it has; the Mac's next frame is a keyframe.
    case keyframe = "simulatorKeyframe"
}

/// One phase of a continuous touch.
public enum RemoteSimulatorTouchPhase: RemoteLosslessStringToken {
    case began
    case moved
    case ended
    case cancelled
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "began": self = .began
        case "moved": self = .moved
        case "ended": self = .ended
        case "cancelled": self = .cancelled
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .began: return "began"
        case .moved: return "moved"
        case .ended: return "ended"
        case .cancelled: return "cancelled"
        case let .unknown(value): return value
        }
    }
}

/// What a phone sends on a simulator socket after it has authenticated.
///
/// Points are normalized to the picture the phone was sent: 0…1 on each axis, from the top-left
/// corner, in the axes of the upright frame — the same space the Mac's own pane sends the device.
public struct RemoteSimulatorClientMessage: Codable, Equatable, Sendable {
    public let type: String
    /// The frame an `ack` answers.
    public let frame: UInt32?
    public let phase: RemoteSimulatorTouchPhase?
    public let x: Double?
    public let y: Double?

    public init(type: RemoteSimulatorMessageType, frame: UInt32? = nil,
                phase: RemoteSimulatorTouchPhase? = nil, x: Double? = nil, y: Double? = nil) {
        self.type = type.rawValue
        self.frame = frame
        self.phase = phase
        self.x = x
        self.y = y
    }

    public static func ack(frame: UInt32) -> Self {
        Self(type: .ack, frame: frame)
    }

    public static func tap(x: Double, y: Double) -> Self {
        Self(type: .tap, x: x, y: y)
    }

    public static func touch(_ phase: RemoteSimulatorTouchPhase, x: Double, y: Double) -> Self {
        Self(type: .touch, phase: phase, x: x, y: y)
    }

    public static let keyframeRequest = Self(type: .keyframe)

    /// The point, when it is a real one inside the picture.
    public var point: (x: Double, y: Double)? {
        guard let x, let y, x.isFinite, y.isFinite, (0...1).contains(x), (0...1).contains(y) else {
            return nil
        }
        return (x, y)
    }
}

/// What a binary frame on a simulator socket carries.
///
/// A tag this build does not know is skipped by the phone. A Mac sends video tags only to a viewer
/// that listed `h264`, so a viewer that only draws stills never sees one.
public enum RemoteSimulatorFrameTag: UInt8, Sendable {
    /// One complete JPEG picture of the upright screen.
    case jpeg = 1
    /// An H.264 keyframe with the stream's parameter sets (`RemoteSimulatorVideoKeyframe`).
    case h264Key = 2
    /// An H.264 frame that depends on the frames before it, back to the last keyframe: its
    /// NAL units, each after a four-byte big-endian length.
    case h264Delta = 3
}

/// The payload of an `h264Key` frame: the stream's parameter sets, then the picture.
///
/// Every keyframe carries its parameter sets, so a viewer can start, or start again, from any
/// keyframe, and a new size is simply a keyframe with new ones. The layout is a count byte, then
/// each set after a two-byte big-endian length, then the picture's NAL units, each after a
/// four-byte big-endian length, as VideoToolbox writes them.
public struct RemoteSimulatorVideoKeyframe: Equatable, Sendable {
    /// H.264 needs a sequence and a picture parameter set; a stream may carry a few more.
    public static let maximumParameterSets = 8
    /// The bytes before each NAL unit in `sample`.
    public static let naluLengthBytes = 4

    public let parameterSets: [Data]
    public let sample: Data

    public init(parameterSets: [Data], sample: Data) {
        self.parameterSets = parameterSets
        self.sample = sample
    }

    /// Nil when the payload has no parameter set, too many, an empty or cut-off one, or no
    /// picture after them.
    public init?(payload: Data) {
        let bytes = [UInt8](payload)
        guard let count = bytes.first, (1...Self.maximumParameterSets).contains(Int(count)) else { return nil }
        var offset = 1
        var sets: [Data] = []
        for _ in 0..<count {
            guard offset + 2 <= bytes.count else { return nil }
            let length = Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
            offset += 2
            guard length > 0, offset + length <= bytes.count else { return nil }
            sets.append(Data(bytes[offset..<(offset + length)]))
            offset += length
        }
        guard offset < bytes.count else { return nil }
        parameterSets = sets
        sample = Data(bytes[offset...])
    }

    /// Nil when there are no parameter sets, too many, or one too long for its length field.
    public var payload: Data? {
        guard (1...Self.maximumParameterSets).contains(parameterSets.count),
              parameterSets.allSatisfy({ !$0.isEmpty && $0.count <= Int(UInt16.max) }),
              !sample.isEmpty else { return nil }
        var data = Data([UInt8(parameterSets.count)])
        for set in parameterSets {
            data.append(UInt8(set.count >> 8))
            data.append(UInt8(set.count & 0xFF))
            data.append(set)
        }
        data.append(sample)
        return data
    }
}

/// One binary frame: a tag byte, a big-endian sequence number and the payload.
public struct RemoteSimulatorFrame: Equatable, Sendable {
    public static let headerBytes = 5

    public let tag: RemoteSimulatorFrameTag
    public let sequence: UInt32
    public let payload: Data

    public init(tag: RemoteSimulatorFrameTag, sequence: UInt32, payload: Data) {
        self.tag = tag
        self.sequence = sequence
        self.payload = payload
    }

    /// Nil for a frame too short to carry a header, an unknown tag, an empty payload or one
    /// over `RemoteSimulatorShare.maximumFrameBytes`.
    public init?(data: Data) {
        guard data.count > Self.headerBytes,
              data.count - Self.headerBytes <= RemoteSimulatorShare.maximumFrameBytes else { return nil }
        let bytes = [UInt8](data.prefix(Self.headerBytes))
        guard let tag = RemoteSimulatorFrameTag(rawValue: bytes[0]) else { return nil }
        self.tag = tag
        sequence = bytes[1...4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        payload = Data(data.dropFirst(Self.headerBytes))
    }

    public var encoded: Data {
        var data = Data(capacity: Self.headerBytes + payload.count)
        data.append(tag.rawValue)
        data.append(UInt8(truncatingIfNeeded: sequence >> 24))
        data.append(UInt8(truncatingIfNeeded: sequence >> 16))
        data.append(UInt8(truncatingIfNeeded: sequence >> 8))
        data.append(UInt8(truncatingIfNeeded: sequence))
        data.append(payload)
        return data
    }
}
