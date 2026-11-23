import XCTest
@testable import Threading

/// The shared panel-list vocabulary: the geometry both panes repeat is stated once, so it is
/// asserted once — content ink on the `Spacing.inset` column, rows spanning the width minus the
/// stated insets, headings without counts.
@MainActor
final class PanelListViewTests: XCTestCase {

    private enum Fixture {
        static let width: CGFloat = 300
        static let height: CGFloat = 400
        static let rowHeight: CGFloat = 22
    }

    /// A detached fixture with a frame constrains nothing, so the host states its size the way
    /// a pane does — anchors, not frames.
    private func makeHostedList() -> (host: NSView, list: PanelListView) {
        let list = PanelListView(rowSpacing: Design.Spacing.hairline)
        let host = NSView()
        host.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(list)
        NSLayoutConstraint.activate([
            host.widthAnchor.constraint(equalToConstant: Fixture.width),
            host.heightAnchor.constraint(equalToConstant: Fixture.height),
            list.topAnchor.constraint(equalTo: host.topAnchor),
            list.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: host.bottomAnchor)
        ])
        return (host, list)
    }

    func testARowSpansTheWidthMinusTheStatedInsets() throws {
        let (host, list) = makeHostedList()

        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: Fixture.rowHeight).isActive = true
        list.addRow(row)
        host.layoutSubtreeIfNeeded()

        XCTAssertEqual(row.frame.width, Fixture.width - 2 * Design.Spacing.inset)
        XCTAssertEqual(row.frame.origin.x, Design.Spacing.inset)
    }

    /// The heading's ink sits on the same column as the rows — the misaligned edges this
    /// component exists to end — and carries no count.
    func testAHeadingSitsOnTheContentColumnAndSaysOnlyItsName() throws {
        let (host, list) = makeHostedList()

        list.addSection("Processes")
        host.layoutSubtreeIfNeeded()

        let heading = try XCTUnwrap(list.rows.compactMap { $0 as? PanelListView.SectionHeading }.first)
        let label = heading.titleLabel
        // Settings' caption: the word, upper-cased the way the locale does it, and nothing else.
        XCTAssertEqual(label.stringValue, "Processes".localizedUppercase)
        XCTAssertNil(heading.asideLabel, "a heading with no aside drew one")

        // Constraints place a label by its *alignment rect* — the frame sits a couple of
        // points outside it — so the column is asserted where Auto Layout put it.
        XCTAssertEqual(
            heading.convert(label.alignmentRect(forFrame: label.frame), to: list).origin.x,
            Design.Spacing.inset,
            accuracy: 0.5
        )
    }

    /// The first heading opens the list flush; a later one takes a breath above it. The spacer
    /// is geometry rather than content, which is why the first section adds one arranged view
    /// and the second adds two.
    func testOnlyALaterSectionTakesASpacer() {
        let (_, list) = makeHostedList()

        list.addSection("Processes")
        XCTAssertEqual(list.rows.count, 1)

        list.addSection("Ports")
        XCTAssertEqual(list.rows.count, 3)
    }

    /// A section's rows go in one Settings card. A row that continues the one above it — a
    /// meter, a note — takes no hairline above it, and an undivided card, a table, takes none.
    /// The heading's aside is written in place, so a poll can say how fresh the rows are.
    func testACardDividesItsRowsExceptWhereARowContinuesTheOneAbove() throws {
        let (host, list) = makeHostedList()
        let heading = list.addSection("Usage", aside: "Updated just now")

        let first = NSView()
        let second = NSView()
        for row in [first, second] {
            row.translatesAutoresizingMaskIntoConstraints = false
            row.heightAnchor.constraint(equalToConstant: Fixture.rowHeight).isActive = true
        }
        let note = PanelListView.CardNote("Applies the next time this chat starts.")
        let card = try XCTUnwrap(list.addCard([first, note, second]))
        let table = try XCTUnwrap(list.addCard([NSView(), NSView()], divided: false))
        host.layoutSubtreeIfNeeded()

        func arranged(_ card: SettingsCard) throws -> [NSView] {
            try XCTUnwrap(card.subviews.compactMap { $0 as? NSStackView }.first).arrangedSubviews
        }
        XCTAssertEqual(try arranged(card).count, 4, "one hairline, between the note and the next row")
        XCTAssertTrue(try arranged(card)[1] === note, "the note took a hairline above it")
        XCTAssertEqual(try arranged(table).count, 2, "a table drew hairlines")

        XCTAssertEqual(heading.asideLabel?.stringValue, "Updated just now")
        heading.setAside("Updated 1 min ago")
        XCTAssertEqual(heading.asideLabel?.stringValue, "Updated 1 min ago")
        XCTAssertEqual(heading.accessibilityLabel(), "Usage, Updated 1 min ago",
                       "VoiceOver hears the heading in its own case, then the aside")
    }

    func testClearEmptiesTheList() {
        let (_, list) = makeHostedList()

        list.addSection("Processes")
        list.addNote("Nothing listening.")
        XCTAssertFalse(list.rows.isEmpty)

        list.clear()
        XCTAssertTrue(list.rows.isEmpty)
    }

    func testANoteWraps() throws {
        let (_, list) = makeHostedList()

        list.addNote("Nothing listening.")

        let label = try XCTUnwrap(list.rows.compactMap { $0 as? NSTextField }.first)
        XCTAssertEqual(label.stringValue, "Nothing listening.")
        XCTAssertEqual(label.lineBreakMode, .byWordWrapping)
        XCTAssertEqual(label.maximumNumberOfLines, 0)
    }

    /// With a mouse attached the system scroller style is legacy, and a legacy scroller that
    /// is not told to autohide stays up over a list with nothing to scroll — the full-height
    /// empty trough the Automations page shipped beside its one-line note.
    func testALegacyScrollerAppearsOnlyWhenTheRowsOverflow() throws {
        let (host, list) = makeHostedList()
        let scrollView = try XCTUnwrap(list.subviews.compactMap { $0 as? NSScrollView }.first)
        scrollView.scrollerStyle = .legacy

        list.addSection("Configured automations")
        list.addNote("Create an automation here.")
        host.layoutSubtreeIfNeeded()
        scrollView.tile()
        XCTAssertEqual(scrollView.verticalScroller?.isHidden, true)

        let overflow = Int(Fixture.height / Fixture.rowHeight) + 1
        for _ in 0..<overflow {
            let row = NSView()
            row.translatesAutoresizingMaskIntoConstraints = false
            row.heightAnchor.constraint(equalToConstant: Fixture.rowHeight).isActive = true
            list.addRow(row)
        }
        host.layoutSubtreeIfNeeded()
        scrollView.tile()
        XCTAssertEqual(scrollView.verticalScroller?.isHidden, false)
    }
}
