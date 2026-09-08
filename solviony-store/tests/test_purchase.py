#!/usr/bin/env python3
"""Tests for purchase.py's URI parsing. Requires PyQt5 to even import the
module under test (it builds a QApplication at call time, not import time,
but still imports PyQt5.QtWidgets at module level) -- run in the Lima
build VM, same constraint as Control Center's and solviony_id's PyQt5-
dependent tests.
"""
from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import purchase


class TestParseAppId(unittest.TestCase):
    def test_bare_app_id_passed_through(self):
        self.assertEqual(purchase._parse_app_id(["42"]), "42")

    def test_uri_form_extracts_app_id(self):
        self.assertEqual(
            purchase._parse_app_id(["solviony-store://purchase/42"]), "42"
        )

    def test_uri_form_with_slug(self):
        self.assertEqual(
            purchase._parse_app_id(["solviony-store://purchase/solviony-hub"]),
            "solviony-hub",
        )

    def test_wrong_action_returns_none(self):
        self.assertIsNone(purchase._parse_app_id(["solviony-store://refund/42"]))

    def test_empty_argv_returns_none(self):
        self.assertIsNone(purchase._parse_app_id([]))

    def test_malformed_uri_returns_none(self):
        self.assertIsNone(purchase._parse_app_id(["solviony-store://purchase/"]))


if __name__ == "__main__":
    unittest.main(verbosity=2)
