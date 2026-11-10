-- Expand-compatible: the previous Worker ignores both columns during rollout.

-- An accountless Mac linked to its owner's account. The installation secret stays the Mac's own
-- credential and keeps working; only the host's owner moves, once, from its anon_ account. When the
-- owner's account is deleted its hosts go with it and the Mac falls back to accountless.
ALTER TABLE anonymous_host_identities
    ADD COLUMN linked_account_id TEXT REFERENCES accounts(id) ON DELETE SET NULL;

-- The account a device credential was issued to, when a signed-in device asked for it rather than
-- the Mac minting it for a device it paired itself. Deleting that account deletes its credentials.
ALTER TABLE rendezvous_credentials
    ADD COLUMN holder_account_id TEXT REFERENCES accounts(id) ON DELETE CASCADE;

CREATE INDEX rendezvous_credentials_holder_idx
    ON rendezvous_credentials(holder_account_id)
    WHERE holder_account_id IS NOT NULL;
