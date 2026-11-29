#!/usr/bin/env bash
# The companion repository owns private files, encryption and its publication policy.
set -euo pipefail
repository_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
private_workspace="$(git -C "$repository_directory" config --get threading.privateWorkspace || true)"
if [[ -z "$private_workspace" || ! -f "$private_workspace/tools/workspace.py" ]]; then
    echo "Private workspace is not linked. See docs/development/private-workspace.md." >&2
    exit 1
fi
exec python3 "$private_workspace/tools/workspace.py" "$@"
