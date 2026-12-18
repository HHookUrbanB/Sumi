#!/usr/bin/env python3
"""Regenerate rules.json from a sanitization manifest (no private values emitted)."""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("manifest", type=Path, help="sanitization-manifest.json")
    parser.add_argument(
        "-o",
        "--output",
        type=Path,
        default=Path(__file__).resolve().parent / "rules.json",
    )
    args = parser.parse_args()
    data = json.loads(args.manifest.read_text(encoding="utf-8"))
    rules = {
        "manifest_parent_commit": data.get("parent_commit", ""),
        "files": [],
    }
    for fr in data.get("file_reviews", []):
        if fr.get("verdict") not in (
            "excluded_private_production_evidence",
            "excluded_private",
        ):
            continue
        entry = {
            "path": fr["path"],
            "lines": fr["lines"],
            "verdict": fr["verdict"],
            "private_blocks": fr.get("private_or_production_evidence_blocks", []),
            "reason": fr.get("reason", ""),
        }
        if "sha256" in fr:
            entry["sha256"] = fr["sha256"]
        path = fr["path"]
        if path.startswith("SumiTests/"):
            entry["kind"] = "swift_test"
        elif path.endswith(".swift"):
            entry["kind"] = "swift"
        elif path.endswith(".md"):
            entry["kind"] = "markdown"
        if path == "HANDOFF_2026-10-04.md":
            entry["export_policy"] = "always_local"
        rules["files"].append(entry)
    args.output.write_text(json.dumps(rules, indent=2) + "\n", encoding="utf-8")
    print(f"wrote {args.output} ({len(rules['files'])} files)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
