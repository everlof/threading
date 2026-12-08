# MCP Server and Display Panel

How an agent reaches the GUI it runs inside, and the panel it draws into.

Part of the [CLAUDE.md](../../CLAUDE.md) index.

Threading hosts an MCP server and registers it with each Claude or Codex session it launches,
which is how an agent reaches the GUI it is running inside. The terminal stays the input
surface; the display panel becomes the output surface for anything the terminal renders badly.

The transport is HTTP (`NWListener`, no dependency, no entitlement — the app is unsandboxed
already) over **two endpoints that share one handler**. stdio was the alternative for the tool
channel and is worse as the *only* transport here: it spawns a child that would then have to
find its way back to the running app, when the app is already alive and already owns the
routing table.

- **A loopback TCP port** (`port: .any` on `127.0.0.1`), which is what `--mcp-config` and
  Codex's one-run `mcp_servers` override carry when the stdio bridge below is not in use. A CLI
  resolves that URL itself and cannot be handed a socket, so this endpoint retires once the
  bridge is the default and nothing launches against the port — not on the day the bridge
  exists. Today it is the fallback for every launch, and the only address for a launch the
  bridge refuses.
- **A unix socket** at `~/Library/Application Support/Threading/bridge/mcp.sock`, in a `0700`
  directory, which is the route hooks try first. The same buffered payload retries over this
  launch's TCP port if that connection cannot be made. Two things follow from a path instead of a port,
  and both are the point. It is **stable**: a port is minted per launch, so anything addressed
  by one — a hook command, a `hooks.json` Codex trusts by its text — was addressed to a single
  run of the app. And it is **tighter**: a loopback port is reachable by any local process that
  guesses a token, while an owner-only directory is not.

`MCPBridgeLocation` owns both the socket path and the token file beside it, and resolves them
through `StateManager`'s hosted-test redirect, so a test bundle running inside the shipping app
neither binds the developer's socket nor rewrites their tokens. A path over 103 bytes cannot fit
`sockaddr_un.sun_path`; that case logs, skips the unix listener, and leaves TCP carrying
everything, because an app broken by a long user name would be worse than the bug the rendezvous
fixes.

**Two socket paths, and the difference decides a transport.** `MCPBridgeLocation.socketPath` is
the *candidate* — a fixed property of the user's home directory, knowable before anything binds,
which is what a hook is handed (through `$THREADING_MCP_SOCKET`) so it has a route to try
whatever the listener did. `MCPServer.socketPath` is what actually bound. Only the bound path may
select the stdio bridge (`MCPBridgeDecision.live(settings:server:bundle:)` reads `server.socketPath`,
never the candidate), because a hook that tries the wrong route retries over TCP and a bridge
pointed at a socket nothing is listening on has nothing to fall back to. That is also why
`MCPServer.start` settles *both* listener outcomes — ready or failed — before it calls its
completion: a launch that ran before the rendezvous had answered would choose HTTP for a session
that could have had a durable bridge, or stdio for one that could not.

**Session routing is the whole design.** `MCPSessionRegistry` mints a per-session token and
every tool call carries it, so it arrives already attributed — the token *is* the identity.
`AgentSession.id` is the key, not `agentSessionID`, which is nil for Codex until discovery.

**The token is never a process argument.** Arguments are readable by every user on the Mac for
the life of the process, and the token is the session's whole authority over its tools. Codex's
`mcp_servers` overrides are `codex` arguments, so they name only where the token is: the HTTP form
addresses the shared endpoint `/mcp` with `bearer_token_env_var = "THREADING_SESSION_TOKEN"`, and
the server reads `Authorization: Bearer` there (`MCPDefaults.sessionToken`; a `/mcp/<token>` path
still works for Claude's config file and ACP's `session/new`, which are not argv). The stdio form
forwards the same variable to the bridge with `env_vars`. Claude's `--mcp-config` file and the
remote launch's owner-only config carry the token in the stdio server's `env`, and
`threading-mcp-bridge` reads `THREADING_SESSION_TOKEN` instead of `--token` (still accepted for an
older launch). The key names are Codex's own, checked against `codex mcp add --bearer-token-env-var`
on codex-cli 0.160. `AgentLaunchQuotingTests/testACodexSessionLaunchNeverPutsTheSessionTokenInItsArguments`
and `MCPBearerEndpointTests` pin both halves. The one remaining appearance is transient: the
`env THREADING_SESSION_TOKEN=…` word of the login-shell command, which the shell replaces by
`exec` before the agent runs.

**The token is durable**, and that is what makes a hook's address outlive one launch. It used to
live in an in-memory dictionary documented as stable for the app's lifetime, so a report arriving
after a restart — or during one, before the listener was up — carried a token nothing recognised
and was dropped. `MCPSessionTokenStore` persists the map to
`…/Threading/bridge/session-tokens.json`, `0600` inside the `0700` directory, loaded once on the
first registry call and rewritten on every mint and every revocation. A token is minted once per
session and rotated only when the session is deleted; `retainOnly` runs with the live session set
and *replaces* the file, which is also what bounds it. It stays a random UUID rather than
anything derived from the session id, for the reason the registry header gives: the id is written
to disk in readable places and the token is the only thing guarding the endpoint. An ad-hoc
endpoint's token is deliberately never written down — a helper run is one run. A file this build
cannot read is quarantined (`.unreadable-<uuid>`) and the launch mints fresh, rather than being
interpreted as empty and overwritten; a single unparsable row is skipped and the rest still load.

## Agent problem reports

`report_problem` is the default-enabled **Issue reporting** group (`issue-reporting`). Agents
can file observed Threading defects through Help's private `MacIssueReportSubmitter` and durable
outbox. Disabling the group removes discovery, launch admission and dispatch together. The
composition root installs `AgentProblemReportService`; the adapter never opens a sheet, selects
a session or moves the panel. Calling identity comes from the MCP session token, not an argument.

Title and description are required. Optional reproduction steps, expected/actual behavior and
sanitized text evidence become named sections. Threading adds version, build and OS plus the
existing bounded, content-free diagnostic journal; it never loads transcripts, raw logs or project
files. This route deliberately avoids the manual support report's synchronous inventory probes.
Optional `image_paths` requires the user's permission to share and accepts at most four absolute
PNG/JPEG paths on the Mac, each at most 8 MiB, under the shared source pixel bounds. Remote-host
sessions retain the text tool but image paths are refused before any file read.

One in-flight admission bounds worker image reads, thumbnail validation, hashing, snapshots and
cleanup. Each original is frozen on a worker before the outbox copies it into custody and makes
the existing 12 KiB JPEG preview. The composed description has a 10 KiB UTF-8 ceiling and oversized
reports are refused rather than silently clipped. The ten-timestamp rate ledger admits at most
ten new reports in a rolling hour per app run; expected cardinality is one report and the stress
case is 1,000 overlapping calls, of which only one can start work.

A SHA-256-derived version-8 UUID includes the session identity, composed content/environment and
ordered image digests, never temporary image paths. Identical retries in the same session/build
read the first record by that ID, including after an app restart. They neither repost nor rewrite
it and are exempt from the new-report rate limit. The endpoint's existing UUID idempotency still
protects automatic outbox retries after a lost response. Changing report content, image bytes,
session or build creates a new identity.

The JSON receipt carries `status`, `report_id`, optional `reference` and `record_path`, `duplicate`
and a message. `delivered` requires a matching service receipt; `queued` means a durable pending
package; `saved` means a local record without confirmed delivery. `failed` remains an MCP error
and names the retained record when one exists. Duplicate lookups read only the exact record's
bounded receipt and queue presence, never enumerate the archive for matching content. Reports
remain untrusted data when read by another agent.

This is a host-owned capability, not a public extension component. Threading owns identity,
admission, content/image bounds, original custody, backend selection and receipt truth.

## Agent action offers in the iPhone terminal

`show_actions` belongs to **This session**. Its description and the group's discovery summary
name TUI, commands, copy/paste, links, iPhone and installs. The tool description includes a complete example,
exact command syntax, replacement/clearing, expiry, supported clients and the distinction between
publication and execution. `ios_install_guide` prefers it for the TUI handoff.

The first presentation is the iPhone terminal's `MobileSessionActionTray`, above its keyboard and
outside SwiftTerm. A native chat, Mac terminal and browser client do not get an action tray from
this version; the tool refuses native chats explicitly. A command is a single visible line,
inserted at the live terminal cursor through bracketed paste or inserted at the cursor in the phone's Compose
draft. No Enter, input clear, shell invocation or inferred `!` prefix is added. HTTP(S) links open
on the tapping phone (so localhost means that phone). Installer offers share `RemoteAppInstallURL`
with native result cards and hand off only the validated HTTPS manifest command to iOS.

The compact tray has no heading band: each row shows a label, its exact target and an action
verb and its own dismissal button inside an opaque floating surface. The host supplies the exact
terminal background behind the pills; there is no separate panel or divider. Dismissal moves
only that action into the keyboard toolbar's Saved actions shelf, rechecks publication identity and suppresses late URL failure notices for a
dismissed action. Standard-size rows use footnote labels with a 12-point leading inset and
four points of vertical padding around 44-point tap targets; three
rows fit in a 164-point scrollable body plus eight points of outer padding. Fewer rows shrink
the tray. Accessibility text stacks the button below the target and scrolls inside the same
height bound; the command's no-submit reminder remains in its VoiceOver hint.

`SessionActionStore` retains at most 64 chats with three offers each across floating and archived actions, in memory. Publication
replaces a chat's entire set with a fresh identity; `[]` clears it. Each value is at most 4 KiB;
labels are bounded before constructing views. Default expiry is 15 minutes, maximum one hour.
Expired entries are pruned on publication/read; the phone schedules one expiry wake-up and checks
again on activation and tap. There is no transcript scan, output parser, polling or persisted
command queue. The normal case is one chat and one action; the stress fixture makes 1,000
publications and verifies 64 admissions, rejection of the rest and recovery after expiry.

Updated iPhones announce `sessionActionsReady` only in interactive terminal sessions. The host
retains at most 64 ready sockets and forwards the current offer after attach/resume. Older peers
ignore the additive message; protocol versions do not change. Every delivery rechecks current
authorization and chat scope. Socket encoding and frame decoding use their existing worker lanes.
The receipt counts compatible connections sent an update; it does not claim that anyone saw or
pressed a button. An offer can wait for an offline phone until it expires.

At touch-up, the phone checks UIKit's foreground state, connected and hydrated terminal identity,
publication identity, expiry and input control. A consumed id cannot reappear from an already
queued update. URL handoff has one in-flight owner; failed opening stays available with a retry
message, and a late callback cannot consume a replacement. A scoped dismissal names the exact
publication and optionally the action id; stale dismissals cannot clear a newer tray. Publishing,
reconnecting and rendering never enter the activation path. A separate `open_ios_install` request
can enter after an explicit install instruction; its bounded one-shot protocol is described below. UIKit owns the application's scenes;
the tray observes `UIApplication.didBecomeActiveNotification` for expiry and checks
`UIApplication.applicationState` at the gesture. A standalone `UIHostingController` does not
receive SwiftUI App's `scenePhase`; requiring that environment value made real taps inert even
though injected model tests passed. Actual simulator taps cover the host boundary.

This is deliberately host-only presentation. Threading owns the exact visible target, client
identity, expiry, input permission, no-submit rule, dismissal and URL-opening authority.
Themes style the existing mobile material; extensions cannot relabel a target or change what a
tap executes. The store is ephemeral across host restarts; agents should publish again only when
a fresh offer is useful, not repeatedly restore something the person dismissed.

### Explicit install handoff and the saved action shelf

`open_ios_install` is a distinct, discoverable tool in **This session**. Its instructions separate
build-only, link-offer and explicit-install intent. It accepts only the existing validated
`itms-services` HTTPS-manifest command. It selects exactly one current authorized device connection
for the requesting participant and terminal chat; it refuses ambiguity, missing support, revoked
access and native chats. No Mac fallback and no deferred operation exist.

The phone advertises `iosInstallReady` after `sessionActionsReady`. The host publishes the install
action, then sends a separate `iosInstallOpen` frame tied to that publication and action. The
request expires in ten seconds (or sooner with the offer), is never replayed on attach, and has
one pending owner per endpoint, capped at 16 globally. A receipt must match endpoint, session and
request identity. Timeout or disconnect means **unconfirmed**, never permission to retry.
The phone checks foreground UIKit state, the tray's actual visible-view lifecycle, active and
hydrated transport, exact publication, unexpired action and install kind before URL opening. It
retains at most 16 recent request ids for ten seconds to reject duplicate frames. iOS still owns
the system confirmation. An `opened` receipt proves only URL handoff, not a prompt tap or install.

Dismissal and successful use archive an action instead of deleting it. The shared publication
carries optional `archivedActions` (absent on older hosts); visible plus archived remain at most
three distinct bounded values. The host retains archives for reconnect. The phone's local
consumed-id set prevents an already-queued publication from restoring a floating pill. A tray
icon in the existing keyboard toolbar toggles the same themed pill component, without a new
sheet or row style. Explicitly reopening that shelf permits manual reuse. Original expiry
continues running even with no visible pills; replacement, clearing and host restart remove it.
The shelf and one-shot handoff remain host-owned: extensions cannot alter target identity,
foreground checks, expiry, authorization or iOS confirmation.

## Requested clipboard writes

`copy_to_clipboard` belongs to **This session** and writes plain text, code or links only
when requested. Its required `target` is `mac` or `ios`: a shared conversation and an open
socket do not establish which device the person intends to overwrite. There is no automatic
fallback to the Mac, no clipboard read tool and no clipboard history. The normal provider
transcript/audit may retain the tool's arguments, as with other agent calls.

`SessionClipboardService` admits one write per receiving socket, at most 16 in flight globally,
with 64 KiB of UTF-8 text per write and a ten-second receipt deadline. The ordinary case is one
small snippet and one device; the stress test submits 1,000 overlapping calls and proves that
only one frame and timer are admitted for that endpoint. The mirror retains at most 64 capable
connections and removes them on detach/park. Scanning these bounded identities is only on a
requested tool call; there is no poll or filesystem work. Socket encoding and the phone's
payload decoding run off the main actor. Only the bounded native pasteboard write touches the
platform UI actor.

An updated phone announces `clipboardReady` on its authenticated session socket after `hello`.
The host selects exactly one attached, still-authorized interactive connection belonging to
the current chat participant. Multiple matching iOS connections are refused rather than
broadcast to every paired device. The Mac clipboard is available only to the owner. The existing
notification interaction identity supplies the participant; clipboard delivery does not require
notification permission or use APNs. Older clients never announce readiness and older hosts
ignore that additive message; protocol versions stay unchanged.

The host sends `clipboardWrite` with a random request ID and expiration. iOS checks the exact
connection generation and active application state, rejects expired or oversized text, writes
with `localOnly: true` and verifies the resulting value before returning `clipboardResult`.
Only a receipt matching the request, socket and session reports success. Disconnect and timeout
report **unconfirmed**, since the write may have happened before the receipt was lost. A phone
in the background refuses; nothing queues for foregrounding and nothing replays after reconnect.
The receiving device must have a reasonably synchronized clock for the short expiration window.

This is host-owned behavior exposed through the existing MCP catalogue, not an extension
presentation component. Threading owns authorization, destination selection, overwrite semantics,
limits and receipt truth. There is no additional UI surface or replaceable clipboard authority.

## Requested notification preview

`notify_user` records each attempt — refusals included — in the window's in-memory
`NotificationTestLedger`, one record per chat, and does nothing else to the interface. The first
version selected and revealed a Push Test tab on every call; because `notify_user` is the ordinary
"tell me when it is done" tool, that moved the panel off the Simulator, browser or theme document
the person was using each time an agent finished. So an agent's request never opens, selects or
reveals anything. A **Push Test** tab that is already open refreshes in place, and one
with unsent edits keeps them and only reports the result.

A person opens the tab through the panel command (`panel.notificationTest`: the **+** menu, View,
the command palette, whose detail line makes it findable as "test notification"); Remote Access
settings point at it rather than growing a second sender. The name is sized to the strip: the
tab was "Test Notification" for one commit, and under Cyberpunk, Vaporwave and TUI that
truncated at the 180pt chip cap and ran past the edge of a 420pt panel holding the Simulator tab
beside it. Beside "iOS Simulator" in every stock theme the budget is about eleven characters, so
it is **Push Test** — the name the tab was first given — and the search vocabulary lives in the
detail line instead. `NotificationTestPaneTests` checks the pair fits, untruncated, in every stock
theme. It starts from the ledger's latest
record. `NotificationTestHosting` is the tab's only dependency, implemented by the tool
coordinator, so a send goes through `RequestedNotificationCommandService` exactly as
`notify_user` does — fresh event identity, fresh `target_ref` lookup, current consent. Recipient
and tap-target rows appear only when there is a choice: another participant to reach, or a link
the agent attached, shown as what it opens and disabled once expired. The tab is excluded from
durable layout persistence (`persisted(_:)` has no case for it), so notification text and opaque
references gain no copy on disk, and removing a chat's panel state forgets its ledger record. Delivery and registration rules live in
[notification-delivery.md](notification-delivery.md).

## The stdio bridge

`--mcp-config` names an endpoint the CLI resolves **once, at startup**. Everything above survives
a restart of the app; that one line does not. A session launched while Threading is closed fails
its handshake and spends the rest of its life with no Threading tools, and a session whose app
restarts mid-turn is left holding an address that no longer answers. The stable unix rendezvous
does not fix this by itself: the CLI still resolved the address once, and the window it resolved
it in is exactly the window where the app was not there.

A stdio server is resolved by *spawning* it, which moves the address inside a process we own,
where it can be retried. So the per-session configuration can name a helper instead of a URL:

```json
{"mcpServers": {"threading": {"type": "stdio",
  "command": "…/Contents/Helpers/threading-mcp-bridge",
  "args": ["--socket", "…/Threading/bridge/mcp.sock",
           "--cache", "…/bridge-catalogues/<session>.json"],
  "env": {"THREADING_SESSION_TOKEN": "…"}}}}
```

**It is opt-in, and off.** This is step 2 of the rollout in
[`durable-sessions.md`](../feature-drafts/durable-sessions.md) — the shim behind a setting, with
HTTP still available as the fallback while it settles. `usesMCPStdioBridge` is a behavioural
setting with no `presentations`, so `remotePolicy` resolves to `.hidden`: it produces no Settings
row and does not cross to the phone's mirror. `defaults write codes.threading
mcpStdioBridgeEnabled -bool true` turns it on for the next session launch, and a test injects it.

**One explicit decision, three transports.** The main-actor launch boundary snapshots the
injected `AppSettings`, helper bundle, bound unix path and TCP port into one
`MCPBridgeDecision`. `MCPSessionRegistry.binding(for:decision:)` is pure with respect to process
state: it has no default decision and does not recover `UserDefaults.standard` or
`MCPServer.shared`. Claude's config file, Codex's per-run overrides and ACP's injected binding are
all rendered from that snapshot. Without a single owner the three could disagree about whether a
session has a bridge, which is the kind of defect that shows up as one runtime silently losing
its tools while tests pass against a different defaults domain.

**Three conditions have to hold, and each failure is a fallback rather than an error.**
`bridgeInvocation` returns nil — leaving the launch on HTTP exactly as before the bridge existed
— when the **setting is off**; when the **helper is missing or not executable** in
`Contents/Helpers`, because a `command` naming a file that will not run produces a CLI reporting
a broken MCP server, which is worse than the port; and when the **rendezvous did not bind**,
because a socket without a ready listener is a bridge that can never connect. The startup gate
waits for both listener outcomes, so this covers path-length refusal, directory preparation,
listener failure, and cancellation rather than predicting only one failure mode. All three are
held by `MCPBridgeLaunchIntegrationTests` and the real-listener socket tests.

**The stdio form needs no port**, and that independence is the whole point. `writeConfiguration`
used to return nil when the listener had none; with a bridge invocation it writes the file
anyway, so a session configured before the listener is up — or while the app is closed — still
holds a working tool channel. Without one it falls back to the HTTP form and to returning nil,
unchanged.

**The other two transports carry the same two shapes.** Codex's `mcp_servers` table takes either
a `url` or a `command` plus `args`; they are alternatives, so the stdio form writes
`mcp_servers.threading.command` and `mcp_servers.threading.args` and **no** `url` — a table
carrying both would be asking Codex which of two places this server is. Normal Codex launches
omit `enabled_tools`: its process-lifetime allowlist cannot represent a plugin loaded later.
The server's session-scoped catalog and dispatch remain authoritative. Known tools still receive
per-tool `approval_mode` overrides from the provider-lifetime preapproval set either way, and the
settings-research one-shot (below) takes the same binding rather than a URL, so its scoped line is
pinned word-for-word in both forms. ACP's `McpServer` union tags only the extra transports: the
HTTP entry keeps its
`type: "http"`, `url` and `headers`, while the stdio entry is the untagged baseline — exactly
`name`, `command`, `args` and `env` — because `type` is not a member the stdio variant defines.
Cursor's `initialize` says the same thing from the other side: it advertises
`mcpCapabilities: {http: true, sse: true}` and never mentions stdio, which reads as "http and sse
*as well*".

**The cache is a per-session file.** The bridge caches the catalogue it last fetched, which is
what lets it answer `initialize` and `tools/list` with no app behind it; the app names that path
(`bridge-catalogues/<session>.json`) rather than letting the helper choose one, so socket, token
and cache stay one decision made beside the session's other per-session files. The directory is
in `MCPDefaults.cleanupDirectories`, so every sweep that revokes a session — `retainOnly`,
`remove`, `endAdHoc` — already removes it. A directory absent from that list is a directory that
grows without bound.

Nothing else about the bridge is the app's business: it forwards every frame verbatim to
`POST /mcp/<token>`, answers the handshake from its cache while the socket is unreachable,
refuses a `tools/call` in that window as a *result* (`isError`) rather than as a transport error
the model would never see, and re-announces `notifications/tools/list_changed` after any
reconnect. A version-one cached handshake with the former empty tools capability is upgraded to
`tools.listChanged: true`, because the bridge itself owns that reconnect announcement; otherwise
the catalogue is fetched and replayed without compiling a tool name into the helper, which is the
answer to the drift a second copy of `MCPToolCatalog` would cause.

<!-- MEASUREMENT -->

Grok native Chat receives the same private endpoint through ACP's `mcpServers` member on
`session/new` and `session/load`. This is per-process and per-session, so no `.mcp.json` or user
configuration is rewritten. Claude and Codex Terminal receive the same scoped server through
their launch configuration. Grok and OpenCode terminal sessions do not receive this registration:
Grok's TUI exposes only persistent MCP configuration, while OpenCode has a future path through its
local server once Threading owns and measures that lifecycle. Until those contracts exist, the
tools stay absent rather than appearing configured while calls cannot route.

One tool uses that routing as a data boundary rather than merely a destination.
`conversation_history` exists for any handoff destination with a scoped bridge and reads only the
normalised snapshot named by that destination session's id. Its argument is just an opaque page
cursor: the caller cannot supply a project, source session or filesystem path. The app resolves
lineage on the main actor, parses the snapshot off it, and returns a provider-neutral page of
visible dialogue and bounded tool context; private thinking is omitted. A `next_cursor` continues
large histories, and the response says when capture had to truncate. The tool lives in the
default-enabled **Conversation handoff** catalog group; turning that group off removes the
Continue menu because no continuation is then admitted.

The terminal runtimes without that bridge use explicit launch contracts rather than a fake
tool registration. OpenCode receives the same snapshot through its documented `--file` option;
Grok Terminal receives a bounded inline `<conversation_history>` because its TUI has neither an
ephemeral MCP flag nor an opening-file flag, and Antigravity Terminal receives the same inline
history as its `--prompt-interactive` opening, since its TUI reads MCP servers only from its
persistent configuration. Capture itself is independent of delivery: Grok's
documented Markdown export and OpenCode's documented JSON export are converted once when they are
the source, after which no consumer depends on either provider's private storage format.

The **This session** group uses the same routing to act rather than to read, and every tool in
it acts on the session the call arrived on — which is why none takes a session argument. An
agent can name and end its own conversation and no other. (The group's id is still
`session-lifecycle`: it is the key the user's disabled-groups set is stored under, so renaming
it would switch the group back on for everyone who had turned it off.)

`archive_session` is the one tool whose effect would destroy the call that asked for it —
archiving stops the agent — so it schedules rather than acts, and the archive lands after the
turn ends. The reasoning, the turn-end signal it waits on and the receipt it produces are in
[`sessions.md`](sessions.md).

The **Other sessions** group (`workspace-control`) is the first that sees past the calling
session — `list_sessions` and `send_to_session`, scoped to the calling session's own project
and added local checkouts of the same repository (see [control-plane.md](control-plane.md)).
The tools own wording only: scope, membership and every refusal live in
`WorkspaceControlPlane`, injected through `AgentToolDependencies`, so a future CLI or remote
binding cannot come away with looser answers than MCP gets. See
[`control-plane.md`](control-plane.md) for the contract, the per-surface delivery rules and
the provenance header every delivered message carries.

`set_session_name` writes the session's `agentTitle`, the same slot the terminal title and the
transcript's `ai-title` land in — deliberately not `customTitle`, which is the user's own rename
and outranks the agent everywhere. It goes through `ProjectStore.updateAgentTitle` rather than
validating anything itself, so a tool call is held to exactly the rule the two title transports
are held to: a name that is really the agent's, the account's or the project's is refused. That
refusal is **reported**, which is why `updateAgentTitle` returns a `Bool` — an agent told its
call succeeded when the name was dropped goes on to tell the user the session was renamed while
the sidebar still says what it said before. Two further outcomes are reported as successes with
a caveat rather than as failures, because both are the user's own settled choice: a `customTitle`
already showing, and **Settings ▸ Sidebar** set to ignore agent titles at all.

The tool writes as **`.chosen`** where the two transports write as `.reported`
(`AgentTitleSource`), and a reported write cannot displace a chosen name. Without that rule the
call worked and the sidebar never showed it: a PTY-attached Claude re-asserts its own `ai-title`
through the terminal title within seconds, and the turn-end transcript read re-reads the same
record, so the rename the user had just asked for was silently put back by both. Only another
chosen name moves it — the agent calling the tool again — or the user's own rename, which
outranks everything; see the naming ladder in [`sessions.md`](sessions.md).

Three deliberate choices in the launch line:

- **Threading tools are pre-approved by exact qualified name** in Claude's
  comma-separated `--allowedTools` value and by a tool-specific `approval_mode="approve"`
  override for Codex, or every image raises a permission prompt and the feature costs more
  attention than it saves. A server-name wildcard is not an identity boundary: MCP permits `__`
  inside a server name, the same delimiter clients use when flattening server and tool names.
  The list handed to a provider is a process-lifetime ceiling, not a copy of the first
  `tools/list`: it contains the globally enabled catalogue plus the closed Supervision identities
  whose grant and group switch may change live. That does not expose or authorize them;
  session-filtered `tools/list` and dispatch both read the current grant and Settings state.
  Normal Codex sessions have no fixed `enabled_tools` filter, so newly loaded plugin tools can
  also appear. They retain the provider's default approval policy unless individually preapproved;
  the server still checks their live group and session routing on every call.
  Threading's permission broker independently auto-allows only closed built-ins admitted by
  `MCPBuiltInToolRegistry`; unadvertised lookalikes and open-world extension tools still ask.
- **No `--strict-mcp-config`**, which would suppress the user's own MCP servers for every
  session Threading launches — a far larger change than adding one. The settings-research
  one-shot is the deliberate exception (below): it is our process answering our question, and
  a helper that loaded the user's servers and built-in tools would spend the user's tokens
  reading capability the answer must not use.
- **The `instructions` field of the `initialize` response** carries the "you have a panel,
  prefer it over describing a file" guidance. Capability alone does not change behaviour: an
  agent in a terminal has no reason to believe anything it emits can be seen as an image.
  Both clients consume those server instructions, so a separate system-prompt flag is not
  needed.

### Agent-facing discovery text

An MCP client may decide whether to load an individual tool schema from only the beginning of
the server's `initialize.instructions`. OpenAI's [MCP guidance](https://learn.chatgpt.com/docs/extend/mcp)
therefore requires the first 512 characters to be self-contained. `MCPToolCatalog.decisionPrefix`
owns that leading slice, and `MCPInstructionDefaults.decisionPrefixCharacterLimit` names the
budget. The all-groups regression test must fail if the prefix grows past it; do not truncate the
text at runtime, because a sentence cut in half is not guidance.

The prefix is a routing layer, not a miniature copy of the catalogue. It always tells an agent
that Threading tools may load lazily and that it must discover a matching tool before claiming an
in-app action is unavailable. It conditionally names only exceptional triggers whose miss is
costly or hard to recover from: cross-chat control (list, message, steer, wait, or inspect status),
Threading's own Browser, visual output, the user's explicit request to rename or close this chat,
and safe disk-full recovery. A rename/re-title request names `set_session_name`: two observed
Codex sessions otherwise answered that they could not rename the chat without ever discovering
or calling the advertised tool, leaving the first-prompt title unchanged on both Mac and iPhone.
The Browser route explicitly covers browsing, searching, and testing sites, and names
`browser_navigate` and `browser_snapshot` because a
generic browser integration can also be installed in the agent host; the word "browser" alone is
not enough to select Threading's session-scoped surface. `browser_navigate` creates the session tab
when none exists, so an empty panel is not a failed capability probe. A disabled group contributes
no promise. Reordering whole groups to put one workflow first merely trades that miss for another
and is not a discovery fix.

Claude Code's [MCP tool search](https://code.claude.com/docs/en/mcp#scale-with-mcp-tool-search)
also accepts `_meta["anthropic/alwaysLoad"]` on one tool descriptor. Threading sets it only on
`browser_navigate`, the entry point that creates a tab and returns a snapshot. This makes the
Browser actionable at the first turn without loading the entire browser catalogue or another
browser runtime. The flag is emitted only when that tool is in the session's `tools/list`;
disabling Browser still removes it. Codex's deferred MCP route continues to use the bounded
server instructions and tool metadata for discovery.

The 512-character budget applies to the server instructions, not separately to every tool
description. Individual descriptions still begin with the action and the words a user is likely
to say, because those openings are what semantic or deferred tool discovery has to match. Put the
decisive trigger and outcome first ("close/archive this chat", "notify me", "No space left on
device"); put mechanics, examples, return shape, and edge cases afterward. Group instructions hold
cross-tool sequencing and constraints. State each rule once at the narrowest layer that can carry
it, and promote it into the decision prefix only when an agent must know the route before its
schema is loaded.

The remainder of `initialize.instructions` is a compact routing catalogue, not the concatenation
of every group's full workflow prose. Some deferred-tool clients repeat the entire initialize
field beside each discovered schema; sending the long form there made one ordinary Browser turn
carry the same instructions dozens of times. `MCPInstructionDefaults.initializeInstructionCharacterLimit`
holds the all-groups payload to 4,096 characters. The prefix says that Threading's Browser is
already connected and explicitly forbids bootstrapping another browser runtime; the group title
and summary make the route discoverable; the exact tool description supplies the mechanics after
discovery. Scoped ad-hoc endpoints keep their narrow long-form group instructions because they
advertise only the few tools that scope admits.

Tool results are **plain text, with one exception**. A display tool has already drawn its image,
so the result costs a sentence rather than an image's worth of tokens — and it sidesteps the
undocumented question of what Claude Code does with an image returned from a tool.
`browser_screenshot` is the exception, because visual inspection is the tool's whole purpose: it
returns a standard MCP image block and caches the PNG. Capture is quiet by default: it leaves the
live Browser tab selected, while `show: true` deliberately preserves a user-visible image tab.
The agent seeing pixels and the user being navigated to evidence are separate actions. See
[`agent-browser.md`](agent-browser.md). `preview_app_theme` is the second, for the same reason:
it draws a theme on a sample window so the agent that authored it can look at it, with invented
rows in place of anything of the user's (see [`themes.md`](themes.md)).

## Command contract

Built-in identity stays closed in `MCPBuiltInTool` so capability ownership is compile-time typed.
`MCPTools.authoredDeclarations` is the single per-tool authoring surface: each generic declaration
owns its identity and wire name, concrete argument decoder, schema, behavior annotations, family,
group, Settings presentation, trace and workspace policy, panel-observation policy, and typed
application implementation binding. `MCPBuiltInToolRegistry` admits exactly one complete
descriptor per identity. A missing or duplicate declaration is omitted instead of being decoded,
advertised, enabled, or dispatched ambiguously.

`MCPToolCatalog.swift` now owns only group-level instructions and ordering; its tool rows are
projected from admitted declarations. Decoding, advertised definitions, enabled names, catalogue
rows, scoped definitions, Settings presentation, completeness checks, and execution all consume
the same descriptors. `AgentCommand` is a typed closure-backed value, not a payload enum: the
concrete `Sendable` argument value captured by the generic declaration reaches the matching
`MCPBuiltInToolExecuting` implementation without `Any`, string routing, or a command switch. Do
not bypass that registry with another name list or a direct built-in dispatch switch.

The catalog is also the runtime admission policy. Session-filtered `tools/list` and `MCPServer`
dispatch consume the same enabled definitions and current grant. Launch preapproval is derived
from the same admitted descriptors but is intentionally a ceiling: it additionally retains the
closed Supervision names that can become visible without relaunching the provider. A valid
built-in command whose group is disabled still decodes for diagnostics, but
`MCPToolCatalog.admits` refuses it before the application handler runs. External extension tools
use a separate open-world path and are omitted when their names are blank, duplicate another
enabled external tool, or collide with a built-in.

Native plugin registration/removal and tool-group setting changes announce
`notifications/tools/list_changed` to every connected event stream; grant changes remain scoped
to their session. The announcement carries no tool or session data. The client reads the fresh
session-scoped catalog. Do not turn its initial snapshot into Codex's fixed `enabled_tools`
filter: opening a Bluetooth pane after launch otherwise leaves every plugin tool invisible for
that process. Restricted settings-research launches still use their exact allowlist. Processes
started with the former normal-launch filter need one resume after updating; the host cannot
rewrite an existing provider process's arguments. `NativePluginToolRoutingTests` exercises
connection first, plugin load second, notification, relisting and live group removal over HTTP.
The SSE handshake includes an initial comment so streaming HTTP clients finish opening the
channel before the first notification; it carries no JSON-RPC message.

For Device Logs, `device_logs` also provides a stable built-in route present before any plugin
loads. `DeviceLogPanelToolRouter` opens no independent capture: the coordinator reveals the
session's existing regular/Bluetooth section and the router joins initial verification before
forwarding state/configure/read/wait/reveal to the declared plugin tool. This handles clients
that do not refresh their initial tool list despite notifications. Both tool-group settings
remain enforced. `device_log_prepare` remains the optional tap-preparation path; ordinary panel
inspection does not need tap consent. See [plugins.md](plugins.md#one-device-logs-view-for-people-and-agents).

`MCPToolCall` remains only as a compatibility alias at the transport boundary.
`AgentToolCoordinator` implements the narrow typed execution protocol and common observation
policy, while capability extensions own project, display, panel, extension-authoring,
browser-interaction and browser-inspection behavior. Adding a built-in requires its closed typed
identity, one complete declaration, and the typed implementation—there are no decoding,
catalogue, annotation, or UI-routing inventories to edit in parallel.

MCP behavior annotations are emitted from the typed identity as conservative promises to
clients. Unknown or state-changing behavior is not marked read-only or idempotent. Tools that
can affect resources beyond Threading's local process are marked open-world.

### Signed iPhone install discovery

`ios_install_guide` is a read-only built-in in the existing Simulators group. Its description
names cellular, mobile data, signed IPA, native chat and TUI so deferred tool search can find
the workflow. The short group summary names the guide too; the decision-prefix budget is
unchanged. The complete declaration lives in `MCPiOSInstallGuide.swift`. It returns a bundled
helper path and shell instructions, without publishing or installing anything on discovery.
The helper is bundled with the Mac app and works from any checkout. Remote execution sessions
do not receive it because its path and signing tools belong to this Mac. See
[releasing.md](releasing.md#temporary-signed-iphone-downloads) for lifecycle and verification.

### The mail notice endpoint

The listener's fourth hook route, `/mail-notice/<token>?event=…`, is the only one whose reply an
agent reads: hook JSON carrying one host-authored mail notice, or an empty 200
(`MCPServerMailNotice.swift`, `MacMailHookOutput`). It shares the session tokens and the
socket/port fallback with lifecycle reports and answers within the hook's 2-second budget. See
[`session-activity.md`](session-activity.md#answering-mail-hooks).

The four `mail_*` tools are ordinary built-ins in the `workspace-control` group, declared in
`MCPMailTools.swift` and appended to `authoredDeclarations` in one line, so the shared registry
files change only additively. `MCPRemoteSessionToolScope` admits them for remote-host sessions
whose mailbox is this Mac's; a session whose mailbox lives on its host
(`RemoteSessionMailboxes.keepsMailOnHost`) gets them from the host's `threading-mail` server
instead, and `MCPToolCatalog.definitions(for:)` removes them here, so each tool has one answer.

## Scoped ad-hoc endpoints and the AI settings search

The settings search's Ask AI button runs a one-shot helper (`SettingsSearchResearch`) that must
see **one tool** — `list_settings`, the read-only catalogue of Settings pages — and nothing of
the session surface. Client-side flags alone cannot deliver that: `--allowedTools` is
pre-approval, not visibility, and a cheap model handed sixty schemas in `tools/list` spends its
run reading them. So the restriction is the server's:

- `MCPSessionRegistry.beginAdHoc(allowedTools:)` mints a **synthetic** session id, a token, and
  a scope. The id exists only in the registry; `endAdHoc` revokes it when the run finishes.
- The retain sweep (`retainOnly`) skips ad-hoc ids. They are not `ProjectStore`'s to revoke,
  and without the exemption a helper lost its endpoint mid-run whenever any unrelated session
  was deleted.
- `MCPServer` consults the scope in **all three** places the enabled catalogue is consulted
  globally — `tools/list` advertises `scopedDefinitions`, dispatch admits via `scopedAdmits`
  over the same list, and `initialize` carries `scopedInstructions` (only the groups owning a
  scoped tool, no panel addendum). The same-list invariant holds inside a scope or the scope
  is a lie.
- The scope deliberately ignores the user's group toggles: the run *is* the user's explicit
  click, naming exactly these tools. Toggles govern what full sessions may reach.

The launch line is built by `AgentLauncher.settingsResearchCommand` on whichever runtime claims
`.headlessResearch` (Claude first, then Codex). Discovery supplies enabled candidate accounts;
the search checks each candidate with its CLI's auth-status command on one worker, within a
20-second total budget, before choosing one. A config directory alone can remain after sign-out,
so it cannot prove the helper
can run. The chosen account is routed through `AgentAccountRouting`, including `env -u` for a
default login and an explicit config directory for an alternate one. The run has
`codexResearchPlan`'s read-only sandbox posture and no session of ours, plus the scoped MCP
wiring. Claude runs `--print --output-format json --tools ''
--strict-mcp-config` with only `mcp__threading__list_settings` pre-approved; Codex takes the
per-run `mcp_servers` overrides plus `--skip-git-repo-check`, because the run works in a
scratch directory. The command lines are pinned word-for-word in `AgentLaunchQuotingTests`, and
the capability pairing (a plan exists exactly where `.headlessResearch` is claimed) is what
lets the Ask AI affordance hide by asking `SettingsSearchResearch.provider` instead of naming a
runtime.

`list_settings` itself answers with page ids, titles, groups, each page's search vocabulary,
and the individual settings a page holds (title plus section). Built-in rows are projected from
`AppSettingDefinitions.all` through `SettingsPages.all`, the same catalogue both search paths
read; extension pages join at that projection. It holds no values: which
pages exist is not a secret, what is set on them stays behind the pages. The helper's reply is
JSON naming page ids and optionally a setting's title; `SettingsSearchResearch.validated` lets
through only destinations the catalogue vouches for (an unknown page id gets one second chance
as a title; an unknown setting title quietly degrades to the page), so the UI never navigates
on an invented destination. A vouched-for setting travels to the suggestion row as its anchor:
the row shows the full path ("General › Notifications › Alert sound") and opening it scrolls
to and marks the row through `SettingsRowReveal`, the same jump the sidebar's keyword results
make.

The answer is deliberately hard to lose once bought. The suggestions surface is a
`NavigationHistory.Page` (`.settingsAISearch`), so opening a suggestion leaves it one Back
step away; and `SettingsAISearchViewController.begin` re-shows a held answer for an unchanged
query instead of re-running, which makes the Ask AI button itself the other way back. Only a
changed query spends a new run.

## Display Panel

The panel normally belongs to the selected session and presents that session's persisted tabs.
Built-in session surfaces exposed as commands use the same `AppCommands` identity in the View
menu, command palette, Keyboard settings, and the panel's `+` menu. Attachments is
`view.attachments`: invoking it opens the current session's singleton Attachments tab, while the
palette's ordinary session-input step can select a chat when none is current. The `+` menu reads
that command's resolved shortcut rather than describing the same action anonymously.
**Current Theme is the deliberate app-wide exception.** It temporarily replaces the visible tab
strip with one non-persisted inspector while leaving both per-session tab lists untouched. It is
not offered by the tab `+`, cannot be reordered or transferred, and stays visible when the user
selects another conversation. An explicit request for a session surface — Browser, Review,
Terminal, Overview, Attachments, Subagents, or a transferred tab — exits the inspector and
returns to the selected session's tabs. This lets a conversation remain alongside the theme being
discussed without pretending an app-wide document belongs to that conversation.

`DisplayContent.Body` is an enum, so the panel shows a `ThemedImagePreview`, a `WKWebView`, or a
native semantic scene and the `⋯` menu offers only the actions that fit — an image and a document
share almost nothing worth acting on.

**Overview is the session's two-part operational reading.** Info and Activity share one singleton
tab and a host-owned segmented control, Info leading as the default section. `view.files` and
**⌘P** select Activity; `view.info` and **⌘⇧I** select Info. Only the selected child is attached, so Activity does not construct process
rows or start Info's polling, and Info does not expand the filesystem. The old persisted `.files`
and `.info` kinds now encode the selected section; on restore, a legacy layout containing both
singleton tabs is merged into one Overview, with the active legacy tab deciding the section and
surviving identity. When a person opens an otherwise empty panel by hand, it shows a synthetic
Info-first Overview that is absent from persistence and the agent-facing tab list; selecting a
surface explicitly materializes the ordinary persisted Overview.

**Overview's Info section owns the detailed session receipt as well as live processes.** Its Usage
section projects the provider-neutral transcript ledger into a lifetime Total reading, token
categories, cost provenance and a six-model maximum; Main agent and Subagents readings appear
only when the session delegated work, and a session that used one model names it on the Total
row rather than listing it under Models, so the receipt states each figure once. The projection
and machine-wide session index are prepared on a utility queue; the fixed form never receives raw
response records. Info keeps its existing visibility boundary for process and port polling, while
the usage snapshot can update from a completed transcript scan without starting that poll. A
process row unfolds on a click into the poll's facts and the launch command one flag per line,
bounded, with the open rows remembered across the rebuild a changed process tree causes; see
[`design-system.md`](design-system.md#2026-09-03--a-launch-command-is-a-paragraph-and-a-row-is-a-line).

**Overview's Activity section is the filesystem-shaped account of agent work.**
`AgentWorkSummaryView` supplies the bounded repository atlas and recent action overview above
`FileTreeViewController`; the outline below remains the ordinary lazy file browser and annotates
its visible rows with exact read/edit totals. A directory total is maintained incrementally from
file events, not computed by walking its subtree. Row queries contain only the current viewport,
cache at most 256 paths, and run through `AgentWorkTraceStore`'s utility worker. Closed directories
are neither enumerated nor represented by views merely because Overview opened.

**Observed work has three feeds and one honest absence.**
A rendered conversation records each tool call as it streams, from `ConversationViewController`.
A session Threading does not render has no such stream — its calls reach us as PTY bytes — so for
a long time Activity drew the whole repository and reported zeros beside it: measured on this
machine, 179 of one project's 183 sessions. `AgentWorkHydration` closes that by folding the
session's *own transcript* in, through `TranscriptReplay.toolCalls`, which is `read`'s sibling:
same closed `TranscriptReplayFormat` set, same record-to-event mapping, two deliberate
differences.

- **It resumes.** `JSONLReader.forEachRecord(at:from:limit:)` returns the position just past the
  last record delivered, and `AgentSessionWorkTrace.transcriptOffset` persists it beside the work
  it counted. The in-memory call-id dedupe cannot survive a relaunch; this can, which is the
  difference between re-reading a transcript and re-*counting* it.
- **It keeps each record's own timestamp.** `[StreamEvent]` carries none, which is why the replay
  seed stamps its whole reduction `distantPast` — honest for a footprint, useless for recency, and
  actively wrong here in a second way: stamping folded-in work `Date()` would light the map's glow,
  and start its refresh timer, for every old session whose tab was opened.

Three rules keep repeated passes honest, and they live in the worker beside the trace:
a trace holding work but no offset is a conversation that **changed surface**, so the transcript is
adopted at its current end rather than counted from the top; a file **shorter** than the position
already consumed is a different conversation (a fork's copy, a rewritten rollout), so that session
starts over; and everything else is `size > offset`, which is the entire cost of a pass with
nothing to do.

That cheapness is what lets the trigger sites be blunt: the `turnFinished` lifecycle hook a
terminal session already carries, the inferred activity edge for a session whose runtime or user
has no hooks, and explicitly selecting Overview's Activity section. **No hook is registered per tool call** — every hook
is a process spawned on the agent's own turn boundary, so that would buy this panel with the
user's latency on every `Read`, and the transcript already holds every call by the time the turn
ends. Measured, Debug: 2,000 calls fold in in 184 ms on the worker queue, a resumed pass over the
same file costs 0.07 ms, and twenty triggers cost 0.3 ms *on the main actor* between them. Calls
are applied one at a time through the same incremental path live events take — the first shape
merged a delta trace and called `rebuildDirectories`, which is O(every file every session in the
project has touched), per turn, for a reading that changed one directory.

This is capability-shaped, not runtime-shaped: `.transcriptReplay` is the fact that a normalizable
local conversation exists, so Claude and Codex are covered today and a sixth runtime is covered the
day it earns the capability.

**Under both sits the neutral floor: what the checkout saw.** A transcript cannot name a file a
shell command wrote, and for Grok and OpenCode there is no transcript at all — but every session
in a git checkout already leaves a before and an end tree behind per turn, because
`GitTurnBaselineStore` captures one for the Git Review pane. `AgentWorkHydration` folds those pairs
in through `GitReviewReader.checkpointChangedPaths`, which is deliberately `--name-only`: a path is
the whole of what a tree pair may claim. Four rules keep it from overstating itself.

- **It is counted apart.** `AgentFileWork.observedCount` is never folded into `editCount`, draws
  colourless rather than in the accent (`FileActivityInk.observed`), is spoken as "observed
  changes", and reads `C n` on a tree row. An edit count is a tool naming the file it wrote; a
  changed count is the repository noticing a difference, and the card has to say which one a mark
  is.
- **It never says what an exact signal already said.** A path in the turn's own
  `claimedEditPaths` is skipped, and so is one this session exactly edited inside the turn's window
  — which is how a transcript-fed terminal chat avoids recording its own edits a second time as
  anonymous deltas. The window comparison is the direction that is sound: a claimed path is
  certainly this chat's, while an unclaimed one is merely unproven.
- **It resumes, like feed A.** `observedCheckpointOrdinal` persists beside the work it counted;
  checkpoints are folded ascending, at most `checkpointsPerPass` at a time, and the pass re-arms
  itself while any remain. An identical tree pair costs no process at all, which is most turns. An
  unreadable checkpoint still moves the resume point: its refs are gone, no later pass can read it
  either, and retrying would spend a process per turn forever.
- **It is one serial `.utility` queue.** Backfilling a session with fifty retained checkpoints
  must not fan out into fifty concurrent `git diff`s, or wait in front of a diff somebody is
  looking at.

**"Nobody was watching" and "this chat did nothing" are no longer the same picture.**
`AgentWorkSource` resolves one session to `.live`, `.transcript`, `.gitObserved` or
`.unavailable(reason)` from three facts that are all in-memory lookups, because the card asks on
every refresh. It decides two things: whether the card draws at all, and which counts it is
entitled to show. A source that cannot see a read withholds the read count rather than printing
zero, hides the action row and the ribbon it can only leave empty, and legends its marks as
changed files. A session with no source at all draws no atlas, no counts and no ribbon — only the
sentence saying which of the two absences it is, since "this runtime keeps no transcript Threading
can read" and "no transcript for this session yet" have different futures. Project scope resolves
to `.live` and never reaches that state: one unwatchable session says nothing about the rest.

The one feed still unbuilt is B, OpenCode's and Grok's supported `export`, and it is gated on a
measurement rather than on work; see
[`observed-work-for-terminal-sessions.md`](../feature-drafts/observed-work-for-terminal-sessions.md).

**The panel's one header row ends in two controls: `+`, and the panel's own toggle.** The toggle
sits outermost with `+` beside it, and it runs through the same `onClose` the last tab closing
already used, so the window collapses the split item one way rather than two. It hides nothing
but the pane: the tabs are waiting when the panel is next opened, as a dormant session's
scrollback is. It is the *pane's* control, not a tab's — a tab chip carries its own ✕, drawn on
the chip. Current Theme hides `+` and the session-only decoration beside it, because those act on
a chat's tabs and the global document is not one; the toggle stays, because the pane is on screen
either way. The sidebar at the other edge of the window has no equivalent — it is one column with
one toggle, and the trailing panel is the pane that arrives unasked when an agent displays
something, which is what earns it a way out where the eye already is.

**Closing the panel dismisses the content revision, not the session's tabs.** The window records
the panel controller's O(1), in-memory revision when the user hides it. Selecting another chat and
returning compares that revision after the ordinary lazy restore: unchanged content stays hidden,
while a new chart, navigation, attachment, or other panel mutation advances the revision and
restores the automatic reveal. Session switching itself never advances or overwrites this choice,
and deleting a session removes both sides of the comparison. A plain hidden bit was not enough:
it would either resurrect the same chart on every return or keep genuinely new output invisible.

**That corner control is the *same* toggle the session header holds, not a second one.**
`DisplayPanelToggle` states the symbol (`sidebar.trailing`) and the copy once; the session
header's actions group draws it while the panel is shut, and `updatePaneToggleSelection` hides
that copy for exactly as long as the panel draws its own — so the switch is never offered twice,
a pane's width apart. Both are `.toolbar` icon buttons at `PaneHeaderDefaults.inset` from their
pane's trailing edge, and the two headers are one band, so the button is at the same point of the
window in both states: pressing it opens the pane **underneath a control that never moved**.
`DisplayPaneLayoutTests.testThePanelsToggleKeepsItsPlaceWhenThePanelOpensUnderIt` asserts the two
frames match in the window's coordinates, which is the whole claim.

The corner held an `xmark` first (2026-08). It read as "close" where the toolbar read as
"toggle", and — worse — the act of opening the panel pushed the real toggle a pane's width to the
left of where the eye had just been, so the way back was neither where it was pressed nor what it
looked like. The ink still differs by ground and should: the panel paints itself in the app
theme's surface (`inkSource: .chrome`) while the toolbar's copy floats over the terminal's
palette (`.backdrop`). Same control, same place, each inked for what is behind it.

The floor moves with that row. `DisplayPaneDefaults.slimmestWidth` is stated as its parts —
`PaneHeaderDefaults.inset + toolbarButtonWidth + controlGap + toolbarButtonWidth` — so adding a
control moves the number rather than leaving it a literal that quietly stops meaning "the pane's
own chrome". Matching the session header's button size raised it from 60 to 82, and a pane
minimum is also a window minimum: 22pt of window width is what the corner control being the
*same button* costs. What the floor does *not* include is the tab strip: both of the strip's
trailing constraints sit at 999, so at the floor the strip closes to nothing instead of being
asked for a negative width and having AppKit break a required constraint to grant it. That is the
same rule the strip already follows for `fittingSize` (below), stated in the one other place the
pane could still charge for it.

**Shown image and HTML output are attachments, not a second presentation model.** Every `display_image`
used to open a tab that coexisted with the ones before it, so an afternoon of charts left a strip
of identical `photo` glyphs whose titles truncated to nothing in a 300pt pane — and the same call
had *already* recorded the file into `SessionAttachmentStore` before opening the tab. The panel was
stating one fact twice: once as a strip that could not be read, and once as a list that could. The
list is the chronology — newest first, dated, capped, persisted, pruned when a file goes; the
pane's preview and `MediaInspectorView` are the closeup. HTML is the same kind of durable evidence:
`display_html` writes the supplied bytes into the session attachment store and the Attachments pane
previews them in a non-persistent `WKWebView`. `display_scene` and `display_compare_files` remain
live panel documents. A **browser capture** becomes one only when its call explicitly sets
`show: true`; the default `browser_screenshot` caches and returns pixels to the agent without
replacing the live Browser tab. An isolated run's final frame is explicitly presented. These are
panel state rather than a file this session exchanged.

This distinction is the notification boundary too. A generated image or HTML document is copied
as an **immutable capture**, even when its source is already in the checkout. Reusing
`progress.png` for ten steps produces ten attachment identities and ten preserved byte sequences;
a notification for step three must never reopen step ten's overwritten chart. Hosted work is not
turned into synthetic HTML: `browser_navigate` points at the live browser tab that loaded its URL.
Extension panels remain semantic live panels. On iPhone, the process continues to run on the Mac
while the existing `ExtensionPanel` tree is rendered with native SwiftUI controls and actions are
relayed against the generation that produced it. A companion `remoteSurface` is deliberately not
mirrored as pixels; its required semantic root is the portable fallback. There is no
`Presentation`, `Inspection`, or generic web-payload object beside Attachments just to make these
things addressable.

Three consequences worth keeping:

- **The tool points at the row it just made.** `record(declared:)` returns the `SessionAttachment`,
  and `SessionAttachmentsViewController.showAttachment(at:)` selects and scrolls to it — the
  identity comes from the store rather than from re-finding the file in the list, which matters
  because a declared file from outside the checkout is *copied* and so is listed under a path the
  caller never saw. Being asked to show a picture is an instruction, so it also resets the
  All/Agent/You filter when that filter would hide the row; the filter is a convenience.
- **A session with no project keeps the old tab.** `makeAttachments` needs a folder to belong to,
  so there is no list to route to. `DisplayContent.Body.image` / `.html` and their branches of
  `addContentTab` remain for exactly that fallback and for nothing else.
- **A persisted image tab converts on restore.** Its source is recorded through the declared door
  and the tab is dropped with its cached PNG; a source that has since been deleted drops the tab
  anyway, since the list prunes dead files regardless. The conversion is deferred until
  `tabsBySession` holds the session's tabs, and that ordering is load-bearing for the same reason
  it is in the store: recording announces synchronously, this controller answers by ensuring its
  Attachments tab, and that call re-enters `restoreIfNeeded` — which is a no-op only once the tabs
  are in place. Converting inside the restore loop re-restores the same layout per image until the
  stack is gone.

`display_chart` is how an agent reports numbers. It takes **data, not geometry** — `categories`,
one `series` of values each, a unit, a format — and Threading owns the scale, the axes, the ticks,
the legend, the categorical palette, hover, focus and the VoiceOver summary. That altitude is the
whole point of a separate tool: `display_scene` below asks the caller for normalized rectangles,
and a model asked for rectangles will confidently draw a 42 shorter than the 18 beside it. Nothing
about the appearance crosses the wire, so a chart drawn in one theme and reopened in another is
right both times.

It renders on the chart stack the Usage dashboard already uses. `ThemedChartModel` gained a mark
(line or bar), an x-axis mode (time or categories) and an orientation; `ThemedChartGeometry` was
not touched. Two consequences worth knowing before changing either:

- **A categorical axis is an ordinal domain carried in the time slot** — category *i* is second
  *i* — so one downsampler, one stacking rule and one interpolator serve both domains. A parallel
  scale type would have duplicated all three and let them drift.
- **A band scale falls out of the range, not out of new code.** `ThemedChartModel.categorical`
  widens the domain to `-0.5 ... n-0.5`, which centres each bar in a band of equal width; without
  the half-step the first and last bar are cut in half by the plot edges. A bar is then just
  `baselineY → y` in the space a line already uses, so **grouped and stacked bars need no geometry
  of their own**: `.independent` puts every foot on zero and `.stackedBands` puts it on the running
  total, both already computed for the curve grammar.

**A chart's words are text, and were measured as such.** Drawn in `Design.Text.tertiary` — the
right role for chrome — the axis ticks and category names came out at **3.03:1** against a light
ground, and the grid rules at 1.88:1: correct by the design system's vocabulary and too faint to
read. Axis text is now `secondary` (7.8:1), a bar's own number is full `label` strength (14.9:1)
because it is the content rather than the chrome, and the system grid alpha went 0.42 → 0.68
(3.95:1). `ChartTests` renders the card in both appearances and measures the dominant text colour
against its own background, so a role change that dims the axis again fails rather than merely
looking wrong. This is shared with the Usage dashboard, deliberately: its axis had the same
problem.

**A category name is a word in a fixed slot, so pointing at the slot has to answer.** A ranking's
leading gutter is 108 points; an agent's categories are paths, test names and file names, so most
real charts draw `/tmp/claude-5…` and `~/Library/Appli…` down the edge. The reader's move is to
point at the stub — which used to land outside `plotRect` and select nothing, because hover was
answered only over the marks. The **name and the band it labels are one target**: `hoverRect` is
the plot plus the gutter the category names are drawn in (the leading gutter for a ranking, the
bottom band for a vertical categorical chart), so a name too long to print is read by pointing at
it. This is deliberately not extended to a time axis, whose leading gutter holds *values* — a
hover there would be answered by whichever point happens to sit against the left edge.

What it answers with is one list, `inspectionLines(for:series:)`, shared by the tooltip and the
accessibility value so the picture and the spoken sentence cannot disagree. The line the list
gained is the **reading**: a time series' `label` already *is* its reading (`42%`, `US$1.20`) and
stating the value beside it would say the same thing twice, but a categorical point's label is its
name, and a compressed ranking prints no number next to a bar thinner than
`Design.Chart.barValueLabelThickness`. Without it, hovering a thin bar named the category and no
quantity at all. Empty strings are dropped too — one series needs no key, so `series.title` is
routinely `""`, and joining it opened every single-series tooltip with a blank line.

**The tooltip is measured with the options it is drawn with, and `.usesFontLeading` is not among
them.** The box was clipping its last line for the second time. The first was placement — the box
flipped away from the far edge and nothing pulled it back from the near one — and the arithmetic
was checked against that twice more before the second report was believed. It was not the size
either, in the sense of a rounding error: `boundingRect` honours `.usesFontLeading` and drawing
into an *unflipped* context ignores it, which is every ordinary `NSView` and this chart. Measured
at SF 11pt, the same reading is 13 points per line to the measurement and 14 to the draw, so a
five-fragment box was 65 points tall and laid out 70. Dropping the option makes both passes agree
in either context — by construction rather than by coincidence, which is the only property worth
having when one number decides what the other one clips.

No assertion about `boundingRect` could have seen this, because the two calls that disagreed with
the screen agreed with each other. `ChartTooltipGeometryTests` therefore draws the string into an
unflipped bitmap with room to spare and reads `NSStringDrawingContext.totalBounds` — what the text
*wanted*, rather than what the rectangle allowed.

Three more rules here were arrived at by rendering the fixtures and looking at them, and every
assertion passed while each was wrong. A chart whose view is left on its autoresizing mask keeps
the zero frame it was built with and draws a perfect title over an empty rectangle. A bar's own
number lands next to a grid rule by construction — the top of a tall bar is near a gridline — so
it is drawn on a plate of the chart's own background, and **a stacked bar prints no per-segment
number at all**: the figure reads as a running total, and its plate punches a hole in the rule
behind it. Finally the value axis is rounded up to a *nice* ceiling (`ChartCardView.axisCeiling`)
rather than fitted to the data, because a true axis labelled 73.4 ms and 55.1 ms tells nobody
anything; the step ladder is fine-grained because a coarse one leaves a third of the plot empty.

**A tab that holds a value builds its own controller, and the pane has to own it.**
`installedController` is weak on purpose — it points at controllers the *tab* keeps alive, like a
browser or a review — so a controller the pane constructs from data (a chart, a semantic scene)
has no other owner: it deallocates the instant it is installed, the weak reference empties, and
the next `installHosted` finds nothing to unparent. The orphaned view then stays in the panel for
the life of the session with every later tab drawing on top of it. `ownedController` holds those,
and the assignment happens *after* the outgoing view is unparented — releasing first reproduces
the original bug exactly. Reported from the running app as "the tabs overlap", and the scene path
had been doing it since it shipped.

**A cached controller returning to the pane must catch up with the theme before it is shown.**
Opening Settings and changing sessions both detach the active tab without releasing it. The global
theme sweep walks windows, so a retained Attachments, Overview, Review or extension-panel tree can
miss the switch and return with layer colours frozen under the theme it left. `installHosted`
therefore calls `AppThemeRefresh.repaintIfNeeded` after mounting the controller: the refresh
generation makes an ordinary tab switch O(1), while a tree detached for a sweep is repaired once at
the common host boundary.

**Pane content states height as a preference.** A required height constraint inside the panel
becomes the window's own minimum size, so a chart in the side pane stopped the window being made
shorter until its tab was closed. The card's minimum is `.defaultHigh` and the chart's vertical
compression resistance is low, so a short pane compresses the plot instead of pinning the window
open. `ChartTests` asserts there is no required height constraint anywhere in the card.

**Stretch a value axis; never stretch a category axis.** The pane used to pin the card top *and*
bottom, so every chart was as tall as the panel: a ranking of eight places in a full-height pane
drew eight 130-point bands that were almost entirely gap, and the same bars at any other pane
height were a different picture of the same numbers. Which axis carries the categories decides
who may take the room. A ranking runs its categories **down the page**, so
`ChartCardView.boundedHeight(for:)` gives it a row per category and the pane keeps the rest as
ground under the chart; a column, line or area chart puts the *value* on the vertical axis, which
is data a taller plot resolves better, and still fills the pane. The bound is `.defaultHigh` and
the card's foot is `lessThanOrEqualTo` the pane's, so a pane shorter than the chart compresses it
exactly as before — the rule above is not weakened by this one.

The transcript's ceiling (`maximumCardHeight`) deliberately does **not** apply to the pane. It
exists so one chart cannot become a row nobody can scroll past; the panel is where a reader went
*to see the ranking*, and forty rows there should be forty rows tall. So `preferredHeight` (the
virtualized row's answer) and `boundedHeight` (the pane's) agree up to the ceiling and diverge
above it, which is the one place the panel and the transcript are allowed to differ.

**A value axis is stretched, not stretched *thin*.** Taking the pane is right until the plot has
stopped being a picture: a panel dragged narrow drew 700 points of column over 120 points of plot,
bars reduced to threads with nowhere under them to write the names of the categories they measure.
`ChartCardView.applyPlotCeiling` caps the plot at `Design.Chart.maximumPlotAspect` — two, because
a chart *is* allowed to be portrait in a tall pane; the cap is for what happens past that — and
the pane's fill drops to a preference below it, since a required foot outranks any ceiling.

The ceiling is a **constant**, refreshed from the card's own `layout()`, and never a multiple of
`widthAnchor`. A constraint tying two dimensions together can be satisfied from either end, so the
first version left the solver free to widen the *pane* instead of shortening the chart — and it
did, holding an 82-point panel open at 307. Nothing in the card relates a height to a width, which
is what makes it impossible for a chart to decide how narrow its pane may be.

**Nor may a title decide it.** The same panel would not be dragged below 854 points with the
reported chart open, because a split item is positioned at its holding priority (260) while an
`NSTextField` resists compression at 750: a sentence held inside the card by a required `<=` was
simply the pane's floor, and a pane minimum in a split window is the window's own. The title
truncates and states itself in full on the pointer, at `Design.Priority.belowFittingSize` — one
token now, since the panel's caption, its placeholder, its tab strip and the session inspector's
path had each been fixed for this separately.

**And only the string can promise the ellipsis.** With the resistance lowered, the render showed
the title clipped mid-glyph rather than truncated: an attributed label carries its own paragraph
style, and it outranks the field's `lineBreakMode`, so a card set to truncate in the way every
caller expresses it was still clipping. The line-break mode goes in the attributed string
(`ChartCardView.truncating`), and what the render found is now an assertion.

The width axis has the same failure mode and its own bound: `Design.Chart.barGroupExtent` caps a
bar group at `maximumBarThickness` per bar, so a two-category comparison across a wide pane draws
bars rather than a pair of 300-point slabs. A bar's thickness carries no reading — only its length
does — so past the cap the band keeps the slack as gap, and grouped bars stay adjacent because the
cap is per bar rather than per group.

The same `ChartCardView` serves both surfaces, so the panel and the transcript cannot disagree
about what a chart looks like. In a natively rendered conversation the chart is drawn **inline, on
the tool call that produced it** — `ConversationTimeline.ToolCall.chart`, decoded from the call's
own arguments exactly as its diff is, so the row is the record of what was done *and* the picture
it produced rather than a line saying a chart was drawn somewhere else. A chart row survives the
turn fold for the same reason a decided permission card does: it is part of the answer, not work
done on the way to it. A refused call falls back to the ordinary tool row and shows what the panel
said about it. Terminal sessions get the pane tab only, which is also the only surface that
persists.

`ChartSpec` validates at the boundary and **fails loudly with a sentence the caller can act on** —
which series, how many values, how many categories — because the caller is a model holding the
data and can fix its own call; a silently truncated chart is a wrong picture with no warning. The
mark cap is on the *product* of series and categories and sits well below the two per-axis caps
multiplied together, or it would never refuse anything. The tab keeps the values, so the numbers
can be handed back as a TSV: a picture of numbers you cannot get the numbers out of is a dead end.

**A content view that fills the pane carries its own controls.** Those two actions — the picture
and the numbers behind it — are buttons in `ChartPaneViewController`'s own footer rather than
items in the panel's `⋯` menu, where every other content kind keeps them. `hostedView` is added
last so that it layers over the image and web surfaces, and it runs from under the header to the
foot of the pane, so for a chart the `⋯` sat beneath an opaque ground: the copy the panel offered
could not be clicked at all. `makeContentEntries` now returns nothing for a chart and says why.

The picture is `cacheDisplay`ed from the live card rather than re-rendered from the spec, on the
ground and with the air a pane gives it. A second renderer would be a second chart — differing in
the theme, the width and which category names were thinned to fit, which is exactly what a picture
is taken to preserve — and a card is transparent, so without the ground it pastes as dark axis ink
onto whatever the document underneath happens to be.

`display_scene` is the generic non-HTML visualization bridge, and after `display_chart` it is for
geometry the caller *already has* rather than for measured values. Its value is the same bounded
`ExtensionScene` used by safe extension panels: normalized rectangles, host-owned shapes,
semantic colour roles, labels, detail, selection, and accessibility. `SemanticSceneView` renders
those marks through Threading's design system, so an external MCP can supply a treemap, heatmap,
timeline, dependency map, scatter plot, or bubble plot without introducing a domain-specific
AppKit view. The scene persists as data with its tab.

This deliberately composes with user MCP servers. For example, ArtifactKit's external stdio
server returns `structuredContent.scene`; the agent passes that value to Threading's
session-scoped `display_scene` tool. The one-off display command strips mark action identifiers:
after the tool call returns there is no process waiting for a later click. A persistent safe
extension panel can render the same scene and keep action routing because its extension process
owns a continuing panel session.

**The picture is a control.** An image the agent just produced is the thing the user most wants
to inspect, so a click, Space/Return, the trackpad's preview gesture, VoiceOver's press, and the
`⋯` menu's first item all open `MediaInspectorView` inside the current window. Secondary click
and Accessibility's Show Menu action report a semantic menu anchor to the host: in Attachments,
the large preview therefore presents the exact same Open, Finder, Copy, comparison, and chat
entries as its selected chronology row rather than owning a second file-action list in Design.
For a plain image tab, the display pane passes that anchor to the same content-menu builder its
footer `⋯` uses, so the pointer and Accessibility routes offer the footer's current image actions.
The app-owned inspector begins fitted, toggles Fit/100% on double-click or Z, magnifies around the
pointer, pans, and walks the source collection with arrows, swipes, or its thumbnail rail. Space,
Escape, or a click on the dimmed window around it closes and restores the source's focus — the
surface opens on a scrim over the whole content view, because the app's own header band is the
one strip a full-height inspector cannot cover and lit it read as the same chrome (see
[`window-chrome.md`](window-chrome.md)). The same route serves prompt thumbnails and the session
Attachments pane, so the interaction does not depend on first finding a row and invoking a
separate system panel.

**The hover a picture takes is the one fill in the app drawn over its content rather than under
it**, so it reads `Design.Surface.imageHoverWash` and not `controlHover`. That role is opaque
under System and under three stock themes — `unemphasizedSelectedContentBackgroundColor`,
Windows 98's `#D0D0D0`, Claymorphism's `#D8B4FE` — which is correct everywhere it is a control's
own ground and a lid here: pointing at an attachment replaced the whole image with a flat
rectangle. The wash keeps the theme's hue and states its own alpha (`Opacity.imageHoverWash`,
raised under Increase Contrast), leaving the accent outline and the pointer to say the picture is
a control. `DisplayPaneLayoutTests` asserts it off the drawn pixels across every stock theme,
because under a theme that happens to ship a translucent hover the wrong role looks right.

System Quick Look remains an explicit last-resort action, not the primary interaction.
`MediaInspectorDocumentView` uses PDFKit for PDF and embeds `QLPreviewView` for unfamiliar file
formats behind a named `SystemChromeBoundary`; all surrounding header, navigation, menu, rail,
zoom, focus, and surfaces remain Threading-owned and theme live. `QuickLookPresenter` still owns
the optional floating system panel's data because `QLPreviewPanel.dataSource` is non-retaining
and the panel is one system window.

These were measured rather than assumed, each having first been wrong:

- **A split item's `holdingPriority` ties with its content's hugging**, and both are 250. That
  tie is what let a dragged panel spring back on mouse-up: the divider's new width and the
  labels' preferred width were equally important, so the solver was free to prefer the labels.
  The panel is the one pane the user positions deliberately, so it holds ten points above that
  (`DisplayPaneDefaults.holdingPriority`) and the terminal keeps the default, which is also what
  makes the terminal absorb a window resize. The `NSImageView` note below is the same bug from
  the other end, fixed by flooring the content instead — one pane's worth of content cannot be
  floored one view at a time, which is why the priority moved.
- **That priority cuts both ways: anything in the pane that resists being *stretched* above 260
  is the panel's maximum width.** The divider is held where it was dragged by a constraint at the
  item's holding priority, so a view inside the pane that hugs its own content harder than that
  decides how wide the panel may be — and the panel's tab strip hugged its tabs at
  `.defaultHigh`. Measured: 228pt, whatever the window's width, with the wall moving as the page
  renamed itself, since a longer tab title bought a wider panel; a divider that could be dragged
  narrower but never wider; and the width restored on reveal quietly undone by the next layout
  pass. `ThemedTabStripView.fillsHostWidth` puts the strip below the divider — it scrolls when
  squeezed, so it never needed to hold — and pinning both its edges was *not* enough on its own,
  because the pins fix the strip's width against the pane's and leave the hugging to argue with
  whatever places the pane. The panel's own two labels are the same claim in words: the caption
  and the placeholder are both held with a `>=`, which reads as "shrink me first" and is not what
  an `NSTextField` does — their compression resistance was charging the *window* 259pt of minimum
  width for text both line-break modes were already willing to truncate, hidden until then behind
  the strip's 750 hugging winning that tie. Both now sit below `.fittingSizeCompression`.
- **`NSSplitView.setPosition` does work under `NSSplitViewController`, but divider indices are
  indices among items, not among the split view's private divider subviews.** The earlier
  `subviews.count`-derived index addressed the wrong divider and looked like a rejected move.
  `applyDisplayPaneWidth` derives the trailing divider from `splitViewItems` and moves it inside
  the uncollapse geometry group, so the restored width becomes the split view's own held answer
  without a second animation.
- **`NSImageView`'s intrinsic content size is the image's own size**, so left alone it drives
  the split view and a 900px image opens a 900pt panel. Flooring both content priorities stopped
  that from *winning* but left the size in the layout, and still answering for `fittingSize` —
  so the picture kept lending the pane an opinion about its width. `ThemedImagePreview` states
  `noIntrinsicMetric` instead: the opinion is removed rather than out-prioritised, and the image
  scales into whatever the pane is given.
- **A split item's `minimumThickness` is a *required* constraint, and a window laid out with
  Auto Layout cannot be resized below what its required constraints ask for** — so a pane
  minimum is also a window minimum. Measured: the window's minimum content width was 572pt with
  the panel shut and 773pt with it open at a 200pt minimum, and `display_image` opens the panel,
  so showing a picture quietly cost the user 200pt of how small their window could be. The item
  now holds only `DisplayPaneDefaults.slimmestWidth` — the pane's own chrome, which the window
  was paying for anyway. The 200pt is still where the panel *opens* (applied as a width on
  reveal, and the floor a stored width is clamped to); it is no longer where the window stops.

  The caption and the placeholder were floored to `.fittingSizeCompression - 1` for the same
  reason, and the **tab strip** was the last thing in the pane still charging it: a strip that
  scrolls rather than shrinks is not a measurement of anything, but at compression resistance
  240 it answered `fittingSize` — which resolves at 50 — with the full width of its tabs. The
  pane's fitting width was therefore its widest tab plus its chrome (228pt with one tab open,
  against a 48pt floor), so the panel's real minimum moved with the *name* of the page open in
  it. `ThemedTabStripView` now yields below the fitting threshold like the two labels beside it.
- **Info's compact process descriptions truncate before they size the pane.** Ordinary
  compression resistance at 250 still participates in AppKit's fitting pass at 50. A long
  process name and launch command made an otherwise identical receipt row fit at 2328pt rather
  than 140pt, lending a minimum width to content that already promises to truncate.
  The two descriptions and their text stack now yield below that fitting threshold, with the
  primary description one step above the secondary. Numeric value columns retain their existing
  priority. `SessionInfoRowTests` pins the fitting-width invariant, and the recorded main-window
  capture includes a long receipt. Panel-press fixtures use a controlled local process rather
  than launching an installed provider.
- **A height computed from a width has to be recomputed when the width changes.** The compare
  tab's canvas took `preferredHeight(forWidth:)` once, as a constant, from `view.bounds.width`
  while the body was being built — before the pane had laid out at all on a first show. The box
  then held that height for life: dragging the divider refitted the images inside a canvas that
  never moved, which read as a compare tab that could not be resized.
  `CompareViewController.viewDidLayout` updates the constraint, and skips the write when the
  value has not changed, since assigning a constant dirties the view and would otherwise lay the
  pane out forever.
- **The width observer fired during the uncollapse layout**, recording the transient 260pt
  minimum as the user's width and then restoring *that*. `isRestoringDisplayPaneWidth`
  suppresses recording for the reveal, and the target width is read before uncollapsing.
- **A released constraint restores nothing.** The reveal used to activate a required width on
  the pane, lay out, and release it: traced, that is `asked 372 → with constraint 372 → released
  372 → relaid 48`. An `NSSplitViewController` positions its items with *its own* constraint at
  the item's `holdingPriority`, and that constant is still the thickness the pane had, so the
  next layout pass puts it straight back. Survivable while the item's minimum was 200 — the
  panel merely opened narrower than it was left — and fatal once `slimmestWidth` lowered the
  minimum to 48 so the panel would stop raising the *window's* minimum: two correct changes that
  were only wrong together, which is why nothing caught it. `applyDisplayPaneWidth` now moves the
  divider, so the width is the split view's own answer. **`setPosition(_:ofDividerAt:)` is not
  ignored by an `NSSplitViewController`** — the earlier note here said it was. Dividers are
  indexed among the *panes* while a split view keeps its dividers in `subviews` too, so a
  `subviews`-counted index moves the wrong one: with three panes, `subviews.count - 2` is a
  divider view.
- **The panel's remembered width is a user choice, so it goes through `PreferenceStore`.** It
  was on `UserDefaults.standard`, and the test bundle is hosted in the app: a fixture window that
  opened the panel wrote whatever width it happened to get into the developer's own preferences.
  A real machine had 48 saved there — the chrome floor, measured in an unshown window by a test
  about something else. Below `minWidth` a stored width is read as absent rather than restored,
  and a first open takes `openingFraction` of the window (floored at `defaultWidth`, capped at
  `widestOpening`) instead of one fixed number.

The web view **allows network** and blocks only top-level navigation. A CSP would be theatre: the
agent already has a shell, so anything it could exfiltrate through a page it could exfiltrate
more easily with `curl`. Blocking link navigation is a usability fix — a 380pt browser with no
back button is a trap — not a security control. The host's initial document load is the only
`.other` action admitted in the main frame; later script, form and new-window navigation is
cancelled. User-activated links go to `NSWorkspace` only when the shared agent-authored URL
policy accepts `http` or `https`, so HTML and native Markdown cannot drift on which external
schemes an agent may invoke. Embedded frames retain their own navigation.

Documents load with `baseURL: nil`, giving an opaque origin: CDN scripts still load (measured),
but the page cannot read local files or same-origin data. A `color-scheme` meta is prepended
only when the document does not mention one, so unstyled HTML picks up WebKit's dark canvas
beside a dark terminal instead of flashing white.

WKWebView works in the unbundled `swift build` binary — worth knowing, since needing an
`.app` bundle for the web content process would have forced the project to Xcode-only builds.

**`display_compare_files` is one tool, not two.** The agent hands over two paths
(`old_path`/`new_path`, absolute or project-relative, optional per-side titles) and the *bytes*
decide the presentation: two images open the interactive `ImageCompareView` (wipe, fade,
difference, side by side), two text files render as a native diff via
`git diff --no-index` parsed by `GitDiffParser`, and a mixed or binary-but-not-image pair
fails the call in prose rather than opening a tab that apologises. Classification is
`CompareFileClassifier`: git's NUL sniff for binary, then `CGImageSource` — a header decode,
not a full image load — for "is it an image", so the extension is never trusted (`--no-index`
exits 1 to say "the files differ", which is why `GitProcess.run` grew `acceptedExitCodes`).
The tab is `DisplayTab.Body.compare` hosting `CompareViewController` — the review tab's
live-view-controller shape, third time round — with the same deferred rule: nothing is read
until the tab is shown, including after relaunch (paths, titles and mode persist on
`PersistedTab`). Asking about the same pair again reuses that pair's tab and re-reads it,
because a repeat almost always means the agent just rewrote one side; a turn ending re-reads a
visible compare tab for the same reason. The user's own route in is the `+` menu's "Compare
Files…", which is an open panel asked for exactly two files.

**A comparison is also kept, because the tab cannot leave the Mac.** The Compare tab is a
panel surface and a paired phone has no panel; the phone's door to what a session showed is the
Attachments list. So in a session with a project, `ComparisonKeepingService` (an application
service, not coordinator code — the coordinator's line ratchet is at its ceiling) files the
comparison there too, and the call completes only once the row exists, so its result can carry a
`target_ref` for `notify_user` to open that exact comparison on the phone.

- **Two text files** run the same `git diff --no-index` (`GitProcess.compareFiles`) on a detached
  worker and file the output through `SessionAttachmentStore.recordGeneratedDiff` — the immutable
  door `display_html` uses, never deduplicated, named after the file (`notes.md.diff`, or
  `old.json → new.json.diff` when the sides differ). Frozen rather than referenced because the
  "before" side is routinely a scratch copy in `$TMPDIR`, gone by the next turn. Identical files
  keep nothing and say so.
- **Two pictures** are recorded as declared files (copied in from wherever they live, as before),
  and then a `.comparison` row names the pair: its file is a `RemoteImageComparisonDTO` — two
  attachment ids and the agent's captions, a few hundred bytes, encoded off the main actor.
  Unlike a diff it is *not* a snapshot. It follows the two picture rows exactly as the tab
  follows its two paths, so it is one row per pair: its source key is
  `comparison:<old id>|<new id>`, and comparing the same pair again rewrites the record in its
  slot and lifts the row to the top. The key also lets the Mac read the pair without opening the
  file (`SessionAttachment.comparedAttachmentIDs`).

The phone draws a `.comparison` with `RemoteImageComparisonView`: the Mac's five modes and one
shared scrub, under the Mac's shared-scale rule (`MobileImageCompareLayout` mirrors
`ImageCompareLayout`, so a resized asset still looks resized). Each side is fetched by id through
the ordinary bounded attachment route and decoded off-main at no more than
`maximumDecodedPixelDimension`, keeping its true pixel size for the layout and the size-mismatch
note. **Only the seam handle takes a drag**: the gallery pages horizontally, and a canvas that
claimed every horizontal drag would have trapped the person on the comparison. A tap places the
seam and a slider scrubs it, which is also the accessible path. Side by side splits whichever
way gives the pictures the larger scale, so wide screenshots stack on a portrait phone. Share is
disabled on a comparison page; its bytes are only the record.

On the Mac the row previews inline as `ImageCompareView` — record and pictures decoded on a
worker (`AttachmentComparisonFrames`) — **Open** puts the pair in a Compare tab, and every other
action (Finder, copy, Add to Chat) stands for its two pictures, since the record names nothing a
person would want to send. A comparison whose picture has left the list says so.

`.diff` and `.comparison` are attachment kinds (and wire kinds) of their own; both extensions
are reserved from extension registration. The Mac previews a `.diff` with the Compare tab's
`DiffView` under the same line budget (`DiffDisplayLines`), parsed off the main actor; the phone
draws it with Review's `DiffUIKitViewController` (`RemoteDiffAttachmentView`), so it virtualizes
like Review does. `.diff`, `.patch` and `.comparison` *classify* — every read re-derives a row's
kind from its extension, so a kept row that did not would vanish — but are deliberately absent
from the terminal scan: `git format-patch` prints a column of patches and none is a handoff.

**`video_frames` is the one tool that exists because of what an agent kept doing instead.**
Screen recordings arrive here as a quoted path in a prompt. So every recording began with the agent shelling out
to `ffprobe` and `ffmpeg`, and the transcripts show that costing between 4 and 35 shell calls per
clip, with the same three mistakes each time: a `drawtext` filter that this machine's Homebrew
`ffmpeg` is built without, so numbering the cells fails; a contact sheet dense enough to cover the
clip but too downscaled to read, which then bought nine crop-and-zoom passes; and
`select='gt(scene,N)'`, which on a screen recording picks one frame, pads the rest of the grid
black, and misses the transient the uniform sample caught.

A screen's last 30 seconds (`ScreenClipChatHandoff`) is the one movie also filed in the attachment
store. Its receipt carries the copy's absolute path, because this tool reads a movie by path and
never looks in the store.

The tool answers all three by construction. It decodes through `AVAssetImageGenerator`
(`VideoFrameSheet`), so there is no `ffmpeg` and no filter to be missing. The cell-to-time table
travels as **text** beside the picture, which is what `drawtext` was wanted for and cannot fail.
And the grid is solved rather than chosen: an image is downscaled to 1,568px on its long edge
before a model sees it, so a cell's delivered width is the sheet's width over its column count.
`VideoFrameSheet.grid` tries every column count and keeps the one with fewest empty cells, then
the largest cell — which is why nine frames of a desktop capture come back 3×3 and four frames of
a phone capture come back as a 4×1 filmstrip, opposite answers the square root would not give.
The sheet is built *at* the delivery size, so nothing is decoded or sent that the downscale would
discard.

Nine cells is the ceiling, and it is also the whole scaling contract: an hour-long clip costs the
same nine decodes as a two-second one, because a longer clip is sampled more sparsely rather than
more expensively. When a cell still lands under the legible width the reply says so and names the
two ways out — a narrower `from`/`to`, or a `crop` — because that failure looks exactly like
success: a sheet arrives, and is merely too small to answer the question. `crop` is a named object
rather than ffmpeg's `w:h:x:y` string for the reason the schema's `.object` case exists at all,
and it is measured against the *presented* frame, so a portrait recording's rectangle means what
it looks like rather than what the container stored.

The result carries an MCP image block, which makes it the second exception to the plain-text rule
after `browser_screenshot`, and for the same reason: the agent's own visual inspection is the
entire purpose, so a sentence in its place would be the agent describing a picture it never saw.
The sheet is recorded as a session attachment too, so the user sees what the agent saw.

`VideoFrameSheet` deliberately carries its own forty-line probe rather than calling
`VideoDocumentRenderer.plan`, which asks the same questions for the player. The player asks them
against `MediaDocumentLimits` — ceilings written for a canvas that will hold the decoded frame —
and a tool an agent calls on a file the user just pasted should not start failing because those
limits were retuned. Collapse the two once the movie engine has settled.

**The tab is not the only size the comparison has.** The surface's controls row carries a button
that opens the same pair in `CompareInspectorView` over the whole window (see
[`design-system.md`](design-system.md)), because a pane the divider decides is a poor place to
drag a seam across a screenshot. Nothing about the tab changes: the expanded view is handed the
mode and the scrub the tab is holding, and hands back whatever the user settled on, which arrives
at `CompareViewController` through the same `onModeChange` that persists the mode on
`PersistedTab`. The affordance belongs to `ImageCompareView` rather than to the tab, so a Git
Review image row got it in the same change without knowing it had.

**The comparison leaves the app as a comparison, not as a picture of one.** `CompareExport` is
the tab frozen into a `Sendable` value — the two sides' bytes, their pixel sizes, the mode, the
diff — and `CompareExportPage` writes it as one HTML document that reproduces
`ImageCompareLayout`'s rules in CSS: both sides fitted against the *union* of the two pixel
sizes so a resized asset stays visibly resized, captions in bands beside the pixels — inked by
the same ramp the app's are, so a title in the exported page also grows into view with its
picture and the horizontal wipe's band divides where its seam does — the five
modes as buttons, the seam dragged or arrow-keyed. A screenshot of the tab would have lost
exactly the thing worth sending, which is that the recipient can ask difference the same
question the sender did. Nothing in the page loads from the network — a CDN in an exported file
is a page that stops working on a plane and reports every read to a third party — and the
document names the two files without their paths, because `git diff --no-index` reports absolute
ones and the sender's home directory is not part of the comparison.

Two formats, because they answer different questions: a single page inlines the images as
`data:` URIs and is one file to drag into a chat window, and a zip keeps them as files, which
avoids base64's third on every byte, hands the recipient the originals, and survives mail
clients that strip `.html` attachments. `ZipArchive` writes the archive itself — three records
that have not changed since 1993, against a package dependency for the same — deflating only
what actually shrinks, since a PNG passed through deflate reliably comes back larger. An image
a browser cannot draw (TIFF, HEIC) is re-encoded to PNG on the way out: the comparison would
otherwise arrive at half the recipients as two broken-image icons, which reads as *the files
were empty* rather than as *the format was wrong*.

Packaging runs off the main actor, which is what `CompareExport` being a value buys: base64 of
two 64 MB sides plus a deflate pass is not work to do between two frames, and by then the sheet
is gone and nothing on screen is waiting for it.

**The Compare tab's controls are in a header, and they are the surface's own.** `hostControls()`
hands `ImageCompareView`'s mode chip and expand button to the tab and stops the surface drawing
a row for them; the tab puts them in a row above its scroll view with the export button, Git
Review's shape without the band or the hairline — the pane's own header is the tab strip a few
points up, and a second banded header under it would read as chrome about chrome. Below the
canvas the controls were part of the scrolled content, so on a tall screenshot the modes left
the screen exactly when a reader had got far enough down it to want another one. Every other
host — the review row, the inspector — is unchanged, because the row is only detached where a
host has asked for it.

`MCPServer` calls its handler on the main queue, because neither `ProjectStore`, `AgentRuntime`
nor AppKit is thread-safe. Everything arriving off the network hops before touching them.

Both listener outcomes must be known before a launch. `--mcp-config` needs the TCP port, and the
stdio decision may name the unix listener only if it actually reached `.ready`, so `AppDelegate`
defers `restoreSelectedSession()` to the `start` callback. That callback fires once both listeners
have either settled or failed: a failed server costs sessions their panel, not their launch
(`mcpFlags` returns "" and the command line is unchanged).

Hooks do not depend on either listener succeeding. They carry the stable socket candidate and the
launch port through environment variables, buffer stdin once, try the socket, and retry the same
bytes through TCP on connection failure. That is what deletes `writeHookSettings`' worst branch:
a session that asked for hooks always gets them, and an unavailable preferred route is a transport
choice rather than a lost lifecycle event or an invisible permission request.

**Tab order belongs to the user's hand.** The strip is `ThemedTabStripView` (the design
system's, shared with every tab host) and tabs reorder by drag or by the chip's
secondary-click menu, persisted in list order. `panel_list_tabs` reports strip order, so an
index an agent memorised can go stale the same way it already could when a tab closed — the
`id` is the stable name, and `panel_activate_tab` by id is the reliable spelling. The
extension contract anticipated this: `tabOrder` has been `hostOwnedBehavior` since the
catalogue first named it.

Activation returns a notification `target_ref` only where the tab has a real identity beyond
its current presentation: a Browser tab has its host-owned UUID, and an extension panel has its
registered extension and panel ids. There is intentionally no generic "whatever is painted in
this tab" route. If a transient scene or comparison is evidence that must survive until a later
notification tap, the agent captures it as an image or HTML Attachment; if it is an ongoing tool,
it belongs in a Browser or extension panel. That keeps notification routing from quietly turning
the tab implementation into a second attachment system.

**Tabs move between hosts, and the agent contract holds still.** `TabTransferCoordinator`
(window-owned — only the window sees both hosts) reparents the same `PaneTab` between the
panel and the drawer: detach without teardown, adopt, both sides persist their own slice.
Movement is bounded by what the destination could *restore* after a relaunch (`canAdopt`), so
a moved tab is never one the layout later forgets — which is why shells and browsers travel
and the singleton surfaces stay panel-side. `panel_list_tabs` / `panel_activate_tab` remain
display-panel-scoped: a tab moved out disappears from them exactly as a user-closed one does,
and the existing "the user changed it while you were away" prose covers it.

The shared strip owns drag presentation, including the insertion marker, travelling chip and
edge autoscroll. Resting chips keep their slots throughout the gesture; reordering the stack's
constraints on every crossed midpoint caused long layout pauses with many tabs. Hosts still
own eligibility, selection, final order, transfer and persistence;
the existing `display.tab-header@1` decoration cannot replace those behaviors. Capture the grab
offset from mouse-down, process the first dragged sample, and re-evaluate mouse-up: sampling only
later movement lost fast drags. Cross-host highlighting carries the screen point into the
destination strip so its marker uses the same insertion index as the drop. Escape restores the
original slots. Deferred title/selection updates land before the host commits the move, otherwise
an older presentation could overwrite the new order. Product-shell evidence drives the decorated
Device Logs chip through this gesture and verifies that its controller survives the reorder.

**`browser_*` follows the browser, and one type says where it went.** `SessionBrowserResolver`
(window-owned, for `TabTransferCoordinator`'s reason — only the window sees every host) asks
each host in preference order and hands back the browser, its tab id, and its `TabHostID`. The
panel answers first: it is where a browser is built and where a session with none gets one.
Hosts answer through `SessionBrowserHosting`, deliberately **not** folded into `TabHosting` —
that protocol reports what a strip *draws now*, and the panel showing the app-theme document
draws no session tabs while still holding the browser the agent is driving.

This replaced a fallback closure hanging off the panel, which leaked in both directions the
moment a browser could live elsewhere. `browser(for:)` consulted it and `activateBrowser` did
not, so `browser_navigate` built a *second* browser in the panel beside the one the user had
moved and then drove the invisible one. And the page lease resolved its browser across hosts
while confirming its *tab* in the panel alone, so `currentBrowserPageLease` returned nil for
every moved browser and each gated tool — snapshot, click, type, screenshot, console, network
— answered "No authorized page is loaded. Use browser_navigate first." about a page plainly on
screen. One resolver consulted by resolution, activation and the lease alike is what stops the
three from disagreeing again.

**Preference is narrower than possession**, and the gap between the two was a bug. The Execution
audit owns a live browser so its split mode can put tool calls beside the page they affected —
but in plain audit mode that browser is hidden and has never loaded anything, and opening the
audit makes it the panel's *active* tab. It therefore became the session's browser outright, and
every lease-gated tool answered "No authorized page is loaded" about a page still sitting in the
browser tab beside it. `PaneTab.holdsAgentDrivableBrowser` is what a host offers as *preferred*
— an audit qualifies only while it is actually showing its browser — while `PaneTab.browser`
still reports what a tab *holds*, because a lease re-checking where its browser lives must find
it whatever kind of tab it is in, and the remote mirror lists what exists. A session whose only
browser is a hidden audit's has, for the agent, none: navigation builds a real one rather than
driving the blank.

That distinction is the standing answer to a wider question. Fixed host order is preference *by
geography*; it is right for panel-before-drawer, and it stops being right the moment a tab holds
a browser for some other purpose. A new host inherits the rule, so `holdsAgentDrivableBrowser`
is where a future surface that happens to embed a browser states that it is not the session's.

A tool that *drove* a browser reveals the pane that holds it (`revealBrowserPane`), not the
panel by reflex; `revealDisplayPane` stays what panel content uses. `browser_tabs`
list/activate/close is still panel-scoped, so a browser resolved in the drawer is not in the
list the agent can act on — pre-existing, and the decision it waits on is whether an agent may
close a tab in the user's own drawer.

## The detached window

A panel tab moves into a window of its own, and back. The point is something the panel shows —
a developer's app in a browser or a Simulator, a review, an execution audit — on a second display
at real size, fullscreen if they want, with an agent still driving it and the main window still
holding the conversation.

It is a **third tab host** (`TabHostID.detachedWindow(UUID)`), not a new mechanism: the move
goes through `TabTransferCoordinator` exactly as a pane-to-pane move does, so a browser keeps its
page, history and signed-in state and a Simulator its device. One difference matters and
everything else follows from it — **the window is pinned to one session** where both panes follow
the selection.

**The window's content is the display panel itself.** `DetachedPaneWindowController` shows a
`DisplayPaneController` scoped `.detachedWindow(windowID, session:)`, the same controller a docked
group is (`.dock`). The first version had a browser-only host of its own, which rebuilt each
stored tab itself; letting a review or a Simulator travel that way would have meant a second copy
of every tab kind's construction and wiring. As the panel, the window renders, persists and
restores every kind through the side panel's code, offers the same `+`, and gets the panel's
callbacks from the same `configureSecondaryHost` a docked group does. The panel *checks* the
`sessionID` the host contract carries rather than resolving one, for docks and windows alike
(`pinnedSessionID`): a host that answered for whatever session it was asked about would hand
another session's agent the wrong page. A pinned panel also writes its session onto every tab it
adopts, and `MainWindowController.tabSession` answers with the window's session for a tab built
from the window's own `+`, which was never told whose it is.

**A window holds what its layout can bring back** — `PaneTab.canLiveInDetachedWindow`, an
exhaustive switch, asked by both the menu offering the move and the panel's `canAdopt`, and
mirrored for `+` by `makesDetachableTab`. Windows are restored at launch, so a tab the layout
forgets would come back as a window quietly emptier than the one the user left, or none: that
refuses a private browser, which is ephemeral by definition, and the runtime-only surfaces
(Subagents, Sharing, Chats, Push Test, Web Extensions, browser comparisons). Shells are refused
for a second reason: `WindowBackdrop` is one app-wide value describing the *main* window's
terminal palette, and a shell dragged into another window would ink itself for the window it
just left. The theme document is not offered either — it takes over the main window's side
panel and joins no tab list.

**One record per window, written by the window.** The frame and fullscreen are the window's
knowledge and the tabs are the panel's, and they share one `PersistedDetachedWindow` record: a
window's tabs written without it would name a window the document does not declare, which the
decoder refuses. So the window-scoped panel writes nothing itself; `onTabsChanged` is the
window's cue to write both through `saveDetachedWindowLayout`. A window holding anything other
than a browser stamps format version 9: the browser-only build rebuilt every stored tab as a
browser and would have saved the loss back.

**A window with no tabs is no window.** The last tab closing or moving out closes it, on the
next turn of the run loop because the emptying arrives inside the close or move. Closing a
window with tabs in it ends them, as closing each tab would — a Simulator releases its device —
and drops its record. A restored window none of whose tabs could be rebuilt yet (a plugin not
discovered, a review for a project that has gone) is dismissed rather than shown as an empty
frame, and keeps its record so a later restore can still bring it back.

**Peers, events and commands reach it.** A session's singleton tabs — its one Simulator, Review,
Attachments list — are found across every host through `peerHosts`, windows included, so a tab
moved into a window is the one a command reopens rather than the reason a second one is built.
A peer reveal *orders* the window front without making it key, because that path serves agents'
tools as well as the user. Checkout moves and turn edges reach window panels as they reach
docked ones, so a review there refreshes when its agent stops. Menu commands are nil-target and
reach the main window controller from whichever window is key, so `commandDisplayHosts` answers
with the key detached window's panel alone: Find, Simulator and device commands act on what the
user is looking at, and Find does not fall back to the terminal behind it.

**Native chrome**, following `window-chrome.md`'s scope decision and the Component Gallery's
precedent. A takeover here would need a `TitlebarActionWindow` and a whole app-drawn content
root, which is its own piece of work. The panel sits below the transparent titlebar's safe area
on the window's themed ground: its header reserves the band the main window's *toolbar*
provides, and a window with no toolbar would have put the tab strip under the traffic lights.
Below the safe area the header keeps its own band height, the shape a docked group takes.

**Detached windows answer `SessionBrowserResolver` last**, after both panes: a browser the user
is looking at in a pane is still the session's, and a window parked on another display answers
only when no pane holds one. An agent's reveal **orders that window front but never makes it
key** — a tool acting on a page must not take the keyboard from under what the user is typing;
`showWindow` is what the user's own move does.

**Restore is eager at launch, and the window is ordered on screen.** Every pane restores on its
first *ask*, which is invisible because a pane is not on screen until its session is either —
but nothing ever asks a window into existence. Hanging restore on session *selection* is
therefore not "eager" in any useful sense: `relaunchSessionsFromLastQuit` relaunches sessions
without selecting them, so the headline case — a fullscreen browser on a second display —
would wait until the user happened to click that session.
`restoreDetachedWindowsAtLaunch` scans the sessions' `panel_layout` rows instead, gated
on the same two switches that decide how much of the workspace returns at all. That scan is
cheap and reads no conversation: a layout is a small JSON document in its own table,
deliberately not foreign-keyed to `session`, and building a window's panel needs a session id and
nothing else; the panel reads its own slice back as it is built, before the window is wired to
persist, so reading the layout is never mistaken for a change. Ordering the window in restores
the workspace the user left. Agent operations also work
without a shown window: the browser owns its initial viewport and uses native action delays
rather than throttled DOM timers (`BrowserOffScreenCaptureTests`, `agent-browser.md`). The
restored window is ordered *front*, never made key: restoring a workspace is not a request to
type into a browser.

**A move keys off the tab's session, not the selection.** Both panes follow what is on screen,
so the two agreed until a host could be pinned: dragging a tab back from a window bound to
session A while the main window showed B put it in B's panel and took the page with it. The
move now reads `PaneTab.owningSessionID` and brings that session forward when it differs — a
move that lands where the user is not looking is the same as losing it. The drag refuses a drop
on another session's window for the same reason it refuses the drawer and a docked group there:
the destination would decline to adopt a tab that its source had already let go of.

**The window answers the tab commands itself, and that is why the menu items are nil-target.**
`AppDelegate` routes every command through the main window controller deliberately, which was
right while there was one window. An untargeted item walks the *key* window's responder chain
first, so a detached window intercepts ⌘W, ⇧⌘[ / ⇧⌘] and ⌘1–9 simply by implementing the same
selectors, and everything it does not implement still reaches the application delegate
unchanged. Without that, the commands did not fail — `MainWindowController.closeActiveTab`
resolves its target from the main window's `firstResponder`, which a window keeps while it is
*not* key, so ⌘W closed a tab in the window behind. Nothing about that is a type error, which
is why the coupling between the two selector sets is asserted in a test.

**The drag is asked in screen coordinates, and every host is a candidate.** Both were pairwise
while there were two panes: each source mapped to *the* other one, and window points were
unambiguous because both ends shared a window. A detached window breaks both assumptions at
once — there is no window whose coordinates the panel and a separate window share, and "the
other host" stops being a thing. So the strip still reports its own window's point, the window
controller converts it to screen space at the source, and `dropBandHosts` enumerates every host
that can take a drop; each converts back into its own window to answer.

**The panel keeps a chip saying where a page went** — the panel specifically, wherever the page
was detached from, because it is the pane that is always there to carry one. Without one the tab simply vanishes
and the only way back is a menu on a strip that no longer shows it. The proxy carries the
window's own title, draws the window glyph rather than a second globe, and offers **Focus
Window** and **Bring Back to Panel**.

It is deliberately **not** a `PaneTab`. The panel does not hold that page, and `panel_list_tabs`
must keep saying so — a tab moved out disappears from the agent's list exactly as a closed one
does. The proxy is synthesized in `renderTabBar` alone, so `tabs(for:)`, the resolver and the
lease never see it. It is the answer to "where did it go", which is a question the *user* asks.

It also draws **no ✕**, which is why `TabStripItem.showsClose` became a per-item override
instead of the strip-wide setting it was. Every honest meaning for that ✕ is wrong: closing the
window from one misclick ends pages this chip only points at, and a ✕ that instead brings the
page home is the one chip in the app whose ✕ does not end what it names. A chip that stands for
something rather than holding it should not offer to destroy it.

**A chip carried out of its window makes a new one** (`DragLanding.newWindow` — a tear-off is not
a host, which is why the landing is not simply a `TabHostID?`). The rule is *outside the source
window's own frame*, not merely outside a band: the looser test would make a window out of every
drag that overshot the strip by a few points, and an unwanted window costs far more to undo than
a chip that springs back. Leaving the window a tab lives in is something a hand does on purpose.
A detached window's **last** tab does not tear off either — the source would close as the
destination opened, which is an expensive way to move a window.

The new window lands **under the pointer that dropped it**, clamped to that screen's visible
frame, where the menu's "Open in New Window" cascades off the main window instead: the two
entrances place it differently because only one of them was told where. The affordance while
travelling is the existing one — the chip dims (`Design.Opacity.dragAway`) as soon as a drop
would land, which now includes "outside, into a window of its own". A ghost the user can watch
cross the gap is not built; the dim plus the window arriving under the hand is what says it
worked.

Only the two **panes** spring open for a travelling chip. A detached window is not a pane the
app can open on the user's behalf — it is on screen or it is not, and one summoned by a drag
passing over where it used to be would be a window appearing from nowhere.

**A host answers a geometry question; the window answers whether that host can be dropped on
at all.** An earlier pass reasoned that screen coordinates made a visibility check redundant —
that a hidden window's band could not contain the pointer's screen point. That is false for
exactly the windows this feature adds: miniaturized, occluded and other-Space windows all keep
their frame, so their bands *do* contain live screen points. A fullscreen browser on the second
Space owns the top strip of the whole screen, and a drag near the top of the first would have
posted the tab into a window nobody can see. `isWindowUsableForDrop` now asks the real question
— visible, not miniaturized, not occluded — in the controller, leaving the hosts' band geometry
answerable by a built-but-never-shown fixture window, which is how every test here builds one.

Two entrances, one move: the chip's **"Move to …"** menu items, and **dragging the chip onto
the other strip's band**. The strip asks the window on every pointer sample
(`externalDropTarget`), dims the traveller while a drop would land
(`Design.Opacity.dragAway`), and reports the drop (`onDropOut`) and then the drag's end
(`onDragEnded`); the window resolves both entrances through the same
`dragDestination`/`moveTab` path, with the drop's slot named by the destination strip's own
midpoint rule (`insertionIndex(forWindowPoint:)`). A *closed* destination **springs open**
the moment a movable chip leaves its home band (`springDestinationOpen` — springing on
leaving, not on grabbing, is what keeps a plain reorder from flinging the other pane open),
the destination strip washes as a drop target (`isDropTarget`), and a drag that settles
without its drop puts everything back (`dragDidSettle`). The menu remains the gesture's
pointerless twin, per the design system's rule.

## Attachments

The Attachments tab is the session's visual history: everything that passed between the two
parties, newest first, capped at `SessionAttachmentDefaults.maximumPerSession`.

`SessionAttachmentsContentView` in Design owns the pane's fixed layout on both desktop hosts:
header, list, fold, flexible preview, footer and optional scope band. Hosts provide the actual
list and preview controls. `SessionAttachmentHeaderRow` owns the count/filter baseline and
filter-collapse layout, while hosts supply the filter control and actions.
`SessionAttachmentRowView` owns each file row's labels, chronology mark, selection ink,
comparison-drop caption and accessibility sentence on both hosts. Hosts supply only the
bounded thumbnail or file icon and an optional annotation badge. The shell is
host-owned; the existing `attachments.preview@1` offer can replace only a selected preview
body, never the chronology, scope gate or actions.

`AttachmentReferenceDetector`, `SessionAttachmentKind`, `SessionAttachmentStore`, its persisted
document and both terminal attachment observers are standalone Core sources linked unchanged
into the Linux host. Keep path matching, project containment, custody and read gating there.
The Linux host supplies project roots and a serial SQLite worker for the
shared store's document codec. Selected sessions install a checked snapshot before writes become
eligible; early live rows merge with that snapshot and are saved afterward. A future or damaged
document refuses replacement. Completed native assistant prose and live PTY output pass through
the shared detector on bounded worker lanes. Chats mounts the shared Attachments card with
per-agent switches that gate both Linux scanners and the outside-project scope switch. Both
scanners pass outside candidates to the shared store's custody worker and read gate; the SDL
host receives the result through its UI mailbox. The SDL bridge now retains a third, bounded
workspace texture to the right of the terminal; a native X11 fixture mounts the exact shared
attachment shell there and checks the sidebar/terminal/pane clipping boundary. Production input,
accessibility and list/preview hosting, plus terminal-turn transcript recovery, remain.
The fixture mounts the same `PaneFoldDivider` source as macOS through the Linux AppKit shim;
only its corner gesture that moves the macOS split seam is host-specific. Linux still needs an
SDL seam route before that diagonal gesture can work in its production workspace.
The fixed attachment choices now come from one shared `AttachmentFilter` value and the native
fixture mounts the unchanged `ThemedSegmentedControl` used by the Mac header. Linux supplies
the AppKit key constants and status colour through its shim; filter artwork and selection
behavior remain in the shared view.

SwiftTerm's bounded logical-row capture is shared too: `Terminal.recentLogicalBufferText` holds
the terminal lock only while copying cells, then assembles Unicode text after release. The
Apple view and Linux `PTYEmulator` call that same reader. The Linux terminal adapter reads its
256 KiB logical suffix after live output and admits prepared inside-project rows through the
shared store on the SDL owner thread. It uses the shared quiet and busy intervals; the daemon
callback to that owner still needs a direct end-to-end fixture.

**Six kinds, one explicit map.** Images, PDFs, HTML, archives (`zip`/`tar`/`gz`/`7z`/…), open
document formats (ODF, OOXML, `rtf`) and diagram source (`dot`/`gv`/`mmd`/`mermaid`) —
`AttachmentReferenceDetector.kind(for:)` names each family explicitly. It used to answer `.image` for anything on the extension list that was not a
PDF or HTML, which was correct only while images were the remainder, and one added extension
away from the pane decoding a zip as a picture. The alternation the scanner builds from the
list is sorted longest-first, because nothing after the group requires a word boundary: with
`tif` offered before `tiff`, `shot.tiff` matched as `shot.tif` — a file that does not exist —
and the real one was never recorded. Previews route by kind: images through
`ThemedImagePreview`, PDFs through PDFKit, archives and documents through Quick Look — the
latter two inside `MediaInspectorDocumentView`, the one named system-chrome boundary, so an
archive previews as the same icon-and-metadata card the space bar shows in Finder. Diagram
source has two native fallbacks: DOT/GV stays in a read-only `ThemedTextView`, while MMD/Mermaid
uses `MermaidPreviewView` with the bundled `@mermaid-js/tiny` 12.1.0 renderer. The latter opens
as a diagram fitted to width, with scrolling, native zoom controls and a Diagram/Source choice.
The tiny build is Mermaid without mindmap and architecture diagrams (the only users of
cytoscape), KaTeX math and lazy loading, at half the full build's size — 2.81 MB rather than
5.49 MB on disk, about 0.75 MB rather than 1.57 MB of every update download; see
[`bundle-size-levers.md`](../decisions/bundle-size-levers.md). A mindmap or architecture file
fails to parse and keeps its source, like any invalid diagram.
Source stays available when parsing fails, the rendering budget is exceeded or the bytes are not
UTF-8 (or BOM-marked UTF-16) text; `.mmd` containing MultiMarkdown, in any encoding, consequently
remains readable — non-text bytes are shown decoded leniently, the way the DOT path shows them,
and are never handed to the renderer. Neither route edits a file. Only images and PDFs join the media
inspector's rail; only images can be a side of a comparison. A
persisted row whose `kind` this build does not know re-derives it from the file's own
extension, and drops alone when both are unknown — decoding used to be all-or-nothing per
session, and the next admission then persisted the fresh rows over a payload that still held
every older one.

**Mermaid is an offline host-owned reader.** `Resources/Mermaid/SOURCE.md` records the upstream
pin, reproduction and hashes. Each read runs on its own worker from a concurrent queue — not one
shared serial actor, where a single file on a stalled mount held every pane's preview behind it —
and reads at most the pane's shared 512 KiB source cap. Rendering admits a 64 KiB / 1,000-line
budget and locks Mermaid's 500-edge ceiling. Lines are counted in bytes, as LF, CRLF or lone CR:
`"\r\n"` is one Swift `Character` that is not equal to `"\n"`, so a CRLF file counted by
`Character` had no lines and skipped the budget entirely. Parsing/layout runs in WebKit's content
process. One ten-second budget covers each stage — the read, the page load and every render — so
a stuck read reaches a fallback too.

**One canvas per pane, released when hidden.** Moving between two Mermaid rows, or the selected
file changing on disk, renders into the page already loaded; launching a content process and
parsing the renderer again cost ~400 ms per selection with the full build. An in-place change keeps the reader's
zoom and scroll, which is what an agent rewriting the diagram under the reader needs. Hiding or
detaching the reader still releases the canvas — a retained content process per session would
grow with sessions — but keeps the file, the Diagram/Source choice and the viewport, which the
page reports to a weakly held script-message relay as it changes. The first render after the
reader returns restores that viewport when the file's fingerprint is unchanged. Selection
cancellation invalidates worker/render results before another file may mount, and each
viewport report carries a ticket so a report about the previous document in a reused page is
not taken for the new one's. A page that answered "not a diagram" stays loaded for the next
selection; a page that did not answer (timeout, content-process exit, failed navigation) is
discarded, and an attachment-list refresh of the unchanged file may retry it at most
`maximumRendererRetries` times. Showing the reader again is a fresh attempt. A theme change that
lands while a render is in flight is applied when that render completes.

The nonpersistent web view can navigate only to its bundled entry. CSP blocks remote resources,
local document content, connections and authored scripts; source crosses as JavaScript arguments.
Strict Mermaid mode and the secure configuration list cannot be relaxed by front matter or init
directives. Mermaid applies that list at every depth of a directive, so it also names every
per-diagram `*FontFamily` key, and `dompurifyConfig`, which Mermaid's `sanitizeText` consults in
place of its default `FORBID_TAGS: ["style"]`. The last is hardening rather than a fix for an
observed escape: probing 12.1.0's flowchart, sequence, state, ER, journey, pie and gantt renderers
with a directive that adds `style` to the sanitizer found no authored `<style>` element in any
output, locked or not. Mermaid resets directive configuration after each render, so a test of a
locked key reads the drawing, not `getConfig()` — a top-level `fontFamily` directive is the one
whose effect on the SVG is observable. Source-authored link callbacks are never bound and rendered anchors
lose their targets. Themes supply ink, ground and fonts. The family is a quoted CSS string (an
unquoted "3270 Nerd Font" invalidated the whole declaration) over a system-face floor. A face this
process registered — a bundled theme font such as Amiga's Topaz, or one a theme carries — is
invisible to WebKit's content process, so its bytes cross once per page as a `FontFace`, bounded
by the theme-font cap; CSP still denies every font URL. Live refresh retains zoom and scroll. The
native attachment surface retains file admission, selection, actions and source fallback. This
introduces no new extension capability or component slot and does not change the iPhone's source
preview.

**Space on a row is Finder's preview key, answered by the app's own inspector.** The list itself
carries no policy: `ThemedTableView.onQuickLook` reports the bare key and the trackpad's preview
gesture the way `onContextMenu` reports a right-click, and a `false` answer leaves the event with
AppKit — a list with nothing to preview keeps type-select, and Command-Space is never claimed.
The pane answers in three ways, one per what the inspector can actually hold: an image or a PDF
opens *on the rail* (`mediaInspectorSelection(forRow:)` — the same collection the picture below
the fold hands the inspector, so the two routes cannot drift); an archive or an office document
opens as a single `.document` item through `MediaInspectorDocumentView`, the boundary already
rendering it below the fold; HTML and diagram source decline, because the pane renders those
itself — a non-persistent `WKWebView` and a `ThemedTextView` — and routing them through the
inspector would hand both to a system previewer instead, which is the decision the non-persistent
data store was made to avoid. Declining costs nothing: that row's preview is already on screen.
Opening is not `perform`, so the footer's remembered action does not move — looking at a file is
not a choice about what to do with it, exactly as double-click's comment says from the other end.

**It is also where the panel's per-image tabs went** — see the Display Panel section above for the
merge and its no-project fallback. The list had to become two things it was not to take them:

- **A row shows its own picture.** A column of file-type glyphs is precisely what the tab strip
  was, so a row that repeated it would have moved the problem one pane to the left.
  `SessionAttachmentThumbnails` decodes through `CGImageSourceCreateThumbnailAtIndex` at
  `thumbnailScale`× the row's well, which is bounded by the *row* rather than by the file — a list
  of full-screen screenshots is not 32 full decodes on the main thread — and caches by path **and
  modification date**, so a reload re-decodes nothing while a chart regenerated in place still
  refreshes. That date is read through `FileManager`, not `URL.resourceValues`: `NSURL` caches
  resource values, so the same `URL` value answers with the date it had the first time and the
  regenerated chart would keep its old thumbnail for the life of the process. A PDF and anything
  that will not decode keep the system's file icon rather than showing a blank well.
- **A row says when.** `referencedAt` in the caption voice beside the origin mark — the time of day
  for today, the day otherwise — and inside the row's single spoken sentence. A chronology whose
  rows carry no time is a list whose order has to be taken on trust, and the order is the whole
  reason the images stopped being tabs.

**Child references share the attachment pipeline.** `AttachmentDetection.assistantTexts` owns
eligible structured content for both live sources and `TranscriptReplay.latestAssistantTexts`.
The latter uses the same Claude parent/child record normalizer as the child transcript renderer;
only the conversation scope differs. `AttachmentDetectionWorker` serializes bounded transcript
preparation and path resolution, and every result enters `SessionAttachmentStore.recordScanned`.
There is no child-specific extension list, regex, containment rule or custody implementation.

`SubagentAttachmentObserver` belongs to the retained session state, not the selected child pane.
Native child events feed that pipeline immediately. Terminal children use the ordinary terminal
transcript observer, including its final-write retries, plus bounded live checks while working.
Claude start hooks derive the child slot from the exact reported root path when the child path
has not arrived yet. Restored descriptors supply known files without scanning account trees.
Deletion invalidates outstanding scans; turning detection off gates preparation and admission.

A mutable attachment remains one row per source path. `agentSources` retains the main-agent mark
and bounded child identities/names; a repeat reference keeps its opaque attachment ID and merges
attribution. Explicit user handoff identity and turn placement survive later scans. Immutable
shown snapshots remain distinct versions. Optional provenance fields migrate old rows to their
previous agent/user meaning. Withheld outside-project paths retain provenance until the existing
scope gate admits them. Child descriptors retain the delegating parent turn identity when known.

The filter offers **All / Main agent / Subagents / You** only after this thread has had a child
(or a retained attachment records one). Before then Subagents is absent. Child completion does
not remove it, and an empty child bucket remains selectable. A first-child membership event
refreshes this chrome without subscribing it to every child token. Attribution, filtering,
chronology, selection and file admission stay host-owned; `attachments.preview@1` still replaces
only the preview body.

**Turn disclosures make that chronology navigable without making transcript rows its authority.**
`SessionAttachmentTurnSectioning` and `GitTurnCheckpointID` are shared Core sources on both
desktop hosts. The Mac controller adapts its checkpoint record to the provider-neutral boundary
value; Linux uses that same value model through its CoreSlice link. Sectioning projects bounded
attachment values against the bounded `GitTurnBaselineStore` checkpoint ledger. Exact native
message/outbox identities win; agent output otherwise points back to the current checkpoint,
prompt handoffs point forward
to the next admitted checkpoint, and a comparison dropped directly on this pane remains **Between
turns** so a later unrelated prompt cannot claim it. Headers use one
`SessionAttachmentTurnHeaderView` Design source on both hosts, built from `ThemedDisclosureRow`:
`SessionAttachmentListView` owns the same `ThemedTableView` and `ThemedScrollView` construction,
column, selection capacity and viewport on both desktop hosts. Mac supplies its table delegate
and actions; Linux supplies only its AppKit shim and list data. Latest turn stays explicit even
when it has no files, and collapsing a turn removes its attachment items before `NSTableView`
asks for cells. The build cost remains O(attachments log turns), with the
store and ledger ceilings still doing the bounding. The grouping, collapse state, selection repair
and chronology labels stay host-owned beside the list; `attachments.preview@1` still replaces only
the selected file's preview body.

The shared file row changes its constraints and height below 280 points: name and path keep their
two lines, and the full numeric moment moves beneath them. The table delegate changes row heights
only when the pane crosses that width, then updates mounted cells without constructing hidden
rows. At wider widths the date retains its original one-line placement beside the name. This
keeps a narrow panel's exact date from drawing over the filename while preserving the same row
view and accessibility sentence on both desktop hosts.

**The pane is two panes, and the footer is a band.** The list is one half, its preview the
other — a full-bleed `SeparatorView` folds them apart, and the preview is the layout's one
flexible element, filling whatever stands between the fold and the footer. The footer is a
`PaneFooterView` at the pane's floor: the selected file's name over its path on the leading
side, the action control on the trailing side, one centreline between them. An earlier design
computed the preview's height from its content so the footer could hug the picture; the strict
split replaces all of that — nothing in the pane states a content-derived height any more
except the list's own (see below), which is also what keeps every constraint here under
`windowSizeStayPut` (a content height at 500+ is the pane resizing the *window*; a full-page
screenshot once grew the main window to 3386 points). A pane too short for everything gives
way in one order: the preview first, the list after it, the footer never.
`SessionAttachmentsLayoutTests` pins the floor, the band and the order.

**The footer's action is the one the user last took — Finder's pattern, the header control's
rule.** Four buttons (Open / Finder / Copy Path / Chat…) became one `ThemedButton` whose press
performs the remembered action, with a chevron (`ThemedIconButton`, `.besidePrimary`,
`presentsMenu`) beside it presenting the same entries as the row's own context menu — one
builder, `contextMenuEntries(for:)`, so the two surfaces cannot drift. Choosing a rememberable
action (`AttachmentAction`: open, reveal, copy path, copy file, add to chat) from *either* menu
records it through `PreferenceStore` (`SessionAttachmentsDefaults.lastActionKey`) and retitles
the button; the extras — Open in, Compare with, Comment — stay direct, because none of them is
a single press's worth of decision. `AttachmentAction.resolvePreferred` is pure for
`ExternalApps.resolvePreferred`'s reason: a remembered Chat falls back to Open while nothing is
listening, without the memory being overwritten, so the door reopening restores the remembered
answer. A double-click on a row opens without touching the memory, exactly as Finder's does.

**Several rows are a batch.** The list allows multiple selection, and a drag from a selected
row carries every selected row's file — AppKit asks `pasteboardWriterForRow` per row, and the
places a batch lands (a composer, a terminal, Finder) already take several files in one drop.
The preview cannot show three pictures, so it and the footer say the count instead, and the
footer's action applies to all: reveal selects them together, Copy Path joins one path per
line, chat stages one receipt per file. The chevron's batch menu (`actionMenuEntries`) keeps
only the actions that mean something said of several files — no Open in, no comparison, no
comment, each a decision about one thing. A secondary click inside the selection does not
collapse it (Finder's rule); the row menu still speaks for the row under the pointer.

**The list is as tall as its rows, up to half the pane.** It used to be a constant 136pt —
three rows — whatever the session had exchanged, so eight attachments were read through a
letterbox while the pane's slack sat below the footer doing nothing; and this list is where the
panel's per-image tabs are going, which a fixed three rows cannot be. It now asks the table what
its rows measure (its row rects, so the padding the inset style puts above the first row and
below the last is not clipped off into a scroller a complete list has no reason to offer),
capped at `SessionAttachmentsDefaults.listShareOfPane` of the pane and scrolled past that. It is
re-asked from `refresh()` because the rows change and from `viewDidLayout` because the cap is a
fraction of the pane's *height*. The cap is also what makes the height safe at
`listHeightPriority`: a list that can never ask for more than half the pane cannot be what
pushes the footer's action out of reach, so a pane too short for everything gives way in one
order — the preview first, the list after it, and the footer, whose band is `required`, never.

**There are two doors into the list, and conflating them was the bug.**

| | admitted | served to a paired phone |
|---|---|---|
| **scanned** — terminal output, intact terminal-turn transcript prose, finished native assistant prose and explicit image reads | inside the checkout only | yes |
| **declared** — `display_image`, `display_compare_files`, an image dropped or pasted into a prompt or a terminal | anywhere, copied in if it is not already in the checkout | yes |

The containment rule is real, but it is a rule about **what may leave over the wire**, and it was
being enforced at *admission*. Membership in this list is precisely the allowlist
`handleAttachment` resolves against — `RemoteInboundPolicy.acceptsRepositoryPath` is only a
length-and-NUL check — so without containment a single `find ~ -name '*.png'` printed in a
terminal would enumerate the user's pictures into a remotely fetchable list. That is why *scanned*
paths still may not leave the checkout: text is not a handoff, and a build log, a `cat`, or a
repository's own fixtures can name any path on disk.

Terminal scanning has two complementary views of the same output. The live observer reads a
bounded logical-buffer suffix: SwiftTerm joins emulator-owned soft wraps and keeps real line
breaks, so narrowing or resizing the terminal cannot split a shell-printed path. Full-screen
agent TUIs have a second shape the emulator cannot solve: they often wrap markdown themselves
and paint each visual row with cursor movement, so every row is structurally independent in the
terminal buffer. On a reported terminal-turn boundary, Claude and Codex therefore scan the
bounded tail of their provider transcript off-main, through `TranscriptReplay`'s normalization,
and admit assistant text and explicit image reads from the newest turn. Tool results, reasoning, response-item
duplicates and older turns do not enter that scan. Stability retries cover the hook arriving
before the transcript's final record is flushed; source-path dedupe keeps those retries from
recopying or reordering a file. Codex's hook supplies the exact immutable rollout path; if hooks
are absent, the fallback session-tree lookup runs off-main rather than putting externally growing
filesystem work on the activity callback. Grok, OpenCode and ordinary shell output keep the
logical-buffer path until they expose an equally authoritative transcript reader.

**Viewed images keep their full tool paths.** Codex's terminal displays only a basename in
`Viewed image`, even when the image lives several directories below the checkout. Direct
`view_image` calls normalize to image reads. Code-mode `exec` wrappers may contain several
`tools.view_image` calls; the rollout's completed `ImageView` items retain each resolved path,
including parallel calls and calls using variables. Recovery reads those typed records without
interpreting JavaScript. The main Codex terminal's existing exact-rollout file watcher also
wakes attachment discovery while a turn is open, including its initial read on reattachment.
A terminal repaint is not required: the completed image record may be flushed after the TUI
painted its basename. Live notifications share one non-postponing 250 ms window, one active
worker read and one latest pending request. A fresh worker-side stat supplies the signature:
resource values cached on a retained URL cannot prove that a live file is unchanged. An unchanged
signature skips parsing. A new turn clears reference deduplication so re-viewed images can be
attributed to that turn; the
turn-end stability retries remain the fallback for final writes. Native Codex
`imageView` completions and Claude image reads use the same content policy. Non-image reads,
other tool inputs and tool results stay excluded. Literal paths are percent-encoded before
entering the ordinary scanner so spaces and quotes cannot split them. These are scanned
references: detection preferences, outside-project custody, attribution and source-path dedupe
all remain host-owned. This adds no presentation surface or extension slot.

The usual turn has one or two image reads; the stress fixture has 4,096. Transcript reads
retain the 2 MiB tail budget and the shared detector resolves at most 512 candidates. Each
structured image path is capped at 4 KiB before encoding. File resolution remains on
`AttachmentDetectionWorker`; no image bytes are decoded during discovery.

Live observers share one serial preparation worker across the terminal fleet. Each keeps one
active scan and one latest-buffer request; cancelling synchronous regex or file work does not
free its slot until it actually returns. Buffer reading, fingerprinting and path resolution all
run on that worker, and cancelled queued work stops before reading. Generation checks still fence
admission after custody preparation. Plain paths match only from the start of a token: retrying
every suffix made a path-free 16 KiB line consume seconds and multiplied that cost across cancelled
scans. See [the measurement and regression boundary](performance.md#attachment-scan-contention-and-title-discovery--2026-10-04).

**The scanned rule is a default, and the user may answer it — `includesAttachmentsOutsideProject`,
off.** It is the safety measure that has to survive being configurable, so widening it does not
relax what the endpoint stands on: an outside path admitted under the wide scope is *copied in*
like a declared file and marked `isOutsideProject`, so every listed file still sits somewhere the
app controls. Narrowing again is enforced at **read** — `attachments(for:)` is the one door the
pane, the MCP tools and the phone all pass through, so the gate closes for all three at once
whether or not anything was open to notice. The bytes stay in custody until the row leaves for an
ordinary reason, so the answer can be changed back without destroying what it already took.

Refused paths are remembered per session as `WithheldAttachmentReference` — a path and a kind, in
memory, never persisted and never served. That is what lets the pane's band say *how many* files
the rule is costing this session without the app taking custody of one byte, and what the widening
admits immediately: nothing re-reads a terminal's buffer on a settings change, so without it "show
me those" would be answered by an unchanged list until an agent happened to print the path again.

**The band appears only when the setting would change this pane.** A session whose files are all
inside its project is never asked about files outside it: a rule advertised where it costs nothing
teaches people to turn it off before they have ever needed it. It is a `PaneFooterView` at the
pane's floor — the actions row stops above it while it is there — with the count in the header's
own terse voice and a tertiary button saying what pressing it would do. `SessionAttachmentsLayoutTests`
pins the silence, the appearance and the effect.

**A listener may only ever see a finished store.** `admit` announces synchronously and the pane
answers by refreshing, which admits whatever is still withheld — so the withheld list is cleared
*before* the announcement, not after. The other order handed the listener the same work again and
the two recursed until the stack ran out: a segmentation fault, from turning a setting on.

A *declared* file is a different act, and applying the same rule to it protected nothing while
costing everything. `display_image` resolves the file, decodes it, size-checks it and draws it in
the panel — and then handed it to a recorder that dropped it unless it was in the checkout. Agents
work in one-off places (`$TMPDIR`, `/tmp`, a scratch directory), so in practice the one signal in
the system that unambiguously means *here is a picture* could never reach the pane. This project
is its own example: the render tests write every screenshot to `$TMPDIR/ThreadingRenders`.

**A declared file from outside the checkout is copied into
`Application Support/Threading/Attachments/<session>/<slot>/`, not referenced.** Attachments are
references everywhere else on purpose — the project file stays authoritative, so an overwrite
refreshes every preview — and this is the case that rule does not cover: nothing else owns a
temporary file, the list is persisted and outlives the turn, and reading prunes rows whose file
has gone. A reference into `$TMPDIR` therefore comes back as an empty pane once the reaper has
run, which is the vanishing-attachments bug wearing a new hat. Copying also *restores* the
property containment was really providing, more strongly than before: every file in the list now
sits somewhere the app controls, the checkout or its own store.

Two consequences worth keeping for ordinary declared and scanned attachments:

- **The dedupe key is the source path, not the row's own path.** A copy's path is minted per
  attachment, so matching on it would file every regenerated chart as a new row. A second
  declaration of the same source keeps the row's slot — and therefore its identity on the remote
  wire — and overwrites the bytes underneath it. The immutable capture door used by
  `display_image` and `display_html` deliberately bypasses this dedupe.
- **Custody ends where the row does.** A row evicted by the cap, and every row of a session that
  `retainOnly` forgets, takes its copied bytes with it. A *referenced* file is never deleted:
  it belongs to the checkout, and losing a row is not a reason to touch the user's file.

**The reference root is the session's execution directory, not its project's folder.** An
automation or managed-workspace session can run in a separate checkout. The Linux SQLite adapter
reads the exact session and its attachment document on one worker connection, derives
`workingDirectory(in:)` from that session and project, then lets the shared codec validate each
reference against that root. Using a navigator project path instead admits a scanned checkout
file live but rejects it on the next launch. The Linux native stream adapter scans only completed
assistant prose. Its PTY adapter reads SwiftTerm's bounded logical suffix after coalesced live
output receipts. Both use the shared detector, inside-project row preparation and shared
outside-project custody. A scope change widens already withheld paths through one paced worker
job per session and the store gates reads immediately on narrowing. Terminal-turn transcript
recovery still needs host wiring.

**The opening prompt's images are a handoff too, and were the one that filed nothing.** The
session-start composer shows an attached picture, appends its path to the text it sends — a CLI
takes a path, never pixels — and used to stop there, so the only surface that can show a picture
before a session exists was also the only one whose pictures no session could show back. The
paths now travel beside the prompt (`SessionComposerViewControllerDelegate`) rather than being
parsed back out of the sentence, and `SessionCoordinator` files them through `PromptAttachment.record`
the moment the session id exists. A path recovered from prose would be a guess; this is a fact.

**Provenance is `SessionAttachment.Origin`, and it is coarser than it looks.** A terminal scan
reads the whole buffer and cannot tell a path the agent printed from one the user typed, so
everything scanned is `agent` — the session surfaced it. `user` is reserved for a deliberate
handoff through `PromptAttachment.record`: the composer's attachment strip, and a drop on the
terminal, which has to be recorded at the drop because the CLI swallows the path into `[Image #1]`
and scanning never sees it. The pane marks every row and offers All / Agent / You as a
`ThemedSegmentedControl`, hidden while the whole list is one side's. The phone shows the same mark
when the host sends one (`RemoteAttachmentDTO.origin`, optional so an older host is not guessed at).

Settings' per-agent **attachment detection** toggle gates *scanning* only. A declared handoff is
not detection, so turning it off does not hide the images you attach or the ones the agent shows
in the panel — which the empty state now says, because an empty pane that blames a setting for
something the setting does not control is worse than an empty pane.

The Chats settings page builds those toggles from `AgentKind.allCases`, the same closed set used by the
stored disabled set and scanner consumers. This is load-bearing because the empty pane directs a
user to that page by runtime name: a runtime with a setting but no row would give a precise route
to a control that did not exist.

### Acting on a row

The pane's four buttons act on the *selected* file, which is everything a pane holding one preview
can offer. A row's own menu (`ThemedTableView.onContextMenu`, the hook `ThemedOutlineView` already
had) says the same four for the row actually pointed at, and adds the one thing no button under a
single preview can: **another row's name**. Secondary-click opens it, `accessibilityPerformShowMenu`
is its pointerless twin, and the click also *selects* — the preview below is what "this file" means
in this pane, so a menu acting on one row while the picture under it shows another is the pane
disagreeing with itself in front of the user. Items capture the attachment they were built for, the
file tree's rule: a menu left open cannot act on a list that changed underneath it.
`contextMenuEntries(for:)` is where the decisions live, apart from the presentation, because
presenting a real dropdown needs a key window and the rules do not.

**A comparison is between two of the session's own pictures, and `AttachmentComparison` is the one
place that decides which and in what order.** Three surfaces ask — the submenu, a row dragged onto
a row, a picture dragged in from outside — and a menu that offers a pair the drop refuses is one
defect said twice.

- **Images only.** That is `CompareViewController`'s own rule read back rather than a second one:
  it classifies a pair from the bytes, and a PDF is binary, so every comparison offered for a PDF
  row would open a tab saying it cannot draw one. A PDF is therefore neither a name in the submenu
  nor a drop target — absent, not disabled, per the design system's rule for an offer that is
  always dead.
- **The clock decides the direction, not the gesture.** `ordered(_:_:in:)` puts the older file on
  the left whichever way the pair was named. A wipe travels old → new, so ordering by the drag would
  make the same pair read backwards depending on which row the pointer started from — an arrow
  claiming this morning's screenshot replaced this afternoon's. The list is a chronology and a
  comparison drawn from it is a chronology of two. **The clock alone is not enough, because ties are
  the common case**: both of the store's doors stamp one `timestamp` for a whole batch
  (`record(urls:)`, `record(declared:)`, `admitOutsideProject`), so two pictures from one terminal
  scan — or one `display_compare_files` — carry the same instant, and `<=` handed the decision back
  to the gesture. A tie falls back to the list's own order (a later row is the older picture) and
  then to the id, so the answer cannot depend on which row the drag started from. A fixture whose
  timestamps are seconds apart never sees this; `SessionAttachmentComparisonTests` records a real
  batch.
- **The submenu is built from the unfiltered list.** All / Agent / You is a convenience about
  provenance, and "how does the one I sent differ from the one it made" is precisely the question
  filtering it would make unanswerable.

The pane hands the pair to `onCompare`, a closure the display pane wires to its own
`addCompareTab` — so a comparison asked for twice reuses the tab that already holds the pair,
exactly as an agent's `display_compare_files` does. A closure rather than a walk up to the parent:
placing a tab is the panel's decision, and a list that knew how would need a whole panel to be
tested.

**Every drop lands *on* a row.** There is no order to insert into — the list is a chronology, and
not the user's to rewrite — so the only question a drop can answer is *which picture, against
which*. A pointer AppKit proposes between two rows is retargeted (`setDropRow`) to the nearer of
them rather than refused, which is what makes a 42-point row a target anyone can hit.

- **Rows are drag sources** (`pasteboardWriterForRow`), so a row also drags out to Finder or into
  a composer. That the file URL is on the pasteboard is what makes "a file cannot be compared with
  itself" **one** rule instead of two: the same picture dragged in from Finder is the same picture,
  and the check is `matches(_:path:)` against the target rather than a remembered row index.
- **A picture from outside is filed before it is compared**, through `PromptAttachment.record` —
  the same door a picture dropped on a composer goes through, so it lands as `user` and, from
  outside the checkout, is copied into custody. Not incidental: a Compare tab is persisted by path,
  and a screenshot dragged out of Preview lives in a directory macOS will reap, so a comparison
  drawn against a bare reference would come back empty some morning. It also puts the picture into
  the list it was dropped on, which is where anyone would look for it next. A file that is *already
  listed* is handed back as it stands only when its row is a **reference** — then the row and the
  drag name the same current bytes. A row that is a custody **copy** is re-declared instead, because
  custody froze its bytes when it took them: a chart regenerated at the same path since would
  otherwise be compared as it was that morning, and the store's dedupe-by-source rule refreshes the
  copy in its own slot.
- **Validation may not write anything.** `AttachmentComparisonDrop.canRead` answers from the
  pasteboard alone; `PromptAttachment.paths`, which writes a fileless picture to disk, is reached
  only from `acceptDrop`. A drag is answered on every frame of the pointer's travel, and the other
  way round is a file per frame. The two must also answer in the same *order*: `paths`
  short-circuits on any file URL and never looks at the bitmap beside it, so `canRead` asks
  `carriesFiles` first and only falls back to pixels when there are none — a text file dragged out
  of Mail with a picture preview attached otherwise lit a row up and then filed nothing. The temp
  file a fileless drop mints is deleted once its bytes are in custody, guarded on both the minted
  name and custody having been taken; the composer keeps its own because a CLI is about to be
  handed that path.
- **The validation is asked again at the drop.** `acceptDrop` re-runs `canDrop` rather than
  trusting the `validateDrop` that lit the row up: a terminal scan's debounce is a main-queue timer
  and event tracking is a common run-loop mode, so an attachment recorded mid-drag inserts at the
  top and slides every row down one — landing the release on the row *above* the one that said
  "Drop to compare", and on a dead-end binary comparison if that row is a PDF.
- **The row draws the drop, not AppKit** (`draggingDestinationFeedbackStyle = .none`), and it takes
  two views to do it: the **row** carries the wash, because that is the surface that draws selection
  and the two have to be one shape (`ThemedTableRowView.isDropTarget`, see
  [`design-system.md`](design-system.md) — drawn from the *cell* it was a plate visibly narrower
  than the selection stacked above it and exactly as tall, reported as looking odd); the **cell**
  carries the sentence, because the labels are its (`SessionAttachmentRowView.isDropTarget`).
  A ring answers *here*, which is the part the pointer
  already said; what makes an unfamiliar gesture learnable is the sentence, so the row's *secondary*
  line — the path, the one line nobody reads mid-drag — becomes **Drop to compare** in the accent,
  and takes its own text back when the pointer leaves. **Only that line.** The first version said
  the sentence by replacing the row: thumbnail and name gave their place to a saturated
  `accentMuted` plate under a full-accent ring, so the list opened a hole exactly where the picture
  you were aiming at had been, and a pointer affordance drew louder than the selection the user had
  chosen two rows above it — visible in a picture and in no assertion anyone would have written,
  which is what `testRendersTheDropAffordance` exists for. The wash is now
  `Design.Surface.dropTarget`, the third of the accent-at-16% family beside `searchMatch` and
  `annotationTarget` and held back for the same reason: it covers a row that still has to be read.
  No border, following the tab strip's own drop band — "a quiet wash, nothing louder". The mark is
  raised on one row at a time from a held index, because a drag reports continuously and hiding
  four labels on every visible row sixty times a second is a list relaying itself under the
  pointer. `ThemedTableView.onDraggingExited` exists for the other half of that: AppKit tells the
  *view* that a drag left or ended and the delegate neither, so a list drawing its own affordance
  would otherwise leave it lit on the last row crossed.

## Browser comparisons in the panel

`browser_visual_compare` opens its result in the panel as a `.browserComparison` tab —
`BrowserComparisonViewController` on `ImageCompareView`, with the computed diff map as a second view
and **Accept New Revision** as a user-only header action.

**That tab is deliberately not persisted, and the reason is a contract rather than an oversight.**
The panel's rolling browser-artifact ring (`cacheBrowserVisualArtifact`) evicts by count, so a
persisted tab pointing into it comes back after a relaunch naming files that have been swept — a
comparison showing two empty boxes, which is worse than no tab. The alternative was a comparison
bundle whose lifetime is tied to the tab; this codebase picked the other contract, because a
comparison is a moment rather than a document: the page has moved on by the next launch, and
re-running it is one tool call. The controller therefore holds its own bytes and
`persistedTab(_:)` has no branch for it.

The ring is still written, and the tool still reports `Actual PNG:` and `Diff PNG:` paths — a terminal
agent reads files, and an MCP image block is not one. The two uses are simply not the same use: the
ring is evidence with a lifetime, and the tab is a surface with bytes in hand.

The durable half lives elsewhere: baselines are project-scoped in `BrowserBaselineStore`, not in the
panel's per-session cache. See [`agent-browser.md`](agent-browser.md).

### Window-wide docking and nested groups

`WorkspaceDockController` owns a bounded split tree around the conversation and right-hand
panel. The project navigator remains an outer split item. The conversation and panel each have
a stable branch controller, so a new bottom row can wrap the entire workspace or just one side;
a docked group can then be split again. Existing content controllers move through
`TabTransferCoordinator` without being reconstructed. Browser page callbacks and Simulator
membership persistence are rebound when their tab changes host.

Reopening a singleton surface resolves its existing tab across the session's hosts. Quiet
attachment updates refresh a moved list without selecting it. Commands search visible dock
hosts, preferring focus; Find, device actions and Review's file jump therefore survive a move.
Checkout and turn events reach those hosts too, and every group uses the same browser-count
resolver. A background session's activation updates its own selection without revealing it in
the user's current workspace.

The outer 22 points target the complete workspace. Farther inside, the nearest edge targets the
conversation, side panel, or existing dock group; the middle of the side panel or of a dock
group joins it, appending the tab to its row. Preview geometry is calculated from those same
views and the same split shares (`WorkspaceDockLayout.workspaceShare`/`paneShare`) used on
commit. `WorkspaceDockController.landing(at:in:targets:…)` is the pure decision, tested without
a window.

**A tab row is always a row.** `dragDestination` asks every visible strip before it asks for a
docking landing, and `isOverTabRow` makes the dock refuse a landing under any strip in the
window. The first version asked for a split first, and the side panel's strip — which is also
the top of a pane — answered "Split Above" everywhere, so no drag could join the panel at all.
It also offered a left/right split after a 400 ms hold over a group's strip, sampled by a 10 Hz
timer; a pause to aim while reordering turned the drop into a split, with the strip's own
reorder marker still showing. Every landing is now a function of position alone and no timer
runs during a drag. Escape clears the preview without creating a pane or changing storage.

A lone tab can neither split nor rejoin the pane it fills, the side panel included, so no
landing leaves a pane empty beside its result. The side panel itself never stands empty beside
its own docked panes: when its last tab closes or moves away, `absorbDockedPaneIntoEmptyPanel`
moves the nearest pane of its branch (`WorkspaceDockLayout.nearestPane`) into it, controllers
and selection intact, and the branch folds back. Collapsing the branch would have hidden the
docked panes with it; keeping the empty panel wasted half of it and stranded the panel toggle in
a pane with nothing to show. A panel left empty while its session was elsewhere is normalized
the same way on the next visit, unless stored panel tabs could not be rebuilt yet.

The tab menu and View ▸ Split Tab (`tab.split.*`, palette-reachable, no default chords) share
`splitTab`: a tab sharing its pane splits that pane; a lone tab splits the whole workspace. The
menu's header names which, and each row wears the half it creates.

The additional groups reuse `DisplayPaneController`, scoped by `.dock(UUID)`; a docked group's
header keeps no slot for the window's panel toggle, which only the side panel holds. Eight
additional groups is the ceiling. Hover reads only the visible, bounded tree; group construction
and persistence happen on commit, and divider fractions are persisted on release.

**A session switch installs nothing when the tree's shape is unchanged.** `installTree` compares
the layout's skeleton — nodes and axes, not fractions — with what is installed, and a switch
between two undocked sessions returns at once. The first version rebuilt on every switch and
took `base` out of the window each time, so the terminal released and reallocated its Metal
resources and `viewDidAppear` refocused it twice per selection. When the shape does change, only
controllers whose parent changes move: a branch already hosting its content is left alone, and
a previous root that is now nested is not torn down. `WindowMoveProbe` in `WorkspaceDockTests`
guards the undocked case. Session switches retain controllers but detach inactive panes.

Closing a group's last tab collapses its split, for a background session as well as the one on
screen. A group restored with no tabs and none stored is removed rather than shown as an empty
frame; one whose stored tabs could not be rebuilt yet keeps its place. Removing a session tears
down its dock hosts as well as its original panel and drawer.

The customization gate is deliberately host-only for docking topology, targets, tab movement,
selection, capture lifetime and persistence. Existing tab-strip extension decoration and the
shared theme continue to own their published presentation surfaces. The passive landing
preview lives in `UI/Design/WorkspaceDockPreview.swift`: the shared `Design.Surface.dropTarget`
wash with an accent edge and a `floating` caption, both through `applySurface` so theme,
appearance and Increase Contrast changes re-resolve them; it glides between landings at
`Design.Motion.quick` and never intercepts the pointer. Strip drops paint the same drop role,
so a row and a pane say "this is where it lands" in one voice.

## Remote bridge compatibility

Remote host preparation proves the installed bridge accepts the shipping launch contract. It runs
one bounded handshake with a fixture token in `THREADING_SESSION_TOKEN`, a private temporary cache
and an absent socket, then removes the scratch directory. The bridge must answer with its offline
initialize result. Checking the executable/hash alone admitted an older Linux helper that required
`--token`: every remote Claude MCP launch exited 64, while a live test still using `--token`
passed. Linux smoke tests and the live forwarding test now use the shipping environment form.
This probe runs once per host preparation on its worker, never per turn or on the main actor.
