"""HTTP client for Solviony Labs -- the paid/free app catalogue behind the
Solvionyx App Store.

EVERY SHAPE BELOW WAS READ OFF A REAL 200 ON 2026-09-16, with a real signed-in
account. The previous version of this file said, honestly, that its field
names were "the best available guess, not a verified contract". Two of those
guesses were wrong, and one of them could not have worked at all:

    GET /api/labs/apps
        A LARAVEL PAGINATOR, not a list:
        {"current_page":1,"data":[...],"last_page":1,"next_page_url":null,...}
        Each app:
        {"id":3,"slug":"solviony-hub","title":"Solviony Hub",
         "tagline":"See What's Next.","category":"Entertainment",
         "type":"desktop_app","icon_url":null,"version":"1.0.0",
         "price_cents":0,"visibility":"public","download_count":0}
        Note `title` and `tagline` -- not `name`/`summary`.

    GET /api/labs/user/entitlements
        A BARE JSON ARRAY: []
        The old code did body.get("entitled_app_ids", ...) on it, and .get()
        on a list raises AttributeError -- entitlements could never have
        worked against the real server, only against the imagined one.

    GET /api/labs/apps/{id}/download
        {"download_url":"https://...","expires_in":null,
         "package_format":"deb","version":"1.0.0"}
        download_url was a correct guess. package_format is new and useful:
        it says whether the thing on the end of that URL is installable.

    ROUTES TAKE THE INTEGER id, NOT THE slug. /api/labs/apps/solviony-hub/
    download returns 404 "No query results for model LabsSubmission".

Purchase remains unverified: this account owns nothing and the only published
app is free, so no Stripe Checkout response has ever been seen. That one is
still marked as a guess below, and is the only thing in this file that is.

Pure stdlib (urllib), mirroring solviony_id/device_flow.py -- no
python3-requests in the package list and no reason to add it.
"""

import json
import urllib.error
import logging
import urllib.parse
import urllib.request

logger = logging.getLogger(__name__)

LABS_BASE = "https://solviony.com/api/labs"
# solviony.com's PHP-FPM cold start has been measured at 44s (CLAUDE.md).
# 20 seconds turned a slow first request into "Labs is unavailable".
TIMEOUT_SECONDS = 90


class LabsClientError(Exception):
    """Base for every error this module raises."""


class NetworkError(LabsClientError):
    pass


class NotAuthenticated(LabsClientError):
    """401 from Labs -- the Solviony ID token is missing/expired."""


def _request(method: str, url: str, token: str, body: dict | None = None):
    """Returns whatever the endpoint returns -- a dict OR a list. entitlements
    is a bare array, so annotating this `-> dict` was not merely imprecise, it
    described a contract the server does not honour."""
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
    """App ids the signed-in account owns, as strings.

    The endpoint returns a BARE ARRAY. It may be an array of ids or of app
    objects -- this account owns nothing, so only the empty case has been
    observed -- so both are handled rather than assuming.
    """
    body = _request("GET", f"{LABS_BASE}/user/entitlements", token)

    if isinstance(body, dict):          # a wrapped form, should it ever appear
        body = body.get("data", body.get("entitled_app_ids", []))
    if not isinstance(body, list):
        return set()

    ids = set()
    for item in body:
        if isinstance(item, dict):
            value = item.get("app_id", item.get("id"))
            if value is not None:
                ids.add(str(value))
        else:
            ids.add(str(item))
    return ids


def start_purchase(token: str, app_id) -> str:
    """The Stripe Checkout URL to open in a browser.

    STILL UNVERIFIED, and the only thing in this file that is: this account
    owns nothing and the only published app is free, so no real Checkout
    response has ever been seen. Both plausible field names are accepted.
    """
    body = _request("POST", f"{LABS_BASE}/apps/{app_id}/purchase", token)
    url = body.get("checkout_url") or body.get("url")
    if not url:
        raise LabsClientError(f"purchase response had no checkout URL: {body}")
    return url


def get_download(token: str, app_id) -> dict:
    """{"url": ..., "package_format": ..., "version": ...}.

    package_format matters to the caller: "deb" can be installed, anything
    else (or a URL that is plainly a website, which is what the one published
    app currently returns) has to be opened in a browser instead of handed to
    dpkg.
    """
    body = _request("GET", f"{LABS_BASE}/apps/{app_id}/download", token)
    if not isinstance(body, dict):
        raise LabsClientError(f"unexpected download response: {body!r}")
    url = body.get("download_url") or body.get("url")
    if not url:
        raise LabsClientError(f"download response had no URL: {body}")
    return {
        "url": url,
        "package_format": (body.get("package_format") or "").lower(),
        "version": body.get("version"),
        "expires_in": body.get("expires_in"),
    }


def get_download_url(token: str, app_id) -> str:
    """Backwards-compatible accessor for purchase.py."""
    return get_download(token, app_id)["url"]


def get_app(token: str | None, app_id) -> dict:
    """Full detail for one app. Verified shape (GET /api/labs/apps/3):

        category, description, developer {company_name, website},
        download_count, icon_url, id, price_cents, published_at,
        screenshot_urls[], slug, tagline, title, type, version, visibility

    The summary in the catalogue listing carries none of description,
    developer or screenshots -- those only exist here, which is why a detail
    view has to make a second request rather than reusing the list row.
    """
    body = _request("GET", f"{LABS_BASE}/apps/{app_id}", token or "")
    return body if isinstance(body, dict) else {}


def check_update(token: str | None, app_id, installed_version: str) -> dict:
    """{"has_update": bool, "latest_version": str}.

    Labs apps are not in any apt repository, so PackageKit will never report
    an update for one. This endpoint is the only way an installed Labs app
    can learn that a newer version exists.
    """
    # THE PARAMETER IS `installed_version`, NOT `version`.
    #
    # The controller reads $request->query('installed_version', '0.0.0'), so
    # sending `version` meant it always compared against 0.0.0 and always
    # answered has_update: true. Every installed Labs app would have shown a
    # permanent, un-clearable update badge -- and the endpoint returning 200
    # with a plausible-looking body is exactly why that would have shipped.
    query = urllib.parse.urlencode({"installed_version": installed_version or "0.0.0"})
    body = _request("GET", f"{LABS_BASE}/apps/{app_id}/updates?{query}", token or "")
    if not isinstance(body, dict):
        return {"has_update": False, "latest_version": None}
    return {"has_update": bool(body.get("has_update")),
            "latest_version": body.get("latest_version")}


def report_install(token: str, app_id) -> None:
    """Tell Labs an install happened, so a developer's download_count is real.

    Best-effort and deliberately swallowing: a telemetry POST must never be
    the reason an install the user already completed appears to have failed.
    """
    try:
        _request("POST", f"{LABS_BASE}/apps/{app_id}/install-event", token, body={})
    except LabsClientError as exc:
        logger.debug("install-event not recorded: %s", exc)


def list_apps(token: str | None = None, search: str | None = None,
              category: str | None = None) -> list[dict]:
    """Every published Labs app, paged.

    /api/labs/apps is a PAGINATOR. Reading it as a list yields the
    paginator's own keys as if they were apps -- the same trap the Cloud
    drive listing sets, and the reason list_folder() in solviony_cloud
    carries the same warning.
    """
    apps: list[dict] = []
    # index() honours `search` and `category` in SQL. Filtering server-side
    # matters once the catalogue is bigger than one page: a client-side filter
    # can only ever search the page it already fetched.
    params = {k: v for k, v in (("search", search), ("category", category)) if v}
    url = f"{LABS_BASE}/apps"
    if params:
        url += "?" + urllib.parse.urlencode(params)
    for _ in range(50):                 # a guard, not an expected bound
        body = _request("GET", url, token or "")
        if isinstance(body, list):      # tolerate an unpaginated form
            apps.extend(body)
            break
        if not isinstance(body, dict):
            break
        apps.extend(body.get("data") or [])
        url = body.get("next_page_url")
        if not url:
            break
    return apps
