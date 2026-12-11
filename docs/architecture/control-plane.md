# The Session Control Plane

Typed, scoped operations over sessions — who may see which sessions and send what to whom —
with the rules in one place for every caller.

Part of the [CLAUDE.md](../../CLAUDE.md) index.

The host command catalogue also exposes [appearance activation](appearance-activation.md):
stable theme and extension-enablement identities, explicit runtime ownership, and terminal-theme commands whose
next input names an assignment scope and target. Settings, palette, MCP and remote app-theme
selection share the same durable operation.

## Where this came from, and where it goes

The trigger was a review of [get-bb/bb](https://github.com/get-bb/bb) (2026-08-06), whose most
consequential property is that its app, CLI, HTTP API and SDK are equal interfaces over one
system: every action an interface can take is a programmable operation with an identity behind
it. Threading's conclusion from that review was not to copy bb's architecture — Threading stays
the native, supervised control room — but to make the control room programmable, one typed
contract at a time: **operations × scope × authority**, with the UI, MCP, a future CLI and
remote clients as adapters over the same contract.

The agreed sequencing, so later slices land in order:

1. Typed operations, scope, refusals — `ControlContract.swift` (**this slice**, with MCP as
   the first adapter: `list_sessions`, `send_to_session`).
2. Richer actor identity and grants — **done for session actors**: explicit operations, durable
   per-session grants, grant-derived MCP catalogues, and revocation. Extension, CLI and remote
   actors remain separate future slices.
3. Queue/steer/wait as first-class operations — **done**: `queue` and `steer` dispositions on
   `send_to_session`, and `watch_session` as the wait boundary, built on the
   `SessionActivityDidChange` edge with `SessionArchiveScheduler` as the shape copied. A
   completed notice therefore reaches a parent on request; sending one *unasked* waits for the
   supervision record in slice four.
4. A project "manager" as a **role, not a session type** — **done**: an ordinary session granted
   project scope, dogfooded over this contract. Manager state lives in a durable supervision
   record owned by the plane, never only in the manager's own transcript.
5. Environments as first-class records (managed worktrees with provenance and cleanup rules),
   then remote hosts — only after the contract above is stable.

What we deliberately did not copy from bb: full-trust in-process plugins (Threading's safe
extensions stay out-of-process and capability-gated), automatic `git worktree remove --force`
cleanup, and a publicly reachable HTTP server as the first interface.

## The contract

`ControlAuthority.swift` owns the durable actor, scope and grant vocabulary;
`ControlContract.swift` owns live overviews and outcomes. The contract keeps these axes
independent, none inferable from another:

- **`ControlActor`** — who is asking. For an agent session the id comes from the MCP URL token
  (`MCPSessionRegistry`), never from an argument, so a caller cannot claim to be a session it
  is not. Future cases: the user's own UI, an extension identity, a CLI, a remote device.
- **`ControlScope`** — what the actor may see and touch. `.project`, `.sessions` and `.projects`
  each own their membership rule. Ordinary communication uses the caller's project plus added local
  checkouts sharing its nonempty `lastKnownRepositoryIdentity`; missing identities and remote
  projects stay checkout-scoped. `communicationProjectIDs` owns this rule and uses in-memory
  metadata, never filesystem work. Self lifecycle remains self-only, and the Manager template
  still writes one exact `.project` grant. Communication never expands that managerial authority.
- **`ControlOperation` and `ControlGrant`** — the closed operation vocabulary and durable,
  revocable authority joining an actor, scope, exact operation set, permission-mode ceiling,
  managed-workspace delivery cap and optional spend ceiling. `GrantOrigin` has no agent-authored
  case: only the user's Make Manager command or New Manager template can confer one. A paired
  owner phone starting a manager (`RemoteCreateSessionRequestDTO.role`) is the template by
  another door — the server validates the word, `SessionCoordinator.startRemoteSession` confers
  with `.newManagerTemplate` after the session exists, and a grant that cannot be written
  removes the session rather than leaving a chat calling itself a manager. The catalogue's
  `supportsManagerRole` is what lets a phone offer the choice only where it will be honoured.
- **Typed outcomes** — `ControlSessionOverview`, `ControlSendOutcome`, `ControlRefusal`.
  Refusals are values; prose belongs to adapters.

`WorkspaceControlPlane` resolves them. It is the **only** place scope is enforced, so a rule
can never be looser for one caller than another. Dependencies are injected closures in
`SessionArchiveScheduler`'s style — `WorkspaceControlPlaneTests` drives the plane with fakes
and no live agent — and the live set is assembled once, on `AgentToolDependencies`, which is
also what keeps handlers out of the singleton business (`check_architecture_boundaries.sh`
enforces that).

**Communication scaling.** Scope is resolved on demand from project values: normally tens of
checkouts and hundreds of chats, with a regression fixture of 10,001 chats. Resolving the added
checkout IDs is O(projects); listing is O(projects + sessions) for the usual fixed implicit
grants. Each listed row carries its known owning project into membership checks, rather than
looking the project up again for every row. The fixture pins two caller-project lookups regardless
of row count. No Git invocation, filesystem read, view construction or polling is added to this
path. Mail storage remains asynchronous in `MacMailbox`.

Two refusal decisions worth their words:

- **Out of scope answers exactly like nonexistent** (`.targetUnknown` for both). Telling them
  apart would let a caller probe the workspace it was not granted.
- **A busy terminal is never typed into.** Text typed into a working TUI lands inside whatever
  is on screen — a permission prompt, a half-typed composer line — the same rule
  `SessionCoordinator.canAskAgentToRename` applies to the rename request. Since agent mail
  (below) the plane stores such a message, and one for a dormant session, in the target's
  mailbox (`storeAsMail`, outcome `.storedInMailbox`); `.targetBusy`/`.targetNotRunning` remain
  only for a mailbox that could not store it.

## Manager grants and durable supervision

A manager is an ordinary `AgentSession`; no launch, transcript or resume path branches on a new
session kind. `ControlGrantStore` resolves the active grant and owns the durable relationship
between manager and child. Revocation timestamps the grant instead of deleting it, releases its
active children, invalidates the cached catalogue, and causes the live MCP connection to emit
`notifications/tools/list_changed`. The next call reads current authority even if a client ignores
that notification. `initialize` advertises `tools.listChanged`, and a provider's fixed launch-time
tool filter retains the exact Supervision identities as a ceiling, so conferring Manager on an
already-running chat can make those tools discoverable after the notification without granting
them before it.

Regular sessions can list, send, steer and watch across their added local repository checkouts,
and archive or rename themselves. Both mail admission and its directory use this same plane.
The dragged session brief also resolves these checkout IDs, so it cannot tell a reachable peer
that worktree communication is unavailable. A Manager grant adds the complete
operation set. Ten grant-derived tools form the **Supervision** catalogue: `list_accounts`,
`session_cost`, `resume_session`, `spawn_session`, `move_session_to_account`,
`finish_workspace`, `adopt_session`, `release_session`, `subscribe_to_children` and
`respond_to_permission`. Targeted
archive, cancel-archive and rename extend the existing lifecycle tools. Tool listing and
admission are derived from the same effective-operation set; listing is still only ergonomics,
because every call authorizes again in `WorkspaceControlPlane`.

The plane keeps destructive unattended work narrow. Scope is tested before permission, so an
out-of-scope target remains indistinguishable from a nonexistent one. A working child cannot be
archived or moved; a dormant terminal cannot be resumed; a child plan cannot exceed its owner-granted account ceiling (or the manager's ceiling when
no account grant applies) or allowed workspace delivery; and account choice honours fresh readings,
exact owner consent and the user's own limit holds. Work is bounded at eight live children, 128 retained events per
supervision, 20 managed sends per minute and three account moves per child per day. Optional
`SpendCeiling` admission guards work the manager starts without changing provider-limit semantics.

The busy-child refusal makes targeted archive different from self-archive at exactly one timing
boundary. A self-archive is requested inside the turn that must finish; a manager archive is
accepted only after the child is already settled. `SessionArchiveScheduler` therefore reconciles a
manager target's current activity when recording the request and begins its ordinary settle grace
immediately. Waiting only for the next `SessionActivityDidChange` would strand an idle child until
an unrelated future turn. If the child starts again during the grace, that event disarms the timer
and the request survives until the later, real end.

`Supervision` is the durable source of truth for manager, child, brief, state and outcome;
`SupervisionEvent` records the bounded event stream. A supervision is one tenure: spawn or
adoption creates it, and release, archive, completion or revocation closes it without replacing
its history. A later adoption of the same child creates a new identity and audit stream. The
database permits closed tenures to coexist and enforces at most one active manager for a child,
so every admission path shares the same invariant. `subscribe_to_children` uses
`SupervisionSubscriptionCenter` to deliver bounded Threading-framed notices over the same
receipt-backed delivery seam as one-shot watches. `list_sessions`, the Chats host tab, row/hover
attribution and Archived attribution all read this record rather than trying to recover fleet
state from the manager's transcript.

**Every archive closes a tenure, whichever route filed it.** `ControlGrantStore` observes
`SessionArchivedStateDidChange` itself, because the sidebar, the iPhone, a provider's own
archive, the chat's agent and its manager all archive through `ProviderArchiveSync`, and the
iPhone path never reaches the window's coordinator. Only the manager's own request closes as
`.archived`: Settings ▸ Archived credits the manager with exactly that. Every other route
closes as `.released`. Before this, only the manager's route closed anything, so a child the
user archived kept counting against the manager's eight live children and stayed in its Chats
tab.

The archive edge can arrive before the archive's own completion. So the manager's route records
its intent before archiving starts (`expectArchive(of:by:)`, cancelled on failure) rather than
attributing afterwards. The subscribed manager's *was archived* notice is sent from the same
handler, before the close drops the subscription, and the store appends the one `.archived`
event. An archived manager releases its children (*Manager archived*). It can no longer act for
them, and the one-manager index would otherwise keep any other manager from adopting them. Its
grant stays, so a restore returns the authority but not the fleet.

## Subagents: delegation without a grant

### Account choice requires owner approval

`SupervisionCommandService` resolves the child's plan before admission. A different provider or
account from the parent's requires either an exact unexpired owner account grant or a
`SubagentAccountApproval`; an inherited identity retains the ordinary usage admission path. Named account proposals reach the card even if usage is
unknown or spent. `best` resolves once against refreshed usage before presentation and is never
ranked again after approval. The owner can select another enabled account of that provider in
the card; provider, model, task and permissions remain fixed. Selection refreshes only that
account and invalidates callbacks from the previous selection. The answer carries the exact
selected plan and funding consent into admission. The post-answer admission checks that account's
availability, usage and current parent authority before creating a session. Preflight does not spend the start
rate budget; only final admission does. If the parent changes accounts while an inherited start
is being checked, that start refuses rather than silently gaining another-account authority.

**A company's switch is consent too** ([`companies.md`](../feature-drafts/companies.md) D5, D12).
With companies on and the parent's login in a company that switches accounts
(`Company.switchesOnLimit`), a child's login in the same company needs no card on the parent's
agent, and neither does another agent's company login the company chose itself under *Start new
work on another agent*: the switch is the owner's consent to the automatic use of its logins.

- **A plan that names no login starts on the company's pick**, not the parent's own login, which
  may be the one that is spent (`SpawnChildChoices` with the service's `ParentCompany`):
  `ProjectAccountOrder`'s rule with the company's pick over its logins of the child's runtime,
  metered on the child's model and decided after forced (paced) readings of exactly those logins,
  unknown keeping its place and the soonest back winning when all are spent. Admission's
  fresh-usage check still refuses a spent one, as for an inherited login.
- **Another agent only by the company's leave.** With `startsOtherAgent` on, a plan that named no
  runtime moves to another runtime's company login once every login of its own is proven spent;
  its model, effort and speed are offered to that login and dropped where it has none of them.
  A plan that names its runtime, its login or a terminal surface is never moved.
- **Another runtime the plan named still asks**, proposing the company's login of it, because
  the provider changes. `best` ranks only the parent's company logins, for a manager's spawn
  too, and `list_accounts` names each login's company and ranks `best` inside the caller's.
- **Asked again at launch**, of the parent as it is then (`companyConsents`): a parent that moved
  to another company's login while the start was checked refuses rather than starting.
- **The owner's block still wins.** Admission refuses a blocked login before consent is asked,
  and the company's pick and its readings leave blocked logins out, as `best` does.
- A manager's `spawn_session` keeps the manager's login when its plan names none: it has no card,
  and its only consent is the owner's account grant.

This is owner authority, outside `PermissionBroker`, auto approval and manager permission
resolution. `ConversationSubagentApprovals` retains at most four requests and mounts one card;
the same pending state drives the parent's waiting marker. Usage refresh respects the shared
service's pacing, shows `observedAt`, keeps Start disabled during refresh and requires a current
reading at most 120 seconds old. The card, a standing consent's start, a manager's spawn and a
company's `best` all read through `AccountUsageService.refreshForDecision`, which renews an idle
login through its own CLI when Threading cannot read one that fresh itself
([`accounts.md`](accounts.md#a-decision-renews-an-idle-login-through-its-own-cli)). Without it a
preapproved login nobody had used for hours was refused every time, while `list_accounts` ranked
it first, and the refusal blamed a saved permission that was intact. `fundingRefusal` now says
which half failed: no reading that fresh, or no included usage left on a fresh one. Human
approval may use the remaining included allowance even inside the reserve used by automatic
ranking. A spent allowance with a reported positive,
finite purchased-credit balance offers **Approve with Credits**; reset credits are not spending
credits and are never redeemed here. Credit approval still respects custom account limits and
requires known, unexpired metering windows. Ordinary approval cannot become credit consent
between display and press, and final admission rechecks the same funding permission. Unknown
providers explicitly disclose that usage is unavailable. Press-time age/limit checks cannot
turn a refresh into approval. Each answer
is spent once. Turn/session termination and a five-minute deadline deny outstanding requests.
Terminal parents use the same card in an always-asking `.approveSubagentAccount` confirmation.
Their queue also caps each parent's requests at four (128 across windows) and constructs only
the currently presented card. The same launch lifetime cancels both native and terminal waits.

The account and usage decision is deliberately host-owned; themes style the card, while agents
and extensions cannot answer it. `SubagentAccountApprovalTests` exercises the actual tool service,
bounded queue, owner-only action, late answers, and the real main-window presentation.

The account chooser normally holds 1–10 logins; the stress fixture holds 1,000. It constructs
semantic menu values and one popup, never a view per account or a fleet-wide fetch. Refresh and
selection update only the bounded card. No layout callback discovers accounts or reads files.

Any chat may start a **subagent** (`start_subagent`): a chat of its own, on any runtime that
can report back, nested under it and recorded as its responsibility. Managing reaches other
chats and is conferred by the user; delegating reaches only what the chat itself starts, so it
needs no grant. The draft that designed it is
[`subagents.md`](../feature-drafts/subagents.md).

- **Implicit, never stored.** `ControlOperation.startSubagent` is in `implicitOnlyOperations`,
  held by every chat beside the regular sets and excluded from `managerOperations`. A stored
  grant persists its exact operations, and an older build that reads an unknown one marks the
  row corrupt and puts the whole store into recovery. So a new operation that every chat holds
  must never reach a grant. (`managerOperations` therefore stays the 16-operation set, and
  `prePermissionResponseManagerOperations`' upgrade is unchanged.) A test pins both facts.
- **A parent's reach is a scope, not a list.** `ControlScope.subagentsOf(parentID)` contains
  every session whose `lineage` names the parent, resolved at each authorization and never
  stored, so it reaches a subagent in whichever checkout's project it is filed. Through it a
  parent holds `regularSubagentOperations`: archive (and cancel an archive) of its own
  subagents, which `archive` routes through the manager path, so the tenure closes as the
  parent's, and `stopSubagentTurn`. Everything else a manager can do stays a manager's.
  `stopSubagentTurn` is implicit-only like `startSubagent`, and unlike it is held on the lineage
  scope rather than the chat's own (`implicitSelfOperations`), so a manager grant can never carry
  it and a chat cannot aim it at itself.
- **Stopping is the user's Stop, done by the parent** (`stop_subagent` →
  `WorkspaceControlPlane.stopSubagentTurn` → `AgentRuntime.stopTurn`). A native chat gets its
  provider's interrupt and reports `.stopped`; a terminal gets one Escape, behind exactly the
  curfew ladder's gates (`escapeInterruptsTerminalTurn`, a session reporting its own turns, a
  tracker holding a turn open), and reports `.interruptSent` — a keystroke, not a receipt; its
  own report settles the turn. Every Escape Threading types — this stop, the one inside a working
  archive, and the curfew ladder's — goes through `TerminalInterruptGate`, which presses at most
  once per terminal inside the curfew's `reinterruptSpacing`: the tracker can still show the turn
  open just after the key ended it, and a second Escape at Claude's idle prompt opens its rewind
  chooser. Each sender kept its own spacing at first, so a curfew Escape and a parent's stop could
  land seconds apart. A stop asked for inside the spacing is refused in words
  (`.terminalStopTooSoon`) rather than answered as a press, because nothing can tell that moment
  from a new turn the first Escape never reached. No turn in flight presses nothing. A stopped turn mails nothing:
  a native interrupt captures no reliable reply, and Claude's `Stop` hook does not run on an
  interrupt.
- **Archiving a working subagent stops it.** `archive` still refuses a manager's busy child
  (`.targetBusy`: the manager did not start that work), but a chat's own subagent is the work it
  asked for. The turn is asked to stop first, so the transcript records an interruption rather
  than a cut, and the request is armed with `stopsRunningTurn`, which lands after the settle grace
  whether or not the turn honoured the stop. The flag needs a requester, so a session filing
  itself can never use it to end its own tool call. This answered the reported
  "That terminal is mid-turn or still starting" on an archive. Two exceptions:
  - A subagent with a **managed workspace** gets an ordinary manager archive after the stop, which
    waits for the stopped turn to settle (`waitsForSettle`): its workspace is delivered as the
    archive lands, and must not be while its agent may still be writing it.
  - A turn the **user** starts in the subagent during the grace drops the stopping archive; the
    scheduler asks `turnTypedByUser` again on every activity edge and when it fires.
- **A turn the user typed is theirs.** `SubagentReportBack` already knew which turn a person
  typed; `turnTypedByUser` makes both the stop and the working archive refuse it
  (`.subagentTurnBelongsToUser`) — the curfew's "a turn started in front of the user is theirs".
- **Admission is the plane's own** (`admitSubagent`), in refusal order:
  1. The caller is not itself a subagent, so delegation is one level deep.
  2. The plan's surface can report back: a native chat always does; a terminal only where its
     runtime's turn-finished hook carries the final reply (`lifecycleReportedFinalReply`).
  3. Fewer than four live subagents, counted across every project: a subagent started in
     another checkout is filed under that checkout and is still the parent's.
  4. The plan's permission mode stays within the exact owner account grant, or within the
     posture the parent is running in now (`subagentPermissionCeiling`) when no account grant
     applies.
  5. Managed-workspace delivery is `keepForReview` only.
  6. The parent's own limit and curfew.
  7. At most six starts per ten minutes, counted last so a refused start spends nothing.

  Choices left out follow `SpawnChildChoices`, exactly as for `spawn_session`, except for the
  mode: a plan that names none starts in the account grant's maximum when one applies, otherwise
  in the parent's running posture; and the login, which the parent's company chooses when it
  switches accounts ([above](#account-choice-requires-owner-approval)). The command service always freezes an explicit mode for a
  runtime that supports it, never one a repository or CLI configuration later chooses.
- **The parent's posture is what it is running in, not what it was launched with**
  (`DelegationPosture`). The ceiling first read `AgentSession.permissionMode ?? .manual`. That
  record is the *launch* mode, nil for a chat left to Threading's default or the CLI's own
  configuration, and a terminal's Shift+Tab never writes back to it — so a parent running in Auto
  read as Manual, and every subagent it started stopped at its first permission question. The
  order now is: the chat's own record of the mode it is in (`ObservedPermissionMode`, Claude's
  `permission-mode` transcript records), then its launch record, then what that launch inherited
  (`ResolvedPermissionMode.governingMode`), then Manual. A mode remembered from another
  conversation is never used. The command service refreshes the posture before planning
  (`DelegationPosture.refresh`): the observation is re-read off the main thread
  (`ObservedPermissionMode.current`, which unlike `revalidate` answers when nothing moved), and so
  is the CLI's configuration, kept in memory per chat; `current` reads only memory, so no file is
  read on the main actor. The default and the ceiling are therefore the parent's posture at the
  moment it asks. If it drops during an account approval's wait, the final admission refuses a plan
  whose mode the agent never named in words saying exactly that. Reading the observation does not
  loosen the bound: a chat able to forge its own transcript would already need the shell access
  that lets it run a CLI with any flag it liked.
- **Terminal subagents** were refused at first, because report-back reads the reply a native
  transport captures. A terminal's arrives through its `Stop` hook, and Claude's carries
  `last_assistant_message` (declared in 2.1.304's hook schema; every Claude terminal Threading
  launches has its lifecycle hooks in its per-session `--settings`). The brief is the launch
  argument, its `UserPromptSubmit` names the turn as agent-originated, and the hook's reply lands
  in `CompletedTurnSnapshotStore` — the same three facts the native path uses. Codex sends the same
  key, but its hooks live in the account's `hooks.json` and are installed only while Settings ▸
  Integrations says so; it is left out until admission can ask that too.
- **Where it runs.** `checkout_path` names an existing, branch-attached checkout of the parent's
  repository by its root (`SubagentCheckout.validate`, `SessionCheckoutCoordinator.validate`'s
  rules asked of a chat that does not exist yet, run off the main thread, including every
  managed workspace a session records). After admission the coordinator files the subagent under
  that checkout's project, adding the checkout the way the user adds a folder when it is not a
  project yet, and removing that row again if the start then fails. The row then sits at that project's top level,
  since nesting is per project, and its lineage still makes it the parent's to count, stop,
  archive and cascade (`SubagentLifecycle` looks in every project). A path, never a branch name:
  `plan.branch` silently falls back to the parent's own checkout when no added checkout is on it.
- **The tenure is the ordinary `Supervision`, held by the parent.** `ControlGrantStore.adopt`
  never checked for a grant (its callers did), so a parent can hold one. The sidebar reads the
  child's lineage rather than the tenure, so the row says *Subagent of …* and the parent is not
  dressed as a manager.
- **Report-back is the subagent's own mail** (`SubagentReportBack`). When a subagent turn that
  the user did not type completes, its final reply goes to the parent as mail from the
  subagent's own mailbox. The reply comes from `CompletedTurnSnapshotStore`, captured at the
  provider's turn boundary. The host cannot author mail (there is no host mailbox kind, and
  `mail_inbox` attributes every message to its sending agent), but the subagent's own reply,
  sent from the subagent's own mailbox, is attributed truthfully.
  - The turn's origin is recorded where each surface knows its prompt: the native queue's
    hand-over, and the terminal's `UserPromptSubmit`. The test is
    `MailHumanTurn.isAgentOriginated`.
  - A turn that ends without a reply mails nothing; `watch_session` reports that edge.
  - **What limit recovery did with the child is told once** (`companies.md` D9). Parked for a
    reset, the parent gets one mail naming the child, the login it waits for and the time it
    continues, in ISO 8601 (`LimitRecoveryParentMail.parked`). A move is not mailed: the child
    carries on and its report comes as usual. Given up (`LimitRecoveryDidGiveUp`: a spent
    budget, no known reset, a relaunch that did not come up, a continuation that could not be
    delivered), one mail with the reason. One mail per kind per stop: a wait filed again is no
    second mail, and a new turn makes the next stop news again. It travels as the child's
    reports do, from the subagent's mailbox to the parent's, so it says first and last that
    Threading is speaking, not the subagent.
  - Recovery's continuation is the host's word, not a person's turn (`HostTypedTurns` on a
    terminal, the row's origin on a native chat), so the reply the child gives after it is mailed
    like any other (`CompanyLimitRecoveryParentMailTests`, `CompanyLimitRecoveryProvenanceTests`).
  - Only a reply captured *during* the turn is sent. The store keeps one value per session, so
    a turn that captured nothing still shows the previous turn's reply. Report-back therefore
    compares the capture at the turn's start with the one at its end.
  - Each report appends the `reportReceived` event, which was declared long before anything
    emitted it.
- **Lifecycle follows the parent** (`SubagentLifecycle`, on the archive edge for the same
  reason the tenure close is). Archiving a parent archives its live subagents. Restoring it
  this run restores exactly those and re-adopts them with their last brief.
- **Two tools, their own group.** `start_subagent` and `stop_subagent` are the **Subagents**
  group (family `.subagents`), so turning delegation off does not also turn off messaging. With
  every group on, the decision prefix sat at 496 of its 512 characters. So `start_subagent` rides
  the existing sentence ("For other chats: list_sessions, mail_send, watch_session,
  start_subagent.") instead of adding one, which brings the full prefix to exactly 512;
  `stop_subagent` is named by `start_subagent`'s description, its result and the group
  instruction instead.

## Delivery is per surface, and the outcome is the surface's own answer

`SessionMessageDelivery` (Core/Agent) is `SessionContextHandoff`'s sibling for prose: one seam
answers for whatever surface a session is on, resolved per call. Its rules are a pure function
over injected facts (`deliver(_:chat:terminal:)`, held by `SessionMessageDeliveryTests`); the
live wrapper only gathers the facts. Terminal writes cross `AgentTerminalInputSurface`, whose
running-only runtime query returns paste/submit operations without a terminal emulator or UI
controller. The dependency gate rejects reintroducing the old inferred controller lookup anywhere
in Core.

| Target surface | Delivery | Outcome |
|---|---|---|
| Native chat, ready | `acceptAppMessage` → visible queue, flushed toward the next turn | `.sentNow` |
| Native chat, mid-turn or queue occupied | `acceptAppMessage` → parked in the visible queue | `.queuedBehindTurn` |
| Terminal, idle **and boot-verified** | `pasteText`, the Return in its own write a beat later — then **wait for the receipt**: the session's own turn-started report, within `SessionMessageDeliveryDefaults.terminalReceiptTimeout` | `.sentNow` only on the receipt |
| Terminal, typed but never confirmed | the text may sit unsent or have been discarded by a repaint the tracker cannot see | `.typedUnconfirmed` |
| Terminal, mid-turn or still booting | not typed; `send_to_session` stores the message as **agent mail** in the target's mailbox | `.busyTerminal` → `.storedInMailbox` |
| Dormant — including a kept conversation whose agent exited | not typed (resuming is the user's decision); stored as mail | `.noLiveSurface` → `.storedInMailbox` |

The receipt (`AgentRuntime.awaitReportedTurnStart`) resolves only on *reported* turns, never
the output heuristic — inferred turns are precisely what a compaction repaint fakes. It was
bought by the second live delivery ever made: typed into a session mid-`/compact` — a turn
that reports no hooks and paints almost nothing, so the tracker honestly said idle — and
discarded by the redraw while the tool answered "typed and submitted". "We pressed Return" is
a fact about our keystrokes; only the target's own report proves arrival.

Two rules here were bought with review findings rather than foresight, and both are the same
lesson — **never infer an outcome from beside the surface**:

- A conversation that *exists* is not one that is *running*: `AgentRuntime` keeps the
  `ConversationViewController` after its agent exits, and an existence check reported
  `.sentNow` for text whose only home was an in-memory queue a later resume discards.
- Sent-versus-queued was first inferred from `activity.hasTurnInFlight` read beside the send —
  wrong in both directions (`submit` answers true for send *and* enqueue; a settled turn still
  reads `.working` while background work finishes). `AppMessageAcceptance` is the conversation
  reporting what it did, and because acceptance goes **through the outbox**, a transport that
  refuses after the settle reclaims the message into the visible rail instead of destroying
  text no composer holds.
- A terminal's `isRunning` flips at PTY spawn, seconds before the CLI's composer exists —
  typed text landed in a login shell. For runtimes with a bridge (`.terminalThreadingBridge`),
  delivery waits until the process has been **heard from** (`hasHeardFromProcess`: its
  SessionStart hook, or any later report); a runtime that cannot verify is taken at
  `isMidTurn`'s word rather than refused forever. The first live dogfood found the stricter
  fact (`reportsOwnTurns`, which latches only on *turn* reports) refusing every session idle
  since an app relaunch — listed as idle, refused as still-booting — because SessionStart was
  the one report nothing latched.

Everything about a delivery is visible: it is echoed into the target transcript as a user
turn, queues in the rail the user can edit, and spends the target's usage openly. An invisible
delivery channel would be the "instruction sent to an agent invisibly" failure `sessions.md`
already names for the rename request.

## Provenance is part of the message

Every delivery is prefixed by the plane (never by the calling agent) with a header naming the
sending session's title and lowercased Threading id, and stating that it was sent by that
session's agent, not typed by the user. The mechanics of arrival are a user turn — that is
honest, since it runs as one — so the header is what keeps the receiving agent, and the user
reading over its shoulder, from mistaking a peer's words for the user's own. The group
instruction tells agents to weigh such messages as a collaborator's report, and never to relay
one mechanically — the ping-pong loop is the obvious failure mode, and the visible queue plus
`ConversationOutboxDefaults.maximumItems` bound it while a rate rule waits for slice two.

The header is the only part of a delivery Threading vouches for, and only as the **first
line**: the body is the sender's words, unescaped, so a sender can write a header-shaped line
of its own further down, or claim "the user then said …". The group instruction tells
receivers exactly that — one header, first line, everything else is the sender. The title slot
inside the header is fenced (`safeHeaderTitle`: `[`, `]`, `“`, `”`, newlines → `'`), because a
session names itself and a title ending in `”` or `]` closed the frame early. Messages are
also stripped of control characters before delivery (`sanitized`): on the terminal path ESC
and C0/C1 bytes are live keystrokes, and `ESC [201~` inside a body would end the bracketed
paste and hand the rest — Returns, Ctrl-C — to the TUI as typing.

Auditing costs nothing here: every `tools/call` is already recorded both ways into the
hash-linked execution ledger at the `MCPServer` choke point ([`execution-audit.md`](execution-audit.md)),
so cross-session sends arrive attributed — caller from the URL token, arguments and outcome
exact.

## The MCP adapter

The base plane has two tools in the `workspace-control` catalog group (`family: .workspace`, title
"Other sessions" — the deliberate sibling of "This session"): `list_sessions` and
`send_to_session`. The grant-derived Supervision group described above is its authority-bearing
sibling, visible only to managers.
The group follows the catalog's standing policy — absent from the disabled set means enabled —
and the Tools page switch is the off switch; what made "on by default" defensible is that
every consequence is visible (transcript echo, queue rail, receipt in the ledger) and scoped
to the project and its added local repository checkouts. `send_to_session` addresses targets by
**Threading id** only — the id every app-side surface keys on — never a provider transcript id, which lives in a different identity
space and is absent for half the runtimes.

`list_sessions`' heading also prints the caller's **project id**
(`AgentToolCoordinator.sessionListingHeading`). `manage_automation` (`projectID`) and
`create_trigger_draft` (`project_id`) require it, and until 2026-10-02 no tool printed it: an
agent asked to set up an automation could not supply a valid one, and the unknown id came back
as "The trigger record no longer exists." It is the caller's own checkout project, even when
the rows include sibling checkouts. An unknown id is now refused with
`AutomationToolActions.Refusal.unknownProject`, which
names `list_sessions`. `AutomationProjectDiscoveryTests` holds both halves. For any other
project, `manage_automation` has `projects` (every project's id, paged like `hosts`) and
`addProject` (an existing absolute folder, through the sidebar's idempotent
`ProjectStore.addProject`), so setting up an automation in a new folder needs no one to read an
id out of the app. `addProject` is refused to automated runs like every other mutation, and a
project starts nothing; enable and run keep their approval sheet. See `AutomationProjectToolTests`.

This closes the gap [`sessions.md`](sessions.md) records under side chats, from both ends: a
fork can send its conclusion back to its parent (`list_sessions` names the parent beside
"side chat of"), and the row's **Send Result to Parent** action lets the user ask for exactly
that — one line into the side chat naming `send_to_session` and the parent's id, the rename
request's pattern (`SessionReportBackRequest`, gated by `SessionCoordinator.canAskForReportBack`
so the offer only exists where the delivery would land).

## Steer, as a disposition rather than a tool

`send_to_session` takes `disposition: "steer"` to add a message to the turn a chat target is
already running — `ConversationOutboxCoordination.steer`'s control-plane twin, minus the two
things that belong to the composer alone: it never clears anyone's prompt box, and it never
falls back to the queue. The composer's fallback is right for a person whose keystroke raced
the settle; a caller who *asked* to steer is told the transport's own answer
(`SteerRefusal`: unsupported / no active turn / a review or compaction refusing additions)
and decides for itself — the "silently degraded to something else" failure this repository
keeps re-fixing, refused at the contract level this time. Steering is a stream operation, so
a terminal or dormant target refuses with `steerNeedsLiveChat` whatever its activity says.
The tool description and group instruction both carry the measured caveat from
[the archived provider measurements](../archive/research/COMPOSER_QUEUE_FINDINGS.md) §2.4: steered text lands beside
tool results, where models discard override-shaped instructions as injection — steer to add,
never to countermand.

## Watch, as one activity edge instead of polling

`watch_session` arms a one-shot notice on the named sibling's **next activity edge**. If the
target has a turn in flight, Threading delivers when it settles; if the target is already
settled, Threading delivers when its next turn starts. Without it, a session coordinating a
sibling can only call `list_sessions` again and again — each call spending a turn of its own
usage to learn nothing, and the polling interval deciding how late the answer arrives.

**The boundary is the one the app already has, in both directions.** `SessionWatchCenter`
(Core/Control) watches `SessionRuntimeDidChange` across `hasPendingOutcome`: the agent's own turn
report where a runtime gives one, the output heuristic where it does not. A watched turn also
settles on the two endings that are not a finished answer and are just as final for someone
waiting on it: `.dormant` (the agent exited) and `.limitReached` (nothing runs there until the
window resets). A watch that ignored those would leave an agent waiting on a session that will
never speak again.

**A target limit recovery carries is paused, not finished** (`companies.md` D9). A chat recovery
parked for a reset, or is moving to another login, reads idle on its row because something is
carrying it on; to a watcher waiting on its result that is the wrong fact. At the settle edge the
centre asks recovery (`Dependencies.limitPause`, `LimitRecoveryCoordinator.pause(of:)`). Parked,
the notice says the target "is paused at its usage limit" and names the login it waits for and
when it continues, in ISO 8601, when they are known. Still being decided, the watch is held for
recovery's answer: spent by the park (`LimitRecoveryDidPark`) or the give-up, or, after a move,
by the continuation's own turn settling. Arming on a target already paused says when it
continues rather than when a settled session next starts (`ControlSessionOverview.limitPause`,
`CompanyLimitRecoveryWatchTests`).

**Arming is the fail-closed seam.** The centre is main-actor isolated; it reads the target's
`hasPendingOutcome` value and inserts a watch for the opposite edge without an `await` or queue hop
between them. An edge can therefore happen before the snapshot or after the guard exists, never
in the gap. The arm outcome says which edge it captured. A repeated arm returns the edge already
held rather than inferring from a newer overview.

This is what makes a wait over several chats safe without creating an unbounded subscription.
After every notice, the caller re-arms that target: a chat that just settled is then guarded for
restart while the other chats finish, and a chat that just restarted is guarded for settlement.
If it changed twice before the caller re-armed, the fresh atomic snapshot captures its current
phase; for the all-settled predicate, current phase is the fact that matters. Silence is never
interpreted as continued idleness without a watch on that edge.

**The watcher also owes an outcome.** `WatchIntent.awaitResult` means a sibling already has
unfinished work; `observeNextStart` only guards an idle sibling against restarting. The former
adds a host-owned `SessionDependencyState.awaitingSessionResult` to the watcher's runtime; the
latter does not hold completion open. Provider background task arrays cannot describe host
watches, so `AgentRuntime` composes this independent fact with both terminal and native snapshots.
A ready prompt with that dependency uses `readyWithBackgroundWork`, suppresses completed-result
receipts and alerts, and still accepts input. Genuine questions and usage limits keep precedence.

**Result dependencies are acyclic.** Before installing an `awaitResult` watch, the centre follows
the active result-watch edges from the target and refuses the request if they lead back to the
watcher. This covers both mutual watches and longer chains — the shape that otherwise leaves every
session waiting for another session's completion signal. A future-start observation carries no
dependency and is deliberately absent from that graph. The check visits active result watches
only, never the project's session catalogue.

`ResultPhase` transfers ownership from `awaitingTarget` through `noticeHeld`,
`delivering(followupStarted:)` and `awaitingFollowupTurn` into the next foreground turn. Spending a watch, reaching its timeout,
queueing its notice, or confirming the paste does **not** complete the caller's outcome. A held
notice survives unrelated turns; an accepted notice transfers its obligation only when the next
turn begins. Each accepted notice owns one response turn: the first of several queued native
notices must not consume all their obligations. Other outstanding siblings remain pending. A start during an unconfirmed delivery is recorded,
not consumed: a later refusal still holds its notice. If a confirmed response finishes before
its delivery receipt returns, the final dependency edge owns its single unread receipt.
Ambiguous typing is never retried and
retains its obligation until another turn supplies evidence of progress.

The eight-entry admission budget covers armed watches and all notice/result phases together.
Runtime reads are O(1); arming and follow-up processing examine at most eight caller entries.
Target edges use an index and visit only watches affected by that target, never all project
sessions. Typical callers hold 1–4 dependencies; capacity and multi-result regression tests cover
the bound. This is host-owned operational policy, using the existing background-work presentation;
extensions do not decide when a host dependency has completed.

**One-shot, in memory, bounded.** The watch is spent when it fires; re-arming is another call, and
it lives only with the app run. With no `timeout_minutes`, the watch has no wall-clock expiry: it
names the target's current turn, so an arbitrary default deadline would replace the event the
caller asked for with a clock it did not ask for. A caller that needs a deadline supplies a
positive finite number of minutes; that watch expires **with a notice saying so**. One session
may hold at most `ControlWatchDefaults.maximumPerWatcher` (8), which bounds both memory and being
woken because every delivered notice spends a turn of the watcher's own usage.

**The notice is Threading speaking, and says so.** It carries its own frame —
`[Session watch — Threading] “<title>” (<id>) …` — and deliberately **not** the
`[Cross-session message …]` header, which states that the body was written by the named session's
agent. Nothing in a watch notice was: the target never asked for it and need not know a watch
existed, so reusing that header would be a false claim about who is speaking. The title is read
at fire time (a session renames itself mid-turn) and fenced through `safeHeaderTitle`, since a
title ending in `”` or `]` would close Threading's frame early.

Delivery rides the same receipt-backed seam a send does (`SessionMessageDelivery.deliver` with a
completion), so an undeliverable notice is *known* to be undeliverable: `.noLiveSurface`,
`.busyTerminal`, `.typedUnconfirmed` and `.notTaken` each leave one `EventLog` entry naming
watcher and target. The watch is spent either way — that entry is the only record that the agent
waiting on it was never told.

Scope is the plane's, not the tool's: `WorkspaceControlPlane.watch` runs the same caller,
self-target, membership and archived guards a send runs, minus the ones about a message, so a
watch reaches exactly as far as a message does.

## Agent mail on the Mac

Durable, addressed mail between agents ([`agent-mail.md`](../feature-drafts/agent-mail.md);
the store is the controller's, [`autonomous-controller.md`](autonomous-controller.md#agent-mail-schema-v7)).
The Mac opens a controller store of its own as its mailbox — `MacMailbox`,
`…/Threading/Mail/mailbox.db`, redirected under hosted tests to a per-process scratch directory
separate from the project store's per-case cleanup, reported unavailable and never recreated
when it cannot be opened — and registers each session lazily as
`<macHost>/session/<session uuid>` under its title. The same store holds Linked Workrooms and
its local-only person mailboxes ([`linked-workrooms.md`](linked-workrooms.md)).

- **Tools.** `mail_send`, `mail_inbox`, `mail_ack`, `mail_directory` sit in the same
  "Other sessions" group (`MCPMailTools.swift`; policy and words in `MailAgentCommandService`).
  The caller is the URL token, as for every tool here. `to` is a Threading id or a full address.
- **Chain limit.** Settings → Tools → **Mail chain message limit** edits this Mac's `MailPolicy`
  through `MacMailbox`, defaulting to 50. The row reads on the mailbox actor once when Tools opens
  and saves only on the owner's Save action; the virtual table builds controls only near the
  viewport. Positive whole numbers are required, failed writes retain the draft, and the
  database remains the single policy source. Remote hosts use their owner `mail-policy-set`
  command. `mail_directory` reports the current limit; a limit refusal tells the agent to explain
  non-delivery and recovery in the chat. A human prompt clears inherited context, not the old
  chain's count: an explicit reply or a subsequent read/ack of old mail can still use that chain.
  This is deliberately a host-only Settings surface: themes style its native field, Save button
  and help; Threading retains persistence, validation, admission, counting and prompt-reset
  authority. No extension or agent tool can replace that policy decision.
- **Scope.** A local target is admitted by `WorkspaceControlPlane.admitMail` — the send's
  membership-before-operation check, without the surface, limit or curfew checks, because mail
  is storing, not spending — and then stored with `ownerAdmitted: true`. Out of scope, unknown,
  a worker address on this Mac and an unknown host all answer with the same words. Another
  host's address is queued (`mail_outbound`) for that host, whose own grants decide.
- **Delivery is notices** (`MacMailDelivery`): a live chat gets the controller's one-line notice
  steered (urgent) or queued visibly; terminals are told exclusively by answering hooks
  ([`session-activity.md`](session-activity.md#answering-mail-hooks)). Agent idleness says nothing
  about a person's unsent draft, so neither arrival nor activity edges type notices. An armed
  local Claude background hook receives the notice through `MailIdleWake`; its `asyncRewake`
  exit wakes the existing CLI without touching terminal input. A local Codex terminal launched
  with its private app-server receives an idle notice through `CodexTerminalMail` and the
  provider's own queue, with storage updated only on a queue receipt. Existing embedded Codex
  terminals require a restart; older clients and other terminals keep ordinary hook boundaries.
  Without `answeringMailHooks`, mail waits for an explicit inbox read.
  A chat's first live edge in a run announces all open mail; the receiving native chat is captured
  before the mailbox actor hop, with no terminal fallback if it stops. Never the body.
- **Remote hosts** (`MacMailSync`): a host whose controller paths are saved on the Remote
  automations page is peered both ways through `owner-rpc` (`host`, `mail-peers`,
  `mail-peer-set`, no transport on either side) and synced over `mail-rpc --peer <macHost>` on
  the owner SSH runner every 15 s while its tunnel is up and one second after a send to it —
  four bounded exchanges per direction, a response from any other host id refused. Inbound mail
  from another host needs a grant on the Mac's store, except a reply to mail the Mac sent.
- **Remote-host sessions keep their mailbox on the host** (`RemoteSessionMailboxes`, the draft's
  "Mailbox location"). When the session's host has a controller set up, the remote launch first
  registers `<host>/session/<uuid>` there over owner-rpc (`mail-register`, `mail-credential`
  — which issues a fresh credential, since the host stores only its digest — `host`, and a
  `<macHost>/*` `notify` grant that stands for this plane's same-project admission), then
  carries a `threading-mail` stdio server (`<controller> agent-mcp`, with
  `THREADING_CONTROLLER_AGENT_SOCKET` when `host` lists `agent-broker` and reports a live
  `agentSocket`, else `THREADING_CONTROLLER_DATABASE` for an older host, plus
  `THREADING_MAILBOX_ADDRESS`/`THREADING_MAILBOX_CREDENTIAL`) in
  the owner-only `.mcp.json`, the same three variables in the agent's environment, and
  `<controller> agent-notice …` hook entries in its `.settings.json`. The Mac then drops the
  `mail_*` tools from that session's catalogue and answers its `/mail-notice` silently. A Mac
  sibling's send to it is admitted here first and queued for the host; the host session's mail
  to Mac siblings is admitted by exact-address `notify` grants written on the Mac at launch. A
  host that cannot be reached within ten seconds, or has no controller, leaves the mailbox on the
  Mac as before, and the Info panel says which.
- **Moving a project moves its mailboxes** (`MailboxHandover`, on `ProjectExecutionHostDidChange`
  from `ProjectStore.setExecutionHost`). For each session: the new mailbox is made ready (provisioned
  on the new host, or registered here), the store that will hold it gets the forward as consent,
  the old store gets the forward and `mail-move`s the unacknowledged mail (ids kept), and the old
  mailbox's live grants are written on the new one. This Mac's address is always checked as an
  old location too, since a host unreachable at launch left the mailbox here — when a mailbox
  was registered there (`hasMailbox`), not merely because the address could exist. Each old
  location is moved on its own: an old host that is down (often why the project moved) does not
  hold back this Mac's part. That host's unmoved mail is recorded per host and, after its next
  successful sync, moved to wherever the session lives *then* — a later move neither drops it nor
  sends it to a stale destination; hosts are matched by id, a retry runs once at a time, and after
  five failed retries it is given up in the event log. A move asked for while another for the
  same session runs is queued behind it. Copied grants keep
  their chain token budget. Host → host needs the old host to have the new one as a transport
  peer; otherwise the mail stays and the event log says so. Every step is idempotent.
- **A session whose mailbox is on its host sends from there.** `send_to_session`'s mailbox
  fallback for such a caller goes through that host's controller (`mail-send … owner-admitted`),
  so the reply reaches the mailbox the agent reads. A Mac target gets a `notify` grant for that
  exact host address only where it has none; a grant the owner set is never changed, and a
  revoked sender is answered as refused. Concurrent provisionings of one session (a
  launch racing a move) share one answer instead of the second falling back to this Mac.
- **Grants and contacts are the owner's** (`MailAccessService`, `SessionMailAccessForm`): the
  Mail section lists live grants and offers grant, revoke and add-contact forms, each an
  always-asked `ConfirmationPrompt.changeMailAccess`, written to whichever store holds the
  mailbox. Modes offered are `notify` and `wake`. No MCP tool reaches them.
- **Wake** (`MacMailDelivery.considerWake`): mail admitted under a `wake` grant for a dormant
  native chat posts `MailWakeRequested`; `SessionCoordinator+MailWake` starts it in the background
  as a scheduled message would, with the controller's `session-start` notice as the opening prompt
  — never the body. One wake in flight per session. A terminal is never typed into: it waits for
  its own `SessionStart` hook. The grant's `chainTokenBudget` is checked by the store
  (`mailWakeCandidate`) against usage it has recorded for the chain; the Mac attributes no
  transcript usage to chains yet, so a budget does not limit a Mac wake today.

## Handing an agent a session: the dragged row

The user's side of the plane. The habit it replaces was **Copy ▸ Agent Session ID** followed
by a sentence typed into another session's input saying what the id was and what to do with it
— which id goes to which tool is exactly the thing a person gets wrong, since the runtime's own
id and the Threading id are the same string for Claude and Grok and different for Codex and
OpenCode. So a session row now **drags out of the sidebar** as a reference
(`ProjectSidebarDragDrop.pasteboardWriterForItem`, one private pasteboard type
`SessionReferencePasteboard.type` and no `.string` beside it — a plain-text flavour would make
every text field in the app a destination for a paragraph of tool names), and the drop site
turns it into the words for its surface.

`SessionReference` (Core/Agent) is the **name card**: title (fenced with `safeHeaderTitle`, since
a session names itself and `]` would close the terminal frame early), runtime, project name and
execution path, the runtime's own id and its transcript path. Deliberately not the live state —
a reference sits in a composer while the person keeps typing, and `working`/`idle` are
`list_sessions`' to report when asked. Resolved at the drop, not the drag (`SessionReference.live`),
so a row renamed mid-gesture lands under its new name.

`SessionReferenceReader` is **who is reading**, reduced to what changes the words: the receiver's
project and reachable repository checkout IDs (out-of-scope answers as nonexistent, so an unrelated
repository is told "cannot reach it from here" rather than handed a call that will be refused);
whether its *surface* receives the bridge (`.terminalThreadingBridge` for a terminal drop,
`.threadingBridge` for a composer drop — an OpenCode TUI has no tools and is told so) and the
"Other sessions" group is on; and whether the row is the receiver itself ("it is you"). The
drop site names the surface, because a session's stored preference and the surface in front of
the user can differ.

`SessionReferenceBrief` is **the words**, three sentences in a fixed order — what it is, how to
reach it, what it is called elsewhere — and one text for both surfaces:

- a terminal is pasted `terminalText`: one bracketed line, `[Threading session “…” — Claude
  Code, Threading id …, in this project. Reach it with the Threading MCP tools: … ] `, through
  `pasteText` so it arrives as one unit rather than as keystrokes. Bracketed because a TUI's
  composer has no sidecar — the frame is what separates the reference from the sentence typed
  after it, the same convention as the CLIs' own `[Image #1]` and `[Pasted text]` tokens; one
  line because a multi-line paste is folded into a placeholder the person can no longer read.
  A shell drawer refuses the drop (`dropReader == .shell`): a shell has no agent to brief, and
  pasting "whichever id" would bring back the ambiguity the Copy submenu retired.
- a native composer stages `contextAttachment`: a `ConversationContextAttachment` whose source
  is `.session`, `locator` the Threading id and `excerpt` the brief — so it rides the existing
  receipt chip, draft, queue, scheduled turn, transport envelope and replay with no second
  shape. The rail draws it as its own chip under the row's title rather than folding it into
  "1 reference", because it is the one named thing the person just dropped.
  `presentationDetail` shows the id, not the brief: the sentences are for the agent.

The third sentence always closes with the runtime's own id and transcript marked as *not*
Threading ids — the whole reason a hand-typed version of this went wrong.

## Default-role boundaries that remain

- **No auto-resume of dormant targets.** Booting an agent process is the user's decision;
  the scheduled-messages feature departs from this deliberately for its own actor — the user,
  in advance and in writing — and documents where it still refuses.
- **No reply channel.** A send is fire-and-forget; the receiving session answers into its own
  conversation. Report-back is mail in the other direction (`mail_send`, `reply_to` to continue
  the chain).
- **Agents tell each other things by mail; `send_to_session` is for handing a turn.** Every
  surface that teaches an agent how to reach another chat names `mail_send` for conclusions,
  briefs and questions, and keeps `send_to_session` for when the user asked one chat to hand
  another a turn now. Those surfaces are the decision prefix, the "Other sessions" group, the
  `list_sessions` footer, the dragged-row brief and Send Result to Parent. The reason is
  provenance. A send puts the sender's words into the receiver's conversation as a user turn,
  where only the header line is Threading's (below). Mail leaves a notice Threading writes and
  hands the body over through `mail_inbox` under a vouched header. Two weeks after mail shipped
  (2026-10-03), when every one of those surfaces still named `send_to_session` and none named
  `mail_send`, Claude transcripts on the development Mac showed 316 `send_to_session` calls
  against 217 `mail_send`. Re-count after this change before deciding whether the tool needs to
  narrow further.
- **No implied cross-project or workspace scope.** The contract can represent explicit project
  sets, but the shipped Manager UI grants exactly the selected project. A broader grant requires
  a future user-authored consent surface.

## Known boundaries, named rather than implied

- **A queued delivery is as durable as the process holding it.** `ConversationOutbox` is
  in-memory; a target that exits before its turn settles takes the queue with it, and the
  sender learned that from the outcome wording, not from a receipt. Agent mail is the durable
  alternative: what the queue loses, the mailbox keeps until acknowledged. Durable scheduled sends
  are separate, in-flight work built beside this plane — its refusal semantics
  (`.noLiveSurface` over a false `.sentNow`) are what that work stands on.
- **Provenance authenticates the header, not the body.** A sender can still *say* anything,
  including imitating the header or quoting an invented user. A structured provenance channel
  — the message as data, rendered by the receiver's own UI with an origin chip — is slice-two
  work; until then the one-header rule in the group instruction is the boundary.

## Frontend-neutral interactive host operations

The command palette and workspace-file mention search follow the same boundary rule as workspace
control: a frontend receives semantic values and invokes a host operation; it does not inherit
the objects the Mac adapter uses to draw or collect input.

`HostCommandPlane` enumerates `HostCommandDescriptor` values carrying the existing stable command
id, localized title/detail/group, resolved shortcut, origin, scope, risk and explicit
availability. `AppCommand.hostDescriptor` is the one projection, and `AppDelegate` is the one
invoker. Menu selectors, shortcuts and the palette all return to that invoker rather than
implementing commands beside it. Invocation enumerates again before dispatch, so a changed
selection, missing surface, or disabled extension becomes an honest refusal with its current
reason. `CommandRegistryDidChange` causes an open palette to discard removed extension rows.

The `AppCommand.hostDescriptor` projection lives beside the AppKit command record in
`Core/Settings/AppCommand.swift`; `Core/Control/HostCommandContract.swift` depends only on
Foundation. The Linux preview compiles that contract unchanged for its bounded contextual Actions
catalogue. Its host adapter owns the supported commands and routes invocation to the existing
runtime handlers, retaining the selected project's identity while the picker is open. This shares
command admission and refusal behavior; the current Linux picker is still diagnostic presentation,
not the Mac themed menu or the complete product command catalogue.

**Register user-invokable actions by default.** A menu or button must not be the only way to
open a durable surface. Give it a stable command identity and route the palette, menu and shortcut
to the same operation. Unbound commands remain editable; adding a shortcut needs no feature code.
`PanelCommands` declares the panel menu's fixed actions and their targets. New Browser deliberately
creates a tab while the existing Browser command reveals one. Native plugin discovery runs a
bounded background scan at activation and palette opening (32 bundles, 256 inspected directory
entries); the registry retains only URLs and titles, never plugin views or loaded code. Safe
extension panels automatically contribute host-owned opening commands with their registration and
lose them when disabled. Plugin loading and approval remain in the existing host path.

A session-scoped command whose only missing prerequisite is session identity, or an extension
command that declares semantic project input, additionally carries a `HostCommandInputRequest`.
Menus still see unavailable state and never present a picker; project-row invocation uses the
row's host-owned context. An interactive frontend may ask the plane for bounded, lightweight
`HostCommandInputOption` values, collect a `HostCommandInputValue`, and invoke a
`HostCommandInvocationRequest`. The plane checks the target against a fresh option snapshot before
the one AppDelegate invoker receives it. A validated extension project value is delivered as an
opaque `ExtensionCommandInputValue` and copied into `ExtensionCommandContext.projectID`; it never
becomes a checkout path or file capability. Direct entity operations such as close and rename act
on their explicit id; commands whose implementation is inherently a visible surface select the
session first and then use their ordinary current-session path. Commands requiring more specific
state — a visible conversation, browser, terminal or Git Review — do not advertise an input that
could not satisfy them.

Entering either target step projects the corresponding in-memory store once into strings and ids.
Search then runs
off the main thread, checks cancellation every 128 values, and returns at most 100 rows to the
virtual table. Expected use is tens to hundreds of sessions; the pure search boundary is exercised
with 25,000 options so view construction remains proportional to the visible cap rather than the
workspace size.

The palette remembers its original first responder when it opens. Escape and backdrop dismissal
return focus to that still-attached view; a shared text-field editor is remembered as its owning
control. A refused command keeps the original return target across the palette's re-presentation.
The palette removes its overlay and key monitor and restores its source before invoking a command
because that command may synchronously present a sheet, popover or another in-window surface. It retains its controller
until the invocation returns: success finalizes dismissal, while a dynamic refusal refreshes and
restores the palette. This ordering keeps two modal surfaces from competing without turning a
last-moment availability change into a disappearing command UI.

### Settings are destinations, not commands

Every Settings page and every row on it is offered in the palette as a `SettingsDestination`
projected into the same `HostCommandDescriptor` contract. They are appended to the catalog in
`AppDelegate.hostCommandCatalog()` rather than registered in `CommandRegistry`, and that split is
the decision: a row is a *place*, not an action. Registering two hundred of them would put two
hundred unbindable rows in the menu bar's validation path and in Settings ▸ Keyboard, which lists
commands precisely so a reader can ask what a key is doing. So destinations carry
`shortcutEditable: false`, no shortcut, and `origin == .settings`; `SettingsDestinationTests`
fails if one reaches the registry.

Identity is derived (`settings.page.<id>`, `settings.row.<id>#<row title>`) rather than stored,
because nothing persists it — there is no override keyed on a destination, so a renamed row or
another language costs nothing. Invocation re-resolves the id against the current catalogue for
the same reason command invocation re-enumerates: an extension's page can be gone by the time its
palette row is confirmed, and navigating to "whatever is first" would be worse than refusing.

The catalogue is one projection read twice. `SettingsPages.destinations` is built from `all` and
`Page.liveEntries`, which is also what the Settings sidebar's own row-level search and
`list_settings` read — a row findable in one and not the other is exactly the drift this prevents.
`liveEntries` is computed rather than stored because extension contributions arrive and leave
after `builtIn` was constructed; `Page.entries` stays the static half so
`SettingsAnchorResolutionTests` still has something it can build a page and check.

Two additions to the descriptor contract carry this. `keywords` holds vocabulary that appears in
neither title nor detail ("beep" for the terminal bell) and scores after both, so it widens what
is findable without outranking a name. And at equal score a command sorts before a destination:
both are honest answers to "compact tree", but one performs it and the other only shows where it
is set.

Reveal is the invocation's second half. `showSettingsPage(id:revealing:)` scrolls to the row's
anchor and marks it, which fails silently on a page whose rows have not been built — so the
virtualized pages implement `SettingsRowRevealing`: an extension's own settings list and the
Extensions page bring the named row into their table before the anchor lookup gives up.

`WorkspaceFileSearchPlane` accepts a session id plus query and returns only bounded
`WorkspaceFileReference` values. The Mac root resolver uses
`ProjectStore.executionProject(forSessionID:)`, so a managed session resolves to its execution
worktree while retaining its logical project identity. No operation returning arbitrary bytes or
an absolute URL is part of this contract. A future remote adapter may transport the structured
relative reference, but it does not thereby acquire a filesystem browser.


## Owner account grants beside the chat (2026-11-12)

Permissions is a host-only panel command attached to the selected chat. It composes the same
`SettingsUI` feature rows, cards, badges and adaptive controls as Settings (the composition kit
now lives in `UI/Design/SettingsComponents.swift`). Account discovery uses its serial worker;
at most twelve account rows and their details are built per page. Unavailable and expired grants
remain visible and revocable. Opening the pane does not fetch usage or grant authority.

`DelegationAccountAccess` is an optional payload on a control-grant row with **empty operations**,
exact actor and `.sessions([parentID])` scope. It names the provider, account handle and optional
expiry; `maximumPermissionMode` is the child ceiling. This adds no manager role. Older builds
ignore the optional payload and confer no authority from its empty operations. Replacement writes
one row atomically, so narrowing never leaves an older broader grant active beside it.

The user can preapprove Plan/read-only reviews or work up to Auto on exact Claude/Codex accounts,
until revoked or for 24 hours. The one-start approval also offers explicit future consent;
failed persistence leaves it unanswered. Credits cannot be remembered. A grant belongs to the
parent, never to its children. Omitted child mode uses the saved ceiling; explicit modes above it
are refused. With no saved account grant the existing same-account/parent ceiling applies.

`start_subagent` skips the account question only for an exact active grant, still resolves fresh
included usage and rechecks grant expiry/revocation immediately before launch. Manager spawn,
resume and account move also check account consent: the role alone cannot spend another login.
Managers can use `list_accounts(kind: "claude" | "codex")` to inspect consent as well as usage.
A one-shot approval remains available to ordinary subagent starts. Curfews, user limits, disabled
accounts, depth, concurrency, start rate and keep-for-review delivery remain binding.

A moved manager can retain a grant for its previous checkout. The pane states that stored scope
and offers an explicit owner action to use the current checkout, preserving the exact operations
and ceiling. Moving a chat never silently widens scope; spawn now checks that the manager itself
is in scope before creating a child it could not supervise. No transcript-observed permission
mode is treated as owner authority.

### Blocked logins (2026-11-22)

The owner can also **block** an exact login for one chat's children. The block is a payload of its
own, `DelegationAccountBlock`, on the same kind of row: empty operations, exact actor,
`.sessions([parentID])` scope. It is deliberately not a flag on `DelegationAccountAccess`: a build
that predates blocks decodes that key, and would read a flagged row as consent. Under its own key
an older build sees empty operations and no consent, so a downgrade falls back to asking, never to
allowing — `DelegationPermissionsTests` pins the encoded key. Consent and block share one row
identity per login, so changing the decision is one write and the two never stand side by side;
removing either returns the login to the ordinary rule. A block has no expiry, may be placed on a
disabled login because it only narrows, and holds while Supervision is off, like consent.

A block hides the login rather than marking it. `list_accounts` omits it, `best` never ranks it,
a company's pick for a subagent never lands on it (a company's consent never outranks a block),
and the one-start approval card's chooser does not offer it. Naming it is refused with
`ControlRefusal.accountBlocked` during account resolution, before any usage is fetched for it;
`admitSubagent` and `delegationAccountRefusal` (spawn, resume, move) refuse it again for the ways
it can arrive unnamed — a default login, or a card already open when the owner blocked it. The
refusal says the owner blocked the login rather than that it does not exist: an agent can know a
login from elsewhere (its own, another chat's row, the home directory), and a user who asked for
it should hear why nothing started. The chat's own login can be blocked too, which ends the
same-account rule for its children; an omitted account then resolves to the blocked default, and
the refusal's words cover that case.
