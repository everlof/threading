import AuthenticationServices
import SwiftUI
import ThreadingPeerTransport
import ThreadingRemoteKit
import UIKit

/// Settings ▸ Threading Account: sign in with Apple, link the Mac this iPhone is connected to, and
/// see which Macs the account owns. Signing out and deleting the account are here too; Apple
/// requires deletion to be possible in the app.
struct MobileAccountView: View {
    @EnvironmentObject private var model: RemoteAppModel
    @ObservedObject private var account = MobileAccount.shared
    @Environment(\.remoteTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @State private var confirmingDeletion = false
    @State private var linking = false
    @State private var linkFailure: String?
    /// The account's Mac being added to this iPhone, and why an addition failed, per Mac.
    @State private var adding: String?
    @State private var addFailures: [String: String] = [:]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MobileDesign.Spacing.pane) {
                switch account.phase {
                case .signedOut: signedOut
                case .signedIn: signedIn
                case .unavailable: unavailable
                }
                if let failure = account.failure {
                    Text(failure)
                        .font(theme.chromeSwiftUIFont(.footnote))
                        .foregroundStyle(theme.warning)
                        .padding(.horizontal, MobileDesign.Spacing.inset)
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
        ThemedRowGroup {
            VStack(alignment: .leading, spacing: MobileDesign.Spacing.medium) {
                Text("Sign in once, and this iPhone reaches every Mac linked to your account — after a reinstall or on a new phone — without scanning a code.")
                    .font(theme.chromeSwiftUIFont(.subheadline))
                    .foregroundStyle(theme.label)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Pairing on your own network or over Tailscale never needs an account.")
                    .font(theme.chromeSwiftUIFont(.footnote))
                    .foregroundStyle(theme.secondaryLabel)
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
        }
    }

    private var unavailable: some View {
        ThemedRowGroup {
            Text("Unlock this iPhone to read your Threading account.")
                .font(theme.chromeSwiftUIFont(.subheadline))
                .foregroundStyle(theme.secondaryLabel)
                .padding(MobileDesign.Spacing.inset)
        }
    }

    // MARK: - Signed in

    private var signedIn: some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.pane) {
            section("This Mac") { thisMac }
            if !account.hosts.isEmpty {
                section("Macs in your account") {
                    ForEach(Array(account.hosts.enumerated()), id: \.element.hostID) { index, host in
                        if index > 0 { ThemedRowDivider() }
                        accountMacRow(host)
                    }
                }
            }
            section("Account") {
                VStack(alignment: .leading, spacing: MobileDesign.Spacing.medium) {
                    Label("Signed in with Apple", systemImage: "person.crop.circle.badge.checkmark")
                        .font(theme.chromeSwiftUIFont(.body))
                        .foregroundStyle(theme.label)
                    HStack(spacing: MobileDesign.Spacing.medium) {
                        Button { Task { await account.signOut() } } label: { Text("Sign Out") }
                            .buttonStyle(MobileThemedActionButtonStyle(kind: .secondary, theme: theme, width: .intrinsic))
                            .accessibilityIdentifier("account.sign-out")
                        Button(role: .destructive) { confirmingDeletion = true } label: { Text("Delete Account…") }
                            .buttonStyle(MobileThemedActionButtonStyle(kind: .secondary, theme: theme, width: .intrinsic))
                            .accessibilityIdentifier("account.delete")
                    }
                    .disabled(account.isWorking)
                }
                .padding(MobileDesign.Spacing.inset)
            }
        }
    }

    /// One of the account's Macs: already on this iPhone, addable without its code because
    /// another of this person's phones shared its identity, or waiting for its code once.
    private func accountMacRow(_ host: PeerAccountHost) -> some View {
        let isHere = model.hosts.contains { $0.isOwnerDevice && $0.hostID == host.hostID }
        return VStack(alignment: .leading, spacing: MobileDesign.Spacing.small) {
            HStack(spacing: MobileDesign.Spacing.medium) {
                Label {
                    Text(verbatim: host.displayName)
                        .font(theme.chromeSwiftUIFont(.body))
                        .foregroundStyle(theme.label)
                } icon: {
                    Image(systemName: "desktopcomputer")
                        .foregroundStyle(theme.accent)
                }
                Spacer(minLength: MobileDesign.Spacing.small)
                if isHere {
                    Text("On this iPhone")
                        .font(theme.chromeSwiftUIFont(.footnote))
                        .foregroundStyle(theme.secondaryLabel)
                } else if account.addableHostIDs.contains(host.hostID) {
                    Button { add(host) } label: {
                        Text(adding == host.hostID ? MobileL10n.string("Adding…") : MobileL10n.string("Add"))
                    }
                    .buttonStyle(MobileThemedActionButtonStyle(kind: .primary, theme: theme, width: .intrinsic))
                    .disabled(adding != nil)
                    .accessibilityLabel(MobileL10n.string("Add %@ to this iPhone", host.displayName))
                }
            }
            if !isHere, !account.addableHostIDs.contains(host.hostID) {
                Text("Scan its code once on this iPhone, or open Threading on an iPhone already paired with it.")
                    .font(theme.chromeSwiftUIFont(.footnote))
                    .foregroundStyle(theme.secondaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let failure = addFailures[host.hostID] {
                Text(failure)
                    .font(theme.chromeSwiftUIFont(.footnote))
                    .foregroundStyle(theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(MobileDesign.Spacing.inset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func add(_ host: PeerAccountHost) {
        adding = host.hostID
        addFailures[host.hostID] = nil
        Task {
            defer { adding = nil }
            do {
                let link = try await account.pairingLink(hostID: host.hostID, deviceID: RemoteDeviceIdentity.current)
                try await model.pair(link, displayName: UIDevice.current.name)
            } catch {
                addFailures[host.hostID] = (error as? MobileAccount.Failure).map(MobileAccount.words(for:))
                    ?? MobileL10n.string("%@ couldn’t be added. Make sure it is awake and try again.", host.displayName)
            }
        }
    }

    /// The Mac this iPhone is connected to, and whether it belongs to the account. Linking needs
    /// an owner connection over Hosted Direct: the Mac issues the code to its owner only.
    @ViewBuilder
    private var thisMac: some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.medium) {
            if let host = model.activeHost, host.isOwnerDevice, host.hostedServiceURL != nil {
                if account.isLinked(hostID: host.hostID) {
                    Label(MobileL10n.string("%@ is in your account", host.name), systemImage: "checkmark.circle.fill")
                        .font(theme.chromeSwiftUIFont(.body))
                        .foregroundStyle(theme.label)
                        .accessibilityIdentifier("account.linked")
                } else {
                    Text("Linking lets this account reach \(host.name) from any iPhone you sign in on.")
                        .font(theme.chromeSwiftUIFont(.subheadline))
                        .foregroundStyle(theme.secondaryLabel)
                        .fixedSize(horizontal: false, vertical: true)
                    Button { link() } label: {
                        Text(linking ? MobileL10n.string("Linking…") : MobileL10n.string("Link %@ to Your Account", host.name))
                    }
                    .buttonStyle(MobileThemedActionButtonStyle(kind: .primary, theme: theme))
                    .disabled(linking || account.isWorking)
                    .accessibilityIdentifier("account.link")
                    if let linkFailure {
                        Text(linkFailure)
                            .font(theme.chromeSwiftUIFont(.footnote))
                            .foregroundStyle(theme.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                Text("Connect to a Mac you own over Hosted Direct to link it to your account.")
                    .font(theme.chromeSwiftUIFont(.subheadline))
                    .foregroundStyle(theme.secondaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(MobileDesign.Spacing.inset)
    }

    private func link() {
        guard let client = model.client else { return }
        linking = true
        linkFailure = nil
        Task {
            defer { linking = false }
            do {
                try await account.link(try await client.issueHostedLinkCode())
            } catch RemoteClientError.server(status: 409, _, _) {
                await account.refreshHosts()
                linkFailure = MobileL10n.string("This Mac is already linked to an account.")
            } catch let error as RemoteClientError {
                linkFailure = error.localizedDescription
            } catch {
                linkFailure = MobileAccount.words(for: error)
            }
        }
    }

    private func section<Content: View>(
        _ title: LocalizedStringKey,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.small) {
            Text(title)
                .font(theme.chromeSwiftUIFont(.headline))
                .foregroundStyle(theme.label)
                .padding(.horizontal, MobileDesign.Spacing.inset)
            ThemedRowGroup(content: content)
        }
    }
}

enum MobileAccountViewDefaults {
    static let workingOpacity = 0.5
}
