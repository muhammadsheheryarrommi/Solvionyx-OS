"""Token storage via the OS keyring (libsecret / DBus Secret Service),
never a plaintext config file -- see docs/integration-guide.md and
CLAUDE.md's Hard Rule 3.

Uses python3-secretstorage directly (the package this image actually
installs) rather than the higher-level `keyring` PyPI package, which isn't
in the list and isn't stdlib.
"""

from __future__ import annotations

import json
from typing import Any

try:
    import secretstorage
    _SECRETSTORAGE_IMPORT_ERROR: Exception | None = None
except ImportError as exc:  # pragma: no cover -- exercised via tests that
    # monkeypatch this module's secretstorage reference, not by actually
    # missing the package in the test environment.
    secretstorage = None  # type: ignore[assignment]
    _SECRETSTORAGE_IMPORT_ERROR = exc

_APPLICATION = "solviony-id"
_LABEL = "Solviony ID session"


class KeyringUnavailable(Exception):
    """The Secret Service isn't reachable (no DBus session, no keyring
    daemon running, python3-secretstorage missing). Callers should treat
    this as 'not signed in' rather than crashing -- see Session.status()'s
    secure_storage field, which reports this honestly instead of assuming
    storage always works."""


def _collection():
    if secretstorage is None:
        raise KeyringUnavailable(str(_SECRETSTORAGE_IMPORT_ERROR))
    try:
        bus = secretstorage.dbus_init()
        collection = secretstorage.get_default_collection(bus)
        if collection.is_locked():
            collection.unlock()
        return collection
    except Exception as exc:  # noqa: BLE001 -- secretstorage raises several
        # distinct exception types (ItemNotFoundException, DBus errors,
        # no session bus at all); any of them means "can't use the
        # keyring right now", which is the one thing this function needs
        # to communicate.
        raise KeyringUnavailable(str(exc)) from exc


def is_available() -> bool:
    try:
        _collection()
        return True
    except KeyringUnavailable:
        return False


def save(data: dict[str, Any]) -> None:
    collection = _collection()
    _delete_existing(collection)
    collection.create_item(
        _LABEL,
        {"application": _APPLICATION},
        json.dumps(data).encode(),
    )


def load() -> dict[str, Any] | None:
    try:
        collection = _collection()
    except KeyringUnavailable:
        return None
    items = list(collection.search_items({"application": _APPLICATION}))
    if not items:
        return None
    try:
        return json.loads(items[0].get_secret().decode())
    except (ValueError, UnicodeDecodeError):
        return None


def clear() -> None:
    try:
        collection = _collection()
    except KeyringUnavailable:
        return
    _delete_existing(collection)


def _delete_existing(collection) -> None:
    for item in list(collection.search_items({"application": _APPLICATION})):
        item.delete()
