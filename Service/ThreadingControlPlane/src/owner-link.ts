import type { Env } from "./environment";
import { HttpError } from "./environment";
import { hostIDPattern, secretPattern } from "./anonymous-auth";
import { authenticateAccess } from "./auth";
import { randomToken, sha256Hex } from "./crypto";
import {
  authorizeRendezvousCredential,
  disconnectHost,
  maximumHostsPerAccount,
  maximumStoredHostsPerAccount,
} from "./enrollment";
import { assertExactKeys, bearerToken, json, readJSON } from "./http";
import { validateIdentifier } from "./protocol";

// A Mac starts accountless: its installation secret is a synthetic `anon_<hostID>` account that
// owns exactly that host (anonymous-auth.ts). Linking it to its owner's account moves the host —
// and everything stamped with the host's owner, its credentials and push registrations — to that
// account, once. The device limit follows (8 for an accountless Mac, 64 for an account's), and so
// does the TURN budget, which is the owner's. The installation secret keeps working for the Mac's
// own host operations (`hostAuthority` in enrollment.ts), so the Mac never holds the owner's
// session.
//
// Linking needs both proofs in one request: the owner's session as the bearer and the Mac's
// installation secret in the body. Neither alone can move a Mac, and a Mac linked to one account
// is never moved to another; it is unlinked first, by the owner or by the Mac.

const maximumListedHosts = maximumHostsPerAccount;
const claimLifetimeSeconds = 2 * 60;
const claimPattern = /^th_claim_[A-Za-z0-9_-]{43}$/u;
const linkCodeLifetimeSeconds = 5 * 60;
const linkCodePattern = /^th_link_[A-Za-z0-9_-]{43}$/u;

interface IdentityRow {
  secret_digest: string;
  linked_account_id: string | null;
}

export async function linkHostOwner(request: Request, env: Env, hostID: string): Promise<Response> {
  const principal = await authenticateAccess(request, env);
  if (isAccountless(principal.accountID)) {
    throw new HttpError(403, "ownerAccountRequired", "Sign in to link this Mac to your account");
  }
  const body = await readJSON(request, 1024);
  const proof = linkProof(body);
  if (!hostIDPattern.test(hostID)) throw new HttpError(400, "invalidRequest", "Installation identity is invalid");
  const owner = principal.accountID;
  const accountless = `anon_${hostID}`;
  const digest = await sha256Hex(proof.value);
  const identity = await env.DB.prepare(
    "SELECT secret_digest, linked_account_id FROM anonymous_host_identities "
      + "WHERE account_id = ? AND host_id = ?",
  ).bind(accountless, hostID).first<IdentityRow>();
  // A missing identity and a wrong secret are one answer, so the route says nothing about which
  // Macs exist. A link code is checked inside the transaction, where it is also spent.
  if (!identity || (proof.kind === "secret" && identity.secret_digest !== digest)) {
    throw new HttpError(401, "unauthorized", "Installation credential is invalid");
  }
  if (identity.linked_account_id === owner) return linked(hostID, owner);
  if (identity.linked_account_id !== null) {
    throw new HttpError(409, "hostLinked", "This Mac is linked to another account");
  }

  const now = Math.floor(Date.now() / 1000);
  const proven = proof.kind === "secret"
    ? "EXISTS (SELECT 1 FROM anonymous_host_identities WHERE account_id = ? AND secret_digest = ?)"
    : "EXISTS (SELECT 1 FROM host_link_codes WHERE host_id = ? AND digest = ? "
      + "AND redeemed_at IS NULL AND expires_at > ?)";
  const provenBindings = proof.kind === "secret" ? [accountless, digest] : [hostID, digest, now];
  // One transaction. The host moves only with its proof and within the owner's host limits;
  // every later statement is conditioned on that move, so a refused move changes nothing at all
  // and a link code is spent only by the move it made.
  const ownedByOwner = "EXISTS (SELECT 1 FROM hosts WHERE id = ? AND account_id = ?)";
  const statements = [
    env.DB.prepare(
      "UPDATE hosts SET account_id = ?, updated_at = ? "
        + "WHERE id = ? AND account_id = ? AND revoked_at IS NULL "
        + "AND (SELECT COUNT(*) FROM hosts WHERE account_id = ? AND revoked_at IS NULL) < ? "
        + `AND (SELECT COUNT(*) FROM hosts WHERE account_id = ?) < ? AND ${proven}`,
    ).bind(owner, now, hostID, accountless, owner, maximumHostsPerAccount, owner,
      maximumStoredHostsPerAccount, ...provenBindings),
    env.DB.prepare(
      "UPDATE anonymous_host_identities SET linked_account_id = ? "
        + `WHERE account_id = ? AND linked_account_id IS NULL AND ${ownedByOwner}`,
    ).bind(owner, accountless, hostID, owner),
    env.DB.prepare(
      `UPDATE rendezvous_credentials SET account_id = ? WHERE host_id = ? AND account_id = ? AND ${ownedByOwner}`,
    ).bind(owner, hostID, accountless, hostID, owner),
    env.DB.prepare(
      "UPDATE push_registrations SET account_id = ?, updated_at = ? "
        + `WHERE host_id = ? AND account_id = ? AND ${ownedByOwner}`,
    ).bind(owner, now, hostID, accountless, hostID, owner),
  ];
  if (proof.kind === "code") {
    statements.push(env.DB.prepare(
      "UPDATE host_link_codes SET redeemed_at = ? "
        + `WHERE host_id = ? AND digest = ? AND redeemed_at IS NULL AND ${ownedByOwner}`,
    ).bind(now, hostID, digest, hostID, owner));
  }
  const results = await env.DB.batch(statements);
  if (results[0]?.meta.changes !== 1) {
    const host = await env.DB.prepare("SELECT account_id, revoked_at FROM hosts WHERE id = ?")
      .bind(hostID).first<{ account_id: string; revoked_at: number | null }>();
    // The same owner linking twice at once: the other request moved it.
    if (host?.account_id === owner) return linked(hostID, owner);
    if (!host || host.revoked_at !== null) {
      throw new HttpError(409, "hostNotEnrolled", "This Mac has not enrolled with the hosted service");
    }
    if (host.account_id !== accountless) {
      throw new HttpError(409, "hostLinked", "This Mac is linked to another account");
    }
    if (proof.kind === "code") {
      const usable = await env.DB.prepare(
        "SELECT 1 AS found FROM host_link_codes WHERE host_id = ? AND digest = ? "
          + "AND redeemed_at IS NULL AND expires_at > ?",
      ).bind(hostID, digest, now).first<{ found: number }>();
      if (!usable) throw new HttpError(401, "linkCodeInvalid", "The link code has expired or was used");
    }
    throw new HttpError(429, "hostLimit", "Account has too many hosts");
  }
  // Every open connection was authorized under the accountless stamp; each reconnects under the
  // owner's.
  await disconnectHost(hostID, env);
  return linked(hostID, owner);
}

/// The Mac's half of linking from a phone: its host credential asks for a code that its owner's
/// signed-in phone presents in place of the installation secret, which never leaves the Mac. Only
/// an accountless Mac may ask; one already linked has nothing to link.
export async function issueLinkCode(request: Request, env: Env, hostID: string): Promise<Response> {
  const token = bearerToken(request);
  if (!token.startsWith("th_host_")) throw new HttpError(401, "unauthorized", "A host credential is required");
  const principal = await authorizeRendezvousCredential(token, "host", env);
  if (principal.kind !== "host" || principal.hostID !== hostID) {
    throw new HttpError(403, "forbidden", "Host credential does not match");
  }
  assertExactKeys(await readJSON(request, 1024), []);
  if (principal.accountID !== `anon_${hostID}`) {
    throw new HttpError(409, "hostLinked", "This Mac is already linked to an account");
  }
  const now = Math.floor(Date.now() / 1000);
  const linkCode = randomToken("th_link_");
  const expiresAt = now + linkCodeLifetimeSeconds;
  try {
    await env.DB.batch([
      env.DB.prepare(
        "DELETE FROM host_link_codes WHERE host_id = ? AND (expires_at <= ? OR redeemed_at IS NOT NULL)",
      ).bind(hostID, now),
      env.DB.prepare(
        "INSERT INTO host_link_codes (digest, host_id, expires_at, created_at) VALUES (?, ?, ?, ?)",
      ).bind(await sha256Hex(linkCode), hostID, expiresAt, now),
    ]);
  } catch (error) {
    if (String(error).includes("threading_link_code_limit")) {
      throw new HttpError(429, "linkCodeLimit", "Too many unused link codes for this Mac");
    }
    throw error;
  }
  return json({ hostID, linkCode, expiresAt: expiresAt * 1000 }, 201);
}

/// Moves a linked Mac back to its accountless identity. Either side may: the owner removing the
/// Mac from their account, or the Mac signing out with its own installation session. Credentials
/// the owner's signed-in devices hold end, because they reached the Mac through the owner's
/// account; credentials the Mac minted itself stay, and so do its workroom members'
/// (workroom-members.ts), which reached it through their own.
export async function unlinkHostOwner(request: Request, env: Env, hostID: string): Promise<Response> {
  const principal = await authenticateAccess(request, env);
  if (!hostIDPattern.test(hostID)) throw new HttpError(400, "invalidHost", "Host ID is invalid");
  const accountless = `anon_${hostID}`;
  const identity = await env.DB.prepare(
    "SELECT secret_digest, linked_account_id FROM anonymous_host_identities "
      + "WHERE account_id = ? AND host_id = ?",
  ).bind(accountless, hostID).first<IdentityRow>();
  const owner = identity?.linked_account_id ?? null;
  const mayUnlink = principal.accountID === accountless || (owner !== null && principal.accountID === owner);
  if (!identity || !mayUnlink) throw new HttpError(404, "hostNotFound", "Host was not found");
  if (owner === null) return new Response(null, { status: 204 });

  const now = Math.floor(Date.now() / 1000);
  const heldByOwnerDevices = "SELECT device_id FROM rendezvous_credentials WHERE host_id = ? "
    + "AND kind = 'device' AND holder_account_id = ? AND revoked_at IS NULL";
  await env.DB.batch([
    env.DB.prepare(
      "UPDATE push_registrations SET revoked_at = ?, updated_at = ? "
        + `WHERE host_id = ? AND revoked_at IS NULL AND device_id IN (${heldByOwnerDevices})`,
    ).bind(now, now, hostID, hostID, owner),
    env.DB.prepare(
      "UPDATE rendezvous_credentials SET revoked_at = ? "
        + "WHERE host_id = ? AND holder_account_id = ? AND revoked_at IS NULL",
    ).bind(now, hostID, owner),
    env.DB.prepare(
      "UPDATE rendezvous_credentials SET account_id = ? WHERE host_id = ? AND account_id = ?",
    ).bind(accountless, hostID, owner),
    env.DB.prepare(
      "UPDATE push_registrations SET account_id = ?, updated_at = ? WHERE host_id = ? AND account_id = ?",
    ).bind(accountless, now, hostID, owner),
    env.DB.prepare(
      "UPDATE hosts SET account_id = ?, updated_at = ? WHERE id = ? AND account_id = ?",
    ).bind(accountless, now, hostID, owner),
    env.DB.prepare(
      "UPDATE anonymous_host_identities SET linked_account_id = NULL "
        + "WHERE account_id = ? AND linked_account_id = ?",
    ).bind(accountless, owner),
  ]);
  await disconnectHost(hostID, env);
  return new Response(null, { status: 204 });
}

/// The hosts this session may act on: an account's own, or for a Mac's installation session the
/// one Mac, saying whether it is linked to an account. A signed-in iPhone reads this to find its
/// owner's Macs.
export async function listHosts(request: Request, env: Env): Promise<Response> {
  const principal = await authenticateAccess(request, env);
  const rows = await env.DB.prepare(
    "SELECT h.id, h.display_name, h.account_id FROM hosts h WHERE h.revoked_at IS NULL AND "
      + "(h.account_id = ? OR h.id = (SELECT i.host_id FROM anonymous_host_identities i "
      + "WHERE i.account_id = ? AND i.linked_account_id = h.account_id)) "
      + "ORDER BY h.created_at, h.id LIMIT ?",
  ).bind(principal.accountID, principal.accountID, maximumListedHosts)
    .all<{ id: string; display_name: string; account_id: string }>();
  return json({
    hosts: rows.results.map((row) => ({
      hostID: row.id,
      displayName: row.display_name,
      linkedToAccount: !isAccountless(row.account_id),
    })),
  });
}

// A device signed into the owner's account reaches the owner's Mac without a pairing code: it asks
// here for a claim naming that Mac and itself, and hands the claim to the Mac, which redeems it
// with its host credential. The Mac learns which account signed in and that this service saw it;
// whether that makes the device an owner device is the Mac's decision. A claim is one-use, lasts
// two minutes, and is good only while the account still owns the Mac, so unlinking the Mac or
// deleting the account ends every claim at once.

export async function issueOwnerClaim(request: Request, env: Env, hostID: string): Promise<Response> {
  const principal = await authenticateAccess(request, env);
  if (isAccountless(principal.accountID)) {
    throw new HttpError(403, "ownerAccountRequired", "Sign in to reach your Macs");
  }
  if (!validateIdentifier(hostID)) throw new HttpError(400, "invalidHost", "Host ID is invalid");
  const body = await readJSON(request, 1024);
  assertExactKeys(body, ["deviceID"]);
  if (!validateIdentifier(body.deviceID)) throw new HttpError(400, "invalidRequest", "deviceID is invalid");
  const owned = await env.DB.prepare(
    "SELECT 1 AS found FROM hosts WHERE id = ? AND account_id = ? AND revoked_at IS NULL",
  ).bind(hostID, principal.accountID).first<{ found: number }>();
  if (!owned) throw new HttpError(404, "hostNotFound", "Host was not found");

  const now = Math.floor(Date.now() / 1000);
  const claim = randomToken("th_claim_");
  const expiresAt = now + claimLifetimeSeconds;
  try {
    await env.DB.batch([
      env.DB.prepare(
        "DELETE FROM owner_claims WHERE host_id = ? AND (expires_at <= ? OR redeemed_at IS NOT NULL)",
      ).bind(hostID, now),
      env.DB.prepare(
        "INSERT INTO owner_claims (digest, host_id, account_id, device_id, expires_at, created_at) "
          + "VALUES (?, ?, ?, ?, ?, ?)",
      ).bind(await sha256Hex(claim), hostID, principal.accountID, body.deviceID, expiresAt, now),
    ]);
  } catch (error) {
    if (String(error).includes("threading_owner_claim_limit")) {
      throw new HttpError(429, "claimLimit", "Too many unused claims for this Mac");
    }
    throw error;
  }
  return json({ hostID, deviceID: body.deviceID, claim, expiresAt: expiresAt * 1000 }, 201);
}

/// The Mac's half: its host credential redeems a claim presented by a device. One answer for every
/// refusal, so a Mac learns nothing about claims that are not its own.
export async function redeemOwnerClaim(request: Request, env: Env, hostID: string): Promise<Response> {
  const token = bearerToken(request);
  if (!token.startsWith("th_host_")) throw new HttpError(401, "unauthorized", "A host credential is required");
  const principal = await authorizeRendezvousCredential(token, "host", env);
  if (principal.kind !== "host" || principal.hostID !== hostID) {
    throw new HttpError(403, "forbidden", "Host credential does not match");
  }
  const body = await readJSON(request, 1024);
  assertExactKeys(body, ["claim", "deviceID"]);
  if (typeof body.claim !== "string" || !claimPattern.test(body.claim) || !validateIdentifier(body.deviceID)) {
    throw new HttpError(400, "invalidRequest", "Claim is invalid");
  }
  const now = Math.floor(Date.now() / 1000);
  const redeemed = await env.DB.prepare(
    "UPDATE owner_claims SET redeemed_at = ? "
      + "WHERE digest = ? AND host_id = ? AND device_id = ? AND redeemed_at IS NULL AND expires_at > ? "
      + "AND account_id = (SELECT account_id FROM hosts WHERE id = ? AND revoked_at IS NULL) "
      + "RETURNING account_id",
  ).bind(now, await sha256Hex(body.claim), hostID, body.deviceID, now, hostID)
    .first<{ account_id: string }>();
  if (!redeemed) {
    throw new HttpError(404, "claimInvalid", "The claim has expired, was used, or is not for this Mac");
  }
  return json({ hostID, deviceID: body.deviceID, accountID: redeemed.account_id });
}

/// Exactly one proof that the Mac agrees: its installation secret, or a link code it issued.
function linkProof(body: Record<string, unknown>): { kind: "secret" | "code"; value: string } {
  const keys = Object.keys(body);
  if (keys.length === 1 && typeof body.installationSecret === "string" && secretPattern.test(body.installationSecret)) {
    return { kind: "secret", value: body.installationSecret };
  }
  if (keys.length === 1 && typeof body.linkCode === "string" && linkCodePattern.test(body.linkCode)) {
    return { kind: "code", value: body.linkCode };
  }
  throw new HttpError(400, "invalidRequest", "Installation identity is invalid");
}

function linked(hostID: string, accountID: string): Response {
  return json({ hostID, accountID });
}

function isAccountless(accountID: string): boolean {
  return accountID.startsWith("anon_");
}
