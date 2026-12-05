# Screen sharing

**Status:** Draft, in active design (2026-11-24). The first slices are shipped: live USB video in
the physical iPhone pane
([`physical-iphone-pane.md`](../architecture/physical-iphone-pane.md#live-video-over-usb)), the
header's iPhone button
([`physical-iphone-pane.md`](../architecture/physical-iphone-pane.md#the-headers-iphone-button)),
the cabled iPhone watched from the owner's own paired iPhone
([`simulator-sharing.md`](../architecture/simulator-sharing.md#physical-iphones)), and H.264 video on
that route for phones that decode it
([`simulator-sharing.md`](../architecture/simulator-sharing.md#rules)). Everything below
extends [Simulator sharing](../architecture/simulator-sharing.md)'s wire, core and socket rather
than adding a second path.

This is one system, not a feature per device. It shows three kinds of **screen**, a **device**, a
**simulator** and a **window**, to whoever may take their pictures: the person's own iPhone, other
people, the chat's agent, and the chat itself as a clip. [The system](#the-system) comes first
because every phase and track further down is one cell in it. Its core is to live in a package
of its own, [`ThreadingScreenKit`](#the-package), with Threading as its first host.

## The system

Four words carry the design.

| Word | Means | In code today |
|---|---|---|
| **Screen** | Something a chat's panel shows whose picture can leave its pane: a device, a simulator or a window | A `SharedScreenSource`, keyed by `SharedScreenID` |
| **Consumer** | Anything that takes a screen's pictures: the pane, a recording, a viewer, the chat's agent, the clip ring | A term in the pane's `wantsFrames` or `wantsPreview`; a `SharedScreenConsumer` |
| **Grant** | What lets one consumer take them, given by the person | Pairing and `SimulatorPhoneControlGrants`; later the share record and the agent's view grant |
| **Stream** | How pictures reach a consumer that is not on the Mac | The `/ws/simulator` socket, its codecs and its credit window |

```text
 SCREENS                                              CONSUMERS
 device     iPhone on a cable    ─┐                ┌─ the pane, its presenter window, a recording
            iPhone broadcasting  ─┤                ├─ the owner's paired iPhone
 simulator  iOS Simulator        ─┼─▶ showFrame ─▶ ├─ paired people, anyone at the address
            Android emulator     ─┤  one picture   ├─ the chat's agent                      (A)
 window     a browser tab        ─┤  per screen    └─ the last 30 seconds                   (B)
            a picked Mac window  ─┘
```

Eight rules make it one system. The first three are already true of what shipped. The rest keep it
true as kinds and consumers are added.

1. **A screen belongs to the chat whose panel shows it.** A chat's screens are its Simulator
   workspace's members, its iPhone tab and its windows. Closing the tab or ending the chat ends
   every consumer of that screen.
2. **One picture path per screen.** Every picture passes through the screen's `showFrame`, so the
   pane, a recording, every viewer, the agent and a clip never disagree about what it showed.
3. **A consumer is demand.** A screen nobody takes pictures from is not captured. A hidden tab
   keeps capturing while one consumer remains, and lets its device go when the last one leaves.
4. **A kind is written once and a consumer is written once.** A new kind of screen answers the
   source seam and gets every consumer. A new consumer attaches to the seam and works with every
   kind. Nothing is written per pair, and neither names the other's type.
5. **A screen says what it is, and nobody asks what kind it is.** Its [traits](#screens) decide a
   prompt's warning, whether a finger can be offered and whether its frames arrive encoded. This
   is `AgentKind.capabilities`' rule for runtimes, applied to screens: behaviour chosen by
   comparing kinds outside the seam is refused in review, and can become a line in
   `scripts/check_architecture_boundaries.sh` once the traits exist.
6. **Each consumer has one grant, and viewing is never input.** The person gives it at the Mac:
   through the native prompt wherever it reaches beyond them, and from a menu row where it reaches
   only the chat's own agent. An agent never gives, widens, extends or asks for one.
7. **The tab shows who is taking its pictures.** REC, SHARING with the number watching, Shown on
   paired iPhone, The agent can see this screen, Keeping the last 30 seconds: one row, in one
   place, the same on every kind.
8. **One wire.** One socket route, one frame format, one codec negotiation and one credit window
   for every kind. A kind adds an id form and a name, never a route.

### Screens

| Family | Screen | Id on the wire | Frames | A viewer's finger | What it can show | State |
|---|---|---|---|---|---|---|
| Simulator | iOS Simulator | Its UDID, bare | Pictures at up to 60 fps; the Mac encodes | One, with the control grant | A test device's apps | Shipped |
| Simulator | Android emulator | `android-avd:<id>` | Pictures when the screen changes; the Mac encodes | Decided when listed | A test device's apps | A workspace member; not listed to viewers yet |
| Device | iPhone on a cable | `iphone:<UDID>` | Pictures at about 60 fps; the Mac encodes | Never | Everything on a person's phone, notifications included | Shipped |
| Device | iPhone broadcasting | The same `iphone:<UDID>` | H.264 the phone encoded; forwarded | Never | The same | [Phase 5](#without-the-cable) |
| Device | Android phone on USB | `android-usb:<serial>` | Pictures, or `adb screenrecord`'s H.264 forwarded | Decided when listed | Everything on that phone | A workspace member; not listed to viewers yet |
| Window | A browser tab of the chat | `tab:<tab UUID>` | WebKit snapshots; the Mac encodes | Never | The page, and whatever the person is signed in to on it | [W1](#windows) |
| Window | A Mac window the person picks | `window:<UUID of the pick>` | ScreenCaptureKit; the Mac encodes | Never | Everything in that window | [W2](#windows), after a decision |

Each id form is one no other kind can take, as `iphone:` is today. The family is derived from the
id and never stored beside it, the rule `SimulatorDeviceID.platform` already follows.

A screen describes itself with five traits, and consumers read those instead of its kind:

| Trait | Values | Decides |
|---|---|---|
| **Personal** | Yes for a screen that shows a person's own things: a physical iPhone, a picked window. No for one made for the work: a Simulator, an emulator, the chat's browser tab | Whether the agent needs a grant, and the warning in every prompt |
| **Input** | None, or one finger | Whether control can be granted at all |
| **Frames** | Pictures the Mac encodes, or H.264 the source already made | Whether video is encoded per viewer or forwarded |
| **Sound** | None, or a microphone the person switched on | Narration (track C) |
| **Logs** | Device Logs, the browser's console and network entries, or none | Logs on the same clock (track D) |

### Consumers

| Consumer | Takes | Grant | Lasts | The tab says | Bound |
|---|---|---|---|---|---|
| The pane and its presenter window | Live pictures | None: the person is at the Mac | While shown | Nothing | One each |
| A recording | A file | The person starts it | Until stopped | REC | One per screen |
| The owner's paired iPhone | Live video or stills | Standing, from pairing: an owner's device watches every screen of a chat it can see | Until the device is revoked | Shown on paired iPhone | 4 per screen |
| Paired people, anyone at the address | Live video | A [share](#the-user-contract), approved in the native prompt | 30 minutes by default, 24 hours at most | SHARING and the number watching | 10 per share |
| The chat's agent ([A](#in-the-chat)) | One picture when it asks | None on a screen made for the work; a view grant for one chat on a personal screen | Until the chat ends, the tab closes or the person revokes it | The agent can see this screen | On request only |
| The last 30 seconds ([B](#in-the-chat)) | A ring of encoded frames | The person turns it on for that tab | Until turned off or the tab closes | Keeping the last 30 seconds | 30 s and 16 MB per screen |

Input is not a consumer. It is a second, separate grant on a screen whose Input trait allows it:
today **Allow Control from iPhone**, per Simulator. No row above ever includes it.

### What works with what

| | iOS Simulator | iPhone on a cable | iPhone broadcasting | Browser tab | Picked window |
|---|---|---|---|---|---|
| Pane, presenter window, recording | Shipped | Shipped | 5 | It is the tab | W2 |
| The owner's iPhone watches | Shipped | Shipped | 5 | Shipped as Browser Follow and Mirror, outside this stream | W2 |
| The owner's iPhone drives | Shipped, with the control grant | Not planned: its own authority | Cannot: a broadcast carries no input | In Mirror, where the page runs on the phone | Never |
| Paired people, the address | 6, 7 | 6, 7 | 6, 7 | W1 | W2 |
| **A** The agent sees it | Already, through `simulator_*` | A | A | Already, through `browser_*` | A |
| **B** The last 30 seconds | B | B | B, as the phone's own H.264 | B | B |
| **C** Narration | The Mac's microphone, later | The Mac's microphone, later | C | The Mac's microphone, later | The Mac's microphone, later |
| **D** Logs on the same clock | D, from Device Logs | D, from Device Logs | D, from Device Logs | D, from the console and network entries | Later |
| **E** A share started from the screen itself | No | No | E | No | No |

A cell naming a phase or a track is planned there; [Phases](#phases) has the order. Android
members take the iOS Simulator column (an emulator) or the cabled iPhone column (a phone on USB)
once they are listed.

**Mirror is a way to arrive, not a second path.** [Mirror](mirror.md) puts a page on the owner's
phone, rendered by the phone's own WebKit. That is not a screen in this sense and stays Mirror's.
Where Mirror shows pixels, in its Simulator phase, it opens this system's stage on this system's
stream.

### The package

The core leaves the app for a package of its own, `Packages/ThreadingScreenKit`, in the seam step
(**S** in [Phases](#phases)). Decided on 2026-11-24. A package and not a renamed directory, because
the compiler then refuses what a boundary script can only look for: the core cannot name a pane, a
window, a chat or Threading's settings. It is also what a second host would link if the system
ever runs outside Threading. Nothing else about that is decided; the
[decision record](../decisions/screen-companion.md) holds what is open.

**The move shipped on 2026-11-24**, with the Input trait; the rest of step S follows. The core
used to name the app in four places: `SimulatorDeviceID`, `PhysicalDeviceID`, `PreferenceStore`
behind the control grants, and the protocol the server calls. Each became a question the kit asks
its host. [Simulator sharing](../architecture/simulator-sharing.md#seams) has the seams as they
are now.

| Was, in `Core/Simulator/Sharing/` | In `ThreadingScreenKit` |
|---|---|
| `SharedDeviceID` | `SharedScreenID`: its wire forms, `.simulator`, `.android` (addressable, offered to no phone yet) and `.iPhone`. The kit never parses one; Threading converts its own ids and checks what a phone addresses (`SharedScreenID+Threading.swift`) |
| `SimulatorShareSource`, `SimulatorShareSourceObserver`, `SimulatorShareSourceResolving` | `SharedScreenSource`, `SharedScreenConsumer`, `SharedScreenResolving` |
| `SimulatorShareCenter` | `ScreenShareCenter`, made by its host, with no `shared` instance. It asks the host whether viewers may drive a screen at all, and hears when that answer changes |
| `SimulatorShareViewerStream`, `SimulatorShareFrameEncoder`, `SimulatorShareVideoEncoder` | `ScreenShareViewerStream`, `ScreenShareFrameEncoder`, `ScreenShareVideoEncoder` |
| `SimulatorShareViewerID`, `SimulatorShareTouchOwner`, `SimulatorShareSourceStatus`, `SimulatorShareInputOutcome`, `SimulatorShareChannel` | `ScreenShareViewerID`, `SharedScreenTouchOwner`, `SharedScreenStatus`, `SharedScreenInputOutcome`, `ScreenShareChannel`. The one finger is any screen's whose Input trait is one finger |
| `SessionID` as the key of a chat's screens | `ScreenOwnerID`, opaque to the kit. In Threading it is the chat's session id, which the socket's path already carries |
| `RemoteSimulatorShareClose` | Moved to the wire, in `ThreadingRemoteKit`, where the phone's own close codes are |
| Not built yet: the clip ring and its `.mp4` writer (B), a share's admission and lifetime rules (6) | Built in the kit from the start |

`SharedScreen` rather than `Screen` alone, which beside AppKit reads as a display.

| Stays in Threading | Why |
|---|---|
| The sources: the Simulator pane, the iPhone pane, later a browser tab and the Window tab, with the capture behind each | They are panes, and they answer the kit's seam. Capture moves behind the seam only when a second host needs it |
| `ScreenSharingHost`, in `Core/ScreenSharing/` | Threading's half: the one center the app shares, a chat's screens only while the door may show that chat, and control from the grant and the consent below |
| The resolver | It reads a chat's panel |
| The door: `RemoteAccessServer`'s upgrade, authentication and forwarding, and `RemoteScreenSharing` | Pairing, accounts and revocation are Threading's. The kit is handed a channel and what that credential may do. The protocol sits beside the host, because `Application/` imports only Foundation and the wire |
| Grants and prompts: `SimulatorPhoneControlGrants`, the Mac's control consent, the agent's view grant, the native prompt | Kept with Threading's preferences and asked in its UI. The kit is handed the answer, as it is handed the Mac's consent today |
| The tab's row and menu, the chat binding, a clip's attachment, the logs join, the agent's tool | Threading's UI and its chat |
| The wire, in `ThreadingRemoteKit`, and the phone's decoder and stage | The phone links the wire too. The kit depends on it; whether the screen wire moves into the kit is left for later |

**The kit's rules:**

- **It imports no AppKit and nothing of the app.** Foundation, CoreGraphics, Accelerate, ImageIO,
  CoreMedia, CoreVideo and VideoToolbox, plus `ThreadingRemoteKit` for the wire and, through it,
  `ThreadingDomain`. The compiler holds the second half; `check_module_boundaries.py` holds the
  list.
- **macOS 13 only, at first.** The encoders are the Mac's. It checks concurrency completely, as
  the app does.
- **Its tests moved with it.** `ScreenShareCenterTests` and `ScreenShareCoreTests` are the kit's
  own, run by `swift test` outside the hosted app, and the kit is in `scripts/test-packages.sh`.
  Threading's half is tested in the app (`ScreenSharingHostTests`), and so are the panes
  (`SimulatorPaneSharingTests`, `RealDevicePaneTests`).
- **The wire's tokens never change**: `/ws/simulator`, `device=`, `simulatorState`, `simulatorAck`
  and the workspace's `simulators`. Shipped phones speak them, and `RemoteRouteVocabularyTests`
  pins them. The Swift names in `ThreadingRemoteKit` and the phone app (`RemoteSimulator…`,
  `MobileSimulator…`) can follow later, as a mechanical step that nothing waits on.

The seam step also adds four things, with no change in behaviour:

- **Traits** on every source. Shipped with the move for Input: the center's access decision reads
  it instead of asking whether the id is a Simulator. The others arrive with the consumers that
  read them: Personal shipped with track A, and decides what the chat's agent may see.
- **A time on every picture**. Shipped (`SharedScreenTime`): this Mac's uptime clock, at capture
  where a stream knows it and at arrival otherwise, handed to consumers with the image. The ring, a
  clip's timestamps and track D will read it.
- **A role for every consumer** (viewer, look, ring) and one summary per screen, from which the
  tab's row is drawn. Shipped with track B, which brought the second role, and A the third, the
  agent's look, which the row never shows because it is gone at once: `SharedScreenConsumers`
  keeps a source's consumers and summarises them, and every screen's status line says the same
  words from it. The pane's own presenter and recording still report on their own; they join the
  summary when the row grows its next member.
- **One contract suite that every source runs**. Shipped as `SharedScreenSourceContract`: a hidden
  tab kept capturing for a consumer, the picture already on screen delivered at once with its time,
  times in order, the last consumer leaving releasing the device, closing the tab ending every
  consumer, and input refused where the trait says none. Both panes run it. It lives in Threading's
  tests rather than the kit for now, because a second, test-only product linked into the hosted
  test bundle would put a second copy of the static kit in the process. A second host moves it.

Encoded frames from a source join the seam with phase 5, the first source that has them.

### Growing it

**A new kind of screen** needs five things and no change to any consumer: an id form no other kind
can take, with its `kind` token; a source that answers the seam; a line in the resolver that lists
it for its chat; its traits, with the one sentence that says what it can show; and a pass of the
contract suite.

**A new consumer** needs five things and no change to any pane: a role; a grant, and the place the
person gives it; its words in the tab's row; a row in the [scaling contract](#scaling-contract);
and a row in the two tables above.

**An older phone is never shown a kind it would misname.** A phone shows a kind it does not know
as a Simulator, which is harmless for an emulator and wrong for a window. So the phone says which
kinds it knows when it asks for a chat's screens, as it lists `codecs` on the socket, and the Mac
lists only those.

## The user contract

The person at the Mac starts **Share Screen…** from a screen's tab: a physical iPhone, a Simulator
or a window. The sheet asks who may watch, and the answer is part of the share:

| Audience | Who can open it | Where it opens | How they get in |
|---|---|---|---|
| **My own devices** | The owner's paired iPhones | The paired iPhone's Workspace | Already today, without a share |
| **Paired people** | People who accepted **Invite to App…** and signed in, Workroom people among them | Their Threading app | Trusted people directly; others ask |
| **Anyone at my address** | Whoever opens the address | Any browser, or the Threading app | **Ask to watch** (default) or **Open while sharing** |

**The same actions on every screen.** A screen's tab menu holds one group in one order, whatever
the kind: **Share Screen…**, **Keep the Last 30 Seconds**, **Send Last 30 Seconds** and, on a
personal screen, **Let the Agent See This Screen**. Each is a registered command that acts on the
selected screen, so the command palette and editable shortcuts reach it. While a share is live the
group offers **Copy Address**, **Watching now** with a revoke for each viewer, and **Stop
Sharing**.

**For a cabled phone, the header's iPhone button is the short way in.** It appears when a trusted
phone is plugged in. One press shows the phone live, and while it is on screen the button's menu
holds the same group. Sharing adds a fourth state in which the button itself shows **SHARING** and
the number watching. The person always sees, in the one place they started it, that they are
sharing.

A share is view-only. It has a lifetime chosen at start: 30 minutes by default, 2 hours, or until
stopped, and never more than 24 hours. It ends early when the tab closes, the screen goes away,
the session ends or the person presses **Stop Sharing**. While it is live, the tab and its
presenter window carry a **SHARING** badge beside REC, and the session's Sharing pane lists who is
watching now.

Nothing is reachable until the person approves the sheet on the Mac. The approval names the
screen, the audience, the lifetime and what that screen can show: for a physical phone, everything
on it, notifications included; for a window, everything in it. Agents cannot start, widen or
extend a share, and cannot admit a viewer. Approvals go through the native confirmation prompt,
like a Workroom opening, because an agent can click a web page.

## Who gets in

An address is not a secret. It is printed on slides and sent in chats, so it never admits anyone
by itself. Possession of a link was the key in the first version of this draft; a person's
identity is now the stronger key wherever one exists.

- **Paired people** are proven by their account. The Mac already binds each person who accepted
  **Invite to App…** to their account (`redeemMemberClaim`, `ControllerStore.bindWorkroomAccount`),
  and their app reaches the Mac over Hosted Direct with a credential only that account holds. A
  standing per-person setting on the Mac, **Can watch my screen without asking**, off by default,
  lets that person in without a prompt. A paired person without it asks, like anyone else.
  Removing the person revokes the access at once.
- **Ask to watch.** A visitor at the address gives a name. The Mac shows "Anna wants to watch" with
  Allow and Deny, through the native prompt. Allowed viewers appear in **Watching now**.
- **Open while sharing.** Anyone who opens the address during the share watches, up to the viewer
  bound. Meant for a demo on a call; the sheet says that anyone with the address can watch.
- A trusted paired person who opens the address from the Threading app skips Ask to watch.

## Addresses

Shares live on their own domain, **`device.here`**, never under `threading.codes`.
`david.device.here` reads as a sentence and describes device sharing generally, not one product's
feature. It costs $100 a year from the first year, against `threading.live`'s $2.50 and then $31.
`threading.live` named the product a viewer could look up. On `device.here` the viewer page does
that instead (below). `remotedevice.live` was set aside because it reads like the remote-access
tools that tech-support scams use. `yourdevice.here` was set aside because it reads like a scam
pop-up, and because it tells the viewer that someone else's phone is theirs.

- **The page says who is behind it.** A generic domain names no product, so every viewer page
  carries a small **Shared with Threading** line linking to what that is, the sharer's display
  name, and **Report**. Reserved names (`apple`, `support`, `login`, brands) matter more here than
  on a branded domain.
- **Until the app goes public, use a domain the project already owns.** Development and TestFlight
  use an interim hostname. A path form such as `share.threading.codes/amber-fox-7k2` needs no
  wildcard certificate and no per-person subdomain. `device.here` is bought at launch. The share
  domain and the address shape are therefore one service setting and one app setting, never
  written into code or the wire, so the switch is configuration. Interim addresses stop working at
  the switch, which is acceptable before launch, when no stranger holds one.

- **It is its own registrable domain.** A name someone chooses, showing whatever their phone shows,
  is phishing bait (`apple-support.device.here` playing a fake support screen). If a browser's
  malware list ever flags the share domain, `remote.threading.codes`, which every paired phone
  depends on, must not go with it. It also gets Cloudflare's free first-level wildcard certificate
  (`*.device.here`). A second-level name such as `*.share.threading.codes` would need a paid
  certificate add-on.
- **Each subdomain is its own site.** List `device.here` on the Public Suffix List, so one
  person's page cannot read or set another's cookies or storage. Until it is listed, the viewer
  keeps nothing in cookies.
- **Free:** a random, stable address (`amber-fox-7k2.device.here`) with **New Address** to
  rotate it.
- **Subscribers** (see [`ios-hosted-subscription.md`](ios-hosted-subscription.md)) choose a name
  (`david.device.here`), or point their own domain at it (`iphone.david.com`). An own domain is
  one CNAME to the share zone plus a TXT record proving ownership. Cloudflare for SaaS issues its
  certificate.
- **A name belongs to the Threading account, not to a Mac.** It points at whichever of the
  account's linked Macs is sharing. One name per account. Lowercase letters, digits and hyphens,
  3–30 characters. Reserved and brand names are refused.
- **A name that has been used is never reassigned.** If a lapsed `david` went to someone else,
  every old link to it would show a stranger's screen. When a subscription lapses, the address says
  it is unavailable, and the account's random address keeps working.
- **Proposed: one address per person, a stage rather than a device.** The address shows whatever
  the person is sharing now: the iPhone, a Simulator, a window. When two screens are live it lists
  both. Device-specific names become unnecessary, and every future kind of screen gets an address
  without new naming. Paired people see the same list in their app. Admission applies to
  the stage; each share keeps its own lifetime and Stop Sharing.

## What it costs to run

| | Cost |
|---|---|
| Hosted page and signalling | Ordinary Worker requests |
| Video between Mac and viewer, direct | Nothing: it does not touch the service |
| Video relayed through TURN | $0.05/GB egress after 1,000 GB a month. About 1.1 GB per viewer-hour at 2.5 Mbps. Ten relayed viewers for 30 minutes is about 5.6 GB, or $0.28 |
| `device.here` | $100 a year; one wildcard DNS record and Worker route, nothing per name |
| Own domains | $0.10 a month each after the first 100 |

Traffic is the variable cost, not names, and a random address costs the same traffic as a chosen
one. So names and own domains are subscriber features, and the free tier carries a monthly
allowance of relayed traffic. A direct connection costs the service only the handshake, so free
use that connects directly is effectively free to run. Prices are Cloudflare's as published in
November 2026; check them again before launch.

## Why a share is its own record

A guest today reaches one chat, one terminal or one Workroom person (`RemoteScope`), and
`canViewSimulators` is owner-only. A screen is a fourth thing to reach, and it must not ride on a
chat share. A chat guest has never seen the screen, and sending someone the screen must not hand
them the conversation.

- **Scope.** `RemoteScope.screen(ScreenShareID)` covers no session, terminal or Workroom. It
  reaches only `/api/me`, with an empty catalogue that advertises `screenShare`, and the screen
  socket for its own share. Every other route already refuses a guest.
- **Record.** `RemoteGuestShareRecord.TargetKind.screen` holds the screen's id, its session, the
  audience, the admission mode, the lifetime and the frame budget, and lives in the same Keychain
  store. It is the same record for a device, a simulator and a window. Revocation reuses
  `revoke(_:)`, which already closes connections by share ID.
- **Audience at redemption.** A share admits up to ten viewers. An address viewer's device is
  bound on first use, as a chat member's is, and each appears by name in **Watching now** with its
  own revoke. A paired person is admitted through their existing account-bound membership; the
  check is that the binding still stands and, without a prompt, that the person is trusted.
- **View only.** A screen guest never drives. A Simulator shares the Mac's network, so a guest's
  touch could reach the Mac's localhost. A physical phone's touch is a person's phone. A window
  has no finger at all. A future control grant needs its own reviewed authority surface; widening
  this one is not a substitute.

## Devices

**On a cable: shipped in phase 3.** `RealDevicePaneViewController` is a `SharedScreenSource`
beside the Simulator pane, keyed by `SharedScreenID`, whose iPhone form on the wire is
`iphone:<hardware UDID>`. A viewer is a term in the pane's `wantsPreview`, beside the pane, the
presenter and a recording. A hidden pane keeps capturing while someone watches, and lets the device
go when the last viewer leaves. Every picture passes through `showFrame`.

### Without the cable

The live picture needs a cable today: CoreMediaIO publishes a phone's screen only over USB, and a
phone on Wi-Fi gets the screenshot preview, about six frames a second, with Developer Mode. Making
Threading an AirPlay receiver was considered and
[rejected](../decisions/airplay-receiver.md): no public API, a reverse-engineered protocol whose
open implementations are GPL, and one iOS update away from breaking. Instead the phone sends its
own screen (phase 5).

- **A broadcast extension in Threading Remote.** ReplayKit's broadcast upload extension receives the
  whole screen, across apps, from the moment the person starts it until they stop it. App Store
  apps share screens this way.
- **It starts on the phone, in a chat.** The chat's Workspace on the phone offers **Show This
  iPhone**, which opens the system broadcast picker with Threading's extension already chosen.
  iOS's own Start Broadcast, its countdown and the red status-bar indicator are the consent. The
  Mac cannot start a broadcast. The phone stops it from the indicator or Control Center, and the
  Mac can end it. The broadcast belongs to that chat, as a cabled phone belongs to the chat whose
  tab shows it.
- **On the Mac it is the chat's iPhone tab, live over Wi-Fi.** The broadcast is a second way the
  iPhone tab gets live pictures, behind the same `openLiveScreen` that opens the cable's video,
  and tried after it. So the id, the tab's row and menu, the agent's grant, the ring, the presenter
  and recording, and the contract suite all hold without a new source: every picture still passes
  through `showFrame`. The tab says **Live broadcast**; its device chip already names the phone.
  A phone that is both cabled and broadcasting is one screen, and the cable wins: native
  size at 60 fps, with nothing encoded on the phone. When the chat has no iPhone tab, the broadcast
  opens one, as the header's iPhone button does.
- **Which iPhone it is: the Mac decides.** The tab knows a phone by its hardware UDID from
  CoreDevice, and an iOS app cannot read its own UDID. The pairing says who is paired, not which
  hardware. So the extension says its model (`utsname.machine`, CoreDevice's `productType`) and
  its iOS version, and the Mac binds the broadcast to the one iPhone CoreDevice knows with both;
  the name can only refuse. That is the rule live video already follows: bind only when nothing
  else could be the phone. The binding is kept on the pairing record, so it survives an iOS update.
  A phone it has never seen through Xcode is refused in words on both sides, and plugging it in
  once makes it known. Two identical phones on one iOS version are refused too, which nothing
  settles yet. The phone's word is never taken for a
  UDID: one paired phone could otherwise take another's screen and its agent grant.
- **The phone encodes once.** The extension encodes H.264 with VideoToolbox and sends the
  `h264Key`/`h264Delta` frames phase 4 defined. Its memory limit (about 50 MB) leaves room for
  the encoder and its pool and little else, so it holds no copies of pictures and links no WebRTC.
  ReplayKit hands over pictures in the sensor's orientation with an orientation tag; the phone
  sends the orientation and forces a keyframe when it changes, and the Mac turns the decoded
  picture upright, since every consumer assumes an upright one.
- **Decoded first, forwarded later.** In the first slice the Mac decodes for its pane, and viewers
  get video the Mac encodes from the decoded picture, as for every other screen. Forwarding the
  phone's own frames to video viewers and the ring is its own slice (5e), because it is the one
  place frames skip `showFrame`. It adds the Frames trait, follows the Mirror draft's rules (when a
  viewer's credit runs out, drop that viewer's frames until a keyframe, ask the phone for one, and
  never replace a delta), and appends the phone's frames to the ring without encoding them again.
- **Its own socket, the share's frames.** Rule 8 is about the stream to consumers: one route for
  every kind. A broadcast is the only screen whose pictures start off the Mac, so it is the source
  side that needs a way in: `/ws/broadcast/<session>`, authenticated like every socket (the first
  frame is `auth`, an owner device's token bound to its device id). The frames are the share's own
  (tags 2 and 3) and the credit window is the share's, turned round: the Mac acknowledges what it
  has decoded and asks for keyframes. The viewer socket still caps what a phone sends at 1 KiB.
- **Credit is the demand.** The Mac gives the phone credit only while a consumer takes pictures
  (rule 3). With none, the extension encodes nothing, so a hidden tab, a cable that won, or a
  closed tab costs the phone no battery, and the Mac never has to stop a broadcast it cannot stop.
  A phone that sends past its credit is closed. Nothing decodes on the shared remote queue or on
  the main actor; decoding has its own queue and keeps one picture.
- **Over the LAN first.** The extension reaches the Mac's local listener, the route a paired phone
  at home already uses. Hosted Direct from inside the extension waits for a measurement of the
  WebRTC stack's memory against the extension's limit. The app cannot relay for the extension,
  since iOS suspends it while the person is in another app.
- **No credential of its own.** The extension reads the app's pairing, so the Mac's existing
  revocation ends a broadcast too. The paired Macs and the device id were in the app's own
  keychain group, which an extension cannot read; slice 5b moved both into the App Group's
  keychain group, `group.codes.threading.mobile`, with a migration that copies before it deletes.
  The extension decodes only the parts it needs (the Mac's address, token, pins and its own device
  id) with `RemoteSharedPairing`, not the record that carries WebRTC types.
- **Everything on the phone's screen is sent**, notifications included. The phone says so once,
  before the picker first opens, and the Mac's tab says **Live broadcast**.
- **Watch-only.** ReplayKit carries no input, so a broadcasting phone cannot be driven from the Mac
  or from another phone.
- **It never watches itself.** The broadcasting phone would see its own screen in its chat's
  Workspace and could open a stage of it, a mirror of a mirror. The Mac does not list the chat's
  iPhone screen to the device that is broadcasting it.

A broadcast is one more way for a screen's pictures to arrive, so every consumer in
[the matrix](#what-works-with-what) reaches it. It is also the one screen that runs Threading
itself, which is why a share can start from it (track E).

#### Slices

| Slice | Where | What | State |
|---|---|---|---|
| **5a** | Mac | Receive a broadcast: the route and its authentication, credit as demand, decoding and turning upright off the main actor, the binding kept on the pairing record, the broadcast as the iPhone tab's second live route after the cable, its words in the tab, the chat's tab opened when needed, a phone never shown its own broadcast. Tested with a synthetic H.264 stream; no phone needed | Shipped 2026-12-05 on the Mac: [live broadcast from the phone](../architecture/physical-iphone-pane.md#live-broadcast-from-the-phone). Nothing sends one until 5c and 5d |
| **5b** | Phone | The paired Macs and the device id moved into the App Group's keychain group, with a migration that copies before it deletes and reads that fall back | Built 2026-12-05: [both items in the App Group's group](../REMOTE_ACCESS.md#pair-an-iphone), and `RemoteSharedPairing` for the extension. Tested against a two-group fake Keychain and once against the simulator's |
| **5c** | Phone | The extension, `ThreadingBroadcast` under `Targets/`: the sample handler, the encoder inside the memory limit, the socket with the pinned certificate, credit, keyframes, orientation and the words it ends with. A new App ID, `codes.threading.mobile.broadcast`, with the App Group; registering it is the owner's step | Built 2026-12-05: [the phone's half](../architecture/physical-iphone-pane.md#the-phones-half), its rules and encoder in `ThreadingBroadcastKit`, tested on a Mac against the Mac's decoding steps, and the handoff 5d writes (`RemoteBroadcastHandoff`). Simulator builds only until the owner registers the App ID; a real phone is 5f |
| **5d** | Phone | **Show This iPhone** in the Workspace, behind a feature the Mac advertises, with the one-time notice and the picker | Built 2026-12-05: [the phone's button](../architecture/physical-iphone-pane.md#the-phones-half) (`MobileBroadcastStart`), listed when the active Mac advertises `phone-broadcast` and the app embeds the extension, from both places the Workspace is presented. Tested without system UI: the gate, the notice once, the handoff before the picker, the picker's configuration. The sheet opening from the Workspace on a real phone is 5f |
| **5e** | Both | Forwarding: the Frames trait, the phone's own H.264 to video viewers and the ring, keyframe requests to the phone coalesced | |
| **5f** | Device | Measured on a real phone: the extension's memory while encoding at full size, the delay and the frame rate over Wi-Fi | |

The product scope said the companion "mirrors nothing outside Threading"
([remote-companion.md](../product/remote-companion.md#scope)). Phase 5 is the deliberate exception
the owner chose on 2026-11-24, and the scope names it since 5d: the phone's own screen, sent to the
person's own Mac only when they choose Show This iPhone.

## Simulators

Shipped, and described in [`simulator-sharing.md`](../architecture/simulator-sharing.md). The
Simulator pane is the first source, the only screen with a finger, and the only one a viewer may
drive, under its own grant.

**Android members are not listed yet.** An emulator and a phone on USB are already members of the
Simulator workspace, and their pictures already pass through the pane's `showFrame`. Listing them
therefore needs their `kind` tokens and their traits, never a new source. Which traits a phone on
USB gets, a finger among them, is decided when it is listed.

## Windows

The third kind. A window is a picture the Mac already draws, so it has no cable, no device service
and no finger: everyone but the person at the Mac only watches it. Two forms, in this order.

**W1. A browser tab of the chat.**

- **Already Threading's own.** The tab sits in the chat's panel, and its pixels already leave the
  Mac as Browser Follow's bounded snapshots, which need no system permission. W1 makes the tab a
  source on the seam, so those pictures reach every consumer instead of one reader.
- **For people who cannot be handed the page, and for clips.** A paired person or an address
  visitor watches a dev server on the Mac's localhost, which they could never open themselves. The
  last 30 seconds of a web bug go to the chat with the console's lines under them (track D).
- **Not for the owner's own phone.** Mirror renders the page on the phone with the phone's WebKit,
  the real viewport and the phone's own touch, and stays the way to see a page there.
- **A screen only while something takes its pictures.** A tab is listed when the person shares it
  or keeps its last 30 seconds, so a chat with forty tabs lists none.
- **Private tabs never become screens**, as they never mirror. A share shows the page and not the
  browser's chrome, and its prompt says that whatever the person is signed in to on that page is
  visible.
- It starts at the rate snapshots give, a few pictures a second. A live rate waits for the spike
  below.

**W2. A window the person picks.** The Mac app under development, an Electron build, a design tool.

- **Picked in macOS's own window picker** (`SCContentSharingPicker`, macOS 14 and later). Threading
  never lists the Mac's windows itself and never asks for a display. On macOS 13 it is not offered.
- **It gets a tab**, **Window**, in the chat's panel. The tab shows the live picture as the iPhone
  tab does and carries the same row and menu. The tab is the screen: closing it ends the capture.
- **Its id is the pick**, a UUID made when the person chooses, never the system's window number.
  Nothing about it is kept across launches.
- **It is personal.** The agent needs the view grant, and every prompt says that everything in
  that window is visible.
- **Where track A earns most on a Mac.** An agent building a Mac app sees the window of the app it
  builds, without Accessibility and without driving anything.

**A decision before W2.** The product's scope sentence says the remote companion "mirrors nothing
outside Threading" ([`remote-companion.md`](../product/remote-companion.md)). One picked window,
view-only, is not remote desktop, but it is outside Threading. Showing it to anyone but the person
and the chat's agent needs the owner to change that sentence. A whole display stays rejected, as
[Mirror](mirror.md) records. So does input into another app's window, which would need
Accessibility and is ambiguous across Spaces and scaling
([`simulator-pane.md`](../architecture/simulator-pane.md)).

**A spike before either runs at a live rate**, on macOS 14 and 15. Apple describes the picker and
the Screen Recording grant as two ways a person consents. Whether a pick alone is enough is not
confirmed here, and neither is whether Threading can capture its own browser tab through
ScreenCaptureKit without that grant. Measure both, and the cost of a frame, before choosing the
capture path.

## In the chat

Consumers that serve the person and the chat's agent rather than other people. They fit the
decided order, the owner's own things first, and none of them needs an address. A phone is where
these started; each is written against the seam, so it reaches every kind of screen
[the matrix](#what-works-with-what) allows. The letters are a track beside the numbered phases.

**A. Show the agent.** The chat's agent sees a screen, so "look at what happens when I tap here"
works on a real phone, or on the Mac app it is building, the way it already works on a Simulator.

- **The Personal trait decides the grant.** A screen made for the work is already the agent's: a
  Simulator through the `simulator_*` tools, the chat's browser tab through the `browser_*` tools.
  Nothing changes there. A personal screen needs a **view grant for one chat**. The person turns
  it on in the tab's menu (**Let the Agent See This Screen**), whose help says the whole screen is
  visible, notifications included. There is no prompt for the agent to raise: the owner chose a
  menu row over a question (2026-12-04), so an agent that needs it says which row the person
  chooses. The grant lasts until the tab closes, switches device or the person turns it off, and
  the tab says **The agent can see this screen** while it stands.
- **One read-only tool for every screen** (working name `screen_view`). It lists the chat's
  screens the agent may see and returns the newest picture of one, downscaled for a model. While
  that screen's ring is on (B), it also returns a window of recent pictures as one sheet with
  their times as text, the way `video_frames` answers for a recording. A look is a consumer that
  attaches, takes its picture and leaves, so nothing is captured between questions and nothing is
  streamed into the conversation.
- A view grant is never an input grant. Driving a physical phone stays the separately reviewed
  authority [`physical-iphone-pane.md`](../architecture/physical-iphone-pane.md) describes, and a
  window has no input at all.

**B. The last 30 seconds.** For the bug that just happened, on any screen: the Mac keeps the last
half minute, and one press puts it in the chat.

- **A ring per screen**, only while the person has turned it on for that tab (**Keep the Last 30
  Seconds**). A broadcast fills it with the phone's own H.264. Every other screen fills it through
  the phase 4 encoder, in a session of the ring's own: a viewer's stream skips pictures by that
  viewer's credit, so it cannot also be the record. The ring holds whole groups of pictures from a
  keyframe, with a keyframe every two seconds while it is on, so a clip can start close to where
  it is cut. Bounded at 30 seconds and 16 MB, dropping the oldest group first. Nothing reaches
  disk until it is sent.
- **Send Last 30 Seconds** writes the ring to an `.mp4` without encoding it again and attaches it
  to the chat, where the agent reads it with `video_frames`.
- **From the phone, while in another app:** a broadcast shows a Live Activity whose button sends
  the clip, so the person pulls down the Lock Screen or taps the Dynamic Island at the moment the
  bug shows, without leaving the app under test.

**C. Narration.** Talk while you show; the words arrive in the chat beside the clip. It is a sound
channel beside a screen's pictures, from the microphone nearest the person.

- **First, a broadcasting phone**, with iOS's own microphone switch in the broadcast picker. Off
  unless the person turns it on there.
- **Later, at the Mac**, for a cabled phone, a Simulator or a window: the Mac's own microphone,
  behind its own permission and usage string.
- The ring keeps the sound beside the pictures, so a sent clip has it. The Mac transcribes it on
  the device, never through a service, into text with times that travels with the clip.

**D. Logs on the same clock.** A screen's log lines under its clip, moving together.

- Every picture carries the Mac's time from the seam step: capture time for pictures the Mac
  takes, and arrival time corrected by the stream's own timestamps for a broadcast.
- **Each kind names its log source** in its Logs trait: Device Logs for a phone or a Simulator,
  the console and network entries the browser tools already keep for a browser tab, and nothing
  yet for a picked window.
- The clip viewer shows the lines from the clip's window under it. Scrubbing moves through the
  lines, and choosing a line moves the clip there. A sent clip carries that window's lines as
  text, so the agent reads both.
- Without a log source set up for that screen, the clip goes alone.

**E. Share from the phone.** The one entry point that starts at the screen instead of at the Mac,
because a broadcasting phone is the one screen that runs Threading. **Share This Screen…** in
Threading Remote starts the broadcast and a share together, and hands the address to iOS's share
sheet.

- Needs phase 5, and phase 6 or 7 for someone to open the address.
- A share is approved on the Mac today. Holding the phone being shared is a strong sign of the
  owner, and Face ID approvals already let the enrolled key approve one use of a secret
  ([`REMOTE_ACCESS.md`](../REMOTE_ACCESS.md#face-id-approvals)). Letting a signature by that key
  approve a share instead of the Mac's prompt is a decision for the owner, below.

A **Workroom demo**, showing a domain expert a screen while they answer, needs nothing more than
phase 6: Workroom people are paired people.

## The pixel path, and why speed decides it

Latency is felt as the gap between the phone changing and the viewer seeing it. In a Workroom that
gap is the conversation: the person asking "what happens when I tap that" is waiting on it.

| Leg | Today's JPEG path | Video path |
|---|---|---|
| Phone to Mac | Live USB video: about 60 fps, frames arrive as they change | Same |
| Mac encode | JPEG at up to 768 KiB, 15 fps cap | H.264 in hardware, a few milliseconds |
| Flow control | Two frames unacknowledged | A byte window (about 256 KiB in flight) |
| Route | Hosted Direct: one ordered channel, about 1.7 MiB/s at 150 ms round trip | Same channel |
| Viewer | Phone: JPEG decode. Browser: nothing exists | Phone: VideoToolbox. Browser: WebCodecs `VideoDecoder` |

Two frames in flight cap the JPEG path at two frames per round trip: about 13 fps at 150 ms, and
fewer at full size, because 300–500 KB pictures exhaust the route's throughput first. H.264 sends a
changed screen in a few kilobytes, so the same route carries 30–60 fps and the delay approaches
half a round trip plus a frame. That is why the guest path starts with video rather than shipping
a browser JPEG viewer that would then be replaced.

- **Encoder.** Shipped in phase 4 as one `VTCompressionSession` per viewer and size, with
  real-time low-latency rate control, no B-frames, and a keyframe on join and on demand. It is fed
  from the viewer's newest frame, never a queue, and exists only while that viewer watches. Four
  viewers per device keep that bounded; a larger audience would share one encoder per share, with
  a keyframe for each viewer who joins.
- **Frames.** Shipped as two tags: an `h264Key` frame carries the parameter sets with its picture,
  and `h264Delta` carries the rest, so a new size is simply a keyframe with new parameter sets and
  needs no geometry frame. JPEG stays tag 1. The phone asks for video in the socket's `codecs`
  query item rather than through `RemoteRESTFeature`, so each socket settles it for itself and
  older builds on either side meet on JPEG.
- **Credit.** Shipped as a byte window (256 KiB) beside a frame bound (six). The Mirror draft (§5.4)
  drops encoded frames until a keyframe when credit runs out, because its frames arrive encoded.
  Here a picture is encoded only once it is certain to be sent, so nothing encoded is ever dropped
  or replaced and the phone's reference chain is exactly what it received.
- **Head-of-line blocking.** Hosted Direct is one ordered, reliable channel, so a lost packet
  stalls the stream for one round trip. Measure first. If it shows, add a second, unordered data
  channel with no retransmits for video only. A WebRTC media track would need the codec factories
  that `WebRTCPeerTransport` creates as nil today, and is the larger step.
- **Each viewer is its own peer connection**, so the Mac uploads one stream per viewer: about
  25 Mbps for ten at 2.5 Mbps. That is fine for ten. A larger audience would send one stream to
  Cloudflare's SFU and let it fan out; TURN is free alongside the SFU, but the SFU bills every
  viewer's bytes, where a direct connection costs nothing.

**Workrooms take the fast route, not the portal.** The participant portal polls every four seconds
through a third-party tunnel and answers one request per connection; the
[tunnel decision](../decisions/workroom-participant-tunnel.md) admits only participant pages there.
A live screen for Workroom people therefore goes over Hosted Direct, through the membership their
app already holds. Browser-only people come later, through the same browser client the address
uses, never through the tunnel.

## Scaling contract

| Quantity | Expected | Stress | Rule |
|---|---|---|---|
| Listed screens per chat | 1–2 | 8: the workspace's four, the chat's iPhone and three windows | The list's bound rises from five; a window is listed only while it has its own tab or a consumer |
| Windows | 0 | 3 per chat | Refused past the bound; a browser tab is a screen only while shared or kept |
| Live shares | 1 | 4 per Mac | Refused past the bound |
| Viewers | 1–2 | 10 per share; the per-Mac bound rises from Simulator sharing's 8 to match | `tooManyViewers` |
| Pending Ask-to-watch requests | 0–1 | 10 per share | Older requests expire after two minutes; past the bound, refused |
| Encoders | 1 per share and size | 2 sizes per share, and one for a screen's ring | Created on first viewer, released on last |
| Frames | about 0 while still, up to 60/s while moving | A 60 fps source | Newest only; byte credit; drop to keyframe |
| Bitrate | 1.5–3 Mbps | Full size over LAN, about 6 Mbps | Set per route at join |
| Clip ring (track B) | 1 per screen, off | 30 s at 6 Mbps; 4 rings per Mac | 30 s and 16 MB each, oldest group dropped first; memory only until sent |
| Agent pictures (track A) | A few per turn | An agent asking in a loop | Only on request, downscaled, one sheet per call |
| Transcript (track C) | Seconds per clip | 30 s of speech | Bounded by the clip; on the device |

Encoding, packetizing and JSON run on workers. The main actor hands on an image reference and
changes small state, as the Simulator stream already does.

## Phases

Every step adds one thing to the system: a kind of screen, a consumer, an audience, or the seam
itself. Each is useful on its own, and the public pieces come last. The numbers and letters are
names, kept so earlier references hold; the table is in the proposed order.

| Step | Adds | What | Needs | State |
|---|---|---|---|---|
| 1 | Screen | Live USB video in the iPhone pane | | Shipped |
| 2 | Entry | The header's iPhone button: Ready when a trusted phone is plugged in, Showing while it is on screen | 1 | Shipped |
| 3 | Consumer | The cabled iPhone as a share source, to the owner's own iPhone, watch-only, as stills | | Shipped: [Simulator sharing](../architecture/simulator-sharing.md#physical-iphones) and [the iPhone pane](../architecture/physical-iphone-pane.md#watched-from-a-paired-iphone) |
| 4 | Stream | H.264 on the share route: VideoToolbox encoder, byte credit and keyframe rules, with stills kept for older phones | | Shipped: [Simulator sharing](../architecture/simulator-sharing.md#rules). Not yet measured on a real phone over Hosted Direct |
| **S** | Seam | [The package](#the-package): the core extracted into `ThreadingScreenKit` under its new names, with the traits, a time on every picture, a role for every consumer, the tab's row and the contract suite. No change in behaviour | | Shipped 2026-11-24: the package, the names, the Input trait, a time on every picture and the contract. Roles and the tab's row moved to B |
| **A** | Consumer | [Show the agent](#in-the-chat), on a cabled iPhone first | S | Shipped 2026-12-04 on the Mac: [shown to the chat's agent](../architecture/simulator-sharing.md#shown-to-the-chats-agent), for every Simulator, Android device and the cabled iPhone, with the Personal trait and the `look` role. The grant is a menu row, not a prompt |
| **B** | Consumer | [The last 30 seconds](#in-the-chat), on a Simulator and a cabled iPhone first, with consumer roles and the tab's row | S | Shipped 2026-11-26 on the Mac: [the last 30 seconds](../architecture/simulator-sharing.md#the-last-30-seconds). The Live Activity button waits for phase 5 |
| 5 | Screen | [The phone shares itself, without the cable](#without-the-cable): a ReplayKit broadcast extension in Threading Remote, started from a chat's Workspace, arriving as that chat's iPhone over the LAN, its own H.264 forwarded | S | Designed 2026-12-05 as [slices 5a to 5f](#slices); 5a, the Mac's half, shipped 2026-12-05, and 5b to 5d, the phone's, were built the same day |
| **C** | Sound | [Narration](#in-the-chat), from the broadcast's microphone | 5, B | |
| **D** | Logs | [Logs on the same clock](#in-the-chat) | B | |
| 6 | Audience | Paired people, in the Threading app: the `screen` scope and record, the sheet, the SHARING badge, Watching now, the per-person trust setting and Ask to watch for the rest. Their app already reaches the Mac and already shows a screen, so this needs neither a public address nor a browser viewer | S | |
| **E** | Entry | [Share from the phone](#in-the-chat) | 5, and 6 or 7 | |
| **W1** | Screen | [A browser tab](#windows) | S, and B or 6 to have a consumer | |
| 7 | Audience | Anyone at my address: the random `device.here` address, Ask to watch and Open while sharing, and the browser viewer (WebCodecs to a canvas) in the hosted client | 6 | |
| **W2** | Screen | [A picked Mac window](#windows) | S, its spike and the owner's decision | |
| 8 | Audience | Chosen names and own domains, for subscribers | 7, and the subscription itself | |
| 9 | Audience | Paired people in a browser, through the address client bound to their person | 7 | |

Before phase 7 ships, measure the end-to-end delay over Hosted Direct, and the share of viewers
that need TURN. The phone-to-Mac leg is not measured yet.

## Decided by the owner

2026-11-19:

- A share admits up to ten viewers, each listed and revocable. It is not one person per link, as
  chat links are.
- A share lasts 30 minutes unless the person chooses otherwise at start.

2026-11-20:

- Admission modes: Ask to watch and Open while sharing, plus paired people who may watch without
  asking.
- The owner's own iPhone comes first, then paired people, then the public address.
- Chosen names and own domains are for paying users. Others get a random address.
- The share domain is `device.here`, bought when the app goes public; until then an interim
  hostname on a domain the project already owns. Recorded as the choice for now, open to change
  before launch.

2026-11-24:

- No AirPlay receiver. The phone sends its own screen through a broadcast extension in Threading
  Remote, planned as phase 5, ahead of paired people.
- What a phone in the chat makes possible is planned as a track of its own: show the agent, the
  last 30 seconds, narration, logs on the same clock and share from the phone.
- Sharing is one system for devices, simulators and windows, built so that kinds and consumers
  can keep being added: one seam, one wire, and the track written for every kind of screen.
- The core is packaged: `ThreadingScreenKit`, a package of its own, extracted in step S, with
  Threading as its first host.

2026-12-04:

- The chat's agent sees a personal screen only from a menu row the person chooses, **Let the Agent
  See This Screen**. The agent raises no prompt for it, as with Mirror's fluid offers.

Still open:

- Whether a broadcast from a phone this Mac has never seen through Xcode gets a screen of its own,
  with an id form of its own. The first slices refuse it and ask for the cable once.
- One address per person (the stage) or per device.
- The free tier's monthly allowance of relayed traffic.
- Whether a paired person without the trust setting is offered the share at all, or only sees it
  once they ask.
- Whether a Face ID approval on the phone being shared may stand in for the Mac's prompt when a
  share starts from the phone (track E).
- Whether a picked Mac window may be shown to anyone beyond the person and the chat's agent, which
  changes the product's scope sentence (W2).
- Whether the system gets a host of its own, a companion or a product under another name, and
  with it where the door, the capture and the phone half live
  ([decision record](../decisions/screen-companion.md)).

## Tests

- Seam: the kit's tests run under `swift test`, with no AppKit and no app import in the kit.
  Every source passes one contract suite (hidden capture kept for a consumer, the first picture at
  once, the last consumer releasing the device, a closed tab ending every consumer, input refused
  where the trait says none). The tab's row follows the roles attached. Each id form parses to
  exactly one kind and converts to and from the app's own ids without loss, and the wire's tokens
  are unchanged by the move. A phone that does not name a kind is not listed it.
- Kit: the `screen` scope and share record round trips, the admission mode, the new frame
  tags, byte-credit arithmetic against the 2 MiB backlog, and older peers decoding the workspace
  without the field.
- Core: the share center refuses a screen guest every route but its own socket, refuses one input
  message, and ends on expiry, tab close, the screen going away and revocation. It admits a paired
  person directly only while their binding stands and they are trusted. It holds an Ask-to-watch
  viewer until the native approval, never admits one from an agent, and expires stale requests.
- Encoder: keyframe on join and on request, drop-to-keyframe under exhausted credit, and no
  replaced delta frames.
- Pane: a viewer keeps a hidden pane capturing; the last viewer leaving releases it; the badge
  follows the share.
- Track A: no picture of a personal screen without the chat's grant, none needed on a screen made
  for the work, a grant from an agent refused, revocation ending access at once, and no input path
  reachable from the view tool. Track B: the ring's time and byte bounds on every kind, a clip
  starting at a keyframe, an `.mp4` written without encoding, and nothing on disk before Send.
  Track D: a log line and a picture at the same Mac time land together in the viewer, for Device
  Logs and for the browser's console.
- Broadcast: the extension's frames decode on the Mac; a phone that is cabled and broadcasting is
  one screen and the cable wins; forwarded frames drop to a keyframe under exhausted credit and ask
  the phone for one; a revoked pairing ends the broadcast; the extension stays inside its memory
  limit while encoding at full size.
- Windows: a private tab is never listed; a tab is listed only while shared or kept; a picked
  window's capture ends with its tab; no window takes input from a viewer; and a window is not
  listed to a phone that would call it a Simulator.
- Service: a name is refused when reserved or already used, never reassigned after a lapse, and
  resolves only to the account's linked Macs. An own domain is served only after its TXT proof.
  The share domain and address shape come from one setting: the interim path form and the
  `device.here` subdomain form resolve to the same address, and no client hard-codes either.
- Viewer page: every page shows Shared with Threading, the sharer's name and Report.
- Browser: decoder framing and reconnect tests in `web/*.test.mjs`, plus one real-browser proof
  through `scripts/browser-native-proof.mjs`.
