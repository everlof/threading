#if canImport(CoreGraphics) && canImport(ImageIO)
import CoreGraphics
import Foundation
import ImageIO
import ThreadingRemoteKit
import UniformTypeIdentifiers
import XCTest

/// A chat's mark is drawn from the Mac's indices alone, the same on every device: every style
/// fills its square, the colour and shape come from the mark rather than the name, and a symbol
/// stands where the initial would.
final class WorkroomChatMarkDrawingTests: XCTestCase {
    private let side = 64

    func testEveryStyleDrawsTheMarkAndTheColourIsTheMarksNotTheNames() throws {
        let mark = RemoteWorkroomChatMarkDTO(key: "k", colour: 3, shape: 2, texture: 1)
        for style in WorkroomChatMarkStyle.allCases {
            let pixels = try render(mark, name: "ÅTERVINNING", style: style)
            XCTAssertGreaterThan(pixels.opaqueFraction, 0.5, "\(style) left its square mostly empty")
        }
        let first = try render(mark, name: "ÅTERVINNING", style: .monogram)
        let renamed = try render(mark, name: "GRÄNSLISTA", style: .monogram)
        XCTAssertEqual(first.corner, renamed.corner, "a rename recoloured the chat")
        XCTAssertNotEqual(first.bytes, renamed.bytes, "the initial follows the name")
        let other = try render(RemoteWorkroomChatMarkDTO(key: "k", colour: 8, shape: 2, texture: 1),
                               name: "ÅTERVINNING", style: .monogram)
        XCTAssertNotEqual(first.corner, other.corner)
    }

    func testTheAgentsSymbolStandsWhereTheInitialWould() throws {
        let plain = try render(RemoteWorkroomChatMarkDTO(key: "k", colour: 4, shape: 0, texture: 0),
                               name: "ÅTERVINNING", style: .sigill)
        let symbol = try render(RemoteWorkroomChatMarkDTO(key: "k", colour: 4, shape: 0, texture: 0, symbol: "♻️"),
                                name: "ÅTERVINNING", style: .sigill)
        XCTAssertNotEqual(plain.bytes, symbol.bytes)
        XCTAssertEqual(WorkroomChatMarkDrawing.initial(of: " återvinning"), "Å")
        XCTAssertEqual(WorkroomChatMarkDrawing.initial(of: ""), "?")
    }

    /// `THREADING_RENDER_OUT` gets one strip per style for review, light and dark grounds alike.
    func testRendersEveryStyleForReview() throws {
        guard let out = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"], !out.isEmpty else {
            throw XCTSkip("Set THREADING_RENDER_OUT to write the strips")
        }
        let names = ["ÅTERVINNING", "PAKETVAL", "WORKROOM", "KLART", "CLEANUP", "RIKTVÄRDEN"]
        for style in WorkroomChatMarkStyle.allCases {
            let cell = 72
            let context = try XCTUnwrap(bitmap(width: cell * names.count, height: cell))
            for (index, name) in names.enumerated() {
                let mark = RemoteWorkroomChatMarkDTO(key: name, colour: index * 2, shape: index, texture: index % 5,
                                                     symbol: index == 0 ? "♻️" : nil)
                WorkroomChatMarkDrawing.draw(mark, name: name, style: style, in: context,
                                             rect: CGRect(x: index * cell + 8, y: 8, width: 56, height: 56), flipped: false)
            }
            let image = try XCTUnwrap(context.makeImage())
            let url = URL(fileURLWithPath: out).appendingPathComponent("workroom-chat-marks-\(style.rawValue).png")
            let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
        }
    }

    private struct Pixels {
        let bytes: [UInt8]
        let side: Int

        var opaqueFraction: Double {
            let alphas = stride(from: 3, to: bytes.count, by: 4).map { bytes[$0] }
            return Double(alphas.filter { $0 > 200 }.count) / Double(alphas.count)
        }

        /// A pixel inside every shape but clear of the glyph: its colour is the mark's.
        var corner: [UInt8] {
            let offset = ((side / 2) * side + side / 6) * 4
            return Array(bytes[offset..<(offset + 4)])
        }
    }

    private func render(_ mark: RemoteWorkroomChatMarkDTO, name: String, style: WorkroomChatMarkStyle) throws -> Pixels {
        let context = try XCTUnwrap(bitmap(width: side, height: side))
        WorkroomChatMarkDrawing.draw(mark, name: name, style: style, in: context,
                                     rect: CGRect(x: 0, y: 0, width: side, height: side), flipped: false)
        let data = try XCTUnwrap(context.data)
        let bytes = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: side * side * 4))
        return Pixels(bytes: bytes, side: side)
    }

    private func bitmap(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
}
#endif
