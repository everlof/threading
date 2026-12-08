import AppKit
import ThreadingExtensionKit
import ThreadingRemoteKit

// MARK: - Shared Session Action Presentation

/// The one description of the surface a session can switch *to*.
///
/// The row menu and pane-header button are two entrances to the same relaunch. Keeping the
/// target title here means a native session cannot say "Claude Code UI" in one place and
/// "Terminal" in another, or leave the button pointing at the surface already on screen.
struct SessionSurfaceTogglePresentation: Equatable {
    static var nativeTitle: String { L10n.string("Native UI (Experimental)") }
    static let nativeSymbol = "bubble.left.and.text.bubble.right"
    static let originalSymbol = "terminal"

    let targetUsesNativeUI: Bool
    let title: String
    let symbolName: String

    init(session: AgentSession) {
        targetUsesNativeUI = !session.usesNativeUI
        title = Self.title(usesNativeUI: targetUsesNativeUI, kind: session.kind)
        symbolName = targetUsesNativeUI ? Self.nativeSymbol : Self.originalSymbol
    }

    static func title(usesNativeUI: Bool, kind: AgentKind) -> String {
        usesNativeUI ? nativeTitle : kind.originalUITitle
    }

    /// Whether this runtime has a surface to switch *to*.
    ///
    /// Both halves are required and neither is enough on its own: a runtime Threading cannot
    /// render has nothing to offer, and a runtime whose own terminal shows a *different*
    /// conversation must not be offered it. Cursor is the second case — its TUI and its ACP
    /// server keep separate chats — which is why the answer is a capability pair rather than
    /// `supportsNativeUI` alone. See `AgentCapabilities.terminalUI`.
    static func canSwitchSurface(_ kind: AgentKind) -> Bool {
        kind.supportsNativeUI && kind.supports(.terminalUI)
    }
}

// MARK: - Permission Mode Presentation

/// The one description of how much a conversation may do before it has to ask.
///
/// Three surfaces offer this same choice — the session row's menu, the opening composer's chip
/// and the reply composer's chip — and each had grown its own rows, its own wording for the
/// inherit item and its own copy of the symbol. That is exactly the split
/// `SessionSurfaceTogglePresentation` above exists to prevent: one setting cannot be allowed to
/// name the app-wide default one way in a menu and another way one click along.
///
/// What the three genuinely differ about is `Timing` — when a mode chosen here starts to
/// apply — so that is the only thing they pass in.
enum PermissionModePresentation {
    static let symbol = PermissionModeLabels.symbol

    /// What a chip says when *no* source can name a mode: no choice here, nothing in Settings,
    /// nothing in the agent's own configuration, and no conversation on this login to have
    /// observed one. It names where the decision is made because there is genuinely nothing else
    /// to name — the same last resort, reached the same way, as the model chip's "Agent's
    /// choice". Every other case names the posture and qualifies it below.
    static var agentSettingTitle: String { PermissionModeLabels.agentSettingTitle }

    /// The row offered when nothing here and nothing in Settings has chosen. It defers to the
    /// CLI's own configuration, which Threading cannot read, so it names where the decision is
    /// made rather than a mode.
    static var agentSettingRowTitle: String { PermissionModeLabels.agentSettingRowTitle }

    /// Marks the mode a session falls back to when it chooses nothing of its own.
    ///
    /// It replaces a row: the menu used to open with "Use Default (Auto)" above a list that
    /// then named Auto again, so the same posture appeared twice and the two rows meant subtly
    /// different things — one followed Settings, the other pinned today's value. Marking the
    /// mode where it already stands says both, in one place, in the same glance that reads what
    /// the mode does.
    static var defaultSuffix: String { PermissionModeMenuContent.defaultSuffix }

    /// A mode nothing configured, named because this agent ran in it before. Qualified apart
    /// from a configured one for the reason `ClaudeAccountLastRunPermissionMode` states: it is
    /// where the agent got to last time, not a setting anyone wrote. The model menu's
    /// `(last used)` says the same thing about the same kind of evidence.
    static var lastUsedSuffix: String { PermissionModeMenuContent.lastUsedSuffix }

    /// How the marked row qualifies where its mode came from.
    static func suffix(for source: ResolvedPermissionMode.Source) -> String {
        switch source {
        case .appDefault, .agentConfiguration: return defaultSuffix
        case .observedInThisConversation, .rememberedFromEarlierRun: return lastUsedSuffix
        }
    }

    /// The title of the row that carries `mode`, marked where it is the inherited answer.
    static func rowTitle(
        _ mode: AgentPermissionMode,
        for kind: AgentKind,
        inherited: ResolvedPermissionMode
    ) -> String {
        PermissionModeMenuContent.rowTitle(mode, for: kind,
            governingMode: inherited.governingMode,
            reportedMode: inherited.governingMode == nil ? inherited.mode : nil)
    }

    /// Names the mode that will actually apply, not only the one chosen on this surface.
    ///
    /// With no choice of its own the chip shows what the session inherits — the app-wide
    /// default, the agent's own configuration, or the posture a running agent is in this
    /// moment — and names where the decision goes whenever none of those can answer.
    ///
    /// **A remembered mode is not one of them** (`ResolvedPermissionMode.nameableMode`). What
    /// this login's last conversation ran in says nothing about what this one will start in, and
    /// a chip reading "Auto" over a session that will launch asking about every tool is the one
    /// failure this control cannot have. Where that is all there is, the honest answer is that
    /// the agent decides — and the tooltip still names the mode it last decided on.
    static func chipTitle(
        for kind: AgentKind,
        selected: AgentPermissionMode?,
        inherited: ResolvedPermissionMode
    ) -> String {
        PermissionModeMenuContent.chipTitle(for: kind, selected: selected,
            nameableMode: inherited.nameableMode)
    }

    /// What a chip's tooltip adds: the value is in the chip, and this says whose value it is.
    /// Nil where the chip carries the user's own choice, which needs no explaining.
    static func chipTooltip(
        for kind: AgentKind,
        selected: AgentPermissionMode?,
        inherited: ResolvedPermissionMode
    ) -> String? {
        guard selected == nil, let mode = inherited.mode else { return nil }
        let title = mode.displayName(for: kind)

        switch inherited.source {
        case .appDefault:
            return L10n.format("%@ — the default for new chats in Settings.", title)
        case .agentConfiguration:
            return L10n.format("%@ — this agent's own setting.", title)
        case .observedInThisConversation, .rememberedFromEarlierRun:
            return L10n.format(
                "%@ — what this agent last ran in. It decides again each launch.",
                title
            )
        }
    }

    /// The app-wide default new conversations inherit, read in one place so three surfaces
    /// cannot each reach for a different setting.
    @MainActor
    static var appDefault: AgentPermissionMode? { AppSettings.shared.defaultPermissionMode }

    /// When a mode chosen on a given surface starts to apply.
    enum Timing {
        /// The conversation does not exist yet, so the choice is simply what it launches with
        /// and there is nothing to say about a delay.
        case whenTheSessionStarts
        /// A live transport carries it to the running agent straight away.
        case immediately
        /// The transport states the mode again before each turn, so the next message runs in it.
        case withTheNextTurn
        /// Only the record changes. What the session row's item has always meant: the mode is
        /// stated in the flags of the process this configures at startup.
        case whenTheChatRestarts
    }

    /// The sentence a menu adds under its rows when choosing one changes the record and not the
    /// running agent. Nil where the choice lands where it says it does.
    static func note(for timing: Timing) -> String? {
        switch timing {
        case .whenTheSessionStarts, .immediately:
            nil
        case .withTheNextTurn:
            L10n.string("Applies from the next message.")
        case .whenTheChatRestarts:
            L10n.string("Applies the next time this chat starts.")
        }
    }

    /// What a live conversation is told when inherit is chosen and there is no app-wide default
    /// to resolve it to. The control channel names one mode and has no "return to what you were
    /// configured with", so the record is all that can change, and saying so is what keeps the
    /// chip from reading as a posture the agent never took.
    static var inheritRecordedOnly: String {
        L10n.string(
            "This chat keeps the permission mode it is running with. "
                + "The agent's own setting applies the next time it starts."
        )
    }

    /// The rows every surface offers: each mode once, with what it does and what it costs on
    /// this agent, and the inherited answer marked where it stands in that list.
    ///
    /// An inherited answer that **governs the next launch** is not a row of its own. It was, and
    /// it named a mode the list then repeated — a menu of seven items for six postures, in which
    /// the pair that named the same mode were the two rows hardest to tell apart. The marked row
    /// answers `nil`, which is what the row above it used to answer: choosing it leaves the
    /// session following whatever it was following rather than pinning a copy of that value
    /// today. Where nothing governs, a separate row appears and duplicates nothing — "Agent's
    /// Setting" is not one of the six.
    ///
    /// **Only a setting may be collapsed into that row.** This once marked whichever mode
    /// `inherited` named, including the two that merely *report* one — what this conversation got
    /// to, what this login last ran in. Nothing replays those, so choosing the marked row (or the
    /// mode it named, which answered the same `nil`) recorded no choice, emitted no
    /// `--permission-mode`, and started the session in the CLI's own fallback while the chip went
    /// on reading Auto. A report is now an ordinary row that pins: the checkmark sits on "Use
    /// Agent's Setting", the mode keeps its `(last used)` qualifier, and choosing it means it.
    ///
    /// Both `representedValue` and `onChoose` are filled, because the two kinds of caller read
    /// the answer differently — a `ChipView` reads the value back through its own `onSelect`,
    /// a presented menu runs the row's action. Passing no `onChoose` leaves the value the only
    /// answer, which is what the chips want.
    static func rows(
        for kind: AgentKind,
        selected: AgentPermissionMode?,
        inherited: ResolvedPermissionMode,
        timing: Timing,
        onChoose: ((AgentPermissionMode?) -> Void)? = nil
    ) -> [ThemedMenuEntry] {
        PermissionModeMenuContent.rows(for: kind, selected: selected,
            governingMode: inherited.governingMode,
            reportedMode: inherited.governingMode == nil ? inherited.mode : nil,
            note: note(for: timing), onChoose: onChoose)
    }
}

// MARK: - Conversation Speed Presentation

/// One vocabulary and one set of rows for speed before and after a conversation exists.
enum ConversationSpeedPresentation {
    /// A bolt is the **value**, not the category it belongs to. The session pane's corner card
    /// draws this same `bolt.fill` only while fast mode is on, so a chip that wears it beside
    /// the word "Standard" says the opposite of what it means — and contradicts the card in the
    /// same window, which shows no mark for exactly that state.
    static let fastSymbol = ConversationSpeedMenuContent.fastSymbol

    /// Everything that is not Fast takes the dial, which names the choice rather than one of its
    /// answers — the job `brain` does for effort and `hand.raised` for permission mode, neither
    /// of which is also one of its own rows. Deliberately not a dimmed or struck-through bolt:
    /// Standard is the ordinary state, and a crossed-out mark is a second thing to learn about
    /// it rather than a plainer way to say it. `gauge` rather than a second dial of our own:
    /// it is what the phone's speed menu has always drawn beside Standard.
    static let ordinarySymbol = ConversationSpeedMenuContent.ordinarySymbol

    static var followGeneralTitle: String { ConversationSpeedMenuContent.followGeneralTitle }
    static var followGeneralDetail: String { ConversationSpeedMenuContent.followGeneralDetail }
    static var standardTitle: String { ConversationSpeedMenuContent.standardTitle }
    static var fastTitle: String { ConversationSpeedMenuContent.fastTitle }
    static var standardDetail: String { ConversationSpeedMenuContent.standardDetail }
    static var fastDetail: String { ConversationSpeedMenuContent.fastDetail }

    /// Whether choosing inheritance can be applied to the process on this surface.
    enum Timing: Equatable {
        case whenTheSessionStarts
        case whileRunning
    }

    /// The mark and the words the chip shows, from one resolution rather than two that agree by
    /// inspection. The symbol is a fact about the value here, so a caller that could ask for
    /// them separately is a caller that could pair a bolt with "Standard" again.
    typealias ChipContent = ConversationSpeedMenuContent.ChipContent

    /// What the chip says the session will use.
    ///
    /// The same four sources, in the same order, as `AgentModels.effectiveFastMode` — and it
    /// asks that function rather than restating three of them. The two used to disagree about
    /// the fourth: a Claude conversation whose flag starts off *is* Standard, which
    /// `effectiveFastMode` has always resolved and this chip reported as "Agent's Setting",
    /// naming a place rather than the speed the session was about to run at.
    ///
    /// Nil survives only for a service tier this app cannot read — a Codex account whose
    /// `config.toml` names a tier that is neither Fast nor Standard — where naming either would
    /// be wrong. It takes the ordinary mark for the same reason it takes a place for a title:
    /// an unknown tier is not a claim that the session runs fast.
    @MainActor
    static func chip(
        selected: Bool?,
        kind: AgentKind,
        model: String?,
        account: AgentAccount?,
        projectDirectory: String? = nil
    ) -> ChipContent {
        let effective = AgentModels.effectiveFastMode(
            selected: selected,
            kind: kind,
            model: model,
            account: account,
            projectDirectory: projectDirectory,
            startupSpeed: AppSettings.shared.startupSpeed(for: kind)
        )
        return ConversationSpeedMenuContent.chip(effective: effective)
    }

    /// The words alone, for callers that are not configuring the chip.
    @MainActor
    static func chipTitle(
        selected: Bool?,
        kind: AgentKind,
        model: String?,
        account: AgentAccount?,
        projectDirectory: String? = nil
    ) -> String {
        chip(
            selected: selected,
            kind: kind,
            model: model,
            account: account,
            projectDirectory: projectDirectory
        ).title
    }

    /// Three rows because all three answers remain meaningfully different even when General
    /// currently says Standard or Fast: following General should follow a later change, while
    /// an explicit conversation override should not.
    @MainActor
    static func rows(
        selected: Bool?,
        kind: AgentKind,
        timing: Timing
    ) -> [ThemedMenuEntry] {
        let followDetail = ConversationSpeedMenuContent.followGeneralDetail(
            startupSpeed: AppSettings.shared.startupSpeed(for: kind),
            whileRunning: timing == .whileRunning)

        return ConversationSpeedMenuContent.rows(selected: selected,
            inheritTitle: followGeneralTitle, inheritDetail: followDetail)
    }

    /// A provider-owned setting has no generic live reset request. Record inheritance now and
    /// state when it can become true instead of making the running process appear to change.
    static var inheritRecordedOnly: String {
        L10n.string(
            "This chat keeps the speed it is running with. "
                + "The agent's own setting applies the next time it starts."
        )
    }
}

// MARK: - Share Link Grants

/// The three links Share Chat can put on the clipboard, and what each one hands out.
///
/// They existed only as three button titles and a `switch` on the button *index*, which put the
/// two facts a person actually decides between — what the holder may do, and what they still may
/// not — in no place the dialog could show them. "Collaborator + Approval" is a permission model
/// stated as a button label; nobody reads it as "may let the agent run commands without me".
/// Naming the grant is what lets the sheet print it beside the button that hands it out, and
/// what replaces the index arithmetic with a case.
enum ShareLinkGrant: CaseIterable {
    /// Watch, and nothing else.
    case view
    /// Watch and drive, but permission requests still come back to the owner.
    case collaborate
    /// Watch, drive, and answer permission requests in the owner's place.
    case collaborateAndApprove

    var capability: RemoteCapability {
        switch self {
        case .view: .view
        case .collaborate, .collaborateAndApprove: .interact
        }
    }

    var canApprovePermissions: Bool { self == .collaborateAndApprove }

    /// A chat that has never run has nothing to watch, and a viewer cannot wake it — only a
    /// participant who may act can. So this is the one grant that waits for a running session.
    var requiresRunningSession: Bool { self == .view }

    /// The button, which says what pressing it *does* — it copies a link rather than sharing
    /// there and then, and every one of the three had to admit that or none of them could.
    var buttonTitle: String {
        switch self {
        case .view: L10n.string("Copy View-Only Link")
        case .collaborate: L10n.string("Copy Collaborator Link")
        case .collaborateAndApprove: L10n.string("Copy Collaborator + Approval Link")
        }
    }

    /// The grant's name in the sheet's own words, directly above the button that grants it.
    var name: String {
        switch self {
        case .view: L10n.string("View only")
        case .collaborate: L10n.string("Collaborator")
        case .collaborateAndApprove: L10n.string("Collaborator + approval")
        }
    }

    /// One line, phrased as what the holder can do and then what they still cannot — the second
    /// half being the part a title can never carry.
    var summary: String {
        switch self {
        case .view:
            L10n.string(
                "Follows this chat as it happens. Cannot type, cannot send a prompt, and cannot "
                    + "answer a permission request."
            )
        case .collaborate:
            L10n.string(
                "Everything a viewer can do, and can also type in the terminal and send prompts. "
                    + "Permission requests still come to you."
            )
        case .collaborateAndApprove:
            L10n.string(
                "Everything a collaborator can do, and can also answer permission requests — "
                    + "letting the agent run commands and change files without asking you."
            )
        }
    }

    /// Shown under the grant when this session cannot offer it yet, in place of a button that
    /// is merely dimmed and unexplained.
    static var unavailableUntilRunning: String {
        L10n.string("Start this chat first — watching alone never starts an agent.")
    }
}

enum ShareSheetDefaults {
    static let accessoryWidth: CGFloat = 420
}

/// Sharing is deliberately host-owned: capability grants, revocation, invite expiry and the
/// route's reachability cannot be replaced by an extension presentation.
@MainActor
enum ShareInvitationText {
    static var guidance: String { L10n.string("Open in the Threading app.") }

    static func pasteboard(for shareURL: URL) -> String {
        if RemoteInvitationWebLink.appPayload(from: shareURL.absoluteString) != nil {
            return RemoteInvitationShare.text(shareURL: shareURL, guidance: guidance)
        }
        guard let link = RemoteConnectionLink(url: shareURL) else { return shareURL.absoluteString }
        let origin = AppSettings.shared.remoteHostedServiceEnvironment == .development
            ? RemoteInvitationWebLink.developmentOrigin : RemoteInvitationWebLink.productionOrigin
        return RemoteInvitationWebLink.url(appPayload: link.appOpenPayload, origin: origin)?.absoluteString
            ?? link.appOpenPayload
    }

    /// Keep the complete invitation in one item. URL-aware destinations can import its fragment
    /// directly, while text-only destinations receive the identical link.
    static func copy(_ shareURL: URL, to pasteboard: NSPasteboard = .general) {
        let text = self.pasteboard(for: shareURL)
        let item = NSPasteboardItem()
        item.setString(text, forType: .URL)
        item.setString(text, forType: .string)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }
}

@MainActor
enum ShareChatSheet {
    private static var preparation: Task<Void, Never>?

    static func run(for sessionID: SessionID) {
        guard preparation == nil,
              let session = ProjectStore.shared.session(withID: sessionID) else { return }
        let form = ShareChatOptionsView(isRunning: AgentRuntime.shared.isRunning(sessionID: sessionID))
        let alert = ConfirmationAlert.makeAlert(request(
            chatTitle: session.displayTitle,
            isRunning: AgentRuntime.shared.isRunning(sessionID: sessionID),
            hosted: RemoteAccessCoordinator.shared.hostedServiceState == .ready,
            hostedDirectIsOffered: AppSettings.shared.hostedDirectIsOffered,
            accessory: form
        ))
        alert.initialFirstResponder = form.role
        alert.shouldChooseButton = { index in
            guard index == 0 else { preparation?.cancel(); return true }
            guard preparation == nil else { return false }
            let grant = form.selectedGrant
            form.setPreparing(true)
            preparation = Task { @MainActor in
                defer { preparation = nil }
                let result = await RemoteAccessCoordinator.shared.prepareSessionShare(
                    for: sessionID, capability: grant.capability,
                    canApprovePermissions: grant.canApprovePermissions
                )
                guard !Task.isCancelled else { return }
                switch result {
                case .success(let created):
                    ShareInvitationText.copy(created.url)
                    alert.dismiss()
                case .failure(let error):
                    form.setPreparing(false, error: error.localizedDescription)
                }
            }
            return false
        }
        alert.runModal()
        preparation?.cancel()
        alert.shouldChooseButton = nil
    }

    /// `hostedDirectIsOffered` decides whether the private-network sentence may point at Hosted
    /// Direct: a public build has no Hosted Direct row to enable, so it states the requirement
    /// and stops. See `BuildChannel.offersHostedDirect`.
    static func request(
        chatTitle: String, isRunning: Bool, hosted: Bool = false,
        hostedDirectIsOffered: Bool = AppInfo.buildChannel.offersHostedDirect,
        accessory: NSView? = nil
    ) -> ChoiceRequest {
        ChoiceRequest(
            prompt: .shareChatLink,
            title: L10n.format("Share “%@”", chatTitle),
            message: hosted
                ? L10n.string("Invite someone in the Threading app, from any network.")
                : hostedDirectIsOffered
                    ? L10n.string("Requires the Threading app and access to your Wi-Fi or tailnet. Enable Hosted Direct to invite someone outside your network.")
                    : L10n.string("Requires the Threading app and access to your Wi-Fi or tailnet."),
            options: [ConfirmationOption(title: L10n.string("Copy Link"))],
            style: .informational,
            accessory: accessory ?? grantsAccessory(isRunning: isRunning)
        )
    }

    static func grantsAccessory(isRunning: Bool) -> NSView {
        ShareChatOptionsView(isRunning: isRunning)
    }
}

/// A fixed-size permission form: two roles and one independent approval right. No session-sized
/// content is constructed here; network work begins only after the explicit copy action.
@MainActor
final class ShareChatOptionsView: NSView {
    let role = ThemedPopUp()
    private(set) var allowsApproval = false
    private let status = ShareChatOptionsView.label(" ")
    private lazy var approval = ThemedCheckbox(
        title: L10n.string("Allow approving agent requests"),
        changed: { [weak self] state in self?.allowsApproval = state == .on }
    )

    var selectedGrant: ShareLinkGrant {
        role.indexOfSelectedItem == 0 ? .view : (allowsApproval ? .collaborateAndApprove : .collaborate)
    }

    init(isRunning: Bool) {
        super.init(frame: .zero)
        role.addItem(ThemedMenuItem(title: L10n.string("View"), isEnabled: isRunning))
        role.addItem(ThemedMenuItem(title: L10n.string("Collaborate")))
        role.selectItem(at: isRunning ? 0 : 1)
        role.target = self
        role.action = #selector(roleChanged)
        role.setAccessibilityLabel(L10n.string("Access"))
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Design.Spacing.medium
        stack.translatesAutoresizingMaskIntoConstraints = false
        let descriptions = [
            isRunning
                ? L10n.string("View follows the chat. Collaborate also allows typing and sending prompts.")
                : L10n.string("Collaborators can start this chat and send prompts. View is available while the chat is running."),
            L10n.string("Approval lets the agent run commands and change files without asking you."),
            L10n.string("One person · This chat only · Accept within 24 hours\nAccess lasts until you choose Stop Sharing Chat.")
        ]
        stack.addArrangedSubview(role)
        stack.addArrangedSubview(Self.label(descriptions[0]))
        stack.addArrangedSubview(approval)
        stack.addArrangedSubview(Self.label(descriptions[1]))
        status.stringValue = descriptions[2]
        stack.addArrangedSubview(status)
        for view in stack.arrangedSubviews {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        stack.widthAnchor.constraint(equalToConstant: ShareSheetDefaults.accessoryWidth).isActive = true
        frame.size = NSSize(width: ShareSheetDefaults.accessoryWidth, height: stack.fittingSize.height)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor)
        ])
        roleChanged()
        layoutSubtreeIfNeeded()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setPreparing(_ preparing: Bool, error: String? = nil) {
        role.isEnabled = !preparing
        approval.isEnabled = !preparing && role.indexOfSelectedItem == 1
        status.stringValue = preparing ? L10n.string("Creating invitation…") : (error ?? " ")
        NSAccessibility.post(element: status, notification: .valueChanged)
    }

    @objc private func roleChanged() {
        approval.isEnabled = role.indexOfSelectedItem == 1
        if !approval.isEnabled { approval.state = .off; allowsApproval = false }
    }

    private static func label(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.applyFont(.subheading)
        label.textColor = Design.Text.secondary
        label.preferredMaxLayoutWidth = ShareSheetDefaults.accessoryWidth
        return label
    }
}

@MainActor
enum ShareTerminalSheet {
    private enum Grant: CaseIterable {
        case view
        case control

        var capability: RemoteCapability { self == .view ? .view : .interact }
        var title: String {
            switch self {
            case .view: return L10n.string("Copy View-Only Link")
            case .control: return L10n.string("Copy Full-Control Link")
            }
        }
    }

    static func run(for terminalID: TerminalID) {
        guard let terminal = ProjectStore.shared.terminal(withID: terminalID) else { return }
        let grants = Grant.allCases
        let chosen = ConfirmationAlert.choose(ChoiceRequest(
            prompt: .shareChatLink,
            title: L10n.format("Share “%@”", ProjectTerminalTitle.displayTitle(for: terminal)),
            message: L10n.string(
                "A view-only link can watch output while this shell is running. A full-control "
                    + "link can start the shell and run commands as your Mac user. The project "
                    + "folder is only the starting directory, not a security boundary. Neither "
                    + "grant can approve AI permissions or manage Threading."
            ),
            options: grants.map { grant in
                ConfirmationOption(
                    title: grant.title,
                    isEnabled: grant != .view
                        || ProjectTerminalRuntime.shared.isRunning(terminalID: terminalID)
                )
            },
            style: .informational
        ))
        guard let chosen, grants.indices.contains(chosen) else { return }
        switch RemoteAccessCoordinator.shared.createTerminalShare(
            for: terminalID,
            capability: grants[chosen].capability
        ) {
        case .success(let created):
            ShareInvitationText.copy(created.url)
        case .failure(let error):
            let unavailable = ThemedAlert()
            unavailable.messageText = L10n.string("This terminal cannot be shared yet")
            unavailable.informativeText = error.localizedDescription
            unavailable.alertStyle = .warning
            unavailable.runModal()
        }
    }
}

enum SessionActionMenuDefaults {
    static var attachmentsTitle: String { L10n.string("Attachments") }
    static let attachmentsSymbol = "paperclip"

    /// Opens the Keep Running guide. Beside Pin, because a pin is the switch it starts from;
    /// the same words as the `session.keepRunning` command's title.
    static var keepRunningTitle: String { L10n.string("Keep Running…") }
    static let keepRunningSymbol = "infinity"

    /// The submenu holding the set-once-and-leave configuration. Named here because the row
    /// menu and its tests must agree on where those items went.
    static var sessionOptionsTitle: String { L10n.string("Session Options") }

    /// The fold holding what a chat does when its provider refuses it. A **condition**, because
    /// the items under it are its alternative outcomes and a fold named after one of them would
    /// read as that one being switched on.
    static var limitRecoveryMenuTitle: String { L10n.string("When the Limit Is Reached") }

    /// **Not** the strip button's words, though it is the same behaviour. This is a standing
    /// option — what this chat will do the next time it is refused — and it is phrased as the
    /// outcome. The strip's control is an act performed on a refusal already in front of the
    /// user, and is phrased as an instruction; see `LimitEscapeStripStrings.waitForReset` for
    /// what sharing one name did to that row.
    static var limitRecoveryTitle: String { L10n.string("Continue at Reset") }

    /// The quiet answer, named by what it does for the reader rather than by the flag it sets:
    /// "Flag Only" describes the implementation, and the row above and below it describe outcomes.
    static var limitRecoveryFlagTitle: String { L10n.string("Stop and Wait for Me") }

    /// The ranked move. "Best" is `LimitEscapeRanking`'s word and the strip's, so one idea keeps
    /// one name across the two surfaces that offer it.
    static var limitRecoveryBestLoginTitle: String { L10n.string("Continue on the Best Login") }

    /// The chat's Inherit row when a company answers for it: what it follows, by name.
    static func limitRecoveryFollowTitle(_ companyName: String) -> String {
        L10n.format("Follow %@", companyName)
    }

    static func limitRecoveryFollowHelp(_ companyName: String) -> String {
        L10n.format("Continue on another %@ login when this one runs out.", companyName)
    }

    /// A checkout's Inherit row while companies switch. It cannot name one company: its chats
    /// may run on logins of several, and on logins of none, which follow Settings.
    static var limitRecoveryFollowCompaniesTitle: String {
        L10n.string("Follow Company or Settings")
    }

    static var limitRecoveryFollowCompaniesHelp: String {
        L10n.string("Each chat follows the company of its login, or Settings when its login is in none.")
    }

    /// One named login. Deliberately the same phrasing as the strip's button, because it is the
    /// same act — the difference is only that this one is decided in advance.
    static func limitRecoveryLoginTitle(_ accountName: String) -> String {
        L10n.format("Continue as %@", accountName)
    }

    /// The outcome each standing answer is offered under.
    ///
    /// Separate from `LimitRecoveryPolicy.title`, which is the sentence beside a Settings popup
    /// ("Answer the chooser and continue at reset"); a menu row is read in a column of sibling
    /// rows and wants the outcome in three words. A pinned login falls back to its stored handle
    /// here — the surfaces that hold an account list pass the display name through
    /// `limitRecoveryLoginTitle` instead, and they are the only ones that can ask.
    static func limitRecoveryChoiceTitle(_ policy: LimitRecoveryPolicy) -> String {
        switch policy {
        case .flagOnly:
            return limitRecoveryFlagTitle
        case .waitForReset:
            return limitRecoveryTitle
        case .resumeOnBestAccount:
            return limitRecoveryBestLoginTitle
        case .resumeVia(let accountID):
            return limitRecoveryLoginTitle(AccountPresentationLabels.name(for: accountID))
        }
    }

    static let limitRecoverySymbol = "clock.arrow.circlepath"

    /// The fold holding when this chat stops being spent.
    ///
    /// One word, and the same one the strip, the chip and Settings use: a curfew is a thing the
    /// user set, not a description of what happens under it. "End this session at…" would read
    /// as a command performed on press rather than a standing rule with a submenu, which is the
    /// distinction the fold beside it (`limitRecoveryMenuTitle`) was named for too.
    static var curfewMenuTitle: String { L10n.string("Curfew") }
}

// MARK: - Session Row Actions

/// The menu behind a session row's `⋯` hover button and its handlers. Split from the main
/// controller file purely for size; the menu targets the session in `actionSessionID`, set as
/// the menu opens.
extension ProjectSidebarViewController {

    /// Shows a row's actions beneath its hover button.
    ///
    /// Archiving is offered rather than deletion, since a session's conversation outlives the
    /// app and filing it away should not destroy anything.
    func showRowActions(for sessionID: SessionID, from anchor: NSView) {
        guard let session = projectStore.session(withID: sessionID) else { return }

        actionSessionID = sessionID
        presentSidebarMenu(sessionActionEntries(for: session), from: anchor)
    }

    /// The full set of session actions, shared by the row's `⋯` hover button, its right-click
    /// context menu, and the pane header's Context button so none can drift — a second entrance
    /// that offered fewer actions is exactly the kind of gap that grows silently.
    ///
    /// The caller sets `actionSessionID` first: every handler here reads it, and it is set as
    /// the menu is built, so whichever surface presents the menu targets the right session.
    func sessionActionEntries(for session: AgentSession) -> [ThemedMenuEntry] {
        let sessionID = session.id
        if let scheduled = scheduledMessageStore.scheduledStart(for: sessionID) {
            return [
                action(L10n.string("Start now"), symbol: "play.fill") { [weak self] in
                    guard let self else { return }
                    self.delegate?.projectSidebar(
                        self,
                        startScheduledMessageNow: scheduled.id
                    )
                },
                action(L10n.string("Edit"), symbol: "pencil") { [weak self] in
                    guard let self else { return }
                    self.delegate?.projectSidebar(
                        self,
                        editScheduledMessage: scheduled.id
                    )
                },
                action(L10n.string("Cancel schedule"), symbol: "xmark.circle") { [weak self] in
                    guard let self else { return }
                    self.delegate?.projectSidebar(
                        self,
                        cancelScheduledMessage: scheduled.id
                    )
                }
            ]
        }
        var configuration = SidebarSessionMenuContent.Configuration()
        configuration.isPinned = session.isPinned
        configuration.isSnoozed = session.isSnoozed(at: Date())
        configuration.isRunning = AgentRuntime.shared.isRunning(sessionID: sessionID)
        configuration.snoozeSubmenu = configuration.isSnoozed ? [] : snoozeEntries(for: session)
        configuration.closeShortcut = ShortcutOverrideStore.shared.shortcut(forID: AppCommands.ID.closeSession)
        configuration.renameShortcut = ShortcutOverrideStore.shared.shortcut(forID: AppCommands.ID.renameSession)
        configuration.actions.pin = { [weak self] in self?.togglePinnedClicked() }
        configuration.actions.unsnooze = { SessionSnoozeCenter.shared.unsnooze(sessionID) }
        configuration.actions.archive = { [weak self] in self?.archiveClicked() }
        configuration.actions.close = { [weak self] in self?.closeSessionClicked() }
        configuration.actions.closeWithoutAsking = { [weak self] in
            guard let self else { return }
            delegate?.projectSidebar(self, closeSession: sessionID, confirming: false)
        }
        configuration.actions.rename = { [weak self] in self?.renameSessionClicked() }
        configuration.sections.afterPin.append(action(
            SessionActionMenuDefaults.keepRunningTitle,
            symbol: SessionActionMenuDefaults.keepRunningSymbol,
            shortcut: ShortcutOverrideStore.shared.shortcut(forID: AppCommands.ID.keepRunning)
        ) { [weak self] in self?.presentKeepRunningGuide(for: sessionID) })

        if !session.usesNativeUI, session.kind.supports(.terminalUI) {
            configuration.sections.beforeGroups.append(action(
                L10n.string("Restart Terminal"), symbol: "arrow.clockwise") { [weak self] in
                guard let self else { return }
                self.delegate?.projectSidebar(self, restartTerminal: sessionID)
            })
        }

        // The middle of this menu was once a twelve-item unbroken run, so it now reads in
        // groups: side chats, then the appearance-and-conduct pair plus the folded options,
        // then identity-and-housekeeping. The fold takes what is set once and left alone;
        // Theme and Permission Mode stay top-level because they are reached for repeatedly.
        configuration.sections.sideChats = sideChatEntries(for: session)

        configuration.sections.appearance.append(sessionThemeEntry(for: sessionID))
        // Beside Theme rather than beside Mute: both of these are presentation — how this chat
        // looks, how it sounds — while Mute is delivery and lives in the fold below.
        configuration.sections.appearance.append(sessionSoundEntry(for: sessionID))
        if let permissionMode = permissionModeEntry(for: session) {
            configuration.sections.appearance.append(permissionMode)
        }
        // Beside Permission Mode because it is the same kind of choice — a launch value with a
        // third state, reached for when a chat's work changes — not set-once like the fold below.
        if let autoCompact = autoCompactEntry(for: session) {
            configuration.sections.appearance.append(autoCompact)
        }
        configuration.sections.appearance.append(sessionOptionsEntry(for: session))

        if let checkoutMove = checkoutMoveEntry(for: session) {
            configuration.sections.identityPrefix.append(checkoutMove)
        }
        // A session's folder is its project's checkout, so this is the same offer the project
        // row makes, made where the user already is. It leads the identity group because it is
        // the one item here that leaves the app.
        if let project = projectStore.executionProject(forSessionID: sessionID),
           let openIn = OpenInMenu.submenuEntry(for: .folder(project.folderURL)) {
            configuration.sections.identityPrefix.append(openIn)
        }
        // Absent rather than disabled when the agent is mid-turn or has no naming tool: a
        // greyed row here would be one more thing to read in a menu that already reads long,
        // and the reason it is unavailable is not something a disabled item could say.
        if canAskAgentToRename(sessionID) {
            configuration.sections.afterRename.append(action(
                L10n.string("Rename with Agent"), symbol: "sparkles") {
                [weak self] in
                self?.askAgentToRenameClicked()
            })
        }
        // Everything about this chat that is needed *elsewhere* — an id to resume by, a path
        // to grep — folded behind one Copy item; see `sessionCopyEntry`.
        let copyProject = projectStore.executionProject(forSessionID: sessionID)
        configuration.copyEntry = sessionCopyEntry(
            for: session,
            project: copyProject,
            transcriptURL: copyProject.flatMap { SessionTranscript.url(for: session, in: $0) }
        )
        if AppSettings.shared.remoteAccessEnabled {
            configuration.sections.identityTail.append(action(
                L10n.string("Share Chat…"), symbol: "square.and.arrow.up") {
                [weak self] in
                self?.shareSessionClicked()
            })
            if RemoteAccessCoordinator.shared.hasSessionShares(sessionID) {
                configuration.sections.identityTail.append(action(
                    L10n.string("Stop Sharing Chat"), symbol: "eye.slash") {
                    [weak self] in
                    self?.stopSharingSessionClicked()
                })
            }
        }
        if let move = moveToAccountEntry(for: session) { configuration.sections.identityTail.append(move) }
        if let cont = continueWithProviderEntry(for: session) { configuration.sections.identityTail.append(cont) }
        let isManager = ControlGrantStore.shared.isManager(sessionID)
        configuration.sections.identityTail.append(action(
            isManager ? L10n.string("Revoke Manager Role") : L10n.string("Make Manager"),
            symbol: isManager ? "person.3.sequence.fill" : "person.3",
            shortcut: ShortcutOverrideStore.shared.shortcut(
                forID: isManager ? AppCommands.ID.revokeManager : AppCommands.ID.makeManager
            )
        ) { [weak self] in self?.toggleManagerRoleClicked() })

        configuration.sections.destructive.append(action(
            L10n.string("Delete Session"), symbol: "trash",
            alternate: ThemedMenuAlternate(
                title: L10n.string("Delete Session Without Asking")
            ) { [weak self] in
                self?.removeSession(sessionID, confirming: false)
            }) { [weak self] in
            self?.deleteSessionClicked()
        })

        // The row's own identity, lowercased to match the sanitized snapshot IDs extensions
        // already hold.
        configuration.sections.destructive.append(contentsOf: extensionCommandEntries(
            placement: .sessionRow,
            context: ExtensionCommandContext(
                projectID: projectStore.project(forSessionID: sessionID)?
                    .id.uuidString.lowercased(),
                sessionID: sessionID.uuidString.lowercased()
            )
        ))
        return SidebarSessionMenuContent.entries(configuration)
    }

    /// Checkout ownership is shared by the row, its context menu and the pane header because all
    /// three consume this builder. Branches are labels only; every action retains the project's
    /// canonical path and lets `SessionCheckoutCoordinator` revalidate its worktree identity.
    private func checkoutMoveEntry(for session: AgentSession) -> ThemedMenuEntry? {
        guard session.managedWorkspace == nil,
              session.automationWorkspace == nil,
              let source = projectStore.project(forSessionID: session.id) else { return nil }
        guard source.executionHost == nil else { return nil }
        let sourceIsCheckout = GitInfo.worktreeLocation(for: source.folderPath) != nil
        let canChooseCheckout = sourceIsCheckout || source.lastKnownRepositoryIdentity != nil
        guard canChooseCheckout || session.pendingCheckoutMove != nil else { return nil }

        var submenu: [ThemedMenuEntry] = []
        if let pending = session.pendingCheckoutMove {
            let branch = GitInfo.currentBranch(for: pending.checkoutPath)
                ?? URL(fileURLWithPath: pending.checkoutPath).lastPathComponent
            let statusTitle = pending.phase == .failed
                ? L10n.format("Failed: %@", branch)
                : L10n.format("Pending: %@", branch)
            submenu.append(.item(ThemedMenuItem(
                title: statusTitle,
                subtitle: pending.checkoutPath,
                image: ThemedMenuIcon.symbol(pending.phase == .failed ? "exclamationmark.triangle" : "clock"),
                isEnabled: false
            )))
            if pending.phase == .failed {
                submenu.append(action(
                    L10n.string("Retry Checkout Move"),
                    symbol: "arrow.clockwise"
                ) {
                    SessionCheckoutCoordinator.shared.retryPendingMove(sessionID: session.id)
                })
            }
            submenu.append(action(
                L10n.string("Cancel Checkout Move"),
                symbol: "xmark.circle"
            ) { [weak self] in
                guard let self else { return }
                if !SessionCheckoutCoordinator.shared.cancelPendingMove(sessionID: session.id) {
                    self.presentProjectNotice(L10n.string("The checkout move could not be cancelled."))
                }
            })
            if canChooseCheckout { submenu.append(.separator) }
        }

        if sourceIsCheckout {
            let siblings = projectStore.siblingCheckouts(of: source.id).compactMap { sibling in
                projectStore.project(withID: sibling.projectID).map { ($0, sibling.branch) }
            }.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
            for (project, branch) in siblings {
                submenu.append(action(branch, symbol: "arrow.forward.folder") { [weak self] in
                    self?.requestCheckoutMove(for: session.id, to: project.folderPath)
                })
            }
            if !siblings.isEmpty { submenu.append(.separator) }
        }
        if canChooseCheckout {
            submenu.append(action(
                L10n.string("Choose Existing Checkout…"),
                symbol: "folder.badge.plus"
            ) { [weak self] in
                self?.chooseCheckoutForMove(sessionID: session.id)
            })
        }

        return .item(ThemedMenuItem(
            title: L10n.string("Move to Checkout"),
            image: ThemedMenuIcon.symbol("arrow.forward.folder"),
            submenu: submenu
        ))
    }

    func chooseCheckoutForMove(sessionID: SessionID) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.message = L10n.string("Choose an existing checkout of this repository.")
        panel.prompt = L10n.string("Move Chat")
        if let project = projectStore.project(forSessionID: sessionID) {
            panel.directoryURL = URL(fileURLWithPath: project.folderPath).deletingLastPathComponent()
        }
        panel.begin { [weak self] response in
            guard response == .OK, let path = panel.url?.path else { return }
            self?.requestCheckoutMove(for: sessionID, to: path)
        }
    }

    func requestCheckoutMove(for sessionID: SessionID, to path: String) {
        let result = SessionCheckoutCoordinator.shared.requestMove(
            sessionID: sessionID,
            checkoutPath: path,
            authorityBasis: .explicitUserRequest,
            reason: "The user selected an existing checkout.",
            policy: .allowSameRepository,
            approval: true
        )
        switch result {
        case .failed(let message):
            presentProjectNotice(message, title: L10n.string("Couldn’t Move Chat"))
        case .alreadyPending:
            presentProjectNotice(L10n.string("Finish or cancel the pending checkout move before choosing another checkout."),
                title: L10n.string("Couldn’t Move Chat"))
        case .queued, .approvalRequired, .denied:
            break
        }
    }

    private func toggleManagerRoleClicked() {
        guard let sessionID = actionSessionID,
              let session = projectStore.session(withID: sessionID) else { return }

        if ControlGrantStore.shared.isManager(sessionID) {
            guard ControlGrantStore.shared.revokeManager(sessionID: sessionID) else { return }
            reload()
            return
        }

        let projectName = projectStore.project(forSessionID: sessionID)?.name
            ?? L10n.string("this project")
        let request = ConfirmationRequest(
            prompt: .conferManagerRole,
            title: L10n.format("Make “%@” a manager?", session.displayTitle),
            message: L10n.format(
                "This chat may archive, rename, start, resume and move chats in %@, and read account usage. It cannot widen this itself. You can revoke it any time.",
                projectName
            ),
            confirmTitle: L10n.string("Make Manager"),
            style: .informational
        )
        guard ConfirmationAlert.ask(request) else { return }
        guard ControlGrantStore.shared.conferManager(
            sessionID: sessionID,
            origin: .user(command: "Make Manager")
        ) != nil else { return }
        reload()
    }

    /// One plain action row, with the mark that names it.
    ///
    /// **The marks are not decoration here.** This menu is the longest in the app — past thirty
    /// rows on a shared, running session — and read as an unbroken wall of words in which the
    /// only way to find Archive was to read every title above it. A glyph column is what a menu
    /// this long is scanned by: the eye lands on the shape and reads one title, rather than
    /// reading eight. Grouping by separator was the first half of that fix; this is the second.
    ///
    /// Nil is allowed and means *this row has no honest mark*, which is better than a vaguely
    /// related one — a column where two rows share a glyph they do not share a meaning with is
    /// worse than a column with a gap in it.
    private func action(
        _ title: String,
        symbol: String? = nil,
        shortcut: KeyboardShortcut? = nil,
        alternate: ThemedMenuAlternate? = nil,
        _ body: @escaping () -> Void
    ) -> ThemedMenuEntry {
        var item = ThemedMenuItem(
            title: title,
            shortcut: shortcut,
            image: symbol.flatMap(ThemedMenuIcon.symbol),
            onChoose: body
        )
        item.alternate = alternate
        return .item(item)
    }

    /// Snooze sits beside Pin and Archive because all three change how a row is found, while
    /// only Archive files or closes anything. The shared builder gives row, context, and pane
    /// header the same Snooze/Unsnooze contract.
    private func snoozeEntries(for session: AgentSession) -> [ThemedMenuEntry] {
        SidebarSessionMenuContent.snoozeEntries(
            moments: SnoozeWallClockMoments.future(from: Date()),
            onChoose: { deadline in
                SessionSnoozeCenter.shared.snooze(session.id, until: deadline)
            },
            onCustom: { [weak self] in
                guard let self else { return }
                ScheduleMomentPickerViewController.present(
                    over: self,
                    title: L10n.string("Snooze session"),
                    informativeText: ScheduleMomentPickerStrings.sessionSnoozeDetail,
                    confirmTitle: L10n.string("Snooze")
                ) { deadline in
                    guard let deadline else { return }
                    SessionSnoozeCenter.shared.snooze(session.id, until: deadline)
                }
            }
        )
    }

    /// Everything about a chat that is needed *elsewhere*, folded behind one Copy item: the
    /// ids that name it (to the agent and to the app), the checkout it runs in, and the
    /// transcript on disk. One fold rather than a run of "Copy …" rows — they share one verb,
    /// none is reached for often, and an unbroken run is half of how this menu once outgrew
    /// its panel.
    ///
    /// Two identifiers, not one with a fallback: the agent's names the conversation to the
    /// CLI (`--resume`, the transcript filename), Threading's names it to the app and its
    /// extensions. The retired single item silently copied whichever existed, which made the
    /// string on the pasteboard mean different things on different rows. The agent's id and
    /// the transcript are absent rather than disabled before the agent has named the
    /// conversation — there is nothing true to copy under those titles yet.
    ///
    /// `project` and `transcriptURL` arrive resolved so this stays a pure builder a test can
    /// call. The transcript is resolved at build rather than on the click — the same cost
    /// `moveToAccountEntry` already pays through `SessionMigration.canMigrate` — because
    /// presence is the decision: a row that resolves nothing when chosen fails silently.
    func sessionCopyEntry(
        for session: AgentSession,
        project: Project?,
        transcriptURL: URL?
    ) -> ThemedMenuEntry {
        var copy = SidebarSessionMenuContent.Copy()
        copy.hasAgentID = session.resumeState.transcriptID != nil
        copy.hasWorktreePath = project != nil
        copy.hasTranscriptPath = transcriptURL != nil
        var actions = SidebarSessionMenuContent.Actions()
        actions.copyAgentID = { [weak self] in self?.copyAgentSessionIDClicked() }
        actions.copyThreadingID = { [weak self] in self?.copyThreadingIDClicked() }
        if let project {
            actions.copyWorktreePath = { Self.copyToPasteboard(project.folderPath) }
        }
        if let transcriptURL {
            actions.copyTranscriptPath = { Self.copyToPasteboard(transcriptURL.path) }
        }
        return SidebarSessionMenuContent.copyEntry(copy, actions: actions)
    }

    /// The one pasteboard write every Copy row shares — cleared first, so a failed set never
    /// leaves the previous clipboard posing as the copied value.
    static func copyToPasteboard(_ string: String, pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }

    /// The set-once configuration, folded behind one item: Interface, Claude Remote Control,
    /// Mute Notifications and Attachments. Everything in here keeps its own condition — the
    /// fold never shows an item the flat menu would have hidden — and the submenu is never
    /// empty, because the mute and attachments items are unconditional.
    private func sessionOptionsEntry(for session: AgentSession) -> ThemedMenuEntry {
        var submenu: [ThemedMenuEntry] = []
        if let interface = interfaceEntry(for: session) { submenu.append(interface) }
        if let remote = remoteControlEntry(for: session) { submenu.append(remote) }
        submenu.append(muteEntry(for: session))
        submenu.append(checkoutNoticesEntry(for: session))
        submenu.append(action(
            AppSettings.shared.checkoutNoticesMuted
                ? L10n.string("Unmute All Checkout Notices")
                : L10n.string("Mute All Checkout Notices"),
            symbol: AppSettings.shared.checkoutNoticesMuted ? "bell" : "bell.slash",
            shortcut: ShortcutOverrideStore.shared.shortcut(forID: AppCommands.ID.toggleAllCheckoutNotices)
        ) {
            AppSettings.shared.checkoutNoticesMuted.toggle()
        })
        submenu.append(limitRecoveryEntry(for: session))
        // Beside the limit fold rather than after Attachments: both answer "what happens to this
        // chat when nobody is watching", and the pair reads as one subject — the difference being
        // only whether the clock that stops it is the provider's or the user's.
        submenu.append(curfewEntry(for: session))
        submenu.append(attachmentsEntry())
        return .item(ThemedMenuItem(
            title: SessionActionMenuDefaults.sessionOptionsTitle,
            image: ThemedMenuIcon.symbol("slider.horizontal.3"),
            submenu: submenu
        ))
    }

    /// Silences one conversation, or lets it speak again.
    ///
    /// The title reads the *resolved* answer rather than the session's own field, so a session
    /// inside a muted project offers Unmute — the alternative is a Mute item on something that
    /// is already silent, which says the state is the opposite of what it is.
    private func muteEntry(for session: AgentSession) -> ThemedMenuEntry {
        action(
            AttentionAlertScope.isMuted(sessionID: session.id)
                ? L10n.string("Unmute Notifications")
                : L10n.string("Mute Notifications"),
            symbol: AttentionAlertScope.isMuted(sessionID: session.id)
                ? "bell"
                : "bell.slash"
        ) { [weak self] in self?.toggleMutedClicked() }
    }

    private func checkoutNoticesEntry(for session: AgentSession) -> ThemedMenuEntry {
        action(
            session.checkoutNoticesMuted
                ? L10n.string("Unmute Checkout Notices")
                : L10n.string("Mute Checkout Notices"),
            symbol: session.checkoutNoticesMuted ? "bell" : "bell.slash",
            shortcut: ShortcutOverrideStore.shared.shortcut(forID: AppCommands.ID.toggleCheckoutNotices)
        ) { [weak self] in
            guard let self,
                  let current = self.projectStore.session(withID: session.id) else { return }
            guard self.projectStore.setCheckoutNoticesMuted(
                !current.checkoutNoticesMuted, forSessionID: current.id
            ).succeeded else {
                self.presentProjectNotice(L10n.string("The project data could not be saved."))
                return
            }
        }
    }

    /// What this conversation does the next time its provider refuses it over a usage limit.
    ///
    /// **A list rather than the checkbox this used to be.** Two outcomes fit on a checkbox and
    /// four do not: stopping, waiting for the reset, and the two that move the conversation to
    /// another login are alternatives to each other, and a checkbox forced to express them would
    /// have to hide two of them. The third *scope* state is unaffected and still never appears —
    /// "following whoever is above" is not something the user picks, it is what gets **stored**
    /// when their answer already matches what they would have inherited (`chooseLimitRecovery`),
    /// which is the mute item's rule and what keeps a chat following its project and Settings.
    ///
    /// The check reads the **resolved** answer, so a chat inside an armed checkout shows armed —
    /// an unmarked row on a session that will in fact continue by itself would be stating the
    /// opposite of what happens.
    ///
    /// **The two account answers are gated on two different questions, deliberately.** Whether the
    /// ranked move is offered at all is a *capability* — `kind.supportsAccounts`, so a runtime that
    /// routes no logins never shows it — while the per-login rows come from this session's own
    /// destinations, which is a count that changes as the user signs in and out. Gating the ranked
    /// answer on the count instead would hide it from the single-login user for whom it is the
    /// obvious thing to arm before adding a second login, and would leave a chat that *inherited*
    /// it from Settings looking as though it had no answer at all.
    ///
    /// A pinned login that has since gone is the one answer this list cannot show, and then nothing
    /// is checked. That is the truth: the stored answer names a login the session can no longer
    /// reach, which is exactly the case the policy itself stands down over and says so.
    ///
    /// Bounded by the user's logins — the same small set the Move to Account submenu already lists.
    private func limitRecoveryEntry(for session: AgentSession) -> ThemedMenuEntry {
        // A company holding this chat's login answers for it unless the chat says otherwise, and
        // that is a choice the user makes, so it gets its own row ("Follow Sonda"). With one,
        // the concrete rows below are checked by the chat's own answer alone: a resolved check
        // would mark "Continue on the Best Login" too and leave two rows claiming one fact.
        let inherited = LimitRecoveryResolution.inheritedAnswer(
            beyondSessionID: session.id,
            in: projectStore
        )
        let followed = inherited.scope == .company ? inherited.company : nil
        let resolved: LimitRecoveryPolicy? = followed == nil
            ? LimitRecoveryResolution.answer(forSessionID: session.id, in: projectStore).policy
            : session.limitRecoveryPolicy

        var submenu: [ThemedMenuEntry] = []
        if let followed {
            submenu.append(.item(ThemedMenuItem(
                title: SessionActionMenuDefaults.limitRecoveryFollowTitle(followed.name),
                help: SessionActionMenuDefaults.limitRecoveryFollowHelp(followed.name),
                isSelected: session.limitRecoveryPolicy == nil,
                onChoose: { [weak self] in self?.followLimitRecovery() }
            )))
            submenu.append(.separator)
        }

        let stayPutChoices: [LimitRecoveryPolicy] = [.flagOnly, .waitForReset]
        submenu += stayPutChoices.map { policy in
            limitRecoveryItem(
                policy,
                title: SessionActionMenuDefaults.limitRecoveryChoiceTitle(policy),
                resolved: resolved
            )
        }

        if session.kind.supportsAccounts {
            submenu.append(limitRecoveryItem(
                .resumeOnBestAccount,
                title: SessionActionMenuDefaults.limitRecoveryBestLoginTitle,
                resolved: resolved
            ))

            let destinations = SessionMigration.destinations(for: session)
            if !destinations.isEmpty {
                submenu.append(.separator)
                submenu.append(.header(L10n.string("Continue as…")))
                for account in destinations {
                    submenu.append(limitRecoveryItem(
                        .resumeVia(account.id),
                        title: accountMenuLabel(account),
                        resolved: resolved,
                        account: account,
                        model: session.model
                    ))
                }
            }
        }

        return .item(ThemedMenuItem(
            title: SessionActionMenuDefaults.limitRecoveryMenuTitle,
            image: ThemedMenuIcon.symbol(SessionActionMenuDefaults.limitRecoverySymbol),
            submenu: submenu
        ))
    }

    func limitRecoveryItem(
        _ policy: LimitRecoveryPolicy,
        title: String,
        resolved: LimitRecoveryPolicy?,
        account: AgentAccount? = nil,
        model: String? = nil
    ) -> ThemedMenuEntry {
        var item = ThemedMenuItem(
            title: title,
            help: policy.explanation,
            isSelected: resolved == policy,
            onChoose: { [weak self] in self?.chooseLimitRecovery(policy) }
        )
        if let account {
            decorateAccountUsage(&item, account, model, nil)
        }
        return .item(item)
    }

    /// The chat stops answering for itself and follows its company again.
    private func followLimitRecovery() {
        guard let sessionID = actionSessionID else { return }
        guard SessionLimitRecoveryChoice.follow(forSessionID: sessionID, in: projectStore)
            .succeeded else {
            reload()
            presentProjectNotice(L10n.string("The project data could not be saved."))
            return
        }
        reload()
    }

    private func chooseLimitRecovery(_ policy: LimitRecoveryPolicy) {
        guard let sessionID = actionSessionID else { return }

        // Nil where the answer already matches what would have been inherited, so a chat keeps
        // *following* its project and Settings, and a later change there still reaches it. An
        // explicit value is written only where it actually differs — which is the whole reason
        // the field is optional rather than a plain flag. The Keep Running guide writes through
        // the same rule.
        guard SessionLimitRecoveryChoice.choose(
            policy,
            forSessionID: sessionID,
            in: projectStore
        ).succeeded else {
            reload()
            presentProjectNotice(L10n.string("The project data could not be saved."))
            return
        }
        reload()
    }

    /// When this conversation stops being spent, offered on the row that names it.
    ///
    /// The rows themselves are `CurfewMenu`'s, because the composer's button and the chat's chip
    /// ask exactly this question and a third copy of the vocabulary here would be a third place
    /// for "Follow quiet hours" to say something slightly different. What this call site owns is
    /// the two facts the menu refuses to fetch for itself: the resolved answer, which needs the
    /// store this sidebar was handed, and the usage reading, which is a **cached** one.
    ///
    /// **The reading is not refreshed here**, unlike the conversation's own schedule menu. That
    /// menu opens when somebody has decided to schedule something; this fold is built on every
    /// right-click and every press of a row's `⋯`, and kicking a provider fetch on each of those
    /// would spend a network round trip to qualify rows nobody opened. A stale reading offers a
    /// window's reset one refresh late; an eager one costs on every menu in the sidebar.
    private func curfewEntry(for session: AgentSession) -> ThemedMenuEntry {
        let account = AgentAccountDiscovery.account(
            for: session.kind,
            handle: session.accountHandle
        )
        return .item(ThemedMenuItem(
            title: SessionActionMenuDefaults.curfewMenuTitle,
            image: ThemedMenuIcon.symbol(CurfewDefaults.symbol),
            submenu: CurfewMenu.entries(
                usage: account.flatMap { AccountUsageService.shared.usage(for: $0) },
                metering: session.model,
                quietHours: CurfewSettings.shared.preferences.quietHours,
                resolved: CurfewResolution.answer(forSessionID: session.id, in: projectStore),
                holds: CurfewHoldPolicy.isHeld(sessionID: session.id, in: projectStore),
                onChoose: { [weak self] choice in self?.chooseCurfew(choice) }
            )
        ))
    }

    /// Carries out one chosen row.
    ///
    /// Every write goes through `SessionCurfewCenter` rather than straight to the store: arming
    /// a fence is only half of it, and the half this menu cannot do is settle the session against
    /// the clock — a deadline already past has to take hold the moment it is written, not at the
    /// next timer tick. Lifting is the centre's for a sharper reason still: "not tonight" and
    /// "never" are different writes, and which one a lift is depends on where the curfew came
    /// from, which is a question only the resolution chain can answer.
    private func chooseCurfew(_ choice: CurfewMenu.Choice) {
        guard let sessionID = actionSessionID else { return }

        switch choice {
        case .atUsage(let percent, let windowID):
            guard SessionCurfewCenter.shared.setCurfewAtUsage(
                percent: percent, windowID: windowID, forSessionID: sessionID
            ).succeeded else {
                reload()
                presentProjectNotice(L10n.string("The project data could not be saved."))
                return
            }
            reload()
        case .at(let deadline), .atQuietHours(let deadline):
            // Both are stored as the moment, the standing window's next opening included: a
            // session already running is armed *now*, so what it gets is the time the menu named.
            // Late resolution — "whenever quiet hours next begin", read again at fire time —
            // belongs to a plan for a session that has not started yet.
            setCurfew(.until(deadline), forSessionID: sessionID)
        case .untilUsageReset(let expectedAt, let windowID):
            guard SessionCurfewCenter.shared
                .setCurfewUntilUsageReset(
                    expectedAt: expectedAt,
                    windowID: windowID,
                    forSessionID: sessionID
                )
                .succeeded else {
                reload()
                presentProjectNotice(L10n.string("The project data could not be saved."))
                return
            }
            reload()
        case .exempt:
            // Nil where the answer already matches what would have been inherited, so a chat
            // keeps *following* its checkout and Settings and a later change there still reaches
            // it — `chooseLimitRecovery`'s rule, and the reason the field is optional. Exempt
            // from a window nobody has set up is what saying nothing already does.
            let inherited = CurfewResolution.inherited(
                beyondSessionID: sessionID,
                in: projectStore
            )
            setCurfew(inherited == nil ? nil : .exempt, forSessionID: sessionID)
        case .inherit:
            setCurfew(nil, forSessionID: sessionID)
        case .lift:
            SessionCurfewCenter.shared.lift(sessionID: sessionID)
            reload()
        case .custom:
            ScheduleMomentPickerViewController.present(
                over: self,
                title: L10n.string("End this session"),
                confirmTitle: L10n.string("Set Curfew")
            ) { [weak self] deadline in
                guard let self, let deadline else { return }
                self.setCurfew(.until(deadline), forSessionID: sessionID)
            }
        }
    }

    private func setCurfew(_ rule: CurfewRule?, forSessionID sessionID: SessionID) {
        guard SessionCurfewCenter.shared
            .setCurfew(rule, forSessionID: sessionID)
            .succeeded else {
            reload()
            presentProjectNotice(L10n.string("The project data could not be saved."))
            return
        }
        reload()
    }

    private func attachmentsEntry() -> ThemedMenuEntry {
        // Through `ThemedMenuIcon` rather than a raw `NSImage`: an unconfigured symbol arrives
        // at whatever size the system hands out, which is how this one row's paperclip came out
        // a size off every mark beside it once the rest of the menu grew a column.
        .item(ThemedMenuItem(
            title: SessionActionMenuDefaults.attachmentsTitle,
            image: ThemedMenuIcon.symbol(SessionActionMenuDefaults.attachmentsSymbol),
            onChoose: { [weak self] in self?.attachmentsClicked() }
        ))
    }

    @objc private func toggleMutedClicked() {
        guard let sessionID = actionSessionID else { return }

        let wanted = !AttentionAlertScope.isMuted(sessionID: sessionID)
        let inherited = projectStore.project(forSessionID: sessionID)?
            .notificationsMuted ?? false

        // Storing nil where the answer already matches the project keeps this session
        // *following* it, so muting the project later still reaches here. An explicit value is
        // written only where it actually differs — which is the whole point of the field being
        // optional rather than a plain flag.
        guard projectStore.setNotificationsMuted(
            wanted == inherited ? nil : wanted,
            forSessionID: sessionID
        ).succeeded else {
            reload()
            presentProjectNotice(L10n.string("The project data could not be saved."))
            return
        }
        // The store knows nothing about notifications, so anything already on screen for this
        // session is still there until the alert center is asked to look again.
        AttentionAlertCenter.shared.preferencesChanged()
    }

    /// The side-chat rows: fork this conversation into one that starts with its context but
    /// keeps its own record.
    ///
    /// Both are hidden until there is something to fork — an agent that supports it, and a
    /// conversation that has actually started. A fork of nothing is an ordinary new session,
    /// which the composer already offers.
    private func sideChatEntries(for session: AgentSession) -> [ThemedMenuEntry] {
        var entries: [ThemedMenuEntry] = []

        // The other end of the fork: a side chat that has done its work sends the conclusion
        // to the session it was forked from. Absent rather than disabled when it cannot —
        // not a side chat, parent archived, agent mid-turn or dormant, workspace tools off —
        // for the same reason Rename with Agent is: none of those reasons fits a greyed row.
        if canAskForReportBack(session.id) {
            entries.append(action(
                L10n.string("Send Result to Parent"),
                symbol: "arrowshape.turn.up.left"
            ) { [weak self] in
                self?.sendResultToParentClicked()
            })
        }

        guard session.kind.supportsForking, session.resumeState.isResumable else {
            return entries
        }

        entries.append(action(L10n.string("New Side Chat"), symbol: "bubble.left.and.bubble.right") {
            [weak self] in
            self?.newSideChatClicked()
        })
        entries.append(action(L10n.string("Ask on the Side…"), symbol: "questionmark.bubble") {
            [weak self] in
            self?.askOnTheSideClicked()
        })
        return entries
    }

    /// The surface switch for an agent that has both — Threading's own conversation view or
    /// the agent's terminal.
    ///
    /// Offered as an ordinary item rather than a warning, because it is not destructive: the
    /// two surfaces drive one conversation, resumed by the session's own id, so switching
    /// relaunches where it left off rather than starting over. What it does cost is the live
    /// process, which is why a working session confirms first.
    private func interfaceEntry(for session: AgentSession) -> ThemedMenuEntry? {
        var rows: [ThemedMenuEntry] = []

        if SessionSurfaceTogglePresentation.canSwitchSurface(session.kind) {
            let surfaces: [ThemedMenuEntry] = [true, false].map { usesNativeUI in
                .item(ThemedMenuItem(
                    title: SessionSurfaceTogglePresentation.title(
                        usesNativeUI: usesNativeUI,
                        kind: session.kind
                    ),
                    isSelected: session.usesNativeUI == usesNativeUI,
                    onChoose: { [weak self] in self?.setSurface(usesNativeUI: usesNativeUI) }
                ))
            }
            rows.append(contentsOf: surfaces)
        }

        // A second axis, so a nested item rather than three more rows under the separator:
        // which surface this conversation uses and which screen its terminal draws on are both
        // marked selections, and two marked groups in one list read as one contradictory group.
        if let scrolling = terminalScrollingEntry(for: session) {
            if !rows.isEmpty { rows.append(.separator) }
            rows.append(scrolling)
        }

        guard !rows.isEmpty else { return nil }
        return .item(ThemedMenuItem(
            title: L10n.string("Interface"),
            image: ThemedMenuIcon.symbol("macwindow"),
            submenu: rows
        ))
    }

    /// Which screen this conversation's terminal UI starts on — Claude's own alternate-screen
    /// renderer, which scrolls its transcript itself, or the main screen, where the transcript
    /// lands in this app's scrollback and its scroller, find bar and paired iPhone can reach it.
    ///
    /// Claude-only: Threading fixes every Codex launch inline already, and the others have no
    /// measured equivalent. Unlike Remote Control's inherit row, this one can usually name what
    /// it defers to, because the app-wide default is a stated value rather than deference — only
    /// "follow" hands the question to a file this app does not read.
    private func terminalScrollingEntry(for session: AgentSession) -> ThemedMenuEntry? {
        guard session.kind.supports(.selectableTerminalRenderer) else { return nil }

        let rows: [ThemedMenuEntry] = TerminalRendererChoice.allCases.map { choice in
            .item(ThemedMenuItem(
                title: choice.menuTitle,
                isSelected: choice.sessionValue == session.fullscreenRenderer,
                onChoose: { [weak self] in self?.setTerminalRenderer(choice) }
            ))
        }
        return .item(ThemedMenuItem(
            title: L10n.string("Terminal Scrolling"),
            submenu: rows
        ))
    }

    /// Adds a "Move to Account" submenu when the conversation can move — it resumes by id, has
    /// a transcript recorded, and there is another account of the same agent to move it to.
    /// This conversation's answer about **Claude's own** Remote Control bridge, which is what
    /// lets claude.ai and the Claude mobile app drive it. Threading's Remote Access is the
    /// separate "Share Chat…" block below.
    ///
    /// Claude-only, since Codex has no equivalent. The inherit item names the app-wide default
    /// where it can and defers where it cannot: when that default is "follow", the answer lives
    /// in the account's own `/config` and resolves server-side when unset, so claiming a value
    /// here would be a guess shown as a fact.
    private func remoteControlEntry(for session: AgentSession) -> ThemedMenuEntry? {
        guard session.kind.supports(.remoteControl) else { return nil }

        let rows: [ThemedMenuEntry] = RemoteControlChoice.allCases.map { choice in
            .item(ThemedMenuItem(
                title: choice.menuTitle,
                isSelected: choice.sessionValue == session.remoteControl,
                onChoose: { [weak self] in self?.setRemoteControl(choice) }
            ))
        }
        return .item(ThemedMenuItem(
            title: L10n.string("Claude Remote Control"),
            image: ThemedMenuIcon.symbol("antenna.radiowaves.left.and.right"),
            submenu: rows
        ))
    }

    /// How much this conversation may do before it has to ask.
    ///
    /// Both agents, unlike Remote Control above: Claude names one mode and Codex reaches the
    /// same six postures through its approval policy and sandbox, so the item means something
    /// either way. Each mode names what it does, and where the session's agent expresses it
    /// imperfectly the row says so rather than implying parity.
    ///
    /// The inherited mode is marked where it stands in the list, named from whichever source can
    /// answer: Settings, then the agent's own configuration — `permissions.defaultMode` across
    /// Claude's settings layers, or Codex's `approval_policy` and `sandbox_mode` pair, both of
    /// which this app does read — then what this session's transcript recorded, and then what
    /// this login last ran in. A row naming where the decision lives appears only when none of
    /// them can, which is a login that has never run this agent at all.
    ///
    /// Record-only from here whichever agent it is, which is why the rows carry the
    /// restart note: unlike the reply composer's chip, this menu never touches the running
    /// process. See `setPermissionMode` below.
    ///
    /// Absent for a conversation whose next launch cannot carry a mode — a resumed Codex
    /// terminal, which keeps the posture saved in it. A choice there would change the record and
    /// nothing else; the Overview's Session Settings row says why instead.
    private func permissionModeEntry(for session: AgentSession) -> ThemedMenuEntry? {
        guard session.kind.supportsPermissionModes else { return nil }

        let project = projectStore.executionProject(forSessionID: session.id)
        if let project, !AgentLauncher.nextLaunchSendsPermissionMode(for: session, in: project) {
            return nil
        }

        return .item(ThemedMenuItem(
            title: L10n.string("Permission Mode"),
            image: ThemedMenuIcon.symbol(PermissionModePresentation.symbol),
            submenu: PermissionModePresentation.rows(
                for: session.kind,
                selected: session.permissionMode,
                inherited: ResolvedPermissionMode.inherited(
                    for: session.kind,
                    account: AgentAccountDiscovery.account(
                        for: session.kind,
                        handle: session.accountHandle
                    ),
                    projectDirectory: project.map { session.workingDirectory(in: $0) },
                    // Only while it is running: `observedInThisConversation` means the posture in
                    // force *now*, and this menu states the next launch. A dormant session's last
                    // reading is a fact about a process that has exited, and marking it here
                    // would qualify a mode as inherited that nothing is going to state again.
                    observed: AgentRuntime.shared.isRunning(sessionID: session.id)
                        ? project.flatMap { ObservedPermissionMode.known(for: session, in: $0) }
                        : nil
                ),
                timing: .whenTheChatRestarts,
                onChoose: { [weak self] mode in self?.setPermissionMode(mode) }
            )
        ))
    }

    /// How full this chat's context may grow before Claude compacts it. Claude only.
    ///
    /// The row the chat follows names its file, and Restart Chat Now is offered only between
    /// turns: stopping a working agent to change a window that matters only once its context
    /// fills would cost the turn in flight for nothing it needed yet.
    private func autoCompactEntry(for session: AgentSession) -> ThemedMenuEntry? {
        let sessionID = session.id
        guard let reading = AutoCompactPresentation.reading(
            for: session,
            in: projectStore.executionProject(forSessionID: sessionID)
        ) else { return nil }

        let runtime = AgentRuntime.shared
        let canRestart = runtime.isRunning(sessionID: sessionID)
            && runtime.runtimeSnapshot(sessionID: sessionID).isPromptReady

        return .item(ThemedMenuItem(
            title: AutoCompactPresentation.title,
            image: ThemedMenuIcon.symbol(AutoCompactPresentation.symbol),
            submenu: AutoCompactPresentation.rows(
                for: reading,
                note: AutoCompactPresentation.nextStartNote,
                onChoose: { [weak self] window in self?.setAutoCompactWindow(window, for: sessionID) },
                onOtherSize: { [weak self] in
                    switch AutoCompactPresentation.askForWindow(reading: reading, chatTitle: nil) {
                    case .cancelled: break
                    case .follow: self?.setAutoCompactWindow(nil, for: sessionID)
                    case .window(let window): self?.setAutoCompactWindow(window, for: sessionID)
                    }
                },
                onRestart: canRestart ? { [weak self] in
                    guard let self else { return }
                    self.delegate?.projectSidebar(self, restartChat: sessionID)
                } : nil
            )
        ))
    }

    private func moveToAccountEntry(for session: AgentSession) -> ThemedMenuEntry? {
        guard let project = projectStore.executionProject(forSessionID: session.id),
              SessionMigration.canMigrate(session, in: project) else { return nil }

        return .item(ThemedMenuItem(
            title: L10n.string("Move to Account"),
            image: ThemedMenuIcon.symbol("person.crop.circle"),
            submenu: moveToAccountItems(for: session, accounts: SessionMigration.destinations(for: session))
        ))
    }

    func moveToAccountItems(for session: AgentSession, accounts: [AgentAccount]) -> [ThemedMenuEntry] {
        accounts.map { account in
            var item = ThemedMenuItem(
                title: accountMenuLabel(account),
                onChoose: { [weak self] in self?.moveToAccount(account) }
            )
            decorateAccountUsage(&item, account, session.model, nil)
            return .item(item)
        }
    }

    /// Cross-provider is deliberately a different verb from Move. Move preserves one native
    /// transcript and can be reversed; Continue creates a new session whose first turn reads a
    /// provider-neutral handoff snapshot through MCP, while the original stays where it is.
    private func continueWithProviderEntry(for session: AgentSession) -> ThemedMenuEntry? {
        guard let project = projectStore.executionProject(forSessionID: session.id),
              ConversationContinuation.canContinue(session, in: project) else { return nil }

        let destinations = ConversationContinuation.destinations(for: session)
        guard !destinations.isEmpty else { return nil }

        return .item(ThemedMenuItem(
            title: L10n.string("Continue with…"),
            image: ThemedMenuIcon.symbol("arrow.triangle.branch"),
            submenu: continuationAccountItems(accounts: destinations)
        ))
    }

    func continuationAccountItems(accounts: [AgentAccount]) -> [ThemedMenuEntry] {
        var entries: [ThemedMenuEntry] = []
        var previousProvider: AgentKind?
        for account in accounts {
            if account.provider.supportsAccounts, previousProvider != account.provider {
                entries.append(.header(account.provider.displayName))
            } else if previousProvider?.supportsAccounts == true, !account.provider.supportsAccounts {
                entries.append(.separator)
            }
            previousProvider = account.provider
            var item = ThemedMenuItem(
                title: account.provider.supportsAccounts
                    ? accountMenuLabel(account) : account.provider.displayName,
                image: AccountBadge.mark(for: account, surface: .chooser),
                onChoose: { [weak self] in self?.continueWith(account) }
            )
            if account.provider.supportsAccounts {
                decorateAccountUsage(&item, account, nil, account.provider)
            }
            entries.append(.item(item))
        }
        return entries
    }

    private func accountMenuLabel(_ account: AgentAccount) -> String {
        return account.presentation(in: .chooser).visibleName
    }

    // MARK: - Handlers

    /// The move itself belongs to the coordinator, not here: it stops the session's process, so
    /// the pane showing that session has to reopen it under the new account. A sidebar reload
    /// alone leaves the terminal blank until the session is selected again.
    private func moveToAccount(_ account: AgentAccount) {
        guard let sessionID = actionSessionID else { return }
        delegate?.projectSidebar(self, moveSession: sessionID, toAccount: account)
    }

    private func continueWith(_ account: AgentAccount) {
        guard let sessionID = actionSessionID else { return }
        delegate?.projectSidebar(
            self,
            continueSession: sessionID,
            withAccount: account
        )
    }

    /// Records the choice only. A conversation already connected stays connected until it is
    /// relaunched, because the bridge is established by the process this setting configures at
    /// startup — silently killing a live one from a sidebar menu would be a second, hidden
    /// meaning for the same item.
    private func setRemoteControl(_ choice: RemoteControlChoice) {
        guard let sessionID = actionSessionID else { return }
        guard projectStore.setRemoteControl(choice.sessionValue, for: sessionID).succeeded else {
            reload()
            presentProjectNotice(L10n.string("The project data could not be saved."))
            return
        }
    }

    /// Records the choice only. The CLI reads which screen to draw on once, while it starts, so
    /// a running session keeps the one it launched with until it is relaunched.
    private func setTerminalRenderer(_ choice: TerminalRendererChoice) {
        guard let sessionID = actionSessionID else { return }
        guard projectStore.setTerminalRenderer(choice.sessionValue, for: sessionID).succeeded
        else {
            reload()
            presentProjectNotice(L10n.string("The project data could not be saved."))
            return
        }
    }

    /// Records the choice only, for the same reason Remote Control does: the mode is stated in
    /// the flags of the process this configures at startup. A running session keeps the posture
    /// it launched with until it is relaunched — and Claude's own Shift+Tab, which Threading
    /// cannot see, may already have moved it somewhere else.
    ///
    /// Nil is the inherit row, not a missing value.
    /// Keyed by id rather than by `actionSessionID`: Other Size… asks in a modal, and the menu's
    /// session has to be the one that answer lands on whatever was right-clicked meanwhile.
    private func setAutoCompactWindow(_ window: ClaudeAutoCompactWindow?, for sessionID: SessionID) {
        guard projectStore.setAutoCompactWindow(window, for: sessionID).succeeded else {
            reload()
            presentProjectNotice(L10n.string("The project data could not be saved."))
            return
        }
    }

    private func setPermissionMode(_ mode: AgentPermissionMode?) {
        guard let sessionID = actionSessionID else { return }
        guard projectStore.setPermissionMode(mode, for: sessionID).succeeded else {
            reload()
            presentProjectNotice(L10n.string("The project data could not be saved."))
            return
        }
    }

    @objc private func newSideChatClicked() {
        guard let sessionID = actionSessionID else { return }
        delegate?.projectSidebar(self, createSideChatOf: sessionID, prompt: nil)
    }

    /// The same fork, opened with its question already asked — the composer's own
    /// "start it with an opening message" shape, reached from a session instead of a project.
    @objc private func askOnTheSideClicked() {
        guard let sessionID = actionSessionID,
              let session = projectStore.session(withID: sessionID) else { return }

        promptForText(
            title: L10n.string("Ask on the Side"),
            message: L10n.format(
                "Starts a side chat from “%@”, carrying everything it knows so far. "
                    + "Nothing you ask here joins that conversation.",
                session.displayTitle
            ),
            confirmTitle: L10n.string("Ask"),
            placeholder: L10n.string("What would you like to ask?")
        ) { [weak self] question in
            guard let self, !question.isEmpty else { return }
            self.delegate?.projectSidebar(self, createSideChatOf: sessionID, prompt: question)
        }
    }

    private func setSurface(usesNativeUI: Bool) {
        guard let sessionID = actionSessionID,
              let session = projectStore.session(withID: sessionID),
              usesNativeUI != session.usesNativeUI else { return }

        delegate?.projectSidebar(self, setUsesNativeUI: usesNativeUI, for: sessionID)
    }

    @objc private func attachmentsClicked() {
        guard let sessionID = actionSessionID else { return }
        delegate?.projectSidebar(self, showAttachmentsFor: sessionID)
    }

    @objc private func archiveClicked() {
        guard let sessionID = actionSessionID else { return }
        archiveSession(sessionID)
    }

    /// The one archive path, shared by the menu item and the row's hover button so the two
    /// cannot drift — the same reason `sessionActionEntries` is shared with the context menu.
    func archiveSession(_ sessionID: SessionID) {
        delegate?.projectSidebar(self, setArchived: true, for: sessionID)
    }

    @objc private func togglePinnedClicked() {
        guard let sessionID = actionSessionID,
              let session = projectStore.session(withID: sessionID) else { return }
        guard projectStore.setPinned(!session.isPinned, for: sessionID).succeeded else {
            reload()
            presentProjectNotice(L10n.string("The project data could not be saved."))
            return
        }
        reload()
    }

    /// Through the delegate rather than the runtime, so the row menu shares Cmd+W's
    /// confirmation instead of skipping it.
    @objc private func closeSessionClicked() {
        guard let sessionID = actionSessionID else { return }
        delegate?.projectSidebar(self, closeSession: sessionID, confirming: true)
    }

    /// Hands the naming back to the one thing that already knows what this chat is about.
    @objc private func askAgentToRenameClicked() {
        guard let sessionID = actionSessionID else { return }
        delegate?.projectSidebar(self, askAgentToRename: sessionID)
    }

    /// Hands the summarizing to the one thing that already holds the side chat's answer.
    @objc private func sendResultToParentClicked() {
        guard let sessionID = actionSessionID else { return }
        delegate?.projectSidebar(self, sendResultToParentOf: sessionID)
    }

    @objc private func renameSessionClicked() {
        guard let sessionID = actionSessionID else { return }
        promptToRenameSession(sessionID)
    }

    /// Presents the one session-rename path for the row menu and the app command.
    ///
    /// The command names the selected chat while a row action names the row whose menu is open,
    /// but both must keep the same clear-to-follow-agent behavior and persistence failure path.
    func promptToRenameSession(_ sessionID: SessionID) {
        guard let session = projectStore.session(withID: sessionID) else { return }

        promptForText(
            title: L10n.string("Rename Session"),
            confirmTitle: L10n.string("Rename"),
            clearTitle: session.customTitle?.isEmpty == false
                ? L10n.string("Use Agent's Name") : nil,
            current: session.displayTitle,
            placeholder: L10n.string("Name"),
            allowsEmpty: true
        ) { newTitle in
            guard self.projectStore.renameSession(id: sessionID, to: newTitle).succeeded else {
                self.reload()
                self.presentProjectNotice(L10n.string("The project data could not be saved."))
                return
            }
            self.reload()
        }
    }

    /// Copies the identifier that names this conversation outside Threading.
    ///
    /// It is the one fact about a chat that is needed *elsewhere* — grepping a transcript,
    /// resuming from a terminal, quoting a session in a bug report — and the only way to read
    /// it before this was to ask the agent running inside it. Guarded rather than falling back
    /// to Threading's id: the item is only offered while the agent has named the conversation,
    /// and if that stopped being true between the menu opening and the click, copying a
    /// different identifier under this title is worse than copying nothing.
    @objc private func copyAgentSessionIDClicked() {
        guard let sessionID = actionSessionID,
              let session = projectStore.session(withID: sessionID),
              let transcriptID = session.resumeState.transcriptID else { return }

        Self.copyToPasteboard(transcriptID.rawValue)
    }

    /// Copies Threading's own identifier for the chat — the one that stays constant across
    /// resumes, account moves and `Continue with…`, and the one extensions, support files and
    /// the diagnostics journal key by.
    @objc private func copyThreadingIDClicked() {
        guard let sessionID = actionSessionID,
              let session = projectStore.session(withID: sessionID) else { return }

        Self.copyToPasteboard(session.threadingIdentifier)
    }

    /// A copied link is a single-use invitation for this chat only. Collaboration and permission
    /// approval are separate rights, so a trusted participant can handle requests caused by
    /// their work without gaining theme, lifecycle, project, or other-chat access.
    ///
    /// The mechanics of the invitation — one use, one chat, 24 hours, revocable — belong in the
    /// message, but the *grants* do not: three sentences about three buttons in one paragraph is
    /// how "Collaborator + Approval" came to be a phrase the sheet never explained. Each grant
    /// now prints above its own button, in `shareGrantsAccessory`.
    @objc private func shareSessionClicked() {
        guard let sessionID = actionSessionID else { return }
        ShareChatSheet.run(for: sessionID)
    }

    @objc private func stopSharingSessionClicked() {
        guard let sessionID = actionSessionID else { return }
        RemoteAccessCoordinator.shared.revokeSessionShares(sessionID)
    }

    @objc private func deleteSessionClicked() {
        guard let sessionID = actionSessionID else { return }
        removeSession(sessionID)
    }
}

// MARK: - Remote Control Choice

/// The three items in a session's Claude Remote Control submenu.
///
/// It carries the *session's* stored value, which is why inherit is nil rather than a third
/// boolean: a conversation that never chose has to keep following the app default as that
/// default changes, and only an absent value can do that.
private enum RemoteControlChoice: CaseIterable {
    case inherit
    case on
    case off

    var sessionValue: Bool? {
        switch self {
        case .inherit: nil
        case .on: true
        case .off: false
        }
    }

    /// The inherit item names what it defers to, which depends on the app-wide setting: an
    /// answer when there is one to name, and Claude's own configuration when there is not.
    @MainActor
    var menuTitle: String {
        switch self {
        case .inherit: AppSettings.shared.claudeRemoteControl.inheritedMenuTitle
        case .on: L10n.string("Always On")
        case .off: L10n.string("Always Off")
        }
    }
}

/// The three answers a conversation can give about which screen its terminal UI draws on.
///
/// Title Case here against the pop-up's sentence case, which is the same split Remote Control's
/// rows keep: a menu item is a command and a settings row is a description of one. The words
/// themselves stay identical, because a setting that named itself differently in the menu that
/// overrides it is exactly what `SessionSurfaceTogglePresentation` exists to prevent.
private enum TerminalRendererChoice: CaseIterable {
    case inherit
    case terminalScrollback
    case claudeFullscreen

    var sessionValue: Bool? {
        switch self {
        case .inherit: nil
        case .terminalScrollback: false
        case .claudeFullscreen: true
        }
    }

    @MainActor
    var menuTitle: String {
        switch self {
        case .inherit: AppSettings.shared.claudeTerminalRenderer.inheritedMenuTitle
        case .terminalScrollback: L10n.string("Terminal's Own Scrolling")
        case .claudeFullscreen: L10n.string("Claude's Fullscreen Renderer")
        }
    }
}
