import XCTest
@testable import Threading

/// Questions asked in a row reach a person's phone as one notice, not one each.
final class WorkroomNoticeBurstsTests: XCTestCase {
    func testTheFirstIsToldAtOnceAndTheRestAreHeldForOneSummary() {
        var bursts = WorkroomNoticeBursts<String, Int>()
        XCTAssertTrue(bursts.admit(1, for: "viktor"), "the first question is told at once")
        XCTAssertFalse(bursts.admit(2, for: "viktor"))
        XCTAssertFalse(bursts.admit(3, for: "viktor"))
        XCTAssertTrue(bursts.admit(10, for: "anna"), "another person's run is their own")

        XCTAssertEqual(bursts.flush("viktor"), [2, 3])
        // A stream keeps the window open: the next question is held, not told at once.
        XCTAssertFalse(bursts.admit(4, for: "viktor"))
        XCTAssertEqual(bursts.flush("viktor"), [4])
        // A quiet window closes, and the next question is told at once again.
        XCTAssertNil(bursts.flush("viktor"))
        XCTAssertTrue(bursts.admit(5, for: "viktor"))

        XCTAssertNil(bursts.flush("anna"), "nothing followed Anna's first question")
        XCTAssertNil(bursts.flush("nobody"))
    }
}
