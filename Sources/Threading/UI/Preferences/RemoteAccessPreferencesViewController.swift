import AppKit
import AuthenticationServices

struct RemoteCredentialStoragePresentation: Equatable {
    let title: String
    let detail: String

    static func resolve(isShellReachable: Bool) -> RemoteCredentialStoragePresentation {
        RemoteCredentialStoragePresentation(
            title: L10n.string("Remote credentials"),
            detail: KeychainStoragePolicy.storageDescription(
                isShellReachable: isShellReachable
            )
        )
    }
}

/// Remote Access gets a page of its own because it is a setup flow, not a behavioural toggle.
///
/// It reads in the order somebody sets this up in. The page's own switch and its state sit in
/// the header; under it, the code to scan, the ways a phone gets here, then what is shared and
/// with whom. Each way in is one feature row — a tile, its name, a badge with its state, its
/// switch — and its addresses and finer switches fold out beneath it. A working page is a short
/// list of badges that all say so, and a way in that stops working opens to say why.
final class RemoteAccessPreferencesViewController: NSViewController {

    private let credentialStorageIsShellReachable: Bool
    /// Whether this build offers Hosted Direct. Its controls follow the configured service's
    /// authentication, so local production builds offer the same accountless enrollment.
    private let hostedDirectIsOffered: Bool
    private let hostedAnonymousOverride: Bool?
    private var hostedAnonymous: Bool

    // MARK: - Header

    private let remoteAccessToggle = ThemedToggle()
    /// The page's own state, beside its switch.
    private let connectionBadge = ThemedStatusBadge("", tone: .neutral)
    /// Why the badge says what it says, at the top of the page — and only while there is
    /// something to explain. A page that is working says so in its badge and nowhere else.
    private let connectionNote = NSTextField(wrappingLabelWithString: "")

    // MARK: - Pairing

    private let pairingTitle = NSTextField(labelWithString: "")
    private let pairingSpinner = ThemedSpinner()
    private let pairingDetail = NSTextField(wrappingLabelWithString: "")
    private let pairingCode = NSImageView()
    private let pairingActionButton = ThemedButton()
    private let openLocallyButton = ThemedButton()
    private let identityCaption = NSTextField(labelWithString: "")
    /// Wrapping, and by character: 26 characters a person compares glyph by glyph must not be
    /// truncated, and in a squeezed pane the only alternative to truncating them is a second
    /// line. It is the one incompressible thing in the hero, so without this it pushes the whole
    /// text column past the card.
    private let identityCode = NSTextField(wrappingLabelWithString: "")
    /// The one identity line that stays on the page: *why there is no code*, or that none has
    /// been minted yet. What the code is for is behind the hero's "?" — a reason is not an
    /// explanation, and only one of the two belongs beside a control.
    private let identityDetail = NSTextField(wrappingLabelWithString: "")
    private let identitySuccessor = NSTextField(wrappingLabelWithString: "")
    private var copiedReset: DispatchWorkItem?

    // MARK: - Ways In

    private let thisNetworkToggle = ThemedToggle()
    private let tailscaleToggle = ThemedToggle()
    private let discoveryToggle = ThemedToggle()
    private let tailscaleServeToggle = ThemedToggle()
    private let tailscaleServeRemedyButton = ThemedButton()
    /// The remedy's own line in the tailnet's detail, which leaves the column with the button so
    /// a working Serve does not keep an empty gap open.
    private var tailscaleServeRemedyRow: NSView?
    /// The page `tailscaleServeRemedyButton` opens, held here because a target-action carries no
    /// payload. Cleared on every update so a stale page cannot outlive the failure that offered it.
    private var tailscaleServeRemedyURL: URL?

    /// Each way in's row, built once. Its badge and facts are written into on every update and
    /// never rebuilt: a status changes on every interface event, and a row rebuilt to change two
    /// strings is how a page starts flickering under a network that is settling.
    private var features: [RemoteAccessWayIn: SettingsFeatureView] = [:]
    private let networkBadge = ThemedStatusBadge("", tone: .neutral)
    private let tailnetBadge = ThemedStatusBadge("", tone: .neutral)
    private let networkFacts = FactSheetView(facts: [])
    private let tailnetFacts = FactSheetView(facts: [])
    private let serveFacts = FactSheetView(facts: [])
    /// Whether each way in's state needs the person now, from its badge.
    private var needsPerson: [RemoteAccessWayIn: Bool] = [:]
    /// The rows the page opened because they needed the person. It closes them again once they
    /// stop needing them; a row the person opened or closed is theirs, and the page leaves it.
    private var openedForAttention: Set<RemoteAccessWayIn> = []
    /// Rows the person closed while they still needed attention, which stay closed until the
    /// state that opened them has passed.
    private var closedDespiteAttention: Set<RemoteAccessWayIn> = []
    /// The last values the page was handed, so one half of the page can be repainted without
    /// asking the coordinator again — which a test driving `apply` must never make it do.
    private var lastDoors = RemoteAccessDoorsPresentation.idle
    private var lastDiscovery = RemoteDiscoveryPresentation.idle
    /// The door state the wake facts were last read against, and the read in flight.
    ///
    /// Both exist to keep this off a timer without asking for the same answer forever:
    /// `wakeOnDemand` posts the page's own status notification when it lands, so refreshing on
    /// every notification would re-probe for every answer it received.
    private var wakeFactsDoorState: RemoteAccessDoorState?
    private var wakeFactsTask: Task<Void, Never>?

    // MARK: - Hosted Direct

    private let hostedBadge = ThemedStatusBadge("", tone: .neutral)
    private let hostedFacts = FactSheetView(facts: [])
    private let hostedSpinner = ThemedSpinner()
    /// Lazy so a build without Hosted Direct never constructs Apple's sign-in button.
    private lazy var hostedSignInButton = HostedServiceSignInButton()
    private let hostedEnableButton = ThemedButton()
    /// Takes this Mac out of its owner's Threading account; shown only while it is linked.
    private let hostedUnlinkButton = ThemedButton()
    private let hostedSignOutButton = ThemedButton()
    private let hostedDeleteAccountButton = ThemedButton()
    /// Beside the row: the one press that turns hosted access on, or signs in.
    private let hostedControls = NSStackView()
    /// Inside the row: leaving the account, and ending hosted access.
    private let hostedActions = NSStackView()
    private var hostedAppleSignIn: RemoteHostedAppleSignIn?
    private var hostedAccountTask: Task<Void, Never>?
    private var hostedAccountError: String?

    // MARK: - Availability, Notifications and Sharing

    private let keepAwakeControl = ThemedSegmentedControl()
    /// The choice the sleep line was last rendered against. See `apply(keepAwake:)`.
    private var lastKeepAwake = RemoteAccessKeepAwake.off
    /// When this Mac goes to sleep, and what to do about it, under the choice that changes it.
    private var sleepStatus: NSTextField?
    private var sleepHint: NSTextField?
    private var lastSleep = RemoteSleepFacts.unknown
    private var sleepFactsTask: Task<Void, Never>?
    private let macActivityWindowPopUp = ThemedPopUp()
    private let inputControlDefault = ThemedSegmentedControl()
    private let phoneReportWorkspacePopUp = ThemedPopUp()
    private let pairedDevicesStack = NSStackView()
    private var pairedDeviceIDs: [String] = []

    // MARK: - Identity

    private let identityPrepareButton = ThemedButton()
    private let identityActivateButton = ThemedButton()
    private let identityResetButton = ThemedButton()
    private var identityTask: Task<Void, Never>?

    private let appEvents = AppEventObservations()

    // MARK: - Lifecycle

    init(
        credentialStorageIsShellReachable: Bool = KeychainStoragePolicy.isShellReachable,
        hostedDirectIsOffered: Bool = AppSettings.shared.hostedDirectIsOffered,
        hostedAnonymous: Bool? = nil
    ) {
        self.credentialStorageIsShellReachable = credentialStorageIsShellReachable
        self.hostedDirectIsOffered = hostedDirectIsOffered
        hostedAnonymousOverride = hostedAnonymous
        self.hostedAnonymous = hostedDirectIsOffered
            && (hostedAnonymous ?? RemoteAccessCoordinator.shared.hostedUsesAnonymousEnrollment)
        hostedAppleSignIn = hostedDirectIsOffered && !self.hostedAnonymous
            ? RemoteHostedAppleSignIn() : nil
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = NSView()
        configureControls()
        buildPage()
        refresh()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        // One `tailscale status` while somebody is looking at the page, and only while the
        // tailnet way in is on. The door itself needs no probe — it is bound or it is not — so
        // this is what sharpens "not connected" into "not installed" and supplies the MagicDNS
        // name. Not a timer, and nothing waits for it: the page redraws when it answers.
        RemoteAccessCoordinator.shared.refreshTailscaleHostFacts()
        refresh()
        // Whether the owner linked this Mac from their phone is the service's to say; asked once
        // per visit, and the row redraws when it answers.
        if hostedDirectIsOffered, hostedAnonymous {
            Task { await RemoteAccessCoordinator.shared.refreshHostedAccountLink() }
        }
        // A sleep proxy is a property of the network this Mac is attached to, so the answer is
        // read when somebody is looking at it and when the door under it moves. Never on a
        // timer: it costs a child process and a multicast browse each time.
        readWakeOnDemandFacts(force: true)
        readSleepFacts()
    }

    deinit {
        wakeFactsTask?.cancel()
        sleepFactsTask?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Construction

    private func configureControls() {
        remoteAccessToggle.target = self
        remoteAccessToggle.action = #selector(remoteAccessChanged)
        remoteAccessToggle.setAccessibilityIdentifier("settings.remote-access.enabled")
        remoteAccessToggle.setAccessibilityLabel(L10n.string("Remote Access"))
        // The page's switch is in its header, and a search for it still has to arrive somewhere.
        SettingsRowAnchor.tag(remoteAccessToggle, title: L10n.string("Remote Access"))
        connectionBadge.setAccessibilityIdentifier("settings.remote-access.status")
        connectionNote.applyFont(.subheading)
        connectionNote.textColor = Design.Text.secondary
        connectionNote.isHidden = true
        connectionNote.setAccessibilityIdentifier(Identifier.statusDetail)

        thisNetworkToggle.target = self
        thisNetworkToggle.action = #selector(thisNetworkDoorChanged)
        thisNetworkToggle.setAccessibilityIdentifier(Identifier.doorToggle(.thisNetwork))
        thisNetworkToggle.setAccessibilityLabel(RemoteAccessWayIn.thisNetwork.title)
        networkBadge.setAccessibilityIdentifier(Identifier.badge(.thisNetwork))

        tailscaleToggle.target = self
        tailscaleToggle.action = #selector(tailscaleDoorChanged)
        tailscaleToggle.setAccessibilityIdentifier(Identifier.doorToggle(.tailscale))
        tailscaleToggle.setAccessibilityLabel(RemoteAccessWayIn.tailscale.title)
        tailnetBadge.setAccessibilityIdentifier(Identifier.badge(.tailscale))
        hostedBadge.setAccessibilityIdentifier(Identifier.badge(.threadingDirect))

        discoveryToggle.target = self
        discoveryToggle.action = #selector(discoveryChanged)
        discoveryToggle.setAccessibilityIdentifier(Identifier.discoveryToggle)
        discoveryToggle.setAccessibilityLabel(L10n.string("Announce on this network"))

        tailscaleServeToggle.target = self
        tailscaleServeToggle.action = #selector(tailscaleServeChanged)
        tailscaleServeToggle.setAccessibilityIdentifier(Identifier.serveToggle)
        tailscaleServeToggle.setAccessibilityLabel(L10n.string("Open in a browser on your tailnet"))

        tailscaleServeRemedyButton.target = self
        tailscaleServeRemedyButton.action = #selector(openServeRemedy)
        tailscaleServeRemedyButton.setAccessibilityIdentifier(Identifier.serveRemedy)

        // The caption names what the 26 characters are *for* in one line, so the code under the
        // instruction reads as part of the same setup step rather than as a serial number.
        identityCaption.stringValue = L10n.string("Your phone compares this code")
        identityCaption.applyFont(.subheading)
        identityCaption.textColor = Design.Text.tertiary
        identityCaption.setAccessibilityIdentifier(Identifier.identityCaption)
        identityCode.applyFont(.code())
        identityCode.textColor = Design.Text.label
        identityCode.isSelectable = true
        identityCode.lineBreakMode = .byCharWrapping
        identityCode.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        identityCode.setAccessibilityIdentifier("settings.remote-access.identity-code")
        identityDetail.applyFont(.subheading)
        identityDetail.textColor = Design.Text.secondary
        identityDetail.setAccessibilityIdentifier("settings.remote-access.identity-detail")
        identitySuccessor.applyFont(.subheading)
        identitySuccessor.textColor = Design.Text.secondary
        identitySuccessor.setAccessibilityIdentifier("settings.remote-access.identity-successor")

        identityPrepareButton.title = L10n.string("Prepare Rotation")
        identityPrepareButton.target = self
        identityPrepareButton.action = #selector(prepareIdentityRotation)
        identityPrepareButton.setAccessibilityIdentifier("settings.remote-access.identity-prepare")
        identityActivateButton.title = L10n.string("Activate Rotation")
        identityActivateButton.target = self
        identityActivateButton.action = #selector(activateIdentityRotation)
        identityActivateButton.setAccessibilityIdentifier("settings.remote-access.identity-activate")
        identityResetButton.title = L10n.string("Reset Identity…")
        identityResetButton.target = self
        identityResetButton.action = #selector(resetIdentity)
        identityResetButton.setAccessibilityIdentifier("settings.remote-access.identity-reset")

        if hostedDirectIsOffered { configureHostedAccountControls() }

        keepAwakeControl.configure(
            titles: RemoteAccessKeepAwake.allCases.map(\.title),
            selectedIndex: RemoteAccessKeepAwake.allCases.firstIndex(
                of: AppSettings.shared.remoteAccessKeepAwake
            ) ?? 0
        )
        keepAwakeControl.onSelect = { [weak self] index in
            guard RemoteAccessKeepAwake.allCases.indices.contains(index) else { return }
            let choice = RemoteAccessKeepAwake.allCases[index]
            AppSettings.shared.remoteAccessKeepAwake = choice
            self?.apply(keepAwake: choice)
        }
        keepAwakeControl.setAccessibilityIdentifier(Identifier.keepAwakeControl)
        keepAwakeControl.setAccessibilityLabel(L10n.string("Keep this Mac awake"))
        // A stated measure, for the reason `inputControlDefault` has one below: left to its
        // intrinsic width the run and the sentence beside it settle differently in a window than
        // in a tree laid out once.
        SettingsUI.preferControlWidth(
            keepAwakeControl,
            width: SettingsUIDefaults.compactSegmentedControlWidth
        )

        inputControlDefault.configure(
            titles: RemoteInputControlDefault.allCases.map(\.title),
            selectedIndex: RemoteInputControlDefault.allCases.firstIndex(
                of: AppSettings.shared.remoteInputControlDefault
            ) ?? 0
        )
        inputControlDefault.onSelect = { index in
            guard RemoteInputControlDefault.allCases.indices.contains(index) else { return }
            AppSettings.shared.remoteInputControlDefault =
                RemoteInputControlDefault.allCases[index]
        }
        inputControlDefault.setAccessibilityIdentifier(
            "settings.remote-access.input-control-default"
        )
        // The measure the run *wants*, not a contract. Required, it was 380 points of a 300-point
        // row, and the sentence beside it was pinned to what was left: a subtitle one character
        // wide, wrapping down the card for eleven lines. A truncated run of two choices is
        // legible; a column of single letters is not.
        SettingsUI.preferControlWidth(
            inputControlDefault,
            width: SettingsUIDefaults.wideSegmentedControlWidth
        )

        for policy in PhoneReportWorkspacePolicy.allCases {
            phoneReportWorkspacePopUp.addItem(
                ThemedMenuItem(title: policy.settingsTitle, representedValue: policy)
            )
        }
        phoneReportWorkspacePopUp.selectItem(
            at: PhoneReportWorkspacePolicy.allCases
                .firstIndex(of: AppSettings.shared.phoneReportWorkspace) ?? 0
        )
        phoneReportWorkspacePopUp.target = self
        phoneReportWorkspacePopUp.action = #selector(phoneReportWorkspaceChanged)
        phoneReportWorkspacePopUp.setAccessibilityIdentifier(
            "settings.remote-access.phone-report-workspace"
        )

        for window in MacNotificationActivityWindow.allCases {
            macActivityWindowPopUp.addItem(
                ThemedMenuItem(title: window.settingsTitle, representedValue: window)
            )
        }
        macActivityWindowPopUp.target = self
        macActivityWindowPopUp.action = #selector(macActivityWindowChanged)
        macActivityWindowPopUp.setAccessibilityIdentifier(
            "settings.remote-access.mac-activity-window"
        )

        openLocallyButton.title = L10n.string("Open in Browser")
        openLocallyButton.target = self
        openLocallyButton.action = #selector(openLocally)
        openLocallyButton.setAccessibilityIdentifier("settings.remote-access.open-local")

        pairingActionButton.target = self
        pairingActionButton.action = #selector(pairingAction)
        pairingActionButton.setAccessibilityIdentifier("settings.remote-access.pair")

        // A card's title, at body scale: the page already has one heading, and a second one
        // inside a card is what made this read as a poster rather than as a settings card.
        pairingTitle.applyFont(.emphasizedBody)
        pairingTitle.textColor = Design.Text.label
        pairingTitle.setAccessibilityIdentifier("settings.remote-access.pairing-title")
        // Both single-line labels beside a code that cannot shrink. A squeezed pane truncates
        // them rather than clipping them mid-glyph with nothing to say it did.
        for label in [pairingTitle, identityCaption] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        pairingDetail.applyFont(.subheading)
        pairingDetail.textColor = Design.Text.secondary
        pairingDetail.setAccessibilityIdentifier("settings.remote-access.pairing-detail")

        pairingCode.imageScaling = .scaleProportionallyUpOrDown
        pairingCode.translatesAutoresizingMaskIntoConstraints = false
        pairingCode.setAccessibilityIdentifier("settings.remote-access.qr-code")

        pairedDevicesStack.orientation = .vertical
        pairedDevicesStack.alignment = .leading
        pairedDevicesStack.spacing = 0

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(remoteAccessStatusDidChange),
            name: RemoteAccessCoordinator.statusDidChange,
            object: nil
        )

        // The pairing code is drawn from the palette, and an `NSImage` handed to an image view
        // is not repainted by a repaint of the view — so it is rebuilt rather than refreshed.
        appEvents.observe(AppThemeDidChange.self) { [weak self] _ in self?.refresh() }
    }

    /// The page, in the order somebody sets this up in: the switch and its state in the header,
    /// then pair the phone, choose the ways in, decide how long it stays awake, what reaches the
    /// phone and what is shared, and last the operations that change who this Mac is.
    private func buildPage() {
        let approvals = SecretApprovalSettingsViewController()
        addChild(approvals)
        let page = SettingsUI.page(
            title: "Remote Access",
            summary: "Continue chats from Threading on iPhone or a private browser.",
            actions: [connectionBadge, remoteAccessToggle],
            sections: [
                connectionNote,
                SettingsUI.section("Set Up Your iPhone", heroCard()),
                SettingsUI.section(
                    "Ways In",
                    waysInCard(),
                    help: SettingsUI.help(
                        "Ways In",
                        "Each way in is separate. A paired device uses whichever one works at "
                            + "the time."
                    )
                ),
                SettingsUI.section("Availability", availabilityCard()),
                SettingsUI.section("Notifications", notificationsCard()),
                SettingsUI.section("Sharing", sharingCard(), help: Self.otherPeopleHelp),
                SettingsUI.section("Paired Devices", pairedDevicesCard(), help: Self.ownDevicesHelp),
                SettingsUI.section("Face ID Approvals", approvals.view),
                SettingsUI.section("This Mac’s Identity", identityCard(), help: Self.identityHelp),
                SettingsUI.note(
                    "Remote Access publishes only Threading’s authenticated remote surface. "
                        + "MCP, extension services and other local ports stay on this Mac."
                )
            ]
        )
        page.setAccessibilityIdentifier("settings.remote-access.page")
        page.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: view.topAnchor),
            page.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            page.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
    }

    // MARK: - Hero

    /// The code, and the identity the code is a fingerprint of, as one thing.
    ///
    /// The 26 characters under the title are what the phone compares against the certificate the
    /// QR carries, so a person reading one is reading the other. The prose that used to sit
    /// between them — what pinning is, what an owner code costs — is behind the "?" beside the
    /// title, one press away and complete.
    private func heroCard() -> SettingsCard {
        let heading = NSStackView(views: [
            pairingTitle,
            pairingSpinner,
            HelpPopoverButton(topic: Self.pairingHelp)
        ])
        heading.orientation = .horizontal
        heading.alignment = .centerY
        heading.spacing = Design.Spacing.small

        let identity = NSStackView(views: [identityCaption, identityCode])
        identity.orientation = .vertical
        identity.alignment = .leading
        identity.spacing = Design.Spacing.hairline

        // A plain run, not a control group: the column stretches every line to its width, and a
        // group that hugs its buttons hands that width to them — one button across the card.
        let actions = NSStackView(views: [pairingActionButton, openLocallyButton])
        actions.orientation = .horizontal
        actions.alignment = .centerY
        actions.spacing = Design.Spacing.small

        let text = NSStackView(views: [
            heading,
            pairingDetail,
            identity,
            identityDetail,
            identitySuccessor,
            actions
        ])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = Design.Spacing.medium
        // A vertical stack aligned `.leading` gives each arranged view its *fitting* width, and
        // a wrapping label has none to give — so every paragraph is pinned to the column it sits
        // in, or it wraps at whatever width it happens to prefer.
        text.setHuggingPriority(.defaultLow, for: .horizontal)
        // A stack has no intrinsic height of its own, so beside a 168pt code it was handed the
        // code's height and spread its rows through it. Hugging vertically is what makes the
        // column its content's height and the spacing the token that states it.
        for stack in [heading, identity, actions, text] {
            stack.setHuggingPriority(.required, for: .vertical)
        }

        let content = NSStackView(views: [pairingCode, text])
        content.orientation = .horizontal
        // The code is a block; the text beside it starts at its first line.
        content.alignment = .top
        content.distribution = .fill
        content.spacing = Design.Spacing.large

        NSLayoutConstraint.activate([
            pairingCode.widthAnchor.constraint(equalToConstant: PairingCardLayout.codeSide),
            pairingCode.heightAnchor.constraint(equalTo: pairingCode.widthAnchor),
            pairingDetail.widthAnchor.constraint(equalTo: text.widthAnchor),
            identityDetail.widthAnchor.constraint(equalTo: text.widthAnchor),
            identitySuccessor.widthAnchor.constraint(equalTo: text.widthAnchor),
            // The code is a wrapping label too, so it is stated like the others rather than left
            // to hug: left to itself it took the column in a tree laid out once and its own width
            // in a window. The line is leading-aligned either way, so stating it changes no pixel
            // and settles the layout.
            identityCode.widthAnchor.constraint(equalTo: text.widthAnchor)
        ])
        pairingCode.setContentHuggingPriority(.required, for: .horizontal)
        pairingCode.setContentCompressionResistancePriority(.required, for: .horizontal)

        return SettingsCard(rows: [SettingsUI.fullRow(content)])
    }

    enum PairingCardLayout {
        /// The side the card gives the pairing code, which is also the side the image is drawn
        /// at — the plate `PairingCodeImage` draws *is* the quiet zone, so the plate is never
        /// wider than the code needs, and drawing at the displayed size keeps the modules from
        /// being resampled on the way down.
        ///
        /// 49 modules (41 plus the four-module quiet zone on each side) at 3.4 points each, so
        /// nearly 7 pixels per module on a 2x display against the 3.02 that
        /// `PairingCodeImageTests` measured as the floor for a tilted, softened decode.
        static let codeSide: CGFloat = 168
    }

    /// What the hero's "?" carries: the two things a person is entitled to read before they scan
    /// a code that grants owner access, and neither of which is a control's caption.
    private static var pairingHelp: HelpTopic {
        HelpTopic(
            title: L10n.string("Pairing this Mac"),
            paragraphs: [
                L10n.string(
                    "Only scan this owner code on a device you control. It can access every chat "
                        + "on this Mac. The code expires after one successful pairing; that "
                        + "device stays paired until you revoke it here."
                ),
                RemoteIdentityCardPresentation.explanation
            ]
        )
    }

    /// The two operations that change the certificate, and what each of them costs.
    private static var identityHelp: HelpTopic {
        HelpTopic(
            title: L10n.string("Rotate or reset this Mac’s identity"),
            paragraphs: [
                L10n.string(
                    "Prepare mints the next certificate and announces it over the connection "
                        + "your devices already trust. Activate switches to it, and a device "
                        + "that has connected since the announcement keeps working."
                ),
                L10n.string(
                    "Resetting throws the certificate away and mints a new one. Every paired "
                        + "device has to scan the new pairing code before it can connect again."
                )
            ]
        )
    }

    /// The one sentence about owner access that used to be a row of its own under Sharing.
    private static var ownDevicesHelp: HelpTopic {
        HelpTopic(
            title: L10n.string("Your own devices"),
            paragraphs: [
                L10n.string("The QR code is owner access."),
                L10n.string(
                    "A paired device can see and manage your chats, send prompts, and review "
                        + "permission requests."
                )
            ]
        )
    }

    /// How somebody else gets one chat, which is not a setting on this page.
    private static var otherPeopleHelp: HelpTopic {
        HelpTopic(
            title: L10n.string("Other people"),
            paragraphs: [
                L10n.string("Use Share Chat… from that chat’s ⋯ menu."),
                L10n.string(
                    "It grants only the selected chat, with view, collaboration and approval "
                        + "rights chosen separately. The invitation points at a way in above, so "
                        + "the person needs the Threading app and a way onto that network."
                )
            ]
        )
    }

    // MARK: - Ways In

    /// The ways in as one list: the two doors, and the service when this build offers it.
    private func waysInCard() -> SettingsCard {
        var rows: [NSView] = [networkFeature(), tailnetFeature()]
        if hostedDirectIsOffered { rows.append(hostedFeature()) }
        return SettingsCard(rows: rows)
    }

    /// This network, with what the LAN listeners announce and the VPN that reaches them.
    ///
    /// The announcement belongs to this way in and to no other: only the LAN listeners carry it,
    /// and only a Mac on the same network can be woken by one. "Through a VPN" is the same way in
    /// reached from a tunnel, so it is a line inside it rather than a row of its own, and keeps
    /// its own four lines behind its "?".
    private func networkFeature() -> NSView {
        let feature = SettingsUI.feature(
            symbol: "wifi",
            title: RemoteAccessWayIn.thisNetwork.title,
            subtitle: RemoteAccessWayIn.thisNetwork.promise,
            help: Self.help(for: .thisNetwork),
            badge: networkBadge,
            control: thisNetworkToggle,
            detail: [
                networkFacts,
                SettingsUI.subrow(
                    title: "Announce on this network",
                    subtitle: "Lets a paired iPhone find this Mac after its address changes.",
                    help: Self.announcementHelp,
                    control: discoveryToggle
                ),
                SettingsUI.subrow(
                    title: RemoteAccessWayIn.throughAVPN.title,
                    subtitle: RemoteAccessWayIn.throughAVPN.promise,
                    help: Self.help(for: .throughAVPN),
                    localizes: false
                )
            ],
            // The copy arrives already localized from `RemoteAccessWayIn`, so the row must not
            // look it up a second time: under a translated build that lookup takes the Swedish
            // sentence as a key and finds nothing.
            localizes: false,
            accessibilityIdentifier: Identifier.wayIn(.thisNetwork)
        )
        adopt(feature, as: .thisNetwork)
        return feature
    }

    /// Tailscale, with the browser option that publishes this Mac's tailnet name.
    ///
    /// Serve is a sub-option and not a way in: the phone reaches this Mac at the tailnet address
    /// the listener binds, with the certificate it pinned. What Serve buys is the one thing a
    /// pinned self-signed identity cannot give a *browser* — a publicly trusted certificate for
    /// the `*.ts.net` name — and what it costs is a public certificate-transparency entry naming
    /// this Mac and the tailnet, which is why the cost is one press from its switch.
    private func tailnetFeature() -> NSView {
        // A plain run rather than a control group: the detail column gives every line its whole
        // width, and the button keeps its own at the leading edge.
        let remedy = NSStackView(views: [tailscaleServeRemedyButton])
        remedy.orientation = .horizontal
        remedy.isHidden = true
        tailscaleServeRemedyRow = remedy
        let feature = SettingsUI.feature(
            symbol: "point.3.connected.trianglepath.dotted",
            title: RemoteAccessWayIn.tailscale.title,
            subtitle: RemoteAccessWayIn.tailscale.promise,
            help: Self.help(for: .tailscale),
            badge: tailnetBadge,
            control: tailscaleToggle,
            detail: [
                tailnetFacts,
                SettingsUI.subrow(
                    title: "Open in a browser on your tailnet",
                    subtitle: "Lets a browser on your tailnet open Threading without a "
                        + "certificate warning. The Threading app does not need this.",
                    help: HelpTopic(
                        title: L10n.string("Open in a browser on your tailnet"),
                        paragraphs: [
                            L10n.string(
                                "Turning it on publishes this Mac’s name and your tailnet name in "
                                    + "public certificate logs."
                            )
                        ]
                    ),
                    control: tailscaleServeToggle
                ),
                serveFacts,
                remedy
            ],
            localizes: false,
            accessibilityIdentifier: Identifier.wayIn(.tailscale)
        )
        adopt(feature, as: .tailscale)
        return feature
    }

    /// Hosted Direct: the service that introduces the phone to this Mac from anywhere. It has no
    /// switch, because turning it off is not undone by turning it on — removing it revokes every
    /// paired iPhone's hosted access — so its row offers the step it needs, and its removal is an
    /// action inside it that asks first.
    private func hostedFeature() -> NSView {
        let feature = SettingsUI.feature(
            symbol: "icloud",
            title: "Hosted Direct",
            subtitle: "Threading’s service connects them and relays encrypted traffic when needed.",
            help: Self.hostedHelp,
            badge: hostedBadge,
            control: hostedControls,
            detail: [hostedFacts, hostedActions],
            accessibilityIdentifier: Identifier.wayIn(.threadingDirect)
        )
        adopt(feature, as: .threadingDirect)
        return feature
    }

    /// Keeps a way in's row, and hands what the person does with it to `personToggled`.
    private func adopt(_ feature: SettingsFeatureView, as wayIn: RemoteAccessWayIn) {
        features[wayIn] = feature
        feature.onToggle = { [weak self] expanded in self?.personToggled(wayIn, expanded) }
    }

    /// The four questions a way in answers, plus whatever else it has to say, behind its "?".
    ///
    /// The four lines are never optional and always in the same order and the same words. They
    /// are behind a press rather than on the page, one press from the name they belong to and in
    /// the button's accessibility help for a reader who presses nothing.
    static func help(for wayIn: RemoteAccessWayIn) -> HelpTopic {
        HelpTopic(
            title: wayIn.title,
            lines: wayIn.disclosure.lines.map {
                HelpTopic.Line(term: $0.question, detail: $0.answer)
            },
            paragraphs: wayIn.note.map { [$0] } ?? []
        )
    }

    /// Hosted Direct is the service and Threading Direct the way in it carries, so its "?" answers
    /// the way in's four questions under the name the row shows.
    private static var hostedHelp: HelpTopic {
        HelpTopic(
            title: L10n.string("Hosted Direct"),
            lines: RemoteAccessWayIn.threadingDirect.disclosure.lines.map {
                HelpTopic.Line(term: $0.question, detail: $0.answer)
            },
            paragraphs: [
                L10n.string(
                    "It then prefers a direct encrypted connection. TURN is used only when direct "
                        + "network traversal cannot connect."
                )
            ]
        )
    }

    /// The exact payload of the announcement. A broadcast is visible to everyone on the network,
    /// so the person switching it on is entitled to read exactly what leaves this Mac — which is
    /// why it is one press away and complete, and not four lines of the page for everybody who
    /// has already decided.
    private static var announcementHelp: HelpTopic {
        HelpTopic(
            title: L10n.string("Announce on this network"),
            paragraphs: [
                L10n.string(
                    "Broadcasts an opaque name, this Mac’s id, its protocol version and its "
                        + "certificate fingerprint, so a paired iPhone can find this Mac "
                        + "after its address changes. Never the computer name and never your "
                        + "name, and pairing still needs the code."
                )
            ]
        )
    }

    /// The Hosted Direct row's controls. Configured only in a build that offers Hosted Direct,
    /// because the row that holds them exists only there, and again when the service behind the
    /// page changes how it signs in.
    private func configureHostedAccountControls() {
        hostedControls.orientation = .horizontal
        hostedControls.alignment = .centerY
        hostedControls.spacing = Design.Spacing.small
        hostedActions.orientation = .horizontal
        hostedActions.alignment = .centerY
        hostedActions.spacing = Design.Spacing.small
        hostedSpinner.setAccessibilityLabel(L10n.string("Connecting…"))
        hostedControls.addArrangedSubview(hostedSpinner)

        if hostedAnonymous {
            hostedEnableButton.title = L10n.string("Enable Hosted Access")
            hostedEnableButton.target = self
            hostedEnableButton.action = #selector(enableHostedAccess)
            hostedEnableButton.setAccessibilityIdentifier("settings.remote-access.hosted-enable")
            hostedControls.addArrangedSubview(hostedEnableButton)
            hostedUnlinkButton.title = L10n.string("Unlink")
            hostedUnlinkButton.target = self
            hostedUnlinkButton.action = #selector(unlinkHostedAccount)
            hostedUnlinkButton.setAccessibilityIdentifier("settings.remote-access.hosted-unlink")
            hostedActions.addArrangedSubview(hostedUnlinkButton)
        } else {
            hostedSignInButton.configure(target: self, action: #selector(signInHostedService))
            hostedSignInButton.setAccessibilityIdentifier("settings.remote-access.hosted-sign-in")
            hostedControls.addArrangedSubview(hostedSignInButton)
            hostedSignOutButton.title = L10n.string("Sign Out")
            hostedSignOutButton.target = self
            hostedSignOutButton.action = #selector(signOutHostedService)
            hostedSignOutButton.setAccessibilityIdentifier("settings.remote-access.hosted-sign-out")
            hostedActions.addArrangedSubview(hostedSignOutButton)
        }
        hostedDeleteAccountButton.title = hostedAnonymous
            ? L10n.string("Remove Hosted Access") : L10n.string("Delete Account")
        hostedDeleteAccountButton.target = self
        hostedDeleteAccountButton.action = #selector(deleteHostedServiceAccount)
        hostedDeleteAccountButton.setAccessibilityIdentifier(
            "settings.remote-access.hosted-delete-account"
        )
        hostedActions.addArrangedSubview(hostedDeleteAccountButton)
        // Set as action rows are: in the label's ink, the one that ends something in the negative
        // one — a plain button's resting grey read as disabled beside the red.
        for button in [hostedUnlinkButton, hostedSignOutButton, hostedDeleteAccountButton] {
            button.emphasis = .tertiary
            button.contentTintColor = button === hostedDeleteAccountButton
                ? Design.Status.negative : Design.Text.label
        }
    }

    // MARK: - Availability, Notifications and Sharing

    /// How long this Mac stays awake, over the line saying when it goes to sleep.
    ///
    /// "From anywhere" is true only while the Mac is awake, so the line is on every page whichever
    /// way in is on: a sleeping Mac answers nothing. It sits directly under the choice that
    /// rewrites it, so it reads as that choice's consequence.
    private func availabilityCard() -> SettingsCard {
        let live = SettingsUI.liveRow(
            title: "Keep this Mac awake",
            help: HelpTopic(
                title: L10n.string("Keep this Mac awake"),
                paragraphs: [
                    L10n.string(
                        "While Remote Access is on, so a phone away from home can reach it. The "
                            + "display still turns off."
                    ),
                    L10n.string(
                        "Plugged in keeps it awake on the power adapter and lets it sleep as usual "
                            + "on battery. Always keeps it awake on battery too, which uses charge "
                            + "while the Mac sits idle."
                    ),
                    L10n.string(
                        "Closing a laptop’s lid, choosing Sleep, or a critical battery still puts "
                            + "it to sleep. Nothing is held while Remote Access is off."
                    )
                ]
            ),
            control: keepAwakeControl
        )
        live.status.setAccessibilityIdentifier(Identifier.sleepStatus)
        live.hint.setAccessibilityIdentifier(Identifier.sleepStatusHint)
        sleepStatus = live.status
        sleepHint = live.hint
        applySleepLine()
        return SettingsCard(rows: [live.row])
    }

    private func notificationsCard() -> SettingsCard {
        SettingsCard(rows: [
            SettingsUI.row(
                title: "Quiet while you use this Mac",
                subtitle: "Routine alerts stay off your devices for this long after your last input.",
                help: HelpTopic(
                    title: L10n.string("Quiet while you use this Mac"),
                    paragraphs: [
                        L10n.string(
                            "Input in any app counts, and locking the screen ends the wait at "
                                + "once. Off never holds alerts back because this Mac is in use."
                        ),
                        // Sending needs a chat — the recipient, the tap target and consent are
                        // all a chat's — so the page points at the tab rather than growing a
                        // second sender of its own.
                        L10n.string(
                            "To test a notification, choose Push Test from the + in a chat’s "
                                + "panel. It sends from that chat to this Mac, your iPhone or "
                                + "both, and shows the chat’s latest agent request so you can "
                                + "send it again."
                        )
                    ]
                ),
                control: macActivityWindowPopUp
            )
        ])
    }

    private func sharingCard() -> SettingsCard {
        SettingsCard(rows: [
            SettingsUI.row(
                title: "New shared chats",
                subtitle: "Collaborative lets everyone with reply access send. Focused starts "
                    + "with the Mac owner in control.",
                help: HelpTopic(
                    title: L10n.string("New shared chats"),
                    paragraphs: [L10n.string("You can switch a live chat at any time.")]
                ),
                control: inputControlDefault
            ),
            SettingsUI.row(
                title: "Reports from your phone",
                subtitle: "Shake to report, then Send to Mac, starts a chat here while you are "
                    + "away from it.",
                help: HelpTopic(
                    title: L10n.string("Reports from your phone"),
                    paragraphs: [
                        L10n.string(
                            "Its own workspace keeps that chat out of the checkout you left "
                                + "open. Available for a Git project whose agent has session "
                                + "tools."
                        )
                    ]
                ),
                control: phoneReportWorkspacePopUp
            )
        ])
    }

    /// The paired devices, each with its Revoke, and where their credentials are kept.
    private func pairedDevicesCard() -> SettingsCard {
        let credentialStorage = RemoteCredentialStoragePresentation.resolve(
            isShellReachable: credentialStorageIsShellReachable
        )
        return SettingsCard(rows: [
            pairedDevicesStack,
            SettingsUI.detailRow(
                symbol: "key.fill",
                title: credentialStorage.title,
                detail: credentialStorage.detail,
                localizes: false
            )
        ])
    }

    /// The operations that change this Mac's certificate, last on the page and one per row: the
    /// two that keep devices paired, then the one that unpairs every one of them.
    private func identityCard() -> SettingsCard {
        SettingsCard(rows: [
            SettingsUI.actionRow(button: identityPrepareButton),
            SettingsUI.actionRow(button: identityActivateButton),
            SettingsUI.actionRow(button: identityResetButton, tone: .destructive)
        ])
    }

    // MARK: - State

    @objc private func remoteAccessStatusDidChange(_ notification: Notification) {
        refresh()
        readWakeOnDemandFacts()
    }

    private func refresh() {
        copiedReset?.cancel()
        copiedReset = nil

        let coordinator = RemoteAccessCoordinator.shared
        apply(hostedAnonymous: hostedAnonymousOverride ?? coordinator.hostedUsesAnonymousEnrollment)
        let doors = doorsPresentation(coordinator)
        inputControlDefault.selectedIndex = RemoteInputControlDefault.allCases.firstIndex(
            of: AppSettings.shared.remoteInputControlDefault
        ) ?? 0
        apply(keepAwake: AppSettings.shared.remoteAccessKeepAwake)
        phoneReportWorkspacePopUp.selectItem(
            at: PhoneReportWorkspacePolicy.allCases
                .firstIndex(of: AppSettings.shared.phoneReportWorkspace) ?? 0
        )
        macActivityWindowPopUp.selectItem(
            at: MacNotificationActivityWindow.allCases.firstIndex(
                of: AppSettings.shared.remoteNotificationMacActivityWindow
            ) ?? 0
        )
        openLocallyButton.isHidden = coordinator.localURL == nil
        rebuildPairedDevices(coordinator.pairedOwnerDevices, error: coordinator.ownerDevicePersistenceError)
        if hostedDirectIsOffered { updateHostedAccount(coordinator) }
        apply(doors)
        apply(discoveryPresentation(coordinator))

        switch coordinator.status {
        case .disabled:
            updateConnection(RemoteStatusBadge(text: L10n.string("Off"), tone: .neutral), note: nil)
            updatePairing(
                title: L10n.string("Connect your iPhone"),
                detail: L10n.string(
                    "Turn on Remote Access. Threading starts a local mirror and answers on the "
                    + "ways in you have switched on below."
                ),
                action: L10n.string("Turn On Remote Access"),
                actionEnabled: true,
                prominent: true
            )

        case .starting:
            updateConnection(
                RemoteStatusBadge(text: L10n.string("Starting"), tone: .neutral), note: nil
            )
            updatePairing(
                title: L10n.string("Preparing your connection"),
                detail: L10n.string("This usually takes only a few seconds."),
                action: L10n.string("Starting…"),
                actionEnabled: false,
                prominent: false,
                busy: true
            )

        case .listening(let port):
            applyListeningState(
                connection: RemoteConnectionStatusPresentation.resolve(
                    statuses: doors.offeredStatuses,
                    localPort: port
                ),
                card: RemotePairingCardState.resolve(
                    ownerDevicePersistenceError: coordinator.ownerDevicePersistenceError,
                    pairingCodePayload: coordinator.pairingCodePayload,
                    wayIn: RemotePairingCardState.mostAdvanced(of: doors.offeredStatuses),
                    hasWayIn: coordinator.hasEnabledWayIn
                )
            )

        case .failed(let reason):
            // The reason is already a sentence with a remedy in it; a page that wrapped it in
            // "The private listener failed (portRangeInUse)" was printing a diagnostic token.
            updateConnection(
                RemoteStatusBadge(text: L10n.string("Couldn’t start"), tone: .negative),
                note: reason
            )
            updatePairing(
                title: L10n.string("Remote Access needs attention"),
                detail: L10n.string(
                    "Retry without leaving Settings. Existing launch links remain revoked."
                ),
                action: L10n.string("Try Again"),
                actionEnabled: true,
                prominent: true
            )
        }
    }

    /// What the ways in are doing, read from the coordinator once.
    ///
    /// Every value the page prints comes through here, which is what lets the render tests
    /// photograph a bound LAN address, a Mac with no interface and a firewall that may be
    /// swallowing connections without any of them existing on the machine running the test.
    private func doorsPresentation(
        _ coordinator: RemoteAccessCoordinator
    ) -> RemoteAccessDoorsPresentation {
        let isOn = AppSettings.shared.remoteAccessEnabled
        let doorState = coordinator.tailscaleDoorState
        let facts = coordinator.tailscaleHostFacts
        var statuses: [RemoteAccessWayIn: RemoteDoorStatus] = [:]
        var serve: RemoteDoorStatus?
        if isOn {
            statuses[.thisNetwork] = .thisNetwork(
                isEnabled: coordinator.isThisNetworkDoorEnabled,
                state: coordinator.thisNetworkDoorState,
                firewall: coordinator.listenerStatus.firewall
            )
            statuses[.tailscale] = .tailscale(
                isEnabled: coordinator.isTailscaleDoorEnabled,
                state: doorState,
                facts: facts
            )
            if hostedDirectIsOffered {
                statuses[.threadingDirect] = .threadingDirect(coordinator.hostedServiceState)
            }
            serve = .tailscaleServe(
                isEnabled: coordinator.isTailscaleServeEnabled,
                transport: coordinator.tailscaleServeStatus,
                readiness: coordinator.tailscaleServeReadiness
            )
        } else {
            for wayIn in RemoteAccessWayIn.allCases where wayIn != .throughAVPN
                && (wayIn != .threadingDirect || hostedDirectIsOffered) {
                statuses[wayIn] = .remoteAccessOff()
            }
            serve = .remoteAccessOff()
        }
        return RemoteAccessDoorsPresentation(
            isRemoteAccessOn: isOn,
            thisNetworkIsOn: coordinator.isThisNetworkDoorEnabled,
            tailscaleIsOn: coordinator.isTailscaleDoorEnabled,
            tailscaleServeIsOn: coordinator.isTailscaleServeEnabled,
            showsThreadingDirect: hostedDirectIsOffered
                && coordinator.canIssueHostedDeviceCredentials,
            statuses: statuses,
            serveStatus: serve,
            serveRemedy: RemoteDoorStatus.serveRemedy(coordinator.tailscaleServeReadiness),
            tailnetReadiness: .resolve(
                isEnabled: isOn && coordinator.isTailscaleDoorEnabled,
                facts: facts,
                doorState: doorState,
                doorStatus: statuses[.tailscale] ?? .remoteAccessOff()
            ),
            identity: .resolve(coordinator.identitySnapshot)
        )
    }

    /// What is being announced, and whether a connection could wake this Mac.
    ///
    /// Read from the coordinator in one place for the same reason `doorsPresentation` is: a
    /// hosted test must not register a Bonjour service and cannot put a sleep proxy on the
    /// developer's network, so the page renders a value the tests can hand it instead.
    private func discoveryPresentation(
        _ coordinator: RemoteAccessCoordinator
    ) -> RemoteDiscoveryPresentation {
        RemoteDiscoveryPresentation(
            isEnabled: coordinator.isDiscoveryEnabled,
            announcedName: coordinator.advertisedService?.name,
            wakeFacts: coordinator.wakeOnDemand
        )
    }

    /// Reads the two wake facts, when there is a reason to.
    ///
    /// Never on a timer, and not on every status change either: `wakeOnDemand` posts the same
    /// notification when it lands, so an unconditional refresh from the observer would ask again
    /// for every answer it received. The `lan` door's own state is the trigger, because a sleep
    /// proxy is a property of the network this Mac is attached to. `force` is the page becoming
    /// visible, which is a person looking at the answer rather than the network moving.
    private func readWakeOnDemandFacts(force: Bool = false) {
        let state = RemoteAccessCoordinator.shared.thisNetworkDoorState
        guard force || state != wakeFactsDoorState else { return }
        guard wakeFactsTask == nil else { return }
        wakeFactsDoorState = state
        wakeFactsTask = Task { [weak self] in
            await RemoteAccessCoordinator.shared.refreshWakeOnDemandFacts()
            guard let self else { return }
            self.wakeFactsTask = nil
            self.refresh()
        }
        applyNetworkFacts()
    }

    /// Reads when this Mac goes to sleep, once per visit to the page.
    ///
    /// Not on a timer and not on a power-source change: the line states both sources on a laptop,
    /// and the settings behind it change only in System Settings, which a person leaves this page
    /// to visit.
    private func readSleepFacts() {
        guard sleepFactsTask == nil else { return }
        sleepFactsTask = Task { [weak self] in
            let facts = await RemoteSleepProbe.read()
            guard let self else { return }
            self.sleepFactsTask = nil
            self.apply(facts)
        }
    }

    /// Renders the sleep line. An entry point a test drives, because no test can change what
    /// `pmset` says about the machine running it.
    func apply(_ sleep: RemoteSleepFacts) {
        lastSleep = sleep
        applySleepLine()
    }

    /// Selects a keep-awake choice and renders the sleep line against it. The control writes the
    /// setting before calling this; a test calls it directly so it never writes a preference.
    func apply(keepAwake: RemoteAccessKeepAwake) {
        lastKeepAwake = keepAwake
        keepAwakeControl.selectedIndex = RemoteAccessKeepAwake.allCases.firstIndex(of: keepAwake)
            ?? 0
        applySleepLine()
    }

    /// The fact, and under it what to do about it — in the caution ink when the fact is one a
    /// person should not skim past, such as a Mac that sleeps on its adapter.
    private func applySleepLine() {
        guard let sleepStatus, let sleepHint else { return }
        let line = RemoteDoorStatus.sleep(lastSleep, keepAwake: lastKeepAwake)
        sleepStatus.stringValue = line.fact
        sleepStatus.textColor = line.tone == .attention ? Design.Status.warning : Design.Text.secondary
        sleepHint.stringValue = line.hint ?? ""
        sleepHint.isHidden = line.hint == nil
    }

    /// Renders the ways in. The one entry point a test drives, for the same reason
    /// `applyListeningState` is: none of these states can be reached on a developer's machine
    /// on purpose.
    func apply(_ doors: RemoteAccessDoorsPresentation) {
        lastDoors = doors
        remoteAccessToggle.state = doors.isRemoteAccessOn ? .on : .off
        thisNetworkToggle.state = doors.thisNetworkIsOn ? .on : .off
        tailscaleToggle.state = doors.tailscaleIsOn ? .on : .off
        tailscaleServeToggle.state = doors.tailscaleServeIsOn ? .on : .off

        for (wayIn, badge) in [(RemoteAccessWayIn.thisNetwork, networkBadge), (.tailscale, tailnetBadge)] {
            let state = doors.status(of: wayIn)?.badge
                ?? RemoteStatusBadge(text: L10n.string("Off"), tone: .neutral)
            badge.apply(state)
            followAttention(wayIn, state)
        }
        applyNetworkFacts()
        tailnetFacts.update(Self.facts(for: .tailscale, status: doors.status(of: .tailscale)))
        applyServe()
        apply(doors.identity)
    }

    /// Opens one way in's row, or closes it, as the person would. Internal because a test
    /// photographing a way in's facts has to open it without a pointer, and the coordinator has
    /// nothing to say about what somebody is looking at. Hosted Direct is `.threadingDirect`, the
    /// way in it carries.
    func setExpanded(_ wayIn: RemoteAccessWayIn, _ expanded: Bool) {
        features[wayIn]?.setExpanded(expanded)
        personToggled(wayIn, expanded)
    }

    func isExpanded(_ wayIn: RemoteAccessWayIn) -> Bool {
        features[wayIn]?.isExpanded ?? false
    }

    /// Opens a way in when it needs the person — its badge says caution or worse — so the reason
    /// and the remedy are on screen without a click, and closes it again once it is working, if
    /// the page was what opened it. What the person opened or closed is theirs.
    private func followAttention(_ wayIn: RemoteAccessWayIn, _ badge: RemoteStatusBadge) {
        let needs = badge.tone == .caution || badge.tone == .negative
        needsPerson[wayIn] = needs
        guard let feature = features[wayIn] else { return }
        if needs {
            guard !feature.isExpanded, !closedDespiteAttention.contains(wayIn) else { return }
            feature.setExpanded(true)
            openedForAttention.insert(wayIn)
        } else {
            closedDespiteAttention.remove(wayIn)
            guard openedForAttention.remove(wayIn) != nil else { return }
            feature.setExpanded(false)
        }
    }

    private func personToggled(_ wayIn: RemoteAccessWayIn, _ expanded: Bool) {
        openedForAttention.remove(wayIn)
        if expanded {
            closedDespiteAttention.remove(wayIn)
        } else if needsPerson[wayIn] == true {
            closedDespiteAttention.insert(wayIn)
        }
    }

    /// A way in's facts: where it answers, or — when it answers nowhere — what it is doing and
    /// what to do about it. Nothing for a way in that is off; its badge already says so.
    static func facts(
        for wayIn: RemoteAccessWayIn,
        status: RemoteDoorStatus?
    ) -> [FactSheetView.Fact] {
        guard let status, status.tone != .off else { return [] }
        let tone: FactSheetView.Fact.Tone = status.tone == .attention ? .caution : .normal
        guard let address = status.boundAddress else {
            return [FactSheetView.Fact(
                label: L10n.string("Status"), value: status.text, detail: status.hint,
                tone: tone, identifier: Identifier.status(wayIn)
            )]
        }
        // A ready line's hint is the other addresses, which are a fact of their own below; an
        // attention line's hint is what may be stopping a phone, and rides with the address.
        var facts = [FactSheetView.Fact(
            label: L10n.string("Address"), value: address,
            detail: status.tone == .attention ? status.hint : nil,
            tone: tone, identifier: Identifier.address(wayIn)
        )]
        if !status.otherAddresses.isEmpty {
            facts.append(FactSheetView.Fact(
                label: L10n.string("Also"), value: status.otherAddresses.joined(separator: "\n"),
                identifier: Identifier.otherAddresses(wayIn)
            ))
        }
        return facts
    }

    /// The network's facts, and what its announcement is doing while the door is open.
    ///
    /// The positive wake line is drawn from `RemoteDiscoveryPresentation.Wake` and from nothing
    /// else, so "can wake this Mac" cannot be printed without both facts holding, which is the
    /// promise §15 of the transport plan says settings must not make on a network that cannot
    /// keep it.
    private func applyNetworkFacts() {
        let status = lastDoors.status(of: .thisNetwork)
        var facts = Self.facts(for: .thisNetwork, status: status)
        if let status, status.tone != .off {
            // Nothing registered is not a fact: the switch below says whether the announcement is
            // meant to be running.
            if let name = lastDiscovery.announcedName {
                facts.append(FactSheetView.Fact(
                    label: L10n.string("Announced as"), value: name,
                    identifier: Identifier.announcedName
                ))
            }
            facts.append(FactSheetView.Fact(
                label: L10n.string("Wake"),
                value: wakeFactsTask == nil ? lastDiscovery.wake.text : L10n.string("Checking…"),
                identifier: Identifier.wakeOnDemand
            ))
        }
        networkFacts.update(facts)
    }

    /// Serve's facts, and the admin-console page that fixes it when it failed for a reason a page
    /// can name.
    private func applyServe() {
        var facts: [FactSheetView.Fact] = []
        if let status = lastDoors.serveStatus, status.tone != .off {
            if let origin = status.boundAddress {
                facts = [FactSheetView.Fact(
                    label: L10n.string("Browser address"), value: origin,
                    identifier: Identifier.serveAddress
                )]
            } else {
                facts = [FactSheetView.Fact(
                    label: L10n.string("Status"), value: status.text, detail: status.hint,
                    tone: status.tone == .attention ? .caution : .normal,
                    identifier: Identifier.serveStatus
                )]
            }
        }
        serveFacts.update(facts)
        tailscaleServeRemedyURL = lastDoors.serveRemedy?.url
        tailscaleServeRemedyRow?.isHidden = lastDoors.serveRemedy == nil
        if let remedy = lastDoors.serveRemedy {
            tailscaleServeRemedyButton.title = remedy.title
            tailscaleServeRemedyButton.setAccessibilityLabel(remedy.title)
        }
    }

    /// Renders the announcement switch and the facts it decides. The other entry point a test
    /// drives.
    func apply(_ discovery: RemoteDiscoveryPresentation) {
        lastDiscovery = discovery
        discoveryToggle.state = discovery.isEnabled ? .on : .off
        applyNetworkFacts()
    }

    private func apply(_ identity: RemoteIdentityCardPresentation) {
        identityCode.stringValue = identity.pairingCode ?? ""
        identityCode.isHidden = identity.pairingCode == nil
        identityCaption.isHidden = identity.pairingCode == nil
        // Only a *reason* stays on the page. What the code is for is one press away behind the
        // hero's "?", where it is read once rather than every time somebody opens this page.
        let reason = identity.failure
            ?? (identity.pairingCode == nil ? RemoteIdentityCardPresentation.notMintedYet : nil)
        identityDetail.stringValue = reason ?? ""
        identityDetail.isHidden = reason == nil
        identitySuccessor.isHidden = identity.nextPairingCode == nil
        identitySuccessor.stringValue = identity.nextPairingCode.map {
            L10n.format(
                "A successor is announced and not in use yet: %@. Every device that has "
                    + "connected since then already trusts it.",
                $0
            )
        } ?? ""
        identityPrepareButton.isEnabled = identity.canPrepareRotation && identityTask == nil
        identityActivateButton.isEnabled = identity.canActivateRotation && identityTask == nil
        identityResetButton.isEnabled = identityTask == nil
    }

    /// Settings retains the page when the selected service changes. Rebuild only the Hosted
    /// Direct row's controls so its authentication stays in step with the service behind it.
    func apply(hostedAnonymous anonymous: Bool) {
        guard hostedDirectIsOffered, hostedAnonymous != anonymous else { return }
        hostedAnonymous = anonymous
        hostedAppleSignIn = anonymous ? nil : RemoteHostedAppleSignIn()
        hostedAccountError = nil
        for stack in [hostedControls, hostedActions] {
            for control in stack.arrangedSubviews {
                stack.removeArrangedSubview(control)
                control.removeFromSuperview()
            }
        }
        configureHostedAccountControls()
    }

    private func updateHostedAccount(_ coordinator: RemoteAccessCoordinator) {
        apply(
            hosted: .resolve(
                anonymous: hostedAnonymous,
                enrollmentIsOff: coordinator.hostedAnonymousEnrollmentIsDisabled
                    || !AppSettings.shared.remoteHostedEnrollmentEnabled,
                state: coordinator.hostedServiceState,
                isLinked: coordinator.hostedAccountLinked,
                canIssueCredentials: coordinator.canIssueHostedDeviceCredentials,
                error: hostedAccountError
            ),
            // A running account task is the sign-in or sign-out exchange; `.connecting` is the
            // service itself coming up. Both are work in progress beside controls that went quiet.
            isBusy: hostedAccountTask != nil || coordinator.hostedServiceState == .connecting
        )
    }

    /// Renders the Hosted Direct row. An entry point a test drives: a full pilot, an outage and a
    /// revoked enrollment are none of them states a developer's Mac reaches on purpose.
    func apply(hosted: RemoteHostedPresentation, isBusy: Bool = false) {
        guard hostedDirectIsOffered else { return }
        hostedBadge.apply(hosted.badge)
        var facts: [FactSheetView.Fact] = []
        if let status = hosted.status {
            facts.append(FactSheetView.Fact(
                label: L10n.string("Status"), value: status, identifier: Identifier.hostedStatus
            ))
        }
        if let account = hosted.account {
            facts.append(FactSheetView.Fact(
                label: L10n.string("Account"), value: account, detail: hosted.accountHint,
                identifier: Identifier.hostedAccount
            ))
        }
        hostedFacts.update(facts)
        hostedSpinner.isAnimating = isBusy

        let idle = hostedAccountTask == nil
        if hostedAnonymous {
            hostedEnableButton.isHidden = hosted.action != .enable && hosted.action != .enterInvitation
            hostedEnableButton.title = hosted.action == .enterInvitation
                ? L10n.string("Enter Pilot Invitation…") : L10n.string("Enable Hosted Access")
            hostedEnableButton.isEnabled = idle
            hostedUnlinkButton.isHidden = !hosted.canUnlink
            hostedUnlinkButton.isEnabled = idle
        } else {
            hostedSignInButton.isHidden = hosted.action != .signIn
            hostedSignInButton.isEnabled = idle
            hostedSignOutButton.isHidden = !hosted.canSignOut
            hostedSignOutButton.isEnabled = idle
        }
        hostedDeleteAccountButton.isHidden = hosted.removal == nil
        hostedDeleteAccountButton.isEnabled = idle
        hostedActions.isHidden = hostedActions.arrangedSubviews.allSatisfy(\.isHidden)
        followAttention(.threadingDirect, hosted.badge)
    }

    @objc private func signInHostedService() {
        guard hostedDirectIsOffered, hostedAccountTask == nil, let window = view.window,
              let hostedAppleSignIn else { return }
        hostedAccountError = nil
        refresh()
        hostedAccountTask = Task { [weak self] in
            guard let self else { return }
            do {
                let authorization = try await hostedAppleSignIn.authorize(from: window)
                try await RemoteAccessCoordinator.shared.signInHostedService(
                    identityToken: authorization.identityToken,
                    authorizationCode: authorization.authorizationCode,
                    rawNonce: authorization.rawNonce
                )
            } catch let error as ASAuthorizationError where error.code == .canceled {
                // Closing Apple's sheet is an ordinary cancellation, not a service failure.
            } catch {
                hostedAccountError = L10n.string("Sign in failed. Try again.")
            }
            hostedAccountTask = nil
            refresh()
        }
    }

    @objc private func signOutHostedService() {
        guard hostedDirectIsOffered, hostedAccountTask == nil else { return }
        hostedAccountError = nil
        refresh()
        hostedAccountTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await RemoteAccessCoordinator.shared.signOutHostedService()
            } catch {
                hostedAccountError = L10n.string("Sign out failed. Try again.")
            }
            hostedAccountTask = nil
            refresh()
        }
    }

    /// Linking happens on the owner's phone; leaving can happen here too. Paired devices keep
    /// working — only reaching this Mac through the account ends, until it is linked again.
    @objc private func unlinkHostedAccount() {
        guard hostedAccountTask == nil else { return }
        hostedAccountError = nil
        hostedAccountTask = Task { [weak self] in
            do {
                try await RemoteAccessCoordinator.shared.unlinkHostedAccount()
            } catch {
                self?.hostedAccountError = L10n.string("This Mac couldn’t leave the account. Try again.")
            }
            self?.hostedAccountTask = nil
            self?.refresh()
        }
        refresh()
    }

    @objc private func deleteHostedServiceAccount() {
        guard hostedDirectIsOffered, hostedAccountTask == nil else { return }
        let request = ConfirmationRequest(
            prompt: .deleteHostedServiceAccount,
            title: hostedAnonymous
                ? L10n.string("Remove hosted access?")
                : L10n.string("Delete hosted account?"),
            message: hostedAnonymous
                ? L10n.string(
                    "This revokes hosted access for every paired iPhone and removes this Mac’s "
                        + "service identity. Local chats and settings stay on this Mac."
                )
                : L10n.string(
                    "This permanently removes your Threading service account, revokes direct "
                        + "access for every paired iPhone, and signs this Mac out. Local chats and "
                        + "settings stay on this Mac."
                ),
            confirmTitle: hostedAnonymous
                ? L10n.string("Remove Hosted Access") : L10n.string("Delete Account")
        )
        guard ConfirmationAlert.ask(request) else { return }
        hostedAccountError = nil
        refresh()
        hostedAccountTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await RemoteAccessCoordinator.shared.deleteHostedServiceAccount()
            } catch {
                hostedAccountError = hostedAnonymous
                    ? L10n.string("Could not remove hosted access. Try again.")
                    : L10n.string("Account deletion failed. Try again.")
            }
            hostedAccountTask = nil
            refresh()
        }
    }

    @objc private func enableHostedAccess() {
        guard hostedAnonymous else { return }
        let coordinator = RemoteAccessCoordinator.shared
        var invitation: String?
        if coordinator.hostedServiceState == .unavailable("pilot-invitation") {
            guard case .text(let value) = TextPromptAlert.ask(RemotePilotInvitationPrompt.request) else { return }
            invitation = value
        }
        hostedAccountError = nil
        do {
            try coordinator.enableHostedAnonymousEnrollment(invitation: invitation)
        } catch {
            hostedAccountError = L10n.string("Could not enable hosted access. Try again.")
        }
        refresh()
    }

    /// Applies one coherent listening-state page: the header's state and the pairing card
    /// together.
    ///
    /// Both come from values a test can build, because both states this page needed fixing in —
    /// a door that failed and a door that is still coming up — take a live tailnet to reach, and
    /// what shipped was reviewed in neither.
    func applyListeningState(
        connection: RemoteConnectionStatusPresentation,
        card: RemotePairingCardState
    ) {
        // A working page says so in its badge, and the way in that works names its own address;
        // anything else has a sentence to explain it — once. When the pairing card already prints
        // that sentence as the reason it has no code, the header does not print it again above it.
        applyPairingCard(card)
        let note = connection.tone == .ready ? nil : connection.detail
        updateConnection(connection.badge, note: note == pairingDetail.stringValue ? nil : note)
    }

    private func applyPairingCard(_ state: RemotePairingCardState) {
        switch state {
        case .keychainUnavailable:
            updatePairing(
                title: L10n.string("Pairing unavailable"),
                detail: L10n.string(
                    "Threading could not read its paired-device Keychain item. It will not "
                        + "overwrite that item or issue a credential it cannot preserve."
                ),
                action: L10n.string("Pairing Unavailable"),
                actionEnabled: false,
                prominent: false
            )

        case .ready(let payload):
            updatePairing(
                title: L10n.string("Scan with your iPhone"),
                detail: L10n.string(
                    "Open Threading on iPhone, choose Pair a Mac, then scan this one-time code."
                ),
                action: L10n.string("Copy Pairing Link"),
                actionEnabled: true,
                prominent: false,
                pairingPayload: payload
            )

        case .noWayIn:
            updatePairing(
                title: L10n.string("No way in is switched on"),
                detail: L10n.string(
                    "Remote Access is on and nothing outside this Mac can reach it. Turn on "
                        + "This network, or Tailscale, to get a pairing code."
                ),
                action: L10n.string("Pairing Unavailable"),
                actionEnabled: false,
                prominent: false
            )

        case .connectionUnavailable(let reason):
            // The reason is the panel's own, not a pointer at a row below it: the way in's facts
            // state the fact and its remedy, and this is that sentence.
            updatePairing(
                title: L10n.string("Private connection unavailable"),
                detail: reason,
                action: L10n.string("Retry Connection"),
                actionEnabled: true,
                prominent: true
            )

        case .preparing(let detail):
            updatePairing(
                title: L10n.string("Preparing your pairing code"),
                detail: detail ?? L10n.string(
                    "The QR code appears here as soon as the selected connection is ready."
                ),
                action: L10n.string("Connecting…"),
                actionEnabled: false,
                prominent: false,
                busy: true
            )

        case .codeUnavailable:
            updatePairing(
                title: L10n.string("Pairing code unavailable"),
                detail: L10n.string(
                    "The connection is ready, but Threading could not build a pairing code for "
                        + "it. Retrying starts the connection again."
                ),
                action: L10n.string("Retry Connection"),
                actionEnabled: true,
                prominent: true
            )
        }
    }

    private func updateConnection(_ badge: RemoteStatusBadge, note: String?) {
        connectionBadge.apply(badge)
        connectionNote.stringValue = note ?? ""
        connectionNote.isHidden = note == nil
    }

    private func rebuildPairedDevices(
        _ devices: [RemoteAccessCoordinator.PairedOwnerDevice],
        error: String?
    ) {
        pairedDevicesStack.arrangedSubviews.forEach {
            pairedDevicesStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        pairedDeviceIDs = devices.map(\.id)

        if let error {
            addPairedDeviceRow(SettingsUI.row(
                title: L10n.string("Paired devices unavailable"),
                subtitle: error,
                localizes: false
            ))
            return
        }
        guard !devices.isEmpty else {
            // Under a "Paired Devices" caption, a row titled "Paired devices" said its name twice.
            addPairedDeviceRow(SettingsUI.row(
                title: L10n.string("No paired devices yet"),
                subtitle: L10n.string("Scan the code above with Threading on your iPhone."),
                localizes: false
            ))
            return
        }

        for (index, device) in devices.enumerated() {
            if index > 0 {
                let divider = SeparatorView()
                pairedDevicesStack.addArrangedSubview(divider)
                divider.leadingAnchor.constraint(
                    equalTo: pairedDevicesStack.leadingAnchor,
                    constant: Design.Spacing.inset
                ).isActive = true
                divider.trailingAnchor.constraint(
                    equalTo: pairedDevicesStack.trailingAnchor
                ).isActive = true
            }
            let button = ThemedButton(
                title: L10n.string("Revoke"),
                target: self,
                action: #selector(revokePairedDevice(_:))
            )
            button.tag = index
            button.setAccessibilityLabel(
                L10n.format("Revoke %@", device.displayName)
            )
            let date = device.lastSeenAt ?? device.pairedAt
            let detail = device.lastSeenAt == nil
                ? L10n.format("Paired %@", Self.relative.localizedString(
                    for: date,
                    relativeTo: Date()
                ))
                : L10n.format("Last seen %@", Self.relative.localizedString(
                    for: date,
                    relativeTo: Date()
                ))
            addPairedDeviceRow(SettingsUI.row(
                title: device.displayName,
                subtitle: detail,
                control: button,
                localizes: false
            ))
        }
    }

    private func addPairedDeviceRow(_ row: NSView) {
        pairedDevicesStack.addArrangedSubview(row)
        row.leadingAnchor.constraint(equalTo: pairedDevicesStack.leadingAnchor).isActive = true
        row.trailingAnchor.constraint(equalTo: pairedDevicesStack.trailingAnchor).isActive = true
    }

    private func updatePairing(
        title: String,
        detail: String,
        action: String,
        actionEnabled: Bool,
        prominent: Bool,
        busy: Bool = false,
        pairingPayload: String? = nil
    ) {
        pairingTitle.stringValue = title
        pairingSpinner.setAccessibilityLabel(title)
        pairingSpinner.isAnimating = busy
        pairingDetail.stringValue = detail
        pairingActionButton.title = action
        pairingActionButton.isEnabled = actionEnabled
        pairingActionButton.isProminent = prominent

        // Drawn at the side the card gives it: an `NSImage` scaled into an image view is
        // resampled, and a resampled module edge is the one thing this artwork cannot spare.
        let code = pairingPayload.flatMap {
            PairingCodeImage.make(for: $0, side: PairingCardLayout.codeSide)
        }
        pairingCode.image = code
        pairingCode.isHidden = code == nil
    }

    // MARK: - Actions

    @objc private func remoteAccessChanged() {
        RemoteAccessCoordinator.shared.setEnabled(remoteAccessToggle.state == .on)
        refresh()
    }

    /// The `lan` door. `vpn` is deliberately not selected with it: a tunnel into this network
    /// hands the phone an address inside it, so the LAN listener is what answers, and the `vpn`
    /// door is for the day a listener binds the tunnel's own address.
    @objc private func thisNetworkDoorChanged() {
        var doors = AppSettings.shared.remoteAccessDoors
        if thisNetworkToggle.state == .on {
            doors.insert(.lan)
        } else {
            doors.remove(.lan)
        }
        RemoteAccessCoordinator.shared.setDoors(doors)
        refresh()
    }

    /// Starts or stops the broadcast. Nothing else moves: the door stays open, the listener is
    /// not disturbed, and a phone already connected over it stays connected.
    @objc private func discoveryChanged() {
        RemoteAccessCoordinator.shared.setDiscoveryEnabled(discoveryToggle.state == .on)
        refresh()
    }

    @objc private func tailscaleDoorChanged() {
        RemoteAccessCoordinator.shared.setTailscaleDoorEnabled(tailscaleToggle.state == .on)
        refresh()
    }

    @objc private func tailscaleServeChanged() {
        RemoteAccessCoordinator.shared.setTailscaleServeEnabled(
            tailscaleServeToggle.state == .on
        )
        refresh()
    }

    /// Throws this Mac's certificate away and mints a new one. The one operation on this page
    /// that unpairs devices, so it says so in the words it will actually cost.
    @objc private func resetIdentity() {
        guard identityTask == nil else { return }
        let request = ConfirmationRequest(
            prompt: .resetRemoteAccessIdentity,
            title: L10n.string("Reset this Mac’s identity?"),
            message: L10n.string(
                "Threading mints a new certificate and a new pairing code. Every paired device "
                    + "stops trusting this Mac and has to scan the new code before it can "
                    + "connect again. Use Prepare Rotation instead if this Mac’s certificate is "
                    + "still working."
            ),
            confirmTitle: L10n.string("Reset Identity")
        )
        guard ConfirmationAlert.ask(request) else { return }
        runIdentityOperation { await RemoteAccessCoordinator.shared.resetIdentity() }
    }

    /// Mints the successor and announces it over the pinned channel, without presenting it. A
    /// phone connected since the announcement has already pinned it.
    @objc private func prepareIdentityRotation() {
        guard identityTask == nil else { return }
        runIdentityOperation { await RemoteAccessCoordinator.shared.prepareIdentityRotation() }
    }

    @objc private func activateIdentityRotation() {
        guard identityTask == nil else { return }
        let request = ConfirmationRequest(
            prompt: .activateRemoteAccessIdentityRotation,
            title: L10n.string("Switch to the new identity?"),
            message: L10n.string(
                "Every device that has connected to this Mac since the successor was announced "
                    + "keeps working without doing anything. A device that has not connected "
                    + "since then has to scan the new pairing code."
            ),
            confirmTitle: L10n.string("Switch")
        )
        guard ConfirmationAlert.ask(request) else { return }
        runIdentityOperation { await RemoteAccessCoordinator.shared.activateIdentityRotation() }
    }

    /// One task at a time, and the buttons state that while it runs. The operations themselves
    /// read and write files and import a container, which the coordinator already does off the
    /// main actor.
    private func runIdentityOperation(
        _ operation: @escaping @MainActor () async -> Result<
            RemoteHostFingerprint, RemoteIdentityFailure
        >
    ) {
        identityTask = Task { [weak self] in
            _ = await operation()
            guard let self else { return }
            identityTask = nil
            refresh()
        }
        refresh()
    }

    /// Recorded on the Mac and read again the next time a phone asks what is available, so a
    /// report already on its way keeps the answer it was given.
    @objc private func phoneReportWorkspaceChanged() {
        guard let value = phoneReportWorkspacePopUp.selectedItem?.representedValue
            as? PhoneReportWorkspacePolicy else { return }
        AppSettings.shared.phoneReportWorkspace = value
    }

    @objc private func macActivityWindowChanged() {
        guard let value = macActivityWindowPopUp.selectedItem?.representedValue
            as? MacNotificationActivityWindow else { return }
        AppSettings.shared.remoteNotificationMacActivityWindow = value
    }

    @objc private func openLocally() {
        guard let url = RemoteAccessCoordinator.shared.localURL else { return }
        NSWorkspace.shared.open(url)
    }

    /// Opens the admin-console page a Serve failure named. Only that page is ever offered, so
    /// arbitrary text in command output cannot steer the browser anywhere else.
    @objc private func openServeRemedy() {
        guard let tailscaleServeRemedyURL else { return }
        NSWorkspace.shared.open(tailscaleServeRemedyURL)
    }

    @objc private func pairingAction() {
        let coordinator = RemoteAccessCoordinator.shared

        if let payload = coordinator.pairingCodePayload {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(payload, forType: .string)
            pairingActionButton.title = L10n.string("Copied")
            pairingActionButton.isEnabled = false

            let reset = DispatchWorkItem { [weak self] in self?.refresh() }
            copiedReset = reset
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: reset)
            return
        }

        switch coordinator.status {
        case .disabled:
            coordinator.setEnabled(true)
        case .failed:
            restart()
        case .listening:
            coordinator.retryTransports()
        case .starting:
            break
        }
        refresh()
    }

    private func restart() {
        let coordinator = RemoteAccessCoordinator.shared
        coordinator.setEnabled(false)
        coordinator.setEnabled(true)
    }

    @objc private func revokePairedDevice(_ sender: ThemedButton) {
        guard pairedDeviceIDs.indices.contains(sender.tag),
              let device = RemoteAccessCoordinator.shared.pairedOwnerDevices.first(where: {
                  $0.id == pairedDeviceIDs[sender.tag]
              }) else { return }
        let request = ConfirmationRequest(
            prompt: .revokePairedDevice,
            title: L10n.format("Revoke %@?", device.displayName),
            message: L10n.string(
                "This device loses owner access immediately. Pair it again with a new code if "
                    + "you want to restore access."
            ),
            confirmTitle: L10n.string("Revoke")
        )
        guard ConfirmationAlert.ask(request) else { return }
        _ = RemoteAccessCoordinator.shared.revokeOwnerDevice(device.id)
        refresh()
    }

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    /// Accessibility identifiers, built once so a test and the page cannot spell them apart. A
    /// fact's identifier is the sheet's: `FactSheetView` prefixes it with `fact.` on the reading
    /// and adds `.detail` on the line under it.
    enum Identifier {
        /// The sentence under the header that explains a page that is not working.
        static let statusDetail = "settings.remote-access.status-detail"
        static let discoveryToggle = "settings.remote-access.discovery"
        static let announcedName = "settings.remote-access.announced-as"
        static let wakeOnDemand = "settings.remote-access.wake-on-demand"
        static let sleepStatus = "settings.remote-access.status.sleep"
        static let sleepStatusHint = "settings.remote-access.status-hint.sleep"
        static let keepAwakeControl = "settings.remote-access.keep-awake"
        static let identityCaption = "settings.remote-access.identity-caption"
        static let hostedStatus = "settings.remote-access.hosted-status"
        static let hostedAccount = "settings.remote-access.hosted-account"

        /// A way in's row: its disclosure, which opens it.
        static func wayIn(_ wayIn: RemoteAccessWayIn) -> String {
            "settings.remote-access.way-in.\(wayIn.identifierComponent)"
        }

        static func badge(_ wayIn: RemoteAccessWayIn) -> String {
            "settings.remote-access.badge.\(wayIn.identifierComponent)"
        }

        static func doorToggle(_ wayIn: RemoteAccessWayIn) -> String {
            "settings.remote-access.door.\(wayIn.identifierComponent)"
        }

        /// What a way in that answers nowhere is doing, with its remedy as the fact's detail.
        static func status(_ wayIn: RemoteAccessWayIn) -> String {
            "settings.remote-access.status.\(wayIn.identifierComponent)"
        }

        static func address(_ wayIn: RemoteAccessWayIn) -> String {
            "settings.remote-access.address.\(wayIn.identifierComponent)"
        }

        static func otherAddresses(_ wayIn: RemoteAccessWayIn) -> String {
            "settings.remote-access.also.\(wayIn.identifierComponent)"
        }

        /// The Serve sub-option. Not a way in, so it is named rather than derived from one.
        static let serveToggle = "settings.remote-access.tailscale-serve"
        static let serveStatus = "settings.remote-access.status.tailscale-serve"
        static let serveAddress = "settings.remote-access.address.tailscale-serve"
        static let serveRemedy = "settings.remote-access.tailscale-serve-remedy"
    }
}

private extension ThemedStatusBadge {
    /// A state the page resolved, in the badge's own tones.
    func apply(_ badge: RemoteStatusBadge) {
        text = badge.text
        switch badge.tone {
        case .positive: tone = .positive
        case .caution: tone = .caution
        case .neutral: tone = .neutral
        case .negative: tone = .negative
        }
    }
}
