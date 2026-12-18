#!/usr/bin/env python3
"""Local Sumi source sanitizer — run only on a copy of the original project."""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

from sanitize_lib import format_stdout_summary, run_sanitization


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description=(
            "Sanitize withheld Sumi sources for public repo export. "
            "Never run against the only copy of your project."
        )
    )
    parser.add_argument(
        "input_project",
        type=Path,
        help="Path to a separate copy of the original Sumi project root",
    )
    parser.add_argument(
        "export_dir",
        type=Path,
        help="Directory where sanitized files are written (created if needed)",
    )
    parser.add_argument(
        "--rules",
        type=Path,
        default=Path(__file__).resolve().parent / "rules.json",
        help="Rules file (default: tools/sanitize/rules.json)",
    )
    args = parser.parse_args(argv)

    input_root = args.input_project.expanduser().resolve()
    export_root = args.export_dir.expanduser().resolve()
    rules_path = args.rules.expanduser().resolve()

    if not input_root.is_dir():
        print(f"error: input project is not a directory: {input_root}", file=sys.stderr)
        return 2
    if not rules_path.is_file():
        print(f"error: rules file not found: {rules_path}", file=sys.stderr)
        return 2

    try:
        summary = run_sanitization(input_root, export_root, rules_path)
    except SystemExit as e:
        print(str(e), file=sys.stderr)
        return 1

    print(format_stdout_summary(summary))
    # Exit non-zero if any mismatch or missing inputs (auditable failure).
    if summary["skipped_mismatch"] or summary["missing"]:
        return 3
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
