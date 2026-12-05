import CoreMedia
import CoreVideo
import Foundation
import os
import ThreadingRemoteKit
import VideoToolbox
import XCTest

/// Pictures as ReplayKit hands them to a broadcast: bi-planar 4:2:0 full-range buffers on an
/// IOSurface. Each is dark, with a bright square in one corner and a grey band whose place follows
/// `step`, so every step is another picture and a decoded one says where its square was.
enum BroadcastTestPicture {
    enum Corner: CaseIterable, Equatable {
        case topLeft
        case topRight
        case bottomLeft
        case bottomRight
    }

    private enum Luma {
        static let background: UInt8 = 24
        static let marker: UInt8 = 235
        static let band: UInt8 = 140
        static let bandRows = 8
    }

    static func make(width: Int, height: Int, marker corner: Corner, step: Int = 0) throws -> CVPixelBuffer {
        var created: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any]()] as CFDictionary
        XCTAssertEqual(CVPixelBufferCreate(
            nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, attributes, &created
        ), kCVReturnSuccess)
        let buffer = try XCTUnwrap(created)
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

        let luma = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, 0)).assumingMemoryBound(to: UInt8.self)
        let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let square = region(of: corner, width: width, height: height)
        let bandTop = height / 3 + (step * Luma.bandRows) % max(1, height / 3 - Luma.bandRows)
        for y in 0..<height {
            let isBand = (bandTop..<(bandTop + Luma.bandRows)).contains(y)
            for x in 0..<width {
                let value: UInt8
                if square.columns.contains(x), square.rows.contains(y) {
                    value = Luma.marker
                } else {
                    value = isBand ? Luma.band : Luma.background
                }
                luma[y * lumaRow + x] = value
            }
        }
        // No colour: every chroma sample sits at the middle.
        let chroma = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, 1)).assumingMemoryBound(to: UInt8.self)
        let chromaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        for y in 0..<CVPixelBufferGetHeightOfPlane(buffer, 1) {
            (chroma + y * chromaRow).update(repeating: 128, count: CVPixelBufferGetWidthOfPlane(buffer, 1) * 2)
        }
        return buffer
    }

    /// The corners of a decoded BGRA picture whose square reads bright.
    static func brightCorners(of picture: CVPixelBuffer) throws -> [Corner] {
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(picture), kCVPixelFormatType_32BGRA)
        XCTAssertEqual(CVPixelBufferLockBaseAddress(picture, .readOnly), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(picture)).assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(picture)
        let width = CVPixelBufferGetWidth(picture)
        let height = CVPixelBufferGetHeight(picture)
        return Corner.allCases.filter { corner in
            let square = region(of: corner, width: width, height: height)
            let x = (square.columns.lowerBound + square.columns.upperBound) / 2
            let y = (square.rows.lowerBound + square.rows.upperBound) / 2
            return base[y * rowBytes + x * 4 + 1] > 180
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
}

/// The Mac's `PhoneBroadcastDecoder`, step for step, without its turning upright: a frame must
/// parse as the wire's, a keyframe's parameter sets make a format and a session, new parameter
/// sets make a new one, and a delta decodes with the session the last keyframe made.
final class BroadcastTestDecoder {
    enum Failure: Error, Equatable {
        case notAFrame
        case notH264
        case keyframeUnreadable
        case formatRefused
        case overTheMacsCeiling
        case deltaWithoutKeyframe
        case undecodable
    }

    /// The Mac refuses a stream larger than this many pixels (`maximumScreenshotPixels`).
    static let macPixelCeiling = 16_000_000

    private(set) var sessionsMade = 0
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var parameterSets: [Data] = []

    deinit {
        if let session { VTDecompressionSessionInvalidate(session) }
    }

    /// The picture in one frame as the wire carries it.
    func decode(_ wire: Data) throws -> CVPixelBuffer {
        guard let frame = RemoteSimulatorFrame(data: wire) else { throw Failure.notAFrame }
        guard RemoteBroadcast.carries(frame.tag) else { throw Failure.notH264 }
        let sample: Data
        switch frame.tag {
        case .h264Key:
            guard let keyframe = RemoteSimulatorVideoKeyframe(payload: frame.payload) else {
                throw Failure.keyframeUnreadable
            }
            try prepare(keyframe.parameterSets)
            sample = keyframe.sample
        case .h264Delta:
            guard session != nil else { throw Failure.deltaWithoutKeyframe }
            sample = frame.payload
        case .jpeg:
            throw Failure.notH264
        }
        return try decodeSample(sample)
    }

    var dimensions: CMVideoDimensions? {
        format.map(CMVideoFormatDescriptionGetDimensions)
    }

    private func prepare(_ sets: [Data]) throws {
        if session != nil, sets == parameterSets { return }
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        let copies = sets.map { set -> UnsafeMutablePointer<UInt8> in
            let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: max(1, set.count))
            set.copyBytes(to: pointer, count: set.count)
            return pointer
        }
        defer { copies.forEach { $0.deallocate() } }
        var created: CMFormatDescription?
        let status = copies.map { UnsafePointer($0) }.withUnsafeBufferPointer { pointers in
            sets.map(\.count).withUnsafeBufferPointer { sizes in
                CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: nil,
                    parameterSetCount: sets.count,
                    parameterSetPointers: pointers.baseAddress!,
                    parameterSetSizes: sizes.baseAddress!,
                    nalUnitHeaderLength: Int32(RemoteSimulatorVideoKeyframe.naluLengthBytes),
                    formatDescriptionOut: &created
                )
            }
        }
        guard status == noErr, let created else { throw Failure.formatRefused }
        let dimensions = CMVideoFormatDescriptionGetDimensions(created)
        guard Int(dimensions.width) * Int(dimensions.height) <= Self.macPixelCeiling else {
            throw Failure.overTheMacsCeiling
        }
        let attributes = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
        var decompression: VTDecompressionSession?
        guard VTDecompressionSessionCreate(
            allocator: nil, formatDescription: created, decoderSpecification: nil,
            imageBufferAttributes: attributes, outputCallback: nil, decompressionSessionOut: &decompression
        ) == noErr, let decompression else { throw Failure.formatRefused }
        session = decompression
        format = created
        parameterSets = sets
        sessionsMade += 1
    }

    private func decodeSample(_ data: Data) throws -> CVPixelBuffer {
        guard let session, let format, !data.isEmpty else { throw Failure.undecodable }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: data.count, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: data.count,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        ) == kCMBlockBufferNoErr, let block else { throw Failure.undecodable }
        let copied = data.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(
                with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count
            )
        }
        guard copied == kCMBlockBufferNoErr else { throw Failure.undecodable }
        var sample: CMSampleBuffer?
        var size = data.count
        guard CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1,
            sampleSizeArray: &size, sampleBufferOut: &sample
        ) == noErr, let sample else { throw Failure.undecodable }
        let picture = OSAllocatedUnfairLock<CVImageBuffer?>(uncheckedState: nil)
        let status = VTDecompressionSessionDecodeFrame(
            session, sampleBuffer: sample, flags: [], infoFlagsOut: nil
        ) { status, _, image, _, _ in
            if status == noErr, let image { picture.withLockUnchecked { $0 = image } }
        }
        _ = VTDecompressionSessionWaitForAsynchronousFrames(session)
        guard status == noErr, let decoded = picture.withLockUnchecked({ $0 }) else { throw Failure.undecodable }
        return decoded
    }
}

/// Waits for what arrives on another thread: an encoder's frames or a stream's messages.
final class BroadcastTestInbox<Item: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Item] = []
    private let arrivals = DispatchSemaphore(value: 0)

    func put(_ item: Item) {
        lock.lock()
        items.append(item)
        lock.unlock()
        arrivals.signal()
    }

    /// The next item, waiting up to `timeout` seconds for it.
    func next(timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line) throws -> Item {
        guard arrivals.wait(timeout: .now() + timeout) == .success else {
            XCTFail("nothing arrived", file: file, line: line)
            throw BroadcastTestDecoder.Failure.undecodable
        }
        lock.lock()
        defer { lock.unlock() }
        return items.removeFirst()
    }

    /// Whether anything arrives within `timeout` seconds.
    func isEmpty(after timeout: TimeInterval) -> Bool {
        arrivals.wait(timeout: .now() + timeout) == .timedOut
    }
}
