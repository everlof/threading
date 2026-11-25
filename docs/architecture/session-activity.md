# Session Activity

Deriving dormant/idle/working/awaitingUser/needsAttention, and the lifecycle hooks that replace
the inference.

Part of the [CLAUDE.md](../../CLAUDE.md) index.

`SessionActivityTracker` derives presentation activity from PTY output and lifecycle boundaries,
because an idle agent writes nothing at all — measured at zero bytes over 19s while sitting at
its prompt. Operational policy reads `SessionRuntimeSnapshot` instead: process, foreground turn,
background continuation, blocker, and turn authority are orthogonal typed facts. In particular,
`readyWithBackgroundWork` means the prompt accepts input while an earlier turn's work can still
re-enter the conversation; it is neither a spinner nor a completed outcome.

Host-owned sibling waits are a separate `SessionDependencyState`, composed by `AgentRuntime`
with either provider surface. A provider can report its foreground turn finished while Threading
still owes it a watch notice. Such a session remains `readyWithBackgroundWork`, with no completed
receipt or alert, until the notice hands off to a follow-up turn and that turn finishes. Passive
watches for future starts do not hold outcomes open. See [control-plane.md](control-plane.md#watch-as-one-activity-edge-instead-of-polling)
for the typed intent, delivery ownership and bounded lifetime. Snooze completion follows that
same composed runtime edge; an early provider Stop must not wake it before the host result.
An idle-prompt hook also remains quiet during the dependency, while permission/unknown notices
retain their request semantics.

Five guards and one interaction boundary keep it honest:

- A **byte threshold** (`workingByteThreshold`), so the terminal echoing typed characters is
  not mistaken for work.
- A **quiet interval**, so gaps within a burst of output do not flicker the state.
- A **resize quiet period** (`noteTerminalResized`). Resizing sends `SIGWINCH` and full-screen
  terminal apps answer by repainting everything, which is a large burst of output that we
  caused. Suppression blocks a session *entering* `working`, but deliberately keeps an
  already-working session's timer alive — otherwise resizing mid-task would report it as
  finished.
- A **pointer quiet period** (`noteMouseReportForwarded`). When a program tracks the mouse, the
  wheel *and the pointer itself* are forwarded to it (see the fork's `MacTerminalView.scrollWheel`
  and `mouseMoved`) and it answers each report by repainting — the same we-caused-it output as a
  resize, extended by every event so a momentum gesture or a pointer sweep stays covered.
  Motion is the loud half: Claude Code turns on any-event tracking (`\e[?1003h`, pinned by
  `TerminalThemeBoundaryTests`), so moving the pointer across the terminal reports every cell it
  crosses and the CLI redraws the row under each one — a few cells of travel is already over the
  byte threshold. Before this covered motion, moving the mouse over a *finished* turn started
  the spinner, and on a session that reports its own turns it did the more specific damage of
  looking like the burst below: a hover highlight read as the user having answered a question
  where they stood.
- An **unattended-launch grace** (`noteUnattendedLaunch`). The startup relaunch (see
  [`sessions.md`](sessions.md)) boots sessions with nobody looking, where every earlier
  launch was a selection — so the tracker could assume boot output happens on screen, where
  it opens no flag. A terminal launch with no opening prompt now grants the same grace even
  when selected: switching away during boot cannot turn its repaint into completed work.
  Unattended, the resume's repaint would read as a turn, go quiet, and
  land every restored session on `needsAttention` with a notification apiece. While the
  grace holds, nothing the process emits on its own raises a flag: output opens no inferred
  turn, a bell does not flag, and Claude's idle-prompt `Notification` — which a relaunched
  session sitting at its prompt is precisely the shape of — is ignored (it still latches
  `reportsOwnActivity`, since it does prove the hooks arrived). **Looking does not end the
  grace**: selecting the restored session or attaching a phone is presentation, and both provoke
  the very resize/repaint traffic the grace exists to reject. The grace ends at the first actual
  terminal input, or at the first reported turn boundary. That boundary can be a start, or the
  finish of a turn that began before Threading relaunched; either is proof that the boot repaint
  is over. The remote mirror can type into an unattended terminal, and from that interaction on
  the session flags like any other. There is a third end,
  `endUnattendedLaunchGrace()`, and it exists for exactly one caller: see
  [After a reattach](#after-a-reattach).
- A **submitted-input boundary** (`noteUserInput`). Claude reports a permission prompt but no
  complementary "permission answered" event. A long, silent command can therefore be running
  while the last reported state still says `awaitingUser`. Enter is the provider-neutral fact
  that the terminal answer was committed, locally or remotely: it lowers only the inferred
  waiting flag and returns to the already-open turn. Editing bytes do not claim an answer, and
  an ask-shaped tool call remains owned by its exact `PostToolUse` close hook. The local terminal
  marks the real AppKit input scope explicitly because SwiftTerm carries its own colour/query
  replies through the same low-level sender; those replies are not interaction. Submission is
  semantic too: Kitty-encoded Enter counts, while newlines inside a bracketed paste do not.

The tracker reports an **attention episode** whenever work finishes or a terminal bell raises an
unread result, independently of who is looking. `AgentRuntime` gives that episode a monotonic
conversation generation in `SessionReadReceiptStore`, then projects `idle` / `needsAttention`
for the person reading the row. Operational states — `working`, `awaitingUser`, `limitReached`
and `dormant` — remain shared facts and are never changed by a receipt.

Read identity has one deliberate asymmetry:

- Every owner credential maps to `RemoteCollaborationParticipantDTO.ownerID`. Reading on the Mac,
  an iPhone or a browser therefore clears the result on every owner device.
- An accepted collaborator maps to their stable member id (with the share id as the legacy
  fallback). Their receipt is independent of the owner and every other collaborator. Random
  socket-scoped presence ids never enter durable state.

`session_attention` and `session_read_receipt` persist those generations in SQLite and cascade
with their session. The ledger loads once, lazily, and row projection is then O(1); opening a
local session or successfully attaching a remote live surface advances that identity's receipt.
Participants already viewing the conversation are recorded as having seen a result when it lands,
so the dot does not flash on another one of their devices. A failed ledger load or write projects
an explicit unknown rather than an empty/read default; unknown conservatively retains attention
until persistence can prove otherwise. `AgentRuntime` alone publishes the narrow
`SessionAttentionDidChange` receipt edge. `RemoteSessionMirrorRegistry` observes it and the typed
`SessionRuntimeDidChange` edge separately, then sends one authorization-specific row delta;
receipt and runtime changes no longer depend on the broad local presentation invalidation or an
unrelated project-title or branch mutation. The dashboard snapshot/stream fence and direct
post-visit acknowledgement are specified in
[`status-integrity.md`](status-integrity.md).
An owner acknowledgement also removes the Mac's stable session notification unconditionally,
even when no receipt changed: after relaunch, macOS can still hold the prior process's request
while the new process has no in-memory alert edge to clear. Collaborator receipts never remove
the owner's notification.

**`limitReached` is the one state nothing here can infer.** A provider that refuses a turn over a
rate limit raises no hook — no turn began, none ended — and the CLI answers by printing a sentence
into its TUI, which this file's machinery sees as bytes and reads as work. The state is raised
from the session's own transcript instead, and everything about it — the reader, the tracker's
`limitPark`, the mark, and what may and may not lower it — lives in
[`limit-recovery.md`](limit-recovery.md). What belongs here is the boundary: it is the only
activity in this vocabulary that is not derived from output, hooks or interaction, and the only
one that is *evidence-cleared* rather than presentation-cleared — reading a completed result can
lower `awaitsUser`, and deliberately does not lower this.

SwiftTerm 2 parses direct local-process output on its IO worker. Threading's raw-output observer
marshals the resulting activity callback onto the main actor, which is what lets the tracker use
`Timer` safely. Parser delegate events follow the same boundary: in particular, a BEL is first
coalesced by SwiftTerm's `TerminalEventQueue`, then reaches Threading through the main-actor
`TerminalViewDelegate` callback. Host activity work must never intercept the lower parser callback,
which runs while `TerminalLock` is held.

Grok and OpenCode terminal sessions stay on this provider-neutral output inference. Threading does
not rewrite either runtime's configuration to install lifecycle hooks; adding the runtime does not
pretend that its repaint traffic has Claude/Codex's structured turn semantics.

**An agent that reports its own turns is believed instead.** All of the above is a proxy, and
the guards exist because it cannot tell thinking from repainting. When
`AppSettings.reportsClaudeLifecycleEvents` is on, `AgentLauncher.claudeCommand` writes a
per-session `--settings` file for *terminal* sessions too — lifecycle hooks only, and no
*brokering* `PreToolUse`, because a terminal session raises the CLI's own permission prompt and
intercepting it would replace a working prompt with a second one. `UserPromptSubmit`, `Stop`,
`Notification`, `SessionStart`, `SubagentStart`, and
`SubagentStop` curl back to the listener
(`MCPDefaults.lifecyclePathPrefix`), and `HookLifecycleRelay` hands each report to the session's
tracker. The command is
`MCPDefaults.hookPostCommand`: the event is read from stdin into a shell variable once, POSTed
over `--unix-socket "$THREADING_MCP_SOCKET"`, and — only if that connection could not be made —
the same buffered bytes are POSTed again to `http://127.0.0.1:$THREADING_MCP_PORT`. The
rendezvous is preferred because a path is the same address on the next launch where a port is
not; the loopback retry is what makes the preference free, since a launch whose unix listener did
not bind still reports. Buffering is what makes the retry possible at all: stdin can only be read
once. Both endpoints arrive through the environment rather than as literals, and the URL is
quoted because `?event=` is a shell glob where it sits. Verified end to end against CLI 2.1.217: the three ordinary events arrive in order,
carrying the prompt text. Terminal sessions additionally carry a *tool-scoped, observational*
`PreToolUse`/`PostToolUse` pair for the tools that ask the user outright — see "A runtime's own
'I am waiting'" below, which is where the difference between that pair and the broker is drawn.

**The latch is split, because a report proves only the boundary it is.** `reportsOwnActivity`
latches on the first report of any kind and stops output *ending* a turn: a guess must not
overrule a boundary the agent declared. Switching off the half that *opens* one needs the
narrower fact, `reportsTurnStarts`. Codex complicates that split because goal mode opens an
internal continuation without `UserPromptSubmit`; the rollout's `task_started` record is the
authoritative start. Where that validated rollout is available, output only prompts its bounded
reader and never opens a turn itself.

The fallback for a missing rollout is deliberately one-shot. A Codex `Stop` can grant output one
inferred continuation during that finish's existing grace window; using, expiring, or superseding
the grant consumes it. Making `reportsTurnEnds` itself a permanent grant was measured on 5
September 2026 in a restored idle Codex TUI: periodic repaint output opened a fake turn, the
0.8-second quiet timer closed it, and the cycle posted and withdrew 959 attention alerts without
new input. Sustaining the one inferred continuation remains legal, but opening another requires a
new reported finish, real input, an authoritative start, or a process boundary.

That fallback still has to get past unattended-launch suppression. Measured on 4 September 2026,
Threading relaunched a Codex goal session during an existing turn; the new tracker first received
`Stop` at 22:10:28.405, the rollout wrote the next `task_started` 20 ms later, and the turn was
still writing tool records at 22:28 while its phone row showed no loader. The finish had latched
the runtime into exactly the `reportsTurnEnds && !reportsTurnStarts` case above, but the launch
grace returned from `recordOutput` before that rule was reached. `noteTurnFinished` therefore ends
the grace as well: an authoritative end is proof the resumed CLI has moved beyond boot, and its
self-opened continuation can immediately restore `working` from output even when the rollout path
has not yet been rediscovered by the new controller. That first unobserved finish also opts into
the ordinary Codex continuation grace while preserving the prior idle presentation; a continuation
cancels it, while a genuine finish commits the unread result once the grace expires. This prevents
the same restart gap from posting a false completion alert before it repairs the loader.

The finish-scoped grant also keeps a runtime's *notice* out of this: Claude's idle-prompt
`Notification` says the session is waiting, and a redraw arriving after it must not overwrite
that with work nobody started.

**But inference is the stopgap here, not the answer — the rollout says it outright.** Codex
writes `task_started` with the turn's own id whether or not any hook reports it, so
`CodexTurnBoundaryMonitor` reads lifecycle records through a resumable cursor, and
`noteTurnStartedFromTranscript` admits a turn the
CLI opened for itself. That matters beyond the latch accident above: a goal-mode session whose
*first* turn came from a real prompt has `reportsTurnStarts` set, output is out of the decision
for good, and **every continuation turn after it would be invisible** — the general case, which
the byte fallback alone does not reach. The reader also **adopts** rather than restarts a turn
output opened half a second earlier, because it is the same turn and naming it is what lets the
interruption reader match it by id.

This reverses one line of [Seeding from the transcript](#after-a-reattach): there is now a reader
that says a turn is open, because a runtime that opens its own turns produced the evidence for
one. It keeps the fallback contract the two ending readers keep and does not claim the runtime
declares starts, so the next such turn is read the same way.

**Adopting the rollout latches reporting.** The reader used to be unable to latch a session
that never reported, which left a hole exactly where the reader was most needed. An app restart
takes sessions back from the PTY host without restarting any CLI, so no `SessionStart` arrives
and `markRunning` has cleared every latch; the reader's first read was then refused, and until a
hook happened to fire the byte heuristic decided. Measured on 10 September 2026: 17 sessions
taken back at 13:19, and the idle Codex chats among them repainted their prompts faster than the
0.8-second quiet timer, so inference opened a turn on the first burst after the replay and their
rows spun over idle programs whose rollouts ended in `task_complete`. Codex writes a boundary for
every turn whether or not a hook reports it, so a validated rollout under observation is a report
source: `noteTranscriptBoundarySourceAdopted` latches, closes a plain inferred turn the same way
`SessionStart` does, keeps a granted continuation, and leaves the replay grace to end at its own
boundary. The read scheduled at adoption then either recovers a running turn as a declared one or
leaves the row idle. Claude reattaches keep the heuristic: Claude's transcript records no open
turn, and its idle screen writes nothing.

**A turn is ended by whatever kind of thing began it.** `turnWasDeclared` is that rule:
a turn a hook or the rollout declared arms no quiet timer, because an agent waiting on the model
is quiet and a declared ending is coming; a turn output inferred keeps the timer, because nothing
is coming and silence is the only ending it will get. Guessing an ending for a declared turn was
measured on the reported session before it latched: 18,724 inferred `working`/`idle` edges in ten
hours, up to 81 a minute, each one an attention episode and an authorization-specific row push to
every connected phone. The other direction — a declared turn with no timer whose `Stop` is lost —
is closed by `task_complete` through the same reader, which is otherwise inert because Codex
raises `Stop` about three milliseconds *before* it writes that record.

**Invalidating a timer does not revoke its queued actor task.** A quiet timer can fire and
enqueue its main-actor callback just before a hook or rollout declares the turn. Invalidating
the timer at that boundary cannot cancel the already-enqueued task. The callback must still own
the current quiet-timer generation and an inferred turn before it changes any state. A new
output burst replaces that generation too, so an old expiry cannot clear the replacement timer
or finish its work early. This is O(1) per timer replacement and expiry, with one generation per
tracker and no transcript scanning or additional timer. `SessionActivityQuietTimerTests` fires
the production timer before declaring a turn or replacing it, then drains its queued callback;
the current inferred timer alone may publish completion or raise attention.

That reader cannot depend on another terminal repaint. Measured on 5 September 2026 in session
`TAPPING`: the rollout appended `task_complete` and the matching durable turn checkpoint reached
`complete` at 04:59:41, but the row still showed `working` when reopened twenty-one minutes later.
The final repaint had already crossed the PTY, so the output-triggered scan that was meant to
recover a lost relay was never scheduled again. A running Codex terminal therefore owns one
FSEvents observer for its validated rollout. It filters sibling files on a utility queue and asks
the process-owned, single-flight reader only after that exact rollout changes. There is no
polling and no session-tree walk in the callback; one live process costs one dormant kernel
subscription. Initial hydration walks history in 64 KiB worker passes without publishing stale
intermediate boundaries; subsequent work is O(appended bytes). The observer is armed before an
initial read, closing the registration race, and lives between turns because goal mode may write
its next `task_started` without a hook or user input. Process teardown releases it.

**A live boundary cannot expire behind tool output.** A tail-only scan could miss a goal start
once a large tool record displaced it, while the 0.5-second debounce could keep postponing the
read under continuous repaint. On 18 September a goal turn began at 23:04:50, then produced more
than 200 KiB before an observed worktree move restarted it at 23:05:20. The transcript had no
completed turn or completed `git worktree add`; the branch survived, the checkout did not.
Refresh now keeps its first deadline. The cursor preserves the newest boundary across bounded
passes, skips oversized unrelated records, waits for partial records' newlines, and resets on
file replacement or truncation. A provider finish still takes priority through the ordinary
tracker, and checkout following separately fences live-execution evidence even if activity is
stale. `CodexTurnBoundaryMonitorTests` covers cold hydration, oversized output, partial appends,
replacement and bounded scanning; its 100 MiB lane is opt-in through
`THREADING_CODEX_BOUNDARY_STRESS=1`.

**An ending followed by an automatic start is one published activity interval.** The protocol
still has a real gap: on the measured goal continuation, `Stop` arrived at 13:12:00.931 and the
next `task_started` at 13:12:01.177. Publishing that quarter-second as a completed off-screen turn
moved the remote summary `working → needsAttention → working`, which made the iPhone dashboard's
amber attention dot appear for one frame and also opened an attention episode nobody owed. Codex
terminal finishes therefore receive a one-second reconciliation grace. The tracker closes the
old turn's internal identity immediately, but keeps the published activity at `working`; a newer
rollout start cancels the finish without an edge, while expiry commits the ordinary visible/idle
or off-screen/unread result once. Output prompts a non-postponing rollout read during the grace,
so a continuation that keeps painting cannot defer its own evidence past the timer. This is
provider-boundary reconciliation, not UI debounce: other runtimes, interruptions, limit parks,
blocking asks and background-work pauses keep their existing timing.

**Run plans use the same observational boundary and never inspect terminal pixels.** When
lifecycle reporting is enabled, Claude's session-only settings add silent, tool-scoped reports
for `TodoWrite`, `TaskCreate`, and `TaskUpdate`; the account-shared Codex installer adds one
`update_plan` matcher beside its existing entries. `HookRunProgressReport` normalizes those
payloads and `TerminalRunProgressMonitor` folds them through `RunProgressReducer` off-main.
Provider JSONL is the catch-up path: a resumable byte cursor reads only structured tool-use/result
records, shares tool-call ids with the hook feed for idempotence, and survives the visible clear at
a turn boundary. A new process or replaced/truncated transcript resets the cursor. ANSI output,
the emulator grid, cursor positioning, and screenshots are deliberately not inputs.

Provider-owned checklist state is admitted once at that shared boundary. A complete snapshot may
contain at most 256 rows; titles retain at most 4,096 UTF-8 bytes and identifiers at most 1,024.
Incremental Claude state has the same row ceiling plus 512 unresolved update calls, while the
hook/transcript dedupe ledger admits 4,096 mutations per turn. These are safety contracts, not UI
pagination: Mac still exposes every admitted row through a reusable table and remote clients page
the same value in 64-row slices. An oversized or malformed snapshot withdraws the old plan
atomically, and incremental mutations cannot rebuild a plausible partial plan until a complete
snapshot or turn boundary recovers it. Exceeding the per-turn mutation ledger similarly withdraws
the plan and discards further mutations until the next explicit turn boundary.

The hook endpoint acknowledges before delivery and malformed reports are accepted then ignored;
an observational plan must never delay, fail, or speak into the provider's turn. The plan is
presentation state for the open turn, not a persisted Threading task list: the activity edge
clears it, and native transports continue to use their already-structured stream events.

**The brokering `PreToolUse` command is the one that answers for itself.** It is built by
`MCPDefaults.hookBrokerCommand`, which is the same POST with `|| printf '%s' '{…}'` after it: an
agent whose Threading has been quit is denied in words rather than left to the CLI's own headless
behaviour, which blocks the tool and tells the model nothing. The fallback goes **only** there.
Every lifecycle command still ends in `>/dev/null 2>&1 || true` and is byte-identical to what it
was before the fallback existed, because their silence is three separate contracts: Claude feeds
a `UserPromptSubmit` hook's stdout back as context, reads a non-zero `Stop` as a reason to keep
going, and reads a `PreToolUse` hook's exit status as a decision. A frozen-text test holds them
there. The deny payload itself is `PermissionDecision.deny(reason:)`'s own `hookResponse`, so the
answer an absent app gives cannot drift from the one a running app sends; see
[`native-conversations.md`](native-conversations.md) for the second layer, the app that is
present but has no window.

Reporting is on by default to preserve the richer terminal state, but it is observational and
optional. Off with no Remote Control override means no Claude settings file at all; off with an
override writes that key without a `hooks` dictionary. Native Claude still writes `PreToolUse`
because its headless process has no CLI approval prompt, but does not write lifecycle hooks. The
native structured stream remains the source of turn and child state either way.

The child pair does not drive `SessionActivityTracker`; it feeds the provider-neutral
`SubagentSessionState`. Start supplies the child id/type, and Stop supplies its transcript path
and last assistant message. Claude native deliberately ignores these hook child ids because its
structured stream uses the spawning Agent tool-use id as the stable UI identity; mixing the two
would create duplicate children. Claude terminal uses the hooks. Codex uses its child thread id
in both app-server and hooks, so the hook can enrich either surface without a second row.

**Not every subagent hook is about a subagent.** Claude reports the *root* agent's own turn
through `SubagentStop` as well: the root's `agent_id`, an **empty** `agent_type`, an
`agent_transcript_path` under `<session>/subagents/` that the CLI never writes, and the parent's
own `last_assistant_message`. Threading accepted them, so the navigator filled with rows that
opened onto nothing and could not be dismissed — nothing retracts a discovered child. Measured
across five sessions' persisted navigators: 17 of 20 recorded children had this shape, every one
of them with no transcript on disk and the parent's own prompt or turn summary as its message,
while all three real children named their type (`Explore`, `Plan`) and had their transcripts.

`HookLifecycleReport.describesChildAgent` is the admission rule: a named `agent_type` is a child;
an unnamed one is admitted only when the reported transcript exists, and an already-tracked id is
always admitted so a child accepted at Start still receives its Stop. This is the terminal
analogue of the rule `ClaudeSubagentEvent` already applies natively — "an explicit non-agent type
must never become a child row" — and it holds for Codex too, since the contract above has Start
supplying the type and Stop supplying a path that, for a real child, is on disk. A child that
satisfies neither is by definition one that cannot be opened.

Refusing them at the hook only stops new ones: a navigator keeps its rows across relaunches, so
`SubagentStateStore.load` applies the same rule to what is already on disk. Swept on read rather
than behind a version bump — the file's shape did not change, only which rows belong in it, and
the next save writes the result.

Three things shape it, and each was wrong first or would have been:

- **The lifecycle endpoint never blocks**, unlike the permission one. These hooks fire on the
  agent's own turn boundaries, so any pause is latency before the user's prompt is answered, and
  nothing reads the reply — `routeLifecycle` responds `.accepted` before it parses the body, and
  the hook runs with a 2-second timeout.
- **The hook must stay silent.** Claude feeds a `UserPromptSubmit` hook's stdout back to the
  model as context and reads a failing `Stop` hook as a reason to keep going, so a lifecycle
  report that leaked either would change the conversation it only observes. Hence
  `>/dev/null 2>&1 || true`, which is load-bearing rather than tidy.
- **Reporting latches** (`reportsOwnActivity`), and output then stops driving the state at all.
  The two signals disagree by design: a working agent is quiet while it waits on the model and
  noisy after its turn ends while the CLI redraws its footer. Falling back per-event would
  flicker between them. `markRunning` clears the latch, because the settings file is written per
  launch and can fail — a latched tracker with no reports coming would sit idle forever.
- **`SessionStart` latches too.** It used to be the one report that did not, on the reasoning
  that a start announcement does not claim turn boundaries will be declared. But both providers
  register their turn hooks in the same file as `SessionStart`, so its arrival proves theirs can
  arrive, and the idle-prompt `Notification` already latched on exactly those grounds. The
  exception was measured on 10 September 2026: a Codex chat resumed with no prompt repainted its
  idle input box and status line faster than the 0.8-second quiet timer, and nothing had latched
  because no turn had been reported since the resume. Off screen, the attention episode refused
  to reopen a turn from those repaints, so the row sat unread; the moment the chat was selected
  the episode re-armed, one burst opened an inferred turn, and the quiet timer never fired again.
  The row spun over a CLI sitting at its prompt for as long as the chat stayed selected, and every
  other resumed Codex chat did the same once looked at. A turn output inferred before the
  announcement is boot paint and is closed without flagging; a turn the rollout declared is kept;
  the launch grace is untouched, because a start announcement is neither input nor a turn.

**The turn and the question are separate facts, and collapsing them cost a whole run.** The
tracker used to hold one enum and let each report assign the state it thought followed, which
made `UserPromptSubmit` the *only* way back into `working`. But an agent asks for a permission
inside a turn it goes on to finish: `Notification` arrives mid-turn, the row goes to
`needsAttention`, the user answers — and nothing says `working` again until their next prompt.
Worse, the natural response to an attention dot is to open the session, and opening it cleared
the flag to `idle`, so the row went completely blank while the agent worked on. Found with three
sessions showing no indicator at all while still appending to their own transcripts; the sidebar
had been read as "the loader is broken", and the loader was fine.

So `SessionActivityTracker` now keeps `turnInFlight`, `awaitsUser` and `isDormant`, and `settle()`
is the single place that turns them into a `SessionActivity`. Three rules fall out of that:

- **`awaitingUser` and a bell raise the flag without touching the turn.** Where nothing reports,
  the bell still ends the inferred turn — it is the only boundary a shell has, and leaving the
  turn open would strand it `working` with no quiet timer left to stop it.
- **Being looked at lowers only a completed result's process-local waiting flag.** A session whose
  turn genuinely finished goes `idle` before its participant-specific unread receipt is projected
  onto the row. A question inside an open turn stays `awaitingUser`: showing a prompt is not the
  same fact as answering it.
- **Submitted terminal input returns an inferred question to its open turn.** Claude exposes no
  hook for a permission answer, so a committed line is the missing structured boundary. It is
  forwarded from both local and remote input and works while the Mac surface is off screen. A
  named ask tool is not inferred and ignores this boundary; its own close hook remains the owner.
  Terminal protocol replies and paste contents are kept out of the submitted-input edge.
- **Output may lower the flag, and may do nothing else.** Answering in place raises no hook at
  all, so a fresh burst inside a flagged turn is the only evidence the agent resumed. It is
  admitted on screen only — off screen the flag is the one thing saying the session is waiting,
  and nobody answers a prompt they are not looking at. It can never start or end a turn, which
  is what keeps the latch's guarantee intact.

**The same split is what lets the sidebar say *which* kind of attention a session wants.** The
flag raised inside an open turn is `awaitingUser` — a turn stopped dead — and the same flag with
the turn closed is `needsAttention`, a turn nobody has read. They cost the user different things,
and with ten sessions in the list only one of them is worth interrupting yourself for. The
distinction is free: it is the pair of facts `settle()` already holds. It also disambiguates a
report that used to be unreadable — Claude raises `Notification` both for a permission prompt and
once its prompt has sat idle a while, and the turn is what tells those apart. (The turn tells them
apart as *marks*. What tells them apart as *evidence* is the payload's `notification_type`, which
is a later fix — see "A pause the next notice quietly undid".)

### The trail a state change leaves

**A row can say a session wants you, and nothing anywhere could say why.** `needsAttention` has
three ways in — a turn that ended off screen, the runtime's own idle-prompt notice, a bell — set
in three different places, and from outside they are the same dot. Asked in August 2026 why a mark
had appeared on a session the user was looking straight at, the honest answer was a list of
candidates: the hooks are silent by design, `HookLifecycleRelay.deliver` records arrivals at
`debug` (not retained unless somebody turned the level on *first*), and a terminal session keeps
no execution-audit ledger. The state was derivable; the cause was gone.

So `settle()` takes a `SessionActivityCause` — named for the **input**, never the outcome — and
writes one `ThreadingLogger.session` line per change under `codes.threading:session`:

```
Activity idle -> needsAttention cause=turnFinished session=<uuid> visible=false turn=false
awaits=true asks=0 park=none paused=none reports=true unattended=false
```

Which is read back with, for a mark that appeared within the last half hour:

```bash
log show --predicate 'subsystem == "codes.threading" AND category == "session"' \
  --last 30m --info --style compact | grep Activity
```

Four decisions inside that, each of which was the alternative first:

- **`info`, not `debug`.** The question is always asked in the past tense. A level that has to be
  enabled before the thing it would have explained is a level that explains nothing, which is
  exactly what the existing per-hook `debug` line does today. Per-hook detail is still there for
  anyone streaming: `log stream --level debug --predicate 'subsystem == "codes.threading"'`.
  **`info` does not survive the question either, and the recipe above is a live tool rather
  than a post-mortem one.** macOS keeps `.debug` *and* `.info` in a memory ring buffer that is
  evicted within minutes; only `.error`/`.fault` reach disk, which `EventLog`'s own header has
  recorded since July 2026. Measured on 25 August 2026, asked why a banner had appeared ninety
  seconds earlier: `log show --info --predicate 'subsystem == "codes.threading" AND category ==
  "session"'` returned **nothing** from the running app for that minute, while a test host's
  lines from the same subsystem — written seconds before the query — came back intact. The ring
  had already dropped the answer. So the trail above is what to `log stream` while a bug
  reproduces, and [the alert journal](#the-alert-journal) is what to read afterwards.
- **Every fact the branch reads, not the two that moved.** `turnFinished` with `visible=false` is
  an unread mark; the identical cause with `visible=true` is a session going quietly idle. One
  input, two outcomes, and only the facts beside it tell them apart.
- **A reported cause that changes nothing is still a line** (`Activity held at …`). "The mark was
  already up when the second notice arrived" is what a row stuck flagged looks like from in here.
  Inferred causes are excluded: a session with no hooks settles on every burst of output, and the
  turn boundaries would drown in it.
- **The session id is on every line**, because a window holds dozens of trackers reporting the
  same six states. `unowned` marks a fixture, which legitimately has no session.

The cause is also kept as a value (`lastCause`), so `SessionActivityTrailTests` asserts the rule
rather than scraping `log show` — including the pair that motivated all of it: the same
`turnFinished` landing on `needsAttention` off screen and `idle` on screen, and
`awaitingUserReported` as the one cause that flags a session the user is watching.

Three consequences worth knowing before changing any of it:

- **The marks are ranked by what they cost, not by novelty.** Blocked is a filled dot in the
  warning role; unread is a hollow accent ring. Filled-versus-hollow carries the meaning on its
  own, so it survives Differentiate Without Colour — checked by rendering both and comparing the
  ink at the centre, since a colour-only distinction passes every assertion you would think to
  write about it.
- **`GitTurnBaselineStore` had to learn the difference.** It captures the Last Turn baseline on
  the edge into `working`, and answering a question mid-turn is now such an edge — re-baselining
  there would silently drop everything the turn had already changed. It skips the edge out of
  `awaitingUser`, which is the one that is a resumption rather than a start.
- **Extensions still see one state.** `ExtensionSessionActivity` is a published vocabulary an
  installed extension already switches on, so both map to `needs-attention` rather than handing
  every extension a value it has no branch for.

**A runtime's own "I am waiting" is late, vague and losable — so the tools that ask are named
instead.** The split above says a question inside an open turn is `awaitingUser`, and for a whole
release the sidebar still spun a loader at sessions that had stopped dead on a question. Three
things had to be true at once, and they were:

- **`Stop` never fires.** `AskUserQuestion` is a tool call *inside* the turn, so the turn really
  is open, and `settle()` reporting `working` was correct about the only fact it held.
- **The output heuristic is off.** The session latched `reportsOwnActivity` on its first hook, by
  design — so twenty seconds of a silent PTY no longer end anything.
- **The one signal left arrives late, if at all.** Claude reports a question through
  `Notification`, and in CLI 2.1.222 that notice is fired on a 6-second poll gated on
  `Date.now() - lastUserActivity >= 6000` — the *keyboard*, not the agent. Reading the question
  or arrowing through its options resets the clock, so the report a user is most likely to be in
  front of is the one that never comes. The bell would not have covered it either: Threading sets
  `TERM_PROGRAM=Threading`, which resolves Claude's notification channel to `no_method_available`,
  so nothing rings.

Measured by driving a real 2.1.222 through a PTY with every hook logging its payload. A question
left open produced **one** hook — `PreToolUse`, `AskUserQuestion`, at the moment it was called —
then nothing for as long as it stood, with `Notification` arriving late and typed
`permission_prompt`. Answering produced `PostToolUse` carrying the *same* `tool_use_id` as the
`PreToolUse`, and only then `Stop`. Both halves of the fix below are that trace.

And even when the notice did arrive, Threading once lowered it merely because the session was
*looked at*. That made presentation pretend to be an answer and, on a restored terminal, also
opened the gate through which later TUI paint became a false turn. `Notification` cannot say what
it is waiting for, so a generic prompt now lowers only on a submitted terminal answer or on the
existing on-screen output-resumed fallback. The box being drawn is neither. Arrow-key editing is
not a submission either.

So a second, narrower fact was added rather than weakening the first. `TurnBlockingTools` names
the tools whose *result is the user's answer* — `AskUserQuestion` and `ExitPlanMode` for Claude —
and `blockingAskOpened`/`blockingAskClosed` report the call itself through `PreToolUse` and
`PostToolUse`. That fact is exact, so it obeys neither of the guesses: `openAsks` is settled ahead
of `awaitsUser` and is cleared only by the call ending. Four things about it are load-bearing:

- **It is observational, on the hook a broker also uses.** A terminal session raises the CLI's own
  permission prompt, and this must not become a second one — so the entry is scoped by a
  `matcher` to the asking tools, points at the lifecycle endpoint (which answers `.accepted`
  before it parses), and ends in `>/dev/null 2>&1 || true`. Claude reads a `PreToolUse` hook's
  exit status as a permission decision; the `|| true` is what keeps this one silent. A native
  session brokers on the same key, so `appendHooks` **accumulates** entries per hook name — the
  assignment it replaced would have dropped one of the two. Both surfaces register the pair, like
  every other lifecycle hook: `applyLifecycle`'s tracker guard stays the single place that decides
  who consumes a report, and a rendered conversation — which reads the tool out of its own stream
  and has no tracker — drops these exactly as it already drops `Stop`.
- **`PostToolUseFailure` is registered beside `PostToolUse`.** Escape is reported as an interrupt
  and fires nothing else; a session listening only for the answer would keep the blocked mark for
  the rest of the turn while the agent worked on. The two hooks carry the same `tool_use_id` as
  the `PreToolUse` that opened the ask, which is what closes an ask with its own call rather than
  with the next tool of the same name.
- **The turn boundaries still outrank it.** `Stop` and the next `UserPromptSubmit` clear
  `openAsks`, so a lost close ends with its turn instead of stranding the mark. Duplicate and
  orphaned reports converge because it is a set: inserting twice is one entry, removing something
  absent is nothing.
- **A runtime that names no asking tool installs no hook.** `HookRegistration.matched` returns
  `.unsupported` for an empty tool list rather than writing an unmatched entry — one would report
  every `Read` and every `Bash` as a turn stopped on the user. Codex 0.144.6, Grok and OpenCode
  name none today: each approves a *command* mid-work, which is the other kind of ask. Adding one
  is a line in `TurnBlockingTools` and its hook names in `codexRegistration`; nothing downstream
  needs to learn about it.

**A `Stop` is the end of a turn, not the end of the session — and the agent says which.** An
agent that backgrounds a test run ends its turn at once ("queued; will report when it lands"),
and the CLI wakes it a minute later by submitting the task's completion as a prompt of its own.
Read as a finish, that `Stop` posted *Finished its turn* and dropped a completed mark on a
session that then went on talking. Found in one transcript three times in six minutes — 11:07,
11:09 and 11:12, each about 45 seconds ahead of the wake that followed it.

The fact was already in the payload. Claude's `Stop` carries `background_tasks`, and the CLI's
own description of the field is the reason it is read: it exists so a hook can tell *"session is
done"* from *"session is paused waiting for background work to wake it"*. It lists shells,
detached children, MCP monitors and workflows whose status is `running` or `pending`, and is an
empty array when there are none — measured against 2.1.220 by ending a turn on top of a
`sleep 45`. Codex 0.144.6 sends no such key, so its sessions read zero and behave as they did.

**The same lesson, one key further over: every payload also carries `cwd`.** Claude builds each
one as `session_id` / `transcript_path` / `cwd`, and Threading read the neighbouring keys for a
long time while stepping over it. Codex 0.151.0 sends it too, captured through Threading's own
installed hook on `sessionStarted`, `turnStarted` and `turnFinished`. It is the cheapest answer
when the provider updates it. MARBLES showed the remaining case: the reported/root cwd stayed in
the launch checkout while temporary tool descendants ran beneath `cd` in another worktree. A
coalesced descendant-process sample now complements the payload without parsing shell text. What
is done with either source belongs to
[sessions.md](sessions.md#where-a-chat-runs-is-not-where-its-agent-is); what belongs here is that
it arrives on **every** event, that it is therefore on the highest-frequency callback in the app
carrying a path, and that its consumer must do no work at all for an unchanged value.

`pausedOnOwnWork` is therefore a **fourth fact rather than a longer turn**, and the distinction
is the one the split above already paid for: the turn is what a `Notification` is read against,
so borrowing it here would make Claude's idle-prompt notice — which holds nothing up — arrive
looking like a blocked turn. Two rules follow:

- **It keeps the continuation open without opening a turn.** `settle()` reports
  `readyWithBackgroundWork`: the composer is usable, the spinner stops, and a smaller static
  accent dot distinguishes autonomous background work from the larger final-result mark.
- **It suppresses the unread mark too, not just the notification.** A turn ended on top of its
  own running work has said nothing for the user to read, so `noteTurnFinished` leaves
  `awaitsUser` down even off screen.

**A pause the next notice quietly undid.** Keeping the flag down at the boundary is only half of
it, because sixty seconds later the CLI raises one itself: `messageIdleNotifThresholdMs` is
60 000 in 2.1.238, and when it expires Claude fires `Notification` saying *"Claude is waiting for
your input"*. `noteAwaitingUser` raised `awaitsUser` for it, `settle()` ranks `awaitsUser` above
`pausedOnOwnWork`, and the row therefore fell out of `working` into `needsAttention` for a session
nobody was asking anything of. Reported as *"it showed no activity for 1–2 minutes, even if it had
subagents working"*, and caught twice in one morning on the same session, whose child ran for
eighteen minutes:

```
08:26:45 Activity working -> needsAttention cause=awaitingUserReported … turn=false paused=true
08:27:54 Activity needsAttention -> working cause=seen                 … turn=false paused=true
```

`paused=true` on both edges is the whole defect: the app was holding the fact that knew better and
let a notice that names no question outrank it. Opening the session was the only thing that
cleared it — which is what made it look like a rendering fault rather than a state one — and it
dropped again on the next quiet stretch. Off screen the same edge also spent an attention episode,
so the session that had handed back nothing got an unread mark and a notification for it.

**`settle()`'s ranking is not the bug and is not what changed.** A genuine question *should*
outrank a pause: an agent stopped on a permission prompt is blocked whatever else it left running,
and reordering the branches would bury a real ask behind a subagent. The wrong step is upstream of
it — raising `awaitsUser` for a notice that never claimed anyone was being asked — so that is
where the fix goes.

**The fix reads the notice's type, and it refuses a notice only where refusing it cannot lose
anything.** Two narrowings, both the same instinct:

- **`idle_prompt` only, not every notice.** The payload has carried `notification_type` all along
  — the 2.1.222 trace above recorded a `permission_prompt` in it — and nothing here read the
  field, so an idle prompt and a permission prompt were the same fact to Threading.
  `HookNotificationKind` recognises exactly `idle_prompt`; everything else, **including a payload
  that names no type and a type a later CLI invents, is `.unspecified` and still flags**. The
  asymmetry is the one `BackgroundWorkKind` already makes: a spurious mark is noise, while a
  swallowed permission prompt is a session waiting for an answer nobody knows it wants — and a
  terminal session has no other signal for one, since `blockingAskOpened` is scoped to the tools
  that ask outright and a `Bash` approval is not among them.
- **Any explicitly reported continuation, delegated or standing.** The tracker keeps the pause's
  *kind* (`TurnPause`) rather than a boolean, read straight off the same payload. Their lifetimes
  differ, but neither makes an idle prompt evidence that the user is needed. Permission and
  unknown notices still fail closed and flag the session.

So suppression is opt-in twice over, and a build that stopped recognising the field would behave
exactly as every build did before it. The pause reason is on the trail line too — `paused=none` /
`delegated` / `standing` where it used to be a boolean — because the boolean could not say which
kind, and the rule above turns on exactly that.

**A refused notice still leaves a line.** `noteAwaitingUser` settles either way, so the trail
carries `cause=awaitingUserReported` with the state held where it was — because *"why did no mark
appear"* is asked in the past tense exactly as often as its opposite, and a hook that arrives,
changes nothing and is invisible afterwards is the shape this whole trail exists to stop. The
unattended grace's refusals are now on the record for the same reason.

`SessionActivityTracker.honoursAwaitingUserNotice` is that rule, and it is **one rule with two
readers**: the tracker asks it before raising the flag, and `AgentRuntime` asks it before
recording the notice as a reason to wake a snoozed session. A notice must not be too weak for the
sidebar and loud enough to end a snooze at the same time. Folding the unattended grace into the
same predicate keeps a restored session's idle prompt out of Snooze as well, which is what
`SessionSnoozeCenter.record` already says it is for: a *new* edge, not old state a relaunch
happened to re-read.

The bell is not a second way in for Claude here, and deliberately stays untyped: Threading sets
`TERM_PROGRAM=Threading`, which resolves Claude's notification channel to `no_method_available`,
so nothing rings. `recordBell` therefore keeps flagging whatever the pause says — an unattributed
BEL from some other program on the PTY is exactly the notice that should stay loud.

**A shell does not become standing work just because another turn passed.**
`BackgroundWorkLedger` reads the task kind before considering its age:

- **Shells, subagents and workflows keep the outcome pending while reported in flight.**
  A watch message, a progress question or another task's result can wake the parent while the
  original task still runs. None is evidence that the outstanding result stopped mattering.
- **Other standing work pauses only when it is new.** Monitors, teammates and unknown kinds
  keep the existing carry-over rule. Their ids are replaced at each boundary and forgotten
  with the process, so removed tasks do not accumulate in the ledger.

The earlier rule treated shells as standing work: only the first `Stop` with a new shell
paused, and every later one with the same id could notify. Measured on 12 September 2026 in
SHIPYARD: a background full-suite run started at 07:49:59; session-watch expirations resumed
Claude at 08:04:50 and 08:06:08. Both replies checked the still-running tests and yielded,
yet their `Stop` events at 08:05:02 and 08:07:27 posted unread completion alerts. The last
screen explicitly showed one shell still running. Task age had been mistaken for completion.

`BackgroundWorkKind.shell` reads both `shell` from the hook and `local_bash` from the stream.
It stays separate from `.delegated`, which names actual agent/workflow delegation in runtime
projections and diagnostics. Both kinds hold completion at every boundary. Neither command
names nor assistant prose decide whether work has finished.

Claude reports a test run and a long-lived development server as the same shell kind. Without
an explicit provider fact distinguishing an intentionally parked server, both keep completion
pending until they disappear from the reported in-flight list and the resulting turn finishes.
This is deliberate: another reply cannot safely prove that a shell's result is irrelevant.
Monitors still have their own reported kind and retain their standing-work behavior.

**"Pending" is for marks and notifications, not for things that cannot wait for ever.** Holding
completion open indefinitely is the right answer for a working mark and a completion alert, and the
wrong one for anything armed to be *spent* at the turn's end. `SessionArchiveScheduler` was the
first caller to find that out: a self-archive is announced to the user in the agent's own reply —
"will be archived when this turn ends" — and gating it on `hasPendingOutcome` meant a turn ending
with one running shell left the request armed until `requestExpiry` dropped it half an hour later,
so the archive never happened. `SessionRuntimeSnapshot.awaitsConversationOutcome` is the narrower
question such a caller asks: an open turn or *delegated* work, which reports back into this
conversation and which the user is therefore waiting to read. A standing shell is excluded, because
it is allowed never to end. `hasPendingOutcome` remains the answer to "is this session busy".

Both surfaces share this ledger and the same task identities: `background_tasks[].id`/`type`
on hooks and `tasks[].task_id`/`task_type` on the stream. Classification adds O(1) work per task
to the existing per-boundary list handling (normally 0–4 tasks); it introduces no transcript,
process or session scan. A 1,000-boundary regression keeps the same shell pending without
retaining turn history. Shipping-service coverage exercises parsed reports through the runtime,
Mac alert observer and remote push sender, then verifies exactly one completion after the result.

The native surface has the same bug and a better signal: the stream sends
`system` / `background_tasks_changed` carrying the whole in-flight list on every change, so
`ConversationViewController` holds a level rather than reconstructing one. It is recorded and
deliberately **not** announced — work can only be backgrounded from inside a turn, so the rise
never changes the activity, and the fall lands in the gap between a task finishing and the CLI
waking the agent, where announcing it would post *Finished its turn* microseconds before the
turn resumed. `noteTurnBoundary()` reads the level, and it is called on the status *edge* only:
a status restated without one — a re-init, a model change — is not a boundary and must not
spend the ledger's judgement on a turn that never ended.

`--settings` **layers rather than replaces** (measured: with one `SessionStart` in the file, two
`SessionStart` hooks fire — ours and the user's own), so this does not disable whatever the user
already has wired into their agents.

**The activity states also feed the composer's ambient beam.** `AgentWorkloadMonitor`
(started from the real app startup like the alert center below) recomputes one aggregate on
every `SessionActivityDidChange` — how many sessions are in `.working`, and whether any of
them runs at the top of its provider's announced reasoning ladder — and posts
`AgentWorkloadDidChange` only on a real change. `.working` alone counts: a session waiting on
the user is not work in progress, and counting it would hold the beam lit for exactly the
sessions where the user is the reason nothing is happening. The drawing side is
`AgentActivityBeamView`; see [`design-system.md`](design-system.md) and
[`dependencies.md`](dependencies.md).

The same monitor owns a theme-independent `AgentIntensity` envelope for presentations that need
more than the beam's stepped count. Its quiet floor is still exact workload — 30% for one
`.working` session and 10% for each additional session, bounded at full scale. Meaningful live
events then pulse into the headroom and decay exponentially: terminal sessions contribute only
output bursts already admitted by `SessionActivityTracker` (not launch paint, resize/pointer
repaint, echo below the working threshold, or a finished turn's redraw), while native sessions
contribute text/thinking deltas and semantic assistant/tool/plan/background edges. Replay and turn
receipts contribute nothing. Byte sizes are compressed logarithmically and no token count enters
the model: provider token reporting arrives too late, is not universal, and would make verbosity
look like compute power. A session must still be `.working` when its pulse arrives, and the
envelope clears immediately when the final worker settles. `AgentIntensityDidChange` publishes
that bounded presentation value alongside the exact count and top-effort fact.

**An unfinished turn may also hold one process-wide idle-sleep assertion.**
`ActiveTurnSleepInhibitor` is started with the other real-app activity consumers and follows
`SessionRuntimeSnapshot.hasPendingOutcome`: a permission inside a turn is unfinished, and a
background continuation can still be lost to sleep after its foreground turn closes. An agent
process alive at an ordinary prompt holds nothing. The General-page switch is off by default,
and changing it acquires or releases immediately.

The service keeps a set of in-flight session ids. One initial scan admits work that predates its
observer; each later `SessionRuntimeDidChange` updates one set entry, and the last completed
pending outcome releases the single `kIOPMAssertPreventUserIdleSystemSleep` assertion. This is deliberately
idle **system** sleep only: display sleep and forced sleep such as closing a MacBook lid remain
macOS's. `TerminalSessionDidEnd` clears a terminal that disappears without another activity edge.
`AgentRuntime.discard` also posts the common activity event after either renderer has left its
runtime map, so a discarded native conversation projects `.dormant` even though it has no
terminal-end callback. The quit path stops the service before tearing runtimes down.

The same runtime snapshot is also the safety input to idle process retention, but activity alone
is never enough to stop a process. `SessionProcessRetentionPolicy` additionally requires a ready,
resumable runtime with provider-reported turn boundaries, no turn or continuation, no
`awaitingUser` blocker, no pending input or checkout move, and no local or remote viewer. Thus a
quiet inferred terminal remains live, while durable unread completion and a settled usage-limit
state may become dormant. Runtime and visibility edges drive one aggregate deadline timer; the
policy never polls terminal output or treats a quiet interval as proof of completion.

**The activity states also feed macOS notifications** (`AttentionAlerts.swift`), and the
split above is what makes them worth having: `awaitingUser` posts with sound (a turn stopped
dead), `needsAttention` posts silently (unread), and the *visible* session finishing while the
app is inactive posts too — that case exists because the visible session settles to `idle`
precisely so it needs no in-app flag, and a native conversation reports `idle` off screen as
well. `AttentionAlertPolicy` is the pure judgement, tested as a matrix; `AttentionAlertCenter`
owns delivery. Three rules keep it honest: the `.finished` alert is gated on
the runtime snapshot's `reportsOwnTurns` (a shell's working→idle is a quiet timer expiring, and
notifying on each `ls` would bury the rest); banners are suppressed while the app is frontmost
(`willPresent` returns nothing — in-app, the sidebar mark and the permission card are the
cues); and every alert is withdrawn the moment it stops being true — the edge out of an
attention state, the session coming on screen (`setVisibleSession` →
`sessionWasViewed`), or the app coming back to the front over the visible session. Hygiene is
half the feature. `start()` runs only from the real app startup, which is what keeps
`UNUserNotificationCenter` and its permission prompt out of the test host.

A repeated alert is quieted for 30 minutes and no longer for ever. The announcement that makes a
repeat legible is otherwise cleared by one thing, looking at the session, so a question answered
on the phone or one the agent moved past by itself left the next alert on this Mac passive until
that chat was opened here. Two different events were sharing one rule: 1,158 repeats over 1–8
September 2026 had a median gap of one second and a maximum of an hour and 41 minutes. The first
is the burst the rule exists for; the second is news.

`AttentionAlertDeliveryLedger` owns what is on screen, what each session was last told, and a
claim for each post still waiting on the system's authorization answer. That answer arrives on
its own queue, so a post is not a delivery: every withdrawal invalidates the claims standing
against its session, and only a spent claim records anything. Before that, an alert the system
refused was still counted as delivered and still quieted the next real one, and a question asked
and answered a few milliseconds apart could remove the banner and then add it.

The input to that policy is the captured `SessionRuntimeDidChange` transition, through
`AttentionAlertRuntimeObserver`, never a later read of the owner's badge projection. The
`SessionActivityDidChange` presentation channel also fires when persistent unread receipts are
restored and cannot authorize a new banner. Deferred posts check that their runtime snapshot
still holds, so a prompt already answered does not get re-announced.

### The alert journal

**Putting a banner on somebody's screen was the one thing this app did unprompted with no
durable record that it had happened.** Asked on 25 August 2026 why a chat had pushed a
notification, the honest answer was a reconstruction: the unified log prints the *identifier*
of every add and removal but never the content, `AttentionAlerts.swift` recorded nothing in
`EventLog`, and the activity trail one layer down had already been evicted from the ring (see
above). The session could be named only by hashing — the log's `2D27-D1E9` is the first four
bytes of `SHA1(sessionID.uuidString.uppercased())`, because the request identifier *is* the
session id — and the cause could not be named at all.

So `AttentionAlertCenter` journals under `EventLog`'s `session` category, four records:

| Record | What it settles |
|---|---|
| `Attention alert posted` | `alert`, `cause` (the tracker's own `SessionActivityCause`), `appActive`, `sounds`, `repeat`, `sinceLast`, `presented` |
| `Attention alert withdrawn` | `reason` — `viewed` / `stateMoved` / `sessionEnded` / `preferenceOff` |
| `Attention alert suppressed` | `gate` — which of `masterSwitch` / `alertKind` / `muted` / `snoozed` refused it |
| `Attention alert not delivered` | macOS refused: the notification permission was denied, `answered` earlier or just now |

Three of those are answers nothing could give before. `cause` separates the three ways into a
flag that used to be the same dot. `gate` replaces a `Bool` — `wants(_:for:)` asked four
questions and returned one answer, so a session that had stopped alerting could not say which
switch had stopped it, and the curfew give-up in particular could be swallowed by a mute with
nothing anywhere saying so. And `not delivered` is the gate the app's own Settings can neither
show nor fix: before it, a denied permission meant every alert was built, counted as delivered
and dropped by the system in silence.

Nothing user-authored is on a line — enum tokens, booleans, counts and an opaque session id.
The session's *name* is on the banner and deliberately not in the journal, which is copied into
support reports. No test guard is needed: every entrance already checks `isStarted`, which the
app sets and a test never does.

### One interruption per episode, not one per edge

**A session that keeps re-deriving the same alert used to post a full banner every time.**
Recorded live on 25 August 2026 on a terminal session with no lifecycle hooks:

```
21:57:48.924  idle -> working           cause=output
21:57:50.636  working -> needsAttention cause=quiet
21:57:51.340  needsAttention -> working cause=output
21:57:52.160  working -> needsAttention cause=quiet
21:57:52.965  needsAttention -> working cause=output
21:57:52.973  working -> needsAttention cause=bell
21:57:53.007  needsAttention -> working cause=output
21:57:54.066  working -> needsAttention cause=quiet
```

Four identical banners in six seconds for one burst of output, because the quiet timer *is* the
turn boundary for a session that reports none of its own. A second session, parked at an idle
prompt and having produced no turn since the morning, did the same thing fifteen times across
one day about thirty-five minutes apart.

`AttentionAlertPolicy.presentation(of:lastAnnounced:)` is the rule, and it is one sentence:
**the user is interrupted once per session per episode, and the episode ends when they look at
it.** A repeat posts with `UNNotificationInterruptionLevel.passive` and no sound — quiet, never
dropped. Suppressing the post outright was the obvious alternative and is wrong: the withdrawal
on the way out took the previous banner with it, so "post nothing" would leave a session that
wants the user with nothing anywhere saying so.

Two things keep it from being a mute. `AttentionAlertCenter.announced` — what a session was
last *told*, as distinct from `delivered`, which is only what is on screen — is cleared by a
`viewed` withdrawal and by that alone, so looking at the session re-arms the next alert. And an
escalation is a different alert: `unread` becoming `blocked` interrupts, because a session
holding a turn up on a question has said something new. `curfew` is exempt outright — it is
posted once per curfew episode by a ladder that has already run out, and it is the only alert
that reports Threading trying something and failing.

The episode is also the compute boundary for hookless terminals. A live Codex TUI was measured
repainting an off-screen idle prompt after each 0.8-second quiet interval; 379 identical
working/quiet cycles in eleven minutes launched 2,415 Git processes, 399 checkpoint writes and
339 attachment scans even though the unread result had never been viewed. Once the first inferred
turn finishes off screen, later output bursts remain presentation inside that unread episode.
Viewing it, submitting a line, an authoritative turn start, or a new process re-arms inference.
This deliberately prefers one stable unread state over pretending that periodic paint proves a
second autonomous turn.

The window's expensive completion fan-out follows the typed foreground-turn edge. A per-session
`SessionRuntimeTransitionLedger` recognizes `endedTurn`; moving between presentation states,
reading `needsAttention` back to `idle`, or changing continuation kind launches no usage scan,
hydration, Git/branch read, naming pass, project statistics process or display-pane refresh.
Outcome consumers such as notifications, watches, scheduled sends, archive, Snooze, quit risk,
and idle-sleep use the separate `completedPendingOutcome` edge, so a `Stop` carrying background
work cannot claim the entire result is done.

**A banner carries the project's icon as an attachment** (`AttentionAlertIcon`), on the
trailing side — the leading slot is the app's and cannot be taken. That was measured, not
assumed (July 2026, macOS 26): the one sanctioned replacement is a communication
notification's sender avatar, and it dead-ends twice — the
`com.apple.developer.usernotifications.communication` entitlement is *restricted*, so AMFI
refuses to spawn a dev-signed build that requests it, and a signed probe app whose
`updating(from:)` rewrite posted without error still rendered the generic icon, because
Apple grants that capability to the iOS family only. Details in
[`permissions.md`](permissions.md). Two rules the attachment must keep: it attaches a *copy*,
because scheduling an attachment **moves** the file into the system's store and the original
is `ProjectIconStore`'s; and a failed copy drops the icon, never the banner — the icon is
decoration, not payload.

**Which of the three arrive is the user's, on four levels**, because the kinds are not equally
welcome — being blocked is work stopping, a turn ending in the background is the chatty one —
and one switch forces a choice between all of it and none of it. `notifiesOnAttention` stays
the master, an outer gate rather than a fallback: it is what people reach for meaning "silence,
all of it", so a per-session exception must not outlive it. Under it sit a toggle per
`AttentionAlert` (stored as the *disabled* set, so a kind added later needs no defaults
migration), the sound (separate from the banner it rides on — wanting to see that a turn is
blocked without being pinged is a real answer), and `notificationsMuted` on the session and its
project. Those two are `Bool?` for the reason the theme's are: **inherit has to be a state**, or
a session inside a muted project offers an Unmute that does nothing. `AttentionAlertScope`
resolves session → project → not muted; the row menus write `nil` where the answer already
matches the project, so the session keeps *following* it. The judgement stays split: the
policy reads the state edge, `AttentionAlertCenter.wants` reads the preferences, and an edge
whose alert is unwanted **withdraws** rather than doing nothing — the notification already on
screen described the old state either way. Muting is not a settings change, so the row menus
call `preferencesChanged()` themselves: `ProjectStore` knows nothing about notifications and
should not learn.

**Which sound it makes is a file name, and the name is resolved twice** (`SoundChoice.swift`).
`UNNotificationSound(named:)` does not take a path: it takes a file name that a *system* process
looks up later, in the app bundle and then `~/Library/Sounds`, `/Library/Sounds`,
`/System/Library/Sounds`. Three things follow, and all three were measured with a probe app on
macOS 26.5 rather than assumed:

- **A name that resolves nowhere posts the banner in silence.** There is no fallback of the
  system's own — the log says `Tone with identifier 'X' is neither in of the collections for
  system or iTunes tones` and nothing plays. So `SoundChoice.notificationSound()` checks the
  search paths itself and hands over `.default` when the file has gone. A stored choice whose
  file was deleted therefore degrades to the macOS tone rather than to nothing, and the picker
  shows `macOS Alert Sound` for it, because that is what will actually be heard.
- **A `/System/Library/Sounds` name works**, so the built-in choices ship no audio: the picker
  lists what the machine has, and a macOS release that adds or drops one changes the list with
  no code change. `SuggestedNotificationSounds` names five of them (Submarine, Glass, Purr,
  Ping, Tink) to put above the rest — short, mid-bright, unstartling — because a list of
  fourteen is a list nobody reads to the end of and several of the fourteen are novelty stings.
- **A file copied into `~/Library/Sounds` works too**, which is what Add a Sound does. That is
  macOS's folder, not Threading's: the copy also appears in System Settings' alert-sound list,
  an existing file of the same name is never overwritten (identical content is reused,
  different content takes `name 2`), and removing one is a Finder delete rather than an
  affordance this app has to own. The extension is checked against what `UNNotificationSound`
  documents (AIFF, WAV, CAF) *and* the bytes are opened with `NSSound`, because an extension is
  a claim — a mislabelled file would otherwise become a selectable sound that plays nothing.

**The terminal bell is a different sound with a different owner** (`TerminalBell.swift`), and
was not ours at all until now. `TerminalViewDelegate` ships a *protocol-extension* default —
`bell(source:) { NSSound.beep() }` — so a delegate that does not implement the method is not
choosing the system beep, it simply never had a say. `TerminalSession` now implements it, which
is the entire switch: the extension's version stops being called and `TerminalBell` answers.

It is deliberately **not** filed under the notification switches, and its card on the General
page is separate for the same reason: none of them apply. A notification is Threading noticing
something for you, so the master switch, the three kinds and a project's mute each get a say. A
bell is a program writing one byte down the PTY — muting a project does not gag its terminal,
and the bell rings whether or not the session needs anyone. Putting it in the Notifications card
would have made that card's copy false.

Four consequences worth knowing:

- **Both sounds are one `SoundChoice`, and Off is one of its values.** They were two enums:
  the bell had an Off case and the alert did not, because a "Play a sound" checkbox already
  said that for the alert. Once silence became a value the picker offers, the checkbox had
  nothing left to say and two types carried one idea, so the alert's picker gained Off and the
  checkbox retired (`SoundChoice.swift`). What still differs is what `system` *means* — the
  macOS notification tone for an alert, the system alert beep for a bell — which is the kind's
  business rather than the choice's. The stored form is `silent`, `system`, or `file:` and the
  name; the prefix keeps the two reserved words out of the file-name namespace for good, and
  the decode still reads both older dialects (the bell's bare name beside the same two words,
  the alert's bare name or nothing at all).
- **The cause comes first, then one ring.** Both halves of a bell leave the view through the same
  hook — `EmojiFixedTerminalView.bell` → `onBell` — and the order inside it is now *noticed, then
  heard*: `TerminalSession` asks its delegate (`terminalSessionDidReceiveBell`), which records the
  activity edge and answers with the `SoundEvent` that names **why** it rang, and then rings once
  with that cause. It used to ring first and tell the delegate afterwards, with `ring()` knowing
  neither the session nor the reason.
  Three properties are deliberate. The ring belongs to the session rather than to the delegate,
  so a conformer that implements nothing — `ProjectTerminalViewController`, `ShellDrawerViewController`,
  anything else holding a `TerminalSession` — still rings, at the bell kind's own level, exactly
  as loudly as before; nothing goes silent because somebody forgot a method. It rings **once**,
  in one place. And that place knows both the session and the cause, which is the seam the
  double-sound fix below is built on.
- **Silenced is not unnoticed.** The sound and the activity edge are still separate answers to
  one bell: `recordBell()` moves the state whatever the sound resolves to, so a bell set to Off
  still ends the inferred turn and still raises the session's hand in the sidebar.
- **A bell in a background session used to make two sounds**, and the suppress seam is now real
  — pointing the opposite way from how it was drafted. A bell that is actually *heard* leaves a
  note (`AudibleBellRegister`, one `SessionID → Date` map, pruned on touch), written inside
  `TerminalBell`'s play step; `AttentionAlertCenter.stateAlertSound` reads it and posts the
  banner with **no sound** when a bell spoke for that session inside the window
  (`TerminalBellDefaults.audibleBellWindow`, 0.5 s — 2.5× the bell's own limiter, so it covers
  a stalled main-actor turn without reaching a genuinely later alert). The banner, the icon,
  the sidebar's hand and the Notification Center entry are untouched.
  It reports this way round because of *when* each half decides. The draft assumed the alert
  center could report a sounding delivery for the bell to hold against, and it cannot: the ring
  is synchronous inside `onBell`, while the alert's decision is a main-actor turn later — the
  center observes the activity edge through a `Task`, and its `post` reads the project icon off
  disk, which must not land on the PTY's byte path. A guard at the ring would therefore never
  see its own edge's registration and would only swallow the *next* bell.
  The error direction is also better this way. Every uncertainty leaves the **alert** sounding —
  no note, an expired one, a bell the gate held, one the limiter rejected, one resolved to
  `silent`, one from a standalone terminal, which has no alert to collide with anyway. Nothing
  in the seam can quiet a bell, so the failure the finding feared — a bell going missing for
  reasons the user cannot see — is structurally impossible; the worst case is the pair itself.
  `postRequestedUpdate` deliberately does not ask: an update the user told an agent to send is
  not an echo of a bell.

**Why a bell rang is a reading of state that already existed.** `recordBell` returns one of four
`SoundEvent` cases, classified in fixed precedence — `launch → agentVisible → otherProgram →
agentAsking` — from the same three facts its one assignment was already made of. The causes
overlap (another program can ring in a visible session, or during a boot), so the order is the
contract: visibility outranks attribution because the sound's job is telling you what you cannot
see. `bell.otherProgram` is the only heuristic, and it costs a *fresh*
`ProcessUtility.foregroundProcessGroup(ofPTY:shellPid:)` — never the once-a-second reading that
names a terminal, which can be a full second stale — so it is asked only when the resolution
chain holds an entry for that event specifically (`SoundResolution.attributesOtherPrograms`).
Without one it would resolve to the same sound as `bell.agentAsking` and buy a distinction nobody
could hear.

**Which sound any of it makes is `SoundResolution`,** a pure chain shared by the bell and the
alerts, three scopes narrowest first and three levels inside each:
`scope[event] → scope[kind] → scope[all] → next scope out → a per-event built-in table`. The
scopes are the chat's record, then its project's, then the app — a standalone terminal reads
`terminal → project → app` instead — with `AgentSession`, `Project` and `ProjectTerminal` each
carrying one optional `soundOverrides: [String: String]?` (keys: `SoundEvent` raw values plus
the reserved `all`/`bell`/`alert`; values: `SoundChoice` stored strings). The map stays raw at
the storage boundary and every writer read-modify-writes it whole, so a key written by a later
build survives being read and written here; absent — the common case — a record contributes no
scope at all. The app scope is the two existing pickers at the kind level and an unseeded
`soundEventChoices` map beneath them; it deliberately has **no `all`**, because the pickers are
its outermost say. The table at the bottom **is** the pre-scoping behaviour written down: every
bell is the system alert beep, `alert.blocked` and `alert.requestedUpdate` are the macOS tone,
and `alert.unread`, `alert.finished` and `alert.scheduledMessage` are silent. Those three are
*opt-in*: an entry broader than the event applies to them only when it is `silent`, so a broad
stroke can quiet an event that has never sounded but can never voice one. Only an entry naming
the event does that. The limiter is consulted **before** any of it — a rejected bell walks no
chain and `stat`s no file, which a storm used to pay for per byte.

**Which record a bell belongs to is `SoundOwner`,** read off `TerminalInstanceIdentity` at the
one ring site: agent sessions and their shells resolve as the session, a standalone terminal as
its terminal record, an ephemeral surface as nothing — and nothing goes silent for lacking a
record, it just resolves at the app scope the way every bell once did. A terminal resolves
through its **`homeProject`**, not the cwd-derived project the theme menus use: `displayProject`
runs `GitInfo.worktreeIdentity`, a child process, and a bell arrives as fast as a program can
write a byte. The submenu reads the same scope, so what it says is what rings.

**The writers store nil where the value matches what would have been inherited** — the mute
item's rule, applied at every scope — so a chat keeps *following* its project, and a later
change there still reaches it. The one-click *Sounds* submenu (beside Theme on all three row
kinds, `ProjectSidebarSoundMenu.swift`) writes only `scope[all]`; its *Inherit* item names the
inherited answer through `SoundResolution.uniformAnswer` **only when every voiced event agrees**
(opt-in events abstain), goes plain when they differ — the ordinary state right after migration,
since the app's bell and alert tones differ — and label and writer read the same function, so
they cannot disagree. Its *Customize… / Customize (N Events)…* item is a door to the sheet and
never clears anything: a menu item that silently discards configured choices is a trap, so
clearing lives on the sheet's *Reset All*, a surface that shows what is being reset.

**The Customize sheet is one sheet at every scope** (`SoundCustomizeViewController`), because
the difference between scopes is answered by `SoundScope` — the storage seam that knows a
record keeps its whole say in one map while the app's is spread across two preferences and the
event map. Each row's *Inherit* parenthetical is `SoundResolution.inherited(_:at:beyond:)`:
resolution with only that row's own entry removed, everything else standing, which is also the
exact expression its writer compares against. At the app scope the word is **Default**, the
theme scope's word for the same position, and the two kind rows are literally the page pickers'
storage. *Reset All* drops a record's **whole map, unknown keys included** — a scope with
nothing left to say must be indistinguishable from one that never said anything, and a later
build's key left behind would keep answering in the chain something the sheet did not show.
Settings' **Custom sounds** section is the audit: a live scan of the store (no cache, capped
before any view is built), one row per scope carrying an override, each a *Reset* and a door to
its sheet. Project and standalone-terminal rows name a non-inherited sound in their tooltip. A
session row keeps no tooltip by design, so its hover card names the override beside the branch
configuration. Absent overrides add no line.

**The global silence gate is a gate, not a scope** (`AppSettings.silencesAllSounds`): it writes
to no override map, so releasing it gives every scope back the answer it already had. The bell
checks it **ahead of the limiter** — a silenced storm costs one Boolean per `BEL` and must not
consume the window, or the first bell after the gate opens would be the one swallowed — while
the alert paths inherit it from one seam, the `@MainActor` conveniences over the pure chain
(the chain itself stays gate-free). Banners still post, the sidebar still raises its hand.
Auditions bypass it deliberately: a sound picked in a list is an explicit ask to hear it, and a
picker that played nothing would read as broken. Three surfaces write the one Boolean — the
speaker at the sidebar footer's trailing edge (audible speaker while open; slashed speaker plus
the selected surface while silenced), the mirrored Settings row, and Threading ▸ Silence Sounds
(⇧⌘S, `AppCommand.Group.system`, which Recovery Mode allows wholesale) — and all three follow
`AppSettingsDidChange` rather than each other. macOS Focus cannot do this job: it silences
notification sounds but not the bell, which the app plays itself through `NSSound`.

**The gate reaches a third sound** (`SystemAlert.swift`). Beside the bell and the alert, the app
beeps when it cannot do what it was just asked to do: a menu item with no folder behind it, a back
step with nothing behind it, a Quick Look that will not open, a tab that cannot be selected. That
beep was written out longhand at fifty-eight call sites, so the gate — which reaches
`SoundResolution` and `TerminalBell` — silenced two of the app's three sounds and left the most
frequent one audible. It is the one shape of bug a silence switch does not survive: the user asks
for quiet, hears a beep, and concludes the setting is broken. `SystemAlert.refuse()` is now the
single way to make it, and it asks `SoundResolution.isSilenced` rather than reading the setting,
so there is one seam and not two.

It is a **gate and not a choice**: no `SoundEvent` case, no scope chain, no picker row. This is the
platform's refusal tone rather than a sound anybody selected, and the only question worth asking of
it is whether the app may be heard at all. Nothing visual is implied either — a refusal the user
has to understand still needs words where they are looking, and this is only the sound that goes
with them. `scripts/check_architecture_boundaries.sh` fails the build on a bare `NSSound.beep()`
anywhere outside `SystemAlert` and `SoundPlayer`, because fifty-eight call sites is what a rule
with nothing enforcing it looks like after a year.

**An automated run makes none of it** (`AutomatedRun.swift`), refusal and bell alike. The two lanes are two
processes and need two answers. `scripts/test.sh fast` and `all` host the test bundle *inside* the
shipping app on the developer's own machine, which `StateManager.isHostedTest` already names — and
a test drives exactly the branches this sound lives on, since a fixture has no window, no folder
and no browser, so every refusal was audible in the room from a process with nothing on screen to
account for it. `scripts/test.sh ui` loads no test class into the app at all; what it leaves is the
disposable Cocoa home the runner builds, so the scenario marker `UIScenarioBootstrap` already fails
closed without is the honest signal there. `TerminalBell.ring` reads the same value beside the
user's gate, so a fixture writing `BEL` down a PTY is held for the identical reason. Both answers
stay out of `SoundResolution.isSilenced` deliberately: the sidebar's speaker and the Settings row draw the
*user's* answer, and a scenario screenshotting a silenced app would be photographing a state
nobody is in. The exemption is the beep, not the judgement — `AttentionAlertCenter` and
`ScheduledMessageNotifier` already refuse to post under test for the same reason.


The stored preference is `attentionAlertSound`, unseeded: an absent key is the macOS tone, which
is a real answer rather than a missing one. `AttentionAlertCenter.chosenSound(for:sessionID:)` is
the one place that reads it, since the two posting paths had already drifted into asking half the
question each — and it is now one question rather than two, because `silent` is a value of the
answer. All three alert paths ask it with their own event: the state alerts, the requested update,
and `ScheduledMessageNotifier`, whose banner is silent as an *answer* now rather than as an
omission. `AttentionAlert.sounds` is gone with them — whether a kind sounds was a property of the
alert, and it is a row of the terminus table.
The retired checkbox carries over once, in `AppSettings.migrateAttentionAlertSoundSwitch`: an
unchecked box becomes `silent`, a checked one writes nothing, and the old key is removed, which
is what makes the migration its own marker. **Choosing in the picker plays the sound**, the way
every alert-sound list does; Off and the default item are the two that cannot, because macOS's
notification tone lives in a private framework rather than in a folder a name resolves in, and
the system beep is a different sound.

**Clicking one opens its session through the sidebar**, on the same path as a local click —
`SessionNotificationOpened` → `ProjectSidebarViewController.select`. That path fails *silently*
by construction: a row that is not on screen has no index, `row(forItem:)` answers `-1`, and
every guard along the way reads that as "nothing to do", so the app simply stays where it was.
So the arrival has to open every level above the row first, and the chain is longer than the
sidebar looks — repository heading, project, branch heading, and the session a **side chat**
was forked from. That last level was missed, which meant a notification from a side chat the
user had folded away switched to nothing at all. `SidebarTreeBuilder.ancestors(of:in:)` walks
it, from the roots down rather than up from the row, because `NSOutlineView.parent(forItem:)`
only answers for an item it has already been asked to display. Settings is the other way in
from off screen: it replaces the session list entirely, so the arrival leaves it the way Back
does.

`Notification` is the one event with no Codex equivalent in 0.144.6, which is why
`HookLifecycleEvent.codexEventName` is optional and pinned by a test.

**Codex reports the same events, and everything hard about it follows from one difference:**
it has no `--settings` flag. Hooks live in `<CODEX_HOME>/hooks.json`, one file per *account*,
shared by every session — and owned by the user. Measured on 0.144.6: `codex exec` does fire
hooks, and the payload is Claude's apart from the spelling — `session_id`, `turn_id`,
`transcript_path`, `cwd`, `hook_event_name`, `prompt`, and `last_assistant_message` on `Stop`.

**An interrupted terminal turn is the exception.** Measured on Codex 0.147.0: submitting a
prompt fires `UserPromptSubmit`, but pressing Stop returns the TUI to its prompt without firing
the configured `Stop` hook. The rollout states the missing edge exactly as an `event_msg` whose
payload is `turn_aborted`, carries the same `turn_id`, and says `reason: "interrupted"`. Without
that edge, the hook latch correctly refuses to fall back to terminal silence and the session
stays `working` forever; the same stale fact also keeps `watch_session` and sibling delivery
gates waiting.

The `.transcriptInterruptedTurnRecord` capability gives Codex terminals this fallback. The
controller remembers the hook's validated `transcript_path`; an event on that exact rollout, an
initial observer read, or a PTY output hint revalidates one `TranscriptFactReader` against it. The
common path is a background `stat`; growth scans one bounded tail chunk, and the callback moves
state only when the newest lifecycle boundary is the structured interruption for the tracker's
active turn id. It never parses the red
"Conversation interrupted" presentation string. Matching the id is load-bearing: the read is
asynchronous, so a late result from turn A must not stop a newer turn B. The admitted edge settles
through `SessionActivityTracker`, exactly like `Stop`, which is why the sidebar, alerts, control
plane and waiting deliveries all agree again.

The reader is **single-flight with a trailing wave**, not "ignore while busy". A file can append
its last lifecycle record after an in-flight scan took the size snapshot but before that scan
returns. The output callback for that append may be the final callback of the turn; discarding it
leaves the cached size and activity state behind forever. Requests that overlap a scan therefore
coalesce into exactly one follow-up scan, while every waiting caller receives the changed fact.
The size snapshot comes from current filesystem attributes, not `URL.resourceValues`: Foundation
caches requested resource keys on a reused URL value, which turns an append-only transcript's old
size into a permanent answer and defeats the invalidation the reader is built around.

**A refused request is the same hole, on Claude.** Measured on CLI 2.1.226 against this app's own
session `e7a26edf`: `UserPromptSubmit` fired at 12:26:02.464, an expired login was recorded 23 ms
later as `{"type":"assistant","isApiErrorMessage":true,"error":"authentication_failed"}` carrying
"Login expired · Please run /login", a `system`/`turn_duration` was written beside it, and no
`Stop` ever came. The turn start had already latched the session, so the sidebar drew a spinner
for a conversation that had stopped — the same stale fact, from a third direction. Neither
existing fallback covered it: `.transcriptInterruptedTurnRecord` is Codex's and reads
`turn_aborted`, and `ClaudeTranscriptUsageLimit` admits only `rate_limit`/`429`, deliberately, so
a network fault or a login is not treated as a spent account.

`.transcriptRefusedTurnRecord` gives Claude terminals the fallback, and it is the *complement* of
the limit reader over one record shape: `ClaudeTranscriptAPIError` holds the parse and the
newest-message walk, `ClaudeTranscriptUsageLimit` takes `isRateLimit`, `ClaudeTranscriptTurnRefusal`
takes the rest. Split any other way, the two would disagree about what a rate limit is the first
time a CLI version moved a key — and disagreement means a login failure recovered as if the
account were spent, or a spent account quietly marked unread.

There is one limit edge with no root API-error record at all. Measured on session `3149ae34` on
2026-08-23: the root assistant had completed with `stop_reason: "end_turn"`, remained `working`
because it had delegated background work, and later received a failed `<task-notification>` whose
summary carried the provider's session-limit error. Claude moved the root terminal to its limit
chooser but appended no synthetic root 429. The pause-on-own-work fact was still true, so nothing
in the ordinary hook settlement could lower the spinner.

That child notification is never a lifecycle boundary by itself — another measured parent kept
working for five minutes after the same kind of sidechain failure. The limit reader therefore
emits only a provisional observation when the notification follows a completed root turn, and
`LimitRecoveryCoordinator` admits it only while the *root's live terminal* positively matches
`LimitChooserReading`'s exact chooser or inline notice. The confirmed limit park outranks
`pausedOnOwnWork`, clears the stranded turn fact and settles to `limitReached`; an ordinary screen,
an unfinished root `tool_use`, or a newer root assistant leaves activity untouched. This two-key
rule is detailed in [`limit-recovery.md`](limit-recovery.md#the-delegated-work-exception-has-two-keys).

Two rules are load-bearing there. The refusal carries the failing record's **`uuid`**, because the
reader calls back only when the answer *moves* and an expired login refuses every turn with the
same class and the same sentence; the intervening user record cannot be relied on to reset it,
since the failure lands half a second after the prompt, inside one settled output burst. And
admission is matched to the turn by a **generation count** rather than a provider turn id, because
Claude's payload names no turn at all: `SessionActivityTracker.turnGeneration` counts turns begun,
the output callback reads it when its background scan starts, and a result that outlived its turn
is refused. It settles exactly like `Stop` — a visible session goes `idle`, an off-screen one takes
the unread mark. Not `limitReached`: nothing here says the account is spent, and a row claiming so
sends the user to a usage dashboard to explain a login.

**An interrupted turn is the same hole again, and Claude's is the fourth instance of it.** Measured
on CLI 2.1.238 against this app's own session `a056a54c`: `UserPromptSubmit` fired, the user pressed
Escape, and at 06:17:52.733Z the CLI appended one record and stopped —

```json
{"type":"user","uuid":"5ec9af64-…","interruptedMessageId":"msg_011CeFQXqQY5Z7Ur3FJfZckF",
 "message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]}}
```

— and no `Stop` followed. The row was still drawing a spinner two hours later, for a conversation
the user had stopped themselves. `.transcriptInterruptedMessageRecord` and
`ClaudeTranscriptInterruption` close it, on `ClaudeTranscriptAPIError`'s newest-message walk and the
generation match the refusal reader uses, settling exactly like `Stop`.

It is deliberately **not** the same capability as Codex's `.transcriptInterruptedTurnRecord`,
because the two records differ in the one way that matters to a late asynchronous read: Codex names
the turn it aborted, so its reader can prove which turn the result belongs to, while Claude names
only the assistant message it cut off — and names nothing at all when the interrupt beat the first
token, measured on 2.1.222. So Claude's reader matches `turnGeneration` instead, and admits the
marker sentence as well as `interruptedMessageId`: a reader insisting on the id declines every
interrupt pressed before the model spoke, which is the interrupt a user is most likely to press.
The cost of admitting the sentence is one shape it cannot tell apart — a user who types the marker
verbatim as their own prompt — which ends that prompt's turn a beat early and leaves the session
correctly idle.

**Both of Claude's fallbacks are asked on the terminal-output quiet edge**, in one
`scheduleClaudeBoundaryRefresh` rather than a timer per fact: the two readers answer off the same
tail of the same file, for the same session, on the same burst. That is also the bug the fourth
instance uncovered — the refusal fallback shipped wired to `noteReportedCodexTranscript`, behind a
guard only Codex passes, so it had never run for a single Claude session. A fallback for a runtime
that cannot reach its own entry point is worse than none, because the reader, the capability and
the tests all pass while the hole stays open. The Claude schedulers hang off
`terminalSession(_:didProduceOutputOf:)` beside Codex's, and both are gated on
`reportsOwnActivity` and a turn actually being in flight, so a session sitting at its prompt does
no work at all.

- **Session routing is by environment, not by file.** `MCPDefaults.sessionTokenEnvironmentKey`
  is exported by `routed(_:for:)` and read by the hook command, which is what lets one shared
  file attribute every session correctly. Verified that a hook inherits the launch environment.
- **Both addresses arrive through the environment, so the text never moves.** Both commands are
  `MCPDefaults.hookPostCommand`: try `--unix-socket "$THREADING_MCP_SOCKET"`, and on a connection
  failure retry the same buffered bytes at `http://127.0.0.1:$THREADING_MCP_PORT`. Neither value
  is written into the file. That is the whole trust argument: a port interpolated as a literal
  would have revoked the user's approval on every launch, and a *path* written as a literal
  would be stable but would also make the file's text a second place the rendezvous is decided.
  Keeping both in the environment leaves exactly one shell fragment, authored once here, that
  Claude and Codex cannot drift apart on. **Moving to it is a one-time trust renewal**: the text
  changed once, so an existing Codex user approves their hooks again on the first launch past
  this change, and the `EventLog` line at the rewrite ("Rewrote Codex hooks, trust must be
  renewed") is what answers "these worked yesterday".
- **Which is what keeps the file *stable* afterwards.** Codex pins a trusted hook by hashing its
  text. `CodexHookInstaller` rewrites only on a real change, a second install returns false, and
  a test asserts the bytes two consecutive launches leave are identical.
- **`THREADING_MCP_PORT` is exported wherever there is a port, and it is now load-bearing
  again** — it is the fallback half of every hook command, not just a courtesy to hooks the user
  wrote themselves. It retires with the loopback endpoint. `THREADING_MCP_SOCKET` is exported
  beside it and does not wait for a listener, because it is a candidate path rather than a bound
  one: the launch words used to be skipped wholesale when the port was missing, which left that
  session unaddressable for its whole life. (The *stdio bridge* makes the opposite choice and
  may name only the path that actually bound — see
  [`mcp-and-display.md`](mcp-and-display.md) — because a hook that guesses wrong retries over
  TCP and a bridge has nothing to fall back to.)
- **`CodexHookInstaller` merges rather than replaces**, marks its own entries with
  `MCPDefaults.hookMarker`, and removes only those on uninstall. This machine's own
  `~/.codex/hooks.json` was written by another tool, which is why that is a rule and not a
  nicety.
- **The pre-rename marker is ours too, and everything carrying it is replaced.** The rename
  changed the marker from `# skalman-lifecycle` to `# threading-lifecycle`. For a while the
  launch also exported `SKALMAN_*` aliases beside `THREADING_*` so that an old command, trusted
  by the hash of its text, kept working without a rewrite. Those aliases are gone: nothing read
  them any more, and every launch paid for them in duplicated environment words. So an old
  command now points at an address nothing answers on, and is rewritten to the current one —
  a hook that is trusted and broken is worse than one the user re-approves. The old marker
  stays *admitted*, though, because that is what makes such an entry recognisable as ours;
  stop admitting it and it is stranded in the user's file for ever. Uninstall removes either
  generation.
  `AppSettings` carries the old install opt-in only when the current domain has no choice. It
  also carries an old trust-bypass `true` while installation remains enabled: that is the same
  explicit launch posture the user chose before the bundle-id rename, not a new default. Any
  current value wins.
- **The command guards on the token** (`[ -n "$THREADING_SESSION_TOKEN" ]`), because the file is
  read by every Codex run under that account, including the ones the user starts themselves.

Both halves are opt-in and separate (`AppSettings.installsCodexHooks`,
`bypassesCodexHookTrust`), because only the second has a security cost: installing writes to a
file the user owns, while `--dangerously-bypass-hook-trust` un-gates *every* hook in that folder
rather than only ours — and an agent can write to `hooks.json`. The safe path is one manual
approval in the Codex TUI, which the stable-text rule is what makes viable.
The hosted XCTest process never runs the installer against a discovered account: launch-plan
tests run inside the shipping app and otherwise inherit the developer's real `CODEX_HOME`.

`SessionStart` also **replaces `CodexSessionDiscovery`'s job**: it hands over `session_id`
already attributed by the token in the URL, where discovery watches the rollout directory and
matches on a launch timestamp. `AgentRuntime.adoptReportedIdentifier` only updates a session
still `awaitingIdentifier`, so Claude's own report — of an id Threading minted — is a no-op.

**Codex brokers permissions on the same hook, and honours the answer.** Measured on 0.144.6: a
`PreToolUse` reply of `permissionDecision: deny` stops the tool outright — the run logs
`PreToolUse Blocked`, the file was not written, and the reason reaches the model, which then
explains itself in its own words. Its payload names the tool with the same `tool_name` /
`tool_input` keys Claude uses, so `MCPServer.routePermission` parses both unchanged. What
differs is the *vocabulary* inside: the tool is `apply_patch` and its argument is a
`*** Begin Patch` envelope, which is the same mismatch `TranscriptReplay.normalised` and
`CodexPatch` already exist to absorb.

**Only the `deny` half is honoured.** 0.162.1 reports `permissionDecision: allow` and `ask` as
unsupported, so a hook's allow grants nothing: Codex's sandbox, approval policy and reviewer still
decide after it, and ask over app-server when they want a person. The broker therefore never asks
a person from Codex's hook — it answers `deferToAgent`, an empty reply — and keeps the hook for
Threading's own refusals (an automation run's allow-list, the macOS grant briefing). See
"A card belongs where the runtime would have asked" in [`sessions.md`](sessions.md).

`ToolIdentity` knows **both vocabularies**, which is what the type is for — a behaviour,
independent of the provider spelling that introduced it. Codex's names were taken from 1008 real
rollouts rather than from a list, which is the only reason the long tail was found:
`exec` / `exec_command` / `shell_command` / `write_stdin` → `.bash`, `apply_patch` → `.edit`
(a patch has old *and* new text, so it feeds the same `DiffView`), `view_image` → `.read`,
`update_plan` → `.plan`. Everything Codex-specific — spawning agents, goals, simulators — stays
`.unknown` on purpose, because mapping a tool onto an identity also hands it that identity's
permissions.

**This fixes rendering, not prompting, and the difference is worth stating.** Measured across
those rollouts: 59,335 of 64,785 calls (92%) previously drew as unrecognised tools and now carry
the right glyph and diff — but only 204 (0.3%) become auto-allowed. 82% of all Codex tool calls
are shell execution, which legitimately prompts.

That asymmetry is Codex's, not ours: Claude has distinct `Read` / `Grep` / `Glob` tools that the
allowlist can admit, while Codex reads files by shelling out. So the *command* has to be read,
which is what `ShellCommandPolicy` does — the same thing Codex's own `untrusted` approval policy
does, and the only way one tool name covering both reading and writing can be judged at all.

**It is built to be wrong in one direction only.** A missed approval costs a click; a wrong one
runs something destructive unasked. So the allowlist is short and explicit, and anything that
could reach a command the policy never sees is refused outright: redirection, substitution,
backgrounding, a leading variable assignment, an absolute path in place of a bare name. Splitting
on operators is deliberately naive, and that is safe *because* it is naive — a `;` inside a
quoted argument splits into a segment whose first word is not allowlisted, so the line is refused
rather than admitted.

**Naming a command is not enough, and for a long time this file said it was.** The allowlist was
described as holding "only commands with no write mode at all", with `find`, `git` and `sed`
carrying their own rules. That claim did not survive being checked against the binaries. Every
one of these was on the allowlist, classified read-only, and auto-approved without a prompt:

- `fd -x`, `-X`, `--exec`, `--exec-batch` — run an arbitrary command per match. The `find` rule
  next to it tested `hasPrefix("-exec")`, which none of `fd`'s spellings begin with.
- `rg --pre=CMD` and `--hostname-bin=CMD` — execute CMD.
- `sort -o FILE`, `tree -o FILE`, `git diff --output=FILE`, `yq -i` — write an arbitrary path.
- `uniq IN OUT` — writes its second *operand*, with no flag to spot at all.

Two things follow. Each allowlisted command now carries the flags that turn it into a writer or
an executor, named per command because the same spelling is harmless elsewhere — `-o` prints only
the match to `grep` and writes the result to `sort`, so banning it outright would make the most
common search in the corpus prompt. And long flags match exactly or up to their `=`, never by
bare prefix: `rg --pretty` starts with `--pre`, and refusing it would break an ordinary read.

**Arguments are read unquoted.** Separately and worse, every rule here is a prefix test against
the line *as typed*, while the shell runs it with the quotes stripped — so `find . "-delete"` and
`find . -delete` are one call, and only the second was refused. Verified against the real
binaries: the quoted form removed the file. Arguments now have one layer of matching quotes
stripped before any rule sees them. The command *name* keeps its quotes, so unquoting can only
ever refuse more, never admit more.

Three further rules came from measuring 5,165 real Codex commands rather than from reasoning, and
each was wrong first:

- **`sed` had to be admitted, narrowly.** `sed -n '1,220p' file` is how Codex *reads* — 42% of
  its shell calls — and refusing it left the classifier admitting 20% of real traffic. It is
  also the one allowlisted command that can write (`-i`, `-f`, a `w` in the script), so the
  *script itself* must be a bare line range ending in `p`. Of 2,650 real calls, none used `-i`
  or `-f`.
- **`&&` is a chain, not a hazard.** Banning the character outright made a chain of reads
  prompt, which is most of them; every link is vetted independently instead, and a *lone* `&`
  is still refused because it detaches what came before it.
- **`sed -n '10,$p'` prompts anyway**, and is left prompting: the `$` ban runs first and cannot
  tell `$p` inside single quotes from a variable without tracking shell quoting. Refusing a rare
  legitimate form is the price of not having to be right about quoting.

Together those take real-world coverage from 20% to **59%**, measured by
`ShellCommandPolicyCorpusTests` running the policy over this machine's own rollouts — the unit
tests pin the rules, that one pins the thing the rules exist for, and it fails if a change
quietly undoes the measurement. A second corpus test asserts nothing destructive is ever
admitted.

The `PreToolUse` entry is written **unconditionally** and guarded on
`MCPDefaults.brokerEnvironmentKey`, which only `streamPlan` exports. Installing it per-surface
was the obvious alternative and is wrong: `hooks.json` would be rewritten every time a session
changed surface, and every rewrite costs the user's trust decision. An entry that is inert
until an environment variable appears is how one shared file serves two surfaces.

That guard and the absent-app deny (`MCPDefaults.hookBrokerCommand`) share **one brace group**,
which is not tidiness: `guard && post || deny` is left-to-right, so an unexported guard would
fall straight through to the refusal and deny every tool call in the runs this file is shared
with — the user's own terminal Codex sessions, which have Codex's own approval prompt. A test
runs the emitted command with no broker variable and asserts it prints nothing at all. Adding
the fallback changed this command's text once, so it is one more one-time trust renewal of the
kind above; the `EventLog` line at the rewrite is what explains it.

**A hook is invisible by construction**, which is the same problem `ProjectIconResearch` has and
is answered the same way: every run leaves a record. `EventLog.Category.hooks` is the durable
half, and it is deliberately *not* fed per turn — the boundaries themselves go to
`ThreadingLogger` at `.debug`, which is the live `log stream` view, while the journal keeps only
what a report weeks later would need:

- **The one transition that matters** — a session going from inferring its state to being told
  (`AgentRuntime.applyLifecycle`). "Did the hooks reach this session at all" is the first
  question any bug report raises, and this is the only line that answers it.
- **Every rejected report** — an unknown token, an unnamed event, an empty body. A report that
  arrived and was refused looks exactly like a hook that never ran, and the causes are
  unrelated.
- **A rewritten `hooks.json`**, because a rewrite is the moment the user's Codex trust decision
  stopped applying. It is the answer to "these worked yesterday".
- **An unreadable durable token file**, quarantined rather than overwritten. Every session on
  that launch mints a fresh token, so a hook from a process started before it stops routing —
  the one condition under which the durability claim above is not true.

The line this list used to carry — "a launch with no listener port, which silently disables the
whole feature" — is gone with the branch that produced it. Hooks address a socket path rather
than a bound port, so there is no longer a launch that gets none.

`HookOutcomeLog` covers the one failure the app cannot otherwise see: a hook that never
*reaches* the listener leaves nothing here, because nothing arrived — while the agent sits on a
blocked tool. `--include-hook-events` is passed for that and only that, and Claude's
`hook_response` carries the `outcome`, `exit_code` and `stderr` this side never observed
(verified against a hook made to exit 7). It is read outside `StreamEvent`, which is a pure
function feeding the conversation's rendering: a diagnostic nothing draws does not belong in the
model the views are built from. The parsing is split from the logging so the decisions are
testable, and a *missing* `outcome` counts as a failure — the schema belongs to the CLI, and a
renamed field should make the journal noisy rather than quietly stop reporting.

One bug worth keeping: every command reads stdin **before** its guard
(`threading_payload=$(cat)`). A guard that returns without reading leaves Codex writing the event
into a pipe nobody drains, and it is the *unrouted* runs — the user's own terminal sessions —
that would pay for it. Found by a probe whose hook posted an empty body, and pinned by a test.

## Answering disk-pressure hook

Claude sessions with lifecycle reporting also get one answering `PostToolUseFailure` entry, no tool
matcher, posting to `/disk-notice/<token>` (`DiskPressureNotice`). It is silent unless the home
volume is short when a tool call fails, or the error states a full disk; then it adds one
`additionalContext` paragraph pointing at the storage tools, at most once per session per ten
minutes. Written beside the lifecycle entries rather than among them — the `PostToolUseFailure`
entry that closes an ask stays first and silent. The reasoning and measurements are in
[`storage-and-stats.md`](storage-and-stats.md).

## Answering mail hooks

Every lifecycle hook above is silent, and stays so — their commands and the frozen-text test in
`MCPSessionRegistryTests` are unchanged. Agent mail adds the one deliberate exception
([`agent-mail.md`](../feature-drafts/agent-mail.md), "Delivery, per surface"): **separate**
`PostToolUse`, `Stop`, `SessionStart` and `UserPromptSubmit` entries (`MailNoticeHook`), no tool
matcher, that POST to `/mail-notice/<token>?event=<MailNoticeEvent>` and print what comes back.
`MCPServer.routeMailNotice` answers with the controller's notice (`mailNotice`) as hook JSON —
`hookSpecificOutput.additionalContext`, or `decision: "block"` with the notice as `reason` at a
stop — or an empty 200. The notice names counts, senders and hosts, never message text; each
message is announced after a tool once and blocks a stop at most once, so `stop_hook_active`
needs no handling of its own. Session starts and submitted prompts remind about all still-open
mail, including ignored notices from an earlier turn. The command keeps `2>/dev/null || true` (Codex: `; true`) and a
2-second curl timeout, so an absent app prints nothing and exits 0. The "Other sessions" switch
turns the endpoint silent.

- **Claude** gets the entries in its per-session `--settings` only for a terminal launch with
  lifecycle reporting on (`mailNotices`, gated by `MailNoticeHook.isWanted`); native sessions use
  `MacMailDelivery` instead. A remote-host terminal whose mailbox is on its host instead runs
  `<controller> agent-notice <event>` there (`MailNoticeHook.hostCommand`) — the same JSON, with
  no dependence on this Mac. After answering, that hook reports through the tunnel what it
  answered (`?observed=block|seen`), because this Mac's ledger below must know about a Stop it
  blocked; the Mac records it and answers silently. A Stop that *blocked* reports before the hook
  returns, so the agent cannot start its next turn before the Mac has heard of the block (a late
  report would be taken for the next turn's); everything else, every unblocked Stop included,
  reports in the background, so an unreachable Mac costs a turn end nothing. One whose host has no
  controller keeps the curl entries, answered through the reverse tunnel.
- **Codex** gets them in the account's shared `hooks.json` through `CodexHookInstaller`,
  token-guarded like every entry there. Adding them changed the file's text once, which costs the
  user **one renewal of their Codex hook trust** — the measured cost recorded under "Codex hooks,
  measured" in the draft; the rewrite's `EventLog` line says so.
- Which runtimes get them is `AgentCapabilities.answeringMailHooks` (Claude, Codex). Others can
  explicitly read `mail_inbox`; `MacMailDelivery` never types into any terminal. Idle/boot-ready
  is not a safe input boundary: a person can be writing an unsent draft. Native chat notices use
  `AppMessageReceiving`, which has a queue separate from the human composer.

**Latency follows agent boundaries.** A post-tool notice reaches the next model call within the
same turn; it does not wait for the whole turn to end. Long tools, model thinking/streaming, and
tools outside the provider's hook coverage can delay it. A completely idle terminal without an
armed background wake hook waits for its next submitted prompt or session start. The Stop hook is a bounded continuation opportunity,
not a guarantee that a model reads mail; storage/acknowledgement remain authoritative. No timer
polls or terminal pastes are added to compensate for a missing boundary.

**Local Claude idle wake, 2026-10-31.** `MailIdleWakeHook` adds an `asyncRewake` command beside
the ordinary entries on SessionStart, UserPromptSubmit and Stop, only in local terminal launch
settings. It holds an authenticated `/mail-idle-wake` request until mail arrives. The bearer
token travels from the launch environment through curl's stdin configuration, never in the
long-lived shell or curl arguments. A 200
contains only the controller's host-authored notice; the command prints it and exits 2, letting
Claude wake its existing conversation. It shares the store's one continuation opportunity with
Stop, so SessionStart announcing mail cannot swallow the wake, and rearming cannot loop on
unacknowledged mail. A 204 retires a superseded or ineligible hook silently.
The Other sessions switch, provider capability, local execution and terminal presentation are
checked before taking mail. Native and remote launches do not install this watcher.

`MailIdleWake` owns at most one watcher per session and at most 512 in total. Arrival addresses
one recipient and coalesces bursts into one pending actor query plus a dirty bit. A new hook
retires the old one; socket close or server stop removes its watcher. While connected there is
no polling. Transport failures retry through the stable socket with a 2–32 second backoff, so an
app restart does not strand surviving PTYs. The provider's millisecond timer bounds one hook to
24 days; every prompt and Stop renews it. A completely idle terminal past that limit needs
another prompt/start to rearm. Stored mail remains available.

Measured with the installed Claude Code 2.1.304, an isolated PTY, an unsent draft and a local
mock Anthropic API: the background hook caused a model request containing its notice but not
the draft. Submitting afterward sent the original draft intact. The wake also fired
UserPromptSubmit and Stop, preserving the ordinary turn-start checkpoint
barrier and rearming the watcher before the wake's model request. The actual generated shell
command and MCP listener are covered by `MailIdleWakeTests`, including exit 2, renewal,
disconnect and 10,000 arrival edges. This is provider transport verification, not a live BETA
restart or a promise that the model will acknowledge every message.

**Local Codex idle wake, 2026-11-01.** ALPHA finished at 09:40:52; three messages arrived
between 09:47 and 10:02 and remained waiting until the user's 10:04 prompt. The ordinary hooks
worked, but an idle TUI had no hook boundary. Codex 0.163's shared daemon excludes the configuration
overrides Threading needs for per-session MCP routing and policy, so an unqualified `codex queue`
would address a different server from that TUI's embedded one.

`CodexTerminalLaunch` now supervises one private app-server and its `--remote` TUI in the same
PTY process group. Both inherit the original account, credentials, working directory, model,
effort, permissions and hook policy. An unset permission choice inherits the account's policy;
the native transport's workspace-write default is not imposed on terminals. The selected CLI's
help is probed for Unix transport and queue support before use; older clients keep ordinary hooks.
Native and remote-host launches do not use this supervisor. Existing embedded TUIs need one
restart to gain the connection; an app relaunch alone only reattaches their old process.

The endpoint is session-scoped inside `/tmp/threading-codex-<uid>`, checked for owner-only directory
permissions. Codex 0.163 publishes it as a symlink into its own private socket directory.
`CodexMailQueue` checks ownership of the endpoint and resolved socket, requires both containing
directories to be owner-only real directories, and connects to the resolved socket. Dangling
links, non-sockets and shared directories are refused. These fixed-count filesystem checks stay
on the queue worker. The supervisor refuses an existing symlink and replaces any other leftover
socket. (A probe once meant to refuse a live one, `nc -z -U`, answers "not listening" for a
listening socket on macOS, so its refusal never ran; it was removed rather than kept as a check that
looked like one.) Normal exit and signals retire the server with a two-second escalation bound and
remove the socket.

**Every way the supervisor ends before Codex runs says why.** Its own lines start `Threading:` and
go to the terminal, because the screen is what a launch failure captures: a refused private folder
names its owner and mode, a server that exits before its socket names its status, and a server
that never opens one names the ten-second wait. The server's standard error goes to `<session>.log`
beside the socket, replaced on each launch, instead of `/dev/null`; those three cases, and a Codex
that exits non-zero inside the launch-failure window, print its last five lines (colour codes
stripped, 240 columns each). A report of a chat that "stopped right after starting" with an empty
screen was exactly this: 0.11.1 started a Manual chat's server with a policy 0.163.0 refuses, and
every word of the refusal went to `/dev/null`. The log grows only with the server's error output,
one file per session in a folder macOS clears at boot. The help-probe fallbacks run the plain CLI
and print nothing, since that launch can still succeed.
The selected executable is resolved before wrapping, and the account/token env prefix stays
outside the long-lived shell script. A background-hosted PTY retains both server and TUI while
Threading is closed, so its same socket is available after reattachment.

`CodexTerminalMail` reacts to arrival and transitions into prompt-ready. It admits only a local,
live terminal with the runtime capability, an identified thread, no active turn/blocker and
Other sessions enabled. `CodexMailQueue` runs the selected `queue --remote unix://… --thread <UUID>`
client on one of four bounded workers; no shared daemon discovery or terminal input occurs.
The queue client inherits the launcher's cached PATH so custom Node/shell installations can
find their interpreter, while account and session credentials remain owned by the server.
Only the controller's notice crosses this channel. `pendingMailWake` leaves storage unchanged;
only a successful queue receipt calls `confirmMailWake` for those exact message ids. A message
arriving during the receipt wait is retained for another notice, and an acknowledgment racing
that receipt is never undone. Stop shares the same per-message continuation fuse. A missing
connection or unconfirmed response leaves mail available for the next arrival/prompt-ready edge
or ordinary hook; timeouts are not blindly replayed into duplicate model turns.

The real Codex 0.163 TUI and queue command, with a disposable account and local mock Responses
API, are exercised by `scripts/test_codex_terminal_mail.py --codex /absolute/path/to/codex`.
It compiles the shipping supervisor generator, `CodexMailQueue` and bounded child-process runner,
and tests both fresh and resumed conversations:
queue into an idle terminal containing an unsent draft, assert the notice started the model request
without the draft, submit the intact draft, then check server cleanup and ordinary
`UserPromptSubmit`/`Stop` hook execution. Its two fixture-owned hooks use invocation trust bypass
on the fresh turn and persisted trust on resume; Codex 0.163 does not preserve invocation bypass
on that remote resume path. This spends no provider usage and never touches a live user session.

The queue adapter is part of this probe because invoking `codex queue` directly missed a real
failure: the provider accepted its socket alias, while our `lstat` socket-only check rejected it
before running the command. The probe failed through the shipping adapter before alias support;
the private-directory, dangling-link and non-socket refusals are covered by `CodexTerminalMailTests`.

**Scaling contract:** ordinary mail has a few open messages, with 1,000 allowed per inbox and
10,000 activity edges as a stress case. Arrival/activity resolve only the affected session;
ordinary terminal edges do no mailbox query, process work or delivery. Native queries remain coalesced
per session. Each answering hook reads at most the existing 100-row page on the controller actor;
`UserPromptSubmit` adds one such query per submitted prompt, not per keystroke or output chunk.
Codex prompt-ready transitions are the exception to terminal edges: one indexed 100-message page,
at most 128 pending recipients, one in-flight batch and one dirty bit per recipient, and four
queue clients at once. Each client has a ten-second deadline and a 4 KiB retained-output cap.
The burst fixture addresses one recipient 10,000 times while its receipt is held and proves that
only the first batch and the newly arrived batch are queued; no idle polling is introduced.

**A blocked `Stop` continues the turn, and the silent `Stop` hook does not know.** Both CLIs fire
`Stop` again after a block (Codex: same `turn_id`). Relayed as is, the first lifecycle finish
would show a working agent idle and let the control plane type into it.
`MailStopContinuationLedger` handles both orders of the race: block first, the next finish is
held until any later mail-hook call proves the turn went on (then dropped) or 20 s pass without
one (then relayed — a block the agent never saw must not leave a spinner); finish first, a block
within 10 s reopens the turn with a synthesized start. A reported turn start forgets the last
relayed finish, so a block in a short follow-up turn holds that turn's own finish instead of
being mistaken for the previous turn's.
`MailNoticeHookTests` holds the sequences.

## After a reattach

A session `threading-ptyd` kept running while Threading was closed comes back to a **new** tracker
(`markRunning`, then `noteUnattendedLaunch` for the replay — see
[`pty-host.md`](pty-host.md#what-a-reattach-re-derives-and-what-it-cannot)), and that combination
had one consequence nobody wanted: **output inference is the only signal such a session has, and
the grace switched it off indefinitely.**

The turn was already in flight when the app quit. Its `turnStarted` hook posted into a socket
nobody was listening on, so `reportsOwnActivity` is false and no report is coming to say the
session is busy. Meanwhile `recordOutput` answers nil for every burst while `launchedUnattended`
stands, and the two ends that clear it — `noteUserInput` and `noteTurnStarted` — are exactly the
two things a session nobody is typing into and whose turn began an hour ago will not produce. So
the row sat at idle until the turn's own `Stop` arrived, however long that took: measured as a
Codex pane reading "Working (5m 11s)" beside a sidebar row showing nothing at all.

The grace a *relaunch* wants and the grace a *reattach* wants are different lengths, and the second
has a boundary the first does not: the end of the replay. `endUnattendedLaunchGrace()` is that end.
It clears the launch mark and nothing else — every attention rule the mark spans stays as it was —
and its one caller is `AgentSessionViewController.reattachToBackgroundHost`, driven by
`PTYHostTerminalLink`'s `attachReplayFinished`, which fires at the first coalesced flush: the same
boundary the replay's query suppression already uses. Before it, the bytes are a repaint of a
screen that was already there. After it, they are the child working now, and inference reads them
exactly as it reads a spawned session's.

**Seeding from the transcript was refused here and later earned on other evidence.** The rule
this file kept was that a reader recovers a turn that *ended* — `ClaudeTranscriptTurnRefusal`,
and what was then `CodexTranscriptInterruption` — and that inventing one which says a turn is
*open* would be a second activity source for the two runtimes that already have the most. What
overturned it was not a nicer design but a turn nothing else could see: Codex opens its own
continuation turns, so for those there is no first source to be second to. `noteTurnStartedFromTranscript`
is that reader; the paragraph above states its contract. It changes nothing on this reattach
path, which still needs the grace, because a reattached session's rollout path is not known until
its own hooks report it. Grok and OpenCode have no boundary reader at all and stay on output
inference either way, which is the accepted cost R7 already names.

## The account's own status line

Claude draws a status line from its **interactive TUI** only. The runner is driven by an Ink
component's effects and renders into a `<Text>` in that tree, so a native conversation — which
runs `--print --output-format stream-json` and mounts no TUI — never invokes the command at all.
(The guards inside the runner itself are `disableAllHooks` and workspace trust; the print-mode
answer comes from the component never mounting, not from a check in the runner.) So a terminal
pane may already be showing the user facts a native pane never is.

**Threading does not ask what the line prints, and that is the current decision rather than an
omission.** `ClaudeStatusLineCoverage` used to run the account's own command with a truthful
payload and search the output for values the app already held, so the session's status card
(see [`git.md`](git.md)) could add only the facts the line left out. It worked, and it was not
worth what it cost: a subprocess per unseen command on a surface that refreshes on every session
switch, a `UserDefaults` cache keyed on the command and the CLI version, a payload document kept
in step with the CLI's schema, and a match rule whose *only* failure direction was hiding a fact
the user had asked to see — a script that abbreviated "Opus 5" past recognition duplicated it,
and one that printed something unrelated containing the branch name erased the branch. What it
bought was one fact appearing twice inside one pane. **The card now shows every fact it can
extract, always**, and duplication is accepted as the cheap outcome. `ClaudeStatusLineSettings`
is what is left: settings resolution, which reads files and runs nothing.

Two findings from that work are worth keeping, because they constrain anyone who reaches for a
probe again. **Coverage could not be read off the configuration** — the command is the user's own
program with the user's own authority, and the line on the machine this was written against
ignored the `total_lines_added` and `rate_limits` handed to it, printing `+1699 -331` and `5h 0%`
from its own `git diff --numstat` and `curl` instead. And **a status line is commonly a caching
bridge**: the one here writes `~/Library/Application Support/Claudex/ClaudeStatus/<profile>.json`,
which is the file `ClaudeUsageCache` reads back for the account's usage. An early design probed by
substituting sentinel values to see which were echoed; against a bridge that would have cached
Threading's own fiction and fed it back as the account's usage. Anything that runs the user's
status line passes only truth.

**The line can be suppressed** (`suppressesClaudeStatusLine`, off by default, on the Integration settings page
beside the hook switches). The override rides the same per-session `--settings` file as the hooks,
which was *verified* to outrank every writable layer for this key — and it must be shaped
`type: "command"`, because `type: "none"` fails the CLI's schema and a failing settings file is
skipped **whole**, permission hooks included. The account's own command keeps running inside
`ClaudeStatusLineSettings.silencedCommand`'s wrapper with both streams discarded: these commands
are commonly the caching bridges described above, and hiding the line must not starve what they
feed (verified — the wrapped bridge still wrote its heartbeat while printing nothing). Terminal
launches only — a native pane never mounts the component, so its settings file says nothing
about it.

Precedence follows the CLI's, which for this key is **not** a merge: a managed policy replaces the
user's `statusLine` outright, and below that `.claude/settings.local.json`,
`.claude/settings.json` and the account's `settings.json` override most-specific-first. Only
`type: "command"` resolves; any other shape draws nothing, so there is nothing to silence.
