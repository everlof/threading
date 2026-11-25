#!/usr/bin/env python3
"""Focused tests for the private local checkout-journey audit."""

from __future__ import annotations

import importlib.util
import json
import sqlite3
import subprocess
import sys
import tempfile
import unittest
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest import mock


SCRIPT = Path(__file__).parents[1] / "audit_checkout_journeys.py"
SPEC = importlib.util.spec_from_file_location("audit_checkout_journeys", SCRIPT)
if SPEC is None or SPEC.loader is None:
    raise RuntimeError(f"Could not load {SCRIPT}")
audit_checkout_journeys = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = audit_checkout_journeys
SPEC.loader.exec_module(audit_checkout_journeys)

DAY = datetime(2026, 11, 20, tzinfo=timezone.utc)
TITLE = "Move <script>alert(1)</script> to the sibling"


def at(hour: int, minute: int = 0, second: int = 0) -> datetime:
    return DAY + timedelta(hours=hour, minutes=minute, seconds=second)


def stamp(moment: datetime) -> str:
    return moment.strftime("%Y-%m-%dT%H:%M:%S.000Z")


def compact(value: dict) -> str:
    return json.dumps(value, separators=(",", ":"))


class CheckoutJourneyAuditTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        # The fixture lives in the system temporary directory, which the audit otherwise files
        # under "temporary": the classes being tested are the ordinary ones.
        patcher = mock.patch.object(audit_checkout_journeys, "TEMPORARY_PREFIXES", ("/no-such-prefix/",))
        patcher.start()
        self.addCleanup(patcher.stop)

        self.root = Path(audit_checkout_journeys.canonical_path(self.temporary.name))
        self.support = self.root / "support"
        self.home = self.root / "home"
        self.main = self.root / "repo" / "main"
        self.sibling = self.root / "repo" / "sibling checkout"
        self.other = self.root / "other"
        (self.support / "Logs").mkdir(parents=True)
        self.home.mkdir()
        self.make_repository()
        self.journal: list[dict] = []
        self.projects: list[tuple] = []
        self.sessions: list[tuple] = []

        self.main_project = self.add_project("main", self.main)
        self.sibling_project = self.add_project("sibling", self.sibling)
        self.claude_id = str(uuid.uuid4())
        self.native_id = str(uuid.uuid4())
        self.unclear_id = str(uuid.uuid4())
        self.codex_id = str(uuid.uuid4())
        self.moved = self.add_session(self.sibling_project, "claude", self.claude_id, title=TITLE)
        self.native = self.add_session(self.main_project, "claude", self.native_id, native=True)
        self.unclear = self.add_session(self.main_project, "claude", self.unclear_id)
        self.codex = self.add_session(self.main_project, "codex", self.codex_id)
        self.failed = self.add_session(
            self.main_project,
            "claude",
            str(uuid.uuid4()),
            archived=True,
            pendingCheckoutMove={
                "phase": "failed",
                "authorityBasis": "observed_execution",
                "checkoutPath": str(self.root / "gone"),
                "failureDescription": "The target checkout no longer exists.",
                "requestedAt": 815_000_000.0,
            },
        )
        self.add_session(
            self.main_project,
            "claude",
            str(uuid.uuid4()),
            managedWorkspace={"state": "needsAttention", "delivery": "mergeAndCleanUp", "lastError": "Source is dirty."},
        )

    # MARK: - Fixture

    def make_repository(self) -> None:
        """Lay out a main checkout with one linked worktree the way Git does, without running it."""
        git = self.main / ".git"
        private = git / "worktrees" / "sibling"
        private.mkdir(parents=True)
        self.sibling.mkdir(parents=True)
        (self.sibling / ".git").write_text(f"gitdir: {private}\n")
        (private / "commondir").write_text("../..\n")
        (private / "gitdir").write_text(f"{self.sibling / '.git'}\n")
        (self.other / ".git").mkdir(parents=True)

    def add_project(self, name: str, folder: Path) -> str:
        identifier = str(uuid.uuid4()).upper()
        data = {"lastKnownRepositoryIdentity": str(self.main / ".git")}
        self.projects.append((identifier, len(self.projects), name, str(folder), json.dumps(data)))
        return identifier

    def add_session(
        self,
        project: str,
        kind: str,
        agent_id: str,
        title: str = "A chat",
        native: bool = False,
        archived: bool = False,
        **extra: object,
    ) -> str:
        identifier = str(uuid.uuid4()).upper()
        data = {
            "title": title,
            "kind": kind,
            "nativeUI": native,
            "archived": archived,
            "agentSessionID": agent_id,
            "lastActiveAt": (at(23) - audit_checkout_journeys.COCOA_EPOCH).total_seconds(),
            **extra,
        }
        self.sessions.append((identifier, project, len(self.sessions), kind, 0.0, json.dumps(data)))
        return identifier

    def record(self, moment: datetime, message: str, **detail: object) -> None:
        self.journal.append({"category": "session", "detail": detail, "message": message, "t": moment.isoformat()})

    def write_store(self) -> None:
        connection = sqlite3.connect(self.support / "threading.db")
        connection.execute(
            "CREATE TABLE project (id TEXT PRIMARY KEY, position INTEGER, name TEXT, folder_path TEXT, data TEXT)"
        )
        connection.execute(
            "CREATE TABLE session (id TEXT PRIMARY KEY, project_id TEXT, position INTEGER, kind TEXT, "
            "last_active_at REAL, data TEXT)"
        )
        connection.executemany("INSERT INTO project VALUES (?, ?, ?, ?, ?)", self.projects)
        connection.executemany("INSERT INTO session VALUES (?, ?, ?, ?, ?, ?)", self.sessions)
        connection.commit()
        connection.close()
        lines = "\n".join(compact(entry) for entry in self.journal) + "\n"
        (self.support / "Logs" / "threading-2026-11-20.jsonl").write_text(lines, encoding="utf-8")

    def claude_transcript(self, agent_id: str, slug: str, records: list[dict]) -> Path:
        path = self.home / ".claude-test" / "projects" / slug / f"{agent_id}.jsonl"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("\n".join(compact(record) for record in records) + "\n", encoding="utf-8")
        return path

    @staticmethod
    def assistant(moment: datetime, cwd: Path, *tools: dict) -> dict:
        return {
            "parentUuid": None,
            "isSidechain": False,
            "cwd": str(cwd),
            "message": {"role": "assistant", "content": list(tools)},
            "type": "assistant",
            "uuid": str(uuid.uuid4()),
            "timestamp": stamp(moment),
        }

    @staticmethod
    def tool(name: str, identifier: str, **arguments: object) -> dict:
        return {"type": "tool_use", "id": identifier, "name": name, "input": arguments}

    def codex_rollout(self, records: list[dict]) -> None:
        path = self.home / ".codex" / "sessions" / "2026" / "11" / "20" / f"rollout-2026-11-20T12-00-00-{self.codex_id}.jsonl"
        path.parent.mkdir(parents=True)
        path.write_text("\n".join(compact(record) for record in records) + "\n", encoding="utf-8")

    def build_scenario(self) -> None:
        """One chat moved by an agent tool, one native chat that wandered unseen, one unclear
        visit, one Codex chat whose automatic move was cancelled, and journal noise."""
        moved, sibling, main = self.moved, str(self.sibling), str(self.main)
        self.record(at(9), "Launching agent", session=moved, command=f"/bin/sh -c 'cd' '{main}' && 'exec' 'claude'")
        self.record(at(10), "Chat observed in another checkout", session=moved, source="descendant_process", checkout=sibling, branch="feature")
        self.record(at(10, 5), "Checkout move queued", session=moved, checkout=sibling, authority_basis="explicit_user_request", reason="User asked to work in the sibling.", detail="")
        self.record(at(10, 6), "Checkout move committed", session=moved, checkout=sibling, authority_basis="explicit_user_request", reason="User asked to work in the sibling.", detail="")
        self.record(at(10, 6, 30), "Launching agent", session=moved, command=f"/bin/sh -c 'cd' '{sibling}' && 'exec' 'claude' '--resume'")

        self.record(at(8), "Chat observed in another checkout", session=self.unclear, source="descendant_process", checkout=sibling, branch="feature")

        self.record(at(12), "Chat observed in another checkout", session=self.codex, source="lifecycle", checkout=sibling, branch="feature")
        self.record(at(12, 2), "Checkout move queued", session=self.codex, checkout=sibling, authority_basis="observed_execution", reason="Observed running in sibling checkout", detail="")
        self.record(at(12, 2, 30), "Checkout move deferred for background work", session=self.codex, checkout=sibling, authority_basis="observed_execution", reason="Observed running in sibling checkout", detail="1 task(s) still running")
        self.record(at(12, 3), "Checkout move cancelled", session=self.codex, checkout=sibling, authority_basis="observed_execution", reason="Observed running in sibling checkout", detail="")
        # The exact sentence SessionCheckoutCoordinator journals when Move Chat is pressed.
        self.record(at(13), "Checkout move queued", session=self.codex, checkout=sibling, authority_basis="explicit_user_request", reason="The user selected Move Chat for the observed checkout.", detail="")

        stranger = str(uuid.uuid4()).upper()
        self.record(at(14), "Checkout move committed", session=stranger, checkout="/var/folders/p5/T/SessionCheckoutCoordinatorTests-1/sibling", authority_basis="observed_execution", reason="x", detail="")
        self.record(at(14), "Checkout move following abandoned", session=str(uuid.uuid4()).upper(), moves="6", window="1800")
        self.record(at(14), "Prompt submitted", session=moved, prompt="secret prompt text")

        self.claude_transcript(
            self.claude_id,
            "-main",
            [
                {"type": "api-request", "body": [self.tool("Write", "toolu_ghost", file_path=str(self.other / "x"))]},
                self.assistant(at(9, 50), self.main, self.tool("Write", "toolu_1", file_path=str(self.main / "a.txt"), content="x")),
                self.assistant(at(10, 1), self.main, self.tool("Bash", "toolu_2", command='cd "../sibling checkout" && make')),
                self.assistant(at(10, 2), self.main, self.tool("Edit", "toolu_3", file_path=str(self.sibling / "b.txt"))),
            ],
        )
        # The move copied the transcript to the destination's project folder.
        self.claude_transcript(
            self.claude_id,
            "-sibling-checkout",
            [
                self.assistant(at(10, 2), self.main, self.tool("Edit", "toolu_3", file_path=str(self.sibling / "b.txt"))),
                self.assistant(at(10, 10), self.sibling, self.tool("Write", "toolu_4", file_path=str(self.sibling / "c.txt"))),
            ],
        )
        self.claude_transcript(
            self.native_id,
            "-main",
            [
                self.assistant(at(11), self.main, self.tool("Write", "toolu_n1", file_path=str(self.sibling / "n.txt"))),
                self.assistant(at(11, 5), self.main, self.tool("Write", "toolu_n2", file_path=str(self.sibling / "m.txt"))),
            ],
        )
        self.claude_transcript(
            self.unclear_id,
            "-main",
            [self.assistant(at(13), self.main, self.tool("Write", "toolu_u1", file_path=str(self.sibling / "u.txt")))],
        )
        self.codex_rollout(
            [
                {"timestamp": stamp(at(12)), "type": "session_meta", "payload": {"id": self.codex_id, "cwd": main}},
                {"timestamp": stamp(at(12)), "type": "turn_context", "payload": {"cwd": main}},
                {
                    "timestamp": stamp(at(12, 0, 30)),
                    "type": "event_msg",
                    "payload": {"type": "item_completed", "item": {"type": "CommandExecution", "cwd": self.sibling.as_uri()}},
                },
                {
                    "timestamp": stamp(at(12, 1)),
                    "type": "event_msg",
                    "payload": {
                        "type": "item_completed",
                        "item": {"type": "FileChange", "changes": {str(self.sibling / "d.txt"): {}, str(self.other / "e.txt"): {}}},
                    },
                },
            ]
        )
        self.write_store()

    def run_audit(self, read_transcripts: bool = True):
        return audit_checkout_journeys.run_audit(
            support=self.support,
            home=self.home,
            preferences=self.root / "missing.plist",
            since=DAY - timedelta(days=1),
            read_transcripts=read_transcripts,
        )

    # MARK: - Tests

    def test_paths_resolve_like_foundation_and_launch_directories_unquote(self) -> None:
        self.assertEqual(audit_checkout_journeys.canonical_path("/private/tmp/x"), "/tmp/x")
        self.assertEqual(
            audit_checkout_journeys.parse_launch_directory("/bin/sh -c 'cd' '/a/it'\\''s b' && 'exec' 'claude'"),
            "/a/it's b",
        )
        self.assertEqual(
            audit_checkout_journeys.shell_directories('cd "/a b" && git -C ../c status', "/w"),
            ["/a b", "/c"],
        )

    def test_checkout_map_reads_worktree_identity_from_git_files(self) -> None:
        checkouts = audit_checkout_journeys.CheckoutMap()
        sibling_root = checkouts.locate(str(self.sibling / "src" / "file.swift"))
        self.assertEqual(sibling_root, str(self.sibling))
        self.assertEqual(checkouts.repository(sibling_root), str(self.main / ".git"))
        self.assertEqual(checkouts.repository(checkouts.locate(str(self.main))), str(self.main / ".git"))
        self.assertEqual(checkouts.repository(checkouts.locate(str(self.other / "e.txt"))), str(self.other / ".git"))

    def test_journal_lines_count_only_for_chats_in_the_store(self) -> None:
        self.build_scenario()
        audit = self.run_audit(read_transcripts=False)
        attribution = audit.attribution
        self.assertEqual(attribution[("Checkout move committed", audit_checkout_journeys.TEST_HOST)], 1)
        self.assertEqual(attribution[("Checkout move following abandoned", audit_checkout_journeys.NOT_IN_STORE)], 1)
        self.assertEqual(attribution[("Checkout move committed", audit_checkout_journeys.REAL)], 1)
        self.assertNotIn("Prompt submitted", {message for message, _ in attribution})

    def test_moves_pair_with_their_outcome_and_name_their_origin(self) -> None:
        self.build_scenario()
        audit = self.run_audit()
        by_session = {move.session: [] for move in audit.moves}
        for move in audit.moves:
            by_session[move.session].append(move)

        (moved,) = by_session[self.moved]
        self.assertEqual(moved.origin, audit_checkout_journeys.ORIGIN_AGENT_FOR_USER)
        self.assertEqual(moved.outcome, "committed")
        self.assertEqual(moved.wait, timedelta(minutes=1))
        self.assertEqual(moved.launch, "in destination")
        self.assertEqual(moved.next_turn, "destination")

        automatic, accepted = by_session[self.codex]
        self.assertEqual(automatic.origin, audit_checkout_journeys.ORIGIN_OBSERVED)
        self.assertEqual((automatic.outcome, automatic.deferrals), ("cancelled", 1))
        self.assertEqual(accepted.origin, audit_checkout_journeys.ORIGIN_BAND)
        self.assertIsNone(accepted.outcome)

    def test_work_is_placed_relative_to_the_owner_at_that_moment(self) -> None:
        self.build_scenario()
        audit = self.run_audit()
        moved = audit.journeys[self.moved].locations
        HOME, SIBLING = audit_checkout_journeys.HOME, audit_checkout_journeys.SIBLING
        # Before the move: one write at home and one in the sibling, the copy counted once and the
        # API request's embedded tool use not at all. After it, the sibling is home.
        self.assertEqual(moved[("write", HOME)], 2)
        self.assertEqual(moved[("write", SIBLING)], 1)
        self.assertEqual(moved[("command (parsed)", SIBLING)], 1)
        self.assertEqual(sum(count for (kind, _), count in moved.items() if kind == "write"), 3)

        codex = audit.journeys[self.codex].locations
        self.assertEqual(codex[("command", SIBLING)], 1)
        self.assertEqual(codex[("write", SIBLING)], 1)
        self.assertEqual(codex[("write", audit_checkout_journeys.OTHER_REPOSITORY)], 1)

    def test_visits_are_observed_missed_or_unclear(self) -> None:
        self.build_scenario()
        audit = self.run_audit()
        verdicts = {
            session: [episode.verdict for episode in audit.journeys[session].episodes]
            for session in (self.moved, self.native, self.unclear, self.codex)
        }
        self.assertEqual(verdicts[self.moved], ["observed"])
        self.assertEqual(verdicts[self.native], ["missed"])
        self.assertEqual(verdicts[self.unclear], ["unclear"])
        self.assertEqual(verdicts[self.codex], ["observed"])
        observation = audit.journeys[self.moved].observations[0]
        self.assertTrue(observation.corroborated)

    def test_summary_carries_counts_and_never_paths_titles_or_prompts(self) -> None:
        self.build_scenario()
        audit = self.run_audit()
        summary = audit_checkout_journeys.summarize(audit)
        serialized = json.dumps(summary)
        for forbidden in (str(self.root), "sibling checkout/", TITLE, "secret prompt", "User asked"):
            self.assertNotIn(forbidden, serialized)
        self.assertEqual(summary["moves"]["move_chat_accepted"], 1)
        self.assertEqual(summary["store"]["pending_moves"], {"failed": 1})
        self.assertEqual(summary["store"]["managed_workspaces"], {"needsAttention | mergeAndCleanUp": 1})
        self.assertEqual(summary["sibling_write_visits"]["by_surface_and_verdict"]["chat | missed"], 1)

    def test_report_is_a_complete_utf8_document_that_escapes_titles(self) -> None:
        self.build_scenario()
        report = audit_checkout_journeys.Renderer(self.run_audit()).render()
        self.assertTrue(report.startswith('<!doctype html>\n<html lang="en">\n<head>\n<meta charset="utf-8">'))
        self.assertNotIn("<script>", report)
        self.assertIn("&lt;script&gt;", report)
        self.assertNotIn("secret prompt", report)
        self.assertIn("The target checkout no longer exists.", report)

    def test_command_line_writes_the_report_and_summary(self) -> None:
        self.build_scenario()
        output = self.root / "out"
        result = subprocess.run(
            [
                sys.executable,
                str(SCRIPT),
                "--support",
                str(self.support),
                "--home",
                str(self.home),
                "--preferences",
                str(self.root / "missing.plist"),
                "--since",
                "2026-11-19",
                "--output-dir",
                str(output),
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((output / "report.html").is_file())
        self.assertEqual(json.loads((output / "summary.json").read_text())["observations"]["total"], 3)
        self.assertIn("Moves committed: 1", result.stdout)


if __name__ == "__main__":
    unittest.main()
