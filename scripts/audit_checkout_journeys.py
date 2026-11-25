#!/usr/bin/env python3
"""Reconstruct how chats moved between checkouts, from evidence already on this Mac.

Threading journals each checkout observation and move decision, its store knows which checkout
owns every chat, and the providers' own transcripts record where an agent ran commands and changed
files. None of the three says how a chat that wandered between worktrees went for the person using
it. This script joins them per chat: what Threading observed, what it did about it, whether the
relaunch after a move landed in the destination, and where the agent actually worked.

Everything is read-only. The store is opened through SQLite's read-only URI, nothing is sent
anywhere, and the report — which names paths and chat titles — is written under the ignored
`.build/checkout-journeys/`. `summary.json` beside it carries only counts. Journal lines are
attributed by membership in the real store, because a hosted test bundle journals into the same
file (see docs/architecture/sessions.md).
"""

from __future__ import annotations

import argparse
import bisect
import html
import json
import os
import plistlib
import re
import sqlite3
import sys
import time
from collections import Counter, defaultdict
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta, timezone
from functools import lru_cache
from pathlib import Path
from typing import Iterable, Optional
from urllib.parse import unquote, urlparse


DEFAULT_SUPPORT_DIRECTORY = Path("~/Library/Application Support/Threading")
DEFAULT_PREFERENCES = Path("~/Library/Preferences/codes.threading.plist")
DEFAULT_OUTPUT_DIRECTORY = Path(__file__).resolve().parents[1] / ".build" / "checkout-journeys"
JOURNAL_PATTERN = "threading-*.jsonl"
DATABASE_NAME = "threading.db"
COCOA_EPOCH = datetime(2001, 1, 1, tzinfo=timezone.utc)

OBSERVED = "Chat observed in another checkout"
QUEUED = "Checkout move queued"
COMMITTED = "Checkout move committed"
CANCELLED = "Checkout move cancelled"
FAILED = "Checkout move failed"
DENIED = "Checkout move denied"
DEFERRED = "Checkout move deferred for background work"
ALREADY_CURRENT = "Checkout move already current"
DAMPED = "Checkout move reversal damped"
ABANDONED = "Checkout move following abandoned"
DISCARDED = "Checkout observation discarded"
CONFLICTED = "Checkout observation conflicted with pending move"
LAUNCHING = "Launching agent"
TRANSCRIPT_REPORTED = "Claude root transcript location reported"
LAUNCH_FAILURES = frozenset(
    {
        "Agent failed to launch",
        "Refused agent launch",
        "Background-hosted session cannot start",
        "Background-hosted session failed to start",
        "Background-hosted conversation failed to start",
    }
)
CHECKOUT_MESSAGES = (
    OBSERVED,
    QUEUED,
    DEFERRED,
    COMMITTED,
    CANCELLED,
    FAILED,
    DENIED,
    ALREADY_CURRENT,
    DAMPED,
    ABANDONED,
    DISCARDED,
    CONFLICTED,
)
MOVE_MESSAGES = frozenset({QUEUED, DEFERRED, COMMITTED, CANCELLED, FAILED, DENIED, ALREADY_CURRENT})
OUTCOME_NAMES = {
    COMMITTED: "committed",
    CANCELLED: "cancelled",
    FAILED: "failed",
    DENIED: "denied",
    ALREADY_CURRENT: "already current",
}
# Queued with no settling line in the window: still waiting, or released when its turn deferred.
UNSETTLED = "unsettled"
RELEVANT_MESSAGES = frozenset(set(CHECKOUT_MESSAGES) | {LAUNCHING, TRANSCRIPT_REPORTED} | LAUNCH_FAILURES)
RELEVANT_MARKERS = tuple(b'"' + message.encode() + b'"' for message in RELEVANT_MESSAGES)

# The reasons Threading itself writes. Every other explicit request came from an agent's tool
# call quoting what the person asked for.
MOVE_CHAT_REASON = "The user selected Move Chat for the observed checkout."
PICKER_REASON = "The user selected an existing checkout."
ORIGIN_OBSERVED = "automatic (observed)"
ORIGIN_BAND = "Move Chat band"
ORIGIN_PICKER = "checkout picker"
ORIGIN_AGENT_FOR_USER = "agent tool, user's request"
ORIGIN_AGENT = "agent tool, agent's decision"
ORIGIN_ORDER = (ORIGIN_BAND, ORIGIN_PICKER, ORIGIN_AGENT_FOR_USER, ORIGIN_AGENT, ORIGIN_OBSERVED)

REAL = "real"
TEST_HOST = "test host"
NOT_IN_STORE = "not in store"
TEST_PATH_MARKERS = ("/var/folders/", "/private/var/folders/")

# An observation is journaled once, when a chat enters a checkout, so the work it describes can
# follow it by much longer than it precedes it.
EVIDENCE_BEFORE = timedelta(minutes=15)
EVIDENCE_AFTER = timedelta(minutes=60)
EPISODE_GAP = timedelta(minutes=30)
RELAUNCH_WINDOW = timedelta(minutes=15)
# A provider root is recorded when it changes and again after this long, so the first turn after
# a move shows where it ran even when it never left the source.
ROOT_HEARTBEAT = timedelta(minutes=5)

HOME = "home"
SIBLING = "sibling checkout"
TEMPORARY_SIBLING = "temporary sibling"
OTHER_REPOSITORY = "other repository"
UNPROVEN = "other checkout"
TEMPORARY = "temporary directory"
OUTSIDE = "no checkout"
OWNER_UNKNOWN = "owner unknown"
LOCATION_ORDER = (
    HOME,
    SIBLING,
    TEMPORARY_SIBLING,
    OTHER_REPOSITORY,
    UNPROVEN,
    TEMPORARY,
    OUTSIDE,
    OWNER_UNKNOWN,
)
SIBLINGS = frozenset({SIBLING, TEMPORARY_SIBLING})

OBSERVED_VISIT = "observed"
UNCLEAR_VISIT = "unclear"
MISSED_VISIT = "missed"
VISIT_ORDER = (MISSED_VISIT, UNCLEAR_VISIT, OBSERVED_VISIT)
TEMPORARY_PREFIXES = ("/tmp/", "/var/folders/")
# Foundation's `resolvingSymlinksInPath`, which produced every path the app journals, strips
# `/private` from these. `os.path.realpath` adds it.
FOUNDATION_PRIVATE_PREFIXES = ("/private/tmp", "/private/var", "/private/etc")

WRITE = "write"
COMMAND = "command"
PARSED_COMMAND = "command (parsed)"
PROVIDER_ROOT = "provider root"
CLAUDE_WRITE_TOOLS = {
    "Edit": "file_path",
    "MultiEdit": "file_path",
    "Write": "file_path",
    "NotebookEdit": "notebook_path",
}
SHELL_ARGUMENT = r"""("[^"]+"|'[^']+'|[^\s;&|()]+)"""
SHELL_DIRECTORY = re.compile(r"(?:^|&&|\|\||;|\n)\s*(?:cd|pushd)\s+" + SHELL_ARGUMENT)
GIT_DIRECTORY = re.compile(r"\bgit\s+-C\s+" + SHELL_ARGUMENT)
LAUNCH_DIRECTORY = re.compile(r"^/bin/sh -c 'cd' '((?:[^']|'\\'')*)'")

TITLE_LIMIT = 70
REASON_LIMIT = 110
TOP_CHATS = 40
TOP_ROWS = 60
BLIND_SPOTS = (
    "Whether a Move Chat band was shown, dismissed, left to expire or muted is not journaled. "
    "Only an accepted offer is visible, as a queued move carrying the Move Chat reason.",
    "Returning home is not journaled, so a visit has no end and each new visit to the same "
    "checkout reads as a fresh event.",
    "Move lines carry no request ID and no source checkout. Queued and settled lines are paired "
    "first-in, first-out per chat and checkout here.",
    "A native chat's relaunch journals no launch line with its directory. Only the transcript's "
    "next turn shows where it resumed.",
    "Hosted tests journal into the same file. Lines for chats missing from the store are left out, "
    "which also leaves out chats that were deleted permanently.",
    "The journal keeps fourteen days. An older failure survives only as the stored pending move.",
    "Claude command locations are parsed from `cd` and `git -C` and are approximate. File writes, "
    "and every Codex location, are exact.",
)


# MARK: - Time and paths


def parse_time(value: object) -> Optional[datetime]:
    if not isinstance(value, str) or not value:
        return None
    text = value[:-1] + "+00:00" if value.endswith("Z") else value
    try:
        parsed = datetime.fromisoformat(text)
    except ValueError:
        # Python before 3.11 accepts only three or six fractional digits.
        normalized = re.sub(r"\.(\d+)", lambda match: "." + (match.group(1) + "000000")[:6], text)
        try:
            parsed = datetime.fromisoformat(normalized)
        except ValueError:
            return None
    return parsed if parsed.tzinfo else parsed.replace(tzinfo=timezone.utc)


def cocoa_time(value: object) -> Optional[datetime]:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    return COCOA_EPOCH + timedelta(seconds=float(value))


@lru_cache(maxsize=None)
def canonical_path(value: str) -> str:
    path = os.path.realpath(os.path.expanduser(value))
    for prefix in FOUNDATION_PRIVATE_PREFIXES:
        if path == prefix or path.startswith(prefix + "/"):
            return path[len("/private"):]
    return path


def contains(root: str, path: str) -> bool:
    return path == root or path.startswith(root.rstrip("/") + "/")


def is_temporary(path: str) -> bool:
    return path.startswith(TEMPORARY_PREFIXES)


def file_url_path(value: str) -> str:
    return unquote(urlparse(value).path) if value.startswith("file://") else value


def absolute_path(value: str, base: Optional[str]) -> Optional[str]:
    expanded = os.path.expanduser(value.replace("${HOME}", "~").replace("$HOME", "~"))
    if os.path.isabs(expanded):
        return canonical_path(expanded)
    if not base or expanded.startswith(("$", "-")):
        return None
    return canonical_path(os.path.join(base, expanded))


def parse_launch_directory(command: str) -> Optional[str]:
    match = LAUNCH_DIRECTORY.match(command)
    return match.group(1).replace("'\\''", "'") if match else None


def shell_directories(command: str, base: Optional[str]) -> list[str]:
    """Approximate where a shell command ran from its `cd`/`pushd` and `git -C` arguments."""
    directories = []
    for pattern in (SHELL_DIRECTORY, GIT_DIRECTORY):
        for match in pattern.finditer(command):
            directory = absolute_path(match.group(1).strip("\"'"), base)
            if directory is not None:
                directories.append(directory)
    return directories


# MARK: - Journal


@dataclass(frozen=True)
class JournalRecord:
    time: datetime
    message: str
    detail: dict
    test_marked: bool = False

    @property
    def session(self) -> str:
        return str(self.detail.get("session") or "").upper()

    @property
    def checkout(self) -> str:
        value = self.detail.get("checkout")
        return canonical_path(value) if isinstance(value, str) and value else ""


@dataclass
class JournalScan:
    files: list[str] = field(default_factory=list)
    lines: int = 0
    candidates: int = 0


def journal_detail(message: str, detail: dict) -> dict:
    """Keep only what the audit reads, so no command line or its tokens are held in memory."""
    session = detail.get("session")
    if message == LAUNCHING:
        command = detail.get("command")
        directory = parse_launch_directory(command) if isinstance(command, str) else None
        return {"session": session, "directory": directory}
    return detail


def read_journal(logs: Path, since: datetime) -> tuple[list[JournalRecord], JournalScan]:
    scan = JournalScan()
    records: list[JournalRecord] = []
    first_day = (since - timedelta(days=1)).date().isoformat()
    for path in sorted(logs.glob(JOURNAL_PATTERN)):
        if path.stem[len("threading-"):] < first_day:
            continue
        scan.files.append(path.name)
        try:
            handle = path.open("rb")
        except OSError:
            continue
        with handle:
            for raw in handle:
                scan.lines += 1
                if not any(marker in raw for marker in RELEVANT_MARKERS):
                    continue
                try:
                    record = json.loads(raw)
                except (json.JSONDecodeError, UnicodeDecodeError):
                    continue
                message = record.get("message")
                detail = record.get("detail")
                if message not in RELEVANT_MESSAGES or not isinstance(detail, dict):
                    continue
                moment = parse_time(record.get("t"))
                if moment is None or moment < since:
                    continue
                scan.candidates += 1
                serialized = json.dumps(detail)
                records.append(
                    JournalRecord(
                        time=moment,
                        message=message,
                        detail=journal_detail(message, detail),
                        test_marked=any(marker in serialized for marker in TEST_PATH_MARKERS),
                    )
                )
    records.sort(key=lambda record: record.time)
    return records, scan


def earliest_journal_day(logs: Path) -> Optional[date]:
    days = sorted(path.stem[len("threading-"):] for path in logs.glob(JOURNAL_PATTERN))
    for day in days:
        try:
            return date.fromisoformat(day)
        except ValueError:
            continue
    return None


# MARK: - Store


@dataclass(frozen=True)
class StoreProject:
    id: str
    name: str
    folder: str
    repository: Optional[str]


@dataclass(frozen=True)
class StoreSession:
    id: str
    project_id: str
    kind: str
    title: str
    archived: bool
    native: bool
    agent_session_id: str
    last_active: Optional[datetime]
    pending_move: Optional[dict]
    muted: bool
    managed: Optional[dict]


@dataclass
class Store:
    projects: dict[str, StoreProject] = field(default_factory=dict)
    sessions: dict[str, StoreSession] = field(default_factory=dict)


def json_object(value: object) -> dict:
    if not isinstance(value, str):
        return {}
    try:
        decoded = json.loads(value)
    except json.JSONDecodeError:
        return {}
    return decoded if isinstance(decoded, dict) else {}


def read_store(database: Path) -> Store:
    """Read the session graph through a read-only connection that is closed straight away."""
    connection = sqlite3.connect(database.resolve().as_uri() + "?mode=ro", uri=True)
    try:
        project_rows = connection.execute(
            "SELECT id, name, folder_path, data FROM project"
        ).fetchall()
        session_rows = connection.execute("SELECT id, project_id, kind, data FROM session").fetchall()
    finally:
        connection.close()

    store = Store()
    for identifier, name, folder, data in project_rows:
        values = json_object(data)
        folder = folder or values.get("folderPath") or ""
        repository = values.get("lastKnownRepositoryIdentity")
        store.projects[str(identifier).upper()] = StoreProject(
            id=str(identifier).upper(),
            name=str(name or values.get("name") or ""),
            folder=canonical_path(folder) if folder else "",
            repository=canonical_path(repository) if isinstance(repository, str) and repository else None,
        )
    for identifier, project_id, kind, data in session_rows:
        values = json_object(data)
        title = values.get("customTitle") if isinstance(values.get("customTitle"), str) else None
        managed = values.get("managedWorkspace")
        pending = values.get("pendingCheckoutMove")
        store.sessions[str(identifier).upper()] = StoreSession(
            id=str(identifier).upper(),
            project_id=str(project_id).upper(),
            kind=str(kind or values.get("kind") or ""),
            title=title or str(values.get("title") or ""),
            archived=values.get("archived") is True,
            native=values.get("nativeUI") is True,
            agent_session_id=str(values.get("agentSessionID") or "").lower(),
            last_active=cocoa_time(values.get("lastActiveAt")),
            pending_move=pending if isinstance(pending, dict) else None,
            muted=values.get("checkoutNoticesMuted") is True,
            managed=managed if isinstance(managed, dict) else None,
        )
    return store


def read_preferences(path: Path) -> dict:
    try:
        with path.open("rb") as handle:
            values = plistlib.load(handle)
    except (OSError, plistlib.InvalidFileException, ValueError):
        values = {}
    return {
        "checkoutNoticesMuted": values.get("checkoutNoticesMuted") is True,
        "sessionCheckoutAuthorityPolicy": str(
            values.get("sessionCheckoutAuthorityPolicy") or "allowExplicitRequests (default)"
        ),
    }


# MARK: - Checkouts


class CheckoutMap:
    """Checkout roots and the repository each belongs to.

    A root is found the way Git finds one, as the nearest ancestor holding `.git`, with stat calls
    instead of a `git` child per path. A worktree's `.git` file names its private git directory,
    whose `commondir` names the shared one, and that shared directory is the identity the app
    stores as `lastKnownRepositoryIdentity`. A root that no longer exists is known only from the
    journal and takes the identity of the checkout it was observed beside.
    """

    def __init__(self, discover: bool = True) -> None:
        self.repositories: dict[str, Optional[str]] = {}
        self.discover = discover
        self._located: dict[str, Optional[str]] = {}

    def add(self, root: str, repository: Optional[str] = None) -> str:
        root = canonical_path(root)
        if self.repositories.get(root) is None:
            self.repositories[root] = repository or (self.identity(root) if self.discover else None)
            self._located.clear()
        return root

    def repository(self, root: Optional[str]) -> Optional[str]:
        return self.repositories.get(root) if root else None

    def locate(self, path: str) -> Optional[str]:
        directory = path
        visited = []
        root: Optional[str] = None
        while True:
            if directory in self.repositories:
                root = directory
                break
            if directory in self._located:
                root = self._located[directory]
                break
            if self.discover and os.path.lexists(os.path.join(directory, ".git")):
                root = self.add(directory)
                break
            visited.append(directory)
            parent = os.path.dirname(directory)
            if parent == directory:
                break
            directory = parent
        for directory in visited:
            self._located[directory] = root
        return root

    def add_registered_worktrees(self) -> None:
        for repository in sorted({value for value in self.repositories.values() if value}):
            if repository.endswith("/.git"):
                self.add(os.path.dirname(repository), repository)
            worktrees = os.path.join(repository, "worktrees")
            try:
                names = sorted(os.listdir(worktrees))
            except OSError:
                continue
            for name in names:
                pointer = read_small_file(os.path.join(worktrees, name, "gitdir"))
                if pointer:
                    self.add(os.path.dirname(pointer.strip()), repository)

    @staticmethod
    def identity(root: str) -> Optional[str]:
        marker = os.path.join(root, ".git")
        if os.path.isdir(marker):
            return canonical_path(marker)
        text = read_small_file(marker)
        if not text or not text.startswith("gitdir:"):
            return None
        git_directory = os.path.normpath(os.path.join(root, text[len("gitdir:"):].strip()))
        common = read_small_file(os.path.join(git_directory, "commondir"))
        if not common:
            # A submodule's git directory is its own repository.
            return canonical_path(git_directory)
        return canonical_path(os.path.normpath(os.path.join(git_directory, common.strip())))


def read_small_file(path: str) -> Optional[str]:
    try:
        with open(path, encoding="utf-8") as handle:
            return handle.read(4096)
    except (OSError, UnicodeDecodeError):
        return None


# MARK: - Provider transcripts


@dataclass(frozen=True)
class WorkEvent:
    time: datetime
    path: str
    kind: str


@dataclass
class TranscriptScan:
    files: int = 0
    bytes: int = 0
    seconds: float = 0.0


@dataclass
class TranscriptIndex:
    claude: dict[str, list[Path]] = field(default_factory=lambda: defaultdict(list))
    codex: dict[str, list[Path]] = field(default_factory=lambda: defaultdict(list))


@dataclass
class RootTracker:
    """Decides when a provider root is worth an event: on a change, and after `ROOT_HEARTBEAT`."""

    path: Optional[str] = None
    at: Optional[datetime] = None

    def due(self, path: str, moment: datetime) -> bool:
        if path == self.path and self.at is not None and moment - self.at < ROOT_HEARTBEAT:
            return False
        self.path, self.at = path, moment
        return True


def is_claude_science_root(path: Path) -> bool:
    return (path / "install-id").exists() and (path / "runtime").is_dir() and (path / "orgs").is_dir()


def provider_roots(home: Path, name: str, store: str) -> list[Path]:
    roots = [home / name] + sorted(home.glob(name + "-*"))
    return [root for root in roots if (root / store).is_dir()]


def modified_since(path: Path, cutoff: float) -> bool:
    try:
        return path.stat().st_mtime >= cutoff
    except OSError:
        return False


def index_transcripts(home: Path, since: datetime) -> TranscriptIndex:
    """Map provider session IDs to transcripts written to since the window opened."""
    cutoff = since.timestamp()
    index = TranscriptIndex()
    for root in provider_roots(home, ".claude", "projects"):
        if is_claude_science_root(root):
            continue
        for path in root.glob("projects/*/*.jsonl"):
            if modified_since(path, cutoff):
                index.claude[path.stem.lower()].append(path)
    for root in provider_roots(home, ".codex", "sessions"):
        # Archiving a Codex conversation moves its rollout out of the dated tree.
        for pattern in ("sessions/*/*/*/rollout-*.jsonl", "archived_sessions/rollout-*.jsonl"):
            for path in root.glob(pattern):
                if modified_since(path, cutoff):
                    index.codex[path.stem[-36:].lower()].append(path)
    return index


def claude_subagent_transcripts(transcript: Path, cutoff: float) -> list[Path]:
    directory = transcript.with_suffix("") / "subagents"
    return [path for path in sorted(directory.glob("*.jsonl")) if modified_since(path, cutoff)]


def read_claude_work(paths: Iterable[Path], since: datetime, scan: TranscriptScan) -> list[WorkEvent]:
    """Where a Claude conversation wrote files, ran shell commands and kept its root.

    Bookkeeping lines (`{"type":…` first) hold whole API requests and are most of the bytes, so
    they are skipped before decoding. Tool uses are deduplicated by ID because a checkout move
    copies the transcript to the destination's project folder.
    """
    events: list[WorkEvent] = []
    seen_tools: set[str] = set()
    started = time.monotonic()
    for path in paths:
        try:
            handle = path.open("rb")
        except OSError:
            continue
        scan.files += 1
        roots = RootTracker()
        with handle:
            for raw in handle:
                scan.bytes += len(raw)
                if raw.startswith(b'{"type"') or b'"assistant"' not in raw:
                    continue
                try:
                    record = json.loads(raw)
                except (json.JSONDecodeError, UnicodeDecodeError):
                    continue
                if record.get("type") != "assistant":
                    continue
                moment = parse_time(record.get("timestamp"))
                if moment is None or moment < since:
                    continue
                cwd = record.get("cwd") if isinstance(record.get("cwd"), str) else None
                if cwd and roots.due(cwd, moment):
                    events.append(WorkEvent(moment, canonical_path(cwd), PROVIDER_ROOT))
                message = record.get("message")
                content = message.get("content") if isinstance(message, dict) else None
                if not isinstance(content, list):
                    continue
                for item in content:
                    if not isinstance(item, dict) or item.get("type") != "tool_use":
                        continue
                    identifier = item.get("id")
                    if isinstance(identifier, str):
                        if identifier in seen_tools:
                            continue
                        seen_tools.add(identifier)
                    arguments = item.get("input")
                    if not isinstance(arguments, dict):
                        continue
                    name = item.get("name")
                    key = CLAUDE_WRITE_TOOLS.get(name) if isinstance(name, str) else None
                    if key is not None:
                        value = arguments.get(key)
                        target = absolute_path(value, cwd) if isinstance(value, str) else None
                        if target is not None:
                            events.append(WorkEvent(moment, target, WRITE))
                    elif name == "Bash" and isinstance(arguments.get("command"), str):
                        for directory in shell_directories(arguments["command"], cwd):
                            events.append(WorkEvent(moment, directory, PARSED_COMMAND))
    scan.seconds += time.monotonic() - started
    return events


def read_codex_work(paths: Iterable[Path], since: datetime, scan: TranscriptScan) -> list[WorkEvent]:
    """Where a Codex conversation ran commands and changed files.

    Current rollouts complete each command and patch as an `item_completed` event carrying the
    command's `cwd` and the changed paths; older ones emitted `exec_command_begin` and
    `patch_apply_begin`. Both are exact, so nothing is parsed out of the model's code.
    """
    events: list[WorkEvent] = []
    started = time.monotonic()
    for path in paths:
        try:
            handle = path.open("rb")
        except OSError:
            continue
        scan.files += 1
        roots = RootTracker()
        with handle:
            for raw in handle:
                scan.bytes += len(raw)
                head = raw[:160]
                if b'"turn_context"' in head:
                    pass
                elif b'"event_msg"' not in head or not any(
                    marker in raw
                    for marker in (
                        b'"CommandExecution"',
                        b'"FileChange"',
                        b'"exec_command_begin"',
                        b'"patch_apply_begin"',
                    )
                ):
                    continue
                try:
                    record = json.loads(raw)
                except (json.JSONDecodeError, UnicodeDecodeError):
                    continue
                moment = parse_time(record.get("timestamp"))
                payload = record.get("payload")
                if moment is None or moment < since or not isinstance(payload, dict):
                    continue
                if record.get("type") == "turn_context":
                    cwd = payload.get("cwd")
                    if isinstance(cwd, str) and cwd and roots.due(file_url_path(cwd), moment):
                        events.append(WorkEvent(moment, canonical_path(file_url_path(cwd)), PROVIDER_ROOT))
                    continue
                kind = payload.get("type")
                item = payload.get("item") if kind == "item_completed" else payload
                if not isinstance(item, dict):
                    continue
                item_kind = item.get("type")
                if item_kind in ("CommandExecution", "exec_command_begin"):
                    cwd = item.get("cwd")
                    if isinstance(cwd, str) and cwd:
                        events.append(WorkEvent(moment, canonical_path(file_url_path(cwd)), COMMAND))
                elif item_kind in ("FileChange", "patch_apply_begin"):
                    changes = item.get("changes")
                    for key in changes if isinstance(changes, dict) else ():
                        target = absolute_path(key, roots.path) if isinstance(key, str) else None
                        if target is not None:
                            events.append(WorkEvent(moment, target, WRITE))
    scan.seconds += time.monotonic() - started
    return events


# MARK: - Journeys


@dataclass
class Move:
    session: str
    checkout: str
    basis: str
    origin: str
    reason: str
    queued_at: Optional[datetime] = None
    outcome: Optional[str] = None
    outcome_at: Optional[datetime] = None
    deferrals: int = 0
    failure: str = ""
    launch: str = ""
    next_turn: str = ""

    @property
    def wait(self) -> Optional[timedelta]:
        if self.queued_at is None or self.outcome_at is None:
            return None
        return self.outcome_at - self.queued_at


@dataclass(frozen=True)
class Observation:
    time: datetime
    root: str
    source: str
    corroborated: Optional[bool]


@dataclass(frozen=True)
class Episode:
    root: str
    start: datetime
    end: datetime
    writes: int
    verdict: str


@dataclass
class Journey:
    session: StoreSession
    project: Optional[StoreProject]
    store_root: Optional[str] = None
    managed_root: Optional[str] = None
    records: list[JournalRecord] = field(default_factory=list)
    moves: list[Move] = field(default_factory=list)
    launches: list[tuple[datetime, Optional[str]]] = field(default_factory=list)
    launch_failures: list[tuple[datetime, str]] = field(default_factory=list)
    transcripts: list[Path] = field(default_factory=list)
    work: list[WorkEvent] = field(default_factory=list)
    observations: list[Observation] = field(default_factory=list)
    locations: Counter = field(default_factory=Counter)
    episodes: list[Episode] = field(default_factory=list)
    drift_minutes: float = 0.0
    peak_hour: int = 0
    _move_times: list[datetime] = field(default_factory=list)
    _move_roots: list[str] = field(default_factory=list)

    def owner_at(self, moment: datetime) -> Optional[str]:
        """The checkout that owned the chat at `moment`.

        Without a move inside the window, today's owner is the owner throughout. Otherwise each
        committed move's destination owns until the next, and before the first one the latest
        launch directory is the only evidence, since a move line does not name its source.
        """
        if self.managed_root:
            return self.managed_root
        if not self._move_times:
            return self.store_root
        index = bisect.bisect_right(self._move_times, moment)
        if index > 0:
            return self._move_roots[index - 1]
        launched = [root for launched_at, root in self.launches if launched_at <= moment and root]
        return launched[-1] if launched else None


def origin_of(basis: str, reason: str) -> str:
    if basis == "observed_execution":
        return ORIGIN_OBSERVED
    if basis == "agent_initiated":
        return ORIGIN_AGENT
    if reason == MOVE_CHAT_REASON:
        return ORIGIN_BAND
    if reason == PICKER_REASON:
        return ORIGIN_PICKER
    return ORIGIN_AGENT_FOR_USER


def pair_moves(records: Iterable[JournalRecord]) -> list[Move]:
    """Pair each queued move with what became of it, first-in first-out per chat and checkout."""
    open_moves: dict[tuple[str, str], list[Move]] = defaultdict(list)
    moves: list[Move] = []

    def standalone(record: JournalRecord) -> Move:
        basis = str(record.detail.get("authority_basis") or "")
        reason = str(record.detail.get("reason") or "")
        move = Move(record.session, record.checkout, basis, origin_of(basis, reason), reason)
        moves.append(move)
        return move

    for record in records:
        if record.message not in MOVE_MESSAGES:
            continue
        key = (record.session, record.checkout)
        if record.message == QUEUED:
            move = standalone(record)
            move.queued_at = record.time
            open_moves[key].append(move)
        elif record.message == DEFERRED:
            if not open_moves[key]:
                open_moves[key].append(standalone(record))
            open_moves[key][0].deferrals += 1
        else:
            # A denial is decided when the request arrives and never enters the queue.
            pending = open_moves[key] if record.message != DENIED else []
            move = pending.pop(0) if pending else standalone(record)
            move.outcome = OUTCOME_NAMES[record.message]
            move.outcome_at = record.time
            if record.message == FAILED:
                move.failure = str(record.detail.get("detail") or "")
    return moves


def build_journeys(
    records: list[JournalRecord],
    store: Store,
    checkouts: CheckoutMap,
) -> dict[str, Journey]:
    journeys: dict[str, Journey] = {}
    for record in records:
        session = store.sessions.get(record.session)
        if session is None:
            continue
        journey = journeys.get(session.id)
        if journey is None:
            journey = Journey(session=session, project=store.projects.get(session.project_id))
            journeys[session.id] = journey
        journey.records.append(record)

    for journey in journeys.values():
        session = journey.session
        if journey.project and journey.project.folder:
            folder = journey.project.folder
            root = checkouts.locate(folder) or checkouts.add(folder, journey.project.repository)
            journey.store_root = root
        if session.managed:
            worktree = session.managed.get("worktreeRoot")
            if isinstance(worktree, str) and worktree:
                journey.managed_root = canonical_path(worktree)
        for record in journey.records:
            if record.message == LAUNCHING:
                directory = record.detail.get("directory")
                root = None
                if isinstance(directory, str) and directory:
                    directory = canonical_path(directory)
                    root = checkouts.locate(directory) or directory
                journey.launches.append((record.time, root))
            elif record.message in LAUNCH_FAILURES:
                journey.launch_failures.append((record.time, record.message))
        journey.moves = pair_moves(journey.records)
        committed = sorted(
            (move.outcome_at, move.checkout)
            for move in journey.moves
            if move.outcome == "committed" and move.outcome_at is not None
        )
        journey._move_times = [moment for moment, _ in committed]
        journey._move_roots = [checkouts.locate(root) or root for _, root in committed]
    return journeys


def register_journal_checkouts(journeys: dict[str, Journey], checkouts: CheckoutMap) -> None:
    """Add every checkout the journal names before any path is located against the map.

    A worktree the agent has since removed exists only here. The app journals an observation
    only for a sibling of the owning repository, so a vanished root inherits that identity.
    """
    for journey in journeys.values():
        owner_repository = checkouts.repository(journey.store_root)
        for record in journey.records:
            if record.message in (OBSERVED, QUEUED, COMMITTED) and record.checkout:
                if os.path.lexists(record.checkout):
                    checkouts.add(record.checkout)
                else:
                    checkouts.add(record.checkout, owner_repository)


def attach_transcripts(
    journeys: dict[str, Journey],
    records: list[JournalRecord],
    index: TranscriptIndex,
    since: datetime,
    scan: TranscriptScan,
) -> Counter:
    """Read each chat's own provider history for the window; returns found/missing per kind."""
    reported: dict[str, set[str]] = defaultdict(set)
    for record in records:
        if record.message == TRANSCRIPT_REPORTED and isinstance(record.detail.get("transcript"), str):
            reported[record.session].add(record.detail["transcript"])
    cutoff = since.timestamp()
    coverage: Counter = Counter()
    for journey in journeys.values():
        session = journey.session
        if session.kind == "claude":
            paths = {path for path in index.claude.get(session.agent_session_id, [])}
            for value in reported.get(session.id, ()):
                path = Path(value)
                if path.stem.lower() == session.agent_session_id and modified_since(path, cutoff):
                    paths.add(path)
            ordered = sorted(paths)
            for path in list(ordered):
                ordered.extend(claude_subagent_transcripts(path, cutoff))
            journey.transcripts = ordered
            journey.work = read_claude_work(ordered, since, scan)
        elif session.kind == "codex":
            journey.transcripts = sorted(index.codex.get(session.agent_session_id, []))
            journey.work = read_codex_work(journey.transcripts, since, scan)
        else:
            coverage[(session.kind or "unknown", "no adapter")] += 1
            continue
        journey.work.sort(key=lambda event: event.time)
        if journey.work:
            verdict = "found"
        elif journey.transcripts:
            verdict = "no activity in window"
        else:
            verdict = "no transcript file"
        coverage[(session.kind, verdict)] += 1
    return coverage


def classify(journey: Journey, checkouts: CheckoutMap, path: str, moment: datetime) -> str:
    root = checkouts.locate(path)
    if root is None:
        return TEMPORARY if is_temporary(path) else OUTSIDE
    owner = journey.owner_at(moment)
    if owner is None:
        return OWNER_UNKNOWN
    if root == owner:
        return HOME
    repository = checkouts.repository(root)
    owner_repository = checkouts.repository(owner)
    if contains(owner, root) and repository != owner_repository:
        # A submodule or nested repository inside the owning checkout is still home.
        return HOME
    if repository and owner_repository:
        if repository != owner_repository:
            return OTHER_REPOSITORY
        return TEMPORARY_SIBLING if is_temporary(root) else SIBLING
    return UNPROVEN


def episodes_of(events: list[tuple[datetime, str]]) -> list[tuple[str, datetime, datetime, int]]:
    """Cluster sibling writes into visits: same checkout, no gap longer than `EPISODE_GAP`."""
    by_root: dict[str, list[datetime]] = defaultdict(list)
    for moment, root in events:
        by_root[root].append(moment)
    clusters = []
    for root, moments in by_root.items():
        moments.sort()
        start = previous = moments[0]
        count = 0
        for moment in moments:
            if moment - previous > EPISODE_GAP:
                clusters.append((root, start, previous, count))
                start, count = moment, 0
            previous = moment
            count += 1
        clusters.append((root, start, previous, count))
    return sorted(clusters, key=lambda cluster: cluster[1])


def analyse_journey(journey: Journey, checkouts: CheckoutMap) -> None:
    work_by_root: dict[str, list[datetime]] = defaultdict(list)
    sibling_writes: list[tuple[datetime, str]] = []
    for event in journey.work:
        root = checkouts.locate(event.path)
        if root is not None:
            work_by_root[root].append(event.time)
        if event.kind == PROVIDER_ROOT:
            continue
        location = classify(journey, checkouts, event.path, event.time)
        journey.locations[(event.kind, location)] += 1
        if event.kind == WRITE and location in SIBLINGS and root is not None:
            sibling_writes.append((event.time, root))
    for moments in work_by_root.values():
        moments.sort()

    covered_from = journey.work[0].time - EVIDENCE_AFTER if journey.work else None
    covered_to = journey.work[-1].time + EVIDENCE_AFTER if journey.work else None
    observed_at: dict[str, list[datetime]] = defaultdict(list)
    hours: Counter = Counter()
    for record in journey.records:
        if record.message != OBSERVED or not record.checkout:
            continue
        root = checkouts.locate(record.checkout) or record.checkout
        observed_at[root].append(record.time)
        hours[record.time.astimezone().strftime("%Y-%m-%d %H")] += 1
        corroborated: Optional[bool] = None
        if covered_from is not None and covered_from <= record.time <= covered_to:
            moments = work_by_root.get(root, [])
            index = bisect.bisect_left(moments, record.time - EVIDENCE_BEFORE)
            corroborated = index < len(moments) and moments[index] <= record.time + EVIDENCE_AFTER
        journey.observations.append(
            Observation(record.time, root, str(record.detail.get("source") or ""), corroborated)
        )
    journey.peak_hour = max(hours.values(), default=0)

    announced = sorted((observation.time, observation.root) for observation in journey.observations)
    announced_times = [moment for moment, _ in announced]
    for root, start, end, writes in episodes_of(sibling_writes):
        moments = observed_at.get(root, [])
        index = bisect.bisect_left(moments, start - EVIDENCE_AFTER)
        if index < len(moments) and moments[index] <= end + EVIDENCE_BEFORE:
            verdict = OBSERVED_VISIT
        else:
            # Returning home is not journaled, so when the last checkout announced before this
            # visit is this one, Threading may still have known. Any other announcement means
            # entering this checkout would have been journaled, and was not.
            previous = bisect.bisect_left(announced_times, start) - 1
            verdict = UNCLEAR_VISIT if previous >= 0 and announced[previous][1] == root else MISSED_VISIT
        journey.episodes.append(Episode(root, start, end, writes, verdict))
        journey.drift_minutes += max((end - start).total_seconds() / 60, 1.0)

    for move in journey.moves:
        if move.outcome == "committed" and move.outcome_at is not None:
            move.launch, move.next_turn = relaunch_evidence(journey, checkouts, move)


def relaunch_evidence(journey: Journey, checkouts: CheckoutMap, move: Move) -> tuple[str, str]:
    """Did the replacement runtime start in the destination, and where did the next turn run?"""
    assert move.outcome_at is not None
    destination = checkouts.locate(move.checkout) or move.checkout
    deadline = move.outcome_at + RELAUNCH_WINDOW
    launch = "no launch line"
    for launched_at, root in journey.launches:
        if move.outcome_at <= launched_at <= deadline:
            launch = "in destination" if root == destination else "elsewhere"
            break
    if launch == "no launch line":
        for failed_at, message in journey.launch_failures:
            if move.outcome_at <= failed_at <= deadline:
                launch = "failed: " + message
                break
    if not journey.work:
        return launch, "no transcript"
    for event in journey.work:
        if event.kind == PROVIDER_ROOT and event.time >= move.outcome_at:
            root = checkouts.locate(event.path) or event.path
            return launch, "destination" if root == destination else "elsewhere"
    return launch, "no later turn"


# MARK: - Audit


@dataclass
class Audit:
    since: datetime
    until: datetime
    home: str
    journal: JournalScan
    attribution: Counter
    journeys: dict[str, Journey]
    store: Store
    preferences: dict
    checkouts: CheckoutMap
    transcripts: TranscriptScan
    coverage: Counter
    transcripts_read: bool

    @property
    def moves(self) -> list[Move]:
        return sorted(
            (move for journey in self.journeys.values() for move in journey.moves),
            key=lambda move: move.queued_at or move.outcome_at or self.since,
        )

    @property
    def observations(self) -> list[tuple[Journey, Observation]]:
        return [
            (journey, observation)
            for journey in self.journeys.values()
            for observation in journey.observations
        ]


def surface_of(session: StoreSession) -> str:
    return "chat" if session.native else "terminal"


def attribution_of(record: JournalRecord, store: Store) -> str:
    if record.session in store.sessions:
        return REAL
    return TEST_HOST if record.test_marked else NOT_IN_STORE


def run_audit(
    support: Path,
    home: Path,
    preferences: Path,
    since: datetime,
    read_transcripts: bool = True,
    discover_checkouts: bool = True,
) -> Audit:
    records, journal = read_journal(support / "Logs", since)
    store = read_store(support / DATABASE_NAME)
    attribution: Counter = Counter()
    real: list[JournalRecord] = []
    for record in records:
        verdict = attribution_of(record, store)
        attribution[(record.message, verdict)] += 1
        if verdict == REAL:
            real.append(record)

    checkouts = CheckoutMap(discover=discover_checkouts)
    for project in store.projects.values():
        if project.folder:
            checkouts.add(checkouts.locate(project.folder) or project.folder, project.repository)
    for session in store.sessions.values():
        worktree = (session.managed or {}).get("worktreeRoot")
        if isinstance(worktree, str) and worktree:
            checkouts.add(worktree)
    journeys = build_journeys(real, store, checkouts)
    register_journal_checkouts(journeys, checkouts)
    checkouts.add_registered_worktrees()
    # Owners and move destinations were located before the journal's vanished roots were known.
    journeys = build_journeys(real, store, checkouts)

    # A chat counts when it did something in the window, not only when it moved.
    for session in store.sessions.values():
        if session.id not in journeys and session.last_active and session.last_active >= since:
            journey = Journey(session=session, project=store.projects.get(session.project_id))
            if journey.project and journey.project.folder:
                journey.store_root = checkouts.locate(journey.project.folder) or journey.project.folder
            worktree = (session.managed or {}).get("worktreeRoot")
            if isinstance(worktree, str) and worktree:
                journey.managed_root = canonical_path(worktree)
            journeys[session.id] = journey

    scan = TranscriptScan()
    coverage: Counter = Counter()
    if read_transcripts:
        coverage = attach_transcripts(journeys, records, index_transcripts(home, since), since, scan)
    for journey in journeys.values():
        analyse_journey(journey, checkouts)

    return Audit(
        since=since,
        until=datetime.now(timezone.utc),
        home=str(home),
        journal=journal,
        attribution=attribution,
        journeys=journeys,
        store=store,
        preferences=read_preferences(preferences),
        checkouts=checkouts,
        transcripts=scan,
        coverage=coverage,
        transcripts_read=read_transcripts,
    )


# MARK: - Summary


def ratio(part: int, whole: int) -> Optional[float]:
    return round(part / whole, 4) if whole else None


def summarize(audit: Audit) -> dict:
    """Counts only: no path, title, reason or identifier, so two runs can be compared freely."""
    observations = audit.observations
    moves = audit.moves
    pairs = {(journey.session.id, observation.root) for journey, observation in observations}
    corroboration: Counter = Counter()
    for _, observation in observations:
        verdict = {True: "corroborated", False: "uncorroborated", None: "no transcript"}[
            observation.corroborated
        ]
        corroboration[(observation.source, verdict)] += 1
    locations: Counter = Counter()
    for journey in audit.journeys.values():
        for (kind, location), count in journey.locations.items():
            locations[(journey.session.kind, kind, location)] += count
    episodes = [episode for journey in audit.journeys.values() for episode in journey.episodes]
    pending = [session for session in audit.store.sessions.values() if session.pending_move]
    managed = Counter(
        (str(session.managed.get("state")), str(session.managed.get("delivery")))
        for session in audit.store.sessions.values()
        if session.managed
    )
    return {
        "window": {
            "since": audit.since.isoformat(),
            "until": audit.until.isoformat(),
            "journal_files": len(audit.journal.files),
        },
        "journal_lines": {
            f"{message} | {verdict}": count
            for (message, verdict), count in sorted(audit.attribution.items())
        },
        "observations": {
            "total": len(observations),
            "chats": len({journey.session.id for journey, _ in observations}),
            "chat_checkout_pairs": len(pairs),
            "temporary_checkouts": sum(1 for _, observation in observations if is_temporary(observation.root)),
            "by_source": dict(Counter(observation.source for _, observation in observations)),
            "corroboration": {f"{source} | {verdict}": count for (source, verdict), count in sorted(corroboration.items())},
        },
        "moves": {
            "by_origin_and_outcome": {
                f"{move_origin} | {outcome}": count
                for (move_origin, outcome), count in sorted(
                    Counter((move.origin, move.outcome or UNSETTLED) for move in moves).items()
                )
            },
            "move_chat_accepted": sum(1 for move in moves if move.origin == ORIGIN_BAND),
            "deferrals": sum(move.deferrals for move in moves),
            "relaunch": {
                f"{launch} | {next_turn}": count
                for (launch, next_turn), count in sorted(
                    Counter(
                        (move.launch, move.next_turn) for move in moves if move.outcome == "committed"
                    ).items()
                )
            },
        },
        "work_locations": {
            f"{kind_name} | {kind} | {location}": count
            for (kind_name, kind, location), count in sorted(locations.items())
        },
        "sibling_write_visits": {
            "total": len(episodes),
            "by_verdict": dict(Counter(episode.verdict for episode in episodes)),
            "by_surface_and_verdict": {
                f"{surface} | {verdict}": count
                for (surface, verdict), count in sorted(
                    Counter(
                        (surface_of(journey.session), episode.verdict)
                        for journey in audit.journeys.values()
                        for episode in journey.episodes
                    ).items()
                )
            },
            "writes": sum(episode.writes for episode in episodes),
            "drift_minutes": round(sum(journey.drift_minutes for journey in audit.journeys.values()), 1),
        },
        "store": {
            "sessions": len(audit.store.sessions),
            "muted_chats": sum(1 for session in audit.store.sessions.values() if session.muted),
            "notices_muted_globally": audit.preferences["checkoutNoticesMuted"],
            "pending_moves": dict(Counter(str(session.pending_move.get("phase")) for session in pending)),
            "managed_workspaces": {f"{state} | {delivery}": count for (state, delivery), count in sorted(managed.items())},
        },
        "transcripts": {
            "read": audit.transcripts_read,
            "files": audit.transcripts.files,
            "megabytes": round(audit.transcripts.bytes / 1_000_000, 1),
            "coverage": {f"{kind} | {verdict}": count for (kind, verdict), count in sorted(audit.coverage.items())},
        },
    }


# MARK: - Report


def esc(value: object) -> str:
    return html.escape(str(value), quote=True)


def clip(value: str, limit: int) -> str:
    value = " ".join(value.split())
    return value if len(value) <= limit else value[: limit - 1] + "…"


class Renderer:
    def __init__(self, audit: Audit) -> None:
        self.audit = audit
        self.home = audit.home.rstrip("/")

    def path(self, value: Optional[str]) -> str:
        if not value:
            return "—"
        if contains(self.home, value):
            value = "~" + value[len(self.home):]
        return f"<code>{esc(value)}</code>"

    @staticmethod
    def when(value: Optional[datetime]) -> str:
        return value.astimezone().strftime("%Y-%m-%d %H:%M") if value else "—"

    @staticmethod
    def duration(value: Optional[timedelta]) -> str:
        if value is None:
            return "—"
        seconds = value.total_seconds()
        if seconds < 90:
            return f"{seconds:.0f} s"
        if seconds < 5400:
            return f"{seconds / 60:.0f} min"
        return f"{seconds / 3600:.1f} h"

    def chat(self, journey: Journey) -> str:
        title = clip(journey.session.title or "(untitled)", TITLE_LIMIT)
        state = " · archived" if journey.session.archived else ""
        return (
            f"{esc(title)}<br><span class=note>{esc(journey.session.id[:8])} · "
            f"{esc(journey.session.kind)} {esc(surface_of(journey.session))}{state}</span>"
        )

    @staticmethod
    def table(headers: list[str], rows: list[list[str]], numeric: Iterable[int] = ()) -> str:
        numeric = set(numeric)
        head = "".join(
            f"<th class=n>{esc(header)}</th>" if index in numeric else f"<th>{esc(header)}</th>"
            for index, header in enumerate(headers)
        )
        body = "".join(
            "<tr>"
            + "".join(
                f"<td class=n>{cell}</td>" if index in numeric else f"<td>{cell}</td>"
                for index, cell in enumerate(row)
            )
            + "</tr>"
            for row in rows
        )
        if not rows:
            body = f"<tr><td colspan={len(headers)} class=note>None in this window.</td></tr>"
        return f"<div class=wrap><table><thead><tr>{head}</tr></thead><tbody>{body}</tbody></table></div>"

    def render(self) -> str:
        audit = self.audit
        sections = [
            self.headline(),
            self.funnel(),
            self.moves_section(),
            self.locations_section(),
            self.observer_section(),
            self.chats_section(),
            self.checkouts_section(),
            self.store_section(),
            self.quality_section(),
            "<h2>Blind spots</h2><ul>" + "".join(f"<li>{esc(item)}</li>" for item in BLIND_SPOTS) + "</ul>",
        ]
        return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Checkout journeys</title>
<style>
:root {{ --bg:#ffffff; --fg:#1d1d1f; --muted:#6e6e73; --line:#d2d2d7; --row:#f5f5f7; --warn:#a14a00; }}
@media (prefers-color-scheme: dark) {{
  :root {{ --bg:#1c1c1e; --fg:#f2f2f7; --muted:#a1a1a6; --line:#3a3a3c; --row:#2a2a2c; --warn:#ffb340; }}
}}
body {{ margin:0 auto; max-width:1180px; padding:24px 16px 64px; background:var(--bg); color:var(--fg);
  font:14px/1.45 -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; }}
h1 {{ font-size:22px; margin:0 0 4px; }}
h2 {{ font-size:17px; margin:36px 0 6px; padding-bottom:4px; border-bottom:1px solid var(--line); }}
p {{ margin:6px 0; max-width:820px; }}
.note {{ color:var(--muted); font-size:12.5px; }}
.private {{ border:1px solid var(--warn); color:var(--warn); border-radius:8px; padding:8px 12px; margin:14px 0; }}
.wrap {{ overflow-x:auto; }}
table {{ border-collapse:collapse; width:100%; margin:8px 0 4px; font-variant-numeric:tabular-nums; }}
th, td {{ text-align:left; vertical-align:top; padding:4px 8px; border-bottom:1px solid var(--line); }}
th {{ color:var(--muted); font-weight:600; white-space:nowrap; }}
.n {{ text-align:right; white-space:nowrap; }}
tbody tr:nth-child(even) td {{ background:var(--row); }}
code {{ font:12px ui-monospace, SFMono-Regular, Menlo, monospace; word-break:break-all; }}
ul {{ max-width:820px; }}
</style>
</head>
<body>
<h1>Checkout journeys</h1>
<p class=note>{esc(self.when(audit.since))} → {esc(self.when(audit.until))} ·
generated by <code>scripts/audit_checkout_journeys.py</code></p>
<p class=private>Private local report. It names paths, chat titles and the reasons agents gave for
moves. Keep it under <code>.build/</code>; do not commit or share it.</p>
{"".join(sections)}
</body>
</html>
"""

    def headline(self) -> str:
        audit = self.audit
        observations = audit.observations
        moves = audit.moves
        committed = [move for move in moves if move.outcome == "committed"]
        automatic = [move for move in moves if move.origin == ORIGIN_OBSERVED]
        episodes = [episode for journey in audit.journeys.values() for episode in journey.episodes]
        judged = [observation for _, observation in observations if observation.corroborated is not None]
        rows = [
            ["Observations of a chat in another checkout", str(len(observations))],
            ["Chats observed", str(len({journey.session.id for journey, _ in observations}))],
            [
                "…of which in a temporary directory",
                percent(sum(1 for _, observation in observations if is_temporary(observation.root)), len(observations)),
            ],
            ["Moves committed", str(len(committed))],
            ["Move Chat offers accepted", str(sum(1 for move in moves if move.origin == ORIGIN_BAND))],
            [
                "Automatic moves queued → cancelled / committed",
                f"{len(automatic)} → {sum(1 for move in automatic if move.outcome == 'cancelled')} / "
                f"{sum(1 for move in automatic if move.outcome == 'committed')}",
            ],
            ["Moves failed in the window", str(sum(1 for move in moves if move.outcome == "failed"))],
            [
                "Committed moves whose next turn ran in the destination",
                f"{sum(1 for move in committed if move.next_turn == 'destination')} of {len(committed)}",
            ],
            [
                "Observations the transcript corroborates",
                percent(sum(1 for observation in judged if observation.corroborated), len(judged)),
            ],
            [
                "Visits writing files in a sibling checkout: missed / unclear / observed",
                " / ".join(
                    str(sum(1 for episode in episodes if episode.verdict == verdict)) for verdict in VISIT_ORDER
                ),
            ],
            [
                "…missed in chats on the chat surface",
                str(
                    sum(
                        1
                        for journey in audit.journeys.values()
                        if journey.session.native
                        for episode in journey.episodes
                        if episode.verdict == MISSED_VISIT
                    )
                ),
            ],
            [
                "Chats holding a stored failed or pending move",
                str(sum(1 for session in audit.store.sessions.values() if session.pending_move)),
            ],
        ]
        return "<h2>Headline</h2>" + self.table(["Measure", "Value"], rows, numeric=[1])

    def funnel(self) -> str:
        audit = self.audit
        observations = audit.observations
        moves = audit.moves
        pairs = {(journey.session.id, observation.root) for journey, observation in observations}
        rows = [
            ["Observations", str(len(observations)), "one line per entry into a checkout"],
            [
                "…from descendant processes",
                str(sum(1 for _, observation in observations if observation.source == "descendant_process")),
                "",
            ],
            [
                "…from lifecycle hooks",
                str(sum(1 for _, observation in observations if observation.source == "lifecycle")),
                "",
            ],
            [
                "Distinct chat × checkout",
                str(len(pairs)),
                "about the most offers that could have been shown, at one per checkout per ownership",
            ],
        ]
        for move_origin in ORIGIN_ORDER:
            subset = [move for move in moves if move.origin == move_origin]
            outcomes = Counter(move.outcome or UNSETTLED for move in subset)
            detail = ", ".join(f"{count} {name}" for name, count in outcomes.most_common())
            rows.append([f"Moves: {move_origin}", str(len(subset)), esc(detail)])
        return (
            "<h2>From observation to move</h2>"
            "<p>What Threading saw, and what became of it. An offer's own outcome is not journaled; "
            "see Blind spots.</p>" + self.table(["Stage", "Count", "Note"], rows, numeric=[1])
        )

    def moves_section(self) -> str:
        audit = self.audit
        rows = []
        for move in audit.moves:
            journey = audit.journeys.get(move.session)
            if journey is None:
                continue
            after = "—"
            if move.outcome == "committed":
                after = esc(f"launch {move.launch}; next turn {move.next_turn}")
            outcome = esc(move.outcome or UNSETTLED)
            if move.failure:
                outcome += f"<br><span class=note>{esc(clip(move.failure, REASON_LIMIT))}</span>"
            rows.append(
                [
                    esc(self.when(move.queued_at or move.outcome_at)),
                    self.chat(journey),
                    esc(move.origin) + f"<br><span class=note>{esc(clip(move.reason, REASON_LIMIT))}</span>",
                    self.path(move.checkout),
                    outcome,
                    esc(self.duration(move.wait)),
                    str(move.deferrals),
                    after,
                ]
            )
        return (
            "<h2>Moves</h2>"
            f"<p>Every move decision in the window. <em>Wait</em> is queued → settled, which is how "
            f"long the chat's input fence held. <em>After</em> checks the launch line within "
            f"{RELAUNCH_WINDOW.seconds // 60} minutes and the provider's next turn.</p>"
            + self.table(
                ["Queued", "Chat", "Origin", "Checkout", "Outcome", "Wait", "Deferred", "After"],
                rows,
                numeric=[5, 6],
            )
        )

    def locations_section(self) -> str:
        audit = self.audit
        totals: dict[tuple[str, str], Counter] = defaultdict(Counter)
        for journey in audit.journeys.values():
            for (kind, location), count in journey.locations.items():
                totals[(journey.session.kind, kind)][location] += count
        rows = []
        for (provider, kind), counts in sorted(totals.items()):
            total = sum(counts.values())
            rows.append(
                [esc(provider), esc(kind), str(total)]
                + [percent(counts[location], total) for location in LOCATION_ORDER]
            )
        if not audit.transcripts_read:
            return "<h2>Where agents worked</h2><p class=note>Transcripts were not read (--no-transcripts).</p>"
        return (
            "<h2>Where agents worked</h2>"
            "<p>Each file write and command from the providers' transcripts, placed relative to the "
            "checkout that owned the chat at that moment. <em>Sibling checkout</em> is another worktree "
            "of the owning repository: the case the sidebar, Git Review and the corner card get wrong.</p>"
            + self.table(
                ["Provider", "Evidence", "Events"] + list(LOCATION_ORDER),
                rows,
                numeric=range(2, 3 + len(LOCATION_ORDER)),
            )
        )

    def observer_section(self) -> str:
        audit = self.audit
        corroboration: Counter = Counter()
        for _, observation in audit.observations:
            corroboration[(observation.source, observation.corroborated)] += 1
        rows = []
        for source in sorted({source for source, _ in corroboration}):
            judged = corroboration[(source, True)] + corroboration[(source, False)]
            rows.append(
                [
                    esc(source),
                    str(corroboration[(source, True)]),
                    str(corroboration[(source, False)]),
                    str(corroboration[(source, None)]),
                    percent(corroboration[(source, True)], judged),
                ]
            )
        unseen = sorted(
            (
                (journey, episode)
                for journey in audit.journeys.values()
                for episode in journey.episodes
                if episode.verdict != OBSERVED_VISIT
            ),
            key=lambda pair: (VISIT_ORDER.index(pair[1].verdict), -pair[1].writes),
        )[:TOP_ROWS]
        unseen_rows = [
            [
                self.chat(journey),
                self.path(episode.root),
                esc(f"{self.when(episode.start)} → {self.when(episode.end)}"),
                str(episode.writes),
                esc(episode.verdict),
            ]
            for journey, episode in unseen
        ]
        visits: Counter = Counter(
            (surface_of(journey.session), episode.verdict)
            for journey in audit.journeys.values()
            for episode in journey.episodes
        )
        visit_rows = [
            [esc(surface)] + [str(visits[(surface, verdict)]) for verdict in VISIT_ORDER]
            for surface in sorted({surface for surface, _ in visits})
        ]
        return (
            "<h2>How well Threading notices</h2>"
            f"<p>An observation is <em>corroborated</em> when the transcript shows work in that checkout "
            f"from {EVIDENCE_BEFORE.seconds // 60} minutes before to {EVIDENCE_AFTER.seconds // 60} minutes "
            f"after it. Claude's command locations are parsed, so a Claude observation caused by a build "
            f"started without <code>cd</code> can read as uncorroborated.</p>"
            + self.table(
                ["Source", "Corroborated", "Uncorroborated", "No transcript", "Rate"], rows, numeric=[1, 2, 3, 4]
            )
            + "<p>Visits where the agent <em>wrote files</em> in a sibling checkout, which are exact for "
            "both providers. <em>Missed</em>: no observation near the visit, and entering that checkout "
            "would have been journaled. <em>Unclear</em>: the chat's last announced checkout was this one, "
            "and since returning home is not journaled Threading may still have known.</p>"
            + self.table(["Surface"] + list(VISIT_ORDER), visit_rows, numeric=[1, 2, 3])
            + self.table(
                ["Chat", "Sibling checkout", "When", "Writes", "Verdict"], unseen_rows, numeric=[3]
            )
        )

    def chats_section(self) -> str:
        audit = self.audit

        def weight(journey: Journey) -> tuple[int, float]:
            sibling = sum(count for (_, location), count in journey.locations.items() if location in SIBLINGS)
            return (len(journey.observations) + 20 * len(journey.moves) + sibling, journey.drift_minutes)

        ranked = sorted(
            (journey for journey in audit.journeys.values() if journey.observations or journey.moves or journey.episodes),
            key=weight,
            reverse=True,
        )[:TOP_CHATS]
        rows = []
        for journey in ranked:
            writes = Counter()
            for (kind, location), count in journey.locations.items():
                if kind == WRITE:
                    writes[location] += count
            moves = Counter(move.outcome or UNSETTLED for move in journey.moves)
            state = []
            if journey.session.muted:
                state.append("muted")
            if journey.session.pending_move:
                state.append(f"stored move: {journey.session.pending_move.get('phase')}")
            rows.append(
                [
                    self.chat(journey),
                    esc(journey.project.name if journey.project else "—"),
                    str(len(journey.observations)),
                    str(len({observation.root for observation in journey.observations})),
                    str(journey.peak_hour),
                    esc(", ".join(f"{count} {name}" for name, count in moves.most_common()) or "—"),
                    str(writes[HOME]),
                    str(writes[SIBLING] + writes[TEMPORARY_SIBLING]),
                    str(writes[OTHER_REPOSITORY] + writes[UNPROVEN]),
                    str(writes[TEMPORARY]),
                    f"{journey.drift_minutes:.0f}",
                    esc(", ".join(state) or "—"),
                ]
            )
        return (
            "<h2>Chats</h2>"
            "<p>The chats with the most checkout activity. <em>Peak/h</em> is the most observations in one "
            "hour; a high value with few checkouts is a chat flapping between home and a sibling. "
            "<em>Drift min</em> spans the visits writing in a sibling checkout.</p>"
            + self.table(
                [
                    "Chat",
                    "Project",
                    "Observed",
                    "Checkouts",
                    "Peak/h",
                    "Moves",
                    "Writes home",
                    "Sibling",
                    "Other",
                    "Temporary",
                    "Drift min",
                    "State",
                ],
                rows,
                numeric=[2, 3, 4, 6, 7, 8, 9, 10],
            )
        )

    def checkouts_section(self) -> str:
        audit = self.audit
        observed: dict[str, list[tuple[Journey, Observation]]] = defaultdict(list)
        for journey, observation in audit.observations:
            observed[observation.root].append((journey, observation))
        moved_to = Counter(move.checkout for move in audit.moves if move.outcome == "committed")
        rows = []
        for root, entries in sorted(observed.items(), key=lambda item: -len(item[1]))[:TOP_ROWS]:
            flags = []
            if is_temporary(root):
                flags.append("temporary")
            if not os.path.lexists(root):
                flags.append("gone")
            rows.append(
                [
                    self.path(root),
                    str(len(entries)),
                    str(len({journey.session.id for journey, _ in entries})),
                    str(moved_to[root]),
                    esc(", ".join(flags) or "—"),
                ]
            )
        return (
            "<h2>Checkouts chats were observed in</h2>"
            + self.table(["Checkout", "Observations", "Chats", "Moved here", "Now"], rows, numeric=[1, 2, 3])
        )

    def store_section(self) -> str:
        audit = self.audit
        rows = []
        for session in sorted(
            (session for session in audit.store.sessions.values() if session.pending_move),
            key=lambda session: str(session.pending_move.get("requestedAt")),
        ):
            pending = session.pending_move or {}
            target = pending.get("checkoutPath")
            journey = audit.journeys.get(session.id) or Journey(
                session=session, project=audit.store.projects.get(session.project_id)
            )
            rows.append(
                [
                    esc(self.when(cocoa_time(pending.get("requestedAt")))),
                    self.chat(journey),
                    esc(pending.get("phase") or "—"),
                    esc(pending.get("authorityBasis") or "—"),
                    self.path(canonical_path(target) if isinstance(target, str) and target else None),
                    esc("exists" if isinstance(target, str) and os.path.lexists(target) else "gone"),
                    esc(clip(str(pending.get("failureDescription") or ""), REASON_LIMIT) or "—"),
                ]
            )
        managed = Counter()
        errors = Counter()
        for session in audit.store.sessions.values():
            if not session.managed:
                continue
            managed[
                (
                    str(session.managed.get("state")),
                    str(session.managed.get("delivery")),
                    "archived" if session.archived else "active",
                )
            ] += 1
            error = session.managed.get("lastError")
            if isinstance(error, str) and error:
                errors[clip(error, REASON_LIMIT)] += 1
        managed_rows = [
            [esc(state), esc(delivery), esc(archived), str(count)]
            for (state, delivery, archived), count in sorted(managed.items())
        ]
        error_rows = [[esc(error), str(count)] for error, count in errors.most_common(15)]
        preferences = audit.preferences
        muted = sum(1 for session in audit.store.sessions.values() if session.muted)
        return (
            "<h2>What the store holds now</h2>"
            f"<p>{muted} of {len(audit.store.sessions)} chats have checkout notices muted; muting all "
            f"notices is {'on' if preferences['checkoutNoticesMuted'] else 'off'}; the move authority "
            f"policy is <code>{esc(preferences['sessionCheckoutAuthorityPolicy'])}</code>.</p>"
            "<p>Moves still stored on a chat. A failed move keeps Retry and Cancel until someone answers it.</p>"
            + self.table(
                ["Requested", "Chat", "Phase", "Basis", "Target", "Target now", "Failure"], rows
            )
            + "<p>Managed workspaces by state, a chat that runs in its own detached worktree.</p>"
            + self.table(["State", "Delivery", "Chat", "Count"], managed_rows, numeric=[3])
            + self.table(["Last error", "Chats"], error_rows, numeric=[1])
        )

    def quality_section(self) -> str:
        audit = self.audit
        messages = sorted({message for message, _ in audit.attribution})
        rows = [
            [
                esc(message),
                str(audit.attribution[(message, REAL)]),
                str(audit.attribution[(message, TEST_HOST)]),
                str(audit.attribution[(message, NOT_IN_STORE)]),
            ]
            for message in messages
            if message in CHECKOUT_MESSAGES or message == LAUNCHING
        ]
        coverage_rows = [
            [esc(kind), esc(verdict), str(count)] for (kind, verdict), count in sorted(audit.coverage.items())
        ]
        files = audit.journal.files
        span = f"{files[0]} … {files[-1]}" if files else "none"
        return (
            "<h2>Data quality</h2>"
            f"<p>Journal: {len(files)} files ({esc(span)}), {audit.journal.lines:,} lines, of which "
            f"{audit.journal.candidates:,} concern checkouts, launches or transcripts in the window. A line counts "
            "only when its chat is in the store; <em>test host</em> lines name a scratch path, and "
            "<em>not in store</em> lines belong to deleted chats or to tests that named none.</p>"
            + self.table(["Message", "Real", "Test host", "Not in store"], rows, numeric=[1, 2, 3])
            + f"<p>Transcripts: {audit.transcripts.files} files, "
            f"{audit.transcripts.bytes / 1_000_000:,.0f} MB, read in {audit.transcripts.seconds:.1f} s.</p>"
            + self.table(["Provider", "Transcript", "Chats"], coverage_rows, numeric=[2])
        )


def percent(part: int, whole: int) -> str:
    return f"{100 * part / whole:.0f} %" if whole else "—"


def render_text(audit: Audit, summary: dict) -> str:
    observations = summary["observations"]
    moves = audit.moves
    committed = [move for move in moves if move.outcome == "committed"]
    visits = summary["sibling_write_visits"]
    return "\n".join(
        [
            f"Window: {audit.since.astimezone():%Y-%m-%d} → {audit.until.astimezone():%Y-%m-%d %H:%M}",
            f"Observations: {observations['total']} in {observations['chats']} chats "
            f"({observations['temporary_checkouts']} in temporary directories)",
            f"Moves committed: {len(committed)}; Move Chat accepted: {summary['moves']['move_chat_accepted']}; "
            f"failed: {sum(1 for move in moves if move.outcome == 'failed')}",
            f"Next turn in destination: {sum(1 for move in committed if move.next_turn == 'destination')} "
            f"of {len(committed)}",
            f"Sibling-writing visits: {visits['total']} ("
            + ", ".join(f"{visits['by_verdict'].get(verdict, 0)} {verdict}" for verdict in VISIT_ORDER)
            + ")",
            f"Stored pending/failed moves: {sum(summary['store']['pending_moves'].values())}",
        ]
    )


# MARK: - Command line


def validate_since(value: str) -> date:
    try:
        return date.fromisoformat(value)
    except ValueError as error:
        raise argparse.ArgumentTypeError("--since must be YYYY-MM-DD") from error


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Write a private local report of how chats moved between checkouts."
    )
    parser.add_argument(
        "--support",
        type=Path,
        default=DEFAULT_SUPPORT_DIRECTORY,
        help="Threading's Application Support directory (default: %(default)s).",
    )
    parser.add_argument(
        "--home",
        type=Path,
        default=Path.home(),
        help="Home directory holding the providers' ~/.claude* and ~/.codex* roots.",
    )
    parser.add_argument(
        "--preferences",
        type=Path,
        default=DEFAULT_PREFERENCES,
        help="The app's preferences plist (default: %(default)s).",
    )
    parser.add_argument(
        "--since",
        type=validate_since,
        help="First day to include, YYYY-MM-DD (default: the oldest journal file).",
    )
    parser.add_argument(
        "--output-dir",
        type=Path,
        default=DEFAULT_OUTPUT_DIRECTORY,
        help="Where report.html and summary.json go (default: <repo>/.build/checkout-journeys).",
    )
    parser.add_argument(
        "--no-transcripts",
        action="store_true",
        help="Skip the providers' transcripts: faster, but no ground truth.",
    )
    arguments = parser.parse_args()

    support = arguments.support.expanduser()
    if not (support / DATABASE_NAME).is_file():
        parser.error(f"no {DATABASE_NAME} in {support}")
    first_day = arguments.since or earliest_journal_day(support / "Logs")
    if first_day is None:
        parser.error(f"no journal files in {support / 'Logs'}")
    since = datetime.combine(first_day, datetime.min.time()).astimezone()

    audit = run_audit(
        support=support,
        home=arguments.home.expanduser(),
        preferences=arguments.preferences.expanduser(),
        since=since,
        read_transcripts=not arguments.no_transcripts,
    )
    summary = summarize(audit)
    output = arguments.output_dir.expanduser()
    output.mkdir(parents=True, exist_ok=True)
    (output / "report.html").write_text(Renderer(audit).render(), encoding="utf-8")
    (output / "summary.json").write_text(json.dumps(summary, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    print(render_text(audit, summary))
    print(output / "report.html")
    print(output / "summary.json")


if __name__ == "__main__":
    sys.exit(main())
