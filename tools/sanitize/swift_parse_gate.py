"""Optional swiftc -parse validation for sanitized Swift outputs."""

from __future__ import annotations

import shutil
import subprocess
import tempfile
from pathlib import Path


def swiftc_parse_available() -> bool:
    for cmd in ("swiftc", "xcrun"):
        if shutil.which(cmd) is None:
            continue
        if cmd == "swiftc":
            return True
        try:
            r = subprocess.run(
                ["xcrun", "--find", "swiftc"],
                capture_output=True,
                text=True,
                timeout=10,
            )
            return r.returncode == 0
        except (OSError, subprocess.SubprocessError):
            continue
    return False


def check_swift_parse(source: str, *, filename: str = "check.swift") -> tuple[bool, str]:
    """
    Returns (ok, detail). ok=True when parse succeeds or swiftc is unavailable.
    detail is exit/category only (no source echoed).
    """
    if not swiftc_parse_available():
        return True, "swiftc_unavailable"

    with tempfile.TemporaryDirectory() as td:
        path = Path(td) / filename
        path.write_text(source, encoding="utf-8")
        if shutil.which("swiftc"):
            cmd = ["swiftc", "-parse", str(path)]
        else:
            cmd = ["xcrun", "swiftc", "-parse", str(path)]
        try:
            r = subprocess.run(
                cmd,
                capture_output=True,
                text=True,
                timeout=120,
            )
        except (OSError, subprocess.SubprocessError) as exc:
            return False, f"swiftc_invoke_failed:{type(exc).__name__}"
        if r.returncode == 0:
            return True, "parse_ok"
        return False, f"parse_failed:exit={r.returncode}"
