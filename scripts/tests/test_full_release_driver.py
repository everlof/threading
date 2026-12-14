"""Release orchestration refusal/retry contracts; never contacts publishing services."""
from contextlib import redirect_stderr, redirect_stdout
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location("release_all", Path(__file__).parents[1] / "release_all.py")
driver = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(driver)
import release_output


class FullReleaseDriverTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.root_patch = patch.object(driver, "ROOT", self.root)
        self.root_patch.start()
        self.addCleanup(self.root_patch.stop)
        for args in [("init", "-b", "master"), ("config", "user.email", "test@example.invalid"),
                     ("config", "user.name", "Fixture"), ("config", "core.hooksPath", "/dev/null"),
                     ("remote", "add", "origin", "git@github.com:everlof/threading.git")]:
            driver.git(*args)
        (self.root / ".gitignore").write_text("build/\n")
        (self.root / "CHANGELOG.md").write_text("## [0.11.0]\nFixture release\n")
        driver.git("add", ".")
        driver.git("commit", "-m", "fixture")
        self.release = driver.Release("v0.11.0")
        self.events = patch.object(self.release, "event")
        self.events.start()
        self.addCleanup(self.events.stop)
        context = patch.object(driver.quality, "runtime_context", return_value={"xcode": "fixture"})
        context.start()
        self.addCleanup(context.stop)

    def test_tree_includes_untracked_content_without_staging_and_survives_commit(self):
        old = driver.checkout_tree()
        (self.root / "new").write_text("new input")
        tree = driver.checkout_tree()
        self.assertNotEqual(old, tree)
        self.assertEqual(driver.git("diff", "--cached"), "")
        self.release.commit("tested fixture", driver.git("rev-parse", "HEAD"), tree)
        self.assertEqual(driver.git("rev-parse", "HEAD^{tree}"), tree)
        self.assertEqual(driver.checkout_tree(), tree)

    def test_changed_content_refuses_commit(self):
        revision, tree = driver.git("rev-parse", "HEAD"), driver.checkout_tree()
        (self.root / "late").write_text("concurrent edit")
        with self.assertRaisesRegex(driver.ReleaseError, "changed during"):
            self.release.commit("must not commit", revision, tree)
        self.assertEqual(driver.git("rev-parse", "HEAD"), revision)

    def test_changed_submodule_source_invalidates_an_unchanged_gitlink(self):
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory)
            for arguments in [("init",), ("config", "user.email", "test@example.invalid"),
                              ("config", "user.name", "Fixture"),
                              ("config", "core.hooksPath", "/dev/null")]:
                driver.git("-C", str(source), *arguments)
            (source / "source.swift").write_text("let value = 1\n")
            driver.git("-C", str(source), "add", ".")
            driver.git("-C", str(source), "commit", "-m", "child fixture")
            driver.git("-c", "protocol.file.allow=always", "submodule", "add", str(source), "vendor")
            driver.git("commit", "-m", "record child")
            revision, tree = driver.git("rev-parse", "HEAD"), driver.checkout_tree()
            self.release.assert_snapshot(revision, tree)

            (self.root / "vendor/source.swift").write_text("let value = 2\n")
            self.assertEqual(driver.checkout_tree(), tree)
            with self.assertRaisesRegex(driver.ReleaseError, "Submodule source changed"):
                self.release.assert_snapshot(revision, tree)

    def test_locked_or_sleeping_desktop_refuses_visible_tests(self):
        for state in [{"locked": True, "asleep": False}, {"locked": False, "asleep": True}]:
            with self.subTest(state=state), patch.object(driver, "capture", return_value=json.dumps(state)):
                with self.assertRaisesRegex(driver.ReleaseError, "Unlock and wake"):
                    driver.require_visible_desktop()
        with patch.object(driver, "capture", return_value='{"locked": false, "asleep": false}'):
            driver.require_visible_desktop()

    def test_explicit_mobile_destination_needs_no_simulator_mutation(self):
        with patch.dict(os.environ, {"THREADING_MOBILE_TEST_DESTINATION": "platform=iOS Simulator,id=chosen"}, clear=True), \
             patch.object(driver, "capture") as capture:
            self.assertEqual(driver.mobile_test_destination(), "platform=iOS Simulator,id=chosen")
            capture.assert_not_called()

    def test_mobile_destination_creates_its_own_device_then_reuses_its_receipt(self):
        runtime = "com.apple.CoreSimulator.SimRuntime.iOS-27-2"
        device = {"name": "Threading Release Tests", "udid": "personal", "isAvailable": True,
                  "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro"}
        catalogue = {"runtimes": [{"identifier": runtime, "platform": "iOS", "version": "27.2", "isAvailable": True}],
                     "devices": {runtime: [device]}}
        with patch.dict(os.environ, {}, clear=True), \
             patch.object(driver, "capture", side_effect=[json.dumps(catalogue), "owned"]) as capture:
            self.assertEqual(driver.mobile_test_destination(), "platform=iOS Simulator,id=owned")
            self.assertEqual(capture.call_args.args,
                             ("xcrun", "simctl", "create", "Threading Release Tests", device["deviceTypeIdentifier"], runtime))
        catalogue["devices"][runtime].append(dict(device, udid="owned"))
        with patch.dict(os.environ, {}, clear=True), \
             patch.object(driver, "capture", return_value=json.dumps(catalogue)) as capture:
            self.assertEqual(driver.mobile_test_destination(), "platform=iOS Simulator,id=owned")
            self.assertEqual(capture.call_count, 1)

    def test_unavailable_mobile_runtime_refuses_before_creating_a_device(self):
        catalogue = {"runtimes": [{"identifier": "old", "platform": "iOS", "version": "26.0", "isAvailable": False}],
                     "devices": {"old": [{"isAvailable": True, "udid": "stale",
                                           "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17"}]}}
        with patch.dict(os.environ, {}, clear=True), \
             patch.object(driver, "capture", return_value=json.dumps(catalogue)) as capture:
            with self.assertRaisesRegex(driver.ReleaseError, "Install an iPhone"):
                driver.mobile_test_destination()
            self.assertEqual(capture.call_count, 1)

    def test_failed_gate_never_commits_or_publishes(self):
        (self.root / "new").write_text("change")
        original = driver.git("rev-parse", "HEAD")
        with patch.object(self.release, "validate", side_effect=driver.ReleaseError("gate failed")), \
             patch.object(self.release, "publish_components") as publish:
            with self.assertRaisesRegex(driver.ReleaseError, "gate failed"):
                self.release.run(commit_all=True, submit_review=True, verify_only=False)
            publish.assert_not_called()
        self.assertEqual(driver.git("rev-parse", "HEAD"), original)

    def test_ui_omission_is_explicit_preserves_failure_and_keeps_other_gates(self):
        real_capture = driver.capture

        def capture(*command, **kwargs):
            if command[0] in {"docker", "xcodebuild"}:
                return "fixture version"
            return real_capture(*command, **kwargs)

        with patch.object(driver, "capture", side_effect=capture), \
             patch.object(driver, "require_disk_space"), \
             patch.object(driver.quality, "write_receipt"), \
             patch.object(self.release, "step") as step:
            self.release.validate()
            self.assertIn("ui", [call.args[0] for call in step.call_args_list])
            step.reset_mock()
            self.release.omit_ui_reason = "User requested no further UI runs"
            failed = {"status": "failed", "log": "prior-ui.log"}
            self.release.state["steps"]["ui"] = failed
            self.release.validate()
        self.assertEqual([call.args[0] for call in step.call_args_list],
                         ["ios-release-build", "linux-runners", "proxy", "linux-bundle", "quality"])
        recorded = json.loads(self.release.state_path.read_text())
        self.assertEqual(recorded["steps"]["ui"], failed)
        self.assertEqual(recorded["ui_omission"]["reason"], self.release.omit_ui_reason)

    def test_dirty_checkout_requires_explicit_commit_scope(self):
        (self.root / "new").write_text("change")
        with patch.object(self.release, "validate") as validate:
            with self.assertRaisesRegex(driver.ReleaseError, "--commit-all"):
                self.release.run(commit_all=False, submit_review=True, verify_only=False)
            validate.assert_not_called()

    def test_low_disk_stops_before_any_build_or_service_call(self):
        from types import SimpleNamespace
        with patch.object(driver.shutil, "disk_usage", return_value=SimpleNamespace(free=1024**3)), \
             patch.object(driver, "capture") as capture, patch.object(self.release, "step") as step:
            with self.assertRaisesRegex(driver.ReleaseError, "30 GiB"):
                self.release.validate()
        capture.assert_not_called()
        step.assert_not_called()

    def test_release_compile_failure_stops_before_linux_and_full_ci(self):
        with patch.object(driver, "require_disk_space"), \
             patch.object(driver, "capture", return_value="docker-fixture"), \
             patch.object(self.release, "step", side_effect=driver.ReleaseError("Release compilation failed")) as step:
            with self.assertRaisesRegex(driver.ReleaseError, "Release compilation failed"):
                self.release.validate()
        self.assertEqual(step.call_count, 1)
        self.assertEqual(step.call_args.args[0], "ios-release-build")
        self.assertIn("Release", step.call_args.args[1])
        self.assertEqual(list(self.release.directory.glob("ios-release-preflight-*")), [])

    def test_quality_runs_once_across_commit_publish_checks_and_retry_but_bad_log_reruns_it(self):
        scripts = self.root / "scripts"
        scripts.mkdir()
        ci = scripts / "ci.sh"
        ci.write_text("#!/bin/sh\nprintf x >> build/ci-count\nprintf 'fixture complete gate passed\\n'\n")
        ci.chmod(0o755)
        (self.root / "phone-source").write_text("candidate source")
        real_step = self.release.step
        real_capture = driver.capture

        def step(name, command, key, **kwargs):
            if name == "quality":
                real_step(name, command, key, **kwargs)

        self.release.omit_ui_reason = "fixture has no GUI"
        with patch.object(driver, "require_disk_space"), \
             patch.object(driver, "capture", side_effect=lambda *args, **kw: "docker-fixture" if args[0] == "docker" else real_capture(*args, **kw)), \
             patch.object(self.release, "step", side_effect=step):
            self.release.validate()
            driver.git("add", "-A")
            driver.git("commit", "-m", "same tested tree")
            receipt = self.release.directory / "quality.json"
            for _ in range(2):  # The Mac and iOS consumers use this same verifier.
                driver.quality.verify_receipt(self.root, receipt)
            self.release.validate()
            self.assertEqual((self.root / "build/ci-count").read_text(), "x")
            Path(self.release.state["steps"]["quality"]["log"]).write_text("damaged evidence")
            self.release.validate()
            self.assertEqual((self.root / "build/ci-count").read_text(), "xx")

    def test_failed_child_is_not_cached_and_changed_input_runs_again(self):
        with self.assertRaises(driver.ReleaseError):
            self.release.step("gate", [sys.executable, "-c", "raise SystemExit(7)"], "tree")
        self.assertEqual(self.release.state["steps"]["gate"]["exit_code"], 7)
        marker = self.root / "build/count"
        command = [sys.executable, "-c", f"from pathlib import Path; p=Path({str(marker)!r}); p.write_text(p.read_text()+'x' if p.exists() else 'x')"]
        self.release.step("gate", command, "tree")
        self.release.step("gate", command, "tree")
        self.assertEqual(marker.read_text(), "x")
        self.release.step("gate", command, "changed-tree")
        self.assertEqual(marker.read_text(), "xx")
        resumed = driver.Release("v0.11.0")
        self.assertEqual(resumed.state["steps"]["gate"]["status"], "passed")

    def test_compact_mode_keeps_logs_and_checkpoints_without_progress_or_failure_tails(self):
        release = driver.Release(self.release.tag, compact=True)
        output = io.StringIO()
        command = [sys.executable, "-c", "print('private child output')"]
        with redirect_stdout(output), redirect_stderr(output):
            release.step("first", command, "tree")
            release.step("first", command, "tree")
            release.event(step="slow", status="running", seconds=45)
            with self.assertRaisesRegex(driver.ReleaseError, "second failed") as stopped:
                release.step("second", [sys.executable, "-c", "print('private child output'); exit(7)"], "tree")
            release.event(status="verified")
        self.assertEqual(output.getvalue().splitlines(), ['{"status": "verified"}'])
        log = Path(stopped.exception.details["log"])
        self.assertEqual(log.read_text(), "private child output\n")
        self.assertEqual(log.stat().st_mode & 0o077, 0)
        self.assertNotIn("private", json.dumps(stopped.exception.details))
        resumed = driver.Release(release.tag, compact=True)
        self.assertEqual(resumed.checkpoints(), {"tag": release.tag, "steps": {
            "passed": ["first"], "failed": ["second"]}, "ui_omitted": False})
        self.assertEqual(resumed.state["steps"]["second"]["exit_code"], 7)
        self.assertEqual(driver.Release(release.tag).checkpoints(), release.state)

    def test_compact_cli_stops_without_forwarding_preflight_stderr_or_arguments(self):
        error = io.StringIO()
        failed = subprocess.CompletedProcess([], 3, "", "private tool output")
        with patch.object(sys, "argv", ["release_all.py", self.release.tag, "--compact", "--verify-only"]), \
                patch.object(subprocess, "run", return_value=failed), redirect_stderr(error):
            self.assertEqual(driver.main(), 1)
        self.assertEqual(json.loads(error.getvalue()), {"status": "stopped", "reason": "xcrun failed (3)"})

    def test_compact_status_never_runs_preflight_or_prints_commands_or_omission_text(self):
        driver.save_json(self.release.state_path, {
            "tag": self.release.tag, "steps": {"ui": {"status": "failed", "command": ["private"]}},
            "ui_omission": {"reason": "private request"},
        })
        output = io.StringIO()
        with patch.object(sys, "argv", ["release_all.py", self.release.tag, "--compact", "--status"]), \
                patch.object(driver, "visible_test_session") as desktop, redirect_stdout(output):
            self.assertEqual(driver.main(), 0)
        desktop.assert_not_called()
        self.assertEqual(json.loads(output.getvalue()), {
            "tag": self.release.tag, "steps": {"failed": ["ui"]}, "ui_omitted": True})

    def test_compact_completion_reports_only_confirmed_ios_fields_and_ui_coverage(self):
        revision, tree = driver.git("rev-parse", "HEAD"), driver.checkout_tree()
        release = driver.Release(self.release.tag, compact=True, omit_ui_reason="explicit user request")
        path = release.directory / "ios.json"
        for submit in [False, True]:
            receipt = {"revision": revision, "state": "submitted" if submit else "uploaded",
                       "build": {"version": "1.2", "number": 17, "ipa": "private path"},
                       "app_store_state": "WAITING_FOR_REVIEW"}
            driver.save_json(path, receipt)
            output = io.StringIO()
            with redirect_stdout(output), patch.object(release, "validate", return_value=(revision, tree)), \
                    patch.object(release, "publish_components", return_value=revision), patch.object(release, "step"):
                release.run(commit_all=False, submit_review=submit, verify_only=False)
            result = json.loads(output.getvalue())
            expected = {"version": "1.2", "build": 17}
            if submit:
                expected["app_store_state"] = "WAITING_FOR_REVIEW"
            self.assertEqual(result["ios"], expected)
            self.assertEqual(result["submitted"], submit)
            self.assertFalse(result["ui_verified"])
            self.assertEqual(result["commit"], revision)
            self.assertNotIn("private", output.getvalue())
            self.assertEqual(driver.ios_summary(path, "another-commit", submit), {})
            self.assertEqual(driver.ios_summary(path, revision, not submit), {})
        path.write_text("invalid")
        self.assertEqual(driver.ios_summary(path, revision, True), {})

    def test_macos_failure_prevents_ios_upload_and_review(self):
        revision, tree = driver.git("rev-parse", "HEAD"), driver.checkout_tree()
        calls = []

        def step(name, *args, **kwargs):
            calls.append(name)
            if name == "macos":
                raise driver.ReleaseError("notary failed")

        with patch.object(self.release, "validate", return_value=(revision, tree)), \
             patch.object(self.release, "publish_components", return_value=revision), \
             patch.object(self.release, "step", side_effect=step):
            with self.assertRaisesRegex(driver.ReleaseError, "notary failed"):
                self.release.run(commit_all=False, submit_review=True, verify_only=False)
        self.assertEqual(calls, ["macos"])

    def test_success_orders_mac_before_exact_ios_receipt_and_review(self):
        revision, tree = driver.git("rev-parse", "HEAD"), driver.checkout_tree()
        with patch.object(self.release, "validate", return_value=(revision, tree)), \
             patch.object(self.release, "publish_components", return_value=revision), \
             patch.object(self.release, "step") as step:
            self.release.run(commit_all=False, submit_review=True, verify_only=False)
        self.assertEqual([call.args[0] for call in step.call_args_list],
                         ["macos", "public-sdk", "ios", "metadata", "screenshots", "review"])
        upload = step.call_args_list[2].args[1][-1]
        submit = step.call_args_list[5].args[1][-1]
        self.assertEqual(upload, submit)
        self.assertTrue(upload.startswith("receipt:"))
        mac_env = step.call_args_list[0].kwargs["env"]
        ios_env = step.call_args_list[2].kwargs["env"]
        self.assertEqual(mac_env["THREADING_RELEASE_QUALITY_RECEIPT"],
                         ios_env["THREADING_RELEASE_QUALITY_RECEIPT"])


class ReleaseOutputTests(unittest.TestCase):
    def report(self, content):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "fixture.log"
            path.write_bytes(content)
            return release_output.failure_report(path)

    def test_reports_distinct_locations_far_before_the_tail_without_arbitrary_messages(self):
        failure = (b"/fixture/PanelTests.swift:42: error: -[App.PanelTests testFocus] : "
                   b"XCTAssertEqual failed: private assertion\n")
        other = (b"\x1b[31mSources/Mobile.swift:4:2: error: private diagnostic\x1b[0m\n"
                 b"FAIL: test_load (test_driver.Driver)\n"
                 b"swift-warning-ratchet: Sources/Host.swift: warnings grew from 0 to 1\n"
                 b"bundle-size: Contents/MacOS/App: grew +2.43 MB on disk, 20 MB to 22 MB\n")
        report = self.report(failure * 3 + other + b"unrelated error: private\n" * 10000)
        self.assertEqual(report["diagnostics"], [
            "L1 PanelTests.swift:42 App.PanelTests/testFocus XCTAssertEqual",
            "L4 Mobile.swift:4:2", "L5 test_driver.Driver.test_load",
            "L6 swift-warning-ratchet: Sources/Host.swift: warnings grew from 0 to 1",
            "L7 bundle-size: Contents/MacOS/App: grew +2.43 MB on disk",
        ])
        self.assertNotIn("private", json.dumps(report))

    def test_filter_bounds_lines_scan_and_findings_and_preserves_a_workflow_failure(self):
        content = b"ignored.swift:1: error: private\n" + b"x" * 20000 + b"\n"
        content += b"".join(f"F{i}.swift:2: error: private\n".encode() for i in range(20))
        content += b"\x1b[31merror: could not re-enable release.yml; run: private\x1b[0m\n"
        with patch.object(release_output, "SCAN_BYTES", 10000):
            report = self.report(content)
        self.assertTrue(report["partial_scan"])
        self.assertTrue(report["more"])
        self.assertIn("release.yml", report["warning"])
        self.assertEqual(report["diagnostics"], [f"F{i}.swift:2" for i in range(8)])
        self.assertNotIn("private", json.dumps(report))
        self.assertEqual(self.report(b"x" * 20000 + b"\nerror: private\n")["last_error_line"], 2)


if __name__ == "__main__":
    unittest.main()
