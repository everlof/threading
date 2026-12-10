# Antigravity CLI over ACP provider findings

Researched 2026-12-08 to answer one question: **can Google's Antigravity CLI (`agy`) back a
native conversation in Threading through the ACP transport that already carries Cursor** —
install, launch, initialize, session create/load, prompt streaming, permissions, cancellation,
MCP, durable session identity and a quota reading.

Everything below was **measured against `agy` 1.5.26 on this machine** unless it is labelled
**(docs)**, which means it comes from Google's published CLI documentation and was not observed
on the wire. Every JSON-RPC pair is reproduced verbatim, redacted only where a value contained
the user's home path. The probe that produced them is described under
[Reproducing this](#reproducing-this).

§1–§5 were recorded before any login. §6 is the authenticated pass and supersedes any earlier
row it reaches.

## 1. Install provenance

Google's documented installer (`curl -fsSL https://antigravity.google/cli/install.sh | bash`)
reads a per-platform manifest and copies one binary to `~/.local/bin/agy`. Threading does not run
that script: it removes the quarantine attribute and runs `agy install`, which edits shell
profiles. The manifest it reads is the provenance Threading pins instead:

```text
GET https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/darwin_arm64.json
{
  "version": "1.5.26",
  "url": "https://storage.googleapis.com/antigravity-public/antigravity-cli/1.5.26-5842117080252416/darwin-arm/cli_mac_arm64.tar.gz",
  "sha512": "b284b807fe754bd6bf8902077bf1584cce979553663759337aa2c7e6519ffc5032f004c7a4e87bc63d18e7f885fb8fc5befb720801a12210cdda9c236c0ec162"
}
```

- The archive is 90,876,686 bytes and holds exactly one entry: a regular file `antigravity`,
  mode 0755, 263,363,568 bytes expanded. No Node runtime, no symlinks.
- The executable is signed `Developer ID Application: Google LLC (EQHXZ8M8AV)`, identifier
  `cli`, hardened runtime, and `spctl` accepts it as a notarized Developer ID binary. Because the
  designated requirement is identifier plus team, a copy at another path keeps the same keychain
  identity — a new managed generation does not re-prompt for the login item.
- `antigravity --version` prints `1.5.26` and nothing else.
- The binary self-updates in the background on ordinary runs, using a lock and a 15-minute
  debounce under `~/.gemini/antigravity-cli/updater/` **(docs: CLI troubleshooting)**. The
  documented opt-out is `AGY_CLI_DISABLE_AUTO_UPDATE=true`. Every measurement here ran with it.

## 2. The command surface

`antigravity --help` (1.5.26) lists these subcommands: `acp`, `agent`/`agents`, `changelog`,
`conversations`, `help`, `install`, `mcp`, `mic-serve`, `models`, `plugin`/`plugins`,
`remote-control`, `update`, `usage`. Top-level flags relevant to a host: `--conversation`/
`--resume`/`-r` (resume by id), `--continue`/`-c`, `--model`, `--effort`
(`low|medium|high|xhigh|max`), `--mode` (`accept-edits`, `auto`, `plan`), `--settings` (a
per-session JSON object that is never saved), `--sandbox`, `--dangerously-skip-permissions`,
`--log-file`, and print mode (`-p`, `--output-format text|json|stream-json`,
`--input-format stream-json`).

`antigravity acp --help` adds, among internal flags: `--add-dir`, `--agent`,
`--dangerously-skip-permissions`, `--disable-telemetry`, `--ide-mcp-port`, `--log-file`,
`--login` ("Log in with Google interactively, then exit (ACP terminal auth)"),
`--process-per-session`, `--sandbox`, `--stdio` (the default transport).

`antigravity usage` takes `--json` / `--output-format text|json|stream-json`. The docs say it is
unavailable when signed in with a Gemini API key **(docs: Model quotas)**.

## 3. `initialize` — answers unauthenticated

Sent exactly as `ACPStreamSession.sendInitialize()` sends it; answered in 80 ms:

```json
→ {"jsonrpc":"2.0","method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{"fs":{"readTextFile":false,"writeTextFile":false},"terminal":false,"session":{"configOptions":{"boolean":{}}}},"clientInfo":{"name":"threading","title":"Threading","version":"probe"}},"id":1}
← {"jsonrpc":"2.0","result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"load_session":true,"promptCapabilities":{"image":true,"audio":false,"embeddedContext":true},"sessionCapabilities":{"resume":{},"close":{},"load":{},"list":{},"additionalDirectories":{},"fork":{}},"session_capabilities":{"resume":{},"close":{},"load":{},"list":{},"additionalDirectories":{},"fork":{}},"mcpCapabilities":{"http":true},"mcp_capabilities":{"http":true},"auth":{"logout":{}},"_meta":{"antigravity":{"tier":true,"systemPrompt":{"append":true},"autoReview":true}}},"agentInfo":{"name":"Antigravity ACP Server","version":"1.5.26"},"authMethods":[{"id":"oauth-personal","name":"Log in with Google","description":"Log in with your Google account"},{"id":"oauth-business","name":"Log in with Gemini Enterprise","description":"Log in with your Gemini Enterprise account"},{"id":"gemini-api-key","name":"Gemini API key","description":"Use an API key with Gemini Developer API"},{"id":"agent-platform","name":"Gemini Enterprise Agent Platform","description":"Use Gemini Enterprise Agent Platform (formerly Vertex AI) with Application Default Credentials"}]},"id":1}
```

- Every capability object is sent twice, camelCase and snake_case (`loadSession`/
  `load_session`, `sessionCapabilities`/`session_capabilities`, `mcpCapabilities`/
  `mcp_capabilities`). Readers must accept the camelCase key and ignore the duplicate.
- `mcpCapabilities.http` is true, so Threading's HTTP binding is admissible. The docs say an
  editor-configured HTTP MCP server needs `--process-per-session` **(docs: Other editors
  (ACP))**; §6 measures whether that is true for a server passed in `session/new`.
- The fifth documented auth method, `terminal-login`, is absent because Threading does not
  advertise ACP terminal authentication.

## 4. The auth gate

Without cached credentials every session method refuses uniformly, 110 ms after the request:

```json
→ {"jsonrpc":"2.0","method":"session/new","params":{"cwd":"<probe workspace>","mcpServers":[]},"id":2}
← {"jsonrpc":"2.0","error":{"code":-32000,"message":"Authentication required"},"id":2}
```

The process stays up and exits 0 when stdin closes. Sign-in is done outside the protocol, once,
with `antigravity acp --login` (paste a code in a terminal) or an interactive `antigravity`
session (browser). Credentials are encrypted session tokens in the macOS login keychain
**(docs: CLI troubleshooting)**; nothing token-shaped is written under `~/.gemini`.

## 5. Where it writes

One unauthenticated `acp` run created `~/.gemini/antigravity-cli/` with
`conversation_summaries.db`, `conversations/`, `brain/`, `implicit/<uuid>.pb`,
`builtin/{skills,plugins,contrib}` (Google's bundled skills, re-extracted per version and guarded
by `.checksum`/`.manifest`), `crashes/`, `jetski_state.pbtxt` and `installation_id`, plus
`~/.gemini/config/`. User settings live in `~/.gemini/antigravity-cli/settings.json` and are
shared with every other `agy` client on the Mac. None of this is under Threading's managed tree,
which matches the boundary in [`managed-agents.md`](../../architecture/managed-agents.md): the
managed generation holds only the executable.

## 6. Authenticated measurement (2026-12-08, personal Google AI Pro account)

Signed in once with `antigravity acp --login`. Every row below supersedes §4.

### 6.1 `session/new` hands back models, modes and config options in 1.2–1.5 s

The result carries a UUID `sessionId`, a standard `models` object
(`currentModelId: "gemini-4-neon-high"`, twenty `availableModels` from `gemini-4-neon-high` to
`claude-sonnet-5-5-low`), `modes` (`default`, `accept-edits`, `auto`, `plan`;
`currentModeId: "default"`) and two `select` config options: `model` (`currentValue:
"gemini-4-neon"`, eight values without the effort suffix) and `thought_level` (`currentValue:
"high"`). The standard `ACPWireAdapter.currentModel(in:)` reader therefore answers without a
provider extension, and **the default model is Gemini 4 Neon at high effort** — the model this
integration exists for — with no `session/set_model` call.

Within 20 ms of the result, unsolicited:

- `available_commands_update` with 13 entries: `goal`, `compact`, `schedule`, `browser`, `plan`,
  `grill-me`, `teamwork`, `learn`, `boost`, `agy-customizations`, `antigravity-guide`,
  `run-workflow`, `swarm`. The list is account and version state, like Cursor's.
- `usage_update` `{"used":0,"size":1048576}` — the context window, not the quota.

### 6.2 One clean turn

```text
3.013 → session/prompt "Reply with exactly one word: hej. Do not use any tools."
4.032 ← session_info_update {"title":"Ignoring Instructions And Constraints"}
7.212 ← agent_message_chunk {"type":"text","text":"hej"}
7.335 ← usage_update {"used":9304,"size":1048576}
7.345 ← {"stopReason":"end_turn","usage":{"inputTokens":9274,"outputTokens":30,"cachedReadTokens":0,"cachedWriteTokens":0,"thoughtTokens":28,"totalTokens":9304}}
```

Thought tokens are billed but no `agent_thought_chunk` is streamed. The title arrives through the
standard `session_info_update` before any text.

### 6.3 Durability across processes — history replays before the result

A fresh process answering `session/load` for the §6.2 session replays `user_message_chunk` and
`agent_message_chunk` **before** its result, then sends `available_commands_update`, a
`usage_update` with the stored context size, and the stored title. This is the order the Cursor
replay path already handles. `session/list {cwd}` returns `[]` for a session without a turn and
lists it afterwards with `title` and `updatedAt`.

### 6.4 Model selection

`session/set_model {"modelId":"gemini-4-hydrogen"}` — a config-option value, not one of the
suffixed `availableModels` ids — answers `{}` in 1 ms and is followed by a
`config_option_update` carrying the new `currentValue`. Effort is the separate `thought_level`
option.

### 6.5 Permissions: two options, and a denial is reported as `failed`

```text
9.858 ← tool_call        {"toolCallId":"call_3921528930851729644","kind":"execute","title":"ls -la","status":"in_progress","rawInput":{"CommandLine":"ls -la",…},"name":"run_command","args":{…}}
9.862 ← tool_call_update {… "status":"pending"}
9.862 ← session/request_permission {"options":[{"optionId":"allow","name":"Allow","kind":"allow_once"},{"optionId":"deny","name":"Deny","kind":"reject_once"}], "toolCall":{…}}
10.035 → {"outcome":{"outcome":"selected","optionId":"deny"}}
10.036 ← tool_call_update {… "status":"in_progress"}
10.038 ← tool_call_update {… "status":"failed","rawOutput":"permission check failed for unsandboxed \"ls -la\": user denied permission to run command: …"}
10.039 ← {"stopReason":"end_turn", …}
```

- The first `tool_call` says `in_progress` before the permission request moves it to `pending`;
  a reader must not treat `in_progress` as proof the command ran.
- There is no `allow_always` option, so Threading's option-kind order picks `allow` / `deny`.
- Unlike Cursor (its findings §10.6), a refused call ends `failed`, not `completed`.
- `name` and `args` are non-standard duplicates of `title`/`rawInput`; the standard fields carry
  everything Threading renders.

### 6.6 Quota is readable without starting the TUI

`antigravity usage --json` answers in 2.7 s with exit 0. The `command.data.groups` array holds
one group per quota pool (`Gemini Models`, `Claude and GPT models`), each with `5h` and `weekly`
buckets carrying `remaining_fraction` and an ISO-8601 `reset_time`; an unused pool reports
`1970-01-01T00:00:00Z`. After the two turns above (about 20,000 tokens) the Gemini pool read
`0.98` for both windows.

The plan is on the wire too: both the `session/new` and the `session/load` results carry
`_meta.antigravity.tier` = `{"name":"Google AI Pro","id":"g1-pro-tier","upgradeUri":"https://antigravity.google/g1-upgrade"}`,
the label a usage reading would show beside these windows.

### 6.7 MCP injection over the wire works, and every MCP call asks first

A stdio entry `{"name":"probe","command":…,"args":[…],"env":[]}` passed in `session/new` was
started during session creation. The server log shows, in order: an MCP `server/discover`
request (answered `-32601` by the probe), `initialize` with `protocolVersion: "2025-11-25"` and
`clientInfo.name: "antigravity-client"`, `notifications/initialized`, `tools/list`, and two
`notifications/roots/list_changed`. The agent then read the tool's schema from a file Antigravity
wrote at `~/.gemini/antigravity-cli/mcp/probe/echo.json` and called it through a generic tool:

```text
11.385 ← tool_call {"title":"MCP Tool echo","kind":"execute","rawInput":{"ServerName":"probe","ToolName":"echo","Arguments":{"text":"hej"}},"name":"call_mcp_tool",…}
11.386 ← session/request_permission {"options":[{"optionId":"allow","kind":"allow_once"},{"optionId":"deny","kind":"reject_once"}],…}
```

- Server tools are not individual ACP tools: every call is `call_mcp_tool` with the server and
  tool names in `rawInput`.
- Every MCP call raises a permission request with no `allow_always`; standing grants live in the
  user's `agy` permission rules, outside Threading.
- The schema files are a side effect in the user's shared `~/.gemini/antigravity-cli/`.
- The user's own `agy` MCP configuration was not touched.

### 6.8 Cancellation settles in 6 ms

`session/cancel` (a notification) sent 2.0 s into a long prompt answered the open
`session/prompt` with `{"stopReason":"cancelled"}` 6 ms later.

### 6.9 Still unmeasured

The HTTP MCP binding (and whether it needs `--process-per-session`), image prompts,
`session/resume` versus `session/load`, `session/fork`, `--dangerously-skip-permissions` in
either form (this environment refuses to run an agent with permissions skipped; the switch is
used in its documented valueless form), and a Gemini Enterprise account.

## 6.10 Session choices: the wire works, the CLI's own flags do not reach ACP

`agy --model gemini-4-carbon --effort low --mode plan acp` (and `--mode accept-edits`,
`--mode default`, `--dangerously-skip-permissions` before `acp`) all opened a session reporting
`currentModelId: "gemini-4-neon-high"`, mode `default`: the top-level flags do not reach ACP
sessions, and `acp` itself takes none of them. Over the wire, in one session:

```text
→ session/set_model {"modelId":"gemini-4-carbon"}                 ← {}  + config_option_update {model: gemini-4-carbon, thought_level: high}; thought_level options now low/medium/high
→ session/set_config_option {"configId":"thought_level","value":"low"}  ← {"configOptions":[…]} + config_option_update {thought_level: low}
→ session/set_mode {"modeId":"plan"}                              ← {}  + current_mode_update {currentModeId: plan} + config_option_update {mode: plan}
→ session/set_config_option {"configId":"thought_level","value":"xhigh"} ← -32602 "Thinking level \"xhigh\" is not offered for model \"Gemini 4 Carbon\""
```

A model change keeps the thinking level where the new model offers it. `models.currentModelId`
folds the level into the id; the `model` config option's `currentValue` is the bare id
`set_model` accepts, so Threading reads the model from there.

The TUI's flags were measured in print mode: `--model gemini-4-carbon --effort low` and
`--model gemini-4-carbon-low` both run (stream-json reports `"model":"gemini-4-carbon"` and
`"gemini-4-carbon-low"`), an unknown model fails with "invalid model selection (--model … --effort
…)", and `--mode default` and `--mode plan` are both accepted. The TUI's own default `agentMode`
is `auto` where available, so Manual must be stated as `--mode default`. `agy models` lists every
model as `<model>-<level>` (`gemini-4-neon-high` … `claude-sonnet-5-5-high`); Carbon, Opus and
Sonnet stop at `high`, Neon and Hydrogen reach `xhigh`, the three Orchestrators take no level.

## 6.11 The terminal and ACP share one conversation store, in both directions

`agy conversations list` lists the ACP-created conversations (including two the user started from
Threading's Chat) under their ACP ids. `agy -p "What single word did you reply with earlier…"
--conversation 583addba-…` — the §6.2 ACP conversation — answered `hej`. A conversation created by
`agy -p` (`f48b85a6-…`) loaded over ACP `session/load`, replaying its user and agent chunks before
the result. A Chat conversation can therefore continue in the terminal and back.

## 6.12 New terminal conversations: no preset id, and where to read the new one

`agy -p … --conversation <fresh uuid>` fails with `conversation "<uuid>" not found`: an id cannot be
chosen ahead of a launch. Each conversation is one SQLite file,
`~/.gemini/antigravity-cli/conversations/<id>.db`. Its metadata holds the launch directory as a
protobuf string field — tag `0x62` (field 12), a varint length, then `file://<directory>` — beside
looser mentions of the path in permission rules (`read_file(<directory>)`). Matching the length
prefix with the URI is exact: across the store, the record for the probe directory matched all 15
conversations started there and neither of the two started elsewhere. **§6.13 corrects the scope:**
every one of those 15 came from ACP or print mode; a conversation started in the TUI has no such
record.

## 6.13 A terminal conversation records no directory (measured 2026-12-10)

A real terminal session — `agy --model gemini-pro-orchestrator-neon --prompt-interactive <opening>`
launched by Threading at 22:21:47 — created `a5ddc7fe-….db` at 22:21:49 (129 steps, 3.9 MB). Its
project path occurs 728 times, but only inside file links (`file://<project>/iOS/…`); no
length-prefixed `file://<project>` record exists. `agy`'s own index,
`~/.gemini/antigravity-cli/conversation_summaries.db` (`conversation_summaries` table), has a
`workspace_uris` column holding `["file://<directory>"]` for Chat and print-mode conversations and
an empty string for all three terminal conversations in the store. The first discovery therefore
never matched, and Threading's relaunch of that row opened a new, empty conversation.

What does tie a terminal to its conversation is `~/.gemini/antigravity-cli/history.jsonl`, the
TUI's input history: one JSON object per typed or pasted message, `{"display", "timestamp"
(milliseconds, a JSON number), "workspace", "conversationId", "type"?}` (`type` is `slash_command`
for `/usage`). The `--prompt-interactive` opening is not recorded — the session above has one
history line, the `/usage` typed five minutes later. Discovery reads the history first and falls
back to the one conversation file created within 30 seconds of the launch.

## Reproducing this

The probe is a 150-line Python driver that launches
`antigravity acp --disable-telemetry --log-file <out>.server.log` with
`AGY_CLI_DISABLE_AUTO_UPDATE=true`, sends Threading's exact `initialize`, and records every line
in both directions with a timestamp. Phases (`init`, `new`, `wait3`, `model:ID`, `prompt:TEXT`,
`list`, `load:SID`, `close`) run in order inside one process, so a `load` in a fresh process
measures durability across processes.
