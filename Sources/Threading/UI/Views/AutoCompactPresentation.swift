import AppKit

// MARK: - Auto-Compact Presentation

/// One vocabulary and one set of rows for a Claude chat's auto-compact window, wherever it is
/// shown or chosen: the session menu, the Overview's Session Settings and the row's tooltip.
///
/// It follows the permission-mode menu's rules, because it is the same kind of choice — a launch
/// value with a third state. The row the chat already follows is **marked where it stands in the
/// list** and answers nil, so choosing it keeps the chat following its file rather than pinning
/// today's number. And unlike Permission Mode it names *which* file: "500k (project setting)".
/// That clause is the reason the menu exists — the window a repository checked in governed every
/// chat in it, and nothing in the app said so.
@MainActor
enum AutoCompactPresentation {

    // MARK: - Types

    /// What one chat starts with and why: its own choice, what it would follow without one, and
    /// how full its context was at the last answer.
    struct Reading: Equatable {
        let selected: ClaudeAutoCompactWindow?
        let inherited: ResolvedAutoCompactWindow
        let contextTokens: Int?

        var effective: ResolvedAutoCompactWindow {
            ResolvedAutoCompactWindow.effective(selected: selected, inherited: inherited)
        }
    }

    // MARK: - Properties

    /// The hover card's mark, so the menu item and the line that explains it read as one thing.
    static let symbol = SessionPopoverDefaults.autoCompactSymbol
    static let restartSymbol = "arrow.clockwise"

    static var title: String { L10n.string("Auto-Compact") }
    static var autoTitle: String { L10n.string("Auto") }
    static var autoDetail: String { L10n.string("The window Claude tunes for the model") }
    static var otherSizeTitle: String { L10n.string("Other Size…") }
    static var restartTitle: String { L10n.string("Restart Chat Now") }

    /// The sentence under the rows. The permission menu's own words, because it is the same fact
    /// about the same process: the flag is read once, at startup.
    static var nextStartNote: String { L10n.string("Applies the next time this chat starts.") }

    // MARK: - Reading

    /// Reads what a session starts with. The settings half stats each layer and re-parses only
    /// a changed file — what the permission-mode menu pays on every open; the context half reads
    /// memory only and re-reads the transcript behind the paint.
    static func reading(
        for session: AgentSession,
        in project: Project?,
        onContextChange: (@MainActor @Sendable () -> Void)? = nil
    ) -> Reading? {
        guard session.kind.supports(.autoCompactWindow) else { return nil }

        let account = AgentAccountDiscovery.account(for: session.kind, handle: session.accountHandle)
        let transcript = project.flatMap { transcriptURL(for: session, in: $0) }
        let inherited = ResolvedAutoCompactWindow.inherited(
            account: account,
            projectDirectory: project.map { session.workingDirectory(in: $0) },
            model: modelIdentifier(for: session, account: account, transcript: transcript)
        )

        if let transcript, let onContextChange {
            ClaudeTranscriptContext.revalidate(at: transcript) { _ in onContextChange() }
        }

        return Reading(
            selected: session.autoCompactWindow,
            inherited: inherited,
            contextTokens: transcript.flatMap { ClaudeTranscriptContext.known(at: $0) }
        )
    }

    // MARK: - Words

    /// `Auto` or a size as Claude's flag spells it.
    static func valueTitle(_ window: ClaudeAutoCompactWindow) -> String {
        switch window {
        case .auto: return autoTitle
        case .tokens(let count): return ClaudeAutoCompactWindow.label(tokens: count)
        }
    }

    /// Where a window comes from, as the short qualifier a marked menu row carries.
    static func sourceQualifier(_ source: ResolvedAutoCompactWindow.Source) -> String {
        switch source {
        case .chat: return L10n.string("this chat")
        case .settings(.managed, _): return L10n.string("managed setting")
        case .settings(.local, _): return L10n.string("local project setting")
        case .settings(.project, _): return L10n.string("project setting")
        case .settings(.user, _): return L10n.string("account setting")
        case .claudeDefault: return L10n.string("Claude’s default")
        }
    }

    /// Where a window comes from, as a sentence-length detail: the file, or the reason there is
    /// none. Named by path so "which file do I edit" is answered where the question is asked.
    static func sourceDetail(_ source: ResolvedAutoCompactWindow.Source, account: AgentAccount?) -> String {
        switch source {
        case .chat:
            return L10n.string("Chosen for this chat")
        case .settings(.managed, _):
            return L10n.string("Managed by your organization")
        case .settings(.local, let isPerModel):
            return modelQualified(L10n.string("From the project’s .claude/settings.local.json"), isPerModel)
        case .settings(.project, let isPerModel):
            return modelQualified(L10n.string("From the project’s .claude/settings.json"), isPerModel)
        case .settings(.user, let isPerModel):
            let path = account.map {
                PathAbbreviation.abbreviatingHome(
                    in: ($0.configPath as NSString).appendingPathComponent(ClaudeSettingsDefaults.settingsFile)
                )
            } ?? ClaudeSettingsDefaults.settingsFile
            return modelQualified(L10n.format("From %@", path), isPerModel)
        case .claudeDefault:
            return L10n.string("Claude’s default for the model")
        }
    }

    /// "Compacts at about 467k", or nil where the window's size depends on a model this app has
    /// not measured.
    static func thresholdDetail(_ resolved: ResolvedAutoCompactWindow) -> String? {
        resolved.compactionThreshold().map {
            L10n.format("Compacts at about %@", ClaudeAutoCompactWindow.label(tokens: $0))
        }
    }

    /// One line for a tooltip: "Auto-compact: 500k (project setting)".
    static func summary(_ reading: Reading) -> String {
        let effective = reading.effective
        return L10n.format(
            "Auto-compact: %@ (%@)",
            valueTitle(effective.window),
            sourceQualifier(effective.source)
        )
    }

    // MARK: - Rows

    /// The rows every surface offers: Auto and the presets once each, plus the inherited and the
    /// chosen size where neither is a preset, in ascending order, then a typed size.
    ///
    /// The inherited row is the one that answers nil. Where it is a fixed size it also says where
    /// compaction fires, because "500k" alone is the number people misread as the trigger.
    static func rows(
        for reading: Reading,
        note: String?,
        onChoose: @escaping (ClaudeAutoCompactWindow?) -> Void,
        onOtherSize: @escaping () -> Void,
        onRestart: (() -> Void)?
    ) -> [ThemedMenuEntry] {
        var values = [ClaudeAutoCompactWindow.auto] + ClaudeAutoCompactWindow.presets
        for extra in [reading.inherited.window, reading.selected].compactMap({ $0 })
        where !values.contains(extra) {
            values.append(extra)
        }
        values.sort { ($0.tokenCount ?? 0) < ($1.tokenCount ?? 0) }

        var rows: [ThemedMenuEntry] = values.map { value in
            let isInherited = value == reading.inherited.window
            let title = isInherited
                ? L10n.format("%@  (%@)", valueTitle(value), sourceQualifier(reading.inherited.source))
                : valueTitle(value)
            return .item(ThemedMenuItem(
                title: title,
                subtitle: rowDetail(for: value, isInherited: isInherited, reading: reading),
                representedValue: isInherited ? nil : value,
                isSelected: isInherited
                    ? reading.selected == nil || reading.selected == value
                    : reading.selected == value,
                onChoose: { onChoose(isInherited ? nil : value) }
            ))
        }

        rows.append(.item(ThemedMenuItem(title: otherSizeTitle, onChoose: onOtherSize)))

        if note != nil || onRestart != nil { rows.append(.separator) }
        if let note { rows.append(.item(ThemedMenuItem(title: note, isEnabled: false))) }
        if let onRestart {
            rows.append(.item(ThemedMenuItem(
                title: restartTitle,
                image: ThemedMenuIcon.symbol(restartSymbol),
                onChoose: onRestart
            )))
        }
        return rows
    }

    // MARK: - Typed Window

    /// What a typed answer chose.
    enum TypedChoice: Equatable {
        case cancelled
        /// Back to the chat's settings files.
        case follow
        case window(ClaudeAutoCompactWindow)
    }

    /// Asks for a window by typing, until the answer is one the CLI accepts or the person
    /// cancels. The field takes the CLI's own spellings — `650k`, `650000`, `0.65M`, `650`, `auto`
    /// — so nothing has to be translated first, and the second button returns the chat to what
    /// its files say, named after the file. Behind Other Size… and the palette's command alike.
    static func askForWindow(reading: Reading, chatTitle: String?) -> TypedChoice {
        var text = reading.selected.map(valueTitle) ?? ""
        let guidance = L10n.string(
            "Between 100k and 1M tokens, or auto for the model’s own window. Claude compacts about 33k before the window is full."
        )
        let lead = chatTitle.map { L10n.format("For “%@”.", $0) }
        var message = [lead, guidance].compactMap { $0 }.joined(separator: " ")

        while true {
            switch TextPromptAlert.ask(TextPromptRequest(
                title: L10n.string("Auto-Compact Window"),
                message: message,
                confirmTitle: L10n.string("Set"),
                clearTitle: L10n.format(
                    "Use %@ (%@)",
                    sourceQualifier(reading.inherited.source),
                    valueTitle(reading.inherited.window)
                ),
                current: text,
                placeholder: L10n.string("650k")
            )) {
            case .text(let answer)?, .immediate(let answer)?:
                if let window = ClaudeAutoCompactWindow(flagValue: answer) {
                    return window == reading.inherited.window ? .follow : .window(window)
                }
                text = answer
                message = L10n.format(
                    "“%@” isn’t a window Claude accepts. Use auto, or a number between 100k and 1M such as 650k.",
                    answer
                )
            case .cleared?:
                return .follow
            case nil:
                return .cancelled
            }
        }
    }

    // MARK: - Private Methods

    /// What a row would do: Auto's meaning, where the chosen and inherited sizes compact, and —
    /// on any size — that it would compact straight away, where the context already holds more
    /// than that window allows. Said before the choice, because the compaction it causes costs a
    /// summary turn the person may not have meant to spend.
    private static func rowDetail(
        for value: ClaudeAutoCompactWindow,
        isInherited: Bool,
        reading: Reading
    ) -> String? {
        if value == .auto { return autoDetail }
        let threshold = ResolvedAutoCompactWindow(window: value, source: .chat).compactionThreshold()
        if let threshold, let context = reading.contextTokens, context >= threshold {
            return L10n.string("Compacts at the next message")
        }
        guard isInherited || value == reading.selected else { return nil }
        return threshold.map {
            L10n.format("Compacts at about %@", ClaudeAutoCompactWindow.label(tokens: $0))
        }
    }

    private static func modelQualified(_ detail: String, _ isPerModel: Bool) -> String {
        isPerModel ? L10n.format("%@, for this model", detail) : detail
    }

    /// The model a per-model settings entry would be keyed by, as near the CLI's canonical id as
    /// this app can name it: the configured model, its alias resolved the way the corner card
    /// learns it (`ModelAliasResolutionStore`), and what the transcript says last answered when
    /// nothing is configured. An unresolved alias stays an alias and matches no entry.
    private static func modelIdentifier(
        for session: AgentSession,
        account: AgentAccount?,
        transcript: URL?
    ) -> String? {
        let configured = session.model ?? AgentModels.defaultModel(for: session.kind, account: account)
        let observed = transcript.flatMap { ClaudeTranscriptModel.known(at: $0) }
        guard let model = configured ?? observed else { return nil }
        guard !ModelName.isVersioned(model) else { return model }
        return account.flatMap {
            ModelAliasResolutionStore.shared.resolvedModel(forLaunched: model, in: $0.id)
        } ?? (configured == nil ? nil : observed) ?? model
    }

    private static func transcriptURL(for session: AgentSession, in project: Project) -> URL? {
        guard let transcriptID = session.resumeState.transcriptID else { return nil }
        return ClaudeTranscript.url(sessionID: transcriptID, for: session, in: project)
    }
}
