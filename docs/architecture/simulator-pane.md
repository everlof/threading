# In-panel iOS Simulator

Threading adopts an iOS Simulator **device**, not another application's window. The selected
device is rendered inside the session's trailing display pane so an agent and a person share one
stable surface without launching Apple Simulator or Device Hub as the default workflow. The
public fallback is view-only; the default direct backend supplies live pixels and device-local
interaction without a Simulator.app window.

Part of the [CLAUDE.md](../../CLAUDE.md) index. Read
[`mcp-and-display.md`](mcp-and-display.md) for session routing and tab ownership and
[`design-system.md`](design-system.md) before changing the AppKit surface. Android emulators and
USB devices are workspace members too, behind the same seams; what differs for them is in
[`android-devices.md`](android-devices.md).

## Why this is not view reparenting

AppKit has no supported general operation that moves another process's `NSView` tree into this
process. A foreign window can be captured and input can be replayed to screen coordinates, but
that requires Screen Recording and Accessibility, inherits the other application's window state,
and becomes ambiguous across Spaces, scaling and occlusion. The existing Simulator Relay example
is intentionally proof of the generic extension remote-surface contract, not this product path.

The Claude-style route talks to CoreSimulator directly. A simulator can run headlessly; the
framebuffer belongs to the device service rather than to Simulator.app, and device HID is distinct
from global macOS input. Threading therefore owns the panel and adopts the device stream.

## Backend boundary

`SimulatorControlling` is the Foundation-only application capability consumed by UI and agent
tools. Its first implementation, `SimctlSimulatorControl`, uses Apple's public `xcrun simctl`
surface for:

- bounded iOS device discovery;
- boot-and-wait, with explicit boot ownership;
- application install and launch on one exact UDID;
- device-only PNG screenshots; and
- shutdown of a device Threading itself booted.

Every command runs outside main on one named serial queue, in its own process group, under a
deadline and caller cancellation. Output and device counts have named ceilings. Values crossing
the queue are `Sendable`, and an invalid CoreSimulator response is a typed failure rather than an
empty inventory. Screenshot fallback uses an explicit, unique file inside a private temporary
directory because current `simctl io screenshot` help documents `-` as stdout, but the command
treats it as a literal filename. Threading bounded-reads the PNG and removes the whole capture
directory on every success or failure path.

The pane does not overlap those public device transactions with its private framebuffer client.
Before an agent install/launch or public screenshot, it stops the current direct transport; after
the bounded command completes or fails, it establishes a fresh stream for the same live lease.
CoreSimulator otherwise can leave `simctl` waiting while the old helper remains connected but
receives no frames. This is one serialization rule owned by the pane, not a retry budget: while a
public transaction is in flight the pane opens no direct stream at all, whether for presentation,
Retry or an agent command on a hidden pane.

An agent screenshot of a **presented pane on a direct stream is not a public transaction.** It
answers from the next frame the stream decodes after the request (PNG-encoded off main) and leaves
the stream running. Tearing the helper down for every capture restarted it once per agent step, so
an agent that screenshots between taps kept the pane reconnecting and its next tap or element read
waiting on a handshake. Only when no live frame arrives within a second, or the pane is hidden or
on the fallback, does the capture take the public route above.

The public path is the fallback and lifecycle plane, not the intended live renderer. The direct
backend is a first-party signed helper using the CoreSimulator framebuffer and device HID seams:

```text
session / MCP tool
        ↓
Simulator workspace coordinator     identity, consent, leases, pane placement
        ↓
SimulatorControlling                public lifecycle and fallback screenshots
        ↓
first-party helper                  direct framebuffer + device HID
        ↓
CoreSimulator device                no Simulator.app window required
```

The helper speaks a versioned, length-bounded protocol over an inherited Unix socket. It opens no
listener and accepts no arbitrary executable or path command. It now travels in the first-party
Devices native plugin, which the release delivers on demand. The app accepts its exact path in a
development bundle or a managed installed version whose signed manifest matches this host. The
managed bundle receives strict recursive code validation; the helper's signing identity and team
are checked before launch in either case.
The resolved version path is used for the process, so an install symlink replacement cannot change
the executable after admission. Without Devices, the public screenshot fallback remains available
and Extensions Settings offers installation. The helper verifies its direct Threading parent and
Apple signatures before loading CoreSimulator and the active Xcode's SimulatorKit — under the
developer directory's `Library/PrivateFrameworks` before Xcode 27.2, in the bundle's
`Contents/SharedFrameworks` from 27.2 on; finding it in neither was every input and
accessibility call refusing with "The active Xcode does not include SimulatorKit". The hello
exchange binds the process to one exact UDID and refuses incompatible protocol or private API
versions. Extension companions do not gain this authority:
safe-extension sandboxing and ExtensionKit v1 remain unchanged.

The default live codec is real-time H.264 through VideoToolbox at 30 fps with two-second keyframes;
JPEG is negotiated as a compatibility fallback. The helper permits one unacknowledged frame and
one replaceable pending frame. A slow consumer therefore gets the newest state rather than a
queue, and a hidden tab stops its capture timer and drops an encode already in flight. Decode and
conversion stay off main. One decoder-owned serial queue orders frame submission, H.264
reconfiguration and teardown; teardown waits for asynchronous VideoToolbox callbacks before it
invalidates the session, so a stream stop cannot race an in-flight decode or strand its retained
frame context. The app admits at most four live helpers across all sessions, while the public
one-frame-per-second screenshot fallback remains available for unsupported Xcode versions.

### Shared-memory transport (prototype)

For the in-panel pane the helper and app are always on the same machine, so encoding video to move
pixels between two local processes is wasted work — the codec path's real cost is H.264's
inter-frame dependency (a dropped frame waits up to a keyframe interval) and the 30 fps
capture/decode pipeline, not the encode itself. The **shared-memory transport** removes the codec:
the app advertises `supportsSharedMemory` in the hello; when the device surface is BGRA the helper
maps a small pool of shared buffers (`SimulatorSharedMemoryProvider`), copies each captured surface
into a free buffer, and sends a `sharedFrameReady(bufferIndex:)` control message instead of an
encoded frame; the app maps them read-only (`SimulatorSharedMemoryConsumer`), builds a CGImage with
one `memcpy` and no decode, and answers `releaseSharedFrame(bufferIndex:)`. A `SimulatorSharedFrameRing`
tracks which buffers the app still holds so the helper only writes a free one and drops the capture
(latest-frame-wins) when the app is behind — the shared-memory analogue of the codec path's frame
window. The status tooltip names this **"Live shared memory"**; H.264/JPEG stay as the automatic fallback
(non-BGRA surface, or a peer that does not offer shared memory), and remain the transport a future
*remote* viewer would use, since shared memory is same-machine only. Wire protocol is v2, decoded
back-compatibly so a v1 peer stays on the codec path.

This is an honest prototype, not the finished design: it is shared memory with one bounded copy on
each side (no codec, no keyframe stalls), not literal IOSurface/mach zero-copy — that needs a
mach-capable channel the current inherited Unix socket cannot carry. The buffers are `mmap`ed temp
files (Swift cannot call the variadic `shm_open`) whose path prefix is exchanged over the
already-signature-verified socket; they are same-user readable, and the helper removes them on every
exit path (a SIGTERM/SIGINT handler breaks the read loop and a `defer` runs teardown, because the
client stops a stream with `process.terminate()`). Passing the buffers as inherited file descriptors
(closing the path-guess surface and the leak-on-SIGKILL window) and then true IOSurface/mach
zero-copy are the planned next increments. **Because this widens the direct-helper boundary
(`SimulatorHelperTrust`, this document's [Backend boundary](#backend-boundary)), it needs the trust
review completed before it ships.** Runtime-verified through the hidden compatibility probe, whose
report carries a null `codec` when the stream went through shared memory.

**The encoder must emit every frame before it is handed the next one.** The helper keeps exactly
one frame inside the encoder and captures again only when that frame's callback has returned.
VideoToolbox's hardware H.264 encoder defaults to frame reordering for the Main profile and
reports a frame delay of three, so left at its defaults it emits the IDR frame at once and then
holds the second frame waiting for lookahead that never comes. That shipped: every direct stream
delivered one picture and then idled, the pane kept showing it under a green "Live H.264" label,
and every process involved sat at zero CPU. The stream restarted around each install, launch and
screenshot, which advanced the picture by one frame and made it look intermittent. The encoder
session now disables frame reordering, sets a maximum frame delay of zero, and reads both back
after preparation; a session that would still hold frames is refused so codec negotiation falls
through to JPEG rather than adopting an encoder the one-frame-in-flight helper cannot drive.
`SimulatorFrameEncoderTests` drives the shipped encoder the way the helper does, one frame in
flight, and fails on the frame that never comes back.

**A visible stream that goes quiet is a failure, not a still screen.** The helper captures at a
fixed rate whenever the tab is visible, so silence means the helper, its encoder or the
framebuffer stopped. The ready state used to rest on the handshake alone, which is why a helper
hanging after one frame kept the live label indefinitely. `SimulatorFrameLivenessMonitor` gives a
visible stream four seconds to deliver a frame, re-armed by every decoded frame and disarmed by
hiding the tab; a stall ends the stream through the same path as a lost helper, so the pane shows
the reason, falls back to public screenshots and offers retry. The compatibility probe, the
opt-in live integration test and the release matrix all require two decoded frames in sequence
order rather than one, because one is exactly what a frozen stream produces. The client also
counts the frames it decoded itself and logs that beside the helper's own statistics, which only
arrive every few seconds of sent frames and never for a stream that froze early.

**A hidden pane gives its helper back.** Hiding a pane stops capture, but the helper is still a
process, three mapped frame buffers and one of the four budget slots. They used to be kept until the
tab closed, and switching sessions never closes a tab, so every session whose simulator tab had
been shown held a helper for the life of the app. Observed on 17 September 2026: four helpers
under one Threading, aged 54 minutes to 1.5 days, only the newest capturing, and any other pane
refused with "already has 4 live Simulator streams" into the one-frame-per-second fallback. A pane
now releases its transport once it has stayed hidden for fifteen seconds with no agent command
running; a glance elsewhere and back stays live, and showing it later reconnects. Agent tools still
address a hidden pane (its session need not be on screen), so input, element reads and element
screenshots open the transport on demand without asking for frames, and the grace restarts when
the last command ends. A failed on-demand open answers the command with its reason instead of
waiting out the handshake deadline.

**Stopping a stream returns its slot synchronously.** The slot used to come back only after the
helper's queued teardown finished and an actor hop ran, so a pane that stopped and at once reopened
(Retry, the reconnect after an install) was overtaken by its own reopen and, at a full budget,
refused by its own slot. `SimulatorHelperClient.stop()` now releases the reservation on the
caller's thread; the budget sits behind a lock for that reason. The teardown's own release is
idempotent.

### Frame geometry changes

Wire v4 adds `geometryChanged`. A helper stops capture when its native dimensions or screen UI
orientation change, releases any active contact on the ordered input queue, then emits the
typed event and closes. The pane invalidates input/inspection geometry and establishes one fresh
stream against the same device lease. The first confirmed new frame updates the workspace's aspect.
Generic failures still enter screenshot fallback; they are not retried in a loop. Helper teardown
closes input admission and releases any retained contact under the same lock as touch sends, so
an unwatched workspace can return its stream without leaving a held finger in the guest. A peer below v4
receives the earlier geometry failure and can Retry. This also applies to JPEG because the input
coordinate mapping belongs to the same negotiation. Auto follows the upright delivered frame;
it does not add a Rotate-device HID operation.

Real UIKit rotation on iOS 26.5 leaves the native IOSurface dimensions unchanged. The bridge reads
`screenProperties.uiOrientation` (1/2/3/4) rather than inferring orientation from size. An Xcode
that publishes no orientation (0) streams in native axes, exactly as helpers did before orientation
was read; refusing the stream there turned a missing selector into a pane with no direct input, and
a transient 0 mid-stream is not treated as a rotation. The capture loop runs only while frames are
wanted, so input and accessibility requests check the geometry too: a stream opened for an agent
behind a hidden pane otherwise mapped input through stale axes and refused every element read
without anything renegotiating. Shared
delivery rotates directly into its three mapped buffers; codecs reuse one oriented IOSurface.
The optional hello orientation metadata tags the displayed axes. Touch and drag inputs map back
to native digitizer axes, including a user point captured on a raw public fallback before a
recovered stream publishes different axes. A changed published axis cancels an outstanding
continuous contact, and touch generations prevent a cancelled authorization from injecting a
late down into a new gesture. A cancellation lifts the finger where the helper holds it, never at
the point it carries: a `(0, 0)` cancel used to jump the contact to a corner and fling a scroll
view. Closing the helper for a geometry change also closes input admission on the ordered input
queue, so a move already queued cannot press again before the stream ends.

Public `simctl` screenshots are the framebuffer in native axes. A fallback poll and a hidden pane's
agent screenshot are turned upright on a worker by the last orientation a helper confirmed
(`SimulatorUprightCapture`), so the pane, the agent's PNG and agent coordinates all share the
direct stream's axes; a user point on that picture still maps back through the orientation it was
drawn in.

UIKit application accessibility trees already use upright logical bounds. Some system-owned
portrait scenes over a landscape app use native bounds. Without a quarter turn both spaces share
one set of axes, so the tree is used as it is whatever its root covers (an iPad app in a
multitasking frame, a root with no frame). With one, the helper compares the whole root with the
two known full-display spaces within 2% (point sizes are not an exact division of every buffer:
375×812 points on 1080×2340 pixels), leaves an upright tree alone and converts native bounds once.
Unknown/partial landscape spaces are refused with their own explanation rather than guessed or
reported as a geometry change to retry. Orientation changing during a read also
returns an explicit retry. The live fixture tests landscape element targeting against actual
guest buttons, not only rectangle arithmetic.

## Device and session ownership

One Simulator workspace tab has one stable session-owned identity and an ordered collection of
exact-device members. The current admission limit is four members per workspace and four live
helpers app-wide. Adding an already-adopted UDID selects its existing member; adding a different
UDID retains the other members. Device members keep their controllers and leases through layout
and focus changes. Removing a member releases only its lease; closing the tab releases them all.

`SimulatorWorkspaceViewController` hosts one header row for its selected member and a bounded
`SimulatorWorkspaceCanvas`. The row is the device chooser, **+**, the layout chooser (only with two
or more members, and only while the header is at least 340 points wide), then the member's own
screenshot, recording and Device Logs buttons. A lone member keeps its options button and looks
like the single pane plus one **+**; the first version stacked a layout row and an "N Simulators"
chooser above it, said "1 Simulators", and truncated both choosers to a letter at 260 points.
Alone, the chooser switches the device as the single pane's did; beside peers it selects a member.
With several devices, each name band has its own chevron menu for device actions, including
**Remove … from Workspace**, and an **✕** over the screen's top-trailing corner that fades in while
the pointer is over the tile (`Design.Motion.quick`, so none under Reduce Motion), as a tab's close
button does. The ✕ is in the accessibility tree at all times, labelled with the device's name; the
name gives way to it in a narrow tile. Shared touch settings stay in the header's options menu. Layout
stays in the shared header chooser, or that options menu at narrow widths. The device's screen
context menu also offers removal; either route
selects the neighbour. The six hardware controls retain their full targets and wrap into rows as
width shrinks.

A member hugs its device: its screen view is constrained to the confirmed frame's aspect, as wide
as the cell allows, with the name in a fixed band above it and the status line directly under it.
The pixels are never letterboxed, so the status line cannot strand itself at the bottom of a tall
cell (the first renders showed it 400 points below a landscape screen), and the selected name's
plate cannot push its screen below its neighbours'. Beside peers the status line leads with what
needs attention and keeps the runtime for the name's tooltip, because a narrow tile truncated the
part that mattered. `SimulatorPaneRenderTests` asserts each of these.
Auto scores rows, columns and a grid from confirmed frame aspects and
the actual viewport, preferring the greatest minimum screen short side and retaining the current
arrangement on near ties. Portrait pairs normally sit beside each other; landscape pairs normally
stack. Row, Column, Grid and Focus are explicit persisted choices. Focus keeps only the selected
tile presented, while recordings and presenter windows remain independent stream owners. Keyboard
focus selects the originating device; layout is deferred during a continuous touch. A workspace
left hidden yields unwatched transports immediately, so its four grace-held helpers cannot block
the newly visible workspace. It never preempts a recording, presenter or running agent command.

Persistence retains tab identity, member identities/UDIDs, order, selection and layout. A one-device
Auto workspace still writes the legacy `simulatorDeviceID` representation and needs panel format 3;
a multi-device workspace or a manual layout writes `simulatorWorkspace` and requires format 5.
Legacy layouts restore as one-member workspaces. Validation refuses duplicate device/member IDs,
missing selections and membership above the named ceiling rather than partially restoring state.

A public transaction suspends every registered direct viewer of its exact UDID through
`SimulatorDeviceTransactions`, including viewers in other sessions. Nested transactions keep that
device suspended until the last completion; another device's streams are unaffected. Boot-lease
reference counting and framebuffer exclusion have the same device scope, but separate owners.
Install/launch and an agent's public screenshot take a transaction. The screenshot fallback's poll
does not: suspending the device's other direct viewers once a second reconnected them forever, so
the poll holds its last picture while another viewer streams that device directly and resumes when
it lets go.

The agent's panel brief (`PersistedPanel.signature`) names only the workspace's device IDs.
Selection and layout are the person's and agents never follow them, so clicking between devices
does not re-brief the agent.

Preparing a device returns `SimulatorDeviceLease`:

- `.user` means it was already booted and Threading must leave it running; and
- `.threading` means Threading booted it and may shut it down when the lease is deliberately
  released.

An agent process exiting is not a lease release. Archive, session deletion, explicit detach or app
quit may release after the coordinator's grace period. A user-adopted device is never shut down by
that cleanup. This distinction is a domain value because inferring ownership from current boot
state would eventually stop somebody's separately running device.

The lease also carries an opaque capability identity. If helper loss is followed by a failed
public screenshot, the pane has evidence that its device snapshot is stale. Retry refreshes that
capability through the shared lease manager before reconnecting. Existing panes can still release
their older capability identity, the reference count does not grow during refresh, and original
`.threading` boot ownership is preserved even if the refreshed catalogue now sees the device
running. This prevents both an endless stale-lease retry loop and ownership laundering.

## Agent route

The built-in **iOS Simulator** tool group is session-scoped. Its preferred sequence is:

1. `simulator_prepare` shows an exact device and reveals the stable workspace tab. Repeating a
   call changes nothing: only `beside: true` or `devices` (the whole workspace, in order, keeping
   the devices already shown) makes the workspace grow, and a new `device_id` otherwise takes the
   place of the device on its platform. Each result's `workspace` names what the call `added` and
   `removed`.
   With several members, every Simulator command requires `device_id`; omission is refused as
   ambiguous instead of following human focus. `panel_list_tabs` publishes the workspace's member
   UDIDs and selected member. Element refs remain scoped to the explicitly targeted device.
   For a new empty iOS test device, `create_name` asks the host to run `simctl create` on its bounded
   command worker. Optional `device_id` selects only an installed device's hardware/runtime profile;
   no data is cloned. Each creation is a mutation, so agents reuse the returned ID without
   `create_name` on subsequent calls. A failed preparation still reports the created ID for recovery.
   The host grants control only to the new ID returned by successful creation, retaining that grant
   across launches. Boot ownership, names, agent claims and shell-created devices are not proof of
   creation. Existing simulators and physical devices retain their explicit consent requirement.
2. The agent runs `xcodebuild` through its ordinary shell permission flow, using the returned UDID
   and a session-specific DerivedData directory.
3. `simulator_install_launch` installs the resulting `.app` and launches it in that same device.
4. `simulator_screenshot` reads the current pixels from that lease, from the live stream when the
   pane is showing one.
5. `simulator_tap`, `simulator_swipe`, `simulator_type_text` and `simulator_press_button` address
   that same visible lease with normalized coordinates and a closed, bounded input vocabulary.
6. `simulator_scenario` opens the installed app in a state the project declares, on every member at
   once, and steps a flow in place ([`simulator-scenarios.md`](simulator-scenarios.md)).

`xcodebuild` is deliberately not hidden inside a pre-approved MCP call. The MCP group makes the
in-app surface easy to discover and reuse; it does not broaden permission to execute an arbitrary
project build. While the built-in iOS Simulator group is enabled, server discovery text tells
agents to prefer `simulator_prepare` over launching Simulator/Device Hub directly. Disabling that
group removes both the tools and the preference guidance from discovery.

Read-only screenshots are available while the built-in group is enabled and the session's exact
lease is alive. Device HID on an existing device requires one explicit user decision per exact device. The question
attaches to the pane's window, or the presenter's; an agent tapping from a session that is not on
screen has a pane in no window, so the consent stands alone and the tool call waits for the
answer — without holding the main queue, which an app-modal prompt there did for 39 minutes on
2026-10-17 ([`design-system.md`](design-system.md)). **Approval is
durable across launches** — a granted UDID stays controllable without another sheet the next time
the app runs, because re-asking every relaunch was the app's most-repeated permission prompt and
taught nothing new each time; the grants are a bounded list of UDIDs in `PreferenceStore` (so a
hosted test writes a scratch suite, not the developer's own preferences). A **denial is
deliberately not persisted**: it is remembered only for the current launch so repeated gestures do
not turn the sheet into pressure, while a fresh launch asks cleanly rather than a stray dismissal
silencing the device forever. Pointer and keyboard interaction in the pane and all agent input
tools converge on that decision and the same live session. The screen component distinguishes a
ready input route from a recoverable preview: a click on a fallback frame is allowed to express the
intended tap and request one direct-stream reconnection, but the tap is held until the matching
direct session exists and consent succeeds. It is never replayed through global macOS coordinates
or sent over screenshot fallback. A denied gesture remains denied without another sheet; the
ordinary Control button is the only route that deliberately clears that decision — forgetting the
durable grant with it — and asks again, and enabling control there spends no device tap. Becoming
visible after the stream dropped while the pane was hidden reconnects the direct transport up
front, so a returning pane taps on the first click instead of spending it to reconnect. Input
otherwise fails closed whenever the lease, consent, device identity or stream generation no longer
matches. This control/recovery truth remains host-owned even though its button, status and screen
invitation use shared Design components.

An explicit input or element read performs one recovery before acting: refresh a known-stale lease
through the shared lease manager, or reconnect a fallback transport on the same exact device.
`simulator_prepare` also reconnects a fallback rather than returning only its cached lease.
Inspection does not request input consent, and recovery never clears a denial or substitutes a
different device. Input is never replayed after sending starts, because a failed acknowledgement
does not prove the guest missed the action. Persistent failures return to the agent without a loop.
This remains a host-only capability: extensions do not gain creation, input grants or recovery
authority. Creation uses the existing serial worker, process deadlines and 512-device catalogue
bound; a workspace holds at most four members and remembered grants stay bounded at 64 IDs.

A device with no `lastBootedAt` gets a five-minute first-boot deadline for the runtime's initial
data migration; ordinary restarts retain the two-minute deadline. The fresh-device integration
lane exposed the distinction on iOS 26.5: the old deadline expired during migration. An isolated
`bootstatus` probe progressed from LaunchServices to CoreLocation migration but exceeded five
minutes on the heavily loaded host too; a longer deadline alone does not establish recovery.
Waiting stays on the bounded command worker and does not change device identity or control consent.
Run the real creation/hidden-pane/inspection/input lane with
`TEST_RUNNER_THREADING_SIMULATOR_CREATION_INTEGRATION=1 scripts/test.sh fast -parallel-testing-enabled NO -only-testing:ThreadingTests/SimulatorCreationIntegrationTests`.
The test creates and deletes only its own fresh device and fails if a control dialog is requested.
On 2026-10-18 the 72 focused simulator tests passed. The opted-in real-device test reached the
five-minute boot deadline too, so creation-to-input verification remains blocked by runtime
startup on that host; its automatically granted device was removed successfully after the test.

A notched mouse wheel over the framebuffer becomes a short touch drag through the authorized direct
helper session. The pane bounds and coalesces wheel ticks while a drag or authorization is in
flight, then drains them without an authorization round trip per tick. SimulatorKit's direct
scroll HID packet acknowledged input on Xcode 26.5 but did not move iOS content; targeting its
mouse route restarted SpringBoard. Precise two-finger trackpad scrolling keeps the existing
continuous touch path. Annotation and inspector modes do not send either gesture to the device.

## Presentation and customization boundary

This is a durable host-only surface. Threading owns device identity, lease lifecycle, consent,
availability and error state, agent routing, tab persistence, and the direct-helper security
boundary. Those behaviours cannot be delegated to an extension without granting private device
authority and making session guarantees depend on third-party process uptime.

The on-demand Devices native plugin now supplies a separate, read-only **Simulator Snapshots**
pane. Through the public PluginKit service it can list up to 64 already running iOS Simulators
and capture a bounded PNG from one exact device. The host rechecks that the device is still
running and suspends direct viewers for the public `simctl` transaction. No plugin gains boot,
lease, input or direct-helper authority from this service. This is the first external-author
parity slice; the interactive Simulator workspace above remains host-owned.

Presentation still uses the shared host vocabulary from `Sources/Threading/UI/Design/`: the pane
header, tab chip, controls, status rows, placeholder and interactive screen surface are themed
components. A future public extension component may embed a semantic device status or explicit
remote surface, but it cannot replace the host-owned lifecycle or consent rules. The deliberate
host-only decision is recorded in `docs/extensions/CUSTOMIZATION_SURFACE_AUDIT.md`.

**A frame is a layer's contents, not a drawing.** `SimulatorScreenView` shows each frame as the
contents of a frame layer. It draws its overlays in a layer above, only when they change: focus,
inspector outlines, notes, touch marks and the recording ring. Redrawing every frame through
`NSImage` cost the main thread about 5 ms per full-size frame. As layer contents it costs
0.02–0.03 ms (`DeviceFramePresentationStressTests`, 1206 × 2622 into a 420 × 900 pane). A
same-size frame swaps the frame layer only, with no overlay redraw and no cursor-rect rebuild. A
live iPhone frame also carries its IOSurface, which the window server shows without a copy.
`draw(_:)` still paints everything for an offscreen render (`cacheDisplay`, snapshots), so the
rendered-state tests keep seeing the whole picture. `SimulatorScreenViewLayerTests` pins the
on-screen half, which no `cacheDisplay` render sees.

**The status line is quiet by default.** The device chip already names the device and a live
stream under granted control is the expected state, so the line then carries only the runtime, in
tertiary text. It adds a word only for something that needs the person — a permission hint,
"Connecting…", or **Disconnected** in `Design.Status.negative` on the screenshot fallback or a
failed control request. The transport (H.264, JPEG, shared memory) is a diagnostic and lives in
the tooltip. A green "Live" label was removed: it made the default state the loudest thing in the
pane, and it is what kept a frozen stream looking healthy.

A failed `simctl bootstatus` is reported as a device-specific start failure with Refresh and the
device chooser as recovery paths; its bounded stderr stays in the status tooltip. A previously
selected UDID missing from current discovery is called unavailable before the lease manager can
reuse a cached lease. Neither path guesses that a boot error means the device was deleted.

**An unavailable device replaces its framebuffer with recovery.** An exact `simctl` refusal
`Invalid device: <requested UDID>` becomes a typed unavailable-device error; generic boot and
capture errors do not imply deletion. The pane stops transport, clears both pane and presenter
pixels, and shows a `SimulatorRecoveryView` with Retry and Choose Simulator. Bounded technical
output remains in the tooltip. Retry and agent preparation revalidate the same lease through
discovery; a tab visibility change cannot revive a failed capability. The old lease retains its
identity and release ownership until recovery or explicit replacement. Choosing a device refreshes
the catalogue, replaces only that member, or selects the existing member if the device is already
in the workspace. No replacement is automatic.

Recovery extends the existing host-only lifecycle surface: themes style the Design component,
while Threading owns availability, exact-device choice, lease refresh and input authority. It
adds one lazy, fixed-size view per failed member (normally one, at most four in a workspace),
updated only on state changes. Chooser discovery uses the existing off-main, 512-device-bounded
catalogue once per explicit click; resize, frame callbacks and failed devices do not poll it.

**Scenarios open the app in states the project declares.** The workspace's Scenarios button, its
step band and `simulator_scenario` read `.threading/scenarios.json` from the session checkout and
drive every member through the same leases; starting the app is a public transaction, a step's link
is not. See [`simulator-scenarios.md`](simulator-scenarios.md).

**Annotations have an explicit mode and a one-note gesture.** Option-click (or the screen menu's
**Add Note Here**) pins a note through exactly the same bounded editor without enabling the
persistent annotation mode or emitting device HID. The persistent mode selects its toolbar button
(the browser's own `DesignSymbols.annotate`/`annotating` glyphs, so the two surfaces read alike),
claims a crosshair over the image, and shows a `PaneNoticeView` band between the toolbar and the
device saying what a click does, how a pin is removed and that Esc finishes, offering Clear All
once there are notes; its ✕ ends the mode (named "Stop Annotating" through `dismissTitle`). A
bordered Done button was tried first and its plate reached the band's edge, because a notice places
its edge-most control by the control's ink inset and a bordered button reports its title's. The band
**pushes** the device down; it replaced a floating "Annotating · Esc to finish" button pinned over
the device's top edge, which covered the status bar and read as part of the app under it. The band
is rebuilt only when Clear All becomes meaningful or stops being so. Escape cancels the editor
first, then exits the mode; focus returns to the device. A pin's own context menu edits or deletes
that one note in any mode. Palette/menu enable and disable commands share the toolbar's setter and accept user
shortcut overrides. Pending pins remain visible outside the mode, so quick notes can be sent.
Successful or queued delivery removes only exact acknowledged note values from the captured device's
store; failed sends and notes edited/added in flight survive. Notes are capped at twenty, and
modifier/pointer handling never discovers devices or rebuilds a growing view tree. These remain
host-owned actions and presentation, using the existing Design controls.

**Control changes screenshot capture to copy.** The presented pane observes modifier changes
without taking keyboard focus, updating the capture glyph, tooltip, accessibility title and
action together. The button freezes the chosen action at mouse-down. Right-click offers Copy,
Save and Save As…. Hidden/terminated panes remove the event monitor. Clipboard behavior remains
host-owned.

**The toolbar is grouped by what a control acts on**, and its glyphs are chosen against their
neighbours (`SimulatorPaneSymbols`): capture (camera, record), what draws over the device
(touches `hand.tap`, notes, element outlines `accessibility`), where it is shown (the presenter
window), then diagnostics (Device Logs in the bottom drawer), then the connection (control
`cursorarrow.click`, crossed out after a denial; Refresh).
The inspector was a viewfinder beside the camera and the control toggle was the tap glyph that now
means touches. Appearance is a `simctl` device setting and sits with the hardware buttons under the
screen, whose volume marks are `speaker.minus`/`speaker.plus` rather than two wave counts.

**The device has a context menu.** Right-click or Control-click on `SimulatorScreenView` asks the
pane for a `ThemedMenuPresenter` menu anchored at the pointer; VoiceOver's Show Menu reaches the
same menu. It is built on each open from current state — a fixed list of about fifteen rows, with
submenus for touch colour and size — and carries capture, recording, notes (Add Note Here at the
clicked point; send, copy, clear), Show Touches and Touch Style, Inspect Elements, and the presenter
window. Control-click was previously an ordinary tap; the device has no use for the modifier, and
it is the Mac's secondary click.

**Recording is shown where the eye is.** Recording has its own button rather than living in the
screenshot button's right-click menu, where starting one was undiscoverable and a running one was
visible only as that button's selected state and a word in the status line. While it runs, a
`SimulatorRecordingBadge` (red dot, `REC m:ss`) floats over the device's top centre and is itself
the stop control, the screen draws a ring in `Design.Status.negative`, the status line leads with
"Recording" in the same colour, and the record button becomes a selected stop glyph. All four
change in one method, `refreshRecordingPresentation`. Stopping shows "Saving…" until the file is
finalized. Closing the tab or switching device finishes the movie, which was previously left
unfinished and unplayable. A stream recording is also one of the viewers that keeps frames
flowing (below), so switching session no longer freezes the movie.

**Touch marks are proportional and styled.** `SimulatorTouchMarks` sizes every mark as a fraction
of the screen's short side (a medium contact is 5%, about a fingertip on an iPhone). Fixed point
radii made a finger in the movie — drawn at full framebuffer resolution — a third of the size it
was in the pane. `SimulatorTouchStyle` (colour from a fixed list, size, swipe trail) is one value
drawn by the pane, the presenter window and the recorder; its colours are fixed values in
`Design.SimulatorTouch`, with an edge of opposite polarity, because marks are drawn over device
content and burned into movies that outlive the theme (the accent is the one theme-derived choice,
resolved at draw time). `SimulatorTouchPreferences` stores the style and the live Show Touches
toggle through `PreferenceStore` as primitive keys and posts one notification, so every pane and
presenter redraws together.

**The presenter window mirrors; it does not own.** Screen-sharing tools share one window, and the
pane lives in the main window beside the conversation. `SimulatorPresenterWindowController` holds
the device alone, sized and aspect-locked to the frame, titled "Threading: ‹device›" so it is the
obvious row in a share picker. It is deliberately a titled, ordinary-level window with
`sharingType = .readOnly`: pickers list those, while frameless or panel-level windows are what they
tend to skip. Keep on Top is an explicit choice, since a picker captures an occluded window anyway.
The window has no lease, stream or consent of its own. The pane fans every frame, interaction state
and touch indicator out to it (`showFrame`, `setScreenInteraction`, `setTouchIndicators`), and the
mirror's gestures, typing and Simulator chords call the pane's own handlers, so input from either
window converges on one consented session; a consent sheet attaches to the presenter when that is
the key window. Notes and the inspector stay in the pane. Closing the tab closes the window; ⌘W in
the window closes only the window, because a nil-targeted Close Tab would otherwise walk past it to
the main window (the failure `DetachedPaneWindowController` documents).

**Stream demand follows viewers, not pane visibility.** `wantsFrames` is the pane being presented,
its presenter window being open, or a stream recording running. Hiding the pane releases frames
only when none of the others holds them; closing the presenter or finishing a recording is then
the last viewer leaving, which stops capture and starts the fifteen-second hidden-transport grace.
Fallback polling, agent screenshots from the live frame and reconnects after a public transaction
all ask the same question.

**Touch-inclusive video keeps the framebuffer's row order.** The recorder composites live frames
and touch marks in one bitmap, then draws that image directly into the H.264 writer's BGRA pixel
buffer. A second vertical transform at that copy step turned both the screen and its touch trail
upside down in saved movies. The recorder test decodes the finished movie and checks its top and
bottom pixels and a touch mark near the device top.

**Keyboard follows Apple Simulator.** The pane root is a `KeyEquivalentScopeView`, so chords apply
only while focus is inside the pane: ⇧⌘H Home, ⌘L Lock, ⇧⌘B Side Button, ⌘↑/⌘↓ volume and
⇧⌘A Toggle Appearance, taken from Simulator.app's own menus (`SimulatorPaneShortcuts`). A chord
presses the matching button, not the action beside it, so enabled state, consent and fail-closed
input stay one path. A focused pane claims its chords even while the button is disabled, so ⇧⌘B
never falls through to Browser mid-reconnect. Rotate, Shake, Siri and App Switcher have no route
in `SimulatorBridgeInput` and are absent until the helper can send them.

The enabled built-in tool group is the current agent preference: **Threading right panel**. Apple
Simulator / Device Hub is an explicit workflow fallback, not an automatic reaction to a
recoverable helper error; a failed backend stays in the panel with a reason and retry. A future
user-facing fallback setting may offer one visible "Open in Apple Simulator" action, but the app
never opens that external window silently.

## Delivery increments

1. **Control foundation:** typed device catalogue, bounded/cancellable simctl runner, lease
   ownership, install/launch/screenshot/release, and deterministic tests.
2. **Native pane:** persisted simulator tab, device chooser and state surface through Design,
   backed first by public screenshots and a fake live stream for deterministic tests.
3. **Agent tools:** one authored declaration per built-in, catalogue/discovery projection,
   session coordinator and structured results over the same lease as the pane.
4. **Direct helper:** versioned inherited-socket protocol, compatibility probe, framebuffer and
   HID, H.264/JPEG negotiation, signature policy, input consent and fallback state.
5. **Hardening:** multi-session stream budget, lifecycle grace, support diagnostics, performance
   spans, targeted real-shell evidence and the broad non-interactive gate.
6. **Dogfood and compatibility:** deterministic restart, helper-loss, stale-device, Xcode-refusal
   and device-switch recovery; a real agent-tool build/install/launch/inspect/input lane; and a
   hidden one-shot probe of the exact signed host/helper pair across selected Xcodes and runtimes.

Each increment ships as a coherent fallback-capable slice. The direct helper does not replace the
public lifecycle path, and the MCP tools do not create a second simulator state model beside the
pane. All six increments are implemented. Deterministic tests cover protocol compatibility,
framing bounds, 60 fps replacement pressure, hidden visibility, the four-stream budget, lease
grace and refresh, input routing, backend recovery, the encoder's immediate-output contract, the
liveness deadline, the probe's two-frame evidence and content-free support diagnostics.

`scripts/simulator_dogfood.sh` is the complete opt-in lane. For every selected Xcode it requires
an already-booted available iOS device, builds `ThreadingMobile` for the exact UDID, and drives the
shipping `AgentToolCoordinator` commands through one visible right-panel tab: prepare,
install/launch, screenshot, a normalized tap, and a harmless Home-button input. It then launches
the exact macOS app bundle in a pre-workspace, activation-prohibited probe that verifies the
embedded helper handshake and two decoded frames in sequence order using that Xcode's private
frameworks. The probe is read-only; it cannot
prepare, boot, install into or control a device.

The dogfood, connectivity-test and iOS UI-evidence runners take the same host-wide advisory
CoreSimulator lane before reading or driving a device. A second Threading worktree therefore
refuses immediately instead of cloning, rebooting or testing the adopted device midway through
another lane. The lock is held through cleanup and released by the kernel when the owning script
exits.

The runner also gives its own catalogue and fixture-cleanup `simctl` process groups explicit
deadlines. A CoreSimulator service that stops answering therefore produces failed evidence and a
released lane rather than an indefinitely wedged test process.

The runner records a versioned JSON matrix and requires Simulator/Device Hub to be absent before
and after the lane, so activating an existing GUI cannot masquerade as headless behavior. It also
requires the user-owned device to remain booted with the same `lastBootedAt`, catching both a final
shutdown and a hidden shutdown/reboot cycle. Cleanup terminates and uninstalls only a unique
dogfood mobile bundle. It never opens, boots or shuts down Apple Simulator:

```bash
scripts/simulator_dogfood.sh --udid <already-booted-udid>

scripts/simulator_dogfood.sh \
  --xcode /Applications/Xcode.app \
  --xcode /Applications/Xcode-beta.app

scripts/simulator_dogfood.sh \
  --app build/release/export/Threading.app \
  --require-notarized
```

`scripts/release.sh --simulator-matrix` applies the same lane to the exported Developer ID bundle;
with `--notarize`, it runs after stapling and requires Gatekeeper acceptance. A colon-separated
`THREADING_SIMULATOR_MATRIX_XCODES` selects the release matrix. The active Xcode is the default.
`scripts/ci.sh` also tests `ThreadingSimulatorKit` as one of the shipping protocol packages, so its
wire contract cannot be omitted from the ordinary non-interactive gate.
