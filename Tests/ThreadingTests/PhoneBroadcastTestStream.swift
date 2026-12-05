import CoreMedia
import CoreVideo
import IOSurface
import os
@testable import Threading
import ThreadingRemoteKit
import VideoToolbox
import XCTest

/// A phone's broadcast made on the Mac: synthetic pictures, encoded by VideoToolbox and packaged as
/// the broadcast extension sends them, a keyframe with its parameter sets and deltas after it.
final class PhoneBroadcastTestEncoder {
    /// Where a picture's red marker is: the third of its width and height at one corner.
    enum Corner: CaseIterable, Equatable {
        case topLeft
        case topRight
        case bottomLeft
        case bottomRight
    }

    private enum Shade {
        static let background: (blue: UInt8, green: UInt8, red: UInt8) = (32, 32, 32)
        static let marker: (blue: UInt8, green: UInt8, red: UInt8) = (0, 0, 255)
        static let band: (blue: UInt8, green: UInt8, red: UInt8) = (160, 160, 160)
        /// Rows of the grey band that moves with each step, so every step is another picture.
        static let bandRows = 8
    }

    let width: Int
    let height: Int
    private let session: VTCompressionSession
    private var frameIndex: Int64 = 0
    private var sequence: UInt32 = 0

    init(width: Int, height: Int) throws {
        var created: VTCompressionSession?
        XCTAssertEqual(VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &created
        ), noErr)
        session = try XCTUnwrap(created, "VideoToolbox makes an H.264 encoder")
        let properties: [(CFString, CFTypeRef)] = [
            (kVTCompressionPropertyKey_RealTime, kCFBooleanTrue),
            (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse),
            // The tests choose every keyframe.
            (kVTCompressionPropertyKey_MaxKeyFrameInterval, 10_000 as CFNumber),
        ]
        for (key, value) in properties {
            _ = VTSessionSetProperty(session, key: key, value: value)
        }
        XCTAssertEqual(VTCompressionSessionPrepareToEncodeFrames(session), noErr)
        self.width = width
        self.height = height
    }

    deinit {
        VTCompressionSessionInvalidate(session)
    }

    /// A picture with its red marker at `corner`, encoded as the wire carries it.
    func frame(marker corner: Corner, step: Int = 0, keyframe: Bool) throws -> RemoteSimulatorFrame {
        try frame(picture(marker: corner, step: step), keyframe: keyframe)
    }

    /// A dark picture with a red marker at `corner` and a grey band whose place follows `step`.
    func picture(marker corner: Corner, step: Int = 0) throws -> CVPixelBuffer {
        var created: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any]()] as CFDictionary
        XCTAssertEqual(
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &created),
            kCVReturnSuccess
        )
        let buffer = try XCTUnwrap(created)
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let marker = Self.region(of: corner, width: width, height: height)
        // The band stays in the middle third, clear of every corner's marker.
        let bandTop = height / 3 + (step * Shade.bandRows) % max(1, height / 3 - Shade.bandRows)
        for y in 0..<height {
            for x in 0..<width {
                let shade: (blue: UInt8, green: UInt8, red: UInt8)
                if marker.columns.contains(x), marker.rows.contains(y) {
                    shade = Shade.marker
                } else if (bandTop..<(bandTop + Shade.bandRows)).contains(y) {
                    shade = Shade.band
                } else {
                    shade = Shade.background
                }
                let pixel = base + y * rowBytes + x * 4
                pixel[0] = shade.blue
                pixel[1] = shade.green
                pixel[2] = shade.red
                pixel[3] = 255
            }
        }
        return buffer
    }

    /// One picture as the wire carries it: a keyframe with its parameter sets, or a delta.
    func frame(_ picture: CVPixelBuffer, keyframe: Bool) throws -> RemoteSimulatorFrame {
        let time = CMTime(value: frameIndex, timescale: 30)
        frameIndex += 1
        let result = OSAllocatedUnfairLock<CMSampleBuffer?>(uncheckedState: nil)
        let options = keyframe ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary : nil
        XCTAssertEqual(VTCompressionSessionEncodeFrame(
            session, imageBuffer: picture, presentationTimeStamp: time, duration: .invalid,
            frameProperties: options, infoFlagsOut: nil
        ) { status, _, sample in
            if status == noErr, let sample { result.withLockUnchecked { $0 = sample } }
        }, noErr)
        XCTAssertEqual(VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: time), noErr)
        let sample = try XCTUnwrap(result.withLockUnchecked { $0 }, "the picture encodes")
        let block = try XCTUnwrap(CMSampleBufferGetDataBuffer(sample))
        let length = CMBlockBufferGetDataLength(block)
        var data = Data(count: length)
        let copied = data.withUnsafeMutableBytes { bytes in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: bytes.baseAddress!)
        }
        XCTAssertEqual(copied, kCMBlockBufferNoErr)
        sequence += 1

        guard Self.isKeyframe(sample) else {
            XCTAssertFalse(keyframe, "a keyframe was asked for")
            return RemoteSimulatorFrame(tag: .h264Delta, sequence: sequence, payload: data)
        }
        XCTAssertTrue(keyframe, "the encoder made a keyframe nobody asked for")
        let description = try XCTUnwrap(CMSampleBufferGetFormatDescription(sample))
        var count = 0
        XCTAssertEqual(CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            description, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
            parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil
        ), noErr)
        var sets: [Data] = []
        for index in 0..<count {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            XCTAssertEqual(CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                description, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
            ), noErr)
            sets.append(Data(bytes: try XCTUnwrap(pointer), count: size))
        }
        let payload = try XCTUnwrap(RemoteSimulatorVideoKeyframe(parameterSets: sets, sample: data).payload)
        return RemoteSimulatorFrame(tag: .h264Key, sequence: sequence, payload: payload)
    }

    /// The corners of a decoded picture whose marker reads red, read from the surface a screen
    /// view would show.
    static func redCorners(of frame: PhysicalDeviceLiveFrame) throws -> [Corner] {
        let surface = try XCTUnwrap(frame.surface, "a picture the screen view can show without a copy")
        XCTAssertEqual(surface.pixelFormat, kCVPixelFormatType_32BGRA)
        XCTAssertEqual(surface.width, frame.image.width)
        XCTAssertEqual(surface.height, frame.image.height)
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        let base = surface.baseAddress.assumingMemoryBound(to: UInt8.self)
        return Corner.allCases.filter { corner in
            let region = region(of: corner, width: surface.width, height: surface.height)
            let x = (region.columns.lowerBound + region.columns.upperBound) / 2
            let y = (region.rows.lowerBound + region.rows.upperBound) / 2
            let pixel = base + y * surface.bytesPerRow + x * 4
            return pixel[2] > 150 && pixel[1] < 90 && pixel[0] < 90
        }
    }

    private static func region(of corner: Corner, width: Int, height: Int) -> (columns: Range<Int>, rows: Range<Int>) {
        let left = 0..<(width / 3)
        let right = (width - width / 3)..<width
        let top = 0..<(height / 3)
        let bottom = (height - height / 3)..<height
        switch corner {
        case .topLeft: return (left, top)
        case .topRight: return (right, top)
        case .bottomLeft: return (left, bottom)
        case .bottomRight: return (right, bottom)
        }
    }

    private static func isKeyframe(_ sample: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[CFString: Any]],
              let first = attachments.first else { return true }
        return (first[kCMSampleAttachmentKey_NotSync] as? Bool) != true
    }
}

extension PhoneBroadcastDecoder.Outcome {
    var picture: PhysicalDeviceLiveFrame? {
        if case .decoded(let frame) = self { return frame }
        return nil
    }

    var needsKeyframe: Bool {
        if case .needsKeyframe = self { return true }
        return false
    }

    var isRefused: Bool {
        if case .refused = self { return true }
        return false
    }
}
