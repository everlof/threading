# Agent Browser

The live browser an agent drives, kept separate from the rendered-document web view.

Part of the [CLAUDE.md](../../CLAUDE.md) index.

The live browser and the rendered-document web view are deliberately separate. Each session's shared
`BrowserViewController` uses its owning project's website data store and can carry authenticated
state; agent access therefore goes through an app-level origin grant even though Threading's MCP server
itself is pre-approved. Localhost is admitted for development. Other origins offer once,
persistent-host, this-chat/all-websites, or deny choices. The chat-wide choice is explicit,
persists across app launches, and is revoked with the session on permanent deletion or from
Settings ▸ Tools. It authorizes browser access only; sensitive actions and website-data clearing
retain their separate prompts. After an action navigates, the new origin is checked before any
resulting page state is returned.

The paired iPhone's Workspace Browser mirrors Mac-rendered snapshots, including localhost
pages. Agents use `browser_navigate` with the same local URL they use on the Mac; they do not
need to expose a development server on the LAN. The iPhone reader is full screen and read-only,
and the Mac retains navigation, cookies and interaction (see `docs/REMOTE_ACCESS.md`).
Its **Browse on iPhone** action opens a separate interactive browser. Public pages use the
system Safari presentation; local pages use a phone WebKit store and an owner-authorized CONNECT
capability restricted to the selected tab's loopback host and port. It forwards website traffic,
not browser state or Mac cookies. The Follow view suspends captures while this browser covers it.
The transport, lifetime, bounds and route limitations are documented in `docs/REMOTE_ACCESS.md`.
App-owned origin grants, sensitive-action confirmations and website-data clearing can also be
answered from the paired owner's iPhone in an automatic themed prompt over the open chat,
or in Workspace → Browser. `BrowserPermissionRequests`
owns each immutable question and its exact action labels; the Mac sheet and authenticated phone
settle that identity once. An unavailable remembered choice is refused by the host, not merely
hidden on the phone. Page leases and origin checks still run after approval. OS-owned prompts
(such as Keychain or macOS privacy permissions) remain on the Mac.

Camera and microphone use is separate from agent origin grants. The app declares the native
capture purpose strings and hardened-runtime entitlements in both build configurations (see
[`permissions.md`](permissions.md)). `BrowserViewController` leaves WebKit's media capture
permission delegate unimplemented, so WebKit uses its default **prompt** decision; it does not
automatically grant capture to an authorized agent or website. The secure-page media integration
test checks API exposure without requesting a device. Passing it does not establish compatibility
with a particular meeting service or verify an actual call.

The default browser identity preserves WebKit's platform and engine prefix and appends
`Version/<installed Safari version> Safari/605.1.15 Threading/<app version>` using
`WKWebViewConfiguration.applicationNameForUserAgent`. Meet rejected the bare WKWebView identity
but reached its pre-join screen with these Safari compatibility tokens on macOS 26.7.2.
The Safari bundle version is read once per process; if unavailable, only the Threading token
is appended. Explicit user-agent emulation still replaces the entire identity, and resetting
it restores the compatible default. This applies to ordinary tabs and contained popups, not
rendered documents. It does not imply that Safari-only APIs or screen sharing are supported.

Pending grants invalidate Workspace immediately, before the tool finishes, and publish an
owner-only permission notification without the requested URL or page details. The phone fetches
the question behind owner authentication, even before the first tab exists. POST decisions
revalidate current owner authority, session visibility and request identity on the main actor.
The existing mutation replay cache preserves a lost response without applying a grant twice.
Mac dismissal, phone answers, turn end, process exit and expiry share the same retirement path;
removal precedes callbacks, so dismissing the other presentation cannot turn an Allow into Deny.

Session entry, reconnect, foreground return, notification taps and Workspace events refresh the
phone prompt on both terminal and native conversation surfaces. One cancellable fetch per visible
session invalidation replaces polling. A revision rejects reads begun before a phone answer, and
an unsuccessful reply re-fetches the current request without retargeting the original decision.
Notification taps use the existing authenticated chat route; answered questions do not reappear.

This is deliberately host-only authorization UI. It retains at most eight requests per session
and 128 process-wide (normally one), exposes only the next question to iOS, and refuses overflow.
Question titles are capped at 512 UTF-8 bytes and bodies at 8 KiB before admission. Requests
expire after five minutes; deadlines are checked on settlement as well as by a suspended timer.
No polling, file work or per-frame scans are added. Cancellation clears the queue before callbacks
and does not briefly announce each cancelled successor.

Browser traces remain bounded diagnostics returned to the agent. They are not the user's execution
history. The [Execution Audit](execution-audit.md) records the exact structured browser tool calls,
results and permission decisions instead; its Browser split embeds this same live controller and
filters the ledger to Browser events.

**"Localhost" has to mean the loopback and nothing wider**, because `BrowserOrigin.isLocal` is
the one answer that skips the prompt outright — `hasBrowserAccess` returns true on it alone. It
was `host.hasPrefix("127.")`, and `127.` is a legal subdomain label: `127.evil.com` is an
ordinary domain anyone can register, and it read as this machine and was handed the browser's
signed-in state with no prompt at all. The octets are parsed now — four dotted, all plain ASCII
digits, all 0–255, the first exactly 127 — so a hostname cannot pass by looking like an address.
`.localhost` stays a *suffix* test on purpose: RFC 6761 reserves the whole TLD for the loopback,
so `sub.localhost` genuinely is this machine.

## What the grant prompt guarantees

The prompt is the whole of the security this feature offers: an agent reaching a signed-in
browser is stopped by one alert, and everything downstream trusts the answer. So the promises it
makes are listed here, each one enforced by something that fails rather than by care at the call
site. A change that cannot keep one of these is a change to the contract, not an implementation
detail.

**1. Nothing is guessed into existence.** An input that cannot be resolved to a page this browser
opens is refused; it is never rewritten until it looks like one. This is the rule that broke:
`normalizedURL` prefixed `https://` onto anything containing a dot, so an agent asking for
`file:///notes.html` produced `https://file:///notes.html` — whose *host* is the word `file` — and
the alert read "Allow the agent to use file?", about a host that does not exist. A scheme with no
host is now honoured or refused, never prefixed, which also keeps a local path out of the search
fallback. The port form still gets its prefix, because `example.com:8080/x` parses its own host as
a scheme — the test is on what follows the colon, not on the colon. A foreign scheme that *does*
carry a host (`ftp://files.example.com/x`) stays as written and dies at `BrowserOrigin`, so no
prompt is raised for it at all.

**2. The prompt names the exact page.** The title carries the host, because the host is what the
grant is keyed on; the body carries the URL that will load. A host alone cannot answer the
question — one host serves both an article and an account page. `BrowserOrigin.displayURL` cuts
from the tail at 120 characters so padding cannot push the origin off screen, drops Cc/Cf scalars
so a bidi override cannot visually reorder a host, and removes credentials: this is the one place
the shown string deliberately differs from the loaded string, because `https://example.com:pw@evil.example/`
is a page on evil.example that reads as example.com, and a password does not belong in an alert.
The true host is stated separately for exactly that reason.

**3. What was approved is what loads.** `authorizeBrowserTarget` hands back an
`ApprovedBrowserTarget` — a value whose initializer is private to the file that raises the prompt
— and `BrowserViewController.navigate(to:)` starts an agent navigation from nothing else. Before
that, the command authorized `normalizedURL(from: input)` and then navigated from `input`,
normalizing a second time on the far side of the user's answer: the same function ran twice, so
prompt and load agreed by coincidence. `check_architecture_boundaries.sh` fails the build on an
agent handler that navigates to anything but the approved value.

**4. The page cannot change under an open prompt.** Every command that acts on the current page
re-checks its lease (`browserPageLeaseIsCurrent`) or its document identity (`agentPageIdentity`)
after the decision returns, and fails with "retry against the page now on screen" rather than
acting on a page the user did not see. The browser is shared with the user, who can navigate it
while the sheet is up.

**5. A redirect is a new decision.** `finishBrowserNavigation` re-authorizes the *final* URL
before any page content is returned, so a granted origin that bounces to another one prompts
again instead of leaking the destination's content.

**6. Only two page identities skip the prompt without a user grant, and both are pinned by parse.** Loopback (see above) and
`about:blank` — the whole `about:` scheme used to qualify while the prompt described it as "this
blank page"; only the blank document does now.

**7. Every undecidable state is a refusal.** No origin, no lease, no page URL, a display string
that cannot be rebuilt without credentials, a decision provider that never answers — each ends in
denial or an error, never in an unprompted load.

**8. The prompt is raised over the window showing the page.** An alert about a page the user
cannot see is one they answer about something else, which is the same as not asking. So the
browser prompts — the origin grant, the sensitive-action confirmation, the site-data clear — take
their window from `SessionBrowserResolver.window(for:)` rather than from the app's main window,
and that answer comes from the **host** holding the browser (`SessionBrowserHosting.hostWindow`),
not from the browser's own `view.window`: a host installs only its active tab, so a browser
sitting behind another tab is in no window at all and would otherwise have sent its prompt
wherever the app considered primary. The main window remains the fallback when no host can be
named, and `ConfirmationAlert` stands the dialog alone, centred at modal-panel level, when there
is no window at all — a prompt with nowhere to attach is still answerable, never skipped. It is
not an app-modal session: that held the main queue until somebody answered
([`design-system.md`](design-system.md)). The host is asked only
when its view is already loaded, so answering "which window" never builds a pane for a session
nobody has opened.

**9. A frame's origin is asked about in its own right.** The page embedding a frame answers nothing
for it, and a grant for one document's origin is never spent on the document that replaced it. See
[Frames from other origins](#frames-from-other-origins).

`BrowserAgentBridge` reads the page into a compact accessibility-oriented snapshot. Interactive
elements receive stable `eN` refs kept in WebKit's isolated client world; click, hover, type,
drag, select, key and scroll tools prefer those refs over guessed CSS. Hover sends DOM
pointer/mouse events and mirrors page-readable `:hover` rules onto an isolated bridge attribute.
Snapshots are bounded, but a truncated result is recoverable: `browser_snapshot` accepts a stable
ref or deep selector as its scope and walks that subtree, including open shadow roots and
same-origin frames, instead of forcing every read to restart at the top of a large document.
Selectors used for a single target are strict across that same composed tree: zero or multiple
matches fail instead of silently choosing the first element. Mutating, wait, and element-screenshot
tools also accept a rerender-safe semantic locator using an exact accessibility role plus optional
name, an associated form label, or a test id. Semantic locators are resolved immediately before the
action, stay strict, and may opt into a case-insensitive name/label substring only when the result is
still unique.

Target reveal starts with `scrollIntoView` using `nearest` alignment on both axes, including each
same-origin frame. A control that is already visible must not move the page when an agent clicks,
types or checks it. Center alignment can scroll an `overflow:hidden` application shell, clipping
its heading and leaving the website displaced until a resize resets that shell. Keep scrolling
owned by WebKit and reveal offscreen controls with the minimum movement; do not repair this by
resetting native viewport geometry or the website's scroll position after an action. The existing
stability and hit-testing checks still decide whether the revealed target can receive the action.
WebKit rounds native scroll offsets to CSS pixels: a target positioned at a fractional coordinate
can remain 0.25–0.5 pixels beyond a viewport edge after nearest alignment. Check its resulting
rectangle and centre only a clipped axis whose target fits in that viewport; otherwise element
captures lose edge pixels and correctly report clipping. Fully visible and oversized axes retain
nearest alignment. This adds one rectangle read per target/frame, with no DOM scan, retained views,
timers or work in resize/scroll callbacks. The browser-host regression covers
click, type and checkbox interactions in hidden overflow, plus reaching an offscreen control;
its rendered state is part of `browser-responsive-review` evidence.

Drag sends both pointer/mouse gestures and the HTML drag/drop sequence, covering application
drag handles and standard drop zones without moving the user's cursor. WKWebView derives genuine
hover from the physical pointer even when given a synthetic AppKit event, and moving the user's
cursor is not an acceptable agent side effect. Native select controls expose a bounded option
list so the agent can choose an exact label or submitted value instead of synthesizing arrow keys.
`browser_fill_form` batches up to twenty-five editable, select, checkbox, radio, or switch targets
from one current snapshot. It resolves the complete ref/selector set and validates every requested
value kind before dispatching the first page event, including targets inside open shadow roots and
same-origin frames. Duplicate fields, read-only or disabled controls, invalid or disabled options,
file inputs, and password fields reject the batch without changing earlier fields. A rerender can
still detach a prevalidated target while the batch is running; that stops at the affected field and
reports how many earlier fields completed, since replaying page events to simulate rollback would be
less safe than reporting the partial result. The batch never opts into form submission, and its one
browser-level navigation guard blocks indirect `requestSubmit()` calls from input or change handlers.
Click sends pointer-down/up and mouse-down/up around activation, with bounded single/double and
left/right/middle variants; right clicks reach page context-menu handlers without opening native
browser chrome. For canvas, WebGL, maps, and similarly visual content without a semantic target,
`browser_click` also accepts one viewport-relative CSS-pixel x/y pair. Hit-testing descends through
open shadow roots and same-origin frames without moving the user's cursor, and crosses into a frame
from another origin once its origin is allowed; refs remain preferred because they survive layout
changes. Double submission and double file-input activation are
refused, and coordinate clicks cannot activate file selection. Screenshots are normalized to
CSS-pixel resolution, so their PNG coordinates map one-to-one to coordinate clicks even on Retina
displays. `browser_screenshot` can also isolate one current ref or deep selector. It scrolls that
target into view, waits for stable geometry, translates same-origin frame coordinates into the top
surface, and captures only the target's visible rectangle; if a frame or viewport clips an
oversized element, the result says so rather than implying the hidden pixels were captured.
Key presses focus an explicit target and send cancellable keydown/keypress/keyup events before
supplying the native defaults synthetic WebKit events lack: Tab and Shift-Tab traversal, Enter and
Space activation, select/radio movement, and stepped number/range changes. Page `preventDefault`
wins, Command/Control/Option combinations stay page-owned rather than invoking fallback actions,
and sequential focus crosses accessible same-origin frame boundaries in document order.

DOM focus is separate from the user's native keyboard focus. `callAsyncJavaScript` can make
WebKit ask its window to become first responder when a bridge action focuses a form control.
`BrowserHostingWindow` refuses that request before AppKit asks the current editor to resign;
refusing in `WKWebView.becomeFirstResponder` is too late and still drops the composer's focus.
The main window inherits this boundary and detached pane windows use it directly.
`BrowserExecutionActivity` holds a counted `BrowserKeyboardFocus` scope for each active page,
including nested actions, popups and rendering handoffs. Ordinary user clicks and key traversal
remain allowed during actual `ApplicationEventDispatchContext` dispatch, and the explicit
password takeover has a synchronous host-owned focus allowance. `NSApp.currentEvent` is not
proof of a user gesture: it remains populated after dispatch ends.

Browser appearance itself never focuses the address field. User commands, new-tab menus and
browser shortcuts request it explicitly; agent navigation, tab creation and reveal do not.
This is host-owned input routing, with no new customization surface. Bookkeeping is O(1) per
operation and retains only active page identities (normally one; overlapping pages/scopes are
the stress case). Each counted rendering entry owns its focus scope, so both final completion
and activity destruction retire it. A discarded completion must not leave a raw page identity
protected after that page dies: a later WebKit allocation can reuse the identity. Activity tests
cover destruction with nested work and an independent outstanding focus scope.
A focus request checks only its view ancestry, with no page/session scan,
timer, filesystem work or post-operation focus restoration. `BrowserAgentFocusTests` drives
the real tool coordinator and composer in a key panel; `BrowserKeyboardFocusTests` also checks
the shipping window classes, nested scope retirement, user dispatch and password handoff.

Browser waits poll bounded page text, exact/partial/regex URLs, document titles, captured network
responses, selector counts, or element conditions instead of relying on arbitrary sleeps. Element
waits use the same strict ref/selector/semantic-locator resolution and can check state, exact
non-password value or text, attribute presence/value, and focus. Every document-bound poll is tied
to one page identity and origin-authorized before its result is inspected; navigation during the
grant or evaluation retries against the replacement document, and the final snapshot is authorized
again before it is returned.
Checkable controls expose `checked`, `unchecked`, or `checked=mixed`; `browser_set_checked` is
idempotent and uses the page's own click behavior, so an already-correct control is never inverted.
Every mutating action returns a fresh snapshot. Snapshot traversal distinguishes a node's own
visible box from its descendants: zero-size portals, `display:contents`, and offscreen wrappers
still get traversed because fixed or absolutely positioned children can be visible. Hidden/ARIA-hidden
ancestors still prune their subtrees. Both document and viewport snapshots retain the same element,
time and output caps; walking children does not first materialize an unbounded sibling array.
`browser_history` gives the agent the same back, forward, reload, and reload-from-origin
affordances as the native chrome. The last uses public `WKWebView.reloadFromOrigin()` to perform
end-to-end revalidation with cache-validating conditionals when WebKit can, matching the current
page's navigation semantics without clearing the shared website data store or reconstructing a
possibly non-GET request. It is deliberately named `reload_from_origin`, not “ignore cache”:
Chrome DevTools can disable its page cache, but WebKit exposes no honest per-tab equivalent.
Every history action resolves and authorizes the destination before moving, refuses if the shared
history changed while a grant sheet was open, and authorizes the final URL again after redirects.
`browser_navigate` and document-changing `browser_history` actions accept `wait_until=commit`,
`domcontentloaded`, or `load`, with full load as the backward-compatible default. Commit comes
from WebKit's main-frame navigation delegate; DOMContentLoaded comes from a main-frame-only user
script and message handler in WebKit's isolated client world, so page JavaScript cannot forge or
suppress it. Earlier readiness still passes through the same final-origin authorization before
returning partial page state. There is deliberately no `networkidle`: pages commonly keep useful
background connections open, and agents can express the actual condition with `browser_wait`.
`browser_stop` uses public `WKWebView.stopLoading()` to cancel every outstanding resource for the
active page while keeping its committed document, history, cookies, and tab alive. It is
idempotent and returns a fresh snapshot even when the page was already idle, so an agent can
recover from a streaming or hung load without guessing whether cancellation raced completion.
The current URL is captured before the origin grant and compared again before stopping; the final
origin is authorized once more before partially rendered page data is returned. The native reload
button mirrors ordinary browser chrome by becoming a visible Stop control while WebKit is loading.
`target=_blank` and `window.open` use a bounded in-surface `WKWebView` stack rather than being
rebuilt as a GET in the opener. That preserves the original request plus `window.opener`,
`postMessage`, and `window.close` for OAuth and account-linking flows. The visible pop-up has an
explicit close control; Back closes it and returns to its live opener when it has no own history.
Only the active page may add another pop-up, so a hidden opener cannot take the surface back.
`browser_tabs` manages up to eight independent `BrowserViewController`s per session. Each keeps
its own page, history, pop-up stack, responsive viewport, color scheme, CSS media type, User-Agent,
console, and network buffers. A shared context uses a named WebKit website data store keyed by
the owning `ProjectID`, so cookies, caches, local storage, IndexedDB and service workers are shared
across that project's tabs and sessions, including the panel, drawer, detached windows and audit
browser. Projects never share website state. The owning project is resolved before controller
creation, rather than from the currently selected session or execution checkout. A durable chat
move emits `SessionProjectDidChange` for every changed session, including side chats. Shared
browsers switch to the destination profile and retire their old documents, pop-ups and page
diagnostics; they do not replay the old page's request. The source project's website data remains
in its own profile. Private tabs retain their independent ephemeral stores. WebKit restores
the same named profile after relaunch on macOS 14+. On macOS 13, which supports only one persistent
store, project state is shared in memory while a project browser remains alive. A browser without
a known project receives a unique in-memory store and never the app-wide default. WebKit's
reserved all-zero profile identifier also uses project-shared memory, avoiding its Objective-C
exception. Existing global
website data is not copied into project profiles; users sign in once per project.
`BrowserWebsiteDataStores` performs O(1) keyed lookups on explicit browser creation, with weak
store references so it retains no inactive WebKit profiles (normally a handful of active projects;
stress: 1,000 project identities). No project enumeration or filesystem work is added to layout,
navigation or streaming callbacks. WebKit owns profile persistence. This isolation is host-owned;
themes and extension presentations cannot choose a different profile or read website data.
A private context owns one unique non-persistent store and shares
no cookies with the signed-in browser or another private tab. Private tabs and even their URLs are
runtime-only and excluded from panel persistence. The agent addresses tabs by browser-local index
or stable tab id. The most recently selected browser remains the browser-tool target when an image
or document temporarily takes the panel, which matters because showing a browser screenshot itself
creates an image tab. A blank shared browser is not persisted, and live browsers are never silently
evicted at the cap. Listing tabs never prompts and withholds a browser's page-controlled title and
URL until that origin has already been allowed; the generic panel-tab list applies the same
boundary. The panel's `+` menu creates shared and private browser tabs at the same cap, so control is
symmetric for the user and agent.
Remote Access treats the Mac browser as the sole navigation and interaction owner. A successful
agent `browser_navigate`, history move, or new-tab action emits an owner-only Workspace activity
with a stable id; the paired iPhone records whether that id has been seen on that device and shows
one ambient Workspace badge instead of navigating. Lower-level interaction mutations emit an
invalidation without a new activity id, so a visible read-only follow view refreshes without
animating the badge for every click or scroll. The follow route fetches bounded metadata and a PNG
of only the currently visible shared tab on demand. It does not construct a second `WKWebView`,
send input back to WebKit, or run a continuous pixel stream. Because the pixels are the Mac's, a
page on the Mac's own `localhost` previews like any other: the phone never resolves the tab's
URL for the preview, and shows it as text rather than a link. Page titles are bounded, URLs use the
same redactor as other remote diagnostics, and private tabs expose only a generic placeholder
with no preview. A link menu beside the displayed address lets the owner open the page in the
iPhone's browser, share its URL, or copy it to the device-local pasteboard. An exact URL is
fetched only for that explicit action through a separate owner-only route, never included in
Workspace metadata or the activity feed. The host resolves the requested tab again at action
time and offers only a current HTTP(S) URL from a shared tab; a private tab, closed tab, or
unsupported URL fails without disclosure. The phone's browser has its own cookies and network
reachability, so this action does not change the Mac-owned follow preview. The toolbar badge
stays wholly inside the account disc: `UINavigationBar` clips a
menu label to its own bounds, so a decorative overhang is shaved rather than granted more room.
Opening that menu carries the same state onto its Workspace action as the same ringed activity
dot. The action keeps the stable, one-line Workspace name; activity remains in its VoiceOver label
instead of turning a transient state into visible prose. Both REST reads and WebSocket activity
require paired owner scope.
`browser_storage clear_site_data` removes the active site's WebKit-owned cookies, caches, storage,
IndexedDB, and service-worker data only after a separate app-owned confirmation. An origin grant,
including an "always allow" grant, never implies permission to delete signed-in state. The
confirmation is bound to the exact tab and document; a page or tab switch cancels before removal.
Once removal begins, it retains that exact website data store across WebKit's asynchronous record
fetch, so a concurrent project move cannot retarget clearing to the destination's profile.
A private tab clears its entire unique store. A shared tab filters site-level data records only
within its project's profile to the active host or the parent record WebKit grouped it under,
and tells the user that related
subdomains may therefore be signed out. Clearing does not implicitly reload or reconstruct the
current request. The completion also waits for matching cookies to be deleted from that captured
store: a cookie written immediately before clearing may not yet appear in WebKit's site records.

**Browser sizing belongs to the user.** Ordinary browsing, sign-in, page interaction and screenshots
use the pane or window as sized, preserving any viewport the user selected. Agents must not set a
standard desktop resolution or reset sizing as routine setup. A size change is appropriate when
the user requests it or a specific responsive or visual test needs exact dimensions. Temporary
tests restore the prior sizing, preserving later user changes; a user-requested size remains in
place. The navigation and screenshot tool descriptions state the default at their entry points,
and the resize description and receipt state the temporary-test restoration contract. Each resize
receipt reports whether the prior viewport filled its host or had exact dimensions, so restoration
does not replace a pre-existing user preset with automatic sizing.

`browser_resize` gives the active browser an exact per-tab CSS-pixel viewport for responsive
testing. It does not resize Threading's window: the fixed-size `WKWebView` sits in a pannable outer
scroll view, so media queries, viewport units, semantic geometry, interactions, and screenshots
all agree while the user can still inspect a desktop viewport inside a narrow panel. The native
device toolbar and `browser_resize` update this same state; neither keeps a second visual-only
size. An agent resize opens that toolbar, and an agent reset closes it: a short exact viewport can
leave canvas below itself, so the dimensions and the visible close/reset route must stay beside the
state that would otherwise look like a failed WebKit fill. The toolbar offers editable dimensions,
rotation, and named desktop, tablet, foldable, and phone viewport presets. It folds its label and
preset picker into the browser overflow as space shrinks. Closing the toolbar resets the page to the
host, omitting both tool dimensions does the same, and navigation and pop-ups inherit the active
size. Presets describe CSS viewport dimensions only: they do not imply touch, device scale, mobile
identity, or a different browser engine. The override is deliberately runtime-only testing state.
A viewport narrower than its host is centred across the spare width like a device preview, but its
document origin stays against the top edge; spare height follows below it. Centring a short viewport
vertically detached the page from the address bar and made the ordinary page look like two failed
black render bands.

WebKit owns document scrolling, including elastic overscroll. The outer canvas enables its
scrollers only for an explicit responsive viewport and has no elasticity of its own. Layout
constrains its retained pan offset to the current canvas range. `BrowserViewportClipView` also
enforces the range at the scroll boundary: automatic sizing accepts only the zero origin, while
an explicit responsive viewport permits the document's actual pan range. `NSClipView.scroll(to:)`
does not constrain its argument or call `setBoundsOrigin`, and changing that origin need not
schedule controller layout. A layout-only repair therefore left the page clipped indefinitely;
tests that forced layout immediately after scrolling concealed it. Both native entry points are
covered without requesting a repair pass, including the live page and its own scroll position.
Filling the host has no outer panning range, while an oversized responsive viewport keeps every
still-valid offset. Resizing or rehosting therefore cannot leave the whole page shifted outside
its pane, and correcting the
canvas never resets the website's own scroll position or the selected CSS dimensions. This is
host-owned geometry, independent of theme or extension presentation. Each layout adds only
constant-time range arithmetic; it neither inspects the DOM nor scales with page content.
The scroll boundary owns one clip per browser and does O(1) geometry work at gesture frequency.
`BrowserViewportLayoutTests.testAutomaticViewportRejectsNativeScrollBursts`, enabled with
`THREADING_BROWSER_VIEWPORT_STRESS=1`, exercises three batches of 2,000 native origin requests
through the production browser, excluding fixture creation from the measured phase.

The native address field is content before it is an input. At rest the URL draws directly on the
browser strip with no permanent field silhouette; pointer hover raises a `controlHover` plate over
the field's unchanged frame, and editing restores the ordinary themed well, focus ring, field editor,
selection, input methods and undo. Keeping this as `ThemedTextField.SurfacePresentation` data means
the browser changes only the chrome around AppKit's editor rather than building a second address
control or shrinking the target when its plate disappears. The responsive strip can move the field
when controls fold, so its hover is revalidated whenever its tracking area is rebuilt.

Cmd+R is scoped to the browser's page, native chrome, and selected tab header. A tab press keeps
keyboard focus on `ThemedTabItemView`, which is a sibling of the browser content rather than its
descendant. Each host therefore assigns that selected chip as the browser scope's additional
keyboard focus owner. The reference is weak and must belong to the same window; panel, drawer,
and detached-window rendering update it when the browser moves. Other tabs and composer focus
keep the app's Rename Session binding. Matching visits only the focused view's ancestry and one
related control, independent of page size and retained tab/session counts; no event monitor or
focus transfer is added. Shortcut routing and navigation remain host-owned when a tab header's
presentation is customized.

Cmd+T follows the same scope and takes it from the Terminal command: it opens a shared browser
beside the focused one and moves the keyboard to the new address field. Only the host knows its
strip, so each host's render sets `openNewTab` beside the focus owner. The panel, drawer and
detached window add a tab there under the session-wide browser cap, and beep at it rather than
evict a live browser. The standalone browser has no strip, so it opens another window.

`browser_emulate` applies public per-view WebKit conditions to the active tab. `NSAppearance`
makes `prefers-color-scheme`, matchMedia, rendered pixels, and screenshots agree without changing
Threading's window or global appearance; `WKWebView.customUserAgent` changes JavaScript identity and
future HTTP requests without rewriting request headers in app code; and `WKWebView.mediaType`
switches CSS, matchMedia, rendered pixels, and screenshots between screen and print. Dark, light,
screen, print, auto, and the bounded custom User-Agent are per-tab runtime-only conditions;
navigation and pop-ups inherit them. Separate visible controls return appearance, CSS media, and
User-Agent to WebKit defaults, while an empty `user_agent` resets it through the tool. A User-Agent
change deliberately does not reload: the agent uses `browser_history reload` when server-rendered
branching must be fetched again, avoiding an implicit repeat of the current request. Resize and
emulation changes run under the browser-level navigation guard because page handlers, including
matchMedia listeners, can indirectly submit a form, then reuse the normal final-origin
authorization before page state is returned.

`browser_capabilities` is the honest boundary around those features. It returns a versioned,
machine-readable backend matrix without reading page-controlled content or asking for an origin
grant. The in-app WebKit backend explicitly reports locale, time zone, geolocation, permission,
offline, network-condition, touch/mobile, device-scale, reduced-motion, forced-colors,
request/response interception, engine selection, and per-tab cache disabling as unsupported.
Those conditions remain the host's real conditions; they are never approximated with page scripts,
request-header rewriting, or misleading names. Agents can therefore choose a separate isolated
automation backend when a test actually depends on one of them.

`browser_run_isolated` is that separate backend, not a replacement for the visible browser. One
call launches a locally installed Python Playwright runtime, creates a fresh non-persistent
Chromium, Firefox, or Playwright-WebKit context, runs at most fifty strict semantic/CSS steps, and
closes both context and browser. It can honestly emulate viewport, locale, time zone, geolocation,
permissions, offline state, touch/mobile behavior, scale factor, colour/media preferences, and
User-Agent. It never imports the in-app browser's cookies, credentials, storage, history, or
certificate state; downloads, password fills, arbitrary JavaScript, a persistent profile of its
own, and network interception are deliberately absent from *this* backend, which is what makes
its "nothing authenticated is reachable" promise checkable. The app bundles only its small audited
bridge, not Playwright's hundreds of megabytes of version-coupled browsers. If the local package
or matching browser binary is absent the tool returns the exact install command and does not
download anything implicitly. Optional final screenshots are size-bounded, cached with the
existing rolling browser artifacts, and can be returned as an MCP image.

Chromium runs use the installed stable Chrome channel with `chromium_sandbox=True`, including
the persistent attached path. They never fall back to Playwright's downloaded Chromium or retry
without the sandbox. Chrome receives security updates independently of the Playwright package;
each one-shot run starts a new process, so an already-running old Chrome cannot be reused.
Firefox and WebKit retain their engine-specific local binaries. An isolated context separates
browser state; it is not an OS boundary for the Python helper or the agent's other tools.

The subprocess boundary returns a typed two-case outcome: success owns the formatted result and
optional screenshot, while failure owns only an actionable diagnostic. A boolean beside nullable
payloads is deliberately avoided here, so callers cannot treat failure text as page output or
forward a screenshot from a failed run.

## Frames from other origins

The bridge runs in the main frame, and from there the same-origin policy stops at a frame from
another origin: `contentDocument` is null, so its content is not in any snapshot, selector or
hit test. An agent that had to work in Stripe's support chat, which is an iframe from
`support-conversations.stripe.com` on `support.stripe.com`, could only read it from screenshots. Worse,
the tools said otherwise. A click was dispatched at the `<iframe>` element and reported as
`Clicked iframe`; a key and a scroll did the same. None of it reached the frame's document, and the
agent told the user it could click there. A local page with a frame that logged what it received
measured zero events from all three, and a click on a real "View 5 sources" row changed nothing.

**A frame's origin is asked about in its own right.** This is guarantee 9 above, and everything
below serves it. The page embedding a frame answers nothing on its behalf, so a frame gets the same
question `browser_navigate` would raise for its origin, through the same `authorizeBrowserAccess`
and the same stores. It follows that loopback frames need no answer, as loopback pages do not, and
that the check repeats on every use of a ref, since a grant can be revoked after the ref was issued.

**That check has one door.** `callAgentScript` asks before it delivers anything to a frame, so no
tool can forget it, and no tool command knows frames exist. The first version threaded a `ref:`
through `withAuthorizedBrowser` at every call site, which grew `AgentToolCoordinator` past its
ratchet and left a new tool one omitted argument away from skipping the question. Now
`withAuthorizedBrowser` hands the browser one closure through `beginAgentFrameAccess`, and a
browser given none refuses. A wait polls through the same closure with no purpose, which reports the
answer already given and cannot raise a sheet from a poll.

**Entry is explicit, and nothing folds in by itself.** A frame shows as `frame=opaque` with a ref and
the origin its `src` declares, which is labelled as a claim because the page wrote it. Scoping
`browser_snapshot` to that ref, or to a selector resolving to it, is how an agent asks to go inside,
and an x/y click or a key aimed there asks too. Folding granted frames into every snapshot was the
obvious design and is deliberately not this one: a page can hold hundreds of frames, one chat-wide
grant would then pour every advert on the page into every result, and each of those is page-authored
text an agent reads as untrusted input. So a plain snapshot posts nothing, waits for nothing and raises
no prompt, on any page. An action's result shows the frame it happened in; a wait for text searches the
frames this tab entered, and says when it could not look in the others.

**A probe identifies the frame, because nothing else can.** `callAsyncJavaScript(in:)` needs a
`WKFrameInfo`, and the public API hands one out only with a message from that frame, with no way to
map it to an element. `window[i]` looked like the answer and is not: measured here, it returns -1 for
a frame in a shadow root, because those are not in the indexed list. So the parent posts a nonce at the
element's `contentWindow`, and `frameProbeListener` in the frame's isolated world replies with its
handle. Three properties were measured rather than assumed:

- **The page never sees a probe.** The listener is installed at document start, ahead of anything the
  page can add, and stops the event. A page listener logged nothing during an entry, and the same
  listener did log an ordinary message, so that silence means something. The nonce therefore stays
  unknown to page script, and native code only accepts a nonce it issued.
- **A page's messages are not touched.** A probe always transfers one port, so `ports` is read first and
  `data` is left alone for everything else. Reading `data` would clone each message into this world, and
  a page streaming through `postMessage` would pay for a listener with nothing to do. A page's transferred
  `ArrayBuffer` arrives whole, including on a message that does carry a port.
- **It runs in sandboxed frames that allow scripts**, and not in those that do not, which simply never
  answer. That timeout is `frameProbeTimeout`, spent only on an explicit entry.

**The handle names the frame, not its document.** Measured: a `WKFrameInfo` kept across a navigation
runs in whatever loaded next, and fails with `javaScriptInvalidFrameTarget` only once the frame is removed.
Unchecked, a grant for one origin would be spent on the origin that replaced it. So each document mints a
token in its isolated world at document start, the registry records it, and `frameDocumentGuard` is prepended
to every routed script and compares it at delivery, which page script cannot reach and a navigation
cannot race. A frame that navigated answers with "take a new snapshot", and re-entering it asks about
wherever it is now.

**WebKit's origin outranks the document's.** `WKFrameInfo.securityOrigin` must agree with the document's
URL or the frame is refused. A sandboxed document has an opaque security origin and is named by its URL,
because its content still came from there. An `about:srcdoc` has neither, so there is nothing a prompt could
name and the agent cannot enter it.

**Refs carry the frame, so routing lives in one place.** A ref minted inside frame 1 is `f1e3`, and
`callAgentScript` reads the ref it was given and delivers the script to that document. Every target tool
gained frames without knowing they exist. Frame ids are never reused in a tab, so a ref from an earlier page
cannot name a later frame. **Selectors and locators stop at the boundary**, deliberately: they are strict
across the composed tree, and keeping that promise across documents would mean querying every granted frame
on every action. A miss says how many frames it did not search and points at refs instead.

**The refusals are the other half of the fix.** `actionabilityIssue` refuses an opaque frame, so click, hover,
drag and the rest stop rather than dispatch at the element. Key presses and scrolls return a `frameBoundary`
before dispatching anything, because there the frame is where the action belongs: `crossingFrames` asks for its
origin and sends the same action inside. A click's x/y descends the same way in `agentLandPoint`, carrying the
point through each frame's own hit test. `browser_scroll` also reports `Nothing scrolled` when no position changed, and without a
target it falls back to the scroller at the viewport's centre, since widgets commonly keep their document still
and scroll an inner list that has no ref to aim at.

**Boxes stay in page coordinates.** A frame cannot say where it is, since its `frameElement` is null, so
`framePlacement` asks the document holding the element and `BrowserFramePlacement` composes that through every
frame above. Without a placement a snapshot drops its boxes rather than let frame coordinates read as page
ones. Before an action the same walk reveals the frame, because a reveal inside it stops there: measured, a
`scrollIntoView` in a cross-origin frame moved the frame to 918 and left the page at 0. It also checks the page
has not drawn something over the frame, which hit-testing inside the frame cannot see.

**What stays out of a frame.** Password fields keep their takeover. Stored sign-ins are refused before any secret
is read, because `fillCredentials` compares origins only after its arguments have already crossed, and a frame
ref must not carry one anywhere. The form-submission guard is browser-level and already covered subframes, and the
confirmation names the frame's origin, so a remembered approval is scoped to the site receiving the submission.
`value=` is redacted for `autocomplete="cc-*"` fields, on any page: a payment frame is built to keep those from
its embedder, and a grant should not undo that for text an agent gets back. **A screenshot remains a residual
channel**, as it already was: a frame's pixels are part of the page's, and were always captured under the page's
grant.

**Limits.** Events are untrusted, as they are everywhere in this bridge, so a widget checking `isTrusted` can still
ignore them. `<frame>` and `<object>` are not walked. The network capture and the accessibility audit still treat
these frames as opaque, and say so.

**Scaling contract.** Frames per page: expected under ten, stress in the hundreds. Nothing is proportional to them.
A plain snapshot does one extra `tagName` comparison per visited element, already bounded by its work budget. An
entry is one probe to one frame. A routed action adds one round trip per level of nesting, capped at
`maximumFrameDepth`. A polling text wait visits only entered frames, capped at `maximumEnteredFrames`, and the
registry is emptied when the main frame commits. `frameProbeListener` costs one integer comparison per message.

## Attached Chrome

`browser_attach_chrome` is the third backend, for the one job neither of the others can do: work
that genuinely needs the user's own signed-in session, a browser extension, or a passkey. It
launches a persistent Playwright context, headful, against **a Chrome profile of Threading's own**
under `~/Library/Application Support/Threading/ChromeAutomationProfile` — set up from Settings ▸
Tools, where the user signs in once and installs their password manager's extension.

Not the user's everyday profile, and not by choice. Since Chrome 136 (May 2025) Chrome refuses
`--remote-debugging-port` and `--remote-debugging-pipe` against the default user-data directory,
precisely to stop tools — and infostealers — driving the profile that holds a person's sessions.
Playwright's persistent-context launch speaks CDP too, so no transport reaches the everyday
profile on current Chrome. "Signed into what Chrome is signed into" therefore softens honestly to
"signed in once, kept". What it buys is exactly what a `WKWebView` cannot have: the 1Password
extension's ⌘\ recognises the domain, fills both fields, and the whole sign-in reduces to one
Touch ID — with no plaintext ever crossing into Threading, because Threading is not in that path
at all.

Threading still reads no cookie, no Keychain item, and no credential. Chrome's own "Chrome Safe
Storage" key never leaves Chrome; device-bound tokens and passkeys keep working because this is
real Chrome. Password fields are refused here as everywhere, so the intended shape of a run is:
navigate to the sign-in page, then `wait_for` a post-sign-in element while the user fills it
themselves.

The fence is an **origin allowlist granted before the browser launches**. The bridge is a one-shot
batch subprocess — it executes up to fifty steps and exits, with nothing to call back into the app
mid-run — so it cannot ask the way the live browser asks per read. Every origin in
`allowed_origins` therefore goes through the same `authorizeBrowserAccess` once/always/deny sheet
the WKWebView browser uses, one at a time, before Chrome opens; a single deny refuses the whole
run rather than quietly running a shorter one. A step-at-a-time grant bridge, which would match
the live browser's per-read semantics exactly, is the documented upgrade path.

Inside the bridge the same list is enforced three ways: before every step, on every main-frame
navigation, and on every new page through `context.on("page")`, which closes an out-of-allowlist
pop-up and reports it identically. A `goto` is checked against its *target* before the request is
sent, so a disallowed host never receives one; a redirect into a disallowed origin is caught by
the navigation watcher, which is the only moment it can be known. A violation stops the run,
closes the context, and returns a structured result naming the origin and the step index — and
the violating step's own result is never appended, so nothing about that page reaches the agent.
Origins compare as exact `BrowserOrigin.key` strings on both sides, which is why two loopback
servers on the same host are two different origins rather than one.

The isolated and attached paths are deliberately two functions in the bridge and two argument
types in Swift. Their promises are opposites, and the way to keep a promise like "nothing
authenticated is reachable" is to not add a flag to the function that makes it. `browser_capabilities`
lists all three backends, and reports the attached one as `chrome_missing`, `profile_not_set_up`,
`runtime_missing`, or `available`, so an agent can find out before it asks. One profile directory
is one Chrome, so a run while the setup window is open fails on Chrome's `SingletonLock`; that is
detected and said in plain words rather than fought. The profile lives under Threading's own
Application Support directory, so Reset Everything moves it aside with the rest of the app's
state.
Page-world user scripts capture console/error output and network metadata, because isolated-world
wrappers cannot see calls made through the page's own `console`, `fetch`, or XHR. Network capture
defaults to metadata only, and sensitive query values are redacted before they can leave the
browser controller. `BrowserNetworkCaptureSettings` owns four independent, persistent host-only
opt-ins for request/response headers and bodies, presented as fixed virtual rows in Settings ▸
Tools ▸ Browser Network Capture. `browser_capabilities` exposes current options;
`browser_network(configuration: true)` adds scope, limits and the settings destination.
`request_capture` proposes a partial change through an owner-confirmed browser permission request.
Approval applies the exact proposal only if the prior settings remain current. Website access
alone cannot change capture policy. Themes and extensions cannot choose capture authority.

Capture is limited to main-frame fetch/XHR page-visible headers and bounded text bodies. WebKit
does not supply document/resource bodies or wire headers; opaque cross-origin frames, binary
payloads and streaming responses stay excluded. Sensitive headers are masked again at the native
boundary, and agent output uses the existing filled-secret scrubber. Page-supplied payloads remain
untrusted data. Response clones preserve the page's original response and are read outside its
fetch promise, with four concurrent reads, 8 KiB/64-chunk limits and a one-second deadline. XHR
captures text responses only. Disabling/changing policy updates live pages and future user scripts
without reloading and clears payloads. A generation check rejects in-flight details from old policy;
document navigation, buffer clearing and project moves retire the owning tab's payloads.
`BrowserNetworkPayloadBuffer` has a process-wide 64-record cap (normally 10–20) so the payload
budget does not multiply by retained chats and tabs. Each record bounds headers and both bodies;
metadata retains its existing 300-entry cap per tab. `include_details` returns at most five recent
requests, with a 64 KiB output cap and `request_id` for one request. Payloads are runtime-only;
authorized tool results follow ordinary execution-audit persistence. Trace and visual-baseline
diagnostics continue to contain only metadata. A capture-phase resource-error
listener supplies metadata-only failures for images, scripts, stylesheets, and media that never
produce a usable Performance Resource Timing entry.
`browser_performance` complements those event buffers with a bounded, current-document Web
Performance summary: navigation milestones, paint timing, buffered LCP/layout-shift/long-task
observations when WebKit exposes them, aggregate resource sizes, and only the slowest requested
resources. Resource URLs cross the bridge only to be redacted before agent output; raw traces,
headers, bodies, credentials, and external field-data lookups remain outside the browser boundary.
Because buffered observers complete asynchronously, the tool authorizes the final origin again and
rejects the result if navigation changed the document while it was being measured.
`browser_trace` provides a separate, opt-in per-tab diagnostic timeline. It records only bounded
tool names, structural target kinds, success/error, duration, navigation phases, and
method/status/kind network metadata. It deliberately omits URLs, selectors, locator names, page
text, field values, console text, screenshots, bodies, headers, cookies, and credentials. The
oldest entry is dropped beyond 500 events; traces are runtime-only until explicitly exported as
one of four rolling JSON artifacts in the session cache.
`browser_visual_compare` captures the same CSS-pixel viewport, bounded full page, or strict element
scope as `browser_screenshot`, then compares it with a caller-supplied PNG baseline using a bounded
per-channel threshold and changed-pixel ratio. It saves rolling actual and diff PNG artifacts;
pixel mismatch is a successful comparison result, while invalid baselines, over-limit images,
stale documents, or denied final-origin access are tool errors. Dimensions must match—images are
never silently stretched into a pass—and a mismatch can be displayed in the panel and returned as
an MCP image block.
`browser_accessibility_audit` gives the agent a bounded development-time semantic check without
pretending WebKit contains Lighthouse. It walks visible content in the document, open shadow roots,
and same-origin frames, reporting stable refs for missing accessible names and image alternatives,
untitled frames, broken label references, duplicate ids, positive tab order, and heading jumps.
Both issue count and visited element count are capped; cross-origin frames are counted but remain
opaque. It returns no field values or browser state, labels its result as untrusted page data,
reauthorizes the final origin, and refuses a report if the page navigated during inspection.

Page text is labelled as untrusted external data in every snapshot and in the MCP instructions.
That warning comes before the page title and URL, which are themselves page-controlled; titles
are collapsed to one bounded line and credential-shaped URL parts are redacted. Console, network,
and CSS-query output carry the same boundary in their own results.

User annotations take the opposite trust path. A themed native overlay above the active WebKit
surface owns numbered pins and note text keyed to the page URL without its fragment. It declines
hit testing outside annotation mode except on the pending Send button, so visible pins cannot
block the page or agent actions.
Scroll observation and weak iframe target anchors run in WebKit's isolated client world; no note text is injected
into the DOM or exposed to page JavaScript. `browser_annotations` returns the current authorized
page's notes separately from the untrusted DOM snapshot, with explicit `user_authored` provenance,
page-derived element path/role/name when available, and document-space CSS-pixel coordinates.
The Send batch carries the same element hints before each user's note. A path uses bounded CSS steps;
`::frame` and `::shadow` mark boundaries that are not themselves CSS selector syntax. The path is a
source-finding hint, not a promise that a later rerender still contains that node. Coordinate fallback
remains for visual or inaccessible targets. The agent cannot create, edit, or delete notes. Annotation
mode ends on navigation, while notes remain runtime-only for a later visit to the same page URL.

The mode itself is stated on the browser surface rather than only on the control that started it:
an accent frame around the viewport and an accent badge in its bottom-left corner, both drawn by
the overlay and both gone the moment the mode ends. Deliberately a frame and not a wash — a tint
over the whole page would recolour the very thing the user opened annotation mode to look at.

While that mode is on, the overlay also outlines and names the component under the pointer, because
a crosshair over live content says where a pin will land and nothing about *what* it will be read
as. The overlay resolves nothing itself: it reports pointer movement, and the browser answers with
one bounded read of the page — the box in top-level viewport CSS pixels plus a role and accessible
name. Ordinary picking promotes to the nearest semantic control, text element or test-id
within 32 ancestors; Option keeps the deepest hit in an open shadow root or accessible frame.
Existing snapshot refs never influence that choice and the probe mints no refs, so agent activity
cannot change what hovering selects. Frame descent composes the scale, border and translation of
axis-aligned nested iframes; frame borders remain frame targets. Cross-origin frames and closed
shadow roots remain opaque. Rotated/skewed frame geometry is not supported.

Everything returned is page-authored and stays separate from the user-authored annotation note.
Labels inspect at most 128 DOM nodes per text source, eight ARIA label references and 80 output
characters, and never read form values. This avoids a whole-subtree `innerText` layout/read on
every movement. One probe runs at a time with only the newest pointer position queued, and a
revision rejects outdated answers, including changes to precision at a stationary pointer.
Scroll and resize in the main document, nested containers and child frames refresh the target.
During the original application dispatch of a native wheel event, the overlay alone declines hit
testing. AppKit therefore chooses WebKit once and keeps its stable recipient through momentum; no
event is replayed and annotation mode keeps keyboard focus so Option and Escape work before the
first pin. A dispatch-scoped context brackets only `NSApplication.sendEvent`, because AppKit's
`currentEvent` remains the last dequeued event afterward and would make later pointer or
accessibility hit tests pass through by mistake. The clicked document position and page key are captured before the native inline editor opens,
so movement while typing cannot relocate or reassign the note. One editor sits beside the selected
pin, clamped inside the viewport without resizing WebKit or running a modal loop. Enter/Save commits;
Escape/close cancels only that draft. Selecting another pin, leaving annotation mode, navigation,
or changing the active pop-up saves nonempty text against the captured page before dismissing.
Enter also updates a browser-local pending batch and its constant-size **Send (n)** button.
Command-Return (including keypad Enter) saves the active draft and sends that batch through
`SessionMessageDelivery` to the session assigned by the creating pane, detached host or audit
host. The shortcut is scoped to annotation/editor/button focus, so it does not intercept page or
address-field input. Notes from earlier pages in this browser tab retain their captured URL and
coordinates. Native delivery uses the normal outbox; terminal delivery waits for its receipt.
Only accepted revisions leave the pending batch, never the page's pins. Refusal or unconfirmed
terminal delivery leaves the batch available with an explanatory sheet. A second send cannot
race an in-flight receipt, and edits made during delivery remain pending.

The panel's browser factory assigns its owning session to annotation delivery as well as baseline
capture; a browser with no annotation owner must refuse delivery. The UI journey covers the
factory-created browser so a correctly wired detached host cannot hide a missing panel assignment.

The send surface remains host-only: session routing, submission, note provenance, and pending
revision ownership cannot be replaced by an extension. Expected batches are 5–10 notes, with
200 as the existing stress cardinality. Count refresh is O(1), commit updates one pending value,
and repeated geometry updates do not reset button layout. Submission snapshots value state,
formats note text off-main, and creates no per-note UI. The button uses the editor’s opaque ground so outlined theme styles remain readable over
arbitrary pages, and editor placement reserves space above it. No screenshots or page DOM dumps
are collected by Send; its payload is the user's notes with their captured page/element/coordinate
anchors. Element hints are page-derived and labelled separately from the user's text.

Empty new drafts are discarded; unfinished text never enters `browser_annotations`. Editing and
deleting existing notes use stable IDs rather than array positions. Deletion removes both the
page pin and its pending/sent revision bookkeeping, so deleted text cannot enter a later send.
Focus returns to the canvas
when the editor owned it; closing the editor never steals focus from another control.

An iframe note also captures a weak target and the clicked fraction of its bounding box in the
isolated client world. It composes up to 12 frame borders, scales and viewport translations when
resolving the pin, so inner-frame/container scrolling, page zoom and frame movement keep the pin
on its content. Open shadow roots inside accessible frames use the same hit test. Each containing
frame clips its pin; occluded, detached or replaced targets hide the marker without deleting the
native note. A live editor follows its visible pin and stays reachable when the pin is clipped.
Agent coordinates resolve to the current top-document CSS pixels; an unavailable target retains
its last saved coordinates. Cross-origin/sandboxed frames are opaque regions anchored to the frame
element itself, so their internal scrolling cannot be followed. No child DOM or note text crosses
that origin boundary. Ordinary top-page notes keep document coordinates. Anchors are runtime-only:
a main-document navigation discards live geometry, and a later visit retains the saved position.

Geometry refresh is O(notes × frame depth), expected 5–10 notes and stress-tested at 200, with no
DOM/frame enumeration. Scroll/resize and mutations in documents containing an anchored target or
one of its frames share a requestAnimationFrame invalidation, with one event-triggered 100 ms
fallback when an occluded renderer suspends animation frames; the native bridge keeps one geometry
batch in flight and one pending invalidation. The geometry batch reads layout without waiting for
new paint frames, which may also be suspended while the renderer is occluded. The mutation callback
never walks its record list.
Deleting/cancelling the last anchored note releases its weak handles and disconnects observation.
Page identity rejects late replies; UUID tokens prevent a cancelled draft from attaching to the
next draft that reuses its numeric pin ID.

The overlay and inline editor remain deliberately host-only: Threading owns picking, note provenance, focus,
scroll routing and the origin boundary. The editor is a constant-size, one-note form (expected
5–10 pins, stress 200); typing does not rebuild the pin list or allocate a row per note. The existing
pin drawing and page-local storage remain browser-owned. Its routing fixture asserts the exact dispatch-scoped
hit-test policy; an unwindowed synthetic `NSEvent` cannot exercise WebKit's native asynchronous
compositor path, so real application input verifies that last boundary. Theme roles supply its
accent, with ink measured against an opaque accent face for every label and pin.
`BrowserAnnotationChrome` gives pins, badges, target/mode outlines and the editor boundary the same
opaque black-and-white edge. Accent plus its text ink alone could both be close to a midtone page;
fixed light/dark bands keep a 21:1 internal boundary and at least one polarity above 4.5:1 against
any uniform sRGB ground. This does not promise that every edge pixel contrasts with arbitrary
imagery, but keeps the shape recognizable without sampling the page or flickering its colours.
The bands inherit Increase Contrast's stroke weight. The editor face stays opaque, and outline
interiors remain unpainted so the page's own content and contrast remain available for review.
The contrast fixture covers matching accent colours, saturated gradients, checkerboards and busy
artwork in the shipping browser host; component raster tests also check both edge bands directly.
Like the existing target-probe evidence, those captures combine WebKit's page snapshot with the
shipping host and native overlay at their actual view frames. This avoids accepting a blank remote
layer when WindowServer pauses its commits; it verifies appearance/layout, while native keyboard
activation and live compositor timing remain separate checks.

Password fields refuse agent typing and reveal the browser for user takeover, except on a loopback
page (see [Passwords on loopback pages](#passwords-on-loopback-pages)). Form submissions,
including Enter on a focused form control, require an app-owned confirmation whose description
is derived from the live target rather than from agent prose. A short-lived, one-shot navigation
guard also enforces that boundary in `WKNavigationDelegate`; target inspection alone is not trusted,
because an ordinary button, change handler, or drop target can call `requestSubmit()` indirectly.

The takeover is an exact-field handoff, not a credential API. When an agent reaches a password
target, Threading reveals the browser, scrolls that field into view, focuses it in WebKit's isolated
client world, and shows a themed **Private Input** affordance while a password field has focus.
A user can then accept WebKit/macOS AutoFill when the current site and platform offer it, use a
third-party password manager's macOS integration, copy from Apple Passwords, or type privately.
The observation bridge sends native code one opaque per-frame document token plus a boolean —
focused or not — and never a field name, account, or value. Native state keeps a set of focused
frame tokens so a late message from an unrelated iframe cannot hide the active handoff.

Every password refusal goes through one coordinator helper, `beginPasswordTakeover`, in a fixed
order: **activate, select, reveal, focus**. The order is the substance. Universal autofill and
system AutoFill fill the focused field of the *frontmost application*, and `revealDisplayPane`
returns `false` and does nothing at all when the asking session is not the one on screen — so
before this, a takeover in a background session unhid nothing while the user's own fill shortcut
landed in whatever they happened to be reading. The app is brought forward and the session
selected the same way a clicked notification does it (`NSApp.activate` behind an injectable seam,
then `SessionNotificationOpened`, which the sidebar already observes), and only once the selection
has landed is the pane revealed. `browser_fill_form` shares the helper too; it used to reveal the
pane and then leave the field unfocused for no reason. Beside the affordance, while a password
field has focus and the strip is wide enough to hold it, a quiet hint names the one-touch paths.
It is copy, not capability: Threading invokes no vault and still never sees the value.

This distinction is load-bearing. Public Authentication Services password requests return an
`ASPasswordCredential` containing plaintext user and password strings to the app, while the
AutoFill-assisted request API is unavailable on macOS. Threading therefore never calls a password
provider. Any system Password AutoFill that WebKit offers, plus WebAuthn and passkey challenges,
remains WebKit- and system-owned. Ordinary password values remain redacted from snapshots,
unavailable to browser actions and waits, omitted from traces and diagnostics, and protected by
the existing form-submission confirmation after the user fills them.

## Passwords on loopback pages

On a page served from this machine, `browser_type` and `browser_fill_form` type into password
fields like any other field. The takeover protects a password the agent does not have; on
`localhost:3000` the agent already holds the one it is about to type — the user gave it, a seed
file holds it, or the agent is writing the test that sets it — so a human touch per sign-in
protected nothing and stopped every local login flow an agent tried to exercise. Stored test
credentials (next section) solve a different problem, a secret the agent should *not* hold, and
remain the right tool for that.

**Loopback is `BrowserOrigin.isLocal`**, the same parsed answer that skips the grant prompt —
`localhost`, `*.localhost`, `127.0.0.0/8` and `::1` — so `127.evil.com` keeps the takeover.
`BrowserPasswordEntryPolicy` decides it from the top document's URL, and refuses any target ref
inside an entered frame whatever the frame's origin, as stored sign-ins do: a frame is another
document under its own grant. A same-origin frame folded into the page is part of the page.

**The origin is verified inside the script as well**, for the reason `fillCredentials` gives:
`callAsyncJavaScript` runs against whichever document exists when WebKit delivers it. Swift passes
the loopback origin as `passwordOrigin`, and the isolated-world script accepts a password field
only while both its own `location` and the field's document match it — checked before the
actionability await and again after it, since that await is a yield the page can navigate inside.
An empty `passwordOrigin` is every other page, so the script's refusal stands on its own. Both
sides spell an IPv6 literal without brackets (`documentOriginKey`), which also repaired
`fillCredentials` on `[::1]`, where `location.hostname` kept the brackets and never matched.

**What does not change.** Values stay redacted from snapshots and waits, and traces record only a
character count; the agent supplied the text, so there is nothing to scrub. Submission keeps its
confirmation. `browser_fill_credentials` is untouched. `browser_run_isolated` and
`browser_attach_chrome` still refuse password fields — the first because its "nothing
authenticated is reachable" promise depends on it, the second because it is the user's own Chrome
profile. The Execution Audit keeps `browser_type` text as part of the exact call, so a loopback
test password the agent types is in the ledger; it is already in the agent's own transcript.

## Test credentials

The takeover above is what the app does **by default and unless the user changes it**. It is also
the wrong shape for the case it kept hitting: a throwaway login on `localhost:3000`, typed by hand
forty times a week, where a human touch per fill protects nothing. So Settings ▸ Tools ▸ Browser
Sign-In offers three sources, and `browser_fill_credentials` behaves according to which is chosen.

| Provider | Threading sees plaintext | Human touch per fill |
|---|---|---|
| **macOS AutoFill and password managers** (default) | never | yes — the takeover above |
| **Threading test credentials** | transiently, per fill | no |
| **1Password** | transiently, per fill | no — 1Password authorizes the read |

The tool takes **no origin, username, or password**. The origin comes from the live authorized
page, the values from the user's own vault. It may name an `account` when one origin holds several
test logins, because choosing between "admin" and "read-only" is part of a real task — the origin
fence still holds, so the worst a prompt-injected page buys is the wrong test account on a page the
user already granted. Every path that is not a fill — the default provider, no entry for this
origin, a provider that is not ready — ends in `beginPasswordTakeover`, so the agent's code path is
the same whatever the user chose, and the tool is honest in every configuration.

**The consent chain is new and has to be said outright.** "Always Allow This Host" never mentioned
credential injection, and loopback origins skip the prompt entirely. So the grant is *not* what
authorizes a fill: **authoring the entry in Settings is**, per origin, and the fill asks for its
origin grant with its own purpose — "sign in to" — rather than the generic "interact with", so a
first grant names the stakes.

**The origin is verified inside the fill script, not before it.** This is the one place a
Swift-side check would have been theatre: `callAsyncJavaScript` is given `in: nil`, so WebKit runs
against whichever main-frame document exists when it *delivers* the script. Every other action
tolerates that race because the worst case is a click landing on a fresh page and the final origin
is authorized again afterwards; here the secret has already crossed by then. A `<meta
http-equiv="refresh">` moves the document with no script at all, and the user can navigate the
shared browser themselves. The expected scheme/host/port therefore arrive as arguments and the
isolated-world script compares them against its own `location`, which page JavaScript cannot shadow
because it does not share that world's global object. Both the origin and `type === "password"` are
re-checked after the actionability await, which is a yield a page can navigate inside. Values reach
JavaScript only through the arguments dictionary, never interpolated into script source, which
surfaces in error strings.

**A filled value is retained per tab so it can be scrubbed back out.** Snapshot redaction keys off
the field's live `type` attribute, so a page that flips its own password input to `type=text`, or
copies the value into a `div`, would hand the plaintext to the next `browser_snapshot`. That is
worse here than an ordinary XSS: a page whose CSP blocks its own exfiltration can use the *agent*
as the channel, and the agent has a shell no CSP touches. Threading is the only party that knows
the string, so it removes it from snapshots, query output, and the console and network buffers.
This is a deliberate retention trade rather than "held for the duration of one fill": the value
lives as long as the tab holds it, never reaches disk, and is dropped when the document leaves that
origin. **Screenshots cannot be scrubbed and remain a residual channel.** Values under six
characters are not scrubbed either — replacing a short string everywhere it appears would both
ruin the snapshot and advertise the secret's shape.

The vault prefers `kSecUseDataProtectionKeychain`, **and probes rather than assumes it**. That
keychain is unreachable from `security add-generic-password` and `security
delete-generic-password`, which the file-based login keychain is not — and this app hands agents an
unrestricted shell. But it needs a `keychain-access-groups` entitlement backed by a real team
identity, so an ad-hoc-signed Debug build gets `errSecMissingEntitlement` on every write. This was
found by the store's own suite failing eight tests while the feature "worked": the writes had been
silently going nowhere. Shared `KeychainStoragePolicy` therefore runs one throwaway write at
startup for both the browser vault and the remote-capability stores and falls back to the login
keychain, and `BrowserCredentialStore.usesDataProtectionKeychain` projects that answer while
`isShellReachable` reports which vault the build actually got — surfaced in the Settings row and in
`browser_capabilities` as `vault_reachable_from_shell`. Reads prompt in either keychain, so an
agent cannot *learn* a stored password either way; what the weaker one allows is planting or
deleting an entry. The point is that the weaker build says so rather than inheriting the stronger
build's promise.

There is deliberately **no biometric gate**: unattended filling is the whole point, and a vault
that asks for Touch ID per fill is the takeover flow with extra steps. That is the "less secure"
this feature is named for, which is also why the UI calls it *test credentials* and never a
password manager, warns on well-known identity providers, and requires an explicit throwaway
acknowledgement for any origin that is not loopback.

### The 1Password provider

`OnePasswordCLI` reads the item through `op read`, under the user's login shell for the reason
`AgentLauncher.loginShellPath` gives — a GUI app does not inherit the interactive `PATH`. Worth
stating plainly so nobody later mistakes the indirection for a boundary: **`op read` is exactly as
available from the agent's own shell as it is from Threading**, so this provider buys convenience
and a no-plaintext-at-rest story, not a new fence. The fence is 1Password's own per-process
authorization. The login shell also puts the user's rc files and any `op` alias on the value's path,
which is inherent to needing their `PATH`.

Threading stores only the `op://vault/item` reference, in `PreferenceStore` beside the provider
choice rather than in the Keychain, because a reference is a name and not a credential. The field
names are appended by Threading, and a reference that already names a field is refused at the point
it is typed — otherwise one entry could read `.../password` for its username. Two `op read` calls
rather than one `op item get --format json`: the JSON form returns every field on the item, and this
wants exactly two.

Availability is probed with `op --version` and deliberately **not** `op account list`, which can
raise 1Password's own authorization prompt — a settings page the user is merely looking at must not
make a window appear. An unauthorized `op` fails at fill time instead, which is the moment the user
expects to be asked. The read runs off the main actor, because it can sit on a Touch ID prompt that
a person has to physically answer.

**One known limit, written down rather than claimed away.** The provider choice and
`BrowserAccessStore`'s persistent grants live in `UserDefaults` through `PreferenceStore`, so an
agent with shell access can `defaults write` both in production. The indirection keeps hosted tests
out of the developer's real grants; it is not a security boundary against the user's own shell.
Neither hole is new and neither yields a password — the vault itself is out of the shell's reach,
and an entry must exist before a provider choice means anything. It matters because it set the bar
for what could be built on top, which is the next section.

### Submitting without being asked every time

A form-submit prompt offers **Allow Once** and **Allow for This Session**. The remembered answer is
one calling session on one exact `BrowserOrigin` — scheme, host and port — so the same agent can
submit repeatedly to the same development host while every other chat, origin, scheme or port asks
for its own decision. `BrowserSubmissionExemptions` owns those pairs independently of credentials;
submission is its own boundary whether the page is signed in, anonymous or local.

It is **process memory, deliberately not a preference.** The provider choice and the persistent
origin grants live in `UserDefaults`, which an agent's shell can rewrite with `defaults write`; that
is tolerable there because neither yields a password. It is not tolerable here — a persisted
exemption plus a stored credential plus one prompt injection is fill-and-submit with nobody
watching, which is unattended takeover of whatever that origin is. A store the shell cannot reach at
all is the only version worth having, so quitting Threading is a complete revocation. That property
is worth keeping even when someone later asks for it to be remembered across launches.

The second affirmative is offered through `choose`, not a suppression box, for the reason the origin
grant gives: a remembered answer scoped to one session and one exact origin is this prompt's own
answer, while a checkbox would carry neither scope. The prompt stays `.alwaysAsks` in the register.
Exemptions are listed by session and origin and are individually revocable in Settings ▸ Tools;
membership is re-checked at each submission rather than captured when granted, so revoking takes
effect on the next submit. The browser-level navigation guard still admits at most one submission
from each approved agent action. The standing grant removes repeated human questions; it does not
let one click, key press or page handler submit twice.

`browser_fill_credentials` never submits; submission keeps its own confirmation.
`browser_run_isolated` does not get this tool at all — its checkable promise is that nothing
authenticated is reachable, and the way to keep a promise like that is to not add a flag to the
function that makes it. `browser_attach_chrome` is untouched: it has the real 1Password extension.

File selection has two explicit modes. A plain file-input click reveals the browser and uses a
native open panel. `browser_upload` defaults to `chooser`: it seeds that panel with up to ten
existing absolute paths, but the user sees the suggestions, may change them, and must click Open;
user-chosen paths are never returned to the agent. `mode: "direct"` supplies exactly the named local
files to WebKit's open-panel callback without presenting a panel. Its target is a visible upload
control, which may open a hidden file input. It refuses directories and multiple files when the
input accepts only one. The call reports file selection, not completion of a website's asynchronous
upload. The browser-level navigation guard remains active through file-input change events in both
modes, so an indirect `requestSubmit()` is still blocked. The direct mode's ten-path limit bounds
the callback; WebKit reads file contents only after selection, with no file bytes copied through
Threading's JavaScript bridge. `browser_download` binds one semantic action to the next WebKit
download. Its default `chooser` mode waits through a native save panel whose copy says the chosen
destination will be returned to the agent; an optional absolute `path` preselects the directory
and filename but the user may change or cancel it. `mode: "direct"` requires an absolute file path
and gives it to WebKit without a panel. Direct mode refuses existing files and missing parent
directories, and rechecks the existing-file boundary when WebKit asks for the destination so it
never deletes a file that appeared after the initial check. Targets that do not start a download
fail explicitly. Ordinary downloads still use the same native save panel. Successful
downloads show a timed browser toast naming the file with Reveal in Finder; the recent-downloads
menu retains the path after the toast leaves. Download failures keep their alert. The browser host
owns the save decision, destination and reveal action; the toast only presents the receipt.
JavaScript alert, confirm, and prompt dialogs are also native sheets tied to the
browser window. Persistent website and chat-wide grants can be reviewed individually or revoked
together on the Tools settings page.

Do not use `requestAnimationFrame` **or DOM timers** as the polling clock in an agent action. WebKit pauses
animation frames and can throttle a nominal 50 ms `setTimeout` beyond the native bridge's
15-second deadline after a page has been hidden long enough. `BrowserAgentDelayHandler` supplies
the action clock through `WKScriptMessageHandlerWithReply` in `.defaultClient` only. Stability,
scroll, typing, selection and option-discovery deadlines register a random token and await a
native-timed continuation. The timer resumes that token in the requesting frame through a fresh
`callAsyncJavaScript` evaluation. Resolving only through the message reply loses WebKit's user
gesture context and prevents file choosers and pop-ups from opening; the fresh API evaluation
preserves the activation semantics of the existing action API. A replacement document has no
matching token and is not acted on. The message reply reports transport failure back to the
waiting promise. Page scripts cannot access this channel, and their own timers retain WebKit's
normal scheduling.

Both the isolated continuation map and native timer queue admit at most 64 waits, each between
zero and 1,000 ms. Native timers retire before resuming JavaScript. Normally one wait is pending,
with a stress test admitting 64 and refusing the 65th. There is no polling or page/session
enumeration. Pop-ups inherit the isolated handler through their WebKit configuration.

A native clock alone does not keep WebKit's process runnable. On macOS 14+, each agent-bridge
JavaScript or capture operation temporarily sets the target's public `inactiveSchedulingPolicy` to `.none`.
`BrowserExecutionActivity` counts overlapping work by preferences identity (which pop-ups can
share), restoring the previous policy after the last completion or timeout. It retains only
entries with active work, normally one, and changes one dictionary entry per begin/end.
The same operation scope holds a `.userInitiatedAllowingIdleSystemSleep` process activity:
App Nap can otherwise delay the host/WebKit reply path even after the native timer fires.
Both the host activity and page policy end with the last operation; there is no idle keepalive
loop, window activation or system-sleep prevention. On macOS 13 the host activity, native clock
and initial viewport still apply, but the WebKit scheduling API is unavailable. Changing only
the WebKit scheduling policy does not cure hidden-page stalls.

A new web view starts at 1024 × 768 until its host supplies a nonzero layout. This is host-owned
initial geometry, not responsive emulation: an explicit viewport still wins, and ordinary
visible layout replaces the initial size. This matters for a tab created in a background session,
where no host view is installed at all. Do not move or activate the user's window to obtain a
viewport. Bridge and screenshot timeouts report native viewport/window facts without claiming
occlusion proves the cause; a timed-out action may still complete, so callers must inspect before
retrying. Navigation and snapshots retain their deadlines and full-page capture caps.

`BrowserOffScreenCaptureTests` requires successful clicks and fresh changed pixels while
minimized, covered, off-display, detached and newly created in a background session. A missing
capture is a failure, not an acceptable alternative to blank pixels. The off-display fixture
overrides AppKit's titled-window frame constraint and asserts its actual location; this does not
prove another Space or screen-lock behavior. A deterministic case disables isolated-world DOM
timers and drives click, slow typing and element capture through the production bridge. The
70-second idle case remains a platform tripwire; other web pages can affect process scheduling.
On macOS the [WebKit snapshot implementation](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKWebView.mm)
uses a software capture and does not use `afterScreenUpdates` to wait for a screen presentation.
Changing that flag is therefore not a fix for hidden-page action timers.

### Rendering while another chat is selected

The October 22 ALPHA audit found empty semantic snapshots while DOM queries still answered.
Matched framework probes established a related boundary: a runnable WebKit process can answer
DOM queries while its hidden page's animation frames and CSS animations remain suspended. Keeping
`inactiveSchedulingPolicy` at `.none` is insufficient. A page that reveals its UI in a frame or
animation callback can consequently produce an empty semantic snapshot. A longer timeout does
not make that page render.

`BackgroundRenderingHost` supplies a transparent, nonactivating, input-transparent AppKit panel
on the current display during browser operations. Moving an ordinary window off-display did not
resume rendering in the measured WebKit build; an ordered alpha-zero panel did. Only the existing
WKWebView moves. Its controller, chrome, dialog presentation route, data store, document identity
and logical session/window ownership stay in place. The page returns behind its native overlays
when its ordinary host becomes visible, and returns to its original parent when work ends.
Hierarchy and window visibility events drive that handoff; there is no polling of idle tabs.
An attachment callback precedes the display pane unhiding its ancestor, so one coalesced
main-queue recheck observes the completed hierarchy transaction. The transport refuses native
first-responder assignments as well as key/main status: AppKit can otherwise assign WebKit a
first responder in a non-key panel, which traverses back to the first form field on each attach
and overwrites the page's DOM focus. Keyboard and password focus must survive separate operations.

Screen lock occludes even this transport. `BrowserExecutionActivity` therefore temporarily disables
WebKit's window-occlusion detection for each actively driven page, using the guarded
`_windowOcclusionDetectionEnabled` getter and `_setWindowOcclusionDetectionEnabled:` setter.
This is private WebKit API, also used by
[WebKitTestRunner](https://github.com/WebKit/WebKit/blob/main/Tools/WebKitTestRunner/mac/PlatformWebViewMac.mm).
The public scheduling policy keeps processes runnable but cannot override this page-visibility
gate. Both accessors must exist; otherwise the existing transport and native readiness timeout
remain in force. Keep the runtime calls isolated in `BrowserWindowOcclusionPolicy`.

Disable detection before attaching the page to the transport. Restore the previous value before
returning the page to its original parent: WebKit's setter changes a flag without recomputing
visibility, so the attachment event must observe the restored policy. Overlapping operations on
one page share the override; different pages restore independently, including pages without a
parent. Completion, failure and timeout release it with the final operation. Idle pages retain
their normal policy, and system sleep remains allowed. This overrides WebKit visibility only;
it does not bypass the lock screen or make the transport interactive.

Before semantic inspection, actions or screenshots on a hosted background page, a separate, native-deadline-bounded bridge
call waits for two rendered frames. This lets suspended frame-driven UI reveal itself, instead
of racing the first DOM read against reattachment. The actual action then receives a fresh
`callAsyncJavaScript` dispatch, preserving WebKit's user-gesture context for file inputs and
popups. Action polling still uses the native clock. Missing render callbacks produce a timeout,
not a successful empty snapshot. Tool scopes span action, settling and result reads; navigation
holds the scope until its completion, failure or deadline, and nested scopes are idempotent.
While navigation is still loading, reads skip the frame wait: a streaming response can expose
partial DOM while suppressing painting indefinitely. Commit-readiness reads and `browser_stop`
must still work in that state. The rendering host and process activity remain in force.
Raw DOM evaluation is always independent of painting, including title/URL queries during history
restoration. It still holds the rendering/process lease and a native deadline. A dedicated history
test drives new frame-dependent content after Back, Forward, Reload and Reload from Origin.
Readiness timeouts are distinct from dispatched-action timeouts: no mutation was started, so
there is no late action whose form-submission guard must remain installed.

All concurrent background pages share one transport window and reuse their existing views.
The normal cardinality is one active page; the stress contract is overlapping operations and
multiple active pages, without multiplying panels or touching retained idle sessions. Begin/end
bookkeeping is O(1) per active page/preferences object. Presentation changes visit only active
entries, and the panel and its observers disappear after the final operation. This is host-owned
rendering infrastructure, not an extension surface: themes and extensions cannot change its
visibility, focus behavior, page custody or operation lifetime.

The isolated macOS 26.5 probes exercised frame callbacks, CSS animations, ResizeObserver, fresh
pixels after 70 seconds detached, and another foreground application. They explain the mechanism;
the shipping regression is `BrowserOffScreenCaptureTests`. The October 22 app-hosted suite passed
91 tests with one viewport-scroll test skipped; measured cardinalities and latency are recorded
in [performance.md](performance.md). This is not an exact replay of ALPHA's original timeouts.
A November 1 matched probe using the unchanged production rendering host reproduced a rendering
stall under an actual screen lock on macOS 26.5: the ordinary host produced no animation frames
or CSS completion and retained stale pixels. Disabling window-occlusion detection kept both
callbacks and fresh captures working, including after recreating the host while still locked.
`BrowserOffScreenCaptureTests` additionally occludes the transport itself off-display, drives the
production click/snapshot/capture path, restores the ordinary visible window and drives it again.
Lifecycle tests cover overlapping pages, original-policy restoration and missing private API.
Actual Space switches, multi-display behavior, display/system sleep and older macOS releases
require separate verification; a screen lock is not system sleep.

## Visual baselines

A baseline is an approved picture of a page: what somebody decided correct looks like. The whole
subsystem exists to make one claim durable and one comparison honest, and every decision below
follows from that.

**The judgment is the user's.** If the agent both captures the baseline and decides whether the new
render matches it, the loop is circular and asserts nothing — which is why Percy, Chromatic and
Applitools all put a human in the approve step. `BrowserBaselineUI` puts **Save as Baseline…** in
Browser Options, gives it a command id (`view.saveBaseline`, no default chord) so it can be bound,
and **Accept New Revision** lives only on the comparison surface. Some states are also structurally
user-only: a password field refuses agent typing by design, so anything behind a sign-in, a passkey
or a 2FA prompt can only be captured by a person.

**Symmetry, though.** `browser_baselines` gives the agent `list`, `capture` and `delete` through the
same contract, at the same project scope, because the panel's `+` already creates shared and private
browser tabs for both parties and a baseline should not be the one browser resource only one side can
make. What the agent cannot do is replace, approve or delete a **user-captured** record.

### One capture path

`BrowserViewController.captureBaseline` is the only way a baseline is made. The visible-page
screenshot exporter still uses a bare `WKWebView.takeSnapshot`; a baseline must not, because that
produces backing-store pixels rather than the CSS-pixel-normalized ones `browser_screenshot` and
`browser_click` agree about. Two capture paths would mean a user baseline and an agent comparison
quietly disagreeing about what a pixel is.

Conditions are recorded beside the pixels, not derived later: fragment-stripped URL and origin,
capture kind, viewport, document size, scroll offset, page zoom, **resolved** colour scheme (what the
page's own media query answered, not the `auto` emulation setting), CSS media, user-agent override,
browser context, pixel dimensions, clipping, capture time, schema version and content hash. A
comparison whose conditions differ from the baseline's says so, because that alone can change every
pixel on the page.

The screenshot, the page metrics and the attribution state are three WebKit calls and cannot be made
atomic through the public API. They are taken back to back against one `BrowserPageIdentity` and the
capture is refused if the document was replaced in between. A page animating through the sequence can
still drift; attribution is therefore described as best-effort wherever it is returned.

### The store

`BrowserBaselineStore` is per **project**, under
`~/Library/Application Support/Threading/BrowserBaselines/<project>/<baseline>/<revision>/`, holding
`manifest.json`, `baseline.png` and optionally `state.json`. It is deliberately **not** the rolling
browser-artifact cache: that ring evicts by count, which is right for evidence and wrong for a claim.

- **Immutable revisions.** Approval adds one and moves the active pointer. The image it replaced keeps
  its directory, so the last approved copy is always recoverable.
- **Atomic writes.** A revision is assembled in a sibling `staging-<uuid>` directory, re-read,
  re-hashed and re-measured there, and only then moved into place. The active pointer never advances
  onto a revision that has not proven itself.
- **Damage is set aside.** A record that will not decode is moved under `Quarantine/`. If that move
  fails, **writes are blocked** rather than continuing over data nobody has looked at.
- **The record is one claim.** Record id/directory identity, unique revision ids, manifest ids,
  active revision, hashes, sizes and pixel dimensions are validated together. One damaged revision
  quarantines the bundle; it is never silently dropped so another revision can impersonate the
  complete history. Empty optional state and diagnostics are canonicalized as absent.
- **A newer schema is not corruption.** A record from a later build is left exactly as found and
  counted, not quarantined: downgrading and losing a colleague's baselines is not a recovery.
- **Quotas refuse visibly.** The record and each manifest are bounded before decoding, optional
  artifacts use their own bounds, and PNGs are read through a 50 MiB stream ceiling. Hash, stored
  byte count and pixel dimensions are revalidated when pixels are used; ImageIO properties enforce
  dimension and total-pixel ceilings before full decode. Baselines per project, revisions per
  baseline and project bytes are bounded too. Exceeding one is a typed error with a route to the
  baseline browser. An approved baseline is never silently evicted.

Deleting a session leaves the library alone. Removing a **project** takes its baselines, which is why
the removal confirmation says so and why the sweep in `projectSidebarDidRemoveSessions` is by project
id. Reset Everything already moves the whole support directory aside recoverably.

The numbers in `BrowserBaselineDefaults` are provisional. What is not provisional is that every
dimension has a bound. Real capture sizes across viewport, full-page and element captures are the
measurement still owed before they are fixed.

### Two origins

Returning a comparison discloses pixels from the live page **and** from the baseline, which may be a
different site. The current document's origin is authorized as it always was; the baseline's stored
origin is authorized separately before its bytes leave. A `list` withholds URLs for origins with no
grant rather than prompting once per row — the same thing `browser_tabs` already does with page
metadata.

Private-context captures are **user-only**, whoever made them, and the context wins over whatever
the record already said. Provenance is not permission: an agent that captured authenticated pixels in
a private tab has not thereby earned the right to read them back later. Making one agent-readable is
a separate, explicit choice in the baseline browser.

The record's existing answer is deliberately *not* inherited by a new revision. Adding a private-tab
revision to an already-readable baseline would publish authenticated pixels under a permission the
user granted about entirely different ones — and the first version did exactly that, while printing
"this record is user-only" beside it.

### The comparator

`BrowserVisualComparator` was a max-per-channel absolute delta, which weights a blue shift the eye
barely sees exactly as heavily as a luminance shift it cannot miss, and reported every line of
re-rasterized text as a change.

- **YIQ perceptual distance**, pixelmatch's, normalized to 0…1. The legacy `channel_threshold` is
  still accepted and *translated*: a grey step of Δ moves luminance by exactly Δ, so the mapping is a
  computation rather than a constant somebody picked.
- **Anti-aliasing suppression**, pixelmatch's detector ported: a pixel with both a distinctly darker
  and a distinctly lighter neighbour, at least one of which has three or more identical siblings in
  *both* images. The "in both" half is what stops a genuinely new edge being written off. Suppressed
  pixels are counted and reported, never silently dropped.
- **Alpha is composited, not compared.** The decode is premultiplied (`CGBitmapContext` offers no
  straight-alpha 8-bit RGBA), so compositing onto white is `channel + 255·(1 − α)`. Both sides get
  the same ground. Getting this backwards is silent: opaque pixels agree under either formula.
- **A size change fails, and still answers.** The common region is compared, signed width and height
  deltas are returned, and the diff is drawn at the union of both extents with the uncompared band in
  a flat tint. Images are never scaled into a pass.
- **Ignore rectangles** leave both halves of the ratio, so a large ignore cannot make a small change
  look smaller than it is. Semantic ignores wait on attribution state, because a PNG baseline has no
  old element geometry to resolve them against.

SSIM is deliberately absent from pass/fail: two independent oracles must not silently disagree about
whether one comparison passed.

### Regions and structure

`browser_visual_compare` takes a bounded `detail` level rather than splitting into a second tool: the
question is the same visual question either way, and an agent should not have to choose a tool before
it knows whether the page changed.

- `summary` — numbers only.
- `regions` — `BrowserRegionLabeller` dilates the changed-pixel mask (separably, so the cost is linear
  in the radius), floods it, recomputes each box from the **original** mask so no region claims the
  dilation's padding, merges near neighbours, ranks by changed pixels and caps. Raw connected-component
  labelling would turn one changed sentence into dozens of letter rectangles. `BrowserRegionAttributor`
  then names what each region sits on, preferring the **deepest** element rather than the largest —
  `html` and `body` overlap everything and explain nothing. A region over no element says exactly that:
  canvas, images, background painting and pseudo content are all real answers.
- `structure` — `BrowserStructuralDiff` matches the two captured trees on bounded semantic evidence:
  test id, then role and accessible name, then structural position. **Never on ref equality** — the
  bridge restarts `nextRef` at 1 for each document and assigns as it walks, so `e12` in two captures
  is not evidence of anything. A key that appears more than once on either side produces an
  `ambiguous` finding instead of an invented pairing. Findings are ordered by the pixels they overlap
  and worded as "associated with", because sharing a rectangle is evidence and not proof of cause.

`BrowserAttributionState` is a **visual-attribution snapshot**, not a Percy-style reproducible archive:
a bounded tree of visible nodes with a curated, fixed list of visual computed properties, plus visible
`::before`/`::after`. It mints no refs — a capture must not renumber the page the agent is working
against. Coordinate space is explicit per capture kind and lives in `BrowserCaptureSpace`; getting it
wrong does not fail, it silently attributes every region to whatever is near the top of the page.

### What a captured pixel is

Two contracts the whole attribution stack rests on. Both were assumed, both were wrong, and neither
shows up at scroll 0 and zoom 1 — which is the state anybody testing by hand is in.
`BrowserCaptureGeometryTests` asks WebKit rather than reasoning about it, and is in the fast plan's
skip list with the other live-WebKit suites.

- **A full-page capture starts at the document origin.** `WKSnapshotConfiguration.rect` is in the
  *view's* coordinates, where (0, 0) is the current scroll position, so a capture taken at scroll
  1000 covered document 1000–4000: the wrong band, running past the end of the document, while three
  consumers read it as starting at the top — the attribution space adds the scroll back, the overlay
  anchors at `-scroll`, and `clipped` compares against the document height. `screenshot(fullPage:)`
  now scrolls to the top and restores afterwards, because a capture is not a navigation and the
  reader was looking at something.
- **One captured pixel is `pageZoom` CSS pixels.** The capture is sized from `webView.bounds`, which
  is points, while every box, offset and scroll attribution reads is CSS pixels. At 200% the two
  disagree by exactly two, so `BrowserCaptureSpace.scale` is the zoom the capture was taken at and
  not 1. The overlay carries the same number rather than reading today's zoom: a baseline is a
  picture of a past moment, so the zoom that matters is the one it was taken at.

### The two surfaces

`BrowserComparisonViewController` shows baseline against current on `ImageCompareView`, with the diff
map available as a second view and **Accept New Revision** in the header. Its bytes live in the
controller and **the tab is deliberately not persisted**: a persisted tab pointing at the rolling
artifact ring would come back after a relaunch naming files that had been swept. A comparison is a
moment rather than a document, and re-running it is one tool call. The baseline itself is durable;
only the comparison is ephemeral.

`BrowserBaselineOverlay` holds an approved picture over the live page. It is a **sibling** of
`BrowserAnnotationOverlay`, sharing its scroll observation, mode frame and badge, and deliberately not
its hit testing: annotation mode takes page clicks because a click places a pin, while this overlay
must pass every click through except on its own handle. It is native, so `browser_screenshot` never
bakes it into page pixels. A full-page baseline tracks document scroll over its captured extent; a
viewport baseline is valid only at its recorded offset, and scrolling away is **stated in the badge**
rather than silently misaligned — an overlay that slid a viewport capture around would present pixels
at positions they were never captured at.

### More things to diff against

A baseline is one right-hand side. Three others are worth having, and each needed a boundary rather
than just a byte array.

**The page's own past.** `BrowserAutoCaptureRing` keeps a small in-memory history of what the page
looked like immediately *before* each agent mutation, and `baseline_previous` compares against the
most recent one. Three rules hold it in place. It is **opt-in and off by default**, because otherwise
every page-changing tool call pays for a screenshot on the main actor for an answer nobody may want.
It is **not the baseline library**: these are automatic and unapproved, and letting an agent's own
before-shot sit among approved pictures would blur the one distinction the whole subsystem rests on.
And it covers **agent-originated changes only** — the entry names the tool it was taken in front of,
so "what did my click change?" is answerable while a user's own click, a timer, or a late network
response is honestly outside what it saw. Navigation is deliberately not in `mutatingTools`: a new
document is not a change to the old one.

**Another tab.** `baseline_tab_id` captures a second live tab in the same session, now, and compares
the two. Both origins are authorized separately, because a comparison discloses pixels from each.
The report says both sides are live, since a difference may be a change in either of them.

**A git ref.** Captures record the checkout's commit in their conditions, comparisons report when
the two commits differ, and `browser_baselines list` filters by commit prefix. Nothing here ever
checks anything out: reproducing a baseline's commit would mean stashing and restoring the user's
working tree behind them, which is ruled out explicitly.

**Across viewports.** `browser_baselines capture` takes `viewport_width`/`viewport_height` and puts
the browser back afterwards (in a `defer`, so a failed capture cannot strand the user at a phone
size); `browser_visual_compare` takes `match_baseline_viewport` to re-render at the baseline's own
recorded viewport before capturing. So N presets means N baselines, each compared at its own size.
One viewport's baseline is never scaled to stand in for another — that is the same rule the
dimension handling already enforces, reached from the other direction.

### Diffs that are not pixels

The same product shape pointed at what the page says about itself. None of it was free once images
worked: each needed its own bounded, versioned snapshot, and each has one rule that keeps it honest.

`BrowserDiagnosticsSnapshot` records timings, console, network and accessibility findings, stored as
`diagnostics.json` in the revision bundle beside `baseline.png` and `state.json`, and compared when
`browser_visual_compare` is asked for `diagnostics`.

- **Timings are measured against a noise floor and never called a regression on one run.** Two runs
  of an unchanged page differ anyway; a report that presents a three-millisecond move as a
  regression teaches everybody to ignore it. Layout shift gets its own floor because it is unitless
  rather than milliseconds, and long-task counts get theirs because they are integers.
- **Console and network carry the window they were collected over.** The live buffers clear on their
  own schedule, so "this 404 is new" is meaningless without an interval. Two windows more than three
  times apart in length are declared not comparable rather than normalised into a rate the page
  never reported.
- **Everything is fingerprinted, and identity excludes the count.** A line carrying a timestamp or a
  request id is otherwise new on every capture, and a URL carrying a record id makes one resource
  look like a hundred. Digits are masked and identifier-shaped path segments collapse to `*`. The
  count is shown but is deliberately *not* part of identity: a warning that happened forty times
  instead of once is the same warning, and folding the count in would report it as added and
  removed at once. That bug existed until the test for it was written.
- **Accessibility findings drop their refs.** Keeping one would invite matching on it, which is the
  mistake the structural diff already refuses.

The layout-shift overlay draws where the page moved under the reader, on the same surface as a held
baseline and under the same two contracts: it passes clicks through, and it never reaches the DOM.
It draws each shift's **previous** rectangle, because that is where the reader was looking when the
page pulled it away, and it weights opacity by the shift's own score so a jolt and a hairline do not
shout equally. A page WebKit records no layout-shift entries for is reported as unavailable, which
is a different answer from a page that stayed still.

**Support is asked for directly, not inferred from a thrown error.** `PerformanceObserver.observe`
does *not* throw on an entry type the engine has never heard of — the spec has it warn and return —
so the first version's try/catch reported every engine as supporting layout shift and every page as
perfectly steady. Since WebKit implements no `layout-shift` entries at all, that was the answer for
every page Threading can show, and the overlay silently did nothing while the docs claimed it would
say so. `supportedEntryTypes` is the question that actually has an answer.

### Deliberately not built

CPU and network throttling stay unsupported in `WKWebView` and `browser_capabilities` keeps saying so;
the honest path is Playwright through `browser_run_isolated`. **No framework source attribution**:
the picker answers with role, accessible name, test id, ref and box, and deliberately not with a
React component and `file:line` — that would mean injecting a third-party bundle into the page world
to read React's private development-build fiber internals, plus a source-map consumer, for a
shortcut an agent can already reach by grepping. The alternative worth keeping — reading attribution
a page already publishes, under `page_reported` provenance with the path containment-proved — and
the measurements behind the rejection are in
[`docs/decisions/dom-source-attribution.md`](../decisions/dom-source-attribution.md).
No cloud baselines, approval service or
review dashboard: the compare surface and the panel are the review surface. No reproducible DOM
archive. No baking overlays or annotations into page pixels. Imported design images would need their
own `imported_reference` provenance, alignment offset and scale contract — the provenance case exists,
and nothing feeds it yet, precisely so a Figma export cannot wander into a pass/fail comparison.

## Standalone web browsing and incoming links

`Info.plist` advertises HTTP and HTTPS URL handling to Launch Services without changing the
person's default browser. `ApplicationOpenURLDelivery` holds incoming URL values until async
startup has acquired the single-instance lock and constructed the windows. This is essential:
the cold-launch URL event can precede that work. Losing instances and hosted test processes
never open the delivery gate. Warm events use the same route, after the Dock drag callback has
unwound. File URLs retain the Markdown, project-folder and screenshot routes; other schemes
cannot be mistaken for local file paths.

The `NSAllowsArbitraryLoadsInWebContent` ATS exception permits user-chosen HTTP websites in
WebKit while native URLSession services retain ATS. This is the scoped exception Apple
[documents for embedded browsers](https://developer.apple.com/documentation/bundleresources/information-property-list/nsapptransportsecurity/nsallowsarbitraryloadsinwebcontent).

External web links open `StandaloneBrowserWindowController`, a user-owned window with the
existing `BrowserViewController`. URLs are loaded directly, preserving escaped paths, queries
and fragments. Each URL gets a visible window; the first reuses an untouched blank window.
When no conversation is selected, launch provides a blank browser alongside the main window
or setup walkthrough, and View → Browser remains available without finishing setup or creating
a project. With a conversation selected, that command retains its existing session-browser
behavior; from a standalone browser it focuses the address field. Close and Find act on the
active standalone window. The existing browser handles Reload, and Command-L selects its address.
During setup, Launch Services' reopen event preserves a visible browser instead of covering the
requested page with the welcome tour.

The standalone browser explicitly uses WebKit's default persistent website store. Project
browsers continue to use their named project stores (ephemeral on macOS 13); an unknown project
owner still gets a fresh ephemeral store. Standalone windows have no session ID, are not
registered with `SessionBrowserResolver`, and grant no agent access. WebKit and the system own
credential prompts. The window frame is native, like a detached window; all content uses the
existing themed browser controls. This is a host-only surface: URL delivery, profile ownership,
navigation and credentials are not extension presentation hooks.

Scaling: startup buffers URL values only, O(incoming launch URLs), and drains once. Window lookup
and ownership are O(open user windows); every WebKit tree corresponds to an explicitly opened
visible window and is released on close. No project/session inventory is walked to open a link,
no hidden browser trees are prebuilt, and WebKit handles profile disk I/O.

Apple's `com.apple.developer.web-browser.public-key-credential` capability still requires approval,
an application identifier, and signing/provisioning that includes that managed entitlement.
Registering schemes does not enable passkeys by itself. Do not add an unapproved entitlement to
ad-hoc builds or claim successful passkey authentication based only on URL-delivery tests.
