#!/usr/bin/env python3
"""Prepare, validate and publish supported agent versions independently of an app release.

prepare reads publisher metadata only. publish runs the real installer/native handshake and
adapter tests before signing one envelope with Threading's existing release key. The dedicated
GitHub prerelease never becomes the app's latest release or changes its Sparkle feed.
"""
from __future__ import annotations

import argparse
import base64
import contextlib
import hashlib
import json
import os
from pathlib import Path
import re
import selectors
import subprocess
import tempfile
import time
import urllib.request

ROOT = Path(__file__).resolve().parent.parent
CATALOG_TAG = "agent-clients"
COMPATIBILITY = 1
MAX_METADATA = 256 * 1024
PACKAGES = {"claude": "@anthropic-ai/claude-code", "codex": "@openai/codex"}


def metadata(package: str, version: str) -> dict:
    request = urllib.request.Request(f"https://registry.npmjs.org/{package}/{version}",
                                     headers={"User-Agent": "Threading-AgentTools/1.0"})
    with urllib.request.urlopen(request, timeout=15) as response:
        data = response.read(MAX_METADATA + 1)
    if len(data) > MAX_METADATA:
        raise ValueError("publisher metadata exceeds the size limit")
    return json.loads(data)


def release(provider: str, version: str) -> dict:
    package = PACKAGES[provider]
    if version == "latest":
        version = metadata(package, "latest")["version"]
    if not re.fullmatch(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)", version):
        raise ValueError("only exact stable versions may be approved")
    if provider == "claude":
        package += "-darwin-arm64"
        native_version = version
    else:
        native_version = version + "-darwin-arm64"
    document = metadata(package, native_version)
    url = f"https://registry.npmjs.org/{package}/-/{package.rsplit('/', 1)[-1]}-{native_version}.tgz"
    integrity = document["dist"]["integrity"]
    if document["name"] != package or document["version"] != native_version \
            or document.get("os") != ["darwin"] or document.get("cpu") != ["arm64"] \
            or document["dist"]["tarball"] != url or not integrity.startswith("sha512-") \
            or len(base64.b64decode(integrity[7:], validate=True)) != 64:
        raise ValueError("publisher native artifact did not match the expected identity")
    return {"provider": provider, "version": version, "archiveURL": url, "integrity": integrity}


def prepare(args: argparse.Namespace) -> None:
    tracks = []
    if args.base:
        tracks = json.loads(args.base.read_text())["tracks"]
        tracks = [track for track in tracks if track["compatibilityVersion"] != COMPATIBILITY]
    tracks.append({"compatibilityVersion": COMPATIBILITY,
                   "releases": [release(provider, getattr(args, provider)) for provider in PACKAGES]})
    now = int(time.time())
    payload = {"schemaVersion": 1, "publishedAt": now,
               "expiresAt": now + args.days * 86400, "tracks": tracks}
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(payload, indent=2, sort_keys=True) + "\n")
    print(f"Candidate written to {args.output}. It is not approved or published.")


def probe(provider: str, executable: str) -> None:
    """No login, prompt, account environment, or user configuration is provided to the client."""
    with tempfile.TemporaryDirectory(prefix="threading-agent-probe-") as home:
        # Codex requires an explicitly supplied CODEX_HOME to exist before startup.
        (Path(home) / "codex").mkdir(mode=0o700)
        env = {"HOME": home, "TMPDIR": home, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
               "CODEX_HOME": home + "/codex", "CLAUDE_CONFIG_DIR": home + "/claude",
               "DISABLE_AUTOUPDATER": "1", "DISABLE_UPDATES": "1",
               "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1"}
        if provider == "codex":
            args = [executable, "app-server"]
            request = {"id": 1, "method": "initialize", "params": {
                "clientInfo": {"name": "threading", "title": "Threading", "version": "catalog-smoke"},
                "capabilities": {"experimentalApi": True}}}
        else:
            args = [executable, "-p", "--input-format", "stream-json", "--output-format", "stream-json",
                    "--verbose", "--no-session-persistence"]
            request = {"type": "control_request", "request_id": "catalog-smoke",
                       "request": {"subtype": "initialize"}}
        process = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.DEVNULL, env=env, cwd=home)
        selector = selectors.DefaultSelector()
        try:
            process.stdin.write((json.dumps(request) + "\n").encode())
            process.stdin.flush()
            selector.register(process.stdout, selectors.EVENT_READ)
            deadline = time.monotonic() + 20
            pending = b""
            total = 0
            while time.monotonic() < deadline:
                if not selector.select(timeout=max(0, deadline - time.monotonic())):
                    break
                chunk = os.read(process.stdout.fileno(), 4096)
                if not chunk:
                    break
                total += len(chunk)
                if total > 256 * 1024:
                    raise ValueError("native initialization exceeded the output limit")
                pending += chunk
                while b"\n" in pending:
                    line, pending = pending.split(b"\n", 1)
                    try:
                        message = json.loads(line)
                    except (ValueError, UnicodeError):
                        continue
                    if provider == "codex" and message.get("id") == 1:
                        if "result" not in message or "error" in message:
                            raise ValueError("Codex initialization refused")
                        print("Codex native initialization passed")
                        return
                    if provider == "claude" and message.get("type") == "control_response":
                        response = message.get("response", {})
                        if response.get("request_id") == "catalog-smoke":
                            if response.get("subtype") != "success":
                                raise ValueError("Claude initialization refused")
                            print("Claude native initialization passed")
                            return
            raise ValueError(f"{provider} did not complete native initialization")
        finally:
            process.terminate()
            try:
                process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=3)
            selector.close()
            with contextlib.suppress(BrokenPipeError):
                process.stdin.close()
            process.stdout.close()


def publish(args: argparse.Namespace) -> None:
    from package_native_plugins import sign
    payload = args.payload.read_bytes()
    if len(payload) > 48 * 1024:
        raise ValueError("candidate exceeds payload limit")
    document = json.loads(payload)
    if document["expiresAt"] <= time.time() + 86400:
        raise ValueError("candidate expires in less than a day; prepare a fresh one")
    with tempfile.TemporaryDirectory(prefix="threading-agent-catalog-") as scratch:
        frozen = Path(scratch) / "candidate.json"
        frozen.write_bytes(payload)
        receipt = Path(scratch) / "validated.json"
        env = dict(os.environ, THREADING_AGENT_CATALOG_CANDIDATE=str(frozen),
                   THREADING_AGENT_CATALOG_RECEIPT=str(receipt))
        subprocess.run([str(ROOT / "scripts/test.sh"), "fast",
                        "-only-testing:ThreadingTests/ManagedAgentRuntimeTests/testCandidateCatalogInstallsAndInitializesWithoutCredentials",
                        "-only-testing:ThreadingTests/ManagedAgentReleaseResolverTests",
                        "-only-testing:ThreadingTests/ManagedAgentAutomaticUpdatesTests",
                        "-only-testing:ThreadingTests/AgentStreamTransportTests",
                        "-only-testing:ThreadingTests/StreamSessionLifecycleTests",
                        "-only-testing:ThreadingTests/CodexTerminalLaunchTests",
                        "-only-testing:ThreadingTests/ClaudeStreamContentTests"],
                       cwd=ROOT, env=env, check=True)
        if not receipt.is_file() or json.loads(receipt.read_text()).get("payloadSHA256") != hashlib.sha256(payload).hexdigest():
            raise ValueError("the candidate installer/initialization test did not validate these exact bytes")
        signature = sign(frozen, args.sparkle_bin, args.account, args.app)
        envelope = Path(scratch) / "managed-agents.json"
        envelope.write_text(json.dumps({"payload": base64.b64encode(payload).decode(), "signature": signature}) + "\n")
        repository = "everlof/threading"
        found = subprocess.run(["gh", "release", "view", CATALOG_TAG, "--repo", repository,
                                "--json", "isPrerelease,isDraft"], capture_output=True, text=True)
        if found.returncode:
            # Authentication/network errors must not be interpreted as a missing release.
            raise ValueError("Create the agent-clients GitHub prerelease with --latest=false before publishing")
        state = json.loads(found.stdout)
        if state != {"isDraft": False, "isPrerelease": True}:
            raise ValueError("agent-clients must be a published prerelease, never the app's latest stable release")
        subprocess.run(["gh", "release", "upload", CATALOG_TAG, str(envelope), "--clobber",
                        "--repo", repository], check=True)
        request = urllib.request.Request(
            f"https://github.com/{repository}/releases/download/{CATALOG_TAG}/managed-agents.json",
            headers={"Cache-Control": "no-cache"})
        with urllib.request.urlopen(request, timeout=30) as response:
            downloaded = response.read(64 * 1024 + 1)
        if downloaded != envelope.read_bytes():
            raise ValueError("published catalog did not match the signed envelope; inspect the release asset")
        print("Published signed supported-agent catalog; no app release was created.")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    candidate = commands.add_parser("prepare")
    candidate.add_argument("--claude", default="latest")
    candidate.add_argument("--codex", default="latest")
    candidate.add_argument("--base", type=Path, help="existing payload whose older compatibility tracks must be preserved")
    candidate.add_argument("--days", type=int, choices=range(1, 91), default=30)
    candidate.add_argument("--output", type=Path, required=True)
    publishing = commands.add_parser("publish")
    publishing.add_argument("--payload", type=Path, required=True)
    publishing.add_argument("--app", type=Path, required=True, help="Threading.app containing the expected signing public key")
    publishing.add_argument("--sparkle-bin", type=Path, required=True)
    publishing.add_argument("--account", default="mjukis-threading")
    smoke = commands.add_parser("probe")
    smoke.add_argument("provider", choices=list(PACKAGES))
    smoke.add_argument("executable")
    args = parser.parse_args()
    if args.command == "prepare": prepare(args)
    elif args.command == "publish": publish(args)
    else: probe(args.provider, args.executable)


if __name__ == "__main__":
    main()
