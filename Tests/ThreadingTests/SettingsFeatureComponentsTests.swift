import AppKit
import XCTest
@testable import Threading

/// The settings kit's feature vocabulary: the status badge, the icon tile, the feature row with
/// its folding detail and facts, and the action row — the pieces a page is rebuilt from so that a
/// state is one badge, a value is one fact, and no label joins two facts with "·".
@MainActor
final class SettingsFeatureComponentsTests: XCTestCase {

    override func tearDown() {
        AppThemePalette.set(.system)
        super.tearDown()
    }

    // MARK: - Status Badge

    func testABadgeSaysItsStateInWordsAndSizesToThem() {
        let badge = ThemedStatusBadge("On", tone: .positive)
        let short = badge.intrinsicContentSize
        XCTAssertEqual(badge.accessibilityRole(), .staticText)
        XCTAssertEqual(badge.accessibilityValue() as? String, "On")
        XCTAssertEqual(short.height, ThemedStatusBadge.Layout.height)

        badge.text = "Linked to your account"
        XCTAssertGreaterThan(badge.intrinsicContentSize.width, short.width)
        let long = badge.intrinsicContentSize
        badge.tone = .neutral
        XCTAssertEqual(badge.intrinsicContentSize, long, "a tone is colour, never a different size")
    }

    func testABadgeTakesItsToneFromTheLiveTheme() throws {
        func dot(under theme: AppTheme) throws -> NSColor {
            AppThemePalette.set(theme)
            let badge = ThemedStatusBadge("Reachable", tone: .positive)
            badge.frame = NSRect(origin: .zero, size: badge.intrinsicContentSize)
            let rep = try XCTUnwrap(badge.bitmapImageRepForCachingDisplay(in: badge.bounds))
            badge.cacheDisplay(in: badge.bounds, to: rep)
            let x = Int(ThemedStatusBadge.Layout.horizontalPadding + ThemedStatusBadge.Layout.dotDiameter / 2)
            return try XCTUnwrap(rep.colorAt(x: x, y: Int(badge.bounds.midY))?.usingColorSpace(.sRGB))
        }
        let system = try dot(under: .system)
        let cyberpunk = try dot(under: AppThemeStyles.cyberpunk)
        let distance = abs(system.redComponent - cyberpunk.redComponent)
            + abs(system.greenComponent - cyberpunk.greenComponent)
            + abs(system.blueComponent - cyberpunk.blueComponent)
        XCTAssertGreaterThan(distance, 0.05, "the positive dot follows the theme's own status hue")
    }

    func testIncreaseContrastStrengthensTheBadgePlate() throws {
        // Reset here, on the main actor, rather than in the nonisolated `tearDown`.
        defer { Design.Accessibility.increaseContrastOverrideForTesting = nil }
        let ink = Design.Status.positive
        Design.Accessibility.increaseContrastOverrideForTesting = false
        let quiet = try XCTUnwrap(Design.Status.badgeWash(ink).usingColorSpace(.sRGB)).alphaComponent
        Design.Accessibility.increaseContrastOverrideForTesting = true
        let strong = try XCTUnwrap(Design.Status.badgeWash(ink).usingColorSpace(.sRGB)).alphaComponent
        XCTAssertGreaterThan(strong, quiet)
    }

    // MARK: - Feature Row

    func testAFeatureRowIsOneDisclosureThatReadsItsCurrentState() throws {
        var toggled: [Bool] = []
        let badge = ThemedStatusBadge("Reachable", tone: .positive)
        let toggle = SettingsUI.toggle(isOn: true, target: self, action: #selector(noop))
        let row = SettingsUI.featureRow(symbol: "wifi", title: "This network", subtitle: "Same Wi-Fi.",
                                        badge: badge, control: toggle, isExpanded: false,
                                        localizes: false, onToggle: { toggled.append($0) })
        let disclosure = try XCTUnwrap(Self.first(ThemedDisclosureRow.self, in: row))
        XCTAssertEqual(disclosure.accessibilityLabel(), "This network, Reachable")
        badge.text = "Off"
        XCTAssertEqual(disclosure.accessibilityLabel(), "This network, Off", "never read stale")

        XCTAssertTrue(disclosure.accessibilityPerformPress())
        XCTAssertEqual(toggled, [true])
        XCTAssertFalse(toggle.isDescendant(of: disclosure), "the switch stays its own control")
        XCTAssertEqual(toggle.accessibilityLabel(), "This network")
    }

    func testAFeatureRowsDetailStartsWhereItsTitleStarts() throws {
        let host = Self.host(width: 560)
        let row = SettingsUI.featureRow(symbol: "wifi", title: "This network", subtitle: "Same Wi-Fi.",
                                        badge: ThemedStatusBadge("Reachable", tone: .positive),
                                        isExpanded: true, localizes: false, onToggle: { _ in })
        let facts = SettingsUI.facts([FactSheetView.Fact(label: "Address", value: "192.168.1.42:8760")])
        let card = SettingsCard(rows: [row, SettingsUI.featureDetail([facts])])
        Self.install(card, in: host)

        let title = try XCTUnwrap(Self.labels(in: row).first { $0.stringValue == "This network" })
        // The sheet's own edge is what the row places; inside it, labels right-align in their
        // column as on every fact sheet.
        XCTAssertEqual(Self.ink(of: facts, in: host).minX, Self.ink(of: title, in: host).minX, accuracy: 0.5,
                       "the detail starts where the row's title starts")
    }

    // MARK: - Feature

    /// A folded feature's detail is out of the tree rather than hidden in it, and comes back as it
    /// was left: its views are kept, so what a page wrote into them while folded is there at once.
    func testAFoldedFeaturesDetailLeavesTheTreeAndComesBackAsItWas() throws {
        var toggled: [Bool] = []
        let reading = NSTextField(labelWithString: "192.168.1.42:8760")
        let feature = SettingsUI.feature(symbol: "wifi", title: "This network", detail: [reading],
                                         localizes: false)
        feature.onToggle = { toggled.append($0) }
        XCTAssertFalse(feature.isExpanded)
        XCTAssertFalse(reading.isDescendant(of: feature), "a folded detail is still in the tree")

        reading.stringValue = "10.0.0.7:8760"
        XCTAssertTrue(feature.disclosure.accessibilityPerformPress())
        XCTAssertEqual(toggled, [true])
        XCTAssertTrue(reading.isDescendant(of: feature))
        XCTAssertEqual(reading.stringValue, "10.0.0.7:8760")

        feature.setExpanded(false)
        XCTAssertEqual(toggled, [true], "the page closing a feature was reported as the person's")
        XCTAssertFalse(reading.isDescendant(of: feature))
    }

    /// A feature with nothing to fold out is not a disclosure that does nothing when pressed.
    func testAFeatureWithoutDetailCannotBeOpened() {
        let feature = SettingsUI.feature(symbol: "icloud", title: "Hosted Direct", detail: [],
                                         localizes: false)
        XCTAssertNil(feature.detail)
        XCTAssertFalse(feature.disclosure.accessibilityPerformPress())
        XCTAssertFalse(feature.isExpanded)
    }

    /// The settings search opens a folded feature for a row inside it, and only for one.
    func testASearchOpensTheFeatureThatHoldsItsRow() {
        let title = "Open in a browser on your tailnet"
        let feature = SettingsUI.feature(
            symbol: "point.3.connected.trianglepath.dotted", title: "Tailscale",
            detail: [SettingsUI.subrow(
                title: title,
                control: SettingsUI.toggle(isOn: false, target: self, action: #selector(noop)),
                localizes: false
            )],
            localizes: false
        )
        let root = NSView()
        root.addSubview(feature)
        XCTAssertNil(SettingsRowAnchor.find(title: title, in: root))
        XCTAssertNil(SettingsRowAnchor.locate(title: "Nothing here", in: root))
        XCTAssertFalse(feature.isExpanded, "a search for another row opened it")
        XCTAssertNotNil(SettingsRowAnchor.locate(title: title, in: root))
        XCTAssertTrue(feature.isExpanded)
    }

    /// The "?" and the switch sit beside the disclosure, never inside the one accessibility element
    /// it is, where neither could be reached.
    func testAFeaturesHelpAndSwitchStayTheirOwnControls() throws {
        let toggle = SettingsUI.toggle(isOn: true, target: self, action: #selector(noop))
        let feature = SettingsUI.feature(
            symbol: "wifi", title: "This network",
            help: HelpTopic(title: "This network", paragraphs: ["Same Wi-Fi."]),
            control: toggle, detail: [], localizes: false
        )
        let help = try XCTUnwrap(Self.first(HelpPopoverButton.self, in: feature))
        XCTAssertFalse(help.isDescendant(of: feature.disclosure))
        XCTAssertFalse(toggle.isDescendant(of: feature.disclosure))
        XCTAssertEqual(toggle.accessibilityLabel(), "This network")
    }

    /// A sheet whose readings change writes them in place, hides when it has nothing to say, and
    /// leaves the same facts alone.
    func testAFactSheetUpdatesInPlaceAndHidesWhenEmpty() throws {
        let sheet = SettingsUI.facts([])
        XCTAssertTrue(sheet.isHidden)
        let address = FactSheetView.Fact(label: "Address", value: "192.168.1.42:8760",
                                         identifier: "address")
        sheet.update([address])
        XCTAssertFalse(sheet.isHidden)
        let reading = try XCTUnwrap(Self.labels(in: sheet).first { $0.stringValue == address.value })
        sheet.update([address])
        XCTAssertTrue(reading.isDescendant(of: sheet), "the same facts rebuilt the sheet")
        sheet.update([])
        XCTAssertTrue(sheet.isHidden)
    }

    /// In a pane too narrow for the words, the badge, the "?" and the switch on one line, the badge
    /// drops under the words and the switch keeps the trailing edge; given room, it comes back.
    func testANarrowFeatureRowPutsItsBadgeUnderItsWords() throws {
        func layout(width: CGFloat) throws -> (badge: NSRect, title: NSRect, toggle: NSRect) {
            let host = Self.host(width: width)
            let badge = ThemedStatusBadge("Reachable", tone: .positive)
            let toggle = SettingsUI.toggle(isOn: true, target: self, action: #selector(noop))
            let feature = SettingsUI.feature(
                symbol: "wifi", title: "This network",
                subtitle: "Your phone reaches this Mac when both are on the same Wi-Fi.",
                help: HelpTopic(title: "This network", paragraphs: ["Same Wi-Fi."]),
                badge: badge, control: toggle, detail: [], localizes: false
            )
            Self.install(SettingsCard(rows: [feature]), in: host)
            host.layoutSubtreeIfNeeded()
            let title = try XCTUnwrap(Self.labels(in: feature).first { $0.stringValue == "This network" })
            return (Self.ink(of: badge, in: host), Self.ink(of: title, in: host),
                    Self.ink(of: toggle, in: host))
        }

        let wide = try layout(width: 640)
        XCTAssertGreaterThan(wide.badge.minX, wide.title.maxX, "the badge left a row with room for it")

        let narrow = try layout(width: 380)
        XCTAssertLessThan(narrow.badge.maxY, narrow.title.minY, "the badge kept squeezing the words")
        XCTAssertEqual(narrow.badge.minX, narrow.title.minX, accuracy: 0.5,
                       "the badge under the words does not start where they start")
        XCTAssertGreaterThanOrEqual(narrow.title.width, 60, "the name is still truncated to nothing")
        XCTAssertGreaterThan(narrow.toggle.minX, narrow.title.maxX, "the switch left its edge")
    }

    // MARK: - Action Row

    func testAnActionRowSetsItsWordsOnTheRowInsetAndADestructiveOneInTheNegativeInk() throws {
        let host = Self.host(width: 420)
        let plain = SettingsUI.actionRow("Prepare Rotation…", target: self, action: #selector(noop),
                                         localizes: false)
        let destructive = SettingsUI.actionRow("Reset Identity…", tone: .destructive, target: self,
                                               action: #selector(noop), localizes: false)
        Self.install(SettingsCard(rows: [plain, destructive]), in: host)

        let button = try XCTUnwrap(Self.first(ThemedButton.self, in: destructive))
        XCTAssertEqual(button.emphasis, .tertiary)
        XCTAssertEqual(button.contentTintColor, Design.Status.negative)
        XCTAssertEqual(try XCTUnwrap(Self.first(ThemedButton.self, in: plain)).contentTintColor,
                       Design.Text.label, "a standard action rests in the label's ink, not as if disabled")
        let inkX = button.convert(button.bounds, to: destructive).minX + button.opticalHorizontalInset
        XCTAssertEqual(inkX, Design.Spacing.inset, accuracy: 0.5)
    }

    // MARK: - Render

    /// The vocabulary on one card, under System light and dark and two deliberately different
    /// themes, for review.
    func testRendersTheFeatureVocabulary() throws {
        guard let out = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"], !out.isEmpty else {
            throw XCTSkip("Set THREADING_RENDER_OUT to draw the settings feature vocabulary")
        }
        let variants: [(String, AppTheme, NSAppearance.Name)] = [
            ("system-light", .system, .aqua), ("system-dark", .system, .darkAqua),
            ("cyberpunk", AppThemeStyles.cyberpunk, .darkAqua), ("win98", AppThemeStyles.win98, .aqua)
        ]
        for (name, theme, appearanceName) in variants {
            AppThemePalette.set(theme)
            let appearance = NSAppearance(named: appearanceName)
            var data: Data?
            appearance?.performAsCurrentDrawingAppearance {
                // A window and the theme's ground, as the Settings pane has: a card drawn on a
                // bare view loses its surface and, in the dark, every word on it.
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
                                      styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = appearance
                let host = Self.host(width: 560, height: 640)
                window.contentView = host
                host.appearance = appearance
                host.layer?.backgroundColor = Design.Surface.ground.cgColor
                let help = HelpTopic(title: "Ways in", paragraphs: ["Each way in is separate."])
                let card = SettingsCard(rows: [
                    SettingsUI.feature(
                        symbol: "wifi", title: "This network", subtitle: "Same Wi-Fi, or a VPN into it.",
                        help: help, badge: ThemedStatusBadge("Reachable", tone: .positive),
                        control: SettingsUI.toggle(isOn: true, target: self, action: #selector(noop)),
                        detail: [
                            SettingsUI.facts([
                                FactSheetView.Fact(label: "Address", value: "192.168.1.42:8760"),
                                FactSheetView.Fact(label: "Also", value: "10.0.0.7:8760")
                            ]),
                            SettingsUI.subrow(
                                title: "Announce on this network",
                                subtitle: "A paired iPhone finds this Mac after its address changes.",
                                help: help,
                                control: SettingsUI.toggle(isOn: true, target: self, action: #selector(noop)),
                                localizes: false
                            )
                        ],
                        isExpanded: true, localizes: false
                    ),
                    SettingsUI.feature(
                        symbol: "point.3.connected.trianglepath.dotted", title: "Tailscale",
                        subtitle: "From anywhere on your tailnet.", help: help,
                        badge: ThemedStatusBadge("Off", tone: .neutral),
                        control: SettingsUI.toggle(isOn: false, target: self, action: #selector(noop)),
                        detail: [SettingsUI.facts([FactSheetView.Fact(label: "Status", value: "Off")])],
                        localizes: false
                    ),
                    SettingsUI.feature(
                        symbol: "icloud", title: "Hosted Direct", subtitle: "Threading's service connects them.",
                        help: help, badge: ThemedStatusBadge("Needs repair", tone: .caution),
                        detail: [SettingsUI.facts([
                            FactSheetView.Fact(label: "Status", value: "Hosted access needs repair",
                                               detail: "Remove it and turn it on again.", tone: .caution)
                        ])],
                        isExpanded: true, localizes: false
                    ),
                    SettingsUI.actionRow("Prepare Rotation", target: self, action: #selector(noop), localizes: false),
                    SettingsUI.actionRow("Reset Identity…", tone: .destructive, target: self,
                                         action: #selector(noop), localizes: false)
                ])
                Self.install(card, in: host)
                AppThemeRefresh.repaint(host)
                host.layoutSubtreeIfNeeded()
                let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)
                rep.map { host.cacheDisplay(in: host.bounds, to: $0) }
                data = rep?.representation(using: .png, properties: [:])
            }
            try XCTUnwrap(data).write(to: URL(fileURLWithPath: out).appendingPathComponent("settings-features-\(name).png"))
        }
    }

    // MARK: - Fixture

    @objc private func noop() {}

    /// A pane's stand-in. Its width is stated as a split view states a pane's: a frame alone
    /// constrains nothing, and a card in it grows to whatever width its content prefers.
    private static func host(width: CGFloat, height: CGFloat = 420) -> NSView {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        host.wantsLayer = true
        host.widthAnchor.constraint(equalToConstant: width).isActive = true
        return host
    }

    private static func install(_ card: NSView, in host: NSView) {
        card.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(card)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: Design.Spacing.inset),
            card.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -Design.Spacing.inset),
            card.topAnchor.constraint(equalTo: host.topAnchor, constant: Design.Spacing.inset)
        ])
        host.layoutSubtreeIfNeeded()
    }

    private static func first<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for subview in view.subviews { if let found = first(type, in: subview) { return found } }
        return nil
    }

    /// Where a view's text actually sits: its alignment rect, which stacks and grids align by.
    private static func ink(of view: NSView, in host: NSView) -> NSRect {
        let superview = view.superview ?? view
        return superview.convert(view.alignmentRect(forFrame: view.frame), to: host)
    }

    private static func labels(in view: NSView) -> [NSTextField] {
        ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(labels(in:))
    }
}
