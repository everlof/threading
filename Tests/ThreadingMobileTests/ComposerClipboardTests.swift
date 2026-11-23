import SwiftUI
import ThreadingRemoteKit
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import ThreadingMobile

/// A phone's clipboard is where a copied picture already is, and it was the one door the
/// composer did not have: the pickers reach Photos and Files, and something copied out of a
/// web page or a message is in neither until it has been saved somewhere. These pin what the
/// composer takes off the pasteboard, what it refuses, and — the part that is easy to lose —
/// that the availability question never reads a value, because reading one raises the system's
/// paste prompt and a menu that prompts by being drawn teaches people to refuse it.
@MainActor
final class ComposerClipboardTests: XCTestCase {

    // MARK: - Constants

    private enum Fixture {
        static let text = "git status --short"
        static let imageEdge: CGFloat = 4
    }

    // MARK: - Properties

    private var pasteboardName: UIPasteboard.Name?

    // MARK: - Lifecycle

    override func tearDown() {
        if let pasteboardName {
            UIPasteboard.remove(withName: pasteboardName)
        }
        pasteboardName = nil
        super.tearDown()
    }

    // MARK: - Tests

    func testAnEmptyClipboardOffersNothing() {
        let clipboard = makeClipboard()

        XCTAssertFalse(clipboard.hasFiles)
        XCTAssertFalse(clipboard.hasText)
        XCTAssertFalse(clipboard.hasContent)
        XCTAssertTrue(clipboard.files().isEmpty)
        XCTAssertNil(clipboard.text())
    }

    /// Text belongs in the draft, at the insertion point, which is the text view's own paste.
    /// Offering it in the attachment strip as well would stage a file nobody asked for.
    func testTextIsContentButNotAFile() {
        let clipboard = makeClipboard { $0.string = Fixture.text }

        XCTAssertFalse(clipboard.hasFiles)
        XCTAssertTrue(clipboard.hasText)
        XCTAssertTrue(clipboard.hasContent)
        XCTAssertTrue(clipboard.files().isEmpty)
        XCTAssertEqual(clipboard.text(), Fixture.text)
    }

    func testACopiedPictureComesBackAsOneFileToStage() throws {
        let png = try pngData()
        let clipboard = makeClipboard {
            $0.items = [[UTType.png.identifier: png]]
        }

        XCTAssertTrue(clipboard.hasFiles)
        let files = clipboard.files()
        XCTAssertEqual(files.count, 1)
        let file = try XCTUnwrap(files.first)
        XCTAssertEqual(file.type, .png)
        XCTAssertEqual(file.data, png)
        XCTAssertTrue(
            file.name.hasPrefix("pasted-") && file.name.hasSuffix(".png"),
            "a pasted item carries no name, so it is given one that says where it came from"
        )
    }

    /// A copied picture is usually offered in several encodings at once. The first match wins,
    /// so it travels as the PNG it was captured as rather than being re-encoded on the way.
    func testTheBestEncodingOfAnItemWins() throws {
        let png = try pngData()
        let jpeg = try jpegData()
        let clipboard = makeClipboard {
            $0.items = [[UTType.jpeg.identifier: jpeg, UTType.png.identifier: png]]
        }

        XCTAssertEqual(clipboard.files().first?.type, .png)
        XCTAssertEqual(clipboard.files().first?.data, png)
    }

    /// The item count comes from whatever another app put there. Bounding it after the read
    /// would have copied every one of those pictures out of the pasteboard server first.
    func testMoreItemsThanOneMessageCarriesAreCappedBeforeTheyAreRead() throws {
        let png = try pngData()
        let clipboard = makeClipboard { pasteboard in
            pasteboard.items = Array(
                repeating: [UTType.png.identifier: png],
                count: ComposerClipboard.maximumItems + 3
            )
        }

        XCTAssertEqual(clipboard.files().count, ComposerClipboard.maximumItems)
    }

    func testAnItemInNoFormatAMessageCanCarryIsSkipped() {
        let clipboard = makeClipboard {
            $0.items = [["com.example.private-format": Data([0x01, 0x02])]]
        }

        XCTAssertFalse(clipboard.hasFiles)
        XCTAssertTrue(clipboard.files().isEmpty)
    }

    /// A raw terminal write is acknowledged by nothing, so an oversized paste would go into
    /// silence. Telling "there was nothing" apart from "there was too much" is the difference
    /// between a notice somebody can act on and one that reads as a bug.
    func testTextTooLargeForOneTerminalWriteIsRefusedAndSaysSo() {
        let oversized = String(repeating: "x", count: RemoteTerminalPaste.maximumBytes + 1)
        let clipboard = makeClipboard { $0.string = oversized }

        XCTAssertNil(clipboard.text())
        XCTAssertTrue(clipboard.holdsOversizedText())
    }

    func testTextInsideTheBoundIsNotReportedAsOversized() {
        let clipboard = makeClipboard { $0.string = Fixture.text }

        XCTAssertFalse(clipboard.holdsOversizedText())
    }

    // MARK: - Private Methods

    /// A pasteboard of this test's own. `UIPasteboard.general` is the person's real clipboard,
    /// and this bundle is hosted inside the app.
    private func makeClipboard(
        _ fill: (UIPasteboard) -> Void = { _ in }
    ) -> ComposerClipboard {
        let pasteboard = UIPasteboard.withUniqueName()
        pasteboardName = pasteboard.name
        fill(pasteboard)
        return ComposerClipboard(pasteboard: pasteboard)
    }

    private func pngData() throws -> Data {
        let size = CGSize(width: Fixture.imageEdge, height: Fixture.imageEdge)
        return try XCTUnwrap(UIGraphicsImageRenderer(size: size).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        })
    }

    private func jpegData() throws -> Data {
        let size = CGSize(width: Fixture.imageEdge, height: Fixture.imageEdge)
        return try XCTUnwrap(UIGraphicsImageRenderer(size: size).jpegData(
            withCompressionQuality: 1
        ) { context in
            UIColor.systemPink.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        })
    }
}

/// The composer's text view asks whether it can insert *text*, so a picture-only clipboard used
/// to leave the edit menu with no Paste in it at all — and even a Paste that appeared had
/// nothing to insert. These pin the two halves: the menu offers it, and the paste never reaches
/// the text.
@MainActor
final class ComposerTextViewPasteTests: XCTestCase {

    private enum Fixture {
        static let existingDraft = "already typed"
    }

    func testPasteIsOfferedForAClipboardHoldingOnlyFiles() {
        let textView = IntrinsicTextView()
        textView.offersFiles = { true }

        XCTAssertTrue(
            textView.canPerformAction(#selector(UIResponderStandardEditActions.paste(_:)), withSender: nil),
            "a picture has no text to insert, so the text view would have refused the action"
        )
    }

    /// The pre-session draft used to be the lone SwiftUI `TextField`, so proving the shared text
    /// view works did not prove that screen had actually adopted it. This hosts the shipping
    /// representable and pins the UIKit edit-menu surface plus its attachment interception.
    func testNewSessionDraftHostsTheNativePasteSurface() throws {
        var pastedFiles = 0
        let editor = DraftFocusHarness(
            initialDraft: Fixture.existingDraft,
            offersFiles: { true },
            pasteFiles: {
                pastedFiles += 1
                return true
            }
        )
        let host = UIHostingController(rootView: editor.frame(width: 240, height: 80))
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: .zero)
        window.frame = CGRect(x: 0, y: 0, width: 240, height: 80)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        window.layoutIfNeeded()

        let textView = try XCTUnwrap(descendants(of: IntrinsicTextView.self, in: window).first)
        XCTAssertEqual(textView.text, Fixture.existingDraft)
        XCTAssertTrue(textView.isEditable)
        XCTAssertTrue(textView.canPerformAction(
            #selector(UIResponderStandardEditActions.paste(_:)),
            withSender: nil
        ))

        textView.paste(nil)
        XCTAssertEqual(pastedFiles, 1)
        XCTAssertEqual(textView.text, Fixture.existingDraft)
    }

    /// The draft's UIKit editor reports focus through SwiftUI view state. A character changes the
    /// SwiftUI draft and therefore updates the representable while the keyboard is still up;
    /// that render must keep the editor first responder rather than treating the update as a
    /// dismissal request.
    func testNewSessionDraftKeepsFocusAcrossATypedCharacter() throws {
        let host = UIHostingController(rootView: DraftFocusHarness())
        let window = makeWindow(hosting: host, size: CGSize(width: 240, height: 120))
        defer { window.isHidden = true }

        let textView = try XCTUnwrap(descendants(of: IntrinsicTextView.self, in: window).first)
        XCTAssertTrue(textView.becomeFirstResponder())
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))

        textView.insertText("x")
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))

        XCTAssertEqual(textView.text, "x")
        XCTAssertTrue(
            textView.isFirstResponder,
            "updating the SwiftUI draft for one character must not dismiss its keyboard"
        )
    }

    func testNewSessionDraftDefersSubmissionKeyboardDismissalUntilAfterRendering() async throws {
        try await assertDraftKeyboardDismissal(isEnabled: false)
    }

    func testNewSessionDraftDefersFocusOnlyDismissalUntilAfterRendering() async throws {
        try await assertDraftKeyboardDismissal(isEnabled: true)
    }

    func testNewSessionDraftUsesLatestInputStateAcrossRapidUpdates() async {
        let input = DraftInputState()
        let editor = input.editor(isEnabled: true)
        let coordinator = editor.makeCoordinator()
        let view = IntrinsicTextView()
        view.delegate = coordinator
        let controller = UIViewController()
        controller.view.addSubview(view)
        let window = makeWindow(rootViewController: controller, size: CGSize(width: 390, height: 844))
        defer { window.isHidden = true }

        for index in 0..<1_000 {
            input.isFocused = index.isMultiple(of: 2)
            coordinator.updateInputState(for: view, editor: input.editor(isEnabled: true))
        }
        // A stale focus request must not reopen the keyboard once submission disables input,
        // even if a chooser left the focus binding set.
        input.isFocused = true
        coordinator.updateInputState(for: view, editor: input.editor(isEnabled: false))
        XCTAssertTrue(view.isEditable)
        let settled = await draftInputSettled { !view.isEditable }
        XCTAssertTrue(settled)
        XCTAssertFalse(view.isFirstResponder)
        XCTAssertTrue(input.focusPublications.isEmpty)
    }

    func testDismantlingNewSessionDraftCancelsPendingInputChanges() async throws {
        let input = DraftInputState()
        let editor = input.editor(isEnabled: false)
        let coordinator = editor.makeCoordinator()
        let view = IntrinsicTextView()
        view.delegate = coordinator
        coordinator.updateInputState(for: view, editor: editor)

        SessionDraftPromptEditor.dismantleUIView(view, coordinator: coordinator)
        try await Task.sleep(for: .milliseconds(20))

        XCTAssertTrue(view.isEditable, "a dismantled editor must not apply a queued input change")
        XCTAssertNil(view.delegate)
        XCTAssertTrue(input.focusPublications.isEmpty)
    }

    func testStartingSessionFromShippingDraftDismissesKeyboardAndOpensChat() async throws {
        let restoreAccessibility = try MobileAccessibilityTestRuntime.enableAutomation()
        defer { restoreAccessibility() }
        let suite = "DraftKeyboardSubmissionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let continuity = MobileSessionContinuityStore(defaults: defaults)
        let model = RemoteAppModel(continuity: continuity)
        model.startDemo()
        let draft = MobileSessionDraft()
        let screen = NavigationStack {
            SessionDraftView(draft: draft)
        }
        .environmentObject(model)
        .environmentObject(continuity)
        .environmentObject(MobileTerminalKeyboardStore())
        .environmentObject(RemoteNotificationManager())
        .mobileTheme(RemoteThemePalette(nil))
        let window = makeWindow(
            hosting: UIHostingController(rootView: screen),
            size: CGSize(width: 390, height: 844)
        )
        defer { window.isHidden = true }
        let textView = try XCTUnwrap(descendants(of: IntrinsicTextView.self, in: window).first)
        XCTAssertTrue(textView.becomeFirstResponder())
        textView.insertText(Fixture.existingDraft)
        let ready = await draftInputSettled {
            MobileAccessibilityTestRuntime.element(
                labelled: MobileL10n.string("Start session"), in: window
            ).map { !$0.accessibilityTraits.contains(.notEnabled) } == true
        }
        XCTAssertTrue(ready)
        XCTAssertTrue(textView.isFirstResponder)
        let start = try XCTUnwrap(MobileAccessibilityTestRuntime.element(
            labelled: MobileL10n.string("Start session"), in: window
        ))
        XCTAssertTrue(start.accessibilityActivate())

        let opened = await draftInputSettled {
            model.sessionID(for: .draft(draft)) != nil && !textView.isFirstResponder
        }
        XCTAssertTrue(opened, "Start must finish its keyboard transition and open the created chat")
    }

    private func assertDraftKeyboardDismissal(isEnabled: Bool) async throws {
        let input = DraftInputState()
        let host = UIHostingController(rootView: input.editor(isEnabled: true))
        let window = makeWindow(hosting: host, size: CGSize(width: 390, height: 844))
        defer { window.isHidden = true }
        let textView = try XCTUnwrap(descendants(of: IntrinsicTextView.self, in: window).first)
        XCTAssertTrue(textView.becomeFirstResponder())
        XCTAssertTrue(textView.isFirstResponder)

        // This is Start's state change, delivered through the shipping representable. Layout
        // must finish before UIKit dismisses the keyboard and lays out the SwiftUI host again.
        input.isFocused = false
        host.rootView = input.editor(isEnabled: isEnabled)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        XCTAssertTrue(descendants(of: IntrinsicTextView.self, in: window).first === textView)
        XCTAssertTrue(textView.isFirstResponder, "keyboard dismissal re-entered SwiftUI rendering")
        XCTAssertTrue(textView.isEditable, "editability changed inside SwiftUI rendering")

        let settled = await draftInputSettled {
            !textView.isFirstResponder && textView.isEditable == isEnabled
        }
        XCTAssertTrue(settled)
        XCTAssertFalse(input.isFocused)
        XCTAssertEqual(textView.text, Fixture.existingDraft)
    }

    private func draftInputSettled(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @MainActor
    private final class DraftInputState {
        var text = Fixture.existingDraft
        var isFocused = false
        var isOverflowing = false
        var focusPublications: [Bool] = []

        func editor(isEnabled: Bool) -> SessionDraftPromptEditor {
            SessionDraftPromptEditor(
                text: Binding(get: { self.text }, set: { self.text = $0 }),
                isFocused: Binding(get: { self.isFocused }, set: {
                    self.isFocused = $0
                    self.focusPublications.append($0)
                }),
                isOverflowing: Binding(get: { self.isOverflowing }, set: { self.isOverflowing = $0 }),
                isEnabled: isEnabled,
                theme: RemoteThemePalette(nil),
                offersFiles: { false },
                pasteFiles: { false },
                firstLineLeadingAccessoryWidth: 0,
                firstLineTrailingAccessoryWidth: 0,
                firstLineAccessoryHeight: 0,
                firstLineAccessoriesInline: true
            )
        }
    }

    func testCatchUpHeaderStaysBelowNavigationAndOpensReadingActions() throws {
        let fixture = try showCatchUp(themeID: nil, lastSeenRowID: "seen")
        defer { fixture.window.isHidden = true }
        let button = fixture.button
        XCTAssertFalse(button.isHidden)
        XCTAssertGreaterThanOrEqual(button.convert(button.bounds, to: fixture.controller.view).minY,
                                   fixture.controller.view.safeAreaInsets.top)
        XCTAssertGreaterThanOrEqual(button.bounds.height, MobileDesign.Size.minimumTapTarget)
        XCTAssertEqual(button.menu?.children.count, 3)
    }

    /// The catch-up strip spans the navigation bar's lower edge and both screen edges. A rounded
    /// theme floats it clear of all three; a square theme joins it to the bar with square corners.
    /// UIKit's dynamic corner style once rounded the flush strip under every theme, leaving notches
    /// of ground between its top corners and the bar above.
    func testCatchUpCornersNeverMeetTheBarOrTheScreenEdges() throws {
        let inset = MobileDesign.Spacing.small
        do {
            let theme = RemoteThemePalette(RemoteAppModel.demoLightTheme)
            XCTAssertTrue(theme.floatsEdgePanels)
            let fixture = try showCatchUp(themeID: "light", lastSeenRowID: "seen")
            defer { fixture.window.isHidden = true }
            let view = fixture.controller.view!
            let frame = fixture.button.convert(fixture.button.bounds, to: view)
            XCTAssertEqual(frame.minY, view.safeAreaInsets.top + inset)
            XCTAssertEqual(frame.minX, inset)
            XCTAssertEqual(frame.maxX, view.bounds.width - inset)
            XCTAssertEqual(fixture.button.configuration?.background.cornerRadius, theme.panelRadius)
        }
        do {
            let theme = RemoteThemePalette(try XCTUnwrap(RemoteAppModel.demoCatalogThemes.first {
                $0.id == "swiss-minimalist"
            }))
            XCTAssertFalse(theme.floatsEdgePanels)
            let fixture = try showCatchUp(themeID: "swiss-minimalist", lastSeenRowID: "seen")
            defer { fixture.window.isHidden = true }
            let view = fixture.controller.view!
            let frame = fixture.button.convert(fixture.button.bounds, to: view)
            XCTAssertEqual(frame.minY, view.safeAreaInsets.top)
            XCTAssertEqual(frame.minX, 0)
            XCTAssertEqual(frame.maxX, view.bounds.width)
            let image = render(fixture.window)
            let surface = try sRGBBytes(theme.uiSurface)
            for x in [frame.minX + 1, frame.maxX - 2] {
                let corner = try pixel(image, CGPoint(x: x, y: frame.minY + 2))
                for channel in 0..<3 {
                    XCTAssertEqual(Int(corner[channel]), Int(surface[channel]), accuracy: 2,
                                   "a flush strip's top corner at x=\(x) shows what lies behind it")
                }
            }
        }
        do {
            let fixture = try showCatchUp(themeID: "light", lastSeenRowID: nil)
            defer { fixture.window.isHidden = true }
            XCTAssertTrue(fixture.button.isHidden)
            XCTAssertEqual(try XCTUnwrap(fixture.button.superview).bounds.height, 0,
                           "a floating strip's margins must not outlive the strip")
        }
    }

    func testDeliveryPreviewKeepsLongMultilinePromptsOutOfThePinnedLayout() throws {
        for width in [CGFloat(320), 402] {
            let short = RemoteConversationDeliveryDTO.Message(id: "working", summary: "Run the daily review", state: .working)
            let fixture = try showCatchUp(
                themeID: nil, lastSeenRowID: nil,
                delivery: .init(canQueue: true, canSteer: true, messages: [short]),
                size: CGSize(width: width, height: 874)
            )
            defer { fixture.window.isHidden = true }
            let button = try XCTUnwrap(descendants(of: UIButton.self, in: fixture.window).first {
                $0.accessibilityIdentifier == "conversation.queued-messages"
            })
            let shortHeight = button.bounds.height
            XCTAssertGreaterThanOrEqual(shortHeight, MobileDesign.Size.minimumTapTarget)
            XCTAssertLessThan(shortHeight, 60, "the receipt is one line, not a heading over a preview")

            let long = RemoteConversationDeliveryDTO.Message(
                id: short.id, summary: "Run the daily review\n" + String(repeating: "Permissions and workspace details.\n", count: 30),
                state: .working
            )
            let messages = [long] + (1..<20).map {
                RemoteConversationDeliveryDTO.Message(id: "queued-\($0)", summary: "Next task \($0)", state: .queued)
            }
            let rows = fixture.connection.conversationStore.state.rows
            _ = fixture.connection.conversationStore.replace(with: .init(
                rows: rows, canSend: false, revision: 2,
                delivery: .init(canQueue: true, canSteer: true, messages: messages)
            ))
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            fixture.window.layoutIfNeeded()

            XCTAssertEqual(button.bounds.height, shortHeight, accuracy: 1,
                           "neither the multiline prompt nor the maximum queue may enlarge the pinned receipt")
            let labels = descendants(of: UILabel.self, in: button).filter { $0.text?.isEmpty == false }
            XCTAssertEqual(labels.count, 3)
            XCTAssertEqual(labels.first?.text, MobileL10n.string("Working on this"))
            XCTAssertEqual(labels.last?.text, MobileL10n.string("+%lld", 19))
            XCTAssertTrue(labels.allSatisfy { $0.numberOfLines == 1 && $0.text?.contains("\n") == false })
            let lineCenters = Set(labels.map { Int($0.convert($0.bounds, to: button).midY.rounded()) })
            XCTAssertEqual(lineCenters.count, 1, "state, prompt and count share one line")
            XCTAssertLessThanOrEqual(try XCTUnwrap(button.accessibilityValue).unicodeScalars.count, 170)
            XCTAssertEqual(button.accessibilityLabel, MobileL10n.string("Working on this"))
            XCTAssertTrue(button.accessibilityTraits.contains(.button))
            XCTAssertEqual(fixture.connection.conversationStore.state.delivery?.messages.first?.summary, long.summary)

            button.sendActions(for: .touchUpInside)
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            XCTAssertNotNil(fixture.controller.presentedViewController, "the compact receipt still opens the delivery sheet")
            fixture.controller.dismiss(animated: false)

            _ = fixture.connection.conversationStore.replace(with: .init(rows: rows, canSend: true, revision: 3))
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            fixture.window.layoutIfNeeded()
            XCTAssertTrue(button.isHidden)
            XCTAssertEqual(button.bounds.height, 0, accuracy: 1, "an empty receipt must return its space to the chat")
        }
    }

    func testDeliveryPreviewFollowsLiveThemeChangesWithoutReplacingItsContent() throws {
        let message = RemoteConversationDeliveryDTO.Message(id: "working", summary: "Review the changes", state: .working)
        let fixture = try showCatchUp(
            themeID: nil, lastSeenRowID: nil,
            delivery: .init(canQueue: true, canSteer: true, messages: [message])
        )
        defer { fixture.window.isHidden = true }
        let button = try XCTUnwrap(descendants(of: UIButton.self, in: fixture.window).first {
            $0.accessibilityIdentifier == "conversation.queued-messages"
        })
        let labels = descendants(of: UILabel.self, in: button).filter { $0.text?.isEmpty == false }
        // An outlined well above the composer read as a second place to type.
        XCTAssertTrue(descendants(of: MobileThemeOutlineView.self, in: button).isEmpty)
        let plate = try XCTUnwrap(descendants(of: UIStackView.self, in: button).first?.superview)
        let square = try XCTUnwrap(RemoteAppModel.demoCatalogThemes.first { $0.id == "swiss-minimalist" })
        for source in [RemoteAppModel.demoLightTheme, square, RemoteAppModel.demoSystemRemoteTheme] {
            let theme = RemoteThemePalette(source)
            let update = RemoteThemeUpdateDTO(theme: source, terminalTheme: RemoteAppModel.demoTerminalTheme)
            fixture.connection.receiveServerTextForTesting(String(decoding: try JSONEncoder().encode(update), as: UTF8.self))
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            fixture.window.layoutIfNeeded()

            XCTAssertEqual(plate.backgroundColor, .clear, "at rest the receipt stands on the composer region's ground")
            button.isHighlighted = true
            XCTAssertEqual(plate.backgroundColor, theme.uiControlResting)
            button.isHighlighted = false
            XCTAssertEqual(plate.layer.cornerRadius, theme.controlRadius)
            XCTAssertEqual(labels.first?.textColor, theme.uiAccent)
            XCTAssertEqual(labels.last?.textColor, theme.uiSecondaryLabel)
            XCTAssertEqual(descendants(of: UILabel.self, in: button).filter { $0.text?.isEmpty == false }, labels)
        }
    }

    /// A busy agent's delivery choice is the first chip on the composer's settings line. It used
    /// to be a row of accent text of its own between the receipt and the composer.
    func testBusyComposerOffersDeliveryAsItsFirstSettingsChip() throws {
        let message = RemoteConversationDeliveryDTO.Message(id: "working", summary: "Review the changes", state: .working)
        let fixture = try showCatchUp(
            themeID: nil, lastSeenRowID: nil,
            delivery: .init(canQueue: true, canSteer: true, messages: [message])
        )
        defer { fixture.window.isHidden = true }
        let chips = descendants(of: UIButton.self, in: fixture.window).filter {
            $0.accessibilityIdentifier == "conversation.delivery-mode"
        }
        XCTAssertEqual(chips.count, 1)
        let chip = try XCTUnwrap(chips.first)
        let line = try XCTUnwrap(descendants(of: MobileConversationSettingsView.self, in: fixture.window).first)
        XCTAssertTrue(chip.isDescendant(of: line))
        XCTAssertFalse(chip.isHidden)
        XCTAssertFalse(line.isHidden, "the line shows for the delivery chip even before the host sends settings")
        XCTAssertEqual(chip.accessibilityLabel, "\(MobileL10n.string("Delivery")), \(MobileL10n.string("After this task"))")
        let receipt = try XCTUnwrap(descendants(of: UIButton.self, in: fixture.window).first {
            $0.accessibilityIdentifier == "conversation.queued-messages"
        })
        XCTAssertLessThanOrEqual(receipt.convert(receipt.bounds, to: fixture.window).maxY,
                                 line.convert(line.bounds, to: fixture.window).minY)

        let rows = fixture.connection.conversationStore.state.rows
        _ = fixture.connection.conversationStore.replace(with: .init(rows: rows, canSend: true, revision: 2))
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        fixture.window.layoutIfNeeded()
        XCTAssertTrue(chip.isHidden, "a ready agent receives the message now; there is nothing to choose")
        XCTAssertTrue(line.isHidden)
    }

    func testDeliveryChipOffersBothChoicesAndRefusesSteeringItCannotDo() throws {
        let line = MobileConversationSettingsView()
        let theme = RemoteThemePalette(nil)
        line.updateDelivery(.init(mode: .queue, canSteer: false), theme: theme)
        let chip = try XCTUnwrap(descendants(of: UIButton.self, in: line).first {
            $0.accessibilityIdentifier == "conversation.delivery-mode"
        })
        let choices = try XCTUnwrap(chip.menu?.children as? [UIAction])
        XCTAssertEqual(choices.map(\.title), [MobileL10n.string("After this task"), MobileL10n.string("Send now")])
        XCTAssertEqual(choices.map(\.state), [.on, .off])
        XCTAssertTrue(choices[1].attributes.contains(.disabled))
        XCTAssertTrue(MobileButtonHaptics.isInstalled(on: chip))

        line.updateDelivery(.init(mode: .steer, canSteer: true), theme: theme)
        let steering = try XCTUnwrap(chip.menu?.children as? [UIAction])
        XCTAssertEqual(steering.map(\.state), [.off, .on])
        XCTAssertFalse(steering[1].attributes.contains(.disabled))
        XCTAssertEqual(chip.accessibilityLabel, "\(MobileL10n.string("Delivery")), \(MobileL10n.string("Send now"))")

        line.updateDelivery(nil, theme: theme)
        XCTAssertTrue(chip.isHidden)
        XCTAssertTrue(line.isHidden)
    }

    /// The system keyboard implements a held Backspace as repeated `deleteBackward()` calls on
    /// one uninterrupted editing session. The composer's render after each deletion must not
    /// reapply the same editability value and terminate that sequence after its first callback.
    func testRepeatedBackspaceKeepsOneNativeEditingSession() throws {
        let model = RemoteAppModel()
        model.startDemo()
        let controller = RemoteConversationViewController(
            connection: RemoteSessionConnection.demoConversation(),
            model: model,
            continuity: MobileSessionContinuityStore(),
            notifications: RemoteNotificationManager(),
            inheritedTheme: RemoteThemePalette(nil)
        )
        let window = makeWindow(
            rootViewController: controller,
            size: CGSize(width: 402, height: 874)
        )
        defer { window.isHidden = true }

        let textView = try XCTUnwrap(descendants(of: IntrinsicTextView.self, in: window).first)
        textView.text = "abcdefgh"
        textView.selectedRange = NSRange(location: textView.text.utf16.count, length: 0)
        XCTAssertTrue(textView.becomeFirstResponder())
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))

        for _ in 0..<4 {
            textView.deleteBackward()
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))

            XCTAssertFalse(
                textView.setEditableIfNeeded(true),
                "an unchanged availability refresh reached the native input session"
            )
            XCTAssertTrue(textView.isFirstResponder)
        }

        XCTAssertEqual(textView.text, "abcd")
    }

    /// The compact prompt shares a row with two centred controls. Its first line therefore owns
    /// equal top and bottom air inside that same compact row rather than starting at its top.
    func testNewSessionDraftCentersOneLineInTheCompactComposerRow() throws {
        let host = UIHostingController(rootView: DraftFocusHarness(
            initialDraft: "S",
            editorHeight: MobileDesign.Size.compactControl
        ))
        let window = makeWindow(hosting: host, size: CGSize(width: 240, height: 120))
        defer { window.isHidden = true }

        let textView = try XCTUnwrap(descendants(of: IntrinsicTextView.self, in: window).first)
        let font = try XCTUnwrap(textView.font)
        XCTAssertEqual(
            textView.textContainerInset.top,
            textView.textContainerInset.bottom,
            accuracy: 0.01
        )
        XCTAssertEqual(
            font.lineHeight + textView.textContainerInset.top + textView.textContainerInset.bottom,
            MobileDesign.Size.compactControl,
            accuracy: 0.5,
            "the first text line and the neighbouring controls must share one optical centre"
        )
    }

    /// SwiftUI grows the representable through intermediate heights before it reaches the native
    /// editor's fitted height. None of those transient frames is the authored scroll cap: treating
    /// one as such activates the separate action row shown in the physical empty-draft screenshot.
    func testEmptyNewSessionDraftKeepsActionsInItsCompactRow() throws {
        var overflowTransitions: [Bool] = []
        let host = UIHostingController(rootView: DraftFocusHarness(
            editorHeight: MobileDesign.Size.compactControl,
            firstLineAccessoryWidth: 42,
            onOverflowChange: { overflowTransitions.append($0) }
        ))
        let window = makeWindow(hosting: host, size: CGSize(width: 240, height: 120))
        defer { window.isHidden = true }

        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        let textView = try XCTUnwrap(descendants(of: IntrinsicTextView.self, in: window).first)
        XCTAssertFalse(textView.isScrollEnabled)
        XCTAssertFalse(
            overflowTransitions.contains(true),
            "the empty draft entered its overflow shell: \(overflowTransitions); "
                + "content=\(textView.contentSize.height) "
                + "bounds=\(textView.bounds.height) "
                + "fit=\(textView.sizeThatFits(CGSize(width: textView.bounds.width, height: .greatestFiniteMagnitude)).height) "
                + "maximum=\(textView.maximumIntrinsicHeight)"
        )
    }

    /// The first glyph does not create a second line. Its line fragment must therefore have the
    /// same measured height as the empty insertion line; otherwise typing and deleting one
    /// character repeatedly moves the entire composer and stretches its caret.
    func testFirstCharacterAndDeletionKeepTheCompactDraftHeightAndCaret() throws {
        let host = UIHostingController(rootView: DraftFocusHarness(
            editorHeight: MobileDesign.Size.compactControl,
            firstLineAccessoryWidth: 42
        ))
        let window = makeWindow(hosting: host, size: CGSize(width: 240, height: 120))
        defer { window.isHidden = true }

        let textView = try XCTUnwrap(descendants(of: IntrinsicTextView.self, in: window).first)
        let font = try XCTUnwrap(textView.font)
        let fittingHeight = {
            textView.sizeThatFits(CGSize(
                width: textView.bounds.width,
                height: .greatestFiniteMagnitude
            )).height
        }
        let emptyHeight = fittingHeight()

        textView.text = "G"
        textView.layoutManager.ensureLayout(for: textView.textContainer)
        let oneCharacterHeight = fittingHeight()
        let caretHeight = textView.caretRect(for: textView.endOfDocument).height

        textView.text = ""
        textView.layoutManager.ensureLayout(for: textView.textContainer)
        let deletedHeight = fittingHeight()

        XCTAssertEqual(
            oneCharacterHeight,
            emptyHeight,
            accuracy: 0.5,
            "one glyph changed the compact editor from \(emptyHeight) to \(oneCharacterHeight)"
        )
        XCTAssertEqual(deletedHeight, emptyHeight, accuracy: 0.5)
        XCTAssertEqual(
            caretHeight,
            font.pointSize,
            accuracy: 0.5,
            "the caret was \(caretHeight) points beside \(font.pointSize)-point text"
        )
    }

    /// The paperclip and Start control occupy the first line only. Keeping them as horizontal
    /// stack siblings narrowed every line in the screenshot even after the terminal composer had
    /// adopted TextKit exclusions.
    func testNewSessionDraftWrappedLinesReclaimBothAccessoryColumns() throws {
        // Wraps at this width, yet stays under the six-line cap: a longer draft overflows and
        // rightly sends the controls to their fixed row, which is the other placement entirely.
        let host = UIHostingController(rootView: DraftFocusHarness(
            initialDraft: "We have properly set up push certificates, but what does it take?",
            editorHeight: 120,
            firstLineAccessoryWidth: 42
        ))
        let window = makeWindow(hosting: host, size: CGSize(width: 240, height: 160))
        defer { window.isHidden = true }

        let textView = try XCTUnwrap(descendants(of: IntrinsicTextView.self, in: window).first)
        textView.layoutManager.ensureLayout(for: textView.textContainer)

        var lineRects: [CGRect] = []
        let glyphRange = textView.layoutManager.glyphRange(for: textView.textContainer)
        textView.layoutManager.enumerateLineFragments(
            forGlyphRange: glyphRange
        ) { rect, _, _, _, _ in
            lineRects.append(rect)
        }

        XCTAssertGreaterThanOrEqual(lineRects.count, 2)
        XCTAssertEqual(lineRects[0].minX, 42, accuracy: 0.5)
        XCTAssertEqual(lineRects[1].minX, 0, accuracy: 0.5)
        XCTAssertGreaterThan(
            lineRects[1].width,
            lineRects[0].width,
            "later lines must fill beneath both first-line controls"
        )
    }

    /// Exclusion paths belong to document coordinates and therefore cannot protect fixed
    /// controls after the first line scrolls away. The native editor reports the moment it owns
    /// a scroll viewport so its SwiftUI shell can move those controls into a separate row.
    func testCappedNewSessionDraftReportsOverflowToItsShell() {
        var reportedOverflow = false
        let host = UIHostingController(rootView: DraftFocusHarness(
            initialDraft: Array(repeating: "G", count: 12).joined(separator: "\n"),
            editorHeight: 120,
            firstLineAccessoryWidth: 42,
            onOverflowChange: { reportedOverflow = $0 }
        ))
        let window = makeWindow(hosting: host, size: CGSize(width: 240, height: 160))
        defer { window.isHidden = true }

        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        let textView = descendants(of: IntrinsicTextView.self, in: window).first
        let nativeScroll = textView.map { String($0.isScrollEnabled) } ?? "missing"
        XCTAssertTrue(
            reportedOverflow,
            "the shell kept its fixed controls over a document that had begun scrolling; "
                + "native scroll=\(nativeScroll) "
                + "content=\(textView?.contentSize.height ?? -1) "
                + "bounds=\(textView?.bounds.height ?? -1)"
        )
    }

    /// A draft within a line of the cap overflows with the inline controls in place and fits
    /// once they leave. Deciding their placement from whichever layout was showing made the two
    /// answers alternate on every pass — the whole paragraph visibly re-wrapped several times a
    /// second. The decision is measured against the inline footprints in both placements, so an
    /// epsilon-length draft settles in its overflow shell and stays there.
    func testEpsilonLengthDraftSettlesInItsOverflowShellInsteadOfFlickering() {
        var overflowTransitions: [Bool] = []
        let host = UIHostingController(rootView: DraftFocusHarness(
            initialDraft: Array(repeating: "G", count: 6).joined(separator: "\n"),
            editorHeight: 160,
            firstLineAccessoryWidth: 42,
            onOverflowChange: { overflowTransitions.append($0) }
        ))
        let window = makeWindow(hosting: host, size: CGSize(width: 240, height: 200))
        defer { window.isHidden = true }

        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(
            overflowTransitions,
            [true],
            "every transition past the first is one visible jump of the whole paragraph"
        )
    }

    /// The unit-level half of the settling guarantee: re-laying the editor out with the
    /// accessories moved to their fixed row must not change the answer that moved them.
    func testAccessoryPlacementDecisionIsTheSameInBothPlacements() {
        let textView = IntrinsicTextView()
        let font = UIFont.preferredFont(forTextStyle: .body)
        let inset = max(0, (MobileDesign.Size.compactControl - font.lineHeight) / 2)
        textView.font = font
        textView.textContainerInset = UIEdgeInsets(top: inset, left: 0, bottom: inset, right: 0)
        textView.textContainer.lineFragmentPadding = 0
        textView.isScrollEnabled = false
        textView.minimumIntrinsicHeight = MobileDesign.Size.compactControl
        textView.maximumIntrinsicHeight = ceil(font.lineHeight * 6 + inset * 2)
        textView.firstLineLeadingAccessoryWidth = 42
        textView.firstLineTrailingAccessoryWidth = 42
        textView.firstLineAccessoryHeight = MobileDesign.Size.compactControl
        textView.frame = CGRect(x: 0, y: 0, width: 240, height: 160)
        textView.text = Array(repeating: "G", count: 6).joined(separator: "\n")

        var reports: [Bool] = []
        textView.onFirstLineAccessoryOverflowChange = { reports.append($0) }
        textView.setNeedsLayout()
        textView.layoutIfNeeded()
        XCTAssertEqual(
            reports,
            [true],
            "six hard lines cannot keep the inline controls under a six-line cap"
        )

        textView.firstLineAccessoriesInline = false
        textView.setNeedsLayout()
        textView.layoutIfNeeded()
        XCTAssertEqual(
            reports,
            [true],
            "the placement decision followed the placement it decides"
        )

        textView.text = "G"
        textView.setNeedsLayout()
        textView.layoutIfNeeded()
        XCTAssertEqual(reports, [true, false], "a short draft takes its controls back")
    }

    func testAFilePasteIsTakenAsAnAttachmentAndNeverReachesTheText() {
        let textView = IntrinsicTextView()
        textView.text = Fixture.existingDraft
        var pastedFiles = 0
        textView.pasteFiles = {
            pastedFiles += 1
            return true
        }

        textView.paste(nil)

        XCTAssertEqual(pastedFiles, 1)
        XCTAssertEqual(
            textView.text,
            Fixture.existingDraft,
            "the draft is untouched: the file went to the strip, not into the sentence"
        )
    }

    func testAnUnclaimedPasteIsLeftToTheTextView() {
        let textView = PasteRoutingTextView()
        var asked = 0
        textView.pasteFiles = {
            asked += 1
            return false
        }

        textView.paste(nil)

        XCTAssertEqual(asked, 1, "text keeps the text view's own paste, insertion point and all")
        XCTAssertEqual(textView.textPasteCount, 1)
    }

    private final class PasteRoutingTextView: IntrinsicTextView {
        var textPasteCount = 0

        override func pasteText(_ sender: Any?) {
            textPasteCount += 1
        }
    }

    private func descendants<T: UIView>(of type: T.Type, in root: UIView) -> [T] {
        let own = (root as? T).map { [$0] } ?? []
        return own + root.subviews.flatMap { descendants(of: type, in: $0) }
    }

    private struct CatchUpFixture {
        let window: UIWindow
        let controller: RemoteConversationViewController
        let connection: RemoteSessionConnection
        let button: UIButton
    }

    /// A demo conversation with one row read and one not, under a demo catalogue theme
    /// (`nil` keeps the demo default), pushed under a navigation bar on an iPhone 17 Pro.
    private func showCatchUp(
        themeID: String?, lastSeenRowID: String?, delivery: RemoteConversationDeliveryDTO? = nil,
        size: CGSize = CGSize(width: 402, height: 874)
    ) throws -> CatchUpFixture {
        let themeKey = "THREADING_MOBILE_THEME"
        let previousTheme = ProcessInfo.processInfo.environment[themeKey]
        if let themeID { setenv(themeKey, themeID, 1) } else { unsetenv(themeKey) }
        defer {
            if let previousTheme { setenv(themeKey, previousTheme, 1) } else { unsetenv(themeKey) }
        }
        let model = RemoteAppModel()
        model.startDemo()
        let connection = RemoteSessionConnection.demoConversation()
        _ = connection.conversationStore.replace(with: .init(rows: [
            .init(id: "seen", kind: .user, text: "Check the change"),
            .init(id: "new", kind: .assistant, text: "Ready to review"),
        ], canSend: delivery == nil, delivery: delivery))
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let continuity = MobileSessionContinuityStore(defaults: defaults)
        if let lastSeenRowID {
            continuity.setConversationLastSeenRow(
                lastSeenRowID, hostID: try XCTUnwrap(model.activeHostID), sessionID: connection.session.id
            )
        }
        let controller = RemoteConversationViewController(
            connection: connection, model: model, continuity: continuity,
            notifications: RemoteNotificationManager(), inheritedTheme: RemoteThemePalette(nil)
        )
        let navigation = UINavigationController(rootViewController: controller)
        let window = makeWindow(rootViewController: navigation, size: size)
        let button = try XCTUnwrap(descendants(of: UIButton.self, in: window).first {
            $0.accessibilityIdentifier == "conversation.catch-up"
        })
        return CatchUpFixture(window: window, controller: controller, connection: connection, button: button)
    }

    private func render(_ window: UIWindow) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
    }

    private func pixel(_ image: UIImage, _ point: CGPoint) throws -> [UInt8] {
        let cropped = try XCTUnwrap(image.cgImage?.cropping(to: CGRect(origin: point, size: CGSize(width: 1, height: 1))))
        return try sRGBBytes { $0.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1)) }
    }

    private func sRGBBytes(_ color: UIColor) throws -> [UInt8] {
        try sRGBBytes { context in
            context.setFillColor(color.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
    }

    private func sRGBBytes(drawing draw: (CGContext) -> Void) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 1, height: 1,
                bitsPerComponent: 8, bytesPerRow: 4, space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            draw(context)
        }
        return bytes
    }

    private func makeWindow<Content: View>(
        hosting host: UIHostingController<Content>,
        size: CGSize
    ) -> UIWindow {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: .zero)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.makeKeyAndVisible()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        window.layoutIfNeeded()
        return window
    }

    private func makeWindow(
        rootViewController: UIViewController,
        size: CGSize
    ) -> UIWindow {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: .zero)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = rootViewController
        window.makeKeyAndVisible()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        window.layoutIfNeeded()
        return window
    }

    private struct DraftFocusHarness: View {
        @State private var draft: String
        @State private var isFocused = false
        @State private var isOverflowing = false
        let offersFiles: () -> Bool
        let pasteFiles: () -> Bool
        let editorHeight: CGFloat
        let firstLineAccessoryWidth: CGFloat
        let onOverflowChange: (Bool) -> Void

        init(
            initialDraft: String = "",
            editorHeight: CGFloat = 80,
            offersFiles: @escaping () -> Bool = { false },
            pasteFiles: @escaping () -> Bool = { false },
            firstLineAccessoryWidth: CGFloat = 0,
            onOverflowChange: @escaping (Bool) -> Void = { _ in }
        ) {
            _draft = State(initialValue: initialDraft)
            self.editorHeight = editorHeight
            self.offersFiles = offersFiles
            self.pasteFiles = pasteFiles
            self.firstLineAccessoryWidth = firstLineAccessoryWidth
            self.onOverflowChange = onOverflowChange
        }

        var body: some View {
            SessionDraftPromptEditor(
                text: $draft,
                isFocused: $isFocused,
                isOverflowing: $isOverflowing,
                isEnabled: true,
                theme: RemoteThemePalette(nil),
                offersFiles: offersFiles,
                pasteFiles: pasteFiles,
                firstLineLeadingAccessoryWidth: firstLineAccessoryWidth,
                firstLineTrailingAccessoryWidth: firstLineAccessoryWidth,
                firstLineAccessoryHeight: firstLineAccessoryWidth > 0
                    ? MobileDesign.Size.compactControl
                    : 0,
                // The shipping shell's wiring, verbatim: an overflow report releases the first
                // line's width. Mirroring it is what lets these tests catch the feedback loop.
                firstLineAccessoriesInline: !isOverflowing
            )
            .frame(width: 240, height: editorHeight)
            .onChange(of: isOverflowing) { _, value in onOverflowChange(value) }
        }
    }
}

/// The terminal's controls belong to the first line, not to two permanent columns beside the
/// whole paragraph. This pins the TextKit geometry that lets later lines reclaim that width.
@MainActor
final class TerminalLineTextLayoutTests: XCTestCase {

    func testTheEmptyTerminalComposerSendsAnAcknowledgedReturn() async throws {
        let restoreAccessibility = try MobileAccessibilityTestRuntime.enableAutomation()
        defer { restoreAccessibility() }
        let suite = "TerminalComposerEmptyTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let continuity = MobileSessionContinuityStore(defaults: defaults)
        let model = RemoteAppModel(continuity: continuity)
        model.startDemo()
        let connection = RemoteSessionConnection(
            session: RemoteSessionConnection.demoTerminal().session,
            client: RemoteClient(link: DemoExperience.link)
        )
        connection.connect()
        defer { connection.disconnect(markEnded: false) }
        let connected = await eventually { connection.phase == .connected }
        XCTAssertTrue(connected)
        XCTAssertEqual(connection.phase, .connected)

        let host = UIHostingController(rootView: TerminalLineComposer(
            connection: connection, bridge: TerminalKeyBridge(), quotes: .constant([])
        )
        .environmentObject(model)
        .environmentObject(continuity)
        .mobileTheme(RemoteThemePalette(nil)))
        let window = makeWindow(hosting: host, size: CGSize(width: 390, height: 844))
        defer { window.isHidden = true }
        let editor = try XCTUnwrap(descendants(of: TerminalLineTextView.self, in: window).first)
        XCTAssertEqual(editor.text, "")
        let send = try XCTUnwrap(MobileAccessibilityTestRuntime.element(
            labelled: MobileL10n.string("Send terminal line"), in: window
        ))
        XCTAssertFalse(send.accessibilityTraits.contains(.notEnabled))
        XCTAssertTrue(send.accessibilityActivate())

        let acknowledged = await eventually { connection.promptSubmissionFeedback != nil }
        XCTAssertTrue(acknowledged)
        let feedback = try XCTUnwrap(connection.promptSubmissionFeedback)
        XCTAssertEqual(feedback.status, .accepted)
        XCTAssertEqual(feedback.text, "")
        XCTAssertFalse(connection.isPromptSubmissionPending)
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    func testTerminalComposerRoutesImagePasteToItsAttachmentTray() throws {
        let pasteboard = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: pasteboard.name) }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        pasteboard.setData(try XCTUnwrap(image.pngData()), forPasteboardType: UTType.png.identifier)

        let suite = "TerminalComposerPasteTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let continuity = MobileSessionContinuityStore(defaults: defaults)
        let model = RemoteAppModel(continuity: continuity)
        model.startDemo()
        let connection = RemoteSessionConnection.demoTerminal()
        let hostID = try XCTUnwrap(model.activeHostID)
        let draft = "Review this screenshot"
        continuity.setDraft(draft, surface: .terminal, hostID: hostID, sessionID: connection.session.id)
        let host = UIHostingController(rootView: TerminalLineComposer(
            connection: connection,
            bridge: TerminalKeyBridge(),
            quotes: .constant([]),
            clipboard: ComposerClipboard(pasteboard: pasteboard)
        )
        .environmentObject(model)
        .environmentObject(continuity)
        .mobileTheme(RemoteThemePalette(nil)))
        let window = makeWindow(hosting: host, size: CGSize(width: 390, height: 844))
        defer { window.isHidden = true }
        let textView = try XCTUnwrap(descendants(of: TerminalLineTextView.self, in: window).first)
        XCTAssertTrue(textView.becomeFirstResponder())
        textView.selectedRange = NSRange(location: 7, length: 4)

        // Check the shipping composer's wiring before invoking paste, so a regression never
        // falls through to UIKit reading the person's real clipboard in this hosted test.
        XCTAssertTrue(textView.offersFiles(), "the terminal composer must offer image paste")
        guard textView.offersFiles() else { return }
        XCTAssertTrue(textView.canPerformAction(
            #selector(UIResponderStandardEditActions.paste(_:)), withSender: nil
        ))
        XCTAssertTrue(UIApplication.shared.sendAction(
            #selector(UIResponderStandardEditActions.paste(_:)), to: nil, from: nil, for: nil
        ))
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        window.layoutIfNeeded()

        XCTAssertEqual(textView.text, draft)
        XCTAssertEqual(textView.selectedRange, NSRange(location: 7, length: 4))
        XCTAssertTrue(textView.isFirstResponder)
        XCTAssertEqual(
            descendants(of: UIButton.self, in: window).filter {
                $0.accessibilityIdentifier == "composer.attachment.remove"
            }.count,
            1,
            "the paste command must stage exactly one attachment in the real composer"
        )

        pasteboard.string = "plain text"
        XCTAssertFalse(textView.offersFiles(), "text must remain on UIKit's native insertion path")
        XCTAssertFalse(textView.pasteFiles())
    }

    func testWrappedLinesRunUnderTheFirstLineAccessories() {
        let textView = TerminalLineTextView(frame: CGRect(x: 0, y: 0, width: 240, height: 160))
        textView.font = UIFont.preferredFont(forTextStyle: .body)
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.firstLineLeadingAccessoryWidth = MobileDesign.Size.minimumTapTarget
        textView.firstLineTrailingAccessoryWidth = MobileDesign.Size.minimumTapTarget
        textView.firstLineAccessoryHeight = MobileDesign.Size.minimumTapTarget
        textView.text = "Review the attachment spacing, then let every wrapped line use the full composer width."

        textView.setNeedsLayout()
        textView.layoutIfNeeded()
        textView.layoutManager.ensureLayout(for: textView.textContainer)

        var lineRects: [CGRect] = []
        let glyphRange = textView.layoutManager.glyphRange(for: textView.textContainer)
        textView.layoutManager.enumerateLineFragments(
            forGlyphRange: glyphRange
        ) { rect, _, _, _, _ in
            lineRects.append(rect)
        }

        XCTAssertGreaterThanOrEqual(lineRects.count, 2)
        XCTAssertEqual(
            lineRects[0].minX,
            MobileDesign.Size.minimumTapTarget,
            accuracy: 0.5,
            "only the first line flows around the paperclip"
        )
        XCTAssertEqual(
            lineRects[0].height,
            try XCTUnwrap(textView.font).lineHeight,
            accuracy: 2,
            "control clearance must not feed back into the first line's typographic height"
        )
        XCTAssertEqual(
            lineRects[1].minX,
            0,
            accuracy: 0.5,
            "the next line starts beneath the paperclip instead of keeping its empty column"
        )
        XCTAssertGreaterThan(
            lineRects[1].width,
            lineRects[0].width,
            "later lines also reclaim the send button's column"
        )
        XCTAssertGreaterThanOrEqual(
            lineRects[1].minY,
            MobileDesign.Size.minimumTapTarget,
            "the full-width line begins below both 44-point hit targets"
        )
    }

    func testTerminalEditorPastesTextAtTheSelectionAndKeepsTheDraft() throws {
        let draft = "before selected after"
        let host = UIHostingController(rootView: TerminalEditorHarness(initialDraft: draft))
        let window = makeWindow(hosting: host)
        defer { window.isHidden = true }
        let textView = try XCTUnwrap(descendants(of: TerminalLineTextView.self, in: window).first)
        XCTAssertTrue(textView.becomeFirstResponder())
        textView.selectedRange = (draft as NSString).range(of: "selected")

        // Explicit item providers exercise UIKit insertion without touching the real clipboard.
        textView.paste(itemProviders: [NSItemProvider(object: "pasted text" as NSString)])
        let inserted = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in textView.text == "before pasted text after" },
            object: nil
        )
        wait(for: [inserted], timeout: 2)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))

        XCTAssertEqual(textView.text, "before pasted text after", "the binding must retain the paste")
        XCTAssertTrue(textView.isFirstResponder)
    }

    func testTerminalEditorKeepsFocusAcrossATypedCharacter() throws {
        let host = UIHostingController(rootView: TerminalEditorHarness())
        let window = makeWindow(hosting: host)
        defer { window.isHidden = true }

        let textView = try XCTUnwrap(descendants(of: IntrinsicTextView.self, in: window).first)
        XCTAssertTrue(textView.becomeFirstResponder())
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))

        textView.insertText("x")
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))

        XCTAssertEqual(textView.text, "x")
        XCTAssertTrue(
            textView.isFirstResponder,
            "the binding update for one character must not dismiss the terminal keyboard"
        )
    }

    /// Once the editor reaches its five-line cap, the text view—not the surrounding terminal
    /// screen—owns the rest of the draft. Pin the actual UIKit scroll range: wrapping correctly
    /// around the two first-line controls is not enough if the capped view still declines pans.
    func testTerminalEditorScrollsPastItsVisibleLineCap() throws {
        let host = UIHostingController(rootView: TerminalEditorHarness(
            initialDraft: Array(repeating: "a draft line", count: 20).joined(separator: "\n")
        ))
        let window = makeWindow(hosting: host)
        defer { window.isHidden = true }

        let textView = try XCTUnwrap(descendants(of: IntrinsicTextView.self, in: window).first)
        textView.layoutIfNeeded()

        XCTAssertTrue(textView.isScrollEnabled, "the capped editor must accept its own pan")
        XCTAssertGreaterThan(
            textView.contentSize.height,
            textView.bounds.height,
            "the hidden draft lines must remain inside the text view's scrollable document"
        )

        let maximumOffset = textView.contentSize.height - textView.bounds.height
        textView.setContentOffset(CGPoint(x: 0, y: maximumOffset / 2), animated: false)
        XCTAssertGreaterThan(
            textView.contentOffset.y,
            0,
            "UIKit constrained an attempted draft scroll back to its first five lines"
        )
    }

    /// A capped paragraph used to alternate forever between two TextKit layouts after scrolling
    /// was enabled: one used the first-line exclusions and the next skipped that line entirely.
    /// The real composer then changed height on every SwiftUI layout turn, producing the visible
    /// flicker from an otherwise idle draft.
    func testCappedTerminalParagraphKeepsOneLayoutAcrossRunLoopTurns() throws {
        let draft = "Jajsijddb dbkuuyy i miss it for you for you too and thank you for being my "
            + "friend and friend and always supporting me always and always and always and always "
            + "and always and always and always and always and a"
        let host = UIHostingController(rootView: TerminalEditorHarness(
            initialDraft: draft,
            editorWidth: 370,
            editorHeight: nil
        ))
        let window = makeWindow(hosting: host, size: CGSize(width: 402, height: 500))
        defer { window.isHidden = true }

        let textView = try XCTUnwrap(descendants(of: IntrinsicTextView.self, in: window).first)
        XCTAssertTrue(textView.becomeFirstResponder())
        var snapshots: [String] = []
        for _ in 0..<20 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            window.layoutIfNeeded()
            textView.layoutIfNeeded()
            textView.layoutManager.ensureLayout(for: textView.textContainer)

            var firstLine = CGRect.null
            let glyphRange = textView.layoutManager.glyphRange(for: textView.textContainer)
            textView.layoutManager.enumerateLineFragments(
                forGlyphRange: glyphRange
            ) { rect, _, _, _, stop in
                firstLine = rect
                stop.pointee = true
            }
            snapshots.append(
                "scroll=\(textView.isScrollEnabled);frame=\(textView.frame);"
                    + "content=\(textView.contentSize);first=\(firstLine)"
            )
        }

        XCTAssertTrue(textView.isScrollEnabled, "the fixture must exercise the capped editor")
        XCTAssertEqual(
            Set(snapshots).count,
            1,
            "the idle capped composer oscillated between layouts:\n\(snapshots.joined(separator: "\n"))"
        )
    }

    func testTerminalComposerReturnInsertsNewlinesAndPersistsTheDraft() throws {
        let suite = "TerminalComposerReturnTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let continuity = MobileSessionContinuityStore(defaults: defaults)
        let model = RemoteAppModel(continuity: continuity)
        model.startDemo()
        let connection = RemoteSessionConnection.demoTerminal()
        let hostID = try XCTUnwrap(model.activeHostID)
        continuity.setDraft(
            "firstsecond", surface: .terminal, hostID: hostID, sessionID: connection.session.id
        )
        let host = UIHostingController(rootView: TerminalLineComposer(
            connection: connection,
            bridge: TerminalKeyBridge(),
            quotes: .constant([])
        )
        .environmentObject(model)
        .environmentObject(continuity)
        .mobileTheme(RemoteThemePalette(nil)))
        let window = makeWindow(hosting: host, size: CGSize(width: 390, height: 844))
        defer { window.isHidden = true }

        let textView = try XCTUnwrap(descendants(of: TerminalLineTextView.self, in: window).first)
        XCTAssertEqual(textView.returnKeyType, .default)
        XCTAssertTrue(textView.becomeFirstResponder())
        textView.selectedRange = NSRange(location: 5, length: 0)
        textView.insertText("\n")
        textView.insertText("\n")
        textView.insertText("next ")

        let expectedDraft = "first\n\nnext second"
        XCTAssertEqual(textView.text, expectedDraft)
        XCTAssertEqual(
            continuity.draft(surface: .terminal, hostID: hostID, sessionID: connection.session.id),
            expectedDraft,
            "Return must follow the same immediate draft-persistence path as ordinary typing"
        )
        XCTAssertFalse(connection.isPromptSubmissionPending)
        XCTAssertTrue(textView.isFirstResponder)
    }

    /// The suggestion row is where the system keyboard offers to paste what was just copied, and
    /// an iPhone keyboard drops the whole row for a view that turns autocorrection off.
    func testTerminalEditorKeepsTheKeyboardSuggestionRowWithStraightQuotes() throws {
        let host = UIHostingController(rootView: TerminalEditorHarness())
        let window = makeWindow(hosting: host)
        defer { window.isHidden = true }

        let textView = try XCTUnwrap(descendants(of: IntrinsicTextView.self, in: window).first)

        XCTAssertNotEqual(
            textView.autocorrectionType,
            .no,
            "autocorrection off hides the keyboard's suggestion row and its paste suggestion"
        )
        XCTAssertEqual(textView.smartQuotesType, .no, "a terminal line needs straight quotes")
        XCTAssertEqual(textView.smartDashesType, .no, "a terminal line needs plain hyphens")
    }

    private func descendants<T: UIView>(of type: T.Type, in root: UIView) -> [T] {
        let own = (root as? T).map { [$0] } ?? []
        return own + root.subviews.flatMap { descendants(of: type, in: $0) }
    }

    private func makeWindow<Content: View>(
        hosting host: UIHostingController<Content>,
        size: CGSize = CGSize(width: 320, height: 140)
    ) -> UIWindow {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: .zero)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.makeKeyAndVisible()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        window.layoutIfNeeded()
        return window
    }

    private struct TerminalEditorHarness: View {
        @State private var draft: String
        @State private var isFocused = false
        let editorWidth: CGFloat
        let editorHeight: CGFloat?

        init(
            initialDraft: String = "",
            editorWidth: CGFloat = 288,
            editorHeight: CGFloat? = 100
        ) {
            _draft = State(initialValue: initialDraft)
            self.editorWidth = editorWidth
            self.editorHeight = editorHeight
        }

        var body: some View {
            TerminalLinePromptEditor(
                text: $draft,
                isFocused: $isFocused,
                theme: RemoteThemePalette(nil),
                offersFiles: { false },
                pasteFiles: { false }
            )
            .frame(width: editorWidth)
            .frame(height: editorHeight)
        }
    }
}

/// Once a submission has named an upload set, its chips are a frozen receipt until the host
/// accepts or refuses it. Mutating that set in flight would either lie about what was sent or
/// clear a newly staged file when the earlier submission is accepted.
final class ComposerAttachmentPayloadTests: XCTestCase {
    func testAQuickTimeMovieBecomesAPlayableAttachmentPayload() throws {
        let payload = try XCTUnwrap(ComposerAttachmentPayload.prepared(
            data: Data("fixture".utf8),
            name: "Recording.mov",
            type: .quickTimeMovie
        ))

        XCTAssertTrue(payload.isMovie)
        XCTAssertEqual(payload.systemImage, "film")
        XCTAssertNil(payload.thumbnail, "the poster is extracted asynchronously after staging")
    }
}

@MainActor
final class ComposerAttachmentStripTests: XCTestCase {

    func testRemovalCanBeFrozenWithoutChangingTheRenderedItems() throws {
        let strip = ComposerAttachmentStripView()
        let item = ComposerAttachmentItem(
            name: "notes.txt",
            thumbnail: nil,
            systemImage: "doc"
        )
        let theme = RemoteThemePalette(nil)

        strip.update(items: [item], theme: theme, isRemovalEnabled: false)

        let removeButton = try XCTUnwrap(descendants(of: UIButton.self, in: strip).first {
            $0.accessibilityIdentifier == "composer.attachment.remove"
        })
        XCTAssertFalse(removeButton.isEnabled)
        XCTAssertLessThan(removeButton.alpha, 1)

        // This deliberately changes only interactivity. The strip's bounded-render early return
        // must include that state or the button would remain frozen after a refusal.
        strip.update(items: [item], theme: theme, isRemovalEnabled: true)
        let enabledButton = try XCTUnwrap(descendants(of: UIButton.self, in: strip).first {
            $0.accessibilityIdentifier == "composer.attachment.remove"
        })
        XCTAssertTrue(enabledButton.isEnabled)
        XCTAssertEqual(enabledButton.alpha, 1)
    }

    func testAMoviePosterCarriesAPlayMarkAndOpensQuickView() throws {
        let strip = ComposerAttachmentStripView()
        let poster = try XCTUnwrap(UIImage(systemName: "photo"))
        let item = ComposerAttachmentItem(
            name: "Recording.mov",
            thumbnail: poster,
            systemImage: "film",
            isMovie: true
        )
        var previewed: ComposerAttachmentItem?
        strip.onPreview = { previewed = $0 }

        strip.update(items: [item], theme: RemoteThemePalette(nil))

        let playMark = try XCTUnwrap(descendants(of: UIView.self, in: strip).first {
            $0.accessibilityIdentifier == "composer.attachment.play-mark"
        })
        XCTAssertFalse(playMark.isHidden)
        let previewButton = try XCTUnwrap(descendants(of: UIButton.self, in: strip).first {
            $0.accessibilityIdentifier == "composer.attachment.preview"
        })
        XCTAssertTrue(previewButton.isEnabled)

        previewButton.sendActions(for: .touchUpInside)

        XCTAssertEqual(previewed, item)
    }

    func testSwiftUIBridgeKeepsTheStripToItsOwnedHeight() throws {
        let item = ComposerAttachmentItem(
            name: "notes.txt",
            thumbnail: nil,
            systemImage: "doc"
        )
        let bridge = ComposerAttachmentStrip(
            items: [item],
            theme: RemoteThemePalette(nil),
            remove: { _ in }
        )
        let host = UIHostingController(rootView:
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                bridge
                Color.clear.frame(height: 44)
            }
            .frame(width: 240, height: 400)
        )
        let window = makeWindow(hosting: host, size: CGSize(width: 240, height: 400))
        defer { window.isHidden = true }

        let strip = try XCTUnwrap(
            descendants(of: ComposerAttachmentStripView.self, in: window).first
        )
        XCTAssertEqual(
            strip.frame.height,
            ComposerAttachmentMetrics.stripHeight,
            accuracy: 0.5,
            "the bridge must not absorb the composer's remaining vertical space"
        )
    }

    private func descendants<T: UIView>(of type: T.Type, in root: UIView) -> [T] {
        let own = (root as? T).map { [$0] } ?? []
        return own + root.subviews.flatMap { descendants(of: type, in: $0) }
    }

    private func makeWindow<Content: View>(
        hosting host: UIHostingController<Content>,
        size: CGSize
    ) -> UIWindow {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: .zero)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.makeKeyAndVisible()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        window.layoutIfNeeded()
        return window
    }
}

/// File providers control both the metadata and the bytes behind a picked URL. The reader is the
/// memory boundary, so the tray's later validation is defence in depth rather than the first time
/// an oversized document is noticed.
final class ComposerAttachmentSourceTests: XCTestCase {

    func testBoundedReaderReturnsAnOrdinaryFileExactly() throws {
        let expected = Data("release notes".utf8)
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try expected.write(to: url)

        XCTAssertEqual(ComposerAttachmentSources.readFile(at: url), expected)
    }

    func testBoundedReaderRefusesAnOversizedSparseFile() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(
            atOffset: UInt64(RemoteAttachmentUploadLimits.maximumBytesPerFile + 1)
        )
        try handle.close()

        XCTAssertNil(ComposerAttachmentSources.readFile(at: url))
    }

    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(
            "composer-attachment-source-\(UUID().uuidString)"
        )
    }
}
