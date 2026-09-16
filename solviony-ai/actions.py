"""What Solvy is allowed to DO, and nothing else.

THE RULE THIS FILE EXISTS TO KEEP: the assistant never executes a command it
composed. It chooses a NAME from a fixed table below and supplies arguments;
this module decides what that name means and builds the argv itself. There is
no shell anywhere in here -- every subprocess call passes a list, never a
string, and `shell=True` appears nowhere.

So the worst a compromised or confused model can do is pick a wrong entry
from this table with wrong arguments. It cannot invent `rm -rf`, because
there is no path from a model's text to an executed string.

Arguments are validated per action, not generically: a URL is parsed and its
scheme checked against a whitelist, a folder is resolved and required to be
inside the user's own directories, a volume is clamped to 0-100. An action
that cannot validate its input refuses rather than guessing.

Deliberately absent, and to stay absent without a very good reason: anything
that deletes, anything that installs or removes packages, anything that
writes to a file the user did not name, anything that changes credentials or
security settings, and anything that runs as root.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import urllib.parse

# Actions the model may name. Keep this table and SYSTEM_ACTION_HELP in sync;
# a name the prompt advertises but this table lacks just produces a refusal.
ACTION_NAMES = (
    "open_url",
    "launch_app",
    "open_folder",
    "system_info",
    "set_volume",
    "lock_screen",
    "take_screenshot",
    "open_settings",
)

_URL_SCHEMES = ("http", "https")


class ActionError(Exception):
    """The action cannot be performed as asked. The message is shown to the
    user verbatim, so it has to read like an explanation, not a stack trace."""


# --- helpers ---------------------------------------------------------------

def _run(argv: list[str], timeout: int = 15) -> subprocess.CompletedProcess:
    """A subprocess with a FIXED ARGUMENT LIST. Never a string, never a shell.

    shell=True with anything model-derived in it would defeat this whole
    module, so it is not used here and should not be added.
    """
    if not shutil.which(argv[0]):
        raise ActionError(f"{argv[0]} is not installed on this system")
    return subprocess.run(argv, capture_output=True, text=True, timeout=timeout)


def _home() -> str:
    return os.path.expanduser("~")


# --- actions ---------------------------------------------------------------

def open_url(url: str = "", **_) -> str:
    """Open a web address in the default browser."""
    url = (url or "").strip()
    if not url:
        raise ActionError("no address was given")

    # A bare domain is what people actually say out loud ("go to
    # solviony.com"), so accept it and make it https rather than refusing.
    #
    # MATCH A SCHEME, NOT "://". Testing for "://" let `javascript:alert(1)`
    # through: it has no "://", so it was rewritten to
    # "https://javascript:alert(1)", which urlparse reads as scheme https with
    # a netloc -- and the scheme check then passed. Anything shaped like
    # <scheme>: is treated as a scheme and validated as one.
    if not re.match(r"^[a-zA-Z][a-zA-Z0-9+.\-]*:", url):
        url = "https://" + url

    parsed = urllib.parse.urlparse(url)
    if parsed.scheme not in _URL_SCHEMES:
        # file:// would turn "open a link" into "read any file on disk", and
        # javascript:/data: are script injection into whatever handles them.
        raise ActionError(f"only http and https addresses can be opened, not {parsed.scheme!r}")
    if not parsed.netloc:
        raise ActionError(f"{url!r} is not a valid web address")

    _run(["xdg-open", url])
    return f"Opened {parsed.netloc} in your browser."


def launch_app(app: str = "", **_) -> str:
    """Start an installed application, found by name in the desktop database.

    Resolved through Gio's application registry rather than by running the
    string: the model names something like "Firefox" and this finds the
    matching .desktop entry and launches THAT. A name with no match is a
    refusal, not an attempt.
    """
    name = (app or "").strip()
    if not name:
        raise ActionError("no application was named")

    import gi
    gi.require_version("Gtk", "3.0")
    from gi.repository import Gio

    wanted = name.casefold()
    best = None
    for info in Gio.AppInfo.get_all():
        if not info.should_show():
            continue
        display = (info.get_display_name() or "").casefold()
        executable = (info.get_executable() or "").casefold()
        if display == wanted or executable == wanted:
            best = info
            break
        if best is None and (wanted in display or wanted in executable):
            best = info          # keep looking for an exact match

    if best is None:
        raise ActionError(f"no installed application matches {name!r}")

    best.launch([], None)
    return f"Opened {best.get_display_name()}."


def open_folder(path: str = "", **_) -> str:
    """Open a folder in Files.

    Confined to the user's own directories. The model has no business asking
    for /etc or another user's home, and "open a folder" should not become a
    way to browse the whole filesystem on someone else's say-so.
    """
    raw = (path or "").strip() or _home()
    raw = os.path.expanduser(raw)
    if not os.path.isabs(raw):
        raw = os.path.join(_home(), raw)

    resolved = os.path.realpath(raw)
    home = os.path.realpath(_home())
    if resolved != home and not resolved.startswith(home + os.sep):
        raise ActionError("only folders inside your home directory can be opened this way")
    if not os.path.isdir(resolved):
        raise ActionError(f"{raw} is not a folder that exists")

    _run(["xdg-open", resolved])
    shown = resolved.replace(home, "~", 1)
    return f"Opened {shown} in Files."


def system_info(**_) -> str:
    """A short, factual summary of this machine."""
    bits = []

    try:
        with open("/etc/os-release") as fh:
            rel = dict(
                line.strip().split("=", 1) for line in fh
                if "=" in line and not line.startswith("#"))
        bits.append("OS: " + rel.get("PRETTY_NAME", "?").strip('"'))
    except OSError:
        pass

    bits.append("Kernel: " + os.uname().release)

    try:
        with open("/proc/uptime") as fh:
            seconds = float(fh.read().split()[0])
        hours, minutes = divmod(int(seconds // 60), 60)
        bits.append(f"Uptime: {hours}h {minutes}m")
    except (OSError, ValueError):
        pass

    try:
        with open("/proc/meminfo") as fh:
            mem = {}
            for line in fh:
                key, _, rest = line.partition(":")
                mem[key] = int(rest.split()[0])
        total = mem.get("MemTotal", 0) / 1048576
        avail = mem.get("MemAvailable", 0) / 1048576
        bits.append(f"Memory: {total - avail:.1f} of {total:.1f} GiB used")
    except (OSError, ValueError, IndexError):
        pass

    try:
        usage = shutil.disk_usage(_home())
        bits.append(f"Disk: {usage.used / 1e9:.0f} of {usage.total / 1e9:.0f} GB used")
    except OSError:
        pass

    return "\n".join(bits) if bits else "No system information is available."


def set_volume(percent=None, **_) -> str:
    """Set the output volume, 0-100."""
    try:
        level = int(float(percent))
    except (TypeError, ValueError):
        raise ActionError("a volume between 0 and 100 is needed")
    level = max(0, min(100, level))     # clamp rather than refuse

    if shutil.which("wpctl"):
        _run(["wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", f"{level / 100:.2f}"])
    elif shutil.which("pactl"):
        _run(["pactl", "set-sink-volume", "@DEFAULT_SINK@", f"{level}%"])
    else:
        raise ActionError("no audio control tool is available")
    return f"Volume set to {level}%."


def lock_screen(**_) -> str:
    """Lock the session."""
    if shutil.which("loginctl"):
        _run(["loginctl", "lock-session"])
    elif shutil.which("gnome-screensaver-command"):
        _run(["gnome-screensaver-command", "--lock"])
    else:
        raise ActionError("no screen locker is available")
    return "Locking the screen."


def take_screenshot(**_) -> str:
    """Save a screenshot to Pictures."""
    import time
    target_dir = os.path.join(_home(), "Pictures")
    os.makedirs(target_dir, exist_ok=True)
    target = os.path.join(target_dir, f"Screenshot-{time.strftime('%Y%m%d-%H%M%S')}.png")

    for argv in (["gnome-screenshot", "-f", target], ["import", "-window", "root", target]):
        if shutil.which(argv[0]):
            _run(argv, timeout=30)
            if os.path.exists(target):
                return f"Saved a screenshot to ~/Pictures/{os.path.basename(target)}."
            break
    raise ActionError("no screenshot tool is available")


def open_settings(**_) -> str:
    """Open the Solvionyx Control Center."""
    for argv in (["/usr/share/solvionyx/control-center/solvionyx-control-center.py"],
                 ["gnome-control-center"]):
        if os.path.exists(argv[0]) or shutil.which(argv[0]):
            subprocess.Popen(argv, start_new_session=True)
            return "Opened Settings."
    raise ActionError("no settings application is available")


_HANDLERS = {
    "open_url": open_url,
    "launch_app": launch_app,
    "open_folder": open_folder,
    "system_info": system_info,
    "set_volume": set_volume,
    "lock_screen": lock_screen,
    "take_screenshot": take_screenshot,
    "open_settings": open_settings,
}


# --- parsing the model's reply ---------------------------------------------

# The model is asked for a bare JSON object. Models being what they are, it
# may arrive wrapped in a ```json fence or with a sentence before it, so the
# object is extracted rather than requiring the whole reply to be JSON.
#
# A REGEX CANNOT DO THIS. The directive always contains a nested object
# ("args": {...}), so the obvious \{[^{}]*"solvy_action"[^{}]*\} never
# matches a real one -- it matched nothing at all and every action silently
# became ordinary chat. json's own scanner handles nesting; use it.
_DECODER = json.JSONDecoder()


def parse_action(text: str):
    """(name, args) if the reply asks for an action, else None.

    Returns None for anything it cannot read as a well-formed, KNOWN action.
    An unparseable or unrecognised directive is treated as ordinary
    conversation, never as a reason to guess at what was meant.
    """
    if not text or "solvy_action" not in text:
        return None

    payload = None
    for index, char in enumerate(text):
        if char != "{":
            continue
        try:
            candidate, _ = _DECODER.raw_decode(text, index)
        except ValueError:
            continue
        if isinstance(candidate, dict) and "solvy_action" in candidate:
            payload = candidate
            break
    if payload is None:
        return None

    name = payload.get("solvy_action")
    if name not in _HANDLERS:
        return None
    args = payload.get("args")
    return name, (args if isinstance(args, dict) else {})


def execute(name: str, args: dict) -> tuple[bool, str]:
    """(ok, message). Never raises: a failed action is a sentence, not a
    traceback, because the message goes straight into the chat window."""
    handler = _HANDLERS.get(name)
    if handler is None:
        return False, f"I don't know how to {name}."
    try:
        return True, handler(**args)
    except ActionError as exc:
        return False, f"I couldn't do that: {exc}"
    except subprocess.TimeoutExpired:
        return False, "That took too long and I stopped waiting."
    except Exception as exc:  # noqa: BLE001 -- a GI error, a missing binary, a
        # permission problem: all of them are "it didn't work", and the user
        # needs a sentence rather than the service dying mid-request.
        return False, f"I couldn't do that: {exc}"
