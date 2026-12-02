"""The public server must expose only the frozen package and expire fail-closed."""
import datetime as dt
import importlib.util
import json
from pathlib import Path
import plistlib
import signal
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from unittest.mock import patch
import zipfile

SOURCE = Path(__file__).resolve().parents[2] / "Sources/Threading/Resources/ios_app_install.py"
spec = importlib.util.spec_from_file_location("ios_app_install", SOURCE)
installer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(installer)


class IOSAppInstallTests(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory()
        self.directory = Path(self.scratch.name)
        self.ipa = self.directory / "app.ipa"
        self.ipa.write_bytes(bytes(range(256)) * 400)
        self.metadata = {"title": "Test <App>", "bundle_id": "test.app", "build": "2",
                         "expires": "2030-01-01T00:00:00+00:00"}

    def tearDown(self):
        self.scratch.cleanup()

    def test_manifest_and_page_have_one_exact_install_action(self):
        routes = installer.make_routes("https://example.trycloudflare.com", "secret", self.metadata, self.ipa)
        self.assertEqual(len(routes), 3)
        manifest = plistlib.loads(routes["/secret/manifest.plist"][1])
        self.assertEqual(manifest["items"][0]["assets"][0]["url"], "https://example.trycloudflare.com/secret/app.ipa")
        page = routes["/secret/"][1].decode()
        self.assertEqual(page.count("<a "), 1)
        self.assertNotIn("<script", page)
        self.assertIn("Test &lt;App&gt;", page)
        self.assertIn("itms-services://?action=download-manifest&url=https%3A", self.metadata["install_url"])

    def named_config(self):
        token = self.directory / "connector.token"
        token.write_text("private-test-token")
        token.chmod(0o600)
        value = {"origin": "https://install.threading.codes", "port": 53187,
                 "tunnel_id": "12345678-1234-1234-1234-123456789012", "token_file": str(token)}
        config = self.directory / "tunnel.json"
        config.write_text(json.dumps(value))
        return config, value

    def test_named_download_urls_keep_the_branded_origin_everywhere(self):
        config, expected = self.named_config()
        named = installer.read_tunnel_config(config)
        self.assertEqual(named, expected)
        routes = installer.make_routes(named["origin"], "secret", self.metadata, self.ipa)
        manifest = plistlib.loads(routes["/secret/manifest.plist"][1])
        self.assertEqual(manifest["items"][0]["assets"][0]["url"],
                         "https://install.threading.codes/secret/app.ipa")
        self.assertIn("install.threading.codes", self.metadata["install_url"])
        self.assertNotIn("trycloudflare", routes["/secret/"][1].decode())

    def test_named_configuration_rejects_unsafe_origin_port_and_public_credentials(self):
        config, good = self.named_config()
        for key, invalid in [("origin", "http://install.threading.codes"),
                             ("origin", "https://install.threading.codes/path"),
                             ("origin", "https://user@install.threading.codes"),
                             ("port", 0), ("port", True), ("port", 65536),
                             ("tunnel_id", "--bad-option")]:
            config.write_text(json.dumps(dict(good, **{key: invalid})))
            with self.subTest(key=key, invalid=invalid), self.assertRaises(ValueError):
                installer.read_tunnel_config(config)
        config.write_text(json.dumps(good))
        Path(good["token_file"]).chmod(0o644)
        with self.assertRaisesRegex(ValueError, "0600"):
            installer.read_tunnel_config(config)

    def test_named_host_refuses_competing_download_before_starting_a_connector(self):
        config, value = self.named_config()
        first = installer.DownloadServer({}, time.monotonic() + 30)
        value["port"] = first.server_port
        config.write_text(json.dumps(value))
        installer.write_state(self.directory, dict(self.metadata, status="starting"))
        previous = {sig: signal.getsignal(sig) for sig in (signal.SIGTERM, signal.SIGINT)}
        try:
            with patch.object(installer.subprocess, "Popen") as launch:
                installer.serve(self.directory, "cloudflared", 60)
                launch.assert_not_called()
            result = installer.read_state(self.directory)
            self.assertEqual(result["status"], "failed")
            self.assertIn("port is unavailable", result["error"])
        finally:
            first.server_close()
            for sig, handler in previous.items():
                signal.signal(sig, handler)

    def test_named_worker_serves_real_routes_and_stops_without_leaking_credential(self):
        config, value = self.named_config()
        reservation = installer.DownloadServer({}, time.monotonic() + 30)
        value["port"] = reservation.server_port
        reservation.server_close()
        config.write_text(json.dumps(value))
        installer.write_state(self.directory, dict(self.metadata, status="starting"))
        previous = {sig: signal.getsignal(sig) for sig in (signal.SIGTERM, signal.SIGINT)}

        def verify(metadata, ipa):
            self.assertTrue(metadata["manifest_url"].startswith(value["origin"] + "/"))
            path = urllib.parse.urlsplit(metadata["manifest_url"]).path
            with urllib.request.urlopen(f'http://127.0.0.1:{value["port"]}{path}') as response:
                manifest = plistlib.loads(response.read())
            package_url = manifest["items"][0]["assets"][0]["url"]
            self.assertTrue(package_url.startswith(value["origin"] + "/"))
            package_path = urllib.parse.urlsplit(package_url).path
            with urllib.request.urlopen(f'http://127.0.0.1:{value["port"]}{package_path}') as response:
                self.assertEqual(response.read(), ipa.read_bytes())
            (self.directory / "stop").touch()

        try:
            with patch.object(installer.subprocess, "Popen") as launch, patch.object(installer, "verify_public", side_effect=verify):
                child = launch.return_value
                child.stdout.read1.return_value = b""
                child.poll.return_value = None
                installer.serve(self.directory, "cloudflared", 60)
                arguments = launch.call_args.args[0]
                self.assertIn("--token-file", arguments)
                self.assertIn(value["token_file"], arguments)
                self.assertNotIn("--url", arguments)
                self.assertNotIn("private-test-token", " ".join(arguments))
                child.terminate.assert_called_once()
            receipt = installer.read_state(self.directory)
            self.assertEqual(receipt["status"], "stopped")
            self.assertNotIn("private-test-token", json.dumps(receipt))
            self.assertFalse(self.ipa.exists())
        finally:
            for sig, handler in previous.items():
                signal.signal(sig, handler)

    def test_http_ranges_head_route_confinement_and_expiry(self):
        routes = installer.make_routes("https://example.trycloudflare.com", "secret", self.metadata, self.ipa)
        server = installer.DownloadServer(routes, time.monotonic() + 30)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        base = "http://127.0.0.1:" + str(server.server_port)
        try:
            with urllib.request.urlopen(base + "/secret/app.ipa") as response:
                self.assertEqual(response.read(), self.ipa.read_bytes())
                self.assertEqual(response.headers["Cache-Control"], "private, no-store")
            request = urllib.request.Request(base + "/secret/app.ipa", method="HEAD")
            with urllib.request.urlopen(request) as response:
                self.assertEqual(int(response.headers["Content-Length"]), self.ipa.stat().st_size)
                self.assertEqual(response.read(), b"")
            for header, expected in [("bytes=3-7", self.ipa.read_bytes()[3:8]),
                                     ("bytes=-9", self.ipa.read_bytes()[-9:]),
                                     ("bytes=102398-", self.ipa.read_bytes()[-2:])]:
                request = urllib.request.Request(base + "/secret/app.ipa", headers={"Range": header})
                with urllib.request.urlopen(request) as response:
                    self.assertEqual(response.status, 206)
                    self.assertEqual(response.read(), expected)
            for route in ("/", "/wrong/app.ipa", "/secret/../app.ipa", "/secret/%2e%2e/app.ipa",
                          "/secret/install.json", "/secret/stop", "/secret/app.ipa?extra=1"):
                with self.assertRaises(urllib.error.HTTPError) as error:
                    urllib.request.urlopen(base + route)
                self.assertEqual(error.exception.code, 404)
                error.exception.close()
            request = urllib.request.Request(base + "/secret/app.ipa", headers={"Range": "bytes=9999999-"})
            with self.assertRaises(urllib.error.HTTPError) as error:
                urllib.request.urlopen(request)
            self.assertEqual(error.exception.code, 416)
            error.exception.close()
            server.deadline = time.monotonic() - 1
            with self.assertRaises(urllib.error.HTTPError) as error:
                urllib.request.urlopen(base + "/secret/app.ipa")
            self.assertEqual(error.exception.code, 410)
            error.exception.close()
        finally:
            server.shutdown()
            server.server_close()
            thread.join()

    def test_stale_receipt_does_not_claim_a_live_tunnel(self):
        now = dt.datetime.now(dt.timezone.utc)
        value = {"status": "ready", "expires": (now + dt.timedelta(hours=1)).isoformat(),
                 "heartbeat": (now - dt.timedelta(seconds=15)).isoformat()}
        installer.write_state(self.directory, value)
        self.assertEqual(installer.status(self.directory)["status"], "unavailable")
        value["expires"] = (now - dt.timedelta(seconds=1)).isoformat()
        installer.write_state(self.directory, value)
        self.assertEqual(installer.status(self.directory)["status"], "expired")

    def make_archive(self, unsafe=None, extension=False):
        with zipfile.ZipFile(self.ipa, "w") as archive:
            archive.writestr("Payload/Test.app/Info.plist", plistlib.dumps({"CFBundleIdentifier": "test.app", "CFBundleVersion": "2"}))
            archive.writestr("Payload/Test.app/embedded.mobileprovision", b"profile")
            if extension:
                archive.writestr("Payload/Test.app/PlugIns/Test.appex/embedded.mobileprovision", b"profile")
            if unsafe:
                archive.writestr(unsafe, b"unsafe")

    def test_unsafe_archive_never_reaches_signing_or_publication(self):
        self.make_archive("../escape")
        with patch.object(installer, "command") as command:
            with self.assertRaisesRegex(ValueError, "unsafe"):
                installer.inspect_ipa(self.ipa, "DEVICE-12345")
            command.assert_not_called()
        self.assertFalse((self.directory.parent / "escape").exists())

    def test_every_extension_profile_must_include_the_device_and_be_current(self):
        self.make_archive(extension=True)
        future = dt.datetime.now() + dt.timedelta(days=10)
        good = {"ExpirationDate": future, "ProvisionedDevices": ["DEVICE-12345"], "Entitlements": {"get-task-allow": True}}
        wrong = dict(good, ProvisionedDevices=["OTHER-12345"])
        with patch.object(installer, "command", side_effect=[b"", plistlib.dumps(good), plistlib.dumps(wrong)]):
            with self.assertRaisesRegex(ValueError, "not in every"):
                installer.inspect_ipa(self.ipa, "DEVICE-12345")
        expired = dict(good, ExpirationDate=dt.datetime.now() - dt.timedelta(days=1))
        with patch.object(installer, "command", side_effect=[b"", plistlib.dumps(expired)]):
            with self.assertRaisesRegex(ValueError, "expired"):
                installer.inspect_ipa(self.ipa, "DEVICE-12345")
        with patch.object(installer, "command", side_effect=[b"", plistlib.dumps(good), plistlib.dumps(good)]):
            result = installer.inspect_ipa(self.ipa, "DEVICE-12345")
        self.assertTrue(result["developer_mode_required"])
        self.assertEqual(result["sha256"], installer.digest(self.ipa))


if __name__ == "__main__":
    unittest.main()
