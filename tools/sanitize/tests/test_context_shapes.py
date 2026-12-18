#!/usr/bin/env python3
"""Synthetic fixtures mirroring diagnostic failure shapes."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from content_view_gating import apply_one_off_compile_gating  # noqa: E402
from literal_analysis import line_has_data_bearing_literal  # noqa: E402
from sanitize_lib import (  # noqa: E402
    blocking_findings,
    privacy_self_check,
    sanitize_line,
    transform_file_content,
    process_one_file,
    FileRule,
)
import tempfile


class StructuralLineTests(unittest.TestCase):
    def test_declaration_without_literals_not_data_bearing(self) -> None:
        line = "struct Result { let renamedAccounts: Int; let preserved: Int }"
        self.assertFalse(line_has_data_bearing_literal(line, is_markdown=False))

    def test_structural_block_line_exports(self) -> None:
        lines = [
            "// header",
            "static func runIfNeeded(context: ModelContext) throws -> Result? {",
            "}",
        ]
        tr = transform_file_content(lines, [[2, 2]], kind="swift")
        self.assertEqual(tr.lines[1], lines[1])
        self.assertEqual(tr.unchanged_data_bearing_lines, [])


class LiteralContextTests(unittest.TestCase):
    def test_array_dictionary_literals(self) -> None:
        line = 'let rows = ["acct 8801", "other 2200"]'
        new, changed, fail = sanitize_line(line, is_markdown=False)
        self.assertFalse(fail)
        self.assertTrue(changed)
        self.assertNotIn("8801", new)

    def test_uuid_uuid_string_ctor(self) -> None:
        line = 'let id = UUID(uuidString: "a1b2c3d4-e5f6-7890-abcd-ef1234567890")!'
        new, changed, fail = sanitize_line(line, is_markdown=False)
        self.assertFalse(fail)
        self.assertIn("00000000-0000-0000-0000-000000000000", new)

    def test_decimal_string_ctor(self) -> None:
        line = 'let amount = Decimal(string: "12345.67")!'
        new, changed, fail = sanitize_line(line, is_markdown=False)
        self.assertTrue(changed)
        self.assertNotIn("12345", new)

    def test_switch_case_string_pattern(self) -> None:
        lines = ["switch tag {", 'case "personal-label-4455":', "break", "}"]
        tr = transform_file_content(lines, [[2, 2]], kind="swift")
        self.assertNotIn("4455", tr.lines[1])

    def test_comment_inside_block_sanitized(self) -> None:
        line = "// confirmed balance for production card 4455667788"
        new, changed, _ = sanitize_line(line, is_markdown=False)
        self.assertTrue(changed)
        self.assertIn("Sanitized comment", new)

    def test_string_interpolation_literal(self) -> None:
        line = 'let msg = "card \\(suffix) ends with 8899"'
        new, changed, fail = sanitize_line(line, is_markdown=False)
        self.assertFalse(fail)
        self.assertTrue(changed)
        self.assertNotIn("8899", new)

    def test_multiline_string_single_line_form(self) -> None:
        lines = ['let note = """line one\nline two 9988"""']
        tr = transform_file_content(lines, [[1, 1]], kind="swift")
        self.assertNotIn("9988", tr.lines[0])

    def test_epoch_api_line_no_blocking_privacy(self) -> None:
        line = "transaction.occurredAt = Date(timeIntervalSince1970: TimeInterval(record.occurredAtEpoch))"
        findings = privacy_self_check("Importer.swift", [line], [line], [[1, 1]])
        self.assertEqual(blocking_findings(findings), [])


class OneOffGatingTests(unittest.TestCase):
    def test_wraps_repair_callsites(self) -> None:
        lines = [
            "func run() {",
            "if let r = try AlipayReserveFundRepair.runIfNeeded(context: ctx) {",
            "    print(r)",
            "}",
            "}",
        ]
        config = {
            "compile_flag": "SUMI_PRIVATE_REPAIRS",
            "symbols": ["AlipayReserveFundRepair"],
        }
        out, n = apply_one_off_compile_gating(lines, config)
        self.assertGreater(n, 0)
        text = "\n".join(out)
        self.assertIn("#if SUMI_PRIVATE_REPAIRS", text)
        self.assertIn("#endif", text)


class CheckerRegressionTests(unittest.TestCase):
    def test_outside_private_block_ui_string_does_not_block_export(self) -> None:
        original = [
            "func noop() {}",
            'let msg = "generic UI visible outside block"',
            "// end",
        ]
        output = list(original)
        findings = privacy_self_check(
            "Repair.swift", original, output, [[1, 1]]
        )
        self.assertEqual(blocking_findings(findings), [])

    def test_placeholder_date_string_digit_allowed_in_block(self) -> None:
        original = ['let d = "2024-06-15"']
        output = ['let d = "1970-01-01"']
        findings = privacy_self_check("Sample.swift", original, output, [[1, 1]])
        self.assertEqual(blocking_findings(findings), [])


class HandoffLocalOnlyTests(unittest.TestCase):
    def test_handoff_never_written(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            td_path = Path(td)
            inp = td_path / "input"
            exp = td_path / "export"
            inp.mkdir()
            exp.mkdir()
            (inp / "HANDOFF.md").write_text("private\n", encoding="utf-8")
            rule = FileRule(
                path="HANDOFF.md",
                lines=1,
                verdict="excluded_private",
                private_blocks=[[1, 1]],
                kind="markdown",
                export_policy="always_local",
            )
            r = process_one_file(rule, inp, exp, exp / "needs_manual_review")
            self.assertEqual(r.status, "local_only")
            self.assertFalse((exp / "HANDOFF.md").exists())
            self.assertFalse((exp / "needs_manual_review" / "HANDOFF.md").exists())


if __name__ == "__main__":
    unittest.main()
