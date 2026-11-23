import CoreGraphics
import XCTest
@testable import Threading

@MainActor
final class SystemDialogWatcherTests: XCTestCase {
    private final class Reports {
        var appeared: [[SessionID]] = []
        var dismissed: [[SessionID]] = []
    }

    private func makeWatcher(sessions: [SessionID], reports: Reports) -> SystemDialogWatcher {
        SystemDialogWatcher(
            isPromptOnScreen: { false },
            sessionsWithOpenTurns: { sessions },
            canDeliver: { true },
            reporter: .init(
                appeared: { reports.appeared.append($0) },
                dismissed: { reports.dismissed.append($0) }
            )
        )
    }

    /// A prompt drawn through its own animation flickers; it is one alert, not several.
    func testAPromptMustBeSeenTwiceToBeReportedAndMissedTwiceToBeWithdrawn() {
        let chat = SessionID()
        let reports = Reports()
        let watcher = makeWatcher(sessions: [chat], reports: reports)

        watcher.record(true)
        XCTAssertTrue(reports.appeared.isEmpty, "one look is not enough")
        watcher.record(false)
        watcher.record(true)
        XCTAssertTrue(reports.appeared.isEmpty, "the looks must agree in a row")
        watcher.record(true)
        XCTAssertEqual(reports.appeared, [[chat]])
        watcher.record(true)
        XCTAssertEqual(reports.appeared.count, 1, "still up is not a second alert")

        watcher.record(false)
        XCTAssertTrue(watcher.isReporting, "one miss does not withdraw it")
        watcher.record(false)
        XCTAssertEqual(reports.dismissed, [[chat]])
        XCTAssertFalse(watcher.isReporting)
    }

    func testNothingIsReportedWithoutAChatThatHasATurnOpen() {
        let reports = Reports()
        let watcher = makeWatcher(sessions: [], reports: reports)
        watcher.record(true)
        watcher.record(true)
        XCTAssertTrue(reports.appeared.isEmpty)
        XCTAssertFalse(watcher.isReporting)
    }

    /// Only SecurityAgent's windows are prompts, and only ones big enough to be one, drawn and on
    /// screen. Owner names need no Screen Recording grant; titles are never read.
    func testOnlyAVisibleSecurityAgentWindowOfAPromptsSizeCounts() {
        func window(owner: String, width: CGFloat = 420, height: CGFloat = 220,
                    alpha: Double = 1, onScreen: Bool = true) -> [String: Any] {
            [
                kCGWindowOwnerName as String: owner,
                kCGWindowIsOnscreen as String: onScreen,
                kCGWindowAlpha as String: alpha,
                kCGWindowBounds as String: CGRect(x: 0, y: 0, width: width, height: height)
                    .dictionaryRepresentation as Any,
            ]
        }
        XCTAssertTrue(SystemDialogWatcher.isPromptOnScreen([window(owner: "Finder"), window(owner: "SecurityAgent")]))
        XCTAssertFalse(SystemDialogWatcher.isPromptOnScreen([window(owner: "UserNotificationCenter")]))
        XCTAssertFalse(SystemDialogWatcher.isPromptOnScreen([window(owner: "SecurityAgent", width: 10, height: 10)]))
        XCTAssertFalse(SystemDialogWatcher.isPromptOnScreen([window(owner: "SecurityAgent", alpha: 0)]))
        XCTAssertFalse(SystemDialogWatcher.isPromptOnScreen([window(owner: "SecurityAgent", onScreen: false)]))
        XCTAssertFalse(SystemDialogWatcher.isPromptOnScreen([]))
    }
}
