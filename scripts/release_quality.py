#!/usr/bin/env python3
"""Local evidence that the complete release CI gate passed for these exact inputs."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
FULL_GATE = ["scripts/ci.sh", "--full-release"]


class ReceiptError(Exception):
    pass


class CommandError(ReceiptError):
    """Keep subprocess diagnostics separate from the compact release result."""
    def __init__(self, program: str, result: subprocess.CompletedProcess):
        self.summary = f"{program} failed ({result.returncode})"
        super().__init__(f"{self.summary}: {result.stderr[-1000:].strip()}")


def command(root: Path, *arguments: str, env=None) -> str:
    result = subprocess.run(arguments, cwd=root, env=env, capture_output=True, text=True)
    if result.returncode:
        raise CommandError(arguments[0], result)
    return result.stdout.strip()


def source_tree(root: Path) -> str:
    """Include staged, unstaged and new files without changing the developer's index."""
    with tempfile.TemporaryDirectory(prefix="threading-release-index-") as directory:
        env = dict(os.environ, GIT_INDEX_FILE=str(Path(directory) / "index"))
        command(root, "git", "read-tree", "HEAD", env=env)
        command(root, "git", "add", "-A", env=env)
        return command(root, "git", "write-tree", env=env)


def runtime_context(root: Path) -> dict:
    runtimes = json.loads(command(root, "xcrun", "simctl", "list", "runtimes", "--json"))
    overrides = {name: os.environ.get(name, "") for name in (
        "DEVELOPER_DIR", "TOOLCHAINS", "SDKROOT", "XCODE_XCCONFIG_FILE", "CC", "CXX",
        "CFLAGS", "CPPFLAGS", "LDFLAGS", "SWIFT_VERSION", "SWIFT_STRICT_CONCURRENCY",
        "NODE_ENV", "CI", "TZ", "LANG", "LC_ALL",
        "THREADING_MOBILE_TEST_DESTINATION", "THREADING_CONNECTIVITY_SIMULATOR_DESTINATION",
        "THREADING_RENDER_OUT", "THREADING_UI_EVIDENCE_OUT", "THREADING_MOBILE_UI_EVIDENCE_ID",
        "THREADING_MOBILE_DEMO",
    )}
    overrides.update({name: value for name, value in os.environ.items()
                      if name.startswith(("TEST_RUNNER_", "THREADING_TEST_"))
                      and name != "THREADING_TEST_RUN_TOKEN"})
    return {
        "macos": platform.mac_ver()[0], "machine": platform.machine(),
        "xcode": command(root, "xcodebuild", "-version"),
        "swift": command(root, "xcrun", "swift", "--version"),
        "node": command(root, "node", "--version"),
        "npm": command(root, "npm", "--version"),
        "git": command(root, "git", "--version"),
        "ruby": command(root, "ruby", "--version"),
        "swiftlint": command(root, "swiftlint", "version"),
        "python": sys.version, "python_executable": str(Path(sys.executable).resolve()),
        "destination": os.environ.get("THREADING_MOBILE_TEST_DESTINATION", ""),
        "runtimes": sorted([r["identifier"], r.get("buildversion"), r.get("isAvailable")]
                           for r in runtimes["runtimes"]),
        "overrides_sha256": hashlib.sha256(json.dumps(overrides, sort_keys=True).encode()).hexdigest(),
    }


def fingerprint(root: Path, *, tree: str | None = None, context: dict | None = None) -> dict:
    children = command(root, "git", "submodule", "status", "--recursive")
    if any(line[:1] in {"+", "-", "U"} for line in children.splitlines()):
        raise ReceiptError("Submodules are not at their recorded commits")
    if command(root, "git", "submodule", "foreach", "--quiet", "--recursive", "git status --porcelain"):
        raise ReceiptError("Submodule source changed")
    return {"checkout": str(root.resolve()), "tree": tree or source_tree(root), "submodules": children,
            "environment": runtime_context(root) if context is None else context}


def input_key(inputs: dict) -> str:
    return "release-quality-v1:" + hashlib.sha256(json.dumps(inputs, sort_keys=True).encode()).hexdigest()


def log_digest(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def write_receipt(root: Path, path: Path, record: dict, inputs: dict) -> None:
    if (record.get("status"), record.get("exit_code"), record.get("command"), record.get("input")) != (
        "passed", 0, FULL_GATE, input_key(inputs)
    ):
        raise ReceiptError("Only a successful complete release CI run can issue a quality receipt")
    if fingerprint(root) != inputs:
        raise ReceiptError("Inputs changed while issuing quality evidence")
    log = Path(record["log"]).resolve()
    receipt = {"schema": 1, "gate": FULL_GATE, "inputs": inputs,
               "log": str(log), "log_sha256": log_digest(log)}
    temporary = path.with_suffix(".tmp")
    temporary.write_text(json.dumps(receipt, indent=2) + "\n")
    temporary.chmod(0o600)
    temporary.replace(path)


def verify_receipt(root: Path, path: Path, *, inputs: dict | None = None, allow_dirty=False) -> None:
    try:
        receipt = json.loads(path.read_text())
        if receipt["schema"] != 1 or receipt["gate"] != FULL_GATE:
            raise ReceiptError("Receipt does not cover the complete Mac and iOS release gate")
        actual = fingerprint(root) if inputs is None else inputs
        if receipt["inputs"] != actual:
            raise ReceiptError("Code, submodules, simulator or build tools changed since CI passed")
        if not allow_dirty and command(root, "git", "status", "--porcelain"):
            raise ReceiptError("Publication requires a clean checkout")
        if log_digest(Path(receipt["log"])) != receipt["log_sha256"]:
            raise ReceiptError("The recorded CI log changed")
    except (OSError, ValueError, KeyError, TypeError) as error:
        raise ReceiptError(f"Quality evidence is missing or invalid: {error}") from error


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("receipt", type=Path)
    args = parser.parse_args()
    verify_receipt(ROOT, args.receipt)
    print("release-quality: verified complete Mac/iOS CI evidence for this checkout and toolchain")


if __name__ == "__main__":
    try:
        main()
    except ReceiptError as error:
        sys.exit(f"release-quality: {error}")
