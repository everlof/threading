# Threading control plane

Cloudflare Worker + one hibernating Durable Object per Mac. The service authenticates accounts
and scoped host/device credentials, introduces iOS to the correct Mac, provisions short-lived
TURN configuration, brokers bounded APNs alerts, and then leaves ordinary terminal traffic on
the encrypted WebRTC path. APNs tokens are encrypted at rest under device-bound opaque
registrations; notification content is never retained.

It does not accept terminal output, transcripts, prompts, attachments, file paths, provider
credentials, or permission evidence. Rendezvous messages are capped at 384 KiB; one Mac has one
control socket, at most eight pending/device sessions, and at most 64 ICE candidates per peer.
Worker-native rate-limit bindings protect authentication and API entry points before database or
Durable Object work; database-side guards keep product quotas intact under concurrent requests.
The one anonymous exception is `POST /v1/reports`: it accepts only the 64-KiB, typed, share-safe
issue-report contract and writes normalized JSON into a private R2 bucket. The Worker exposes no
unauthenticated read, list, update, or delete route for those objects. Developer-only list and
exact-read routes require a separate Worker secret that is never shipped in an app. A D1 row
containing only the UTC day and an accepted count caps distributed intake at 2,000 new objects per
day. Exact retries do not consume another slot, including concurrent retries whose conditional R2
write loses the race; a failed R2 write synchronously returns its D1 reservation.

## Licensing

Unlike the rest of the repository, this directory is **not** GPLv3. It is under the
[Functional Source License](https://fsl.software) (FSL-1.1-ALv2 — see [`LICENSE`](LICENSE)):
read it, modify it, and run it for your own use, including the local `npm run dev` path below
and a self-hosted instance for your own Macs. What it does not permit is offering it as a
service that competes with the hosted one. Each version converts to Apache-2.0 two years after
it is made available.

It is source-available rather than closed because the guarantee above — no terminal output,
transcripts, prompts, attachments, paths, or provider credentials — is only credible if it can
be audited.

## Local verification

From the repository root, `./dev` is the normal one-command path: it starts this service, builds
and opens the locally configured Mac app, and launches the iOS Simulator app. Use the service-only
commands below when working on the Worker in isolation.

```sh
npm ci
npm run check
npm test
npm run test:load
npm run dev
```

`npm run dev` creates a gitignored random local secret file on first use, applies migrations to a
persistent local D1, and binds local R2 and Durable Objects at `127.0.0.1:8787`. It contacts no
Apple or Cloudflare service. Launch a Debug Mac app with
`THREADING_CONTROL_PLANE_URL=http://127.0.0.1:8787` and
`THREADING_CONTROL_PLANE_LOCAL_AUTH=1`; `THREADING_REPORT_INTAKE_URL` can also point its private
report outbox at the local `/v1/reports` route in Debug builds. It signs into the loopback profile
without an Apple sheet. The iOS Simulator can pair through that Mac. A physical phone requires an
HTTPS staging service.

The checked-in `wrangler.jsonc` is a non-deployable production template. Terraform/OpenTofu in
[`infra/`](infra/) creates D1, private R2 plus expiry, report Queues/event notification, the zone
rate limit, and optional billing alerts. `npm run deploy` reads the real D1 ID from infrastructure
state, renders a mode-0600 temporary config, runs all gates, applies D1 migrations, deploys,
verifies `/ready`, and removes the rendered file. Install these encrypted secrets through the
team secret manager/CI:

```sh
npx wrangler secret put SESSION_SIGNING_SECRET
npx wrangler secret put APPLE_TEAM_ID
npx wrangler secret put APPLE_KEY_ID
npx wrangler secret put APPLE_PRIVATE_KEY
npx wrangler secret put APPLE_TOKEN_ENCRYPTION_SECRET
npx wrangler secret put APNS_TEAM_ID
npx wrangler secret put APNS_KEY_ID
npx wrangler secret put APNS_PRIVATE_KEY
npx wrangler secret put PUSH_TOKEN_ENCRYPTION_SECRET
npx wrangler secret put TURN_KEY_ID
npx wrangler secret put TURN_KEY_API_TOKEN
npx wrangler secret put REPORT_PICKUP_TOKEN
npx wrangler secret put REPORT_ALERT_WEBHOOK_URL
npx wrangler secret put REPORT_ALERT_WEBHOOK_TOKEN
```

`SESSION_SIGNING_SECRET`, `APPLE_TOKEN_ENCRYPTION_SECRET`, and
`PUSH_TOKEN_ENCRYPTION_SECRET` must be independent random values of at least 32 bytes.
`APPLE_PRIVATE_KEY` is the Sign in with Apple `.p8` key; its matching team and key IDs are
separate secrets. The service exchanges Apple's single-use authorization code and stores only the
resulting refresh token, encrypted with AES-GCM, so in-app account deletion can revoke Apple
authorization before cascading the D1 account rows.

App refresh credentials rotate transactionally and are idempotent for an exact retry, so a lost
response cannot strand a signed-in client or mint parallel descendants. Revoking a device, host
or Apple grant disconnects its rendezvous sockets immediately. The Mac renews its host credential
before expiry and refreshes its app session on a low-frequency unattended schedule.

A bounded scheduler claims at most 250 due Apple grants every 15 minutes and validates each grant
at most once per 24 hours, four requests at a time. A permanent `invalid_grant` disables local app
sessions and hosted rendezvous credentials without deleting retained host records; a fresh
interactive Sign in with Apple authorization re-enables the account. Transient Apple or network
failures are retried only after the daily interval so the service does not violate Apple's
validation throttle guidance.

Create a Cloudflare Realtime TURN key;
the long-lived key and API token stay in Worker secrets. Clients receive only generated TURN
credentials whose routes and signaling byte bounds the Worker has validated. If TURN credential
provisioning is temporarily unavailable or malformed, rendezvous continues with Cloudflare STUN
so direct paths remain available.

## Invited pilot admission and TURN budget

Migration `0011_pilot_admission_and_turn_budget.sql` precedes the Worker update. The new Worker
requires a one-use invitation for a new accountless Mac, while existing installations renew with
their stored installation secret. The Settings prompt is reached after `invitationRequired` or
`invitationInvalid`. Old clients cannot enroll new Macs until updated. The expand-compatible
migration alone does not restrict the old Worker; do not roll back the Worker to open enrollment
while relying on this admission boundary.

Create an invitation **outside the checkout**. The command creates a new mode-0700 directory,
with a mode-0600 bearer file and separate digest-only SQL. It never prints the code and refuses
to overwrite existing files. Default expiry is 72 hours, maximum seven days.

```sh
node scripts/pilot-invitation.mjs --output /private/tmp/threading-pilot-tester --hours 72
# Use the rendered Wrangler config for the intended environment and its DB binding:
npx wrangler d1 execute DB --remote --config /private/tmp/target-wrangler.json \
  --file /private/tmp/threading-pilot-tester/insert.sql
```

Only after D1 accepts the insert, share `invitation.txt` privately with that tester and remove
the local bearer file. For local-only testing replace `--remote` with `--local` and use the local
development config. The grant can be revoked before use by setting `revoked_at = unixepoch()`
for its digest. Revoking a claimed invitation does not revoke an already enrolled installation;
use the existing account/device revocation paths for that. Losing an enrollment response is
recoverable with the installation secret saved before the request. Admission and installation
capacity checks are atomic; a full pilot rolls back the invitation claim too.

TURN issuance is capped at 240/hour and 2,000/UTC day per authenticated installation principal,
and 20,000/UTC day globally. One D1 transaction reserves all counters, including across hosts'
Durable Objects. Refused or unavailable reservations return STUN only. The counters bound
credential issuance, **not bytes on an existing allocation**. Eight concurrent rendezvous sessions
and eight live native host tunnels are separate limits. Keep the existing 100-installation cap.

The provider receives a SHA-256 installation identifier in `customIdentifier`. Query one UTC
day with an **Account Analytics read** token in `CLOUDFLARE_ANALYTICS_API_TOKEN`, the operated
`CLOUDFLARE_ACCOUNT_ID` and `TURN_KEY_ID` in the environment. Supply the contracted USD/decimal-GB
price and the operator's daily budget explicitly; neither is embedded in app code:

```sh
node scripts/turn-usage.mjs --date 2026-10-11 --price-per-gb 0.05 --budget-gb 10
```

The numbers above are an example, not a configured billing agreement. The command reports ingress,
egress, estimated cost and the top 100 installation digests. An independent full-key aggregate
drives the cost and budget, so the top-100 limit cannot undercount. Exit 2 means budget exceeded;
exit 1 means the measurement failed and must not be read as zero usage. This is a manual/CI
monitoring command; this change does not install a scheduled alert or a provider byte cutoff.
Analytics are provider-reported estimates, not a bill. See [Cloudflare's analytics contract](https://developers.cloudflare.com/realtime/turn/analytics/).

Credentials keep the 24-hour lifetime: [Cloudflare advises matching the longest expected session](https://developers.cloudflare.com/realtime/turn/generate-credentials/).
Reducing that requires verified credential refresh and ICE restart on long sessions. Before
expanding the pilot, run the physical network/forced-relay matrix in the peer package README,
measure actual relay use, verify this query with the operated analytics token and set the daily
monitoring schedule/budget. New backend code and migration are staged until joint device testing.

Create a separate APNs token key for `codes.threading.mobile`; its `.p8` exists only as a Worker
secret. A paired phone registers its token through `POST /v1/push/registrations` with its scoped
device credential. The encrypted record is bound to account, host, device and APNs environment;
`POST /v1/push` accepts only its opaque id under the matching Mac host credential. It validates
the host/event match, destination vocabulary, text/age bounds, and final 4-KiB APNs envelope
before contacting Apple's fixed endpoint. Logs contain only pseudonymous metadata.

Physical-device Debug testing uses the isolated module and deploy flow in
[`infra/development/`](infra/development/). It creates a separate D1 database and exact-path
Cloudflare Access application, then `npm run deploy:development` renders and verifies the
dedicated `dev.remote.threading.codes` Worker. It does not reuse production sessions or D1 data.

Before deployment, keep `APPLE_CLIENT_IDS` aligned with the shipping `codes.threading` macOS and
`codes.threading.mobile` iOS bundle IDs, attach the custom service domain, verify the checked-in
rate-limit namespace IDs are unused in the production Cloudflare account, register Apple's
server-to-server notification endpoint, and set log retention. Do not deploy with the example D1
ID or `.dev.vars` values.

## Linking a Mac to its owner's account

Migration `0013_owner_links.sql` adds two expand-compatible columns. An accountless Mac (its
installation secret is the synthetic `anon_<hostID>` account) can be linked to its owner's account
with `POST /v1/hosts/{hostID}/owner`, bearing the owner's session and carrying the Mac's
`installationSecret` in the body; neither proof alone moves a Mac. One transaction moves the host
row, its rendezvous credentials and its push registrations to the owner, within the owner's host
limits (16 active, 64 stored), and every connection is dropped so it reconnects under the new
stamp. The Mac's device limit becomes the account's 64 instead of 8, and TURN counts against the
owner's budget.

The installation secret keeps working after the link: the Mac still signs in with it, re-enrolls
and rotates its own host credential, which is then stamped with the owner's account
(`hostAuthority` in `src/enrollment.ts`). A Mac linked to one account is never moved to another
(`409 hostLinked`); `DELETE /v1/hosts/{hostID}/owner`, from the owner or from the Mac's own
session, moves it back. Unlinking revokes the credentials the owner's signed-in devices hold
(`holder_account_id`) and their push registrations, and keeps the ones the Mac minted itself and
the ones its workroom members hold (below).
Deleting the owner's account deletes the host with it and leaves the Mac accountless, able to
enroll again. An owner who revokes a linked Mac (`DELETE /v1/hosts/{hostID}`, for a lost one) keeps
it out: its installation secret can no longer re-enroll it into the account (`403 hostRevoked`),
only unlink it and carry on accountless. `GET /v1/hosts` lists the hosts a session may act on; a
signed-in iPhone reads it to find its owner's Macs, and a Mac's own session sees whether it is
linked.

A phone can do the linking, so the Mac never signs in with Apple (a Developer ID app cannot carry
that entitlement). The Mac's host credential asks `POST /v1/hosts/{hostID}/link-codes` for a
`th_link_…` code (`0015_host_link_codes.sql`): five minutes, one use, at most four outstanding,
and only while the Mac is accountless. It hands the code to its owner's phone over their owner
connection, and the phone links with `{"linkCode": …}` in place of the installation secret, which
never leaves the Mac. The code is checked and spent inside the same transaction as the move, so a
move refused by the owner's host limit leaves it usable.

### Owner claims

A device signed into the owner's account reaches a linked Mac without a pairing code through a
claim (`0014_owner_claims.sql`). It asks `POST /v1/hosts/{hostID}/owner-claims` with its session
and its `deviceID`, and gets a `th_claim_…` that lasts two minutes, works once, and names that Mac
and that device. It hands the claim to the Mac, and the Mac redeems it with its own host credential
at `POST /v1/hosts/{hostID}/owner-claims/redeem`, which answers which account signed in. The
service only says who signed in; the Mac decides whether that makes the device an owner device.
A claim is good only while its account still owns the Mac, so unlinking or deleting the account
ends every outstanding claim, and at most 16 are outstanding per Mac. Every refusal of a redeem is
the same `404 claimInvalid`, so a Mac learns nothing about claims that are not its own.

### Member invitations (Linked Workroom accounts)

A Linked Workroom invites a person, not a phone (`0016_workroom_members.sql`,
`src/workroom-members.ts`). The Mac's host credential registers an invitation for one of its
workroom people with `POST /v1/hosts/{hostID}/member-invitations` and `{"personID": …}` — the
Mac's own lowercase UUID for the person, nothing about who they are — and gets a `th_invite_…`
code that lasts seven days. A new invitation replaces the person's unclaimed one; a person someone
already claimed is refused (`409 memberBound`) until the Mac withdraws them. The code is delivery,
not access: the person signs in and claims it at `POST /v1/hosts/{hostID}/member-invitations/claim`
with their session and `{"invitation": …}`, which binds their account to that person on that Mac
and answers the Mac's name. Spending the code and making the binding are one transaction, so of
two accounts claiming one code at once exactly one is bound and the other gets
`409 invitationClaimed`; the same account tapping again gets the same membership. An unknown,
expired or withdrawn code and another Mac's are the same `404 invitationInvalid`. The Mac's owner
cannot claim on their own Mac (`409 ownerAccount`), an account is at most one person on a Mac
(`409 accountBound`), and a Mac's installation session is not a person (`403 accountRequired`).

From then on any device signed into that account reaches the Mac as an owner's device does, and
`GET /v1/memberships` lists the Macs the account is a person on. The device asks
`POST /v1/hosts/{hostID}/devices` for a credential of its own, held by the member and stamped with
the Mac's owner like every device credential, so its relayed traffic is the owner's TURN budget.
Unlike the Mac's own issuance it never displaces a live credential another account holds, or one
the Mac minted (`409 deviceTaken`), and an account holds at most four on a Mac
(`429 memberDeviceLimit`) inside the Mac's own 8 or 64; it can sign out a device it holds with
`DELETE /v1/hosts/{hostID}/devices/{deviceID}`. It then asks
`POST /v1/hosts/{hostID}/member-claims` for a `th_member_…` claim — two minutes, one use, naming
that Mac and that device — and the Mac redeems it with its host credential at
`POST /v1/hosts/{hostID}/member-claims/redeem`, which answers the person and `member`. A claim is
good only while the binding stands, and every refused redeem is the same `404 claimInvalid`.

The Mac never receives an account id. `member` is `wm_` and the unpadded base64url HMAC-SHA256 of
the host id and the account id, under a key derived from `SESSION_SIGNING_SECRET` with its own
label, so no new secret is needed. It is stable for that Mac and account and different on every
other Mac, so two owners' Macs cannot match up a person; it is stored with the binding, so rotating
the secret changes only bindings made afterwards. Nothing reaches the Mac unasked: it learns of
claims by redeeming them and of everything else from `GET /v1/hosts/{hostID}/members`, its bound
people and unclaimed invitations, both with its host credential. It removes a person with
`DELETE /v1/hosts/{hostID}/members/{personID}`, which in one transaction deletes the binding, the
person's invitations and the account's unused claims and revokes every credential that account
holds on the Mac, with its push registration, then closes those devices' sockets. It is idempotent,
and withdraws an invitation nobody claimed the same way. Deleting a member's account, in the app
or through Apple's notifications, deletes its bindings and credentials and revokes those devices'
push registrations; unlinking a Mac from its owner keeps its members'.

Each Mac holds at most 32 unclaimed invitations (`429 invitationLimit`), 64 bound people
(`429 memberLimit`) and 16 outstanding member claims (`429 claimLimit`), and an account is a person
on at most 64 Macs (`429 membershipLimit`), each enforced by a D1 trigger under concurrent
requests. Only digests of codes and claims are stored. A claimed or expired invitation stays until
its own expiry so a repeated tap can be answered, then the Mac's next invitation or the daily
cleanup deletes it; the cleanup also deletes spent and expired claims. The migration only adds
tables, so it is expand-compatible: apply it before the Worker that uses it, as `npm run deploy`
does, and the previous Worker keeps running against it.

## Production deployment checklist

The full Cloudflare/iOS runbook is
[`docs/operations/cloudflare-release-setup.md`](../../docs/operations/cloudflare-release-setup.md).
The issue-report-specific checklist is
[`docs/operations/issue-reporting-setup.md`](../../docs/operations/issue-reporting-setup.md). The
steps below remain the complete control-plane deployment sequence.

1. Configure a protected Terraform/OpenTofu backend, a least-privilege Cloudflare token, and the
   account/zone inputs, then provision the durable resources:

   ```sh
   cp infra/terraform.tfvars.example infra/terraform.tfvars
   npm run infra:plan
   npm run infra:apply
   ```

   Leave the R2 bucket private: no `r2.dev`, custom domain, public CORS, or app credentials. The
   30-day lifecycle is a deletion policy, not a cost option. Never commit tokens, state, plans,
   tfvars, or secrets.

2. Create a Cloudflare Realtime TURN key and record its key ID and API token. TURN is the relay
   fallback for failed direct ICE paths; it is not an always-on tunnel.
3. Create the Sign in with Apple key and a separate APNs token key; configure the macOS and iOS
   App IDs. Register
   `https://remote.threading.codes/v1/auth/apple/events` as Apple's server-to-server notification
   endpoint. The `.p8` private key is a Worker secret, never an app resource.
4. Install every Worker secret listed above, then run the guarded deployment:

   ```sh
   npm run deploy
   ```

   This validates the configuration and code before changing D1, then applies the ordered
   migrations, deploys, and retries the public readiness check for bounded propagation time.
   Production migrations must remain expand-compatible with the currently deployed Worker in
   case Worker deployment fails after D1 accepts a migration.

5. Ensure the `remote.threading.codes` zone or delegated subdomain is active in the same
   Cloudflare account. The checked-in Worker route attaches it as a custom domain during deploy;
   pointing an external CNAME at an arbitrary Worker hostname is not a substitute for that TLS
   binding.
6. Verify the Worker-native authentication (30/minute), per-credential API (120/minute), broad
   per-source (600/minute), report-source (6/minute), and report-global (60/minute) rate-limit
   bindings in production. They are per-location abuse protection rather than accurate billing
   quotas; the Terraform host/path/source rule is the additional pre-Worker abuse backstop. The
   Worker performs method and streaming 64-KiB enforcement because those WAF fields are not
   available on every Cloudflare plan. The D1 admission ceiling is the globally consistent storage
   budget; alert well before it reaches 2,000 so an attack cannot silently deny legitimate
   reports for the rest of the UTC day. Do not rate-limit established WebSocket messages as
   independent HTTP requests. Retain only the metadata-only structured logs emitted by the
   Worker, with a documented short retention.
7. Verify `GET /health`, `GET /ready`, Sign in with Apple, first-install QR pairing, direct ICE,
   forced TURN, APNs sandbox and production delivery while iOS is suspended, device revoke, host
   sign-out, scheduled Apple refresh validation, backlog-draining expiry cleanup, Apple consent
   revocation and retryable account deletion from a signed release candidate. Run the
   credentialed relay-only package probe documented in
   `Packages/ThreadingPeerTransport/README.md` separately for the provisioner's TURN-over-UDP,
   TURN-over-TCP and TURN-over-TLS URLs; the probe fails if WebRTC
   silently uses a direct candidate. Confirm D1 contains no transcript, terminal, path or
   provider-secret fields.

Deployment is intentionally impossible until steps 1–4 provision the durable resources and
install the production secrets. The guarded deploy reads D1's ID from the reviewed infrastructure
state and renders a temporary Wrangler configuration; the checked-in placeholder is never edited.
A Worker preview or `workers.dev` hostname is useful for staging, but distributed app builds are
configured for `https://remote.threading.codes`.

`/health` is a cheap liveness response. Both responses publish the rendezvous and notification
protocol versions; the guarded deployment verifies those versions and the authenticated push and
retraction route boundaries so an older Worker cannot pass as compatible. `/ready` additionally
proves that the independent signing and Apple-token secrets are usable, the Apple private key can
sign both shipping client IDs, TURN configuration is present, a local APNs provider JWT can be
signed for the shipping iOS topic, D1 answers a query, and the private report bucket binding
answers a metadata-only probe. It returns only a generic 503 when unavailable; the D1 probe
selects the newest required columns so a missing migration also blocks readiness.
Configuration details remain in metadata-only Worker logs.

`npm run test:load` is the repeatable local capacity regression: 100 authenticated host sockets
across separate Durable Objects, explicitly evicted and probed through WebSocket auto-response.
Cloudflare's local Vitest runtime currently overflows inside its own Durable Object test helper
before reaching 1,000 objects. Run the unchanged 10,000-host and slow/hostile-client gate against
the provisioned staging account rather than treating the smaller emulator pass as equivalent.

## Retrieving a report

The receipt reference is derived from the UUID; it is not a public object address. A developer
with the protected pickup credential can list metadata or fetch the corresponding object:

```sh
curl --fail-with-body --silent --show-error \
  -H "Authorization: Bearer $REPORT_PICKUP_TOKEN" \
  'https://remote.threading.codes/v1/developer/reports?limit=50'

curl --fail-with-body --silent --show-error \
  -H "Authorization: Bearer $REPORT_PICKUP_TOKEN" \
  'https://remote.threading.codes/v1/developer/reports/<lowercase-report-uuid>'
```

Load `REPORT_PICKUP_TOKEN` from the team secret manager without placing it in shell history; the
environment variable above is illustrative. Direct Wrangler R2 access remains the break-glass
fallback, not the ordinary inbox workflow. Terraform sends R2 `PutObject` events to a bounded
Queue consumer. It re-reads trusted object metadata and calls the owned triage webhook with only
reference, category (`report`, `crash`, or `diagnostics`), trigger, platform source, receipt time
and size. Failed alerts retry five times, then remain in the 14-day dead-letter Queue.

Treat the description and optional screenshot as untrusted customer data. Do not paste either
into a public issue or interpolate it into an agent instruction. The diagnostic object is the
content-free event/field vocabulary shared with the apps; raw unified logs, `.ips` payloads,
terminal output, prompts, paths, credentials, and notification text are not accepted by the
intake schema.

## Investigating an HTTP failure alert

The counter is service-wide: a push alert can concern another installation, a device registration,
or a retraction. Migration `0012_service_failure_diagnostics.sql` retains seven days of evidence
after successful alert delivery. New alerts include an `sf-<window-ms>-<route>-<status>` reference
and one operation/code/reason/field example. Retrieve the bounded record using the same protected
`REPORT_PICKUP_TOKEN` used for report pickup:

```sh
node scripts/inspect-service-failure.mjs sf-1793214420000-push-400
# Optional: compare a known host ID locally; the ID is not sent to the service.
node scripts/inspect-service-failure.mjs sf-1793214420000-push-400 --host-id '<local-host-id>'
```

The underlying route is `GET /v1/developer/service-failures/<reference>`. It returns exact count,
first/last timestamps, expiry, at most eight examples and `omittedCount`. Each example includes
a server-generated request ID (also returned as `X-Threading-Request-ID` to the failing client),
operation, server error code, typed validation reason/field and available authenticated principal
pseudonyms. `matchesHost` is true/false/null when the CLI compares a host; null means the request
failed before authenticated attribution. Raw identities, bodies, keys, tokens and error messages
are never retained. This lookup does not need Cloudflare's Observability permission or log sampling.
An old or expired reference returns 404; old aggregate counts cannot recover missing evidence.

Deploy the backwards-compatible alert receiver **first**, then run the guarded control-plane
deployment, which applies migration 0012. `/ready` probes the new table. A pre-migration outbox
row continues to send its old summary without claiming a diagnostic exists.

## Guest invitation links

`GET /join` offers **Continue in browser** and **Open in Threading**. Invitations are carried
only in URL fragments; neither page requests nor referrers contain the Mac capability.
`GET /.well-known/apple-app-site-association` associates `/join` with
`SMQ3E8Y57T.codes.threading.mobile`. Refresh the iPhone provisioning profile for Associated
Domains and verify an actual tap separately from browser fallback.

The public client reuses `Sources/Threading/Resources/RemoteClient` with a browser WebRTC adapter
in `web/`. `npm run build:invitations` copies the shipping assets and bundles the adapter into
ignored `.wrangler/invitation-assets`. It does not fork the chat UI. HTTP and live WebSocket
traffic cross the native binary tunnel to the Mac, never an application proxy in this service.

The Mac issues `invite-<share ID>` service credentials for unused invitations and
`guest-<share ID>` credentials for accepted guest reconnects. The Mac's separate guest capability
and physical device binding remain the authority for chat requests. No guest account or service
schema migration is required. Browser storage namespaces are per invitation rather than per
shared public origin; provisioning saves the acceptance receipt before switching transport.

`/join/rendezvous` verifies the browser Origin, receives only the service credential in a bounded
WebSocket subprotocol, then forwards the signaling handshake to the same service origin's fixed
`/v1/rendezvous/device` endpoint with Authorization. It cannot select another upstream, proxy
remote HTTP, or carry live chat bytes. The response selects `threading.rendezvous.v1`, without
echoing the credential. Existing authentication and signaling limits apply unchanged.

The separate `threading-invitations` Worker is deployed with `npm run deploy:invitations`.
Routes cover `/join`, `/join/*`, and the association file on both domains. Only allowlisted
client assets, `/join/chat`, and `/join/rendezvous` are served under the wildcard. It has no
service secrets or database; API readiness and `/v1` remain on the existing service Workers.
The core API also uses the shared landing-page response for local development.

Run `npm test` for the service and browser protocol tests. For a real browser/native proof:

```sh
npm run build:invitations
node scripts/browser-native-proof.mjs
# In the repo root, in another shell:
THREADING_BROWSER_PROOF_URL=http://127.0.0.1:18891 swift test \
  --package-path Packages/ThreadingPeerTransport --filter PeerBrowserInteropTests
```

Open the fixture's printed URL, wait for its session list, reload the page without the invitation
fragment, then open **Browser connection test**. The test passes when the native tunnel carries
fresh guest acceptance, a reload with the same membership, and authenticated live chat. It uses
loopback-only fake signaling and a fake Mac API, but the real native host listener, WebRTC,
byte-stream bridge and shipping browser UI. Cross-network NAT/TURN and permission enforcement
remain separate checks. The fixture does not launch an agent or send a real chat message.
