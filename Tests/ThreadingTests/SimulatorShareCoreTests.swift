import CoreGraphics
import ImageIO
import ThreadingRemoteKit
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

final class SimulatorShareViewerStreamTests: XCTestCase {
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

private final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval = 0

    var now: TimeInterval {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}
