#if canImport(CoreGraphics) && canImport(CoreText)
import CoreGraphics
import CoreText
import Foundation

/// How a chat's mark is drawn on this device: each person's own choice, on the Mac and on the
/// phone. The mark itself — its colour, shape and texture — is the Mac's, the same everywhere.
public enum WorkroomChatMarkStyle: String, CaseIterable, Sendable {
    /// Shape, colour, texture and the chat's initial, or its agent's symbol. Told apart by its
    /// shape even at 20 points, and read by its letter.
    case sigill
    /// The initial on a coloured tile.
    case monogram
    /// A small composition of shapes in the chat's colours, with no letter.
    case bauhaus

    public static let `default`: WorkroomChatMarkStyle = .sigill
}

/// A chat's mark, drawn from the indices the Mac chose (`RemoteWorkroomChatMarkDTO`), in pure
/// Core Graphics so the Mac's pane and the phone draw the same pixels and each only wraps them in
/// its own image. The geometry is a 100-unit square with y down, as the mockup's SVG was.
///
/// The colours are content, like a project's generated tile: they identify a chat, so they do
/// not follow the theme. Each is dark enough for white ink at the size a letter is drawn.
public enum WorkroomChatMarkDrawing {
    /// The light and dark ends of each colour's gradient, as 0xRRGGBB.
    public static let palette: [(light: UInt32, dark: UInt32)] = [
        (0x4F46E5, 0x3730A3), (0x2563EB, 0x1E40AF), (0x0891B2, 0x155E75), (0x0D9488, 0x115E59),
        (0x16A34A, 0x166534), (0x65A30D, 0x3F6212), (0xD97706, 0x92400E), (0xEA580C, 0x9A3412),
        (0xDC2626, 0x991B1B), (0xDB2777, 0x9D174D), (0x9333EA, 0x6B21A8), (0x475569, 0x1E293B)
    ]
    public static let shapeCount = 6
    public static let textureCount = 5

    /// Draws the mark into `rect`. `flipped` says the context's y axis already points down, as a
    /// UIKit or SwiftUI context's does; an AppKit image context's points up.
    public static func draw(_ mark: RemoteWorkroomChatMarkDTO, name: String, style: WorkroomChatMarkStyle,
                            in context: CGContext, rect: CGRect, flipped: Bool) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: rect.minX, y: flipped ? rect.minY : rect.maxY)
        context.scaleBy(x: rect.width / 100, y: (flipped ? 1 : -1) * rect.height / 100)
        let colour = palette[wrapped(mark.colour, palette.count)]
        switch style {
        case .monogram:
            fill(shape(1), light: colour.light, dark: colour.dark, in: context)
            glyph(mark.symbol ?? initial(of: name), isSymbol: mark.symbol != nil, in: context)
        case .sigill:
            let outline = shape(wrapped(mark.shape, shapeCount))
            fill(outline, light: colour.light, dark: colour.dark, in: context)
            context.saveGState()
            context.addPath(outline)
            context.clip()
            texture(wrapped(mark.texture, textureCount), in: context)
            context.restoreGState()
            glyph(mark.symbol ?? initial(of: name), isSymbol: mark.symbol != nil, in: context)
        case .bauhaus:
            bauhaus(mark, in: context)
        }
    }

    /// The first character of the chat's name, as a capital; "?" for a name with none.
    public static func initial(of name: String) -> String {
        guard let first = name.trimmingCharacters(in: .whitespacesAndNewlines).first else { return "?" }
        return String(first).uppercased()
    }

    // MARK: - Shapes

    /// The six outlines: circle, rounded square, hexagon, seal, leaf and drop.
    static func shape(_ index: Int) -> CGPath {
        switch index {
        case 0: return CGPath(ellipseIn: CGRect(x: 2, y: 2, width: 96, height: 96), transform: nil)
        case 1: return roundedSquare(corners: (30, 30, 30, 30))
        case 2: return roundedPolygon(sides: 6, radius: 50, rotation: -90, corner: 13)
        case 3: return scallop(lobes: 9, radius: 45, depth: 3.4)
        case 4: return roundedSquare(corners: (6, 42, 6, 42))
        default: return roundedSquare(corners: (42, 42, 42, 6))
        }
    }

    /// A square inset by two units with its own radius at each corner: top left, top right,
    /// bottom right, bottom left.
    private static func roundedSquare(corners: (CGFloat, CGFloat, CGFloat, CGFloat)) -> CGPath {
        let (topLeft, topRight, bottomRight, bottomLeft) = corners
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 2 + topLeft, y: 2))
        path.addArc(tangent1End: CGPoint(x: 98, y: 2), tangent2End: CGPoint(x: 98, y: 98), radius: topRight)
        path.addArc(tangent1End: CGPoint(x: 98, y: 98), tangent2End: CGPoint(x: 2, y: 98), radius: bottomRight)
        path.addArc(tangent1End: CGPoint(x: 2, y: 98), tangent2End: CGPoint(x: 2, y: 2), radius: bottomLeft)
        path.addArc(tangent1End: CGPoint(x: 2, y: 2), tangent2End: CGPoint(x: 98, y: 2), radius: topLeft)
        path.closeSubpath()
        return path
    }

    private static func roundedPolygon(sides: Int, radius: CGFloat, rotation: CGFloat, corner: CGFloat) -> CGPath {
        let points = (0..<sides).map { index -> CGPoint in
            let angle = (rotation + CGFloat(index) * 360 / CGFloat(sides)) * .pi / 180
            return CGPoint(x: 50 + radius * cos(angle), y: 50 + radius * sin(angle))
        }
        let path = CGMutablePath()
        for (index, point) in points.enumerated() {
            let previous = points[(index + sides - 1) % sides]
            let next = points[(index + 1) % sides]
            let toPrevious = unit(from: point, to: previous)
            let toNext = unit(from: point, to: next)
            let start = CGPoint(x: point.x + toPrevious.x * corner, y: point.y + toPrevious.y * corner)
            let end = CGPoint(x: point.x + toNext.x * corner, y: point.y + toNext.y * corner)
            if index == 0 { path.move(to: start) } else { path.addLine(to: start) }
            path.addQuadCurve(to: end, control: point)
        }
        path.closeSubpath()
        return path
    }

    private static func scallop(lobes: Int, radius: CGFloat, depth: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let samples = 180
        for index in 0...samples {
            let t = CGFloat(index) / CGFloat(samples) * 2 * .pi
            let r = radius + depth * cos(CGFloat(lobes) * t)
            let point = CGPoint(x: 50 + r * cos(t - .pi / 2), y: 50 + r * sin(t - .pi / 2))
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }

    private static func unit(from origin: CGPoint, to target: CGPoint) -> CGPoint {
        let dx = target.x - origin.x
        let dy = target.y - origin.y
        let length = max(sqrt(dx * dx + dy * dy), 0.001)
        return CGPoint(x: dx / length, y: dy / length)
    }

    // MARK: - Painting

    private static func fill(_ path: CGPath, light: UInt32, dark: UInt32, in context: CGContext) {
        context.saveGState()
        context.addPath(path)
        context.clip()
        let colours = [color(light), color(dark)] as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colours,
                                     locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 100, y: 100), options: [])
        }
        context.restoreGState()
    }

    /// The five textures, in white at a low alpha over the colour: none, a ring, dots, stripes,
    /// and a disc in the corner.
    private static func texture(_ index: Int, in context: CGContext) {
        switch index {
        case 1:
            context.setStrokeColor(white(0.22))
            context.setLineWidth(7)
            context.strokeEllipse(in: CGRect(x: 19, y: 19, width: 62, height: 62))
        case 2:
            context.setFillColor(white(0.17))
            for row in 0..<5 {
                for column in 0..<5 {
                    let center = CGPoint(x: 10 + CGFloat(column) * 20, y: 10 + CGFloat(row) * 20)
                    context.fillEllipse(in: CGRect(x: center.x - 3.2, y: center.y - 3.2, width: 6.4, height: 6.4))
                }
            }
        case 3:
            context.saveGState()
            context.translateBy(x: 50, y: 50)
            context.rotate(by: 35 * .pi / 180)
            context.translateBy(x: -50, y: -50)
            context.setFillColor(white(0.11))
            for index in -4..<9 {
                context.fill(CGRect(x: CGFloat(index) * 16, y: -30, width: 7, height: 160))
            }
            context.restoreGState()
        case 4:
            context.setFillColor(white(0.15))
            context.fillEllipse(in: CGRect(x: 44, y: 44, width: 100, height: 100))
        default:
            break
        }
    }

    /// The initial, or the agent's symbol, centred on its own ink rather than its line box.
    ///
    /// A symbol is an emoji in its own colours, and they are often its tile's: ♻️ on a green tile
    /// read as one blur. So a symbol stands on a white contour — the white ink the palette was
    /// chosen for, drawn round the picture instead of as it — and the contour casts the letter's
    /// shadow.
    private static func glyph(_ text: String, isSymbol: Bool, in context: CGContext) {
        let size: CGFloat = isSymbol ? 52 : 46
        let base = CTFontCreateUIFontForLanguage(.system, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let font = isSymbol ? base : (CTFontCreateCopyWithSymbolicTraits(base, size, nil, .traitBold, .traitBold) ?? base)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color(0xFFFFFF)
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        context.textMatrix = .identity
        let ink = CTLineGetImageBounds(line, context)
        guard !ink.isNull, ink.width > 0 else { return }
        context.saveGState()
        // The geometry's y points down, and Core Text draws with y up.
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let position = CGPoint(x: 50 - ink.midX, y: 50 + ink.midY)
        context.setShadow(offset: .zero, blur: 2, color: CGColor(gray: 0, alpha: 0.18))
        if isSymbol {
            contour(line, at: position, in: context)
            context.setShadow(offset: .zero, blur: 0, color: nil)
        }
        context.textPosition = position
        CTLineDraw(line, context)
        context.restoreGState()
    }

    /// How far the contour reaches past the symbol's own edge, in the square's units.
    private static let contourWidth: CGFloat = 2.5
    /// The rings the symbol is stamped on to draw its contour, as fractions of its width: the
    /// outer one dense enough to stay round at the largest mark, the inner two so a thin stroke
    /// leaves no gap between itself and the outer ring.
    private static let contourRings: [(reach: CGFloat, stamps: Int)] = [(1, 24), (2.0 / 3, 16), (1.0 / 3, 8)]

    /// The symbol's outline grown by `contourWidth`, in white: the line stamped round its place,
    /// then all that was stamped painted white, in one layer so its shadow falls once.
    private static func contour(_ line: CTLine, at position: CGPoint, in context: CGContext) {
        let square = CGRect(x: 0, y: 0, width: 100, height: 100)
        context.beginTransparencyLayer(in: square, auxiliaryInfo: nil)
        for ring in contourRings {
            let reach = contourWidth * ring.reach
            for stamp in 0..<ring.stamps {
                let angle = CGFloat(stamp) / CGFloat(ring.stamps) * 2 * .pi
                context.textPosition = CGPoint(x: position.x + reach * cos(angle), y: position.y + reach * sin(angle))
                CTLineDraw(line, context)
            }
        }
        context.saveGState()
        context.setBlendMode(.sourceIn)
        context.setFillColor(color(0xFFFFFF))
        context.fill(square)
        context.restoreGState()
        context.endTransparencyLayer()
    }

    /// No letter: a circle, a bar and a dot in the chat's colour and two others it picks from.
    private static func bauhaus(_ mark: RemoteWorkroomChatMarkDTO, in context: CGContext) {
        let count = palette.count
        let colour = wrapped(mark.colour, count)
        let second = (colour + 3 + wrapped(mark.shape, shapeCount)) % count
        let third = (second + 3 + wrapped(mark.texture, textureCount)) % count
        let outline = shape(1)
        context.saveGState()
        context.addPath(outline)
        context.clip()
        context.setFillColor(color(palette[colour].dark))
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        let corners = [CGPoint(x: 26, y: 26), CGPoint(x: 74, y: 26), CGPoint(x: 74, y: 74), CGPoint(x: 26, y: 74)]
        let center = corners[wrapped(mark.shape, corners.count)]
        let radius = 28 + CGFloat(wrapped(mark.texture, textureCount)) * 3
        context.setFillColor(color(palette[second].light))
        context.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        context.saveGState()
        context.translateBy(x: 50, y: 50)
        context.rotate(by: CGFloat([0, 45, 90, 135][(colour + mark.texture) & 3]) * .pi / 180)
        context.translateBy(x: -50, y: -50)
        context.setFillColor(color(palette[third].light, alpha: 0.92))
        context.addPath(CGPath(roundedRect: CGRect(x: 6, y: 41, width: 88, height: 18), cornerWidth: 2, cornerHeight: 2,
                               transform: nil))
        context.fillPath()
        context.restoreGState()
        let dots = [CGPoint(x: 30, y: 70), CGPoint(x: 70, y: 30), CGPoint(x: 50, y: 50), CGPoint(x: 72, y: 72),
                    CGPoint(x: 28, y: 28)]
        let dot = dots[wrapped(mark.colour + mark.shape, dots.count)]
        context.setFillColor(color(0xFFFFFF))
        context.fillEllipse(in: CGRect(x: dot.x - 7, y: dot.y - 7, width: 14, height: 14))
        context.restoreGState()
    }

    // MARK: - Helpers

    private static func wrapped(_ index: Int, _ count: Int) -> Int {
        ((index % count) + count) % count
    }

    private static func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    private static func white(_ alpha: CGFloat) -> CGColor {
        CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha)
    }
}
#endif
