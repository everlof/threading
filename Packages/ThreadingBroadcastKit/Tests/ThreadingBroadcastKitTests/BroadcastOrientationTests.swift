import ImageIO
import ThreadingRemoteKit
import XCTest
@testable import ThreadingBroadcastKit

/// ReplayKit's orientation tag in the wire's words, checked against what each tag means and what
/// the Mac does with each word.
final class BroadcastOrientationTests: XCTestCase {
    func testTheTagsAreImageIOsOwnValues() {
        XCTAssertEqual(BroadcastOrientation.Tag.up, CGImagePropertyOrientation.up.rawValue)
        XCTAssertEqual(BroadcastOrientation.Tag.upMirrored, CGImagePropertyOrientation.upMirrored.rawValue)
        XCTAssertEqual(BroadcastOrientation.Tag.down, CGImagePropertyOrientation.down.rawValue)
        XCTAssertEqual(BroadcastOrientation.Tag.downMirrored, CGImagePropertyOrientation.downMirrored.rawValue)
        XCTAssertEqual(BroadcastOrientation.Tag.leftMirrored, CGImagePropertyOrientation.leftMirrored.rawValue)
        XCTAssertEqual(BroadcastOrientation.Tag.right, CGImagePropertyOrientation.right.rawValue)
        XCTAssertEqual(BroadcastOrientation.Tag.rightMirrored, CGImagePropertyOrientation.rightMirrored.rawValue)
        XCTAssertEqual(BroadcastOrientation.Tag.left, CGImagePropertyOrientation.left.rawValue)
    }

    func testTheFourRotationsMapByName() {
        XCTAssertEqual(BroadcastOrientation.wire(tag: CGImagePropertyOrientation.up.rawValue), .up)
        XCTAssertEqual(BroadcastOrientation.wire(tag: CGImagePropertyOrientation.down.rawValue), .down)
        XCTAssertEqual(BroadcastOrientation.wire(tag: CGImagePropertyOrientation.right.rawValue), .right)
        XCTAssertEqual(BroadcastOrientation.wire(tag: CGImagePropertyOrientation.left.rawValue), .left)
    }

    func testNoTagOrOneThisBuildDoesNotKnowIsShownAsStored() {
        XCTAssertEqual(BroadcastOrientation.wire(tag: nil), .up)
        XCTAssertEqual(BroadcastOrientation.wire(tag: 0), .up)
        XCTAssertEqual(BroadcastOrientation.wire(tag: 9), .up)
        XCTAssertEqual(BroadcastOrientation.wire(tag: .max), .up)
    }

    /// Where the Mac's turn puts the stored picture's first row and first column, against where
    /// each tag says they belong. A rotation lands both exactly. A mirrored tag lands whichever of
    /// them belongs at the top or the bottom exactly, so the picture is the right way up, and
    /// whichever belongs at a side on the other side, so it is mirrored left to right and nothing
    /// worse.
    func testEveryTagIsTurnedTheRightWayUpAndOnlyAMirroredOneIsLeftMirrored() throws {
        for tag in UInt32(1)...8 {
            let belongs = try XCTUnwrap(Self.exifPlacement[tag])
            let lands = Self.macTurn(BroadcastOrientation.wire(tag: tag))
            let isMirrored = [2, 4, 5, 7].contains(tag)
            XCTAssertEqual(lands.firstRow, isMirrored ? belongs.firstRow.acrossTheMiddle : belongs.firstRow,
                           "tag \(tag)")
            XCTAssertEqual(lands.firstColumn, isMirrored ? belongs.firstColumn.acrossTheMiddle : belongs.firstColumn,
                           "tag \(tag)")
        }
    }

    // MARK: Helpers

    private enum Side: Equatable {
        case top, bottom, left, right

        var acrossTheMiddle: Side {
            switch self {
            case .left: return .right
            case .right: return .left
            case .top, .bottom: return self
            }
        }
    }

    /// Where EXIF says the stored first row and first column are seen, by tag.
    private static let exifPlacement: [UInt32: (firstRow: Side, firstColumn: Side)] = [
        1: (.top, .left), 2: (.top, .right), 3: (.bottom, .right), 4: (.bottom, .left),
        5: (.left, .top), 6: (.right, .top), 7: (.right, .bottom), 8: (.left, .bottom),
    ]

    /// Where the Mac's decoder puts them: `up` as stored, `down` turned 180°, `right` turned 90°
    /// clockwise and `left` 90° counter-clockwise (`PhoneBroadcastDecoder.turnedUpright`).
    private static func macTurn(_ orientation: RemoteBroadcastOrientation) -> (firstRow: Side, firstColumn: Side) {
        switch orientation {
        case .up, .unknown: return (.top, .left)
        case .down: return (.bottom, .right)
        case .right: return (.right, .top)
        case .left: return (.left, .bottom)
        }
    }
}
