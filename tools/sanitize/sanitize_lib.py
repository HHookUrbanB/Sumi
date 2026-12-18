"""Core sanitization logic (Python 3 stdlib only)."""

from __future__ import annotations

import hashlib
import json
import re
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterable, Sequence

from content_view_gating import apply_one_off_compile_gating, load_one_off_config
from multiline_strings import repair_empty_brace_bodies_in_blocks, rewrite_multiline_strings_in_blocks
from swift_parse_gate import check_swift_parse
from literal_analysis import (
    finding_is_blocking,
    line_has_data_bearing_literal,
    scan_line_privacy,
)

RULES_VERSION = "4"

# Placeholders — safe to appear in outputs and privacy self-check allowlists.
SYNTHETIC_STRINGS = (
    "Sample Bank",
    "Sample Merchant",
    "Sample Account",
    "sample-archive-id",
    "0000",
    "1970-01-01",
    "00000000-0000-0000-0000-000000000000",
    "/Users/sample/SumiPlaceholder",
    "Sample narrative placeholder",
    "production data withheld",
)
ZERO_UUID = "00000000-0000-0000-0000-000000000000"
SKIP_MESSAGE = "Sanitized export: production data withheld"

STRING_PLACEHOLDER_CYCLE = (
    "Sample Bank",
    "Sample Merchant",
    "Sample Account",
    "sample-archive-id",
    "0000",
    "1970-01-01",
    ZERO_UUID,
    "Sample narrative placeholder",
)

# Obvious synthetic digit runs (all same digit, length >= 4).
_ALLOWED_DIGIT_RUN = re.compile(r"^0{4,}$|^1{4,}$")


@dataclass
class FileRule:
    path: str
    lines: int
    verdict: str
    private_blocks: list[list[int]]
    reason: str = ""
    sha256: str | None = None
    kind: str = "swift"
    export_policy: str | None = None

    @staticmethod
    def from_dict(d: dict) -> "FileRule":
        return FileRule(
            path=d["path"],
            lines=d["lines"],
            verdict=d["verdict"],
            private_blocks=d["private_blocks"],
            reason=d.get("reason", ""),
            sha256=d.get("sha256"),
            kind=d.get("kind", "swift"),
            export_policy=d.get("export_policy"),
        )


@dataclass
class BlockTransformResult:
    lines: list[str]
    manual_review: bool = False
    manual_reason: str = ""
    transform_errors: list[str] = field(default_factory=list)
    unchanged_block_lines: list[int] = field(default_factory=list)
    unchanged_data_bearing_lines: list[int] = field(default_factory=list)


@dataclass
class PrivacyFinding:
    path: str
    line: int
    kind: str
    detail: str  # counts / category only, never original content
    blocking: bool = True


@dataclass
class FileReport:
    path: str
    status: str  # exported | skipped_mismatch | manual_review | missing
    sha_ok: bool | None = None
    lines_ok: bool | None = None
    privacy_findings: list[PrivacyFinding] = field(default_factory=list)
    unchanged_block_line_count: int = 0
    notes: list[str] = field(default_factory=list)


def load_rules(rules_path: Path) -> tuple[dict, list[FileRule]]:
    data = json.loads(rules_path.read_text(encoding="utf-8"))
    files = [FileRule.from_dict(f) for f in data["files"]]
    return data, files


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def validate_paths(input_root: Path, export_root: Path) -> None:
    input_root = input_root.resolve()
    export_root = export_root.resolve()
    if input_root == export_root:
        raise SystemExit("Refusing to run: input path equals export path.")
    # Export must not be inside input (would mix outputs with originals).
    try:
        export_root.relative_to(input_root)
        raise SystemExit(
            "Refusing to run: export directory is inside the input project directory."
        )
    except ValueError:
        pass
    # Input must not be inside export (would read while writing tree).
    try:
        input_root.relative_to(export_root)
        raise SystemExit(
            "Refusing to run: input directory is inside the export directory."
        )
    except ValueError:
        pass


def merge_ranges(ranges: Sequence[Sequence[int]]) -> list[tuple[int, int]]:
    """Merge 1-based inclusive line ranges."""
    if not ranges:
        return []
    sorted_r = sorted((int(a), int(b)) for a, b in ranges)
    out: list[tuple[int, int]] = []
    cur_a, cur_b = sorted_r[0]
    for a, b in sorted_r[1:]:
        if a <= cur_b + 1:
            cur_b = max(cur_b, b)
        else:
            out.append((cur_a, cur_b))
            cur_a, cur_b = a, b
    out.append((cur_a, cur_b))
    return out


def line_in_ranges(line_no: int, ranges: list[tuple[int, int]]) -> bool:
    return any(a <= line_no <= b for a, b in ranges)


def _classify_string_content(inner: str) -> str:
    if re.fullmatch(r"[0-9a-fA-F-]{36}", inner.replace(" ", "")) and inner.count("-") >= 4:
        return ZERO_UUID
    if re.search(r"\d{4}[-/]\d{1,2}[-/]\d{1,2}", inner) or re.search(
        r"\d{1,2}[-/]\d{1,2}[-/]\d{4}", inner
    ):
        return "1970-01-01"
    if inner.startswith("/") or inner.startswith("~") or ":/" in inner:
        return "/Users/sample/SumiPlaceholder"
    if re.fullmatch(r"\d{4,}", inner):
        return "0000"
    if re.search(r"\d", inner) and len(inner) > 2:
        return "0000"
    return STRING_PLACEHOLDER_CYCLE[hash(inner) % len(STRING_PLACEHOLDER_CYCLE)]


def _replace_string_literals(line: str, counter: list[int]) -> tuple[str, bool]:
    """Replace Swift double-quoted string literals on a line."""
    out: list[str] = []
    i = 0
    changed = False
    n = len(line)
    while i < n:
        if line[i] == '"':
            # Skip raw string prefix #...#
            start = i
            j = i
            if j > 0 and line[j - 1] == "#":
                # Already handled as part of previous token — rare on same line
                pass
            # Detect opening #" or """
            hash_count = 0
            k = i - 1
            while k >= 0 and line[k] == "#":
                hash_count += 1
                k -= 1
            if hash_count > 0:
                end_pat = '"' + "#" * hash_count
                close = line.find(end_pat, i + 1)
                if close == -1:
                    return line, False
                inner = line[i + 1 : close]
                repl = _classify_string_content(inner)
                raw_open = "#" * hash_count + '"'
                out.append(f"{raw_open}{repl}\"{'#' * hash_count}")
                changed = True
                i = close + len(end_pat)
                counter[0] += 1
                continue
            if line.startswith('"""', i):
                end = line.find('"""', i + 3)
                if end == -1:
                    return line, False
                repl = "Sample narrative placeholder"
                out.append(f'"""{repl}"""')
                changed = True
                i = end + 3
                counter[0] += 1
                continue
            # Standard "..."
            j = i + 1
            while j < n:
                if line[j] == "\\":
                    j += 2
                    continue
                if line[j] == '"':
                    break
                j += 1
            else:
                return line, False
            inner = line[i + 1 : j]
            repl = _classify_string_content(inner)
            out.append(json.dumps(repl, ensure_ascii=False))
            changed = True
            i = j + 1
            counter[0] += 1
            continue
        out.append(line[i])
        i += 1
    return "".join(out), changed


_SWIFT_CAPTURE = re.compile(r"\$\d+")

_NUM_PATTERN = re.compile(
    r"(?<![A-Za-z0-9_])"
    r"(?P<num>"
    r"0x[0-9a-fA-F]+"
    r"|0o[0-7]+"
    r"|0b[01]+"
    r"|\d+\.\d+"
    r"|\d+"
    r")"
    r"(?![A-Za-z0-9_])"
)

# Identifiers with 4+ digit runs (data-like suffixes).
_ID_DIGIT_RUN = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)")

_MD_PATH = re.compile(r"(?:~|/Users|/Volumes)/\S+")


def _iter_outside_strings(line: str) -> list[tuple[bool, str]]:
    """Split line into (is_string_literal, text) segments."""
    segments: list[tuple[bool, str]] = []
    i = 0
    n = len(line)
    buf: list[str] = []
    in_string = False

    def flush() -> None:
        if buf:
            segments.append((in_string, "".join(buf)))
            buf.clear()

    while i < n:
        if not in_string and line[i] == '"':
            flush()
            in_string = True
            buf.append('"')
            i += 1
            if line.startswith('"""', i - 1):
                end = line.find('"""', i + 2)
                if end == -1:
                    segments.append((True, line[i - 1 :]))
                    return segments
                buf.clear()
                segments.append((True, line[i - 1 : end + 3]))
                i = end + 3
                in_string = False
                continue
            while i < n:
                buf.append(line[i])
                if line[i] == "\\":
                    if i + 1 < n:
                        buf.append(line[i + 1])
                        i += 2
                        continue
                elif line[i] == '"':
                    i += 1
                    flush()
                    in_string = False
                    break
                i += 1
            else:
                flush()
                return segments
            continue
        buf.append(line[i])
        i += 1
    flush()
    return segments


def _replace_numbers_in_code_segment(text: str) -> tuple[str, bool]:
    changed = False
    parts: list[str] = []
    last = 0
    for cap in _SWIFT_CAPTURE.finditer(text):
        chunk = text[last : cap.start()]
        if chunk:

            def sub(m: re.Match[str]) -> str:
                nonlocal changed
                s = m.group("num")
                if s.startswith("0x") or s.startswith("0o") or s.startswith("0b"):
                    changed = True
                    return "0"
                if "." in s:
                    changed = True
                    return "0.0"
                changed = True
                return "0"

            parts.append(_NUM_PATTERN.sub(sub, chunk))
        parts.append(cap.group(0))
        last = cap.end()
    tail = text[last:]
    if tail:

        def sub(m: re.Match[str]) -> str:
            nonlocal changed
            s = m.group("num")
            if s.startswith("0x") or s.startswith("0o") or s.startswith("0b"):
                changed = True
                return "0"
            if "." in s:
                changed = True
                return "0.0"
            changed = True
            return "0"

        parts.append(_NUM_PATTERN.sub(sub, tail))
    return "".join(parts), changed


def _replace_numbers_outside_strings(line: str) -> tuple[str, bool]:
    changed = False
    out: list[str] = []
    for is_str, seg in _iter_outside_strings(line):
        if is_str:
            out.append(seg)
        else:
            seg2, ch = _replace_numbers_in_code_segment(seg)
            out.append(seg2)
            changed = changed or ch
    return "".join(out), changed


def _replace_identifier_digit_runs(line: str) -> tuple[str, bool]:
    """Replace runs of 4+ digits inside identifiers outside string literals."""
    changed = False
    out: list[str] = []

    def fix_id(m: re.Match[str]) -> str:
        nonlocal changed
        ident = m.group(1)
        if re.search(r"\d{4,}", ident):
            changed = True
            return re.sub(r"\d{4,}", "0000", ident)
        return ident

    keywords = {
        "func",
        "var",
        "let",
        "if",
        "else",
        "return",
        "throw",
        "try",
        "import",
        "struct",
        "class",
        "enum",
        "case",
        "static",
        "private",
        "public",
        "internal",
        "fileprivate",
        "extension",
        "protocol",
        "true",
        "false",
        "nil",
        "self",
        "Self",
        "for",
        "while",
        "switch",
        "break",
        "continue",
        "guard",
        "defer",
        "async",
        "await",
        "in",
        "where",
        "init",
        "deinit",
        "subscript",
        "operator",
        "precedencegroup",
        "associatedtype",
        "typealias",
        "some",
        "any",
        "macro",
    }

    for is_str, seg in _iter_outside_strings(line):
        if is_str:
            out.append(seg)
            continue
        parts: list[str] = []
        last = 0
        for m in _ID_DIGIT_RUN.finditer(seg):
            if m.group(1) in keywords:
                continue
            parts.append(seg[last : m.start()])
            parts.append(fix_id(m))
            last = m.end()
        parts.append(seg[last:])
        out.append("".join(parts))
    return "".join(out), changed


def _replace_swift_comments(line: str) -> tuple[str, bool]:
    changed = False
    if "//" in line:

        def sub_line(m: re.Match[str]) -> str:
            nonlocal changed
            if m.group(1).strip():
                changed = True
                return "// Sanitized comment"
            return m.group(0)

        line = re.sub(r"//(.*)$", sub_line, line)
    if "/*" in line and "*/" in line:
        line2, n = re.subn(r"/\*.*?\*/", "/* Sanitized comment */", line)
        if n:
            changed = True
            line = line2
    return line, changed


def _sanitize_markdown_paths(line: str) -> tuple[str, bool]:
    changed = False

    def sub_path(m: re.Match[str]) -> str:
        nonlocal changed
        changed = True
        return "/Users/sample/SumiPlaceholder"

    new = _MD_PATH.sub(sub_path, line)
    return new, changed


def sanitize_line(line: str, *, is_markdown: bool) -> tuple[str, bool, bool]:
    """Returns (new_line, any_change, hard_fail)."""
    counter = [0]
    c0 = False
    if not is_markdown:
        line, c0 = _replace_swift_comments(line)
    s, c1 = _replace_string_literals(line, counter)
    if s == line and '"' in line and counter[0] == 0 and line.count('"') % 2 == 1:
        return line, False, True
    s, c2 = _replace_numbers_outside_strings(s)
    s, c3 = _replace_identifier_digit_runs(s)
    c4 = False
    if is_markdown:
        s, c4 = _sanitize_markdown_paths(s)
        # Backtick code spans with long digit runs
        def bt(m: re.Match[str]) -> str:
            inner = m.group(1)
            if re.search(r"\d{4,}", inner):
                return "`0000`"
            return m.group(0)

        s2 = re.sub(r"`([^`]+)`", bt, s)
        if s2 != s:
            s = s2
            c4 = True
    s, c5 = _redact_residual_digit_runs_in_strings(s)
    return s, c0 or c1 or c2 or c3 or c4 or c5, False


def _redact_residual_digit_runs_in_strings(line: str) -> tuple[str, bool]:
    """Force-redact string literals that still contain digit runs >= 4 in blocks."""
    changed = False

    def scrub(m: re.Match[str]) -> str:
        nonlocal changed
        inner = m.group(1)
        if re.search(r"\d{4,}", inner) and not is_placeholder_string('"' + inner + '"'):
            changed = True
            return '"0000"'
        return m.group(0)

    return re.sub(r'"((?:[^"\\]|\\.)*)"', scrub, line), changed


def transform_file_content(
    original_lines: list[str],
    private_blocks: list[list[int]],
    *,
    kind: str,
) -> BlockTransformResult:
    merged = merge_ranges(private_blocks)
    is_md = kind == "markdown"
    out = list(original_lines)
    unchanged: list[int] = []
    errors: list[str] = []
    manual = False
    manual_reason = ""
    unchanged_data: list[int] = []

    if not is_md and merged:
        out, _ = rewrite_multiline_strings_in_blocks(out, merged)

    for line_no in range(1, len(original_lines) + 1):
        if not line_in_ranges(line_no, merged):
            continue
        idx = line_no - 1
        orig = original_lines[idx]
        new, changed, hard_fail = sanitize_line(orig, is_markdown=is_md)
        if hard_fail:
            manual = True
            manual_reason = "Unbalanced or unsupported string literal"
            errors.append(f"line {line_no}: string literal parse failed")
            out[idx] = orig
            if line_has_data_bearing_literal(orig, is_markdown=is_md):
                unchanged_data.append(line_no)
            continue
        if is_md and not changed and orig.strip() and not orig.strip().startswith("#"):
            new = re.sub(r"\S+", "placeholder", orig)
            if new != orig:
                changed = True
        out[idx] = new if changed else orig
        if not changed:
            unchanged.append(line_no)
            if line_has_data_bearing_literal(orig, is_markdown=is_md):
                unchanged_data.append(line_no)
        elif new == orig and line_has_data_bearing_literal(orig, is_markdown=is_md):
            unchanged_data.append(line_no)

    if unchanged_data and not manual_reason:
        manual = True
        manual_reason = "data-bearing private block lines unchanged after transform"

    if not is_md and merged:
        out, _ = rewrite_multiline_strings_in_blocks(out, merged)
        out, _ = repair_empty_brace_bodies_in_blocks(out, merged)

    return BlockTransformResult(
        lines=out,
        manual_review=manual,
        manual_reason=manual_reason,
        transform_errors=errors,
        unchanged_block_lines=sorted(set(unchanged)),
        unchanged_data_bearing_lines=sorted(set(unchanged_data)),
    )


_TEST_FUNC = re.compile(
    r"^\s*func\s+(test[A-Za-z0-9_]*)\s*\([^)]*\)\s*(?:async\s*)?(?:throws\s*)?\{"
)


def apply_test_skips(
    lines: list[str], private_blocks: list[list[int]]
) -> list[str]:
    """Insert XCTSkip at start of test functions overlapping private blocks."""
    merged = merge_ranges(private_blocks)
    out = list(lines)
    i = 0
    while i < len(out):
        m = _TEST_FUNC.match(out[i])
        if not m:
            i += 1
            continue
        start_line = i + 1
        brace_depth = out[i].count("{") - out[i].count("}")
        j = i
        while brace_depth > 0 and j + 1 < len(out):
            j += 1
            brace_depth += out[j].count("{") - out[j].count("}")
        end_line = j + 1
        overlaps = any(
            start_line <= b and a <= end_line for a, b in merged
        ) or any(line_in_ranges(ln, merged) for ln in range(start_line, end_line + 1))
        if overlaps:
            indent = re.match(r"^(\s*)", out[i + 1] if i + 1 < len(out) else out[i]).group(1)
            if i + 1 < len(out) and "XCTSkip" not in out[i + 1]:
                skip_line = (
                    f'{indent}throw XCTSkip("{SKIP_MESSAGE}")'
                )
                out.insert(i + 1, skip_line)
                j += 1
        i = j + 1
    return out


def is_placeholder_string(s: str) -> bool:
    t = s.strip('"')
    if t in SYNTHETIC_STRINGS or t in STRING_PLACEHOLDER_CYCLE:
        return True
    if t == ZERO_UUID:
        return True
    if t.startswith("Sample ") or t.startswith("sample-"):
        return True
    if re.fullmatch(r"0+", t) and len(t) >= 1:
        return True
    return False


def privacy_self_check(
    path: str,
    original_lines: list[str],
    output_lines: list[str],
    private_blocks: list[list[int]],
) -> list[PrivacyFinding]:
    merged = merge_ranges(private_blocks)
    findings: list[PrivacyFinding] = []
    max_lines = max(len(output_lines), len(original_lines))

    for line_no in range(1, max_lines + 1):
        in_block = line_in_ranges(line_no, merged)
        o_idx = line_no - 1
        orig = original_lines[o_idx] if o_idx < len(original_lines) else ""
        out = output_lines[o_idx] if o_idx < len(output_lines) else ""
        for kind, detail, is_blocking in scan_line_privacy(
            path, line_no, orig, out, in_private_block=in_block
        ):
            findings.append(
                PrivacyFinding(
                    path=path,
                    line=line_no,
                    kind=kind,
                    detail=detail,
                    blocking=is_blocking,
                )
            )
    return findings


def blocking_findings(findings: list[PrivacyFinding]) -> list[PrivacyFinding]:
    return [f for f in findings if f.blocking]


def verify_file(rule: FileRule, file_path: Path) -> tuple[bool, bool, str | None]:
    if not file_path.is_file():
        return False, False, "missing"
    content = file_path.read_text(encoding="utf-8")
    line_count = len(content.splitlines())
    lines_ok = line_count == rule.lines
    sha_ok = True
    if rule.sha256:
        digest = sha256_file(file_path)
        sha_ok = digest == rule.sha256
    return sha_ok, lines_ok, None


def _build_output_text(out_lines: list[str], ends_with_newline: bool) -> str:
    text = "\n".join(out_lines)
    if ends_with_newline:
        text += "\n"
    return text


def _requires_manual_review(
    tr: BlockTransformResult,
    findings: list[PrivacyFinding],
    bare: list[str],
    out_lines: list[str],
    private_blocks: list[list[int]],
) -> tuple[bool, list[str]]:
    notes: list[str] = []
    if tr.manual_review:
        notes.append(tr.manual_reason or "transform flagged manual review")
    data_unchanged = len(set(tr.unchanged_data_bearing_lines))
    if data_unchanged > 0:
        notes.append(f"unchanged_data_bearing_block_line_count={data_unchanged}")
    notes.append(
        f"unchanged_structural_block_line_count={len(set(tr.unchanged_block_lines))}"
    )
    blockers = blocking_findings(findings)
    if blockers:
        notes.append(f"blocking_privacy_finding_count={len(blockers)}")
    advisories = len(findings) - len(blockers)
    if advisories:
        notes.append(f"advisory_privacy_finding_count={advisories}")
    merged = merge_ranges(private_blocks)
    for i, (o, n) in enumerate(zip(bare, out_lines), start=1):
        if line_in_ranges(i, merged):
            continue
        if o != n:
            notes.append(f"non-block line {i} changed unexpectedly")
    needs = (
        tr.manual_review
        or data_unchanged > 0
        or len(blockers) > 0
        or any(n.startswith("non-block line") for n in notes)
    )
    return needs, notes


def process_one_file(
    rule: FileRule,
    input_root: Path,
    export_root: Path,
    manual_root: Path,
    *,
    one_off_config: dict | None = None,
) -> FileReport:
    rel = Path(rule.path)
    src = input_root / rel
    report = FileReport(path=rule.path, status="pending")

    if not src.is_file():
        report.status = "missing"
        report.notes.append("input file not found")
        return report

    sha_ok, lines_ok, _ = verify_file(rule, src)
    report.sha_ok = sha_ok
    report.lines_ok = lines_ok
    if rule.sha256 and not sha_ok:
        report.status = "skipped_mismatch"
        report.notes.append("sha256 mismatch")
        return report
    if not lines_ok:
        report.status = "skipped_mismatch"
        report.notes.append(f"line count mismatch (expected {rule.lines})")
        return report

    if rule.export_policy == "always_local":
        report.status = "local_only"
        report.notes.append("HANDOFF and similar docs are never exported; keep on Mac only")
        return report

    original_text = src.read_text(encoding="utf-8")
    original_lines = original_text.splitlines(keepends=True)
    # Normalize to lines without keepends for transform, preserve newline style at end
    bare = [ln.rstrip("\n\r") for ln in original_lines]
    ends_with_newline = original_text.endswith("\n")

    tr = transform_file_content(bare, rule.private_blocks, kind=rule.kind)
    out_lines = tr.lines
    if rule.kind == "swift_test":
        out_lines = apply_test_skips(out_lines, rule.private_blocks)

    findings = privacy_self_check(
        rule.path, bare, out_lines, rule.private_blocks
    )
    report.privacy_findings = findings
    report.unchanged_block_line_count = len(set(tr.unchanged_data_bearing_lines))

    needs_manual, notes = _requires_manual_review(
        tr, findings, bare, out_lines, rule.private_blocks
    )
    report.notes.extend(notes)

    if (
        not needs_manual
        and one_off_config
        and rule.path == one_off_config.get("content_view_path", "Sumi/ContentView.swift")
    ):
        out_lines, wrap_count = apply_one_off_compile_gating(out_lines, one_off_config)
        if wrap_count:
            report.notes.append(f"one_off_compile_gating_wrap_count={wrap_count}")

    if not needs_manual and rule.kind in ("swift", "swift_test"):
        parse_ok, parse_detail = check_swift_parse(
            _build_output_text(out_lines, ends_with_newline),
            filename=Path(rule.path).name,
        )
        if not parse_ok:
            needs_manual = True
            report.notes.append(f"swift_parse_gate:{parse_detail}")

    text = _build_output_text(out_lines, ends_with_newline)
    if needs_manual:
        dest = manual_root / rel
        report.status = "manual_review"
    else:
        dest = export_root / rel
        report.status = "exported"

    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_text(text, encoding="utf-8")
    return report


def run_sanitization(
    input_root: Path,
    export_root: Path,
    rules_path: Path,
) -> dict:
    validate_paths(input_root, export_root)
    _, files = load_rules(rules_path)
    manual_root = export_root / "needs_manual_review"
    one_off_config = load_one_off_config(rules_path.parent)
    reports: list[FileReport] = []

    for rule in files:
        reports.append(
            process_one_file(
                rule,
                input_root,
                export_root,
                manual_root,
                one_off_config=one_off_config,
            )
        )

    summary = {
        "export_dir_basename": export_root.name,
        "rules_version": RULES_VERSION,
        "files_processed": len(files),
        "exported": sum(1 for r in reports if r.status == "exported"),
        "manual_review": sum(1 for r in reports if r.status == "manual_review"),
        "local_only": sum(1 for r in reports if r.status == "local_only"),
        "skipped_mismatch": sum(1 for r in reports if r.status == "skipped_mismatch"),
        "missing": sum(1 for r in reports if r.status == "missing"),
        "file_reports": [],
    }

    for r in reports:
        blockers = blocking_findings(r.privacy_findings)
        summary["file_reports"].append(
            {
                "path": r.path,
                "status": r.status,
                "sha_ok": r.sha_ok,
                "lines_ok": r.lines_ok,
                "unchanged_data_bearing_block_line_count": r.unchanged_block_line_count,
                "blocking_privacy_finding_count": len(blockers),
                "privacy_finding_count": len(r.privacy_findings),
                "privacy_findings": [
                    {
                        "line": f.line,
                        "kind": f.kind,
                        "detail": f.detail,
                        "blocking": f.blocking,
                    }
                    for f in r.privacy_findings
                ],
                "notes": r.notes,
            }
        )

    report_path = export_root / "sanitization_report.json"
    export_root.mkdir(parents=True, exist_ok=True)
    report_path.write_text(
        json.dumps(summary, indent=2) + "\n", encoding="utf-8"
    )
    return summary


def format_stdout_summary(summary: dict) -> str:
    """Human-readable summary without echoing file contents."""
    lines = [
        "Sumi sanitization complete",
        f"  exported: {summary['exported']}",
        f"  needs_manual_review: {summary['manual_review']}",
        f"  local_only (not written): {summary.get('local_only', 0)}",
        f"  skipped (hash/line mismatch): {summary['skipped_mismatch']}",
        f"  missing: {summary['missing']}",
        f"  report: {summary.get('export_dir_basename', 'export')}/sanitization_report.json",
    ]
    for fr in summary["file_reports"]:
        if fr["privacy_finding_count"]:
            lines.append(
                f"  privacy flags: {fr['path']} ({fr['privacy_finding_count']} findings)"
            )
        if fr["status"] == "manual_review":
            lines.append(f"  manual_review: {fr['path']}")
    return "\n".join(lines)
