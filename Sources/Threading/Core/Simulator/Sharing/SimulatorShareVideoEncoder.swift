import Accelerate
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import os
import ThreadingRemoteKit
import VideoToolbox

/// Turns upright device pictures into an H.264 stream for one viewer.
///
/// A changed screen costs a few kilobytes as a delta frame, where a JPEG still of the same screen
/// costs a hundred or more, so the same route carries several times the frame rate. The encoder is
/// VideoToolbox's hardware H.264 in real-time, low-latency mode, with no reordered frames, so every
/// frame can be shown as soon as it is decoded.
///
/// Like the JPEG encoder it answers `.unchanged` for a picture identical to the last one it
/// encoded: the source keeps capturing a still screen, and even an empty delta frame would spend a
/// phone's route on nothing. The exception is the first few identical pictures after a change,
/// which are encoded anyway: a frame of a moving screen is encoded coarsely to stay inside the bit
/// rate, and these let the encoder spend bits sharpening the screen once it has stopped. The scaled
/// picture is written straight into a buffer from the session's own pool, so the hardware reads it
/// without another copy, and the previous buffer is kept only to compare with.
///
/// Each frame is encoded and completed before `encode` returns, so a caller decides about one frame
/// at a time. Not thread-safe: an encoder belongs to one viewer stream and is used only on its queue.
final class SimulatorShareVideoEncoder {
    enum Output: Equatable {
        /// An `h264Key` payload: the parameter sets, then the picture.
        case keyframe(Data)
        /// An `h264Delta` payload.
        case delta(Data)
        case unchanged
        /// The frame was over the frame ceiling and was not sent. The encoder has moved past it,
        /// so its next frame is a keyframe.
        case tooLarge
        case failed
    }

    private enum Rate {
        /// Bits a second per pixel of the encoded size. A 1280-pixel phone picture comes to about
        /// 2.3 Mbps, inside what Hosted Direct sustains beside API traffic.
        static let bitsPerPixel = 3
        static let minimumBitRate = 1_000_000
        static let maximumBitRate = 6_000_000
        /// Seconds between keyframes the encoder inserts by itself. The route is reliable and
        /// ordered, so they are only a backstop; a viewer that loses its place asks for one.
        static let keyframeIntervalSeconds = 60
        /// Identical pictures still encoded after a change, to sharpen the screen that stopped.
        static let settleFrames = 2
    }

    private let maximumLongSide: Int
    private let maximumBytes: Int
    private let framesPerSecond: Int
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    /// The picture at its own size, converted into the encoder's pixel format.
    private var source = vImage_Buffer()
    private var session: VTCompressionSession?
    private var sessionWidth = 0
    private var sessionHeight = 0
    /// The last picture encoded, kept to compare the next one with.
    private var previous: CVPixelBuffer?
    private var frameIndex: Int64 = 0
    private var needsKeyframe = true
    private var settleFramesLeft = 0

    init(
        maximumLongSide: Int,
        maximumBytes: Int = RemoteSimulatorShare.maximumFrameBytes,
        framesPerSecond: Int = RemoteSimulatorShare.maximumVideoFramesPerSecond
    ) {
        self.maximumLongSide = max(2, maximumLongSide)
        self.maximumBytes = maximumBytes
        self.framesPerSecond = max(1, framesPerSecond)
    }

    deinit {
        free(source.data)
        if let session {
            VTCompressionSessionInvalidate(session)
        }
    }

    /// The size a picture is encoded at: the JPEG encoder's, rounded down to even numbers, which
    /// every H.264 encoder accepts.
    static func encodedSize(width: Int, height: Int, maximumLongSide: Int) -> (width: Int, height: Int) {
        let size = SimulatorShareFrameEncoder.scaledSize(width: width, height: height, maximumLongSide: maximumLongSide)
        return (size.width & ~1, size.height & ~1)
    }

    static func bitRate(width: Int, height: Int) -> Int {
        min(Rate.maximumBitRate, max(Rate.minimumBitRate, width * height * Rate.bitsPerPixel))
    }

    /// Encodes one picture; `keyframe` asks for a keyframe whether or not the picture changed.
    func encode(_ image: CGImage, keyframe: Bool) -> Output {
        let size = Self.encodedSize(width: image.width, height: image.height, maximumLongSide: maximumLongSide)
        guard size.width >= 2, size.height >= 2 else { return .failed }
        if session == nil || sessionWidth != size.width || sessionHeight != size.height {
            // A new size is a new stream: new parameter sets, and a keyframe to carry them.
            guard makeSession(width: size.width, height: size.height) else { return .failed }
        }
        guard let session, let buffer = scaledPixelBuffer(image, width: size.width, height: size.height) else {
            return .failed
        }

        let forceKeyframe = keyframe || needsKeyframe
        if !forceKeyframe, let previous, Self.samePixels(previous, buffer) {
            guard settleFramesLeft > 0 else { return .unchanged }
            settleFramesLeft -= 1
        } else {
            settleFramesLeft = Rate.settleFrames
        }
        previous = buffer

        let presentation = CMTime(value: frameIndex, timescale: CMTimeScale(framesPerSecond))
        frameIndex += 1
        let result = OSAllocatedUnfairLock<CMSampleBuffer?>(uncheckedState: nil)
        let properties = forceKeyframe
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary
            : nil
        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: buffer,
            presentationTimeStamp: presentation,
            duration: .invalid,
            frameProperties: properties,
            infoFlagsOut: nil
        ) { status, _, sample in
            guard status == noErr, let sample else { return }
            result.withLockUnchecked { $0 = sample }
        }
        guard status == noErr,
              VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: presentation) == noErr,
              let sample = result.withLockUnchecked({ $0 }),
              let output = Self.package(sample)
        else {
            needsKeyframe = true
            return .failed
        }
        let bytes: Int
        switch output {
        case .keyframe(let payload), .delta(let payload): bytes = payload.count
        case .unchanged, .tooLarge, .failed: return output
        }
        guard bytes <= maximumBytes else {
            needsKeyframe = true
            return .tooLarge
        }
        needsKeyframe = false
        return output
    }

    // MARK: Private

    private func makeSession(width: Int, height: Int) -> Bool {
        if let session { VTCompressionSessionInvalidate(session) }
        session = nil
        previous = nil
        needsKeyframe = true
        let specification = [
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl: kCFBooleanTrue,
        ] as CFDictionary
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        var created: VTCompressionSession?
        guard VTCompressionSessionCreate(
            allocator: nil,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: specification,
            imageBufferAttributes: attributes as CFDictionary,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &created
        ) == noErr, let created else { return false }

        // Best effort: an encoder that ignores one of these still encodes, so only creating the
        // session and preparing it decide.
        let properties: [(CFString, CFTypeRef)] = [
            (kVTCompressionPropertyKey_RealTime, kCFBooleanTrue),
            (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse),
            (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_ConstrainedHigh_AutoLevel),
            (kVTCompressionPropertyKey_AverageBitRate, Self.bitRate(width: width, height: height) as CFNumber),
            (kVTCompressionPropertyKey_ExpectedFrameRate, framesPerSecond as CFNumber),
            (kVTCompressionPropertyKey_MaxKeyFrameInterval,
             (framesPerSecond * Rate.keyframeIntervalSeconds) as CFNumber),
            (kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2),
            (kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
        ]
        for (key, value) in properties {
            _ = VTSessionSetProperty(created, key: key, value: value)
        }
        guard VTCompressionSessionPrepareToEncodeFrames(created) == noErr else {
            VTCompressionSessionInvalidate(created)
            return false
        }
        session = created
        sessionWidth = width
        sessionHeight = height
        return true
    }

    /// The picture scaled into a fresh buffer from the session's pool.
    private func scaledPixelBuffer(_ image: CGImage, width: Int, height: Int) -> CVPixelBuffer? {
        guard let session, let pool = VTCompressionSessionGetPixelBufferPool(session) else { return nil }
        var format = vImage_CGImageFormat(
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            colorSpace: Unmanaged.passUnretained(colorSpace),
            bitmapInfo: CGBitmapInfo(
                rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ),
            version: 0,
            decode: nil,
            renderingIntent: .defaultIntent
        )
        guard SimulatorShareFrameEncoder.fit(&source, width: image.width, height: image.height) != .failed,
              vImageBuffer_InitWithCGImage(&source, &format, nil, image, vImage_Flags(kvImageNoAllocate))
                == kvImageNoError else { return nil }

        var created: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &created) == kCVReturnSuccess,
              let buffer = created,
              CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        var destination = vImage_Buffer(
            data: base,
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: CVPixelBufferGetBytesPerRow(buffer)
        )
        let status = width == image.width && height == image.height
            ? vImageCopyBuffer(&source, &destination, 4, vImage_Flags(kvImageNoFlags))
            : vImageScale_ARGB8888(&source, &destination, nil, vImage_Flags(kvImageNoFlags))
        return status == kvImageNoError ? buffer : nil
    }

    /// Whether two buffers of one size hold the same picture, row by row over their pixels only.
    private static func samePixels(_ lhs: CVPixelBuffer, _ rhs: CVPixelBuffer) -> Bool {
        let width = CVPixelBufferGetWidth(lhs)
        let height = CVPixelBufferGetHeight(lhs)
        guard width == CVPixelBufferGetWidth(rhs), height == CVPixelBufferGetHeight(rhs),
              CVPixelBufferLockBaseAddress(lhs, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(lhs, .readOnly) }
        guard CVPixelBufferLockBaseAddress(rhs, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(rhs, .readOnly) }
        guard let left = CVPixelBufferGetBaseAddress(lhs), let right = CVPixelBufferGetBaseAddress(rhs) else {
            return false
        }
        let leftRow = CVPixelBufferGetBytesPerRow(lhs)
        let rightRow = CVPixelBufferGetBytesPerRow(rhs)
        let pixelBytes = width * 4
        for row in 0..<height where memcmp(left + row * leftRow, right + row * rightRow, pixelBytes) != 0 {
            return false
        }
        return true
    }

    /// The frame's payload, with the parameter sets in front when it is a keyframe.
    private static func package(_ sample: CMSampleBuffer) -> Output? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0 else { return nil }
        var data = Data(count: length)
        let copied = data.withUnsafeMutableBytes { bytes in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: bytes.baseAddress!)
        }
        guard copied == kCMBlockBufferNoErr else { return nil }
        guard isKeyframe(sample) else { return .delta(data) }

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
        return RemoteSimulatorVideoKeyframe(parameterSets: sets, sample: data).payload.map(Output.keyframe)
    }

    private static func isKeyframe(_ sample: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[CFString: Any]],
              let first = attachments.first else { return true }
        return (first[kCMSampleAttachmentKey_NotSync] as? Bool) != true
    }
}
