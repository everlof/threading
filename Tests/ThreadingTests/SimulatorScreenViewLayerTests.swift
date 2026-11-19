import AppKit
import CoreVideo
import IOSurface
import XCTest
@testable import Threading

/// On screen the framebuffer is a layer's contents and the overlays a layer above it; offscreen,
/// `draw(_:)` paints both. These pin the on-screen half, which a `cacheDisplay` render never
/// sees: a frame swaps only the frame layer, a live surface replaces the image, and the frame
/// layer sits exactly where the fitted picture is.
@MainActor
final class SimulatorScreenViewLayerTests: XCTestCase {
    private func makeScreen() -> (NSWindow, SimulatorScreenView) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 900),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let screen = SimulatorScreenView(frame: NSRect(x: 0, y: 0, width: 400, height: 900))
        screen.translatesAutoresizingMaskIntoConstraints = true
        window.contentView = screen
        return (window, screen)
    }

    private func image(width: Int, height: Int, gray: CGFloat) throws -> NSImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
        ))
        context.setFillColor(CGColor(gray: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return NSImage(cgImage: try XCTUnwrap(context.makeImage()), size: .zero)
    }

    private func cgImage(_ image: NSImage) -> CGImage? {
        image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    /// What a same-size frame costs (no overlay redraw, no cursor rebuild) is measured by the
    /// opt-in `DeviceFramePresentationStressTests`; an unshown window cannot observe a redraw.
    func testANewFrameOfTheSameSizeSwapsTheFrameLayerAndMovesNothing() throws {
        let (window, screen) = makeScreen()
        _ = window
        screen.image = try image(width: 120, height: 260, gray: 0.2)
        screen.layoutSubtreeIfNeeded()
        screen.displayIfNeeded()
        let placed = screen.frameLayerForTesting.frame
        XCTAssertEqual(placed, screen.imageRect)

        let next = try image(width: 120, height: 260, gray: 0.8)
        screen.image = next
        XCTAssertTrue((screen.frameLayerForTesting.contents as CFTypeRef?) === cgImage(next))
        XCTAssertEqual(screen.frameLayerForTesting.frame, placed)
        XCTAssertFalse(screen.frameLayerForTesting.isHidden)
    }

    func testANewSizeRelaysTheFrameLayerOntoTheFittedPicture() throws {
        let (window, screen) = makeScreen()
        _ = window
        screen.image = try image(width: 1206, height: 2622, gray: 0.5)
        screen.layoutSubtreeIfNeeded()
        screen.displayIfNeeded()
        XCTAssertEqual(screen.frameLayerForTesting.frame, screen.imageRect)
        XCTAssertEqual(screen.overlayLayerForTesting.frame, screen.bounds)

        screen.image = try image(width: 2622, height: 1206, gray: 0.5)
        screen.displayIfNeeded()
        XCTAssertEqual(screen.frameLayerForTesting.frame, screen.imageRect)
        let sublayers = try XCTUnwrap(screen.layer?.sublayers)
        let frameIndex = try XCTUnwrap(sublayers.firstIndex { $0 === screen.frameLayerForTesting })
        let overlayIndex = try XCTUnwrap(sublayers.firstIndex { $0 === screen.overlayLayerForTesting })
        XCTAssertLessThan(frameIndex, overlayIndex, "Overlays stay above the device's picture")
    }

    func testALiveSurfaceIsShownInsteadOfItsImageAndAScreenshotTakesItsPlaceAgain() throws {
        let (window, screen) = makeScreen()
        _ = window
        var buffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any]()]
        CVPixelBufferCreate(nil, 120, 260, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer)
        let surface = try XCTUnwrap(CVPixelBufferGetIOSurface(try XCTUnwrap(buffer))?.takeUnretainedValue())

        screen.image = try image(width: 120, height: 260, gray: 0.3)
        screen.surface = surface
        XCTAssertTrue((screen.frameLayerForTesting.contents as CFTypeRef?) === surface)

        let screenshot = try image(width: 120, height: 260, gray: 0.6)
        screen.image = screenshot
        screen.surface = nil
        XCTAssertTrue((screen.frameLayerForTesting.contents as CFTypeRef?) === cgImage(screenshot))

        screen.image = nil
        XCTAssertTrue(screen.frameLayerForTesting.isHidden)
    }

    func testAnOffscreenRenderStillPaintsThePicture() throws {
        let (window, screen) = makeScreen()
        _ = window
        screen.image = try image(width: 120, height: 260, gray: 1)
        screen.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(screen.bitmapImageRepForCachingDisplay(in: screen.bounds))
        screen.cacheDisplay(in: screen.bounds, to: rep)
        let center = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)
        XCTAssertEqual(try XCTUnwrap(center?.usingColorSpace(.deviceGray)?.whiteComponent), 1, accuracy: 0.05)
    }
}
