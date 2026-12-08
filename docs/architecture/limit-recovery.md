# Limit Recovery

What happens when the provider refuses a turn over a rate limit: detecting it, answering the
CLI's own chooser, and continuing by policy instead of stranding the session.

Part of the [CLAUDE.md](../../CLAUDE.md) index.

## The moment, measured

Everything here was designed against a real specimen rather than the CLI's documentation, which
does not describe this state at all: session `a926e034` on CLI 2.1.223 hit its limit mid-plan on
2026-08-06, and its transcript records the whole shape.

```
20:12:11  assistant  (last real turn text)
20:12:11  system stop_hook_summary + turn_duration     ← ended normally
20:24:44  queue-operation ×2 → user                    ← queued wake submitted
20:24:46  assistant  error:"rate_limit" apiErrorStatus:429 model:"<synthetic>"
          text: "You've hit your session limit · resets 1:50am (Europe/Rome)"
20:24:46  system turn_duration                          ← file ends
```

Four facts fall out of it, and each is load-bearing:

- **The ordinary limit hit is a durable, structured record.** A synthetic assistant message with
  `isApiErrorMessage: true`, `error: "rate_limit"` and `apiErrorStatus: 429` is appended to the
  session's transcript. This path is therefore a transcript read, never screen scraping: the TUI
  chooser drawn over it ("Stop and wait for limit to reset / Upgrade your plan") is interactive
  dressing over a state the file already states exactly. The delegated-work exception below is
  deliberately weaker and needs a second key.
- **The turn is over when the chooser appears** (`turn_duration` is written). So a recovery that
  stops the process — the account-routing policies below — never needs to answer the chooser at
  all.
- **`Stop` does not fire on the refused turn.** The 20:12 turn carries `stop_hook_summary`; the
  429 turn does not. The activity tracker therefore never hears a boundary, which is why a
  limited session strands showing `working` — the stuck spinner this subsystem also fixes.
  The same is true of *every other* failed request, and only the `429` half belongs here: an
  expired login or a dropped connection writes the same record shape with a different `error`,
  has no reset to wait for and no chooser to answer, and is ended by `ClaudeTranscriptTurnRefusal`
  instead — see [`session-activity.md`](session-activity.md). The two readers partition one
  record shape on `ClaudeTranscriptAPIError.isRateLimit`; detection here must stay narrow, because
  a login failure recovered as if the account were spent schedules a continuation against a
  window that was never the problem.
- **The rendered reset is never scheduling authority.** "resets 1:50am (Europe/Rome)" is
  locale-shaped prose; it can supply the human-facing hint (and, for the delegated exception, a
  clean sentence without the task wrapper), but the authoritative reset instant is `resetsAt`
  from the usage sources [`accounts.md`](accounts.md) already ranks. The transcript proves *that*
  the limit hit; the usage reading says *when* it lifts. (The specimen also shows why: the
  message blamed the session window while the toolbar pill was blaming the weekly Fable window —
  readings drift, the record does not.)

### The delegated-work exception has two keys

A second real specimen exposed a different provider edge: session `3149ae34` on 2026-08-23 was
still shown as working although its root terminal stood at the limit question. Its tail was:

```
11:49:59  assistant  stop_reason:"end_turn"              ← root completed
11:54:27  queue-operation enqueue <task-notification>
          status:"failed"
          summary:"Agent terminated early due to an API error:
                   You've hit your session limit · resets 4:50pm … · progress saved"
          root terminal: limit chooser / inline notice    ← no root synthetic 429 follows
```

The notification is a child outcome, not a root refusal. On its own it may never stop the parent:
the earlier `f3ad7546` specimen had a sidechain hit its limit and the root continued for another
five minutes. Conversely, the screen alone is untrusted presentation that can contain an agent
quoting these same words. Admission therefore requires both independent keys:

1. the newest completed root assistant (`stop_reason: "end_turn"`) is followed by a complete,
   failed task notification whose provider-failure summary is a recognised usage limit; and
2. the live root terminal positively parses as the exact chooser (one stop-and-wait option plus
   an upgrade option) or the exact inline notice (`resets … limit` or `/upgrade`).

`ClaudeTranscriptUsageLimit` returns the first key as a provisional `UsageLimitObservation`.
`LimitRecoveryCoordinator` checks the second through the existing `LimitChooserReading`, with the
same bounded write/paint retries used before chooser actuation, and only then creates the
`UsageLimitStop`. A newer root assistant supersedes the candidate. A root assistant ending on
`tool_use`, an ordinary task failure, a successful task that merely mentions limits, or any screen
other than the positive provider shape all fail closed. A rejected record identity is remembered
so the five-second poll does not screen-read it forever; a new notification receives a new attempt.

## Two layers, deliberately split

Detection and recovery are separate subsystems with separate owners, built concurrently and
meeting at one seam:

- **Detection** is `ObservedUsageLimit` → `ClaudeTranscriptUsageLimit` → `UsageLimitStop`: the
  capability-gated seam (`AgentCapabilities.transcriptUsageLimitRecord`, the
  `ObservedPermissionMode` shape), the `TranscriptFactReader`-backed reader, and the fact type.
  The newest *assistant* message record decides — a refusal stands until the provider produces a
  newer outcome. A newer user record is only proof that a retry was submitted locally; `/loop`
  can write it immediately before the provider repeats the same refusal. Sidechain refusals are
  excluded: a subagent running out of limit is a failed task to its parent, not the session
  stopping. A failed task notification after a completed root turn is retained only as a
  provisional `UsageLimitObservation`; it crosses into `UsageLimitStop` only when the live root
  terminal supplies the delegated-work exception's second key above.
- **Recovery** is `LimitRecoveryCoordinator` + `LimitRecoveryPolicy` + `LimitChooserReading`:
  a poll at `UsageLimitDefaults.pollInterval` over the live sessions (`stat`-cheap — the
  reader's file stamp skips unchanged transcripts, and the coordinator's parked/refusal identity
  handles an accepted refusal once), the bounded confirmation of a provisional task
  failure, the policy switch, the chooser actuator, and the scheduled continuation.

Recovery reaches a terminal through `AgentTerminalLimitRecoverySurface`: bounded visible lines,
keystroke insertion, and the two limit-park mutations. The UI adapter delegates those operations
to its terminal and tracker; Core never obtains `AgentSessionViewController`, `TerminalSession`, or
a view. Running-only lookup gates chooser input, while the allocated-surface lookup remains
available to lower a transcript-derived park after a process exits.

The live transcript path comes from Claude's authenticated root lifecycle hooks, validated against
the session ID and account's `projects/<slug>/<id>.jsonl` boundary by `ClaudeTranscriptLocations`.
The checkout-derived path is the fallback before a hook reports one; no transcript-tree discovery
runs in the poll. Native sessions come through neither layer — the same
refusal arrives on the structured stream, owned by the conversation — and other runtimes are
excluded by the capability table, never by a `kind ==` branch.

**A checkout copy can remain stale while the original keeps growing.** Two sessions on CLI 2.1.263
recorded root 429s after moving to temporary worktrees, but the recovery poll read the copies at
the new project slugs. Claude kept appending to the original project files, so neither stop nor
escape was offered. Working directory and transcript location are independent facts. The live
location retains one bounded path per terminal, rejects child transcripts and stale ownership
epochs, and clears when the runtime is discarded. Account migration and checkout copying read
that same source; account migration installs it at the destination's launch slug, preserving the
work done after the original copy. A hook-path update performs no filesystem scan; the existing
background attribute check and bounded tail reader remain the only limit-detection I/O.

`SessionTranscript` owns live-source selection for every reader. `ReadRequest` captures that
decision before replay leaves the main actor, while Codex's rollout discovery stays deferred to
its worker. Search uses the same resolver with `.known`. `ClaudeTranscript.storageURL` names a
copy destination or the resolver's initial fallback; the architecture gate rejects feature readers
calling it. Child directories derive from the selected root. Terminal output caches its account,
not its first transcript path, so a later hook can correct the initial fallback without another
account-directory scan.

A background result carries `AgentRuntime.TranscriptObservation`: runtime registration identity,
provider/account/conversation, checkout ownership epoch and live-source revision. Recovery checks
that authority again before applying the result. Repeated identical hooks preserve it; a changed
source, account, checkout or replacement runtime revokes it. The poll also reconciles the current
source's cached refusal: a scan can finish before its process is ready, and a changed-only reader
will not announce the same record twice just because a consumer is now ready.

`TranscriptFactReader` keeps one scan per path in flight. Copy seeding and resets revoke that
scan and its earlier waiters, while retaining the slot until its worker exits; requests made after
the change receive a trailing scan. This prevents an old refusal from overwriting a destination's
cleared copy boundary. Ordinary cache stamps include inode, modification time and size, so an
atomic replacement or an in-place rewrite with the same byte count cannot remain invisible.
Copy seeding starts with the transaction's byte count and establishes its file stamp on the
worker's first check, preserving the rule that copied history is not fresh provider output.

The regression lane is `ClaudeTranscriptLocationsTests`, `TranscriptFactReaderTests`, the
existing replay/search/refusal/migration suites, and `scripts/tests/test_transcript_boundaries.py`.
The race tests stop a worker after it reads old bytes, change ownership, and release it; they
do not depend on sleeping long enough to happen across the race. Location storage remains O(1)
per allocated runtime (1–40 expected, 1,000 stress), and source capture adds no filesystem work.

## The tracker's fifth fact

`SessionActivityTracker` gains `limitPark`, beside `pausedOnOwnWork` and for the same reason:
it is a genuinely new fact, not a longer turn and not a question ("the turn and the question are
separate facts" — [`session-activity.md`](session-activity.md)). The two shapes it was not:

- **Not an `openAsks` entry.** That set is exact-fact territory — a call closed by its own hook.
  Nothing ever closes the chooser: answering it raises no hook, so the mark would never come
  down.
- **Not `awaitsUser` inside an open turn.** Being looked at lowers that flag and returns to the
  turn — and a latched session has no quiet timer left, so one glance would re-strand it in
  `working` forever, which is the exact bug being fixed.

`limitPark` has two live values and `settle()` ranks them under `openAsks`:

- **`flagged`** — the limit hit and no recovery is armed (policy `flagOnly`, or a recovery that
  refused). Settles to **`limitReached`**, its own `SessionActivity` case with its own mark: see
  "The mark" below. It was `awaitingUser` first, which was wrong twice over — the filled dot
  promises an approval that does not exist, and it is a state the row drops the moment anybody
  glances at it.
- **`recovering`** — the chooser is answered and a continuation is scheduled. Settles to `idle`:
  the process really is sitting at its prompt, nothing is owed, and nothing should light the
  workload beam or post a notification. The mark exists to explain an *unexplained* stop, and the
  composer's scheduled-message strip already names this one. It outranks `pausedOnOwnWork`
  deliberately — work the 429'd turn left running cannot wake a limited agent, and `working`
  would be a lie the sidebar holds for hours.

The park clears on `noteLimitCleared()`, and `markRunning`/`markDormant` reset it with the rest of
the process-scoped facts. A turn start deliberately does **not** clear it: `UserPromptSubmit`
means the CLI accepted a local prompt, and both `/loop` and a scheduled continuation can raise it
before a still-spent account writes another refusal. Detection ends the stranded turn itself
(`turnInFlight = false`) — the transcript's `turn_duration` is the boundary the missing `Stop`
never delivered.

**Nothing lowers the park by guessing.** Two guesses were tried and removed: being looked at, and
an output burst in front of the user. Both were borrowed from `awaitsUser`, where they are the
best evidence available — but a limit is not a question the user can answer by arriving. *Both*
of the CLI's chooser options leave the account exactly as spent as it was, and the CLI repaints
around the chooser whatever is picked, so either guess would draw an ordinary idle row for a
session that still cannot run. The park is lowered by evidence instead: `noteLimitCleared()`,
raised by `LimitRecoveryCoordinator` when the reader answers nil, which happens exactly when the
transcript records a newer assistant outcome. Repeated refusals carry their transcript record identity, so
a loop that receives the same provider sentence again is a new stop rather than an unchanged
cached value.

## The mark

`SessionActivity.limitReached` is drawn by `ThemedWarningMark` — a triangle in
`Design.Status.negative`, its corners taken from the theme's control radius and capped at a
fraction of the triangle's own side (three arcs at `Design.Radius.control` would meet and round
the shape into a blob; a style that squares its panels draws this sharp).

It is a triangle and not a third dot because the two dots are ranked *against each other* by
fill — blocked versus unread, both meaning "this session wants you". A stop the user cannot
answer is a different kind of fact, and a different silhouette is what keeps it legible under
Differentiate Without Colour. It does not fade in, unlike the dots: they mean something just
happened and the eye should catch it, while this one is read minutes or hours later by somebody
wondering where a session went.

The row's hover popover carries the sentence — "Stopped · usage limit resets 1:20pm
(Europe/Rome)", the provider's own words for the reset, never reformatted into the Mac's locale
(see `UsageLimitStop`). `list_sessions` says "stopped at its usage limit" so an agent routing work
can tell it from a session that will answer when poked, and the mobile mirror gets the state by
name over the wire.

**No notification.** Every `AttentionAlert` is a change the user can act on; there is no action
behind this one, and the window resets when it resets. The edge into `limitReached` clears a
stale alert and says its piece on the row.

## The policy

`LimitRecoveryPolicy`, stored through `PreferenceStore` for the same reason that page's other
settings are: a feature that types into terminals and spends rate limit unattended must not fire
from a hosted test run (`LimitRecoveryCoordinator.start()` also refuses outright under
`XCTestCase`, the poker's second lock). **The default is `flagOnly`.** Automatic recovery types
into the user's session and spends their quota with nobody watching; that is opted into, never
discovered.

- **`flagOnly`** — detection still runs (it is what un-strands the tracker), the session reads
  `limitReached` and wears the mark, the user decides. Exactly today, minus the stuck spinner and
  plus a row that says why.
- **`waitForReset`** — answer the chooser with stop-and-wait, park, and schedule the
  continuation for the binding window's reset (below).
- **`resumeVia(account)` / `resumeOnBestAccount`** — migrate the conversation (`SessionMigration` —
  the transcript is client-side state, verified in [`accounts.md`](accounts.md)) and continue
  immediately under a login with headroom. "Best" is the enabled same-provider login whose metering
  windows all have headroom, ranked by **pace deficit** — `elapsedFraction − usedFraction`, the
  account furthest behind its linear burn, taking each account's worst window. The ranking is
  `LimitEscapeRanking`, written for the interactive escape below and not duplicated here: the
  arithmetic that decides where a conversation goes is the same arithmetic whoever asked for it.
  `armAccountResume` is what the policy adds, and its three guards are the ones this design always
  stated:
  - the **target's reading is force-refreshed** before anything moves, and eligibility is decided on
    that — a stale cache must not move a conversation onto a login that is also spent, while the 429
    pacing in `AccountUsageService` is still honoured, so an unattended recovery cannot become a way
    to hammer a usage endpoint. The choice is made on fresh readings in Core; the press path's own
    re-check on the chosen login then runs unchanged, which is the guard staying in one place
    rather than being written twice;
  - a **failed precondition degrades to `flagOnly` and says why**, never silently escalating to a
    different escape. A pinned login that is spent is reported as *that* login being spent; the
    strip then offers whichever login now ranks best, for a press. `resolveResumeTarget` refuses
    five shapes by name, and each carries two sentences — the journal's diagnosis and the strip's
    explanation;
  - a **per-session budget** (`LimitRecoveryBudget`) sits below the rules, so a defect above cannot
    turn this into a login-hopping loop. It is a rolling window rather than a lifetime count,
    because a defect loops in seconds while a legitimate long-running chat may exhaust several
    logins over a week, and it is spent at the *attempt*: the failing shape is the more likely
    defect.

  Two smaller decisions the shipped version records. **No modal on an unattended failure** —
  `moveSessionWithoutConfirmation` grew `alertingOnFailure` because a sheet nobody dismisses stops
  the whole app until somebody comes back; the failure goes to the journal and to the strip
  instead. And **the park says `recovering` while the readings land**, not `flagged`: the triangle
  explains a session nothing is being done about, and a row that flashed it mid-migration would be
  answering its own question wrong. `standDown` lowers it, which is the state the triangle is for.

  **Rendered conversations are deliberately out of scope**, exactly as they are for `waitForReset`:
  nothing recovers a native conversation automatically (see "One store, both surfaces"), so all
  three acting policies belong to the terminal detection path and that surface stays the `flagOnly`
  case with a strip. Extending policy-driven recovery there is one change for all of them, not a
  capability the newest two should quietly acquire on their own.

  An automation run is not an exception to this. Its *start* follows the project's Default
  Accounts the way a send from the composer does, so a run whose login is already spent begins on
  a listed login with room ([triggers.md](triggers.md#the-login-a-run-starts-on)); that is the
  send rule, not recovery, and a refusal that lands inside a running turn still settles the run
  rather than moving it.

Never, under any policy or parse result: the chooser's "Upgrade your plan" option. No automated
path may spend money.

### Where the move lands, and why it is not typed into

`SessionMigration.move` discards the process before it copies the transcript, so an automatic
migration always ends with the agent stopped. What happens next is inherited from
[`scheduled-messages.md`](scheduled-messages.md) rather than decided here, and the inheritance is
the point: the continuation is an ordinary `ScheduledMessage`, so a session whose pane was showing
is relaunched by `reopenIfShowing` and typed into between turns, while a background session's send
reports `.noLiveSurface` and waits **visibly** — Threading does not wake a terminal to type into it,
because a resumed TUI comes up on its own restore question and answering that unattended is the one
outcome worth refusing over. The unattended policy therefore buys the *move* — the conversation is
on a login with room, and its "continue" is filed — and the last step waits for the session to be
opened. That is a smaller promise than "it carries on while you sleep", and it is the one the rules
above can actually keep.

**A pinned session kept running is the exception, because its owner asked for it three times in
advance**: by pinning it, by switching on **Keep pinned sessions running**, and by choosing a
policy that moves. The move announces `SessionAgentWasReplaced`, `SessionKeepAwakeCoordinator`
starts the kept session on its new login a second later ([`sessions.md`](sessions.md#pinned-sessions-kept-awake)),
and the filed continuation is then an ordinary send to a *running* terminal: `.busyTerminal` until
the CLI's `SessionStart` verifies its boot, retried on that `SessionRuntimeDidChange`, typed between
turns, and kept as failed rather than retried if no turn starts. Nothing here types into a terminal
that is still dormant; the wake path above is unchanged for every other session.

What the restore question actually is, read from CLI 2.1.312's own strings, is what made the
exception reasonable rather than reckless. There are two questions, and both are about the cost of
resuming a big conversation cold, not about whether to resume at all:

- **"Resume from summary / Resume full session as-is / Don't ask me again"** appears when the last
  message older than a minute is more than 70 minutes old *and* the conversation is over 100,000
  tokens (`CLAUDE_CODE_RESUME_THRESHOLD_MINUTES`, `CLAUDE_CODE_RESUME_TOKEN_THRESHOLD`), behind a
  provider feature flag and a "never" setting.
- **"Resume this conversation? … Resuming it will use N% of your 5-hour usage limit"** appears
  when a cold prompt cache would cost at least a server-configured share of the window (5% by
  default), at resume or when a prompt is submitted into an idle conversation. It keeps the
  composer's text ("Your unsent message will still be there after you answer").

A kept chat moved straight after its refusal usually meets neither, because its last real turn is
minutes old. The exposed shape is a large conversation that sat idle for over 70 minutes and was
refused on the first prompt that woke it. Then the Return typed after the word answers the first
question with its highlighted choice, which is Claude's own recommendation, *Resume from summary*;
the second question instead holds the word in the composer behind it. Either way no turn start
confirms the send, so the continuation fails visibly in the strip with the agent running on its new
login. Answering the questions deliberately, the way `LimitChooserReading` answers the limit
chooser, is a possible next step and not taken here: it would be another control read off someone
else's TUI.

### It is chosen at three scopes, and the narrow one is the point

`LimitRecoveryResolution` resolves a chat's answer narrowest-first — the session, its checkout,
then Settings — and **absent means inherit, not copy**, the rule `ThemeResolution`,
`AttentionAlertScope` and `SoundResolution` all follow. `LimitRecoveryCoordinator` consults it
where it used to read `LimitRecoveryPolicy.current`, which is the whole of the change: one line,
because the policy was only ever read in one place.

The reason it is not a single global switch is the paragraph above, read the other way round. A
setting that arms unattended typing is opted into — and a switch that can only arm *everything*
is the broad statement, so it stays off and the feature goes unused. "This long-running chat
carries on at reset, my other five do not" is the narrow one, and narrow is the safer default
shape for a permission, not the more dangerous one.

**A list of outcomes, with the scope state still only in the record.** It was a checkbox while
there were two answers, and four do not fit on one: stopping, waiting for the reset, and the two
that move the conversation are alternatives to each other, so the item in the session menu's
Options fold and its twin on the project row are now a fold — **When the Limit Is Reached**, named
after the condition, because a fold carrying one of its own rows' names reads as that row being
switched on. Nothing else about the rule changed. The writers still store **nil where the wanted
value already matches what would have been inherited** — `chooseLimitRecovery`, and the mute item's
rule before it — so a chat keeps *following* its project and Settings, and a later change there
still reaches it. The check still reads the **resolved** answer rather than the record's own field,
because an unmarked list on a chat that will in fact continue by itself states the opposite of what
happens.

The iPhone's owner-only Chat Settings sheet is another writer of that same chat-scoped record, not
a mobile recovery engine. The Mac sends the resolved answer as one optional scalar, the phone
chooses among the same outcomes, and the server writes nil when the requested answer equals the
project/app inheritance. Detection, chooser answering, scheduling, ranking, migration budgets and
diagnostics therefore remain on the Mac. Guest summaries omit the answer and guest mutations are
denied.

**Only a chat's own menu names a login.** `resumeVia` carries an `AccountID`, and a login belongs
to exactly one runtime while a checkout hosts chats of several and Settings speaks for all of them
— so those two scopes offer `LimitRecoveryPolicy.runtimeNeutralChoices`, whose third entry means
"whichever of *that chat's* logins has room" and is well defined everywhere. Within the chat's fold
the two gates are also different questions, deliberately: the ranked answer is gated on the
*capability* (`kind.supportsAccounts`), so a chat with a single login can still arm it, while the
per-login rows come from `SessionMigration.destinations` and appear as logins do. A pinned login
that has since gone is the one answer the list cannot show, and then nothing is checked — which is
the truth, and the same state the policy stands down over.

**The rows say so.** `RowConductSummary` marks a sidebar row that carries a non-inherited
*conduct* setting — this policy and `notificationsMuted` — and `SessionInfoPopover` names which.
The line is deliberate: a theme and a sound announce themselves the moment they act, so marking
rows for those would light up most of the sidebar and say nothing, while these two act precisely
when nobody is watching and their surprise is always "why did that happen, or why didn't it?".
The mark is compared against the **inherited** answer rather than tested for non-nil, so a record
holding a value that matches what it would have inherited anyway draws nothing — a row claiming
to differ while behaving identically is worse than no mark. It is materialized on the
`pinnedIndicator` terms, so the ordinary row pays no image, constraints or stack slot for it.

### A company is the fourth scope

With companies on, the chain is the chat, its checkout, **the company holding the chat's current
login**, then Settings (`LimitRecoveryScope.company`). The company answers only while its *Switch
account when usage runs out* is on, and its answer is always `resumeOnBestAccount`; switched off,
it answers nothing and Settings decides. With companies off, or the login in no company, nothing
holds the login and the chain is the three scopes above, unchanged. It is the login's company,
never the project's: the conversation's content stays with the payer whose login it ran on.

The Inherit rows name it. A chat's fold reads **Follow Sonda** when its company would answer. A
checkout's fold reads **Follow Company or Settings** once any company switches, because a
checkout holds chats on several companies' logins and cannot name one. Under a company the
writers keep a concrete row as the chat's or checkout's own answer even when it equals what the
company says (`LimitRecoveryResolution.sessionRecord`, `projectRecord`): a company can switch
itself off, and a chat that chose to continue on the best login in so many words should not stop
with it. Only the Follow row stores nil. The Keep Running guide says "Chosen by Sonda for its
logins."

## The interactive escape

The same choice, offered as a strip over the refused session's composer and pressed by hand:

> ⚠ Limit reached · resets 9:40pm (Europe/Rome)  ·  **Continue as Nova Hartley · 5h 12% · 7d 40%**  ·  ✕

**It needs no settings opt-in, and that is not an oversight.** The reason the automatic policies
are opted into is stated above: they type into the user's session and spend their quota *with
nobody watching*. A press is the watching. Everything the automatic version needs permission
for — stopping the agent, moving the conversation, spending a second login's window — is named on
the button's own face before it is pressed, so a confirmation sheet behind it would only ask the
user to agree with what they just read. `SessionCoordinator.moveSessionWithoutConfirmation` exists
for that caller and for the policy's, and it alerts only for the first (`alertingOnFailure`);
`moveSession` keeps `.moveRunningSessionToAccount`, because the sidebar's **Move to Account**
submenu names a login and says nothing about stopping an agent.

The **per-session recovery budget** is not needed here and is deliberately absent. It exists so a
defect above the rules cannot become an account-hopping loop; a loop needs somebody pressing a
button once per hop, which is a user changing their mind rather than a bug.

**The press and the policy run one routine**, which is `armWaitForReset`'s rule in the other
direction: `performLimitEscape` takes a `LimitEscapeTrigger` and an optional login, so the four
steps below are the same steps either way. The trigger changes exactly two things — the modal, and
who is told when it fails (`LimitRecoveryCoordinator.noteAutomaticResumeFailed`, because the park
is Core's fact and the move is not) — plus one thing a named login forces: `retarget` points the
standing record at the login the policy chose before the busy line is drawn from it, since
`resumeVia`'s login need not be the one the ranking offered and a strip reading "Continuing as
Nova Hartley…" over a conversation going somewhere else is the misstatement `busy` is named rather
than counted to avoid.

### The ranking is pure, and it is the automatic policy's

`LimitEscapeRanking` takes accounts, readings and a model as values and answers with an order —
`preferred(among:)`'s shape, for `preferred(among:)`'s reason: a rule that decides where somebody's
conversation goes is testable with no home directory to scan and no network to answer.

- **Candidates** are `SessionMigration.destinations(for:)`: the enabled logins of the session's own
  runtime, minus the one that refused. That list is already capability-gated, which is why nothing
  in this feature names a provider — a runtime that routes no accounts offers none and the strip
  never appears.
- **Eligibility** is decided on every window metering the session's *effective* model — the
  account's own windows and the model-scoped ones together, `bindingWindow`'s list rather than
  `peakWindow`'s. All of them must sit below `LimitEscapeDefaults.headroomFraction`, which **is**
  `UsageDefaults.warningFraction` rather than a second number beside it: an account the pill
  already tints as pressured is not a place to move a conversation that has just run out, and two
  thresholds a few points apart would eventually disagree about one login on one screen.
- **Three shapes are refused rather than guessed at**: a login with no reading, a login whose
  reading names no windows, and a window whose `resetsAt` has passed. The last is the subtle one —
  a stale percentage describes the *previous* window ([`accounts.md`](accounts.md)) and is very
  likely to be generous, which is exactly why it must not be believed by the one reader that would
  move a conversation on the strength of it.
- **The order is pace deficit**, `elapsedFraction − usedFraction`, taken on each account's *worst*
  metering window, furthest behind its own burn first. The same comparison `weeklyAheadOfPace`
  already makes for the usage-window poke, and the reason it is not "the emptiest account": 40%
  spent four hours into a five-hour window has more left in practice than 30% spent in the first
  hour. A window whose length the provider did not state contributes a deficit of zero rather than
  a number invented from one side of the subtraction. Ties keep the order the candidates arrived
  in, so an unchanged discovery order cannot make the offer flicker between two logins.

### Project default accounts

A project with [default accounts](accounts.md#project-default-accounts) has said which logins may
be spent next, and how to choose between them, so both readers of the ranking honour it when the
list names logins of the session's runtime (`LimitRecoveryBoundary`, which carries the project's
`ProjectAccountPick` beside the logins). `LimitEscapeRanking.listed`
reads the list the way the project does: **in order** it takes the first with headroom
(`firstWithHeadroom`) rather than the best pace, which would reliably spend the login being saved;
a project that reads its list as a **pool** asked for the best pace among the logins it named
(`best`, restricted to them). With companies on, the company of the chat's login comes first
and the project's own list only narrows it ([Inside a company](#inside-a-company)). A company
standing in for a project with no list chooses where new work starts and never moves a
conversation. The rules below are otherwise unchanged.

- **The automatic policy stays inside the list.** `resumeOnBestAccount` narrows its candidates to
  the listed destinations and chooses among them as above. Its eligibility is unchanged and still
  fails closed, because this path moves a conversation. A list with no destination of this
  runtime, or none with room, refuses as `noOtherLogin` / `noLoginWithRoom` rather than leaving the
  list. A pinned `resumeVia` is the user's explicit answer and ignores the list.
- **The strip's offer leads with the list but may leave it.** It names the listed login the
  project's pick chooses; when none has room it falls back to the pace ranking over every login,
  because a press is the user's own decision rather than spend made on their behalf.

A moved conversation stays where it landed when the first login's window resets.

### The strip carries the refusal, not only the escape

`LimitEscapeSuggestion`'s account half is **optional**, and that is the record's whole shape. It
began as "one login to escape to", which meant `compute` answered nil where nothing had headroom
and `refusalStands` cleared the entry — so a session with a single login got no strip at all, and
the sidebar's triangle was the only thing saying it had stopped. Waiting for the reset needs no
second account, so the *refusal* is what the record is about and the login is one of its two
answers. Three things follow, and the third is a capability the old shape could not express:

- a single-account session gets a strip, carrying **Wait for Reset** alone;
- dismissal, the busy state and the problem sentence keep working for it, because they live on an
  entry that now always exists;
- `update`'s re-rank **upgrades** a refusal that had no login into one that does, the moment a
  candidate's reading arrives with headroom. It bailed before, having no entry to update.

`busy` names *which* answer is running (`LimitEscapeAction`) rather than counting a Boolean. Both
controls dim while either runs — the second would act on the same refusal — but only the pressed
one says so: a strip reporting "Continuing as Nova Hartley…" because somebody pressed the button
beside it would be naming a login change that is not happening.

**The button and the standing option are worded differently on purpose**, and were not at first.
Sharing one name looked right — one behaviour, one name — and read wrong: "Continue at Reset" is
an outcome, which is what an option in a menu should be, and on a strip opening with "Limit
reached" it turned into a mode the reader was being asked to switch on, over a session where
switching it on could no longer change anything. The strip instructs (**Wait for Reset**), the
context-menu option states (**Continue at Reset**), and
`LimitEscapeStripTests.testTheButtonInstructsWhileTheStandingOptionStates` keeps a later tidy-up
from merging them back.

### Arming a refusal that already stands

`LimitRecoveryCoordinator.armWaitForReset(for:)` is the policy's own routine reached by hand, and
deliberately not a second implementation of it. Three things differ, each because a press is
watched where a policy is not:

- **Failures speak.** `standDown` still leaves the session exactly where `flagOnly` would and still
  journals the reason, but a press also gets the sentence on the strip it came from. It must not
  call `offerEscape` there: recomputing the suggestion files a *new* refusal over the standing one,
  which clears the dismissal and wipes the very sentence being written.
- **No terminal is not a failure.** A rendered conversation has no chooser to answer, so the
  keystrokes are skipped and only the schedule is made — the `.noticeOnly` path, which already
  models "nothing to answer, schedule anyway". The surface is asked of the record
  (`usesNativeUI`) rather than probed for.
- **Success clears the offer**, because from then on the pending send is the fact and the
  composer's scheduled-message strip is what names it.

Whether the wait is on offer at all is `hasOwedContinuation(for:)` — **one predicate, two
readers**: the arm guards on it and the strip is drawn from it, so the button cannot offer
something the code behind it would decline.

### One store, both surfaces

`LimitEscapeSuggestionStore` holds the standing refusal and the offer computed from it, keyed by
session, **in memory only** — a refusal is a fact about a live process, the transcript still says
so on the next launch, and restoring an offer would be answering a question nobody re-asked.

Codex workspace plans use a second vocabulary for the same stop: "workspace is out of credits"
and the structured `usageLimitExceeded` error. Its native app-server session turns the explicit
non-retrying error into a failed terminal event, and `UsageLimitStop` recognises the credits
wording even though it carries no reset hint. That puts the row in `limitReached` and feeds this
same store; it must not fall back to idle merely because the provider named shared credits rather
than a timed limit.

Both producers call the same entry point. `LimitRecoveryCoordinator` calls `refusalStands` from
both places `noteLimitParked(recoveryArmed: false)` lands — the `flagOnly` branch and `flag()`,
which is where `waitForReset` degrades to — and from nowhere else, since an armed recovery already
has a plan. `ConversationViewController` calls it where the stream's own refusal sets `usageLimit`:
nothing recovers a rendered conversation automatically, so that surface is permanently the
`flagOnly` case this is written for. Both call `refusalCleared` on the same edge that clears the
park.

Two more edges close the loop. Detection **warms** every candidate's reading through
`AccountUsageService.refresh` at the moment the refusal is read, because that is minutes before
anybody looks at the strip and it is the only moment a fetch has time to land; and
`AccountUsageDidChange` re-ranks the standing refusals with the answer, over a set that is almost
always empty. A re-rank keeps the dismissal — it is the same refusal — while a *new* refusal
clears it, which is the whole of the dismissal rule: ✕ waves away one refusal, not the state of
being refused.

### The press

1. The button goes busy so a second press cannot start a second migration.
2. The **target's** reading is force-refreshed and eligibility asked again. This is the guard the
   automatic design states, unchanged: a cached figure must not move a conversation onto a login
   that is also spent. `AccountUsageService.refresh(_:force:settled:)` is the receipt that made it
   possible — it fires when the reading is as fresh as the account's pacing allows, including
   immediately when the endpoint's own `notBefore` refuses the fetch, because a user pressing a
   button must not be a way to spend a rate limit faster.
3. A target that turns out to be spent **degrades and says so**: the sentence states it, the button
   dims keeping the fresh reading it was refused on, and no other login is chosen. A better
   candidate becomes a new offer at the next reading, pressed the same way this one was — which is
   the policy rule "never silently escalating to a different escape", with the user in the loop.
4. The move runs through `SessionCoordinator`, which reopens the pane (`reopenIfShowing`) exactly
   as the menu route does, and keeps its failure alert. The copied transcript carries the source
   account's refusal at its tail, but that is already-observed output rather than a refusal by the
   destination account: `ObservedUsageLimit.transcriptWasMigrated` records the installed copy's
   exact byte boundary at the new path, while `LimitRecoveryCoordinator.accountWasMigrated`
   clears the old login's park and standing suggestion. Both halves are necessary: seeding the
   destination reader nil-to-nil intentionally raises no changed-value callback, so without the
   explicit in-memory invalidation a delayed account-usage reading can re-rank the source refusal
   after the move and offer the login the conversation just left.

   **The byte boundary alone did not hold; the copied refusal is history by its record.** The
   relaunched CLI writes before it answers anything: Claude Code 2.1.304's `--resume` re-appends
   the conversation's metadata (`last-prompt`, `custom-title`, `ai-title`, `permission-mode`, from
   its `reAppendSessionMetadata`). The first poll after the relaunch therefore found the file
   changed, rescanned, met the copied 429 as the newest assistant outcome and announced it over the
   seeded nil as the destination's own refusal. Session `67F2EEF0`, moved from the iPhone on
   2026-12-05 at 19:47:08, was flagged again at 19:47:11.59, 0.27 s after its hook reported the
   copy, and offered another move. Between 2026-11-25 and 2026-12-06 the journal holds 19 such
   re-reads 2–22 s after a move with no prompt in between, 7 from the iPhone and 12 from the Mac
   (Move to Account or the manager tool; no strip press or policy move appears). The iPhone was
   never special: every path reaches `SessionMigration.move`. `transcriptWasMigrated` now also
   reads the installed copy's newest observation once, off the main actor and before the move
   returns, so before anything can relaunch, and remembers it by conversation (the transcript's
   file name) and record (`MigratedUsageLimit`). The reader reports that record as nothing
   standing until the conversation produces a newer outcome, at whichever path or spelling the
   relaunched hook reports. A record with no identity of its own is not remembered, since it
   could not be told from the destination's next unnamed refusal. The memory keeps the latest
   `UsageLimitDefaults.migratedRefusalMemory` moves and is not persisted: after a relaunch of the
   app, a copy still ending on the copied refusal was announced again, and a policy would move the
   conversation once more. **So the move keeps the acknowledgement on the session**
   (`AgentSession.copiedRefusals`, `CopiedRefusalRecord`: the latest
   `CopiedRefusalRecordDefaults.memory`, each field capped, bounded again when decoded), and
   `ObservedUsageLimit.source` hands it back to the reader (`rememberCopiedRefusals(of:)`) before
   anything reads that session's transcript (`CompanyLimitRecoveryAcknowledgementTests`).
5. The continuation is a `ScheduledMessage` — `LimitRecoveryDefaults.continuationText`, due
   `LimitEscapeDefaults.continuationDelay` from now, wall-clock anchored. **Not typed**: everything
   hard about typing into a just-relaunched TUI is already solved in
   [`scheduled-messages.md`](scheduled-messages.md) and is inherited rather than restated — a send
   arriving mid-turn parks `.waiting` and is retried on the activity edge, and a send whose process
   is gone waits visibly rather than being typed into a woken terminal. Recovery's own continuation
   is the one exception ([Continuing with nobody watching](#continuing-with-nobody-watching)).
   The delay is not the
   safety; it only spares the store an attempt that could not have landed. The anchor is
   deliberately `wallClock` and not the window's reset: the window this send is aimed past belongs
   to the account it is *leaving*.

Everything above journals to `EventLog.Category.limitRecovery` in the same style as the rest of
this subsystem: the suggestion with its account, deciding window and reading; the absence of one;
the dismissal; the press; and each of the three ways the press can end.

### The recovery ribbon

`LimitEscapeStripView` is the specialized actionable pane ribbon (`UI/Design/`), drawn from the
store and reporting both gestures back — the one-direction rule `ScheduledMessageStripView`
states. It shares `PaneNoticeView`'s full-width ground, closing rule, height, inset and push-not-
cover placement. It remains a separate component because its offer changes in place while work is
in flight and because its two gestures are limit-recovery intentions rather than generic notice
actions. It owns its ground for the same reason as `PaneNoticeView`: in a terminal pane the surface
behind it is the *terminal's* palette, which the app theme knows nothing about.

The condition and the action form one leading run; only dismissal sits at the opposite edge. The
first layout let the sentence absorb every spare point while pinning the action beside dismissal,
so a wide terminal turned one choice into two islands hundreds of points apart. The condition uses
the control text role and label ink rather than caption/secondary: it is the premise of the action,
not metadata underneath it.

Its hosts put it directly below the pane header, spanning the whole pane, and the conversation or
terminal begins below it. Each host swaps one of two content-top constraints as the offer arrives
or leaves, so the ribbon never overlays content and the PTY resizes exactly once per transition.
This placement is independent of the composer: a provider refusal normally exits the agent and
hides the prompt, and the former composer-retained placement consequently left the recovery row
floating deep inside the empty conversation.

When the constrained Codex account reports banked reset inventory, the ribbon adds **Use Reset**
beside its existing wait or account-migration action. That button enters the shared banked-reset
confirmation and account single-flight; it never spends directly from the ribbon. After Codex's
authoritative post-read shows headroom, Threading releases every already-existing `continue on
reset` message for that exact account, including other chats that were waiting on it. It creates
no scheduled message for a chat that did not already owe one.

This is deliberately host-only extension surface. The host retains refusal detection, suggestion
ranking, migration, scheduling, the in-flight state and dismissal; the native presentation uses
the shared design-system ribbon vocabulary and exposes no extension replacement seam.

Inside a company, once the company's own rule has answered, the same ribbon carries a receipt
instead of an offer ([What the ribbon and the row say](#what-the-ribbon-and-the-row-say)).

## Inside a company

Step 5 of the Companies draft (D6, D7, D8 and D10). Every rule here reads companies only while
they are on; switched off, or with the chat's login in no company, recovery is exactly what the
sections above describe. The account-side summary is
[`accounts.md`](accounts.md#a-refused-chat-stays-inside-its-logins-company).

### The boundary has one owner

`LimitRecoveryBoundary.resolve` decides which logins an automatic move may try, and every
automatic destination asks it: the policy's move (`resolveResumeTarget`), the wait for the first
login back, the strip's one-press offer and the readings it warms (`LimitEscapeSuggestion.offered`
and `warmed`), and the Keep Running guide (`KeepRunningReadiness.destinations`).

- **The chat's login is in an active company.** Only that company's logins of the chat's runtime
  that a move can reach. Where the project's own Default Accounts list names some of them, those
  are tried in the list's order and pick; otherwise the company's order and pick.
- **The company is the one holding the chat's login, never the project's.** A checkout filed
  under Rinda whose chat runs on a Sonda login moves among Sonda's logins and follows Sonda's
  switch (`CompanyLimitRecoveryLiveBoundaryTests`). A company whose switch is off answers nothing
  in the chain but still bounds the move when Settings or the checkout asks for one.
- **No company holds the login.** The project's own list when it names logins of this runtime,
  else every other login by most room, as before.
- **A named login** (`resumeVia`) is the user's own answer and is not bounded.

Ranking stays `LimitEscapeRanking` on the chat's effective model, fail-closed. The budget is
unchanged: three automatic moves per chat per rolling hour, spent at the attempt, and a spent
budget flags the chat with that reason.

Inside a company the strip offers the company's best login or none at all. It never falls back to
a login outside the company, press or not, because the conversation's content stays with the
payer whose login it ran on, and a refusal warms only the company's readings, so it spends no
other payer's usage endpoint. Outside a company it still leads with the project's list and falls
back to every login. **Move to Account…** still lists every login: choosing a login by name is
the person deciding.

### When the whole company is out

When no login of the company has room, `resumeOnBestAccount` waits for the **soonest known reset
across the company's logins of the runtime, the chat's own included** (`LimitRecoveryWait.firstBack`,
armed by `LimitRecoveryCoordinator.armWaitForFirstLoginBack`). Ties keep the chat's own login,
then the boundary's order. The machinery is the plain wait's: the chooser answered with
stop-and-wait, and the continuation a `.limitRecovery` scheduled message due at that reset plus
the margin. The message carries the login to move to (`ScheduledMessage.limitRecoveryAccountID`)
when it is not the chat's own, so a relaunch loses nothing, and the unreset-window and
custom-limit stand-asides read that login rather than the chat's.

When it comes due, `SessionCoordinator.moveBeforeLimitRecoveryContinuation` force-refreshes that
login. With room, the send leaves the store, the chat moves through the escape's own move and
the ordinary continuation follows. The move uses the hop spent when the wait was decided; a wait
is hours long, so it cannot be the loop the budget exists to stop. Still out, it waits again for
that login's next reset within `ScheduledResetPolicy`'s re-arm bound; otherwise the wait ends,
the offer comes back and the chat flags (`LimitRecoveryWait.dueStep`, tabled in
`CompanyLimitRecoveryWaitTests`).

Fail-closed in the ranking's direction: a login with no settled reading, a window with no
number, a reset that has passed, a spent window with no reset, or a login held by one of the
user's own limits is left out of the comparison. When no login has a known reset the chat flags
with "Every Sonda login is out, and none says when it resets."

**At the due time the whole boundary is decided again** (step 6). Hours later another login of
the company may have room, or come back sooner than the one first chosen, so a waited-for login
still out is not the end of the decision: `SessionCoordinator.redecideCompanyWait` forces every
reading again and `LimitRecoveryWait.redecide` answers in the order every automatic move keeps.
The chat's own login with room continues in place (the wait becomes a send due now); another
company login with room is moved to, then continued; everyone still out files the wait again for
whichever comes back first, which may be another login now. Waiting again spends the plain
wait's re-arm allowance, counted across logins, so a company that never comes back ends the wait
and flags the chat (`CompanyLimitRecoveryDueTests`). A chat whose answer is no longer its
company's, or whose login has left the company, keeps the wait it has.

### What the ribbon and the row say

Inside a company the ribbon keeps a receipt (`LimitRecoveryReceipt`, in memory only) where the
offer stood, with a mark of its own and nothing to press but the dismissal:

- "Moved to Sonda02 after Sonda01 ran out of Fable usage." for an automatic move out of a company
  login, then "Continued on its own." once the continuation is delivered.
- "Every Sonda login is out. Waits for Sonda02 at 18:40." while it waits, the login and the time
  it waits for.

The chat row's hover card keeps the last switch, which survives a relaunch: "Switched from
Sonda01 at 14:32" (`AgentSession.lastLimitSwitch`, a `LimitSwitchRecord`: the last switch only,
names capped). Every limit-driven move records it, pressed or automatic, inside a company or not.
While a wait across the company is owed, the card's state line is that wait, as the ribbon says
it: "Waits for Sonda02 at 18:40" (`LimitRecoveryWaitLine`, read from the continuation's
`limitRecoveryAccountID`). A wait on the chat's own login, plain or across the company, files no
login and keeps the card's own wording.

Each decision journals to `limitRecovery` with the list's kind and the company's id, never its
name: "Recovery boundary applied" (candidates and pick), "Automatic migration chosen, requesting
the move", "Waits for the first company login back" (login, window and due time), "No
destination with room", "No company login has a known reset", "Automatic migration budget
spent", "Limit switch recorded" and "Waited-for login is back, moving there".

### Automations

An automation's **When the limit is reached** chooses Follow Company, the default, or Stop
([`triggers.md`](triggers.md#when-the-limit-is-reached)). Follow Company leaves a run's chat to
the chain above and keeps the run open while recovery carries the chat; Stop gives the run's chat
`flagOnly` as its own answer.

### A rendered conversation's refusal

Step 6 (D9). A rendered conversation's refusal gets the terminal's decision, through one entry
point: `LimitRecoveryCoordinator.conversationTurnRefused`. The conversation hands in the refusal
its own stream typed for the live turn, before that turn's closing edge is drawn, and from there
it is the routine a transcript refusal runs: the chain, the boundary, the budget, the wait for
the first login back, the receipts and the journal ("Rendered conversation handed its refusal to
recovery"). Only the terminal's own steps are skipped: there is no chooser to answer, and no
screen to confirm a background-task refusal against. A live turn opening
(`conversationRefusalCleared`) is the refusal lifting, as a newer transcript outcome is to a
terminal.

- **The refusal counts wherever a runtime states it** (`NativeUsageLimitRefusal`): the
  provider's words where they are recognised, else the class the stream typed for the turn
  (`AgentTurnFailure.usageLimit`), so a native Codex refusal counts where it is typed.
- **Each live refusal has an identity of its own** (`native:` and a UUID, where a transcript's
  record id would be), so two refusals in the same words are two stops, and the turn's edge plus
  an owner asking about the same one are one decision.
- **Replay never decides.** A refusal restored from history only stands on its surface as the
  offer it was, and the coordinator's own reader of a conversation's stop
  (`Dependencies.conversationStop`) takes live stops only (`NativeUsageLimitRefusal.isLive`).
- The receipts are drawn on the conversation's own strip, as on a terminal pane.

The CLI chooser and the screen confirmation stay terminal only (`CompanyLimitRecoveryNativeTests`).

### Continuing with nobody watching

A moved or parked chat is carried on whether or not anybody has it open. Before step 6 a
continuation due on a dormant chat waited for a surface and failed after the scheduler's retry
window as `.noLiveSurface`; recovery's own continuation now wakes what it needs
(`SessionCoordinator.wakeForLimitRecovery`), and every other scheduled send keeps the old rule.

- **A terminal is started in the background, then typed into at its prompt.** The continuation
  posts `LimitRecoveryRelaunchRequested` and waits ("Starting its agent again to continue");
  `SessionKeepAwakeCoordinator` starts the agent, paced like its other starts, and the scheduler
  types the continuation on the session's own activity edge after `SessionStart`, as any send to
  a busy terminal. A move nobody keeps awake is started the same way while recovery carries it
  (`SessionAgentWasReplaced`). The rule against typing into a terminal nobody sees is given up
  for recovery's word alone, which the user asked for in advance. A wait that comes due on a
  dormant chat is the shape most likely to meet Claude's resume questions
  ([above](#where-the-move-lands-and-why-it-is-not-typed-into)), since its last turn is hours
  old: the Return then answers the first with *Resume from summary*, no turn start confirms the
  send, and the continuation fails visibly with the chat flagged.
- **A rendered conversation is launched and handed the word** (`wakeAndDeliver`'s native path),
  as recovery's own row (`ConversationOutbox.Item.Origin.limitRecovery`); one already on its way
  up is handed it without a second launch.
- **At most one background relaunch per chat, never a second try.** A start that is refused,
  held by a curfew or a failed launch, or whose agent exits before it comes up is reported once
  (`recoveryRelaunchFailed`). So is one that comes up and stops again before a turn opens while
  the continuation is still owed, which the scheduler would otherwise start a second time: the
  coordinator remembers a relaunch that came up until a turn opens. A relaunched TUI that stays up
  but never takes the turn ends the scheduler's patience instead
  (`ScheduledMessageScheduler.gaveUp`). Either way recovery gives the chat up
  (`continuationFailed`): the continuation fails with the reason, the chat flags with the offer
  standing, and `LimitRecoveryDidGiveUp` tells whoever waits (`CompanyLimitRecoveryRelaunchTests`).

### Whose word the continuation is

The continuation is the host's word on the agent's behalf, never a person's turn
(`MailHumanTurn`). A rendered conversation reads that off the row's origin. A terminal reports
only the words its `UserPromptSubmit` hook saw, so the words are marked where the host types
them (`HostTypedTurns`): the next turn opening with exactly those words, within
`HostTypedTurnDefaults.lifetime`, is the host's, and the mark is spent by it. So the
continuation neither resets a mail bound nor keeps a subagent's reply from its parent: the reply
a child gives after recovery is mailed to its parent like any other
(`CompanyLimitRecoveryProvenanceTests`).

A subagent's parent is told what recovery did with its child
([`control-plane.md`](control-plane.md#subagents-delegation-without-a-grant)): one mail when it is
parked, naming the child, the login and the time; none when it is moved, since the child carries
on and its report comes as usual; one when recovery gives it up. `watch_session` reads a child
recovery carries as paused at its usage limit, never finished or idle
([`control-plane.md`](control-plane.md#watch-as-one-activity-edge-instead-of-polling)).

### The order settling waits on

D7's worry was that a turn ends a beat before recovery has read its refusal, so an owner that
settles on the turn's end (a held automation run, a watch) would settle a chat recovery is about
to carry. **For a terminal's foreground refusal it does not happen**: no `Stop` fires on a
refused turn, so the turn ends on recovery's own park, after recovery holds the chat. **It does
for a hookless terminal** (its turn ends on the quiet timer), for a CLI that fires `Stop` on a
refusal, and for a rendered conversation before step 6. The order is now explicit, with no sleep
or grace period standing in for it:

- A rendered conversation hands its refusal in before its closing edge is drawn.
- An owner about to act on a turn that ended without a result asks recovery to look now
  (`examineStopNow`): a rendered conversation's own stop, or the terminal's transcript read once,
  then decides on the answer. A stop already carried answers at once and is never decided twice.
- `flagOnly` finishes before it raises its park, so the park, which is the turn's end, never finds
  recovery still holding the chat. A stand-down parks while it holds the chat and then announces
  the give-up, which answers a watch held for it.

The automation run's half is in [`triggers.md`](triggers.md#when-the-limit-is-reached)
(`CompanyLimitRecoveryOrderTests`).

### Not in this step

- The manager's model change (D11) is step 7; grouping, and the automation review sheet showing
  the limit choice, are step 8; the iPhone is step 9.
- Codex terminal refusals are still not detected, and nothing moves a chat back when its first
  login resets: both are out of the draft's scope.

## The chooser is answered by label, never by position

The specimen shows stop-and-wait as option 1, preselected; the user who asked for this feature
remembers it as option 2. Whichever memory belongs to which CLI version, that disagreement is
the specification: `LimitChooserReading` parses the visible terminal buffer, finds the row whose
label contains "Stop and wait", and emits *that* row's digit and Return — or, when the
selection marker already sits on it, Return alone. Any other screen — labels missing, wording
changed, a different question entirely — reads as *no chooser*, and the session simply flags.
Wrong in one direction only, the [`session-activity.md`](session-activity.md) shell-policy rule:
a missed recovery costs what today costs; a wrong keystroke types into someone's session.

### The stop has a second shape, and it needs no keystrokes

Measured on a second specimen (2026-08-07): when the limit lands as a *background workflow*
wraps up, the CLI draws no chooser at all — the sentence is printed inline under the finished
workflow ("You've hit your session limit · resets 1:10pm (Europe/Rome)" over "/upgrade to
increase your usage limit.") and the session is already back at its ordinary prompt. The
transcript record is the same either way, so detection cannot tell the shapes apart; **the
screen read is what tells**, and `.notice` is its third outcome: nothing to answer, recovery
skips the keystrokes and goes straight to the schedule.

The notice is recognised positively, never as "chooser missing", and only after the option scan
found nothing. Its two marks are chosen to be unconfusable with the chooser: the reset clause's
own spelling `resets ` — which the chooser's stop row ("…for limit to **reset**") never
contains, so a wrapped or half-drawn chooser cannot pass for the notice and be scheduled around
while it stands — and the slash-command hint `/upgrade`, where the chooser's option has no
slash. The reset clause additionally requires "limit" on the same row, so an agent's own prose
about resets does not pass on one word.

## Continuation rides scheduled messages

The `waitForReset` continuation is a `ScheduledMessage` — "continue", targeted at the session,
due at the binding window's `resetsAt` plus the same one-minute margin
[`scheduled-messages.md`](scheduled-messages.md) already applies, for the same racing reason.
The refusal first force-refreshes its account and waits for that refresh's settlement before
selecting the binding window; starting an asynchronous refresh and immediately consulting the old
cache can aim a five-hour refusal at a fuller seven-day window. The record's `.limitRecovery`
purpose and refusal identity make deduplication exact: the same refusal reuses its continuation,
while a newer refusal replaces the obsolete recovery plan. A user-authored reset preset never
counts as either one. When the provider produces a newer successful outcome before the due time,
the refusal has cleared and the promise is already fulfilled, so the store cancels that app-owned
continuation in one commit; leaving it armed would type an unsolicited `continue` later and could
also suppress the next real recovery.
Everything hard about the moment is already solved there and is reused, not rebuilt: delivery
types into a live terminal between turns in its own write; a send arriving to find the window
still spent follows `ScheduledResetPolicy` (wait-once by default, bounded by
`maximumResetRearms`); and a send whose process died goes `.waiting` in the strip rather than
being typed into a woken terminal — that subsystem's sharpest rule, which recovery inherits
rather than weakens. A resumed TUI comes up on its own restore question, and answering *that*
unattended is the outcome worth refusing over.

## Every step leaves a record

A recovery is invisible by construction — it acts precisely when nobody is watching — so it
follows the hooks' rule: `EventLog.Category.limitRecovery` journals what a bug report weeks
later would need, and the live narration goes to `ThreadingLogger` at `.debug`:

- the detection, with the record's error string and the session it belongs to;
- provisional background-task evidence, including whether the live terminal confirmed or
  rejected it and the bounded screen sample on rejection;
- the tracker repair (stranded turn ended, park applied);
- the chooser read — including the refusals, *with the rows it saw*, because "it did nothing"
  and "it read a screen that was not the chooser" are unrelated bugs that look identical;
- every keystroke sent, spelled out;
- the schedule created (due instant, window, account) or the store's refusal;
- and the delivery outcome, which scheduled messages already journal on their side.

The one failure mode this cannot see — the poll itself never running — is covered by logging
its start, so an absent detection is distinguishable from an absent poller: a journal with
refusal records but no recovery entries indicts the coordinator, and a live log without the
start line indicts the launch wiring.
