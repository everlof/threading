import AppKit

/// The pane header's iPhone button. It is shown while a trusted iPhone is on a cable, or while
/// an iPhone is on screen in this chat's panel.
///
/// It sits on its own between **Open in** and the session's surface group. It is not one of
/// those four toggles, which show or hide part of this pane; this one brings a device into the
/// panel. Like the rest of the header, it stays out of sight until it is relevant: a Mac with
/// nothing plugged in has no iPhone button.
///
/// - **Ready**: a press opens this chat's panel on the phone. With two phones plugged in, a menu
///   asks which one.
/// - **Showing**: the button is filled, as a pane toggle is while its pane is visible. A press
///   opens the phone's own screen menu, the one the pane's screen offers, followed by the phones to
///   switch between and **Close iPhone**. Sharing joins this menu when it exists.
///
/// A secondary click opens the same choices in either state, the Ready press spelled out as
/// **Show** even where it acts at once, then **Show iPhone Button When Plugged In**. With that
/// off, a cable no longer brings the button and only a phone on screen does, so the switch stays
/// on the button while a phone is shown and in the View menu while it is not.
@MainActor
final class PaneHeaderIPhoneControl: NSObject {
    enum Presentation: Equatable {
        case hidden
        case ready([PhysicalDevice])
        case showing
    }

    private enum Defaults {
        static let symbolName = "iphone.gen2"
    }

    /// What the button shows for the visible chat. A phone on screen outranks a phone on a
    /// cable, so pulling the cable while watching over Wi-Fi keeps the menu reachable, and so
    /// does turning off the button for phones that are only plugged in.
    static func presentation(
        cabled: [PhysicalDevice],
        showing: Bool,
        hasSession: Bool,
        showsWhenPluggedIn: Bool
    ) -> Presentation {
        guard hasSession else { return .hidden }
        if showing { return .showing }
        guard showsWhenPluggedIn, !cabled.isEmpty else { return .hidden }
        return .ready(cabled)
    }

    /// The menu a Showing press opens: the pane's screen menu, then the phones to switch
    /// between when there is more than one, then **Close iPhone**.
    static func showingEntries(
        screen: [ThemedMenuEntry],
        cabled: [PhysicalDevice],
        selected: PhysicalDeviceID?,
        onShow: @escaping (PhysicalDeviceID) -> Void,
        onClose: @escaping () -> Void
    ) -> [ThemedMenuEntry] {
        var entries = screen
        if cabled.count > 1 {
            entries.append(.separator)
            entries += deviceEntries(cabled, selected: selected, onShow: onShow)
        }
        entries += [
            .separator,
            .item(ThemedMenuItem(title: L10n.string("Close iPhone"), onChoose: onClose)),
        ]
        return entries
    }

    private static func deviceEntries(
        _ devices: [PhysicalDevice],
        selected: PhysicalDeviceID?,
        onShow: @escaping (PhysicalDeviceID) -> Void
    ) -> [ThemedMenuEntry] {
        devices.map { device in
            .item(ThemedMenuItem(
                title: device.name,
                isSelected: device.id == selected,
                onChoose: { onShow(device.id) }
            ))
        }
    }

    // MARK: - Properties

    let view: ToolbarButtonGroupView
    let button: ThemedIconButton
    private(set) var presentation: Presentation = .hidden

    /// The phone pane on screen in the visible chat, if any.
    var visiblePhone: () -> RealDevicePaneViewController? = { nil }
    /// Whether a chat is on screen to open a panel in. Settings and the start page have none.
    var hasSession: () -> Bool = { false }
    var onShow: (PhysicalDeviceID) -> Void = { _ in }
    var onClose: () -> Void = {}

    private let presence: CabledIPhonePresence
    private let settings: AppSettings
    private let appEvents = AppEventObservations()
    /// The plugged-in switch, kept here and refreshed by its change event, so a chrome pass
    /// compares stored values rather than reading the defaults.
    private var showsWhenPluggedIn: Bool
    private var menuSession: AnyObject?

    // MARK: - Initialization

    init(presence: CabledIPhonePresence = .shared, settings: AppSettings = .shared) {
        self.presence = presence
        self.settings = settings
        showsWhenPluggedIn = settings.showsIPhoneButtonWhenPluggedIn
        button = ThemedIconButton(
            symbolName: Defaults.symbolName,
            accessibility: L10n.string("Show iPhone")
        )
        view = ToolbarButtonGroupView(buttons: [button])
        view.isHidden = true
        super.init()
        button.onPress = { [weak self] in self?.press() }
        button.onContextMenu = { [weak self] anchor in
            guard let self else { return false }
            return presentMenu(contextMenuEntries(), anchor: anchor)
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(presenceDidChange),
            name: CabledIPhonePresence.didChange,
            object: presence
        )
        // The View menu turns the same switch, so the button follows the setting, not its menu.
        appEvents.observe(AppSettingsDidChange.self) { [weak self] change in
            guard let self,
                  change.affects(AppSettingIdentity.showsIPhoneButtonWhenPluggedIn.rawValue)
            else { return }
            showsWhenPluggedIn = settings.showsIPhoneButtonWhenPluggedIn
            update()
        }
        presence.start()
    }

    // MARK: - Public Methods

    /// Re-reads the visible chat and the cabled phones. It does no work when nothing changed,
    /// so it costs nothing to call on every chrome update.
    func update() {
        let next = Self.presentation(
            cabled: presence.devices,
            showing: visiblePhone() != nil,
            hasSession: hasSession(),
            showsWhenPluggedIn: showsWhenPluggedIn
        )
        guard next != presentation else { return }
        presentation = next
        apply(next)
    }

    /// What a press would open: nil when it acts at once (one phone ready, or nothing to do).
    func menuEntries() -> [ThemedMenuEntry]? {
        switch presentation {
        case .hidden:
            return nil
        case .ready(let devices):
            guard devices.count > 1 else { return nil }
            return Self.deviceEntries(devices, selected: nil) { [weak self] in self?.onShow($0) }
        case .showing:
            guard let phone = visiblePhone() else { return nil }
            return Self.showingEntries(
                screen: phone.screenMenuEntries(),
                cabled: presence.devices,
                selected: phone.selectedDeviceID,
                onShow: { [weak self] in self?.onShow($0) },
                onClose: { [weak self] in self?.onClose() }
            )
        }
    }

    /// What a secondary click opens: what a press offers, as a menu even where the press acts at
    /// once, then the switch for phones that are only plugged in.
    func contextMenuEntries() -> [ThemedMenuEntry]? {
        let offered: [ThemedMenuEntry]
        switch presentation {
        case .hidden:
            return nil
        case .ready(let devices) where devices.count == 1:
            let device = devices[0]
            offered = [.item(ThemedMenuItem(
                title: L10n.format("Show %@", device.name),
                onChoose: { [weak self] in self?.onShow(device.id) }
            ))]
        case .ready, .showing:
            guard let entries = menuEntries() else { return nil }
            offered = entries
        }
        return offered + [
            .separator,
            .item(ThemedMenuItem(
                title: L10n.string("Show iPhone Button When Plugged In"),
                isSelected: showsWhenPluggedIn,
                onChoose: { [weak self] in self?.settings.showsIPhoneButtonWhenPluggedIn.toggle() }
            )),
        ]
    }

    // MARK: - Private Methods

    @objc private func presenceDidChange(_ notification: Notification) {
        update()
    }

    private func apply(_ presentation: Presentation) {
        view.isHidden = presentation == .hidden
        button.isSelected = presentation == .showing
        let label: String
        switch presentation {
        case .hidden:
            button.presentsMenu = false
            return
        case .ready(let devices):
            button.presentsMenu = devices.count > 1
            label = devices.count == 1
                ? L10n.format("Show %@", devices[0].name)
                : L10n.string("Show iPhone")
        case .showing:
            button.presentsMenu = true
            label = L10n.string("iPhone Options")
        }
        button.setSymbol(Defaults.symbolName, accessibility: label)
        button.toolTip = label
    }

    private func press() {
        if case .ready(let devices) = presentation, devices.count == 1 {
            onShow(devices[0].id)
            return
        }
        presentMenu(menuEntries(), anchor: .control)
    }

    @discardableResult
    private func presentMenu(_ entries: [ThemedMenuEntry]?, anchor: ThemedMenuAnchor) -> Bool {
        guard let entries else { return false }
        ThemedMenuPresenter.dismiss(menuSession)
        menuSession = ThemedMenuPresenter.present(
            ThemedMenuPresentation(entries: entries, minimumWidth: SidebarDefaults.menuWidth),
            from: button,
            anchor: anchor,
            selectedEntryIndex: nil,
            onChoose: { _, item in item.onChoose?() },
            onDismiss: { [weak self] in self?.menuSession = nil }
        )
        return menuSession != nil
    }
}
