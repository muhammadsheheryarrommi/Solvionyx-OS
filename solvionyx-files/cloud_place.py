"""Solviony Cloud as a place in solvionyx-files.

WHY A URI SCHEME AND NOT A MOUNT. A real mount means a gvfs backend, which is
a compiled GIO module built against gvfs's own versioned ABI -- the same
problem that ruled out a gnome-software plugin in Milestone 4, for the same
reason: this repo has a bash build script and no C toolchain. A private
scheme the app resolves itself needs none of that, and every other part of
Files keeps working on real paths exactly as before.

    solviony-cloud:///            the workspace root
    solviony-cloud:///<id>        a folder, addressed by its INTEGER id

The integer is not an oversight. Cloud's listing does
`Folder::where('parent_id', $folderId)`, a primary-key lookup, so navigation
is by id while per-item operations are routed by uuid. Both travel on the
Entry -- see solviony_cloud/client.py's module docstring.

Files opened from the Cloud are downloaded to a cache directory first and
opened from there. They are COPIES: editing one does not write back. The
status bar says so rather than letting the user assume otherwise, because
silently discarding someone's edit is far worse than not offering to save it.
"""

from __future__ import annotations

import os
import sys
import threading

if "/usr/lib/solvionyx" not in sys.path:
    sys.path.append("/usr/lib/solvionyx")

SCHEME = "solviony-cloud://"
ROOT = SCHEME + "/"

CACHE_DIR = os.path.join(
    os.environ.get("XDG_CACHE_HOME") or os.path.expanduser("~/.cache"),
    "solvionyx-files", "cloud")


def is_cloud(path: str) -> bool:
    return bool(path) and path.startswith(SCHEME)


def folder_id_for(path: str) -> int | None:
    """The folder id in a cloud URI, or None for the root."""
    if not is_cloud(path):
        return None
    tail = path[len(SCHEME):].strip("/")
    if not tail:
        return None
    try:
        return int(tail.split("/")[0])
    except ValueError:
        return None


def uri_for_folder(folder_id: int | None) -> str:
    return ROOT if folder_id is None else f"{SCHEME}/{folder_id}"


def get_client():
    """A CloudClient, or None when Solviony Cloud is not usable at all.

    Returning None rather than raising keeps the sidebar honest: the entry is
    only shown when there is a signed-in session behind it.
    """
    try:
        from solviony_cloud.client import CloudClient
        return CloudClient()
    except Exception:  # noqa: BLE001 -- not installed, not importable
        return None


def is_available() -> bool:
    """Is there a Solviony Cloud token right now.

    MUST NOT MAKE A NETWORK CALL: this is called while building the sidebar,
    on the GTK main thread. Both accessors used here are pure reads;
    ensure_cloud_token() is the one that may exchange and is deliberately not
    called from here.

    A SOLVIONY ID SIGN-IN IS ENOUGH TO SHOW THE PLACE. Requiring a Cloud
    token meant a user who was signed in, but whose Cloud exchange had been
    skipped, simply had no Solviony Cloud in Files and no way to discover
    why. The first listing runs on a worker thread and calls
    ensure_cloud_token(), which repairs it -- so showing the place is what
    makes the repair reachable at all.
    """
    try:
        from solviony_id.session import Session
        session = Session()
        return bool(session.cloud_token() or session.token())
    except Exception:  # noqa: BLE001
        return False


# uuid -> the Gio.FileMonitor keeping an opened copy under watch. Module
# level because the monitor must outlive the function that created it: GIO
# stops delivering "changed" the moment the object is garbage collected, and
# a write-back that silently stops working is worse than none.
_watchers: dict = {}


def watch_for_writeback(entry, cached_path, on_edit):
    """Call on_edit(cached_path) when the opened copy is saved.

    CHANGES_DONE_HINT, not CHANGED: editors write in bursts, and uploading on
    every intermediate write would push several versions per save. GIO emits
    the hint once the writer has stopped.
    """
    import gi
    gi.require_version("Gtk", "3.0")
    from gi.repository import Gio

    stop_watching(entry.uuid)

    gfile = Gio.File.new_for_path(cached_path)
    monitor = gfile.monitor_file(Gio.FileMonitorFlags.NONE, None)

    def changed(_m, _f, _other, event):
        if event == Gio.FileMonitorEvent.CHANGES_DONE_HINT:
            on_edit(cached_path)

    monitor.connect("changed", changed)
    _watchers[entry.uuid] = monitor
    return monitor


def stop_watching(uuid: str):
    monitor = _watchers.pop(uuid, None)
    if monitor is not None:
        monitor.cancel()


def upload_async(client, local_path, folder_id, on_done, replaces_file_id=None,
                 progress=None):
    """Upload on a worker thread. on_done(created, error)."""
    def worker():
        try:
            created = client.upload(local_path, folder_id=folder_id,
                                    replaces_file_id=replaces_file_id,
                                    progress=progress)
            on_done(created, None)
        except Exception as exc:  # noqa: BLE001
            on_done(None, str(exc))

    threading.Thread(target=worker, daemon=True).start()


def download_for_opening(client, entry, on_done):
    """Fetch a cloud file to the cache and call on_done(path, error).

    Runs on a worker thread: files here are megabytes over the network and
    the GTK main thread must not wait on that.
    """
    def worker():
        try:
            os.makedirs(CACHE_DIR, exist_ok=True)
            # Namespaced by uuid so two files with the same name in different
            # folders cannot overwrite each other in the cache.
            folder = os.path.join(CACHE_DIR, entry.uuid)
            os.makedirs(folder, exist_ok=True)
            dest = os.path.join(folder, entry.name)
            client.download(entry.uuid, dest)
            on_done(dest, None)
        except Exception as exc:  # noqa: BLE001
            on_done(None, str(exc))

    threading.Thread(target=worker, daemon=True).start()
