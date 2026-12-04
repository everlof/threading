import AppKit
import XCTest
@testable import Threading

/// `InFlightLabel`: a status word that the working spinner stands in for while its work is in
/// flight — a tool row's "running…", and the clause a tool run's fold opens for its call.
@MainActor
final class InFlightLabelTests: XCTestCase {

    override func tearDown() {
        MainActor.assumeIsolated {
            Design.Motion.reduceMotionOverrideForTesting = nil
        }
        super.tearDown()
    }

    func testTheWordGivesWayToTheSpinnerAndComesBack() throws {
        let label = InFlightLabel(role: .body, inFlightDescription: "running")
        label.text = "12 lines"
        XCTAssertNil(Self.spinner(in: label), "a label that never went in flight built a spinner")
        XCTAssertEqual(Self.word(in: label)?.isHidden, false)

        label.isInFlight = true
        let spinner = try XCTUnwrap(Self.spinner(in: label))
        XCTAssertTrue(spinner.isAnimating)
        XCTAssertEqual(Self.word(in: label)?.isHidden, true, "the word and the spinner both showed")

        label.isInFlight = false
        XCTAssertFalse(spinner.isAnimating, "the spinner kept turning at rest")
        XCTAssertEqual(Self.word(in: label)?.isHidden, false)
        XCTAssertEqual(Self.word(in: label)?.stringValue, "12 lines", "the word was lost in flight")
    }

    func testItIsAsWideAsWhatItShowsAndKeepsTheWordsLine() {
        let label = InFlightLabel(role: .body, inFlightDescription: "running")
        label.text = "1,234 lines"
        let word = label.fittingSize

        label.isInFlight = true
        let mark = label.fittingSize

        XCTAssertEqual(mark.width, StatusIndicatorDefaults.spinnerSize, accuracy: 0.5,
                       "in flight it held the hidden word's width")
        XCTAssertEqual(mark.height, word.height, accuracy: 0.5,
                       "in flight it lost the line the spinner centres on")
        XCTAssertGreaterThan(word.width, mark.width)
    }

    /// The reason it exists. A bare spinner in a baseline-aligned row has no baseline, so the
    /// stack hangs it from the line; this one reports the word's, and sits centred on the line.
    func testInABaselineAlignedRowTheSpinnerSitsOnTheLine() throws {
        let words = NSTextField(labelWithString: "Ran 3 commands")
        words.applyFont(.body, in: .conversation)
        let label = InFlightLabel(role: .body, inFlightDescription: "running")
        label.text = "running"
        label.isInFlight = true
        let row = NSStackView(views: [words, label])
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.frame = NSRect(x: 0, y: 0, width: 400, height: 40)
        row.layoutSubtreeIfNeeded()

        let spinner = try XCTUnwrap(Self.spinner(in: label))
        let mark = spinner.convert(spinner.bounds, to: row)
        let line = words.convert(words.bounds, to: row)
        XCTAssertEqual(mark.midY, line.midY, accuracy: 1, "the spinner is off the words' line")
        XCTAssertEqual(
            label.firstBaselineOffsetFromTop,
            try XCTUnwrap(Self.word(in: label)).firstBaselineOffsetFromTop,
            accuracy: 0.01,
            "it reported a baseline its word does not have"
        )
    }

    func testItIsOneAccessibilityElementReadForWhatItShows() {
        let label = InFlightLabel(role: .body, inFlightDescription: "running")
        label.text = "12 lines"
        XCTAssertTrue(label.isAccessibilityElement())
        XCTAssertEqual(label.accessibilityRole(), .staticText)
        XCTAssertEqual(label.accessibilityLabel(), "12 lines")

        label.isInFlight = true
        XCTAssertEqual(label.accessibilityRole(), .progressIndicator)
        XCTAssertEqual(label.accessibilityLabel(), "running", "it read out the hidden word")
        XCTAssertEqual(label.accessibilityChildren()?.count, 0, "its drawing was walked as more elements")
    }

    func testTheSpinnerTakesTheNewAccentOnALiveThemeSwitch() throws {
        let previous = AppThemePalette.current
        defer { AppThemePalette.set(previous) }
        // A stopped spinner hides itself and is never drawn, so it must be turning here.
        Design.Motion.reduceMotionOverrideForTesting = false
        let label = InFlightLabel(role: .body, inFlightDescription: "running")
        label.isInFlight = true
        label.frame = NSRect(x: 0, y: 0, width: 20, height: 20)
        label.layoutSubtreeIfNeeded()
        let spinner = try XCTUnwrap(Self.spinner(in: label))
        let arc = try XCTUnwrap(spinner.layer?.sublayers?.compactMap { $0 as? CAShapeLayer }.first)

        AppThemePalette.set(AppThemeStyles.cyberpunk)
        AppThemeRefresh.repaint(label)
        try Self.draw(label)
        AppThemePalette.set(AppThemeStyles.swissMinimalist)
        AppThemeRefresh.repaint(label)
        try Self.draw(label)

        XCTAssertEqual(
            arc.strokeColor.flatMap { NSColor(cgColor: $0) }?.hexString,
            AppThemeStyles.swissMinimalist.resolved(.accent).hexString,
            "the spinner kept the first theme's accent"
        )
    }

    /// A virtualized row leaves and rejoins its window as it is recycled, and Core Animation does
    /// not promise an animation survives the trip.
    func testTheSpinnerTurnsAgainWhenItsRowRejoinsAWindow() throws {
        Design.Motion.reduceMotionOverrideForTesting = false
        let label = InFlightLabel(role: .body, inFlightDescription: "running")
        label.isInFlight = true
        let spinner = try XCTUnwrap(Self.spinner(in: label))
        let arc = try XCTUnwrap(spinner.layer?.sublayers?.compactMap { $0 as? CAShapeLayer }.first)
        arc.removeAnimation(forKey: "spin")

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: 40),
            styleMask: [.borderless],
            backing: .buffered,
            defer: true
        )
        window.contentView?.addSubview(label)

        XCTAssertNotNil(arc.animation(forKey: "spin"), "the spinner rejoined a window standing still")
    }

    // MARK: - Helpers

    /// Drawn the way the indicator tests draw a spinner: `cacheDisplay` runs `draw(_:)`, which is
    /// where the arc takes its colour.
    private static func draw(_ view: NSView) throws {
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
    }

    private static func spinner(in root: NSView) -> ThemedSpinner? {
        if let spinner = root as? ThemedSpinner { return spinner }
        return root.subviews.lazy.compactMap { spinner(in: $0) }.first
    }

    private static func word(in root: NSView) -> NSTextField? {
        if let word = root as? NSTextField { return word }
        return root.subviews.lazy.compactMap { word(in: $0) }.first
    }
}
