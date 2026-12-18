#!/usr/bin/env python3
"""Unit tests for sanitize_lib (synthetic fixtures only)."""

from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from sanitize_lib import (  # noqa: E402
    apply_test_skips,
    blocking_findings,
    merge_ranges,
    privacy_self_check,
    process_one_file,
    run_sanitization,
    sanitize_line,
    transform_file_content,
    validate_paths,
    verify_file,
    FileRule,
)
from literal_analysis import line_has_data_bearing_literal  # noqa: E402


class MergeRangesTests(unittest.TestCase):
    def test_merge_overlapping(self) -> None:
        self.assertEqual(merge_ranges([[1, 5], [4, 10]]), [(1, 10)])

    def test_disjoint(self) -> None:
        self.assertEqual(merge_ranges([[1, 2], [5, 6]]), [(1, 2), (5, 6)])


class SanitizeLineTests(unittest.TestCase):
    def test_string_and_number_literals(self) -> None:
        line = 'let x = "Personal Bank 1234"; count = 2847'
        new, changed, fail = sanitize_line(line, is_markdown=False)
        self.assertFalse(fail)
        self.assertTrue(changed)
        self.assertNotIn("2847", new)
        self.assertNotIn("Personal", new)

    def test_uuid_string(self) -> None:
        line = 'let id = "a1b2c3d4-e5f6-7890-abcd-ef1234567890"'
        new, changed, fail = sanitize_line(line, is_markdown=False)
        self.assertFalse(fail)
        self.assertIn("00000000-0000-0000-0000-000000000000", new)

    def test_outside_literals_unchanged(self) -> None:
        line = "func repair() -> Bool { true }"
        new, changed, _ = sanitize_line(line, is_markdown=False)
        self.assertEqual(line, new)
        self.assertFalse(changed)


class TransformTests(unittest.TestCase):
    def test_preserves_non_block_bytes(self) -> None:
        lines = [
            "// header",
            'let secret = "acct 8877"',
            "func generic() {}",
        ]
        result = transform_file_content(
            lines, [[2, 2]], kind="swift"
        )
        self.assertEqual(result.lines[0], lines[0])
        self.assertEqual(result.lines[2], lines[2])
        self.assertNotEqual(result.lines[1], lines[1])

    def test_markdown_path_placeholder(self) -> None:
        lines = [
            "## Notes",
            "Backup lived at /Users/henry/private/sumi-data/archive.bin",
        ]
        result = transform_file_content(
            lines, [[2, 2]], kind="markdown"
        )
        self.assertIn("/Users/sample/SumiPlaceholder", result.lines[1])


class TestSkipTests(unittest.TestCase):
    def test_injects_xctskip(self) -> None:
        lines = [
            "import XCTest",
            "final class ImporterTests: XCTestCase {",
            "    func testLoadsProductionArchive() throws {",
            '        let path = "/real/archive"',
            "        XCTAssertTrue(FileManager.default.fileExists(atPath: path))",
            "    }",
            "}",
        ]
        out = apply_test_skips(lines, [[4, 5]])
        joined = "\n".join(out)
        self.assertIn("XCTSkip", joined)
        self.assertIn(SKIP_MESSAGE := "Sanitized export: production data withheld", joined)


class PrivacyCheckTests(unittest.TestCase):
    def test_non_placeholder_outside_block_is_advisory(self) -> None:
        line = 'enum X { case a = "production UI label" }'
        findings = privacy_self_check("Repair.swift", [line], [line], [[5, 10]])
        self.assertEqual(blocking_findings(findings), [])
        kinds = {f.kind for f in findings}
        self.assertIn("non_placeholder_string_literal_advisory", kinds)

    def test_predicate_shorthand_not_data_bearing(self) -> None:
        line = "if try context.fetch(FetchDescriptor<X>(predicate: #Predicate { $0.id > 0 })) > 0 {"
        self.assertFalse(line_has_data_bearing_literal(line, is_markdown=False))

    def test_flags_unchanged_data_bearing_line(self) -> None:
        original = ['let x = "secret 9988"']
        output = ['let x = "secret 9988"']
        findings = privacy_self_check(
            "Sample.swift", original, output, [[1, 1]]
        )
        kinds = {f.kind for f in findings}
        self.assertIn("unchanged_data_bearing_block_line", kinds)

    def test_ignores_epoch_api_identifier_digits(self) -> None:
        line = "let d = Date(timeIntervalSince1970: TimeInterval(record.epoch))"
        findings = privacy_self_check(
            "Sample.swift", [line], [line], [[1, 1]]
        )
        blockers = blocking_findings(findings)
        digit_blockers = [f for f in blockers if "digit" in f.kind]
        self.assertEqual(digit_blockers, [])

    def test_allows_synthetic_output(self) -> None:
        original = ['let x = "secret 9988"']
        output = ['let x = "Sample Bank"']
        findings = privacy_self_check(
            "Sample.swift", original, output, [[1, 1]]
        )
        self.assertEqual(blocking_findings(findings), [])


class SafetyTests(unittest.TestCase):
    def test_rejects_same_path(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            p = Path(d).resolve()
            with self.assertRaises(SystemExit):
                validate_paths(p, p)

    def test_rejects_export_inside_input(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            root = Path(d) / "project"
            root.mkdir()
            export = root / "out"
            export.mkdir()
            with self.assertRaises(SystemExit):
                validate_paths(root.resolve(), export.resolve())


class RoutingTests(unittest.TestCase):
    def test_structural_unchanged_exports_clean(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            td_path = Path(td)
            inp = td_path / "input"
            exp = td_path / "export"
            inp.mkdir()
            exp.mkdir()
            (inp / "Sumi").mkdir()
            (inp / "Sumi" / "Structural.swift").write_text(
                "// ok\nfunc kept() {}\n// tail\n", encoding="utf-8"
            )
            rule = FileRule(
                path="Sumi/Structural.swift",
                lines=3,
                verdict="excluded_private_production_evidence",
                private_blocks=[[2, 2]],
                kind="swift",
            )
            r = process_one_file(rule, inp, exp, exp / "needs_manual_review")
            self.assertEqual(r.status, "exported")
            self.assertTrue((exp / "Sumi" / "Structural.swift").is_file())

    def test_data_bearing_unchanged_not_in_export_tree(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            td_path = Path(td)
            inp = td_path / "input"
            exp = td_path / "export"
            inp.mkdir()
            exp.mkdir()
            (inp / "Sumi").mkdir()
            (inp / "Sumi" / "Stale.swift").write_text(
                '// ok\nlet s = "unclosed\n// tail\n', encoding="utf-8"
            )
            rule = FileRule(
                path="Sumi/Stale.swift",
                lines=3,
                verdict="excluded_private_production_evidence",
                private_blocks=[[2, 2]],
                kind="swift",
            )
            manual = exp / "needs_manual_review"
            r = process_one_file(rule, inp, exp, manual)
            self.assertEqual(r.status, "manual_review")
            self.assertFalse((exp / "Sumi" / "Stale.swift").exists())
            self.assertTrue((manual / "Sumi" / "Stale.swift").is_file())

    def test_manual_path_write_does_not_delete_existing_export_files(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            td_path = Path(td)
            inp = td_path / "input"
            exp = td_path / "export"
            inp.mkdir()
            exp.mkdir()
            (inp / "Sumi").mkdir()
            (inp / "Sumi" / "Stale.swift").write_text(
                "// ok\nfunc kept() {}\n// tail\n", encoding="utf-8"
            )
            decoy = exp / "Sumi" / "Preexisting.swift"
            decoy.parent.mkdir(parents=True)
            decoy.write_text("must survive", encoding="utf-8")
            rule = FileRule(
                path="Sumi/Stale.swift",
                lines=3,
                verdict="excluded_private_production_evidence",
                private_blocks=[[2, 2]],
                kind="swift",
            )
            process_one_file(rule, inp, exp, exp / "needs_manual_review")
            self.assertEqual(decoy.read_text(), "must survive")


class ReportTests(unittest.TestCase):
    def test_report_omits_absolute_paths(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            td_path = Path(td)
            inp = td_path / "input"
            exp = td_path / "deep" / "export-name"
            inp.mkdir(parents=True)
            exp.mkdir(parents=True)
            rules = {
                "manifest_parent_commit": "test",
                "files": [
                    {
                        "path": "Sumi/Clean.swift",
                        "lines": 2,
                        "verdict": "excluded_private_production_evidence",
                        "private_blocks": [[2, 2]],
                        "kind": "swift",
                    }
                ],
            }
            rules_path = td_path / "rules.json"
            rules_path.write_text(json.dumps(rules), encoding="utf-8")
            (inp / "Sumi").mkdir()
            (inp / "Sumi" / "Clean.swift").write_text(
                '// h\nlet s = "private 99999"', encoding="utf-8"
            )
            abs_inp = str(inp.resolve())
            abs_exp = str(exp.resolve())
            summary = run_sanitization(inp.resolve(), exp.resolve(), rules_path)
            self.assertEqual(summary["export_dir_basename"], "export-name")
            raw = (exp / "sanitization_report.json").read_text(encoding="utf-8")
            self.assertNotIn(abs_inp, raw)
            self.assertNotIn(abs_exp, raw)
            self.assertNotIn("input_root", raw)
            self.assertNotIn("export_root", raw)


class IntegrationTests(unittest.TestCase):
    def test_end_to_end_on_fixture_project(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            td_path = Path(td)
            inp = td_path / "input"
            exp = td_path / "export"
            inp.mkdir()
            exp.mkdir()

            rules = {
                "manifest_parent_commit": "test",
                "files": [
                    {
                        "path": "Sumi/FixtureRepair.swift",
                        "lines": 3,
                        "verdict": "excluded_private_production_evidence",
                        "private_blocks": [[2, 3]],
                        "kind": "swift",
                    }
                ],
            }
            rules_path = td_path / "rules.json"
            rules_path.write_text(json.dumps(rules), encoding="utf-8")

            swift = (
                '// Fixture\n'
                'let balance = "personal card 4455"\n'
                "let amount: Decimal = 12345.67"
            )
            (inp / "Sumi").mkdir()
            (inp / "Sumi" / "FixtureRepair.swift").write_text(swift, encoding="utf-8")

            # No sha in rule — line count only
            summary = run_sanitization(inp.resolve(), exp.resolve(), rules_path)
            self.assertEqual(summary["exported"], 1)
            self.assertEqual(summary["manual_review"], 0)
            self.assertFalse((exp / "needs_manual_review").exists())
            out = (exp / "Sumi" / "FixtureRepair.swift").read_text(encoding="utf-8")
            self.assertNotIn("4455", out)
            self.assertNotIn("12345", out)
            self.assertIn("0.0", out)
            report = json.loads((exp / "sanitization_report.json").read_text())
            self.assertEqual(report["files_processed"], 1)
            fr = report["file_reports"][0]
            self.assertEqual(fr["blocking_privacy_finding_count"], 0)
            self.assertEqual(fr["unchanged_data_bearing_block_line_count"], 0)


class VerifyFileTests(unittest.TestCase):
    def test_line_count(self) -> None:
        with tempfile.NamedTemporaryFile("w", suffix=".swift", delete=False) as f:
            f.write("a\nb\nc\n")
            path = Path(f.name)
        rule = FileRule(
            path="x.swift",
            lines=3,
            verdict="excluded_private_production_evidence",
            private_blocks=[[1, 1]],
        )
        sha_ok, lines_ok, _ = verify_file(rule, path)
        self.assertTrue(lines_ok)
        self.assertTrue(sha_ok)
        path.unlink()


if __name__ == "__main__":
    unittest.main()
