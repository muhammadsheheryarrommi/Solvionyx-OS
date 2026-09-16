"""Solviony Labs inside the Solvionyx App Store.

Labs is a separate catalogue from the Debian archive: a Solviony-run store of
first- and third-party applications, some free and some paid, keyed to the
signed-in Solviony ID. It has always existed as an API and a website; this is
what puts it in front of a user who never leaves the App Store.

It does NOT go through PackageKit's catalogue, because Labs apps are not in
any apt repository. They arrive as a signed URL from
/api/labs/apps/{id}/download and are installed, if they are installable at
all, with `pkcon install-local` -- PackageKit still does the privileged part,
so the store never runs as root and polkit still asks.

WHAT COMES BACK IS NOT ALWAYS A PACKAGE. The one currently published app
reports package_format "deb" and a download_url of https://solvionyhub.com --
a website. So the format field is a hint, not a promise, and this module
checks what it actually received before handing anything to a package
manager. Opening a web page in a browser is a fine outcome; feeding one to
dpkg is not.
"""

from __future__ import annotations

import logging
import os
import subprocess
import tempfile
import urllib.parse
import urllib.request

import labs_client

logger = logging.getLogger(__name__)

# Enough to be sure, not enough to be slow: a .deb begins "!<arch>\ndebian".
_DEB_MAGIC = b"!<arch>\ndebian"
_DOWNLOAD_TIMEOUT = 120


def _token() -> str | None:
    """The SOLVIONY ID token. Labs is on solviony.com, so this is the OAuth
    token -- NOT the Cloud Sanctum token, which belongs to cloud.solviony.com
    and is rejected here. The two were confused once already and cost a day."""
    import sys
    try:
        from solviony_id.session import Session
    except ImportError:
        if "/usr/lib/solvionyx" not in sys.path:
            sys.path.append("/usr/lib/solvionyx")
        try:
            from solviony_id.session import Session
        except ImportError:
            return None
    try:
        return Session().token()
    except Exception:  # noqa: BLE001 -- locked keyring, no session bus
        return None


def price_label(app: dict) -> str:
    cents = app.get("price_cents") or 0
    return "Free" if not cents else f"${cents / 100:.2f}"


def to_card(app: dict, owned: bool) -> dict:
    """Map a Labs app onto the dict the store's AppCard already understands.

    Labs uses `title` and `tagline`; the store's cards expect `name` and
    `summary`. Translating here keeps one card widget for both catalogues
    instead of a second, nearly identical one.
    """
    cents = app.get("price_cents") or 0
    return {
        "package": f"labs:{app.get('id')}",
        "name": app.get("title") or app.get("slug") or "Untitled",
        "summary": app.get("tagline") or app.get("category") or "",
        "icon": icon_path(app.get("id"), app.get("icon_url")) or "",
        "installed": False,
        "available": True,
        "labs": True,
        "labs_id": app.get("id"),
        "labs_paid": bool(cents),
        "labs_owned": owned or not cents,
        "labs_price": price_label(app),
        "labs_version": app.get("version"),
    }


def load_catalog() -> dict:
    """{"apps": [...card dicts...], "signed_in": bool, "error": str|None}.

    Runs on a worker thread -- every call here is network.
    """
    token = _token()
    try:
        apps = labs_client.list_apps(token)
    except labs_client.LabsClientError as exc:
        return {"apps": [], "signed_in": bool(token), "error": str(exc)}

    owned: set[str] = set()
    if token:
        try:
            owned = labs_client.get_entitlements(token)
        except labs_client.LabsClientError as exc:
            # Not fatal: the catalogue is still worth showing, paid apps just
            # appear unowned. Failing the whole page over this would hide the
            # free apps too.
            logger.warning("entitlements unavailable: %s", exc)

    return {
        "apps": [to_card(a, str(a.get("id")) in owned) for a in apps],
        "signed_in": bool(token),
        "error": None,
    }


# Remote icons are cached on disk. A developer's icon is fetched once and
# then read locally: re-downloading it every time the Labs page is opened
# would make the catalogue feel slower the more apps it contains.
ICON_CACHE = os.path.join(
    os.environ.get("XDG_CACHE_HOME") or os.path.expanduser("~/.cache"),
    "solvionyx-store", "labs-icons")

_ICON_TIMEOUT = 20
_MAX_ICON_BYTES = 2 * 1024 * 1024


def icon_path(app_id, url: str | None) -> str | None:
    """A local path for an app's icon, downloading it once if needed.

    Returns None for anything it will not touch: no URL, a non-http scheme,
    something too large, or a download that failed. The store falls back to a
    generic icon, which is a better outcome than a broken image or a stall.

    NETWORK. Worker thread only.
    """
    if not url:
        return None
    parsed = urllib.parse.urlparse(url)
    if parsed.scheme not in ("http", "https"):
        return None

    suffix = os.path.splitext(parsed.path)[1].lower()
    if suffix not in (".png", ".jpg", ".jpeg", ".svg", ".webp"):
        suffix = ".png"
    target = os.path.join(ICON_CACHE, f"{app_id}{suffix}")
    if os.path.exists(target) and os.path.getsize(target) > 0:
        return target

    try:
        os.makedirs(ICON_CACHE, exist_ok=True)
        req = urllib.request.Request(url, headers={"User-Agent": "Solvionyx-OS Store"})
        with urllib.request.urlopen(req, timeout=_ICON_TIMEOUT) as src:
            data = src.read(_MAX_ICON_BYTES + 1)
        if not data or len(data) > _MAX_ICON_BYTES:
            return None
        with open(target, "wb") as fh:
            fh.write(data)
        return target
    except Exception as exc:  # noqa: BLE001 -- an icon is decoration; never
        # let fetching one break the page it decorates.
        logger.debug("icon fetch failed for %s: %s", app_id, exc)
        return None


def load_detail(app_id) -> dict:
    """Full detail for the app page. NETWORK. Worker thread only."""
    token = _token()
    try:
        app = labs_client.get_app(token, app_id)
    except labs_client.LabsClientError as exc:
        return {"error": str(exc)}
    if not app:
        return {"error": "That app is no longer published."}

    developer = app.get("developer") or {}
    return {
        "error": None,
        "id": app.get("id"),
        "title": app.get("title") or app.get("slug") or "Untitled",
        "tagline": app.get("tagline") or "",
        "description": app.get("description") or "",
        "category": app.get("category") or "",
        "version": app.get("version") or "",
        "price": price_label(app),
        "developer": developer.get("company_name") or "",
        "developer_site": developer.get("website") or "",
        "downloads": app.get("download_count") or 0,
        "published_at": app.get("published_at") or "",
        "screenshots": list(app.get("screenshot_urls") or []),
        "icon": icon_path(app.get("id"), app.get("icon_url")),
    }


def _looks_like_deb(path: str) -> bool:
    try:
        with open(path, "rb") as fh:
            return fh.read(len(_DEB_MAGIC)) == _DEB_MAGIC
    except OSError:
        return False


def acquire(card: dict) -> dict:
    """Get an app. Returns {"outcome": ..., "message": ..., "url": ...}.

    outcome is one of:
      "installed"  a real .deb was downloaded and handed to PackageKit
      "opened"     what came back was a web page, so it was opened instead
      "purchase"   the app is paid and unowned; url is the Checkout page
      "signin"     no Solviony ID token
      "error"      message says why
    """
    token = _token()
    if not token:
        return {"outcome": "signin",
                "message": "Sign in with Solviony ID to get apps from Solviony Labs."}

    app_id = card.get("labs_id")

    if card.get("labs_paid") and not card.get("labs_owned"):
        try:
            url = labs_client.start_purchase(token, app_id)
        except labs_client.LabsClientError as exc:
            return {"outcome": "error", "message": f"Could not start checkout: {exc}"}
        return {"outcome": "purchase", "url": url,
                "message": "Opening Solviony checkout in your browser."}

    try:
        info = labs_client.get_download(token, app_id)
    except labs_client.LabsClientError as exc:
        return {"outcome": "error", "message": f"Could not get a download link: {exc}"}

    url = info["url"]
    parsed = urllib.parse.urlparse(url)
    if parsed.scheme not in ("http", "https"):
        return {"outcome": "error",
                "message": f"Solviony Labs returned an unusable link ({parsed.scheme}://…)."}

    # A URL with no filename is a page, not a package -- skip the download and
    # the disappointment.
    if info["package_format"] != "deb" or not os.path.basename(parsed.path):
        return {"outcome": "opened", "url": url,
                "message": f"{card['name']} opens on the web."}

    try:
        fd, target = tempfile.mkstemp(prefix="solviony-labs-", suffix=".deb")
        os.close(fd)
        req = urllib.request.Request(url, headers={
            "Authorization": f"Bearer {token}",
            "User-Agent": "Solvionyx-OS Store",
        })
        with urllib.request.urlopen(req, timeout=_DOWNLOAD_TIMEOUT) as src, \
                open(target, "wb") as dst:
            while True:
                chunk = src.read(256 * 1024)
                if not chunk:
                    break
                dst.write(chunk)
    except Exception as exc:  # noqa: BLE001 -- any transport failure
        return {"outcome": "error", "message": f"Download failed: {exc}"}

    # The format field said "deb". Check the bytes before trusting it.
    if not _looks_like_deb(target):
        os.unlink(target)
        return {"outcome": "opened", "url": url,
                "message": f"{card['name']} is not a package download; opening it instead."}

    try:
        # pkcon, not dpkg: PackageKit performs the privileged step behind
        # polkit, so the store stays unprivileged and the user is asked.
        result = subprocess.run(
            ["pkcon", "-y", "install-local", target],
            capture_output=True, text=True, timeout=600)
    except FileNotFoundError:
        os.unlink(target)
        return {"outcome": "error", "message": "PackageKit (pkcon) is not installed."}
    except subprocess.TimeoutExpired:
        os.unlink(target)
        return {"outcome": "error", "message": "The installation took too long."}
    finally:
        if os.path.exists(target):
            try:
                os.unlink(target)
            except OSError:
                pass

    if result.returncode != 0:
        detail = (result.stderr or result.stdout or "").strip().splitlines()
        return {"outcome": "error",
                "message": f"Install failed: {detail[-1] if detail else 'unknown error'}"}

    labs_client.report_install(token, app_id)
    return {"outcome": "installed", "message": f"{card['name']} is installed."}
