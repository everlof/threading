import AppKit
import CoreImage
import CoreVideo
import QuartzCore
import XCTest
@testable import Threading

/// Opt-in (`THREADING_STRESS=1`): what a full-resolution live phone frame costs, per frame. A
/// cabled iPhone delivers about 60 of these a second, so a per-frame number is a share of a core.
///
/// Presentation runs in a real window, borderless and parked at (-10,000, -10,000), so it is real
/// to AppKit and Core Animation while appearing on no display. Conversion runs the capture queue's
/// step on frames shaped like the capture route's: BGRA, IOSurface-backed, the phone's own size.
@MainActor
final class DeviceFramePresentationStressTests: XCTestCase {
    private enum Fixture {
        static let width = 1206
        static let height = 2622
        static let distinctFrames = 6
        static let warmUpFrames = 20
        static let measuredFrames = 180
        static let paneSize = NSSize(width: 420, height: 900)
    }

    func testFullResolutionFramePresentationStress() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["THREADING_STRESS"] == "1")
        let copier = PhysicalDeviceFrameCopier()
        // Copied one at a time and kept, as the screen keeps the frame it shows.
        let frames = try (0..<Fixture.distinctFrames).map { try XCTUnwrap(copier.copy(try makeSource(shade: $0))) }

        // A Simulator frame: an ordinary bitmap image, as its decoder hands frames on.
        let bitmaps = try (0..<Fixture.distinctFrames).map { try makeBitmap(shade: $0) }
        try present("image (Simulator)") { screen, index in
            screen.image = NSImage(cgImage: bitmaps[index % bitmaps.count], size: .zero)
        }
        // A live phone frame: the same image, shown through its own surface.
        try present("image + surface (live iPhone)") { screen, index in
            let frame = frames[index % frames.count]
            screen.image = NSImage(cgImage: frame.image, size: .zero)
            screen.surface = frame.surface
        }
    }

    func testLiveFrameConversionStress() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["THREADING_STRESS"] == "1")
        let sources = try (0..<Fixture.distinctFrames).map { try makeSource(shade: $0) }

        // Before: what the capture queue did until 2026-11-19, a new bitmap per frame.
        let context = CIContext(options: [.cacheIntermediates: false])
        var keptImages: [CGImage] = []
        measure("convert createCGImage (before)") { index in
            let image = CIImage(cvPixelBuffer: sources[index % sources.count])
            keptImages.append(context.createCGImage(image, from: image.extent)!)
            if keptImages.count > 3 { keptImages.removeFirst() }
        }

        // After: a row copy into a recycled buffer, holding three frames as the pane does.
        let copier = PhysicalDeviceFrameCopier()
        var keptFrames: [PhysicalDeviceLiveFrame] = []
        var dropped = 0
        measure("convert pooled copy (after)") { index in
            if let frame = copier.copy(sources[index % sources.count]) {
                keptFrames.append(frame)
            } else {
                dropped += 1
            }
            if keptFrames.count > 3 { keptFrames.removeFirst() }
        }
        XCTAssertEqual(dropped, 0, "Three held frames must leave the copier buffers to fill")
    }

    // MARK: - Fixture

    private func present(_ label: String, frame: (SimulatorScreenView, Int) -> Void) throws {
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: Fixture.paneSize),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let screen = SimulatorScreenView(frame: NSRect(origin: .zero, size: Fixture.paneSize))
        screen.translatesAutoresizingMaskIntoConstraints = true
        screen.autoresizingMask = [.width, .height]
        window.contentView = screen
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        measure(label) { index in
            frame(screen, index)
            window.displayIfNeeded()
            CATransaction.flush()
        }
    }

    private func measure(_ label: String, _ step: (Int) -> Void) {
        var durations: [Double] = []
        var cpuStart = Self.processCPUSeconds()
        for index in 0..<(Fixture.warmUpFrames + Fixture.measuredFrames) {
            if index == Fixture.warmUpFrames { cpuStart = Self.processCPUSeconds() }
            let started = DispatchTime.now().uptimeNanoseconds
            step(index)
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
            if index >= Fixture.warmUpFrames { durations.append(elapsed) }
        }
        let cpu = Self.processCPUSeconds() - cpuStart
        let sorted = durations.sorted()
        print(String(
            format: "DEVICE-FRAME-STRESS %@: %d frames, calling thread median %.2f ms, p95 %.2f ms, max %.2f ms; process CPU %.2f ms a frame",
            label, durations.count, sorted[sorted.count / 2], sorted[Int(Double(sorted.count - 1) * 0.95)],
            sorted.last ?? 0, cpu * 1000 / Double(max(durations.count, 1))
        ))
    }

    /// A capture buffer: BGRA, IOSurface-backed, distinct per shade so no step can treat two
    /// frames as the same picture.
    private func makeSource(shade: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any]()]
        XCTAssertEqual(CVPixelBufferCreate(nil, Fixture.width, Fixture.height, kCVPixelFormatType_32BGRA,
                                           attributes as CFDictionary, &buffer), kCVReturnSuccess)
        let source = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(source, [])
        defer { CVPixelBufferUnlockBaseAddress(source, []) }
        let context = try XCTUnwrap(CGContext(
            data: CVPixelBufferGetBaseAddress(source), width: Fixture.width, height: Fixture.height,
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(source),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ))
        let level = CGFloat(shade) / CGFloat(Fixture.distinctFrames)
        context.setFillColor(CGColor(red: level, green: 0.4, blue: 1 - level, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: Fixture.width, height: Fixture.height))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        for row in stride(from: 0, to: Fixture.height, by: 48) {
            context.fill(CGRect(x: 40 + shade * 8, y: row, width: 600, height: 18))
        }
        return source
    }

    private func makeBitmap(shade: Int) throws -> CGImage {
        let source = try makeSource(shade: shade)
        CVPixelBufferLockBaseAddress(source, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(source)
        let bytes = Data(bytes: try XCTUnwrap(CVPixelBufferGetBaseAddress(source)), count: bytesPerRow * Fixture.height)
        return try XCTUnwrap(CGImage(
            width: Fixture.width, height: Fixture.height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: try XCTUnwrap(CGDataProvider(data: bytes as CFData)),
            decode: nil, shouldInterpolate: true, intent: .defaultIntent
        ))
    }

    private static func processCPUSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }
}
