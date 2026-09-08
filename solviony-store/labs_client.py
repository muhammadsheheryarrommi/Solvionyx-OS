"""HTTP client for the Solviony Labs paid-app entitlement/purchase/download
endpoints (Milestone 4, Task 3). Pure stdlib (urllib), mirroring
solviony_id/device_flow.py's style exactly -- same reasoning: no
python3-requests in the package list, no need to add it for a handful of
GET/POST calls.

Endpoint existence and shapes were confirmed live against production
solviony.com with curl before any of this was written (see CLAUDE.md's
Milestone 4 section): GET /api/labs/apps (200, public), GET
/api/labs/user/entitlements (401 unauthenticated -- route exists),
POST /api/labs/apps/{id}/purchase (401 once sent with a real
User-Agent/Accept header -- route exists), GET /api/labs/apps/{id}/download
(401 -- route exists). What was NOT verified live -- there is no test
Solviony ID account with real entitlements available in this environment --
is the exact JSON *shape* of a 200 response from any of the three
authenticated endpoints. Response field names below
(entitled_app_ids / checkout_url / download_url) are inferred from the
brief's own description ("open the returned Stripe Checkout session",
"a signed, time-limited URL") and Stripe's own standard Checkout Session
response shape, not confirmed against a real payload. Treat them as the
best available guess, not a verified contract, and recheck against a real
authenticated response before relying on this in anger.
"""
from __future__ import annotations

import json
import urllib.error
import urllib.request

LABS_BASE = "https://solviony.com/api/labs"
TIMEOUT_SECONDS = 20


class LabsClientError(Exception):
    """Base for every error this module raises."""


class NetworkError(LabsClientError):
    pass


class NotAuthenticated(LabsClientError):
    """401 from Labs -- the Solviony ID token is missing/expired."""


def _request(method: str, url: str, token: str, body: dict | None = None) -> dict:
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Accept", "application/json")
    req.add_header("Authorization", f"Bearer {token}")
    req.add_header("User-Agent", "Solvionyx-OS Store")
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT_SECONDS) as resp:
            raw = resp.read()
            return json.loads(raw.decode()) if raw else {}
    except urllib.error.HTTPError as exc:
        if exc.code == 401:
            raise NotAuthenticated() from exc
        try:
            body_json = json.loads(exc.read().decode())
        except (ValueError, UnicodeDecodeError):
            body_json = {}
        raise LabsClientError(f"HTTP {exc.code}: {body_json.get('message', body_json)}") from exc
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        raise NetworkError(str(exc)) from exc


def get_entitlements(token: str) -> set[str]:
    """Returns the set of app ids/slugs the signed-in account is entitled
    to. Field name (entitled_app_ids) is a best guess -- see module
    docstring."""
    body = _request("GET", f"{LABS_BASE}/user/entitlements", token)
    ids = body.get("entitled_app_ids", body.get("data", []))
    return {str(i) for i in ids}


def start_purchase(token: str, app_id: str) -> str:
    """Returns the Stripe Checkout URL to open in a browser."""
    body = _request("POST", f"{LABS_BASE}/apps/{app_id}/purchase", token)
    url = body.get("checkout_url") or body.get("url")
    if not url:
        raise LabsClientError(f"purchase response had no checkout URL: {body}")
    return url


def get_download_url(token: str, app_id: str) -> str:
    body = _request("GET", f"{LABS_BASE}/apps/{app_id}/download", token)
    url = body.get("download_url") or body.get("url")
    if not url:
        raise LabsClientError(f"download response had no URL: {body}")
    return url
