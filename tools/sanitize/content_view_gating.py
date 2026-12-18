"""Compile-time gating for ONE_OFF repair references in ContentView."""

from __future__ import annotations

import re
from pathlib import Path


def _statement_end(lines: list[str], start: int) -> int:
    depth = 0
    started = False
    j = start
    while j < len(lines):
        opens = lines[j].count("{")
        closes = lines[j].count("}")
        if opens:
            started = True
        depth += opens - closes
        if started and depth <= 0:
            return j
        if not started and j > start and lines[j].strip().endswith(")"):
            return j
        j += 1
        if j - start > 400:
            return start
    return min(len(lines) - 1, start)


def _merge_ranges(ranges: list[tuple[int, int]]) -> list[tuple[int, int]]:
    if not ranges:
        return []
    ranges = sorted(ranges)
    out = [ranges[0]]
    for a, b in ranges[1:]:
        la, lb = out[-1]
        if a <= lb + 1:
            out[-1] = (la, max(lb, b))
        else:
            out.append((a, b))
    return out


def apply_one_off_compile_gating(
    lines: list[str],
    config: dict,
) -> tuple[list[str], int]:
    """Wrap symbol call-site statements in #if SUMI_PRIVATE_REPAIRS. Returns (lines, wrap_count)."""
    symbols = config.get("symbols", [])
    flag = config.get("compile_flag", "SUMI_PRIVATE_REPAIRS")
    if not symbols:
        return lines, 0

    candidate_starts: list[int] = []
    for i, line in enumerate(lines):
        if any(sym in line for sym in symbols):
            candidate_starts.append(i)

    ranges: list[tuple[int, int]] = []
    for i in candidate_starts:
        ranges.append((i, _statement_end(lines, i)))
    ranges = _merge_ranges(ranges)

    out = list(lines)
    wrapped = 0
    for start, end in reversed(ranges):
        if start > 0 and f"#if {flag}" in out[start - 1]:
            continue
        indent = re.match(r"^(\s*)", out[start]).group(1)
        block = out[start : end + 1]
        out[start : end + 1] = [
            f"{indent}#if {flag}",
            *block,
            f"{indent}#endif",
        ]
        wrapped += 1
    return out, wrapped


def load_one_off_config(tools_dir: Path) -> dict | None:
    path = tools_dir / "one_off_repairs.json"
    if not path.is_file():
        return None
    import json

    return json.loads(path.read_text(encoding="utf-8"))
