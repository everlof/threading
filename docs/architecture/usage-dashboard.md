# Usage dashboard

The Usage settings page joins two local, provider-neutral stories: transcript accounting answers
what was consumed and what it cost; observed limit history answers how quickly an account's real
provider windows are moving. Live capacity now leads both in one vertical reading order: current
account windows, observed history, then transcript consumption. Each layer keeps its own controls
and provenance. An estimated transcript cost must never become a provider limit, and an observed
limit percentage must never be presented as tokens.

## Independent implementation boundary

The supplied product screenshot was used as a visual hierarchy reference: a clear total and ranked
top-tool split beside a soft time series, followed by quieter supporting metrics and breakdown.
The MIT-licensed Claudex repository at `~/repo/claudex` was inspected to understand the useful
product semantics of retained observations, reset boundaries, weekly projection and expiring
banked resets. No source, prose, asset, expression, or file from either reference was copied,
translated, or adapted into Threading.

Every model, parser, storage format and AppKit view here was designed for Threading's existing
provider contracts, settings lifecycle and theme boundary. There is consequently no imported
third-party file in this change that needs an MIT notice or source header. If a future change does
copy MIT-licensed implementation text, its copyright and permission notice travels with that
copy; this note is not permission to blur that boundary later.

## Three layers, one page

`UsagePreferencesViewController` owns one retained `UsageDashboardView` followed by one
`AccountUsageFleetView` and coordinates the feeds. The dashboard has one host-owned section
switch: Consumption is the default analysis; Limit history is a separate on-demand state rather
than a second full-height chart stacked above it. Both columns stay retained, so switching keeps
their range, metric and limit selection without rebuilding chart trees. Current capacity remains
fully visible below the selected analysis without letting a variable account count push the
Consumption graph out of the first viewport:

- `TranscriptUsageService` scans on its utility queue, persists a rebuildable 90-day report, and
  posts `TranscriptUsageDidChange` when the completed report can replace the previous one.
- `UsageHistoryStore` keeps a small main-actor working set while `UsageLimitHistoryJournal` loads
  and appends the 180-day journal through its actor. Opening the page never parses the journal on
  the main actor.
- `AccountUsageService` remains the authority for live provider windows. The page asks discovery
  for accounts with that capability instead of switching on provider names. Claude and Codex have
  routable authoritative sources today; Grok and OpenCode stay visible in coverage rather than
  acquiring invented limit data. Antigravity is not wired yet: `agy usage --json` returns
  five-hour and weekly quota windows per model group, but the runtime claims no `.accounts`, so
  the service has no Antigravity account to read.

`AccountUsageFleetView` is shared with the toolbar's Option-click popover. It orders the logins
by the name each row prints and summarizes ready, constrained and unknown accounts plus the out
login that is back soonest. It deliberately never averages unlike provider windows: a five-hour
percentage and a weekly or model-scoped percentage do not form a capacity providers enforce.
Expired windows are absent. Each login is one `NSTableView` row of one height under at most six
window columns, so opening five or five hundred discovered accounts constructs only the
viewport. One fixed footer legend keys any user-authored limit markers visible across those rows;
it is not repeated per recycled row. Settings has one scroll owner: the fleet table contributes
its complete logical height while the enclosing page's clip remains the cell-materialization
viewport. It therefore neither clips a row nor puts a scroller inside the page's scroller. The
pinned toolbar popover instead gives the same table its own bounded viewport because there is no
parent scroller.

**The fleet is a table: one line per login, one column per window.** It has been drawn three
ways. The first drew every account the way the one-account popover does (a title and subtitle,
three lines per window, a freshness line, a keychain notice and a full-width Move to Account
button), so the 380-point popover held about two accounts. The second kept a compact card per
login with one line per window, which fitted eight logins with two windows each. Ten logins with
a five-hour, a weekly and a model's weekly window were twenty-four lines of it: the popover
scrolled again, three logins sat under its edge, and nearly everything printed was a repeat. The
window's name stood on each of the twenty-four lines, `Max · just now` under each of the ten
names, and every line stated its reset twice, as a wait and as a moment.

`AccountUsageFleetRowView` now gives a login one `Design.AccountUsageFleet.rowHeight` line: the
mark and the name, then one `UsageWindowGlanceCell` under each heading the login has a window
for. The headings (`AccountUsageFleetHeaderView`) name each window once. A fleet's height is its
login count, told to the table exactly, and eighteen logins fit the popover before it scrolls.
The question the surface exists for, which login has room for this window, is one run of the eye
down a column instead of a search through ten cards for the line with the right name.

**A row prints only what departs from the ordinary.** The plan, the email and where the reading
came from are the identity's tooltip. The reading's age is printed after the cells
(`freshnessNote`) only once it is old enough that the refresh evidently did not land
(`AccountUsageFleetDefaults.agedReadingInterval`, twice the refresh interval, since every login is
read again as the fleet opens), and a reading kept after a failed fetch says `stale`. A login
waiting on its keychain item therefore still shows that its snapshot is days old; the nine
beside it no longer each say `just now`. "Current" stands at the end of the identity column,
where another login offers the move to it, and the current login's row takes a quiet plate.

**Every window says when it resets** (`UsageWindowGlanceCell`): the moment follows the reading,
`62%  Thu 20:00`. Which login to spend next turns on when its window starts again as much as on
how full it is; a login at 84% whose week resets tonight is the one to use up. Resets of windows
with room were first one hover away, the deliberate cost of the table, since the wait and moment
of every window had been the card's two widest columns. In use, the room after each bar stood
empty on most rows while that question went unanswered, so the moment alone is printed; the wait
stays with the spent windows, where it is the reading.

**A spent window says how long until it is back instead of how full it is**
(`AccountUsageFleetRow`). A full bar beside `100%` states one fact twice, and loudest on the
logins that matter least right now; the one thing still worth a glance is the reset, so the cell
prints the wait in the critical ink where the bar and percentage were, before the moment every
cell ends on (`1d 23h  Tue 20:00`). A percentage and a wait end in one place down a column and
the moment after either starts in one place, so the resets read down the column like the bars.
Spent is the *printed* figure reaching 100%, so a row never draws a full bar beside a reset it
could have stated. A login spent on an *account-wide* window is out altogether until that window
resets, and every other window that resets by then is settled by it: how full they are cannot
matter before they are empty again. Such a row says one thing, in the column of the window that
holds it out, and its name takes the quietest ink so the logins that can take work read first. A
window spent for one model leaves the login usable and settles nothing; one that outlasts the
holding window is still read, because the login comes back with whatever it has left; a spent
window that states no reset keeps its gauge, because a return nobody stated is not invented.
What a cell stops drawing is still its tooltip and what it is read out as, and the tooltip keeps
the full reset sentence with its countdown and "tomorrow".

The rows line up because their columns are not theirs. `AccountUsageFleetColumns` holds which
windows head a column (by the name each is glanced by, account-wide before model-scoped, shorter
before longer, so two providers' weekly windows share one) and every width, measured from what
the fleet will actually print. Every position is an offset from the row's leading edge, never a
share of its width, so the headings stand over their columns by construction and a scroller that
owns layout space cannot move them. **A cell is one width whatever the host's**: a reading, the
wider of a bar beside its percentage and a spent window's wait, then the moment the window
resets. The popover is therefore made as wide as its columns (`preferredWidth`, between
`popoverMinimumWidth` and `popoverMaximumWidth`, with a legacy scroller's track added once the
rows scroll). Printing every moment cost each column about fifty points, so the ceiling rose
from 760 to 920: room for three windows beside the longest name and a reading's age, or beside a
project editor's row controls. A Settings page wider than the table leaves the readings near
their names instead of stretching every bar across it. Only *how many* columns a host has room
for depends on its width (`fit`): a login's windows past that count are counted at the end of
its row (`+2`, named in the tooltip), and a page resize is a comparison except at the handful of
widths where the count changes. The numeric columns use tabular figures, so they are measured
once per string *shape*; opening the fleet costs one text measurement per account plus a
handful, not one per printed value (a reset moment is the time alone, after a weekday, or dated).
A reading that needs more room, or reports a window no login had, widens the columns in O(that
account) and reloads only the rows on screen; a theme or font switch measures again through
`ThemeDerivedContent` and tells a host sized to the fleet (`onPreferredWidthChange`). Within one
presentation the columns only grow, so a window that ends leaves its column standing empty until
the fleet is next shown. The identity column is bounded (96–184 points) so one long name
truncates rather than pushing every column along. Move to Account is an inline icon button in
the identity column, and the keychain notice is a single row under the table for every waiting
login.

**The fleet is ordered by the name each row prints, and by nothing else.**
`AccountUsageFleetView.stablyOrdered` compares printed names the way Finder compares file names,
case aside and digits as numbers, so a numbered family runs `work01`, `work02`, `work10` and
stays in one piece. It first ordered by current login, then provider, then name. Each rule was
defensible and the sum read as shuffled: with ten logins the chat's own was lifted out of the
family it belongs to, and a second alphabet began halfway down where the other provider's logins
started, under no heading. The current login is now marked where its name puts it and the
provider is the mark beside the name; provider and identity only settle logins that print one
name. The key is the *printed* name (the short name where the usage surface shows one), read once
per login per `show`: a list ordered by a name it does not show is the same defect again.

**The summary names the out login that is back soonest** (`AccountUsageFleetSummary.nextReturn`,
`Sonda01 back in 1d 23h`), and nothing when no login is out. It named the fleet's next reset of
any window before, which was nearly always the short window of a login with most of it left: a
moment nobody was waiting for.

That scaling discipline continues after open. `AccountUsageDidChange` already carries an
`AccountID`, so both hosts replace only that identity's cached item and reload only its table row.
Status counts update
in O(1), and the next return is maintained by an identity-indexed min-heap in O(log n); no event
rediscovers or re-sorts the fleet. Limit history has its own `UsageLimitHistoryDidChange` signal,
so a live-reading event does not restart the 90-day journal projection as collateral work.
Opening the fleet may enqueue every account, but `AccountUsageService` admits at most four
provider fetches at once. Scheduled identities share the existing single-flight receipt, and the
queue advances by index rather than repeatedly removing its first element.

The dashboard receives immutable report and limit-series values. It does not read transcripts,
launch CLIs, call provider endpoints or perform journal I/O. Its section switch is deliberately
host-owned navigation over those native analyses; extension-contributed Usage settings remain
additive page sections outside the switch, so choosing one native analysis cannot hide or
misrepresent extension content.

`UsageDashboardProjector` is the Foundation-only seam between those feeds and presentation. It
prepares all three Overview ranges and both metric rankings on a utility task, including the
top-three-plus-Other daily composition and zero-filled days. It also groups the limit journal and
prepares independent 7/30/90-day histories before AppKit sees them. Range and metric changes are
therefore bounded local model changes rather than a main-actor fold over report cells or journal
records. The same semantic values are the input intended for the owner-only remote bridge; neither
platform renderer receives raw transcript cells or the raw journal.

## The page established the shared Settings canvas

Usage is a total beside its own time series over a table of named columns. It was originally laid
out inside the 620 points used as a prose measure, which is where nearly every visual defect on it
came from at once: the chart got whatever the hero left (288 points for 90 days, three points a
day), five bordered tiles each truncated their own explanation inside a fifth of it, and the value
axis printed `US$100,0…`.

Making only Usage wider fixed those defects but made the Settings canvas jump horizontally when a
reader changed destinations. `SettingsUIDefaults.pageWidth` is now the one shell width for every
built-in and extension-provided Settings page. Its content measure,
`Design.Size.settingsContentWidth`, is **derived rather than picked**: the Usage plot rectangle
keeps the readable measure, its axis gutters are added beside it, and the hero's fixed column is
added again with a pane's air between. The richest legitimate page therefore states the common
canvas once, while form controls retain their compact intrinsic or fixed widths inside it.
`Design.UsageDashboard.minimumContentWidth` remains the floor a squeezed pane leaves, and both
widths are rendered.

Three presentation rules follow from that, and each replaced something that had been quietly
lying:

- **One money vocabulary, in one locale.** `UsageValueFormat` (in `ThreadingRemoteKit`, because the
  phone spells the same prepared values) has an exact form for figures a reader checks against an
  invoice — the hero total, every breakdown cost — and a compact form for a slot whose width is
  fixed by something other than its text: the chart's value axis, a stat in the band. It formats in
  a fixed `en_US` on purpose. A local estimate at published US list prices is a US-dollar figure
  whichever country reads it, and formatting it in the reader's locale does not convert it — it
  only changes the separators and buys an ambiguous `US$` in return.
- **The five supporting measures are one band, not five plates.** `UsageStatBandView` is a single
  quiet container, five equal columns and a hairline between them — a rule that stops short of the
  band's edges, because run out to them it divides the band from itself and collides with an
  authored chrome's own border. System draws no plate at all
  there, while an authored chrome states its own surface exactly as the hero beside it does. The
  empty state is unchanged and load-bearing: titles and a dash, and nothing else (see
  [Before there are numbers](#before-there-are-numbers)).
- **The breakdown is a table with headings.** A ranked list of two-line rows with one right-hand
  figure could not be read down any of its numbers, and that figure silently changed meaning with
  the metric control. The columns are the row's own subject (Model, Project, Account or Provider),
  Cost, Share, Tokens and Requests; only **Share** follows the selected metric. Numerics are set
  against the trailing edge in tabular figures. At the narrow floor the request count stands down
  rather than the table growing a sideways scroller inside a page that already scrolls; the row's
  accessibility value still states all four. The table is `.plain` on purpose: the automatic style
  resolves to `.inset` inside a scroll view and lays the header and rows out shifted
  `systemInsetStylePadding` in from each edge — *after* the columns were fit to the clip exactly,
  which pushed the request column's tail past the table's edge while every width still summed
  right. The fit probe the render tests assert therefore measures the last heading's drawn
  trailing edge as well as the widths' sum, so that shape of lie stays caught.

### Attribution, and what a row may claim

`UsageDashboardBreakdownRowProjection.runtimeID` decides whether a row wears an agent's mark. It is
presentation only, never a second cost axis, and it follows one rule: a row names a runtime only
when **every** record behind it came through that one. `UsageReportSelection` resolves it while it
is already folding cells, so nothing re-reads the ledger — and `nil` is absorbing, because "several
runtimes" and "not known" are the same answer to the only question being asked. A model two agents
both ran, and a checkout worked in from two runtimes, therefore wear no mark rather than the mark of
whichever record was folded in first. A provider row always knows, including a billing route:
OpenRouter's spend came through OpenCode, so it honestly wears OpenCode's.

The mark itself is the app's existing `AgentKind.icon` seam — a brand mark where one exists, the
kind's SF Symbol otherwise — in a fixed-width slot, so every name in the column starts on one line
whether or not its row has one.

### Height, and whose gesture it is

The breakdown grows to fit its rows up to `Design.UsageDashboard.breakdownVisibleRows` and scrolls
past that, instead of holding a fixed 300 points whether it had three rows or three hundred. It is
still an `NSTableView` for the reason it always was — the projection allows 500 rows, and only the
visible ones may become views — which is exactly why it cannot simply grow: the section states its
own bound, and the virtualization keeps it cheap.

A nested viewport that scrolls inside a page that also scrolls has to say which gesture is whose.
`ThemedScrollView.verticalScrollHandoff` is that policy, and the breakdown asks for
`.atContentEnds`: the table keeps a vertical flick while it still has somewhere to go, and hands
the rest — momentum included — to the settings page once it does not. Elasticity is off there
because a rubber band *is* movement, so an elastic viewport never reports that it ran out.

## Cross-platform delivery boundary

macOS and iOS share `UsageDashboardProjector` values, not a view hierarchy. AppKit keeps the
desktop chart renderer, pointer inspection and theme-specific motion. The iPhone uses a native
SwiftUI sheet over the already bounded values, with the same capacity, history,
then consumption order. Both renderers present banked-reset inventory as three distinct states:
positive, authoritative zero, and unavailable (`nil`). Historical `.bankedCredit` evidence and
the next current-credit expiry remain separately typed markers.

Current-capacity bars also share one pace vocabulary: colored length is provider usage and the
neutral vertical mark is elapsed time in that provider window. The bounded remote limit summary
carries the optional full `windowDuration` beside `resetsAt`, enough for the phone to normalize
the clock position without transferring history or starting another request. Missing or invalid
duration keeps the older empty-marker behavior instead of guessing a window from its label. The
usage reading stays tied to the response's `preparedAt`; the phone advances only the clock mark on
a one-minute `TimelineView`, a fixed-cost redraw over the selected login's bounded window list.

The Mac advertises the additive `usage-dashboard` feature only to paired owner devices with
whole-host read access. `/api/me` carries only that small identifier; it does not acquire Usage
data. The phone fetches data only while the Usage sheet is visible:

- `GET /api/usage` returns the three prepared Overview ranges, coverage and one page of limit
  summaries. Pages default to 48 summaries and are capped at 64; each breakdown kind is capped at
  64 rows, and the encoded response is capped at 384 KiB.
- `GET /api/usage/limit?series=<id>&days=<7|30|90>` prepares only the selected account/window and
  returns at most 280 observations and 118 reset-evidence markers. The encoded detail response is
  capped at 192 KiB.
- `GET /api/usage/reset?series=<id>` prepares the exact reset choice and confirmation facts;
  `POST /api/usage/reset` spends only that confirmed choice. Both are owner-only, and POST uses
  the remote request replay cache as well as the provider idempotency key.

Both routes authorize before loading report or journal data. A view-only or interactive one-chat
guest receives 403 and never sees the feature identifier; a revoked bearer follows the existing
401 path. The bridge omits raw transcript cells, filesystem paths, provider credentials, credit
identity and the raw history journal.

**Every one of those requests asks for its route when it is sent.** The sheet keeps no link: its
presenter passes `RemoteAppModel.client(forHost:)`, which is the live route the chats and the
event socket take (see `MobileLiveRoutePolicy` in
[`REMOTE_ACCESS.md`](../REMOTE_ACCESS.md)), for the pairing the sheet opened on, and nothing once
another Mac is active, so a host switch under the sheet cannot mix two Macs' usage. The sheet used
to be handed the paired link when it opened. That is the private route that answered last, not
the route the app is on, so while the phone was on the hosted tunnel the sheet dialled a LAN or
tailnet address it usually cannot reach from there, and a request to an unreachable address
waits out the twenty-second request timeout before it fails. The 2026-11-16 iOS report is that
sheet still on "Loading current capacity…", filed from a chat whose socket answered over the
tunnel. Asking per request also follows a tunnel negotiated again while the sheet is open.
`RemoteUsageDashboardRouteTests` serves the two reads from two loopback origins and moves the
route between them under one sheet.

The phone's daily cost/token chart also uses Swift Charts only for axes, with one Canvas for
prepared provider paths. Each band keeps its measured cumulative edges and the desktop chart's
bounded monotone tangents; zero-cost providers, fractional-dollar ranges, and the VoiceOver
summary survive this boundary. The equatable plot receives values rather than closing over the
whole dashboard. This removes the per-point AreaMark/LineMark graph (720 marks at four providers
× 90 days) when the lazy sheet mounts or remounts the chart.

Both axes-only charts construct empty content explicitly with `ChartContentBuilder.buildBlock()`.
With the iOS 27 SDK, a bare `Chart {}` resolves through `EmptyView`'s new iOS-27-only conformance,
which is invalid for the app's iOS 17 floor. The explicit chart builder preserves empty marks
and the existing Canvas geometry without introducing an unavailable conformance.

The phone's limit chart uses Swift Charts for axes and a single clipped Canvas for the marks.
Its immutable geometry keeps each observed window in a separate path, closes every area on zero,
and never joins or stacks across a reset. Native marks per observation were unnecessary SwiftUI
work for the 280-point / 118-reset envelope. The chart is an equatable child, so loading flags and
other dashboard changes do not rebuild unchanged history; theme dependencies still refresh it.
Projection dashes, reset/expiry rules, peak columns and the existing VoiceOver summary remain.

Changing periods, windows or logins keeps the last snapshot mounted, with a pending indicator
over the chart until its replacement arrives. A snapshot of another window is dimmed with its
readings, hidden from VoiceOver, and its banked-reset button disabled, so it holds the scroll
extent without being read or redeemed as the selected window's. Dropping it while waiting is
what sent the reader back to the top of the sheet. A failure leaves that snapshot and scroll
extent in place and reports the error. Request generations own result, error and loading publication,
including a return to the already displayed period while another request is pending. The history
heading and card form one stable lazy-stack child. This remains a host-only mobile surface:
Threading owns account/window identity, period selection, data truth, request authority and scroll
continuity; the remote theme supplies presentation roles.

### Spending a banked reset

Banked reset redemption is a host-owned account mutation, exposed from the Mac Usage page, the
limit-recovery ribbon, the native `/usage` command and the owner-only iPhone Usage sheet. Every
entry point prepares fresh provider facts and shows the same irreversible confirmation before it
can spend anything. There is no automatic redemption path and no agent or extension tool that can
invoke it.

For Codex, Threading launches a short-lived `codex app-server` in the selected account's exact
`CODEX_HOME`. It checks the bounded local `auth.json` account id against every app-server rate-limit
response, so a stale or misrouted login fails closed. When credit detail rows exist, the available
`codexRateLimits` credit expiring soonest is named and sent as `creditId`; when Codex reports only
the count, Threading omits `creditId` and the confirmation says that Codex will choose. Detail rows
that contain no eligible Codex reset never fall through to that omission.

Immediately before spending, app-server re-reads the offer. The consume request carries one
idempotency key, and an ambiguous lost response receives at most one new-process retry with that
same key. Threading then performs an authoritative post-read and publishes it before changing any
scheduled work. Only already-existing `continue on reset` messages for chats on that exact account
are released, and only when every current reported window has verified headroom. Redemption never
creates a continuation for a chat that did not already owe one.

`RemoteUsageDashboardView` uses a lazy vertical stack and adaptive metric grids. Overview range
and metric changes are local because all three bounded ranges arrive together. Limit range changes
fetch only the selected series.

The phone's two charts follow the Mac's chart vocabulary through `MobileDesign.Chart` and two
Foundation-only projections, each with a test:

- **The daily chart is bands standing on one another.** `MobileUsageStackProjection` builds each
  band's lower and upper edge from the series in order, so a band's outline is drawn at its
  cumulative height and the topmost edge is the day's total. It exists because Swift Charts
  stacks an `AreaMark` by default and never stacks a `LineMark`: the chart used to draw each
  provider's outline at that provider's own height, which for the smaller one ran through the
  middle of the band above it. Series without one shared timestamp sequence stand on zero
  independently, the same degradation `ThemedStackedBandChartView` makes.
- **The limit chart's form follows the window's density**, decided by the shared
  `UsageLimitChartForm` described under [Reset evidence and projection](#reset-evidence-and-projection);
  `MobileUsageLimitChartProjection` only reads the wire values into it. The columns are Swift
  Charts rectangles (a `BarMark` cannot span both axes), the ones that reached the limit in the
  negative role, with scheduled resets left to the count in the rows beneath.
- **Both charts place their own date ticks.** `MobileUsageAxisTicks` steps whole days (weeks
  on the calendar's first weekday, months on their first) near the asked-for count and drops
  any tick within twelve per cent of the span of either end. Swift Charts truncates a label
  that runs past the plot's edge rather than moving it, so the weekly tick two days before a
  projected reset read "18…", and padding the plot does not help — the cut is at the plot
  however wide the card is.
- **The fallback categorical palette is validated, not picked.** The Mac sends no series
  colours, so `RemoteThemePalette.categorical` is what every theme's chart wears. Its previous
  blue-purple-indigo opening put the two providers a phone most often shows in hues a protanope
  could not separate at all (ΔE 0.8) and full vision only barely. The six hues now open blue,
  orange, purple like `Design.Categorical`, with indigo between teal and pink, and both mode
  lists pass the data-visualization validator's lightness, chroma, colour-blindness, normal-
  vision and contrast gates on the panel and the ground.

The Accounts scope's history is one card under one heading: the window and range choosers, the
chart they control, and the selected window's readings as quiet rows beneath it. It was three
blocks — a card of two pickers, a "Current window" grid of four tiles, and a second card titled
Limit history — so the controls stood a screen from the chart they changed and the largest text
on the page was "Unavailable", twice. A window whose scheduled reset has passed now says the
window ended rather than "Resets 2 days ago", and a sub-day window says projection is for weekly
windows rather than asking for more history it can never use. A build-state poll backs off from two to twelve seconds, preserves
the last successful snapshot with its observation time, and stops when the sheet disappears.
Structured load/detail work and explicit pagination work are all cancelled on dismissal. The
deterministic `THREADING_MOBILE_DEMO=usage` family covers Overview plus positive, zero and
unavailable banked-reset inventory.

The session navigation bar's action disc remains the compact projection of one account: provider
mark, bounded usage rings, and the menu that names the login and exact readings. Its small
alternate-login badge is a device-local Appearance preference and is off by default, because the
extra initial or emoji competes with both the provider mark and the rings. This choice changes only
that visual overlay; Threading retains the account identity, usage truth, action, menu content and
accessibility value regardless of the preference.

## Transcript ledger

`UsageLedgerRecord` is the response-level interchange between provider adapters and aggregation.
Five token categories remain separate: uncached input, cached input, cache creation, output and
reasoning. Reasoning is a subset of output and is never added a second time. The record also keeps
session, account, model, checkout directory, runtime and billing route. Transcript provenance is
retained beside those values: root or subagent, plus the provider parent session id when the
durable source states one. Older cached rows decode with unknown provenance and are replaced by
the next parser-version scan rather than guessed into the new relationship.

### Where the ledger lives

The provider-neutral half of this section is a Foundation-only local package,
`Packages/ThreadingUsage`, not app code: `UsageTokenCounts`, `UsageLedgerRecord`, `UsageOrigin`,
coverage, `UsagePricingCatalog`, the Claude/Codex/OpenCode/Grok adapters, `WireInteger` and
`JSONLReader` (moved whole, because the strict entry point shares its one streaming
implementation with the recovery readers). It builds and tests on Linux as well as macOS, because
the controller on a remote host must produce the same numbers from the same transcript — one
parser, so an adapter fix reaches both (see
[`agent-usage-ledger.md`](../feature-drafts/agent-usage-ledger.md)). Everything that knows about
the app stays in the app: `TranscriptUsageService`, `UsageLedgerBuilder`, `UsageLedgerIndex`,
the scan caches, account discovery and the views. The package names runtimes with its own
`UsageRuntime`, whose raw values and display names are persisted in every `UsageOrigin` and are
pinned equal to `AgentKind`'s by `UsageLedgerTests` in the app; its `antigravity` case, named
"Antigravity", bills a direct route to provider id `google`. Adapter, pricing and reader tests
run with `swift test --package-path Packages/ThreadingUsage` (and in `scripts/ci.sh`).

Runtime and biller are different axes. An OpenCode session routed through OpenRouter is stored as
runtime `opencode`, biller `openrouter`; that distinction survives cache, aggregation, the ranked
top-tool split, chart and coverage. A direct Claude, Codex, Grok or OpenCode route uses the concise
runtime name.

Adapters make provider wire differences explicit:

| Source | Contract |
|---|---|
| Claude Code | One ledger record per assistant response in supported JSONL transcripts. Cache read and creation remain distinct. A JSONL below `<parent>/subagents/` is durably attributed to that parent independently of whether a hook or native renderer observed it. Message/request identity deduplicates resumes, compactions, forks and copied responses after all files have joined. Repeated streaming partials merge the component-wise maximum of every token counter, so file order cannot retain a smaller output total. Attribution of a merged response (account, session, directory, time) comes from its earliest observation, with a total order on account, session and directory breaking a tie, so a conversation moved to another account keeps its prior spend on the account that made it whatever order the scan read the copies in. |
| Codex | Stateful rollout parsing carries session metadata, working directory and active model into each `token_count`. A current child rollout retains its exact `parent_thread_id`; older child rollouts are recognised by the first `inter_agent_communication_metadata` boundary, and copied parent usage before it is excluded. Codex input includes cached input on the wire, so the adapter subtracts it once. An immediately repeated `last_token_usage` is suppressed without collapsing two later responses that happen to have equal counts. |
| OpenCode | Supported CLI exports provide assistant token counts, model, provider route and reported cost. Settled exports use the session's work revision. Active and forced scans bypass both cache layers, even when timestamps match; provisional and settled export keys cannot satisfy each other. Warm settled scans do not launch OpenCode, while repeated scans inside one turn can observe new usage. |
| OpenRouter | It is a billing route reported by an OpenCode export, not a fake fifth runtime. It gets its own coverage row and chart series so routed spend remains visible. |
| Grok | The measured ACP surface exposes current context occupancy, while its supported transcript export is Markdown. That is partial coverage, not a token estimate derived from characters. An authoritative future export can land behind `GrokUsageAdapter` without changing the ledger or dashboard. |

Coverage is data, not an empty-state decoration. The report always carries Claude, Codex, Grok,
OpenCode and OpenRouter rows with `complete`, `partial`, `unavailable` or `failed` state, source and
record counts, and a reason where useful. A plausible-looking total can therefore never imply
whole-machine coverage when one runtime is unreadable.

**A usage adapter refuses a source it cannot finish reading, and coverage is why.** Everywhere
else that a provider array holds an element this client cannot open, the reader keeps the
readable elements and names what it dropped — see
[`native-conversations.md`](native-conversations.md#one-unreadable-element-does-not-cost-the-list).
A bill is the exception. A half-read catalogue still says something true about itself; a total
does not, because it is one number a person reads as *the* cost of that session with nowhere on
the figure to admit a response was skipped. Claude and Codex therefore use the strict streaming
entry point in `JSONLReader`: an unreadable usage-bearing line, an out-of-range counter, or a file
read failure refuses the whole transcript. `OpenCodeUsageAdapter` likewise throws
`Failure.unreadableMessage(index:)` for a `messages` element that is not an object.
`TranscriptUsageService` turns either refusal into a `partial`/`failed` coverage row with a detail
line. The failed source is not marked used in `UsageLedgerIndex`, so end-of-scan cleanup also
removes its prior complete revision; retaining stale rows while declaring partial coverage would
still mix old and current facts. The spend is visibly missing rather than invisibly short.

A controller's **per-execution receipt** is the one reader that keeps what it could read. It
uses the adapters' recovering entry points (`ClaudeUsageAdapter.reading(transcriptAt:…)`,
`CodexUsageAdapter.reading(rolloutAt:…)`), which run the same parser over the same lines and
return a `UsageTranscriptReading`: every readable record, a count of unreadable usage lines, and
whether the final line ended without a newline. A receipt has a named place for the gap — its
coverage is `partial` with the reason beside the cells — so discarding the readable records too
would only turn a small visible gap into a large invisible undercount. An unterminated final line
is a gap even when its bytes parse, because the writer may have stopped mid-record. See
[`autonomous-controller.md`](autonomous-controller.md#usage-receipts-and-budgets-schema-v9).

### Remote hosts are sources of their own

A session on a remote execution host keeps its transcript on the host; this Mac reads a mirror of
it (`RemoteTranscriptMirror`, see [`remote-execution-hosts.md`](../feature-drafts/remote-execution-hosts.md)).
The scan adds one source per host that projects run on, listing that host's mirror directory flat
(`TranscriptUsageIndex.transcripts(inMirrorAt:)`) and feeding it to the same Claude adapter.

Three rules keep that honest:

- **Billed to the host, not to a Mac account.** A remote agent spends the host's own Claude login,
  so its records carry `remote-host:<identifier>` and the host's name, and appear in the account
  breakdown as that machine. Attributing them to a local account would show it spending tokens it
  never spent, and move its limit projections.
- **Never inside a Claude directory.** The account scan walks `~/.claude*/projects` without a
  resolver; a mirror there would be counted as a second conversation (and offered for import, and
  win "newest transcript"). The mirror root is under Application Support and a test holds it there.
- **Nothing counted twice.** Records are deduplicated by response identity across every source,
  and a remote conversation's transcript exists only in its mirror.

A remote project's checkout is a folder on its host, which is what its transcripts record as the
working directory, so the scan also names each project's remote folder: the checkout breakdown
says the project rather than a path on a machine this Mac cannot see. The per-session receipt needs
nothing new — it matches the conversation id the records already carry — but at a turn end it now
refreshes after the mirror does, so a session without hooks is not a turn behind.

What is not covered: subagent transcripts (the mirror holds the root conversation only), and a
remote conversation whose mirror has never been refreshed on this Mac — its usage appears once its
session runs or is taken back here.

### Agents: sessions and hosts' workers

The breakdown's fifth kind, **Agents**, answers *who* spent it rather than *what on*. It joins two
authorities without copying either (the contract in
[`agent-usage-ledger.md`](../feature-drafts/agent-usage-ledger.md)):

- **Sessions** come from this ledger, folded by where they ran in the same pass as every other
  slice (`UsageReportSelection.locations`): this Mac, or one remote host whose mirrored
  transcripts carry its `remote-host:` account. A mirrored session is the host's row.
- **Workers** come from each connected host's controller — a host record with both saved
  controller paths — as that host's `usage_daily` cells, read over the same SSH `owner-rpc`
  the Remote page uses. `RemoteAgentUsageClient` (a Sendable, stateless pager behind a
  `RemoteAgentUsageTransport` seam, with its own five-command allow-list) reads `usage-summary`
  in three segments newest first — the last 7, then 23, then 60 UTC days — under one 50-page
  budget, so a cut loses the oldest days and records from which day the read is complete
  (`completeFrom`; rows say *older days not read*). `RemoteAgentUsageService` (an actor) reads at
  most three hosts at once, at most every five minutes unless forced, forgets hosts that are no
  longer connected, and caches each host's last good snapshot in
  `agent-usage-hosts.json` beside the report (`RecoverableFileStore`, rebuildable cache,
  hosted-test redirect). Each finished host posts `RemoteAgentUsageDidChange`, which re-prepares
  the overview off the main actor.

Attribution rules for the join, each tested in `AgentUsageProjectionTests`:

- **Billed to the host.** Worker spend is never added to this Mac's hero, chart or other
  breakdowns; the Agents table's Share is of its own rows.
- **Nothing counted twice.** Session rows come only from transcripts and worker rows only from
  controller cells; workers' transcripts are never mirrored, so the sets are disjoint. Cells are
  keyed (day, worker, account, model) and a repeat read across a page boundary replaces rather
  than adds.
- **Freshness is data.** A host whose latest read failed, or whose summary is older than 30
  minutes, keeps its numbers with *last read … ago* in the warning role (`staleSince`); a host
  never read is one *not read yet* row of dashes (`isUnmeasured`), never a zero.
- Worker days are UTC, the controller's boundary; session days stay local. A range therefore
  selects worker cells by UTC day.

The phone's wire omits Agents (`RemoteUsageBridge` maps it to no DTO kind): worker rows depend on
this Mac's owner connections, which a paired device's authorization does not describe.

**A worker's page.** Automations ▸ Remote ▸ *Agent usage…* presents
`RemoteWorkerUsageViewController` for the selected host: by day from the cached daily cells
(exact), and by task, trigger and mail chain from receipts read 10 pages (500) per *Read more*,
retaining at most 5,000. Receipts page oldest first on the controller, so the sheet says how
many it has read and whether more exist; each receipt shows its coverage, and partial, failed or
unavailable ones are counted and drawn in the warning role with their reason spoken. A host
that declares several accounts per recipe writes daily cells under each cell's own account, so the
host's account breakdown already splits a failover; the receipts' per-account `accounts` totals and
the daily cells' estimate labels (`costIsEstimate`, `unpricedTokens`, `pricingVersion`, `coverage`)
decode on this Mac but are not yet drawn here.
`RemoteWorkerUsageProjection` folds both in one pass. The daily budget is shown against today's
budget tokens; *Edit budget…* asks through `ConfirmationPrompt.changeWorkerBudget` (always asked,
a security grant: it is spend authority for a machine that runs without this Mac) with the new
value in the sheet's accessory, then sends `worker-budget-set` with the revision it read; a
conflict shows the host's current budget rather than retrying. The ledger table is
`ThemedLedgerTableView`, a virtualized design-system component with the breakdown's anatomy.

Scaling: a host summary is at most 5,000 cells (the expected 10 workers × 90 days several times
over); folding the stress shape — 100 workers × 90 days × 2 models, 18,000 cells — into every
range takes well under a second in `testWorkerFoldStaysProportionalToCellsNotHistory`. Nothing
is proportional to executions; views are the table's viewport.

### Session receipts

The Session Status Card, Overview ▸ Info and Subagents pane read a second projection of the same
provider-neutral ledger; none reads a provider transcript or invents a character-to-token
estimate. `UsageLedgerBuilder` retains lifetime cells at
`session × runtime/biller × account × exact model`, including records without a usable timestamp.
That is deliberately separate from the dashboard's 90-day daily cells: an old conversation still
means its whole lifetime, while an old cached report says **Last 90 days** until the next rebuild
rather than silently relabelling a partial total.

`SessionUsageService` indexes those lifetime cells by provider session identity and durable parent
identity once per completed scan on its utility queue. A receipt includes its session's finished
turns once a rebuild covers them, which happens at once only while the receipt can be seen; see
[When the index is rebuilt](#when-the-index-is-rebuilt). A selected session folds its parent and
known child aliases, then adds any transcript-proven child cells whose parent matches even when no
live or persisted navigator row observed them. That second path changes only Main/Subagents/Total;
it does not manufacture a child row or presentation identity.
The immutable result reconciles Total = Main agent + Subagents and preserves token categories,
provider-reported versus catalog-priced cost, unpriced tokens, requests, models, catalog version
and runtime coverage. A live child counter may lead the transcript index; only that positive delta
is shown as **Awaiting index**, without assigning it a token category or cost.

Presentation stays intentionally tiered. The Session Status Card shows one compact total and a
delegated subtotal, both routes into the surfaces that own detail. Overview ▸ Info has a fixed form
and keeps only the six leading model rows after aggregating every model. The existing Subagents
pane remains the child navigator and adds one brief receipt to each existing virtualized row; it
does not build a second agents sidebar.

### Pricing honesty

Pricing follows this order:

1. A finite, non-negative cost reported by the provider or billing route wins.
2. Otherwise, `UsagePricingCatalog` may price an exact official model identifier or its dated
   form with the versioned list-price row.
3. An unmatched or ambiguous identifier remains visibly unpriced; its tokens are still counted.

The catalog is deliberately small and explicit rather than a copied community rate dump. Its
Anthropic rows use the standard global rates in the official
[model-pricing table](https://platform.claude.com/docs/en/about-claude/pricing), and accept both
the compact `YYYYMMDD` snapshots Anthropic used before 4.6 and the dateless pinned IDs described
by its [model-versioning contract](https://platform.claude.com/docs/en/about-claude/models/model-ids-and-versions)
afterwards. Claude's transcript preserves the five-minute and one-hour cache-write split, so the
catalog applies the published 1.25× and 2× input rates rather than pricing every write as the
cheaper duration. `cacheWrite` remains their aggregate at the presentation/remote boundary.

OpenAI rows likewise come from its official [API pricing table](https://developers.openai.com/api/docs/pricing)
and exact model pages. Coding-specialized IDs such as `gpt-5.2-codex` have their own rows even
when their current rate equals the base family; the matcher never infers that equality from the
name. Internal mode labels such as `codex-auto-review`, and product variants without an official
API price such as Codex Spark, deliberately remain unpriced.

The page shows the catalog version, splits provider-reported and catalog-priced spend, and reports
unpriced tokens and estimated cache savings. Standard list pricing cannot see a private discount,
US-only inference or fast-mode modifier absent from the transcript, which is another reason the
result remains an estimate rather than an invoice. For OpenAI's listed 1.05M-context models, more
than 272K total input tokens applies the documented 2× input and 1.5× output tier to the whole
request.

### Incremental scan and aggregation

`UsageLedgerIndex` is the warm authority. Its SQLite source table stores each parser/path pair with
file size and a freshly read modification timestamp; OpenCode entries use export id plus session
revision. Export source keys version the work-clock contract, retiring process-clock entries even
when a legacy fallback date matches, without rebuilding unrelated transcript parsers. The
comparison happens before any response envelope is read. A changed source replaces
only its source-to-record edges, while a separate identity table retains one payload globally, so
warm and cold results have the same exact deduplication. Sources no adapter offered this pass and
their now-unowned records are removed once at the end of the transaction.

A parser generation is a physical database generation, not another set of rows in the current
database. The filename is derived from the complete Claude/Codex/OpenCode parser-id set. Changing
any parser therefore opens a fresh SQLite file and builds it per source; the previous database and
persisted report remain usable while that work is incomplete, and an interrupted build resumes
from the completed source revisions in its staging generation. Only after `finishScan` and exact
report aggregation succeed does the index checkpoint its WAL, atomically publish the generation
manifest, and unlink prior SQLite/WAL/SHM files. Retirement is file-level rather than millions of
foreign-key cascades. A measured in-place Codex parser bump had grown one database to 13 GiB and
its cleanup WAL to 7 GiB while consuming a core for more than twenty-two minutes; that migration
shape is now structurally impossible. Ordinary removed sources inside one unchanged generation
still use the end transaction below.

The complete Claude/Codex/OpenCode parser-version set names the **physical** ledger generation.
Changing any parser opens a fresh SQLite file; it never inserts the new corpus beside the old one.
Each completed source commits independently, so an interrupted rebuild resumes at the next source
while the last persisted report and committed generation stay usable. Only after cleanup and
report aggregation succeed does the index checkpoint its WAL, atomically replace the committed-
generation manifest, and unlink the prior database plus its WAL/SHM artifacts. A crash before that
point leaves the old authority and a resumable staging file; a crash after it leaves either both
complete files or only the new one. Parser migration therefore does no record-by-record copy or
foreign-key cascade over the obsolete generation.

A changed JSONL source is parsed from its beginning because Codex and Claude records are stateful:
working directory, model, parent identity and response maxima can be established before the usage
record that consumes them. That full parse is still linear. `JSONLReader` never re-searches the
incomplete prefix of a record when another 64 KiB chunk arrives, and finds newlines with `memchr`
rather than `Data`'s generic collection witness. This distinction is load-bearing for tool-result
records measured at 22 MiB: revision gating avoids unchanged work, while the reader bounds changed
work to the bytes that actually exist.

The fallback array aggregation path applies the same component-wise maximum before grouping. The
lightweight subagent reader calls the same Claude/Codex adapters as the account index, then applies
the same response-identity maxima before reducing to the scalar live counter. Boundary filtering,
duplicate suppression and malformed-source refusal therefore cannot drift between the live child
receipt and its later indexed token-category receipt.

`UsageScanCache` remains the cold/migration layer for a source the index does not yet know. It
stores one private envelope per source and feeds either the existing envelope or a fresh parse into
the index. Each envelope is bounded to 64 MiB on both read and write; the directory is also bounded
to 512 MiB in aggregate by removing its oldest rebuildable envelopes after stale entries. An
externally enlarged entry is a cache miss and is replaced only after the source is parsed;
metadata preflight is not used as allocation authority.

`UsageLedgerBuilder` streams globally distinct SQLite rows one at a time, prices once, resolves
checkout roots once per directory and aggregates at two bounded cell grains:

`day × runtime/biller × account × exact model × checkout`

`session × root/subagent parent × runtime/biller × account × exact model`

The persisted report keeps at most 90 daily cells per combination plus nine days of quarter-hour
buckets used by the existing spend forecast. Lifetime session cells keep no response text or
per-response value. Selecting 7, 30 or 90 days folds the daily cells into provider series and
model, account, checkout or provider breakdowns without rescanning disk.

### When the index is rebuilt

A rebuild's cost follows the whole history, not the change that asked for it. Unchanged sources
are skipped by revision, but the report is then re-totalled from every distinct record and the
orphan sweep visits every record row. Two symbolicated `sample`s of the running app on
2026-11-16 (6,271 sources, 12 and 13 of them changed, 365,800 records) put 58–69% of the scan
queue in `forEachRecord` (JSON decoding 33–40%, the builder's fold 17–21%, SQLite 6–7%) and
27–29% in `finishScan`'s sweep. Updating every source, including parsing the changed ones, was
3–10%. Each rebuild took nine to thirteen seconds from its start to its publication. The logged
`duration_ms` stops before aggregation, so it read 1.4–4.2 s for the same rebuilds.

Every turn any session finished used to force one, so the app rebuilt eight times in twelve
minutes with its agents working, for receipts nobody was looking at.
`UsageIndexSchedule` now decides, and a finished turn only notes a numbered change:

- **A receipt someone can see** gets the rebuild at once. That is the status card of the
  session on screen, or a docked or detached panel of its own, in a window that is visible and
  not minimised or occluded (`MainWindowController.isUsageReceiptOnScreen`).
- **A receipt shown later** asks for it then: selecting the session, opening its Info or
  Subagents tab, or the main window becoming visible again (`windowDidChangeOcclusionState`).
- These run one at a time. A request during a rebuild is kept and answered by one more after
  it, where it used to be dropped. That one starts at least `receiptRebuildSpacing` (30 s) after
  the previous rebuild ended, so a session turning quickly cannot keep a core busy.
- **Any other reader**, which means the Usage page, the phone's `/api/usage` and a receipt whose
  turns are covered, rebuilds once the report is older than `staleAfter` (an hour), or older
  than `rebuildAfterChangeAge` (five minutes, the age at which the phone's sheet calls a
  snapshot stale) with a turn it does not cover.

Changes are numbered rather than timed, so a rebuild covers exactly the turns noted before it
began. `UsageIndexScheduleTests` pins each rule and steps an hour of that workload: a hundred
agents off screen finishing a turn a minute cost no rebuild, while the session on screen turning
every five seconds gets at most one rebuild per spacing and duration and is never more than one
spaced rebuild behind. Turned into rebuilds one for one, the hundred alone would keep the index
rebuilding back to back. The per-rebuild cost above is unchanged; the sweep could be limited to
the identities that lost an edge in the pass, and re-totalling everything is what incremental
aggregation would remove.

An OpenCode session's usage arrives through `opencode export`, which runs the installation
Threading manages or the one chosen in Settings. With neither, every rebuild used to start the
deliberately missing executable, fail, log it and call OpenCode's coverage unreadable. The
rebuild now checks `AgentLocalLaunch.requireConfigured` first and says OpenCode is not installed
in Threading.

## Durable limit history

Every valid window from `AccountUsage` becomes a `UsageSample` carrying its provider provenance,
account/window identity, observed fraction, scheduled reset, normalized duration, reset-credit
count and nearest credit expiry. Samples are sparse: a record is appended when usage changes by at
least 0.5 percentage points, a reset or credit fact changes, or fifteen minutes pass. This keeps
long history useful without turning a 30-second refresh cadence into millions of identical points.

The durable format is owner-only daily JSONL in Application Support:

- directory permissions `0700`, file permissions `0600`;
- 180-day retention, pruned by UTC day;
- a maximum of 250,000 loaded records and 8 MiB per daily file;
- regular files only, with symbolic links rejected;
- normalized percentages and metadata only—never credentials or transcript text;
- legacy `usage-history.json` samples are enriched and migrated once without duplicate records.

The 8 MiB daily ceiling is enforced by the opened stream, and append rotation uses subtraction
rather than an overflowable `current + incoming` sum. A file changed after metadata inspection
therefore cannot turn the history loader into an unbounded allocation.

The journal is append-only because a damaged line can be skipped without losing its neighbours and
because appending an observation does not rewrite six months of history. The Advanced reset path
can delete the journal through `UsageHistoryStore.deleteHistory()`.

### Reset evidence and projection

A recorded reset requires two surrounding observations: the scheduled reset moved forward, usage
fell sharply, and the post-clear fraction is plausibly low. A clear near the old scheduled time is
`scheduled`. An early Codex clear is `bankedCredit` only when the credit count also decreased;
rolling weekly capacity alone cannot manufacture a reset. Other early provider-proven clears are
recorded as `provider`. Each event states the observation interval because the exact reset instant
is not knowable between polls.

`UsageLimitHistoryDidChange` carries only the material reset evidence discovered by that write
(and the loaded journal's retained events at bootstrap). The live payload may include an early
uncredited Codex provider clear that the conservative historical ledger does not retain. Ordinary
sample changes carry an empty list, so the curfew engine can listen without rescanning six months
of history. A reset-conditioned curfew then applies its own account, exact-window and `armedAt`
filters; a 5h or Spark reset is not evidence for a rule armed against 7d.

Weekly projection is intentionally narrow. It applies only to measured six-to-eight-day windows,
after at least thirty minutes have elapsed, and extrapolates average consumption from the
provider-reported cycle start. The estimated segment is kept separate from observations and drawn
dashed. The page shows projected 100% when it falls before reset, otherwise projected utilization
at reset; scheduled reset, observed reset, banked-reset expiry and projected exhaustion are
different marker kinds.

The selected history supplies the chart's lower bound. Its upper bound may extend through the
active projection or scheduled reset, but a later banked-reset expiry never sets the scale: that
inventory fact remains fully stated in the summary card and is drawn as a marker only when it
already falls inside the active chart domain. The same rule applies on macOS and iPhone, so a
credit expiring weeks later cannot compress a seven-day history into a sliver.

**The chart's form follows the window's density, on both platforms.** `UsageLimitChartForm`
in `ThreadingRemoteKit` counts how many of the selected window fit in the range. Up to sixteen
it is the observed line with its resets ruled through it. Past that — a five-hour window over a
month is a hundred and forty-four — it is one column per bucket at the highest reading observed
in it (`UsageLimitChartForm.peaks`), the columns that reached the limit as a second series in
the negative role so the legend keys them, and scheduled resets left to the Recorded resets
card; banked-credit resets and a pending expiry stay ruled. The bucket is the window while that
stays under forty-eight columns, then whole calendar days, then three-day spans. The Mac draws
the columns through `ThemedChartSeries.barSpan` — a bar that states its own width as a span of
the time axis — and the phone through Swift Charts rectangles; the decision and the peaks are
one Foundation-only implementation with its own package tests, so the two screens cannot answer
differently about the same downsampled observations. The thirty-day line this replaced was
forty-eight dashed reset rules through a block of near-vertical two-point strokes. The Current
card says a window *ended* once its scheduled reset has passed rather than "Resets 2 days ago",
and a sub-day window's projection card says projection is for weekly windows rather than asking
for observations it can never use.

The limit chart offers 7, 30 and 90 days while storage retains 180. It keeps discontinuities as
separate segments so a reset is not drawn as consumption in reverse. Downsampling preserves
endpoints, extrema and complete, evenly spaced reset pairs under a hard budget—even a corrupt
history that clears on every reading cannot move unbounded geometry work to the main thread. A
single dashboard chart retains at most 120 reset, expiry and projection markers; reset evidence in
the summary still considers every event in the selected range.

## Reusable chart and motion

`ThemedTimeSeriesChartView` is the independent-series design-system boundary, not a Usage-specific
plot. Its data-only model accepts semantic series styles, optional area fills, explicit or
automatic ranges, value formats, discontinuity segments and reset/expiry/projection markers.
Independent series may overlap and each keeps zero as its own fill baseline. Observed series
default to a bounded monotone cubic curve whose control points remain within adjacent vertical
extents, so a spike cannot create a fabricated overshoot. Callers can request a linear curve for
estimated or contractually straight segments; the limit projection does so explicitly. Area fills
follow the same path.

Two axis behaviours exist because a squeezed pane found their absence: time-axis labels drop to
fewer, evenly re-spaced ones — never closer than `Design.Chart.minimumXLabelSpacing`, floored at
the domain's two ends — rather than letting neighbours collide, and the legend draws whole or not
at all. It already refused to clip half a word beside a colour; keeping one key of four lies the
same way about how many series there are, and hover, keyboard inspection and the accessibility
summary still name every series when the room is not there.

`ThemedStackedBandChartView` is the separate additive composition. Its series must have aligned
timestamps and segment boundaries. Each rendered band starts at the cumulative edge beneath it,
and the last upper edge is therefore the true total—not several independent shapes sharing a
baseline. All bands use the extrema indices chosen from that total, retain the same point budget,
and morph both their lower and upper edges. Invalid unaligned input degrades to independent
rendering rather than displaying a plausible but false sum.

Every ink resolves through `Design`: System uses an open, restrained ground with softer grid and
fill opacity, while Cyberpunk, Neo Brutalism and the other chromes keep their authored surfaces,
borders, typography and semantic palette. Chart presentation is also a material decision. Classic
Player requests `spectrum`: observed fills become segmented analyzer columns on a black sunken
well, additive bands remain distinct, and amber peak caps preserve the Winamp EQ reading. Markers
stay above the columns and unobserved projections remain dashed lines. Imported Classic Player
skins inherit the renderer without a named-theme check.

The component retains at most 240 points per series. Layout finds domains in one pass, avoids a
sort for already ordered data, samples local extrema, bounds hostile segment counts, and caches the
resolved domains and markers so a 60 Hz redraw never scans the raw model. Pointer and keyboard
inspection walk only retained geometry, not a provider-sized array.

Changing range, metric or limit series morphs from the geometry currently on screen. An
interruption therefore continues from its presentation state instead of snapping to the last
target. A cubic ease is driven by
`CADisplayLink` on macOS 14+, with a 60 Hz common-mode timer on macOS 13. Reduce Motion makes both
paths land synchronously, and a detached chart stops its driver. Hover tooltips, Left/Right Arrow
inspection, a group role, summary value and value-change announcements provide the pointerless and
accessibility paths.

## Before there are numbers

The page has two states that are not the same thing, and for a long time both were one grey
sentence drawn across the middle of the chart: a scan in flight, and a scan that found nothing.
Neither told a reader anything they could act on, and the sentence was repeated verbatim under
five dashed metric cards and beside the hero total, so a dashboard whose entire content was one
line of text printed it six times over a value axis labelled 0/0.2/0.5/0.8/1 for a domain nobody
had measured anything in.

`ThemedChartPlaceholderView` now owns both states (see
[`design-system.md`](design-system.md)), and the dashboard states them once. Empty says what would
fill the page; the cards keep their titles and a dash and say nothing else. The scan states its
own progress:

- `UsageScanProgress` carries the source being read, how many sources are done, and the total.
  `fraction` is `nil` until the total is known, so the counting phase shows a breathing ghost
  rather than a bar pinned at zero.
- `TranscriptUsageService.build` **enumerates every account's transcripts before parsing any of
  them**, so the denominator exists from the first file instead of growing under the bar. Listing
  a directory is the cheap half of that work.
- `UsageScanProgressReporter` bounds the stream. A warm scan answers nearly every file from
  `UsageScanCache` and gets through thousands a second, so a report leaves the scan queue only
  when `UsageScanDefaults.progressInterval` has elapsed or the source being read changes — the
  second condition is what stops "Claude Code" sitting on screen through the whole Codex half. A
  failed OpenCode export still advances the count, because a bar that only counts successes stops
  short of its own end whenever one breaks.
- Progress arrives as `TranscriptUsageScanProgressDidChange`, deliberately separate from
  `TranscriptUsageDidChange`, and reaches the dashboard through `updateScanProgress` rather than
  `update`: the tick changes one line of text and one bar, and rebuilding the hero, five cards,
  the breakdown table and the coverage list ten times a second would be a whole-page rebuild for
  each of them.

A rescan behind a report that is already on screen is a different situation and gets a different
answer: a short strip beside the consumption controls, never a status over the chart. The page keeps its last
complete snapshot visible by design, so covering it would hide the very thing being refreshed —
and until this existed, pressing **Rebuild** produced no visible change at all until the new
report swapped in. The strip carries the same fraction and disappears when the scan ends.

## Scaling gate and measurements

The repeating breakdown is an `NSTableView`; only visible rows construct AppKit cells. Report
aggregation happens off the main actor. Journal reads are coalesced, then the full 180-day snapshot
is grouped, sorted and capped once on a utility task before its prepared series reach the main
actor. The Overview chart ranks daily provider/billing routes, gives the top three their own
additive bands, and folds every remaining route into an explicit `Other` band. Missing route/day
pairs are zero-filled before charting, so timestamps align and the upper edge equals the complete
daily total. The hero remains a compact top-three split while its total, the chart, breakdown and
coverage all retain every route. Dashboard charts receive daily or pre-downsampled data and then
apply their own hard geometry bound as a second line of defence.

Projection output has named budgets before it crosses to a renderer: 500 rows plus one aggregate
omission row per breakdown, 256 account/window series, 280 observed limit points and 118 reset
events per range. The last two slots in the chart's 120-marker budget remain available for credit
expiry and projected exhaustion. A series retains the full reset count and restored-pace total for
its summary even when its visible reset markers are sampled. `nil` reset-credit inventory remains
distinct from authoritative zero throughout this value boundary.

Live capacity has a separate account-cardinality gate: table cells are viewport-virtualized,
provider work is capped at four concurrent reads, and a reading event is O(log n) in fleet size
with one row invalidated. `AccountUsageFleetTests` exercises 120 accounts through all three parts:
bounded cells, bounded fetch concurrency, and one identity read per event in both shipping hosts.

Session projection has its own smaller gate. The report index is built once per scan off-main;
each refresh visits only the selected parent and child identities. The service remembers at most
32 recently requested sessions, Overview retains at most six model rows, the Session Status Card
constructs a fixed number of native rows, and Subagents adds values only to the navigator rows it
already virtualizes. The million-response ledger fixture asserts that lifetime receipts aggregate
to the session/model route rather than retaining one item per response; `SessionUsageTests` also
projects one parent and child through an index containing 10,000 unrelated sessions.

`UsageDashboardPerformanceTests` is part of the fast plan at meaningful default sizes. The opt-in
`scripts/profile_usage_dashboard.sh` builds the test bundle, then invokes `xctest` directly so the
stress environment reaches the test host (ordinary `xcodebuild test` sanitizes it). The 2026-08-09
Debug run on the local Apple-silicon Mac measured:

| Stress contract | XCTest wall time | Gate |
|---|---:|---:|
| 1,000,000 response records, five runtime/billing routes, 2,000 sessions, 20 accounts, 40 models | 5.453 s | < 45 s |
| 250,000 adversarial limit samples with a clear every other reading, including journal preparation | 0.709 s | < 20 s and ≤ 280 analysis points |
| 2,000 cold then warm source-cache files | 1.336 s | warm < cold and < 15 s |
| 100,000 aggregate cells, 250,000 history samples and 50,000 reset events through the real dashboard | 1.348 s | < 30 s, < 100 visible cell subviews, chart budgets intact |
| 1,000 interrupted transitions, five 2,000-point series per switch | 13.544 s | < 60 s and ≤ 1,200 retained points |
| 120 rendered independent-chart animation frames while retaining five 50,000-point source series | 5.985 s | < 20 s and ≤ 1,200 retained points |
| 120 rendered Classic Player stacked-spectrum frames while retaining five aligned 50,000-point source series | 2.187 s | < 25 s and ≤ 1,200 retained points |

The 2026-08-11 matched projection run used the same 100,000 aggregate cells, 250,000 limit samples
and 50,000 reset events across 300 account/window series, then also built and encoded the bounded
remote page. Its three Debug passes were 3.923 s cold, 2.693 s and 2.658 s.
`UsageDashboardProjectionTests` keeps a < 12 s per-pass alarm and asserts every output budget
above; `scripts/profile_usage_dashboard.sh` runs it after the existing renderer suite under the
same opt-in stress environment.

The thresholds are regression alarms, not target frame times. The actual page switches between at
most 90 daily points per provider or 280 prepared history points; the larger transition fixture is
there to expose accidental raw-array work in animation and interaction paths.

## A scan is 2,824 sources of transient memory

Measured on the developer machine on 2026-08-20, on a window that had been up 25 hours:

```
transcript sources                  2,824   (1,864 Codex rollouts + 960 Claude)
UsageScanCache on disk                4.4 GB   (2,824 entries, 140 of them over 10 MB)
live NSConcreteData in the app        4.46 GB  (72,893 buffers of 64 KiB)
process physical footprint           10.3 GB, 14.1 GB peak
```

Those three numbers are the same bytes. `BoundedFileReader` reads every file in 64 KiB chunks
through `FileHandle.read(upToCount:)`, which returns **autoreleased** `NSData`, and `JSONDecoder`
leaves an autoreleased `_NSJSONReader` behind per decode. The scan loop walks every source this
machine has ever produced without draining a pool, so the entire cache directory became resident
in a single pass and stayed there until the scan returned. Two heap censuses 51 minutes apart
caught it growing: `NSConcreteData` +4,912, `_NSJSONReader` +4,419, `__NSExactBlockVariable__`
+4,416, all in lockstep, and the payloads read back as `UsageScanCache.Envelope` JSON.

`UsageScanCache.records(...)` now wraps each source in `autoreleasepool`, and
`BoundedFileReader.read` wraps each chunk append, so a file's chunks are gone before the next file
opens. Returned records are Swift values, so the bound costs the scan nothing.

The two remaining scaling failures were closed on 2026-08-26. The per-source envelopes now have a
512 MiB aggregate directory bound, and a normalized SQLite ledger moves unchanged-source checks
ahead of envelope decoding. The report builder streams that ledger rather than accumulating every
source's records before deduplication. The first migration can still read each old envelope once,
but its transient bound is one source and the old directory is pruned at the end; later scans pay
filesystem metadata plus an indexed fingerprint lookup for unchanged sources.

`BoundedFileReaderTests.testReadingManyFilesDoesNotRetainEveryFilesChunks` reads 120 MB across 120
files and fails if the footprint grows by more than 40 MB. Reverting the pool to confirm the test
bites, on the same build and fixture:

| Reading 120 MB across 120 files | Footprint growth |
|---|---:|
| Without `autoreleasepool` | 132 MB |
| With `autoreleasepool` | under 40 MB (passes) |

132 MB retained for 120 MB read is the mechanism stated plainly: every chunk that built a file was
still alive when the next file opened.

## Verification ownership

- `UsageLedgerTests`, `UsageProviderAdapterTests`, `JSONLReaderTests` and `WireIntegerTests` in
  `Packages/ThreadingUsage`: normalization, pricing provenance, direct/routed names, adapter
  refusals and the streaming reader. The app's `UsageLedgerTests`, `UsageProviderAdapterTests` and
  `UsageScanCacheTests`: builder deduplication, session projection and cold/warm equality.
- `SessionUsageTests`: lifetime versus 90-day compatibility, parent/child reconciliation, live
  unindexed deltas, model-row caps and indexed isolation from unrelated sessions.
- `UsageLimitHistoryTests` and `UsageLimitHistoryJournalTests`: reset proof, projection,
  adversarial bounds, permissions, retention, corruption tolerance and legacy joining.
- `ThemedTimeSeriesChartTests`: independent and stacked geometry, extrema/segment preservation,
  hostile boundary budgets, two-edge stacked interpolation, interrupted presentation geometry,
  Reduce Motion and accessibility.
- `UsageDashboardRenderTests`: the combined capacity, history and consumption page under System
  dark/light, Cyberpunk, Neo Brutalism and Classic Player, with all five coverage rows, top-three
  plus Other chart bounds and virtualized breakdown assertions.
- `AccountUsageFleetTests`: status truth without unlike-window averages, the soonest return,
  printed-name ordering across providers, the bounded virtual viewport and provider work pool,
  identity-scoped live updates in both shipping hosts, and the Option-click modifier contract.
- `AccountUsageGlanceTests`: what a row says about spent, model-spent and settled windows, column
  order and alignment under the headings, columns added live and fitted to a host's width, one
  line per login, the aged-reading note and a live theme switch.
- `UsageDashboardPerformanceTests`: default regression sizes and the opt-in stress contracts above.
- `RemoteAgentUsageClientTests`: newest-first segment paging, the page budget and `completeFrom`,
  a repeated cursor, the command allow-list, budget wire shape, stale-not-empty across a failed
  read and a relaunch, bounded host concurrency and forgetting disconnected hosts.
- `AgentUsageProjectionTests` and `AgentUsageRenderTests`: the Agents join (no double counting,
  host billing, stale/unread/partial rows, UTC ranges, off the phone wire), the worker
  projection, and light/dark renders of the breakdown and the worker sheet.
- `UsageDashboardProjectionTests`: range equality, capped breakdown conservation, nil-versus-zero
  banked-reset inventory, remote encoded-size/page ceilings and three matched 100k/250k/50k
  projection passes.
- `RemoteProtocolTests` and `RemoteServerIntegrationTests`: additive DTO compatibility, owner-only
  feature and route authorization, reset mutation replay, URL construction and response ceilings.
- `RemoteUsageDashboardTests`: deterministic mobile range/chart budgets, fleet grouping/status,
  plus positive, zero and unavailable banked-reset states. `RemoteUsageDashboardRouteTests` in the
  same file: each request takes the route offered when it is sent, bound to one pairing.

### iPhone Totals scroll workload

`scripts/profile_threading.sh ios-usage-scroll-stress 8 30 booted neo-brutalism`
opens the shipping Usage → Totals sheet, with its actual native scroll view, daily bands,
metric carousel, and themed cards. The opt-in Debug fixture adds the zero-cost local provider
seen in the reported workload and a complete 64-row breakdown page. Run 30 days for the usual
case and 90 days for the range ceiling; the wire bounds daily series at four and breakdowns at
64 rows. The scroll callback must not reconstruct chart marks proportional to those points.
The surface remains host-owned; provider identity, amounts, range/metric selection and native
scroll behavior remain exact.

Append `native` with a duration of at least 20 seconds to measure real finger input, for example
`scripts/profile_threading.sh ios-usage-scroll-stress 20 90 booted neo-brutalism native`.
That mode uses `idb` on an iPhone-sized simulator to swipe over the chart in both directions;
it requires observed native tracking/deceleration frames. Work timings describe only the
programmatic mode; native mode records frame gaps and actual travel, then the harness restores
the top for the screenshot. The two modes intentionally distinguish offset updates from touch
recognition and momentum.

The optimized Debug build measures three unprofiled down-and-back passes, excluding a two-second
sheet/bootstrap warmup. It reports work p50/p95, frame-gap p95/max, slow-frame count, travel and
return-to-top error. A separate pass supplies a CPU stack sample and a shell screenshot, so
sampling overhead does not enter the timing runs. Failure to scroll or return to the top fails
the command. Simulator timings diagnose regressions, not physical-device frame rates. The
`THREADING_MOBILE_USAGE_SCROLL_SECONDS` and `THREADING_MOBILE_USAGE_SCROLL_DAYS` launch variables
also allow a development build on a phone to drive the same fixture.
