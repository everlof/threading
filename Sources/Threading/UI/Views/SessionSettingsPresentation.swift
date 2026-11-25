import AppKit

// MARK: - Session Settings Presentation

/// What a chat runs with and where each value comes from, as the Overview's Session Settings
/// section draws it.
///
/// **A receipt of launch values, each with its source.** The facts were scattered — the model in
/// the corner card, the effort in a chip, the permission mode in a menu, the auto-compact window
/// and the prompt cache in files no surface named — and the question they answer together is
/// "what is this chat actually running with, and why". So every row names the value and then the
/// layer that decided it, in the vocabulary the menus already use.
///
/// The checkout is deliberately not a row: the pane's own header names the folder and branch one
/// line above this section.
///
/// Rows are a small fixed set built from records the app already holds, so a rebuild per change
/// is the right shape. The context reading under the auto-compact row is the one value that moves
/// every turn, and it is written into the drawn meter instead (`SessionInfoViewController`).
///
/// A plain value, compared off the actor; only building it reads the app's main-actor state.
struct SessionSettingsPresentation: Equatable {

    // MARK: - Types

    enum RowID: String, CaseIterable {
        case autoCompact
        case model
        case effort
        case permissionMode
        case promptCache
        case speed
        case account
    }

    struct Row: Equatable {
        let id: RowID
        let title: String
        let detail: String
        let value: String
        /// Whether a click offers the same choices the session menu does.
        let isEditable: Bool

        /// Commas rather than the panel's dot: a pause VoiceOver reads, between three facts.
        var accessibilityLabel: String {
            [title, value, detail].filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }

    /// How full the context is against the window, for the meter under the auto-compact row.
    struct Context: Equatable {
        let tokens: Int?
        let window: Int?
        let threshold: Int?

        /// The fill, 0…1, or nil while either side is unknown.
        var fraction: Double? {
            guard let tokens, let window, window > 0 else { return nil }
            return min(1, Double(tokens) / Double(window))
        }

        /// Where compaction fires along the bar, 0…1.
        var thresholdMark: Double? {
            guard let threshold, let window, window > 0 else { return nil }
            return min(1, Double(threshold) / Double(window))
        }

        /// "38k in context", under the bar's leading end. One fact per label: the threshold has
        /// its own, under the trailing end, where the mark it names is drawn.
        var usedText: String? {
            tokens.map { L10n.format("%@ in context", ClaudeAutoCompactWindow.label(tokens: $0)) }
        }

        /// "Compacts at about 467k".
        var thresholdText: String? {
            threshold.map { L10n.format("Compacts at about %@", ClaudeAutoCompactWindow.label(tokens: $0)) }
        }

        /// Both, for the meter's accessibility value, with the comma VoiceOver pauses on.
        var spokenValue: String? {
            let parts = [usedText, thresholdText].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: ", ")
        }
    }

    // MARK: - Properties

    let rows: [Row]
    let context: Context?

    /// A window chosen since the running process started, which it will not use until it starts
    /// again.
    let isAutoCompactPending: Bool

    /// Whether the chat is running and between turns, so Restart Chat Now can be offered.
    let canRestart: Bool

    /// Row identity and text: what a rebuild is for. The context reading is not part of it.
    var shape: String {
        rows.map { "\($0.id.rawValue)=\($0.value)|\($0.detail)|\($0.isEditable)" }
            .joined(separator: ";")
            + ";pending=\(isAutoCompactPending);restart=\(canRestart);meter=\(context?.spokenValue != nil)"
    }

    // MARK: - Building

    /// The section for one chat, or nil for a runtime with nothing here to say.
    @MainActor
    static func make(
        for session: AgentSession,
        in project: Project?,
        runtime: AgentRuntime = .shared,
        onContextChange: (@MainActor @Sendable () -> Void)? = nil
    ) -> SessionSettingsPresentation? {
        let kind = session.kind
        let account = AgentAccountDiscovery.account(for: kind, handle: session.accountHandle)
        let projectDirectory = project.map { session.workingDirectory(in: $0) }
        var rows: [Row] = []

        let autoCompact = AutoCompactPresentation.reading(
            for: session,
            in: project,
            onContextChange: onContextChange
        )
        if let autoCompact {
            let effective = autoCompact.effective
            rows.append(Row(
                id: .autoCompact,
                title: L10n.string("Auto-compact"),
                detail: AutoCompactPresentation.sourceDetail(effective.source, account: account),
                value: AutoCompactPresentation.valueTitle(effective.window),
                isEditable: true
            ))
        }

        let configuredModel = session.model ?? AgentModels.defaultModel(for: kind, account: account)
        if let model = configuredModel {
            rows.append(Row(
                id: .model,
                title: L10n.string("Model"),
                detail: session.model != nil ? chosenHere : L10n.string("Account default"),
                value: AgentModels.displayName(for: model, account: account),
                isEditable: false
            ))
        }

        if let effort = AgentModels.effectiveEffort(for: session, model: configuredModel, account: account) {
            rows.append(Row(
                id: .effort,
                title: L10n.string("Effort"),
                detail: session.reasoningEffort != nil ? chosenHere : L10n.string("Account default"),
                value: AgentReasoningLevel(effort: effort, description: "").displayName,
                isEditable: false
            ))
        }

        if kind.supportsPermissionModes,
           let project, !AgentLauncher.nextLaunchSendsPermissionMode(for: session, in: project) {
            // A resumed Codex terminal keeps the posture saved in its conversation, so neither
            // the record nor the defaults name what it runs with, and a choice here would change
            // nothing. The row says so instead of offering one.
            rows.append(Row(
                id: .permissionMode,
                title: L10n.string("Permission mode"),
                detail: L10n.string("Saved in the conversation, which a resume cannot change"),
                value: L10n.string("The conversation's own"),
                isEditable: false
            ))
        } else if kind.supportsPermissionModes {
            let inherited = ResolvedPermissionMode.inherited(
                for: kind,
                account: account,
                projectDirectory: projectDirectory
            )
            rows.append(Row(
                id: .permissionMode,
                title: L10n.string("Permission mode"),
                detail: session.permissionMode != nil
                    ? chosenHere
                    : permissionSourceDetail(inherited),
                value: PermissionModeMenuContent.chipTitle(
                    for: kind,
                    selected: session.permissionMode,
                    nameableMode: inherited.nameableMode
                ),
                isEditable: true
            ))
        }

        // Claude's own settings layers, which only a runtime with an auto-compact window here
        // is read through; the two rows come from the same files.
        if autoCompact != nil, let account {
            let cache = ClaudeSettings.promptCacheTTL(account: account, projectDirectory: projectDirectory)
            rows.append(Row(
                id: .promptCache,
                title: L10n.string("Prompt cache"),
                detail: cache.map { settingsSourceDetail($0.source, account: account) }
                    ?? L10n.string("By plan: an hour on a subscription, five minutes with an API key"),
                value: cache.map { promptCacheTitle($0.ttl) } ?? L10n.string("Automatic"),
                isEditable: false
            ))
        }

        if kind.supports(.liveFastModeControl) || kind.supports(.serviceTierFastMode) {
            let fast = session.fastMode
                ?? AgentModels.defaultFastMode(
                    for: kind,
                    model: configuredModel,
                    account: account,
                    projectDirectory: projectDirectory
                )
                ?? false
            rows.append(Row(
                id: .speed,
                title: L10n.string("Speed"),
                detail: session.fastMode != nil ? chosenHere : L10n.string("Account default"),
                value: fast ? ConversationSpeedPresentation.fastTitle : ConversationSpeedPresentation.standardTitle,
                isEditable: false
            ))
        }

        if let account, kind.supports(.accounts) {
            rows.append(Row(
                id: .account,
                title: L10n.string("Account"),
                detail: PathAbbreviation.abbreviatingHome(in: account.configPath),
                value: account.presentation().visibleName,
                isEditable: false
            ))
        }

        guard !rows.isEmpty else { return nil }

        let isRunning = runtime.isRunning(sessionID: session.id)
        // The meter measures the process that is running, which a choice made since it started
        // has not reached: the row names the next start, the meter what fills now.
        let launch = isRunning ? LaunchedAutoCompactWindows.launch(for: session.id) : nil
        return SessionSettingsPresentation(
            rows: rows,
            context: autoCompact.map { reading in
                let running = launch.map {
                    ResolvedAutoCompactWindow.effective(selected: $0.chosen, inherited: reading.inherited)
                } ?? reading.effective
                return Context(
                    tokens: reading.contextTokens,
                    window: running.tokens(),
                    threshold: running.compactionThreshold()
                )
            },
            isAutoCompactPending: isRunning
                && LaunchedAutoCompactWindows.isPending(session.autoCompactWindow, for: session.id),
            canRestart: isRunning && runtime.runtimeSnapshot(sessionID: session.id).isPromptReady
        )
    }

    // MARK: - Private Methods

    private static var chosenHere: String { L10n.string("Chosen for this chat") }

    private static func permissionSourceDetail(_ resolved: ResolvedPermissionMode) -> String {
        guard resolved.nameableMode != nil else { return L10n.string("The agent decides") }
        switch resolved.source {
        case .appDefault: return L10n.string("Settings ▸ Chats")
        case .agentConfiguration: return L10n.string("Claude settings")
        case .observedInThisConversation: return L10n.string("Running now")
        case .rememberedFromEarlierRun: return L10n.string("Last used")
        }
    }

    @MainActor
    private static func settingsSourceDetail(_ source: ClaudeSettings.Source, account: AgentAccount) -> String {
        AutoCompactPresentation.sourceDetail(.settings(source, isPerModel: false), account: account)
    }

    private static func promptCacheTitle(_ ttl: ClaudeSettings.PromptCacheTTL) -> String {
        switch ttl {
        case .fiveMinutes: return L10n.string("5 minutes")
        case .oneHour: return L10n.string("1 hour")
        }
    }
}
