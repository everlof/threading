# Managed agent clients

Threading owns the local client version and executable path for Claude Code, Codex, Grok,
OpenCode, Cursor and Antigravity. Provider accounts, configuration and conversations keep their existing
locations. This is a local macOS installation boundary; remote hosts retain their own clients.

## Why selection belongs to the app

A support report showed Claude exiting 127 immediately without captured output. The old path
could establish that a file was executable but still launched the bare command through the
user's login shell. A failed shell, interpreter, profile or different PATH could therefore
prevent startup before the provider printed anything. The report alone does not identify which
of those failed.

`AgentLocalLaunch` is configured by the application composition root before restoring sessions.
`ManagedAgentRuntimeStore` resolves the actual executable word in `ShellCommand`, including
account-routing `env` prefixes. It never searches a prompt or reparses shell source. Local
terminal, stream, research, export, archive and discovery commands use the same resolver, as do
account setup and version probes. Remote command builders do not use this store.

The resolved command runs through `/bin/sh -c`, with an absolute executable and quoted words,
without loading a shell profile. A bounded login-shell probe separately supplies the project's
PATH. Its last successful bounded value is retained for immediate launches after app restart.
If a probe fails, that value remains available; without one, the inherited or system PATH is
used. None of these values can change which client launches. Codex's packaged `codex-path` directory is also supplied for its ripgrep helper.
An absent or invalid receipt resolves to a missing private path, never an ambient command.
Restored and scheduled chats also refuse an unconfigured client before spawning and carry the
selected path in an actionable installation failure, even when the composer was bypassed.

## Publisher artifacts and activation

`ManagedAgentCatalog` embeds a tested Apple Silicon artifact URL, digest, version and executable for
every provider. It is the recovery baseline. Codex and Claude can advance independently through the
signed supported-client catalog described below. The pinned Cursor runtime requires macOS 13.5; the other clients require
macOS 13.0 (Antigravity's binary itself declares 12.0). Unsupported systems are refused before downloading. Four are official native npm artifacts; npm itself is never run. Cursor's
archive includes its Node runtime. Antigravity's holds a native Google-signed (Developer ID,
notarized) binary and no Node runtime: a single bare executable named `antigravity` (the launch
word stays `agy`) with no top-level folder, so its release declares `archiveStripComponents = 0`;
every other provider's archive strips one leading component, which here would discard the
executable. Google's release manifest publishes that archive's SHA-512 as hex; the catalog
restates it in the npm `sha512-<base64>` form the installer verifies. Grok's native executable is Brotli compressed; a separately
pinned Node distribution is downloaded into staging solely to decompress it. Only `bin/node`
is extracted, and staging is removed afterwards. No global package prefix or shell profile is
changed.

Relevant publisher documentation:

- [Claude setup](https://code.claude.com/docs/en/setup)
- [Codex CLI](https://developers.openai.com/codex/cli/)
- [Grok CLI package](https://www.npmjs.com/package/@xai-official/grok)
- [OpenCode CLI environment](https://opencode.ai/docs/cli/#environment-variables)
- [Cursor CLI installation](https://cursor.com/docs/cli/installation)
- [Antigravity CLI installation](https://antigravity.google/docs/install/?tab=cli)

First installation is explicit and on demand. Supported managed Codex and Claude updates can also
install automatically. One installation or rollback runs per store at a time.
The worker streams the download, checks the pinned digest, validates archive paths, entry kinds
and expanded size before extracting, and runs the executable's version command in a scratch
home with a system-only PATH. Symlinks, hard links and special files are refused.

After verification, the payload moves to a fresh UUID directory beneath
`~/Library/Application Support/Threading/AgentTools/<provider>/`. Its
`.threading-installation.json` identifies the release. `active.json` is written atomically and
names both the active and previous generation. The receipt is the commit point. Cancellation,
download errors, integrity failures and unsuccessful verification leave the old selection intact.
A verified reinstall can replace an invalid receipt. An interrupted activation can leave an
unselected generation, never a partly selected payload.

Running processes retain their original generation. Installation never overwrites or removes an
existing generation, including ones a detached PTY host could still be using. Rollback verifies
the previous executable before atomically swapping the two receipt entries. The inventory is
capped at eight generations per provider; the installer refuses before adding a ninth. Settings'
Show Installation Folder exposes retained generations for deliberate removal after their agents
have stopped. Account data is outside this tree.

## Selection, updates and presentation

Settings ▸ General ▸ Agent tools exposes all six providers, their selected version, install or
reinstall, previous-version restore, and an explicit external-executable picker. An external
choice is verified before its absolute path is saved in `PreferenceStore`; it does not rewrite
the managed receipt. Use Managed Installation switches back to a retained managed generation.

Managed Codex and Claude checks read `managed-agents.json` from the dedicated `agent-clients`
GitHub prerelease. `ManagedAgentReleaseResolver` verifies the Ed25519 envelope with the same
`SUPublicEDKey` used for app/plugin releases before interpreting its payload. The payload has an
expiry (at most 90 days), up to 32 unique compatibility tracks, and at most six unique provider
entries per track. Only the compiled `compatibilityVersion` is eligible. Each entry selects an
exact stable version and SHA-512 digest; executable paths stay compiled, and archive URLs must
exactly match that provider's native Apple Silicon npm package. An upstream `latest` tag is not
approval. Raising a supported version requires publishing a new signed catalog, not an app build.
A missing feed or absent compatible track uses the embedded pins. Invalid, expired or unreachable
feeds surface a failed check and never authorize a new download. Lowering a published supported
version stops offering the withdrawn update; it does not automatically downgrade running users.

The daily coordinator automatically installs eligible managed Codex/Claude updates when both
background checks and **Update supported agents automatically** are enabled (both default on).
Other clients keep their existing manual update flow. Missing clients are never installed by a
background check, and externally selected clients are never changed. An external selection made
during a download also wins over automatic activation. Offers carry the verified release metadata
through to the install sheet so a subsequent catalog publication cannot change an accepted target.
The ordinary settings check only presents results; it never installs.

Automatic installation uses the same serialized staging transaction as manual installation. A
failure leaves the previous selection intact and the offer available for retry. Running processes
keep their generations. **Restore & Report…**, in Agent tools' Options and a matching managed
launch-failure surface, restores the embedded tested version and then opens an editable report.
It reuses the previous generation when that is the tested pin, otherwise downloads the pin again.
It neither submits the report nor retries the failed conversation automatically. Restoration
records the rejected version in preferences; future automatic sweeps suppress exactly that version,
including after an app restart. A newer supported version remains eligible. Manual installation
remains possible. The existing eight-generation limit also bounds automatic updates; it still
requires deliberate cleanup because detached processes may own old generations.

The other managed providers continue comparing against their bundled pins. Claude, Grok and OpenCode receive
their documented update-disable environment, and Antigravity receives its documented
`AGY_CLI_DISABLE_AUTO_UPDATE=true` so its background self-updater cannot replace the binary inside
a managed generation; Cursor receives `--disable-auto-update` before its
subcommand; Codex launch commands already disable startup update checks. External selections
keep the existing publisher update path. The terminal update planner refuses managed selections,
so an outdated or mixed notice cannot run a vendor self-updater against a private generation.

The install sheet is shared by onboarding, missing-client recovery and settings. Opening it may
read the small signed catalog, but downloads no executable. Discovery must succeed before Install
is enabled; a failed discovery retries discovery rather than installing a stale fallback. Install
starts the worker; Cancel cancels discovery or staging. The host owns artifact
trust, executable selection, account separation, activation and recovery. This is deliberately
host-only UI, with themed controls and a design-layer wrapper around the system file picker.

## Bounds and verification

The inventory is fixed at six providers. Downloads are capped at 512 MiB, archive listings at
2 MiB and 8,192 entries, expanded packages at 2 GiB, and receipts at 32 KiB. Version verification
has a 20-second deadline and a 16 KiB output cap. File, archive, hashing, network and process work
run on workers. Launch planning reads only cached receipts and selection preferences. Receipt
reload and activation serialize disk access so an older refresh cannot overwrite a new selection.

`ManagedAgentRuntimeTests` covers quoted path selection, absence without PATH fallback, real
child launch, verification failures, cancellation, receipt refusal, reinstall and rollback.
`AgentCLISettingsTests` captures the shipping settings shell and attached installer.
`ManagedAgentJourneyUITests` drives rollback through the real settings menu, relaunches the app
to prove persistence, and opens and cancels a reinstall without changing the selected generation.

Opt in to real publisher download, extraction and launch verification with:

```bash
THREADING_MANAGED_AGENT_LIVE_TESTS=1 scripts/test.sh fast \
  -only-testing:ThreadingTests/ManagedAgentRuntimeTests/testAllPinnedPublisherArtifactsInstallAndLaunchWithoutGlobalRuntime
```

This uses a disposable installation root and no account credentials. A catalog pin change also
requires an authentication-free native-protocol initialization check where supported, plus the
provider's existing adapter tests. Version output alone does not prove conversation compatibility.

## Publishing supported versions

`scripts/agent_client_catalog.py prepare --output .build/agent-candidate.json` reads the publishers'
current stable metadata and writes an unsigned candidate. Use `--claude VERSION --codex VERSION`
to approve specific versions, and `--base existing-payload.json` to preserve older compatibility
tracks. Review the candidate before publishing. The default expiry is 30 days; refresh it before
expiry even when no version changes.

`python3 scripts/agent_client_catalog.py publish --payload .build/agent-candidate.json --app
/path/to/Threading.app --sparkle-bin /path/to/Sparkle/bin` runs the production installer on both
candidate artifacts in a disposable root, verifies authentication-free native initialization,
and runs the existing transport/lifecycle/terminal adapter tests. Only a passing run can reach
signing with the existing `mjukis-threading` Sparkle account and upload. The app supplies the
expected public key; the signer verifies its signature against it. No shell installer or global
npm installation is used. Prepare and test do not touch anyone's real installed clients.

Provision the dedicated `agent-clients` GitHub release once with:

```bash
gh release create agent-clients --repo everlof/threading --target master --prerelease --latest=false --title "Supported agent clients" --notes "Signed client compatibility catalog, independent of app releases."
```

The publisher refuses a draft or stable release and never moves existing source refs.
It uploads one envelope atomically as `managed-agents.json`, independently of the appcast. This
workflow does not automatically approve every upstream release. Candidate detection, tested
approval, and client auto-installation are separate operations.

`ManagedAgentReleaseResolverTests` covers signature/expiry/identity/compatibility refusal;
`ManagedAgentAutomaticUpdatesTests` covers successful activation, retained previous generations,
failed installs, external-choice races, and persistent rejected-version suppression. The scaling
contract remains fixed: six provider rows, two signed-feed reads of at most 64 KiB per sweep,
up to six entries in the selected track, one installer at a time. Network, signature decoding,
archive work and executable probes stay off the main actor.
