import ThreadingRemoteKit
import SwiftUI
import UIKit

/// The session-scoped surfaces that complement its primary conversation or terminal.
///
/// The list is deliberately semantic rather than a projection of the Mac's `PaneTab`: mobile
/// owns its navigation and presentation, while each destination keeps the remote authorization
/// and bounded-data rules it already had. Browser and Subagents can join this inventory without
/// adding another session-toolbar button.
enum SessionWorkspaceItem: String, CaseIterable, Hashable, Identifiable {
    case browser
    case simulator
    /// This phone's own screen, sent live to the chat on the Mac. Not a destination: it opens the
    /// system's broadcast picker (`MobileBroadcastStart`).
    case showThisIPhone
    case review
    case files
    case attachments
    case workroom

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .browser: return "globe"
        case .simulator: return "iphone"
        case .showThisIPhone: return "iphone.radiowaves.left.and.right"
        case .review: return "plus.forwardslash.minus"
        case .files: return "folder"
        case .attachments: return "paperclip"
        case .workroom: return "questionmark.bubble"
        }
    }

    /// Where the row leads, for a row that leads somewhere in the Workspace.
    var route: SessionWorkspaceRoute? {
        switch self {
        case .browser: return .browser(tabID: nil)
        case .simulator: return .simulators
        case .showThisIPhone: return nil
        case .review: return .review
        case .files: return .files
        case .attachments: return .attachments
        case .workroom: return .workroom
        }
    }
}

/// What the active Mac lets a chat's Workspace offer beyond its fixed rows.
///
/// The Workspace is presented from two places, the session screen's drawer and a conversation's
/// result links, and is hosted outside SwiftUI's environment in both, so what it offers is
/// carried in. Each place used to read the Mac's features itself, and the result links had fallen
/// behind: no Simulator row there. Both build this from the model now
/// (`init(model:notifications:)`), so a row the Mac offers is offered from either.
struct SessionWorkspaceOffers {
    /// `RemoteRESTFeature.attachmentThumbnails`.
    var attachmentThumbnails = false
    /// `RemoteRESTFeature.attachmentVideoStreaming`: movies served without a whole-file download.
    var attachmentVideoStreaming = false
    var workrooms: SessionWorkspaceWorkrooms?
    /// `RemoteRESTFeature.simulatorSharing`.
    var simulators = false
    /// The Mac's name, for the Simulator stage's connecting line and controls.
    var macName: String?
    /// Show This iPhone, when this phone may send its screen to the Mac.
    var broadcast: SessionWorkspaceBroadcast?
}

extension SessionWorkspaceOffers {
    @MainActor
    init(
        model: RemoteAppModel,
        notifications: RemoteNotificationManager,
        embedsBroadcastExtension: Bool = MobileBroadcastPicker.isEmbedded
    ) {
        let features = model.me?.features ?? []
        self.init(
            attachmentThumbnails: features.contains(RemoteRESTFeature.attachmentThumbnails.rawValue),
            attachmentVideoStreaming: features.contains(RemoteRESTFeature.attachmentVideoStreaming.rawValue),
            workrooms: SessionWorkspaceWorkrooms(model: model, notifications: notifications),
            simulators: features.contains(RemoteRESTFeature.simulatorSharing.rawValue),
            macName: model.me?.host?.name,
            broadcast: SessionWorkspaceBroadcast(
                features: model.me?.features,
                pairingID: model.activeHostID,
                embedsExtension: embedsBroadcastExtension
            )
        )
    }
}

/// What a chat's Show This iPhone row needs: the pairing the broadcast extension reads from the
/// shared Keychain. Absent, there is no row: the Mac does not take this phone's broadcast
/// (`RemoteRESTFeature.phoneBroadcast`, told only to a paired phone's own credential, so an older
/// Mac and a guest never offer it), or this build carries no broadcast extension.
struct SessionWorkspaceBroadcast: Equatable {
    /// The active Mac's pairing record (`PairedRemoteHost.id`), which the handoff names.
    let pairingID: String

    init?(features: [String]?, pairingID: String?, embedsExtension: Bool) {
        guard embedsExtension,
              features?.contains(RemoteRESTFeature.phoneBroadcast.rawValue) == true,
              let pairingID, !pairingID.isEmpty else { return nil }
        self.pairingID = pairingID
    }
}

/// What a chat's Linked Workroom row needs from the app, carried in because the drawer is hosted
/// outside SwiftUI's environment. Absent, there is no row: the phone is not the Mac owner's, or
/// the Mac cannot list one chat's questions (`RemoteAppModel.canOpenSessionWorkrooms`).
struct SessionWorkspaceWorkrooms {
    let model: RemoteAppModel
    let notifications: RemoteNotificationManager

    @MainActor init?(model: RemoteAppModel, notifications: RemoteNotificationManager) {
        guard model.canOpenSessionWorkrooms else { return nil }
        self.model = model
        self.notifications = notifications
    }
}

enum SessionWorkspaceRoute: Hashable, Sendable {
    case browser(tabID: String?)
    /// The chat's simulators, when it shows more than one.
    case simulators
    case review
    case files
    case attachments
    case attachment(id: String)
    case extensionPanel(extensionIdentifier: String, panelID: String)
    /// The questions this chat asked, to whoever, and one of them.
    case workroom
    case workroomQuestion(id: String)

    static func notificationDestination(
        _ destination: RemoteNotificationDestinationDTO?
    ) -> Self? {
        guard let destination, destination.isValid else { return nil }
        switch destination.kind {
        case .session:
            return nil
        case .attachment:
            return destination.attachmentID.map { .attachment(id: $0) }
        case .browserTab:
            return destination.browserTabID.map { .browser(tabID: $0) }
        case .extensionPanel:
            guard let extensionIdentifier = destination.extensionIdentifier,
                  let panelID = destination.extensionPanelID else { return nil }
            return .extensionPanel(
                extensionIdentifier: extensionIdentifier,
                panelID: panelID
            )
        }
    }
}

struct SessionWorkspaceView: View {
    let session: RemoteSessionSummaryDTO
    let client: RemoteClient
    @ObservedObject var activity: MobileWorkspaceActivity

    @Environment(\.dismiss) private var dismiss
    @Environment(\.remoteTheme) private var theme
    @State private var workspace: RemoteWorkspaceDTO?
    @State private var path: [SessionWorkspaceRoute]
    @State private var browserPresentation: BrowserPresentation?

    private struct BrowserPresentation: Identifiable {
        let tabID: String?
        var id: String { tabID ?? "active-browser" }
    }
    private let loadsRemotely: Bool
    private let initialBrowserPreview: UIImage?
    /// What the Mac offers beyond the fixed rows. Carried in rather than read from the model,
    /// because the drawer is hosted outside SwiftUI's environment.
    private let offers: SessionWorkspaceOffers
    /// Show This iPhone's notice and picker, while the Workspace is open. The Workspace makes its
    /// own; a test hands one in to watch it.
    @StateObject private var broadcastStart: MobileBroadcastStart

    init(
        session: RemoteSessionSummaryDTO,
        client: RemoteClient,
        activity: MobileWorkspaceActivity,
        initialWorkspace: RemoteWorkspaceDTO? = nil,
        initialDestination: RemoteNotificationDestinationDTO? = nil,
        initialRoute: SessionWorkspaceRoute? = nil,
        offers: SessionWorkspaceOffers,
        loadsRemotely: Bool = true,
        initialBrowserPreview: UIImage? = nil,
        broadcastStart: MobileBroadcastStart? = nil
    ) {
        self.offers = offers
        _broadcastStart = StateObject(wrappedValue: broadcastStart ?? MobileBroadcastStart())
        self.loadsRemotely = loadsRemotely
        self.initialBrowserPreview = initialBrowserPreview
        self.session = session
        self.client = client
        _activity = ObservedObject(wrappedValue: activity)
        _workspace = State(initialValue: initialWorkspace)
        let destination = initialRoute ?? SessionWorkspaceRoute.notificationDestination(initialDestination)
        if case .browser(let tabID) = destination {
            _path = State(initialValue: [])
            _browserPresentation = State(initialValue: BrowserPresentation(tabID: tabID))
        } else {
            _path = State(initialValue: destination.map { [$0] } ?? [])
            _browserPresentation = State(initialValue: nil)
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List(Self.listedItems(offers: offers, simulatorCount: simulators.count)) { item in
                Group {
                    if item == .browser {
                        Button {
                            browserPresentation = BrowserPresentation(tabID: nil)
                        } label: {
                            workspaceRow(item)
                        }
                    } else if item == .simulator, let only = simulators.onlyElement {
                        // One simulator opens straight onto its stage; several get a list first.
                        Button {
                            presentSimulator(only)
                        } label: {
                            workspaceRow(item)
                        }
                    } else if item == .showThisIPhone, let broadcast = offers.broadcast {
                        Button {
                            broadcastStart.begin(pairingID: broadcast.pairingID, sessionID: session.id)
                        } label: {
                            workspaceRow(item)
                        }
                    } else if let route = item.route {
                        NavigationLink(value: route) {
                            workspaceRow(item)
                        }
                    }
                }
                .themedSettingsRow(theme)
            }
            .listStyle(.plain)
            .themedSettingsPage(theme)
            .background {
                if offers.broadcast != nil {
                    MobileBroadcastPickerHost(start: broadcastStart)
                        .frame(width: MobileBroadcastPicker.side, height: MobileBroadcastPicker.side)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .navigationTitle("Workspace")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: SessionWorkspaceRoute.self) { route in
                destination(for: route)
            }
            .toolbarBackground(theme.surface, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(MobileL10n.string("Close workspace"))
                }
            }
        }
        // Said once per phone, before its first picker: what the system's sheet will not say.
        .themedAlert(
            "Show This iPhone",
            message: "Everything on this iPhone’s screen is sent to your Mac, notifications "
                + "included. To stop, tap the red indicator or use Control Center.",
            isPresented: $broadcastStart.isShowingNotice,
            actions: [
                ThemedDialogAction("Not now", role: .cancel) { broadcastStart.declineNotice() },
                ThemedDialogAction("Continue") { broadcastStart.acceptNotice() },
            ]
        )
        // The list's `themedSettingsPage` owns this sheet's one backdrop. A second one here
        // competed for the window's motion lease and could animate behind a frozen list.
        .background(theme.ground)
        .fullScreenCover(item: $browserPresentation) { presentation in
            NavigationStack {
                RemoteBrowserFollowView(
                    session: session,
                    client: client,
                    activity: activity,
                    initialTabID: presentation.tabID,
                    initialWorkspace: workspace ?? RemoteWorkspaceDTO(browserTabs: []),
                    initialPreview: initialBrowserPreview,
                    loadsRemotely: loadsRemotely,
                    showsCloseButton: true
                )
            }
            .mobileTheme(theme)
        }
        .task(id: activity.changeSequence) {
            guard loadsRemotely else { return }
            await refreshWorkspace()
        }
    }

    private func workspaceRow(_ item: SessionWorkspaceItem) -> some View {
        SessionWorkspaceItemRow(
            item: item,
            workspace: workspace,
            hasUnseenActivity: item == .browser && activity.hasUnseenBrowser
        )
    }

    /// The rows a chat's Workspace lists, in their order: the fixed ones, and each the Mac offers.
    static func listedItems(offers: SessionWorkspaceOffers, simulatorCount: Int) -> [SessionWorkspaceItem] {
        SessionWorkspaceItem.allCases.filter { item in
            switch item {
            case .workroom: return offers.workrooms != nil
            case .simulator: return offers.simulators && simulatorCount > 0
            case .showThisIPhone: return offers.broadcast != nil
            case .browser, .review, .files, .attachments: return true
            }
        }
    }

    private var simulators: [RemoteSimulatorDTO] {
        Array((workspace?.simulators ?? []).prefix(RemoteSimulatorShare.maximumListedSimulators))
    }

    private func presentSimulator(_ simulator: RemoteSimulatorDTO) {
        MobileSimulatorStagePresenter.shared.present(
            client: client,
            sessionID: session.id,
            simulator: simulator,
            macName: offers.macName
        )
    }

    @ViewBuilder
    private func destination(for route: SessionWorkspaceRoute) -> some View {
        switch route {
        case .browser(let tabID):
            RemoteBrowserFollowView(
                session: session,
                client: client,
                activity: activity,
                initialTabID: tabID
            )
        case .simulators:
            SessionWorkspaceSimulatorList(simulators: simulators, open: presentSimulator)
        case .review:
            RemoteGitReviewView(
                session: session,
                client: client,
                initialSection: .changed,
                showsCloseButton: false
            )
        case .files:
            RemoteGitReviewView(
                session: session,
                client: client,
                initialSection: .allFiles,
                showsCloseButton: false
            )
        case .attachments:
            RemoteAttachmentsView(
                session: session,
                client: client,
                showsCloseButton: false,
                offersThumbnails: offers.attachmentThumbnails,
                offersVideoStreaming: offers.attachmentVideoStreaming
            )
        case .attachment(let id):
            RemoteAttachmentTargetView(
                session: session,
                attachmentID: id,
                client: client,
                offersThumbnails: offers.attachmentThumbnails,
                offersVideoStreaming: offers.attachmentVideoStreaming
            )
        case .extensionPanel(let extensionIdentifier, let panelID):
            RemoteExtensionPanelView(
                session: session,
                extensionIdentifier: extensionIdentifier,
                panelID: panelID,
                client: client
            )
        case .workroom:
            if let workrooms = offers.workrooms {
                WorkroomInboxView(isRoot: false, openSettings: {}, sessionID: session.id,
                                  openQuestion: { path.append(.workroomQuestion(id: $0)) })
                    .environmentObject(workrooms.model)
                    .environmentObject(workrooms.notifications)
            }
        case .workroomQuestion(let id):
            if let workrooms = offers.workrooms {
                WorkroomQuestionView(questionID: id)
                    .environmentObject(workrooms.model)
                    .environmentObject(workrooms.notifications)
            }
        }
    }

    private func refreshWorkspace() async {
        guard let fetched = try? await client.workspace(sessionID: session.id) else { return }
        workspace = fetched
        activity.reconcile(fetched)
    }
}

private struct SessionWorkspaceItemRow: View {
    let item: SessionWorkspaceItem
    let workspace: RemoteWorkspaceDTO?
    let hasUnseenActivity: Bool

    @Environment(\.remoteTheme) private var theme

    var body: some View {
        HStack(spacing: MobileDesign.Spacing.medium) {
            Image(systemName: item.symbolName)
                .font(theme.chromeSwiftUIFont(.title3))
                .foregroundStyle(theme.accent)
                .frame(
                    width: MobileDesign.Size.minimumTapTarget,
                    height: MobileDesign.Size.minimumTapTarget
                )
                .background(theme.controlResting, in: RoundedRectangle(
                    cornerRadius: theme.controlRadius
                ))

            copy
                .frame(maxWidth: .infinity, alignment: .leading)

            if item == .simulator, let only = workspace?.simulators?.onlyElement {
                SessionWorkspaceSimulatorList.accessBadge(only.access)
            }

            if hasUnseenActivity {
                Circle()
                    .fill(theme.accent)
                    .frame(
                        width: MobileDesign.Size.workspaceActivityDot,
                        height: MobileDesign.Size.workspaceActivityDot
                    )
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, MobileDesign.Spacing.small)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var copy: some View {
        switch item {
        case .browser:
            itemCopy(
                title: Text("Browser"),
                description: Text(browserDescription)
            )
        case .simulator:
            itemCopy(
                title: simulatorTitle,
                description: Text(simulatorDescription)
            )
        case .showThisIPhone:
            itemCopy(
                title: Text("Show This iPhone"),
                description: Text("Your screen, live in this chat on your Mac.")
            )
        case .review:
            itemCopy(
                title: Text("Review"),
                description: Text("Inspect changed files and compare working-tree states.")
            )
        case .files:
            itemCopy(
                title: Text("Files"),
                description: Text("Browse text files in this session’s repository.")
            )
        case .attachments:
            itemCopy(
                title: Text("Attachments"),
                description: Text("Open images and PDFs mentioned by the agent.")
            )
        case .workroom:
            itemCopy(
                title: Text("Linked Workroom"),
                description: Text("Questions this chat asked people, and their answers.")
            )
        }
    }

    /// Simulators, the Mac's cabled iPhone, or both: the row names what it opens.
    private var simulatorTitle: Text {
        let simulators = workspace?.simulators ?? []
        guard simulators.contains(where: \.isIPhone) else { return Text("Simulator") }
        return simulators.allSatisfy(\.isIPhone) ? Text("iPhone") : Text("Devices")
    }

    /// The one device by name, or how many there are. What a device allows is its own badge.
    private var simulatorDescription: String {
        let simulators = workspace?.simulators ?? []
        if let only = simulators.onlyElement { return only.name }
        return simulators.contains(where: \.isIPhone)
            ? MobileL10n.string("%lld devices", Int64(simulators.count))
            : MobileL10n.string("%lld simulators", Int64(simulators.count))
    }

    private var browserDescription: String {
        guard let workspace else {
            return MobileL10n.string("Follow browser tabs opened on your Mac.")
        }
        if workspace.browserPermission?.isBrowserGrant == true {
            return MobileL10n.string("Browser permission needed")
        }
        guard !workspace.browserTabs.isEmpty else {
            return MobileL10n.string("No browser tabs are open on your Mac.")
        }

        guard let active = workspace.browserTabs.first(where: { $0.isActive })
            ?? workspace.browserTabs.first else {
            return MobileL10n.string("No browser tabs are open on your Mac.")
        }
        let detail: String
        if active.isPrivate {
            detail = MobileL10n.string("Private Browser")
        } else if !active.title.isEmpty {
            detail = active.title
        } else if let displayURL = active.displayURL, !displayURL.isEmpty {
            detail = displayURL
        } else {
            detail = MobileL10n.string("Browser ready on your Mac")
        }

        if workspace.browserTabs.count == 1 {
            return detail
        }
        return MobileL10n.string(
            "%lld browser tabs · %@",
            Int64(workspace.browserTabs.count),
            detail
        )
    }

    private func itemCopy(title: Text, description: Text) -> some View {
        VStack(alignment: .leading, spacing: MobileDesign.Spacing.tight) {
            title
                .font(theme.chromeSwiftUIFont(.body, weight: .medium))
                .foregroundStyle(theme.label)
            description
                .font(theme.chromeSwiftUIFont(.caption))
                .foregroundStyle(theme.secondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The chat's simulators when it shows several: each opens its own full-screen stage.
private struct SessionWorkspaceSimulatorList: View {
    let simulators: [RemoteSimulatorDTO]
    let open: (RemoteSimulatorDTO) -> Void

    @Environment(\.remoteTheme) private var theme

    /// What this phone may do with a device, as a state: driving it is the positive one.
    static func accessBadge(_ access: RemoteSimulatorAccess) -> MobileStatusBadge {
        access.allowsInput
            ? MobileStatusBadge(text: MobileL10n.string("You can control"), tone: .positive)
            : MobileStatusBadge(text: MobileL10n.string("View only"), tone: .neutral)
    }

    var body: some View {
        List(simulators) { simulator in
            Button {
                open(simulator)
            } label: {
                HStack(spacing: MobileDesign.Spacing.medium) {
                    Image(systemName: "iphone")
                        .font(theme.chromeSwiftUIFont(.title3))
                        .foregroundStyle(theme.accent)
                        .frame(
                            width: MobileDesign.Size.minimumTapTarget,
                            height: MobileDesign.Size.minimumTapTarget
                        )
                        .background(theme.controlResting, in: RoundedRectangle(
                            cornerRadius: theme.controlRadius
                        ))
                    VStack(alignment: .leading, spacing: MobileDesign.Spacing.tight) {
                        Text(verbatim: simulator.name)
                            .font(theme.chromeSwiftUIFont(.body, weight: .medium))
                            .foregroundStyle(theme.label)
                        if let runtime = simulator.runtime {
                            Text(verbatim: runtime)
                                .font(theme.chromeSwiftUIFont(.caption))
                                .foregroundStyle(theme.secondaryLabel)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Self.accessBadge(simulator.access)
                }
                .padding(.vertical, MobileDesign.Spacing.small)
                .accessibilityElement(children: .combine)
            }
            .themedSettingsRow(theme)
        }
        .listStyle(.plain)
        .themedSettingsPage(theme)
        .navigationTitle(simulators.contains(where: \.isIPhone)
            ? MobileL10n.string("Devices")
            : MobileL10n.string("Simulators"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private extension Array {
    /// The element of a one-element array, and nil for any other count.
    var onlyElement: Element? { count == 1 ? first : nil }
}
