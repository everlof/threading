import CoreMedia
import CoreVideo
import Foundation
import IOSurface
import os
import ThreadingRemoteKit
import VideoToolbox

/// Turns the H.264 a broadcasting iPhone encoded back into upright pictures, one frame at a time.
///
/// The phone's frames are the share's own: every keyframe carries the stream's parameter sets, so
/// decoding starts, or starts again, at any keyframe, and new parameter sets (a new size) make a
/// new session. A delta with nothing to build on, or any frame that does not become a picture,
/// leaves the decoder waiting for the next keyframe, and the broadcast asks the phone for one.
///
/// ReplayKit hands the phone its screen as the sensor stores it, with an orientation tag, and the
/// phone sends the tag rather than spend a copy inside the extension's memory limit. Everything
/// that shows a picture on the Mac assumes it is upright, so a picture stored any other way is
/// turned here, by VideoToolbox, into a buffer from a pool kept for the purpose.
///
/// Pictures come out as `PhysicalDeviceLiveFrame`s, the cable's own: a `CGImage` view of an
/// IOSurface-backed buffer, and the surface, which the screen view shows without a copy. The
/// decoder keeps nothing of a picture once it has handed it out, so what is held is what the
/// consumers hold, each of them one picture. Making each `CGImage` through a `CIContext`, as
/// `SimulatorFrameDecoder` does, renders a new bitmap per frame; it cost the cable's first version
/// a third of a core, and nothing here does it.
///
/// Not thread-safe: a broadcast decodes on its own serial queue, never on the main actor and never
/// on the remote server's queue.
final class PhoneBroadcastDecoder {
    enum Outcome {
        case decoded(PhysicalDeviceLiveFrame)
        /// Nothing to show until the next keyframe decodes: a delta with nothing to build on, or a
        /// frame that did not decode.
        case needsKeyframe
        /// Not a frame a broadcast may send: a JPEG still, or a picture over the size ceiling.
        case refused
    }

    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var parameterSets: [Data] = []
    private var isWaitingForKeyframe = true
    private var rotation: VTPixelRotationSession?
    private var rotationAngle: CFString?
    private var pool: CVPixelBufferPool?
    private var poolWidth = 0
    private var poolHeight = 0

    deinit {
        reset()
    }

    /// The upright picture in one frame.
    func decode(
        _ frame: RemoteSimulatorFrame,
        orientation: RemoteBroadcastOrientation,
        arrivedUptimeNanoseconds: UInt64
    ) -> Outcome {
        let sample: Data
        switch frame.tag {
        case .h264Key:
            guard let keyframe = RemoteSimulatorVideoKeyframe(payload: frame.payload) else { return lost() }
            switch prepare(parameterSets: keyframe.parameterSets) {
            case .ready: break
            case .tooLarge: return refused()
            case .failed: return lost()
            }
            isWaitingForKeyframe = false
            sample = keyframe.sample
        case .h264Delta:
            guard !isWaitingForKeyframe else { return .needsKeyframe }
            sample = frame.payload
        case .jpeg:
            return refused()
        }
        guard let picture = decodeSample(sample) else {
            // A session that failed may stay broken (the media server restarted, say), so the next
            // keyframe makes a new one.
            invalidateSession()
            return lost()
        }
        guard let upright = turnedUpright(picture, orientation),
              let frame = Self.liveFrame(upright, arrivedUptimeNanoseconds: arrivedUptimeNanoseconds) else {
            return lost()
        }
        return .decoded(frame)
    }

    /// A frame went past without being decoded, so the deltas after it have nothing to build on.
    func skip() {
        isWaitingForKeyframe = true
    }

    /// Lets go of the sessions and the pool. The next frame that decodes is a keyframe.
    func reset() {
        invalidateSession()
        if let rotation { VTPixelRotationSessionInvalidate(rotation) }
        rotation = nil
        rotationAngle = nil
        pool = nil
        poolWidth = 0
        poolHeight = 0
        isWaitingForKeyframe = true
    }

    // MARK: Private

    private enum Preparation {
        case ready
        case tooLarge
        case failed
    }

    private func lost() -> Outcome {
        isWaitingForKeyframe = true
        return .needsKeyframe
    }

    private func refused() -> Outcome {
        isWaitingForKeyframe = true
        return .refused
    }

    /// A session for these parameter sets, kept while they stay the same. A stream larger than a
    /// phone's screen can be is refused before anything is allocated for it.
    private func prepare(parameterSets sets: [Data]) -> Preparation {
        if session != nil, sets == parameterSets { return .ready }
        invalidateSession()

        var created: CMFormatDescription?
        let status = Self.withPointers(to: sets) { pointers, sizes in
            CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: kCFAllocatorDefault,
                parameterSetCount: sets.count,
                parameterSetPointers: pointers,
                parameterSetSizes: sizes,
                nalUnitHeaderLength: Int32(RemoteSimulatorVideoKeyframe.naluLengthBytes),
                formatDescriptionOut: &created
            )
        }
        guard status == noErr, let created else { return .failed }
        let dimensions = CMVideoFormatDescriptionGetDimensions(created)
        let width = Int(dimensions.width)
        let height = Int(dimensions.height)
        guard width > 0, height > 0 else { return .failed }
        guard width <= PhysicalDeviceDefaults.maximumScreenshotPixels / height else { return .tooLarge }

        var decompression: VTDecompressionSession?
        guard VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: created,
            decoderSpecification: nil,
            imageBufferAttributes: Self.pictureAttributes(width: nil, height: nil),
            outputCallback: nil,
            decompressionSessionOut: &decompression
        ) == noErr, let decompression else { return .failed }
        session = decompression
        format = created
        parameterSets = sets
        return .ready
    }

    private func invalidateSession() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        format = nil
        parameterSets = []
    }

    /// The picture in one sample, decoded before this returns.
    private func decodeSample(_ data: Data) -> CVPixelBuffer? {
        guard let session, let format, !data.isEmpty else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: data.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: data.count,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block
        ) == kCMBlockBufferNoErr, let block else { return nil }
        let copied = data.withUnsafeBytes { bytes in
            CMBlockBufferReplaceDataBytes(
                with: bytes.baseAddress!,
                blockBuffer: block,
                offsetIntoDestination: 0,
                dataLength: data.count
            )
        }
        guard copied == kCMBlockBufferNoErr else { return nil }

        var sample: CMSampleBuffer?
        var sampleSize = data.count
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: format,
            sampleCount: 1,
            sampleTimingEntryCount: 0,
            sampleTimingArray: nil,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sample
        ) == noErr, let sample else { return nil }

        let picture = OSAllocatedUnfairLock<CVImageBuffer?>(uncheckedState: nil)
        // Without the asynchronous flag the frame is decoded before this returns; the wait makes
        // sure of it.
        let status = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sample,
            flags: [],
            infoFlagsOut: nil
        ) { status, _, imageBuffer, _, _ in
            guard status == noErr, let imageBuffer else { return }
            picture.withLockUnchecked { $0 = imageBuffer }
        }
        _ = VTDecompressionSessionWaitForAsynchronousFrames(session)
        guard status == noErr else { return nil }
        return picture.withLockUnchecked { $0 }
    }

    /// The picture as everything on the Mac expects to see it.
    private func turnedUpright(_ picture: CVPixelBuffer, _ orientation: RemoteBroadcastOrientation) -> CVPixelBuffer? {
        let angle: CFString
        let swapsSides: Bool
        switch orientation {
        case .up, .unknown: return picture
        case .down: (angle, swapsSides) = (kVTRotation_180, false)
        case .right: (angle, swapsSides) = (kVTRotation_CW90, true)
        case .left: (angle, swapsSides) = (kVTRotation_CCW90, true)
        }
        let width = CVPixelBufferGetWidth(picture)
        let height = CVPixelBufferGetHeight(picture)
        guard let rotation = rotationSession(angle),
              let turned = makeBuffer(width: swapsSides ? height : width, height: swapsSides ? width : height),
              VTPixelRotationSessionRotateImage(rotation, picture, turned) == noErr
        else { return nil }
        return turned
    }

    private func rotationSession(_ angle: CFString) -> VTPixelRotationSession? {
        if rotation == nil {
            var created: VTPixelRotationSession?
            guard VTPixelRotationSessionCreate(kCFAllocatorDefault, &created) == noErr,
                  let created else { return nil }
            rotation = created
            rotationAngle = nil
        }
        guard let rotation else { return nil }
        if rotationAngle != angle {
            let status = VTSessionSetProperty(rotation, key: kVTPixelRotationPropertyKey_Rotation, value: angle)
            guard status == noErr else { return nil }
            rotationAngle = angle
        }
        return rotation
    }

    /// A buffer for a turned picture. A new size, which a rotation of the phone is, makes a new
    /// pool; buffers of the old one drain as their pictures are let go.
    private func makeBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        if pool == nil || poolWidth != width || poolHeight != height {
            pool = nil
            var made: CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(
                nil, nil, Self.pictureAttributes(width: width, height: height), &made
            ) == kCVReturnSuccess, let made else { return nil }
            pool = made
            poolWidth = width
            poolHeight = height
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess else { return nil }
        return buffer
    }

    /// The buffers every picture is in: BGRA on an IOSurface, which a screen view shows as it is.
    private static func pictureAttributes(width: Int?, height: Int?) -> CFDictionary {
        var attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
            kCVPixelBufferCGImageCompatibilityKey: true,
        ]
        if let width, let height {
            attributes[kCVPixelBufferWidthKey] = width
            attributes[kCVPixelBufferHeightKey] = height
        }
        return attributes as CFDictionary
    }

    /// The cable's frame: a `CGImage` view of the buffer, and its surface. Neither is a copy.
    private static func liveFrame(
        _ buffer: CVPixelBuffer,
        arrivedUptimeNanoseconds: UInt64
    ) -> PhysicalDeviceLiveFrame? {
        var image: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr,
              let image else { return nil }
        return PhysicalDeviceLiveFrame(
            image: image,
            surface: CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue(),
            arrivedUptimeNanoseconds: arrivedUptimeNanoseconds
        )
    }

    private static func withPointers<Result>(
        to sets: [Data],
        _ body: (UnsafePointer<UnsafePointer<UInt8>>, UnsafePointer<Int>) -> Result
    ) -> Result {
        let copies = sets.map { set -> UnsafeMutablePointer<UInt8> in
            let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: max(1, set.count))
            set.copyBytes(to: pointer, count: set.count)
            return pointer
        }
        defer { copies.forEach { $0.deallocate() } }
        let pointers = copies.map { UnsafePointer($0) }
        let sizes = sets.map(\.count)
        return pointers.withUnsafeBufferPointer { pointerBuffer in
            sizes.withUnsafeBufferPointer { sizeBuffer in
                body(pointerBuffer.baseAddress!, sizeBuffer.baseAddress!)
            }
        }
    }
}
