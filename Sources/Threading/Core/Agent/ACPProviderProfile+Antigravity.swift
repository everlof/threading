import Foundation

/// Antigravity's ACP profile, verified against `agy` 1.5.26 and ACP protocol version 1.
///
/// The archived `docs/archive/research/ANTIGRAVITY_ACP_FINDINGS.md` records every measurement
/// behind these values. Antigravity answers the standard protocol where Cursor does, so the
/// profile is Cursor's shape with Antigravity's names and command policy.
extension ACPProviderProfile {
    static var antigravity: ACPProviderProfile {
        ACPProviderProfile(
            displayName: AntigravityACPDefaults.displayName,
            diagnosticsLabel: AntigravityACPDefaults.diagnosticsLabel,
            unknownEventPrefix: AntigravityACPDefaults.unknownEventPrefix,
            // Empty: `initialize` answers with every capability without a client flag (§3).
            clientCapabilitiesMeta: [:],
            // Nil, because the standard reader already has it: both the `session/new` result
            // (§6.1) and the `session/load` result (§6.3) carry `models.currentModelId`.
            extendedModelID: { _ in nil },
            // Nil: `initialize` carries no command list under `_meta` (§3). The catalog arrives
            // as `available_commands_update` within 20 ms of `session/new` (§6.1).
            initializeCommands: { _ in nil },
            initialCommandCatalog: .sessionUpdate,
            commandCatalog: AntigravityACPComposerCatalog.policy,
            // §6.10: `agy acp` ignores the CLI's `--model`/`--effort`/`--mode`, while
            // `session/set_model`, `set_config_option` on `thought_level` and `set_mode` each
            // answer at once and are confirmed by a `config_option_update`.
            sessionConfiguration: ACPSessionConfigurationVocabulary(
                modelOptionID: AntigravityACPDefaults.modelOptionID,
                effortOptionID: AntigravityACPDefaults.effortOptionID,
                modeID: { $0.antigravityModeID }
            )
        )
    }
}

// MARK: - Composer Catalog

enum AntigravityACPComposerCatalog {
    /// Computed rather than stored: the refusal reason is localized, and a stored global would
    /// freeze the first language the process resolved.
    ///
    /// The 13 commands measured on 2026-12-08 (§6.1) are account and version state. Only those
    /// whose effect Threading cannot honour are refused; everything else stays an ordinary turn.
    static var policy: ACPCommandCatalogPolicy {
        ACPCommandCatalogPolicy(
            identifierPrefix: AntigravityACPDefaults.commandIdentifierPrefix,
            hostOnlyNames: [
                // Installs recurring work or a timer inside the session. Threading has its own
                // scheduled messages with a visible record and a way to stop them; a schedule the
                // host cannot see or cancel is the same hazard as Cursor's `loop`.
                "schedule"
            ],
            hostOnlyReason: L10n.string(
                "Available in Antigravity's own terminal; not available in native Chat yet"
            ),
            sessionCommandNames: []
        )
    }
}

// MARK: - Constants

private enum AntigravityACPDefaults {
    static let displayName = "Antigravity"
    static let diagnosticsLabel = "Antigravity ACP"
    static let unknownEventPrefix = "antigravity.acp."
    static let commandIdentifierPrefix = "antigravity.command:"
    static let modelOptionID = "model"
    static let effortOptionID = "thought_level"
}
