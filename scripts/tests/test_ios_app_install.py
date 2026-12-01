"""The public server must expose only the frozen package and expire fail-closed."""
import datetime as dt
import importlib.util
import json
from pathlib import Path
import plistlib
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
