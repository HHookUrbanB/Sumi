#!/usr/bin/env python3
"""Multiline string transforms and optional swiftc parse gate."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from multiline_strings import (  # noqa: E402
    repair_empty_brace_bodies_in_blocks,
    rewrite_multiline_strings_in_blocks,
)
from sanitize_lib import transform_file_content, blocking_findings, privacy_self_check  # noqa: E402
from swift_parse_gate import check_swift_parse, swiftc_parse_available  # noqa: E402


class MultilineAppleFixtureTests(unittest.TestCase):
    def test_collapse_multiline_preserving_prefix(self) -> None:
        lines = [
            "enum Repair {",
            '    static let enrichedNote = """',
            "personal line one",
            'personal line two"""',
            "}",
        ]
        out, ch = rewrite_multiline_strings_in_blocks(lines, [(2, 4)])
        self.assertTrue(ch)
        self.assertIn("static let enrichedNote", out[1])
        self.assertIn('"""Sample narrative placeholder"""', out[1])
        self.assertEqual(len(out), len(lines))

    def test_apple_order_repair_shape_parses_when_swiftc_present(self) -> None:
        lines = [
            "enum AppleOrderDetailRepair {",
            '    static let enrichedNote = """',
            "第一行 12345",
            "第二行 67890",
            '"""',
            "    static let batchName = \"prod\"",
            "}",
        ]
        tr = transform_file_content(lines, [[2, 5]], kind="swift")
        source = "\n".join(tr.lines)
        if swiftc_parse_available():
            ok, detail = check_swift_parse(source, filename="AppleOrderDetailRepair.swift")
            self.assertTrue(ok, detail)
        self.assertIn("static let enrichedNote", tr.lines[1])


class CreditBillingTitleFixtureTests(unittest.TestCase):
    def test_empty_title_body_gets_synthetic_return(self) -> None:
        lines = [
            "struct X {",
            "    var title: String {",
            "",
            "",
            "    }",
            "}",
        ]
        merged = [(2, 5)]
        out, _ = rewrite_multiline_strings_in_blocks(lines, merged)
        out2, ch = repair_empty_brace_bodies_in_blocks(out, merged)
        self.assertTrue(ch)
        joined = "\n".join(out2)
        self.assertIn('return "Sample narrative placeholder"', joined)


class DigitResidualTests(unittest.TestCase):
    def test_fingerprint_string_becomes_0000_in_block(self) -> None:
        line = 'if link.target == "hfinger12345678" {'
        tr = transform_file_content([line], [[1, 1]], kind="swift")
        self.assertNotIn("12345678", tr.lines[0])
        findings = privacy_self_check(
            "Importer.swift", [line], tr.lines, [[1, 1]]
        )
        self.assertEqual(blocking_findings(findings), [])


class OutsideBlockDigitAdvisoryTests(unittest.TestCase):
    def test_contentview_card_label_outside_block_non_blocking(self) -> None:
        line = 'return "港铁充值 123456789"'
        findings = privacy_self_check(
            "ContentView.swift",
            [line],
            [line],
            [[5000, 6000]],
        )
        self.assertEqual(blocking_findings(findings), [])


if __name__ == "__main__":
    unittest.main()
