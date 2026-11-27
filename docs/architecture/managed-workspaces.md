# Managed Session Workspaces

The opt-in session checkout: progressive disclosure in the composer, detached Git worktrees,
execution-directory routing, and safe local delivery.

Part of the [CLAUDE.md](../../CLAUDE.md) index. Also read
[git.md](git.md), [source-control.md](source-control.md), [sessions.md](sessions.md), and
[mcp-and-display.md](mcp-and-display.md).

## Product contract

Project automation tasks have a separate `AutomationWorkspace` connection. It names the owning
checkout and a validated automation ID, with execution under
`.threading/local/automations/<id>/`. `AgentSession.workingDirectory(in:)` gives this explicit
connection priority and persists it for resume. It cannot coexist with `ManagedWorkspace`,
cannot follow or move to another checkout, and does not capture product Git turn checkpoints.
Logical project ownership is unchanged. It does not create, merge or dispose of a Git worktree;
the existing worktree lifecycle below applies only to `ManagedWorkspace`.

Managed workspaces are **off unless the draft explicitly enables one**. While off, the
composer contains only the opt-in checkbox: its delivery controls do not merely hide, they are
absent from the view hierarchy. A nil `ManagedWorkspacePlan` is therefore the UI state, stored
state, and launch behaviour for every ordinary session and for records written before this
feature existed.

There is no name field. A local managed session has no feature branch to name: Threading creates
a locked detached worktree beside the repository it was made from — or in its own Application
Support folder, by choice or where a sibling would do harm (see
[Where the checkout is made](#where-the-checkout-is-made)) — named after the session.
The logical `Project` remains the sidebar, theme, grouping, and persistence owner. Only APIs that
execute or inspect session files receive an `executionProject` copy whose folder points at the
managed checkout.

Publishing is a separate, nested decision. The local delivery modes are:

- **Merge and clean up** — validate, fast-forward the checkout the session started from, then
  remove the worktree. This is the default.
- **Keep workspace for review** — archive the session but deliberately retain the checkout.

When the selected repository has a supported review provider, enabling the workspace reveals a
second **Open a change request when finished** checkbox. That checkbox is off by default;
while it is off, its draft/ready setting is absent from the view hierarchy just like the local
delivery controls are while isolation is off. Enabling publication replaces the local delivery
choice with a Draft/Ready choice because the remote review, rather than the source checkout, is
the delivery target. GitHub pull requests and GitLab.com merge requests both travel through the
same provider boundary. The stored receipt and lifecycle types remain provider-neutral; a
recognisable self-hosted GitLab remote is refused explicitly rather than treated as GitLab.com.

## Lifecycle

Turn checkpoints belong to the repository, not to the lifetime of the managed worktree. Capture
records both identities: `worktreeIdentity` proves which execution checkout supplied the bytes,
while `repositoryIdentity` scopes and serializes the private ref update in the shared Git directory.
The refs therefore survive normal managed-worktree disposal. Historical tree-to-tree reads may use
the logical checkout after proving it has the same repository identity; they never recreate or
restore the execution worktree. Permanent session deletion performs checkpoint cleanup before the
owning checkout association is discarded, while Archive/Restore leaves it intact.

```text
draft opt-in
    |
    v
validate Git + source on a branch + finish-handshake capability
    |
    v
create detached worktree -> copy selected ignored setup files -> lock it
    |
    v
run the whole session and every project-relative tool in that checkout
    |
    v
agent commits, verifies, and calls archive_session after its final turn
    |
    +--> merge-and-clean: validate -> fast-forward -> unlock/remove -> archive
    |
    +--> keep-for-review: retain checkout --------------------------> archive
    |    (a successful automation run with nothing to review: unlock/remove instead)
    |
    +--> publish: preflight credential -> push detached HEAD to opaque remote ref
    |             -> find/create draft or ready review -> persist receipt
    |             -> unlock/remove local worktree -----------------> archive
    |
    `--> any refused proof: retain checkout -> needsAttention (not archived)
```

## A dirty source checkout starts a workspace

Provisioning does not require a clean source, and refusing one was a mistake worth naming: it
refused at exactly the moment isolation is most useful. The worktree is created from `HEAD` with
`git worktree add --detach`, so uncommitted work in the source cannot reach it and is not put at
risk by it; the source is read, never written. The old preflight ran
`status --porcelain --untracked-files=all`, so a single untracked scratch file was enough, and it
applied to keep-for-review and publication too — deliveries that never touch the source at all.
It also failed *silently* for scheduled starts, which provision through `try?`.

The clean-source requirement is real but belongs to the merge. `integrateAndClean` re-checks it
beside the recorded target branch immediately before the fast-forward, which is the only moment
it decides anything and the only moment it can be asked about the working tree the merge will
actually land in — a session lasting an hour is not merged into the tree that existed when it
started. A source still dirty at the handshake refuses the merge, retains the checkout and marks
the workspace `needsAttention`; committing or stashing and finishing again succeeds.

Initialized submodules need an explicit disposal proof. Git refuses ordinary worktree removal
whenever one is present, even when it is clean; blindly adding `--force` would erase work hidden by
`submodule.<name>.ignore`. Threading therefore runs status with `--ignore-submodules=none` before
the merge and again immediately before forced removal. A dirty or untracked nested checkout keeps
the managed workspace for attention; a clean initialized submodule no longer strands a delivery
after the source branch has already advanced.

What provisioning still requires is a repository whose source checkout is **on a branch**, since
the branch is recorded as the delivery target and re-proved before the fast-forward.

The session record is minted before provisioning so its identity is available to the directory
name. The record is persisted only after provisioning succeeds; if session creation then fails,
the untouched worktree is removed with an ordinary, non-forced Git operation.

## Where the checkout is made

`ManagedWorkspaceLocation` is a recorded choice on **Settings ▸ Chats ▸ Isolated Worktrees**, and
its default is `.besideRepository`: the checkout is made next to the one it came from,
`~/repo/AnotherTerminal-fix-login-crash-63baa514` beside `~/repo/AnotherTerminal`. The
alternative, `.applicationSupport`, is where every managed checkout was made before this was a
choice — `~/Library/Application Support/Threading/ManagedWorkspaces/<name>`.

The sibling is the default for reasons that are behaviour rather than taste:

- **Relative references keep resolving.** A repository that reaches a neighbour as `../shared` —
  a SwiftPM `path:` package, an npm `file:../` dependency, an Xcode project reference — builds in a
  sibling, whose parent is the original's parent, and fails under Application Support, where `../`
  is `ManagedWorkspaces/`.
- **It is where a person already looks**: Finder, `ls ~/repo`, an editor's recent folders. A
  managed checkout kept for review is something to open, and Application Support is hidden in
  Finder and awkward to `cd` into.
- **It is an ordinary path.** No space, no `Library` — the shape every seam that derives
  something from a path was written against (see
  [A workspace path is not an ordinary checkout path](#a-workspace-path-is-not-an-ordinary-checkout-path)).

`ManagedWorkspaceNaming.worktreeRoot` gives way to Threading's folder where a sibling would do harm
rather than merely be somewhere else, and logs which:

- **Inside another repository's working tree** (`inside_repository`) — the source is a submodule,
  or a repository nested in another one's folder. The sibling would be an untracked directory of
  the outer repository; `isClean` counts untracked files, so the outer checkout would turn dirty
  and refuse every merge-and-clean made from it.
- **In a folder this user cannot write to** (`not_writable`) — a repository at a volume's root, or
  under a parent owned by somebody else — where `git worktree add` could only fail.

Neither fallback weakens the request: isolation is the promise, and a checkout in Threading's
folder is exactly as isolated. Synced folders are deliberately *not* detected: a repository kept in
iCloud Drive or Dropbox gets its sibling synced as well, which is the person's own choice of where
the repository lives applied once more.

The placement is read **once, at provisioning**, exactly like the name, and for the same reason: the
path is the agent's working directory and the identity provider transcripts are filed under, so
changing the setting moves nothing that exists. `ManagedGitWorkspace.provision` takes a
`ManagedWorkspacePlacement` with no default value, so every route — the composer, a phone report,
a scheduled or subagent start — states `.preferred(environment.settings.managedWorkspaceLocation)`
rather than inheriting a constant that would quietly ignore the setting. Tests state
`.inside(<container>)`, which keeps the plain name inside their own temporary directory.

The choice is stored through the user-choice domain (`PreferenceStore`) rather than `.standard`:
it is a recorded choice, and a hosted test that set it on `.standard` would decide where the
developer's own next isolated worktree goes.

**Recognising one no longer works by path alone.** Two validators refuse to run anything in another
session's managed checkout — `SessionCheckoutCoordinator.validate` for a chat moving between
checkouts and `SubagentCheckout.validate` for a subagent's `checkout_path`. Both used to know a
managed checkout two ways: under `ManagedWorkspaceNaming.defaultRoot`, or at a root a session
records. A sibling is under no managed root, and once its session is deleted no record names it.
So both now also ask `ManagedGitWorkspace.isLockedByThreading`, one bounded read of Git's own lock
file: provisioning writes `Threading managed session <uuid>` and Archive Undo writes
`Threading restored managed session`, both before any record exists, and the lock stays for exactly
as long as the checkout does. A worktree a person locked for a reason of their own is not mistaken
for one.

**Reset Everything no longer reaches a sibling.** The reset moves Application Support aside, which
used to carry every managed checkout with it. A sibling stays where it is, still a locked, registered
worktree whose session record is gone; `git worktree unlock` and `git worktree remove` dispose of
it. Its commits were never at risk either way — they live in the shared repository's object store.

## Naming the checkout

`ManagedWorkspaceNaming` builds the directory basename from the session's own title plus the
first group of its UUID — `deliver-a-running-childs-63baa514`. The basename is not cosmetic: it
is the agent's working directory, so it is what its status line, its shell prompt, `pwd`, and
every path it prints for the whole session are made of. Named by the bare UUID, all of those read
`63baa514-da0f-4789-9756-221dc0df3d89@HEAD`, which says nothing about the task and does not
distinguish nine parallel workspaces of one repository from each other.

Beside the repository the basename leads with the source checkout's folder name as well —
`AnotherTerminal-deliver-a-running-childs-63baa514` — because there it sits among every other
folder in `~/repo`, and the project's name is what groups it with the checkout it came from. The
session's part after it is exactly the name below, so every rule here holds for it.

The rules that are load-bearing rather than taste:

- **Chosen once, at provisioning, and never recomputed.** Renaming the session later must not
  move the checkout: the agent is running with that path as its cwd, and provider transcript
  lookup can derive a conversation's identity from the working directory. This is the same
  invariant Archive Undo restores.
- **The UUID group stays.** It keeps two sessions started from the same sentence apart, and it
  is the prefix a person matches against the full id in the session record and in the worktree's
  own lock reason, which still carries it in full.
- **Transliterate, then filter.** A title written outside ASCII is romanised and stripped of
  diacritics *before* non-alphanumerics are dropped; filtering first empties exactly those
  titles and quietly puts them back on a UUID.
- **The session's part is never longer than the UUID it replaced**, so nothing that fitted on
  screen before stops fitting: the words are capped at 24 characters and cut at a word boundary.
  A sibling's project prefix comes on top of that, and its whole path is still far shorter than
  one under `~/Library/Application Support/Threading/ManagedWorkspaces/`.
- **A title that yields no letters or digits falls back to the plain UUID** — the pre-existing
  name, which is still the correct answer when there is nothing to say. Beside the repository it
  falls back to the project's name and the UUID's first group, `AnotherTerminal-63baa514`: the
  full UUID was there because a bare group says nothing, and the project's name already does.

Publication branches are deliberately *not* named this way. `threading/<uuid>` is an opaque
generated ref pushed to a shared remote; the readable name is for the local directory a person
and an agent look at, not for something other people's clones fetch.

Scheduled drafts freeze the optional plan with the rest of their launch choices and validate it
again when they fire. A schedule must fail visibly if its project, checkout, runtime surface, or
Threading session tools are no longer available. Falling back to the ordinary project directory
would silently discard the isolation the user asked for.

### A workspace nobody chose in a composer

A report sent from a paired phone — shake, then **Send to Mac** — is the one session started by
somebody who is not at the Mac, in whichever checkout they left open. It is therefore the first
route whose workspace is decided **in advance and on the host**, by
`PhoneReportWorkspacePolicy` in Remote Access settings, rather than by a checkbox at the moment
of asking.

The choice is resolved twice, and both times on the Mac:

- **Before it is offered.** `RemoteSessionMirrorRegistry.reportLaunch(for:)` publishes a plan on
  the project only when `ManagedGitWorkspace.canProvision(from:)` and
  `ManagedWorkspaceEligibility.supportsFinishHandshake(kind:usesNativeUI:)` both hold for the
  agent that project's report would inherit. A phone is never shown an isolation this Mac would
  refuse.
- **When it comes back.** `handleCreateSession` re-checks the same two conditions and maps the
  wire's `delivery` string to `ManagedWorkspaceDelivery`, refusing anything else with 422. The
  request is not trusted because the catalogue produced it.

Two deliberate asymmetries with the composer. **Publication is refused outright** on this route:
opening a change request is a decision made while looking at a repository, and a report filed
from a pocket is not that. And where a project cannot host a worktree the *catalogue* silently
offers none, so the report still becomes a chat in the project's own checkout — a report is worth
more than the isolation it wanted — while an explicit request for an impossible workspace is
still an error rather than a downgrade.

## Where the state is visible

The session pane's corner card (`GitStatusOverlayView`) carries one row for the managed checkout,
above the branch line: what the workspace **is** now, and what happens to it **next**.

The row exists because nothing else could answer that question. A managed worktree has a detached
`HEAD`, so `GitInfo.currentBranch` returns nil, the card's branch line is structurally absent, and
until this row the only trace of the isolation anywhere in the app was the checkout directory in
the agent's own banner and status line. [Naming the checkout](#naming-the-checkout) made that path
say what the session is about; it still cannot say that the path is temporary, where its commits
are going, or that a finish was refused. The five states are Threading's decisions rather than repository facts, so the
row reads the stored `ManagedWorkspace` (`GitStatusOverlayView.WorkspaceReading`) and never shells
out; it refreshes on `ProjectsDidChange`, which is the event every managed state change already
produces, because each one is a store write.

Tense carries the timing so no words have to: a pending transition is present simple (`merges into
master`), a settled one past (`Merged into master · worktree removed`). This matters at 360 points,
the card's ceiling — spelling the timing out pushed the commonest state of all past it. A refusal
keeps its recorded reason verbatim beside `Needs attention`, in the card's loudest ink, and the row
holds the full sentence as its tooltip: the toast that first carried it is gone within seconds,
while the unmerged checkout is still there.

Two mechanics are load-bearing and were both found by looking at the rendered card rather than by
an assertion. A cell drawing an **attributed** value takes line breaking from that string's
paragraph style and ignores its own `lineBreakMode`, so the row was cut mid-glyph with no ellipsis
while every assertion about its text passed. And the row is held to the content column by a
required `lessThanOrEqualTo` inequality rather than by lowering the label's compression resistance:
the inequality still lets the card grow to its ceiling first, whereas a weakened label let the card
settle at its 320-point minimum and truncated a sentence that would have fitted.

## A workspace path is not an ordinary checkout path

Before the sibling became the default, every worktree lived under `Application Support`, which has
a space in it — and Threading's folder still does — and that made every managed session
unresumable for as long as `ClaudeTranscript.projectSlug` replaced only `/`.
Claude files a conversation under its launch directory encoded with **every** non-alphanumeric
character replaced, so the app looked for `…-Application Support-…`, found no directory, read that
as "no conversation was recorded", and relaunched with `--session-id` naming an id Claude had
already used — which exits 1 immediately. On screen: a Resume button that does nothing, with the
session's own "target branch moved" refusal sitting in the corner card as a plausible but
unrelated explanation.

The lesson generalises past this one encoding. A managed workspace in Threading's folder is the
app's only routine producer of paths that are not `~/repo/<name>`, so it is where a seam that
assumed the ordinary shape gets found — and it gets found silently, because a path built from a
wrong assumption is a path that simply does not exist, and an absent file is what "nothing here
yet" looks like. The sibling default makes that path rarer, not impossible: the fallbacks above and
the `.applicationSupport` choice still produce it. A new seam that derives a filename, directory
or identifier from the execution path belongs in a test with a spaced path in it. The encoding and
its measured cases are in [`sessions.md`](sessions.md#launch-and-resume).

The sibling has its own trap, which is the opposite one: its path *looks* like a checkout, and
`~/repo/AnotherTerminal-fix-login-63baa514` begins with the string `~/repo/AnotherTerminal`. A
seam that asks whether a path belongs to a project with a bare `hasPrefix(folderPath)` — no
trailing `/` — attributes the sibling to the project it sits beside.

## Finish handshake

Provisioning is offered only when the chosen surface can receive Threading's session-scoped MCP
bridge and the **This session** tool group is enabled. Native surfaces require
`.threadingBridge`; terminal surfaces require `.terminalThreadingBridge`. Immediate starts and
scheduled starts enforce the same rule again instead of trusting stale UI.

The opening brief assigns responsibilities explicitly:

- the agent works only in this checkout, commits intended changes, and runs checks;
- the agent does not merge, push, create a branch or review, or remove the worktree;
- `archive_session` is the completion signal and must not be called while blocked or incomplete;
- Threading alone performs delivery and disposal after the turn has ended.

A person choosing Archive is not that handshake. It preserves an active checkout as
`keepForReview`; only an agent-requested archive takes the validated delivery path.

## Merge and disposal invariants

`ManagedGitWorkspace.integrateAndClean` refuses before removal unless all of these are true:

1. the managed checkout exists and has no tracked or untracked changes;
2. the source checkout is clean and is still on the recorded target branch;
3. the managed `HEAD` descends from its recorded base commit;
4. the source is still at that base, or already contains the managed final commit;
5. Git accepts a fast-forward-only merge.

A successful merge-and-clean forces the storage scan's external pass, so the removed worktree's
Xcode caches surface as ORPHANED on the Storage page and in `list_reclaimable_storage` at once
rather than at the next quiet moment; removing them still asks the user
([`storage-and-stats.md`](storage-and-stats.md)).

There is no conflict resolver and no forced worktree removal. A refusal persists
`needsAttention`, keeps the session visible, records the reason, and leaves the detached checkout
intact. Retrying is safe after the source checkout is repaired: a merge that already succeeded
but whose cleanup failed is recognised as already containing the final commit.

Archive Undo recreates the same stable path when successful local delivery already removed it.
This matters because provider transcript lookup can derive identity from the working directory.
If provider-side archiving fails after local integration, Threading performs the same restoration
before leaving the session visible.

## An automation run keeps only what it can show

Every automation run with a managed worktree is planned keep-for-review
(`SessionCoordinator.performTriggerDispatch`): an unattended run must never fast-forward the
checkout a person is working in. Nothing removed a kept checkout afterwards, and most runs leave
nothing in it to look at — a triage that records its findings in the shared checkout, or a ticket
worker whose own land command has already fast-forwarded the target branch. One report triage left
28 full checkouts of 1.1 GB each in three days, none of them visible on the Storage page.

The archive a successful run requests (`archiveOnSuccess`, see [triggers.md](triggers.md)) is
therefore marked. `SessionArchiveScheduler.request(successfulAutomation:)` carries the mark through
`PendingSessionArchive` and `SessionArchiveRequestDidBecomeDue` to `archiveAtAgentRequest`, and
`finishLocalDelivery` hands such a keep-for-review checkout to `keepForReviewUnlessDelivered`. That
removes it only on the proof the merge's own disposal rests on: the checkout has no tracked or
untracked changes, submodules included, and the recorded target branch already contains its
`HEAD`. Nothing is merged, so the source checkout's state does not matter. The workspace becomes
`integrated`, which forces the same storage pass and gives Archive Undo the same restoration as a
merge.

Everything else keeps the checkout exactly as before: a commit the target branch lacks, any
uncommitted or untracked file, a Git failure on the way, a person's own **Keep workspace for
review**, a person's Archive, failed and needs-human runs, and automations that do not archive
successful runs. Ignored files go with a removed checkout, as they do after a merge, so a run that
should leave something for a person must commit it or write it outside the checkout.

## Remote publication invariants

Publication is authorized when the draft is submitted, not inferred from enabling isolation and
not selected by the agent. It has its own finish path:

1. preflight a native API credential before making any repository-visible change;
2. require a clean managed checkout whose final commit differs from and descends from the
   immutable base captured at provisioning;
3. push that exact commit, without force, directly to `refs/heads/threading/<session UUID>`;
4. look up an existing open review for that deterministic ref before creating one;
5. persist the final commit and provider-neutral review receipt before local cleanup;
6. remove only the locked managed worktree, never move or modify the source checkout.

The opaque ref is remote-only: Threading never creates a corresponding local branch or asks the
person to name one. The original base commit, rather than whatever the source checkout happens to
point at later, anchors the comparison and generated proposal. A transport failure while creating
the review is ambiguous and is never retried automatically. Browser fallback is also unsuitable
for unattended completion, so a missing native credential fails before the push and retains the
worktree as `needsAttention`.

Every Git invocation explicitly sets `push.recurseSubmodules=no`. It is inert for reads and local
operations, while ensuring create, update and leased-delete publication pushes can touch only the
outer repository ref that the person authorized. Threading never inherits `submodule.recurse` or
publishes a nested repository merely because the checkout containing it is being published.

Once the receipt exists, a repeated finish is idempotent and cleanup validates that the managed
`HEAD` is still the published commit. If the person archives during the network operation, the
receipt is kept but the checkout is deliberately retained. Archive Undo recreates a disposed
published checkout at the recorded final commit without changing its original comparison base.

The remote branch remains while its review is open: deleting it at local disposal would break the
review. Its disposal is a second provider lifecycle, automatically reconciled at launch, whenever
Threading becomes active, and on a tolerant ten-minute heartbeat. No additional setting is
needed: the publication opt-in authorized this one opaque app-owned ref, and cleaning that ref
after its review finishes is the disposal half of the same promise.

The reconciler reads the review by its durable number so closed reviews remain visible. Only a
closed or merged review advances to Git. The provider lifecycle read must be fresh: GitHub's
transport bypasses its normal URL cache, and GitLab asks `glab api` directly. A cached closed
response must not authorize deletion after a review was reopened. `ls-remote` must still report
the exact published commit.
Deletion uses `--force-with-lease=<ref>:<published commit>` and verifies absence
afterwards, so a ref moved between the read and write is preserved. Provider-side automatic
deletion records `alreadyAbsent`; a branch or review whose identity changed records
`ownershipLost` and is left in place. Transient API, credential, repository and Git failures keep
the pending state and retry without turning an archived session into a notification source.

## Worktree setup files

Tracked files arrive through Git. A repository may add `.worktreeinclude` to select ignored local
files needed by a new checkout, such as a development environment file. Only ignored regular
files are copied. Symlinks, paths escaping either root, and existing destinations are refused.
The copy happens before the worktree is locked and before any session record is persisted.

Worktree creation invokes `/usr/bin/git` directly, but Git can launch repository-owned programs
by name: clean/smudge filters, hooks, credential helpers and Git LFS's `post-checkout` executable.
A Finder-launched app does not inherit Homebrew or the user's other shell paths. All app-owned
Git children therefore receive the PATH reported by the user's login shell, cached once per shell;
operation-specific environment overrides remain final. Without that split, a repository whose
ordinary checkout works with Git LFS fails only when Threading creates its isolated checkout.

## Deterministic lifecycle proof

`ManagedWorkspaceLifecycleE2ETests` exercises the ordinary, non-network test path with a real
external process and real Git repositories. Every test creates its source checkout, nested
project, managed-worktree root and, where publication is involved, a bare remote inside one
temporary container. The test removes that whole container afterwards, so it cannot mutate a
developer checkout or leave branches and worktrees behind.

The fixture process has fixed output and two deliberately small behaviours: commit one known
file, or leave that file dirty. It is not an `AgentKind`, is never offered beside Claude or Codex,
and has no Draft settings. That boundary is intentional: the application should not acquire a
shipping provider merely to make its transport deterministic in tests.

The suite covers the durable local states (`active`, `integrated`, `kept`, `needsAttention` and
`published`) and the remote cleanup outcomes (`waiting`, `deleted`, `alreadyAbsent` and
`ownershipLost`). Publication uses production Git commands against a local bare remote plus a
fixed provider responder: GitHub's HTTP fixture preserves its existing path, while the GitLab
fixture records authenticated CLI requests and proves one merge-request POST. The cleanup
scenarios separately prove the shared exact-revision lease check before branch deletion.

Most scenarios prove provisioning, the process working directory, Git handoff, local delivery,
publication and disposal directly. Their final output line models the fixture asking to archive,
which keeps the state matrix small and makes failures local. They provision with
`.inside(<container>/workspaces)`, except the one that proves the default: it provisions
`.preferred(.besideRepository)`, which puts the sibling of `<container>/source` inside the same
container, and checks the source stays clean, the lock is recognised, and the merge disposes of it.

One whole-app scenario crosses the remaining boundary. A per-session DEBUG-only launch-plan
override starts the same deterministic fixture in a real terminal controller. The child reports
`turnStarted`, commits its known file, sends `archive_session` to the session-scoped loopback MCP
URL, reports `turnFinished`, and waits for Threading to terminate it. Production request decoding,
lifecycle relay, turn-end scheduler and `SessionCoordinator` then integrate the commit, archive
the session and dispose the worktree. The override cannot replace an existing controller and is
removed on discard, so it cannot become an agent identity, capability, or Draft setting.

These local tests deliberately stop at real hosted accounts. The live test below proves the real
GitHub transport and credentials; a local bare remote or fixed adapter cannot prove that a forge
accepted a change request or enforced its review lifecycle. GitLab coverage exercises the real
`glab api` invocation contract through an injected process boundary without reading or spending a
developer's GitLab credentials.

## Live GitHub proof

`ManagedWorkspaceGitHubE2ETests` is an explicit destructive test against the private
`everlof/threading-managed-workspace-e2e` fixture. Ordinary test runs skip it. Opt in with the
exact repository value as an Xcode build setting:

```sh
scripts/test.sh fast \
  THREADING_GITHUB_E2E_REPOSITORY=everlof/threading-managed-workspace-e2e \
  -only-testing:ThreadingTests/ManagedWorkspaceGitHubE2ETests
```

The fixture requires Git push access and a native GitHub API credential. Locally it deliberately
uses the same login-shell `gh` credential path as the app. In CI, do not copy a developer's broad
OAuth token: install a GitHub App or use a fine-grained token whose repository selection contains
only this fixture and whose permissions are **Contents: read/write** and **Pull requests:
read/write**.

Each run creates a disposable base ref and lets production code publish an opaque head ref, open
a draft PR, retain the head while the PR is open, close the PR, and lease-delete both refs. The
closed PR remains as immutable GitHub history; no `e2e/*` or `threading/*` branch may remain.
Best-effort cleanup uses the recorded revisions so an assertion failure cannot delete a ref that
somebody moved.

## Prior art and the chosen boundary

The shape takes useful pieces from several tools without adopting their branch-first assumption:

- t3code makes a worktree a per-thread launch choice, runs repository setup hooks, and adapts its
  finish action between commit, push, and pull-request creation;
- Conductor treats one agent task as one isolated workspace;
- Codex demonstrates that a managed worktree can be detached rather than branch-named;
- Worktrunk's transactional merge posture inspired proving the integration before disposal.

The resulting boundary keeps isolation local by default: session ownership supplies the name and
detached history removes branch garbage. Publication is a separately authorized lifecycle that
introduces only a deterministic remote ref, records the resulting review before disposal, and
never turns the source checkout into its staging area.
