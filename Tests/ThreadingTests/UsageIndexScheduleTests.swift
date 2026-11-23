import XCTest
@testable import Threading

/// When the transcript usage index is rebuilt.
///
/// A rebuild re-totals every record the index holds: nine to thirteen seconds over 365,000 records
/// on the developer machine on 2026-11-16, and every turn any agent finished forced one, eight in
/// twelve minutes. These pin the schedule that replaced it: a turn off screen only notes a change,
/// a receipt on screen gets its rebuild one at a time and spaced, and a reader of the report gets
/// one only once it is old enough to be worth it.
final class UsageIndexScheduleTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func schedule() -> UsageIndexSchedule {
        UsageIndexSchedule(spacing: 30, staleAfter: 3_600, rebuildAfterChangeAge: 300)
    }

    private func at(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    func testAReaderReusesAYoungReportEvenAfterATurn() {
        var schedule = schedule()
        _ = schedule.noteChange()
        XCTAssertFalse(schedule.needsRebuild(builtAt: start, now: at(299)))
        XCTAssertTrue(schedule.needsRebuild(builtAt: start, now: at(300)))
    }

    func testAReaderOfAnUnchangedReportWaitsForTheStaleWindow() {
        let schedule = schedule()
        XCTAssertTrue(schedule.needsRebuild(builtAt: nil, now: start), "no report is always rebuilt")
        XCTAssertFalse(schedule.needsRebuild(builtAt: start, now: at(3_599)))
        XCTAssertTrue(schedule.needsRebuild(builtAt: start, now: at(3_600)))
    }

    func testAReceiptOnScreenRebuildsAtOnceWhenNothingHasRunYet() {
        var schedule = schedule()
        let change = schedule.noteChange()
        XCTAssertFalse(schedule.isIndexed(change))
        XCTAssertEqual(schedule.request(change, now: start), .now)
    }

    func testRequestsDuringARebuildAreKeptAndServedByOneMore() {
        var schedule = schedule()
        let first = schedule.noteChange()
        XCTAssertEqual(schedule.request(first, now: start), .now)
        schedule.began()
        let second = schedule.noteChange()
        let third = schedule.noteChange()
        XCTAssertEqual(schedule.request(second, now: at(1)), .none, "never beside a running rebuild")
        XCTAssertEqual(schedule.request(third, now: at(2)), .none)

        XCTAssertEqual(schedule.finished(at: at(10)), .at(at(40)), "one more for both, spaced")
        XCTAssertTrue(schedule.isIndexed(first))
        XCTAssertFalse(schedule.isIndexed(second), "a turn noted mid-rebuild is not covered by it")
        XCTAssertEqual(schedule.followUp(now: at(39)), .at(at(40)))
        XCTAssertEqual(schedule.followUp(now: at(40)), .now)

        schedule.began()
        XCTAssertEqual(schedule.finished(at: at(50)), .none)
        XCTAssertTrue(schedule.isIndexed(third))
    }

    func testARebuildThatBeganAfterTheTurnAnswersItsReceipt() {
        var schedule = schedule()
        let change = schedule.noteChange()
        schedule.began()
        XCTAssertEqual(schedule.request(change, now: start), .none)
        XCTAssertEqual(schedule.finished(at: at(10)), .none, "the running rebuild covered the turn")
        XCTAssertTrue(schedule.isIndexed(change))
        XCTAssertEqual(schedule.request(change, now: at(11)), .none, "a covered turn asks for nothing")
    }

    func testAReceiptWaitsOutTheSpacingAfterTheLastRebuild() {
        var schedule = schedule()
        schedule.began()
        XCTAssertEqual(schedule.finished(at: start), .none)
        let change = schedule.noteChange()
        XCTAssertEqual(schedule.request(change, now: at(5)), .at(at(30)))
        XCTAssertEqual(schedule.request(change, now: at(30)), .now)
    }

    /// An hour of the workload the 2026-11-16 measurement came from, stepped one second at a time:
    /// a hundred agents nobody is looking at finish a turn each minute, and the one on screen
    /// finishes a turn every five seconds. A rebuild takes ten seconds. Turned into rebuilds one
    /// for one, the hundred alone would keep the index rebuilding back to back; now they cost
    /// none, and the receipt on screen is never more than one spaced rebuild behind.
    func testTurnsOffScreenCostNothingAndTurnsOnScreenAreBounded() {
        var schedule = schedule()
        let duration: TimeInterval = 10
        var runningUntil: TimeInterval?
        var dueAt: TimeInterval?
        var rebuilds = 0
        var lastOnScreenTurn: (change: UInt64, at: TimeInterval)?
        var longestWait: TimeInterval = 0

        func handle(_ followUp: UsageIndexSchedule.FollowUp, at second: TimeInterval) {
            switch followUp {
            case .none:
                dueAt = nil
            case .now:
                dueAt = nil
                schedule.began()
                runningUntil = second + duration
                rebuilds += 1
            case let .at(date):
                dueAt = date.timeIntervalSince(start)
            }
        }

        for tick in 0..<3_600 {
            let second = TimeInterval(tick)
            if let until = runningUntil, second >= until {
                runningUntil = nil
                handle(schedule.finished(at: at(second)), at: second)
            }
            if runningUntil == nil, let due = dueAt, second >= due {
                handle(schedule.followUp(now: at(second)), at: second)
            }
            for agent in 0..<100 where (tick + agent) % 60 == 0 {
                _ = schedule.noteChange()
            }
            if tick % 5 == 0 {
                let change = schedule.noteChange()
                lastOnScreenTurn = (change, second)
                if runningUntil == nil {
                    handle(schedule.request(change, now: at(second)), at: second)
                } else {
                    _ = schedule.request(change, now: at(second))
                }
            }
            if let turn = lastOnScreenTurn, !schedule.isIndexed(turn.change) {
                longestWait = max(longestWait, second - turn.at)
            }
        }

        XCTAssertLessThanOrEqual(rebuilds, Int(3_600 / (30 + duration)) + 1,
                                 "one rebuild per spacing and duration at most")
        XCTAssertGreaterThan(rebuilds, 0, "the receipt on screen is kept current")
        XCTAssertLessThanOrEqual(longestWait, 30 + 2 * duration,
                                 "a turn on screen waits at most for the running rebuild and one spaced one")
    }
}
