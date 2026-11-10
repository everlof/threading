-- Expand-compatible: three new tables the previous Worker never reads.

-- An invitation a Mac registers for one of its workroom people, named only by the person id the
-- Mac chose. It carries no access: a person claims it by signing in, which binds their account to
-- that person (member_bindings). A claimed or expired row stays until its own expiry so a repeated
-- tap can be answered, then the Mac's next invitation or the daily cleanup deletes it.
CREATE TABLE member_invitations (
    digest TEXT PRIMARY KEY,
    host_id TEXT NOT NULL REFERENCES hosts(id) ON DELETE CASCADE,
    person_id TEXT NOT NULL,
    expires_at INTEGER NOT NULL,
    created_at INTEGER NOT NULL,
    claimed_at INTEGER,
    claimed_account_id TEXT REFERENCES accounts(id) ON DELETE SET NULL
) STRICT;

CREATE INDEX member_invitations_person_idx ON member_invitations(host_id, person_id);
CREATE INDEX member_invitations_host_idx ON member_invitations(host_id, expires_at);

-- Unclaimed invitations per Mac stay bounded however fast a Mac asks.
CREATE TRIGGER member_invitations_limit_before_insert
BEFORE INSERT ON member_invitations
WHEN (SELECT COUNT(*) FROM member_invitations
      WHERE host_id = NEW.host_id AND claimed_at IS NULL AND expires_at > unixepoch()) >= 32
BEGIN
    SELECT RAISE(ABORT, 'threading_member_invitation_limit');
END;

-- An account that answers for one of a Mac's people. One binding per person and one per account on
-- each Mac. member_id is the account as that Mac alone sees it (crypto.ts), so the Mac never holds
-- the account id and two Macs cannot match up a person. Deleting the account deletes its bindings.
CREATE TABLE member_bindings (
    host_id TEXT NOT NULL REFERENCES hosts(id) ON DELETE CASCADE,
    person_id TEXT NOT NULL,
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    member_id TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    PRIMARY KEY (host_id, person_id),
    UNIQUE (host_id, account_id)
) STRICT;

CREATE INDEX member_bindings_account_idx ON member_bindings(account_id);

CREATE TRIGGER member_bindings_host_limit_before_insert
BEFORE INSERT ON member_bindings
WHEN (SELECT COUNT(*) FROM member_bindings WHERE host_id = NEW.host_id) >= 64
BEGIN
    SELECT RAISE(ABORT, 'threading_member_limit');
END;

CREATE TRIGGER member_bindings_account_limit_before_insert
BEFORE INSERT ON member_bindings
WHEN (SELECT COUNT(*) FROM member_bindings WHERE account_id = NEW.account_id) >= 64
BEGIN
    SELECT RAISE(ABORT, 'threading_membership_limit');
END;

-- A one-use, two-minute claim the service issues to a device signed into a member's account, for
-- one device on that one Mac. The Mac redeems it with its host credential and learns which of its
-- people signed in; the claim is good only while the binding stands.
CREATE TABLE member_claims (
    digest TEXT PRIMARY KEY,
    host_id TEXT NOT NULL REFERENCES hosts(id) ON DELETE CASCADE,
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    device_id TEXT NOT NULL,
    expires_at INTEGER NOT NULL,
    created_at INTEGER NOT NULL,
    redeemed_at INTEGER
) STRICT;

CREATE INDEX member_claims_host_idx ON member_claims(host_id, expires_at);
CREATE INDEX member_claims_account_idx ON member_claims(account_id);

-- Outstanding claims per Mac stay bounded however many members ask.
CREATE TRIGGER member_claims_limit_before_insert
BEFORE INSERT ON member_claims
WHEN (SELECT COUNT(*) FROM member_claims
      WHERE host_id = NEW.host_id AND redeemed_at IS NULL AND expires_at > unixepoch()) >= 16
BEGIN
    SELECT RAISE(ABORT, 'threading_member_claim_limit');
END;
