import XCTest
import Darwin
@testable import DeviceLogsPlugin

/// Focus is what an agent drives when it says "this is what matters" — so what it folds, what it
/// keeps, and what it costs are all worth pinning.
final class LogFocusTests: XCTestCase {
    func testStrictProcessFilterExcludesSystemMentionsAndNeighbourRows() {
        let rows = [
            DeviceLogRow(time: "", level: "Info", process: "kernel", subsystem: nil, message: "Ananke is active"),
            DeviceLogRow(time: "", level: "Info", process: "Ananke", subsystem: nil, message: "connected"),
            DeviceLogRow(time: "", level: "Info", process: "AnankeHelper", subsystem: nil, message: "connected"),
        ]
        let focus = LogFocus(process: "Ananke")
        XCTAssertEqual(LogFocusLayout.entries(rows: rows, focus: focus, showingContext: false), [.row(1)])
        XCTAssertEqual(LogFocusLayout.entries(rows: rows, focus: focus, showingContext: true), [.row(0), .row(1), .row(2)])
    }

    func testStrictLevelAndTextFiltersDoNotLeakContextOrGapRows() {
        let entries = LogFocusLayout.entries(rows: rows(100), focus: LogFocus(pattern: "failed", minimumSeverity: 3), showingContext: false)
        XCTAssertEqual(entries, [.row(0), .row(50)])
    }

    func testEachMetadataConstraintWorksWithoutATextPattern() {
        let row = DeviceLogRow(time: "", level: "Info", process: "Ananke", subsystem: "AirLab",
                               message: "connected", bundleID: "example.ananke", pid: 42, category: "Bluetooth")
        let cases: [(String, LogFocus, LogFocus)] = [
            ("process", LogFocus(process: "Ananke"), LogFocus(process: "Other")),
            ("bundle", LogFocus(bundleID: "example.ananke"), LogFocus(bundleID: "example.other")),
            ("pid", LogFocus(pid: 42), LogFocus(pid: 43)),
            ("category", LogFocus(category: "Bluetooth"), LogFocus(category: "Other")),
            ("levels", LogFocus(levels: ["info"]), LogFocus(levels: ["error"])),
            ("subsystem", LogFocus(subsystem: "AirLab"), LogFocus(subsystem: "Other")),
            ("source subsystem", LogFocus(requiredSubsystem: "AirLab"), LogFocus(requiredSubsystem: "Other")),
        ]
        for (field, matching, nonmatching) in cases {
            XCTAssertTrue(matching.isActive, field)
            XCTAssertTrue(matching.matches(row), field)
            XCTAssertFalse(nonmatching.matches(row), field)
            XCTAssertEqual(LogFocusLayout.entries(rows: [row], focus: nonmatching, showingContext: false), [], field)
        }
    }

    private func rows(_ count: Int, errorEvery: Int = 50) -> [DeviceLogRow] {
        (0..<count).map { index -> DeviceLogRow in
            let isError = index % errorEvery == 0
            return DeviceLogRow(
                time: "16:21:01.000",
                level: isError ? "Error" : "Debug",
                process: "SpringBoard",
                subsystem: nil,
                message: isError ? "failed to open socket " + String(index) : "routine " + String(index),
                timestamp: nil
            )
        }
    }

    func testNothingIsFoldedUntilSomethingIsAskedFor() {
        let entries = LogFocusLayout.entries(rows: rows(100), focus: LogFocus())
        XCTAssertEqual(entries.count, 100)
        XCTAssertEqual(entries.filter { $0.hiddenCount > 0 }.count, 0)
    }

    /// The shape the feature exists for: the matches and their surroundings stay, the long runs
    /// between them become one line each that says how much is in there.
    func testTheUninterestingRunsBecomeOneLineEach() {
        let focus = LogFocus(pattern: "failed", context: 2)
        let entries = LogFocusLayout.entries(rows: rows(200), focus: focus)

        let gaps = entries.filter { $0.hiddenCount > 0 }
        XCTAssertEqual(gaps.count, 4, "one fold between each pair of matches, and one at the end")
        // 4 matches, each keeping itself and two either side.
        XCTAssertEqual(entries.count - gaps.count, 4 * 5 - 2, "the first match has nothing before it")
        XCTAssertEqual(gaps.reduce(0) { $0 + $1.hiddenCount } + (entries.count - gaps.count), 200,
                       "every row is either shown or inside a fold — none are lost")
    }

    /// Context is the reason a fold is not a filter: the lines that explain a failure are usually
    /// the ones just before it.
    func testAMatchKeepsItsNeighbours() {
        let entries = LogFocusLayout.entries(
            rows: rows(20, errorEvery: 10),
            focus: LogFocus(pattern: "failed", context: 2)
        )
        guard case .row(let first) = entries.first else { return XCTFail("expected a row first") }
        XCTAssertEqual(first, 0, "the match at 0")
        XCTAssertTrue(entries.contains(.row(8)), "two rows before the match at 10")
        XCTAssertTrue(entries.contains(.row(12)), "two rows after it")
        XCTAssertTrue(entries.contains(.gap(3..<8)), "the run between is folded")
    }

    func testAnOpenedFoldShowsItsRowsAndTheRestStayFolded() {
        let focus = LogFocus(pattern: "failed", context: 1)
        let closed = LogFocusLayout.entries(rows: rows(120), focus: focus)
        let gap = closed.compactMap { entry -> Range<Int>? in
            if case .gap(let range) = entry { return range }
            return nil
        }.first!

        let opened = LogFocusLayout.entries(rows: rows(120), focus: focus, expanded: [gap.lowerBound])
        XCTAssertFalse(opened.contains(.gap(gap)), "the opened fold is gone")
        XCTAssertTrue(opened.contains(.row(gap.lowerBound)), "and its rows are there instead")
        XCTAssertTrue(opened.contains { $0.hiddenCount > 0 }, "the other folds stay closed")
    }

    func testLevelAloneIsEnoughToFocus() {
        let entries = LogFocusLayout.entries(
            rows: rows(100),
            focus: LogFocus(minimumSeverity: 3, context: 0)
        )
        XCTAssertEqual(entries.filter { $0.hiddenCount == 0 }.count, 2, "the two errors")
    }

    /// A context projection scans the ring on a cancellable worker. Keep that scan bounded
    /// so completed snapshots stay fresh while a device is talking.
    ///
    /// **Measured 8.9 ms in Release** for a full 50,000-row ring. Debug is normally ~30–40 ms because none of this inlines; the
    /// bound below is set for Debug, where the suite runs, and is still tight enough to catch the
    /// regression that matters. Two other spellings of the same search were tried: `lowercased()` per field cost
    /// 57 ms and `range(of:options:.caseInsensitive)` cost 158 ms, so a return to either fails
    /// here rather than quietly making focus unusable while a device is talking. Measure this
    /// synchronous scan's thread CPU time so unrelated Xcode builds cannot turn scheduler delay
    /// into an apparent algorithm regression.
    func testProjectingAFullRingRemainsBounded() {
        let full = rows(DeviceLogLimits.ringCapacity)
        let focus = LogFocus(pattern: "failed", context: 2)
        var slowest = 0.0
        for _ in 0..<5 {
            let started = threadCPUTimeNanoseconds()
            _ = LogFocusLayout.entries(rows: full, focus: focus)
            slowest = max(slowest, Double(threadCPUTimeNanoseconds() - started) / 1_000_000)
        }
        print(String(format: "FOCUS layout of %d rows: %.1f ms CPU worst of 5", full.count, slowest))
        XCTAssertLessThan(slowest, 120, "the background projection must keep up with capture")
    }

    private func threadCPUTimeNanoseconds() -> UInt64 {
        var time = timespec()
        XCTAssertEqual(clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time), 0)
        return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
    }

    func testSubsystemIsAnExactMatchAndActivatesTheFocus() {
        let focus = LogFocus(subsystem: "App")
        XCTAssertTrue(focus.isActive)
        XCTAssertTrue(focus.matches(DeviceLogRow(time: "", level: "Info", process: "Bluetooth", subsystem: "App", message: "x")))
        XCTAssertFalse(focus.matches(DeviceLogRow(time: "", level: "Info", process: "Bluetooth", subsystem: "Apple", message: "App")))
        XCTAssertFalse(focus.matches(DeviceLogRow(time: "", level: "Info", process: "Bluetooth", subsystem: nil, message: "App")))
    }
}
