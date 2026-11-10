import AuthenticationServices
import SwiftUI
import ThreadingPeerTransport
import ThreadingRemoteKit
import UIKit

/// Settings ▸ Threading Account: who is signed in, the Macs of the account and the one this
/// iPhone is connected to, the Linked Workrooms the account answers in, and — last, because they
/// are rare — signing out and deleting the account, which Apple requires to be possible in the
/// app.
///
/// Built from the rows Settings uses: an accent tile, a title and a caption, with one compact
/// action on the trailing edge only where there is something to do.
struct MobileAccountView: View {
    @EnvironmentObject private var model: RemoteAppModel
    @ObservedObject private var account: MobileAccount
    @Environment(\.remoteTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @State private var confirmingDeletion = false
    /// The row being linked or added, and why an attempt failed, per row: a Mac's id, or a
    /// membership's `membershipKey`.
    @State private var working: String?
    @State private var failures: [String: String] = [:]

    init(account: MobileAccount = .shared) {
        self.account = account
    }

    var body: some View {
        MobileSettingsPage("Threading Account") {
            switch account.phase {
            case .signedOut: signedOut
            case .signedIn: signedIn
            case .unavailable:
                MobileSettingsSection {
                    MobileSettingsRow(
                        symbol: "lock",
                        title: "Threading Account",
                        detail: "Unlock this iPhone to read your Threading account."
                    )
                }
            }
            if let failure = account.failure {
                MobileSettingsNotice(.verbatim(failure))
                    .accessibilityIdentifier("account.failure")
            }
        }
        .task {
            account.publishIdentities(from: model.hosts)
            await account.refreshHosts()
        }
        .themedConfirmationDialog(
            "Delete your Threading account?",
            message: account.memberships.isEmpty
                ? "Your Macs leave the account and keep working on this iPhone as before. Signing in again later starts a new account."
                : "Your Macs leave the account and keep working on this iPhone as before, and the Linked Workrooms you joined with it end. Signing in again later starts a new account.",
            isPresented: $confirmingDeletion,
            actions: [
                ThemedDialogAction("Delete Account", role: .destructive) {
                    Task { _ = await account.deleteAccount() }
                },
                ThemedDialogAction("Cancel", role: .cancel) {},
            ]
        )
    }

    // MARK: - Signed out

    /// What signing in buys, the button, and — because it decides whether to bother at all —
    /// that pairing never needs it.
    private var signedOut: some View {
        MobileSettingsSection {
            VStack(alignment: .leading, spacing: MobileDesign.Spacing.medium) {
                Text("Sign in once, and this iPhone reaches every Mac linked to your account — after a reinstall or on a new phone — without scanning a code.")
                    .font(theme.chromeSwiftUIFont(.subheadline))
                    .foregroundStyle(theme.label)
                    .fixedSize(horizontal: false, vertical: true)
                SignInWithAppleButton(.signIn) { request in
                    account.prepare(request)
                } onCompletion: { result in
                    Task { await account.completeSignIn(result) }
                }
                .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                .frame(height: MobileDesign.Size.dialogActionHeight)
                .disabled(account.isWorking)
                .opacity(account.isWorking ? MobileAccountViewDefaults.workingOpacity : 1)
                .accessibilityIdentifier("account.sign-in")
                Text("Pairing on your own network or over Tailscale never needs an account.")
                    .font(theme.chromeSwiftUIFont(.footnote))
                    .foregroundStyle(theme.secondaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(MobileSettingsMetrics.rowInset)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Signed in

    @ViewBuilder
    private var signedIn: some View {
        MobileSettingsSection {
            MobileSettingsRow(
                symbol: "person.crop.circle.badge.checkmark",
                title: "Signed in with Apple",
                detail: "No name or email is kept."
            )
        }

        MobileSettingsSection(
            "Macs",
            help: MobileSettingsHelp(
                "A linked Mac can be reached from every iPhone you sign in on. Its identity code travels between your devices in iCloud Keychain, never through the Threading service."
            )
        ) {
            let macs = rows
            if macs.isEmpty {
                MobileSettingsRow(
                    symbol: "desktopcomputer",
                    title: "No Macs yet",
                    detail: "Connect to a Mac you own over Hosted Direct to link it."
                )
            }
            ForEach(Array(macs.enumerated()), id: \.element.id) { index, mac in
                if index > 0 { MobileSettingsDivider(afterTile: true) }
                macRow(mac)
            }
        }

        if !account.memberships.isEmpty {
            MobileSettingsSection("Linked Workrooms") {
                ForEach(Array(account.memberships.enumerated()), id: \.element.hostID) { index, membership in
                    if index > 0 { MobileSettingsDivider(afterTile: true) }
                    membershipRow(membership)
                }
            }
        }

        MobileSettingsSection {
            MobileSettingsActionRow(title: "Sign Out") {
                Task { await account.signOut() }
            }
            .accessibilityIdentifier("account.sign-out")
            MobileSettingsDivider()
            MobileSettingsActionRow(title: "Delete Account…", role: .destructive) {
                confirmingDeletion = true
            }
            .accessibilityIdentifier("account.delete")
        }
        .disabled(account.isWorking)
    }

    // MARK: - Macs

    private enum MacState { case here, addable, needsCode, linkable }

    private struct MacEntry: Identifiable {
        let id: String
        let name: String
        let state: MacState
    }

    /// The account's Macs, and the Mac this iPhone is connected to when it is not in the account
    /// yet, first: that is the one there is something to do with.
    private var rows: [MacEntry] {
        var entries = account.hosts.map { host -> MacEntry in
            let state: MacState
            if model.hosts.contains(where: { $0.isOwnerDevice && $0.hostID == host.hostID }) {
                state = .here
            } else if account.addableHostIDs.contains(host.hostID) {
                state = .addable
            } else {
                state = .needsCode
            }
            return MacEntry(id: host.hostID, name: host.displayName, state: state)
        }
        if let host = model.activeHost, host.isOwnerDevice, host.hostedServiceURL != nil,
           let hostID = host.hostID, !account.isLinked(hostID: hostID) {
            entries.insert(MacEntry(id: hostID, name: host.name, state: .linkable), at: 0)
        }
        return entries
    }

    private func macRow(_ mac: MacEntry) -> some View {
        entryRow(id: mac.id, symbol: "desktopcomputer", name: mac.name, detail: detail(for: mac.state)) {
            switch mac.state {
            case .linkable:
                compactButton(working == mac.id ? MobileL10n.string("Linking…") : MobileL10n.string("Link"),
                              accessibility: MobileL10n.string("Link %@ to your account", mac.name)) { link() }
                    .accessibilityIdentifier("account.link")
            case .addable:
                compactButton(working == mac.id ? MobileL10n.string("Adding…") : MobileL10n.string("Add"),
                              accessibility: MobileL10n.string("Add %@ to this iPhone", mac.name)) { add(mac) }
            case .here:
                onThisIPhoneMark
            case .needsCode:
                EmptyView()
            }
        }
    }

    // MARK: - Linked Workrooms

    /// A membership's key in `working` and `failures`, apart from any Mac row's.
    private static func membershipKey(_ hostID: String) -> String { "workroom:" + hostID }

    private func membershipRow(_ membership: PeerAccountMembership) -> some View {
        let key = Self.membershipKey(membership.hostID)
        let placement = account.placement(of: membership, paired: model.hosts)
        return entryRow(id: key, symbol: "questionmark.bubble", name: membership.displayName,
                        detail: detail(for: placement)) {
            switch placement {
            case .addable:
                compactButton(working == key ? MobileL10n.string("Adding…") : MobileL10n.string("Add"),
                              accessibility: MobileL10n.string("Add %@ to this iPhone", membership.displayName)) {
                    add(membership)
                }
                .accessibilityIdentifier("account.add-membership")
            case .here:
                onThisIPhoneMark
            case .needsInvitation:
                EmptyView()
            }
        }
    }

    private func detail(for placement: MobileMembershipPlacement) -> String {
        switch placement {
        case .here: MobileL10n.string("On this iPhone")
        case .addable: MobileL10n.string("Not on this iPhone yet")
        case .needsInvitation: MobileL10n.string("Open its invitation on this iPhone")
        }
    }

    /// Pinned to the identity another iPhone of this person verified, and held through the
    /// account like the iPhone that first accepted the invitation.
    private func add(_ membership: PeerAccountMembership) {
        run(Self.membershipKey(membership.hostID),
            otherwise: MobileL10n.string("%@ couldn’t be added. Make sure it is awake and try again.",
                                         membership.displayName),
            explainsServiceRefusals: true) {
            let pairing = try await account.memberPairingLink(hostID: membership.hostID,
                                                              deviceID: RemoteDeviceIdentity.current)
            try await model.pair(pairing, displayName: UIDevice.current.name)
        }
    }

    // MARK: - Rows

    /// A tile, a name, a caption and one trailing control, with the reason under it when the
    /// control's last attempt failed.
    private func entryRow<Trailing: View>(
        id: String,
        symbol: String,
        name: String,
        detail: String,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            MobileSettingsRow(symbol: symbol, title: .verbatim(name), detail: .verbatim(detail)) {
                trailing()
            }
            if let failure = failures[id] {
                MobileSettingsNotice(.verbatim(failure))
                    .padding(.leading, MobileSettingsMetrics.textAfterTile - MobileSettingsMetrics.rowInset)
                    .padding(.bottom, MobileSettingsMetrics.rowVerticalInset)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var onThisIPhoneMark: some View {
        Image(systemName: "checkmark")
            .font(theme.chromeSwiftUIFont(.footnote, weight: .semibold))
            .foregroundStyle(theme.positive)
            .accessibilityHidden(true)
    }

    private func detail(for state: MacState) -> String {
        switch state {
        case .here: MobileL10n.string("On this iPhone")
        case .addable: MobileL10n.string("Not on this iPhone yet")
        case .needsCode: MobileL10n.string("Scan its code once on this iPhone")
        case .linkable: MobileL10n.string("Not in your account yet")
        }
    }

    private func link() {
        guard let client = model.client, let hostID = model.activeHost?.hostID else { return }
        run(hostID) {
            do {
                try await account.link(try await client.issueHostedLinkCode())
            } catch RemoteClientError.server(status: 409, _, _) {
                await account.refreshHosts()
                throw MobileAccount.Failure.alreadyLinked
            }
        }
    }

    private func add(_ mac: MacEntry) {
        run(mac.id, otherwise: MobileL10n.string("%@ couldn’t be added. Make sure it is awake and try again.", mac.name)) {
            let link = try await account.pairingLink(hostID: mac.id, deviceID: RemoteDeviceIdentity.current)
            try await model.pair(link, displayName: UIDevice.current.name)
        }
    }

    /// Runs one row's action and keeps why it failed under that row. `explainsServiceRefusals`
    /// lets the service's own refusals speak — a membership's are specific — where the generic
    /// sentence would otherwise stand in for them.
    private func run(_ key: String, otherwise: String? = nil, explainsServiceRefusals: Bool = false,
                     _ operation: @escaping @MainActor () async throws -> Void) {
        working = key
        failures[key] = nil
        Task {
            defer { working = nil }
            do {
                try await operation()
            } catch let failure as MobileAccount.Failure {
                failures[key] = MobileAccount.words(for: failure)
            } catch let error where explainsServiceRefusals && Self.isServiceRefusal(error) {
                failures[key] = MobileAccount.words(for: error)
            } catch let error as RemoteClientError {
                failures[key] = otherwise ?? error.localizedDescription
            } catch {
                failures[key] = otherwise ?? MobileAccount.words(for: error)
            }
        }
    }

    private static func isServiceRefusal(_ error: Error) -> Bool {
        if case PeerControlPlaneError.rejected = error { return true }
        return false
    }

    // MARK: - Pieces

    private func compactButton(_ title: String, accessibility: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title) }
            .buttonStyle(MobileThemedActionButtonStyle(kind: .secondary, theme: theme, width: .intrinsic))
            .disabled(working != nil || account.isWorking)
            .accessibilityLabel(accessibility)
    }
}

enum MobileAccountViewDefaults {
    static let workingOpacity = 0.5
}
