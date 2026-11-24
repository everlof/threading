# Screen sharing as a companion of its own

> Status: **decision record** (2026-11-24). **Package now; wait on the rest.** Screen sharing has
> grown into a system that names almost nothing of Threading's, and it may be a product by itself:
> a companion, perhaps under another name, that Threading talks to. The owner decided the first
> step on 2026-11-24: its core becomes a package, `ThreadingScreenKit`, with Threading as its first
> host. A host of its own, where the door and the capture would live, the phone half, and a name
> are left open here, with what should reopen each.

Part of the [decisions index](README.md). The system itself is planned in
[screen sharing](../feature-drafts/screen-sharing.md#the-system), and the package in
[its package section](../feature-drafts/screen-sharing.md#the-package).

**The one-sentence version.** Draw the boundary where the compiler can hold it, and decide whether
anything lives on the other side of it once the system has been used.

---

## 1. The idea, in concrete cases

1. **A share that outlives Threading.** A share ends when Threading quits or installs an update,
   because the app holds the capture, the encoders and the sockets. A host of its own would keep a
   demo running through a relaunch.
2. **Screens for an agent that is not in Threading.** An agent in a plain terminal or another
   editor could look at a real phone, a Simulator or a window through the same view tool, if the
   screens were served by something other than Threading's panel.
3. **Sharing without Threading.** Someone who wants to show a phone or a Simulator at an address,
   and has no use for the chats.

## 2. What already points this way

- **The system is nearly free of Threading.** Screens, consumers, grants and the stream meet
  Threading at one point, that a screen belongs to a chat. The core imports system frameworks and
  `ThreadingRemoteKit`, and names the app in four places (the two device id types,
  `PreferenceStore` behind the control grants, and the protocol the server calls).
- **The address is already neutral.** `device.here` was chosen to describe device sharing
  generally, and viewer pages say **Shared with Threading** rather than carrying its name in the
  address.
- **There is precedent for a process that outlives the app.** `threading-ptyd` keeps a session's
  terminal alive across relaunches ([`pty-host.md`](../architecture/pty-host.md)).
- **Pictures already cross a process boundary.** The Simulator's frames reach the pane from a
  signed helper through a shared surface, so a pane fed by another process is a known shape.

## 3. Prior art

Not researched for this record. Showing a phone to another person is something video-call apps and
AirPlay receivers already do. A clip of the last moments with console lines beside it exists for
web pages as a browser extension. Whether anything gives a coding agent a view of a real phone, or
sends a real phone's last 30 seconds with its logs without an SDK in the app, was not checked.
Check it before deciding the product question; nothing below rests on it.

## 4. Analysis

**What a host of its own would buy:** cases 1 to 3 above, and a product that can be explained
without explaining Threading.

**What it would cost, largest first:**

- **The door.** A viewer gets in through Threading's Remote Access: pairing, accounts, Hosted
  Direct, guest shares and revocation, with the credentials in Threading's Keychain store. A
  second host needs a door too. Copying it duplicates the most security-sensitive code in the
  project, and sharing it turns the door itself into a shared component, which is a larger
  extraction than the screen core.
- **A second identity on the Mac.** Another app has its own permission grants, which the person
  gives again, and its own signing, notarization, updates and onboarding.
- **Capture.** The sources are panes today, and the capture sits behind each. A host without
  Threading's panel needs capture behind the seam without a pane, and Threading's pane then draws
  pictures another process took.
- **The phone half.** The viewer's stage, and the planned broadcast extension, live in Threading
  Remote. A product under another name needs a second iPhone app, or one app that serves both.
- **Focus.** Threading is not public yet, and the video path has not been measured on a real phone
  over Hosted Direct.

**The parts differ in how much they are worth alone.** Showing a screen to people is the crowded
part. The agent's view and the clip with logs are the distinctive ones, and they are worth most
where there is a chat and an agent to hand them to, which today is Threading.

## 5. Recommendation

1. **Package now.** Extract the core into `ThreadingScreenKit` in the plan's seam step. The
   compiler then holds the boundary, the tests run outside the hosted app, and a second host would
   link the same code. Decided by the owner on 2026-11-24.
2. **Wait for demand on a host of its own.** Nothing in the package step chooses between a
   background helper, a menu-bar app or staying inside Threading.
3. **Wait on the name and the product** until the system has had real use.

**Non-goals for now:** a second app target, a second door, moving capture out of the panes, a
second iPhone app, and moving the screen wire out of `ThreadingRemoteKit`.

**Reopen a host of its own if** shares ending because Threading quit or updated become a repeated
complaint, or an agent outside Threading needs the screens.

**Reopen the product if** people ask to share without wanting the chats, and only after phase 6
is in use, the video path is measured and the prior art in §3 is checked.
