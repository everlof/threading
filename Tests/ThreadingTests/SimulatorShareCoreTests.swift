import CoreGraphics
import CoreMedia
import CoreVideo
import ImageIO
import ThreadingRemoteKit
import VideoToolbox
import XCTest
import os
@testable import Threading

/// The isolated half of simulator sharing: the encoder that keeps a still screen off a phone's
/// route, the stream that keeps at most two pictures in flight, and the grants that say which
/// devices a phone may drive.
final class SimulatorShareFrameEncoderTests: XCTestCase {
    func testAPictureThatFitsKeepsItsSizeAndALargerOneKeepsItsAspect() {
        XCTAssertTrue(SimulatorShareFrameEncoder.scaledSize(width: 600, height: 1_300, maximumLongSide: 1_600)
            == (600, 1_300))
        XCTAssertTrue(SimulatorShareFrameEncoder.scaledSize(width: 1_206, height: 2_622, maximumLongSide: 1_311)
            == (603, 1_311))
        XCTAssertTrue(SimulatorShareFrameEncoder.scaledSize(width: 2_622, height: 1_206, maximumLongSide: 1_311)
            == (1_311, 603))
    }

    func testEncodesADecodableJPEGAtTheViewersSize() throws {
        let encoder = SimulatorShareFrameEncoder(maximumLongSide: 200)
        guard case .encoded(let data) = encoder.encode(try picture(width: 300, height: 600, shade: 0.3)) else {
            return XCTFail("the first picture is always sent")
        }
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.jpeg")
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(decoded.width, 100)
        XCTAssertEqual(decoded.height, 200)
        XCTAssertLessThanOrEqual(data.count, RemoteSimulatorShare.maximumFrameBytes)
    }

    func testAStillScreenIsSentOnceAndAChangeIsSentAgain() throws {
        let encoder = SimulatorShareFrameEncoder(maximumLongSide: 400)
        let still = try picture(width: 120, height: 240, shade: 0.5)
        guard case .encoded = encoder.encode(still) else { return XCTFail("first picture") }
        XCTAssertEqual(encoder.encode(still), .unchanged)
        XCTAssertEqual(encoder.encode(try picture(width: 120, height: 240, shade: 0.5)), .unchanged,
                       "the same pixels in another image are the same picture")
        guard case .encoded = encoder.encode(try picture(width: 120, height: 240, shade: 0.9)) else {
            return XCTFail("a changed screen is sent")
        }
    }

    func testAPictureOfAnotherSizeIsNeverComparedWithTheOldOne() throws {
        let encoder = SimulatorShareFrameEncoder(maximumLongSide: 400)
        guard case .encoded = encoder.encode(try picture(width: 120, height: 240, shade: 0.5)) else {
            return XCTFail("first picture")
        }
        // A rotation: same shade, other axes.
        guard case .encoded = encoder.encode(try picture(width: 240, height: 120, shade: 0.5)) else {
            return XCTFail("a rotated device is a new picture")
        }
    }

    func testAFrameThatCannotFitIsNotSent() throws {
        let encoder = SimulatorShareFrameEncoder(maximumLongSide: 400, maximumBytes: 10)
        XCTAssertEqual(encoder.encode(try picture(width: 120, height: 240, shade: 0.5)), .failed)
    }
}

/// The video encoder's bytes are decoded here with VideoToolbox, the same framework the phone uses,
/// so a stream the phone could not read fails on the Mac first.
final class SimulatorShareVideoEncoderTests: XCTestCase {
    func testTheFirstFrameIsAKeyframeThatDecodesAtTheViewersSize() throws {
        let encoder = SimulatorShareVideoEncoder(maximumLongSide: 200)
        guard case .keyframe(let payload) = encoder.encode(try picture(width: 301, height: 600, shade: 0.3),
                                                           keyframe: false) else {
            return XCTFail("a stream starts with a keyframe")
        }
        let decoder = try H264TestDecoder()
        let decoded = try decoder.decode(keyframe: payload)
        XCTAssertEqual(CVPixelBufferGetWidth(decoded), 100, "rounded down to an even width")
        XCTAssertEqual(CVPixelBufferGetHeight(decoded), 200)
        XCTAssertEqual(try shade(of: decoded), 0.3, accuracy: 0.05)
    }

    func testAChangeIsADeltaAndAStillScreenSettlesThenGoesQuiet() throws {
        let encoder = SimulatorShareVideoEncoder(maximumLongSide: 400)
        guard case .keyframe(let keyframe) = encoder.encode(try picture(width: 120, height: 240, shade: 0.3),
                                                            keyframe: false) else {
            return XCTFail("first frame")
        }
        let changed = try picture(width: 120, height: 240, shade: 0.7)
        guard case .delta(let delta) = encoder.encode(changed, keyframe: false) else {
            return XCTFail("a change is a delta")
        }
        let decoder = try H264TestDecoder()
        _ = try decoder.decode(keyframe: keyframe)
        XCTAssertEqual(try shade(of: try decoder.decode(delta: delta)), 0.7, accuracy: 0.08)

        var settled = 0
        while case .delta = encoder.encode(changed, keyframe: false) { settled += 1; if settled > 10 { break } }
        XCTAssertEqual(settled, 2, "two settle frames sharpen a screen that stopped, then nothing is sent")
        XCTAssertEqual(encoder.encode(changed, keyframe: false), .unchanged)
        guard case .keyframe = encoder.encode(changed, keyframe: true) else {
            return XCTFail("a keyframe can be asked for even of a still screen")
        }
    }

    func testANewSizeStartsANewStreamWithAKeyframe() throws {
        let encoder = SimulatorShareVideoEncoder(maximumLongSide: 400)
        _ = encoder.encode(try picture(width: 120, height: 240, shade: 0.3), keyframe: false)
        guard case .keyframe(let payload) = encoder.encode(try picture(width: 240, height: 120, shade: 0.3),
                                                           keyframe: false) else {
            return XCTFail("a rotated screen is a new stream")
        }
        let decoded = try H264TestDecoder().decode(keyframe: payload)
        XCTAssertEqual(CVPixelBufferGetWidth(decoded), 240)
        XCTAssertEqual(CVPixelBufferGetHeight(decoded), 120)
    }

    func testAFrameOverTheCeilingIsNotSentAndTheNextIsAKeyframe() throws {
        let encoder = SimulatorShareVideoEncoder(maximumLongSide: 400, maximumBytes: 8)
        XCTAssertEqual(encoder.encode(try picture(width: 120, height: 240, shade: 0.3), keyframe: false), .tooLarge)
        XCTAssertEqual(encoder.encode(try picture(width: 120, height: 240, shade: 0.6), keyframe: false), .tooLarge,
                       "the keyframe that would follow is over the ceiling too")
    }

    func testTheBitRateFollowsTheSizeWithinBounds() {
        XCTAssertEqual(SimulatorShareVideoEncoder.bitRate(width: 10, height: 10), 1_000_000)
        XCTAssertEqual(SimulatorShareVideoEncoder.bitRate(width: 590, height: 1_280), 590 * 1_280 * 3)
        XCTAssertEqual(SimulatorShareVideoEncoder.bitRate(width: 2_048, height: 2_048), 6_000_000)
    }
}

final class SimulatorShareViewerStreamTests: XCTestCase {
    func testVideoStartsWithAKeyframeAndAViewerThatLostItsPlaceGetsAnother() throws {
        let sent = SentFrames()
        let stream = SimulatorShareViewerStream(
            pixelLongSide: 400, codec: .h264, send: { sent.append($0) }, minimumInterval: 0
        )
        stream.offer(try picture(width: 120, height: 240, shade: 0.2)); stream.drainForTesting()
        stream.offer(try picture(width: 120, height: 240, shade: 0.5)); stream.drainForTesting()
        XCTAssertEqual(sent.tags, [.h264Key, .h264Delta])

        stream.requestKeyframe(); stream.drainForTesting()
        XCTAssertEqual(sent.tags, [.h264Key, .h264Delta, .h264Key],
                       "the screen has not changed, and still a keyframe of it is sent")
    }

    func testVideoKeepsMorePicturesInFlightThanStillsAndStillWaits() throws {
        let sent = SentFrames()
        let stream = SimulatorShareViewerStream(
            pixelLongSide: 400, codec: .h264, send: { sent.append($0) }, minimumInterval: 0
        )
        for step in 0..<20 {
            stream.offer(try picture(width: 120, height: 240, shade: 0.1 + Double(step) * 0.04))
            stream.drainForTesting()
        }
        XCTAssertEqual(sent.sequences.count, RemoteSimulatorShare.maximumUnacknowledgedVideoFrames,
                       "small frames are bounded by count")
        stream.acknowledge(UInt32(RemoteSimulatorShare.maximumUnacknowledgedVideoFrames))
        stream.drainForTesting()
        XCTAssertEqual(sent.sequences.count, RemoteSimulatorShare.maximumUnacknowledgedVideoFrames + 1,
                       "only the newest waiting picture goes")
    }

    func testAStillsViewerIgnoresAKeyframeRequest() throws {
        let sent = SentFrames()
        let stream = SimulatorShareViewerStream(pixelLongSide: 400, send: { sent.append($0) }, minimumInterval: 0)
        stream.offer(try picture(width: 40, height: 80, shade: 0.1)); stream.drainForTesting()
        stream.acknowledge(1)
        stream.requestKeyframe(); stream.drainForTesting()
        XCTAssertEqual(sent.tags, [.jpeg])
    }

    func testNoMoreThanTwoPicturesAreInFlightAndTheNewestWaits() throws {
        let sent = SentFrames()
        let stream = SimulatorShareViewerStream(
            pixelLongSide: 400,
            send: { sent.append($0) },
            minimumInterval: 0
        )
        for shade in [0.1, 0.2, 0.3, 0.4, 0.5] {
            stream.offer(try picture(width: 40, height: 80, shade: shade))
            stream.drainForTesting()
        }
        XCTAssertEqual(sent.sequences, [1, 2], "two in flight, the rest wait")

        stream.acknowledge(1)
        stream.drainForTesting()
        XCTAssertEqual(sent.sequences, [1, 2, 3])
        XCTAssertEqual(sent.shades.last ?? 0, 0.5, accuracy: 0.02,
                       "only the newest waiting picture is sent; the older ones were replaced")
    }

    func testAnAcknowledgementCoversEveryEarlierFrame() throws {
        let sent = SentFrames()
        let stream = SimulatorShareViewerStream(pixelLongSide: 400, send: { sent.append($0) }, minimumInterval: 0)
        stream.offer(try picture(width: 40, height: 80, shade: 0.1)); stream.drainForTesting()
        stream.offer(try picture(width: 40, height: 80, shade: 0.2)); stream.drainForTesting()
        stream.acknowledge(2)
        stream.offer(try picture(width: 40, height: 80, shade: 0.3)); stream.drainForTesting()
        stream.offer(try picture(width: 40, height: 80, shade: 0.4)); stream.drainForTesting()
        XCTAssertEqual(sent.sequences, [1, 2, 3, 4])
    }

    func testTheFrameRateIsCappedWithoutDroppingTheLastPicture() throws {
        let sent = SentFrames()
        let clock = ManualClock()
        let stream = SimulatorShareViewerStream(
            pixelLongSide: 400,
            send: { sent.append($0) },
            clock: { clock.now },
            minimumInterval: 0.1
        )
        stream.offer(try picture(width: 40, height: 80, shade: 0.1)); stream.drainForTesting()
        stream.acknowledge(1)
        stream.offer(try picture(width: 40, height: 80, shade: 0.2)); stream.drainForTesting()
        XCTAssertEqual(sent.sequences, [1], "too soon after the last frame")
        clock.now = 0.2
        let delivered = expectation(description: "the waiting picture goes when the interval passes")
        sent.onAppend = { if sent.sequences.count == 2 { delivered.fulfill() } }
        wait(for: [delivered], timeout: 2)
    }

    func testAStoppedStreamSendsNothing() throws {
        let sent = SentFrames()
        let stream = SimulatorShareViewerStream(pixelLongSide: 400, send: { sent.append($0) }, minimumInterval: 0)
        stream.stop()
        stream.offer(try picture(width: 40, height: 80, shade: 0.1))
        stream.drainForTesting()
        XCTAssertTrue(sent.sequences.isEmpty)
    }
}

@MainActor
final class SimulatorPhoneControlGrantsTests: XCTestCase {
    func testAGrantIsPerDeviceRememberedAndAnnounced() throws {
        let suite = "SimulatorPhoneControlGrantsTests.\(UUID().uuidString)"
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let center = NotificationCenter()
        let grants = SimulatorPhoneControlGrants(store: store, notificationCenter: center)
        let device = try XCTUnwrap(SimulatorDeviceID("AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"))
        let other = try XCTUnwrap(SimulatorDeviceID("BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"))
        let announced = OSAllocatedUnfairLock(initialState: [String]())
        let token = center.addObserver(forName: SimulatorPhoneControlGrants.didChange, object: grants, queue: nil) {
            let deviceID = $0.userInfo?[SimulatorPhoneControlGrants.deviceIDKey] as? String ?? ""
            announced.withLock { $0.append(deviceID) }
        }
        defer { center.removeObserver(token) }

        XCTAssertFalse(grants.allowsPhoneControl(of: device))
        grants.setPhoneControl(true, for: device)
        XCTAssertTrue(grants.allowsPhoneControl(of: device))
        XCTAssertFalse(grants.allowsPhoneControl(of: other), "a grant never floats to another device")
        XCTAssertTrue(SimulatorPhoneControlGrants(store: store).allowsPhoneControl(of: device),
                      "a relaunch keeps it")
        grants.setPhoneControl(true, for: device)
        grants.setPhoneControl(false, for: device)
        XCTAssertFalse(grants.allowsPhoneControl(of: device))
        XCTAssertEqual(announced.withLock { $0 }, [device.rawValue, device.rawValue], "only real changes are announced")
    }

    func testTheRememberedGrantsAreBounded() throws {
        let suite = "SimulatorPhoneControlGrantsTests.\(UUID().uuidString)"
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let grants = SimulatorPhoneControlGrants(store: store, notificationCenter: NotificationCenter())
        let devices = (0..<70).map { SimulatorDeviceID(String(format: "AAAAAAAA-AAAA-AAAA-AAAA-%012d", $0))! }
        devices.forEach { grants.setPhoneControl(true, for: $0) }
        XCTAssertFalse(grants.allowsPhoneControl(of: devices[0]), "the oldest grants make room")
        XCTAssertTrue(grants.allowsPhoneControl(of: devices[69]))
    }
}

// MARK: - Fixtures

/// A flat picture of one grey, so two pictures differ exactly when their shades do.
func picture(width: Int, height: Int, shade: CGFloat) throws -> CGImage {
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let value = UInt8(max(0, min(255, (shade * 255).rounded())))
    for index in stride(from: 0, to: pixels.count, by: 4) {
        pixels[index] = value
        pixels[index + 1] = value
        pixels[index + 2] = value
        pixels[index + 3] = 255
    }
    let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
    return try XCTUnwrap(CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
        space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    ))
}

private final class SentFrames: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [RemoteSimulatorFrame] = []
    private var appended: (() -> Void)?

    var onAppend: (() -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return appended }
        set { lock.lock(); appended = newValue; lock.unlock() }
    }

    func append(_ frame: RemoteSimulatorFrame) {
        lock.lock()
        frames.append(frame)
        let callback = appended
        lock.unlock()
        callback?()
    }

    var sequences: [UInt32] {
        lock.lock()
        defer { lock.unlock() }
        return frames.map(\.sequence)
    }

    var tags: [RemoteSimulatorFrameTag] {
        lock.lock()
        defer { lock.unlock() }
        return frames.map(\.tag)
    }

    /// The grey each sent picture decodes to.
    var shades: [Double] {
        lock.lock()
        let payloads = frames.map(\.payload)
        lock.unlock()
        return payloads.compactMap { payload in
            guard let source = CGImageSourceCreateWithData(payload as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let data = image.dataProvider?.data,
                  let bytes = CFDataGetBytePtr(data) else { return nil }
            return Double(bytes[1]) / 255
        }
    }
}

/// Decodes the share stream's frames the way the phone does, on the Mac.
private final class H264TestDecoder {
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?

    init() throws {}

    deinit {
        if let session { VTDecompressionSessionInvalidate(session) }
    }

    func decode(keyframe payload: Data) throws -> CVPixelBuffer {
        let keyframe = try XCTUnwrap(RemoteSimulatorVideoKeyframe(payload: payload))
        let pointers = keyframe.parameterSets.map { set -> UnsafeMutablePointer<UInt8> in
            let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: set.count)
            set.copyBytes(to: pointer, count: set.count)
            return pointer
        }
        defer { pointers.forEach { $0.deallocate() } }
        var created: CMFormatDescription?
        let status = pointers.map { UnsafePointer($0) }.withUnsafeBufferPointer { sets in
            keyframe.parameterSets.map(\.count).withUnsafeBufferPointer { sizes in
                CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: nil, parameterSetCount: sets.count, parameterSetPointers: sets.baseAddress!,
                    parameterSetSizes: sizes.baseAddress!, nalUnitHeaderLength: 4, formatDescriptionOut: &created
                )
            }
        }
        XCTAssertEqual(status, noErr, "the parameter sets describe a stream")
        format = try XCTUnwrap(created)
        let attributes = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
        var decompression: VTDecompressionSession?
        XCTAssertEqual(VTDecompressionSessionCreate(
            allocator: nil, formatDescription: format!, decoderSpecification: nil,
            imageBufferAttributes: attributes, outputCallback: nil, decompressionSessionOut: &decompression
        ), noErr)
        session = try XCTUnwrap(decompression)
        return try decode(sample: keyframe.sample)
    }

    func decode(delta: Data) throws -> CVPixelBuffer {
        try decode(sample: delta)
    }

    private func decode(sample data: Data) throws -> CVPixelBuffer {
        let session = try XCTUnwrap(session)
        var block: CMBlockBuffer?
        XCTAssertEqual(CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: data.count, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: data.count,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        ), kCMBlockBufferNoErr)
        let buffer = try XCTUnwrap(block)
        _ = data.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(
                with: $0.baseAddress!, blockBuffer: buffer, offsetIntoDestination: 0, dataLength: data.count
            )
        }
        var sample: CMSampleBuffer?
        var size = data.count
        XCTAssertEqual(CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: buffer, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1,
            sampleSizeArray: &size, sampleBufferOut: &sample
        ), noErr)
        let result = OSAllocatedUnfairLock<CVImageBuffer?>(uncheckedState: nil)
        let status = VTDecompressionSessionDecodeFrame(
            session, sampleBuffer: try XCTUnwrap(sample), flags: [], infoFlagsOut: nil
        ) { status, _, image, _, _ in
            if status == noErr, let image { result.withLockUnchecked { $0 = image } }
        }
        _ = VTDecompressionSessionWaitForAsynchronousFrames(session)
        XCTAssertEqual(status, noErr)
        return try XCTUnwrap(result.withLockUnchecked { $0 }, "the frame decodes to a picture")
    }
}

/// The grey at the centre of a decoded picture.
private func shade(of buffer: CVPixelBuffer) throws -> Double {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
    let offset = CVPixelBufferGetHeight(buffer) / 2 * CVPixelBufferGetBytesPerRow(buffer)
        + CVPixelBufferGetWidth(buffer) / 2 * 4
    return Double(base[offset + 1]) / 255
}

private final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval = 0

    var now: TimeInterval {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}
