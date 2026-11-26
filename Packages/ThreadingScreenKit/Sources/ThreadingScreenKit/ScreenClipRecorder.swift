import CoreGraphics
import Foundation

/// Keeps a screen's last moments while someone wants them: takes its pictures, encodes them in an
/// H.264 session of its own, and holds them in a ring until a clip is asked for.
///
/// A viewer's stream skips pictures by that viewer's credit, so it cannot also be the record. The
/// recorder keeps up to thirty pictures a second, and a picture that arrives sooner waits as the
/// newest one, so the last picture of a burst is never lost. It asks for a keyframe every two
/// seconds of the screen's own time, so a clip starts close to where it is cut, and a still screen
/// costs one small keyframe each time. Encoding happens on the recorder's own queue; `offer`,
/// `clip`, `reset` and `stop` may be called from anywhere.
public final class ScreenClipRecorder: @unchecked Sendable {
    public static let defaultDuration: Duration = .seconds(30)
    public static let defaultMaximumBytes = 16 * 1_024 * 1_024
    /// Long enough for a phone's text to stay readable, short enough that thirty seconds of a busy
    /// screen fit the byte bound.
    public static let defaultPixelLongSide = 1_280
    static let keyframeInterval: UInt64 = 2_000_000_000
    static let framesPerSecond = 30
    static let minimumFrameInterval = UInt64(1_000_000_000 / framesPerSecond)

    private let queue = DispatchQueue(label: "codes.threading.screen-share.clip", qos: .utility)
    private let pixelLongSide: Int
    private var encoder: ScreenShareVideoEncoder
    private var ring: ScreenClipRing
    private var pending: (image: CGImage, time: SharedScreenTime)?
    private var lastKeptAt: SharedScreenTime?
    private var lastKeyframeAt: SharedScreenTime?
    private var isWaitingForInterval = false
    private var isStopped = false

    public init(
        duration: Duration = defaultDuration,
        maximumBytes: Int = defaultMaximumBytes,
        pixelLongSide: Int = defaultPixelLongSide
    ) {
        self.pixelLongSide = pixelLongSide
        encoder = ScreenShareVideoEncoder(maximumLongSide: pixelLongSide, framesPerSecond: Self.framesPerSecond)
        ring = ScreenClipRing(duration: duration, maximumBytes: maximumBytes)
    }

    /// The newest picture of the screen, and when it showed it. It replaces any picture still
    /// waiting.
    public func offer(_ image: CGImage, at time: SharedScreenTime) {
        queue.async { [self] in
            guard !isStopped else { return }
            pending = (image, time)
            keep()
        }
    }

    /// The time before `end` that the ring covers, with any picture still waiting kept first; nil
    /// when nothing has been kept yet.
    public func clip(endingAt end: SharedScreenTime) async -> ScreenClip? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                if let pending {
                    self.pending = nil
                    encode(pending.image, at: pending.time)
                }
                continuation.resume(returning: ring.clip(endingAt: end))
            }
        }
    }

    /// Forgets everything kept: the screen became another one.
    public func reset() {
        queue.async { [self] in
            ring.removeAll()
            pending = nil
            lastKeptAt = nil
            lastKeyframeAt = nil
            encoder = ScreenShareVideoEncoder(maximumLongSide: pixelLongSide, framesPerSecond: Self.framesPerSecond)
        }
    }

    public func stop() {
        queue.async { [self] in
            isStopped = true
            ring.removeAll()
            pending = nil
        }
    }

    /// Bytes held now. Tests only.
    func byteCountForTesting() -> Int {
        queue.sync { ring.byteCount }
    }

    /// Waits until everything offered so far has been handled. Tests only.
    func drainForTesting() {
        queue.sync {}
    }

    private func keep() {
        guard !isStopped, let pending else { return }
        if let lastKeptAt, pending.time.uptimeNanoseconds < lastKeptAt.uptimeNanoseconds + Self.minimumFrameInterval {
            guard !isWaitingForInterval else { return }
            isWaitingForInterval = true
            let wait = lastKeptAt.uptimeNanoseconds + Self.minimumFrameInterval - pending.time.uptimeNanoseconds
            queue.asyncAfter(deadline: .now() + .nanoseconds(Int(wait))) { [weak self] in
                guard let self else { return }
                isWaitingForInterval = false
                guard !isStopped else { return }
                // The newest picture waited out the interval; it is kept now whatever its time.
                if let waiting = self.pending {
                    self.pending = nil
                    encode(waiting.image, at: waiting.time)
                }
            }
            return
        }
        self.pending = nil
        encode(pending.image, at: pending.time)
    }

    private func encode(_ image: CGImage, at time: SharedScreenTime) {
        lastKeptAt = time
        let wantsKeyframe = lastKeyframeAt.map {
            time.uptimeNanoseconds >= $0.uptimeNanoseconds + Self.keyframeInterval
        } ?? true
        switch encoder.encode(image, keyframe: wantsKeyframe) {
        case .keyframe(let payload):
            lastKeyframeAt = time
            ring.append(ScreenClipFrame(isKeyframe: true, payload: payload, time: time))
        case .delta(let payload):
            ring.append(ScreenClipFrame(isKeyframe: false, payload: payload, time: time))
        case .unchanged, .tooLarge:
            break
        case .failed:
            // A new session starts a new stream, with a keyframe of its own.
            encoder = ScreenShareVideoEncoder(maximumLongSide: pixelLongSide, framesPerSecond: Self.framesPerSecond)
            lastKeyframeAt = nil
        }
    }
}
