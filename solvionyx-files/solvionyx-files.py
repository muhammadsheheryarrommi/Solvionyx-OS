#!/usr/bin/env python3
"""Solvionyx Files — a GTK 3 file manager for Solvionyx OS.

WHY A NEW APPLICATION AND NOT A THEMED NAUTILUS
-----------------------------------------------
Nautilus is libadwaita. libadwaita compiles its stylesheet into the binary and
ignores GTK themes — verified on a running Solvionyx install where gtk-theme
was 'Solvionyx-Aurora' and Nautilus was still stock GNOME. The Aurora file
manager in the design cannot be reached by restyling it.

libadwaita CAN be recoloured through named colours (Solvionyx ships that as
gtk-4.0/gtk.css), but that buys colour, not layout. The sidebar rail, the
hero, the folder tiles and the recents table are layout.

GTK 3, like every other Solvionyx application, because the image ships
python3-gi with gir1.2-gtk-3.0 and one toolkit across the suite means one
theme to keep in step.

WHAT IT DOES, AND WHAT IT REFUSES TO DO
---------------------------------------
Real browsing, opening, searching, folder creation, rename, and trash —
through Gio, which is the same layer Nautilus uses.

It never deletes. Gio.File.trash() is the only removal path, so anything
removed here is recoverable from Trash. A file manager that a user is meeting
for the first time should not be able to destroy data permanently, and the
recovery is free.

It never runs as root and holds no privilege escalation. A file it cannot
read is reported as such rather than retried with sudo.

DIRECTORY LISTING RUNS ON A WORKER THREAD. enumerate_children() on a large or
network directory blocks for as long as it blocks, and doing that on the GTK
thread freezes the window — the mistake Solvy shipped twice before it was
moved off the main loop. Results return via GLib.idle_add, which is the only
thread-safe way to touch a widget from off the main thread.
"""

from __future__ import annotations

import os
import sys
import threading

import gi
gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
from gi.repository import Gtk, Gdk, Gio, GLib, GdkPixbuf, Pango  # noqa: E402

APP_ID = "com.solviony.SolvionyxFiles"
CSS_PATH = "/usr/share/solvionyx/files/solvionyx-files.css"
_HERE = os.path.dirname(os.path.abspath(__file__))
if not os.path.exists(CSS_PATH):
    CSS_PATH = os.path.join(_HERE, "solvionyx-files.css")

ICON_SIZE = 56

# XDG special directories, in the order the design shows them. Each is looked
# up through GLib rather than hard-coded to ~/Documents: these are localised
# and relocatable, and a user whose Documents lives elsewhere should still see
# the right folder.
SPECIAL_DIRS = [
    ("Home", None, "user-home"),
    ("Desktop", GLib.UserDirectory.DIRECTORY_DESKTOP, "user-desktop"),
    ("Documents", GLib.UserDirectory.DIRECTORY_DOCUMENTS, "folder-documents"),
    ("Downloads", GLib.UserDirectory.DIRECTORY_DOWNLOAD, "folder-download"),
    ("Music", GLib.UserDirectory.DIRECTORY_MUSIC, "folder-music"),
    ("Pictures", GLib.UserDirectory.DIRECTORY_PICTURES, "folder-pictures"),
    ("Videos", GLib.UserDirectory.DIRECTORY_VIDEOS, "folder-videos"),
]

QUERY_ATTRS = ",".join([
    "standard::name", "standard::display-name", "standard::type",
    "standard::icon", "standard::size", "standard::is-hidden",
    "standard::content-type", "time::modified",
])


def human_size(n: int) -> str:
    if n < 1024:
        return f"{n} B"
    for unit in ("kB", "MB", "GB", "TB"):
        n /= 1024.0
        if n < 1024:
            return f"{n:.1f} {unit}".replace(".0 ", " ")
    return f"{n:.1f} PB"


def special_dir(kind) -> str | None:
    if kind is None:
        return GLib.get_home_dir()
    try:
        return GLib.get_user_special_dir(kind)
    except Exception:
        return None


import cloud_place


class Entry:
    """One row of a directory listing, read once so the UI never re-stats."""

    __slots__ = ("name", "path", "is_dir", "size", "modified", "gicon",
                 "ctype", "cloud")

    def __init__(self, info: Gio.FileInfo, parent: str):
        self.name = info.get_display_name() or info.get_name()
        self.path = os.path.join(parent, info.get_name())
        self.is_dir = info.get_file_type() == Gio.FileType.DIRECTORY
        self.size = info.get_size()
        self.ctype = info.get_content_type() or ""
        self.gicon = info.get_icon()
        self.cloud = None
        try:
            dt = info.get_modification_date_time()
            self.modified = dt.to_unix() if dt else 0
        except Exception:
            self.modified = 0

    @classmethod
    def from_cloud(cls, row):
        """A row from Solviony Cloud rather than from Gio.

        __new__ rather than __init__ because __init__ takes a Gio.FileInfo,
        and there isn't one -- these rows never touched a filesystem.
        """
        self = cls.__new__(cls)
        self.name = row.name
        # Folders navigate by integer id; files are addressed by uuid and are
        # never navigated into, so the path only has to be unique.
        self.path = (cloud_place.uri_for_folder(row.id) if row.is_dir
                     else f"{cloud_place.SCHEME}/file/{row.uuid}")
        self.is_dir = row.is_dir
        self.size = row.size
        self.ctype = row.mime or ""
        self.gicon = None
        self.modified = 0
        self.cloud = row
        return self

    def sort_key(self):
        # Folders first, then case-insensitive name — the ordering every file
        # manager uses, and the one people expect without being told.
        return (0 if self.is_dir else 1, self.name.lower())


class FilesWindow(Gtk.ApplicationWindow):
    def __init__(self, app):
        super().__init__(application=app, title="Files")
        self.set_default_size(1120, 720)
        self.set_icon_name("system-file-manager")

        self.path = GLib.get_home_dir()
        self.history: list[str] = []
        self.entries: list[Entry] = []
        self.show_hidden = False
        self.view_mode = "grid"
        self._load_token = 0
        self._cloud_crumbs = []

        root = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=0)
        self.add(root)
        root.pack_start(self._build_sidebar(), False, False, 0)

        right = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
        right.pack_start(self._build_toolbar(), False, False, 0)

        self.scroller = Gtk.ScrolledWindow()
        self.scroller.set_policy(Gtk.PolicyType.AUTOMATIC, Gtk.PolicyType.AUTOMATIC)
        right.pack_start(self.scroller, True, True, 0)

        self.status = Gtk.Label(label="", xalign=0.0)
        self.status.get_style_context().add_class("files-status")
        right.pack_end(self.status, False, False, 0)
        root.pack_start(right, True, True, 0)

        self.connect("key-press-event", self._on_key)
        GLib.idle_add(self.navigate, self.path, False)

    # -- chrome ------------------------------------------------------------

    def _build_sidebar(self) -> Gtk.Widget:
        outer = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
        outer.get_style_context().add_class("files-sidebar")
        outer.set_size_request(212, -1)

        brand = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
        brand.get_style_context().add_class("files-brand")
        t = Gtk.Label(label="Files", xalign=0.0)
        t.get_style_context().add_class("brand-title")
        s = Gtk.Label(label="S O L V I O N Y X   O S", xalign=0.0)
        s.get_style_context().add_class("brand-sub")
        brand.pack_start(t, False, False, 0)
        brand.pack_start(s, False, False, 0)
        outer.pack_start(brand, False, False, 0)

        scroll = Gtk.ScrolledWindow()
        scroll.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        self.sidebar_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
        scroll.add(self.sidebar_box)
        outer.pack_start(scroll, True, True, 0)

        self._populate_sidebar()

        # Drives appear and disappear while the window is open; without this
        # a USB stick plugged in after launch would never show up.
        try:
            self._vm = Gio.VolumeMonitor.get()
            for sig in ("mount-added", "mount-removed",
                        "drive-connected", "drive-disconnected"):
                self._vm.connect(sig, lambda *_a: self._populate_sidebar())
        except Exception:
            self._vm = None

        return outer

    def _sidebar_heading(self, text):
        lbl = Gtk.Label(label=text, xalign=0.0)
        lbl.get_style_context().add_class("sidebar-heading")
        self.sidebar_box.pack_start(lbl, False, False, 0)

    def _sidebar_item(self, label, icon_name, path, gicon=None):
        btn = Gtk.Button()
        btn.get_style_context().add_class("sidebar-item")
        row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=9)
        img = (Gtk.Image.new_from_gicon(gicon, Gtk.IconSize.MENU) if gicon
               else Gtk.Image.new_from_icon_name(icon_name, Gtk.IconSize.MENU))
        row.pack_start(img, False, False, 0)
        lbl = Gtk.Label(label=label, xalign=0.0)
        lbl.set_ellipsize(Pango.EllipsizeMode.MIDDLE)
        row.pack_start(lbl, True, True, 0)
        btn.add(row)
        btn.connect("clicked", lambda _b, p=path: self.navigate(p))
        self.sidebar_box.pack_start(btn, False, False, 0)

    def _populate_sidebar(self):
        for child in self.sidebar_box.get_children():
            self.sidebar_box.remove(child)

        self._sidebar_heading("Favourites")
        for label, kind, icon in SPECIAL_DIRS:
            p = special_dir(kind)
            # Only offer it if it exists. A "Videos" button that errors is
            # worse than no button.
            if p and os.path.isdir(p):
                self._sidebar_item(label, icon, p)

        mounts = []
        try:
            mounts = Gio.VolumeMonitor.get().get_mounts()
        except Exception:
            pass
        if mounts:
            self._sidebar_heading("Drives")
            for m in mounts:
                try:
                    root_path = m.get_root().get_path()
                    if root_path:
                        self._sidebar_item(m.get_name(), "drive-harddisk",
                                           root_path, gicon=m.get_icon())
                except Exception:
                    continue

        # Only shown when a Solviony Cloud token actually exists -- a place
        # that always fails to open is worse than no place at all.
        if cloud_place.is_available():
            self._sidebar_heading("Solviony")
            self._sidebar_item("Solviony Cloud", "network-server",
                               cloud_place.ROOT)

        self._sidebar_heading("System")
        self._sidebar_item("Trash", "user-trash", "trash:///")
        self._sidebar_item("Computer", "drive-harddisk", "/")
        self.sidebar_box.show_all()

    def _build_toolbar(self) -> Gtk.Widget:
        bar = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=6)
        bar.get_style_context().add_class("files-toolbar")

        for icon, tip, cb in (
            ("go-previous-symbolic", "Back", self._on_back),
            ("go-up-symbolic", "Up", self._on_up),
            ("view-refresh-symbolic", "Refresh", lambda _b: self.navigate(self.path, False)),
        ):
            b = Gtk.Button.new_from_icon_name(icon, Gtk.IconSize.MENU)
            b.set_tooltip_text(tip)
            b.get_style_context().add_class("tool-button")
            b.connect("clicked", cb)
            bar.pack_start(b, False, False, 0)

        self.pathbar = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=2)
        self.pathbar.get_style_context().add_class("pathbar")
        pb_scroll = Gtk.ScrolledWindow()
        pb_scroll.set_policy(Gtk.PolicyType.EXTERNAL, Gtk.PolicyType.NEVER)
        pb_scroll.add(self.pathbar)
        bar.pack_start(pb_scroll, True, True, 0)

        self.search = Gtk.SearchEntry()
        self.search.set_placeholder_text("Filter…")
        self.search.get_style_context().add_class("files-search")
        self.search.set_size_request(200, -1)
        # Filtering is in-memory over an already-loaded listing, so
        # per-keystroke is cheap here — unlike the store, which shells out.
        self.search.connect("search-changed", lambda _e: self._render())
        bar.pack_start(self.search, False, False, 0)

        self.view_button = Gtk.Button.new_from_icon_name(
            "view-list-symbolic", Gtk.IconSize.MENU)
        self.view_button.set_tooltip_text("Switch between grid and list")
        self.view_button.get_style_context().add_class("tool-button")
        self.view_button.connect("clicked", self._on_toggle_view)
        bar.pack_end(self.view_button, False, False, 0)

        self.upload_button = Gtk.Button.new_from_icon_name(
            "document-send-symbolic", Gtk.IconSize.MENU)
        self.upload_button.set_tooltip_text("Upload to Solviony Cloud")
        self.upload_button.get_style_context().add_class("tool-button")
        self.upload_button.set_no_show_all(True)   # visibility is ours to set
        self.upload_button.connect("clicked", self._on_upload)
        bar.pack_end(self.upload_button, False, False, 0)

        newf = Gtk.Button.new_from_icon_name("folder-new-symbolic", Gtk.IconSize.MENU)
        newf.set_tooltip_text("New folder")
        newf.get_style_context().add_class("tool-button")
        newf.connect("clicked", self._on_new_folder)
        bar.pack_end(newf, False, False, 0)

        term = Gtk.Button.new_from_icon_name("utilities-terminal-symbolic",
                                            Gtk.IconSize.MENU)
        term.set_tooltip_text("Open Terminal here")
        term.get_style_context().add_class("tool-button")
        term.connect("clicked", self._on_terminal)
        bar.pack_end(term, False, False, 0)

        return bar

    def _crumb(self, label, target, current=False):
        if current or target is None:
            w = Gtk.Label(label=label)
            w.get_style_context().add_class("crumb-current")
        else:
            w = Gtk.Button(label=label)
            w.get_style_context().add_class("crumb")
            w.set_relief(Gtk.ReliefStyle.NONE)
            w.connect("clicked", lambda _b, t=target: self.navigate(t))
        self.pathbar.pack_start(w, False, False, 0)

    def _rebuild_pathbar(self):
        btn = getattr(self, "upload_button", None)
        if btn is not None:
            # Uploading only means anything inside a Solviony Cloud folder.
            btn.set_visible(cloud_place.is_cloud(self.path))

        for child in self.pathbar.get_children():
            self.pathbar.remove(child)

        if cloud_place.is_cloud(self.path):
            # Breadcrumbs come from the API, not from splitting the URI: a
            # folder id says nothing about its ancestors' names.
            self._crumb("Solviony Cloud", cloud_place.ROOT,
                        current=cloud_place.folder_id_for(self.path) is None)
            crumbs = getattr(self, "_cloud_crumbs", []) or []
            for i, c in enumerate(crumbs):
                name = c.get("name") if isinstance(c, dict) else str(c)
                cid = c.get("id") if isinstance(c, dict) else None
                self._crumb(name, cloud_place.uri_for_folder(cid),
                            current=(i == len(crumbs) - 1))
            self.pathbar.show_all()
            return

        if self.path.startswith("trash:"):
            lbl = Gtk.Label(label="Trash")
            lbl.get_style_context().add_class("crumb-current")
            self.pathbar.pack_start(lbl, False, False, 0)
            self.pathbar.show_all()
            return

        home = GLib.get_home_dir()
        if self.path == home or self.path.startswith(home + os.sep):
            parts = ["Home"] + [p for p in self.path[len(home):].split(os.sep) if p]
            bases = [home]
        else:
            parts = ["/"] + [p for p in self.path.split(os.sep) if p]
            bases = ["/"]

        acc = bases[0]
        for i, part in enumerate(parts):
            if i:
                acc = os.path.join(acc, part)
                sep = Gtk.Label(label="›")
                sep.get_style_context().add_class("crumb-sep")
                self.pathbar.pack_start(sep, False, False, 0)
            if i == len(parts) - 1:
                lbl = Gtk.Label(label=part)
                lbl.get_style_context().add_class("crumb-current")
                self.pathbar.pack_start(lbl, False, False, 0)
            else:
                b = Gtk.Button(label=part)
                b.get_style_context().add_class("crumb")
                b.connect("clicked", lambda _b, p=acc: self.navigate(p))
                self.pathbar.pack_start(b, False, False, 0)
        self.pathbar.show_all()

    # -- listing -----------------------------------------------------------

    def navigate(self, path: str, record: bool = True):
        if record and self.path and path != self.path:
            self.history.append(self.path)
        self.path = path
        self._rebuild_pathbar()
        self.status.set_text("Reading…")

        # A token per navigation: if the user clicks three folders quickly, a
        # slow earlier listing must not overwrite the newest one when it
        # finally returns.
        self._load_token += 1
        token = self._load_token

        if cloud_place.is_cloud(path):
            self._load_cloud(path, token)
            return

        def worker():
            try:
                gfile = (Gio.File.new_for_uri(path) if "://" in path
                         else Gio.File.new_for_path(path))
                en = gfile.enumerate_children(
                    QUERY_ATTRS, Gio.FileQueryInfoFlags.NONE, None)
                items, parent = [], path
                while True:
                    info = en.next_file(None)
                    if info is None:
                        break
                    items.append(Entry(info, parent))
                en.close(None)
                GLib.idle_add(self._loaded, token, items, None)
            except GLib.Error as exc:
                GLib.idle_add(self._loaded, token, [], exc.message)
            except Exception as exc:
                GLib.idle_add(self._loaded, token, [], str(exc))

        threading.Thread(target=worker, daemon=True).start()

    def _load_cloud(self, path, token):
        """List a Solviony Cloud folder on a worker thread.

        Reuses _loaded()'s generation token, so a slow cloud listing that
        returns after the user has navigated away is discarded exactly like a
        slow local one. That was already the rule here; the network makes it
        matter far more.
        """
        client = cloud_place.get_client()
        if client is None:
            GLib.idle_add(self._loaded, token, [],
                          "Solviony Cloud is not available on this system.")
            return

        folder_id = cloud_place.folder_id_for(path)

        def worker():
            try:
                result = client.list_folder(folder_id)
                items = [Entry.from_cloud(r) for r in result["entries"]]
                GLib.idle_add(self._cloud_loaded, token, items,
                              result.get("breadcrumbs") or [], None)
            except Exception as exc:  # noqa: BLE001 -- NotSignedIn and every
                # transport failure reach the user the same way: as a status
                # line, not a traceback.
                GLib.idle_add(self._loaded, token, [], str(exc))

        threading.Thread(target=worker, daemon=True).start()

    def _cloud_loaded(self, token, items, crumbs, error):
        """_loaded(), plus the breadcrumbs the pathbar could not know until
        the listing came back."""
        if token != self._load_token:
            return False
        self._cloud_crumbs = crumbs
        self._rebuild_pathbar()
        return self._loaded(token, items, error)

    def _loaded(self, token, items, error):
        if token != self._load_token:
            return False        # a newer navigation already won
        self.entries = sorted(items, key=Entry.sort_key)
        if error:
            self.status.set_text(error)
        self._render()
        return False

    def _visible(self) -> list[Entry]:
        term = self.search.get_text().strip().lower()
        out = []
        for e in self.entries:
            if not self.show_hidden and e.name.startswith("."):
                continue
            if term and term not in e.name.lower():
                continue
            out.append(e)
        return out

    def _render(self):
        for child in self.scroller.get_children():
            self.scroller.remove(child)

        items = self._visible()
        if not items:
            msg = ("Nothing matches that filter." if self.search.get_text().strip()
                   else "This folder is empty.")
            lbl = Gtk.Label(label=msg)
            lbl.get_style_context().add_class("files-empty")
            self.scroller.add(lbl)
        elif self.view_mode == "grid":
            self.scroller.add(self._grid(items))
        else:
            self.scroller.add(self._list(items))

        folders = sum(1 for e in items if e.is_dir)
        self.status.set_text(
            f"{folders} folder{'s' if folders != 1 else ''}, "
            f"{len(items) - folders} file{'s' if len(items) - folders != 1 else ''}")
        self.scroller.show_all()

    def _icon_for(self, entry: Entry) -> Gtk.Widget:
        if entry.gicon:
            try:
                img = Gtk.Image.new_from_gicon(entry.gicon, Gtk.IconSize.DIALOG)
                img.set_pixel_size(ICON_SIZE)
                return img
            except Exception:
                pass
        name = "folder" if entry.is_dir else "text-x-generic"
        img = Gtk.Image.new_from_icon_name(name, Gtk.IconSize.DIALOG)
        img.set_pixel_size(ICON_SIZE)
        return img

    def _grid(self, items) -> Gtk.Widget:
        flow = Gtk.FlowBox()
        flow.set_valign(Gtk.Align.START)
        flow.set_selection_mode(Gtk.SelectionMode.NONE)
        flow.set_max_children_per_line(10)
        flow.set_homogeneous(True)
        flow.get_style_context().add_class("files-grid")

        for e in items:
            btn = Gtk.Button()
            btn.get_style_context().add_class("file-tile")
            box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
            box.pack_start(self._icon_for(e), False, False, 0)
            lbl = Gtk.Label(label=e.name)
            lbl.set_ellipsize(Pango.EllipsizeMode.MIDDLE)
            lbl.set_max_width_chars(14)
            lbl.set_lines(2)
            lbl.set_line_wrap(True)
            lbl.get_style_context().add_class("file-name")
            box.pack_start(lbl, False, False, 0)
            btn.add(box)
            btn.connect("clicked", lambda _b, en=e: self._activate(en))
            btn.connect("button-press-event", self._on_button, e)

            child = Gtk.FlowBoxChild()
            child.set_can_focus(False)   # otherwise every tile is two tab stops
            child.add(btn)
            flow.add(child)
        return flow

    def _list(self, items) -> Gtk.Widget:
        store = Gtk.ListStore(str, str, str, str, int)
        for i, e in enumerate(items):
            when = (GLib.DateTime.new_from_unix_local(e.modified).format("%d %b %Y  %H:%M")
                    if e.modified else "")
            kind = "Folder" if e.is_dir else (e.ctype or "File")
            store.append([e.name, when, "" if e.is_dir else human_size(e.size),
                          kind, i])

        tree = Gtk.TreeView(model=store)
        tree.get_style_context().add_class("files-list")
        tree.set_headers_visible(True)
        for i, title in enumerate(("Name", "Modified", "Size", "Kind")):
            col = Gtk.TreeViewColumn(title, Gtk.CellRendererText(), text=i)
            col.set_resizable(True)
            col.set_expand(i == 0)
            tree.append_column(col)

        def on_row(_tv, path, _col):
            self._activate(items[store[path][4]])
        tree.connect("row-activated", on_row)
        return tree

    # -- actions -----------------------------------------------------------

    def _activate(self, entry: Entry):
        if entry.is_dir:
            self.navigate(entry.path)
            return

        if getattr(entry, "cloud", None) is not None:
            self._open_cloud_file(entry)
            return

        try:
            Gio.AppInfo.launch_default_for_uri(
                Gio.File.new_for_path(entry.path).get_uri(), None)
        except GLib.Error as exc:
            self._error("Could not open that file", exc.message)

    def _open_cloud_file(self, entry: Entry):
        client = cloud_place.get_client()
        if client is None:
            self._error("Solviony Cloud is not available", "")
            return
        self.status.set_text(f"Downloading {entry.name}…")

        def done(path, error):
            def finish():
                if error:
                    self.status.set_text("")
                    self._error("Could not download that file", error)
                    return False
                self.status.set_text(
                    f"Opened {entry.name} — saving in the app uploads a new "
                    "version to Solviony Cloud")
                # Watch the cached copy so a save in whatever application
                # opened it comes back here as a new version.
                cloud_place.watch_for_writeback(
                    entry.cloud, path,
                    lambda p, e=entry: GLib.idle_add(self._writeback, e, p))
                try:
                    Gio.AppInfo.launch_default_for_uri(
                        Gio.File.new_for_path(path).get_uri(), None)
                except GLib.Error as exc:
                    self._error("Could not open that file", exc.message)
                return False
            GLib.idle_add(finish)

        cloud_place.download_for_opening(client, entry, done)

    def _writeback(self, entry: Entry, cached_path: str):
        """Upload the edited copy as a new version of the cloud file.

        replaces_file_id is what makes this a version rather than a duplicate:
        the server sets previous_version_id, bumps version, and soft-deletes
        the predecessor into the Drive trash in one transaction. Without it
        every save would leave another same-named file behind forever.
        """
        cloud = getattr(entry, "cloud", None)
        if cloud is None or getattr(self, "_writeback_busy", None) == cloud.uuid:
            return False
        client = cloud_place.get_client()
        if client is None:
            return False

        # One upload at a time per file: an editor that saves twice quickly
        # would otherwise race two uploads, and the loser would retire the
        # winner's file.
        self._writeback_busy = cloud.uuid
        self.status.set_text(f"Saving {entry.name} to Solviony Cloud…")

        def done(created, error):
            def finish():
                self._writeback_busy = None
                if error:
                    self.status.set_text("")
                    self._error(f"Could not save {entry.name} to Solviony Cloud",
                                error)
                    return False
                version = (created or {}).get("version") or "?"
                self.status.set_text(
                    f"Saved {entry.name} to Solviony Cloud (version {version})")
                # The old uuid is retired; keep watching the NEW file instead,
                # or a second save would try to replace a trashed row.
                cloud_place.stop_watching(cloud.uuid)
                new_uuid = (created or {}).get("uuid")
                new_id = (created or {}).get("id")
                if new_uuid:
                    object.__setattr__(cloud, "uuid", new_uuid)
                if new_id:
                    object.__setattr__(cloud, "id", new_id)
                    entry.cloud = cloud
                cloud_place.watch_for_writeback(
                    cloud, cached_path,
                    lambda p, e=entry: GLib.idle_add(self._writeback, e, p))
                if cloud_place.is_cloud(self.path):
                    self.navigate(self.path, record=False)
                return False
            GLib.idle_add(finish)

        cloud_place.upload_async(client, cached_path,
                                 cloud.raw.get("folder_id"), done,
                                 replaces_file_id=cloud.raw.get("id"))
        return False

    def _on_upload(self, _btn):
        """Upload local files into the Solviony Cloud folder being viewed."""
        client = cloud_place.get_client()
        if client is None:
            self._error("Solviony Cloud is not available", "")
            return

        chooser = Gtk.FileChooserDialog(
            title="Upload to Solviony Cloud", parent=self,
            action=Gtk.FileChooserAction.OPEN)
        chooser.add_buttons("Cancel", Gtk.ResponseType.CANCEL,
                            "Upload", Gtk.ResponseType.ACCEPT)
        chooser.set_select_multiple(True)
        paths = []
        if chooser.run() == Gtk.ResponseType.ACCEPT:
            paths = chooser.get_filenames()
        chooser.destroy()
        if not paths:
            return

        folder_id = cloud_place.folder_id_for(self.path)
        remaining = list(paths)
        done_count = [0]

        def upload_next():
            if not remaining:
                self.status.set_text(
                    f"Uploaded {done_count[0]} file"
                    f"{'' if done_count[0] == 1 else 's'} to Solviony Cloud")
                self.navigate(self.path, record=False)
                return
            local = remaining.pop(0)
            self.status.set_text(f"Uploading {os.path.basename(local)}…")

            def done(_created, error):
                def finish():
                    if error:
                        self._error(
                            f"Could not upload {os.path.basename(local)}", error)
                    else:
                        done_count[0] += 1
                    upload_next()
                    return False
                GLib.idle_add(finish)

            cloud_place.upload_async(client, local, folder_id, done)

        upload_next()

    def _on_button(self, _widget, event, entry):
        if event.button == 3:
            self._context_menu(entry, event)
            return True
        return False

    def _context_menu(self, entry: Entry, event):
        menu = Gtk.Menu()
        for label, cb in (
            ("Open", lambda _i: self._activate(entry)),
            ("Rename…", lambda _i: self._on_rename(entry)),
            ("Move to Trash", lambda _i: self._on_trash(entry)),
        ):
            item = Gtk.MenuItem(label=label)
            item.connect("activate", cb)
            menu.append(item)
        menu.show_all()
        menu.popup_at_pointer(event)

    def _on_back(self, _b):
        if self.history:
            self.navigate(self.history.pop(), record=False)

    def _on_up(self, _b):
        parent = os.path.dirname(self.path.rstrip(os.sep))
        if parent and parent != self.path:
            self.navigate(parent)

    def _on_toggle_view(self, _b):
        self.view_mode = "list" if self.view_mode == "grid" else "grid"
        self.view_button.set_image(Gtk.Image.new_from_icon_name(
            "view-grid-symbolic" if self.view_mode == "list" else "view-list-symbolic",
            Gtk.IconSize.MENU))
        self._render()

    def _on_key(self, _w, event):
        key = Gdk.keyval_name(event.keyval)
        ctrl = event.state & Gdk.ModifierType.CONTROL_MASK
        if ctrl and key == "h":
            self.show_hidden = not self.show_hidden
            self._render()
            return True
        if ctrl and key == "l":
            self.search.grab_focus()
            return True
        if key == "BackSpace":
            self._on_back(None)
            return True
        if key == "F5":
            self.navigate(self.path, False)
            return True
        return False

    def _ask(self, title, prompt, preset=""):
        dlg = Gtk.Dialog(title=title, transient_for=self, modal=True)
        dlg.add_buttons(Gtk.STOCK_CANCEL, Gtk.ResponseType.CANCEL,
                        Gtk.STOCK_OK, Gtk.ResponseType.OK)
        box = dlg.get_content_area()
        box.set_spacing(8)
        box.set_border_width(12)
        box.add(Gtk.Label(label=prompt, xalign=0.0))
        entry = Gtk.Entry()
        entry.set_text(preset)
        entry.set_activates_default(True)
        box.add(entry)
        dlg.set_default_response(Gtk.ResponseType.OK)
        dlg.show_all()
        result = entry.get_text().strip() if dlg.run() == Gtk.ResponseType.OK else None
        dlg.destroy()
        return result

    def _cloud_call(self, fn, error_title):
        """Run a Solviony Cloud mutation off the GTK thread, then refresh.

        Every one of these is a network round trip. Doing them inline froze
        the OOBE wizard for 40 seconds when Solviony ID did it, which is a
        mistake worth not repeating in a file manager.
        """
        client = cloud_place.get_client()
        if client is None:
            self._error("Solviony Cloud is not available", "")
            return
        self.status.set_text("Working…")

        def worker():
            try:
                fn(client)
                err = None
            except Exception as exc:  # noqa: BLE001
                err = str(exc)

            def finish():
                if err:
                    self.status.set_text("")
                    self._error(error_title, err)
                else:
                    self.navigate(self.path, record=False)
                return False
            GLib.idle_add(finish)

        threading.Thread(target=worker, daemon=True).start()

    def _on_new_folder(self, _b):
        name = self._ask("New Folder", "Name for the new folder:")
        if not name:
            return

        if cloud_place.is_cloud(self.path):
            # os.path.join on a solviony-cloud:// URI produces a path GIO will
            # happily try to mkdir on the local disk. Route it to the API.
            self._cloud_call(lambda c: c.create_folder(
                name, cloud_place.folder_id_for(self.path)),
                "Could not create the folder")
            return

        try:
            Gio.File.new_for_path(os.path.join(self.path, name)).make_directory(None)
            self.navigate(self.path, False)
        except GLib.Error as exc:
            self._error("Could not create the folder", exc.message)

    def _on_rename(self, entry: Entry):
        name = self._ask("Rename", f"New name for “{entry.name}”:", entry.name)
        if not name or name == entry.name:
            return

        if getattr(entry, "cloud", None) is not None:
            self._cloud_call(lambda c, e=entry, n=name: c.rename(e.cloud, n),
                             "Could not rename")
            return

        try:
            Gio.File.new_for_path(entry.path).set_display_name(name, None)
            self.navigate(self.path, False)
        except GLib.Error as exc:
            self._error("Could not rename", exc.message)

    def _on_trash(self, entry: Entry):
        if getattr(entry, "cloud", None) is not None:
            # The Cloud's own trash: soft delete, recoverable from the
            # website. Same promise as the local path below.
            self._cloud_call(lambda c, e=entry: c.trash(e.cloud),
                             "Could not move that to the Solviony Cloud trash")
            return

        # trash(), never delete(). Anything removed here is recoverable, which
        # is the right default for a file manager somebody is meeting for the
        # first time. Permanent deletion is Trash's job, where it is explicit.
        try:
            Gio.File.new_for_path(entry.path).trash(None)
            self.navigate(self.path, False)
        except GLib.Error as exc:
            self._error("Could not move to Trash", exc.message)

    def _on_terminal(self, _b):
        for argv in (["gnome-terminal", f"--working-directory={self.path}"],
                     ["x-terminal-emulator"], ["xterm"]):
            try:
                GLib.spawn_async(self.path, argv, None,
                                 GLib.SpawnFlags.SEARCH_PATH, None)
                return
            except Exception:
                continue
        self._error("No terminal found",
                    "Could not find a terminal application to open.")

    def _error(self, title, detail):
        dlg = Gtk.MessageDialog(transient_for=self, modal=True,
                                message_type=Gtk.MessageType.ERROR,
                                buttons=Gtk.ButtonsType.CLOSE, text=title)
        dlg.format_secondary_text(detail)
        dlg.run()
        dlg.destroy()


class FilesApp(Gtk.Application):
    def __init__(self):
        super().__init__(application_id=APP_ID,
                         flags=Gio.ApplicationFlags.HANDLES_COMMAND_LINE)

    def do_startup(self):
        Gtk.Application.do_startup(self)
        if os.path.exists(CSS_PATH):
            try:
                provider = Gtk.CssProvider()
                provider.load_from_path(CSS_PATH)
                Gtk.StyleContext.add_provider_for_screen(
                    Gdk.Screen.get_default(), provider,
                    Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
            except Exception as exc:
                print(f"files: stylesheet not loaded: {exc}", file=sys.stderr)

    def do_command_line(self, command_line):
        args = command_line.get_arguments()[1:]
        self.activate()
        win = self.props.active_window
        if win and args and os.path.isdir(args[0]):
            win.navigate(os.path.abspath(args[0]))
        return 0

    def do_activate(self):
        win = self.props.active_window
        if not win:
            win = FilesWindow(self)
        # show_all() is NOT optional. present() maps the window and leaves
        # every child unshown -- GTK 3 tracks visibility per widget, and the
        # Welcome screen shipped an empty window for exactly this reason.
        win.show_all()
        win.present()


def main() -> int:
    return FilesApp().run(sys.argv)


if __name__ == "__main__":
    raise SystemExit(main())
