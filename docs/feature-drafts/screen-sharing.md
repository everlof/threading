# Screen sharing

**Status:** Draft, in active design (2026-11-19). The first slice, live USB video in the physical
iPhone pane, shipped the same day; see
[`../architecture/physical-iphone-pane.md`](../architecture/physical-iphone-pane.md#live-video-over-usb).
This draft builds on [Simulator sharing](../architecture/simulator-sharing.md), which is itself
still uncommitted work in this checkout. Commit that first: everything below extends its wire,
core and socket rather than adding a second path.

## The user contract

The person at the Mac starts **Share Screen…** from a device pane: a physical iPhone or a
Simulator. The sheet asks who may watch, and the answer is part of the share:

| Audience | Who can open it | Where it opens |
|---|---|---|
| **Anyone with the link** | Whoever the person sends the link to | Any browser, or the Threading iPhone app |
| **People in a Workroom** | Only the people of the chosen room | Their Threading app first; their browser later |
| My own devices | Already today, without a share | The paired iPhone's Workspace |

**The entry point is the header's iPhone button**, built ahead of sharing (see
[`physical-iphone-pane.md`](../architecture/physical-iphone-pane.md#the-headers-iphone-button)).
It appears when a trusted phone is plugged in. One press shows it live, and while it is on screen
the button's menu holds the screen's actions. Sharing adds **Share Screen…** to that menu, and a
fourth state in which the button itself shows **SHARING** and the number watching. Its menu then
offers **Copy Link**, **Watching now** with a revoke for each viewer, and **Stop Sharing**. The
person always sees, in the one place they started it, that they are sharing.

A share is view-only. It has a lifetime chosen at start: 30 minutes by default, 2 hours, or until
stopped, and never more than 24 hours. It ends early when the pane closes, the device changes, the session
ends or the person presses **Stop Sharing**. While it is live, the pane and its presenter window
carry a **SHARING** badge beside REC, and the session's Sharing pane lists who is watching now.

Nothing is reachable until the person approves the sheet on the Mac. The approval names the
device, the audience, the lifetime and, for a physical phone, that everything on its screen is
shared, notifications included. Agents cannot start, widen or extend a share. The approval goes
through the native confirmation prompt, like a Workroom opening, because an agent can click a web
page.

## Why a share is its own record

A guest today reaches one chat, one terminal or one Workroom person (`RemoteScope`), and
`canViewSimulators` is owner-only. A screen is a fourth thing to reach, and it must not ride on a
chat share. A chat guest has never seen the screen, and sending someone the screen must not hand
them the conversation.

- **Scope.** `RemoteScope.deviceScreen(ScreenShareID)` covers no session, terminal or Workroom.
  It reaches only `/api/me`, with an empty catalogue that advertises `screenShare`, and the screen
  socket for its own share. Every other route already refuses a guest.
- **Record.** `RemoteGuestShareRecord.TargetKind.deviceScreen` holds the device, its session,
  the audience, the lifetime and the frame budget, and lives in the same Keychain store. Revocation
  reuses `revoke(_:)`, which already closes connections by share ID.
- **Audience at redemption.** A link share admits up to ten viewers. Each viewer's device is
  bound on first use, as a chat member's is, and each appears by name in **Watching now** with its
  own revoke. A Workroom share has no open link. It is offered to the room's people through their
  existing `workroomPerson` memberships, and redemption checks that the person is still in the
  room and the room is still open.
- **View only.** A screen guest never drives. A Simulator shares the Mac's network, so a guest's
  touch could reach the Mac's localhost. A physical phone's touch is a person's phone. A future
  control grant needs its own reviewed authority surface; widening this one is not a substitute.

## The source

`RealDevicePaneViewController` becomes a `SimulatorShareSource` beside the Simulator pane, and the
share core is renamed for what it shares: devices, not only Simulators. The physical phone's wire
ID is `iphone:<hardware UDID>`, parsed by a typed device ID that accepts the existing Simulator
forms too. A viewer is a term in the pane's `wantsPreview`, beside the pane, the presenter and a
recording. A hidden pane keeps capturing while someone watches, and lets the device go when the
last viewer leaves. Every picture already passes through `presentCapturedFrame`, so the pane, its
presenter, a recording and the viewers never disagree about what the device shows.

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

- **Encoder.** One `VTCompressionSession` per share and size, with real-time low-latency rate
  control, no B-frames, and a keyframe on join and on demand. It is fed from the share's newest
  frame, never a queue. It is created only while someone watches.
- **Frames.** The reserved tags `RemoteSimulatorFrameTag` left room for: parameter sets, key,
  delta, geometry. JPEG stays tag 1 for owner phones that predate video, negotiated through
  `RemoteRESTFeature`.
- **Credit.** A byte window instead of a frame count. When credit runs out, the Mac drops frames
  until it can send a keyframe, and never replaces a delta in a queue, because a dropped P-frame
  corrupts the picture until the next keyframe. These are the Mirror draft's rules (§5.4).
- **Head-of-line blocking.** Hosted Direct is one ordered, reliable channel, so a lost packet
  stalls the stream for one round trip. Measure first. If it shows, add a second, unordered data
  channel with no retransmits for video only. A WebRTC media track would need the codec factories
  that `WebRTCPeerTransport` creates as nil today, and is the larger step.

**Workrooms take the fast route, not the portal.** The participant portal polls every four seconds
through a third-party tunnel and answers one request per connection; the
[tunnel decision](../decisions/workroom-participant-tunnel.md) admits only participant pages there.
A live screen for Workroom people therefore goes over Hosted Direct, through the membership their
app already holds. Browser-only Workroom people come later, through the same browser guest client
the link audience uses, never through the tunnel.

## Scaling contract

| Quantity | Expected | Stress | Rule |
|---|---|---|---|
| Live shares | 1 | 4 per Mac | Refused past the bound |
| Viewers | 1–2 | 10 per share; the per-Mac bound rises from Simulator sharing's 8 to match | `tooManyViewers` |
| Encoders | 1 per share and size | 2 sizes per share | Created on first viewer, released on last |
| Frames | about 0 while still, up to 60/s while moving | A 60 fps source | Newest only; byte credit; drop to keyframe |
| Bitrate | 1.5–3 Mbps | Full size over LAN, about 6 Mbps | Set per route at join |

Encoding, packetizing and JSON run on workers. The main actor hands on an image reference and
changes small state, as the Simulator stream already does.

## Phases

1. **Live USB video in the pane.** Shipped.
1b. **The header's iPhone button.** Shipped: Ready when a trusted phone is plugged in, Showing
   while it is on screen.
2. **The physical phone as a share source**, to the owner's own iPhone, reusing today's JPEG stage.
   Proves the source, the viewer demand term and the device-ID generalisation with no new
   authority.
3. **Video on the share route.** VideoToolbox encoder, byte credit and keyframe rules. The owner's
   iPhone decodes it, and the JPEG path stays for older phones.
4. **Anyone with the link.** The `deviceScreen` scope and record, the sheet with its audience and
   lifetime, the SHARING badge, Watching now, and the browser viewer (WebCodecs to a canvas) in the
   hosted guest client.
5. **People in a Workroom**, in the Threading app.
6. **Workroom people in a browser**, through the link-audience client bound to their person.

Before phase 4 ships, measure the end-to-end delay over Hosted Direct. The phone-to-Mac leg is
not measured yet.

## Decided by the owner (2026-11-19)

- A link admits up to ten viewers, each listed and revocable. It is not one person per link, as
  chat links are.
- A share lasts 30 minutes unless the person chooses otherwise at start.
- Still open: whether phase 2, showing the screen in the owner's own paired iPhone Workspace,
  comes first or the link audience does.

## Tests

- Kit: the `deviceScreen` scope and share record round trips, the new frame tags, byte-credit
  arithmetic against the 2 MiB backlog, and older peers decoding the workspace without the field.
- Core: the share center refuses a screen guest every route but its own socket, refuses one input
  message, ends on expiry, pane close, device change and revocation, and admits a Workroom viewer
  only while the person is in an open room.
- Encoder: keyframe on join and on request, drop-to-keyframe under exhausted credit, and no
  replaced delta frames.
- Pane: a viewer keeps a hidden pane capturing; the last viewer leaving releases it; the badge
  follows the share.
- Browser: decoder framing and reconnect tests in `web/*.test.mjs`, plus one real-browser proof
  through `scripts/browser-native-proof.mjs`.
