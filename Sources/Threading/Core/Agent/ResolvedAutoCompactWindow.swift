import Foundation

// MARK: - Resolved Auto-Compact Window

/// The auto-compact window a Claude chat starts with, named together with where it comes from.
///
/// The CLI's own chain minus the one link a Threading launch cannot carry.
/// `CLAUDE_CODE_AUTO_COMPACT_WINDOW` outranks everything in the CLI, but every launch drops
/// inherited `CLAUDE_*` variables (`AgentEnvironment.removingInheritedIdentity`), so it never
/// reaches a chat started here. What is left is this chat's own `--autocompact`, then the
/// settings layers `ClaudeSettings` reads, then the window Claude tunes for the model.
///
/// A value that only names a size is the half of the answer that was missing: the project file
/// that set 500k for every chat in a repository was invisible from the app, and the way to see
/// what a chat would compact at was to read four files in the CLI's order. This keeps the order
/// in one place so every surface that names the window names the same one.
struct ResolvedAutoCompactWindow: Equatable, Sendable {

    // MARK: - Types

    enum Source: Equatable, Sendable {
        /// This conversation's own `--autocompact`.
        case chat
        /// A settings file Claude reads, and whether one of its `modelSettings` entries decided.
        case settings(ClaudeSettings.Source, isPerModel: Bool)
        /// No file states a window, so Claude uses the one it tunes for the model.
        case claudeDefault
    }

    // MARK: - Properties

    let window: ClaudeAutoCompactWindow
    let source: Source

    /// Whether this answer is a file's or Claude's rather than the chat's own — the answer a menu
    /// marks as the row that means "follow it".
    var isInherited: Bool { source != .chat }

    // MARK: - Public Methods

    /// What a chat with no choice of its own follows: the first settings layer that states a
    /// window for this account, project and model, or Claude's default.
    ///
    /// Reads settings files through `ClaudeSettings`, which stats each layer and re-parses only a
    /// file that changed — the same cost the permission-mode chip already pays per ask.
    static func inherited(
        account: AgentAccount?,
        projectDirectory: String?,
        model: String?
    ) -> ResolvedAutoCompactWindow {
        guard let account,
              let answer = ClaudeSettings.autoCompactWindow(
                  account: account,
                  projectDirectory: projectDirectory,
                  model: model
              )
        else { return ResolvedAutoCompactWindow(window: .auto, source: .claudeDefault) }

        return ResolvedAutoCompactWindow(
            window: answer.window,
            source: .settings(answer.source, isPerModel: answer.isPerModel)
        )
    }

    /// What the next start runs with: the chat's own choice, or what it inherits.
    static func effective(
        selected: ClaudeAutoCompactWindow?,
        inherited: ResolvedAutoCompactWindow
    ) -> ResolvedAutoCompactWindow {
        guard let selected else { return inherited }
        return ResolvedAutoCompactWindow(window: selected, source: .chat)
    }

    /// The window in tokens, capped by the model's own as the CLI caps it, or nil for `auto`
    /// while the model's window is unknown.
    func tokens(modelWindow: Int? = nil) -> Int? {
        guard let count = window.tokenCount else { return modelWindow }
        return modelWindow.map { min($0, count) } ?? count
    }

    /// Where compaction fires, or nil while the window's size is unknown.
    func compactionThreshold(modelWindow: Int? = nil) -> Int? {
        tokens(modelWindow: modelWindow).map { $0 - ClaudeAutoCompactWindow.compactionReserve }
    }
}
