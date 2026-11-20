import CoreGraphics
import Foundation
import ThreadingRemoteKit

/// One viewer's pictures: at most `RemoteSimulatorShare.maximumUnacknowledgedFrames` in flight,
/// at most `maximumFramesPerSecond`, and only the newest picture waiting beyond that.
///
/// Every frame the device shows is offered; most are replaced before they are encoded. A picture
/// is encoded only when the viewer has acknowledged enough of the earlier ones and the frame
/// interval has passed, so a slow route lowers the frame rate instead of queueing pictures. The
/// remote server closes a socket whose send backlog passes 2 MiB, and a queue of stale pictures
/// would be worse for the person than one late fresh one.
///
/// All state belongs to `queue`; `offer`, `acknowledge` and `stop` may be called from anywhere.
final class SimulatorShareViewerStream: @unchecked Sendable {
    typealias Send = @Sendable (RemoteSimulatorFrame) -> Void
    typealias Clock = @Sendable () -> TimeInterval

    private let queue: DispatchQueue
    private let encoder: SimulatorShareFrameEncoder
    private let send: Send
    private let clock: Clock
    private let minimumInterval: TimeInterval
    private let maximumInFlight: Int

    private var pending: CGImage?
    /// Sent and not yet acknowledged, oldest first.
    private var inFlight: [UInt32] = []
    private var nextSequence: UInt32 = 1
    private var lastSentAt: TimeInterval?
    private var isWaitingForInterval = false
    private var isStopped = false

    init(
        pixelLongSide: Int,
        send: @escaping Send,
        clock: @escaping Clock = { ProcessInfo.processInfo.systemUptime },
        minimumInterval: TimeInterval = 1.0 / Double(RemoteSimulatorShare.maximumFramesPerSecond),
        maximumInFlight: Int = RemoteSimulatorShare.maximumUnacknowledgedFrames
    ) {
        queue = DispatchQueue(label: "codes.threading.simulator-share.viewer", qos: .userInitiated)
        encoder = SimulatorShareFrameEncoder(maximumLongSide: pixelLongSide)
        self.send = send
        self.clock = clock
        self.minimumInterval = minimumInterval
        self.maximumInFlight = max(1, maximumInFlight)
    }

    /// The newest picture of the device. It replaces any picture still waiting.
    func offer(_ image: CGImage) {
        queue.async { [self] in
            guard !isStopped else { return }
            pending = image
            pump()
        }
    }

    /// The viewer drew `sequence`; it and every frame sent before it are no longer in flight.
    func acknowledge(_ sequence: UInt32) {
        queue.async { [self] in
            guard let index = inFlight.firstIndex(of: sequence) else { return }
            inFlight.removeSubrange(...index)
            pump()
        }
    }

    func stop() {
        queue.async { [self] in
            isStopped = true
            pending = nil
        }
    }

    /// Waits until everything offered so far has been handled. Tests only.
    func drainForTesting() {
        queue.sync {}
    }

    private func pump() {
        guard !isStopped, pending != nil, inFlight.count < maximumInFlight else { return }
        let now = clock()
        if let lastSentAt, now - lastSentAt < minimumInterval {
            guard !isWaitingForInterval else { return }
            isWaitingForInterval = true
            queue.asyncAfter(deadline: .now() + (minimumInterval - (now - lastSentAt))) { [weak self] in
                guard let self else { return }
                isWaitingForInterval = false
                pump()
            }
            return
        }
        guard let image = pending else { return }
        pending = nil
        guard case .encoded(let jpeg) = encoder.encode(image) else { return }
        let sequence = nextSequence
        nextSequence = nextSequence == .max ? 1 : nextSequence + 1
        inFlight.append(sequence)
        lastSentAt = now
        send(RemoteSimulatorFrame(tag: .jpeg, sequence: sequence, payload: jpeg))
    }
}
