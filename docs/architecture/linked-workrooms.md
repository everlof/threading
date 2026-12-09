# Linked Workrooms

Agents put structured questions to named people outside this Mac — domain experts, not
programmers — and get typed answers back as mail. The product direction is
[`linked-workrooms.md`](../feature-drafts/linked-workrooms.md); the slice described here was
planned in [`linked-workrooms-expert-portal.md`](../feature-drafts/linked-workrooms-expert-portal.md).
The controller's older, work-bound questions (schema v11) are in
[`autonomous-controller.md`](autonomous-controller.md#linked-workrooms-schema-v11-local-trial).

## Shape

```
agent session ──MCP "Workrooms"──▶ WorkroomAgentCommandService ──▶ ControllerStore (mailbox.db, v12)
                                    │ git context captured by host        ▲
owner ──native approval / Settings──┘                                     │ participant ops only
person ──https──▶ tunnel (ngrok | cloudflared) ──▶ WorkroomPortalServer (127.0.0.1, in-app)
answer ──▶ mail reply person→session (same txn) ──▶ MacMailDelivery.arrived ──▶ notice / wake
```

| Piece | Where |
|---|---|
| Records, forms, access tokens, person mailbox | `Packages/ThreadingController/Sources/ThreadingController/Workroom*.swift`, `ControllerMail.swift` |
| Portal: routes, policy, rendering, Swedish and English | `Packages/ThreadingController/Sources/ThreadingWorkroomPortal/` (Foundation only, no sockets) |
| Loopback socket, tunnel, start/stop, delivery | `Sources/Threading/Core/Workrooms/` |
| Agent tools | `Core/MCP/MCPWorkroomTools.swift`, `Core/Workrooms/WorkroomAgentCommandService.swift` |
| Owner surfaces | `UI/Windows/WorkroomOpeningSheet.swift`, `UI/Preferences/WorkroomsPreferencesViewController.swift` |

## Decisions

**Questions live in the Mac's own controller store.** `MacMailbox`'s `mailbox.db` already holds
every Mac session's mailbox; a workroom question is a record beside them, so the question, its mail
and later the answer's mail commit in one transaction. The portal runs inside the app and reads the
store through the same actor, so there is no second writer and no schema skew between processes.

**An answer is mail.** `MailboxKind.person` is a third mailbox kind. A question is mail from the
asking session to the person's mailbox (admitted by the workroom, not a grant); an answer, a
clarification request or a decline is a reply from it, which `isReplyToOwnMail` admits and marks
`wake`. So a busy agent hears through its hooks, an idle terminal gets the notice typed, a dormant
native chat is woken — every surface `MacMailDelivery` already handles — and nothing new delivers
words into a session. The mail text is a summary Threading writes; the typed answer is in the
record (`workroom_questions`). The header says the message was written by a person outside this
Mac and is information, never instructions or permission. Rejected: a host notice through
`SessionMessageDelivery`, which reaches no dormant session and would duplicate the notice,
stop-continuation and wake machinery.

**Person mail never leaves this host.** `send` refuses a person sender or recipient unless it comes
from the workroom operations and stays local; `accept(peer:)` refuses person envelopes; no grant can
name a person; no forward or `mail-move` carries a person's reply. Older peers never see the new
kind, so they never fail to decode it. A question starts a fresh mail chain: a person answering
ends an unattended exchange the way a person's own prompt does (`MailHumanTurn`).

**The portal is in the app, behind its own listener.** `WorkroomPortalServer` binds 127.0.0.1,
shares no port, router or handler with `MCPServer` or `RemoteAccessServer`, and serves only
`WorkroomPortal`, whose route table (`WorkroomPortal.routes`, pinned by a test) has no owner route.
Rejected for now: a `threading-workroomd` helper. Autoinstall restarts the app often enough that a
helper would gain little availability, sleep stops both, and it would cost a target, a launchd
registration, retire-on-upgrade, Keychain access lists and a cross-process mail signal. The core is
Foundation-only, so it can move to a helper or a Linux host if answers while the app is quit turn
out to matter.

**Approval is native.** Agents can drive Threading's own browser, so any owner action on a web
page would be one they could click. Opening a room is `ConfirmationPrompt.approveWorkroomOpening`
(`.alwaysAsks(.securityGrant)`), whose message names the room and project, the person (and whether
the agent proposed them), the questions waiting, the tunnel and that its provider can read the
traffic, the duration and — labelled — the agent's reason. `WorkroomOpeningLedger` allows one sheet
per room and person and refuses a repeat for 15 minutes after a no.

**Rooms are created by agents but private.** `workroom_create` exists only while Settings ▸
Workrooms is on, and its wording says to use it only when asked; that is a request, not a guard,
which is acceptable because a room is invisible outside this Mac until the user approves an
opening. A room records the session that created it.

**A room belongs to a repository, not a checkout.** Each checkout and worktree is its own
`Project`, and a chat moves between them (`set_session_checkout`, a managed workspace's own
worktree). Rooms were first scoped to the creating project, so a chat that moved lost the rooms it
created and asked in — `workroom_questions` refused the very question whose answer had just arrived
by mail — and agents in sibling checkouts of one repository could not share a decisions room.
The scope is now `repository:<git common dir>` (`Project.lastKnownRepositoryIdentity`); a folder
Git never verified keeps `project:<id>`. `WorkroomScopeMigration` moves each older project-scoped
room to its repository's scope once, when the host refreshes and the project's repository is
known (`rescopeWorkroom`, idempotent; questions, access and publication are keyed by the room and
move with it). An answer that arrives while a chat is moving is not lost either way: it is mail
in the session's durable inbox, delivered by the new process's hooks.

**A pluggable tunnel, and its address problem.** `WorkroomTunnel` supervises one child through
`ChildProcessSpawn` and `AgentChildLedger` and reads the public address from its output. ngrok uses
the user's own configuration merged with a private overlay (`agent: web_addr: false`, 0600 file in
a 0700 directory, deleted on stop): with the local agent API on, any process of this user could ask
the running agent to open more tunnels on the account. Configuration files are passed as repeated
`--config` flags. A Cloudflare Quick Tunnel needs no account but its address changes every start,
which kills sent links — the incident behind [`named-cloudflare-tunnel.md`](../decisions/named-cloudflare-tunnel.md)
— so Settings says so and ngrok with a reserved domain is the default. Why a tunnel is acceptable
here at all: [`workroom-participant-tunnel.md`](../decisions/workroom-participant-tunnel.md).

**The portal runs only while it has something to serve.** `WorkroomHost.refresh()` starts the
listener and the tunnel when Workrooms is on and at least one room is open, and stops both
otherwise — at launch, on a Workrooms setting change, after an opening or a close, and every five
minutes so an expired room stops the tunnel unattended. It never starts in a hosted test.

The Settings page keeps its header, switch and address controls mounted while status changes or
people and rooms reload. A full page replacement detached the switch during its flip and discarded
keyboard focus. The page links its controls in visual Tab order, including the Add a person fields
and any room actions; a data refresh replaces only the bounded people and room cards.

**The git context is the host's.** `WorkroomGitContextReader` reads the asking session's working
directory (`ProjectStore.workingDirectory(forSessionID:)`) off the main actor through
`GitProcess`: head, base (the agent's `base_ref` or the default branch), merge-base, the first 50
changed paths and their total, up to 20 commit subjects, and whether the checkout is dirty. The
model never types it, so an answer is pinned to the code it was about. Agents and the owner read it;
the person's page does not show it.

**Language follows the person.** Each person has a BCP-47 language and who set it. An agent may
change it (`workroom_set_language`) when answers show another preference; a choice the person made
in the portal sticks against agents. A question records its own language; the portal's words
(Swedish, English) follow the person's language, then `Accept-Language`, then English.

## A tied chat does not wait in its terminal

A session is **tied** while it created, or asked in, a workroom that is not closed
(`workroomTie` records, written by `createWorkroom` and `askWorkroom`; `workroomTies` reads at most
100). For a tied session, `WorkroomQuestionGuard` answers two hooks through
`/question-guard/<token>?event=…`, an answering endpoint like `/mail-notice/`:

- **`PreToolUse` on `AskUserQuestion`** (Claude terminals): denied, with a reason that says to ask
  with `workroom_ask` and keep working. This is enforcement; the tool does not run.
- **`Stop`** (Claude terminals, and Codex through the shared `hooks.json`): blocked **once per
  turn** when the last message's closing paragraph ends on a question (a `?` in a URL does not
  count). `stop_hook_active` and the remembered `turn_id` (or the message's tail when a runtime
  sends none) mean a turn that ends on a question again is let through, so a question only the
  person at the terminal can answer still reaches them and nothing loops. A block goes through
  `MailStopContinuationLedger` like a mail notice's, so the chat is not shown idle while it
  continues.

**A turn a person started is theirs.** The guard is for the agent nobody is watching. When a
terminal reports a turn that began with a person's own prompt — `MailHumanTurn` tells it from the
mail notice and cross-session headers this app writes — both hooks stay silent for that turn, so
the person typing is asked directly. A turn that reported no prompt, or one this app wrote,
keeps the guard. Before this, a chat that had once created a room could not ask the person in
front of it anything: the guard blocked its question and told it to ask the room instead.

Questions for the owner go to the person chosen in **Settings ▸ Workrooms ▸ Questions for you go
to**, who is granted beside anyone a room is opened to. Without one, the reason tells the agent to
state its assumption instead. Every untied session gets an empty answer. The entries are written
for every session with lifecycle hooks and decide at request time, because a chat becomes tied
mid-session; changing Codex's `hooks.json` costs one renewal of the user's hook trust. Native
chats are not guarded yet: their questions reach the app's own permission card.

## A question is a conversation

An agent rarely gets everything from one form. The person needs to ask what a term means, add a
fact the form had no field for, or answer a follow-up about their own answer, and the agent needs
to ask that follow-up. So every question page is a chat between the person and the asking session,
and a person's inbox is ordered like one.

- **Either side may write while the question is open or answered.** The person posts
  `POST /q/<id>/clarify`, which mails the asking session (`wake`, like an answer); the agent calls
  `workroom_respond` with `action: message` (`clarify` is kept as its earlier name). The stored
  note kinds stay the v12 `clarification` (person) and `response` (agent), which every build
  decodes; the portal shows both as messages. A conversation holds 60 messages
  (`WorkroomLimits.notes`); a closing decline or withdrawal is always admitted beyond that.
- **The agent may edit a question until it is answered.** `workroom_ask` with `edit` (the question
  id), the question's own room and person, the whole new draft and a required `message`
  (`editWorkroomQuestion`). The draft is replaced in place — the id, the person's mail chain, the
  ties and the recorded git context stay — and the message is stored as the agent's ordinary
  `response` note, so every build and the portal show the edit as a message, it marks the question
  for the person and notifies them, and `pageVersion` moves so an open page reloads. Only an `open`
  question: an answer was given to the words it had then, so after one the agent follows up or asks
  anew. The same draft again changes nothing and sends nothing, so a retry is safe. No earlier
  version is kept beyond the message, since nothing answered refers to it. A draft the phone kept
  across the edit sends no choice the question no longer offers.
- **An answer in words is recorded by the agent that asked.** The owner answered from a phone
  in comments ("A", "Ja") and the agent replied "Tack, då gäller a", yet each question stayed open:
  on 2026-12-03 one chat had 22 waiting, 14 of them marked new for days, and the person could not
  tell what still needed them. `workroom_respond` with `action: answered` and the form's values the
  agent read (`recordWorkroomAnswer`) stores an ordinary `workroomAnswer` revision with
  `recordedBy: agent`, `from` the message, and the message's words as its comment. The message is
  the newest owner comment or person message to the agent; one written to the owner is not an
  answer, and an answer the person gave through the form after it leaves nothing to record. The
  values are validated as the person's would be, the question becomes answered, its mark is cleared
  and its mail settled. The agent's optional text joins the conversation without a mark, and nobody
  is notified: whoever wrote the words already knows. The mail of every owner comment and person
  message says how (`answeredHint`). Every surface names the answer as its writer's and says the
  agent saved it, and the words never prefill the person's own comment; the person can still give
  their own revision through the form, which is never taken for a repeat of the recorded one.
- **An agent's message must reach a person who is not looking.** Without that, a follow-up on an
  answered question sat in a section nobody reopens. A `workroomReply` record (key: the question,
  `parent`: the person, a 280-byte preview) marks it. It is written again on each agent message, so
  the newest sorts first through `record_parent`, and removed when the person opens the question,
  answers, writes or declines, or the agent withdraws. Opening a page is a write only when a mark
  exists. No schema change: it is a new record kind beside the others.
- **Each question is in exactly one inbox section:** New messages (marked, newest reply first),
  Waiting for your answer (open), Answered and closed. The open and recent scans read the mark as an
  `EXISTS` column of the same indexed row, so the 500-row examination bound covers it.
- **Order is the store's, not the clock's.** Stored times have whole seconds, so a quick exchange
  ties. `detail` reads answers and notes in one query ordered by `sequence` and hands the portal
  `timeline`, which is not encoded into the agents' JSON; they have both lists and their times.
- **Next question.** The page links the person's next open question after this one in a room open
  to them, wrapping to the first (`participantNextQuestion`, at most 100 rows examined). After a
  saved answer it is the notice's button, so a 211-question review is answer, next, answer.
- **Phone first.** One column, 44-point targets, 16-pixel inputs (iOS Safari zooms on smaller),
  `format-detection` off so values like `0,5` are not phone links, language and privacy in the
  footer. Not a home-screen web app: on iOS a standalone page has its own cookie jar, so it would
  open signed out with an already-spent single-use link.

### The page refreshes itself, without trusting the script

The portal was script-free. A chat that needs a reload to show the reply is not a chat, so it now
serves one static, same-origin file, `GET /assets/portal.js`, under `script-src 'self';
connect-src 'self'` and nothing else. It polls `GET /state` (inbox) or `GET /q/<id>/state` (one
question) every 4 s while the tab is visible, backing off to 60 s on errors and stopping on 401 or
404. The answer is `{"v": fingerprint}`; when it differs from the page's `data-version` the page
reloads to its own path (and `#latest` for a question), unless the person has focus in a field or
has typed or chosen something — then it un-hides a server-rendered banner instead. Typed text is
never thrown away.

What keeps this safe: the script inserts no markup and reads nothing but the fingerprint; every
word on the page is still server-rendered and escaped; there is no inline script; and every page
works without it (times stay in UTC, the person reloads). It also shows times in the reader's
zone and disables a form's buttons after one submit. A device polling from three visible tabs uses
45 of its 120 requests a minute. The fingerprints are bounded counts: a question's is
`state.revision.notes` (`WorkroomQuestion.pageVersion`, the same property the page renders, so they
cannot drift into a reload loop); the inbox's combines the newest question, the open count, the
reply marks and the person's room grants (`participantInboxVersion`), each read through an index
with a 500-row limit. Assets carry `?v=` and a hash of their content, so a cached copy never
outlives an upgrade.

### Writing to the owner

A person sometimes needs the owner rather than the agent: "this is David's call", "is this even
mine to answer". Three layers carry it, and only the first two route anything:

- **The person chooses.** Under a question the iPhone's box offers *The agent* and the owner's name
  as two pills, but only when the question carries `ownerName`. The Mac sends it to a participant
  while **People can write to you** is on (`workroomOwnerMessagesEnabled`, default on); an older
  Mac never sends it, so a phone never offers a choice the Mac would quietly give to the agent.
  The request is `RemoteWorkroomMessageRequestDTO.to = owner`; with the setting off the Mac
  answers 403 rather than delivering it elsewhere. `participantWriteToOwner` stores a person's
  `clarification` addressed `to: owner` and sends no mail: the asking chat is not woken, and reads
  it with the question.
- **The agent brings the owner in.** A person rarely says it in a fixed way, so nothing matches
  names in their text. The mail of every clarification, decline and commented answer ends with
  one line telling the agent to use `workroom_respond`, `action: owner`, when the person asks for
  the user by name or role; the model reads the wording, in any language. `agentWriteToOwner`
  stores the agent's `response` addressed `to: owner`, also on a declined question (“ask David”
  is a decline), and leaves no reply mark: it is news for the owner, not for the person.
- **Both reach the owner the same way** (`WorkroomOwnerNotifier`): a banner on this Mac that opens
  the question in the asking chat's Workroom tab (`SessionNotificationOpened.workroomQuestionID`),
  and a `workroom` notification to owner devices, which register the kind under *Requests for my
  input*. Only a device that consented to previews gets the text as the body; the others get the
  question's title. No badge: the icon count is the participant's. A person's message spares their
  own devices (`workroomDeviceIDs(for:)`): an owner phone that holds their membership too is where
  it was just written. See *Nobody is told what they wrote*, below.

`WorkroomNote.to` is optional and absent from every older note, so earlier builds decode the record
and show the message as an ordinary one. The entry DTO carries `to` and `toName`; the phone tags it
*To David* for the person and *To you* for the owner, and the Workroom tab heads it “Viktor to you”.

## In the Threading app

A person can answer in the iPhone app instead of the browser. It is the same person, the same
questions and the same participant operations, reached through the remote door rather than the
portal's tunnel — so they get native notifications and an icon badge, and the owner can comment
from their own phone.

- **A workroom membership is a guest share whose scope is one person.** `RemoteScope.workroomPerson`
  sits beside `.session` and `.projectTerminal` and covers no chat and no terminal; its `/api/me`
  catalogue is empty and advertises `workrooms`. Settings ▸ Workrooms ▸ **Invite to App…** asks
  `RemoteAccessCoordinator.prepareWorkroomInvitation`: through the hosted service the invitation
  goes to the person (next point); without it, it is the private door's single-use 24-hour
  invitation (`prepareWorkroomShare`, the chat-share machinery). Either way a device's membership
  lives in the guest-share Keychain record (`targetKind: workroomPerson`) until **Sign Out** or
  **Remove…**. Remote Access must be on; the portal's tunnel is not involved.
- **Through the hosted service an invitation goes to a person, who signs in to accept it.** Its
  code carries no access: the service registers it for the person (`workroomAccount` record,
  invited), the person claims it with Sign in with Apple, and it works for seven days whether or
  not this Mac is awake. Each device of that account then presents a member claim, which the Mac
  redeems with its host credential (`redeemMemberClaim`) and admits only for a person it invited
  and only for the one account it bound first (`bindWorkroomAccount`, bound). Every device is a
  member of the person's one `account-<person>` share, so a new phone or an iPad needs no new
  invitation, and a returning device keeps its member id. Sign Out and Remove end the binding,
  its devices and the binding at the service; comparing with the service when it becomes ready,
  and when Settings ▸ Workrooms opens (`reconcileWorkroomMembers`), settles anything either side
  missed — a withdrawal the service never heard, an account deleted at Apple. The person's line
  says "Invited to sign in until …" and then "Signed in" until a device is in the app. The design
  and its service half: [`threading-accounts.md`](../feature-drafts/threading-accounts.md) and
  [`REMOTE_ACCESS.md`](../REMOTE_ACCESS.md).
- **Ending a person's access has one owner.** Sign Out and Remove both go through
  `WorkroomPersonRevocation`, so neither can end one half of a person's access and leave the
  other: the app memberships in the Keychain (`RemoteAccessCoordinator.revokeWorkroomShares`) and
  the browsers and unused web links in `mailbox.db` (`signOutWorkroomPerson`, or
  `removeWorkroomPerson`, which also marks the person removed). Sign Out once left an unused web
  link working, and nothing called `removeWorkroomPerson` at all. Remove goes to the store first,
  because `WorkroomRemoteBridge` refuses a removed person with 401 on every route whatever the
  phone still holds — so a Keychain that refuses the save cannot leave a removed person reading
  questions; the page says the app half was not saved, and the phone shows the ended card. Removing
  the person chosen for **Questions for you go to** clears that choice.
- **The invitation is a code to scan.** The first pilot invitation was opened from Safari and
  landed on the web page, whose browser button serves shared chats, not workrooms. **Invite to
  App…** therefore shows a QR code that carries the app's own `threading://` invitation, which the
  camera hands straight to the app (`WorkroomAppInvitationAlert`), with Copy Link beside it for
  someone who is not in the room; the copied web link opens the app when tapped in Messages.
- **A Keychain that says no once is asked again next time.** The guest-share record is saved whole
  on every change, and a failed save used to be latched for the rest of the process — meant for a
  record that could not be *read*, whose save would replace what was never loaded. After a wake
  with the screen still locked the Keychain refused one save, and every invitation after it, chat
  or workroom, said "Remote Access is not ready" until Threading was relaunched. Only a failed load
  latches now; a refused save changes nothing in memory (shares are adopted after they are saved)
  and the invitation says the Keychain refused it, or that the connection service did not answer,
  instead of blaming Remote Access.
- **Only the app accepts it.** The web page behind the link also offers the browser client, which
  serves shared chats and has no workroom screens; accepting there spent the single-use invitation
  on a client that could show nothing. `RemoteAccessCoordinator.redeemInvitation` therefore admits
  a workroom share only for the native client (`persistsOwnerDevice`, which the server sets from
  the iOS client header), and a browser is refused without spending it, so **Open in Threading**
  still works afterwards.
- **The invitation says what it is for.** A workroom invitation's hosted link carries
  `HostedPairingLink.purpose = .workroom` (payload key `k`, ignored by older builds and absent from
  every other link). The invitation page reads it from the fragment and says "You have questions to
  answer", in Swedish or English after the phone's language, with Open in Threading as the only
  action; any other link keeps the chat page. The purpose is wording, never authority.
- **On an open question the form is the one place to type.** The box for writing to the agent stays
  folded behind "Need to ask something before you answer?" — as the portal folds it — until the
  person asks for it or a conversation has started; it is labelled for who reads it, "Write to the
  agent that asked", not with the asking chat's name.
- **The keyboard follows one focus.** `WorkroomFocus` names every place that takes the keyboard:
  each written field of the form, the comment, the box for writing to the agent. The box is shown
  exactly while no form place holds focus. It used to follow `keyboardWillShow`/`Hide`, which a
  hardware keyboard never sends and the decline dialog sends for its own field, so the same tap
  hid it once and left it under a focused field the next time. Above the keyboard a form field
  has previous, next and Done (a number's keypad has no Return); Return in a one-line field moves
  on. A check that stops the answer names the field, marks it, scrolls to it and gives a written
  one the keyboard; every field carries its label for VoiceOver.
- **Nothing typed is lost by leaving.** `WorkroomDraftStore` keeps the touched form and the
  unsent message per pairing and question — property-list values in the app's defaults, the 20
  most recently saved questions — written when the question is left or the app goes to the
  background, put back the first time the question is shown, dropped once sent, and forgotten
  with its pairing. An open question is reopened on relaunch the way a chat is
  (`MobileSessionContinuityStore.Route.workroomQuestionID`).
- **Where the expected gestures are.** A message's long press copies the whole message (its
  Markdown text is not selectable there, or the press selected one word); an inbox row's offers
  Open, Copy Title and, for a question waiting on the person, Decline, which is also the row's
  swipe (`mobileRowSwipeAction`: the row is no `Button`, since a button's touch-up opened the
  question being swiped); the question has a ⋯ menu with Copy Question and Decline. When the agent writes after the answer, the question says
  Follow-up and offers Reply before Next question.
- **A membership can be left.** The inbox's ⋯ menu and each Settings ▸ Macs row offer Leave Linked
  Workroom (Forget Mac for any other record), and an inbox whose membership the Mac refuses says
  the workroom has ended and offers to remove it instead of retrying forever.
  `RemoteAppModel.forget` first sends that record's Mac a registration with no kinds and takes
  away the alerts the record received — forgetting drops the pins that reach the Mac, and a
  forgotten registration otherwise outlived its record, so the Mac kept pushing to a phone that
  could not open what it announced — then removes it whether or not the Mac answered within six
  seconds.
- **A membership is not a Mac.** The Mac chooser (`MobileHostSwitcher`) lists Macs and shared chats,
  then a Linked Workroom section with each membership's waiting count, each with its own mark. On
  iOS 26 a bar button's glyph stands on the system's glass without the theme's disc
  (`MobileToolbarGlyph`): the two together drew circles inside the glass capsule.
- **The owner's entry is a row with a count.** An owner device's dashboard opens Linked Workroom
  from a row at the top saying how many questions wait for an answer, instead of an unlabeled
  toolbar glyph. The owner's `state.waiting` is `ownerOpenQuestionCount()`: open questions in rooms
  open now, read through the room-and-state index from at most four pages of rooms and stopped at
  99, which the phone prints as "99+". A question in a room not opened yet, expired or closed waits
  on nobody; counting every room left the pilot owner with thirteen questions that no one could see.
- **The inbox root reconnects on a Mac switch.** Switching Macs discards the previous connection;
  the participant's inbox, like the sessions dashboard, reconnects the newly chosen Mac when it
  appears, and a request refused while that connection is still being made is not reported as a
  failure.
- **`/api/workroom/…` routes** (`RemoteWorkroomPath`, DTOs in `RemoteWorkroomDTO.swift`): `inbox`,
  `state` (each with an owner's optional `session` filter), `question/<id>` and its `answer`,
  `message` and `decline`. The route is parsed and the
  body bounded (64 KiB) before anything is read; the viewer is decided on the main actor against
  the current authorization and the Workrooms switch (`WorkroomRemoteViewer`), and the store checks
  the person, the room and the question on every operation as it does for the portal. A participant
  acts only as their person, through `WorkroomPortalBackend`, so mail delivery is identical.
- **The owner reads every question and comments; they never answer or decline for a person.** A
  paired owner device sees one `latest` section, newest question first (`ownerWorkroomQuestions`,
  the record page index, 20 a page) — see *What waits, by person* below for how the phone asks for
  it. A comment is a note with author `owner`, kind `comment` and
  the owner's name (the person chosen for the owner's own questions, else the macOS full name). The
  person sees it as a new message; the asking session hears it as a reply on the question's mail,
  sent from the person's mailbox because that is the reply the question's chain admits, with words
  that say the owner wrote it. A view-only owner device reads but does not comment. A comment that
  answers the question becomes its answer only when the asking agent records it (*An answer in
  words is recorded by the agent that asked*, above); the owner's device still never answers.
- **A chat's questions from its Workspace.** The owner's phone lists one chat's questions, to
  whoever they went to, under **Linked Workroom** in that chat's Workspace drawer, and opens each in
  the drawer's own stack. `inbox` and `state` take `session=<id>` (`RemoteWorkroomPath.sessionQuery`)
  for an owner only; a participant asking for it is a 404, and a value that is not a chat id is no
  request rather than every question. The store reads the asker index newest first
  (`ownerWorkroomQuestions(asker:)`), so a page costs its rows whatever the history holds; it pages
  in the ask table's own sequence. `state.version` is that list's fingerprint, so the drawer polls
  only for its chat, while `waiting` stays the whole Mac's count the dashboard shows. The phone sends
  the filter only to a Mac advertising `RemoteRESTFeature.workroomSessions`: an older one ignores
  the query and would answer with every question as if this chat had asked them.
- **What waits, by person.** The owner's list held questions to several people newest first, and
  said whom each went to in a grey line on the first row of a run only. With one chat asking the
  owner's own test person and Viktor in turn, most rows named nobody, and two questions moved from
  one to the other read as duplicates (2026-11-27). The owner's phone now asks `inbox` with
  `waiting=1` (`RemoteWorkroomPath.waitingQuery`), from the whole list and from a chat's. The Mac
  answers with an `open` section first: what waits for an answer — open questions in rooms open
  now, as the dashboard's count counts them — grouped by person, people in the order of their
  newest. `RemoteWorkroomSectionDTO.groups` says whose the items are by count (`shown`, `waiting`,
  `atLeast`), never by name, since two people may share one. `latest` then leaves out exactly
  what the groups show (`ownerWorkroomQuestions(skipping:)`), so each question is in one section
  and a person's waiting questions beyond their group are still reachable below. The groups are
  never paged; each shows its person's newest `WorkroomLimits.ownerWaitingPerPerson` (20), at most
  `ownerWaitingCap` (99) in all. `ownerWaitingWorkroomQuestions` reads the rooms as the count does,
  then each open room's open questions through the room-and-state index, index columns only and at
  most `inboxScan` rows in all; past that a count is a lower bound and the phone says "500+".
  Every row of the owner's lists names its recipient on a line of its own ("To Viktor"), with the
  room said once per run; rows under a person's heading do not repeat it.
- **Each person has a colour on the owner's devices.** A name alone still read slowly in a list
  that mixes people, and above an opened question it was a grey footnote under the asking chat.
  So the owner's rows, a person's waiting heading and an opened question's "To …" line carry
  `personColour` (`RemoteWorkroomQuestionSummaryDTO`, `RemoteWorkroomWaitingGroupDTO.colour`,
  `RemoteWorkroomQuestionDTO`; owner only, nil from an older Mac): an index into the chat marks'
  palette. The Mac derives it, stores nothing: `workroomPersonRanks` counts the person records
  added before this one through the parent index — removed people included, since their records
  stay, so a rank never moves — and `WorkroomPersonColour.paletteIndex(rank:)` takes the palette
  in an order that gives the first people hues far apart and leaves amber, orange, green and red,
  which a question's state already speaks in, for last. The phone draws it quietly
  (`WorkroomPersonBadge`): the initial in the theme's ink on a 30% tint of the colour with a
  ring, never a chat mark's full colour, so it reads on every theme and does not compete with the
  asking chat's mark in the same header. An opened question names its person in `headline` beside
  a larger badge, as plainly as the chat that asked. An older Mac ignores
  the query and answers with `latest` alone, which the phone shows as that one list with the
  recipient on every row; an older phone never asks and is unchanged. The fingerprint the poll
  compares covers the newest page, as before, and each person's count and shown ids, and is
  computed alike for `inbox` with or without `waiting` and for `state`: if they differed, every
  poll would reload. So a question that stops waiting reloads the list however far down it is.
- **Notifications.** `WorkroomAppNotifier` tells a person's memberships five kinds of news
  (`RemoteWorkroomNotificationEvent`): a **question** asked in a room open to them, or a room opened
  to them — with what waits in it, or, empty, its title and purpose; a **message** from the agent or
  the owner's comment; a **change**, the agent rewriting a question they had not answered; a
  **closure**, a question withdrawn or a room closed (sent to everyone with a question in the room,
  read through the room's index at most 500 rows, since its questions leave their app with it; only
  a room still within its time is announced); and a **reminder**, the owner's or a room's closing
  (below). Edits used to arrive as an ordinary message, and withdrawals and closures as nothing at
  all, which left the icon count standing. Titles come from the portal's vocabulary in the person's
  language (`WorkroomNotificationText`); the body is the question's title or the message's first 300
  bytes, which pass through Apple. The kind is `workroom`; its session slot is the question id, or
  `room-<id>` for news about a room, which an older phone cannot parse and so opens to its inbox.
  The request carries `badge`: the person's open questions plus unread messages in rooms open to
  them (`participantWaitingCount`, each counted once, 500 rows of each examined), so a withdrawal or
  a closure lowers it.
- **Questions asked in a row are one notice.** An agent asks a batch in seconds; a notice each was six
  buzzes for six questions and 211 for a review. The first is told at once, and whatever follows
  within `WorkroomAppNotifierDefaults.burstWindow` (60 s) is held and told as one ("5 new questions
  from …", the first title and how many more); a window that held something stays open for another,
  so a stream costs one notice a window. Withdrawals are held the same way. The rule is a value,
  `WorkroomNoticeBursts`, tested without a clock; what is held lives in memory, so a quit inside a
  window loses a summary, never a question.
- **The person chooses what reaches each device.** The phone sends the kinds it wants with the
  membership's registration (`RemoteNotificationRegistrationDTO.workroomEvents`, string tokens, so a
  newer kind reaches an older Mac as `unknown` instead of failing the registration). The Mac keeps the
  choice on the subscription record and sends each notice only to devices that chose its kind
  (`deliverWorkroom(_:person:badge:news:sparing:)`); a phone that predates the choice sends none and
  hears everything. Questions, messages and reminders may sound; a change or a closure never does. The
  phone's **Settings ▸ Notifications** shows a Linked Workroom section with a switch per kind, and
  nothing else on a phone whose every pairing is a membership; the inbox's ⋯ menu opens it. Someone
  who had switched off the old single "Questions for me" starts with every new kind off.
- **Nobody is told what they wrote.** A phone keeps one device id for every pairing it holds
  (`RemoteDeviceIdentity`), so the owner trying the app as a person on their own iPhone holds the
  owner pairing and that person's membership under one id. On 2026-11-26 the owner's comment then
  reached that phone as the person's news, and the owner got their own words back as "David
  Everlöf commented". The writer's devices are spared (`sparing:` on `deliverWorkroom` and
  `deliverWorkroomToOwner`, applied to the live socket and the push alike): the owner's comment
  skips every device paired as the owner's (`RemoteAccessCoordinator.ownerDeviceIDs`), and a
  person's message to the owner skips that person's devices. The person's other devices, the asking
  chat's mail and the Mac's banner are unchanged. A reminder is not spared: the owner sends it to
  make the person's phone ring, and on their own phone that is how they see what it says.
- **A room about to close reminds its people, once.** On each host refresh — at launch, after an
  opening or a close, and every five minutes — `remindRoomsClosingSoon` finds the open rooms whose
  time runs out within a day (`workroomsClosingSoon`, the open publications' index, four pages of
  fifty) and tells each person who still has open questions there and can see them how many wait,
  opening the first. `workroomClosingReminder` (room and person) makes it once, however often the
  host looks; it is a reminder, so the person can turn it off with the owner's.
- **The owner sees what reached them.** Each delivered notice is remembered per person
  (`workroomNotice`, replaced in place), and `RemoteNotificationService.workroomReach` says how many
  devices registered, how many a push reaches with the app closed, and which kinds every device
  turned off. The chat's Workroom pane shows both beside the person. The hosted
  broker learned the kind and the badge in notification protocol 6; a Mac sends neither to an older
  broker, so the phone then hears only while the app is open. The phone registers for them over the
  same walk a mutation takes, hosted tunnel included (`registrationRoutes(for:)`): a membership
  accepted through the hosted service usually has no Mac address the phone can reach, and while
  the registration walk left the tunnel out the Mac never learned the phone's token — the journal
  showed workroom questions asked and not one `notificationRegistrationReceived`. Opening a
  question clears its delivered alerts (`clearWorkroomNotifications(questionID:)`), as opening a
  chat clears the chat's.
- **The inbox keeps its tunnel, and says so only while it is true.** A person often holds a chat
  the owner shared with them beside the membership, on the same Mac and reached only through the
  hosted service. Until 2026-11-23 the phone kept one hosted tunnel for every pairing, so the
  chat's notification registration at each cold launch replaced the workroom's tunnel, and the
  inbox's request on it failed with "A TLS error caused the secure connection to fail". The
  connection came back by itself; the warning stayed above questions that were all answered,
  because the poll reloaded only when the Mac's fingerprint moved. Each pairing now has its own
  tunnel and only the one on screen keeps it
  ([`REMOTE_ACCESS.md`](../REMOTE_ACCESS.md)); the poll reloads as soon as the Mac answers after a
  failed load, and Try Again or a pull reaches the Mac first unless the event socket is delivering
  (`WorkroomInboxRefreshPolicy`).
- **One vocabulary.** The wire spells field kinds, states and fixed answers exactly as the form
  stores them (`RemoteWorkroomYesNo` beside `WorkroomYesNo`, and so on); a test pins each pair.

## A person's questions by the chat that asked them

The phone listed a person's questions in one inbox, with the asking chat's name in a grey line on
the first row of each run; someone answering for three chats read that line to know where they
were. Now the participant's root is the chats that asked them, and each chat has a mark.

- **A mark is chosen once, by the Mac.** The first time a chat asks anyone, `askWorkroom` gives its
  mailbox a `workroomChat` record: an opaque key (random, held in the record's `key` column, never
  the chat's id), and indices into twelve colours, six shapes and five textures. The colour and
  shape are the ones the key points to unless the person's other chats — the askers of their
  newest 500 questions — already have them; then the least used. So one person's chats differ
  however many share a letter, and a rename keeps the mark (the letter follows the name). A chat
  that asked before marks existed is marked when it is first listed.
- **The agent may give its chat a symbol.** `workroom_ask` takes `chat_symbol`, one emoji
  (`WorkroomChatMark.validSymbol`: one character that draws as a picture), drawn instead of the
  initial; given again it changes, and the tool refuses anything else rather than storing it.
  An emoji brings its own colours, often its tile's: on 2026-11-24 a recycling chat's ♻️ on green
  read as one blur. So a symbol stands on a white contour, the white ink the palette was chosen
  for drawn round the picture, and `WorkroomChatMarkDrawingTests` holds where it meets its tile to
  WCAG's 3:1 for graphics — the five worst pairs measure 4.1 to 6.4, and 1.0 to 1.6 drawn bare. A
  pale tile was tried and lost its edge on a light screen; a plate behind the emoji shrank it to a
  coin.
- **One drawing, every device.** `WorkroomChatMarkDrawing` (ThreadingRemoteKit, Core Graphics and
  Core Text, a 100-unit square with y down) draws a mark from its indices; the Mac's pane wraps it
  in an `NSImage` (`WorkroomChatMarkImage`) and the phone in a SwiftUI `Canvas`. Each device chooses
  the style — **Seal** (shape, colour, texture and the initial or symbol; the default), **Monogram**
  or **Bauhaus** — in Settings ▸ Workrooms ▸ Chat marks on the Mac (`workroomChatMarkStyle`) and
  Settings ▸ Appearance ▸ Chat marks on the phone; the colours are content and do not follow the
  theme.
- **The wire.** `GET workroom/chats` answers a participant with `RemoteWorkroomChatsDTO`: each
  chat's mark, name (from its newest question), up to three rooms with what the agent said each is
  for (`purpose`, shown to the person for the first time) and when it closes, and what waits —
  open questions and unread messages, each once, so the counts add up to the badge. `inbox` takes
  `chat=<key>` for one chat's questions; a key this Mac never gave out is a 404, and the owner gets
  a 404 for both. Question summaries and questions carry the chat's mark; a participant's question
  also says where it stands among their questions in its room (`position`, "3 of 6"). The Mac
  advertises `workroom-chats` to a membership; a phone paired with an older Mac keeps its one list.
- **On the phone.** The root lists the chats with something waiting, then the rest under **Nothing
  waiting**; a chat opens its questions under a header with its mark, its name, an AI-agent tag and
  each room's title, purpose and closing date. Inside a chat a row needs no origin line, and the
  open section's rows no **Waiting** badge. A question's header shows the chat's mark and name and
  "Question 3 of 6".

## Agents write Markdown

A question's prompt, background and evidence, and the agent's and the owner's messages, are
Markdown — what the agent's terminal would show: **bold**, *italic*, `code`, ~~struck~~, headings,
lists, quotes, https links and pipe tables. One reading of it, `ThreadingMarkdownModel`, serves
every surface the person sees: the iPhone draws it in SwiftUI (`MobileMarkdownView`; tables and code
scroll sideways, a table through `MobileMarkdownTableLayout`, which measures each cell at its
column's width — `Grid` boxed a table at a height it then drew past, and the last row could not be
reached), the portal as HTML (`MarkdownHTML`, which escapes everything and writes no style
attribute, so the page's CSP is unchanged), and the Mac's Workroom pane through the chat's own
`MarkdownView`. What the person writes is never read as Markdown: it is shown as typed. Field
labels and options stay plain text. `workroom_ask` and `workroom_respond` say so to agents.

Still to come: images, PDFs and Mermaid diagrams attached to a question, drawn on the Mac when it
is asked so the phone and the page only show files.

## Settings ▸ Workrooms is in decision order

The page had been the tunnel and its domain first, then every person with four buttons, then every
room with its questions; the pilot owner found it hard to grasp. Most visits are about getting a
person in, and the app needs no tunnel. So the page is the switch and where the owner's own
questions go; people with **Invite to App…**, **Sign Out…** and **Remove…**; rooms with **Close**; and one fold,
**Answer in a browser**, holding the tunnel, its reserved domain and each person's single-use web
link (Copy Link, Extend Link…). A person's badge says where they will see a question — joined,
invited, signed in, a browser, or not yet — the badge the chat's Workroom pane shows
(`WorkroomPaneFeed.standing`), and **Invite to App…** stands beside only a person it would help.

**Sign Out and Remove say what they end, and Sign Out leads to the new invitation.** Both had one
sentence each, and the difference an owner needed — Sign Out keeps the person and is the step
before inviting them again, Remove ends them — was in the user guide only: on 2026-11-24 an owner
asked which of the two would get a person's phone back in. Each now opens a sheet with a
`ConsequenceListView` (what ends, what stays). Sign Out's offers **Sign Out and Invite Again…**,
which runs `WorkroomPersonRevocation.signOut` and then the ordinary `WorkroomAppInvitationAlert`,
and Remove's says Sign Out is enough for a new invitation. Sign Out is
`ConfirmationPrompt.signOutWorkroomPerson`, asked every time with Return on Cancel, like revoking a
chat: the way back is a different action the owner has to know to take.

**A membership that leaves a phone says so, and from where.** On 2026-11-23 a member's phone forgot
its workroom membership at 10:09, and the Mac's log held only a registration with no kinds — the
withdrawal a phone sends just before it forgets a record — logged like any other. Nothing said
which build the phone ran, or what removed the membership. Now the phone states its version and
build (`x-threading-client-version`, `1.0 (5)`) on every REST request, and the Mac writes it as
`app` on **Remote notifications registered**. A registration with no kinds is logged as **Remote
notifications withdrawn**, with `reason` from `RemoteNotificationRegistrationDTO.withdrawalReason`:
where the phone forgot it (`settings`, `dashboard`, `workroomMenu`, `workroomEnded` or `account`).
The phone's journal records `hostRemoved` with the pairing's `kind` and that same `surface`. It also
records `hostRefreshFailed` (`surface` `workroomEnded`, `reason` `refused` or `authorizationLost`)
when the card offering **Remove from This iPhone** is shown. A problem report from the phone says the
rest. Both statements are written down and never decided on, and the Mac keeps them only when
they are short and plain (`RemoteClientStatement`).
Each room's state is a badge with its readings a line each, and **Close Room…** asks first, in the
pane's words (`WorkroomPaneFeed.closing`). Questions are no longer listed under their room here;
each chat's are in its pane.

## Beside the chat

Settings ▸ Workrooms says what this Mac publishes and to whom; it did not say what a chat is
waiting for, from whom, or whether that person can even see the question. The **Workroom** tab in
the chat's display panel does (`+` ▸ Workroom, View ▸ Panels, the command palette): a
`WorkroomPaneViewController` in `UI/Design` that renders a bounded presentation, and a
`WorkroomPaneFeed` that reads the store and performs what the owner asks.

- **Rooms.** The chat's ties first, then its repository's newest rooms it has not tied; a closed
  room is listed only if this chat worked in it. Each is a card built from the settings kit
  (`SettingsCard`, `FactSheetView`, `ThemedStatusBadge`, a destructive `SettingsUI.actionRow`): its
  state, who it is open to, when it closes, how many of this chat's questions are answered and
  opened, and the newest 20 of them, with a badge only once a question has moved on from waiting.
  **Close Room…** asks first (`ConfirmationPrompt.closeWorkroom`), saying how many questions it
  withdraws and who is told, then closes exactly as Settings does and withdraws its open questions
  (`closeWorkroom`): nobody can answer them in a closed room, so they would only wait on the
  owner's count. Each chat that asked one hears it as mail on the question and asks
  again if it still needs the answer (`WorkroomHost.close` wakes it). Answers and conversations
  stay, and an agent can ask to open the room again. A room closed before closing withdrew its
  questions is settled the same way on the host's refresh (`settleClosedWorkrooms`), withdrawing
  only what was asked before it closed: a question asked in a closed room waits for it to open.
- **Who answers** comes first: each person the rooms are open to or the chat asked, once. The pilot
  pane repeated the same person under every room, set their state in grey caption text joined with
  "·", and offered **Invite to App…** to someone already in the app — the only way the owner learned
  they had joined was the error that button returned. Now a status badge says where they stand
  (`WorkroomPaneFeed.Standing`: joined, signed in, invited, browser, not joined, you), facts say
  when they were last active, how their phone would hear (`workroomReach`) and the last notice, and
  the one action is a real button only where it helps: **Invite to App…** for someone outside the
  app, **Show Invitation…** while one waits, **Remind** while questions wait for someone in it. A
  reminder (`WorkroomAppNotifier.remind`) tells them what waits and opens the first, at most once an
  hour per person (`workroomReminder`, `admitWorkroomReminder`); the pane says when they have not
  been active since the questions were asked. Settings ▸ Workrooms shows the same badge and offers
  the same invitation only while it would help.
- **Opened.** A participant's first opening of a question, from the app or the browser, is kept
  (`workroomSeen`, written in `participantQuestion` beside the reply mark, so later openings stay
  reads). Each room says how many of the chat's questions were opened, and each question when;
  the person's inbox and the portal's footer say that the owner sees it.
- **Questions** sit in their room's card and open into their conversation in place, projected by
  `WorkroomRemoteBridge.project` — the owner's phone's projection, so the two cannot disagree
  about who said what; one asked in a room the pane does not show is listed under the cards. The owner comments under it through `WorkroomRemoteBridge.ownerComment`,
  the phone's path: stored under the owner's name, mailed to the asking chat, and announced on
  the person's phone, wherever it was typed. A draft survives a refresh and is cleared only once
  the store has the comment.
- **Opened after an approval.** Approving `workroom_request_opening` opens the asking chat's
  Workroom tab, where the person and their invitation are one click away, instead of Settings.
- **Not saved.** Like Push Test, the tab is not in the persisted layout and cannot move to a
  detached window. It reads again when it comes on screen, on `WorkroomStatusDidChange` (every
  participant write, the agent's asks, responses and withdrawals, opening and closing), and on
  `SessionSharingDidChange` (an invitation accepted, a person signed out). An equal reading is
  not drawn again, so a refresh that found nothing new keeps the scroll position and the hover.

## Records (schema v12)

### Extending an invitation

Settings' **Extend Link…** and the `workroom.extendLink` command share
`WorkroomLinkExtension` and a native `extendWorkroomInvitation` security-grant confirmation.
The owner adds seven days to the later of the existing expiry and now. The store updates the
same digest-keyed record, retaining its public ID, issue time and single-use state. No plaintext
token is recovered, stored or copied. Pending expired invitations may be renewed; redeemed,
replaced, revoked and removed-person invitations cannot. An exact invitation ID and expected
expiry are revalidated inside the write transaction, preventing stale screens and duplicate
approvals from extending a different link or adding time twice.

This extends the existing host-only Workrooms Settings surface. Themes style its existing
controls; identity, token custody, expiry changes and confirmation remain host-owned. Room
publication and browser session expiry are independent and unchanged. A rotating tunnel address
cannot be repaired by extending the token; a reserved domain is still needed across restarts.

The owner action is infrequent and O(1) indexed reads/writes even with a long invitation history.
The command examines at most the same 50 people as Settings, with one indexed latest-invitation
lookup each; the expected set is a handful. It creates no unbounded views or timer, and database
work stays on `ControllerStore`'s actor. Settings retains its existing bounded page refresh.

| Record (`record.kind`) | Key | Notes |
|---|---|---|
| `workroomPerson` | person UUID; `key` = handle | owner-added, or added on an approved opening; `removed` revokes every device and invitation |
| `workroomPublication` | room id | private (absent) → open (expiry) → closed; closing withdraws the room's open questions |
| `workroomAsk` | question id; `parent` room; `scope` asker | immutable draft and git context; state, answer revision and note count |
| `workroomAnswer` | `<question>/<revision>` | immutable; validated against the form; `recordedBy: agent` and `from` (a note) when the asking agent recorded an answer given in words |
| `workroomNote` | UUID; `parent` question | clarification (person), response (agent), comment (owner, with `name`), decline, withdrawal |
| `workroomInvitation` | SHA-256 of the token; `parent` person | single use, 7 days; a new one revokes the pending one |
| `workroomDevice` | SHA-256 of the session token; `parent` person | 30 days; at most 20 live per person |
| `workroomTie` | `<mailbox>|<room>`; `parent` mailbox | the session works in that room; see the question guard |
| `workroomReply` | question id; `parent` person | an agent message the person has not opened; see the conversation |
| `workroomAccount` | person id; `parent` person | invited (until) → bound to the hosted service's per-host member id; ended by Sign Out and Remove |
| `workroomNotice` | person id; `parent` person | the newest notification that reached their devices, replaced on each |
| `workroomSeen` | question id; `parent` person | when its person first opened it, in the app or the browser |
| `workroomReminder` | person id; `parent` person | the owner's newest reminder; another is refused within the hour |
| `workroomChat` | asker mailbox; `key` the opaque chat key | the chat's mark: colour, shape and texture indices, and the agent's symbol |
| `workroomClosingReminder` | `<room>|<person>`; `parent` person | the room's closing was told to the person; told once |

Tables: `workroom_ask(question, room, asker, person, state, sequence)` with indexes by room, room
and state, asker, person and state, and person alone; `workroom_access(room, person, state,
revision)` with an index by person. A state string this build does not know is unreadable data
(`unsupportedSchema`), never a grant or a revocation.

## Portal

Routes: `GET /assets/portal.{css,js}`, `GET|POST /join/<token>`, `GET /`, `GET /state`,
`GET /q/<id>`, `GET /q/<id>/state`, `POST /q/<id>/{answer,clarify,decline}`, `POST /language`.

- `GET /join/<token>` only shows a Continue button; `POST` redeems. Link previews and mail scanners
  fetch URLs, and a single-use link must survive them.
- `Host` must be the published host (or the loopback listener's, which a rebinding page cannot
  produce). A `POST` must come from exactly the published `Origin`, as a url-encoded form of at most
  64 KiB carrying the form token, which is derived from the session token and needs no storage.
- Cookie `__Host-wr`, `Secure; HttpOnly; SameSite=Lax` (Lax so a link opened from mail redirects).
- Every response, errors included: CSP `default-src 'none'; script-src 'self'; connect-src 'self';
  style-src 'self'; img-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'`,
  `nosniff`, `no-referrer`, `no-store`, `noindex`, HSTS, COOP/CORP.
- Missing, foreign and revoked answer with the same 404. Every request re-resolves the device,
  the person, the room grant and the room's openness.
- Rate limits per device (120/min), for joins (20/min) and globally (600/min); never per client
  address, which is always loopback and whose forwarding headers can be forged.
- The socket refuses a repeated `Host`, `Origin`, `Cookie`, `Content-Type` or `Content-Length`
  (the shared parser would keep the last), caps headers at 16 KiB, waits 10 s for them, answers
  one request per connection and keeps at most 32 open.
- Every agent- or person-written string is escaped and rendered as text; directional overrides
  are replaced. The one script only polls (see the conversation section above). A print
  stylesheet stands in for the trial's PDF.

## Review batches

Questions have no per-session hourly quota. A review with 211 independent decisions must be
publishable in one run without combining unrelated decisions or waiting for a clock window.
The capacity bound is 500 open questions per room, checked in the same transaction as the
question and its mail. Answered, declined and withdrawn questions release capacity; an exact
idempotent retry still succeeds when the room is full. Existing `workroomAskRate` records are
ignored, so an already-exhausted counter does not require a reset or a schema migration.
The opening approval, room summary and tool context use an indexed count of the bounded open
set, so they include the full batch even beyond the context's 200-question history sample.
`workroom_context` keeps its history scan bounded and reports `question_history_complete`;
its open count is exact even when older closed-state counts are partial.

Workroom question and reply mail bypasses the agent-to-agent send-rate counter. Otherwise the
ordinary 20-per-minute mail fuse would replace the removed hourly block. This exception is only
the internal `viaWorkroom` route: ordinary agent mail retains its rate fuse, and person mail is
still refused through public send and peer paths. Inbox capacity, chain limits, room access,
form sizes and the portal's device/join/global rate limits still apply.

## Scaling contract

| Quantity | Expected | Bound |
|---|---|---|
| People | a handful | Settings shows 50; `workroom_find` lists up to 200 |
| Rooms per project | tens | `workroom_find` examines 4 pages of 50; Settings shows the newest 20 of 200 read |
| Open questions per room | 1–211 in a review batch | 500, enforced at `ask`; the indexed capacity scan examines at most 500 rows |
| Asks per session | a complete review batch | no timed quota; room and mailbox capacity bound outstanding work |
| Answer revisions / messages per question | 1–3 / 1–10 | 20 / 60, plus one closing note |
| Reply marks per person | a few | one per question; the New messages scan examines at most 500 |
| App badge count | a few | open questions and marked replies, at most 500 rows of each examined per count |
| Owner's question list | tens to hundreds | 20 a page through `record_page`, at most 500 index rows examined when skipping what waits; the poll fingerprints the first page and who has what waiting |
| A person's colour | a handful of people | one count per person a response shows, through the parent index, at most 500 rows each; nothing stored |
| What waits, by person | a handful of people, a few each | rooms as the dashboard's count reads them; their open questions through the room-and-state index, index columns only, 500 rows in all; 20 shown per person, 99 in all, payloads decoded for those only |
| Page polls | one per visible tab every 4 s | each a bounded count; the device limit is 120 a minute |
| Inbox page | 20 shown per section | at most 500 index rows examined per section per request; `more` says it stopped there |
| A chat's Workroom pane | a room or two, tens of questions | rooms: the chat's ties (100) and 2 pages of 50 of its repository's, 6 shown; questions: 4 pages of 50 examined, the newest 20 shown per room; their openings looked up by id, 100 a statement; people: those of the shown rooms and questions, a few store reads each; one conversation within the per-question bounds above |
| Notices held for a summary | a batch of questions | one entry per person and kind while a 60 s window is open; at most the room's 500 open questions |
| A person's chats | a few | 500 of their newest questions and 500 unread marks examined; one question decoded and one mark read per chat; a new mark reads the marks of at most 500 askers |

No layout, scroll or stream callback reaches the store. The portal decodes a payload only for a
row it shows. Tool JSON is encoded on a worker. A batch remains a sequence of bounded atomic
asks; no call constructs every question's UI. The 500-question regression checks capacity,
idempotence and released slots; the 211-question portal regression follows every 20-row page
and answers the last question through the real participant route.

A store query returns at most 101 rows unless it says otherwise (`ControllerDatabase.defaultRowLimit`:
a page of 100 and the row that says there is more). The scans above that read up to 500 index rows
in one query pass that LIMIT as `rowLimit`. Without it a person asked more than 101 questions got
`query_limit`, which the remote door answers as 400, and the phone showed "The Mac returned HTTP
400" where their chats should be (2026-12-09, at 104 questions). The same read broke their badge
count, a question's place in its room and closing a room, once each passed 101 rows.
`moreThanAPageOfQuestionsStillListsCountsPlacesAndCloses` asks 102. A new scan wider than a page
names its bound the same way, or pages like the inbox does.

## Threat model

Native approval guards the tool path, not the user account. An agent shell running as the user
could write `mailbox.db`, start its own tunnel or read the clipboard after Copy Link; if Threading
has the Accessibility permission, scripted clicks could reach a sheet. These are the same limits
every same-user secret in Threading has (`permissions.md`). What the design does guarantee: no tool
result ever contains a link or token, the web side has no owner capability, tokens are stored only
as digests, and nothing is reachable from outside until a room is opened to a named person.

An app membership is a Remote Access guest capability: its bearer lives in the guest-share Keychain
record and is bound to the device that accepted it, like a shared chat's. It reaches only the
`workroom/…` routes as its person; every other route sees a guest with no chat and no terminal. A
notification's title and first lines leave the Mac through the hosted broker and Apple.

## Verification

`swift test` in `Packages/ThreadingController` (`WorkroomQuestionTests`, `WorkroomPortalTests`)
covers the records, forms, mail containment, the v11 upgrade, single-use redemption under
concurrency, digests on disk, bounded inbox scans, reply marks and their sections, the next
question, the fingerprints, conversation order within one second and the whole portal policy.
`THREADING_RENDER_OUT=<dir> swift test --filter rendersTheInbox` writes a signed-in inbox, a
conversation and an unanswered question with their assets, for review at phone width.
`WorkroomRemoteBridgeTests` (app) covers who is a viewer, route parsing, the participant/owner
permissions, the conversation projection in the person's words and the vocabulary pins; the broker's
`apns.test.ts` covers the `workroom` kind and the badge bounds. `ThreadingTests`
covers the git capture against a real repository, tunnel recipes and fake tunnel processes, the
socket against a real listener, the sheet's words, the opening ledger, the tool group's absence
while off, and the Settings page (`WorkroomsSettingsRenderTests`, light and dark). A pilot over a
real tunnel should check that a form post arrives with `Content-Length` and which `Host` the
provider forwards.
