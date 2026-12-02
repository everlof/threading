#!/usr/bin/env python3
"""Temporary, signed iPhone downloads. Standard library only; run with --help."""
import argparse
import datetime as dt
import hashlib
import html
import http.server
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import secrets
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
import urllib.error
import urllib.request
import zipfile

MAX_IPA = 512 * 1024 * 1024
MAX_EXPANDED = 2 * 1024 * 1024 * 1024
MAX_ENTRIES = 20_000
CHUNK = 64 * 1024
MAX_CLIENTS = 4
MAX_SECONDS = 3600
STATE = "install.json"
DEFAULT_TUNNEL_CONFIG = Path.home() / "Library/Application Support/Threading/ios-install/tunnel.json"


def read_tunnel_config(path):
    """One operator-owned hostname/connector; never borrow the app's remote-access tunnel."""
    if path.stat().st_size > 8192:
        raise ValueError("Named tunnel configuration exceeds 8 KiB.")
    value = json.loads(path.read_text())
    if not isinstance(value, dict) or set(value) != {"origin", "tunnel_id", "port", "token_file"}:
        raise ValueError("Named tunnel configuration needs origin, tunnel_id, port and token_file.")
    origin = value["origin"]
    if not isinstance(origin, str) or not re.fullmatch(r"https://[a-z0-9](?:[a-z0-9.-]{0,251}[a-z0-9])?", origin):
        raise ValueError("Named tunnel origin must be an HTTPS hostname without a path or port.")
    if not isinstance(value["tunnel_id"], str) or not re.fullmatch(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", value["tunnel_id"]):
        raise ValueError("Named tunnel id must be a UUID.")
    if type(value["port"]) is not int or not 1024 <= value["port"] <= 65535:
        raise ValueError("Named tunnel port must be between 1024 and 65535.")
    if not isinstance(value["token_file"], str):
        raise ValueError("Named tunnel token_file must be an absolute private file path.")
    token_file = Path(value["token_file"]).expanduser()
    if not token_file.is_absolute() or not token_file.is_file():
        raise ValueError("Named tunnel token_file must be an absolute private file path.")
    token_stat = token_file.stat()
    if token_stat.st_uid != os.getuid() or token_stat.st_mode & 0o077 or not 1 <= token_stat.st_size <= 4096:
        raise ValueError("Named tunnel token file must be owned by this user, mode 0600, and at most 4 KiB.")
    value["token_file"] = str(token_file)
    return value


def timestamp():
    return dt.datetime.now(dt.timezone.utc).isoformat()


def write_state(directory, value):
    temporary = directory / "install.pending"
    temporary.write_text(json.dumps(value, indent=2) + "\n")
    temporary.replace(directory / STATE)


def read_state(directory):
    return json.loads((directory / STATE).read_text())


def digest(path):
    value = hashlib.sha256()
    with path.open("rb") as source:
        for block in iter(lambda: source.read(CHUNK), b""):
            value.update(block)
    return value.hexdigest()


def command(argv):
    result = subprocess.run(argv, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=60)
    if result.returncode:
        raise ValueError("Signing check failed: " + Path(argv[0]).name + ". Re-export a signed development or ad-hoc IPA.")
    return result.stdout


def inspect_ipa(ipa, device):
    """Validate the exact staged bytes before publishing any route, without running app code."""
    if not device or not re.fullmatch(r"[A-Za-z0-9-]{8,80}", device):
        raise ValueError("Supply the registered iPhone UDID with --device-udid.")
    if not 0 < ipa.stat().st_size <= MAX_IPA:
        raise ValueError("IPA must be between 1 byte and 512 MiB.")
    with tempfile.TemporaryDirectory(prefix="threading-ipa-") as temporary:
        root = Path(temporary)
        with zipfile.ZipFile(ipa) as archive:
            entries = archive.infolist()
            if len(entries) > MAX_ENTRIES or sum(e.file_size for e in entries) > MAX_EXPANDED:
                raise ValueError("IPA exceeds extraction bounds (20,000 entries / 2 GiB).")
            seen = set()
            for entry in entries:
                name = PurePosixPath(entry.filename)
                mode = entry.external_attr >> 16
                if (name.is_absolute() or ".." in name.parts or "\\" in entry.filename
                        or stat.S_ISLNK(mode) or entry.filename in seen):
                    raise ValueError("IPA contains an unsafe or duplicate archive entry.")
                seen.add(entry.filename)
            archive.extractall(root)
        apps = list((root / "Payload").glob("*.app"))
        if len(apps) != 1:
            raise ValueError("Expected exactly one Payload/*.app.")
        app = apps[0]
        info = plistlib.loads((app / "Info.plist").read_bytes())
        command(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)])
        profiles = [app / "embedded.mobileprovision"]
        profiles.extend(p / "embedded.mobileprovision" for p in app.rglob("*.appex"))
        earliest = None
        development = False
        for profile_path in profiles:
            if not profile_path.is_file():
                raise ValueError("Missing embedded provisioning profile.")
            profile = plistlib.loads(command(["/usr/bin/security", "cms", "-D", "-i", str(profile_path)]))
            expiry = profile["ExpirationDate"].replace(tzinfo=dt.timezone.utc)
            if expiry <= dt.datetime.now(dt.timezone.utc):
                raise ValueError("Provisioning profile has expired.")
            if device not in profile.get("ProvisionedDevices", []):
                raise ValueError("The iPhone UDID is not in every app/extension profile. Re-export for that device.")
            earliest = min(earliest, expiry) if earliest else expiry
            development |= bool(profile.get("Entitlements", {}).get("get-task-allow"))
        for key in ("CFBundleIdentifier", "CFBundleVersion"):
            if not isinstance(info.get(key), str) or not re.fullmatch(r"[A-Za-z0-9.-]{1,200}", info[key]):
                raise ValueError("IPA has invalid bundle metadata.")
        title = info.get("CFBundleDisplayName") or info.get("CFBundleName") or info["CFBundleIdentifier"]
        title = " ".join(str(title).split())[:120]
        title = "".join(c for c in title if ord(c) >= 32 and ord(c) != 127)
        return {"title": title, "bundle_id": info["CFBundleIdentifier"], "build": info["CFBundleVersion"],
                "bytes": ipa.stat().st_size, "sha256": digest(ipa), "profile_expires": earliest.isoformat(),
                "developer_mode_required": development, "signature_verified": True}


def make_routes(origin, token, metadata, ipa):
    base = origin + "/" + token
    manifest_url = base + "/manifest.plist"
    install_url = "itms-services://?action=download-manifest&url=" + urllib.parse.quote(manifest_url, safe="")
    manifest = plistlib.dumps({"items": [{
        "assets": [{"kind": "software-package", "url": base + "/app.ipa"}],
        "metadata": {"bundle-identifier": metadata["bundle_id"], "bundle-version": metadata["build"],
                     "kind": "software", "title": metadata["title"]}}]})
    title = html.escape(metadata["title"])
    page = ("<!doctype html><html lang=en><meta charset=utf-8>"
            "<meta name=viewport content='width=device-width,initial-scale=1'>"
            "<title>Install " + title + "</title><style>html{color-scheme:light dark;font:18px system-ui}"
            "body{max-width:32rem;margin:3rem auto;padding:0 1rem;line-height:1.5}"
            "a{display:block;padding:1rem;border:1px solid;text-align:center}</style>"
            "<h1>" + title + "</h1><p>Build " + html.escape(metadata["build"]) + "</p>"
            '<a href="' + html.escape(install_url, quote=True) + '">Install app</a>'
            "<p>Confirm with iOS, then open the app from your Home Screen. "
            "The download works over cellular or Wi-Fi while the hosting Mac is awake.</p>"
            "<p>Link expires " + html.escape(metadata["expires"]) + ".</p></html>").encode()
    label = metadata["title"].replace("[", "").replace("]", "") + " (Build " + metadata["build"] + ")"
    metadata.update(install_url=install_url, manifest_url=manifest_url, page_url=base + "/",
                    markdown="[" + label + "](" + install_url + ")")
    return {"/" + token + "/": ("text/html; charset=utf-8", page),
            "/" + token + "/manifest.plist": ("text/xml; charset=utf-8", manifest),
            "/" + token + "/app.ipa": ("application/octet-stream", ipa)}


def byte_range(value, size):
    if value is None:
        return 0, size - 1, 200
    match = re.fullmatch(r"bytes=(\d*)-(\d*)", value)
    if not match or not any(match.groups()):
        raise ValueError("Invalid range")
    first, last = match.groups()
    if not first:
        count = int(last)
        if count <= 0:
            raise ValueError("Invalid suffix")
        start, end = max(0, size - count), size - 1
    else:
        start, end = int(first), min(int(last), size - 1) if last else size - 1
    if not 0 <= start <= end < size:
        raise ValueError("Unsatisfiable range")
    return start, end, 206


class DownloadServer(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, routes, deadline, port=0):
        self.routes, self.deadline = routes, deadline
        self.slots = threading.BoundedSemaphore(MAX_CLIENTS)
        super().__init__(("127.0.0.1", port), DownloadHandler)

    def process_request(self, request, address):
        if not self.slots.acquire(blocking=False):
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, address)
        except BaseException:
            self.slots.release()
            raise

    def process_request_thread(self, request, address):
        try:
            super().process_request_thread(request, address)
        finally:
            self.slots.release()

    def handle_error(self, request, address):
        pass  # No request URLs, peer addresses or bearer paths in process output.


class DownloadHandler(http.server.BaseHTTPRequestHandler):
    def setup(self):
        self.request.settimeout(15)
        super().setup()

    def log_message(self, *args):
        pass

    def do_GET(self):
        self.respond(True)

    def do_HEAD(self):
        self.respond(False)

    def respond(self, body):
        if time.monotonic() >= self.server.deadline:
            self.send_error(410)
            return
        # Exact matching: no directory server, traversal decoding or proxy/control endpoints.
        item = self.server.routes.get(self.path)
        if item is None:
            self.send_error(404)
            return
        mime, source = item
        size = source.stat().st_size if isinstance(source, Path) else len(source)
        try:
            start, end, status = byte_range(self.headers.get("Range"), size)
        except ValueError:
            self.send_response(416)
            self.send_header("Content-Range", "bytes */" + str(size))
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        self.send_response(status)
        for key, value in {"Content-Type": mime, "Content-Length": str(end - start + 1),
                           "Cache-Control": "private, no-store", "Referrer-Policy": "no-referrer",
                           "X-Content-Type-Options": "nosniff", "X-Robots-Tag": "noindex, nofollow",
                           "Accept-Ranges": "bytes", "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'"}.items():
            self.send_header(key, value)
        if status == 206:
            self.send_header("Content-Range", "bytes %d-%d/%d" % (start, end, size))
        self.end_headers()
        if not body:
            return
        if isinstance(source, bytes):
            self.wfile.write(source[start:end + 1])
        else:
            with source.open("rb") as stream:
                stream.seek(start)
                remaining = end - start + 1
                while remaining and time.monotonic() < self.server.deadline:
                    block = stream.read(min(CHUNK, remaining))
                    if not block:
                        break
                    self.wfile.write(block)
                    remaining -= len(block)


def verify_public(metadata, ipa):
    # Cloudflare rejects Python's generic user agent (1010). Identify this client truthfully.
    request = urllib.request.Request(metadata["manifest_url"], headers={"User-Agent": "Threading-Install/1.0"})
    with urllib.request.urlopen(request, timeout=10) as response:
        manifest = plistlib.loads(response.read(64 * 1024))
    item = manifest["items"][0]
    if item["metadata"]["bundle-identifier"] != metadata["bundle_id"]:
        raise ValueError("Public manifest identity mismatch.")
    request = urllib.request.Request(item["assets"][0]["url"], headers={"Range": "bytes=0-65535", "User-Agent": "Threading-Install/1.0"})
    with urllib.request.urlopen(request, timeout=10) as response, ipa.open("rb") as original:
        if response.status != 206 or response.read(CHUNK + 1) != original.read(CHUNK):
            raise ValueError("Public IPA range mismatch.")


def serve(directory, cloudflared, seconds):
    metadata = read_state(directory)
    deadline = time.monotonic() + seconds
    metadata["expires"] = (dt.datetime.now(dt.timezone.utc) + dt.timedelta(seconds=seconds)).isoformat()
    server = None
    stop = threading.Event()
    for sig in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, lambda *_: stop.set())
    child = None
    try:
        config_path = directory / "tunnel.json"
        named = read_tunnel_config(config_path) if config_path.exists() else None
        try:
            server = DownloadServer({}, deadline, named["port"] if named else 0)
        except OSError as error:
            raise ValueError("Download port is unavailable. Stop the existing named-host download before starting another.") from error
        threading.Thread(target=server.serve_forever, daemon=True).start()
        command = [cloudflared, "tunnel", "--config", "/dev/null", "--no-autoupdate",
                   "--protocol", "http2", "--metrics", "127.0.0.1:0"]
        if named:
            command += ["run", "--token-file", named["token_file"], named["tunnel_id"]]
        else:
            command += ["--url", "http://127.0.0.1:" + str(server.server_port)]
        child = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        origins = [named["origin"]] if named else []

        def read_output():
            # Bound the reader even if a child emits a line without a newline.
            tail = b""
            while True:
                chunk = child.stdout.read1(4096)
                if not chunk:
                    return
                tail = (tail + chunk)[-8192:]
                match = re.search(rb"https://[a-z0-9-]+\.trycloudflare\.com", tail)
                if match and not origins:
                    origins.append(match[0].decode())

        threading.Thread(target=read_output, daemon=True).start()
        started = time.monotonic()
        while not origins:
            if stop.wait(0.1) or (directory / "stop").exists():
                return
            if child.poll() is not None or time.monotonic() - started > 60:
                raise ValueError("Cloudflare did not create a tunnel within 60 seconds. Check connectivity and cloudflared.")
        server.routes = make_routes(origins[0], secrets.token_urlsafe(32), metadata, directory / "app.ipa")
        verified = False
        # New Quick Tunnel names can take time to reach the Mac's resolver. Do not issue a
        # ready link until ordinary verified HTTPS works, or paper over DNS with a pinned IP.
        public_deadline = min(deadline, time.monotonic() + 120)
        while time.monotonic() < public_deadline:
            if stop.is_set() or (directory / "stop").exists():
                return
            try:
                verify_public(metadata, directory / "app.ipa")
                verified = True
                break
            except (OSError, ValueError, KeyError) as error:
                # Keep diagnostics useful without retaining a bearer URL from exception text.
                if isinstance(error, urllib.error.HTTPError):
                    metadata["verification_failure"] = "HTTP " + str(error.code)
                elif isinstance(error, urllib.error.URLError):
                    metadata["verification_failure"] = "HTTPS " + type(error.reason).__name__
                else:
                    metadata["verification_failure"] = type(error).__name__
                if isinstance(error, urllib.error.HTTPError):
                    error.close()
                stop.wait(2)
        if not verified:
            raise ValueError("The public HTTPS manifest/IPA check failed (" + metadata.get("verification_failure", "unknown") + "). No ready link was issued; retry with a new state directory.")
        metadata.update(status="ready", https_verified=True)
        while not stop.is_set() and not (directory / "stop").exists() and time.monotonic() < deadline:
            if child.poll() is not None:
                raise ValueError("Cloudflare tunnel exited; create a new download link.")
            metadata["heartbeat"] = timestamp()
            write_state(directory, metadata)
            stop.wait(1)
        metadata["status"] = "expired" if time.monotonic() >= deadline else "stopped"
    except Exception as error:
        metadata.update(status="failed", error=str(error))
    finally:
        if metadata["status"] in ("starting", "ready"):
            metadata["status"] = "stopped"
        if server:
            server.shutdown()
            server.server_close()
        if child and child.poll() is None:
            child.terminate()
            try:
                child.wait(timeout=5)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()
        metadata["heartbeat"] = timestamp()
        write_state(directory, metadata)
        # Retain the receipt, not a second indefinitely retained copy of the signed app.
        (directory / "app.ipa").unlink(missing_ok=True)


def status(directory):
    value = read_state(directory)
    if value["status"] == "ready":
        now = dt.datetime.now(dt.timezone.utc)
        if now >= dt.datetime.fromisoformat(value["expires"]):
            value["status"] = "expired"
        elif (now - dt.datetime.fromisoformat(value["heartbeat"])).total_seconds() > 10:
            value["status"] = "unavailable"
    return value


def start(args):
    if sys.platform != "darwin":
        raise ValueError("Start requires macOS signing tools. Status/link/stop can read the same local receipt.")
    cloudflared = shutil.which("cloudflared")
    if not cloudflared:
        raise ValueError("cloudflared is required. Install it with brew install cloudflared, then retry.")
    if not 1 <= args.minutes <= 60:
        raise ValueError("--minutes must be between 1 and 60.")
    config_path = (args.tunnel_config or DEFAULT_TUNNEL_CONFIG).expanduser()
    named = None
    if not args.quick and (args.tunnel_config is not None or config_path.exists()):
        named = read_tunnel_config(config_path)
    ipa = Path(args.ipa).expanduser().resolve(strict=True)
    if not ipa.is_file() or not 0 < ipa.stat().st_size <= MAX_IPA:
        raise ValueError("Supply one signed IPA up to 512 MiB.")
    directory = args.state_dir.expanduser().absolute()
    directory.mkdir(mode=0o700, parents=True, exist_ok=False)
    try:
        if named:
            (directory / "tunnel.json").write_text(json.dumps(named))
        staged = directory / "app.ipa"
        # Copy with a byte ceiling as well as a preflight stat, including a concurrently growing input.
        with ipa.open("rb") as source, staged.open("xb") as destination:
            count = 0
            for block in iter(lambda: source.read(CHUNK), b""):
                count += len(block)
                if count > MAX_IPA:
                    raise ValueError("IPA grew beyond the 512 MiB limit.")
                destination.write(block)
        metadata = inspect_ipa(staged, args.device_udid)
        metadata.update(status="starting", created=timestamp(), installed=False, state_dir=str(directory),
                        hosting="named" if named else "quick")
        write_state(directory, metadata)
        with (directory / "worker.log").open("xb") as log:
            child = subprocess.Popen([sys.executable, str(Path(__file__).resolve()), "_serve",
                                      "--state-dir", str(directory), "--cloudflared", cloudflared,
                                      "--seconds", str(args.minutes * 60)],
                                     stdin=subprocess.DEVNULL, stdout=log, stderr=log, start_new_session=True)
        for _ in range(2400):
            value = status(directory)
            if value["status"] == "ready":
                print(json.dumps(value, indent=2))
                return
            if value["status"] != "starting" or child.poll() is not None:
                raise ValueError(value.get("error", "Download worker stopped before becoming ready."))
            time.sleep(0.1)
        (directory / "stop").touch()
        raise ValueError("Startup timed out; shutdown requested. Read status before retrying.")
    except BaseException:
        (directory / "stop").touch()
        # A running worker owns its staged bytes; an unstarted validation failure does not.
        if not (directory / STATE).exists():
            (directory / "app.ipa").unlink(missing_ok=True)
        raise


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description="Serve one signed iPhone IPA over expiring Cloudflare HTTPS. Uses this Mac's configured install hostname, otherwise a free Quick Tunnel. Requires Python 3.9+, macOS, cloudflared and a registered-device IPA. The Mac must stay awake; anyone holding the complete link can download the app. iOS owns confirmation and installation.")
    commands = parser.add_subparsers(dest="action", required=True)
    for action in ("start", "status", "stop", "link", "_serve"):
        sub = commands.add_parser(action)
        sub.add_argument("--state-dir", type=Path, required=True, help="Private receipt directory; start requires a NEW directory.")
        if action == "start":
            sub.add_argument("--ipa", required=True, help="Already signed development/ad-hoc IPA; never a simulator app.")
            sub.add_argument("--device-udid", required=True, help="The intended registered iPhone's exact UDID.")
            sub.add_argument("--minutes", type=int, default=60, help="Lifetime, 1–60 minutes (default 60).")
            hosting = sub.add_mutually_exclusive_group()
            hosting.add_argument("--tunnel-config", type=Path, help="Named download tunnel config; defaults to ~/Library/Application Support/Threading/ios-install/tunnel.json if present.")
            hosting.add_argument("--quick", action="store_true", help="Explicitly use a random Quick Tunnel hostname even when this Mac has a named install tunnel.")
        elif action == "link":
            sub.add_argument("--format", choices=("plain", "markdown", "osc8"), default="plain")
        elif action == "_serve":
            sub.add_argument("--cloudflared", required=True)
            sub.add_argument("--seconds", type=int, required=True)
    args = parser.parse_args()
    try:
        if args.action == "start":
            start(args)
        elif args.action == "_serve":
            serve(args.state_dir, args.cloudflared, min(MAX_SECONDS, max(1, args.seconds)))
        elif args.action == "stop":
            value = status(args.state_dir)
            if value["status"] in ("starting", "ready", "unavailable"):
                (args.state_dir / "stop").touch()
                for _ in range(100):
                    value = status(args.state_dir)
                    if value["status"] not in ("starting", "ready", "unavailable"):
                        break
                    time.sleep(0.1)
            print(json.dumps(value, indent=2))
        else:
            value = status(args.state_dir)
            if args.action == "status":
                print(json.dumps(value, indent=2))
            elif value["status"] != "ready":
                raise ValueError("Download is " + value["status"] + "; create a fresh link.")
            elif args.format == "markdown":
                print(value["markdown"])
            elif args.format == "osc8":
                print("\033]8;;" + value["install_url"] + "\033\\Install app\033]8;;\033\\")
            else:
                print(value["install_url"])
    except (OSError, ValueError, KeyError, zipfile.BadZipFile, subprocess.TimeoutExpired) as error:
        print(json.dumps({"status": "failed", "error": str(error)}), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
