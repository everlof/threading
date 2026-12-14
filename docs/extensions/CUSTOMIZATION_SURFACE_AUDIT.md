# Customization surface audit

Threading should be deeply customizable without turning its AppKit hierarchy into an API. The
reusable mechanism is semantic component composition:

- a stable, versioned component ID;
- a host-owned behavior and presentation shell;
- optional properties and additive slots;
- exclusive visual replacement when the shell can safely survive it;
- composable around-hooks containing exactly one `.proceed`;
- prepublished values and synchronous in-memory rendering, never IPC during layout or hover.

The component ID remains specific to a durable product concept. The composition engine is
general; a selector such as `NSView > NSStackView:nth-child(2)` is not.

Here **host** means the Threading application rather than an installed extension. **Host-owned**
behavior remains Threading's responsibility even when an extension adds to or replaces the
surface's presentation: for example, a session-row extension may replace visible content while
Threading still owns selection, drag and drop, activity state and row actions. A **host-only**
surface exposes no extension customization seam at all, usually because replacement would weaken
a security boundary, misrepresent an explicit user-owned choice or break an essential interaction.

## Adoption order

| Surface | Proposed contract | First authority | Host must retain | Status |
| --- | --- | --- | --- | --- |
| Current Theme tuning and theme picker | — | host-only authoring over the public theme document | validated ranges, built-in immutability, live-preview ownership, one durable revision per drag, the explicit theme choice and user choices | Host-only |
| Current Theme ▸ Theme Options | existing `ExtensionSettingsContribution` fields of the extension contributing the active theme | static settings declaration (no new seam) | the gate (enabled extension that ships the active theme and declares settings), the same host-rendered themed controls and value store as its Settings page, validation, persistence, `appliedBy` routing and rollback | Implemented |
| Setting-bound surface inputs | `ExtensionSurfaceScalar.setting` on existing Metal surface contracts; field `appliedBy: host` | the publishing extension's own toggle, choice or integer fields | value storage and resolution with no process round trip, publication-time refusal of undeclared/text fields, the eight-input budget, next-frame application, and the constant projected to iPhone instead of the setting | Implemented |
| Mobile theme backdrop and character header | existing theme data projected through RemoteKit, no extension execution | palette, system typeface, words, morph recipe, identity ink, particles and bounded image renditions | authenticated asset admission, cache/decoder/emitter budgets, layout, navigation, session state and accessibility truth, device-local motion/power gates, one visible animator and one mascot slot | Host-owned presentation |
| Theme and extension-enablement commands | deliberately host-only; shared themed controls | host appearance service | the theme choice, enablement ownership, persistence, runtime admission, focus and failure truth; appearance packs were retired on 2026-10-05 ([decision](../decisions/appearance-packs.md)) | Implemented |
| Public browser guest client | deliberately host-only | existing RemoteClient UI with transport adapter | invitation decoding, service origin, membership/device binding, scope, approval, expiry and revocation | Implemented |
| Chat invitation sheet | deliberately host-only | host form | capability scope, permission approval, route reachability, expiry, credential issuance and revocation | Implemented |
| Linked Workrooms: Settings ▸ Workrooms, the opening approval, and the participant portal | deliberately host-only; Settings and the sheet use shared themed components, the portal its own fixed stylesheet | host form and host-rendered pages | who may be asked, whether a room is open and to whom, the tunnel and its disclosure, single-use invitations and device revocation, answer validation and attribution, escaping of agent-written text, and that the web side has no owner action | Host-only |
| Linked Workrooms in the iPhone app: the person's inbox and question screens, the owner's list and comments, a chat's own questions in its Workspace, the box's choice of the agent or the owner, Invite to App, the form's keyboard bar and kept drafts, row and message menus, Leave and the Mac chooser's workroom section | deliberately host-only; the phone uses its themed components and `RemoteThemePalette` | host-rendered native screens over `workroom/…` DTOs | the person scope of the membership, who may answer versus comment, whether the owner takes messages and who is notified of them, answer validation and attribution, notification content and badge truth, invitation issuance and revocation, the withdrawal a forgotten record sends its Mac | Host-only |
| Linked Workrooms in a chat's display panel: the Workroom tab (the chat's rooms and their people, Invite to App…, Close, its questions, a question's conversation and the owner's comment) | deliberately host-only; `PanelListView`, `SearchResultRowView`, `PromptView` and themed buttons | host-rendered pane over a bounded presentation | which rooms a chat reaches (its ties and its repository), the person's app status, invitation issuance, who may comment, and one comment path to the asking chat and the person's phone | Host-only |
| Hosted Direct enrollment controls and pilot invitation prompt | — | host-only | explicit Internet opt-in, single-use invitation admission, installation-secret custody, service identity removal, device revocation and reachable status; themes style the shared text prompt without seeing credentials | Host-only |
| Remote Access settings page: the header switch and state badge, each way in as a folding feature row with its facts and finer switches, and the identity operations as action rows | — | host-only; the shared settings kit (`ThemedStatusBadge`, `SettingsUI.feature`, `FactSheetView`, `SettingsUI.actionRow`) carries the theme | which ways in are bound and to what, the pairing code and pinned identity, badge and fact truth read from listener state, folding and search reveal, and every confirmation before a reset, a revocation or a removal | Host-only |
| Settings pages moved to the same vocabulary: Keyboard, Tools, Storage, Archived and Remote Hosts as table-painted cards in the retained pages' rhythm; status badges for GitHub's connection and fallbacks, Privacy's grants and the Chrome automation profile; one-line rows with the rest behind "?" on General, Motion, Themes, Advanced and Usage Windows | — | host-only; the shared settings kit (`ThemedStatusBadge`, `SettingsUI.caption(_:help:)`, `ThemedGroupedTableView.cardDecorations`) carries the theme | what each grant, connection and setting currently is, the shortcut reset's confirmation, row order pinned by the catalogue, search reveal of virtual rows | Host-only |
| iPhone Settings and its pages (Collaboration, Advanced, Local and App diagnostics, Diagnostics, Notifications, Terminal Keys and its editors, App icon, Threading Account, Face ID Approvals, Chat Settings, Default Accounts): one-line rows with the rest behind a themed "?" popover, status badges, the account first and the active Mac's widgets, Mirror and Face ID approvals in one This Mac card | — | host-only; the phone's settings kit (`MobileSettingsKit.swift`: `MobileSettingsPage`, `MobileSettingsSection`, `MobileSettingsRow` and its wrappers, `MobileSettingsHelp`, `MobileStatusBadge`) carries the Mac's theme | every setting's value and authority, which rows a Mac offers, the account, pairing and approval flows and their confirmations, menu choices sent to the Mac | Host-only |
| Main window content | `application.main-window@1` | around-hook | window chrome, input routing | Implemented |
| Sidebar workload analyzer | existing theme `material.chart_style: spectrum` | theme-selected host presentation | workload/intensity truth, exact count, effort judgement, accessibility, bounded motion | Implemented |
| Music spectrum presentation | `audio.*` host signals on existing Metal surface contracts; theme `sidebar.brand.analyzer` | theme-selected host presentation | consent, source identity/selection, system permission, private tap lifetime, local analysis, signal truth/freshness, visibility/motion/power gates and bounded cadence | Implemented |
| Music-reactive theme controls | — | host-only | explicit audio opt-in, selected source, permission explanation and Retry; themes cannot enable capture | Host-only |
| Reactions (Motion): activity switch and strength | — | host-only | whether agent activity drives decoration at all, and the person's 0–200 % scale on every theme and extension reaction to activity and music, applied by `ThemeReactions` to reactive readings before any theme or extension mapping (activity off reads as each binding's idle fallback); no theme or extension carries a value for either | Host-only |
| Theme words, title morph, identity ink | theme document: `words.untitled_session`, `title_morph`, `material.identity_marks` | theme-selected copy and presentation from a fixed vocabulary | the untitled name is display-only and never stored; state words stay the app's own; the person's explicit morph style wins; a person's own icon, photo or colour keeps its pixels; Reduce Motion lands names directly | Implemented |
| Project row | `sidebar.project-row@1` | properties, slot, replacement | selection, DnD, row actions, count, checkout availability mark | Implemented |
| Project hover card | `sidebar.project-hover-card@1` | hook, replacement | hover, popover, sizing, dismissal | Implemented |
| Session row | `sidebar.session-row@1` | properties, slot, replacement | selection, DnD, activity, actions | Implemented |
| Subagent rows: nesting under the parent, the *Subagent of …* label and hover line | inside `sidebar.session-row@1` (the row keeps its agent mark); the *Parent Session* fact carries the nesting parent and *Side Chat* stays fork-only | existing row contract, no new seam | the lineage and nesting, start authority and bounds, the parent's running permission posture as the ceiling, stop authority over a subagent's turn, report-back by mail, the archive cascade with its parent, and the Subagents tool switch, all host-only because they decide what an agent may start, stop and run under, and who answers for it | Implemented |
| Session identity | `sidebar.session-identity@1` | replacement | activity precedence and row shell | Implemented |
| Sidebar backdrop | `sidebar.backdrop@1` | under-content hook: an overlay whose top is `.proceed`, admitting only a `backdrop` image and a Metal surface | legibility ceiling, frame cadence and the visibility hold, pointer passthrough, reduced motion, accessibility silence, layering beneath the theme's navigator well | Implemented |
| Display panel backdrop | `display.backdrop@1` | the sidebar backdrop's under-content hook, unchanged | the same five, plus layering above the panel's themed ground and beneath its tab row and content; hosted tab content (browser, review, simulator) stays opaque over it | Implemented |
| New-session composer backdrop | `composer.backdrop@1` | the sidebar backdrop's under-content hook, unchanged; a Metal surface also reads the hero and prompt-box frames as `uniforms.focus[0]`/`[1]` in `uv` | the same five, plus layering beneath the greeting, chips, prompt box and actions; the layout those regions describe, and their contents (only geometry crosses); text input, focus and submission are never re-parented | Implemented |
| Custom surface theme and moment signals, surface picture | `theme.*` and `moment.*` host signals; `ExtensionMetalSurface.texture` | scalar readings and one package image on the existing Metal surface contracts | which theme variant applies per appearance and its resolved colours, which events are moments and their edges, the pulse shape, the motion hold, the mood monitor's lifetime, the image read/decode limits and upload, the placeholder | Implemented |
| Theme particles, logo motion, header band | theme document: `ThemeBackdrop.particles`, `sidebar.brand.motion`, `sidebar.brand.band`, `title.color` | theme-selected host presentation from a fixed vocabulary (styles, shapes, beats) | particle budgets per placement, the ambient opacity ceiling, the visibility hold, Reduce Motion / Theme animations / Low Power Mode, pointer passthrough, accessibility silence, band and title contrast gates | Implemented |
| Theme arrival transition | theme document: `variants.<kind>.transition` | theme-selected host presentation over each main window | which switches play one (deliberate picks only), timing bounds, the swap moment, finish-the-first on a second pick, pointer passthrough, accessibility silence, every reason to apply at once | Implemented |
| Theme sprites, pinned pictures | theme document: `variants.<kind>.sprites`, `ThemeParticles.sprites`, `ThemeBackdrop.ImageLayer.alignment` | theme-selected pictures on host-owned particle motion; host-placed images | the per-placement budget shared across every sprite cell, normalised 128-pixel sprites, the ambient opacity ceiling, the visibility hold, Reduce Motion / Theme animations / Low Power Mode, clipping to the region | Implemented |
| Sidebar mascot | theme document: `sidebar.mascot` | theme-selected pose pictures and looping motions from a fixed vocabulary | the mood itself (`AgentMoodMonitor`), mood ranking and pose borrowing, placement beneath the list with reserved list breathing, pointer passthrough, accessibility silence, the hold (poses still change), stream budgets | Implemented |
| Theme moments, words, Dock icon | theme document: `variants.<kind>.moments`, `variants.<kind>.words`, `sidebar.logo_in_dock` | theme-selected shower, sound and two copy slots | which events exist and their edges, which events may shower (never a finished turn), one-at-a-time cooldown, the Theme sounds setting, frontmost-only sound and the silence gate, every state word and accessibility label, the Dock plate and the never-upscaled mark | Implemented |
| New-session composer welcome | theme document: `variants.<kind>.welcome` (backdrop, mark, `mark_size`, greeting, caption, scrim) | theme-selected host presentation from a fixed vocabulary: a backdrop through the shared dressing, one of four marks, `{token}` lines with conditions and weights (a `{fact:KEY}` line shows a scalar an extension publishes through `facts.provide`), a type style, two veil strengths | the layout (prompt at the foot, hero centred above, hidden when the pane is short), the pick-on-arrival rule and the re-pick only when the words change, every token's value and the localized daypart words, a fact's lookup chain, wording, 64-character cap, freshness and in-place re-render (Mac only), the app's own greeting as the fallback, the manager's brief, the on-the-minute re-render that runs only while the composer is seen, the mark's mood source and bounds, the veil reach and ceiling, the extension plane above the theme's backdrop, pointer passthrough and accessibility silence for every decorative layer, the hold | Implemented |
| App theme preview (`preview_app_theme`) | — | host-only | sample rows instead of the user's data, the one-turn palette swap and restore, still frames for motion | Host-only |
| Workspace navigator | `ui.workspace-navigation` or the signed native PluginKit navigator contract | complete semantic navigator, optionally augmented with a host-evaluated pipeline; native plugins receive bounded typed rows and visible-row enrichment | shell and menu, user selection and persistence, Native/failback route, declaration and fact validation, evaluation and virtualization, theme and accessibility, source-session activation, change-request truth and credentials, and intent availability, revalidation and execution | Implemented |
| Native plugin pane sections and commands | versioned PluginKit bundle declarations, shared by Threading's plugins and approved external plugins | plugin-authored section views, titles and command presentation | signature and approval gate, metadata bounds and validation, command identity/conflicts, placement, tab lifetime, restoration, theme and capability admission | Sections and commands implemented; contextual routes remain planned |
| Standalone terminal row | — | host-only | selection, shell/foreground-command status, row actions | Host-only |
| Native and mobile work organization controls | — | host-only | project ownership, chat/terminal type membership, stable within-type order, direction persistence, mobile three-chat and Mac five-chat preview/disclosure (the Mac's staged by `SidebarChatPreview`, published to navigators only as the `chat-preview` option), hidden activity counts and scroll return | Host-only |
| Archived conversations browser | — | host-only navigation/filter around existing additive Archived settings slots | archive chronology/search, provider lifecycle truth, Restore/Delete authority, bounded virtual list | Host-only |
| Automations editor and remote controller page | — | host-only | execution owner, schedule/revision identity, permissions, run surface (chat or terminal), SSH trust, activation, archive eligibility and durable run results; themes customize shared controls | Host-only |
| Usage Agents breakdown and remote worker usage sheet | — | host-only | attribution (host billing, no double counting between transcript ledger and controller cells), host freshness/staleness and unread-is-not-zero, bounded paging, receipt coverage, budget revision and the always-asked `changeWorkerBudget` confirmation; themes customize the shared ledger table and controls | Host-only |
| WebExtension development workbench | — | host-only | checkout and target identity, browser/process lifecycle, diagnostic provenance, instrumentation, source confinement and test verdicts; themes customize shared controls | Host-only |
| Remote hosts settings (machine list, state, setup) | — | host-only | ssh destination validity and trust (the person's own `known_hosts`), component digests and download, host preparation/upgrade truth, which projects a removal moves back to this Mac | Host-only |
| One-year sign-in card (Agents & Accounts) | — | host-only | token custody in Threading's Keychain item, format validation, delivery to the one login's processes through their environment only, the always-asked store confirmation, the visible models-only caveat, expiry status and Reset Everything erasure | Host-only |
| Settings ▸ Companies (the switch, a card per company built from the All Accounts fleet's rows, project tokens, suggestions, Other Accounts) and the project row's **Company** submenu | — | host-only; the settings kit, `AccountUsageFleetRowView`, `ThemedTokenFlowView` and `SettingsProposalCard` carry the theme | which logins are a payer's and in what order, the pick and the two switches (consent to automatic spending and switching), each project's choice and the automatic answer, name uniqueness, deletion without confirmation and what it returns, the Next chat marker, accessibility | Host-only |
| Chat checkout move controls (session menu, Tools policy, agent approval) | — | host-only | canonical checkout identity, durable ownership transaction, turn/input fence, authority audit and runtime resume | Host-only |
| Native project visibility and footer controls | — | host-only | hidden project identity and persistence, show-hidden filtering, human-input unhide policy, command routing and shortcut ownership; replacement navigators keep their own presentation | Host-only |
| Command palette | — | host-only | command identity and availability, focus/dismissal, bounded search, shortcut ownership/conflicts, explicit target collection and last-moment invocation checks | Host-only |
| Mobile collaboration presence | — | host-only | authenticated participant identity, self exclusion, per-person viewing/typing truth, socket lifetime, settings and accessibility | Host-only |
| Mobile terminal key bar | — | host-only | Direct/Compose resolution, collaboration override, PTY encoding, input permission, the Mac-chosen input clear, modifier/press lifecycle, haptics, accessibility, user-authored layout fallback | Host-only |
| Mobile terminal return-to-end control | — | host-only | emulator scroll-end truth, TUI/local ownership, follow-mode transition, motion and accessibility | Host-only |
| Mobile agent action tray (`show_actions`) | — | host-only | exact command/URL identity, bounds and expiry, foreground tap, input permission, insertion without submission, URL handoff and scoped dismissal; themes style shared mobile material | Host-only |
| Mobile terminal selection quote tray | — | host-only | selected-text snapshot, bracketed-paste decision, insertion/submission path, removal, accessibility | Host-only |
| Mobile session usage/action disc | — | host-only | provider/account identity, usage truth, session action, menu and accessibility; device-local account-badge preference changes only the overlay | Host-only |
| iOS usage widgets | — | host-only | pinned pairing/account identity, owner authorization, snapshot freshness, reset meaning and validated deep links; account selection is user-configurable and WidgetKit owns system chrome | Host-only |
| Mobile connection reuse settings and metrics | — | host-only | authenticated transport lifecycle, mirror detach/resume truth, bounded pool policy, privacy-safe telemetry | Host-only |
| Mobile connection details panel | — | host-only | active-route and address truth, endpoint ordering, certificate verdict, bounded network inspection, refresh authority and device-local clipboard policy | Host-only |
| iOS saved-pairing recovery | — | host-only | protected-data availability, credential validation and custody, retry, write authority, selected Mac and deferred notification/widget navigation | Host-only |
| Local iOS diagnostics settings | — | host-only | independent consent, pairing and authorization, request nonces, evidence allowlist, screenshot policy and bounded custody | Host-only |
| Sentry app diagnostics settings | — | host-only | exact device-local consent, SDK lifecycle, payload sanitizer, sampling and immediate revocation | Host-only |
| Main-thread stall readout | — | host-only | main-queue watchdog truth, bounded incident and trace recording, local opt-in and disclosure of active semantic spans | Host-only |
| Session hover card | `sidebar.session-hover-card@1` | hook, replacement | hover, popover, session lifecycle | Implemented |
| Toolbar banked-reset count | — | host-only | account identity, provider-reported inventory, unknown/zero distinction, expiry, credential consent and refresh pacing; themes style the count; details reuse the existing account-usage popover customization seam | Host-only |
| Account usage popover | `toolbar.account-usage-popover@1` | hook, replacement | refresh, account selection, hover survival, reading-source wording, and the keychain **Allow…** offer with the prompt it starts | Implemented |
| All-account usage fleet | — | host-only | discovery/refresh pacing, current-account identity, migration eligibility/action, keychain grant offer/action, bounded scrolling and popover lifecycle | Host-only |
| Composer identity menu usage meters | — | host-only | account routing and eligibility, usage truth (the provider's percentage, the window clock's tick and each window's reset), the menu-wide line plan that keeps every `5h` and `7d` in one place, keyboard navigation and the spoken reading; themes style the shared menu row | Host-only |
| Usage analytics section switch | — | host-only | selected native analysis, retained chart state, keyboard and accessibility navigation | Host-only |
| Banked usage reset actions | — | host-only | exact account and credit identity, fresh confirmation, provider idempotency, authoritative post-read, owed-continuation release | Host-only |
| Curfew surfaces (draft moon button and chip, chat chip, sidebar Curfew fold, strip source, Settings section) | — | host-only | the deadline and its instance identity, hold admission, the wind-down record, interrupt/stop decisions and their receipts, the watched-turn rule, Lift | Host-only |
| Account setup and reconnect | — | host-only | exhaustive supported-runtime identity, truthful sign-in owner, isolated-home routing, child-process lifecycle, login verification, credential non-capture, native failure and installation fallback | Host-only |
| Custom-limit authoring | — | host-only | account/window identity, numeric validation, rule semantics, persistence, bounded history work, keyboard and accessibility contract | Host-only |
| Start composer accessories | `composer.session-start@1` | protected horizontal hook | text input, submission, keyboard, drafts | Implemented |
| Reply composer accessories | `composer.conversation-reply@1` | protected horizontal hook | text input, submission, keyboard, stream/permission state | Implemented |
| User message | `conversation.user-message@1` | protected vertical hook | transcript order, content, turn boundary | Implemented |
| Assistant message | `conversation.assistant-message@1` | protected vertical hook | transcript order, content, streaming lifecycle | Implemented |
| Tool call | `conversation.tool-call@1` | protected vertical hook | result attachment, running state, expansion, transcript order | Implemented |
| Tool run disclosure (one line for consecutive calls, naming the call in flight) | — | host-only | what each call is (`ToolIdentity`, never command text), counts and failures, whether a call is running — the surface's working state, never inferred from a missing result — disclosure state, transcript order | Host-only |
| Permission card | `conversation.permission-card@1` | display-only protected hook | queue, context, decisions, remote mirroring | Implemented |
| Display-pane header | `display.pane-header@1` | protected command/status hook | tab ownership, close/select/order, overflow, persistence, `+` menu | Implemented |
| Pane header iPhone button | — | host-only; a `ThemedIconButton` in a `ToolbarButtonGroupView`, its menu the pane's own screen menu, its secondary click the same choices plus the plugged-in switch, also a View command | USB presence and CoreDevice trust, exact hardware identity, the panel route, capture and camera consent, and later the sharing approval | Implemented |
| Display tab header | `display.tab-header@1` | display-only `after-title` slot | identity, active state, close/select, ordering, overflow | Implemented |
| Session Overview body | — | host-only | Activity attribution and lazy tree, usage/accounting truth, Info polling/process controls and command-line disclosure/port routing, section lifecycle, persistence and empty-panel fallback | Host-only |
| Subagents navigator and child transcript | — | host-only | child identity/hierarchy, lifecycle and transcript availability, bounded paging, provider progress and usage truth, selection/reveal routing | Host-only |
| In-panel iOS Simulator workspace and device tiles (iOS and Android members) | — | host-only | Exact device/member identity (CoreSimulator UDID, AVD or adb serial), the emulator gRPC key grant, collection admission, saved layout/order/selection, boot leases, per-device consent and agent targeting, framebuffer/input authority, shared device transactions, viewer budget and fallback truth | Host-only |
| In-panel physical iPhone body | — | host-only | exact paired hardware identity, trust and developer-service/media/HID capability truth, capture lifetime, input grant and fail-closed DisplayService/HID authority | Host-only |
| Show This iPhone in the iPhone app's Workspace: the row, its one-time notice and the system broadcast picker it opens | — | host-only; a themed Workspace row and `themedAlert`, then iOS's own Start Broadcast sheet | which Mac and chat receive the screen (the active pairing and the App Group handoff), whether the row is offered (`phone-broadcast` and the embedded extension), the notice and its once-per-phone record, the preferred extension with no microphone, and iOS's own consent sheet and red indicator, which nothing draws over or presses for the person | Host-only |
| Simulator scenarios: Scenarios button and menu, step band, Scenario Help | — | host-only | Discovery and bounds of the project's `.threading/scenarios.json`, launch and link delivery per platform, device targeting, the public-transaction rule, the iOS link drop's location checks, step order and band state | Host-only |
| Simulator presenter window, recording badge and screen menu | — | host-only | The same device lease, consent route and stream demand as the pane; recording state; the touch style burned into shared and recorded pixels; the last 30 seconds' ring, held in memory, and the movie it hands to the chat; whether the chat's agent may see a personal screen, the tab's permission and the look `screen_view` takes | Host-only |
| Session corner card | `session.corner-card@1` | display-only placement slot, disclosure detail | card navigation, visibility, activity and usage truth, refresh, the whole reveal gesture | Implemented |
| Launch failure surface | — | host-only | the runtime's captured words verbatim, exit classification, retry, the report path's review-before-send rule, repair eligibility and the working-copy boundary | Host-only |
| Private issue-report form | — | host-only | evidence selection and paste, review/removal, share-safe bounds, original-file custody, backend projection, delivery and outbox receipts | Host-only |
| Agent problem reporting (`report_problem`) | — | host-only MCP capability | authenticated session identity, worker and rate admission, content/image bounds, original custody, fixed private backend and durable delivery receipts | Host-only |
| Browser annotation canvas and inline note editor | — | deliberately host-only | page/frame identity, picking, user-authored provenance, draft save/cancel/delete, pending revisions and session delivery, keyboard focus, scroll dispatch and origin authorization | Host-only |
| Attachment preview body | `attachments.preview@1` | exclusive preview-body replacement, offered rather than owned | turn grouping/collapse and chronology, filter, selection, Open in, reveal, delete, pruning, the too-large refusal, editable annotation receipt/revisions and the inspector rail | Implemented |
| Background sessions (quit choice, launch band, Advanced list) | — | host-only | which children the daemon holds and their identities, the quit answer and what it stops, registration and its removal rule, the stop's attach-then-kill, bounded survey and viewport | Host-only |
| Trigger center, source connection and activation approval | — | host-only | credential custody, exact immutable revision, project and permission authority, daemon health, queue/run truth and pause/activate actions | Host-only |
| Probe sources: rows, editor, secrets sheet and probe approval sheet | — | host-only | the approved SHA-256 of exactly what runs unsandboxed, executable/script paths, environment keys, Keychain secret custody, schedule, changed-since-approval health and manual-poll authority | Host-only |
| Command-line tool installation (Advanced row) | — | host-only | which tools are public, the shim directory and its refresh, what in a user's `~/.local/bin` may be written or removed, the login-shell `PATH` reading, the refusal to edit a shell profile | Host-only |
| Managed iPhone tooling installation (Advanced row) | — | host-only | explicit network consent, PyPI source and package identity, the app-owned environment, version validation, atomic activation and rollback, stale-version cleanup, and which bundled feature receives the executable path | Host-only |
| Command-line tools on launched `PATH` (Advanced switch) | — | host-only | the environment composed for every shell and agent, prepend-never-substitute, the absent-`PATH` refusal | Host-only |
| Update channel picker | — | host-only | which builds the updater accepts, the default a build resolves to, the feed override, the versions Sparkle compares | Host-only |
| Managed agent installations, selection, rollback and model support guidance | — | host-only | pinned publisher artifact trust, executable/version identity, account separation, atomic activation, failure truth and explicit install/update/rollback authority | Host-only |
| Hosted-service environment picker (Developer Settings) | — | host-only | selected control-plane identity, public Release's production lock, credential and push-registration isolation, live Hosted Direct replacement | Host-only |
| Project remote host (project menu editor, row marks, session hover line) | — | host-only | which machine a project's agents run on, host validation, the public-build refusal, the always-visible mark and its accessibility, launch routing | Host-only |

The background-sessions surfaces remain host-only because each of the three is a **decision about
somebody's running work**, not a presentation of it. The quit choice ends processes or does not;
the list's Stop ends one; the switch beside it registers or removes a launchd agent whose
`unregister()` kills the running helper. None of that is a layout, and a replaceable presentation
of it would be a surface that can misname which agent it is about to stop. The facts behind them
are already published where an extension can reach them honestly — a session's activity and its
runtime — and what is missing for an extension that wants to *act* is a typed background-session
entity with the daemon's identity in it, not the box the rows are in. The launch band is a
`PaneNoticeView`, which is host chrome for the same reason every other band is.

The project remote host is host-only for the same kind of reason: it decides **which machine a
project's agents run on**. The editor validates what `ssh` would misread before anything is saved,
a public build refuses to launch such a project rather than running it here, and the row marks and
hover line exist so the setting can never be invisible. A replaceable presentation could hide the
mark or name a different host than the one a launch will use. The marks sit outside
`contentContainer` and the extension `after-title` slot, beside the conduct mark, and the host is
not published to navigators as a fact.

The Trigger center remains host-only because its rows and sheets are authority receipts rather
than replaceable decoration. Threading owns the source credential, exact immutable revision,
target project, read-only and local-edit stages, launch-agent health, durable queue state and the
last-moment activation/pause checks. Agents configure it through typed MCP tools that can create
only inert drafts and invoke a host approval; extensions do not get a second presentation or
mutation path that could claim a different rule is active.

The approval review those sheets show (`AutomationReview`, drawn by `AutomationReviewView` through
the shared `FactSheetView`) stays host-only for the same reason. It is the receipt for one exact
revision: project by name and folder, timing, agent with model and effort, the login a run
resolves to — flagged when nothing was chosen or the chosen login is missing, since a run once
silently started on an expired default — permissions, time limit, after-success behaviour, the
revision identity, and the full instructions in the sheet's single scrolling column. Event,
source and conditions appear only for event rules. Themes style the labels and scroller; no
extension can reword, reorder or omit a fact.

The probe approval sheet (`TriggerProbePresentation.approvalRequest`) reuses the same view as the
receipt for a different authority: running a person's own program unsandboxed. It states the
executable, script, the whole SHA-256 the daemon will check before every run, the schedule,
arguments, environment keys (never values), secret names with any not yet stored flagged, the
timeout and event bound, the revision, and a fixed "Runs unsandboxed" warning. Probe rows show
approval and daemon health — including "Changed since approval" — and offer Run now only for an
approved probe, and Delete (a confirmed tombstone that keeps history). Agents reach probes only
through `manage_automation`'s `draftSource`, which writes a paused, unapproved draft; there is no
tool, extension slot or theme seam that approves or deletes one. The editor's schedule controls
are the automation editor's (`AutomationScheduleFields`), not a second component.

An automation's own page (`AutomationDetailHeaderView` over the same `AutomationReview` facts)
is host-only for the same reason as the sheet: its state word, its Run now / Pause / Delete
actions and its settings are the receipt for what will run. Themes style its controls, labels
and inks; no slot adds, reorders or relabels an action or a fact.

The two command-line-tool surfaces remain host-only for the same reason as the rows above them,
one step sharper: both write outside anything Threading owns. One creates and deletes a symlink in
the user's own `~/.local/bin` and reads what their login shell exports; the other changes the
`PATH` of every process this Mac's agents will run. A replaceable presentation of either is a
surface that can misname the path it is about to write, or say a switch is off while it is on. The
facts behind them are already published where an extension can reach them honestly — the settings
catalogue describes both rows, and neither is remotely mutable by construction.

The update channel picker remains host-only because it decides which software this Mac will
install. Its two levels are exactly the subscriptions Sparkle can honour, its resolved default
comes from the running build's own channel so a directly downloaded beta is not filtered into
silence, and nightly is deliberately absent because a date version outranks every release and
choosing stable again would strand the user. A replaceable presentation of that could offer a
level the updater does not accept, show a level other than the one in force, or name nightly as a
one-click option. An extension that wants to know what somebody receives should ask for a
published typed subscription value, not for the control that sets it.

The developer-only hosted-service environment picker remains host-only because it selects an
authentication and delivery authority, not a themeable label. Threading owns the production-only
public Release policy, the separate Keychain accounts, the origin attached to every opaque push
registration, and the live replacement that leaves unrelated listeners alone. A replaceable
presentation could claim Development while production credentials remained active, which would
make a security boundary visually false. An extension that eventually needs a custom hosted
service needs a typed, validated service configuration contract; it must not replace the
first-party environment picker.

The launch failure surface remains host-only because its content *is* the evidence. The whole
surface exists because an agent's account of why it would not start was being destroyed, and a
replaceable presentation of that account is one that can paraphrase, truncate or restyle the one
text nobody should be reading second-hand. The repair route compounds it: the offer's eligibility,
the working-copy boundary and the "checked, backed up, then asked" sequence are a safety contract,
not a layout. An extension that wants to act on these failures should ask for a published typed
failure record to observe, not for the box the words are in.

The standalone terminal row remains host-only because no published extension entity or data
capability represents its live shell. Exposing replacement presentation without that authority
would create a visual contract that cannot truthfully describe the process behind it. Threading
therefore keeps its identity, selection, foreground-command spinner and lifecycle actions
host-owned; a future public row starts by publishing the typed terminal context rather than by
leaking the AppKit cell.

The built-in macOS sidebar and iOS dashboard organization controls remain host-only navigation
chrome. They arrange existing public or host-only rows without changing those rows' presentation
contracts. Threading owns persisted project membership, chat-versus-terminal classification,
stable order inside each type, direction persistence and phone-local project disclosure state; allowing a replacement control to
contradict any of those facts would make the same terminal appear to have different ownership
across surfaces.

That boundary does not make the leading macOS navigator host-only. `ui.workspace-navigation`
lets an extension replace its interior with a complete semantic navigator, optionally augmented
with a host-evaluated pipeline. For a pipeline, the extension declares presentation, fact
consumption, bounded static and registered-fact Group/Sort controls, and eligible `pin`, `unpin`,
and `archive` row intents.
Threading still owns the surrounding shell and menu, the user's persisted navigator and option
choices, the permanent Native and generation-failback route, declaration/fact validation,
background evaluation and viewport realization, theme and accessibility, source-session
activation, and availability, last-moment revalidation and execution of those named intents
through native persistence and lifecycle paths.

The signed native navigator tier uses the same ownership rule for richer presentation. A plugin
may compose DesignKit controls and display the bounded provider-neutral change-request summary
attached to a visible session row. Threading chooses the repository/provider connection, keeps
credentials in Keychain, performs local Git and remote reads off the main actor, validates the
published HTTPS URL, and executes `openChangeRequest`. A plugin cannot fetch a forge directly or
turn summary presentation into source-control authority. The default Native navigator remains
unchanged unless the user selects the plugin.

The Archived browser is the lifecycle side of that same host-only navigation boundary. Threading
keeps the archive timestamp and ordering, search semantics, provider synchronization, and the
Restore/Delete actions whose labels promise durable effects. Extensions may continue adding
individual settings fields to the Archived page through the existing settings registry; they do
not replace the archive rows, filter, or lifecycle controls.

Idle process retention is host-only lifecycle policy. Threading alone combines provider turn
truth, pending local input, checkout-move fences, remote viewers, durable resumability, and daemon
process ownership before it may turn a live agent into a dormant conversation. Extensions may
publish their existing session presentation and settings fields, but cannot replace the retention
controls, claim a protected session is safe to stop, or issue the daemon deadline behind a label
the host did not evaluate.

Moving a chat between checkouts is the durable half of that same boundary, so its shared session
menu, Tools policy and approval sheet remain host-only too. Threading owns canonical repository
and worktree identity, the atomic session/project transaction, the active-turn input fence, the
authority classification and audit record, provider transcript custody, and the point at which
the same conversation may resume. A replaceable surface could otherwise display a branch as the
target while committing another checkout, release input before the turn checkpoint, or claim an
agent-initiated move was explicitly requested. Extensions may still customize the surrounding
session row and header through their existing contracts; no new checkout-move component or data
authority is introduced.

The command palette remains host-only even though extensions may contribute semantic commands to
its registry and declare that Quick Open should collect a project identity. Threading owns the
project option set, query and keyboard state, the 100-row presentation cap, shortcut conflict
policy, input prompts, project/session-target revalidation, overlay dismissal and the one host
invoker. An extension may customize its command's published title, detail, icon, scope, default
shortcut and semantic input prompt through the command contract; it may not replace the shell and
visually claim a disabled command, stolen shortcut or stale target is executable. A project-row or
menu invocation continues to use host-owned context and never lets the extension substitute a
different project behind the label the person selected.

The same holds for the settings destinations the palette now offers beside those commands. An
extension's settings pages, its own fields, and the fields it adds to a Threading page all become
palette rows automatically through the existing settings contract — the extension declares titles,
descriptions and options, and the host owns the catalogue projection, the identity, the ranking
against real commands, and the reveal. There is no new seam here and no new declaration to make: an
extension that can already put a field on a settings page can already be found by its name.

Splitting General into Sidebar, Chats, Notifications and Integration (2026-09-29) added no host
page to that contract. `ExtensionHostSettingsPage` is a stable, versioned list, and an extension
field already appended to General keeps appearing there; the four new pages declare no `hostPage`,
because none is a subject an extension needs a field on — the sidebar's order, a new chat's
defaults, Threading's own sounds, and what Threading writes into a CLI's configuration are all
host policy. Opening one of them to extensions is a separate decision with its own entry here.

The Current Theme page's **Theme Options** (2026-10-05) is the same contract shown in a second
place, not a new seam. When the active app theme comes from an enabled extension that declares
settings, the page renders that extension's fields with the host controls its Settings page uses,
writing the same store; the extension declares nothing new and cannot choose to appear there or
not. The pairing is what earns the placement: options such as a theme overlay's "Perimeter comets"
shape the theme the person is inspecting. A field declared `appliedBy: host` is applied by
Threading through the extension's own setting-bound surface inputs, so a render-only extension that
never reads its requests can offer options without being rolled back or stopped over a request it
never answers; the phone receives the resolved constant, never the setting.

The mobile terminal key bar is host-only even though its key order, top-or-bottom row placement
and solo Direct/Compose choice are deliberately customizable by the person using that phone. Its
presentation is inseparable from the collaboration rule that temporarily requires atomic
Compose, permission-gated PTY writes, DECCKM/xterm encoding, latching and live two-finger
modifier state, touch cancellation,
haptic and accessibility feedback, attachment upload/custody and path insertion, the input
clear whose keys the Mac chooses per runtime, and the device-local archive's validated fallback. Letting an extension replace that shell could show a
key, file, input mode or pressed state that the host did not authorize. Threading owns those
behaviors and the complete interactive cap; the built-in keyboard editor remains the one
presentation customization seam.

The mobile terminal return-to-end control is host-only because its presence is an emulator claim,
not decoration. Threading retains the exact reachable scroll end, whether one finger belongs to
the TUI or local history, the action that cancels the current UIKit gesture velocity before it
clears manual scrollback and resumes follow mode, and the control's accessibility and Reduce
Motion behavior. An extension cannot replace the arrow or its visibility without risking a
control that claims local content is below while the program actually owns that gesture.

The mobile terminal selection quote tray is host-only for the same reasons. A chip stands for
text the person selected in the terminal and chose to send; the host owns that snapshot, decides
whether it travels as one bracketed paste from the emulator's seeded mode, writes it to the PTY
or into the atomic line submission, and removes it. An extension drawing the chip could show
lines that are not the ones about to be sent.

Mobile connection reuse settings and metrics are host-only because their presentation states
transport facts that an extension cannot observe or enforce. Threading owns authentication,
subscriber detachment, viewport/presence/input-control release, resume authorization, expiry and
capacity bounds, and the privacy boundary of the aggregate counters. An extension may not replace
or relabel this page and claim a socket is cheap, parked, reused or private when the host lifecycle
does not say so.

The mobile connection details panel is host-only for the same truthfulness and security reasons.
It names the route that actually answered, the address and request timings captured by that
attempt, the ordered fallback routes, the certificate verdict from the pinning delegate and the
phone's bounded interface snapshot. Threading retains the refresh action and the device-local
clipboard policy as well as those facts; a replaceable panel could otherwise claim an unverified
address is pinned, mark the wrong route active, or export network details beyond the phone. No
extension component or host-data authority is introduced for this diagnostic surface.

Local iOS diagnostics settings are host-only because the switches are the visible consent
boundary for a content-bearing evidence route. Threading must keep each device's opt-in paired
with owner authorization, the selected LAN route, single-use request ids, the fixed structural
allowlist, screenshot provenance and bounded custody. An extension may not replace or relabel
these settings and claim evidence or an error screenshot is disabled when the host would still
accept or collect it.

Sentry app diagnostics settings are host-only because their switches are the visible consent
boundary for a third-party diagnostic channel. Threading must keep the displayed state identical
to the SDK lifecycle, enforce the payload sanitizer and sampling policy, and stop new reports as
soon as consent is revoked. An extension may not replace or relabel the surface and claim
reporting is off while the host SDK remains active, or offer data classes the host refuses to
send.

Mobile notification settings and their automatic turn-completion trigger are host-only because
the switches are the visible consent boundary for APNs delivery and the trigger states a runtime
fact. Threading retains notification authorization, authenticated recipient scope, provider-neutral
turn boundaries, foreground suppression, deduplication, sound policy and deep-link validation. An
extension may request a bounded notification through the separately brokered extension capability;
it may not replace these settings or claim a turn finished when the host activity model did not.

The sidebar workload analyzer is deliberately not a second extension component around the brand
row. It is one presentation of an existing theme-owned slot: any installed theme may select the
spectrum material, while `SidebarBrandView` keeps the exact operational facts and accessible
wording host-owned. Publishing replacement UI here would either expose no useful data or require
a new brokered app-wide activity capability; theme selection provides the useful customization
without turning runtime state into presentation authority.

Account setup and reconnect remain host-only because the presentation is inseparable from an
authentication boundary. Threading must keep the selected provider paired with the exact
`CLAUDE_CONFIG_DIR`/`CODEX_HOME`, own cancellation and timeout of the child process, verify through
the provider before registering a location, and preserve a native missing-CLI/install-guide
fallback. The provider CLI owns the browser UI and credential. Allowing an extension to replace
this surface could visually claim a different provider, solicit a credential, or report success
without the host's verification; additive decoration has no use worth that ambiguity.

Custom-limit authoring remains host-only because its visible percentages are executable account
policy, not decorative Settings copy. Threading keeps the selected account and provider window
paired with the exact metric, validates whole-number bounds before dismissal, converts a reserved
share to its complementary pace allowance, bounds rolling history to one week, persists the rule,
and retains the keyboard, focus and accessibility contract of the modal. An extension may present
its own settings, but cannot replace this surface and visually claim that Threading will enforce a
different bound from the one the host stored.

The all-account usage fleet remains host-only for its first contract because it is an operational
surface rather than one account's replaceable reading. The host owns enabled-account discovery,
provider refresh pacing, which login is current, the bounded virtual viewport, and the exact
`SessionMigration` eligibility and move action for the conversation under the toolbar. Publishing
its presentation requires a typed, bounded multi-account usage contract; the existing
`toolbar.account-usage-popover@1` remains the customization point for one account's reading.
Its table layout strengthens that boundary rather than loosening it: which windows head a column
and how wide each is are decided across the whole fleet so every login's bar stands under one
heading, which no per-account contribution could take part in, and the keychain grant is one
fleet-level action for every waiting login.

The Usage analytics section switch remains host-only navigation over Threading's prepared
Consumption and Limit-history truth. Threading owns which retained native column is visible, its
keyboard and accessibility state, and the promise that switching does not rebuild or reset either
chart. Extension-contributed Usage settings remain additive sections outside this switch; a
replacement switch must not gain authority to hide or relabel their content.

Banked usage reset actions remain host-only because their presentation is part of an irreversible
account-mutation boundary. Threading owns the exact login and provider credit, the fresh
confirmation, the idempotency key, the authoritative post-read and the account-scoped release of
work that already owed a continuation. An extension may add explanatory Usage content, but cannot
replace the action, report an unverified success or expose it as an agent-callable tool.

Session Overview is host-only because its two sections expose host-owned operational truth rather
than a presentation-only document: exact versus observed work attribution, transcript-accounted
usage and price provenance, live processes, terminate confirmations, listening-port routing,
filesystem hydration and bounded lazy loading.
The host also owns the section lifecycle—only the visible reading may poll or attach—and the
synthetic, non-persisted Overview shown when a person opens an empty panel. Extensions can still
compose into the surrounding `display.pane-header@1` and `display.tab-header@1`; publishing the
body would require separate typed, brokered data contracts rather than access to these controllers.

The Subagents navigator and child transcript remain host-only for the same operational reason.
Threading owns which provider identities are the same child, their parent/child relationships,
whether a transcript is actually openable or revealable, lifecycle settlement across renderer
switches and relaunch, the 40-row page bound, and the usage provenance attached to a child. The
richer row may present the task, configuration, progress and latest activity already in that
host-owned projection; it does not grant an extension authority to replace those facts or the
selection route. A future public surface starts with a bounded typed child snapshot rather than
access to the timeline controller.

The in-panel iOS Simulator is host-only because its presentation is also an authority boundary.
The selected UDID, whether Threading may shut it down, which session and agent may control it,
whether a hidden tab consumes framebuffer work, and whether the direct helper or public fallback
is active must remain one host-owned truth. An extension replacement could falsely present a
different device or claim live input while holding neither lease nor consent. Extensions may
still decorate the surrounding `display.pane-header@1` and `display.tab-header@1`; a future safe
device-status component begins with a typed brokered snapshot, not access to CoreSimulator or the
framebuffer controller.

The Simulator's presenter window, recording badge and screen context menu are host-only for the
same reason: they are views of that one pane's truth, not new surfaces with their own. The
presenter mirrors the pane's frames and hands its gestures back to the pane's consented input
route, and it keeps the stream alive as a viewer; the badge is the stop control for a recording
the pane owns; the menu's rows are the pane's own actions. A replacement could show a device the
lease does not hold, or a "not recording" state over a running recording. The touch style is a
user preference with fixed colours rather than a theme or extension seam, because it is burned
into movies and shared pixels that outlive the app's theme.

Image annotation persistence and publication remain deliberately host-owned inside the existing
attachment-preview contract. A replacement preview may draw the file body, but it cannot replace
the editable annotation document, claim that a revision was added to chat, or alter the stable
receipt that links a composer/transcript back to that document. Those are user-authored state and
transport truth, not preview presentation.

## Project hover-card precedent

The project-metrics hover proved the complete presentation pattern:

```text
ProjectRowView hover shell
└── NSPopover owned by Threading
    └── fixed-width/inset composition host
        └── extension hook A
            └── extension hook B
                └── selected replacement or native project metrics
```

An extension-only card uses an empty native `.proceed` body. Removing the final contribution
closes that card rather than leaving blank chrome. Native-metrics availability and extension
availability are therefore independent reasons for presentation.

The project-metrics data itself is not part of the visual contract. An extension that only adds CI or
repository information uses existing project snapshots. An extension that needs the exact
language breakdown or repository history aggregates requires a separately reviewed brokered data
capability; UI composition must not become an accidental route to private models. The proposed
bounded contract is recorded in
[`project-insights-extension.md`](../feature-drafts/project-insights-extension.md).

## Named popover gate

Every product popover has a stable `HostPopoverID` in `HostPopoverCatalog.swift`. Its exhaustive
exposure switch must either map the presentation to a public component contract or state why it
remains host-only. Product code creates it through `HostPopoverFactory`; a source-audit test
rejects raw `NSPopover()` construction anywhere else.

The name describes the durable product presentation, not the AppKit object. This prevents a new
popover from being added without making an extension-boundary decision, while still allowing
host-only presentations such as the account icon picker when extensions must not replace an
explicit user-owned choice.

`design.help` is the catalogue's first entry that is not a *place* in the app: `HelpPopoverButton`
is a component, so the same ID names every "?" in the product. That is deliberate. The panel's
body is always the words the surface it stands on already publishes — a remote way in's four
questions, an identity operation's cost — so an extension with something to add about that
surface adds it to *that* surface's contract, and would gain nothing by composing into the
sentence explaining it. What stays host-owned is the affordance: the press, the placement,
Escape, the focus return, and the promise that the same words reach a screen reader from the
button whether or not the panel is ever opened. Moving prose behind a press is only honest while
that promise holds, which is why it is a component rather than a pattern each page repeats.

`extension.node-detail` is host-only for a different reason from the others: its *body* is
already an extension's own tree, so there is nothing in it for a second extension to compose
into, and the surface exists only while a reader holds a row open. What stays host-owned there
is the gesture — the dwell, the placement, the growth limit, the pointer bridge that lets the
pointer cross into it, and the dismissal.

## Backdrop precedent

`sidebar.backdrop@1` is the first contract whose content is drawn **beneath** the host's rather
than beside, around or over it, and the difference is stated as a constraint rather than left to
the author: `proceedPlacement: overlayTop` requires the hook's root to be an overlay whose top is
exactly `.proceed`. The window hook's shape — surface over `.proceed` — is refused here, because
a backdrop composited over the rows is a wash over the words a person reads.

Three things follow from "beneath". The vocabulary is two nodes, a fill-the-column `backdrop`
image and a Metal surface, because nothing under the rows can be read or pressed; the role is
opt-in per contract, so no earlier surface gained a wallpaper when it was added. The plane hosts
an *empty* `.proceed` — the display-pane header's precedent — and sits between the theme's
sidebar ground and the list in the controller's own hierarchy, rather than re-parenting a list
that owns selection, focus and reuse into a tree whose only job is to be under it. And the host
keeps a legibility ceiling of its own (the plane is composited at 60% and content cannot raise
it), a cadence ceiling stated in the contract and clamped in the view, and a hold while the
window is unseen — the frame-rate half being the one place a *contract* states a number the
runtime must obey, so the catalogue and the host cannot drift.

The theme's own dressing stays beneath the plane and a theme's opaque navigator well stays above
it; that layering belongs to the theme, not to the extension.

`display.backdrop@1` and `composer.backdrop@1` are the same contract at two more placements, with
the same constraint values and host-owned behaviour — one `ExtensionBackdropPlaneView` serves all
three, parameterized only by the contract and an accessibility identifier. The display panel's
plane sits directly on its `ThemedSurfaceView` ground and beneath its tab row and content; the
composer's is its root's first subview. Hosted tab content is usually opaque, so the panel's
backdrop shows where the panel is transparent — behind the tab row, around a picture, under an
empty pane — which is the right answer rather than a gap: nothing an extension draws can sit
behind a live browser or a simulator's pixels and change what they say. The same shape is the intended
answer for a display-panel or composer backdrop: a sibling contract at another placement, not a
new vocabulary.

The composer's plane is also the one placement that states **focus regions**: the hero's and the
prompt box's frames, handed to every Metal surface it mounts and uploaded each frame as
`ThreadingSurfaceUniforms.focus` in the fragment's `uv` space (`ExtensionMetalSource.UniformLayout`
fixes the 80-byte layout for the Mac and the phone alike). Only geometry crosses — never the
greeting's words, the draft or the caret — and the layout stays the host's: a shader can frame the
prompt, not move it. Every other placement, and the phone, uploads zeros.

### A theme's decorations go with it (2026-10-05)

Every contract above answers *where* an extension may draw; none answered *when*. An extension
that ships a theme and a backdrop drew that backdrop under every theme the person picked, and
could not even learn which theme was in force. `ExtensionComponentPatch.themeScope: .ownThemes`
(and the manifest's binding `componentThemeScope` floor) is the answer, and it is a host
decision, not a new extension authority: the extension learns nothing about the theme, the
registry decides at every lookup, and a switch re-renders only the targets whose scoped patches
came or went. It applies to every contract — slots, properties, replacements and hooks — because
the question "is this the theme's look or a function?" is the author's to answer per patch, not
the contract's. A Duplicate to Edit copy is the person's own custom theme and wears no
extension's decorations; the phone's projected backdrop follows the Mac's answer. The install
review, the update review and the Extensions page say so when a manifest declares it.

**Gate for a new contract:** nothing to add. Scope is resolved in
`ComponentCustomizationRegistry`, so a new placement inherits it through
`ComponentCustomizationHost` or any lookup through the provider slot. A surface that caches a
resolution outside that path must refresh on `ComponentCustomizationDidChange` like every other.

## Composer precedent

Both composers wrap their existing native `PromptView` in the generic composition host. A
project-scoped start-composer hook and a session-scoped reply-composer hook may add compact
controls on either side of `.proceed`. Their contracts permit only a horizontal stack and
require `.proceed` exactly once; replacement and overlay are forbidden.

This is deliberately narrower than a visual slot or full replacement. It preserves the exact
native input instance—and therefore its text, callbacks, focus, keyboard behavior and lifecycle—
while still allowing useful actions such as templates, context attachment or status. Removal of
the contributing generation removes only its controls and leaves that same prompt instance in
place.

### The theme's welcome on the start composer

The start composer is also the one region a **theme** dresses by name besides the sidebar
(`ThemeWelcome`, see `architecture/themes.md`). It is theme data the host interprets, not an
extension seam, and it changes nothing above: the prompt instance, its hook and the composer's
layout stay where they were. The stack, bottom to top, is the theme's welcome backdrop (the
composer root's own layer, so the extension plane stays the root's first subview), the
`composer.backdrop@1` plane, the theme's scrims, then the hero, chips, box and actions. A theme
may choose the mark over the greeting (the app's, its sidebar logo, its sidebar mascot in the
window's mood, or none), its size, the greeting's and a caption's lines and type, and two veil
strengths. Threading keeps every value a token reads, when a line is picked and re-picked, the
app's greeting as the fallback, the manager's brief, the bounds, and the hold; the decorative
layers take no click and say nothing to accessibility. The greeting and caption remain ordinary
static text to VoiceOver, in the words shown.

The one place an extension reaches these words is a `{fact:KEY}` token, and it reaches them as
data, not as presentation. The provider publishes a scalar (and optionally its label) through the
existing `facts.provide` seam, on a repository, a repository branch or the identity-free
`application` subject; it gains no new capability and learns nothing about the composer.
Threading chooses the subject (the project's branch, then its repository, then the application),
words the value for the person's locale, collapses and caps it at 64 characters, drops it at the
registry's 15-minute freshness ceiling, and re-renders the line already shown — never re-picks —
when it changes. A line without a fresh value is ineligible, so a provider cannot blank the hero.
Facts are not projected to the phone, where such lines are never shown.

## Conversation-row precedent

Conversation rows deliberately do not share one broad contract. User text, assistant markdown,
collapsible tool activity and security decisions have different invariants and therefore
different IDs. Each real native row is retained inside a vertical around-hook with exactly one
`.proceed`; replacement and overlay are unavailable.

Targets may be family-wide or use a session ID from `host.sessions.read`. They do not identify a
specific message and no transcript content enters component context. This keeps UI composition
from silently becoming transcript-read authority. Tool results still attach to the retained
native `ToolCallView`, and permission hooks cannot contain buttons—the native card remains the
only place where Allow or Deny can originate.

Native question forms remain deliberately host-only. Their card UUID identifies one outstanding
request; provider question IDs identify the exact answers inside it. Threading owns validation,
paging, focus, cancel, answer submission and invalidation on provider settlement. A question is
not the permission-card contract: composing into the latter must not create an answer to the
former or gain transcript-read authority. No new extension data or presentation capability is
introduced by this form.

Thinking, notices and the streaming placeholder are not public components. They are transient
states whose durable output becomes an assistant-message row.

The transcript's reading typography and its cross-row text selection (2026-10-13) are host-owned
and add no seam. Themes reach both through existing roles — the reading face follows the
conversation font override and the theme's text scale, and the selection is painted with
`ThemedTextSelection`'s roles — and nothing is exposed to extensions: content an extension renders
into a row is not transcript text, so a selection passes over it and copies none of it, and no
selected text enters component context.

## Corner-card precedent

The floating card over the session's content pane is the first contract whose **slot IDs are
placements**. `session.corner-card@1` names the surface generically — the card shows the
checkout's branch and counters today, and may show agents or attachments tomorrow, so neither
"git" nor any content kind appears in the ID. `top-trailing` is the only corner with a card;
when a leading card ships, it becomes an additive `top-leading` slot on the same contract
version rather than a rename or a sibling component.

The slot's **row** is display-only. Built-in segments own navigation — Git opens Review, the
session receipt opens Overview ▸ Info, and child-agent status opens Subagents — so an extension
button inside the same compact line would fight the host's hit targets. Threading also owns the
usage values and their provider-reported/estimated wording; customization cannot relabel an
estimate as billed cost. Rows ride the native card's visibility. Git, usage or child-agent state
can keep the Session Status Card present without one another; there is still no extension-only
presentation.

"Extensions with more to say use hover cards or a panel" was the answer to that rule, and for
one version it pointed at a door that did not exist: an extension could compose into a hover
card the host *already* shows, and could not give a card of its own to a row it had
contributed. `ExtensionNode.disclosure` is that door. A row states that it has a second level
and what that level says; Threading owns the reveal — the dwell, the surface, its placement,
how far it grows before it scrolls, and what dismisses it. The revealed level has its own
vocabulary in the contract (`disclosureDetail`), which is where the display-only rule stops:
the corner card's second level may carry `standard` buttons, because a control there fights
nothing. Opening it is what the reader just asked for. A hover reveal is still not where a
destructive or primary action belongs, and the contract says so by allowing neither role.

## Attachment-preview precedent

The native Mermaid attachment reader is part of the existing host-owned fallback. Its entity
is the currently selected attachment. Threading owns file admission and bounded UTF-8 reading,
source, renderer configuration, network/navigation denial, render timeout, Diagram/Source choice,
zoom and selection teardown. Themes supply presentation through Design roles. No extension gains
file bytes, execution or navigation authority and no new public component is introduced; the
existing `attachments.preview@1` offer/decline contract remains unchanged.

Every other surface in this table is *published to*: an extension declares a patch and the host
applies it. `attachments.preview@1` is the first that is **asked**, and the difference is the point.

A preview body is exclusive — one row shows one thing — so a published patch would have needed a
conflict rule, and every conflict rule invents a state ("two extensions claim this file") that a
user has to resolve. Instead the host offers the attachment to each candidate in the order the
user's own extension list puts them in, and the first valid acceptance wins. Ordering *is* the
conflict policy.

That shape also gets three properties for free:

- **Declining is ordinary.** An extension that previews Lottie declines every PDF it is offered,
  and the host simply moves on. There is no registration to keep accurate.
- **A failure is a decline.** A timeout, a generation that died mid-offer and an invalid body all
  advance to the next candidate, so a slow or crashing extension costs the user one preview rather
  than the pane.
- **The fallback is always already there.** The native body is drawn first and replaced only when a
  candidate wins, so removing the last contribution never closes the built-in surface or leaves
  blank chrome.

At most eight candidates are consulted for one presentation, because selecting a row must not be
able to turn into unbounded process work as the user installs more extensions. See
[`media-documents.md`](../architecture/media-documents.md).

The iPhone attachment gallery and the draft's local Quick View do not add another extension
surface. They are mirrors of the existing host-owned fallback: `attachments.preview@1` continues
to customize the Mac preview body only. Threading retains remote authorization and range bounds,
gallery selection, navigation, playback transport, image-copy identity, add-only Photos consent,
Share staging and cleanup, and visibility teardown; iOS owns the native image menu, Photos
permission prompt, share destinations and chrome. Letting an extension replace any of
those would either grant file authority the preview contract does not carry or put high-frequency
playback across the extension boundary.

## Account appearance editor

The existing `settings.account-icon-picker` host-only surface now edits the complete account
appearance, including shared defaults. Threading owns inheritance, persistence, image admission,
account routing, full accessibility identity, live preview and dismissal. Extensions retain the
existing account icon resolver seam; an explicit user badge choice wins over that contribution.
An absent or invalid appearance field inherits, an unavailable image falls back to initials,
and disabling an extension restores the native resolved badge without changing user preferences.
Sidebar, chooser, usage, details and notification labels consume the host's common presentation
value; notification chrome remains owned by the operating system.

## Gate for every new surface

**Managed client automatic updates and Restore & Report** extend the existing host-only Agent
tools and launch-failure surfaces. Threading owns signed compatibility approval, artifact trust,
exact executable selection, automatic-update consent, retained generations, rejected-version
suppression and recovery. Themes style the existing controls. The issue report remains editable
and requires the user's separate Send action; extensions cannot approve releases or send reports.

**Saved terminal actions and direct install handoff** extend the host-only iPhone action tray.
The keyboard toolbar toggles the existing themed pills; no extension component is introduced.
Threading owns the exact target, session/device/participant authorization, explicit-install tool
contract, foreground visibility, one-shot receipt, expiry and archive lifecycle. iOS owns the
system Install confirmation. Themes style the toolbar and pills without changing activation.

**Usage reset notifications** are deliberately host-only. Threading owns provider observations,
arrival baselines, persisted deduplication, account selection, thresholds and native notification
scheduling. Themes style the existing Notifications Settings components; extensions cannot report
an arrival, spend a reset, change consent or bypass the notification switches.

**Chat Permissions** is deliberately host-only. Provider/account identity, role and project scope,
permission ceilings, expiry, login blocks, grant persistence and revocation are owned by Threading.
Neither extensions nor managers can issue grants, lift a block or answer the account approval. Themes style the shared
Settings components. Automations, trigger/source rows and Managed chats reuse that same kit;
this changes presentation, not activation, credential or supervision authority.


**Subagent account approval** is deliberately host-only. The proposed provider/model, owner-only
account selection, usage freshness and limits, explicit purchased-credit consent, refresh pacing,
one-start decision, queue and cancellation remain
Threading-owned. Neither an extension nor a supervising agent can answer it. The inline card
uses shared themed controls, and the terminal fallback uses an always-asking confirmation.
The sidebar connector and child-count summary are host-owned relationship chrome outside the
replaceable session identity content; existing parent/activity facts remain the public data seam.

**Shared Device Logs controls and agent reads** extend the existing approved native plugin pane.
The plugin owns the single capture buffer, filter engine, revisioned configuration and exact-row
selection used by its controls and tools. Themes style the existing DesignKit controls; this adds
no safe-extension presentation slot. Threading keeps session routing, plugin trust, pane placement,
device-service execution and app log-tap consent host-owned. A read does not move the user's
viewport; the explicit reveal command owns that navigation. Selecting an app does not grant
permission to install a tap or silently relaunch the app.

The explicit Bluetooth counterparts reuse that host/plugin boundary. Phone-wide packet capture,
packet-mode and text predicates, the definitions report and stable-row reveal remain owned by
the existing pane. Neither a tool-discovery announcement nor a tab reveal grants new device or
plugin execution authority.

**The iPhone composer's Take Photo source** extends the existing host-only attachment workflow
for the selected session or new-session draft. Threading owns camera consent, capacity, image
preparation, upload custody, cancellation and explicit chat submission; iOS owns the native camera
controls. Themes supply the shared refusal-dialog material. No extension may capture an image,
read it before attachment, replace the permission prompt or submit it on the user's behalf.

**Restored native plugin tabs** extend the existing signed native pane surface into dock groups
and the drawer. The plugin still owns only the view inside its rectangle. Threading owns the tab
shell, placement, active selection, persisted identifier, bounded route validation, current code
signature and approval, and the refusal when a bundle is missing or changed. A saved tab does not
grant execution authority, and this adds no safe-extension presentation slot.

**Declared native pane sections and contextual routes** extend that same native pane surface.
Signed plugin metadata declares stable section identifiers, titles, commands and optional
selected-device routes; plugin code supplies the interior
view for each identifier. Threading owns section chrome, placement across panel, dock and drawer,
visibility, saved-mode validation, tool reveal routing and the user commands that open a section.
Command IDs stay stable for keyboard overrides and remain available before installation. The
first-party offer retains matching declarations to show installation before its bundle exists.
The window owns reuse,
movement and selection when that route is invoked. The registration gives no new
capability to safe extensions and grants no execution authority from a saved route.

**Simulator Snapshots in the Devices native plugin** is a separate read-only pane, not a
replacement for the host's interactive Simulator workspace. Its public PluginKit broker lists
already running iOS Simulators with a 64-device presentation cap and captures one bounded PNG
after host identity revalidation. Threading owns CoreSimulator commands, the exact-device
transaction gate, boot leases, input consent and direct-helper admission. An approved external
native plugin receives the same snapshot broker; a safe extension receives no new device power.

**Paged Settings navigation for large extension catalogues** extends the existing host-owned
Settings shell. Extensions still contribute pages and fields through their existing semantic
settings declarations; they cannot replace the sidebar, select a page, change the 48-row
construction bound, hide search or reorder host destinations. Threading owns pagination,
selection, search, row accessibility and the overflow count. Themes style the existing rows and
the Previous/Next controls. This adds no extension execution or data authority.

**Remote-host startup and sleep status** extends the host-only machine settings and project host
mark. Threading owns the read-only probe, its bounds, the distinction between configuration and
current reachability, last-observed freshness, and the Windows setup export. Unknown facts are
never promoted to automatic startup. Themes style existing labels, glyphs, help and buttons;
extensions cannot suppress or replace this availability warning or change host power settings.

**Linux session Snooze** extends the existing `sidebar.session-row@1` presentation and its
host-owned action menu. Extensions may still replace or add to session-row content, while the
host retains exact session identity, deadline persistence, wake reasons, acknowledgement on
visit, menu command routing, and the single bounded deadline coordinator. The menu action and
its durable state are deliberately host-only; a replaceable row cannot present a different
deadline or claim a wake that the host has not committed. Themes style the shared menu rows and
the existing attention caption. The custom-time picker is also host-owned: it presents the
shared valid day and quarter-hour choices, while the host validates and commits the chosen
deadline for the exact session. Its sheet and rows use Design components and theme roles.

**Linux Close Session** extends the same host-owned session-row action menu. Extensions retain
their existing row-content slot. Threading owns exact session identity, confirmation, process
stop authority, and the decision to retain the saved row for resume. The warning dialog uses
Design controls and the shared alert constraints; it adds no extension action authority.

**Remote-chat login reuse** extends the host-only remote host editor with the shared themed
checkbox and explanatory label. Threading owns SSH destination selection, explicit per-host
credential-copy consent, selected-account custody, private remote storage, provider launch and
transcript routing. Themes style those controls; extensions gain no credential or host authority.
Its permission-failure recovery remains in the host-owned launch-failure surface: themes style
the existing wrapping labels and actions; Threading owns diagnosis, Privacy navigation, the
Keychain grant and retry. No credential or recovery authority is delegated to extensions.

**Physical iPhone capture and presentation controls** extend the host-only device pane. The host
owns frame custody, explicit snapshot/recording initiation, file destinations, recording lifecycle,
preview demand, exact phone identity and input revocation. Themes style the existing buttons,
recording badge and menus. The presenter has no independent input grant; no extension capability
or agent input authority is added.

**Bluetooth packet capture** extends the existing host-owned Device Logs native plugin. Themes
style its source menu and virtual table. Exact phone identity, profile/tooling setup truth,
capture lifetime, packet parsing limits, local history and agent source selection stay owned by
Threading and its bundled plugin. This adds no safe-extension presentation slot or data authority.
Its profile setup and dedicated Apple sign-in view remain Threading-owned: Device Logs presents
the official download origin, isolated remembered authentication state and its Forget Sign-In
control, and screen-bounded sign-in presentation (including at most two Apple-requested child
windows). The public PluginKit device service handles the exact-phone install request, file and
process bounds, iOS consent handoff and cleanup in the host. An approved external native plugin
can request the same bounded operation.
Themes style controls; agents receive no profile
installation action or access to this authentication browser.
The Regular Logs/Bluetooth tab choice is host-owned as well: the workspace owns the two-reader
limit, demand lifetime, per-stream history and filters, and the selected stream for agent tools.
**App packet definitions** (`.threading/bluetooth.yaml`, its "?" panel and footer line) are
project data, not an extension seam: the file declares how ATT bytes are read and cannot run code,
reach the network or add UI. Threading owns the interpreter and its bounds, file discovery under
the session checkout, reload cadence, the panel's create/open/copy actions and the rendered row
text. Themes style the panel through the shared popover, button and text-view components.
Enum entries a device teaches (`learn:`) are host-owned state in Application Support, keyed per
device, bounded and never written back to the project; enum names are coloured from the theme's own
syntax keyword lightness and chroma, so a theme restyles them without a new seam.
Remembered GATT tables follow the same rule: host-owned, per device, bounded, cleared by the panel's
Forget Remembered Tables button, and never written into the project file.
The cross-packet sections (`transactions:`, `streams:`, `logs:`, `advertising:`, `include:`) stay
declarative data under the same interpreter: they add rows and row levels but no controls, run no
code, and `logs:` regular expressions are compiled and bounded by Threading. Linking a selection
between the Regular Logs and Bluetooth tabs is host-owned workspace behaviour, and the agent's
`linked` tool reads only the rows the tabs already hold. `identities:` and `procedures:` are
declarative too; the Timelines panel (shared popover, text view and buttons, themed) and the
attempt history in Application Support are host-owned, bounded and never written to the project.

**Simulator scenarios** (the workspace's Scenarios button and menu, its step band, Scenario Help
and `simulator_scenario`) extend the host-only Simulator workspace. `.threading/scenarios.json` is
project data, not an extension seam: it names app identifiers, launch arguments, intent extras and
relative links, runs no code on the Mac and adds no controls. Threading owns its discovery under the
session checkout and its bounds, the launch and link vocabulary per platform, device targeting, the
public-transaction rule, the iOS link drop's location checks, step ordering and the band's state.
Themes style the button, menu, band and help panel through the shared components.

**Proxy debugging commands** are deliberately host-only. The existing Tools settings group and
session MCP transport expose bounded HTTP(S) capture. Threading owns exact TLS scope, CA key
custody, process lifetime, payload/raw-read authority, certificate exports and trust setup.
A future extension may present flow data through a separate admitted capability; this increment
introduces no presentation slot or extension data authority. Proxy client approval and the Tools
settings revocation row are also host-only: Threading owns pending connections, one-time/capture
grants, persisted exact-IP scope, expiry, dismissal and revocation. Extensions cannot approve clients.
Moving the signed portable helper and setup script into first-party `ProxyPlugin.bundle` changes
installation and code delivery only. The existing host owns the commands, Tools settings,
certificate authority and consent; no public extension can claim the proxy helper or its powers.
The additive `traffic.mock-responses` data contribution lets an explicitly selected enabled
extension provide exact test fixtures for one capture. Threading keeps listener and client
approval, TLS host scope and CA custody, rule validation, connection lifetime, response framing,
capture provenance and revocation host-owned. No request callback or proxy socket is handed to
the extension process.

The iPhone conversation's pinned composer dock and model, effort, permission and speed controls
are host-only. Themes supply the existing ground, control material, ink and border. Threading
retains current provider capabilities, owner-device and Focused input authority, catalogue value
validation, live-versus-restart timing, provider acknowledgement and persistence. No extension
slot or new permission grant is introduced.

The iPhone chat's activity summaries, catch-up marker, result navigation, delivery selector,
dictation control and image-markup editor are deliberately host-only surfaces for one paired
host/session. The delivery selector is the first chip of the composer's settings line and the
delivery receipt a single unplated status line above the composer; both reuse the line's chip
material and the theme's accent, secondary ink and control plate rather than adding a surface.
Themes supply the existing mobile palette and reading plates. Threading retains
transcript chronology, result identities, input authority, provider receipts, recording consent,
attachment custody and the explicit Send decision. PencilKit owns its drawing controls. No new
extension slot or data authority is introduced; absent host capabilities fall back to ordinary
sending and existing Workspace destinations.

**Attachment subagent provenance and filtering** extend the existing host-owned attachment shell.
Threading owns child identity, first-child visibility, source attribution, parent-turn association,
shared detection/admission, file custody and deduplication. Existing themes style the segmented
control and row typography; `attachments.preview@1` remains the only presentation replacement.
No extension can relabel a reference owner or widen file access through these controls.


**Install app on iPhone** is host-only. Threading owns install-command validation, bounded offer
extraction, visible destination, explicit foreground tap, duplicate-handoff suppression and truthful
opening/retry state. Themes style the existing conversation result cards. iOS owns signed-package
verification and installation consent; neither an agent reply nor an extension can bypass the tap
or claim successful installation from the URL-open callback. No public extension slot, artifact
upload service or new remote-host authority is introduced. The TUI's validated link-tap route
shares this host-owned boundary. `ios_install_guide` is a read-only discovery tool; the explicit
shell hosting command owns one signed artifact's validation, exact public routes and expiry.

**Browse on iPhone** is host-only. Threading owns the selected tab and origin, owner-only preview
capability, certificate verification, network destination, revocation, browser lifecycle and
navigation policy. Themes supply the local browser's application chrome; Safari and WebKit own
their system and page controls. Extensions receive no proxy credentials, network access or new
presentation slot. Follow Mac remains a separate read-only projection of the Mac browser.

**Mirror** is host-only. Threading owns which phone receives a mirror, the in-use rule that keeps
a phone being used from losing its screen, the per-Mac switch, the invite notification and its
preview consent, the tunnel grant and the stage's exits. The Mac chip and its menu are the shared
themed browser-strip button and menu; the phone's stage chrome is fixed dark media chrome over the
page, and its quiet offer takes the app theme. Extensions receive no stage, no signal and no way
to start or end a mirror.

Browser Network Capture extends the host-only Tools page with four fixed opt-in rows. Threading
owns persistence, exact owner-approved agent proposals, capture generations, origin access,
payload redaction and process-wide retention bounds. Themes style the existing Settings controls;
extensions cannot enable capture, answer approval or read network payloads through presentation.
No new public extension component or data capability is introduced.

The project-scoped **Automations** destination and locked-project automation editor are host-only
surfaces over one project and its automation definitions. They reuse the global automation
page's native Design components. Threading owns file admission, identity, local account/source
binding, activation, exact permissions, checkout ownership, immutable resource snapshots and run
truth under every theme. Native presentation remains the fallback; no extension can replace the
editor, supply authority, read local automation data or activate a checkout. This adds no public
component or extension data capability.

The standalone Markdown editor and its Markdown Settings page are host-only document surfaces.
The entity is one user-opened or unsaved document, independent of projects and sessions. Threading
owns source, file identity, undo/dirty state, UTF-8 and size validation, conflict-checked saves,
close/quit decisions and explicit LaunchServices registration. Watching the open file for outside
changes, its changed/missing notice, Reload and the Replace-or-Save-As choice are host decisions
too, presented through the shared `PaneNoticeView` and `ConfirmationAlert`; no extension observes
the file or answers for the user. Themes style shared Design parts; there is no extension
replacement slot, file-data exposure or new mutation authority. The native renderer is also the
fallback under every theme. See `architecture/markdown-editor.md`.

Finder's Markdown Quick Look preview is a host-only, read-only OS extension. macOS owns its
window and provider selection; Threading owns bounded file decoding, Markdown interpretation
and the presentation snapshot shared with the sandboxed preview. Theme customization cannot
change source, add scripts or file authority, or select the system's default editor.

The Sidebar auto-hide switch and day-count field extend the existing host-only project visibility
surface. Threading owns opt-in, validated timing, activity truth, open-project and pending-work
protection, persistence, restoration, and the native navigation filter. Themes style the shared
Settings components; navigator replacements keep their presentation and gain no hiding authority.

The physical-iPhone tooling helper is host-only setup UI for the selected device. Its existing
Settings destination, explicit download decision, successful-install retry, visibility demand
and separate input consent remain host-owned. Themes style its native labels and action; no
extension gets installation authority, a device identity, or a replacement setup flow.

The live Simulator and physical-iPhone **Open Device Logs in Bottom Pane** control is a host-only
navigation affordance on the existing protected device surfaces. Its entity is the selected device
UDID within the current session. Threading owns that identity, singleton routing, tab movement and
drawer placement even under full visual replacement; the first-party Device Logs plugin owns the
log sources, reader lifetime, filters and history once revealed. An absent on-demand plugin offers
its signed install path. An invalid or disconnected UDID remains a pending selection for the next
source rescan, and a
repeated press reuses the existing pane. No extension receives new device data or authority.
The same control's context menu lists signed native plugins that declare a `selected-device` route;
the host supplies only the selected ID and routes through the same verified pane path. Plugin
metadata cannot replace the primary Device Logs action or the host's device-control chrome.

The browser origin prompt's chat-wide grant is host-only authorization UI. Its entity is the
calling chat, and Threading owns the origin check, exact choice, durable scope, deletion cleanup
and revocation. Extensions cannot replace its actions or grant themselves browser access; the
existing themed alert and settings rows remain the native presentation.

The Curfew menu's usage-percentage choices reuse the host-owned session scheduling surface and
integer-input alert. Threading retains threshold validation, account/window binding, durable
arming and lifting, and every hold/interrupt decision. A percentage choice introduces no extension
authority or data access; the native menu and input remain the fallback under every theme.

The project **Default Accounts** editor (`sidebar.project-default-accounts`) is a host-only
popover from the project row and its iPhone counterpart is a host-only page from the project
heading. Its entity is one project's ordered `AccountID` list and how it is read (`In order` or
`Most room`, a themed segmented control on the Mac and a segmented picker on the iPhone). The list
is consent to automatic spending, so Threading owns its persistence, the pick, the owner-only
remote mutation, the usage each row reads out (on the Mac, the All Accounts fleet's own row), the
**Next chat** marker, the send-time substitution and its receipt, accessibility and dismissal.
Themes style the native rows; no
extension can read or write the list or its pick, replace the editor or grant itself a login. A
reference to a login that is no longer discovered, switched off or removed from Threading renders
as unavailable and is skipped.

Settings ▸ Companies and the project row's **Company** submenu are host-only. A company's entity is
an ordered set of `AccountID`s, how it is read (`In order` or `Most room`) and its two switches;
a project's is its explicit choice (a company, none, or automatic). Both are consent to automatic
spending and, from step 5 of the plan, to moving a running chat between logins, so Threading owns
the store and its rules (a login in at most one company, a name no other company has), the
automatic answer and its sources, the Next chat marker, deletion and what it returns, the
suggestions and their adoption, accessibility and focus. Themes style the shared settings kit,
the fleet's rows, the project tokens (`ThemedTokenFlowView`) and the dashed proposal card
(`SettingsProposalCard`); no extension can read or write a company, replace the page or the
submenu, or add a field to the page, which takes no `ExtensionHostSettingsPage` door.

The **Keep Running** guide (`sidebar.session-keep-running`) is a host-only popover from a session
row's **Keep Running…** and the `session.keepRunning` command. Its entity is one chat and the
settings that decide whether it keeps running and moves logins at a usage limit: the pin, **Keep
pinned sessions running**, the chat's surface, its resolved limit answer, the project's Default
Accounts and the background host. Every check is host truth and every fix starts agents or arms
spending on the owner's behalf, so Threading owns the checks, their order and wording, the fixes and
their writers, the live refresh, accessibility and dismissal. Themes style the shared
`SetupChecklistView`, status badge, buttons and "?"; no extension can read, replace or pre-answer
the guide, and the row menu item and command remain the only entrances.

Settings ▸ Accounts' **Remove** and its **Removed from Threading** card (with **Put Back**) are
host-only. The entity is one login's `AccountPreference.isRemoved`; Threading owns the flag, the
discovery filter it drives, session routing for logins already in use, and the accessibility of
both controls. No extension can remove, hide or restore a login.

The session Info panel's **Mail** section is host-only presentation over the session's mailbox.
Its entity is one session's mail address. Threading owns addressing, admission, storage,
acknowledgement, cross-host sync and every notice; the section shows party, host and state from a
bounded read and never message text. It is built from `SessionInfoRowView` and `PanelListView`,
reuses the panel's on-screen-only poll, and introduces no extension slot, data or authority. Its
grant, revoke and contact forms (`SessionMailAccessForm`) are host-only authorization UI: each is
an always-asked `ConfirmationAlert` (`changeMailAccess`) whose accessory is `ThemedTextField` and
`ThemedPopUp`; Threading owns validation, the store written and revocation, and no extension can
read, replace or pre-fill them.

Historical session names extend the existing host-only Universal Search surface. Threading owns
title precedence, accepted-change timestamps, bounded durable history, match ranking, scope and
archive filtering, current-project navigation and remote authorization. Themes style the existing
result title and snippet through shared Design components. This adds no public component,
extension data access or naming authority; the native Search overlay remains the fallback.

Before adding a component:

1. Name the durable semantic surface and its entity context. For a popover, register its stable
   `HostPopoverID` and choose public-component or documented host-only exposure.
2. State which behavior remains host-owned even under full visual replacement.
3. Start with the narrowest useful properties, slots or protected hook.
4. Preserve contribution provenance for every interactive node.
5. Define native, extension-only, invalid, disable, reload and conflict fallback.
6. Exercise the real product shell, not only the semantic renderer.
7. Add the contract to the generated catalogue and authoring tools.
8. Add new host data independently and only when a real extension cannot work without it.

## Notification testing

The session-scoped Push Test tab is deliberately host-only. Its entity is the current
chat and the chat's latest `notify_user` request, held in memory. Threading owns recipient
resolution, consent, notification preferences, target-reference scope and expiry, event identity,
and delivery. Those rules cannot be replaced by extension presentation. The native themed tab is
built from the shared form parts — `ThemedTextField`, `PromptView` in its `.outside` placement,
`ThemedPopUp`, `SubmissionStatusView` — and remains available when extensions are disabled,
invalid or reloaded; no extension contribution or conflict resolution is involved. Its text and
target reference are not durable host data or public component properties.

## Agent extension installation trust

The install/update approval choice and Extensions settings' Trusted agents rows are deliberately
host-only security surfaces. Threading owns authenticated chat attribution, the scope and lifetime
of consent, persistence, revocation, package validation, and disabled-first installation. Extensions
cannot supply or replace the approval actions or grant themselves trust. Existing themed alert and
virtual settings table components present these values; no new public component contract is added.

The first-party native plugin rows on the same page are host-only installation and recovery
controls. Threading owns the offer list, archive size hint, release-manifest signature, exact host
match, notarized-code admission, activation, crash quarantine and explicit retry. A plugin cannot
contribute an install button for itself or clear its own quarantine. The existing virtual settings
row and themed button provide presentation; there is no new public component contract.

## Face ID approvals

Settings → Remote Access → Face ID Approvals on the Mac and Settings → This Mac → Face ID
Approvals on iPhone, and the alert that opens it, are deliberately host-only security surfaces. The host owns the local
switch, enrollment, the local client socket, the request's meaning and bounds, the requester
chain the kernel reports, signature verification, one-use consumption, expiry and revocation.
Extensions cannot replace the approval controls, add requests, or name a requester; themes style
the native settings components only. Apple owns the Face ID prompt.

The same page opened over a chat on iPhone (a request or "waiting for you at your Mac" notice that
chat asked for, from `RemoteWorkspaceDTO.keyApproval`) and its notice cards are part of this
surface: the host decides which chat a request belongs to, from the asking client's session token,
and whether a chat reads as waiting for an approval; the phone shows it only when it is the
enrolled one.


## Portable theme backdrop motion

The durable surfaces are the Mac's existing opted-in broad grounds and sidebar, and the iPhone's
session dashboard ground. Decoration is authored through the existing theme material and sidebar
properties, including extension-contributed themes. This adds no public component or new host
data. Rendering and lifecycle are deliberately host-owned: Threading retains layering below
content, the stop/geometry budget, visibility and power gates, Reduce Motion, accessibility
silence, hit testing, navigation and exact scroll position. A missing/invalid recipe draws the
ordinary ground or still gradient. The existing `sidebar.backdrop@1` extension hook remains a
separate authored surface; the 2026-10-04 projection below admits its reviewed backdrop on
the phone without granting extension execution.

## 2026-10-04 — Portable fonts, backdrop shader, sounds and widget accent

These reuse authored theme and existing reviewed sidebar surface contracts; no public component
or new extension executable authority is added. The phone's backdrop accepts a bounded source
projection of the Mac's current enabled reviewed sidebar overlay. Threading keeps extension enablement,
authorization, source admission, scalar binding, layering, one-visible-surface ownership, shader
compilation and GPU/power/visibility budgets. Font parsing, process registration, sound conversion,
verified receipts and notification consent remain host-owned. The usage widget is deliberately
host-only: it accepts one pinned accent while WidgetKit rendering mode, identity, dates, readings,
contrast and deep links retain ownership. A theme cannot replace these rules or supply controls.

## Standalone browser window

The independently navigable standalone browser is deliberately host-only. Its existing themed
browser controls provide presentation; the host owns incoming HTTP/HTTPS dispatch, exact URL
navigation, the user-only website profile, window lifecycle and credential prompts. It has no
agent session identity and exposes no new extension props, slots or facts. Uncustomized behavior
is the same production controller used for the `standalone-browser` evidence entry and the
standalone browsing application journey. Native auxiliary-window chrome follows the detached
window boundary.

## Detached window

A detached window is host-only chrome around an ordinary display panel. Its content is a
`DisplayPaneController` scoped to the window, so the panel's published surfaces —
`display.backdrop@1` and the tab-header decoration — apply there exactly as they do in a docked
group, and the window adds no props, slots or facts of its own. Window lifecycle, placement,
persistence, which tabs may travel and where menu commands land stay with the host. The window
keeps native chrome under every theme, per `window-chrome.md`'s scope.
