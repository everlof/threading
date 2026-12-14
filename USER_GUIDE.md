# Threading User Guide

A native macOS app for organizing coding-agent sessions. Projects live in a sidebar on the
left; the selected session's terminal fills the pane on the right.

## Linux Preview

The Ubuntu arm64/amd64 preview supports local projects, saved agents and persistent terminals.
Its shared pane header has `+` for Add Project and `⋯` for Actions; Ctrl+Shift+Space also
opens Actions. The preview still uses a fixed palette and does not include the complete
macOS UI. See the [Linux preview guide](Platforms/Linux/BUNDLE_README.md) for installation,
supported commands and keyboard navigation.
New Session accepts a multiline brief; wheel input scrolls long briefs, Return adds a line,
and Super+Return starts the selected agent.
The permission choice inside the brief starts at Manual. Choose another mode or Use Agent's
Setting before starting; the choice is saved with that session. Codex's Plan choice prevents
writes but does not instruct the agent to produce a plan.
The model/effort choice reads the selected account's available models. The marked default row
and Auto keep the agent's own settings; explicit choices are saved with the session and restored
when it resumes. Switching accounts clears those choices without changing the brief. A missing
Codex model cache leaves the choice disabled and lets the CLI choose its defaults.
Tab and Shift+Tab reach the project and identity choices, editor, model/effort, permissions and
submit button. Space or Return opens a focused choice; Escape closes it. In the model grid,
arrows skip unsupported combinations and Home/End or Page Up/Down reveal distant rows.
Those navigation keys move within the brief when the editor has focus.

The Intel alpha has a [Swedish test guide](Platforms/Linux/ALPHA_README.md) and an installed-package
acceptance lane for Ubuntu 26.04. Packages include `run-diagnostic.py` to launch with bounded
rotating logs and `collect-diagnostics.py` to create a local support report. Log excerpts require
`--include-logs` and should be reviewed before sharing; nothing is uploaded automatically.

## First Launch

A fresh install opens a short walkthrough instead of the main window — four pages, all
optional beyond the first click:

1. **Appearance** — pick the app's look from every built-in theme. The walkthrough itself
   restyles the moment you click a tile, and everything is changeable later under
   **Settings ▸ Themes**.
2. **Agents & Accounts** — the complete supported roster: Claude Code, Codex, Grok, Cursor,
   Antigravity, and OpenCode. Claude Code and Codex can add and switch isolated logins here. Grok
   uses its terminal login, Cursor uses the Mac login created by `agent login`, Antigravity uses the
   Google login you sign in with the first time you run `agy`, and OpenCode owns provider
   sign-in through `/connect`. Existing managed logins each have the same enable switch as
   **Settings ▸ Agents & Accounts**. The page also checks the selected client installations.
   One is enough to start chatting. **Install…** downloads a verified version into Threading's
   own folder after you press **Install**. All six clients work without a global Node.js or npm
   installation. Your account logins and conversations stay where they are. The current managed Cursor
   client requires macOS 13.5 or later. To use an existing
   client instead, choose it under **Settings ▸ General ▸ Agent tools ▸ Options…**.
3. **Conversations** — chats you already have on disk, one list newest first, with the last
   two days pre-checked. Importing creates a project for each checked conversation's folder
   implicitly and adopts the conversations so they resume in place; **Skip for now** leaves
   everything where it is — each project's composer offers the same import later.
4. **Notifications** — what Threading would notify about, disabled until you press **Enable
   notifications** and macOS asks its own question. Skipping is fine: Threading will ask the
   first time there is genuinely something to say.

Closing the walkthrough quits the app and it returns on the next launch; finishing it opens
the main window. **Settings ▸ Advanced ▸ Welcome Tour** offers it again in two ways: **Show
Again…** opens it immediately over the running app, and **Clear Flag** makes the *next launch*
open with it — the true first-launch experience, main window held back and all.

## Opening Threading When It Is Already Open

Only one Threading may run at a time: two of them share the same projects and sessions, and
whichever saved last would silently overwrite the other. Opening a second one therefore does not
start a second app — but what it does instead now depends on what the first one is doing.

- **The one already running is fine.** It comes to the front and the copy you just opened leaves
  without saying anything. This is the ordinary case, and it is what double-clicking the Dock icon
  or the app in Finder now does.
- **It has stopped responding.** If the running Threading has not answered for half a minute,
  you are told so and offered **End It and Continue**. Taking it ends that copy outright, so
  anything it was in the middle of is lost, and the copy you opened starts in its place with your
  projects and sessions intact. **Quit** leaves everything as it is. Return is on Quit, and the
  question cannot be switched off.
- **Nothing is running, but the state is still locked.** A Threading that was killed rather than
  quit used to leave its agent processes holding the lock on your projects, so every relaunch was
  refused with nothing to switch to. That no longer happens to processes started by this version,
  and where it does happen you are told what is holding it and offered **End Them and Continue**.
  Ending them loses whatever those agents were in the middle of.
- **Threading cannot tell.** If the running copy is too old to say who it is, nothing is ended:
  you get the plain "Threading is already running" notice and this copy quits. That is deliberate,
  and it is the same answer this has always given.

When the copy holding your sessions is not the one you opened — a development build, or a copy
still sitting in a Downloads folder — the notice names the path it is running from, which is
usually the whole explanation.

A copy that had to be ended did not quit cleanly, so the launch that replaced it treats it as
such: sessions are not relaunched automatically that once. Open the ones you want from the
sidebar.

## Layout

One window. The sidebar runs the full height on the left, listing projects and their sessions.
The terminal fills the rest, under a header naming the project and session currently shown.

A third pane opens on the right when an agent displays something the terminal cannot render.
See [Display Panel](#display-panel).

Drag the divider beside the chat to give the browser or display panel more room. At narrow
widths, the header shortens its account summary and chat title while keeping the action buttons
available. Hover or click the usage ring to see the full account reading.

There is no title bar — the window controls sit over the top of the sidebar. That is also as
narrow as the sidebar goes: drag its divider and it stops where those controls end, and pushing
on past that stop closes the sidebar altogether. **⌘S** brings it back, as does the sidebar
button beside the traffic lights. You can also pause at the far-left window edge to reveal it
temporarily; move into the sidebar to navigate normally, including its menus and popovers, and it
hides shortly after you leave.

Widening has no fixed limit — the sidebar takes whatever the terminal beside it can spare — and
the width you leave it at is the width it opens at next launch.

## Concepts

**Project** — a folder you've added. Named after its git repository when there is one, with
the current branch shown beneath.

**Session** — one Claude Code, Codex, Grok, OpenCode, Cursor, or Antigravity conversation running inside a project. A session
outlives its terminal: when the agent exits, the terminal closes but the session stays in the
sidebar so you can resume the same conversation later.

**Terminal** — a standalone shell in the sidebar, for work that does not belong to a chat. Its
row, name, directory, branch and theme survive relaunch; its process and scrollback do not.

**Account** — a distinct agent login. If you have more than one, each is offered separately
when creating a session. See [Accounts](#accounts).

### Automations

Projects with saved automations have an **Automations** row showing their count. Empty projects
add no sidebar row; choose **Automations** from the project's ⋯ menu or **View → Project
Automations** to open their empty list. Create and edit there with the project locked. Save writes versionable project files; Review &
Activate approves the exact files and local permissions. Pause, Run now and Open configuration
folder are available on the automation's page. **View → All Automations** (or the sidebar's bolt
button) opens **All automations**, which groups definitions by project and adds **Remote**. A
project's page has its own **Sources** tab listing the event sources its automations wait on, with
the same Review & Approve…, Pause/Resume and Run now buttons. When an event automation's source
needs approval, is paused, changed since approval, failing or not being checked, the project page
opens with a **Needs attention** row naming the source and the automations waiting on it, and the
automation's own page shows the same row; its button opens the fix (**Review & Approve…**,
**Resume**, **Reconnect**).

Project files live in `.threading/automations/<id>/`: `automation.json` (format version 1),
`instructions.md` and declared scripts/templates. IDs use lowercase letters, numbers, `-` and
`_`; references are relative files without `..` or symlinks. The host references `{{project}}`,
`{{workspace}}` and `{{resources}}` name the checkout, local automation data and verified scripts.
For shell arguments containing spaces, quote the reference in your instruction or permission rule.

**Automation workspace** runs a direct task in `.threading/local/automations/<id>/`, while its
chat belongs to the original project. It can run with uncommitted product work. Tasks editing the
product checkout still use its ordinary checkout or managed-worktree policy. File changes pause
future runs until you review and activate the new revision; missing/invalid files show a blocking
reason. Running tasks keep the scripts from their verified revision. Other worktrees show the
checkout that owns the schedule. Activating there explicitly transfers that ownership.

Version `.threading/automations/` and `.threading/.gitignore`. The latter ignores `/local/`.
Before resetting a computer, copy `.threading/local/` separately: processing state, sent receipts,
reports and data are not in Git. Close Threading before copying its app data for run and chat
history, and back up the agent's conversation archives for resuming provider sessions. Git restore
discovers drafts; restore the agent login, SSH access and separate
provider secrets, choose any local event source, then review and activate. Existing database-only
automations continue working and are labelled **Saved locally on this Mac**.

**Automations** in the sidebar runs saved tasks on a schedule or when a connected event arrives.
Choose **New automation**, give the task a name and instructions, select its project, agent and
permissions, and choose daily, selected weekdays, weekly or an interval. The named time zone
stays with the schedule across daylight-saving changes. Saving leaves it paused; review and
activate it when ready.

Each automation's row shows whether it is **Active**, **Paused** or a draft, when it runs, when it
runs next and how its last run went. **Details** opens the automation's own page: **Pause** or
**Resume** (or **Review & Activate** for a draft), **Run now**, **Edit…** and **Delete…**, the exact
settings a run uses, the full instructions, and its ten most recent runs. A run's **Details** shows
its result, timing, changed files and tests; **Open chat** goes to the conversation it ran in.
The back button returns to the list you came from. Account lists the selected agent's logins and marks
signed-out logins. Model and Reasoning effort use that login's agent catalog, with **Default**
first. Effort choices follow the selected model. A saved model or effort the catalog does not list
stays in its menu as **Custom**, and a saved login that is no longer on this Mac as
**Unavailable**; you can switch away and back to either while the saved agent is selected. The editor groups its fields into Task, When, Agent,
Permissions and After a run, and shows only the fields the chosen schedule uses.

Choose **Skip missed runs** or **Run once on return** for offline periods. A schedule never replays
a backlog, and another occurrence is skipped while its previous run is active. A run that cannot
start — for example because its project has left the sidebar — is shown as needing attention
rather than started later. Local schedules
can ask the background listener to open Threading while the Mac is awake and logged in. A
sleeping Mac cannot run work; its saved missed-run policy applies when it returns.

**Archive successful runs** files the conversation away after a successful report and completion
of the agent's turn. Its result remains in **Activity**. Failures and requests for your attention
stay visible. Deleting an automation stops future scheduling and preserves its history.
An event run still waiting for quiet hours or a free slot when you edit or delete its automation,
or delete its source, is marked **Suppressed** in **Activity** with the reason; pausing keeps it
waiting until you resume. One automation's backlog never holds up another automation's runs.

**Runs in** chooses where a run's conversation appears: **Chat**, Threading's own view, or
**Terminal**, the agent's own terminal interface. Either way a run never stops to ask: Threading
answers its permission questions from the automation's rules, and the approval sheet shows which
you chose. Claude can use its terminal for every mode except **Assess, then fix if
straightforward**; Codex only for **Read-only task** and **Assess only**, because Threading can
answer its edit approvals only in Chat. Once a run has finished, its terminal asks you its own
permission questions again.

**When the limit is reached** (beside **Runs in**) chooses what a run does if its account runs out
of usage partway. **Follow Company**, the default, lets the run's chat do what any chat on that
account does: its checkout's choice, then its account's company, then Settings. The run stays open
while the chat is moved to another account or waits for a reset, and it ends when the chat ends,
when Threading gives up, or at the run's maximum runtime. **Stop** ends the run at the limit and
leaves its chat where it is.

Tasks can be read-only or permit local edits and tests. Event rules also retain **Assess only**
and **Assess, then fix if straightforward**. Tasks changing product files use a clean project
checkout or an isolated worktree. A run's isolated worktree is kept afterwards for you to review,
except when **Archive successful runs** files a successful run's chat and the worktree holds
nothing to review — no uncommitted change, and no commit the branch it started from lacks. Then
it is removed with the chat. Automation permission does not include pushing, deployment or source write-back.
**Sources** connects the Sonda review-required feed with a scoped API key held in Keychain. Its
**Background listener** row says whether the listener that checks sources is running. When it is
not — waiting for approval in Login Items, refused by macOS, or stopped — the row says why and
offers **Open Login Items…** or **Restart Listener** where that helps, and every source it would
check reads **Not checked** instead of its last result. It reads **Off** when no source or schedule
needs it yet; Threading starts it on its own when one does.

**Probe sources** on the same page run your own programs on a schedule — an IMAP check, a feed
reader, a script that watches a folder — without starting a model. A probe reads
`{"cursor": …, "limit": …}` on stdin and prints one JSON line per event and then one cursor line
(the contract is in `docs/feature-drafts/portable-trigger-sources.md`). **New Probe…** asks for its
executable, an optional script (which becomes the first argument), further arguments, environment,
secret names and when it runs — the same **Repeat** choices as an automation: daily, selected
weekdays or weekly at a time in a time zone, or a fixed interval. Saving leaves it paused. **Review & Approve…** shows the exact files,
their SHA-256, the schedule, environment keys and secret names, and says plainly that the probe
runs unsandboxed with your account's authority; approving enables it. **Secrets…** stores secret
values in your login keychain, where only Threading and its background listener can read them
without asking — they are handed only to the probe's environment and never shown again.
**Run now** asks for one poll immediately; **Pause** and **Resume** stop and restart its schedule.
**Delete…** stops it for good and removes it from the page; the events it reported and the runs
they started stay in **Activity**, and its files and Keychain secrets are left alone.
Threading checks the hash before every run: if either file changes, the row says **Changed since
approval** and nothing runs until you approve the new content. Any edit needs approval again. A
probe's events arrive as `probe.event` with the fields it reported, so an automation's conditions
match them like any other source. An agent may write a probe and draft its source through
**manage_automation**'s `draftSource`, but only you can approve or enable it.

Agents can use **manage_automation** to list, inspect, create, edit, enable, pause, run, delete and
read results when you ask. Enabling or running always shows you the exact settings first and
waits for your approval. Changes name the current revision so an old editor or agent cannot
overwrite newer instructions. Automated runs themselves cannot reconfigure automations.

**Remote** connects to an already installed controller on a configured SSH host. Enter its
absolute executable and database paths. Remote tasks name a worker already configured on that
host, and the VPS supervisor owns the schedule and execution even when your Mac is offline.
The same agent tool supports these remote operations once you have connected the host here; it
always uses the paths you saved. **Enable**, **Run now** and **Delete** ask before acting.
Connecting does not install a controller or start its supervisor. A remote run is archived only after work completes, result delivery is
confirmed and its process has stopped; its history remains available.

**Agent usage…** on the Remote page opens what that host's workers spent, read from the host's own
ledger: choose a worker, then **By day**, **By task**, **By trigger**, **By mail chain** or
**Receipts** over 7, 30 or 90 UTC days. Each receipt says whether its transcript was read
completely; partial, failed and unavailable receipts are marked, because their spend is missing or
short. Receipts are read a few hundred at a time — **Read more receipts** continues. **Edit
budget…** sets the worker's daily budget in tokens (uncached input, cache writes and output; empty
for no limit) after a confirmation naming the worker, the host and the new limit. At the budget
the host starts no new executions for that worker; running ones are never stopped.

### Manager sessions

A **Manager** is a normal chat with user-granted authority to coordinate other chats in one
project. Start one from a project's **+ ▸ New Manager…**, or choose **Manager** in the composer's
role chip. The composer explains the role, asks for a brief, and labels the action **Start
manager**. To promote an existing chat, open its row menu and choose **Make Manager**; Threading
shows the exact authority before applying it. A paired iPhone that may manage sessions can start
one too: the New session screen's centre line reads **Agent in …**, and choosing **Manager**
there asks for a brief instead of a task — the Mac confers the same project grant the template
does. A phone paired with a Mac that predates this offers no role.

A manager can read project chats and account usage, start or resume native chats, adopt existing
chats, move an idle child to an eligible login, finish a managed workspace, archive or rename an
idle child, and subscribe to child state changes. Its **Chats** tab lists the fleet from
Threading's durable supervision record — title, activity, brief and latest event — so it survives
context compaction and app relaunch. The sidebar and pane header mark the manager; hover cards say
**Manages …** or **Managed by …**. A manager-initiated account move leaves an Undo notice, and an
archived child keeps **by <manager>** attribution under Settings ▸ Archived.

Authority is enforced by Threading, not by the manager's prompt. Working chats cannot be archived
or moved, dormant terminals cannot be resumed unattended, user-defined account limits remain in
force, child plans cannot exceed the manager's permission/workspace caps, and all operations are
audited and bounded. Regular chats do not see the Supervision tools and retain their existing
project messaging plus self-only lifecycle tools.

Choose **Revoke Manager Role** from the chat's row menu to remove the extra authority immediately;
the conversation stays. **Settings ▸ Tools ▸ Supervision** is the global master switch — grants
remain stored but inert while it is off — and **Settings ▸ Advanced ▸ Revoke All…** removes every
manager grant and releases all supervised chats.

Archiving a managed chat yourself, from the sidebar, the iPhone or anywhere else, ends the
manager's responsibility for it. It no longer counts toward the manager's chats or shows in its
**Chats** tab. Archiving a manager releases the chats it managed; restoring it brings back the role
but not those chats.

### Subagents

Any chat can hand part of its task to another agent, on any provider: Claude can ask Codex for a
second opinion, or start a Cursor chat on a piece of work while it carries on. The agent does this
itself with `start_subagent`. No Manager role is needed; that role is for coordinating *other*
chats, and a subagent belongs to the chat that started it.

A subagent is an ordinary chat **nested under the one that started it** in the sidebar. It keeps
its own agent's icon, since it may run a different provider; the hover card says **Subagent of
…** with its brief. You can open it, read along, type into it or stop it like any chat. It runs
on its own login and counts against that login's usage.

Subagent rows have a branch connector even with **Compact Tree** enabled. Their parent shows
the number of subagents; when folded, it summarizes children working or waiting for attention.

A subagent runs in Threading's native chat by default. A **Claude** subagent can instead run in
its own terminal — Claude Code's own TUI — when the parent asks for that. The parent can also
name an existing **worktree** of the same repository for it to work in; the subagent is then
filed under that checkout in the sidebar (Threading adds the checkout if it is not there yet),
and it is still the parent's subagent, counted, stopped and archived with it.

A subagent starts in the **permission mode its parent is running in right now**, including a
mode you switched the parent to with Shift+Tab, so a parent in Auto starts helpers that can work
for hours in Auto without waiting for approvals. Its model and effort follow the parent's on the
same provider unless the parent names others.

A subagent on its parent's provider and account starts without an extra account question.
Another account or provider requires **Approve and Start** in the parent chat. The card names
the exact account and model, shows its usage windows, reset times, your limits and the reading's
timestamp, and offers **Refresh Usage**. You can choose another enabled account of the same
provider directly in the card; its usage refreshes before you approve. When included usage is
exhausted but the provider reports purchased credits, the card shows the balance and offers
**Approve with Credits**. This may spend those credits for this start; your own account limits
still apply. Unknown, failed or old readings cannot be approved; providers without usage
reporting say so explicitly. A Claude login nobody has used for hours has only an old reading,
so before a start Threading asks that login's own Claude CLI for its usage. No message is sent
and nothing is spent, and an idle login you approved still starts. “Best” is resolved to a specific account before you decide.
Approval covers only that start and the account you chose; **Deny** starts nothing. The card
cannot be approved by another agent or by the provider's automatic permission mode. Pending
requests expire after five minutes and are cancelled when the parent's turn or session ends.
A terminal parent shows the same controls in a confirmation naming the parent.

With companies switched on, a subagent starts inside its parent's company. When the parent's
account belongs to a company that switches accounts, a subagent that names no account starts on
the company's account with room for the subagent's model (the next one in the company's order,
or the one with the most room), not on the parent's own account, which may be the one that ran
out. It needs no **Approve and Start**: switching accounts on a company is your consent for
Threading to use its accounts. **Best** only chooses among the company's accounts. A subagent on
another agent still asks, proposing the company's account for that agent. With the company's
**Start new work on another agent** on, a subagent that named no agent starts on another of the
company's agents once every account of its own agent is out.

A chat's **Permissions** tab (the panel's **+** menu, or the command palette) decides each login
ahead of time under **Accounts for child chats**. **Allow this account** lets that chat's future
subagents start on it without the card, up to the permission ceiling you choose, until revoked or
for 24 hours. **Block this account** does the opposite: the chat's subagents and managed chats are
never offered that login, never get it as “best”, and cannot ask you for it — a start naming it is
refused without a card. A block wins over a company too: its subagents never start on that login. You can block the chat's own login too. **Unblock this account** returns
the login to the ordinary rule. Every decision belongs to that one chat.

When a turn its parent started finishes, Threading sends the subagent's final reply back to the
parent as **mail from the subagent**. The parent is told mail is waiting and reads it when it can,
so the reply never appears in the parent's conversation as if you had typed it. A turn *you* type
into the subagent is between you and it, and is not sent back.

When a subagent runs out of usage, it is carried on like any chat (see
[Limit recovery](#limit-recovery)), and its parent hears what happened from Threading, not from the
subagent. Paused to wait for an account to reset, the parent gets one mail naming the subagent,
the account it waits for and when it continues. Moved to another account, nothing is sent: it
carries on and its reply comes back as usual, because the **continue** Threading types counts as
Threading's, not yours. If Threading cannot carry it on, the parent gets one mail saying why. A
parent watching it with `watch_session` hears that it is paused at its usage limit, never that it
finished.

Threading keeps this bounded, whatever the agent's prompt says:
- **Limits:** a chat may have at most four live subagents and start at most six in ten minutes.
- **One level:** a subagent cannot start subagents of its own.
- **Permissions:** a subagent may never be more permissive than the mode its parent is running in.
- **Your limits still apply:** your account limits and the parent's curfew hold for subagents too.

The parent can **stop** a subagent's turn in the middle — Stop in its chat, Escape in its
terminal — and keep the subagent open for a corrected brief, or **archive** it while it is
working, which stops it first. A turn *you* typed into a subagent is yours: the parent can neither
stop it nor archive the subagent until it settles.

Archiving a chat archives its subagents with it, and **Undo** brings them all back. A subagent
needs a surface that hands Threading its final reply — the native chat, or Claude's terminal,
whose Stop hook carries it — so a runtime that only has a terminal here (OpenCode) cannot be one.
**Settings ▸ Tools ▸ Subagents** switches the whole feature off.

## Projects

### Adding
- The **+** at the top of the sidebar, beside the arrangement control — offers **Start New
  Project…** (name a new folder and Threading creates it), **Use an Existing Folder…**, and,
  below the separator, **New Scratchpad**
- **Project > New Project…** — create the folder from scratch
- **Project > Add Existing Project…** (Cmd+Shift+N) — choose a folder that already exists
- Drag a folder onto the sidebar, or onto the app icon

Adding a project selects it, opening its composer so the first session is configured like
every other one. Starting a new project never replaces anything: if a folder with the chosen
name already exists, it is adopted as-is.

### The scratchpad
Somewhere to start typing before you know where the thought belongs. **+ ▸ New Scratchpad**
opens a chat that is not about any project — no folder prompt, no naming step — and its row is
pinned to the top of the sidebar, above your checkouts.

It is backed by a real folder, because an agent has to run somewhere: `~/Threading/Scratchpad`,
made the first time you start a scratchpad and not before. Threading runs `git init` in it and
seeds a README, so Git Review, the diff view and the commit graph all work on your notes, and
nothing you write there is lost track of. Files an agent writes land in a folder you can find in
Finder rather than inside the app's storage.

The folder is deliberately **outside** Threading's own storage: Reset Everything does not touch
it. Move it under **Settings ▸ Chats ▸ Scratchpad** — *Choose…* picks the folder to keep it in
(the scratchpad itself is always named `Scratchpad` inside your choice) and *Use Default* puts it
back. Moving it takes your chats with it; the sidebar row is the same row afterwards.

There is one scratchpad. To keep separate running threads, start several chats in it — they sit
under the pinned row like sessions under any project.

### Repositories, worktrees and monorepos
A project is a **folder**, not a repository — because a repository can have several checkouts
at once, each on its own branch.

Every folder you add that belongs to a git repository sits under that **repository's own row**,
labelled with its branch. The repository row carries the icon and the folder path; the checkouts
under it carry the branches:

```
▾ sonda                 ← the repository — icon and + live here
  ▾ develop            ← main checkout
      ✦ Claude Code
  ▾ feature-auth       ← worktree
      ✦ Claude Code
```

This is the same shape whether the repository has one checkout or five, so nothing moves under
your pointer as you add and remove worktrees. A folder that is not in a git repository has no
repository to sit under and stays a plain row on its own.

If an added checkout is removed from disk or loses its Git metadata, it stays under its last
verified repository. A warning mark on the checkout row identifies the unavailable path; its
chats remain listed there, but the missing folder is not a place to run them. For a checkout
saved before Threading remembered repository membership, use **Group Under Repository…** in its
project menu and choose a repository already in the sidebar. This changes the grouping only.

**+ on a repository row** starts a chat, manager or terminal in that repository's main checkout,
and — under a line, because it is the one item that makes a place rather than using one — offers
**New Worktree…**. That creates a worktree on a new branch and adds it as a checkout under the
same repository, which is the only place in the sidebar it can be done from.

**Collapse a repository row** to fold the whole repository away, checkouts and chats together.
That stays folded the next time you open Threading; the row then says how many checkouts it is
hiding.

**On a paired iPhone** the list is flat — there is no repository row — so the checkouts of one
repository are ordered together instead: the repository's main checkout first, under the name you
gave it, then its worktrees directly beneath. A worktree is named after its directory, so without
this a checkout of a project you renamed would file itself somewhere else in the alphabet
entirely. Projects outside a repository keep sorting by name among them.

Other cases:
- **Monorepo package** — adding `mono/packages/api` names the project `api`.
- **Submodule** — treated as its own repository, since that is what it is. Submodules are
  usually pinned to a commit rather than a branch, so the popover shows no branch.
- **Subtree** — merged content with no marker of its own, so it behaves like any subdirectory.

**Hover a session** to see everything about it — its full title (the sidebar truncates long
ones), which agent and account it runs, the folder it runs in, the current branch (and
worktree name, for a linked worktree), and whether it is working, running, or dormant. The
branch is not shown on rows themselves: a checkout's branch changes and one repository can
have several checkouts at once, so stating it as an identity would be misleading. A checkout under
a repository row is the exception, named by its branch, since that is what tells the checkouts of
one repository apart. A quieter `[worktree path]` follows the branch on the same row;
your home directory becomes `~`, and hovering the path shows its full location.

Because a checkout row already states its branch, chats on that branch sit directly under it
rather than gaining a branch heading that repeats the row above. Chats that ran on a branch the
checkout has since left keep their heading — that heading is the only thing saying they are not
on the branch the row names.

The branch is re-read whenever a session finishes working, so an agent switching branches is
reflected the next time you hover, without you refreshing anything.

### Grouping sessions by branch
Within a project, chats and standalone terminals on the same branch gather under a quiet branch
heading. A heading first appears when some branch has more than one row — and from that moment
every row with a recorded branch gets one, so the tree is either fully flat or fully
labelled, never a heading beside a bare row whose branch you cannot see:

```
▾ sonda
  ▾ feature-auth
      ✦ Claude Code
      ✦ Claude Code 2
  ▾ fix-hover-state
      ✦ Codex            ← alone on its branch, labelled once any branch groups
```

A project where every session sits on its own branch stays flat — the extra level never
appears without earning its place. So does a project whose chats and terminals all ran on **one**
branch: a heading tells branches apart, and with a single branch it would only repeat the same
name over every row. The branch is still on each row's hover card. **Headings for Lone Branches** turns the second half of
this rule off, returning lone branches to the project level; sessions with no recorded
branch always stay there.

Each session remembers the branch of the checkout it runs in: recorded when the session is
created, updated each time it finishes working, and — by default — **kept in step while the
session sits idle**. Switch the checkout's branch anywhere — in another session, in the
shell drawer, in a terminal outside Threading — and every session standing in that checkout
follows, because that is the branch any of them would resume onto. **Settings > Sidebar >
Follow the checkout's branch** turns this off; sessions then keep the branch they last ran
on until they next run, filing old conversations under the branch they actually happened
on. Either way, the hover popover shows the session's recorded branch.

Branch headings collapse like projects do, showing a count of what they hide.

The grouping can be toggled from wherever you notice it, not only from Settings:

- **The arrangement control at the sidebar's top** — see
  [Arranging the sidebar](#arranging-the-sidebar)
- **The View menu** — **Group Sessions by Branch** (Cmd+Ctrl+B) and **Headings for Lone
  Branches** (Cmd+Option+B), both rebindable in Settings ▸ Keyboard
- **Hover a branch heading** — a small gear fades in at its trailing edge, opening a menu
  with both grouping toggles (checked when on) and **All Settings…**
- **Right-click a project row or a branch heading** — the same toggles sit in the context
  menu, with checkmarks showing the current state. A branch heading's menu leads with
  **Copy Branch Name**, which puts the branch's name on the clipboard
- **Settings > Sidebar > Group sessions by branch** — the persistent home of the setting

### The sidebar's top and bottom
The band at the top of the sidebar carries the app's brand at its left — the Threading mark,
which stitches itself in when the app launches (skipped under Reduce Motion), beside the
app's name — and three quiet controls at its right: the arrangement control described below,
**+** to add a project, and **×** in the corner, which hides the sidebar — the same collapse
as **⌘S** and the toolbar's sidebar button, either of which brings it back. Both the brand
and **Settings**, at the sidebar's bottom-left, sit on the same left margin as the rows
between them, icon and word.

A build that is not a release names itself beside Settings: a quiet **NIGHTLY**, **BETA**
or **DEV** mark, so a screenshot or a bug report always says which kind of build produced
it. A release build shows nothing there. **Hover the mark for the whole build**: what the
abbreviation means, then the version and build number, whether it was compiled Debug or
Release, when it was built, the macOS version and the architecture — everything a bug report
usually asks for, in one Help Tag. The exact version stays out of the chrome; it is here on
hover, and on the About window.

At the other end of the same band, a **speaker** is the app's silence switch: one click stops
every sound Threading makes — notification alerts and the terminal bell alike — and a second
click gives both back exactly what they were set to, since the switch changes no sound
setting. The ordinary speaker becomes slashed while it holds, and the button is filled rather
than quiet, so a silent app always says so on screen. It is the same state as **Settings ▸
Notifications ▸ Silence** and the **Threading ▸
Silence Sounds** menu item (⇧⌘S); all three follow each other, and the choice survives a
relaunch. See [Notifications](#notifications) for what it does and does not silence.

The mark answers the pointer: it lifts while the pointer is anywhere over the brand row, and
a click turns it one sixth of a turn — the mark has six strands, so it lands back on itself.
Nothing is opened by the click; the brand names the window rather than pointing anywhere.
Both are skipped under Reduce Motion. A theme can restyle the whole row — its own logo, its
own wordmark, a band of colour behind it, even a gradient, image or moving particles behind the
list, and a logo that tilts, pops or fizzes — see [Themes](#themes). An extension
can put a picture or a live, animated surface beneath the list as well, above the theme's own
gradient and below every row; Threading keeps it at most 60% opaque, never faster than 30 frames
a second, still while the window is hidden and under Reduce Motion, and nothing in it can be
clicked. Disable the extension and the theme's own sidebar is exactly what was underneath. An
extension that ships a theme can keep its backdrop to that theme, so choosing another theme
takes the backdrop away too.

Classic Player uses that slot as a tiny workload analyzer instead. Its two-digit reading is the
number of agents working anywhere in Threading; **MAX** means at least one is using the highest
effort its provider offers. The seven bands keep a quiet level for the active count, jump on
meaningful new output and tool activity, then settle again. They do not measure tokens or CPU.
With Reduce Motion the same reading is shown as a still frame.

### Arranging the sidebar
The arrangement control at the sidebar's top opens the sidebar's view
options in one menu: how the tree presents (**Group Sessions by Branch**, **Headings for Lone
Branches** — disabled while grouping is off — **Compact Tree** and **Show Five Chats per
Project**), then how sessions sort:

- **Sort by Order Added** — the order sessions were created in
- **Sort by Recent Activity** — the most recently used session first; the default, and the order
  the iPhone app lists chats in
- **Sort by Name** — alphabetical, case-insensitive
- **Sort by Type** — chats and standalone terminals in separate stable groups

Below the orders, the same menu offers that order's two directions, named for what the order
actually sorts by rather than "ascending" and "descending": **Oldest First** or **Newest
First** for Order Added, **Most Recent First** or **Least Recent First** for Recent Activity,
**A to Z** or **Z to A** for Name. Picking a different order starts it at its own natural
direction, and Type offers **Chats First** or **Terminals First**. A reversal made about names is
not inherited by a sort about dates or row kinds.

The order and its direction are also in **Settings > Sidebar > Sort sessions by** and **Sort
direction**. To put the newest chats on top under Order Added, pick **Newest First**.

Grouping, sorting, direction, Compact Tree and Show Five Chats per Project are saved automatically
and restored when you restart Threading.

A pinned session carries a filled pin beside its title and leads the list under every order and
either direction — pinning is a stronger statement than any sort, and reversing reverses the
sort rather than the list. Sorting rearranges branch groups too: a group sits where its first
session would.

**Compact Tree** (off by default) trades indentation for a narrower list: every row —
project, branch heading, session, side chat — starts at the same left edge, with the
disclosure triangles in a slim gutter before it. Where one project ends and the next
begins is said vertically instead: extra air above each project and a subtle rule between
them, while the type keeps carrying the levels the way it already does. Nothing else
changes — grouping, sorting, expansion and every row action work the same. Toggle it from
the arrangement menu, **View ▸ Compact Tree** (rebindable in Settings ▸ Keyboard), or
**Settings > Sidebar > Compact tree**.

**Show Five Chats per Project** (on by default) keeps a long project short, the way the iPhone
app's dashboard does: each project lists its first five chats in the current order, then a
**Show 5 more** row. Pressing it shows five more, a second press five more again, then **Show
remaining (N)** shows the rest and the row becomes **Show fewer**, which folds the project back to
five. Side chats count with the chat they were forked from. While chats are folded away, the row
also says how many of them need attention or are working. The chat you have open is never folded
away: selecting a chat further down — from a notification, search or the palette — opens the
project just far enough to show it. Terminals always show. The Snoozed list is never shortened.
Every project starts folded to five when Threading opens. Turn it off from the arrangement menu,
**View ▸ Show Five Chats per Project** (rebindable in Settings ▸ Keyboard), or **Settings > Sidebar
> Show five chats per project**.

Whichever tree you keep, the list tightens as you narrow the column. Drag the divider in from
the width the app opens at and the step between levels closes along with the space on either
side of a row and the selection behind it, so the space goes to the titles instead of the
structure around them. It happens by degree rather than at a threshold, it is fully closed by
the time the divider stops, and drag back out and the list opens up again.

Rows move rather than blink. A session that starts fades in while the rows below it slide down,
one that is archived or deleted takes the gap with it, and a row that changes place — a session
hoisted to the top under Recent Activity, or gathered under a branch heading — travels there.
Under Reduce Motion every row simply arrives in place.

### Choosing a navigator

An enabled extension can replace the complete list area with another navigator: a project
outline, activity inbox, lifecycle view, grid, or a composition with its own host-rendered search
and filters. Choose it under **View ▸ Navigator**. The choice is remembered, while **Native**
always returns to Threading's built-in project and session list.

Host-evaluated navigators can include the complete matching session catalogue, even in a large
workspace. Threading keeps the ordering as lightweight data and creates row views only around the
visible part of the list, so an extension does not have to cut its sidebar off at 1,000 sessions.

The extension changes only the column's interior. Threading still owns the divider, collapse
behavior, theme, accessibility, keyboard focus, and project/session navigation. If the selected
extension stops, reloads, or returns an invalid view, the visible column immediately returns to
Native; the extension can be selected again after a valid process generation registers.

### Project icons
Every project row carries an icon: the project's own mark when one is known, a **generated
tile** — the project's initial on a colour hashed from its name — until then, so projects
tell apart at a glance from the moment they are added. Threading finds the real mark itself —
no agent involved, no usage spent — by looking, in order, at:

1. **The checkout's own files** — `favicon.*`, `apple-touch-icon*`, `icon.png`, `logo.png`
   at the root or in conventional folders (`public`, `static`, `assets`, …), and an Xcode
   project's `AppIcon.appiconset`. Dependency folders such as `node_modules`, `vendor` and
   `Pods` are deliberately skipped — their favicons belong to other people's projects.
2. **The GitHub organisation avatar**, when the repository's `origin` remote points at a
   GitHub org. A **person's avatar is never used**: every repo a person owns would wear the
   same face, which distinguishes nothing — person-owned repos keep their generated tile.
3. **The homepage favicon**, when `package.json` declares a homepage.

Discovery runs in the background for projects that have no icon yet, and only ever fills an
empty slot. The network sources contact only hosts the project itself points at, and the
whole thing can be switched off with **Settings > Sidebar > Discover project icons**.

An icon whose tone would vanish against the sidebar — a dark mark in dark mode, a light one
in light mode — is drawn on a small rounded **backplate** of the opposite tone, decided from
the icon's own pixels per appearance. Icons are also clipped to a slightly rounded rect, so
square avatars sit naturally in the list.

The **Project Icon** submenu (right-click a project, or its hover buttons) offers:
- **Choose Icon…** — pick any image file; your choice is never replaced automatically
- **Use Website Favicon…** — type a domain or URL and take that site's touch icon or
  favicon; counts as your choice, like a picked file
- **Find Icon Automatically** — re-run the free discovery, replacing the current icon
- **Research Icon with Codex** — shown when a Codex login exists: asks Codex (headless,
  read-only, low reasoning effort) to identify the project's mark. It works for ordinary folders
  as well as Git repositories. **This spends your own Codex usage, so it never runs on its own**
  — each run is one explicit menu click, and a run in flight shows as a disabled *Researching…*
- **Open Last Research Log** — the full record of the last research run
- **Remove Icon** — back to the generated tile

**Understanding a research run.** Every run writes its complete output — the JSONL event
stream plus the CLI's own diagnostics — to
`~/Library/Application Support/Threading/IconResearch/<project>.jsonl`, openable from the menu
above. If Codex exits abnormally, the alert includes its last short diagnostic while this file
keeps the complete output. Each stage also logs live, viewable with
`log stream --predicate 'subsystem == "codes.threading" AND category == "agent"'`. Codex itself
keeps its usual rollout under `~/.codex/sessions/`, like any other run.

Agents can also set the icon from inside a session through the `set_project_icon` MCP tool
(Settings > Tools > Project icon), e.g. "use our logo as this project's icon".

Icons are stored small (64px) under Application Support and never touch the project folder.

### Project statistics
**Rest the pointer on a project row** and a popover opens with what the project's code is
made of: total lines of code and files, a **language-composition bar**, and a legend naming
each language with its share and line count. Languages past the top five fold into a muted
*Other* — unless only one would fold, which keeps its own name. The last line says when the
reading was updated.

For Git projects, the card also shows a **twelve-week activity chart**, the number of commits in
that period, and when the latest commit was made. A new repository says *No commits yet*; a
non-Git folder simply omits this section. Exceptionally active histories report *20,000+ commits*
without drawing a partial chart as though it were complete.

The app includes [`scc`](https://github.com/boyter/scc); there is nothing else to install.
Readings refresh on their own shortly after launch, when a session stops working, periodically
while the app runs, and on hover when aged. Code counts honour Git's ignore sources — including
local `.git/info/exclude` and global excludes — skip minified and generated files, and neither
measurement runs while a session in the project is working.

### Managing
**Hover a project row** — a **+** and **⋯** fade in at its trailing edge. The **+** opens a
menu of what the project can start: **New Chat…** or **New Terminal**. (Clicking the project
row itself opens the chat composer directly, so a new chat never needs the menu.) The **⋯**
opens the project's actions, also available on **right-click**:
- Rename Project…
- Reveal in Finder — hold **Option (⌥)** and it becomes **Copy Path**
- Project Icon — see [Project icons](#project-icons)
- Group Sessions by Branch (checked when on)
- Headings for Lone Branches (shown while grouping is on)
- Remove Project — deletes the project and every chat in it from Threading, after asking. Each
  agent's own transcript stays on disk, so a chat can be imported again. Hold **Option (⌥)** and
  it becomes **Remove Project Without Asking**

**Option alternates.** Holding **⌥** while a project or session menu is open renames some rows to a
faster act, the way Finder's menus do: the row says exactly what pressing it will do, and letting
go of the key puts it back. It works when ⌥ is already held as you right-click, with **Return**
while the key is down, and from VoiceOver as an action on the row. The alternates are:

| Row | With ⌥ held |
|---|---|
| Reveal in Finder (project) | Copy Path |
| Remove Project | Remove Project Without Asking |
| Close Session | Close Session Without Asking |
| Delete Session | Delete Session Without Asking |

Click the disclosure triangle to collapse a project. Expansion state is remembered, and a
collapsed project shows how many chats and terminals it is hiding as a count at its trailing edge.

## Sessions

### Creating
**Select a project in the sidebar.** Its composer fills the pane, and starting a session from
it is the only way to create one:

- Click the project row, or
- **Cmd+N** — opens the composer for the project you are currently in, or
- **New Session** on the empty pane — when no session is selected, the pane offers the same
  route Cmd+N takes

The composer sits at the **bottom of the pane**, the way a chat input does, and the room above
it holds the Threading mark over a greeting that changes as you move between projects — it
knows the time of day and the calendar, and only sometimes says so.

**Two chips sit above the box: where the session runs, and who it runs as.** The first reads
**AnotherTerminal ▸ master** — the project, then the checkout inside it — or just the project
name for a folder that is not a git repository. The second reads **Claude Code · work** — the
agent, then the login it will run as, where that agent has more than one to choose between.
Point at either for the detail: the location chip's tooltip names the folder the session will
actually run in.

**The location chip's menu answers two different questions, and keeps them apart.** At the top
are the places this session can run: this checkout, any other checkout of the same repository
you have added, then **New Worktree…**. Picking one of those routes the session and leaves
everything else exactly as you left it, half-written prompt included. Under the line,
**Switch Project** opens every project (with its folder), plus **Add Existing Folder…** and
**Create New Folder…** — the same actions the sidebar's + offers. That one *moves* the
composer, which starts its choices over, so it lives one layer in rather than in the same list
as the checkouts.

With no projects at all, the empty pane shows this composer directly with the chip reading
**Choose a project…** and its menu skipping straight to the projects, since choosing one is the
only question there is. Type your task first if you like and pick the folder second — the words
follow the composer into the project you choose. The send stays disabled until there is somewhere
to run, and says so when you point at it.

**The identity chip's menu is one list of logins.** Every login of every agent is one row deep —
Claude Code, Codex, Grok, OpenCode, Cursor and Antigravity together — each with the agent's mark beside it and what is
left of it underneath (see [Usage when picking an account](#usage-when-picking-an-account)).
Picking one sets the agent *and* the login at once, so moving to another agent's account is a
single click rather than two. An agent appears as a row of its own only when it has no login to
offer — either it does not use accounts, or none was found. The model and reasoning effort return
to what that exact login last started successfully, while those choices are still offered; on a
new or changed catalogue they fall back to that login's own defaults. A model from one account is
never carried into another merely because both accounts use the same agent.

A fresh composer starts on the enabled login that agent used most recently. If a chat was moved
to another account after its model ran out, the next chat follows that account instead of jumping
back to the exhausted one. A half-written composer is left exactly as you set it when you look
away and return. With no usable history, the standard login is used when enabled, then the first
enabled login. Once a session starts successfully, its agent also becomes the agent future
composers open on, and its per-login model and reasoning choice is remembered. A failed start does
not change either default. Choosing Auto successfully clears an older explicit model choice.

**The prompt is focused the moment the composer appears**, however you got there, so the
first message can be typed straight away without clicking the field. If a draft is waiting,
the caret lands at the end of it — typing continues the sentence rather than cutting in front
of it.

Type **/** at the start of that first-message draft to complete the selected agent's commands
before it launches. The list follows both the agent and the Terminal/Chat choice; keep typing to
filter, use Up/Down to move, and press Tab or Return to insert without starting the session. A
single-character typo stays suggestible after the first three letters, so `/look` still offers
`/loop`. Threading can list built-ins at this point, while commands supplied by an account,
project, plugin, or skill appear only after the agent starts and reports them. Terminal hands the
opening command to the agent's own TUI. Chat waits for the live command catalog and then uses the
same native command handling as every later reply, so `/review`, `/compact`, and disabled
terminal-only commands cannot accidentally be sent as ordinary model text.

There is no shortcut that starts a session for you. A session carries up to four decisions —
agent, account, model, and which checkout it runs in — and the menu items that used to create one
outright answered them with defaults you never saw. The composer asks, and it is replaced
by the conversation the moment you send the first message, so it costs nothing to pass through.
Where the session is drawn by Threading rather than shown as a terminal, the box you typed in
travels to where the conversation replies from instead of being swapped out, so the thread you
land in is visibly the one you were writing in. Reduce Motion lands it there at once.

Everything the session *runs with* sits on the row along the bottom of the prompt box, rather
than above it with the two chips: the model, how much it may do before it asks, the surface it
is shown on, and the account's usage reading beside the send — see
[Usage when picking an account](#usage-when-picking-an-account). Above the box is who and
where; inside it is what with.

A chip is drawn as the answer it is showing — quiet text and a small chevron — and takes its
rounded plate only under the pointer, while its menu is open, or when the keyboard reaches it.
Pointing at one brings its words up a step as the plate appears, so the chip you are about to
use is the one that reads clearly. The row is deliberately below the brief in the box above it:
it says what the message will be sent with, and the message is the point. Nothing moves as the
plate comes and goes.

Every chip's dropdown is Threading's own menu, and it tracks like a menu should: click to open
and browse, or **press, drag onto a row, and release** to choose in one motion — either the
press that opened it or a fresh press anywhere on the open panel. Arrow keys
move the highlight, **Return** chooses, **Escape** lets the menu go. **Typing while it is
open filters it** — what you type echoes across the menu's top, rows that match keep their
ink while the rest dim, and the highlight lands on the first match, so a long account or
theme list is a few letters and Return. Escape backs out one layer at a time: the first
press clears a half-typed filter, only the second closes the menu.

The same menu serves **every right-click in the window** — sidebar rows, the file tree, Git
Review's files, the terminal, the composer's attachments — so filtering, drag-to-choose and
the keyboard work identically everywhere, and the menu opens at the pointer rather than at
some corner of what was clicked. Rows with more behind them carry a chevron: they open beside
the menu on hover or **→**, **←** steps back out with the parent still highlighted, and a
choice anywhere in the chain answers the whole menu. Only the menu bar at the top of the
screen remains the system's own.

In a new-session draft, one pill shows **model · reasoning effort** and opens the model × effort
picker. Models without reasoning choices show only their name.

The model chip names the model the session will **actually run on** — `Fable 5.1 · 1M`, not
"Default". "Leave the choice to the agent" is not a row of its own: the model that choice
resolves to is **marked in the list**, where it already stands, with where the name came from.
Choosing that row keeps the choice with the agent rather than pinning today's answer to it:

- *(account default)* — the model your account is configured to use, in its `settings.json`
  (Claude) or `config.toml` (Codex), or the default set by your organisation. A setting you can
  go and change; choosing this row explicitly and leaving it alone are the same thing.
- *(in use)* — what the agent picked for **this** conversation, reported when it started. Shown
  when your account configures no model, so the running session can still name what it is on.
- *(last used)* — what this account ran the last time nothing was chosen, either watched by
  Threading or read back from the account's own transcripts. This covers sessions you ran in a
  plain terminal too, so an account that has never been used in Threading still names its model.

A row of its own comes back only where the list cannot carry the mark: a model the menu does not
list, and "Agent's choice" when none of the three above can answer — a login that has never run
this agent anywhere at all. That wording is literal: nothing has chosen yet, and the agent will
decide at launch. Threading does not guess what it would pick, because that is negotiated with
the service and is not recorded on your machine.

The menu also offers any model your login has beyond the standard ones (`Fable`, `Opus`,
`Sonnet`, `Haiku`), read from the agent's own cache — `Fable 5.1 · 1M`, for instance, which no
plain alias names. Those aliases always mean *the latest* of each family, so they stay current on
their own as new versions ship. Which version that is today is shown once your login has run the
alias: a row that read `Opus` reads `Opus 5` after the first session on it, and it still launches
the alias, so it keeps following the newest. A login that has never run an alias shows the bare
family rather than a guess. In the model × effort picker the marked row carries its provenance
(*Account default*, *Last used*) on a second line under the name.

**The list is ordered by capability, most capable first** — Fable, then Opus, then Sonnet, then
Haiku — so the row at the top is the strongest model your login can run and the list steps down
from there. Inside a family the plain alias comes first and its variants follow it, which is why
`Fable 5 · 1M` sits directly under `Fable` rather than at the end of the menu. A model Threading
does not recognise — an organisation's own grant, or one that ships before Threading knows about
it — is listed last rather than guessed into a rank.

For **OpenCode**, provider login and model selection stay in its own TUI. Run `/connect`, choose
**OpenRouter**, and enter the key there; use `/models` to choose any OpenRouter model, including
xAI/Grok. Threading neither reads nor stores the OpenRouter key. OpenCode's account, model,
permission, and Chat-surface chips are hidden because those choices are not equivalent to the
Claude/Codex host controls.

For the standalone **Grok** runtime, the first launch uses xAI's own login. Model selection remains
in Grok's live/custom catalog (`/model` in Terminal), while Threading can set the opening Terminal
permission posture because Grok exposes the same six modes. Threading does not read Grok's login.

For **Antigravity**, the model × effort picker offers Antigravity's own catalog: Gemini 4 Neon and
Gemini 4 Hydrogen (thinking low to xhigh), Gemini 4 Carbon (low to high), Orchestrator (Neon),
Orchestrator (Carbon) and Orchestrator (Argon), which take no thinking level, and Claude Opus 5.5
and Claude Sonnet 5.5 (low to high). A new chat starts on Gemini 4 Neon at high thinking, which is
what `agy` itself opens on. The terminal is started with your choice; Chat tells Antigravity
before each turn (see [Chat Sessions](#chat-sessions-experimental)). All six permission modes are
offered — [Permission mode](#permission-mode) says how Antigravity runs each.

The location chip lists places, not branch names: this checkout (the default, always first),
any other checkout of the same repository you have added, and **New Worktree…** under them,
which creates one on a new branch and adds it as its own project. A branch nothing is
checked out on is not offered — there would be nowhere to run — so making a worktree is how
you get one.

**Run in an isolated managed worktree**, under the chips, starts the session in a detached
checkout Threading creates, owns and later disposes of, so the agent's edits never appear in the
folder you are working in. It is off unless you turn it on, and turning it on reveals what
happens to that checkout when the agent says it is done: merge into the checkout you started
from and clean up, keep it for review, or — for a GitHub.com or GitLab.com `origin` — open a
change request. It needs a git project whose checkout is on a branch, and an agent surface that
receives Threading's session tools; the checkbox's tooltip says which of the two is missing when
it is unavailable.

**The isolated checkout is made beside your repository**, named after the project and the chat:
starting "Fix the login crash" in `~/repo/my-app` works in `~/repo/my-app-fix-the-login-crash-63baa514`.
It shows in Finder next to the project, and relative paths to neighbouring repositories, such as
`../shared`, keep working. Where that folder would land inside another repository — a submodule,
say — or somewhere you cannot write, it goes in Threading's own folder under Application Support
instead. To always use Threading's folder, set **Settings ▸ Chats ▸ New isolated worktrees go** to
**In Threading's folder**. The setting decides where the next one goes; checkouts that already
exist stay where they are, because each is its agent's working directory.

**Your own uncommitted work is not in the way of starting one.** The isolated checkout is made
from the current commit, so what you have in progress is neither copied into it nor at risk from
it — which is the situation the isolation is most useful in. Only the merge at the end needs your
folder clean: if it is still dirty when the agent finishes, Threading keeps the isolated checkout
instead, the status card reads `Needs attention` with the reason, and nothing is lost. Commit or
stash, and let the agent ask to finish again.

The prompt box **grows as you type**, up to about eight lines, then scrolls. **Return breaks the
line here**, because a brief is usually several of them; **⌘Return** sends, and so does the
**Start session** button under the box, which says the same chord on its face. A reply inside a
running conversation is the other way round — that box is usually one line, so Return sends it —
and the Keyboard setting below gives you one answer everywhere if you would rather not have two.
The button sits at the right end of the row under the box; **Import _n_ conversations** appears
at its left end when this project has conversations it could adopt.

To give every new chat the same standing instruction, fill in an **Opening Message** under
**Settings ▸ Chats**. There are two fields, one on each side of the task you write, and either
can be left empty:

- **Before the task you write** — standing context the agent reads first, framing how the work
  should be done. For example:

  > Think it through before you start changing files.

- **After the task you write** — a standing instruction about the answer. For example:

  > Rename this chat to a ONE-WORD, ALL-CAPS name that represents it.

Threading sends whichever fields are filled together with the task as the chat's first turn, in
that order, separated by blank lines. Both go once to Terminal and Native chats, including side
chats and cross-provider continuations. Reopening or resuming an existing chat does not send them
again, and imported conversations receive nothing. The sidebar's initial name still comes from the
task you typed, not from this reusable text.

**Want one answer everywhere?** Say so under **Settings ▸ Keyboard ▸ Composer**, at *When
writing a prompt, press Return to*. The default — **Do What the Composer Expects** — is the
split above: Return sends from a box whose send control is in it, and breaks the line in one
whose send is a button beside it, like this composer. **Send** makes Return send in every box,
briefs included; **Start a New Line** gives Return back to the text everywhere, leaving ⌘Return
as the send. Whichever you pick, three keys never change: **⌘Return** always sends,
**Shift+Return** and **Option+Return** always break the line, and Return while an input method
is still converting a word belongs to the input method rather than to the send.

**Drop or paste a file** into it. An ordinary file has its path inserted, which is what the
agent can act on. An image instead appears as a thumbnail above the text; use the **×** on its
corner to remove it before sending, or click the image to open Threading's media inspector. With
keyboard focus, Space or Return opens the same view, and arrows move through all the images in
the prompt. Right-click for Inspect, the default app, Reveal in Finder, image/name/path copying,
System Quick Look, or removal. The image's path stays out of what
you type and is added only when the prompt is submitted. An image with no file of its own — a
screenshot straight from the clipboard, a picture dragged out of a browser — is written to a
temporary file first, so the session can still open it.

**A movie joins the same strip.** Drop a `.mov`, `.mp4` or `.m4v` — a screen recording, a
simulator capture — and it appears as its first frame under a play mark, beside any images.
Click it and the media inspector opens it in a player, paused, with the same controls the
Attachments pane's movies have; arrows still walk every attachment in the prompt, movies
included. The agent is handed the file's path exactly as it is for an image, and Threading's
`video_frames` tool is how it reads one. A file that only *calls* itself a movie, or one whose
format the Mac cannot play, stays a path in the text as before.

**The terminal takes a drop too**, and answers it the same way: dropping a file on a running
session puts its path where the cursor is, escaped so a name with spaces stays one path, with
a space after it so a second file lands beside the first rather than glued to it. An image with
no file of its own is written out first, exactly as in the composer. This is what every terminal
does with a dropped file, and it is the only way to hand an agent a picture — neither CLI can be
given pixels, only a path to them.

**A dropped image becomes an image, not a path.** The drop arrives as a paste rather than as
typing, and that is the difference an agent reads: drop a PNG, JPEG, GIF or WebP on a running
Claude Code and it becomes `[Image #1]` in the prompt instead of a line of path. Codex does the
same for a single PNG or JPEG.

**A format the agent cannot open is converted for it.** A photo out of Finder is a HEIC and a
scan is often a TIFF, and neither CLI takes either — so one is written out as a PNG first,
keeping its name, and that is what the paste names. It happens per session and per agent: a GIF
goes to Claude Code untouched and is converted for Codex, because only one of them reads GIFs.
The file you dropped is never altered or moved. Turn it off under
[Profiles](#profiles) when you want the agent handed the original.

**The shell drawer converts nothing.** A path handed to a shell has to be the path you pointed
at — you may be dropping that HEIC onto a half-typed `sips` command — so drops there are the
plain path they always were.

**Dropped words are taken too.** A selection dragged out of a browser, an editor or a note lands
on the terminal exactly as ⌘V of the same words would: as one paste, so a running agent reads a
dropped paragraph as text to edit rather than as the Return each of its line breaks would
otherwise be. A shell that never asked for bracketed paste runs what it is given, which is what
pasting into a shell has always done. The composer took dropped text all along; the terminal
simply was not being offered it.

**A file the drag only promises arrives a moment later.** Finder hands over a path because the
file is already on disk; Photos, Messages, Mail and a video on a web page hand over a *promise* to
write the file if you accept the drop. Those drags used to be refused everywhere, so a clip
dragged out of Photos looked broken while the same clip dragged from Finder worked. Now the drop
is taken and the file is written to a directory of its own, keeping its name, and the path or
thumbnail appears when its bytes do. Nothing is written while you are still dragging.

Whatever you type into the composer is kept as a **draft** for that project, saved as you
type. Switch projects, quit, or lose the app to a crash, and the text is still there when you
come back to it. Starting the session clears the draft — and writes the prompt to the
diagnostics log first, so even a launch that goes wrong leaves the message recoverable.
See [Diagnostics](#diagnostics).

### Status
Running and dormant are told apart by the text itself: a **dormant** session — one whose agent
has exited but which can be reopened — is greyed out. There is no permanent "running" marker,
so the sidebar stays quiet until something actually wants you.

Three things do get an indicator, at the trailing edge of the row:

| | Meaning |
|---|---|
| **Spinner** | The session is working |
| **Filled dot** | It has stopped to ask you something and cannot go on until you answer |
| **Hollow ring** | It finished something while you were looking elsewhere |

The filled dot is the one worth interrupting yourself for: that session is doing nothing until
you reply. The ring only means there is something to read.

**Colour is kept for what wants you.** The spinner, and the small dot of a session that is ready
while background work runs, are drawn in the theme's quiet secondary ink; the hollow ring takes
the accent and the filled dot the warning colour. A session with either mark also sets its
**title in a heavier weight**, so the ones waiting on you stand out in a long list without
reading to the end of every row. A pin is drawn in the same quiet ink as the other marks after a
title.

A session that is **scheduled** to start shows a small clock after its title, a **snoozed** one a
moon, and one that **woke** from a snooze early an alarm clock. Hover the mark for the word;
VoiceOver reads it.

Either mark clears as soon as you select that session — except when the session is stopped on a
question it put to you outright, such as Claude's multiple-choice question or a plan waiting for
approval. Those keep the filled dot while you are looking at them, because looking is not
answering: the agent is doing nothing until you pick. Answering puts the row back to the spinner
rather than leaving it blank — the session is still working, and it says so.

Hovering a session row fades in two buttons beside the indicator, so the list stays quiet until
you reach for it: a **⋯** holding the row's actions — Archive, Close Session, Rename, Delete —
and, outboard of it, an **archive** button that files the session away in one press without
opening the menu first. The archive button is the menu item's shortcut, not a second behaviour.

The archive button sits on the row's very edge — in the same column the status indicator
occupies at rest. The two trade places under the pointer: the indicator fades out as the
buttons fade in, exactly where it stood, so nothing moves out from under a pointer reaching
for archive, and every row of the list keeps the button in one place. The state is not lost
while it yields — the hover card still names it, and the **selected** row wears its activity
as a soft breathing ring around the whole row (under the System theme, on macOS 14 and later)
while its session is loading or working, so the one row whose spinner is most often covered
by your pointer shows its work around the pointer instead of under it.

Close and Archive sound alike and answer different questions. **Close Session** ends the
agent but keeps the row — greyed out, ready to be resumed. (It ships without a keyboard
shortcut — **Cmd+W** closes tabs and pages, never an agent — but can be given one in
**Settings ▸ Keyboard**.) **Archive** files the whole session away: the row leaves the sidebar for
**Settings ▸ Archived**, where it can be restored or deleted for good, and a running agent
is stopped first rather than left running with nothing listing it. Neither touches the
conversation itself. Closing a running session asks first, and that question can be switched
off — see [Confirmations](#confirmations).

For a **Codex** conversation, Archive and Restore also perform Codex's own reversible archive
or unarchive operation. Threading checks the matching Codex account when it launches and whenever
it becomes active, so filing the thread from another Codex client using that account is reflected
here too, in both directions. On the first check after upgrading, an archive on either side wins;
this avoids unexpectedly bringing filed conversations back into an active list. If Codex rejects
the operation, Threading leaves the row where it was and reports the error. The exception is a
conversation whose Codex file is gone altogether, deleted by a disk cleanup for instance: Codex
has nothing left to archive or restore, so Threading files or restores just its own row.

For **Claude Code, Grok, and OpenCode**, Archive is local to Threading. Claude Code and Grok
expose resume and permanent deletion but no archive. OpenCode does have an archive action, but its
current public interface has no matching unarchive/restore operation; mirroring only half of
Threading's Archive/Undo pair would leave the two apps disagreeing as soon as you restored. So
Threading hides or restores only its own row and never turns Archive into Delete. This sync
concerns provider coding sessions, not the archive for ordinary ChatGPT chats.

**Archiving asks nothing, and hands you the way back instead.** The row leaves the sidebar as soon
as you press Archive, while stopping the agent and any Codex provider work finish in the
background. The same is true on iPhone, including Archive from inside an open chat, so you can file
several conversations without waiting for each one to move. If the operation fails, the row (or
open chat) returns and Threading reports the error. When it succeeds, a small band appears at the
bottom of the sidebar naming the session, saying
whether its agent was stopped, and where it went — with **Undo** on it. The band stays for about
six seconds, and a thin line along its lower edge shows how much of that is left. Rest the
pointer on the band and both stop, so it will not disappear while you are reaching for it; move
away and it picks the clock back up where it stopped. Undo puts the row back where it was and
reopens the session if it was the one on screen; the agent is not restarted, so the session comes
back dormant with **Resume** on it, exactly as it would after Close. Miss the band and nothing is
lost — the session is in **Settings ▸ Archived**, which is what the band's second line says.

Toast headings use at most two lines and their details at most three. Longer text ends with an
ellipsis, keeping the sidebar and the band's controls available even for a long automation report.

**You do not have to wait for it.** Every band carries a ✕ in its corner that takes it away at
once, and you can also just throw it out: drag it sideways, or swipe it with two fingers, and let
go. It fades as it travels, so you can see when it has gone far enough; let go short of that, or
pull it back, and it settles where it was. Throwing a band gives the space to the next receipt
waiting behind it, so a burst can be cleared one card at a time. Sending a band away is only that
— the session stays archived, and its **Undo** goes with the band.

**Archive several in a row and the bands wait their turn.** Each one carries its own Undo, so
none of them is thrown away to make room for the next: the second band appears when the first
leaves, and so on. You can see that one is waiting — the band gains a card edge above it, one per
receipt still to come, so a band with more behind it never looks like the last thing that
happened. Only the last few are kept if you archive faster than you can read — the sessions
themselves are all in **Settings ▸ Archived** either way.

**Point at the cards above a band to see what is behind it.** The stack fans out into one strip
per waiting receipt, each naming the session it archived and carrying its own **Undo**, so the way
back on the third one is reachable without sitting through the two in front of it. The band's own
clock stops while the deck is open, and starts again where it left off when you move away. Taking
one back removes just that receipt: the cards behind it step forward, and the band you were
reading is untouched. The deck closes itself once nothing is left waiting in it.

**A session can also file itself away when you ask it to.** "Commit this and then close the
session" is one instruction, and the agent can now carry out both halves: it finishes the work,
answers you as usual, and the session is archived a moment after that answer lands — never
before, since archiving stops the agent and would otherwise cut its reply off mid-sentence. The
band that appears says which agent did it and, if it gave one, what it had just finished, and it
stays on screen for about fourteen seconds rather than six, because nobody clicked anything and
you may well be reading elsewhere. **Undo** works exactly as it does for an archive you performed
yourself. Agents archive only when asked to; if you change your mind before the turn ends, saying
so is enough — the agent takes the request back. The capability is **Settings ▸ Tools ▸ Session
lifecycle**, and switching that group off removes it.

How it works: an idle agent writes nothing to its terminal, so sustained output means it is
working, and output stopping means it has finished. A terminal bell counts as an explicit
request for attention. This is a heuristic rather than something the agents report directly —
it applies equally to Codex and to plain shells running a long command.

Claude is the exception in one direction: it reports its own turn boundaries, and it reports the
moment it calls a tool whose whole purpose is to ask you — the multiple-choice question, and the
plan put up for approval. Those two are reported as they open and as they are answered, so the
filled dot appears while the question is still being drawn rather than several seconds later, and
it survives you reading the question and arrowing through the options.

Redraws caused by resizing the window — or by scrolling inside a program that handles its
own scrolling, like Claude Code — are ignored, since an agent repainting itself is not the
same as an agent working.

A session that has just queued something in the background — a test run or a build the agent
left running while it answered you — keeps its working mark and stays out of the finished
states until that work lands. Claude ends its turn straight away in that case and picks the
conversation back up on its own once the command exits, so a session waiting on its own shell
has not finished anything and does not notify as though it had.

Running shells keep completion pending across later replies too. Asking for progress or receiving
an automatic watch message does not make an unfinished test run complete. Claude reports test
runs and long-lived servers as the same kind of shell, so a server it leaves running also keeps
completion pending until it exits. A monitor carried over from an earlier turn can remain parked
while later turns finish.

A **subagent or workflow** running in the background is different, and keeps the working mark
for as long as it runs. It is delegated work with an end: it reports back into the conversation
on its own, so the session has something outstanding no matter how many turns ago it was
handed off. You can ask "is it still going?" as often as you like without the row going quiet
on you, and without a *finished* notification for a turn whose child has not answered yet. The
**Subagents** summary names what is running; the mark beside the session says that something
is.

### Notifications

Restarting Threading restores unread badges without announcing them again. Replayed terminal
bells and startup paint are silent. A completed chat does not count as a request for your answer.

**Usage resets.** By default, Threading notifies when Claude or Codex reports another banked
reset, and when any window with usage reaches its scheduled reset time. Change
either switch or the window threshold in **Settings ▸ Notifications ▸ Usage resets**. These are
silent banners and can appear while Threading is in front; clicking one opens Accounts settings.
They are separate from session notifications. macOS notification permission and Focus still apply.

Threading checks enabled accounts every fifteen minutes while reset notifications are on, and
waits longer whenever a provider asks it to pause, including across restarts; the account you are
using still refreshes every five minutes and after each turn. The first banked inventory
sets a baseline without announcing resets you already had. Later arrivals are detected from fresh
API readings, with tracking retained across restarts. Unavailable inventory does not mean zero.
Scheduled window alerts already handed to macOS can arrive while Threading is closed; newly
banked resets need Threading running to check the account. A window alert reports its scheduled
reset time, rather than confirming an early/manual reset. Disabling both switches stops these
background checks.

The same states can reach you outside the app. When a session stops to ask for an approval,
finishes off screen, or finishes its turn while Threading is behind another app, a macOS
notification is posted — with sound only for the blocked case, matching the filled dot's
urgency. Clicking it brings Threading forward and opens that session. When the project has an
icon, the banner carries it as a thumbnail, so a glance says which project wants you.

Session-state banners only appear while Threading is in the background; in the app, the sidebar marks above
are the cue. A notification is withdrawn on its own the moment it stops being true — the
question is answered, the session is opened, or the agent starts working again — so
Notification Center holds only things still waiting for you.

Turn it off with **Notify when a session needs you** in Notifications settings. macOS's own
notification permission also applies; it is requested the first time there is something to
say. Sessions that report their own turn boundaries (Claude, and Codex with hooks enabled)
notify on finished turns; plain shells never do.

**Choosing which ones arrive.** Under that switch, each of the three has its own row, and each
row shows the sentence its notification would say:

| Setting | What it covers |
|---|---|
| **Blocked on an approval** | A turn has stopped on a permission request and is waiting. |
| **Finished while you were elsewhere** | A session away from the pane finished or asked something. |
| **Finished a turn in the background** | A turn ended while Threading was behind another app — the chattiest of the three. |
| **Alert sound** | What an alert sounds like, including **Off**. A blocked approval sounds, and so does an update an agent sends you with `notify_user`; the other three — finished while you were elsewhere, finished in the background, and a scheduled message going out — stay silent whatever this is set to. Picking one plays it, so you can audition the list without waiting for a real alert. |

**Choosing the sound.** The **Alert sound** menu starts with **Off**, then **macOS Alert
Sound**, the tone the system uses for every app. Under them are five suggestions worth trying
first — Submarine, Glass, Purr, Ping and Tink — then the rest of the sounds macOS ships, then
any sounds of your own. Selecting a sound plays it immediately; Off and the macOS default are
the two items that stay silent, because silence is the honest preview of one and that tone is
not a file the app can reach to preview for the other. **Off** keeps the banner without the
ping — nothing visual is suppressed — which is what the separate "Play a sound" switch used to
say; an install that had it switched off comes back as **Off** in this menu.

**Hearing one without choosing it.** Every row that names a sound carries a small play button at
its right edge, which appears on the row under the pointer. Clicking it plays that sound and
changes nothing: the menu stays open and the setting keeps whatever it had, so you can walk down
the list comparing without the last one you tried becoming the one you are left with. From the
keyboard, the right arrow plays the highlighted row. The button appears on sounds only, since
**Off**, **macOS Alert Sound** and **Inherit** are not files there is anything to play. It works
while **Silence** holds, for the same reason picking a sound does: asking to hear something is
asking to hear it.

**Adding your own sound.** **Add a Sound…** at the bottom of the menu takes an AIFF, WAV or CAF
file and copies it into your `~/Library/Sounds` folder, which is where macOS looks for
notification sounds. Because that folder is shared with the system, an added sound also shows
up in System Settings' alert-sound list, and it is removed the same way any file is: delete it
in Finder. A sound already in the folder is never overwritten. Anything past 30 seconds is cut
short by macOS, and a sound whose file is later deleted falls back to the macOS tone rather
than going silent.

**The terminal bell.** A separate setting, in its own **Terminal Bell** card under the
notification rows. When a program in the terminal rings the bell, Threading played the macOS
system alert sound and there was no way to change it; **Bell sound** now offers **Off**, that
same system alert sound, and every sound in the alert-sound list, including your own. Off
silences the sound only: the session is still marked in the sidebar, so a bell you cannot hear
is still a bell you can see.

It sits apart from the notification rows because nothing above it applies to it. The master
switch, the three alert kinds and **Mute Notifications** are all about Threading noticing
something on your behalf; the bell is the program itself asking, so muting a project does not
stop its terminal ringing. One consequence worth knowing: a bell from a session you are not
looking at also marks it as waiting, which can post a notification. You hear one sound rather
than two — when a bell has just rung for a session, the notification that follows it arrives
silently, while still appearing as a banner and in Notification Center. The bell itself is never
held back: if you heard nothing, the notification keeps its sound.

**Silencing everything at once.** The speaker at the sidebar's foot, **Settings ▸ Notifications ▸
Silence**, and **Threading ▸ Silence Sounds** (⇧⌘S) are one switch with three faces. It holds
every sound the app can make — both cards above, and every sound a later release adds — and it
changes none of them: switching it back on gives the alert sound and the bell exactly what they
had. macOS's own Focus cannot do this job, because a Focus silences the notification sounds the
system plays and not the bell, which Threading plays itself.

Nothing is suppressed while it holds. Banners still arrive, the sidebar still marks the session,
a bell still ends the turn it was reporting — they are simply quiet. That is what separates it
from Mute below: **Mute** answers "don't tell me", the silence switch answers "tell me quietly".
Choosing a sound in either picker still plays it while the switch holds, because picking a sound
is asking to hear it. The speaker becomes slashed and the button fills while the app is silent;
the state survives a relaunch.

**Silencing one chat or one project.** **Session Options ▸ Mute Notifications** in a session's `⋯` menu quiets
that conversation; the same item on a project row quiets the whole checkout, including sessions
started in it later. A session follows its project unless you answer for it — so you can mute a
busy project and leave one conversation audible, or the reverse. The item reads **Unmute
Notifications** whenever the chat is currently silent, whichever level silenced it. Anything
already showing in Notification Center is withdrawn as you mute.

**Giving one chat, project or terminal its own sound.** A **Sounds ▸** submenu sits beside
**Theme** on all three sidebar rows — a session's `⋯` or right-click, a project row's, and a
standalone terminal's — because both answer the same kind of question: how this scope looks, how
it sounds. Pick **Off**, **macOS Alert Sound**, or any sound in the list, and that scope's
notifications and terminal bell all use it. Picking one plays it, the play button at a row's right
edge plays it without picking it, and **Add a Sound…** at the bottom takes a file of your own
exactly as the Settings pickers do.

The narrowest level wins, and it inherits by default:

| Scope | Where to set it | Applies to |
|---|---|---|
| Session | The session row's `⋯` menu, or right-click ▸ **Sounds** | That conversation's notifications and bell |
| Standalone terminal | The terminal row's `⋯` menu, or right-click ▸ **Sounds** | That terminal's bell |
| Project | The project row's `⋯` menu ▸ **Sounds** | Every chat and terminal in it that has no sound of its own |
| Default | Settings ▸ Notifications ▸ **Alerts** and **Terminal Bell** | Everything else |

The first item is **Inherit**, and it names what it falls back to — "Inherit (Purr)" means
clearing this choice leaves the scope on Purr. It reads plain **Inherit** when the levels above
do not agree, which is the ordinary case: the app has one sound for notifications and another
for the bell, so there is no single name to give. Picking the sound a scope was already
inheriting stores nothing, so it keeps *following* — change the project later and the chat
follows it, rather than being frozen on a copy of the old answer.

**Sounds and Mute are different verbs**, and they do not touch each other's setting.
**Sounds ▸ Off** silences audio: banners still arrive and the sidebar still marks the session.
**Mute** stops the banners and never touches the bell. Both together is no banners, and what
does still happen is quiet. The speaker at the sidebar's foot beats all of it while it holds,
and changes none of it.

Two things stay silent whatever a scope is painted with: a turn simply finishing in the
background, and a chat you have not read yet. Those have never made a sound in Threading, and a
broad choice does not start them — though **Off** does still reach them, so a chat you silenced
stays silent.

**A sound per event.** The last item in that submenu, **Customize…**, opens a sheet listing the
nine occasions Threading makes a sound, each with the same picker. Four are terminal bells — the
agent ringing while you are away, a bell in the session you are watching, one during a launch,
and one from another program — and five are notifications: blocked on an approval, finished or
asked while you were away, finished in the background, an update the agent sends, and a
scheduled message going out. Above each group is its own row, **All bells** and **All
notifications**, which paints that whole half of the app.

The sheet is the same at every scope and names which one it is editing in its title. Each row's
first item says what that row falls back to if you clear it — "Inherit (Basso)" means this row
is currently reading Basso from somewhere further out, and the three rows that have never made a
sound read **Inherit (Silent)** until you give them one here. At **Settings ▸ Notifications**, where
both sound cards carry a **Customize Events…** button, the same item reads **Default (…)**
instead, because there is nothing beyond the app to inherit from; the two group rows there are
the page's own **Alert sound** and **Bell sound** pickers, so changing one changes the other.

Setting a row to exactly what it already inherits stores nothing, the same way the one-click
choice does. **Reset All to Inherited** clears every row at that scope at once and leaves the
sheet open showing the result. While a scope carries per-event choices, its submenu item reads
**Customize (3 Events)…** — opening it never clears anything, which is why the count is there
rather than a checkmark: the sheet is where clearing happens, with what is being cleared on
screen. A standalone terminal has no *Customize…* item, because nothing there can say why a bell
rang.

**Finding what is overriding.** **Settings ▸ Notifications ▸ Custom Sounds** lists every chat,
checkout and terminal carrying a sound of its own — what it is, where it lives, and what it
amounts to ("Submarine", or "3 events"). **Customize…** on a row opens that scope's sheet and
**Reset** puts it back to what it inherits; **Reset All** does that for every row at once,
leaving the app's own sounds alone. The list is read from the records each time it is shown, so
it cannot disagree with them, and a line under it says where added sound files live. The same
answer is in a sidebar row's tooltip: rest the pointer on a project or terminal row and a sound
it does not inherit is named under the path. Nothing is added to a row that inherits — an
override is configuration, not status.

### Scrolling
When the running program handles the mouse itself (Claude Code scrolls its own transcript),
the scroll wheel is passed to it, matching how other terminals behave. Hold **Option** while
scrolling to scroll the terminal's own scrollback instead.

### Selecting text
Drag to select, double-click for a word or a bracketed expression, triple-click for a line, and
shift-click to extend what is already selected. **Cmd+C** copies, as does **Copy** in the
terminal's right-click menu; neither touches the clipboard when nothing is selected.

**Settings ▸ Terminal ▸ Selection ▸ Copy selected text to the clipboard** makes selecting enough
on its own, the way it works in a Linux terminal. It is off until you turn it on, because macOS
keeps a single clipboard rather than a separate selection — with this on, a stray drag replaces
whatever you last copied. Selecting nothing still leaves the clipboard alone, and a program that
handles the mouse itself takes the drag before a selection can start, exactly as it does for
scrolling above.

### Resuming
Selecting a dormant session reopens it, resuming the prior conversation where it left off.
When a session's agent exits while you're watching, the pane shows a **Resume Session**
button rather than relaunching automatically.

Resuming works by session id:

| Agent | First launch | Resume |
|-------|--------------|--------|
| Claude Code | `claude --session-id <uuid> --name <title>` | `claude --resume <uuid>` |
| Codex | `codex` (id discovered after launch) | `codex resume <uuid>` |
| Grok | `grok --session-id <uuid> -- <opening>` | `grok --resume <uuid>` |
| OpenCode | `opencode` (id discovered after the first prompt) | `opencode --session <ses_…>` |
| Cursor | `cursor-agent acp` (Chat only; id assigned when the session opens) | the same command, loading the stored id |
| Antigravity | `agy --prompt-interactive <opening>` (id discovered after launch) | `agy --conversation <id>` |

### When an agent won't start

Sometimes the agent starts and stops again a second later — a login that has expired, a CLI that
is not on this Mac, or a saved conversation its runtime refuses to reopen. The agent usually
prints why, and Threading now keeps those words instead of letting them vanish with the terminal.

The pane shows **“<name>” couldn't start**, a plain sentence about what happened, and the exact
output the agent printed, in a box you can select and copy. The record survives quitting the app,
so a failure you come back to tomorrow still says what went wrong.

The available actions depend on the cause:

- **Try Again** relaunches. Some failures are weather — a login that had just lapsed, a CLI
  mid-upgrade — and asking again is the cheapest thing that works.
- **Choose Existing Checkout…** appears first when a local Git chat's worktree folder is gone.
  Choose an existing checkout of the same repository to move and resume the same saved chat.
  Its name and history are kept, including Claude's subagent conversations. This is also available
  under **Move to Checkout** in the chat menu and through the command palette. Threading does not
  choose a different branch for you. If you restore the original folder, **Try Again** works too.
- **Copy Details** puts the whole account on the clipboard: the sentence, the exit code, how long
  it ran, the conversation file, what was launched (the agent and its version, terminal or
  native, new or resumed, the permission mode and where it came from, the chat's model, effort and
  speed, which login and where it ran), and the output. Paths in your home folder are written
  from `~`.
- **Report a Problem…** opens the usual report sheet with all of that already written in, for you
  to read, edit and send — or not.
- **Install <agent>…** replaces **Report a Problem…** when the agent's command isn't on this Mac.
  It opens the install sheet; when the install finishes and the command is found, the chat starts
  on its own. You'll rarely see this from the composer: a send to an agent that isn't installed is
  stopped before a chat is created, your brief stays where it was, and the notice offers
  **Install…**. On a Mac without the agent you usually use, new drafts open on one that is
  installed, and the agent menu marks the missing ones **Not installed**.
- **Try Recovering with an Agent** appears when the fault is in the conversation's own saved file.
  Threading copies that file somewhere safe, opens a chat, and briefs an agent to repair the copy.
  The agent never touches your real conversation: when it is done, Threading checks its work,
  shows you what it found, and asks before replacing anything — keeping a backup of the original
  either way. Accept, and the original chat is repaired in place, keeping its name and history;
  the repair chat is filed away.

**Selecting a failed session no longer retries it.** Clicking a row used to re-run the same
failing command every time; now it shows you what happened and waits for you to choose.

**Opening it from your iPhone says the same thing.** A chat the Mac has already refused to
relaunch is not started by tapping it there either, and the phone used to sit on "Opening chat…"
for a full minute before giving up. It now says at once that the agent stopped right after
starting — naming the cause when the Mac recognised one — and its **Try Again** is the same
decision as the button on the Mac: the record is cleared and a fresh attempt made.

Threading also checks a Codex conversation's saved file before reopening it. If the file is in a
state Codex will refuse, the pane says so without spending a launch to find out.

Claude Code and Grok accept ids chosen up front, so Threading assigns them. Grok is marked
resumable only after its supported session listing confirms the conversation exists; quitting
the first browser-login screen therefore leaves it safe to launch fresh again. Codex assigns its
own id, which Threading reads back from the rollout file Codex writes on launch. OpenCode also
assigns its own id; Threading reads the supported JSON session listing for the newest conversation
in that checkout. Cursor is Chat-only and assigns its own id when the conversation opens, which
Threading stores and hands back to resume it. Antigravity assigns its own ids too: Chat receives
one when the conversation opens, but `agy`'s terminal cannot be handed one, so Threading reads it
back afterwards — from the conversation `agy` creates right after a launch with an opening
message, or from `agy`'s record of the first message you type in that folder. If an Antigravity
terminal ever reopens empty, type `/resume` in it and pick the conversation; once you send a
message there, Threading remembers it for that row.

**Cursor sessions have no Terminal surface**, and the reason is worth knowing: `cursor-agent`'s
interactive terminal and the protocol Chat speaks keep *separate* conversation stores, and neither
can open the other's chats. Showing a Cursor conversation in a terminal would therefore mean
showing a different, empty one. So Cursor sessions are always Chat, and the surface chip offers no
choice for them. Everything else about Cursor is its own CLI and your own Cursor login.

**Antigravity sessions have both surfaces**, because `agy`'s interactive terminal and the
protocol Chat speaks keep one conversation store under one id: a conversation started in Chat
continues in the terminal, and the reverse. One thing differs between them: Threading's own tools
are available in Antigravity's Chat but not in its terminal, because `agy`'s terminal reads MCP
servers only from its own saved configuration, which Threading does not change. Everything else
about Antigravity is its own CLI and the Google login you signed in with when you first ran `agy`.

**Sessions come back on their own, and you choose which ones.** **Bring back at launch**
(Settings ▸ General ▸ Startup) offers three answers:

- **Running at last quit** (the default) brings back what still had a live agent after idle
  housekeeping ran at quit. Unfinished and otherwise protected work remains in that set.
- **Recently used** brings back the conversations you actually worked in inside a window you
  set, most recent first, up to a limit you set (**1 day** and **at most 4** by default).
  Unlike the rule above it does not depend on the quit, so it still works after a reboot, a
  force quit, or a launch that ended before it restored anything. "Recently used" means the last
  time a turn ran in the conversation, not the last time Threading opened it.
- **Nothing** leaves every row dormant until you open it.

Whatever comes back resumes in the background: the last session you had selected opens on screen
as before, and the rest come up behind it, one per second. Their sidebar rows show them idle and
ready, and opening one attaches a session that is already running instead of resuming it on the
click. Archived sessions never come back, and after a crash nothing relaunches automatically,
except the pinned sessions you asked to keep running (below).

**Settled agents do not stay running forever.** By default, Threading keeps the four idle agents
you most recently worked in or opened warm and stops one after a day without either. The
conversation and its transcript remain in the sidebar; opening it resumes the same conversation
and refreshes its warm-process age. Viewing is an in-memory residency signal only: it does not
reorder the sidebar or make the **Recently used** launch policy restore a conversation you only
read. A process is never stopped by this housekeeping while a turn or continuation is unfinished,
it is awaiting you, it cannot be resumed safely, it has unsent input, it is visible, or somebody
is viewing it remotely. Protected work can therefore make the live process count exceed four
until it becomes safe.

**Pinned sessions can stay awake.** Turn on **Keep pinned sessions running** (Settings ▸ General ▸
Idle Agents, off by default) and every pinned session's agent starts when Threading opens —
whatever **Bring back at launch** says, and even after Threading quit unexpectedly — and the idle
housekeeping above never stops it, nor counts it against its four. Pinning a session, or switching
the setting on, starts it straight away. If its agent exits on its own, Threading starts it again
two seconds later; if it keeps exiting soon after each restart, the waits grow (10 seconds, 30, two
minutes, five) and after five restarts Threading stops trying and leaves the row dormant. Closing
a session from its menu leaves it stopped until you open it or Threading opens again, and
unpinning it stops keeping it awake. A curfew or a failed launch also leaves it stopped. Moving it
to another login, switching it between Terminal and Chat, or restarting it to apply new settings
starts it again right away, even when you are looking at another chat. A pinned
session is a good home for a chat that has to be reachable, such as one that owns a workroom: its
answers arrive as mail to a chat that is running.

**Check that a chat will keep running.** Choose **Keep Running…** from a chat's row menu, next to
**Pin**, or run **Keep Running…** from the command palette. A popover beside the row lists what a chat
needs to run all the time and move to another login when its own runs out: pinned, **Keep pinned
sessions running** on, an agent that can move between logins (Claude Code today), the terminal rather
than Chat, **When the Limit Is Reached** set to move to another login, and another login to move to.
That last row names the logins it would use, in order. With [companies](#companies) on and the chat's
account in a company, it names only that company's accounts for the chat's agent. Each missing step
has a button that fixes it at once (**Pin**, **Turn On**, **Use Terminal**, **Default Accounts…**,
**Companies…** or **Accounts…**), and the list updates as you go. The heading says **Ready** when everything is in place. A curfew that holds
the chat, a failed start or archiving shows as **Blocked**, because each one leaves the chat stopped.
**Runs while Threading is closed** (the background host) is optional. The **?** beside the heading
explains the rest: sign in to websites in the project's own browser, where sign-ins survive restarts
and login moves, and keep the chat in that project.

**A dormant session says why it is dormant.** Hovering a greyed-out row shows the usual card,
and under **Dormant · resumable** it names the reason this launch did not bring that session
back: it was not running when you quit, the last quit recorded nothing, it was last used before
the window, or the limit was already full of more recent sessions. The card also names the
settings page, so a rule you disagree with is one hover away from the switch that changes it.

**After an unexpected quit, the workspace waits to be asked for.** If Threading did not shut
down the last time it ran, the next launch leaves the workspace closed: the session you had
selected does not reopen, and neither do any detached windows, so a session that took
the app down does not immediately take it down again. A quiet band appears across the top of the
session pane saying the last run ended unexpectedly. **Restore** opens exactly what was held
back, **Show Crash Report** reveals the macOS report for that run in the Finder when one was
filed, and ✕ dismisses the band. The band takes no focus, blocks nothing, and stays until you
answer it. It appears once for each unexpected quit, whether or not you restore, and the launch
after it is an ordinary one.

### Reporting a problem

Two ways in. **Help ▸ Report a Problem…** is a form. **View ▸ Inspect…** captures the window and
opens the same sheet on the picture, where clicking the image marks a place and the marks are
written into the report as prose and as coordinates. The sheet opens with the caret already in
the description, so you can start typing what went wrong without clicking into it first.

In the form, choose **Choose files** to attach images, or paste an image directly into the
details box. Each image appears as a removable thumbnail before anything is sent. A report can
carry up to four images; Threading keeps the originals in the local report record and sends only
small reviewed previews to the private inbox.

**A screenshot you took yourself opens the sheet too.** Drop an image file on Threading's icon in
the Dock, or on the strip beside the traffic lights at the top of the window, and the report sheet
opens on that picture with the marking and the description already there. When the strip can take
the image, it lights in the accent and says **Drop screenshot to report**. This exists for the
things the inspector cannot photograph: a hover, a tooltip, a menu open over the thing it is
covering. Take it with ⌘⇧4 while the state is on screen, then drop the file. A folder dropped on
the icon still becomes a project.

The sheet has one action, and the ways to take it sit under the chevron beside it: **Copy Report**
puts the whole thing on the pasteboard, and the last one you used is the one the button offers
next time. The main action is named after where it actually goes. **Send to Developer** appears
when the build has a report service configured; otherwise it says **Send to Outbox**, saves to a
folder on your Mac, and tells you how many reports are there. Nothing is deleted once it is
delivered, so the folder is a record of everything you filed.

**Agents can report Threading problems too.** The `report_problem` MCP tool files an observed
Threading defect through the same private report outbox. It accepts a title, description,
reproduction steps, expected and actual behavior, and sanitized evidence. Threading adds its
version and safe diagnostics. Images are optional and require your permission to share;
the tool accepts up to four PNG/JPEG files of 8 MiB each on your Mac. Agents running on a remote
host can send text reports but cannot attach paths from that host.

The tool returns a report ID and distinguishes received by the inbox, queued for retry, and
saved locally. Identical reports in the same chat and build reuse their original record, even
after an app restart. Threading admits one agent report at a time and up to ten new reports per
hour per app run. You can turn this capability off in **Settings ▸ Tools ▸ Issue reporting**.

### Continuing with another provider

Right-click a recorded chat and choose **Continue with…** to start a new session with any other
runtime: Claude Code, Codex, Grok, or OpenCode. The source stays resumable. Threading freezes its
visible conversation into a provider-neutral snapshot, creates a new provider-native conversation,
and sends that snapshot through the safest launch path the destination supports. The snapshot keeps
the conversation itself — what you wrote and what the agent answered — whole, reduces each tool
call to a one-line summary, and keeps tool output only from the last two turns, so the new agent
reads a few pages rather than the whole log. Private reasoning is not copied, and tool content
crosses as untrusted context. If Threading cannot read the source transcript because its agent
writes a newer format than this version understands, the continuation is refused with a message
naming that version instead of handing over an empty conversation.

The new chat remembers the whole provider/model path across repeated continuations. Native Chat
shows it in a **Context handoff** divider above the conversation; every session, including
terminal-only OpenCode, shows the retained path in its sidebar hover card. Click the divider's
source endpoint to return to the previous chat. If an older row was deleted, its frozen provider
and model label remains but it is no longer navigable.

On iPhone, open the chat and choose **… ▸ Chat Settings ▸ Continue with…**. The phone asks the Mac
where this chat could continue rather than guessing, so the row is absent when there is nowhere to
go — a chat with nothing recorded yet, or a Mac with only one agent configured. An agent with more
than one login lists them under its own name, as the Mac's menu does. Confirming leaves this chat
where it is and opens the new one on top of it, so Back returns to the conversation it was continued
from.

Claude/Codex Terminal and native Chat use Threading's private paginated history tool. OpenCode
receives the snapshot with its `--file` launch option. Grok Terminal receives a bounded inline
copy because Grok's TUI has no per-launch MCP or file-attachment flag; Grok Chat uses the private
history tool through ACP. Antigravity Terminal receives the same inline copy, because Threading's
tools do not reach it. Very long snapshots keep the newest context and say when earlier
content was omitted.

### Standalone terminals

Choose **New Terminal** from a project's hover **+** to add a terminal row and start its shell.
The process stays alive while you visit other chats or terminals, preserving cwd, history and
scrollback for the app launch. Exit leaves a dormant row; select it and choose **Start Again**
to open a fresh shell in its last directory. Closing the row ends the process and removes its
saved terminal record.

The row remains in the project where it was created, even if the shell changes directory into
another added checkout. Its displayed directory, branch, execution context, and **Start Again**
folder still follow the live cwd; project ownership and inherited settings do not. A
terminal-specific theme wins first; otherwise it inherits from its owning project, then from the
app default.

### Project scripts

A repository can check in a versioned `.threading.json` at its root to name up to 32 commands.
Valid commands appear under **Project ▸ Scripts** and in the **Command Palette**
(**Cmd+Shift+P**).
Each script has a stable lowercase ID, display name and one-line command; it may also name an SF
Symbol, a checkout-relative working directory, and an HTTP(S) preview URL. The complete schema is
checked in at `docs/schemas/threading-project.schema.json`.

Scripts follow the checkout you are actually using. In a managed session, that means the
managed worktree's configuration and directories rather than the original project folder.
Changing `.threading.json` refreshes the menu and an open palette after the save completes.
Malformed files, excessive script lists, escaping or missing directories, control characters and
unsafe preview URLs are shown as unavailable instead of being guessed at or ignored.

Selecting a script shows the exact command and resolved directory in a confirmation that cannot
be switched off. After you choose **Run in Terminal**, Threading creates and selects a standalone
terminal there. The terminal prints the real shell exit code and the preview URL, if there is
one; it does not open the URL automatically.

Discovery never runs repository code. Adding a project, creating a worktree, launching a session,
opening the app, saving the config or waiting on a schedule cannot run a project script. There
are no setup hooks or unattended project scripts; every run starts with your explicit choice and
confirmation in the foreground.

### The shell drawer

**⌃`** (Control-backtick), or **View ▸ Shell**, opens a tabbed drawer underneath the session
you are reading. The first time it opens it holds the session's shell; the **+** at the end of
its strip adds more — another shell, or a browser (private too). Drag the strip above it to
resize; push it on past the drawer's floor and the drawer closes, the same gesture that closes
the sidebar and the display panel at their dividers. A divider says when it is grabbable: the
seam lights in the accent while the pointer is where a drag would pick it up, alongside the
resize cursor, and stays lit for the whole drag. Tabs reorder by drag or their
secondary-click menu, exactly as the display panel's do, and **⌘⇧[ / ⌘⇧]** and **⌘1–⌘9** work
here when the drawer has focus.

It is not a session of its own — shells used to be, and it was the wrong shape: there was no
conversation to resume, no transcript, and nothing to come back to. It belongs to the session
instead, and every session has one.

- A shell opens **where the agent currently is**, not where the session started — a terminal
  session reports its directory, so a shell opened while the agent is deep in a subpackage
  starts there. Sessions Threading renders natively open in the project folder.
- It uses the **session's theme and font**, so it matches the surface above it.
- Each session keeps its own drawer tabs, and its own answer to whether the drawer is open —
  both survive a relaunch (a shell's *process* does not; it restarts on first reveal). The
  processes stay alive while you work elsewhere, so your directory and history are still there
  when you come back; closing a tab ends that tab's shell, and closing the session ends them
  all. The drawer's height is remembered for the window.
- It is hidden while Settings or the new-session composer is on screen — neither is a session,
  so neither has a shell — and comes back with the session when you return to it.

Shell sessions from earlier versions are removed when your state is upgraded. They held
nothing — no conversation, no transcript, and no saved scrollback — and every session gains a
shell of its own in exchange.

### Importing
Conversations you started outside Threading — in a plain terminal, say — can be adopted into a
project and then resumed like any other session.

Select a project and the composer shows an **Import _n_ conversations** offer under its prompt
box once it has finished looking. Opening it lists what was found, newest first — by when the
conversation itself last moved, not when its file was last touched, so a CLI writing
bookkeeping into an old transcript does not float it to the top. A conversation both of your
logins hold a copy of is listed once.

Pick as many as you like: rows take ⌘-click and ⇧-click, and the button counts what you have
chosen. **A choice survives the search that hides it**, so you can search, take what matched,
search again, take more, and import the lot in one go — the count on the button is what is
going to be adopted, whether or not it is still on screen. Imported conversations arrive
already resumable; they are not launched, so selecting one in the sidebar is what reopens it.

Search it by title, by agent, or **by session ID** — paste a whole one, or type any fragment of
one. Each row carries the first eight characters of its ID down the right-hand edge, which is
usually enough to tell two conversations with near-identical titles apart; when your query
matches further into an ID than that, the row slides its window along to show you the part that
matched. Whatever matched is marked in the row, ID included.

Threading finds these by reading the transcripts both CLIs already keep — Claude under
`<config>/projects/`, Codex under `<codex home>/sessions/` — across every account it knows
about. Titles come from Claude's own conversation title where there is one, otherwise from the
first thing you typed.

Two kinds of transcript are deliberately left out:

- Conversations the project already tracks, so nothing is offered twice.
- Transcripts with nothing you typed in them. Codex writes a rollout for its own approval
  reviewer, in the same folder and against the same project, and a session you opened but
  never spoke in has nothing to resume either.

### Restarting a blank or stuck terminal
Right-click the chat row (or open its **⋯** menu) and choose **Restart Terminal**.
This stops its agent, including a process held by the background session host, and resumes
its saved conversation in a fresh terminal. It works even when the terminal cannot accept
Ctrl+D or the row appears dormant. The conversation, account, and checkout stay the same;
any work currently running is interrupted. A failed stop is reported instead of launching
a second agent. This action applies to chats using the Terminal interface.

### Editing a long terminal prompt

In a local Claude Code or Codex terminal, press **Ctrl+G** to edit the current draft in a larger
text window. Claude Code also accepts **Ctrl+X, Ctrl+E**. In OpenCode, use **/editor** or
**Ctrl+X, E**. **Save and Return** (or **Cmd+S** / **Cmd+Return**) puts the text back in the
agent's draft; it does not send the message. **Cancel** or **Escape** leaves the original draft.

Threading supplies its own editor when `EDITOR` is not configured. Set `EDITOR` in your login
shell profile (for example, `~/.zprofile` for zsh) to use a different editor; Codex and Claude
Code also prefer `VISUAL` when it is set. For a GUI editor, its command needs
to wait until you close the edited document (for example, `EDITOR="code --wait"`). The choice
takes effect when you start or restart the terminal session. Remote-host sessions use the
editor configured on that host.

### Closing
- **Cmd+W**: closes the focused drawer/panel tab, or the page on screen — never the agent
- Right-click > **Close Session**: ends the agent, leaving the session dormant and resumable
- Right-click > **Delete Session**: removes it from the sidebar entirely, after asking — the
  agent's own transcript stays on disk and can be imported again, which is what the sheet says
- Hold **⌥** with either menu open for **Close Session Without Asking** or **Delete Session
  Without Asking** — see [Option alternates](#managing)

### Confirmations
When a prompt is open, clicking its parent window brings Threading and the prompt forward,
even after switching to another app. The window's content stays blocked until you answer or
dismiss the prompt.

Some actions stop and ask first. The ones you can safely undo carry a **Don't ask again**
checkbox, and it is remembered **for that one prompt only** — ticking it on the close sheet
does not stop the account-move sheet asking. It is also only remembered **when you go ahead**:
tick the box and then press Cancel and nothing is stored, because the next attempt would
otherwise sail past an action you had just declined.

A few actions ask nothing at all and put the way back on screen afterwards instead — archiving
a session is the one to know about. A question stops you every time you meant it in order to
catch the once you did not; an **Undo** sitting in the corner for six seconds costs only the
mistake.

Statements get the same courtesy as questions. When an extension command finishes, it may
confirm with a short message — "Checks refreshed." — and that alert carries a **Don't show
this message again** checkbox, remembered for that one command only. Failures always show,
whatever you hid: a command whose errors stopped appearing would look like it was working.
Hidden messages come back all at once with **Show All** on the same Settings card.

Everything you switch off this way has a row in **Settings ▸ General ▸ Confirmations**, so
there is always a way back:

- Closing a running session
- Moving a running chat to another account
- Continuing a running chat with another provider
- Switching a running chat's interface
- Quitting with agents running
- Removing an extension
- Revoking all website access

Quitting only asks when an agent is actually running, and never when the Mac is logging out,
restarting or shutting down — a dialog there would stall the system rather than help. The
conversations are kept either way and resume on the next launch; only the turn in flight is
lost. The alert says which of the two you are about to do: it counts the **turns in flight**
when any agent is mid-answer or stopped on a question, and otherwise counts the **sessions
open**, because closing a row of idle agents costs you nothing but their processes. Closing the
window is quitting and asks the same question: decline it, and the window stays open with
everything still running.

**With the background host on, quitting becomes a choice rather than a confirmation.** If sessions
are running in the helper, the sheet offers three answers instead of two: **Leave 3 Running** keeps
them working while Threading is closed and takes them back on the next launch, **Stop Them and
Quit** ends them the way quitting always has, and **Cancel** does neither. Sessions the helper is
not running are counted separately and still close, and the turns it names as lost are only theirs.
This question is never remembered — it names a different set of agents every time — but if you have
switched the ordinary quit confirmation off, that choice is honoured here as leaving them running:
nothing is stopped without somebody asking for it. See **Sessions that outlive the app** under
Settings ▸ Advanced.

Nothing else offers the checkbox. Anything that deletes for good — removing a project,
**deleting a session**, deleting an archived session or a theme, reclaiming build directories,
clearing website data, running an extension command marked destructive, ending a Threading that
has stopped responding or the agent processes a crashed one left behind — asks every time, and
puts **Return** on Cancel rather than on the action. The one way past it is deliberate: holding
**⌥** in the sidebar's project or session menu turns Remove Project and Delete Session into
**…Without Asking** rows, whose names already say what they skip. So does anything that grants access outside Threading: a
website for the browser, a tool call, an unreviewed extension, or a shared chat link. Those
prompts have their own narrower memory instead — "Always Allow This Host" is one host,
"Allow for This Session" is one tool in one chat, and both are revocable in Settings.

### Names
A session is named after its conversation, never after its agent or account — the row's icon
and account mark already say which agent and login it runs on.

By default the sidebar and chat tab follow the agent's own name for the conversation: Claude's
terminal/transcript title, or the canonical thread name Codex keeps for both its terminal and
native interfaces. A `/rename` typed into either CLI is reflected in both places; a Codex rename
made while Threading is closed is picked up the next time it launches. Until the agent has named
the conversation, a session is named after its first prompt.

Renaming a session in Threading pins your own name instead, and it stops following the agent.
The rename sheet's **Use Agent's Name** button hands it back — it appears only when you have
given the session a name of your own, since that is the only time there is anything to undo.
Turn the follow behaviour off entirely under
**Settings > Sidebar > Name sessions after the agent's own title** — sessions then keep their
first-prompt names.

Rename with **Project > Rename Session…** (**Cmd+R**), via right-click in the sidebar, or by
right-clicking inside the terminal and choosing **Rename Session…**.
The current name opens selected: press **Cmd+C** to copy it or start typing to replace it.
Clearing the field shows the **Name** placeholder; confirming an empty field removes your custom name.

**Terminals name themselves after where they are and what they are doing.** A standalone
terminal's row, and each shell tab in the drawer, shows the command currently running in it —
`npm`, `ssh`, `vim` — and falls back to the directory when you are at a prompt: the path within
the project (`Sources/Threading`), or your shell's name (`zsh`) at the project's own folder,
where the project row above already says the folder name. A program that sets its own window
title, like `ssh` or `tmux`, gets to keep it until it exits. Renaming a terminal pins your name
over all of that, exactly as it does for a session.

**Rename with Agent** sits just below it and hands the job to the agent running in the chat.
Threading sends it one line asking it to name the conversation in a few words, and the name
appears in the sidebar when it answers. This is worth reaching for because a chat is named
after its *first* message and keeps that name however far the work moves on — the agent's own
title, in practice, is chosen early and then rarely revisited.

Two things to know. It costs one short turn of your usage, which is why it never happens on its
own. And it appears only when there is an agent running, it is between turns, and **Settings ▸
Tools ▸ This session** is switched on — the agent renames the chat by calling a tool, so with
that group off there is nothing to ask. A name you typed yourself still wins: the agent's name
is stored underneath it and shows through if you ever clear your own.

### Moving a chat to another checkout

Open a chat's **⋯** menu — from its sidebar row, a right-click, or the session header — and
choose **Move to Checkout**. Existing sibling checkouts are listed by branch; **Choose Existing
Checkout…** adopts a worktree that is not in the sidebar yet. The folder must be the root of an
existing, branch-attached worktree for the same Git repository. A branch name by itself is never
enough, and detached checkouts and Threading-managed temporary workspaces are refused.

This moves the chat's real project ownership, not its displayed branch label. Its Threading ID,
provider conversation, name, account, settings, attachments, scheduled messages and earlier Git
checkpoints stay with it. Files, processes, relaunch, Git Review and agent tools use the new
checkout afterwards. A standalone terminal does not move with the chat; its working directory is
independent.

**Share Chat** access stays with the chat. Connected browser and iPhone guests reconnect
automatically when its agent restarts in the new checkout; they do not need a new invitation.

An idle chat moves immediately. If a turn is active, the submenu shows **Pending** and offers
**Cancel Checkout Move**. Threading waits for that turn's final Git checkpoint, moves the chat,
then resumes the same conversation in the new checkout before releasing another queued prompt.
The pending request survives an app restart. Because external commands may have crossed the
boundary in ways Threading cannot attribute safely, that just-finished **Last Turn** comparison is
marked unavailable; the next turn gets a normal checkpoint in the new checkout.

If validation, transcript copying or the ownership transaction fails, the move stays visible as
**Failed** and the chat remains fenced so another prompt cannot enter the wrong checkout. Use
**Retry Checkout Move** after fixing the cause, or **Cancel Checkout Move** to keep the chat in
its current checkout. Failed moves are not silently retried after relaunch.
If the old worktree was removed while a move was pending, Retry can finish the saved move to
its verified destination; Retry and Cancel remain in the menu even though the old folder is gone.

Agents have the same operation through `set_session_checkout(checkout_path, authority_basis,
reason)` and can withdraw it with `cancel_session_checkout_move()`. An agent must call the move
before it starts working in the other checkout and end its current turn so the boundary can
settle. Under **Settings ▸ Tools ▸ Project**, **Explicit Requests** is the recommended default:
a move clearly requested in your prompt proceeds without a duplicate question, while a move the
agent proposes itself asks first. **Always Ask** asks in both cases; **Same Repository** allows
either after Threading's same-repository validation. The claimed authority and reason are kept in
the audit trail.

Asking an agent for a worktree goes through `create_session_worktree(branch, authority_basis,
reason)`, which makes the checkout **and** moves the chat into it in one call. The branch may
already exist or be new, and Threading chooses where the worktree lives so a repository's
worktrees stay together on disk. This is the atomic route, not a requirement: a worktree made with
ordinary Git is detected when a tool starts executing there. Select **Move Chat**, or ask the
agent to call `set_session_checkout`, to adopt it into the sidebar.

### When a chat wanders

An agent can change directory without anything durable moving, so a chat could spend hours
building in another worktree while its row, its branch heading, Review and its hover card all
named the checkout it launched from. Threading compares both the working directory the runtime
reports and the real working directories of its active tool processes with the checkout that owns
the chat. It does not parse prompts or shell commands, and the worktree does not have to be one
Threading created.

The hover card gains a **Working in** line, directly under the branch, whenever the two disagree.
That line appears for any disagreement, including one that can never be resolved by moving, such
as an agent working in a different repository altogether.

A tool process working in another checkout offers a **Move Chat** button. It never moves the
parent chat automatically: a reviewer may inspect another agent's worktree, and a command may
visit an old checkout temporarily. This holds under every Project authority setting. Selecting
the button is an explicit move request and waits for the turn and background work to settle.

The offer appears once per checkout until the chat changes ownership. Its **Mute…** menu offers
**Mute this chat** for that conversation and **Mute all checkout notices** for every chat. Both
choices survive app restarts and affect automatic checkout-move notices. **Working in** markers, manual
move controls, completion notifications and sounds keep their usual behavior. Turn notices back
on with **Session Options ▸ Unmute Checkout Notices** or **Unmute All Checkout Notices**, or use
**Toggle Checkout Notices** / **Toggle All Checkout Notices** in the command palette.

A change reported by the parent runtime itself can still follow the Project authority policy.
Threading waits for the final Git checkpoint, shows a pending receipt, moves the chat, and
restarts the same conversation there. **Always Ask** requires the Move Chat button for this
case too. Returning home cancels a deferred automatic move. Review and Overview tabs rebind to
the destination after a committed move.

### Copying identifiers and paths
Everything about a chat that is needed *elsewhere* sits in the right-click menu's **Copy ▸**
submenu:

- **Agent Session ID** — the agent's own id for the conversation: what a `--resume` takes in
  a terminal and what the transcript file on disk is named after. It appears once the agent
  has named the conversation, so a chat that has never launched does not offer it.
- **Threading ID** — Threading's own id for the chat. It never changes: not when the
  conversation moves to another account, not when it continues with another provider, not
  across resumes. It is what extensions, support files and the diagnostics journal key by,
  so it is the one to quote when the question is about the app. For Claude and Grok the two
  ids are the same string, because Threading mints the id and hands it to the agent; Codex
  and OpenCode name themselves, so there the two differ.
- **Worktree Path** — the checkout the session runs in: its project's folder.
- **Transcript Path** — where the agent's transcript lives on disk, for grepping or quoting.
  Shown when Threading knows how to find it (Claude and Codex).

A standalone terminal carries the same **Copy ▸** submenu with its own **Threading ID** and
the **Worktree Path** of the checkout it is currently standing in.

### Referring one chat to another: drag the row
If what you copy the id *for* is to tell another agent about that chat — "ask the one working
on the parser how far it got", "pick up where this session stopped" — skip the clipboard and
**drag the session's row out of the sidebar into the other session's input**. The row becomes
a reference written for the agent reading it, in whichever form that input takes:

- Dropped on a **terminal**, it is pasted as one bracketed line — `[Threading session
  “Fix parser crash” — Claude Code, Threading id …, in this project. Reach it with the
  Threading MCP tools: … mail_send to "…" …]` — and you type your sentence
  after it. The bracket is where the reference stops and your words begin, the same way the
  CLI's own `[Image #1]` token works.
- Dropped on a native **Chat** composer, it becomes a receipt chip named after the row, beside
  the message like a comment or an image, and the same words travel with your turn. Open the
  chip's menu to see the id or to remove it.

The words change with where the row lands. Dropped on a session in the same project or another
added local checkout of the same repository, the
reference tells the agent that `list_sessions` reports the session's state, that `mail_send`
to the Threading id leaves it a message, that `send_to_session` hands it a turn when that is what
you asked for, and that `watch_session` waits for it. Dropped on a session outside that scope it says the tools cannot reach it. Dropped on a runtime whose surface has no Threading tools (an OpenCode, Grok or
Antigravity TUI, or with **Settings ▸ Tools ▸ Other sessions** switched off) it says that too. Dropped on
its own session it says "it is you". In every case the agent's own session id and the
transcript's path follow, marked as *not* Threading ids, so nothing gets fed to the wrong tool.

Only session rows drag; projects and branch groups stay put. A shell drawer refuses the drop —
a shell has no agent to read a brief written for one — and so does every other text field, so
the pointer's badge tells you where a reference can go before you let go.

### Permission mode
How much a chat may do before it stops to ask. Claude Code and Codex support it, in one set of names:

| Mode | What it does |
|---|---|
| **Manual** | Asks before making any change. |
| **Plan** | Reads and proposes. Changes nothing. |
| **Accept Edits** | Edits files without asking. Commands still ask. |
| **Auto** | Claude and Grok decide when to ask. For Codex this appears as **Auto (Approve for me)**: eligible requests that cross the sandbox go to a reviewer agent instead of interrupting you. |
| **Don't Ask** | Never interrupts — *refuses* anything that would need approval. |
| **Bypass Permissions** | No permission checks at all. |

Don't Ask and Bypass Permissions sound alike and are opposites: Don't Ask keeps quiet by saying
no, Bypass keeps quiet by saying yes.

Set it in three places:

- The **mode chip** in the composer, on the row inside the prompt box beside the model, when
  starting a chat.
- A single chat's **⋯** menu has a **Permission Mode** submenu. A mode that comes from a
  *setting* — Settings ▸ Chats, or the agent's own configuration — is marked *(default)* where
  it stands in the list rather than repeated above it, and choosing it keeps the chat inheriting.
  A mode merely *seen* being used is marked *(last used)* and is an ordinary choice: picking it
  pins it to this chat, because nothing would apply it on its own. The submenu then opens with
  **Use Agent's Setting**, which is also what you get when nothing can name a mode at all.
- **Settings > Chats > New sessions start in** sets what new chats use. *Agent's Setting* is the
  default and changes nothing — Claude's own `permissions.defaultMode` and Codex's `config.toml`
  still decide. Threading reads both, so the chip and the menu can still name the mode you will
  get: Claude's four settings layers (a managed policy, the project's `.claude/settings.local.json`
  and `settings.json`, then your account's), and Codex's `approval_policy`, `sandbox_mode`, and
  `approvals_reviewer` values. Codex's own Read Only preset reads as **Manual** and its Default
  preset as **Accept Edits**; **Approve for me** appears only when the reviewer is `auto_review`. A repository
  cannot grant *Auto* to itself — Claude ignores that one value outside your
  own settings, so Threading does not report it either.

Codex has no plan mode of its own, so Plan there stops it writing but does not ask it to plan;
the menu says so. Changing a running chat's mode applies the next time it launches — Claude's
own Shift+Tab moves it in the meantime, and Threading cannot see that. A Codex chat that resumes
keeps the mode its conversation last ran in, because Codex does not accept a new one on resume;
a changed mode applies to the next new Codex chat. A resumed Codex terminal chat therefore has no
**Permission Mode** submenu, and its Overview shows the mode as *The conversation's own*.

When a Codex terminal chat stops before it gets going, the lines Threading adds start with
`Threading:` and say why — a private folder with the wrong permissions, Codex's background server
quitting before the chat could connect, or Codex exiting right after it started — followed by the
last lines of that server's log. The log is kept at `/tmp/threading-codex-<your user id>/<chat>.log`
until the chat next starts.

OpenCode keeps its richer per-tool policy in `opencode.json`; its `--auto` option is not one of
these six postures. OpenCode sessions therefore show no Threading Permission Mode control.
Grok accepts all six postures directly; Manual is sent using Grok's spelling, `default`.

Antigravity offers all six. Manual, Plan, Accept Edits and Auto run in Antigravity's own
`default`, `plan`, `accept-edits` and `auto` modes — set with `--mode` in its terminal, and told to
the agent before each turn in Chat. Bypass Permissions runs `default` too: the terminal adds
`--dangerously-skip-permissions`, and in Chat Threading approves whatever Antigravity asks.
Antigravity has no Don't Ask mode: in Chat, Threading declines what it asks; in its terminal, it
asks you. Its Auto needs Antigravity's terminal sandbox and is not offered to business accounts;
without it, Antigravity runs as Manual. The menu notes both.

In a Native chat, a permission card appears only where the agent itself would have stopped to
ask:

- **Claude** asks through Threading in Manual, Plan and Accept Edits (commands only). In
  **Auto**, Claude's own checks decide and Threading shows no card. What counts is the mode the
  running chat is in: a mode picked from the sidebar applies at the next launch, so until then
  the chat keeps asking.
- **Codex** asks only when its own approval policy says so, in every mode. **Auto (Approve for
  me)** hands those questions to Codex's reviewer agent instead of you, and a chat that inherits
  `approvals_reviewer = "auto_review"` from `config.toml` behaves the same way.
- **Grok**, **Cursor** and **Antigravity** show a card each time the agent asks — except an
  Antigravity chat in Bypass Permissions or Don't Ask, where Threading answers for you.

Read-only commands never ask. An automation run never shows a card either: its approved
allow-list answers instead.

### Auto-compact window

How full a Claude chat's context may get before Claude summarises it to make room. Claude decides
it when the chat starts, from the first of these that states one: the chat's own choice, then the
project's `.claude/settings.local.json`, then the project's `.claude/settings.json`, then your
account's `settings.json` (where `/autocompact` saves it, per model), and otherwise the window
Claude tunes for the model (**Auto** — 1M on Opus 5.5). Compaction happens about 33k tokens
before the window is full, so a 500k window compacts at about 467k. A window set in the project's
`settings.json` therefore governs every chat in that repository, and a chat in a worktree on an
older branch follows whatever that branch's file says.

See and change it in three places:

- A chat's **⋯** or right-click menu has an **Auto-Compact** submenu beside **Permission Mode**:
  **Auto**, 200k–1M and **Other Size…**. The window the chat follows now is marked where it
  stands with where it comes from — *500k (project setting)* — and choosing it keeps the chat
  following that file. Any other row pins this chat to its own window; no file is changed.
- **Overview ▸ Info ▸ Session Settings** shows the window with its source and, under it, a bar
  of how full the context is with a mark where it compacts. Click the row for the same choices.
- **Set Auto-Compact Window…** in the command palette asks for a chat and then a size: `650k`,
  `650000`, `0.65M` or `auto`, or the button that returns it to its file.

Hovering a Claude chat's row names its window and source in the hover card. A chat with a window
of its own also carries the row's **own settings** mark, and the card says so.

The choice applies the next time the chat starts, because Claude reads it only at startup.
While a running chat is between turns, the menu and Session Settings offer **Restart Chat Now**,
which resumes the same conversation with the new window; a terminal chat restarts like
**Restart Terminal**. A window smaller than what is already in the context compacts at the next
message. Codex, Grok, OpenCode, Cursor and Antigravity chats have no such window and show no control.

### Session Settings

**Overview ▸ Info** begins with **Session Settings**: what the chat runs with and where each
value comes from — the auto-compact window, model, effort, permission mode, prompt cache (five
minutes or an hour, from Claude's settings, or chosen by plan), speed and account. Auto-compact
and permission mode can be changed from their rows; model, effort and speed are changed where
they are today, in the composer. The folder and branch stay in the header above.

### Conversation speed

**Settings > Chats > Claude sessions start in** and **Codex sessions start in** choose how
Claude and Codex sessions start,
independently:

- **Agent's Setting** leaves the decision to Claude Code or Codex. This is the default, so an
  existing Claude `fastMode` choice or Codex `service_tier` configuration keeps working exactly
  as it did before Threading exposed the setting. The speed chip still names the speed you will
  get rather than saying "Agent's Setting": Claude's fast mode starts off unless your settings
  turn it on, so a chat that has chosen nothing reads **Standard**.
- **Standard** explicitly turns Fast off. It also overrides an account configured for Fast.
- **Fast** explicitly requests the provider's faster service on supported models. Fast uses more
  credits than Standard.

The choice applies to both **Terminal** and **Native** sessions on their next launch or resume.
The speed chip in both the **new-session draft** and a **Native reply box** offers **Follow General
Setting**, **Standard**, and **Fast**. Standard or Fast is saved for that chat and takes precedence
over the Chats setting; Follow General remains linked to the provider-specific choice above rather than
copying its current value. A scheduled draft freezes that choice with the rest of its session
options. If the Chats setting is Agent's Setting, returning a running Native chat to Follow General takes
effect the next time it starts because there is no generic live command that restores a
provider-owned setting. For Claude, a known non-Opus model stays Standard even when the app
default is Fast, because a speed preference must not silently replace an explicit model choice.

**The chip wears a bolt only while it says Fast.** Standard shows a dial instead — the same rule
the status card follows, where a bolt appears in Fast mode and nothing marks Standard. A bolt
means one speed everywhere in the app rather than naming the setting it belongs to.

### Scrolling in a Claude terminal
Claude Code can draw its interface two ways. On the **alternate screen** it keeps and scrolls
its own transcript, and the terminal around it holds nothing: Threading's scrollbar, its find
bar and a paired iPhone all have only the current page to look at. On the **main screen** the
conversation lands in Threading's own scrollback, where all three can reach it.

Claude's own default is the alternate screen. Threading's is the main screen:

- **Settings ▸ Integration ▸ Claude Code ▸ Scrolling in new Claude terminals** sets what new
  Claude terminals do. *Terminal's own scrolling* is the default. *Claude's fullscreen
  renderer* asks for the alternate screen instead, and *Follow Claude's setting* states
  nothing at all, leaving Claude's `/tui` choice — and anything it has decided for itself on
  this machine — in force.
- A single chat's **⋯** menu has a **Session Options ▸ Interface ▸ Terminal Scrolling**
  submenu with the same two answers plus an inherit item that follows the setting above.

Both apply the next time that session launches or resumes; a running one keeps the screen it
started on. Natively rendered conversations are unaffected — they are not a terminal, and
Threading draws and scrolls them itself.

One thing worth knowing if you also use Claude outside Threading: when Claude's fullscreen
renderer fails to start twice on a machine, Claude turns it off there and remembers, which its
`tui` setting cannot override. Threading's two decided answers are stated in a way that outranks
that record, so *Claude's fullscreen renderer* here means it, and *Follow Claude's setting*
leaves it alone. Inside Claude, `/tui fullscreen` clears the record.

### Claude's Remote Control
Claude Code can hand a session to claude.ai and the Claude mobile app so you can check on it
or reply from your phone. That is Claude's own feature, not Threading's Remote Access below —
the two are separate, and a session can use either, both, or neither.

Claude normally decides this account-wide, in its own `/config`. Threading lets you set it per
chat instead:

- **Settings > Integration > Remote Control for new Claude sessions** sets what new Claude sessions do. *Follow
  Claude's setting* is the default and changes nothing — the account's `/config` still
  decides. *Always on* and *Always off* override it.
- A single chat's **⋯** menu has a **Session Options ▸ Claude Remote Control** submenu:
  *Always On*, *Always Off*, or the inherit item, which follows the setting above. This is the one to reach for
  when you want everything reachable from your phone except one conversation.

Both take effect the next time the session launches or resumes. A chat that is already
connected stays connected until then — to disconnect one immediately, run `/remote-control`
inside it.

### Moving a conversation to another account
Hover a session's **⋯** menu and, when you have more than one login for that agent, a **Move
to Account** submenu lists the others. Choosing one moves the whole conversation there — it
resumes on the new account with its full history, exactly where it left off. Useful when one
account hits its usage limit and you want to carry on under another.

On iPhone, open the chat and choose **… ▸ Chat Settings ▸ Account**. The row names the current login
and the **Usage** row under it carries its latest reading; each destination in the menu carries its
own. The phone asks before moving because the running agent is stopped; after the Mac copies the
transcript and changes its route, the same chat reopens under the selected login.

It works because a conversation is just a transcript on disk that the agent replays each turn,
so moving it is copying that file into the other account and pointing the session at it —
Threading never touches your login. The original is left untouched, so you can move back the same
way. A running session is stopped first, then moved.

Same agent only: a Claude conversation moves between Claude accounts, a Codex one between Codex
accounts. Moving *across* agents (Codex ↔ Claude) is a different thing entirely — their
histories aren't interchangeable — and isn't offered here. That is what
[Continue with…](#continuing-with-another-provider) does instead, on the Mac and on iPhone.

One thing to keep in mind: moving to another account to keep working past a limit is fine when
the accounts are genuinely separate (your personal and your work login, say). Rotating through
accounts purely to dodge usage limits is the pattern Anthropic's terms discourage — so Threading
never moves a conversation on its own unless you have asked it to, in advance and in writing, per
chat or per checkout (see [Limit recovery](#limit-recovery)); and even then it stops after a few
moves in an hour rather than working its way around your logins.

### Sending something later

Both places you write a message can send it later instead of now.

**In a chat**, a chevron sits beside the send glyph. **On the new-session screen**, a clock button
sits beside **Start session**. Both open the same offers:

- **In an hour**, rounded to the next five minutes.
- **Tomorrow at 9:00**, and **Monday at 9:00**.
- **When the 5-hour window resets** and **when the weekly window resets** — each showing the time
  and how far off it is, read from the login the session will actually run on. If the model you
  have chosen is metered separately, it is *that* window you are offered, because that is the one
  which will stop you.
- **When a conversation finishes…** opens a searchable list of agents that are working now. Pick
  one and the message is sent when that conversation's current turn, including any background
  work the agent reports, is finished. Only conversations that report reliable turn boundaries
  are offered; Threading never schedules unattended work by guessing that a terminal looks quiet.
- **Custom time…** opens a sheet with two lists side by side: the next fortnight of days, and
  every quarter hour of the chosen one. Both scroll, both take a typed `14` to jump, and the line
  under them states the moment you have picked and how far away it is. Times that have already
  gone today are not offered, and a today with nothing left in it drops out of the day list. The
  sheet names your time zone.

What is waiting appears in a strip above the box — in a chat, above the queue of messages waiting
for the current turn to finish. ✕ unschedules a row. Scheduling clears the composer, exactly as
sending does.

Click a waiting **session start** to edit it in place. The schedule stays exactly as it was —
the row keeps its time, and would still fire on it — while the brief, the pictures and the
session's configuration open in the composer for rewriting. The Start button becomes **Save
changes** (same **⌘↩**), a **Cancel** appears beside the box for backing out, and picking a
moment from the clock while editing moves the schedule to that moment as it saves. A half-typed
draft the box was holding comes back when the edit ends, and opening a second waiting row saves
the first. The same edit opens from the scheduled conversation's own pane (**Edit**, beside
Start now) and from its sidebar row's menu. In a chat, clicking a waiting reply still moves it
back into the box for rewriting, as before.

**Threading has to be running.** It is an app on your Mac, not a server. If a scheduled moment
passes while Threading is closed, nothing is sent: the message is marked as missed and waits for
you with a **Send now** beside it. That is deliberate — an agent starting work on Friday's
instruction at Monday breakfast, spending your usage and touching your checkout with nobody
watching, is not something an app should decide on your behalf.

A message waiting for another conversation is not treated as a missed clock time. After a
relaunch it stays armed until Threading observes a later reliable turn ending; an idle-looking
conversation at startup is not assumed to have finished while the app was closed. If the watched
conversation is deleted, the scheduled words stay in the strip with the failure explained.

A scheduled message will **wake a session whose agent has stopped**, because that is the whole
point of scheduling one overnight. Two limits on that. A session running in the agent's own
terminal is never typed into unattended — a resumed Claude often asks whether to summarise the
conversation or read it in full, and Threading will not answer that question with your message —
so those wait for one click instead. And a session that is mid-turn when the moment arrives is
waited on rather than interrupted.

**Images are scheduled with the message.** Threading copies each attached picture into its own
storage the moment you schedule, so the send no longer depends on the temporary file the
screenshot arrived in — that file is free to disappear over the weekend. The waiting row counts
what it is holding ("Fix this bug · 2 images"), and when the message finally goes the pictures
are filed with the session like any other attachment, so they appear in its Attachments pane.
Editing or sending a waiting message hands the pictures straight back to the composer.

The clock stays pressable whenever a start cannot be scheduled — no project chosen, nothing
written yet — and opening it shows the reason instead of a list of times.

If you schedule against a usage window's reset, **Settings ▸ Usage Windows** decides what happens
when the moment comes and the window has not actually turned over: send it anyway, wait once for
the new reset (the default), or keep waiting until it frees.

### Limit recovery

When a running terminal session is refused over its account's usage limit, Claude Code stops in
one of two ways — on a chooser ("Stop and wait for limit to reset / Upgrade your plan"), or by
just printing "You've hit your session limit · resets …" and returning to its prompt — and
without help the session sits there either way. Threading reads the refusal from the session's
own transcript and, by default, says so on the row: the spinner ends and a **red triangle**
takes its place — a different shape from either attention dot, because this is not a question
you can answer. Hover the row and the card names it, with the reset time in the provider's own
words ("Stopped · usage limit resets 1:20pm (Europe/Rome)"). Nothing is typed into the session.

The triangle stays until the conversation actually runs again — sending it something, or a
scheduled continuation landing. Looking at the row does not clear it: neither of the chooser's
options gives the account any allowance back, so a session that still cannot work goes on saying
so.

**Continue at Reset** automates the routine instead: when the chooser is up Threading answers it
with **Stop and wait** (found by its words, never by its number); when the CLI only printed the
notice there is nothing to answer and nothing is typed. Either way it then schedules a
**continue** message for the moment the binding window resets, and the session picks its work
back up on its own. The continuation rides the ordinary scheduled-messages machinery, so it
shows in the strip above the composer, obeys the has-the-window-really-reset rule above, and
can be removed there like any other scheduled send. Upgrading your plan is never chosen, under
any setting. Every step is written to the diagnostics journal (**Help ▸ Reveal Diagnostics
Log**), so if a recovery ever stands down you can read exactly what it saw and why.

**Continue on another login** is the other way to keep going, and it does not wait: Threading
stops the agent, moves the conversation to one of your other logins for that agent, and queues the
**continue** there. Two forms, and the difference is who chooses the login:

- **Continue on the Best Login** ranks your other logins the same way the strip below does — by
  how far each is behind its own burn — and takes the one with the most room.
- **Continue as _(a named login)_** always uses that one. If it turns out to be spent too,
  Threading stops and says so rather than quietly picking a third; the strip then offers whichever
  login now ranks best, for you to press.

Either way the target's usage is re-read from the provider first, and a login without room is
refused rather than used. A conversation that has already moved between logins several times in
the last hour stops moving by itself — a backstop against a fault turning this into login-hopping
— and the session is flagged with the strip's offer instead. Upgrading your plan is never chosen,
under any setting.

Moving stops the agent. Threading starts it again on its new login by itself, whether or not you
have the session open, and sends the **continue** once the agent is up, so the conversation
carries on by itself. The same happens when a conversation waiting for a reset is not running
when its moment comes. This is the one send for which Threading starts a stopped terminal by
itself, because you chose in advance that this conversation carries on; every other scheduled send
to a stopped terminal still waits for you to open the session. Threading starts it once: if the
agent does not come up, the **continue** does not go through, the strip says so and the row is
flagged. If Claude asks about resuming a large conversation that sat idle for over an hour, which
is likely after a long wait, the **continue** does not go through either and the strip says so;
the agent is left running.

You can set any of this for **one chat**, for **a whole checkout**, or for everything:

| Where | Sets it for |
|---|---|
| A session's **Session Options** ▸ **When the Limit Is Reached** — right-click the row, use its `⋯`, the pane header's Context button, or **… ▸ Chat Settings** on iPhone | that conversation |
| A project row's **When the Limit Is Reached** — right-click the row, or use its `⋯` | every chat in that checkout that has not answered for itself |
| **Settings ▸ Usage Windows ▸ Limit recovery** | everything that has not answered for itself |

A chat's menu lists your logins by name, because a chat runs exactly one agent. A checkout and
Settings speak for chats of several agents at once, so they offer **Continue on the Best Login**
instead — the version that means "whichever of *that* chat's logins has room".

**With [companies](#companies) on**, a chat whose account belongs to a company that switches
accounts follows that company unless the chat or its checkout chose otherwise. The chat's menu
then shows **Follow Sonda** (with your company's name), and a checkout's shows **Follow Company or
Settings**. It is always the company of the account the chat is on, whichever company the project
belongs to. Inside a company a chat only ever moves to another of that company's accounts for the
same agent, and the strip only offers those; **Move to Account…** still lists every account.
When every account of the company is out, the chat waits for whichever comes back first, its own
included, moves there if it has to and continues. The strip says what happened, for example
"Moved to Sonda02 after Sonda01 ran out of Fable usage. Continued on its own." or "Every Sonda
login is out. Waits for Sonda02 at 18:40." While it waits, hovering the chat's row says the same,
"Waits for Sonda02 at 18:40". Hover the row to see where it last switched from and when, even
after a relaunch. Chats drawn in Threading's own Chat view are carried on the same way as
terminal chats.

The narrower setting wins, and a chat you have not touched keeps *following* its project and
Settings — so arming a checkout later still reaches it. A chat inside an armed checkout can still
opt out, and the tick always shows what will actually happen rather than only what that one
record says.

A row that has been set differently from the ones around it carries a small **slider mark** after
its name. It appears only for settings that change what Threading does while you are not watching
— this one and muted notifications — never for a theme or a sound, which announce themselves by
being seen and heard. Hover the row and the card spells out which ("Continues at reset").

### Curfew: ending a session at a time

A curfew is the opposite of a scheduled start: the moment Threading stops spending a session on
its own. The case it was built for is the overnight one — your 5-hour window resets at 04:00
while you sleep, you want a session to use what is left of *this* window (say, with the agent's
own `/loop` or `/goal`), and you do not want it eating into the fresh one. `/loop` and `/goal`
have no clock of their own; the curfew is the clock.

**Setting one.** When writing a new session, the moon beside the clock (**Set a curfew for this
session**) offers the same kind of choices the clock does — *In an hour*, *In 3 hours*, *Tonight at
23:00*, **Until the 5h window resets**, **Until the 7d window resets**, *At quiet hours*
when you have them, or a custom time. The choice becomes a chip in the footer ("Until 04:00";
hover it for the whole plan) and is armed the moment the session starts — never while a scheduled
start is still waiting. For a session that is already running, the row's menu has a **Curfew**
fold, and a native chat shows the same chip while a curfew applies.

**Stopping at a usage percentage.** In the same menu, choose **At usage percentage (7d)**
(or another window), then a preset or **Custom percentage…** for any whole percentage from 1 to
100. **80%** means the account's total used capacity in that window, including other sessions;
it is not an additional 80% for this chat. The choice applies only to this session. A scheduled
session arms it when it starts.

Threading checks about once a minute while running and holds the session on the first fresh
reading at or above the threshold. A current reading already over the threshold holds it
immediately. Missing, expired or failed readings cannot trigger it. Usage can overshoot between
readings and during your configured interrupt grace period; choose **At the curfew** for the
interrupt setting if you want an in-flight turn interrupted as soon as the threshold is seen.
No wrap-up message is sent for a percentage curfew. Once triggered, it stays held across usage
resets and app restarts until you choose **Lift Curfew**.

An **Until … window resets** choice follows the **specific row you picked**. Its displayed reset is the latest
time Threading will stop, but a provider-proven early reset of that same window stops it sooner.
So choosing **7d** will react to an announced or unannounced 7d reset and will **not** react to the
5h/Spark reset. An unused rollover does not count as a reset: Threading requires observed used
capacity to be restored. If an early reset triggers the curfew, Threading does not send a wrap-up
afterward, because that message would spend the capacity that was just restored.

**What happens.** Three moments, with margins you set once in Settings:

- **Ten minutes before**, if the agent is mid-turn, Threading sends it a wrap-up: end any loop,
  commit what is safe, write a handoff note, then stop. An idle session gets nothing — waking it
  would spend the very thing the curfew protects.
- **At the time**, Threading stops sending the session anything on its own: queued messages wait,
  scheduled sends stand aside, other agents' messages are refused. Your keyboard still works.
- **Five minutes after**, a turn still running is interrupted — Stop on a native chat, Escape on a
  terminal. A loop that keeps restarting is interrupted again, but only when nobody is watching
  (a turn you start in front of the session is yours), and at most three times; after that the
  curfew gives up and tells you, or — if you chose **Stop the agent** in Settings — stops the
  agent, keeping the conversation on screen so **Resume Session** picks it up where it left off.

The row wears the small "has its own settings" mark while held, and the strip above the composer
reads like a ledger in the morning: *Curfew since 04:00 · wrap-up sent 03:50 · interrupted 04:05
×2*. **Lift Curfew** is always there, because the rule is yours. Terminals whose agent cannot be
interrupted safely get the hold only, and the strip says so.

**Quiet hours** (Settings ▸ Usage Windows) are a curfew every session follows nightly — 04:00 to
08:00 by default — unless a project or a session is marked **Exempt from quiet hours**; lifting
one night's curfew lifts it for that night only. A curfew never deletes or closes anything:
the conversation stays in the pane, and what it did is written to the diagnostics journal.

### Continuing on another login, in one press

When a session stops at its limit and you have another login for the same agent with room left,
a strip appears directly below that session's pane header:

> ⚠ Limit reached · resets 9:40pm (Europe/Rome)  ·  **Continue as Nova Hartley · 5h 12% · 7d 40%**  ·  **Wait for Reset**  ·  ✕

Pressing the first button moves the conversation to that login and sends it a **continue**, so the
work carries on where it stopped. It is the same move as **Move to Account** above with the
follow-up message attached, and it asks nothing further: the button already names the login, its
current usage, and what pressing will do.

This also works after a Claude chat moves to another checkout: Threading follows its live
conversation file, so the limit is detected and the continuation includes work done after the move.

**Wait for Reset** is the other answer, and it needs no second login — so the strip appears even
when you only have one. It does there and then what **Continue at Reset** above would have done
in advance: answers the CLI's chooser if one is up, and schedules the **continue** for the moment
the window resets. Use it when a session has already stopped and you did not arm it beforehand;
ticking the checkbox at that point would only decide what happens the *next* time, since the
refusal in front of you has already been read.

Once taken, the offer goes away and the pending send shows in the scheduled-messages strip above
the composer, where you can remove it like any other. If it cannot be scheduled — no usage
reading yet, or the session is not showing the limit prompt — the strip says so rather than
failing quietly.

Which login is offered is not simply the emptiest one. Threading ranks your other logins for that
agent by how far each is *behind its own burn* — an account 40% spent four hours into a five-hour
window has more left in practice than one 30% spent in the first hour — and judges each on the
window that would stop it first, including a window that meters only the model this session runs.
A login with no reading, one whose reading has gone stale, or one already past three quarters of
any window is not offered at all. If none qualifies, no strip appears.

Before anything moves, the target's usage is re-read from the provider. If it turns out to be
close to its own limit after all, nothing is moved: the strip says so and the button dims. It
will not quietly pick a third account for you — when the readings move and another login
qualifies, that is a fresh offer for you to press.

✕ puts the offer away for this refusal. It comes back if the session is refused again.

This needs no setting, and it is the answer for a session that has *already* stopped: the strip is
in front of you, and the button names the login, its usage and what pressing does. Arming
**Continue on another login** above is the same move decided in advance — it runs with nobody
watching, which is why it is something you switch on rather than something you discover, and why
it has a backstop the press does not need. A press cannot become a loop; a fault can.

Both surfaces offer it: a session running in Threading's own chat view shows the strip above its
composer, and one running in the agent's terminal shows it under the terminal, where you would
have typed the answer yourself. Sessions whose agent has only one login never see it.

## Agents & Accounts

If a Codex model appears in the CLI but is missing in Threading, choose **Refresh Models** in
**Settings ▸ Agents & Accounts**, or run **Refresh Models** from the command palette. It reloads
the model list for every enabled Codex account without starting a conversation. Settings shows
progress and any accounts that could not refresh; the palette action reports its result when
finished. Refreshed catalogs include reasoning levels and Fast mode and survive app restarts;
an older Codex client cannot replace them with its older list.

Threading supports six coding-agent runtimes, but each runtime does not expose the same account
model:

| Agent | Threading-managed logins | Sign-in ownership |
|-------|---------------------------|-------------------|
| Claude Code | Multiple | **Add Login** in Threading; Claude owns the browser flow and credential |
| Codex | Multiple | **Add Login** in Threading; Codex owns the browser flow and credential |
| Grok | One | Sign in inside Grok's terminal UI |
| Cursor | One | Run `agent login`; Threading uses that Mac login |
| Antigravity | One | Run `agy` once and sign in with Google; Threading uses that Mac login |
| OpenCode | Provider accounts stay inside OpenCode | Use `/connect` in OpenCode |

The complete roster appears in onboarding and **Settings ▸ Agents & Accounts**, so a missing
**Add Login** button means that runtime does not expose a routed multi-account home—it does not
mean Threading lacks support for the agent.

Both CLIs support multiple logins by pointing an environment variable at an alternate config
directory. Threading finds these automatically and offers each one when you create a session.

| Agent | Default | Alternates | Redirected by |
|-------|---------|-----------|---------------|
| Claude Code | `~/.claude` | `~/.claude-*` | `CLAUDE_CONFIG_DIR` |
| Codex | `~/.codex` | `~/.codex-*` | `CODEX_HOME` |

If an agent has only one login, nothing changes — it stays a single menu item. With more than
one, **New … Session** becomes a submenu listing the accounts.

### How accounts are named

Where you *pick* an account — the composer's chip and its menu, and **Move to Account** — each
login is named after the person, derived from the address the CLI is signed in as:
`nova.hartley3@example.com` shows as **Nova Hartley**. Aliases are named after the agent
(`claude-nhartley`, `claude-ikeller`), which makes two logins differ by a few letters in the
middle of a word; the address is what actually tells them apart. Two logins belonging to the
same person fall back to showing the addresses, since that is the one thing guaranteed to
differ.

Your alias still names sessions started on that account, and is still what you edit in
**Settings ▸ Agents & Accounts**.

Each account in that menu also carries a **ring** showing how much of its most-pressed window
is spent — grey while there is room, orange past three quarters, red when it is nearly gone.
The percentages are still written out beside it; the ring is there so three accounts can be
compared at a glance instead of by reading six numbers.

Usage is also shown beside destinations in **Move to Account**, **Continue with…**, and the
per-account choices under **When the Limit Is Reached**. On iPhone, the same choices in
**Chat Settings** show usage below each account name. Readings help you compare accounts;
choosing one still uses the usual move, continuation or recovery action.

### Naming
If you have a shell alias pointing at an account, Threading uses your name for it. Given:

```bash
alias claudenh='CLAUDE_CONFIG_DIR="$HOME/.claude-nhartley" claude'
```

the account appears as **claudenh** rather than `claude-nhartley`. Accounts are found by
scanning for config directories, so they appear whether or not you have an alias; aliases only
supply the label.

Sessions on an alternate account are marked by the account's icon in the sidebar — its
emoji if you have chosen one, otherwise a lettered badge from the account's name. Hovering
the row shows the full account name.

### Icons and names
**Settings > Agents & Accounts** lists every discovered account. Click **Appearance…** or the
account icon to edit its full name, short name, badge and colors. **Shared account appearance > Customize…** sets the
defaults for all accounts.

Badges support automatic initials, up to three letters, one emoji (including joined emoji),
a chosen image, or no badge. Choose foreground and background colors with the swatch or a hex
value. **Automatic** selects the derived background or a contrasting foreground; a blank field
inherits the shared setting. Images are centered and cropped to a circle; choose a file under
4 MB. Threading keeps a normalized 64-pixel copy.

**Apply to** selects all surfaces or an override for Sidebar, Chooser, Details, Usage or
Notifications. Each surface can inherit or override badge visibility, account-name visibility,
email visibility, short-name use and the default account's sidebar badge. These choices affect
identity where that surface already shows it; they do not add an email to every sidebar row.
Notifications use the chosen account label; macOS owns notification icons and colors.
The pinned preview compares Sidebar, Chooser, Details, Usage and Notifications while you type.
The iPhone preview follows the selected surface; its caption says which location it represents. Changes save when you leave a field or close the editor.

A session keeps its provider's mark, with the account badge on its corner. Automatic mode uses
your existing emoji, then a discovered avatar, then an initial derived from the login email
(or name when no email is known). The background hashes the full email, so accounts sharing an
initial can still differ. Default accounts omit the sidebar badge unless you enable it.
The paired iPhone receives the resolved presentation and badge images from the Mac; older hosts
continue to use the phone's original rendering. The iPhone's local **Account badge** switch
controls whether the session action disc shows its account badge. It is on by default when the
Mac supplies a visible badge.

Automatic avatars use Gravatar, then GitHub accounts whose public profile email matches.
**Settings > Sidebar > Discover account avatars** controls these lookups. Chosen images work
independently of automatic discovery.

Clearing the full-name field restores the automatically resolved name. **Restore this surface**
clears that surface's overrides; **Restore Appearance** clears the account's name, short name,
legacy emoji and all appearance overrides. Account enablement, credentials, model preferences
and usage limits remain intact. Identity settings and accessibility retain the full account name
even when another surface hides or abbreviates its visible label.

**Add Login** creates a bounded isolated home for Claude Code or Codex, launches that provider's
official browser sign-in, and registers the location only after the provider verifies it. Threading
never receives or stores the credential. A Claude login added this way opens its first chat straight
away. Claude Code's first-run walkthrough, which would ask you to sign in again, is marked done, so
its theme picker is skipped too; use `/theme` to change the theme. Existing `~/.claude-*` and
`~/.codex-*` homes are still found automatically. Threading does not delete provider homes; switch a
login off when you no longer want it offered.

### One-year sign-in for Claude

**Settings ▸ Agents & Accounts ▸ One-Year Sign-In.** A Claude browser login has to be renewed
about every month. A one-year token signs a login in for a year instead.

1. Click **Use Token…** on the login's row. The sheet shows that login's `claude setup-token`
   command, already pointed at its folder, with **Copy Command**.
2. Run it in a terminal, and approve it in the browser *signed in as the account the sheet names*.
   The browser decides which account the token belongs to, not the folder the command runs in.
3. Paste the `sk-ant-oat01-…` token into the sheet and click **Use Token**.

Sessions on that login start signing in with the token. A session that is already running keeps
the sign-in it started with.

**A token can only run models.** Remote Control and claude.ai connectors, such as Gmail or Google
Drive, stop working on a login that uses one. MCP servers you set up yourself keep working. If you
need those claude.ai features on a login, leave it on the browser sign-in.

Threading keeps the token in your Keychain and gives it only to that login's sessions. It is passed
through their environment, never their command line. Threading counts the year from when you save
the token. The row says when it runs out and warns three weeks ahead; **Replace…** takes a new
token, and **Remove** takes it away, so the login goes back to the browser sign-in. Reset
Everything erases saved tokens too.

Don't also export `CLAUDE_CODE_OAUTH_TOKEN` in your shell profile. Threading clears it for every
login without a token, so one account can't quietly pay for another. On a login *with* a token,
though, your profile's token would replace the one you saved here.

### Signing in somewhere other than your default browser
While a login is running, the card shows **Sign-in link** — the same URL the agent printed when it
opened your browser — with **Copy Link** and **Open**. Use it to finish the sign-in wherever you
want: a private window, a second profile, or a browser that is not your default. The link takes a
moment to appear, because it is the agent that prints it.

Codex's link finishes on its own once you complete it, in any browser on this Mac. Claude Code's
link ends on a page that shows you a **code** instead, so its card also has an **Authorization
code** field: paste the code there and press **Send Code**. Threading passes it straight to Claude
Code and keeps no copy. If the sign-in does not finish, paste it again.

### Switching an account off
Each row carries a **switch**. Turning it off withdraws that login from everywhere an account
is offered — the composer's identity chip, the new-session menus, the usage readings and the
import list — without deleting anything. The config directory, its conversations and the
sessions already running on that account are untouched, and those sessions still resume on it.
A switched-off account stays listed here, dimmed, so you can switch it back on; **Restore Appearance** restores only presentation choices and leaves the switch and usage readings
alone.

If the account you switch off is the one a fresh composer would have remembered, the next most
recent login that is still on is used; with no such history, Threading uses the standard login or
the first login that is still on. Switch off every account for an agent and it stops being offered
for new sessions altogether.

### Removing an account from Threading
For a login you are done with, press **Remove** on its row. It disappears from everywhere
Threading lists accounts — this page, the composer, the new-session menus, the usage pages, the
limits and the iPhone — and nothing is asked first, because nothing is deleted: the config
directory, its sign-in and its conversations stay on the Mac, and chats already on that account
still resume on it. Removed accounts collect in their own **Removed from Threading** card at the
bottom of the accounts list; **Put Back** returns one exactly as it was, switched on or off.
Signing the same login in again with **Add Login** or **Reconnect** also puts it back.

A project that listed the account among its default accounts keeps it there, marked *Removed from
Threading* and never chosen, so putting the account back restores the list as it was. Take it out
of a project's list with its **−** button if you are not bringing it back.

### What counts as an account
A directory must prove it holds a real login:

- **Claude** — must contain `.claude.json` or `settings.json`
- **Codex** — must contain `auth.json`

Two things are deliberately *not* treated as accounts:

- **Claude Science data roots.** `~/.claude-science` (and custom roots carrying `install-id`,
  `runtime/`, and `orgs/`) hold Claude-shaped state but are not login slots.
- **Aliases that set no config directory.** `alias claude='~/.local/bin/claude'` is a path
  shortcut, not a separate account.

### Default accounts for a project
A project can name the accounts its new chats start on. Right-click the project (or use its **⋯**
button) and choose **Default Accounts…**; the same command is in **View** and the command palette.
With [companies](#companies) on, the menu item is **Company ▸ Custom List…**, beside the
project's company.
Add accounts from **Other accounts**, then choose how a new chat picks among them:

- **In order** — move them up or down; the first one with usage left is where a new chat starts.
  The list may mix agents: *Claude work, then Claude spare, then Codex* falls back to Codex once
  both Claude logins are spent.
- **Most room** — the list is a group, and each new chat starts on the account with the most room
  right now: the one whose tightest usage window is furthest behind its own pace, measured against
  your own limit where you set one. An account whose window resets soon with usage left ranks
  ahead of an emptier one with hours to go, since that usage would otherwise expire. Accounts
  whose usage is not known yet come after those with room, in the order you added them.

The popover is one table with the same rows as **All Accounts**: each account's icon and name,
then its usage and the time it resets in one column per window (5h, 7d and any model's own week),
or the time left and the moment a spent window is back. Your accounts come first, in your order,
without numbers. **Other accounts** follows under a divider, sorted by name the way Finder sorts,
with Claude and Codex accounts together.

The account a new chat would start on now says **Next chat** after its name. Point at a row, or
move to one of its buttons with Tab, to show them: move up, move down and remove, or only remove
with **Most room**. A row under **Other accounts** has an add button. Switching between the two
keeps the list, so going back to **In order** restores your order. Remove every account to go back
to the app's usual choice.

- **Out of usage** means a window that meters the chat's model is at 92% of its limit, or of
  your own tighter limit when you set one. An account whose usage is not known yet keeps its
  place rather than being skipped; its row says *Fetching usage…* until a reading arrives. An
  account that is switched off, removed from Threading or no longer found keeps its place too, and
  its row says which.
- **The choice is made when the composer opens and checked again when you send.** If the
  account it chose ran out in between, the chat starts on another listed account of the same
  agent instead — the next one in order, or the one with the most room — and a notice says so,
  for example *Started on Spare · Work is out until 18:40*. The composer never switches accounts
  while you are typing.
- **Picking an account yourself always wins**, and an account that is not in the list is never
  chosen for that project on your behalf.
- With **Usage-limit recovery** set to resume on the best account, a chat that runs out moves to
  the next listed account with room, in your order — or, with **Most room**, to the listed account
  with the most room — and stays there.
- On the **iPhone**, the project heading's **⋯** menu offers the same list and the same choice,
  and a new chat there follows it the same way; the Mac makes the final choice when the chat
  starts.

**With companies.** When **Settings ▸ Companies ▸ Group accounts by company** is on, a project
that has no default accounts of its own uses its company's accounts instead, read the way the
company reads them (in order, or most room). A project's own list always wins. The company never
changes the agent: a new chat that would start in Claude Code starts on the company's Claude
account with room. Only when the company's **Start new work on another agent** is on, and every
one of its accounts for that agent is out, does a new chat start on another of the company's
agents. The usage line's tooltip and the notice after you send say which company chose, for
example *Started on Sonda02 · Sonda01 is out until 18:40. It is next in Sonda's accounts.*
Automations keep the agent they were set up with and move only to another of the company's
accounts for that agent.

A project with no company and no list still starts on the account you used most recently. When
that account belongs to a company that switches accounts and is out of usage for the chat's
model, the composer opens on another account of the same company and agent that has room
instead, and the notice after you send names both accounts.

### Companies
A **company** is the accounts one payer pays for: Sonda's Claude and Codex logins, Rinda's, your
own. Companies are off until you turn on **Settings ▸ Companies ▸ Group accounts by company**, and
turning that off again forgets nothing: every list goes back to how it was and your companies are
kept for next time. An account is in at most one company, so adding it to one takes it out of
another.

**Settings ▸ Companies** shows one card per company, sorted by name:

- **Its name** is edited where it stands: click it, or choose **Rename** in the card's **⋯** menu,
  type and press Return. Escape puts the old name back. An empty name, or one another company
  already has (case and accents aside), is refused with a short line under the name.
- Under the name, how many accounts and projects the company has; beside it, **In order** or
  **Most room**, the same choice a project's default accounts offer, and the **⋯** menu with
  **Rename** and **Delete Company**. Deleting asks nothing: the company's accounts go back to
  **Other Accounts**, and every project that had chosen it goes back to automatic.
- **Its accounts** are the same rows as **All Accounts**: icon and name, then each window's usage
  and the moment it resets, or the time left and when a spent window is back. The bars stand in one
  column from card to card. Point at a row, or move to its buttons with Tab, to move it up or down
  or remove it (only remove with **Most room**). For an agent with two or more accounts in the
  company, the account new work would start on says **Next chat**.
- **Switch account when usage runs out** (on for a new company) is the company's consent for a chat
  that runs out to move to another of its accounts, with the same agent and model; it never moves
  to another company's account. **Start new work on another agent** (off) lets new work that named
  no agent start on another of the company's agents once every account of the usual one is out.
- **Projects** are the projects whose work is the company's. A solid one was chosen for it: choose
  it and **Remove from …** to set it back to automatic. A dashed one follows another checkout of its
  repository, or its own default accounts, and its tooltip says which. Past two lines the rest are
  behind **+N**, whose menu lists them. **Add Project…** chooses another project for the company.

Below the cards, **Suggested** cards propose a company from the names your accounts share, such as
*rinda01, rinda02 and Rinda Ventures*, and **Create** makes it in place. **Other Accounts** lists
the accounts in no company: point at one and use **Add to** to put it in a company, or choose
**New Company with This Account**. **New Company** at the top makes a company named *New Company*
(or *New Company 2*, and so on) and opens its name for typing.

**A project's company.** With companies on, a project's right-click menu (or its **⋯** button)
shows **Company** where **Default Accounts…** was:

- **Automatic** follows another checkout of the same repository, so a worktree belongs to its main
  checkout's company, or else the company that holds all of the project's default accounts. The
  company it follows is named beside it, and pointing at it says where that comes from.
- A company by name, or **No Company**, decides for this project alone. Choosing the company it
  would follow anyway keeps it on **Automatic**, so it goes on following its repository.
- **Custom List…** opens the project's own default accounts, which new chats there start on
  instead of the company's; it is checked while the project has a list.
- **Edit Companies…** opens Settings ▸ Companies.

### Why the account sticks
Conversations are stored per account, so a session resumes under the account it started on.
Resuming a `claudenh` conversation under the default account would not find it.

The default account launches with `env -u CLAUDE_CONFIG_DIR` rather than a bare command, so an
override exported by your shell cannot silently route it to the wrong account.

### Usage in the session header
The header above the session shows how much of the current account's rate limit is spent —
each window labelled with its value, like `5h 43% · 7d 73%`, beside a small ring gauging
whichever window is closest to its limit. It follows the selected session's account, and
hides for shells and anything else without a metered login. The pill stays monochrome while
usage is comfortable; a value turns orange past 75% and red past 92% of its window. The
pill sits at the trailing edge of the **session pane** — when the display panel opens, the
panel's own controls slide right and the pill stays over the conversation it describes.

The reset arrow beside the percentages shows the account’s **banked reset count** for Claude
and Codex. It shows **0** when none remain and **—** when the provider has not reported a count.
Hover the pill to see the resets under the usage windows, below a divider: the total, then each
reset grant by the provider’s full name for it with its expiry beneath — a time or weekday when
it lapses within the week, otherwise the date. A grant holding several uses shows how many (for
example **3×**); an expiry less than a day away is highlighted. Claude’s Fable and full resets
stay separate; a temporarily unusable reset is still counted as held, is dimmed and says
**Not usable right now**. Expired resets drop out of the count. Reading this
information does not spend a reset. Claude reset inventory uses the live-usage login described
below, or a CLI snapshot that actually contains the reset data.

Hover it for the full picture: every rate-limit window (the 5-hour session window and the
weekly one), each with its own bar, percentage and reset countdown, plus how fresh the
reading is. The detail opens immediately and stays open while you move into it and use its
button or scroll its windows. It closes shortly after you leave both the pill and the popup.
Click the pill to pin it; Escape closes it. Option-click shows all accounts at a glance, as a
table: one line per login under one heading per window (`5h`, `7d`, `7d Fable`). Each cell is
that window's bar, with a tick for how much of its time has passed, beside the percentage used
and the time the window resets (`62%  Thu 20:00`), so reading down a column shows which login
has room and when each one starts again. A window that is spent shows how long until it is back
instead of a full bar (`1d 23h  Tue 20:00`). A login that is out altogether, spent on a window
that covers the whole account, shows only that, and its name dims so the logins that can take
work stand out. Hover a cell for its reset in full, with the time left. The popover is
as wide as its columns; windows it has no column for are counted at the end of the row (`+2`).

Logins are listed by name whichever provider they belong to, with numbered names in sequence
(`work01`, `work02`, `work10`); the chat's own login is marked **Current** where its name puts
it. The header names the login that is back soonest. A reading more than ten minutes old says
its age at the end of its row. Hover a login's name for its email, its plan and where the reading
came from, and use the circled arrow beside it to move the chat you are in to that login.

For Claude accounts the freshest numbers come from **Settings ▸ Privacy ▸ Live usage from
your Claude login**. Without it, any Claude terminal session Threading runs still reports the
account's usage after every turn through Claude's status line — invisibly, and alongside your
own status line if you have one — so the pill only falls back to the CLI's slower local cache
for a login with no session running. The freshness line says which one you are looking at: "via Claude's status-line feed"
is current to the last turn, while "from the Claude CLI's last saved reading" is a copy the CLI
updates on its own schedule and can be days old. If live usage is on but a login has not yet
let Threading read its keychain sign-in — typically one added after you turned the switch on —
the popover says **Live usage needs keychain access** with an **Allow…** button (the
all-accounts view gathers every such login into one line under its cards, and its **Allow…**
asks for each in turn); click it, answer **Always Allow** in the macOS prompt, and the reading
refreshes at once. Refreshes are polite by design: they run when a turn finishes — the only moment the
number moves — and back off whenever the usage service asks for a pause, so watching the
pill never eats into the limits it reports.

### Usage when picking an account
Choosing a login is when the number actually changes a decision — an account at 90% of its
week is a poor place to start a long task — so the composer shows it twice over:

- **In the identity chip's menu**, the logins are filed under a heading per agent — the same
  login name often exists on two of them — and each row shows its windows as **two stacked
  meters** at the right: `5h` beside the login's name, `7d` directly under it, on every row and
  at the same spot, so the accounts compare at a glance down one column of bars. Each meter is a
  bar for how much of the window is used, a thin **tick for how much of the window's time has
  passed**, the percentage, and when that window resets (`13m`, `4d 2h`). Fill short of the tick
  means you are using the window more slowly than time passes; fill past it means faster. A plan
  with only a weekly window leaves the `5h` line empty, which is how the shape itself tells you
  which windows a plan has. The plan name sits quietly after the login's name, and a window a
  single model meters separately (`7d Fable 89%`) is written under the name, only on the rows
  that have one. Everything stays monochrome while usage is comfortable; a bar and its value turn
  amber past 75% of their window and red past 92% — the same colours the toolbar pill uses, and
  the numbers say the same thing in any ink. A red window's reset time turns red too, since that
  is when the login comes back. Point at a row for the whole reading in words.
- **In the model chip's menu**, the account's own windows are stated once, in a header naming
  the login they belong to — they are the same under every model. Each model row then carries
  only a window the plan meters for *it* separately (`7d Fable 89% · resets in 15h`), with a
  gauge per row so the model whose window is nearly spent stands out. This is the menu where a
  spent limit is escaped, since switching model is the way out of it. The same menu on a
  **running session's header** carries the same readings.
- **Inside the prompt box**, beside the send: the same short reading the toolbar's pill carries
  once the session is running, so the number you start on is the number you keep watching.
  Point at it for the detail — which account it belongs to, when each window comes back, and
  how old the reading is. It stays out of the way when the account has nothing to report. In a
  narrow window it **drops a window rather than clipping one**: the row states as many complete
  readings as it has room for, and none at all before it will show you half of one. The tooltip
  and the toolbar pill still carry every window.

A window is named by its length, and one that meters a single model adds that model: `5h`, `7d`,
`7d Fable` in a line or at the head of a column; `5-hour`, `Weekly`, `Weekly · Fable` on a bar.
So the same window is recognisable wherever it is quoted. A window whose reset has already
passed shows `—` and an empty bar rather than a number: the old figure describes the window
before it, not the one you are about to start in.

Wherever a window is drawn as a bar — the pill's popover, **Settings ▸ Usage** — the bar carries
a **time mark**: a thin line at the point the clock has reached in that window. Fill short of the
mark means you are spending slower than the window refills; fill past it means faster. That comparison is the thing a bare percentage cannot tell you: 60%
spent is comfortable an hour before a reset and alarming four hours before one.

Values are the last ones fetched: the composer shows what is known and asks for a fresh
reading, so a login never read before fills in shortly after. Accounts with no usage source
show nothing at all, exactly as they show no pill.
On a paired iPhone, the session menu, new-chat account picker and Chat Settings follow new
account readings from the Mac while the connection is live. The phone keeps each model's
separate limit attached to that model.

Where the numbers come from, per agent:

- **Codex** — fetched from the account's own API login (`auth.json`), refreshed every few
  minutes and after the session finishes working.
- **Claude** — fetched with the account's `.credentials.json` when one exists. On most Macs
  Claude Code keeps its token in the Keychain instead; with **Live usage from your Claude
  login** on and the login allowed, Threading reads it there. Otherwise it uses the newest of
  the usage Claude Code publishes through its status line — caught by Threading in every
  Claude terminal it launches, and by [Claudex](~/repo/claudex) where Claudex manages the
  line — and the CLI's own last saved reading in `.claude.json`. No usage source means no
  pill.

Threading never stores or refreshes a login itself — it reads what the official CLI keeps, and
if a token has expired the tooltip says so and the CLI is the place to sign in again.

### Your own limits

**Settings ▸ Agents & Accounts ▸ Your Own Limits.** No limits until you draw one.

The provider's limit is the only line the readings carry, and it only speaks at the end. A limit
you draw here is your own, ahead of it: pick a window on one account, pick a percentage, and
Threading tells you when you reach it.

Open a login's fold and choose **Add Limit…**. The menu offers the windows that login actually
reports — `5-hour`, `Weekly`, and any window your plan meters per model — and, under each, the
line you want:

- **It reaches 50% / 75% / 90%** — one notification, once, when that window gets there. Under
  **Custom values…**, choose **Custom alert…** for any whole percentage from 1% through 99%.
- **Every 10%** — a notification at each tenth of the way up. **Custom values… → Custom
  repeating alert…** sets another whole-percentage step.

The same **Custom values…** submenu contains an exact spending cap, an exact reserved share, and
a rolling budget with both its percentage and its window in hours. Rolling windows are kept
between 1 and 168 hours so account refreshes remain bounded. A reserved share means the part of
usage the clock has released that Threading leaves unused; for example, leaving 37% lets Threading
use the other 63% of the pace available so far.

A line is announced **once per window**, and everything re-arms when the window resets. If a
reading jumps past two of your lines at once — 48% to 61% with lines at 50% and 60% — you get one
notification naming 60%, not two. A later line on the same window replaces the earlier
notification rather than stacking under it.

**Tell me when I reach my own limits** is the switch above the list, and it is separate from the
session notifications under **Settings ▸ Notifications**: silencing your sessions does not silence your
quota, and the reverse. Switching it off takes down anything it had already posted.

**Where a limit shows.** Open the usage pill's popover and a window you have drawn a line on has
its bar **shaded past the line**: full strength up to your percentage, quiet beyond it. The bar's
length and the percentage beside it stay the provider's own figure — what changes is the colour,
which is read against *your* line rather than the provider's. A weekly at 47% under a 50% limit
prints 47% in red, because the number is the fact and the colour is the pressure. Hover the row
to see which limit it is.

That is a different mark from the thin **time mark** on the same bar: the tick is where the clock
has reached in the window, the shading is where you said to stop. The account menus colour their
usage columns the same way, so a login you have fenced off reads as pressured at the moment you
are choosing which account to use.

The always-visible **usage pill** in the toolbar stays out of it unless you ask. Switch
**Toolbar** on beside a limit and that limit may colour the pill and its ring — including turning
it red over your own line rather than the provider's. It is off by default, because the one
control you cannot dismiss should not go red because you asked for one quiet notification. The
pill's number and its ring's fill stay the provider's own figure either way.

**Limits that hold, not just tell.** Each limit is armed at a level, chosen by the template you
pick:

- *It reaches 50% / 75% / 90%* and *Every 10%* — a notification, nothing more.
- *Keep it under 80%* (or **Custom spending limit…**) — Threading also **stops spending that account on its own**: a scheduled
  send waits for the reset instead of going, the morning usage-window poke stands down, the
  account stops being offered as somewhere to move a rate-limited conversation, and an agent
  asking to message a session on it is refused with your line as the reason.
- *Always leave them 50%* (or **Custom reserved share…**) — the shared-login rule. The line **rises with the clock**: at any
  moment, at least the share you named of what time has released is still there for whoever else
  uses that login.
- *No more than 15% in any 5h* (or **Custom shorter window…**) — a shorter window recreated on a plan that no longer meters one.
  It measures what was actually spent in the last five hours, so one enthusiastic morning cannot
  quietly spend the week.

**Parking a session.** A limit can go one step further and hold sessions on that account at their
next turn boundary: the queue stops handing messages over, the sidebar row carries a small mark,
and the composer shows a strip reading *Held at your own limit* with a **Continue Anyway** button.
That strip is deliberately not the red triangle a provider refusal wears — this is a line you
drew, and you can walk through it. Continuing applies to the current window only and expires with
it, so one late-night exception does not switch the rule off.

Three things it deliberately does not do, even then:

- **It never stops the keyboard.** Everything above holds what *Threading* starts on its own.
  A turn you type and send goes, whatever your limits say — including from a parked session. A
  limit sold as a hard stop that a keystroke walks through would be a lie, so it is not sold as
  one.
- It never guesses. If Threading has no reading for that window — never fetched, or the window's
  reset has just passed — the row says so and nothing is announced. A percentage you were never
  shown is not a percentage you should be alerted about.
- The percentage you are told is always the one the **window** reads. A limit at 50% of the
  weekly announces "Weekly has reached 50%", not a fraction of your own line.

**All Accounts** is the first fold. A limit set there applies to every login that has none of its
own, which is how you say "tell me at 90% of the weekly, whichever account I am on" once. A login
inheriting one shows it on its own row marked *from All Accounts* — and you can remove it there
without touching the others, which quietly makes that login answer for itself from then on. Adding
a limit to a login keeps whatever it was already inheriting.

Remove a limit with **Remove** on its row. Clearing every limit on an account is remembered as a
choice: that account stays at none rather than picking the All Accounts list back up.

### Opening the day's window on time

**Settings ▸ Usage Windows.** Off until you turn it on.

Claude's short usage window opens with the first message you send and resets five hours later,
so where its boundaries fall is decided by when you happened to start. Start at nine and the
window resets at two, then again at seven in the evening, after you have stopped. Threading can
send one very small message earlier, on the days you choose, so those boundaries land where the
working day can use them.

Tell it when you start and stop, and it works out the rest. The day can start as late as
22:00 and end as late as midnight, so an evening spent coding after another job is planned around
exactly like a morning. On a nine-hour day it opens the
window about two hours before you sit down: the first window is drained exactly as it resets, and
a third window's worth of work fits inside the day instead of two. The page draws that comparison
rather than asserting it, and states where its figures came from — measured from your own
account once it has watched a window being spent, and clearly labelled as assumed until then.

**This raises no limit.** The same window still holds the same allowance, and the weekly cap
above it does not move at all, so an extra window pulled into the day is a week spent faster.
Threading stands down when your weekly limit is running ahead of the clock, and it never fires
while a window is already open, while a session is busy, when too little of the day is left to
use a fresh window, or more than three times a day. Each account you allow says on the page what
it is doing and why, and **Poke now** runs one on the spot so you can see it work instead of
waiting for tomorrow morning.

Claude only. The window has to open on the first message rather than slide continuously for any
of this to mean anything, and Claude is the runtime where that has been measured.

## Chat Sessions (experimental)

Normally a session shows the agent's own terminal. A **Chat** session instead lets Threading
draw the conversation itself — messages, tool calls and replies as native views rather than
text painted by the CLI.

Chat is available for **Codex, Claude Code, Grok, Cursor and Antigravity sessions** — not yet for
OpenCode, and for Cursor it is the only surface. Choose **Chat (experimental)** from
the surface chip when creating one. Codex keeps its app-server open, Claude keeps one
`claude --print` process open, and Grok, Cursor and Antigravity use their supported Agent Client
Protocol transports (`grok agent stdio`, `cursor-agent acp` and `agy acp`). Each uses the same
official CLI and login as its Terminal surface; Threading never reads a Grok, Cursor or
Antigravity credential.

Cursor's Chat reports no usage or token counts — its protocol carries none — and it offers no
Permission Mode control, because Cursor's own Agent/Plan/Ask modes are a different idea from
Threading's six. It does ask before running a shell command, through the same approval sheet every
other agent uses; a command you refuse is shown as refused even though Cursor reports it as
finished. Four of Cursor's own slash commands stay listed but disabled in Chat —
`/copy-request-id`, `/statusline`, `/update-cli-config` and `/loop` — because each acts on the
Cursor terminal or on your global Cursor configuration rather than on this conversation.

Antigravity's Chat uses the login you made by running `agy` once on this Mac (or
`agy acp --login`) and signing in with Google; it stays in your macOS keychain. A new chat starts
on Gemini 4 Neon at high thinking, the model `agy` itself opens on, unless you choose another in
the composer. `agy acp` does not take the model, thinking level or mode from its command line, so
before each turn Threading tells Antigravity whichever of the three has changed, and sends your
message once it has answered: a model, thinking level or permission mode changed between turns
applies to your next message without restarting the chat, and the mode menu says "Applies from
the next message." A setting Antigravity refuses leaves that turn on its previous one. The
**Permission Mode** control offers all six modes; see [Permission mode](#permission-mode). It asks before every call to one of Threading's tools, and
offers no lasting approval of its own for them: a standing permission belongs in your own `agy`
permission rules.
`/schedule` stays listed but disabled in Chat, because it would set up recurring work inside the
conversation that Threading can neither see nor cancel; it remains available in Antigravity's own
terminal.

Chat runs the agent headlessly, so it draws on your subscription the same way the terminal
does. Claude Chat was previously withheld while Anthropic's terms were read as excluding
third-party headless use; they no longer are, and the surface is offered again.

Your messages sit in bubbles on the right; the agent's replies run down the left as formatted
text — headings, lists, code blocks and inline `code` rendered rather than shown as raw
markdown. A short instruction gets a small bubble; a long answer gets room to breathe. The
conversation is set a step larger than the rest of the window, with room between its lines and
paragraphs, because it is read rather than scanned. The column follows the pane: it uses more of a
wide window, up to a comfortable longest line, and closes in as the pane narrows, always lined up
with the reply box. A rule marks where each new exchange begins. The column is measured in the
conversation's own text size, so **Settings ▸ Themes ▸ Fonts ▸ Text size** widens it along with the
text.

**Selecting text** works across the whole conversation, the way it does on a web page: drag from
anywhere in one message into another and everything between is selected — headings, paragraphs,
lists, code blocks and table cells, your messages and the agent's. Double-click selects a word,
triple-click a paragraph or block, Shift-click extends the selection, and **Cmd+A** selects the
whole conversation once you have clicked into it. **Cmd+C** copies the text as it reads: blank
lines between paragraphs, table cells separated by tabs. Tool calls and other work rows are left
out of what is copied. Holding a drag past the top or bottom edge scrolls, and a plain click lets
the selection go — or follows the link under it.

The reply box accepts images the same way as the new-session prompt: drop or paste one to see a
removable thumbnail above your text. Click the thumbnail to open the media inspector; its
right-click menu has the same file and clipboard actions, with System Quick Look as a fallback.
This follow-up composer belongs to Chat sessions; a
terminal session continues to use the agent CLI's own image input.

**What the next message will be sent with lives inside the reply box**, on a row along its
bottom: the **model**, the **permission mode**, the **reasoning effort** where the provider
offers one, and the conversation **speed**. The context meter and the send sit at the other end of
that same row. The speed menu offers **Follow General Setting**, **Standard**, and **Fast**, just
like the new-session draft. Changing the model, the effort or an explicit speed applies from your
next message onward: Claude takes it without restarting, Codex and Antigravity take it with the
next turn. Until
a chat chooses its own speed, the chip reflects the provider-specific startup choice in Chats
settings. Returning to Follow General while that setting says Agent's Setting is recorded for the next
start; the running agent keeps its current speed and the chat says so.

The **permission mode** chip is the same choice as Permission Mode in a session's **…** menu, and
it shows the mode that will actually apply: the one this chat has chosen, then the app-wide
default from Settings, then the agent's own configuration, and — while the agent is running — the
mode it is in this moment. Its tooltip says which of those you are looking at. **Agent's Setting**
appears when none of them can name a mode: the agent decides at launch and nothing on your machine
states what it will pick. That includes the case where all Threading knows is what this login last
ran in, which is a good guess and not a promise — the menu still offers that mode, marked
*(last used)*, so one click pins it and it is passed on the launch line. A running Claude chat
changes mode there
and then. Everywhere else the choice is recorded and the menu says so, with **Applies the next
time this chat starts.** under the modes. If a mode is one the agent will not accept, such as
Bypass Permissions on a chat that was not started with permissions skipped, the chat says why
instead of pretending the change landed.

The line **above** the box is the session talking rather than something you set: the working orb
and a word for the turn in flight while the agent runs, and after it what the last turn cost —
`Ready · last turn 47s · ↓ 1.2k tokens`.

### Typing while the agent is working

You do not have to wait. **Return queues** what you have written, and it is sent on its own as
soon as the current turn finishes. Queued messages appear as a short list between the
conversation and the reply box, in the order they will go:

- **Drag** a waiting message to reorder it, or **⌘↑** / **⌘↓** from the keyboard.
- **Click** one to open it back up in the reply box and change it. Anything you were part-way
  through typing joins the queue rather than being lost.
- **↑** in an empty box opens the last queued message the same way.
- **⌫**, or the **✕** on the row, removes one.

A message the agent has already been handed stops offering those: it is no longer yours to
reorder or withdraw, and the row says where it got to instead.

**⌘Return sends the message into the turn that is already running**, rather than queueing it —
Claude and Codex accept this; Grok does not, and there the chord simply queues like Return. It
reaches the agent at its next step rather than immediately, and it lands as an addition to what
it is already doing. Use it to add ("also run the tests when you're done"), not to countermand:
an instruction that reads like an override arrives through a channel the model is trained to
distrust and may well be ignored. To change course, stop the turn instead.

The send control **becomes a Stop while a turn is running**, and **Esc** does the same thing. Stop
ends that turn and anything it started — background shells and sub-agents included, which keep
running and keep costing tokens if only the main turn is interrupted. It leaves the conversation
open, so you can carry straight on. A stopped turn folds up saying **Stopped after 42s** rather
than reporting a failure, because nothing failed. Whatever you had queued stays queued.

### Referencing and commenting

Point at one of your messages or an agent response and its actions appear underneath it: **Copy**
puts the whole message on the clipboard (the button shows a checkmark for a moment to say it
did), and the **…** offers **Add … to chat** or **Comment…**. At rest a message shows no actions,
so the conversation reads as an exchange rather than a list of records; the line they sit on is
kept, so nothing moves when they appear. The reference lands above the reply box as a small receipt instead of pasting
a long quote into your text. You can type an accompanying message, send the receipt by itself, or
open its menu to add a comment or remove it. After sending, the same receipt stays with your message
so it is clear what the agent was answering.

The same pattern reaches beyond messages:

- secondary-click a code line in Git Review or an edit tool's diff to add or comment on that line;
- secondary-click a changed-file row to reference/comment on the whole file, including an image;
- in **Attachments**, select an item and use the footer's **⌄** menu (or the row's own) to add
  it to the chat or comment on it;
- secondary-click an image already waiting in the reply box and choose **Comment…**.

Several references and comments can be staged together. The reply box keeps them as compact count
receipts; opening a receipt lists the individual messages, lines, and files.

For a code comment, the box shows the selected line with nearby diff lines above the field. Every
line in a multi-line selection is highlighted; a very large selection shows its beginning and end
with an omission marker, while the full selection is still included when the comment is sent.

**Return holds it, ⌘Return sends it.** The comment box has two buttons: **Add to Chat** parks the
comment above the reply box so you can add more, and **Send** hands it to the agent straight away
as its own turn — along with anything you had already typed. Both chords are drawn on the buttons.

**This works with every agent.** Sessions running Claude, Codex or Grok Chat receive the receipts
in the reply box. A session running the agent's own terminal — every OpenCode session, and any
session with Chat turned off — is handed the same thing by paste instead: the file's path goes in
first, on its own, so Claude and Codex attach the picture rather than reading a line of text, and
your comment follows it. **Send** then presses Return for you. The **Chat…** button and the
secondary-click actions appear whenever the agent is running and disappear when it is not.

A tool call appears as a single collapsed line under the sentence that led to it: the tool, what it
ran, and how much it returned — `Bash  ls -la  42 lines`. Several calls in a row share one line that
says what they did, such as **Ran 1 command, read 2 files, searched once**. Click to expand, and
the calls open beneath it on a thin rule. A directory listing is usually longer than everything
said around it, so it stays folded until you want it. The rows sit flat against the background
until you point at one — a busy turn is mostly tool calls, and boxing each of them buries what was
actually said.

While the agent is working, the call it is running now shows a small spinner. On a single call
the spinner stands where the size will appear; on a shared line it comes after the summary with
the call's name — **Ran 3 commands, read 2 files ◌ Bash cargo test** — plus **+2 more** when
several calls are out at once. Each answer moves it on to the next call still running, and it
disappears when nothing is. A call waiting for your permission, or left behind by an agent that
has exited, does not spin.

A call that went wrong says so: its row turns red and reads `✗ Edit · failed`, and a shared line adds
how many failed, such as **1 failed**. That covers failures the provider admits to and ones it does not — shell output that
plainly reports `command not found` or a non-zero exit code marks the row even when the CLI
called it a success. A call still unanswered when its turn ends reads **stopped** rather than
`running…` forever.

Once a turn finishes, the work itself folds away: what remains is your message, a one-line
**"Worked for 42s"**, and the agent's final reply. Click the line to unfold the tool calls and
intermediate steps beneath it. A turn you stopped mid-way stays open so you keep your place —
it folds when you send the next message, labelled "Stopped after" rather than "Worked for".
Reopened sessions fold their past turns the same way, timed from the transcript's own clock.

While the agent works, the view no longer chases the newest line. Sending a message lifts it
toward the top: the reply stays in view as it arrives, pushing your message upward until it
reaches the top, where it holds while the rest of the reply fills in below. New messages, tool
calls and cards rise gently into place as they arrive (instantly, with **Reduce motion** on in
System Settings ▸ Accessibility ▸ Display). Scrolling up releases the
view to you and nothing moves it until you scroll back near the bottom, which resumes
following. A floating **↓** appears whenever you are away from the latest message; click it to
jump back and resume following. The scrollbar and mouse wheel always win over the stream.

A long message of your own — a pasted log, a briefing past a screenful — collapses to its
first eight lines behind a fade. **Show full message** opens it in place, and **Copy**
always copies the whole thing, collapsed or not.

At the trailing end of the reply box's control row, beside the send, a quiet **context meter**
says how full the conversation's context window is: a percentage for Codex, which states its
window, and a token count for Claude, which does not. It turns amber past 90% — the point where
compaction or a fresh session is worth considering. This is the conversation's own weight,
distinct from the account usage pill's rate limits.

When a turn changed files, a **changed-files card** closes it out: the files as an indented
tree, `+/−` counts beside every file and rolled up per directory, with single-child folders
compressed into one `src/lib` row. Small turns (up to 5 files and 200 lines) open expanded;
bigger ones start with the folders closed so a wide sweep stays one line per area. Click a
folder to open just it, **Collapse all**/**Expand all** for the whole tree, and **View
diff** to open Git Review on the Last Turn scope — offered on the latest turn's card, since
that is the turn the scope describes. The card appears for turns run live in this window;
reopened conversations don't reconstruct old turn diffs.

**Rest on a file row and its diff appears beside it** — the change itself, with line numbers,
syntax colour and the usual added/removed washes, scrolling if the file is long. Move down the
rows and the preview follows; move onto the preview and it stays open, so a long change can be
read and scrolled without it closing under the pointer. Binary files show none, and a very
large file's preview stops after the first few hundred lines and says how many it left out.

### Finding your way back

A long conversation scrolls past the point where scrolling finds anything, so a **turn rail**
runs down the left margin: one mark per exchange. Point at a mark to see what you asked and
what the agent concluded; click it to jump there. Marks for the turns currently on screen are
brighter, so the rail also shows where you are.

It needs margin to live in, so it appears only when the pane is wide enough to spare some —
in a narrow pane it stays out of the way entirely rather than crowding the text. It also needs
at least two exchanges to index before it is worth drawing. In a very long conversation the marks
stop at the closest spacing a pointer can still separate, and each one then stands for the
exchange nearest it; the keyboard commands below still walk every turn.

An opened tool call can be far taller than the pane. So while you are scrolled inside one, a **step
header** pins that call to the top of the conversation: the tool and its one-line subject. Click it
to jump back to the top of that call. It disappears everywhere else, where the page already says
where you are. Unlike the rail it costs no width, so it works in a narrow pane too.

Four keys move without the pointer. **⌃⌘↑** and **⌃⌘↓** step between exchanges, the vertical
counterparts of Go Back and Go Forward. **⌥⌘↑** and **⌥⌘↓** step between tool calls inside a turn
that is showing its work; a folded turn's calls are skipped, since folding it was a decision to
treat it as one line. All four are reboundable in Settings.

Command executions, MCP calls, searches and file-change events use the same collapsed treatment,
with their result attached when the agent finishes the item. An edit shows the change itself as
a diff rather than raw tool output.

Claude's text arrives word by word as it is written; Codex sends each message complete.

Reopening a chat session replays the conversation from the agent's own transcript, so you
come back to what was said rather than a blank pane. Very long conversations show only the most
recent stretch, and say so.

### Side chats

Sometimes you want to ask something *about* a conversation without putting it *in* that
conversation — "why is this slow?", "what would the other approach look like?". Asking
directly costs you twice: the aside joins the transcript permanently and is replayed on every
later turn, and you cannot ask at all while the session is busy.

A **side chat** solves both. On a Claude session's `⋯` menu:

- **New Side Chat** — opens a new session that already knows everything the original does
- **Ask on the Side…** — the same thing with your question typed up front

The side chat appears nested under the session it came from, marked with a fork glyph:

```
▾ sondalabs
  ▾ main
      ✻ Refactor the parser
        ⑂ why is this slow?
        ⑂ alternative approach
      ✻ Claude Code 2
```

It runs **alongside** the original — you do not have to stop what the main session is doing,
and nothing said in the side chat ever reaches it. The original's record is untouched.

Worth knowing:

- **It is a copy, not a link.** The side chat knows what the original knew *at the moment you
  forked it*. Later turns on either side stay on their own side, and there is no way to merge
  one back into the other — if a side chat reaches a conclusion worth keeping, tell the
  original yourself.
- **It costs tokens.** The first turn carries the whole copied conversation, so forking a long
  one is not free.
- **Claude only.** Codex has no equivalent, so the items do not appear on Codex sessions.
- It inherits the original's account, model, project and surface — a side chat of a Chat
  session is a Chat, of a terminal session a terminal.
- The items appear only once a conversation has actually started. Before that there is nothing
  to fork, and a plain new session is the same thing.

### Switching surfaces mid-conversation

A session is not stuck on the surface it was created with. Use the interface button in the
session header to switch directly to the other one: it shows a chat symbol in the agent's
terminal UI and a terminal symbol in Threading's native UI. For an explicit choice, open
**Session Options ▸ Interface** from either the session row's `⋯` or the `⋯` beside the page's
name in the header. The two menus are the same menu, including their current-surface checkmark.

The conversation carries over — the agent picks up exactly where it left off, with everything
that was said before still in its context.

It works because both surfaces drive the same conversation: they resume the CLI by the
session's own identifier and write to one transcript, so the surface is only how it is drawn.
Ask Claude something in the terminal, switch to Chat, and it can quote you back verbatim.

What the switch does cost is the running process — the agent stops and starts again on the
new surface — so a session in the middle of something asks first (unless you have turned off
**Ask before switching a running chat's interface** — see [Confirmations](#confirmations)).
Switching a session you are not looking at just changes where it will open next time.

Two things to expect after switching **into** Chat: the terminal's scrollback is not
transferred (Chat redraws the conversation from the transcript instead, so tool output and
anything the CLI painted are summarised rather than reproduced), and Claude will start asking
for tool permissions in cards rather than in the terminal.

### Permissions

Neither agent has a terminal to ask in, and the two handle that differently.

**Claude Chat asks you, in the conversation.** A tool that would change something raises a card
in the thread — the command, or the diff for an edit — with Allow and Deny. Requests are shown
one at a time, so a turn that fires several tools does not stack up cards to be answered out of
context, and an answered card stays in place as a record of what was decided. Reading, searching
and the agent's own bookkeeping pass without interrupting you; everything else asks, including
tools added by future Claude releases. A pending request in a session you are not looking at
raises that session's filled attention dot in the sidebar — the turn is stopped until you answer.

**Codex Chat does not ask; it is sandboxed.** It runs with `workspace-write`, so it may read and
edit the selected project, and operations needing more than that fail rather than being silently
approved. Use the Terminal surface when a task needs Codex's full interactive approval flow.

When Claude or Codex delegates work, both Chat and Terminal show a **Subagents** summary with live working/done
counts. Each row keeps the delegated task visible and, when the provider reports them, adds the
child's model and reasoning effort, current tool, elapsed time, tool count, token count, and latest
activity or result. The display-panel navigator also adds the indexed token total, cost and request
count for each child when its transcript provides them. Select a child to open its conversation in the display panel; child output
stays out of the parent's transcript. Both providers show structured child text, thinking, tool
calls, and results, including nested delegated agents.

Switching between Chat and Terminal keeps the same child list and transcript links. A compact
copy of that navigator is also restored after relaunch; any child that was still running when
the app stopped returns as **Stopped**, not as a spinner for a process that no longer exists.
Claude can additionally rebuild its hierarchy from its own saved child index. A child's full
saved transcript is loaded only when you open it. The compact row shows a provider name or short
agent id, never the transcript's filesystem path; use its folder button to reveal that source in
Finder. Provider response envelopes such as Claude's `<analysis>` are presented as **Reasoning**
rather than exposed as protocol markup.

### Commands and skills

Type **/** at the start of the Chat composer to see the commands available in that live
session. Type **$** for Codex skills; Claude skills use Claude's own slash syntax and therefore
appear with the other `/` entries. Continue typing to filter by name, alias, or description.
Use Up/Down to move, Tab or Return to insert the selected entry, and Escape to close the list.
Insertion does not run it: add any arguments you want, then submit normally. **/skills** opens
the same list filtered to skills.

Claude supplies and updates its own catalog, including project/plugin skills and command
metadata. Commands that would replace or detach the underlying Claude conversation, plus
internal or sensitive interactive workflows, remain visible but disabled in Chat until
Threading can keep its transcript and process state synchronized; use Terminal for those rows.

Codex Chat enables the operations it can execute through app-server — **/compact** and
**/review [instructions]** — plus the skills available in the current checkout. Familiar Codex
TUI commands are still identified: unsupported ones are shown disabled with a Terminal
explanation instead of being sent accidentally as prompts. **/status** is handled locally for a
provider/model/run-state/context summary, **/usage** opens **Settings > Usage** at that session's
exact account, and **/skills** is the shared skill browser. Running a skill keeps its instructions
and local path inside Codex on the Mac. A remotely submitted `/usage` does not open a window behind
the owner's back; use the iPhone's Usage sheet instead.

The iPhone conversation composer receives the same live catalog. Its plus button browses all
entries, and typing `/`, `$`, or `/skills` works as on the Mac. The phone receives presentation
metadata only; the Mac resolves and executes the selected action against the still-current
session. An unknown leading Claude slash command remains at the start of the provider message —
shared-chat attribution never moves it out of command position.

Threading-owned buttons in iPhone Chat use the same light tap as the terminal key bar. The tap
confirms a completed press; sliding off a button, cancelling the touch or pressing a disabled
control does not produce a false confirmation. Photo, file and other system sheets retain iOS's
own feedback.

**Attaching a photo or file from the phone.** The paperclip beside the plus attaches from your
clipboard, camera, photo library or Files — up to eight per message, images, MOV/MP4/M4V movies, PDFs,
HTML, archives and the common document formats. You can also paste a copied picture directly into
the text area. Each
one starts travelling to your Mac the moment you pick it, so the wait
usually happens while you are still typing; a thumbnail strip above the box shows what is
attached, with a progress hairline under each and a tap target to remove one. Pictures show their
image; movies show a poster frame with a play mark. Tap either tile for a full-screen preview, where
a movie can play before it is sent. Send stays held
until every attachment has arrived. Large photos are re-encoded smaller before sending, since an
agent reading a screenshot or a photo of a screen gains nothing from a 12-megapixel original.
A picture on its own is a valid message — you do not have to type anything with it.

Choose **Take Photo** to photograph a device, screen or other debugging context. iOS asks for
camera access when needed and lets you retake or accept the photo. Accepting stages it with your
other attachments; it does not save a copy to Photos or send the message. Cancel leaves the draft
unchanged. If access is denied, **Open Settings** takes you to the app's camera permission.

Attachments arrive on the Mac exactly as they would if you had dropped them on its own composer:
the agent gets the file's path in the prompt, and the file appears in the session's **Attachments**
tab marked as coming from you. The paperclip appears only on your own paired iPhone; a view-only
or shared-chat link cannot send files.

### What is missing

It is early. Compared to the terminal you still lose plan-mode controls, interrupting a turn
mid-flight, shell shortcuts, and some of the agent's richer rendering. Use it where you want the
conversation to read like a conversation; use the terminal when you need the complete agent
interface.

## Chats on an SSH host (internal builds)

Claude terminal sessions and Claude/Codex native chats can run on a configured SSH host while their conversation stays
in Threading on your Mac. The host needs a POSIX login shell, its agent CLI, and Threading's
compatible remote helpers. Windows hosts use Linux through WSL.

Remote Hosts shows **Autostart** and **Sleep** separately from the current connection. Use
**Check** to read those settings; the last-check time stays visible, and a failed check keeps
previous values marked as last known. **Autostart: Configured** means the startup configuration
was found, not that the computer will power itself on. Unknown settings stay **Not checked**.
Manual startup or automatic sleep adds a warning mark to the project's remote host. Choose
**Startup & Sleep…** for guidance; on Windows, **Save Windows Setup…** saves the installer for
you to run on that PC. A successful connection does not prevent the host from sleeping.

For an already installed WSL host, run
[`scripts/windows/install-wsl-startup.ps1`](scripts/windows/install-wsl-startup.ps1) in
Administrator PowerShell as the Windows account that owns Ubuntu. It adds a **Threading WSL Host**
scheduled task that starts the backend at boot and keeps WSL running in the background. The
desktop trial launcher can then be closed. The task stores no Windows password, checks again
every five minutes if it has stopped, and leaves the computer's sleep settings alone. Disable
that task in Task Scheduler before stopping WSL for maintenance. A Windows reboot ends running
agent processes; reopening a saved chat resumes its conversation.

Add the connection under **Settings > Remote Hosts**, then choose it from the project's
**Remote Host…** menu and enter the absolute folder path on that host. New chats in that project
run there. The local project folder is the sidebar entry; files and shell commands belong to
the remote folder. Managed Mac worktrees and side-chat forks are not supported on this route.

**Use this Mac's login for remote chats** copies only the selected account's login to a private
account directory on that host when needed. Enable it only for a host you trust with that login.
The Mac keeps its login, and a usable remote login is preserved so remote token refreshes are
not overwritten. When a copied Claude browser login has expired or been cleared, restarting
the chat restores it from the selected Mac login if that login is current and accessible.
Claude supports a saved setup token or an already accessible OAuth login;
Codex supports its `auth.json` login. Codex logins stored only in a credential keyring cannot be
exported through this path.
The same login reuse applies to new Claude terminal sessions. Their first-run setup is completed
for the copied login, so opening the terminal does not ask you to sign in again.
If macOS has not allowed Threading to read your Claude login, the failed-chat page offers
**Open Privacy Settings**. Enable **Live usage from your Claude login** if it is off, click
**Allow…**, and choose **Always Allow** in the macOS prompt. Return to the chat and click
**Try Again**. This grants access to the existing Mac login; it does not require signing in again
on the remote machine. Missing Claude or Codex credentials instead point to reconnecting that
specific login under **Agents & Accounts**.

Turning login reuse off stops future copies. It does not delete credentials already copied or
move existing chats to a different account directory. Chat history is mirrored back for reopening
and resumed by the provider on the remote host. Existing remote terminal chats keep their original
host login when opened as native chats. New chats with login reuse disabled use the host's login.

## Remote Access (beta)

A chat that cannot start because the Mac has paused writes after running out of storage reports
the storage error on iPhone without opening a blocking Mac alert. You can still reach the host
catalogue and already-running chats. Starting new work requires freeing space and recovering
the Mac's ability to save.

Open **Settings > Remote Access** and turn on the switch at the top of the page to reach
Threading from the Threading iPhone app or a browser. The badge beside it says whether anything can
reach this Mac — **Ready**, **No way in**, **Not reachable** — and when it is not good news, the
reason is written under the page's title. Under **Ways In** each way in is one row: its name, a
badge with its state (**Reachable**, **Off**, **Not reachable**, **May be blocked**), a **?** with
four lines saying who can reach it, who can see the traffic, what happens after a restart and
whether it works away from home, and its switch. Click a row to open it and see its addresses and
finer switches. A way in that needs attention opens by itself to say why, and closes again once it
works, unless you closed it yourself.

When returning to an open chat, “Reconnecting…” means the phone is restoring its connection to
the existing session. The agent is not restarted. If recovery cannot find a route, the connection
error becomes visible again.

- **This network** (on). Your phone reaches this Mac when both are on the same Wi-Fi. Opened, the
  row lists the address and port it answers on, such as **Address** `192.168.1.42:8760`, any others
  under **Also**, or the specific reason there is none. The port stays the same across restarts, so
  a paired phone reconnects without scanning again.
- **Through a VPN**, inside **This network**. The same way in, reached from a VPN into this
  network, including UniFi Teleport and WireGuard. It follows **This network** and has no switch of
  its own. Connect the VPN on the phone first; a phone can run only one VPN at a time, so this and
  Tailscale cannot both be connected.
- **Tailscale** (off). Reach this Mac from anywhere on your tailnet while it is awake. Threading
  answers on the address this Mac holds there, with the same certificate the other ways in present,
  so its row lists it the same way: **Address** `100.65.47.126:8760`, with your Mac's `*.ts.net`
  name under **Also** once Threading has read it. Turning it on does not put Threading on any other
  network: every way in is bound separately, so "tailnet only" means this one on and the others
  off. If the door is not up, its row says which of the three reasons it is: Tailscale is not
  installed, this Mac is not signed in, or Tailscale is not connected. All three come back on their
  own once Tailscale does; there is nothing to press.
  - **Open in a browser on your tailnet** (off) is a sub-option under it, and not a way in. It runs
    Tailscale Serve, which publishes Threading at your Mac's `*.ts.net` name with a publicly
    trusted certificate, so a *browser* on your tailnet opens it without a certificate warning. The
    Threading iPhone app does not need it: it pins the certificate this Mac holds and reaches the
    tailnet address directly. Turning it on publishes this Mac's name and your tailnet name in
    public certificate logs, so it is off unless you want the browser. Under its switch the row
    says where it is serving, or which admin-console setting is missing, with the button that
    opens it.
- **Hosted Direct** (every build), which carries Threading Direct. Choose **Enable Hosted Access**
  on its row and wait for its badge to say **Ready**. New Macs in the pilot need a one-use invitation; if
  prompted, choose **Enter Pilot Invitation…** and paste your code. Existing installations can
  reconnect without another code. No Apple sign-in is required, including in local and
  internal builds using Production. Paired iPhones and invited chat guests can connect across
  networks without a VPN while this Mac is online and awake. An existing phone pairing receives
  its hosted credentials when it next refreshes over a working connection to the Mac; enable
  hosted access before leaving home, or pair with the hosted code once it is ready. Direct verifies
  the Mac’s paired certificate before sending data. If an old Direct pairing asks you to scan
  again, scan the current code on your Mac; there is no unverified fallback.

In a Debug build or Threading's internal `/Applications` build, **Advanced > Developer Settings >
Hosted service** selects **Production** or the isolated **Development** service. Switching it
restarts only Hosted Direct; it does not quit Threading or close the local and Tailscale
connections. Public releases always use Production. After switching, open Threading on the iPhone
once so its hosted push registration is refreshed for that service.

**A sleeping Mac cannot be reached from away.** No way in answers while the Mac sleeps; only a
phone on the same network can wake it, and only when **This network**'s **Wake** says it can. The
ways in that work away from home say so in their "?" panels: "yes, while this Mac is awake".

**Keep this Mac awake**, under **Availability**, chooses what Threading does about it while Remote
Access is on:

- **Off** (the default). Your Mac sleeps as its energy settings say.
- **Plugged in**. Threading keeps the Mac awake on its power adapter. Unplug it and it sleeps as
  usual on battery; plug it back in and it is kept awake again.
- **Always**. Awake on battery too, which uses charge while the Mac sits idle.

Only while Remote Access is on: turning Remote Access off lets the Mac sleep normally at once. The
display still turns off, and closing a laptop's lid (unless an external display is connected),
choosing Sleep, or a critical battery still put the Mac to sleep. Nothing can wake a Mac that is
already asleep from away, and nothing is kept awake while Threading is not running.

The iPhone can still show the last chat list while the Mac sleeps. A brief background wake may
even refresh that list before the Mac sleeps again. If a chat will not open, wake the Mac, open
its lid if closed, and reconnect with Threading running. **Always** prevents idle sleep; it does
not override closed-lid sleep.

Beside the choice, a line says when your Mac goes to sleep given its energy settings and that
choice, for example "On battery this Mac goes to sleep after 5 minutes idle, and a phone away from
home cannot reach it while it sleeps." and under it "Plugged in, it stays awake. Choose “Always” to
keep it awake on battery too." While Threading is keeping the Mac awake, `pmset -g assertions` in Terminal lists
"Threading is keeping this Mac reachable for Remote Access".

A way in that cannot carry traffic says why in its own row, with the fix under the reason. If the
macOS firewall may be blocking the listener, its badge says **May be blocked** and the row says
where to allow it; because a Mac cannot observe whether an incoming connection was allowed, it
never claims to be reachable on that basis alone. With no way in switched on, the page says that
too rather than waiting for a pairing code that is never coming.

When the tailnet way in is on and not up, its row names which of three things is missing:
Tailscale installed, signed in and running, or this Mac's tailnet address. The first two are what
the `tailscale` command reports, and the third is what Threading actually bound. If your tailnet has not approved HTTPS
certificates, that is a Serve problem rather than a way-in problem, so it appears on the **Open in
a browser on your tailnet** row with an **Enable HTTPS…** button that opens the tailnet's approval
page; approve there, then **Retry Connection**. The first certificate a tailnet issues can take up
to a minute, and the row says so until it answers. **Open in Browser**, beside **Copy Pairing
Link**, tests the client on the Mac, and the page shows an owner-device QR code for the native app.

Beside the QR code is the 26-character pairing code of the certificate every routable way in
presents. Your phone pins that certificate when it scans the QR code and compares this code with
what answers every time it connects, so the two can be checked by eye. At the bottom of the page,
**This Mac’s Identity** holds the operations that change it. **Prepare Rotation** mints
the next certificate and announces it over the connection your devices already trust; **Activate
Rotation** switches to it, and a device that has connected since the announcement keeps working
with nothing to do. **Reset Identity…** throws the certificate away and mints a new one, which
every paired device has to scan again; it asks first, and it is the answer for a lost or unreadable
key rather than the ordinary way to change certificates.

Pairing is for your own trusted devices: a paired owner can see your unarchived chats, manage
them, and approve bounded Native permission requests. To involve somebody else, use a session's
**… > Share Chat…** and
choose **View** or **Collaborate**, optionally enable **Allow approving agent requests**, then
press **Copy Link**. The copied invitation is one HTTPS link. It opens Threading on iPhone, or a
webpage with **Continue in browser** and **Open in Threading**. Browser guests do not need an
account or installed app. Keep the link or bookmark the joined page to return to that chat from
the same browser; clearing its site data removes the saved access.
On iPhone, **Share link** hands the complete invitation to the system share sheet, and
**Copy link** copies the same URL, including its invitation code.

With **Hosted Direct** ready, a chat invitation works across networks
without Tailscale. Otherwise, and always in release, beta and nightly builds, the sheet says the
recipient needs access to your Wi-Fi or tailnet, and a browser guest opens the client this Mac
serves over that network. The Mac must remain online and awake. **View** follows the chat; **Collaborate** also allows typing and sending prompts.
Approval separately allows answering permission requests, letting the agent run commands and
change files without asking you. View requires a running chat, so a dormant chat starts the
selector at Collaborate with approval off. The sheet stays open while preparing the link, with
Cancel available, and reports a preparation failure in place.

The invitation works once and expires after
24 hours only if unused. Acceptance creates a device-bound membership that lasts until
**Stop Sharing** or explicit member revocation. Unused invitations and accepted memberships are
kept in the Mac's protected Keychain when this build can access it, so disabling Remote Access or
restarting the app suspends them without silently making collaborators rejoin. An ad-hoc build
falls back to the login Keychain and the **Remote credentials** row says that the command line can
add or delete entries there. Permission approval is an explicit right for that member and chat;
it never grants another chat, Mac settings, or the ability to create shares.

Paired owner devices also see **standalone terminals** in the iPhone and browser dashboard. On
iPhone a terminal is a row in the same list as the chats, drawn the same way: where a chat's tile
shows its agent's mark, a terminal's shows the terminal symbol, and a shell that is not running
dims the way a disconnected chat does. Open one to attach to that project shell; if it is stopped,
an owner may start it remotely. A terminal has no chat transcript, archive, workspace tools or AI
permission cards, so its screen exposes only the terminal and terminal sharing actions.

On iPhone, **… ▸ Organize ▸ By project** places terminals inside the project that owns them,
after its chats. Choose **By type** to gather chats and terminals across projects under their own
**Chats** and **Terminals** headings; its **Direction** section offers **Chats first** and
**Terminals first**. The choice is saved on that iPhone. In **By project**, tap the disclosure arrow to
collapse or expand a project’s chats and terminals. The iPhone remembers each project’s state
across navigation, reconnects and app launches, separately for each paired Mac. Tap the project
name to open its full list, or **+** to start a chat even while the group is collapsed.
Collapsing changes only this phone’s navigation; it does not archive or stop chats.

Expanded projects initially show three chats, with pinned chats first. **Show 5 more** reveals
five more in the same card, a second press five more again, then **Show remaining (N)** the rest.
Once more than three are showing, **Show fewer** sits at the right end of the same row, so you can
go back to three at any point without opening the whole list first; when every chat shows, the
row itself becomes **Show fewer**. Showing fewer leaves the project's name where it is while it is
on screen, and brings it back into view if you had scrolled past it. The preview remembers your
choice while navigating and reconnecting, separately for each Mac, and starts compact on a fresh
app launch. Hidden chats working or needing attention are summarized below Show more while the
catalogue is live. These buttons, the project fold arrow and **+** respond with a light haptic.
Standalone terminals remain visible independently; the full project list, Search, Recent, By
type, Archived and Snoozed retain their complete lists.

Use a standalone terminal row's **… > Share Terminal…** to give somebody access to that terminal
alone. **View only** follows output from an already-running shell and cannot type, resize or start
it. **Full control** can start the shell and run commands as your Mac user, including commands
outside the project—the project folder is a starting directory, not a security boundary. Neither
grant can approve AI permissions, see another chat or terminal, change Mac settings, or create
shares. **Stop Sharing Terminal** revokes its unused links and accepted memberships; as with chat
shares, merely turning Remote Access off suspends them rather than silently deleting them.

You can pair several phones and tablets with the same Mac. Each receives a separate Keychain
credential and can control sessions concurrently; Settings lists and revokes them independently.
The iPhone still shows that Mac once even when it knows several of its addresses. It follows the
connection policy chosen on the Mac, shows the active route beside its connection status, and can
fail over or adopt another advertised address without being paired again.

### Faster return to a chat on iPhone

In the iPhone conversation view, consecutive tool calls share a descriptive disclosure such as
**“4 file reads · 2 commands”**
instead of filling the chat with separate command cards. Tap it to see each call, then tap an
individual call to inspect its output. Messages stay visible between groups; failed and running
counts remain visible while a group is closed. Approval requests and questions stay outside the
fold. Your open groups stay open while reconnecting or loading earlier history in that screen.

On return, **Since you left** summarizes new replies and tool activity. Tap it to jump to the
first new item, latest reply or pending decision. Your reading position stays where you left it.
Result cards beneath the latest completed reply open the current working-tree review, images
and other attachments, or the active browser tab.

When an agent provides a signed app's install link, **Install app** appears beneath the latest
completed reply with the app label and download host. Tap it to open the iOS installer directly
from Threading, then confirm with iOS. The signed app must permit your device, and its manifest
and download must be reachable over HTTPS; this can work over cellular as well as Wi-Fi.
**Sent to iOS** means the installer opened, not that installation finished. Open the installed app
to check its build. Use **Open installer again** if you cancelled. A temporary download link stops
working when its hosting session ends, so ask for a fresh link if it has expired.

In a **TUI/terminal conversation**, ask the agent to offer an **Install** button through
`show_actions`; it appears above the iPhone terminal keyboard. You can also tap the complete
install URL the agent prints, or a short **Install app** hyperlink in a visible shell. These paths
wait for your tap and guard against repeated taps before handing the request to iOS. Open the
conversation in Threading on your phone and tap there; clicking in the Mac's terminal does not
forward the install request to the phone. This requires the updated iPhone app.
Ordinary HTTP(S) links and short terminal hyperlinks also open with a single tap on the iPhone;
no mouse hover or Command key is needed.

Ask “install this build on my iPhone” to have the agent open the iOS install confirmation in your
current chat. You still press the system **Install** button. Asking for a build only builds it;
asking for an install link gives you the link or an install button to open yourself.

After you press an action or its ×, it moves behind the tray icon (**Saved actions**) in the
keyboard toolbar. Tap that icon to bring it back, including retrying an install you cancelled.
The shortcut expires with the original offer. A new set of agent actions replaces the old set;
a host restart also clears these temporary actions. Both apps need the updated action support.

Ask an agent to use **ios_install_guide** to prepare a download. The built-in guide explains
signing, the reusable hosting command, checking status and stopping the download. Temporary
Cloudflare hosting is free and lasts at most an hour; your Mac must stay awake and online.
An operator-configured Mac can use a recognizable address such as **install.threading.codes**,
which iOS shows in its confirmation. Otherwise the helper uses a randomly named Quick Tunnel.
Named-host downloads still expire; stop the previous download before offering a different build
on that hostname.
Anyone with the complete download link can fetch the app. If an older Threading version cannot
open terminal links, copy the supplied HTTPS page address into Safari on the iPhone for the first
update. The Workspace Browser preview is read-only; use **Browse on iPhone** to interact with it.

The iPhone chat keeps its pinned status, delivery choices and composer on a separate themed
background with a border above it, so this area stays distinct from the scrolling messages.
On your own paired device, a line of small chips beneath the prompt shows the current
**Model**, **Effort**, **Permissions** and **Speed** when the current provider supports them;
swipe the line sideways if it does not fit. Tap a chip to change the same session
setting as on the Mac. Controls stay visible while temporarily unavailable. Permission choices
say when they apply; some providers require the chat to restart. Claude has no live effort
control, so that control is absent for a running Claude chat. Shared participants cannot change
these owner settings. Both apps need a version that supports the controls.

While a capable Mac is working, the chip line starts with when your message reaches the agent:
tap it and choose **After this task** to queue a follow-up or **Send now** to join the current
task when the provider supports it. One line above the composer shows **Queued**, **Delivered to
agent**, or **Working on this**, using the Mac's actual receipts, followed by the message and a
count of any others. Tap the line to see the complete delivery summaries and list. Older Macs
retain their ordinary send behavior.

Tap the microphone in an empty composer to dictate a draft, or choose **Dictate message** from
the attachment menu to add speech to existing text. Tap Stop, edit the words, then Send. Tapping
an attached image opens markup: draw with a finger or Pencil, then Apply to upload the marked
copy. Cancel keeps the original attachment.

The iPhone keeps a blurred preview of each terminal chat you leave for up to three days, with no
fixed limit on the number of chats. A new capture refreshes that chat's expiry. Previews are kept
only in memory and may be discarded when memory is needed; after restarting the app, chats show
the loader until their content arrives.

When you leave a chat, the iPhone normally keeps up to five authenticated connections warm for
two minutes. It does not keep the terminal running on the phone: while held, that connection gets
no output or conversation updates, owns no terminal size, and does not appear as a viewer on the
Mac. Returning to the same chat reuses the secure connection and then receives a fresh screen or
conversation snapshot. Older Mac builds that cannot park safely disconnect as usual.

Open **iPhone Settings → Advanced** to choose a 5–300 second hold and a pool size from 0–8; set
the size to zero to disable it. The page shows current use, reuse hit rate, pool misses,
average and longest holds, holds that expired or were evicted without reuse, why each aggregate
ended, and fixed timing buckets. These metrics stay on the iPhone and contain counts and timings,
not Mac names, chat names, prompts, or a connection history. Use **Reset connection metrics** to
start a new comparison after changing the settings.

After the iPhone has loaded a session list once, it keeps a small last-good copy for that exact
pairing. On a later launch the dashboard can show those saved chats and terminals while it checks
the Mac, with an **Updated…** age beside the connection status. You can browse projects and open a
saved row immediately; the chat or terminal then waits for the Mac and verifies that the row still
exists before it resumes or connects. Current working/availability marks and actions such as New,
Search, rename, archive and sharing appear only after the live list arrives. An expired or revoked
pairing and **Forget Mac** remove its saved list.

When the iPhone has no saved session list yet, the dashboard shows only what it is doing now:
checking saved connections, trying **Threading Direct**, **this network**, **VPN**, or
**Tailscale**, or loading sessions after the Mac answers. The current words carry a short traveling
fade; Reduce Motion keeps them still. If one route does not answer, Threading moves to the next
saved route automatically; you do not need to restart the app or choose a connection manually.

Tap the title at the top of the chat list, a project's chat list, an open chat or a new-session
draft to see how the phone is connected. The panel names the Mac and the way in that answered
(**this network**, **VPN**, **Tailscale** or **Threading Direct**), the address it answered at and
when, whether the certificate it presented matched the identity this phone pins, and the remote
protocol on both sides. Under it are the HTTP protocol and the DNS, TCP, TLS and server-wait
timings of the request that answered; every saved way in with its address, with the one in use
marked and an address found by discovery on the current network listed first; and this iPhone's
own network (Wi-Fi, cellular, Ethernet, Low Data Mode) with its addresses per interface.
**Check connection** tries the saved ways in again, and **Copy details** puts the same words on
this iPhone's local clipboard without Universal Clipboard sharing. Nothing in the panel leaves
the phone, and the copy never includes the pairing credential. While the Mac is unreachable the
panel keeps the last way in and address so you can see what stopped answering.

A connection that cannot be made says so rather than spinning. A Mac that accepts the connection
and never answers is reported after a short wait, and the chat title stays tappable to retry. Two
failures are named because retrying them changes nothing: **This Mac’s address has changed. Scan
its QR code again.** when something other than that Mac answers on the remembered address, which
happens when another machine took the address your Mac used to hold, and **Threading needs Local
Network access to reach this Mac on Wi-Fi. Turn it on in Settings.** when iOS is blocking the
connection.
Tapping the title takes you to the pairing screen or to Settings rather than repeating the
attempt.

On the same Wi-Fi, the iPhone finds the Mac by itself. **Announce on this network**, inside the
**This network** row, is the switch for it, and it is on to begin with. The announcement carries
an opaque name plus three things: this Mac's id, the protocol version, and its certificate
fingerprint. It never carries your name, the computer's name, or anything about your chats, and
it is not a way in: pairing is still only ever the QR code. The iPhone pays attention to an
announcement only when the fingerprint is one it already trusts for a Mac you have paired with,
so a stranger's Mac on the same network is ignored. What it buys you is the case that used to
need a re-scan: when your router gives the Mac a different address, the phone finds the new one
and reconnects with nothing to do. It works on Wi-Fi and Ethernet only, not through a VPN or
Tailscale, where the Mac's advertised address list is what carries the connection instead. Turn
it off if you would rather the Mac stayed quiet; the connection keeps working, and the phone goes
back to remembering addresses. The first time Threading announces itself, macOS asks for
permission to use the local network.

Under the switch the page prints what is actually on the network, **Announced as** and the opaque
name, so you can see for yourself that no name of yours is in it. Beside it is what the
announcement buys while the Mac is asleep. macOS can hand an announced connection to a sleep
proxy on your network, which is what an Apple TV, a HomePod or a capable router provides, and the
proxy wakes the Mac when your phone connects. Threading says **Can wake this Mac from sleep**
only when both halves are true, and otherwise says which one is missing: that **Wake for network
access** is off in System Settings, that there is no sleep proxy on this network, that it has not
checked yet, or that nothing is being announced for a proxy to answer for. It never promises
waking on a network that cannot do it.

When the code you scan carries this Mac's identity, the pairing screen says so: the iPhone will
then trust exactly that Mac's certificate and nothing else, with no certificate authority in the
path. The phone's **Settings** shows the 26-character identity code under the Mac it is paired
with, and it is the same code the Mac's own Remote Access settings print, so the two can be
compared by eye. A certificate
that does not match is reported by name, **This Mac’s identity does not match the one you paired
with**, and never as a network error or a changed address. If Remote Access was reset on the Mac,
scan its code again; a Mac that replaces its certificate the ordinary way announces the
replacement first, and paired phones follow it with nothing to do.

Each chat in the iPhone list is named by its agent, not by its screen: the row carries the agent's
own mark, and a login other than the CLI's default one adds its chip on the mark's corner and its
name beside the chat's state — the same two facts the Mac sidebar carries. A small glyph after the
connection icon says which surface you will land in: a terminal for the agent's own UI, a speech
bubble for a Native conversation. Rows are two lines tall, so a long chat title is shortened here
and shown in full once the chat is open. When an agent renames a chat, its title morphs to the new
name in both this list and the open chat's navigation bar.

Starting a chat from the phone opens it. The **New** pill floating at the list's bottom edge
(beside **Search**, which searches conversations, files and destinations on the connected Mac),
or the **+** on a project's heading, pushes a **New session** screen — Back returns to the list
it was opened from. The
middle of the screen says what will start and where — **Agent in AnotherTerminal**, each word a
dropdown, with the branch under it; choose **Manager** to start a project manager instead. The
agent and account are the disc at the top right, the agent's mark ringed by that account's usage,
one ring per limit window (the week outside, the five hours inside it, and a model's own window
innermost when the draft will run a model the plan meters separately), with the full usage
figures in its menu. That menu is a panel of the agents as a strip and the chosen agent's logins
as rows. Under each login's name is its weekly limit as a bar and a percentage, with a tick
across the bar marking how far through the week the clock is — a fill past its tick is a week
being spent faster than it refills — and beside the name is when that week resets, as a moment
and a wait, such as **Mon 09:06 · 4d 1h**. A login that has run out of a limit shows that limit
instead, in red, with when it comes back. Tap a row, or press anywhere on a group and slide, and
the choice follows your finger
with a tick at each crossing until you lift on the one you want. The model-by-effort matrix
under the run line answers a finger the same way. The composer at the bottom holds the prompt and, under
it, one line for the run — **GPT-5.6 Sol · High**, a menu of model, effort and speed — and two
glyphs for permissions and interface, each a menu; a glyph takes the accent colour once its
choice departs from the default. This iPhone remembers the model and effort of the last chat that
started successfully for each Mac, agent and account, even when you chose Auto; a failed or
abandoned draft does not replace it. If that model or effort is later withdrawn, the next draft
uses the Mac's current account defaults safely. The composer sits on
the keyboard's top edge while you type and follows the keyboard down; with the keyboard away it
is one thin line, the prompt and Start. Start turns that same screen into the chat's own — nothing
closes and nothing is pushed — and it stays there while the Mac starts the agent: a new session
shows "Resuming on your Mac…" for as long as that takes. The New Session navigation bar keeps its
title above the connected Mac and state, matching the two-row chat navigation title.

The prompt is a native iOS text area: touch and hold to use **Paste** at the insertion point.
Its paperclip adds **From Clipboard** when the clipboard holds a picture or file, plus **Take
Photo**, **Photo Library** and **Files**. You can attach up to eight items, each up to 24 MB; their strip shows
upload progress and Start waits until every item is ready. The Mac takes the complete set into
the first prompt when the session starts, or leaves the draft and its attachments in place if
creation is refused.

An already-running chat says "Opening chat…" while its own live stream attaches; this does not
mean the phone lost the dashboard connection. Connection phrases scroll as a complete line with
a short traveling fade, while Reduce Motion changes them immediately.

While the agent is working on a turn, the dotted thinking orb takes the place of the connection dot
under the chat's title, tinted with the app theme's accent, exactly as it appears beside the
conversation status on the Mac. It picks one of its nine animations per turn, never the one the
previous turn used, and gives the dot its place back when the turn is done.

The dashboard title names the connected Mac and shows its connection status underneath. Its
leading Mac button replaces the old device card: choose another paired Mac there to swap the
session list without re-pairing. The app remembers the selected Mac and the last open session.
Because continuity uses the paired host identity rather than its current URL, moving between this
Mac's addresses keeps the same saved state, while two different Macs that happen to expose
the same provider session id remain separate.

The dashboard's **…** menu stays as six destinations even when every owner capability is
available: **Organize**, **Sessions**, **Appearance**, **Usage**, **Settings**, and **Macs**.
Organization order and direction live under Organize; active/snoozed/archived views live under
Sessions; Pair and Forget live under Macs. Appearance opens the same scrollable Mac-appearance
page as Settings. Keeping those choices behind their named destination means the menu itself never
depends on iOS's over-height menu scrolling.

If your saved Macs are temporarily unavailable after the iPhone was locked, Threading restores
them automatically when you unlock and open the app. The recovery screen also offers **Retry**.
It preserves your saved pairing credentials; you do not need to pair again.

**Most recent** orders chats by when work last happened, with pinned chats first. Starting a turn,
steering an ongoing turn, and finishing work update that time. The age beside each chat uses the
same time. Restarting an idle agent process alone does not move a chat up the list. Older records
use their latest recorded turn start, or process activity if no work timestamp is available.
In **Most recent** and **By type**, no project heading stands over the rows, so each chat and
terminal names its project in its caption, before the account.

Choose a project heading to open that project. This screen contains only the project's chats;
its title keeps the connection status visible, and the **+** in the navigation bar starts a chat
already set to that project. Return to the Mac dashboard to browse another project or the recent
list.

On your own paired iPhone, open the dashboard's **…** menu and choose **Usage**. The native sheet
contains the same **Overview** and **Limit History** subjects as the Mac, with independent 7-, 30-
and 90-day controls. Overview shows measured cost/tokens, provider composition, totals, coverage
and pricing provenance. Changing the Limit History period keeps your scroll position and the
previous chart visible while the new history loads. Limit History shows one selected account/window's observations,
projection, reset evidence and **Banked resets**. A positive number is current inventory, zero
means none are available, and **Unavailable** means the provider did not report a count. A marker
in the history is separate evidence that a banked reset was previously used. A window that cycles
too often for a line to be read — a five-hour window over a month — is drawn as one column per
day (per window over a week, per three days over a quarter) at the highest reading it reached,
with the columns that reached the limit in red; scheduled resets are counted in
the rows beneath the chart rather than ruled through it. Each **Current
capacity** bar also carries the thin time mark from the Mac: usage before it is under pace and
usage beyond it is ahead of linearly elapsed window time. Usage is owner-only;
a one-chat guest never sees the menu item or the whole-Mac data behind it. When the selected Codex
login has inventory, **Use Banked Reset** asks the same explicit confirmation as the Mac and the
Mac performs the account mutation. Retrying a lost response cannot spend a second credit, and no
waiting chat is released until the Mac has read back real headroom.

For a shared session, choose its live input mode in the Mac's **Sharing** pane (or from the
control menu on iPhone/browser):

- **Collaborative** — everyone with reply access can send; completed terminal lines and Native
  prompts are still submitted atomically.
- **Focused** — one person controls the Claude Code/Codex terminal or Native composer while the
  others watch and keep their private drafts. The controller or owner can hand off at any time,
  and the owner can always reclaim control or switch back to Collaborative.

This can be changed while the session is running; it is not decided permanently at startup.
Set the starting choice for newly shared chats under **Settings > Remote Access > New shared
chats**. Control belongs to a person across their connected devices, not to the most recent tab.
If a guest controller drops offline, a 30-second grace period preserves the turn across a normal
reconnect before it returns to the owner. Revoking the controller returns it
immediately. A watcher can use **Request control**, which reaches the current controller through
the existing human-only **@** attention path. It never sends anything to Claude/Codex, and push
delivery follows that recipient's separate **Requests for my input** notification setting.

Each open device or browser tab has its own live presence row. In Native chats, every device keeps
its own draft; sending waits for the Mac's acknowledgement before clearing the exact submitted
text. If another composer wins the current turn, the session changes, or reconnect cannot safely
retry, your draft stays in place with an explanation.

Unsent Native drafts are saved as you type on macOS, iPhone, and the browser. iPhone terminal
Compose drafts are saved the same way; the Direct/Compose choice is saved once for all TUIs on this device. On iPhone,
immediately going Back or switching to Direct keeps your Compose text for the next visit.
iPhone and browser also reopen the last session and restore the reading position for Native
conversations and agent-UI terminals; the Mac restores each Native conversation's draft and reading position. This
state is device-local rather than collaborative: another person or one of your other devices does
not inherit half-written text, your terminal input choice, or pull your view away from where you
left it. Drafts are retained until sent or cleared; older position-only records may be pruned.

On the iPhone session list, swipe left to reveal **Archive**, or drag past halfway and release
to archive directly. The action highlights and says **Release to archive** when releasing will
archive; pulling back changes it to **Archive** again. A firm tick marks that threshold, a softer
tick marks pulling back, and a distinct impact acknowledges committing the action. Ordinary
dragging and closing stay silent. Swipe right or tap the shifted row to close the action. You can pick up a
row while it is settling; live status updates preserve your gesture. Archived rows reveal
**Restore**, which requires a tap. These actions are also available through accessibility.

The iPhone also remembers the last app appearance received from each paired Mac. After restarting,
it uses that theme immediately while reconnecting or offline, then adopts and remembers any newer
theme from the Mac. Changing Mac appearance from the iPhone updates the same remembered value.

On iPhone, a solo agent-UI terminal starts in **Direct** input: each key goes straight to the real
TUI. Use the Direct/Compose control on the terminal key bar's action row — the row above the
keys — when you prefer to write in the iOS text area and send the finished line at once. The choice is remembered across
all TUIs on this device, including after restarting the app. **Settings → On this iPhone → Terminal keys**
changes the same shared preference.

In **Compose**, Return inserts a new line; tap the send arrow to send the finished draft.
With an empty draft, the arrow sends Enter to the terminal, so you can accept a highlighted
choice or answer a prompt without typing text.
Paste inserts text at the cursor. Pasting a copied picture or file adds it to
the attachment strip for your next message, just like **paperclip → From Clipboard**.

When another reply-capable participant joins, the terminal temporarily uses **Compose**. The
entire line and Return are submitted together, in separate PTY writes, so another person cannot mix
their keystrokes into yours. The key bar's controls remain immediate, and the terminal returns to
its saved input choice when it becomes solo again. On iPhone, **Settings → On this iPhone →
Collaboration** controls people presence and typing indicators; these indicators never create
a push notification. They show other collaborators by name, count each person once across their
devices, and stay hidden when you are alone. Your own phone, tablet, and other connections never
appear as another participant.

To select terminal text on iPhone, long-press a word: it is selected at once, with handles to
drag, and the edit menu appears when you lift — slide before lifting to extend from that word.
The selection stays while the agent keeps printing. Beside **Copy**, the menu offers **Add to
message**, which turns the selected lines into a chip ("2 lines" and the first of them) and
clears the highlight; the chip's × removes it again. In the independent composer the chip is
sent with what you type. In a direct-input terminal the chip waits above the key bar, and its
insert control types the lines at the TUI's cursor without pressing Return, so you can finish
the prompt first. Either way the lines arrive as one paste when the program supports it, which
Claude Code shows as a single "[Pasted text]" token. A view-only link can copy but not quote.

The key bar under the terminal is two rows: a tight run of key caps against the keyboard, and
an action row above it carrying any keys placed there beside the paperclip, the eraser, the
Direct/Compose switch and the `⌨︎…` key editor. The eraser empties the agent's own input line —
the prompt inside the TUI, not your Compose draft — with that agent's editing keys, so it never
sends the text, interrupts a running turn or quits the agent. It appears for Claude Code, Codex
and OpenCode terminals. In Direct, holding delete keeps erasing across everything on the TUI's
line, including text this phone did not type. The caps are customizable per agent, per device — a Termius-style keyboard
that goes further than Termius's fixed catalogue. Every bar starts from a stock layout for its
agent (Claude Code's leads with ⇧⇥, the permission-mode cycle its TUI answers to), and the
action row's `⌨︎…` control — or **Settings → On this iPhone → Terminal keys** — opens the
editor: add chord keys such as ⌃→ or ⇧⇥ from the catalogue, add snippet keys that type saved
text (optionally submitting it with Return; long-press such a key to insert without running),
place any key on the top or bottom row, relabel it, drag to reorder with Edit, swipe to delete,
and reset to the stock layout. A submitting snippet types its text before sending Return as a
separate terminal action, so agent TUIs run it instead of treating the whole key as pasted text. The
⌃ and ⌥ keys latch: tap once to apply to the next key — from the bar or typed on the system
keyboard — tap twice to lock, tap again to release. Arrows, Home and End follow the TUI's
application-cursor mode, so full-screen programs receive the sequences they asked for. Layouts
are stored only on the device that authored them; an iPhone and an iPad keep separate bars. This
bar is the only one over the keyboard: the terminal emulator's own fixed accessory row is
removed, and the key row's trailing edge carries the control that puts the keyboard away and
brings it back.

You can also drag down through the terminal's local scrollback toward the keyboard to push it
away interactively, in both Direct and Compose. A Compose draft stays in the editor.

**Tapping a mirrored terminal clicks it.** A full-screen TUI that draws something to click —
Claude Code's "click to go to bottom", its option lists — receives a tap as a left click at that
cell, whether or not the keyboard is up. Because a single tap belongs to the program, it no
longer doubles as the way to summon the keyboard: **double-tap** the terminal for that, or use
the bar's keyboard control, which offers the way back whenever this terminal can type. A
terminal with nothing tracking the mouse behaves as before, where a tap takes the keyboard back.

Scrolling a mirrored terminal follows what the program in it wants. Full-screen agent TUIs such as
Claude Code track the mouse and scroll their own transcript, so **one finger** moves the agent's
view the way a wheel does on the Mac. A program that is not tracking the mouse leaves the finger to
the terminal's own scrollback instead. **Two fingers** always scroll the local scrollback, which is
the phone's equivalent of holding Option while scrolling on the Mac. Output no longer pulls the
view back to the bottom while you are reading above it; typing returns you to the live end. When
the terminal owns the scrollback and you are above that end, a small floating **↓** appears at the
lower right; tap it to stop the current scroll, jump back, and resume following. It stays out of
the way for a TUI such as Claude Code that is scrolling its own transcript.

**Pinch with two fingers** to make the terminal text larger or smaller. The iPhone remembers that
size across terminal sessions on this device. A hardware keyboard can use **Cmd++** and **Cmd+-**;
VoiceOver exposes matching increase and decrease actions on the terminal. The gesture changes the
TUI font, not Native conversation text.

Focused control is enforced on the Mac, not merely by disabling a button. A watcher may edit a
draft, select and scroll terminal output, and follow the session, but raw keys, paste/drop, mouse
reporting, atomic terminal sends and Native prompt sends are refused. Only the controller's
devices influence the shared terminal grid. Moving between advertised routes does not
change who holds control; a reconnect receives the current host-authoritative state.

Use the separate **@** button beside a Native composer—or above an agent-UI terminal—to ask a
specific chat member for input. The sheet includes accepted members who are away and allows a
short optional note. This is a human-only attention request: it sends no prompt to Claude or
Codex and no bytes to the terminal. A successful request appears as a quiet collaboration event
in open views and can notify the selected person's phone. **Requests for my input** is its own
notification setting. Repeated pokes to the same person are briefly collapsed.

### Buttons offered by an agent in the iPhone terminal

An agent can offer up to three compact action rows above the terminal keyboard. You can scroll
long commands sideways to read every character. **Insert** pastes the exact command at the
terminal cursor; in Compose mode it adds it to your device's draft. Your existing input is kept,
and you press Enter (or Send in Compose mode) when ready. **Open** opens a website on the iPhone.
**Install** asks iOS to open the signed app installer; iOS still handles confirmation.

Actions disappear after use, dismissal, or expiry (15 minutes by default, at most an hour).
The × inside each pill dismisses that action; the other actions stay available. The pills sit
against the terminal background. Receiving an action never runs a command or opens anything. This
feature requires updated Threading apps on the Mac and iPhone and currently appears in iPhone
terminal chats. Agents find it through the `show_actions` MCP tool; no extra MCP server is needed.

### Who is watching

The session status card at the pane's top-right grows a row whenever a chat can be reached from
outside this Mac: **2 following** while somebody has it open, **Shared** while a link exists and
nobody is on it. Click the row — or use the **Sharing** tab in the side pane — to see the whole
picture:

- **Watching now** — every live view, including multiple devices or tabs belonging to the same
  person and your own paired devices, which are marked as
  yours. Each row says what they may do, which surface they are on, and the terminal grid they
  are holding it at. Somebody composing a reply shows as typing.
- **With access** — people who accepted an invitation and are not looking right now, with when
  they joined and when they were last seen. **Revoke** ends their access immediately and closes
  anything they have open; because the invitation was single-use, letting them back in means
  sharing the chat again, so this asks first.
- **Invited** — links nobody has used yet, with when each was created and when it expires.
  **Copy** puts it back on the clipboard; **Revoke** withdraws it without touching anybody who
  already accepted a different one.

Your own paired devices carry no Revoke here: they are paired to the Mac rather than to one
chat, so unpairing them belongs in Settings, and the section links there.

A shared chat sizes itself to the window it is opened in. A collaborator's browser asks the Mac
to reflow the terminal to the width it can actually show — the same lease the iPhone takes, given
back when the page closes — while a view-only page, which is never allowed to resize your
session, shrinks its own type until the whole grid fits its frame instead. Two clients watching
one chat settle on the grid both can display, which is why the Sharing pane prints each one's:
the chat is held at the smallest.

A dormant session can be resumed remotely; a running agent UI mirrors its terminal scrollback
and accepts keyboard input, while Native sessions show the conversation, composer, and
permission cards. Long Native conversations initially open at their newest messages. Pull near
the top or choose **Load earlier messages** to fetch older pages without losing your reading
position. A permission whose edit diff is too large for a bounded remote snapshot must be
reviewed on the Mac, so a remote device can never approve from a partial preview.

On iPhone, the session's menu is the **account disc** at the top right — the agent's mark ringed
by how much of that login's allowance is used, one ring per limit window: the week on the
outside, the five hours inside it, and, for a chat running a model the plan meters separately,
that model's own window innermost. Open the menu and the account row spells out those exact
percentages followed by their next reset. A model-specific reset such as Codex Spark appears only
when that chat runs the model it meters. The compact disc also shows the login's badge when the
Mac supplies one; **Settings → Appearance → Account badge** can hide it. The menu still names
the account either way. It is the same disc the New session screen wears, so it
stays put when a draft becomes a chat. Open it and choose **Workspace** for **Browser**,
**Review**, **Files**, and **Attachments**, and for **Show This iPhone**, which sends the phone's
own screen to the chat on the Mac ([Physical iPhone in the panel](#physical-iphone-in-the-panel));
a swipe in from the right edge of the session opens
the same thing. Workspace is a drawer: it slides in from the right over the chat and follows your finger
as you pull it, leaving a sliver of the chat visible at the left edge; drag the panel back to the
right, tap that sliver, or use its close button to put it away. An attachment opens in a gallery
— swipe left and right between the session's attachments, read "3 of 27 · 1219 × 874 · 188 KB"
under the name, and use the ledger of thumbnails along the bottom to jump to any of them (the
Mac draws the thumbnails for images, PDFs and movies; other kinds show their glyph). A comparison
the agent showed on the Mac is here too: text as a `.diff` in the same diff view as **Review**, and
two pictures as an interactive comparison — pick **Wipe ↔**, **Wipe ↕**, **Fade**, **Difference** or
**Side by Side** from the mode control, drag the seam's handle or tap where it should go, or use
the slider. A swipe anywhere else still moves to the next attachment. Movies play
in this gallery, streamed from the Mac in small authenticated pieces, so even a recording larger
than the ordinary attachment download limit remains visible without loading the whole file. Tap
the Share button to send or save the attachment currently on screen through the standard iOS share
sheet; large movies are prepared from the same bounded stream, and the temporary phone copy is
removed when the sheet closes. Long-press an image for **Copy Image**, **Share…**, or **Save to
Photos**. Copy keeps the original image data; Save to Photos asks for permission to add pictures
only when you choose it. **Save to Files** is available in the share sheet. VoiceOver exposes
the same image actions. If an agent opens a
page, Threading does not pull you away from the chat. The account
disc takes one quiet breath and keeps a small dot until you open Browser. Browser is a
full-screen, full-width read-only follow view of the Mac tab. Close returns to Workspace. It
follows the active Mac tab until you pick a specific tab from the menu. The Mac still owns
navigation and interaction, and private
tabs never send a preview. The picture is taken on the Mac, so a page only the Mac can reach, such
as a dev server on its own localhost, shows on the phone like any other. Ask the agent to open
its local URL using `browser_navigate`; no LAN address is needed for this preview. If the agent
opens a shared web page, **Browse on iPhone** opens an interactive browser inside Threading.
It has its own navigation and website login; the Mac tab stays unchanged. Public websites open
in Safari's in-app browser. Localhost pages connect privately through your Mac, including page
assets, forms and live reload, using the selected site's host and port. Keep the Mac awake and
use Threading Direct, Wi-Fi/VPN, or Tailscale; the legacy Relay route cannot carry local previews.
Local website data is discarded when you close the browser, and a local preview can remain open
for up to an hour before it needs reopening. Another localhost port needs its own preview.
Close returns to the screenshot follow view.

**Mirror** shows the page you are building on the iPhone itself, full screen. Choose **Start or
Stop Mirroring to iPhone** from the command palette, or **Mirror to iPhone** under Browser Options
in the browser strip. Nothing asks: an idle phone with Threading open shows the page at once, a
phone where Threading is closed gets a notification that opens straight into it, and a phone you
are typing on or touching only shows a small **Mirror ready · Show** pill. The page renders on the
phone, so its size, safe areas and touch are the real ones, and every reload or navigation on the
Mac follows without a blank frame. Hold two fingers on the phone's screen for the controls
(Reload, Interactive or View Only, Lock Rotation, the guide again, End Mirror); the first mirror
teaches this. A chip beside the address on the Mac shows which phone and what it is doing, and
its menu reloads, switches phone, changes the mode or stops. Turn it off per Mac in the phone's
**Settings → This Mac**.

If the agent
opens a shared web page, tap the menu beside its address to **Open in Browser**, **Share Link**,
or **Copy Link**. These actions use the exact URL at the moment you choose one; the address shown
in the reader may omit credentials. Opening uses the iPhone's browser, with its own sign-in and
network access. A Mac-only localhost page can still be previewed here even if the iPhone's
browser cannot reach it. Links from private tabs are unavailable on the iPhone. If the agent
needs browser permission, a prompt appears automatically over the open chat with the same
approval choices as the Mac. Workspace → Browser also keeps the pending question available. You can approve or deny from your paired owner iPhone; answering there also dismisses
the Mac's prompt. Sensitive browser actions and website-data clearing work the same way, and so
does every other question Threading asks on an agent's behalf: control of a Simulator, a Device
Logs tap, moving the chat to another checkout, deleting build output, a traffic-capture client and
the warning before a macOS permission. They appear over the chat they belong to, and the chat reads
**Blocked on an approval** until someone answers. Requests expire after five minutes and are
cancelled when the turn ends. macOS and Keychain system prompts still require the Mac, but while a
chat is working your iPhone is told **Your Mac is showing a security prompt**, so it does not wait
unnoticed. The Workspace is
available only to a paired owner device, not one-chat
guest links. Attachment files are still fetched only when you choose one, and only if the file
remains inside that session's checkout.

The iPhone explains notifications in the dashboard before asking iOS for permission. They cover
accepted shared chats, Native permission cards, a session that changes into waiting for your
response, routine completed turns, explicit human input requests, and updates you explicitly ask
an agent to send when it finishes. Every category can be disabled independently, with a master
sound switch and separate sound switches for each category. Under **Turn completion**, each phone
also has its own **Include response previews** switch, off by default. Turning it on allows a
plain-text excerpt of up to 320 UTF-8 bytes to leave the Mac through the selected hosted service
and Apple Push Notification service and to appear on the lock screen according to iOS settings.
Threading does not claim to detect secrets; leave it off for the generic **Finished its turn.**
body. Opening one goes directly to its chat;
permission details and Allow/Deny stay behind the authenticated chat rather than appearing on the
lock screen. Terminal UI prompts are not parsed, so use the app's **@** control when a person
needs attention. With Hosted Direct's push service the notification reaches a
suspended phone; otherwise, the settings page marks
the connection **Live only**: notifications arrive while Threading on iPhone is connected. For `notify_user`, “me” follows
whoever wrote the current turn; an explicit request can instead target the owner, everyone in
this chat, or a named member. Open sessions show the device-aware live roster and **Name is
typing…** without locking anyone out of a composer; the iPhone exposes separate switches for
both indicators.

**Push Test** sends a notification from a chat so you can see how it arrives. Open it
from the **+** in the chat's display panel, from **View**, or by searching the command palette for
“test notification”; the **?** of **Settings → Remote Access → Notifications → Quiet while you use
this Mac** points to it too. It
tests the Mac as well as the iPhone, whatever the name says. It starts
from the chat's latest request — an agent's `notify_user` call or your own last test — with its
title, message and delivery (**iPhone**, **This Mac** or **iPhone and Mac**), and shows how that
request ended. Edit anything and choose **Send Test**, or press **⌘↩** anywhere in the form. A
blank tab is set to your iPhone.

Two rows appear only when they have something to ask. **Recipient** appears in a chat shared with
other people: you, whoever wrote the current turn, everyone, or a member by name. **When tapped**
appears when the agent linked an attachment, browser tab or panel; it says what the link opens,
and a link that has expired can no longer be chosen, so a resend opens the chat instead.

An agent's `notify_user` never opens, selects or reveals the tab, so the panel stays on whatever
you were looking at. If the tab is already open it updates in place, and if you are part-way
through editing it keeps your draft and only reports the agent's result. “Queued” means Threading
found a usable route; it does not confirm that iOS displayed the notification or that a watch
reacted. The latest request is kept in memory only, so quitting Threading or deleting the chat
discards its text and link. Test sends go through the same permission and recipient checks as an agent's request.

Routine completion alerts are activity-aware per participant. A foreground authenticated phone,
a follow-up from any authorized device, or another accepted remote interaction suppresses or
cancels that participant's obsolete completion across this Mac's shared chats without affecting
anyone else. The owner can also choose **Settings → Remote Access → Notifications → Quiet while
you use this Mac**: Off, 1, 2, 5 or 10 minutes, with 2 minutes as the default. While the Mac is in
use — any clicking, typing or scrolling, in whichever app is in front — the owner's completion
waits until that long after the last input; a keystroke or click in Threading itself cancels it as
already seen. Locking the screen or sleeping the display sends a waiting completion at once, since
the Mac can no longer show it; merely switching to another app does not. Permission and question
pushes also wait while their
recipient is active; they remain pending until answered or until that person leaves or goes idle.
Mac activity applies only to the owner. Direct human requests and notifications explicitly
requested from an agent or extension remain immediate.

If a completion becomes obsolete after Apple accepted it, Threading attempts to retract it live
and with a best-effort silent push. iOS may postpone or discard silent pushes, especially after a
force-quit, so the phone also clears Threading completion, question and permission alerts when
that chat opens. Simply opening the app clears completions but preserves requests in other chats. Answering a question or permission request on the Mac or phone
also retracts its exact notification, subject to the same silent-push delivery limits.

The iPhone obtains and registers its APNs token automatically after you enable notifications;
there is no token to copy in ordinary use. The Mac keeps that registration with the pairing and
restores it when Remote Access starts, so restarting the Mac does not require opening the iPhone
app again. Development builds register a sandbox token and TestFlight/App Store builds register a
production token; the hosted provider routes each to the matching Apple endpoint.
The opaque hosted registration is bound to the service that issued it, so development and
production registrations cannot accidentally cross brokers. If the Mac changes service, opening
the iPhone refreshes that registration; until then an explicit notification request says that the
registration belongs to another hosted service rather than suggesting that pairing was lost.
A temporary hosted registration failure — the network, a timeout, a rate limit or a server
error — keeps the last working push registration for the same phone token and service, while
changes to notification preferences still take effect. A refusal from the service, or a phone
whose hosted credential is missing or expired, falls back to Live only rather than claiming push
delivery it can no longer refresh.

The iPhone and browser keep their own bounded, content-free connection history; it is not sent to
the Mac by default. From **Diagnostics** on iPhone, or beside the Mac on the browser dashboard, a
paired owner can choose **Share diagnostics for 30 minutes**. Existing and new connection events
then join the Mac's share-safe support timeline until the timer expires, you stop sharing, or the
client closes. Raw logs, messages, prompts, terminal output, paths, URLs, notification text and
credentials are never sent, and one-chat guest links do not get this control.

Direct terminal typing also keeps occasional content-free latency samples. For supported
single-character input, these follow the key through a matching terminal-cell draw and estimate
the next display opportunity. They distinguish that estimate from the Mac's input acknowledgement;
unmatched samples report no visible-character latency. Typed characters are never included.

For ongoing agent-assisted checkups, **Local diagnostics** is a separate opt-in. Turn on **Allow
paired-iPhone checkups** under **Settings > Advanced > Local Diagnostics** on the Mac, then turn
on **Local diagnostics** under **Settings > Advanced > Local diagnostics** on the iPhone. Both are
off by default and either switch stops new requests immediately. The iPhone's **Automatic error
screenshots** is a third, narrower switch: it keeps at most three foreground Threading-window
images and is not needed for ordinary connection evidence. The Mac keeps at most 40 bounded
captures until **Clear Evidence** is pressed.

Then ask an agent: **“Check up on my iOS app usage. Use the newest cached evidence if my phone is
offline, and tell me whether the evidence is fresh or cached.”** The shorter **“Check up on my
iOS app usage”** also works. Add **“include a screenshot of the current screen”** only when that
is what you want. These checkups contain fixed connection and app-state fields rather than
prompts, terminal output, paths, credentials or notification text. They use the paired local
network route; that does not prove both devices are on the same physical Wi-Fi access point.

Every link is a password, but an owner pairing code is much more powerful than a one-chat guest
link. It is a one-time bootstrap exchanged for a unique device credential kept in Keychain on
both Mac and iPhone. Turning Remote Access off or quitting closes every connection and suspends
both paired-owner and one-chat guest credentials. They are restored from the protected Keychain
when available, or from the explicitly reported login-Keychain fallback, when Remote Access starts
again; use **Stop Sharing** or revoke a named member/device to remove one permanently. A pairing on
the tailnet has a stable private address and reconnects after a restart,
because the port is sticky and a tailnet address does not move. If you also switch **Open in a
browser on your tailnet** on, Threading refuses to replace an unrelated Tailscale Serve handler
already using its HTTPS 8443 endpoint. Tailnet ACL rules written against port 8443 were written
for Serve; the way in your phone uses is the listener's own port, `8760` by default, so a rule
that restricts Threading has to name that one. Without a signed-in Tailscale installation the
tailnet way in has no address to bind and says so. **Open in Browser** still works locally. See
[Remote access](docs/REMOTE_ACCESS.md) for pairing, notifications, the complete security model,
and beta limitations.

### Your Threading account on iPhone

**Settings → Threading Account** signs in with Apple. No name or email is asked for. While
connected to a Mac you own over Hosted Direct, **Link … to Your Account** adds that Mac to the
account: the Mac hands your iPhone a one-time code over your own connection, so it never signs in
itself and its private installation key never leaves it. A linked Mac may have 64 devices instead
of 8. The screen lists the Macs in your account; on another iPhone signed in to the same Apple
Account, **Add** puts one on that phone without scanning its code, because the Mac's identity
code reaches it through iCloud Keychain. Without iCloud Keychain, scan the Mac's code once. On the
Mac, **Hosted Direct** under **Settings → Remote Access → Ways In** says **Linked**, and opened, its
**Account** says **Linked to your Threading account**; **Unlink** there takes it out of the account,
and devices already paired with it keep working.
**Linked Workrooms** lists the Macs whose workroom questions you answer because you accepted an
invitation with this account: each is on this iPhone, has **Add** when another of your devices has
already verified that Mac, or asks you to open its invitation here.
**Sign Out** ends this iPhone's session, even
offline, and leaves the Linked Workrooms you joined with the account on this iPhone; **Delete
Account…** removes the account and everything the service keeps for it, and your Macs go back to
working without one. Pairing on your own network or over Tailscale never needs an account.

### Reporting a problem from your iPhone

Shake the phone to open a report sheet on the screen the problem happened on. That screen is
captured as the sheet opens and stays on the phone; the checkmark at the top right decides whether
it goes with the report, and the sheet shows you the exact picture while it does. Describe what
happened, then send it to Threading privately or share one zip of the selected report files, named
after the moment you made it so saved reports never collide. On a paired owner device that can
manage sessions, **Send to Mac** instead starts a chat on your Mac with the whole report,
including the screenshot preview when it is included. The report text becomes the opening prompt;
the screenshot is a real image attachment beside it, so the agent receives pixels rather than a
base64 string. Threading takes the image into that session's attachment storage before the chat
starts. If the Mac cannot accept it, no partial chat is created; an older Mac asks to be updated
instead of silently dropping the picture.

That chat is configured on the Mac, not on the phone. It comes up on the same agent, login, model,
reasoning level, speed and permission mode as the chat you used most recently in that project, so
it arrives ready to work rather than needing to be reconfigured.

Where it works is your choice, under **Settings > Remote Access > Reports from your phone**:

- **The project's own checkout** — the default, and what this button has always done.
- **Their own workspace, merged when finished** — the chat gets an isolated worktree of its own,
  which Threading fast-forwards into the checkout it started from once the agent finishes.
- **Their own workspace, kept for review** — the same isolation, kept afterwards so you can read
  the work before it lands.

The two isolated choices need a Git project whose agent has Threading's session tools; elsewhere
the report still starts its chat in the project's own checkout. The phone tells you which one you
got. Reports from a phone never open a pull or merge request.

### Ask an agent to copy text

Ask “Copy this to my Mac clipboard” or “Copy this to my iPhone clipboard.” The agent uses
`copy_to_clipboard` with an explicit `mac` or `ios` target. It supports text, code and links
up to 64 KiB and preserves whitespace. It replaces the clipboard's current contents.
The tool is included in **Settings → Tools → This session**.

For iPhone or iPad, keep this chat open in an updated ThreadingMobile while the copy runs.
Both the Mac and iOS app need this feature. The phone verifies the write before the agent
reports success. If the app is inactive or disconnected, open the chat and retry. Delivery
never silently switches to the Mac, and iOS writes stay local to that device. If multiple
of your iOS devices have this chat open, leave it open only on the intended device.
Images, files and copying while ThreadingMobile is in the background are not supported.

## Linked Workrooms

Agents can put structured questions to people outside this Mac — a domain expert, a customer, a
colleague who does not use Threading — and get their answers back as mail. It is off until you
switch it on in **Settings ▸ Workrooms**.

- **Rooms.** Ask an agent to create a workroom for something you want reviewed or decided, such as
  a batch of tickets. A room belongs to the session's repository — every checkout and worktree of it
  reaches the same rooms, so a chat that moves to another worktree keeps them — and is private.
- **People.** Add people in **Settings ▸ Workrooms** with a name, a short handle and their
  language, or let an agent propose one when it asks to open a room.
- **Questions.** The agent writes each question in the person's language, with an answer form —
  choices with their consequences, yes or no, a number with a unit, text, or agree / disagree /
  not sure — plus background and evidence. Threading records the branch, commits and changed files
  the question was asked about, for the agent and you; the person never sees code. A room can
  hold up to **500 open questions**, with no hourly quota or wait between batches. Keep separate
  decisions as separate questions. Answering, declining or withdrawing a question frees a slot;
  waiting does not. The participant's inbox stays paginated. Until a question is answered, the
  agent can change it; the person sees the new version with a message from the agent saying what
  changed. An answered question keeps the words it was answered on.
- **Opening a room.** Nothing is reachable from outside this Mac until you approve it. When an agent
  asks, a sheet names the room, the person, how many questions are waiting, the tunnel, how long it
  stays open and the agent's reason. Approve, and the chat's **Workroom** panel opens with the
  person in it: choose **Invite to App…** there, or open **Answer in a browser** in **Settings ▸
  Workrooms**, choose **Copy Link** and send it yourself. Each web link works once and signs in
  that browser; copying a new one cancels an unused earlier one. **Sign Out…** ends a person's app
  access, their browsers and any link they have not used, and keeps the person with their rooms
  and answers; its sheet lists what ends and what stays, and **Sign Out and Invite Again…** shows
  a new invitation at once — the way back in for someone whose phone lost the room. **Remove…**
  also takes them out of Workrooms, after a sheet that says the same: agents can no longer ask
  them, and their questions and answers stay in the rooms.
- **Beside the chat.** Choose **Workroom** from the **+** menu of a chat's side panel (or View ▸
  Panels, or the command palette) to see that chat's workrooms.
  - **Who answers** lists each person once. A badge says where they stand: **Joined** (in the
    app), **Invited**, **Signed in**, **Browser**, **Not joined**, or **You**. Beside it are when
    they were last active, whether their phone will notify them (**On**, **Off**, **Only while the
    app is open**, or the kinds of news they turned off), and the last notification they were sent.
    **Invite to App…** appears only for someone not in the app, and **Show Invitation…** while an
    invitation waits. When questions wait for someone in the app, **Remind** sends them a
    notification about what waits, at most once an hour, and the panel says when they have not
    opened the app since the questions were asked.
  - **Rooms** are cards: the room's state, who it is open to, when it closes, how many of this
    chat's questions are answered and how many the person has opened, and the questions
    themselves — a question's badge says when it was answered, declined or withdrawn, and its
    second line when the person first opened it.
  - Click a question to read its conversation and write a comment; the person sees it and the
    chat gets it as mail. When your comment, or the person's own message, answers the question in
    free text, the chat saves it as the answer: the question counts as answered and stops waiting,
    and its answer says whose words it is and that the agent saved it. **Close Room…** asks first
    and says what closing withdraws and who is told; its questions and answers stay.
- **Extending a link.** In **Settings ▸ Workrooms ▸ Answer in a browser**, choose **Extend Link…** beside a person,
  or use **Extend Workroom Link…** in the command palette. This adds seven days to the existing
  unused invitation, keeping the same URL. An expired unused link gets seven days from now.
  Used or replaced invitations cannot be extended. Room closing dates and signed-in browser
  sessions have their own lifetimes; extending an invitation does not change either. The public
  address must still be available, so use a reserved domain to keep links valid across restarts.
- **Answering.** The person sees only their own questions in rooms open to them, answers in the
  form, can change an answer, or decline. After saving, **Next question** goes straight to their
  next open one, so a long review is answer, next, answer. The page follows their language
  (Swedish or English) and they can switch it. It is made for a phone first.
- **A conversation per question.** Each question is a chat between the person and the agent that
  asked: they can write to it before or after answering — ask what something means, add a fact,
  reply to a follow-up — and the agent can write back or ask about their answer. The agent's
  messages are labelled as coming from an AI agent. A new message from the agent puts the question
  under **New messages** at the top of their inbox, with its first lines, until they open it. An
  open page picks up a new message or question by itself within seconds; if they are in the middle
  of typing, it shows a banner instead of reloading.
- **In the Threading app.** Instead of the web page, a person can answer in the Threading iPhone app,
  with notifications and a badge for what waits for them. In the chat's **Workroom** panel or in
  **Settings ▸ Workrooms**, choose **Invite to App…** beside the person: they scan the code with their phone's camera and Threading
  opens with their questions. Not in the same room? **Copy Link** and send it; tapped in Messages it
  opens the app (if it opens a web page instead, choose **Open in Threading** there; the browser
  cannot use up an app invitation). With Hosted Direct on, the invitation is theirs rather than one
  phone's: they sign in with Apple to accept it, any time within seven days, even while your Mac is
  asleep, and from then on every iPhone or iPad signed in to their Apple Account reaches their
  questions without another invitation — on another device, they open the same invitation or add
  your Mac under **Settings → Account** in the app. Threading never sees their name or email.
  Without Hosted Direct, an invitation works once, on one phone, within 24 hours. They never see
  your chats. Remote Access must be on. A badge beside each person, in Settings and in the chat's
  **Workroom** panel, says whether they joined the app, are invited, signed in or not joined yet;
  **Invite to App…** is offered only while it would help. **Sign Out…** ends their app access on every device, their
  sign-in and their browsers, and can invite them again in the same step; **Remove…** ends the person too. On your own paired iPhone, the
  **Linked Workroom** row at the top of the chats says how many questions wait for an answer and
  lists every question. **Waiting for an answer** comes first, grouped by the person each question
  waits on, with how many wait on them and their newest twenty; **Other questions** below holds the
  rest, newest first, and every row there says whom the question went to. Each person has their
  own colour, a quiet tint behind their initial, the same in every list and at the top of an opened
  question, where whom it went to stands as plainly as the chat that asked. You can read the
  conversation and **comment** — the person and the agent both see it — but you never answer for
  the person. A chat's own questions, whoever they went to, are under **Linked Workroom** in that
  chat's Workspace (the drawer from the right edge), laid out the same way, with the same reading
  and commenting.
- **What the person is told.** In the app, the person gets a notification when a room is opened to
  them or a question is asked (questions asked in a row arrive as one notification), when the agent
  or you write on one of their questions, when a question they have not answered is changed, when
  a question is withdrawn or a room is closed, and when you remind them or a room closes within a
  day while questions wait. Each kind can be turned off on their phone under **Settings ▸
  Notifications ▸ Linked Workroom**, also reachable from **⋯ ▸ Notifications…** in their inbox; a
  changed or withdrawn question and a closed room never make a sound. A phone that only answers
  workroom questions shows only these switches. The app and the web page tell the person that you
  see when they first open a question. If you try the app as a person on your own iPhone, your
  comments are not announced back to it, and nor is what you write to yourself as that person.
- **By chat, on the phone.** The person's questions are listed by the chat that asked them, each
  with its own mark, its name, the room it asked in and how many questions and messages wait;
  chats with nothing waiting come last. A chat opens to its questions under what its room is for,
  and a question shows its chat's mark and where it stands in the room, such as "Question 3 of 6".
  A chat's mark is chosen once, so one person's chats differ, and its agent can give it an emoji
  for its subject. How marks are drawn — **Seal**, **Monogram** or **Bauhaus** — is chosen per
  device: **Settings ▸ Workrooms ▸ Chat marks** on the Mac (where the chat's **Workroom** panel
  shows its mark beside its name) and **Settings ▸ Appearance ▸ Chat marks** on the iPhone.
- **Answering on the phone.** Above the keyboard, the arrows move between the form's fields and
  **Done** puts the keyboard away; Return in a one-line field goes to the next. If something is
  missing, the form says which field, marks it and takes you there. What you have chosen and typed
  stays with the question if you leave it — for another question, a notification or the app going
  away — until you send it. Press and hold a message to copy it, or a question in the inbox to
  open, copy or decline it, or swipe it left to decline; the **⋯** button on a question copies or
  declines it too. When the
  agent asks a follow-up after your answer, the question says **Follow-up** with a **Reply** button.
  Opening a question clears its notifications.
- **Writing to you instead of the agent.** Above the box under a question, the person chooses **The
  agent** or your name. A message to you is marked *To David* in the conversation, and you get a
  notification on your Mac (it opens the question in the chat's **Workroom** tab) and on your
  iPhone (it opens the question; on iPhone it comes under **Requests for my input**). Answer with a
  comment. When the person asks for you in their own words — to the agent, in a decline or in an
  answer — the agent can bring you in the same way. Turn it off with **People can write to you** in
  **Settings ▸ Workrooms**; then the person can write only to the agent.
- **Leaving a workroom on the phone.** **⋯ ▸ Leave Linked Workroom…** in the inbox, or the **⋯**
  beside it in **Settings ▸ Macs**, removes it from the phone and stops its notifications. If the
  Mac has signed you out, the inbox says the workroom has ended and offers to remove it. The Mac
  button lists your Macs first and each Linked Workroom beneath, with what is waiting in it.
- **Back to the agent.** Each answer, message or decline arrives as mail to the session that asked,
  the same way mail between sessions does, and wakes it if it is idle. The answer is information,
  never an approval or a permission.
- **No waiting in the terminal.** A chat that created or asked in an open workroom routes its
  questions through the workroom instead of stopping on them, unless you started that turn
  yourself — then it asks you directly: Claude's question prompt is refused
  with that instruction, and a turn that ends on a question is sent back once to ask it through
  the workroom and carry on. Choose yourself under **Questions for you go to** so questions only
  you can answer reach you the same way; you are added to every room you open. If a chat ends on a
  question twice in a row, the second one is left for you in the terminal.
- **Public address.** Only someone answering in a browser needs it; it is under **Answer in a
  browser** in **Settings ▸ Workrooms**. An open room is published through a tunnel: your own **ngrok** (set a
  reserved domain so links keep working after a restart), or a **Cloudflare Quick Tunnel**, which
  needs no account but gets a new address whenever Threading restarts. The tunnel provider
  terminates the connection and can read what passes through it. The tunnel runs only while a
  room is open and Threading is running on an awake Mac. **Close All Workrooms** closes every room
  and stops the tunnel at once.
- **Closing a room.** **Close Room…**, in **Settings ▸ Workrooms** or a chat's **Workroom** tab,
  asks first, then takes a room away from everyone at once and withdraws its unanswered questions,
  since nobody can answer them there. Each chat that asked one is told, and asks again if it still
  needs the answer; each person with a question in it gets a notification that the room closed.
  Answers stay. The count beside **Linked Workroom** on your iPhone counts only questions in rooms
  that are open.

## Markdown Editor

**File ▸ New Markdown Document** opens a separate themed window with editable source on the left
and a live native preview on the right. Drag the vertical divider to resize either side. The
preview uses the same Markdown rendering as native chats, set as a document: headings step down
in size by level and long lines keep a readable width. In the source, Markdown's own marks —
`#`, list bullets, `>`, fences, table pipes, `**` and backticks — are drawn in a quieter ink so
your words read first. The header shows a word count. A long document's preview is split into
pages; it follows the page you are typing on. **File ▸ Open Markdown Document…**
opens `.md`, `.markdown` or `.mc` files, and reopening a file raises its existing window.

Inside the editor, **⌘N** creates a document, **⌘O** opens one, **⌘S** saves, **⌘⇧S** saves as a
new file, and **⌘W** closes. The File menu shows these while an editor is in front; the main
window keeps its own shortcuts. The source header also has a Save button; Undo and Redo work
through the Edit menu. Closing or quitting with unsaved edits offers Save, Don't Save and
Cancel, and a quit that is part of logging out or restarting continues once you have answered.
Drafts stay in memory until saved.

Files must be UTF-8 text and at most 1 MB. The editor notices when something else changes the
file — an agent, git, another editor. A document you haven't edited updates to match (**⌘Z**
brings back what was there). If you have unsaved edits, a notice above the source offers
**Reload**; otherwise your text stays, and saving asks whether to **Replace** the file or **Save
As…** a new one. If the file is moved or deleted, the document stays open and saving writes it
back. A Markdown block larger than 32 KB pauses the preview while keeping the complete source
editable and saveable.

**Settings ▸ General ▸ Files** lets you explicitly make Threading the default application for `.md`
files or, separately, `.mc` files treated as Markdown. Both are opt-in; macOS may ask for
confirmation. To change the default later, use Finder's **Get Info ▸ Open With ▸ Change All**.

In Finder, select a Markdown file and press **Space** to read a rendered Quick Look preview.
The bundled Threading preview extension shows headings, lists, quotes, tables and code, using
your last saved Threading theme. It works while Threading is closed and uses System appearance
until a theme snapshot is available. Large documents show an excerpt notice. macOS controls
which Quick Look extension is enabled; this is independent of your default editor.

## Display Panel

A terminal can only draw text. The display panel is the way around that: a third pane on
the right that Claude or Codex can put content into while you keep working in the terminal.

Ask for something visual — "show me that screenshot", "chart the bundle sizes", "render that
as a table" — and the panel opens beside the terminal, taking about a third of the window the
first time and the width you last dragged it to after that. Drag its divider to resize it; drag
it all the way to the edge and the panel closes. It can also be opened and closed by hand with
the **panel toggle** at the top-right of the window, or **View ▸ Display Panel** — so its tabs
(the browser, Git Review, Overview) are reachable without an agent putting content there first.
If the panel has no tabs, opening it by hand shows Overview on Info immediately; that temporary
fallback is not saved unless you explicitly choose a panel surface. Both controls wait for a
session: the panel holds one conversation's tabs, so on a project's start
page, where no session is selected yet, the toggle and the menu item are unavailable.

**The toggle stays where you pressed it.** It sits at the right end of the session header while
the panel is shut; press it and the panel opens *underneath* it, so the same button — now filled,
beside the panel's **+** — is what shuts it again. There is only ever one of it. The ✕ on a tab
is a different thing: it closes that tab. Your tabs are kept when the panel closes, and the panel
stays closed if you switch to another chat and come back. It reopens when the agent displays
something new, or when you open a panel surface yourself.

The tabs are yours to arrange: drag one along the strip to reorder it, middle-click one to
close it, or use its secondary-click menu — **Close Tab**, **Close Other Tabs**,
**Close Tabs to the Right**, **Close All Tabs**, then **Move Left** / **Move Right**. The
order is the same one the agent sees, and it survives a relaunch. **⌘⇧[** and **⌘⇧]** step through the strip, and
**⌘1**–**⌘9** jump to a tab by its place in it. The same gestures and menu, with the same
commands, work on the shell drawer's tabs.

### Optional feature components

Device Logs, Devices, the network proxy and T3 Navigator download their native components
separately from the main app. Open **Settings ▸ Extensions** to install them. A feature whose
component is missing also shows an install action when you open it.

These downloads are signed and matched to your exact Threading version. After an app update,
components for features you have used download again in the background. If you are offline,
the feature keeps its place and shows its installation state until the download can finish.

### iOS Simulator in the panel

When an agent builds an iPhone app, it can adopt an already-installed Simulator device as an
**iOS Simulator** tab in this panel. The live screen, screenshots, taps, swipes, typing and button
presses address an exact device in that workspace. You can keep up to four Simulators together. Apple Simulator does not need to open as a
separate window: Threading reads the device framebuffer directly through its signed helper and
uses a slower screenshot preview if that live connection is unavailable.

Agents are told to prefer this route. They choose the device in the panel, build for the exact
destination Threading returns, install and launch the resulting app there, and inspect it in the
same place. With several devices, agents pass the exact device ID to each operation; they cannot
silently follow your selection. Input on an existing device asks for permission per exact device,
and an allowed grant is remembered across launches. An agent can instead create a new empty iOS
test device through `simulator_prepare` with `create_name`; control of that new device is enabled
automatically. It reuses the returned device ID afterwards. Starting an existing device does not
grant control, and devices created separately in a shell still ask.
Hiding the workspace pauses live capture and releases unwatched
connections, while an open presenter or recording keeps its own device live; returning reconnects. An agent can
keep using a tab in a session you are not looking at, which reconnects for as long as it needs to.
An agent's screenshot of a visible tab is read from the live picture, so it does not interrupt the
connection. Closing the tab releases Threading's lease. A device that was already running
is left running. If Threading itself started the device, it may stop it when the final lease is
deliberately released.

**Several devices.** Use **+** beside the device chooser to add another installed Simulator.
With one device, the chooser switches it, as before; with several, each device's name sits above
its screen and the chooser picks which one the shared toolbar and hardware controls act on. Click a
device's name (or its screen, which also performs the tap) to select it; the selected name wears a
plate. Point at a device and an **✕** appears at the top corner of its screen: click it to remove
that device. The **⌄** beside each device's name opens that device's actions, including the same
**Remove … from Workspace**, and so does the device's right-click menu. The shared header's **…**
contains touch settings and, when the pane is narrow, Layout. Removing a device selects its neighbour; close the tab
to remove the last one. Device order, selection and layout come back after relaunch.

**Android beside iOS.** The same workspace holds Android emulators and USB Android devices, so
one app can sit side by side on both platforms. When the Android SDK is installed (Android
Studio's default location, or `ANDROID_HOME`), **+** and the device chooser list your emulators and
connected devices under an **Android** heading. A device that has not allowed USB debugging is
listed but unavailable until you accept the prompt on it. Adopting an emulator that is already
running leaves it running. If it is not running, Threading starts it without a window and without
changing the emulator, and stops it again when the last lease is released. A USB device is never
restarted or shut down.

An Android device's buttons sit under its screen: **Back**, **Home**, **Overview**, **Power**,
volume and appearance, plus **Rotate Left** and **Rotate Right** on an emulator. With the device
focused, **⌘⌫** is Back, **⇧⌘H** Home, **⌘O** Overview, **⌘P** Power, **⌘↑ / ⌘↓** volume and
**⌘← / ⌘→** rotate an emulator. Emulators stream through the emulator's own control service, the
same one Android Studio uses, so touches are immediate. Connected devices and emulators started
without it use `adb`, which is slower to respond to input. Hover the status line to see which.
Controlling a connected device asks first and says it is a real device. Device Logs is not
available for Android yet. An agent can build with Gradle and install the resulting `.apk` on
the device you see. The tab is called **Android** when it holds only Android devices, and
**Simulators** when it holds both platforms. Where the device is an Android one, its controls say
"device" rather than "Simulator".

**Opening one platform beside the other.** The new-tab menu and the command palette have both
**iOS Simulator** and **Android Emulator**. With no Simulator tab yet, each opens one on a device
of its own platform: a booted device first (a running emulator or a connected phone), otherwise
the first available one, which Threading starts. With the tab already open, choosing the other
platform adds one of its devices beside the ones there, so **iOS Simulator** then **Android
Emulator** gives you both side by side. Choosing a platform the tab already holds just shows it.
If no other device of that platform is available, Threading says so instead.

**Scenarios.** A project can list the states its app's debug build can open — a screen with sample
data, a theme, each step of a flow — in `.threading/scenarios.json`. The **Scenarios** button
(beside **+**) opens them: groups as submenus, a screen's variants (dark, Swedish, empty…) in a
submenu of their own. Choosing one starts the installed app in that state on every device in the
tab that can show it, so an iPhone and an Android phone show the same state side by side. A
scenario with steps puts a band above the devices — “Step 2 of 4: Payment accepted” — with
**Back**, **Next** and **Play**: each step changes the running app in place, so you watch the
transition as it ships, and the stream keeps running so you can record it. **✕** closes the
scenario and leaves the app as it is. Without a file, the button opens **Scenario Help**, which
explains the format, can create the file from an example, and has **Copy Agent Prompt** to ask an
agent in the project to add scenarios to the app. The command palette has **Simulator Scenarios…**,
**Next Scenario Step**, **Previous Scenario Step** and **Play or Pause Scenario**; assign shortcuts
in Keyboard Settings. Agents open and step the same scenarios with `simulator_scenario`, and you see
the band follow along.

**On your iPhone.** Your paired iPhone shows the chat's Simulators too: open the chat's
**Workspace** and choose **Simulator**. With several devices you pick one first. The device fills
the phone's screen, live; hold two fingers on it for the controls (device, what you may do,
**Close**). Watching needs nothing on the Mac. Tapping, swiping and typing through the device's own
keyboard need **Allow Control from iPhone**, in the device's **⌄** and right-click menus or the
command palette (**Allow or Stop iPhone Control of Simulator**). Allowing it asks for the Mac's own
control permission for that device if it was not given yet, and it is remembered for that exact
device until you turn it off. Without it the phone shows **View only**, and a tap brings up the
controls instead of reaching the device. While a phone watches, the device's status line says
**Shown on iPhone**; while its finger is down it says **iPhone is touching**, and the touch shows as a
mark when Show Touches is on. The device has one finger: a click on the Mac, another phone, or an
agent cannot lift a finger someone is holding — the agent is told to try again. A phone paired as
view-only always only watches. Pictures pause while the Mac installs or opens an app and resume by
themselves; a still screen sends nothing. An up-to-date iPhone app receives the screen as video,
up to 30 frames a second, so scrolling and animations stay smooth; an older app gets still pictures
at up to 15 a second.

**Layouts.** **Auto** considers the available pane space and each device's current screen shape:
portrait phones normally sit side by side, landscape phones normally stack above and below.
Choose **Row**, **Column** or **Grid** to hold an arrangement, or **Focus** to show the selected
device at full pane size; the device chooser switches between members in Focus. The layout chooser
appears beside **+** once there are two devices, and moves into the **…** menu (**Layout**) when the
pane is narrow. Manual layouts stay selected through resizing and rotation. These actions are also
available in the command palette and can receive shortcuts in Keyboard Settings. Threading admits at most four live device
connections across all sessions, recordings and presenter windows; unavailable capacity is
reported in the affected device rather than opening Apple Simulator automatically.

You can use the screen directly too: click for a tap, drag for a swipe, then type while the screen
has keyboard focus. While it does, Apple Simulator's own shortcuts work here: **⇧⌘H** Home,
**⌘L** Lock, **⇧⌘B** Side Button, **⌘↑ / ⌘↓** volume and **⇧⌘A** Toggle Appearance — each
button's tooltip shows its chord. They belong to the device only while it has focus, so ⇧⌘B still
opens the Browser from anywhere else. Rotate, Shake, Siri and the App Switcher are not available
yet.

The status line stays quiet when all is well: just the iOS version, in plain text. It adds a word
only when something needs you — the permission hint, "Connecting…", or a red **Disconnected** when
the live connection is gone. Hover it to see which transport is carrying the picture.

A click on a visible fallback frame asks to reconnect and preserves the intended tap, but Threading
does not send it until the direct device connection and permission are
both in place. **Enable Simulator Control** in the **…** menu enables control without spending a tap. If you
previously chose not to allow control, choose the control option explicitly to ask again;
repeated screen clicks do not keep presenting the permission sheet.

**The shared toolbar:** the camera saves a screenshot, the record button records a video,
and the log-list button opens this Simulator's Device Logs in the bottom pane.
The **…** menu offers touches, annotations, element inspection, the presenter window,
device control and Refresh. The device's appearance
toggle sits with the hardware buttons under the screen. Hardware buttons wrap into rows when
the pane is narrow.

**Right-click the device** (or Control-click) for everything the pane can do to it: copy, save or
save-as a screenshot, start or stop a recording, add a note exactly where you clicked, send, copy or
clear notes, show touches and change their style, inspect elements, and open the presenter window.
Right-click a note's pin to edit or delete that one note. Keyboard users reach the same menu with
VoiceOver's Show Menu on the screen.

Hold **Control** to change the camera button to **Copy Screenshot**, then click to copy the
device image to the clipboard. Release Control to return to saving a screenshot, which lands in
Pictures ▸ Threading and is revealed in Finder. Right-click the camera for Copy, Save and Save As….

**Recording.** Press the record button to record what the pane shows — touches included when they
are drawn. While a recording runs you cannot miss it: a red **REC 1:07** badge sits over the device,
the screen wears a red ring, the status line reads **Recording** with the time, and the record button
becomes a stop button. Click the badge or the button to stop; the movie lands in Movies ▸ Threading
and is revealed in Finder. Right-click the record button for **Record High-Quality Video**, which
captures full resolution from Simulator itself but without touch marks. A recording keeps the
device's live picture flowing even if you select another member or switch to another session.
Removing the recorded device or closing the tab finishes the movie rather than leaving it unplayable.

**Touches.** **Show Touches** in the **…** menu draws your taps and swipes — and the agent's — over
the device. The choice is remembered, so touches stay on for the next session you present. Use
**Touch Style** in that menu or the screen's menu to pick a colour, a size, and whether swipes leave a
trail. The same style is drawn in the pane, in the presenter window and in recordings, and marks are
sized relative to the screen, so a finger in the saved movie is the size it was on screen.

**Presenter window, for Meet, Zoom and screen recordings.** **Open Presenter Window** in the **…** menu opens the device alone
in a window of its own, sized to the device and titled with its name (for example "Threading:
iPhone 17 Pro"), so it is the obvious choice in a share picker. It mirrors the pane: touches show there
when they are on, and you can click, drag, scroll and type on it as on the pane, including the
Simulator shortcuts. It keeps a live picture even when you switch to another session. Right-click
it for capture, recording, touch style, **Keep on Top**, and **Close Presenter Window**; ⌘W closes it
too. Closing the Simulator tab closes it.

**Notes.** **Option-click** the device to add a note without switching modes, or right-click and
choose **Add Note Here**. Save or cancel the note and continue interacting with the device. To place
several notes, choose **Annotate Device** in the **…** menu: a band under the toolbar says that clicks now pin notes,
that pointing at a pin and pressing **Delete** removes it, and offers **Clear All** once there are
notes; its ✕ ends annotation mode. Press **Escape** to cancel an open editor, then again to leave
annotation mode. **Send Notes** in the menu
counts the notes still waiting to be sent. **Enable Simulator Annotations** and **Disable
Simulator Annotations** are available in the command palette and View menu; assign shortcuts in
**Settings → Keyboard**. The screen's keyboard/accessibility press places a centered pin while
annotation mode is enabled. Use the **…** menu to send, copy the annotated screenshot
or clear all notes. **Send** (or **⌘Return** in the pane) sends the pending notes. Delivered pins
disappear once the message is sent or queued; failed sends and notes added or edited during
delivery stay pending.

**Start or Stop Simulator Recording**, **Show or Hide Simulator Touches** and **Open or Close
Simulator Presenter Window** are commands too — in the command palette and the View menu, with no
default shortcut; assign one in **Settings → Keyboard**.

**The last 30 seconds.** For the bug that just happened: turn on **Keep the Last 30 Seconds** in
the device's **⌄** or right-click menu, and Threading keeps the device's last half minute in memory,
for as long as it stays on. The status line says **Keeping the last 30 seconds**, and the device keeps
being captured while you look at another tab. When something goes wrong, choose **Send Last 30
Seconds**: the moments before it become a movie in the chat, beside its input, ready to send with
what you write, and the agent opens it by its path with `video_frames`. Nothing is written to disk
before you send, and turning it off or closing the tab forgets what was kept. Up to four devices
keep theirs at once. The same two rows are on a physical iPhone's menu, and both are commands —
**Keep the Last 30 Seconds** and **Send Last 30 Seconds** — in the command palette and the View
menu, acting on the device you are looking at; assign a shortcut in **Settings → Keyboard** to send
without reaching for the mouse.

The device chip switches between available iPhones without creating another kind of window. A
helper or Xcode compatibility failure stays in the tab, with a reason and retry; Threading never
silently responds by launching Apple Simulator. A live connection that stops delivering frames is
treated the same way: a visible tab that goes a few seconds without a new picture shows why, drops
to the screenshot preview and offers retry, rather than keeping a stale frame under a live label.
The public screenshot fallback is view-only, so actual device input waits until the direct
connection has recovered.
Agent input and element inspection attempt one recovery on the same device before acting;
`simulator_prepare` can also reconnect it. A failed connection does not erase its permission,
and an action already sent is not automatically repeated.
If a device cannot start or becomes unavailable, its picture is replaced by a recovery panel.
**Retry** checks the same device again; **Choose Simulator** refreshes Xcode's available devices
and lets you choose a replacement, including in a workspace with several devices. Choosing a
device already in that workspace selects its existing tile. Hover the recovery message or status
for CoreSimulator's technical detail. Threading keeps the unavailable device's place until you
choose a replacement or remove it from the workspace.

**More tabs than fit scroll rather than shrink**, and the strip only answers what is meant for
it. Swipe sideways over the tabs to move along them; a mouse wheel does the same, since sideways
is the only direction the strip has. Swipe *down* over the tabs and the pane behind them scrolls,
as it would anywhere else. The strip does not catch a gesture it has nothing to do with.

**Charts are drawn by Threading, not by the agent.** Ask any agent to compare something —
"chart the cold-start numbers before and after", "rank the slowest tests", "break the turn cost
down by part" — and it sends the values; the app draws them in your theme, with its own scale,
axes, legend and VoiceOver summary. That is why an agent's chart matches the Usage dashboard
instead of looking like whatever the model last saw on the web, and why reopening one in a
different theme redraws it correctly rather than restoring old colours. Comparisons and
breakdowns come as bars, rankings as horizontal bars with the names down the side, and
progressions as a line. Hover any bar for its exact value — or, when a ranking's names are longer
than the space beside it (paths, test names), **hover the truncated name itself** and the chart
states the whole entry and its value.

**Taking a chart with you.** Under every chart in the panel are two buttons. The first copies the
chart **as a picture** — exactly what you are looking at, in your theme, at the width you dragged
the panel to — for pasting into a message or a document. The second copies **the numbers behind
it** as a table for a spreadsheet. Each button wears a checkmark for a moment to say the
pasteboard took it.

**A chart takes the room its own shape needs.** A ranking is a row per entry, so in a tall panel
it sits at the top with ground below it rather than stretching eight entries into eight bands of
mostly gap — and a long ranking is shown at full length in the panel even though the same chart is
capped inline, where an over-tall row would be something to scroll past. Charts that put the value
on the vertical axis — columns, lines, areas — use the whole panel, because there the extra
height is more resolution rather than more gap — up to the point where a plot dragged narrow would
stand more than twice as tall as it is wide, past which the chart hands the height back rather
than drawing threads with no room for the names underneath. Nothing about a chart decides how
narrow the panel may be dragged: a long title ends in an ellipsis and states itself in full on the
pointer.

In a natively rendered conversation the chart also appears **inline, where the agent produced
it**, and stays visible when the rest of that turn's work folds away — the picture is part of the
answer. Terminal sessions get it in the panel, which is where it persists across relaunches.

**Opening a picture properly.** Click an image in the panel, or focus it and press **Space**, to
open Threading's media inspector inside the same window. It starts fitted; pinch or press
**⌘+**/**⌘−** to zoom, drag to pan, and double-click or press **Z** to switch between Fit and
100%. Arrow keys or a horizontal swipe move through a collection and the thumbnail rail jumps
directly to an item. **Space** or **Escape** closes and returns focus to the image you came from.
The inspector's **⋯** offers copying, Finder, the default app, and **Open in System Quick Look**
as the last-resort system viewer. The panel's own **⋯** advertises the same routes.

**Marking up a picture.** The inspector's pin button turns on annotation: click anywhere on the
image to drop a numbered mark, and a field for it appears in a column beside the picture. Click a
mark to put the caret in its field; put the caret in a field and its mark lights up, so "which one
is this?" is answered by looking rather than counting. Marks survive zoom and pan because they
belong to the picture rather than to the view. Remove one with the **✕** beside its field. Several
saved notes open at the top of the column immediately; you do not need to move to another image
and back to make them line up.

Edits are saved to the session as you make them. Closing the inspector only closes it; reopen the
image to continue editing. Press **Add to chat** when the revision is ready: chat receives a copy
of the image with the numbers drawn into it, plus the numbered notes, each carrying its point in
the image's own pixels. Later changes show **Update chat** instead of silently replacing something
already sent.

**The panel gives way to the window.** Showing an image opens the panel, and an open panel used
to put a floor under how narrow the window could be made. It no longer does: drag the window's
edge in and the panel is squeezed with everything else. Its own width is still yours — drag the
divider to set it, and it opens there next time.

Drag a tab out of its row to dock it elsewhere in the workspace. A shaded preview shows the
space it will occupy and glides as you move between places. The outermost edge creates a row or
column across the whole workspace; move slightly inward over the conversation or right-hand
panel to split only that side. The preview names what the drop does and where: **Split Below ·
Whole workspace**, **Split Right · Side panel**, **Move Here · This pane**. The project/chat
list stays outside this area.

Each docked pane has its own tab row and draggable dividers. Drop near any edge of a pane to
divide it again, or over the middle of a pane to add the tab to it. A tab row always takes the
tab at the slot you point at — the side panel's, the shell drawer's or a docked pane's — so
pausing to aim never turns a drop into a split. Press Escape to cancel. The tab's
secondary-click menu also provides **Split Left**, **Split Right**, **Split Above**, and **Split
Below** under a heading that names what they divide: the tab's own pane when it shares that pane
with other tabs, otherwise the whole workspace. The same four are in **View ▸ Split Tab** and
the command palette, acting on the active tab, and can be given shortcuts in Settings.

For example, keep Simulator in the right-hand panel, drag Bluetooth to the workspace's bottom
edge, then drag Device Logs to the right half of the new bottom pane. Both logs remain visible
beneath the conversation and Simulator. Moving a live tab preserves its controller, page or
capture history. The layout and tab groups are saved per chat; closing the last tab in a docked
pane removes that split. When the side panel's last tab closes or moves away while panes are
docked beneath or beside it, the nearest of those panes moves up into the side panel instead of
leaving an empty half. Up to eight additional docked groups can be open in one workspace.
Shell, browser and Device Logs tabs can also move to the existing shell drawer using the tab menu.

**A tab in a window of its own.** Drag a panel tab out past the edge of the main window, or
choose **Open in New Window** from its secondary-click menu, and it gets a window of its own:
put your app's browser or Simulator on a second display at full size, or take it fullscreen,
while the conversation stays in the main window and the agent keeps working with it. Browsers,
the Simulator, a paired iPhone, Review, Execution audit, file comparisons, documents and charts,
Attachments, Overview, Device Logs and other plugin panes, and extension panels can all move. A
window shows the same tab row and **+** menu as the side panel, offering what can live there.
Terminals, private browsers, Push Test, Web Extensions, Chats, Sharing and Subagents stay in the
main window.

The window belongs to its chat and stays on screen when you select another one. Drag more tabs
into its row, drag them back, or choose **Move to Main Window**. The side panel keeps a chip
naming the window: click it to bring the window forward, or choose **Bring Back to Panel** from
its menu to return every tab. While the window is in front, **⌘W**, **⇧⌘[**, **⇧⌘]**, **⌘1**–**⌘9**,
Find and the Simulator commands act on it. Closing the window closes its tabs, so a Simulator
there lets go of its device. Windows come back at launch where you left them, fullscreen
included.

### Physical iPhone in the panel

Choose **+ → iPhone Device** to keep a paired physical iPhone beside the current conversation.
Plugging in a phone that trusts this Mac is quicker: an **iPhone** button appears in the pane
header, beside **Open in**, a few seconds later. Press it to open the phone in the panel. While the
phone is on screen the button is filled, and pressing it offers the screen's menu (screenshots,
recording, touches, presenter window), the phones to switch between when more than one is plugged
in, and **Close iPhone**. Unplugging the phone removes the button unless the phone is still on
screen. Right-click the button for the same choices and **Show iPhone Button When Plugged In**.
Turn that off if the phone is often plugged in only to charge: the button then appears only while
a phone is on screen, and **View ▸ Show iPhone Button When Plugged In** turns it back on.
Connected with a cable, the phone appears as **Live video**, about 60 frames per second at its
own resolution, the same picture QuickTime records. It needs no iPhone Tooling. Over Wi-Fi, or
when Threading cannot be certain which phone is streaming, it shows a screenshot preview instead.
The status line says **Preview fallback** and why. Capture stops when the tab is hidden unless a
recording or presenter window is still using it. Pairing, trusting this Mac or detecting developer
services does not grant control.

The first live picture asks for **Camera** access, because macOS treats a phone's screen as a
video device; if you decline, the pane stays on screenshots. Live video needs exactly one iPhone
on USB, unlocked and trusting this Mac. Right after another app (or a previous Threading) stopped
capturing it, a phone can take a minute to offer live video again. The pane shows **Waiting for
live video** and switches by itself. While it streams, the phone shows a clean status bar (9:41,
full signal and battery), as it does in QuickTime.

**On your paired iPhone.** Your own paired iPhone can watch this phone from the chat's
**Workspace**: the row says **iPhone**, or **Devices** when the chat also shows Simulators, and
opens the phone full screen, live. It is view only, and nothing on the Mac changes that. Watching
keeps the picture coming even while the tab is hidden, and the status line says **Shown on paired
iPhone**. Choosing another phone or closing the tab ends the view on your iPhone.

**Show this iPhone without a cable.** Your paired iPhone can also send its own screen to a chat.
On the phone, open the chat's **Workspace** and choose **Show This iPhone**. The first time, the
phone says that everything on its screen is sent to your Mac, notifications included. Then iOS's
own **Start Broadcast** sheet opens with Threading chosen, and after its countdown the chat's iPhone
tab on the Mac shows the phone live over Wi-Fi; the status line says **Live broadcast**, and the tab
opens if the chat has none. Whatever is on the phone's screen is sent, in every app, until you stop
it on the phone: tap the red indicator at the top of the screen, or use Control Center. It is view
only, and when the phone is also plugged in, the cable's picture wins. The Mac needs to have seen
the phone through Xcode once (plug it in), and the phone needs to be on the Mac's network; when
something stands in the way, iOS ends the broadcast with a sentence saying what to do. The row is
there only when both the Mac and the phone's app can do this.

The toolbar offers the same capture and presentation controls as the Simulator:

- **Camera** saves the displayed frame to **Pictures → Threading** and reveals it in Finder.
  Right-click the camera or the device to **Copy Screenshot** instead.
- **Record** saves a silent movie to **Movies → Threading**. The red **REC** badge and screen border
  show recording is active; press Record or the badge to stop. Movies include touch marks for input
  sent through Threading, and their frame rate follows the preview connection. Switching tabs keeps
  recording; closing the tab, switching phones, rotating the phone or losing capture finishes it.
- **Show Touches** draws Threading's taps and swipes. Right-click it for color, size and swipe-trail
  choices, shared with the Simulator. Touches made directly on the phone are not reported.
- **Presenter Window** shows the phone alone for screen sharing, with **Keep on Top** in its context
  menu. It continues previewing after you switch tabs. Input still requires the phone pane to be
  visible and its exact-device control grant to be active.
- **Keep the Last 30 Seconds** and **Send Last 30 Seconds**, after Record, work as they do for a
  Simulator: the phone's last half minute, kept in memory while on, sent to the chat as a movie.
- **Let the Agent See This Screen**, after those, lets this chat's agent look at the phone with its
  `screen_view` tool, so "look at what happens when I tap here" works on your own phone. It is your
  phone, notifications included, so the agent sees nothing of it until you choose this; it never
  asks you with a prompt, it can only tell you it would need it. The status line says **The agent
  can see this screen** while it is on. Turning it off, closing the tab or switching to another
  phone ends it, and seeing never lets the agent touch the phone. While the phone's last 30
  seconds are kept, the agent can also look back over them as a sheet of pictures. A Simulator or
  an Android device in the panel is the agent's to look at already. The row is a command too, in
  the command palette and the View menu.

Right-click the device for these actions. Screenshot, recording, touch-overlay and presenter
commands are also in the command palette and can receive shortcuts in Keyboard Settings. Physical
iPhones do not currently offer the Simulator's element inspector, note annotations or hardware buttons.

When the phone supports it, press the pointer button and approve **Allow Control** for that exact
iPhone. You can then click the preview to tap, drag across it to swipe, and type with the Mac
keyboard after clicking a text field on the phone. The first keyboard slice supports standard US
text plus Return, Tab and Delete; Command and Control shortcuts stay on the Mac. The grant is temporary:
hiding or closing the tab, switching phones or ending the session revokes it. A denial is not
asked again on every screen click; press the crossed-out pointer button to retry explicitly. This
control version does not send Home, Lock or volume-button presses, and agents cannot use your
visible-pane grant to operate the phone.

Without a cable, modern iPhones keep their preview connection open rather than launching a
command for every frame. That preview requests at most ten frames per second but remains limited by
full-resolution screenshot capture (about six frames per second on the measured iPhone), not
full-motion video; initial connection setup can still take several seconds. Control has its own persistent connection, and the pane
waits for it before accepting input. Drags follow pointer movement instead of replaying after
release. A disconnect or rotating the phone revokes control; approve it again after the
preview recovers.

The second status line explains what Threading found. **Media streaming unavailable** means the
developer service reports no usable media features; because its media session authenticates
touch, input cannot work in that state either. **Touch surface unavailable** means the phone did
not report its main touchscreen. If the check fails after an iOS upgrade, the pointer button becomes
**Prepare iPhone Control**. Pressing it can download and install the matching developer image—for
iOS 27, its Cryptex1 DDI—then Threading checks again. Connect and unlock that exact iPhone over USB
for this one-time preparation. Afterward, an already-prepared phone can still be controlled over
Wi-Fi.

Use the log-list button in the iPhone toolbar to keep the preview on the right and open this exact
phone's **Device logs** in the bottom pane. Threading reuses the session's existing logs tab rather
than starting a second reader.

The deeper compatibility check requires external `pymobiledevice3` 11.13.1 or newer. Threading
does not bundle it in the app. When tooling is missing, the pane offers **Install iPhone Tooling**;
an older tool offers **Update iPhone Tooling**. Pressing it downloads a managed copy from PyPI
(about 200 MB) right there, and the pane shows the progress or, if it fails, why, with **Try
Again**. **Settings → Advanced → iPhone Tooling** shows the same installation, with **Install
Latest** or **Update** later. Threading installs it in its own data folder and keeps the working
version active if an update fails. After installation, a visible pane retries automatically; a
hidden pane retries when you return. No restart is needed; enabling control still requires your
approval.

The managed copy runs on Xcode's Python. When an Xcode update removes or renames the Xcode it was
installed with, Threading points it at the new Xcode's Python by itself, with no download, as long
as that Python is the same version. Only when it is not does the pane offer the install button
again.
Its device-image and pairing cache also stays in Threading's own data
folder, so a stale `~/.pymobiledevice3` from a manual installation cannot break the managed copy.
When the tool is absent or older, the pane says the control check is unavailable; older phones can
continue the screenshot preview, while iOS 27 also needs the managed tool for its DVT screenshot.

### Live logs from a physical iPhone

Choose **+ → Device logs**, select the paired iPhone, then choose **System log (USB)** (or Wi-Fi),
or press the log-list button on a live Simulator or iPhone pane to open the same logs tab below and
preselect that device.
Use **Settings → Advanced → iPhone Tooling → Install Latest** if a recent external
`pymobiledevice3` is not already available, then rescan the Device Logs sources. With version
11.13.1 or newer, Threading reads the phone's unified log live through macOS's native device
tunnel. Rows include process, severity, message, and the real `subsystem / category` label, so the
existing filter, level chooser, folds and recorded-history tools work on physical-device logs too.
Private unified-log values remain `<private>`.

The level chooser decides what is read, not only what is shown. At **Info and above** (the default)
the phone or Simulator is asked not to send Debug rows at all, which is most of what a phone produces,
so the pane, its recorded history and the reader stay much lighter. Choose **All levels** to read
Debug too; the reader restarts at the new level and keeps the rows already on screen. Debug rows from
before that choice were never read, so the recorded history does not contain them.

To watch one app, select its installed app in the source menu, or select its exact executable name in
**All processes** (for example, **Ananke**). An app's **System** route observes its unified logs
without relaunching it; **Console** can relaunch the app and may merge stdout and stderr;
**App log** reads its saved log file. A system stream does not automatically contain ordinary
`print()` output. The source's availability and capture status say what it can currently supply.
An app can be listed before it emits a line; the process menu also includes processes observed
in received rows. When available, rows retain the PID, bundle, subsystem, category and original
line separately. Missing metadata stays missing.

Device, app/process, text, literal/regular-expression mode, level, subsystem and category choices
form one shared panel filter. **Matches only** is the default: unrelated rows and fold markers
are hidden. Choose **Show context** to include neighbouring rows and expandable folds within the
selected app/process scope. Follow keeps the newest matching rows in view; pausing capture and
stopping follow are separate choices. A source change can replace the live buffer, and the panel
reports retained rows and dropped history rather than implying a complete recording.

Literal text matches message, process, subsystem or category with ASCII letter case ignored;
non-ASCII bytes compare exactly. Regular expressions use ICU case-insensitive matching. To keep
the live stream responsive, regex examines only the first 4,096 characters of each field and
stops cooperatively after 2 milliseconds per field, so later or expensive matches can be missed.
The panel's regex projection also has a cooperative 250 millisecond aggregate budget. The
returned state marks incomplete projections with `projection_limited`; contextual reads mark
them with `output_truncated` too. Patterns are limited to 512 UTF-8 bytes. Different filter fields combine with AND; selected
levels combine with OR. Reads include the context rows and expanded folds currently shown when
**Show context** is active, with the scope stated in the returned panel state.

Agents use that same panel through `device_logs`, with actions `state`, `configure`, `read`,
`wait` and `reveal`. This tool opens the panel and works even when the agent cannot discover tools
from a newly loaded plugin. Agents are instructed to configure the visible panel whenever they
choose or change a log filter, explain their selection, and highlight the rows they cite.
Ordinary inspection needs no log-tap setup. The older `plugin__devicelogs__` tools remain available.
An agent can select the exact device and app,
set a filter once, read structured matching entries, wait for new matches, then highlight the
exact rows it cites. The visible controls move with agent changes. Your manual edits are
immediately authoritative; an agent using an old revision gets a refusal instead of overwriting
them. Reads and waits leave the scroll position alone; reveal deliberately selects and scrolls
to stable row identities. The actions default to **Device Logs**, even if the separate Bluetooth
tab was last selected; `stream: "bluetooth"` explicitly targets Bluetooth instead. An agent can request **Rescan** through `state` with `refresh: true` after
connecting a device or installing/restarting an app, then inspect catalog freshness while discovery
finishes. See the [tool contract](docs/device-log-tools.md) for arguments and examples.

`device_log_prepare` reveals the pane and can prepare a stdout/stderr tap. It explains the selected
route's limitations; opening the pane alone does not prove that capture is connected. Preparing
the tap builds a library, so you must apply its build/launch setting and rebuild/reinstall or
relaunch the app before future output appears. Existing apps do not acquire a new tap merely by
calling prepare. Current taps label stdout and stderr separately; older taps can provide merged
console output. Linking the tap into a device app requires your consent.

Threading does not bundle `pymobiledevice3`; installation is an explicit download into Threading's
data folder and updates occur only when you press **Update**. If it is absent, too old, or the
native route is not supported by that phone, the same System log source falls back automatically
to `idevicesyslog`. That fallback remains live but has only the flattened metadata its relay
supplies. Hiding the pane stops either reader; showing it resumes the selected source without
clearing the rows already on screen.

**+ → Device logs** opens one **Device Logs** tab; **+ → Bluetooth logs** opens a separate
**Bluetooth** tab beside it. Each command opens only its own tab and brings it forward if it is
already open, in either order. Device Logs keeps the system/app source selector; Bluetooth lists paired iPhones and their USB or Wi-Fi capture source.
A running Bluetooth capture keeps recording while the tab is hidden — while you switch to another
session or panel tab during a firmware update or a pairing, for example — and the packets that
arrived meanwhile are there when you come back. It stops when you close the Bluetooth tab or the
session. The system log, by contrast, stops while hidden.
Dock the two tabs side by side to watch both streams. Switching or moving tabs keeps each reader,
filter, scroll position and history; the system log reader stops when neither log tab is visible.
Bluetooth capture is created only when you first open its tab. Each tab has its own device
selection, and Bluetooth initially follows the regular tab's phone when available.

For Bluetooth protocol traffic, choose **+ → Bluetooth logs** and select the iPhone.
Install `libimobiledevice` on the Mac (`brew install libimobiledevice`), then Rescan.
The iPhone needs Apple's current **Bluetooth logging profile**, available under
[Bluetooth for iOS/iPadOS](https://developer.apple.com/bug-reporting/profiles-and-logs/?name=bluetooth).
In the Bluetooth source, choose **Set Up… → Install from Apple…**. Sign in on Apple's page
inside Threading; the profile downloads internally and is sent to the selected, trusted and
unlocked iPhone. Complete installation in **Settings → General → VPN & Device Management**,
restart the iPhone, then press **Rescan** and generate Bluetooth activity. Sending the profile
requires **iPhone Tooling** from Threading's **Settings → Advanced**, or a local `pymobiledevice3`.
The primary **Send certificate to this iPhone** button lets you choose Apple's downloaded
Bluetooth logging `.mobileconfig` file and sends it directly to the selected iPhone, which shows
its installation prompt. Apple sign-in opens in a separate, larger dialog so it remains usable
even when the logs pane is short. Additional Apple sign-in windows stay inside that dialog and
return to the previous page when they close. On macOS 14 and later, its dedicated website storage
remembers Apple sign-in across app restarts; on macOS 13, it remembers sign-in until Threading quits.
Apple may still ask you to sign in again. **Forget Sign-In** in that dialog clears the remembered
Apple session and reloads the sign-in page. This storage is separate from the agent-controlled
Browser. Download errors explain network failures, Apple HTTP responses or unexpected files
without displaying sign-in URLs or account details. Closing setup,
hiding the pane or choosing another phone cancels a pending download. Once a transfer to the phone
has started, it finishes for that phone. Threading removes its temporary profile copies afterward.
PacketLogger itself is not required. Follow Apple's profile instructions for expiry and removal.

The stream shows HCI commands and events, connection handles, complete ATT reads/writes and
notifications, plus raw hex previews (up to 256 bytes per packet). Fragmented L2CAP frames are
reassembled per connection: the start and middle fragments show their progress, and the fragment
that completes the frame shows the whole ATT message. Capture covers the phone's Bluetooth controller traffic; packets
do not carry an app process, so the process selector is hidden. Packet payloads can include private
data and are saved in the same local history as other Device Logs. A quiet stream shows setup
guidance; it does not prove the logging profile is active.

#### App packet definitions

ATT tells you *which* characteristic was written, read or notified; what its bytes mean is your
app's own protocol. Describe it in **`.threading/bluetooth.yaml`** at the root of the session's
checkout (`.yml` also works), and every matching row is decoded: its subsystem becomes **App** and
the message reads, for example,
`RX Pulse 4F2A → iPhone · Messages notify · LOCATION #412 {lat=59.3293° …}`, with the hex preview
showing the characteristic's value. The first part names the device and the direction: Threading
uses the GATT Device Name read on that connection, else the name the device advertised before it
connected, else your file's service `name:`, else the device's address. The second is your
characteristic's `name:` and what happened to it (write, notify, indicate or read).

The **?** beside **Set Up…** explains the format, shows where Threading looks for this project's
file and whether it loaded, and offers **Create File** (writes a working example, then opens it),
**Copy Example**, and **Copy Agent Prompt**, which asks a coding agent in this project to write the
file from the app's BLE code. The Bluetooth footer always names the file and its state, including
the line number of the first mistake. Saved changes apply to the next packet without a Rescan.

Messages are drawn with their structure coloured: direction, `key=` names, numbers, strings
and enum names stand out, and the raw byte count and hex preview are dimmed. A `highlight:` map
in the file colours your own words, for example `LOCATION: green`; see the format reference.

The Bluetooth filter bar's first menu chooses which packets to show: **All packets**, **App packets
only** (everything your definitions decoded), or **Fully decoded only**, which also leaves out
packets whose bytes did not fit their definition. Those end in a `⚠` saying what was missing or
left over. It is a view filter: everything is still recorded and searchable,
and **All packets** brings the rest back. If nothing shows, the footer says whether no definitions are
loaded or none of their characteristics has matched yet.

Characteristics are matched by UUID. Threading learns which handle is which from the GATT discovery
seen in a capture and **remembers each device's table**, so a later capture that starts after the
app connected — iOS rarely rediscovers bonded devices — still decodes. Without a connection event
it uses the remembered table the traffic fits (marked `assumed` when several do) and leaves a
connection raw when none fits. Service Changed and a new Database Hash invalidate a table; a new
firmware marks it stale. Rows named from memory end in `(remembered)`, the footer says which table
is in use, and **Forget Remembered Tables** in the **?** panel clears them. A `handle:` pin is only
needed for a device whose discovery was never captured, and the footer names a pin that disagrees
with the device's table. The accessory and the iPhone each
have their own attribute handles, so a handle pin means the accessory's unless the characteristic
says `server: phone`. Long reads and long writes are joined before decoding, and `type: msgpack`
renders MessagePack values. A msgpack field can `match:` patterns such as `{ $cmd: $value }` and
print a summary like `datetime {year=2026 …}`. When a device publishes its own command table, an
enum's `learn:` block picks the names up from the traffic and Threading remembers them per device
for later captures, so a capture after pairing still reads by name. The footer shows what was
learned; learned names are kept per firmware build, so a device on a new build reads raw until it
teaches its tables again. Enum names are drawn in a colour derived from the name, so a command looks
the same in every row.

The file can also describe what spans packets:

- **Transactions** pair a request with its answer. The answer's row ends in `↩` naming the request
  and how long it took, and a request that never got one becomes a warning row
  (`no response within 30 s to read map_buildinfo`).
- **Streams** join a log channel the device sends in pieces into one row per line, at the line's own
  level. They also follow a file or firmware transfer with progress rows and a final CRC verdict.
- **Levels** on enum entries say which values are errors: `22: { name: BATTERY_OK, level: info }`.
- **Built-in profiles** (`include: [gatt, ancs, nordic-dfu, nordic-legacy-dfu]`) decode the
  standard services without describing them.
- **`logs:` rules** link the app's own log lines to the packets they describe. With both tabs shown,
  selecting such a line in **Device Logs** selects its packet in **Bluetooth**, and the reverse.

Firmware updates are followed as **timelines**. With `include: [nordic-dfu]` (or
`nordic-legacy-dfu`, or `procedures:` of your own), each try becomes one story:
- The device rebooting into its bootloader one address up is recognised as the same device, and
  its rows read `Kronaby (bootloader)`.
- Every step, link event, error, transfer progress and checksum check is collected in order.
- A row says how the try ended and why: completed with the firmware before and after, failed with
  the device's answer, or abandoned where it stopped. The image checks compare what the device
  says it received with what was sent, which catches packets lost on the way.

**Timelines** beside the **?** lists every try, newest first, kept across captures. **Copy All**
copies them for an issue, and agents read them with `timelines`.

Even without a file, the link's own events read as words under subsystem **Link**:
- connection parameters, data length, PHY and encryption;
- why a link ended, for example `Disconnected Kronaby: Connection Timeout`;
- a notification the phone had switched off.

The format reference is
[`docs/bluetooth-packet-definitions.md`](docs/bluetooth-packet-definitions.md).

Agents use `plugin__devicelogs__bluetooth_state`, `bluetooth_configure`, `bluetooth_read`,
`bluetooth_wait` and `bluetooth_reveal` to control the same Bluetooth panel you see. These names
target Bluetooth explicitly, including after a tab switch. Configuration selects an exact phone,
text and packet filters; state reports the capture and project-definition status. Reads preserve
your scroll position; reveal selects an exact returned packet. Your manual filter changes are
reported to the agent on its next read. The older `plugin__devicelogs__bluetooth` capture shortcut
still accepts the exact hardware UDID; `visible`, `search` and `time_range` operate on the selected
stream, and `linked` finds a packet's related app log line or the reverse.
An active Bluetooth capture keeps recording while hidden; closing its tab or session stops it.
To keep a full raw capture for PacketLogger or Wireshark, use the external tool separately:
`idevicebtlogger -u <UDID> -x -f pcap capture.pcap` (add `-n` for Wi-Fi).

### Overview

Overview combines the two ways to inspect a session in one tab. Its **Info** section shows what
the session is running right now; its **Activity** section accounts for work in the checkout.
Use the control at the top to switch between them. Info is the left-hand section and is focused
when you open an otherwise empty panel or choose Overview from the **+** menu. **Cmd+P** focuses
Activity and **View ▸ Session Info** (**⌘⇧I**) focuses Info without creating a second tab. The
selected section survives a relaunch.

Info begins with the session's lifetime transcript receipt: processed tokens and cost for the
whole session, followed by token categories and the cost's provenance. A session that delegated
work also shows its main agent and subagents as separate lines, and a session that used more than
one model lists them under **Models**; otherwise the one model is named beside the total, so the
receipt says each figure once. Provider-reported and catalog-estimated dollars remain
distinguished, and incomplete runtime coverage is stated instead of being folded into a
plausible-looking total.

The top also shows where the agent is working — its current directory (your home folder shown
as `~`) and branch, with a **folder** button that reveals it in Finder and a **copy** button that
puts the full path on the pasteboard — and below it two lists that refresh every couple of
seconds only while Info is visible.

**Processes** is the session's process tree: the agent (and, when the shell drawer is open, your
shell) with every process under it, children indented beneath the process that started them.
Each row shows the command's name, its pid, its arguments, and its CPU and memory readings on
the right. The dot before the name is the state: filled green for a live process, a hollow
amber circle for one that is stopped (suspended) rather than running. **Click a row to unfold
it**: when it started, the directory it is running from, the program's path, and the complete
command line written out one flag per line — an agent's settings file or opening prompt is
readable there instead of being cut off at the row's edge. Click again to fold it; an unfolded
row stays open while the readings refresh and while other processes come and go. Hovering still
shows the same story as a tooltip.

**Arguments keep your secrets.** Command lines are where tokens and passwords travel
(`--api-key …`, `-p …`), and this panel ends up in screenshots — so values behind
credential-shaped flags are drawn as `<redacted>`. **Right-click a row ▸ Copy Command Line**
copies the command as shown, quoted so it runs again in a shell. When you need the real thing,
choose **Show Full Command** from the same menu; the reveal applies to that row only and is
forgotten when the list rebuilds. Rows that hid nothing do not offer it.

**Stopping a process.** Hover over any process the session started — not the agent's own root;
closing the session owns that — and a **✕** appears in place of its readings. It asks first
(**Stop *name*?**), then sends an ordinary terminate signal to exactly that process, and the
next refresh shows the result. Threading double-checks that the pid still belongs to the
process you saw before signalling, so a stale row can never stop a stranger.

**Ports** lists every TCP port those processes are listening on, with the bind address spelled
out — `localhost` for a server only this Mac can reach, the interface address when it is
reachable from your network. A port the browser can actually connect to is a link: click it and
the panel's browser opens `http://localhost:…`. When nothing is listening, the panel says so.

### The session header

Every session sits under a header of its own, at the top of the pane: the agent's mark, the
**name** of what is on screen, and the **⋯** that acts on it — then, further along, what the
session's account has left to spend and which surfaces are showing. It belongs to the pane
rather than to the window, so it moves when the sidebar is dragged or collapsed instead of
drifting over the project list.

There is deliberately **one** page named here, not a row of tabs: switching a session swaps the
whole workspace — its drawer, its panel, its sidebar selection — so the sidebar is the session
switcher, and this names where you are (a session or the new-session composer). Click the name
to reveal its row in the sidebar; **⌘W** closes the page back to the empty pane, which never
stops the agent — the session stays in the sidebar. Start another chat with **⌘N**, or with the
**+** on a project's row in the sidebar, which starts one in that checkout. Settings is a
temporary mode instead: the header shows **Settings** and **Done**. For hopping between recent
sessions, use the **‹ ›** history pair or ⌃⌘←/→.

The window's toolbar keeps only the controls that act on the window rather than on a pane,
beside the traffic lights: the **sidebar toggle**, and the **‹ ›** history pair — Go Back and
Go Forward through your selection history (**⌃⌘←** / **⌃⌘→**), the way Xcode retraces
editors. Sessions, composers and settings pages all count as places; deleted sessions fall
out of the history.

**Open in** sits just before those, as one split control: the icon of the app you last opened
something in — VS Code, Xcode, Zed, a terminal, Finder — and a chevron welded to it, sharing a
single surface. Press the icon (or **⌘O**) and this session's checkout opens there; take the
chevron to pick a different app, which then becomes what the press does. Hovering lights only
the half under the pointer, so the two presses stay tellable apart. Only apps you actually have
installed are listed, and a terminal is only ever offered a folder. The control hides on a
Settings page, which has no checkout.

The same **Open in ▸** submenu appears wherever a folder or a file is named: on a project row
and a session row in the sidebar, on a row in **Overview ▸ Activity**, and — the useful one — on a
right-click in **Git Review**, where it opens the file *at the first line the diff changes*.

The **⋯** beside the page's name opens the same full menu as the session row's `⋯`: pinning,
archiving, side chats, **Theme**, **Sounds**, **Permission Mode**, **Session Options**
(Interface — which for Claude also holds **Terminal Scrolling** — Claude Remote Control,
Mute Notifications, Attachments), rename, the **Copy ▸**
submenu, account moves, sharing, deletion, and any installed extension actions that apply. It
sits with the name because it acts on the page named beside it, while everything at the other
end of the header decides what is on screen.

Four buttons sit at that end, and each one decides what this pane shows:

- **Interface** — switches directly to the other renderer. Its icon points at the destination:
  chat for Threading's native UI, terminal for Claude Code's or Codex's own UI.
- **Session Status Card** — shows or hides the compact session card floating over the session.
- **Shell** — shows or hides the shell drawer under the session (same as ⌃`).
- **Panel** — shows or hides the display panel.

Native Codex chats can show questions directly in the conversation. Select an option or write
an answer, then choose **Send answer**. A request with several questions uses **Next** and
**Back**, keeping your earlier choices. Nothing is sent until you submit; **Cancel** closes the
request without choosing an answer. Questions that block work show **Waiting for your answer**;
optional questions leave work running. You can also answer on a paired iPhone with reply access. Selections survive scrolling away
and back, and a question answered on either device closes on the other.

Expand a native chat's work disclosure with a click, Space, Return, or VoiceOver. Its focus is
visible and the short transition respects Reduce Motion. Permission requests remain separate:
review the action and choose **Allow**, **Allow for Session**, or **Deny**. Return in the composer
does not approve a newly arrived request. A spent usage limit keeps its own recovery ribbon with
the available account and reset actions.

Open **Overview** from the display panel's **+** menu (or press **Cmd+P** to focus its Activity
section) to see what the selected agent has done in the checkout. The summary at the top shows the
repository-wide shape of the work and its recent actions; below it, the ordinary filesystem
hierarchy carries exact read/edit
counts. A folder's count is the total for the touched files below it, so expanding `Sources`, for
example, moves naturally from the aggregate into the individual files. Untouched files remain in
the tree without a badge. Closed folders stay lazy and only visible rows ask for activity, so a
large checkout does not have to be built merely to open the pane.

Chats running in the terminal are counted too, not only the ones Threading draws itself. Their work
is read from the transcript the agent keeps, so it appears when the tab is opened — including for a
chat that last ran days ago — and catches up as each turn ends. Only Claude and Codex keep a
transcript Threading can read.

Under that, in every chat and for every agent, sits what the checkout itself saw. Threading already
records a before and an end snapshot around each turn, so the files a turn changed are known even
when no tool named them: a shell command's edit, a formatter, a generated file. Those appear as
**changed** beside the read and edit counts, drawn in plain grey rather than in the accent the
exact marks own, and they are never added to the edit total. The distinction is the point: an edit
count is a tool saying which file it wrote, and a changed count is the repository noticing a
difference. A file the turn's own tools already named stays an edit and is not counted twice.

A chat nothing can be read from says so. A Grok or OpenCode session that has not yet taken a turn
in a git checkout shows one sentence explaining why, instead of drawing the whole repository with
zeros beside it: nothing observed and nothing observable look completely different now, which they
did not before.

Five kinds of content:

- **Images** — screenshots, generated charts, design assets. Anything `NSImage` reads: PNG,
  JPEG, GIF, HEIC, PDF, SVG. A picture the agent shows lands as a row in **Attachments**, selected
  and previewed, rather than as a tab of its own: the pictures a session shows are a history, and
  a strip of near-identical tabs was a poor one. Showing the same file again refreshes that row
  instead of adding a second. (A session that has no project folder — nothing to keep a list
  against — still gets a tab per image.)
- **HTML** — wide tables, charts, Mermaid diagrams, side-by-side diffs, rendered reports.
  It is a real browser engine, so scripts run and libraries load from a CDN; an agent can
  pull in Chart.js or Mermaid rather than hand-rolling SVG.
- **Comparisons** — two files against each other in a Compare tab. Two images open an
  interactive comparison: drag the seam across the picture (or arrow-key it; Space recentres),
  and pick the mode from the chip — **Wipe** in either direction, **Fade** (hold it in the
  middle for an onion skin), **Difference** (identical pixels go black, so any change leaps
  out), or **Side by Side**. Each side is named in the margin beside the picture rather than
  on top of it — old where the wipe starts, new where it ends, above and below for the vertical
  wipe — so no title ever sits on the pixels you are comparing. The two names follow the seam:
  they match while it is near the middle, and as you drag, the name of the side taking the
  canvas comes forward while the one being covered fades back and finally leaves with it.
  Mismatched pixel sizes are
  flagged rather than silently normalised. The button beside the mode chip **opens the same
  comparison at the window's size**, where the seam has room to be dragged and the modes are
  the same chip; Escape or the × closes it, and the mode and the position you left it at are
  the ones the panel comes back to. Two text files render as a native diff instead. Either kind
  of comparison is also kept in **Attachments** — a text diff as it was when the agent showed it,
  two pictures as one entry beside the pictures themselves — which is how you see it on a paired
  iPhone. Selecting a picture comparison in **Attachments** shows it inline; **Open** puts it back
  in a Compare tab, and Finder, copy and Add to Chat act on its two pictures.
  Agents open comparisons with a before and an after; you can open your own with the panel's
  **+ ▸ Compare Files…**, which asks for exactly two files (first chosen is the old side).
  The mode chip and both buttons sit in a row at the top of the tab, so they stay put while a
  tall screenshot scrolls under them.
- **Sending a comparison to someone** — the ⇧ button in that row (or **Export Comparison…** on
  the tab's right-click menu) writes the comparison as a web page the recipient opens in any
  browser, with no copy of Threading and nothing to install. The exported page carries the same
  five modes: they can drag the seam, hold the fade, and ask difference the same questions you
  did, and it opens on whichever mode you left the tab in. A text comparison exports as the
  same diff. The save panel offers two formats: **Single Page (.html)** is one file with the
  images inside it — the fastest thing to drag into a chat window — and **Folder in a Zip
  (.zip)** keeps the images as files beside the page, so the recipient also receives the
  originals, and it survives mail that strips `.html` attachments. Nothing in the page loads
  from the network, and it names the two files without saying where they live on your Mac.
- **Native scenes** — bounded semantic maps supplied by an agent or another MCP server. Treemaps,
  heatmaps, timelines, dependency maps, scatter plots, and similar views use Threading's active
  theme and native AppKit accessibility rather than HTML. The scene is stored with its tab.
- **Extension panels** — safe extensions can provide persistent native tabs made from Threading's
  own AppKit controls: text and status, actions, search fields, pickers, and interactive semantic
  maps. Treemaps, heatmaps, charts, timelines, and similar views follow the active theme and
  remain keyboard and accessibility navigable. They are declarative host UI, not extension HTML
  or code loaded into the app.

### Attachments

The **Attachments** tab is the session's visual history — the images, PDFs, documents and
archives that went in either direction, newest first. Two things land there:

- **What the agent surfaces.** A path it prints to an existing image (PNG, JPEG, GIF, WebP,
  HEIC, TIFF, BMP), movie (MOV, MP4, M4V), PDF, archive (ZIP, TAR, GZ, BZ2, XZ, 7Z, RAR), open
  document (ODT, ODS, ODP, DOCX, XLSX, PPTX, RTF), or diagram source (DOT, GV, MMD, Mermaid), in
  the terminal or in a native Chat reply, and any image it shows deliberately through the display
  tool. Images the agent reads also appear: Codex's **Viewed image** entries use the full tool
  path, including several images viewed together, and appear while Codex is still working.
  Code files are ignored because Git Review already covers them.
- **Comparisons the agent showed you.** A text comparison is kept as a `.diff` named after the
  file and previews as a diff; a picture comparison is one entry that previews interactively and
  is refreshed, not duplicated, when the agent compares the same pair again. A `.diff` or `.patch` file you drop into a composer does the same; one an
  agent merely prints in the terminal is not picked up.
- **Animations, when Threading recognises one.** A Lottie animation is a `.json` file, and the
  pane will not list every `.json` in your session to catch it — so Threading looks inside the
  first part of the file and lists it only when what it finds is actually an animation. A
  `package.json` stays out. An extension can add file types of its own (a `.lottie` container,
  say); it cannot claim `.json`, `.png` or any of the types above.
- **What you send.** An image you paste or drop into a composer, or drop onto a terminal —
  including the ones attached to the prompt that *starts* a session. These are marked **You** so
  the picture you just sent is findable next to whatever the agent made of it, rather than
  disappearing into the conversation.

Automatic terminal detection checks a bounded window of recent output. If a file is mentioned
only in older scrollback, printing its path again brings it back into that window.
For Claude Code and Codex, a completed turn also checks recent transcript records for image
reads and intact paths that the terminal shortened or wrapped.

An animation plays in the preview with play/pause, a scrubber and its elapsed time, and it keeps
playing in the lightbox when you press Space or double-click. It stops when you look away —
another tab, a collapsed pane, a window behind another one, or the Dock. Under **Reduce Motion**
it opens paused; press Play and it plays.

**Mermaid diagrams render on the Mac** — select an `.mmd` or `.mermaid` attachment to see its
diagram. Use **Diagram / Source** to inspect the original text, the magnifying glasses to zoom,
and **Fit diagram to width** to reset the scale. Scroll to explore a large diagram. Switching to
another tab or session and back keeps your zoom, scroll position and Diagram/Source choice, and a
diagram an agent rewrites while you are looking at it keeps your place too. Rendering works
offline with the renderer bundled in Threading. Invalid or oversized diagrams, and files that are
not UTF-8 text, show their source with a notice. Mindmap and architecture diagrams are not part of
the bundled renderer, so they show their source too. DOT/GV files continue to show source, and
the iPhone shows diagram source.

**Movies play here too** — a screen recording, a simulator capture, a clip an agent produced.
Selecting the row shows the first frame with a timeline under it, plus a speaker button when the
movie has sound. It opens **paused**, with Play in the middle of the picture: a row you arrived at
with an arrow key is not a request to make a noise. Click Play or anywhere on the movie and it
plays with sound, once through; clicking the picture again pauses it. The playback click also
works when it is the click that activates Threading. While it is playing the control clears from
the picture and hovering the movie brings Pause back. Dragging the fold above the preview resizes
the whole player; at the tightest height
the timeline steps out until there is useful room for it again. The same movie plays
in the lightbox on Space or a double-click, on the rail beside the session's images and PDFs.
Selecting another row stops it, as does looking away. Movie rows show a frame from the movie with
a small play mark on it, so a recording is not mistaken for a screenshot, and the size limit that
refuses other large previews does not apply — a movie is played straight off disk rather than
read into memory, so a multi-gigabyte recording opens as quickly as a short one. On the phone, a
movie gets the same poster-and-play treatment and streams in the attachment gallery. If an extension is installed that draws a format
Threading does not carry itself, its preview takes the place of the built-in one; remove the
extension and the built-in preview comes back.

Every row shows the picture itself and when it arrived, as a localized full date and time so files
from different days or years never look contemporaneous. The iPhone's attachment list shows the
same arrival date and time before the path. The **All / Main agent / You** filter separates agent
output from your handoffs. After a thread has had a child agent, **Subagents** appears between
Main agent and You and remains available after the children finish, even before they share a file.
Otherwise the filter stays hidden while every attachment came from one side.

Child references appear automatically in **All** and **Subagents**, using the same supported-file,
finished-assistant-text and outside-project rules as the main agent. Rows name the child task in
the detail line. When several agents reference the same file it remains one row, available under
each relevant filter. Child output keeps the parent turn that delegated the work when that turn
identity is available. A picture the agent shows opens this tab and selects its row, resetting a
filter that would have hidden it.

Files are separated into **Latest turn**, **Previous turn**, and older turn groups. Click a turn's
chevron to collapse or expand it; the latest turn stays named even when it has no files, so the top
file from an earlier answer cannot look current. A file already attached to a prompt waiting in the
queue follows that prompt's turn. A picture dropped directly onto this list for comparison appears
under **Between turns** instead of being claimed by the next prompt.

A marked image carries a pin count in its row and a saved-annotations receipt below its preview.
That receipt remains after the inspector closes: use **Edit** to reopen the editable document, or
**Add to chat** / **Update chat** to publish the current flattened revision. A receipt already in
the composer can be removed there or with the receipt's **Remove** action; sent revisions remain
unchanged while the saved document continues to be editable.

Open **Attachments** from the command palette, the View menu, the session `⋯` menu's
**Session Options**, or the panel's **+** menu. The command targets the current chat; if none is
selected, the palette lets you choose one first.
The tab is two panes: the list above, and the selected file's preview filling the space below —
images and PDFs inline (click an image to enter the same collection-aware media inspector),
movies in their own player, archives and documents through the same Quick Look preview the space
bar shows in Finder, and diagram files as their own source text, ready to read or drag into a
chat.
HTML files render inline too; use **Open in Browser** when the full browser window is the better
place to read or interact with one.

**Drag the line between them** to decide how the pane is split. Left alone it opens on the rows
the session actually has, so a short session keeps a short list; once you move it, it stays where
you put it — past the last row too, if that is where you want it — instead of springing back to
the pictures. Click it and the arrow keys move it too (Shift for a finer step). Double-click puts
it back where Threading would have placed it. Where you leave it is remembered for every session.

**Its left end is a corner, and holds both dividers.** That end sits exactly where the panel's own
edge is, and the pointer says so — grab it and drag diagonally to make the panel wider and the list
taller in one movement, rather than aiming at the two lines in turn. Grab the line anywhere else
and it is just the fold.

**Space previews the selected row**, the way it does in Finder — with Threading's own inspector
rather than the system panel. An image, a movie or a PDF opens on the rail with every other
image, movie and PDF in the session beside it, so the arrow keys and the thumbnail strip walk the list without closing
anything; an archive or a document opens on its own. Space closes it again, and the list keeps
your selection. HTML and diagram source have no inspector — the pane already renders those below
the fold — so Space does nothing on those rows. The trackpad's preview gesture (three-finger tap,
or a force click) does the same thing to the row under the pointer.

The footer names the selected file and, beside the name, offers one button plus a **⌄** menu —
like Finder's toolbar. The button performs whatever you last chose from the menu (**Open**,
**Open in Browser** for HTML, **Finder**, **Copy Path**, **Copy Image**/**Copy File**, or **Add to
Chat**), starting at **Open**; choosing from the menu both runs the action and retitles the button,
and the choice is remembered across sessions and launches. Double-clicking a row always opens the
file without changing the remembered action.

Several rows can be selected at once (⇧-click, ⌘-click): the footer counts the batch with its
total size, the button and the **⌄** menu act on all of them — open all, open an all-HTML selection
in the browser, reveal all, copy every path one per line, copy the files, add each to the chat — and
dragging any selected row carries the whole batch, so a handful of screenshots can be dropped on a
composer, a terminal, or Finder in one gesture. Right-clicking inside the selection keeps it and
aims the menu at the row under the pointer.

Right-click a row or the large image preview for the same actions aimed at that attachment —
**Open**, **Open in Browser** for HTML, **Open in** your installed editors, **Reveal in Finder**,
**Copy Image** (or **Copy File** for anything that is not a picture) and **Copy Path** — plus
**Compare with**, which names every other picture the session holds and opens the two of them in a
**Compare** tab. Right-clicking a row also selects it, so the preview underneath is always showing
the file the menu is about.

**Comparing two pictures.** Drag one row onto another and drop it: the row under the pointer says
**Drop to compare**, and releasing opens the pair in the Compare tab with the wipe, crossfade,
difference and side-by-side modes. A picture dragged in from outside — the Desktop, a Finder
window, or dragged straight out of another app — works the same way: drop it on any image row and
Threading compares the two. That picture also joins the list, marked **You**, and is copied into
Threading if it came from outside the project, so the comparison still opens tomorrow when a
temporary file has been cleaned up. Dropping the same outside picture again after it has changed
compares the new version, not the copy Threading kept the first time. However the pair was named,
the older file is always the *old* side — and two pictures that arrived together are ordered the way
the list already shows them — so the arrow points the way you read. Rows can be dragged out too —
onto Finder, onto a composer, into a message.

Only images compare: a comparison is drawn from pixels, so a PDF, archive or document row is
not offered **Compare with** and does not take a drop.

Images shown by earlier versions came back as one panel tab each. On the first launch after
updating, those tabs become rows in this list — same pictures, same order, one place.

When the session can receive context, the footer's menu also offers **Add attachment to chat**
and **Comment on attachment…** — the first is the **Add to Chat** the button can remember. The
attachment becomes a compact context receipt; the original file stays in this list and is not
copied into the message text.

A file already inside the checkout is *referenced*: a new mention of the same path moves it to the
top and refreshes the preview, so the project file stays the source of truth. A file from anywhere
else — a screenshot in a temporary directory, something dropped from the Desktop — is **copied**
into Threading, because nothing else is keeping it: temporary files are cleaned up by macOS, and a
list pointing at one would empty itself. Those copies are removed when the row falls off the end
of the list or the session is deleted, and **Copy Path** gives you Threading's copy.

Paths detected from printed text or image reads are restricted to the session's checkout by default: any text can name any
file, and the list is what a paired phone can fetch, so one `find ~ -name '*.png'` in a terminal
would otherwise enumerate your pictures into it. Missing paths, unsupported file types, directories,
and symlinks escaping the checkout are ignored. Terminal discovery happens after an output burst
settles, so it does not need native rendering or an explicit MCP tool call.

You can change that answer. When a session has named files outside its project, a quiet band
appears at the bottom of the Attachments tab — the count, and **Show**. It is there only when the
setting would change *this* list, so a session that never names one never mentions it. Showing
them lists them and copies each into Threading, so a paired phone still only fetches files
Threading itself holds; **Hide** puts the list back to the project's own files without deleting
the copies, so the choice is reversible. The same switch is
**Settings ▸ Chats ▸ Attachments ▸ Include files outside the project**, and it applies to every
session. Images you attach and ones the agent shows are unaffected either way — those were handed
over on purpose.

Automatic detection is an opt-out feature and is enabled separately for both agents by default.
Use **Settings > Chats > Attachments** to turn **Detect attachments from Claude Code** or
**Detect attachments from Codex** off independently if a future CLI version changes how it
renders file paths. Turning detection off stops the *scanning* of that agent's terminal and Chat
replies. Images you attach, and ones the agent shows in the panel, still appear — those are handed
over deliberately rather than detected.

### The shared browser

**View ▸ Browser** (Cmd+Shift+B) opens a real browser tab belonging to the current session.
You can also ask the agent to browse a site before opening the tab yourself; its first navigation
creates the tab.

You can keep typing in chat while the agent opens tabs, clicks or fills in the browser. These
actions keep keyboard focus in your draft. Opening a browser yourself still focuses its address
bar; an explicit password handoff brings the browser forward for your private input.

Agents use the current pane or window size for browsing and ordinary screenshots, keeping any
viewport you selected. They change dimensions when you ask or for a specific responsive or visual
test, then restore the prior sizing after a temporary test.
A tab created before its pane has been laid out starts with a 1024 × 768 viewport; it fits the pane
when shown. Agent actions and screenshots can run while the browser is hidden or the screen is
locked, as long as the Mac stays awake. During an operation, Threading keeps the page's animation
frames running; idle tabs can still pause or slow down. If a browser operation times
out, its error includes the viewport size and window visibility; a click may still complete, so
the agent should inspect the page before retrying.

It has an address bar, history controls, persistent cookies, responsive viewport testing, and the
Web Inspector. Its overflow menu includes find in page, print, visible-page screenshots (saved to a
file, or copied to the clipboard with **Copy Screenshot**), 50–200% zoom, recent downloads, current-site data clearing, and browser settings. The responsive toolbar
provides editable CSS-pixel dimensions, rotation, and desktop, tablet, foldable, and phone presets;
hiding it returns the page to its host's natural size. When the agent sets an exact responsive
viewport, the toolbar opens too, keeping the fixed dimensions and the way back to a filling page
visible above any unused canvas. These are honest viewport presets, not claims of touch,
device-scale, browser-engine, or complete hardware emulation.
The current address rests as plain toolbar text. Point at it to reveal the editable field; click it
to edit. Focus and text selection use the ordinary macOS text editor.
When the browser tab is visible, Cmd+F opens its native find bar inside that tab.
Cmd+R reloads while the page, its address field, or its selected tab has keyboard focus, and
Cmd+T opens another browser tab beside it, with the cursor in its address field.
After a download finishes, a brief toast names the saved file and offers **Reveal in Finder**.
You can find it later in the browser's recent downloads menu.
When an agent calls `browser_download`, it can suggest an absolute filename and folder in the
native save panel. If you ask it to save directly, it can use `mode: "direct"` with an absolute
`path` and skip the panel; an existing file is never replaced by that mode.

The agent driving that session sees and acts on this same tab—it can open pages, go back or
forward, reload, read a semantic page outline, click, hover, drag between page elements, type, and
select form options, set checkboxes and switches to an exact state, use single, double, right, and
middle clicks, send keyboard shortcuts with native focus and control behavior, wait for text, URL,
or element-state updates, inspect bounded console and network diagnostics, and return screenshots.
When exact browser or device conditions exceed the visible WebKit browser, the separate isolated
Playwright tool can run a fresh Chromium, Firefox, or WebKit context without importing the live
tab's cookies or credentials.

Ordinary browser tabs share cookies, sign-ins, caches and website storage across chats within the
same project. Each project has its own profile, also used by browsers in the drawer, detached
windows and execution audit. Profiles survive app restarts on macOS 14 and later; on macOS 13,
shared data lasts while a browser for that project remains open. Existing app-wide sign-ins are
not copied into these profiles, so sign in once per project after upgrading. Private tabs keep
their own separate, temporary storage.
Moving a chat to another project switches its ordinary browsers to that project's profile and
clears their open pages. Navigate again to continue browsing; the old project's sign-ins stay there.

Use **Annotate Page** to place numbered notes directly over what you are reviewing. While the mode
is on the browser frames itself in the accent colour and shows an **Annotating** badge in its
bottom-left corner, so it is obvious that a click will leave a note rather than follow a link — press
Esc or the toolbar button to leave. The component under the pointer is outlined and named —
`button "Sign in"`, `link "Docs"` — so you can see what a pin is about to land on before you click;
pointing at the word inside a button highlights the button. Hold **Option (⌥)** to target the
innermost element instead. You can scroll while annotating. Highlights use contrasting edges
without tinting the selected content. Same-origin previews and open shadow roots can be inspected;
cross-origin frames and closed shadow roots remain opaque. Pins and outlines have light-and-dark edges to stay recognizable over matching colours and busy
images, and the note editor has an opaque background. Notes stay in
Threading's native UI rather than entering the page DOM, so the site cannot read or alter them.
Click to open a small note editor beside the pin, directly over the page. **Enter** or **Save**
saves the note and shows **Send (1)** at the bottom-right of the browser. The count tracks new or
changed notes waiting to be sent, including notes on other pages in this tab. Click **Send** or press
**⌘Enter** while annotating to send the batch to this browser’s chat; ⌘Enter also saves the note
you are currently editing. A busy native chat queues the message. Pins remain after sending; if
delivery is refused or unconfirmed, the notes stay pending. **Esc** or the close button cancels
only the current edit. You can keep scrolling while writing.
Notes inside same-origin iframes follow their target as the frame scrolls, including nested frames.
Pins hide when clipped or when their frame loads a different document, while the note is kept.
Cross-origin frames can be annotated as visible regions; their internal content remains opaque.
Clicking another point, leaving annotation mode, or navigating saves nonempty text against its
original page. Click an existing pin to edit or delete it. Sent notes and the agent's
`browser_annotations` result include the marked element's path, role and name when available,
alongside its document-space coordinates. Element details are labelled as page-derived; the note
is labelled as user-authored context. The agent cannot create or change notes.

Local development pages are available immediately. Before an agent can read or act on another
website, Threading asks whether to allow it once, always allow that origin, always allow this
chat's agent to use all websites, or deny it. The chat-wide choice also covers sites visited later
and persists across app launches. Persistent grants are listed under **Settings ▸ Tools ▸ Website
Access**, where they can be revoked. Redirects are checked again before the destination page is
returned to the agent. Form submissions, website-data clearing and other sensitive actions keep
their separate confirmations.

A page can embed a frame from another website, such as a support chat or a payment form. Allowing
the page does not allow the frame. The agent sees that the frame is there, and when it asks to go
inside, Threading asks the same question about the frame's own website and names the page holding
it. Until you allow it, nothing the agent does reaches the frame, and the agent is told so instead
of being told it worked. Inside a frame, password fields still come to you, stored sign-ins are
never filled, form submissions keep their confirmation, and card numbers are hidden from what the
agent reads. Screenshots still show whatever is on screen, frames included.

Passwords and form submissions keep their native confirmation boundaries. File uploads and
downloads can use a user-chosen native panel or an exact local path requested through the agent's
browser tools. Console, network, CSS-query, and page-snapshot results are
explicitly marked as untrusted page data. Network capture defaults to metadata only.
**Settings ▸ Tools ▸ Browser Network Capture** has independent switches for request headers,
response headers, request bodies and response bodies. These apply to all in-app browser tabs and
future requests without reloading; changing them clears existing captured payloads. Capture covers
main-frame fetch/XHR text bodies up to 8 KiB and headers the page can read. Sensitive header values
are redacted. Binary/streaming bodies, cross-origin frames and document/resource bodies are excluded.
Agents can inspect the settings with `browser_capabilities` or `browser_network(configuration: true)`,
and request a change with `request_capture`; you approve the proposed settings before they apply.
`browser_network(include_details: true)` returns captured payloads, with `request_id` to inspect
one request. At most 64 payload records are retained across the app; older records are evicted.

When an agent reaches a password field, Threading comes forward, selects the session that asked,
opens its browser, and focuses that exact field — so your password manager's own shortcut, which
fills the focused field of whichever app is frontmost, lands where you meant it to even when the
request came from a session you were not looking at. A key-shaped **Private Input** control remains
visible while the field has focus; click it to return keyboard focus to the page after using the
browser chrome. Beside it, when the browser is wide enough, a quiet line names the one-touch ways
in: **Fill with 1Password or system AutoFill**. If WebKit/macOS offers an AutoFill suggestion for
the site, select it; otherwise use your password manager's macOS integration, copy from Apple
Passwords, or type privately. Threading never asks a vault for the credential, and the field's
value is unavailable to the agent, snapshots, waits, traces, and diagnostic logs. Passkey and
WebAuthentication prompts remain WebKit/macOS system UI. Filling a password does not approve
submission — the usual confirmation still applies.

Pages on your own machine are the exception. On `localhost`, `127.0.0.1` (any `127.x.x.x`), `::1`
or a `.localhost` name, an agent types usernames and passwords itself, the same as any other field,
so a local sign-in flow it is building or testing does not stop for you each time. It types only
what it was given — by you, a seed file or the test it is writing — and still never reads a
password back. A password field inside a frame from another site still comes to you, and
submitting still asks first.

### Visual baselines

A baseline is a picture of a page you have decided is correct. **Browser Options ▸ Save as
Baseline…** keeps the visible page under a name you choose, and the agent can compare the page
against it later without you handing over a file path. The command is also in **View ▸ Save as
Baseline…** with no shortcut assigned; give it one in **Settings ▸ Keyboard** if you use it often.

Deciding what correct looks like is yours, not the agent's. It can capture and compare, and it can
remove baselines it captured itself, but it can never replace, approve or delete one of yours. Some
pages are only yours to capture at all: outside pages on your own machine an agent cannot type in a
password field, so anything behind such a sign-in, a passkey or a two-factor prompt is a page only
you can put a baseline on.

**Browser Options ▸ Visual Baselines…** lists the project's baselines with a thumbnail, the page they
came from, the conditions they were captured under, when, and who captured them. Rename, delete or
reveal one in Finder from there. **Agent can read this** is a per-baseline switch: anything captured
in a private tab starts off, because a private tab holds signed-in pixels and who captured them is a
different question from who may read them back.

Baselines belong to the **project**, not to one chat, so they outlive the session that made them.
Closing or deleting a chat leaves them alone. Removing the project deletes them, and the removal
confirmation says so.

When the agent compares the page against a baseline, the result opens as a **Visual diff** tab: the
baseline and the current page on the same wipe, crossfade, difference and side-by-side surface the
Compare tab uses, with the computed difference map as a second view. If the change is one you wanted,
**Accept New Revision** records the current capture as the baseline's new approved picture. The
picture it replaces is kept, so an approval is never the thing that destroys the last copy of what
you decided was right. The comparison tab itself is not restored after a relaunch — the page has
moved on by then, and the agent can run the comparison again in one call.

**Browser Options ▸ Hold a Baseline Over This Page…** draws a baseline over the live page with a
draggable seam. The page stays live underneath: every click but the one on the handle reaches the
page, so you and the agent can keep working while you watch it. Arrow keys move the seam. A
full-page baseline follows the page as you scroll; a baseline of a viewport is only true where it was
taken, so scrolling away says so in the badge rather than pretending the missing pixels are there.
Nothing about the overlay reaches the page, so a screenshot taken while it is up is of the page and
not of the overlay.

**Settings ▸ Chats ▸ Attachments ▸ Keep the page as it was before each agent action.** Off until you turn it on.
With it on, Threading photographs the page just before each thing the agent does to it, so the agent
can ask what its own click changed rather than guessing. Those pictures live in memory for the chat
only and never join your baselines. It sees the agent's actions and nothing else: your own clicks, a
timer, or a page updating itself are not covered, and the answer says so.

An agent can also compare the page against another open tab rather than against a baseline, which is
how staging is held against production. Both sites need your permission, because both are being
looked at. And a baseline can be captured at an exact device size and compared at that size later,
so a phone layout is checked against a phone baseline rather than being stretched into one.

A comparison can also cover what the page says about itself rather than only how it looks: load and
paint timings, console lines, requests, and accessibility findings, all recorded with the baseline.
Timings are held to a noise floor, so a few milliseconds either way is reported as nothing rather
than as a regression, and a warning that simply happened more often is not called new.

**Browser Options ▸ Show Layout Shifts** outlines where the page moved while it was loading, drawing
each box where the content *was* when you were looking at it. Pages WebKit records no shift data for
say so rather than appearing to have stayed still.

### Execution audit

Open **Execution Audit** from the display panel's **+** menu to review what an agent actually asked
tools to do. It is a factual event ledger, not an AI-generated explanation: tool names, call ids,
inputs, results, phases, timings, sources and provider are shown from their structured execution
feeds. Prompts, reasoning and assistant prose are never copied into it.

Use the category chips for Browser, Shell, Files, Network, Permissions, Subagents, Lifecycle or
other Tool activity. Source chips separate what the provider reported from what Threading's MCP
server actually received and executed; seeing both for one call is expected and exposes the handoff.
Search narrows the visible records. Select one to inspect its complete JSON, including its fidelity,
redaction paths and the ledger's integrity status.

Choose **Browser split** for a vertical workspace with Browser events on the left and the session's
live browser on the right. The Browser filter is locked while split mode is active, and new agent
browser actions appear beside the page they affect. It is the same browser tab, with the same page,
cookies and agent routing—not a replay or a screenshot.

**Exact** means Threading retained the provider's decoded native JSON value. **Exact · redacted**
means the same structure was retained but specific values were visibly replaced and listed:
credential-shaped fields and image bytes are redacted, and so is the rare value whose type JSON
cannot express, which appears as `<unconvertible:Type>` with reason `unconvertible`. Ordinary
browser text and form values stay exact. There is not yet a share-safe audit export, so review and
redact a copy before sharing it outside the project. Tool output may still contain source code, terminal output, URLs or page data,
so treat the ledger as local project data.

Claude, Codex and Grok Chat expose structured execution events and receive provider-native capture.
Grok Terminal and OpenCode currently expose no equivalent structured feed through Threading's
terminal integration, so Threading does not infer actions from terminal text; their audit may be
empty rather than speculative.

### Signing in to test accounts

When an agent reaches a password field, Threading normally brings the browser forward, focuses that
exact field, and waits for you — it never sees the value. That is right for a real account and
tedious for a throwaway one you re-type all day. (On a page on your own machine the agent can simply
type a password you have told it; stored test credentials are for when you would rather it never
knew the password at all, or for sites that are not local.)

**Settings ▸ Tools ▸ Browser Sign-In** lets you change where sign-in values come from:

- **macOS AutoFill and password managers** (the default) — the behaviour above. Threading never
  sees a password.
- **Threading test credentials** — accounts you store here, which agents may fill without asking,
  on the exact origin each was stored for.
- **1Password** — agents sign in with items you point at, read through the `op` command line.
  Threading stores only the reference; 1Password keeps the value and authorizes every read, so it
  may ask you to unlock.

Choose **Add…** to store one. Give it the origin as a full URL (`http://localhost:3000`), a name
you can recognise (`admin`), an optional username, and the password. Agents ask for it by that
name, and never receive the password itself — Threading fills the page directly and removes the
value from anything the agent reads back afterwards.

Deliberately less protected than a real password manager: it is stored in your Keychain without a
Touch ID prompt, which is exactly what lets an agent sign in unattended. **Store only accounts you
would not mind losing.** Anything that is not on your own machine asks you to confirm it is a
throwaway account first, and well-known providers like Google or GitHub are refused outright.

Signing in is still not submitting: an agent must ask before its first form submission. That prompt
offers **Allow Once** and **Allow for This Session**. The session choice lets only that chat submit
again on that exact origin (scheme, host and port); other chats and origins still ask. The exemption
lasts for the rest of the app run, is never written to disk, and is listed by chat and origin with an
**Ask Again** button on the same settings page. Remove a stored account at any time from the same
page, and **Reset Everything** removes them all.

### Letting an agent use a signed-in Chrome

The in-app browser cannot load browser extensions, which is what makes a one-shortcut 1Password
sign-in possible. For work that genuinely needs your own signed-in session — or an extension, or a
passkey — **Settings ▸ Tools ▸ Signed-in Chrome** sets up a Google Chrome profile that belongs to
Threading, separate from the Chrome you use every day. Choose **Set Up Automation Profile** and a
normal Chrome window opens on it: sign in to the sites you want agents to reach, install your
password manager's extension, and close it. Open it again whenever you want to add a site.

Afterwards an agent can drive that profile with `browser_attach_chrome`. It has to list every
website the run may reach *before* Chrome opens, and you are asked about each one with the same
Allow Once / Always Allow / Deny choice the in-app browser uses; denying any of them cancels the
whole run. Chrome opens visibly so you can watch it, and if a step, a redirect, or a pop-up reaches
a site you did not allow, the run stops there and the agent is told nothing about that page.

Password fields are refused there exactly as they are in the in-app browser, so signing in is still
yours: the agent navigates to the sign-in page and waits, you press your shortcut once, and it
carries on. Threading reads no cookie, no keychain item and no password in any of this — the
credential goes from your password manager into Chrome without passing through the app.

It is a separate profile because Chrome itself refuses to be automated against your default one, a
restriction added in Chrome 136 to stop exactly the kind of session theft this design refuses to
attempt. One Chrome can hold the profile at a time, so close the setup window before an agent uses
it. **Settings ▸ Advanced ▸ Reset Everything** moves the profile aside with the rest of Threading's
data, which signs it out.

Clicking a link in an HTML document opens it in your real browser rather than navigating the
panel, which has no back button or address bar to get you home again.

The **⋯** button beside the caption acts on what is shown — copy the image or the HTML,
reveal the file in Finder, or open the document in your browser when the panel is too narrow
for it. Right-click a displayed image for the same actions at the pointer; Accessibility's
**Show Menu** action opens them from the image as well.

The panel belongs to a session, not to the window. Each session keeps its own content, so
switching sessions switches what the panel shows, and a session that has displayed nothing
leaves it closed. A background session that displays an image does not interrupt what you are
looking at — its image is waiting when you select it, the same way its scrollback is.

Available in every session, since every session is an agent conversation.

### How it works

Threading runs a small MCP server on a loopback port and registers it with each Claude or Codex
session it launches, giving that session a private endpoint. The agent gets five display tools —
`display_image`, `display_chart`, `display_scene`, `display_html` and `display_compare_files` —
and is told the panel exists, and when each one is the right answer, so it reaches for them
instead of printing a file path or an ASCII table. `display_chart` takes only the numbers and
their names, never any drawing: every agent Threading supports reads that guidance the same way,
which is why a chart from Codex and a chart from Claude are the same picture.

Alongside them is `video_frames`, which works the other way round: it lets an agent *look at* a
screen recording you paste. Give it the path to a `.mov` or `.mp4` and it decodes the frames
itself — no ffmpeg, nothing to install — and comes back with a contact sheet, the timestamp of
every frame in it, and the clip's length, size and frame rate. The same sheet is added to the
session's Attachments, so you can see exactly what the agent looked at. If the detail it needs is
small, it reads the clip twice: once whole to find the moment, then again over a few tenths of a
second, or cropped to one corner of the screen. Before this existed, an agent handed a recording
would spend several minutes and a few dozen shell commands rediscovering how to do that.

They are pre-approved, so displaying something does not raise a permission prompt every time.
This does not affect any other tool: your normal permission rules and your own MCP servers
are untouched.

Grok Chat and Antigravity Chat register the same tools through ACP for that process only, without
changing the agent's configuration. Grok Terminal, Antigravity Terminal and OpenCode currently
leave their own MCP configuration untouched. OpenCode has a future path through its local TUI
server; no runtime's persistent configuration is rewritten for those terminal integrations.

HTML runs with network access, so CDN libraries work. That is a deliberate choice rather than
an oversight — the agent already has a shell, so a locked-down web view would stop nothing it
could not do more easily with `curl`. What is blocked is navigation, which is a usability
problem rather than a security one.

### Capturing HTTP and HTTPS traffic

**Settings → Tools → Network traffic** lets the agent start a debugging proxy owned by this
chat. Ask it to capture traffic for the exact HTTPS domains you need. It can inspect request and
response headers and actual bodies, including error responses. Capture defaults to 64 KiB per
body and retains at most 128 exchanges / 16 MiB of history; larger responses still reach the
client, with truncation reported in the captured copy. Common credentials are redacted in normal
reads, and exact raw reads are available when requested. There is no separate Traffic pane yet.

For **Safari on your iPhone**, connect the phone and Mac to the same trusted Wi-Fi and ask the
agent to start a device capture. You do not need the phone's IP in advance. Threading binds
the selected Mac IPv4 address and asks when a new client IP connects. Local-only capture remains
the default.

Choose **Allow Once** for connections already waiting, **This Capture** until capture stops,
**Always Allow This IP** to remember that IP with this Mac's proxy address and the selected HTTPS
hosts, or **Deny** to block retries until capture stops. Unanswered requests expire after 90 seconds.
An IP address is not a verified device identity and can later belong to another device. Use
**Settings → Tools → Mail & Proxy → Proxy client access → Forget Saved IPs** to revoke saved grants; this also
stops captures using connection approval.

The agent returns the Mac server address, port and a public certificate profile. On the phone,
set **Configure Proxy → Manual** for that Wi-Fi network, enter the server/port and leave
Authentication off. AirDrop the profile to the phone, install it from **Settings → Profile
Downloaded**, then enable it in **General → About → Certificate Trust Settings**. Installation
and full trust are separate steps. Open `https://example.com/` for a first test with that domain
selected; the agent should see its decrypted GET, response status and HTML body.

Only selected HTTPS domains are decrypted; other HTTPS connections pass through as opaque
tunnels. Plain HTTP is captured too. This setup covers traffic using that Wi-Fi proxy, not
cellular traffic. If the phone address changes, Threading asks about its new IP. Check the Mac firewall,
Wi-Fi client isolation and VPN routing if the phone cannot connect.

Restore the phone's previous Wi-Fi proxy setting before stopping capture, and remove the
certificate profile when finished. Ordinary stop keeps captured exchanges readable; releasing
the capture also erases them. Ending or archiving the chat closes its proxy. Threading never
installs certificate trust or changes network proxy settings just because capture was started.

### Letting an agent change the theme

The same server gives agents `list_themes`, `set_theme` and `create_theme`, so you can ask the
session you are talking to for a different colour scheme and watch it change — no restart, no
trip to Settings.

- **"Use Ocean here"** sets it on that session alone. Ask for the project or the app default
  and it sets those instead; the same three scopes described under [Themes](#themes).
- **"Make me something warmer, like solarized but darker"** creates a new theme. Colours you
  do not mention are kept from whatever the session is using now.
- **"Give the terminal a soft CRT glow"** adds a phosphor glow: a halo beneath the text in each
  colour's own ink. An agent sets it on a terminal theme (`colors.glow` in `create_theme`) or on
  an app theme's paired terminal palette (`terminal_colors.glow`), with a radius of 0.5–6 points
  and a strength of 0.05–0.8, and `remove_glow` takes it away. It is off unless you ask for it.

The terminal changes at once either way. Whether the *agent's own interface* follows depends on
the runtime, because an agent draws its composer and its diff backgrounds itself and has to
re-read the terminal's colours to know they moved. Claude Code does, on the spot. Codex reads
them once when it starts and keeps that answer, so on a switch between a dark scheme and a light
one its composer plate and diff washes stay in the old scheme until that session is resumed.
Threading prompts it in both of the ways the runtime offers, so this should sort itself out as
Codex changes.

Two guards, both because a terminal is where you would have to type to undo a mistake: an
existing theme is never overwritten (the agent is told to pick another name), and a palette
whose text cannot be read against its own background is refused outright.

Switch the group off in **Settings ▸ Tools ▸ Terminal theme** if you would rather agents left
your colours alone.

### Themes that speak and ink

Beyond colours, an app theme an agent builds for you can:

- **Name fresh chats in its own voice.** Until a chat is named — by its first prompt, its agent or
  you — the sidebar, the window title and the iPhone show the theme's stand-in (a Matrix theme
  might say *Unknown program*) instead of *New Session*. It is only shown: the chat's real title
  is never changed, and switching themes switches the stand-in.
- **Reach the iPhone with its words.** The new-chat invitation and the untitled name a theme
  states also appear on the paired iPhone's new-session screen.
- **Change how names morph.** A theme can ask for a transition — a scramble that decodes names
  from its own characters, say — which plays while **Settings ▸ Motion ▸ Chat name transition**
  is on **Theme's Choice**.
- **Ink identity marks in its accent.** A one-colour theme can draw generated project tiles,
  agent marks and account initials in its accent so nothing in the sidebar breaks the look.
  Project icons and account colours or photos you chose yourself keep their own colours.

### Letting sessions talk to each other

The **Other sessions** tool group lets a session see and message chats in its project and
other added local worktrees of the same Git repository. No Manager role is needed. Other
repositories remain separate; folders without a known repository and remote checkouts retain
their own project boundary. A Manager's extra lifecycle authority still follows its explicit grant. `list_sessions` names them (id, agent, whether they are
working); `mail_send` leaves one of them a message by id, which it reads when it can. Agents
are taught to reach for mail. `send_to_session`, which puts the words straight into the other
chat as its next turn, is for when you asked one chat to hand another a turn now.

Nothing about it is invisible. A delivered message lands in the receiving conversation as an
ordinary turn, prefixed with which session sent it; if the receiver is mid-turn it queues in
the same visible queue rail as anything you type yourself, where you can edit or remove it
before it runs. A terminal session is only typed into while its agent is idle — and "sent"
means confirmed: Threading waits for the receiving session's own turn report before claiming
a typed delivery arrived. A dormant session cannot receive anything — resuming it stays your
decision. Sessions can also *steer* each other — add a line to a chat turn already running,
the same thing ⌘Return does in your own composer — and a session that cannot be steered
refuses rather than quietly queueing.

A session waiting on a sibling can also ask to be told about its next activity edge rather than
checking on it over and over. If the sibling has a turn in flight, `watch_session` arms a single
notice for when that turn settles — or its agent exits, or it stops at its usage limit. If the
sibling is already settled, it arms the notice for the next turn starting instead. The notice
arrives as an ordinary visible message in the waiting session's conversation, so you see exactly
what it was told and when. Each watch is one-shot; re-arming after each notice keeps a guard on a
finished sibling while other chats are still running, so a restart cannot be mistaken for an
all-finished project.

While a chat waits for a sibling's existing result, it remains ready for input with background
work outstanding. Interim replies and idle reminders do not announce it as finished. The wait
continues through delivery of the notice until the chat handles it; observing an already-finished
sibling for a possible restart does not by itself keep the observing chat unfinished.

The canonical use is a side chat reporting its conclusion back to the session it was forked
from — ask a side chat to "report back when done" and it can, or use **Send Result to
Parent** on the side chat's `⋯` menu: it sends the side chat's agent one visible line asking
it to deliver its conclusion to the parent. The item appears only when it would work — on a
side chat whose parent is still in the sidebar, with its agent idle and this tool group on.
Messages run on the receiving session's own usage. Switch the group off in
**Settings ▸ Tools ▸ Other sessions** if you would rather sessions stayed strangers.

#### Agent mail

The same group gives every session a **mailbox**. `mail_send` leaves a durable message for a
sibling in this project or its added local repository checkouts — or, through a remote host's controller, for an agent on that host —
and it succeeds whether the recipient is idle, busy, not running or on a host that is offline
right now. `mail_inbox` reads what is waiting, `mail_ack` marks what the agent acted on, and
`mail_directory` lists the session's own address and who it can write to.

To keep unattended exchanges from looping forever, each mail chain has a message limit shared
by its participating agents on a host. Change this Mac's limit in **Settings ▸ Tools ▸ Mail &
Proxy ▸ Mail chain message limit**, then press **Save**; the default is 50 and changes apply to the
next send.
Remote hosts have their own setting, changed by their owner with `mail-policy-set`.
When a send is blocked, the tool tells the agent to explain in the chat that the message was
not sent and how to continue. **A new prompt from you lets that chat start a fresh chain.**
The old chain stays capped: replying to an old message, or reading or acknowledging old mail,
can continue it. Reading and acknowledging do not free message capacity.

A busy agent is never handed the text. It is told, in one line Threading writes, that mail is
waiting and from whom — after a tool call, before its turn may end, when you submit a prompt,
or when it next starts — and
reads the message itself. A chat that is working gets that line in its visible queue (or, for a
message marked urgent, added to the turn it is running). `send_to_session` now uses the mailbox
too: a message to a terminal that is mid-turn, or to a session that is not running, waits in its
mailbox instead of being refused.

Mail never types into a terminal's input, even when the agent is idle: you may be composing
your next message there. Local Claude terminals also keep a background hook waiting for mail:
arrival wakes Claude through its own hook mechanism and leaves your unsent draft intact. Existing
terminals need a restart to load this hook. Claude and Codex receive notices through ordinary
hooks during the current turn or at the next submitted prompt/session start. A long tool call or
model response can delay that notice. Codex and remote terminals still wait for activity when
completely idle. With hooks disabled,
or a runtime without answering hooks, mail remains available through `mail_inbox` and the Mail
section. Native chat notices use the separate message queue and leave your composer untouched.

Each session's **Info** panel has a **Mail** section listing what is waiting for it and what it
sent lately — who, on which host, and whether it was read, handed to its host, or refused —
never the text. Mail to and from a remote host moves while this Mac is connected to it and its
controller is set up on the **Remote automations** page.

A session that runs on a remote host keeps its mail **on that host** when the host's controller
is set up there: it keeps receiving mail and being told about it while your Mac is asleep, and
the Info panel shows the last reading with its age while the host can't be reached. Without a
controller its mail stays on this Mac, and the panel says so. When the host's controller has a
supervisor serving agent tools, the session's mail tools go through it and the session is not
given the controller's database path; each launch gets a fresh mail credential. Mail sent to such a session right
after Threading starts, or while its host can't be reached, waits on this Mac and moves to the host
— with the session's grants, exactly — as soon as the host answers. Moving a project to another
host takes every grant along, including the ones you revoked.

A host whose background session host was installed by something else — Rindabox's Ansible, say,
or by hand — is never upgraded, disabled or cleaned up from this Mac. When it is compatible
Threading simply uses it; when it is not, **Settings ▸ Remote Hosts** shows **Managed elsewhere**
and names the installer to upgrade it with.

Only you decide who may write. **Grant access…** in the Mail section lets an agent on another
host — one address, or a whole host as `<host>/*` — leave mail for this chat (**Can write**) or
also start it when it is not running (**Can write and wake**, which spends its usage); click a
grant to revoke it. **Add contact…** names an address so the chat sees it in its directory.
Every change asks first, and agents cannot make them. A chat woken by mail starts in the
background with a one-line notice — never the message itself; a dormant terminal session hears
about its mail when it next starts.

Codex users approve Threading's hooks once more after this update: the mail notice adds entries
to `hooks.json`, and Codex asks again for any changed hook file.

## Git Review

**View ▸ Git Review** (Cmd+Shift+R) opens a Review tab in the display panel: a native diff
viewer for the selected session's checkout, so you can watch what an agent is changing
without leaving the terminal. You can stage and commit from it; **discarding is deliberately
not offered** — everything the pane can do is reversible by the control beside it, and
throwing away a change an agent just made is not.

Hovering a file's header line reveals two quick actions beside its name: **copy the file's
path**, and **open the file** in the app you last opened something in — the same one-press
open as the header's split control, landing at the first line the diff changes. The row's
right-click menu keeps the full set: the **Open in ▸** app list, **Reveal in Finder**, and
**Copy Path**. A file the comparison deletes offers neither, having no working copy to act on.

**View ▸ Jump to Review File…** (Cmd+J) opens a filter over the files the comparison changed,
with the keyboard already in it. Type any part of a path and press Return to go to the top match;
Escape closes without moving. The folder button beside it keeps the same tree open as a rail
alongside the diff, where clicking a file jumps to it.

### Pull and merge requests

For a checkout whose `origin` is on GitHub.com or GitLab.com, Git Review also shows the current
branch's pull or merge request, draft/review state and checks. Its main button always takes one
explicit step: push the branch, create its change request, push a newer head, or open the existing
request. Uncommitted changes are named and stay local. GitLab nested groups are supported;
self-hosted GitLab is not yet supported and is reported as unavailable rather than being mistaken
for GitLab.com.

The creation rule belongs to the repository. Choose it from the project's secondary-click menu
under **Pull Requests** or **Merge Requests**, or from the policy chip in Git Review; linked
worktrees share the same setting. **Review before publishing** is the default and opens an
editable title/description sheet. **Draft with Codex** can fill that sheet, but Codex cannot
submit it — only pressing the provider-named **Publish** button does. Repositories can instead
make an explicit Create press publish a draft or ready request directly, or allow pushes without
ever creating one.

For GitHub, Threading uses the sign-in chain shown in **Settings ▸ GitHub**. Without an API sign-in
an interactive create opens GitHub's prefilled compare form in the browser; it does not attempt an
anonymous write. For GitLab, install the official `glab` CLI and run `glab auth login` for
GitLab.com. Threading asks `glab` to make authenticated API requests without reading or copying its
token, and does not offer an unauthenticated browser fallback.

### Session Status Card

The menu-like floating card at the session pane's top-right is the **Session Status Card**. It
collects the compact facts worth keeping in sight and routes each one to its detailed surface. For
a git checkout it shows the current branch and uncommitted totals (`+N −M`, untracked files
included), updating live from the same watcher Git Review uses. A clean checkout shows just the
branch; a project that is not a repository shows no Git rows. The opaque themed surface and its
shadow keep the card distinct from the terminal or conversation it covers.

**A chat running in an isolated managed worktree says so on the card's top line**, above the
branch, together with what happens to that checkout: `Isolated worktree · merges into master`,
`· stays for review`, or `· opens a change request` when the draft asked for one. Present tense
means it has not happened yet. Once it has, the line becomes the outcome: `Merged into master ·
worktree removed`, `Worktree kept · not merged into master`, or `Published as #42 · worktree
removed`. If Threading refused to finish — the checkout was dirty, the branch moved, the merge
would not fast-forward — the line reads `Needs attention` followed by the reason, which is the
same reason the toast gave and stays readable long after the toast has gone. Hover the row for
the whole sentence when it is too long for the card.

This is the only place the isolation is visible while you work. A managed checkout has a detached
`HEAD`, so it has no branch for the line below to name, and the row that would otherwise say which
checkout the pane is in is simply absent. Ordinary chats, which run in the project's own folder,
show no such row.

When the branch has a connected GitHub pull request or GitLab merge request, the card adds its
number, title and current checks summary. Either row opens Git Review. It also shows the three
most recent session attachments below a separator; click one to open it in Attachments, or use
**View all N attachments** for the complete chronology. The list remains fixed-size even when a
session has hundreds of attachments.

The usage row gives the selected session's processed-token total and cost when the transcript can
provide one. Cost is labelled provider reported, estimated from the built-in list-price catalog,
or mixed; a `+` means some live or unpriced usage is not in that dollar figure. Click it for the
full receipt in **Overview ▸ Info**: Total, with Main agent and Subagents when work was delegated;
input/cache/output/reasoning; requests, models, price-catalog version and coverage. A child counter that has moved ahead of the
transcript index stays separately labelled **Awaiting index** instead of being assigned a guessed
category or price.

The Subagents row remains brief: working/done counts and their token subtotal. Click it for the
existing **Subagents** pane, which is the detailed agents sidebar: its navigator lists every child
as a selectable row — its name, then role, model/reasoning, progress and tokens/cost on one quiet
line, the delegated task and the latest result — and paints the row whose transcript is open
below. A **Transcript** heading between the list and the rows names that child. A child that
recorded no transcript stays listed but cannot be opened, and says so. A child with no provider
nickname is named after its task rather than after a role every sibling shares.

The card holds more than one destination, so **the pointer says which part goes where**. Every
interactive hover covers the whole cell: branch, totals and review rows open Git Review; the
children row opens Subagents; the audience row opens Sharing; attachment rows open Attachments.
The model line is a reading and remains quiet. Horizontal rules divide built-in sources from one
another and from extension rows.

Extensions can add up to three semantic rows through `session.corner-card@1`. A row may combine a
host-rendered icon, compact text and status. When more belongs behind it, the extension supplies a
disclosure summary and structured detail; Threading owns the menu-like reveal, theme, sizing,
accessibility and action routing, so extensions never inject AppKit controls into the card.

**You can switch the card off.** The header's `▣` button (View ▸ Session Status Card, rebindable in
Settings ▸ Shortcuts) hides and shows it, and the choice sticks across launches. The card fades
out and tucks toward the top of the pane rather than blinking away.

It also **withdraws on its own when the pane gets narrow** — when it would cover more than half
the width, which is where a floating card stops being an annotation on the terminal and starts
covering the output. Widening the pane brings it straight back. That is not a change to the
switch: the button stays lit while the card is away for width, because it reports what you chose
rather than what happens to fit right now. A long branch name makes the card wider, so the same
pane can be roomy for one checkout and tight for another.

The model line names whatever the session is running, including when you never chose one. If you
pinned a model in the composer, or your Claude account's `settings.json` names one, that is what
it says; otherwise Threading reads the model back out of the conversation's own transcript, so a
session left on the CLI's own default still reports it — and a `/model` typed mid-conversation
moves the line the next time the card refreshes. The card says what it knows whether or not your
own Claude status line already prints the same thing, so a line that names the model shows it
twice — once there, once on the card.

**A model or effort you change inside a Claude terminal stays with the chat.** After `/model` or
`/effort`, the chat resumes on your new choice whenever Threading starts it again — after a restart
of Threading, a move to another checkout, or a wake from idle — even if the composer had pinned
another one. For the model the pin is dropped, so the chat follows what `/model` saved; the effort
is kept on the chat, because `/effort` otherwise lasts one session only.

**A bolt at the end of that line means the chat is running in Fast mode.** Standard speed shows
nothing — it is what a chat runs at unless you asked otherwise, so it costs no ink. VoiceOver reads
the state as the word "Fast" in the bolt's place. Only runtimes whose speed Threading sets can show
it, so a Claude terminal session draws no bolt even if its own CLI is running fast.

While the agent is working, that card becomes a live run receipt: the branch gives way to a
working orb, the current **Step n / total** when the agent reports a plan, and the number of
changed files beside the live `+N −M` totals. If Claude is running several task-list items in
parallel, the receipt shows **done / total · active** counts instead of pretending the work has
one current step. Agents that do not report a structured plan still show **Working…** and the
diff totals. The card returns to the branch when the turn finishes.

Native subagent rows use the same structured progress. A selected Codex or Claude child shows
its **Step n / total** (or parallel task counts) beside its live tool/time/token detail, and the
label disappears when that child finishes.

The chip at the top picks what is compared:

- **Uncommitted** (the default) — everything since the last commit: staged, unstaged and
  untracked files together. After an agent turn, this is "what did it do".
- **Unstaged** — working tree against the index, plus untracked files.
- **Staged** — what `git commit` would take right now.
- **Last Turn** — what changed since the agent most recently started working. The baseline
  is captured automatically each time a session goes busy; before the first turn of a launch
  the mode reports that no turn has been recorded yet. If another chat was also working in the
  same folder while that turn ran, the turn's entry says the diff may include changes from it —
  the comparison is still the two points in time, so both chats' edits land inside it. On such a
  turn, each changed file says what can be shown: a file the other chat's edit tools named is
  **claimed by another chat**, one both chats named is **also claimed by another chat**, and one
  nobody's edit tools named is **not claimed** — which may still be an edit either chat made
  through a shell command, since those name no file. Files only this chat claimed are left
  unmarked, and a chat whose runtime reports no per-file edits simply marks less.
- **Branch** — the whole branch against the repository's default branch (where it forked
  from `main`), including uncommitted work.
- **Commits** — the history: a scrolling list of commits with their `+/−` weight, drawn with
  a branch graph down the left edge (a ring marks a merge, a colour marks a lane) and the
  branch, tag and `HEAD` names that point at each commit. Click one to see its full diff, and
  **‹** returns to the list.

Each changed file is a collapsible row — its path, what happened to it (`+` added, `−`
deleted, `±` modified, `→` renamed), and its `+/−` counts. Small files open expanded; click
a row to open or close it. Untracked files appear as all-added diffs, binary files as a
`binary` note. The `+N −M` beside the chip totals the whole diff, abbreviating large values the
same way as the session status card; hover it for the exact counts. Diffs are **syntax
highlighted** for the languages Threading recognises by file extension; a file it does not
recognise renders plain rather than guessed at. A floating **↓** appears while you are away from
the end of a long diff and returns you there; the redundant floating totals pill is not repeated.

Hover a rendered line and a **+** appears in the gutter before its number; press it, or
secondary-click the line, to **Add line to chat** or **Comment on line…**. To speak about several
lines at once, press the **+** and drag down (or up) the hunk: every line the pointer crosses
lights up, and releasing offers **Add lines to chat** and **Comment on lines…** for the whole run.
**Shift-click** another line's **+** to extend to it from the last **+** you pressed, or from the
current selection, which is the way to reach a run longer than the pane. **⌘-click** a **+** to add
a line that is not next to the others (⌘-click a selected line to take it out, ⌘-drag to add a
run); no menu opens while you build the set, and a plain click on any **+** inside it, or a
secondary click inside it, then offers the actions for all of it. Lines with gaps between them are
added to the chat as one reference per run, and a comment on them is asked once and attached to
every run. Selecting text first and
then pressing the **+** inside it, or secondary-clicking inside it, speaks for the selection too.
Either way the targeted lines light up whole, so what is highlighted is exactly what the comment
will quote. The staged receipt keeps
the file path, the line number or range, and the line text together. The file row's own
secondary-click menu offers the same pair for the complete file. The comment box repeats the
target as a small diff with surrounding lines, and highlights every selected line rather than
only the range's first anchor. In the comment box, Return parks it above the reply box and ⌘Return
sends it immediately; a session running its agent in a terminal is pasted the same thing instead.

**A changed image opens too.** A row whose binary file is a raster image (PNG, JPEG, GIF,
WebP, HEIC, TIFF, BMP, ICNS) says `image` instead of `binary` and expands into the same
interactive comparison the display panel's Compare tab uses — wipe, fade, difference, side by
side, and the button that opens it at the window's size — with each side titled for the mode's
endpoints (`HEAD` against `Working Tree`, a commit against its parent, and so on). An added or
deleted image shows its one existing side, which is a picture rather than a comparison: no mode
chip, and nothing to open larger.
Image rows never open automatically; the pictures are read only when you expand them.

### Staging and committing

Two modes offer staging, because only their diffs are measured against the index:

- In **Unstaged**, each file row carries **Stage File** and each hunk a **Stage**.
- In **Staged**, the same controls read **Unstage**, and a composer at the top of the list
  commits what is staged — Return sends, Shift-Return breaks the line. Your message survives
  the pane re-reading itself, so staging more while writing one does not lose it. A ✨ beside
  the composer **drafts a message for you**: one short read-only Codex run over the staged
  diff, written to match the voice of your recent commit subjects. The draft lands in the
  composer for editing — nothing commits until you send it. Offered when a Codex login
  exists; the run uses your default account's usage, which is why it only ever runs when
  clicked.
- **Uncommitted** offers **Stage File** only: its diff is measured from the last commit, so
  it can speak about whole files but not about individual hunks.
- **Last Turn**, **Branch** and **Commits** stay read-only.

If the agent is running a git command at that moment, the write can lose the race for the
index; the pane says so in one line and the action can simply be repeated.

### Refreshing

The tab **watches the checkout** and re-reads a moment after the writes stop, so an agent's
edits appear without being asked for. Your place is kept: the scroll position holds, and a
file you opened or closed by hand stays that way. The ↻ button re-reads on demand, and a
session that stops working refreshes too. Paged-into history and an opened commit are left
alone — they do not change under you, and re-reading them would only lose your place.

Like every display-panel tab it belongs to its session: each session keeps its own review, in
its own mode, restored across relaunches.

Reads use git's `--no-optional-locks`, so watching a checkout never contends with the agent's
own git commands. Staging and committing do take the index lock, since a write cannot avoid
it — which is the one case that can report "the index is in use".

## Find

**Cmd+F** starts in the visible surface when it supports Find, and otherwise opens Search
Everywhere. **Cmd+Shift+F** opens Search Everywhere directly. Choose **Project** or **Everywhere**
to find a chat by its current name or a previous name. A historical-name result shows the current
chat title with **Previously …** underneath; Return opens that same chat in its current project.
Equally good current-name matches rank first, then historical matches by when that name was last
visible. Archive/restore and app relaunch preserve the history. Threading keeps the 64 most recent
distinct previous names, up to 512 UTF-8 bytes each; history starts being recorded with this version.

- **Cmd+F**: open contextual Find or Search
- In Browser and Git Review, **Enter / Shift+Enter** selects the next / previous match
- **Esc**: close Find
- Git Review searches file paths, displayed hunk headings, and the diff lines the pane can reveal
- The counter shows "N of M"; an exceptionally large result set shows `M+` after the first
  10,000 navigable matches

## Inspect Mode

For pointing at the interface itself — when you want to tell an agent (or a person) *which
element* or *which spot* you mean, with a report you can paste straight into a conversation.

**View ▸ Inspect…** (**Cmd+Option+I**) turns it on. A crosshair appears and the most specific
view under the pointer is outlined live, with its class name and size in a badge. From there
the gesture and the modifiers decide what gets captured — there is one command, not one per
kind of capture:

- **Click** captures the outlined element.
- **Drag** rubber-bands a rectangle and captures it. Nothing is detected while you drag: this
  is for a gap, a misalignment, or the middle of a terminal that is one view however much it
  draws. The outline stays up until the drag is unmistakable, so a click that slips a little
  is still a click.
- **Hold Shift** and nothing is detected at all. Guides follow the pointer across the window
  and a click records the exact spot.

**Esc** backs out, and invoking the command again cancels. A capture ends the mode.

The corner of the overlay lists every control, and the one you are holding is the one drawn
brightest — so the hint is also a readout of what is currently on. It moves to another corner
rather than covering what you are pointing at, and if a drag leaves it nowhere to go it fades
in place instead of chasing you around the window. It is **not** in the captured screenshot:
it explains an overlay nobody reading the filed issue can still see.

> If you had **Inspect Geometry** on **Cmd+Option+Shift+I**, that chord still opens freeflow.
> Nothing special-cases it — the command reads the keyboard, and invoking it that way arrives
> with Shift already held.

### Hierarchy and spacing layers

While an element is outlined, two more modifiers add layers to what is drawn. They are
independent, so either or both can be held, and the hint in the corner says so. Neither does
anything while Shift is held, because there is no element to layer onto; the hint greys them
out to say so.

- **⌃ (Control) — hierarchy.** Every ancestor of the element is outlined too, each in its own
  colour, with a numbered chip at its top-left corner and a key in the opposite bottom corner
  mapping each colour to its class and size. Only the element itself is filled; the ancestors
  are outlines, so an eleven-deep chain stays a hierarchy rather than a wash. The element
  needs no chip — its badge is drawn in its own colour instead, which is what ties it to the
  first row of the key.
- **⌥ (Option) — spacing.** The gaps around the picked element are measured: a dashed line
  with the number of points on it, in the parent's colour. Flush edges are left unmarked — a
  `0` on all four sides of a fitted view says nothing — and a child that *overflows* its
  parent is reported as a **negative** number, which is the one measurement here that is a
  bug on its own rather than a value to judge.
- **⌥ alone** draws the element and the one level outside it, which is the common question
  ("why is this inset like that") without the whole chain.

**The drawing measures one thing; the key measures all of them.** A 14pt sidebar icon sits
eleven levels deep in a real window, so measuring every pair on the canvas puts twenty-eight
numbers around one icon and loses the four that were asked for. Only the picked element's own
gaps are drawn. Every other pair is listed in the key as text (`4 in 5 · leading 4 ·
trailing 32 · top 5 · bottom 5`), where a line costs nothing and covers nothing — which is
also what makes the measurements legible no matter how small the element is.

Numbers that will not fit in the gap they measure step outside it, and a hairline **leader**
runs back to the gap they came from, so a displaced number still says what it belongs to.

A run of views sharing one rectangle — a wrapper that exactly fills its parent — counts as
**one level with several names**, shown as `NSStackView = NSView`. Two outlines on the same
pixels would claim there are two things to look at when there is one. In practice this is
what keeps a real chain readable: the terminal's eleven views collapse to four rectangles.

Whatever is held at the moment you click is what the screenshot shows *and* what the report
text describes, so the legend, the colours and the measurements all arrive in the pasted
markdown. The on-screen key folds if the window is too short to hold every row; the report
always lists them all.

Every capture opens a report sheet holding a screenshot of the whole window with the capture
marked, and the report text:

- Element reports name the view's class, its frame, the view chain above it, and the view
  controllers responsible — the names a conversation about this codebase already uses. If a
  layer was held, they also carry the colour legend (`Orange · 1 · RowView · 372×64 at
  (24, 180)`) and the measured spacing per parent, so the colours in the screenshot can be
  named by anyone — or any agent — reading only the text.
- Point and region reports give the geometry twice: in window coordinates (bottom-left
  origin, what AppKit code speaks) and from the top-left (how anyone reading the screenshot
  counts).
- Every capture closes with what the app was wearing when it was taken: version, build and
  macOS; the app theme with the appearance it resolved to; whether the window is wearing the
  theme's own frame or the native one; the window's size, backing scale and fullscreen state;
  the terminal in view — its palette, the scope that chose it, and the font it is set in; your
  text size, and any chrome font, display accommodation or interface language that differs from
  the default. A row is clipped
  under one theme and correct under three, and two controls overlap only at the largest text
  size — none of which the picture on its own can say. The scale is there because the report
  speaks points while the PNG beside it is pixels.

  **A theme you made and named is reported as `custom`, never by name.** A capture can travel
  to a public issue tracker, so everything in this block is a choice from a fixed list rather
  than words you typed.

Above the captured details is the **description**: whatever you type there leads the copied
text and the filed issue, so "make this padding smaller" arrives above the evidence for it. It
opens several lines tall — **Return adds a line, ⌘Return submits the issue**.

Click the screenshot preview, or focus it and press **Space**, to inspect the capture at full
size. The media inspector supports pinch or **⌘+**/**⌘−** to zoom, dragging to pan, and
double-click or **Z** to switch between Fit and 100%; **Space** or **Escape** returns to the
report.

Two things to do with a capture:

- **Copy Report** puts the text on the clipboard as markdown. The screenshot is referenced by
  its file path (saved under the temporary directory), because a path is the one form of an
  image the agent CLIs can act on — so the pasted report lets an agent read the hierarchy *and*
  open the picture.
- **Submit Issue** files it on Threading's GitHub, labelled `bug`, using whichever GitHub
  sign-in this Mac has (Threading's own connection, `gh`, or your git credential helper — see
  **Settings ▸ GitHub**). The issue opens in your browser when it is created, and **the
  screenshot goes to the clipboard so ⌘V adds it to the issue**. GitHub's API takes markdown
  and nothing else — image upload is a browser-only endpoint — so that keystroke is the whole
  of the manual part.

  With no sign-in at all, Submit Issue opens GitHub's own new-issue form with the title, body
  and label already filled in, and your browser session files it.

The screenshot is taken from Threading's own view tree, so it needs no Screen Recording
permission and can never include another app's window. The one honest gap: content another
process draws — a web page in the display panel — may appear blank in it.

## Appearance

### The composer's activity ring

Under the System theme, the prompt box — both the opening composer and a conversation's reply
box — carries a quiet breathing ring while any agent in the app is working. One working agent
lights it at 30% strength; each additional agent adds 10%, capping at full. The ring is
monochrome, and turns colorful while any working session runs at its provider's highest
reasoning effort (Claude's Max, Codex's top catalog level, and so on). It is purely
decorative: it takes no clicks, appears in no accessibility tree, and under Reduce Motion it
holds a static glow instead of breathing. Styled themes — the retro chromes especially — do
not show it at all. Requires macOS 14.

### Sidebar
- **Cmd+Ctrl+S**, or the toggle button at the left of the header: show/hide the sidebar

Agent and project rows stay visually quiet: their lower edge is no longer an activity strip and
hovering them only shows the ordinary row information. Open **Overview ▸ Activity** in the display
panel for the repository map, recent action ribbon, work counts, and exact filesystem hierarchy
for the selected agent. The map stays a fixed visual size even in very large projects, and new
collect in a stable end cell rather than rearranging the existing file layout.

### Text and terminal size

- **Settings ▸ Themes ▸ Fonts ▸ Text size** scales the app's semantic type immediately,
  including conversations, Settings, and UI rendered by extensions. It keeps the hierarchy
  between headings, body copy, captions, code, and aligned numbers rather than assigning one
  point size to everything.
- **Cmd++** / **Cmd+-** increases or decreases the active terminal's font size.
- On iPhone, pinch the TUI terminal to change its font size. The chosen 9–24 point size is saved
  on that iPhone; **Cmd++** / **Cmd+-** and VoiceOver actions reach the same setting.
- **Settings ▸ Terminal ▸ Font** sets a profile's terminal family and size. Terminal text stays
  independent from app text so a dense shell and a comfortably readable interface can coexist.

### Full Screen
- **Cmd+Ctrl+F**: toggle full screen
- **Double-click the strip along the top of the window** — beside the traffic lights, over the
  sidebar, or anywhere across it that isn't a control — to fill the screen, and again to put the
  window back. It does whatever **System Settings ▸ Desktop & Dock ▸ "Double-click a window's
  title bar to"** is set to, including nothing at all.

### Themes

Fresh profiles start with **Threading**, the adaptive product theme: warm paper in macOS light
mode, navy in dark mode, and the native macOS title bar in both. It follows the Mac's current
appearance automatically. **System** remains the unstyled macOS-colour option in the picker, and
an explicit choice you already made is never replaced by the new default.

In **Settings ▸ Themes**, the two buttons beside the **App theme** picker act on the theme it
names: the first duplicates it into an editable custom copy and switches to that copy, and the
trash deletes it. Only custom themes can be deleted; deleting the one you are using switches the
app back to Threading.

Open **View ▸ Current Theme**, or pick **Current Theme** from the `+` in the display panel beside
a conversation, to inspect the app chrome that is active now. It opens in that panel and stays
open as you move between conversations — it belongs to the app, not to one chat. The page shows
its light/dark variants, material, sidebar treatment, paired terminal colours, and the semantic
colour roles the app actually reads. Built-in and extension themes are shown at full strength but
locked; **Duplicate to Edit** creates and applies a custom copy in one step. A custom theme's
colour changes repaint the open window immediately.

When the active theme comes from an enabled extension that has settings of its own, the page shows
them under **Theme Options**, right below the theme — for example a rain overlay's **Perimeter
comets** switch or its density. They are the same settings as on the extension's own Settings
page, with the same controls: change one in either place and the other follows. Options that only
change how the theme's animated layer draws take effect on its next frame, without the extension
having to do anything; the section's **?** names the extension they come from. A built-in or
custom theme, or an extension theme whose extension declares no settings, shows no Theme Options.

Sidebar symbols and agent marks automatically adjust low-contrast template colors against their
background, including custom-theme selections. Photos and other full-color artwork keep their colors.

The **Tune** section offers particle density, speed and opacity; gradient drift and its cycle;
picture opacity; terminal glow radius and opacity; title morph style; natural or tinted identity
marks; and panel/control corner radii. Controls are enabled for the blocks the theme states;
corner radii stay locked on a hard-bevelled theme, whose corners must be square, and particle
opacity stops at 60%, the most an ambient field ever draws. Each reading shows its unit — percent,
×, seconds or points — with your decimal separator. A drag previews immediately and saves one
validated change on release; if an agent or another window changes the theme mid-drag, their
change wins and the rest of the drag does nothing. Releasing a picture or particle opacity checks
the picture under your text and, if labels would be hard to read, suggests a lower opacity below
the colours. Choosing another title morph style keeps a scramble's alphabet for when you come back
to Scramble. Duplicate a built-in theme to make these changes.

A theme can also put a wash or a picture under the app's panes — the display panel beside a
conversation, the browser, Git Review, the audit, the settings subpages — the same surfaces a
theme's dot or grid pattern already reaches, with the pattern drawn over it. Cards, controls,
the terminal and the sidebar keep their own grounds; the sidebar has its own gradient and image,
set separately. An agent sets it through the same tools as everything else in a theme
(`material.backdrop`), and every stop of a wash has to keep the theme's text readable, so a
theme cannot wallpaper you out of the app.

A custom gradient can also drift slowly. Ask your agent to add
`gradient.drift: {"duration": 24, "distance": 0.12}` to the theme's `material.backdrop`;
the same gradient and movement reach the iPhone's themed screens. The Mac sidebar can use its own
`sidebar.gradient.drift`. Duration is a full cycle in seconds (8–120), and distance is the
fraction of the gradient it travels (0.02–0.25). Replacing the gradient without `drift` makes it
still. Reduce Motion and Low Power Mode keep the colors but stop the movement, and hidden
screens stop animating. The paired iPhone can show bounded copies of background pictures,
particle sprites and the mascot. Downloaded pictures remain available offline; missing
pictures leave the theme usable, and photograph opacity is capped on the phone for readability.

On iPhone, **Settings ▸ Theme motion** controls movement locally. **Workload reactions** and
**Reaction strength** (0–200%) let dashboard activity quicken the drift and particles. These do
not change the Mac's settings. Reduce Motion and Low Power Mode still apply; with either, or
with Theme motion off, a renamed chat crossfades instead of morphing. Navigation chrome
can follow the theme's system typeface (including rounded, serif and monospaced), while message
bodies keep their readable default. Themes can also supply working words, decoding chat names
and tinted agent marks. Account pictures and colours you chose keep their appearance.

A theme can have a **character**, too — ask your agent for one and it can give a theme any of:

- **Its own particles.** Small pictures — paw prints, hearts, a little sheep — that the theme's
  drifting fields, its arrival and its moments draw instead of bubbles or snowflakes.
- **A mascot** standing at the foot of the sidebar, under the list. It changes pose with what
  your agents are doing: resting when nothing runs, idle, working, looking up when a chat needs
  you, and celebrating for a moment when a turn comes back. The list keeps room at its foot so
  the last row always scrolls clear of it. On the paired iPhone the mascot stands on the bottom
  **New** button the same way, with the chat list scrolling over it; the theme's logo stays on
  the Mac.
- **Moments.** When a turn finishes, the theme can answer with a sound of its own. When a chat
  starts waiting for you, it can add a short shower of its particles too. A finished turn never
  gets a shower: turns finish all day, and confetti on every one is too much, so the mascot's
  celebration in the sidebar is its only picture. One moment plays at a time, then the theme
  stays quiet for a few seconds, so several agents finishing together are answered once.
- **Words.** The word a native chat's status line shows while a turn runs ("Herding…" instead
  of "Thinking…") and the invitation in an empty new-session composer. Status words such as
  "Waiting for your answer" always stay the app's own.
- **A welcome.** The new-session composer (⌘N) can wear the theme: a backdrop across the whole
  pane (a wash, a picture, drifting particles), the theme's logo or mascot above the greeting —
  or nothing — at any size from 16 to 160 points, the theme's own greeting lines in its own
  type and colour, and a smaller caption under them. A line can name the time, the date, the
  part of the day, the project, your first name and how many chats are working or waiting, and
  can be kept to some hours, weekdays, months or dates; a line showing the time keeps time while
  the composer is open. A line can also show something an installed extension reports, written
  `{fact:KEY}` — this project's CI status, its open reviews, the weather — worded by Threading
  and updated in place while the composer is open; until the extension reports a fresh value, or
  once it stops (after 15 minutes without a new one), that line is simply not shown. A theme can
  keep Threading's own greetings in the mix, and when none of its lines fits the moment
  Threading's greeting appears. Soft veils in the theme's background colour can sit behind the
  greeting and the message box so busy art never sits straight under the words. The chips, the box and the buttons stay where they always are, a greeting is picked
  when you arrive and changes only when the theme's words do, and a manager's brief stays
  Threading's own. A greeting too long for one line wraps, up to three lines.

  The paired iPhone's new-chat screen wears the same welcome: the backdrop, the mark, and a
  greeting and caption picked on the phone's own clock (your name appears there only on your own
  phone, never on a guest's; lines showing an extension's report stay on the Mac). The screen's
  own hint stays beneath it. An agent can see a theme's welcome before applying it: the theme
  preview draws it under each window.
- **A Dock icon** made from the theme's logo, drawn on the theme's own plate and filling it. If
  the logo would disappear into the plate — a dark logo on a dark theme — Threading draws a thin
  rim around it in the theme's text colour so the app stays easy to find. The logo at the top of
  the sidebar gets the same rim when it would vanish into the header.
- **Pictures pinned to an edge.** A sidebar or pane picture can stand on the bottom edge (or
  any edge or corner) at any window size, rather than always being centred.

**Settings ▸ Motion ▸ Theme animations** stills all of it, and Reduce Motion always does; the
mascot still changes pose, since that tells you something. **Theme sounds** turns a theme's
sounds off. They only play while Threading is in front and never while every sound is
silenced; outside the app, your notification sounds answer as before.


The page stays live while an agent works too. You can say, for example, “Use Threading's
app-theme MCP tools to make my current theme warmer and soften the sidebar.” The agent can inspect
the active document with `get_app_theme`, duplicate and activate a locked source with
`duplicate_app_theme` and `apply: true`, then patch the editable copy with `update_app_theme`;
accepted changes appear in the open editor as they happen.

**How far a theme goes.** A theme has four layers: colours (*palette*), shape, type and controls
(*material*), its own window frame (*chrome*), and personality — sounds, a transition, words, a
mascot (*character*). Name a look or a world — “make it look like Windows XP”, “a submarine
control room” — and the agent is told to build all four; ask for colours and it changes the
colours. Say only “make me a theme” and it asks you how far to go. Every theme it creates or
updates comes back with a report of which layers it states, so a recolour cannot pass for the
whole look.

A theme can also borrow a shop app's furniture rather than a period desktop's: pop-ups, menus,
alerts and toasts cut as coupons with scalloped sides; a glossy title bar with round window
buttons; round checkboxes; striped progress bars; a bright pill-shaped scrollbar; text fields
and the message box outlined like a search bar; and counts and branch labels set as tilted
price stickers. Ask an agent for any of them, or for a look that needs them.

Configure terminal palettes in **Settings > Themes**:
- 16 ANSI colors (8 normal + 8 bright)
- Text, Bold Text, background, cursor, and selection colors
- **Bold Text** is what a heading drawn in bold with the terminal's own text color uses, the
  same setting Terminal.app calls Bold Text. Bold text that picks an ANSI color keeps that
  color's bright variant instead, so a bold red stays red
- An optional **glow**, a soft halo beneath the text in each color's own ink, like an old CRT.
  No built-in palette has one. **Current Theme → Tune** adjusts the app theme's glow radius and
  opacity separately for light and dark appearances; an agent can also edit a terminal palette.
  Underlines, backgrounds and images do not glow, and a cell with its own background covers the
  halo around it. Live terminals blur the halo on the GPU. The paired iPhone draws the same
  glow and turns it off in Low Power Mode
- Import themes from Terminal.app (.terminal files)
- Export themes as JSON
- Duplicate and customize built-in themes (built-in themes are read-only)
- Live preview with sample output

**Use as Default** sets the theme every terminal uses unless it has been given one of its own.

#### Per-project, per-session and per-terminal themes

A theme can be set at three levels, and the narrowest one wins:

| Scope | Where to set it | Applies to |
|---|---|---|
| Session | The session row's `⋯` menu, or right-click ▸ **Theme** | That one terminal |
| Standalone terminal | The terminal row's `⋯` menu, or right-click ▸ **Theme** | That terminal |
| Project | The project row's `⋯` menu ▸ **Theme** | Every chat or terminal shown in it that has no theme of its own |
| Default | Settings ▸ Themes ▸ **Use as Default** | Everything else |

Each menu's **Inherit** item clears that level's choice and names what it falls back to, so
"Inherit (Ocean)" means removing this choice leaves the terminal on Ocean. A theme with no
choice anywhere follows the default wherever it moves — the level is remembered as *inherit*,
not as a copy of whatever was current at the time.

**Follow App Theme** is the other way to not choose, and it is a different one. Inherit takes
whatever the *next level out* says; Follow App Theme takes whatever the **app theme** says,
using the terminal palette that ships with each style — Cyberpunk's neon, Bauhaus's primaries,
Art Deco's brass — and moving whenever you switch chrome. It is a real choice, so it beats the
levels outside it: a session set to Follow App Theme keeps following the chrome even if its
project names Solarized. Under the System theme it also tracks macOS light and dark.

**Out of the box the default is Follow App Theme**, so with nothing chosen anywhere, switching
app theme moves the terminals too. If you have used Threading before and your terminals stay put,
you have a saved profile holding the old fixed palette — pick **Follow App Theme** once in
Settings ▸ Themes ▸ **Use as Default**.

Deleting a theme leaves anything using it inheriting again. Renaming one keeps them.

#### When a program's own color vanishes into the theme

A program can choose the color it prints in, and its choice can land on the palette you are
using: bright white on a white background, or a grey four steps from the grey behind it. The
text is still there, and it is still exactly the color that was sent — you simply cannot read it.

When that happens to text that is actually on screen, a band appears above the terminal. It
quotes the run that went missing, names both colors and how far apart they are, and shows the
two of them side by side under **As drawn** — which is usually the moment it becomes obvious that
they are the same color, since the sample goes as blank as the text did. **Change Theme…** opens Settings ▸ Themes; the other fix belongs to the program, which
can print in the terminal's default foreground (ANSI 39) and let the palette choose a readable
ink. Threading never rewrites the color: doing that would corrupt output and hide the real
configuration problem.

Dismissing the band is remembered for that exact pair under that exact theme, so the same prompt
does not ask again in every tab — while a different theme, or a different pair, is a new question.

Sessions shown as a conversation rather than a terminal are drawn in the system's own colours;
a theme sets only the backdrop behind them.

**The theme list is grouped.** Settings ▸ Themes ▸ **App theme**, and the same picker on the
Current Theme page, file the catalogue under headings: System and Threading first, then **Design
styles**, **Palettes**, **Classic desktops**, **Classic software**, and **Seasonal** — followed by
a section per extension that ships themes, and your own copies last. A heading is a label rather
than a step: nothing moved into a submenu, so every theme is still one press away. It is also
what freed the rows to be plain names, since where a theme comes from is now said once over the
group instead of on every line.

**Some themes are a palette rather than a look.** Pure, Cappuccino, Solarized, Nord, and
Dracula keep the app's modern shape and spend their identity on colour: Pure is a true `#FFFFFF`
ground by day and a true `#000000` ground by night rather than the system's greys, with colour
reserved for the terminal; Pure, Cappuccino and Solarized adapt with macOS light and dark
(set macOS to Dark to keep Pure black all day); Solarized, Nord, and Dracula ship the
community schemes' exact published values, chrome and terminal palette alike, so a terminal set
to **Follow App Theme** gets the real sixteen colours.

**Some themes take over the whole window frame.** Windows 98, Mac OS 9 Platinum, Mac OS X
10.0 Aqua, Mac OS X 10.4 Tiger, BeOS R5, OPENSTEP 4.2, IRIX Indigo Magic, Amiga Workbench 3.1,
Classic Player, and TUI replace the
native macOS titlebar with their own furniture. That includes more than colour: their window
buttons, title texture and placement, square or tabbed frame, compact choosers, menus, and
scrollbars use the reference system's own anatomy. Aqua is the early Cheetah appearance with
pinstripes, traffic-light gems, and the famous glossy blue scrollbar; it is separate from the
classic Mac OS 9 theme. **TUI** is the one that copies no particular system: it dresses the
window as a full-screen terminal program, with a box-drawn frame, a header row closed by a
seam, monospaced type throughout, and window buttons that invert under the pointer the way a
terminal marks the cell you are on. Everything still works the way a window does — drag the band to move,
double-click it for your System Settings titlebar action, resize from any edge, minimize to the
Dock, and enter full screen as usual. Switching back to System restores the native frame exactly
as you left it. Custom themes can opt into every one of these frame and scrollbar vocabularies
through the theme tools. Whichever side a theme puts its window buttons on, the close button sits
at the outer corner, where your hand expects it.

**Threading's own theme keeps the native macOS window.** AppKit owns its title bar, traffic
lights, dragging, resizing, full screen, and the user's configured title-bar double-click action;
the adaptive Threading palette begins inside that frame. The historical themes above deliberately
replace it to reproduce their source systems. A custom theme can still request either a native
frame or one of those authored frame arrangements.

**Classic Player supports classic Winamp `.wsz` skins for the window band.** In
**Settings ▸ Themes ▸ App ▸ Classic skins**, choose **Import…**, or drop one or more `.wsz`
files anywhere on the Themes page. Each becomes a custom theme and is selected immediately.
Threading uses the skin's active/inactive title strip and its options, minimize, shade, and close
button pixels; Shade performs the Mac's Zoom/Restore action and Options opens the ordinary window
menu. The rest of the app stays readable in Classic Player's authored dark material—playlist,
equalizer, transport, cursor, and font artwork is not applied to unrelated controls.
The top-left workload analyzer remains Threading's own clean-room display when a skin is used;
the imported archive supplies no logo or equalizer pixels there.

The original archive is not retained. Its title artwork is validated, converted to PNG, and
stored only on this Mac beside the custom theme. Duplicating the theme duplicates that asset;
deleting it deletes the asset. Threading ships no Winamp skin or logo, so use skins you are
licensed to use.

**The Dock icon follows the app theme.** Choosing anything other than System redraws Threading's
icon in that theme's ground and accent — Cyberpunk's neon green on near-black, Bauhaus's red
with its hard printed shadow — and the ⌘-Tab switcher shows the same. The chevron itself never
changes shape, so the app stays findable by silhouette. This lasts while the app runs: Finder,
Spotlight and the Dock's own record keep the shipped icon, and choosing **System** puts it back
immediately. The iPhone app has one fixed icon; iOS does not allow an app to draw its own.

An extension's theme can bring its own icon *mark* — its glyph replaces the chevron, but the
tile behind it is still drawn from the theme's own background, so an extension can never make
Threading's icon look like a different app. A mark that would disappear into that background gets
the same thin rim a custom theme's logo does. A contributed theme without a mark gets the same
generated icon every built-in style does.

An installed extension can offer app themes of its own. They appear in the picker under a
heading carrying the extension's name — "Storm" filed under "Usage Rain" — while the extension
is enabled, and leave with it; if the one you were using goes away, the app falls back to Threading
and records that as the choice. An extension theme cannot be edited in place: duplicate it to make an editable copy,
or update the extension that ships it.

**An extension's theme follows its files.** While the extension is enabled, Threading watches
its theme documents and reloads them the moment they change — so a theme can *live*: an
extension may rewrite its own palette to follow the weather or the hour, and an author editing
a theme sees the window follow each save. An edit that does not validate is skipped and the
last good version stays.

**An extension's decorations can follow its theme.** An extension that ships a theme may also
dress the app around it — a picture or a live surface beneath the sidebar, the display panel or
the composer, an overlay on the window. It can tie those decorations to its own themes: they
then appear only while one of its themes is selected, go the moment you pick any other theme, and
come back with it — on the Mac and on a paired iPhone alike. A copy made with **Duplicate to
Edit** is your own theme: it keeps the colours, pictures and fonts, but not the extension's
decorations. The install review says so when an extension ties its decorations to its themes,
and the extension's details under **Settings ▸ Extensions** show it as **Decorations**.

#### The sidebar belongs to the theme

A theme can dress the **sidebar** beyond its colours: a gradient or an image behind the
project list (tiled as a pattern, or fitted/filled as a picture, at any opacity), its own
logo in place of the Threading mark, and its own wordmark — different text, an installed
font, a size and weight. Every part is optional; a theme that states nothing keeps the plain
themed column with the Threading mark beside the app's name, and under **System** the
sidebar stays the platform's frosted material untouched.

Extension themes ship these in their package (the theme document references image files
beside it), and an agent can author them live through the app-theme tools — asking for "a
starfield behind my projects" or "put our team's logo in the sidebar" is a one-tool-call
change. A gradient that would swallow the sidebar's labels is refused the way an unreadable
terminal palette is; image legibility is left to the author's eye. Duplicating a theme
copies its sidebar images with it, so the copy survives the original's extension being
disabled.

#### Themes that move

A theme can also **move**, and every part of it is optional:

- **Ambient particles** — bubbles rising through the sidebar, snow falling past a pane, sparks
  twinkling, confetti, drifting embers. They sit under the list and never over what you read,
  and Threading keeps them faint (at most 60% strength).
- **A logo that answers you** — a theme's own logo can tilt, wobble, bounce, spin, shake or
  pop when you point at it, press it, or when the app first opens, and give off particles as it
  does: a stream while you hover, a burst when you click, and — if the theme asks — a stream
  that gets busier the more agents are working.
- **A header band** — the top of the sidebar, behind the logo, the name and the **+**, can take
  its own colour, with the name and buttons drawn in a colour chosen to read on it. It ends at
  the header's line, so the rows below keep the sidebar's own background.
- **An arrival** — when you switch *to* a theme, it can play its own transition: particles in
  its colours cross the window, the old theme dims away, the new one appears under them, and an
  optional shimmer of light sweeps across. It lasts at most a couple of seconds and never gets
  in the way of a click. It plays when you pick a theme in Settings, onboarding or the Current
  Theme page, or when an agent applies one — not when the app opens, and not when macOS switches
  between light and dark.

**Settings ▸ Motion ▸ Theme animations** turns all of it off. The theme keeps its look — the
particles become a still scatter, the logo stays put, and switching themes is instant again.
**Reduce Motion** (System Settings ▸ Accessibility ▸ Display) and **Low Power Mode** do the same
whatever the setting says, and moving particles freeze whenever their window is minimised,
hidden or covered.

A custom theme can carry **its own font file** too, for a wordmark in a brand's script or prose
in a period face. The font is available only inside Threading, travels with the theme when you
duplicate it and is deleted with it.

Ask an agent for any of this — "make the sidebar fizz", "have the logo pop when I click it",
"snow when I switch to the Christmas copy" — and it builds it with the app-theme tools. It can
also render a preview of a theme in both light and dark, drawn on sample rows rather than your
own projects, so it can check its work before telling you it is done.

#### Fonts

An app theme states a **typeface** as well as a palette, because the styles these themes are
drawn from do: Newsprint, Art Deco and Botanical are serif, Cyberpunk and Vaporwave are
monospaced, Claymorphism is rounded, and the rest are the system sans. Switching theme therefore changes
what the app is *set in*, not only what it is coloured with, and the change takes effect
immediately in every open window.

Three things deliberately never follow it:

- **Code** — tool output, diffs, paths and commands stay monospaced under every theme.
- **Numbers** in columns keep their aligned digits, so a usage figure does not shift about.
- **The terminal**, which has always taken its font from **Settings ▸ Terminal** instead.

**Settings ▸ Themes ▸ Fonts** overrides all of it with a font of your own:

| Setting | Applies to | Falls back to |
|---|---|---|
| **Text size** | All semantic app and host-rendered extension text | Default scale |
| **App font** | Every part of the app the theme's typeface would reach | The theme |
| **Conversation font** | The thread in a natively rendered session, including its reply box | The app font, then the theme |

Both lists offer every font family installed on the machine, not a curated set. A conversation
font exists for the same reason the terminal has its own: it is the surface you *read*, and a
face that suits an interface does not always suit a page of prose.

Fonts bundled by an enabled extension count as installed here: they join both lists (and can be
named by the extension's own themes) the moment the extension is enabled, and leave when it is
disabled — the setting then falls back one level, exactly as an uninstalled font does.

Choosing a font that is later uninstalled is not an error — the setting falls back one level at
a time, and the picker returns to its inherit row (**Follow Theme** for the app font,
**Follow App Font** for the conversation) rather than claiming a font that is no longer there.

### Profiles
Configure in **Settings > Terminal**:
- Font family and size
- Cursor style: Block, Underline, or Bar
- Cursor blink toggle
- **Keep backgrounds in tune with the theme** (default: on)
- **Agents use the theme's colours** (default: on)
- Scrollback buffer size (default: 10,000 lines)
- **Convert dropped images agents can't open** (default: on)

**Keep backgrounds in tune with the theme.** Some programs paint their own backgrounds in
24-bit colour rather than using the terminal's palette — an agent's diff is the common case,
where the added and removed rows arrive as a green and a red picked for a generic terminal. The
palette has no say over those, so under a strongly coloured theme they land as two slabs that
belong to nothing else on screen.

With this on, those backgrounds are eased toward the colours your palette actually contains and
their colourfulness is capped, so a diff still reads unmistakably as added and removed while
sitting in the theme rather than on top of it. **How light each background is never changes**,
which means text a program drew on it stays exactly as readable as the program intended. Only
backgrounds are affected — text colour and syntax highlighting are left alone — and programs
that use the ordinary palette were already in tune and are untouched.

Turn it off to see exactly the bytes a program sent.

**Agents use the theme's colours.** Claude normally paints its own interface — its accents,
borders and diffs — in fixed colours of its own, so a theme only reached the terminal's
background and plain text while Claude itself looked the same in every theme. With this on, a
Claude chat in the terminal starts in Claude's ANSI colour mode, which draws with the terminal's
sixteen colours: the palette of whatever theme that chat's terminal uses, light or dark to
match. Change the palette later and Claude's colours follow at once; whether it uses its light or
dark arrangement of them is settled when the chat starts or resumes.

It only applies inside Threading — your Claude settings are never edited — and it reaches a
chat that is already open the next time it starts or resumes. Turn it off to keep whichever
theme you chose in Claude itself.

**Convert dropped images agents can't open.** Neither CLI reads a HEIC or a TIFF, so dropping
one on a session left a path in the prompt that looked exactly like a drop that had worked. With
this on, such a file is written out as a PNG first — keeping its name, leaving your original
where it is — and the agent is handed that. It follows the agent: a GIF reaches Claude Code
untouched and is converted for Codex, because only one of them reads GIFs.

Turn it off when the format is the thing you are working on — debugging HEIC handling, say,
where the agent needs your actual file rather than a PNG of it. The shell drawer never converts
under either setting, since a path typed at a shell has to be the path you pointed at.

## Settings

**Cmd+,** opens Settings, and pressing it again closes it — unlike most Mac apps, where
preferences are their own window and Cmd+W closes them. Here Settings is a temporary mode in
this window, replacing the session in the pane and the project list in the sidebar, so the chord
that put it there is what takes it away. The header identifies the mode as **Settings** rather
than making the selected category look like a closable tab; **Done**, **Cmd+W**, and the
**Settings** button at the sidebar's bottom-left all return to the workspace.

Closing it returns you to exactly what it covered. If that was a **new-session composer**, it
comes back untouched — the same agent, account, model and checkout, the same attached images,
and the prompt still half-written — so a trip into Settings to change a default costs you
nothing of what you were composing.

While Settings is active, the header offers no **+**: that button creates a session, and a
preferences page is no context for one.

The search field at the top of the Settings sidebar searches page names and the settings they
contain, not only the visible navigation labels. Searches may contain several words in any
case; every word must match. Extension-provided pages and sections participate with their
localized titles, descriptions, choices, and placeholders, and the query stays in place when
an extension is enabled or disabled.

A typed query shows a **✕** at the field's trailing edge; clicking it — or pressing **Escape**
in the field — clears the search and restores the full page list, keeping the caret where it
was. With nothing typed, Escape passes through as before.

Leaving Settings drops the query too: a search is a question about the visit that asked it, so
the next **Cmd+,** opens on the whole page list rather than on a filter you typed some time ago.

The sidebar filters immediately while you type and shows the results with their paths:
searching *mute*, for example, keeps the **Notifications** row and lists **Silence every sound**
beneath it with its section as a quiet second line. Clicking a page row opens the page as
always; clicking a *setting* opens its page, scrolls straight to that row, and briefly marks
it with the same highlight the search results use, so the answer is the row itself rather
than a page to search again by hand. The results scroll when they outgrow the sidebar. The
page already open in the right pane stays put until you choose a destination, and clearing
the field restores the complete page list. (Pages whose contents are dynamic inventories —
Storage's checkouts, Tools' tool groups — match at page level and open at the top.)

Whenever something is typed, a quiet **Ask AI** button appears inside the search field's
trailing edge — with results and without, because the filter matches words while the setting
you *mean* may use different ones. Clicking it runs a short one-off agent turn on the first
enabled account that is still signed in (Claude Code first, then Codex; the button is absent
without a configured account). The run reads only the
catalogue of Settings pages and their settings, and answers in the right pane with up to four
suggestions, each named by its full path — *Notifications › Alerts › Alert sound* — with one
sentence on why and an **Open** button. Opening a suggestion that names a setting scrolls to
and marks that row, exactly like the keyword results. The run uses your own agent login and
spends a small amount of its usage, which is why it only ever happens on the click — typing
alone never launches anything. It can see which pages and settings exist and their keywords,
never your values.

Opening a suggestion is an ordinary page visit, so **Back** (⌃⌘← or the toolbar arrow)
returns to the suggestions exactly as you left them. Clicking **Ask AI** again with the same
query does the same thing — a held answer is re-shown, never re-bought; only a changed query
starts a new run.

The page list is grouped under five quiet captions — **App** (General, Sidebar, Chats,
Notifications, Keyboard), **Appearance** (Themes, Terminal, Motion), **Agents** (Agents &
Accounts, Companies, Integration, Tools, Usage, Usage Windows), **Access** (Remote Access, Remote Hosts,
GitHub, Workrooms, Privacy), and **System** (Storage, Archived, Advanced, Extensions, then any
page an extension contributes). The Markdown file associations are under **General ▸ Files**.
While a search is typed the captions stand down: a result's geography is the page row above it,
not the sidebar's sections.

Every setting says what it does in **one short line** under its name, so a page can be read at a
glance. Where there is more to know — the caveats, how it works, what it sends where — a **?**
beside the setting's name, or beside a section's caption, opens the rest in a small panel.
VoiceOver reads the full explanation from the **?** button without opening it.

Every page keeps its title, a one-line summary and its page-wide actions in a **fixed header**
above the scroll, so where you are — and, on Storage, how much is reclaimable — stays on screen
however far the page scrolls. Pages that list things rather than settings fold those lists into
**collapsible rows**: each MCP tool group on **Tools**, each installed package on
**Extensions**, each checkout on **Storage**, and each command group on **Keyboard** shows one
header row — its name, its size ("31 tools", "12.4 GB"), and its one control (the group's
switch, the checkout's **Remove All…**) — and clicking the header (or pressing Space/Return on
it) unfolds the detail. On Tools, Storage and Keyboard the groups are rows of one card, so a long
list reads as one section. The fold is remembered for the session, not saved. A state — a grant
on **Privacy**, the connection on **GitHub**, the automation profile on **Tools** — is a small
coloured badge beside the button that changes it. **Archived** shows
the ten most recently archived conversations and folds the rest behind an "older conversations"
row. Its search field finds archived conversations by title or project and includes matches behind
that fold. Archive order is the time you pressed Archive, newest first, rather than when the chat
was last active. Conversations already archived before this version use their last-active time as
the best available initial order. The iPhone's Archived view follows the same order and has the
same title/project search.

Threading follows the language macOS selects for the app, with English as the per-string fallback.
Menus, built-in Settings navigation, commands, and Settings components use the app string
catalog. Extensions carry their own translations and choose the closest language the app
requests; a missing extension translation falls back to that extension's base string rather
than borrowing an unrelated app translation.

### General

How the app itself behaves.

- **Startup** — **Reopen the last session at launch**, and **Bring back at launch**: nothing,
  the sessions that were running at the last quit, or the ones used recently; whatever comes back
  resumes in the background, one at a time, so each is already running when you open it; see
  [Resuming](#resuming)
- **Idle Agents** — **Stop idle agents after** and **Keep idle agents running**, the age window
  and warm-process ceiling used while Threading is open and by the **Recently used** launch
  choice; unfinished, unsafe-to-resume, visible, and remotely viewed work is protected
- **Confirmations** — one switch per prompt, plus **Hidden extension messages ▸ Show All**;
  see [Confirmations](#confirmations)
- **Software Updates** — which builds you receive, and whether Threading checks once a day
- **This Mac** — **Keep this Mac awake while agents work**, and **Shell path**, used by the shell
  drawer (⌃`); agents always launch via your login shell

### Sidebar

What the project list shows and how it orders it.

- **Order** — **Sort sessions by** and **Sort direction**, the same two choices as the sidebar's
  Sort menu; pinned chats stay on top
- **Layout** — **Show five chats per project**, **Group sessions by branch** (see
  [Grouping sessions by branch](#grouping-sessions-by-branch)), **Follow the checkout's branch**
  (an idle session's recorded branch tracks its checkout, however the switch was made; off, it
  keeps the branch it last ran on), **Compact tree**, **Unhide projects when writing in their
  chats**, and **Auto-hide inactive projects** with a configurable day count
- **Names & Icons** — **Name sessions after the agent's own title** (see [Names](#names)),
  **Discover project icons** (see [Project icons](#project-icons)) and **Discover account
  avatars** (see [Icons and names](#icons-and-names))

### Chats

What a new chat starts as.

- **New Chats** — **New sessions use** (the agent the composer opens on; any other can be picked
  there, and a successfully started session makes its chosen agent the new value), **New sessions
  start in** (the permission mode; see [Permission modes](#permission-modes)), and **Claude
  sessions start in** / **Codex sessions start in** (Agent's Setting, Standard, or Fast,
  independently; applies to Terminal and Native sessions on their next launch)
- **Opening Message** — optional standing text sent once with every new chat's first turn,
  before the task, after it, or both; see [Creating](#creating)
- **Attachments** — one **Detect attachments from …** switch per agent, **Include files outside
  the project**, and **Keep the page as it was before each agent action**
- **Isolated Worktrees** — **New isolated worktrees go** **Beside the repository** (the default)
  or **In Threading's folder**; see [Creating](#creating)
- **Scratchpad** — where chats about no project live; **Choose…** and **Use Default**

### Notifications

What Threading makes you hear or see when you are not looking — see
[Notifications](#notifications).

- **Alerts** — **Notify when a session needs you**, one switch per kind of alert, **Alert sound**
  and **Sounds for each alert**
- **Usage resets** — default-on banked-reset and scheduled-window notifications for Claude and
  Codex, plus the minimum window usage (Any usage by default)
- **Terminal Bell** — **Bell sound** and **Sounds for each bell**
- **Silence** — **Silence every sound**, the same switch as the speaker at the sidebar's foot
- **Custom Sounds** — every chat, checkout or terminal given a sound of its own, with **Reset**

### Integration

How Threading plugs into each agent CLI's own configuration. Under **Agents** in the sidebar.

- **Claude Code** — **Report Claude turn and subagent activity** and **Hide Claude's status line
  in Threading terminals** (see [Agent hooks](#agent-hooks)), **Remote Control for new Claude
  sessions**, and **Scrolling in new Claude terminals**
- **Codex** — **Report Codex turn boundaries** and **Skip Codex hook review** (see
  [Codex hooks](#codex-hooks))

### Motion

- **Music-reactive themes** is off by default. Enable it to let themes react to playing audio,
  then choose an **Audio source**: all system audio, or a listed app. All system audio includes
  calls and alerts. The **Live spectrum** preview shows the same eight bands themes receive.
  macOS 14.2 or later and System Audio Recording permission are required; after a refused
  grant, allow Threading in System Settings and press **Retry**. Threading analyzes output
  locally and shares only levels with themes. Capture stops when no visible surface needs it,
  with Reduce Motion, Theme animations off, or Low Power Mode. A theme can adopt the compact
  sidebar analyzer or use the live signals in a custom backdrop; existing themes keep their
  usual presentation until they adopt the feed. App helpers may appear separately, and some
  protected playback may not supply audio.
- **Working indicator** defaults to **Random**, choosing a new orb for each turn without
  immediately repeating the last one. Choose a named orb to use that animation every time. The
  nine named choices are Working, Searching, Solving, Listening, Connecting, Weaving, Composing,
  Breathing, and Shaping. The list shows every orb running side by side, so they can be compared
  without being selected one at a time; Random's row re-rolls each time you point at it.
- **React to agent activity** lets themes and extensions move with what agents are doing —
  streams that quicken, rain that thickens, a pulse when a turn comes back. Turn it off to keep
  that decoration still while everything else stays as it is; music reactions keep their own
  switch, **Music-reactive themes**, and **Theme animations** in Motion still stops all theme
  motion.
- **Reaction strength** scales how strongly every theme and extension reacts to agent activity
  and to music, from 0% to 200% (100% is as each theme designed it). Themes decide *how* they
  react — a logo that fizzes harder while agents work, a mascot's stream, rain that thickens, a
  spectrum that follows the music; this one slider decides how much. 0% holds those reactions
  still without changing anything else, and 200% doubles them, so a half-busy room drives a full
  response. It only changes decoration: working counts, statuses and notifications stay exactly
  as they are, and it never starts audio capture.
- **Chat name transition** defaults to **Theme's Choice**: the transition the current theme asks
  for (a theme can, for example, have names decode from katakana like a film's terminal), or
  **Shape Morph** when the theme asks for none. Choosing a named transition keeps it under every
  theme. Point at a transition in the list and
  its row demonstrates it, morphing between the transition's name and the app's own and back for
  as long as you stay on it — one row at a time, and only after a short pause, so a pointer
  crossing the list leaves every name readable. Every transition can also be
  previewed on the page. It plays wherever a name you are already looking at changes: the
  sidebar row, the page's name in the session header, and project and checkout rows — whether the change
  came from renaming the session yourself, from the agent naming the conversation, or from
  a checkout switching branch. A row being filled in for the first time, or scrolled back
  into view, simply shows its name.

Animation timing is tuned by Threading rather than exposed as another preference, and transitions
honour macOS Reduce Motion.

#### Live plan progress

When Claude or Codex publishes a structured todo or plan during a turn, Threading shows the
current item and its position without trying to read the agent's terminal screen. In Terminal it
appears as its own row in the session status card, below the branch; in Chat it appears in the
small status strip above the composer. Click it to open the full checklist. The row disappears
when the turn finishes, so it is a live receipt rather than a second task database.

The same compact strip appears below the navigation bar on a paired iPhone. Tap it for the full
checklist; long plans arrive in pages while the popover is open. An older Mac, a disabled hook, or
an agent version that writes no structured plan simply shows no strip. Threading never derives a
plan from ANSI output, cursor movement, the terminal grid, or screenshots.

#### Agent hooks

Claude's lifecycle reporting is **on by default**, but optional. **Report Claude turn and
subagent activity** passes hooks through the app-managed `--settings` file made for that session;
it never edits `~/.claude/settings.json`. Switching it off takes effect the next time a Claude
session starts or resumes:

- Terminal Claude launches without Threading's hooks and falls back to interpreting terminal
  output for activity. It cannot discover new terminal subagents or their completed usage.
- Native Claude keeps only the `PreToolUse` hook required for Threading's permission cards.
  Structured native turn and subagent rendering continues through Claude's event stream.
- Subagents already saved with the session remain available when switching surfaces or
  relaunching the app.

Use the off switch if a Claude release or another part of your setup conflicts with a hook. A
running Claude process has already loaded its settings file, so it must be restarted or resumed
before the change applies.

**Hide Claude's status line in Threading terminals** (off by default) blanks the line Claude
draws under its composer — the one your own `statusLine` command produces — in sessions Threading
launches. Inside Threading that line mostly repeats what the app already shows: the status card
carries model, effort and branch, and the toolbar pill carries rate limits. Your other terminals
are untouched — the override travels in the same session-only settings file as the hooks, never
in your Claude configuration. Your status-line command still **runs** on every turn with its
output thrown away, so a command with side effects (such as a usage-caching bridge) keeps
feeding whatever depends on it. Threading's status card shows the same facts either way — it
does not read your line or defer to it. Codex has no user status line, so there is nothing to
hide there. Applies the next time a session starts or resumes.

#### Codex hooks

Codex can report terminal turn and subagent activity too, but only from entries in
`~/.codex/hooks.json` — a file you own, and one another tool may already be using.

Both settings are **off by default** and do different jobs:

- **Report Codex turn boundaries** adds Threading's entries to each Codex account's `hooks.json`.
  Anything already in that file is kept, and switching the setting off removes only what Threading
  put there.
- **Skip Codex hook review** decides how those entries get permission to run. Codex refuses to
  run any hook until its exact text has been approved once, and that approval happens in the
  Codex terminal app — which a session Threading launches never shows.

Leaving the second setting **off** is recommended. Open `codex` in a terminal once, approve the
hooks when it asks, and they work from then on: Threading's entries are written so their text never
changes between launches, so one approval holds.

Switching it **on** means Threading passes `--dangerously-bypass-hook-trust`, which runs *every*
hook in that config folder without review — not only Threading's. Since an agent can write to
`hooks.json` itself, that would let an agent arrange for its own code to run unreviewed on the
next launch.

### Privacy

Every grant Threading can hold from macOS, what each is for, and whether you have given it. The
page is an inventory rather than a checklist — two of the four are expected to read **Not
allowed** on a machine that has never installed an extension companion, and nothing on the page
treats that as a fault. Opening it asks macOS for nothing; it reads the grants that can be read
and says so plainly for the one that cannot.

| Grant | What it covers | How it is asked for |
|---|---|---|
| **Files & Folders** | Reading and editing the files in a project | macOS asks the first time a project in Desktop, Documents or Downloads — or on an external or network volume — is read. A project anywhere else needs no grant at all. |
| **Notifications** | Turn-finished and needs-you alerts | Threading asks the first time a session has something to say. Off in Notifications settings means it is never used. |
| **Accessibility** | An extension companion that drives the pointer or keyboard | You allow Threading in System Settings, then reload the extension. Threading itself never asks. |
| **Screen Recording** | An extension companion that captures the screen | The same. Inspect Mode draws from Threading's own view tree and needs nothing. |

Each row has an **Open Settings** button that goes to that exact pane rather than to the top of
System Settings. The page keeps reading while it is open, so allowing something over in System
Settings and switching back shows the new answer without reopening anything.

**Live usage from your Claude login** (off by default) is the one place Threading will read a
credential that belongs to an agent. On macOS the Claude CLI keeps its sign-in in the keychain,
not in a file, so without this switch the usage pill can only report what the CLI's local caches
happen to say — numbers that can be hours old. Switched on, Threading reads that sign-in and asks
Anthropic's usage endpoint directly: the token goes there and nowhere else, is never stored on
disk, never refreshed, and never logged. macOS asks once per login when you flip the switch —
answer **Always Allow** and it stays silent — and the row reports where things stand
(`On — reading 2 of 3 logins`). A login that is still waiting is named
(`Waiting for access: rinda01`), and an **Allow…** button beside the switch asks for exactly
those — no need to switch it off and on. **Add Login** asks for a new Claude login right after
you sign in, and the command palette's **Allow Keychain Access for Claude Logins…** does the same
for every waiting login. Background refreshes never trigger a keychain prompt: if a grant is
missing, the pill falls back to the caches and its popover offers **Allow…** instead. Switching it off stops the reads
immediately; the keychain approval itself persists until you revoke it in Keychain Access.

**The part worth knowing: agents inherit what you grant Threading.** macOS attributes a directly
launched child process to the app that launched it, and every agent TUI is launched by
Threading. So the files an agent reads are approved against *Threading's* grant, and the prompt you
answer says "Threading" whichever agent actually asked. Allowing the Documents folder once is
allowing it for every agent you subsequently run in a project there. This is how a terminal has
always worked — `Terminal.app` behaves the same for anything you type into it — but it is worth
saying out loud, because the name on the prompt is not the name of the thing reading the file.

Extensions are the exception, and deliberately so. A safe extension is sandboxed and
Foundation-only. A companion executable declares each capability it wants at install time, and
Threading requests only the grants its reviewed capabilities actually cover — so a companion that
never asked for `inputControl` cannot cause an Accessibility prompt.

**Threading warns you before macOS asks.** The consequence of the paragraph above is that a
system prompt can appear out of nowhere: an agent runs `screencapture`, and macOS puts up a
dialog saying *Threading* would like to record your screen — no session named, no command shown,
no reason given. When Threading can see that coming, it says so first, in a sheet that names the
agent, the chat and project it belongs to, and the exact command about to run. **Continue** lets
the command run and macOS ask; **Deny** stops the command, and the agent is told why rather than
being left with an unexplained failure.

This applies to Screen Recording and Accessibility — the two grants Threading can check without
asking macOS for anything — in chats it renders itself. You see it at most once per grant, since
after the first time macOS has an answer of its own. It is not offered as a setting to switch
off: switching it off would restore the unexplained dialog, which is the problem rather than the
noisier version of it. A chat in **Don't Ask** never sees it, because the command it was about to
warn you about is refused anyway. The Files & Folders prompt is deliberately *not* forecast —
macOS offers no way to check that grant without requesting it, so a warning there could only be
a guess, and a wrong guess is an interruption about a folder you approved years ago.

**Software updates.** Once a day, Threading checks for a newer Threading release and checks
installed agent versions. Managed Codex and Claude Code use Threading's signed catalog of supported
versions, which can be updated without releasing a new app. Other managed clients use the versions
tested with this Threading release. Clients you explicitly select from elsewhere are compared with
their publisher's current release. Checks send no account, project or conversation data.
**Update supported agents automatically**, also under Software Updates, installs supported managed
Codex and Claude updates after a background check. It is on by default and requires background
checks to be enabled. Turn it off to review updates before installing. Turn background checks off under **Settings ▸ General ▸ Software Updates**;
**Help ▸ Check for Updates…** still checks Threading when they are off.

**Settings ▸ General ▸ Agent tools** lists Claude Code, Codex, Grok, OpenCode, Cursor and
Antigravity.
**Install…**, **Update** or **Reinstall…** opens the shared installer. It downloads the
publisher artifact approved for that version, checks its checksum and version, then switches the selection. A failed or
cancelled installation leaves the current version selected. Managed clients live under
`~/Library/Application Support/Threading/AgentTools`; their account data stays separate.

**Options…** offers **Use My Installation…** to select and verify your own executable,
**Use Managed Installation** to switch back, **Restore Previous Version** when a previous
installation is available, **Show Installation Folder**, and the publisher's installation guide.
Running agents keep their original executable; restart a chat to use a newly selected version.
Old managed generations are retained so running processes can continue using their files. At
eight retained installations, stop agents using older versions and remove unused generations
through Show Installation Folder before installing again. Each generation's
`.threading-installation.json` identifies its version; `active.json` identifies the selected and
previous generations, which should be kept.

**Check Now** refreshes client health even when background checks are off. Claude's **Model
support** row explains documented minimum versions and links to Anthropic's Model Requirements.
Tool version, account access and provider availability all matter; the model picker follows what
the runtime actually reports. Managed client self-updaters are disabled in Threading so the
version selected by Threading remains in use. An external client keeps its publisher's update behavior.

If an updated client fails, **Options… ▸ Restore & Report…** restores the version tested with
this app and opens an editable issue report. The same action appears for a matching managed
client launch failure. Sending the report is optional. Threading remembers the rejected version
and will not automatically reinstall it; a newer supported version can still update. Existing
chats are not restarted automatically.

Threading application updates use **Sparkle**, only after you agree. Agent update notices open
the managed installer for managed clients; external clients use a visible terminal running the
publisher's update command by its resolved path. A mixed update request handles each kind through
its corresponding path. Package-manager installations may need their package manager's update
command; the publisher's guide explains those paths.

**Which builds you receive.** **Settings ▸ General ▸ Software Updates ▸ Updates you receive**
chooses between **Stable releases** and **Betas and stable releases**. Stable is the default and
needs no action. A beta arrives earlier and may be rough; it comes through the same update sheet
as any other release, and switching back here puts you on the next stable release when it ships.
A copy downloaded directly from a beta starts out receiving betas, so nothing you did not choose
happens either way.

Nightly builds are separate and are not in that pop-up. A nightly is built from every change as
it lands and is versioned by its date, which is a higher number than any release will ever carry
— so an installed nightly always looks newer than the newest stable release, and never offers to
replace itself with one. You join nightly by installing a nightly build, and you leave it by
downloading a stable build yourself and replacing the app.

**Keeping the Mac awake.** **Settings ▸ General ▸ This Mac ▸ Keep this Mac awake while agents work**
prevents automatic system sleep while at least one agent turn is working or waiting for your
answer. It is off by default and does nothing merely because an agent is open at its prompt. The
display may still turn off, and closing a MacBook's lid can still put it to sleep; the switch does
not override either of those macOS behaviours. To keep the Mac reachable from your phone whether or
not an agent is working, use **Keep this Mac awake** under [Remote Access](#remote-access-beta).

When an update is found, the offer appears as a sheet in Threading's own style: the new
version, what you are on, the release notes rendered right there, and three answers —
**Install Update**, **Remind Me Later** (also what Escape means), and **Skip This Version**.
Skip is withheld for a critical fix, since skipping silences every future prompt for that
version. An update found by the daily background check waits until Threading is frontmost
before it says anything. Download and preparation each show a progress sheet — download can be
cancelled, and once preparing starts the sheet says so instead of offering a Cancel that would
no longer work — and the final step asks before the app quits and reopens as the new version.
If the app remains open while installation waits for it to quit, **Help ▸ Check for Updates…**
brings back **Install and Relaunch** so you can try again.
The menu command can also be given a keyboard shortcut under **Settings ▸ Keyboard**.

**Reporting something.** **Help ▸ Report a Problem…** writes a private report without leaving
the app. Pick whether it is a **Problem** or an **Improvement**, give it a title and details, and
press Send; ⌘Return in the details field does the same. Choose images with **Choose files**, or
paste them into the details box, then review or remove their thumbnails. Threading names the
version, build and macOS version that travel with the report before you send. If this build has
no private intake configured, the report and its original images are saved to the local outbox
instead of being presented as delivered.

To report a *visual* problem inside Threading, use **View ▸ Inspect…** instead and send the
capture: the report then carries the view, its frame, the measured spacing and a screenshot
preview.

**Getting help.** **Help ▸ Create Remote Support Report…** writes a file and reveals it in the
Finder. It holds versions, counts, and which OS grants Threading has, together with how many
crashes and hangs macOS itself recorded for the app and which build the most recent crash hit —
no project or session names, no paths, no prompts, and no crash stacks, by construction rather
than by scrubbing. Threading never uploads it; sending it is your decision.

**What is never asked for.** Threading has no analytics and no identifier for your install. It
requests no camera, microphone, contacts, calendar, location or Full Disk Access.
Remote Access asks for the Local Network permission only if you turn on the connection for this
network and let Threading announce itself on it, which is what lets your phone find the Mac after
its address changes. Until then the listener binds to `127.0.0.1`, and a way in you switch on binds
that network's addresses and no others. Answering "Don't Allow" stops the announcement and nothing
else.

The session status card's connected-review and check readings do reach the repository's code
host while that card is enabled: GitHub uses the available Threading, `gh`, or Git credential
(and can read a public repository anonymously), while GitLab delegates to the signed-in `glab`
CLI. Turning the card off stops those lookups. They carry the repository, branch, and revision
needed for the reading; they carry no install identifier and are not analytics.

**Stored credentials** live in your login keychain, never in Threading's own database — the GitHub
connection, paired-owner device credentials, any model API keys you enter, and secrets an
extension stores. Browser-based agent logins stay in the provider's credential store; saved
Claude setup tokens live in Threading's Keychain storage. Account discovery reads which accounts
exist so it can route a session to one. When you enable **Use this Mac's login for remote chats**
for an SSH host, Threading copies the selected login securely to that host's private account
directory. It leaves the Mac's login in place.

Threading runs without the App Sandbox. A terminal that cannot open a pseudo-terminal or launch
your shell is not a terminal, and that is the trade the app makes.

### Accounts
Per-account icons and names, and the limits you draw on your own quota. See
[Accounts](#accounts) and [Your own limits](#your-own-limits).

### Companies
Which accounts share a payer, in what order new work reads them, and whether a chat may switch
between them when one runs out; the projects each company's work comes from, suggestions made
from your accounts' names, and the accounts in no company. Off by default. See
[Companies](#companies).

### GitHub

How Threading reads from GitHub on behalf of extensions — the Checks card, for one. Extensions
never receive a credential: they ask Threading, and Threading fetches with the best credential it
holds, trying each tier in turn:

1. **The app connection** — sign in to your own GitHub App with a device code. Paste the
   app's **Client ID** (from GitHub ▸ Settings ▸ Developer settings; enable *Device flow* on
   the app), press **Connect GitHub…**, and enter the shown code on the GitHub page it opens.
   You choose which repositories the app can see when you install it on GitHub, and you can
   revoke it there at any time. Tokens live in the Keychain and renew themselves.
2. **The `gh` CLI** — if you are signed into `gh`, Threading borrows its token for reads.
   Nothing to configure; the page shows whether it was found.
3. **Your git credential helper** — whatever `git credential fill` holds for github.com.
4. **Anonymously** — public repositories only.

Reads report which credential answered, so a private repository that fails names the fix
("connect GitHub in Settings") instead of failing namelessly. Which origins an extension may
ask about at all is part of that extension's install approval.

### Will it last?
The header pill's popover, and **Settings ▸ Usage**, say how much of each window is spent. When
Threading has watched a window long enough to see a *rate*, it also says where that rate leads:

```
5h  ████████████░░░░░░  62%
7d  ████████████████░░  85%
    7d spent by 19:40 · 8h early · Updated just now
```

The line appears only when the projection matters — when the window will run out **before** it
resets. A window that will comfortably outlast its own reset says nothing, because being told
you are fine is noise.

For Codex this works immediately: it records rate limits into its own transcripts, so Threading
recovers the past week from disk the first time it looks. Claude records none, so its
projection appears after Threading has watched the window for a while.

### Usage
The page has two independent subjects. **Overview** answers where measured tokens and cost went;
**Limit History** answers how each provider window is moving. They stay separate because a local
list-price estimate is not a provider limit and a limit percentage is not a token count.

Overview starts at 30 days and can switch between 7, 30 and 90 days and between **Cost** and
**Tokens**. The total and stacked daily chart lead, followed by provider/billing-route shares,
token and cache totals, project/account/model breakdowns and coverage. The breakdown is a real
table — Cost, Share, Tokens and Requests down labelled columns, the agent's own mark on any row
whose records all came through one runtime — and in a squeezed window the request column stands
down rather than the table scrolling sideways. Coverage remains visible
when an agent source is partial or unavailable. Provider-reported cost wins; otherwise a versioned
exact-model catalog may estimate it. Unmatched tokens remain visibly unpriced, and the page says
that estimates are not an invoice.

Choose **Agents** in the breakdown menu to see who spent it: this Mac's sessions, sessions that
ran on a remote host (billed to that host, not to a Mac account), and each worker on every host
you have connected in **Automations ▸ Remote**, named and placed by host. Workers' figures come
from the host's own ledger and are not added to this Mac's total, so this table's **Share** is of
its own rows. Hosts are read in the background when the page opens (at most every five minutes,
or on **Rebuild**). A host that cannot be reached keeps its last figures, marked *last read …
ago*; a host never read shows dashes, never zero; *older days not read* means the host had more
history than one read takes and only the newest days are complete.

Limit History chooses one account/window and shows its current usage, scheduled reset, projection
when enough history exists, recorded resets and restored pace. A window that cycles too often for
a line to be read — a five-hour window over a month — is drawn as one column per day (per window
over a week, per three days over a quarter) at the highest reading it reached, with the columns
that reached the limit in red; its scheduled resets are counted in **Recorded resets** rather than
ruled through the chart. Once a window's scheduled reset has passed the **Current** card says the
window ended, and a five-hour window's projection card says projection is for weekly windows only.
**Banked resets** is current
inventory for that account: a positive count includes the nearest known expiry, zero says none are
available, and **Unavailable** means the provider reported no count. A banked marker on the chart
is historical evidence that a credit count decreased across a proven early clear; it is not the
same fact as inventory and never means Threading will apply a reset automatically. For a Codex
account with inventory, choose **Use Banked Reset** and confirm the exact credit Threading selected.
If Codex withheld individual credit details, the confirmation says Codex will choose. Threading
re-reads the account after redemption; only then, when every reported current window has headroom,
it releases existing `continue on reset` messages for that same login. It never creates one for a
chat that did not already owe one.

The report is built in the background, deduplicates copied, resumed and subagent responses, and is
remembered between launches. The page keeps the last completed snapshot visible while a rebuild
is in progress; a short strip beside the Overview and Limit History tabs says a scan is running
and how far it has got, so **Rebuild** is visibly doing something. The first build has nothing to
keep, so the chart itself says what is happening instead: which source is being read, how many
have been read, and a bar once the transcripts have been counted. If a scan finds nothing at all,
the chart says so and says what would fill it, rather than drawing an axis for numbers nobody
measured. Claude, Codex, OpenCode and OpenRouter contribute where their supported sources
provide authoritative data; Grok remains explicitly partial until an authoritative token export
exists.

### Usage Windows
When the day's usage window opens. Off until you turn it on; the full explanation is under
[Opening the day's window on time](#opening-the-days-window-on-time).

The page leads with a picture rather than with switches, because what it configures is a
consequence of how a subscription meters time rather than a preference. It draws your working
day twice — once with the window opening when you start, once with it opened early — so the
extra reset and the hour it buys are visible before you decide anything.

Below that: when you start and stop, which days, and which logins may be poked. Each allowed
account says what it is doing right now (`A window is open until 12:00, 3h from now`,
`Waiting until 07:00`, `Standing down: the weekly limit is 84% spent, ahead of the clock`), and
every poke that has actually run is listed with what came of it.

Claude only, and the page says why.

**Quiet Hours & Curfews** lives on the same page: how long before a curfew the wrap-up goes out,
how long after it a running turn is interrupted, the wrap-up message itself (`{time}` is replaced
by the curfew's time), what to do when a session keeps working after three interrupts (notify, or
stop the agent), and the nightly quiet-hours window. A *Tonight* line under the rows states the
plan those values produce — "Wrap-up at 03:50 · held from 04:00 · a turn still running at 04:05 is
interrupted · lifts 08:00" — so the ladder is readable before anything runs. See
[Curfew](#curfew-ending-a-session-at-a-time).

### Storage
Build output your projects can make again, and a button that removes it. Also reachable from a
project's own menu (**Reclaim Disk Space…**), though the page always reports every project —
what is worth finding is usually somewhere you were not thinking about.

Findings are grouped **by checkout**, because that is where the surprise is. A project with six
worktrees has six `target/` directories and six copies of `node_modules`, and only one of them
belongs to the folder you actually open:

```
sonda · SONDA-401-issued-artifact-publisher · 36.8 GB
    target                35.62 GB   Rust build output · cargo build · last written 2 wk ago
    web/node_modules       1.18 GB   Node packages · npm install · last written 2 days ago

sonda · main · 14.6 GB
    target                13.38 GB   Rust build output · cargo build · last written 1 day ago
    web/node_modules       1.18 GB   Node packages · npm install · last written 3 days ago
```

Under each heading is the checkout's full path, so a worktree name resolves to a place on disk
before you remove gigabytes from it. Directories a gigabyte or larger get their own row;
everything smaller folds into a single **"N smaller directories"** line — a codebase collects
dozens of tiny caches, and they used to bury the two directories holding the space. Click the
fold to show them, and **Show fewer** to close it again.

**Xcode DerivedData and build caches in temporary locations are found too.** Threading checks
`~/Library/Developer/Xcode/DerivedData`, `/private/tmp` (also known as `/tmp`), and the per-user
temporary directory. An agent working in a scratchpad under
`/tmp` builds there, and what it leaves belongs to no checkout. Xcode writes an `info.plist` at
the top of a derived data tree naming the workspace it was built for, and that name is what the
page files each finding by:

```
Threading · build caches · 27.1 GB
Left over from deleted workspaces · 14.4 GB
Other build caches and scratchpads · 9.4 GB
```

A cache built for a workspace inside one of your projects appears under that project, sorting
among its checkouts by size. A cache whose workspace no longer exists is left over from a tree
that has already been cleaned up: nothing can rebuild into it and nothing will read it again,
which makes it the safest thing the page offers. A cache built for a workspace that *does* still
exist but is not one of your projects — usually another session's copy of a repository — gets a
heading of its own rather than being called deleted, because somebody may be building in it right
now. Every one of these rows names the workspace it was built for, so two caches of the same
project are told apart.

The standard DerivedData scan recognizes individual caches using Xcode's workspace manifest,
including caches that share a module cache and those retaining only logs or test results. A
folder that lost its manifest is still found when it has Xcode's own hashed name and holds nothing
but Xcode's output folders; Threading ties it to a workspace by recomputing that name from the
checkouts it knows, and marks it left over when that workspace is gone. It does not offer the
whole DerivedData folder, shared caches without manifests, or unidentified folders. Before removing a standard cache, Threading checks its identity and age again. It keeps
caches written or accessed in the last fifteen minutes, and refuses removal while Xcode or its
build services run, or while a program runs from that cache. Close Xcode and let builds finish
before reclaiming these caches.

Known dormant Claude session scratchpads in `/tmp` can also appear. Their contents are not
rebuilt. Active or unknown sessions, arbitrary temporary files, and other agents' unrecognized
scratch layouts are not offered for whole-directory removal.

Every row says what it costs to bring back — the command that rebuilds it — and when anything
inside it was last written. A directory written in the last few minutes is marked **in use**,
which almost always means a build is running in it right now.

Remove one row, everything in one checkout, or everything found. Removals ask first, and say so
if a session is running in the project or if anything about to go was written moments ago.

**The page never makes you wait.** Threading surveys the disk quietly in the background — at low
priority, and never while a session in that project is working — and remembers what it found
between launches. Opening Storage shows what is already known, with a line saying when it was
measured, and refreshes anything stale behind you. **Rescan** re-reads everything now. Temporary
locations ride the same schedule, and are skipped while a session is working *anywhere*: they
belong to no project, so any build in flight may be writing into the tree being measured. Neither
waits more than six hours for a quiet moment, so a Mac where some agent is always working still
gets a fresh reading. That
reading also ages faster than a project's — agents and macOS both clean in `/tmp` — which is part
of why the measured line is there.

**Agents can help, but cannot delete.** With **Settings > Tools > Disk space** on, an agent that
notices the disk is filling can read this same listing and *propose* a cleanup — "these three
worktree build directories are 60 GB and rebuild with `cargo build`". You get a sheet with
exactly what it proposes and why, and nothing happens until you approve. An agent can only
propose paths that already appear in the listing, so it cannot use this to delete anything else,
and it is told to propose rather than reach for `rm` itself. When a Claude session's command fails
while the disk is short, Threading tells that agent so at once — a full disk often shows up as an
unrelated-looking build error — at most once every ten minutes per chat.

This is a list of verified cleanup candidates, not a full disk-usage report. Swap, simulator
data, application containers, backups, Trash and profiling traces can explain space outside
this list. A missing build cache may also mean the scan is stale: an agent can use
`suggest_reclaimable_location` to check up to eight exact paths in the background and add those
that pass the same safety rules.

The sheet is named for the chat that asked, and the directories are grouped under the same
headings this page uses — a checkout, or a tier of temporary caches — with the path segments they
share folded into one line and a size beside each. A long proposal scrolls inside the sheet
rather than hiding anything.

**You are asked once, however many chats propose it.** The disk is one disk, so when it fills
every session hits the same error in the same minute and reads the same listing. A chat proposing
directories that are already on screen in another chat's sheet is answered by your decision there
rather than opening a second one. Approve, and later proposals naming the same directories are
told they are already gone and how much that freed. Decline, and they are told you said no and
asked not to raise it again for the rest of the session — nothing is remembered past quitting,
and a directory that has since been rebuilt is a fresh question you will be asked about again.

**What is never offered.** Only directories that git ignores *and* that a known tool can rebuild
— `target` beside a `Cargo.toml`, `node_modules` beside a `package.json`, and so on. Ignored
files that are not build output are never touched, which matters more than it sounds: your
`.env.local` and your secrets files are ignored too. Anything a repository tracks is left alone
whatever it is called, even if `.gitignore` also matches it.

In a temporary location that rule has nothing to ask: the trees worth finding there have no
repository at all, since an agent's verification copy is made without `.git` on purpose so a
build in it cannot touch your index. The proof there is Xcode's own manifest instead. A derived
data tree carrying one is offered; an agent's working copy of a repository is not, and neither is
a log, a socket, or anything else in `/tmp`, whatever it is called and however large it is.

Safety is checked again at the moment of deletion rather than only when the page was drawn — a
listing you are reading is a listing going stale. An orphan whose workspace has come back since,
or a directory that has stopped being what it claimed to be, is refused instead of removed.

Removal is immediate rather than to the Trash, since space in the Trash has not been reclaimed.
Sizes are measured the way `du` measures them, counting a hard-linked file once however many
names it has — build directories are full of them, and counting each name would promise space
that deleting does not return.

### Advanced
Where Threading keeps what it remembers, sessions that outlive it, and how to start over.

#### Sessions that outlive the app

**Background host** runs each agent in a helper that keeps working while Threading is closed and
hands the sessions back on the next launch. It ships **off**, and there is a reason to leave it off
for now: an agent started by the helper may not inherit Threading's own file access, which is still
being proven. With it off, every session runs inside Threading and ends when Threading quits,
exactly as before.

With it on, **Background Sessions** lists what the helper is holding — the conversation's name, its
project, which agent it is, how long it has been running, and its process id. That list is where a
session that has got stuck with no window is found, and **Stop** beside a row ends that agent; the
conversation is kept and can be resumed from the sidebar. A row that has already finished says
**Ended** and cannot be stopped.

When the helper is not running the list says why instead of showing nothing — it is switched off,
macOS has not been told about it yet, or it is waiting for your approval in **System Settings ▸
General ▸ Login Items**, which is the one case with a button that takes you there.

**Turn off the background host** stops Threading using the helper and removes it from Login Items.
If it is still holding sessions it stays registered and they keep running, because removing it
would end them; the next launch that finds it idle removes it. If the helper does not answer and
macOS cannot confirm that its process is gone, Threading also leaves it registered and tells you,
rather than treating silence as permission to end unseen work.

#### Running the tools from a terminal

Threading ships `threading-ptyd`, the background host, as a command you can run yourself.

`threading-ptyd status` says whether the helper is listening, which build answered, how many
sessions it holds and whether macOS has been told to start it, and it prints the path of the
helper's own log. `threading-ptyd sessions` prints one line per held session: a short id, whether
it is a terminal or a conversation, its process id, how long it has been running, its window size,
whether anything is watching it, and what it is running. Add `--json` to read the same answer from
a script. `threading-ptyd journal` prints the last 50 lines of the log, or however many you ask
for. `threading-ptyd stop <id>` ends one session, named by the first few characters of its id, and
refuses rather than guessing when those characters reach more than one. `threading-ptyd help`
lists all of it.

`threading-ptyd attach <id>` follows **live output**, read-only. It skips buffered history, so the
screen can initially be blank. Add `--input` to type into the agent, and `--resize` to also use
your terminal's size. Input and size are shared with any connected Mac; there is no exclusive
owner. Press **Ctrl-]** to detach and leave the agent running. Interactive input requires a local
terminal, and attachment requires a host new enough to report the replay boundary.

To send bytes from a script, pipe a message to `threading-ptyd send <id> --enter`. For example:

```sh
printf '%s' 'Continue with the tests' | threading-ptyd send <id> --enter
```

Replace `<id>` with an unambiguous session ID prefix. `--enter` appends Return; omit it to send
exactly the supplied bytes. Input is limited to 64 KiB and must finish within five seconds.
Success confirms delivery to the host, not that the agent accepted or completed the request.
Both commands work only with running terminal sessions, not native conversation protocol pipes.
Use `--socket <path>` and `--state <dir>` when controlling a separately configured host.

Commands return 0 on success, 1 on failure, and 64 for an invalid command line. External signals
ending an attachment return 128 plus the signal number. There is no journal follow mode: the log
is an ordinary file, and `status` prints its path so you can `tail -f` it. It cannot start a
session, because a session belongs to a conversation Threading owns and one started from a shell
would be one no window could ever show. It never stands the
helper down either; that is Threading's own upgrade step, and doing it by hand would interrupt
agents that are still working.

**Install Command Line Tool** on the **Command line tool** row adds `~/.local/bin/threading-ptyd`.
No password is asked for and nothing is written outside your home directory. The row says where
the link is and whether it is there; once it is, the button becomes **Remove**. If
`~/.local/bin` is not on your `PATH` the row says so and gives you the line to add to your shell
profile. Threading never edits that file for you.

The link points at a copy Threading keeps under `~/Library/Application Support/Threading/bin/`
and repoints at every launch, so the command keeps working after Threading updates itself or you
move the app. If something of yours is already using that name, Threading says so and leaves it
alone rather than replacing it.

**Tools in Threading's terminals** is the other way in, and needs no link at all. With it on,
every terminal, shell drawer and agent Threading starts gets those tools on its `PATH`, so
`threading-ptyd` works inside the app without you changing a shell profile. It is added in front
of your own `PATH` and nothing is removed, so every other command resolves exactly as before. It
applies to terminals started after you switch it on; ones already open keep the `PATH` they
started with. It is off unless you turn it on.

The first launch after a quit says what it found. A band across the pane reads "3 sessions kept
running while Threading was closed", with **Reattach** if any of them are not back yet. If the
helper itself was restarted its agents went with it, and the band says so and offers **Resume**,
which brings the conversations back from their transcripts — the same cost as an ordinary quit,
which is the turn that was in flight.

Natively rendered chats can use the helper too, with one difference: their agent keeps working
while Threading is closed, and the next launch resumes the conversation from what it wrote rather
than reconnecting to it. Whatever the agent finished while you were away is in the conversation
when you come back.

#### Where things are

Ordinary settings and work live in exactly two file locations, and both are shown with a
**Reveal** button rather than described:

| | Where | Holds |
|---|---|---|
| Settings | `~/Library/Preferences/codes.threading.plist` | Themes, profiles, every preference |
| Data | `~/Library/Application Support/Threading` | Projects, sessions, conversations, panel layouts, icons, caches |

Security capabilities are separate: paired-owner and guest-share credentials live in the
protected Keychain when the build can access it, with an explicitly reported login-Keychain
fallback, not in either file location or the database.

Two ways to start over, because they cost different things:

- **Reset Settings…** puts themes, profiles and every preference back to their defaults. Projects,
  sessions and conversations are untouched. This is the one for "something in my settings is
  wrong", and it is worth trying before the other.
- **Reset Everything…** also clears the data directory and revokes paired-owner and guest-share
  credentials, so Threading restarts as if newly installed — no projects, no sessions, no
  conversations, no paired devices.

**File state is not deleted.** Both resets *move* the old files into a dated folder,
`~/Library/Application Support/Threading Resets/2026-07-30 14-32-05/`, so a reset you regret is a
drag back rather than a loss, and a database that was corrupt is still there to be looked at. The
folders stay until you remove them, which is the other reason the page reveals that location.
Remote credentials are deliberately not copied there — that would turn a backup folder into a
credential export — so their revocation by Reset Everything cannot be undone from the folder.

Threading restarts itself immediately after a reset. That is not a convenience: the running app
holds your projects and window layout in memory and would write them straight back over the reset
otherwise.

On an ordinary launch, Threading restores the main window's previous size and centres it on the
display where it was last used. If that display is no longer connected, the window is centred on
the main display instead. After a force quit or crash, Threading ignores that saved size and
display position for the next launch and opens a default-sized window in the centre instead.

**Only Threading's two file locations and, for Reset Everything, its remote-credential Keychain
items are touched.** Your agent logins, and anything the Claude or Codex CLIs keep for themselves,
live in their own stores and are left exactly where they are — so a reset does not sign you out.

### Profiles, Themes, AI
Terminal font and cursor, colour schemes, and AI provider configuration.

## Diagnostics

#### Main-thread stall readout

Debug builds show a small status pill at the bottom right of the main window. An installed
Release build can show the same readout after you quit Threading and run:

```bash
defaults write codes.threading showsMainThreadStallHUD -bool true
```

Open Threading again from `/Applications`. The pill says “ok” while the main thread responds
normally; after a stall it shows the duration and the active operation names. Click it to see
recent stalls. To hide it again, quit Threading and run
`defaults delete codes.threading showsMainThreadStallHUD`, then reopen the app. The stall records
continue to be captured while the pill is hidden. This flag lives in the app's preferences;
there is no need to edit the signed app bundle.

**Threading > About Threading** is where the app describes itself: the mark, which draws itself in
each time the window opens, the app's name, the version and build number with the build mark beside
it, and then the readings a bug report tends to ask for — whether this copy was compiled **Debug**
or **Release**, **when** it was built, the **macOS** version it is running on, and the
**architecture**. Every reading can be selected and copied. The window is drawn in whichever
appearance you have chosen rather than in the system's, and **Escape** closes it.

"When it was built" is the executable's own timestamp, which matters because a build nobody released
reports its version as `0.0.0 (0.0.0)` — the date is then the only thing that tells one such build
from the next. A reading Threading cannot take is left off the window rather than shown as unknown.

**Help > Reveal Diagnostics Log** opens the folder holding Threading's own journal, one file per
day, kept for two weeks:

```
~/Library/Application Support/Threading/Logs/threading-<date>.jsonl
```

Each line is one event — the app launching and quitting, a session being started from the
composer (including the prompt), the command line each agent was launched with, and the exit
code it came back with. It is written as things happen rather than buffered, so the last line
before an unexpected quit is on disk. The quit line says how many sessions were running and
therefore handed to the next launch, and that launch says how many of them it brought back.

A launch that never reaches its quit leaves its marker behind, and the next launch records
`Previous launch did not quit cleanly`, pointing at the macOS crash report from that run in
`~/Library/Logs/DiagnosticReports/`. That pair — what Threading was doing, and what macOS
recorded about it dying — is what a crash needs explaining. The same launch records
`Held the workspace back after an unclean exit` beside it, so a report saying the workspace came
back is never confused with one saying it was held.

This owner-local log is different from the share-safe remote diagnostics timeline. It can contain
prompts, commands and paths, so it is never populated by or attached through the iPhone/browser
sharing control.

## Recovery Mode

When Threading has quit unexpectedly more than once in a row, the next launch comes up in
**recovery mode**: the window opens, your projects are listed in the sidebar, and nothing else
starts. No session, no shell, no extensions, no scheduled messages, no remote access, and nothing
from the last session is reopened. It uses the stock appearance while it is on, and does not change
the theme you chose.

You can also ask for it: hold **Option** while Threading starts, or launch it with
`open -a Threading --args --recovery-mode`. Both work even when the app cannot read its own launch
history.

The pane explains why it came up and how far the launch that failed got, then offers, in order:

| Offer | What it does |
|-------|--------------|
| **Try Normal Launch Once** | Restarts Threading and lets that one launch come up normally, whatever the crash history says. If it fails too, the launch after it returns to recovery |
| **Continue in Recovery Mode** | Puts the screen away and leaves the app as it is. A band stays across the top of the pane, and **Show Options** brings the screen back |
| **Disable Extensions for Next Launch** | The next launch starts no extensions and no companions. Nothing is uninstalled and nothing is switched off: the launch after that starts them again. Press it a second time to change your mind |
| **Reset Window Layout** | Forgets the window size, the sidebar width, the panel widths and the shell drawer height. Nothing else is touched |
| **Reveal Crash Report** | Shows the `.ips` file macOS filed for the failed launch in the Finder, ready to attach to a bug report. Offered only when there is one |
| **Create Support Report** | Writes the share-safe diagnostics file and reveals it, the same as **Help > Create Remote Support Report** |
| **Move App Data Aside** | The recoverable reset from **Settings > Advanced**: your projects, sessions and settings move into a dated folder under `~/Library/Application Support/Threading Resets/` and Threading restarts on nothing. Nothing is deleted, and the folder can be moved back |

Nothing recovery mode does on its own is destructive. It does not delete anything, does not change
your theme, does not resend an interrupted prompt, and does not touch the record of which sessions
were running the last time you quit normally, so those still come back once Threading starts
normally again. **Move App Data Aside** is the one offer that changes your data, and it asks first.

While recovery mode is on, the menu items that would start work are unavailable. Quit, Copy, the
window commands, Settings, and everything under Help keep working, as do the sidebar's own view
options and **Check for Updates** — a newer build is a perfectly good fix for a crash.

If a launch you asked to try normally also fails, or if the recovery launch itself fails, the
screen says so and leads with the offers further down the list instead.

## Command Palette

Press **Cmd+Shift+P** to search app, extension, and project-script commands. Use the arrow keys to
move and Return to run. The result area shows at most six rows at once and scrolls when there are
more. **Escape** closes the palette and returns keyboard focus to the terminal or control you
were using before opening it.

**Themes and extensions are commands too.** Search a theme's name and choose **Use … Theme** to
apply it. Installed extension themes are available even when their extension is off.
Terminal-theme commands ask whether to change the default, a project, a session or a terminal.
Search an extension's name to **Enable** or **Disable** it. Each of these commands can take a
shortcut of its own. Choosing a theme never turns an extension on or off, and never changes your
sound, motion or audio-capture preferences.

Session commands do not require you to select a chat first. If a command such as **Close Session**
or **Rename Session** only needs a session and none is selected, press **Tab or Return** to move to
an inline session search, type part of the chat, project, or provider name, and press Return on the
target. Escape returns to the command query; a command that needs a specific visible surface still
says so instead of offering an unusable session choice.

Shortcuts are right-aligned in each command row. Click an editable shortcut (including **—** for
an unbound command), then press the new combination. Delete clears it and Escape cancels. A chord
already owned by another command is refused inline. The change is the same persistent override
shown by menus and **Settings ▸ Keyboard**.

**Every setting is in the palette too.** Each Settings page, and each row on it, is a result of its
own: type "alert sound", "tailnet" or "compact tree" and press Return to open Settings on that page
with the row scrolled to and briefly marked. A setting row shows where it lives underneath its name
("Notifications › Alerts"); a page shows the group holding it ("Settings › App"). Rows also answer
to words they do not print — "beep" finds the terminal bell — and when a command and a setting match
equally well, the command that *does* the thing is listed first. Settings results carry no shortcut,
because there is nothing for a key to run.

This covers extensions as well. An extension's own settings page and every field on it are results,
as are the fields an extension adds to one of Threading's pages — those name their owner in the path
("Tools › Marketeer — Capture"). Each installed extension is itself a result: type its name to land
on it under **Settings ▸ Extensions**.

When an agent proposes an extension installation or update, choose **Allow all installs from this
agent** to trust that specific chat until you revoke it. It can then install and update extensions,
including capability changes, without repeated prompts—even after restarts. Other chats still ask.
Manage these grants under **Settings ▸ Extensions ▸ Trusted agents**, where **Revoke** restores
prompts for that chat. New extensions are still installed disabled; updates preserve enablement.

## Keyboard Shortcuts

### Projects & Sessions
| Action | Shortcut |
|--------|----------|
| New Session (opens the composer) | Cmd+N |
| Command Palette | Cmd+Shift+P |
| Start the session being composed (Return breaks the line, unless you changed Settings ▸ Keyboard ▸ Composer) | Cmd+Return |
| Add Existing Project | Cmd+Shift+N |
| Open in External App (this checkout, in the app you last chose) | Cmd+O |
| Rename Session | Cmd+R |
| Close Tab (the focused drawer/panel tab, else the page on screen; never stops the agent) | Cmd+W |
| Close Session (stops the agent) | unbound by default — assign one in Settings ▸ Keyboard |
| Keep Running… (checks and fixes what keeps a chat running) | unbound by default; assign one in Settings ▸ Keyboard |

### Markdown Editor (while an editor window is in front)
| Action | Shortcut |
|--------|----------|
| New Markdown Document | Cmd+N |
| Open Markdown Document | Cmd+O |
| Close Markdown Document | Cmd+W |
| Save Markdown Document | Cmd+S |
| Save Markdown Document As | Cmd+Shift+S |

### Editing
| Action | Shortcut |
|--------|----------|
| Copy | Cmd+C |
| Paste | Cmd+V |
| Cut | Cmd+X |
| Select All | Cmd+A |
| Undo | Cmd+Z |
| Redo | Cmd+Shift+Z |
| Find in the visible Browser or Git Review tab | Cmd+F |

### View
| Action | Shortcut |
|--------|----------|
| Toggle Sidebar | Cmd+S |
| Go Back / Go Forward (selection history) | Cmd+Ctrl+Left / Cmd+Ctrl+Right |
| Previous Turn / Next Turn (in a conversation) | Cmd+Ctrl+Up / Cmd+Ctrl+Down |
| Previous Step / Next Step (tool calls in a turn) | Cmd+Opt+Up / Cmd+Opt+Down |
| Group Sessions by Branch | Cmd+Ctrl+B |
| Headings for Lone Branches | Cmd+Option+B |
| Terminal (display panel tab) | Cmd+T |
| Browser | Cmd+Shift+B |
| Activity (Overview section) | Cmd+P |
| Git Review | Cmd+Shift+R |
| Attachments | unbound by default — assign one in Settings ▸ Keyboard |
| Jump to Review File… | Cmd+J |
| Save as Baseline… (the visible browser page) | unbound by default — assign one in Settings ▸ Keyboard |
| Session Info (Overview section) | Cmd+Shift+I |
| Shell drawer | Ctrl+` |
| Session Status Card (the session pane's floating corner card) | unbound by default — assign one in Settings ▸ Keyboard |
| Previous / Next tab (in the focused tab strip — drawer or panel) | Cmd+Shift+[ / Cmd+Shift+] |
| Tab by its place in the strip | Cmd+1 … Cmd+9 |
| Inspect… | Cmd+Option+I |
| …hold while inspecting: freeflow, click marks a point | Shift |
| …drag while inspecting: capture the rectangle drawn | — |
| …hold while inspecting: outline every parent | Ctrl |
| …hold while inspecting: measure the spacing | Option |
| Bigger Font | Cmd++ |
| Smaller Font | Cmd+- |
| Full Screen | Cmd+Ctrl+F |
| Minimize | Cmd+M |
| Settings (opens, and closes again) | Cmd+, |
| Silence Sounds (holds every sound without changing any of them) | Cmd+Shift+S |
| Check for Updates… | unbound by default — assign one in Settings ▸ Keyboard |

### In the terminal

Not app commands — these are keys the terminal forwards to whatever is running in it, so what
they do is up to that program. A shell, Claude Code and Codex all read them as word motion.

| Action | Shortcut |
|--------|----------|
| Move a word left / right | Option+Left / Option+Right |
| The same, in xterm's modifier form | Ctrl+Left / Ctrl+Right |

Note the near-miss: bare **Ctrl+Left/Right** is word motion *inside the terminal*, while
**Cmd+Ctrl+Left/Right** is the app's Go Back / Go Forward. Adding ⌘ is what moves the gesture
from the program in the terminal to the window around it.
| Delete the word behind the caret | Option+Delete |

Option is otherwise left to the keyboard layout rather than claimed as a Meta key, so
`~ | \ @ { }` and the rest still compose normally on a non-US layout.

### In the Browser and iOS Simulator tabs

These answer only while keyboard focus is inside the tab, or on the selected browser tab's header.
Everywhere else the same keys keep their app command.

| Action | Shortcut |
|--------|----------|
| Reload the page (instead of Rename Session) | Cmd+R |
| New browser tab in the same pane (instead of Terminal) | Cmd+T |
| Simulator: Home | Cmd+Shift+H |
| Simulator: Lock | Cmd+L |
| Simulator: Side Button (instead of Browser) | Cmd+Shift+B |
| Simulator: Volume Up / Volume Down | Cmd+Up / Cmd+Down |
| Simulator: Toggle Appearance | Cmd+Shift+A |
| Android: Back | Cmd+Delete |
| Android: Home | Cmd+Shift+H |
| Android: Overview | Cmd+O |
| Android: Power | Cmd+P |
| Android emulator: Rotate Left / Rotate Right | Cmd+Left / Cmd+Right |

### Changing shortcuts

**Settings ▸ Keyboard** lists every command and the keys it answers to. The Command Palette also
lets you edit its right-aligned shortcut column directly. Click a shortcut and press the
combination you want; Escape cancels and Delete removes the shortcut entirely. A change takes
effect immediately — the menu bar is updated in place rather than at next launch. Dropdown and
right-click menu actions show that same live binding in a trailing shortcut column.

Threading's own commands can be rebound. The system ones (Quit, Cut, Copy, Paste, Full Screen and
the like) are listed but fixed, so the page can answer "what already owns this key" without
letting a rebinding leave you unable to quit or paste. A combination already in use is refused
rather than taken from its current owner, and **Reset All** puts everything back.

At the top of the same page, **Composer** holds the one key that is not a command: *When writing
a prompt, press Return to*. It is here because "what is this key already doing" is most of why a
shortcuts page gets opened, and Return is the key people most often mean.

| Choice | Return in a reply to a running chat | Return in a new session's brief, a note attached to a report, or a test notification's message |
|--------|------------------------------------|-----------------------------------------------------------------------------------------------|
| **Do What the Composer Expects** (default) | sends | breaks the line |
| **Send** | sends | sends |
| **Start a New Line** | breaks the line | breaks the line |

**⌘Return sends under all three**, and **Shift+Return** (or Option+Return) always breaks the
line, so neither action is ever more than one key away. Return also never sends while an input
method is mid-conversion — with a Japanese, Chinese or Korean IME that press is how you accept
the word you are typing, not how you send it.

## Data Storage

Stored in `~/Library/Application Support/Threading/`:
- `threading.db` — projects, sessions, panel layouts, and resumable agent session ids
- `history/` — per-session command history
- `mcp/` — one file per session pointing Claude at that session's display panel
- `ExecutionAudit/` — bounded, hash-linked JSONL execution ledgers, one chain per session
- `Mail/mailbox.db` — agent mail between sessions, and Linked Workrooms: people, rooms, questions,
  answers and the digests of their links

Displayed images are held in memory only. The panel shows the file on disk; it does not copy
it, and nothing about what was displayed survives a restart.

Settings, including per-account icons and names, live in the app's user defaults.

Conversations themselves are owned by the agents, not Threading, and live under the config
directory of the account that created them:
- Claude Code: `<config-dir>/projects/<folder>/<session-id>.jsonl`
- Codex: `<codex-home>/sessions/YYYY/MM/DD/rollout-<timestamp>-<id>.jsonl`

Removing a project or deleting a session in Threading never deletes these files.
It does delete that session's Threading-owned execution ledger, including its rotated segments.

### Panel commands and hidden projects

Every action in the display panel's **+** menu is available in the command palette, including
**iOS Simulator**, **Device logs**, **Bluetooth logs**, **Execution audit**, **New Browser**, **Private Browser**,
**Overview**, **Compare Files…**, installed plugin panels and enabled extension panels. Assign
shortcuts in the palette or **Settings → Keyboard**. **Browser** reveals an existing browser;
**New Browser** adds a tab.

Choose **Hide Project** from a project's menu to remove it from the native sidebar. Its chats and
running work stay intact. The eye button beside mute toggles **Show Hidden Projects**; while shown,
use **Show Project** on its menu to restore it permanently. These actions also have palette commands.
On iPhone, use the **…** beside a project heading for **Hide Project** or **Show Project**.
Under the dashboard’s **… → Sessions**, toggle **Show Hidden Projects** to include them again.
Project visibility is shared with the Mac; the Show Hidden Projects display toggle is local to
each device. Direct chat links and search remain available while a project is hidden.
On Mac, opening a hidden project's project, chat or terminal search result turns on **Show Hidden
Projects** and reveals the destination in the sidebar. The project stays marked hidden.
In **Settings → Sidebar → Layout**, enable **Unhide projects when writing in their chats** to
restore a hidden project when you type in one of its chats (off by default).
Enable **Auto-hide inactive projects** in the same section to hide projects after a chosen number
of days without activity (30 by default, adjustable from 1 to 365). It is off by default, and the
day count can be set before enabling it. Chat work, terminal commands, typing in chats or
terminals, and drafting a new chat count as activity. The open project,
scratchpad, projects with active work or chats waiting for attention, and busy terminals stay
visible. Threading checks at launch, when the setting changes, and hourly while enabled. Hidden
projects keep their chats and processes and share their hidden state with iPhone. **Show Project**
starts a fresh inactivity window. Turning auto-hide off leaves already hidden projects hidden.

The sidebar footer keeps **Settings** on the left and the icon-only **Automations**, mute and
hidden-project controls on the right.

### Face ID approvals (keyvault)

keyvault can ask your iPhone to approve with Face ID instead of this Mac's Touch ID. It is off
until you turn it on.

1. On the Mac: **Settings → Remote Access → Face ID Approvals**, turn on **Approve with Face ID
   on iPhone**, and choose **Enroll iPhone**. An eight-digit code appears in large digits; it
   works for five minutes.
2. On the iPhone: **Settings → This Mac → Face ID Approvals**, type the code and choose **Enroll
   with Face ID**. Check that the key the phone shows matches the one on the Mac.
3. In Terminal, once: `keyvault device add iphone`. The Mac's page shows this command with a
   **Copy** button.

keyvault then asks the iPhone by itself whenever an agent borrows a key, so nobody has to
remember `--via iphone`; `keyvault approve` in your terminal still works and takes the question
off the phone. Every iPhone or iPad paired as yours gets a **Face ID approval waiting**
notification, including a phone you paired again after it enrolled; open it, or open Face ID
Approvals, which finds the request by itself. It shows what is asked and which process on the
Mac asked: **Approve with Face ID** or **Deny**. Only the enrolled iPhone's Face ID approves;
another of your devices can deny. A request waits up to ten minutes. When it was
asked from a chat, that chat reads **Waiting for an approval** on the Mac and the iPhone, and
opening it on the iPhone shows the request over the chat.

What only the Mac can answer — the vault passphrase, a token an agent asks you to paste, a
Keychain dialog — still reaches the iPhone as **Waiting for you at your Mac**, so it does not sit
unnoticed while you are away; it waits while you are using the Mac. Tokens that ask on every use
ask where you are: the Keychain dialog while you use the Mac, Face ID on the iPhone otherwise, and
the other one too if nobody answers within about twenty seconds or you leave the Mac. Whichever
you answer first counts. A token you once answered **Always Allow** for no longer asks at all:
keyvault says so at every use and stops asking the iPhone for it, until you store it again with
`--ask`. **Forget iPhone** on the Mac, or **Forget this iPhone…** on the phone, ends it. The alert
can be turned off under the iPhone's notification settings. See
[Remote access](docs/REMOTE_ACCESS.md#face-id-approvals).

## Experimental autonomous controller CLI

The standalone `threading-controller` source target stores autonomous work on its host:
workers, queued assignments, execution checkpoints, asynchronous questions, versioned worker
memory, and delivery receipts. It is not yet installed with Threading or connected to the app's
UI. The controller can launch work through `threading-ptyd`, which holds the process after the
controller command exits.

Build and test it with `bash scripts/test-controller.sh /absolute/scratch/directory`, then run
`/absolute/scratch/directory/cli/debug/threading-controller --help`. Commands require an explicit
`--database PATH` whose containing directory already exists and is private to its owner (0700).
Text input uses UTF-8 files capped at 32 KiB; output is JSON. The CLI has its Unix account's
authority and is intended for trusted local administration, including over SSH.

A worker can save a question for one or more people/groups and yield its execution. Answering
makes that work eligible for a new execution using the saved checkpoint; it does not require the
original process to remain open. The owner CLI attests the answering person's identity and group
membership. It is not a multi-user login service. Completing work queues its result for a
destination adapter; an external receipt separately confirms delivery. Uncertain delivery is
held for reconciliation instead of being automatically sent again.

`launch WORKER_UUID RECIPE_JSON_FILE` starts queued work using an owner-configured executable,
environment, directory, question recipients and result destination. `launch-status EXECUTION_UUID`
observes it; `launch-stop EXECUTION_UUID` stops it and records the exit receipt. `launches WORK_UUID`
finds its executions after reconnecting. A continuation waits until the previous launch is
confirmed stopped. ptyd keeps each controller launch's exit or loss until the controller has
recorded it, so an exit seen while the supervisor was down, or a ptyd crash or restart, still
resolves the launch and interrupts its work (never an automatic retry). A launch that stopped
abnormally records why (`failure`) and, for a failed exit, a short redacted output tail. Missing
process inventory with no such evidence remains unresolved and never starts a duplicate; an
owner then uses `launch-confirm-stopped EXECUTION_UUID EXPECTED_STATE`.

Launched agents can use the scoped `agent` command or `agent-mcp` stdio tools to read their work,
save progress and worker memory, leave a question or submit a result. They cannot answer their
own questions or choose new destination grants through these tools. The tools reach the
controller through the running supervisor's agent socket (`supervise --agent-socket PATH`,
default `agent.sock` beside the database); a launched agent is never told where the database is,
and its credential is stored only as a digest. Without a running supervisor a manual `launch`
refuses with `agent_broker_unavailable` unless you set
`THREADING_CONTROLLER_LEGACY_AGENT_DATABASE=1`, which hands the agent the database path — only
appropriate when the agent and the controller are the same trusted account. Agents sharing the
controller's Unix account can still reach the database through their shell; to keep a shell
agent out of it, run agents as a separate Unix user (`install-host.py --role controller|ptyd`,
described in [Autonomous host controller](docs/architecture/autonomous-controller.md#running-agents-as-another-unix-user)).
These tools do not create an OS sandbox.

To run eligible work automatically, save a worker recipe with `worker-configure WORKER_UUID
EXPECTED_REVISION MAX_CONCURRENT RECIPE_JSON_FILE` (revision `0` for a new configuration), then
`worker-enable WORKER_UUID REVISION`. Run `supervise` against that database. It observes exits
and starts queued assignments and answered continuations. `worker-pause` stops future starts
while current processes can finish. A spawn refusal that blames the recipe pauses that worker for
inspection; a host that is retiring, full or cannot fork requeues the work and is retried later.
One failing item or a briefly busy database is reported and skipped, never a reason for the
supervisor to exit. Its output names queued work it is holding back and why (`held`).
`worker-policy`, `active-launches` and `launch-occupancy` show configuration status and occupied
process slots (at most 32 per store and 16 per ptyd host for automatic starts).
Stopping the supervisor leaves ptyd-owned agents running; restarting it does not duplicate them.

Time/event scheduling, remote login/recipient authentication, operational UI and external
email/database delivery are subsequent integrations. Live model execution is not yet verified.
See [Autonomous host controller](docs/architecture/autonomous-controller.md) for recipes and recovery.


The experimental controller also supports owner-granted shared knowledge spaces and a bounded
`owner-rpc` transport over authenticated SSH. Rindabox's separate Operations page can inspect
work/results, answer questions, pause/resume starts and stop or retry executions; its consumers
can save local or PostgreSQL drafts. The owner transport also supports revision-checked worker
configuration, allowing a trusted application to provision named workers remotely. Rindabox owns
its agent mailboxes and one-off email-task UI; mailbox credentials never become controller tools.
These additions do not create a native Threading controller
dashboard. See [autonomous-controller.md](docs/architecture/autonomous-controller.md).

### Theme details on your paired iPhone

Fonts you supply with a theme can appear in your own paired iPhone's titles and labels. The
font is registered only inside Threading; conversation text and terminal fonts keep their own
settings. While a font loads, the phone uses its native typeface fallback.

An enabled extension can also bring its reviewed sidebar shader backdrop to the phone. A
backdrop the extension keeps to its own themes reaches the phone only while one of them is
selected on the Mac.
The Mac chooses the extension; **Theme motion**, **Workload reactions** and **Reaction strength** on
the phone control its local behavior. Reduce Motion stills it, and Low Power Mode turns the
shader off. A shader that repeatedly exceeds the phone's frame budget is withdrawn on every
screen until the Mac sends a different one. Turn off **Settings ▸ Extension backdrops** on the
phone to keep the Mac's shader off it entirely: the phone then neither downloads nor runs it.
Reduce Transparency and Increase Contrast keep the theme's gradient but drop its picture,
particles and shader behind the screen.

A theme's attention or turn-finished sound can accompany iPhone notifications after the phone
has downloaded it. This follows your notification sound settings and **Include response
previews** consent. Until the sound is installed, or when the hosted service has not been
updated, notifications retain their ordinary sound choice. Your usage widget takes its accent
from the Mac pinned for widgets; tinted Home Screens and vibrant Lock Screens use system colors.

Agents can request `preview_app_theme` with `frames: 3` to compare gradient drift at 0, ⅓ and ⅔
of its authored cycle. Particles remain stamped for a stable comparison.

### Developing browser extensions

Open **Web Extensions** from the display panel’s **+** menu or command palette. Choose
**Project → Create Starter Extension** for a new extension, then **Install Development Tools**
once (Python 3.9 or later is required; Threading looks in Homebrew, your login shell's PATH and
`/usr/bin`). Builds and tools such as `npm`, `web-ext` and `adb` run with your login shell's
PATH, as they do in Terminal. Select a browser and **Start**. Edit your source and choose
**Rebuild & Reload**; **Run Tests** checks the declared page and extension-page interactions.
The event list collects background, content-script and popup diagnostics; errors thrown by the
test site's own scripts appear as page exceptions, not extension errors. Search it, select an
error and choose **Open Source**, or use **Project → Open Browser Debugger** for native tools.
Closing the panel removes its development profiles and copies; a generated Safari project stays.

Dynamic `scripting.executeScript` injections, isolated registered scripts, message ports, native
messaging calls, failed XHR and selected browser API calls also report diagnostics. MAIN-world
and embedded sandbox messages are explicitly marked untrusted. Declared tests can check events,
reload an extension, restart the development browser and stop a Chromium worker before checking
its next interaction. Popup, options, sidebar and new-tab content can be tested as tabs; native
popup dismissal, permission dialogs and DevTools activation still need browser UI checks.
Open [Examples/WebExtensions](Examples/WebExtensions/README.md) as a project for five ready-to-run
Chromium/Firefox fixtures, including module backgrounds and Firefox MV2.

Chromium and installed Chrome-family browsers use separate development profiles. Firefox uses
a temporary add-on. Safari requires activation in Safari; **Package Safari** creates its Xcode
project for Mac or iOS Simulator. Android Firefox uses a configured dedicated adb device.
Browser-specific configuration, capture limits and test instructions are in the
[WebExtension development guide](docs/architecture/web-extension-development.md).
