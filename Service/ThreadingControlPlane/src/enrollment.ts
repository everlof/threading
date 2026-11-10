import type { Env, RendezvousPrincipal } from "./environment";
import { HttpError } from "./environment";
import { authenticateAccess } from "./auth";
import { randomToken, sha256Hex } from "./crypto";
import { assertExactKeys, bearerToken, json, readJSON } from "./http";
import { validateIdentifier } from "./protocol";

const hostCredentialLifetimeSeconds = 90 * 24 * 60 * 60;
const deviceCredentialLifetimeSeconds = 30 * 24 * 60 * 60;
const minimumDeviceCredentialLifetimeSeconds = 60;
const maximumDevicesPerHost = 64;
// The live credentials one workroom member's account holds on one Mac (workroom-members.ts).
const maximumDevicesPerMember = 4;
export const maximumHostsPerAccount = 16;
export const maximumStoredHostsPerAccount = 64;

interface CredentialRow {
  kind: "host" | "device";
  account_id: string;
  host_id: string;
  device_id: string | null;
  expires_at: number;
}

type HostMutationAuthority =
  | { member: false; ownerAccountID: string; holderAccountID: string | null }
  | { member: true; ownerAccountID: string; holderAccountID: string };

export async function enrollHost(request: Request, env: Env): Promise<Response> {
  const principal = await authenticateAccess(request, env);
  const body = await readJSON(request);
  assertExactKeys(body, ["hostID", "displayName"]);
  const hostID = identifier(body.hostID, "hostID");
  const displayName = boundedDisplayName(body.displayName);
  // A Mac linked to its owner's account still enrolls with its installation secret; the host stays
  // the owner's (owner-link.ts).
  let linkedOwner: string | null = null;
  if (principal.accountID.startsWith("anon_")) {
    const identity = await env.DB.prepare(
      "SELECT host_id, linked_account_id FROM anonymous_host_identities WHERE account_id = ?",
    ).bind(principal.accountID).first<{ host_id: string; linked_account_id: string | null }>();
    if (identity?.host_id !== hostID) {
      throw new HttpError(403, "forbidden", "Installation credential does not own this host");
    }
    linkedOwner = identity.linked_account_id;
  }
  const now = Math.floor(Date.now() / 1000);
  const existing = await env.DB.prepare(
    "SELECT account_id, revoked_at FROM hosts WHERE id = ?",
  ).bind(hostID).first<{ account_id: string; revoked_at: number | null }>();
  if (existing && existing.account_id !== principal.accountID && existing.account_id !== linkedOwner) {
    throw new HttpError(409, "hostAlreadyRegistered", "Host is registered to another account");
  }
  // An owner who revoked a linked Mac — a lost one, say — removed it from their account; its
  // installation secret may take it out of the account (`DELETE …/owner`) but not back in.
  if (existing && existing.account_id !== principal.accountID && existing.revoked_at !== null) {
    throw new HttpError(403, "hostRevoked", "The owner removed this Mac from their account");
  }
  const owner = existing?.account_id ?? principal.accountID;
  if (existing) {
    if (!await updateOwnedHost(hostID, owner, displayName, now, env)) {
      throw new HttpError(429, "hostLimit", "Account has too many active hosts");
    }
  } else {
    let didEnroll = false;
    try {
      const result = await env.DB.prepare(
        "INSERT INTO hosts (id, account_id, display_name, created_at, updated_at) "
          + "SELECT ?, ?, ?, ?, ? WHERE "
          + "(SELECT COUNT(*) FROM hosts WHERE account_id = ? AND revoked_at IS NULL) < ? "
          + "AND (SELECT COUNT(*) FROM hosts WHERE account_id = ?) < ?",
      ).bind(
        hostID,
        principal.accountID,
        displayName,
        now,
        now,
        principal.accountID,
        maximumHostsPerAccount,
        principal.accountID,
        maximumStoredHostsPerAccount,
      ).run();
      didEnroll = result.meta.changes === 1;
    } catch (error) {
      // Another request may have enrolled this exact identifier after the initial lookup.
      const raced = await env.DB.prepare("SELECT account_id FROM hosts WHERE id = ?")
        .bind(hostID).first<{ account_id: string }>();
      if (raced?.account_id === principal.accountID) {
        didEnroll = await updateOwnedHost(
          hostID,
          principal.accountID,
          displayName,
          now,
          env,
        );
      } else if (raced) {
        throw new HttpError(409, "hostAlreadyRegistered", "Host is registered to another account");
      } else {
        throw error;
      }
    }
    if (!didEnroll) {
      throw new HttpError(429, "hostLimit", "Account has too many hosts");
    }
  }
  return rotateHostCredential(hostID, owner, env, now);
}

export async function rotateHostCredentialForAccount(
  request: Request,
  env: Env,
  hostID: string,
): Promise<Response> {
  if (!validateIdentifier(hostID)) throw new HttpError(400, "invalidHost", "Host ID is invalid");
  const principal = await authenticateAccess(request, env);
  const owner = await requireHostOwner(hostID, principal.accountID, env);
  return rotateHostCredential(hostID, owner, env, Math.floor(Date.now() / 1000));
}

export async function issueDeviceCredential(
  request: Request,
  env: Env,
  hostID: string,
): Promise<Response> {
  if (!validateIdentifier(hostID)) throw new HttpError(400, "invalidHost", "Host ID is invalid");
  const authority = await authorizeHostMutation(request, env, hostID);
  const { ownerAccountID, holderAccountID } = authority;
  const body = await readJSON(request);
  assertExactKeys(body, ["deviceID", "lifetimeSeconds"]);
  const deviceID = identifier(body.deviceID, "deviceID");
  const lifetimeSeconds = body.lifetimeSeconds === undefined
    ? deviceCredentialLifetimeSeconds
    : boundedDeviceCredentialLifetime(body.lifetimeSeconds);
  const now = Math.floor(Date.now() / 1000);
  if (authority.member) await requireMemberDeviceSlot(hostID, deviceID, authority.holderAccountID, now, env);
  const active = await env.DB.prepare(
    "SELECT COUNT(*) AS count FROM rendezvous_credentials "
      + "WHERE host_id = ? AND kind = 'device' AND revoked_at IS NULL AND expires_at > ? "
      + "AND device_id != ?",
  ).bind(hostID, now, deviceID).first<{ count: number }>();
  if ((active?.count ?? 0) >= maximumDevicesPerHost) {
    throw new HttpError(429, "deviceLimit", "Host has too many active devices");
  }
  const token = randomToken("th_device_");
  const expiresAt = now + lifetimeSeconds;
  const digest = await sha256Hex(token);
  const statements = authority.member
    ? memberDeviceIssuance(hostID, deviceID, authority.holderAccountID, digest, ownerAccountID, expiresAt, now, env)
    : [
      env.DB.prepare(
        "UPDATE rendezvous_credentials SET revoked_at = ? "
          + "WHERE host_id = ? AND device_id = ? AND kind = 'device' AND revoked_at IS NULL",
      ).bind(now, hostID, deviceID),
      env.DB.prepare(
        "INSERT INTO rendezvous_credentials "
          + "(digest, kind, account_id, host_id, device_id, expires_at, created_at, holder_account_id) "
          + "VALUES (?, 'device', ?, ?, ?, ?, ?, ?)",
      ).bind(digest, ownerAccountID, hostID, deviceID, expiresAt, now, holderAccountID),
    ];
  let results: D1Result[];
  try {
    results = await env.DB.batch(statements);
  } catch (error) {
    if (String(error).includes("threading_device_limit")
      || String(error).includes("threading_anon_device_limit")) {
      throw new HttpError(429, "deviceLimit", "Host has too many active devices");
    }
    throw error;
  }
  if (authority.member && results[1]?.meta.changes !== 1) {
    // Between the checks and the transaction another device took this id, or the Mac withdrew the
    // member; the transaction changed nothing either way.
    if (await env.DB.prepare(heldByAnotherDevice).bind(hostID, deviceID, now, authority.holderAccountID).first()) {
      throw deviceTaken();
    }
    throw new HttpError(404, "hostNotFound", "Host was not found");
  }
  await disconnectDevice(hostID, deviceID, env);
  return json({ hostID, deviceID, credential: token, expiresAt: expiresAt * 1000 }, 201);
}

export async function revokeDeviceCredential(
  request: Request,
  env: Env,
  hostID: string,
  deviceID: string,
): Promise<Response> {
  if (!validateIdentifier(hostID) || !validateIdentifier(deviceID)) {
    throw new HttpError(400, "invalidRequest", "Host or device ID is invalid");
  }
  const authority = await authorizeHostMutation(request, env, hostID);
  const now = Math.floor(Date.now() / 1000);
  if (authority.member) {
    await revokeMemberDevice(hostID, deviceID, authority.holderAccountID, now, env);
  } else {
    await env.DB.batch([
      env.DB.prepare(
        "UPDATE rendezvous_credentials SET revoked_at = ? "
          + "WHERE host_id = ? AND device_id = ? AND kind = 'device' AND revoked_at IS NULL",
      ).bind(now, hostID, deviceID),
      env.DB.prepare(
        "UPDATE push_registrations SET revoked_at = ?, updated_at = ? "
          + "WHERE host_id = ? AND device_id = ? AND revoked_at IS NULL",
      ).bind(now, now, hostID, deviceID),
    ]);
  }
  await disconnectDevice(hostID, deviceID, env);
  return new Response(null, { status: 204 });
}

// A workroom member's device (workroom-members.ts) asks for a credential for itself alone. Issuing
// by the Mac or its owner replaces whatever credential a device id has; a member's never displaces
// the owner's device or another member's — only a credential its own account holds for that id —
// and holds at most four at once on one Mac. The 8 and 64 per-Mac limits apply as to any device.

// A live credential for this device id on this Mac that another account holds, or that the Mac
// minted itself and so no account holds.
const heldByAnotherDevice = "SELECT 1 AS found FROM rendezvous_credentials WHERE host_id = ? "
  + "AND device_id = ? AND kind = 'device' AND revoked_at IS NULL AND expires_at > ? "
  + "AND (holder_account_id IS NULL OR holder_account_id != ?)";

async function requireMemberDeviceSlot(
  hostID: string,
  deviceID: string,
  holderAccountID: string,
  now: number,
  env: Env,
): Promise<void> {
  if (await env.DB.prepare(heldByAnotherDevice).bind(hostID, deviceID, now, holderAccountID).first()) {
    throw deviceTaken();
  }
  const held = await env.DB.prepare(
    "SELECT COUNT(*) AS count FROM rendezvous_credentials "
      + "WHERE host_id = ? AND kind = 'device' AND holder_account_id = ? AND revoked_at IS NULL "
      + "AND expires_at > ? AND device_id != ?",
  ).bind(hostID, holderAccountID, now, deviceID).first<{ count: number }>();
  if ((held?.count ?? 0) >= maximumDevicesPerMember) {
    throw new HttpError(429, "memberDeviceLimit", "This account has too many devices on this Mac");
  }
}

/// Replaces only the member's own credential for the device id, and only while its binding stands
/// and no one else holds that id. Both statements ask the same in one transaction, so a withdrawal
/// or another holder in between leaves everything as it was.
function memberDeviceIssuance(
  hostID: string,
  deviceID: string,
  holderAccountID: string,
  digest: string,
  ownerAccountID: string,
  expiresAt: number,
  now: number,
  env: Env,
): D1PreparedStatement[] {
  const mayHold = "EXISTS (SELECT 1 FROM member_bindings WHERE host_id = ? AND account_id = ?) "
    + `AND NOT EXISTS (${heldByAnotherDevice})`;
  const mayHoldBindings = [hostID, holderAccountID, hostID, deviceID, now, holderAccountID];
  return [
    env.DB.prepare(
      "UPDATE rendezvous_credentials SET revoked_at = ? "
        + "WHERE host_id = ? AND device_id = ? AND kind = 'device' AND revoked_at IS NULL "
        + `AND holder_account_id = ? AND ${mayHold}`,
    ).bind(now, hostID, deviceID, holderAccountID, ...mayHoldBindings),
    env.DB.prepare(
      "INSERT INTO rendezvous_credentials "
        + "(digest, kind, account_id, host_id, device_id, expires_at, created_at, holder_account_id) "
        + `SELECT ?, 'device', ?, ?, ?, ?, ?, ? WHERE ${mayHold}`,
    ).bind(digest, ownerAccountID, hostID, deviceID, expiresAt, now, holderAccountID, ...mayHoldBindings),
  ];
}

/// A member's device signs out a device its own account holds, and nothing else on the Mac.
async function revokeMemberDevice(
  hostID: string,
  deviceID: string,
  holderAccountID: string,
  now: number,
  env: Env,
): Promise<void> {
  const heldLive = "SELECT 1 FROM rendezvous_credentials WHERE host_id = ? AND device_id = ? "
    + "AND kind = 'device' AND holder_account_id = ? AND revoked_at IS NULL AND expires_at > ?";
  const results = await env.DB.batch([
    env.DB.prepare(
      "UPDATE push_registrations SET revoked_at = ?, updated_at = ? "
        + `WHERE host_id = ? AND device_id = ? AND revoked_at IS NULL AND EXISTS (${heldLive})`,
    ).bind(now, now, hostID, deviceID, hostID, deviceID, holderAccountID, now),
    env.DB.prepare(
      "UPDATE rendezvous_credentials SET revoked_at = ? "
        + "WHERE host_id = ? AND device_id = ? AND kind = 'device' AND holder_account_id = ? "
        + "AND revoked_at IS NULL AND expires_at > ?",
    ).bind(now, hostID, deviceID, holderAccountID, now),
  ]);
  if ((results[1]?.meta.changes ?? 0) === 0) {
    throw new HttpError(404, "deviceNotFound", "Device was not found");
  }
}

function deviceTaken(): HttpError {
  return new HttpError(409, "deviceTaken", "Another device holds this device ID on this Mac");
}

export async function disconnectDevice(hostID: string, deviceID: string, env: Env): Promise<void> {
  await env.HOST_RENDEZVOUS.getByName(hostID).fetch("https://internal/disconnect-device", {
    method: "POST",
    headers: {
      "X-Threading-Internal-Action": "disconnect-device",
      "X-Threading-Device-ID": deviceID,
    },
  });
}

export async function revokeHost(
  request: Request,
  env: Env,
  hostID: string,
): Promise<Response> {
  if (!validateIdentifier(hostID)) throw new HttpError(400, "invalidHost", "Host ID is invalid");
  await authorizeHostRevocation(request, env, hostID);
  const now = Math.floor(Date.now() / 1000);
  await env.DB.batch([
    env.DB.prepare(
      "UPDATE hosts SET revoked_at = ?, updated_at = ? WHERE id = ? AND revoked_at IS NULL",
    ).bind(now, now, hostID),
    env.DB.prepare(
      "UPDATE rendezvous_credentials SET revoked_at = ? "
        + "WHERE host_id = ? AND revoked_at IS NULL",
    ).bind(now, hostID),
    env.DB.prepare(
      "UPDATE push_registrations SET revoked_at = ?, updated_at = ? "
        + "WHERE host_id = ? AND revoked_at IS NULL",
    ).bind(now, now, hostID),
  ]);
  await disconnectHost(hostID, env);
  return new Response(null, { status: 204 });
}

/// Ends the host's rendezvous connections and every device's, so each reconnects under the
/// credentials as they now stand.
export async function disconnectHost(hostID: string, env: Env): Promise<void> {
  await env.HOST_RENDEZVOUS.getByName(hostID).fetch("https://internal/disconnect-host", {
    method: "POST",
    headers: { "X-Threading-Internal-Action": "disconnect-host" },
  });
}

export async function authorizeRendezvousCredential(
  token: string,
  expectedKind: "host" | "device",
  env: Env,
): Promise<RendezvousPrincipal> {
  const now = Math.floor(Date.now() / 1000);
  const row = await env.DB.prepare(
    "SELECT c.kind, c.account_id, c.host_id, c.device_id, c.expires_at "
      + "FROM rendezvous_credentials c JOIN hosts h ON h.id = c.host_id "
      + "WHERE c.digest = ? AND c.kind = ? AND c.revoked_at IS NULL "
      + "AND c.expires_at > ? AND h.revoked_at IS NULL",
  ).bind(await sha256Hex(token), expectedKind, now).first<CredentialRow>();
  if (!row) throw new HttpError(401, "unauthorized", "Rendezvous credential is invalid or expired");
  if (row.kind === "host") {
    return {
      kind: "host",
      accountID: row.account_id,
      hostID: row.host_id,
      credentialExpiresAt: row.expires_at * 1000,
    };
  }
  if (!row.device_id) throw new HttpError(401, "unauthorized", "Device credential is invalid");
  return {
    kind: "device",
    accountID: row.account_id,
    hostID: row.host_id,
    deviceID: row.device_id,
    credentialExpiresAt: row.expires_at * 1000,
  };
}

async function rotateHostCredential(
  hostID: string,
  accountID: string,
  env: Env,
  now: number,
): Promise<Response> {
  const token = randomToken("th_host_");
  const expiresAt = now + (
    env.DEVELOPMENT_AUTH_MODE === "1" ? 24 * 60 * 60 : hostCredentialLifetimeSeconds
  );
  await env.DB.batch([
    env.DB.prepare(
      "UPDATE rendezvous_credentials SET revoked_at = ? "
        + "WHERE host_id = ? AND kind = 'host' AND revoked_at IS NULL",
    ).bind(now, hostID),
    env.DB.prepare(
      "INSERT INTO rendezvous_credentials "
        + "(digest, kind, account_id, host_id, device_id, expires_at, created_at) "
        + "VALUES (?, 'host', ?, ?, NULL, ?, ?)",
    ).bind(await sha256Hex(token), accountID, hostID, expiresAt, now),
  ]);
  await disconnectHost(hostID, env);
  return json({ hostID, credential: token, expiresAt: expiresAt * 1000 }, 201);
}

/// The account a device credential is stamped with — always the host's owner — and the account it
/// is issued to: a signed-in device asking for itself holds what it gets, while a credential the
/// Mac mints, with its host credential or its own installation session, is held by no account.
/// A device signed into one of the Mac's workroom members is a `member`, and acts for itself alone.
async function authorizeHostMutation(
  request: Request,
  env: Env,
  hostID: string,
): Promise<HostMutationAuthority> {
  const token = bearerToken(request);
  if (token.startsWith("th_host_")) {
    const principal = await authorizeRendezvousCredential(token, "host", env);
    if (principal.kind !== "host" || principal.hostID !== hostID) {
      throw new HttpError(403, "forbidden", "Host credential does not match");
    }
    return { member: false, ownerAccountID: principal.accountID, holderAccountID: null };
  }
  const principal = await authenticateAccess(request, env);
  const ownerAccountID = await hostAuthority(hostID, principal.accountID, env);
  if (ownerAccountID !== null) {
    return {
      member: false,
      ownerAccountID,
      holderAccountID: principal.accountID.startsWith("anon_") ? null : principal.accountID,
    };
  }
  const memberOf = await memberHostOwner(hostID, principal.accountID, env);
  if (memberOf === null) throw new HttpError(404, "hostNotFound", "Host was not found");
  return { member: true, ownerAccountID: memberOf, holderAccountID: principal.accountID };
}

async function authorizeHostRevocation(request: Request, env: Env, hostID: string): Promise<void> {
  const token = bearerToken(request);
  if (token.startsWith("th_host_")) {
    try {
      const principal = await authorizeRendezvousCredential(token, "host", env);
      if (principal.kind !== "host" || principal.hostID !== hostID) {
        throw new HttpError(403, "forbidden", "Host credential does not match");
      }
      return;
    } catch (error) {
      const revoked = await env.DB.prepare(
        "SELECT 1 AS found FROM rendezvous_credentials c JOIN hosts h ON h.id = c.host_id "
          + "WHERE c.digest = ? AND c.kind = 'host' AND c.host_id = ? "
          + "AND c.revoked_at IS NOT NULL AND h.revoked_at IS NOT NULL",
      ).bind(await sha256Hex(token), hostID).first<{ found: number }>();
      if (revoked) return;
      throw error;
    }
  }
  const principal = await authenticateAccess(request, env);
  if (await hostAuthority(hostID, principal.accountID, env, { includeRevoked: true }) === null) {
    throw new HttpError(404, "hostNotFound", "Host was not found");
  }
}

/// The account that owns `hostID`, when `accountID` may act on it: the owner itself, or the Mac's
/// own installation identity once the Mac is linked to that owner (owner-link.ts). Null otherwise.
export async function hostAuthority(
  hostID: string,
  accountID: string,
  env: Env,
  options: { includeRevoked?: boolean } = {},
): Promise<string | null> {
  const row = await env.DB.prepare(
    "SELECT h.account_id FROM hosts h WHERE h.id = ? "
      + (options.includeRevoked ? "" : "AND h.revoked_at IS NULL ")
      + "AND (h.account_id = ? OR EXISTS (SELECT 1 FROM anonymous_host_identities i "
      + "WHERE i.host_id = h.id AND i.account_id = ? AND i.linked_account_id = h.account_id))",
  ).bind(hostID, accountID, accountID).first<{ account_id: string }>();
  return row?.account_id ?? null;
}

/// The account that owns `hostID`, when `accountID` answers for one of its workroom people
/// (workroom-members.ts): a member's device credential is stamped with the owner's account, as
/// every device's is. Null otherwise, and for a revoked Mac.
export async function memberHostOwner(hostID: string, accountID: string, env: Env): Promise<string | null> {
  const row = await env.DB.prepare(
    "SELECT h.account_id FROM hosts h JOIN member_bindings b ON b.host_id = h.id "
      + "WHERE h.id = ? AND h.revoked_at IS NULL AND b.account_id = ?",
  ).bind(hostID, accountID).first<{ account_id: string }>();
  return row?.account_id ?? null;
}

async function requireHostOwner(hostID: string, accountID: string, env: Env): Promise<string> {
  const owner = await hostAuthority(hostID, accountID, env);
  if (owner === null) throw new HttpError(404, "hostNotFound", "Host was not found");
  return owner;
}

async function updateOwnedHost(
  hostID: string,
  accountID: string,
  displayName: string,
  now: number,
  env: Env,
): Promise<boolean> {
  const result = await env.DB.prepare(
    "UPDATE hosts SET display_name = ?, updated_at = ?, revoked_at = NULL "
      + "WHERE id = ? AND account_id = ? AND (revoked_at IS NULL OR "
      + "(SELECT COUNT(*) FROM hosts WHERE account_id = ? AND revoked_at IS NULL) < ?)",
  ).bind(displayName, now, hostID, accountID, accountID, maximumHostsPerAccount).run();
  return result.meta.changes === 1;
}

function identifier(value: unknown, field: string): string {
  if (!validateIdentifier(value)) throw new HttpError(400, "invalidRequest", `${field} is invalid`);
  return value;
}

function boundedDeviceCredentialLifetime(value: unknown): number {
  if (!Number.isInteger(value)
    || (value as number) < minimumDeviceCredentialLifetimeSeconds
    || (value as number) > deviceCredentialLifetimeSeconds) {
    throw new HttpError(400, "invalidRequest", "lifetimeSeconds is invalid");
  }
  return value as number;
}

function boundedDisplayName(value: unknown): string {
  if (typeof value !== "string") throw new HttpError(400, "invalidRequest", "displayName is invalid");
  const normalized = value.trim();
  if (normalized.length === 0 || new TextEncoder().encode(normalized).byteLength > 128) {
    throw new HttpError(400, "invalidRequest", "displayName is invalid");
  }
  return normalized;
}
