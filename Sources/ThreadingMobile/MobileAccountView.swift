import AuthenticationServices
import SwiftUI
import ThreadingPeerTransport
import ThreadingRemoteKit
import UIKit

/// Settings ▸ Threading Account: who is signed in, the Macs of the account and the one this
/// iPhone is connected to, and — last, because they are rare — signing out and deleting the
/// account, which Apple requires to be possible in the app.
///
/// Built from the rows Settings uses: an accent tile, a title and a caption, with one compact
/// action on the trailing edge only where there is something to do.
struct MobileAccountView: View {
    @EnvironmentObject private var model: RemoteAppModel
    @ObservedObject private var account: MobileAccount
    @Environment(\.remoteTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @State private var confirmingDeletion = false
    /// The Mac being linked or added, and why an attempt failed, per Mac.
    @State private var working: String?
    @State private var failures: [String: String] = [:]

    init(account: MobileAccount = .shared) {
        self.account = account
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MobileDesign.Spacing.pane) {
                switch account.phase {
                case .signedOut: signedOut
                case .signedIn: signedIn
                case .unavailable:
                    ThemedRowGroup {
                        AccountRow(symbol: "lock", title: "Threading Account",
                                   detail: MobileL10n.string("Unlock this iPhone to read your Threading account."))
                    }
                }
                if let failure = account.failure {
                    caption(failure, color: theme.warning)
                        .accessibilityIdentifier("account.failure")
                }
            }
            .padding(.horizontal, MobileDesign.Spacing.inset)
            .padding(.vertical, MobileDesign.Spacing.medium)
        }
        .mobileThemeBackdrop(theme)
        .navigationTitle("Threading Account")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            account.publishIdentities(from: model.hosts)
            await account.refreshHosts()
        }
        .themedConfirmationDialog(
            "Delete your Threading account?",
            message: "Your Macs leave the account and keep working on this iPhone as before. Signing in again later starts a new account.",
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

    private var signedOut: some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.small) {
            ThemedRowGroup {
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
                }
                .padding(MobileDesign.Spacing.inset)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            caption(MobileL10n.string("Pairing on your own network or over Tailscale never needs an account."))
        }
    }

    // MARK: - Signed in

    private var signedIn: some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.pane) {
            ThemedRowGroup {
                AccountRow(symbol: "person.crop.circle.badge.checkmark", title: "Signed in with Apple",
                           detail: MobileL10n.string("No name or email is kept."))
            }

            VStack(alignment: .leading, spacing: MobileDesign.Spacing.small) {
                sectionTitle("Macs")
                ThemedRowGroup {
                    let macs = rows
                    if macs.isEmpty {
                        AccountRow(symbol: "desktopcomputer", title: "No Macs yet",
                                   detail: MobileL10n.string("Connect to a Mac you own over Hosted Direct to link it."))
                    }
                    ForEach(Array(macs.enumerated()), id: \.element.id) { index, mac in
                        if index > 0 { ThemedRowDivider(leadingInset: MobileAccountViewDefaults.dividerInset) }
                        macRow(mac)
                    }
                }
                caption(MobileL10n.string("A linked Mac can be reached from every iPhone you sign in on. Its identity code travels between your devices in iCloud Keychain, never through the Threading service."))
            }

            ThemedRowGroup {
                actionRow(MobileL10n.string("Sign Out"), color: theme.label) {
                    Task { await account.signOut() }
                }
                .accessibilityIdentifier("account.sign-out")
                ThemedRowDivider()
                actionRow(MobileL10n.string("Delete Account…"), color: theme.negative) {
                    confirmingDeletion = true
                }
                .accessibilityIdentifier("account.delete")
            }
            .disabled(account.isWorking)
        }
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
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.small) {
            HStack(spacing: MobileDesign.Spacing.medium) {
                AccountTile(symbol: "desktopcomputer")
                VStack(alignment: .leading, spacing: MobileDesign.Spacing.hairline) {
                    Text(verbatim: mac.name)
                        .foregroundStyle(theme.label)
                        .lineLimit(1)
                    Text(detail(for: mac.state))
                        .font(theme.chromeSwiftUIFont(.caption))
                        .foregroundStyle(theme.secondaryLabel)
                        .lineLimit(2)
                }
                Spacer(minLength: MobileDesign.Spacing.small)
                switch mac.state {
                case .linkable:
                    compactButton(working == mac.id ? MobileL10n.string("Linking…") : MobileL10n.string("Link"),
                                  accessibility: MobileL10n.string("Link %@ to your account", mac.name)) { link() }
                        .accessibilityIdentifier("account.link")
                case .addable:
                    compactButton(working == mac.id ? MobileL10n.string("Adding…") : MobileL10n.string("Add"),
                                  accessibility: MobileL10n.string("Add %@ to this iPhone", mac.name)) { add(mac) }
                case .here:
                    Image(systemName: "checkmark")
                        .font(theme.chromeSwiftUIFont(.caption, weight: .semibold))
                        .foregroundStyle(theme.positive)
                        .accessibilityHidden(true)
                case .needsCode:
                    EmptyView()
                }
            }
            if let failure = failures[mac.id] {
                Text(failure)
                    .font(theme.chromeSwiftUIFont(.footnote))
                    .foregroundStyle(theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, MobileDesign.Spacing.inset)
        .padding(.vertical, MobileDesign.Spacing.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private func detail(for state: MacState) -> String {
        switch state {
        case .here: MobileL10n.string("In your account · on this iPhone")
        case .addable: MobileL10n.string("In your account")
        case .needsCode: MobileL10n.string("In your account · scan its code once on this iPhone")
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

    private func run(_ hostID: String, otherwise: String? = nil,
                     _ operation: @escaping @MainActor () async throws -> Void) {
        working = hostID
        failures[hostID] = nil
        Task {
            defer { working = nil }
            do {
                try await operation()
            } catch let failure as MobileAccount.Failure {
                failures[hostID] = MobileAccount.words(for: failure)
            } catch let error as RemoteClientError {
                failures[hostID] = otherwise ?? error.localizedDescription
            } catch {
                failures[hostID] = otherwise ?? MobileAccount.words(for: error)
            }
        }
    }

    // MARK: - Pieces

    private func compactButton(_ title: String, accessibility: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title) }
            .buttonStyle(MobileThemedActionButtonStyle(kind: .secondary, theme: theme, width: .intrinsic))
            .disabled(working != nil || account.isWorking)
            .accessibilityLabel(accessibility)
    }

    private func actionRow(_ title: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .foregroundStyle(color)
                .frame(maxWidth: .infinity, minHeight: MobileDesign.Size.minimumTapTarget, alignment: .leading)
                .padding(.horizontal, MobileDesign.Spacing.inset)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func sectionTitle(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(theme.chromeSwiftUIFont(.headline))
            .foregroundStyle(theme.label)
            .padding(.horizontal, MobileDesign.Spacing.inset)
    }

    private func caption(_ text: String, color: Color? = nil) -> some View {
        Text(text)
            .font(theme.chromeSwiftUIFont(.footnote))
            .foregroundStyle(color ?? theme.secondaryLabel)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, MobileDesign.Spacing.inset)
    }
}

/// The accent tile Settings rows lead with.
private struct AccountTile: View {
    @Environment(\.remoteTheme) private var theme
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: MobileAccountViewDefaults.tileSymbolSize, weight: .semibold))
            .foregroundStyle(theme.accent)
            .frame(width: MobileDesign.Size.minimumTapTarget, height: MobileDesign.Size.minimumTapTarget)
            .background(theme.accentMuted, in: RoundedRectangle(cornerRadius: theme.controlRadius))
            .accessibilityHidden(true)
    }
}

/// A tile, a title and a caption across the whole card.
private struct AccountRow: View {
    @Environment(\.remoteTheme) private var theme
    let symbol: String
    let title: LocalizedStringKey
    let detail: String

    var body: some View {
        HStack(spacing: MobileDesign.Spacing.medium) {
            AccountTile(symbol: symbol)
            VStack(alignment: .leading, spacing: MobileDesign.Spacing.hairline) {
                Text(title)
                    .foregroundStyle(theme.label)
                Text(detail)
                    .font(theme.chromeSwiftUIFont(.caption))
                    .foregroundStyle(theme.secondaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, MobileDesign.Spacing.inset)
        .padding(.vertical, MobileDesign.Spacing.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

enum MobileAccountViewDefaults {
    static let workingOpacity = 0.5
    static let tileSymbolSize: CGFloat = 16
    /// Dividers between Mac rows start at the text, past the tile, as Settings lists do.
    static let dividerInset = MobileDesign.Spacing.inset + MobileDesign.Size.minimumTapTarget + MobileDesign.Spacing.medium
}
