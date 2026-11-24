import CoreGraphics
import Foundation
import ThreadingRemoteKit

/// One viewer's pictures: a bounded amount in flight, a bounded frame rate, and only the newest
/// picture waiting beyond that.
///
/// Every frame the device shows is offered; most are replaced before they are encoded. A picture
/// is encoded only when the viewer has acknowledged enough of the earlier ones and the frame
/// interval has passed, so a slow route lowers the frame rate instead of queueing pictures. The
/// remote server closes a socket whose send backlog passes 2 MiB, and a queue of stale pictures
/// would be worse for the person than one late fresh one.
///
/// A viewer that decodes H.264 gets video, paced by bytes rather than frames, since a delta frame
/// is a small fraction of a still. A picture is encoded only once it is certain to be sent, so no
/// encoded delta frame is ever dropped or replaced and the viewer's reference chain is exactly the
/// frames it receives. When the video encoder fails, this viewer falls back to JPEG stills for the
/// rest of its life, which every viewer draws.
///
/// All state belongs to `queue`; `offer`, `acknowledge`, `requestKeyframe` and `stop` may be called
/// from anywhere.
final class SimulatorShareViewerStream: @unchecked Sendable {
    typealias Send = @Sendable (RemoteSimulatorFrame) -> Void
    typealias Clock = @Sendable () -> TimeInterval

    /// How often a codec's frames may leave, and how much of them may be unacknowledged.
    struct Pace: Equatable {
        let minimumInterval: TimeInterval
        let maximumFrames: Int
        let maximumBytes: Int

        static let stills = Pace(
            minimumInterval: 1.0 / Double(RemoteSimulatorShare.maximumFramesPerSecond),
            maximumFrames: RemoteSimulatorShare.maximumUnacknowledgedFrames,
            maximumBytes: .max
        )
        static let video = Pace(
            minimumInterval: 1.0 / Double(RemoteSimulatorShare.maximumVideoFramesPerSecond),
            maximumFrames: RemoteSimulatorShare.maximumUnacknowledgedVideoFrames,
            maximumBytes: RemoteSimulatorShare.maximumUnacknowledgedVideoBytes
        )
    }

    private struct Sent {
        let sequence: UInt32
        let bytes: Int
    }

    private let queue: DispatchQueue
    private let stillEncoder: SimulatorShareFrameEncoder
    private var videoEncoder: SimulatorShareVideoEncoder?
    private let send: Send
    private let clock: Clock
    private var pace: Pace

    private var pending: CGImage?
    /// The last picture offered, kept while sending video so a keyframe can be made of a screen
    /// that has stopped changing.
    private var lastPicture: CGImage?
    private var wantsKeyframe = false
    /// Sent and not yet acknowledged, oldest first.
    private var inFlight: [Sent] = []
    private var inFlightBytes = 0
    private var nextSequence: UInt32 = 1
    private var lastSentAt: TimeInterval?
    private var isWaitingForInterval = false
    private var isStopped = false

    /// `minimumInterval` and `maximumInFlight` replace the codec's own pace; tests only.
    init(
        pixelLongSide: Int,
        codec: RemoteSimulatorCodec = .jpeg,
        send: @escaping Send,
        clock: @escaping Clock = { ProcessInfo.processInfo.systemUptime },
        minimumInterval: TimeInterval? = nil,
        maximumInFlight: Int? = nil
    ) {
        queue = DispatchQueue(label: "codes.threading.simulator-share.viewer", qos: .userInitiated)
        stillEncoder = SimulatorShareFrameEncoder(maximumLongSide: pixelLongSide)
        let base: Pace
        if codec == .h264 {
            videoEncoder = SimulatorShareVideoEncoder(maximumLongSide: pixelLongSide)
            base = .video
        } else {
            base = .stills
        }
        pace = Pace(
            minimumInterval: minimumInterval ?? base.minimumInterval,
            maximumFrames: max(1, maximumInFlight ?? base.maximumFrames),
            maximumBytes: base.maximumBytes
        )
        self.send = send
        self.clock = clock
    }

    /// The newest picture of the device. It replaces any picture still waiting.
    func offer(_ image: CGImage) {
        queue.async { [self] in
            guard !isStopped else { return }
            pending = image
            if videoEncoder != nil { lastPicture = image }
            pump()
        }
    }

    /// The viewer drew `sequence`; it and every frame sent before it are no longer in flight.
    func acknowledge(_ sequence: UInt32) {
        queue.async { [self] in
            guard let index = inFlight.firstIndex(where: { $0.sequence == sequence }) else { return }
            inFlightBytes -= inFlight[...index].reduce(0) { $0 + $1.bytes }
            inFlight.removeSubrange(...index)
            pump()
        }
    }

    /// The viewer lost its place in the video; the next frame is a keyframe, even of a screen that
    /// has not changed. Stills need nothing: each one stands alone.
    func requestKeyframe() {
        queue.async { [self] in
            guard !isStopped, videoEncoder != nil else { return }
            wantsKeyframe = true
            if pending == nil { pending = lastPicture }
            pump()
        }
    }

    func stop() {
        queue.async { [self] in
            isStopped = true
            pending = nil
            lastPicture = nil
            videoEncoder = nil
        }
    }

    /// Waits until everything offered so far has been handled. Tests only.
    func drainForTesting() {
        queue.sync {}
    }

    private func pump() {
        guard !isStopped, pending != nil,
              inFlight.count < pace.maximumFrames, inFlightBytes < pace.maximumBytes else { return }
        let now = clock()
        if let lastSentAt, now - lastSentAt < pace.minimumInterval {
            guard !isWaitingForInterval else { return }
            isWaitingForInterval = true
            queue.asyncAfter(deadline: .now() + (pace.minimumInterval - (now - lastSentAt))) { [weak self] in
                guard let self else { return }
                isWaitingForInterval = false
                pump()
            }
            return
        }
        guard let image = pending else { return }
        pending = nil
        guard let (tag, payload) = encode(image) else { return }
        let sequence = nextSequence
        nextSequence = nextSequence == .max ? 1 : nextSequence + 1
        inFlight.append(Sent(sequence: sequence, bytes: payload.count))
        inFlightBytes += payload.count
        lastSentAt = now
        send(RemoteSimulatorFrame(tag: tag, sequence: sequence, payload: payload))
    }

    private func encode(_ image: CGImage) -> (RemoteSimulatorFrameTag, Data)? {
        if let videoEncoder {
            let keyframe = wantsKeyframe
            wantsKeyframe = false
            switch videoEncoder.encode(image, keyframe: keyframe) {
            case .keyframe(let payload): return (.h264Key, payload)
            case .delta(let payload): return (.h264Delta, payload)
            case .unchanged, .tooLarge: return nil
            case .failed:
                // The stills below are this viewer's from now on.
                self.videoEncoder = nil
                lastPicture = nil
                pace = .stills
            }
        }
        guard case .encoded(let jpeg) = stillEncoder.encode(image) else { return nil }
        return (.jpeg, jpeg)
    }
}
