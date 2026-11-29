# Private development workspace

Product code belongs in this repository. Private research, unpublished content, local service
configuration and recovery archives belong in the separate private companion repository.
The companion has independent Git history and only its private remote; do not merge its main
branch into the public repository or add a public push URL to it.

The companion's `README.md`, `AGENTS.md`, configuration and tools define the private workflow.
Its installer records the local path in this checkout's `threading.privateWorkspace` Git
configuration. This setting is local and must be installed again after cloning on a new machine.

```bash
scripts/private_workspace.sh status
scripts/private_workspace.sh snapshot  # prepare a local recovery snapshot
scripts/private_workspace.sh sync      # snapshot, check, commit and push to the private remote
```

Use `sync` after work that changes local configuration, private documents, experiments or
unpublished code, and before replacing the computer. This is an explicit command, not a
background upload or a commit hook on the product repository. Normal product pushes still use
the product repository's own publication gates.

Code history is preserved with immutable archive references, including local branches, tags,
stashes, detached worktree heads and reflog tips. Private configuration and uncommitted work are
encrypted before entering Git. Private research is editable in the companion's `workspace/`
directory. `.marketing` may be linked to that location locally; keep the link Git-ignored.

The private pre-push hook checks the exact repository identity and current private visibility,
requires GitHub Actions to be disabled for the archive, and scans history for secrets. Its
pre-commit hook also refuses unapproved plaintext paths. Never bypass these hooks to publish a
private workspace. Encryption identities stay outside both repositories.

Restoration is documented and tested in the companion. A successful push proves the remote
has the snapshot; it does not prove the decryption key survived elsewhere. Before erasing a
computer, verify the key is in a password manager or other independent backup and perform a
restore from a fresh clone. macOS Keychain identities, app databases and account transcripts
outside the configured archive paths need their own backup.
