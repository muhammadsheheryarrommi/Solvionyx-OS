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
import cairo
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

    # A Labs icon is a LOCAL PATH already downloaded by labs_panel, not an
    # AppStream basename -- use it directly rather than hunting for it in
    # Debian's catalogue directories, where it will never be.
    if name.startswith("/") and os.path.exists(name):
        try:
            pb = GdkPixbuf.Pixbuf.new_from_file_at_size(name, size, size)
            return Gtk.Image.new_from_pixbuf(pb)
        except Exception:
            pass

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

    # A Labs app with no published icon gets the Solviony mark rather than a
    # generic cog. It is a Solviony-distributed application, and a cog reads
    # as "system utility", which is what the Labs page looked like.
    if app.get("labs"):
        for path in ("/usr/share/icons/hicolor/64x64/apps/solvionyx-store.png",
                     "/usr/share/icons/hicolor/64x64/apps/solviony-cloud.png"):
            if os.path.exists(path):
                try:
                    pb = GdkPixbuf.Pixbuf.new_from_file_at_size(path, size, size)
                    return Gtk.Image.new_from_pixbuf(pb)
                except Exception:
                    continue

    img = Gtk.Image.new_from_icon_name("application-x-executable",
                                       Gtk.IconSize.DIALOG)
    return img


def run_cmd_detached(argv):
    """Launch something and do not wait for it. Fixed argv, never a shell."""
    try:
        subprocess.Popen(argv, start_new_session=True)
    except Exception as exc:  # noqa: BLE001 -- a missing tool is not fatal here
        print(f"could not launch {argv[0]}: {exc}", file=sys.stderr)


class ColourChip(Gtk.DrawingArea):
    """A rounded coloured square, used behind category and collection rows.

    Drawn rather than styled: GTK CSS can round a widget, but a plain filled
    rounded square per category is less code here than eight style classes
    whose only difference is one colour the backend already supplies.
    """

    def __init__(self, colour: str, size: int = 32):
        super().__init__()
        self._rgba = Gdk.RGBA()
        if not self._rgba.parse(colour):
            self._rgba.parse("#2F8FE0")
        self.set_size_request(size, size)
        self.connect("draw", self._draw)

    def _draw(self, _widget, cr):
        width, height = self.get_allocated_width(), self.get_allocated_height()
        radius = min(width, height) * 0.28
        cr.set_source_rgba(self._rgba.red, self._rgba.green,
                           self._rgba.blue, 0.16)
        _rounded(cr, 0, 0, width, height, radius)
        cr.fill()
        inset = min(width, height) * 0.28
        cr.set_source_rgba(self._rgba.red, self._rgba.green, self._rgba.blue, 1.0)
        _rounded(cr, inset, inset, width - 2 * inset, height - 2 * inset,
                 radius * 0.5)
        cr.fill()


def _rounded(cr, x, y, w, h, r):
    import math
    cr.new_sub_path()
    cr.arc(x + w - r, y + r, r, -math.pi / 2, 0)
    cr.arc(x + w - r, y + h - r, r, 0, math.pi / 2)
    cr.arc(x + r, y + h - r, r, math.pi / 2, math.pi)
    cr.arc(x + r, y + r, r, math.pi, 3 * math.pi / 2)
    cr.close_path()


class HeroBanner(Gtk.EventBox):
    """The banner. Paints a wallpaper with a dark scrim under its children.

    THE SCALED IMAGE IS CACHED PER SIZE. Rescaling a ~2 MB PNG on every draw
    is what made the Control Center's hero expensive enough to matter on a
    machine with no GPU -- measured at 3.3 ms per repaint versus 0.1 ms
    cached. GTK redraws far more often than it resizes.
    """

    def __init__(self, image_paths):
        super().__init__()
        self._pixbuf = None
        self._cache = None
        self._cache_size = (0, 0)
        for path in image_paths:
            if path and os.path.exists(path):
                try:
                    self._pixbuf = GdkPixbuf.Pixbuf.new_from_file(path)
                    break
                except Exception:
                    continue
        self.connect("draw", self._draw)

    def _draw(self, _widget, cr):
        width = self.get_allocated_width()
        height = self.get_allocated_height()
        if width <= 0 or height <= 0:
            return False

        radius = 18
        cr.save()
        _rounded(cr, 0, 0, width, height, radius)
        cr.clip()

        if self._pixbuf is not None:
            if self._cache is None or self._cache_size != (width, height):
                scale = max(width / self._pixbuf.get_width(),
                            height / self._pixbuf.get_height())
                self._cache = self._pixbuf.scale_simple(
                    max(1, int(self._pixbuf.get_width() * scale)),
                    max(1, int(self._pixbuf.get_height() * scale)),
                    GdkPixbuf.InterpType.BILINEAR)
                self._cache_size = (width, height)
            Gdk.cairo_set_source_pixbuf(
                cr, self._cache,
                -(self._cache.get_width() - width) / 2,
                -(self._cache.get_height() - height) / 3)
            cr.paint()
            # Without a scrim the white hero text is unreadable on a bright
            # wallpaper, and the wallpaper is user-replaceable.
            cr.set_source_rgba(0.02, 0.10, 0.20, 0.55)
            cr.paint()
        else:
            gradient = cairo.LinearGradient(0, 0, width, height)
            gradient.add_color_stop_rgb(0.0, 0.05, 0.18, 0.32)
            gradient.add_color_stop_rgb(1.0, 0.11, 0.50, 0.82)
            cr.set_source(gradient)
            cr.paint()
        cr.restore()
        return False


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
            # UNPARENT BEFORE REPARENTING. GTK refuses to add a widget that
            # already has a parent, so calling click.add(text) first silently
            # failed, leaving an empty EventBox -- and the self.remove(text)
            # that followed then deleted the name and summary from the card
            # altogether. The Labs page rendered an icon, a Get button, and
            # nothing else.
            self.remove(text)
            click = Gtk.EventBox()
            click.add(text)
            click.connect("button-press-event",
                          lambda _w, _e, a=app: on_details(a))
            click.set_above_child(False)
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
    """Aurora layout: a white section rail, a hero, category tiles, featured
    apps, and a right-hand rail of updates and collections.

    The data behind it is unchanged -- store_backend.py already returned
    exactly these shapes (8 categories with colours, featured apps,
    collections, an update count); the previous window simply showed a
    fraction of them in one column.
    """

    NAV = [
        ("home",      "Home"),
        ("all",       "All Apps"),
        ("categories", "Categories"),
        ("featured",  "Featured"),
        ("top",       "Top Rated"),
        ("new",       "New & Updated"),
        (None, None),                       # divider
        ("installed", "Installed"),
        ("updates",   "Updates"),
        ("labs",      "Solviony Labs"),
        (None, None),
        ("settings",  "Settings"),
        ("about",     "About"),
    ]

    HERO_IMAGES = [
        "/usr/share/backgrounds/solvionyx/aurora/aurora-planetary-lake.png",
        "/usr/share/backgrounds/solvionyx/aurora/aurora-waves.png",
    ]

    def __init__(self, app):
        super().__init__(application=app, title="Solvionyx App Store")
        self.set_default_size(1280, 840)
        self.set_size_request(1040, 680)
        self._catalog = {}

        root = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=0)
        root.get_style_context().add_class("store-root")
        self.add(root)

        root.pack_start(self._build_sidebar(), False, False, 0)

        right = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
        right.pack_start(self._build_search_bar(), False, False, 0)

        body = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=16)
        body.set_margin_start(18)
        body.set_margin_end(18)
        body.set_margin_bottom(10)

        self.stack = Gtk.Stack()
        self.stack.set_transition_type(Gtk.StackTransitionType.CROSSFADE)
        self.stack.set_transition_duration(130)
        self._page_boxes = {}
        for key in ("home", "category", "search", "installed", "updates",
                    "labs", "labs-detail", "generic"):
            box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
            scroller = Gtk.ScrolledWindow()
            scroller.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
            scroller.add(box)
            self.stack.add_named(scroller, key)
            self._page_boxes[key] = box
        body.pack_start(self.stack, True, True, 0)

        body.pack_start(self._build_rail(), False, False, 0)
        right.pack_start(body, True, True, 0)

        self.status = Gtk.Label(label="Loading…", xalign=0.0)
        self.status.get_style_context().add_class("status-line")
        self.status.set_margin_start(20)
        self.status.set_margin_bottom(6)
        right.pack_end(self.status, False, False, 0)

        root.pack_start(right, True, True, 0)

        # The catalogue is several subprocess calls; do it after the window is
        # on screen so the user sees the shell immediately rather than a gap.
        GLib.idle_add(self._load_catalog)

    # -- chrome ---------------------------------------------------------------

    def _build_sidebar(self) -> Gtk.Widget:
        side = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
        side.get_style_context().add_class("store-sidebar")
        side.set_size_request(240, -1)

        brand = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=11)
        brand.set_margin_top(18)
        brand.set_margin_start(16)
        brand.set_margin_end(16)
        brand.set_margin_bottom(16)
        for path in ("/usr/share/icons/hicolor/64x64/apps/solvionyx-store.png",
                     BRAND_LOGO):
            if os.path.exists(path):
                try:
                    pb = GdkPixbuf.Pixbuf.new_from_file_at_size(path, 42, 42)
                    brand.pack_start(Gtk.Image.new_from_pixbuf(pb), False, False, 0)
                    break
                except Exception:
                    continue
        words = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
        for text, cls in (("Solvionyx OS", "brand-title"),
                          ("A P P   S T O R E", "brand-sub"),
                          ("A U R O R A", "brand-tag")):
            lbl = Gtk.Label(label=text, xalign=0.0)
            lbl.get_style_context().add_class(cls)
            words.pack_start(lbl, False, False, 0)
        brand.pack_start(words, True, True, 0)
        side.pack_start(brand, False, False, 0)

        self._nav_buttons = {}
        for key, label in self.NAV:
            if key is None:
                rule = Gtk.Box()
                rule.get_style_context().add_class("nav-divider")
                rule.set_margin_top(8)
                rule.set_margin_bottom(8)
                rule.set_margin_start(16)
                rule.set_margin_end(16)
                side.pack_start(rule, False, False, 0)
                continue

            btn = Gtk.Button()
            btn.get_style_context().add_class("nav-item")
            btn.set_relief(Gtk.ReliefStyle.NONE)
            row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
            row.pack_start(Gtk.Label(label=label, xalign=0.0), True, True, 0)
            badge = Gtk.Label(label="")
            badge.get_style_context().add_class("nav-badge")
            badge.set_no_show_all(True)
            row.pack_end(badge, False, False, 0)
            btn.add(row)
            btn.set_margin_start(10)
            btn.set_margin_end(10)
            btn.connect("clicked", self._on_nav, key)
            side.pack_start(btn, False, False, 0)
            self._nav_buttons[key] = (btn, badge)

        side.pack_end(self._build_sidebar_footer(), False, False, 0)
        return side

    def _build_sidebar_footer(self) -> Gtk.Widget:
        box = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=9)
        box.set_margin_start(16)
        box.set_margin_end(16)
        box.set_margin_bottom(18)

        rule = Gtk.Box()
        rule.get_style_context().add_class("sidebar-rule")
        rule.set_size_request(3, -1)
        box.pack_start(rule, False, False, 0)

        words = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=1)
        for line in ("P E O P L E", "T E C H N O L O G Y",
                     "A   B R I G H T E R   T O M O R R O W"):
            lbl = Gtk.Label(label=line, xalign=0.0)
            lbl.get_style_context().add_class("sidebar-motto")
            words.pack_start(lbl, False, False, 0)
        box.pack_start(words, True, True, 0)
        return box

    def _build_search_bar(self) -> Gtk.Widget:
        bar = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
        bar.set_margin_top(16)
        bar.set_margin_start(18)
        bar.set_margin_end(18)
        bar.set_margin_bottom(12)

        self.search = Gtk.SearchEntry()
        self.search.get_style_context().add_class("store-search")
        self.search.set_placeholder_text(
            "Search for apps, games, extensions, and more…")
        self.search.connect("activate", self._on_search)
        bar.pack_start(self.search, True, True, 0)
        return bar

    # -- home -----------------------------------------------------------------

    def _render_home(self):
        box = self._clear("home")
        box.pack_start(self._build_hero(), False, False, 0)

        box.pack_start(self._section_header("Browse Categories", "categories"),
                       False, False, 0)
        box.pack_start(self._build_category_row(), False, False, 0)

        box.pack_start(self._section_header("Featured Apps", "featured"),
                       False, False, 0)
        box.pack_start(self._build_featured_grid(), False, False, 0)

        box.show_all()
        self.stack.set_visible_child_name("home")
        self._mark_active("home")

    def _section_header(self, title: str, nav_key: str) -> Gtk.Widget:
        row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        row.set_margin_top(18)
        row.set_margin_bottom(10)
        lbl = Gtk.Label(label=title, xalign=0.0)
        lbl.get_style_context().add_class("section-heading")
        row.pack_start(lbl, True, True, 0)
        more = Gtk.Button(label="View All  →")
        more.get_style_context().add_class("view-all")
        more.set_relief(Gtk.ReliefStyle.NONE)
        more.connect("clicked", self._on_nav, nav_key)
        row.pack_end(more, False, False, 0)
        return row

    def _build_hero(self) -> Gtk.Widget:
        hero = HeroBanner(self.HERO_IMAGES)
        hero.set_size_request(-1, 210)

        outer = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=20)
        outer.set_margin_start(30)
        outer.set_margin_end(26)
        outer.set_margin_top(24)
        outer.set_margin_bottom(24)

        left = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=5)
        left.set_valign(Gtk.Align.CENTER)
        t1 = Gtk.Label(label="Discover a", xalign=0.0)
        t1.get_style_context().add_class("hero-title")
        t2 = Gtk.Label(label="Brighter Desktop", xalign=0.0)
        t2.get_style_context().add_class("hero-accent")
        sub = Gtk.Label(
            label="Apps, tools and experiences for a faster,\nsmarter and more open tomorrow.",
            xalign=0.0)
        sub.get_style_context().add_class("hero-sub")
        left.pack_start(t1, False, False, 0)
        left.pack_start(t2, False, False, 0)
        left.pack_start(sub, False, False, 0)

        explore = Gtk.Button(label="Explore Apps  →")
        explore.get_style_context().add_class("hero-button")
        explore.set_halign(Gtk.Align.START)
        explore.set_margin_top(10)
        explore.connect("clicked", self._on_nav, "all")
        left.pack_start(explore, False, False, 0)
        outer.pack_start(left, True, True, 0)

        right = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
        right.set_valign(Gtk.Align.CENTER)
        name = Gtk.Label(label="Solvionyx OS", xalign=1.0)
        name.get_style_context().add_class("hero-osname")
        aurora = Gtk.Label(label="A U R O R A", xalign=1.0)
        aurora.get_style_context().add_class("hero-osaurora")
        right.pack_start(name, False, False, 0)
        right.pack_start(aurora, False, False, 0)
        for word in ("Create", "Connect", "Accelerate"):
            lbl = Gtk.Label(label=word, xalign=1.0)
            lbl.get_style_context().add_class("hero-word")
            right.pack_start(lbl, False, False, 0)
        outer.pack_end(right, False, False, 0)

        hero.add(outer)
        hero.set_margin_top(4)
        return hero

    def _build_category_row(self) -> Gtk.Widget:
        row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
        row.set_homogeneous(True)
        for cat in (self._catalog.get("categories") or []):
            btn = Gtk.Button()
            btn.get_style_context().add_class("cat-tile")
            btn.set_relief(Gtk.ReliefStyle.NONE)
            inner = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=7)
            chip = ColourChip(cat.get("color") or "#2F8FE0", 34)
            chip.set_halign(Gtk.Align.CENTER)
            inner.pack_start(chip, False, False, 0)
            name = Gtk.Label(label=cat.get("name", ""))
            name.get_style_context().add_class("cat-name")
            name.set_ellipsize(Pango.EllipsizeMode.END)
            inner.pack_start(name, False, False, 0)
            btn.add(inner)
            btn.connect("clicked", self._on_category, cat.get("key"), cat.get("name"))
            row.pack_start(btn, True, True, 0)
        return row

    def _build_featured_grid(self) -> Gtk.Widget:
        grid = Gtk.Grid()
        grid.set_column_spacing(12)
        grid.set_row_spacing(10)
        grid.set_column_homogeneous(True)
        apps = (self._catalog.get("featured") or [])[:6]
        for index, app in enumerate(apps):
            card = AppCard(app, self._on_install)
            card.get_style_context().add_class("card")
            grid.attach(card, index % 2, index // 2, 1, 1)
        return grid

    # -- right rail -----------------------------------------------------------

    def _build_rail(self) -> Gtk.Widget:
        rail = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=14)
        rail.set_size_request(300, -1)
        rail.set_margin_top(4)

        updates = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=7)
        updates.get_style_context().add_class("rail-card")
        for m in ("set_margin_top", "set_margin_bottom",
                  "set_margin_start", "set_margin_end"):
            getattr(updates, m)(14)
        head = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
        head.pack_start(ColourChip("#2F8FE0", 30), False, False, 0)
        title = Gtk.Label(label="System Updates", xalign=0.0)
        title.get_style_context().add_class("rail-title")
        head.pack_start(title, True, True, 0)
        self.railUpdateCount = Gtk.Label(label="—")
        self.railUpdateCount.get_style_context().add_class("rail-count")
        head.pack_end(self.railUpdateCount, False, False, 0)
        updates.pack_start(head, False, False, 0)

        self.railUpdateText = Gtk.Label(label="Checking…", xalign=0.0)
        self.railUpdateText.get_style_context().add_class("rail-sub")
        self.railUpdateText.set_line_wrap(True)
        updates.pack_start(self.railUpdateText, False, False, 0)

        view = Gtk.Button(label="View Updates")
        view.get_style_context().add_class("install-button")
        view.connect("clicked", self._on_nav, "updates")
        updates.pack_start(view, False, False, 0)
        rail.pack_start(updates, False, False, 0)

        collections = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        collections.get_style_context().add_class("rail-card")
        for m in ("set_margin_top", "set_margin_bottom",
                  "set_margin_start", "set_margin_end"):
            getattr(collections, m)(14)
        ctitle = Gtk.Label(label="Featured Collections", xalign=0.0)
        ctitle.get_style_context().add_class("rail-title")
        collections.pack_start(ctitle, False, False, 0)
        self.railCollections = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        collections.pack_start(self.railCollections, False, False, 0)
        rail.pack_start(collections, False, False, 0)

        return rail

    def _fill_rail(self):
        count = self._catalog.get("updates", 0) or 0
        self.railUpdateCount.set_text(str(count))
        self.railUpdateText.set_text(
            f"{count} update{'' if count == 1 else 's'} available. "
            "Keep your system secure and up to date."
            if count else "Your system is up to date.")

        for child in self.railCollections.get_children():
            self.railCollections.remove(child)
        # Colours cycle rather than being stored per collection: the backend
        # does not carry one, and inventing a field to hold decoration would
        # push presentation into the data layer.
        palette = ["#7C5CFF", "#E0559A", "#2F8FE0", "#8B5CF6", "#16A34A"]
        for index, coll in enumerate(self._catalog.get("collections") or []):
            btn = Gtk.Button()
            btn.get_style_context().add_class("collection-row")
            btn.set_relief(Gtk.ReliefStyle.NONE)
            row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
            row.pack_start(ColourChip(palette[index % len(palette)], 28),
                           False, False, 0)
            words = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=1)
            name = Gtk.Label(label=coll.get("name", ""), xalign=0.0)
            name.get_style_context().add_class("rail-title")
            summary = Gtk.Label(label=coll.get("summary", ""), xalign=0.0)
            summary.get_style_context().add_class("rail-sub")
            summary.set_ellipsize(Pango.EllipsizeMode.END)
            words.pack_start(name, False, False, 0)
            words.pack_start(summary, False, False, 0)
            row.pack_start(words, True, True, 0)
            btn.add(row)
            btn.connect("clicked", self._on_collection, coll)
            self.railCollections.pack_start(btn, False, False, 0)
        self.railCollections.show_all()

    def _on_collection(self, _btn, coll):
        """A collection is a named list of packages; show them as a page."""
        wanted = set(coll.get("packages") or [])
        apps = [a for a in (self._catalog.get("featured") or [])
                if a.get("package") in wanted]
        missing = wanted - {a.get("package") for a in apps}
        # The backend's featured list will not contain every package a
        # collection names. Show a row for the rest rather than dropping them.
        for pkg in sorted(missing):
            apps.append({"package": pkg, "name": pkg, "summary": "",
                         "icon": "", "installed": False, "available": True})
        self._render_apps("generic", coll.get("name", "Collection"), apps,
                          "Nothing in this collection is available.")
        self._mark_active(None)

    # -- navigation -----------------------------------------------------------

    def _mark_active(self, key):
        for name, (btn, _badge) in self._nav_buttons.items():
            ctx = btn.get_style_context()
            if name == key:
                ctx.add_class("active")
            else:
                ctx.remove_class("active")

    def _on_nav(self, _btn, key):
        self._mark_active(key)
        if key in ("home", "featured"):
            self._render_home()
        elif key == "categories":
            self._render_home()
        elif key in ("all", "top", "new"):
            # Honest placeholders: the backend has no popularity or recency
            # signal, so these show the catalogue rather than inventing an
            # ordering that would be a lie dressed as a feature.
            apps = self._catalog.get("featured") or []
            titles = {"all": "All Apps", "top": "Top Rated", "new": "New & Updated"}
            self._render_apps("generic", titles[key], apps,
                              "The catalogue is still loading.")
        elif key == "installed":
            self.status.set_text("Reading installed applications…")
            self._work(lambda: run_backend("installed"),
                       lambda d: (self._render_apps(
                           "installed", "Installed", d.get("apps", []),
                           "Nothing with app metadata is installed yet."),
                           self.status.set_text("Ready"), False)[-1])
        elif key == "updates":
            self.status.set_text("Checking for updates…")
            self._work(lambda: run_backend("updates", timeout=300),
                       self._updates_ready)
        elif key == "labs":
            self.status.set_text("Loading Solviony Labs…")
            self._work(self._load_labs, self._labs_ready)
        elif key == "settings":
            run_cmd_detached(["/usr/share/solvionyx/control-center/solvionyx-control-center.py"])
        elif key == "about":
            self._show_about()

    def _show_about(self):
        dialog = Gtk.AboutDialog(transient_for=self, modal=True)
        dialog.set_program_name("Solvionyx App Store")
        dialog.set_comments("Apps, tools and experiences for Solvionyx OS.\n"
                            "Debian packages through PackageKit, and Solviony "
                            "Labs for first- and third-party applications.")
        dialog.set_website("https://solviony.com/products/solvionyx-os")
        icon = "/usr/share/icons/hicolor/128x128/apps/solvionyx-store.png"
        if os.path.exists(icon):
            try:
                dialog.set_logo(GdkPixbuf.Pixbuf.new_from_file_at_size(icon, 96, 96))
            except Exception:
                pass
        dialog.run()
        dialog.destroy()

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
        self._fill_rail()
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

    def _confirm_open_web(self, name: str, url: str) -> bool:
        """True if the user wants the browser opened."""
        host = url.split("//", 1)[-1].split("/", 1)[0]
        dialog = Gtk.MessageDialog(
            transient_for=self, modal=True,
            message_type=Gtk.MessageType.QUESTION,
            buttons=Gtk.ButtonsType.NONE,
            text=f"{name} is distributed on the web")
        dialog.format_secondary_text(
            f"It is not a package this store can install. Open {host} in your "
            "browser to get it?")
        dialog.add_button("Cancel", Gtk.ResponseType.CANCEL)
        open_btn = dialog.add_button("Open Website", Gtk.ResponseType.ACCEPT)
        open_btn.get_style_context().add_class("install-button")
        response = dialog.run()
        dialog.destroy()
        return response == Gtk.ResponseType.ACCEPT

    def _on_labs_get(self, card):
        """Buy, download, or open a Labs app. All of it is network, so none of
        it happens on the GTK thread."""
        import labs_panel
        card.set_busy("Working…")
        self.status.set_text(f"Getting {card.app['name']}…")

        def done(result):
            outcome = result.get("outcome")
            self.status.set_text(result.get("message", "Ready"))

            # "Get" that silently launches a browser is a surprise, and it was
            # reported as one. A Labs app whose download is a web page is the
            # publisher's choice, not an error -- but the user should be told
            # before their browser opens, not after.
            if outcome == "opened" and result.get("url"):
                if not self._confirm_open_web(card.app.get("name", "This app"),
                                              result["url"]):
                    self.status.set_text("Cancelled.")
                    card._set_state(card.app.get("installed", False))
                    return False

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
