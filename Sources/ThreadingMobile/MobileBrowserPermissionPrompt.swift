import SwiftUI
import ThreadingRemoteKit

/// One pending host question, fetched only on session entry and authoritative invalidations.
/// Replies capture its identity; a late read cannot resurrect a question answered on this phone.
@MainActor
final class MobileBrowserPermissionPromptState: ObservableObject {
    @Published private(set) var request: RemoteBrowserPermissionDTO?
    @Published var isPresented = false
    /// keyvault waiting on this chat (`RemoteWorkspaceDTO.keyApproval`) that this phone has not
    /// shown yet. Once shown and closed, the same one does not come back by itself.
    @Published private(set) var keyApproval: RemoteKeyApprovalHintDTO?
    private var shownKeyApprovals: Set<String> = []
    @Published private(set) var isSubmitting = false
    @Published private(set) var error: String?
    private var revision = 0
    private let onWorkspace: (RemoteWorkspaceDTO) -> Void

    init(
        request: RemoteBrowserPermissionDTO? = nil,
        onWorkspace: @escaping (RemoteWorkspaceDTO) -> Void = { _ in }
    ) {
        self.onWorkspace = onWorkspace
        self.request = request
        isPresented = request != nil
    }

    func refresh(load: () async throws -> RemoteWorkspaceDTO) async {
        guard !isSubmitting else { return }
        revision &+= 1
        let expected = revision
        do {
            let workspace = try await load()
            guard !Task.isCancelled, revision == expected else { return }
            apply(workspace)
        } catch {
            // A transport failure is not proof that a host question was withdrawn.
        }
    }

    func decide(
        _ question: RemoteBrowserPermissionDTO,
        decision: RemoteBrowserPermissionDecision,
        reload: () async throws -> RemoteWorkspaceDTO,
        send: (String, RemoteBrowserPermissionDecision) async throws -> RemoteWorkspaceDTO
    ) async {
        guard !isSubmitting, request?.id == question.id else { return }
        revision &+= 1
        isSubmitting = true
        isPresented = false
        error = nil
        defer { isSubmitting = false }
        do {
            apply(try await send(question.id, decision))
        } catch {
            let failure = error.localizedDescription
            if let workspace = try? await reload() { apply(workspace) }
            if request?.id == question.id { self.error = failure }
            isPresented = request != nil
        }
    }

    func keyApprovalShown(_ id: String) {
        shownKeyApprovals.insert(id)
        if keyApproval?.id == id { keyApproval = nil }
    }

    private func apply(_ workspace: RemoteWorkspaceDTO) {
        onWorkspace(workspace)
        if request?.id != workspace.browserPermission?.id { error = nil }
        request = workspace.browserPermission
        isPresented = request != nil
        keyApproval = workspace.keyApproval.flatMap { shownKeyApprovals.contains($0.id) ? nil : $0 }
    }
}

struct MobileBrowserPermissionPromptRefresh: Equatable {
    let sequence: Int
    let route: MobileRouteIdentity?
    let notificationID: String?
    let isConnected: Bool
    let isActive: Bool
}

/// Host-owned approval over the shipping session, using the shared themed dialog boundary.
///
/// Every question the Mac is asking on this chat's behalf arrives here — a browser grant, control
/// of a simulator, a checkout move, a cleanup — with its own title, words and answers, so the
/// person following the chat from this phone is not left watching "working" while the agent
/// waits on a sheet on the Mac.
struct MobileBrowserPermissionPrompt: ViewModifier {
    let sessionID: String
    let client: RemoteClient?
    let isEnabled: Bool
    let refresh: MobileBrowserPermissionPromptRefresh
    @StateObject private var state: MobileBrowserPermissionPromptState
    @EnvironmentObject private var model: RemoteAppModel
    @Environment(\.remoteTheme) private var theme
    /// What keyvault is waiting on in this chat, open over it. Only on the phone enrolled for
    /// Face ID approvals: any other phone could do nothing with it.
    @State private var keyApproval: RemoteKeyApprovalHintDTO?

    init(
        sessionID: String,
        activity: MobileWorkspaceActivity,
        client: RemoteClient?,
        isEnabled: Bool,
        refresh: MobileBrowserPermissionPromptRefresh,
        initialRequest: RemoteBrowserPermissionDTO? = nil
    ) {
        self.sessionID = sessionID
        self.client = client
        self.isEnabled = isEnabled
        self.refresh = refresh
        _state = StateObject(wrappedValue: MobileBrowserPermissionPromptState(
            request: initialRequest, onWorkspace: { activity.reconcile($0) }
        ))
    }

    func body(content: Content) -> some View {
        content
            .themedAlert(
                state.request?.title ?? "",
                message: message,
                isPresented: $state.isPresented,
                actions: actions
            )
            .task(id: refresh) {
                guard isEnabled, refresh.isActive, let client else { return }
                await state.refresh { try await client.workspace(sessionID: sessionID) }
            }
            .task(id: state.keyApproval?.id) {
                guard let hint = state.keyApproval, keyApproval == nil, model.secretApprovalOpen == nil,
                      let hostID = model.activeHostID,
                      await MobileSecretApprovalKeys().isEnrolled(hostID: hostID) else { return }
                keyApproval = hint
            }
            .sheet(item: Binding(
                get: { keyApproval },
                set: { shown in
                    // Closed by a swipe as well as by Done: either way this one has been seen.
                    if shown == nil, let closed = keyApproval { state.keyApprovalShown(closed.id) }
                    keyApproval = shown
                }
            )) { hint in
                NavigationStack {
                    MobileSecretApprovals(focus: UUID(uuidString: hint.id))
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") {
                                    state.keyApprovalShown(hint.id)
                                    keyApproval = nil
                                }
                            }
                        }
                }
                .environmentObject(model)
                .mobileTheme(theme)
            }
    }

    private var message: String {
        [state.request?.message, state.error].compactMap { $0 }.joined(separator: "\n\n")
    }

    private var actions: [ThemedDialogAction] {
        guard let request = state.request else { return [] }
        var actions = [action(request.allowTitle, request: request, decision: .allowOnce)]
        if let title = request.rememberTitle {
            actions.append(action(title, request: request, decision: .allowRemembered))
        }
        if let title = request.allSitesTitle {
            actions.append(action(title, request: request, decision: .allowAllSites))
        }
        actions.append(action(request.denyTitle, request: request, decision: .deny))
        return actions
    }

    private func action(
        _ title: String,
        request: RemoteBrowserPermissionDTO,
        decision: RemoteBrowserPermissionDecision
    ) -> ThemedDialogAction {
        ThemedDialogAction(
            title, role: decision == .deny ? .cancel : .standard,
            isEnabled: !state.isSubmitting, id: decision.rawValue
        ) {
            guard let client, isEnabled else { return }
            Task {
                await state.decide(request, decision: decision, reload: {
                    try await client.workspace(sessionID: sessionID)
                }) { id, answer in
                    try await client.decideBrowserPermission(
                        sessionID: sessionID, id: id, decision: answer
                    )
                }
            }
        }
    }
}
