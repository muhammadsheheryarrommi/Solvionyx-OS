"""Persistent update history, per Milestone 5: "a simple SQLite db under
/var/lib/solvionyx/ is fine. Show what was updated, when, and from/to
versions."

/var/lib/solvionyx/ turned out to be the wrong call: it's root-owned, and
both call sites (the --user update-agent timer and Control Center) always
run as the logged-in user with no path override -- so every write failed
with PermissionError, every hour, on every real install. Nothing needed
cross-user visibility in the first place, so this follows the same per-user
pattern the rest of this codebase already uses for local state (Solvy's
socket, the keyring, cached cloud tokens): $XDG_STATE_HOME, or
~/.local/state when unset, per the XDG Base Directory spec.
"""
from __future__ import annotations

import os
import sqlite3
import time
from pathlib import Path


def _default_db_path() -> str:
    state_home = os.environ.get("XDG_STATE_HOME") or str(Path.home() / ".local" / "state")
    return str(Path(state_home) / "solvionyx" / "update-history.db")


DEFAULT_DB_PATH = _default_db_path()

_SCHEMA = """
CREATE TABLE IF NOT EXISTS update_history (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    package_name TEXT NOT NULL,
    from_version TEXT,
    to_version TEXT NOT NULL,
    is_security INTEGER NOT NULL DEFAULT 0,
    installed_at REAL NOT NULL
);
"""


class HistoryStore:
    def __init__(self, db_path: str = DEFAULT_DB_PATH):
        Path(db_path).parent.mkdir(parents=True, exist_ok=True)
        self._conn = sqlite3.connect(db_path)
        self._conn.execute(_SCHEMA)
        self._conn.commit()

    def record(self, package_name: str, from_version: str | None, to_version: str,
               is_security: bool, when: float | None = None) -> None:
        self._conn.execute(
            "INSERT INTO update_history "
            "(package_name, from_version, to_version, is_security, installed_at) "
            "VALUES (?, ?, ?, ?, ?)",
            (package_name, from_version, to_version, int(is_security), when or time.time()),
        )
        self._conn.commit()

    def recent(self, limit: int = 20) -> list[sqlite3.Row]:
        self._conn.row_factory = sqlite3.Row
        cur = self._conn.execute(
            "SELECT * FROM update_history ORDER BY installed_at DESC LIMIT ?",
            (limit,),
        )
        return cur.fetchall()

    def close(self) -> None:
        self._conn.close()
