# When An Agent Will Not Start

A launch that dies on the way up: keeping what it said, telling the truth about it afterwards,
refusing the ones we can see coming, and handing the rest to an agent.

Part of the [CLAUDE.md](../../CLAUDE.md) index.

## The moment, measured

A screen recording, 3.4 seconds long, of pressing **Resume Session** on a Codex conversation.
Frame by frame at 15fps:

```
f_026   the pane is a terminal; Codex draws its banner, "Resuming session…"
f_028   Error: Failed to resume session from …/rollout-2026-08-20T20-28-39-….jsonl:
        thread/resume failed during TUI bootstrap: … thread-store internal error:
        failed to resume local thread recorder: final paginated rollout record
        … is missing an ordinal (code -32603)
f_029   the dormant placeholder, "The conversation is saved and will pick up where it left off."
```

**One frame.** The only account of what went wrong existed for about seventy milliseconds, and
what replaced it was a sentence that was no longer true beside a button that would do the same
thing again. Four facts fall out of that recording and each is load-bearing:

- **The exit code was already being stored and read by nothing.** `AgentSession.lastExitCode` was
  written in `AgentSessionViewController` and had no readers anywhere in the app. The information
  needed to tell this apart from an ordinary ending had been on disk the whole time.
- **The teardown was unconditional.** `TerminalContainerViewController.agentSession(_:didExitWithCode:)`
  detached the child and showed the dormant placeholder for *every* exit, whether the agent had
  worked for an hour or died in 900ms. The conversation surface next door had already decided the
  opposite way, in a comment that reads like a warning nobody had generalised: *"the view is kept
  rather than swapped for the dormant placeholder: the conversation it is showing is the only
  record of the turn on screen."*
- **Selecting the row retried it.** Selecting a dormant session is the reopen gesture, so every
  click re-ran the same doomed command — a process spent to reproduce a failure the user had
  already read.
- **The fault was knowable before launching.** Codex numbers rollout records with an `ordinal`
  and resumes by reading the tail. The specimen's last nine records — written the next morning,
  starting with Threading's own `set_session_name` prompt — had none. That is checkable from
  64KB of a 38.9 MB file, in under a millisecond, without starting anything.

## The narrow rule, and why it is narrow

The tempting check is "does the final record carry an ordinal". It is wrong, and measuring is
what showed it: of **1,842 rollouts** on the machine this was written against, **1,818 carried no
ordinals at all** — the older format — and one picked at random resumed perfectly well under the
same CLI that refused the broken one. **23** ended with an ordinal. Exactly **one** was in the
fatal state: numbered, then not.

So `CodexRolloutHealth` asks for the *mixed* shape — the tail contains an ordinal somewhere and
the final record has none. The naive rule would have condemned 98% of the user's conversations.
`TranscriptResumeHealthTests` holds all three shapes so nobody re-derives the naive one.

The repair was confirmed the same way, in an isolated `CODEX_HOME`: the original copy reproduced
the error and exited 1; a copy with ordinals written onto those nine tail records booted the TUI
and stayed up. The conversation was never lost — the file was refusable, not unreadable.

## Four layers

Detection, evidence, refusal and repair are separate and only the first two are provider-neutral.

The execution directory is also a preflight. A project record can outlive a checkout removed
outside Threading; allowing the login shell to discover that spends a session row and loses the
only copy of a fresh opening prompt before the provider writes a transcript. The composer asks
`ProjectLaunchPreflight` before it creates the row and therefore keeps the brief on refusal. The
terminal launch path asks the same check so an existing row gets a durable, named failure instead
of an empty exit-code-1 report from the shell's failed `cd`.

- **`SessionLaunchFailure`** is the record: origin (a process exit, or a preflight refusal),
  exit code, how long it lived, a summary, the bounded captured output, the conversation file,
  and an optional recognised-cause slug. It is `Codable` on `AgentSession`, so what a launch said
  outlives the process, the pane and the app. Nothing here names a runtime.
- **Classification** is `SessionLaunchFailure.looksLikeLaunchFailure`: a non-zero status **and** a
  life shorter than `youngProcessWindow`. Both are required. A status alone catches every agent
  quit with a signal; a short life alone catches a session opened and closed on purpose.
- **`SessionLaunchDiagnosis`** turns the captured words into a sentence the user can act on. Every
  rule is a bonus: the lines are kept, shown and copyable without one, so a CLI rewording itself
  costs a better sentence and nothing else. Rules stay narrow because a *wrong* cause is worse
  than none — a user told the wrong reason stops reading the lines that say the right one.
- **`TranscriptResumeHealth`** is the preflight, dispatching per runtime and answering `usable`
  for every runtime with no such check.

### Where the preflight is asked, and where it is not

In `AgentSessionViewController.launch`, before a plan is built — **not** inside
`AgentLauncher.codexCommand`, and the difference matters. The command builder's only possible
response to a refusal is to fall through to a fresh launch, and silently starting a new
conversation in place of the one the user asked to reopen is worse than any failure it would be
avoiding. Claude's branch has gated `--resume` on `ClaudeTranscript.exists` since the wrong-slug
bug; this is the same question asked one step further, because Codex's failure mode is a file that
exists and cannot be opened.

The same launch boundary asks one live-ownership question before it builds a plan. Codex refuses a
second process for an identifier already held by `codex … resume <id>`, but the failed bootstrap
can exit without leaving useful terminal output; waiting for output therefore produced the generic
“stopped right after starting” record. `.detectableExternalResume` is the measured capability for
both facts — exact resume ownership is visible in argv, and concurrent ownership is a refusal —
and is currently Codex-only.

The process-table walk runs on a user-initiated worker. It takes one kernel snapshot, filters by the
runtime executable before reading argument vectors, and requires the exact adjacent `resume`, id
pair; an id merely mentioned elsewhere in a prompt is not ownership. The main actor rechecks that
the stored session still has the id that was inspected, then either continues through every normal
preflight or records a no-process `.preflight` failure with cause `identifier-in-use`. No argv or
identifier is logged. The existing failure surface says to close the conversation elsewhere and
try again, so selecting the row no longer spends a doomed process merely to discover the lock.

One process that matches that argv contract is deliberately not external: a previous incarnation
of the same Threading row still owned by the local `threading-ptyd` during a local checkout
replacement or failed startup reattach. The exception requires a fresh daemon inventory naming
that session and process ancestry from the matching provider process to the daemon-reported root.
A launch targeting a remote host never uses local daemon ownership. The preflight keeps
scanning after that process, so a second unhosted owner or an owner belonging to another row still
refuses the launch. Unavailable or incomplete host evidence also refuses rather than guessing.

## What the user sees

`LaunchFailureView` replaces the dormant placeholder rather than annotating it, for the reason
`showRecoveryState` already gives about the recovery band: a surface and a placeholder saying the
same thing bury the one sentence that matters. Dormant means "this ended and can be picked up".
This means "this did not start, and pressing the same button will do the same thing."

Both desktop hosts mount `SessionPlaceholderView` for an ended agent session. Its
`DormantSessionPlaceholderContent` now makes the title, detail and action claim from the host's
`supportsResume` and `canResume` facts. A recorded failed attempt keeps its distinct explanation
on macOS; Linux supplies the same shared content once it has a supported failure fact. The host
still owns the decision to launch or resume, and a launch failure still gets the separate
`LaunchFailureView` instead of being presented as an ordinary dormant session.

The output well is the whole point of the component. Selectable (copying it is most of the point),
not editable (the surface must not offer to let somebody change a record of what happened), not
wrapped (a wrapped stack trace stops looking like the thing the terminal showed), scrolling inside
its own container. It hides rather than showing an empty box for a preflight refusal, which never
started a process and has nothing to quote.

A native conversation can also die while a command-shaped opening message is waiting for its
provider catalog. That message returns to the durable conversation draft before the ended surface
hides its composer; if somebody typed during launch, the opening command is restored first and the
newer draft follows it. An unavailable catalog may prevent semantic dispatch, but it cannot turn a
message the start composer already accepted into private, undrainable controller state.

Selection no longer retries. The retry is a button on the surface, which is a decision rather than
a side effect of navigating, and it clears the record first so the gate that sent us there does
not refuse it.

### A missing worktree leads with a replacement checkout

A local Git chat whose execution folder was removed offers **Choose Existing Checkout…** before
Try Again. The session menu and command palette reach the same operation. The source project's
persisted repository identity confines an explicit user choice to that repository; the host does
not guess a destination from a child process's last directory. Managed and automation workspaces
retain their own recovery owners. A move keeps the same chat and provider identifier, copies
Claude's checkout-scoped transcript and subagents, and clears the missing-folder diagnosis only
with the successful ownership transaction. Retry remains useful if the original folder is restored.

This extends the host-only launch-recovery surface. Themes own its controls; checkout validation,
transcript custody, durable identity, and launch remain host-owned. Its presentation is three
fixed actions, O(1) per selection even at 10,000 saved chats. It adds no discovery scan, transcript
render, polling, or per-frame work; the existing picker and checkout coordinator own the chosen
destination and background transcript copy. `MissingCheckoutRecoveryTests` captures the real
window and verifies deleted-worktree → choice → transcript/subagent copy → same-ID relaunch.

### A missing CLI leads with its cure

`executable-missing` is the one cause whose remedy is known and is not "again", so its actions are
their own list (`missingExecutableActions`): **Install <runtime>…** first and primary, then
**Try Again**, then **Copy Details**. The install opens `AgentCLIInstallViewController` — the same
sheet onboarding, the composer's refusal and Settings ▸ Agent tools open — and a run that ends with
the CLI found relaunches the session itself. **Report a Problem…** is left off: nothing in
Threading failed, and offering it invited reports about a tool that had not been installed yet.

`AgentCLIAvailability` checks the selected absolute executable for every local runtime and
refreshes after an installation or selection change. `SessionCoordinator` refuses a composer
send to a runtime the probe proved missing before a row exists, preserving the brief and offering
Install. An unknown answer still launches; a missing or invalid managed receipt cannot fall back
to PATH. [Managed agent installations](managed-agents.md) removes the login-shell and ambient
interpreter dependencies from local client startup. Remote hosts keep their own installation path.

### A refused write must not turn into a desktop-only dialog

The terminal launch bookkeeping used to call `ThemedAlert.runModal()` when saving `hasLaunched`
failed. A remote resume reaches that boundary from a main-queue callback. The nested modal
kept that callback open, preventing the main queue from serving catalogue and resume requests
until somebody clicked the Mac. The 2026-09-12 incident aligned a storage refusal at 20:19:12
with a 325,545 ms watchdog stall; TLS and hosted route preparation still succeeded throughout.

This refusal now takes the ordinary launch-failure path. The controller retains the current
attempt's `launchRefusal`, and the container captures that value before discarding the runtime:
the database that refused the launch can also refuse its diagnosis. This fallback is transient,
not a claim that the failure was saved. No modal needs to be cleared on the Mac or phone.
Remote resume checks persistence before invoking application commands and again on return,
preserving the existing `storageExhausted` or `persistenceUnavailable` REST error. Already-running
sessions remain accessible. An asynchronously discovered refusal still follows the ordinary
runtime startup/exit lifecycle; the REST check does not promise that a later write will succeed.

`TerminalLaunchPersistenceTests` refuses both writes through a real SQLite trigger in the hosted
scratch store. `RemoteServerIntegrationTests` verifies repeated storage refusals and subsequent
catalogue access over real HTTP sockets. These checks cover this application-owned launch alert;
they do not establish remote dismissal of arbitrary macOS permission dialogs.

### The column states its own width, and the pane keeps its own

The column is capped at `LaunchFailureDefaults.wellMaximumWidth` (720) so the well stays a
quotation rather than a document, and it takes a *definite* preferred width rather than a cap,
because a `.centerX` stack given only "no wider than the pane" comes out as wide as whichever
sibling happens to be widest.

That preferred width is a **constant**, and it has to be. It was first written as
`stack.width == self.width - horizontalInset` at `.defaultHigh`, which reads as "stretch the
column to the pane" and is not what a two-way constraint says: with the column also capped at 720,
the only way to satisfy it is to hold *the pane* at 800. `NSSplitView` sizes a pane through its
item's `holdingPriority`, and the session pane deliberately keeps AppKit's default 250 so that it
is the pane absorbing a window resize, with the sidebar and display panel one step above at 260
(`SidebarDefaults.holdingPriority`). `.defaultHigh` beats all of it.

Measured in the running app, with one session in the window failed to launch: the session pane sat
at exactly 800pt through a 2560→1933pt window resize and through the divider, while the sidebar
swelled to 1759pt to take every remaining point, and no drag could widen the terminal. Nothing was
logged, because nothing was unsatisfiable — the split view was obeying a legal constraint that
outranked its own. It read as "the terminal has a maximum width".

**The rule this leaves: pane content states its own measure, and only a `<=` may mention the
pane's width.** `ScheduledSessionPlaceholderView` and `ThemedChartPlaceholderView` were already
written this way; the latter also records why the one *required* ceiling carries no negative
constant (a zero-width construction pass makes `width <= -80` unsatisfiable). The inset sits one
priority step above the column's own measure, so a pane between 720 and 800 spends the difference
on its margin rather than on the column.
`LaunchFailureViewTests.testAWidePaneKeepsTheWidthItWasGivenRatherThanTheColumnsOwn` is the
regression boundary, and it states its host's width at `.defaultLow` on purpose: a fixture that
pins the host at `.required` cannot see this defect at all.

## The same refusal reaches the phone

The gate in `show` is the Mac's answer to "will reopening this start anything": no, and here is
what the agent said. A paired iPhone asks the same question through
`POST /api/session/<id>/resume`, and until 2026-09-20 got a different answer — `202 starting`,
because `resumeRemoteSession` returns true whenever the row exists. Nothing then launched, the
host opened a startup transaction for a surface that was never coming, and the phone held its
opening loader for the whole 60-second deadline before reporting a startup timeout.

The report that found it is the shape of the bug: two taps eleven seconds apart, the first one
launching a Claude that exited 1 after 295 ms (`Agent failed to launch`), the second producing no
Mac-side log line at all, and a person shaking the phone at "Öppnar chatten…" twelve seconds
later to ask why opening was stuck.

So `SessionLaunchFailure.refusingReopen(of:hasLiveSurface:)` is the one predicate, asked by the
pane and by the resume route, and the route answers `409 sessionLaunchFailed` with the record's
`knownCause` as its bounded `detail`. Two things follow from the design above rather than from the
transport:

- **The refusal does not consume the record.** It is still the only account of what the agent
  said, and the person on the phone has not read it yet.
- **Retrying is a separate, explicit request.** `{"retryFailedLaunch": true}` on the same route
  reaches `retryRemoteSessionLaunch`, which clears the record and resumes — the same two steps,
  in the same order, as `relaunchAfterFailure` behind the button on the Mac. An automatic open
  never sets it, because clearing on navigation is exactly the "selecting the row retries it"
  behaviour this subsystem exists to remove.

Current clients send `{"retryFailedLaunch": false}` on an ordinary open as well. The false value
is a capability signal: the Mac may safely return the stored failure because that client can send
the distinct true decision from its button. iOS build 1 predates the body and used an empty POST
for both navigation and **Try Again**; returning 409 to it made the button repeat the refusal
forever. A bodyless request therefore keeps the legacy retry-on-open behavior. This is deliberately
limited to the old wire shape — a malformed non-empty body is rejected, and current navigation
still cannot consume the record.

The refusal and the retry are both journalled (`Remote resume refused`, `Remote launch retried`).
The Mac's journal said nothing whatsoever about the second tap in that report, which is what made
matching "it just spins" to a failed launch an archaeology exercise.

## Reporting

**Report a Problem…** prefills the existing sheet (`ReportProblemViewController` →
`GitHubIssueSubmitter`), and the evidence goes in the **editable** field rather than travelling
alongside as something the user cannot see. Captured terminal output is arbitrary program text;
the one rule enforced about it is that nobody can send it without having been shown it, and the
way to guarantee that is to make it the thing they are looking at and free to cut. The environment
block stays `GitHubIssueEnvironment`'s — safe by construction — and is composed separately, as
[`github.md`](github.md) requires.

**The record says what was launched.** `SessionLaunchContext` is snapshotted when the launch is
planned (`AgentLauncher.launchContext`) and kept on the failure: the runtime and client version,
whether Threading installed it, terminal or native, new or resumed, the permission mode with where
it came from and whether the launch could carry it, the chat's own model, effort and speed,
default or another login, where it ran (project folder, managed workspace and its state,
automation workspace) and the launcher's log. Settings and closed tokens only, never conversation
text. Snapshotted rather than read at report time, because a person who changes the mode after a
failure would otherwise report the new value as the one that failed. One report took a day of
back and forth to learn it was a resumed Codex terminal in Accept Edits on 0.163.0; each of those
facts is now a line of the report. Refusals made before a plan exists take the context the
controller already holds.

The report states its summary once (the body used to repeat it above `report`) and writes paths
under the home folder from `~`, which keeps the account name out of a text a person sends.

## Restoring a managed client update

When the failed launch context names the currently selected managed version and that version
is different from the app's tested pin, the report action becomes **Restore & Report…**. It uses
the shared managed installer in recovery mode, preserving account/conversation files and all
running generations. After restoration it opens the same editable report with the captured
failure, selected version and restored version. Sending is optional; the conversation is not
restarted automatically. The displaced version is blocked from automatic reinstall, persistently.
Remote clients and a failure from a different selected version do not receive this action.
See [managed-agents.md](managed-agents.md) for catalog approval and automatic updates.

## Repair by agent

Offered only for a failure with a named conversation file **and** a cause about that file. A
missing executable and an expired login are real diagnoses with nothing to repair, and an agent
asked to fix "the session won't start" with nothing to work on will still do something, somewhere
in the user's home directory.

The safety property is a boundary, not a prompt:

- **Threading copies the file; the agent only ever edits the copy.** `LaunchRecoveryWorkspace`
  makes a fresh folder per attempt — a retry inheriting the last one's leftovers would hand the
  agent a directory of half-repaired files.
- **The agent never names its target.** `LaunchRecoveryTicket` links a repair chat to the one
  conversation Threading made it for, and `propose_conversation_repair` takes no target argument.
  An agent that decides to be helpful about a different conversation has no way to say so. The
  ticket lives in the repair folder rather than in memory, because a repair can span an app
  restart.
- **The claim is checked.** A repaired file must sit inside the prepared folder and must now pass
  the same structural check that condemned the original. That is not a promise the runtime will
  accept it — it is the strongest thing knowable without starting one, and exactly the assertion
  the agent's work was supposed to make true.
- **The swap is Threading's, and the user's.** `ConfirmationAlert.choose` under
  `.conversationRepairOutcome`, which is `.alwaysAsks(.newQuestionEachTime)`: each repair is a
  different agent's account of a different broken conversation, and "always accept what an agent
  proposes about my conversations" is the setting this deliberately cannot have.
- **The displaced original is kept**, beside the working copy rather than beside the original.
  One write into the provider's directory, with one file: a `before-repair-` sibling left in
  there is a second write into a directory whose contents are not ours to add to, and one the
  provider's own session listing would then have to ignore.

On acceptance the **original row is repaired in place** — same session, same name, same history,
now resumable — and the repair chat is archived. The alternative, letting the repair chat take
over the row, would leave the user talking to the recovery agent's chat rather than the
conversation they asked for.

Afterwards the user is offered the diagnosis as a prefilled report, whether or not the repair
worked: a clear account of a conversation that cannot be saved is worth more than silence.

## What is deliberately not here

- **No automatic repair of the ordinal fault.** Threading knows the shape of exactly one
  corruption today, and shipping a bespoke fixer for it would answer this bug and no other. The
  agent route generalises: it is briefed with whatever the runtime actually said.
- **No live terminal kept on screen.** It was the first design and it is worse: it fights
  `AgentRuntime`'s dormancy invariant, and it dies on app restart. A durable record survives the
  quit, feeds the report and the agent brief, and is what those two need anyway.
- **No new sidebar nesting.** `forkedFrom` is a real Claude fork operation with a transcript
  behind it, and a repair chat is not that. The chat's title names the conversation it is about.

## Remote login access

Remote login preparation keeps a refused Claude Keychain read distinct from a missing or invalid
credential. The refusal uses the wrapping summary, never the unwrapped terminal-output well,
and offers **Open Privacy Settings** before **Try Again**. It names the existing live-usage grant
control and the macOS **Always Allow** choice. Claude and Codex receive separate recovery text;
no login is inferred expired merely because macOS refused access. Credential bytes and OS errors
never enter the failure record. The grant remains an explicit action in Privacy settings.
`RemoteLoginFailureTests` drives the stored refusal and recovery button in the shipping window.
