import SwiftUI
import ThreadingRemoteKit

#if os(iOS)
/// The stable choices shown by the phone for one chat's limit-recovery policy.
///
/// Keeping the presentation as values makes two important compatibility rules testable without
/// rendering a sheet: an older host's missing policy means the control is absent, while a host
/// that advertises account routing always offers the ranked answer even when only one login is
/// currently configured.
struct MobileSessionLimitRecoveryChoice: Equatable, Identifiable {
    let policy: RemoteLimitRecoveryPolicyDTO
    let title: String
    var usage: String? = nil

    var id: String {
        [policy.action, policy.accountID].compactMap { $0 }.joined(separator: ":")
    }
}

/// One runtime in the Continue with… menu and the logins it can continue on.
struct MobileSessionContinuationGroup: Equatable, Identifiable {
    let agentID: String
    let agentName: String
    var destinations: [RemoteContinuationDestinationDTO]

    var id: String { agentID }
}

enum MobileSessionSettingsPresentation {
    static func account(
        for session: RemoteSessionSummaryDTO,
        in agent: RemoteAgentChoiceDTO?
    ) -> RemoteAccountChoiceDTO? {
        guard let accountID = session.accountID else { return nil }
        return agent?.accounts?.first { $0.id == accountID }
    }

    static func moveDestinations(
        for session: RemoteSessionSummaryDTO,
        in agent: RemoteAgentChoiceDTO?
    ) -> [RemoteAccountChoiceDTO] {
        guard let currentAccountID = session.accountID else { return [] }
        return agent?.accounts?.filter { $0.id != currentAccountID } ?? []
    }

    /// Resolve from the live owner catalogue, matching both runtime and login. Account handles
    /// such as `default` are only unique inside their runtime; names are never lookup keys.
    static func continuationAccounts(
        for destinations: [RemoteContinuationDestinationDTO],
        in agents: [RemoteAgentChoiceDTO]
    ) -> [String: RemoteAccountChoiceDTO] {
        let accountsByAgent = Dictionary(agents.map { agent in
            (agent.id, Dictionary((agent.accounts ?? []).map { ($0.id, $0) },
                                  uniquingKeysWith: { _, latest in latest }))
        }, uniquingKeysWith: { _, latest in latest })
        return destinations.reduce(into: [:]) { result, destination in
            guard let accountID = destination.accountID,
                  let account = accountsByAgent[destination.agentID]?[accountID] else { return }
            result[destination.id] = account
        }
    }

    static func accountUsage(
        _ account: RemoteAccountChoiceDTO,
        model: String?,
        now: Date = Date()
    ) -> String {
        MobileAccountUsageWords.resolve(
            account: account,
            reading: MobileAccountUsageReading.resolve(account: account, model: model, now: now)
        ).text
    }

    /// How one continuation destination is named where it stands alone — the confirmation's
    /// question: "Codex as Work".
    ///
    /// The agent alone where it contributes a single login, matching the Mac, whose menu names
    /// a login only when there is a choice between them. The list itself decides that: a runtime
    /// that routes no logins and a runtime with exactly one both read as just the agent.
    static func continuationTitle(
        for destination: RemoteContinuationDestinationDTO,
        in destinations: [RemoteContinuationDestinationDTO]
    ) -> String {
        guard let login = continuationLogin(for: destination, in: destinations) else {
            return destination.agentName
        }
        return MobileL10n.string("%1$@ as %2$@", destination.agentName, login)
    }

    /// The destinations as the menu lists them: each runtime once, in the order the Mac sent
    /// them, holding its logins — so a runtime with a choice of logins is a section headed with
    /// its name, the way the Mac's own Continue with… menu is, rather than a name repeated
    /// down a column.
    static func continuationGroups(
        _ destinations: [RemoteContinuationDestinationDTO]
    ) -> [MobileSessionContinuationGroup] {
        var groups: [MobileSessionContinuationGroup] = []
        for destination in destinations {
            if let index = groups.firstIndex(where: { $0.agentID == destination.agentID }) {
                groups[index].destinations.append(destination)
            } else {
                groups.append(MobileSessionContinuationGroup(
                    agentID: destination.agentID,
                    agentName: destination.agentName,
                    destinations: [destination]
                ))
            }
        }
        return groups
    }

    /// What a destination is called inside its runtime's section: the login, with its emoji;
    /// nil where the runtime has no choice of logins, which the agent's name then stands for.
    static func continuationLogin(
        for destination: RemoteContinuationDestinationDTO,
        in destinations: [RemoteContinuationDestinationDTO]
    ) -> String? {
        let siblings = destinations.filter { $0.agentID == destination.agentID }
        guard siblings.count > 1, let accountName = destination.accountName else { return nil }
        guard let emoji = destination.emoji else { return accountName }
        return "\(emoji)  \(accountName)"
    }

    static func limitRecoveryChoices(
        for session: RemoteSessionSummaryDTO,
        in agent: RemoteAgentChoiceDTO?
    ) -> [MobileSessionLimitRecoveryChoice] {
        guard session.limitRecovery != nil else { return [] }

        var choices = [
            MobileSessionLimitRecoveryChoice(
                policy: .flagOnly,
                title: MobileL10n.string("Stop and Wait for Me")
            ),
            MobileSessionLimitRecoveryChoice(
                policy: .waitForReset,
                title: MobileL10n.string("Continue at Reset")
            ),
        ]

        // `accounts == nil` is the compatibility signal for a runtime or older host that does
        // not expose account routing. An empty/single list still gets the ranked answer: it can
        // be armed before another login is added, matching the Mac's standing-policy menu.
        if let accounts = agent?.accounts {
            choices.append(.init(
                policy: .resumeOnBestAccount,
                title: MobileL10n.string("Continue on the Best Login")
            ))
            choices.append(contentsOf: accounts
                .filter { $0.id != session.accountID }
                .map { account in
                    .init(
                        policy: .resumeVia(accountID: account.id),
                        title: MobileL10n.string("Continue as %@", account.visibleName),
                        usage: accountUsage(account, model: session.model)
                    )
                })
        }
        return choices
    }

    static func limitRecoveryTitle(
        for session: RemoteSessionSummaryDTO,
        in agent: RemoteAgentChoiceDTO?
    ) -> String? {
        guard let policy = session.limitRecovery else { return nil }
        switch policy {
        case .flagOnly:
            return MobileL10n.string("Stop and Wait for Me")
        case .waitForReset:
            return MobileL10n.string("Continue at Reset")
        case .resumeOnBestAccount:
            return MobileL10n.string("Continue on the Best Login")
        case .resumeVia(let accountID):
            let name = agent?.accounts?.first { $0.id == accountID }?.name ?? accountID
            return MobileL10n.string("Continue as %@", name)
        case .unknown:
            return nil
        }
    }
}

/// Owner-only operational settings for one running chat.
///
/// Account credentials, recovery execution and usage provenance stay on the Mac. This surface
/// sends only a catalog account ID or a policy choice over the authenticated owner channel.
struct MobileSessionSettingsView: View {
    @EnvironmentObject private var model: RemoteAppModel
    @Environment(\.remoteTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    let sessionID: String
    let onAccountMoved: () -> Void
    /// The chat the Mac created, for the caller to open. Continuing leaves this chat where it
    /// is, so this is a navigation, not a replacement.
    let onContinued: (String) -> Void

    @State private var pendingAccount: RemoteAccountChoiceDTO?
    @State private var isConfirmingAccountMove = false
    @State private var continuationDestinations: [RemoteContinuationDestinationDTO] = []
    @State private var pendingContinuation: RemoteContinuationDestinationDTO?
    @State private var isConfirmingContinuation = false
    @State private var isMutating = false
    @State private var errorMessage: String?
    @State private var showsUsage = false

    /// The screen opens on this chat's login.
    private var usageFocus: MobileUsageAccountFocus? {
        guard let agent, let account = currentAccount else { return nil }
        return MobileUsageAccountFocus(runtimeName: agent.name, accountName: account.name, accountID: agent.id + ":" + account.id)
    }

    private var session: RemoteSessionSummaryDTO? {
        let active = model.me?.sessions.first { $0.id == sessionID }
        return active ?? model.me?.archivedSessions?.first { $0.id == sessionID }
    }

    private var agent: RemoteAgentChoiceDTO? {
        guard let session else { return nil }
        guard let accountAgent = model.me?.newSessionCatalog?.agents.first(where: {
            $0.id == session.agentKind
        }) else { return nil }
        return model.agentWithCurrentUsage(accountAgent)
    }

    private var currentAccount: RemoteAccountChoiceDTO? {
        guard let session else { return nil }
        return MobileSessionSettingsPresentation.account(for: session, in: agent)
    }

    var body: some View {
        NavigationStack {
            MobileSettingsPage("Chat Settings") {
                if let session, hasRows(session) {
                    MobileSettingsSection(
                        "Chat",
                        help: continuationDestinations.isEmpty
                            ? nil
                            : MobileSettingsHelp(
                                "Continuing starts a new chat on another agent from a summary of this one. This chat stays where it is."
                            )
                    ) {
                        chatRows(session)
                    }
                } else if session == nil {
                    ContentUnavailableView(
                        "Chat unavailable",
                        systemImage: "bubble.left.and.exclamationmark.bubble.right"
                    )
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .sheet(isPresented: $showsUsage) {
            if let host = model.activeHost {
                RemoteUsageDashboardView(
                    client: { [weak model] in model?.client(forHost: host.id) },
                    isDemo: model.isDemo,
                    focus: usageFocus
                )
                .mobileTheme(theme)
            }
        }
        .task { await loadContinuationOptions() }
        .presentationDetents([.large])
        .themedConfirmationDialog(
            MobileL10n.string(
                "Continue “%@” with %@?",
                session?.title ?? MobileL10n.string("this chat"),
                pendingContinuation.map {
                    MobileSessionSettingsPresentation.continuationTitle(
                        for: $0,
                        in: continuationDestinations
                    )
                } ?? MobileL10n.string("another agent")
            ),
            message:
                "The agent stops so this conversation can be frozen, then a new chat starts on "
                + "the other agent and reads a summary of it. This chat stays where it is.",
            isPresented: $isConfirmingContinuation,
            actions: [
                ThemedDialogAction("Continue Chat", systemImage: "arrow.triangle.branch") {
                    continueWithPendingDestination()
                },
                ThemedDialogAction("Cancel", role: .cancel),
            ]
        )
        .themedConfirmationDialog(
            MobileL10n.string(
                "Move “%@” to %@?",
                session?.title ?? MobileL10n.string("this chat"),
                pendingAccount?.name ?? MobileL10n.string("this account")
            ),
            message:
                "The agent stops and starts under the new account, then resumes this same "
                + "conversation. Work currently in progress is interrupted.",
            isPresented: $isConfirmingAccountMove,
            actions: [
                ThemedDialogAction("Move Chat", systemImage: "person.crop.circle") {
                    moveToPendingAccount()
                },
                ThemedDialogAction("Cancel", role: .cancel),
            ]
        )
        .themedAlert(
            "Remote action failed",
            message: errorMessage ?? "",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            ),
            actions: [ThemedDialogAction("OK")]
        )
    }

    /// The chat's settings as one card: who it runs as, where it could continue, what happens
    /// at a limit, and what it has used — each row present only where the Mac offers it.
    @ViewBuilder
    private func chatRows(_ session: RemoteSessionSummaryDTO) -> some View {
        let showsAccount = session.accountID != nil
        let showsContinuation = !continuationDestinations.isEmpty
        let showsLimit = session.limitRecovery != nil
        if showsAccount {
            accountRow(session)
        }
        if showsContinuation {
            if showsAccount { MobileSettingsDivider(afterTile: true) }
            continuationRow()
        }
        if showsLimit {
            if showsAccount || showsContinuation { MobileSettingsDivider(afterTile: true) }
            limitRecoveryRow(session)
        }
        if offersUsage {
            if showsAccount || showsContinuation || showsLimit { MobileSettingsDivider(afterTile: true) }
            Button {
                showsUsage = true
            } label: {
                MobileSettingsRow(
                    symbol: "chart.bar.xaxis",
                    title: "Usage",
                    detail: currentAccount?.usageSummary.map { MobileSettingsText.verbatim($0) }
                        ?? "Cost, tokens, limits, and reset history"
                ) {
                    MobileSettingsChevron()
                }
            }
            .buttonStyle(MobileSettingsRowButtonStyle())
        }
    }

    private func accountRow(_ session: RemoteSessionSummaryDTO) -> some View {
        Menu {
            let destinations = MobileSessionSettingsPresentation.moveDestinations(
                for: session,
                in: agent
            )
            if destinations.isEmpty {
                Text("No other accounts")
            } else {
                ForEach(destinations) { account in
                    Button {
                        pendingAccount = account
                        isConfirmingAccountMove = true
                    } label: {
                        Text((account.appearance(in: .details)?.visibleName ?? account.name))
                        Text(MobileSessionSettingsPresentation.accountUsage(
                            account, model: session.model
                        ))
                    }
                }
            }
        } label: {
            menuRow(
                symbol: "person.crop.circle",
                title: "Account",
                detail: .verbatim(accountName(session))
            )
        }
        .buttonStyle(.plain)
        .disabled(isMutating)
        .accessibilityLabel(MobileL10n.string("Account"))
        .accessibilityValue(accountName(session))
    }

    private func continuationRow() -> some View {
        let accounts = MobileSessionSettingsPresentation.continuationAccounts(
            for: continuationDestinations,
            in: (model.me?.newSessionCatalog?.agents ?? []).map(model.agentWithCurrentUsage)
        )
        return Menu {
            ForEach(MobileSessionSettingsPresentation.continuationGroups(continuationDestinations)) { group in
                if group.destinations.count > 1 {
                    Section(group.agentName) {
                        ForEach(group.destinations) { destination in
                            continuationButton(destination, accounts: accounts)
                        }
                    }
                } else {
                    ForEach(group.destinations) { destination in
                        continuationButton(destination, accounts: accounts)
                    }
                }
            }
        } label: {
            menuRow(
                symbol: "arrow.triangle.branch",
                title: "Continue with…",
                detail: "Carry this conversation to another agent"
            )
        }
        .buttonStyle(.plain)
        .disabled(isMutating)
        .accessibilityLabel(MobileL10n.string("Continue with…"))
        .accessibilityHint(MobileL10n.string("Carry this conversation to another agent"))
    }

    private func continuationButton(
        _ destination: RemoteContinuationDestinationDTO,
        accounts: [String: RemoteAccountChoiceDTO]
    ) -> some View {
        Button {
            pendingContinuation = destination
            isConfirmingContinuation = true
        } label: {
            Text(MobileSessionSettingsPresentation.continuationLogin(
                for: destination,
                in: continuationDestinations
            ) ?? destination.agentName)
            if let account = accounts[destination.id] {
                Text(MobileSessionSettingsPresentation.accountUsage(account, model: nil))
            }
        }
    }

    private func limitRecoveryRow(_ session: RemoteSessionSummaryDTO) -> some View {
        Menu {
            ForEach(MobileSessionSettingsPresentation.limitRecoveryChoices(
                for: session,
                in: agent
            )) { choice in
                Button {
                    setLimitRecovery(choice.policy, for: session)
                } label: {
                    Text(choice.title)
                    if let usage = choice.usage { Text(usage) }
                    if choice.policy == session.limitRecovery {
                        Image(systemName: "checkmark")
                    }
                }
            }
        } label: {
            menuRow(
                symbol: "clock.arrow.circlepath",
                title: "When the Limit Is Reached",
                detail: MobileSessionSettingsPresentation.limitRecoveryTitle(
                    for: session,
                    in: agent
                ).map { MobileSettingsText.verbatim($0) }
            )
        }
        .buttonStyle(.plain)
        .disabled(isMutating)
        .accessibilityLabel(MobileL10n.string("When the Limit Is Reached"))
        .accessibilityValue(
            MobileSessionSettingsPresentation.limitRecoveryTitle(for: session, in: agent) ?? ""
        )
    }

    private var offersUsage: Bool {
        model.canReadUsage && model.activeHost != nil
    }

    private func hasRows(_ session: RemoteSessionSummaryDTO) -> Bool {
        session.accountID != nil || !continuationDestinations.isEmpty
            || session.limitRecovery != nil || offersUsage
    }

    /// A row whose choices open over it, and the spinner while one of them is being made.
    private func menuRow(
        symbol: String,
        title: MobileSettingsText,
        detail: MobileSettingsText?
    ) -> some View {
        MobileSettingsRow(symbol: symbol, title: title, detail: detail) {
            if isMutating {
                ProgressView().controlSize(.small)
            } else {
                MobileSettingsMenuIndicator()
            }
        }
    }

    /// The login the chat runs as. Its usage is the Usage row's line, so it is not said twice.
    private func accountName(_ session: RemoteSessionSummaryDTO) -> String {
        currentAccount?.name ?? session.accountID ?? MobileL10n.string("Unknown")
    }

    private func moveToPendingAccount() {
        guard !isMutating, let account = pendingAccount, let session else { return }
        isMutating = true
        Task {
            defer { isMutating = false }
            do {
                try await model.moveSessionAccount(account.id, for: session)
                onAccountMoved()
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                MobileDiagnostics.logDegraded(.sessionAction, error: error)
                errorMessage = error.localizedDescription
            }
        }
    }

    /// A refused or unreachable lookup leaves the control absent rather than offering a choice
    /// the Mac would refuse. The screen's other settings do not depend on this answer.
    private func loadContinuationOptions() async {
        guard let session, model.canManageSessions else { return }
        guard model.canContinueChatsElsewhere else { return }
        do {
            continuationDestinations = try await model
                .continuationOptions(for: session)
                .destinations
        } catch is CancellationError {
            return
        } catch {
            MobileDiagnostics.logDegraded(.sessionAction, error: error)
            continuationDestinations = []
        }
    }

    private func continueWithPendingDestination() {
        guard !isMutating, let destination = pendingContinuation, let session else { return }
        isMutating = true
        Task {
            defer { isMutating = false }
            do {
                let created = try await model.continueSession(destination, from: session)
                onContinued(created)
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                MobileDiagnostics.logDegraded(.sessionAction, error: error)
                errorMessage = error.localizedDescription
            }
        }
    }

    private func setLimitRecovery(
        _ policy: RemoteLimitRecoveryPolicyDTO,
        for session: RemoteSessionSummaryDTO
    ) {
        guard !isMutating, policy != session.limitRecovery else { return }
        isMutating = true
        Task {
            defer { isMutating = false }
            do {
                try await model.setLimitRecovery(policy, for: session)
            } catch is CancellationError {
                return
            } catch {
                MobileDiagnostics.logDegraded(.sessionAction, error: error)
                errorMessage = error.localizedDescription
            }
        }
    }
}
#endif
