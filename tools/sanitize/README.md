# Sumi local sanitization helper

Deterministic, **local-only** tool for Henry to run on a **separate copy** of the original Sumi project. It produces sanitized versions of the 25 withheld files (plus `HANDOFF_2026-10-04.md`) that can be committed to this public snapshot repo, using line ranges and hashes from `rules.json` (derived from the privacy manifest).

**Do not** point this at your only checkout of the real project. Keep originals on your Mac; never upload them to cloud agents.

## Requirements

- macOS (or any OS with **Python 3.9+**, stdlib only — no `pip install`)
- A **duplicate** project tree whose file bytes still match the manifest SHA256 / line counts

## Usage

From this repository:

```bash
cd tools/sanitize

# INPUT  = read-only copy of the full original Sumi repo root
# EXPORT = empty or dedicated output directory (not inside INPUT)

python3 sanitize.py /path/to/Sumi-copy /path/to/sanitized-export
```

Optional:

```bash
python3 sanitize.py /path/to/Sumi-copy /path/to/export --rules /path/to/rules.json
```

### Outputs

| Location | Meaning |
|----------|---------|
| `EXPORT/<relative-path>` | Sanitized file **commit-ready** (zero privacy flags and zero unchanged block lines) |
| `EXPORT/needs_manual_review/<relative-path>` | Transformed output that still needs human redaction |
| `EXPORT/sanitization_report.json` | Paths, line numbers, counts, statuses — **no original values** (keep local; do not commit) |

Exit code `3` if any input file was missing or failed SHA256 / line-count verification (skipped).

## Safety guarantees

The tool **refuses to run** when:

- Input and export paths are the same
- Export directory lies **inside** the input project (or input inside export)

It will **never**:

- Write into the input directory
- Delete files anywhere
- Print original private literals to stdout or the JSON report

## What it changes

For each file in `rules.json` with verdict `excluded_private_*`:

1. Verifies **line count** and **SHA256** (when present in rules) against the input copy; mismatches are skipped and logged.
2. Inside manifest **private blocks** (1-based inclusive line ranges), replaces:
   - String literals → synthetic placeholders (`Sample Bank`, `0000`, zero-UUID, `1970-01-01`, sample paths, etc.)
   - Numeric literals → `0` / `0.0`
   - Identifier digit runs (4+ digits) → `0000` suffix pattern
3. Leaves lines **outside** those ranges byte-identical (or sends the file to `needs_manual_review/` if that check fails).
4. For `SumiTests/*`, inserts `throw XCTSkip("Sanitized export: production data withheld")` at the start of test functions that overlap private blocks.
5. Runs a **context-aware privacy self-check**: blocking findings are non-placeholder strings, sensitive numeric literals, and **data-bearing** block lines left unchanged (structural-only lines such as calls, control flow, and declarations without literals are OK). Identifier-embedded digits (e.g. `timeIntervalSince1970`) are ignored inside blocks; outside blocks they may appear as advisory-only findings that do not block export.
6. Writes **only** files with `blocking_privacy_finding_count = 0` and `unchanged_data_bearing_block_line_count = 0` into the commit-ready export tree; all other transformed outputs go straight to `needs_manual_review/`.
7. For `Sumi/ContentView.swift`, wraps **ONE_OFF** repair references (`one_off_repairs.json`) in `#if SUMI_PRIVATE_REPAIRS` / `#endif` after a clean pass so the cloud repo builds without those repair modules; define `SUMI_PRIVATE_REPAIRS` in local/Xcode builds to keep original behaviour.
8. **`HANDOFF_2026-10-04.md`** is `local_only` — verified against rules but never written to export (keep on Mac only).
9. **Multiline `"""` strings** collapse to a single placeholder while preserving the opening assignment prefix and line count; empty `{` bodies (e.g. computed `title`) get `return "Sample narrative placeholder"`.
10. Optional **`swiftc -parse`** gate on exported Swift (skipped when `swiftc` / `xcrun swiftc` is unavailable).

Synthetic transformation may be incomplete for unusual syntax; those files land under `needs_manual_review/` — finish them by hand before copying into the repo.

## Pre-commit review checklist (Henry)

1. Confirm `sanitize.py` exited 0 (or only skipped files you intentionally changed since the manifest).
2. Open `sanitization_report.json`; resolve every `privacy_finding` and every `manual_review` path.
3. Spot-check: non-block regions diff clean against the copy (`diff` outside listed ranges).
4. Build/export is optional — this snapshot is not claimed build-ready; still scan for account suffixes / balances in diff.
5. Copy **only** sanitized files under `EXPORT/` (not `EXPORT/needs_manual_review/`) into this git repo. **Do not commit** `sanitization_report.json` or anything under `needs_manual_review/`.
6. From the repo root after copying: `git status` — confirm staged paths are only the intended sanitized sources (no report, no manual-review tree).
7. Re-run the helper after manifest or rules updates; commit updated `rules.json` from the same manifest revision.

## Rules file

`rules.json` lists **26** paths: 25 withheld sources + `HANDOFF_2026-10-04.md`. Each entry includes `private_blocks`, expected `lines`, and `sha256` where the manifest recorded it. `HANDOFF_2026-10-04.md` has line count only (no hash in manifest); verify that file manually.

Regenerate rules when the manifest changes (same schema as the uploaded `sanitization-manifest.json`).

## Running helper tests

```bash
cd tools/sanitize
python3 -m unittest discover -s tests -v
```

Fixtures under `tests/` are synthetic only.

## Files in this directory

| File | Role |
|------|------|
| `sanitize.py` | CLI entry point |
| `sanitize_lib.py` | Transform, verification, self-check |
| `rules.json` | Per-file blocks and hashes |
| `one_off_repairs.json` | ONE_OFF repair symbols and ContentView call-site lines (from diagnostics) |
| `literal_analysis.py` | Data-bearing detection and blocking vs advisory privacy scan |
| `tests/` | Unit tests |
