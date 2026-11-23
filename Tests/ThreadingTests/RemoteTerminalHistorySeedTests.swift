import XCTest
import SwiftTerm
@testable import Threading

/// The history a phone that stated a replay budget is given when it joins a terminal.
///
/// It used to be the ring's raw tail, which is output drawn for whatever grid the PTY had when
/// it was written. A phone parsed it at its own, narrower grid, and Claude Code reaches every
/// run of text with an absolute column move: past the phone's right edge each move stopped at
/// the last column, so each word put its first letter there and broke onto a line of its own.
/// These drive real emulators on both sides, because the contract is what lands in a phone's
/// scrollback, not the bytes that put it there.
@MainActor
final class RemoteTerminalHistorySeedTests: XCTestCase {

    // MARK: - Constants

    private enum Fixture {
        static let macColumns = 135
        static let phoneColumns = 68
        static let budget = 128 * 1024
        /// Enough for every row any fixture here writes.
        static let cellLimit = 1_000_000
        /// A row of the course table from the report, with its third column past the phone's
        /// right edge in the Mac's layout.
        static let tableRow = "  │ 10 Åttondelar".padding(toLength: 34, withPad: " ", startingAt: 0)
            + "│ två toner per slag".padding(toLength: 34, withPad: " ", startingAt: 0)
            + "│ Per Olsson hade en bondgård".padding(toLength: 34, withPad: " ", startingAt: 0)
            + "│"
        static let lastColumnWord = "Per Olsson hade en bondgård"
    }

    // MARK: - Width

    func testAClaudeStreamDrawnForTheMacKeepsItsWordsOnANarrowerPhone() {
        let mac = makeTerminal(cols: Fixture.macColumns, rows: 6)
        let stream = Self.claudeRow(Fixture.tableRow)
            + (0..<8).map { Self.claudeRow("rad \($0) längre ner i svaret") }.joined()
        mac.feed(text: stream)

        let raw = makeTerminal(cols: Fixture.phoneColumns, rows: 6)
        raw.feed(text: stream)
        XCTAssertFalse(
            Self.allLines(of: raw).contains { $0.contains(Fixture.lastColumnWord) },
            "Precondition: raw output drawn for the Mac shreds the words past the phone's edge"
        )
        XCTAssertTrue(
            Self.rows(of: raw).contains { $0.hasPrefix("er") && $0.hasSuffix("O") },
            "Precondition: each word's first letter lands on the edge and the rest wraps"
        )

        let phone = makeTerminal(cols: Fixture.phoneColumns, rows: 6)
        phone.feed(byteArray: Array(Self.history(of: mac))[...])

        let history = Self.historyLines(of: phone)
        XCTAssertEqual(history, Self.historyLines(of: mac))
        XCTAssertTrue(
            history.contains { $0.contains(Fixture.lastColumnWord) },
            "Every word of the Mac's row reaches the phone's history whole"
        )
    }

    func testAnAutoWrappedRowTravelsAsOneLineAndKeepsTheSpaceAtItsWrap() {
        let mac = makeTerminal(cols: 20, rows: 3)
        // Column 19 is a space, so the wrap falls between two words.
        let wrapped = "0123456789012345678 tail of the same line"
        mac.feed(text: wrapped + "\r\n" + (0..<3).map { "after \($0)\r\n" }.joined())

        let phone = makeTerminal(cols: 30, rows: 3)
        phone.feed(byteArray: Array(Self.history(of: mac))[...])

        XCTAssertEqual(Self.historyLines(of: phone).first, wrapped)
        XCTAssertEqual(Self.historyLines(of: phone), Self.historyLines(of: mac))
    }

    // MARK: - Placement

    func testEveryLineReachesScrollbackAndTheScreenIsLeftBlankWhateverThePhonesHeight() {
        for (lines, phoneRows) in [(3, 10), (30, 4), (12, 12)] {
            let mac = makeTerminal(cols: 40, rows: 5)
            mac.feed(text: (0..<lines + 5).map { "line \($0)\r\n" }.joined())

            let phone = makeTerminal(cols: 40, rows: phoneRows)
            phone.feed(byteArray: Array(Self.history(of: mac))[...])

            XCTAssertEqual(
                Self.historyLines(of: phone),
                Self.historyLines(of: mac),
                "\(lines) lines into \(phoneRows) rows: none lost, none blank added"
            )
            XCTAssertTrue(
                phone.terminalStateSnapshot(origin: .liveScreen).visibleRows
                    .allSatisfy { $0.text.trimmingCharacters(in: .whitespaces).isEmpty },
                "The repaint that follows erases in place, so nothing may be left on screen"
            )
        }
    }

    func testARepaintAfterTheHistoryRestoresTheScreenAndKeepsEveryLine() {
        let mac = makeTerminal(cols: 40, rows: 5)
        mac.feed(text: (0..<20).map { "line \($0)\r\n" }.joined() + "> prompt")
        let snapshot = Self.snapshot(of: mac)

        let phone = makeTerminal(cols: 40, rows: 5)
        phone.feed(byteArray: Array(RemoteScreenSeed.history(
            of: snapshot,
            byteBudget: Fixture.budget
        ))[...])
        phone.feed(byteArray: Array(RemoteScreenSeed.repaint(of: snapshot))[...])

        XCTAssertEqual(Self.historyLines(of: phone), Self.historyLines(of: mac))
        XCTAssertEqual(
            phone.terminalStateSnapshot(origin: .liveScreen).visibleRows.map(\.text),
            mac.terminalStateSnapshot(origin: .liveScreen).visibleRows.map(\.text)
        )
    }

    func testTheHistoryReplacesWhateverThePhoneHeld() {
        let mac = makeTerminal(cols: 40, rows: 4)
        mac.feed(text: (0..<10).map { "mac \($0)\r\n" }.joined())

        let phone = makeTerminal(cols: 40, rows: 4)
        phone.feed(text: (0..<30).map { "stale \($0)\r\n" }.joined())
        phone.feed(text: "\u{1b}[?1049h\u{1b}[31mstale alternate screen")
        phone.feed(byteArray: Array(Self.history(of: mac))[...])

        let state = phone.terminalStateSnapshot(origin: .liveScreen)
        XCTAssertFalse(state.isAlternateBuffer, "Scrollback lives on the normal buffer")
        XCTAssertEqual(Self.historyLines(of: phone), Self.historyLines(of: mac))
        XCTAssertTrue(state.visibleRows.allSatisfy { $0.text.trimmingCharacters(in: .whitespaces).isEmpty })
    }

    func testAnAlternateScreenProgramSendsTheNormalBuffersHistory() {
        let mac = makeTerminal(cols: 40, rows: 4)
        mac.feed(text: (0..<10).map { "shell \($0)\r\n" }.joined())
        mac.feed(text: "\u{1b}[?1049h\u{1b}[2;1Hfull-screen program")
        let snapshot = Self.snapshot(of: mac)

        let phone = makeTerminal(cols: 40, rows: 4)
        phone.feed(byteArray: Array(RemoteScreenSeed.history(
            of: snapshot,
            byteBudget: Fixture.budget
        ))[...])
        phone.feed(byteArray: Array(RemoteScreenSeed.repaint(of: snapshot))[...])

        XCTAssertTrue(snapshot.isAlternateBuffer)
        XCTAssertEqual(Self.historyLines(of: phone), Self.historyLines(of: mac))
        XCTAssertEqual(Self.historyLines(of: phone).last, "shell 6")
        XCTAssertEqual(
            phone.terminalStateSnapshot(origin: .liveScreen).visibleRows.map(\.text),
            mac.terminalStateSnapshot(origin: .liveScreen).visibleRows.map(\.text)
        )
    }

    // MARK: - Bounds

    func testTheBudgetKeepsTheNewestWholeLines() {
        let mac = makeTerminal(cols: 40, rows: 4)
        mac.feed(text: (10..<60).map { "line \($0)\r\n" }.joined())
        let macHistory = Self.historyLines(of: mac)
        // Each "line NN" costs seven bytes and its CRLF two.
        let budget = 6 * 9 + 8

        let phone = makeTerminal(cols: 40, rows: 4)
        phone.feed(byteArray: Array(RemoteScreenSeed.history(
            of: Self.snapshot(of: mac),
            byteBudget: budget
        ))[...])

        XCTAssertEqual(Self.historyLines(of: phone), Array(macHistory.suffix(6)))
    }

    func testTheCellLimitBoundsTheCopyAndDropsAPartialLine() {
        let mac = makeTerminal(cols: 10, rows: 3)
        // Thirty columns at ten wide: three rows, two of them continuations.
        mac.feed(text: String(repeating: "x", count: 30) + "\r\n")
        mac.feed(text: (0..<4).map { "row \($0)\r\n" }.joined())

        // Every row costs the full width to read, however little of it is written.
        let limited = mac.terminalStateSnapshot(origin: .liveScreen, historyCellLimit: 4 * 10 + 9)
        XCTAssertEqual(limited.historyRows.count, 4)

        let phone = makeTerminal(cols: 40, rows: 3)
        phone.feed(byteArray: Array(RemoteScreenSeed.history(
            of: limited,
            byteBudget: Fixture.budget
        ))[...])

        XCTAssertEqual(
            Self.historyLines(of: phone),
            ["row 0", "row 1"],
            "Two continuation rows of a line whose head was not copied are not a line"
        )
    }

    func testAnEmptyHistoryStillClearsThePhone() {
        let mac = makeTerminal(cols: 40, rows: 4)
        mac.feed(text: "only the screen")

        let phone = makeTerminal(cols: 40, rows: 4)
        phone.feed(text: (0..<10).map { "stale \($0)\r\n" }.joined())
        phone.feed(byteArray: Array(Self.history(of: mac))[...])

        XCTAssertEqual(Self.historyLines(of: phone), [])
    }

    // MARK: - Attributes

    func testColoursTravelWithTheirText() throws {
        let mac = makeTerminal(cols: 40, rows: 3)
        mac.feed(text: "\u{1b}[31mred\u{1b}[0m plain\r\n" + (0..<3).map { "after \($0)\r\n" }.joined())

        let phone = makeTerminal(cols: 40, rows: 3)
        phone.feed(byteArray: Array(Self.history(of: mac))[...])

        let row = try XCTUnwrap(
            phone.terminalStateSnapshot(origin: .liveScreen, historyCellLimit: Fixture.cellLimit)
                .historyRows.first
        )
        XCTAssertEqual(row.cells[0].attribute.fg, .ansi256(code: 1))
        XCTAssertEqual(row.cells[4].attribute.fg, .defaultColor)
    }

    // MARK: - Harness

    private func makeTerminal(cols: Int, rows: Int) -> TerminalView {
        TerminalView(
            frame: .zero,
            options: TerminalOptions(cols: cols, rows: rows, scrollback: 500))
    }

    private static func snapshot(of terminal: TerminalView) -> TerminalViewStateSnapshot {
        terminal.terminalStateSnapshot(origin: .liveScreen, historyCellLimit: Fixture.cellLimit)
    }

    private static func history(of terminal: TerminalView) -> Data {
        RemoteScreenSeed.history(of: snapshot(of: terminal), byteBudget: Fixture.budget)
    }

    /// A row the way Claude Code's renderer writes one onto a cleared screen: every run of text
    /// is reached with an absolute column move (`CSI n G`) and the blanks between are skipped.
    private static func claudeRow(_ text: String) -> String {
        var out = ""
        var run = ""
        var runStart = 0
        for (column, character) in text.enumerated() {
            if character == " " {
                if !run.isEmpty {
                    out += "\u{1b}[\(runStart + 1)G" + run
                    run = ""
                }
            } else {
                if run.isEmpty {
                    runStart = column
                }
                run.append(character)
            }
        }
        if !run.isEmpty {
            out += "\u{1b}[\(runStart + 1)G" + run
        }
        return out + "\r\n"
    }

    /// Scrollback as logical lines: a row and the rows an auto-wrap continued it into, joined.
    private static func historyLines(of terminal: TerminalView) -> [String] {
        lines(of: terminal.terminalStateSnapshot(
            origin: .liveScreen,
            historyCellLimit: Fixture.cellLimit
        ).historyRows.map { ($0.isWrapped, $0.cells) })
    }

    /// Scrollback and screen together as logical lines.
    private static func allLines(of terminal: TerminalView) -> [String] {
        lines(of: allRows(of: terminal))
    }

    /// Scrollback and screen together as physical rows, for asserting on where a raw stream
    /// left each piece of its text.
    private static func rows(of terminal: TerminalView) -> [String] {
        allRows(of: terminal).map { trimmed(text(of: $0.cells)) }
    }

    private static func allRows(
        of terminal: TerminalView
    ) -> [(isWrapped: Bool, cells: [TerminalVisibleCellSnapshot])] {
        let state = terminal.terminalStateSnapshot(
            origin: .liveScreen,
            historyCellLimit: Fixture.cellLimit
        )
        return state.historyRows.map { ($0.isWrapped, $0.cells) }
            + state.visibleRows.map { ($0.isWrapped, $0.cells) }
    }

    private static func lines(
        of rows: [(isWrapped: Bool, cells: [TerminalVisibleCellSnapshot])]
    ) -> [String] {
        var lines: [String] = []
        for row in rows {
            if row.isWrapped, !lines.isEmpty {
                lines[lines.count - 1] += text(of: row.cells)
            } else {
                lines.append(text(of: row.cells))
            }
        }
        return lines.map(trimmed)
    }

    /// A blank cell holds NUL, which reads as the space it shows as.
    private static func text(of cells: [TerminalVisibleCellSnapshot]) -> String {
        String(cells.filter { $0.width > 0 }.map { cell -> Character in
            cell.character.unicodeScalars.first?.value == 0 ? " " : cell.character
        })
    }

    private static func trimmed(_ text: String) -> String {
        String(text.reversed().drop { $0 == " " }.reversed())
    }
}
