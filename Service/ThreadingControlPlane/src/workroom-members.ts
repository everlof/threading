import type { Env } from "./environment";
import { HttpError } from "./environment";
import { hostIDPattern } from "./anonymous-auth";
import { authenticateAccess } from "./auth";
import { randomToken, sha256Hex, workroomMemberID } from "./crypto";
import { authorizeRendezvousCredential, disconnectDevice, memberHostOwner } from "./enrollment";
import { assertExactKeys, bearerToken, json, readJSON } from "./http";
import { validateIdentifier } from "./protocol";

// A Linked Workroom invites a person, not a phone. The Mac registers an invitation for one of its
// workroom people — a person id it chose, nothing about who they are — and whoever claims it by
// signing in binds their account to that person on that Mac. The invitation is delivery, not
// access: it works once, only with a sign-in, and the Mac need not be awake when it is claimed.
//
// From then on any device signed into the account may ask for its own device credential for the
// Mac (enrollment.ts) and for a one-use member claim, which it presents to the Mac; the Mac redeems
// the claim with its host credential and learns which of its people signed in. The Mac stays the
// authority: it checks every redemption against its own records, and only it withdraws a person.
// Nothing reaches the Mac from the service unasked, so it learns of claims, and of accounts that
// were deleted, by redeeming and by listing its members.
//
// The Mac never receives an account id. It sees a member identifier derived from its host id and
// the account under a key only the service holds (crypto.ts): stable for that pair and different on
// every other Mac, so two owners' Macs cannot match up the same person.

const invitationLifetimeSeconds = 7 * 24 * 60 * 60;
const invitationPattern = /^th_invite_[A-Za-z0-9_-]{43}$/u;
const claimLifetimeSeconds = 2 * 60;
const claimPattern = /^th_member_[A-Za-z0-9_-]{43}$/u;
// The bounds 0016_workroom_members.sql enforces, which also bound every listing.
const maximumPendingInvitationsPerHost = 32;
const maximumMembersPerHost = 64;
const maximumMembershipsPerAccount = 64;
// A workroom person is the Mac's own lowercase UUID, the shape of its host id.
const personIDPattern = hostIDPattern;

interface InvitationRow {
  person_id: string;
  claimed_at: number | null;
  claimed_account_id: string | null;
}

interface Claim {
  hostID: string;
  displayName: string;
  accountID: string;
  digest: string;
  now: number;
}

/// The Mac's host credential registers an invitation for one of its people. A new invitation
/// replaces the person's unclaimed one; a person someone already claimed must be withdrawn first.
export async function issueMemberInvitation(request: Request, env: Env, hostID: string): Promise<Response> {
  await authorizeHost(request, env, hostID);
  const body = await readJSON(request, 1024);
  assertExactKeys(body, ["personID"]);
  const personID = person(body.personID);
  const bound = await env.DB.prepare(
    "SELECT 1 AS found FROM member_bindings WHERE host_id = ? AND person_id = ?",
  ).bind(hostID, personID).first<{ found: number }>();
  if (bound) throw memberBound();

  const now = Math.floor(Date.now() / 1000);
  const invitation = randomToken("th_invite_");
  const expiresAt = now + invitationLifetimeSeconds;
  let results: D1Result[];
  try {
    // One transaction, whose insert asks again whether the person is bound, so a claim landing in
    // between cannot leave a bound person with an open invitation.
    results = await env.DB.batch([
      env.DB.prepare("DELETE FROM member_invitations WHERE host_id = ? AND expires_at <= ?").bind(hostID, now),
      env.DB.prepare(
        "DELETE FROM member_invitations WHERE host_id = ? AND person_id = ? AND claimed_at IS NULL",
      ).bind(hostID, personID),
      env.DB.prepare(
        "INSERT INTO member_invitations (digest, host_id, person_id, expires_at, created_at) "
          + "SELECT ?, ?, ?, ?, ? WHERE NOT EXISTS "
          + "(SELECT 1 FROM member_bindings WHERE host_id = ? AND person_id = ?)",
      ).bind(await sha256Hex(invitation), hostID, personID, expiresAt, now, hostID, personID),
    ]);
  } catch (error) {
    if (String(error).includes("threading_member_invitation_limit")) {
      throw new HttpError(429, "invitationLimit", "Too many unclaimed invitations for this Mac");
    }
    throw error;
  }
  if (results[2]?.meta.changes !== 1) throw memberBound();
  return json({ hostID, personID, invitation, expiresAt: expiresAt * 1000 }, 201);
}

/// A signed-in person claims an invitation, which binds their account to the Mac's person. A
/// repeated tap answers the same membership. An unknown, expired or withdrawn code and another
/// Mac's are one answer, so the route says nothing about which invitations exist.
export async function claimMemberInvitation(request: Request, env: Env, hostID: string): Promise<Response> {
  const accountID = await signedInAccount(request, env);
  if (!validateIdentifier(hostID)) throw new HttpError(400, "invalidHost", "Host ID is invalid");
  const body = await readJSON(request, 1024);
  assertExactKeys(body, ["invitation"]);
  if (typeof body.invitation !== "string" || !invitationPattern.test(body.invitation)) {
    throw new HttpError(400, "invalidRequest", "Invitation is invalid");
  }
  const host = await env.DB.prepare(
    "SELECT account_id, display_name FROM hosts WHERE id = ? AND revoked_at IS NULL",
  ).bind(hostID).first<{ account_id: string; display_name: string }>();
  if (!host) throw invitationInvalid();
  // The owner reaches their own Mac as its owner (owner-link.ts), never as one of its people.
  if (host.account_id === accountID) {
    throw new HttpError(409, "ownerAccount", "This Mac belongs to this account");
  }
  const claim: Claim = {
    hostID,
    displayName: host.display_name,
    accountID,
    digest: await sha256Hex(body.invitation),
    now: Math.floor(Date.now() / 1000),
  };
  const state = await invitationState(claim, env);
  if (!state.open) return membership(claim, state.personID);

  const memberID = await workroomMemberID(hostID, accountID, env);
  let claimed: boolean;
  try {
    // One transaction. The invitation is spent only while it is open, and the binding is made only
    // by the request whose update spent it, so two accounts claiming one code at once end with
    // exactly one binding and the other is refused.
    const results = await env.DB.batch([
      env.DB.prepare(
        "UPDATE member_invitations SET claimed_at = ?, claimed_account_id = ? "
          + "WHERE digest = ? AND host_id = ? AND claimed_at IS NULL AND expires_at > ?",
      ).bind(claim.now, accountID, claim.digest, hostID, claim.now),
      env.DB.prepare(
        "INSERT INTO member_bindings (host_id, person_id, account_id, member_id, created_at) "
          + "SELECT host_id, person_id, ?, ?, ? FROM member_invitations "
          + "WHERE digest = ? AND claimed_account_id = ? AND claimed_at = ?",
      ).bind(accountID, memberID, claim.now, claim.digest, accountID, claim.now),
    ]);
    claimed = results[0]?.meta.changes === 1 && results[1]?.meta.changes === 1;
  } catch (error) {
    if (String(error).includes("threading_member_limit")) {
      throw new HttpError(429, "memberLimit", "This Mac has too many people with accounts");
    }
    if (String(error).includes("threading_membership_limit")) {
      throw new HttpError(429, "membershipLimit", "This account belongs to too many workrooms");
    }
    // A concurrent claim bound this account or this person first, perhaps this account's own other
    // tap; what it left behind decides the answer.
    const after = await invitationState(claim, env);
    if (!after.open) return membership(claim, after.personID);
    const bound = await env.DB.prepare(
      "SELECT 1 AS found FROM member_bindings WHERE host_id = ? AND person_id = ?",
    ).bind(hostID, after.personID).first<{ found: number }>();
    if (bound) throw memberBound();
    throw error;
  }
  if (claimed) return membership(claim, state.personID);
  // Another request spent it first: this account's own other tap answers the same membership.
  const after = await invitationState(claim, env);
  if (!after.open) return membership(claim, after.personID);
  throw memberBound();
}

/// The Macs whose workrooms the signed-in account answers in, oldest binding first.
export async function listMemberships(request: Request, env: Env): Promise<Response> {
  const accountID = await signedInAccount(request, env);
  const rows = await env.DB.prepare(
    "SELECT b.host_id, h.display_name, b.person_id FROM member_bindings b JOIN hosts h ON h.id = b.host_id "
      + "WHERE b.account_id = ? AND h.revoked_at IS NULL ORDER BY b.created_at, b.host_id LIMIT ?",
  ).bind(accountID, maximumMembershipsPerAccount)
    .all<{ host_id: string; display_name: string; person_id: string }>();
  return json({
    memberships: rows.results.map((row) => ({
      hostID: row.host_id,
      displayName: row.display_name,
      personID: row.person_id,
    })),
  });
}

// A device signed into a member's account reaches the Mac through a claim, as an owner's device
// does (owner-link.ts): it names that Mac and that device, lasts two minutes and works once. The
// Mac redeems it with its host credential and learns which of its people signed in, and as whom.
// A claim is good only while the binding stands, so withdrawing the person or deleting the account
// ends every outstanding claim at once.

export async function issueMemberClaim(request: Request, env: Env, hostID: string): Promise<Response> {
  const accountID = await signedInAccount(request, env);
  if (!validateIdentifier(hostID)) throw new HttpError(400, "invalidHost", "Host ID is invalid");
  const body = await readJSON(request, 1024);
  assertExactKeys(body, ["deviceID"]);
  if (!validateIdentifier(body.deviceID)) throw new HttpError(400, "invalidRequest", "deviceID is invalid");
  if (await memberHostOwner(hostID, accountID, env) === null) {
    throw new HttpError(404, "hostNotFound", "Host was not found");
  }

  const now = Math.floor(Date.now() / 1000);
  const claim = randomToken("th_member_");
  const expiresAt = now + claimLifetimeSeconds;
  try {
    await env.DB.batch([
      env.DB.prepare(
        "DELETE FROM member_claims WHERE host_id = ? AND (expires_at <= ? OR redeemed_at IS NOT NULL)",
      ).bind(hostID, now),
      env.DB.prepare(
        "INSERT INTO member_claims (digest, host_id, account_id, device_id, expires_at, created_at) "
          + "VALUES (?, ?, ?, ?, ?, ?)",
      ).bind(await sha256Hex(claim), hostID, accountID, body.deviceID, expiresAt, now),
    ]);
  } catch (error) {
    if (String(error).includes("threading_member_claim_limit")) {
      throw new HttpError(429, "claimLimit", "Too many unused claims for this Mac");
    }
    throw error;
  }
  return json({ hostID, deviceID: body.deviceID, claim, expiresAt: expiresAt * 1000 }, 201);
}

/// The Mac's half: its host credential redeems a claim a member's device presented. One answer for
/// every refusal, so a Mac learns nothing about claims that are not its own.
export async function redeemMemberClaim(request: Request, env: Env, hostID: string): Promise<Response> {
  await authorizeHost(request, env, hostID);
  const body = await readJSON(request, 1024);
  assertExactKeys(body, ["claim", "deviceID"]);
  if (typeof body.claim !== "string" || !claimPattern.test(body.claim) || !validateIdentifier(body.deviceID)) {
    throw new HttpError(400, "invalidRequest", "Claim is invalid");
  }
  const now = Math.floor(Date.now() / 1000);
  const redeemed = await env.DB.prepare(
    "UPDATE member_claims SET redeemed_at = ? "
      + "WHERE digest = ? AND host_id = ? AND device_id = ? AND redeemed_at IS NULL AND expires_at > ? "
      + "AND EXISTS (SELECT 1 FROM member_bindings b WHERE b.host_id = member_claims.host_id "
      + "AND b.account_id = member_claims.account_id) "
      + "RETURNING account_id",
  ).bind(now, await sha256Hex(body.claim), hostID, body.deviceID, now)
    .first<{ account_id: string }>();
  // Read after the claim is spent: a binding withdrawn in between refuses it all the same.
  const member = redeemed
    ? await env.DB.prepare(
      "SELECT person_id, member_id FROM member_bindings WHERE host_id = ? AND account_id = ?",
    ).bind(hostID, redeemed.account_id).first<{ person_id: string; member_id: string }>()
    : null;
  if (!member) {
    throw new HttpError(404, "claimInvalid", "The claim has expired, was used, or is not for this Mac");
  }
  return json({ hostID, deviceID: body.deviceID, personID: member.person_id, member: member.member_id });
}

/// What the service holds for the Mac's people: the bindings, oldest first, and the invitations
/// nobody has claimed yet. The Mac reads this to learn of claims and of deleted accounts.
export async function listMembers(request: Request, env: Env, hostID: string): Promise<Response> {
  await authorizeHost(request, env, hostID);
  const now = Math.floor(Date.now() / 1000);
  const [bound, pending] = await env.DB.batch([
    env.DB.prepare(
      "SELECT person_id, member_id, created_at FROM member_bindings WHERE host_id = ? "
        + "ORDER BY created_at, person_id LIMIT ?",
    ).bind(hostID, maximumMembersPerHost),
    env.DB.prepare(
      "SELECT person_id, expires_at FROM member_invitations "
        + "WHERE host_id = ? AND claimed_at IS NULL AND expires_at > ? ORDER BY created_at, person_id LIMIT ?",
    ).bind(hostID, now, maximumPendingInvitationsPerHost),
  ]);
  const members = (bound?.results ?? []) as Array<{ person_id: string; member_id: string; created_at: number }>;
  const invitations = (pending?.results ?? []) as Array<{ person_id: string; expires_at: number }>;
  return json({
    members: members.map((row) => ({
      personID: row.person_id,
      member: row.member_id,
      boundAt: row.created_at * 1000,
    })),
    invitations: invitations.map((row) => ({ personID: row.person_id, expiresAt: row.expires_at * 1000 })),
  });
}

/// The Mac removes one of its people: the binding, the person's invitations and the account's
/// unused claims go, and every credential that account holds for this Mac ends with its push
/// registration. Credentials the Mac minted itself stay; it revokes those with its own route.
/// Idempotent, so it also withdraws an invitation nobody claimed, and a lost answer can be retried.
export async function withdrawMember(
  request: Request,
  env: Env,
  hostID: string,
  personID: string,
): Promise<Response> {
  await authorizeHost(request, env, hostID);
  person(personID);
  const now = Math.floor(Date.now() / 1000);
  // One transaction, every statement finding the account through the binding it deletes last.
  const boundAccount = "(SELECT account_id FROM member_bindings WHERE host_id = ? AND person_id = ?)";
  const heldDevices = "SELECT device_id FROM rendezvous_credentials WHERE host_id = ? "
    + `AND kind = 'device' AND revoked_at IS NULL AND holder_account_id = ${boundAccount}`;
  const results = await env.DB.batch([
    env.DB.prepare(
      "UPDATE push_registrations SET revoked_at = ?, updated_at = ? "
        + `WHERE host_id = ? AND revoked_at IS NULL AND device_id IN (${heldDevices})`,
    ).bind(now, now, hostID, hostID, hostID, personID),
    env.DB.prepare(
      "UPDATE rendezvous_credentials SET revoked_at = ? "
        + `WHERE host_id = ? AND kind = 'device' AND revoked_at IS NULL AND holder_account_id = ${boundAccount} `
        + "RETURNING device_id",
    ).bind(now, hostID, hostID, personID),
    env.DB.prepare(
      `DELETE FROM member_claims WHERE host_id = ? AND redeemed_at IS NULL AND account_id = ${boundAccount}`,
    ).bind(hostID, hostID, personID),
    env.DB.prepare("DELETE FROM member_bindings WHERE host_id = ? AND person_id = ?").bind(hostID, personID),
    env.DB.prepare("DELETE FROM member_invitations WHERE host_id = ? AND person_id = ?").bind(hostID, personID),
  ]);
  const revoked = (results[1]?.results ?? []) as Array<{ device_id: string }>;
  for (const deviceID of new Set(revoked.map((row) => row.device_id))) {
    await disconnectDevice(hostID, deviceID, env);
  }
  return new Response(null, { status: 204 });
}

/// Where an invitation stands for this account: open to claim, already this account's membership —
/// a repeated tap, or the other of two at once — or refused.
async function invitationState(claim: Claim, env: Env): Promise<{ open: boolean; personID: string }> {
  const invitation = await env.DB.prepare(
    "SELECT person_id, claimed_at, claimed_account_id FROM member_invitations "
      + "WHERE digest = ? AND host_id = ? AND expires_at > ?",
  ).bind(claim.digest, claim.hostID, claim.now).first<InvitationRow>();
  if (!invitation) throw invitationInvalid();
  const held = await env.DB.prepare(
    "SELECT person_id FROM member_bindings WHERE host_id = ? AND account_id = ?",
  ).bind(claim.hostID, claim.accountID).first<{ person_id: string }>();
  const personID = invitation.person_id;
  if (invitation.claimed_at !== null) {
    if (invitation.claimed_account_id === claim.accountID && held?.person_id === personID) {
      return { open: false, personID };
    }
    throw new HttpError(409, "invitationClaimed", "Someone has already accepted this invitation");
  }
  if (held) {
    if (held.person_id === personID) return { open: false, personID };
    throw new HttpError(409, "accountBound", "This account is already one of this Mac's people");
  }
  return { open: true, personID };
}

function membership(claim: Claim, personID: string): Response {
  return json({ hostID: claim.hostID, personID, displayName: claim.displayName });
}

/// The Mac's own host credential, for this Mac alone.
async function authorizeHost(request: Request, env: Env, hostID: string): Promise<void> {
  const token = bearerToken(request);
  if (!token.startsWith("th_host_")) throw new HttpError(401, "unauthorized", "A host credential is required");
  const principal = await authorizeRendezvousCredential(token, "host", env);
  if (principal.kind !== "host" || principal.hostID !== hostID) {
    throw new HttpError(403, "forbidden", "Host credential does not match");
  }
}

/// The account a person signed into. A Mac's own installation session is not a person.
async function signedInAccount(request: Request, env: Env): Promise<string> {
  const principal = await authenticateAccess(request, env);
  if (principal.accountID.startsWith("anon_")) {
    throw new HttpError(403, "accountRequired", "Sign in to join a workroom");
  }
  return principal.accountID;
}

function person(value: unknown): string {
  if (typeof value !== "string" || !personIDPattern.test(value)) {
    throw new HttpError(400, "invalidRequest", "personID is invalid");
  }
  return value;
}

function memberBound(): HttpError {
  return new HttpError(409, "memberBound", "Someone has already accepted an invitation for this person");
}

function invitationInvalid(): HttpError {
  return new HttpError(404, "invitationInvalid", "The invitation has expired, was withdrawn, or is not for this Mac");
}
