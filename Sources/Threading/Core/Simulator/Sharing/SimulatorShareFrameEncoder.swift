import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import ThreadingRemoteKit
import UniformTypeIdentifiers

/// Turns one upright simulator picture into a JPEG small enough for a phone's route.
///
/// It scales the picture to the viewer's long side, compares the scaled pixels with the last
/// picture it encoded and answers `.unchanged` when they are the same: the helper keeps capturing
/// a still screen at its own rate, and re-sending identical pictures would spend a phone's route
/// on nothing. Otherwise it encodes, stepping the quality down until the frame fits
/// `RemoteSimulatorShare.maximumFrameBytes`.
///
/// The pixels go through vImage buffers kept from one frame to the next, so a frame allocates
/// nothing but its JPEG. Not thread-safe: an encoder belongs to one viewer stream and is used only
/// on its queue.
final class SimulatorShareFrameEncoder {
    enum Output: Equatable {
        case encoded(Data)
        case unchanged
        case failed
    }

    /// Tried in order until a frame fits. The first keeps text in a UI readable at phone size.
    static let qualities: [CGFloat] = [0.72, 0.55, 0.4]

    private let maximumLongSide: Int
    private let maximumBytes: Int
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    /// The picture at its own size, converted into the encoder's pixel format.
    private var source = vImage_Buffer()
    /// The scaled picture being encoded, and the one encoded before it.
    private var scaled = vImage_Buffer()
    private var previous = vImage_Buffer()
    private var hasPrevious = false

    init(maximumLongSide: Int, maximumBytes: Int = RemoteSimulatorShare.maximumFrameBytes) {
        self.maximumLongSide = max(1, maximumLongSide)
        self.maximumBytes = maximumBytes
    }

    deinit {
        free(source.data)
        free(scaled.data)
        free(previous.data)
    }

    /// The size a picture is encoded at: its own when it already fits, otherwise scaled down to
    /// the long side with its aspect kept.
    static func scaledSize(width: Int, height: Int, maximumLongSide: Int) -> (width: Int, height: Int) {
        let longSide = max(width, height)
        guard longSide > maximumLongSide, longSide > 0 else { return (width, height) }
        let scale = Double(maximumLongSide) / Double(longSide)
        return (
            max(1, Int((Double(width) * scale).rounded())),
            max(1, Int((Double(height) * scale).rounded()))
        )
    }

    func encode(_ image: CGImage) -> Output {
        let size = Self.scaledSize(width: image.width, height: image.height, maximumLongSide: maximumLongSide)
        guard size.width > 0, size.height > 0 else { return .failed }
        var format = pixelFormat()

        guard Self.fit(&source, width: image.width, height: image.height) != .failed else { return .failed }
        guard vImageBuffer_InitWithCGImage(&source, &format, nil, image, vImage_Flags(kvImageNoAllocate))
            == kvImageNoError else { return .failed }

        let scaledFit = Self.fit(&scaled, width: size.width, height: size.height)
        let previousFit = Self.fit(&previous, width: size.width, height: size.height)
        guard scaledFit != .failed, previousFit != .failed else { return .failed }
        // A picture of another size is compared with nothing.
        if scaledFit == .reallocated || previousFit == .reallocated { hasPrevious = false }
        if size.width == image.width, size.height == image.height {
            guard vImageCopyBuffer(&source, &scaled, 4, vImage_Flags(kvImageNoFlags)) == kvImageNoError else {
                return .failed
            }
        } else {
            guard vImageScale_ARGB8888(&source, &scaled, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError else {
                return .failed
            }
        }

        if hasPrevious, Self.samePixels(scaled, previous) {
            return .unchanged
        }
        var error = vImage_Error(kvImageNoError)
        guard let picture = vImageCreateCGImageFromBuffer(
            &scaled, &format, nil, nil, vImage_Flags(kvImageNoFlags), &error
        )?.takeRetainedValue(), error == kvImageNoError else { return .failed }
        // The picture just scaled is what the next one is compared with.
        swap(&scaled, &previous)
        hasPrevious = true

        for quality in Self.qualities {
            guard let data = Self.jpeg(picture, quality: quality) else { return .failed }
            if data.count <= maximumBytes { return .encoded(data) }
        }
        return .failed
    }

    private func pixelFormat() -> vImage_CGImageFormat {
        vImage_CGImageFormat(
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
    }

    /// Whether two buffers of one size hold the same picture. Rows are compared over their
    /// pixels only: the padding vImage may add to a row is never written, so it is not the
    /// picture and may differ between two buffers holding the same one.
    private static func samePixels(_ lhs: vImage_Buffer, _ rhs: vImage_Buffer) -> Bool {
        guard lhs.width == rhs.width, lhs.height == rhs.height,
              let left = lhs.data, let right = rhs.data else { return false }
        let pixelBytes = Int(lhs.width) * 4
        for row in 0..<Int(lhs.height)
        where memcmp(left + row * lhs.rowBytes, right + row * rhs.rowBytes, pixelBytes) != 0 {
            return false
        }
        return true
    }

    enum Fit { case kept, reallocated, failed }

    /// Keeps `buffer` at exactly this size, reallocating only when the size changes. The video
    /// encoder keeps its source picture the same way.
    static func fit(_ buffer: inout vImage_Buffer, width: Int, height: Int) -> Fit {
        if buffer.data != nil,
           buffer.width == vImagePixelCount(width),
           buffer.height == vImagePixelCount(height) {
            return .kept
        }
        free(buffer.data)
        buffer = vImage_Buffer()
        let status = vImageBuffer_Init(
            &buffer,
            vImagePixelCount(height),
            vImagePixelCount(width),
            32,
            vImage_Flags(kvImageNoFlags)
        )
        return status == kvImageNoError ? .reallocated : .failed
    }

    private static func jpeg(_ image: CGImage, quality: CGFloat) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        CGImageDestinationAddImage(
            destination,
            image,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
