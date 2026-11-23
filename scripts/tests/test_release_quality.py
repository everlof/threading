"""Quality evidence must survive commit creation, never source/tool/log changes."""
import importlib.util
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location("quality_receipt", Path(__file__).parents[1] / "release_quality.py")
quality = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(quality)


class QualityReceiptTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.context = {"xcode": "fixture-Xcode", "destination": "fixture-phone"}
        context = patch.object(quality, "runtime_context", side_effect=lambda _: dict(self.context))
        context.start()
        self.addCleanup(context.stop)
        for arguments in [("init",), ("config", "user.email", "fixture@example.invalid"),
                          ("config", "user.name", "Fixture"), ("config", "core.hooksPath", "/dev/null")]:
            self.git(*arguments)
        (self.root / ".gitignore").write_text("build/\n")
        (self.root / "source").write_text("original")
        self.commit()
        (self.root / "build").mkdir()
        self.receipt = self.root / "build/quality.json"
        self.log = self.root / "build/ci.log"
        self.log.write_text("fixture complete CI success\n")

    def git(self, *arguments):
        return quality.command(self.root, "git", *arguments)

    def commit(self):
        self.git("add", "-A")
        self.git("commit", "-m", "fixture")

    def issue(self, **changes):
        inputs = quality.fingerprint(self.root)
        record = {"status": "passed", "exit_code": 0, "command": quality.FULL_GATE,
                  "input": quality.input_key(inputs), "log": str(self.log)}
        record.update(changes)
        quality.write_receipt(self.root, self.receipt, record, inputs)

    def test_same_candidate_is_reused_after_commit_without_changing_the_index(self):
        (self.root / "new").write_text("new source")
        self.assertEqual(self.git("diff", "--cached"), "")
        self.issue()
        self.assertEqual(self.git("diff", "--cached"), "")
        with self.assertRaisesRegex(quality.ReceiptError, "clean checkout"):
            quality.verify_receipt(self.root, self.receipt)
        self.commit()
        for _ in range(2):
            quality.verify_receipt(self.root, self.receipt)

    def test_failed_interrupted_or_partial_ci_cannot_issue_evidence(self):
        for changes in [{"status": "failed"}, {"status": "interrupted"}, {"exit_code": 1},
                        {"command": ["scripts/ci.sh", "--mac-release"]}, {"input": "other-tree"}]:
            with self.subTest(changes=changes), self.assertRaises(quality.ReceiptError):
                self.issue(**changes)
        self.assertFalse(self.receipt.exists())

    def test_every_source_edit_addition_deletion_and_commit_invalidates_evidence(self):
        self.issue()
        original = self.git("rev-parse", "HEAD")
        for action in ["edit", "add", "delete", "commit"]:
            with self.subTest(action=action):
                self.git("reset", "--hard", original)
                self.git("clean", "-fd")
                if action in {"edit", "commit"}:
                    (self.root / "source").write_text("changed")
                elif action == "delete":
                    (self.root / "source").unlink()
                else:
                    (self.root / "new").write_text("added")
                if action == "commit":
                    self.commit()
                with self.assertRaisesRegex(quality.ReceiptError, "changed since CI"):
                    quality.verify_receipt(self.root, self.receipt)

    def test_toolchain_or_simulator_changes_require_a_new_run(self):
        self.issue()
        for key in ["xcode", "destination"]:
            old = self.context[key]
            self.context[key] = "changed"
            with self.subTest(key=key), self.assertRaisesRegex(quality.ReceiptError, "changed since CI"):
                quality.verify_receipt(self.root, self.receipt)
            self.context[key] = old

    def test_changed_or_missing_log_and_malformed_receipts_fail_closed(self):
        self.issue()
        self.log.write_text("truncated log")
        with self.assertRaisesRegex(quality.ReceiptError, "log changed"):
            quality.verify_receipt(self.root, self.receipt)
        self.issue()
        self.log.unlink()
        with self.assertRaises(quality.ReceiptError):
            quality.verify_receipt(self.root, self.receipt)
        for value in ["broken", "[]", "{}"]:
            self.receipt.write_text(value)
            with self.assertRaises(quality.ReceiptError):
                quality.verify_receipt(self.root, self.receipt)

    def test_dirty_submodule_invalidates_an_unchanged_parent_tree(self):
        with tempfile.TemporaryDirectory() as directory:
            child = Path(directory)
            for args in [("init",), ("config", "user.email", "fixture@example.invalid"),
                         ("config", "user.name", "Fixture"), ("config", "core.hooksPath", "/dev/null")]:
                quality.command(child, "git", *args)
            (child / "source").write_text("original child")
            quality.command(child, "git", "add", ".")
            quality.command(child, "git", "commit", "-m", "child")
            self.git("-c", "protocol.file.allow=always", "submodule", "add", str(child), "vendor")
            self.commit()
            self.issue()
            old_tree = quality.source_tree(self.root)
            (self.root / "vendor/source").write_text("changed child")
            self.assertEqual(quality.source_tree(self.root), old_tree)
            with self.assertRaisesRegex(quality.ReceiptError, "Submodule source changed"):
                quality.verify_receipt(self.root, self.receipt)


class RuntimeContextTests(unittest.TestCase):
    def test_agent_identity_changes_do_not_force_ci_but_build_and_test_flags_do(self):
        def command(_root, *args, **_kwargs):
            return json.dumps({"runtimes": []}) if "simctl" in args else "fixture tool version"

        with patch.object(quality, "command", side_effect=command), patch.dict(os.environ, {}, clear=True):
            initial = quality.runtime_context(Path.cwd())
            os.environ.update(THREADING_SESSION_TOKEN="another-agent", THREADING_TEST_RUN_TOKEN="another-run",
                              THREADING_RELEASE_QUALITY_RECEIPT="another-path")
            self.assertEqual(initial, quality.runtime_context(Path.cwd()))
            os.environ["SWIFT_STRICT_CONCURRENCY"] = "minimal"
            self.assertNotEqual(initial, quality.runtime_context(Path.cwd()))
            os.environ.pop("SWIFT_STRICT_CONCURRENCY")
            os.environ["TEST_RUNNER_THREADING_PLUGIN_PARITY"] = "1"
            self.assertNotEqual(initial, quality.runtime_context(Path.cwd()))


if __name__ == "__main__":
    unittest.main()
