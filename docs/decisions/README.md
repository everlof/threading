# Decision records

A decision record is what a feature draft becomes once the answer is *no*, *not yet*, or *only
this much*. [`docs/feature-drafts/`](../feature-drafts/README.md) holds proposals somebody intends
to build; this directory holds ideas that were investigated to the point of a **recommendation**,
including the ones being turned down.

Both directions are worth writing. An idea rejected without a record comes back every six months
and is re-investigated from zero; an idea deferred without a stated trigger is never picked up
again even when the thing that was missing arrives.

A record here:

- states the user problem in concrete cases, not as a feature name;
- says what Threading **already** does that overlaps, because most of these are 60% built;
- records what the prior art actually does, measured rather than assumed;
- specifies the domain/host contract precisely enough to implement without re-deriving it;
- names the security, privacy, destructive-action and scaling analysis;
- gives the smallest shippable slice, the explicit non-goals, and the tests;
- ends with a recommendation and **the evidence that should reopen it**.

Rule of thumb: if a later agent has to redo the investigation to act on the recommendation, the
record failed. If it can implement the approved slice straight from §4 and §7, it worked.

When an approved slice ships, move its durable decisions into the relevant
[`docs/architecture/`](../architecture/) file and leave a short pointer here — the same rule
`feature-drafts` follows. A record whose recommendation is *reject* stays as it is; that is the
artefact.

## Records

The first five came out of the third [t3code mining trip](../archive/research/T3CODE_FINDINGS.md)
and were deliberately kept apart. They are five independent product questions that happen to share
a competitor, not one "advanced workflow" system, and three of them turn out to be mostly answered
by machinery Threading already has. The sixth is unrelated to them: it is decision 2 of the
remote-access transport plan, written down because a rejected transport is exactly the kind of
idea that comes back every six months.

| Record | Recommendation |
|---|---|
| [Multiple simulators in the display pane](multiple-simulator-layouts.md) — adaptive rows, columns, grids and focus beside one conversation | **Implemented first slice**: one to four members, adaptive/manual layouts and exact agent targets; higher live capacity follows measurements |
| [Phone theme rendering](phone-theme-rendering.md) — carry fonts, glow, reviewed shaders, sounds and widget accent to paired devices | **Implement** bounded presentation with host-owned consent, lifecycle, rendering and transfer budgets |
| [Render-only Embedded Swift SDK](render-only-embedded-swift.md) — avoid Foundation's module cost for extensions that only publish a patch | **Prototype** a bounded protocol-only target; the 21 KB compile probe is not yet a compatible SDK |
| [Revert to this message](revert-to-message.md) — put the files back to where a turn started, and the separate question of rewinding the provider conversation | **Prototype** the workspace-only half; **reject** the conversation-revert claim |
| [Automatic settling](automatic-settling.md) — an inbox that files a finished chat away by itself | **No-go** on a new lifecycle state; **experiment** with a presentation-only Needs Attention view |
| [Editable file previews](editable-file-previews.md) — edit a file in Threading instead of leaving for an editor | **Reject** on the Mac; **wait for demand** on a narrow remote-only slice |
| [Repository setup hooks](repository-setup-hooks.md) — a checked-in command that runs when Threading creates a worktree | **Reject** automatic execution; **prototype** an offer that still needs a press |
| [DOM source attribution](dom-source-attribution.md) — click an element in the browser, get `Component` and `file:line` | **Reject** a bundled framework provider; **wait for demand** on reading what a page already publishes |
| [A named Cloudflare Tunnel](named-cloudflare-tunnel.md) — a stable hostname for the owner's phone instead of a per-launch Quick Tunnel one | **Reject**: it buys address stability, which a sticky port already buys, by putting a third party that terminates TLS on the owner's daily route and asking every user for a domain |
| [A tunnel for the workroom participant portal](workroom-participant-tunnel.md) — let a domain expert reach the questions addressed to them | **Accept, narrowly**: one participant-only origin while a room is open to a named person, with the provider's access stated at every approval; the owner's routes never ride it |
| [Compressing the terminal mirror's wire](compressed-terminal-mirror.md) — deflate the mirror's binary frames for cellular joins | **Wait for demand**: bytes stopped being the scarce resource once the replay was bounded; reopen on a measured non-LAN join dominated by transfer |
| [Bundle-size levers](bundle-size-levers.md) — how small `Threading.app` can be on disk and as a download, and which levers are worth it | **Done**: ship `arm64` only and a release-time size ratchet (both in `releasing.md`); **reject** on-demand loose resources and further stripping; **wait for evidence** on `-Osize`; **reopened** 2026-10-17: on-demand first-party plugins, after a shared plugin runtime — the [bundle diet](../feature-drafts/bundle-diet.md); **done** 2026-10-18: the proxy helper's source moved to each release (−16.8 MB of download) |
| [Threading as an AirPlay receiver](airplay-receiver.md) — show a phone's screen without a cable and without an app on the phone | **Reject**: a reverse-engineered, GPL-only protocol Apple can break; the phone broadcasting through Threading Remote is planned instead (screen sharing, phase 5) |
| [Screen sharing as a companion of its own](screen-companion.md) — whether the screen system should live outside Threading, as a companion or a product under another name | **Package now**: its core becomes `ThreadingScreenKit` (decided 2026-11-24); **wait for demand** on a host of its own, and on the name and the product until it has had real use |
| [Appearance packs](appearance-packs.md) — one switch for an app theme and up to sixteen extensions, and a portable `.threadingpack` to share it | **Retired** 2026-10-05 after one day: an extension that ships a theme is the bundle and its decorations follow its own themes; reopen on repeated demand to combine independent extensions with an unrelated theme |

## Measurements these records rest on

Provider contracts were read from the installed runtimes on 2026-08-12 rather than from
documentation, because three of the five decisions turn on exactly what a provider will and will
not do:

| Fact | Source |
|---|---|
| Claude `rewind_conversation` / `rewind_files` control requests, their refusal vocabulary, and the file-history subsystem behind them | CLI 2.1.228 binary (`~/.local/share/claude/versions/2.1.228`) |
| Claude's "File has been modified since read" write precondition, and the `seed_read_state` control request that suppresses it | same |
| Codex `thread/rollback` marked deprecated, counted in turns, explicitly not reverting files | `codex app-server generate-json-schema`, codex-cli 0.147.0 |
| Codex `thread/fork` taking an inclusive `lastTurnId` | same |
| Codex's `fs/*` host-filesystem request family | same |
| t3code's setup-script runner, settling derivation, file-save coordinator and element picker | local clone at `edc503a7a`, which is **newer** than the `5719e8a` the findings document was written against |
| `react-grab@0.1.50` reading `__REACT_DEVTOOLS_GLOBAL_HOOK__`, fiber `_debugSource`/`_debugOwner`/`_debugStack`/`_debugInfo` and `sourceMappingURL` | npm tarball |

Where a record cites one of these it says so inline, so a later reader can tell a measurement from
an inference and re-run the measurement against a newer runtime.
