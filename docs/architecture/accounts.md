# Accounts and Usage

Multiple logins per CLI, how they are discovered and named, and the rate-limit readings shown beside them.

Part of the [CLAUDE.md](../../CLAUDE.md) index.

Both CLIs support multiple logins via `CLAUDE_CONFIG_DIR` / `CODEX_HOME`. Legacy accounts are
discovered from the filesystem, not from aliases, so they are found regardless of shell setup;
aliases are read only to supply a friendly label. Locations created through Threading are merged
from `AgentAccountLocationRegistry`, a bounded `PreferenceStore` record of provider, handle and
absolute config path. That second admission path matters for provider credential stores such as
the system Keychain, where a completed login can be real without leaving the old filesystem marker.

Admission requires either provider-owned filesystem proof (`.claude.json`/`settings.json` for
Claude, `auth.json` for Codex) or a registry entry written only after the provider's own status
command verified that exact isolated home. Registry discovery still requires the directory to
exist, rejects duplicates and never reads credential material. Two things are deliberately
excluded: Claude Science data roots
(`~/.claude-science`, or any root carrying `install-id` + `runtime/` + `orgs/`), which hold
Claude-shaped state but are not login slots; and aliases that set no config directory.
Claude and Codex use portable location rules shared with the experimental Linux host. Claude
Science roots are refused even if a settings marker is present; a legacy named Claude handle
requires its exact `HOME/.claude-*` directory and `.claude.json` or `settings.json`. A verified
macOS registry location may use another directory without a marker. The standard Claude handle
always means `HOME/.claude`, because launch clears inherited `CLAUDE_CONFIG_DIR`. Codex's
standard handle always means `HOME/.codex`, because launch clears inherited `CODEX_HOME`.
Legacy named Codex handles require their exact `HOME/.codex-*` directory and `auth.json`; a
verified macOS registry location can stand in for the marker when the CLI uses the keyring.
Duplicate handles at different homes are withheld instead of choosing a login by discovery order.
If a verified Claude record uses a new handle for a marker-backed legacy home, discovery keeps
the legacy handle at that path so sessions already storing it remain routable. The registry alias
does not create a second visible account.
Linux reads neither the macOS registry nor credentials. Its diagnostic window discovers at most
31 named legacy homes per provider on a worker at startup and presents them beside the standard
home in a native picker.
Choosing one changes only future launches; a stored session keeps its own handle on resume.
The Linux headless `resume-claude` path reads one indexed saved row, resolves that stored handle
under the current `HOME`, and requires the exact transcript in that account before reusing the
session identity. It does not create a fresh conversation when the saved file is missing.

Background title readers use `allAccountsAfterDiscovery` / `discoverAccount`: main captures the
bounded registry records, one serial worker performs cold filesystem discovery through the shared
cache, then main resolves current presentation preferences. Lookup among prepared accounts keeps
disabled-session routing and the preferred/default fallback without a second scan. The synchronous
APIs remain for existing callers; a cache lifetime alone is not an off-main guarantee.

`AgentAccountSetupCoordinator` is the only writer of those records. It derives a bounded alternate
home from a user-facing name, starts `claude auth login` or `codex login` under the corresponding
environment variable, reads that login's output only for the link described below, then runs
`claude auth status --json` or `codex login status` in the same environment. Codex setup requests
its documented file credential store so separate `CODEX_HOME` values remain separate; Threading
records the location, not `auth.json`. A verified Claude login also has the CLI's first-run flag
set, so the first chat does not ask for the same sign-in again (see below). Failed, cancelled,
timed-out or unverified attempts are never admitted. Settings' **Reconnect** repeats the provider-owned browser login against the same
home and does not replace or delete anything on disk.

The setup preflight resolves the selected executable through `AgentCLIProbe`, shared with
availability and update checks. Local client selection and the separately captured project PATH
are owned by [managed agent installations](managed-agents.md). Installing or selecting a client
does not change these account homes.

This is still a non-interactive login shell. A PATH entry exported only by `.zshrc` is not present
unless the login profile also exports it; accepting profile output does not source interactive
startup files or invent a separate executable selection for account setup.

### The sign-in link, and why the login's output is read at all

The login child used to get `/dev/null` on all three descriptors, on the reasoning that a login
Threading could not read was a login Threading could not leak. What that actually bought was a
flow with exactly one browser in it: whichever one LaunchServices calls default, in whichever
profile is signed in — no private window, no second work account, no other browser. Both CLIs
already print the URL as a fallback for precisely this situation, and `/dev/null` was where that
line went.

So the login now runs with pipes, and `AgentAccountSignInScanner` reads its merged output for one
thing: the first absolute `https` URL. It stops looking the moment it has one — every later byte
is read and discarded, because the pipe still has to drain or the CLI blocks — and until then it
carries only an unterminated candidate, bounded, since a 500-character URL does not arrive in one
`read(2)`. The URL is published as `AgentAccountSignInPrompt` on the `.running` state and shown by
`AccountSetupCardViewController` with Copy Link and Open. Nothing else from that output is kept,
logged or shown.

**The two adapters need different links, which is the whole reason `acceptsPastedSignInCode`
exists.** Measured by running each CLI against a scratch home with a shim on `PATH` recording what
it handed `open`:

- **Codex** prints its loopback redirect (`redirect_uri=http://localhost:1455/auth/callback`) on
  stderr — the same URL it opened. Finishing it in any browser on this Mac completes the login by
  itself, so its row is a link and nothing else. The line above it names the loopback *server*
  (`http://localhost:1455.`), which is why the scanner takes `https` only: that address is a
  callback endpoint, not somewhere to send a person.
- **Claude Code** keeps the loopback redirect for the browser it launches and prints a *different*
  URL on stdout, one whose `redirect_uri` is `platform.claude.com/oauth/code/callback` — a page
  that displays a code, with `Paste code here if prompted >` waiting on stdin. Its printed link is
  therefore only usable if that code has somewhere to go, so its row also carries a field.

That field is the one place Threading touches anything of the person's login, and it holds it for
no longer than a write: `submitPastedCode` sends the line to the child through
`AgentAccountSignInInput` — a queue-confined descriptor owner, so the syscall is not on the main
actor — and stores nothing. It is a single-use authorization code, and the PKCE verifier that
redeems it never leaves the CLI, so this stays a keystroke relay rather than Threading holding a
credential. On a tty the printed URL is the same one; a PTY buys nothing here and was tried.

### Why Add Login also finishes Claude Code's first run

Adding a Claude login used to cost two sign-ins: one in Settings, then a second in the first chat
on that login. It was not a different credential or a routing mismatch — the two used the same
home and the same login. The cause is in the CLI, read from the 2.1.287 bundle and confirmed
against the backups of a login added through Settings:

- `claude auth login` stores the credential and writes `oauthAccount` into `<home>/.claude.json`,
  but its browser path never sets `hasCompletedOnboarding`. Its refresh-token path
  (`CLAUDE_CODE_OAUTH_REFRESH_TOKEN`) does set it. The first backup of a home made through Settings
  had `oauthAccount` and no flag.
- An interactive `claude` runs its first-run walkthrough whenever that flag is missing. For a
  subscription install, the walkthrough always includes the sign-in step, whether or not a
  credential is already stored. So the first chat showed the theme picker and then "Select login
  method", and the person signed in again.

So once the status command has verified the login, `AgentAccountSetupProvider.settleFirstRun`
sets that one key through `ClaudeOnboardingMarker`. This local provider-state update is
deliberately narrow. It sets one key and only after verification.
It never creates the file, and it refuses a symlink, an oversized file, or anything that is not a
JSON object. It takes the CLI's own `proper-lockfile` lock (`.claude.json.lock`, which goes stale
after 10 s) and stays out if a live CLI holds it. It writes atomically with the original file mode.
Every other key keeps the CLI's value, but not the CLI's formatting or key order, which the CLI does
not depend on. If the marker cannot be set, the person gets the old second sign-in, never a failed
login. Skipping the walkthrough also skips its other steps, all of which stay available afterwards: the
theme picker (the CLI uses its default until `/theme`), the security notes, and the terminal-setup
offer (`/terminal-setup`).
Codex is untouched: no repeated sign-in has been seen after `codex login`.

### One-year tokens

A Claude browser login has to be renewed about monthly. `claude setup-token` mints a token that
lasts a year, and the CLI reads it from `CLAUDE_CODE_OAUTH_TOKEN`. The CLI never stores it: it
prints the token and leaves keeping it to whoever asked. So a login that should skip the monthly
sign-in needs Threading to hold the token, and this is the **one credential Threading keeps**.
Browser logins are unchanged: their credentials stay with the CLI, and Threading still never reads
them.

What was measured or read from the 2.1.287 bundle, and what each fact decided:

- **A token outranks the stored login, and it does not fall back.** On a 401 the CLI logs that it
  is "keeping the user-supplied CLAUDE_CODE_OAUTH_TOKEN instead of adopting the stored
  credential". So an expired token breaks its login until it is replaced or removed. The row says
  when it runs out. Expiry is counted from saving, because the token is opaque, and the warning
  starts 21 days ahead.
- **`claude auth status` accepts any token.** With a made-up value it answered `loggedIn: true`,
  `authMethod: oauth_token` and no `email`. So saving checks only the token's shape
  (`AgentAccountTokenFormat`); whether a token works shows in the first conversation. An
  alternate login keeps its name, because `AccountName` reads `.claude.json`. `AccountEmailProbe`
  does not inject the token, so the default login's address still comes from its browser login.
- **A token can only run models.** Per the CLI's documentation it cannot start Remote Control or
  fetch claude.ai connectors; MCP servers configured locally still work. That decides whether a
  token is wanted at all, so it is stated where the choice is made and stays visible on the card.
- **The CLI can also read the token from an inherited descriptor**
  (`CLAUDE_CODE_OAUTH_TOKEN_FILE_DESCRIPTOR`). A fake token sent that way reached the server and
  came back 401. It is not used: a `threading-ptyd` spawn takes an environment, not descriptors,
  and the login shell sits between Threading and the CLI.
- **The CLI withholds `CLAUDE_CODE_OAUTH_TOKEN` from the commands it runs.** The variable is on
  the bundle's list of credentials it strips from child processes. This was read from the code,
  not yet measured with a real token.

**Delivery is through the environment, never the command line.** `AgentAccountRouting.route`
decides once per launch and returns the `env` words plus an `AgentCredentialEnvironment`. The
plan carries that as `AgentLaunchPlan.credentialEnvironment`, which every transport merges: the
local PTY, a local `threading-ptyd` spawn, the native stream, the usage-window poke, and Settings research with its
`auth status` check. The command line is what `EventLog` records at every launch, what the info
panel and the daemon's journal derive from, and what `ps` shows. `ShellCommand` can only emit
quoted words, so the token could not be expanded there safely, and it never is. The credential
types print `<redacted>` in their descriptions and mirrors, so a plan or launch interpolated into
a log line cannot carry the value.

Remote chats have a separate, explicit transfer boundary. The host editor's **Use this Mac's
login for remote chats** setting defaults off, including for old host records. Enabling it
authorizes copying only the selected Claude or Codex login to that SSH destination; it does not
remove the local login. `RemoteConversationAccount` reads a bounded regular credential file or
an already-granted Claude Keychain item on a worker. Claude setup tokens use the existing token
vault. Codex uses its documented `auth.json` file; keyring-only Codex logins cannot be exported
by this path. No preferences, hooks, MCP configuration or conversation history are copied.

Transfers use SSH pipes, never command arguments or diagnostics. Each copied account gets a
deterministic private directory (0700), with atomically published credential files (0600).
Usable remote credentials are preserved because the remote CLI owns refresh-token rotation.
For Claude browser logins, launch preparation reads at most 64 KiB of the selected remote
credential on the serial worker. A nonempty file is not proof of a login: after refresh fails,
Claude can leave JSON with empty access and refresh tokens and zero expiry. Missing, cleared or
expired credentials recover from a currently usable selected Mac login under the same standing
copy consent. A healthy remote login never needs a Mac Keychain read. If the Mac cannot supply a
current credential and the remote still has a refresh token, the CLI keeps its chance to refresh;
otherwise preparation reports the existing provider-specific recovery error. A digest is checked
again after staging and immediately before replacement so an observed intervening CLI refresh
wins. This is launch-time recovery, not background synchronization or provider token refresh.
Codex and saved Claude setup tokens retain their existing create-only transfer behavior.
A chat remembers
its chosen account namespace, so turning off future transfers cannot redirect an existing chat's
history. An older remote terminal transcript keeps the host's default account when opened as a
native chat. New chats with copying disabled also use the host's default login, regardless of the
Mac account picker. Claude Keychain export never prompts from launch or polling: the existing Privacy
grant flow remains authoritative. SSH trust and credential-copy consent are host-owned settings,
not extension capabilities. Use a new chat after changing which login a host should use.
An export refused by the Keychain records its availability and reports a specific access-required
failure, with a Privacy Settings recovery action. A missing or invalid credential instead names
only its own provider's reconnect steps. A valid credential file can still supply the login when
Keychain access is unavailable; neither branch prompts during launch.
Copied Claude accounts also set or clear the setup-token variable after the host's login profile
runs. Copied accounts reassert their private configuration directory and clear provider API-key
overrides exported by that profile, so those values cannot replace the selected login. Host-owned logins
retain the host profile's authentication environment.

Terminal and native launches both await `RemoteConversationAccount.prepared` before spawning.
The terminal controller surveys the daemon first: reconnecting to an existing process neither
copies a login nor changes its account. A fresh terminal launch pins the prepared namespace in
the session, and generation checks discard late preparation results after cancellation/retry.
Failure to prepare the selected login refuses launch instead of opening an unsigned-in CLI.
Account discovery and the serial credential worker stay off-main; each launch handles one
selected account, at most one 64 KiB remote credential and one 64 KiB local credential.
There is no account-directory scan or polling. Regression coverage includes the cleared-token
shape, fresh and expired credentials, unavailable Keychain access, and an opt-in Linux SSH lane
(`RemoteClaudeLoginRecoveryTests`, `THREADING_REMOTE_LOGIN_RECOVERY_TEST=1`) with synthetic
credentials that checks recovery, intervening refresh, permissions, symlinks and input bounds.

A newly copied Claude account also gets a minimal `.claude.json` with
`hasCompletedOnboarding: true`. This initializes only Threading's private remote account after
the selected login has been copied; it does not copy local preferences or replace existing
provider state. Without that flag the interactive CLI repeats its sign-in walkthrough even
though its credential is present. Host-owned accounts are unchanged.

**Every other login unsets the variable.** A login without a token gets `env -u
CLAUDE_CODE_OAUTH_TOKEN` beside its config-directory word. `AgentEnvironment` already drops an
inherited token, but a login shell's profile can export one again after that. Without the `-u`,
every Claude session would sign in as the token's account while Threading named and metered the
one chosen. All `env` options must precede every `NAME=value` assignment: macOS stops parsing
options at the first assignment, so a later `-u` is treated as the executable and exits 127 before
Claude starts. The routing test executes the real shell command for default and alternate homes,
with and without a saved token, and checks the child's resulting environment.
The `-u` cannot protect the token login itself: a profile export overrides Threading's
value there, because the profile runs later. Exporting a token in a shell profile is the documented
way to use one outside Threading, so the guide says not to combine the two.

**Storage.** `AgentAccountTokenStore` is one Keychain item per login. The service is
`codes.threading.agent-account-token.v1`, the account is `AccountID.rawValue`, and the secret is a
versioned JSON document holding the token and when it was saved, so the date cannot drift from the
secret. It uses the protected data-protection Keychain where the build can, which is out of reach
of an agent's `security` command. `AgentAccountTokenVault` reads the listed logins on a utility
queue at startup and whenever the Accounts page opens. A launch, which is built synchronously on the
main actor, then answers from memory. A launch that beats that read reads its one item inline, as a
backstop. Hosted tests and isolated UI scenarios get a vault backed by memory, so no test reads or writes the developer's
tokens. Remove deletes the item, and Reset Everything erases them all
(`AppDataResetFlow`), since nothing else would.

**Saving** goes through `ConfirmationPrompt.storeAccountToken`, which is always asked
(`.securityGrant`): it hands every session on the login a year of unattended sign-in and changes
what the login can do. The sheet shows the mint command with Copy Command, a masked field, and the
models-only caveat.

Opening the token prompt reads only prepared identity and token values. Accounts preparation
warms login emails on a utility worker; a cold click uses the generic account wording rather
than reading a provider file on main. The masked field is an `NSSecureTextField` owner with a
secure cell and shared themed chrome. AppKit rejects a secure editor delegated to an ordinary
`NSTextField`, even if its cell is secure; the attached-panel interaction test must enter text
and dismiss the prompt, not merely inspect the cell type.
Account binding, confirmation, format validation, Keychain storage and credential delivery remain
host-owned; theme customization changes only the shared presentation.

The command is routed to the login: `CLAUDE_CONFIG_DIR=<its folder> claude setup-token`, or the
bare command for the default login. Routing is for correctness, not safety. `setup-token` runs the
browser flow with `inferenceOnly` and a one-year expiry, then only displays the token. It skips the
step that saves credentials, so an unrouted run never touched the default login. The folder supplies
that login's settings, such as `forceLoginOrgUUID` and the policy that may forbid long-lived tokens.
**It does not choose the account.** The authorize URL carries no login hint, so the token belongs to
whichever claude.ai account the browser approves it as. That is why the sheet names the account by
its address whenever `AccountAvatarStore` or `AccountEmailProbe` knows it. The card, `AccountTokenSectionController` on Agents & Accounts, lists every
Claude login with one status line: browser sign-in, until a date, runs out soon, or ran out.

Still open: usage readings for a login that uses a token. `ClaudeUsageFetcher` reads the browser
login's credential, and that credential stops being refreshed once the token replaces it. Whether
the usage endpoint accepts a token decides whether the fetcher should use it, and that needs a real
token to measure.

**Where a login is *chosen*, it is named after the person** (`AccountName`), not after the
alias. An alias is named after the agent — `claude-nhartley`, `claude-ikeller` — so a menu of
them asks the user to tell two logins apart by four characters in the middle of a word, and
`AccountBadge`'s initial has the same collision (both are `c`). The name is derived from the
login address instead: `nova.hartley3@example.com` → `Nova Hartley`, dropping trailing digits
because they are almost always "that address was taken". Names are resolved for the whole
*list* at once, since the failure being avoided is only visible across it — two logins
belonging to one person derive the same name, and a menu offering it twice is worse than one
offering two aliases, so a collision falls back to the address. The alias still names sessions
and still appears in the accounts settings page, which is where it is edited.

An explicit name typed in Settings outranks that email-derived answer everywhere, including the
identity chooser beside the account image. `AgentAccount` carries the override's provenance as
well as its resolved display name so `AccountName` cannot mistake the automatic email name for a
higher-priority answer. The field commits when editing ends and again when the Settings page
closes; pressing Return is not required to preserve an edit.

`AccountEmailProbe` exists because the **default** Claude login is the one account that cannot
be named from disk: alternates record `oauthAccount.emailAddress` in their own `.claude.json`,
while `~/.claude/.claude.json` carries a hashed `userID` and nothing else — its identity is in
the Keychain, which this app never reads. `claude auth status --json` reports `email`, honours
`CLAUDE_CONFIG_DIR`, and needs no token of ours, so the one unanswerable account is asked
directly. It costs a subprocess, so the answer is cached in `UserDefaults` and the probe runs
at most once per account per install — an address does not change while a login does not. Only
Claude: Codex's `id_token` already carries its `email` claim.

**An account can be switched off** (`AccountPreference.isDisabled`). The account *is* a config
directory, and deleting one is the CLI's business, not a settings pane's. So the switch changes
what is **offered**, nothing else — `AgentAccountDiscovery.accounts(for:)` returns the enabled
logins and `allAccounts(for:)` returns every login Threading lists. The filter lives at that seam
rather than at the thirty call sites that list accounts, because the other arrangement fails
silently: one menu keeps offering the login the user turned off and nothing says which menu was
missed.

Two places deliberately see a disabled account anyway. `account(for:handle:)` searches
everything, because a session records the account it started on and a resume must route back to
it — the account sticks to the session, switch or no switch. And the accounts pane lists
everything, since it is where a login is switched back on. `AccountName` also resolves against
every sibling: a disabled login still owns the address that would make another one ambiguous.

#### Removing a login from Threading

The stronger answer, for a login the user is done with rather than resting: **Remove** in
Settings ▸ Accounts sets `AccountPreference.isRemoved`, and the login leaves every list —
`allAccounts(for:)` drops it at the same seam, so the usage pages, the fleet, the limits, the
project editors and the phone's catalogue cannot miss it, and Settings' own account card loses
it too. Still nothing on disk is touched: not the folder, not the sign-in, not the transcripts.
`account(for:handle:)` and `discoverAccount` search `everyAccount(for:)`, so the sessions already
on it keep resolving and resuming on it; a removed login is never `isEnabled`, whatever its switch
says, so nothing offers it for new work.

- **The way back is on the page, so nothing asks first.** Removed logins get a card of their own
  under the account card, each with **Put Back**, which clears the flag and leaves the switch and
  the presentation as they were — the line the confirmation register draws for archiving. The
  page reads `everyAccount(for:)` once and splits it, so a test stating its logins states the
  removed ones the same way and never reaches the real home directory. Signing the same home in again through Add Login or Reconnect also puts it
  back, since a login verified and still hidden would be a dead end.
- **Project lists keep it**, as they keep a switched-off login, read as `unavailable(.removed)`
  ("Removed from Threading") and never chosen — so putting it back restores every list exactly,
  and removing writes nothing to the project graph. A phone sees it as an unavailable login.
- **A removed login stops competing for names.** `resolvingPresentation` names the listed logins
  among themselves, so removing one of two same-named logins gives the other its plain name back;
  the removed one is named against everything, for the sessions it carries.

**A presentation edit is not a change to the project graph.** Renaming a login, choosing its
icon, or switching it off writes to `AccountPreferencesStore`, which posts
`AccountPreferencesDidChange` itself on every write. The Accounts page used to post
`ProjectsDidChange` on top of that — the app's structural event, whose default `.structure` impact
rebuilds the sidebar outline, reindexes transcript and navigation search, republishes every
extension host fact, re-evaluates curfews and reconciles the remote mirror. For a rename.

The two surfaces that were relying on it are the sidebar's account chip and the composer's
identity chip, and both now observe the account event and restamp their visible rows: `refreshRows`
and `refreshChips` respectively, each already the bounded restamp its owner used for other narrow
events. Everything else that draws an account — the usage pages, the fleet popover, the extension
snapshot journal, the remote mirror, onboarding — already observed `AccountPreferencesDidChange`.
`AccountBadge` is the one place a rename could still be lost: its cache key is what the chip
*draws*, and the name is not drawn (the initial comes from the login address), so the
accessibility description is restamped on the cache-hit path rather than being part of the key.

A new login is still structural — a row appears — and `AgentAccountSetupCoordinator.complete`
posts that event itself. Limit edits announce themselves through `CustomLimitsDidChange`.
The page's own repair, and the 80 ms hiding inside it, are in
[`performance.md`](performance.md#renaming-a-login-in-settings-measured-2026-09-05).

The presentation action is **Restore Appearance**. It clears the display name, short name,
legacy emoji, shared account style and all surface overrides, leaving enablement, credentials,
sessions, model choices and every usage reading untouched. Shared defaults still apply.

**Refresh Models** is a host-owned action in Agents & Accounts and the command palette
(`app.refreshModels`). `CodexModelRefreshService` refreshes every enabled Codex login through the
same routed installed CLI used for conversations. It runs only `initialize` and paginated
`model/list`, never starts a thread or turn, and leaves credentials with Codex. Both entry points
share one running job and per-account outcomes. Settings restamps just the refresh row; palette
invocation reports completion in an informational alert. Execution, account routing, result
validation, persistence, and availability remain host-owned; this is not an extension action or
a new customizable popover.

The shared `models_cache.json` is not authoritative across CLI versions. An older bundled client
can overwrite it with a smaller model list even while the current CLI offers newer models to
that same login. `CodexModelCatalogStore` therefore saves direct answers separately in
`codex-model-catalogs.json` under Threading's support directory. A later shared-cache write from
the same or a newer CLI can supersede that answer; an older client's write cannot. For file-based
logins, a changed authentication-file identity invalidates the direct answer. Keychain-only login
changes require another refresh, as no authentication-file marker changes. The store loads and
saves on its own worker and publishes immutable values; `AgentModelsDidChange` refreshes Mac
controls and the phone catalog.
Model visibility and explicit choices still use their existing account-specific rules.

Expected use is 1–8 accounts with roughly 8–30 models each. Admission stops above 32 accounts;
one background child runs at a time with a 25-second deadline, process-group cleanup, an aggregate
2 MiB output ceiling, and at most eight 64-model pages. Parsing and persistence stay off the main
actor. The deterministic child fixture exercises pagination, 512 models, timeouts, malformed and
oversized output, partial account failure, and an older cache writer after store reload.

**Model visibility is also scoped to the provider-qualified login.** The macOS launch popover
owns the edit affordance: hovering an unselected, non-default model reveals an eye-slash action,
and the same popover restores every hidden row. `AccountPreference.hiddenModelIDs` persists that
bounded set. Both the Mac composer and `/api/me` project the provider catalogue through the same
filter; an account-preference event invalidates the remote catalogue so a connected iPhone
refetches immediately. The inherited default and any explicit in-progress choice are preserved,
so changing visibility cannot strand the launch state. iOS deliberately consumes the result but
does not grow a second management surface.

**What a picker offers and what a launch accepts are one rule.** `AgentModels.launchableOptions`
is the catalogue plus the account's own configured default, which may be a variant no alias or
cache names (`opus[1m]`); the pickers and the automation catalogue filter it for visibility.
`AgentRunChoice` is the only judge of a model, effort and speed against it: `refusal` is the
phone's create gate, and `honoured` — the same gate applied one choice at a time, dropping what
fails to the login's default — produces the report-launch choices and a moved send's carried
choices, so neither can publish something the gate refuses. The rule used to be copied four
times and the copies drifted twice: once refusing a Fast the catalogue advertised, and once
refusing every phone chat on a login configured for `opus[1m]`, because the phone turns Auto into
the default's concrete id and the gate read the bare catalogue — with the refreshed catalogue
offering the same model straight back. `LaunchChoiceContractTests` holds the line: for logins
shaped like the real ones that broke, every combination the catalogue offers, and what the phone
sends for Auto, must pass the gate. A new launch choice or account shape belongs in that test.

An inherited Claude model may be named only by the last run, with neither a configured nor an
organisation default. The Mac picker still offers that row's effort levels while submitting a
nil model. Admission checks Claude's session-level effort contract in this case, just as the
launcher does; it must not require a model setting or pin the remembered model. Codex effort
admission still requires the resolved model's own catalogue. `LaunchChoiceContractTests` covers
the remembered-model picker row and persistence through `ProjectStore.addSession`.

A fresh composer in a project with [default accounts](#project-default-accounts) starts on that
list's first login with usage left, runtime included. Everywhere else it starts on the enabled
login this runtime most recently used, falling back to the standard login while it is on and then
the first enabled login. Recency comes from
`AgentSession.lastUsedAt`, not a second preference: moving a conversation after its selected model
runs out changes that same latest session's `accountHandle`, so the next chat follows the escape
instead of falling back to the exhausted login. Evidence from disabled or missing logins and from
archived sessions is filtered before recency, which lets the next-most-recent enabled login win
rather than jumping straight to standard. `preferred(among:for:recentlyUsedIn:)` is the pure form
of the rule.

Resolving this default is one allocation-free pass over in-memory session values when the composer
first enters a project or returns after a successful start. An ordinary detour keeps the existing
form whole; usage readings remain decision evidence in its menus and do not silently switch an
unfinished draft on the strength of a cached or unknown value.

The model-specific half is explicit preference rather than session recency.
`AccountPreference.newSessionRunChoice` holds the model and reasoning effort last accepted from
the Mac composer, keyed by the same provider-qualified `AccountID` as visibility and appearance.
Only a successful immediate start or reserved scheduled start writes it. Auto/Auto clears an
older pin; a model no longer published or now hidden is ignored, and an effort no longer offered
by the effective model is dropped. `lastReportedModel` remains evidence about what an unpinned
runtime resolved and is never reused as this configuration.

**Who a session runs as is one decision, so the composer's identity menu is one list.** It used
to be two sections — the selected runtime's logins, a separator, then the other runtimes — which
made every login of every *other* runtime two trips away: one to change runtime, another to pick
the login inside it, with a moment in between where the composer was pointed at that runtime's
preferred account rather than the one being aimed for. `identityItems()` now emits every login of
every runtime one row deep, and a runtime appears as a row of its own only where it offers no
login to name (it routes no accounts, or none were discovered). A row's represented value is a
`ComposerIdentity` — runtime *and* handle together — rather than one or the other: a menu that
returned a bare handle would let a Codex login set a Claude session's account, which is the shape
of bug the two-section menu could not have and this one could. Choosing any row resolves the
model and reasoning effort anew for that exact identity: its last successful choice wins while
still published, otherwise its own live defaults do.

Two invariants matter:

- **The account sticks to the session.** Conversations are stored per account, so a resume
  must route to the same account or the id will not be found.
- **The default account launches with `env -u`**, not a bare command. A login shell may export
  an override, which would otherwise silently route to the wrong account.

`AgentAccountRouting` is the single implementation of those invariants for both launches and
provider lifecycle commands. In particular, Codex archive/unarchive must address the recorded
session account: using a bare `codex archive` would file a matching id under whichever
`CODEX_HOME` happened to leak from the login shell, while Threading changed a different account's
record. See [the provider archive boundary](sessions.md#the-provider-archive-boundary).

These are Claude/Codex capabilities, not assumptions about every runtime. The fixed roster in
onboarding and Settings names every supported agent while keeping each sign-in boundary explicit:

- Grok supports a redirectable `GROK_HOME`, but multiple-login discovery and session movement
  have not been measured, so its single login remains inside the terminal UI.
- Cursor's `agent login` writes its token to the system Keychain. Measured `CURSOR_DATA_DIR` and
  `XDG_CONFIG_HOME` overrides do not move it, so Threading has no alternate home to route and uses
  that one Mac login.
- Antigravity signs in when the user runs `agy` once on the Mac (or `agy acp --login`) and
  chooses Google. The credential lives in the macOS Keychain, so there is likewise nothing for
  `env` routing to point at: no `.accounts`, and its row reads "Run agy once on this Mac and sign
  in with Google. Threading uses that login." under Cursor's owner label, "Mac login".
- OpenCode provider credentials and session data are shared while `OPENCODE_CONFIG_DIR` redirects
  configuration only, so it is not presented as a Threading multi-account agent. OpenRouter
  authentication and provider selection stay inside OpenCode (`/connect` and `/models`).

Only Claude Code and Codex rows receive **Add Login**. The other four use ordinary explanatory
status text rather than disabled controls, which would falsely present missing behavior as a
temporary state.

In the sidebar an alternate account is identified entirely by the session's icon slot — its
chosen emoji, else a letter badge (`c.circle.fill`) from its name — with the full name in the
tooltip. Rows carry no account text line, which keeps every session a single-line row.

This mirrors the logic in `~/repo/claudex` (`CredentialStore`, `HandoffLauncher`).

**Moving a conversation between accounts** (`SessionMigration`) exploits that a transcript is a
client-side file the CLI replays each turn, not server state bound to the originating account.
*Verified empirically*: a Claude transcript copied into another account's config dir resumed
with full context under that account. So a move is: copy the transcript into the target
account's directory and re-point `accountHandle`. Claude's destination uses the checkout where
the session will resume; Codex keeps its
account-relative global layout. A Claude move includes the parent JSONL and its adjacent
`<session-id>/subagents` directory, so a resumed panel agent can find its own history after an
account switch. Source child histories take precedence, while target-only histories survive a
return to a previously used account. Originals remain in place.

`TranscriptMigrationWorker` admits one copy at a time. Copying, history merging and recursive
cleanup run on its serial actor; only the account-row commit returns to the main actor. The
session is fenced against input and relaunch until completion, and an overlapping checkout move
is refused. For a live local terminal, the worker waits up to five seconds for its outgoing PID to
exit before reading history; a writer that remains alive refuses the copy. Mac, phone, manager and usage-limit actions await this same transaction before
resuming or reporting success.

Parent and child candidates are prepared before either destination changes. One private recovery
record contains the exact two destinations, candidates and previous-copy paths before promotion;
version 1 records remain readable. A refused account-row commit restores both previous copies.
Launch recovery restores a partially promoted version-2 bundle as one generation. If the whole
bundle was promoted and the store commit is ambiguous, recovery preserves both generations and
reports the condition instead of guessing. Recovery never scans account transcript trees.

The paired iPhone does not implement a second migration. Its owner-only Chat Settings route sends
one catalog account handle to the Mac, and the application composition root invokes this same
`SessionMigration.move` transaction before reconciling the visible pane. Guest shares never
receive that handle or reach the route. The remote session row carries only the current handle;
account names and normalized usage stay in the one top-level owner catalogue rather than being
repeated for every session.

**The phone reaches `ConversationContinuation` the same way, and asks before it offers.**
`session/<id>/continuation` is one owner-only route with two verbs: `GET` answers where this chat
could continue, `POST` creates the destination and returns its id beside the refreshed snapshot.
Both are `RemoteContinuationBridge`, which is a projection of `ConversationContinuation` and never
a second copy of its rules — the phone holds a catalogue of agents and logins, and could compute a
plausible list from it, but eligibility depends on a transcript on disk and on the continuation
tool being enabled, which are facts only the Mac has.

Eligibility is asked **once, when the screen offering the choice opens** — never carried on the
session row. `canContinue` resolves a transcript path, and a `me` response carries every visible
session, so a `canContinueElsewhere` field would have put a filesystem probe per row on the
mirror's hot path for a control most rows never show. The Mac's own menu pays exactly the same
cost at exactly the same moment.

The transport validates only what it can see: a token that names a runtime, and an account
identifier that is not a path. Whether that runtime and login were actually offered is answered by
`RemoteContinuationBridge.account`, in the composition root, against `destinations(for:)` — the
same list the Mac's menu is built from. A refusal crosses as `ContinuationError.Code`, a bounded
token in the error's `detail`, because the transaction's own sentence is written for a Mac alert;
the phone words each cause itself and says so plainly when a capture failure sends no code at all.

Unlike the Mac's menu path the remote continuation never selects the destination — a phone must
not move the selection of whoever is using the Mac — and nothing seeds the new chat's opening
turn. That bootstrap is regenerated from the session's own lineage at first launch, so a chat
continued from a phone and opened hours later on either device still reads its snapshot.

The copied tail is not new provider output at the destination. Transcript readers normally key
their changed-only cache by path, so a migration also records the installed copy's exact byte
boundary through
`ObservedUsageLimit.transcriptWasMigrated`. Its value is cleared rather than copied: a 429 at the
tail belongs to the account the session left, and rediscovering it at the new path would claim the
destination refused before it had attempted a turn.

Same agent only. Cross-agent (Claude ↔ Codex) is *not* a resume — the transcript formats,
provider state and resume paths differ. That distinction is visible in the second verb,
**Continue with Claude/Codex** (`ConversationContinuation`): it stops a live source after
confirmation, freezes its raw transcript under Application Support, and creates a new
provider-native sibling session. The source session and its transcript stay intact and
resumable; the destination records `continuedFrom` and `continuationSourceKind`, but has a new
provider conversation identifier.

The destination's deterministic first turn asks Threading's scoped `conversation_history` MCP
tool for every page of the frozen snapshot. Threading parses that snapshot through
`TranscriptReplay` into `[StreamEvent]` and exposes visible user/assistant messages plus bounded
tool calls and results. Private thinking, provider-only state, model selection and tool-call
identity do not cross the boundary. That makes the operation deliberately lossy, but symmetric
and honest in both directions: no Claude transcript is forged for Codex and no Codex transcript
is forged for Claude.

**A move is a relaunch, so it goes through `SessionCoordinator.moveSession`**, the same route as
the surface switch and for the same reason: the migration stops the live process, and a sidebar
reload alone left the pane holding a discarded controller — blank until the session was selected
again, which read as the move having done nothing. The coordinator reopens it
(`reopenIfShowing`), which resumes the transcript under the new account, and asks first when the
agent is running, under the `.moveRunningSessionToAccount` confirmation prompt — its own switch,
alongside the three other interruptions it is a sibling of.

Nothing is injected into the conversation to announce the move. The transcript *is* the context,
and it arrives whole; the account is who pays for the next turn, not something the agent needs
told. What does not travel is a live process and anything the CLI keeps per config directory —
project trust and per-project permissions live in `<config>/.claude.json`, so a project the
target account has never opened prompts once, exactly as it would have anyway.

## Account Usage

Account-choice evidence also belongs in the session action menu: **Move to Account**,
**Continue with…**, and each pinned-login recovery policy use `AccountUsageMenu.decorate`,
the same columns and scoped-window readings as the new-chat picker. Move and recovery meter
their gauge/reset against the session's explicit model. Continuation has not chosen its new
model yet: it carries the destination's brand, account-wide reset and all scoped readings.
Provider names and the recovery menu's “Continue as…” are section headings, leaving each
row's title column for the account name and plan.
Opening these menus does not read model configuration from disk. Missing readings remain
unknown; the existing throttled service refreshes them for the next menu open.

On iPhone the corresponding Chat Settings menus use native title/subtitle rows, keeping the
account name separate from its usage. Continuation joins its authorized destinations to the
live owner catalogue by runtime **and** account ID, never by display name. Move/recovery
resolve the current model's windows; continuation resolves the destination's default. Hosts
without per-window readings retain their supplied summary. Missing/error states use the
identity picker's existing words. These remain host-owned operational surfaces: rendering
usage cannot change destination eligibility, confirmation, migration or recovery execution.

The scaling contract is an occasional menu open over typically 1–10 logins, with 1,000 as the
stress cardinality. Desktop entries stay value models in the existing menu renderer and each
reading keeps `UsageReadingLabel.maximumReadings`; refresh work uses the service's bounded
queue. The phone indexes catalogue accounts once per continuation-menu build, making its usage
join O(accounts + destinations), rather than searching the catalogue for every row.

**Spend after a move or failover stays on the login that made it.** Moving a conversation to
another account copies its transcript, so the copy repeats every earlier response. The shared
merge (`UsageLedgerRecord.mergingUsageMaximums`) counts each response once and attributes it to
its earliest observation — not to whichever copy a scan read last — so the old login keeps its
history and the new one is charged only for what it ran. A controller host applies the same merge
with a stronger order: a recipe declares its logins in attempt order, and a response copied by an
account failover is charged to the first declared login it appears in
([`autonomous-controller.md`](autonomous-controller.md#usage-receipts-and-budgets-schema-v9)). The
host's **capacity holds** are an owner-supplied scarcity signal per account name (for example
from a cooldown a deployment observed); they defer autonomous admission only while every declared
login is held and are never inferred from token totals or these readings.

This section owns live account discovery, credentials, endpoint pacing and the compact toolbar
reading. The combined 90-day transcript ledger and durable 180-day limit/reset dashboard are
documented in [`usage-dashboard.md`](usage-dashboard.md); they consume these normalized readings
without taking over provider authentication.

The toolbar's trailing pill (`AccountUsageItemView`) shows the selected session's account
rate-limit pressure: a ring gauging the peak window beside every window's own value
(`5h 43% · 7d 73%` — Claude's own status-line vocabulary), monochrome until 75%, orange then
red past 92%, each value tinted by its own window's severity. Hovering opens the compact current-
account reading. The hover popup grants a short grace to cross from the pill and stays open while
the pointer is inside, so native keychain grants and scrollable windows remain reachable even
without extension content. A plain click pins it, and Option-click opens the pinned all-account
fleet also used at the top of Usage settings: a glance, one line per login under one heading per
window, so every login's room can be read down a column without scrolling (the table's anatomy
is in [`usage-dashboard.md`](usage-dashboard.md#three-layers-one-page)). Option is
deliberate: Control-click remains the platform's secondary-click convention. The fleet shows
active windows only and, when the current conversation passes `SessionMigration`'s
provider/transcript safety checks, offers the existing Move to Account operation on eligible
destinations as an inline button beside the login's name; presentation never broadens migration
rules.

The pill also keeps a reset-arrow/count beside its window reading. A known zero stays visible;
missing inventory is an em dash, never inferred zero. The same hover list virtualizes reset
grants below the usage windows: a ruled **Banked resets** heading carrying the total, then one
row per grant with the provider's whole name (wrapped, never truncated), a use count only when
it holds more than one, its expiry and its current usability. Inventory and usability differ: a
paused grant or one requiring an exhausted window is still held. Expired credits are subtracted
as time passes, including between API reads. The existing refresh timer re-renders the cheap
value projection; it does not add polling. Row anatomy is in
[`design-system.md`](design-system.md) under `UsageResetGrantRow`.

Claude requests `/api/oauth/usage?cedar_ember=1&skip_spend=1` with the installed CLI's HTTP
identity, `claude-cli/2.1.312 (external, cli)`. `claude-code/<version>` is its display identity
and the reset endpoint rejects it as `eligible: false, ineligible_reason: "surface"` even when
the account owns grants. An ineligible block therefore means unknown, never zero; only an
eligible response containing an explicit inventory can establish a count.
Its optional `cedar_ember.grants` block groups uses by grant: `resets_left`
is a count, not one credit row. `ends_at` supplies expiry, `clears` distinguishes Fable’s
`seven_day_overage_included` from the whole week, and `usable_now`/`paused` supply availability.
This is the installed CLI’s internal contract, not a documented public API. The shared
`ClaudeUtilization` decoder reads it for live and profile-cache sources; missing, malformed,
duplicate or oversized inventory withholds the count without erasing valid usage. A fresher
status-line feed does not inherit older reset inventory and present it as freshly verified.
The existing credential opt-in, silent reads and request pacing remain the only access path.
Codex continues to use its existing usage count and companion credit-detail endpoint.

Scaling contract: normally 1–8 reset grants, stress 128, refreshed on the existing usage cadence.
Both provider detail decoders refuse inventories beyond 128 before constructing grant models;
Claude counts are bounded and display names are capped at 160 characters. The toolbar holds one
count view; the popup holds only viewport rows, including at 128 grants. Hover, layout and theme
refresh perform no file, credential or network I/O. Tests cover mixed Fable/full grants, expiry,
unknown/zero, corrupt blocks, the parser ceiling, deep virtual scrolling and the real main-window
header/popup under System, Cappuccino and Win98. The 128-grant Debug fixture materialized eight
rows; one layout-and-deep-scroll sample took 65.3 ms (fixture/window setup included, not a
shipping latency claim). With the ruled, wrapping reset rows the same fixture materialized eight
rows in 67.0 ms at that ceiling and eleven in 61.1 ms at the eight-row ceiling (one sample each):
the viewport grew; the per-row cost stayed within sampling noise.
Reproduce with `scripts/test.sh fast
-only-testing:ThreadingTests/AccountUsagePopoverVirtualizationTests`. Reset display does not
enable Claude redemption.

The single-account popover measures every row of a short mixed list before presentation and
includes intercell spacing in its viewport height, so the popup opens at its final size. Do not
replace that measurement with AppKit row rectangles during initial layout: until cells have been
materialized, those rectangles still give reset rows the taller usage-bar estimate. The popup
would open too tall and retain blank space after the table corrects its estimates. Short lists
have no scroll range or standing scrollbar; large model-window inventories keep their bounded,
scrollable viewport. The ceiling (`UsagePopoverDefaults.maximumWindowListHeight`, eight rows at
the window estimate) is sized so a Claude account's three windows and a handful of grants open
whole: the reset section's rule and wrapped names made the earlier six-row ceiling scroll a
three-window, four-grant reading. Fitting measures rows only until their sum reaches that ceiling —
every row costs at least the intercell spacing, so that is a bounded scan however long the
inventory — rather than a fixed row count. Reset rows are no fixed height (a wrapped grant name,
the section's rule) and most are shorter than a window bar, so the old cut-off of six rows opened
a seven-row list of short grants at the full ceiling with blank space under its last row. The
document frame cannot provide that measure because it also fills any excess viewport height.
Layout visits only available rows, never materializing the provider's complete inventory.

### Claude reset contract maintenance

`ClaudeUsageDefaults.userAgent` is the one HTTP identity used by this integration. It is pinned
to an observed CLI version, not synthesized from the app's version or the CLI's display name.
Update it when the provider raises its supported-client floor or the Claude integration changes;
ordinary CLI releases alone do not require a bump.

Before shipping a change to Claude usage authentication, request headers, endpoint or reset decoding:

1. Check the current official CLI's HTTP request identity and reset response contract. Preserve
   the `claude-cli/... (external, cli)` shape; a changed version string alone does not prove support.
2. Run `ClaudeResetInventoryTests` and `ClaudeUsageFetcherTests` through `scripts/test.sh fast`.
   They check the actual outgoing request builder, independent response fixtures, client/version
   rejection, missing/malformed inventory, zero, multiple grant types and expiry. Never turn an
   ineligible/missing block into zero to keep these tests green.
3. With the existing live-usage opt-in and granted account access, compare a read-only refresh's
   count, grant types and expiries with Claude's own Usage/Resets display for the same account.
   Do not spend a reset or refresh a token. If access is unavailable, report that live comparison
   as unverified; a passing fixture suite is not a live-provider check.
4. Record a newly observed contract in `Tests/Fixtures/ClaudeUsage/README.md` and sanitized
   response fixtures. Keep credentials, account identity and original grant IDs out of fixtures.

The ordinary test suite is offline. These checks protect known behavior, but cannot promise
that an undocumented endpoint will stay unchanged; a rejected query must leave a visible unknown
count while ordinary usage remains available. The full-release runbook points here when this
integration changes.

`AccountUsageService` caches
per account and keeps the last good reading through failed refreshes. The credential posture
mirrors `~/repo/claudex`: read the short-lived tokens the official CLIs already keep, use
them read-only, never refresh them.

The cache state is one `AccountUsageReading`, not a usage optional beside an error optional:
`.notFetched`, `.current`, `.stale(lastGood, error:)`, or `.failed`. A consumer that needs both
halves takes one snapshot, so it cannot observe the usage before a refresh and the error after
it, and a stale reading cannot be confused with either a fresh one or a first-fetch failure.

Default-on banked-reset and scheduled-window notifications consume this same service, with a
bounded fifteen-minute idle refresh — three times the visible surfaces' five-minute
`refreshInterval`, because the usage endpoint is shared with Claude Code and every other usage
tool on the machine, and their combined polling is what saturates it
([claude-code#77477](https://github.com/anthropics/claude-code/issues/77477)). Their baselines,
scheduling and tests are documented in
[`notification-delivery.md`](notification-delivery.md#account-reset-notifications).

**The Keychain is read only with a standing opt-in** (`readsClaudeLoginFromKeychain`, the
Privacy page's "Live usage from your Claude login"). The old rule here was "never", for two
stated reasons, and both were retired by measurement rather than argument
(`ClaudeKeychainCredentials` records the probe):

- *"Items do not say which config directory they belong to."* They do. The CLI names its item
  per config directory: the default login owns the bare service `Claude Code-credentials`, an
  alternate owns `Claude Code-credentials-<first 8 hex of SHA-256 of the canonical config
  path>` — verified byte-for-byte against the three real logins on this machine, with the
  never-logged-in data root correctly owning none. A token is therefore attributable to
  exactly one account.
- *"An unbundled binary re-prompts every rebuild."* It would, so no background read is ever
  allowed to prompt: refresh-path reads run with keychain interaction disabled and *fail
  closed* (verified: `errSecAuthFailed`, no dialog), falling back to the cache chain below.
  The one interactive read lives behind the Privacy page's own toggle, where the macOS
  prompt is the direct consequence of the flip the user just made. A Debug build (ad-hoc
  signed, so its grant dies with each rebuild) quietly degrades to the caches; a release
  build's "Always Allow" persists.

The token stays in memory only, is never logged, and goes nowhere but the usage endpoint's
`Authorization` header. A 401 drops it and the next cycle re-reads — the CLI rotates the item
in place.

**The grant has a door wherever the symptom shows, not only on the Privacy page.** Flipping the
switch on prompts for every login that exists *then*; a login added later (Add Login, or
`claude` in a terminal under a new `CLAUDE_CONFIG_DIR`) gets an item whose ACL lists only
`/usr/bin/security`. Its silent reads fail closed as designed — and that used to be the whole
story: the fetcher fell through to the CLI's `.claude.json` snapshot, which the CLI refreshes on
its own schedule, and two logins created on 2026-10-01 sat on their 1–2 October readings for
days while the popover labelled them "via Claude's status-line feed". The only remedy was the
status line's "toggle off and on". Now:

- `ClaudeKeychainCredentials` remembers the last answer each item gave (`observedAvailability`,
  learnt from reads already happening, never from one of its own) and posts
  `ClaudeKeychainAccessDidChange` when it changes.
- `ClaudeKeychainAccess` is the one host operation and the one predicate. `offersGrant` is true
  when the opt-in is on and the item last refused; no provider check is needed because only the
  Claude fetcher reads these items. The usage popover shows **Allow…** beside the reading; the
  fleet shows one notice and one **Allow…** under its rows for every waiting login, asking for
  each in fleet order — on a glance surface the same sentence inside each card was most of what
  there was to read; the Privacy row names the waiting logins and carries the same button; the palette
  command `app.allowClaudeKeychainAccess` covers every login; and a verified Claude Add Login
  (`AgentAccountSetupProvider.didVerifyLogin`) asks at once when the opt-in is on — the one
  prompt without a button, because the user has just finished a sign-in they started.
- A login the prompt opened is re-read immediately through
  `AccountUsageService.refreshAfterCredentialChange`, which waives the per-account floor (the
  reading on screen is the stale one just acted on) but never an endpoint's 429 `notBefore`.
- The CLI snapshot is its own `AccountUsage.Source`, `.profileSnapshot`, so the freshness line
  says "from the Claude CLI's last saved reading" rather than naming the per-turn feed.

The no-surprise-prompt rule is unchanged: background reads still never prompt, and every
interactive read is the direct consequence of a control that said it would ask.

**Refreshes are paced from three directions** so the usage endpoints cannot be hammered: the
per-account floor (`minimumRefreshSpacing`) however eagerly the UI asks; a `notBefore` the
endpoint sets by answering 429 — the longer of `Retry-After` and an exponential step, with
upward-only jitter (`UsageRetrySchedule`), and respected even by `force`, because a
user clicking refresh must not be a way to spend a rate limit faster; and an event-driven
path that refreshes when a session *leaves* `working` — the one moment the server's number
has just moved. That last is CodexBar's "agent-aware refresh" done with certainty instead of
guesswork (Threading is told the turn boundary), and it is also the back-off: an idle app
generates no turn boundaries and therefore no extra requests.

The 429 counter means *consecutive 429 responses*: a success or any non-429 failure resets it.
Previously a network/decoding failure between two refusals left the counter intact, so the later
refusal inherited exponential backoff from a sequence that had actually ended.

**The step grows whatever the server names.** It starts at `refreshInterval` and doubles with each
consecutive refusal up to `rateLimitBackoffCap`; `Retry-After` can lengthen a pause but never
shorten one. The endpoint does send `Retry-After: 0`; a wait taken from that number alone would
hold every refusal at the one-minute floor and ask a saturated endpoint again every minute,
indefinitely. A named wait is honoured up to `UsageCooldownDefaults.longestServerPause` (a day):
past that it is a broken header, and a pause outlives relaunches.

**A pause outlives the process.** The shared service writes each account's `notBefore` and refusal
count to `UsageCooldownStore` — one versioned, rebuildable `PreferenceStore` blob with a 1 MiB
ceiling, encoded and decoded on that actor, never on main — whenever a refusal sets one or the
next success or non-429 answer clears it; ordinary reads write nothing. At launch no provider read
starts until those pauses are back: refreshes queue, and one still covered by a pause settles
without a request, exactly as `refresh` answers during one. A pause still standing becomes the
account's reading (`.failed(.rateLimited)`), so a relaunched pill says it is paused instead of
staying hidden. A sequence is continued after a relaunch until it lies `rateLimitBackoffCap` past
its deadline; later, it starts again from the first step. The stored map keeps at most 128
accounts, latest deadlines first, and drops a deadline further out than one refusal can set, so a
moved clock or corrupt value cannot silence an account across launches. An authoritative reading
that lands while the pauses load wins over the stored one. Only the shared instance persists;
injected test services keep their pauses in memory. `UsageRateLimitCooldownTests` pins the
zero-`Retry-After` growth, the cap, a relaunch that honours and continues a pause, the success that
clears it, the bounds and the discarded corrupt copy.

Sources, per provider:

- **Codex** — `auth.json` (`tokens.access_token` + `tokens.account_id`) against
  `chatgpt.com/backend-api/wham/usage`, with the `ChatGPT-Account-ID` and `originator`
  headers the backend gates on. Primary/secondary windows are *positions*, not timeframes —
  each is named from its own `limit_window_seconds`.
- **Claude** — four sources, ordered by freshness, in `ClaudeUsageFetcher`:
  1. `<config>/.credentials.json` against `api.anthropic.com/api/oauth/usage` when the file
     exists. On macOS the live token lives in the Keychain instead, so where this file exists
     at all it is usually a leftover of an older layout — present, unrefreshed, and stale
     within the day.
  1b. The **Keychain token** (`ClaudeKeychainCredentials`, opt-in as above) against the same
     endpoint — the live source a macOS login actually has.
  2. **Threading's own status-line feed** (`ClaudeUsageCache.readFeed`):
     `<support root>/ClaudeStatus/<profileID>.json`. Every local Claude *terminal* launch writes
     a `statusLine` (`ClaudeStatusLineSettings.feedCommand`) that saves the CLI's status-line
     input whenever it carries `rate_limits` — present from a session's first API response on
     (verified on 2.1.296), absent before it, which is why only a payload naming the key is
     saved — then pipes the same input to the account's own command, silenced or not as the
     user chose. This is on by default, not only when the Keychain refuses: a Debug build
     loses its Keychain grant with every rebuild, and the launch flags are fixed before any
     read could learn that, so a conditional feed would flicker with every rebuild. With no
     command of the account's own the line prints nothing, and the CLI draws an empty status
     line as no line at all (verified against the same launch with no `statusLine`). Shell
     builtins only on the common path; the write is a `0600` temp file renamed into place.
     The file has no timestamp of its own, so its modification date is `observedAt`.
     Remote launches leave it out — the path names this Mac.
  2b. **Claudex's status-line cache**:
     `~/Library/Application Support/Claudex/ClaudeStatus/<profileID>.json`, where `profileID`
     is the lowercase-hex SHA-256 of the standardized, symlink-resolved config-dir path
     (Claudex's own recipe, verified against the real cache files). Claude Code pushes
     `rate_limits` into that feed on every turn, so it is fresher than any polling — and reads
     as `source: .localCache`, which shortens the re-read interval from 300s to 30s.
  3. `<config>/.claude.json` → `cachedUsageUtilization` (`ClaudeUsageProfileCache`, source
     `.profileSnapshot`), the CLI's own copy of its last API reading. Usually staler — the CLI
     refreshes it on its own schedule, not per turn — but it needs neither a credential nor a
     status line, so it is what an account with neither still reports.

  The credential-free sources (2, 2b, 3) **compete on age, not position**
  (`ClaudeUsageFetcher.newestLocalReading`). A `/usage` in the CLI rewrites `.claude.json`, and
  a feed file left by a login nobody has run since must not outrank that; a tie goes to the
  status line.

  **A source that cannot serve hands the question down; it never answers for the chain.** The
  order above only means anything if every step falls through, and one did not: the credentials
  file's expiry check threw from *outside* the fall-through, so a stale token on disk skipped
  the Keychain, the status-line cache and the profile snapshot in one go and reported "The
  account's login has expired" — under an account whose CLI was mid-turn, with a status-line
  reading minutes old sitting unread beside it. A token source now returns `.usable`,
  `.unusable(reason:)` or `.absent`; only the last source left may name the failure, and
  "expired" is said only when a token really was refused *and* nothing below could serve. An
  account with no token anywhere reports `.noCredential`, not an expired login.

  A **model-scoped** window lives in `utilization.limits[]`, as an entry whose `scope.model`
  names a model; entries with no model are the account's own windows under another name and are
  skipped rather than drawn twice. A plan can meter some models separately (a weekly window for
  Fable beside the weekly window for everything), and on a session running that model the scoped
  window is routinely the binding one — 89% against a 56% account weekly is the number that
  stops the work. The endpoint and the CLI's cache carry the same document, decoded by one type
  (`ClaudeUtilization`), so a live API read brings its scoped windows with it. It did not
  always: the fetch used to decode only the fixed `five_hour`/`seven_day` pair, which dropped
  the scoped limits the response already named and left them recoverable only from a
  `.claude.json` cache that plenty of accounts simply do not have — the symptom was a login
  showing fresh 5-hour and weekly bars with its Fable window nowhere.

  The third source is still **merged into** a winner that arrived without scoped windows,
  which is the status-line feed's case — that feed does not carry them. `parsedScopedLimits`
  in Claudex's bridge anticipates the same data arriving through the status line one day;
  until it does, `.claude.json` is what backfills it. A reading that brought its own scoped
  windows keeps them: it is fresher than the cache by construction. An already-reset scoped
  window is not carried onto a fresher status-line reading: its percentage describes the prior
  window and would otherwise make the whole login fail the control plane's fresh-headroom check.

  **A backfilled number keeps the age of its evidence** (`AccountUsage.Window.observedAt`,
  `Window.carried`). Stamped with the feed's moment, a snapshot days older read as a fresh
  measurement. `claude-sonda03`: the API read its Fable week at 100% until 2026-11-30 00:19, the
  keychain read fell through to the feed at 00:28, and the login read 0% for the rest of the
  week, the CLI's copy from 26 November (38 `claudeAPI` Fable samples that week, all 100%; 255
  `claudeLocalCache` ones, all 0%). The same backfill had the limit strip offer
  `claude-everlof-gmail-com` to refused Fable chats on 2026-11-25 as `7d 54% · 7d Fable 0%`, a
  week the API had read at 84% that morning. Usage only rises inside a window, so an older number
  is a floor: at or past the spent line (`UsageDefaults.criticalFraction`) it keeps its number and
  still proves exhaustion; below it the window stays on screen as `—`, which `LimitEscapeRanking`
  refuses and `ProjectAccountOrder` reads as unverified, never usable. Evidence no older than
  `UsageDefaults.evidenceTolerance` (the age a fetched reading is served at as current) is the
  reading's own. A dropped floor cannot prove a user's own lower line crossed either; that login
  is unverified until a reading states the window again.

  **The service never trades newer evidence for older.** It replaces its reading wholesale on
  every fetch, so `AccountUsageReading.recording` reconciles each success with the reading it
  replaces (`AccountUsage.reconciled`) before the fleet, the strip, recovery and the project pick
  read it: a scoped window keeps the newest evidence for it, restated by `carried` when older than
  the reading, and one the feed cannot state is carried forward that way, until its own reset,
  rather than dropped as if the login had no such limit. A source that states scoped windows
  itself (the API, a winning snapshot) is believed when it names none. History files only windows
  observed with their reading. The account's own windows are not reconciled.

  Scoped windows land in `modelWindows`, kept out of `windows` so the *account's* peak stays the
  account's — the rule Codex's per-model limits already follow.

### A decision renews an idle login through its own CLI

Threading never refreshes a token, so an idle login's newest reading can be hours old. Its access
token expires while nobody runs its CLI. A login whose Keychain item does not list Threading
(one made in a terminal after the opt-in, whose item names only `/usr/bin/security`) has no token
Threading may read at all. Both fall through to the status-line feed or `.claude.json`, which say
whatever the CLI last saw. That is fine for a pill. It is not fine for a start, which acts only
on a reading at most `SubagentAccountApproval.maximumReadingAge` (120 s) old.

On 2026-12-11 an orchestrating chat was refused five starts on two preapproved spare logins at 0%, which
`list_accounts` ranked first and second. Sonda03's item listed only `/usr/bin/security`, and
Sonda02's token had expired overnight: its item was rewritten seconds after the chat ran
`claude -p /usage` on it. Every refusal took about 100 ms and said "The saved account permission
or fresh included usage is no longer available", so the owner was asked to re-grant a permission
that was intact.

`AccountUsageService.refreshForDecision(_:maximumAge:settled:)` is the read every decision makes:
the subagent card, a standing consent's start, a manager's spawn, a move and a company's `best`.
It does the ordinary forced refresh. If that lands nothing as fresh as `maximumAge`, and the
runtime claims `.usageQueryRenewsLogin`, it runs the login's own CLI once
(`AccountUsageRenewal`, built by `AgentLauncher.usageRenewalCommand`):

```
CLAUDE_CONFIG_DIR=<login> claude --print --no-session-persistence --tools "" --strict-mcp-config /usage
```

`/usage` is a local command. Measured on 2.1.312 it took 5 s and reported zero turns, zero tokens
and $0. It wrote no transcript, renewed the token the CLI's own way, and rewrote
`cachedUsageUtilization` with a `fetchedAtMs` 4 s old. The service then waives its per-account
floor, as `refreshAfterCredentialChange` does, waits out any fetch that began before the renewal,
and reads again. A login with a live Keychain token now reads through the API. One without reads
the snapshot, whose `fetchedAtMs` is its `observedAt`, so the cache file's modification time
cannot pass an old number off as new.

It is a decision's tool only. A pill or a fleet draws what is cached, because a CLI process per
idle login on every redraw would be the polling the endpoint's 429s exist to stop. The pacing:

- **No renewal inside a 429 pause**, because the CLI asks the same endpoint.
- **One renewal per login per `AccountUsageRenewalDefaults.minimumSpacing`** (60 s), so a refused
  start retried at once does not start another CLI. That is shorter than the decision bound, so a
  renewal is always allowed again by the time the reading it produced has aged out.
- **At most `maximumConcurrent` (2) CLI processes at once**, queued by index like
  `drainRefreshQueue`. Login cardinality comes from the filesystem, and `best` refreshes every
  login it may choose.
- **A second decision about the same login joins the renewal in flight.**
- **A test host never starts the CLI** (`XCTestCase` check). Tests inject a `Renewer`.

A renewal that fails leaves the old figure, and the start is refused by `fundingRefusal`. That
says Threading could not get a reading newer than the bound, and how old its newest one is. A
fresh reading with nothing left gets a different sentence. `list_accounts` marks a reading older
than the bound with its age, since its `best rank` is drawn from that figure.

Codex does not claim the capability. `codex exec` always runs a model turn, and no zero-cost usage
command has been measured.

### The binding window

`peakWindow` and `bindingWindow` answer different questions, and both are needed. The peak is the
account's pressure, which is what compares two logins. The **binding** window is what stops the
work in front of you: the fullest of the account's own windows *and* the scoped windows metering
the model that session runs. A weekly window at 56% beside a Fable window at 89% is comfortable
as an account and nearly spent as a session, and the toolbar belongs to the session — so the pill
gauges the binding window and names it in its text (`5h 7% · 7d 56% · 7d Fable 89%`).

### The phone's disc

The iPhone's toolbar has no room for the pill's text, so its account disc (`MobileAccountDisc`)
says the same thing in rings: the account's own windows outermost, the longest on the outside
(`7d`, then `5h`), and a model-scoped window innermost, hugging the runtime's mark, drawn only
when the chat runs a model that window meters. The account's rings never move when a Fable chat
is opened; the Fable ring appears inside them. Three rings fit around the mark at the disc's
stroke and gap, so a fourth is not drawn, while the disc's spoken value names every window in
the pill's order.

The disc is also the control that changes the login. Tapping it opens the draft's identity
picker (`MobileIdentityPicker`, see [`IOS_THEMED_DIALOGS.md`](../IOS_THEMED_DIALOGS.md)): the
runtimes as a strip of their own marks, and the logins as rows each led by the same disc — the
login's emoji or initial (the Mac's `AccountBadge.initial` order: address, then name), ringed by
that login's reading. The chosen login is ringed for the model the draft will start, so its row
and the bar agree; every other login is ringed for its own default, which is what the next turn
would spend there — the draft's model belongs to the chosen identity and is re-resolved on a
switch. A host that sends no windows leaves the reading in the pill's words under the name, or
"Usage unavailable" / "Loading usage…" as a state of its own rather than padding in the name.

**The row states time, not the windows again.** The disc already rings every window, so the row
says the two things a ring cannot (`MobileIdentityPickerClock`): where the clock stands, and when
the window comes back. Both belong to one window, the account's longest — the outermost ring,
the budget a login is chosen against; the five-hour window refills on its own and its ring is
just inside. Its bar is the dashboard's `MobileUsageCapacityBar` with the exact value in a slot
as wide as `100%`, so every bar ends at one x, and it carries the dashboard's **clock tick**, how
far through the window the clock stands (from `resetsAt − windowDuration`), so a fill past its
tick reads as spend ahead of time without a second number. Beside the name is the reset as a
moment and a wait, `Mon 09:06 · 4d 1h`: the time alone today, the weekday for the rest of the
week — even a week out, where the weekday is today's and the wait says which — and the date
alone beyond. The wait is `UsageValueFormat.remaining`, moved to `ThreadingRemoteKit` so one
reset is one spelling on the Mac and the phone. A login that is **out** turns its row to the
spent window, the last to reset when more than one is — `MobileProjectDefaultAccounts.state`'s
rule, so the picker and the project's login order agree on when a login returns — and the bar,
the value and the reset take the critical tint, which is why the reset needs no "Out until" on
screen; VoiceOver, which hears no tint, is told it.

A first version wrote every window as aligned columns (`5h ▬ 7% 7d ▬ 38%`, the Mac menu's
layout) with a model's own window on an extra line; beside a disc already ringing the same
windows it read as a table squeezed under each name, and the dated `29 Oct at 03:06` form
crowded names to `Sond…`. The reading keeps each window's reset and length rather than an
elapsed fraction: `MobileAccountUsageGauge` caches on reading equality, and a value that changed
with the clock would redraw the chat menu's glyph on every body pass of a streaming chat. The
tick and the reset are asked at drawing time, against one `now` per pass.

The scope match stays on the Mac. `RemoteAccountBridge.usageWindows` sends each scoped window
with the ids among the account's model choices that `ModelName.scope` says it meters, and the
phone matches the chat's model (`RemoteSessionSummaryDTO.model`, else the account's default, the
pill's own fallback) with a lookup; a phone deciding from two strings whether `Fable` meters
`claude-fable-5[1m]` would be a second copy of the families table, one release behind. A host
predating `usageWindows` sends only the binding fraction, and the phone rings that alone. Ring
order and the reset-expiry rule live in `MobileAccountUsageReading.resolve`; the draft's disc
follows the model the draft will start.

The session menu writes the disc's exact percentages beside it and follows them with the next
reset from that same resolved window set. The reading owns the reset timestamp rather than letting
the menu rescan the account's complete wire list: a Codex Spark reset therefore appears only for a
chat that actually runs Spark, never because it happens earlier than the selected model's limits.

The phone refreshes these account readings through the bounded owner-only capacity feed when its
event socket joins and when `usageCapacityChanged` advances. It overlays the current account
values onto the catalogue by provider and account handle, without rebuilding the session list or
advancing its unrelated catalogue revision. The catalogue remains the owner of model membership:
capacity windows update matching ids, while an unknown window is withheld until the Mac supplies
its scope in a later catalogue. If the global capacity bound omits a known window, the phone
retains its name and scope but clears its old percentage. A numeric capacity revision is decoded
before the event socket's strict catalogue envelope, whose revision is an epoch/revision object.

### One name per window

A window is named by its **length**, and a scoped one adds the **model** it meters: compact
`5h`, `7d`, `7d Fable` (`Window.compactName`); spacious `5-hour`, `Weekly`, `Weekly · Fable`
(`Window.label`). Same structure, two registers — short in a menu line or the pill, long in a bar.

The scoped window used to print as its model alone, so one window answered to three names on one
screen: the composer's bar said `Weekly · Fable`, the account menu said `Fable`, and the model
row said `7d`. Worse than inconsistent — `5h 7% · 7d 56% · Fable 89%` sits a model's name in a
list of durations, and nothing in the line says what period that last number covers.

`id` was not available to fix it: it identifies the limit, it is what `ModelName.scope(_:meters:)`
matches a session against, and it is the key `UsageHistoryStore` files samples under. So the scope
is carried separately (`Window.scopeName`) and the length recovered from `windowDuration` — a
provider that reports a scoped limit without a window length keeps the bare model name, which is
then genuinely all that is known.

Which scoped windows apply is decided by name (`ModelName.scope(_:meters:)`), because the two
vocabularies never line up: a limit is named after the family it meters (`Fable`), a session
carries the id its CLI launched with (`claude-fable-5[1m]`). Containment reads the id and the
friendly name, so a limit matches the whole family rather than one dated version — and an
unrecognised pairing is deliberately *not* a match, since a scoped limit wrongly applied would
put a session in the red over a model it is not running. Naming no model at all reads the same
way: the account's own windows, never a guess.

The model the pill uses is the **effective** one — the session's own choice, else what the
account is configured to run — since that is what the next turn will spend. It is passed in
rather than looked up, because the pill follows a session and the session is what knows.

### Which model an unpinned session runs

Four sources answer "what will this run on", and `AgentModels.resolvedDefault` ranks them.
`ResolvedDefaultModel.Source` comes back with the answer because each is qualified differently on
screen — one is a setting to go and change, one is a fact about this session, one is a memory:

| Rank | Source | Row reads |
|---|---|---|
| 1 | the id this session's runtime announced when it started | `Opus · 1M  (in use)` |
| 2 | `model` in the account's `settings.json` / `config.toml` | `Opus · 1M  (account default)` |
| 3 | `orgModelDefaultCache` in the account's `.claude.json` | `Opus · 1M  (account default)` |
| 4 | what this login last resolved an unpinned session to | `Opus · 1M  (last used)` |
| 5 | the model the login's newest transcript recorded | `Opus 5  (last used)` |
| — | nothing | `Agent's choice` |

**The runtime outranks the config file, but only while the session pinned nothing.** The file is
our reading of what the CLI *would* pick; the announced id is what it did pick. After an explicit
switch, though, that id names the user's own choice — printing it on the row that means "leave it
to the CLI" would be actively wrong, where the generic string was merely unhelpful. OpenCode draws
the same line: *"switching models changes that session and does not rewrite your config."*

This started as a chip and a menu row disagreeing one click apart. The chip fell through
`session.model → reported → configured` while the row consulted only the config file, so a login
whose `settings.json` names no model — the common case, since leaving the choice to the CLI is the
default — showed `Opus · 1M` above a row still reading "Default model".

**Ranks 4 and 5 are evidence, not configuration**, which is why they lose to a config file that
has since changed and why they share one label. Rank 4 is what Threading watched a session
resolve to (`AccountPreference.lastReportedModel`, recorded only from sessions that pinned
nothing). Rank 5 is `ClaudeAccountLastRunModel`, which reads the same fact out of the transcripts
the login has already written — including every session it ran in a plain terminal, before
Threading existed on that machine.

Rank 5 is why the last resort is nearly unreachable. Measured on a real login: no `model` key
anywhere, no organisation, never once run inside Threading — and 167 transcripts whose newest
records `claude-opus-5`. The answer was on disk the whole time. It is deliberately labelled
*last used* rather than *account default*, because nothing in a transcript says whether that
model was inherited or passed as `--model`; "last used" is true either way.

**No rank invents a name.** Nothing here guesses the CLI's own fallback: that is negotiated per
subscription and is not recorded on disk. Three ways of asking for it were tried and none works
offline — there is no `claude models list`, `claude doctor` does not report it, and the
stream-json `init` event carrying the model is only emitted once a turn begins, so it cannot be
probed without spending an API call.

The comparable apps all guess instead — OpenCode falls back to "the newest available supported
model", Zed's hosted service pins one, VS Code carries the last used model globally and now cannot
migrate users off deprecated ones.

**The last resort says who decides, not what.** It reads `Agent's choice`, not "Default model".
The old words were the actual complaint that started this: a row reading "Default model" looks
like a setting whose value is being withheld, when the truth is that nothing has chosen yet. Only
a login that has never run this agent *anywhere* reaches it.

### Which version an alias is

The four documented aliases name a family, not a version: `opus` is whatever Opus is newest when
the session launches, which is the point of launching by alias. It is also why a row could only
ever read "Opus" — the alias table lives inside the CLI binary, and nothing on disk this app may
read says what `opus` is today. The composer's picker showed `Fable`, `Opus`, `Sonnet`, `Haiku`
and, from the cache, `Fable 5 · 1M` — and the one row with a version in it was wrong. The
login's `settings.json` pinned `claude-fable-5-1[1m]`, and `ModelName` matched families by
prefix, so the 5.1 id hit the `claude-fable-5` row and the row marked *account default* named
the previous model while running the newer one.

Two fixes, one per half of that.

**The version is read out of the id, not looked up in a table** (`ModelName.read`). Anthropic's
ids have one shape — `claude-<family>-<major>[-<minor>][-<yyyymmdd>]`, plus the 3.x
generation's version-first form — so `claude-fable-5-1[1m]` reads `Fable 5.1 · 1M`,
`claude-opus-4-1-20250805` reads `Opus 4.1`, and a release this code has never seen reads as
itself. Only the known families are read. An unknown family, or a segment that is neither a
family, a short version nor a date (`opusplan`, `claude-opus-4-8-fast`), stays verbatim rather
than half-read — `opusplan` used to read "Opus" by prefix, and it is Opus for planning and
Sonnet otherwise. For such an id the CLI's cache is asked for its own name: the head of its
`<name> · <blurb>` description before its label, since "Fable 5.1 · Most capable…" says more
than "Fable" (`AgentModels.cachedModelName`).

**An alias is named after what the login last watched it resolve to**
(`ModelAliasResolutionStore`, gated by `AgentCapabilities.modelAliasResolution`). A native
session's `init` announces the resolved id and a terminal session's transcript records it on
every answer, so both record `launched → reported` per login — `opus` → `claude-opus-5`,
`fable[1m]` → `claude-fable-5-1[1m]` — and the catalogue's alias rows, the chips and the status
line all read `Opus 5` through `AgentModels.displayName(for:account:)`. The identifier stays the
alias, so the launch keeps following the CLI's latest, and the label is at most one run stale:
the next start on that login overwrites it. Nothing is inferred. An alias no session on the
login has launched reads the bare family, an answer from another family is refused rather than
trusted, and the store keeps aliases only — a launch that names its own version teaches it
nothing, and costs the terminal surface no extra transcript read.

It is a record of its own rather than a field on `AccountPreference` because the catalogue is
built off the main actor — the phone's create request names its models from a server handler —
and `AccountPreferencesStore` is main-actor state. Three other sources were rejected: a
hand-kept alias table goes stale every release while claiming to be the catalogue (the same
reason `claudeModels` mirrors none of the CLI's dated second tier); scraping the CLI binary
reads minified JavaScript out of a 200 MB Mach-O whose key names change per build; and the
Models API needs the user's token and does not know alias resolution, which is CLI-side.

### Reading the CLI's own state file

`settings.json` is what the *user* wrote. `.claude.json`, beside it in the same config directory,
is what the CLI cached from the service, and it answers two things the settings file cannot:

- `additionalModelOptionsCache` — models beyond the documented aliases this login may select,
  each `{value, label, description}`. It carried `claude-fable-5[1m]` on both active logins
  measured, which no alias names, so before this was read that model could not be picked from the
  menu at all. Appended after the aliases, deduplicated by identifier. The `description` is read
  only for an id `ModelName` cannot — see *Which version an alias is* above.
- `orgModelDefaultCache` — a managed organisation's default model, at rank 3 above.

Both keys are **undocumented and frequently absent** — null on two of four real logins when this
was measured — and `orgModelDefaultCache` was null on all four, so its *shape* is unverified: a
bare string and two object forms are accepted and anything else reads as absent. Every read is
strictly additive; a miss leaves the previous behaviour exactly as it was. This is the same move
already made for Codex, which parses `models_cache.json` for slug, display name and service tiers.

**The aliases are not a hardcoded stand-in for a catalog.** `claude --help` documents `opus`,
`sonnet` and `fable` as *"an alias for the latest model"*, so they already track the newest of each
family and stay right as versions ship. There is no `claude models list` to query and no
cross-family notion of "newest" to compute — those three are tiers, not a timeline.

The account menu is read against the model that *would* run if that login were picked, resolved
per account (the configured default is an account's own setting). Its line is
`Max · 5h 7% · 7d 56% · 7d Fable 89% · 7d Fable resets in 15h` — plan, every window, and when the
tight one comes back. The reset names its window rather than trailing the list bare: the binding window
is not always the last one written, and an unattributed countdown is read as belonging to
whichever is.

**In that one menu the text is wider than the model** (`compactSummary(… scoped: .all)`), and the
ring is not. The account is picked *before* the model, so narrowing the text to the account's
configured default withheld exactly the number the choice needed: a login whose Fable window sat
at 89% read identically to one at 12% for as long as its `settings.json` said `opus[1m]`, and the
89% only appeared after the account was already chosen and the model switched. So the line names
every scoped window the login has. The **ring** stays metered by the resolved model, because it
answers the narrower question — what stops the session that would start now — and a model this
session is not running must not tint it. The two disagreeing is the point, not a slip.

Everywhere else the reading stays narrow (`.metering`, the default): a session already running a
model, and the mobile mirror of one, are subject to that model's windows and to no others.

The **model** menu carries the other half, since it is the only surface where a scoped limit is
actionable — a spent Fable window is escaped by picking something else. It states the shared
numbers **once, in a header**, and each row only what meters *it*:

- The header (`AccountUsageMenu.modelMenuHeader`) is a disabled row — the same informational
  idiom as "No apps found" — titled with the login's name, since the account was chosen on
  another surface and a menu of readings had better say whose they are. Its line is the plan
  and the account's own windows with the binding reset: `Max · 5h 41% · 7d 77% · 7d resets in
  22h 10m`. Deliberately not the scoped windows, which belong to the rows.
- A row's line (`AccountUsageMenu.modelSummary`) is the windows scoped to that model, plus a
  countdown only when a window of the row's own is what binds: `7d Fable 89% · resets in 15h`.
  The countdown stays bare beside a single reading — attributing it there repeats a name three
  inches from itself — and names its window only when the row states more than one. Rows the
  plan meters no differently carry no line at all.
- Every row keeps its **ring**, gauging the binding window per model, so the row whose scoped
  window is nearly spent sits visibly fuller than its neighbours. Both menus draw the same
  ring, gauging the same binding window, because two rings a click apart that meant different
  things would be worse than no ring.

**This is the third design, and the header is what makes the first one work.** Scoped-only rows
were tried, and three models listed with a number beside exactly one of them read as two failed
lookups. Repeating the account's windows on every row fixed that and was the second design —
but on the common account with no scoped window at all it printed one sentence five times,
which reads as a rendering bug, not as five models. The header resolves both: a bare row under
a stated header means "nothing beyond the line above", and nothing repeats. The row that leaves
the choice to the CLI is metered by the account's configured default, or by nothing at all when
the account names none — in which case the header already said everything there was to say.

The model menu reads the cache without asking for a refresh per row; the conversation header's
copy of it asks once for the whole menu, since unlike the composer it has no prefetch on appear.

**Both model menus decorate — the composer's and the running session's.** The conversation
header's chip listed models with no readings at all for as long as it existed, which is the one
place the numbers are most actionable: switching model mid-conversation is exactly the move a
spent window calls for, and the pill only ever spoke for the model already running.

A window whose `resets_at` has passed keeps its identity but not its percentage — the stale
value describes the *previous* window, so it renders as `—`, never as pressure. The pill
hides entirely for accounts with no usage source (Claude without either
source): a control with nothing to say is noise in the always-visible corner.

The same reading is put where an account is **chosen**, because that is the moment the number
changes a decision; the pill speaks only after the session exists. Twice over, at two
resolutions:

- `AccountUsageMenu` writes each login's reading onto its item in the composer's **identity**
  chip menu — every runtime's logins, in one flat list — so the accounts are compared *before*
  one is picked. It shows the *cached* value and
  starts a refresh — a menu is built synchronously and a fetch is a network round trip, so
  the alternative to what is known is nothing at all. `prefetch()` is therefore called where
  the surface *appears* (launch, and each time the composer is shown) rather than where the
  menu opens, which is already too late for that open. Warming **every** runtime's logins, not
  the selected one's, is what a list spanning all four needs.

  **The reading is a table, not a sentence — this is the fourth design and the first one that
  scales to the comparison the menu exists for.** The line it replaced was
  `Claude Code · Max · 5h 27% · 7d 81% · 7d resets in 19h 36m`, toned per run, with a 14pt
  meter under the brand mark. Read one row at a time it was fine. Read as a menu it had five
  faults, and every one of them comes from the same root — *in a sentence, a value's position is
  set by the length of the name in front of it*:

  1. **No columns.** Three logins put their three 5-hour numbers at three different x positions,
     so comparing them is a search rather than a glance.
  2. **One separator for seven kinds of thing.** `·` joined runtime, plan, window, value, scoped
     window and countdown alike, so it gave the eye nothing to skip by.
  3. **`7d` written three times in one line** (`7d 37% · 7d Fable 0% · 7d resets in 2d 6h`) —
     and that repetition is what pushed the line past `ThemedMenuLayout.maximumWidth`.
  4. **So it truncated, and the countdown is what lost its digits**: `7d resets in 5d 1…`, a
     sentence claiming to be complete.
  5. **The meter could only ever be a hue.** 14×2pt under the mark: 27% and 37% draw the same
     length, so it repeated the tint the value already carried and added no second reading.

  Each window is now a `ThemedMenuMetric` — a name, a bar, the number and its countdown — and the
  menu measures one plan across every row, so every row's `7d` is in the same place as every other
  row's. A plan metering one window leaves the `5h` slot **empty rather than closed up**: closing
  it would move the remaining reading to where the other logins keep a different window, and the
  gap itself says that plan has one window. The numbers stay beside the bars: the bar is the
  glance, the number is the precise answer.

  **Fifth design (2026-10-29): the windows stack, and the bar carries the clock.** The fourth put
  the windows side by side as columns on the title's line, and the fitting pass judged that two
  bars, two values, a rule and a countdown did not fit beside a readable name — and the judgement
  was wrong. The panel is sized to its widest text plus the readings, and the pass then asked a
  fixed 96pt of names that needed less, so readings measured to fit were found not to. (The
  reported panel was below the width cap, and at a content-sized width that is the only way the
  check can fail.) It dropped the second column into the subtitle, and on a real menu every row read
  `5h ▬ 46%` at the right and `7d 35%` under the name — one window in two places, and the
  comparison by length gone for the weekly window entirely. The name's floor is now never more
  than the widest text (`ThemedMenuMetrics.entries(_:fitting:)`), and each row's two lines carry
  one meter each: `5h` on the title's line, `7d` directly under it, on every row, at one x
  (`ThemedMenuMetrics.metricLines` / `ThemedMenuMetricPlan`; see
  [`design-system.md`](design-system.md)). A weekly-only plan leaves
  the top line empty and keeps its `7d` on the second; the plan is an ordered union, so a
  weekly-only login listed first does not move `7d` to the top for everyone. Stacked, the block
  is one meter wide, which is what lets it fit — and the room that frees went into what a glance
  needs:

  - **A 64pt bar** instead of 28pt.
  - **The clock's tick** (`ThemedMenuMetric.timeMark` = `Window.elapsedFraction`), the same
    linear mark the pill's popover and the phone's picker draw: fill short of the tick is spending
    slower than time passes, fill past it faster — the one thing a percentage cannot say, and the
    difference between `46%` that resets in 13 minutes and `46%` with four hours to run.
  - **Each window's own countdown** at the end of its line (`13m`, `4d 2h`). The fourth design
    showed one countdown, the binding window's, prefixed with its window name so it could not be
    misattributed; on its own line a countdown is attributed by position, so every window gets
    one and none needs a name. It takes the critical ink with its window — on a spent week, when
    it comes back is the number that matters.

  A window whose reset has passed draws `—`, an empty track, **no tick and no countdown**: its
  number belonged to the window before, and so would any position in it. When the window that
  binds the model this session would run is a *scoped* one, its reset follows it into the
  subtitle (`7d Fable 89% · resets in 15h`), since the meter lines carry only their own windows'.
  When even the stacked block cannot fit beside a name — a narrow screen, the largest text size —
  every reading is written into the subtitle at once, never one window as a meter and the other
  as words.

  **What paid for the grouping was the section head.** The rows are filed under one head per
  runtime, so `Claude Code · ` — the longest segment on the line — comes off every row and is
  said once. This costs no navigation: a header is not a submenu, so reaching another runtime's
  login is still the one press it became when this stopped being two sections. A runtime with no
  login to offer keeps its bare row and gets *no* head, because a heading over a single row
  repeating its own name is furniture.

  The **plan** joins the title's line (`titleDetail`), quieter than the name — demoting it to a
  second line would compete with the weekly meter. The meters are fixed and the *name* is
  elastic, so a menu at its width cap truncates the name — the one thing still recognisable from
  its first half — and never a number. The name has a 96-point floor, scaled with chrome text.
  Plain runtime/action rows reserve no meter block. This remains host-owned menu layout:
  destination eligibility, account routing, usage truth, keyboard navigation and accessibility
  stay Threading's responsibility. The **scoped model windows** are the one thing a shared line
  cannot hold — a scoped window's name is its length *and* its model (`7d Fable`), so a line per
  model would be a meter almost every row leaves empty — and they are written into the left half
  of the row's second line, present on the few logins that have one.

  **Which image the row carries still depends on whether it has to name its runtime.** A menu row
  has exactly one image slot. Where the runtime is a foregone conclusion it holds
  `UsageRingImage`, as it always did. In the composer's identity menu it holds `AccountMarkImage`
  — but the **plain** mark now, not the metered one. Its 2pt underline existed only because a
  14pt slot was the only room a reading had; the meters carry the length now, so the mark goes
  back to being identity alone. (Composing mark and ring — the mark drawn *inside* the ring — was
  tried in the metered era and rejected on the render: at 14pt the enclosed mark is a coloured
  smudge that identifies nothing, which was the one job it was added for.)

  Tones are unchanged and still semantic: window names, separators and countdowns at the muted
  tier — except a critical window's countdown, which takes the window's red — values in the row's
  own ink until their window passes the warning threshold and in its severity colour after — the
  pill's grammar, which the model rows also keep. The tick is in the label's ink on every row: it
  is chronology, not a reading, and it carries no tone of its own. The tint remains a
  second signal, never the only one; the numbers say the same thing in any ink, and a classic
  selection band flattens every tone — text *and* bar — to its own authored pair.
  `AccountUsage.readings` is the shared structured source, and it now carries `fraction` beside
  `value` so a bar and the number next to it cannot disagree about whether there is anything to
  report: an expired window prints `—` and draws an **empty** track, never the full one a
  fraction carried over from the previous window would have drawn.

  `AccountUsageMenu.apply` is the seam: the reading half of `decorate` with the account lookup
  taken out, so a test and the dropdown render sweep both build the row the composer assembles
  rather than re-deriving it. `ThemedMenuItem.spokenSummary` is that row joined into one line —
  what the tooltip and VoiceOver get, since neither of them can see a meter or a tick, and a row
  announced by its name alone would be a login with no reading at all.
- The composer's own reading is **one line inside the prompt box**, on the row that carries
  what the session will run with. It is `AccountUsage.compactSummary` metered by the model the
  session would launch on, which is the same string the toolbar pill draws once the session
  exists, so the number a login is chosen on is the number that goes on being watched. Its
  tooltip carries what the reading cannot: whose account it is, where each window stands and
  when it comes back, and how old the reading is.

  It replaced `AccountUsagePanelView`, which drew every window in full under the chips, one
  `UsageWindowRow` per window with its bar and time mark. That panel had to be **told how much
  room it could have**, because one bar per window plus one per metered model is a list the
  provider lengthens and a panel taller than the pane makes the *window* taller — see
  [`window-chrome.md`](window-chrome.md#a-pane-cannot-be-taller-than-its-window). A line cannot
  do that, whatever the provider reports, which is the stronger version of the same rule and
  why the fitting pass went with the panel. The full drawing is still a click away in the pill's
  popover, where the pane's height is not at stake.

`UsageWindowRow` and `UsageBarView` belong to the toolbar's popover and the usage settings page
now. `AccountUsageFleetView` lays the same readings out as a table — `UsageWindowGlanceCell`
puts a window's bar and value, or a spent window's wait, and the moment it resets under that
window's heading — in one `AccountUsageFleetRowView` per login: a name-ordered, virtualized
multi-account surface shared
by Settings and the toolbar's Option-click popover. A project's Default Accounts editor builds
its table from the same row ([below](#the-editor-is-the-fleets-table)). Its aggregate reports account
states and the out login that is back soonest, never an average across incompatible windows. A custom-limit mark is
keyed once in each host's footer rather than repeated under every window or login.
`AccountUsage.readings` is the structured reading every tinting surface consumes — the
pill's attributed build and both menus' toned segments — and `AccountUsage.compactSummary` is
the same list joined plain, for the surfaces that cannot tint: the tooltips and the composer's
line inside the prompt box.

**A bar travels to a new reading rather than appearing at it** (`UsageBarView.apply`): the fill
eases over `Design.Motion.standard` and the severity tint crossfades, while the words state the
new reading outright, because a number counting up is unreadable mid-count. The travel eases out
with **no overshoot**, unlike `ThemedToggle`, whose settle past the end is what gives its knob
weight: a gauge may not draw a value it does not have, and a bar sailing past 90% and easing
back would report a level the account never reached, on the one surface whose whole job is to
say how much is left.

`Design.Motion.standard` is zero under Reduce Motion, so the same guard that skips a pointless
travel is also the accessibility branch — and it lands the value synchronously rather than
costing a frame to arrive at what the caller is entitled to have now. A bar outside a window,
or one leaving it mid-travel, lands for the same reason: the display link retains the view.


## Usage Windows

The short window is **anchored**: it opens on the account's first message and resets a fixed
span later, rather than sliding continuously. That single fact is the whole premise of the
Usage Windows page, because it means the *phase* of the window grid belongs to whoever sends
that first message.

`AgentCapabilities.anchoredUsageWindow` states it, and Claude is the only claimant. The evidence
is `ClaudeUsageFetcher`'s own readings: `resetsAt` stands still through a session and jumps by
exactly five hours when a new window opens, which is an anchor. Codex reports a five-hour window
too, shared between local messages and cloud chats, but whether its reset is anchored or sliding
is unpublished, and the two are indistinguishable until an account goes quiet across a boundary.
So the flag stays off there until it can be measured from an account's own history — the honest
order, and the reason `AgentLauncher.usageWindowPokeCommand` already has the Codex branch written
behind the gate. Grok and OpenCode report no windows here at all, and xAI's acceptable-use policy
forbids scripted access outright, so neither is a candidate whatever it starts reporting.

Nothing in the feature is provider-named below that flag. The window it moves is
`AccountUsage.anchoredWindow`, chosen as the **shortest window the provider reports** rather than
by matching `5h`, and its length comes from the provider's own `windowDuration`. A runtime that
meters on four hours needs no change here.

### The arithmetic

`UsageWindowPlan` is pure, which is what makes a feature that spends someone's rate limit
reviewable at all. Two numbers drive it:

- **Burn** (`UsageWindowBurn`): how long this account takes to spend one window *while actually
  working*. Deliberately not "time from window start to exhaustion" — a window anchored at 07:00
  and exhausted at 15:00 did not take eight hours of work if two of them were lunch. Idle
  stretches are dropped and what is measured is the rate during movement, inverted. Nobody is
  asked for this number; `UsageHistoryStore` has been collecting the readings it comes from since
  long before this page existed.
- **Lead** = `windowLength - burn`. When the window opens exactly `burn` before the working day
  starts, it is drained at the moment it resets: nothing wasted in front of it, and no wait
  behind it. Lead too short and the morning ends capped; lead too long and the window expires
  before the first message, which is identical to not poking. That is why it is derived rather
  than typed into a box.

Measured against a nine-hour day at a three-hour burn: two windows and six productive hours
without a poke, three windows and seven with one. `UsageWindowPlanTests` asserts exactly that,
and the settings diagram draws it.

**It raises no limit.** The same window holds the same allowance and the weekly cap does not move
at all, so the extra window is a week spent faster. `weeklyAheadOfPace` is the consequence: when
the weekly window is running ahead of the clock (`fraction` past `elapsedFraction`, the same pace
comparison the bars draw), the poke stands down.

### Why it is not a cron line

Claude Code ships schedulers of its own, and a 07:00 job that sends `.` is three minutes of work.
What a cron line cannot do is **look first**. It fires whether or not a window is already open, so
on every day the user started early it spends a message to achieve nothing, and it can never
notice that yesterday's window is still open. Every rule worth having reads state only the app
holds: the reading, the burn history, whether a session is busy right now. `UsageWindowPoker`
gathers those and `UsageWindowPlan` decides; the runner itself is deliberately thin.

The rule that reopens a window expiring at lunchtime is not a rule. It falls out of "no window
open, inside the working day, past the poke time" — and the reason it does not then fire at every
boundary of a working afternoon is the `working` hold: a busy account opens its own window with
whatever it sends next, so poking it would pay for something that was about to be free.

### The guards, and why each exists

| Hold | What it prevents |
|---|---|
| `usageUnknown` | Poking blind. Without a reading, whether a window is open is a guess |
| `windowOpen` | Spending a message on a window that is already open |
| `working` | Paying for what the user's own next keystroke does for nothing |
| `settling` | The next tick reading the same stale reading and poking again |
| `neverExhausts` | Firing daily for someone who never reaches the short limit |
| `tailTooShort` | A window opened with an hour of day left, four hours of which expire overnight |
| `weeklyAheadOfPace` | Winning a morning by spending the week |
| `dailyLimitReached` | A defect in any rule above turning this into a poller |

The daily limit is not a tuning knob. It is enforced below the rules, and three is one more than
a nine-hour day needs.

### The run itself

One message, on the named account, through the official CLI. `usageWindowPokeCommand` routes with
the account's own environment key (a window belongs to a login, so poking the default one buys
the named one nothing), asks for the cheapest model, and carries no context at all: no MCP
servers, no tools, and a scratch working directory, so nothing loads a `CLAUDE.md` or a tool
catalogue whose input tokens would be charged to the weekly limit the feature exists to protect.
The reply is discarded unread; only the timestamp was ever wanted.

Two locks keep it out of a test run. `UsageWindowSettings` writes through `PreferenceStore`, which
redirects to a scratch suite under a hosted test bundle, and `UsageWindowPoker.start()` refuses
outright when `XCTestCase` exists. One would do; the consequence of neither — a background process
spending the developer's own weekly limit every morning — is worth two.

### The page

`UsageWindowPreferencesViewController` puts the explanation and the picture above the controls,
which is the opposite of every other settings page here and deliberate: this one configures a
consequence of how a subscription meters time, and it sounds like a trick until it is drawn.
`UsageWindowGridView` draws the same day twice, anchored where the first message would land and
anchored where the poke puts it: a block per window, the gaps between them the resets, the
productive stretch filled, and the hour gained in the accent colour beside the second lane.

The two time pop-ups offer starts from 04:00 to 22:00 and ends from 12:00 to midnight. The
start used to stop at 13:00, which quietly assumed the working day was the one with the office in
it; someone who sits down at 19:00 after their day job has the same claim on a window opened at
17:00, and the planner needed no change to give it to them — only the page did. The end stops at
midnight because `UsageWindowSchedule` reads an end before a start as a half-entered setting,
not an overnight shift; a day that crosses midnight is not expressible yet, and the latest start
is placed exactly `minimumWorkdayMinutes` before the latest end so the pair can never describe
no day.

**Every surface in it is drawn by `ThemedSurface`.** A window block is a trough in whatever the
current material says a trough is — flat with a hairline edge on the modern themes, a sunken
bevel under Platinum, and filled with chunks rather than a smooth bar under Win98, whose
`progressStyle` is `.segmented`. That last case is why `ThemedProgressDrawing.drawSegments` was
split out of `drawSegmented`: a surface drawing its own trough still has to fill it the way the
theme fills a progress bar. The first version drew its own 1pt border at its own corner radius,
which is how a diagram ends up looking like it came from a different app.

Three things the renders caught that no assertion would have.

- The day-start rule ran the full height of the view and struck through the lane titles. Moving
  the titles into a **left column** fixed the cause rather than the symptom: with the plot a clean
  rectangle, one rule serves both lanes and crosses nothing.
- Blocks carried three states (before you sat down, working, waiting), and the faint one was
  fighting the empty one. There are two now. Which state an empty stretch *is* comes from which
  side of the rule it sits on, which is what the rule is for.
- Platinum's caption is a taller face than the system one, and the axis label drawn on the floor
  of its band lost its descenders off the bottom of the view. It is centred in the band now.

And one thing the renders could *not* catch, because the fixture was too clean. The text columns
were fixed widths sized to the longest strings imagined for them, and the fixture's round
three-hour burn produces exactly those strings — but a *measured* burn writes minutes into every
figure (`6h 36m working  +1h 23m`), which is wider, and macOS 14 stopped clipping drawing to a
view's bounds, so the overflow ran out of the diagram and across the settings card's own frame.
The columns are measured from the strings actually drawn now, the old constants kept only as
floors, and `testTheDiagramDrawsNothingOutsideItsOwnBounds` renders the grid inside a transparent
margin with a minutes-heavy burn and asserts the margin stayed empty.

The accessibility label states both lanes' window counts and totals outright, because the whole
argument is carried by fill and by one extra break, and neither survives being read aloud.

## Your own limits, ahead of the provider's

The provider's limit used to be the only limit Threading knew: every consumer of pressure — the
pill's tints, `LimitEscapeRanking`'s eligibility, the scheduled-send headroom check, the
usage-window poke's guards — read a provider window against 100% of itself. A **custom limit**
(`CustomLimit`) is a line the *user* draws on one account, evaluated locally, feeding the same
consumers. Today it can tell you when you reach it; the rest of the ladder is
[the draft](../feature-drafts/limit-management.md).

A rule has three parts: a **metric** (what is measured), a **bound** (where the line is), and
**consequences** (what happens on approach and at the line).

- `CustomLimitMetric` declares three shapes and implements one. `fixedCap` reads a provider
  window's own `fraction` against a constant. `paceShare` and `syntheticWindow` are named in the
  stored enum so the record does not have to change shape when they arrive, and
  `CustomLimit.isSupported` is what stops a rule written by a later build being evaluated as
  though it were a fixed cap — a pace share's bound is a share of *elapsed time*, and reading it
  as a fixed cap would fire alerts at a line the user never drew.
- `CustomLimitTier` is the consequence ladder — `show`, `notify`, `hold`, `park` — ordered, so a
  higher tier implies the ones above it rather than being a separate list of opt-ins.
  `effectiveTier` clamps to what the build implements: a rule stored at `park` still evaluates,
  at `notify`, because a limit that decodes and then does nothing is the silent forgetting the
  stored raw values exist to prevent.

**Thresholds are fractions of the bound, not of the window**, and the direction is stated once
because the two halves disagreeing is how a notification ends up naming a number nothing else on
screen shows. "Tell me at 50% of the weekly" is a bound at `0.5` with one threshold at `1.0`;
"keep this under 80%, warn me on the way" is a bound at `0.8` with thresholds `[0.75, 1.0]`. What
a *sentence* names is always the percentage the **window** reads (`threshold × bound`), since
that is the number printed everywhere else — a receipt quoting a fraction of a bound would be the
only place in the app where "60%" meant something other than 60% of the window.

### The evaluator

`CustomLimitEvaluator` is pure, in `UsageWindowPlan`'s shape and for its reason: a rule standing
between a person and their own quota has to be arguable from a table, because every failure it
can have is a quiet one. An alert that did not fire and a hold that engaged on nothing look
identical from outside the app.

It takes the rules, the account's last `AccountUsage`, the thresholds already announced, and
`now`. It returns, per rule: consumed-of-bound, the raw provider fraction, the state, a
structured reason, and the thresholds newly crossed. The sentence a receipt prints is
`CustomLimitReceipt`'s job — keeping `L10n` out of the judgement is what lets the tests assert on
the answer rather than on this month's wording.

Two rules the assertions exist for:

- **A sparse jump fires once.** A reading that steps from 48% to 61% past lines at 50% and 60%
  names 60% and marks both. Announcing every line in between is the alert fatigue this feature is
  supposed to be careful about; marking only the highest would make the skipped line arrive one
  reading late.
- **An unknown reading is a missing reading, never headroom and never spend.** `notify` goes
  silent on it — an alert derived from a guess is noise — while `hold` and `park`, when they
  arrive, engage, and the receipt names the missing reading as the reason. "Over your line" and
  "cannot see" have opposite remedies. An **expired** window is an unknown reading: its
  percentage describes the turn before this one, and reading it as consumption would fire this
  instance's alerts off the last instance's spend.

**Severity is computed against the effective bound**, reusing `warningFraction`/`criticalFraction`
rather than inventing a second vocabulary. An account at 47% raw under a 50% line tints critical
while printing 47%: the number is the fact, the tint is the pressure. Nothing about a rule changes
a bar's length or its printed percentage — a bar drawing full at 40% would lie about the figure
beside it.

### Drawing the line where the reading is

`CustomLimitBounds` answers the question every surface that *draws* a window has and none of them
should compute for itself — a pill, a bar and a menu column disagreeing about which of two rules
binds a window would be three readings of one fact. It reports the tightest **supported** rule on
a window, the effective bound, and the severity that follows.

Two rules draw nothing. A rule at the provider's own line has no line of its own — a tick at 100%
would mark the end of the bar as though the user had put it there, and an alert-only rule made to
fire one notification must not add furniture to a gauge. And a metric this build cannot evaluate
cannot be drawn either, for the reason it is not evaluated.

**The line is a colored vertical marker.** `UsageBarView.capMark` uses the custom-limit role while
the pace `timeMark` stays neutral, and `UsageLimitLegendView` repeats that mark once in the footer
of the one-account popover or the all-account fleet. The earlier change in track strength was too
easy to read as shading or a rendering accident, especially on a six-point bar. Color plus the
written key makes the two linear positions intentional and remains valid over historical progress
styles, whose authored trough is left untouched.

The clock tick has an opaque white core and black outline. A label colour selected for the
popover ground cannot contrast with a white usage fill; the paired inks keep the tick visible
on either side of the fill edge and over segmented materials without guessing one background.
The outline expands its footprint without moving its time coordinate. Popover render evidence
covers early time inside a white fill, empty track, and a coincident fill edge.

**Three things the line does not touch**: the fill's length, the printed percentage, and
consumption past the line — which still draws at full strength, because that spend really
happened. What moves is the tint, computed against the effective bound. A row reading 47% under a
50% line prints `47%` in the critical tint: the number is the fact, the tint is the pressure.

The exact rule still names itself in the row's tooltip and in what the row is read out as. The
footer key says what the marker vocabulary means; the row says which limit that particular line
represents.

**The identity menu's metric columns take the same tone**, and nothing else about them changes.
That is where a fenced-off login has to read as pressured, because it is the moment an account is
being *chosen*: a shared login at 47% of a 50% share is nearly spent, and a menu drawing it in the
same quiet ink as a free login at 47% hands the user the wrong one. The label, the value and the
bar's length stay the provider's, since a column that shortened or renumbered itself under a rule
would be answering a different question from the one the other logins' columns answer — on the one
surface where two logins are read side by side.

**The always-visible pill is opt-in per rule** (`showsInToolbar`, switched on the rule's own row).
That is the one surface a user cannot dismiss, and it must not acquire a new red state because
somebody made a rule to fire one quiet 50% alert; every other surface reads every rule, because
they asked to be there. An opted-in rule does two things and adds no segment — its window is
already printed. The segment keeps its raw number and takes the effective tint, and
consumed-of-bound joins the comparison the **ring** gauges: `CustomLimitBounds.bindingWindow` is
the fullest share of its bound rather than the fullest window, which is the shipped rule exactly
when no line is drawn. The ring's *fill* stays the provider's figure — a ring filled to
consumed-of-bound would report a level the account never reached, on the one control whose whole
job is to say how much is left.

**The model menu carries the scoped half**, which is the one surface where a scoped limit is
*actionable* — a spent Fable window is escaped by picking something else. Its header takes the
account's own windows' tones and each row takes its model's, so a line drawn on one model's window
tints that row and no other.

**The Limit History chart draws the cap as a horizontal `ThemedChartValueRule`**, not as a marker.
`ThemedChartMarker` is anchored to a `Date` and drawn vertically, which is right for the three
things it already marks — a reset, an expiry, a projected exhaustion all happen *at a time*. A
limit is not an event: it is a level the series is read against. Making it a marker kind would
have given that enum one case whose geometry contradicted the other four. Only a fixed cap is
drawn; a pace share's line moves with the clock, and one horizontal rule across a week of history
would be a line that was never there.

### The other two metrics

**Pace share** (`share × elapsedFraction`) is the shared-login shape, and its line **rises with
the clock**. That is why nothing reads `rule.bound` directly: `CustomLimitBounds.resolvedBound`
is asked for the line *at a moment*, and returns nil where it cannot be placed — a pace share on
a window whose length the provider never stated has no elapsed fraction to take a share of, and
inventing one would draw a line nobody set. Nil reads as "cannot see", which holds and does not
alert.

`consumedOfBound` treats **zero spend as zero consumption whatever the line is**. A literal pace
share opens each window with a bound of exactly zero and the division is `0 / 0`; the answer is
not "infinitely over", because nothing has been released and nothing has been taken from the
account's owner. That single rule is what the draft's proposed "grace floor" would have bought,
which is why there is no floor.

**Synthetic windows** (`CustomLimitTrailingWindow`) measure consumption inside a trailing span the
provider does not meter — a five-hour discipline recreated on a plan that meters only a week.
Funded by **fraction delta** over `UsageHistoryStore`'s samples, so the unit stays the provider's
own normalized metric and nothing is estimated. Three rules the arithmetic turns on:

- a **reset inside the span** ends the subtraction at the reset evidence; subtracting across the
  boundary would read a clear as *negative* consumption, which then reads as headroom — on the one
  metric whose whole purpose is to notice a burst;
- history that does not reach back far enough **cannot answer**, and says so rather than calling
  the unobserved hours zero;
- the span starts at the last sample **at or before** the boundary rather than the first one
  inside it. History is sparse, so the true value at the boundary is unknown and the two
  candidates bracket it; starting earlier can only over-count, which holds sooner. A rule that
  exists to notice a burst errs toward noticing.

Its **instance is the span itself** rather than the provider window's turn, which is what makes a
trailing rule re-arm sensibly: a line crossed and then left behind can be crossed again once the
spend has aged out. Keying on the provider window's reset would have meant one announcement per
*week* for a rule about five hours.

Ledger funding — the draft's second source, for an account with no live reading at all — is
deliberately not built: it is the one place this feature would put an *estimate* where a limit is
enforced.

### Tier 4: park

A park is a hold plus one more consequence: `ConversationOutbox` stops draining at the turn
boundary, the row carries a mark, and the composer gets a strip. It **does not stop the keyboard**
— a turn typed and sent by hand goes, and the copy says so. Two deliberate differences from a
provider park:

- **It is not the triangle.** `ThemedWarningMark` means "the provider stopped this and you cannot
  answer it". A self-imposed cap is conduct, not weather, so the row wears the `RowConductSummary`
  mark — the family that already marks rows whose non-inherited settings act when nobody is
  watching — and the strip swaps its mark for the same glyph. There is no new `SessionActivity`
  case: the process really is idle and the provider really would accept a turn.
- **Continue Anyway is real and scoped.** The rule is the user's own, so overriding it is
  legitimate. `CustomLimitOverrideStore` keys the permission by account, rule and window instance
  and prunes it at the reset, so one late-night exception does not quietly disable the rule
  forever. It is stored at `preference` criticality rather than `rebuildableCache`, unlike the
  alert ledger: losing a fired alert costs one duplicate notification, while losing an override
  silently re-parks a session the user has already answered for.

The strip is the escape strip's surface with a `source` — same geometry, same two offers, a
different mark and different words. A provider refusal **outranks** a park where both stand: it is
the one the user cannot answer, and naming the smaller fact on top of the larger one would be the
wrong way round.

`UsageBarView.drawnFillWidth` and `drawnCapMarkFrame` exist because a test once reached the fill
through `subviews.first`, and adding another layer quietly made that a different view — the test
then reported a fill of zero for a bar drawing correctly. A gauge a test has to index into is a
gauge whose tests break on layering.

### Holding Threading's own spend

`CustomLimitBounds.hold` is **one decision for four seams** — the scheduled-send delivery, the
usage-window poke's guard table, `LimitEscapeRanking`'s eligibility, and the control plane's
admission — because a hold that four call sites each decided for themselves would be four subtly
different lines, and the user drew one. Only rules armed at `hold` or above are asked: a rule that
exists to colour a bar or fire one notification has not been given permission to stop anything.

Its two refusing cases are kept apart rather than collapsed into a bool, because **"over your
line" and "cannot see" have opposite remedies**. Holds engage on unknowns, asymmetrically with
alerts, which go silent on them: an alert derived from a guess is noise, while a hold skipped for
a missing reading spends the user's quota for a reason they cannot see.

What each seam does with it:

- a **scheduled send** stands aside and re-arms at the window's reset — the user asked for the
  message to go, and a limit is a "not yet" rather than a "no". `ScheduledResetPolicy` bounds how
  many times that may happen, and a hold with no reset to wait for lets the send through rather
  than eating it. The reset-anchored `hasRoom` check takes the effective bound too: on an account
  fenced at half, 60% is not room;
- the **usage-window poke** gains a `customLimitReached` row, last in the guard table, because
  every guard above it describes the provider's arithmetic and this one describes a line over it;
- `LimitEscapeRanking` refuses a fenced login as a destination and reports it through
  `exclusions`, so a receipt can say **"excluded by your limit"** rather than leaving it looking
  spent — silent exclusion slanders an account with headroom and points the user at the provider
  for a line they drew themselves. Its pace deficit generalizes to
  `bound × elapsedFraction − usedFraction`, which is the shipped formula exactly when no rule
  draws a line, and is the "yours vs. theirs" answer when one does;
- the **control plane** refuses `send_to_session` with `targetHeldByOwnLimit`, carrying the rule's
  own sentence. The check runs *after* the scope checks, so a caller cannot learn whether a
  session outside its scope has a limit on it. The plane asks through a `Dependencies` closure
  like every other fact it needs, so the refusal matrix stays a table test.

### Manager account decisions use the same readings

A Manager grant exposes two read-only views rather than a second account model. `list_accounts`
returns enabled same-provider logins, their metering windows, own-limit holds and the shared
`LimitEscapeRanking`; a missing reading remains **unknown**, never synthetic headroom.
`session_cost` reads the transcript usage ledger for one chat or the project and preserves its
priced/unpriced provenance.

`"best"` in a manager's spawn, resume or move request is one choice at one moment. The control
plane force-refreshes the candidate readings, asks `LimitEscapeRanking`, and returns both the
chosen login and exclusions such as **excluded by your limit**. It does not install an automatic
failover policy. A named destination follows the same fresh-reading and `CustomLimitBounds.hold`
guards, so manual, scheduled and manager-initiated spend cannot disagree about whether a login is
available.

Moving a managed child is allowed only while it is idle and is capped at three account moves per
child per day. The manager never answers the user's running-session confirmation and never reaches
an upgrade-plan action. An optional `SpendCeiling` on the grant adds an admission line for work the
manager starts; it selects an account/window and maximum fraction, but window semantics and the
underlying readings remain owned here by the account system.

### Window instances, and why a rule re-arms

A rule re-arms when its window does, and "when its window does" cannot be read from the
identifier: `7d` is the same window all year. `CustomLimitWindowInstance` is the window's id
**plus its reset moment**, and that pair is what tells this week's weekly from last week's.
`UsageAlertLedger` keys its fired thresholds by account, rule and instance — the account is part
of the key because a rule inherited from the app-wide defaults is the *same rule id* on every
login, and without it the first account to cross 50% would silence the other four.

Pruning is what re-arms: a record whose `resetsAt` has passed is dropped, and the dropped key is
returned so the notification it posted is withdrawn. **The ledger key is the notification's own
request identifier**, which is what lets a relaunch take down what the run before it delivered; an
in-memory set of delivered ids would have left last night's "weekly reached 50%" sitting over this
morning's fresh window. A window the provider reports without a reset never prunes on time, so the
map is bounded by count as well.

### Not an attention alert

`UsageAlertCenter` is deliberately **not** a fourth `AttentionAlert` case. That family is
session-scoped and every case in it is a change the user can act on *in that session* — which is
why a provider limit stop posts nothing at all. A usage alert is account-scoped, explicitly
subscribed to by the rule that fires it, and actionable at the account level: slow down, switch
login, change model. So it has its own switch, and the session-attention master switch does not
gate it — someone who silenced their sessions has not thereby said they no longer want to hear
about their quota.

Evaluation is **edge-driven, never polled**: a new reading (`AccountUsageDidChange`), and a rule
being edited. A fixed cap moves only when the reading does, so those are the complete set of
moments its answer can change; the armed wakeup the draft describes belongs to the pace-share
metric, whose bound rises with the clock, and arrives with it.

A later line on the same rule **replaces** the earlier banner rather than stacking beneath it,
because the request identifier is the rule's turn of the window. "Every 10%" on a busy account is
the user's explicit choice; five banners about one window is not what they chose. Switching alerts
off withdraws what they said and **keeps the ledger**: clearing it would make switching back on
inside the same window announce every line already crossed, in one burst.

Two locks keep this out of a test run, the convention the poke set: `CustomLimitSettings` and
`UsageAlertLedger` write through `PreferenceStore`, which redirects to a scratch suite under a
hosted test bundle, and `UsageAlertCenter.start()` refuses outright when `XCTestCase` exists.

### Where a rule is stored

Two scopes, not three. Per-account rules live in `AccountPreference.customLimits`, app-wide
defaults in `CustomLimitSettings`, and **absent means inherit while empty means none** — which is
why the account-level field is optional. An account whose owner cleared its rules must keep having
none rather than quietly picking the app default back up, and a plain array could not say so.
Project and session scopes are deliberately not offered: a limit is an account fact, and a
per-session budget is an *authority* that belongs to the control plane's grants.

Resolution is one seam (`CustomLimitSettings`), and the two editing verbs live there rather than
on the account store, because both are resolution questions:

- **Adding** a rule to an account still on the defaults **materializes what it had** and appends.
  The other reading — a first rule replacing the inherited ones — is surprising in the direction
  that silently stops telling somebody about their quota.
- **Removing** an inherited rule materializes the same list minus that rule. A Remove button that
  did nothing because the list it was drawn from belongs to another scope is the quietest kind of
  broken, so an inherited row is drawn like an owned one, marked `from All Accounts`, and works.

`AccountPreferencesStore` moved to `PreferenceStore` with this. Everything in that blob is a
choice — an icon, a name, a login switched off, and now a line drawn on a quota — and the tests
are hosted in the app, so `.standard` there was the developer's own account preferences.

### The page

`AccountLimitsSectionController` is the "Your Own Limits" half of the Accounts page: the switch,
an **All Accounts** fold, one fold per login, and a note that says what this slice does *not* do.
The app-wide fold comes first because it is the one that explains the others — a login's rule
reading `from All Accounts` is only legible beside the place those were set. It is its own controller
because it holds state the rest of that page does not — which folds are open — and the page
rebuilds itself wholesale on every edit; a fold that closed each time a rule was added would be
the page arguing with the person using it. Its stores are injectable, so its tests drive it over
their own suite rather than leaving rules in whatever the next test reads.

The templates are named in the user's terms — *Tell me when… Weekly… it reaches 75%* — and the
windows offered come from what the account's reading actually reports, so the menu never offers a
limit on a window this login does not have. With no reading yet, the two lengths both providers
normalize to are offered, and the resulting rule reads "No Weekly reading yet" until one
arrives — which is the honest state, and visibly so. Naming a window with no reading is what
`UsageDefaults.label(forWindowID:)` exists for: there is no `Window` to take a `label` from until
one lands, and the identifier is a key — a key on screen reads as a leak.

The primary menu keeps its fast presets and one compact `Custom values…` submenu exposes the five
exact routes: one-time alert, repeating step, fixed cap, synthetic rolling window, and reserved
pace share. This keeps the full preset menu inside the compact Settings height while making the
exact actions one predictable level deeper. The shared `IntegerPromptAlert` validates whole
numbers before `ThemedAlert` dismisses, retaining the typed value and replacing its standing range
hint with a correction when needed. Percentages are 1…99; the reserve prompt stores the complement
as the pace allowance, so “leave 37%” becomes a 63% share of what elapsed time has released. A
custom synthetic window takes both budget and hours, bounded to 1…168 hours at the prompt and
stored-record validation boundaries; with ten rules per account and quarter-hour history, both
cardinalities of the evaluation remain bounded.

Two defects the render caught and no assertion would have, both now asserted directly:

- the cards sat at about a third of the pane while every assertion about the section's width
  passed, because a vertical `NSStackView` aligned `.leading` gives each arranged view its
  *fitting* width. `SettingsUI.page` states the same rule for its own sections and for the same
  failure; a view that *is* one section has to restate it internally.
- with the label column cut to that width, a one-line caption wrapped into five lines and
  `Claude Code` truncated to `Clau`.


## Companies

A **company** is a named, ordered group of logins that share a payer and a data boundary:
`Company { id, name, members, pick, switchesOnLimit, startsOtherAgent }`, keyed by `CompanyID`.
The plan and its decisions are the feature draft
[`companies.md`](../feature-drafts/companies.md); what has landed is the model and its rules,
and new work starting on a company login with room
([below](#new-work-starts-on-a-company-login-with-room)).

- **Off by default, and off means as before.** `CompanySettings.isEnabled` (`PreferenceStore`
  key `companiesEnabled`) is read before any company is: while it is off no list groups, no
  project resolves a company, `AgentAccount.companyID` is nil on every login and the store is not
  even loaded. The companies are kept for when it is switched back on.
- **Stored once, as configuration.** `CompanyStore` keeps every company in one
  `RecoverableDefaultsStore` record (`companies`) in `PreferenceStore`, as
  `AccountPreferencesStore` keeps per-login choices, so a hosted test never writes the
  developer's own and an unreadable record is kept aside rather than overwritten. Every write is
  normalized: unique ids, one-line trimmed non-empty names, logins de-duplicated and capped at
  `ProjectAccountDefaults.maximumEntries`, at most that many companies. Each change posts
  `CompaniesDidChange` and `AccountPreferencesDidChange`, which every account surface already
  rebuilds on. A company decodes forward and backward: an absent field takes a new company's
  default (switching on, another agent off, in order), an unreadable value costs that value.
- **A login is in at most one company.** Adding it to a company, or making one with it, takes
  it out of any other. A login switched off or removed keeps its place, as in a Default Accounts
  list. Discovery stamps `AgentAccount.companyID` in `applyingPreferences` from
  `CompanyStore.activeMembership()`, read once per roster, and every rebuild of an account
  carries it.
- **A project's company is explicit or inherited.** `Project.company` rides in the project
  payload like `defaultAccounts` (no migration): nil is automatic, otherwise a company or
  `.noCompany`. `ProjectCompanyResolution` answers narrowest first and names the fact that
  decided: the project's own choice, where a deleted company resolves to none rather than
  falling through; then another checkout of the same repository (`lastKnownRepositoryIdentity`),
  inheriting only what a checkout answers for itself, never what it inherited, with the main
  working tree deciding when they differ; then the one company holding every company login of
  the project's own Default Accounts; else none.
- **Stored facts only.** The main working tree is the checkout whose recorded repository
  identity is its own `<folder>/.git` (`GitInfo.isMainWorkingTree(folderPath:repositoryIdentity:)`),
  so resolution runs no git process and reads no file on the main actor, and its answer cannot
  change with a warm or cold memo. By that rule a submodule or a `--separate-git-dir` checkout
  has no main working tree.
- **Grouping is one rule.** `AccountGrouping` lists companies by name in Finder's order; inside
  each, logins in the order every list already reads (`AccountGrouping.ordered`, which
  `AccountUsageFleetView.stablyOrdered` now calls), providers mixed; logins in no company last,
  in one section without a company; empty sections left out. Switched off, it is one section in
  today's order. Membership comes from the companies, not from the stamp on a login.
- **Suggestions.** `CompanySuggestions` proposes a company for each family of two or more logins
  in no company, by the leading word of the printed name (the handle only when the name gives
  none), runtime and maker words dropped, an address read by its domain and an address at a
  public mailbox read as nobody's company.

The scaling contract is small and fixed: at most 32 logins and 32 companies, grouped in
O(logins) and resolved in O(projects) over values in memory when a list is built or a draft
resolves, never on layout, scrolling or a usage tick.

### Settings ▸ Companies and the project's Company menu

The page (`CompaniesPreferencesViewController`, in the Agents group right after Agents &
Accounts) keeps its decisions in `CompaniesPageModel` and its layout in
`CompaniesSettingsStructure`, so the controller adds no constraint of its own.

- **Off, the page is its switch.** *Group accounts by company* is the page's one standing row;
  the catalogue surfaces it unpersisted (`companies.groupAccounts`) so Settings search and the
  palette find it, while the value stays `CompanySettings`' in `PreferenceStore`. Off, nothing
  below it is read or built, the **New Company** header action hides, and the companies are kept.
- **A card per company, by name.** Its header is the name, edited where it stands — a
  `ThemedTextField` in its `.onInteraction` presentation placed by its ink, so at rest it is text
  on the card's label column — a count line ("4 accounts and 15 projects", list-formatted, never
  "·"), the In order / Most room control and wording of the Default Accounts editor, and `⋯` with
  Rename and Delete Company. Return keeps a good name and Escape puts the old one back; an empty
  name or another company's (case, accents and width aside, `CompanyStore.nameProblem`, which
  `create` and `rename` now enforce) is refused with a line under the field, never an alert.
  Leaving the field any other way keeps a good name and quietly restores a refused one.
- **A company's logins are the fleet's rows**, built as the Default Accounts editor builds its
  table, in the company's order, with Move up, Move down and Remove on hover and keyboard focus
  (Remove alone for Most room). The columns are measured over every login on the page, members
  as if marked, so bars stand in one place from card to card; the page refits the count of
  window columns to its width after layout and rebuilds only when that count changes. **Next
  chat** marks, for each agent with two or more logins in the company, what
  `ProjectAccountOrder.resolve` picks over that agent's members with the company's pick, the
  rule a project's list is read by.
- **The two switches only store in this step.** *Switch account when usage runs out* (on for a
  new company) and *Start new work on another agent* (off) are written to the company; their
  "?" says what they will do.
- **Projects come from one resolution per build.** `ProjectCompanyResolution.resolveAll`
  indexes each checkout's own answer by repository identity and gives every project exactly what
  `resolve` gives it alone (asserted over a fixture of every source), in one pass rather than
  quadratically. A chosen project is a solid token whose menu offers *Remove from Sonda* (back to
  automatic); an inherited one is a dashed token whose tooltip says what it follows.
  `ThemedTokenFlowView` keeps them to two lines and folds the rest behind **+N**, measuring from
  titles and building only the tokens it shows. **Add Project…** lists every other project and
  makes the choice explicit.
- **Suggestions are offers.** Each `CompanySuggestion` stands on a `SettingsProposalCard` (a
  dashed outline on no fill), its logins in a list-formatted sentence; **Create** makes it in
  place (`CompanyEditing.adopt`), or adds the logins to the company of the same family, since a
  second company of that name would be refused.
- **Other Accounts** are the enabled logins in no company, as fleet rows whose control is an
  **Add to** pull-down: each company, then *New Company with This Account*.
- **New Company** makes a company under the first free localized name ("New Company", "New
  Company 2", …, `CompanyEditing.defaultName`), scrolls to it and opens its name for typing.
- **Deleting asks nothing** and is one operation outside the view, `CompanyEditing.delete`:
  every project whose own choice named the company returns to automatic first, then the company
  goes and its logins return to Other Accounts.
- **Rebuilds** come from `CompaniesDidChange`, `AccountPreferencesDidChange`, the theme,
  `AccountUsageDidChange` for a login on the page, and `ProjectsDidChange` only when a project
  fact the page reads (name, choice, list, repository, folder) changed; a session's title or
  activity rebuilds nothing. A rebuild waits while a name is being edited. Readings are asked for
  as the page appears, forced and still paced; nothing polls. The page is a retained stack
  rebuilt whole: at most 32 logins and their companies, a small fixed form.

The project row's menu swaps **Default Accounts…** for **Company ▸** while companies are on
(`ProjectCompanyMenu`), and is exactly as before while they are off:

- **Automatic** names what the project follows as the row's quiet `titleDetail` (one fact per
  label) and where it comes from as its help; then each company by name; **No Company**, checked
  for an explicit none and for a choice naming a company deleted since, which resolves to none;
  **Custom List…**, the Default Accounts editor, checked while the project has its own list
  because that list overrides the company for new chats, and carrying `project.defaultAccounts`
  so the command's shortcut shows; and **Edit Companies…**, which opens this page through the
  same `showSettingsPage` route its palette destination takes.
- **A choice the project would follow anyway is stored as nothing** (`storedChoice`), as the
  curfew and limit recovery writers store nothing they would inherit, so a worktree keeps
  following its repository as that changes.
- **No new command.** The page is a palette destination like every Settings page
  ([`control-plane.md`](control-plane.md#settings-are-destinations-not-commands)), the company
  choices are a submenu like the project's curfew and limit recovery, and `project.defaultAccounts`
  still opens the editor.

### New work starts on a company login with room

The draft's D4, D5 and D12. Every rule here reads a company only while companies are on;
switched off, each answer is the one it was before companies existed.

- **A company is the project's default accounts when the project has none.**
  `ProjectDefaultAccounts.list` answers the project's own list first and, only when it has
  none, the members and pick of the company `ProjectCompanyResolution` gives the project, as a
  `Listing` whose `source` (`ProjectAccountListSource`) says which. What the seam returns carries
  it (`ProjectAccountOrder.Resolution.source`, `Substitution.source`), so the composer's
  tooltip and the receipt say "Sonda's accounts" rather than "this project's default accounts",
  and the journal records `list: company`. The composer, automations (`TriggerLaunchLogin`), the
  iPhone's start (`RemoteProjectDefaultLaunch`) and a subagent's default on another runtime all
  read it through that seam, so a company list counts wherever a project's list did for new
  work. A refused conversation is the exception: the stand-in never moves one (below).
- **A company does not choose the runtime** (D12). A project's own mixed list still chooses it
  by its order. A company's logins keep the runtime the app's rule chose
  (`ProjectDefaultAccounts.draftResolution` over
  `ProjectAccountOrder.resolve(_:runtime:mayChangeRuntime:pick:at:)`): only that runtime's
  company logins are read, and with *Start new work on another agent* (`startsOtherAgent`) the
  draft moves to another runtime's company login only once every available login of the default
  runtime is proven spent. Unknown keeps its place, so an unread login never hands the work to
  another agent; when the other runtime is spent too, the draft stays on the default runtime's
  login that is back first, and `skipped` names the spent logins it moved away from. A company
  with no login of the default runtime leaves the draft to the app's rule. A runtime picked in
  the draft is never changed, and a send never changes runtime.
- **The app rule's login never starts spent while its company has room.** A project with no
  list and no company still opens on the app rule's login. When that login is in a company that
  switches accounts and is proven spent for the draft's model, while another login of the same
  company and runtime is usable or unread, the draft opens on the company's pick instead
  (`ProjectDefaultAccounts.companySubstitution`, identity source `.companyDefault`), carrying the
  model, effort and speed the way a send's substitution does. Never another company, never
  another runtime, and never on a login that is merely unread. The send may move it again inside
  the company on whatever readings have arrived (`warmCompanyReadings`); only these drafts move
  that way, so an app-rule draft that opened on a login with room is never moved at its send. A
  start the company chose does not write `defaultAgentKind`, and it leaves the receipt a
  send-time move leaves, naming both logins ("Started on Sonda02 · Sonda01 is out until 18:40.
  It is next in Sonda's accounts."), whether or not the send moved it again.
- **Subagents start inside the parent's company** (D5). With the parent's login in a company
  that switches accounts and a plan that names no login, a child on the parent's runtime starts
  on the company's pick of that runtime, metered on the child's model, with no card; a child on
  another runtime starts on the company's login of it, behind the card as before; `best` ranks
  only the company's logins. With `startsOtherAgent` on, a child that named no runtime moves to
  another runtime's company login once every login of its own is proven spent. The consent rule
  and its refusals are [`control-plane.md`](control-plane.md#account-choice-requires-owner-approval)'s.
- **Automations name their runtime.** Every `TriggerRevision` carries an explicit `agentKind`,
  so D12 never applies to a run; a spent run moves only within its runtime, now through the
  company's logins when the project lists none ([`triggers.md`](triggers.md#the-login-a-run-starts-on)).

### A refused chat stays inside its login's company

The draft's D6, D7, D8 and D10. When a chat's login runs out, the company holding **that login**
(never the project's company) is a scope of its own between the checkout and Settings, and every
automatic destination is that company's logins of the chat's runtime: the policy's move, the
wait for the first login back when all of them are out, the ribbon's one-press offer and the
Keep Running guide. `LimitRecoveryBoundary` is the one owner of that rule. A company whose
*Switch account when usage runs out* is off answers nothing, but still keeps its chats among its
own logins. An automation chooses **Follow Company** or **Stop** for its runs. The rules, the
receipts and what is left for later steps are
[`limit-recovery.md`](limit-recovery.md#inside-a-company)'s, and the automation half is
[`triggers.md`](triggers.md#when-the-limit-is-reached)'s.

## Project default accounts

A project may carry an ordered list of logins, `Project.defaultAccounts: [AccountID]?` — nil,
never empty, means no list. A new chat there starts on the first listed login that is not out of
usage — or, when the project reads its list as a pool (`Project.defaultAccountsPick == .mostRoom`),
on the listed login with the most room. The list is provider-qualified and may cross runtimes
("Claude work, then Claude spare, then Codex"), so on a fresh draft it chooses the runtime as well
as the login. It is edited from
the project row's **Default Accounts…** (also the `project.defaultAccounts` command) on the Mac and
from the project heading's menu on the iPhone, through the owner-only
`POST api/project/default-accounts`. The list is stored once, in the project's JSON payload, so it
needs no schema migration; an older build that rewrites the row drops it, the same exposure as
`curfewRule` and `limitRecoveryPolicy`.

**The list is the consent.** A login not on it is never chosen for that project on the user's
behalf — not when a draft opens, not at the send, not by limit recovery — though the user can still
pick any login for one chat. A project without a list behaves exactly as before, except that with
companies on its company's logins stand in for the list, read by the company's pick and never
choosing the runtime ([Companies](#new-work-starts-on-a-company-login-with-room)). The project's
own list always wins.

### What "out of usage" means

`ProjectAccountOrder` is the pure rule and `ProjectDefaultAccounts` gathers its live inputs. Each
listed login is `usable`, `unverified`, `spent(until:cause:)` or `unavailable`:

- **Spent** — an unexpired window metering the chat's model is at or over
  `ProjectAccountDefaults.spentFraction` (0.92, the critical line) of its **effective** bound,
  so the user's own lines count, or a hold-tier rule reports `.overLine`.
- **A stale reading proves exhaustion, never headroom.** Usage only grows inside a window, so a
  stale 95% is still spent, while a stale 40% is only `unverified`.
- **Unknown keeps its place.** No reading, a failed one, an expired window or a `.cannotSee`
  hold is `unverified`, which is pickable. This is deliberately the opposite of
  `LimitEscapeRanking`: a new chat moves no transcript and is on screen before it is sent, and
  nothing polls a login that is not on screen, so failing closed would skip the user's first
  choice most of the time. Unknown is never *shown* as room.

The pick is the first `usable` or `unverified` entry in list order. If every available entry is
spent, the one whose window resets soonest wins, ties to list order. Provider refusals are not an
input: `UsageLimitStop.resetHint` is text only and cannot say when a refusal ends.

A login switched off, or [removed from Threading](#removing-a-login-from-threading), keeps its
place in the list as `unavailable(.disabled)` / `unavailable(.removed)` and is never chosen, so
switching it back on or putting it back restores the list exactly; the editor says which.

### In order, or most room

`ProjectAccountPick` is the project's answer to what the list is *for*. **In order** — nil in the
stored payload, the only answer before the choice existed — spends one login before touching the
next. **Most room** reads the list as a pool and spreads new chats across it, for someone who
listed four equal logins rather than a first choice and its spares.

- **Most room is the pace deficit, the measure limit recovery already ranks a move by.** Each
  `usable` login's room is the deficit of its tightest window metering the chat's model —
  `bound × elapsedFraction − usedFraction` against the effective bound
  (`AccountUsage.Window.paceDeficit`, shared with `LimitEscapeRanking`) — so a login whose window
  is about to reset with budget left ranks ahead of an emptier one that has hours to go: the first
  budget expires unused, the second does not. The user's own lines count. Ties go to the list.
- **Only known room is ranked.** An `unverified` login has no room to compare — a stale reading's
  room is exactly what it cannot prove — so the pool takes the roomiest `usable` login, then the
  first `unverified` one in list order, then, as in order, whichever spent login returns soonest.
  This keeps "unknown keeps its place" without letting unknown outrank a measured login.
- **The pick changes where, never when.** The draft still resolves once; the send still moves only
  off a login proven spent; only the destination changes — the next in order, or the roomiest
  same-runtime login (`ProjectAccountOrder.substitute(…pick:)`). The receipt says which reason
  chose it ("It has the most room of this project's default accounts."), and the composer's
  tooltip adds a line when a pool chose on its numbers.
- **The editor keeps the order and hides it.** Switching to most room keeps the stored list, so
  switching back restores the order; a pool's rows carry only Remove, and the order they were
  added in still ranks the unknown and breaks ties. The editor marks the login a fresh draft would
  start on with the word **Next chat**, in both modes, because in a pool nothing else says it.
- **The phone predicts the same pool** from the capacity feed's windows (`windowDuration`,
  `resetsAt`, `fraction`) against the provider's line, as it already predicts the order; the Mac
  decides at the send with the owner's limits.

### The editor is the fleet's table

The Mac editor (`ProjectDefaultAccountsViewController`) is one table made of the All Accounts
fleet's rows (`AccountUsageFleetRowView`), so a login reads the same in both places: its mark and
name, a cell under each window column, a spent window's wait and the moment it is back, an out
login's name in the quietest ink. One line of headings (`AccountUsageFleetHeaderView`) stands over
both groups, and the columns (`AccountUsageFleetColumns`) are measured over every login shown, so
a listed login's bars stand under an other login's. The popover is as wide as those columns
within the fleet popover's bounds (past them, `fit` counts the windows that do not fit in each
row's note), and past the fleet popover's height the rows scroll under the headings.

- **What the editor adds goes through the fleet's item, not a second row class.**
  `AccountUsageFleetItem.marker` (`.nextChat`) prints **Next chat** in the positive status ink
  where the fleet prints "Current", and `AccountUsageFleetColumns.widen` measures it with the name
  so an ordinary name keeps its letters. `unavailableReason` prints the `stateLine` words
  (*Switched off*, *Removed from Threading*, *Login not found*) where the cells would be, and the
  row recedes as an out one does. A login not read yet says *Fetching usage…*, as in the fleet.
- **The controls are the row's, shown on hover and keyboard focus.**
  `AccountUsageFleetRowView(controls:)` stands Move up, Move down and Remove (Remove alone in a
  pool, Add for the other logins) in a trailing column `AccountUsageFleetColumns.controls` wide,
  reserved for three in both modes, so every row's controls end on one line and switching to most
  room does not narrow the popover under the pointer. A pass-through `HoverTrackingView` under the
  row and each control's `onKeyboardFocusChange` change only their alpha: they never leave the key
  loop or the accessibility tree, and hovering builds nothing. The sensor re-reads the pointer
  when the row is built under it (`rederivesHoverFromPointer`), because a press of Move down
  rebuilds the rows and the next press is aimed at the same spot; a rebuild also puts the
  keyboard back on the login it was moving.
- **No numbers and no heading over the list.** The list's order is the order and the segmented
  control above it already says how it is read; the "?" that explained most room sits beside the
  caption that says it. **Other accounts** follow a divider with its own "?", in
  `AccountUsageFleetView.stablyOrdered`'s order: the name each row prints, Finder's way, Claude and
  Codex together.
- **Readings are the usage service's.** The editor asks for a forced (still paced) refresh of
  every enabled login it shows as it opens, as the fleet popover does, and rebuilds on
  `AccountUsageDidChange` for those logins only. It never polls. Its rows are a retained stack
  (`AccountUsageFleetTableStructure`, which also owns the divider and the empty-list line),
  rebuilt whole on a change: at most 32 listed logins and the other enabled ones.

### Two moments, and why the draft never switches

The draft resolves the list once, when it opens, and asks for forced (still paced) refreshes of
every listed login. It does **not** switch its login while open — the rule above that readings do
not silently change an unfinished draft. The usage line's tooltip explains that opening decision
rather than resolving again on each reading, so it never names a login the chip does not show and
a usage tick costs no company resolution. The send resolves again on whatever has arrived. When
the draft's login came from the list (`IdentitySource.projectDefault`) and is now proven spent, the
send moves to another pickable listed login **of the same runtime** — the next in order, or the
roomiest in a pool; a different runtime would strand the draft's model, effort, permission mode and
surface. Model, effort and speed travel where the new login offers them
(`ProjectDefaultAccounts.carriedRunChoice`). A receipt names both logins and an `EventLog` record
keeps it. An explicit pick, an adopted scheduled start and any start
without a list are never moved. A start the list chose does not write `defaultAgentKind`, which
would otherwise turn every other project's composer to that runtime. A company standing in for
the list keeps the same two moments, and so does the app rule's login that its company moved
when the draft opened (`IdentitySource.companyDefault`).

The iPhone draft predicts the same pick from the catalogue's `defaultAccounts` and the capacity
feed, sends `accountSelection: project-default`, and the Mac makes the same send-time decision
with its newer readings and the user's own limits (`RemoteProjectDefaultLaunch`), returning
`accountSubstitution` so the phone can word the receipt. `RemoteProjectDefaultAccounts` holds the
shared numbers and a test pins the Mac's to them.

Limit recovery follows the same order: see
[`limit-recovery.md`](limit-recovery.md#project-default-accounts).

The scaling contract is small and fixed: at most 32 entries (discovery's admission cap), resolved
in O(entries) over in-memory values when a draft opens or sends, never on layout or usage ticks.

## Account appearance resolution

`AccountAppearance`, `AccountAppearanceSurface` and `AccountAppearancePreferences` are persisted,
Foundation-only values owned by `ThreadingDomain`. `ThreadingRemoteKit` exposes public aliases for
source compatibility with existing Mac/iPhone clients. Local account preference storage imports
Domain directly: encoding a badge choice must not require the remote kit's certificate-pinning
and TLS adapters. Moving the types preserves their Codable keys, optional-field inheritance,
explicit false values, normalization, and stable surface identifiers.

`AccountPresentation` is the host's presentation value for sidebar, chooser, details, usage
and notification surfaces. Resolution overlays shared defaults, the shared surface override,
the account's shared override, then its surface override. Optional booleans distinguish inherit
from false; the color sentinel `automatic` restores derived color without inheriting a parent's
explicit hex value. Routing handles, credentials, provider plans, quota readings and enablement
remain host-owned facts.

Discovery resolves automatic names against every sibling, including disabled logins, once for
the returned roster. `AgentAccount.discoveredName` retains the pre-resolution name so clearing
a user override can recover it. `AccountPresentationLabels` publishes value-only labels for
summary and usage projections that cannot perform discovery in a hot callback. Full names
remain available independently of a hidden or shortened visible label.

Preferences remain in the recoverable account preference envelope: optional `appearance` adds
short name, shared style and five surface overrides; the reserved `_appearanceDefaults` entry
owns global defaults. Old name and emoji choices continue to work. Restoring appearance clears
only presentation fields. The Settings editor is deliberately host-only: it owns persistence,
image admission, preview, accessibility and dismissal. Existing public account icon replacement
remains available, with explicit user badge choices taking precedence.

Mac renderers and the remote bridge consume the same resolved values. The account catalogue
sends per-surface presentation DTOs and deduplicated images; session rows send image identifiers.
All additions are optional for old payload compatibility. Usage series carry stable account IDs,
so hiding or shortening two labels does not merge their history.

### Appearance scaling gate

Expected roster: 1–8 accounts; stress roster: 256. The editor is created only on opening and
contains a fixed number of controls and six identity previews in a two-column grid.
Five previews resolve their own surface; the iPhone preview follows the editor's selected surface.
Notifications preview the account label without a customizable icon; details and usage include
the real cached email when their visibility rules permit it. Global edits fetch one account snapshot
and restamp visible Settings rows without rebuilding the popover anchor. Default session badges
remain a preference-only early exit before account discovery.

Image admission uses one utility worker, bounded 4 MiB input, 64-pixel normalization and 32 KiB
PNG output. Each client keeps at most 64 decoded images and 64 pending image loads. The remote
catalogue deduplicates image IDs and caps aggregate image data at 2 MiB. Draw callbacks consume
memory; image arrival posts an appearance refresh. Missing files fall back to the initial.

The warm resolver fixture (`AccountAppearanceTests/testWarmResolutionAtExpectedAndStressRosterSizes`,
Debug, 2026-09-07) measured ten complete passes at 2.18 ms for 8 accounts and 21.83 ms for
256 accounts: approximately 0.22 ms and 2.18 ms per roster respectively. This measures cached
value resolution, not cold credential discovery, network avatar lookup or end-to-end popover
latency. The editor's render contract fixes its width and height and scrolls to the lower controls;
account Settings and fleet retain their existing viewport virtualization tests.
