import AppKit
import XCTest
@testable import Threading

@MainActor
final class PaneHeaderIPhoneControlTests: XCTestCase {
    private let phone = CabledIPhonePresenceTests.cabled
    private let secondPhone = CabledIPhonePresenceTests.device(
        "00008101-000F0A1B2C3D401E", name: "Test iPhone", connection: .usb
    )

    // MARK: - Presentation

    func testNothingPluggedInAndNothingOnScreenHasNoButton() {
        XCTAssertEqual(PaneHeaderIPhoneControl.presentation(
            cabled: [], showing: false, hasSession: true, showsWhenPluggedIn: true
        ), .hidden)
    }

    func testAPhoneOnACableIsReady() {
        XCTAssertEqual(
            PaneHeaderIPhoneControl.presentation(
                cabled: [phone], showing: false, hasSession: true, showsWhenPluggedIn: true
            ),
            .ready([phone])
        )
    }

    /// Settings and the start page have no chat whose panel the phone could open in.
    func testWithoutAChatThereIsNoButton() {
        XCTAssertEqual(
            PaneHeaderIPhoneControl.presentation(
                cabled: [phone], showing: true, hasSession: false, showsWhenPluggedIn: true
            ),
            .hidden
        )
    }

    /// Pulling the cable while the pane shows the phone over Wi-Fi keeps its menu reachable.
    func testAPhoneOnScreenOutranksTheCable() {
        XCTAssertEqual(
            PaneHeaderIPhoneControl.presentation(
                cabled: [], showing: true, hasSession: true, showsWhenPluggedIn: true
            ),
            .showing
        )
    }

    /// A phone that is only charging leaves the header alone once the person says so.
    func testWithTheSwitchOffAPhoneOnACableHasNoButton() {
        XCTAssertEqual(
            PaneHeaderIPhoneControl.presentation(
                cabled: [phone], showing: false, hasSession: true, showsWhenPluggedIn: false
            ),
            .hidden
        )
    }

    /// The switch is about the cable. A phone on screen keeps its button, whose menu is where
    /// the switch is turned back on.
    func testWithTheSwitchOffAPhoneOnScreenKeepsItsButton() {
        XCTAssertEqual(
            PaneHeaderIPhoneControl.presentation(
                cabled: [phone], showing: true, hasSession: true, showsWhenPluggedIn: false
            ),
            .showing
        )
    }

    // MARK: - Behaviour

    func testTheButtonAppearsWhenAPhoneIsPluggedInAndLeavesWhenItIsUnplugged() async {
        let (control, presence) = await makeControl(plugged: [phone])
        XCTAssertFalse(control.view.isHidden)
        XCTAssertFalse(control.button.isSelected)

        presence.serialsChanged([])

        XCTAssertTrue(control.view.isHidden)
    }

    func testOnePhoneOpensOnPressWithoutAMenu() async {
        let (control, _) = await makeControl(plugged: [phone])
        var shown: [PhysicalDeviceID] = []
        control.onShow = { shown.append($0) }

        XCTAssertNil(control.menuEntries())
        XCTAssertFalse(control.button.presentsMenu)
        control.button.onPress?()

        XCTAssertEqual(shown, [phone.id])
    }

    func testTwoPhonesAskWhichOne() async throws {
        let (control, _) = await makeControl(plugged: [phone, secondPhone])
        var shown: [PhysicalDeviceID] = []
        control.onShow = { shown.append($0) }

        let entries = try XCTUnwrap(control.menuEntries())
        XCTAssertTrue(control.button.presentsMenu)
        XCTAssertEqual(entries.compactMap(\.item?.title), [phone.name, secondPhone.name])
        entries.last?.item?.onChoose?()

        XCTAssertEqual(shown, [secondPhone.id])
    }

    func testAPhoneOnScreenFillsTheButtonAndOffersItsScreenMenuAndClose() async throws {
        let (control, _) = await makeControl(plugged: [phone])
        let pane = RealDevicePaneViewController(preferredDeviceID: phone.id, control: InertPhoneControl())
        var closed = 0
        control.onClose = { closed += 1 }
        control.visiblePhone = { pane }
        control.update()

        XCTAssertTrue(control.button.isSelected)
        XCTAssertTrue(control.button.presentsMenu)
        let entries = try XCTUnwrap(control.menuEntries())
        let titles = entries.compactMap(\.item?.title)
        XCTAssertEqual(
            Array(titles.dropLast()),
            pane.screenMenuEntries().compactMap(\.item?.title),
            "The header offers the pane's own screen menu, not a copy of it"
        )
        XCTAssertEqual(titles.last, L10n.string("Close iPhone"))
        entries.last?.item?.onChoose?()
        XCTAssertEqual(closed, 1)
    }

    func testWithTwoPhonesTheScreenMenuSwitchesBetweenThem() async throws {
        let (control, _) = await makeControl(plugged: [phone, secondPhone])
        let pane = RealDevicePaneViewController(preferredDeviceID: phone.id, control: InertPhoneControl())
        control.visiblePhone = { pane }
        control.update()

        let entries = try XCTUnwrap(control.menuEntries())
        let phones = entries.compactMap(\.item).filter { [phone.name, secondPhone.name].contains($0.title) }
        XCTAssertEqual(phones.map(\.title), [phone.name, secondPhone.name])
        XCTAssertEqual(phones.map(\.isSelected), [true, false])
    }

    // MARK: - Secondary Click

    /// One phone opens on a press, so the menu spells that press out before the switch.
    func testASecondaryClickSpellsOutThePressAndOffersTheSwitch() async throws {
        let (control, _) = await makeControl(plugged: [phone])
        var shown: [PhysicalDeviceID] = []
        control.onShow = { shown.append($0) }

        XCTAssertNotNil(control.button.onContextMenu, "A right-click on the button opens its menu")
        let items = try XCTUnwrap(control.contextMenuEntries()).compactMap(\.item)
        XCTAssertEqual(items.map(\.title), [L10n.format("Show %@", phone.name), Self.switchTitle])
        XCTAssertEqual(items.last?.isSelected, true)
        items.first?.onChoose?()

        XCTAssertEqual(shown, [phone.id])
    }

    func testASecondaryClickWithTwoPhonesListsBothBeforeTheSwitch() async throws {
        let (control, _) = await makeControl(plugged: [phone, secondPhone])

        let titles = try XCTUnwrap(control.contextMenuEntries()).compactMap(\.item?.title)

        XCTAssertEqual(titles, [phone.name, secondPhone.name, Self.switchTitle])
    }

    /// A press on the filled button already opens the phone's menu; the right-click adds the switch.
    func testASecondaryClickOnAFilledButtonAddsTheSwitchToItsMenu() async throws {
        let (control, _) = await makeControl(plugged: [phone])
        let pane = RealDevicePaneViewController(preferredDeviceID: phone.id, control: InertPhoneControl())
        control.visiblePhone = { pane }
        control.update()

        let pressed = try XCTUnwrap(control.menuEntries()).compactMap(\.item?.title)
        let secondary = try XCTUnwrap(control.contextMenuEntries()).compactMap(\.item?.title)

        XCTAssertEqual(secondary, pressed + [Self.switchTitle])
    }

    func testTurningTheSwitchOffTakesTheButtonAwayUntilAPhoneIsOnScreen() async throws {
        let settings = scratchSettings()
        let (control, _) = await makeControl(plugged: [phone], settings: settings)

        try XCTUnwrap(control.contextMenuEntries()?.compactMap(\.item).last).onChoose?()

        XCTAssertFalse(settings.showsIPhoneButtonWhenPluggedIn)
        XCTAssertTrue(control.view.isHidden, "A phone on a cable no longer brings the button")

        let pane = RealDevicePaneViewController(preferredDeviceID: phone.id, control: InertPhoneControl())
        control.visiblePhone = { pane }
        control.update()
        XCTAssertFalse(control.view.isHidden, "A phone on screen keeps its button")
        let again = try XCTUnwrap(control.contextMenuEntries()?.compactMap(\.item).last)
        XCTAssertEqual(again.title, Self.switchTitle)
        XCTAssertEqual(again.isSelected, false)

        again.onChoose?()

        XCTAssertTrue(settings.showsIPhoneButtonWhenPluggedIn)
    }

    /// The View menu turns the setting, not the button, so the button follows the setting.
    func testTheButtonFollowsTheSettingHoweverItIsTurned() async {
        let settings = scratchSettings()
        let (control, _) = await makeControl(plugged: [phone], settings: settings)

        settings.showsIPhoneButtonWhenPluggedIn = false
        XCTAssertTrue(control.view.isHidden)

        settings.showsIPhoneButtonWhenPluggedIn = true
        XCTAssertFalse(control.view.isHidden)
    }

    func testTheViewMenuCommandIsRegisteredUnderTheSameName() throws {
        let command = try XCTUnwrap(AppCommands.command(id: AppCommands.ID.toggleIPhoneButtonWhenPluggedIn))
        XCTAssertEqual(L10n.string(command.title), Self.switchTitle)
        XCTAssertEqual(command.group, .view)
    }

    // MARK: - Accessibility

    func testTheButtonNamesWhatAPressDoes() async {
        let (control, presence) = await makeControl(plugged: [phone], known: [phone, secondPhone])
        XCTAssertEqual(control.button.accessibilityTitle(), L10n.format("Show %@", phone.name))
        XCTAssertEqual(control.button.toolTip, L10n.format("Show %@", phone.name))

        presence.serialsChanged([phone.id.usbSerialNumber, secondPhone.id.usbSerialNumber])
        await presence.confirmationForTesting()
        XCTAssertEqual(control.button.accessibilityTitle(), L10n.string("Show iPhone"))

        let pane = RealDevicePaneViewController(preferredDeviceID: phone.id, control: InertPhoneControl())
        control.visiblePhone = { pane }
        control.update()
        XCTAssertEqual(control.button.accessibilityTitle(), L10n.string("iPhone Options"))
    }

    // MARK: - Fixture

    private static var switchTitle: String { L10n.string("Show iPhone Button When Plugged In") }

    /// A control whose presence has seen `devices` plugged in. CoreDevice reports `known`, which
    /// defaults to exactly those phones. Its switch lives in a scratch suite, since a hosted test
    /// would otherwise turn it in the developer's own app.
    private func makeControl(
        plugged devices: [PhysicalDevice],
        known: [PhysicalDevice]? = nil,
        settings: AppSettings? = nil
    ) async -> (PaneHeaderIPhoneControl, CabledIPhonePresence) {
        let catalogue = known ?? devices
        let presence = CabledIPhonePresence(watcher: nil, discover: { catalogue }, schedule: [.zero])
        let control = PaneHeaderIPhoneControl(presence: presence, settings: settings ?? scratchSettings())
        control.hasSession = { true }
        presence.serialsChanged(Set(devices.map(\.id.usbSerialNumber)))
        await presence.confirmationForTesting()
        return (control, presence)
    }

    private func scratchSettings() -> AppSettings {
        let suite = "PaneHeaderIPhoneControlTests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        return AppSettings(defaults: UserDefaults(suiteName: suite)!)
    }
}

/// A phone control the pane never gets to use: these panes are never presented.
private final class InertPhoneControl: PhysicalDeviceControlling {
    func availableDevices() async throws -> [PhysicalDevice] { [] }
    func controlSupport(of device: PhysicalDevice) async throws -> PhysicalDeviceControlSupport {
        throw PhysicalDeviceControlError.noAvailableIPhones
    }
    func prepareControl(of device: PhysicalDevice) async throws {}
    func sendInput(_ input: PhysicalDeviceInput, to device: PhysicalDevice) async throws {}
    func screenshot(of device: PhysicalDevice) async throws -> Data { Data() }
}
