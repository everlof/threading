# Physical iPhone pane

Threading has one physical-iPhone pane per session. It lives in the ordinary display panel and
shares the design-layer device framebuffer with the Simulator, but it does not share the
Simulator's lease or input authority. A cabled phone is shown as live video through the public
route QuickTime uses ([below](#live-video-over-usb)); otherwise the pane provides a bounded
screenshot preview. After an explicit grant for the exact selected phone, the pane sends
user-driven taps, drags and keyboard input through CoreDevice's DisplayService-authenticated
Universal HID route. This note is the shipping contract for that slice. Sharing the screen beyond
this Mac, hardware-button input and agent input remain in
[`../feature-drafts/physical-iphone-pane.md`](../feature-drafts/physical-iphone-pane.md).

## Identity and discovery

`xcrun devicectl list devices --json-output` is the authoritative device catalogue. The decoder
admits only paired, currently reachable iOS phones. CoreDevice keeps historical pairings, so a
record whose tunnel is `unavailable` is not a selectable device; a reachable Wi-Fi phone may still
report a `disconnected` tunnel and remains selectable.

Since Xcode 27, CoreDevice lists Simulators in the same catalogue. Each is a paired iPhone with
transport `sameMachine`, a `connected` tunnel for a booted one, and `hardwareProperties.reality`
`simulated`. The decoder refuses `simulated` records. A Simulator belongs to the Simulator pane,
which drives it directly. In this pane it showed as a "Paired" iPhone that neither capture route
could reach.

Two identities are kept deliberately separate:

- CoreDevice's UUID-shaped identifier describes its catalogue record.
- The hardware UDID targets the phone in both Apple and libimobiledevice commands and is the only
  identity persisted by the pane.

Never resolve a command target by the device's mutable display name. Device records and command
outputs are bounded before decoding. USB sorts ahead of Wi-Fi, followed by the person's device
name only for presentation order.

## Capture lifetime

`PersistentPhysicalDeviceControl` owns independent preview and input workers. Modern phones use
one pymobiledevice3 native tunnel/DVT screenshot session for the visible preview lifetime rather
than starting a CLI and reconnecting for every frame. The private bundled Python adapter imports
the separately installed runtime; it does not vendor pymobiledevice3. Older phones and machines
without the optional modern runtime retain the existing bounded command backend. Its backend
selection still prevents iOS 27 from retrying the removed `screenshotr` service.
Missing tooling or unavailable developer services is an in-pane failure with a retry route, not a
launch failure and not a reason to fall back to a different phone.

Before the first screenshot for one hardware UDID, Apple `devicectl device info ddiServices
--auto-mount-ddis` checks and, if necessary, mounts the current developer disk image. That result is
cached only for the control object's lifetime. A screenshot failure evicts it so an explicit retry
prepares services again after a disconnect instead of trusting stale state.

Discovery and legacy screenshot commands run through bounded child processes off the main actor.
The persistent adapter accepts only a small line protocol on private inherited pipes and returns
length-prefixed replies capped at 32 MiB, checked before payload allocation. PNG dimensions are
capped at 16 megapixels before worker-side ImageIO decoding. No listener is opened and no frame
is written to disk by the persistent path. The legacy path retains its mode-`0700` temporary files.
The process deadline and generation guard apply to every request; revocation interrupts a blocked
read and cannot cancel a newer generation's child.

`RealDevicePaneViewController` owns preview demand: the visible pane, an explicit recording, an
open presenter window, or a paired phone watching it (below). `setPresented(_:)` remains the
input-consent boundary:

- no discovery or capture starts for a restored or background-session tab unless a paired phone
  watches it;
- presenting discovers the selected device and starts at most one capture loop, which tries live
  video first and otherwise runs screenshots;
- the persistent screenshot preview requests at most ten frames per second, with one
  request/decode in flight and only the latest local frame retained; the command fallback keeps
  its one-fps cap; both are screenshot preview, not video, so actual cadence remains
  capture-limited;
- hiding or switching away cancels discovery and input; capture stops when no presenter or
  recording remains. Closing/terminating finishes recording, closes the presenter and cancels capture;
- selecting a hardware identity while hidden only records that preference.

A hidden controller may retain its last `NSImage` for immediate local redisplay. That is not a
capture lease and performs no device work.

## Live video over USB

A cabled, unlocked phone that trusts this Mac is published by CoreMediaIO as a muxed video device
once a process sets `kCMIOHardwarePropertyAllowScreenCaptureDevices`; QuickTime's movie recording
reads the same device. The phone encodes in hardware, so this is real video, not polling: about
60 fps at the phone's native size, against about six for the screenshot route. It needs no
developer disk image, no `pymobiledevice3` and no Developer Mode, so a cabled phone has a live
picture before iPhone Tooling is installed. Control still needs the tooling.

`PhysicalDeviceScreenCapture` (`Core/Device/PhysicalDeviceLiveScreen.swift`) makes the opt-in
once per process on first use, never at launch. It finds `.external` muxed devices
(`.externalUnknown` on macOS 13) and runs one `AVCaptureSession` with a BGRA video output on
private queues. `PhysicalDeviceFrameCopier` copies each sample buffer into one of at most six
reused, IOSurface-backed buffers. A frame that is on screen, being recorded or still waiting
therefore never holds AVFoundation's capture pool, and no frame allocates. When all six are held,
the frame is dropped. A frame is a `CGImage` view of that buffer plus its IOSurface, which the
screen view shows without a copy. Frames enter an `AsyncStream` that buffers only the newest. The
pane consumes it through the same `presentCapturedFrame` as screenshots, so the presenter window,
recording, snapshot, rotation and revocation rules are unchanged.

**Identity.** CoreMediaIO's unique ID for the phone (`F07A0FBA-…` for the measured iPhone 16 Pro)
matches neither the hardware UDID nor CoreDevice's identifier, and neither the CoreMediaIO nor
CoreAudio objects carry either. QuickTime persists that ID as its selected device, so it is stable,
but nothing maps it to a UDID. `PhysicalDeviceLiveScreenBinding` therefore binds only when nothing
else could be the phone streaming: the selected phone is on USB, it is the only USB iPhone in the
CoreDevice catalogue, exactly one capture device exists, and that device's name equals the
selected phone's. The name can only refuse; it never finds a phone. Any doubt is a screenshot
preview, never another device's picture.

**Fallback and retry.** `openLiveScreen` answers `.live` or `.unavailable(refusal)`; a refusal is
not a failure. Wi-Fi keeps screenshots silently. A missing capture device and an ended stream
clear by themselves, so the pane asks again every five seconds while screenshots run, and keeps
asking even after the screenshot route has failed for missing tooling. A denied Camera
authorization and an ambiguous set of phones need the person and are not retried; Refresh asks
again. The status line says **Live video**, or **Preview fallback** with the reason.

The capture device appears about 0.4 s after the opt-in. A stop and reopen inside one process is
immediate: 40–75 ms to open and 0.17–0.22 s to the first frame. Across processes it is not. When a
capturing process exits, the phone reconnects over USB and a new process may see no capture device
for a minute or more. Threading relaunches on every autoinstall, which is why the refusal is
retried rather than shown as a dead end.

**Authorization.** macOS treats the phone's screen as a video device, so the first open asks for
Camera access, once, from a presented pane with a USB phone. A hosted test never reaches
CoreMediaIO (`StateManager.isHostedTest`). See [`permissions.md`](permissions.md).

**What the phone shows.** While it streams, iOS replaces the status bar with its clean one: 9:41,
full signal and battery. QuickTime has the same effect. Recordings and snapshots therefore show
9:41.

Scaling contract: one session per pane that wants a preview, one newest frame buffered, at most
six frame buffers (about 76 MB at 1206 × 2622), a row copy per frame bounded by the phone's own
rate (≤ 60 fps), and the existing 16-megapixel ceiling. Main swaps the screen view's frame layer
and nothing else. Recording keeps its 30 fps submission cap. The first version made a new
`CGImage` per frame with `CIContext` and redrew the screen through `NSImage`. In the installed app
that measured about 80% of one core while streaming. A third of a core went to the conversion,
with the main thread busy in Core Animation commits about half the sampled time. Per frame,
`DeviceFramePresentationStressTests` measures conversion at 6.55 → 0.39 ms and presentation at
4.98 → 0.03 ms on the main thread. Audio is not captured yet.

The toolbar's Device Logs button carries the selected hardware UDID to the window-owned tab
router. That router moves the session's one bundled Device Logs plugin into the bottom drawer and
retargets it, so the preview stays visible beside the log stream and no second reader is created.

## Live broadcast from the phone

Phase 5 of [screen sharing](../feature-drafts/screen-sharing.md#without-the-cable) lets a phone
with no cable send its own screen: Threading Remote's broadcast extension encodes H.264 and sends
it to this Mac. The Mac's half shipped first, on 2026-12-05 (slice 5a), tested with real H.264 the
tests encode. The extension followed (slice 5c, [the phone's half](#the-phones-half) below), and
then the phone's **Show This iPhone**, which starts it from a chat's Workspace (slice 5d).

**The way in.** The phone opens `/ws/broadcast/<session>`, the one route whose frames run from the
phone to the Mac (`RemoteBroadcast` in ThreadingRemoteKit), and authenticates with the ordinary
first `auth`. Only a paired phone's own credential may broadcast:
`RemoteAuthorization.canBroadcastScreen` asks for an owner device's credential from its pairing
record (`isPairedDevice`), bound to the device presenting it. A browser paired for one launch and a
chat guest are refused (`notOwnerDevice`), and so is a chat this Mac does not show
(`chatNotFound`). A refusal sends `broadcastRefused` and closes with 4010, after which the phone
does not come back. Text and frames go to the socket's `PhoneBroadcastSession` on the remote
server's queue, never by way of the main actor. A phone that has not said hello within five
seconds is closed, and revoking the device closes the socket like any other. The route is
reachable over Hosted Direct too, since a connection does not know its door; the extension uses
the LAN.

**Which iPhone it is.** An iOS app cannot read its own UDID, so the hello says the phone's model
(`utsname.machine`, CoreDevice's `productType`) and its iOS version. `PhoneBroadcastBinder` asks
CoreDevice for the iPhones it knows (one `devicectl` run, off the main actor) and
`PhoneBroadcastBinding` binds the broadcast to the one with both: the live-video rule again, only
when nothing else could be the phone. The phone it bound is remembered on the pairing record
(`RemoteOwnerDeviceRecord.broadcastPhoneID`), so an iOS update keeps it. A phone this Mac has
never seen through Xcode is `phoneUnknown`, and plugging it in once makes it known. Two identical
phones on one iOS version are `phoneAmbiguous`, which nothing settles yet. The phone's word is
never taken for a UDID: one paired phone could otherwise take another's screen and its agent grant.
Once bound, the chat's iPhone tab opens on that phone through `PhoneBroadcastPresentation`, which
the window installs at launch, and the broadcast joins `PhoneBroadcasts` under the phone's hardware
identity, which posts `PhoneBroadcastDidChange`.

**Credit is the demand.** The phone may send while fewer than six frames and 256 KiB are
unacknowledged, the share's video credit turned round, and a frame past it ends the broadcast. The
Mac acknowledges each frame once it is decoded or let go, so the decode queue never holds more
than the credit. It asks for pictures (`broadcastDemand`) only while a live screen is open, and for
a keyframe whenever one opens, again after a second if none came. A phone without demand encodes
nothing: a hidden tab or a cable that won costs it no battery.

**Decoding.** `PhoneBroadcastDecoder` decodes on the broadcast's own serial queue into
IOSurface-backed BGRA buffers and hands out the cable's `PhysicalDeviceLiveFrame`: a `CGImage` view
and its surface, with no copy. ReplayKit's pictures come in the sensor's orientation; the phone
sends the orientation and VideoToolbox turns each picture upright into a reused pool, since every
consumer assumes an upright picture. Every keyframe carries its parameter sets, so a new size makes
a new session; a delta with nothing to build on waits for the next keyframe, and a stream over the
16-megapixel ceiling is refused.

**In the pane.** A broadcast is the iPhone tab's second way to live video, behind the same
`openLiveScreen` (`PersistentPhysicalDeviceControl`). The cable is tried first, and the broadcast
only when the cable has no picture, so a phone that is both cabled and broadcasting is one screen
and the cable wins. Every consumer stays as it is, because the frames pass through `showFrame`.
The status line says **Live broadcast**; the device chip already names the phone and the
connection says Wi-Fi. A broadcast that starts later reaches a pane already showing that phone
through `PhoneBroadcastDidChange`, and a phone on its broadcast that joins the cabled phones
(`CabledIPhonePresence`) gets the cable instead. When the broadcast ends the pane goes back to
screenshots and asks again, as for an ended cable stream. A broadcast is watch-only; control keeps
its tooling path.

**A phone never watches itself.** The screens listed to a phone, and the ones it may attach to,
leave out the iPhone screen it is broadcasting (`ScreenShareCenter`'s `excluding:`), so its
Workspace never offers a mirror of a mirror. Other devices watch it as any iPhone. A phone already
watching its cabled screen when it starts broadcasting keeps that viewer until it closes.

**Advertised.** `/api/me` lists `phone-broadcast` (`RemoteRESTFeature.phoneBroadcast`) only for a
paired phone's own credential, and Show This iPhone waits for it. Features are therefore computed
per credential; they used to come from the owner catalogue cache, so whichever owner built it
decided every owner's list.

**Known limits.** Binding runs `devicectl` for each hello, which can take seconds. Two chats that
show the same broadcasting phone take turns, since a broadcast keeps one screen. The Mac decodes for
its pane, and viewers get video it encodes again; forwarding the phone's own frames is slice 5e.

### The phone's half

`ThreadingBroadcast` (`Targets/ThreadingBroadcast`) is Threading Remote's ReplayKit broadcast upload
extension, a thin target over `Packages/ThreadingBroadcastKit`, which holds every rule and is tested
on a Mac with `swift test` against the decoding steps above.

- **Started from a chat.** The app writes `RemoteBroadcastHandoff` (the pairing record's id and the
  chat) under one key in the App Group's defaults just before it opens the picker, and the
  extension believes it for ten minutes. It reads that pairing from the App Group's Keychain group,
  read only, and goes on only with the phone's own pairing and its pins (`BroadcastSetup`).
- **The phone's button.** **Show This iPhone** is a row in the chat's Workspace
  (`MobileBroadcastStart`), listed only when the active Mac advertises `phone-broadcast` and the
  app embeds the extension. The first time, a themed alert says that everything on the screen is
  sent, notifications included, and that the red indicator or Control Center stops it; Not now
  leaves it for next time, and Continue marks it read on this phone. The handoff is written off
  the main actor, naming the active pairing (`activeHostID`) and the chat, and then the picker
  opens: an `RPSystemBroadcastPickerView` with the extension preferred and no microphone, kept
  unseen in the Workspace's own hierarchy, whose button the row presses. What opens is iOS's
  Start Broadcast sheet, so the app starts nothing itself. On iOS 27 the press hands the
  extension and the microphone setting to ReplayKit's daemon and asks it for the system's
  recording view, out of the app's process: the simulator logs `buttonPressed:` and then
  `openControlCenterSystemRecordingView` from the Workspace's host inside a presented controller,
  but draws no sheet, so the sheet itself is first seen on a real phone (5f).
- **The LAN only.** The pairing's LAN doors are tried in the app's order, four seconds each, over
  an ephemeral session pinned to the Mac's certificate. A door is open once it has taken `auth`;
  the hello follows at once. Hosted Direct waits for a measurement of WebRTC against the
  extension's memory limit.
- **The sender** (`BroadcastSender`) keeps this socket's rules from the other end: nothing is
  encoded before demand; a picture is encoded only with credit, and only when no other is being
  encoded or sent, so a picture that could not be sent is skipped before it is encoded and the
  H.264 chain never breaks. The next frame is a keyframe after demand, a request, a resume, a turn
  of the screen (said in `broadcastOrientation` just before it) or a frame that was not sent. At
  most 30 frames a second, paced by the pictures' own times.
- **The encoder** (`BroadcastEncoder`) is the Mac's video encoder's settings on ReplayKit's own
  buffers, at the phone's full size, one at a time, with no pool or copy of its own; the hardware
  works outside the extension's ~50 MB. A frame over the 768 KiB ceiling is not sent, and the rate
  is halved for the keyframe after it.
- **Ending.** A refusal, a close the Mac chose, or a lost route finishes the broadcast with a
  sentence the person can act on (`BroadcastWords`, English and Swedish). Nothing reconnects.

**Its limits.** ReplayKit delivers a picture only when the screen changes and the extension keeps
none, so a pane opened while the phone's screen is still gets its first picture with the next
change. Its memory, its Local Network permission and the binding have not been measured on a real
phone yet (slice 5f). The iOS 27 SDK deprecates ReplayKit's broadcast classes in favour of
ScreenCaptureKit; they still build for the iOS 17 target without a warning.

## The header's iPhone button

A trusted iPhone on a cable puts an iPhone button in the pane header, between **Open in** and the
session's surface group (`PaneHeaderIPhoneControl`). Pressed, it opens this chat's panel on that
phone through the same route as **+ → iPhone Device**, naming the phone. While the phone is on
screen the button is filled, as a pane toggle is, and a press opens the pane's own
`screenMenuEntries()` followed by **Close iPhone**. It does not build a second copy of that menu,
so the two cannot drift. With two phones on cables, the Ready press asks which one, and the menu
lists both to switch between. Without a chat (Settings, the start page) there is no button,
because there is no panel to open. A phone on screen outranks the cable, so pulling the cable
while the pane falls back to Wi-Fi screenshots keeps the menu reachable. Sharing is meant to join
this menu; see [`../feature-drafts/screen-sharing.md`](../feature-drafts/screen-sharing.md).

**A secondary click opens the same choices in either state**, then **Show iPhone Button When
Plugged In**. The one-phone Ready press, which acts at once, is spelled out as **Show** and the
phone's name, so the press keeps its one ordinary meaning and the menu hangs off the right-click,
as `ThemedIconButton.onContextMenu` asks. The switch (`showsIPhoneButtonWhenPluggedIn`, on by
default) is for a phone that is often plugged in only to charge. Off, a cable no longer brings the
button and only a phone on screen does. It has no Settings row: it is turned where the button is,
and the View menu's command of the same name is the way back while there is no button to click.
The button follows the setting's own change event, so both routes move it alike, and it keeps the
value in a stored property so a chrome pass still compares stored values only.

**Presence costs nothing while idle** (`CabledIPhonePresence`). `USBIPhoneWatcher` registers
IOKit first-match and terminated notifications for `IOUSBHostDevice` on a utility queue, so the
work is driven by plug and unplug events and nothing polls. A phone's `USB Serial Number` is its
hardware UDID without the hyphen, so a plug names the exact phone before CoreDevice has answered;
`PhysicalDeviceID.usbSerialNumber` is that mapping. The vendor filter has to go through
`IOPropertyMatch`. As a top-level `idVendor` key it matched nothing, even with a phone plugged in,
because the USB host family matches a vendor ID only together with a product ID. The match is then
narrowed to devices whose `USB Product Name` is `iPhone`, so a keyboard, trackpad or display never
starts a question.

The plug alone does not make a phone ready. Whether it trusts this Mac, and its name, come from
CoreDevice, so each change of the plugged set asks `devicectl` once. Only a USB record counts,
and only for a serial that was plugged here. While a plugged phone is still missing, the question
repeats after 0, 1, 2, 4, 8, 15 and 30 seconds. CoreDevice lags a plug by a few seconds, and by
longer while the person answers the phone's Trust prompt. That is at most seven runs per plug, and
a newer change cancels the schedule. An unplug asks nothing. Presence never opens the screen:
camera access and CoreMediaIO wait for the press.

Scaling: 0–2 cabled phones expected, a hub's worth at most; events arrive at human rate; each
discovery is the catalogue's existing bounded decode; the menu has one row per cabled phone.
`update()` compares one small value per chrome pass, so the per-tick divider-drag path stays
O(1). Hosted tests get no watcher: the shared presence is built without one under XCTest, and
tests drive `serialsChanged` directly.

## Watched from a paired iPhone

The owner's paired iPhone can watch the chat's cabled iPhone from its session **Workspace**, beside
the chat's Simulators. The pane is a second `SharedScreenSource`, and everything about who may
watch, the socket, the frames and their flow control is
[Simulator sharing](simulator-sharing.md#physical-iphones)'s. What is particular to this pane:

- **A watching phone is preview demand**, beside the pane, the presenter and a recording. A hidden
  or never-shown tab finds its phone and keeps capturing while a phone watches, and stops when the
  last one leaves. Control support, input and consent stay tied to `setPresented(_:)`, so a phone
  watching never makes the Mac's pane drivable.
- **Every picture reaches the phone through `showFrame`**, live video and screenshots alike, and an
  arriving phone gets the picture already on screen.
- **It is only watched.** `shareTap` and `shareTouch` refuse with `viewOnly`, and the center lists
  the device as `view` for every credential. Touching someone's physical phone from another phone
  needs its own approved authority; the pane's own visible-pane consent is not that.
- **Switching phones or closing the tab ends the viewer** with `removed`; the status line says
  **Shown on iPhone** while one watches.
- The tab is listed only while it exists in that chat, as Simulators are listed only while they are
  workspace members. Opening it, choosing another phone and closing it call
  `ScreenSharingHost.screensChanged(in:)`, so the phone's Workspace refreshes.

## Shown to the chat's agent

The pane says its screen is personal (`isPersonal`), so the chat's agent sees it through
`screen_view` only while the person allows it with **Let the Agent See This Screen**, a row after
the last-30-seconds rows. The permission is the tab's own and names the phone it was given for:
switching phones or closing the tab ends it, and the status line says **The agent can see this
screen** while it stands. A look is one more consumer, so a hidden tab captures for it and lets the
phone go afterwards, as for a watching phone. Seeing is never input. See
[Simulator sharing](simulator-sharing.md#shown-to-the-chats-agent).

## Capture and presentation controls

The physical pane reuses `SimulatorScreenView`, `SimulatorRecordingBadge`, the presenter window,
`SimulatorTouchPreferences` and the touch renderer. The camera now saves/copies the displayed
frame; Refresh owns retry. The fixed toolbar and screen context menu expose recording, touch style
and presenter actions. Stable `iphone.*` commands route to the same operations. Physical element
inspection, note annotations and hardware buttons remain unavailable.

Snapshots are PNG-encoded and written off main. One explicit snapshot may be in flight. Movies use
`DeviceMovieWriter`, the encoder also behind `SimulatorStreamRecorder`, through the
`DevicePreviewCapture` actor. One append is admitted at a time; newer preview frames replace the
screen normally while a busy encoder drops recording frames. The first visible frame starts the
movie, monotonic timestamps preserve real time, and finalization checks AVFoundation's completed
status before revealing a file. Start, accepted append and finish are ordered, including an
immediate stop during asynchronous startup. Rotation, disconnect, device change and termination
finish the existing movie rather than splicing a different geometry or phone into it.

A movie records the screenshot preview at its actual cadence, without audio; it does not enable a
new hardware video service. Overlay input comes only from the existing consented Threading input
queue. Direct touches on the phone are unavailable. Touch styles are shared with the Simulator;
movie ink is resolved on main and passed as immutable colors to the worker. The shared renderer
keeps movie and live mark geometry identical. Trails cap at 128 points, ripples at 32, and a 30 Hz
overlay timer runs only during live or recorded touch activity. Revocation clears all contacts immediately.

The presenter is a mirror without its own transport or grant. It holds preview demand while open,
but hiding the main pane still revokes input in both windows. The last viewer leaving cancels the
preview. Restoring a tab never starts a recording or presenter.

Scaling contract: one selected phone, one latest frame (existing 16-megapixel ceiling), one frame
being encoded, one snapshot operation, one presenter, and a fixed menu/control set. Expected
preview cadence is 1–10 fps; input stress uses 10,000 points while retained trail/ripple counts stay
constant. Recording submissions cap at 30 fps; between new screenshots the bounded touch tick
can reuse the latest frame to keep short taps and fading marks in a slow connection's movie.
PNG encoding, file creation, movie initialization/compositing/appends/finalization are
worker work; main only updates the fixed controls and screen image. The tests exercise real PNG
and playable MOV output plus recording/presenter demand and revocation. Hardware cadence and
live user input remain a separate on-device check.

## Managed tooling and runtime data

Threading does not bundle `pymobiledevice3` or its GPL runtime in the application. Two explicit
actions install it: **Install Latest** in **Settings → Advanced → iPhone Tooling**, and the device
pane's own setup button. Both create a private Python environment below Threading's Application
Support directory. Each candidate is version-checked before an atomic `current` symlink switch; a
failed update leaves the prior version active, and inactive versions are removed on a later
ordinary launch. Nothing is downloaded merely because Settings or a device pane opened.

`Pymobiledevice3Tooling.shared` is the one installation both actions start, so a press in a pane
shows as installing in Settings and Settings cannot start a second download beside it. It posts
`Pymobiledevice3ToolingDidChange` on every state change; a reading of Settings waits for a running
installation instead of interrupting it.

### A moved Python is re-pointed, not reinstalled

A venv names its interpreter by absolute path, and the environment is built on Xcode's Python
through `/usr/bin/python3`, which resolves to the selected Xcode. Renaming or deleting that Xcode
(`xcodes` keeps one bundle per version, and an update removes the old one) leaves `bin/python3`
pointing at nothing. The launchers still exist, so the tool looked installed, every run failed
with "No such file or directory", and the pane asked to install a tool that was there. This
happened on 2026-12-04 after Xcode-26.5.0.app gave way to Xcode-27.2.0.app.

The packages themselves still run on any Python of the same minor version.
`Pymobiledevice3Installation.repairMovedInterpreter()` therefore checks the environment's
`bin/python`; when it leads nowhere, it reads the minor version from `pyvenv.cfg`, picks the first
Python of that version (the selected Xcode's, then the command line tools', then Homebrew's),
removes the dangling interpreter links (venv keeps an existing link, even a dangling one) and runs
`python -m venv --upgrade --without-pip`. Nothing is downloaded and the packages stay. A healthy
environment costs one `stat`. Only when no Python of that version is left does the tool read as
damaged, and the setup button replaces it.

The repair runs where the tool is first needed, always on a worker: the launch maintenance pass,
the control check that runs when a pane is shown, the persistent session's launch, and the status
read behind Settings and plugin device services. One lock serializes it across the app. It reads
the selected Xcode through `xcode-select -p` rather than running `/usr/bin/python3`, because that
shim offers to install the command line tools when no Xcode is selected, and a repair runs without
anyone pressing anything.

Resolution considers the developer override `THREADING_PHYSICAL_DEVICE_PROBE_PATH` first, then the
Threading-managed executable, then fixed Homebrew/local/system paths, and requires version 11.13.1
or newer. The executable is resolved when a compatibility check begins rather than when the pane
is constructed, so installing it and pressing the pane's retry control needs no app restart. The
same managed executable owns the modern screenshot fallback. Missing or older tooling produces
**Control check unavailable**; on iOS 27 it also leaves the preview unavailable until the managed
tool is installed, while older phones can continue through `idevicescreenshot`.

Missing screenshot tooling remains a typed capture state, not an opaque red error string. The
empty pane says what the button downloads (pymobiledevice3 from PyPI, about 200 MB, into
Threading's own folder) and offers **Install iPhone Tooling** (or **Update iPhone Tooling** for an
unsupported probe version). Pressing it starts the installation in place. It used to open
Advanced Settings at the `pymobiledevice3` row instead, and a person who pressed it was left on a
page that did not say what to do next (owner decision 2026-12-04: the press is the request, so it
installs). While it runs, the button reads **Installing…** and is disabled, the status line says
**Installing iPhone tooling…**, and a failure puts its reason where the explanation was, with
**Try Again**. When an older phone still has a working preview, the control action starts the
same installation without hiding that preview, and the status line's control half shows the
progress. `Pymobiledevice3ToolDidInstall` is emitted only after successful activation: a presented
pane waiting for tooling retries its selected device; a hidden pane does no work and resolves the
tool normally when presented again. Installation never grants input consent. The helper is a
fixed-size value-driven composition with no discovery, filesystem inspection or process work in
rendering.

Every device command gives pymobiledevice3 a mode-`0700`, Threading-owned runtime directory and
cache. A narrow `sitecustomize` adapter points pymobiledevice3's data-folder variable at that cache
without replacing `HOME`, touching an existing `~/.pymobiledevice3`, or inheriting user Python
packages. This matters for iOS 27: automatic preparation may download and cache the matching
Cryptex1 developer image, and a legacy directory left root-owned by an old sudo invocation must
not break the managed tool.

## Capability and preparation

For the exact selected hardware UDID, the bounded worker sets `PYMOBILEDEVICE3_UDID`, removes
inherited tunnel-selection overrides and uses the rootless macOS `--native` tunnel. It performs a
linear, fail-closed probe:

1. DisplayService `get-media-support-info` must return a nonzero `supportedFeatures` value. A zero
   value is **Media streaming unavailable** even when both service names exist.
2. Universal HID `list-connected` must contain the real main-touchscreen service id `257`.

Do not infer failure from the absence of legacy raw RSD service names. iOS 27 can execute these
concrete operations without advertising the names an older probe expected; that false inference
was the original reason control was incorrectly reported unavailable. Probe responses use the
ordinary 64-KiB command bound and are not retained. No response, device name or UDID enters UI copy
or diagnostics. Every command has a deadline and shares the pane's cancellable serial worker.
Hiding, switching, refreshing or terminating the pane cancels the probe, and only the one selected
visible device is examined.

If the direct probe fails, the control button offers **Prepare iPhone Control**. A Wi-Fi-only phone
fails preparation immediately with a cable/unlock instruction. Over USB, preparation runs
`mounter auto-mount --native` for the exact UDID with a five-minute deadline. That route uses the
ordinary personalized developer image on supported older releases and the matching Cryptex1 image
on iOS 27. It is deliberate user work because it can download a developer image and install it on
the phone; Threading never starts it merely because the pane appeared. After success the pane
re-probes the concrete operations. Already-prepared phones may still be controlled wirelessly.

## User input and consent

`SimulatorScreenView` is the design-system framebuffer component, not Simulator authority. The
physical pane leaves it unavailable until all of these are true:

- the exact selected hardware UDID is still visible and selected;
- the concrete DisplayService and main-touchscreen probes succeeded; and
- the user approved the warning sheet from that pane.

The grant lives only in that controller, is keyed by hardware UDID and is not persisted. Hiding
the pane, switching phones, closing it or ending the session revokes the grant and cancels any
in-flight input process. A denial is remembered so screen clicks cannot repeatedly pressure the
user; only pressing **Retry iPhone Control** clears it and presents the sheet again. Pairing, Mac
trust, developer mode, a healthy screenshot and a successful probe are never consent.

The pane supports clicks, drags and focused Mac keyboard input. The framebuffer converts the fitted, y-up AppKit
point into the phone's normalized y-down image space. The device adapter validates finite values
inside `0...1` and rounds them into Universal HID's `0...65535` coordinate space. After explicit
consent, a separate persistent `touch_session` opens the DisplayService authentication and HID
connection and registers a virtual keyboard surface. The pane stays noninteractive until its ready
acknowledgement. Drag down/move/up
phases are delivered while dragging, not replayed at mouse-up. Only adjacent unsent moves may
coalesce; tap and contact boundaries keep their ordering. The pending queue is capped at 32 and
overflow visibly revokes control rather than silently dropping a click. Each operation rechecks
the visible pane, exact device, grant and generation. A preview failure or a change of frame
shape (a rotation) also revokes control. A size change with the same shape does not, because
touches are normalized and the live and screenshot routes may deliver one screen at different
sizes; it still ends a recording, whose size is fixed. EOF/cancellation releases any held contact
and closes the session.

Keyboard characters are translated in the app to bounded USB HID usages, so typed text does not
become part of the helper's command protocol. The first slice covers the standard US printable
layout plus Return, Tab and Delete; unsupported composed or non-ASCII text is refused as a unit.
The screen must own keyboard focus, which a click into the preview establishes, and Command or
Control chords remain with macOS. The exact-device grant explicitly names typing and is revoked by
the same visibility and identity boundaries as touch.

The preview and input workers do not block each other. Hardware buttons, passcode or unlock automation, lock-screen interaction
and agent-driven physical-device input are absent. The latter requires its own separately reviewed
authority surface; a user grant to click in the pane must never become an agent grant implicitly.

## Persistence and host ownership

The tab kind and optional hardware UDID use panel document format 4. Restore is lazy: it constructs
the controller and selected identity without consulting hardware. The pane is a singleton per
session, matching the device-ownership rule of the Simulator pane. Production transport instances
are per pane, not shared by all of `DisplayPaneController`'s retained session tabs: closing a
hidden tab cannot close the currently presented tab's connections.

The body is deliberately host-only. Threading keeps exact device identity, trust/developer-service
truth, capture demand, input consent, normalized HID routing and transport teardown. Extensions may customize the
existing protected display-pane chrome, but cannot replace this authority surface or provide a
second capture/control route. The logs shortcut is also host-owned placement and identity routing;
the Device Logs plugin continues to own source discovery, streaming, filtering and history.

The agent description distinguishes user control from agent authority. There is no
physical-device agent input tool in this slice, so an agent cannot mistake presence of the tab or
the user's visible grant for authority to operate the phone.

## Verification

`PhysicalDeviceCatalogTests` owns filtering, ordering, identity validation and catalogue bounds.
`PhysicalDeviceLiveScreenTests` owns the live-video identity rule and proves a hosted test never
reaches CoreMediaIO; `RealDevicePaneTests` drives a scripted live stream through takeover,
retry, fallback, tooling-free preview and rotation.
`CabledIPhonePresenceTests` owns plug confirmation, the bounded retry schedule, unplug without a
question and the USB-only rule. `PaneHeaderIPhoneControlTests` owns the button's three states, its
one-press and which-phone paths, reuse of the pane's screen menu, Close iPhone, the secondary-click
menu, the plugged-in switch from both of its routes and the accessible names. The USB match itself was verified against a cabled phone, because hosted tests do not
watch the registry.
`PhysicalDeviceControlTests` owns exact-UDID screenshot backend selection and caching, direct
operation probes, tool-version refusal, media/touchscreen gates, preparation, coordinate
validation and exact tap/drag command mapping. `Pymobiledevice3InstallationTests` owns the managed
runtime cache boundary. `RealDevicePaneTests` owns lazy restore, singleton persistence, failure
containment, preparation, consent, real input dispatch, revocation and hidden-pane inactivity.
The `physical-iphone-pane` UI-evidence entry captures both system appearances in the real
conversation/window/display-panel shell.

The persistent stream slice must retain the same identity and grant boundary, then add a measured
lease lifecycle, latest-frame replacement, hard frame/byte budget and rotation coverage before it
can replace the screenshot fallback.

### November 19, 2026 live-video probe

On the USB iPhone 16 Pro (iOS 27.2.1), a probe and then a harness compiled around the production
`PhysicalDeviceLiveScreen.swift` measured 54.7–60.8 fps at 1206 × 2622 across five captures in
three processes. The first
frame arrived 1.3–3.2 s after a fresh process opened the device and 0.17–0.22 s after a reopen in
the same process. Back-to-back processes repeatedly saw no capture device for 12 s, and one waited
over 60 s; the cause, the phone reconnecting or sleeping, was not isolated. The app was not
relaunched for this probe, so live behaviour inside Threading still needs an on-device check.

### September 30, 2026 latency probe

Read-only captures on the connected iPhone 16 Pro measured CLI-per-frame times of 10.8583,
10.9139 and 7.7210 seconds (median 10.8583). Reusing a native DVT session took 9.9257 seconds for
the first frame, then 0.1655–0.1986 seconds for seven subsequent frames (median 0.16634). These
measure capture, not end-to-end touch latency. A readiness-only control probe on the same phone
measured a 4,300.4 ms cold session open including virtual-keyboard registration, then 0.16 ms
median / 0.31 ms maximum across 19 warm pipe round trips; no touch or key report was sent. This
isolates the remaining visible delay to the
screenshot preview rather than HID delivery. Cold connection remains slow; the ten-fps request cap
does not claim video smoothness and actual full-resolution capture remains about six fps on this
phone. `PhysicalDeviceSessionPipeTests` covers process reuse, cancellation, restart, reply bounds
and coordinate validation. `RealDevicePaneTests` covers live drag coalescing, ordered queued taps
and consent-bounded keyboard routing. `scripts/tests/test_physical_device_session.py` uses fake
transports to prove exact identity, keyboard press/release, and held-contact release on EOF,
cancellation and protocol failure. Live keyboard input and rotation still require hardware testing.
