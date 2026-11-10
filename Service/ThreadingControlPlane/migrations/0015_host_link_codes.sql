-- A one-use, five-minute code a Mac issues with its own host credential so that its owner's
-- signed-in phone can link it to the owner's account (owner-link.ts). It stands in for the
-- installation secret, which never leaves the Mac.
CREATE TABLE host_link_codes (
    digest TEXT PRIMARY KEY,
    host_id TEXT NOT NULL REFERENCES hosts(id) ON DELETE CASCADE,
    expires_at INTEGER NOT NULL,
    created_at INTEGER NOT NULL,
    redeemed_at INTEGER
) STRICT;

CREATE INDEX host_link_codes_host_idx ON host_link_codes(host_id, expires_at);

CREATE TRIGGER host_link_codes_limit_before_insert
BEFORE INSERT ON host_link_codes
WHEN (SELECT COUNT(*) FROM host_link_codes
      WHERE host_id = NEW.host_id AND redeemed_at IS NULL AND expires_at > unixepoch()) >= 4
BEGIN
    SELECT RAISE(ABORT, 'threading_link_code_limit');
END;
