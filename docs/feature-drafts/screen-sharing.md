# Screen sharing

**Status:** Draft, in active design (2026-11-20). The first slices are shipped: live USB video in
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

## The user contract

The person at the Mac starts **Share Screen…** from a device pane: a physical iPhone or a
Simulator. The sheet asks who may watch, and the answer is part of the share:

| Audience | Who can open it | Where it opens | How they get in |
|---|---|---|---|
| **My own devices** | The owner's paired iPhones | The paired iPhone's Workspace | Already today, without a share |
| **Paired people** | People who accepted **Invite to App…** and signed in, Workroom people among them | Their Threading app | Trusted people directly; others ask |
| **Anyone at my address** | Whoever opens the address | Any browser, or the Threading app | **Ask to watch** (default) or **Open while sharing** |

**The entry point is the header's iPhone button.** It appears when a trusted phone is plugged in.
One press shows the phone live, and while it is on screen the button's menu holds the screen's
actions. Sharing adds **Share Screen…** to that menu, and a fourth state in which the button
itself shows **SHARING** and the number watching. Its menu then offers **Copy Address**, **Watching
now** with a revoke for each viewer, and **Stop Sharing**. The person always sees, in the one place
they started it, that they are sharing.

A share is view-only. It has a lifetime chosen at start: 30 minutes by default, 2 hours, or until
stopped, and never more than 24 hours. It ends early when the pane closes, the device changes, the
session ends or the person presses **Stop Sharing**. While it is live, the pane and its presenter
window carry a **SHARING** badge beside REC, and the session's Sharing pane lists who is watching
now.

Nothing is reachable until the person approves the sheet on the Mac. The approval names the
device, the audience, the lifetime and, for a physical phone, that everything on its screen is
shared, notifications included. Agents cannot start, widen or extend a share, and cannot admit a
viewer. Approvals go through the native confirmation prompt, like a Workroom opening, because an
agent can click a web page.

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
  the person is sharing now: the iPhone, a Simulator, later a Mirror page. When two things are live
  it lists both. Device-specific names become unnecessary, and every future kind of share gets an
  address without new naming. Paired people see the same list in their app. Admission applies to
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

- **Scope.** `RemoteScope.deviceScreen(ScreenShareID)` covers no session, terminal or Workroom.
  It reaches only `/api/me`, with an empty catalogue that advertises `screenShare`, and the screen
  socket for its own share. Every other route already refuses a guest.
- **Record.** `RemoteGuestShareRecord.TargetKind.deviceScreen` holds the device, its session,
  the audience, the admission mode, the lifetime and the frame budget, and lives in the same
  Keychain store. Revocation reuses `revoke(_:)`, which already closes connections by share ID.
- **Audience at redemption.** A share admits up to ten viewers. An address viewer's device is
  bound on first use, as a chat member's is, and each appears by name in **Watching now** with its
  own revoke. A paired person is admitted through their existing account-bound membership; the
  check is that the binding still stands and, without a prompt, that the person is trusted.
- **View only.** A screen guest never drives. A Simulator shares the Mac's network, so a guest's
  touch could reach the Mac's localhost. A physical phone's touch is a person's phone. A future
  control grant needs its own reviewed authority surface; widening this one is not a substitute.

## The source

Shipped in phase 3. `RealDevicePaneViewController` is a `SimulatorShareSource` beside the
Simulator pane, keyed by `SharedDeviceID`, whose iPhone form on the wire is
`iphone:<hardware UDID>`. A viewer is a term in the pane's `wantsPreview`, beside the pane, the
presenter and a recording. A hidden pane keeps capturing while someone watches, and lets the device
go when the last viewer leaves. Every picture passes through `showFrame`, so the pane, its
presenter, a recording and the viewers never disagree about what the device shows. The share
core's types still say Simulator; renaming them for what they share is left until a guest share
needs to touch them anyway.

## Without the cable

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
- **On the Mac it is the chat's iPhone.** The broadcast arrives as a source beside the cable's. The
  iPhone tab shows **Live over Wi-Fi**, and the presenter, recording, camera and share route work
  unchanged, because every picture still passes through `showFrame`. A phone that is both cabled
  and broadcasting is one device, and the cable wins: native size at 60 fps, with nothing encoded
  on the phone.
- **The phone encodes once.** The extension encodes H.264 with VideoToolbox and sends the
  `h264Key`/`h264Delta` frames phase 4 defined. Its memory limit (about 50 MB) leaves room for
  the encoder and its pool and little else, so it holds no copies of pictures. The Mac decodes for
  its pane and forwards the phone's own frames to video viewers without encoding them again. Those
  forwarded frames follow the Mirror draft's rules: when a viewer's credit runs out, the Mac drops
  that viewer's frames until a keyframe, asks the phone for one, and never replaces a delta. A
  viewer that only draws stills gets them from the decoded picture.
- **Over the LAN first.** The extension reaches the Mac's local listener, the route a paired phone
  at home already uses. Hosted Direct from inside the extension waits for a measurement of the
  WebRTC stack's memory against the extension's limit. The app cannot relay for the extension,
  since iOS suspends it while the person is in another app.
- **No credential of its own.** The extension reads the app's pairing through the shared App Group
  keychain group, so the Mac's existing revocation ends a broadcast too.
- **Everything on the phone's screen is sent**, notifications included. The phone says so once,
  before the picker first opens, and the Mac's tab says **Broadcasting from** and the phone's name.
- **Watch-only.** ReplayKit carries no input, so a broadcasting phone cannot be driven from the Mac
  or from another phone.

**What a broadcast opens.** Not yet planned, recorded so they are not lost:

- **Show the agent.** With a grant for one chat, the agent sees the broadcast's frames as it sees a
  Simulator screenshot, so "look at what happens when I tap here" works on a real phone without a
  cable. The grant says that notifications are included. A view grant is never an input grant.
- **The last 30 seconds.** A bounded ring of the phone's own H.264 on the Mac (about 10 MB at
  2.5 Mbps), and **Send Last 30 Seconds**, which attaches the clip to the chat for the bug that
  just happened. The ring needs a keyframe at least every few seconds while it is on, so a clip
  can start near where it is cut.
- **Narration.** ReplayKit also delivers the microphone. Spoken notes could be transcribed into the
  chat beside the clip, with their times.
- **Logs on the same clock.** Device Logs lines under the clip, scrubbing together.
- **Share from the phone.** **Share This Screen…** on the phone starts the broadcast and a share
  at the address (phase 7) together, and hands the address to the share sheet.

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
| Live shares | 1 | 4 per Mac | Refused past the bound |
| Viewers | 1–2 | 10 per share; the per-Mac bound rises from Simulator sharing's 8 to match | `tooManyViewers` |
| Pending Ask-to-watch requests | 0–1 | 10 per share | Older requests expire after two minutes; past the bound, refused |
| Encoders | 1 per share and size | 2 sizes per share | Created on first viewer, released on last |
| Frames | about 0 while still, up to 60/s while moving | A 60 fps source | Newest only; byte credit; drop to keyframe |
| Bitrate | 1.5–3 Mbps | Full size over LAN, about 6 Mbps | Set per route at join |

Encoding, packetizing and JSON run on workers. The main actor hands on an image reference and
changes small state, as the Simulator stream already does.

## Phases

Each phase is useful on its own, and the public pieces come last.

1. **Live USB video in the pane.** Shipped.
2. **The header's iPhone button.** Shipped: Ready when a trusted phone is plugged in, Showing
   while it is on screen.
3. **The physical phone as a share source**, to the owner's own iPhone, reusing today's JPEG stage.
   Shipped, watch-only: [Simulator sharing](../architecture/simulator-sharing.md#physical-iphones)
   and [the iPhone pane](../architecture/physical-iphone-pane.md#watched-from-a-paired-iphone).
4. **Video on the share route.** VideoToolbox encoder, byte credit and keyframe rules. The owner's
   iPhone decodes it, and the JPEG path stays for older phones. Shipped:
   [Simulator sharing](../architecture/simulator-sharing.md#rules). Not yet measured on a real
   phone over Hosted Direct.
5. **The phone shares itself, without the cable.** A ReplayKit broadcast extension in Threading
   Remote, started from a chat's Workspace on the phone, arrives on the Mac as that chat's iPhone
   over the LAN. The phone's own H.264 is forwarded to viewers. See
   [Without the cable](#without-the-cable).
6. **Paired people, in the Threading app.** The `deviceScreen` scope and record, the sheet, the
   SHARING badge, Watching now, the per-person trust setting and Ask to watch for the rest. Their
   app already reaches the Mac and already shows a device picture, so this needs neither a public
   address nor a browser viewer.
7. **Anyone at my address.** The random `device.here` address, Ask to watch and Open while
   sharing, and the browser viewer (WebCodecs to a canvas) in the hosted client.
8. **Chosen names and own domains**, for subscribers, with the subscription itself.
9. **Paired people in a browser**, through the address client bound to their person.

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

Still open:

- One address per person (the stage) or per device.
- The free tier's monthly allowance of relayed traffic.
- Whether a paired person without the trust setting is offered the share at all, or only sees it
  once they ask.

## Tests

- Kit: the `deviceScreen` scope and share record round trips, the admission mode, the new frame
  tags, byte-credit arithmetic against the 2 MiB backlog, and older peers decoding the workspace
  without the field.
- Core: the share center refuses a screen guest every route but its own socket, refuses one input
  message, and ends on expiry, pane close, device change and revocation. It admits a paired person
  directly only while their binding stands and they are trusted. It holds an Ask-to-watch viewer
  until the native approval, never admits one from an agent, and expires stale requests.
- Encoder: keyframe on join and on request, drop-to-keyframe under exhausted credit, and no
  replaced delta frames.
- Pane: a viewer keeps a hidden pane capturing; the last viewer leaving releases it; the badge
  follows the share.
- Broadcast: the extension's frames decode on the Mac; a phone that is cabled and broadcasting is
  one device and the cable wins; forwarded frames drop to a keyframe under exhausted credit and ask
  the phone for one; a revoked pairing ends the broadcast; the extension stays inside its memory
  limit while encoding at full size.
- Service: a name is refused when reserved or already used, never reassigned after a lapse, and
  resolves only to the account's linked Macs. An own domain is served only after its TXT proof.
  The share domain and address shape come from one setting: the interim path form and the
  `device.here` subdomain form resolve to the same address, and no client hard-codes either.
- Viewer page: every page shows Shared with Threading, the sharer's name and Report.
- Browser: decoder framing and reconnect tests in `web/*.test.mjs`, plus one real-browser proof
  through `scripts/browser-native-proof.mjs`.
