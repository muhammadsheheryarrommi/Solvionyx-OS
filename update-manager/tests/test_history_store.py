"""Tests for history_store.py. Pure stdlib sqlite3 -- runs anywhere."""
from __future__ import annotations

import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import history_store


class TestHistoryStore(unittest.TestCase):
    def setUp(self):
        self._tmpdir = tempfile.TemporaryDirectory()
        self.db_path = str(Path(self._tmpdir.name) / "nested" / "history.db")
        self.store = history_store.HistoryStore(self.db_path)

    def tearDown(self):
        self.store.close()
        self._tmpdir.cleanup()

    def test_creates_parent_directory(self):
        self.assertTrue(Path(self.db_path).exists())

    def test_record_and_recent_round_trip(self):
        self.store.record("vim", "2:9.0-1", "2:9.1-1", is_security=True, when=1000.0)
        self.store.record("bash", None, "5.2-1", is_security=False, when=2000.0)
        rows = self.store.recent()
        self.assertEqual(len(rows), 2)
        # most recent first
        self.assertEqual(rows[0]["package_name"], "bash")
        self.assertEqual(rows[0]["is_security"], 0)
        self.assertEqual(rows[1]["package_name"], "vim")
        self.assertEqual(rows[1]["is_security"], 1)
        self.assertEqual(rows[1]["from_version"], "2:9.0-1")

    def test_recent_respects_limit(self):
        for i in range(5):
            self.store.record(f"pkg{i}", None, "1", False, when=float(i))
        rows = self.store.recent(limit=2)
        self.assertEqual(len(rows), 2)

    def test_reopening_same_db_preserves_history(self):
        self.store.record("vim", "1", "2", False, when=1.0)
        self.store.close()
        reopened = history_store.HistoryStore(self.db_path)
        rows = reopened.recent()
        self.assertEqual(len(rows), 1)
        reopened.close()


if __name__ == "__main__":
    unittest.main(verbosity=2)
