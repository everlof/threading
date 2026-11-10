import AuthenticationServices
import ThreadingPeerTransport
import ThreadingRemoteKit
import SwiftUI
import UIKit
import VisionKit

/// What this app will act on, whichever door the payload came through.
///
/// Three doors reach the accept path: the QR scanner, the paste field, and a `threading://` URL
/// the operating system delivers because somebody tapped an invitation. `RemoteInvitation` in
/// `ThreadingRemoteKit` is the only parser any of them use; this adds the application's own rules
/// rather than the wire's — a private door must be `https`, because pairing over plain HTTP would
/// hand the bearer to the network the invitation was sent across; and a Linked Workroom
/// invitation is still recognised once it has expired, so the screen can say so.
enum MobileInvitationRoute {
    case hostedPairing(HostedPairingLink)
    /// A Linked Workroom invitation the person accepts by signing in, expired or not.
    case memberInvitation(HostedMemberInvitation)
    case connection(RemoteConnectionLink)

    /// How long after its expiry an invitation is still recognised as one: the longest an
    /// invitation may be issued for. Older than that, it is just an invalid link.
    static let expiredInvitationWindow: TimeInterval = 370 * 24 * 60 * 60

    init?(payload: String, now: Date = Date()) {
        switch RemoteInvitation(payload: payload, now: now) {
        case .hostedPairing(let hosted)?:
            self = .hostedPairing(hosted)
        case .memberInvitation(let invitation)?:
            self = .memberInvitation(invitation)
        case .connection(let link)? where link.baseURL.scheme?.lowercased() == "https":
            self = .connection(link)
        case nil:
            // An expired invitation fails the parser's own check. Read as of a moment it was
            // still in time, it is the same invitation, and the screen refuses it in words
            // instead of calling a link the person was sent invalid.
            guard case .memberInvitation(let expired)? = RemoteInvitation(
                payload: payload,
                now: now.addingTimeInterval(-Self.expiredInvitationWindow)
            ) else { return nil }
            self = .memberInvitation(expired)
        default:
            return nil
        }
    }

    init?(url: URL) {
        self.init(payload: url.absoluteString)
    }
}

enum MobileInvitationFailureMessage {
    static func text(for error: Error, hostedInvitation: Bool) -> String {
        if hostedInvitation {
            if let rendezvous = error as? PeerRendezvousError {
                switch rendezvous {
                case .unauthorized, .invalidCredential:
                    return MobileL10n.string("This invitation is expired or already used.")
                default:
                    break
                }
            }
            if let controlPlane = error as? PeerControlPlaneError,
               controlPlane == .invalidCredential {
                return MobileL10n.string("This invitation is expired or already used.")
            }
        }
        return error.localizedDescription
    }

    /// A Linked Workroom invitation fails at the account first — a claim refused, a credential
    /// not issued — and those refusals have the account's own words. After that it is a hosted
    /// pairing like any other.
    static func text(forMemberInvitation error: Error) -> String {
        switch error {
        case is MobileAccount.Failure, PeerControlPlaneError.rejected, PeerControlPlaneError.transport:
            return MobileAccount.words(for: error)
        default:
            return text(for: error, hostedInvitation: true)
        }
    }
}

/// A LAN invitation can be scanned while the phone's only ordinary route is cellular.
/// This is advice, not a refusal: a VPN over cellular may still reach the private address.
enum MobilePairingNetworkHint {
    static func text(
        for route: MobileInvitationRoute?,
        path: MobileNetworkPathSummary?
    ) -> String? {
        guard case .connection(let link)? = route,
              let host = link.baseURL.host,
              RemoteLocalNetworkAddress.isPrivate(host),
              let path,
              path.status == .satisfied,
              path.usesCellular,
              !path.usesWiFi,
              !path.usesWired else { return nil }
        return MobileL10n.string(
            "This code uses a local address. On cellular, join the Mac’s Wi-Fi or use a VPN that reaches it."
        )
    }
}

struct PairingView: View {
    @EnvironmentObject private var model: RemoteAppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.remoteTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var network = MobileNetworkPathObserver()
    @ObservedObject private var account: MobileAccount
    @State private var linkText = ""
    @State private var errorMessage: String?
    @State private var isConnecting = false
    @State private var showsLinkHelp = false
    /// A Linked Workroom invitation waiting for the person to sign in.
    @State private var memberInvitation: HostedMemberInvitation?
    @FocusState private var linkIsFocused: Bool

    init(account: MobileAccount = .shared) {
        self.account = account
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: MobileDesign.Spacing.inset) {
                    // The sign-in an invitation waits on stands where the scanner was: the code
                    // is in hand, and the scanner would only find another.
                    if let memberInvitation, account.phase == .signedOut {
                        memberSignIn(memberInvitation)
                    } else {
                        scannerCard
                    }

                    if let networkHint = MobilePairingNetworkHint.text(
                        for: MobileInvitationRoute(payload: linkText),
                        path: observedNetworkPath
                    ) {
                        Label(networkHint, systemImage: "wifi.exclamationmark")
                            .font(.footnote)
                            .foregroundStyle(theme.warning)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, MobileDesign.Spacing.tight)
                            .accessibilityIdentifier("pairing.network-hint")
                    }

                    linkCard

                    if scannedPinnedIdentity {
                        pinnedIdentityNote
                    }

                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(theme.negative)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    DisclosureGroup(isExpanded: $showsLinkHelp) {
                        pairingHelp
                            .padding(.top, MobileDesign.Spacing.medium)
                    } label: {
                        Label("About private links", systemImage: "lock.shield")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(theme.secondaryLabel)
                    }
                    .tint(theme.accent)
                    .padding(.horizontal, MobileDesign.Spacing.tight)

                    Button {
                        dismiss()
                        model.startDemo()
                    } label: {
                        Text("No Mac nearby? Try the demo.")
                            .font(.footnote.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: MobileDesign.Size.minimumTapTarget)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.secondaryLabel)
                }
                .padding(MobileDesign.Spacing.inset)
            }
            .navigationTitle("Add Connection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(theme.surface, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .background(theme.ground.ignoresSafeArea())
        }
        .presentationDetents([.large])
        .task {
#if DEBUG
            if ProcessInfo.processInfo.environment[MobileDemoScene.environmentKey]
                == MobileDemoFixture.pairingCellular.rawValue,
               let url = URL(string: "https://192.168.1.181:8761"),
               let link = RemoteConnectionLink(baseURL: url, token: "ui-evidence") {
                linkText = link.shareURL.absoluteString
            }
#endif
            await network.run()
        }
        // A tapped invitation opens this screen with its payload already in hand. It is shown in
        // the field rather than accepted invisibly, so a failure has somewhere to be reported and
        // the person can see what they are about to join.
        .task(id: model.pendingInvitation) {
            guard let pending = model.takePendingInvitation() else { return }
            linkText = pending
            pair(pending)
        }
    }

    @ViewBuilder
    private var scannerCard: some View {
        if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
            QRCodeScanner { value in
                guard !isConnecting else { return }
                linkText = value
                pair(value)
            }
            .frame(height: 236)
            .clipShape(RoundedRectangle(cornerRadius: theme.panelRadius))
            .overlay(alignment: .bottom) {
                Label("Scan the code on your Mac", systemImage: "qrcode")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(theme.elevated, in: Capsule())
                    .padding(14)
            }
        } else {
            VStack(spacing: MobileDesign.Spacing.small) {
                Image(systemName: "qrcode.viewfinder")
                    .font(.system(size: 30, weight: .light))
                Text("Scan a QR code")
                    .font(.subheadline.weight(.semibold))
                Text("Camera scanning isn’t available here. Paste a secure link below.")
                    .font(.footnote)
                    .foregroundStyle(theme.secondaryLabel)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 132)
            .background(theme.panel, in: RoundedRectangle(cornerRadius: theme.panelRadius))
            .overlay {
                RoundedRectangle(cornerRadius: theme.panelRadius)
                    .stroke(theme.border, lineWidth: theme.borderWidth)
            }
        }
    }

    private var linkCard: some View {
        let connectIsDisabled = isConnecting || linkText.isEmpty
        return VStack(alignment: .leading, spacing: MobileDesign.Spacing.medium) {
            Label("Paste a link", systemImage: "link")
                .font(.headline)

            Text("Use the private link from your Mac, a shared chat or an invitation to answer questions.")
                .font(.footnote)
                .foregroundStyle(theme.secondaryLabel)

            HStack(spacing: MobileDesign.Spacing.small) {
                TextField("https://…", text: $linkText)
                    .focused($linkIsFocused)
                    .mobileUIEvidenceKeyboardFocus($linkIsFocused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .padding(.horizontal, 14)
                    .frame(minHeight: MobileDesign.Size.minimumTapTarget)
                    .background(
                        theme.controlResting,
                        in: RoundedRectangle(cornerRadius: theme.controlRadius)
                    )

                Button {
                    linkText = UIPasteboard.general.string ?? ""
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .frame(
                            width: MobileDesign.Size.minimumTapTarget,
                            height: MobileDesign.Size.minimumTapTarget
                        )
                        .background(
                            theme.controlResting,
                            in: RoundedRectangle(cornerRadius: theme.controlRadius)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(MobileL10n.string("Paste"))
            }

            Button {
                pair(linkText)
            } label: {
                HStack {
                    if isConnecting {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Connect", systemImage: "arrow.right")
                    }
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(
                    connectIsDisabled ? theme.controlHover : theme.accent,
                    in: RoundedRectangle(cornerRadius: theme.controlRadius)
                )
                .foregroundStyle(
                    connectIsDisabled ? theme.secondaryLabel : theme.ground
                )
            }
            .buttonStyle(.plain)
            .disabled(connectIsDisabled)
        }
        .padding(MobileDesign.Spacing.inset)
        .background(theme.panel, in: RoundedRectangle(cornerRadius: theme.panelRadius))
        .overlay {
            RoundedRectangle(cornerRadius: theme.panelRadius)
                .stroke(theme.border, lineWidth: theme.borderWidth)
        }
    }

    /// Whether the code in hand names a certificate, which is what the note below states.
    ///
    /// Read from the link rather than from the scanner, so a pasted link says the same thing a
    /// photographed one does.
    private var scannedPinnedIdentity: Bool {
        RemoteConnectionLink(string: linkText)?.pinnedFingerprintCode != nil
    }

    private var observedNetworkPath: MobileNetworkPathSummary? {
#if DEBUG
        if ProcessInfo.processInfo.environment[MobileDemoScene.environmentKey]
            == MobileDemoFixture.pairingCellular.rawValue {
            return MobileNetworkPathSummary(status: .satisfied, usesCellular: true)
        }
#endif
        return network.path
    }

    /// One line, at the moment it is true and before anything is trusted.
    ///
    /// A code that carries a fingerprint is a promise this app can keep exactly: it will accept
    /// this Mac's own certificate and nothing else, with no certificate authority in the path.
    /// Saying so here is the only place the person can weigh it, and the detail beside the Mac
    /// in Choose Mac shows the same code for comparing against the Mac's settings page.
    private var pinnedIdentityNote: some View {
        Label(
            MobileL10n.string("This iPhone will trust only this Mac’s identity."),
            systemImage: "checkmark.shield"
        )
        .font(.footnote)
        .foregroundStyle(theme.secondaryLabel)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, MobileDesign.Spacing.tight)
    }

    private var pairingHelp: some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.medium) {
            PairingHelpRow(
                symbol: "laptopcomputer",
                title: "Your Mac",
                detail: "Open Threading → Settings → Remote Access to show its pairing code."
            )
            PairingHelpRow(
                symbol: "bubble.left",
                title: "Shared chat",
                detail: "A shared link opens one chat and can never manage your Mac."
            )
            PairingHelpRow(
                symbol: "questionmark.bubble",
                title: "Questions for you",
                detail: "An invitation to answer questions shows only the questions asked of you, never anything else on the Mac."
            )
        }
        .padding(.horizontal, MobileDesign.Spacing.tight)
    }

    private func pair(_ text: String) {
        guard let route = MobileInvitationRoute(payload: text) else {
            memberInvitation = nil
            errorMessage = MobileL10n.string(
                "That isn’t a valid secure Threading private link."
            )
            return
        }
        switch route {
        case .hostedPairing(let hostedLink):
            memberInvitation = nil
            beginPairing(failureText: { MobileInvitationFailureMessage.text(for: $0, hostedInvitation: true) }) {
                try await model.pair(hostedLink, displayName: UIDevice.current.name)
            }
        case .memberInvitation(let invitation):
            accept(invitation)
        case .connection(let link):
            memberInvitation = nil
            beginPairing {
                try await model.pair(link, displayName: UIDevice.current.name)
            }
        }
    }

    /// A Linked Workroom invitation: refused in words once its time is up, held for a sign-in
    /// while nobody is signed in, and otherwise claimed for the account and paired from it — on
    /// this iPhone or, by opening the same invitation, on any other the person signs in on.
    private func accept(_ invitation: HostedMemberInvitation) {
        errorMessage = nil
        guard !invitation.isExpired else {
            memberInvitation = nil
            errorMessage = MobileAccount.words(for: MobileAccount.Failure.invitationExpired)
            return
        }
        account.restoreIfUnavailable()
        switch account.phase {
        case .signedOut:
            memberInvitation = invitation
        case .unavailable:
            memberInvitation = nil
            errorMessage = MobileL10n.string("Unlock this iPhone to read your Threading account.")
        case .signedIn:
            memberInvitation = nil
            beginPairing(failureText: MobileInvitationFailureMessage.text(forMemberInvitation:)) {
                let pairing = try await account.memberPairing(
                    accepting: invitation,
                    deviceID: RemoteDeviceIdentity.current
                )
                try await model.pair(pairing, displayName: UIDevice.current.name)
            }
        }
    }

    /// The sign-in an invitation waits on: who is asking, that signing in tells Threading nothing
    /// about the person, and Apple's button. Once it succeeds the invitation is accepted at once.
    private func memberSignIn(_ invitation: HostedMemberInvitation) -> some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.medium) {
            Label(Self.signInTitle(for: invitation), systemImage: "questionmark.bubble")
                .font(.headline)
                .foregroundStyle(theme.label)
                .fixedSize(horizontal: false, vertical: true)
            Text("Threading never sees your name or email.")
                .font(.footnote)
                .foregroundStyle(theme.secondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
            SignInWithAppleButton(.signIn) { request in
                account.failure = nil
                account.prepare(request)
            } onCompletion: { result in
                Task {
                    await account.completeSignIn(result)
                    if case .signedIn = account.phase {
                        accept(invitation)
                    } else if let failure = account.failure {
                        errorMessage = failure
                    }
                }
            }
            .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
            .frame(height: MobileDesign.Size.dialogActionHeight)
            .disabled(account.isWorking || isConnecting)
            .opacity(account.isWorking ? MobileAccountViewDefaults.workingOpacity : 1)
            .accessibilityIdentifier("pairing.member-sign-in")
        }
        .padding(MobileDesign.Spacing.inset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.panel, in: RoundedRectangle(cornerRadius: theme.panelRadius))
        .overlay {
            RoundedRectangle(cornerRadius: theme.panelRadius)
                .stroke(theme.border, lineWidth: theme.borderWidth)
        }
    }

    /// The Mac's name as its invitation gives it. Not yet checked by anyone, so it only names who
    /// is asking; the record takes the name the Mac itself reports once it is reached.
    static func signInTitle(for invitation: HostedMemberInvitation) -> String {
        guard let name = invitation.hostName else {
            return MobileL10n.string("Sign in to answer questions from this Mac")
        }
        return MobileL10n.string("Sign in to answer questions from %@", name)
    }

    private func beginPairing(
        failureText: @escaping @MainActor (Error) -> String = {
            MobileInvitationFailureMessage.text(for: $0, hostedInvitation: false)
        },
        _ operation: @escaping @MainActor () async throws -> Void
    ) {
        isConnecting = true
        errorMessage = nil
        Task {
            do {
                try await operation()
                dismiss()
            } catch {
                errorMessage = failureText(error)
                isConnecting = false
            }
        }
    }
}

private struct PairingHelpRow: View {
    @Environment(\.remoteTheme) private var theme
    let symbol: String
    let title: LocalizedStringKey
    let detail: LocalizedStringKey

    var body: some View {
        HStack(alignment: .top, spacing: MobileDesign.Spacing.medium) {
            Image(systemName: symbol)
                .foregroundStyle(theme.accent)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: MobileDesign.Spacing.hairline) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(theme.secondaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct QRCodeScanner: UIViewControllerRepresentable {
    let onScan: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onScan: onScan)
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: true,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: true,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ uiViewController: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(
        _ uiViewController: DataScannerViewController,
        coordinator: Coordinator
    ) {
        uiViewController.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        private let onScan: (String) -> Void
        private var delivered = false

        init(onScan: @escaping (String) -> Void) {
            self.onScan = onScan
        }

        func dataScanner(
            _ dataScanner: DataScannerViewController,
            didAdd addedItems: [RecognizedItem],
            allItems: [RecognizedItem]
        ) {
            guard !delivered else { return }
            for item in addedItems {
                guard case .barcode(let barcode) = item,
                      let value = barcode.payloadStringValue else {
                    continue
                }
                delivered = true
                onScan(value)
                return
            }
        }
    }
}
