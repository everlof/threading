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

    /// A person's colour is a palette colour of its own for each of the first people added, and
    /// none of the first four is one a question's state already uses.
    func testEachOfTheFirstPeopleGetsAColourOfTheirOwnApartFromTheStates() {
        let palette = WorkroomChatMarkDrawing.palette.count
        let colours = (0 ..< palette).map(WorkroomPersonColour.paletteIndex(rank:))
        XCTAssertEqual(Set(colours).count, palette)
        XCTAssertTrue(colours.allSatisfy { (0 ..< palette).contains($0) })
        let states: Set<Int> = [4, 6, 7, 8] // green, amber, orange, red
        XCTAssertTrue(states.isDisjoint(with: colours.prefix(4)))
        XCTAssertEqual(WorkroomPersonColour.paletteIndex(rank: palette), colours[0], "past the palette it wraps")
    }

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

    /// An emoji brings its own colours, often its tile's, and ♻️ on green read as one blur. Where
    /// a symbol meets its tile it meets it in white, at least at the 3:1 WCAG asks of graphics;
    /// these measure 4.1 to 6.4, and measured 1.0 to 1.6 drawn bare.
    func testASymbolInItsTilesOwnColourStandsApartFromIt() throws {
        let side = 192
        let symbols = [("♻️", 4), ("🔥", 7), ("❤️", 8), ("🍇", 10), ("📦", 6)]
        for (symbol, colour) in symbols {
            for style in [WorkroomChatMarkStyle.sigill, .monogram] {
                // A symbol with no ink draws the tile alone, which is where the symbol is not.
                let tile = try render(RemoteWorkroomChatMarkDTO(key: "k", colour: colour, shape: 2, texture: 4, symbol: " "),
                                      name: "ÅTERVINNING", style: style, side: side)
                let marked = try render(RemoteWorkroomChatMarkDTO(key: "k", colour: colour, shape: 2, texture: 4, symbol: symbol),
                                        name: "ÅTERVINNING", style: style, side: side)
                XCTAssertGreaterThanOrEqual(marked.edgeContrast(against: tile), 3,
                                            "\(symbol) blends into its tile as a \(style)")
            }
        }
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
            try write(context, to: URL(fileURLWithPath: out).appendingPathComponent("workroom-chat-marks-\(style.rawValue).png"))
        }
        // Each symbol on the tile of its own colour, the case its contour is for.
        let symbols = [("♻️", 4), ("🔥", 7), ("💧", 1), ("❤️", 8), ("🍇", 10), ("📦", 6)]
        let cell = 72
        let context = try XCTUnwrap(bitmap(width: cell * symbols.count, height: cell * 2))
        for (index, (symbol, colour)) in symbols.enumerated() {
            for (row, style) in [WorkroomChatMarkStyle.sigill, .monogram].enumerated() {
                let mark = RemoteWorkroomChatMarkDTO(key: symbol, colour: colour, shape: index, texture: index % 5, symbol: symbol)
                WorkroomChatMarkDrawing.draw(mark, name: symbol, style: style, in: context,
                                             rect: CGRect(x: index * cell + 8, y: row * cell + 8, width: 56, height: 56), flipped: false)
            }
        }
        try write(context, to: URL(fileURLWithPath: out).appendingPathComponent("workroom-chat-marks-symbols.png"))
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

        /// The contrast ratio where the glyph meets the tile, read along rays from the centre: on
        /// each, the `depth` pixels just inside the glyph's outermost one against the `depth` just
        /// beyond it. The glyph is wherever this differs from `tile`, the same mark drawn without
        /// it; the outermost pixel itself is skipped, as the one its edge is smoothed into.
        func edgeContrast(against tile: Pixels, rays: Int = 90, depth: Int = 2) -> Double {
            var inside: [Double] = []
            var outside: [Double] = []
            let centre = Double(side) / 2
            // 40 of the square's 100 units is within every shape, so the walk starts on the tile.
            let start = Int(Double(side) * 0.4)
            for ray in 0..<rays {
                let angle = Double(ray) / Double(rays) * 2 * .pi
                let walk = stride(from: start, through: 0, by: -1).map { radius in
                    Int(centre + Double(radius) * sin(angle)) * side + Int(centre + Double(radius) * cos(angle))
                }
                guard let edge = walk.firstIndex(where: { differs(at: $0, from: tile) }),
                      edge >= depth, edge + depth < walk.count else { continue }
                outside += walk[(edge - depth)..<edge].map(luminance(at:))
                inside += walk[(edge + 1)...(edge + depth)].map(luminance(at:))
            }
            let lighter = max(mean(inside), mean(outside))
            let darker = min(mean(inside), mean(outside))
            return (lighter + 0.05) / (darker + 0.05)
        }

        private func differs(at pixel: Int, from other: Pixels) -> Bool {
            (0..<3).contains { abs(Int(bytes[pixel * 4 + $0]) - Int(other.bytes[pixel * 4 + $0])) > 40 }
        }

        private func luminance(at pixel: Int) -> Double {
            func linear(_ byte: UInt8) -> Double {
                let value = Double(byte) / 255
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            let offset = pixel * 4
            return 0.2126 * linear(bytes[offset]) + 0.7152 * linear(bytes[offset + 1]) + 0.0722 * linear(bytes[offset + 2])
        }

        private func mean(_ values: [Double]) -> Double {
            values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
        }
    }

    private func render(_ mark: RemoteWorkroomChatMarkDTO, name: String, style: WorkroomChatMarkStyle,
                        side: Int? = nil) throws -> Pixels {
        let side = side ?? self.side
        let context = try XCTUnwrap(bitmap(width: side, height: side))
        WorkroomChatMarkDrawing.draw(mark, name: name, style: style, in: context,
                                     rect: CGRect(x: 0, y: 0, width: side, height: side), flipped: false)
        let data = try XCTUnwrap(context.data)
        let bytes = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: side * side * 4))
        return Pixels(bytes: bytes, side: side)
    }

    private func write(_ context: CGContext, to url: URL) throws {
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private func bitmap(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
}
#endif
