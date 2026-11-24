import CoreMedia
import CoreVideo
import os
import ThreadingRemoteKit
import UIKit
import VideoToolbox

/// Turns a Mac's H.264 share stream back into pictures, one frame at a time.
///
/// Every keyframe carries the stream's parameter sets, so the decoder starts, or starts again,
/// from any keyframe; new parameter sets (the Mac's screen changed size) make a new session. A
/// frame that will not decode leaves the decoder waiting for a keyframe: the deltas after it are
/// skipped rather than drawn wrong, and the connection asks the Mac for a keyframe once, then
/// again only if one is slow to come.
///
/// Pictures come out as `UIImage`s for the stage's image view, so a JPEG still and a video frame
/// are drawn by the same view.
///
/// Not thread-safe: one connection's receive loop decodes one frame at a time, off the main actor,
/// and a reconnection starts with a new decoder.
final class MobileSimulatorVideoDecoder: @unchecked Sendable {
    struct Output: Equatable {
        let image: UIImage?
        /// Ask the Mac for a keyframe now.
        let asksForKeyframe: Bool
    }

    /// Deltas skipped while waiting, after which the keyframe is asked for again.
    static let reaskAfterSkippedFrames = 30

    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var parameterSets: [Data] = []
    /// A frame would not decode and a keyframe has been asked for.
    private var isWaitingForKeyframe = false
    private var skippedFrames = 0

    deinit {
        if let session { VTDecompressionSessionInvalidate(session) }
    }

    /// The picture in a video frame. A frame that is not video gives nothing.
    func decode(_ frame: RemoteSimulatorFrame) -> Output {
        switch frame.tag {
        case .h264Key:
            guard let keyframe = RemoteSimulatorVideoKeyframe(payload: frame.payload),
                  prepare(parameterSets: keyframe.parameterSets),
                  let image = decodeSample(keyframe.sample) else { return lost() }
            isWaitingForKeyframe = false
            skippedFrames = 0
            return Output(image: image, asksForKeyframe: false)
        case .h264Delta:
            guard !isWaitingForKeyframe else { return skipped() }
            guard let image = decodeSample(frame.payload) else { return lost() }
            return Output(image: image, asksForKeyframe: false)
        case .jpeg:
            return Output(image: nil, asksForKeyframe: false)
        }
    }

    // MARK: Private

    /// The decoder lost its place: it asks for a keyframe once and waits for it.
    private func lost() -> Output {
        guard !isWaitingForKeyframe else { return skipped() }
        isWaitingForKeyframe = true
        skippedFrames = 0
        return Output(image: nil, asksForKeyframe: true)
    }

    /// A frame passed over while waiting. A keyframe that is slow to come is asked for again, so
    /// a request is bounded by the frames that arrive, never sent once per frame.
    private func skipped() -> Output {
        skippedFrames += 1
        guard skippedFrames >= Self.reaskAfterSkippedFrames else {
            return Output(image: nil, asksForKeyframe: false)
        }
        skippedFrames = 0
        return Output(image: nil, asksForKeyframe: true)
    }

    /// A session for these parameter sets, kept when they have not changed.
    private func prepare(parameterSets sets: [Data]) -> Bool {
        if session != nil, sets == parameterSets { return true }
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        format = nil
        parameterSets = []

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
        guard status == noErr, let created else { return false }
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        var decompression: VTDecompressionSession?
        guard VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: created,
            decoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &decompression
        ) == noErr, let decompression else { return false }
        session = decompression
        format = created
        parameterSets = sets
        return true
    }

    private func decodeSample(_ data: Data) -> UIImage? {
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
        // Without the asynchronous flag the frame is decoded before this returns.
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
        guard status == noErr, let buffer = picture.withLockUnchecked({ $0 }) else { return nil }
        var image: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr,
              let image else { return nil }
        return UIImage(cgImage: image)
    }

    private static func withPointers<Result>(
        to sets: [Data],
        _ body: (UnsafePointer<UnsafePointer<UInt8>>, UnsafePointer<Int>) -> Result
    ) -> Result {
        let copies = sets.map { set -> UnsafeMutablePointer<UInt8> in
            let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: set.count)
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
