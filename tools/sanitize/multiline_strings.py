"""Multiline Swift string handling while preserving line count."""

from __future__ import annotations

import re

PLACEHOLDER = "Sample narrative placeholder"
MULTILINE = f'"""{PLACEHOLDER}"""'


def _line_in_ranges(line_no: int, ranges: list[tuple[int, int]]) -> bool:
    return any(a <= line_no <= b for a, b in ranges)


def rewrite_multiline_strings_in_blocks(
    lines: list[str],
    merged_ranges: list[tuple[int, int]],
) -> tuple[list[str], bool]:
    """Collapse multiline string literals inside block ranges; preserve line count."""
    out = list(lines)
    changed = False
    n = len(out)

    for block_start, block_end in merged_ranges:
        i = block_start - 1
        while i < block_end and i < n:
            line_no = i + 1
            if not _line_in_ranges(line_no, [(block_start, block_end)]):
                i += 1
                continue
            line = out[i]
            if '"""' not in line:
                i += 1
                continue
            first = line.find('"""')
            if line.count('"""') >= 2:
                new_line = re.sub(
                    r'""".*?"""',
                    MULTILINE,
                    line,
                    count=1,
                    flags=re.DOTALL,
                )
                if new_line != line:
                    out[i] = new_line
                    changed = True
                i += 1
                continue
            prefix = line[:first]
            j = i + 1
            found_close = False
            while j < block_end and j < n:
                if '"""' in out[j]:
                    close_at = out[j].find('"""')
                    suffix = out[j][close_at + 3 :]
                    out[i] = prefix + MULTILINE + suffix
                    for k in range(i + 1, j + 1):
                        out[k] = ""
                    changed = True
                    found_close = True
                    i = j + 1
                    break
                j += 1
            if not found_close:
                out[i] = prefix + MULTILINE
                changed = True
                i += 1

    return out, changed


def repair_empty_brace_bodies_in_blocks(
    lines: list[str],
    merged_ranges: list[tuple[int, int]],
) -> tuple[list[str], bool]:
    """Insert synthetic return when a `{` body was reduced to only blank lines."""
    out = list(lines)
    changed = False
    n = len(out)

    for block_start, block_end in merged_ranges:
        i = block_start - 1
        while i < block_end and i < n:
            if not out[i].rstrip().endswith("{"):
                i += 1
                continue
            j = i + 1
            while j < block_end and j < n and not out[j].strip():
                j += 1
            if j < n and out[j].strip() == "}":
                indent = re.match(r"^(\s*)", out[j]).group(1)
                stub = f'{indent}return "{PLACEHOLDER}"'
                if out[i + 1].strip() != stub.strip():
                    out.insert(j, stub)
                    changed = True
                    block_end += 1
                    n += 1
                    i = j + 2
                    continue
            i += 1

    return out, changed
