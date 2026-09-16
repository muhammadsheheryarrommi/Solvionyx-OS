#!/usr/bin/env python3
"""Solvionyx App Store — a GTK 3 software centre for Solvionyx OS.

WHY A NEW APPLICATION AND NOT A THEMED GNOME SOFTWARE
-----------------------------------------------------
GNOME Software is libadwaita. libadwaita compiles its stylesheet into the
binary and ignores GTK themes entirely, which is recorded in CLAUDE.md's
platform constraints and is not a matter of trying harder. The Aurora
storefront in the design cannot be reached by restyling it; it has to be an
application.

GTK 3, not GTK 4, for the same reason every other Solvionyx app is GTK 3: the
image ships python3-gi with gir1.2-gtk-3.0, and mixing toolkits across the
suite would mean two themes to keep in step.

WHAT IT ACTUALLY DOES
---------------------
Nothing here is a mockup. The catalogue comes from AppStream, installs go
through PackageKit (which raises its own polkit prompt, so the store never
runs as root and never asks for a password itself), and the update count is
the real one from the update manager this image already ships.

EVERY BACKEND CALL RUNS IN A SUBPROCESS, ON A WORKER THREAD.

  * Subprocess, because PackageKitGlib dispatches async completions onto the
    GLib main context that owned its D-Bus connection. Called in-process from
    a GUI that already has a main loop, it never returns -- Control Center
    hung on exactly this (CLAUDE.md, Milestone 5). store_backend.py explains
    it at length.
  * Worker thread, because an install can take minutes and anything on the
    GTK thread freezes the window. Solvy shipped that bug twice.

Results come back through GLib.idle_add, which is the only thread-safe way to
touch a widget from off the main thread.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import threading

import gi
gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
from gi.repository import Gtk, Gdk, GLib, Gio, GdkPixbuf, Pango  # noqa: E402

APP_ID = "com.solviony.SolvionyxStore"
BACKEND = "/usr/lib/solvionyx/solviony-store/store_backend.py"
CSS_PATH = "/usr/share/solvionyx/store/solvionyx-store.css"
BRAND_LOGO = "/usr/share/pixmaps/solvionyx.png"

# Fall back to the checkout when running from a source tree.
_HERE = os.path.dirname(os.path.abspath(__file__))
if not os.path.exists(BACKEND):
    BACKEND = os.path.join(_HERE, "store_backend.py")
if not os.path.exists(CSS_PATH):
    CSS_PATH = os.path.join(_HERE, "solvionyx-store.css")

# labs_panel and labs_client are IMPORTED, not run as a subprocess, and they
# install to a different directory than this script: the app lives in
# /usr/share/solvionyx/store/ while its library modules live in
# /usr/lib/solvionyx/solviony-store/. Python puts only the script's own
# directory on sys.path, so without this the Labs tab raises ImportError on
# every installed machine while working perfectly from a source checkout --
# store_backend.py never revealed this because it is invoked by absolute path.
_LIBDIR = "/usr/lib/solvionyx/solviony-store"
for _candidate in (_LIBDIR, _HERE):
    if os.path.isdir(_candidate) and _candidate not in sys.path:
        sys.path.append(_candidate)


def run_backend(*args: str, timeout: int = 300) -> dict:
    """Call store_backend.py and parse its JSON. Never raises."""
    try:
        out = subprocess.run([sys.executable, BACKEND, *args],
                             capture_output=True, text=True, timeout=timeout)
        return json.loads(out.stdout or "{}")
    except Exception as exc:
        return {"error": str(exc)}


def icon_for(app: dict, size: int = 48) -> Gtk.Widget:
    """An app's icon: AppStream's file if present, the themed icon if the
    package name matches one, else a neutral placeholder. Never nothing --
    a missing icon leaves a ragged hole in a grid of cards."""
    name = app.get("icon") or ""
    for base in ("/usr/share/swcatalog/icons", "/usr/share/app-info/icons"):
        for sub in ("debian-bookworm-main/64x64", "debian-bookworm-main/128x128",
                    "64x64", "128x128"):
            path = os.path.join(base, sub, name) if name else ""
            if path and os.path.exists(path):
                try:
                    pb = GdkPixbuf.Pixbuf.new_from_file_at_size(path, size, size)
                    return Gtk.Image.new_from_pixbuf(pb)
                except Exception:
                    pass

    theme = Gtk.IconTheme.get_default()
    for candidate in (app.get("package", ""), app.get("name", "").lower()):
        if candidate and theme.has_icon(candidate):
            return Gtk.Image.new_from_icon_name(candidate, Gtk.IconSize.DIALOG)

    img = Gtk.Image.new_from_icon_name("application-x-executable",
                                       Gtk.IconSize.DIALOG)
    return img


class AppCard(Gtk.Box):
    """One application: icon, name, summary, and an Install/Open control."""

    def __init__(self, app: dict, on_install, on_details=None):
        super().__init__(orientation=Gtk.Orientation.HORIZONTAL, spacing=14)
        self.app = app
        self.get_style_context().add_class("app-card")
        self.set_margin_bottom(10)

        icon = icon_for(app)
        icon.set_valign(Gtk.Align.CENTER)
        self.pack_start(icon, False, False, 0)

        text = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
        text.set_valign(Gtk.Align.CENTER)

        name = Gtk.Label(label=app.get("name") or app["package"], xalign=0.0)
        name.get_style_context().add_class("app-name")
        name.set_ellipsize(Pango.EllipsizeMode.END)
        text.pack_start(name, False, False, 0)

        summary = Gtk.Label(label=app.get("summary") or "", xalign=0.0)
        summary.get_style_context().add_class("app-summary")
        summary.set_ellipsize(Pango.EllipsizeMode.END)
        summary.set_max_width_chars(46)
        text.pack_start(summary, False, False, 0)
        self.pack_start(text, True, True, 0)

        # A Labs card opens the developer's own listing -- description,
        # screenshots, version, who made it. None of that is in the catalogue
        # summary, so without a detail view it may as well not be published.
        if app.get("labs") and on_details is not None:
            click = Gtk.EventBox()
            click.add(text)
            click.connect("button-press-event",
                          lambda _w, _e, a=app: on_details(a))
            click.set_above_child(False)
            self.remove(text)
            self.pack_start(click, True, True, 0)

        self.button = Gtk.Button()
        self.button.set_valign(Gtk.Align.CENTER)
        self._set_state(app.get("installed", False))
        self.button.connect("clicked", lambda _b: on_install(self))
        self.pack_end(self.button, False, False, 0)

    def _set_state(self, installed: bool):
        self.app["installed"] = installed
        ctx = self.button.get_style_context()
        for cls in ("install-button", "installed-button"):
            ctx.remove_class(cls)

        # A paid Labs app the account does not own shows its PRICE, not
        # "Install". A button that says Install and then asks for money is a
        # worse experience than one that was honest to begin with.
        if self.app.get("labs") and self.app.get("labs_paid") \
                and not self.app.get("labs_owned"):
            self.button.set_label(self.app.get("labs_price", "Buy"))
            self.button.set_sensitive(True)
            ctx.add_class("install-button")
            return

        if self.app.get("labs") and not installed:
            self.button.set_label("Get")
            self.button.set_sensitive(True)
            ctx.add_class("install-button")
            return

        if installed:
            self.button.set_label("Installed")
            self.button.set_sensitive(False)
            ctx.add_class("installed-button")
        else:
            self.button.set_label("Install")
            self.button.set_sensitive(True)
            ctx.add_class("install-button")

    def set_busy(self, text: str):
        self.button.set_label(text)
        self.button.set_sensitive(False)


class StoreWindow(Gtk.ApplicationWindow):
    def __init__(self, app):
        super().__init__(application=app, title="Solvionyx App Store")
        self.set_default_size(1180, 760)
        self.set_icon_name("solvionyx-store")
        self._catalog = {}

        root = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=0)
        self.add(root)
        root.pack_start(self._build_sidebar(), False, False, 0)

        right = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
        right.pack_start(self._build_search_bar(), False, False, 0)

        self.stack = Gtk.Stack()
        self.stack.set_transition_type(Gtk.StackTransitionType.CROSSFADE)
        self.stack.set_transition_duration(140)
        right.pack_start(self.stack, True, True, 0)
        root.pack_start(right, True, True, 0)

        self.status = Gtk.Label(label="Loading catalogue…", xalign=0.0)
        self.status.get_style_context().add_class("status-line")
        right.pack_end(self.status, False, False, 0)

        self._page_boxes = {}
        for key in ("home", "category", "search", "installed", "updates",
                    "labs", "labs-detail"):
            box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
            scroller = Gtk.ScrolledWindow()
            scroller.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
            scroller.add(box)
            self.stack.add_named(scroller, key)
            self._page_boxes[key] = box

        # Loading the catalogue means several subprocess calls; doing it before
        # the window is shown would present a frozen grey rectangle.
        GLib.idle_add(self._load_catalog)

    # -- chrome ------------------------------------------------------------

    def _build_sidebar(self) -> Gtk.Widget:
        side = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
        side.get_style_context().add_class("store-sidebar")
        side.set_size_request(232, -1)

        brand = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
        brand.get_style_context().add_class("store-brand")
        if os.path.exists(BRAND_LOGO):
            try:
                pb = GdkPixbuf.Pixbuf.new_from_file_at_size(BRAND_LOGO, 36, 36)
                brand.pack_start(Gtk.Image.new_from_pixbuf(pb), False, False, 0)
            except Exception:
                pass
        words = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
        title = Gtk.Label(label="Solvionyx OS", xalign=0.0)
        title.get_style_context().add_class("brand-title")
        sub = Gtk.Label(label="A P P   S T O R E", xalign=0.0)
        sub.get_style_context().add_class("brand-sub")
        words.pack_start(title, False, False, 0)
        words.pack_start(sub, False, False, 0)
        brand.pack_start(words, False, False, 0)
        side.pack_start(brand, False, False, 0)

        self._nav_buttons = {}
        for label, icon, key in (
            ("Home", "go-home-symbolic", "home"),
            ("Categories", "view-grid-symbolic", "categories"),
            ("Solviony Labs", "starred-symbolic", "labs"),
            ("Installed", "object-select-symbolic", "installed"),
            ("Updates", "software-update-available-symbolic", "updates"),
        ):
            btn = Gtk.Button()
            btn.get_style_context().add_class("nav-item")
            row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
            row.pack_start(Gtk.Image.new_from_icon_name(icon, Gtk.IconSize.MENU),
                           False, False, 0)
            row.pack_start(Gtk.Label(label=label, xalign=0.0), True, True, 0)
            badge = Gtk.Label(label="")
            badge.get_style_context().add_class("nav-badge")
            badge.set_no_show_all(True)
            row.pack_end(badge, False, False, 0)
            btn.add(row)
            btn.connect("clicked", self._on_nav, key)
            side.pack_start(btn, False, False, 0)
            self._nav_buttons[key] = (btn, badge)

        side.pack_end(self._build_sidebar_footer(), False, False, 0)
        return side

    def _build_sidebar_footer(self) -> Gtk.Widget:
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
        box.get_style_context().add_class("sidebar-footer")
        line = Gtk.Label(label="PEOPLE  TECHNOLOGY", xalign=0.0)
        line.get_style_context().add_class("footer-line")
        line2 = Gtk.Label(label="A BRIGHTER TOMORROW", xalign=0.0)
        line2.get_style_context().add_class("footer-line")
        box.pack_start(line, False, False, 0)
        box.pack_start(line2, False, False, 0)
        return box

    def _build_search_bar(self) -> Gtk.Widget:
        bar = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
        bar.get_style_context().add_class("store-topbar")

        self.search = Gtk.SearchEntry()
        self.search.set_placeholder_text(
            "Search for apps, games, extensions, and more…")
        self.search.get_style_context().add_class("store-search")
        # "activate", not "search-changed": search shells out to apt-cache and
        # appstreamcli, and firing that on every keystroke would spawn a
        # subprocess per character.
        self.search.connect("activate", self._on_search)
        bar.pack_start(self.search, True, True, 0)
        return bar

    # -- data --------------------------------------------------------------

    def _work(self, fn, done):
        """Run fn() off the GTK thread and hand the result to done() on it."""
        def worker():
            result = fn()
            GLib.idle_add(done, result)
        threading.Thread(target=worker, daemon=True).start()

    def _load_catalog(self):
        self.status.set_text("Loading catalogue…")
        self._work(lambda: run_backend("catalog"), self._catalog_ready)
        return False

    def _catalog_ready(self, data: dict):
        if data.get("error"):
            self.status.set_text(f"Could not load the catalogue: {data['error']}")
            return False
        self._catalog = data
        count = data.get("updates", 0)
        btn, badge = self._nav_buttons["updates"]
        if count:
            badge.set_text(str(count))
            badge.show()
        self._render_home()
        self.status.set_text("Ready")
        return False

    # -- pages -------------------------------------------------------------

    def _clear(self, key: str) -> Gtk.Box:
        box = self._page_boxes[key]
        for child in box.get_children():
            box.remove(child)
        return box

    def _heading(self, box, text, cls="section-heading"):
        lbl = Gtk.Label(label=text, xalign=0.0)
        lbl.get_style_context().add_class(cls)
        box.pack_start(lbl, False, False, 0)

    def _render_home(self):
        box = self._clear("home")

        hero = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
        hero.get_style_context().add_class("store-hero")
        t = Gtk.Label(label="Discover a Brighter Desktop", xalign=0.0)
        t.get_style_context().add_class("hero-title")
        s = Gtk.Label(
            label="Apps, tools and experiences for a faster, smarter and more "
                  "open tomorrow.", xalign=0.0)
        s.get_style_context().add_class("hero-sub")
        hero.pack_start(t, False, False, 0)
        hero.pack_start(s, False, False, 0)
        box.pack_start(hero, False, False, 0)

        self._heading(box, "Browse Categories")
        grid = Gtk.FlowBox()
        grid.set_selection_mode(Gtk.SelectionMode.NONE)
        grid.set_max_children_per_line(4)
        grid.set_homogeneous(True)
        grid.get_style_context().add_class("category-grid")
        for cat in self._catalog.get("categories", []):
            btn = Gtk.Button()
            btn.get_style_context().add_class("category-tile")
            inner = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
            lbl = Gtk.Label(label=cat["name"])
            lbl.get_style_context().add_class("category-name")
            inner.pack_start(lbl, False, False, 0)
            btn.add(inner)
            btn.connect("clicked", self._on_category, cat["key"], cat["name"])
            child = Gtk.FlowBoxChild()
            child.set_can_focus(False)      # otherwise every tile is two tab stops
            child.add(btn)
            grid.add(child)
        box.pack_start(grid, False, False, 0)

        self._heading(box, "Featured Apps")
        for app in self._catalog.get("featured", []):
            box.pack_start(
                AppCard(app, self._on_install,
                        on_details=self._on_labs_details if app.get("labs") else None),
                False, False, 0)

        self._heading(box, "Featured Collections")
        for col in self._catalog.get("collections", []):
            row = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
            row.get_style_context().add_class("collection-row")
            n = Gtk.Label(label=col["name"], xalign=0.0)
            n.get_style_context().add_class("collection-name")
            d = Gtk.Label(label=col["summary"], xalign=0.0)
            d.get_style_context().add_class("collection-sub")
            row.pack_start(n, False, False, 0)
            row.pack_start(d, False, False, 0)
            box.pack_start(row, False, False, 0)

        box.show_all()
        self.stack.set_visible_child_name("home")

    def _render_apps(self, key: str, title: str, apps: list, empty: str):
        box = self._clear(key)
        self._heading(box, title, "page-heading")
        if not apps:
            lbl = Gtk.Label(label=empty, xalign=0.0)
            lbl.get_style_context().add_class("app-summary")
            box.pack_start(lbl, False, False, 0)
        for app in apps:
            box.pack_start(
                AppCard(app, self._on_install,
                        on_details=self._on_labs_details if app.get("labs") else None),
                False, False, 0)
        box.show_all()
        self.stack.set_visible_child_name(key)

    # -- actions -----------------------------------------------------------

    def _on_nav(self, _btn, key):
        if key == "home":
            self._render_home()
        elif key == "categories":
            self._render_home()
        elif key == "labs":
            self.status.set_text("Loading Solviony Labs…")
            self._work(self._load_labs, self._labs_ready)
        elif key == "installed":
            self.status.set_text("Reading installed applications…")
            self._work(lambda: run_backend("installed"),
                       lambda d: (self._render_apps(
                           "installed", "Installed",
                           d.get("apps", []),
                           "Nothing with app metadata is installed yet."),
                           self.status.set_text("Ready"), False)[-1])
        elif key == "updates":
            self.status.set_text("Checking for updates…")
            self._work(lambda: run_backend("updates", timeout=300),
                       self._updates_ready)

    def _load_labs(self):
        """Worker thread: Labs is entirely network."""
        try:
            import labs_panel
            return labs_panel.load_catalog()
        except Exception as exc:  # noqa: BLE001
            return {"apps": [], "signed_in": False, "error": str(exc)}

    def _labs_ready(self, data):
        if data.get("error"):
            self._render_apps("labs", "Solviony Labs", [],
                              f"Solviony Labs is unavailable: {data['error']}")
            self.status.set_text("Ready")
            return False

        empty = ("Nothing is published in Solviony Labs yet."
                 if data.get("signed_in") else
                 "Sign in with Solviony ID to see what you own and install apps.")
        self._render_apps("labs", "Solviony Labs", data.get("apps", []), empty)
        self.status.set_text("Ready")
        return False

    def _on_labs_details(self, app):
        """Open a Labs app's own page. Detail is a second request -- the
        catalogue summary carries no description, developer or screenshots."""
        self.status.set_text(f"Loading {app.get('name', 'app')}…")

        def worker():
            import labs_panel
            return labs_panel.load_detail(app.get("labs_id"))

        self._work(worker, self._render_labs_detail)

    def _render_labs_detail(self, d):
        box = self._clear("labs-detail")

        back = Gtk.Button(label="‹  Solviony Labs")
        back.get_style_context().add_class("nav-item")
        back.set_halign(Gtk.Align.START)
        back.connect("clicked", lambda _b: self._on_nav(None, "labs"))
        box.pack_start(back, False, False, 0)

        if d.get("error"):
            self._heading(box, "Solviony Labs", "page-heading")
            lbl = Gtk.Label(label=d["error"], xalign=0.0)
            lbl.get_style_context().add_class("app-summary")
            box.pack_start(lbl, False, False, 0)
            box.show_all()
            self.stack.set_visible_child_name("labs-detail")
            self.status.set_text("Ready")
            return False

        header = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=14)
        if d.get("icon") and os.path.exists(d["icon"]):
            try:
                pb = GdkPixbuf.Pixbuf.new_from_file_at_size(d["icon"], 64, 64)
                header.pack_start(Gtk.Image.new_from_pixbuf(pb), False, False, 0)
            except Exception:
                pass
        words = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
        title = Gtk.Label(label=d["title"], xalign=0.0)
        title.get_style_context().add_class("page-heading")
        words.pack_start(title, False, False, 0)
        if d.get("tagline"):
            tag = Gtk.Label(label=d["tagline"], xalign=0.0)
            tag.get_style_context().add_class("app-summary")
            words.pack_start(tag, False, False, 0)
        header.pack_start(words, True, True, 0)
        box.pack_start(header, False, False, 0)

        facts = [("Developer", d.get("developer")),
                 ("Version", d.get("version")),
                 ("Category", d.get("category")),
                 ("Price", d.get("price")),
                 ("Installs", str(d.get("downloads", 0)))]
        grid = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
        for label, value in facts:
            if not value:
                continue
            row = Gtk.Label(label=f"{label}:  {value}", xalign=0.0)
            row.get_style_context().add_class("app-summary")
            grid.pack_start(row, False, False, 0)
        box.pack_start(grid, False, False, 0)

        if d.get("description"):
            self._heading(box, "About")
            body = Gtk.Label(label=d["description"], xalign=0.0)
            body.get_style_context().add_class("app-summary")
            body.set_line_wrap(True)
            body.set_max_width_chars(72)
            box.pack_start(body, False, False, 0)

        if d.get("developer_site"):
            link = Gtk.Button(label="Developer website")
            link.get_style_context().add_class("install-button")
            link.set_halign(Gtk.Align.START)
            link.connect("clicked", lambda _b, u=d["developer_site"]:
                         Gio.AppInfo.launch_default_for_uri(u, None))
            box.pack_start(link, False, False, 0)

        box.show_all()
        self.stack.set_visible_child_name("labs-detail")
        self.status.set_text("Ready")
        return False

    def _on_labs_get(self, card):
        """Buy, download, or open a Labs app. All of it is network, so none of
        it happens on the GTK thread."""
        import labs_panel
        card.set_busy("Working…")
        self.status.set_text(f"Getting {card.app['name']}…")

        def done(result):
            outcome = result.get("outcome")
            self.status.set_text(result.get("message", "Ready"))
            if outcome in ("purchase", "opened") and result.get("url"):
                try:
                    Gio.AppInfo.launch_default_for_uri(result["url"], None)
                except Exception as exc:  # noqa: BLE001
                    self.status.set_text(f"Could not open the link: {exc}")
            if outcome == "installed":
                card._set_state(True)
            else:
                # Put the button back the way it was, whatever happened --
                # a card stuck on "Working…" looks like the app hung.
                card._set_state(card.app.get("installed", False))
            return False

        self._work(lambda: labs_panel.acquire(card.app),
                   lambda r: done(r))

    def _updates_ready(self, data):
        updates = data.get("updates", [])
        apps = [{"package": u.get("package_id", "").split(";")[0] or "update",
                 "name": u.get("package_id", "").split(";")[0] or "update",
                 "summary": u.get("summary", ""), "icon": "",
                 "installed": False, "available": True}
                for u in updates]
        self._render_apps("updates", "Updates", apps,
                          "Everything is up to date.")
        self.status.set_text("Ready")
        return False

    def _on_category(self, _btn, key, name):
        self.status.set_text(f"Loading {name}…")
        self._work(lambda: run_backend("category", key),
                   lambda d: (self._render_apps(
                       "category", name, d.get("apps", []),
                       "Nothing in this category yet."),
                       self.status.set_text("Ready"), False)[-1])

    def _on_search(self, entry):
        term = entry.get_text().strip()
        if not term:
            return
        self.status.set_text(f"Searching for “{term}”…")
        self._work(lambda: run_backend("search", term),
                   lambda d: (self._render_apps(
                       "search", f"Results for “{term}”", d.get("apps", []),
                       "Nothing matched that search."),
                       self.status.set_text("Ready"), False)[-1])

    def _on_install(self, card: AppCard):
        # Labs apps are not in any apt repository, so PackageKit has nothing
        # to install by name. They go through the Labs download flow instead.
        if card.app.get("labs"):
            self._on_labs_get(card)
            return

        pkg = card.app["package"]
        card.set_busy("Installing…")
        self.status.set_text(
            f"Installing {card.app.get('name') or pkg}. "
            "You may be asked for your password.")

        def done(result):
            if result.get("ok"):
                card._set_state(True)
                self.status.set_text(f"{card.app.get('name') or pkg} installed.")
            else:
                card._set_state(False)
                # The real reason, not a generic failure: "could not install"
                # tells nobody whether it was a network problem, a missing
                # package or a cancelled password prompt.
                detail = (result.get("output") or "").strip().splitlines()
                self.status.set_text(
                    f"Could not install {pkg}: "
                    + (detail[-1] if detail else "unknown error"))
            return False

        self._work(lambda: run_backend("install", pkg, timeout=1800), done)


class StoreApp(Gtk.Application):
    def __init__(self):
        super().__init__(application_id=APP_ID,
                         flags=Gio.ApplicationFlags.FLAGS_NONE)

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
                print(f"store: stylesheet not loaded: {exc}", file=sys.stderr)

    def do_activate(self):
        win = self.props.active_window
        if not win:
            win = StoreWindow(self)
        # show_all() is NOT optional. present() maps the window and leaves
        # every child unshown -- GTK 3 tracks visibility per widget. The
        # Welcome screen shipped an empty window for exactly this reason.
        win.show_all()
        win.present()


def main() -> int:
    return StoreApp().run(sys.argv)


if __name__ == "__main__":
    raise SystemExit(main())
