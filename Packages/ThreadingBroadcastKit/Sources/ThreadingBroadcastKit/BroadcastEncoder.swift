import CoreMedia
import CoreVideo
import Foundation
import os
import ThreadingRemoteKit
import VideoToolbox

/// Turns the phone's screen into the H.264 a broadcast sends: keyframes that carry the stream's
/// parameter sets, then deltas.
///
/// VideoToolbox's hardware encoder in real-time, low-latency mode with no reordered frames, set up
/// as the Mac's own `ScreenShareVideoEncoder` sends video: its rate rule, its keyframe backstop,
/// and its packaging of the parameter sets in front of every keyframe, so the Mac can start, or
/// start again, at any keyframe. A new size is a new session, and its first frame a keyframe.
///
/// **No picture of its own.** The pictures are ReplayKit's buffers, encoded at the phone's full size
/// as they arrive. The session is made without buffer attributes, so VideoToolbox keeps no pool and
/// converts nothing, and nothing here scales or copies a picture: the hardware encoder works
/// outside the extension's memory limit of about 50 MB, and a scaling pool would put pictures
/// inside it. The buffers' own colour tags travel into the stream for the same reason; asking for
/// other ones would make VideoToolbox convert into a pool.
///
/// **One picture at a time.** `encode` starts a picture and returns; its frame comes to the
/// completion on VideoToolbox's thread. A picture offered while another is still encoding, or
/// while its frame is being handed to the completion, is refused, never queued, so nothing waits
/// in line holding one of ReplayKit's buffers.
///
/// **The frame ceiling.** A frame over `maximumBytes` is not sent, and the next frame is a keyframe.
/// The session's rate is halved each time, down to its floor, so a screen whose keyframes do not
/// fit still gets a picture through instead of losing every keyframe to the ceiling.
///
/// Frames are timed at `framesPerSecond` whatever their real spacing, as the Mac's encoder times its
/// own: the rate is spent per frame, so a picture after a long still pause is not given seconds of
/// bits and the ceiling with them.
///
/// Thread-safe: pictures come from ReplayKit's queue and frames finish on VideoToolbox's. The
/// lock is never held while VideoToolbox may call back.
public final class BroadcastEncoder: @unchecked Sendable {
    public enum Output: Equatable, Sendable {
        /// An `h264Key` payload: the parameter sets, then the picture.
        case keyframe(Data)
        /// An `h264Delta` payload.
        case delta(Data)
        /// The frame was over the ceiling and is not sent; the next frame is a keyframe.
        case tooLarge
        /// Nothing came of the picture; the next frame is a keyframe.
        case failed
    }

    enum Rate {
        /// The Mac's rule: bits a second per pixel of the encoded size, between a floor and a
        /// ceiling. A phone's whole screen comes to the ceiling.
        static let bitsPerPixel = 3
        static let minimumBitRate = 1_000_000
        static let maximumBitRate = 6_000_000
        /// Seconds between keyframes the encoder inserts by itself. The route is reliable and
        /// ordered, so they are only a backstop; the Mac asks for one when it loses its place.
        static let keyframeIntervalSeconds = 60
    }

    /// Pictures VideoToolbox may hold at once.
    static let maximumPicturesInFlight = 1

    private struct State {
        var session: VTCompressionSession?
        var width = 0
        var height = 0
        var bitRate = 0
        /// A lower rate to set before the next picture, after a frame came out over the ceiling.
        var pendingBitRate: Int?
        var needsKeyframe = true
        var picturesInFlight = 0
        var frameIndex: Int64 = 0
        var isInvalidated = false
        var maximumBytes: Int
    }

    private struct Start {
        let session: VTCompressionSession
        let time: CMTime
        let forceKeyframe: Bool
        let maximumBytes: Int
    }

    private let framesPerSecond: Int
    private let state: OSAllocatedUnfairLock<State>

    public init(
        maximumBytes: Int = RemoteBroadcast.maximumFrameBytes,
        framesPerSecond: Int = RemoteSimulatorShare.maximumVideoFramesPerSecond
    ) {
        self.framesPerSecond = max(1, framesPerSecond)
        state = OSAllocatedUnfairLock(uncheckedState: State(maximumBytes: maximumBytes))
    }

    deinit {
        invalidate()
    }

    /// The Mac's rate rule for a picture of this size.
    static func bitRate(width: Int, height: Int) -> Int {
        min(Rate.maximumBitRate, max(Rate.minimumBitRate, width * height * Rate.bitsPerPixel))
    }

    /// Starts encoding one picture; `keyframe` asks for a keyframe whatever came before.
    ///
    /// True when the picture went to the encoder, and `completion` will then be called exactly once
    /// with what came of it. False when nothing was encoded and `completion` is never called: the
    /// encoder is busy with another picture, it has been invalidated, or no session could be made
    /// for this size.
    @discardableResult
    public func encode(
        _ picture: CVPixelBuffer,
        keyframe: Bool,
        completion: @escaping @Sendable (Output) -> Void
    ) -> Bool {
        let width = CVPixelBufferGetWidth(picture)
        let height = CVPixelBufferGetHeight(picture)
        guard width >= 2, height >= 2 else { return false }
        let framesPerSecond = framesPerSecond
        var retired: VTCompressionSession?
        let start = state.withLockUnchecked { state -> Start? in
            guard !state.isInvalidated, state.picturesInFlight < Self.maximumPicturesInFlight else { return nil }
            if state.session == nil || state.width != width || state.height != height {
                // A new size is a new stream: new parameter sets, and a keyframe to carry them.
                retired = state.session
                state.session = nil
                state.needsKeyframe = true
                guard let made = Self.makeSession(width: width, height: height, framesPerSecond: framesPerSecond)
                else { return nil }
                state.session = made
                state.width = width
                state.height = height
                state.bitRate = Self.bitRate(width: width, height: height)
                state.pendingBitRate = nil
            }
            guard let session = state.session else { return nil }
            if let lowered = state.pendingBitRate {
                _ = VTSessionSetProperty(
                    session,
                    key: kVTCompressionPropertyKey_AverageBitRate,
                    value: lowered as CFNumber
                )
                state.bitRate = lowered
                state.pendingBitRate = nil
            }
            let time = CMTime(value: state.frameIndex, timescale: CMTimeScale(framesPerSecond))
            state.frameIndex += 1
            state.picturesInFlight += 1
            return Start(
                session: session,
                time: time,
                forceKeyframe: keyframe || state.needsKeyframe,
                maximumBytes: state.maximumBytes
            )
        }
        // Invalidated outside the lock: an invalidated session may call back for a frame it held.
        if let retired { VTCompressionSessionInvalidate(retired) }
        guard let start else { return false }

        let frame = PendingFrame(completion: completion)
        let maximumBytes = start.maximumBytes
        let properties = start.forceKeyframe
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary
            : nil
        let status = VTCompressionSessionEncodeFrame(
            start.session,
            imageBuffer: picture,
            presentationTimeStamp: start.time,
            duration: .invalid,
            frameProperties: properties,
            infoFlagsOut: nil
        ) { [weak self] status, flags, sample in
            let output: Output
            if status == noErr, !flags.contains(.frameDropped), let sample {
                output = Self.package(sample, maximumBytes: maximumBytes)
            } else {
                output = .failed
            }
            if let self {
                self.finish(frame, output)
            } else if frame.claim() {
                frame.completion(output)
            }
        }
        if status != noErr {
            finish(frame, .failed)
        }
        return true
    }

    /// Lets go of the session for good. A picture still encoding may finish as `failed`, and
    /// nothing more is encoded.
    public func invalidate() {
        let session = state.withLockUnchecked { state -> VTCompressionSession? in
            state.isInvalidated = true
            defer { state.session = nil }
            return state.session
        }
        if let session { VTCompressionSessionInvalidate(session) }
    }

    // MARK: Internal, for tests

    /// The frame ceiling. Tests lower it to make a frame too large.
    var maximumBytes: Int {
        get { state.withLockUnchecked { $0.maximumBytes } }
        set { state.withLockUnchecked { $0.maximumBytes = newValue } }
    }

    /// The rate the next picture is encoded at.
    var averageBitRate: Int {
        state.withLockUnchecked { $0.pendingBitRate ?? $0.bitRate }
    }

    // MARK: Private

    /// The picture's frame is handed over before the encoder takes another picture, so a frame and
    /// the next picture are never both held.
    private func finish(_ frame: PendingFrame, _ output: Output) {
        guard frame.claim() else { return }
        defer {
            state.withLockUnchecked { $0.picturesInFlight = max(0, $0.picturesInFlight - 1) }
        }
        state.withLockUnchecked { state in
            switch output {
            case .keyframe:
                state.needsKeyframe = false
            case .delta:
                break
            case .tooLarge:
                state.needsKeyframe = true
                let lowered = max(Rate.minimumBitRate, (state.pendingBitRate ?? state.bitRate) / 2)
                if lowered < state.bitRate { state.pendingBitRate = lowered }
            case .failed:
                state.needsKeyframe = true
            }
        }
        frame.completion(output)
    }

    private static func makeSession(width: Int, height: Int, framesPerSecond: Int) -> VTCompressionSession? {
        let specification = [
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl: kCFBooleanTrue,
        ] as CFDictionary
        var created: VTCompressionSession?
        guard VTCompressionSessionCreate(
            allocator: nil,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: specification,
            // ReplayKit's buffers go in as they are, so VideoToolbox makes no pool of its own.
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &created
        ) == noErr, let created else { return nil }

        // Best effort, as on the Mac: an encoder that ignores one of these still encodes, so only
        // making the session and preparing it decide.
        let properties: [(CFString, CFTypeRef)] = [
            (kVTCompressionPropertyKey_RealTime, kCFBooleanTrue),
            (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse),
            (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_ConstrainedHigh_AutoLevel),
            (kVTCompressionPropertyKey_AverageBitRate, bitRate(width: width, height: height) as CFNumber),
            (kVTCompressionPropertyKey_ExpectedFrameRate, framesPerSecond as CFNumber),
            (kVTCompressionPropertyKey_MaxKeyFrameInterval,
             (framesPerSecond * Rate.keyframeIntervalSeconds) as CFNumber),
        ]
        for (key, value) in properties {
            _ = VTSessionSetProperty(created, key: key, value: value)
        }
        guard VTCompressionSessionPrepareToEncodeFrames(created) == noErr else {
            VTCompressionSessionInvalidate(created)
            return nil
        }
        return created
    }

    /// The frame's payload, with the parameter sets in front when it is a keyframe. A frame over
    /// the ceiling is not copied out of VideoToolbox's buffer at all.
    private static func package(_ sample: CMSampleBuffer, maximumBytes: Int) -> Output {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return .failed }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0 else { return .failed }
        guard length <= maximumBytes else { return .tooLarge }
        var data = Data(count: length)
        let copied = data.withUnsafeMutableBytes { bytes -> OSStatus in
            guard let base = bytes.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base)
        }
        guard copied == kCMBlockBufferNoErr else { return .failed }
        guard isKeyframe(sample) else { return .delta(data) }

        guard let sets = parameterSets(of: sample),
              let payload = RemoteSimulatorVideoKeyframe(parameterSets: sets, sample: data).payload
        else { return .failed }
        return payload.count <= maximumBytes ? .keyframe(payload) : .tooLarge
    }

    private static func parameterSets(of sample: CMSampleBuffer) -> [Data]? {
        guard let description = CMSampleBufferGetFormatDescription(sample) else { return nil }
        var count = 0
        var headerLength: Int32 = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            description,
            parameterSetIndex: 0,
            parameterSetPointerOut: nil,
            parameterSetSizeOut: nil,
            parameterSetCountOut: &count,
            nalUnitHeaderLengthOut: &headerLength
        ) == noErr, Int(headerLength) == RemoteSimulatorVideoKeyframe.naluLengthBytes else { return nil }
        var sets: [Data] = []
        for index in 0..<count {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                description,
                parameterSetIndex: index,
                parameterSetPointerOut: &pointer,
                parameterSetSizeOut: &size,
                parameterSetCountOut: nil,
                nalUnitHeaderLengthOut: nil
            ) == noErr, let pointer else { return nil }
            sets.append(Data(bytes: pointer, count: size))
        }
        return sets
    }

    private static func isKeyframe(_ sample: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[CFString: Any]],
              let first = attachments.first else { return true }
        return (first[kCMSampleAttachmentKey_NotSync] as? Bool) != true
    }
}

/// One picture's completion, called once whichever way the picture ends: VideoToolbox's answer,
/// or a refusal to start it.
private final class PendingFrame: Sendable {
    let completion: @Sendable (BroadcastEncoder.Output) -> Void
    private let claimed = OSAllocatedUnfairLock(initialState: false)

    init(completion: @escaping @Sendable (BroadcastEncoder.Output) -> Void) {
        self.completion = completion
    }

    /// True for the first caller only.
    func claim() -> Bool {
        claimed.withLock { claimed in
            defer { claimed = true }
            return !claimed
        }
    }
}
