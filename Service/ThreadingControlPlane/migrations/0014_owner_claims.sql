-- A one-use, two-minute claim the service issues to a device signed into a Mac's owner account,
-- for one device on that one Mac. The Mac redeems it with its host credential before it treats
-- the device as an owner device; the service only says who signed in, the Mac decides.
CREATE TABLE owner_claims (
    digest TEXT PRIMARY KEY,
    host_id TEXT NOT NULL REFERENCES hosts(id) ON DELETE CASCADE,
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    device_id TEXT NOT NULL,
    expires_at INTEGER NOT NULL,
    created_at INTEGER NOT NULL,
    redeemed_at INTEGER
) STRICT;

CREATE INDEX owner_claims_host_idx ON owner_claims(host_id, expires_at);
CREATE INDEX owner_claims_account_idx ON owner_claims(account_id);

-- Outstanding claims per Mac stay bounded however fast an account asks.
CREATE TRIGGER owner_claims_limit_before_insert
BEFORE INSERT ON owner_claims
WHEN (SELECT COUNT(*) FROM owner_claims
      WHERE host_id = NEW.host_id AND redeemed_at IS NULL AND expires_at > unixepoch()) >= 16
BEGIN
    SELECT RAISE(ABORT, 'threading_owner_claim_limit');
END;
