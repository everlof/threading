import Foundation
import XCTest
@testable import Threading

/// Antigravity over ACP, held to the payloads measured against `agy` 1.5.26 in the archived
/// `ANTIGRAVITY_ACP_FINDINGS.md`. Each fake agent below replays those payloads verbatim, shortened
/// only where a list was account state (models, commands).
final class AntigravityACPProfileTests: XCTestCase {

    // MARK: - Profile

    func testProfileNamesAntigravityAndAddsNothingToTheHandshake() {
        let profile = ACPProviderProfile.antigravity
        XCTAssertEqual(profile.displayName, "Antigravity")
        XCTAssertEqual(profile.diagnosticsLabel, "Antigravity ACP")
        XCTAssertEqual(profile.unknownEventPrefix, "antigravity.acp.")
        XCTAssertTrue(profile.clientCapabilitiesMeta.isEmpty)
        XCTAssertEqual(profile.initialCommandCatalog, .sessionUpdate)
        // The standard readers answer (§6.1, §6.3), so the profile adds none of its own.
        XCTAssertNil(profile.extendedModelID(["models": ["currentModelId": "gemini-4-neon-high"]]))
        XCTAssertNil(profile.initializeCommands(["_meta": ["antigravity": ["tier": true]]]))
    }

    func testOnlyTheInSessionSchedulerIsRefused() {
        let policy = AntigravityACPComposerCatalog.policy
        XCTAssertEqual(policy.identifierPrefix, "antigravity.command:")
        XCTAssertEqual(policy.hostOnlyNames, ["schedule"])
        XCTAssertTrue(policy.sessionCommandNames.isEmpty)
        XCTAssertEqual(
            policy.hostOnlyReason,
            L10n.string("Available in Antigravity's own terminal; not available in native Chat yet")
        )
    }

    // MARK: - Capabilities

    func testCapabilityRowsClaimOnlyWhatWasMeasured() {
        let kind = AgentKind.antigravity
        XCTAssertTrue(kind.supportsNativeUI)
        XCTAssertTrue(kind.supportsResume)
        XCTAssertTrue(kind.supportsThreadingBridge)
        // §6.11/§6.12: one conversation store for both surfaces, ids read back after launch.
        XCTAssertTrue(kind.supports(.terminalUI))
        XCTAssertTrue(kind.supports(.deferredSessionIdentifier))
        XCTAssertTrue(kind.supportsPermissionModes)

        XCTAssertFalse(kind.supportsForking)
        XCTAssertFalse(kind.supportsPresetSessionID)
        XCTAssertFalse(kind.supportsAccounts)
        XCTAssertFalse(kind.supports(.terminalThreadingBridge))
        XCTAssertFalse(kind.supports(.transcriptReplay))
        XCTAssertFalse(kind.supports(.headlessResearch))

        XCTAssertNil(kind.accountEnvironmentKey)
        XCTAssertEqual(kind.executableName, "agy")
        XCTAssertEqual(kind.displayName, "Antigravity")
    }

    @MainActor
    func testBothSurfacesAreOfferedBecauseTheyShareOneConversation() {
        XCTAssertFalse(AgentSession(kind: .antigravity, title: "Terminal", usesNativeUI: false).usesNativeUI)
        XCTAssertTrue(AgentSession(kind: .antigravity, title: "Chat", usesNativeUI: true).usesNativeUI)
        XCTAssertTrue(SessionSurfaceTogglePresentation.canSwitchSurface(.antigravity))
    }

    // MARK: - Choices

    func testTheCatalogIsTheMeasuredModelsWithTheirOwnThinkingLevels() {
        let models = AgentModels.options(for: .antigravity, account: nil)
        XCTAssertEqual(models.map(\.identifier), [
            "gemini-4-neon", "gemini-4-carbon", "gemini-4-hydrogen",
            "gemini-pro-orchestrator-neon", "gemini-pro-orchestrator", "gemini-pro-orchestrator-argon",
            "claude-opus-5-5", "claude-sonnet-5-5"
        ])
        let neon = models[0], carbon = models[1]
        XCTAssertEqual(neon.displayName, "Gemini 4 Neon")
        XCTAssertEqual(neon.reasoningLevels.map(\.effort), ["low", "medium", "high", "xhigh"])
        XCTAssertEqual(neon.defaultReasoningLevel, "high")
        // `agy` refuses xhigh on Carbon with -32602 (§6.10), so the catalog never offers it.
        XCTAssertFalse(carbon.supports(reasoningEffort: "xhigh"))
        XCTAssertTrue(models[3].reasoningLevels.isEmpty)
        XCTAssertEqual(AgentModels.defaultModel(for: .antigravity, account: nil), "gemini-4-neon")
        XCTAssertEqual(ModelName.display(for: "gemini-4-neon"), "Gemini 4 Neon")
    }

    func testEachPermissionModeHasAnAntigravityMode() {
        XCTAssertEqual(AgentPermissionMode.manual.antigravityModeID, "default")
        XCTAssertEqual(AgentPermissionMode.plan.antigravityModeID, "plan")
        XCTAssertEqual(AgentPermissionMode.acceptEdits.antigravityModeID, "accept-edits")
        XCTAssertEqual(AgentPermissionMode.auto.antigravityModeID, "auto")
        XCTAssertEqual(AgentPermissionMode.dontAsk.antigravityModeID, "default")
        XCTAssertEqual(AgentPermissionMode.bypassPermissions.antigravityModeID, "default")
        XCTAssertEqual(
            AgentPermissionMode.bypassPermissions.launchFlags(for: .antigravity),
            [AgentLaunchFlag(name: "--mode", value: "default"),
             AgentLaunchFlag(name: "--dangerously-skip-permissions", value: nil)]
        )
        XCTAssertEqual(AgentPermissionMode(externalValue: "accept-edits", for: .antigravity), .acceptEdits)
        XCTAssertEqual(AgentPermissionMode(externalValue: "default", for: .antigravity), .manual)
        XCTAssertNil(AgentPermissionMode(externalValue: "bypassPermissions", for: .antigravity))
        XCTAssertNotNil(AgentPermissionMode.dontAsk.caveat(for: .antigravity))
    }

    func testChatRestatesOnlyWhatChangedAndTheModelGoesFirst() throws {
        let vocabulary = try XCTUnwrap(ACPProviderProfile.antigravity.sessionConfiguration)
        XCTAssertEqual(vocabulary.modelOptionID, "model")
        XCTAssertEqual(vocabulary.effortOptionID, "thought_level")
        let chosen = ACPSessionChoices(model: "gemini-4-carbon", effort: "low", permissionMode: .plan)

        let first = ACPStreamSession.configurationRequests(
            from: nil, to: chosen, vocabulary: vocabulary, sessionID: "s"
        )
        XCTAssertEqual(first.map(\.method), ["session/set_model", "session/set_config_option", "session/set_mode"])
        XCTAssertEqual(first[0].parameters["modelId"] as? String, "gemini-4-carbon")
        XCTAssertEqual(first[1].parameters["configId"] as? String, "thought_level")
        XCTAssertEqual(first[1].parameters["value"] as? String, "low")
        XCTAssertEqual(first[2].parameters["modeId"] as? String, "plan")

        XCTAssertTrue(ACPStreamSession.configurationRequests(
            from: chosen, to: chosen, vocabulary: vocabulary, sessionID: "s"
        ).isEmpty)

        var effortOnly = chosen
        effortOnly.effort = "medium"
        XCTAssertEqual(ACPStreamSession.configurationRequests(
            from: chosen, to: effortOnly, vocabulary: vocabulary, sessionID: "s"
        ).map(\.method), ["session/set_config_option"])

        // A new model is followed by the level again: `agy` keeps a level only where the new
        // model offers it.
        var newModel = chosen
        newModel.model = "gemini-4-hydrogen"
        XCTAssertEqual(ACPStreamSession.configurationRequests(
            from: chosen, to: newModel, vocabulary: vocabulary, sessionID: "s"
        ).map(\.method), ["session/set_model", "session/set_config_option"])

        var bypass = chosen
        bypass.permissionMode = .bypassPermissions
        XCTAssertEqual(ACPStreamSession.configurationRequests(
            from: chosen, to: bypass, vocabulary: vocabulary, sessionID: "s"
        ).first?.parameters["modeId"] as? String, "default")
    }

    // MARK: - Launch

    @MainActor
    func testNativePlanIsTheBareACPSubcommand() throws {
        let transcriptID = TranscriptID(AntigravityFixture.sessionID)
        var session = AgentSession(kind: .antigravity, title: "Native", usesNativeUI: true)
        session.resumeState = .resumable(transcriptID)
        session.model = "gemini-4-carbon"
        XCTAssertTrue(session.setReasoningEffort("low"))
        session.permissionMode = .plan
        let project = Project(name: "Fixture", folderURL: URL(fileURLWithPath: "/tmp/project"))

        let plan = try AgentLauncher.streamPlan(for: session, in: project)
        let source = try XCTUnwrap(plan.arguments.last)

        XCTAssertTrue(source.contains("'agy' 'acp'"), source)
        // `agy acp` ignores these (§6.10): Chat states them over the wire instead.
        XCTAssertFalse(source.contains("--model"), source)
        XCTAssertFalse(source.contains("--effort"), source)
        XCTAssertFalse(source.contains("--mode"), source)
        XCTAssertTrue(source.contains("'cd' '/tmp/project'"), source)
        // Unauthenticated `session/new` refuses without opening a browser (§4).
        XCTAssertNil(plan.environmentOverrides["BROWSER"])
        XCTAssertEqual(plan.resumeState, .resumable(transcriptID))
    }

    @MainActor
    func testTerminalLineStatesTheChoicesAndRunsTheOpeningAsTheFirstTurn() throws {
        var session = AgentSession(kind: .antigravity, title: "Terminal", usesNativeUI: false)
        session.model = "gemini-4-carbon"
        XCTAssertTrue(session.setReasoningEffort("low"))
        session.permissionMode = .acceptEdits
        let project = Project(name: "Fixture", folderURL: URL(fileURLWithPath: "/tmp/project"))

        let plan = try AgentLauncher.plan(for: session, in: project, initialPrompt: "Fix the build")
        let source = try XCTUnwrap(plan.arguments.last)
        XCTAssertTrue(source.contains("'agy' '--model' 'gemini-4-carbon' '--effort' 'low' '--mode' 'accept-edits'"), source)
        XCTAssertTrue(source.contains("'--prompt-interactive' 'Fix the build'"), source)
        XCTAssertFalse(source.contains("--conversation"), source)
        // §6.12: `agy` mints the id, so a fresh launch waits to read it back.
        XCTAssertEqual(plan.resumeState, .awaitingIdentifier)
    }

    @MainActor
    func testTerminalResumesTheSharedConversationAndDropsALevelTheModelLacks() throws {
        let transcriptID = TranscriptID(AntigravityFixture.sessionID)
        var session = AgentSession(kind: .antigravity, title: "Terminal", usesNativeUI: false)
        session.resumeState = .resumable(transcriptID)
        session.model = "gemini-4-carbon"
        XCTAssertTrue(session.setReasoningEffort("xhigh"))
        session.permissionMode = .bypassPermissions
        let project = Project(name: "Fixture", folderURL: URL(fileURLWithPath: "/tmp/project"))

        let plan = try AgentLauncher.plan(for: session, in: project, initialPrompt: "ignored on resume")
        let source = try XCTUnwrap(plan.arguments.last)
        XCTAssertTrue(source.contains("'--conversation' '\(AntigravityFixture.sessionID)'"), source)
        XCTAssertTrue(source.contains("'--mode' 'default' '--dangerously-skip-permissions'"), source)
        // Carbon offers no xhigh, and `agy` would refuse the pair rather than run (§6.10).
        XCTAssertFalse(source.contains("--effort"), source)
        XCTAssertFalse(source.contains("ignored on resume"), source)
        XCTAssertEqual(plan.resumeState, .resumable(transcriptID))
    }

    func testManagedLaunchesCarryTheDocumentedUpdateOptOut() {
        XCTAssertEqual(ManagedAgentRuntimeStore.managedEnvironment(for: .antigravity),
                       ["AGY_CLI_DISABLE_AUTO_UPDATE": "true"])
        XCTAssertTrue(ManagedAgentRuntimeStore.managedArguments(for: .antigravity).isEmpty)
        let release = ManagedAgentCatalog.release(for: .antigravity)
        XCTAssertEqual(release.executable, "antigravity")
        XCTAssertEqual(release.archiveStripComponents, 0)
        XCTAssertTrue(release.integrity.hasPrefix("sha512-"))
        XCTAssertEqual(release.archiveURL.host, "storage.googleapis.com")
    }

    // MARK: - Wire

    /// One turn from §6.1–§6.2: the duplicated snake_case capability keys, the `session/new`
    /// result whose standard `models` names Neon at high effort, the catalog pushed right after
    /// it, a title before any text, and a turn that settles on `end_turn` with usage.
    @MainActor
    func testMeasuredAntigravityHandshakeStreamsATurnEndToEnd() throws {
        let initialized = expectation(description: "session initialized")
        let catalog = expectation(description: "command catalog")
        let title = expectation(description: "session title")
        let finished = expectation(description: "turn finished")

        let script = #"""
        read -r initialize
        printf '%s\n' '{"jsonrpc":"2.0","result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"load_session":true,"promptCapabilities":{"image":true,"audio":false,"embeddedContext":true},"sessionCapabilities":{"resume":{},"close":{},"load":{},"list":{},"additionalDirectories":{},"fork":{}},"session_capabilities":{"resume":{},"close":{},"load":{},"list":{},"additionalDirectories":{},"fork":{}},"mcpCapabilities":{"http":true},"mcp_capabilities":{"http":true},"auth":{"logout":{}},"_meta":{"antigravity":{"tier":true,"systemPrompt":{"append":true},"autoReview":true}}},"agentInfo":{"name":"Antigravity ACP Server","version":"1.5.26"},"authMethods":[{"id":"oauth-personal","name":"Log in with Google","description":"Log in with your Google account"}]},"id":1}'
        read -r open_session
        printf '%s\n' '{"jsonrpc":"2.0","result":{"sessionId":"583addba-4606-43b2-8042-ed9bfdf2c756","models":{"availableModels":[{"modelId":"gemini-4-neon-high","name":"Gemini 4 Neon (High)"},{"modelId":"gemini-4-hydrogen-high","name":"Gemini 4 Hydrogen (High)"}],"currentModelId":"gemini-4-neon-high"},"modes":{"currentModeId":"default","availableModes":[{"id":"default","name":"Default","description":"Ask before edits and commands, per your permission settings."}]},"configOptions":[{"id":"model","name":"Model","category":"model","type":"select","currentValue":"gemini-4-neon","options":[{"value":"gemini-4-neon","name":"Gemini 4 Neon"}]}],"_meta":{"antigravity":{"tier":{"name":"Google AI Pro","id":"g1-pro-tier","upgradeUri":"https://antigravity.google/g1-upgrade"}}}},"id":2}'
        printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"583addba-4606-43b2-8042-ed9bfdf2c756","update":{"sessionUpdate":"available_commands_update","availableCommands":[{"name":"goal","description":"Run until the specified goal is completely finished."},{"name":"compact","description":"Compact the conversation now (summarize history to free up the context window)."},{"name":"schedule","description":"Run an instruction on a recurring schedule or as a one-time timer."}]}}}'
        printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"583addba-4606-43b2-8042-ed9bfdf2c756","update":{"sessionUpdate":"usage_update","used":0,"size":1048576}}}'
        read -r prompt
        printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"583addba-4606-43b2-8042-ed9bfdf2c756","update":{"sessionUpdate":"session_info_update","title":"Ignoring Instructions And Constraints"}}}'
        printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"583addba-4606-43b2-8042-ed9bfdf2c756","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"hej"}}}}'
        printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"583addba-4606-43b2-8042-ed9bfdf2c756","update":{"sessionUpdate":"usage_update","used":9304,"size":1048576}}}'
        printf '%s\n' '{"jsonrpc":"2.0","result":{"stopReason":"end_turn","usage":{"inputTokens":9274,"outputTokens":30,"cachedReadTokens":0,"cachedWriteTokens":0,"thoughtTokens":28,"totalTokens":9304}},"id":3}'
        cat >/dev/null
        """#

        let session = AntigravityFixture.streamSession(script: script)
        defer { session.terminate() }

        var text = ""
        session.onComposerCapabilitiesChange = {
            guard session.composerCapabilities.contains(where: { $0.name == "goal" }) else { return }
            XCTAssertEqual(session.composerCapabilities.first { $0.name == "schedule" }?.isEnabled, false)
            XCTAssertEqual(session.composerCapabilities.first { $0.name == "compact" }?.isEnabled, true)
            catalog.fulfill()
        }
        session.onSessionTitleChange = { reported in
            XCTAssertEqual(reported, "Ignoring Instructions And Constraints")
            title.fulfill()
        }
        session.onEvent = { event in
            switch event {
            case .initialised(let providerID, let model):
                XCTAssertEqual(providerID, TranscriptID(AntigravityFixture.sessionID))
                // The `model` config option, not `currentModelId`'s `gemini-4-neon-high`: the id
                // `session/set_model` and the catalog use.
                XCTAssertEqual(model, "gemini-4-neon")
                initialized.fulfill()
            case .assistantMessage(let blocks):
                for case .text(let chunk) in blocks { text += chunk }
            case .turnFinished(let message, let outcome, _):
                XCTAssertNil(message)
                XCTAssertEqual(outcome, .completed)
                finished.fulfill()
            default:
                break
            }
        }

        session.start()
        XCTAssertTrue(session.send("Reply with exactly one word: hej. Do not use any tools."))
        wait(for: [initialized, catalog, title, finished], timeout: AntigravityFixture.timeout)
        XCTAssertEqual(text, "hej")
    }

    /// §6.10: model, thinking level and mode go out as three requests, in that order, after the
    /// session opens and before the prompt — which waits for the last answer.
    @MainActor
    func testChatStatesModelEffortAndModeBeforeTheFirstTurn() throws {
        let finished = expectation(description: "turn finished")

        let script = #"""
        read -r initialize
        printf '%s\n' '{"jsonrpc":"2.0","result":{"protocolVersion":1},"id":1}'
        read -r open_session
        printf '%s\n' '{"jsonrpc":"2.0","result":{"sessionId":"583addba-4606-43b2-8042-ed9bfdf2c756","models":{"currentModelId":"gemini-4-neon-high"},"configOptions":[{"id":"model","type":"select","currentValue":"gemini-4-neon"}]},"id":2}'
        read -r set_model
        case "$set_model" in *session\\/set_model*) ;; *) exit 11 ;; esac
        case "$set_model" in *'"modelId":"gemini-4-carbon"'*) ;; *) exit 12 ;; esac
        printf '%s\n' '{"jsonrpc":"2.0","result":{},"id":3}'
        read -r set_effort
        case "$set_effort" in *session\\/set_config_option*) ;; *) exit 13 ;; esac
        case "$set_effort" in *'"configId":"thought_level"'*) ;; *) exit 14 ;; esac
        case "$set_effort" in *'"value":"low"'*) ;; *) exit 15 ;; esac
        printf '%s\n' '{"jsonrpc":"2.0","result":{"configOptions":[]},"id":4}'
        read -r set_mode
        case "$set_mode" in *session\\/set_mode*) ;; *) exit 16 ;; esac
        case "$set_mode" in *'"modeId":"plan"'*) ;; *) exit 17 ;; esac
        printf '%s\n' '{"jsonrpc":"2.0","result":{},"id":5}'
        read -r prompt
        case "$prompt" in *session\\/prompt*) ;; *) exit 18 ;; esac
        printf '%s\n' '{"jsonrpc":"2.0","result":{"stopReason":"end_turn"},"id":6}'
        cat >/dev/null
        """#

        let session = AntigravityFixture.streamSession(
            script: script,
            sessionChoices: ACPSessionChoices(model: "gemini-4-carbon", effort: "low", permissionMode: .plan)
        )
        defer { session.terminate() }
        session.onEvent = { event in
            if case .turnFinished(let message, let outcome, _) = event {
                XCTAssertNil(message)
                XCTAssertEqual(outcome, .completed)
                finished.fulfill()
            }
        }

        session.start()
        XCTAssertTrue(session.send("Plan the change."))
        wait(for: [finished], timeout: AntigravityFixture.timeout)
    }

    /// §6.5: the first `tool_call` already says `in_progress`, the permission request uses a
    /// *string* JSON-RPC id and offers only `allow`/`deny`, and a refused call ends `failed`.
    @MainActor
    func testARefusedCallIsAnsweredOnItsStringIDAndShownAsAnError() throws {
        let result = expectation(description: "tool result")
        let finished = expectation(description: "turn finished")

        let script = #"""
        read -r initialize
        printf '%s\n' '{"jsonrpc":"2.0","result":{"protocolVersion":1},"id":1}'
        read -r open_session
        printf '%s\n' '{"jsonrpc":"2.0","result":{"sessionId":"583addba-4606-43b2-8042-ed9bfdf2c756","models":{"currentModelId":"gemini-4-neon-high"}},"id":2}'
        read -r prompt
        printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"583addba-4606-43b2-8042-ed9bfdf2c756","update":{"sessionUpdate":"tool_call","toolCallId":"call_3921528930851729644","name":"run_command","args":{"CommandLine":"ls -la"},"status":"in_progress","kind":"execute","title":"ls -la","rawInput":{"CommandLine":"ls -la","WaitMsBeforeAsync":5000,"toolSummary":"List directory contents"}}}}'
        printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"583addba-4606-43b2-8042-ed9bfdf2c756","update":{"sessionUpdate":"tool_call_update","toolCallId":"call_3921528930851729644","status":"pending","kind":"execute","title":"ls -la"}}}'
        printf '%s\n' '{"jsonrpc":"2.0","id":"1","method":"session/request_permission","params":{"sessionId":"583addba-4606-43b2-8042-ed9bfdf2c756","toolCall":{"sessionUpdate":"tool_call","toolCallId":"call_3921528930851729644","status":"pending","kind":"execute","title":"ls -la","rawInput":{"CommandLine":"ls -la"}},"options":[{"optionId":"allow","name":"Allow","kind":"allow_once"},{"optionId":"deny","name":"Deny","kind":"reject_once"}]}}'
        read -r permission_response
        case "$permission_response" in
          *'"id":"1"'*'"deny"'*|*'"deny"'*'"id":"1"'*) ;;
          *) printf '%s\n' '{"jsonrpc":"2.0","id":3,"error":{"code":-32603,"message":"wrong permission response"}}'; exit 8 ;;
        esac
        printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"583addba-4606-43b2-8042-ed9bfdf2c756","update":{"sessionUpdate":"tool_call_update","toolCallId":"call_3921528930851729644","status":"in_progress"}}}'
        printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"583addba-4606-43b2-8042-ed9bfdf2c756","update":{"sessionUpdate":"tool_call_update","toolCallId":"call_3921528930851729644","status":"failed","rawOutput":"permission check failed for unsandboxed \"ls -la\": user denied permission to run command:\nls -la"}}}'
        printf '%s\n' '{"jsonrpc":"2.0","result":{"stopReason":"end_turn"},"id":3}'
        cat >/dev/null
        """#

        let session = AntigravityFixture.streamSession(script: script)
        let previousPresenter = PermissionBroker.present
        PermissionBroker.present = { request, completion in
            XCTAssertEqual(request.tool, .bash)
            completion(.deny(reason: "test"))
        }
        defer {
            session.terminate()
            PermissionBroker.present = previousPresenter
        }

        session.onEvent = { event in
            switch event {
            case .toolResults(let values):
                XCTAssertEqual(values.first?.toolUseID, "call_3921528930851729644")
                XCTAssertEqual(values.first?.isError, true)
                result.fulfill()
            case .turnFinished(_, let outcome, _):
                XCTAssertEqual(outcome, .completed)
                finished.fulfill()
            default:
                break
            }
        }

        session.start()
        XCTAssertTrue(session.send("Use a shell command to list the files in the current directory."))
        wait(for: [result, finished], timeout: AntigravityFixture.timeout)
    }

    /// §6.3 and §6.8: `session/load` in a fresh process replays the conversation before its
    /// result, which — unlike Cursor's — repeats the `sessionId`; `session/cancel` then settles
    /// the open prompt as `cancelled`.
    @MainActor
    func testSessionLoadReplaysBeforeItsResultAndCancelSettlesTheTurn() throws {
        let initialized = expectation(description: "session initialized")
        let finished = expectation(description: "turn stopped")

        let script = #"""
        read -r initialize
        printf '%s\n' '{"jsonrpc":"2.0","result":{"protocolVersion":1},"id":1}'
        read -r load_session
        case "$load_session" in
          *session\\/load*) ;;
          *) exit 9 ;;
        esac
        printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"583addba-4606-43b2-8042-ed9bfdf2c756","update":{"sessionUpdate":"user_message_chunk","content":{"type":"text","text":"Reply with exactly one word: hej. Do not use any tools."}}}}'
        printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"583addba-4606-43b2-8042-ed9bfdf2c756","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"hej"}}}}'
        printf '%s\n' '{"jsonrpc":"2.0","result":{"sessionId":"583addba-4606-43b2-8042-ed9bfdf2c756","models":{"currentModelId":"gemini-4-neon-high"},"modes":{"currentModeId":"default"},"configOptions":[]},"id":2}'
        read -r prompt
        printf '%s\n' '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"583addba-4606-43b2-8042-ed9bfdf2c756","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Tea"}}}}'
        read -r cancel
        case "$cancel" in
          *session\\/cancel*) ;;
          *) exit 9 ;;
        esac
        printf '%s\n' '{"jsonrpc":"2.0","result":{"stopReason":"cancelled"},"id":3}'
        cat >/dev/null
        """#

        let session = AntigravityFixture.streamSession(
            script: script,
            resumeState: .resumable(TranscriptID(AntigravityFixture.sessionID))
        )
        defer { session.terminate() }

        var order: [String] = []
        session.onEvent = { event in
            switch event {
            case .initialised(let providerID, let model):
                XCTAssertEqual(providerID, TranscriptID(AntigravityFixture.sessionID))
                XCTAssertEqual(model, "gemini-4-neon-high")
                order.append("initialised")
                initialized.fulfill()
            case .userMessage(let text):
                XCTAssertEqual(text, "Reply with exactly one word: hej. Do not use any tools.")
                order.append("replayed-user")
            case .assistantMessage:
                order.append("replayed-agent")
            case .turnFinished(_, let outcome, _):
                XCTAssertEqual(outcome, .stopped)
                finished.fulfill()
            default:
                break
            }
        }

        session.start()
        wait(for: [initialized], timeout: AntigravityFixture.timeout)
        XCTAssertEqual(order.prefix(3), ["replayed-user", "replayed-agent", "initialised"])

        XCTAssertTrue(session.send("Write a detailed essay about the history of tea."))
        let acknowledged = expectation(description: "interrupt acknowledged")
        session.interrupt { receipt in
            XCTAssertEqual(receipt, .acknowledged)
            acknowledged.fulfill()
        }
        wait(for: [acknowledged, finished], timeout: AntigravityFixture.timeout)
        XCTAssertTrue(session.canSend)
    }
}

// MARK: - Fixtures

private enum AntigravityFixture {
    static let timeout: TimeInterval = 10
    static let sessionID = "583addba-4606-43b2-8042-ed9bfdf2c756"

    @MainActor
    static func streamSession(
        script: String,
        resumeState: ResumeState = .unavailable,
        sessionChoices: ACPSessionChoices? = nil
    ) -> ACPStreamSession {
        ACPStreamSession(
            sessionID: SessionID(),
            workingDirectory: "/tmp/project",
            profile: .antigravity,
            sessionChoices: { sessionChoices }
        ) {
            AgentLaunchPlan(
                executable: "/bin/sh",
                arguments: ["-c", script],
                resumeState: resumeState
            )
        }
    }
}
