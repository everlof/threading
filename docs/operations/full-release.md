# Release runbook

Use only the scope the user authorized. Wait for named work and other writers to finish.
Review `git status --short` on master. Never push recursively. Test, commit and explicitly
publish any changed submodule in its owning fork before staging the gitlink here.
If Claude usage auth, headers, endpoint or reset decoding changed, follow the
[reset checklist](../architecture/accounts.md#claude-reset-contract-maintenance)
and record the live comparison separately.

Check `gh release list --repo everlof/threading --json tagName --jq '.[].tagName'`.
Choose an unused Mac tag and add user-facing `## [X.Y.Z]` notes to `CHANGELOG.md`.
Keep the Mac awake and unlocked. For both apps, have Docker running and 30 GiB free.
Inspect `bundle exec fastlane ios screenshots` and update stale slides before validation.
iOS versions are independent.

| Scope | Command |
|---|---|
| Mac only, clean checkout | `scripts/publish_local_release.sh --compact vX.Y.Z` (or `beta-vX.Y.Z`) |
| Verify both, no commit or publication | `python3 scripts/release_all.py vX.Y.Z --compact --verify-only` |
| Mac and TestFlight, clean checkout | `python3 scripts/release_all.py vX.Y.Z --compact` |

For both apps, add `--commit-all` only to commit all nonignored changes after tests.
Add `--submit-review` only for authorized App Review submission. Use
`--omit-ui-reason "<user's request>"` only if the user explicitly declines UI automation.
Report the omission. Never skip a failed gate or weaken a baseline to pass.

Wait for exit in one long tool call where possible. After reconnecting to a two-app run,
use `python3 scripts/release_all.py vX.Y.Z --compact --status`. Leave successful logs
on disk. On failure, use the reported test, source location or log line to investigate.
Keep credentials and raw logs out of chat. Fix the cause and rerun the same command.
See [driver details](../architecture/releasing.md#full-release-driver) for recovery.

Report the commit, Mac release URL, applicable iOS version/build and confirmed Apple state,
plus any skipped UI or device verification. Waiting for Review means submitted.
Apple decides approval later and release stays manual.
