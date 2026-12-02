// Operator setup for the dedicated signed-download hostname. Never handles app traffic.
import { spawn } from "node:child_process";
import { chmod, copyFile, mkdir, readFile, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import { fileURLToPath } from "node:url";
import { resolve } from "node:path";
import { infraEnvironment } from "./state-credentials.mjs";

const root = fileURLToPath(new URL("../", import.meta.url));
const directory = resolve(root, "infra/ios-install");
const action = process.argv[2];
if (!["plan", "apply", "configure", "status"].includes(action)) {
  throw new Error("Usage: node scripts/ios-install-infra.mjs plan|apply|configure|status");
}
const variables = await readFile(resolve(root, "infra/terraform.tfvars"), "utf8");
function variable(name) {
  const matches = [...variables.matchAll(new RegExp(`^\\s*${name}\\s*=\\s*"([0-9a-f]{32})"\\s*(?:#.*)?$`, "gmu"))];
  if (matches.length !== 1) throw new Error(`Missing or ambiguous ${name} in the production account configuration`);
  return matches[0][1];
}
const account = variable("cloudflare_account_id");
const zone = variable("cloudflare_zone_id");
const profile = process.env.THREADING_INSTALL_CLOUDFLARE_PROFILE || "threading-prod";
let token = process.env.CLOUDFLARE_API_TOKEN;
if (!token) {
  const credentials = JSON.parse(await capture(resolve(root, "node_modules/.bin/wrangler"),
    ["auth", "token", "--profile", profile, "--json"], { ...process.env, WRANGLER_SEND_METRICS: "false" }));
  token = credentials.token;
}
if (typeof token !== "string" || token.length < 20 || /\s/u.test(token)) throw new Error("Cloudflare authentication is unavailable");
const infra = await infraEnvironment();
const environment = { ...infra.environment, CLOUDFLARE_API_TOKEN: token,
  TF_VAR_cloudflare_account_id: account, TF_VAR_cloudflare_zone_id: zone };
const api = async (path) => {
  const response = await fetch(`https://api.cloudflare.com/client/v4${path}`, {
    headers: { Authorization: `Bearer ${token}` }, signal: AbortSignal.timeout(20000),
  });
  if (!response.ok) throw new Error(`Cloudflare refused ${path.includes("dns_records") ? "DNS access" : "account access"} (HTTP ${response.status}). Install setup needs Cloudflare Tunnel Edit and DNS Edit for threading.codes.`);
  const value = await response.json();
  if (!value.success) throw new Error("Cloudflare returned an unsuccessful result");
  return value.result;
};
const ownedZone = await api(`/zones/${zone}`);
if (ownedZone.name !== "threading.codes" || ownedZone.account.id !== account) throw new Error("Account/zone does not own threading.codes");

const planPath = resolve(directory, ".threading.tfplan");
if (action === "plan") {
  const backend = await readFile(resolve(root, "infra/backend.hcl"), "utf8");
  if ((backend.match(/^\s*key\s*=/gmu) || []).length !== 1) throw new Error("Expected one protected state key");
  await writeFile(resolve(directory, "backend.hcl"),
    backend.replace(/^\s*key\s*=.*$/mu, 'key = "ios-install/terraform.tfstate"'), { mode: 0o600 });
  await copyFile(resolve(root, "infra/.terraform.lock.hcl"), resolve(directory, ".terraform.lock.hcl"));
  await run(infra.cli, ["init", "-input=false", "-backend-config=backend.hcl"], environment);
  await run(infra.cli, ["validate"], environment);
  await run(infra.cli, ["plan", "-input=false", `-out=${planPath}`], environment);
} else if (action === "apply") {
  // Refuse missing DNS authority before creating half a deployment.
  await api(`/zones/${zone}/dns_records?name=install.threading.codes`);
  const plan = JSON.parse(await capture(infra.cli, ["show", "-json", planPath], environment));
  const allowed = new Set(["cloudflare_zero_trust_tunnel_cloudflared.install",
    "cloudflare_zero_trust_tunnel_cloudflared_config.install", "cloudflare_dns_record.install"]);
  for (const change of plan.resource_changes || []) {
    if (!allowed.has(change.address) || change.change.actions.includes("delete")) {
      throw new Error("Refusing a saved plan outside the three install resources or containing deletion");
    }
    const after = change.change.after;
    if (change.address === "cloudflare_dns_record.install") {
      if (after.zone_id !== zone || after.name !== "install.threading.codes" || after.type !== "CNAME" || !after.proxied) {
        throw new Error("Saved DNS plan differs from the intended install hostname/zone");
      }
    } else if (after.account_id !== account) {
      throw new Error("Saved tunnel plan belongs to a different account");
    }
  }
  await run(infra.cli, ["apply", "-input=false", planPath], environment);
} else {
  const outputs = JSON.parse(await capture(infra.cli, ["output", "-json"], environment));
  const id = outputs.tunnel_id?.value;
  if (!/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/u.test(id || "")) throw new Error("Install tunnel has not been applied");
  if (outputs.hostname?.value !== "install.threading.codes" || outputs.port?.value !== 53187) throw new Error("Unexpected install origin in infrastructure state");
  if (action === "status") {
    const tunnel = await api(`/accounts/${account}/cfd_tunnel/${id}`);
    const records = await api(`/zones/${zone}/dns_records?name=install.threading.codes`);
    console.log(JSON.stringify({ hostname: outputs.hostname.value, tunnel_id: id,
      status: tunnel.status, dns_matches: records.some((r) => r.type === "CNAME" && r.proxied && r.content === `${id}.cfargotunnel.com`) }, null, 2));
  } else {
    // The operator's broad setup token never goes into the helper's runtime configuration.
    const connectorToken = await api(`/accounts/${account}/cfd_tunnel/${id}/token`);
    if (typeof connectorToken !== "string" || !connectorToken || connectorToken.length > 4096) throw new Error("Invalid connector credential");
    const destination = resolve(homedir(), "Library/Application Support/Threading/ios-install");
    await mkdir(destination, { recursive: true, mode: 0o700 });
    await chmod(destination, 0o700);
    const tokenFile = resolve(destination, "connector.token");
    await writeFile(tokenFile, connectorToken, { mode: 0o600 });
    await chmod(tokenFile, 0o600);
    const configuration = { origin: `https://${outputs.hostname.value}`, tunnel_id: id,
      port: outputs.port.value, token_file: tokenFile };
    await writeFile(resolve(destination, "tunnel.json"), `${JSON.stringify(configuration, null, 2)}\n`, { mode: 0o600 });
    console.log("Configured this Mac for https://install.threading.codes. No connector was started.");
  }
}

function capture(command, args, env) {
  return new Promise((resolvePromise, reject) => {
    const child = spawn(command, args, { cwd: directory, env, stdio: ["ignore", "pipe", "pipe"] });
    let output = "";
    child.stdout.setEncoding("utf8");
    child.stdout.on("data", (chunk) => { output += chunk; });
    // Auth output is never sent to logs or error text.
    child.stderr.resume();
    child.on("error", reject);
    child.on("exit", (code) => code === 0 ? resolvePromise(output) : reject(new Error(`${command.split("/").at(-1)} ${args[0]} failed (${code})`)));
  });
}

function run(command, args, env) {
  return new Promise((resolvePromise, reject) => {
    const child = spawn(command, args, { cwd: directory, env, stdio: "inherit" });
    child.on("error", reject);
    child.on("exit", (code) => code === 0 ? resolvePromise() : reject(new Error(`Infrastructure ${args[0]} failed (${code})`)));
  });
}
