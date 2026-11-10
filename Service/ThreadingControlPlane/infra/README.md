# Cloudflare infrastructure

Terraform or OpenTofu owns durable account and zone resources. Wrangler owns the Worker script,
Durable Object migration, bindings, cron triggers, observability, custom domain, and the Queue
consumer. D1 SQL migrations remain in `../migrations/` and are applied by the guarded deployment.
This single-owner split avoids Terraform and Wrangler continually replacing each other's state.

Managed here:

- production D1 database (destroy-protected);
- private R2 issue-report bucket (destroy-protected) and mandatory 30-day `reports/v1/` expiry;
- report event Queue, 14-day dead-letter Queue, and R2 `PutObject` notification;
- the zone entry-point report rate-limit ruleset;
- an optional account billing-usage alert.

## OpenTofu, and the two account-specific files

`.terraform.lock.hcl` was produced by `tofu init`, so OpenTofu is what this module has been
exercised with. `scripts/infra.mjs` and `scripts/deploy-production.mjs` both default their CLI to
`terraform`; set `THREADING_INFRA_CLI=tofu` unless Terraform itself is installed — in
`state-credentials.env` below, or exported. The deploy wrapper reads `d1_database_id` through that
same CLI and pins Wrangler to the account in `terraform.tfvars`, so a login for another account
cannot silently target the wrong service.

Two files here are deliberately untracked and must exist before any command works:

- `terraform.tfvars` — the account and zone IDs.
- `backend.hcl` — the state bucket, key and account-specific R2 endpoint, passed as
  `tofu init -backend-config=backend.hcl`. The `backend "s3" {}` block in `versions.tf` is partial
  on purpose so no account-specific value is committed. Credentials come from
  `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` in the environment, which for R2 means an S3
  access key created under R2 → Manage API Tokens, *not* the Cloudflare API token.

On a workstation those two keys and `THREADING_INFRA_CLI` live in a third untracked file,
`state-credentials.env` (`export KEY=value` lines). `npm run deploy`, `npm run deploy:development`
and the `infra:*` scripts read it themselves (`scripts/state-credentials.mjs`), so nothing has to be
sourced first; forgetting to failed the deploy on `spawn terraform ENOENT`. It is read as data, not
run: only those three keys, no shell expansion, and a variable already in the environment wins, so
CI's secret manager — where the file does not exist — is unaffected. Only the OpenTofu state read
receives the R2 keys; the tests and Wrangler run without them.

## Unattended production deploys

Use an **account-owned** Cloudflare API token for the control-plane deploy. It survives changes
to a person's Cloudflare login. Create it in the production account's **Account API tokens**
page; Cloudflare requires a Super Administrator to create one. Give the existing
`threading-control-plane` Worker **Editor** access, **D1 Write** for its production database,
and **Zone → Workers Routes → Write** for `threading.codes` if the deploy changes its custom
domain. The deployment does not need R2 or Queue write access merely to retain Worker bindings.
Infrastructure plans and applies are separate and need their own resource permissions.

Store the token in team secret management as `CLOUDFLARE_API_TOKEN` for CI. On a Mac used for
local releases, run `npm run auth:store` from an interactive terminal and paste the token at
Keychain's hidden prompt. The command takes the account ID from the ignored
`infra/terraform.tfvars` and stores the token in the login Keychain, never in the repository or
shell history. `npm run deploy` automatically reads that item for Wrangler if the environment
does not already provide `CLOUDFLARE_API_TOKEN`; it still reads the R2 state credentials from
the environment. A missing Keychain item allows an explicitly selected Wrangler login as an
interactive fallback, but unattended runs must supply the account-owned token.

## The rate-limit rule is capped by the zone plan

A Free zone accepts only a 10-second window and a 10-second mitigation timeout; asking for
anything else fails the apply with an entitlement error. `report_rate_limit_period_seconds`
carries that fact, and both the window's request count and the mitigation timeout derive from it,
so a paid zone reproduces the originally intended rule by setting it to 60. See
`docs/operations/cloudflare-release-setup.md` for what the Free-plan values cost in practice.

Not stored here: API tokens, Worker secrets, Apple `.p8` material, TURN credentials, report pickup
credentials, webhook credentials, Terraform state, or customer reports. Use a protected remote
state backend and the team secret manager. A local state file is sensitive operational data even
though this module intentionally places no application secret in it.

## First production apply

1. Create a least-privilege Cloudflare API token outside Terraform. It needs D1, R2, Queues,
   Notifications and Zone WAF write permissions for the resources enabled here. Export it as
   `CLOUDFLARE_API_TOKEN`; do not put it in `terraform.tfvars`.
2. Copy `terraform.tfvars.example` to the ignored `terraform.tfvars`, replace account/zone IDs,
   and configure the billing alert using values returned by the account's
   `GET /alerting/v3/available_alerts` response. Leaving all three billing inputs empty omits the
   policy, but production release sign-off must then record the separately owned equivalent.
3. If the zone already has an `http_ratelimit` phase ruleset, import it and merge its rules into
   `cloudflare_ruleset.report_rate_limit`; Cloudflare permits one entry-point ruleset per phase.
   Do not apply this module over a dashboard-owned ruleset.
4. Run `terraform init`, then `npm run infra:plan`. Inspect the saved
   `infra/.threading.tfplan` and apply that exact plan with `npm run infra:apply`; the ignored
   plan must not be committed or reused after configuration changes. `tofu` is interchangeable;
   set `THREADING_INFRA_CLI=tofu` for repository scripts (`state-credentials.env` does).
5. Install Worker secrets through the team secret-manager/CI path, then run `npm run deploy` from
   the service directory. The wrapper reads `d1_database_id` from this state and never modifies
   the checked-in production template.

TURN-key creation is an account bootstrap action rather than a Terraform resource in the current
Cloudflare provider. Create it through the Realtime API, write the returned secret directly to
the secret manager (it is returned once), and install only its key ID and API token as Worker
secrets. Account creation, payment method, nameserver delegation, Apple configuration, APNs keys,
and ownership of the alert destination are also release bootstrap inputs; the production TODO
tracks their verification.
