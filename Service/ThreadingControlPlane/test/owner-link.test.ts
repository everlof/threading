import { env } from "cloudflare:workers";
import { beforeEach, describe, expect, it } from "vitest";
import type { Env } from "../src/environment";
import worker from "../src/index";
import { sha256Hex, signAccessToken } from "../src/crypto";
import { authorizeRendezvousCredential } from "../src/enrollment";

const testEnv = env as unknown as Env;
beforeEach(async () => {
  await testEnv.DB.prepare("DELETE FROM accounts WHERE id LIKE 'anon_%' OR id LIKE 'acct_link-%'").run();
  await testEnv.DB.prepare("DELETE FROM pilot_invitations").run();
});

describe("linking an accountless Mac to its owner", () => {
  it("moves the Mac with both proofs, keeps its installation secret working and lifts its device limit", async () => {
    const mac = await accountlessMac();
    const macDevice = await request("POST", `/v1/hosts/${mac.hostID}/devices`, mac.hostCredential,
      { deviceID: crypto.randomUUID() });
    expect(macDevice.status).toBe(201);
    const deviceCredential = (await macDevice.json<{ credential: string }>()).credential;
    const push = await request("POST", "/v1/push/registrations", deviceCredential,
      { deviceToken: "ab".repeat(32), environment: "sandbox" });
    expect(push.status).toBe(201);
    const owner = await ownerAccount();

    // Neither proof alone moves a Mac, and a Mac cannot link itself to its own accountless stamp.
    expect((await request("POST", `/v1/hosts/${mac.hostID}/owner`, owner.access, {})).status).toBe(400);
    expect((await request("POST", `/v1/hosts/${mac.hostID}/owner`, owner.access,
      { installationSecret: installationSecret() })).status).toBe(401);
    expect((await request("POST", `/v1/hosts/${crypto.randomUUID()}/owner`, owner.access,
      { installationSecret: mac.secret })).status).toBe(401);
    const bySelf = await request("POST", `/v1/hosts/${mac.hostID}/owner`, mac.session,
      { installationSecret: mac.secret });
    expect(bySelf.status).toBe(403);
    await expect(bySelf.json()).resolves.toMatchObject({ error: { code: "ownerAccountRequired" } });

    const linked = await request("POST", `/v1/hosts/${mac.hostID}/owner`, owner.access,
      { installationSecret: mac.secret });
    expect(linked.status).toBe(200);
    await expect(linked.json()).resolves.toEqual({ hostID: mac.hostID, accountID: owner.accountID });
    expect((await request("POST", `/v1/hosts/${mac.hostID}/owner`, owner.access,
      { installationSecret: mac.secret })).status).toBe(200);

    expect(await stamp("hosts", "id", mac.hostID)).toEqual([owner.accountID]);
    expect(await stamp("rendezvous_credentials", "host_id", mac.hostID))
      .toEqual([owner.accountID, owner.accountID]);
    expect(await stamp("push_registrations", "host_id", mac.hostID)).toEqual([owner.accountID]);
    await expect(authorizeRendezvousCredential(deviceCredential, "device", testEnv))
      .resolves.toMatchObject({ accountID: owner.accountID, hostID: mac.hostID });

    // The Mac signs in with its installation secret as before and still renews its own credential,
    // which is now stamped with its owner's account.
    const restored = await request("POST", "/v1/auth/anonymous-host", undefined,
      { hostID: mac.hostID, installationSecret: mac.secret });
    expect(restored.status).toBe(200);
    const macSession = (await restored.json<{ accountID: string; accessToken: string }>());
    expect(macSession.accountID).toBe(`anon_${mac.hostID}`);
    const reenrolled = await request("POST", "/v1/hosts", macSession.accessToken,
      { hostID: mac.hostID, displayName: "Renamed Mac" });
    expect(reenrolled.status).toBe(201);
    const renewed = (await reenrolled.json<{ credential: string }>()).credential;
    await expect(authorizeRendezvousCredential(renewed, "host", testEnv))
      .resolves.toMatchObject({ kind: "host", accountID: owner.accountID });
    const rotated = await request("POST", `/v1/hosts/${mac.hostID}/credentials/rotate`, macSession.accessToken, {});
    expect(rotated.status).toBe(201);
    const current = (await rotated.json<{ credential: string }>()).credential;
    await expect(authorizeRendezvousCredential(renewed, "host", testEnv)).rejects.toMatchObject({ status: 401 });

    // Owned by an account, the Mac is past the accountless limit of eight devices.
    for (let index = 0; index < 9; index += 1) {
      expect((await request("POST", `/v1/hosts/${mac.hostID}/devices`, current,
        { deviceID: crypto.randomUUID() })).status).toBe(201);
    }

    for (const session of [owner.access, macSession.accessToken]) {
      const listed = await request("GET", "/v1/hosts", session);
      await expect(listed.json()).resolves.toEqual({
        hosts: [{ hostID: mac.hostID, displayName: "Renamed Mac", linkedToAccount: true }],
      });
    }
    const someoneElse = await ownerAccount();
    const stolen = await request("POST", `/v1/hosts/${mac.hostID}/owner`, someoneElse.access,
      { installationSecret: mac.secret });
    expect(stolen.status).toBe(409);
    await expect(stolen.json()).resolves.toMatchObject({ error: { code: "hostLinked" } });
  });

  it("ends what signed-in devices hold when the Mac is unlinked, and keeps what the Mac minted", async () => {
    const mac = await accountlessMac();
    const owner = await ownerAccount();
    expect((await request("POST", `/v1/hosts/${mac.hostID}/owner`, owner.access,
      { installationSecret: mac.secret })).status).toBe(200);
    const phoneID = crypto.randomUUID();
    const phone = await request("POST", `/v1/hosts/${mac.hostID}/devices`, owner.access, { deviceID: phoneID });
    expect(phone.status).toBe(201);
    const phoneCredential = (await phone.json<{ credential: string }>()).credential;
    expect((await request("POST", "/v1/push/registrations", phoneCredential,
      { deviceToken: "cd".repeat(32), environment: "sandbox" })).status).toBe(201);
    const paired = await request("POST", `/v1/hosts/${mac.hostID}/devices`, mac.hostCredential,
      { deviceID: crypto.randomUUID() });
    const pairedCredential = (await paired.json<{ credential: string }>()).credential;
    const holders = await testEnv.DB.prepare(
      "SELECT holder_account_id FROM rendezvous_credentials WHERE host_id = ? AND kind = 'device' "
        + "AND revoked_at IS NULL ORDER BY created_at, holder_account_id IS NULL",
    ).bind(mac.hostID).all<{ holder_account_id: string | null }>();
    expect(holders.results.map((row) => row.holder_account_id).sort())
      .toEqual([owner.accountID, null].sort());

    const stranger = await ownerAccount();
    expect((await request("DELETE", `/v1/hosts/${mac.hostID}/owner`, stranger.access)).status).toBe(404);
    expect((await request("DELETE", `/v1/hosts/${mac.hostID}/owner`, mac.session)).status).toBe(204);

    await expect(authorizeRendezvousCredential(phoneCredential, "device", testEnv))
      .rejects.toMatchObject({ status: 401 });
    await expect(authorizeRendezvousCredential(pairedCredential, "device", testEnv))
      .resolves.toMatchObject({ accountID: `anon_${mac.hostID}` });
    const pushes = await testEnv.DB.prepare(
      "SELECT device_id, account_id, revoked_at FROM push_registrations WHERE host_id = ?",
    ).bind(mac.hostID).all<{ device_id: string; account_id: string; revoked_at: number | null }>();
    expect(pushes.results).toEqual([
      { device_id: phoneID, account_id: `anon_${mac.hostID}`, revoked_at: expect.any(Number) },
    ]);
    expect(await stamp("hosts", "id", mac.hostID)).toEqual([`anon_${mac.hostID}`]);
    await expect((await request("GET", "/v1/hosts", owner.access)).json()).resolves.toEqual({ hosts: [] });
    await expect((await request("GET", "/v1/hosts", mac.session)).json()).resolves.toEqual({
      hosts: [{ hostID: mac.hostID, displayName: "Test Mac", linkedToAccount: false }],
    });
    expect((await request("DELETE", `/v1/hosts/${mac.hostID}/owner`, mac.session)).status).toBe(204);
    // Unlinked, it can be linked again — by anyone holding both proofs.
    expect((await request("POST", `/v1/hosts/${mac.hostID}/owner`, stranger.access,
      { installationSecret: mac.secret })).status).toBe(200);
  });

  it("returns the Mac to accountless when its owner deletes their account", async () => {
    const mac = await accountlessMac();
    const owner = await ownerAccount();
    expect((await request("POST", `/v1/hosts/${mac.hostID}/owner`, owner.access,
      { installationSecret: mac.secret })).status).toBe(200);
    expect((await request("DELETE", "/v1/account", owner.access)).status).toBe(204);

    const identity = await testEnv.DB.prepare(
      "SELECT linked_account_id FROM anonymous_host_identities WHERE host_id = ?",
    ).bind(mac.hostID).first<{ linked_account_id: string | null }>();
    expect(identity).toEqual({ linked_account_id: null });
    const reenrolled = await request("POST", "/v1/hosts", mac.session, { hostID: mac.hostID, displayName: "Test Mac" });
    expect(reenrolled.status).toBe(201);
    expect(await stamp("hosts", "id", mac.hostID)).toEqual([`anon_${mac.hostID}`]);
  });

  it("keeps a Mac its owner revoked out of the account, and lets it leave", async () => {
    const mac = await accountlessMac();
    const owner = await ownerAccount();
    expect((await request("POST", `/v1/hosts/${mac.hostID}/owner`, owner.access,
      { installationSecret: mac.secret })).status).toBe(200);
    expect((await request("DELETE", `/v1/hosts/${mac.hostID}`, owner.access)).status).toBe(204);
    const revived = await request("POST", "/v1/hosts", mac.session, { hostID: mac.hostID, displayName: "Test Mac" });
    expect(revived.status).toBe(403);
    await expect(revived.json()).resolves.toMatchObject({ error: { code: "hostRevoked" } });
    expect((await request("POST", `/v1/hosts/${mac.hostID}/credentials/rotate`, mac.session, {})).status).toBe(404);

    expect((await request("DELETE", `/v1/hosts/${mac.hostID}/owner`, mac.session)).status).toBe(204);
    expect((await request("POST", "/v1/hosts", mac.session, { hostID: mac.hostID, displayName: "Test Mac" }))
      .status).toBe(201);
    expect(await stamp("hosts", "id", mac.hostID)).toEqual([`anon_${mac.hostID}`]);
  });

  it("takes a linked Mac out of its owner's account when the Mac removes its hosted access", async () => {
    const mac = await accountlessMac();
    const owner = await ownerAccount();
    expect((await request("POST", `/v1/hosts/${mac.hostID}/owner`, owner.access,
      { installationSecret: mac.secret })).status).toBe(200);
    const phone = await request("POST", `/v1/hosts/${mac.hostID}/devices`, owner.access, { deviceID: crypto.randomUUID() });
    const phoneCredential = (await phone.json<{ credential: string }>()).credential;

    expect((await request("DELETE", "/v1/account", mac.session)).status).toBe(204);

    await expect((await request("GET", "/v1/hosts", owner.access)).json()).resolves.toEqual({ hosts: [] });
    await expect(authorizeRendezvousCredential(mac.hostCredential, "host", testEnv)).rejects.toMatchObject({ status: 401 });
    await expect(authorizeRendezvousCredential(phoneCredential, "device", testEnv)).rejects.toMatchObject({ status: 401 });
    expect(await testEnv.DB.prepare("SELECT 1 FROM anonymous_host_identities WHERE host_id = ?")
      .bind(mac.hostID).first()).toBeNull();
  });

  it("refuses a move past the owner's host limit and changes nothing", async () => {
    const mac = await accountlessMac();
    const owner = await ownerAccount();
    const now = Math.floor(Date.now() / 1000);
    for (let index = 0; index < 16; index += 1) {
      await testEnv.DB.prepare(
        "INSERT INTO hosts (id, account_id, display_name, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
      ).bind(`owned-${crypto.randomUUID()}`, owner.accountID, "Owned Mac", now, now).run();
    }
    const refused = await request("POST", `/v1/hosts/${mac.hostID}/owner`, owner.access,
      { installationSecret: mac.secret });
    expect(refused.status).toBe(429);
    expect(await stamp("hosts", "id", mac.hostID)).toEqual([`anon_${mac.hostID}`]);
    expect(await stamp("rendezvous_credentials", "host_id", mac.hostID)).toEqual([`anon_${mac.hostID}`]);
    const identity = await testEnv.DB.prepare(
      "SELECT linked_account_id FROM anonymous_host_identities WHERE host_id = ?",
    ).bind(mac.hostID).first<{ linked_account_id: string | null }>();
    expect(identity).toEqual({ linked_account_id: null });
  });
});

describe("linking from the owner's phone with a code the Mac issued", () => {
  it("links with a one-use code in place of the installation secret", async () => {
    const mac = await accountlessMac();
    const owner = await ownerAccount();
    // Only the Mac's own host credential issues a code.
    expect((await request("POST", `/v1/hosts/${mac.hostID}/link-codes`, owner.access, {})).status).toBe(401);
    const other = await accountlessMac();
    expect((await request("POST", `/v1/hosts/${mac.hostID}/link-codes`, other.hostCredential, {})).status).toBe(403);
    const issued = await request("POST", `/v1/hosts/${mac.hostID}/link-codes`, mac.hostCredential, {});
    expect(issued.status).toBe(201);
    const { linkCode, expiresAt } = await issued.json<{ linkCode: string; expiresAt: number }>();
    expect(linkCode).toMatch(/^th_link_/u);
    expect(expiresAt - Date.now()).toBeLessThanOrEqual(300_000);

    // A code is the Mac's, not any Mac's, and both proofs at once are no proof.
    const elsewhere = await request("POST", `/v1/hosts/${other.hostID}/owner`, owner.access, { linkCode });
    expect(elsewhere.status).toBe(401);
    await expect(elsewhere.json()).resolves.toMatchObject({ error: { code: "linkCodeInvalid" } });
    expect((await request("POST", `/v1/hosts/${mac.hostID}/owner`, owner.access,
      { linkCode, installationSecret: mac.secret })).status).toBe(400);

    const linked = await request("POST", `/v1/hosts/${mac.hostID}/owner`, owner.access, { linkCode });
    expect(linked.status).toBe(200);
    await expect(linked.json()).resolves.toEqual({ hostID: mac.hostID, accountID: owner.accountID });
    expect(await stamp("hosts", "id", mac.hostID)).toEqual([owner.accountID]);
    // A linked Mac has nothing to link, and the spent code moves nothing again.
    const renewed = await request("POST", "/v1/auth/anonymous-host", undefined,
      { hostID: mac.hostID, installationSecret: mac.secret });
    const session = (await renewed.json<{ accessToken: string }>()).accessToken;
    const rotated = await request("POST", `/v1/hosts/${mac.hostID}/credentials/rotate`, session, {});
    const hostCredential = (await rotated.json<{ credential: string }>()).credential;
    expect((await request("POST", `/v1/hosts/${mac.hostID}/link-codes`, hostCredential, {})).status).toBe(409);
    expect((await request("DELETE", `/v1/hosts/${mac.hostID}/owner`, owner.access)).status).toBe(204);
    const someoneElse = await ownerAccount();
    const spent = await request("POST", `/v1/hosts/${mac.hostID}/owner`, someoneElse.access, { linkCode });
    expect(spent.status).toBe(401);
  });

  it("does not spend a code on a move the owner's host limit refuses", async () => {
    const mac = await accountlessMac();
    const owner = await ownerAccount();
    const now = Math.floor(Date.now() / 1000);
    for (let index = 0; index < 16; index += 1) {
      await testEnv.DB.prepare(
        "INSERT INTO hosts (id, account_id, display_name, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
      ).bind(`owned-${crypto.randomUUID()}`, owner.accountID, "Owned Mac", now, now).run();
    }
    const { linkCode } = await (await request("POST", `/v1/hosts/${mac.hostID}/link-codes`, mac.hostCredential, {}))
      .json<{ linkCode: string }>();
    expect((await request("POST", `/v1/hosts/${mac.hostID}/owner`, owner.access, { linkCode })).status).toBe(429);
    const roomy = await ownerAccount();
    expect((await request("POST", `/v1/hosts/${mac.hostID}/owner`, roomy.access, { linkCode })).status).toBe(200);
  });

  it("bounds the codes outstanding for one Mac", async () => {
    const mac = await accountlessMac();
    for (let index = 0; index < 4; index += 1) {
      expect((await request("POST", `/v1/hosts/${mac.hostID}/link-codes`, mac.hostCredential, {})).status).toBe(201);
    }
    const refused = await request("POST", `/v1/hosts/${mac.hostID}/link-codes`, mac.hostCredential, {});
    expect(refused.status).toBe(429);
    await expect(refused.json()).resolves.toMatchObject({ error: { code: "linkCodeLimit" } });
  });
});

describe("a signed-in device claiming its owner's Mac", () => {
  it("issues a one-use claim for one device on one Mac that only that Mac can redeem", async () => {
    const mac = await accountlessMac();
    const owner = await ownerAccount();
    const phoneID = crypto.randomUUID();
    // Before the link the account does not own the Mac, so it can claim nothing.
    expect((await request("POST", `/v1/hosts/${mac.hostID}/owner-claims`, owner.access, { deviceID: phoneID }))
      .status).toBe(404);
    expect((await request("POST", `/v1/hosts/${mac.hostID}/owner`, owner.access,
      { installationSecret: mac.secret })).status).toBe(200);
    // The Mac's own session is not a signed-in owner.
    expect((await request("POST", `/v1/hosts/${mac.hostID}/owner-claims`, mac.session, { deviceID: phoneID }))
      .status).toBe(403);

    const issued = await request("POST", `/v1/hosts/${mac.hostID}/owner-claims`, owner.access, { deviceID: phoneID });
    expect(issued.status).toBe(201);
    const { claim, expiresAt } = await issued.json<{ claim: string; expiresAt: number }>();
    expect(claim).toMatch(/^th_claim_/u);
    expect(expiresAt - Date.now()).toBeLessThanOrEqual(120_000);

    // Only this Mac's host credential redeems it, only for the device it names, and only once.
    const other = await accountlessMac();
    const redeem = (credential: string, body: object, hostID = mac.hostID) =>
      request("POST", `/v1/hosts/${hostID}/owner-claims/redeem`, credential, body);
    expect((await redeem(owner.access, { claim, deviceID: phoneID })).status).toBe(401);
    expect((await redeem(other.hostCredential, { claim, deviceID: phoneID })).status).toBe(403);
    expect((await redeem(other.hostCredential, { claim, deviceID: phoneID }, other.hostID)).status).toBe(404);
    expect((await redeem(mac.hostCredential, { claim, deviceID: crypto.randomUUID() })).status).toBe(404);
    const redeemed = await redeem(mac.hostCredential, { claim, deviceID: phoneID });
    expect(redeemed.status).toBe(200);
    await expect(redeemed.json()).resolves.toEqual({ hostID: mac.hostID, deviceID: phoneID, accountID: owner.accountID });
    const again = await redeem(mac.hostCredential, { claim, deviceID: phoneID });
    expect(again.status).toBe(404);
    await expect(again.json()).resolves.toMatchObject({ error: { code: "claimInvalid" } });
  });

  it("ends every outstanding claim when the Mac leaves the account, and when a claim runs out", async () => {
    const mac = await accountlessMac();
    const owner = await ownerAccount();
    expect((await request("POST", `/v1/hosts/${mac.hostID}/owner`, owner.access,
      { installationSecret: mac.secret })).status).toBe(200);
    const phoneID = crypto.randomUUID();
    const claimFor = async () => (await (await request("POST", `/v1/hosts/${mac.hostID}/owner-claims`,
      owner.access, { deviceID: phoneID })).json<{ claim: string }>()).claim;
    const unlinked = await claimFor();
    const expired = await claimFor();
    await testEnv.DB.prepare("UPDATE owner_claims SET expires_at = ? WHERE digest = ?")
      .bind(Math.floor(Date.now() / 1000) - 1, await sha256Hex(expired)).run();
    expect((await request("POST", `/v1/hosts/${mac.hostID}/owner-claims/redeem`, mac.hostCredential,
      { claim: expired, deviceID: phoneID })).status).toBe(404);

    expect((await request("DELETE", `/v1/hosts/${mac.hostID}/owner`, mac.session)).status).toBe(204);
    expect((await request("POST", `/v1/hosts/${mac.hostID}/owner-claims/redeem`, mac.hostCredential,
      { claim: unlinked, deviceID: phoneID })).status).toBe(404);
  });

  it("bounds the claims outstanding for one Mac", async () => {
    const mac = await accountlessMac();
    const owner = await ownerAccount();
    expect((await request("POST", `/v1/hosts/${mac.hostID}/owner`, owner.access,
      { installationSecret: mac.secret })).status).toBe(200);
    for (let index = 0; index < 16; index += 1) {
      expect((await request("POST", `/v1/hosts/${mac.hostID}/owner-claims`, owner.access,
        { deviceID: crypto.randomUUID() })).status).toBe(201);
    }
    const refused = await request("POST", `/v1/hosts/${mac.hostID}/owner-claims`, owner.access,
      { deviceID: crypto.randomUUID() });
    expect(refused.status).toBe(429);
    await expect(refused.json()).resolves.toMatchObject({ error: { code: "claimLimit" } });
  });
});

async function accountlessMac(): Promise<{ hostID: string; secret: string; session: string; hostCredential: string }> {
  const hostID = crypto.randomUUID();
  const secret = installationSecret();
  const signedIn = await request("POST", "/v1/auth/anonymous-host", undefined,
    { invitation: await invitation(), hostID, installationSecret: secret });
  expect(signedIn.status).toBe(200);
  const session = (await signedIn.json<{ accessToken: string }>()).accessToken;
  const enrolled = await request("POST", "/v1/hosts", session, { hostID, displayName: "Test Mac" });
  expect(enrolled.status).toBe(201);
  return { hostID, secret, session, hostCredential: (await enrolled.json<{ credential: string }>()).credential };
}

async function ownerAccount(): Promise<{ accountID: string; access: string }> {
  const accountID = `acct_link-${crypto.randomUUID()}`;
  const now = Math.floor(Date.now() / 1000);
  await testEnv.DB.prepare("INSERT INTO accounts (id, created_at, updated_at) VALUES (?, ?, ?)")
    .bind(accountID, now, now).run();
  return { accountID, access: await signAccessToken(accountID, testEnv) };
}

async function stamp(table: string, column: string, hostID: string): Promise<string[]> {
  const rows = await testEnv.DB.prepare(`SELECT account_id FROM ${table} WHERE ${column} = ? ORDER BY created_at`)
    .bind(hostID).all<{ account_id: string }>();
  return rows.results.map((row) => row.account_id);
}

async function invitation(): Promise<string> {
  const token = installationSecret().replace("th_install_", "th_pilot_");
  const now = Math.floor(Date.now() / 1000);
  await testEnv.DB.prepare("INSERT INTO pilot_invitations (digest, created_at, expires_at) VALUES (?, ?, ?)")
    .bind(await sha256Hex(token), now, now + 3600).run();
  return token;
}

function installationSecret(): string {
  const bytes = crypto.getRandomValues(new Uint8Array(32));
  return `th_install_${btoa(String.fromCharCode(...bytes))
    .replace(/\+/gu, "-").replace(/\//gu, "_").replace(/=/gu, "")}`;
}

async function request(method: string, path: string, bearer?: string, body?: object): Promise<Response> {
  return worker.fetch(new Request(`https://service.test${path}`, {
    method,
    headers: {
      ...(body ? { "Content-Type": "application/json" } : {}),
      ...(bearer ? { Authorization: `Bearer ${bearer}` } : {}),
    },
    ...(body ? { body: JSON.stringify(body) } : {}),
  }), testEnv);
}
