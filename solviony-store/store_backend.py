#!/usr/bin/env python3
"""Catalogue and package operations for the Solvionyx App Store.

WHY THIS IS A SEPARATE PROCESS FROM THE UI
------------------------------------------
Every PackageKit call here is reachable as a subcommand, and the GTK app
shells out to it rather than importing it. That is not tidiness -- it is a
bug that already cost this project a day.

PackageKitGlib dispatches its async completions onto whatever GLib main
context was current when its D-Bus connection was established. Driven from a
worker thread inside an existing GUI process, that context is not the one
waiting, and the call never returns -- Control Center hung forever, every
time, until the same operation was moved into its own process (CLAUDE.md,
Milestone 5). A fresh process gets a fresh default context and the problem
does not arise.

WHERE THE CATALOGUE COMES FROM
------------------------------
Two sources, because neither alone is enough:

  * AppStream (`appstreamcli`, already in the image) has the rich metadata --
    real names, summaries, icons, categories. It is the same data GNOME
    Software shows.
  * A CURATED list, below. Debian's AppStream catalogue on a fresh install is
    sparse and its search ranks badly -- searching "firefox" returns GSConnect
    and uGet before anything relevant, verified on this image. A store whose
    front page depends on that is a store that looks broken on day one.

So the front page is curated and deliberate, and search goes to AppStream and
PackageKit for everything else. Curated entries are enriched with AppStream
metadata when it exists and fall back to the text here when it does not.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys

APPSTREAMCLI = shutil.which("appstreamcli") or "/usr/bin/appstreamcli"
UPDATES_CLI = "/usr/bin/solvionyx-updates"
PKCON = shutil.which("pkcon") or "/usr/bin/pkcon"

# The front page. Package names are Debian's, and each one was checked to
# exist in bookworm main/contrib -- an Install button for a package that
# cannot be installed is worse than no button.
CATEGORIES = [
    ("Productivity",     "office",       "#2F8FE0"),
    ("Development",      "code",         "#7505E5"),
    ("Graphics & Design", "graphics",    "#E0509B"),
    ("Internet",         "internet",     "#10BFFF"),
    ("Multimedia",       "multimedia",   "#E0A23A"),
    ("Games",            "games",        "#7C5CE0"),
    ("System Tools",     "system",       "#4A5C68"),
    ("Education",        "education",    "#3FC97A"),
]

CATEGORY_QUERY = {
    "office": ["libreoffice-writer", "libreoffice-calc", "libreoffice-impress",
               "thunderbird", "gnome-calendar", "planner"],
    "code": ["code", "geany", "meld", "git", "python3", "build-essential"],
    "graphics": ["gimp", "inkscape", "krita", "darktable", "blender", "shotwell"],
    "internet": ["firefox-esr", "chromium", "transmission-gtk", "filezilla",
                 "remmina", "hexchat"],
    "multimedia": ["vlc", "audacity", "kdenlive", "obs-studio", "rhythmbox",
                   "handbrake"],
    "games": ["aisleriot", "gnome-mines", "supertuxkart", "0ad", "gnome-sudoku",
              "quadrapassel"],
    "system": ["gnome-disk-utility", "gparted", "htop", "timeshift",
               "synaptic", "bleachbit"],
    "education": ["stellarium", "gcompris-qt", "kalzium", "marble",
                  "anki", "scratch"],
}

FEATURED = [
    ("firefox-esr", "Firefox", "Fast, private and open web browsing", "firefox-esr"),
    ("libreoffice-writer", "LibreOffice", "Complete office suite", "libreoffice-writer"),
    ("gimp", "GIMP", "Professional image editing", "gimp"),
    ("vlc", "VLC", "Play all your media", "vlc"),
    ("inkscape", "Inkscape", "Vector graphics editor", "inkscape"),
    ("thunderbird", "Thunderbird", "Email, calendar and contacts", "thunderbird"),
]

COLLECTIONS = [
    ("Essential Apps", "Must-have apps for every user",
     ["firefox-esr", "libreoffice-writer", "vlc", "thunderbird"]),
    ("Creative Toolkit", "Design, edit and create",
     ["gimp", "inkscape", "krita", "darktable", "audacity"]),
    ("Developer Tools", "Build, test and deploy",
     ["geany", "git", "meld", "build-essential", "python3"]),
    ("Privacy & Security", "Stay safe and in control",
     ["keepassxc", "gnupg", "bleachbit", "ufw"]),
]


# ---------------------------------------------------------------------------
# AppStream
# ---------------------------------------------------------------------------

def _appstream_blocks(args: list[str]) -> list[dict]:
    """Run appstreamcli and parse its "Key: value" blocks.

    0.16.1 (the version in this image) has no --format=json for search, so the
    human-readable block format is what there is. Blocks are separated by a
    line of "---"; unknown keys are kept rather than filtered, so a newer
    appstreamcli adding a field does not need a change here.
    """
    try:
        out = subprocess.run([APPSTREAMCLI] + args + ["--no-color"],
                             capture_output=True, text=True, timeout=20)
    except Exception:
        return []
    if out.returncode != 0 and not out.stdout.strip():
        return []

    blocks, current = [], {}
    for line in out.stdout.splitlines():
        line = line.rstrip()
        if line.strip() == "---":
            if current:
                blocks.append(current)
            current = {}
            continue
        if ":" in line and not line.startswith(" "):
            key, _, value = line.partition(":")
            current[key.strip()] = value.strip()
    if current:
        blocks.append(current)
    return blocks


def _metadata_for(package: str) -> dict:
    """Best-effort AppStream metadata for a Debian package name."""
    for block in _appstream_blocks(["search", package]):
        if block.get("Package") == package:
            return block
    return {}


# ---------------------------------------------------------------------------
# PackageKit, via pkcon
# ---------------------------------------------------------------------------
#
# pkcon rather than the PackageKitGlib bindings: it is the same daemon and the
# same polkit prompt, it is present in the image, and it keeps the async main
# context problem described at the top of this file entirely out of reach.

def _installed_set() -> set[str]:
    try:
        out = subprocess.run(
            ["dpkg-query", "-W", "-f=${binary:Package} ${db:Status-Abbrev}\n"],
            capture_output=True, text=True, timeout=30)
    except Exception:
        return set()
    installed = set()
    for line in out.stdout.splitlines():
        parts = line.split()
        if len(parts) >= 2 and parts[1].strip() == "ii":
            installed.add(parts[0].split(":")[0])
    return installed


_AVAILABILITY_CACHE: dict[str, bool] | None = None


def _availability(packages: list[str]) -> dict[str, bool]:
    """Which of these can apt actually install?

    ONE apt-cache call for the whole list, not one per package: the per-package
    form made building a category page a dozen subprocess round trips.

    FAILING OPEN IS DELIBERATE. builder_v6_ultra.sh cleans the apt cache before
    building the squashfs ("live hygiene"), so on a freshly installed machine
    -- before anyone has run `apt update` -- apt-cache knows nothing and every
    lookup says "not available". Filtering on that emptied every category page
    and made the store look broken on exactly the machine where a user opens
    it first.

    So: if apt has no data at all, treat everything as available. A package
    that genuinely cannot be installed then fails at install time with
    PackageKit's own error, which is a far better outcome than a store with
    nothing in it.
    """
    if not packages:
        return {}
    try:
        out = subprocess.run(["apt-cache", "policy", *packages],
                             capture_output=True, text=True, timeout=30)
    except Exception:
        return {p: True for p in packages}

    if "Candidate:" not in out.stdout:
        # apt has no lists yet. Fail open.
        return {p: True for p in packages}

    result, current = {}, None
    for line in out.stdout.splitlines():
        if line and not line.startswith(" ") and line.rstrip().endswith(":"):
            current = line.rstrip()[:-1].strip()
        elif current and "Candidate:" in line:
            result[current] = "(none)" not in line
            current = None
    return {p: result.get(p, True) for p in packages}


def _available(package: str) -> bool:
    return _availability([package]).get(package, True)


def describe(package: str, fallback_name: str = "", fallback_summary: str = "",
             installed: set[str] | None = None) -> dict:
    meta = _metadata_for(package)
    inst = installed if installed is not None else _installed_set()
    return {
        "package": package,
        "name": meta.get("Name") or fallback_name or package,
        "summary": meta.get("Summary") or fallback_summary or "",
        "icon": meta.get("Icon", ""),
        "homepage": meta.get("Homepage", ""),
        "installed": package in inst,
        "available": True,          # filled in by the caller when it matters
    }


# ---------------------------------------------------------------------------
# commands
# ---------------------------------------------------------------------------

def cmd_catalog() -> dict:
    inst = _installed_set()
    avail = _availability([p for p, _, _, _ in FEATURED])
    featured = []
    for pkg, name, summary, _icon in FEATURED:
        entry = describe(pkg, name, summary, inst)
        entry["available"] = avail.get(pkg, True)
        featured.append(entry)
    return {
        "categories": [{"name": n, "key": k, "color": c} for n, k, c in CATEGORIES],
        "featured": featured,
        "collections": [{"name": n, "summary": s, "packages": p}
                        for n, s, p in COLLECTIONS],
        "updates": cmd_updates().get("count", 0),
    }


def cmd_category(key: str) -> dict:
    inst = _installed_set()
    wanted = CATEGORY_QUERY.get(key, [])
    avail = _availability(wanted)
    apps = []
    for pkg in wanted:
        entry = describe(pkg, "", "", inst)
        entry["available"] = avail.get(pkg, True)
        apps.append(entry)
    return {"key": key, "apps": apps}


def cmd_search(term: str) -> dict:
    inst = _installed_set()
    seen, apps = set(), []

    # AppStream first: it knows real application names, so "photo editor"
    # finds GIMP where a package-name search never would.
    for block in _appstream_blocks(["search", term]):
        pkg = block.get("Package")
        if not pkg or pkg in seen:
            continue
        seen.add(pkg)
        apps.append({
            "package": pkg,
            "name": block.get("Name", pkg),
            "summary": block.get("Summary", ""),
            "icon": block.get("Icon", ""),
            "homepage": block.get("Homepage", ""),
            "installed": pkg in inst,
            "available": True,
        })
        if len(apps) >= 40:
            break

    # Then package names, for the things AppStream has no metadata for --
    # command-line tools, libraries, anything without a .desktop file.
    if len(apps) < 40:
        try:
            out = subprocess.run(["apt-cache", "--names-only", "search", term],
                                 capture_output=True, text=True, timeout=25)
            for line in out.stdout.splitlines():
                pkg, _, summary = line.partition(" - ")
                pkg = pkg.strip()
                if not pkg or pkg in seen:
                    continue
                seen.add(pkg)
                apps.append({
                    "package": pkg, "name": pkg, "summary": summary.strip(),
                    "icon": "", "homepage": "",
                    "installed": pkg in inst, "available": True,
                })
                if len(apps) >= 40:
                    break
        except Exception:
            pass

    # RANK THEM. AppStream 0.16.1 returns matches in an order that put
    # "Extra files for GIMP", xzgv and BleachBit above GIMP itself for the
    # query "gimp" -- verified on this image. A store whose first result is
    # not the thing you searched for reads as broken regardless of what comes
    # after it.
    lowered = term.strip().lower()

    def rank(app: dict) -> tuple:
        pkg = app["package"].lower()
        name = app["name"].lower()
        return (
            0 if pkg == lowered else
            1 if name == lowered else
            2 if pkg.startswith(lowered) else
            3 if name.startswith(lowered) else
            4 if lowered in pkg else
            5 if lowered in name else 6,
            0 if app.get("icon") else 1,     # things with real icons are apps
            len(pkg),
            name,
        )

    apps.sort(key=rank)
    return {"term": term, "apps": apps}


def cmd_installed() -> dict:
    inst = _installed_set()
    apps = []
    for block in _appstream_blocks(["list", "--no-color"]) or []:
        pkg = block.get("Package")
        if pkg and pkg in inst:
            apps.append({
                "package": pkg, "name": block.get("Name", pkg),
                "summary": block.get("Summary", ""), "icon": block.get("Icon", ""),
                "homepage": block.get("Homepage", ""),
                "installed": True, "available": True,
            })
    return {"apps": sorted(apps, key=lambda a: a["name"].lower())}


def cmd_updates() -> dict:
    """Update count, from the update manager this image already ships."""
    if os.path.exists(UPDATES_CLI):
        try:
            out = subprocess.run([UPDATES_CLI, "check"],
                                 capture_output=True, text=True, timeout=120)
            data = json.loads(out.stdout or "[]")
            if isinstance(data, list):
                return {"count": len(data), "updates": data}
        except Exception:
            pass
    return {"count": 0, "updates": []}


def cmd_install(package: str) -> dict:
    """Install via PackageKit, which raises its own polkit prompt.

    Never sudo and never a shell: pkcon asks polkit, which asks the user, and
    the store itself never needs and never gets elevated privileges.
    """
    try:
        out = subprocess.run([PKCON, "-y", "install", package],
                             capture_output=True, text=True, timeout=1800)
        return {"package": package, "ok": out.returncode == 0,
                "output": (out.stdout + out.stderr)[-2000:]}
    except Exception as exc:
        return {"package": package, "ok": False, "output": str(exc)}


def cmd_remove(package: str) -> dict:
    try:
        out = subprocess.run([PKCON, "-y", "remove", package],
                             capture_output=True, text=True, timeout=1800)
        return {"package": package, "ok": out.returncode == 0,
                "output": (out.stdout + out.stderr)[-2000:]}
    except Exception as exc:
        return {"package": package, "ok": False, "output": str(exc)}


def main(argv: list[str] | None = None) -> int:
    argv = sys.argv[1:] if argv is None else argv
    if not argv:
        print(json.dumps({"error": "no command"}))
        return 2
    cmd, args = argv[0], argv[1:]
    table = {
        "catalog": lambda: cmd_catalog(),
        "category": lambda: cmd_category(args[0] if args else ""),
        "search": lambda: cmd_search(" ".join(args)),
        "installed": lambda: cmd_installed(),
        "updates": lambda: cmd_updates(),
        "install": lambda: cmd_install(args[0]) if args else {"error": "no package"},
        "remove": lambda: cmd_remove(args[0]) if args else {"error": "no package"},
    }
    if cmd not in table:
        print(json.dumps({"error": f"unknown command: {cmd}"}))
        return 2
    try:
        print(json.dumps(table[cmd]()))
    except Exception as exc:
        print(json.dumps({"error": str(exc)}))
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
