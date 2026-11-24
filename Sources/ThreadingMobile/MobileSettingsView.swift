import SwiftUI
import ThreadingRemoteKit
import UIKit

struct MobileSettingsView: View {
    @EnvironmentObject private var model: RemoteAppModel
    @EnvironmentObject private var notifications: RemoteNotificationManager
    @Environment(\.dismiss) private var dismiss
    @AppStorage(MobileSessionAccountBadgePreference.key)
    private var showsAccountBadge = MobileSessionAccountBadgePreference.defaultValue
    @AppStorage(MobileThemeMotionPreferences.motionKey) private var themeMotion = true
    @AppStorage(MobileThemeMotionPreferences.reactionsKey) private var themeReactions = false
    @AppStorage(MobileThemeMotionPreferences.strengthKey) private var reactionStrength = 100.0
    @AppStorage(MobileThemeMotionPreferences.extensionBackdropsKey) private var extensionBackdrops = true
    @AppStorage(MobileWorkroomChatMarkPreference.key)
    private var chatMarkStyle: WorkroomChatMarkStyle = .default
    @ObservedObject private var sentryDiagnostics = MobileSentryDiagnosticsStatus.shared
    @ObservedObject private var account = MobileAccount.shared
    /// Mirror's switches live outside SwiftUI's store; a bump re-reads them.
    @State private var mirrorSettingsRevision = 0
    /// The paired record a person asked to forget or leave, while the confirmation is up.
    @State private var forgetting: PairedRemoteHost?

    var body: some View {
        NavigationStack {
            MobileSettingsPage("Settings") {
                accountSection
                macsSection
                thisMacSection
                appearanceSection
                iPhoneSection
                supportSection
#if DEBUG
                // Keep ordinary DEBUG labs discoverable without putting developer chrome
                // into the canonical shipping-Settings evidence.
                if ProcessInfo.processInfo.environment["THREADING_MOBILE_UI_EVIDENCE_ID"] == nil {
                    MobileSettingsSection("Developer") {
                        MobileSettingsNavigationRow(
                            symbol: "square.grid.2x2",
                            title: "Connection progress",
                            detail: "Body and navigation loading states"
                        ) {
                            MobileConnectionProgressLab()
                        }
                    }
                }
#endif
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmsForgetting($forgetting, from: .settings)
        }
        .presentationDetents([.large])
    }

    // MARK: - Sections

    /// The account stands first and alone, the way an iPhone's own Settings opens on the Apple
    /// Account: one row, so no caption.
    private var accountSection: some View {
        MobileSettingsSection {
            MobileSettingsNavigationRow(
                symbol: "person.crop.circle",
                title: "Threading Account",
                detail: account.phase == .signedOut ? "Not signed in" : "Signed in with Apple"
            ) {
                MobileAccountView()
            }
        }
    }

    @ViewBuilder
    private var macsSection: some View {
        let macs = PairedMacPresentation.rows(
            hosts: model.hosts,
            activeHostID: model.activeHostID
        )
        if !macs.isEmpty {
            MobileSettingsSection(
                "Macs",
                help: MobileSettingsHelp(
                    "The code under a Mac is the identity this iPhone pins. It is the same code that Mac prints under This Mac’s Identity, so the two can be compared by eye."
                )
            ) {
                ForEach(Array(macs.enumerated()), id: \.element.id) { index, mac in
                    if index > 0 { MobileSettingsDivider(afterTile: true) }
                    PairedMacRow(
                        mac: mac,
                        isForgetting: model.forgettingHostIDs.contains(mac.id),
                        open: {
                            model.selectHost(mac.id)
                            dismiss()
                        },
                        forget: { forgetting = model.hosts.first { $0.id == mac.id } }
                    )
                }
            }
        }
    }

    /// What this iPhone does with the Mac it has open: its usage on widgets, its pages on
    /// Mirror, and its keyvault's Face ID approvals.
    private var thisMacSection: some View {
        MobileSettingsSection("This Mac") {
            MobileSettingsToggleRow(
                symbol: "chart.pie",
                title: "Use this Mac for widgets",
                // A line only when there is something to do; how widgets work is the "?".
                detail: model.widgetIssue.map { MobileSettingsText.verbatim($0.message) },
                detailStyle: .caution,
                help: MobileSettingsHelp(
                    "Add a Threading widget from the Home Screen or Lock Screen, then edit it to choose an account. Usage updates while this Mac is open on your iPhone. Older readings are marked as cached."
                ),
                isOn: Binding(
                    get: { model.widgetHostID != nil && model.widgetHostID == model.activeHostID },
                    set: { model.setWidgetsEnabled($0) }
                )
            )
            .disabled(model.isDemo || model.activeHost == nil
                || (model.widgetHostID != model.activeHostID && !model.canReadUsage))

            if let host = model.activeHost, host.isOwnerDevice,
               model.me?.features?.contains(RemoteRESTFeature.mirror.rawValue) == true {
                MobileSettingsDivider(afterTile: true)
                mirrorRows(host)
            }

            MobileSettingsDivider(afterTile: true)
            MobileSettingsNavigationRow(
                symbol: "faceid",
                title: "Face ID Approvals",
                detail: "keyvault on your Mac"
            ) {
                MobileSecretApprovals()
            }
        }
    }

    @ViewBuilder
    private func mirrorRows(_ host: PairedRemoteHost) -> some View {
        let _ = mirrorSettingsRevision
        MobileSettingsToggleRow(
            symbol: "iphone.radiowaves.left.and.right",
            title: "Allow Mirror from this Mac",
            detail: "Its page full screen on this iPhone",
            help: MobileSettingsHelp(
                "Mirror shows the page you are working on at the Mac full screen on this iPhone. It never takes the screen while you are typing or touching it."
            ),
            isOn: Binding(
                get: {
                    _ = mirrorSettingsRevision
                    return MobileMirrorPreferences.shared.isEnabled(
                        hostID: MobileMirrorController.macID(host)
                    )
                },
                set: { enabled in
                    MobileMirrorPreferences.shared.setEnabled(
                        enabled, hostID: MobileMirrorController.macID(host)
                    )
                    mirrorSettingsRevision += 1
                    model.mirror.eventsConnected(pairingID: host.id)
                    Task { await notifications.sync(hosts: model.hosts) }
                }
            )
        )
        MobileSettingsDivider(afterTile: true)
        MobileSettingsActionRow(
            symbol: "hand.raised.fingers.spread",
            showsTile: true,
            title: "Show the Controls Guide Again",
            detail: "On the next mirror"
        ) {
            MobileMirrorGuideStore.shared.resetGuide()
            mirrorSettingsRevision += 1
        }
        .disabled(!MobileMirrorGuideStore.shared.hasCompletedGuide)
    }

    /// How the marks of the chats that ask this person are drawn; the colour and shape are the
    /// Mac's, the same on every device.
    private var chatMarksRow: some View {
        let current = chatMarkStyle
        return Menu {
            ForEach(WorkroomChatMarkStyle.allCases, id: \.self) { style in
                Button {
                    chatMarkStyle = style
                } label: {
                    Text(MobileWorkroomChatMarkPreference.title(of: style))
                    if style == current { Image(systemName: "checkmark") }
                }
            }
        } label: {
            MobileSettingsRow(
                symbol: "seal",
                title: "Chat marks",
                detail: .verbatim(MobileWorkroomChatMarkPreference.title(of: current))
            ) {
                MobileSettingsMenuIndicator()
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(MobileL10n.string("Chat marks"))
        .accessibilityValue(MobileWorkroomChatMarkPreference.title(of: current))
    }

    private var appearanceSection: some View {
        MobileSettingsSection("Appearance") {
            MobileSettingsNavigationRow(
                symbol: "app.dashed",
                title: "App icon",
                detail: .verbatim(MobileAppIconChoice.current.displayName)
            ) {
                MobileAppIconSettingsView()
            }

            if model.canManageThemes {
                MobileSettingsDivider(afterTile: true)
                MobileSettingsNavigationRow(
                    symbol: "paintpalette",
                    title: "Mac appearance",
                    detail: model.appTheme.map { .verbatim($0.name) }
                ) {
                    MacAppearanceSettingsView()
                }
            }

            if model.hosts.contains(where: \.isWorkroomParticipant) {
                MobileSettingsDivider(afterTile: true)
                chatMarksRow
            }

            MobileSettingsDivider(afterTile: true)
            MobileSettingsToggleRow(
                symbol: "sparkles",
                title: "Theme motion",
                detail: "Animates the theme’s backdrop",
                isOn: $themeMotion
            )
            MobileSettingsDivider(afterTile: true)
            MobileSettingsToggleRow(
                symbol: "waveform",
                title: "Workload reactions",
                detail: "Faster while agents work",
                isOn: $themeReactions
            )
            MobileSettingsDivider(afterTile: true)
            MobileSettingsSliderRow(
                symbol: "slider.horizontal.3",
                title: "Reaction strength",
                valueText: .verbatim(
                    (reactionStrength / 100).formatted(.percent.precision(.fractionLength(0)))
                ),
                value: $reactionStrength,
                in: 0...200,
                step: 10
            )
            .disabled(!themeReactions)

            MobileSettingsDivider(afterTile: true)
            MobileSettingsToggleRow(
                symbol: "cube.transparent",
                title: "Extension backdrops",
                detail: "Show the Mac’s extension backdrop",
                isOn: $extensionBackdrops
            )

            MobileSettingsDivider(afterTile: true)
            MobileSettingsToggleRow(
                symbol: "person.text.rectangle",
                title: "Account badge",
                detail: "Show on session usage controls",
                isOn: $showsAccountBadge
            )
        }
    }

    private var iPhoneSection: some View {
        MobileSettingsSection(
            "On this iPhone",
            help: MobileSettingsHelp("These iPhone preferences are available before you connect a Mac.")
        ) {
            MobileSettingsNavigationRow(
                symbol: "person.2",
                title: "Collaboration",
                detail: "Presence and typing"
            ) {
                CollaborationSettingsView()
            }

            MobileSettingsDivider(afterTile: true)
            MobileSettingsNavigationRow(
                symbol: "keyboard",
                title: "Terminal keys",
                detail: "The key bar under a remote terminal"
            ) {
                TerminalKeyboardAgentList()
            }

            MobileSettingsDivider(afterTile: true)
            MobileSettingsNavigationRow(
                symbol: "bell",
                title: "Notifications",
                detail: notificationStatus
            ) {
                NotificationSettingsView()
            }

            MobileSettingsDivider(afterTile: true)
            MobileSettingsNavigationRow(
                symbol: "speedometer",
                title: "Advanced",
                detail: "Connection reuse, metrics and checkups"
            ) {
                AdvancedConnectionSettingsView()
            }
        }
    }

    private var supportSection: some View {
        MobileSettingsSection("Support") {
            MobileSettingsNavigationRow(
                symbol: "stethoscope",
                title: "Diagnostics",
                detail: model.activeHost.map { .verbatim($0.name) }
            ) {
                RemoteDiagnosticsView()
            }

            MobileSettingsDivider(afterTile: true)
            MobileSettingsNavigationRow(
                symbol: "waveform.path.ecg",
                title: "App diagnostics",
                detail: sentryDiagnostics.isEnabled ? "On" : "Off"
            ) {
                SentryDiagnosticsSettingsView()
            }
        }
    }

    private var notificationStatus: MobileSettingsText {
        switch notifications.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return "On"
        case .denied:
            return "Off"
        case .notDetermined:
            return "Not set"
        @unknown default:
            return "Unavailable"
        }
    }
}

/// One paired Mac, as the Macs section prints it.
///
/// A value rather than a view reading the store, because what is worth asserting is which Macs
/// appear, what each is called, and whether the identity code is the one this phone actually
/// pins. `pinnedFingerprintCode` already prefers the fingerprint learned over the pinned channel
/// to the one photographed off the screen, so a Mac that has rotated its certificate prints the
/// code it is presenting now rather than the code somebody scanned last year.
struct PairedMacPresentation: Equatable, Identifiable {
    /// What this phone holds on the Mac.
    enum Kind: Equatable {
        case owner
        case sharedChat
        case workroom
    }

    let id: String
    let kind: Kind
    /// The Mac's own spelling of its name.
    let title: String
    /// What this phone holds on that Mac when it is not the Mac's owner — one shared chat, or a
    /// Linked Workroom's questions — in the words the Mac chooser uses. Nil for an owner pairing.
    let role: String?
    /// The 26 characters a person compares against the Mac's settings page, or nil for a record
    /// that has never been given a certificate to pin. Shown for an owner pairing only: the code
    /// is the same Mac's under every record, and someone who only answers questions has no
    /// settings page to compare it with.
    let identityCode: String?
    /// Whether this is the Mac the phone is talking to. Marked rather than sorted to the top:
    /// the list is short and a row that moves when you connect is a row you have to find again.
    let isActive: Bool
    /// What waits for this person in a Linked Workroom — open questions and unread messages — as
    /// the membership last said. Zero for anything else.
    let waiting: Int

    /// The record's mark: a Mac, a chat shared from one, or a workroom's questions.
    var symbol: String {
        switch kind {
        case .owner: return "laptopcomputer"
        case .sharedChat: return "bubble.left.and.bubble.right"
        case .workroom: return "questionmark.bubble"
        }
    }

    /// The line under the name in the Mac chooser: what is held there, or what waits in it.
    var menuDetail: String? {
        switch kind {
        case .owner: return nil
        case .sharedChat: return role
        case .workroom: return waiting > 0 ? MobileL10n.string("%ld waiting", waiting) : role
        }
    }

    static func rows(
        hosts: [PairedRemoteHost],
        activeHostID: String?,
        waiting: [String: Int] = [:]
    ) -> [PairedMacPresentation] {
        hosts.map { host in
            let kind: Kind = host.isOwnerDevice ? .owner : host.isWorkroomParticipant ? .workroom : .sharedChat
            let role: String? = switch kind {
            case .owner: nil
            case .workroom: MobileL10n.string("Linked Workroom")
            case .sharedChat: MobileL10n.string("Shared chat")
            }
            return PairedMacPresentation(
                id: host.id,
                kind: kind,
                title: host.name,
                role: role,
                identityCode: kind == .owner ? host.pinnedFingerprintCode : nil,
                isActive: host.id == activeHostID,
                waiting: kind == .workroom ? max(0, waiting[host.id] ?? 0) : 0
            )
        }
    }
}

// MARK: - Choosing and forgetting

/// The Mac button: the Macs and shared chats this phone holds, then each Linked Workroom with
/// what waits in it. A membership is not a second copy of its Mac, and listing it among the
/// Macs under the same name and the same laptop said it was.
struct MobileHostSwitcher: View {
    @EnvironmentObject private var model: RemoteAppModel

    var body: some View {
        let rows = PairedMacPresentation.rows(
            hosts: model.hosts,
            activeHostID: model.activeHostID,
            waiting: model.workroomWaitingByHost
        )
        let rooms = rows.filter { $0.kind == .workroom }
        Menu {
            Section {
                ForEach(rows.filter { $0.kind != .workroom }) { item($0) }
            }
            if !rooms.isEmpty {
                Section(MobileL10n.string("Linked Workroom")) {
                    ForEach(rooms) { item($0) }
                }
            }
        } label: {
            MobileToolbarGlyph(systemName: rows.first(where: \.isActive)?.symbol ?? "laptopcomputer")
        }
        .accessibilityLabel(MobileL10n.string("Choose Mac"))
    }

    private func item(_ row: PairedMacPresentation) -> some View {
        Button {
            model.selectHost(row.id)
        } label: {
            Label {
                Text(row.title)
                if let detail = row.menuDetail { Text(detail) }
            } icon: {
                Image(systemName: row.isActive ? "checkmark" : row.symbol)
            }
        }
    }
}

extension View {
    /// Asks before a paired record goes, in the words of what it is — forgetting a Mac, leaving
    /// a Linked Workroom — and then forgets it the way `RemoteAppModel.forget` does: its Mac is
    /// told to stop notifying this phone first.
    func confirmsForgetting(
        _ host: Binding<PairedRemoteHost?>,
        from origin: RemoteHostForgetting.Origin
    ) -> some View {
        modifier(PairingForgetConfirmation(host: host, origin: origin))
    }
}

private struct PairingForgetConfirmation: ViewModifier {
    @EnvironmentObject private var model: RemoteAppModel
    @Binding var host: PairedRemoteHost?
    let origin: RemoteHostForgetting.Origin

    func body(content: Content) -> some View {
        // Captured here: the dialog may clear the binding before it runs the action.
        let target = host
        let leaving = target?.isWorkroomParticipant == true
        let forget = { [origin] in if let target { Task { await model.forget(target, from: origin) } } }
        // One presentation whose words change, not two: a dialog chosen by branch would put the
        // screen beneath it in a different place in the hierarchy, and rebuild it, on every open.
        content.themedConfirmationDialog(
            leaving
                ? MobileL10n.string("Leave the Linked Workroom on %@?", target?.name ?? "")
                : MobileL10n.string("Forget %@?", target?.name ?? MobileL10n.string("this Mac")),
            message: !leaving
                ? MobileL10n.string("Its private link will be removed from this iPhone. You can pair it again from the Mac.")
                // Held through the account, the membership stays the account's; only this iPhone
                // leaves, and Threading Account can add it back.
                : target?.isAccountMembership == true
                    ? MobileL10n.string("Its questions leave this iPhone and it sends you no more notifications. Your account stays a member, so you can add it again from Threading Account.")
                    : MobileL10n.string("Its questions leave this iPhone and it sends you no more notifications. You can be invited again."),
            isPresented: Binding(get: { host != nil }, set: { if !$0 { host = nil } }),
            actions: [
                leaving
                    ? ThemedDialogAction("Leave", systemImage: "rectangle.portrait.and.arrow.right",
                                         role: .destructive, perform: forget)
                    : ThemedDialogAction("Forget Mac", systemImage: "trash", role: .destructive, perform: forget),
                ThemedDialogAction("Cancel", role: .cancel),
            ]
        )
    }
}

private enum MobileSettingsRowDefaults {
    /// A record on its way out, while its Mac is told.
    static let departingOpacity = 0.5
}

/// A paired Mac and the identity code under it.
///
/// The code is monospaced because it is 26 characters being compared character by character
/// against another screen, and it is not a secret: it is the public half of a certificate, and
/// the whole point of it is being read across a room.
///
/// Its menu — the trailing button, or a long press — switches to the record or forgets it.
private struct PairedMacRow: View {
    @Environment(\.remoteTheme) private var theme
    let mac: PairedMacPresentation
    let isForgetting: Bool
    let open: () -> Void
    let forget: () -> Void

    var body: some View {
        MobileSettingsRow(
            symbol: mac.symbol,
            title: .verbatim(mac.title),
            detail: detail.map { .verbatim($0) },
            detailStyle: showsCode ? .code : .plain,
            spokenDetail: showsCode ? mac.identityCode.map { MobileL10n.string("Identity code %@", $0) } : nil
        ) {
            if mac.isActive {
                Image(systemName: "checkmark")
                    .font(theme.chromeSwiftUIFont(.footnote, weight: .semibold))
                    .foregroundStyle(theme.accent)
                    .accessibilityLabel(MobileL10n.string("Connected"))
            }
            if !isForgetting {
                Menu { actions } label: {
                    Image(systemName: "ellipsis")
                        .font(theme.chromeSwiftUIFont(.body, weight: .semibold))
                        .foregroundStyle(theme.secondaryLabel)
                        .frame(width: MobileDesign.Size.minimumTapTarget, height: MobileDesign.Size.minimumTapTarget)
                        .contentShape(Rectangle())
                }
                // The target is a whole 44 points; its glyph ends where the card's other
                // trailing marks do.
                .padding(.trailing, -menuSlack)
                .accessibilityLabel(MobileL10n.string("Actions for %@", mac.title))
            }
        }
        .opacity(isForgetting ? MobileSettingsRowDefaults.departingOpacity : 1)
        .contextMenu { if !isForgetting { actions } }
    }

    /// Its Mac is being told while it is removed, within `RemoteHostForgetting.budget`; the row
    /// goes when the record does. Otherwise what this phone holds there, or the identity code.
    private var detail: String? {
        if isForgetting { return MobileL10n.string("Removing…") }
        return mac.role ?? mac.identityCode
    }

    private var showsCode: Bool {
        !isForgetting && mac.role == nil && mac.identityCode != nil
    }

    private var menuSlack: CGFloat {
        MobileDesign.Size.opticalInset(
            target: MobileDesign.Size.minimumTapTarget,
            mark: MobileDesign.Size.glyph(.body)
        )
    }

    @ViewBuilder
    private var actions: some View {
        if !mac.isActive {
            Button(action: open) {
                Label(
                    mac.kind == .workroom ? MobileL10n.string("Open Questions") : MobileL10n.string("Switch to This Mac"),
                    systemImage: mac.symbol
                )
            }
        }
        Button(role: .destructive, action: forget) {
            Label(
                mac.kind == .workroom
                    ? MobileL10n.string("Leave Linked Workroom…")
                    : MobileL10n.string("Forget Mac…"),
                systemImage: mac.kind == .workroom ? "rectangle.portrait.and.arrow.right" : "trash"
            )
        }
    }
}

struct CollaborationSettingsView: View {
    @EnvironmentObject private var notifications: RemoteNotificationManager

    var body: some View {
        MobileSettingsPage("Collaboration") {
            MobileSettingsSection(
                "Presence",
                help: MobileSettingsHelp(
                    """
                    Presence stays inside the live session. A shared terminal uses its device \
                    composer so two people cannot mix keystrokes in one TUI line.
                    """
                )
            ) {
                MobileSettingsToggleRow(
                    title: "People in open sessions",
                    detail: "Show who else has a chat open",
                    isOn: $notifications.peoplePresenceEnabled
                )
                MobileSettingsDivider()
                MobileSettingsToggleRow(
                    title: "Typing indicators",
                    detail: "Show when someone is typing",
                    isOn: $notifications.typingIndicatorsEnabled
                )
            }
        }
    }
}

struct MacAppearanceSettingsView: View {
    @EnvironmentObject private var model: RemoteAppModel
    @Environment(\.remoteTheme) private var theme
    @State private var pendingThemeID: String?
    @State private var errorMessage: String?

    var body: some View {
        List {
            if let choices = model.me?.themeCatalog?.appThemes {
                ThemedSettingsSection {
                    ForEach(choices, id: \.id) { option in
                        Button {
                            choose(option.id)
                        } label: {
                            HStack(spacing: MobileDesign.Spacing.medium) {
                                Circle()
                                    .fill(Color(uiColor: UIColor(remoteHex:
                                        option.colors["accent"] ?? "#FFFFFF") ?? .white))
                                    .frame(width: 18, height: 18)
                                    .overlay {
                                        Circle()
                                            .stroke(theme.border, lineWidth: theme.borderWidth)
                                    }
                                Text(option.name)
                                    .foregroundStyle(theme.label)
                                Spacer()
                                if pendingThemeID == option.id {
                                    ProgressView().controlSize(.small)
                                } else if model.me?.theme?.id == option.id {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(theme.accent)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(pendingThemeID != nil)
                    }
                }
            }

            if let errorMessage {
                ThemedSettingsSection {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .font(theme.chromeSwiftUIFont(.footnote))
                        .foregroundStyle(theme.negative)
                }
            }
        }
        .themedSettingsPage(theme)
        .navigationTitle("Mac appearance")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func choose(_ id: String) {
        pendingThemeID = id
        errorMessage = nil
        Task {
            defer { pendingThemeID = nil }
            do {
                try await model.selectAppTheme(id)
            } catch is CancellationError {
                return
            } catch {
                MobileDiagnostics.logDegraded(.themeSelection, error: error)
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct MobileAppIconSettingsView: View {
    @EnvironmentObject private var model: RemoteAppModel
    @Environment(\.remoteTheme) private var theme
    @State private var selectedIconName = UIApplication.shared.alternateIconName
    @State private var pendingIconName: String?
    @State private var errorMessage: String?

    private let columns = [
        GridItem(.adaptive(minimum: 96, maximum: 118), spacing: MobileDesign.Spacing.inset)
    ]

    var body: some View {
        MobileSettingsPage("App icon") {
            if let recommendation {
                MobileSettingsSection {
                    MobileSettingsRow(
                        symbol: "laptopcomputer",
                        title: .verbatim(MobileL10n.string("Your Mac uses %@", recommendation.displayName))
                    )
                }
            }

            VStack(alignment: .leading, spacing: MobileSettingsMetrics.captionSpacing) {
                MobileSettingsCaption(
                    title: "Icons",
                    help: MobileSettingsHelp(
                        "iOS asks for confirmation when you change an app icon. Threading never changes it automatically."
                    )
                )
                .padding(.horizontal, MobileSettingsMetrics.rowInset)

                LazyVGrid(columns: columns, spacing: MobileDesign.Spacing.large) {
                    ForEach(MobileAppIconChoice.all) { choice in
                        Button {
                            select(choice)
                        } label: {
                            VStack(spacing: MobileDesign.Spacing.small) {
                                ZStack(alignment: .topTrailing) {
                                    Image(choice.previewAssetName)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: 76, height: 76)
                                        .clipShape(RoundedRectangle(cornerRadius: 17))
                                        .shadow(color: .black.opacity(0.22), radius: 5, y: 3)

                                    if selectedIconName == choice.alternateIconName {
                                        Image(systemName: "checkmark.circle.fill")
                                            .symbolRenderingMode(.palette)
                                            .foregroundStyle(theme.ground, theme.accent)
                                            .background(theme.ground, in: Circle())
                                            .offset(x: 6, y: -6)
                                    } else if pendingIconName == choice.alternateIconName {
                                        ProgressView()
                                            .controlSize(.small)
                                            .padding(4)
                                            .background(theme.elevated, in: Circle())
                                            .offset(x: 6, y: -6)
                                    }
                                }

                                Text(choice.displayName)
                                    .font(theme.chromeSwiftUIFont(.caption, weight: .medium))
                                    .foregroundStyle(theme.label)
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                                    .frame(minHeight: 32, alignment: .top)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                        .disabled(pendingIconName != nil)
                        .accessibilityLabel(choice.displayName)
                        .accessibilityAddTraits(
                            selectedIconName == choice.alternateIconName ? .isSelected : []
                        )
                    }
                }
            }

            if let errorMessage {
                MobileSettingsNotice(.verbatim(errorMessage), tone: .negative)
            }
        }
        .onAppear { selectedIconName = UIApplication.shared.alternateIconName }
    }

    private var recommendation: MobileAppIconChoice? {
        guard let id = model.me?.theme?.id else { return nil }
        return MobileAppIconChoice.all.first { $0.themeID == id }
    }

    private func select(_ choice: MobileAppIconChoice) {
        guard UIApplication.shared.supportsAlternateIcons,
              selectedIconName != choice.alternateIconName else { return }
        pendingIconName = choice.alternateIconName
        errorMessage = nil
        UIApplication.shared.setAlternateIconName(choice.alternateIconName) { error in
            Task { @MainActor in
                pendingIconName = nil
                if let error {
                    errorMessage = error.localizedDescription
                } else {
                    selectedIconName = choice.alternateIconName
                }
            }
        }
    }
}

struct MobileAppIconChoice: Identifiable, Equatable {
    let themeID: String?
    let displayName: String
    let alternateIconName: String?
    let previewAssetName: String

    var id: String { alternateIconName ?? "default" }

    static let all: [MobileAppIconChoice] = [
        .init(
            themeID: "system",
            displayName: "Threading",
            alternateIconName: nil,
            previewAssetName: "AppIconPreviewDefault"
        ),
        themed("threading", "Threading", "Threading"),
        themed("editorial", "Editorial", "Editorial"),
        themed("cyberpunk", "Cyberpunk", "Cyberpunk"),
        themed("swiss-minimalist", "Swiss Minimalist", "SwissMinimalist"),
        themed("bauhaus", "Bauhaus", "Bauhaus"),
        themed("art-deco", "Art Deco", "ArtDeco"),
        themed("neo-brutalism", "Neo Brutalism", "NeoBrutalism"),
        themed("claymorphism", "Claymorphism", "Claymorphism"),
        themed("vaporwave", "Vaporwave", "Vaporwave"),
        themed("newsprint", "Newsprint", "Newsprint"),
        themed("botanical", "Botanical", "Botanical"),
        themed("industrial", "Industrial", "Industrial"),
        themed("pure", "Pure", "Pure"),
        themed("cappuccino", "Cappuccino", "Cappuccino"),
        themed("solarized", "Solarized", "Solarized"),
        themed("nord", "Nord", "Nord"),
        themed("dracula", "Dracula", "Dracula"),
        themed("platinum-9", "Mac OS 9 Platinum", "Platinum"),
        themed("aqua-cheetah", "Mac OS X Aqua", "Aqua"),
        themed("aqua-tiger", "Mac OS X 10.4 Tiger", "Tiger"),
        themed("beos-r5", "BeOS R5", "BeOS"),
        themed("openstep-42", "OPENSTEP 4.2", "OpenStep"),
        themed("irix-indigo-magic", "IRIX Indigo Magic", "IRIX"),
        themed("amiga-workbench-31", "Amiga Workbench 3.1", "Amiga"),
        themed("retro-98", "Windows 98", "Windows98"),
        themed("tui", "TUI", "TUI"),
        themed("classic-player", "Classic Player", "ClassicPlayer"),
        themed("christmas", "Christmas", "Christmas"),
    ]

    @MainActor static var current: MobileAppIconChoice {
        let name = UIApplication.shared.alternateIconName
        return all.first { $0.alternateIconName == name } ?? all[0]
    }

    private static func themed(
        _ themeID: String,
        _ displayName: String,
        _ suffix: String
    ) -> MobileAppIconChoice {
        MobileAppIconChoice(
            themeID: themeID,
            displayName: displayName,
            alternateIconName: "AppIconTheme\(suffix)",
            previewAssetName: "AppIconPreview\(suffix)"
        )
    }
}
