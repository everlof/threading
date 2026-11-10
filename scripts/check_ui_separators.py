#!/usr/bin/env python3
"""No new "·" in user-facing text.

A middle dot joins two facts into one label — "Connected · LAN", "Ready · no account required",
"In your account · on this iPhone". It reads as one thing while meaning two, it cannot be styled,
truncated or announced per part, and every one of them is a component that was never built: a
status badge, a fact row, a second line. The design system says so
(`docs/architecture/design-system.md`, "One fact per label"); this script keeps it from growing
while the existing uses are replaced page by page.

It is a ratchet, like the warning and main-actor baselines: `scripts/config/ui-separators.json`
records how many string literals per Swift file and how many catalog keys carry the dot today.
A count may fall — run with `--update` to lower the ceiling — and never rise; a file or catalog
that had none may not gain one.
"""

import json
import pathlib
import re
import sys

DOT = "·"
SOURCE_ROOTS = ("Sources/Threading", "Sources/ThreadingMobile")
CATALOGS = (
    "Sources/Threading/Resources/Localizable.xcstrings",
    "Sources/ThreadingMobile/Localizable.xcstrings",
)
BASELINE = "scripts/config/ui-separators.json"
LITERAL = re.compile(r'"(?:[^"\\\n]|\\.)*"')


def literal_count(source: str) -> int:
    """String literals carrying the dot, outside line comments."""
    count = 0
    for line in source.splitlines():
        stripped = line.lstrip()
        if stripped.startswith("//"):
            continue
        count += sum(1 for literal in LITERAL.findall(line) if DOT in literal)
    return count


def measure(root: pathlib.Path) -> dict:
    files = {}
    for source_root in SOURCE_ROOTS:
        for path in sorted((root / source_root).rglob("*.swift")):
            count = literal_count(path.read_text(encoding="utf-8", errors="replace"))
            if count:
                files[str(path.relative_to(root))] = count
    catalogs = {}
    for catalog in CATALOGS:
        strings = json.loads((root / catalog).read_text(encoding="utf-8"))["strings"]
        catalogs[catalog] = sum(1 for key in strings if DOT in key)
    return {"files": files, "catalogs": catalogs}


def regressions(measured: dict, baseline: dict) -> list:
    problems = []
    for path, count in sorted(measured["files"].items()):
        ceiling = baseline.get("files", {}).get(path, 0)
        if count > ceiling:
            problems.append(f"{path}:1: error: {count} string literal(s) join facts with \"{DOT}\" "
                            f"(ceiling {ceiling})")
    for catalog, count in sorted(measured["catalogs"].items()):
        ceiling = baseline.get("catalogs", {}).get(catalog, 0)
        if count > ceiling:
            problems.append(f"{catalog}:1: error: {count} keys join facts with \"{DOT}\" (ceiling {ceiling})")
    return problems


def main() -> int:
    root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("--") else ".").resolve()
    measured = measure(root)
    baseline_path = root / BASELINE
    if "--update" in sys.argv:
        baseline_path.write_text(json.dumps(measured, indent=2, sort_keys=True, ensure_ascii=False) + "\n",
                                 encoding="utf-8")
        print(f"ui-separators: baseline written ({sum(measured['files'].values())} literals)")
        return 0
    baseline = json.loads(baseline_path.read_text(encoding="utf-8"))
    problems = regressions(measured, baseline)
    if problems:
        for problem in problems:
            print(problem, file=sys.stderr)
        print(f"ui-separators: one fact per label — use a status badge, a fact row or a second line "
              f"instead of \"{DOT}\" (docs/architecture/design-system.md)", file=sys.stderr)
        return 1
    total = sum(measured["files"].values())
    ceiling = sum(baseline.get("files", {}).values())
    lowered = " — lower the ceiling with --update" if total < ceiling else ""
    print(f"ui-separators: clean ({total} of {ceiling} literals left){lowered}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
