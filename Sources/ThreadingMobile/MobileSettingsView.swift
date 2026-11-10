import SwiftUI
import ThreadingRemoteKit
import UIKit

struct MobileSettingsView: View {
    @EnvironmentObject private var model: RemoteAppModel
    @EnvironmentObject private var notifications: RemoteNotificationManager
    @Environment(\.remoteTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @AppStorage(MobileSessionAccountBadgePreference.key)
    private var showsAccountBadge = MobileSessionAccountBadgePreference.defaultValue
    @AppStorage(MobileThemeMotionPreferences.motionKey) private var themeMotion = true
    @AppStorage(MobileThemeMotionPreferences.reactionsKey) private var themeReactions = false
    @AppStorage(MobileThemeMotionPreferences.strengthKey) private var reactionStrength = 100.0
    @AppStorage(MobileThemeMotionPreferences.extensionBackdropsKey) private var extensionBackdrops = true
    @ObservedObject private var sentryDiagnostics = MobileSentryDiagnosticsStatus.shared
    @ObservedObject private var account = MobileAccount.shared
    /// Mirror's switches live outside SwiftUI's store; a bump re-reads them.
    @State private var mirrorSettingsRevision = 0
    /// The paired record a person asked to forget or leave, while the confirmation is up.
    @State private var forgetting: PairedRemoteHost?
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: MobileDesign.Spacing.pane) {
                    let macs = PairedMacPresentation.rows(
                        hosts: model.hosts,
                        activeHostID: model.activeHostID
                    )
                    if !macs.isEmpty {
                        settingsSection(
                            "Macs",
                            footer: MobileL10n.string(
                                "The code under a Mac is the identity this iPhone pins. It is "
                                    + "the same code that Mac prints under This Mac’s Identity, "
                                    + "so the two can be compared by eye."
                            )
                        ) {
                            ForEach(Array(macs.enumerated()), id: \.element.id) { index, mac in
                                if index > 0 { ThemedRowDivider() }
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

                    settingsSection("Account") {
                        SettingsNavigationRow(
                            symbol: "person.crop.circle",
                            title: "Threading Account",
                            detail: account.phase == .signedOut ? "Not signed in" : "Signed in with Apple"
                        ) {
                            MobileAccountView()
                        }
                    }

                    settingsSection("Appearance") {
                        SettingsNavigationRow(
                            symbol: "app.dashed",
                            title: "App icon",
                            detail: LocalizedStringKey(MobileAppIconChoice.current.displayName)
                        ) {
                            MobileAppIconSettingsView()
                        }

                        if model.canManageThemes {
                            ThemedRowDivider()
                            SettingsNavigationRow(
                                symbol: "paintpalette",
                                title: "Mac appearance",
                                detail: model.appTheme.map { LocalizedStringKey($0.name) }
                            ) {
                                MacAppearanceSettingsView()
                            }
                        }

                        ThemedRowDivider()
                        SettingsToggleRow(symbol: "sparkles", title: "Theme motion", detail: nil, isOn: $themeMotion)
                        ThemedRowDivider()
                        SettingsToggleRow(symbol: "waveform", title: "Workload reactions", detail: nil, isOn: $themeReactions)
                        ThemedRowDivider()
                        VStack(alignment: .leading) {
                            Text("Reaction strength")
                            Slider(value: $reactionStrength, in: 0...200, step: 10)
                                .accessibilityLabel(Text("Reaction strength"))
                            Text(reactionStrength / 100, format: .percent.precision(.fractionLength(0)))
                                .foregroundStyle(theme.secondaryLabel)
                        }
                        .padding(MobileDesign.Spacing.inset)
                        .disabled(!themeReactions)

                        ThemedRowDivider()
                        SettingsToggleRow(
                            symbol: "cube.transparent",
                            title: "Extension backdrops",
                            detail: "Show the Mac’s extension backdrop on this iPhone",
                            isOn: $extensionBackdrops
                        )

                        ThemedRowDivider()
                        SettingsToggleRow(
                            symbol: "person.text.rectangle",
                            title: "Account badge",
                            detail: "Show on session usage controls",
                            isOn: $showsAccountBadge
                        )
                    }

                    settingsSection("On this iPhone") {
                        SettingsNavigationRow(
                            symbol: "person.2",
                            title: "Collaboration",
                            detail: "Presence and typing"
                        ) {
                            CollaborationSettingsView()
                        }

                        ThemedRowDivider()
                        SettingsNavigationRow(
                            symbol: "keyboard",
                            title: "Terminal keys",
                            detail: "The key bar under a remote terminal"
                        ) {
                            TerminalKeyboardAgentList()
                        }

                        ThemedRowDivider()
                        SettingsNavigationRow(
                            symbol: "bell",
                            title: "Notifications",
                            detail: notificationStatus
                        ) {
                            NotificationSettingsView()
                        }

                        ThemedRowDivider()
                        SettingsNavigationRow(
                            symbol: "speedometer",
                            title: "Advanced",
                            detail: "Connection reuse, metrics and checkups"
                        ) {
                            AdvancedConnectionSettingsView()
                        }
                    }

                    settingsSection("Widgets", footer: widgetFooter) {
                        SettingsToggleRow(
                            symbol: "chart.pie",
                            title: "Use this Mac for widgets",
                            detail: model.activeHost.map { LocalizedStringKey($0.name) },
                            isOn: Binding(
                                get: { model.widgetHostID != nil && model.widgetHostID == model.activeHostID },
                                set: { model.setWidgetsEnabled($0) }
                            )
                        )
                        .disabled(model.isDemo || model.activeHost == nil
                            || (model.widgetHostID != model.activeHostID && !model.canReadUsage))
                    }

                    if let host = model.activeHost, host.isOwnerDevice,
                       model.me?.features?.contains(RemoteRESTFeature.mirror.rawValue) == true {
                        settingsSection("Mirror", footer: MobileL10n.string(
                            "Mirror shows the page you are working on at the Mac full screen on this "
                                + "iPhone. It never takes the screen while you are typing or touching it."
                        )) {
                            let _ = mirrorSettingsRevision
                            SettingsToggleRow(
                                symbol: "iphone.radiowaves.left.and.right",
                                title: "Allow Mirror from this Mac",
                                detail: LocalizedStringKey(host.name),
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
                            ThemedRowDivider()
                            Button {
                                MobileMirrorGuideStore.shared.resetGuide()
                                mirrorSettingsRevision += 1
                            } label: {
                                SettingsRow(
                                    symbol: "hand.raised.fingers.spread",
                                    title: "Show the Controls Guide Again",
                                    detail: "On the next mirror"
                                )
                                .padding(.horizontal, MobileDesign.Spacing.inset)
                                .padding(.vertical, MobileDesign.Spacing.small)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!MobileMirrorGuideStore.shared.hasCompletedGuide)
                        }
                    }

                    settingsSection("Security") {
                        SettingsNavigationRow(
                            symbol: "faceid",
                            title: "Face ID Approvals",
                            detail: "keyvault on your Mac"
                        ) {
                            MobileSecretApprovals()
                        }
                    }

                    settingsSection("Support") {
                        SettingsNavigationRow(
                            symbol: "stethoscope",
                            title: "Diagnostics",
                            detail: model.activeHost.map { LocalizedStringKey($0.name) }
                        ) {
                            RemoteDiagnosticsView()
                        }

                        ThemedRowDivider()
                        SettingsNavigationRow(
                            symbol: "waveform.path.ecg",
                            title: "App diagnostics",
                            detail: sentryDiagnostics.isEnabled ? "On" : "Off"
                        ) {
                            SentryDiagnosticsSettingsView()
                        }
                    }

#if DEBUG
                    // Keep ordinary DEBUG labs discoverable without putting developer chrome
                    // into the canonical shipping-Settings evidence.
                    if ProcessInfo.processInfo.environment[
                        "THREADING_MOBILE_UI_EVIDENCE_ID"
                    ] == nil {
                        settingsSection("Developer") {
                            SettingsNavigationRow(
                                symbol: "square.grid.2x2",
                                title: "Connection progress",
                                detail: "Body and navigation loading states"
                            ) {
                                MobileConnectionProgressLab()
                            }
                        }
                    }
#endif

                    Text("These iPhone preferences are available before you connect a Mac.")
                        .font(theme.chromeSwiftUIFont(.footnote))
                        .foregroundStyle(theme.secondaryLabel)
                        .padding(.horizontal, MobileDesign.Spacing.tight)
                }
                .padding(.horizontal, MobileDesign.Spacing.inset)
                .padding(.top, MobileDesign.Spacing.medium)
                .padding(.bottom, MobileDesign.Spacing.pane)
            }
            .mobileThemeBackdrop(theme)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(theme.surface, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmsForgetting($forgetting)
        }
        .presentationDetents([.large])
    }

    private var widgetFooter: String {
        if let issue = model.widgetIssue { return issue.message }
        return MobileL10n.string(
            "Add a Threading widget from the Home Screen or Lock Screen, then edit it to choose an account. "
                + "Usage updates while this Mac is open on your iPhone. Older readings are marked as cached."
        )
    }

    /// A titled group of rows, with an optional line under it saying what they are.
    ///
    /// The footer is a `String` rather than a `LocalizedStringKey` because it is a sentence
    /// rather than a label: it is too long for one source line, and a key assembled from two
    /// literals is a key no catalogue has. It arrives already localized through `MobileL10n`,
    /// which is also what makes the localization lint check that the sentence exists.
    private func settingsSection<Content: View>(
        _ title: LocalizedStringKey,
        footer: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.small) {
            Text(title)
                .font(theme.chromeSwiftUIFont(.headline))
                .foregroundStyle(theme.label)
                .padding(.horizontal, MobileDesign.Spacing.inset)
            ThemedRowGroup(content: content)
            if let footer {
                Text(footer)
                    .font(theme.chromeSwiftUIFont(.footnote))
                    .foregroundStyle(theme.secondaryLabel)
                    .padding(.horizontal, MobileDesign.Spacing.inset)
            }
        }
    }

    private var notificationStatus: LocalizedStringKey {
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
    func confirmsForgetting(_ host: Binding<PairedRemoteHost?>) -> some View {
        modifier(PairingForgetConfirmation(host: host))
    }
}

private struct PairingForgetConfirmation: ViewModifier {
    @EnvironmentObject private var model: RemoteAppModel
    @Binding var host: PairedRemoteHost?

    func body(content: Content) -> some View {
        // Captured here: the dialog may clear the binding before it runs the action.
        let target = host
        let leaving = target?.isWorkroomParticipant == true
        let forget = { if let target { Task { await model.forget(target) } } }
        // One presentation whose words change, not two: a dialog chosen by branch would put the
        // screen beneath it in a different place in the hierarchy, and rebuild it, on every open.
        content.themedConfirmationDialog(
            leaving
                ? MobileL10n.string("Leave the Linked Workroom on %@?", target?.name ?? "")
                : MobileL10n.string("Forget %@?", target?.name ?? MobileL10n.string("this Mac")),
            message: leaving
                ? MobileL10n.string("Its questions leave this iPhone and it sends you no more notifications. You can be invited again.")
                : MobileL10n.string("Its private link will be removed from this iPhone. You can pair it again from the Mac."),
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
        HStack(spacing: MobileDesign.Spacing.medium) {
            Image(systemName: mac.symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(theme.accent)
                .frame(
                    width: MobileDesign.Size.minimumTapTarget,
                    height: MobileDesign.Size.minimumTapTarget
                )
                .background(
                    theme.accentMuted,
                    in: RoundedRectangle(cornerRadius: theme.controlRadius)
                )
            VStack(alignment: .leading, spacing: MobileDesign.Spacing.hairline) {
                Text(mac.title)
                    .foregroundStyle(theme.label)
                if isForgetting {
                    // Its Mac is being told, within `RemoteHostForgetting.budget`; the row goes
                    // when the record does.
                    Text(MobileL10n.string("Removing…"))
                        .font(.caption)
                        .foregroundStyle(theme.secondaryLabel)
                } else if let role = mac.role {
                    Text(role)
                        .font(.caption)
                        .foregroundStyle(theme.secondaryLabel)
                } else if let code = mac.identityCode {
                    Text(code)
                        .font(.caption.monospaced())
                        .foregroundStyle(theme.tertiaryLabel)
                        .accessibilityLabel(MobileL10n.string("Identity code %@", code))
                }
            }
            Spacer(minLength: MobileDesign.Spacing.small)
            if mac.isActive {
                Image(systemName: "checkmark")
                    .font(theme.chromeSwiftUIFont(.caption, weight: .semibold))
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
                .accessibilityLabel(MobileL10n.string("Actions for %@", mac.title))
            }
        }
        .padding(.leading, MobileDesign.Spacing.inset)
        .padding(.trailing, MobileDesign.Spacing.small)
        .padding(.vertical, MobileDesign.Spacing.small)
        .opacity(isForgetting ? MobileSettingsRowDefaults.departingOpacity : 1)
        .contentShape(Rectangle())
        .contextMenu { if !isForgetting { actions } }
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

private struct SettingsRow: View {
    @Environment(\.remoteTheme) private var theme
    let symbol: String
    let title: LocalizedStringKey
    let detail: LocalizedStringKey?

    init(symbol: String, title: LocalizedStringKey, detail: LocalizedStringKey? = nil) {
        self.symbol = symbol
        self.title = title
        self.detail = detail
    }

    var body: some View {
        HStack(spacing: MobileDesign.Spacing.medium) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(theme.accent)
                .frame(
                    width: MobileDesign.Size.minimumTapTarget,
                    height: MobileDesign.Size.minimumTapTarget
                )
                .background(
                    theme.accentMuted,
                    in: RoundedRectangle(cornerRadius: theme.controlRadius)
                )
            VStack(alignment: .leading, spacing: MobileDesign.Spacing.hairline) {
                Text(title)
                    .foregroundStyle(theme.label)
                if let detail {
                    Text(detail)
                        .font(theme.chromeSwiftUIFont(.caption))
                        .foregroundStyle(theme.secondaryLabel)
                        .lineLimit(1)
                }
            }
        }
        .contentShape(Rectangle())
    }
}

private struct SettingsNavigationRow<Destination: View>: View {
    @Environment(\.remoteTheme) private var theme
    let symbol: String
    let title: LocalizedStringKey
    let detail: LocalizedStringKey?
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        NavigationLink {
            destination()
        } label: {
            HStack(spacing: MobileDesign.Spacing.small) {
                SettingsRow(symbol: symbol, title: title, detail: detail)
                Spacer(minLength: MobileDesign.Spacing.small)
                Image(systemName: "chevron.right")
                    .font(theme.chromeSwiftUIFont(.caption, weight: .semibold))
                    .foregroundStyle(theme.tertiaryLabel)
            }
            .padding(.horizontal, MobileDesign.Spacing.inset)
            .padding(.vertical, MobileDesign.Spacing.small)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct SettingsToggleRow: View {
    @Environment(\.remoteTheme) private var theme
    let symbol: String
    let title: LocalizedStringKey
    let detail: LocalizedStringKey?
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            SettingsRow(symbol: symbol, title: title, detail: detail)
        }
        .tint(theme.accent)
        .padding(.horizontal, MobileDesign.Spacing.inset)
        .padding(.vertical, MobileDesign.Spacing.small)
    }
}

struct CollaborationSettingsView: View {
    @EnvironmentObject private var notifications: RemoteNotificationManager
    @Environment(\.remoteTheme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MobileDesign.Spacing.small) {
                ThemedRowGroup {
                    Toggle("People in open sessions", isOn: $notifications.peoplePresenceEnabled)
                        .padding(.horizontal, MobileDesign.Spacing.inset)
                        .padding(.vertical, MobileDesign.Spacing.small)
                    ThemedRowDivider()
                    Toggle("Typing indicators", isOn: $notifications.typingIndicatorsEnabled)
                        .padding(.horizontal, MobileDesign.Spacing.inset)
                        .padding(.vertical, MobileDesign.Spacing.small)
                }

                Text(MobileL10n.string(
                    """
                    Presence stays inside the live session. A shared terminal uses its device \
                    composer so two people cannot mix keystrokes in one TUI line.
                    """
                ))
                .font(theme.chromeSwiftUIFont(.footnote))
                .foregroundStyle(theme.secondaryLabel)
                .padding(.horizontal, MobileDesign.Spacing.inset)
            }
            .padding(MobileDesign.Spacing.inset)
        }
        .mobileThemeBackdrop(theme)
        .navigationTitle("Collaboration")
        .navigationBarTitleDisplayMode(.inline)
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
        ScrollView {
            VStack(alignment: .leading, spacing: MobileDesign.Spacing.pane) {
                if let recommendation {
                    Label(
                        MobileL10n.string("Your Mac uses %@", recommendation.displayName),
                        systemImage: "laptopcomputer"
                    )
                    .font(theme.chromeSwiftUIFont(.subheadline))
                    .foregroundStyle(theme.secondaryLabel)
                    .padding(MobileDesign.Spacing.medium)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        theme.panel,
                        in: RoundedRectangle(cornerRadius: theme.controlRadius)
                    )
                }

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

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .font(theme.chromeSwiftUIFont(.footnote))
                        .foregroundStyle(theme.negative)
                }

                Text("iOS asks for confirmation when you change an app icon. Threading never changes it automatically.")
                    .font(theme.chromeSwiftUIFont(.footnote))
                    .foregroundStyle(theme.secondaryLabel)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(MobileDesign.Spacing.large)
        }
        .mobileThemeBackdrop(theme)
        .navigationTitle("App icon")
        .navigationBarTitleDisplayMode(.inline)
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
