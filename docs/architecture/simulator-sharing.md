# Simulator sharing

A session's iOS Simulator, seen from somewhere other than the Mac — and driven from there when the
Mac allows it. The capability is isolated: it knows the devices, who may watch, who may touch, and
the pictures in between, and nothing about the places that show a shared device. The paired
iPhone's session **Workspace** is the first such place. A Linked Workroom person and Mirror's
full-screen stage are the next ones; both reuse the same core, wire and phone stage.

Part of the [CLAUDE.md](../../CLAUDE.md) index. Read [`simulator-pane.md`](simulator-pane.md) for
the pane this builds on (stream, consent, orientation, leases), and
[`REMOTE_ACCESS.md`](../REMOTE_ACCESS.md) for the door it travels through. The ideas this started
from are in [`../feature-drafts/mirror.md`](../feature-drafts/mirror.md) §5.4 (the pixel path).

## The two modes

| | View (`RemoteSimulatorAccess.view`) | Control (`.control`) |
|---|---|---|
| Sees the device live | Yes | Yes |
| Taps, drags, long presses (and the device's own keyboard through them) | Refused on the Mac, every message | Yes, one finger at a time |
| Hardware buttons | No | No (not yet) |

**An owner's phone always watches.** Decided by the owner on 2026-11-14: a paired owner device
(`RemoteAuthorization.canViewSimulators`, owner and all-sessions scope, view-only or interactive)
sees every simulator in a chat it can see, as it follows the chat's browser tabs. Nothing is
started on the Mac first.

**Driving is the share.** A phone may touch a device only when all three hold, checked on the Mac
for every message (`ScreenShareCenter`, with `ScreenSharingHost` answering the first two):

1. the person at the Mac allowed it for that exact device — **Allow Control from iPhone** in the
   device's menus, or the command palette (`SimulatorPhoneControlGrants`, durable per UDID,
   bounded at 64, kept across launches because Threading relaunches on every install);
2. the Mac's own control consent for that device has been given
   (`SimulatorInputConsentController`). Allowing iPhone control asks for it there, where the person
   is — an explicit choice like the Control button, so it may ask again after a denial;
3. the phone's credential is interactive (`canDriveSimulators`). A device paired view-only never
   drives.

The phone can never raise its mode; it renders what the Mac says and the Mac refuses the rest.
Taking control back lifts a finger that is down and sends every watching phone its new mode.

## Seams

| Piece | Where | Owns |
|---|---|---|
| Wire | `Packages/ThreadingRemoteKit/…/RemoteSimulatorShare.swift` | Modes, states, reasons, refusals, the binary frame, the client messages, the close code, every bound |
| Kit | `Packages/ThreadingScreenKit/…/ScreenShareCenter.swift` | Viewers, access per message, the touch watchdog, state fan-out |
| Kit | `ScreenShareFrameEncoder.swift`, `ScreenShareVideoEncoder.swift`, `ScreenShareViewerStream.swift` | Scaling, change detection, JPEG stills, H.264 video, the in-flight window |
| Kit | `SharedScreenSource.swift`, `SharedScreenID.swift` | The seam: a source, a consumer and its role, the consumers a source keeps and their summary, a resolver, a screen's traits, its id and its wire form, an owner |
| Kit | `ScreenClipKeeper.swift`, `ScreenClipRecorder.swift`, `ScreenClip.swift`, `ScreenClipWriter.swift` | The last 30 seconds: the ring consumer, its encoder and queue, the bounded ring, the movie written without encoding |
| Kit | `ScreenLook.swift` | An agent's look: the consumer that takes one picture and leaves, how old a picture it accepts, the JPEG a model reads |
| Host | `Core/ScreenSharing/ScreenSharingHost.swift` | Threading's half: the one center, a chat's screens while the door may show it, the phone control grant and the Mac's consent, the door's protocol |
| Host | `SimulatorPhoneControlGrants.swift`, `SharedScreenID+Threading.swift` | Which devices phones may drive; Threading's ids as the kit holds them, and the check of what a phone addresses |
| Host | `ScreenClipKeeping.swift` | Which tabs keep their last 30 seconds, the bound of four, and sending a clip to the chat |
| Host | `AgentScreenView.swift`, `AgentScreenViewing.swift` | Which screens the chat's agent may see and the tab's permission for a personal one; `screen_view`'s choice of screen, its look and its sheet, and every sentence it answers with |
| Tab | `ScreenClipKeepingTab.swift`, `AgentScreenViewTab+Menu.swift` | The menu rows and their behaviour, and the words every screen's status line uses, written once for every kind |
| Source | `SimulatorPaneViewController` (`// MARK: - Simulator sharing`) | Frames, status, input through the pane's own path, the one finger |
| Source | `RealDevicePaneViewController` (`// MARK: - Sharing`) | A cabled physical iPhone's frames and status; never input |
| Resolver | `DisplayPaneController.sharedScreens(for:)`, `MainWindowController+ScreenSharing.swift` | A chat's screens: its Simulator workspace, then its iPhone tab, one list for the door and the agent |
| Door | `RemoteAccessServer` (`authenticateSimulatorViewer`, `handleSimulatorMessage`) | Upgrade, authentication, forwarding — nothing else |
| Phone | `MobileSimulatorConnection.swift`, `MobileSimulatorVideoDecoder.swift`, `MobileSimulatorStage*.swift`, `MobileSimulatorTouchClassifier.swift` | Socket, video decoding, stage, touches |
| Phone | `SessionWorkspaceView` (`.simulator` row) | The first place that shows a shared device |

**The core is a package.** `ThreadingScreenKit` cannot name a pane, a chat, a window or
Threading's settings, because the compiler cannot see them, and `check_module_boundaries.py` keeps
AppKit out of it too. It keys screens by `SharedScreenID` and owners by an opaque `ScreenOwnerID`,
and asks its host two things: an owner's screens (`SharedScreenResolving`) and whether viewers may
drive a screen at all. `ScreenSharingHost` answers both for Threading. A chat the door may not
show offers no screens, so it lists none and serves none; control is the phone control grant and
the Mac's consent; and a grant given or taken back reaches the center as `viewerControlChanged`.
Its tests run under `swift test`, outside the hosted app, from `scripts/test-packages.sh`.

Core never reaches a pane: the window installs a `SessionScreensResolving` on the host, and the
Mac's consent decision is handed in at that install (`check_dependency_boundaries.py` refuses Core
naming a UI controller). The server reaches the host only through
`RemoteAccessServerServices.screenSharing` (`RemoteScreenSharing`), never a singleton. That
protocol lives beside the host rather than in `Application/`, which imports nothing but Foundation
and the wire.

**A screen says what it is.** Each source gives its `SharedScreenTraits`: today whether it takes
input at all, one finger or none. The center reads that instead of asking what kind of screen it
is, and a viewer keeps the traits its screen had when it attached; a source that changes them ends
its viewers, as switching devices does.

## Rules

**A phone is a viewer of the pane's stream, never an owner of the device.** It is a term in the
pane's `wantsFrames`, beside the pane, its presenter window and a recording, so a hidden pane keeps
capturing while a phone watches and gives its helper back (the fifteen-second grace) when the last
phone leaves. A restored pane that was never shown adopts its device when a phone opens it, as
showing it would. Public `simctl` transactions pause every phone (`deviceBusy`) and resume them.

**Every picture goes through `showFrame`.** Live frames, the one-a-second fallback and a captured
screenshot all reach the pane, its presenter and the phones from one place, upright, so nobody
disagrees about what the device shows. The phone's first picture is the one already on screen.

**Every picture carries its time** (`SharedScreenTime`), on this Mac's uptime clock, which every
source shares and Core Media's host time runs on. It is the capture time wherever a stream knows
it: the Simulator helper stamps each frame that way, and an iPhone frame is stamped as it reaches
the Mac, before it is copied. An Android transport stamps on the emulator's clock, and a stamp from
the future is no capture time, so those count from arrival, as screenshots do from the moment they
return. The picture already on screen keeps the time it was shown. Viewers ignore it today; the
last 30 seconds and logs on the same clock read it.

**A bounded amount in flight, and only the newest picture waits.** The remote server closes a
socket whose send backlog passes 2 MiB, and Hosted Direct is one ordered data channel with 256 KiB
stream windows, so a slow route must lower the frame rate rather than build a queue. Each viewer
has its own serial queue (`ScreenShareViewerStream`): a frame is encoded only when the viewer
has acknowledged enough, the frame interval has passed, and the picture changed. Stills allow two
unacknowledged frames at 15 fps; video allows 256 KiB or six frames, whichever comes first, at
30 fps. A frame is at most 768 KiB, so either window stays well under the backlog
(`RemoteSimulatorShareTests` pins the arithmetic).

**Video for a phone that asks, stills for everyone.** The phone lists what it decodes in the
socket's `codecs` query item. A phone that lists `h264` gets VideoToolbox's hardware H.264 in
real-time, low-latency mode, with no reordered frames: an `h264Key` frame carries the stream's
parameter sets and its picture, and each `h264Delta` after it carries only what changed. A moving
phone screen costs kilobytes per frame instead of the hundred or more of a JPEG still, which is
what doubles the frame rate over the same route. The bit rate follows the encoded size (3 bits a
second per pixel, between 1 and 6 Mbps; a 1280-pixel phone picture is about 2.3 Mbps). A phone
built before video sends no `codecs` and an older Mac ignores them, so both still meet on JPEG.

**A picture is encoded only once it is certain to be sent.** Mirror's draft has the Mac drop
encoded frames and wait for a keyframe when credit runs out, because its frames come encoded from a
helper. Here the stream encodes on its own queue, so a picture that cannot go yet is simply
replaced by a newer one before it is ever encoded. No delta frame is dropped or replaced, and the
phone's reference chain is exactly the frames it receives. A frame over the ceiling is not sent
and the next is a keyframe. A new screen size is a new stream with new parameter sets.

**A phone that loses its place asks once.** A frame that will not decode leaves the phone's
decoder waiting for a keyframe: it skips deltas rather than drawing them wrong and sends one
`simulatorKeyframe`, then another only after 30 skipped frames. The Mac's next frame is then a
keyframe, made from the last picture if the screen has stopped changing. Every frame is still
acknowledged, so the window never stalls. The encoder also inserts a keyframe every minute by
itself, as a backstop. Each socket gets a fresh decoder, and a fresh stream on the Mac starts with
a keyframe.

**When the encoder fails, that viewer gets stills.** A session that cannot be created or a frame
that fails to encode turns that viewer over to JPEG for the rest of its life. Every phone that
asks for video also draws JPEG, so nothing is announced and nothing reconnects.

**A still screen costs nothing.** The helper captures at its own rate whether or not anything
moved. Both encoders scale with vImage, compare with the last picture they encoded and skip
identical ones, so a phone watching a static app receives nothing after the first picture. The
video encoder makes one exception: the first two identical pictures after a change are still
encoded. The frames of a moving screen are coded coarsely to stay inside the bit rate, and these
let the encoder sharpen the screen once it has stopped. Each costs well under a kilobyte. The
video encoder scales straight into a buffer from its session's own pool, so the hardware reads the
picture with no further copy.
vImage, not a bitmap context: `check_ui_structure.py` counts `CGContext` outside `UI/Design` as
drawing, and scaling for the wire is not drawing.

**The device has one finger.** `SharedScreenTouchOwner` names who holds it: the person at the Mac
(the pane or its presenter) or one phone. A touch that begins while someone else holds it is
refused — a phone gets `touchHeld`, a click on the Mac flashes *iPhone is touching* — and an
agent's input is refused with the reason instead of lifting the finger, which is what an agent tap
used to do to a person's drag. A finger that stops moving for `touchIdleLimit` (10 s) is lifted by
the Mac, because its phone has most likely lost its route; a phone that leaves with a finger down
lifts it. Moves are thinned to 120 a second on the Mac and 60 on the phone.

**A phone sends what the Mac's pane sends.** `MobileSimulatorTouchClassifier` applies the rule
`SimulatorScreenView` applies to a mouse, with a finger's larger allowance (8 points): a still,
quick touch is one acknowledged tap; movement or a half-second hold becomes began, moved, ended.
Points are 0…1 from the picture's top-left corner, in the upright frame's axes, so the pane's own
orientation re-basing applies unchanged. Two fingers never reach the device: they open the
controls.

**The socket is its own route.** `/ws/simulator/<session>?device=<id>&px=<long side>`. Binary on the
session socket is terminal bytes, so pictures could not share it, and the events socket carries no
binary at all. Authentication is the ordinary first `auth` frame; after it the socket speaks only
`RemoteSimulatorClientMessage` (`simulatorAck`, `simulatorTap`, `simulatorTouch`, at most 1 KiB
each). The Mac answers with `simulatorState` (the whole state: mode, status, reason, who holds the
finger) and `simulatorRefused`, and closes with 4010 after an ended state (a device the chat does
not show included), 4003 when the credential may not watch, and 4004 when the address is not a
session and device id at all. The phone reconnects only after a lost route, never after one of
those codes.

**Older peers ignore all of it.** The workspace lists `simulators` only from a Mac advertising
`RemoteRESTFeature.simulatorSharing` (owner devices only); a phone that predates it decodes the
workspace without the field. `workspaceChanged` gained the kind `simulator`, which an older phone
fails to decode and drops — it is never sent on the events socket, whose envelope drops the socket
on a bad frame. Tokens are lossless, and an access a build does not know is treated as view.

**The stage is Mirror's, not the Workspace's.** The owner chose full screen (2026-11-14): the stage
is its own window above the app, status bar and home indicator hidden, edge gestures deferred, the
idle timer off until fifteen quiet minutes, controls behind a two-finger hold (a tap in view mode),
and media chrome over device content rather than the app palette. It follows the simulator's
orientation. It shares `MobileMirrorChrome`, `MobileMirrorPassthroughView` and Mirror's gesture
timings rather than copying them.

## Physical iPhones

A chat's iPhone tab is shared the same way, to the same owner devices: the pane is a
`SharedScreenSource`, and the socket, frames, credit and endings are the ones above. Three things
differ.

- **Identity.** The center keys screens by `SharedScreenID`: `.simulator`, `.android` or `.iPhone`.
  A Simulator keeps its wire id, so older phones still address one; an iPhone is
  `iphone:<hardware UDID>`, a form no Simulator or Android id can take. It is a sharing identity
  only. A physical iPhone never becomes a `SimulatorDeviceID`, because that type reaches workspace
  membership, `simctl` and the agent's simulator tools. What a phone addresses is checked against
  `SimulatorDeviceID` and `PhysicalDeviceID` (`SharedScreenID(validating:)`) before the kit sees it.
- **Watch only.** The pane says it takes no input, so the center answers `view` for an iPhone
  whatever the grant, consent or credential, and the pane refuses input as well. Phone control and
  the Mac's control consent stay per Simulator.
- **The phone names it.** `RemoteSimulatorDTO.kind` is `iPhone` or `simulator`, absent from a Mac
  that shares only Simulators and read as a Simulator when unknown. The Workspace row says
  **iPhone**, **Devices** when both are listed, or **Simulator**, and the stage's words follow,
  without the hint to allow control on the Mac. Android devices are still not listed.

`maximumListedSimulators` is five: a workspace's four Simulators and the chat's iPhone. An older
phone keeps its own bound of four and drops the iPhone only beside four Simulators.

A phone with no cable can send its own screen instead: it arrives on `/ws/broadcast/<session>`,
the one route whose frames run from the phone to the Mac, and becomes the iPhone tab's second way
to live video, so it is shared exactly as above. A phone is never listed the screen it is
broadcasting. See [`physical-iphone-pane.md`](physical-iphone-pane.md#live-broadcast-from-the-phone).

## The last 30 seconds

Track B of [the plan](../feature-drafts/screen-sharing.md#in-the-chat): the Mac keeps a screen's
last half minute while the person wants it, and one press puts it in the chat as a movie.

- **A ring is a consumer.** **Keep the Last 30 Seconds** attaches a `ScreenClipKeeper` to the tab's
  screen in the `ring` role, through the same seam as a viewer. So a hidden tab keeps capturing
  while it is on, a tab that switches device starts the ring over, and a tab that closes ends it.
  Keeping is per tab and only in memory (`ScreenClipKeeping`); it never survives a relaunch, and
  four tabs keep theirs at most.
- **It encodes for itself.** A viewer's stream skips pictures by that viewer's credit, so it cannot
  also be the record. The recorder runs the phase 4 encoder in a session of its own on its own
  queue, at up to thirty pictures a second, keeps the newest picture of a burst once the interval
  passes, and asks for a keyframe every two seconds of the screen's own time (the pictures' times,
  not the Mac's clock at encoding). A still screen costs one small keyframe and its two settle
  frames each time.
- **Whole groups, bounded twice.** The ring holds groups of pictures that each start at a
  keyframe. A group goes once the group after it still reaches back thirty seconds, and the oldest
  goes first when the bytes pass 16 MB; the newest group always stays. A keyframe with new
  parameter sets, which is what a rotation is, drops everything before it, since a clip is one
  stream. Nothing reaches disk until a clip is sent.
- **Written without encoding again.** `ScreenClipWriter` puts each picture into an `.mp4` as it
  was encoded, through an `AVAssetWriter` input with no output settings, at the time the screen
  showed it. The file runs on a 90 kHz clock (to about ten microseconds, where nanoseconds would
  overflow the format's 32-bit sample durations after four seconds), marks which samples stand
  alone, and lasts until the moment the clip was cut, so a screen that stopped moving is seen to
  have stopped.
- **Into the chat by path.** **Send Last 30 Seconds** writes the movie in a temporary folder, files
  it with the chat's attachments (`recordSnapshot`, the same custody an annotated image gets), and
  stages a receipt beside the chat's input, or pastes the path into a terminal chat. The receipt
  carries the copy's absolute path, because `video_frames` reads a movie by path. The person sends
  it with what they write.
- **The same everywhere.** Both panes offer the two rows right after recording, the header iPhone
  button with them, and the commands `screen.lastSeconds.keep` and `screen.lastSeconds.send` act on
  the visible screen, whichever kind it is. The status line's words come from the consumers'
  summary through `SharedScreenStatusWords`: **Shown on iPhone** while a phone watches, **iPhone is
  touching** while its finger is down, and **Keeping the last 30 seconds**.

Not yet: the phone's Live Activity button, which waits for the broadcast (phase 5); and touch marks
and sound in the clip. The agent reads the kept seconds itself through `screen_view`, below.

## Shown to the chat's agent

Track A of [the plan](../feature-drafts/screen-sharing.md#in-the-chat): the chat's agent looks at a
screen in the chat's panel, so "look at what happens when I tap here" works on a real phone as it
already did on a Simulator.

- **One read-only tool for every kind of screen.** `screen_view` lists the chat's screens, the same
  list the paired phone's Workspace gets (`DisplayPaneController.sharedScreens(for:)`), and returns
  the newest picture of one. With no `screen`, it looks at the only screen the agent may see, or
  lists them with their ids. Its decisions and sentences are `AgentScreenViewing`'s; the tool hub
  only hands it the chat's screens.
- **A look is a consumer.** `ScreenLook` joins the screen in the `look` role, keeps the first
  picture and leaves, so nothing is captured between questions and nothing streams into the
  conversation. A hidden tab captures for the look and lets its device go once the look has left;
  the contract suite holds every kind of screen to that. The picture is scaled to a long side of
  1,568 pixels and encoded as a JPEG off the main actor, with the kit's still encoder.
- **An old picture says so.** A tab that stopped capturing still hands a joining consumer its last
  picture, which suits a viewer, for whom an old picture beats a blank one. A look waits a second
  for a picture shown after it began and takes the older one only when none comes: the screen has
  not changed since, or the tab could not capture it. The reply says how many seconds old it is.
- **Personal screens wait for the person.** A screen's `isPersonal` trait decides. A Simulator or
  an emulator is the agent's already, as the `simulator_*` tools are. The cabled iPhone is the
  person's own and shows everything on it, notifications included, so `screen_view` lists it but
  shows it only while the person allows it with **Let the Agent See This Screen**: a row in the
  phone's menu, in the header iPhone button's menus, and the command `screen.agentView.toggle`.
  The owner decided against a prompt the agent could raise (2026-12-04), so the agent is told
  which row the person would choose and nothing more. The permission is the tab's
  (`AgentScreenViewTab.agentViewGrant`) and names one phone, so closing the tab, switching it to
  another phone or turning the row off ends it, and every look asks again. The status line says
  **The agent can see this screen** while it stands. Seeing is never input.
- **Looking back.** With `seconds`, while the screen's last 30 seconds are kept, the kept movie is
  written to a temporary folder (`ScreenClipKeeping.withLastSecondsMovie`) and read as a contact
  sheet by `VideoFrameSheet`, the reader behind `video_frames`, over that many seconds up to now,
  then deleted. Without the ring on, the reply names **Keep the Last 30 Seconds** instead.

## Scaling contract

| Quantity | Expected | Stress | Rule |
|---|---|---|---|
| Rings | 0 | 4 per Mac | Refused past the bound; 30 s and 16 MB each, so 64 MB at most; memory only until sent |
| Viewers | 1 | 4 per device, 8 per Mac | Refused past the bound with `tooManyViewers` |
| Listed devices | 1 | 5 (a workspace's members and the chat's iPhone) | `maximumListedSimulators` |
| Pictures | ~0 while still; ≤ 15/s as stills, ≤ 30/s as video while moving | Helper at 60 fps | Stills: two in flight; video: 256 KiB or six frames; newest waits, identical skipped |
| Keyframe requests | 0 | A phone that cannot decode | One per loss, again only after 30 skipped frames; one flag on the Mac |
| Touch messages | ≤ 60/s | A flooding client | Thinned on the Mac; 1 KiB each |

Encoding, scaling and JSON run on workers; the main actor hands an image reference on and mutates
small state. The phone decodes JPEG, H.264 and JSON off the main actor, one frame at a time, and
acknowledges after drawing. A decoded video frame becomes a `UIImage` for the stage's image view,
the same view a still goes to; moving to `AVSampleBufferDisplayLayer` would save that conversion
if it ever shows up in a profile.

## Not yet

- **Measured video.** CPU, bit rate and frame rate on a real phone over the LAN and Hosted
  Direct have not been recorded yet; the encoder's settings are first choices from the Mirror draft.
- **Adapting the bit rate** to a slow route. Today the frame window lowers the frame rate and
  every frame keeps its quality.
- **Guests.** A Linked Workroom person reaches no session, so a share for them will be an explicit
  record with an audience and a lifetime, approved on the Mac, ideally on a fresh empty device —
  a simulator shares the Mac's network, so a guest who can touch can reach the Mac's localhost.
- **Mirror.** The same stage, opened from the Mac onto an idle phone.
- **Hardware buttons, rotation, more fingers, recording what a person did.**
- **Driving a physical iPhone from another phone**, which needs an authority of its own.
- **A share record** for people other than the owner, from
  [`../feature-drafts/screen-sharing.md`](../feature-drafts/screen-sharing.md).
- **One system for devices, simulators and windows.** That plan treats everything here as
  one seam: screens that say what they are through traits, consumers that are each written once
  (the agent and a clip of the last 30 seconds among them), and a package of its own,
  `ThreadingScreenKit`, that this core moves into under names that no longer say Simulator. See
  [the system](../feature-drafts/screen-sharing.md#the-system) before adding a source or a consumer.

## Tests

- `RemoteSimulatorShareTests` (kit): frame bytes, the video tags and the keyframe layout, the codec
  list, the keyframe request, reserved keys, newer tokens, workspace compatibility, bounds and the
  video window's arithmetic. `RemoteRouteVocabularyTests` and `RemoteRouteRoundTripTests`: the route.
- `ScreenShareCenterTests` (`ThreadingScreenKit`, under `swift test`): access per message, trait
  and credential, refusals, one finger, watchdog, control taken back, endings (a screen that
  changes what it takes among them), acknowledgements; a screen that takes no input listed and
  served as watch-only, and an Android member listed to no one; a viewer that asks for video
  getting a keyframe and another on request, and one that does not getting stills.
  `ScreenShareCoreTests`: both encoders, with the video decoded by VideoToolbox on the Mac (size,
  grey, settle frames, a new size, the ceiling), the stream windows for stills and video, and
  keyframe requests.
- `ScreenSharingHostTests`: the wire forms and the check of what a phone addresses, the phone
  control grant and the Mac's consent deciding control, a cabled iPhone only watched, a chat the
  door may not show offering nothing, and a grant taken back lifting the finger and telling the
  chat. `SimulatorPhoneControlGrantsTests`: grants per device, remembered and bounded.
- `SharedScreenSourceContract` (in Threading's tests): what every source promises its consumers,
  run by each pane's tests against the real pane. A consumer keeps a hidden source capturing and the
  last to leave lets it go, an arriving consumer gets the picture on screen at once with the time it
  was shown, pictures carry times in order between their request and arrival, closing the tab ends
  every consumer, a screen that takes no input refuses every touch, and an agent's look takes one
  picture from a hidden source and lets it go. It is not in the kit yet: a
  test product linked into the hosted bundle would put a second copy of the static kit in the
  process.
- `SimulatorPaneSharingTests`: the contract, the helper's capture time passed through (and a stamp
  from the future refused), agents and other phones refused while a finger is down, a leaving phone
  lifts its finger.
- `RealDevicePaneTests` (`// MARK: - Sharing`): the contract, a frame's arrival time passed through,
  a never-shown iPhone tab found and kept live for a watching phone and released when it leaves,
  and input refused on a tab on screen.
- `ScreenClipTests` (`ThreadingScreenKit`): the ring's time and byte bounds, a delta with nothing
  to build on dropped, a new stream starting it over, a clip never starting inside a group; the
  recorder's keyframe every two seconds of the screen's time, a still screen's cost, the newest of
  a burst kept, a reset; the movie written sample for sample (the first sample is the keyframe's
  own bytes, every time kept, the keyframes marked) and nothing written of an empty clip; the
  keeper as a ring consumer, starting over on another screen and ending with its source.
- `ScreenClipKeepingTests`: keeping per tab, the bound of four, a closed tab ending its ring, why a
  send sent nothing, and a sent movie of the seconds the screen showed; the words every screen
  uses. Each pane's tests check the two rows after recording and the status line while keeping.
- `ScreenLookTests` (`ThreadingScreenKit`): a look takes the picture on screen at once and leaves,
  waits for a hidden screen's first picture, holds an old picture while a newer one is awaited and
  takes it when none comes, scales a phone's screen to the long side a model reads, gives up and
  leaves without a picture, and is never counted in a tab's summary.
- `AgentScreenViewingTests`: which screen `screen_view` looks at, the list when there are several,
  the person's own phone refused until allowed and ended when turned off or given for another
  phone, looking back only while the last seconds are kept, and what the agent is told.
  `RealDevicePaneTests` checks the row after the last-seconds rows and the status line while it
  stands; `SimulatorAgentToolTests` pins the tool in the Simulators family.
- `MobileSimulatorShareTests`: classifier, picture geometry, message decoding, reconnect policy,
  stage model, the Workspace refresh signal, an iPhone stage's words and an older Mac's records.
  `MobileSimulatorVideoDecoderTests` decodes a keyframe and a delta made by the Mac's encoder,
  checks that a delta with nothing to build on asks once and waits, and that video reaches the
  decoder through the connection.
