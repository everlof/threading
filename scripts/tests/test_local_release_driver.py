"""Structural tripwires for the local release driver's irreversible boundaries."""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


REPOSITORY = Path(__file__).resolve().parents[2]
DRIVER = REPOSITORY / "scripts/publish_local_release.sh"
PUBLISHER = REPOSITORY / "scripts/publish_release.sh"


class LocalReleaseDriverTests(unittest.TestCase):

    def test_live_report_contract_is_checked_before_any_ref_can_move(self) -> None:
        source = DRIVER.read_text()
        probe = source.index('node "$ROOT/scripts/verify_report_deployment.mjs"')
        gate = source.index('"$ROOT/scripts/ci.sh" --mac-release')
        self.assertLess(probe, gate)
        release = (REPOSITORY / "scripts/release.sh").read_text()
        self.assertLess(release.index('node "$ROOT/scripts/verify_report_deployment.mjs"'),
                        release.index('say "Archiving $SCHEME ($CHANNEL)"'))

    def test_server_deploy_checks_the_candidate_before_mutation_and_live_service_after(self) -> None:
        service = REPOSITORY / "Service/ThreadingControlPlane"
        deploy = (service / "scripts/deploy-production.mjs").read_text()
        candidate = deploy.index('["scripts/verify-report-candidate.mjs"]')
        migration = deploy.index('"migrations", "apply"')
        upload = deploy.index('"wrangler", "deploy"')
        live = deploy.index('["scripts/verify-production.mjs"]')
        self.assertLess(candidate, migration)
        self.assertLess(migration, upload)
        self.assertLess(upload, live)
        self.assertIn('then(() => verifyShippingReportDeployment())',
                      (service / "scripts/verify-production.mjs").read_text())

    def test_the_driver_is_valid_bash(self) -> None:
        result = subprocess.run(
            ["bash", "-n", str(DRIVER)],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_compact_invocation_retains_private_logs_and_propagates_publisher_failure(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            scripts = Path(directory) / "scripts"
            scripts.mkdir()
            # Run the real compact entry point with a local stand-in at the publisher path.
            wrapper = scripts / "wrapper.sh"
            shutil.copy(DRIVER, wrapper)
            for name in ("release_tag_policy.sh", "release_output.py"):
                shutil.copy(DRIVER.parent / name, scripts)
            publisher = scripts / DRIVER.name
            publisher.write_text("""#!/bin/bash
[[ $# == 1 && $1 == beta-v1.2.3 ]] || exit 99
echo 'private build output'
echo 'File.swift:123: error: private diagnostic' >&2
exit "$FIXTURE_EXIT"
""")
            publisher.chmod(0o755)
            git = scripts / "git"
            git.write_text("#!/bin/bash\necho fixture-commit\n")
            git.chmod(0o755)
            logs = []
            for code in (37, 0):
                result = subprocess.run(
                    ["bash", str(wrapper), "--compact", "beta-v1.2.3"],
                    env=dict(os.environ, PATH=f"{scripts}:{os.environ['PATH']}", FIXTURE_EXIT=str(code),
                             THREADING_REPO="fixture/test"), capture_output=True, text=True,
                )
                self.assertEqual(result.returncode, code)
                self.assertNotIn("private", result.stderr + result.stdout)
                if code:
                    details = json.loads(result.stderr)
                    self.assertEqual(details["diagnostics"], ["L2 File.swift:123"])
                    logs.append(Path(details["log"]))
                else:
                    self.assertIn("fixture-commit https://github.com/fixture/test/releases/tag/beta-v1.2.3",
                                  result.stdout)
                    logs.append(Path(result.stdout.splitlines()[1].removeprefix("Log ")))
            self.assertNotEqual(*logs)
            for log in logs:
                self.assertIn("private build output", log.read_text())
                self.assertEqual(log.stat().st_mode & 0o077, 0)

    def test_every_push_goes_through_the_nonrecursive_outer_ref_primitive(self) -> None:
        source = DRIVER.read_text()
        logical_source = source.replace("\\\n", " ")
        executable_lines = "\n".join(
            line for line in logical_source.splitlines() if not line.lstrip().startswith("#")
        )
        git_pushes = re.findall(r"^.*\bgit\b.*\bpush\b.*$", executable_lines, re.MULTILINE)

        self.assertEqual(len(git_pushes), 1, git_pushes)
        self.assertIn("-c submodule.recurse=false", git_pushes[0])
        self.assertIn("--recurse-submodules=no", git_pushes[0])
        self.assertNotIn("--force", git_pushes[0])
        self.assertNotIn("--tags", git_pushes[0])
        self.assertIn(
            'push_outer_ref "$HEAD_COMMIT:refs/heads/$RELEASE_BRANCH"',
            source,
        )
        self.assertIn('push_outer_ref "refs/tags/$TAG:refs/tags/$TAG"', source)

    def test_the_tag_is_annotated_and_ci_cannot_race_the_local_publisher(self) -> None:
        source = DRIVER.read_text()
        quality_gate = source.index('"$ROOT/scripts/ci.sh"')
        snapshot_check = source.index("assert_release_snapshot", quality_gate)
        credential_recheck = source.index(
            'say "Rechecking release credentials before publishing refs"'
        )
        second_snapshot_check = source.index(
            "assert_release_snapshot", credential_recheck
        )
        branch_push = source.index(
            'push_outer_ref "$HEAD_COMMIT:refs/heads/$RELEASE_BRANCH"'
        )
        disable = source.rindex('gh workflow disable "$RELEASE_WORKFLOW"')
        tag_push = source.index('push_outer_ref "refs/tags/$TAG:refs/tags/$TAG"')
        publish = source.rindex(
            'THREADING_SKIP_RELEASE_CHECKS=1 "$ROOT/scripts/publish_release.sh"'
        )
        restore = source.rindex("restore_release_workflow \\")

        self.assertIn(
            'git -C "$ROOT" tag -a "$TAG" -m "Threading $VERSION" "$HEAD_COMMIT"',
            source,
        )
        self.assertLess(quality_gate, snapshot_check)
        self.assertLess(snapshot_check, credential_recheck)
        self.assertLess(credential_recheck, second_snapshot_check)
        self.assertLess(second_snapshot_check, branch_push)
        self.assertLess(disable, tag_push)
        self.assertLess(tag_push, publish)
        self.assertLess(publish, restore)

    def test_the_direct_distribution_gate_is_explicitly_mac_only(self) -> None:
        driver = DRIVER.read_text()
        ci = (REPOSITORY / "scripts/ci.sh").read_text()
        test_runner = (REPOSITORY / "scripts/test.sh").read_text()

        self.assertNotIn('"$ROOT/scripts/test.sh"', driver)
        self.assertIn('"$ROOT/scripts/ci.sh" --mac-release', driver)
        self.assertEqual(driver.count('"$ROOT/scripts/ci.sh" --mac-release'), 1)
        self.assertIn('mac_test_level=fast', ci)
        self.assertRegex(ci, r'if \[\[ "\$\{include_mobile\}" == "0" \]\]; then\s+mac_test_level=mac-all')
        self.assertIn('"${script_directory}/test.sh" "${mac_test_level}"', ci)
        self.assertIn('SWIFT_STRICT_CONCURRENCY=complete', ci)
        self.assertIn('--mac-release) include_mobile=0', ci)
        self.assertIn('if [[ "${include_mobile}" == "1" ]]', ci)
        self.assertIn('all|mac-all) test_plan="Threading-All"', test_runner)
        self.assertIn('if [[ "${level}" == "all"', test_runner)

    def test_shipping_archive_forces_hardened_runtime_on_every_target(self) -> None:
        release = (REPOSITORY / "scripts/release.sh").read_text()
        archive = release[
            release.index('run_xcodebuild "archive"') : release.index('[[ -d "$ARCHIVE" ]]')
        ]

        self.assertIn("ENABLE_HARDENED_RUNTIME=YES", archive)

    def test_the_tested_commit_cannot_be_replaced_during_the_long_gate(self) -> None:
        source = DRIVER.read_text()
        function = source[source.index("assert_release_snapshot() {") :]

        self.assertIn('[[ "$current_commit" == "$HEAD_COMMIT" ]]', function)
        self.assertIn("status --porcelain=v1 --untracked-files=all", function)
        self.assertGreaterEqual(source.count("assert_release_snapshot"), 4)

    def test_volatile_credentials_are_rechecked_before_the_first_ref_moves(self) -> None:
        source = DRIVER.read_text()

        self.assertGreaterEqual(source.count("assert_release_credentials"), 3)
        credential_recheck = source.index(
            'say "Rechecking release credentials before publishing refs"'
        )
        branch_push = source.index(
            'push_outer_ref "$HEAD_COMMIT:refs/heads/$RELEASE_BRANCH"'
        )
        self.assertLess(credential_recheck, branch_push)
        credentials = source[source.index("assert_release_credentials() {"):
                             source.index("workflow_was_disabled=0")]
        self.assertIn('"$ROOT/scripts/sentry-release.sh" check', credentials)

    def test_a_partial_remote_publish_is_retryable(self) -> None:
        source = PUBLISHER.read_text()
        self.assertIn(
            'release_version_is_publishable "$CHANNEL" "$VERSION" "$TAG"',
            source,
        )


if __name__ == "__main__":
    unittest.main()
