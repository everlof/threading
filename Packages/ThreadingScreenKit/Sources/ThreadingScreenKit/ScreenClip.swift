import Foundation
import ThreadingRemoteKit

/// One encoded picture of a screen, as the share wire carries it: an `h264Key` payload (the
/// stream's parameter sets, then the picture) or an `h264Delta` one, and when the screen showed it.
public struct ScreenClipFrame: Sendable {
    public let isKeyframe: Bool
    public let payload: Data
    public let time: SharedScreenTime

    public init(isKeyframe: Bool, payload: Data, time: SharedScreenTime) {
        self.isKeyframe = isKeyframe
        self.payload = payload
        self.time = time
    }
}

/// A screen's last moments, ready to write: whole groups of pictures from a keyframe, oldest first,
/// all of one stream, and the moment the clip was cut, which its last picture is shown until.
public struct ScreenClip: Sendable {
    public let frames: [ScreenClipFrame]
    public let end: SharedScreenTime

    public var start: SharedScreenTime? { frames.first?.time }
    public var byteCount: Int { frames.reduce(0) { $0 + $1.payload.count } }
}

/// The last moments of a screen as encoded H.264, in memory, as whole groups of pictures that each
/// start at a keyframe, so a clip can start at any group.
///
/// Bounded by time and by bytes. A group is dropped once the group after it still reaches back
/// far enough to cover the time, and the oldest group goes first when the bytes run over. A
/// keyframe that starts a new stream, which is what a new size is, drops everything before it,
/// since a clip is one stream. Nothing is written anywhere until a clip is taken. Not thread-safe:
/// a ring belongs to one recorder's queue.
struct ScreenClipRing {
    let duration: Duration
    let maximumBytes: Int
    private var groups: [[ScreenClipFrame]] = []
    private var parameterSets: [Data]?
    private(set) var byteCount = 0

    init(duration: Duration, maximumBytes: Int) {
        self.duration = duration
        self.maximumBytes = maximumBytes
    }

    var isEmpty: Bool { groups.isEmpty }

    mutating func append(_ frame: ScreenClipFrame) {
        if frame.isKeyframe {
            guard let keyframe = RemoteSimulatorVideoKeyframe(payload: frame.payload) else { return }
            if keyframe.parameterSets != parameterSets {
                removeAll()
                parameterSets = keyframe.parameterSets
            }
            groups.append([frame])
        } else {
            // A delta frame is only a picture together with the keyframe it builds on.
            guard !groups.isEmpty else { return }
            groups[groups.count - 1].append(frame)
        }
        byteCount += frame.payload.count
        trim(coveringUntil: frame.time)
    }

    mutating func removeAll() {
        groups.removeAll()
        parameterSets = nil
        byteCount = 0
    }

    /// The groups that cover the time before `end`, as one clip.
    func clip(endingAt end: SharedScreenTime) -> ScreenClip? {
        var first = 0
        while first + 1 < groups.count, covers(groups[first + 1], until: end) {
            first += 1
        }
        let frames = groups[first...].flatMap { $0 }
        guard let last = frames.last else { return nil }
        return ScreenClip(frames: frames, end: max(end, last.time))
    }

    private mutating func trim(coveringUntil newest: SharedScreenTime) {
        while groups.count > 1, covers(groups[1], until: newest) {
            dropOldestGroup()
        }
        while byteCount > maximumBytes, groups.count > 1 {
            dropOldestGroup()
        }
    }

    /// Whether a group starts early enough that nothing older is needed to cover the time before
    /// `end`.
    private func covers(_ group: [ScreenClipFrame], until end: SharedScreenTime) -> Bool {
        guard let start = group.first?.time.uptimeNanoseconds else { return false }
        let (seconds, attoseconds) = duration.components
        let span = UInt64(seconds) * 1_000_000_000 + UInt64(attoseconds / 1_000_000_000)
        return end.uptimeNanoseconds >= start && end.uptimeNanoseconds - start >= span
    }

    private mutating func dropOldestGroup() {
        let dropped = groups.removeFirst()
        byteCount -= dropped.reduce(0) { $0 + $1.payload.count }
    }
}
