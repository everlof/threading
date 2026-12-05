import Foundation
import ThreadingRemoteKit

/// The phone's side of a broadcast socket, as rules and nothing else: whether a picture is encoded
/// at all, whether it must be a keyframe, which frames the Mac has not acknowledged, and what each
/// of the Mac's messages changes. `BroadcastStream` keeps one under its lock; the rules are the
/// Mac's `PhoneBroadcastSession` seen from the other end.
///
/// - **Demand first.** A broadcast starts without demand and encodes nothing until the Mac says
///   something takes pictures (`broadcastDemand`), so a broadcast nobody watches costs the phone
///   no battery. When demand ends, encoding stops.
/// - **Credit.** A picture is encoded only while `RemoteBroadcast.hasCredit` allows another frame,
///   which is checked before every frame, as the Mac counts it. Every sent frame is remembered
///   with its payload's bytes until a cumulative `broadcastAck` covers it.
/// - **One at a time.** A picture is encoded only when nothing is being encoded or sent. A picture
///   that could not be sent is skipped before it is encoded, which never breaks the H.264 chain: a
///   skipped picture was never part of it.
/// - **Keyframes.** The next frame is a keyframe after demand turns on, after the Mac asks for one,
///   after the screen turns, after a resume, and after any frame that was encoded but not sent,
///   whether it was over the ceiling, failed, or outlived the demand it was made for.
/// - **The screen's orientation.** The hello says how pictures are stored. A picture stored another
///   way is a keyframe, and the socket says the new orientation just before that frame, so the
///   Mac turns exactly the frames that need it.
/// - **At most `maximumFramesPerSecond`.** A picture that comes sooner than that after the last one
///   encoded is skipped. A quarter of a frame's interval is forgiven, so a 60 Hz screen settles on
///   every other picture instead of losing a third of them to jitter, while over any stretch the
///   rate stays at the cap.
public struct BroadcastSender: Sendable {
    public enum Decision: Equatable, Sendable {
        case skip(Skip)
        /// Encode the picture; `keyframe` when it must be a keyframe.
        case encode(keyframe: Bool)
    }

    /// Why a picture was not encoded.
    public enum Skip: Equatable, Sendable {
        /// The Mac refused or ended the broadcast, or it was ended on the phone.
        case ended
        /// ReplayKit paused the broadcast.
        case paused
        /// Nothing on the Mac takes pictures.
        case noDemand
        /// A frame is still being encoded or sent.
        case busy
        /// Too much is unacknowledged.
        case noCredit
        /// Sooner than the frame-rate cap allows.
        case tooSoon
    }

    /// What the socket sends for one encoded picture, in this order.
    public struct Transmission: Equatable, Sendable {
        /// The new orientation, when the frame is stored differently from the one before it.
        public let orientation: RemoteBroadcastOrientationChange?
        public let frame: RemoteSimulatorFrame
    }

    /// What a message from the Mac means for the broadcast.
    public enum Reaction: Equatable, Sendable {
        case none
        /// The Mac refused or ended the broadcast; the phone does not come back.
        case ended(RemoteBroadcastRefusal)
    }

    /// The share of a frame's interval a picture may come early by and still be encoded.
    static let forgivenShareOfInterval = 0.25

    private struct Unacknowledged: Sendable {
        let sequence: UInt32
        let bytes: Int
    }

    /// The picture being encoded or sent.
    private struct Pending: Sendable {
        let orientation: RemoteBroadcastOrientation
        var isSending = false
    }

    public private(set) var wantsPictures = false
    public private(set) var needsKeyframe = true
    public private(set) var isPaused = false
    public private(set) var isEnded = false
    /// Why the Mac ended the broadcast, once it has.
    public private(set) var refusal: RemoteBroadcastRefusal?
    public private(set) var unacknowledgedBytes = 0
    public var unacknowledgedFrames: Int { unacknowledged.count }
    /// Whether a picture is being encoded or sent.
    public var isBusy: Bool { pending != nil }

    private var unacknowledged: [Unacknowledged] = []
    private var lastSequence: UInt32 = 0
    /// How the Mac believes the pictures are stored: what the hello or the last change said.
    private var toldOrientation: RemoteBroadcastOrientation
    private var pending: Pending?
    /// When the next picture may be encoded, by the pictures' own clock.
    private var nextDue: TimeInterval?
    private let minimumInterval: TimeInterval
    private let forgiveness: TimeInterval

    public init(
        orientation: RemoteBroadcastOrientation = .up,
        maximumFramesPerSecond: Int = RemoteSimulatorShare.maximumVideoFramesPerSecond
    ) {
        toldOrientation = orientation
        minimumInterval = 1 / Double(max(1, maximumFramesPerSecond))
        forgiveness = minimumInterval * Self.forgivenShareOfInterval
    }

    // MARK: - The phone's messages

    /// The hello the socket sends right after `auth`, saying how pictures are stored now.
    public mutating func hello(
        machine: String,
        osVersion: String,
        orientation: RemoteBroadcastOrientation
    ) -> RemoteBroadcastHello {
        toldOrientation = orientation
        return RemoteBroadcastHello(machine: machine, osVersion: osVersion, orientation: orientation)
    }

    // MARK: - Pictures

    /// What to do with a picture that arrived at `time`, by the pictures' own clock, stored as
    /// `orientation`. An `encode` holds the sender busy until `encoded`, `notEncoded` or `sent`.
    public mutating func decide(at time: TimeInterval, orientation: RemoteBroadcastOrientation) -> Decision {
        guard !isEnded, refusal == nil else { return .skip(.ended) }
        guard !isPaused else { return .skip(.paused) }
        guard wantsPictures else { return .skip(.noDemand) }
        guard pending == nil else { return .skip(.busy) }
        guard RemoteBroadcast.hasCredit(
            unacknowledgedFrames: unacknowledged.count,
            unacknowledgedBytes: unacknowledgedBytes
        ) else { return .skip(.noCredit) }
        if let due = nextDue {
            if time < due - minimumInterval - forgiveness {
                // The clock went back past the last picture encoded: start counting again.
                nextDue = nil
            } else if time < due - forgiveness {
                return .skip(.tooSoon)
            }
        }
        nextDue = (nextDue.map { max($0, time - forgiveness) } ?? time) + minimumInterval
        pending = Pending(orientation: orientation)
        return .encode(keyframe: needsKeyframe || orientation != toldOrientation)
    }

    /// The encoder's answer for the picture `decide` chose: what to send, in order, or nil when
    /// nothing is sent. A frame that is sent keeps the sender busy until `sent`.
    public mutating func encoded(_ output: BroadcastEncoder.Output) -> Transmission? {
        guard var pending, !pending.isSending else { return nil }
        let tag: RemoteSimulatorFrameTag
        let payload: Data
        switch output {
        case .keyframe(let data): (tag, payload) = (.h264Key, data)
        case .delta(let data): (tag, payload) = (.h264Delta, data)
        case .tooLarge, .failed: return drop()
        }
        guard !isEnded, refusal == nil, !isPaused, wantsPictures,
              !payload.isEmpty, payload.count <= RemoteBroadcast.maximumFrameBytes
        else { return drop() }

        let change = pending.orientation == toldOrientation
            ? nil
            : RemoteBroadcastOrientationChange(orientation: pending.orientation)
        toldOrientation = pending.orientation
        lastSequence &+= 1
        unacknowledged.append(Unacknowledged(sequence: lastSequence, bytes: payload.count))
        unacknowledgedBytes += payload.count
        if tag == .h264Key { needsKeyframe = false }
        pending.isSending = true
        self.pending = pending
        return Transmission(
            orientation: change,
            frame: RemoteSimulatorFrame(tag: tag, sequence: lastSequence, payload: payload)
        )
    }

    /// The encoder did not take the picture `decide` chose. Nothing went into the stream, so the
    /// chain is whole; an encoder that could not make a session starts its next one with a
    /// keyframe by itself.
    public mutating func notEncoded() {
        guard let pending, !pending.isSending else { return }
        self.pending = nil
    }

    /// The socket has written the frame `encoded` gave it; another picture may follow.
    public mutating func sent() {
        guard pending?.isSending == true else { return }
        pending = nil
    }

    // MARK: - The Mac's messages

    public mutating func receive(_ message: RemoteBroadcastMessage) -> Reaction {
        switch message {
        case .ack(let ack):
            // Cumulative: every frame up to and including this one has been consumed.
            while let first = unacknowledged.first, first.sequence <= ack.frame {
                unacknowledged.removeFirst()
                unacknowledgedBytes -= first.bytes
            }
            return .none
        case .demand(let demand):
            if demand.wanted, !wantsPictures { needsKeyframe = true }
            wantsPictures = demand.wanted
            return .none
        case .keyframe:
            needsKeyframe = true
            return .none
        case .refused(let refused):
            guard refusal == nil else { return .none }
            refusal = refused.refusal
            return .ended(refused.refusal)
        case .hello, .orientation:
            // The phone's own messages; the Mac has nothing to say with them.
            return .none
        }
    }

    // MARK: - ReplayKit's state

    public mutating func pause() {
        isPaused = true
    }

    public mutating func resume() {
        guard isPaused else { return }
        isPaused = false
        needsKeyframe = true
    }

    /// The broadcast ended on the phone: nothing more is encoded or sent.
    public mutating func end() {
        isEnded = true
    }

    // MARK: - Private

    /// A frame that was encoded but is not sent. The encoder's chain moved past it, so the next
    /// frame must be a keyframe for the Mac to follow.
    private mutating func drop() -> Transmission? {
        pending = nil
        needsKeyframe = true
        return nil
    }
}
