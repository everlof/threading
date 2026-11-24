import CoreGraphics
import XCTest

/// A flat picture of one grey, so two pictures differ exactly when their shades do. The share
/// core's own tests in `ThreadingScreenKitTests` keep the same fixture.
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
