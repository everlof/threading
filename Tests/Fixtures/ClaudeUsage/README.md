# Claude reset response fixtures

These fixtures preserve independently published OAuth usage response shapes; they are not
captures from the developer's account. Grant identity and display label are synthetic, and
the ordinary usage windows are minimal context for testing that a rejected reset query leaves
usage intact.

- `eligible-reset.json`: the observed 2026-10-04 Max grant in
  [teamclaude PR 506](https://github.com/KarpelesLab/teamclaude/pull/506).
  Read at 2026-10-04 00:00 UTC, it holds one full reset until 2026-10-22 16:00 UTC.
- `rejected-surface.json`: the client rejection documented in that report and
  [CodexBar issue 3895](https://github.com/steipete/CodexBar/issues/3895).
  The same account can own resets while a `claude-code/<version>` client sees this block.
  Its count is unknown, never zero.

The installed Claude Code 2.1.312 HTTP user-agent factory independently confirms
`claude-cli/2.1.312 (external, cli)`. Its display/version identity uses `claude-code`, which
must not be substituted into the HTTP request. Request-header tests exercise the builder
used by the real fetch, not just the version constant.

When updating the integration, follow
[the maintenance checklist](../../../docs/architecture/accounts.md#claude-reset-contract-maintenance).
Never replace a fixture's expected count just to accommodate a changed decoder. Compare a fresh
read with Claude's own display first; keep tokens, account IDs and original grant IDs out of fixtures.
