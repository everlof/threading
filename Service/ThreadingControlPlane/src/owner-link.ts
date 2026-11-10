import type { Env } from "./environment";
import { HttpError } from "./environment";
import { hostIDPattern, secretPattern } from "./anonymous-auth";
import { authenticateAccess } from "./auth";
import { sha256Hex } from "./crypto";
import {
  disconnectHost,
  maximumHostsPerAccount,
  maximumStoredHostsPerAccount,
} from "./enrollment";
import { assertExactKeys, json, readJSON } from "./http";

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
  assertExactKeys(body, ["installationSecret"]);
  if (!hostIDPattern.test(hostID) || typeof body.installationSecret !== "string"
    || !secretPattern.test(body.installationSecret)) {
    throw new HttpError(400, "invalidRequest", "Installation identity is invalid");
  }
  const owner = principal.accountID;
  const accountless = `anon_${hostID}`;
  const digest = await sha256Hex(body.installationSecret);
  const identity = await env.DB.prepare(
    "SELECT secret_digest, linked_account_id FROM anonymous_host_identities "
      + "WHERE account_id = ? AND host_id = ?",
  ).bind(accountless, hostID).first<IdentityRow>();
  // A missing identity and a wrong secret are one answer, so the route says nothing about which
  // Macs exist.
  if (!identity || identity.secret_digest !== digest) {
    throw new HttpError(401, "unauthorized", "Installation credential is invalid");
  }
  if (identity.linked_account_id === owner) return linked(hostID, owner);
  if (identity.linked_account_id !== null) {
    throw new HttpError(409, "hostLinked", "This Mac is linked to another account");
  }

  const now = Math.floor(Date.now() / 1000);
  // One transaction. The host moves only within the owner's host limits; every later statement
  // is conditioned on that move, so a refused move changes nothing at all.
  const ownedByOwner = "EXISTS (SELECT 1 FROM hosts WHERE id = ? AND account_id = ?)";
  const results = await env.DB.batch([
    env.DB.prepare(
      "UPDATE hosts SET account_id = ?, updated_at = ? "
        + "WHERE id = ? AND account_id = ? AND revoked_at IS NULL "
        + "AND (SELECT COUNT(*) FROM hosts WHERE account_id = ? AND revoked_at IS NULL) < ? "
        + "AND (SELECT COUNT(*) FROM hosts WHERE account_id = ?) < ?",
    ).bind(owner, now, hostID, accountless, owner, maximumHostsPerAccount, owner,
      maximumStoredHostsPerAccount),
    env.DB.prepare(
      "UPDATE anonymous_host_identities SET linked_account_id = ? "
        + `WHERE account_id = ? AND secret_digest = ? AND linked_account_id IS NULL AND ${ownedByOwner}`,
    ).bind(owner, accountless, digest, hostID, owner),
    env.DB.prepare(
      `UPDATE rendezvous_credentials SET account_id = ? WHERE host_id = ? AND account_id = ? AND ${ownedByOwner}`,
    ).bind(owner, hostID, accountless, hostID, owner),
    env.DB.prepare(
      "UPDATE push_registrations SET account_id = ?, updated_at = ? "
        + `WHERE host_id = ? AND account_id = ? AND ${ownedByOwner}`,
    ).bind(owner, now, hostID, accountless, hostID, owner),
  ]);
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
    throw new HttpError(429, "hostLimit", "Account has too many hosts");
  }
  // Every open connection was authorized under the accountless stamp; each reconnects under the
  // owner's.
  await disconnectHost(hostID, env);
  return linked(hostID, owner);
}

/// Moves a linked Mac back to its accountless identity. Either side may: the owner removing the
/// Mac from their account, or the Mac signing out with its own installation session. Credentials
/// held by signed-in devices end, because they reached the Mac through the account; credentials
/// the Mac minted itself stay.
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
  const heldBySignedInDevices = "SELECT device_id FROM rendezvous_credentials WHERE host_id = ? "
    + "AND kind = 'device' AND holder_account_id IS NOT NULL AND revoked_at IS NULL";
  await env.DB.batch([
    env.DB.prepare(
      "UPDATE push_registrations SET revoked_at = ?, updated_at = ? "
        + `WHERE host_id = ? AND revoked_at IS NULL AND device_id IN (${heldBySignedInDevices})`,
    ).bind(now, now, hostID, hostID),
    env.DB.prepare(
      "UPDATE rendezvous_credentials SET revoked_at = ? "
        + "WHERE host_id = ? AND holder_account_id IS NOT NULL AND revoked_at IS NULL",
    ).bind(now, hostID),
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

function linked(hostID: string, accountID: string): Response {
  return json({ hostID, accountID });
}

function isAccountless(accountID: string): boolean {
  return accountID.startsWith("anon_");
}
