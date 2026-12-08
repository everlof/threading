import Foundation

// MARK: - Agent Launch Flag

/// One `--flag value` pair on a launch line, before it is quoted into a `ShellCommand`.
///
/// A plain value so a mode's translation into a runtime's own vocabulary can be asserted
/// directly, without building a command or reading one back out of a quoted string.
struct AgentLaunchFlag: Equatable {
    let name: String
    /// Nil for a switch that takes no value. Antigravity's `--dangerously-skip-permissions` is a
    /// Go boolean flag: it never reads the next word, so a value there would reach the CLI as a
    /// positional argument instead.
    let value: String?
}

extension ShellCommand {
    /// States one launch flag in its own spelling: `--name value`, or `--name` for a switch.
    mutating func append(_ flag: AgentLaunchFlag) {
        if let value = flag.value {
            append(flag: flag.name, value: value)
        } else {
            append(flag: flag.name)
        }
    }
}

// MARK: - Agent Permission Mode

/// How much a session may do before it has to ask.
///
/// One vocabulary for the supported CLIs — **Claude's**, because it is the richer one and,
/// together with Grok, names a single mode rather than a multi-axis configuration. Raw values
/// are Claude's own external flag values, so `rawValue` is what `--permission-mode` takes and a
/// case rename would be a silent reset wherever this is persisted.
///
/// The six and what they *mean* are read from the CLI itself (2.1.220) rather than assumed —
/// its fallback-decision table is one function, and it is not the table you would guess:
///
/// ```js
/// if (mode === "auto")              return "classify";
/// if (mode === "bypassPermissions") return "allow";
/// if (mode === "dontAsk")           return "deny";
///                                   return "ask";
/// ```
///
/// **`dontAsk` denies — it does not approve.** It is the mode that promises never to interrupt
/// you, and it keeps that promise by refusing the tool call and telling the model, not by
/// waving it through. Grouping it with `bypassPermissions` as "the dangerous two" is the
/// obvious mistake; they are opposites that happen to share a symbol in Claude's own UI.
///
/// Codex has no single mode. The same idea is three axes there — when to ask
/// (`--ask-for-approval`), what may happen without asking (`--sandbox`) and who reviews a
/// boundary crossing (`approvals_reviewer`) — so each case carries the configuration it
/// translates to. The six land on six *distinct* Codex configurations, which is what makes one
/// shared vocabulary honest rather than a menu with duplicate items.
enum AgentPermissionMode: String, Codable, CaseIterable, Sendable {
    /// Ask before anything. Claude's internal name for this one is `default`; `manual` is the
    /// external name its own `--help` documents, and the raw value has to be the external one.
    case manual

    case plan
    case acceptEdits
    case auto
    case dontAsk
    case bypassPermissions

    // MARK: - Display

    /// Claude's own display titles, taken from the CLI's mode table so Threading's menu and the
    /// agent's own status line say the same words.
    var displayName: String {
        switch self {
        case .manual: L10n.string("Manual")
        case .plan: L10n.string("Plan")
        case .acceptEdits: L10n.string("Accept Edits")
        case .auto: L10n.string("Auto")
        case .dontAsk: L10n.string("Don't Ask")
        case .bypassPermissions: L10n.string("Bypass Permissions")
        }
    }

    /// The runtime-specific title where its own vocabulary adds meaning to the shared one.
    ///
    /// Codex calls automatic approval review **Approve for me**. Keeping `Auto` first preserves
    /// the shared six-mode ordering while the qualifier says that Codex routes the approvals it
    /// does raise through a reviewer agent rather than back to the user.
    func displayName(for kind: AgentKind) -> String {
        switch (self, kind) {
        case (.auto, .codex): L10n.string("Auto (Approve for me)")
        default: displayName
        }
    }

    /// One line describing what the mode does, for the menu item's help text.
    var menuDescription: String {
        switch self {
        case .manual:
            L10n.string("Asks before making any change.")
        case .plan:
            L10n.string("Reads and proposes. Changes nothing.")
        case .acceptEdits:
            L10n.string("Edits files without asking. Commands still ask.")
        case .auto:
            L10n.string("Decides for itself when to ask.")
        case .dontAsk:
            L10n.string("Never interrupts — refuses anything that would need approval.")
        case .bypassPermissions:
            L10n.string("No permission checks at all.")
        }
    }

    /// Runtime-specific help for a shared mode whose enforcement differs materially.
    func menuDescription(for kind: AgentKind) -> String {
        switch (self, kind) {
        case (.auto, .codex):
            L10n.string("A reviewer agent handles requests that cross the sandbox.")
        default:
            menuDescription
        }
    }

    /// What this mode costs on the agent it is about to run, where that is worth saying before
    /// the choice is made rather than after. Nil where the translation is faithful.
    ///
    /// Codex has no *plan* concept — nothing tells it to produce a plan rather than act — so
    /// Plan there is only the enforceable half of the idea: it cannot write.
    func caveat(for kind: AgentKind) -> String? {
        switch (self, kind) {
        case (.plan, .codex):
            L10n.string("Codex has no plan mode; this stops it writing, but does not ask it to plan.")
        case (.dontAsk, .antigravity):
            L10n.string("Antigravity has no Don't Ask mode. In Chat, Threading declines what it asks; in its terminal, it asks you.")
        case (.auto, .antigravity):
            L10n.string("Antigravity’s Auto needs its terminal sandbox and is not offered to business accounts; without it, Antigravity runs as Manual.")
        default:
            nil
        }
    }

    // MARK: - Launch Flags

    /// What this mode becomes on one runtime's launch line, in the order the line states it.
    ///
    /// The dispatch lives here rather than in the launcher because everything it chooses
    /// between lives here. It used to be a `switch session.kind` in `AgentLauncher` selecting
    /// among the value properties below, which meant the two had to agree and nothing said so:
    /// a sixth runtime could be given its value property and no launcher branch, or a branch
    /// naming the wrong axis, and both compile. Now the compiler requires the case, and the
    /// case is next to the values it returns.
    ///
    /// Empty for a runtime whose policy Threading does not translate. `AgentLauncher` asks
    /// `AgentKind.supportsPermissionModes` before calling this, so empty is the belt-and-braces
    /// answer rather than the working path.
    func launchFlags(for kind: AgentKind) -> [AgentLaunchFlag] {
        switch kind {
        case .claude:
            return [
                AgentLaunchFlag(
                    name: AgentDefaults.claudePermissionModeFlag,
                    value: claudeFlagValue
                )
            ]

        case .grok:
            return [
                AgentLaunchFlag(
                    name: AgentDefaults.grokPermissionModeFlag,
                    value: grokFlagValue
                )
            ]

        case .codex:
            // All three axes, always together: Codex defaults them independently, so stating
            // only the sandbox and approval policy can leave a human-review preset labelled as
            // Approve for me, or a Manual preset routed through the automatic reviewer.
            return [
                AgentLaunchFlag(
                    name: AgentDefaults.codexApprovalFlag,
                    value: codexApprovalPolicy
                ),
                AgentLaunchFlag(
                    name: AgentDefaults.codexSandboxFlag,
                    value: codexSandboxMode
                ),
                AgentLaunchFlag(
                    name: AgentDefaults.codexConfigFlag,
                    value: codexApprovalsReviewerOverride
                )
            ]

        case .openCode:
            // OpenCode owns a richer per-tool policy in `opencode.json`, and its `--auto` is
            // not equivalent to any one of these six. Presenting a false mapping would be
            // worse than leaving that policy where the user set it.
            return []

        case .cursor:
            // Cursor's `agent`/`plan`/`ask` are execution modes, a different axis from these
            // six, and its ACP subcommand takes no flags at all. It claims no
            // `.permissionModes`, so this is the belt-and-braces answer.
            return []

        case .antigravity:
            // The terminal states its execution mode with `--mode`, whose `default` is Manual
            // (measured accepted alongside `plan`). Bypass adds the documented switch that
            // approves every tool request. Chat cannot use these: `agy acp` takes no `--mode`,
            // so the same mode travels as ACP `session/set_mode` (`antigravityModeID`), and
            // Threading's own broker answers Bypass and Don't Ask there.
            var flags = [
                AgentLaunchFlag(name: AgentDefaults.antigravityModeFlag, value: antigravityModeID)
            ]
            if self == .bypassPermissions {
                flags.append(AgentLaunchFlag(name: AgentDefaults.antigravitySkipPermissionsFlag, value: nil))
            }
            return flags
        }
    }

    // MARK: - Antigravity

    /// The `agy` execution mode this mode runs in: a `--mode` value in its terminal and an ACP
    /// session mode id in Chat (§6.1 lists `default`, `accept-edits`, `auto`, `plan`). Don't Ask
    /// and Bypass have no mode of their own and run in `default`; see `launchFlags(for:)`.
    var antigravityModeID: String {
        switch self {
        case .manual, .dontAsk, .bypassPermissions: return AgentDefaults.antigravityDefaultModeID
        case .plan: return "plan"
        case .acceptEdits: return "accept-edits"
        case .auto: return "auto"
        }
    }

    // MARK: - Claude

    /// The value for `--permission-mode`, which is the raw value by construction.
    var claudeFlagValue: String { rawValue }

    // MARK: - Grok

    /// Grok exposes the same six permission modes. Its manual/default mode is the one spelling
    /// that differs; every other external value is identical to Claude's.
    var grokFlagValue: String {
        self == .manual ? AgentDefaults.agentInternalManualMode : rawValue
    }

    // MARK: - Reading a Runtime's Own Value

    /// The mode a runtime's own value names, or nil when it names none of the six.
    ///
    /// The inverse of the flag values above, and placed beside them for the reason
    /// `launchFlags(for:)` is: the two directions have to agree about every spelling, and one
    /// that differs in only one direction is the bug this adjacency exists to prevent.
    ///
    /// Both `manual` and `default` read as Manual. The second is the spelling the CLIs hand
    /// *back* — see `AgentDefaults.agentInternalManualMode` — so a reader that took only the
    /// external one would report "unknown" for the most common posture there is.
    ///
    /// Codex answers nil by construction rather than by omission: its posture is three axes, so
    /// no single value it emits can name one of these, and a reader would have to be given the
    /// configuration — which is
    /// `init?(codexApprovalPolicy:sandboxMode:approvalsReviewer:)` below. OpenCode has no shared
    /// vocabulary to read at all.
    ///
    /// Unrecognised is nil rather than a fallback. A newer CLI writing a seventh mode, or a
    /// record this app has never seen, has to read as "we do not know" and leave the surfaces
    /// that ask silent — naming the wrong posture is worse than naming none, and the whole
    /// point of reading an observed value is that it is not a guess.
    init?(externalValue: String, for kind: AgentKind) {
        switch kind {
        case .claude, .grok:
            if let mode = AgentPermissionMode(rawValue: externalValue) {
                self = mode
            } else if externalValue == AgentDefaults.agentInternalManualMode {
                self = .manual
            } else {
                return nil
            }

        case .antigravity:
            // Only the four modes `agy` names. Don't Ask and Bypass share `default` with Manual,
            // so `default` reads as Manual — the posture `agy` itself is in.
            switch externalValue {
            case AgentDefaults.antigravityDefaultModeID: self = .manual
            case "plan": self = .plan
            case "accept-edits": self = .acceptEdits
            case "auto": self = .auto
            default: return nil
            }

        case .codex, .openCode, .cursor:
            return nil
        }
    }

    // MARK: - Codex

    /// When Codex must stop and ask.
    ///
    /// `never` is not "approve everything": Codex returns the failure to the model instead of
    /// asking, which is why it serves both `dontAsk` and `bypassPermissions` — what separates
    /// those two is the sandbox below, not this.
    ///
    /// Manual and Accept Edits are Codex 0.163.0's own Read Only and Default presets, both
    /// `on-request`; they asked for `untrusted` until Codex removed it, and every launch in
    /// either mode then failed on the flag. Auto shares the policy and differs in its reviewer.
    var codexApprovalPolicy: String {
        switch self {
        case .manual, .acceptEdits, .auto: AgentDefaults.codexApprovalOnRequest
        case .plan, .dontAsk, .bypassPermissions: AgentDefaults.codexApprovalNever
        }
    }

    /// What Codex may do without asking.
    ///
    /// This is the axis that carries most of the meaning: `manual` and `acceptEdits` share an
    /// approval policy and differ only here — read-only must ask to change anything, while
    /// workspace-write may edit inside the project and still escalates for the rest.
    var codexSandboxMode: String {
        switch self {
        case .manual, .plan: AgentDefaults.codexSandboxReadOnly
        case .acceptEdits, .auto, .dontAsk: AgentDefaults.codexSandboxWorkspaceWrite
        case .bypassPermissions: AgentDefaults.codexSandboxFullAccess
        }
    }

    /// Who reviews a Codex request that crosses the sandbox boundary.
    ///
    /// Auto is Codex's **Approve for me** posture. Every other explicit mode states `user` too,
    /// so a persistent auto-review setting cannot silently turn Manual into an automatic mode.
    var codexApprovalsReviewer: String {
        self == .auto
            ? AgentDefaults.codexApprovalsReviewerAutoReview
            : AgentDefaults.codexApprovalsReviewerUser
    }

    /// A TOML string override passed as the value following Codex's `--config` flag.
    var codexApprovalsReviewerOverride: String {
        "\(AgentDefaults.codexApprovalsReviewerKey)=\"\(codexApprovalsReviewer)\""
    }

    /// All three axes as `--config` overrides, the only form `codex app-server` reads.
    ///
    /// `--ask-for-approval` and `--sandbox` belong to Codex's TUI. Placed before `app-server`
    /// they parse and are then dropped, so a native chat in Plan ran with whatever
    /// `config.toml` said — writable — while its chip said read-only.
    var codexAppServerFlags: [AgentLaunchFlag] {
        [
            (AgentDefaults.codexApprovalPolicyKey, codexApprovalPolicy),
            (AgentDefaults.codexSandboxModeKey, codexSandboxMode),
            (AgentDefaults.codexApprovalsReviewerKey, codexApprovalsReviewer)
        ].map { key, value in
            AgentLaunchFlag(name: AgentDefaults.codexConfigFlag, value: "\(key)=\"\(value)\"")
        }
    }

    /// The mode a Codex configuration's three axes name together, or nil when they name none of
    /// the six. An omitted reviewer uses Codex's documented `user` default.
    ///
    /// The inverse of the configuration above, and exact rather than nearest: the six land on
    /// six *distinct* configurations, so a configuration either is one of them or is a posture
    /// this vocabulary cannot state — `on-request` with `read-only` and the automatic reviewer,
    /// say, which is neither Auto nor Manual. Naming the closest one would be the guess this
    /// whole file avoids.
    ///
    /// Approval policy and sandbox are required. Codex defaults them independently and this app
    /// does not infer either one. The reviewer has a documented `user` default, so only that axis
    /// may be omitted and completed without guessing.
    init?(
        codexApprovalPolicy: String?,
        sandboxMode: String?,
        approvalsReviewer: String?
    ) {
        guard let codexApprovalPolicy, let sandboxMode else { return nil }
        let approvalsReviewer = approvalsReviewer ?? AgentDefaults.codexApprovalsReviewerUser

        guard let mode = AgentPermissionMode.allCases.first(where: {
            $0.codexApprovalPolicy == codexApprovalPolicy
                && $0.codexSandboxMode == sandboxMode
                && $0.codexApprovalsReviewer == approvalsReviewer
        }) else { return nil }

        self = mode
    }
}
