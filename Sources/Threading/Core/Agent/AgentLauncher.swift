import Foundation

enum AgentLaunchPlanningError: LocalizedError, Equatable {
    case unsupportedNativeConversation(AgentKind)
    case unsupportedTerminalConversation(AgentKind)

    var errorDescription: String? {
        switch self {
        case .unsupportedNativeConversation(let kind):
            return "\(kind.displayName) does not provide a native conversation transport."
        case .unsupportedTerminalConversation(let kind):
            return "\(kind.displayName) conversations cannot be opened in a terminal."
        }
    }
}

// MARK: - Agent Launcher

/// Builds command lines for starting and resuming agent sessions.
///
/// Provider arguments and account routing stay here; AgentLocalLaunch selects the exact
/// local executable and stable shell, while remote hosts retain their own launch environment.
@MainActor
enum AgentLauncher {

    // MARK: - Public Methods

    /// Builds the launch plan for a session, choosing a fresh launch or a resume
    /// based on whether the session has run before and carries a resumable identifier.
    ///
    /// Throws for a runtime with no `.terminalUI`. There is a command line that would start
    /// Cursor's interactive TUI, and running it here is exactly the thing not to do: it would
    /// open a *different, empty* chat beside the conversation the row names, because its two
    /// interfaces do not share a conversation store (§11 of the archived Cursor ACP findings). Refusing
    /// is the honest answer, and the surface clamp in `AgentSession.resolvedNativeSurface`
    /// means no ordinary path reaches it.
    static func plan(
        for session: AgentSession,
        in project: Project,
        initialPrompt: String? = nil
    ) throws -> AgentLaunchPlan {
        if project.executionHost == nil { try AgentLocalLaunch.requireConfigured(session.kind) }
        var executionProject = project
        executionProject.folderPath = session.workingDirectory(in: project)
        let command: ShellCommand
        let resumeState: ResumeState
        let attachesToServer = attachesToPrivateServer(session, in: project)

        switch session.kind {
        case .claude:
            (command, resumeState) = claudeCommand(
                for: session,
                in: executionProject,
                prompt: initialPrompt
            )
        case .codex:
            (command, resumeState) = codexCommand(for: session, prompt: initialPrompt,
                                                  attachesToServer: attachesToServer)
        case .grok:
            (command, resumeState) = grokCommand(for: session, prompt: initialPrompt)
        case .openCode:
            (command, resumeState) = openCodeCommand(for: session, prompt: initialPrompt)
        case .cursor:
            throw AgentLaunchPlanningError.unsupportedTerminalConversation(.cursor)
        case .antigravity:
            (command, resumeState) = antigravityCommand(for: session, prompt: initialPrompt)
        }

        var route = routed(command, for: session, brokersPermissions: brokersTerminalRun(session),
                           rendersTerminalUI: true)
        if attachesToServer {
            var overrides = ShellCommand()
            appendCodexConversationOverrides(for: session, to: &overrides)
            var hooks = ShellCommand()
            appendCodexHookFlags(for: session, to: &hooks)
            let socket = CodexTerminalLaunch.socketPath(for: session.id)
            var server = CodexLaunchCommand.appServer(
                model: session.model, conversationOverrides: overrides,
                permissionMode: permissionMode(for: session), hookFlags: hooks,
                listen: "unix://\(socket)", suppliesDefaultSandbox: false
            )
            appendMCPFlags(for: session, to: &server)
            route = AgentAccountRouting.Route(
                command: CodexTerminalLaunch.wrap(route.command, server: server,
                                                  socketPath: socket, store: AgentLocalLaunch.store),
                credentials: route.credentials
            )
        }
        return launchPlan(
            route: route,
            in: executionProject.folderPath,
            resumeState: resumeState,
            environmentOverrides: project.executionHost == nil
                ? defaultPromptEditorEnvironment(
                    inherited: ProcessInfo.processInfo.environment,
                    executablePath: Bundle.main.executablePath
                )
                : [:]
        )
    }

    /// A local TUI gets a native EDITOR fallback when the person has not set EDITOR. Codex and
    /// Claude prefer VISUAL if present; OpenCode uses EDITOR, so a VISUAL-only environment still
    /// needs this fallback. The login shell may replace either variable after spawn. Remote
    /// launches resolve an editor on their own machine.
    static func defaultPromptEditorEnvironment(
        inherited: [String: String],
        executablePath: String?
    ) -> [String: String] {
        guard inherited["EDITOR"]?.isEmpty != false,
              let executablePath else { return [:] }
        var editorCommand = ShellCommand(word: executablePath)
        editorCommand.append(flag: "--prompt-editor")
        return ["EDITOR": editorCommand.source]
    }

    /// Whether this terminal launch answers its permission questions through Threading's broker.
    ///
    /// Only while an unattended automation run owns the session: `TriggerStore.claimDispatch`
    /// registers the approved revision before anything is launched in it. Every other terminal
    /// raises the CLI's own prompt, which the person can see and answer. A process that outlives
    /// its run keeps the hook it was launched with, so the broker passes such a hook back to that
    /// same prompt (`PermissionBroker.decide`).
    static func brokersTerminalRun(_ session: AgentSession) -> Bool {
        UnattendedRunPermissions.registration(for: session.id) != nil
    }

    /// Builds the plan for a session Threading renders itself, rather than showing a terminal.
    ///
    /// Same login shell and same account routing as `plan(for:in:)` — a headless run inherits
    /// no more of the user's `PATH` than a PTY does. What differs is the interface: the CLI
    /// speaks JSON over pipes rather than drawing its terminal UI.
    ///
    /// No `initialPrompt`: the first turn is sent over the stream like every other, so the
    /// opening message needs no special path.
    static func streamPlan(
        for session: AgentSession,
        in project: Project
    ) throws -> AgentLaunchPlan {
        if project.executionHost == nil { try AgentLocalLaunch.requireConfigured(session.kind) }
        var executionProject = project
        executionProject.folderPath = session.workingDirectory(in: project)
        switch session.kind {
        case .claude:
            return claudeStreamPlan(for: session, in: executionProject)
        case .codex:
            return codexStreamPlan(for: session, in: executionProject)
        case .grok:
            return grokStreamPlan(for: session, in: executionProject)
        case .cursor:
            return cursorStreamPlan(for: session, in: executionProject)
        case .antigravity:
            return antigravityStreamPlan(for: session, in: executionProject)
        case .openCode:
            throw AgentLaunchPlanningError.unsupportedNativeConversation(.openCode)
        }
    }

    /// Whether this launch turns Claude's Remote Control bridge on, off, or says nothing.
    ///
    /// Three answers, resolved in the order the user set them: the conversation's own choice
    /// first, then the app-wide default for new sessions, then nil — which writes no key and
    /// leaves it to `claude /config`. Nil is the only answer that changes nothing, so it has to
    /// survive all the way to the settings file rather than collapsing into `false` on the way.
    ///
    /// Claude-only. Codex has no comparable bridge, and its launches never carry the key.
    static func remoteControlAtStartup(for session: AgentSession) -> Bool? {
        guard session.kind.supports(.remoteControl) else { return nil }
        return session.remoteControl ?? AppSettings.shared.claudeRemoteControl.startupValue
    }

    /// Whether this launch pins the agent's terminal UI to its alternate screen, to the main
    /// screen, or says nothing at all.
    ///
    /// Resolved the way every other three-state launch answer is: the conversation's own choice,
    /// then the app-wide default, then nil. Unlike those, the shipped default is a *stated*
    /// value rather than nil — Threading's terminal, and the iPhone mirroring it, can only
    /// scroll what lands in the retained buffer, and the CLI's own default puts it somewhere
    /// else. Nil still has to survive to the launch, because it is what "leave it to Claude"
    /// means, including leaving the CLI's machine-local auto-disable in force.
    ///
    /// Terminal surfaces only, and by construction rather than by a check here: a native
    /// conversation runs `--print` and draws no terminal UI, so `streamPlan` never asks.
    static func terminalRendererAtStartup(for session: AgentSession) -> Bool? {
        terminalRendererAtStartup(
            for: session,
            appDefault: AppSettings.shared.claudeTerminalRenderer
        )
    }

    /// Pure resolution seam, for the reason `fastModeAtStartup` has one: a hosted test reads the
    /// developer's own `UserDefaults`, so a case about the app-wide default has to hand one in
    /// rather than write theirs.
    static func terminalRendererAtStartup(
        for session: AgentSession,
        appDefault: ClaudeTerminalRenderer
    ) -> Bool? {
        guard session.kind.supports(.selectableTerminalRenderer) else { return nil }
        return session.fullscreenRenderer ?? appDefault.startupValue
    }

    /// That answer as the `env` word a terminal launch carries, or nothing to state.
    ///
    /// The environment rather than the per-session settings file, and not for tidiness: the
    /// settings key cannot turn the alternate screen back *on* against the CLI's own
    /// machine-local auto-disable (measured, `AgentCapabilities.selectableTerminalRenderer`),
    /// and stating a default in that file would force one onto every Claude terminal launch —
    /// today a session that opted out of hooks and overrides gets no `--settings` file at all.
    static func terminalRendererEnvironmentWords(fullscreen: Bool?) -> [String] {
        guard let fullscreen else { return [] }
        let value = fullscreen
            ? AgentDefaults.claudeFullscreenRendererValue
            : AgentDefaults.claudeMainScreenRendererValue
        return ["\(AgentDefaults.claudeRendererEnvironmentKey)=\(value)"]
    }

    /// Claude's UI theme for a terminal launch: the ANSI variant that draws its TUI in the
    /// palette this session's terminal resolves to, or nil to leave the account's own theme.
    ///
    /// Read from the session's own assignment chain (`ThemeAssignments.theme(for:)`), so two
    /// sessions on different palettes may launch with different variants. Terminal launches
    /// only — a native conversation draws no TUI.
    static func terminalTheme(for session: AgentSession) -> String? {
        guard AppSettings.shared.agentsUseTerminalPalette else { return nil }
        return ClaudeTerminalTheme.ansi(for: ThemeAssignments.theme(for: session.id))
    }

    /// Whether this launch explicitly starts in Fast or Standard, or leaves speed to the CLI.
    ///
    /// Resolution is conversation override, then the app-wide default for this runtime, then
    /// nil. Nil is load-bearing: Claude may persist `fastMode` and Codex may configure a service
    /// tier, so omission is the only way to preserve the provider-owned answer. An explicit
    /// Standard therefore remains `false` all the way to the launch instead of collapsing into
    /// omission and inheriting Fast again.
    static func fastModeAtStartup(for session: AgentSession) -> Bool? {
        fastModeAtStartup(
            for: session,
            defaultSpeed: AppSettings.shared.startupSpeed(for: session.kind)
        )
    }

    /// Pure resolution seam for tests and callers that already hold a settings snapshot.
    static func fastModeAtStartup(
        for session: AgentSession,
        defaultSpeed: AgentStartupSpeed
    ) -> Bool? {
        guard session.kind.supports(.liveFastModeControl)
            || session.kind.supports(.serviceTierFastMode)
        else { return nil }

        guard let fast = defaultSpeed.resolve(selected: session.fastMode, configured: nil)
        else { return nil }

        // Claude's settings-layer switch can move an explicitly selected non-Opus model onto
        // Opus. A speed default must not silently replace a model choice, so a known unsupported
        // model is explicitly kept Standard. Nil remains eligible: it means the CLI's default
        // could not be named, and choosing Fast is the user's instruction for that case.
        if fast, session.kind.supports(.liveFastModeControl) {
            let account = AgentAccountDiscovery.account(
                for: session.kind,
                handle: session.accountHandle
            )
            if let model = session.model ?? AgentModels.defaultModel(
                for: session.kind,
                account: account
            ), !AgentModels.claudeSupportsFastMode(model) {
                return false
            }
        }

        return fast
    }

    /// The status line this terminal launch writes: Threading's usage feed and this chat's run
    /// report, followed by the account's own command — silenced when the user suppresses the line.
    ///
    /// Written for every Claude terminal whose account resolves, whether or not the user has a
    /// line of their own, because the feed is the usage source that stays fresh after every turn
    /// without a credential (`ClaudeStatusLineSettings.feedCommand`), and the report is how a
    /// relaunch learns that the chat changed its own model or effort
    /// (`ClaudeTerminalRunReport`). With no command of the account's own it prints nothing,
    /// which the CLI draws as no line at all. The account's command keeps running inside the
    /// wrapper because these commands are commonly bridges with side effects the app itself
    /// relies on — see `ClaudeStatusLineSettings.silencedCommand`.
    ///
    /// Terminal launches only. A native conversation runs `--print`, where the CLI never
    /// draws a status line, so its settings file has nothing to say about one. A remote launch
    /// never asks: the feed's file is a path on this Mac.
    static func statusLineOverride(for session: AgentSession, in project: Project) -> String? {
        guard session.kind.supports(.statusLine),
              let account = AgentAccountDiscovery.account(
                  for: session.kind,
                  handle: session.accountHandle
              )
        else { return nil }

        let ownCommand = ClaudeStatusLineSettings.resolvedCommand(
            account: account,
            projectDirectory: project.folderPath
        ).map { command in
            AppSettings.shared.suppressesClaudeStatusLine
                ? ClaudeStatusLineSettings.silencedCommand(wrapping: command)
                : command
        }

        return ClaudeStatusLineSettings.feedCommand(
            writingTo: ClaudeUsageCache.feedFileURL(forConfigPath: account.configPath),
            reporting: ClaudeTerminalRunReport.destination(for: session),
            then: ownCommand
        )
    }

    /// A local queue-capable terminal runs as a `--remote` client of its own private app-server.
    static func attachesToPrivateServer(_ session: AgentSession, in project: Project) -> Bool {
        project.executionHost == nil && session.kind.supports(.queuedTerminalMail)
    }

    /// Whether this session's next launch can carry a permission mode at all.
    ///
    /// False for a terminal conversation that will resume through its private server: Codex
    /// refuses a remote resume that states permissions, so the conversation keeps the posture
    /// saved in it and a mode chosen in Threading cannot reach it. The menus that only change
    /// the record ask this rather than offering a choice that would change nothing.
    static func nextLaunchSendsPermissionMode(for session: AgentSession, in project: Project) -> Bool {
        guard session.kind.supportsPermissionModes else { return false }
        return session.usesNativeUI
            || session.resumeState.transcriptID == nil
            || !attachesToPrivateServer(session, in: project)
    }

    /// What `plan(for:in:initialPrompt:)` or `streamPlan(for:in:)` decides about this session,
    /// as the record a failed launch keeps. It asks the same questions the plan does. Model,
    /// effort and speed are the chat's own choices; nil leaves them to the agent's defaults,
    /// which are not read again here because reading them can touch the settings files.
    static func launchContext(for session: AgentSession, in project: Project) -> SessionLaunchContext {
        let local = project.executionHost == nil
        let selection = local ? AgentLocalLaunch.store?.selection(for: session.kind) : nil
        let mode = permissionMode(for: session)
        let place: SessionLaunchContext.Place = session.automationWorkspace != nil
            ? .automationWorkspace
            : session.managedWorkspace != nil ? .managedWorkspace : .projectFolder
        let privateServer = !session.usesNativeUI && attachesToPrivateServer(session, in: project)
        return SessionLaunchContext(
            runtime: session.kind,
            client: !local ? .remoteHost : selection?.managed == false ? .selected : .managed,
            clientVersion: selection?.version,
            surface: session.usesNativeUI ? .native : .terminal,
            start: session.resumeState.transcriptID == nil ? .new : .resume,
            permissionMode: mode,
            permissionModeSource: mode == nil ? nil : session.permissionMode != nil ? .chat : .appDefault,
            permissionModeWithheld: mode != nil && !nextLaunchSendsPermissionMode(for: session, in: project),
            model: session.model,
            reasoningEffort: session.reasoningEffort,
            fastMode: session.fastMode,
            usesAlternateAccount: session.accountHandle != .standard,
            place: place,
            workspaceState: session.managedWorkspace?.state.rawValue,
            launcherLog: privateServer
                ? CodexTerminalLaunch.logPath(forSocket: CodexTerminalLaunch.socketPath(for: session.id))
                : nil
        )
    }

    /// The permission posture this launch states, or nil to state none.
    ///
    /// The conversation's own choice first, then the app-wide default for new sessions, then
    /// nil — which emits no flag and leaves the CLI's own configuration deciding. Nil has to
    /// survive to the command line rather than collapsing into a "safe" mode: naming any mode
    /// would override a `permissions.defaultMode` or `config.toml` the user set themselves.
    static func permissionMode(for session: AgentSession) -> AgentPermissionMode? {
        guard session.kind.supportsPermissionModes else { return nil }
        return NewChatDefaults.permissionMode(selected: session.permissionMode,
            appDefault: AppSettings.shared.defaultPermissionMode)
    }

    /// Adds the flags that state the mode, in each CLI's own vocabulary.
    ///
    /// Codex takes three flags because its approval policy, sandbox and reviewer are
    /// independently defaulted. Stating them together keeps the selected mode independent of a
    /// persistent `config.toml` reviewer setting.
    private static func appendPermissionMode(
        for session: AgentSession,
        to command: inout ShellCommand
    ) {
        guard let mode = permissionMode(for: session) else { return }

        for launchFlag in mode.launchFlags(for: session.kind) {
            command.append(launchFlag)
        }
    }

    /// States this conversation's own auto-compact window, or nothing.
    ///
    /// Nothing is the common case and has to stay nothing: with no flag Claude reads
    /// `autoCompactWindow` from its settings files, so a project's checked-in window keeps
    /// governing every chat that has not chosen otherwise. On fresh, resume and fork alike,
    /// because Claude settles the window at each start rather than remembering it.
    private static func appendAutoCompactWindow(
        for session: AgentSession,
        to command: inout ShellCommand
    ) {
        guard session.kind.supports(.autoCompactWindow) else { return }
        LaunchedAutoCompactWindows.record(session.autoCompactWindow, for: session.id)
        guard let window = session.autoCompactWindow else { return }
        command.append(flag: ClaudeAutoCompactWindowDefaults.flag, value: window.flagValue)
    }

    /// Provider syntax for a native process on another machine. No local paths, account router,
    /// transcript probes or hook-file writes belong in this adapter.
    static func remoteStreamCommands(
        for session: AgentSession,
        integration: RemoteAgentIntegrationFlags,
        toolRoute: RemoteHostToolRoute?
    ) throws -> (fresh: ShellCommand, resume: ShellCommand, state: ResumeState) {
        var command = ShellCommand(word: session.kind.executableName)
        switch session.kind {
        case .claude:
            appendModelFlag(for: session, flag: AgentDefaults.claudeModelFlag, to: &command)
            appendReasoningEffort(for: session, to: &command)
            appendPermissionMode(for: session, to: &command)
            appendAutoCompactWindow(for: session, to: &command)
            command.append(flag: "--print")
            command.append(flag: "--input-format", value: "stream-json")
            command.append(flag: "--output-format", value: "stream-json")
            for flag in ["--include-partial-messages", "--verbose", "--forward-subagent-text", "--include-hook-events"] {
                command.append(flag: flag)
            }
            if let path = integration.settingsPath { command.append(flag: "--settings", value: path) }
            if let path = integration.mcpConfigPath { command.append(flag: "--mcp-config", value: path) }
            let id = session.resumeState.transcriptID ?? TranscriptID(session.id.uuidString.lowercased())
            var resume = command
            resume.append(flag: "--resume", value: id.rawValue)
            command.append(flag: "--session-id", value: id.rawValue)
            return (command, resume, .resumable(id))
        case .codex:
            appendModelFlag(for: session, flag: AgentDefaults.codexModelFlag, to: &command)
            appendCodexConversationOverrides(for: session, to: &command)
            if permissionMode(for: session) != nil {
                appendPermissionMode(for: session, to: &command)
            } else {
                command.append(flag: AgentDefaults.codexSandboxFlag, value: AgentDefaults.codexSandboxWorkspaceWrite)
            }
            appendCodexConfigOverride("cli_auth_credentials_store", string: "file", to: &command)
            if let route = toolRoute, let bridge = route.bridgePath {
                appendCodexServerAddress(.stdio(MCPBridgeInvocation(command: bridge, arguments: [
                    MCPBridgeDefaults.socketArgument, route.socketPath,
                    MCPBridgeDefaults.cacheArgument, "\(route.cacheDirectory)/\(session.id.uuidString).json"
                ])), under: "mcp_servers.threading", to: &command)
            }
            command.append(word: "app-server")
            command.append(flag: "--listen", value: "stdio://")
            return (command, command, session.resumeState)
        case .grok, .openCode, .cursor, .antigravity:
            throw RemoteAgentLaunchError.unsupportedAgent(session.kind)
        }
    }

    /// Claude keeps one bidirectional stream open for the lifetime of the conversation.
    private static func claudeStreamPlan(
        for session: AgentSession,
        in project: Project
    ) -> AgentLaunchPlan {
        var command = ShellCommand(word: AgentDefaults.claudeExecutable)
        appendModelFlag(for: session, flag: AgentDefaults.claudeModelFlag, to: &command)
        appendReasoningEffort(for: session, to: &command)
        appendPermissionMode(for: session, to: &command)
        appendAutoCompactWindow(for: session, to: &command)
        command.append(contentsOf: ClaudeLaunchCommand.streamProtocolFlags())

        let resumeState: ResumeState

        if let fork = claudeForkFlags(for: session, in: project) {
            command.append(contentsOf: fork.flags)
            resumeState = .resumable(fork.sessionID)
        } else if let existingID = session.resumeState.transcriptID,
           ClaudeTranscript.exists(sessionID: existingID, for: session, in: project) {
            command.append(flag: "--resume", value: existingID.rawValue)
            resumeState = .resumable(existingID)
        } else {
            let mintedID = session.resumeState.transcriptID
                ?? TranscriptID(session.id.uuidString.lowercased())
            command.append(flag: "--session-id", value: mintedID.rawValue)
            resumeState = .resumable(mintedID)
        }

        // Brokered: a headless run has nowhere to ask, so without the `PreToolUse` hook it
        // silently blocks the tools it would otherwise prompt about.
        if let settingsPath = MCPSessionRegistry.writeHookSettings(
            for: session.id,
            brokersPermissions: true,
            reportsLifecycle: AppSettings.shared.reportsClaudeLifecycleEvents,
            remoteControl: remoteControlAtStartup(for: session),
            fastMode: fastModeAtStartup(for: session)
        ) {
            command.append(flag: "--settings", value: settingsPath)
        }

        return launchPlan(
            route: routed(command, for: session, brokersPermissions: true),
            in: project.folderPath,
            resumeState: resumeState
        )
    }

    /// Codex app-server keeps one JSON-RPC process subscribed to the conversation and any child
    /// threads it creates. The session wrapper performs `thread/start` or `thread/resume` over
    /// stdin after initialization.
    private static func codexStreamPlan(
        for session: AgentSession,
        in project: Project
    ) -> AgentLaunchPlan {
        var overrides = ShellCommand()
        appendCodexConversationOverrides(for: session, to: &overrides)
        var hookFlags = ShellCommand()
        appendCodexHookFlags(for: session, to: &hookFlags)
        let command = CodexLaunchCommand.appServer(model: session.model,
            conversationOverrides: overrides, permissionMode: permissionMode(for: session),
            hookFlags: hookFlags)

        return launchPlan(
            route: routed(command, for: session, brokersPermissions: true),
            in: project.folderPath,
            resumeState: session.resumeState
        )
    }

    /// Grok exposes the Agent Client Protocol over newline-delimited JSON-RPC. The stream
    /// wrapper owns the ACP initialize/session handshake; the launch only selects the supported
    /// stdio transport and any model the conversation already pinned.
    private static func grokStreamPlan(
        for session: AgentSession,
        in project: Project
    ) -> AgentLaunchPlan {
        // The same mode flag the terminal launch states; `ACPLaunchCommand.grok` says why.
        let command = ACPLaunchCommand.grok(model: session.model,
                                            permissionMode: permissionMode(for: session))

        return launchPlan(
            route: routed(command, for: session),
            in: project.folderPath,
            resumeState: session.resumeState
        )
    }

    /// Cursor exposes the same Agent Client Protocol over `cursor-agent acp`, a hidden
    /// subcommand that takes no options of its own — everything else the CLI configures is a
    /// *global* placed before it, and the ACP session carries its own cwd, MCP servers, modes
    /// and model over the wire. So the launch line is the shortest of the three: the executable
    /// and the subcommand, plus whatever `routed` adds for the MCP bridge.
    ///
    /// No model flag, no permission mode: Cursor states the model inside `session/new` in one of
    /// two mutually exclusive id spaces, and its execution modes are a different axis from
    /// Threading's six.
    ///
    /// The two environment entries are not decoration. `authenticate` over ACP opens the user's
    /// browser, and the CLI reaches for it whenever it decides it needs a login — from a native
    /// app, mid-conversation. `BROWSER=/usr/bin/true` and `NO_OPEN_BROWSER=1` are what made the
    /// original measurements safe to run, and a shipping launch has more reason to set them, not
    /// less. They are the plan's own environment because a native launch spawns the child
    /// directly and has no shell words to put them in.
    private static func cursorStreamPlan(
        for session: AgentSession,
        in project: Project
    ) -> AgentLaunchPlan {
        let command = ACPLaunchCommand.cursor()

        return launchPlan(
            route: routed(command, for: session),
            in: project.folderPath,
            resumeState: session.resumeState,
            environmentOverrides: AgentDefaults.cursorLaunchEnvironment
        )
    }

    /// Antigravity serves the same protocol from `agy acp`. Like Cursor's, the line is the
    /// executable and the subcommand: the session carries cwd, MCP servers, model and thinking
    /// level over the wire, and the managed store adds the update opt-out.
    ///
    /// No browser override: measured unauthenticated, `session/new` answers
    /// `-32000 Authentication required` without reaching for a browser, and Threading never
    /// sends ACP `authenticate`.
    private static func antigravityStreamPlan(
        for session: AgentSession,
        in project: Project
    ) -> AgentLaunchPlan {
        launchPlan(
            route: routed(ACPLaunchCommand.antigravity(), for: session),
            in: project.folderPath,
            resumeState: session.resumeState
        )
    }

    /// Builds a one-shot, headless `codex exec` run used for background research — icon
    /// discovery today. Project folders do not have to be Git repositories, so the run
    /// explicitly skips Codex's repository preflight; the read-only sandbox remains the
    /// authority that bounds what the helper may do.
    ///
    /// Routed to the default account (research belongs to a project, not any session — the
    /// same `env -u` rule as `routed`), sandboxed read-only because research must
    /// not write, and with reasoning effort turned down: the answer is a look-up, not a
    /// plan. No MCP flags — a run with no terminal has no panel to reach.
    static func codexResearchPlan(in folder: String, prompt: String) -> AgentLaunchPlan {
        var command = ShellCommand()
        // `env -u`, not a bare command: a login shell may export an override, which would
        // otherwise route research at whichever account that names.
        command.append(word: "env")
        if let accountKey = AgentKind.codex.accountEnvironmentKey {
            command.append(flag: "-u", value: accountKey)
        }
        appendManagedCodexInvocation(to: &command)
        appendCodexConfigOverride(
            AgentDefaults.codexReasoningEffortKey,
            string: AgentDefaults.codexResearchReasoningEffort,
            to: &command
        )
        // Fixed, and not a permission mode: research belongs to a project rather than to any
        // session, so there is no conversation whose posture it could follow.
        command.append(
            flag: AgentDefaults.codexSandboxFlag,
            value: AgentDefaults.codexSandboxReadOnly
        )
        command.append(word: "exec")
        command.append(flag: "--json")
        command.append(flag: AgentDefaults.codexSkipGitRepoCheckFlag)
        command.append(operand: prompt)

        return launchPlan(command: command, in: folder, resumeState: .unavailable)
    }

    /// Starts a short-lived app-server against exactly one Codex login, without a conversation.
    ///
    /// Account-level operations must not borrow a live chat's process: Usage exists with no
    /// session open, and a session may be routed to a different login. The shared routing prefix
    /// also clears an inherited `CODEX_HOME` for the default account, which is the identity
    /// guarantee a destructive account operation needs.
    static func codexAccountAppServerPlan(for account: AgentAccount) -> AgentLaunchPlan {
        precondition(account.provider.supports(.bankedUsageReset))
        var command = ShellCommand()
        appendManagedCodexInvocation(to: &command)
        command.append(word: "app-server")
        command.append(flag: "--listen", value: "stdio://")

        var routed = AgentAccountRouting.prefix(for: .codex, account: account)
        routed.append(contentsOf: command)
        return launchPlan(
            command: routed,
            in: FileManager.default.temporaryDirectory.path,
            resumeState: .unavailable
        )
    }

    /// Builds the one-shot, headless run behind the AI settings search, on whichever runtime
    /// claims `.headlessResearch`.
    ///
    /// `codexResearchPlan`'s posture — no session of ours, read-only where the runtime has a
    /// sandbox to say so — but routed to the authenticated account with Threading's MCP endpoint
    /// attached and *scoped*: the endpoint belongs to an ad-hoc registration
    /// (`MCPSessionRegistry.beginAdHoc`), so the run is advertised and admitted exactly the
    /// tools it was launched for, rather than a catalogue a cheap model would spend its run
    /// reading. Claude additionally runs `--strict-mcp-config` and `--tools ''` — the opposite
    /// of a session launch, deliberately: a session must keep the user's own MCP servers and
    /// built-in tools, while a helper that reached either would be spending the user's tokens
    /// on capability the answer does not need.
    static func settingsResearchPlan(
        kind: AgentKind,
        account: AgentAccount,
        sessionID: SessionID,
        prompt: String,
        in folder: String
    ) -> AgentLaunchPlan? {
        let mcpDecision = liveMCPDecision()
        guard let command = settingsResearchCommand(
            kind: kind,
            account: account,
            prompt: prompt,
            mcpConfigPath: MCPSessionRegistry.writeConfiguration(
                for: sessionID,
                decision: mcpDecision
            ),
            binding: MCPSessionRegistry.binding(for: sessionID, decision: mcpDecision)
        ) else { return nil }

        // The research run is no session of ours, so nothing else exports the token its MCP
        // server is addressed by; it travels with the credentials, in the spawn environment.
        let routing = AgentAccountRouting.route(for: kind, account: account).credentials
        return launchPlan(
            command: command,
            in: folder,
            resumeState: .unavailable,
            credentials: AgentCredentialEnvironment(routing.entries.merging(
                [MCPDefaults.sessionTokenEnvironmentKey: MCPSessionRegistry.token(for: sessionID)]
            ) { routed, _ in routed })
        )
    }

    /// Internal for the tests: the command line is the contract with two CLIs, and the
    /// capability pairing test proves a plan exists exactly where `.headlessResearch` is
    /// claimed. The MCP config path (Claude) and the server binding (Codex) arrive as parameters
    /// so the pairing holds without a live listener — and, since the binding is a value rather
    /// than a URL, so does the stdio form without a live helper.
    static func settingsResearchCommand(
        kind: AgentKind,
        account: AgentAccount,
        prompt: String,
        mcpConfigPath: String?,
        binding: MCPServerBinding?
    ) -> ShellCommand? {
        guard kind.supports(.headlessResearch), account.provider == kind else { return nil }

        var command = AgentAccountRouting.prefix(for: kind, account: account)

        switch kind {
        case .claude:
            guard let mcpConfigPath else { return nil }
            command.append(word: AgentDefaults.claudeExecutable)
            command.append(
                flag: AgentDefaults.claudeModelFlag,
                value: AgentDefaults.claudeResearchModel
            )
            command.append(flag: "--print")
            command.append(flag: "--output-format", value: "json")
            // No built-in tools: the answer is a look-up in the catalogue the MCP tool
            // returns, not filesystem work.
            command.append(flag: "--tools", value: "")
            command.append(flag: "--mcp-config", value: mcpConfigPath)
            command.append(flag: "--strict-mcp-config")
            command.append(
                flag: "--allowedTools",
                value: MCPDefaults.allowedToolName(MCPBuiltInTool.listSettings.rawValue)
            )

        case .codex:
            guard let binding else { return nil }
            appendManagedCodexInvocation(to: &command)
            appendCodexConfigOverride(
                AgentDefaults.codexReasoningEffortKey,
                string: AgentDefaults.codexResearchReasoningEffort,
                to: &command
            )
            command.append(
                flag: AgentDefaults.codexSandboxFlag,
                value: AgentDefaults.codexSandboxReadOnly
            )
            let server = "mcp_servers.\(MCPDefaults.serverName)"
            let tool = MCPBuiltInTool.listSettings.rawValue
            appendCodexServerAddress(binding, under: server, to: &command)
            appendCodexConfigOverride(
                "\(server).enabled_tools",
                tomlValue: tomlArray([tool]),
                to: &command
            )
            appendCodexConfigOverride(
                "\(server).tools.\(tool).approval_mode",
                string: "approve",
                to: &command
            )
            command.append(word: "exec")
            command.append(flag: "--json")
            command.append(flag: AgentDefaults.codexSkipGitRepoCheckFlag)

        case .grok, .openCode, .cursor, .antigravity:
            // `.headlessResearch` is not granted here; the guard above already refused.
            return nil
        }

        command.append(operand: prompt)
        return command
    }

    /// The poke as something runnable: `usageWindowPokeCommand` inside a login shell, in a
    /// scratch directory so no project's instructions or MCP configuration is loaded into a run
    /// whose entire purpose is to be as small as possible.
    static func usageWindowPokePlan(
        kind: AgentKind,
        account: AgentAccount,
        in folder: String = FileManager.default.temporaryDirectory.path
    ) -> AgentLaunchPlan? {
        guard let command = usageWindowPokeCommand(kind: kind, account: account) else {
            return nil
        }
        // A token login's window has to be opened with its token: its browser sign-in may long
        // have expired, and a poke that cannot authenticate opens nothing.
        return launchPlan(
            command: command,
            in: folder,
            resumeState: .unavailable,
            credentials: AgentAccountRouting.route(for: kind, account: account).credentials
        )
    }

    /// Builds the one-shot run that opens an account's usage window: the smallest legal message
    /// this runtime can be asked to answer, on the account the user named.
    ///
    /// Three properties matter and each is a flag here. It runs on the **named account**, not
    /// the default one, because a window belongs to a login and poking the wrong one buys
    /// nothing. It carries **no context**: no MCP servers, no tools, and a working directory the
    /// caller sets to a scratch path, so nothing loads a `CLAUDE.md` or a tool catalogue whose
    /// input tokens would be charged to the weekly limit this feature exists to protect. And it
    /// asks for the **cheapest model**, since the reply is discarded and only the timestamp is
    /// wanted.
    ///
    /// Nil unless the runtime claims `.anchoredUsageWindow`. That is the whole provider gate:
    /// the day Codex's window is measured to be anchored, granting the flag turns this on there
    /// with the branch below already written.
    static func usageWindowPokeCommand(
        kind: AgentKind,
        account: AgentAccount
    ) -> ShellCommand? {
        guard kind.supports(.anchoredUsageWindow), account.provider == kind else { return nil }

        var command = AgentAccountRouting.prefix(for: kind, account: account)

        switch kind {
        case .claude:
            command.append(word: AgentDefaults.claudeExecutable)
            command.append(flag: AgentDefaults.claudeModelFlag, value: AgentDefaults.claudePokeModel)
            command.append(flag: "--print")
            // The research run's own posture, minus the one MCP server it needed: a poke reads
            // nothing, so every tool it could reach is a tool it would be charged to describe.
            command.append(flag: "--tools", value: "")
            command.append(flag: "--strict-mcp-config")

        case .codex:
            appendManagedCodexInvocation(to: &command)
            command.append(
                flag: AgentDefaults.codexSandboxFlag,
                value: AgentDefaults.codexSandboxReadOnly
            )
            command.append(word: "exec")
            command.append(flag: AgentDefaults.codexSkipGitRepoCheckFlag)

        case .grok, .openCode, .cursor, .antigravity:
            // `.anchoredUsageWindow` is not granted here; the guard above already refused.
            return nil
        }

        command.append(operand: AgentDefaults.usageWindowPokePrompt)
        return command
    }

    /// The renewal as something runnable: `usageRenewalCommand` in a scratch directory, like
    /// the poke, so no project's instructions or MCP configuration is loaded into it.
    static func usageRenewalPlan(
        kind: AgentKind,
        account: AgentAccount,
        in folder: String = FileManager.default.temporaryDirectory.path
    ) -> AgentLaunchPlan? {
        guard let command = usageRenewalCommand(kind: kind, account: account) else { return nil }
        return launchPlan(
            command: command,
            in: folder,
            resumeState: .unavailable,
            credentials: AgentAccountRouting.route(for: kind, account: account).credentials
        )
    }

    /// Builds the one-shot run that asks a login's own CLI for its usage, which renews the
    /// login's token the CLI's own way and rewrites the reading Threading falls back on.
    ///
    /// It runs on the **named account**, because the token being renewed is that login's. It
    /// asks for no model turn, so it spends nothing, and it **keeps no session**, so the run
    /// leaves no conversation behind to be listed or imported. No tools and no MCP servers, as
    /// for the poke: the CLI would start them for a run that never uses them.
    ///
    /// Nil unless the runtime claims `.usageQueryRenewsLogin`.
    static func usageRenewalCommand(
        kind: AgentKind,
        account: AgentAccount
    ) -> ShellCommand? {
        guard kind.supports(.usageQueryRenewsLogin), account.provider == kind else { return nil }

        var command = AgentAccountRouting.prefix(for: kind, account: account)

        switch kind {
        case .claude:
            command.append(word: AgentDefaults.claudeExecutable)
            command.append(flag: "--print")
            command.append(flag: AgentDefaults.claudeNoSessionPersistenceFlag)
            command.append(flag: "--tools", value: "")
            command.append(flag: "--strict-mcp-config")
            command.append(operand: AgentDefaults.claudeUsageCommand)
            return command

        case .codex, .grok, .openCode, .cursor, .antigravity:
            // `.usageQueryRenewsLogin` is not granted here; the guard above already refused.
            return nil
        }
    }

    /// Appends flags registering Threading's own MCP server when one is available.
    ///
    /// Each launch receives a URL carrying the session's token — that URL is what lets a tool
    /// call find the right display panel. Claude takes it through a per-session JSON config;
    /// Codex takes equivalent one-off TOML overrides, preserving the user's own MCP servers.
    ///
    /// Deliberately not `--strict-mcp-config`: that would suppress the user's own MCP servers
    /// for every session Threading launches, which is a much larger change than adding one.
    ///
    /// Exact known Threading tool identities are pre-approved, including Manager tools whose
    /// grant may arrive while the process runs. Later plugin tools remain discoverable and use
    /// the provider's default approval policy. The MCP server owns live visibility and
    /// re-authorizes every call. Tools that need finer
    /// trust boundaries enforce them in the app: in particular, browser access is origin-gated
    /// and form submissions are confirmed because WKWebView may hold credentials the shell does
    /// not.
    private static func appendMCPFlags(for session: AgentSession, to command: inout ShellCommand) {
        appendMCPFlags(
            for: session,
            to: &command,
            decision: liveMCPDecision()
        )
    }

    /// Internal seam for launch-contract tests. The decision is already a main-actor snapshot;
    /// production resolves it once in the wrapper above.
    static func appendMCPFlags(
        for session: AgentSession,
        to command: inout ShellCommand,
        decision mcpDecision: MCPBridgeDecision
    ) {
        // These names preapprove known tools; they must not become a fixed visibility filter.
        // A native plugin can load after this process starts. The server's live tools/list and
        // dispatch admission own visibility and authority, including later Manager grants.
        let launchTools = MCPToolCatalog.providerLaunchToolNames
        guard !launchTools.isEmpty else { return }

        switch session.kind {
        case .claude:
            guard let configPath = MCPSessionRegistry.writeConfiguration(
                for: session.id,
                decision: mcpDecision
            ) else {
                return
            }

            command.append(flag: "--mcp-config", value: configPath)
            command.append(
                flag: "--allowedTools",
                value: MCPDefaults.allowedToolsArgument(launchTools)
            )

        case .codex:
            guard let binding = MCPSessionRegistry.binding(
                for: session.id,
                decision: mcpDecision
            ) else {
                return
            }

            let server = "mcp_servers.\(MCPDefaults.serverName)"

            appendCodexServerAddress(binding, under: server, to: &command)
            for tool in launchTools {
                appendCodexConfigOverride(
                    "\(server).tools.\(tool).approval_mode",
                    string: "approve",
                    to: &command
                )
            }

        case .grok, .openCode, .cursor, .antigravity:
            // Do not rewrite any of these runtimes' persistent configuration. OpenCode's TUI
            // server has a dynamic MCP endpoint, but Threading does not own that server
            // lifecycle yet; Grok's equivalent per-TUI contract remains unmeasured. Grok and
            // Cursor both receive Threading's endpoint the honest way instead — in the
            // `mcpServers` array of their ACP `session/new`, which touches nothing on disk.
            break

        }
    }

    /// Resolves one explicit transport snapshot at the launch composition boundary.
    private static func liveMCPDecision() -> MCPBridgeDecision {
        MCPBridgeDecision.live(
            settings: .shared,
            server: .shared,
            bundle: .main
        )
    }

    /// Names the MCP server's address under `mcp_servers.<name>`, in whichever of Codex's two
    /// documented shapes this launch resolved to.
    ///
    /// Codex's `mcp_servers` table takes either a `url` (Streamable HTTP) or a `command` plus
    /// `args` (stdio). They are alternatives, not a pair: a table carrying both would be asking
    /// Codex to decide which of two addresses this session is at, so the stdio form writes no
    /// `url` at all.
    ///
    /// **Neither form carries the session token.** These overrides are `codex` arguments, and a
    /// process's arguments are readable by every user on the Mac for as long as it runs. The
    /// token instead reaches Codex in its environment (`THREADING_SESSION_TOKEN`, which every
    /// launch through `routed` or `settingsResearchPlan` sets) and Codex passes it on from there:
    /// to the shared HTTP endpoint as an `Authorization: Bearer` header through
    /// `bearer_token_env_var`, and to the stdio bridge's environment through `env_vars` (Codex
    /// hands a stdio server only a short allowlist otherwise). Both keys are Codex's documented
    /// `mcp_servers` fields, verified against `codex mcp add --bearer-token-env-var`.
    private static func appendCodexServerAddress(
        _ binding: MCPServerBinding,
        under server: String,
        to command: inout ShellCommand
    ) {
        switch binding {
        case .http(let url):
            appendCodexConfigOverride("\(server).url", string: MCPSessionRegistry.bearerEndpointURL(from: url),
                                      to: &command)
            appendCodexConfigOverride(
                "\(server).bearer_token_env_var",
                string: MCPDefaults.sessionTokenEnvironmentKey,
                to: &command
            )
        case .stdio(let invocation):
            appendCodexConfigOverride("\(server).command", string: invocation.command, to: &command)
            appendCodexConfigOverride(
                "\(server).args",
                tomlValue: tomlArray(invocation.arguments),
                to: &command
            )
            appendCodexConfigOverride(
                "\(server).env_vars",
                tomlValue: tomlArray([MCPDefaults.sessionTokenEnvironmentKey]),
                to: &command
            )
        }
    }

    /// A one-run Codex config override. Values are TOML inside a shell-quoted argument.
    private static func appendCodexConfigOverride(
        _ key: String,
        string value: String,
        to command: inout ShellCommand
    ) {
        appendCodexConfigOverride(key, tomlValue: tomlString(value), to: &command)
    }

    private static func appendCodexConfigOverride(
        _ key: String,
        tomlValue: String,
        to command: inout ShellCommand
    ) {
        command.append(flag: AgentDefaults.codexConfigFlag, value: "\(key)=\(tomlValue)")
    }

    /// Starts one Codex invocation under the update policy Threading now owns.
    ///
    /// Codex documents `check_for_update_on_startup = false` for centrally managed updates.
    /// Threading performs that check itself and offers the provider-authored updater in a visible
    /// terminal, so leaving Codex's own checker enabled produces a second, blocking menu inside
    /// every restored TUI — including sessions nobody opened this launch. A one-run override
    /// keeps the user's `config.toml` untouched and also covers native and headless processes,
    /// whose protocol streams must never acquire unsolicited startup output.
    private static func appendManagedCodexInvocation(to command: inout ShellCommand) {
        command.append(contentsOf: CodexLaunchCommand.invocation())
    }

    /// A TOML array of basic strings, for the two list-valued `mcp_servers` keys.
    private static func tomlArray(_ values: [String]) -> String {
        "[\(values.map(tomlString).joined(separator: ","))]"
    }

    /// A TOML basic-string literal for values supplied through Codex's `--config` flag.
    private static func tomlString(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
        return "\"\(escaped)\""
    }

    /// Builds the `env` prefix that routes the launch to the session's account.
    ///
    /// The default account explicitly *clears* the variable rather than leaving it unset:
    /// the login shell may export an override, and a bare invocation would then silently
    /// run against the wrong account.
    private static func routed(
        _ command: ShellCommand,
        for session: AgentSession,
        brokersPermissions: Bool = false,
        rendersTerminalUI: Bool = false
    ) -> AgentAccountRouting.Route {
        var routed = ShellCommand()
        // Asked once here rather than inside each branch below: every path that states an
        // environment states this one too, and the early return has to know whether there is
        // anything to state before it decides there is no prefix to build.
        let rendererWords = rendersTerminalUI
            ? terminalRendererEnvironmentWords(fullscreen: terminalRendererAtStartup(for: session))
            : []

        if !session.kind.supportsAccounts, !session.kind.supportsThreadingBridge,
           rendererWords.isEmpty {
            return AgentAccountRouting.Route(command: command, credentials: .none)
        }

        if !session.kind.supportsAccounts {
            routed.append(word: "env")
            appendHookEnvironment(
                for: session,
                brokersPermissions: brokersPermissions,
                to: &routed
            )
            routed.append(words: rendererWords)
            routed.append(contentsOf: command)
            appendMCPFlags(for: session, to: &routed)
            return AgentAccountRouting.Route(command: routed, credentials: .none)
        }

        guard let account = AgentAccountDiscovery.account(
                  for: session.kind,
                  handle: session.accountHandle
              ) else {
            routed.append(word: "env")
            appendHookEnvironment(
                for: session,
                brokersPermissions: brokersPermissions,
                to: &routed
            )
            routed.append(words: rendererWords)
            routed.append(contentsOf: command)
            appendMCPFlags(for: session, to: &routed)
            return AgentAccountRouting.Route(command: routed, credentials: .none)
        }

        let route = AgentAccountRouting.route(for: session.kind, account: account)
        routed = route.command
        appendHookEnvironment(
            for: session,
            brokersPermissions: brokersPermissions,
            to: &routed
        )
        routed.append(words: rendererWords)
        routed.append(contentsOf: command)
        appendMCPFlags(for: session, to: &routed)
        return AgentAccountRouting.Route(command: routed, credentials: route.credentials)
    }

    /// Exports the endpoints and the session's token, which is how a hook finds its way back to
    /// the right session.
    ///
    /// Codex needs this: its `hooks.json` is shared by every session under an account, so the
    /// routing cannot live in the file. Claude is given the same variables even though its
    /// per-session settings file already embeds them, because a user's *own* hooks then work
    /// the same way under both agents. While the hook integration is enabled, the pre-rename
    /// aliases keep already-approved Codex commands runnable without rewriting their text and
    /// invalidating Codex's trust hash.
    ///
    /// The socket word does not depend on the port. It used to: this function returned early
    /// when the listener had none, so a session launched before the server was up got no
    /// routing variables at all. A socket path answers before any listener binds, so the token
    /// and the rendezvous are exported unconditionally and only the port word waits for a port.
    private static func appendHookEnvironment(
        for session: AgentSession,
        brokersPermissions: Bool,
        to command: inout ShellCommand
    ) {
        for word in hookEnvironmentWords(
            for: session,
            brokersPermissions: brokersPermissions,
            port: MCPServer.shared.port
        ) {
            command.append(word: word)
        }
    }

    /// The environment words shared by the terminal and native launch paths.
    ///
    /// Internal so the compatibility contract can be pinned without starting the singleton
    /// listener in a unit test; production reaches it only through `appendHookEnvironment`.
    ///
    /// `THREADING_MCP_PORT` is still exported wherever there is a port. Nothing of ours reads it
    /// any more — both hook generators moved to the socket — but a user's own hooks were told
    /// about it, so it stays until the loopback endpoint itself retires.
    static func hookEnvironmentWords(
        for session: AgentSession,
        brokersPermissions: Bool,
        port: UInt16?,
        socketPath: String = MCPBridgeLocation.socketPath
    ) -> [String] {
        guard session.kind.supportsThreadingBridge else { return [] }
        let token = MCPSessionRegistry.token(for: session.id)
        var words = [
            "\(MCPDefaults.socketEnvironmentKey)=\(socketPath)",
            "\(MCPDefaults.sessionTokenEnvironmentKey)=\(token)"
        ]
        if let port {
            words.append("\(MCPDefaults.portEnvironmentKey)=\(port)")
        }
        // Exported only for the surface that needs brokering, which is what scopes Codex's
        // shared `hooks.json` to a single surface. Absent, its `PreToolUse` entry says nothing
        // and Codex's own approval flow runs untouched.
        if brokersPermissions {
            words.append("\(MCPDefaults.brokerEnvironmentKey)=1")
        }
        return words
    }

    // MARK: - Private Methods

    /// Claude accepts a caller-supplied session identifier, so we reuse the session's
    /// own UUID and never have to discover it.
    ///
    /// Because the identifier is minted before the conversation exists, a session that
    /// exited without exchanging any messages has an identifier but no transcript.
    /// Resuming it would fail, so the launch falls back to starting fresh under the same
    /// identifier — which keeps the sidebar entry stable either way.
    private static func claudeCommand(
        for session: AgentSession,
        in project: Project,
        prompt: String?
    ) -> (ShellCommand, ResumeState) {
        var command = ShellCommand(word: AgentDefaults.claudeExecutable)
        appendModelFlag(for: session, flag: AgentDefaults.claudeModelFlag, to: &command)
        appendReasoningEffort(for: session, to: &command)
        appendPermissionMode(for: session, to: &command)
        appendAutoCompactWindow(for: session, to: &command)

        // Optional lifecycle hooks only. A terminal session raises the CLI's own permission
        // prompt, which the user can see and answer — intercepting it would replace a working
        // prompt with a second one. With reporting off, no Remote Control override, no
        // status-line override and the TUI left on the account's own theme,
        // `writeHookSettings` returns nil and the terminal launches with no settings file.
        //
        // An unattended automation run is the exception to both halves: nobody is there to
        // answer the prompt, so the broker is, and the run settles on its turn ending, so the
        // lifecycle report is not optional for it.
        let brokered = brokersTerminalRun(session)
        if let settingsPath = MCPSessionRegistry.writeHookSettings(
            for: session.id,
            brokersPermissions: brokered,
            reportsLifecycle: AppSettings.shared.reportsClaudeLifecycleEvents || brokered,
            remoteControl: remoteControlAtStartup(for: session),
            fastMode: fastModeAtStartup(for: session),
            statusLineOverride: statusLineOverride(for: session, in: project),
            theme: terminalTheme(for: session),
            mailNotices: MailNoticeHook.isWanted(for: session.kind),
            idleMailWake: session.kind.supports(.rewakingMailHooks)
        ) {
            command.append(flag: "--settings", value: settingsPath)
        }

        if let fork = claudeForkFlags(for: session, in: project) {
            command.append(contentsOf: fork.flags)
            appendLaunchName(for: session, to: &command)
            appendPrompt(prompt, to: &command)
            return (command, .resumable(fork.sessionID))
        }

        if let existingID = session.resumeState.transcriptID,
           ClaudeTranscript.exists(sessionID: existingID, for: session, in: project) {
            // No prompt on resume: the conversation already has its opening.
            command.append(flag: "--resume", value: existingID.rawValue)
            return (command, .resumable(existingID))
        }

        // A session that has run before and still has no transcript is worth one line, because
        // the fallthrough below is about to relaunch with `--session-id` naming an identifier
        // Claude may already hold — which it refuses, exiting 1 within a second. That is what a
        // Resume button doing nothing looks like from outside, and the wrong-slug bug that
        // caused it was invisible for exactly as long as this path stayed silent.
        if session.hasLaunched, let existingID = session.resumeState.transcriptID {
            let searched = ClaudeTranscript.projectSlugs(forPath: project.folderPath)
                .joined(separator: " or ")
            ThreadingLogger.agent.warning(
                """
                Session \(session.id.uuidString, privacy: .public) has run before but no \
                transcript for \(existingID.rawValue, privacy: .public) was found under \
                \(searched, privacy: .public); \
                launching fresh
                """
            )
        }

        let mintedID = session.resumeState.transcriptID
            ?? TranscriptID(session.id.uuidString.lowercased())
        command.append(flag: "--session-id", value: mintedID.rawValue)
        appendLaunchName(for: session, to: &command)
        appendPrompt(prompt, to: &command)

        return (command, .resumable(mintedID))
    }

    /// The two Claude command lines a remote execution host chooses between, before any routing.
    ///
    /// A remote launch cannot ask this Mac whether the transcript exists — it lives on the host —
    /// so both are composed and the host's own shell picks one (`RemoteAgentLaunch`). What is
    /// deliberately absent is everything Mac-side that `claudeCommand` adds: account routing names
    /// this Mac's config directories, and the settings and MCP files are written on the host by the
    /// launch rather than on this Mac.
    ///
    /// `integration` is the host-side half of slice 4: the paths of the settings and MCP files the
    /// launch writes on the host, and the tools it pre-approves (`RemoteAgentLaunch`).
    static func remoteClaudeCommands(
        for session: AgentSession,
        prompt: String?,
        integration: RemoteAgentIntegrationFlags = RemoteAgentIntegrationFlags()
    ) -> (resume: ShellCommand, fresh: ShellCommand, transcriptID: TranscriptID) {
        var integrationFlags = ShellCommand()
        if let settingsPath = integration.settingsPath {
            integrationFlags.append(flag: "--settings", value: settingsPath)
        }
        if let mcpConfigPath = integration.mcpConfigPath,
           !integration.allowedTools.isEmpty || !integration.extraAllowedToolNames.isEmpty {
            integrationFlags.append(flag: "--mcp-config", value: mcpConfigPath)
            let allowed = ([MCPDefaults.allowedToolsArgument(integration.allowedTools)] + integration.extraAllowedToolNames)
                .filter { !$0.isEmpty }.joined(separator: ",")
            integrationFlags.append(flag: "--allowedTools", value: allowed)
        }
        // The portable pair states the window itself; this host's half is remembering it.
        LaunchedAutoCompactWindows.record(session.autoCompactWindow, for: session.id)
        return ClaudeLaunchCommand.terminalPair(
            for: session, executable: AgentDefaults.claudeExecutable,
            permissionMode: permissionMode(for: session), prompt: prompt,
            integrationFlags: integrationFlags
        )
    }

    /// The launch that makes a **side chat**: resume the *parent's* conversation, but write
    /// the turns somewhere new.
    ///
    /// `--fork-session` copies the parent's context into a fresh transcript and leaves the
    /// parent's own file untouched, which is what lets a side chat run *beside* a live
    /// session rather than fighting it for one transcript. `--session-id` is honoured
    /// alongside it (measured), so the child's identifier is minted here exactly like any
    /// other Claude session and never has to be discovered afterwards.
    ///
    /// Returns nil — leaving the caller's ordinary resume-or-fresh path to run — unless this
    /// is a side chat's *first* launch and the parent really has a conversation to fork. The
    /// fork happens once: from the second launch the child owns its own transcript and is
    /// resumed like anything else, which is why `hasLaunched` gates it.
    /// The session a side chat should fork from, or nil when this launch is an ordinary one.
    ///
    /// Read from the project's own records rather than the store, which is both the smaller
    /// dependency and the true one: `ProjectStore.addSideChat` puts a fork in its parent's
    /// project, because a fork resumes the parent's transcript and that is found through the
    /// project's folder.
    ///
    /// Nil once the child `hasLaunched`, since the fork is a birth rather than a mode — from
    /// its second launch a side chat owns a transcript of its own and resumes like anything
    /// else.
    static func forkParent(for session: AgentSession, in project: Project) -> AgentSession? {
        guard session.kind.supportsForking,
              !session.hasLaunched,
              let parentID = session.forkedFrom else { return nil }

        return project.sessions.first { $0.id == parentID && $0.resumeState.isResumable }
    }

    /// Returns the flags and the child's identifier, so both surfaces can compose them into
    /// their own command — the terminal adds an opening prompt, the stream adds its
    /// transport flags.
    private static func claudeForkFlags(
        for session: AgentSession,
        in project: Project
    ) -> (flags: ShellCommand, sessionID: TranscriptID)? {
        guard let parent = forkParent(for: session, in: project),
              let parentAgentID = parent.resumeState.transcriptID,
              ClaudeTranscript.exists(sessionID: parentAgentID, for: parent, in: project)
        else { return nil }

        let mintedID = session.resumeState.transcriptID
            ?? TranscriptID(session.id.uuidString.lowercased())
        var flags = ShellCommand()
        flags.append(flag: "--resume", value: parentAgentID.rawValue)
        flags.append(flag: "--fork-session")
        flags.append(flag: "--session-id", value: mintedID.rawValue)

        return (flags, mintedID)
    }

    /// Adds `--name` only when the user has explicitly renamed the session.
    ///
    /// The flag marks the conversation custom-titled in the CLI, which stops it generating
    /// its own `ai-title` (measured: 9 of 10 transcripts launched under a default name held
    /// none) — so anything less deliberate than the user's own choice would switch off the
    /// agent-naming signal the sidebar prefers, and echo the fallback back as the terminal
    /// title on top of it.
    private static func appendLaunchName(
        for session: AgentSession,
        to command: inout ShellCommand
    ) {
        guard let name = session.launchName else { return }
        command.append(flag: "--name", value: name)
    }

    /// Adds the model flag when the session does not use the CLI's default.
    private static func appendModelFlag(
        for session: AgentSession,
        flag: String,
        to command: inout ShellCommand
    ) {
        guard let model = session.model, !model.isEmpty else { return }
        command.append(flag: flag, value: model)
    }

    /// Emits only values the selected model's provider-owned catalog publishes.
    ///
    /// Claude exposes a session-level CLI flag. Codex exposes the equivalent as a config
    /// override. Providers without a catalog and launch contract can still persist no value,
    /// so they deliberately reach neither branch.
    private static func appendReasoningEffort(
        for session: AgentSession,
        to command: inout ShellCommand
    ) {
        guard let effort = session.reasoningEffort, !effort.isEmpty else { return }

        let account = AgentAccountDiscovery.account(
            for: session.kind,
            handle: session.accountHandle
        )
        let model = session.model ?? AgentModels.defaultModel(
            for: session.kind,
            account: account
        )
        switch session.kind {
        case .claude:
            guard AgentDefaults.claudeReasoningEfforts.contains(effort) else { return }
            command.append(flag: AgentDefaults.claudeEffortFlag, value: effort)
        case .codex:
            let option = AgentModels.option(
                identifier: model,
                for: session.kind,
                account: account
            )
            // Existing records outlive the cache that originally validated them. Preserve a
            // saved choice when metadata is unavailable; when the current catalog knows the
            // levels, it is authoritative and stale values are dropped.
            guard option?.reasoningLevels.isEmpty != false
                    || option?.supports(reasoningEffort: effort) == true
            else { return }
            appendCodexConfigOverride(
                AgentDefaults.codexReasoningEffortKey,
                string: effort,
                to: &command
            )
        case .antigravity:
            // `agy` validates the pair and refuses a level the model does not offer ("invalid
            // model selection"), so only a level this catalog lists for the model is stated.
            guard AgentModels.option(identifier: model, for: session.kind, account: account)?
                .supports(reasoningEffort: effort) == true
            else { return }
            command.append(flag: AgentDefaults.antigravityEffortFlag, value: effort)
        case .grok, .openCode, .cursor:
            break
        }
    }

    /// Claude, Codex, and Grok take an opening prompt as a trailing positional argument — which is why it
    /// goes in as `ShellCommand`'s operand rather than as another word: see the note there for
    /// what a prompt beginning with `-` did to the launch.
    private static func appendPrompt(_ prompt: String?, to command: inout ShellCommand) {
        guard let prompt, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        command.append(operand: prompt)
    }

    /// Codex assigns its own session identifier, so a fresh launch takes no flag and
    /// the identifier is recovered afterwards by `CodexSessionDiscovery`.
    private static func codexCommand(
        for session: AgentSession,
        prompt: String?,
        attachesToServer: Bool
    ) -> (ShellCommand, ResumeState) {
        var overrides = ShellCommand()
        appendCodexConversationOverrides(for: session, to: &overrides)
        let mode = permissionMode(for: session)
        var hooks = ShellCommand()
        appendCodexHookFlags(for: session, to: &hooks)
        return CodexLaunchCommand.terminal(
            model: session.model,
            conversationOverrides: overrides,
            permissionMode: mode,
            hookFlags: hooks,
            resumeState: session.resumeState,
            prompt: prompt,
            attachesToServer: attachesToServer
        )
    }

    /// Why this session's conversation must not be reopened, or nil to go ahead.
    ///
    /// Returns the failure rather than a bool so the caller that *reports* it — the launch path,
    /// which records a `.preflight` `SessionLaunchFailure` — says the same thing the process
    /// would have said, worked out in one place.
    ///
    /// Provider-neutral: `TranscriptResumeHealth` decides what "unusable" means per runtime, and
    /// answers `usable` for every runtime that has no such check.
    static func resumeRefusal(
        for session: AgentSession,
        in project: Project
    ) -> SessionLaunchFailure? {
        guard session.resumeState.transcriptID != nil,
              let url = SessionTranscript.existingURL(for: session, in: project),
              case .unusable(let reason, let cause) = TranscriptResumeHealth.verdict(
                for: url,
                kind: session.kind
              )
        else { return nil }

        return SessionLaunchFailure(
            origin: .preflight,
            summary: reason,
            transcriptPath: url.path,
            knownCause: cause
        )
    }

    /// OpenCode's interactive TUI resumes with `--session <ses_…>`. A fresh invocation creates
    /// its own identifier, which `OpenCodeSessionDiscovery` reads back from the CLI's supported
    /// JSON session listing. Unlike Claude and Codex, the opening is a named `--prompt` value,
    /// not a positional operand.
    private static func openCodeCommand(
        for session: AgentSession,
        prompt: String?
    ) -> (ShellCommand, ResumeState) {
        var command = ShellCommand(word: AgentDefaults.openCodeExecutable)
        appendModelFlag(for: session, flag: AgentDefaults.openCodeModelFlag, to: &command)

        if let existingID = session.resumeState.transcriptID {
            command.append(flag: "--session", value: existingID.rawValue)
            return (command, .resumable(existingID))
        }

        if session.isCrossProviderContinuation,
           session.kind.supports(.openingFileAttachments) {
            command.append(
                flag: "--file",
                value: ConversationHandoffStore.url(for: session.id).path
            )
        }

        if let prompt, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            command.append(flag: "--prompt", value: prompt)
        }
        return (command, .awaitingIdentifier)
    }

    /// Antigravity's terminal is `agy` itself. It resumes with `--conversation <id>`, the same id
    /// ACP mints, so a conversation opened in Chat continues here and the reverse (§6.11). It
    /// cannot be handed an id for a new conversation — `--conversation <new uuid>` answers "not
    /// found" — so a fresh launch is recovered afterwards by `AntigravitySessionDiscovery`. Model
    /// and thinking level are `--model` and `--effort` in the bare ids Chat sends as
    /// `session/set_model`, and the opening runs as the first turn through
    /// `--prompt-interactive`, a named value like OpenCode's `--prompt`.
    private static func antigravityCommand(
        for session: AgentSession,
        prompt: String?
    ) -> (ShellCommand, ResumeState) {
        var command = ShellCommand(word: AgentDefaults.antigravityExecutable)
        appendModelFlag(for: session, flag: AgentDefaults.antigravityModelFlag, to: &command)
        appendReasoningEffort(for: session, to: &command)
        appendPermissionMode(for: session, to: &command)

        if let existingID = session.resumeState.transcriptID {
            command.append(flag: AgentDefaults.antigravityConversationFlag, value: existingID.rawValue)
            return (command, .resumable(existingID))
        }

        if let prompt, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            command.append(flag: AgentDefaults.antigravityInitialPromptFlag, value: prompt)
        }
        return (command, .awaitingIdentifier)
    }

    /// Grok accepts a caller-supplied UUID for a new interactive conversation and a positional
    /// opening prompt. A resume names that same UUID with `--resume`; the opening is never
    /// replayed. These flags were measured against Grok 0.2.118 rather than inferred from its
    /// headless `--single` mode.
    private static func grokCommand(
        for session: AgentSession,
        prompt: String?
    ) -> (ShellCommand, ResumeState) {
        var command = ShellCommand(word: AgentDefaults.grokExecutable)
        appendModelFlag(for: session, flag: AgentDefaults.grokModelFlag, to: &command)
        appendPermissionMode(for: session, to: &command)

        if let existingID = session.resumeState.transcriptID {
            command.append(flag: "--resume", value: existingID.rawValue)
            return (command, .resumable(existingID))
        }

        let mintedID = TranscriptID(session.id.uuidString.lowercased())
        command.append(flag: "--session-id", value: mintedID.rawValue)
        appendPrompt(prompt, to: &command)
        return (command, .awaitingIdentifier)
    }

    /// Maps Threading's per-conversation reasoning and Fast choices onto Codex's launch
    /// configuration.
    ///
    /// Terminal launches consume these directly. Native app-server uses them to seed the
    /// process, then repeats the latest model, effort and service tier on `turn/start` so idle
    /// changes do not need a restart. `default` is explicit rather than omission when the user
    /// chose Standard, because omission would inherit an account configured for Fast.
    private static func appendCodexConversationOverrides(
        for session: AgentSession,
        to command: inout ShellCommand
    ) {
        appendReasoningEffort(for: session, to: &command)

        guard let fastMode = fastModeAtStartup(for: session) else { return }

        if fastMode {
            let account = AgentAccountDiscovery.account(
                for: session.kind,
                handle: session.accountHandle
            )
            let model = session.model ?? AgentModels.defaultModel(
                for: session.kind,
                account: account
            )
            let tier = AgentModels.option(
                identifier: model,
                for: session.kind,
                account: account
            )?.fastServiceTier ?? AgentDefaults.codexFastServiceTier

            appendCodexConfigOverride(
                AgentDefaults.codexServiceTierKey,
                string: tier,
                to: &command
            )
            // A deliberate Fast choice should still work when the account disabled the TUI
            // selector. Managed configuration remains authoritative over this one-run layer.
            appendCodexConfigOverride(
                AgentDefaults.codexFastModeFeatureKey,
                tomlValue: "true",
                to: &command
            )
        } else {
            appendCodexConfigOverride(
                AgentDefaults.codexServiceTierKey,
                string: AgentDefaults.codexStandardServiceTier,
                to: &command
            )
        }
    }

    /// Installs the account's lifecycle hooks and, if the user asked for it, skips the review
    /// that would otherwise stop them running.
    ///
    /// Both halves are opt-in and separate, because they are different decisions. Installing
    /// writes to a file the user owns; bypassing review lowers a security gate on *every* hook
    /// in that directory, not only ours. Installing alone is the useful safe default: the
    /// entries sit there inert until the user trusts them once in the Codex TUI, and because
    /// their text never changes, that one review holds.
    private static func appendCodexHookFlags(
        for session: AgentSession,
        to command: inout ShellCommand
    ) {
        guard AppSettings.shared.installsCodexHooks else { return }

        // Hosted tests run inside the shipping app and can build real launch plans. They must
        // not turn that read-only exercise into a write to the developer's own CODEX_HOME.
        if mayMaintainCodexHookConfiguration,
           let account = AgentAccountDiscovery.account(
            for: session.kind,
            handle: session.accountHandle
        ) {
            CodexHookInstaller.install(inCodexHome: account.configPath)
        }

        if AppSettings.shared.bypassesCodexHookTrust {
            command.append(flag: AgentDefaults.codexBypassHookTrustFlag)
        }
    }

    /// Hosted unit tests build real plans inside the shipping app and therefore resolve the
    /// developer's real accounts. They may inspect a plan but never maintain that account's
    /// persistent hook file.
    static var mayMaintainCodexHookConfiguration: Bool {
        NSClassFromString("XCTestCase") == nil
    }

    /// Resolves a local client and wraps its invocation through the shared launch adapter.
    private static func launchPlan(
        command: ShellCommand,
        in folder: String,
        resumeState: ResumeState,
        environmentOverrides: [String: String] = [:],
        credentials: AgentCredentialEnvironment = .none
    ) -> AgentLaunchPlan {
        AgentLocalLaunch.plan(
            command: command,
            in: folder,
            shell: loginShellPath,
            resumeState: resumeState,
            environmentOverrides: environmentOverrides,
            credentials: credentials
        )
    }

    /// The same, for a command `routed` has already sent to the session's account.
    private static func launchPlan(
        route: AgentAccountRouting.Route,
        in folder: String,
        resumeState: ResumeState,
        environmentOverrides: [String: String] = [:]
    ) -> AgentLaunchPlan {
        launchPlan(
            command: route.command,
            in: folder,
            resumeState: resumeState,
            environmentOverrides: environmentOverrides,
            credentials: route.credentials
        )
    }

    /// The user's login shell, used to discover the PATH for project tools. Local agent
    /// executable selection and the stable launch shell belong to AgentLocalLaunch.
    static var loginShellPath: String {
        ProcessInfo.processInfo.environment[EnvironmentKeys.shell]
            ?? ProfileStorage.shared.defaultProfile.shellPath
    }

}
