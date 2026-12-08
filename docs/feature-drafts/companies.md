# Companies: logins grouped by who pays, and switching within them

**Status: approved 2026-12-07, building.** David reviewed a Swedish mockup
(`.build/kvarn/index.html`, local only) and answered its decisions the same day; they are recorded
below as D1–D12. Each rollout step moves its durable decisions into `docs/architecture/` (mostly
[`accounts.md`](../architecture/accounts.md), [`limit-recovery.md`](../architecture/limit-recovery.md)
and [`control-plane.md`](../architecture/control-plane.md)) and keeps `USER_GUIDE.md` in sync. When
the last step lands, this file shrinks to a pointer.

## The problem

Threading routes several logins per CLI. David's are families that belong to different payers:
Sonda (Claude `sonda-01`, `sonda-02`, `sonda03`, Codex `sondacodex`), Rinda (`rinda01`–`03`,
Codex `rinda-ventures`), and personal or other logins. Today the only way to say "this work is
Sonda's" is a per-project Default Accounts list, and the only automatic answer to a usage limit is
a per-chat or per-checkout recovery policy that defaults to `flagOnly`.

What the local history showed (2026-10-24 to 2026-12-06, Sonda projects, read-only analysis of
`threading.db`, the event journal, transcripts and `UsageLimitHistory`):

- **127 refused turns** (80 incidents) in 34 sessions. 54 were in subagent children, 49 of those on
  the Fable weekly window. 21 of the 32 subagent children ran `claude-fable-5-2`; parents ran Opus.
- **14 of the 15 Sonda projects have no Default Accounts** — they are worktree projects, and they
  are where the Fable children ran. A per-project list does not reach them.
- **The limit strip suggested a non-Sonda login in 72 of 97 offers** (rinda01, rinda02, Everlof,
  Daniel Block): when no listed login has room the strip falls back to every login.
- **No automatic recovery ever ran** (policy `flagOnly` everywhere). David made 26 account moves by
  hand, 22 within Sonda, 11 of them from the iPhone.
- On 2026-12-06 four Fable children stopped at 12:35; two were moved by hand to `sonda-01`, whose
  Fable window had been spent since 05:09, and resumed only at 20:33 after a manual model switch.

Why a subagent stops today (code as of 2026-12-07):

1. A same-runtime child starts on its **parent's login** (`SpawnChildChoices`), even when that
   login is spent for the child's model.
2. Children are **native conversations by default**, and native conversations have **no automatic
   recovery** under any policy (`LimitRecoveryCoordinator` polls terminal controllers only).
3. A **terminal** child moved by a policy sits dormant: `reopenIfShowing` does nothing off screen,
   the continuation waits as `.noLiveSurface`, and fails after 60 minutes.
4. The **parent is never told**: no mail on a limit stop, and the recovery continuation counts as a
   human turn, so even a recovered child's final reply is not mailed back.
5. Codex **terminal** sessions have no limit detection at all (`ObservedUsageLimit` has no Codex
   record); native Codex only flags.

## Product contract

A **company** is a named, ordered group of logins that share a payer and a data boundary. The
feature is **off by default** (Settings ▸ Companies ▸ *Group accounts by company*); switched off,
everything behaves exactly as before and no company data is consulted, though it is kept.

With companies on:

1. **Every account list groups by company first** (Mac and iPhone): companies by name, Finder
   order; logins inside by their printed name, Finder order, providers mixed, as today; logins in
   no company last under **Other accounts**. The current login is marked where its name puts it.
2. **New work starts on a company login that has room**: new chats, subagents, automation runs.
3. **When a login runs out, the chat moves to another login of the same company and the same
   agent, keeps its model, and continues by itself** — on or off screen, terminal or native, parent
   or subagent. When the whole company is out, it waits for the company login that comes back first
   and continues there.
4. **Nothing automatic ever crosses a company** (a conversation's content stays with the payer whose
   login it ran on), **never changes agent mid-session**, never spends credits or upgrades, and the
   existing hop budget (three automatic moves per chat per rolling hour) still applies.

## Decisions

**D1. A company is stored once, as configuration.** `Company { id, name, members: [AccountID],
pick, switchesOnLimit, startsOtherAgent }`, a login in at most one company, members ordered.
Stored in `PreferenceStore` (it is a user's choice; tests must not write the developer's real
defaults), beside the feature switch. A login switched off or removed keeps its place in the
company, as it does in a Default Accounts list.

**D2. Grouping is one rule in one place.** A pure `AccountGrouping` turns logins into ordered
sections; every list surface asks it. Where a surface groups by runtime today (composer identity
menu, Continue with…, the iPhone's rails), the runtime does **not** become a second heading level:
each row already carries its agent mark, as the All Accounts fleet already does.

**D3. A project's company is explicit or inherited, never guessed from history.** Narrowest first:
the project's own choice (a company, or explicitly none) → the company of its main repository's
project, for a worktree project → the company that holds every login of the project's own Default
Accounts list → none. "Latest chat's login" is deliberately *not* a source: David runs Threading
work on a Sonda login. The project menu's **Default Accounts…** becomes **Company ▸** (Automatic ·
*name* / each company / No Company / Custom List…), where Custom List… is the existing editor.

**D4. A company is the project's default accounts list when the project has none of its own.**
`ProjectDefaultAccounts.list/pick` answer the project's own list first, then its company's members
and pick. Composer, automations and the iPhone's start path inherit this through the seam they
already share. A project with no company still starts on the app rule's login, but **never on a
login proven spent while another login of the same company and runtime has room** (the composer's
send-time substitution extends to that case). As built in step 4, only a draft that opened on the
company's pick (`.companyDefault`) is substituted again at the send. An app-rule draft that opened
with room is not moved at the send. If its login is spent by then, the refusal is handled by
switching (D6).

**D5. Subagents start inside the parent's company.** A same-runtime child starts on the parent's
company pick (metered on the child's model) instead of the parent's login when that company has
switching on; such a login needs no approval card, because the company's switch is the user's
consent for automatic use of its logins. `best` is restricted to the company. Another provider still
needs the card exactly as today (pre-selecting the company's login of that provider).

**D6. Switching is a fourth recovery scope.** `LimitRecoveryResolution` resolves session → checkout
→ **company** (of the session's current login) → Settings. A company with *Switch account when
usage runs out* on answers `resumeOnBestAccount` restricted to its own logins of the session's
runtime, ranked by the company's pick. The switch is **on by default for a new company**, visible
on its card. A chat can still say otherwise in its own **When the Limit Is Reached** fold.

**D7. Automations decide for themselves.** The automation editor gets **When the limit is reached**
(Follow Company / Stop), written into each run's session-scope policy. Today a refusal inside a run
settles the run; with Follow Company and a company that switches, the run moves and continues.

**D8. When the whole company is out, wait for the first login back.** Instead of degrading to
`flagOnly`, the session waits for the soonest reset among its company's same-runtime logins that
meter its model, then continues there (moving first if that login is not its own).

**D9. Switching reaches every surface.** Native conversations get the policy hook; a session moved
automatically is relaunched in the background and continued (terminal: the kept-awake relaunch
path, typed after `SessionStart`; native: `wakeAndDeliver`). The recovery continuation is
agent-originated, so a child's final reply is mailed to its parent, and the parent gets one mail
when its child is waiting for a reset (with the time). `watch_session` says a parked child is
paused at its limit, not that it finished.

**D10. The limit strip stays inside the company.** Its one-press offer never names a login of
another company. **Move to Account** still lists every login, grouped.

**D11. No automatic model fallback.** Switching Fable → Opus is case by case. Instead a **manager
can change another chat's model** (and a parent its own subagent's) through the control plane, so
David does not have to do it by hand.

**D12. Starting new work on another agent is a company setting, off by default** (confirmed by
David on 2026-12-07, after the meaning was spelled out). When on, a company's mixed list may choose the runtime for
work where no agent was chosen (a fresh draft that follows the project, a subagent spawned without
`provider`, an automation run on the project default) once every login of the default runtime is
spent. Never a running chat, never an explicit agent choice.

## Prerequisites found in the history (step 1)

- **Fable readings disagree by source.** `claudeLocalCache` reported 0% on the Fable window while
  `claudeAPI` reported 100% (`claude-sonda03`: 14 of 14 cached samples at 0%; `sonda-02` flips
  between 0 and 1), so the strip offered "7d Fable 0%" for a spent login. An automatic move must
  never trust that.
- **A move made from the iPhone re-reads the copied refusal.** Session 67F2EEF0, 2026-12-05 19:47:
  "Session account changed remotely" → relaunch → "Usage-limit refusal read from a transcript" with
  the old weekly sentence → flagged again. The Mac's move path seeds `transcriptWasMigrated` and
  `accountWasMigrated`; the remote path must use the same routine.

## Seams (verified 2026-12-07)

- Logins: `AgentAccountDiscovery` (per provider; preferences applied in `applyingPreferences`,
  `AgentAccount` rebuilt at two more sites), change signal `AccountPreferencesDidChange`.
- Name order: `AccountUsageFleetView.stablyOrdered`. Eight call sites write
  `AgentKind.allCases.flatMap { … }` inline.
- New-chat pick: `ProjectAccountOrder` (pure) and `ProjectDefaultAccounts` (`list`, `resolve`,
  `substitution`); used by the composer, `TriggerLaunchLogin`, `RemoteProjectDefaultLaunch` and
  the subagent other-runtime default. (`pick` and `listedDestinations` went in steps 4 and 5.)
- Recovery: `LimitRecoveryResolution`, `LimitRecoveryCoordinator.armAccountResume` /
  `resolveResumeTarget`, `LimitEscapeRanking.listed`, `LimitEscapeSuggestion` (strip candidates and
  warming), `SessionCoordinator+LimitEscape.performLimitEscape`, `LimitRecoveryBudget`.
- Destinations: `SessionMigration.destinations` also feeds Move to Account menus and the remote
  move, so the company boundary is a *separate* filter used by policy, strip and warming only.
  Since step 5 its one owner is `LimitRecoveryBoundary` (policy move, D8 wait, strip, warming,
  Keep Running); the subagent `best` (step 4) and `moveSessionToAccount`'s `best` are still copies.
- Subagents: `SpawnChildChoices`, `SupervisionCommandService` (approval, `best`),
  `SubagentReportBack`, `SessionWatchCenter`, `MailHumanTurn`.
- Background relaunch: `SessionKeepAwakeCoordinator.agentWasReplaced` →
  `performKeepAwakeStart`.
- Native refusal: `ConversationViewController` failed `turnFinished` → `UsageLimitStop.recognised`.

## Rollout

Each step lands green on its own (`scripts/test.sh` fast plan), with tests, docs and `USER_GUIDE.md`
for what it ships.

1. **Prerequisites.** The two bugs above, each with a regression test.
2. **Model.** `Company`, `CompanyID`, `CompanyStore`, the feature switch, `AgentAccount.companyID`,
   `Project.company` (explicit choice) and `ProjectCompanyResolution` (D3), the pure
   `AccountGrouping` (D2), name suggestions from login families. No UI.
3. **Settings ▸ Companies and the project menu.** The page (switch, company cards built from the
   fleet's rows with move/remove, pick, the two switches, projects, suggestions, Other accounts
   with Add to, New Company) and **Company ▸** on the project row. Render tests.
4. **New work on the company.** D4 and D5, plus D12 if confirmed.
5. **Switching.** D6, D7, D8, D10, journal records and the receipts (ribbon, hover line).
6. **Switching everywhere.** D9.
7. **Manager model change.** D11.
8. **Grouping on every Mac list.** Fleet tables (All Accounts, Settings ▸ Usage, Default
   Accounts editor), themed menus and pop-ups (composer identity menu, Move to Account, When the
   Limit Is Reached, Continue with…, automation account, subagent approval card), and the settings
   tables (Agents & Accounts, Usage Windows, child-chat permissions, onboarding, usage dashboard).
9. **iPhone.** Company on the account DTOs (optional fields), grouping on its lists and the widget's
   account list.

## Scaling gate

Logins are capped at 32 by discovery; companies are bounded by logins. Grouping is O(logins) over
in-memory values, run when a list is built or a draft resolves, never on layout, scroll or usage
ticks. Project company resolution reads cached project and repository identity, no filesystem or
git process on the main actor.

## Out of scope

Codex terminal limit detection (gap 5), switching before a refusal (pre-emptive moves at a
threshold), moving a chat back when its first login resets, and any cross-company or
cross-provider move of a running conversation.
