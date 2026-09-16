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

# gnome-keyring always exposes a collection at this path. IT IS NOT A KEYRING.
# It is an in-memory scratch collection that exists for the lifetime of the
# daemon and is never written to disk -- see the Secret Service spec's
# "session collection". Anything stored there is gone at logout.
_SESSION_PATH = "/org/freedesktop/secrets/collection/session"

# The real, on-disk keyring PAM unlocks at login, and the alias that normally
# points at it. Tried by path because get_all_collections() is not reliable on
# a machine whose login keyring failed to register (see describe()).
_LOGIN_PATH = "/org/freedesktop/secrets/collection/login"
_DEFAULT_ALIAS_PATH = "/org/freedesktop/secrets/aliases/default"


class KeyringUnavailable(Exception):
    """The Secret Service isn't reachable, or has nowhere durable to write
    (no DBus session, no keyring daemon, python3-secretstorage missing, or
    only the in-memory session collection exists). Callers should treat this
    as 'not signed in' rather than crashing -- see Session.status()'s
    secure_storage field, which reports this honestly instead of assuming
    storage always works."""


def _is_ephemeral(collection) -> bool:
    """True for the in-memory session collection.

    THE WHOLE POINT OF THIS MODULE'S 2026-09-15 REVISION.

    On a machine whose login keyring cannot be unlocked, the session
    collection is the ONLY thing the Secret Service offers, and it is
    unlocked, writable, and silently discarded at logout. Both
    get_any_collection() and a hand-rolled "first collection that works"
    loop land on it happily. So a save() would report success, the user
    would see "Signed in", and the token would evaporate -- which is
    exactly what happened: the server issued three access tokens over three
    separate sign-ins and Solvy still reported configured=False every time.
    """
    return getattr(collection, "collection_path", None) == _SESSION_PATH


def _open(bus, path):
    """A collection by object path, or None if it isn't there / isn't usable.

    Every failure is None rather than an exception because this is called
    speculatively against paths that legitimately may not exist.
    """
    try:
        collection = secretstorage.collection.Collection(bus, path)
        collection.is_locked()  # forces a real property read, so a
        # registered-but-broken collection fails here rather than later
        return collection
    except Exception:  # noqa: BLE001 -- ItemNotFoundException, DBus errors,
        # and "the daemon knows the path but cannot read it" all mean the
        # same thing to this function: not usable, try the next one.
        return None


def _durable_collections(bus):
    """Every collection that survives logout, best candidate first.

    Deliberately NOT get_all_collections(): on the install where this was
    diagnosed that call raised ItemNotFoundException outright, because it
    reads the service's Collections property and then opens each one, and
    the stale `login` entry in that list could not be opened. Probing known
    paths individually degrades to "that one is missing" instead of losing
    every collection to one bad entry.
    """
    seen = set()
    candidates = [_DEFAULT_ALIAS_PATH, _LOGIN_PATH]
    try:
        candidates.extend(c.collection_path for c in secretstorage.get_all_collections(bus))
    except Exception:  # noqa: BLE001 -- see docstring; the two known paths
        # above are still worth trying when enumeration itself fails.
        pass

    for path in candidates:
        if path in seen or path == _SESSION_PATH:
            continue
        seen.add(path)
        collection = _open(bus, path)
        if collection is not None:
            yield collection


def _collection(create: bool = False):
    """The Secret Service collection holding the Solviony ID session.

    NEVER PROMPTS UNLESS create=True, AND THAT MATTERS A GREAT DEAL.

    secretstorage.get_default_collection() creates the default collection
    when it does not exist, and creating one raises a D-Bus PROMPT. A prompt
    is answered by a person clicking a dialog. In a background service there
    is no person and no dialog, so the call blocks forever -- verified with a
    faulthandler stack dump on a real install:

        do_POST -> refresh_providers -> Session.token()
          -> keyring_store._collection -> get_default_collection
          -> create_collection -> exec_prompt -> select()   [forever]

    Solvy's service is single-threaded, so that one prompt wedged every
    request the service would ever receive, and the Solvy window sat on
    "Service not running" and "Thinking..." indefinitely.

    So: READ paths pass create=False and never prompt -- not to create, and
    not to unlock either (collection.unlock() is a prompt too). Only save(),
    which runs from an interactive sign-in where a prompt CAN be answered,
    asks for creation. complete_login() is reached only from qt_widgets.py
    and gtk_widgets.py, both GUIs; keep it that way.

    WRITES MUST BE DURABLE. create=True refuses the in-memory session
    collection outright rather than writing a token that disappears at
    logout -- see _is_ephemeral().
    """
    if secretstorage is None:
        raise KeyringUnavailable(str(_SECRETSTORAGE_IMPORT_ERROR))
    try:
        bus = secretstorage.dbus_init()

        # TWO PASSES, AND THE ORDER MATTERS.
        #
        # Pass one takes any durable collection that is ALREADY unlocked.
        # Pass two is allowed to unlock one, and unlocking is a PROMPT.
        #
        # Interleaving them means a locked collection earlier in the list
        # prompts even though a perfectly good unlocked one sits behind it.
        # That is not hypothetical: a machine here had a stale, locked
        # "Default keyring" occupying the default alias with the real login
        # keyring unlocked right after it, so every sign-in would have raised
        # an unlock dialog for a keyring nobody needed and nobody had the
        # password for.
        durable = list(_durable_collections(bus))

        for collection in durable:
            if not collection.is_locked():
                return collection

        if create:
            for collection in durable:
                collection.unlock()
                if not collection.is_locked():
                    return collection

        if create:
            # Nothing durable exists yet. Creating one prompts, which is
            # fine here and only here.
            collection = secretstorage.get_default_collection(bus)
            if _is_ephemeral(collection):
                raise KeyringUnavailable(
                    "this machine has no keyring that survives logout -- "
                    "the login keyring did not unlock. Run: solviony-id doctor"
                )
            if collection.is_locked():
                collection.unlock()
            return collection

        # Read path, last resort: a token written into the session
        # collection by an older build is still worth finding.
        collection = _open(bus, _SESSION_PATH)
        if collection is not None and not collection.is_locked():
            return collection
        raise KeyringUnavailable("no unlocked keyring is available")
    except KeyringUnavailable:
        raise
    except Exception as exc:  # noqa: BLE001 -- secretstorage raises several
        # distinct exception types (ItemNotFoundException, DBus errors,
        # no session bus at all); any of them means "can't use the
        # keyring right now", which is the one thing this function needs
        # to communicate.
        raise KeyringUnavailable(str(exc)) from exc


def is_available() -> bool:
    """Can we READ stored credentials right now."""
    try:
        _collection()
        return True
    except KeyringUnavailable:
        return False


def can_store() -> bool:
    """Is there somewhere DURABLE to write, without prompting.

    Distinct from is_available() on purpose: the session collection reads
    and writes perfectly and still loses the token at logout.
    """
    if secretstorage is None:
        return False
    try:
        bus = secretstorage.dbus_init()
    except Exception:  # noqa: BLE001
        return False
    return any(not c.is_locked() for c in _durable_collections(bus))


def save(data: dict[str, Any]) -> None:
    """Store the session, or raise. Never silently loses it.

    create=True here and nowhere else: save() is only ever reached from an
    interactive sign-in, where a keyring prompt can actually be answered.
    """
    collection = _collection(create=True)
    if _is_ephemeral(collection):
        raise KeyringUnavailable(
            "refusing to store the session in the in-memory keyring -- "
            "it would be lost at logout. Run: solviony-id doctor"
        )
    _delete_existing(collection)
    collection.create_item(
        _LABEL,
        {"application": _APPLICATION},
        json.dumps(data).encode(),
    )
    # Read back through the ordinary lookup path rather than trusting
    # create_item's return. A write that cannot be found again by the code
    # that has to find it is a failed write, whatever the daemon reported.
    if load() is None:
        raise KeyringUnavailable(
            "the keyring accepted the session but did not store it"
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
    """Remove the stored session from every collection that has one.

    Not just the first: an older build may have left a copy in the session
    collection, and "sign out" that leaves a token behind is a real problem,
    not a cosmetic one.
    """
    # Primary: whatever the read path is actually using. Kept separate from
    # the sweep below so that the collection the rest of this module talks to
    # is always the one definitely cleared.
    try:
        _delete_existing(_collection())
    except KeyringUnavailable:
        pass
    except Exception:  # noqa: BLE001
        pass

    if secretstorage is None:
        return
    try:
        bus = secretstorage.dbus_init()
    except Exception:  # noqa: BLE001
        return
    for collection in list(_durable_collections(bus)) + [_open(bus, _SESSION_PATH)]:
        if collection is None:
            continue
        try:
            if collection.is_locked():
                continue
            _delete_existing(collection)
        except Exception:  # noqa: BLE001 -- one unreadable collection must
            # not stop the others from being cleared.
            continue


def describe() -> dict[str, Any]:
    """What the Secret Service actually looks like, for `solviony-id doctor`.

    This exists because diagnosing the real failure took an hour of SSH and
    a hand-written secretstorage probe. It should take one command.
    """
    report: dict[str, Any] = {
        "secretstorage": secretstorage is not None,
        "bus": False,
        "collections": [],
        "durable_unlocked": False,
        "readable": False,
        "has_session": False,
        "error": None,
    }
    if secretstorage is None:
        report["error"] = str(_SECRETSTORAGE_IMPORT_ERROR)
        return report
    try:
        bus = secretstorage.dbus_init()
    except Exception as exc:  # noqa: BLE001
        report["error"] = str(exc)
        return report
    report["bus"] = True

    for path in (_DEFAULT_ALIAS_PATH, _LOGIN_PATH, _SESSION_PATH):
        collection = _open(bus, path)
        entry = {"path": path, "present": collection is not None}
        if collection is not None:
            try:
                entry["label"] = collection.get_label()
                entry["locked"] = collection.is_locked()
                entry["ephemeral"] = _is_ephemeral(collection)
            except Exception as exc:  # noqa: BLE001
                entry["error"] = str(exc)
        report["collections"].append(entry)

    report["durable_unlocked"] = can_store()
    report["readable"] = is_available()
    report["has_session"] = load() is not None
    return report


def _delete_existing(collection) -> None:
    for item in list(collection.search_items({"application": _APPLICATION})):
        item.delete()
