import { env } from "cloudflare:workers";
import { beforeEach, describe, expect, it } from "vitest";
import type { Env } from "../src/environment";
import worker from "../src/index";
import { processAppleAccountEvent } from "../src/auth";
import { accountIDForAppleSubject, sha256Hex, signAccessToken } from "../src/crypto";
import { authorizeRendezvousCredential } from "../src/enrollment";
import { parseEnvelope, type Envelope } from "../src/protocol";

const testEnv = env as unknown as Env;
beforeEach(async () => {
  await testEnv.DB.prepare("DELETE FROM accounts WHERE id LIKE 'anon_%' OR id LIKE 'acct_member-%'").run();
  await testEnv.DB.prepare("DELETE FROM pilot_invitations").run();
});

interface Account { accountID: string; access: string }
interface Mac { hostID: string; hostCredential: string }

describe("a Mac inviting one of its workroom people", () => {
  it("issues an invitation with its own host credential, for a person it names by id alone", async () => {
    const mac = await ownedMac();
    const other = await ownedMac();
    const personID = crypto.randomUUID();
    const path = `/v1/hosts/${mac.hostID}/member-invitations`;
    expect((await request("POST", path, mac.owner.access, { personID })).status).toBe(401);
    expect((await request("POST", path, other.hostCredential, { personID })).status).toBe(403);
    for (const body of [{}, { personID: "ada" }, { personID: personID.toUpperCase() }, { personID, name: "Ada" }]) {
      const refused = await request("POST", path, mac.hostCredential, body);
      expect(refused.status).toBe(400);
      await expect(refused.json()).resolves.toMatchObject({ error: { code: "invalidRequest" } });
    }

    const before = Date.now();
    const issued = await request("POST", path, mac.hostCredential, { personID });
    expect(issued.status).toBe(201);
    const body = await issued.json<{ invitation: string; expiresAt: number }>();
    expect(body).toEqual({
      hostID: mac.hostID,
      personID,
      invitation: expect.stringMatching(/^th_invite_[A-Za-z0-9_-]{43}$/u),
      expiresAt: expect.any(Number),
    });
    expect(body.expiresAt).toBeGreaterThan(before + 7 * 24 * 60 * 60 * 1000 - 1000);
    expect(body.expiresAt).toBeLessThanOrEqual(Date.now() + 7 * 24 * 60 * 60 * 1000);
    // Only the digest is kept.
    const stored = await testEnv.DB.prepare("SELECT digest FROM member_invitations WHERE host_id = ?")
      .bind(mac.hostID).all<{ digest: string }>();
    expect(stored.results).toEqual([{ digest: await sha256Hex(body.invitation) }]);
  });

  it("replaces a person's pending invitation, and refuses a person someone already claimed", async () => {
    const mac = await ownedMac();
    const personID = crypto.randomUUID();
    const first = await invite(mac, personID);
    const second = await invite(mac, personID);
    const pending = await testEnv.DB.prepare(
      "SELECT digest FROM member_invitations WHERE host_id = ? AND person_id = ?",
    ).bind(mac.hostID, personID).all<{ digest: string }>();
    expect(pending.results).toEqual([{ digest: await sha256Hex(second.invitation) }]);

    const person = await account();
    const replaced = await claim(mac.hostID, person.access, first.invitation);
    expect(replaced.status).toBe(404);
    await expect(replaced.json()).resolves.toMatchObject({ error: { code: "invitationInvalid" } });
    expect((await claim(mac.hostID, person.access, second.invitation)).status).toBe(200);
    const bound = await request("POST", `/v1/hosts/${mac.hostID}/member-invitations`, mac.hostCredential, { personID });
    expect(bound.status).toBe(409);
    await expect(bound.json()).resolves.toMatchObject({ error: { code: "memberBound" } });
  });

  it("bounds the unclaimed invitations one Mac holds", async () => {
    const mac = await ownedMac();
    const people = Array.from({ length: 32 }, () => crypto.randomUUID());
    for (const personID of people) await invite(mac, personID);
    const refused = await request("POST", `/v1/hosts/${mac.hostID}/member-invitations`, mac.hostCredential,
      { personID: crypto.randomUUID() });
    expect(refused.status).toBe(429);
    await expect(refused.json()).resolves.toMatchObject({ error: { code: "invitationLimit" } });
    // Sending one of them again replaces it inside the bound.
    await invite(mac, people[0] as string);
  });
});

describe("a person claiming an invitation by signing in", () => {
  it("binds the account to the Mac's person, names the Mac, and answers a repeated tap the same", async () => {
    const mac = await ownedMac("Ada's Mac");
    const { personID, invitation } = await invite(mac);
    const person = await account();
    const claimed = await claim(mac.hostID, person.access, invitation);
    expect(claimed.status).toBe(200);
    const membership = { hostID: mac.hostID, personID, displayName: "Ada's Mac" };
    await expect(claimed.json()).resolves.toEqual(membership);
    const bindings = await testEnv.DB.prepare(
      "SELECT person_id, account_id, member_id FROM member_bindings WHERE host_id = ?",
    ).bind(mac.hostID).all();
    expect(bindings.results).toEqual([{
      person_id: personID,
      account_id: person.accountID,
      member_id: await expectedMemberID(mac.hostID, person.accountID),
    }]);

    const repeated = await claim(mac.hostID, person.access, invitation);
    expect(repeated.status).toBe(200);
    await expect(repeated.json()).resolves.toEqual(membership);
    const someoneElse = await account();
    const spent = await claim(mac.hostID, someoneElse.access, invitation);
    expect(spent.status).toBe(409);
    await expect(spent.json()).resolves.toMatchObject({ error: { code: "invitationClaimed" } });
  });

  it("refuses the Mac's owner, a Mac's own session, and a code unknown, expired or for another Mac", async () => {
    const mac = await ownedMac();
    const { invitation } = await invite(mac);
    const path = `/v1/hosts/${mac.hostID}/member-invitations/claim`;
    const owner = await claim(mac.hostID, mac.owner.access, invitation);
    expect(owner.status).toBe(409);
    await expect(owner.json()).resolves.toMatchObject({ error: { code: "ownerAccount" } });
    const accountless = await accountlessMac();
    const installation = await claim(mac.hostID, accountless.session, invitation);
    expect(installation.status).toBe(403);
    await expect(installation.json()).resolves.toMatchObject({ error: { code: "accountRequired" } });
    expect((await request("POST", path, undefined, { invitation })).status).toBe(401);
    expect((await request("POST", path, mac.hostCredential, { invitation })).status).toBe(401);

    const person = await account();
    for (const body of [{}, { invitation: "th_invite_short" }, { invitation, personID: crypto.randomUUID() }]) {
      expect((await request("POST", path, person.access, body)).status).toBe(400);
    }
    const other = await ownedMac();
    for (const [hostID, code] of [
      [other.hostID, invitation],
      [crypto.randomUUID(), invitation],
      [mac.hostID, `th_invite_${"A".repeat(43)}`],
    ] as const) {
      const refused = await claim(hostID, person.access, code);
      expect(refused.status).toBe(404);
      await expect(refused.json()).resolves.toMatchObject({ error: { code: "invitationInvalid" } });
    }
    await testEnv.DB.prepare("UPDATE member_invitations SET expires_at = ? WHERE digest = ?")
      .bind(Math.floor(Date.now() / 1000) - 1, await sha256Hex(invitation)).run();
    expect((await claim(mac.hostID, person.access, invitation)).status).toBe(404);
  });

  it("keeps one account to one person on a Mac", async () => {
    const mac = await ownedMac();
    const first = await invite(mac);
    const second = await invite(mac);
    const person = await account();
    expect((await claim(mac.hostID, person.access, first.invitation)).status).toBe(200);
    const refused = await claim(mac.hostID, person.access, second.invitation);
    expect(refused.status).toBe(409);
    await expect(refused.json()).resolves.toMatchObject({ error: { code: "accountBound" } });
    // The second person's invitation stays open for whoever it was meant for.
    expect((await claim(mac.hostID, (await account()).access, second.invitation)).status).toBe(200);
  });

  it("binds exactly one of two accounts claiming one code at once, and one account tapping twice once", async () => {
    const mac = await ownedMac();
    const contested = await invite(mac);
    const rivals = [await account(), await account()];
    const attempts = await Promise.all(rivals.map((rival) => claim(mac.hostID, rival.access, contested.invitation)));
    expect(attempts.map((attempt) => attempt.status).sort()).toEqual([200, 409]);
    await expect(attempts.find((attempt) => attempt.status === 409)?.json())
      .resolves.toMatchObject({ error: { code: "invitationClaimed" } });
    const winner = rivals[attempts.findIndex((attempt) => attempt.status === 200)];
    expect(await boundAccounts(mac.hostID, contested.personID)).toEqual([winner?.accountID]);

    const tapped = await invite(mac);
    const person = await account();
    const taps = await Promise.all([1, 2].map(() => claim(mac.hostID, person.access, tapped.invitation)));
    expect(taps.map((tap) => tap.status)).toEqual([200, 200]);
    expect(await boundAccounts(mac.hostID, tapped.personID)).toEqual([person.accountID]);
  });

  it("bounds the people with accounts on one Mac, and the Macs one account is a person on", async () => {
    const now = Math.floor(Date.now() / 1000);
    const crowded = await ownedMac();
    const seated = Array.from({ length: 64 }, () => `acct_member-${crypto.randomUUID()}`);
    await testEnv.DB.batch(seated.flatMap((accountID) => [
      testEnv.DB.prepare("INSERT INTO accounts (id, created_at, updated_at) VALUES (?, ?, ?)").bind(accountID, now, now),
      testEnv.DB.prepare(
        "INSERT INTO member_bindings (host_id, person_id, account_id, member_id, created_at) VALUES (?, ?, ?, ?, ?)",
      ).bind(crowded.hostID, crypto.randomUUID(), accountID, `wm_${accountID}`, now),
    ]));
    const late = await invite(crowded);
    const full = await claim(crowded.hostID, (await account()).access, late.invitation);
    expect(full.status).toBe(429);
    await expect(full.json()).resolves.toMatchObject({ error: { code: "memberLimit" } });
    // The refused claim spent nothing.
    const unspent = await testEnv.DB.prepare("SELECT claimed_at FROM member_invitations WHERE digest = ?")
      .bind(await sha256Hex(late.invitation)).first();
    expect(unspent).toEqual({ claimed_at: null });

    const busy = await account();
    const owner = await account();
    await testEnv.DB.batch(Array.from({ length: 64 }, () => crypto.randomUUID()).flatMap((hostID) => [
      testEnv.DB.prepare("INSERT INTO hosts (id, account_id, display_name, created_at, updated_at) VALUES (?, ?, ?, ?, ?)")
        .bind(hostID, owner.accountID, "Seeded Mac", now, now),
      testEnv.DB.prepare(
        "INSERT INTO member_bindings (host_id, person_id, account_id, member_id, created_at) VALUES (?, ?, ?, ?, ?)",
      ).bind(hostID, crypto.randomUUID(), busy.accountID, `wm_${hostID}`, now),
    ]));
    const another = await ownedMac();
    const refused = await claim(another.hostID, busy.access, (await invite(another)).invitation);
    expect(refused.status).toBe(429);
    await expect(refused.json()).resolves.toMatchObject({ error: { code: "membershipLimit" } });
  });
});

describe("the Macs an account is a person on", () => {
  it("lists the account's memberships on live Macs, oldest first", async () => {
    const first = await ownedMac("First Mac");
    const second = await ownedMac("Second Mac");
    const person = await account();
    const one = await invite(first);
    const two = await invite(second);
    expect((await claim(second.hostID, person.access, two.invitation)).status).toBe(200);
    expect((await claim(first.hostID, person.access, one.invitation)).status).toBe(200);
    await testEnv.DB.prepare("UPDATE member_bindings SET created_at = created_at - 60 WHERE host_id = ?")
      .bind(first.hostID).run();

    const listed = await request("GET", "/v1/memberships", person.access);
    expect(listed.status).toBe(200);
    await expect(listed.json()).resolves.toEqual({
      memberships: [
        { hostID: first.hostID, displayName: "First Mac", personID: one.personID },
        { hostID: second.hostID, displayName: "Second Mac", personID: two.personID },
      ],
    });
    expect((await request("DELETE", `/v1/hosts/${second.hostID}`, second.owner.access)).status).toBe(204);
    await expect((await request("GET", "/v1/memberships", person.access)).json()).resolves.toEqual({
      memberships: [{ hostID: first.hostID, displayName: "First Mac", personID: one.personID }],
    });
    await expect((await request("GET", "/v1/memberships", (await account()).access)).json())
      .resolves.toEqual({ memberships: [] });
    const installation = await request("GET", "/v1/memberships", (await accountlessMac()).session);
    expect(installation.status).toBe(403);
    await expect(installation.json()).resolves.toMatchObject({ error: { code: "accountRequired" } });
    expect((await request("GET", "/v1/memberships")).status).toBe(401);
  });
});

describe("a member's devices", () => {
  it("issues a member's device a credential held by the member and stamped with the Mac's owner", async () => {
    const mac = await ownedMac();
    const person = await member(mac);
    const phone = await device(mac, person.access);
    expect(await credentialStamp(phone.credential)).toEqual({
      account_id: mac.owner.accountID,
      holder_account_id: person.accountID,
    });
    await expect(authorizeRendezvousCredential(phone.credential, "device", testEnv)).resolves.toMatchObject({
      kind: "device", accountID: mac.owner.accountID, hostID: mac.hostID, deviceID: phone.deviceID,
    });
    // Asking again for the same device replaces only its own credential.
    const renewed = await device(mac, person.access, phone.deviceID);
    await expect(authorizeRendezvousCredential(phone.credential, "device", testEnv)).rejects.toMatchObject({ status: 401 });
    await expect(authorizeRendezvousCredential(renewed.credential, "device", testEnv))
      .resolves.toMatchObject({ deviceID: phone.deviceID });

    const stranger = await request("POST", `/v1/hosts/${mac.hostID}/devices`, (await account()).access,
      { deviceID: crypto.randomUUID() });
    expect(stranger.status).toBe(404);
    await expect(stranger.json()).resolves.toMatchObject({ error: { code: "hostNotFound" } });
  });

  it("never displaces the owner's device, one the Mac paired, or another member's", async () => {
    const mac = await ownedMac();
    const person = await member(mac);
    const other = await member(mac);
    const ownerPhone = await device(mac, mac.owner.access);
    const paired = await device(mac, mac.hostCredential);
    const otherPhone = await device(mac, other.access);
    for (const held of [ownerPhone, paired, otherPhone]) {
      const refused = await request("POST", `/v1/hosts/${mac.hostID}/devices`, person.access, { deviceID: held.deviceID });
      expect(refused.status).toBe(409);
      await expect(refused.json()).resolves.toMatchObject({ error: { code: "deviceTaken" } });
      await expect(authorizeRendezvousCredential(held.credential, "device", testEnv))
        .resolves.toMatchObject({ deviceID: held.deviceID });
    }

    // The owner and the Mac issue as before, replacing whatever holds a device id.
    const ownerReplacement = await device(mac, mac.owner.access, otherPhone.deviceID);
    await expect(authorizeRendezvousCredential(otherPhone.credential, "device", testEnv)).rejects.toMatchObject({ status: 401 });
    expect(await credentialStamp(ownerReplacement.credential))
      .toEqual({ account_id: mac.owner.accountID, holder_account_id: mac.owner.accountID });
    const macReplacement = await device(mac, mac.hostCredential, ownerPhone.deviceID);
    await expect(authorizeRendezvousCredential(ownerPhone.credential, "device", testEnv)).rejects.toMatchObject({ status: 401 });
    expect(await credentialStamp(macReplacement.credential))
      .toEqual({ account_id: mac.owner.accountID, holder_account_id: null });
  });

  it("bounds a member to four devices on a Mac, inside the Mac's own device limit", async () => {
    const mac = await ownedMac();
    const person = await member(mac);
    const phones: string[] = [];
    for (let index = 0; index < 4; index += 1) phones.push((await device(mac, person.access)).deviceID);
    const refused = await request("POST", `/v1/hosts/${mac.hostID}/devices`, person.access, { deviceID: crypto.randomUUID() });
    expect(refused.status).toBe(429);
    await expect(refused.json()).resolves.toMatchObject({ error: { code: "memberDeviceLimit" } });
    // Renewing one of the four is not a fifth.
    await device(mac, person.access, phones[0] as string);

    // An accountless Mac's eight devices bind its members too.
    const accountless = await accountlessMac();
    for (let index = 0; index < 8; index += 1) await device(accountless, accountless.hostCredential);
    const guest = await member(accountless);
    const full = await request("POST", `/v1/hosts/${accountless.hostID}/devices`, guest.access, { deviceID: crypto.randomUUID() });
    expect(full.status).toBe(429);
    await expect(full.json()).resolves.toMatchObject({ error: { code: "deviceLimit" } });
  });

  it("lets a member sign out a device it holds, and nothing else on the Mac", async () => {
    const mac = await ownedMac();
    const person = await member(mac);
    const phone = await device(mac, person.access);
    await registerPush(phone.credential);
    const ownerPhone = await device(mac, mac.owner.access);
    const ownerPath = `/v1/hosts/${mac.hostID}/devices/${ownerPhone.deviceID}`;
    const refused = await request("DELETE", ownerPath, person.access);
    expect(refused.status).toBe(404);
    await expect(refused.json()).resolves.toMatchObject({ error: { code: "deviceNotFound" } });
    await expect(authorizeRendezvousCredential(ownerPhone.credential, "device", testEnv))
      .resolves.toMatchObject({ deviceID: ownerPhone.deviceID });

    const phonePath = `/v1/hosts/${mac.hostID}/devices/${phone.deviceID}`;
    expect((await request("DELETE", phonePath, person.access)).status).toBe(204);
    await expect(authorizeRendezvousCredential(phone.credential, "device", testEnv)).rejects.toMatchObject({ status: 401 });
    expect(await pushRevoked(mac.hostID)).toEqual({ [phone.deviceID]: true });
    expect((await request("DELETE", phonePath, person.access)).status).toBe(404);
    const stranger = await request("DELETE", ownerPath, (await account()).access);
    expect(stranger.status).toBe(404);
    await expect(stranger.json()).resolves.toMatchObject({ error: { code: "hostNotFound" } });
  });
});

describe("a member's device claiming the Mac", () => {
  it("issues a one-use claim that only that Mac redeems, for the person and an identifier of its own", async () => {
    const mac = await ownedMac();
    const person = await member(mac);
    const phoneID = crypto.randomUUID();
    const issue = (access: string, target: Mac = mac) =>
      request("POST", `/v1/hosts/${target.hostID}/member-claims`, access, { deviceID: phoneID });
    const redeem = (credential: string, body: object, hostID = mac.hostID) =>
      request("POST", `/v1/hosts/${hostID}/member-claims/redeem`, credential, body);
    // Only an account that is one of the Mac's people asks; its owner is not one of them.
    expect((await issue((await account()).access)).status).toBe(404);
    expect((await issue(mac.owner.access)).status).toBe(404);
    expect((await issue((await accountlessMac()).session)).status).toBe(403);
    expect((await request("POST", `/v1/hosts/${mac.hostID}/member-claims`, person.access, {})).status).toBe(400);

    const issued = await issue(person.access);
    expect(issued.status).toBe(201);
    const { claim: memberClaim, expiresAt } = await issued.json<{ claim: string; expiresAt: number }>();
    expect(memberClaim).toMatch(/^th_member_[A-Za-z0-9_-]{43}$/u);
    expect(expiresAt - Date.now()).toBeLessThanOrEqual(120_000);

    const other = await ownedMac();
    expect((await redeem(person.access, { claim: memberClaim, deviceID: phoneID })).status).toBe(401);
    expect((await redeem(other.hostCredential, { claim: memberClaim, deviceID: phoneID })).status).toBe(403);
    expect((await redeem(other.hostCredential, { claim: memberClaim, deviceID: phoneID }, other.hostID)).status).toBe(404);
    expect((await redeem(mac.hostCredential, { claim: memberClaim, deviceID: crypto.randomUUID() })).status).toBe(404);
    expect((await redeem(mac.hostCredential, { claim: "th_member_short", deviceID: phoneID })).status).toBe(400);
    const redeemed = await redeem(mac.hostCredential, { claim: memberClaim, deviceID: phoneID });
    expect(redeemed.status).toBe(200);
    const answer = await redeemed.json<{ member: string }>();
    const memberID = await expectedMemberID(mac.hostID, person.accountID);
    expect(answer).toEqual({ hostID: mac.hostID, deviceID: phoneID, personID: person.personID, member: memberID });
    expect(memberID).toMatch(/^wm_[A-Za-z0-9_-]{43}$/u);
    const again = await redeem(mac.hostCredential, { claim: memberClaim, deviceID: phoneID });
    expect(again.status).toBe(404);
    await expect(again.json()).resolves.toMatchObject({ error: { code: "claimInvalid" } });

    // The identifier is stable for this Mac and account, and another Mac sees someone else.
    const next = (await (await issue(person.access)).json<{ claim: string }>()).claim;
    await expect((await redeem(mac.hostCredential, { claim: next, deviceID: phoneID })).json())
      .resolves.toMatchObject({ member: memberID });
    const elsewhere = await ownedMac();
    expect((await claim(elsewhere.hostID, person.access, (await invite(elsewhere)).invitation)).status).toBe(200);
    const there = (await (await issue(person.access, elsewhere)).json<{ claim: string }>()).claim;
    const seenThere = await (await redeem(elsewhere.hostCredential, { claim: there, deviceID: phoneID }, elsewhere.hostID))
      .json<{ member: string }>();
    expect(seenThere.member).toMatch(/^wm_[A-Za-z0-9_-]{43}$/u);
    expect(seenThere.member).not.toBe(memberID);
  });

  it("refuses a claim once it runs out, and once the person is no longer bound", async () => {
    const mac = await ownedMac();
    const person = await member(mac);
    const phoneID = crypto.randomUUID();
    const claimFor = async () => (await (await request("POST", `/v1/hosts/${mac.hostID}/member-claims`,
      person.access, { deviceID: phoneID })).json<{ claim: string }>()).claim;
    const redeem = (memberClaim: string) => request("POST", `/v1/hosts/${mac.hostID}/member-claims/redeem`,
      mac.hostCredential, { claim: memberClaim, deviceID: phoneID });

    const expired = await claimFor();
    await testEnv.DB.prepare("UPDATE member_claims SET expires_at = ? WHERE digest = ?")
      .bind(Math.floor(Date.now() / 1000) - 1, await sha256Hex(expired)).run();
    expect((await redeem(expired)).status).toBe(404);

    // However the binding went, a claim issued under it is refused and stays unspent.
    const unbound = await claimFor();
    await testEnv.DB.prepare("DELETE FROM member_bindings WHERE host_id = ?").bind(mac.hostID).run();
    expect((await redeem(unbound)).status).toBe(404);
    const unspent = await testEnv.DB.prepare("SELECT redeemed_at FROM member_claims WHERE digest = ?")
      .bind(await sha256Hex(unbound)).first();
    expect(unspent).toEqual({ redeemed_at: null });
    const withdrawn = await member(mac);
    const pending = (await (await request("POST", `/v1/hosts/${mac.hostID}/member-claims`, withdrawn.access,
      { deviceID: phoneID })).json<{ claim: string }>()).claim;
    expect((await request("DELETE", `/v1/hosts/${mac.hostID}/members/${withdrawn.personID}`, mac.hostCredential))
      .status).toBe(204);
    expect((await redeem(pending)).status).toBe(404);
  });

  it("bounds the claims outstanding for one Mac", async () => {
    const mac = await ownedMac();
    const person = await member(mac);
    for (let index = 0; index < 16; index += 1) {
      expect((await request("POST", `/v1/hosts/${mac.hostID}/member-claims`, person.access,
        { deviceID: crypto.randomUUID() })).status).toBe(201);
    }
    const refused = await request("POST", `/v1/hosts/${mac.hostID}/member-claims`, person.access,
      { deviceID: crypto.randomUUID() });
    expect(refused.status).toBe(429);
    await expect(refused.json()).resolves.toMatchObject({ error: { code: "claimLimit" } });
  });
});

describe("what a Mac reads of its people", () => {
  it("lists the bound people with their member identifiers and the invitations still open", async () => {
    const mac = await ownedMac();
    const person = await member(mac);
    const pending = await invite(mac);
    const path = `/v1/hosts/${mac.hostID}/members`;
    expect((await request("GET", path, mac.owner.access)).status).toBe(401);
    expect((await request("GET", path, (await ownedMac()).hostCredential)).status).toBe(403);

    const listed = await request("GET", path, mac.hostCredential);
    expect(listed.status).toBe(200);
    const text = await listed.text();
    const binding = await testEnv.DB.prepare("SELECT created_at FROM member_bindings WHERE host_id = ?")
      .bind(mac.hostID).first<{ created_at: number }>();
    const invited = await testEnv.DB.prepare(
      "SELECT expires_at FROM member_invitations WHERE host_id = ? AND claimed_at IS NULL",
    ).bind(mac.hostID).first<{ expires_at: number }>();
    expect(JSON.parse(text)).toEqual({
      members: [{
        personID: person.personID,
        member: await expectedMemberID(mac.hostID, person.accountID),
        boundAt: (binding?.created_at ?? 0) * 1000,
      }],
      invitations: [{ personID: pending.personID, expiresAt: (invited?.expires_at ?? 0) * 1000 }],
    });
    // The Mac never learns the account behind a person.
    expect(text).not.toContain(person.accountID);
  });
});

describe("a Mac withdrawing one of its people", () => {
  it("ends the binding, the invitations, the unused claims and every device the account holds there", async () => {
    const mac = await ownedMac();
    const person = await member(mac);
    const phone = await device(mac, person.access);
    const tablet = await device(mac, person.access);
    const ownerPhone = await device(mac, mac.owner.access);
    for (const held of [phone, tablet, ownerPhone]) await registerPush(held.credential);
    const unused = (await (await request("POST", `/v1/hosts/${mac.hostID}/member-claims`, person.access,
      { deviceID: phone.deviceID })).json<{ claim: string }>()).claim;
    const socket = await deviceSocket(phone.credential);
    const disconnected = nextEnvelope(socket);

    const path = `/v1/hosts/${mac.hostID}/members/${person.personID}`;
    expect((await request("DELETE", path, mac.owner.access)).status).toBe(401);
    expect((await request("DELETE", path, (await ownedMac()).hostCredential)).status).toBe(403);
    expect((await request("DELETE", `/v1/hosts/${mac.hostID}/members/ada`, mac.hostCredential)).status).toBe(400);
    expect((await request("DELETE", path, mac.hostCredential)).status).toBe(204);

    await expect(disconnected).resolves.toMatchObject({ kind: "failure", errorCode: "credentialRevoked" });
    for (const held of [phone, tablet]) {
      await expect(authorizeRendezvousCredential(held.credential, "device", testEnv)).rejects.toMatchObject({ status: 401 });
    }
    await expect(authorizeRendezvousCredential(ownerPhone.credential, "device", testEnv))
      .resolves.toMatchObject({ deviceID: ownerPhone.deviceID });
    expect(await pushRevoked(mac.hostID)).toEqual({
      [phone.deviceID]: true, [tablet.deviceID]: true, [ownerPhone.deviceID]: false,
    });
    expect(await boundAccounts(mac.hostID, person.personID)).toEqual([]);
    const leftovers = await testEnv.DB.prepare(
      "SELECT (SELECT COUNT(*) FROM member_invitations WHERE host_id = ?) AS invitations, "
        + "(SELECT COUNT(*) FROM member_claims WHERE host_id = ?) AS claims",
    ).bind(mac.hostID, mac.hostID).first();
    expect(leftovers).toEqual({ invitations: 0, claims: 0 });
    expect((await request("POST", `/v1/hosts/${mac.hostID}/member-claims/redeem`, mac.hostCredential,
      { claim: unused, deviceID: phone.deviceID })).status).toBe(404);
    await expect((await request("GET", "/v1/memberships", person.access)).json()).resolves.toEqual({ memberships: [] });
    expect((await request("POST", `/v1/hosts/${mac.hostID}/member-claims`, person.access,
      { deviceID: phone.deviceID })).status).toBe(404);
    expect((await request("POST", `/v1/hosts/${mac.hostID}/devices`, person.access,
      { deviceID: phone.deviceID })).status).toBe(404);
    expect((await request("DELETE", path, mac.hostCredential)).status).toBe(204);
  });

  it("withdraws an invitation nobody claimed", async () => {
    const mac = await ownedMac();
    const { personID, invitation } = await invite(mac);
    expect((await request("DELETE", `/v1/hosts/${mac.hostID}/members/${personID}`, mac.hostCredential)).status).toBe(204);
    await expect((await request("GET", `/v1/hosts/${mac.hostID}/members`, mac.hostCredential)).json())
      .resolves.toEqual({ members: [], invitations: [] });
    expect((await claim(mac.hostID, (await account()).access, invitation)).status).toBe(404);
  });
});

describe("a member's account ending", () => {
  it("removes its bindings and ends what its devices hold on other people's Macs", async () => {
    const mac = await ownedMac();
    const subject = `apple-subject-${crypto.randomUUID()}`;
    const accountID = await accountIDForAppleSubject(subject);
    const now = Math.floor(Date.now() / 1000);
    await testEnv.DB.prepare("INSERT INTO accounts (id, created_at, updated_at) VALUES (?, ?, ?)")
      .bind(accountID, now, now).run();
    const person = { accountID, access: await signAccessToken(accountID, testEnv) };
    const { personID, invitation } = await invite(mac);
    expect((await claim(mac.hostID, person.access, invitation)).status).toBe(200);
    const phone = await device(mac, person.access);
    const ownerPhone = await device(mac, mac.owner.access);
    for (const held of [phone, ownerPhone]) await registerPush(held.credential);
    const socket = await deviceSocket(phone.credential);
    const disconnected = nextEnvelope(socket);

    await processAppleAccountEvent("account-deleted", subject, testEnv);

    await expect(disconnected).resolves.toMatchObject({ kind: "failure", errorCode: "credentialRevoked" });
    expect(await boundAccounts(mac.hostID, personID)).toEqual([]);
    await expect(authorizeRendezvousCredential(phone.credential, "device", testEnv)).rejects.toMatchObject({ status: 401 });
    await expect(authorizeRendezvousCredential(ownerPhone.credential, "device", testEnv))
      .resolves.toMatchObject({ deviceID: ownerPhone.deviceID });
    expect(await pushRevoked(mac.hostID)).toEqual({ [phone.deviceID]: true, [ownerPhone.deviceID]: false });
    await expect((await request("GET", `/v1/hosts/${mac.hostID}/members`, mac.hostCredential)).json())
      .resolves.toEqual({ members: [], invitations: [] });
    // The spent invitation stays spent for whoever taps it next.
    expect((await claim(mac.hostID, (await account()).access, invitation)).status).toBe(409);
  });
});

describe("a Mac leaving its owner's account", () => {
  it("ends the owner's signed-in devices and keeps its members'", async () => {
    const mac = await accountlessMac();
    const owner = await account();
    expect((await request("POST", `/v1/hosts/${mac.hostID}/owner`, owner.access,
      { installationSecret: mac.secret })).status).toBe(200);
    const person = await member(mac);
    const memberPhone = await device(mac, person.access);
    const ownerPhone = await device(mac, owner.access);
    for (const held of [memberPhone, ownerPhone]) await registerPush(held.credential);
    expect(await credentialStamp(memberPhone.credential))
      .toEqual({ account_id: owner.accountID, holder_account_id: person.accountID });

    expect((await request("DELETE", `/v1/hosts/${mac.hostID}/owner`, mac.session)).status).toBe(204);

    await expect(authorizeRendezvousCredential(ownerPhone.credential, "device", testEnv)).rejects.toMatchObject({ status: 401 });
    await expect(authorizeRendezvousCredential(memberPhone.credential, "device", testEnv))
      .resolves.toMatchObject({ accountID: `anon_${mac.hostID}`, deviceID: memberPhone.deviceID });
    expect(await pushRevoked(mac.hostID)).toEqual({ [memberPhone.deviceID]: false, [ownerPhone.deviceID]: true });
    const memberPush = await testEnv.DB.prepare("SELECT account_id FROM push_registrations WHERE device_id = ?")
      .bind(memberPhone.deviceID).first();
    expect(memberPush).toEqual({ account_id: `anon_${mac.hostID}` });
    // The person is still the Mac's, so a claim still reaches it.
    const memberClaim = (await (await request("POST", `/v1/hosts/${mac.hostID}/member-claims`, person.access,
      { deviceID: memberPhone.deviceID })).json<{ claim: string }>()).claim;
    expect((await request("POST", `/v1/hosts/${mac.hostID}/member-claims/redeem`, mac.hostCredential,
      { claim: memberClaim, deviceID: memberPhone.deviceID })).status).toBe(200);
  });
});

describe("the daily cleanup", () => {
  it("deletes expired invitations and spent or expired claims, and keeps the rest", async () => {
    const mac = await ownedMac();
    const person = await member(mac);
    const open = await invite(mac);
    const stale = await invite(mac);
    const issue = async () => (await (await request("POST", `/v1/hosts/${mac.hostID}/member-claims`, person.access,
      { deviceID: crypto.randomUUID() })).json<{ claim: string }>()).claim;
    const [live, spent, lapsed] = [await issue(), await issue(), await issue()];
    const past = Math.floor(Date.now() / 1000) - 1;
    await testEnv.DB.batch([
      testEnv.DB.prepare("UPDATE member_invitations SET expires_at = ? WHERE digest = ?")
        .bind(past, await sha256Hex(stale.invitation)),
      testEnv.DB.prepare("UPDATE member_claims SET redeemed_at = ? WHERE digest = ?").bind(past, await sha256Hex(spent)),
      testEnv.DB.prepare("UPDATE member_claims SET expires_at = ? WHERE digest = ?").bind(past, await sha256Hex(lapsed)),
      // No failure summary is due, so the run makes no outbound request.
      testEnv.DB.prepare("DELETE FROM service_failure_alerts"),
    ]);

    await worker.scheduled({ cron: "17 3 * * *" } as ScheduledController, testEnv);

    const invitations = await testEnv.DB.prepare(
      "SELECT digest FROM member_invitations WHERE host_id = ? AND claimed_at IS NULL",
    ).bind(mac.hostID).all<{ digest: string }>();
    expect(invitations.results).toEqual([{ digest: await sha256Hex(open.invitation) }]);
    const claimed = await testEnv.DB.prepare(
      "SELECT COUNT(*) AS count FROM member_invitations WHERE host_id = ? AND claimed_at IS NOT NULL",
    ).bind(mac.hostID).first();
    expect(claimed).toEqual({ count: 1 });
    const claims = await testEnv.DB.prepare("SELECT digest FROM member_claims WHERE host_id = ?")
      .bind(mac.hostID).all<{ digest: string }>();
    expect(claims.results).toEqual([{ digest: await sha256Hex(live) }]);
  });
});

async function ownedMac(displayName = "Studio Mac"): Promise<Mac & { owner: Account }> {
  const owner = await account();
  const hostID = crypto.randomUUID();
  const enrolled = await request("POST", "/v1/hosts", owner.access, { hostID, displayName });
  expect(enrolled.status).toBe(201);
  return { hostID, owner, hostCredential: (await enrolled.json<{ credential: string }>()).credential };
}

async function accountlessMac(): Promise<Mac & { secret: string; session: string }> {
  const hostID = crypto.randomUUID();
  const secret = installationSecret();
  const signedIn = await request("POST", "/v1/auth/anonymous-host", undefined,
    { invitation: await pilotInvitation(), hostID, installationSecret: secret });
  expect(signedIn.status).toBe(200);
  const session = (await signedIn.json<{ accessToken: string }>()).accessToken;
  const enrolled = await request("POST", "/v1/hosts", session, { hostID, displayName: "Test Mac" });
  expect(enrolled.status).toBe(201);
  return { hostID, secret, session, hostCredential: (await enrolled.json<{ credential: string }>()).credential };
}

async function account(): Promise<Account> {
  const accountID = `acct_member-${crypto.randomUUID()}`;
  const now = Math.floor(Date.now() / 1000);
  await testEnv.DB.prepare("INSERT INTO accounts (id, created_at, updated_at) VALUES (?, ?, ?)")
    .bind(accountID, now, now).run();
  return { accountID, access: await signAccessToken(accountID, testEnv) };
}

async function invite(mac: Mac, personID: string = crypto.randomUUID()): Promise<{ personID: string; invitation: string }> {
  const issued = await request("POST", `/v1/hosts/${mac.hostID}/member-invitations`, mac.hostCredential, { personID });
  expect(issued.status).toBe(201);
  return { personID, invitation: (await issued.json<{ invitation: string }>()).invitation };
}

function claim(hostID: string, access: string, invitation: string): Promise<Response> {
  return request("POST", `/v1/hosts/${hostID}/member-invitations/claim`, access, { invitation });
}

/// A new account that claimed a new invitation on the Mac.
async function member(mac: Mac): Promise<Account & { personID: string }> {
  const person = await account();
  const { personID, invitation } = await invite(mac);
  expect((await claim(mac.hostID, person.access, invitation)).status).toBe(200);
  return { ...person, personID };
}

async function device(
  mac: Mac,
  bearer: string,
  deviceID: string = crypto.randomUUID(),
): Promise<{ deviceID: string; credential: string }> {
  const issued = await request("POST", `/v1/hosts/${mac.hostID}/devices`, bearer, { deviceID });
  expect(issued.status).toBe(201);
  return { deviceID, credential: (await issued.json<{ credential: string }>()).credential };
}

async function registerPush(credential: string): Promise<void> {
  const registered = await request("POST", "/v1/push/registrations", credential,
    { deviceToken: crypto.randomUUID().replaceAll("-", ""), environment: "sandbox" });
  expect(registered.status).toBe(201);
}

async function credentialStamp(credential: string): Promise<Record<string, unknown> | null> {
  return testEnv.DB.prepare("SELECT account_id, holder_account_id FROM rendezvous_credentials WHERE digest = ?")
    .bind(await sha256Hex(credential)).first();
}

/// Each device's latest push registration on the Mac, and whether it is revoked.
async function pushRevoked(hostID: string): Promise<Record<string, boolean>> {
  const rows = await testEnv.DB.prepare(
    "SELECT device_id, revoked_at FROM push_registrations WHERE host_id = ? ORDER BY created_at",
  ).bind(hostID).all<{ device_id: string; revoked_at: number | null }>();
  return Object.fromEntries(rows.results.map((row) => [row.device_id, row.revoked_at !== null]));
}

async function boundAccounts(hostID: string, personID: string): Promise<string[]> {
  const rows = await testEnv.DB.prepare(
    "SELECT account_id FROM member_bindings WHERE host_id = ? AND person_id = ?",
  ).bind(hostID, personID).all<{ account_id: string }>();
  return rows.results.map((row) => row.account_id);
}

/// The documented derivation, computed independently: HMAC-SHA256 under a key derived from the
/// session signing secret with its own label, over the host id and the account id.
async function expectedMemberID(hostID: string, accountID: string): Promise<string> {
  const encoder = new TextEncoder();
  const material = await crypto.subtle.digest("SHA-256",
    encoder.encode(`threading-workroom-member-v1:${testEnv.SESSION_SIGNING_SECRET}`));
  const key = await crypto.subtle.importKey("raw", material, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const signature = new Uint8Array(await crypto.subtle.sign("HMAC", key, encoder.encode(`${hostID}\n${accountID}`)));
  return `wm_${btoa(String.fromCharCode(...signature)).replace(/\+/gu, "-").replace(/\//gu, "_").replace(/=/gu, "")}`;
}

async function deviceSocket(credential: string): Promise<WebSocket> {
  const upgrade = await worker.fetch(new Request("https://service.test/v1/rendezvous/device", {
    headers: {
      Authorization: `Bearer ${credential}`,
      Upgrade: "websocket",
      "X-Threading-Rendezvous-Version": "1",
      "CF-Connecting-IP": `test-${crypto.randomUUID()}`,
    },
  }), testEnv);
  if (!upgrade.webSocket) throw new Error("Expected device WebSocket");
  upgrade.webSocket.accept();
  return upgrade.webSocket;
}

function nextEnvelope(socket: WebSocket): Promise<Envelope> {
  return new Promise((resolve, reject) => {
    socket.addEventListener("message", (event) => {
      try {
        if (typeof event.data === "string" || event.data instanceof ArrayBuffer) {
          resolve(parseEnvelope(event.data));
        } else {
          reject(new Error("Unexpected WebSocket payload"));
        }
      } catch (error) {
        reject(error);
      }
    }, { once: true });
  });
}

async function pilotInvitation(): Promise<string> {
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

/// Each request from its own source, so the per-source limit never decides a test.
async function request(method: string, path: string, bearer?: string, body?: object): Promise<Response> {
  return worker.fetch(new Request(`https://service.test${path}`, {
    method,
    headers: {
      "CF-Connecting-IP": `test-${crypto.randomUUID()}`,
      ...(body ? { "Content-Type": "application/json" } : {}),
      ...(bearer ? { Authorization: `Bearer ${bearer}` } : {}),
    },
    ...(body ? { body: JSON.stringify(body) } : {}),
  }), testEnv);
}
