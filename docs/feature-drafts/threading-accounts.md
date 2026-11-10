# Threading accounts: people, not links

> Status: **slices 0 and 1 shipped to the service, slice 2 built on a branch (2026-11-10).**
> Decided: accepting a Linked Workroom invitation requires signing in, and an invitation goes to a
> person rather than to whoever holds a link. Extends item 6 of
> [`hosted-remote-service.md`](hosted-remote-service.md) ("account-backed invitations and
> revocation"). Section 8 says what each slice built and what is still to deploy; slice 3, the
> browser over Hosted Direct, is not started. The iPhone app carries the Sign in with Apple
> entitlement; the Mac signs in only through its owner's phone (section 4).

## 1. The problem

Every way into a Mac today is a credential held by one device, minted from a link:

- **A Linked Workroom membership is one phone.** A person on an iPhone and an iPad needs two
  invitations; a reinstall or a new phone needs a new one; a lost phone can only be revoked by
  signing the whole person out.
- **The invitation is fragile.** Single use, 24 hours, and the Mac has to be awake and reachable
  the moment it is accepted. A browser could spend an app invitation until we refused it.
- **The Mac's Keychain is the only register of who may come in.** On 2026-11-09 one refused save
  after a locked wake made every invitation fail until relaunch — the register is a single blob,
  and losing it loses everyone.
- **One person is two identities.** The app membership and the browser portal's signed-in
  browsers are separate records with separate revocation, and the portal needs a third-party
  tunnel (ngrok or a Quick Tunnel) to be reachable at all.
- **The owner is a device too.** The owner's own pairing died on a reinstall in the pilot ("bad
  token"); every new phone scans a QR code at the Mac.

- **An accountless Mac runs out of room.** An accountless Mac is a synthetic `anon_` account in the
  service, held to 8 live device credentials (`migrations/0010_anonymous_host_identities.sql`),
  and every Hosted Direct invitation and every member device takes one — a Mac with a handful of
  workroom people and their phones hits it, and the invitation fails. An account-owned Mac may hold
  64 (`0004_device_limit.sql`). The installation pilot itself is capped at 100 accountless Macs.

## 2. What exists today

- **Accounts are the Mac's alone.** The service's only accounts are hosts': `acct_<hash>` from Sign
  in with Apple (`src/crypto.ts`, `src/auth.ts`), and `anon_<hostID>` from an installation secret,
  which is what every production Mac uses (`src/anonymous-auth.ts`). An account row holds no name
  or email.
- **A device is not an account's.** There is no device table: a device is a
  `rendezvous_credentials` row whose `device_id` the Mac chose, stamped with the *host owner's*
  account (`src/enrollment.ts`, `issueDeviceCredential`, authorized by the host credential). Its
  credential reaches only that Mac's rendezvous and push registration. Push registrations are per
  host and device, and TURN budget is per host owner account.
- **The Mac holds every grant.** Owner devices and guest shares are two Keychain blobs
  (`RemoteOwnerDeviceStore`, `RemoteGuestShareStore`), loaded into `RemoteAuthorityStore` at start;
  every request resolves its bearer there and must be bound to the phone's `x-threading-device`.
  A workroom membership is a guest share with scope `.workroomPerson(person)`; it names a person,
  not rooms — room reach is computed live from `workroom_access` and publication state, which is
  why rooms already follow the person.
- **The browser portal is a second system.** Its invitations (7 days) and signed-in browsers
  (30 days, at most 20 per person) live in `mailbox.db` (`WorkroomAccess.swift`), with their own
  revocation; only Settings ▸ Workrooms ▸ **Sign Out** reaches both.
- **The Mac's old Apple path is still in the source.** `RemoteHostedAppleSignIn` and the Settings
  button exist, shown only outside the accountless mode; production never takes it.

### Gaps worth fixing before accounts, because accounts do not fix them

The first three are fixed (slice 0, 2026-11-09); the Apple route fixes wait for a deploy.

- **The phone's device id lived in UserDefaults** (`RemoteDeviceIdentity`), which a reinstall
  deletes. Every grant on the Mac is bound to it, so a reinstall killed the pairing although the
  Keychain survived — the pilot's "bad token". It is now kept in the Keychain beside the records
  that depend on it, for owners and members alike (`REMOTE_ACCESS.md`). Fixed.
- **Removing a workroom person was unwired.** Settings ▸ Workrooms now has **Remove…**, which ends
  the person, their app memberships and their browsers, and the bridge refuses a removed person
  whatever a phone still holds (`WorkroomPersonRevocation`, `linked-workrooms.md`). Fixed.
- **Sign Out left a pending browser invitation alive.** Fixed: it revokes the unused web link too.
- **The control plane's Apple routes had two faults,** fixed with tests in the change that added
  this draft and waiting for a deploy: a malformed identity token answered 500 instead of 401, and
  Apple's account notifications — whose `events` claim is a JSON string — were refused, so
  consent-revoked and account-deleted never took effect. There is still no happy-path test of
  `/v1/auth/apple` (no JWKS fixture).

## 3. Product contract

- **Invite a person, not a link.** The owner invites someone by name in Threading. Accepting
  requires signing in; from then on access belongs to that account, on every device it signs in
  on, until the owner removes the person.
- **Rooms follow the person.** Opening a new room to someone already added needs no invitation:
  the room's opening approval names them, and its questions arrive in the inbox they already have,
  with notifications.
- **Removing a person removes every device at once,** and a lost phone is removed on its own.
- **The owner signs in once per device.** A new or reinstalled iPhone reaches the owner's Macs
  after signing in, without scanning a code at each Mac.
- **The Mac stays the authority.** The service learns which account may reach which Mac, and in
  which role; it never holds questions, answers, chats or files, and it cannot grant more than
  the Mac granted. Losing the service stops new devices, not the Mac's local use.
- **Local stays accountless.** Local network and Tailscale pairing keep working without an account,
  as `REMOTE_ACCESS.md` promises: payment and accounts buy operated infrastructure, not a lock on
  local pairing.

## 4. Identity

Sign in with Apple, because every participant so far is on an iPhone and it is one Face ID tap.

- **iPhone:** native `ASAuthorizationAppleIDProvider` under the `com.apple.developer.applesignin`
  entitlement on `codes.threading.mobile`, which App Store and TestFlight builds can carry.
- **Mac:** cannot carry the entitlement — a Developer ID profile never includes it
  (`docs/architecture/releasing.md`, "Sign in with Apple cannot be shipped by Developer ID"). The
  Mac signs in through the web flow instead: `ASWebAuthenticationSession` opens a page on
  `remote.threading.codes` that runs Sign in with Apple JS under a Services ID, and the service
  hands the Mac a one-time code on a `threading://` callback. The control plane's development
  sign-in is the shape to reuse (`src/development-auth.ts`): the Mac starts a five-minute
  transaction with a PKCE challenge, a browser authorizes it, and the Mac redeems it with its
  verifier and poll token. Development authorizes through Cloudflare Access; production would
  authorize through Sign in with Apple JS.
- **Browser:** the same web flow, for a person answering without the app (slice 3).
- **Later:** an email sign-in for people without an Apple account (Android, Windows). It needs
  outbound email and abuse limits, so it waits for demand.

Apple's private relay may hide a person's email, so **an account is never found by email.**
Invitations are claimed, not matched (section 5).

## 5. Inviting and claiming

An invitation is addressed to a person record on the Mac, and accepted by whoever signs in with
it first:

1. The owner chooses **Invite…** beside a person. The Mac registers a pending invitation with the
   service — host, person, expiry, no content — and gets a claim code.
2. The code reaches the person as today: a QR code in the room, or a link sent in Messages. It
   opens the app (or, in slice 3, the web page), which asks them to sign in.
3. Signing in claims it: the service binds the person's account to that host's person, marks the
   invitation spent, and tells the Mac, which records the binding against the person.
4. From then on any device signed into that account asks the service for a device credential for
   that Mac; the service issues one only for a binding the Mac holds, and the Mac checks the
   binding again on every connection.

The code is delivery, not access: it works once, only with a sign-in, and after it is claimed
the person's access is their account's. An unclaimed invitation can be withdrawn or re-sent; a
claimed one never needs to be.

**A person already known to this owner** — claimed on one of the owner's Macs — is added to
another of the owner's Macs or rooms without a code: the binding is the owner's account's.

## 6. What each side holds

The service already models a Mac owned by an account: `hosts.account_id` and every
`rendezvous_credentials` row name the owning account (`migrations/0001_initial.sql`); accountless
enrollment gave each Mac its own synthetic account rather than removing the column. Linking a Mac
to its owner is therefore moving it from its `anon_` account to the owner's, not a new model.

- **Service:** accounts (exists), Mac ↔ owner account links, invitations (host, person handle,
  expiry, claimed-by), bindings (host, account, role: owner or workroom person, Mac's person id),
  devices per account, push registrations per device. A per-host pairwise account identifier so
  two owners' Macs cannot correlate the same person. Concretely:
  - **Linking a Mac to its owner moves it off its `anon_` account.** The service deliberately keeps
    revoked host rows so a host id never moves between accounts; a link is a new, explicit route
    that needs both proofs — the installation secret and the owner's session — and moves an
    `anon_` host to a real account once, never between real accounts. It also lifts the Mac from
    8 device credentials to 64.
  - **A credential needs a holder.** `rendezvous_credentials` gains the account a device credential
    was issued *to* (today it records only the host's owner). A signed-in device asks the service
    for a credential for a host where its account holds a binding; the Mac's host credential no
    longer has to mint each one, and the device id stops being something a reinstall can lose.
  - **TURN and sessions stay the host owner's.** A member's relayed traffic is the owner's cost and
    counts against the owner's budget, as a member's device credential does today; the per-host
    session cap (8) is unchanged.
- **Mac:** the person record (`WorkroomPerson`, in `mailbox.db`) gains the pairwise account id
  of its binding, and the app authorization for a signed-in member resolves through it rather than
  through a guest-share record; owner devices and guest shares stay as they are for local and
  Tailscale pairing. The Keychain blob stops being the only register of who may come in.
- **Phone:** its account session (refresh token in the Keychain), and per Mac only what it holds
  today. A reinstall restores by signing in.

## 7. Revocation and deletion

- **Remove a person** on the Mac: the Mac withdraws the binding; the service deletes it and every
  device credential issued under it; the Mac refuses any session still open.
- **Remove a device:** the person or the owner signs out one device; its credential goes.
- **Delete an account** (required in-app on iOS, Apple TN3194): the service deletes bindings and
  devices and tells each Mac, which clears the account id from its person records. Apple's
  consent-revoked server notification takes the same path (the route exists).

## 8. Slices

0. **The gaps in section 2, before any account.** The device id in the Keychain, removing a person
   wired through to their app memberships and browsers, Sign Out revoking a pending browser
   invitation, and the Apple route fixes deployed. Each stands alone and each was felt in the pilot.
1. **Owner account.** iPhone and Mac sign in; the Mac links to its owner's account; a signed-in
   iPhone reaches its owner's Macs without a code. Fixes the reinstall and new-phone cases first,
   for the person who feels them most. *Service side of the link built (2026-11-10, not yet
   deployed): `POST`/`DELETE /v1/hosts/{hostID}/owner`, `GET /v1/hosts`, and the credential
   holder column (`Service/ThreadingControlPlane/README.md`, "Linking a Mac to its owner's
   account"). Deployed the same day, then owner claims: a signed-in device's one-use claim that the
   Mac redeems with its host credential, which is the "assertion" the Mac checks; and the Mac's
   side, which pairs a device that presents a redeemed claim as an owner device
   (`REMOTE_ACCESS.md`). Then (2026-11-10) linking from the phone instead of the Mac: the Mac's
   host credential issues a one-use link code to its owner device, and iPhone Sign in with Apple
   (Settings → Account) links it with that code, so the Mac never signs in. A new phone adds
   the account's Macs with a claim, pinned to a fingerprint another phone of the same person
   verified and shared through iCloud Keychain (`REMOTE_ACCESS.md`) — decided over a
   service-held pin so the service can never vouch for a Mac.*
2. **Account-backed workroom invitations.** Invite, claim with sign-in, rooms follow the person,
   remove person and device. Existing device memberships keep working until re-invited; new
   invitations require sign-in. *Built 2026-11-10 on `feature/workroom-accounts`, not yet deployed
   or in TestFlight. Service: `src/workroom-members.ts` and migration 0016 (invitations, bindings,
   member claims; member-held device credentials that can never displace another holder's;
   withdrawal; account deletion reaching held credentials on other owners' Macs). Mac: **Invite to
   App…** registers the invitation when the hosted service is ready (the private door keeps the
   single-device invitation), the `workroomAccount` record in `mailbox.db` holds whom the Mac
   invited and the one account it admits per person, `redeemMemberClaim` admits each device of that
   account into the person's `account-<person>` guest share, and Sign Out and Remove withdraw the
   binding at the service too, with a member-list comparison settling what either side missed
   (`REMOTE_ACCESS.md`, `linked-workrooms.md`). iPhone: a version 3 invitation link asks the person
   to sign in, claims, and pairs with a member claim; account-backed records renew their credential
   through the account, end with sign-out, and share the Mac's verified pin through iCloud Keychain
   so another device of the account can add the Mac from Settings → Account.*
3. **Browser over Hosted Direct.** The web flow signs a person in on `remote.threading.codes`, and
   the browser reaches the Mac over the same WebRTC data channel the apps use. Retires the ngrok
   and Quick Tunnel portal path (`docs/decisions/workroom-participant-tunnel.md` names this as
   its reopening condition).

## 9. Gates before building

- ~~Enable Sign in with Apple on `codes.threading.mobile`'s App ID and provisioning, and finish the
  unchecked Sign in with Apple items in `docs/operations/cloudflare-release-setup.md`: the
  server-to-server notification URL registered with Apple, and one real sign-in accepted by Apple
  (`/ready` only proves the keys can sign).~~ Done 2026-11-10: the notification URL is registered,
  and after replacing the service's Apple key with Threading's own a real iPhone sign-in succeeded
  and the owner linked their Mac from the phone. Untested so far: **Add** on a second device of the
  same Apple Account.
- Create the Services ID and its return URL for the web flow.
- ~~Decide the pairwise identifier scheme and the service's retention for spent invitations.~~
  Decided 2026-11-10: **per host.** A Mac sees an account as `wm_` + base64url of an HMAC-SHA256,
  keyed by a label-derived key of the session signing secret, over the host id and the account id.
  It is stable for that Mac and different on every other, so even one owner's two Macs cannot match
  a person up; adding a person already known on another of the owner's Macs without a code
  (section 5) therefore waits for the service to do that matching itself. **Retention:** a claimed
  or expired invitation is kept until its own seven-day expiry, so a second tap is answered ("already
  yours", or claimed by someone else), then deleted by the next issue for that Mac and by the daily
  cleanup; a member claim lives two minutes.

## 10. Tests and risks

- Claim races (two devices, one code), replay of a spent code, a binding the Mac withdrew while a
  device credential was in flight, account deletion while a Mac is offline (it learns on next
  connection), Apple consent revoked, a Mac that never comes back (service-side expiry).
- Scaling: invitations and bindings bounded per host and per account, devices per account
  (`WorkroomLimits.devicesPerPerson` is 20 today), every list paginated.
- Risk: the service becomes a single point for new devices. Keep existing local and Tailscale
  pairing as the fallback, and make the binding check the Mac's, so a service outage cannot
  widen access.
