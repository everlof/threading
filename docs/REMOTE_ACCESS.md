# Remote access

Remote access mirrors Threading sessions and standalone project terminals to a browser or to the
native `ThreadingMobile` iOS app.
When a chat cannot resume because the Mac has paused writes after running out of storage, the
iPhone receives a storage error. This failure does not open a blocking desktop alert: the host
catalogue and already-running chats remain accessible. Freeing space and recovering persistence
are still required before a new agent can start.
It is an opt-in beta feature: open the dedicated **Settings → Remote Access** page on the Mac,
turn on **Remote Access**, and switch on the ways in you want. There is no connection *mode* any
more: a mode forced one choice between overlapping things, and a way in is one switch per network,
each stating who can reach it, who can see the traffic, what survives a restart, and whether it
works away from home.

- **This network** (`remoteAccessDoors`, `lan` by default) binds this Mac's own addresses on the
  networks it is attached to, one listener per address, each presenting this Mac's pinned
  certificate. The port is sticky, so a paired phone reconnects tomorrow without scanning again.
- **Through a VPN** is the same listener reached from a tunnel into that network, including UniFi
  Teleport and WireGuard. It follows **This network** and has no switch: a tunnel usually hands the
  phone an address inside the home network, which the LAN listener already answers.
- **Tailscale** (`remoteAccessTailscaleEnabled`, off by default) publishes Threading only inside the
  owner's tailnet. It is a listener on the address this Mac holds there, presenting the same pinned
  certificate as every other routable door, on the same sticky port
  (`RemoteTailscaleDoorImplementation.listenerDoor`). The iOS app therefore takes one code path
  everywhere: it pins what it scanned, whether it reaches this Mac on the Wi-Fi, over a VPN, or on
  the tailnet. Both of the addresses a tailnet hands out are bound, and this Mac's MagicDNS name is
  advertised beside them on the same port.
  - *Sub-option:* **Open in a browser on your tailnet** (`remoteAccessTailscaleServeEnabled`, off by
    default) runs `tailscale serve --bg --https=8443` against the loopback listener. It is a
    **browser convenience and not a way in**: what it buys is a publicly trusted certificate for
    the `*.ts.net` name, which is the only thing that stops a browser meeting a full-page
    interstitial against a pinned self-signed identity. It costs a public
    certificate-transparency entry naming this Mac and the tailnet, so the page says that beside
    the switch. **Serve's origin is never advertised to a phone**: it is terminated by a
    certificate this Mac does not hold, and a phone told to pin it would fail at the next renewal.
- **Hosted Direct** is offered on every channel. After the person chooses **Enable Hosted
  Access**, the Mac creates a private installation secret and enrolls; no Apple sign-in is required. It
  uses Threading's service for enrollment, ICE signaling and TURN fallback. Ordinary traffic goes
  directly between iPhone and Mac whenever ICE succeeds. Local and internal builds use the same
  accountless production path. Only explicitly selected loopback authentication or the isolated
  development service uses the separate development-authentication routes.
- **Relay is gone.** The Cloudflare Quick Tunnel's address changed every launch, which is fatal to
  "pair once, reconnect tomorrow", and a third party terminated its TLS. Nothing starts it, nothing
  advertises it, and `cloudflared` is no longer a dependency of anything. It was the only public
  origin Threading had, so public guest links went with it; see
  [Pair an iPhone](#pair-an-iphone). `RemoteHostEndpointKind.relay` stays on the wire as
  decodable vocabulary, because an installed phone holds records that carry it.
  The one tunnel Threading starts now is unrelated to Remote Access: Linked Workrooms may publish
  its participant-only portal while a room is open to a named person
  ([`workroom-participant-tunnel.md`](decisions/workroom-participant-tunnel.md)).

Because every way in is bound separately, "tailnet only" and "this network only" are both
expressible, which is the guarantee behind *publishes Threading only inside the owner's tailnet*: a
person who chose the tailnet for its privacy is not also listening on hotel Wi-Fi.

All transports terminate at the same loopback server, protocol and authorization checks. A transport
changes who can route packets to Threading; it never expands what a bearer may do.

**The wire policy is now always `privateOnly`.** `RemoteHostConnectionPolicy` stays on the wire
because an old phone decodes it and maps anything it does not understand to `privateOnly` as well;
`relayOnly` and `preferPrivate` are never sent again.

**The settings screen's shape.** The page's switch and its state are in the fixed header: a
`ThemedStatusBadge` with the connection's title (`RemoteConnectionStatusPresentation.badge`), and,
only when that title is not good news, its sentence at the top of the page. Each way in is one
`SettingsUI.feature` row in one card — an icon tile, its name and promise, a badge with its state
(`RemoteDoorStatus.badge`), its "?" and its switch — and its facts and finer switches fold out
beneath it (`SettingsFeatureView`). A way in whose badge turns to caution opens itself and closes
again once it works, unless the person closed it (`followAttention`). Folded detail leaves the view
tree, so the settings search opens the row that holds a catalogue entry rather than scrolling to a
hidden view. Hosted Direct is the same kind of row, without a switch — removing it revokes every
paired iPhone's hosted access, which turning it back on does not undo — and its states, account
link and actions come from `RemoteHostedPresentation`. Availability, notifications, sharing, paired
devices and Face ID approvals follow as ordinary rows; the identity operations are the last card,
one action row each, the reset in the negative ink.

**The settings screen's copy rules.** A way in is never presented without its four lines; a way in
whose four lines are embarrassing is one to fix or remove, not to describe vaguely. A state is a
badge in a word or two; a value is a fact of its own — an address and a port, or the specific
reason there is none — and never a mood, and no label joins two of them with "·"
([design-system.md](architecture/design-system.md), "One fact per label"). A reason and its remedy
live in the row of the way in that failed, as a fact and the line under it, not in a row somewhere
else on the page. Nothing claims to be reachable on the strength of a firewall reading: the Mac
cannot observe whether an incoming connection was allowed, because a probe from this Mac to its
own LAN address is local traffic the Application Firewall does not filter, so a bound address
behind a suspect firewall is badged *May be blocked*, with the address and the fix in one fact.

**Certificate management is on the page.** `RemoteIdentityCardPresentation` prints the
26-character pairing code of the certificate the routable ways in present, offers **Prepare
Rotation** and **Activate Rotation** as two steps, and puts **Reset Identity…** behind a
confirmation that says plainly that every paired device has to scan again. Rotation is announced
over the pinned channel, so a device that has connected since the announcement follows the switch
with nothing to do; a reset is the answer for a lost or unreadable key, not the ordinary way to
change certificates.

**One migration, and then the mode is gone.** `remoteAccessConnectionMode`,
`remoteAccessAllowsOwnerRelayFallback` and `remoteAccessKeepsRelayReady` are no longer settings:
`AppSettings.migrateRemoteAccessConnectionMode()` reads the three raw defaults keys once, carries a
stored `tailscale` or `tailscaleAndRelay` over to the tailnet switch, and then deletes them. `relay`
carries nothing and lands on the shipped default, `This network`. The marker
(`didMigrateRemoteAccessDoors`) is written last, so an interrupted migration re-runs and a second
run finds nothing to carry.

**Retiring Serve as a route is what breaks an old phone.** An old client under `privateOnly`
filters to `kind == "tailscale"`, and that endpoint is now `https://100.x:<port>` with a
certificate it cannot pin, so it fails TLS rather than connecting. The phone update carrying
pinning has to be installed before this reaches anyone; here it already is. **Tailnet ACL rules
written against port 8443 were written for Serve.** The way in is the listener's own port, `8760`
by default, so a rule that restricts Threading has to name that one; nothing about ACL enforcement
itself changed, because Tailscale filters packets between nodes whatever port they are on.

### A sleeping Mac answers no way in

Not the LAN listener, not the tailnet address, not Threading Direct: a Mac asleep runs none of them,
and only a phone on the same network can wake it, through a sleep proxy (the **This network**
panel's wake line). So every way in that works away from home answers its fourth question "yes,
while this Mac is awake", and the Tailscale and Threading Direct promises say "while it is awake".

That alone does not tell a person *when* their Mac is not awake, which is what they need before
relying on it from away. On 2026-09-17 an owner reached their MacBook over Tailscale reliably and
over Threading Direct only sometimes, and the explanation was not only the transport: `pmset -g custom` said
**never** on the adapter and `sleep 1` on battery, and each Claude session was holding
`caffeinate -i -t 300` while it worked. Plugged in or busy, it was awake; idle on battery, it was
not. (Threading Direct also had the dead control socket described under
[Hosted service](#hosted-service), which made it fail while awake too.)

So the **Availability** card carries a **Keep this Mac awake** choice and, beside it under the
row's title, a sleep line read from `pmset -g custom` each time the page appears
(`RemoteSleepFacts`, `RemoteDoorStatus.sleep(_:keepAwake:)`).

**Keep this Mac awake** (`remoteAccessKeepAwake`, `RemoteAccessKeepAwake`) is **Off**, **Plugged
in** or **Always**, and Off by default because it changes the Mac's power use. While Remote Access
is active — from `start()` until it stops or fails, the same window its process activity covers —
`RemoteAccessKeepAwakeInhibitor` holds a `PreventUserIdleSystemSleep` assertion (what
`caffeinate -i` holds, named "Threading is keeping this Mac reachable for Remote Access" in
`pmset -g assertions`) when the choice says so for the power source in use. **Plugged in** reads the
providing source from IOKit and is told when it changes, so unplugging hands idle sleep back to
macOS at once and plugging in takes it again; a source macOS will not name counts as battery.
**Always** holds on battery too and says it costs charge. Changing the choice takes effect without
restarting Remote Access, and with Remote Access off nothing is held and nothing is watched. It
reuses `SystemIdleSleepAssertion`, the boundary the agent-turn inhibitor owns, with its own reason.

What it does not do is stated beside it, because each is a way a person could still find the Mac
asleep: the display still sleeps, and closing a laptop's lid (without an external display),
choosing Sleep, a critical battery or heat still put it to sleep. It cannot wake a Mac that is
already asleep, and it does nothing while Threading is not running. It is catalogue-only rather
than owner-mutable: a phone can reach this Mac only while it is already awake, so the setting a
phone would want to change is the one it cannot use.

A background dark wake may briefly refresh the iPhone's chat list before the Mac sleeps again.
The list therefore does not prove that the Mac can open a chat now. A session greeting timeout
asks the person to check that the Mac is awake and Threading is running, and to open a closed lid;
the timeout itself does not prove that a connection was accepted or that sleep was the cause.

The sleep line resolves the settings and the choice together, and every remedy names the control
above it rather than a System Settings pane, so a person can have their Mac reachable for as long
as Remote Access is on without changing how it sleeps the rest of the time:

- **Off, sleeps on battery only**: "On battery this Mac goes to sleep after 5 minutes idle, and a
  phone away from home cannot reach it while it sleeps." with "Plugged in, it stays awake. Choose
  “Always” above to keep it awake on battery too." Neutral: it is a trade either way.
- **Off, sleeps plugged in too**: the idle time, "even plugged in" on a laptop, and "Choose
  “Plugged in” above…", as an attention line, because this is the setting to change before relying
  on a way in from away.
- **Plugged in, on a laptop that sleeps on battery**: what is kept awake and what is still left, with
  "Choose “Always” above…".
- **Always**, or either choice on a Mac with no battery: a ready line; on a laptop, the battery cost
  and the lid. "Always" does not wait for `pmset`, since Threading keeps that promise itself.
- **Never sleeps on its own**: a ready line, plus the lid on a laptop.
- **Could not be read**: the one thing that is always true, never "does not sleep".

The idle time is the larger of `sleep` and `displaysleep`, and never when either is zero: `powerd`
holds "Prevent sleep while display is on", so `sleep 1` beside `displaysleep 5` sleeps after five
minutes. The line is a fact rather than a way in's status, so it lives on the card every way in
shares instead of being repeated in each panel. `RemoteSleepFactsTests` pins the reading (from that
MacBook's verbatim output) and every sentence; `RemoteAccessKeepAwakeTests` pins which choice holds
on which source and that the assertion follows Remote Access, the choice and the power source in
both directions; the render tests pin that the choice and the line share a row and that choosing
rewrites the line.

## Pair an iPhone

1. Keep Threading running on the Mac.
2. **This network** is on by default, so a phone on the same Wi-Fi needs nothing else.
   Choose **Enable Hosted Access** to let **Hosted Direct** connect across networks without
   another installed service or an account; the Mac must be awake and online. **Tailscale** remains
   an optional private way in, and its row opens to name a setup problem and its fix.
3. In Threading on the iPhone, choose **Pair a Mac** and scan the QR code shown on the page.

The iPhone checks the scanned or pasted link against its current network path. When the link
names a private address and the phone is on cellular without Wi-Fi, the pairing screen explains
that the phone needs Wi-Fi on the Mac's network or a VPN that reaches it. This is guidance rather
than a pairing block: a VPN over cellular may already provide a valid route. A LAN-only code
still cannot pair over ordinary cellular service; wait for Hosted Direct to show Ready and scan
the hosted code instead.

**A reason never lives only in a readiness row.** `TailscaleReadinessIssue` carries the failure
stated as a fact, the remedy, the readiness row it belongs to (or `nil` for the Serve-only ones),
and the title of the page that fixes it. Before that, the pairing panel said only "Private
connection unavailable" while "Enable Tailscale Serve for this tailnet" sat three rows above it.
The panel now reads a *way in* rather than a transport (`RemotePairingCardState.resolve(wayIn:)`,
fed by `mostAdvanced(of:)`), so what it shows is the door's own status, which already carries
the fact and its remedy as words. Serve's failures reach the sub-option's row instead, with the
admin-console button beside them: a browser convenience is not what a pairing code waits for.

**The tailnet way in's readiness is two CLI facts and one listener fact.**
`RemoteTailnetReadinessPresentation.resolve` builds three rows: Tailscale installed, signed in and
running, and this Mac's tailnet address. The first two come from `tailscale status --json`
(`TailscaleHostFacts`), which is the only way to tell "not installed" from "signed out" from "not
running" and is also where the MagicDNS name comes from; the third is what `RemoteListenerSet`
bound. **A bound door outranks the probe**: an address in `100.64.0.0/10` on a `utun` exists only
because `tailscaled` is installed, signed in and running, so a probe that could not answer leaves
the rows waiting rather than accusing the Mac of anything. The probe is one short-lived child
process with a deadline, run when the way in is switched on and when the page appears, never on a
timer.

**Coming up is a state with a fact in it.** The door says `Binding to this Mac’s tailnet address…`
while its listeners are coming up, and the status row, the readiness row and the pairing panel all
show that same sentence. Serve's own wait is separate and longer:
`TailscaleReadiness.startupStatement` says what command is in flight, and the publish stage gets a
90-second ceiling (`RemoteTailscaleDefaults.publishTimeoutSeconds`) because a tailnet's *first*
certificate issuance was measured at close to a minute, and the twelve seconds every other command
gets had the app killing Serve and reporting a failure while it was still coming up.

The hosted QR carries two independent scopes in its URL fragment: a temporary rendezvous-only
credential that can form an encrypted ICE/TURN route to this Mac, and the existing one-time owner
bootstrap that must still be redeemed by the loopback remote server. The Mac exchanges the
bootstrap for a unique 256-bit, device-bound owner credential, rotates the code, issues the
phone's durable hosted credential, and revokes the temporary pairing route. A QR code for a bound
door redeems the same owner bootstrap over that door. The Mac stores the device record in the
data-protection Keychain when the build can access it and iOS stores the paired host and its
credentials in its Keychain. A Mac build without a usable Keychain access group falls back to the
login Keychain and says so in
Settings. Pairing therefore survives a Threading restart and also survives turning Remote Access
off and back on. Settings
lists each paired owner device with an explicit **Revoke** action; **Reset Everything** also
deletes the Mac-side owner credentials. A browser owner pairing deliberately remains tab-scoped.
On iOS, a locked background launch defers reading pairings until unlock or foreground activation.
Temporary Keychain failures recover without restarting or pairing again. Until the read succeeds,
the app shows credential recovery with Retry, preserves the selected Mac and widget association,
and refuses replacement pairing. A corrupt store remains protected and unavailable.

**The phone's device id is kept in the Keychain too** (`RemoteDeviceIdentity`, service
`codes.threading.mobile.device-identity`, readable after first unlock and never synced). Every
credential a Mac holds for the phone is bound to it, and it lived in UserDefaults, which deleting
the app removes while the Keychain keeps the paired records — so a reinstalled phone came back
with every pairing and a new id, and each Mac refused it ("bad token") until it was paired again.
An id already in UserDefaults moves to the Keychain the first time, and UserDefaults keeps a copy.
A Keychain that cannot be read yet (before the first unlock) is never written over: the process
uses the UserDefaults copy for now and asks again, so the id a reinstall depends on cannot be
replaced by one minted while the phone was locked.

**Both items live in the App Group's Keychain group** (`group.codes.threading.mobile`,
`RemoteAppGroup` in ThreadingRemoteKit), so the broadcast extension reads the app's pairing and
device id instead of holding a credential of its own, and the Mac's revocation ends a broadcast
too. On iOS an App Group is a Keychain access group every target in it can read; the app's own
group, where every build before 2026-12-05 wrote, is readable by the app alone. Each item moves on
its first read (`MobileSharedKeychainItem`): the read asks the shared group first and, only when
the item is not there, looks in the app's own, copies what it finds into the shared group, reads
the copy back, and deletes the original only once the copy holds the same bytes. A step that
fails leaves the original in place and in use, and the next launch tries again. An error from
either group is never "not there", so a locked phone neither loses its pairings nor mints an id.
Writes go to the shared group only, with the same accessibility as before. An older build still
finds both items after the move, because a query that names no group searches every group the
app is in. The paired Macs move
inside the restoring read, which keeps writes closed until it validates; the device id moves under
its own lock, settled beside that read and off the main actor. A copy that differs from the
shared one is left where it is: it is older than the app's last write and nothing reads it. An
extension decodes the paired Macs with `RemoteSharedPairing`, which reads the address, bearer,
LAN doors and pins and ignores the hosted credential's WebRTC types, and it never writes either
item.

**The owner links a Mac from the iPhone** (Settings → Threading Account, signed in with
Apple). Over their existing owner connection the iPhone asks the Mac for a link code
(`POST /api/hosted-link-code`, owner devices only); the Mac's host credential gets a one-use,
five-minute code from the hosted service, and the iPhone links the Mac with that code and its
account session. The Mac's installation secret never leaves it, and the Mac never signs in with
Apple, which a Developer ID app cannot (`MobileAccount`, `RemoteAccessCoordinator.issueHostedLinkCode`).
The Mac learns it is linked by asking the service with its own installation session, which lists
the one host it may act on: Settings → Remote Access says **Ready · linked to your Threading
account** and offers **Unlink**, which takes it out of the account while every paired device keeps
working. Removing Hosted Direct access on a linked Mac takes it out of the account as well — the
service revokes the host with the installation identity rather than leaving the account a Mac
that can never come back.

**The Mac's identity travels through iCloud Keychain, not through the service.** A phone that
reaches a Mac through a claim has no QR code, and the code is what pins the Mac: without a pin,
whoever relays the tunnel could stand in for it. So while signed in, a phone shares the fingerprint
of each Mac it verified — by scanning, or by a shared fingerprint verified the same way — as a
synchronizable Keychain item (`MobileMacIdentitySync`), on every save of its paired records so a
replaced certificate travels too. Another iPhone signed in to the same Apple Account reads it and
adds the Mac from Settings → Threading Account: the service issues a device credential
and a claim, and the ordinary hosted pairing runs with the claim in place of the code and the
synced fingerprint as its pin. The Threading service therefore never vouches for a Mac's identity.
Without iCloud Keychain the new phone scans the Mac's code once. A Linked Workroom membership held
through the account vouches the same way, for the person's own devices: its pairing was pinned by
the invitation's code, and since a Mac never sends its fingerprint to a guest, the phone reads the
whole fingerprint from one more TLS handshake through the pairing tunnel, checked against that pin
and closed before any request (`MobileMacIdentityProbe`, five seconds; without it the pairing still
works and the record simply does not vouch).

**A device signed into the Mac's owner account pairs without a code** once the Mac is linked to
that account (`Service/ThreadingControlPlane/README.md`, "Linking a Mac to its owner's account").
The device asks the hosted service for an owner claim for this Mac and presents it to the Mac's
ordinary acceptance route as its bearer. The Mac never trusts the claim itself: it redeems it with
its own host credential (`RemoteAccessCoordinator.redeemOwnerClaim`), and the service accepts it
once, within two minutes, only for the device it names and only while that account owns the Mac.
The device is then an owner device exactly as a scanned code makes one — listed in Settings and
revoked there — except that the pairing code is not rotated, because nothing was photographed.
Only the app may redeem a claim; a browser tab never becomes an owner device through an account,
and a claim never falls through to the pairing-code path. Linking is what extends this trust:
unlinking the Mac, or deleting the account, ends every claim at once.

**A Linked Workroom person signs in to accept, and then reaches the Mac on every device signed
into that account.** Through the hosted service, **Invite to App…** registers an invitation for
the person (`POST /v1/hosts/{h}/member-invitations`) and shows its code: a `HostedMemberInvitation`,
`THREADING://PAIR#…` at payload version 3, carrying the code, the Mac's name and its identity pin
but no credential, so it is delivery and not access. The person opens it, signs in with Apple, and
claims it with their account session, which binds that account to the Mac's person at the service;
the Mac need not be awake for that, and the invitation works for seven days. A device of that
account then gets its own device credential and a `th_member_` claim from the service and presents
the claim to the ordinary acceptance route, exactly as an owner device presents an owner claim. The
Mac redeems it with its host credential (`RemoteAccessCoordinator.redeemMemberClaim`), which names
the person and the account as a per-host identifier (`wm_…`) — never the account itself, so two
Macs cannot match up a person — and admits the device only for a person it invited and only for the
one account it admitted before (`ControllerStore.bindWorkroomAccount`, a `workroomAccount` record in
`mailbox.db`). Each device is a member of the person's one `account-<person>` guest share; a device
that comes back keeps its member id with a new token. On the iPhone the record keeps the
account-issued credential as its hosted credential (`PairedRemoteHost.accountID`, device id
`RemoteDeviceIdentity.current`), never asks the Mac for one, renews it through the account a day
before it expires — before preparing a hosted route too, since the tunnel is its only way in — and
gives it back to the service when the membership is left. Signing out of the account leaves every
membership it holds on that iPhone. Another device of the account adds the Mac from Settings →
Account → Threading Account where the Mac's identity arrived through iCloud Keychain, or by opening
the same invitation, whose claim answers again for the account that made it. Sign Out and Remove end the binding here, the
devices, and the binding at the service, which revokes every credential that account holds for
the Mac; when the hosted service becomes ready, and whenever Settings ▸ Workrooms opens, the Mac
compares its bindings with the service's (`reconcileWorkroomMembers`) and settles each difference
its own way. Older Macs never see a `th_member_` bearer they could misread, and an older iPhone
refuses a version 3 link as invalid rather than spending it.

Any number of named iPhones and iPads can be paired with the same Mac. They use independent
device-bound credentials, can connect at the same time, and appear separately in Sharing and
diagnostics; revoking one does not disturb the others.

Those devices can also participate in the same session at once. Input control is a live,
per-session choice rather than something fixed when the chat starts:

- **Collaborative** lets every participant with reply access send. Native prompts and the
  iPhone/browser terminal composers still submit atomically, so two drafts cannot splice into
  one prompt or terminal line.
- **Focused** names one controlling person. Everyone else can continue watching and editing a
  private draft, but Send, raw terminal keys, paste, drop, mouse reporting and remote PTY writes
  are rejected at the Mac until control is handed over. The current controller or the owner can
  hand off; the owner can always reclaim or return the session to Collaborative.

Choose the default for newly shared sessions under **Settings → Remote Access → New shared
chats**. The owner can switch the current session from its **Sharing** pane; iPhone and browser
controls expose the actions each signed-in person is allowed to take. Ownership is per person,
not per socket: two paired owner devices share the owner's authority, and two tabs belonging to
one accepted member share that member's turn. Closing one tab therefore does not release their
control. If a guest controller's last connection disappears, Threading holds the turn for 30
seconds so an ordinary route change or Tailscale reconnect does not steal it, then returns it to
the owner. Revoking that member returns it immediately.

A watcher can choose **Request control**. That is the same human-only attention path as the
explicit **@** action: it sends no prompt and no terminal bytes, and the current controller's
independent **Requests for my input** notification preference decides whether it also becomes a
push. Mode changes and handoffs themselves are quiet live collaboration events, not new push
categories. Focused mode does not attempt to recognize questions drawn by a Claude Code or Codex
TUI; only structured Native questions/permissions and explicit human requests can create the
corresponding notifications.

An owner pairing is stored as one logical Mac identity, not as one hostname. For the read-only
catalogue request, iOS starts a constant-size race: its durable hosted ICE/TURN credential and at
most four private-network lanes. LAN and VPN each keep one sequential lane; Tailscale gets up to
two so its IPv4 and IPv6 doors can start together, with later tailnet names continuing in those
lanes. The first valid `/api/me` response wins and cancels every other lane. A failed fast route
does not suppress a slower success. One advertised door and its sticky port range always stay in
one lane; a door that answers ends the rest of its port walk, and so does one whose address nothing
was reachable at. The concurrency ceiling does not grow with endpoint or port count. Mutations deliberately keep
the established sequential failover and one idempotency key; racing operations with side effects
would make the transport optimization part of mutation semantics.

**Attempts are ordered by what each one is evidence about, in three waves.** The first wave is one
address per route — the leading address of each admitted kind, in the policy's own deterministic
order. The second is the Mac's other addresses on a route already represented. The third is the
sticky-port range, and it is carried by one address per route rather than by each of them, because
ten ports answer "which port did this Mac's listener take" and that answer does not change between
two addresses of the same Mac. A discovered address leads its route and carries its range, since it
is where the Mac is now. This is the 2026-08-21 defect: a Mac advertising two `lan` addresses
produced twenty attempts before any other route was tried once, and the phone reached the tailnet
address that was working at attempt 22 of 23, ninety seconds in.

**The read-only walk has a ceiling.** `RemoteRouteWalkBudget` gives a route's own address four
seconds, a guessed port two, and the whole walk twelve. The per-address choice is based on the
complete race, not the size of one lane: splitting one Tailscale door into a lane of its own must
not silently restore the ordinary twenty-second request timeout while other routes are racing.
At twelve seconds the race is cancelled before the caller receives the ordinary named transport
failure. Recovery may then start a fresh generation with one owner. The former behavior let the
old race continue beside recovery; the new generation necessarily discarded an otherwise valid
late success, which is the 2026-08-24 defect. A race of exactly one candidate has no short ceiling
and keeps the ordinary request timeout, because there is no other route to get on with. Mutations
keep their sequential failover and their longer per-attempt timeout; they gain the wave ordering
but no ceiling, since abandoning an operation with side effects is not the same trade as
abandoning a read.

**A sequential walk starts from the route that answered last, prepares the hosted tunnel only
when it reaches it, and replays a lost response only on its last attempt.** The wave order above
ranks a stable address above the one in use, which is right for a race and wrong for a walk: after
the 2026-09-06 relaunch, notification registration tried a Tailscale address that refused, then
two LAN addresses at sixteen seconds each, and reached the Tailscale address that had answered
the catalogue thirty-three seconds earlier at attempt 4 of 14, fifty seconds in. Sixteen, against
an eight-second budget, because `RemoteClient` replays a mutation whose answer was lost — the Mac
may already have applied it — and inside a walk the next address replays it under the same id
anyway, so the replay on a dead address only doubled its cost. And every mutation negotiated a
rendezvous and an ICE session before sending anything and tried the tunnel first, so the first
mutation after a direct read moved the whole app onto the tunnel and dropped the event socket to
do it, which is how a phone on Tailscale came to hold a hosted route at all.
`MobileRouteWalkPlan`, pure and unit-tested, now orders both walks: `lastConnection`'s address
first when it is among the candidates, hosted next (first only when hosted answered last, and
prepared when the walk gets there), then the Mac's other addresses in wave order; the client
replays on the last attempt only. A registration walk joins any catalogue refresh in flight for
the Mac before it starts (`registrationRoutes(for:)`), so one started beside a launch walks the
route the race found rather than the order it was persisted in, and it takes the same steps,
hosted tunnel included: the planner was asked for the walk without the tunnel, so a workroom
membership accepted through the hosted service never registered and its Mac had no phone to push a
question to. Mutation semantics are unchanged: one request id, sequential, no ceiling.

Owner responses carry the addresses each way in is currently answering on, tailnet included, plus an
explicit policy that is now always `privateOnly`; `relayOnly` and `preferPrivate` are still
decoded by an older phone and are never sent again. The iPhone orders only HTTPS endpoints allowed
by that policy, with no preference between the private-network kinds — which of this Mac's own
addresses is reachable is a fact about where the phone is standing, and it finds out by trying them
in order — records the successful route, and can move to another advertised route without creating
a duplicate device. Unknown future policies fail closed to
private-only. Guest shares never receive the Mac's private endpoint list.

**A refresh says why it is asking, and names what it already holds.** The audit of 4–5 Sep 2026
counted 384 full refreshes in a day, 158 of them within ten seconds of the previous one, against
an event socket that was healthy nearly all of that time and already delivering every row change:
a dashboard coming back on screen ran the whole race and pulled a complete 78-row catalogue, and
so did the scene activating a moment later. Every caller now passes a `MobileRefreshReason`, and
`MobileRefreshPolicy` — pure, unit-tested — decides what that reason costs from what the phone
already knows. With a catalogue in hand and the event socket authenticated, a dashboard appearing
asks nothing. A foreground, a socket recovery or an opened target re-validates with **one
conditional request on the route that answered last**: the catalogue carries a
`RemoteCatalogueRevisionDTO` (a per-process epoch and a count the Mac advances on every
invalidation), the phone sends it back as `If-None-Match`, and the Mac answers `304 Not Modified`
with no body when nothing changed or the whole catalogue when it did. Only if that one route fails
does the race start. Every `sessionsChanged` delta carries the edition it produced, so a phone
that merges deltas stays current for its next conditional request; a delta from another epoch is a
Mac restart the phone slept through and schedules a full refresh (`revisionGap`). A person pulling
to refresh, a host change, a structural change and a mutation follow-up always pay the full race.
`hostRefreshStarted` records the reason and the decision, and `hostRefreshSucceeded` records the
status — `200` or `304` — so the next audit can attribute every refresh. `Cache-Control:
no-store` stays on every response: this is application-level freshness, not a shared cache.

**The warm probe is worth one route attempt, and an open joins the recovery it finds running.**
The 2026-09-11 report is what the conditional refresh cost when its bet was wrong. The phone had
left the Mac's Wi-Fi with both sockets up; they died together without a close frame, the
dashboard scheduled its recovery, and that recovery sent its one conditional request to the LAN
origin that had just died — with the ordinary twenty-second request timeout, because a request
is a request. Ten seconds into that wait the person opened a chat. The phase stays online through
a lost event socket, so the open trusted the catalogue in hand, took the model's client, and
dialled the same dead origin; the person backed out of a chat that "felt stuck" a moment before
the probe timed out, the race found Tailscale in one second, and the second open connected at
once. Three things changed. `RemoteRouteWalkBudget.warmProbeTimeout` gives the probe one route
attempt (four seconds) whenever the race behind it has another way in — a lost probe and the
whole race now end inside what one probe used to cost — and keeps the ordinary timeout for a Mac
with a single route, for the same reason a walk of one keeps it. Opening a chat or terminal asks
`MobileConnectionRecoveryPolicy.openNeedsHostRecovery` first: while the dashboard's recovery is
pending (scheduled or in flight) the open joins it through the single flight instead of dialling
the origin it is about to replace. And a socket the person leaves while it is still waiting for
its hello or sleeping out a backoff records `socketEnded … result: abandoned, reason: userLeft`
through `RemoteSessionConnection.leave()`, which the pool and both detail screens call; before,
the abandoned `socketConnecting` had no ending at all, and the report could not say whether the
person or the network gave up. The boundaries are `testTheWarmProbeIsWorthOneRouteAttemptWhenTheRaceHasSomewhereElseToGo`,
`testAnOpenJoinsAPendingDashboardRecoveryBeforeItDials` and
`testLeavingADialStillWaitingForItsHelloRecordsTheAbandonment`.

**A chat you stay in recovers on its own, and says what it is doing.** The same report asked
what would have happened had the person not backed out, and the answer had three holes. The
title's retry — the one tap a person has in a chat that says it failed — called `connect()` on
the client the socket already held, which after a route loss is the origin that just failed,
and cancelled the model-routed retry sleeping in its backoff to do it; `retryNow()` goes to the
model at once and as a retry, so `sessionReconnectNeedsHostRecovery` re-resolves the route. A
socket the phone still called connected could be dead on the wire for as long as iOS took to
notice, and typing into it was how the person found out: a terminal input the Mac has not
acknowledged inside the probe's ten seconds now sends the same one-second liveness ping the
return from the background does (`probeLiveness()`), and a missed pong reconnects through the
model. And the title said "Reconnecting…" for the whole of the walk behind it; it now follows
the opening rule (`MobileSessionChrome.diallingStatus`): "Reconnecting…" until a route has
failed, then "Trying Tailscale", with the conditional probe counted as the walk's first attempt
so the race's first try is already narrated. The automatic path was already there and is
unchanged: a hello still waiting when the refresh adopts another route restarts on it
(`adoptRoute`), and a socket that fails asks the model for the route on its first retry. The last
hole was a socket dead on the wire while nobody typed: the Mac pings every thirty seconds and
closes after two missed pongs, but the phone learned of that only when its own socket errored,
and nothing on the phone reacted to `NWPathMonitor` outside the connection panel. The model now
watches the path while the app is in the foreground (`startNetworkPathWatch`, started and
stopped beside discovery). `MobileNetworkPathChangePolicy` — pure, unit-tested — keeps only the
changes a socket is bound to: the network coming or going, or the kinds of interface carrying
it; the first observation, cost and constraint are not changes. A material change settles for
half a second, because a handoff reports several paths in a row, and then every socket is asked
at once. The dashboard's event socket gets the one-second liveness ping and is torn down and
recovered (`refresh(reason: .networkPathChanged)`, journalled as
`socketFailed … code: liveness.pathChanged`) when it does not answer; a socket already in backoff
has that backoff cancelled and recovers now. Session sockets learn through
`networkPathGeneration`, which each detail screen relays to `networkPathChanged()`: a delivering
socket is pinged, one in backoff retries now, and one still dialling is left to its hello and to
the route the same change is re-resolving. `testOnlyANetworkOrInterfaceKindChangeIsMaterial`
and `testAPathChangeDuringBackoffAsksTheModelAtOnce` are the boundaries; the ping on a live
socket has no automated test, since it needs a connected socket against a server that answers.

The route a new request can safely construct and the route an unanswered session dial may adopt
are deliberately separate. A 2026-09-21 path-change report captured the old hosted tunnel ending,
a replacement tunnel being prepared beside a LAN race, and LAN winning. The constructible client
moved hosted -> LAN -> hosted -> LAN, and deriving `routeIdentity` from it restarted the same
terminal dial at every provisional step. `MobileLiveRoutePolicy` still refuses an ended hosted
tunnel immediately, while `MobileRouteAdoptionPolicy` advances only when an authenticated route
request answers. A route race therefore exposes one committed winner to session sockets, not its
preparation state.

That untested ping was wrong for its whole life. A pong was never recorded as the answer, so the
one-second deadline always found the probe unanswered and tore down a socket that had just
proved it was alive. It did not show until 2026-09-18, when a phone whose path reported a
material change every six seconds journalled a `liveness.pathChanged` loss each time, every one
followed by a recovery on the same route in 30–60 ms, and each one leaving the next chat opening
to join a refresh. The pong, the error and the deadline now race through
`MobileEventSocketPathProbe`, which decides each probe exactly once; its tests are the boundary
the live ping still lacks.

**An address that keeps refusing is rested.** The same audit counted 758 attempts against two of
one Mac's three Tailscale origins — its IPv4 address and its MagicDNS name — every one `url.-1200`
inside 30 ms while the third origin and the LAN address answered, because a race retried both on
every refresh and nothing remembered. `MobileRouteHealthLedger` counts identical TLS refusals per
origin (the `-1200…-1206` family, an address answering and saying no; never a timeout, which is a
fact about the network); after three in a row the origin sits out the race for five minutes,
doubling to an hour on each further refusal and cleared by one success. A rested origin is tried
once more when its rest ends, is journalled as `hostRouteEnded … result: skipped, reason: cooldown`
meanwhile, and when every origin is resting none is skipped, since a race with no lanes is not a
race. A failed attempt also records in `detail` the pin verdict the delegate reached for that host
and the TLS status beneath the error (`trust.notPinned`, `trust.accepted:tls.-9807`), which is the
difference between a pin this phone never registered and a listener the Mac is not actually
serving on — the two fixes the audit could not choose between.

**The sockets follow the route that answered last, and a tunnel that has ended is not a route.**
The dashboard's event socket, every session socket and the client a mutation or a reconnect
starts from take the route `lastConnection` names — the one the catalogue came over — through
`MobileLiveRoutePolicy`, pure and unit-tested. A hosted tunnel carries them only when hosted is
what answered, and only while the tunnel stands. The rule used to be "hosted whenever a tunnel
has been prepared", and how it survived three weeks is the part worth keeping. It arrived with
hosted access on 12 August, when a read was one sequential walk that tried the tunnel first, so a
prepared tunnel and the route that answered were nearly always the same thing. The route race of
21 August made reads first-to-answer and tore a losing tunnel down, which hid the rule rather than
fixing it: every socket recovery ran the race, and a direct winner took the stale tunnel with it.
On 22 August the socket's own attempt counter became `connectionRecoveryAttempt`, shared with the
dashboard's recovery card, and a catalogue success began resetting it, because for the card a
catalogue is "we are back". The conditional refresh of 5 September then made socket recovery one
`304` request on the warm route, without the race and its teardown, and the mutation walk, which
then still prepared a tunnel for every mutation and adopted it, was left as the only thing
setting the socket route. The next day the phone was in the loop. The 2026-09-06 report is what that costs.
Every second, for as long as the journal reached back, the event socket dialled the hosted
loopback origin and failed in 20 ms (`url.-1004`: nothing listening), its recovery ran one
conditional refresh over Tailscale that answered `304`, and the socket dialled the loopback again
at attempt 1. The dashboard showed every row, because the catalogue was fine; no chat would open,
because the session sockets took the same dead route; a force quit, which forgets the tunnel, was
the only way out. Three things were wrong and each is now its own boundary. The tunnel behind
the origin had ended and nothing on the phone knew: `PeerHostedDeviceTunnel` now watches its
transport, stops itself — closing the listener, so a dial refuses at once rather than hanging —
and reports `isActive`, which travels with the origin as `HostedRemoteRoute`;
`HostedRemoteConnectionManager` never hands out an ended tunnel and negotiates again in its
place, and the model's readers treat one as no hosted route. The socket route was chosen by the
tunnel's presence rather than by the answer, which the policy above ends. And every `304` reset
the socket's reconnect counter, so the backoff promised in the diagnostics section never grew
past one second: the counter is reset by a frame on the socket and by nothing else, so a socket
that keeps failing beside a healthy REST route now backs off to the sixty-second
ceiling. `socketFailed … transport: hosted, code: url.-1004` beside `hostRefreshSucceeded …
transport: tailscale, status: 304`, repeating, is the signature to look for in an older build.
The 2026-10-11 TestFlight audit found another way to end a healthy tunnel: concurrent callers
awaited the same connector task but each installed its result. The second installation treated
the identical tunnel as a duplicate and stopped the first caller's active route. The shared task
now owns both connection and installation and returns the installed route to every waiter.
Invalidation still rejects and stops a late result, and an already ended result is never installed.
`HostedRemoteConnectionManagerTests` covers concurrent callers and both disposal paths.

Tunnel ownership is keyed by the local pairing record (`PairedRemoteHost.id`), not just the Mac's
service identity (`hostID`). One Mac can have an owner pairing and several guest memberships;
recovery must invalidate the exact record that started the active or pending tunnel. Comparing
a guest's composite pairing ID with the credential's Mac ID silently leaves its failed tunnel
alive. Another membership's invalidation must leave the current tunnel alone.

**Each pairing has its own slot, and only the one the app shows keeps its tunnel.** The manager
used to hold one active and one pending tunnel for the whole phone, so a route for any pairing
replaced the other's. On 2026-11-23 that broke a Linked Workroom: the person's phone also held a
shared chat on the same Mac, both reachable only through the hosted service, and every cold
launch registered both for notifications — the registration ledger is in memory and a new APNs
token resets it. The chat's registration walk negotiated its own tunnel, installing it stopped
the workroom's under the inbox, and the inbox's request failed with "A TLS error caused the
secure connection to fail": `url.-1200`, because the loopback proxy closed the socket in the
middle of the handshake. The app's own reconnection restored the route; the warning stayed
above the answered questions. Now `HostedRemoteConnectionManager.route(for:retention:)` serves
each pairing from its own slot and never stops, replaces or cancels another pairing's tunnel or
negotiation. The model asks `.selected` for the pairing it shows and
`.transient` for any other (`hostedRetention(for:)`); a transient tunnel ends
`HostedRemoteConnectionLimits.transientLifetime` (three request timeouts) after the last walk
asked for it, at most two stand beside the selected one, and the oldest goes first. A pairing
that loses the selection keeps its tunnel only as long as a transient one would, so a request
in flight on it is not cut. One pairing never holds two tunnels, which matters on the Mac: its
listener keeps one tunnel per device identity and would end the older. The inbox stops
trusting a stale warning too: `WorkroomInboxRefreshPolicy` reloads as soon as a poll is
answered after a failed load, and Try Again or a pull reaches the Mac first unless the event
socket proves the route stands. `HostedRemoteConnectionManagerTests` covers the slots, the
lifetime, the bound and the incident; `MobileHostedMutationTests` covers it through the model.

**A refused hosted credential is said in the phone's words.** The service refuses a device
credential only once it was revoked or replaced — the phone never presents an expired one — so
`RemoteConnectionFailure.hostedAccessRefused` turns `PeerRendezvousError.unauthorized` and
`.invalidCredential` into a failure the person can act on. A guest, whose credential only the Mac
can issue and only over a connection that already works, is told the invitation no longer works
and to ask for a new one, and the phone stops retrying it on its own (`authorizationLost`). An
owner device keeps retrying and is told to connect on the Mac's network or scan again. The same
pilot met the old wording the same morning: a chat shared ten days earlier opened to the
package's English, "This device is not authorized for the hosted remote service.", under a Try
Again that could not work. `RemoteConnectionFailureTests` covers the classification and
`MobileHostedMutationTests` the model's.

A mutation refused by the Mac does not prove transport loss. An authoritative HTTP refusal is
returned to the action without stopping the shared Direct tunnel that also carries the dashboard
and other chat sockets. Unreadable responses, transport failures and gateway failures eligible
for route failover still retire the failed tunnel. `MobileHostedMutationTests` exercises the
production mutation walk with a controlled tunnel, while `HostedRemoteConnectionManagerTests`
covers active and pending guest invalidation.

The boundaries: `MobileLiveRoutePolicyTests` and `MobileSocketRecoveryBackoffTests` in the
`software` connectivity lane, `PeerHostedTunnelLifetimeTests` in the package's own suite,
`HostedRouteMirror` as the only reader of the stored hosted route, and an architecture check that
counts the places the socket counter may be reset.

The body itself is encoded once per catalogue edition and authorization on a worker, never on the
main queue, and served gzip-compressed to any client whose `Accept-Encoding` allows it, which
`URLSession` and every browser do by default. See the mobile dashboard scaling contract in
[`performance.md`](architecture/performance.md).

Finite HTTP responses have their own bounded sender. During physical-device pairing on
2026-10-11, the Mac accepted the owner device but discarded the uncompressed acceptance body
because its catalogue exceeded the live WebSocket's 2 MiB backlog limit. Every replay discarded
the same response, so the phone reported `URLError.networkConnectionLost` after accepting the
certificate. HTTP now retains one response up to the existing attachment ceiling (24 MiB plus
64 KiB for headers) and sends it in 64 KiB chunks, waiting for each send before the next. A
pipelined request cannot overtake the response, and an oversized response receives an explicit
`responseTooLarge` refusal. The 2 MiB live WebSocket backlog remains unchanged. Closing responses
still send a final message and drain until peer EOF or the idle deadline; send completion alone
does not authorize cancelling TLS. `RemoteListenerTLSTests` covers pairing and replay with a
1,200-session catalogue over pinned TLS; `RemoteConnectionIdleTests` covers pipelining and refusal.

The iOS app shows unarchived sessions from visible projects, grouped by project or ordered by
recent activity, including dormant sessions. The remote row's `lastActiveAt` projects `AgentSession.lastUsedAt`:
the latest observed work boundary or accepted steering input, falling back to turn start and then
process activity for legacy records. Ordering and row age share this value, so a long-running turn
moves up when it finishes and an idle process relaunch does not promote an old conversation.
Snapshots and live row deltas share this projection. Both renderers stamp work before their typed
runtime edge invalidates the catalogue. Turn stamps add no second broadcast; accepted steering has
no runtime transition and publishes one row directly through `SessionWorkDidChange`.
This remains O(1) per projected row and O(changed) per runtime event at the ordinary 1,000-session
and stress 5,000-session catalogue sizes; no transcript lookup or timer is introduced.
`RemoteSessionRecencyTests` covers ordering, pinning, legacy fallback, scoped summaries and cached
catalogue invalidation. The navigation title names the connected Mac and carries its live
connection status; the leading Mac button switches paired hosts, so the dashboard does not repeat
that same device as a card in its content. Project headings are destinations. Opening one replaces
the mixed dashboard with one plain, project-scoped chat list, names the project above the same
connection status, and scopes the floating **New** pill to that project. Pinned sessions stay at the
top on both Mac and iPhone. Archived sessions are ordered newest archive first and searchable by
title or project. Archive/Restore removes a row at the press edge while the Mac finishes the
durable provider transaction, so several sessions can be filed without serial UI stalls; a
refusal restores the row. Archive is available from the dashboard and an open owner chat.

Project sections are ordered by repository rather than by name alone. `RemoteProjectChoiceDTO`
carries an optional `repository`: the identity every checkout of one repository shares, that
repository's name, and whether this checkout is its main working tree.
`RemoteRepositoryGrouping.describe` computes all three once per catalogue from the rules the Mac
sidebar already groups by — `git rev-parse --git-common-dir` for the identity,
`GitInfo.isMainWorkingTree` for the checkout that answers for it, that checkout's project name for
the group's name, and the scratchpad exempt so it cannot drag a project added inside it into a
group. The identity is a digest of the shared git directory, not its path: the owner catalogue
publishes a project's name and never its location. `MobileProjectSectionOrdering` sorts by the
repository's name, then main working tree first, then title and id, so a worktree sits directly
beneath the checkout it grew from instead of filing itself under its own directory name — a
`Threading` checkout whose worktree directory is `AnotherTerminal-experiment-jev` kept the two
three screens apart. Grouping rides the offline dashboard cache; a Mac too old to send it, a cache
written before it existed, and a project outside any repository all order by name exactly as
before. `RemoteRepositoryGroupingTests` covers the host rules, `SessionDashboardTests` the
ordering, and `MobileDashboardCacheStoreTests` the cached and legacy paths.

The project overview previews three chats per expanded project. `MobileProjectChatPreview`
caps the ordered value models before collection rows are made; pins count toward the cap, with
stable ID ordering breaking equal activity timestamps. A stable project disclosure row reveals
the rest inline in stages — five more, five more again, then the remainder — retaining the
existing plate and viewport reuse. Past the first page the same row also carries Show fewer at
its trailing edge, so folding back never requires opening the whole project first; once every
chat shows, the row itself is Show fewer. Terminals are independent of
the chat cap. Full project destinations, recent/type organization, archive, snoozed and search
remain uncapped. Hidden activity counts use only live catalogue facts: working requires
availability; awaiting-user, needs-attention and limit-reached contribute to the attention count.
Expanding does not acknowledge activity or read a hidden chat.

`MobileProjectDisclosureStore` keeps each preview's stage in memory, scoped to Mac/project,
separate from persistent whole-project folding. Navigation, fold/unfold and reconnect preserve
the preview choice; a new dashboard lifetime starts compact. Only explicit preview presses
animate snapshot differences, honoring Reduce Motion. Expand keeps the visible anchor. Show fewer
leaves an on-screen project header where it stands, so only the rows beneath it close up, and
returns a header scrolled past to the top; both clamp to the valid scroll extent. The light
button haptic runs at activation, never from catalogue publication or animation. Presentation
stays in the existing mobile theme boundary and these navigation semantics remain host-owned.

Project Hide/Show uses the Mac's durable `Project.isHidden` flag, published as an optional
`RemoteProjectChoiceDTO.isHidden` (absent means visible). The owner-only
`POST /api/project/visibility` accepts a project ID and desired hidden state, returns the canonical
catalogue and preserves persistence refusals. `project-visibility` advertises the mutation so older
hosts receive no unsupported requests. Project structure events invalidate the catalogue on every
paired device. Guests cannot mutate visibility and their chat access remains unchanged.

The iPhone project heading menu offers Hide/Show, and **… → Sessions → Show Hidden Projects**
controls a device-local preference. Root dashboard filtering covers chats, terminals, archived and
snoozed rows across every organization before collection items are constructed. Explicit project
navigation and search remain available. Hidden IDs survive the bounded offline dashboard cache;
legacy wire and cache records default to visible. This extends the existing host-only dashboard:
identity, persistence, authorization and navigation remain host-owned.

Project default accounts ([`accounts.md`](architecture/accounts.md#project-default-accounts)) are
published as an optional, ordered `RemoteProjectChoiceDTO.defaultAccounts` of
`RemoteAccountReferenceDTO {agentID, accountID}` — references into the catalogue's own agent and
account rows, never copies, so a reference the catalogue does not list renders as an unavailable
login. The owner-only `POST /api/project/default-accounts` replaces the whole list, refuses any
reference this Mac has not discovered and the list did not already hold with
`422 unknownAccount` — so a login that vanished from disk never locks the list — caps it at
`RemoteProjectDefaultAccounts.maximumEntries`, and answers with the canonical catalogue like
visibility. `project-default-accounts` advertises both. `project-default-accounts-pick` adds how
the list is read: `RemoteProjectChoiceDTO.defaultAccountsPick` (`in-order`, or `most-room` for a
pool; absent is in order) and an optional `pick` on the save, which only a phone that saw the
feature sends — absent keeps the Mac's, so an older phone's save cannot reset it, and an unknown
word is treated as absent. The phone predicts the draft's login from
the list and the capacity feed with the Mac's own line (`RemoteProjectDefaultAccounts.spentFraction`)
— in a pool, by the same pace deficit the Mac ranks by, against the provider's line only, since the
phone does not see the owner's own limits —
and sends `RemoteCreateSessionRequestDTO.accountSelection: project-default`; absent means
`explicit`, which the Mac never changes. With `project-default` the Mac keeps the sent login unless
its newer reading or the owner's own limit proves it out, and then starts on another listed login
of the same runtime — the next in order, or the roomiest in a pool — reporting `RemoteCreateSessionResponseDTO.accountSubstitution` with the reason
and reset time so the phone words the receipt. An older Mac advertises nothing and is never sent
the field; an older phone omits it and is treated as explicit.

Scaling: ordinary 1,000-session and stress 5,000-session catalogues retain the existing virtual
collection viewport. Hidden project IDs are value sets prepared with the catalogue; filtering adds
constant-time membership per candidate row, before view creation, with no filesystem work, timers
or per-row remote calls. Visibility changes arrive only on explicit mutation or the existing
project structure invalidation. `MobileDashboardCacheStoreTests` covers the 5,000-chat filter,
identity collisions, exact restoration order, offline state and legacy decoding;
`MobileProjectChatPreviewTests` keeps the shipping collection’s viewport and disclosure bounds.

This mobile browser is deliberately host-owned. Threading retains project/session navigation,
launch scoping, connection truth, row actions and the native fallback; the macOS extension
composition engine neither runs nor renders on iOS, so this surface does not advertise a visual
replacement contract it cannot honor.

Before the first catalogue arrives, the dashboard names only the operation happening now:
checking saved connections, trying a way in, or loading sessions after the Mac has answered.
The session screen borrows the same vocabulary once a walk has run past its first failure: it says
"Opening chat…" while the walk is still young, and names the route it is on — "Trying Tailscale" —
once something has failed, because from there the wait is long enough that a bare spinner reads as
a frozen app. That is what the 2026-08-21 reporter was looking at for ninety seconds.
These values come from `RemoteAppModel.fetchMe` at the point the bounded race begins and when its
winner is known;
there is no cosmetic timer that can claim a different step from the work the transport is doing.
LabelMorph's traveling fade periodically crosses the unchanged current phrase, while Reduce Motion
leaves it still. The navigation status names the same current route. The surface remains host-only
because connection truth and fallback policy remain Threading's responsibility even while
presentation changes. The card always renders one status row; endpoint and sticky-port
cardinality never create retained views per network attempt.

Debug builds expose those same two render components through **Settings → Developer → Connection
progress**. `MobileConnectionProgressLab` can hold the body card, navigation item, or both at each
authored checkpoint without starting a network request. The deterministic evidence scene is
`THREADING_MOBILE_DEMO=connection-progress-lab`; it enters through `RootView` and renders
`MobileConnectionProgressCard` plus `MobileConnectionNavigationTitle`, so the lab cannot become a
parallel mock of the shipping UI. Its five stories and three surface choices are a fixed
developer-authored set, independent of the number of endpoints or retries on a real Mac.

**A row says who is talking, the way the Mac sidebar does.** Its tile is the runtime's own mark —
Claude's starburst, OpenAI's knot, an SF Symbol for a runtime we bundle no artwork for — with an
alternate account's chip on the bottom-trailing corner and the account's name beside the state. The
Mac resolves that chip (`RemoteAccountBridge` → `RemoteSessionAccountDTO`: the emoji the login was
given, else its initial and the hue `AccountBadge` hashes from the login address), so one login looks
the same on both screens instead of two hash implementations agreeing until one is edited. A
discovered avatar stays on the Mac: it would be image bytes per row. As in the sidebar, the CLI's
**default** login sends no chip at all, which is also what keeps the projection off the account
directories for most rows.

Before this the tile was a **terminal glyph on every chat**, because a mirrored agent TUI and a plain
shell were drawn with the same icon — so a list of Claude and Codex chats looked like a list of
shells and named neither provider nor login. `terminal` now means a terminal: it marks the *surface*
in the row's second line, beside a speech bubble for a natively rendered conversation, and
`MobileAgentIdentity` owns the runtime half of that vocabulary. The row is also two lines tall and
fixed — a three-line title over a 46-point tile made rows up to 110 points, and five chats filled a
phone screen.

**The surface is a type, not a string.** `RemoteSessionSurface` (`.terminal` / `.conversation`)
replaces the `surface == "conversation"` comparisons that were spread across both apps and five
DTOs. It stays a string *on the wire*: a newer Mac may show a surface an installed phone has never
heard of, and that row must decode, list and round-trip rather than fail the whole payload. Leniency
runs one way — an inbound create or switch naming an unknown surface is refused (`isKnown`) rather
than guessed at.

**The activity is a lossless enum, not a reflected name.** `RemoteSessionActivity` gives the Mac
and iPhone exhaustive `.dormant` / `.idle` / `.working` / `.awaitingUser` / `.needsAttention` /
`.limitReached` cases. The host maps `SessionActivity` explicitly; `String(describing:)` used to
turn an internal case rename into an undeclared protocol change, and the phone compared those
values against misspellable literals. The JSON remains the same plain string for installed-client
compatibility. `.unknown(String)` preserves a newer host's value through decode and re-encode, so
one future state cannot make an older phone lose the entire session catalogue.

On a paired owner device, the dashboard's options menu also offers **Usage** when the Mac
advertises support. It opens the Mac's prepared 7-, 30- and 90-day Overview and Limit History in a
native iPhone sheet. The phone receives bounded semantic totals and chart points, not transcripts,
filesystem paths, credentials or the raw limit journal. Banked resets show the selected
account/window's current inventory and nearest expiry; zero is distinct from unavailable, and a
historical banked-reset marker means a credit was observed being used rather than merely being
available. One-chat guest links cannot discover or read this whole-host data.

**The sheet has two scopes, and names the one it is in.** It used to stack an all-accounts card,
every login's windows, one login's history and the fleet's consumption in one scroll, with nothing
to say which numbers were whose. A segmented **Accounts | Totals** control now leads, with a caption
under it that states the scope every time. *Accounts* is per login — a horizontal rail of logins
(a login is an account on one runtime, so the same name can appear twice with different runtimes
under it), then only the selected login's windows and its limit history, whose window picker is
restricted to that login. Opened from a chat — the chat menu's usage row or Chat Settings — the
rail starts on that chat's login (`MobileUsageAccountFocus`, matched by runtime and account, then
by account name alone since a runtime's display name can differ between the catalogue and the
usage index); from the session list it starts on the first. *Totals* is across all logins and
follows the shape of a raw-cost report: the figure with its footnote and the period beside it, each
provider's share as a bar in its series colour, the days as stacked provider areas under a
Cost/Tokens toggle, a strip of token totals each with the one line that gives it scale, the Mac's
bounded breakdown by model, project, account or provider, and cost quality. Every place the phone
shows usage — the list's options menu, the chat menu, Chat Settings — opens this one sheet.

An open chat's **… ▸ Chat Settings** puts its operational controls beside that chat. **Account**
shows the current login and its normalized usage, and can move a live conversation to another
login for the same agent after warning that the running process will stop. **When the Limit Is
Reached** selects the resolved per-chat answer: stop and wait for the person, continue at reset,
continue on the best login, or continue on one named login. **Usage** opens the same whole-host
dashboard without making the person return to the session list. These controls are owner-only;
guest summaries omit both `accountID` and `limitRecovery`, and guest requests to either mutation
route are denied.

The account catalogue already sent once per owner response is the scaling boundary here. Each
session adds only two optional scalars—the routed account handle and resolved recovery policy—and
the phone joins those to the top-level agent/account catalogue only for the selected chat. It does
not copy an account or usage array onto every session row, and the settings sheet builds account
menus only when opened.

Structural refreshes are bounded on both sides. The Mac builds one short-lived common catalogue
projection for paired owners and layers each device's share metadata onto it, invalidating the
projection immediately for known row, structure, account and theme changes and expiring it after
one second. Thus a coalesced iPhone refresh from several connected devices does not ask the main
actor to repeat the same all-session walk for every client. A one-chat or one-terminal guest uses
the store's exact identity index and never enters that owner cache.

Chat Settings is deliberately host-owned under the customization-surface gate. Threading keeps
account discovery and credentials, transcript migration, recovery execution, usage provenance,
confirmation, and compatibility fallback. The iOS extension composition engine has no contract
for replacing operational session settings, so this sheet does not advertise one.

Opening a dormant session resumes it
in its existing agent UI or Native surface. Agent UI sessions mirror the CLI's terminal
scrollback and accept keyboard input; Native sessions render user messages, assistant responses, code and tool
activity natively, expose a composer when the agent can accept another prompt, and present
one-shot allow/deny cards (including edit diffs) when a headless agent requests permission.
If a diff is too large to send as one bounded remote snapshot, the card stays visible but must
be reviewed and decided on the Mac; Threading never offers an approval against a partial diff.

The Native conversation is a deliberate hybrid. SwiftUI still owns navigation, banners and the
composer, while a UIKit `UICollectionView` with a diffable data source owns the potentially long
timeline. Only visible reusable cells are mounted. The initial frame contains the newest bounded
window; **Load earlier messages** (or pulling near the top) requests prepend-only history pages
without moving the message under the reader's finger. Live updates carry revisioned
append/update deltas, and token streaming updates only its visible synthetic cell. A revision
gap requests a fresh recent window instead of guessing. Markdown is parsed off the main actor
and cached by source.

An owner can start a session from the iPhone and choose the Mac checkout, agent account, model,
reasoning effort and UI surface. The stable default is the agent's own Claude Code or Codex UI;
Threading's Native UI remains an explicit experimental choice. Account choices include the Mac's
latest normalized rate-limit usage, while credentials and config paths stay on the Mac. The
session is created through the same Mac launch path as a local session and appears on both
devices immediately. The Mac publishes each model's account-effective effort rather than its
generic cache fallback. On each phone, the last model and effort that started successfully are
remembered per Mac, agent and account and beat later provider-default changes while still valid.
Auto is resolved to concrete catalogue values at Start; refusal or abandonment writes nothing,
and withdrawn remembered values repair to the live defaults. This bounded preference archive is
separate from unsent-draft continuity and fails open to the live catalogue after quarantine.
Owners can also rename, pin, archive, restore, move a running chat between
accounts, set its limit recovery, and switch it between Native and its agent UI from either side.
A UI or account switch stops the current process, then resumes
the same provider conversation identifier on the other surface. The session row's **Interface**
submenu shows both choices with the active one checked on Mac and iPhone, and catalogue changes
are pushed immediately so another open device follows the switch without waiting for polling.

REST refusals use the same bounded `RemoteErrorDTO` envelope as WebSocket refusals: the HTTP
status remains the compatibility fallback, while `code` names the guard that refused the action
and optional `detail` is restricted to a machine token. Launch choices therefore distinguish a
withdrawn project/agent, account, model, reasoning level, permission mode, speed, surface, role
and workspace instead of presenting every one as “HTTP 422.” An open iPhone draft reconciles when
the host catalogue changes and refreshes it after one of those authoritative refusals, preserving
the prompt and every choice that is still valid. Older hosts with empty error bodies still work
and retain the status-only message. Authorization and scope failures remain deliberately generic.
For sequential mutations, only a status-only 502/503/504 may belong to a route gateway and
continue to the next route. A coded refusal is the Mac's authoritative answer and ends the walk.
In particular, a project store paused by a full disk answers `storageExhausted`; iPhone tells the
person to free space on the Mac instead of allowing a later TLS failure to replace that cause.

A session's iPhone **Workspace** gathers **Browser**, **Simulator**, **Show This iPhone**, **Review**,
the read-only repository **Files** browser, and **Attachments** under one route so companion surfaces do not
accumulate as toolbar buttons. **Simulator** appears when the chat shows an iOS Simulator and the
Mac advertises `RemoteRESTFeature.simulatorSharing`; it opens the device full screen over
`/ws/simulator/<session>`, watched by any owner device and driven only where the Mac allowed iPhone
control for that exact device ([`simulator-sharing.md`](architecture/simulator-sharing.md)). A paired phone's own
screen arrives the other way, on `/ws/broadcast/<session>`, which only a paired phone's credential
may open; the Mac advertises `phone-broadcast` to it
([`physical-iphone-pane.md`](architecture/physical-iphone-pane.md#live-broadcast-from-the-phone)).
The phone starts it from the Workspace's **Show This iPhone** row (`MobileBroadcastStart`), listed
only when the active Mac advertises `phone-broadcast` and the app embeds its broadcast extension. The
row says once that everything on the screen is sent, notifications included, hands the chat to the
extension through the App Group's defaults (`RemoteBroadcastHandoff`) and opens iOS's broadcast
picker, whose Start Broadcast is the consent. Both places that present the Workspace, the session
screen's drawer and a conversation's result links, read what the Mac offers through one
`SessionWorkspaceOffers(model:notifications:)`.

The session screen keeps a single trailing control so its toolbar does not fill up either:
Workspace and the terminal palette are entries in that menu rather than glyphs of their own,
because three of them plus a back button left the session's name a truncated stub at phone width.
That control is the **account disc** (`MobileAccountDisc`) rather than an ellipsis: the
runtime's mark ringed by the session's login's usage fraction, joined from the catalogue by
`accountID` the way the settings screen joins it, so the bar says which login is paying for the
turn and how close it is to its limit. It is the same disc the draft's bar wears to choose that
account, so starting a chat keeps the control where it was; a share or an older host with no
usage to report gets the mark alone.

The disc takes the usage surface's resolved account badge by default, including the standard
login when its badge is visible. The phone's Account badge setting can hide this small overlay;
the menu and VoiceOver still name the login. A monochrome runtime mark uses ink selected against
the disc's resolved control plate, which may be light even under a dark app theme.

**That menu leads with the same reading it is opened by, drawn rather than spelled out.** Its
first row is the login, and its glyph is `MobileAccountUsageGauge` — the disc's own rings
(`MobileAccountUsageRings`, shared by both so one reading cannot be drawn two ways) rendered
through `ImageRenderer` into the one thing a `UIMenu` row will accept a picture in. The row used
to read "7d 34% · Next reset in 5 hours", and the person reading it asked why a percentage was
being spelled out under a control that draws it; the words now say only when the nearest window
still ahead comes back, which is the part no ring can show. Two hosts keep the percentages in
words: one that reports no reset time, and an older one that sends a summary with no window to
ring, because a row left with a name and nothing else has lost its reason to be there
(`MobileSessionChrome.usageMenuDetail`). VoiceOver hears the full reading either way, from the
row's value and from the disc that opens the menu. Tapping the row opens the usage dashboard on
that login.
A swipe in from the right edge opens Workspace without the menu, and the menu still appears for
any of the three permissions that used to reveal a button of its own — a share that may recolour
a terminal without managing the session still gets it.

**Workspace is a drawer from the right, and it follows the finger.** It was a sheet: the edge
swipe came from the right and the panel rose from the bottom, which is two directions for one
gesture. It is now a panel that slides in from the right edge over the chat, leaving a tap
target's width of the chat visible under a scrim (`SessionWorkspaceDrawer.reveal`), and the
right-edge pan pulls it in by as far as the finger has travelled; a rightward pan on the panel
pushes it back the same way, a tap on the scrim or the panel's close button dismisses it, and a
release settles whichever side a throw was heading — the same fifth-of-a-second projection the
dashboard row swipe reads. The panel has to cover the chat's navigation bar (a panel with a bar
of its own under the chat's bar is two bars), which a SwiftUI overlay on a destination cannot
do, so the drawer is a UIKit custom modal presentation hosting the SwiftUI workspace, with a
`UIPercentDrivenInteractiveTransition` scrubbing an interruptible property animator. Only the
theme crosses into the hosted tree (`mobileTheme`), as it did into the sheet; the Mac's
thumbnail capability is carried in by value for the same reason. The opening recogniser is a
plain `UIPanGestureRecognizer` whose `shouldBegin` states the edge rule
(`SessionWorkspaceDrawer.isOpeningEdgeTouch`): `UIScreenEdgePanGestureRecognizer` on the hosting
view received every bezel touch and never began, over the conversation's collection view and
the terminal alike, while the system's own back swipe on the same touches did. The edge is
judged where the touch *began* — the location less the translation at the moment the pan would
begin — because by then the finger has already travelled the recogniser's hysteresis, and on a
frame the terminal was busy drawing however far it got before the next touch arrived; judged
where the finger had got, a quick swipe from the bezel was declined more often than it opened.
The direction is the path since touch-down for the same reason, with velocity answering only
for a pan that reports no travel. The pans on scroll views under either drawer pan are made to
wait for it (`shouldBeRequiredToFailBy`, `isCompetingPan`), which is what lets the edge win over
the timeline's scroll and the terminal's mouse pan — only the pans, because a pan under a
resting finger never fails, and a long press made to wait for one fires at touch-up, which is
what the terminal's word selection did while every recogniser on its scroll view waited. The
closing pan declines a drag that is not rightward and sideways, one inside a horizontally
scrollable view, and one at the panel's leading edge when the workspace's own navigation stack
has something to pop. A release settles on a spring handed the finger's throw
(`SessionWorkspaceDrawer.settle`): a percent-driven transition otherwise finishes an
interruptible animator on its cubic `completionCurve`, so a flick eased out from wherever it
let go; the remainder now runs at the finger's speed, capped so a flick released short of home
does not overshoot, and a release a few points from home is slowed to a least settle rather
than snapped. The rules are arithmetic in `SessionWorkspaceDrawer` and tested as such.

**An attachment opens in a gallery, with its neighbours a swipe away.** A row in **Attachments**
used to push one preview; it now pushes `RemoteAttachmentGallery` at that row, a horizontal
paging scroll of the same previews built lazily (`LazyHStack` inside `scrollTargetBehavior
(.paging)`, so a session with a hundred attachments mounts the one on screen and its neighbours),
with the Mac inspector's detail under the name in the bar — "3 of 27 · 1219 × 874 · 188 KB",
the pixels once the image has decoded — and the inspector's rail as a ledger underneath: every
attachment as a thumbnail, the current one outlined in the accent and kept in view, a tap going
there. Thumbnails come from a new owner-only route, `GET …/attachment-thumbnail?id=`, gated
exactly like the attachment route it shrinks and advertised as
`RemoteRESTFeature.attachmentThumbnails`; the Mac rasters an image or a PDF's first page under
`BoundedImageDecodePolicy.thumbnail` at no more than `RemoteAttachmentThumbnail.maximumPixelDimension`
a side whatever was asked (`RemoteAttachmentThumbnailRenderer`), answers a JPEG, and 404s every
other kind, which the ledger draws as the kind's glyph. The phone asks per cell as the lazy row
brings it on screen, through a cache bounded at `RemoteAttachmentThumbnailStore.capacity`; a Mac
that does not advertise the feature is never asked, and a notification that names one attachment
opens the gallery on it with the listing that resolved it as the set.

The bar's Share button acts on the attachment currently on screen. The phone reuses preview bytes
it already holds or fetches one ordinary file on demand, then gives one temporary file URL to the
native iOS share sheet. A recording above the 24 MB whole-file limit is streamed into that file in
the same authenticated one-megabyte ranges as playback, so it is never accumulated in memory.
Swiping away cancels preparation, and closing the share sheet removes the temporary directory.

**A lost connection is not a lost attachment.** The audit of 4–5 Sep 2026 found 27 previews
failed with `URLError.networkConnectionLost` while the catalogue and terminal sockets beside them
were healthy — the shape of a burst of short-lived connections racing a pool, not of a bad link.
Four things made it: every ledger cell and every materialised page fired its own GET into one
shared `URLSession` with no bound; the Mac answered each thumbnail with `Connection: close`, so
thirty pictures were thirty connection setups and teardowns; `RemoteAttachmentThumbnailStore`
captured the client of the gallery's first build and went on dialling that origin after the model
had moved the phone to another; and a failure of any kind was suppressed for the store's lifetime.
So: `RemoteTransientTransportFailure` names the failures worth one more attempt at once — a lost
connection, or a reset or broken pipe beneath whatever wrapped it — and every attachment GET
(`attachmentData`, `attachmentThumbnail`, `attachmentVideoData`) makes that one retry on a fresh
connection; `MobileMediaDownloadLimiter` bounds thumbnails to four in flight and whole files to
two, with a waiter that scrolls away leaving the queue rather than taking a turn; the request
session keeps at most `RemoteClientDefaults.maximumConnectionsPerHost` connections to a Mac; the
store is told the current client whenever the route moves (`adopt(client:)`) and forgets its
*transient* failures then — a refusal the Mac gave stays refused, since the Mac has not changed;
and the Mac keeps a thumbnail's connection open (`RemoteRouter.data(closesConnection: false)`),
because a ≤256 px JPEG sits far under the send high-water mark that closing a whole file guards.
A lost thumbnail now leaves an `attachmentPreviewFailed` record with `kind: thumbnail`, the
transport and origin it was lost on, and `detail: transient` or `terminal`, where before it
reached only the unified log.

**A closing response must finish its stream before the socket is retired.** An iPhone report on
10 Sep 2026 showed six `url.-1005` image failures while the terminal stayed connected. The matching
Mac LAN logs showed successful TLS handshakes followed by cancellation 1–2 ms later, with response
bytes still in flight. Both ordinary and throttled loopback TLS downloads passed, so neither is
proof that an immediate cancellation is safe on the LAN path. `RemoteConnection` had treated
`NWConnection.SendCompletion.contentProcessed` as permission to cancel the entire connection.
That completion releases the submitted buffer; it does not prove that the reader has the response.

Closing HTTP writes now use `NWConnection.ContentContext.finalMessage` and leave the read side
alive until peer EOF or the existing HTTP deadline. This is the staged teardown described by
[RFC 9112 §9.6](https://www.rfc-editor.org/rfc/rfc9112.html#section-9.6). During that drain, incoming
bytes are discarded without accumulating or routing another request, and no further writes are
admitted. The 24 MB attachment cap, send backlog caps and connection admission cap still apply;
there is one receive chunk and one deadline per connection, with no additional retry, timer or
body copy. WebSocket close behavior is unchanged.

`RemoteConnectionIdleTests` pins the lifecycle over real sockets: the write stream ends while the
read side remains alive, pipelined and late requests are not routed, a peer close releases the
socket, and a peer that never closes still reaches the deadline. `RemoteListenerTLSTests` also
checks exact, decodable thumbnail and full-image bytes near the reported 140 KB size and above the
WebSocket backlog ceiling, directly and through a bounded 4 KiB-at-a-time TLS tunnel.
The idle test fixture waits for both its client and listener to report cancellation before the
next case binds a port. Network.framework cancels them asynchronously; without that wait, a full
suite run intermittently reached `connectx` with `EADDRINUSE` during test setup, before the idle
timer was exercised.

**A page stops asking for its bytes only once it holds them** — never because an attempt is
already running. `RemoteAttachmentPreviewLoad.shouldRequestBytes` is the whole rule, and it
takes no in-flight flag, because the page shipped with one and it was how a preview could
strand. SwiftUI cancels a lazy page's `.task` the moment the page leaves the retained window;
the cancelled attempt is suspended off the main actor, so it cleared `isLoading` only after
hopping back — *after* SwiftUI had already started the page's next task in the same layout
pass. The retry read a stale `true` and returned without asking, the cancelled attempt then
cleared the flag with nobody left to read it, and the page kept its loading placeholder for as
long as it was on screen: no bytes, no error, no **Try Again**, and — because cancellation is
correctly not a degradation — nothing in the journal either. The reported shape was an image
whose ledger thumbnail drew and whose page never did, which is exactly the asymmetry: the
ledger's own store already separates a cancelled request from a failed one so the next
appearance retries, and cells reappear constantly while a page gets one chance.

So the page takes its chance more than once. `RemoteAttachmentPreviewContent` runs its load as
an identified task keyed by both current-page state and the selected route. The attachment a
person is actually looking at therefore asks again when it becomes current, and a preview still
mounted over a failed origin asks through the recovered client when host refresh selects its
replacement. A page that already holds its bytes costs that nothing. Two overlapping requests for
one 24 MB-bounded file cost a duplicate GET; a page that stops asking costs the person the file.

Browser approval requests appear automatically over the open iPhone chat as soon as the agent
is waiting, and remain available in **Workspace → Browser**,
even if it has not opened its first tab yet. The paired owner can allow or deny origin access,
confirm sensitive actions and approve website-data clearing there, using the same choices and
wording as the Mac. Answering on either device retires the shared request and closes the Mac
sheet. Guest approval privileges do not extend to the Mac's browser. Requests are cancelled
when the turn ends, the process exits or the session becomes unavailable, and expire after five
minutes. Browser notifications use the existing permission preference and delivery channels;
they name no URL or page content. Tapping one opens the chat and fetches the current question.
Public builds provide live notification delivery; background APNs requires a configured
development push provider. Native-tool and
browser permission notifications have separate internal lifetimes. System-owned macOS and
Keychain prompts are not remotely answerable.

**Every host-owned approval an agent waits on reaches the phone the same way** (2026-11-16).
Control of a simulator, a Device Logs tap, moving the chat to another checkout, deleting build
output, a traffic-capture client and the warning before a macOS permission are queued in
`HostApprovalRequests` beside their Mac sheet (`HostApprovalPresenter` is the drop-in for
`ConfirmationAlert` wherever the answer unblocks an agent), and the first device to answer settles
them. The request keeps the browser grant's wire shape, `RemoteBrowserPermissionDTO`, with a
`source`: the phone keeps browser grants in Workspace → Browser and shows every other source over
the chat, and a phone that predates the field shows them all as it shows a browser grant. Only the
title, the message and the button titles cross; what a sheet holds in an accessory view is written
into the phone's copy (`remoteMessage`), and a question too long for the phone is asked on the Mac
alone rather than shortened. While anything is queued the chat reads as waiting for its person
(`awaitingHostApproval`), and each source has its own whole alert sentence, localized on the phone.

**A macOS security prompt is at least announced** (`SystemDialogWatcher`). SecurityAgent publishes
no accessibility tree to other processes and ignores synthetic input, so a Keychain or
administrator prompt can only be answered at the Mac, and which process raised it is not
observable. While a chat has a turn open and a paired phone can be told, Threading looks once every
two seconds, off the main actor, for an on-screen SecurityAgent window the size of a prompt (owner
names need no Screen Recording grant; titles are never read). Two agreeing looks raise one alert,
**Your Mac is showing a security prompt**, routed to the most recently used of those chats and
naming them as ones that *may* be waiting; two agreeing misses withdraw it.

When an agent opens or navigates a browser
tab, the phone never changes screens: the account disc takes one quiet breath (a scale phase,
since a brand mark is not a symbol and takes no symbol effect) and an unread
dot. Opening **Browser** presents a full-screen reader above the Workspace drawer, including
when opened from a browser notification. The preview fills the available width without card
padding; Close returns to Workspace. This remains a host-only surface: Threading owns tab
identity, privacy, capture authorization and navigation, and the remote theme supplies chrome.
The reader follows the active Mac tab until the user explicitly selects a tab. It retains one
bounded preview, with no new polling or page-sized view tree. Browser follows the
Mac-owned tab through bounded, read-only snapshots; clicks, scrolling, and form entry continue to
run only on the Mac and merely refresh an already visible follow view. The pixels are the Mac's
own, so a page the phone could never reach, such as a dev server on the Mac's localhost or a host
inside a VPN only the Mac is on, previews like any other; the follow preview never resolves the
page's URL. An explicit link-menu action asks the authenticated Mac for the
selected shared tab's current HTTP(S) URL, then opens it in the iPhone browser, presents the
system share sheet, or copies it locally. The browser may need its own sign-in and network route;
the follow preview remains Mac-owned.

**Browse on iPhone** opens an independent interactive browser above that reader; closing it
returns to the unchanged Follow view. Public URLs use the system Safari browser presentation.
Localhost URLs use an iPhone `WKWebView` whose Network proxy configuration matches the original
host. A loopback-only phone forwarder carries CONNECT through the current Mac route, retaining
the Mac certificate pin in the app process. The Mac issues a random preview capability only to
the paired owner, for the selected shared tab's exact local host and port. CONNECT validates that
capability and consumes the proxy headers before forwarding site bytes. Page assets, forms and
WebSockets keep the original origin; HTML is not rewritten and Mac cookies are never exported.
Other local ports are refused. Public subresources go directly from the phone. Local previews
use a fresh website data store so separate Macs cannot share localhost cookies.

This is a host-only surface: Threading owns destination admission, proxy credentials, TLS trust,
privacy, navigation and lifetime; the remote theme owns the local browser's application chrome,
while Safari and WebKit retain their system/page controls. A preview ends when dismissed, the
session becomes unavailable, owner authority is revoked, or its one-hour lifetime expires.
Unclaimed capabilities expire after 30 seconds. At most 16 capabilities and eight connections per
capability are retained, within the remote server's existing connection ceiling. One cancellable
two-second monitor checks at most 16 in-memory authority/session records; explicit dismissal
revokes immediately. Each byte direction waits for the previous write before reading another
bounded chunk. No site response is collected or decoded by the host UI actor.

Local previews require a native TCP route (LAN/VPN, Tailscale or Hosted Direct); an HTTP-only
relay cannot carry CONNECT. The Mac must stay awake, and dev servers that use another hard-coded
localhost port need their own tab/preview. Self-signed website HTTPS keeps WebKit's normal trust
checks. This feature does not add a website preview to the browser-only remote client.

Routine browser mutations
do not repeatedly animate the badge. Private tabs remain generic in the list and never send
pixels to the phone. Browser state, checkout reads, and attachment previews are owner-only.
Attachment metadata is fetched first and the selected image or PDF body is fetched on demand.
Attachments are bounded to 24 MB per file and accept only real supported files whose
symlink-resolved path remains inside that session's checkout.

When an interactive iPhone opens a Claude Code UI or Codex UI terminal, the phone's visible
SwiftTerm grid temporarily owns the shared PTY size. The Mac sends the ordinary terminal
resize/SIGWINCH to the agent, which redraws its real TUI at mobile width; the iPhone renders the
relayed ANSI stream locally rather than receiving a scaled screenshot. The Mac shows
**Fit to iPhone · columns×rows** while this lease is active and explains that its desktop size
returns *shortly after* the remote view closes — see the grace period below. Rotating the phone
updates the lease, and a departure that is not taken back restores the newest natural Mac grid
(or another phone that is still controlling the session).
In Focused mode only the controlling person's devices participate in that resize lease, so a
watcher's narrow window cannot reflow the controller's TUI. Moving between advertised routes does
not change the person's control identity; reconnecting receives the Mac's authoritative current
mode before input is accepted.

**A released lease is held for a grace period rather than dropped.** A lease change is a real
`SIGWINCH` and a full TUI repaint, and backgrounding the iOS app drops the socket exactly as a
deliberate close does — so a glance at a notification and a return cost a working agent two
reflows in each direction. On release the lease becomes *expiring* and its grid still counts in
`resolvedViewport`; a request from the same device inside the window cancels the expiry and
applies **no** viewport change at all. On expiry the grid drops and the Mac restores exactly as
it always did. The intersection rule below is untouched: this changes only *when* a lease ends.

Keeping the last grid indefinitely — "the phone set it, so leave it there" — was considered and
rejected. It trades a flap for a stuck state: a Mac pinned at iPhone width with no phone
attached, a banner that is either a lie or has nothing left to close it, and no obvious way for
the person to work out what happened. A grace gets the whole benefit for the case that hurts and
ends on its own.

Three properties make it safe:

- **The pending lease is keyed by device, not by connection.** A reconnecting phone is a new
  `RemoteConnection` object and would fail to match its own pending release, which is precisely
  the case this exists for. Identity is the authenticated peer's `deviceID`; a connection that
  authenticated without one cannot be recognised on its return, so its release stays immediate.
- **The grace holds a grid, never a subscriber and never an authorization.** A held lease keeps
  no socket subscribed, keeps no peer permitted, and never appears in `followers(of:)`. Discard,
  archival (`closeUnavailableSessions`), turning Remote Access off, and any loss of write
  permission drop it **immediately** rather than at expiry. The releasing peer's authorization
  is kept on the expiring entry for exactly one question — may this device still write? — and a
  `false` ends the lease; it never grants anything. In Focused mode that means the 30-second
  `focusedControllerDisconnectGrace` ends a departed controller's viewport lease too, ahead of
  the longer window, which is correct: once control is back with the Mac owner, the phone that
  left is not a client whose grid the PTY answers to.
- **A mirror that is being torn down cannot hold a grid**, because nothing would be left to
  expire it. The last subscriber leaving a mirror that does not survive puts the terminal back
  to its Mac frame before the mirror goes.
- **A Mac renderer looking at the chat cancels held grids.** A disconnect while that chat is
  selected restores the desktop grid immediately, and selecting it after a grace began ends the
  hold then. This affects departed devices only; an iPhone that is still actively rendering
  remains a participant in the shared-grid intersection.

Agent sessions and standalone project terminals share one implementation of all of this.
`Remote viewport lease held` and `Remote viewport lease expired` are written to the event log
beside the existing applied/released lines, with the surface, the grid and a pseudonymised
device.

**The window is a behavioural setting with no Settings row** — registered in
`AppSettingDefinitions` with no `presentations`, so its `remotePolicy` is `.hidden` and it
neither produces a row nor crosses to the phone's settings mirror. It defaults to **120 seconds**:
long enough for a notification glance, an app switch, a lock and unlock or a walk between rooms,
short enough that a phone genuinely put down leaves the Mac wrong for at most two minutes with a
banner on screen saying why. It is read at release time, so a change takes effect without a
relaunch:

```bash
defaults write codes.threading remoteViewportLeaseGraceSeconds -int 30
defaults write codes.threading remoteViewportLeaseGraceSeconds -int 0   # kill switch
```

`0` is a legal value and means "release immediately", reproducing the behaviour the grace
replaced. Validation **clamps** rather than refuses (0–900 seconds): the nearest allowed delay is
what somebody typing a number meant, unlike a listener port, where the number *is* the meaning
and a privileged one has to be refused.

Pinching the iPhone terminal changes its monospaced font on a bounded 9–24 point, whole-point
ladder and saves the result on that device. Whole-point crossings, rather than every gesture
sample, are the only events that can recompute an interactive phone-owned grid and send
SIGWINCH. A view-only phone keeps the Mac's authoritative grid and changes only its renderer's
cell dimensions, so zoom never takes control or reflows the shared TUI. Hardware-keyboard and
VoiceOver increase/decrease actions use the same setting. Font sizing remains host-owned rather
than becoming an extension surface: it controls renderer/PTY geometry, while an extension may
continue to customize only the content it owns.

Terminal-backed sessions keep the ordinary system navigation transition, including interactive
Back, without making that transition terminal layout. `RemoteTerminalLayoutView` retains one
settled SwiftTerm width and lets the navigation container clip it while the destination travels;
otherwise every intermediate width would become a grid, a viewport message, a PTY
resize/SIGWINCH and a full-screen agent repaint. A width commits only after the navigation
coordinator ends with the terminal still on screen, or an ordinary resize holds still; a successful
Back discards its outgoing proposal before teardown. The inset is inside that host, so its retained
width is the terminal's real content width rather than the whole screen. Native conversation rows
need no corresponding boundary because they do not control a remote process viewport.

**Only a settled grid becomes a lease.** Whole-point crossings bound the pinch locally, but a
single gesture still crosses many points — the Mac's journal recorded nineteen `Remote viewport
applied` entries from one pinch, each a soft reset, a full scrollback reflow and an agent
repaint, and the hellos queued behind that churn took seconds, which a phone experiences as
"entering a chat is very much slower" precisely when the font is small and the grid is large.
`RemoteSessionConnection.updateTerminalViewport` therefore applies every crossing to the local
renderer immediately but leases to the Mac only the first grid of a lease (so entering sizes the
agent at once) and thereafter the grid that has held still for
`RemoteMobileConnectionDefaults.viewportSettleDelay`. The browser client has debounced its fit
for the same reason all along. For the same event-frequency reason,
`TerminalViewRepresentable.apply` installs a terminal theme only when the theme actually changed:
`updateUIView` runs for every published change on the connection, and reinstalling an identical
palette clears SwiftTerm's attribute caches and repaints every visible cell cold.

**A joining client states how much replay it can keep.** The phone's emulator holds SwiftTerm's
default 500-line scrollback, so the Mac's whole 512 KB ring was parsed in full and immediately
trimmed down to that — 330–350 ms of main-thread time on every chat entry, most of it thrown
away. The `auth` frame may therefore carry `replayBudget`, a statement about the client's own
emulator rather than a request for a privilege, and the Mac holds it to its own range like every
inbound value: a stated budget is clamped up to `minimumTerminalReplayBudgetBytes` (16 KB, a
floor on history so the ask still buys scrollback worth having — screen exactness never depends
on it) and down to the ring's 512 KB, the most any client is replayed. The field must be a JSON
integer: the auth decoder is strict, so a float would refuse the whole frame rather than just
the field.

**A client that states a budget is sent history, not output.** The budget used to cut the ring,
and the phone got its newest bytes behind CAN. But the ring is raw output drawn for whatever grid
the PTY had when it was written — the Mac's window whenever no phone held the viewport, which
includes the repaint after every phone that left and an overnight compaction's re-render — and
the phone parsed it at its own grid. Claude Code reaches every run of text with an absolute column
move (`CSI n G`). At 68 columns each move past the edge stopped on the last column, so every word
beyond it put its first letter at the right edge and the rest on a line of its own ("P|er
O|lsson h|ade" down the screen), once for each repaint in the tail; a repaint of the Mac's
135-column screen wrapped its rows and scrolled them into the history as well. No tail can be
made right afterwards, because the grid it needed is gone.

So the history is rendered from the Mac's emulator, which read every byte at the grid it was
written for (`RemoteScreenSeed.history`). The newest scrollback rows that fit in
`terminalHistoryCellLimit` cells are copied under the same lock as the screen — one repaint of
the largest leasable grid, about 300 rows of a 135-column window, because the copy and its
encoding run on the main actor and cost what the cells cost. Each logical line — a row and the rows an
auto-wrap continued it into — goes out as text with its attributes and a CRLF, newest first
within the budget so a cut drops whole lines from the oldest end, and the client wraps each at its
own width. A row Claude drew for the Mac's width still reads at that width; the phone wraps it as
any narrowed terminal would, with every word intact. The seed starts from nothing: CAN for a
parser that queued output left mid-sequence, the normal buffer, ASCII in G0, an erased screen and
an erased scrollback. Its lines are written inside a scrolling region over the top two rows,
where each line feed at the region's bottom moves the top row into scrollback, so every line
lands in history whatever the client's height and the screen is left blank — the repaint that
follows erases in place and would drop anything left on it. The history is read from the
emulator, which runs one main-queue hop ahead of the ring, so it is sent from the main queue
*behind* any broadcast the ring had not yet absorbed, and erases whatever those bytes drew.
`Remote history replayed` records its size and the budget in the journal.

An interactive client that will lease its own grid is not sent a repaint of the Mac's at attach:
in a smaller grid the Mac's rows would wrap and scroll into the history just written, and its
hydration boundary (below) restates the screen at the leased grid before reveal. A view-only
client and a standalone shell, which have no boundary, get the repaint after the history; it
selects ASCII into G0 before painting for the same reason the history does. The mode seed still
has the last word. Back-compat runs both ways with no protocol bump: a client that omits the
field — every earlier build, and the browser client — receives the whole ring byte for byte, and
a host that predates synthesized history cuts the ring for a budget as it did before.

**A current host says when initial terminal presentation is complete.** Replay completion alone
is not enough for an interactive phone: its first final-width viewport sends SIGWINCH, and Codex
or Claude can repaint the entire application after an arbitrary scheduling gap. A host advertising
`terminalHydrationBoundary` therefore accepts a request id on each `viewport` generation sent
before reveal, observes the resulting PTY output on the Mac, and queues a final screen seed, mode
seed and `terminalReady(requestID:)` after the local burst settles. WebSocket ordering makes that marker a
proof about every earlier binary frame; network packet timing is not used as a repaint heuristic.
The phone reveals only the marker matching its current viewport transaction, and if SwiftTerm has
not mounted yet, the marker waits until its buffered output has been delivered to the renderer.
A view-only terminal has no viewport lease and receives an untagged boundary after attach.

PTY applications expose SIGWINCH but no portable "repaint finished" acknowledgement, so the host
uses bounded local timing: 200 ms quiet after the first resize output, one second if the application
does not repaint, 400 ms after its first output for an application that never goes quiet, and three
seconds whatever happens, always followed by a fresh authoritative screen seed. The phone keeps a four-second failure escape. Compatibility remains additive: an
older phone ignores the feature and marker; a current phone connected to an older host retains its
one-second input-silence fallback.

**A reconnect keeps the old screen until the new one has arrived whole.** Backgrounding drops the
socket, and the reconnect on return receives the Mac's authoritative ring again, so the mounted
SwiftTerm must be reset before that replay replaces its state. Resetting at connect time is what
produced the resume sequence *old text → blank → "Opening chat…" → new text*. A terminal that has
already drawn something (`hasPresentedTerminalOutput`) now holds the reset and the replay in the
connection's buffer and delivers them together the moment hydration completes — the boundary
above, or its timers — so the last screen becomes the new one in a single frame. While the hold
lasts, the terminal surface stays on display dimmed and softened under a small "Reconnecting…"
plate rather than hidden behind a full loader; a first opening, with nothing to keep, shows the
loader on the terminal's ground as before. The hold is also released early if the SwiftTerm view
attaches mid-reconnect (nothing to keep yet) and dropped if the connection ends first (the next one
asks for the ring again). Separately, the session socket reconnects the moment the app becomes
active instead of serving out a backoff that was counting while the app was suspended.
`RemoteTerminalViewportLeaseTests` proves both the hold and the untouched first-open reset.

**A replay snapshots the live screen, never the Mac's scrolled viewport.** SwiftTerm's default
diagnostic snapshot copies rows from `yDisp`, while the cursor and incoming PTY addressing use
`yBase`. With the Mac one row into history, combining those rows with that cursor puts resumed
typing on the divider above the displayed prompt. `TerminalSession.remoteTerminalSnapshot`
requests `.liveScreen` so the rows and cursor share an origin, without scrolling the Mac or
changing its selection. The same origin is used for the PTY host's detach seed. The copy still
visits exactly one grid (normally 80×24; a 240×120 remote grid is the stress size), at the existing
snapshot boundaries, independent of history depth. `RemoteScreenSeedTests` replays the shipping
session snapshot and continues typing, with separate deep-history and alternate-screen cases.

**What the terminal shows while its content is not yet the truth is three rules, held in one
resolver.** They were right by accident once and lost in a view change, so
`TerminalSurfacePresentation.resolve` is where they live and `MobileTerminalPresentationTests`
holds every row: opening a chat that has a picture of its last screen shows the picture softened,
with the loader over it once the wait has lasted half a second; opening one with no picture shows
the loader at once; returning to a live screen — a reconnect, or the lock from leaving the app —
keeps the live screen softened, again with the loader only after that beat. A live screen outranks
a stale picture, and nothing is shown over a screen that is not loading. The picture is
`MobileTerminalSnapshotCache`: the terminal container keeps a quarter-resolution image of itself
as it leaves its window (a pop, a surface switch), a handful of chats, dropped under memory
pressure and never persisted, so a cold launch shows the loader.

The lock starts as the app *loses the front* (`willResignActive`), not when the reconnect begins:
on return iOS first shows its own snapshot of the app, and a lock applied on `didEnterBackground`
raced that snapshot and let sharp old text flash. The switcher card is therefore the softened
screen too — and the loader plate is shown only while the scene is active, so the card is the
softened screen alone. A resign that never became a background — a paste prompt, Control Center,
a notification pull — releases the lock the moment the app is back, nothing having happened to
the socket. A real background is judged by its length on `didBecomeActive`: longer than thirty
seconds reconnects outright, because the Mac has almost certainly dropped a socket the phone's
side still thinks alive; shorter asks with one ping and a one-second deadline, so a quick app
switch does not replay for nothing. A reconnect that was already waiting starts at once, and
hydration completing releases the lock. A reconnect also keeps what the last hello established
(server features, atomic-submission and input-control support, the roster) until the next hello
replaces it: clearing them at connect time computed every terminal into the `.none` input mode
for the reconnect, which resigned the keyboard and unmounted the line composer someone was typing
in. `RemoteTerminalViewportLeaseTests` proves the prompt release and the long-background
reconnect that keeps the screen.

A previously connected session presents “Reconnecting…” throughout automatic retry backoff and
route lookup, including the snapshot shown when returning from another app. The socket failure
remains in diagnostics; if route recovery returns no client, the original failure becomes visible
again and the resume hold is released. Activation and manual retry enter the connecting phase
before asynchronous route discovery. A cancelled recovery cannot overwrite a newer connection or
a closed screen. These transitions retain the existing session identity and terminal replay.
Recovery status is host-owned and uses the existing themed chrome. Each transition updates one
connection and retains one failure value; it performs no transcript scan or additional I/O.
`RemoteConnectionFailureTests` covers backoff, activation, failed recovery and cancellation;
`terminal-reconnecting` and `terminal-recovery-failed` capture the shipping session-detail chrome.

**The chat says who can see it.** For a long time the app could report that a session was
shared and nothing else — not who accepted a link, not whether anyone was on it, not how many
links were still lying around unused. That was a privacy gap and a debugging one: two clients
quietly holding the same terminal is what made the grid flip between sizes, and the only way to
notice was to screenshot the corner card.

The session status card grows an `eye` row whenever the chat is reachable from outside this Mac
— `2 following` while somebody is on it, `Shared` while only a link exists. It opens
`SessionSharingViewController` in the side pane, which groups by the lifecycle rather than by
source, because a link, a person and a connection are three different things with three
different verbs:

| Group | What it holds | What you can do |
|---|---|---|
| **Watching now** | live sockets, from `RemoteSessionMirrorRegistry.followers(of:)` — guests and the owner's own paired devices alike | nothing; a connection ends by itself |
| **With access** | members who accepted an invitation and are not here, from `RemoteAccessCoordinator.access(for:)` | Revoke, which asks first |
| **Invited** | invitations nobody has used yet | Copy, Revoke |

A member who *is* watching appears once, in the live group, where there is more to say about
them — both sources know that person, and listing them from each reads as two people with one
name. The owner's paired devices carry no Revoke in a single chat: they are paired with the Mac
rather than members of that share. The section links to Settings, where the device itself can be
revoked.

Revoking a person is a `ConfirmationPrompt` case (`revokeChatAccess`, `alwaysAsks(.irreversible)`)
because the way back is a *different* action the owner has to know to take — the invitation was
single-use, so letting them back in means sharing again. Withdrawing an unused link asks nothing:
nobody has become anybody yet.

**Clients say what they are.** `RemoteClientMessage.deviceName` is an optional, additive field on
the auth frame — the iPhone sends its model, the browser a user-agent-derived label — so rows read
"iPhone" or "Safari on Mac" rather than a column of UUID fragments. It is a label and never an
identity: `device` is what authorization binds to, and the host runs the label through
`RemoteInboundPolicy.normalizedDeviceName`, which is the member-name rule. A client that predates
the field omits it and the pane falls back to the pseudonym the diagnostics log uses, which is why
this needed no protocol bump.

**Two clients settle on the grid both can show**, not on whichever asked last. One PTY has one
size, and the Mac broadcasts every grid it applies to everybody watching, so last-writer-wins had
no fixed point: the client that could not display the new grid answered by re-asking for its own,
the other answered that, and the agent was reflowed and repainted several times a second for as
long as both stayed open. `RemoteSessionMirrorRegistry.resolvedViewport` takes the intersection —
the smallest column and row count across every lease, live or inside its grace — which every
viewer can see whole and which does not depend on arrival order. A second viewer joining costs
one resize; a viewer leaving and coming straight back costs none.

**A remote-controlled terminal is laid out at a pixel size that disagrees with its grid**, so
every AppKit layout pass proposes a grid nobody asked for. Suppressing the PTY resize is not
enough, because SwiftTerm has already reflowed the emulator by the time the process is consulted,
and putting it back runs the resize path again — which ends in `softReset()`. A full-screen agent
therefore lost its scrolling region on every pass, including passes that set the identical frame,
which is what the Fit-to-iPhone banner's own text change caused. Both sides now answer
`shouldApplyFrameSizeChange` — a fork seam ahead of the emulator, not behind it — so a managed
grid is never left, even briefly. `EmojiFixedTerminalView` keeps `shouldApplyProcessSizeChange` as
the second gate, on the PTY rather than the renderer. Re-applying an unchanged lease is not a
resize either, for the same soft-reset reason. Font assignment has to enter that same early seam:
SwiftTerm's original `resetFont()` called `resize` directly and therefore bypassed the managed-grid
answer. It now recomputes iOS cell dimensions through `processSizeChange`; a view-only renderer can
refuse the grid change while still invalidating its glyph, accessibility and scroll geometry.

Every applied grid is written to the event log as `Remote viewport applied` with the grid, the
number of clients holding a lease and the number of grids still held inside their grace.
Diagnosing the argument above meant reading it out of screenshots, because nothing recorded what
the clients had asked for.

**Scrolling a mirrored TUI needed both halves of what the Mac does, and the phone had neither.**
An agent's terminal is scrolled two different ways depending on who owns the wheel. When the
program tracks the mouse — Claude Code does — the wheel belongs to it and it moves its own
transcript; otherwise the wheel moves the terminal's local scrollback. On iOS SwiftTerm draws the
whole buffer inside a `UIScrollView`, and it pinned the offset to the bottom on every emulator
scroll, so a session that was producing output could not be scrolled back at all: each line undid
the drag. A drag over a mouse-tracking program was reported as a press and a drag, which is a
selection gesture and moves nothing. Both are fixed in the fork — see
[`dependencies.md`](architecture/dependencies.md) — and the touch mapping now reads: one finger
scrolls the program when it is tracking the mouse and the mirror's own scrollback when it is not,
two fingers always scroll the mirror. Knowing *whether* it is tracking is the next paragraph:
until the modes were stated at attach, a phone that joined a running agent believed nothing was.

When the terminal owns that local scrollback and the viewport is above its live end, the iPhone
shows one floating down-arrow over the lower trailing corner. It returns SwiftTerm to the live end
and resumes following. A tap first cancels UIKit's active pan or deceleration, because returning to
the live end is a semantic reset rather than a new destination for the old gesture's velocity. The
arrow is deliberately absent while the TUI owns one-finger scrolling
(mouse tracking or an alternate buffer), because in that state Threading cannot truthfully say
that the TUI has more content below. Its presence reads SwiftTerm's exact reachable end and input
mode in constant time; it does not inspect scrollback or send a PTY message.

**The sticky modes are stated at attach; the ring cannot be trusted to carry them.** A joining
client is seeded with a repaint of the *visible screen* (`RemoteScreenSeed`), which carries no DEC
private modes, and in front of that seed is a 512 KB window over raw output. A TUI arms its modes
once, when it starts, so by the time a phone connects those sequences have long rolled out of the
ring. Each of them decides how the *client* behaves, and each failed the same way: the phone's
emulator sat at `mouseMode == .off`, so it swallowed every tap and gave one finger its own mirror
rather than the agent's transcript; the key bar asked that same emulator whether an arrow should
be SS3 or CSI (DECCKM) and got the wrong answer; a paste went out unbracketed, which runs a
multi-line paste line by line.

`RemoteTerminalModeSeed` states them instead. `RemoteTerminalState.modes` — mouse tracking and its
encoding, application cursor keys, bracketed paste, and kitty keyboard-enhancement flags — is read
off the Mac's live emulator, and `attachTerminal` sends the mode statement **after** the ring,
because the ring is replayed history and history holds modes that stopped being true: an agent
that has since exited to a shell would otherwise leave the phone reporting clicks into a prompt
as pasted escape text. The statement is authoritative rather than additive — every tracking mode
and every encoding is reset before the ones in force are set, kitty flags are replaced even when
the answer is zero, and tracking is set last, because resetting an encoding also stops tracking
on this emulator.

**A tap also has to be the button a TUI listens for.** Two things in the fork stood between an
armed phone and a click. iOS encoded every tap as xterm button 1, the *middle* button, where the
Mac passes `NSEvent.buttonNumber` and sends 0 — so the phone was pressing something no program
answers, and "click to go to bottom" ignored it. And the gesture as a whole was gated on the
terminal holding the keyboard, so the first tap after the keyboard was put away was spent taking
it back. A tap over a tracking program is now that program's left click, press and release
together, and it leaves focus where the person put it; `TerminalKeyBar` carries the way back to
the keyboard in both directions rather than only the way out.

**The way back has to be reachable, twice over.** The bar's show control read
`terminalView?.canBecomeFirstResponder` as a computed property over an unpublished weak
reference, and both of its inputs change outside SwiftUI's sight — the terminal attaches only
after the bar's first render, and input mode can flip on a live view — so nothing ever
invalidated the bar and only the dismiss half appeared. `TerminalKeyBridge.canShowKeyboard` is
published now, refreshed on attachment and after `setAllowsKeyboardInput`. And because a control
on a bar is not where a decade of muscle memory reaches for a keyboard, a **double tap** on the
terminal takes it back too: over a tracking program the pair's first tap is still that program's
click (the single-tap recognizer fires on it regardless), and the second tap answers the person
instead of repeating the click. With the keyboard already up, or nothing tracking, a double tap
keeps its old meanings — the program's click and word selection respectively.
`RemoteTerminalTapTests` pins all of it.

**The keyboard comes back if the chat was left while writing, and recently.** An interactive
terminal took the keyboard on every creation, and a return from the background kept whatever iOS
had restored — two rules that read as none. `TerminalKeyBridge.keyboardWantedUp` is what the
person asked for: raised whenever the terminal or the line composer takes the keyboard, lowered
only by the bar's own dismiss; a pop, a sheet, an input-mode switch or the app going away hide
the keyboard without touching it. The chat's continuity record keeps that answer and when it was
given (`terminalKeyboardWasUp`, `terminalKeyboardLeftAt` — disposable, position-like fields)
when the chat is left or the app resigns. `MobileTerminalKeyboardMemory` decides on reopening: the
keyboard comes up only if it was wanted less than thirty minutes ago, into the terminal or the
composer as before; otherwise a chat opens with the keyboard down. Returning from the background
needs no memory: the terminal is no longer rebuilt on reconnect, so iOS restores the responder it
had. `MobileTerminalPresentationTests` pins the recall.

**Selecting text had to survive the thing being selected.** SwiftTerm's iOS view cleared the
selection on every line feed whenever the program tracked the mouse — which on the phone is
whenever it can type, and which is exactly while an agent is printing the lines someone is
trying to select. The Mac's view had already replaced that with the honest rule, and the fork's
iOS view now shares it: a selection is dropped only when the buffer rows it names stop holding
the same text, because a full scrollback recycled from the top or the alternate screen scrolled
in place; output that merely appends beneath it leaves it alone. The gesture changed with it. A
**long press selects the word under the finger directly**, with handles, and brings the edit
menu up when the finger lifts — moving before lifting extends from that word, a press inside an
existing selection keeps it — instead of a "Select" menu standing between the finger and the
word. It never takes the keyboard: the old path called `becomeFirstResponder` because the
pre-iOS 16 menu controller could not show without it, so a view-only phone, whose view refuses
first responder, could not copy at all. The menu is `UIEditMenuInteraction` now, an interaction
on the view rather than a responder-chain service, and it takes the system's own localized
Copy / Select All / Paste when the system offers them. Over a tracking program the first tap is
still that program's click and a double tap still asks for the keyboard; neither route moved.

**The selection becomes part of the message, not only the pasteboard.** Beside Copy the menu
offers **Add to message**, the fork's one host seam here (`extraSelectionMenuActions`). The
selected text becomes a chip — "2 lines" and the first line of it — and the highlight is
cleared as Copy clears it, because the buffer keeps moving under the range and the chip is what
gets sent; the chip's × is the cancel. In the independent composer the chip rides with the
draft and Send delivers both. Under a direct-input TUI the chip stands above the key bar with an
insert control, as staged attachments do, and inserting types the lines at the TUI's cursor
without Return. Both paths wrap the lines in bracketed paste when the program has turned it on
(`RemoteTerminalSelectionQuote`, ThreadingRemoteKit), which is what keeps an agent's prompt from
reading every line break as Return — Claude Code shows the block as one "[Pasted text]" token —
and go in as typed otherwise, exactly as a paste would. A view-only phone is offered Copy but not
the quote and not Paste, since nothing it sends arrives. `RemoteTerminalSelectionTests` and
`RemoteTerminalSelectionQuoteTests` pin this; the `terminal-selection-quote` evidence capture
shows the handles, the themed selection and the chip together.

**The draft box needed the same rule, and did not have it.** The quotes were delimited and what
was *typed* beside them never was — and the host writes a submitted line into the PTY as it
stands before appending Return, so a draft carrying a line break arrived as several Returns: the
first line submitted and the rest landed in whatever the agent asked next. `submissionText`
delimits a multi-line draft too, whether typed with Return in the iPhone's Compose editor or
pasted, trimming the blank edges the host's own trim can no longer see past the delimiters.
The quotes stay a separate block from the instruction rather than being folded into one: an
agent's prompt collapses a
pasted block into a single token, and burying "fix this" inside it would hide what was asked.
`RemoteTerminalPaste` owns the delimiters and the 64 KB write bound now, shared with
`RemoteAccessDefaults.maximumTerminalInputBytes` so a client can ask the host's own question
before sending rather than pasting into silence.

**And the TUI's paperclip carries the clipboard too.** Under a direct-input TUI **From
Clipboard** does the obvious thing for what it finds: files take the upload route, because a
program reading a PTY has nowhere to put a picture, and text is typed at the cursor as one paste.
That second half is the edit menu's own Paste reached without the long press — worth having on a
screen where the thing being aimed at is one prompt line an agent is drawing over. A clipboard
that emptied between the entry being drawn and being chosen says so, and so does one holding more
text than a single write carries; a raw terminal write is acknowledged by nothing, so silence
would otherwise be the only answer.

**A pick is finished when its last file is, not its first.** Uploads start as each file is read,
and the pickers read them one at a time across suspensions — a photo may still be coming down
from iCloud. Insertion waits for the whole pick as well as for the tray to settle, because
without that the first photo's upload could finish inside the gap before the second was staged:
it went in alone, the acceptance that followed cleared the tray, and clearing cancels uploads
still in flight. Three photos chosen, one inserted, two gone and nothing said. A Mac that answers
**busy** is waited out rather than emptied — busy means one submission is already in flight, the
bytes are on the Mac already, and the insertion is retried up to twice when the terminal stops
submitting. `rejected`, `unavailable` and `conflict` do clear the staged files, because those do
not become true again by waiting.

**The browser client takes the same lease.** It shipped without one, rendering the Mac's grid at
a fixed 13px into whatever box the window happened to be: a browser narrower than the Mac ran the
session off its own frame and put the rest behind a scrollbar, and only resizing the *Mac* ever
changed it — `term.resize(msg.cols, msg.rows)` was the file's one sizing call, and it takes the
host's numbers. An interactive page now asks for the grid it can actually show, on connect and on
every window resize, clamped to the range the server validates so a request is answered rather
than refused as `invalidViewport`.

View-only clients never resize the process — the server refuses them a lease, which is the point
of the capability. So the browser gives them the other half instead: whatever grid the Mac
settled on, the page shrinks its own type until the whole of it, width and height, is inside the
frame. Height counts as much as width there, because the rows that fall off the bottom are the
live ones. A grid that already fits is restored to full size, which is also what returns an
interactive page to 13px once its lease is honoured.

The browser keeps the rendered terminal visible across a full-screen clear/repaint burst.
PTY bytes can put a clear and its replacement cells in separate WebSocket frames; rendering
each frame immediately made Safari briefly show an empty screen with the cursor at the top.
Only a full-screen clear starts a short bounded hold. The queued bytes are written to xterm
together after 180 ms of quiet, with a 450 ms deadline and a 512 KiB size ceiling; ordinary
output remains immediate. Leaving the terminal cancels the hold and discards its bytes so a
late timer cannot paint them into another session.

The first-run iPhone screen exposes **Settings** before any connection exists. App icon,
notification preferences, in-app presence/typing, the default terminal input style and local
diagnostics are useful without a Mac and stay available from the dashboard's `…` menu after
pairing. The stock icon picker is manual because iOS confirms every icon change; when a connected
Mac uses a built-in style, the picker names that style as the matching choice.

**Settings → Advanced** controls the bounded warm-session pool. Its defaults are two minutes and
five connections — the audit of 4–5 Sep 2026 saw 33 warm resumptions at a 31 ms median against
222 fresh hellos across 44 sessions, several reopened repeatedly, on the old minute and three;
hold time can be set from 5–300 seconds and size from 0–8, with zero disabling reuse. Eviction
is by parking order, which is recency of use: a chat taken from the pool leaves it and is parked
again, at the end, when it is popped. The pool's counters travel in the phone's diagnostics
capture as `connectionPoolMetrics`, so an audit reads the hit rate without asking the phone. Popping a chat parks only its authenticated WebSocket. The host first removes it from PTY
and conversation fan-out, releases its viewport, presence, typing and input-control state, and the
phone retains no terminal renderer. Reopening that same chat resumes through the ordinary hello
and bounded replay/snapshot path. A Mac that does not advertise `sessionConnectionParking` is
always disconnected normally.

**A parked socket is a saved handshake, not a live session.** The chat can stop while its
transport is held — its agent exits, somebody stops it on the Mac, or its process is handed to
`threading-ptyd` — and `sessionResume` starts nothing by itself. Opening a chat therefore settles
readiness first and reaches for the pool only when the chat did not need waking; a chat being woken
opens on a fresh socket, whose `hello` every Mac completes through its startup transaction. The
handshake that costs is nothing beside a process launch, and a live chat — every warm hit there has
ever been — still skips it. On the Mac, a warm resume now runs that same startup-aware attach, so a
socket rejoining a chat that is being woken underneath it waits for the startup rather than being
refused a second before the process exists.

The refusal that remains says which of two different things happened. `sessionClosed` belongs to a
chat that is gone from this client's world — archived, deleted, or out of scope. A chat that is
merely asleep answers `sessionDormant`, and the iPhone says "Reopen to resume on your Mac" rather
than "Session closed on Mac". A shake report on 12 Sep 2026 is why: the phone claimed a chat had
closed on the Mac, and the same chat opened normally eight seconds later. The host had answered a
warm resume through a bare attach, which fails identically for both, and had one word for both.

A third word joins them at the other end of a session's life. `sessionDiscarded` used to tell
every watcher `sessionClosed`, including the socket watching an agent die on the way up — and
"Session closed on Mac" sends the reader looking for who closed the conversation. A session whose
stored `SessionLaunchFailure` is standing answers `sessionLaunchFailed` instead, which the iPhone
words as "Couldn’t start session". The record is retired once a launch outlives its young-process
window, so one standing at a discard belongs to that exit.

**A checkout move replaces a process without ending its shared chat.**
`AgentRuntime.discardForRelaunch` retires the outgoing mirror with a retryable WebSocket close,
without the `ended` frame that disables both browser and iPhone reconnection. The same session ID
and guest membership authorize the fresh connection; a reconnect arriving before the replacement
is ready waits on the existing 60-second host-owned startup transaction. Pending startup waiters
and bounded submission receipts survive, so a lost acknowledgement cannot duplicate a prompt in
the destination checkout. A genuine stop, archival, deletion or launch failure still ends the
socket. Process-exit notifications are checked against the runtime's current surface identity;
neither synchronous teardown nor a late exit from the outgoing process can end its replacement.
This transition normally serves one to three subscribers; its stress bound is the listener's
32-connection ceiling. Each process replacement visits only that session's subscribers and keeps
one bounded startup timer, with no new catalogue scan or client polling loop.
`RemoteDormantSessionStartupTests` covers the real server socket, checkout transaction, delayed
startup, replay receipts, late exits and genuine stop. For the shipping browser companion, run
`testSharedChatReconnectsAfterCheckoutMoveWithoutEndingOrRepeatingInput` with
`THREADING_CHECKOUT_BROWSER_PROOF` set to a fresh directory, then run
`python3 scripts/check_shared_chat_checkout_browser.py <directory>` once its `url` file appears.
It uses Playwright Chromium to verify automatic reconnect, draft preservation and a new accepted
submission, and leaves a screenshot beside the fixture URL.

A fresh socket gets the same words. Until 2026-09-19 only a warm resume was told `sessionDormant`
or `sessionClosed`; a new socket to a chat whose agent had exited got the 4004 close alone, which
the phone read as a lost network and redialled every eight seconds for as long as that chat's
screen lived — 474 attempts at one exited Claude, each also costing a catalogue refresh that chat
openings then queued behind. Every refused attach now sends `ended` with its reason before 4004
(`RemoteServerIntegrationTests.testAFreshSocketToAStoppedChatIsToldItIsDormantBeforeTheClose`),
and the phone treats a bare 4004 from an older Mac as terminal too rather than as a drop.

The same page exposes the evidence for changing those defaults: current and peak occupancy,
reuse hits and misses, hit rate, actual hold timing, holds that ended without reuse, each expiry or
eviction reason, unsupported hosts, and fixed reuse/unused age buckets. These aggregates persist
only on that iPhone and contain no Mac id, session id, title, prompt or per-connection history.
Backgrounding or a memory warning drains the pool; lowering either setting applies immediately.

**A resume the Mac will not perform is refused, not accepted as "starting".** A chat whose agent
died on the way up keeps a `SessionLaunchFailure`, and the Mac's own pane refuses to relaunch it:
selecting the row shows what the agent said rather than spending another doomed process (see
[`launch-failure.md`](architecture/launch-failure.md)). `POST /api/session/<id>/resume` used to
answer `202 starting` regardless, mark the session as starting, and hold the phone's socket in
that transaction — so the phone showed "Opening chat…" for the whole 60-second startup deadline
and then blamed the startup. A shake report on 20 Sep 2026 is the specimen: two taps at 06:40:08
and 06:40:19, `Agent failed to launch` on the Mac after the first, and no launch of any kind after
the second. The route now asks the same question the pane asks and answers
`409 sessionLaunchFailed`, carrying the recognised cause slug as `detail` when there is one; the
phone words that cause itself and shows it in place of the loader.

**Retrying is a decision, and it travels as one.** The refusal's **Try Again** posts
`{"retryFailedLaunch": true}` to the same route, which clears the stored record and launches —
exactly what the button on the Mac's failure surface does, and for the same reason: the record is
the gate, and it is also the only account of what the agent said, so opening a chat never clears
it. A current ordinary open posts `{"retryFailedLaunch": false}`; the present Boolean tells the
Mac that the client can distinguish those two actions. Build 1 sent an empty body for both and
would otherwise repeat the same 409 from its **Try Again** button forever, so bodyless clients
retain the pre-contract retry-on-open behavior. A malformed non-empty body is rejected rather
than treated as legacy. The current refusal, explicit retry, and legacy fallback are pinned by
`RemoteServerIntegrationTests.testResumeOfAFailedLaunchIsRefusedWithItsCauseRatherThanAcceptedAsStarting`
and the adjacent retry/compatibility cases.

**A connection the host ends is not an opening that succeeded.** The hold that keeps a terminal's
first screen from arriving in pieces used to outlive the socket: the same 20 Sep report shows a
chat whose `hello` arrived, whose Mac closed it 306 ms later with `sessionClosed`, and whose
opening span was nevertheless journalled `succeeded` by `ceiling` four seconds afterwards, over an
empty terminal still wearing the loader. An `ended` frame now ends the hold and the span together,
so the screen shows what the Mac did send under the state that says why, and the one record a
support reader uses to tell an opening that worked from one that did not says `failed`.

The Mac and paired iPhone share one in-app appearance. Choose **Appearance** in the iPhone
dashboard's `…` menu, use **Settings → Mac appearance**, or choose an app theme on the Mac; the
other side changes immediately.
Resolved semantic colours, light/dark mode, corner radii, border weight and optional panel glow
are sent to both iOS and the browser. Terminal palettes remain session-scoped. A terminal
session's palette button on iPhone offers **Inherit**, **Follow App Theme**, and the Mac's theme
library, while session and project overrides still carry their full foreground, background,
cursor, selection and ANSI colours to the remote terminal. The iPhone maps the theme's system,
rounded, serif or monospaced typeface hint onto native system families for navigation and chrome.
Owner-supplied named fonts now travel only to that owner's paired devices, through the private
asset route. CoreText registers them for the receiving process, with a native fallback until
registration finishes. Titles and chrome use the supplied face; message bodies and terminal
fonts keep their own typography. This reverses the earlier native-only chrome decision.
Application-owned iOS alerts and
confirmations use the same palette and live updates; their shared component and mandatory
extension policy are documented in the [iOS theme boundary](IOS_THEMED_DIALOGS.md), together
with the themed settings chrome, the sheet-crossing rule and what a theme may say about the
system keyboard.

The theme also supplies title morphs, working words, identity ink, backdrop gradients, particles
and optional pictures. The phone owns motion, workload reaction strength, Reduce Motion and
Low Power gates. A pushed page yields backdrop animation to the visible page. Pictures never
block a screen: `GET /api/theme-assets/<sha256>` uses the same bearer authorization as theme
delivery and admits only the currently projected theme's digests, rechecking authorization at
delivery. A theme or variant change retires old digests immediately; an edit of the same theme
keeps serving the published set until its replacement is prepared, and is announced only when
the set differs, so a library or customization event or a live-tuning tick never sends phones an
empty set. Nothing is prepared before a client or a push first asks. PNG renditions carry an immutable ETag,
are prepared off the main actor, and are bounded to 1 MB each / 6 MB per theme (1,290 px backdrop,
512 px character art, 128 px sprites). The phone verifies SHA-256, limits downloads to two, and
keeps a 32 MB / 128-file disk LRU for offline use; only metadata enters the 256 KB theme archive.
The dashboard's one character is the theme's mascot. It stands on the trailing floating pill in
the list's ground, so rows scroll over it and it takes no strip of its own; only the list's end
grows enough for the last row to rise clear of it. A theme's logo stays on the Mac: the phone has
no brand row, and its title already names the Mac. The mascot never changes session facts or
input controls.

Pairing and sharing are deliberately different actions:

- **Pair iPhone** is for your own trusted devices. A paired owner device sees your unarchived
  chats, can manage sessions and themes, and may approve bounded Native permission requests. Its
  credential remains paired across Mac/app restarts until explicitly revoked.
- **Share Chat…** in a session's `…` menu creates a single-use invitation for exactly that chat.
  **The person on the other end needs the Threading app and a way onto one of your networks.**
  The invitation points at a bound way in, LAN first and the tailnet otherwise, and carries the
  same 26-character fingerprint the owner's pairing code carries, so their phone pins this Mac's
  certificate from the code it was sent. `/api/me` never teaches a one-chat capability an identity,
  which is why the code has to. With no way in bound there is no origin to mint against and the
  sheet refuses with *Turn on a way in first*.
  Approval is a separate per-member, per-chat right: a trusted collaborator can review a complete
  Native permission request caused by their work without gaining settings, lifecycle, project, or
  other-chat access. The sheet names all three and says what each withholds, because the grant is
  the whole decision and a button title cannot carry it — "Collaborator + Approval" is a
  permission model written as a label, and nothing on screen used to connect it to *letting the
  agent run commands and change files without asking you*:

  | Grant | Can | Cannot |
  |---|---|---|
  | **View only** | Follow the chat as it happens | Type, send a prompt, or answer a permission request |
  | **Collaborator** | The above, plus typing in the terminal and sending prompts | Answer permission requests — those still come to you |
  | **Collaborator + approval** | The above, plus answering permission requests | — |

  View only waits for a running chat, and says so beside its dimmed button: a viewer cannot wake
  a dormant one, so there would be nothing to watch. The three live in `ShareLinkGrant`, which is
  what replaced a `switch` on the alert's button *index*.
- **Share Terminal…** in a standalone terminal's `…` menu creates the same kind of durable,
  device-bound membership, scoped to that `TerminalID` rather than a `SessionID`. **View only**
  receives the bounded screen seed and subsequent output but cannot start a stopped shell, type,
  paste, send keys or resize the PTY; the button therefore waits until that shell is running.
  **Full control** may start it and send arbitrary PTY input and viewport changes. It is the same
  authority as sitting at that terminal on the Mac: commands run as the Mac user, and the project
  folder is only the shell's starting directory, not a security boundary. A terminal capability
  can never approve an AI permission request, discover chats or other terminals, manage the host,
  or create another share.
- **Invite to App** beside a person in Settings ▸ Workrooms creates the same kind of membership,
  scoped to one Linked Workroom person rather than a chat. It reaches no chat and no terminal; its
  catalogue is empty and the phone shows that person's questions instead, through the
  `workroom/…` routes. It prefers Hosted Direct like a chat share, and **Sign Out** or **Remove…**
  on that page revokes it. See [Linked Workrooms](architecture/linked-workrooms.md#in-the-threading-app).
- **One HTTPS invitation opens the app or a public landing page.** `/join#…` on
  `remote.threading.codes` or `dev.remote.threading.codes` carries a base64url app payload only in
  the fragment. The Worker serves a static, no-store page and the exact iPhone association at
  `/.well-known/apple-app-site-association`; it never receives the fragment. The page has no
  analytics or third-party resources. It offers **Continue in browser** at `/join/chat` and
  the app handoff. Private invitations instead open the existing Mac-served browser client and
  name the network/certificate requirement. Universal Links require the updated iPhone entitlement, provisioning and deployed
  association; the same page also offers the custom-scheme handoff.

  A Mac without Hosted Direct ready still wraps its
  private-route invitations this way. The wrapper names no account and carries no service
  credential, the Worker never receives the fragment, and the Mac never contacts the service to
  write it. The recipient still needs this Mac's Wi-Fi, VPN or tailnet, and the share sheet says
  so without pointing at Hosted Direct.

  `RemoteInvitation` is the parser for scanned, pasted, custom-scheme and universal links.
  Wrappers accept only the two exact HTTPS service origins, `/join`, no credentials, query or
  custom port, and at most 8 KiB. `RemoteInvitationWebLink` builds them, and both platforms share
  one link instead of a guidance paragraph followed by two competing URLs. UIKit's scene
  delegate handles both warm and cold `NSUserActivity` delivery.
  The iPhone supplies that complete invitation as a `URL` to `ShareLink` and the pasteboard;
  a text share can leave Messages carrying the preview and the `#…` capability as separate
  content. Copying also retains the plain-text URL for destinations that accept text.
  On Mac, fresh chat/terminal invitations and the Sharing pane's Copy action use the same
  `ShareInvitationText` writer: one pasteboard item exposes both `public.url` and plain text,
  each containing the identical complete invitation. Copying a stored private-route invitation
  applies the public wrapper too; copying an already-hosted invitation preserves its authority
  and service environment.
  Public wrappers percent-encode one fragment byte every 128 bytes. Apple's text link detector
  otherwise recognizes only the base URL when the double-base64 envelope is one long
  alphanumeric word, leaving the capability as separate message text. Standard URL decoding
  preserves the exact invitation and works with the existing native parser. The landing page
  checks its 8-KiB URL bound before `decodeURIComponent`, then validates the decoded base64url
  fragment. Stored unescaped wrappers are normalized on copy without reissuing their authority.
  Formatting is one bounded, linear operation per invitation, not per session or update. An
  optimized macOS 26.5 probe over 200 identical calls measured median/max 0.037/0.089 ms for a
  497-byte app payload and 0.369/0.465 ms for a 5,817-byte payload near the final URL ceiling;
  the former unescaped formatter measured 0.017/0.147 and 0.149/0.188 ms respectively.

- **Hosted Direct admits guest memberships.** When the hosted listener is ready, the asynchronous
  chat-share preparation issues a transport credential under `invite-<share ID>` for at most
  the invitation's 24-hour lifetime. Its payload uses the existing hosted pairing envelope but
  carries the exact-chat invitation bearer, never the owner bootstrap. The Mac remains the
  redemption authority and its existing one-use, device-bound capability checks still apply.
  The invitation URL is persisted alongside the invitation so copying it again or restarting
  does not silently replace the hosted route with a LAN route. After successful acceptance, the
  temporary transport is retired after the retry window so it does not occupy a second device slot.

  After acceptance, an authenticated guest may obtain a rendezvous credential under
  `guest-<membership ID>`. That identity is derived by the Mac rather than supplied by the guest;
  it cannot rotate an owner's credential or a different guest's. Issuance checks the membership
  both before and after the service await. Revocation removes the Mac capability immediately
  and queues service credential revocation, including active transport closure. The iPhone
  stores and renews guest credentials and races Hosted Direct on the same bounded connection
  manager as owner devices. No owner settings, other chats, host route list or certificate
  rotation authority is added to the guest capability.

  A lost acceptance/provisioning response can retry for the existing pairing retry window on
  the same device. The guest receipt cache is bounded to 64 records, expires and rechecks the
  current authorization before returning a receipt. A hosted-only pairing refuses to persist
  a dead loopback route when credential provisioning failed. Local-only invitations retain
  their pinned private route and the share sheet names that restriction.

  The share sheet is deliberately host-only: presentation cannot redefine capability grants,
  approval, expiry, route reachability or revocation. Its fixed form contains two roles and an
  independent approval checkbox, one Copy Link action, and a cancellable pending/error state.
  Network provisioning is one bounded asynchronous request per copy action; there are no
  session-sized view trees. Existing service limits cap active transport credentials at 64 per
  host; the UI permits only one preparation at a time.
- **Browser-only guests use the existing client over Hosted Direct.** The public Worker serves
  the shipping `Resources/RemoteClient` assets; `web/boot.mjs` supplies their fetch/WebSocket and
  storage adapters without replacing the chat UI. Browser WebRTC uses the native
  `threading.remote.v1` ordered channel and the v1 12-byte tunnel frame. REST and RFC 6455
  WebSocket bytes travel inside DTLS to the Mac's existing loopback server. The service never
  receives chat payloads. No guest account or installed app is required.

  `/join/rendezvous` is only a browser-compatible signaling handshake: it accepts a bounded
  service credential through `Sec-WebSocket-Protocol`, verifies the exact page Origin, and
  forwards to the same origin's fixed `/v1/rendezvous/device` endpoint with Authorization.
  The selected response protocol contains no secret. It cannot proxy arbitrary URLs, `/api`,
  or chat sockets. The native service's authentication, device binding, rate limits and bounded
  SDP/ICE envelopes remain authoritative. The Mac capability never enters this request.

  Browser acceptance obtains a `guest-<share ID>` service credential through the encrypted
  tunnel before moving off the temporary invitation transport. The physical browser device ID
  and acceptance receipt are saved before provisioning, so a reload retries as the same member.
  Storage is isolated by a SHA-256 invitation key; at most 32 durable guest namespaces are kept
  per public origin, with further invitations tab-scoped. An accepted link becomes an opaque
  local bookmark, without a capability in its URL. Revocation still happens on the Mac.

  The adapter permits 32 streams, 256 KiB receive credit and 512 unread chunks per stream,
  48 KiB data frames, 2 MiB queued writes, 16 MiB HTTP/WebSocket responses, 32 KiB HTTP headers,
  64 candidates per peer and a 30-second negotiation deadline. Stream credit is returned only
  as the reader consumes chunks; stream and connection failures settle pending operations.
  No background or hidden transcript tree is added. The existing client owns rendering and
  submission continuity; the Mac owns scope, approval and authority. The public guest surface
  remains deliberately host-only under the customization gate.

  `web/*.test.mjs` covers framing, fragmentation, masking, HTTP bounds, flow control and failed
  signaling. `PeerBrowserInteropTests` plus `scripts/browser-native-proof.mjs` exercises the real
  native host listener from a real browser, including fresh acceptance, page reload and live
  chat authentication. Its loopback fixture is not a cross-network/TURN release proof.
- An unused invitation expires after 24 hours. Accepting it consumes that URL and creates a new
  device-bound membership without a 24-hour timer. Unused invitations and accepted memberships
  use the same protected-when-available Mac Keychain policy as paired owner devices, so turning
  Remote Access off, restarting Threading, or switching a way in suspends the route without
  silently removing the share.
  The member keeps access until **Stop Sharing** or their named membership is revoked. Create
  another invitation for another person; forwarding an already accepted invite does not clone
  the membership. A credential that cannot be restored exactly fails closed rather than creating
  a replacement identity.

Standalone terminals remain a separate wire type. `RemoteMeDTO.terminals` is optional and carries
`RemoteProjectTerminalSummaryDTO`; a terminal is never adapted into `RemoteSessionSummaryDTO`, so
an older client ignores the new catalogue instead of inventing agent, transcript, archive,
workspace or permission behavior for a shell. WebSockets use `/ws/terminal/<TerminalID>`, lifecycle
uses `/api/terminal/<TerminalID>/…`, and `RemoteScope.projectTerminal` compares the typed identity
on every request. Even a terminal and chat containing identical UUID bytes do not share authority.

The terminal catalogue applies the session-sized scaling gate: one bounded summary per durable
terminal, one lazy dashboard row per visible result, and no retained view or timer per hidden
terminal. A detail screen opens one socket and one bounded replay only when selected. This surface
is deliberately host-owned under the customization-surface gate. Threading keeps terminal
identity, PTY lifetime, authorization, sharing, replay and input enforcement; the iOS extension
composition engine has no contract for replacing a raw project shell.

Use **Open in Browser** to test the browser client without leaving the Mac. The owner pairing link
can also be copied from the pairing sheet, but it is intentionally not presented as a general
sharing action.

## Starting a chat from the phone, and seeing it work

**Start opens the chat it started, on the screen that started it.** The draft is a route on the
navigation stack (`MobileNavigationRoute.draft`), pushed by **New** — the dashboard's floating
bottom pill, or the **+** on a project's heading, which seeds that project — from whichever list
asked for it, so Back from the chat returns there. It was a sheet: Start created the session, the sheet
dismissed, and the dashboard pushed the new chat from `onDismiss` — two motions with the list
flashing between them, and before that, no push at all. Now the Mac answers the create with the
new session's id *and* the whole refreshed catalogue, the model records which session the draft
became (`noteDraftStarted`), and `SessionDraftView` fades the drafting screen out over
`SessionDetailView` where it stands. The path does not change: the draft route keeps its identity
and `RemoteAppModel.sessionID(for:)` resolves it, so continuity records the chat, a notification
for it does not stack a second copy, and a row tap is the same no-op it is for the chat already on
top. Rewriting the path entry to `.session` was rejected because it rebuilds the detail screen and
shows its loading placeholder for a frame. The fade is the draft's, not the chat's: both live
surfaces are UIKit-hosted and do not take SwiftUI's opacity ramp, so fading the chat in cut it in
over a draft still fading. The session's own screen owns the wait: a brand-new session is not yet
running, so it shows "Resuming on your Mac…" until the agent answers. Tapping a row still goes
through `MobileSessionNavigationTransition.push`, so a terminal commits its final geometry
immediately rather than being resized through every intermediate width.

**The draft is one composer, not a form.** Three kinds of choice at three weights, none of them
a box on the ground. *What and where* — "Agent in AnotherTerminal" — is one sentence of two plain
dropdowns in the middle of the ground under the role's glyph, its branch beneath it; the role
dropdown appears only when the catalogue says `supportsManagerRole`, so an older Mac is never
sent a word it would ignore. *Who* — agent and account — is the disc at the navigation bar's
trailing edge: the runtime's mark (`MobileAgentMarkGlyph`, the same drawing the dashboard rows
use) on the toolbar's circle, ringed by the account's usage fraction; the words the old capsule
spelled out are in the menu beside each account. *How* is the composer's action row under the
prompt, and it never scrolls: model, effort and speed are one line of text
(`SessionDraftRunSummary` — the model, then only the choices that depart from its defaults) over
one sectioned `Menu`, and permissions and the interface are one glyph each, accent-tinted once
set. A `Menu`'s button keeps the width it was first measured at, so each text menu is keyed by
its value (`.id`) and re-made when the word changes — "Agent" became "lanager" before that. The
composer rides in the bottom safe-area
inset with SwiftUI's keyboard avoidance, so it sits on the keyboard's top edge and follows the
interactive dismissal; it is full-bleed with a hairline above it rather than a bordered panel. The
action row unfolds with the prompt's focus and folds when the keyboard goes, leaving one line —
the prompt and Start — on the home indicator. Opening a chip's menu does not dismiss the
keyboard, which is what makes chips inside the composer workable at all. Focus rather than the
keyboard's frame decides the fold because the two agree whenever it matters and focus is what
the evidence harness drives; the `editorFrameRestored` assertion holds because the folded shape
before the keyboard opened is the folded shape after it closed.

**Connected to the Mac and attached to one chat are separate truths.** The dashboard's connected
state means a route answered and returned the current catalogue; entering a row then opens that
session's own live socket for replay, conversation deltas, presence and input. An available row
therefore says "Opening chat…" rather than claiming the phone is connecting to the Mac again. A
dormant row keeps "Resuming on your Mac…" until the process is ready, then passes through the same
opening state. Leaving the detail screen closes that session socket without unpairing the phone or
taking the dashboard offline.

The navigation status is one changing phrase, so `MobileMorphingTitleLabel` uses LabelMorph's
whole-line scroll rather than its character-by-character name morph. The scroll clears one full
caption line and one synchronized, shallow opacity breath shares its 650 ms budget. This is
deliberately not a traveling wave: when "Opening chat…" gives way immediately to a Mac name, a
staggered pulse leaves the trailing `Book Pro` fully lit while the leading half flickers, and the
phrase stops reading as one line. Dashboard route progress, SwiftUI terminal chrome and UIKit
Native-conversation chrome all enter through this same mobile design boundary. Reduce Motion
lands the next phrase synchronously with no scroll or fade.

The same boundary reserves LabelMorph's raster overflow inside its clipping frame. The package
draws each glyph into a padded tile so overhanging ink survives; clipping the wrapper at the
typographic advance instead cut the leading edge of the first character in the navigation bar.

The dot and the phrase are one UIKit view, `MobileConnectionStatusLineView`, on both the SwiftUI
principal item and the UIKit conversation title. The phrase's label is given a frame the row's
width and the mark's slot decide — never the words — and the line places the dot at the drawn
phrase's first character itself, `Spacing.tight` before it, with the pair centred. A recording of
a chat opening is why: the connection settles about 100 ms after the screen appears, which is
inside the push that brings its title in, and that one status change flew twice. The phrase label
had been sized to its words in SwiftUI, so the morph was built in the old width and the characters
that did not fit were made fresh, unanimated, at their final slots when the wider frame landed a
pass later — "David's MacBo" still rising while "ok Pro" already sat lit. And the dot faded a copy
of itself out in the *window* at its model frame, which during a push is the resting frame while
the presentation is still sliding: the copy popped in at the far end of the slide, sat still while
the words slid under it, and the real dot faded in elsewhere. The dot still fades out at its old
position and back in at its new one on every phrase identity change, even when its colour did not
change, because the phrase's width is what moves it; the copy is now the line's own subview at the
row-local frame the dot was drawn in, so it goes wherever the bar takes the row. A change that
lands while anything above the line is mid-animation — the push itself — is committed without
morph or fade, so a title still sliding in arrives already saying the settled state. Reduce Motion
lands both the dot and the phrase without any of it.

An automatic dashboard reconnect does not present the full recovery card on its first transient
route miss. While recovery is already scheduled, the existing compact connection card says
“Connection interrupted. Trying again…” and the navigation line says “Trying again…”. Three
consecutive complete route races make the failure settled enough to disclose the actionable
recovery card. Once disclosed, that card remains stable through the next attempt and leaves only
after success, rather than alternating page-sized progress and error surfaces on every backoff
tick. Failures whose remedy is not another connection attempt — identity, permission, pairing or
upgrade failures — remain immediate. Connection truth, retry policy, recovery actions and this
presentation are host-owned; no extension may relabel a transient miss as success or a retry as a
settled failure.

**A chat has one name, wherever it is drawn.** The list draws the catalogue's
`AgentSession.displayTitle` and so does every title on the screen that list opens —
`MobileSessionChrome.navigationTitle(for:in:liveTitle:)` resolves it against `model.me` rather
than against the summary the screen happened to be opened with, so a rename that lands while a
chat is open moves both.

The socket's own title is not that name, and is called `mirroredCaption` so that reading it as one
is visibly wrong. It is what the mirrored surface calls itself right now: for a terminal, the
agent's OSC title exactly as it was sent. The Mac never shows that string either —
`ProjectStore.updateAgentTitle` strips its decoration, drops the captions that name the product or
the working directory, and ranks reported against provider against chosen; `displayTitle` then
applies the user's choice about agent titles at all. None of that has happened on the wire, so a
phone reading the caption is not showing a slightly different name, it is showing a different
*kind* of string. It stays a bootstrap for a catalogue value that is still empty, and nothing else.

This was wrong twice for one structural reason: the rule was applied to SwiftUI's
`navigationTitle`, which **nothing on a session screen draws**. A conversation installs its own
`navigationItem.titleView` and a terminal supplies a principal toolbar item, and both read the
connection directly — so the list said "Licensing strategy" and the screen it opened said
"✳ Claude Code". Both surfaces now ask the one function, and `MobileSessionChromeTests` asks the
shipping controller, inside the navigation controller it ships in, what its title view actually
says: a value-level test of the rule passed the whole time.

**The chat's title says when the agent is working.** The navigation title's status line carries
the dotted thinking orb — the same mark, the same nine animations and the same accent tint as the
Mac's conversation status — while a turn is in flight. One variant is chosen per turn and never
repeats the previous turn's.

It stands **in the connection dot's place**, not beside the title. Beside the title it took a
column of its own and pushed the session name off the bar's centre every time a turn started, and
it left two marks on one line saying two different things at once. In the dot's place it costs no
width and the title never moves; the dot has nothing to add meanwhile, because the orb only ever
appears on a connected session, which is what the green dot was there to say. It is drawn at the
caption line's size rather than the preset's own 20pt, since a taller status line would push a
two-line title past the 44pt bar.

The phone is never told "working" in words: no status word crosses the wire. What does cross is
`canSend`, which each transport defines as `isRunning && input != nil && !isTurnInFlight &&
pendingPrompt == nil` and the Mac then narrows to the asking viewer's own capability. So a client
that *would* be allowed to type and is told it cannot is being told a turn is in flight, and that
is the reading `MobileAgentTurnActivity` encodes. Both narrowings matter as much as the signal: a
view-only viewer is sent `canSend: false` with no turn running at all, and a collaborator holding
Focused input control makes it false for everyone else. Neither is the agent working, so both
answer no rather than spinning an orb about someone else's keyboard. Our own prompt still being
acknowledged answers yes, because that turn has begun on this side before the Mac has said so.

**A terminal session resolves one typing surface at a time.** `MobileTerminalInputMode` is one
answer rather than two booleans: `direct` sends keystrokes to the PTY,
`independentComposer` writes in an iOS text area and submits the whole line atomically, and
`none` offers nothing. A caller reading only one of two booleans eventually offers both surfaces
or neither. While solo, the key bar switches between Direct and Compose without changing or
restarting the Mac session. That choice is one device-local `AppStorage` preference shared by all terminals, across hosts
and app launches. **Settings → On this iPhone → Terminal keys** reads and writes the same key.
Per-session continuity no longer overrides it; opening a terminal never writes the preference.
A toggle reads/writes one enum value in O(1), independent of session count, without encoding the
continuity archive. Collaboration changes only the effective mode, never this saved value.

The mode also waits for the roster. `hello` and the first `inputControl` frame are two messages
with a render between them, and treating that gap as "roster unknown, keep the safe atomic path"
put the line composer on screen for a frame and then removed it — a flash of the non-TUI text area
on the way into every solo terminal session, since the default for independent drafts is on. A
host that supports the roster is now given that one frame to send it, and only a host too old to
send one at all — which never will — keeps the atomic composer as its settled answer. A real
second participant also requires Compose regardless of the stored solo preference, so two people
cannot interleave characters; when the terminal becomes solo again, its saved Direct/Compose
choice returns. The wait costs nothing else: raw keystrokes should not start before we know
whether somebody else holds the session either.

## Sending a file from the phone

The composer's paperclip attaches a photo or a document to the next prompt. **Take Photo** opens
the shared `MobileCameraCapture` boundary from the new-session, native conversation, terminal
Compose and direct-input pickers. iOS owns the full-screen still camera, retake/accept controls and
permission prompt. Camera access is checked only after that explicit choice; unavailable,
restricted and denied access leave the draft unchanged, with Settings recovery for denial.
No photo-library write or microphone grant is involved.

Accepting reserves one tray slot synchronously before a bounded background worker normalizes
orientation, scales to the existing upload dimension limit and encodes JPEG. The pending slot
holds Send/Start until upload finishes and participates in ordinary removal/cancellation. The
photo uses the same upload scope and claim as every other attachment, with no automatic chat
submission. A direct-input TUI
keeps the same paperclip leading its key bar's action row, above the key caps; picked files
appear in a bounded tray above the bar, and its explicit Insert action types their quoted session
paths at the current cursor without Return. The explicit step matters because an upload may
finish after the person has moved the TUI cursor. Neither mode lets asynchronous transfer mutate
the terminal unexpectedly. This is the only route by which a remote client can cause the Mac to
keep a file, so it is worth saying exactly what it does and where it stops.

**The clipboard attaches something already copied.** Photos and
Files are both places to go *looking*, and a picture copied out of a web page, a message or
another app's share sheet is in neither until somebody saves it somewhere first. Pasting one into
the composer did nothing at all — `UITextView` asks whether it can insert *text*, so a
picture-only clipboard left the edit menu with no Paste in it to begin with. The
composer's text view now offers Paste for that clipboard and hands it to the attachment strip
instead of to the sentence, and the paperclip carries **From Clipboard** beside the two pickers
for the same act reached the other way. Text is untouched by both: it keeps the text view's own
paste, insertion point and undo and all. `ComposerClipboard` is the one reader —
`ComposerClipboardTests` pins what it takes, what it skips and the cap.

The terminal's **Compose** editor uses the same contract: `TerminalLinePromptEditor` forwards
both `offersFiles` and `pasteFiles` to `IntrinsicTextView`, refreshing the callbacks on SwiftUI
updates. Sharing the text-view subclass alone does not connect its default, empty callbacks to
the terminal's attachment tray. The paperclip and editor share staging and its capacity/pending
submission guard; ordinary text falls through to UIKit without an attachment notice. The hosted
terminal-composer paste test dispatches the responder-chain action against an isolated image
clipboard and verifies one staged chip with the draft, selection and focus preserved.

Two properties are load-bearing there. **Asking what the pasteboard holds is not reading it:**
since iOS 16 reading a *value* raises the system's paste notification, while the `has…` flags and
the type list raise nothing, so availability is answered from metadata and the value is read only
once somebody has chosen the entry — a control that prompted merely by being drawn would teach
people to refuse the prompt. And the item count comes from **whatever another app put there**, so
it is capped at the eight a message carries *before* anything is read, rather than by the tray
refusing the ninth file after its bytes were already copied out of the pasteboard server. A file
copied in another app arrives as a URL rather than as bytes, which is the one case where the size
is knowable in advance; it is refused on `fileSize` without ever being read.

**The bytes go over first, and the prompt names them afterwards.** `POST …/attachment-upload`
carries one chunk of base64 inside the same JSON envelope every other mutation uses; chunk 0
mints a host-side upload id and later chunks carry it. The transfer is chunk-shaped even though a
phone normally re-encodes an image small enough for one request — a single-shot upload is chunk 0
of 1 — so full-fidelity transfer stays an additive client change rather than a second route. The
prompt then carries upload **ids**, never paths: a client never learns where a file landed, so it
cannot name one it did not send or one belonging to another session.

**Nothing is attached until a prompt claims it.** A completed upload waits in a staging directory
under the app's own temporary directory. Claiming happens on the server queue before the main
actor is touched, so two submissions racing for the same upload cannot both name it. An abandoned
transfer — a draft never sent, an app killed mid-upload — is reaped after thirty minutes with its
bytes, and staging is emptied outright when Remote Access stops. That is the property that keeps
an interrupted attach from leaving a half-sent picture in somebody's conversation.

**A new-session draft is a temporary upload scope, not a pretend session.** The phone mints its
`MobileSessionDraft.id` and uses that UUID in the same upload route. The create request repeats the
scope and the completed upload ids; on the server queue, creation claims that exact set for that
exact paired device before it crosses to the main actor. The application then receives the paths
inside `RemoteSessionLaunch.openingAttachmentPaths` and takes them into ordinary attachment
custody as part of starting the first prompt. One missing id, a mismatched scope or a duplicate
refuses creation without words-only fallback; a launch refusal releases the complete claim for
retry, and success discards the staged duplicates only after custody has passed. This contract is
advertised as `session-draft-attachment-uploads`, so a phone connected to an older Mac draws no
new-session paperclip instead of uploading files that Mac would silently ignore.

**What the host will take:**

| Bound | Value | Why |
|---|---|---|
| Scope | paired owner device, `allSessions`, `interact` | The feature is not advertised to a view-only or guest connection, so its composer draws no paperclip rather than one it would be refused for. |
| Per file | 24 MB | The ceiling the download side already applies. Declared up front, so an oversized transfer is refused on its first chunk. |
| Per message | 8 files | Also the bound on the phone's strip; `RemoteAttachmentUploadLimits` is shared so the two cannot drift. |
| In flight | 24 uploads | Beginning one past the cap is refused rather than evicting somebody else's staged file. |
| Type | whatever the attachments pane can show | The extension is re-derived from the declared uniform type and the assembled bytes are put through `AttachmentReferenceDetector.kind(for:)` — the same question the scanner asks. A `.command` renamed `photo.png` lands nowhere. |

Every refusal answers `400` with no detail. Saying which bound was hit would let something that
has not proved it owns any staged state enumerate the host's: whether an id exists, whose device
it belongs to, how far a transfer got.

**A claimed upload becomes an ordinary user attachment.** The host hands it to
`SessionAttachmentStore` through the declared door with `origin: .user` and appends its quoted
path to the prompt — the identical contract `PromptView.submittableText` uses on the Mac, shared
through `ComposerAttachmentHandover`. So a picture sent from a phone reaches the agent as the same
prompt it would have from the Mac, and appears in the Attachments tab beside what the agent makes
of it. If custody cannot be taken for every file, the submission is rejected rather than sent
without them: someone who attached a picture and pressed send meant to send the picture.

## Connection details on the phone

The two-line title in the phone's navigation bar — the chat list, a project's chat list, an open
chat and the new-session draft all carry it — is `MobileConnectionStatusButton`, and tapping it
opens `MobileConnectionStatusSheet`. One control on every screen, because the second line ("Connected
· Tailscale") raises the same question everywhere and the answer should not depend on which screen
asked it. An open chat keeps its own tap only while its socket has failed, where the title is
already the recovery action.

What the panel says is a value, `MobileConnectionReport`, resolved from four things:

- **`MobileConnectionRecord`**, which `RemoteAppModel` writes when a refresh race succeeds and
  replaces when a mutation had to fail over: the way in, the origin (scheme, host, port; never the
  link, whose fragment is the bearer), whether it was the hosted rendezvous, when, the
  `RemoteRequestMetrics` URLSession reported for the answering request, and the Mac's protocol
  pair. The diagnostics journal deliberately hashes the origin and drops the timings' context, so
  this is the only place the facts survive in a form a person can read. It is on-device state.
- **The paired record**: name, every policy-admitted endpoint with its address, the discovered
  address if the browse found one, the pinned identity's pairing code.
- **The pin verdict** for the address in use, read from the pinning delegate the same way the
  support report reads it: *pinned and verified*, *refused* on a fingerprint mismatch, *not
  pinned, system trust* for a Serve endpoint, and *pinned, not checked yet* before the
  first challenge.
- **The phone's own network**: `MobileNetworkPathObserver` runs one `NWPathMonitor` for as long as
  the panel is up and walks `getifaddrs` in the path handler and nowhere else, so the syscall runs
  when the network changes and not per render. `MobileNetworkInterfaces` classifies by BSD name
  (`en0` Wi-Fi, `pdp_ip*` cellular, `utun*`/`ipsec*`/`ppp*` VPN, other `en*` Ethernet), hides
  loopback and the peer links, drops link-local IPv6, and bounds both the interface count and the
  addresses per family.

The panel lists addresses on purpose. The recovery card names only the *labels* of the routes it
tried, because recovery should not read as a network inspector; this panel is the network
inspector, opened by asking for it. **Copy details** puts the report's words on a `localOnly`
pasteboard item, so Universal Clipboard cannot carry the private-network addresses to another
device. Nothing else is copied, and the tests assert both that policy and that the credential, the
fingerprint hex and the link never reach the item. `THREADING_MOBILE_DEMO=connection-status`
renders the panel's content from the demo Mac's record for the evidence catalogue.

## Diagnostics sharing

iOS and the browser keep a small seven-day journal of typed connection events on that client.
Every connect attempt ends in one of them: connected, ended, or failed with a stated reason, so a
phone that never reached the Mac leaves a record rather than a silence. Each carries the kind of
route it used and a hash of the address it aimed at, never the address itself.
An iOS catalogue refresh also carries one trace from `hostRefreshStarted` through every bounded
route preparation/request and its terminal refresh result. Route records name their phase,
configured timeout, monotonic duration, attempt position, cancellation and winning transport.
Hosted preparation adds coarse rendezvous/host-wait/offer/ICE/proxy stages without SDP, ICE
candidates or service addresses. Pairing, sequential mutation failover, notification registration
and local discovery resolution use the same bounded route records. Live session and dashboard
event sockets use separate traces across hello, failure/end and the scheduled exponential
reconnect delay; both own an explicit hello deadline rather than relying on URLSession to end a
silent peer. Public report delivery records each 30-second HTTPS attempt and whether it was
delivered, left idempotently queued, or terminally refused.

Warm session reattachment has its own start/end trace and duration; it is not reported as the age
of the parked WebSocket. Prompt and atomic-terminal submissions likewise pair start with the
host's acknowledgement. A host advertising `terminalInputLatencyProbe` also acknowledges one
sampled direct-terminal input at most every five seconds. The phone records its round trip and the
Mac records time from frame handling through main-queue/PTY admission under the same pseudonymous
trace. Ordinary input remains fire-and-forget, older hosts receive no probes, and neither event
contains the input bytes or prompt text.
The iPhone also observes a bounded subset of printable direct-terminal keys through the shipping
Core Graphics renderer. One expected cursor cell is held only in memory; its parsed transition
and the actual draw of that same cell produce `terminalInputVisualProbeProgress` records. The
next display-link timestamp after the draw ends the sample as `displayOpportunity/estimated`.
This is a compositor opportunity estimate, **not physical scanout**, and a matching cell is
heuristic echo evidence, not an application acknowledgement. First output is recorded separately
and is never treated as an echo. All durations start at UIKit `insertText`, include the delegate
hop, and share the acknowledgement probe's pseudonymous trace. UIKit delivery does not measure
finger-to-keyboard or keyboard-to-app latency before `insertText`.

The sampler retains at most one key per renderer for ten seconds and starts at most once per five
seconds per connection. It excludes IME composition, multi-character insertions, spaces,
controls, wrapping, preexisting matching cells and unsupported renderers. A moved/reflowed cursor,
concealed/blinking glyph, image, scrollback, or unmatched TUI repaint may produce no matched draw;
timeout is recorded as `unmatchedTimeout`, never a fabricated latency. Unmount, rebind and
backgrounding cancel observation. Nothing is injected into the PTY. Diagnostic records contain
only phase, duration, result and trace, never the character, cell coordinates or terminal text.

They do not send it to the Mac by default. A paired interactive owner can open **Diagnostics** on
iPhone, or use the control beside the Mac in the browser session list, and choose **Share
diagnostics for 30 minutes**. The existing bounded history is sent first and new events follow
until the timer expires or **Stop sharing diagnostics** is chosen. Consent is memory-only, so
closing or reloading the client ends it early.

The receiver accepts no raw log strings. It permits only the versioned event vocabulary and
compact structural tokens, applies strict request/record/time bounds, replaces the authenticated
device id with a pseudonym, and appends the result to the Mac's separate share-safe support
journal. Messages, prompts, terminal output, paths, URLs, notification text and credentials are
never eligible. Guest and view-only links cannot upload diagnostics.

## Reporting a problem from the phone

Shaking the iPhone opens a report sheet. Everyone can send it to Threading's private intake or
share the files. An owner device that may manage sessions, and that can see the Threading project
on the paired Mac, also gets **Send to Mac**: the report becomes the opening prompt of a new chat
in that project, with the reviewed screenshot as a real image attachment when included.

**The opening is atomic, and image bytes never become prompt text.** The public intake still uses
base64 as a bounded HTTP wire encoding, but the paired-Mac path places readable report JSON in
`RemoteReportSessionOpeningDTO.prompt` and the JPEG in its separate screenshot field. The Mac
validates and stages that JPEG on the remote-server queue, then the session coordinator takes its
own attachment-store copy and appends only that copy's quoted path before launch. Failure at any
of those gates starts no chat. The legacy `RemoteCreateSessionRequestDTO.prompt` is deliberately
empty for this path: a Mac predating the atomic envelope ignores the new field and refuses the
empty prompt, rather than creating a report chat that lost the picture or received raw base64.
The catalogue advertises `report-session-opening`; a current phone uses the old prompt route only
for a text-only report to an older Mac, and asks for a Mac update when a selected screenshot could
not travel safely.

**What that chat comes up as is the Mac's answer, forwarded by the phone.** The phone used to
choose out of two literals — Codex, and the standard login — which is how a report could land on
an agent nobody had used in weeks. The catalogue now publishes the answer per project, as
`RemoteProjectChoiceDTO.reportLaunch`:

- **Launch choices inherited from the chat most recently used in that project**
  (`InheritedLaunchConfiguration`, shared with the development build's own report chat): agent,
  login, model, reasoning level, speed, permission mode and surface. Anything this Mac would
  refuse on arrival is dropped before it is published, so a signed-out login or a retired model
  costs the reporter nothing.
- **The workspace chosen in Remote Access settings** under *Reports from your phone*: the
  project's own checkout, or a worktree of its own that is either merged when the agent finishes
  or kept for review. It is offered only where the checkout can host a worktree and the agent can
  perform the finish handshake. See
  [managed-workspaces.md](architecture/managed-workspaces.md).

The request carries the workspace back as `RemoteCreateSessionRequestDTO.managedWorkspace` and
`handleCreateSession` validates it again rather than trusting what the catalogue produced.
Publication is refused on this route: a phone cannot open a change request.

## Notifications

Notification preferences can be set before pairing from the iPhone's Settings. If permission is
still undecided after pairing or accepting a shared chat, the dashboard explains what
notifications do before iOS is asked. The system prompt appears only after **Turn on
notifications**. Notification settings keep seven choices independent:

- a chat shared with this phone;
- a Native chat waiting for a permission decision;
- a session whose provider-neutral activity state changed to waiting for the user's response;
- a declared agent turn that finished, targeted to the participant who initiated that turn;
- another participant explicitly asking for this person's input;
- an update the user explicitly asked the agent to send;
- a Face ID approval keyvault is waiting for (every owner device that can manage this Mac; see
  [Face ID approvals](#face-id-approvals)).

A Mirror invite is not one of these choices: it follows the Mirror switch for that Mac in
**Settings → This Mac** (see [Mirror](#mirror)).

The response-needed event is an activity edge supplied by the hook/BEL/session layer; the
notification service never scrapes Claude Code or Codex terminal text. A structured Native
permission request uses its more specific permission notification instead of also sending the
generic response-needed event. Turn completion uses the same provider-neutral lifecycle and is
emitted only when a session that declares its own turn boundaries crosses from an in-flight turn
to a read or unread completed state. Generic shell quiet timers, refusals and process teardown
cannot claim completion. Notification sounds have a master switch and an independent
switch for every category, so a useful banner does not have to imply an audible interruption.

Device activity is one delivery rule rather than another settings matrix. An authenticated
iPhone foreground connection marks that participant active across every session on this Mac;
attaching, sending a follow-up or another accepted remote interaction also invalidates an older
pending completion. The live event and APNs decisions are independent: a foreground phone can
consume the live event without leaving an APNs alert queued for later. Activity belonging to one
participant never suppresses another participant, and activity on this Mac never becomes hosted
presence for another Mac.

For the owner, the Mac counts as active while it is in use: any keyboard, pointer or scroll
input anywhere on this Mac, in whichever application is in front. **Settings → Remote Access →
Notifications → Quiet while you use this Mac** controls how long after the last input that lasts:
Off, 1 minute, 2 minutes, 5 minutes or 10 minutes; 2 minutes is the default. Off means Mac input
never suppresses paired-device notifications. Locking the screen, sleeping the display or
switching to another login session makes the Mac inactive immediately; merely leaving Threading
for another app does not. A recently used Mac defers the owner's routine completion, permission
and question pushes. Deliberate input *in Threading* also cancels a deferred completion as seen;
input in another app only keeps deferring it. An unanswered question or permission request remains pending until answered or until
the owner leaves or becomes inactive, when delivery is revalidated. Mac activity never delays a
guest's notifications, a person's explicit request for input, an explicit extension notification
or an agent update the user asked for. Pointer movement alone is not activity, and deliberate-input handling is constant-time;
queue work and diagnostics are coalesced off the AppKit event callback.

Each iPhone has a device-local **Include response previews** switch under its turn-completion
notification setting. It is off by default and is registered independently with every paired
Mac. The phone explains that an enabled excerpt leaves the Mac through the selected hosted
service and Apple Push Notification service and can appear on the lock screen according to iOS
settings. Owners and guests can opt in only for sessions they are authorized to read. A terminal
agent supplies its lifecycle report's final assistant message and Native chat supplies its
completed assistant turn; delivery never scans a transcript, scrapes a terminal or asks a model
to summarize. Threading chooses the first useful plain-text paragraph (or useful line), removes
Markdown presentation plus control and bidirectional-formatting characters, collapses whitespace
and stops at a word boundary within 320 UTF-8 bytes. It does not claim to detect secrets. With no
consent or reliable snapshot the localized body is **Finished its turn.** Preview-bearing events
omit body localization so iOS does not replace the supplied excerpt.

The phone owns token acquisition: after notification permission and whenever APNs rotates the
token, iOS first registers it directly with an operated hosted service using the scoped credential
issued to that exact paired device. The service encrypts the token at rest, binds it to the
account/host/device and APNs environment, and returns an opaque registration id. iOS sends that id
with its ordinary authenticated notification preferences; the Mac can ask only for delivery to a
registration belonging to its own current host credential. The hosted `/v1/push` request therefore
contains no APNs token or caller-selected environment. Revoking the pairing, device credential or
host immediately makes the mapping inert, and APNs invalid-token responses revoke it too.

Nothing is copied by hand in the product path. The Mac persists the device-bound registration id
separately from credentials and re-authorizes it against the current pairing/share records whenever
Remote Access starts. A Mac restart thus does not require waking or foregrounding the phone.
The explicit Mac-local APNs provider remains a development/self-hosted override and retains its
direct token-and-environment route; it is not used by the operated hosted service.

Generation checks prevent an obsolete completion before delivery. For a push APNs has already
accepted, the Mac keeps only a bounded process-local ledger of opaque event, participant, device
and session identifiers, generation and time—never notification text—and attempts a retraction
when a newer turn or participant interaction makes it stale. Capable foreground phones receive a
typed retraction on the authenticated live connection; capable background phones receive a
best-effort silent push from the separate `/v1/push/retractions` endpoint. That endpoint accepts
only completion, agent-question and permission-request identifiers, uses APNs background priority
5 with a short expiration, and
contains no alert or sound. iOS removes only delivered Threading notifications whose host,
session, event and kind all match. Silent pushes can be delayed or discarded, especially after a
force-quit, so opening the affected session performs the local clearing fallback for completion,
question and permission alerts. Global app activation clears only completions, preserving
unanswered requests in other chats. Delivery tracking is process-local;
a Mac restart also relies on this local cleanup for alerts from the previous process. Answering a question or permission request on either device also
retracts that exact request; receiving these new retractions requires updated Mac, iPhone and
hosted-service builds.

Capabilities and preview consent are optional registration fields. Missing fields mean preview
off and no retraction support, which keeps old registrations and old phones compatible. New Macs
send retractions only to capable phones; the alert endpoint and event decoder remain backward
compatible. Deployment therefore proceeds service support first, then the iPhone capability and
handler, then the Mac coordinator.

Opening a notification deep-links to the relevant chat. A requested agent update may additionally
carry one closed, authenticated destination: an attachment id, a browser-tab id, or an extension
and panel id. These are Threading-owned identities, not an agent-authored path, URL, or application
deep link. Each client resolves the destination again inside the named session and presents it in
its own navigation: the Mac reveals the current panel/drawer/window host, while iPhone pushes an
attachment preview, Browser Follow, or a native rendering of the extension SDK's semantic panel
tree. The extension process stays on the Mac and iPhone relays native control events back to that
exact process generation. A restart restores the newly registered panel before another action can
run. Companion pixel surfaces are not streamed to the phone: their required semantic root remains
the mobile fallback, and an isolated `customSurface` truthfully stays Mac-only.

Permission notifications intentionally
contain no command, path, tool arguments or diff on the lock screen, and do not offer lock-screen
Allow/Deny actions; the authenticated chat remains the place to review the evidence. Claude/Codex
permission prompts drawn inside their terminal UI are not parsed, so only Threading's structured
Native permission cards currently produce this notification.

Sessions receive the `notify_user` MCP tool. It can post to this Mac without Remote Access; iOS
delivery additionally requires Remote Access and an eligible paired phone. The tool is for an
explicit request such as “notify me with a summary when you are finished”: the agent calls it
once the requested milestone has actually been reached, and still writes its normal answer in
the chat. “Me” defaults to the participant who wrote the current turn. A request may explicitly
target the owner, everyone in this chat, or another member by exact display name — useful when
the agent needs that person's input. Targeting never crosses the current chat, and delivery
requires that recipient to have enabled **Requested agent updates**.

Display and navigation tools return an opaque, session-scoped `target_ref` after they have
successfully produced something addressable. `display_image` and `display_html` capture immutable
Attachments; `browser_navigate` names the live browser tab; activating a Browser or extension tab
does the same for that live surface. Passing that reference to `notify_user` binds the notification
to the already-resolved object. The reference cannot be manufactured from a filesystem path or
URL, expires from a bounded in-memory registry, and cannot be consumed by another session.
`delivery` is `mac`, `ios`, `both`, or `auto`; `auto` currently means both, and each delivery is
reported independently so a disabled phone path does not suppress an allowed Mac notification.
For an extension target, tapping on iPhone fetches the registered `ExtensionPanel` over the
owner-authenticated session route, validates the SDK node budget again, and renders native SwiftUI
text, controls, disclosures, images, and scenes. Package images use a separate bounded resource
route; neither package paths nor arbitrary URLs are accepted as notification destinations.

The explicit `@` control beside the iPhone or browser composer is a different path. It opens an
**Ask for input** sheet over both Native and agent-UI terminal sessions, lists interactive chat
members even when they are currently away, and sends an app-owned `attentionRequest` frame to the
selected stable member id. The optional note is notification copy. It is never inserted into the
Native prompt, never parsed out of composer text, and never written to the PTY; typing a literal
`@` in Claude Code or Codex therefore retains its ordinary terminal meaning. The sheet states this
boundary before sending.

A deliverable request produces a targeted live/APNs notification and one quiet collaboration
event in every currently open view of that chat. It does not become an agent transcript row.
**Requests for my input** is independent from requested agent updates, permission requests and
share notifications. A person who is online can receive the in-chat event without push; an away
person must have that notification kind enabled. Repeating the same request id is idempotent, and
new requests from the same participant to the same person are collapsed for 30 seconds. The
initial slice records delivery and visibility, not assignment, ownership or a task workflow.

**That idempotency is a bounded map, and its eviction had to be counted from both sides.**
`RemotePromptReplayCache` and `RemoteAttentionRequestPolicy` each keep an `entries` dictionary
beside an `order` array, and both dropped a re-stored key from `order` *before* the eviction loop
read `entries.count`. The count therefore still said "full", so re-storing a key already held
evicted the oldest **other** entry to make room for something that needed none — and this is the
ordinary path, not an edge: every prompt stores its key twice, once when it is accepted and again
when its status settles. What went with the evicted entry was its replay state, so the next retry
of that unrelated request read as new and was run a second time — a prompt submitted twice, or a
person poked twice. Both tests that covered these caches stored each key exactly once, which is
precisely why neither saw it.

Native remote prompts carry their member name to the provider while keeping the visible message
bubble clean, so the agent can resolve speaker-relative requests. Terminal attribution follows
the latest real input source; local keyboard input takes ownership back from a remote
controller.

While any shared session is open, the Mac sends an ephemeral roster over the existing
authenticated WebSocket. A distinct presence id represents every live device or browser tab, so
one person's iPhone and iPad can appear and leave independently. Clients announce `typing`/`idle`.
The iPhone groups these socket updates by person and excludes the current participant across all
their devices, including legacy `owner:<device ID>` identities. It waits for the input-control
frame to identify the viewer; without that identity it shows no presence. Solo use therefore has
no presence row, even with several owner connections. Other collaborators appear by their member
name, without a device suffix; the host owner has the localized role “Owner” because owner
presence does not carry a personal name. Closing one socket preserves that person's remaining
viewing/typing activity. An unused invitation or an away participant creates no presence.

`MobileCollaborationPresence` is the shared terminal and Native presentation owner. Its socket
and person indexes update only the changed identity per event; label rendering reads counts and
at most two other names, including under the 1,000-socket regression fixture. Presence remains
host-only authority-derived presentation, advisory, connection-scoped, and never a composer lock
or authorization grant. People-presence and typing indicators can be hidden separately.

Each remote Native composer owns its draft. A shared iPhone terminal uses an independent local
composer and sends only its completed line, never individual keystrokes. This does not make the
terminal multi-user: it creates a safe atomic boundary at submission so concurrent devices cannot
interleave individual characters. The key bar's controls remain immediate terminal controls.

**The line and its Return are two writes, a beat apart.** Bundled into one, as this shipped, the
Return is part of the chunk a TUI's paste heuristic reads as pasted content — so it is inserted
as a line break and the message sits unsent in the agent's composer while the phone is told it
was accepted. A PTY probe against both CLIs pins the behaviour: Codex leaves even a seven-byte
`/status\r` in its composer, and Claude Code submits that one but leaves a 134-byte line — the
size of an ordinary phone message — sitting there. `TerminalDefaults.submitSequenceDelay` is the
beat, and the same rule governs the Mac's own typed deliveries in `SessionMessageDelivery` and
`SessionCoordinator`'s rename request. Because a PTY takes one message at a time, an owed Return
is pressed before any later write reaches that session — a second submission, direct-mode typing,
or remote access stopping — so two messages can never land on one composer line.
An empty `terminalSubmit` is an explicit Return: the iPhone's Compose arrow stays available
without text so a person can accept a highlighted TUI choice. The host writes that Return
immediately, applies the same input authority and request-id replay checks, and acknowledges
it once. Empty Native prompts remain invalid. In the Compose editor, Return itself still inserts
a new line; only the arrow submits.
When the terminal is solo, the same bar can switch between that Compose surface and Direct TUI
input; collaboration temporarily requires Compose and does not overwrite the saved solo choice.

The key bar is two rows. The row against the keyboard starts with the stock cap run and keeps the
way back from the keyboard at its trailing edge; every key may instead be placed on the top row,
where it scrolls through the room between the fixed attachment, Direct/Compose and editor controls.
Small targets stay a dense strip in either place. Apple Color Emoji exceeds the text face's
nominal line box, so both rows retain a 34-point cap well rather than clipping a user-authored
emoji; what the glyph draws inside the well is the font's own — 🫡's face is cropped at its right
edge in the artwork Apple ships on iOS 26.5 and macOS 26.5 (the PNG in the font's `sbix` table is
cut), so it draws that way in every app and in CoreText, UIKit and SwiftUI alike, and no label
pipeline can complete it. Both rows stand their outermost mark on one 8-point margin — the
bottom row a cap's plate, the action row a glyph's ink — so the two read as one bar: each glyph
control is the full 44-point target centred on its symbol, and the row pulls that frame out over
the edge by the control's optical inset on that edge, read once off SwiftUI's own render of the
symbol inside that frame (`MobileDesign.Size.symbolInsets`). The bar's symbols differ by seven
points in width and are not all centred: the key editor's badge hangs nearly two points past the
box SwiftUI lays out, which only a render in the frame keeps. Placed by their frames, the
paperclip stood eleven points inboard of the cap beneath it and the trailing glyphs four points
inboard of the keyboard toggle's. The
customizable run itself is a Termius-style keyboard, and deliberately exceeds Termius's
model where agent TUIs need it: a key can be a *chord* (⇧⇥ — Claude Code's permission-mode
cycle, which Termius cannot put on its bar at all), a snippet that types saved text and
optionally submits it, a raw escape sequence, or a latching ⌃/⌥ that arms for the next key —
including the next keystroke typed on the system keyboard — locks on a second tap, and releases
on a third. `RemoteTerminalKeyboard` in `ThreadingRemoteKit` owns the model and the sequence
encoder (xterm `;N` modifier parameters, DECCKM-aware arrows/Home/End — the fixed bar this
replaced always sent normal-mode arrows); `MobileTerminalKeyboardStore` persists custom layouts
per agent kind with the continuity store's versioned/quarantined archive pattern. Layouts are
device-local on purpose — a phone and an iPad earn different bars — and the stock layout per
agent kind returns on reset. The archive has one 1 MiB encoded ceiling plus layout/key/string
cardinality checks; duplicate key identities and oversized actions are refused without replacing
the active or durable layout. Keys ride the existing `input` frame, so the server's
capability/Focused-mode/size checks apply unchanged. A submitting snippet uses the existing
`terminalSubmit` path instead: the host writes its text and Return separately, the same measured
rule as the Compose surface above. Non-submitting snippets and every ordinary key stay on `input`.
No protocol bump was needed.

A named cap takes its bytes from SwiftTerm's live encoder rather than stopping at that classic
fallback. Codex negotiates kitty keyboard event reporting before `/model`; under that contract a
touch arrow is a press followed by a release, and enhanced functional-key spelling takes
precedence over DECCKM. The bar owns both ends of a touch and sends both events in one ordered PTY
write. Non-submitting snippets and hand-authored raw sequences remain verbatim by definition.

Modifier caps have two compatible lifetimes. A completed tap still cycles off → armed → locked →
off, but the cap is also active from touch-down to touch-up, so holding ⌃ or ⌥ with one finger and
tapping an arrow with another sends one real xterm chord. Using a modifier in that held chord
consumes its later button activation instead of accidentally arming the following key. One shared
button style owns the immediate pressed travel and theme fill for every cap; retained, prewarmed
feedback generators acknowledge completed key and latch actions instead of constructing a cold
generator after each release.

**Clear empties the agent's own input line, and the Mac chooses the keys.** The eraser leads the
action row's fixed controls only when the terminal hello advertised `terminalInputClearing`, which
the host does per session, for a connection that may type, and only for a runtime claiming
`AgentCapabilities.killLineClearsTerminalInput`. The phone sends a bare `terminalInputClear`; the
keys are never on the wire because they are the runtime's, not the terminal's — Ctrl+U kills to
the line start in Claude Code, Codex and OpenCode and is *undo* in Grok's editor. The host types
Ctrl+U/Ctrl+K pairs, which kill both sides of the cursor and then join one neighbouring line from
each side, so they empty a multi-line input wherever the cursor stands and do nothing to an empty
one. Nothing a TUI documents as "clear" was usable: Ctrl+C arms quitting on an empty prompt and
interrupts a turn, a second Escape at an idle Claude prompt opens its rewind chooser, and Claude
2.1.302's `ctrl+l` → `chat:clearInput` binding cleared nothing. The pairs go out as
`TerminalDefaults.inputClearChunkCount` 16-byte writes `inputClearChunkSpacing` apart, because
Claude Code dropped a single 64-byte write of them as a paste while reading 56 bytes as keys. The
first write takes the ordinary input admission, each later one re-checks write access, and any
other input to the session ends the clear so a key typed right after it is not erased. A refusal
is answered with `terminalInputClearRefused`, which the phone survives.

It is the only bar over the keyboard. SwiftTerm fits its own `TerminalAccessory` — a fixed
esc/ctrl/tab/arrow row — from `TerminalView`'s initializer, which stacked a second row of nearly
the same keys under this one; `RemoteTerminalView.dropBuiltInKeyboardAccessory()` clears it
through SwiftTerm's own documented assignment seam, once, because that is the only place it is
installed. The dismiss control that row carried moves onto the key row's trailing edge — the row
nearest the keyboard it controls — where it appears only while a keyboard is actually up: the
terminal is a first responder rather than a focusable SwiftUI field, so there is no other way
back from the keyboard.

The terminal scroll view opts into UIKit's interactive keyboard dismissal. A downward local
scroll toward the keyboard moves it with the finger, including when the sibling Compose editor
owns first responder. UIKit keeps cancellation and scroll routing; no additional pan recognizer
or per-frame transcript work is installed. Vertical bounce stays enabled so a terminal with no
scrollback can begin the gesture too. This remains host-owned input behavior, with the
existing key-bar control as its accessible alternative. The terminal layout host continues to
hold one grid during keyboard motion and commits the settled height once.

That control shipped doing nothing. It broadcast `resignFirstResponder` through
`UIApplication.sendAction(_:to:from:for:)`, the idiom that dismisses a `UITextField`, and the
broadcast does not reach this terminal — `TerminalKeyboardDismissalTests` measures exactly that
and keeps it measured. `TerminalKeyBridge` already holds the live terminal for DECCKM, so it owns
dismissal too: it resigns that view directly and lets the window answer for a composer that took
the keyboard instead. Two smaller faults rode along. The bar's visibility came only from the
keyboard notifications, which say what *changed*, so arriving at a session whose keyboard was
already up produced no notification and no button — it now asks the bridge on appear. And the bar's
icon controls are a bare `Image` in a reserved 44pt frame with no fill behind it, which
answers taps on the glyph alone; the key caps are hit-testable across their whole cap only
because each carries a background. `contentShape` makes the reserved area the real one.
The action row's SF Symbols also cannot be aligned by their equal frames: the customization
badge hangs below its keyboard chassis while the Direct-input glyph is a plain chassis of a
different height, so centering each composite image puts the two boxes on different rows. Their
group aligns on the symbols' first text baseline, adjusted by the symbol's positive lower
alignment-rectangle inset. Composite symbols reserve that inset for their badge; leaving it out
lifted the keyboard chassis on iOS 27. Negative insets represent ordinary ink overshoot and stay
unchanged. The ground line, not the tops, is the shared property, and the rendered test asserts it.
Both horizontal cap runs hide the system scroll-edge effect. The bar already owns its separators
and padding; iOS 27's soft edge material blurred the entire short top run, including neighboring
fixed controls, and made its plates appear to touch the separators.

iPhone and browser continuity is scoped to the exact saved Mac and session. Native and atomic
terminal drafts are written locally as they change, pending request ids survive a reconnect, and
the last open route and reading position are restored without copying one person's draft to
another device. The records are versioned. If one is corrupt, the client preserves a quarantine
copy for diagnosis and fails closed instead of overwriting it with a new blank record. Continuity
mutations build, prune and validate a bounded candidate, persist and verify it, and only then make
it visible to the running UI; a refused oversized draft therefore cannot create state that appears
saved until the next launch disproves it. The optional last-successful model/effort archive applies
that contract separately, keyed by Mac, agent and account, so its corruption cannot block or
overwrite an unsent draft.

An open iOS app receives these events over its authenticated live socket. Background and
lock-screen delivery uses APNs. Development/self-hosted builds can enable the Mac's provider
with:

```sh
THREADING_APNS_KEY_ID=...
THREADING_APNS_TEAM_ID=...
THREADING_APNS_PRIVATE_KEY_PATH=/path/to/AuthKey_....p8
THREADING_APNS_TOPIC=codes.threading.mobile
```

The topic is optional and defaults to the iOS bundle identifier above. This Mac-local override is
compiled only into Debug and internal (`THREADING_INTERNAL`) builds, so a public build cannot be
pointed at a provider key by its launch environment. Without provider credentials or Hosted Direct
the settings page says **Live only**: events still work while the authenticated connection is
alive, but a suspended app cannot receive a remote push. Release, beta and nightly Mac builds are
always Live only, because push to a suspended iPhone goes through the hosted broker below, which
they do not offer.

The current one-secret provider configuration requires a signing key valid for both endpoints.
Existing unrestricted APNs keys can do that; Apple's newer team/topic-scoped keys may instead be
restricted to one environment. The registration selects `api.sandbox.push.apple.com` for a
development token and `api.push.apple.com` for a TestFlight/App Store token; device tokens
themselves never cross between those environments. If the configured key is environment-scoped,
the provider needs separate sandbox/production secrets before it can serve both.

The environment-selected `.p8` file must be a regular UTF-8 file no larger than 64 KiB. It is
read through the opened-file streaming limit before CryptoKit parses it; a metadata preflight is
not trusted because the configured path can be replaced or grown between inspection and read.

### Hosted service

The implemented Cloudflare Worker/D1/Durable Object service owns Sign in with Apple, bounded daily
Apple grant validation, scoped host/device credentials, bounded ICE signaling, TURN provisioning,
and APNs provider signing. It never receives the remote HTTP/WebSocket payload carried inside
WebRTC. Its only push mapping is the encrypted, device-credential-bound APNs registration above;
an authenticated Mac submits one bounded, sanitized event and opaque registration id for each
delivery. Presence remains connection-derived rather than a database heartbeat.

**The Mac's control connection proves it is alive, because a dead one says nothing.** Hosted
Direct is reachable only while the Mac holds one outbound WebSocket to `HostRendezvous`. After a
sleep, a Wi-Fi change or a VPN going away that socket can be dead with every state reading ready:
`URLSessionWebSocketTask.receive()` never returns, nothing is logged, and the service answers every
phone `hostOffline` until something replaces it. Until 2026-09-17 only the daily credential renewal
did. A phone off the Mac's network recorded that refusal at 06:33, 06:38 and 07:15, hours after the
Mac woke at 04:50, as the opaque `other.8`. Four rules now hold:

- **The listener asks.** `PeerHostedHostListener` sends the service's `threading-ping` auto-response
  text every `PeerRendezvousKeepalive.standard.interval` (25 s) and ends as `.unresponsive` when
  nothing arrives within `answerDeadline` (10 s); the ordinary reconnect takes over. The socket
  consumes `threading-pong` itself, so an answer never reaches the envelope parser, where it would
  be an invalid envelope that kills the connection it proves alive. The auto-response is answered by
  the runtime without waking the Durable Object. `PeerHostedHostKeepaliveTests` runs the real
  listener against an in-process WebSocket server that can go quiet.
- **A wake or a path change asks at once.** `RemoteHostedConnectivityMonitor` watches
  `NSWorkspace.didWakeNotification` and `NWPathMonitor` while Hosted Direct is wanted, and
  `RemoteHostedServiceController.connectivityChanged(_:)` probes a standing listener
  (`checkLiveness()`) or starts a reconnect that is waiting out its backoff, unless the path reaches
  nothing. It probes rather than reconnects: a live socket keeps the device tunnels riding on it, and
  a Wi-Fi change on the same interface — the case that kills the socket — is invisible to a filter
  on interface kinds, so every settled path update counts. `RemoteHostedConnectivityTests` is the
  boundary.
- **The service stops trusting a host that stopped asking.** A host socket whose last auto-response
  is older than `BOUNDS.rendezvousKeepaliveStaleMilliseconds` (75 s, two missed rounds) is closed
  with 4004 when a device arrives, and the device is told `hostOffline` at once instead of waiting
  out its negotiation timeout on a sleeping Mac. A host that has never asked is not judged, so an
  older Mac is unaffected. This half needs the Worker deployed; the Mac's half does not.
- **Losing the connection leaves a trace.** The controller journals the control connection coming
  and going — transitions only — as `relayConnected`/`relayFailed` with transport `hosted` in the
  share-safe diagnostic journal and as `Remote transport connected/unavailable` in the event log.
  A rendezvous failure is recorded by name on both ends (`PeerRendezvousError.diagnosticCode`,
  `rendezvous.hostOffline`), never by its bridged `NSError` tag.

None of this can reach a Mac that is asleep: a phone away from home finds it only while it is awake
and online. The settings page says so where it is configured; see
[A sleeping Mac answers no way in](#a-sleeping-mac-answers-no-way-in).

Every channel uses accountless production enrollment after an explicit Hosted Direct opt-in. An existing LAN
choice never turns into Internet reachability merely because the app updates. The accountless
installation secret stays in the Mac's Keychain and is saved before the first enrollment request, so a lost response can
be retried without changing the host's service identity. Removing hosted access revokes its
service account and devices, and records an opt-out locally until the person enables it again.
The initial pilot admits at most 100 accountless installations and eight active device
credentials per installation, enforced by D1 triggers. Each installation is bound to its one
host ID.

New installations also require a 256-bit, single-use pilot invitation. D1 atomically claims its
SHA-256 digest with the installation identity; concurrent claims, expiry and revocation fail the
whole transaction. Existing installations renew with their Keychain secret without another code.
The bounded Settings prompt is host-owned: extensions cannot change admission or credential
custody. The deployment applies migration `0011` before updating the Worker; the migration accepts
writes from the previous Worker during rollout, so invitation enforcement begins with the new
Worker. Do not roll back to an open-enrollment Worker while relying on invitation admission.

TURN issuance reserves three D1 counters in one transaction: 240 per installation/hour, 2,000 per
installation/UTC day and 20,000 globally/UTC day. Failure to reserve keeps STUN-only connectivity;
it never permits unmetered issuance. Eight pending/device rendezvous sessions and eight live
native host tunnels bound concurrency. The provider receives a SHA-256 installation identifier
for usage attribution, with no device names or transcript data. Counters and expired invitations
are purged after seven days by indexed, bounded cleanup pages. Operator commands and the daily
usage/cost check are in `Service/ThreadingControlPlane/README.md`.

These are admission and issuance limits, not a relayed-byte ceiling. The usage command reports
an exceeded daily byte budget with exit status 2 for operator monitoring; it is not a provider
traffic cutoff and no scheduled alert is installed by this change. Credentials retain their
24-hour lifetime until renewal and ICE restart have been verified on long-lived sessions.
Shortening only the token can disconnect a healthy session. Keep the 100-installation pilot cap
until direct success, relay usage/cost and recovery have been measured on physical devices.

The enrollment method follows the configured service rather than the build channel. A local
`dev` build talking to Production therefore shares the anonymous credential namespace and the
**Enable Hosted Access** controls with public builds. Explicit loopback authentication and the
isolated development service keep their existing developer credentials. The Settings page reads
the controller's resolved method and updates its cached controls when the service changes, so it
cannot request Apple sign-in for an accountless service. Enrollment, credential custody,
removal and reachability remain host-owned; this is a
fixed-size setup form and introduces no new per-device work or network callback.

Physical-device development uses a separate `dev.remote.threading.codes` Worker and D1 database.
A Debug Mac or Threading's internal auto-installed Release selects it under **Settings > Advanced
> Developer Settings > Hosted service**; changing the selection replaces only Hosted Direct,
leaving the local listener, private-network connections and app process running.
`THREADING_CONTROL_PLANE_URL` remains the higher-priority launch override for custom and local
service work. Public Release builds always select production, even if installed over a developer
build whose shared defaults domain contains `development`.

The selected environment is a recorded user choice and uses `PreferenceStore` through
`AppSettings.userChoiceDefaults`. Hosted render tests select Development in their per-process
scratch suite, never in the running app's defaults. Temporarily writing the real choice and
restoring it in teardown is insufficient: an overlapping launch can inherit Development, and
a killed test host cannot restore it. `RemoteHostedServiceEnvironmentTests` checks both the
injected-store boundary and the shared settings path used by the Advanced render fixture.

A developer-enabled Mac pointed at the development origin starts a five-minute PKCE-style browser
transaction and opens its Cloudflare Access-protected authorization path. Access allows exact
configured email addresses—never Everyone, a whole email domain or the one-time-PIN login method
as an allow rule—and the Worker independently validates the signed Access assertion, issuer,
application audience and the same email allowlist. Only the initiating Mac holds both the verifier
and high-entropy poll secret, and the transaction is host-bound and single-use. Development
sessions and host credentials last 24 hours and live in a Keychain item separate from production.
The development Worker exposes neither Sign in with Apple nor issue-report intake; its app-facing
routes continue to use their scoped session, host and device bearer credentials rather than an
Access browser cookie.

Scheduled expiry cleanup keeps each D1 delete to a 1,000-row page, then immediately repeats only
the statements that filled their page. An accumulated assertion, notification, rendezvous, or
refresh-session backlog therefore drains in one scheduled invocation instead of losing ground
behind a fixed daily cap.

The Mac remains authoritative for session contents, permission evidence and actual tool
decisions. No hosted store may become a public transcript store or an alternate way around a
revoked membership.

The Mac also selects the hosted-service origin. It includes that origin in the one-time owner
pairing link, and iOS validates and stores it with that paired Mac. There is intentionally no
app-wide iOS control-plane URL: different paired Macs may use the operated service, a local
development Worker, or a self-hosted service. The report-intake URL is configured separately
because an iOS user must be able to send a diagnostic report before pairing a Mac.

Each Mac-side hosted push registration is also stored with the normalized service origin that
minted it. Delivery uses it only while that exact origin is active; a legacy or other-environment
registration remains inert until the phone reconnects and refreshes it. This prevents production
and development opaque recipient IDs from being submitted to one another's broker and lets an
explicit notification request explain the mismatch instead of misreporting the phone as unpaired.

This also gives a clean product boundary for an open-source app: direct/local and self-hosted
remote access remains available, while an official paid iOS/hosted service can sell reliable
rendezvous, account-backed invitations, push delivery and cross-network presence. Payment buys
operated infrastructure and convenience, not a proprietary chat format or an artificial local
feature lock.

## Mirror

**Start or Stop Mirroring to iPhone** (the command palette, or **Mirror to iPhone** in the browser
strip's Browser Options) shows the visible page full screen on the paired owner iPhone. The phone
renders it in its own WebKit, because the phone is what the page is for: its viewport, safe
areas, touch and scroll are the real ones. Nothing asks first, on either device.

- **Which phone.** The owner iPhone that was active most recently. With several, the chip's menu
  switches phone.
- **An idle phone with Threading open** takes the stage at once.
- **A phone in use** — keyboard up, or a finger on the screen in the last five seconds — is never
  taken over. It shows a quiet **Mirror ready · Show** pill below the top bar; the Mac's chip says
  *In use — waiting*. The pill never turns into a takeover by itself.
- **A phone where Threading is not open** gets a time-sensitive notification for two minutes.
  Tapping it opens straight into the stage. Without preview consent it does not name the page,
  and the page's address never goes through Apple or the hosted service. The notification needs
  hosted push (notification protocol 5); without it the chip says *Open Threading on iPhone*, and
  opening Threading within thirty seconds of the click still enters the stage.
- **Localhost pages** go through the same private tunnel as Browse on iPhone, so they need a
  direct route (Threading Direct, Wi-Fi/VPN or Tailscale), not the legacy Relay. Public pages
  load directly. Website data stays on the phone and is discarded when the mirror ends; no Mac
  cookie or login is sent. Private tabs never mirror.
- **Following.** A navigation or reload on the Mac becomes a new revision on the phone. The new
  page loads behind the old one and replaces it without a blank frame, keeping the scroll position
  when it is the same page.

**On the phone.** Hold two fingers still on the screen for the controls: **Reload**,
**Interactive / View Only**, **Lock Rotation**, **?** (the controls guide again) and **End Mirror**.
In View Only one tap brings them up; with VoiceOver, the two-finger scrub does. The first mirror
on a phone teaches the gesture by having you make it, in two short steps you can skip. While the
mirror runs, a Live Activity in the Dynamic Island and on the Lock Screen offers **Return** and
**End**.

**Ending.** **End Mirror** on the phone, **Stop Mirroring** in the Mac chip, **End** in the Live
Activity, revoking the device or turning Remote Access off. Every one returns the phone to the
screen it was on, with any draft untouched. A phone that leaves the app keeps its mirror for
thirty minutes and returns to it directly. **Settings → This Mac → Allow Mirror from this Mac**
switches it off per Mac.

## Security model

- **Native Hosted Direct authenticates the Mac independently of signaling.** The iPhone carries
  HTTPS/WSS through WebRTC to a separate TLS loopback listener on the Mac, presenting the same
  certificate as the private-network doors. Pairing payload v2 includes the Mac's 128-bit QR
  fingerprint; the pin is verified before sending a capability or content. The local HTTP
  listener remains separate for Serve and browser guests. Tunnel `openTLS` is a distinct opcode:
  an old Mac or missing TLS listener refuses it, never falls back to HTTP. Origin-scoped pin
  leases include the ephemeral loopback port and survive for the route lifetime; a retired lease
  cannot erase a newer registration after port reuse. Saved loopback ports are never private
  fallback candidates. Legacy hosted pairings without independently paired identity must scan
  the Mac's current code again. `RemoteListenerTLSTests` runs real TLS through real WebRTC and
  proves a substituted peer certificate receives no bearer, with a successful pinned positive
  control. Physical cross-network and forced-relay verification remains a release gate.
- **Browser guests still trust the hosted page and signaling service.** Browser JavaScript uses
  DTLS plus the HTTP tunnel; it cannot use the native certificate-pinning delegate. It accepts v2
  invitation links for compatibility, but must not be described as having the native independent
  Mac-identity guarantee. The service can deny availability for either client.
- The remote server is separate from Threading's MCP and extension servers, and it binds one
  listener per **door** rather than one listener bound to everything. A door is a network the Mac
  will answer on, and each of its listeners is pinned to one address with `requiredLocalEndpoint`;
  `0.0.0.0` is never bound. Turning one door on therefore cannot start answering on another
  network, which is what keeps "publishes Threading only inside the owner's tailnet" true at bind
  time instead of in a later token check.
- Loopback is not a door anyone chooses. `127.0.0.1` is bound whenever Remote Access is on,
  because the Hosted Direct bridge and Tailscale Serve both forward to it, and it stays cleartext
  for the same reason. While the `lan` door is on, the Mac advertises each bound address, its
  `.local` name and any `remoteAccessAdvertisedHostname` override as `https` `lan` endpoints; while
  the `tailscale` door is on, it advertises each bound tailnet address and this Mac's MagicDNS name
  on the same sticky port as `https` `tailscale` endpoints. Every one of them is marked as
  presenting the Mac's own identity, and **Serve's `*.ts.net:8443` origin is never among them**.
- **A routable door presents a certificate of this Mac's own, and the phone trusts exactly the one
  whose fingerprint it scanned.** There is no certificate authority in the path, which is not a
  downgrade from a public certificate but stronger: no authority can be induced to issue a second
  certificate for the same name, because a name is not what is being trusted. It also means one
  identity serves every address the Mac ever has, so the same pairing keeps working from a VPN, a
  tailnet, or a new DHCP lease. The certificate lists this Mac's addresses and `.local` name as
  subject alternative names for tidiness; **the client checks none of them**, and hostname
  verification is deliberately not performed for a pinned host.
- The private key and its certificate are `0600` files in Threading's own Application Support
  directory, under `RemoteIdentity`, and the identity is rebuilt from them on every launch.
  Deliberately not a Keychain item: an agent's shell can delete a login-keychain item with
  `security delete-generic-password` and no prompt, and this app launches agents with an
  unrestricted shell, so a stray deletion would silently invalidate every pairing. The trade is
  that any process running as this user can read the file, and for a trust root the deletion
  failure is the one that matters. A missing or unreadable identity is a named state, never a
  quiet regenerate: a door with nothing to present binds nothing at all rather than falling back
  to cleartext, and the identity is minted only on first enable and on an explicit reset.
- **Active owner-device and guest-share bearer records prefer the data-protection Keychain.** The
  build probes the entitlement once; a build that cannot use it falls back to the login Keychain
  and the Remote Access page warns that the agent's command line can add or delete entries there.
  On upgrade, a legacy envelope is decoded and fully validated before it is copied. The protected
  write commits before the legacy item is removed, corrupt or future-version data stays untouched,
  and a protected empty sentinel prevents a login-Keychain item planted after the first upgraded
  launch from becoming authority. Once present, the protected item is the only item read for
  authorization. Switching between a profile-signed export and a profile-less local Mac build
  therefore switches credential stores. A pairing created in the login Keychain after a protected
  empty sentinel cannot be promoted on the next profile-signed launch; that would let a shell
  add an owner credential. The local auto-installer keeps the installed app's Keychain choice:
  a protected installation requires a valid Developer ID profile, while a login-Keychain
  installation stays there even if a profile later appears. A first installation uses the profile
  when available. Moving between those stores requires an explicit migration. Pair again if the
  Mac no longer recognizes a saved bearer. The phone treats that
  401 as a pairing
  action and stops automatic retries instead of letting later 429 responses hide the cause.
- **APNs routing metadata is a separate, authorization-free Keychain item.** It follows the same
  protected-when-available storage and validation-first migration rules, but contains no bearer.
  Startup joins each record to a current device-bound capability before making it active, so a
  corrupt notification item cannot disable pairing and an orphan cannot restore revoked access.
- Alternate Debug bundle identifiers namespace remote Keychain services by their bundle ID,
  including owner/guest records, notification subscriptions and hosted credentials. A separate
  `CFFIXED_USER_HOME` alone does not isolate the login Keychain. The regular `codes.threading`
  identity and Release builds retain their existing service names.
- The pairing code carries the fingerprint. `SHA-256` over the leaf certificate's DER, truncated
  to 128 bits and written base32 upper case, is 26 characters entirely inside QR's alphanumeric
  mode, and it rides as a second fragment component: `HTTPS://192.168.1.42:8760#<token>.<code>`.
  Neither the pairing token's alphabet nor a bearer's contains `.`, so the split is unambiguous,
  and a client written before this reads the whole fragment as one bearer and is refused with a
  401 rather than connecting unpinned. `/api/me` carries the whole 64-character hex fingerprint to
  an owner, so a phone that scanned 128 bits holds all 256 immediately afterwards.
- **The identity can be replaced without re-pairing.** A phone connected over the pinned channel
  is talking to the holder of the private key, so a successor announced there is authenticated by
  the identity it replaces: the Mac mints the next certificate, advertises it as
  `nextPinnedFingerprint`, and switches to it when asked, on the same port and without touching
  loopback. A device that has read the announcement pins both and does not notice. An announcement
  arriving over an unpinned connection is not one. "Reset identity" therefore becomes the path for
  a *lost* key rather than the only path there is, and it is the one action that does unpair every
  device that did not receive an announcement.
- The listener's port is sticky. It tries the configured port, `8760` by default and editable
  between 1024 and 65535, and on a collision walks `8760` to `8769` in order and reports the port
  it actually took. It never falls back to a port the kernel picked: an ephemeral port meant the
  Mac's address changed on every launch, which is what made a paired phone re-scan after a
  restart. A client walks the same range before deciding the Mac has moved. If every port in the
  range is taken, Remote Access fails with that as the reason rather than starting somewhere
  nobody can predict.
- Interfaces come and go, so the listener set is rebuilt when the network path changes rather
  than enumerated once at start. A door whose interfaces are absent reports itself as not
  currently reachable and takes nothing else down with it. `socketfilterfw` supplies a
  best-effort hint about the macOS Application Firewall; it is only ever a hint, because a probe
  from this Mac to its own address is local traffic the firewall does not filter. Only a phone
  that connected proves reachability.
- **This network** and **Through a VPN** bind routable addresses, which is a change of exposure:
  Threading becomes an app that accepts incoming connections. Nothing is bound that a way in did
  not ask for, every routable listener presents this Mac's pinned certificate, and loopback stays
  cleartext because the Hosted Direct bridge and Tailscale Serve talk plain HTTP to it. No router
  port is forwarded and no inbound firewall rule is opened on your router; what changes is that
  this Mac answers on a network you are already on.
- **A one-chat guest link opens nothing new.** It points at a way in that is already bound and is
  reached the same way an owner device reaches it, with the same certificate and the same
  authorization path. A guest holds a bearer for one chat, is never sent this Mac's endpoint list,
  and never learns an identity from `/api/me`. Nothing starts on their behalf, and revoking the
  link or the member ends it immediately.
- While **Tailscale** is on, the listener binds the addresses this Mac holds on its tailnet, with
  the same pinned identity and the same sticky port as every other routable door. Tailscale filters
  packets between nodes whatever port they are on, so the tailnet's ACL policy still decides who
  may reach it; **a rule written against Serve's 8443 has to be rewritten against the listener's
  port**, which is migration rather than a capability change. Tailscale still relays encrypted
  WireGuard traffic when peers cannot connect directly.
- While **Open in a browser on your tailnet** is on, Tailscale Serve additionally exposes the
  loopback listener as HTTPS/WSS on dedicated port 8443 under the `*.ts.net` name. Threading
  removes only that exact Serve handler when it stops and never runs `tailscale serve reset`, which
  could erase unrelated services. Before starting, it reads `tailscale serve status --json` and
  refuses to replace an existing HTTPS handler on 8443; remove that handler explicitly and retry.
  Serve runs in acknowledged background mode and every CLI probe has a bounded timeout, so a wedged
  CLI cannot leave the sub-option permanently starting. **Enabling it publishes the
  machine/tailnet DNS name in public certificate-transparency logs**; it does not publish chat
  contents or make the service public, and it is off by default for that reason. No phone uses it:
  the iOS app pins the certificate this Mac holds and reaches the tailnet address directly.
- Every launch mints a random 128-bit, one-time owner bootstrap, and every chat invite mints an
  independent random 256-bit single-use token scoped to one session. It arrives in the URL
  fragment, so the browser does not include it in its initial HTTP request or referrer. On
  acceptance the host replaces it with a fresh 256-bit device-bound bearer. Native owner
  credentials live in Keychain on both Mac and iPhone; browser owner access remains tab-scoped.
  The fragment is removed from the address bar and history.
- The owner bootstrap is base32 and 128-bit rather than base64url and 256-bit *because it has to be
  photographed*. Its whole payload is a QR code, and QR's alphanumeric mode — 5.5 bits per
  character against byte mode's 8 — has no lower case, so a mixed-case token forces the densest
  possible symbol. Written as base32, alongside an upper-cased scheme and host
  (`RemoteConnectionLink.scannablePayload`), a LAN door with the fingerprint beside the token
  encodes in 33 modules; the 52-character relay host it replaced needed 37 with the token alone,
  and 41 before the token changed. It remains an unguessable online-only bootstrap held in memory, is accepted once (with a
  short same-device retry window for a lost response), and rotates immediately. Invitation and
  durable device bearers remain 256-bit base64url: they travel by copied link or protocol
  exchange, never by camera, so they buy nothing from the QR trade.
- Pairing-link decoding re-enters the same failable initializer as scanned and programmatic links.
  Synthesized `Codable` would otherwise bypass the HTTP(S), host, user-info and non-empty-bearer
  checks and manufacture a value its non-optional endpoint accessors could not safely represent.
  The validated share URL is derived once at construction, while only the normalized origin and
  bearer are persisted.
- **The 128-bit choice was forced by the host, and the host has since shortened.** A 52-character
  `trycloudflare.com` hostname used to be most of the payload; a LAN door is `192.168.1.42:8760`
  and the fingerprint is now the longest thing riding beside the token. At level M the shipping
  payload measures 33 modules (`PairingCodeImageTests` holds the number). Full 256-bit entropy
  would cost versions the code does not need to spend, so the bootstrap stays 128-bit: it is
  online-only, held in memory, and rotated on first use. Upper-casing the origin keeps earning
  either way.
- API and WebSocket access require the accepted bearer and matching device id. Only a paired
  interactive all-sessions owner may
  create, rename, pin, archive or restore sessions, or select the shared app appearance and a
  session's visual terminal theme. Workspace browser metadata and bounded visible-tab snapshots,
  plus checkout reads including Git Review, repository files, and detected image/PDF/HTML/archive/document/diagram attachments,
  also require that owner scope. Handing the Mac a file to send with a prompt requires it too, and
  is the only write into the host filesystem a remote client has; see
  [Sending a file from the phone](#sending-a-file-from-the-phone) for its bounds. View-only and
  guest links cannot change host state, read checkout
  files, or receive browser pixels. Permanent deletion remains a Mac-only action.
  Catalogue event deltas apply the same scope before emitting anything: an out-of-scope row
  change sends neither a summary nor the changed conversation's identifier or activity timing.
  Archiving a live session immediately disconnects any remote viewer already attached to it.
- Authentication failures are rate-limited globally and per device, and slow WebSocket consumers
  are dropped instead of being allowed to back-pressure an agent's terminal. Inbound WebSocket
  reads are decoded with a cursor and compacted once per network receive; a batch of thousands of
  minimal pre-authentication frames therefore remains linear work on the server's shared queue.
  A frame and a complete reassembled message are each capped at 1 MiB. Every continuation is
  compared with the buffer's remaining capacity before `Data.append`, so the transient retained
  message never exceeds the stated cap; the server admits at most 32 connections.
  An HTTP connection is bounded by silence rather than by age: a socket that opens and says
  nothing, a request nobody answers, and a keep-alive connection nobody uses again are each
  closed after 60 seconds, while one that keeps serving requests lives as long as it is used.
  Measured from accept, that bound was a lifetime: a phone's pooled connection was cut off in
  the middle of a browser preview capture, and the phone reported its network connection lost.
- Native REST mutations carry a request id. The Mac coalesces concurrent duplicates and keeps the
  bounded result for five minutes, while rejecting the same id with a different path or semantic
  JSON body. JSON key order and whitespace are normalized before fingerprinting, and iOS emits
  sorted keys as compatibility with installed hosts that fingerprinted bytes. The iPhone can
  therefore retry a lost response, including over another advertised endpoint, without starting
  two sessions or applying an action twice. Native prompts and atomic terminal
  lines use the same five-minute principle on their WebSocket: the draft stays visible until an
  authoritative result arrives, and reconnect retries the same id only inside a shorter client
  window. The cache retains a fingerprint and status, never prompt text. Live terminal and
  conversation output frames are not replayed as actions; reconnect receives authoritative state.
- Unused invitations expire after 24 hours; accepted guest memberships remain in Keychain until
  that share or member is explicitly revoked. Turning Remote Access off or quitting Threading
  disconnects every open socket immediately and empties the live authority map; starting again
  rehydrates only the still-valid durable records. Paired owner credentials follow the same
  suspend/rehydrate rule; revoke the named device in Settings to remove one permanently.

Treat the owner QR code and every copied share URL like passwords. The owner code is intentionally
much stronger than a guest URL; only show it to devices you control.

### Discovery on the same network

The `lan` door works without discovery: the Mac advertises its addresses through `/api/me` and
the phone remembers them. Discovery answers the question that list cannot, which is where the Mac
is *now* after DHCP moved it. Without it a new lease costs a re-pair; with it the phone
re-resolves and carries on.

- **What is broadcast.** While Remote Access is on, the `lan` door is bound and
  `remoteAccessDiscoveryEnabled` is on, the Mac registers `_threading._tcp` on that door's
  listeners and nowhere else. The instance name is an opaque 16-character token derived from this
  Mac's id, never the computer name: `NWListener.Service(name: nil, …)` advertises under the
  computer name, which usually contains the user's own. The TXT record carries three values and
  the parser on both ends refuses a fourth: the host id, the protocol version, and the full
  64-character certificate fingerprint. No user name, no project names, no chat titles. macOS
  broadcasts this Mac's `.local` hostname regardless of Threading; that one is not ours to hide.
- **One registration, not one per address.** Several LAN interfaces mean several listeners under
  the one door, but Bonjour advertises a host: the SRV record names the `.local` hostname and the
  address records behind it already cover every interface. A second registration of the same name
  and port would only earn a platform rename.
- **The announcement follows what is bound.** A door with no address on it announces nothing, and
  the record names the certificate the door presents, so rotating the identity re-registers with
  the new fingerprint on the same port. Turning discovery off withdraws the registration and
  leaves the door open; the addresses are still advertised through `/api/me`.
- **Match, do not trust. Pairing stays QR-only.** A discovered service is interesting to the phone
  only when its TXT fingerprint is one that phone already accepts for a Mac it has already
  paired with, current or announced successor. Everything else is ignored, including an unpaired
  Mac advertising the same service type and a service claiming a paired Mac's host id with a
  different fingerprint. A match puts the record's *existing* pins in force for the newly learned
  address and changes nothing else: no pairing is created, no pin is learned or widened, and the
  connection that follows still has to be answered by the certificate behind that fingerprint.
  A guest capability never matches at all.
- **The phone browses only in the foreground, and only when it has a Mac to look for.** The
  tracked services and the remembered addresses both have ceilings, one service is resolved at a
  time with a deadline, and the browser is stopped in the background. A discovered address is
  held in memory rather than written into the pairing: it is a fact about the network the phone is
  on right now.
- **Denial degrades.** If iOS Local Network access is refused, browsing finds nothing and the
  advertised endpoint list is the fallback, exactly as it is for a VPN or tailnet address.
- **It does not cross a tunnel.** Multicast rarely crosses WireGuard, so UniFi Teleport, an
  ordinary VPN and the tailnet carry no discovery. They do not need it: those addresses come from
  the advertised list, and `remoteAccessAdvertisedHostname` is the escape hatch for an address the
  Mac cannot enumerate.
- **Two rows on the Remote Access page, inside the "This network" card.** *Announce on this
  network* is `remoteAccessDiscoveryEnabled` and states the payload rather than describing it:
  an opaque name, this Mac's id, its protocol version and its certificate fingerprint, never the
  computer name and never the user's, and pairing still needs the code. Under it, *Announced as
  <name>* prints the instance name currently registered, which is the one part of the payload
  that is safe to show and the only way a person can check by eye that no name of theirs is on
  the network. Both come from `RemoteDiscoveryPresentation`, so the states are rendered from a
  value rather than from a live registration a hosted test must not make.
- **Local network privacy applies to the Mac too.** macOS 15 brought it over from iOS, and Apple's
  TN3179 is explicit that *every* Bonjour operation needs the privilege, registering a service
  included. So Threading's own `Info.plist` carries `NSLocalNetworkUsageDescription` and
  `NSBonjourServices`, and the first announcement is what asks. Listening for and accepting
  incoming TCP needs no privilege, which is why the door itself works whatever the answer is.
  Measured on macOS 26.5: the same registration completed in about 0.7 seconds from a
  Terminal-run binary, which TN3179 exempts along with daemons and root, and completed not at all
  under an app identity whose privilege was undetermined. A hosted test is in the second group, so
  the real round trip is a manual `dns-sd` check written down in `RemoteServiceDiscoveryTests`
  rather than a test that would fail on every machine.

**Wake on Demand comes with the advertisement, under two conditions.** macOS hands a
Bonjour-advertised listener to a Sleep Proxy on the network, which is an Apple TV, a HomePod or a
capable router, and the proxy answers for the sleeping Mac and wakes it when somebody connects.
`RemoteWakeOnDemandFacts` holds the two inputs: whether "Wake for network access" is on, read from
`pmset`, and whether a sleep proxy answered a short `_sleep-proxy._udp` browse. `canWakeThisMac`
is true only when **both** hold, and unknown is never yes. With the setting off macOS never hands
the registration over; with no proxy present there is nothing to answer for a sleeping Mac and it
sleeps through every attempt exactly as before. Nothing may render "can wake this Mac" from
anything but that value.

The settings page states it as a fact line under the announcement, and there are five of them:
*Can wake this Mac from sleep* when both facts hold, *Wake for network access is off in System
Settings ▸ Energy*, *No sleep proxy on this network; an Apple TV or HomePod provides one*, *Not
checked yet* while either fact is unknown, and *Waking needs an announcement on this network*
when nothing is registered. The last one is not redundant: a Sleep Proxy answers for an
*advertised service*, so both facts can hold on a Mac that is announcing nothing, and without it
the page would promise waking through a service it had just withdrawn. The two facts are read
when the page appears and when the `lan` door's state changes, never on a timer: reading them
costs a child process and a multicast browse, and a sleep proxy is a property of the network this
Mac is attached to rather than of the Mac.

### Over a VPN, and over Teleport

A VPN puts the phone on a network this Mac is already listening on, so almost nothing here is
new: the `lan` door answers, the certificate is the same one, and the port is the same sticky
port. What is new is honesty about which door an address arrived on. Every VPN and the tailnet
appear as a `utun`, and the only thing telling them apart is whether the tunnel carries an
address out of `100.64.0.0/10`; anything else on a `utun` is somebody's VPN and is advertised as
kind `vpn`. UniFi Teleport is WireGuard underneath and hands the phone an address inside the home
network, which is the case that looks most like the LAN and is still not it. A rule that read
the address alone would advertise Teleport's endpoint as `lan`, and a phone would try it while
off the Wi-Fi. `RemoteListenerDoorTests` asserts the classification, its range edges, and the kinds
`doorEndpoints` publishes.

**Discovery does not reach here.** Multicast rarely crosses WireGuard, so a tunnel carries no
Bonjour: the advertised endpoint list is what makes a VPN work, and
`remoteAccessAdvertisedHostname` is the escape hatch for an address this Mac cannot enumerate.
Nothing about waking applies either, for the same reason: a Sleep Proxy is a link-local
service.

**Not yet run.** The plan's §7 acceptance is a live check with hardware this repository cannot
stand in for, so it is written down rather than asserted:

- [ ] With Teleport connected on **cellular** (Wi-Fi off on the phone, so nothing can be reached
      the short way), the phone reaches the Mac and the chat list loads.
- [ ] It uses the **same pinned certificate**: the 26-character identity code the phone shows for
      that Mac matches the one on the Mac's Remote Access page, and no
      "This Mac's identity does not match" state appears.
- [ ] It uses the **same port**, the one the `lan` door reports on the Wi-Fi.
- [ ] **No re-pairing and no settings change** on either device: the tunnel goes up, the phone
      connects, and nothing is scanned.
- [ ] The Mac's advertised address list refreshes when the tunnel goes up and down, rather than
      keeping one address for the life of the process.
- [ ] Bonjour is confirmed absent over the tunnel (`dns-sd -B _threading._tcp` from the phone's
      side of it finds nothing), which is expected and is why the address list carries this.
- [ ] Only one packet-tunnel VPN runs on iOS at a time, so Teleport and Tailscale are checked one
      at a time rather than together.

### iPhone trust evaluation

<!-- Owned by the iOS client. Self-contained on purpose: nothing above or below depends on it. -->

The phone trusts one public key, learned by photographing a code on the Mac's own screen. There
is no certificate authority in that path, and therefore no authority that can be induced to issue
a second certificate for the same address.

- **One pinning delegate, both sessions.** `RemoteClient` owns a request session and a WebSocket
  session, and `RemoteCertificatePinningDelegate` is attached to both. A server-trust challenge
  goes to the session-level delegate, so a socket on a session without one silently keeps stock
  evaluation, which refuses a Mac's self-signed leaf outright. `RemoteHostTrustTests` asserts the
  two sessions hold the same object rather than two configured alike.
- **Two sources for a pin, and no third.** The scanned pairing link pins its own host before the
  first request is made over it. An owner `/api/me` response pins the host of every advertised
  endpoint carrying `identity: "pinned"`, which now includes the tailnet address and this Mac's
  MagicDNS name. An endpoint without that flag keeps stock evaluation, because it is terminated by
  somebody else's certificate and pinning that host would refuse the one endpoint that works; no
  build advertises one today, since Serve's origin is never sent. A guest capability never teaches
  a phone a pin.
- **Why a `/api/me` response is trustworthy.** It exists only because the pin matched or because
  the system validated a publicly issued certificate; a refused challenge produces no response to
  read. So the fingerprints in it are the Mac's own word about its identity.
- **Rotation without re-pairing.** `nextPinnedFingerprint` is accepted beside the current one, so
  a Mac can announce its successor over the pinned channel and start presenting it later with no
  device scanning anything. When a later response reports the successor as current, the phone's
  record follows and the retired certificate stops being accepted. Absence never clears a pin: a
  host that says nothing about its identity is an older Mac, not an instruction to stop pinning.
- **Hostname verification is deliberately not performed for a pinned host.** The certificate
  covers no name a certificate authority could vouch for, and one identity serving every address
  the Mac ever has is what makes a VPN address, a tailnet address and a new DHCP lease work with
  the same pin.
- **A mismatch is its own named failure.** A cancelled server-trust challenge surfaces as
  `URLError(-999)` with no underlying error, so the delegate records its own verdict per host and
  the client reads that. The phone says "This Mac's identity does not match the one you paired
  with", offers re-pairing, and never presents it as a generic network error or as a changed
  address. A support report carries the verdict as a token; the fingerprint itself is not a fact
  a report contains.
- **The dashboard stops loading when the attempt has stopped.** An offline phase retains the
  structured failure rather than only its sentence, so an owner with no cached catalogue gets a
  recovery card instead of an indeterminate “Loading sessions…” card. It names only the saved
  doors in compact product language (LAN, Tailscale, VPN or Direct), never an address or port,
  offers the cause-specific next step, and keeps re-scanning available after an ordinary route
  failure. The complete 26-character identity already pinned by the phone is shown for comparison
  with **Settings ▸ Remote Access** on the Mac; a mismatch has no “trust this answer” shortcut.
  **Report a problem** opens the app-owned private-report consent sheet without capturing the
  screen. Its reviewed package is written to the protected iOS outbox before delivery, so neither
  the Mac route nor immediate Internet connectivity is required; the same idempotent package
  retries when connectivity returns in the foreground. Reporting and outbox policy remain
  host-owned alongside connection truth and recovery actions.
  This recovery surface is deliberately host-only under the customization-surface gate: Threading
  retains connection truth, certificate comparison and every recovery action even where other
  presentation is customizable.
- **Persisted with the pairing.** Both fingerprints live on the paired-host Keychain record, so
  the pin is in force on the first request after a relaunch rather than only after the request
  that would have learned it. The 26-character code is shown beside the Mac in Choose Mac for
  comparison against the Mac's own settings page.
- **The port walk is not a trust decision.** A `lan` address on the sticky range is retried on
  the remaining ports of that range, in the listener's own order, and only while nothing has
  answered. An HTTP status, an authentication refusal or a refused certificate ends that door
  immediately.
- **A door is also over when its address definitively cannot be reached.** A name-resolution or
  explicit no-route failure rules out every remaining port at that address, so `RemoteDoorWalk`
  moves to the next door and records one bounded skip decision. A generic request timeout is not
  such a verdict: URLSession does not say whether a port was filtered or a server accepted the
  connection and stalled, and a listener may still occupy another port of the sticky range. The
  read-only catalogue races network families independently, so preserving that port walk does
  not put a viable Tailscale or VPN lane behind repeated LAN timeouts. A refusal also keeps
  walking; finding a listener on another port is the walk's reason to exist.
- **Local Network access.** `NSLocalNetworkUsageDescription` ships with the `lan` door because
  iOS prompts on the first unicast to a same-subnet private address, not only on Bonjour. A
  denial produces an ordinary no-route error, which the phone tells apart from an absent host by
  the address it was aimed at, and reports as its own state with the Settings link.

## Distributed-build gate and beta limitations

Remote Access ships on every channel. Release, beta and nightly builds offer its local ways in —
**This network**, **Through a VPN**, **Tailscale** and **Open in a browser on your tailnet** — so
the Threading iPhone app can pair with a notarized Mac. The master switch is off by default
everywhere. `BuildChannel.offersHostedDirect` now includes public channels:

- **Production Hosted Direct is accountless on every channel.** A fresh Mac enrolls with a private installation secret
  instead of the Sign in with Apple entitlement that Developer ID cannot carry. The Settings page
  shows the Hosted Direct row, which carries the Threading Direct way in, without an Apple button. The person
  can remove its hosted identity and re-enable enrollment later.
- **An inherited opt-in is cleared once.** A public build installed over a development build shares
  its defaults domain. On its first launch `AppSettings` clears a stored `remoteAccessEnabled =
  true` without notifying and writes `didClearRemoteAccessForPublicChannel`, so it never starts a
  listener switched on in a different build; every later opt-in in a public build persists. The
  marker is one-time: somebody who afterwards turns the switch on in a development build and then
  reinstalls a public one keeps that newer choice.
- **Share links keep their invitation wrapper.** Private-route invitations are still written as
  `https://remote.threading.codes/join#…`: the wrapper names no account and carries no credential,
  and the payload stays in the fragment.
- **Without Hosted Direct, notifications are Live only.** Push to a suspended iPhone needs the hosted broker, and the
  `THREADING_APNS_*` override is compiled only into Debug and internal builds. Live notifications
  over the authenticated events socket work in every build.
- **Not yet observed on a notarized build:** the Local Network prompt for Bonjour discovery, the
  application firewall's treatment of a Developer ID listener on a routable address (see
  `permissions.md`), and the data-protection Keychain for pairing records. Check them on the first
  nightly that carries this.

Ordinary uninjected `dev` builds keep Hosted Direct for development and connection-matrix testing.

### Joint verification before the next TestFlight upload

The October 11 native TLS and pilot-admission changes are local until deployment and device
verification. Apply `0011` and the Worker to the isolated Development environment for the physical
network matrix, and run the updated Mac and iPhone against it. Development uses its existing
Cloudflare Access login and deliberately does not expose accountless enrollment. Exercise pilot
admission against the local Worker's accountless API (as the D1 tests do), then verify the full
fresh-Mac enrollment on an isolated pilot profile during the controlled production rollout.
Keep the ordinary production installation and its Keychain credentials during this exercise.

1. Missing, expired and already-used pilot invitations must refuse accountless enrollment. A fresh
   code enrolls one installation; renewing that installation must work without another code.
   The fresh-Mac UI check uses **Enable Hosted Access → Enter Pilot Invitation…** on the pilot
   profile, without deleting or replacing the owner's normal Keychain record.
2. Scan the updated Mac's hosted QR. The iPhone connection details must report **Pinned and
   verified**. A legacy pinless Direct pairing must ask for a new scan. Old Macs must fail closed
   for native Direct, while LAN/Tailscale remain available when their pinned routes work.
3. Open a chat and transfer an attachment on Wi-Fi, switch the phone to cellular, background and
   foreground it, then sleep/wake the Mac. Check recovery and the selected route; an asleep Mac
   must not be reported connected.
4. Force TURN UDP, TCP and TLS using the peer-package release probe; record route and negotiation
   time. Run the same pinned native flow with forced relay on the device matrix. Neither a
   same-machine WebRTC test nor an ordinary Wi-Fi test proves relay connectivity.
5. Read the day's provider usage with `scripts/turn-usage.mjs`, confirm the tagged installation
   appears, and choose the daily monitoring budget/schedule. Issuance caps do not cap live bytes.
6. Confirm one-chat guest scope and revocation, plus background APNs on a distribution build.
   Deploy the separately built invitation page before distributing v2 links to browser guests.
   Publish the revised privacy page and then use the guarded Fastlane beta lane for the exact
   signed archive. The privacy-site Firebase login remains an operator prerequisite.

Production and development services are operated independently of this checkout. The checked-in
Worker configurations remain templates with deliberately invalid D1 identifiers until rendered
for deployment; that placeholder is not evidence that a live service is absent. Verify deployed
readiness and protocol versions, scoped authentication, TURN and Apple registration before
relying on a new API capability. The public invitation-page Worker has no service credentials
or database and deploys independently on its invitation, client-asset and association routes. A forced TURN-only run and the
broader NAT/sleep/handoff matrix remain distributed-release gates.

Every advertised route is stable now, which is what lets a pairing survive a restart: a bound
address and the sticky port are the same tomorrow, and a phone that finds neither learns the
current list from the next route that does answer. A phone still paired to a retired Quick Tunnel
address has a dead endpoint and no way to learn a live one, so those pairings have to be scanned
once more. An owner paired over the tailnet reconnects after a Mac or app restart without
rescanning as long as Tailscale is running on both devices.

**Public guest invitations open the browser client or Threading app.** With Hosted Direct ready,
chat guests can connect across networks through an encrypted peer connection on every channel.
A private-route invitation still requires access to the Mac’s network. The Mac must remain online.

On iPhone, Tailscale must be connected before this Mac's tailnet address or MagicDNS name is
reachable. iOS permits only one active packet-tunnel VPN at a time, so another VPN may prevent that
connection; in that situation reach this Mac over the VPN you do have connected, which the network
way in already answers.

An operated release can add account-backed rendezvous and invitations. Without recipient
accounts Threading cannot
push to a friend *before* they accept a share link; their messaging app carries the invitation,
then Threading registers that accepted capability and can notify the device from then on.

Remote access cannot wake a Mac that is offline, and cannot wake a sleeping one except on the
same network, where the sleep proxy path above can: both "Wake for network access" and a proxy on
the network are required, and Threading claims it only when it has observed both. A remotely
resumed session starts in the background and does not activate or bring Threading's Mac window to
the front. While Remote Access is starting or listening, Threading holds a
`userInitiatedAllowingIdleSystemSleep` process activity. This prevents App Nap from suspending the
main-actor work behind an otherwise healthy listener when the app has no visible window, while
deliberately preserving normal system sleep unless **Keep this Mac awake** says otherwise (see
[A sleeping Mac answers no way in](#a-sleeping-mac-answers-no-way-in)). The activity ends when
Remote Access stops or its listener fails, and so does any keep-awake assertion.

Remote session creation intentionally exposes only checkouts the Mac already knows. Git Review,
the read-only repository browser, detected image/PDF previews, and browser follow snapshots have
separate owner-only and size boundaries; file surfaces additionally enforce path containment.
Arbitrary filesystem access, browser control from the phone, and private browser pixels are not
exposed. Composer attachment uploads are — narrowly, and only as described under
[Sending a file from the phone](#sending-a-file-from-the-phone); the phone can put a file in the
attachment store of one session it may already write to, and can do nothing else with the
filesystem.

For the tailnet way in, install and sign in to Tailscale on the Mac and iPhone, and make sure its
ACLs allow the iPhone identity to reach the Mac **on the listener's port** (`8760` by default), not
on Serve's 8443. Enabling HTTPS for the tailnet is needed only for the browser sub-option.
Threading invokes the local `tailscale` CLI to read this Mac's status and, when that sub-option is
on, to publish and remove its own Serve handler; it does not sign in, change tailnet ACLs, or
enable the VPN for you.

At the server boundary, socket parsing remains on one serial network queue. Successful
authentication publishes one immutable `RemoteAuthenticatedPeer` under a lock — authorization,
device id, display name and authentication time become visible together. Main-actor sharing and
notification code reads that snapshot once per decision; it never assembles an identity from
independently mutable connection fields.

The loopback transport does not locate `AppDelegate`, a window, or a process singleton. Its
composition root supplies separate typed capabilities for session queries, durable mutations,
runtime status, settings mutations, and structured logging, together with its remote-specific
mirror, notification, archive, attachment, and extension collaborators. `RemoteSessionCommands`
remains the narrow main-actor capability for creating or resuming a session and reconciling
navigation after durable metadata, archive, or surface changes. These are also integration-test
seams: the real HTTP server proves routing and refusal behavior through recording capabilities
with no AppKit window graph or ambient project/runtime lookup.

## Implementation map

- `Sources/Threading/Core/Remote`: the HTTP/WebSocket server and its per-door listener set
  (`RemoteListenerSet`, `RemoteAccessDoors`), the pinned identity the routable doors present
  (`RemoteAccessIdentity` and the `RemoteIdentity*` encoders behind it), durable owner-device
  registry, authentication, the Tailscale Serve transport, routing, the application
  command capability, and live session mirrors. Hosted Direct's Mac half is
  `RemoteHostedServiceController`, with `RemoteHostedConnectivityMonitor` telling it when a wake or
  a network change may have killed its control socket.
- `Packages/ThreadingPeerTransport`: the rendezvous socket and envelope, the host listener and its
  keepalive (`PeerRendezvousKeepalive`), and the WebRTC tunnel both ends of Hosted Direct use.
- `Sources/Threading/Resources/RemoteClient`: dependency-free browser client. A browser on the
  LAN or the tailnet meets a certificate interstitial against a pinned self-signed identity;
  **Open in a browser on your tailnet** (`TailscaleServeTransport`) is the opt-in way around that
  on a tailnet, and the iOS app is unaffected because it pins. Its five allowlisted bundle assets
  are loaded lazily once per server lifetime; browser `no-store` remains a privacy and protocol
  requirement, not a reason to repeat synchronous disk reads on the connection queue.
- `ThreadingRemoteKit`: versioned wire DTOs, pairing-link parsing, the fingerprint codec and
  pinning policy (`RemoteHostPinning`), and the discovery vocabulary both ends have to agree on
  (`RemoteServiceDiscovery`: the service type, the TXT keys, and the opaque instance name).
- `Sources/ThreadingMobile`: SwiftUI iOS shell, UIKit Native-conversation timeline and SwiftTerm
  terminal surface.
- `docs/NOTIFICATION_E2E.md`: opt-in real APNs and Claude → MCP → APNs verification.
- `docs/REMOTE_DIAGNOSTICS.md`: privacy boundary, cross-device tracing and support workflow.

## Face ID approvals

Off by default, in every build. A local client on the Mac, keyvault first, can ask the paired
iPhone to approve one use of a secret with Face ID instead of the Mac's Touch ID. The Mac never
holds the secret: it seals it to the phone and hands back what the phone opened.

- **Two switches, both local.** Settings → Remote Access → Face ID Approvals turns it on
  (`secretApprovalsEnabled`, catalogue-only, never remotely mutable) and shows an eight-digit,
  five-minute, five-attempt code; the phone enrolls with it. The local socket exists only while
  Remote Access and that switch are both on.
- **One phone, two Secure Enclave keys.** Enrollment sends a P-256 signing key and a P-256
  key-agreement key, both `biometryCurrentSet` and `WhenUnlockedThisDeviceOnly` on the phone.
  The Mac keeps their public halves in the protected Keychain when this build can use it, with
  the owner grant and device that enrolled; an agent's shell cannot swap in its own.
- **The key decides, not the pairing** (2026-11-23). Any owner device may read and deny what
  waits, each copy naming the device that read it; only a signature by the enrolled key over a
  copy shown to that same device approves.
  The phone's keys live in its Secure Enclave per Mac and survive a new pairing, so a re-paired
  phone's first approval moves the enrollment to its new pairing. Binding answers to the pairing
  that enrolled broke approvals without a word: the phone had re-paired, the alert still reached
  it through the old pairing, and every read from the new one was refused.
- **Sealing.** `wrap` (local) seals a secret to the phone's agreement key: ECIES over P-256,
  HKDF-SHA256, AES-GCM (`RemoteSecretEnvelope`). The Mac cannot open the result.
- **Asking.** A local client connects to `~/Library/Application Support/Threading/approvals/
  approvals.sock` (`0700` directory) and sends `unwrap` with the envelope, a title and at most
  twelve short lines. The broker adds `requester`, the connecting process chain as the kernel
  reports it (`LOCAL_PEERPID`), so the phone shows who asks rather than who claims to. Up to
  eight requests wait at once, each for 120 seconds unless the client asks for longer (local
  protocol 2, below). The listener and each connection are closed on exec (2026-11-24): two
  login shells this app forked through `forkpty` had inherited the listener, and whatever
  holds it can accept a `wrap`, which carries the secret in the clear.
- **Telling the phone.** A request raises a `secretApproval` notification for every owner device
  that can manage this Mac (2026-11-24). It went to the enrolling pairing alone until the control
  plane stopped knowing that pairing's push registration: the phone had re-paired, so six alerts
  in two days were refused with a 404 and the phone heard nothing. The enrollment would only have
  moved on an approval, and nothing told the phone there was one to make. Hearing of a request
  grants nothing, since only the enrolled key approves. Its words are fixed ("Face ID approval
  waiting"); what is asked, and by whom, is read inside the app over the pinned route, never in
  the alert. It goes live to an open app and through APNs to a closed one, expires from APNs
  after 120 seconds, and is never retracted. The hosted broker delivers it from notification
  protocol 3; an older broker is not sent one at all. While Face ID Approvals is open, the phone
  also looks for a request every two seconds, so the alert is a shortcut, not the only way in.
- **Which connection.** The opened secret comes back over this request, so the phone sends it only
  over TLS pinned to the Mac's own certificate: a private-network door, or native Threading Direct,
  whose TLS runs inside WebRTC to the Mac's loopback listener under the same pin (held for the
  tunnel's origin, which is where the phone looks it up). Never a relay. Threading Direct was
  refused outright until 2026-11-23, so a phone on the Mac's own Wi-Fi whose route was Direct could
  not approve, and the screen said nothing about why; it now says so whenever a route cannot carry
  an approval.
- **Approving.** `/api/secret-approval` takes the owner, device and pinned-route rules above and
  bypasses the REST replay cache. The phone fetches the pending request, shows it, and
  after one Face ID opens the envelope and signs the request's canonical bytes (domain
  `Threading.SecretApproval.v1`). The Mac verifies the signature against the enrolled key,
  consumes the request, and returns the opened secret to the waiting client only. The client
  checks it again itself: keyvault refuses anything but its own biometric key, and a token's
  copy is checked against the token it was sealed from.
- **Denying, forgetting, switching off** each refuse what is waiting. Forgetting the phone makes
  every envelope sealed to it useless.

Like Touch ID, this is a person's decision per use, not a sandbox: any process running as the
user may connect and ask, and the phone shows who did.

### Where the person is: local protocol 2 (2026-11-23)

keyvault's own audit log, 26 September to 23 November, with Face ID Approvals on and the phone
enrolled the whole time: all twenty key loans were approved at the Mac, nine of them more than
fifteen minutes after they were asked and three overnight; seven of fifty token requests gave up
unanswered; and every use of the thirty-two tokens that ask each time raised a Keychain dialog the
phone never heard of, while the chat read **Working**. keyvault asked the Mac unless told
`--via iphone`, and the agent asking had no way to know. Protocol 2 is what keyvault needs to
find the person where they are; keyvault's side (asking the phone on its own, `keyvault wait`,
Face ID copies of ask-every-use tokens, routing by presence with fallback) lives in keyvault.

- **`status` says where the owner is.** `protocol: 2`, `maxLifetime` (600), `maxNotice` (900)
  and `presence`: `mac` while this Mac counts as in use under **Quiet while you use this Mac** —
  the rule that defers the owner's alerts, read from `RemoteNotificationService.ownerIsUsingMac`
  — and `away` otherwise, always `away` with that setting off. keyvault asks where the person is
  first and falls back to the other side when that goes unanswered.
- **Ten minutes, several at once, and the phone only ever signs a window.** `unwrap` takes
  `lifetime` (clamped to 30–600 s, default 120). A phone build before protocol 2 refuses any
  request expiring more than two minutes out, so each copy the phone reads is a window: the
  same request with `expiresAt` at most 120 s from the read. The broker remembers the windows it
  made and accepts a signature over one that has not run out; nothing good for longer is ever
  signed, the request's own deadline included (`waiting` lists it for display). A newer phone
  takes a fresh window of the same request just before Face ID, and only if nothing but the expiry
  differs from what is on screen.
- **A request nobody waits for is withdrawn.** With `progress`, the server sends
  `{"ok":true,"state":"waiting","id":…}` once the phone has been told and repeats the state line
  every five seconds; the final line carries `secret` or `error`. A write that fails means the
  client is gone, and cancelling its task withdraws the request before anyone can approve it.
  Measured: macOS `nc -U` shuts its write side down as soon as its input ends, so the server
  reads EOF at once from a client that is very much alive — EOF says nothing, a failed write does.
  keyvault cancels this way when the person approves at the Mac instead.
- **The chat that asked.** `session` carries the asking chat's `THREADING_SESSION_TOKEN`,
  resolved through `MCPSessionRegistry`. The request then belongs to that chat: it reads as
  **Waiting for an approval** on the Mac and the phone (`SecretApprovalAttention`, read by
  `AgentRuntime.runtimeSnapshot` beside the host-approval queue), its workspace names it
  (`RemoteWorkspaceDTO.keyApproval`, an id and a kind, nothing else), and the enrolled phone opens
  Face ID Approvals over the chat focused on it. The token decides where, never whether: the
  requester the phone shows is still the kernel's account of the caller, read at accept time,
  which is why a client handing its wait to a detached process waits for the first `state` line
  before it exits.
- **Notices.** `notice` says that something only the Mac can answer is waiting — a passphrase, a
  value to paste, a Keychain dialog with no phone copy — for as long as the client keeps the
  connection (at most 900 s), with the same keepalive. Nothing is approved from the phone and
  nothing is signed. An attributed notice marks its chat waiting and raises **keyvault is waiting
  for you at your Mac** through the response-request path: deferred while the owner uses the Mac
  and delivered once they stop, so a wrong guess that they were there still reaches them, and
  withdrawn when the notice comes down. The system-dialog alert stays quiet for a chat keyvault
  has already explained.

The Mac logs each step under the `secret-approval` category of `codes.threading`: a code issued
or expired, an enrollment accepted or refused and why, each request with its client, the phone
checking, and the answer. Never a code, a key or a secret; the requester chain is hashed.

### Portable theme assets (2026-10-04)

The [phone rendering decision](decisions/phone-theme-rendering.md) adds owner-only fonts and one
reviewed, currently enabled sidebar Metal backdrop. No extension executable or enablement state
travels: the Mac retains activation ownership. Shader source is capped at 256 KiB;
its optional texture is at most 1,024 pixels. The phone owns visibility, a 24 fps / 1,290-pixel
surface budget, reaction controls and power gates. Audio is unavailable; three consecutive GPU
frames over 4 ms withdraw the surface. Terminal glow uses the shared GPU renderer and is disabled
in Low Power Mode.

Font transfers use at most four 16 MiB files. Closed byte ranges cap each response at 1 MiB,
with current authorization and theme membership checked again before delivery. A font is read
from its file one range at a time on the route's queue rather than held in memory, and is
fingerprinted once per path, size and modification date. Fonts, the shader and the surface recipe
are owner-only: a collaborator's theme projection omits their descriptors. The phone checks
size, SHA-256 and declared family before process-scoped URL registration (including collections).
Registered copies add at most 64 MiB to the 32 MiB general asset cache.

Attention and turn-finished sound renditions are PCM CAF, below 30 seconds and 1 MiB. The phone
verifies and installs digest-named files in its private Library/Sounds, then reports successful
receipts. A custom push name requires a current matching asset, owner authorization, that kind's
sound preference and per-device preview consent. Broker protocol 4 carries this optional name;
older brokers retain the ordinary default/silence behavior. Theme selection grants no consent.
The usage widget exports only the pinned Mac's resolved accent, and WidgetKit tinted/vibrant
modes keep system colors.

### The theme's welcome on the new-chat screen (2026-10-05)

The Mac's composer welcome ([themes](architecture/themes.md#2026-10-05--the-welcome-is-the-themes))
reaches the phone's new-chat screen as an optional `welcome` block on the resolved app theme
(`RemoteThemeWelcome`). It is additive in both directions: an older phone ignores the key, an
older Mac sends none, and an unreadable block decodes as absent without costing the palette.

**What crosses.** The variant in force's mark (`app` / `logo` / `mascot` / `none`) and mark size;
the greeting and caption pools as the author wrote them — `text`, `when`, `weight`, and the
greeting's `includesAppLines`; each pool's style with its ink **resolved to a hex colour** for
the projected variant, its scale and weight, a font family only when the Mac can use that family,
and a typeface hint; the two scrim opacities; and the backdrop's gradient (with drift) and
particles in the material's portable recipes. The picture travels as an ordinary theme asset in
its own slot, `welcome` (1,290 pixels, the backdrop's bounds and opacity), and a welcome's named
families join the owner-only font transfer behind the material's. Catalogue entries carry no
welcome; only the theme in force does. Lines are never rendered on the Mac for the phone: the
phone picks and renders them with the shared grammar (`ThemeWelcomeGrammar`, in
ThreadingRemoteKit) on its own clock, calendar and locale, with `{project}` the draft's project
and `{working}` / `{waiting}` from its own catalogue.

**`{user}` is the owner's alone.** The phone knows no person's name. The Mac sends its owner's
given name in `welcome.user` only on a connection that may read host usage (an owner's), and
only when some line actually names `{user}`. A guest's projection has no name, so on a guest's
phone every `{user}` line is ineligible — dropped from the pool exactly as a `{project}` line is
without a project — rather than rendered with a hole. The name is part of the cached theme on
the owner's own phone and nowhere else.

**`{fact:KEY}` stays on the Mac.** A line naming an extension's published fact travels as written,
but no fact value is projected: the phone's context states none, so every such line is ineligible
there, on owner and guest connections alike. A phone build that predates the token reads it as
unknown, which is ineligible too.

**Bounds.** Each pool holds at most 64 lines and 128 entries are examined, so lines a newer Mac
wrote in a shape this build cannot read are skipped one by one without taking the pool. A line
is 1–160 characters and at most 1 KB; the weight is 1–10; conditions keep the Mac's ranges. Both
pools share one 32 KB text budget, greeting first. Inks are at most nine bytes, families and the
name 256 bytes without control characters, the mark 16–160 points, the scale 0.5–3 and each
scrim 0–0.9; anything outside is absent. The reconnect cache counts every welcome string
against its existing 192 KB string and 256 KB archive budgets, and when a candidate would not
fit it sets aside other Macs' welcomes first and then this one's, never a palette.

**On the phone.** The screen keeps its layout and its single backdrop: the welcome's ground
replaces the material's on this screen only, through the same backdrop view, motion lease, Theme
motion switch, Reduce Motion, Low Power and Reduce Transparency gates (which drop the picture
and particles and keep the gradient). The phone has no greeting of its own, so where the Mac
would fall back to its own line the phone shows none. A clock-reading line is re-rendered on the
minute only while the screen is visible and its scene active.
