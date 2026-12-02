# Signed iPhone download hostname

This module owns only `install.threading.codes`: one remotely managed Cloudflare Tunnel,
its ingress configuration and its proxied CNAME. It has its own `ios-install/terraform.tfstate`
key in the existing protected R2 state backend. It does not change the control plane or expose
the Mac's MCP/Remote Access listeners.

From `Service/ThreadingControlPlane`:

```bash
node scripts/ios-install-infra.mjs plan
# Inspect the saved infra/ios-install/.threading.tfplan: three install resources only.
node scripts/ios-install-infra.mjs apply
node scripts/ios-install-infra.mjs configure
node scripts/ios-install-infra.mjs status
```

The operator script pins the account/zone from `infra/terraform.tfvars`, copies the existing
backend with a separate state key, and uses the existing bounded state-credential loader.
It accepts `CLOUDFLARE_API_TOKEN`; otherwise it asks Wrangler's `threading-prod` profile for its
current credential. `THREADING_INSTALL_CLOUDFLARE_PROFILE` selects another explicitly authorized
profile. The setup identity needs Cloudflare Tunnel Edit, DNS Edit for `threading.codes`, and
Zone Read to verify account ownership. The script refuses missing DNS access before applying
anything. Credentials are never printed or written into tracked files. `apply` accepts only
the saved plan's three known resource addresses and refuses all deletions.

`configure` fetches only this tunnel's connector token, stores it under the user's Application
Support directory with mode 0600, and writes the helper's `tunnel.json`. The broader setup token
does not enter the runtime configuration. This Mac is the sole connector owner: do not copy the
credential to other Macs or run `cloudflared service install`. Multiple connector owners would
load-balance different download contents under one hostname.

The ordinary `python3 scripts/ios-app-install.py start ...` workflow then uses the configured
hostname automatically. It binds only `127.0.0.1:53187`, serves the three existing capability
routes, starts a connector only for that download, verifies HTTPS manifest/IPA bytes, and stops
within at most one hour. Concurrent starts on this Mac are refused by the bound port. To offer
another IPA, stop the previous state directory first. Macs without this operator configuration
continue to use anonymous Quick Tunnels.

For rollout, verify the public TLS origin, exact manifest bundle/build, full IPA SHA-256, range
and HEAD responses, wrong-token 404, and a stopped link's failure. Then publish the returned
`install_url` via `show_actions`. Inspect the physical iOS confirmation to verify its displayed
hostname; HTTP checks alone cannot prove that UI or a completed install.

No additional subscription is selected by this setup. Keep the existing account's billing
controls; a named tunnel still needs the Mac awake and online. Local connector credentials and
state/backend files belong to the private workspace backup, never the public repository.

## First deployment

On 2026-12-01, this module created its three resources without changing other infrastructure.
The operator Mac was configured for `install.threading.codes`. Public verification checked the
TLS origin, manifest identity, HEAD and range responses, the full 27,997,368-byte Threading
2026.12.5 IPA against its signing receipt, and an invalid capability's 404. Stopping the helper
removed the staged IPA and made the old public manifest unavailable. The physical iOS hostname
prompt and completed cellular update still require a device check.

The existing `threading-prod` Wrangler login lacked DNS permission. Bootstrap used a separate
short-lived setup token with Cloudflare Tunnel Edit for the Threading account and DNS Edit plus
Zone Read for `threading.codes`. A future infrastructure change needs those permissions again;
ordinary signed downloads need only the local connector credential. The current repository
helper supports that credential; the bundled helper gains support when these app changes ship.
