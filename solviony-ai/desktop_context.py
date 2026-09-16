"""What Solvy knows about the machine it is running on.

Gathered locally, per query, and sent as part of the system message. All of
it is cheap to read (procfs, os-release, a Gio registry walk) -- nothing here
may block, because it runs on the request path of a single-threaded service.
The keyring deadlock and the 30-second network probe were both learned on
that path; do not add a network call or a D-Bus round trip to this file.

It is deliberately modest: what OS this is, how long it has been up, what is
installed, what time it is locally. Enough for the assistant to stop guessing
and to name real applications when it offers to open one.
"""

from __future__ import annotations

import os
import time

# A cap, because the whole context is billed as prompt tokens on every single
# message. Sorted and truncated rather than sampled, so the list is stable
# between queries and the model does not see a different machine each time.
MAX_APPS = 60

_APP_CACHE: list[str] = []
_APP_CACHE_AT = 0.0
_APP_CACHE_TTL = 300


def installed_apps() -> list[str]:
    """Names of launchable applications, cached for a few minutes.

    Walking the desktop registry on every keystroke-driven query would be
    wasteful; the set changes when something is installed, which is rare.
    """
    global _APP_CACHE, _APP_CACHE_AT
    now = time.monotonic()
    if _APP_CACHE and now - _APP_CACHE_AT < _APP_CACHE_TTL:
        return _APP_CACHE

    names: list[str] = []
    try:
        import gi
        gi.require_version("Gtk", "3.0")
        from gi.repository import Gio
        for info in Gio.AppInfo.get_all():
            if info.should_show():
                name = info.get_display_name()
                if name:
                    names.append(name)
    except Exception:  # noqa: BLE001 -- no display, no GI, no registry: the
        # assistant simply does not get an app list, which is not fatal.
        return _APP_CACHE

    _APP_CACHE = sorted(set(names))[:MAX_APPS]
    _APP_CACHE_AT = now
    return _APP_CACHE


def _os_pretty_name() -> str:
    try:
        with open("/etc/os-release") as fh:
            for line in fh:
                if line.startswith("PRETTY_NAME="):
                    return line.split("=", 1)[1].strip().strip('"')
    except OSError:
        pass
    return "Solvionyx OS"


def _uptime() -> str:
    try:
        with open("/proc/uptime") as fh:
            seconds = float(fh.read().split()[0])
    except (OSError, ValueError, IndexError):
        return "unknown"
    hours, minutes = divmod(int(seconds // 60), 60)
    return f"{hours}h {minutes}m"


def _battery() -> str | None:
    base = "/sys/class/power_supply"
    try:
        for entry in sorted(os.listdir(base)):
            path = os.path.join(base, entry)
            try:
                with open(os.path.join(path, "type")) as fh:
                    if fh.read().strip() != "Battery":
                        continue
                with open(os.path.join(path, "capacity")) as fh:
                    pct = fh.read().strip()
                status = "unknown"
                try:
                    with open(os.path.join(path, "status")) as fh:
                        status = fh.read().strip().lower()
                except OSError:
                    pass
                return f"{pct}% ({status})"
            except OSError:
                continue
    except OSError:
        pass
    return None


def summary() -> str:
    """The context block appended to the system prompt."""
    lines = [
        f"Operating system: {_os_pretty_name()}",
        f"Kernel: {os.uname().release}",
        f"Hostname: {os.uname().nodename}",
        f"Desktop: {os.environ.get('XDG_CURRENT_DESKTOP', 'GNOME')}",
        f"Local time: {time.strftime('%A %d %B %Y, %H:%M %Z')}",
        f"Uptime: {_uptime()}",
        f"User: {os.environ.get('USER') or os.environ.get('LOGNAME') or 'unknown'}",
        f"Home: {os.path.expanduser('~')}",
    ]
    battery = _battery()
    if battery:
        lines.append(f"Battery: {battery}")

    apps = installed_apps()
    if apps:
        lines.append("Installed applications (names usable with launch_app): "
                     + ", ".join(apps))
    return "\n".join(lines)
