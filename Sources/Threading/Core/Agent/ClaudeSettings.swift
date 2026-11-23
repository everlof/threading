import Foundation
import os

// MARK: - Claude Settings

/// The values a Claude session inherits from settings files, resolved the way the CLI resolves
/// them.
///
/// Threading states no permission mode and no speed on the launch line unless something here
/// chose one, so what those chips name is decided by files this app used to call unreadable.
/// They are readable, and reading them is the whole difference between a chip that says
/// "Agent's Setting" and one that says which posture the session starts in.
///
/// **The layer order is the CLI's, and for these keys it is first-match-wins rather than a
/// merge**: a managed policy replaces the user's value outright, and the three writable layers
/// override one another most-specific-first. Threading's own per-session `--settings` file sits
/// above all of them, and is already accounted for before this is asked — it carries only what
/// the user chose here.
///
/// **`auto` is the one value whose source changes the answer.** Measured against CLI 2.1.228: a
/// repository-controllable layer may not grant it — *"settings defaultMode `auto` ignored — only
/// policy/user/flag settings may grant auto mode (projectSettings and localSettings are
/// repo-controllable)"* — and the CLI then falls through to its own fallback rather than to the
/// layer below. So an `auto` read out of a project or local file is not a value this app may
/// report, and neither is whatever the user's own file says underneath it.
///
/// **The unset case is deliberately not answered here.** With no layer stating
/// `permissions.defaultMode`, the CLI chooses between `default` and `auto` on a server-side gate
/// (`tengu_harbor_willow`, plus an interactive-session test that `--print` fails), which is not a
/// file and not ours to predict — on the machine this was written against, every one of forty
/// recent transcripts had resolved to `auto` while the CLI's own settings screen would have said
/// `default`. `ClaudeAccountLastRunPermissionMode` answers that case from evidence instead, which
/// is why callers label the two differently.
enum ClaudeSettings {

    // MARK: - Types

    /// Which file answered. Carried because one rule depends on it: only a layer a repository
    /// cannot write may grant `auto`.
    enum Source: Equatable, Sendable {
        case managed
        case local
        case project
        case user

        /// `policySettings` and `userSettings` in the CLI's own vocabulary. A `.claude` directory
        /// travels with a checkout, so a clone must not be able to hand itself a classifier.
        var mayGrantAutoPermissionMode: Bool {
            self == .managed || self == .user
        }
    }

    /// One settings file's facts, read once per version of that file.
    ///
    /// Every fact at once rather than one read per question: the three callers below ask on the
    /// same refresh, and a per-key read would parse the same 2 KB of JSON three times per
    /// streamed event.
    private struct Snapshot: Sendable, Equatable {
        var permissionMode: String?
        var fastMode: Bool?
        var statusLineCommand: String?
        var autoCompactWindow: AutoCompactStatement = .none
        var promptCacheTTL: PromptCacheTTL?

        static let empty = Snapshot()
    }

    /// What one file says about the auto-compact window: its top-level `autoCompactWindow`, and
    /// the `modelSettings.<model>.autoCompactWindow` entries that replace it for their model.
    private struct AutoCompactStatement: Sendable, Equatable {
        var topLevel: ClaudeAutoCompactWindow?
        var byModel: [String: ClaudeAutoCompactWindow] = [:]

        static let none = AutoCompactStatement()
    }

    /// How long Claude keeps the main conversation's prompt cache warm, as `promptCacheTtl` says.
    enum PromptCacheTTL: String, Sendable, Equatable {
        case fiveMinutes = "5m"
        case oneHour = "1h"
    }

    /// Which file states a session's auto-compact window, and whether a model-specific entry did.
    struct AutoCompactAnswer: Equatable, Sendable {
        let window: ClaudeAutoCompactWindow
        let source: Source
        /// The value is a `modelSettings` entry — what `/autocompact` writes — rather than the
        /// file's top-level key.
        let isPerModel: Bool
    }

    /// What a file looked like when it was read. Modification date *and* size, because a
    /// settings file is small enough to be rewritten inside one timestamp tick.
    private struct Stamp: Equatable, Sendable {
        var modified: Date?
        var size: Int?

        static let missing = Stamp()
    }

    private struct CachedSnapshot: Sendable {
        let stamp: Stamp
        let snapshot: Snapshot
    }

    private struct Cache: Sendable {
        var snapshots: [String: CachedSnapshot] = [:]
    }

    // MARK: - Properties

    /// `refreshConversationControls()` runs on every streamed event, and each run asks for the
    /// mode and the speed. Uncached that is eight `stat`+parse pairs per event on the main
    /// thread; cached it is eight `stat`s, and only a file the user has actually edited is
    /// re-read.
    private static let cache = OSAllocatedUnfairLock(initialState: Cache())

    /// One account has four layers per project. The cap is a runaway bound, not a working set:
    /// a user with more open projects than this loses the memo wholesale rather than growing it
    /// without limit, and the next refresh rebuilds the handful it actually needs.
    private static let maximumCachedFiles = 64

    // MARK: - Public Methods

    /// The mode this account's own settings choose for a session Threading launches without
    /// stating one, or nil when no layer states one — and nil again for a value this app does
    /// not know, which is a newer CLI's seventh mode rather than a posture to guess at.
    static func permissionMode(account: AgentAccount, projectDirectory: String?) -> AgentPermissionMode? {
        for layer in layers(account: account, projectDirectory: projectDirectory) {
            guard let value = snapshot(at: layer.url).permissionMode else { continue }
            guard let mode = AgentPermissionMode(externalValue: value, for: .claude) else { return nil }

            // Not `continue`: the CLI drops the whole key rather than falling through, so a
            // user-level mode underneath a repository's `auto` does not apply either.
            if mode == .auto, !layer.source.mayGrantAutoPermissionMode { return nil }

            return mode
        }
        return nil
    }

    /// Whether these settings turn fast mode on, or nil when no layer states it.
    ///
    /// Nil is not Standard. `AgentModels.defaultFastMode` decides what unset means, because that
    /// is a fact about the mechanism — a live control-channel flag starts off — rather than about
    /// the file.
    static func fastMode(account: AgentAccount, projectDirectory: String?) -> Bool? {
        for layer in layers(account: account, projectDirectory: projectDirectory) {
            if let value = snapshot(at: layer.url).fastMode { return value }
        }
        return nil
    }

    /// The auto-compact window these settings state for a session launched without
    /// `--autocompact`, or nil when no layer states one and Claude uses the model's own window.
    ///
    /// The CLI's order (2.1.312's `resolveAutoCompactWindow`): most specific file first, and inside
    /// each file a `modelSettings` entry for the running model ahead of the top-level key. So a
    /// project's top-level 500k outranks the 400k `/autocompact` saved for Opus in the account's
    /// own file — the case that made the slash command look broken. A model this app cannot name
    /// matches no model entry, and `model` is matched in the CLI's canonical form, ignoring a
    /// `[1m]` suffix, a date and a cloud provider's spelling.
    static func autoCompactWindow(
        account: AgentAccount,
        projectDirectory: String?,
        model: String?
    ) -> AutoCompactAnswer? {
        let modelKey = model.flatMap(modelSettingsKey)
        for layer in layers(account: account, projectDirectory: projectDirectory) {
            let statement = snapshot(at: layer.url).autoCompactWindow
            if let modelKey, let window = statement.byModel[modelKey] {
                return AutoCompactAnswer(window: window, source: layer.source, isPerModel: true)
            }
            if let window = statement.topLevel {
                return AutoCompactAnswer(window: window, source: layer.source, isPerModel: false)
            }
        }
        return nil
    }

    /// The main conversation's prompt-cache lifetime these settings state, and which file states
    /// it — or nil when none does and Claude chooses by plan: an hour on a subscription within its
    /// limits, five minutes on an API key. The CLI's `CLAUDE_CODE_PROMPT_CACHE_TTL` outranks the
    /// files, but every Threading launch drops inherited `CLAUDE_*` variables, so it never applies.
    static func promptCacheTTL(
        account: AgentAccount,
        projectDirectory: String?
    ) -> (ttl: PromptCacheTTL, source: Source)? {
        for layer in layers(account: account, projectDirectory: projectDirectory) {
            if let ttl = snapshot(at: layer.url).promptCacheTTL { return (ttl, layer.source) }
        }
        return nil
    }

    /// A model identifier as `modelSettings` keys it: lowercased, without the `[1m]` context
    /// suffix, a date, a Vertex `@version` or a Bedrock region and revision. Both sides of a
    /// lookup go through this, so `claude-opus-5-5[1m]` finds an entry written for
    /// `claude-opus-5-5`.
    static func modelSettingsKey(_ identifier: String) -> String? {
        var key = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let bracket = key.firstIndex(of: "[") { key = String(key[..<bracket]) }
        if let version = key.firstIndex(of: "@") { key = String(key[..<version]) }
        if let vendor = key.range(of: ClaudeSettingsDefaults.bedrockVendorPrefix) {
            key = String(key[vendor.upperBound...])
        }
        for pattern in ClaudeSettingsDefaults.modelKeySuffixPatterns {
            key = key.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return key.isEmpty ? nil : key
    }

    /// The `statusLine` command that would run for this account in this project.
    ///
    /// Only `type: "command"` runs; any other shape draws nothing, so there is nothing to
    /// silence. See `ClaudeStatusLineSettings`, which owns what is done with it.
    static func statusLineCommand(account: AgentAccount, projectDirectory: String) -> String? {
        for layer in layers(account: account, projectDirectory: projectDirectory) {
            if let command = snapshot(at: layer.url).statusLineCommand { return command }
        }
        return nil
    }

    /// Drops the memo, so a test can watch the same path answer differently and a reset re-reads.
    static func forgetAll() {
        cache.withLock { $0.snapshots.removeAll() }
    }

    // MARK: - Private Methods

    private struct Layer {
        let source: Source
        let url: URL
    }

    /// The files the CLI reads, most specific first. A project-less caller — the composer before
    /// a project is chosen — gets the two layers that do not depend on one.
    private static func layers(account: AgentAccount, projectDirectory: String?) -> [Layer] {
        var layers = [
            Layer(source: .managed, url: URL(fileURLWithPath: ClaudeSettingsDefaults.managedSettingsPath))
        ]

        if let projectDirectory, !projectDirectory.isEmpty {
            let project = URL(fileURLWithPath: projectDirectory)
                .appendingPathComponent(ClaudeSettingsDefaults.projectSettingsDirectory)
            layers.append(Layer(
                source: .local,
                url: project.appendingPathComponent(ClaudeSettingsDefaults.localSettingsFile)
            ))
            layers.append(Layer(
                source: .project,
                url: project.appendingPathComponent(ClaudeSettingsDefaults.settingsFile)
            ))
        }

        layers.append(Layer(
            source: .user,
            url: URL(fileURLWithPath: account.configPath)
                .appendingPathComponent(ClaudeSettingsDefaults.settingsFile)
        ))
        return layers
    }

    /// What this file states, from the memo when the file has not changed since it was read.
    private static func snapshot(at url: URL) -> Snapshot {
        let stamp = stamp(of: url)
        let path = url.path

        if let cached = cache.withLock({ $0.snapshots[path] }), cached.stamp == stamp {
            return cached.snapshot
        }

        let snapshot = read(at: url)
        cache.withLock { state in
            if state.snapshots.count >= maximumCachedFiles { state.snapshots.removeAll() }
            state.snapshots[path] = CachedSnapshot(stamp: stamp, snapshot: snapshot)
        }
        return snapshot
    }

    /// An absent file is `.missing` rather than an error: three of the four layers are absent on
    /// an ordinary machine, and a miss is cached like any other reading.
    private static func stamp(of url: URL) -> Stamp {
        guard let values = try? url.resourceValues(
            forKeys: [.contentModificationDateKey, .fileSizeKey]
        ) else { return .missing }

        return Stamp(modified: values.contentModificationDate, size: values.fileSize)
    }

    /// Every fact this app reads out of one settings file. A file that will not parse states
    /// nothing — the CLI ignores an invalid settings file in `--print` mode too.
    private static func read(at url: URL) -> Snapshot {
        guard let data = try? BoundedFileReader.read(
            url,
            maximumBytes: ClaudeSettingsDefaults.maxSettingsBytes
        ), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return .empty }

        var snapshot = Snapshot()

        let permissions = json[ClaudeSettingsDefaults.permissionsKey] as? [String: Any]
        if let mode = permissions?[ClaudeSettingsDefaults.defaultModeKey] as? String, !mode.isEmpty {
            snapshot.permissionMode = mode
        }

        snapshot.fastMode = json[AgentDefaults.claudeFastModeKey] as? Bool
        snapshot.autoCompactWindow = autoCompactStatement(in: json)
        snapshot.promptCacheTTL = (json[ClaudeSettingsDefaults.promptCacheTTLKey] as? String)
            .flatMap(PromptCacheTTL.init(rawValue:))

        if let statusLine = json[ClaudeSettingsDefaults.statusLineKey] as? [String: Any],
           statusLine[ClaudeSettingsDefaults.typeKey] as? String == ClaudeSettingsDefaults.commandType,
           let command = statusLine[ClaudeSettingsDefaults.commandKey] as? String,
           !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            snapshot.statusLineCommand = command
        }

        return snapshot
    }

    /// The window one file states, read the way the CLI's schema reads it. A top-level value must
    /// be a whole number of tokens in range — the schema drops anything else, `auto` included,
    /// and the file then states nothing there. A model entry may also say `auto`. Where two keys
    /// name the same model, the one already in canonical form wins, as in the CLI.
    private static func autoCompactStatement(in json: [String: Any]) -> AutoCompactStatement {
        var statement = AutoCompactStatement()
        statement.topLevel = tokenWindow(json[ClaudeAutoCompactWindowDefaults.settingsKey])

        let models = json[ClaudeAutoCompactWindowDefaults.modelSettingsKey] as? [String: Any] ?? [:]
        for (identifier, entry) in models {
            guard let entry = entry as? [String: Any],
                  let key = modelSettingsKey(identifier) else { continue }
            let value = entry[ClaudeAutoCompactWindowDefaults.settingsKey]
            let window = value as? String == ClaudeAutoCompactWindowDefaults.autoValue
                ? .auto
                : tokenWindow(value)
            guard let window,
                  identifier.lowercased() == key || statement.byModel[key] == nil else { continue }
            statement.byModel[key] = window
        }
        return statement
    }

    /// A JSON number that is a whole token count the CLI accepts. Not a boolean, which
    /// `JSONSerialization` also hands back as a number.
    private static func tokenWindow(_ value: Any?) -> ClaudeAutoCompactWindow? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.rounded() == number.doubleValue,
              let tokens = Int(exactly: number.doubleValue) else { return nil }
        return ClaudeAutoCompactWindow(tokens: tokens)
    }
}
