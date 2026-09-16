"""Solviony Cloud account facts for the Control Center.

There was nowhere in the OS to see what your Solviony Cloud account actually
holds -- how much storage is used, what plan it is on, which devices sync to
it, when it last synced. The Online Accounts row said "connected" and stopped
there, which answers the least interesting question about an account.

Everything here comes from GET /api/user on cloud.solviony.com, which carries
storage_quota_bytes, storage_used_bytes, subscription_tier,
subscription_expires_at, sync_devices and last_sync_at. Read off a real
response, not assumed.

NETWORK. Every function here makes an HTTP request, so all of it belongs on a
worker thread -- the Control Center already shells out to `solviony-id status
--json` for exactly this reason.
"""

from __future__ import annotations

import json
import urllib.error
import urllib.request

CLOUD_USER_URL = "https://cloud.solviony.com/api/user"
TIMEOUT_SECONDS = 60


def human_bytes(value) -> str:
    try:
        size = float(value)
    except (TypeError, ValueError):
        return "—"
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if size < 1024 or unit == "TB":
            return f"{size:.0f} {unit}" if unit == "B" else f"{size:.1f} {unit}"
        size /= 1024
    return f"{value} B"


def _cloud_token() -> str | None:
    """The CLOUD token. Not Session().token(), which cloud.solviony.com
    rejects with 401 -- the mistake that made Solvy report the cloud
    unreachable on every message."""
    import sys
    if "/usr/lib/solvionyx" not in sys.path:
        sys.path.append("/usr/lib/solvionyx")
    try:
        from solviony_id.session import Session
        # ensure_, not the plain accessor: this already runs on a worker
        # thread, and a signed-in account with no Cloud token should repair
        # itself rather than tell the user to sign in again.
        return Session().ensure_cloud_token()
    except Exception:  # noqa: BLE001 -- not signed in, locked keyring
        return None


def account() -> dict:
    """{"ok": bool, "error": str|None, ...account facts...}. Never raises."""
    token = _cloud_token()
    if not token:
        return {"ok": False, "error": "not_signed_in"}

    req = urllib.request.Request(CLOUD_USER_URL)
    req.add_header("Authorization", f"Bearer {token}")
    req.add_header("Accept", "application/json")
    req.add_header("User-Agent", "Solvionyx-OS")
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT_SECONDS) as resp:
            user = json.loads(resp.read().decode())
    except urllib.error.HTTPError as exc:
        if exc.code in (401, 403):
            return {"ok": False, "error": "not_signed_in"}
        return {"ok": False, "error": f"HTTP {exc.code}"}
    except Exception as exc:  # noqa: BLE001 -- offline is an ordinary state
        return {"ok": False, "error": str(exc)}

    used = user.get("storage_used_bytes") or 0
    quota = user.get("storage_quota_bytes") or 0
    devices = user.get("sync_devices")
    if isinstance(devices, list):
        devices = len(devices)

    return {
        "ok": True,
        "error": None,
        "name": user.get("name") or "",
        "email": user.get("email") or "",
        "used_bytes": used,
        "quota_bytes": quota,
        "used_human": human_bytes(used),
        "quota_human": human_bytes(quota) if quota else "—",
        "fraction": (used / quota) if quota else 0.0,
        "tier": user.get("subscription_tier") or "Free",
        "expires": user.get("subscription_expires_at") or "",
        "devices": devices if isinstance(devices, int) else None,
        "last_sync": user.get("last_sync_at") or "",
    }
