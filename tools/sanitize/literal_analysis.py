"""Data-bearing literal detection and context-aware privacy scans."""

from __future__ import annotations

import re

BLOCKING_FINDING_KINDS = frozenset(
    {
        "unchanged_data_bearing_block_line",
        "non_placeholder_string_literal",
        "string_digit_run_ge_4",
        "numeric_literal_sensitive",
        "transform_hard_fail",
    }
)

ADVISORY_FINDING_KINDS = frozenset(
    {
        "identifier_digit_run_advisory",
        "non_placeholder_string_literal_advisory",
        "string_digit_run_advisory",
    }
)

_SAFE_API_IDENT_SUBSTRINGS = (
    "timeIntervalSince1970",
    "since1970",
    "sinceReferenceDate",
    "referenceDate",
    "ISO8601",
    "ISO8601DateFormatter",
    "RFC3339",
    "utf8",
    "utf16",
    "md5",
    "sha1",
    "sha256",
    "sha512",
    "base64",
    "hexEncoded",
    "ipv4",
    "ipv6",
    "Int32",
    "Int64",
    "UInt64",
    "UUID",
    "Predicate",
    "FetchDescriptor",
    "ModelContext",
    "Decimal",
    "DateComponents",
)

_SYNTHETIC_STRINGS = frozenset(
    {
        "Sample Bank",
        "Sample Merchant",
        "Sample Account",
        "sample-archive-id",
        "0000",
        "1970-01-01",
        "00000000-0000-0000-0000-000000000000",
        "/Users/sample/SumiPlaceholder",
        "Sample narrative placeholder",
        "Sanitized comment",
    }
)

_SWIFT_CAPTURE = re.compile(r"\$\d+")

_NUM_PATTERN = re.compile(
    r"(?<![A-Za-z0-9_$])"
    r"(?P<num>"
    r"0x[0-9a-fA-F]+"
    r"|0o[0-7]+"
    r"|0b[01]+"
    r"|\d+\.\d+"
    r"|\d+"
    r")"
    r"(?![A-Za-z0-9_])"
)

_MD_PATH = re.compile(r"(?:~|/Users|/Volumes)/\S+")
_DATE_FORMAT_TOKENS = re.compile(
    r"(yyyy|YYYY|yy|MM|M{1,4}|dd|d{1,2}|HH|H{1,2}|hh|mm|ss|SSS|ZZZZZ)"
)


def _iter_outside_strings(line: str) -> list[tuple[bool, str]]:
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
            hash_count = 0
            k = i - 2
            while k >= 0 and line[k] == "#":
                hash_count += 1
                k -= 1
            if hash_count > 0:
                end_pat = '"' + "#" * hash_count
                close = line.find(end_pat, i)
                if close == -1:
                    segments.append((True, line[i - 1 :]))
                    return segments
                buf.clear()
                segments.append((True, line[i - 1 : close + len(end_pat)]))
                i = close + len(end_pat)
                in_string = False
                continue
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


def is_placeholder_string_quoted(quoted: str) -> bool:
    t = quoted.strip('"')
    if t in _SYNTHETIC_STRINGS:
        return True
    if t.startswith("Sample ") or t.startswith("sample-"):
        return True
    if re.fullmatch(r"0+", t) and t:
        return True
    return False


def _code_without_captures_for_numeric_scan(line: str) -> str:
    return _SWIFT_CAPTURE.sub("__CAP__", line)


def line_has_data_bearing_literal(line: str, *, is_markdown: bool) -> bool:
    stripped = line.strip()
    if not stripped:
        return False
    if is_markdown:
        if _MD_PATH.search(line):
            return True
        if re.search(r"`[^`]+`", line):
            return True
        if '"' in line or re.search(r"\d{2,}", line):
            return True
        return not stripped.startswith("#")
    if re.search(r'"(?:[^"\\]|\\.)*"', line) or '"""' in line or '#"' in line:
        return True
    if "//" in line and re.search(r"//\s*\S", line):
        return True
    if "/*" in line:
        return True
    if re.search(r"'(?:\\.|[^'\\])'", line):
        return True
    scan_line = _code_without_captures_for_numeric_scan(line)
    for is_str, seg in _iter_outside_strings(scan_line):
        if not is_str:
            for m in _NUM_PATTERN.finditer(seg):
                if numeric_literal_is_sensitive(m.group("num")):
                    return True
    return False


def _identifier_digit_run_ignorable(ident: str) -> bool:
    return any(s in ident for s in _SAFE_API_IDENT_SUBSTRINGS)


def _allowed_string_digit_run(run: str, inner: str) -> bool:
    if run in {"0000", "00000000"}:
        return True
    if re.fullmatch(r"0+", run) and len(run) >= 4:
        return True
    if "1970-01-01" in inner or ZERO_UUID_FRAGMENT in inner:
        return True
    if _DATE_FORMAT_TOKENS.search(inner) and not re.search(r"\d{6,}", inner):
        return True
    return False


ZERO_UUID_FRAGMENT = "00000000-0000-0000-0000-000000000000"


def numeric_literal_is_sensitive(num: str) -> bool:
    digits = re.sub(r"\D", "", num)
    return len(digits) >= 4 or (num.startswith("0x") and len(digits) >= 3)


def _outside_string_digit_blocking(run: str, inner: str) -> bool:
    if len(run) < 6:
        return False
    if _DATE_FORMAT_TOKENS.search(inner):
        return False
    if re.search(r"(yyyy|YYYY|ISO|RFC)", inner, re.I):
        return False
    return True


def scan_line_privacy(
    path: str,
    line_no: int,
    original_line: str,
    output_line: str,
    *,
    in_private_block: bool,
) -> list[tuple[str, str, bool]]:
    out: list[tuple[str, str, bool]] = []
    is_md = path.endswith(".md")

    if (
        in_private_block
        and original_line == output_line
        and line_has_data_bearing_literal(original_line, is_markdown=is_md)
    ):
        out.append(("unchanged_data_bearing_block_line", "count=1", True))

    for is_str, seg in _iter_outside_strings(output_line):
        if is_str:
            for m in re.finditer(r'"((?:[^"\\]|\\.)*)"', seg):
                inner = m.group(1)
                if not inner:
                    continue
                if not is_placeholder_string_quoted('"' + inner + '"') and len(inner) >= 3:
                    kind = (
                        "non_placeholder_string_literal"
                        if in_private_block
                        else "non_placeholder_string_literal_advisory"
                    )
                    out.append((kind, f"literal_length={len(inner)}", in_private_block))
                for dm in re.finditer(r"\d{4,}", inner):
                    run = dm.group(0)
                    if _allowed_string_digit_run(run, inner):
                        continue
                    if in_private_block:
                        blocking = not _allowed_string_digit_run(run, inner)
                    else:
                        blocking = False
                    kind = (
                        "string_digit_run_ge_4"
                        if blocking
                        else "string_digit_run_advisory"
                    )
                    out.append((kind, f"run_length={len(run)}", blocking))
        else:
            for m in _NUM_PATTERN.finditer(seg):
                num = m.group("num")
                if numeric_literal_is_sensitive(num):
                    out.append(
                        (
                            "numeric_literal_sensitive",
                            f"digit_count={len(re.sub(r'\\D', '', num))}",
                            in_private_block,
                        )
                    )
            if not in_private_block:
                for m in re.finditer(r"[A-Za-z_][A-Za-z0-9_]*", seg):
                    ident = m.group(0)
                    if _identifier_digit_run_ignorable(ident):
                        continue
                    if re.search(r"\d{4,}", ident):
                        out.append(
                            (
                                "identifier_digit_run_advisory",
                                f"ident_length={len(ident)}",
                                False,
                            )
                        )
    return out


def finding_is_blocking(kind: str) -> bool:
    return kind in BLOCKING_FINDING_KINDS
