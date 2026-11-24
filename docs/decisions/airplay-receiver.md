# Threading as an AirPlay receiver

> Status: **decision record** (2026-11-24). **Reject.** Making Threading a target in the iPhone's
> Screen Mirroring list would show a phone's screen without a cable and without any app on the
> phone. It would rest on a reverse-engineered, proprietary protocol whose only open
> implementations are GPL, and that Apple can change in any iOS update. The phone sending its own
> screen through a ReplayKit broadcast extension reaches the same goal on public API and is planned
> instead, as phase 5 of [screen sharing](../feature-drafts/screen-sharing.md#without-the-cable).

Part of the [decisions index](README.md).

**The one-sentence version.** The only thing AirPlay offers over a broadcast from Threading Remote
is that the phone needs no app, and that is not worth a protocol we would have to keep
re-deriving from someone else's reverse engineering.

---

## 1. User problem

1. **Showing a phone without the cable.** The iPhone pane's live video needs USB, because
   CoreMediaIO publishes a phone's screen only over a cable. Someone on the sofa, or with the phone
   in a stand across the desk, wants the same live picture.
2. **Passing that picture on.** Once the Mac has it, the share route (Simulator sharing, phases 3
   and 4) carries it to the owner's paired iPhone and later to other people.

## 2. What Threading already does

- **A phone on Wi-Fi is already shown**, as the pane's screenshot preview: about six frames a
  second, with Developer Mode and the developer disk image
  ([`physical-iphone-pane.md`](../architecture/physical-iphone-pane.md)). Every picture goes
  through `showFrame`, so it reaches the presenter, recordings and watching phones like the cable's.
- **The H.264 wire exists.** Phase 4 added `h264Key`/`h264Delta` frames and a byte-credit window,
  so a source that already produces H.264 needs no new wire.
- **Threading Remote is paired and holds a credential**, so a phone that runs it can reach the Mac
  without any new trust step.

## 3. Prior art

- **macOS's own AirPlay Receiver** (macOS 12 and later) shows a mirrored phone full screen in a
  system window. Its stream is not available to other apps. Capturing that window would need Screen
  Recording permission and would take over the Mac's display while it runs.
- **Apple publishes no receiver API.** AirPlay receivers are licensed to hardware makers. The
  commercial Mac receivers (AirServer, Reflector) implement the protocol themselves.
- **The open implementations** (UxPlay, RPiPlay, both descended from shairplay) are GPL-3.0. They
  include the FairPlay handshake that unlocks the mirroring stream's encryption key. Threading
  cannot include GPL code, so a receiver would mean writing that handshake again from their
  reverse engineering.

None of this was measured here; it is what the projects themselves publish.

## 4. Analysis

- **Fragility.** The handshake is Apple's private protocol. A change in iOS breaks every receiver
  until someone reverse-engineers it again, and Threading would be waiting on that.
- **Licensing and standing.** Only clean-room code could ship, and it would still implement a
  proprietary protocol against its owner's wishes, which is a poor footing for an app that wants
  to stay on good terms with App Store review for its iPhone half.
- **Privacy is no better.** Mirroring shows everything on the phone, notifications included, the
  same as a broadcast. The consent is iOS's Screen Mirroring sheet instead of its broadcast picker.
- **What it does buy:** no app on the phone. That matters for a stranger's phone, which is not
  Threading's case; the phones it shows are the developer's own test devices, which can run
  Threading Remote.

## 5. Recommendation

Reject. Build the broadcast extension instead (screen sharing, phase 5). Do not capture the system
receiver's window either.

**Reopen if** Apple publishes a receiver API for Mac apps, or if people repeatedly need to show a
phone they cannot install Threading Remote on, for example a customer's device in a support call.
