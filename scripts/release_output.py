#!/usr/bin/env python3
"""Locate release failures without forwarding build output or assertion values."""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re


SCAN_BYTES = 64 * 1024 * 1024
LINE_BYTES = 4096
MAX_FINDINGS = 8
ANSI = re.compile(rb"\x1b\[[0-9;]*m")
SOURCE = re.compile(
    rb"(?:^|/)([\w.+-]{1,120}\.(?:swift|m|mm|c|h|cpp):\d{1,9}(?::\d{1,6})?): (?:fatal )?error: "
)
XCTEST = re.compile(rb"-\[([\w.]{1,120}) (test\w{0,180})\] : (XCT\w{1,50})?")
UNITTEST = re.compile(rb"(?:FAIL|ERROR): (test\w{0,180}) \(([\w.]{1,120})\)")
RATCHET = re.compile(
    rb"(?:swift-warning-ratchet: [\w./+-]{1,240}\.swift: "
    rb"(?:warnings|Swift-6-mode diagnostics) grew from \d{1,9} to \d{1,9}"
    rb"|bundle-size: [\w./+ -]{1,120}: (?:new embedded payload|grew \+[\d.]{1,16} MB (?:on disk|compressed)))"
)
MARKERS = (b"FAIL:", b"ERROR:", b"swift-warning-ratchet:", b"bundle-size:", b"fatal:", b"\x1b[")


def finding(line: bytes) -> str | None:
    if b"error: " in line and (source := SOURCE.search(line)):
        location = source[1].decode()
        case = XCTEST.match(line, source.end())
        if case:
            return f"{location} {case[1].decode()}/{case[2].decode()} {(case[3] or b'').decode()}".rstrip()
        return location
    if match := UNITTEST.match(line):
        return f"{match[2].decode()}.{match[1].decode()}"
    if match := RATCHET.match(line):
        return match[0].decode()
    return None


def failure_report(log: Path) -> dict:
    """Scan once on failure. Only structural matches and positions leave the log."""
    report = {"log": str(log)}
    findings = {}
    with log.open("rb") as stream:
        start = max(0, log.stat().st_size - SCAN_BYTES)
        if start:
            stream.seek(start)
            report["partial_scan"] = True
        # A compiler invocation can itself be megabytes. Ignore continuation chunks.
        continuation = bool(start)
        line_number = 0
        while chunk := stream.readline(LINE_BYTES):
            prefix = not continuation
            continuation = not chunk.endswith(b"\n")
            if not prefix:
                continue
            line_number += 1
            if b"error:" not in chunk and not chunk.startswith(MARKERS):
                continue
            line = ANSI.sub(b"", chunk)
            if line.startswith(b"error: could not re-enable release.yml"):
                report["warning"] = "Re-enable release.yml on GitHub"
            item = finding(line)
            if item:
                if item not in findings and len(findings) == MAX_FINDINGS:
                    report["more"] = True
                    continue
                findings.setdefault(item, item if start else f"L{line_number} {item}")
            elif not start and line.startswith((b"error:", b"fatal:")):
                report["last_error_line"] = line_number
    if findings:
        report["diagnostics"] = list(findings.values())
        report.pop("last_error_line", None)
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    print(json.dumps(failure_report(parser.parse_args().log)))
