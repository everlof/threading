import XCTest
@testable import Threading

/// `RemoteClientStatement`: what a phone says about itself, cleaned before the Mac's log keeps it.
final class RemoteClientStatementTests: XCTestCase {
    func testAVersionAndBuildPassAsTheyAre() {
        XCTAssertEqual(RemoteClientStatement.version("1.0 (5)"), "1.0 (5)")
        XCTAssertEqual(RemoteClientStatement.version("2.1.3 (2026-11-24)"), "2.1.3 (2026-11-24)")
    }

    func testAnythingButAShortPlainStatementIsDropped() {
        XCTAssertNil(RemoteClientStatement.version(nil))
        XCTAssertNil(RemoteClientStatement.version(""))
        XCTAssertNil(RemoteClientStatement.version("1.0 (5)\nInjected: line"))
        XCTAssertNil(RemoteClientStatement.version("1.0 (5) <img>"))
        XCTAssertNil(RemoteClientStatement.version("1.0 (5) \u{00e4}"), "only ASCII reaches the log")
        XCTAssertNil(RemoteClientStatement.version(String(repeating: "9", count: 33)))
    }

    func testAReasonIsOneMachineToken() {
        XCTAssertEqual(RemoteClientStatement.reason("workroomEnded"), "workroomEnded")
        XCTAssertNil(RemoteClientStatement.reason("workroom ended"))
        XCTAssertNil(RemoteClientStatement.reason("settings;rm"))
        XCTAssertNil(RemoteClientStatement.reason(nil))
    }
}
