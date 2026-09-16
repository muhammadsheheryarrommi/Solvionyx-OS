#!/usr/bin/env python3
"""Solvionyx OS Aurora -- first-run Welcome screen.

A native GTK 3 application. Python 3 + PyGObject + GTK 3 only; the image
already ships python3-gi 3.42.2 and gir1.2-gtk-3.0 3.24.38, so nothing new is
pulled in for this.

NOTE ON THE TOOLKIT
-------------------
The previous implementation was PyQt5, not GTK 3 (see
solvionyx-welcome.pyqt5.py.backup, kept beside this file). The brief asked to
"keep GTK 3", which was written on the assumption that this was already a GTK
app. It was not. GTK 3 is the right target anyway -- Solvionyx OS Aurora ships
a GNOME session, so GTK is the native toolkit here and a Qt window is the
foreign one -- so this is a port, not a preserved status quo, and the Qt file
is kept rather than deleted.

WHAT IS PRESERVED
-----------------
Every backend path is the one that was already there:

  * the desktop-capabilities system (/usr/lib/solvionyx/desktop-capabilities.d)
    still resolves SOLVY_CMD, NETWORK_UI, UPDATES_UI and SETTINGS_UI per
    desktop environment, with the same fallbacks;
  * Solviony ID goes through the existing solviony_id package -- Session,
    device_flow, keyring storage -- which is pure stdlib and toolkit-agnostic.
    Only the dialog is new (solviony_id.gtk_widgets), because the existing one
    is Qt;
  * Finish Setup hands off to the existing settings UI. It does not create
    users, set passwords, or configure keyboard, timezone or locale. That is
    gnome-initial-setup's job and it runs before this screen, from
    solvionyx-firstboot.sh.

This screen launches other components. It does not reimplement any of them.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys

import gi

gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
gi.require_version("GdkPixbuf", "2.0")
from gi.repository import Gdk, GdkPixbuf, Gio, GLib, Gtk, Pango  # noqa: E402

APP_ID = "com.solviony.SolvionyxWelcome"

BASE = os.path.dirname(os.path.abspath(__file__))
CSS_PATH = os.path.join(BASE, "solvionyx-welcome.css")

# Branding the builder installs. Missing files degrade to text or a themed
# icon; none of them is load-bearing.
BACKGROUND_CANDIDATES = [
    "/usr/share/backgrounds/solvionyx/solvionyx-aurora.png",
    "/usr/share/backgrounds/solvionyx/aurora-bg.jpg",
]
MARK_CANDIDATES = [
    "/usr/share/pixmaps/solvionyx-mark.png",
    "/usr/share/pixmaps/solvionyx.png",
]

# Where the "show at startup" preference lives. Per-user, survives reboot, and
# is the freedesktop-standard way to switch off a system autostart entry: a
# user copy of the .desktop with X-GNOME-Autostart-enabled=false shadows the
# one in /etc/xdg/autostart.
AUTOSTART_NAME = "solvionyx-welcome.desktop"
SYSTEM_AUTOSTART = f"/etc/xdg/autostart/{AUTOSTART_NAME}"
CONFIG_DIR = os.path.join(GLib.get_user_config_dir(), "solvionyx")
CONFIG_PATH = os.path.join(CONFIG_DIR, "welcome.json")

# THE ONLY SOLVIONY URL VERIFIED TO WORK, 2026-09-15.
#
# Solvionyx OS is released at this page, and it is the one destination in this
# file that returns HTTP 200. Everything below either 404s or throws a browser
# certificate warning, so each one falls back here rather than sending someone
# from a brand-new OS to an error page:
#
#   solviony.com/support            404
#   solviony.com/docs               404
#   solviony.com/community          404
#   solviony.com/aurora             404
#   store.solviony.com  presents the OVH default certificate
#                       (CN=vps-eda7d376.vps.ovh.us), not one for its own name,
#                       so every browser shows a full-page security warning
#
# Point the real pages at these constants once they exist -- the fallback is a
# stopgap, not a decision that Solvionyx has no support page.
PRODUCT_URL = "https://solviony.com/products/solvionyx-os"

SUPPORT_URL = PRODUCT_URL          # was solviony.com/support (404)
STORE_URL = PRODUCT_URL            # was store.solviony.com (bad cert)
DOCS_URL = PRODUCT_URL             # was solviony.com/docs (404)
COMMUNITY_URL = PRODUCT_URL        # was solviony.com/community (404)
WHATS_NEW_URL = PRODUCT_URL        # was solviony.com/aurora (404)


# ── helpers carried over from the Qt implementation ──────────────────────────

def _try_popen(cmd, silent=False):
    """Launch cmd, returning the Popen or None. Never raises."""
    try:
        if silent:
            return subprocess.Popen(cmd, stdout=subprocess.DEVNULL,
                                    stderr=subprocess.DEVNULL)
        return subprocess.Popen(cmd)
    except Exception:
        return None


def _read_kv_file(path):
    data = {}
    try:
        with open(path, "r", encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                k, v = line.split("=", 1)
                data[k.strip()] = v.strip()
    except Exception:
        pass
    return data


def _detect_desktop():
    return (os.environ.get("XDG_CURRENT_DESKTOP", "") or "").lower()


def _load_capabilities():
    """Per-desktop command mapping. Unchanged from the Qt implementation --
    the same files, the same precedence, the same keys."""
    base_dir = "/usr/lib/solvionyx/desktop-capabilities.d"
    caps = {}
    caps.update(_read_kv_file(os.path.join(base_dir, "default.conf")))

    d = _detect_desktop()
    if "gnome" in d:
        caps.update(_read_kv_file(os.path.join(base_dir, "gnome.conf")))
    elif "kde" in d or "plasma" in d:
        caps.update(_read_kv_file(os.path.join(base_dir, "kde.conf")))
    elif "xfce" in d:
        caps.update(_read_kv_file(os.path.join(base_dir, "xfce.conf")))
    return caps


def _first_existing(paths):
    for p in paths:
        if os.path.exists(p):
            return p
    return None


# ── startup preference ───────────────────────────────────────────────────────

def _autostart_user_path():
    return os.path.join(GLib.get_user_config_dir(), "autostart", AUTOSTART_NAME)


def show_at_startup():
    """True unless the user has switched it off."""
    path = _autostart_user_path()
    if os.path.exists(path):
        try:
            with open(path, "r", encoding="utf-8") as f:
                for line in f:
                    if line.strip().lower() == "x-gnome-autostart-enabled=false":
                        return False
        except Exception:
            pass
    try:
        with open(CONFIG_PATH, "r", encoding="utf-8") as f:
            return bool(json.load(f).get("show_at_startup", True))
    except Exception:
        return True


def set_show_at_startup(enabled: bool):
    """Persist the preference both ways it can be read.

    The .desktop override is what the session actually honours; the JSON is so
    this screen can show the right checkbox state even where no system
    autostart entry exists (a live session, say).
    """
    try:
        os.makedirs(CONFIG_DIR, exist_ok=True)
        with open(CONFIG_PATH, "w", encoding="utf-8") as f:
            json.dump({"show_at_startup": bool(enabled)}, f)
    except Exception:
        pass

    user_path = _autostart_user_path()
    try:
        os.makedirs(os.path.dirname(user_path), exist_ok=True)
        if enabled:
            # Removing the user copy lets the system entry apply again.
            if os.path.exists(user_path):
                os.unlink(user_path)
        else:
            body = None
            if os.path.exists(SYSTEM_AUTOSTART):
                with open(SYSTEM_AUTOSTART, "r", encoding="utf-8") as f:
                    body = [ln for ln in f.read().splitlines()
                            if not ln.lower().startswith("x-gnome-autostart-enabled")]
            if body is None:
                body = ["[Desktop Entry]", "Type=Application",
                        "Name=Solvionyx Welcome", "Exec=/bin/true"]
            body.append("X-GNOME-Autostart-enabled=false")
            with open(user_path, "w", encoding="utf-8") as f:
                f.write("\n".join(body) + "\n")
    except Exception:
        pass


# ── widgets ──────────────────────────────────────────────────────────────────

def _icon(name, size=Gtk.IconSize.DND, css=None):
    img = Gtk.Image.new_from_icon_name(name, size)
    if css:
        img.get_style_context().add_class(css)
    return img


def _best_icon_name(names):
    """First name the icon theme actually has.

    Asking for a name the theme lacks renders the broken "image-missing"
    glyph, so the Solvy card checks for its own icon rather than assuming the
    build installed it.
    """
    try:
        theme = Gtk.IconTheme.get_default()
        for n in names:
            if theme.has_icon(n):
                return n
    except Exception:
        pass
    return names[-1]


class FeatureCard(Gtk.Button):
    """One of the four action cards. A real GtkButton, so keyboard focus,
    Enter/Space activation and accessible naming come from GTK rather than
    being re-implemented."""

    def __init__(self, icon_name, title, description, on_click, action_label=None):
        super().__init__()
        self.get_style_context().add_class("feature-card")
        self.set_relief(Gtk.ReliefStyle.NONE)
        self.set_can_focus(True)
        self.get_accessible().set_name(title)
        self.set_tooltip_text(description)

        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
        box.set_margin_top(20)
        box.set_margin_bottom(18)
        box.set_margin_start(16)
        box.set_margin_end(16)

        ring = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL)
        ring.set_halign(Gtk.Align.CENTER)
        ring.get_style_context().add_class("card-icon-ring")
        ring.add(_icon(icon_name, Gtk.IconSize.DND, "card-icon"))
        box.pack_start(ring, False, False, 0)

        t = Gtk.Label(label=title)
        t.get_style_context().add_class("card-title")
        box.pack_start(t, False, False, 0)

        d = Gtk.Label(label=description)
        d.get_style_context().add_class("card-desc")
        d.set_justify(Gtk.Justification.CENTER)
        d.set_line_wrap(True)
        d.set_line_wrap_mode(Pango.WrapMode.WORD_CHAR)
        d.set_max_width_chars(24)
        box.pack_start(d, False, False, 0)

        # The description wraps to one line on some cards and two on others.
        # Packed from the END with expand, the arrow sits on the same baseline
        # across the row instead of riding up under the shorter ones.
        # A labelled action rather than a bare arrow: "Get Started" says what
        # the card does, where an arrow only says that something happens.
        action = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        action.set_halign(Gtk.Align.CENTER)
        action.set_valign(Gtk.Align.END)
        pip = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL)
        pip.get_style_context().add_class("card-arrow")
        pip.add(_icon("go-next-symbolic", Gtk.IconSize.BUTTON))
        action.pack_start(pip, False, False, 0)
        if action_label:
            al = Gtk.Label(label=action_label)
            al.get_style_context().add_class("card-action-label")
            action.pack_start(al, False, False, 0)
        box.pack_end(action, False, False, 0)

        self.add(box)
        self.connect("clicked", lambda _b: on_click())


class WelcomeWindow(Gtk.ApplicationWindow):
    def __init__(self, app):
        super().__init__(application=app,
                         title="Welcome to Solvionyx OS — Aurora")
        self.caps = _load_capabilities()

        self.set_default_size(1240, 780)
        self.set_position(Gtk.WindowPosition.CENTER)
        # Small enough that the layout still works on a 1280x720 panel.
        self.set_size_request(900, 600)
        self.get_style_context().add_class("solvionyx-welcome")

        mark = _first_existing(MARK_CANDIDATES)
        if mark:
            try:
                self.set_icon_from_file(mark)
            except Exception:
                pass

        # A scroller around everything, so a short screen scrolls instead of
        # clipping the Finish Setup button off the bottom.
        scroller = Gtk.ScrolledWindow()
        scroller.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)

        root = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
        root.get_style_context().add_class("welcome-root")
        root.set_margin_top(26)
        root.set_margin_bottom(22)
        root.set_margin_start(34)
        root.set_margin_end(34)

        root.pack_start(self._build_header(), False, False, 0)
        root.pack_start(self._build_hero(), False, False, 0)
        root.pack_start(self._build_cards(), False, False, 0)
        root.pack_start(self._build_secondary(), False, False, 0)
        root.pack_start(self._build_actions(), False, False, 0)
        root.pack_start(self._build_footer(), False, False, 0)

        scroller.add(root)

        # The Aurora wallpaper sits behind the content.
        overlay = Gtk.Overlay()
        bg = Gtk.Box()
        bg.get_style_context().add_class("welcome-background")
        overlay.add(bg)
        overlay.add_overlay(scroller)
        self.add(overlay)

        self.connect("key-press-event", self._on_key)

    # -- header ---------------------------------------------------------------

    def _build_header(self):
        row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=12)
        row.set_margin_bottom(18)

        mark = _first_existing(MARK_CANDIDATES)
        if mark:
            try:
                # Scaled at load rather than by the widget, so the mark stays
                # crisp on a HiDPI panel instead of being upscaled from a
                # too-small surface.
                pixbuf = GdkPixbuf.Pixbuf.new_from_file_at_scale(
                    mark, 46, 46, True)
                row.pack_start(Gtk.Image.new_from_pixbuf(pixbuf), False, False, 0)
            except Exception:
                pass

        words = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
        name = Gtk.Label()
        name.set_markup('<span foreground="#FFFFFF">Solvionyx </span>'
                        '<span foreground="#10BFFF">OS</span>')
        name.get_style_context().add_class("brand-name")
        name.set_xalign(0.0)
        words.pack_start(name, False, False, 0)

        edition = Gtk.Label(label="A U R O R A")
        edition.get_style_context().add_class("brand-edition")
        edition.set_xalign(0.0)
        words.pack_start(edition, False, False, 0)
        # No strapline under the wordmark. "PEOPLE TECHNOLOGY A BRIGHTER
        # TOMORROW" appeared here, on the login screen and in the Dashboard at
        # once; it was removed from all three on request. The lockup already
        # says "Solvionyx OS / AURORA".
        row.pack_start(words, False, False, 0)

        row.pack_start(Gtk.Box(), True, True, 0)      # spacer

        row.pack_start(self._build_language_button(), False, False, 0)
        return row

    def _build_language_button(self):
        """Shows the session's real locale and opens the system Region &
        Language panel.

        There is no translation catalogue in this repository -- no .po, no .mo,
        no gettext calls anywhere -- so this deliberately does NOT pretend to
        switch languages. Inventing a translation system was explicitly out of
        scope; handing off to the panel that genuinely owns the setting is the
        honest version.
        """
        # locale.getdefaultlocale() is deprecated from 3.11 and returns "C"
        # on a system with LANG unset or LANG=C -- which rendered this button
        # as a bare "C". Read the environment the way gettext does, and treat
        # the non-locales C/POSIX as "no preference stated".
        code = ""
        for var in ("LC_ALL", "LC_MESSAGES", "LANG", "LANGUAGE"):
            value = (os.environ.get(var) or "").split(":")[0].split(".")[0]
            if value and value not in ("C", "POSIX"):
                code = value
                break
        if not code:
            code = "en_US"
        pretty = {
            "en_US": "English (US)", "en_GB": "English (UK)",
            "fr_FR": "Français", "de_DE": "Deutsch", "es_ES": "Español",
            "pt_BR": "Português (BR)", "it_IT": "Italiano",
        }.get(code, code.replace("_", "-"))

        btn = Gtk.Button()
        btn.get_style_context().add_class("language-button")
        btn.set_relief(Gtk.ReliefStyle.NONE)
        btn.get_accessible().set_name(f"Language: {pretty}. Opens Region and Language settings")

        inner = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        inner.add(_icon("preferences-desktop-locale-symbolic", Gtk.IconSize.BUTTON))
        inner.add(Gtk.Label(label=pretty))
        inner.add(_icon("pan-down-symbolic", Gtk.IconSize.BUTTON))
        btn.add(inner)
        btn.connect("clicked", lambda _b: self.open_language_settings())
        return btn

    # -- hero -----------------------------------------------------------------

    def _build_hero(self):
        row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=24)
        row.set_margin_bottom(20)

        left = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)

        title = Gtk.Label()
        title.set_markup('<span foreground="#FFFFFF">Welcome to\nSolvionyx </span>'
                         '<span foreground="#10BFFF">OS</span>')
        title.get_style_context().add_class("hero-title")
        title.set_xalign(0.0)
        title.set_line_wrap(True)
        left.pack_start(title, False, False, 0)

        lede = Gtk.Label(label="A faster, smarter, and more open computing experience.")
        lede.get_style_context().add_class("hero-lede")
        lede.set_xalign(0.0)
        lede.set_line_wrap(True)
        lede.set_max_width_chars(52)
        lede.set_margin_top(6)
        left.pack_start(lede, False, False, 0)

        body = Gtk.Label(label="Everything you need to create, connect, and accelerate "
                               "is right here. Let's get you set up.")
        body.get_style_context().add_class("hero-body")
        body.set_xalign(0.0)
        body.set_line_wrap(True)
        body.set_line_wrap_mode(Pango.WrapMode.WORD_CHAR)
        body.set_max_width_chars(52)
        body.set_margin_top(4)
        left.pack_start(body, False, False, 0)

        # The three words as icon + label pills rather than one letter-spaced
        # string, per the concept.
        pills = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=26)
        pills.set_margin_top(14)
        for icon_name, word in (("weather-storm-symbolic", "C R E A T E"),
                                ("system-users-symbolic", "C O N N E C T"),
                                ("network-cellular-signal-excellent-symbolic",
                                 "A C C E L E R A T E")):
            pill = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
            pill.add(_icon(icon_name, Gtk.IconSize.BUTTON, "hero-pill-icon"))
            lbl = Gtk.Label(label=word)
            lbl.get_style_context().add_class("hero-pill-label")
            pill.add(lbl)
            pills.pack_start(pill, False, False, 0)
        left.pack_start(pills, False, False, 0)

        row.pack_start(left, False, False, 0)
        row.pack_start(Gtk.Box(), True, True, 0)

        right = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=14)
        right.set_valign(Gtk.Align.CENTER)
        right.set_margin_end(6)
        rule = Gtk.Box()
        rule.get_style_context().add_class("hero-rule")
        right.pack_start(rule, False, False, 0)

        quote = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        q = Gtk.Label(label="The Engine behind\nthe Vision")
        q.get_style_context().add_class("hero-quote")
        q.set_xalign(0.0)
        quote.pack_start(q, False, False, 0)
        underline = Gtk.Box()
        underline.get_style_context().add_class("hero-underline")
        underline.set_halign(Gtk.Align.START)
        quote.pack_start(underline, False, False, 0)
        right.pack_start(quote, False, False, 0)
        row.pack_start(right, False, False, 0)
        return row

    # -- cards ----------------------------------------------------------------

    def _build_cards(self):
        """A FlowBox, not a fixed four-column Grid: on a narrow window the
        cards reflow to two rows instead of overlapping or being clipped."""
        flow = Gtk.FlowBox()
        flow.set_valign(Gtk.Align.START)
        flow.set_max_children_per_line(4)
        flow.set_min_children_per_line(1)
        flow.set_selection_mode(Gtk.SelectionMode.NONE)
        flow.set_homogeneous(True)
        flow.set_row_spacing(14)
        flow.set_column_spacing(14)
        flow.set_margin_bottom(16)

        for icon_name, title, desc, handler, action in (
            (_best_icon_name(["solvy", "system-users-symbolic"]), "Open Solvy",
             "Get help from Solvy, your AI assistant.", self.open_solvy,
             "Get Started"),
            ("network-wireless-symbolic", "Connect to Wi-Fi",
             "Get online and access the world.", self.open_wifi, "Set Up"),
            ("software-update-available-symbolic", "Check for Updates",
             "Keep your system secure and up to date.", self.check_updates,
             "Check Now"),
            ("system-software-install-symbolic", "Visit Solvionyx Store",
             "Discover and install apps, themes, and tools.", self.open_store,
             "Open Store"),
        ):
            flow.add(FeatureCard(icon_name, title, desc, handler, action))

        # GtkFlowBox wraps each child in a focusable GtkFlowBoxChild, so Tab
        # stopped twice per card -- once on the wrapper, once on the button.
        # The wrapper carries no label and does nothing, so it is taken out of
        # the focus chain and the four cards become four tab stops.
        for child in flow.get_children():
            child.set_can_focus(False)
        return flow

    # -- support --------------------------------------------------------------

    def _build_secondary(self):
        """The concept's four secondary links, where the old design had one
        full-width Get Support bar.

        Every one of them goes somewhere real. Learn the Basics and Join the
        Community open documented URLs; What's New opens the release notes
        shipped with the image when present, and falls back to the website
        when not. Nothing here is a placeholder that does nothing.
        """
        flow = Gtk.FlowBox()
        flow.set_valign(Gtk.Align.START)
        flow.set_max_children_per_line(4)
        flow.set_min_children_per_line(1)
        flow.set_selection_mode(Gtk.SelectionMode.NONE)
        flow.set_homogeneous(True)
        flow.set_row_spacing(10)
        flow.set_column_spacing(10)
        flow.set_margin_bottom(14)

        for icon_name, title, desc, handler in (
            ("accessories-dictionary-symbolic", "Learn the Basics",
             "Explore guides, tips, and tutorials.", self.open_docs),
            ("help-browser-symbolic", "Get Support",
             "Help, documentation, and community.", self.open_support),
            ("system-users-symbolic", "Join the Community",
             "Be part of something bigger.", self.open_community),
            ("starred-symbolic", "What's New",
             "See new features in Aurora.", self.open_whats_new),
        ):
            flow.add(self._secondary_tile(icon_name, title, desc, handler))

        for child in flow.get_children():
            child.set_can_focus(False)
        return flow

    def _secondary_tile(self, icon_name, title, desc, handler):
        btn = Gtk.Button()
        btn.get_style_context().add_class("secondary-tile")
        btn.set_relief(Gtk.ReliefStyle.NONE)
        btn.get_accessible().set_name(title)

        row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=12)
        row.set_margin_top(12)
        row.set_margin_bottom(12)
        row.set_margin_start(14)
        row.set_margin_end(12)
        row.pack_start(_icon(icon_name, Gtk.IconSize.BUTTON, "secondary-icon"),
                       False, False, 0)

        text = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=1)
        t = Gtk.Label(label=title)
        t.get_style_context().add_class("secondary-title")
        t.set_xalign(0.0)
        text.pack_start(t, False, False, 0)
        d = Gtk.Label(label=desc)
        d.get_style_context().add_class("secondary-desc")
        d.set_xalign(0.0)
        d.set_line_wrap(True)
        d.set_max_width_chars(26)
        text.pack_start(d, False, False, 0)
        row.pack_start(text, True, True, 0)
        row.pack_start(_icon("go-next-symbolic", Gtk.IconSize.BUTTON), False, False, 0)

        btn.add(row)
        btn.connect("clicked", lambda _b: handler())
        return btn

    # -- primary actions ------------------------------------------------------

    def _build_actions(self):
        row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=14)
        row.set_margin_bottom(14)

        self.startup_check = Gtk.CheckButton(label="Show this screen at startup")
        self.startup_check.get_style_context().add_class("startup-check")
        self.startup_check.set_active(show_at_startup())
        self.startup_check.set_valign(Gtk.Align.CENTER)
        self.startup_check.connect(
            "toggled", lambda b: set_show_at_startup(b.get_active()))
        row.pack_start(self.startup_check, False, False, 0)

        row.pack_start(Gtk.Box(), True, True, 0)

        finish = Gtk.Button()
        finish.get_style_context().add_class("primary-action")
        finish.get_accessible().set_name("Finish Setup")
        fb = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
        fb.set_margin_top(10)
        fb.set_margin_bottom(10)
        fb.set_margin_start(30)
        fb.set_margin_end(26)
        fb.pack_start(Gtk.Label(label="Finish Setup"), False, False, 0)
        fb.pack_start(_icon("go-next-symbolic", Gtk.IconSize.BUTTON), False, False, 0)
        finish.add(fb)
        finish.connect("clicked", lambda _b: self.finish_setup())
        finish.set_can_default(True)
        row.pack_start(finish, False, False, 0)

        self.id_button = Gtk.Button()
        self.id_button.get_style_context().add_class("secondary-action")
        ib = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
        ib.set_margin_top(10)
        ib.set_margin_bottom(10)
        ib.set_margin_start(18)
        ib.set_margin_end(18)
        ib.pack_start(_icon("avatar-default-symbolic", Gtk.IconSize.BUTTON), False, False, 0)
        self.id_label = Gtk.Label(label="Sign in with Solviony ID")
        ib.pack_start(self.id_label, False, False, 0)
        self.id_button.add(ib)
        self.id_button.connect("clicked", lambda _b: self.open_solviony_id())
        row.pack_start(self.id_button, False, False, 0)

        self._refresh_id_button()
        return row

    def _build_footer(self):
        row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
        row.pack_start(Gtk.Box(), True, True, 0)
        line = Gtk.Box()
        line.get_style_context().add_class("footer-rule")
        line.set_valign(Gtk.Align.CENTER)
        row.pack_start(line, False, False, 0)
        # Strapline removed here too -- see the header. The rule above stays:
        # it is what separates the footer from the cards.
        row.set_margin_top(10)
        return row

    # -- behaviour ------------------------------------------------------------

    def _on_key(self, _widget, event):
        if event.keyval == Gdk.KEY_Escape:
            self.close()
            return True
        return False

    def _error(self, heading, detail):
        """Never die silently and never die loudly either -- tell the user and
        stay open."""
        dlg = Gtk.MessageDialog(transient_for=self, modal=True,
                                message_type=Gtk.MessageType.WARNING,
                                buttons=Gtk.ButtonsType.CLOSE,
                                text=heading)
        dlg.format_secondary_text(detail)
        dlg.run()
        dlg.destroy()

    # -- actions, all delegating to what already exists -----------------------

    def open_solvy(self):
        cmd = (self.caps.get("SOLVY_CMD", "solvy") or "solvy").split()
        if _try_popen(cmd, silent=True) is None:
            self._error("Solvy is not available",
                        "Solvy could not be started on this system. It may not "
                        "be installed yet.")

    def open_wifi(self):
        wifi_cmd = (self.caps.get("NETWORK_UI") or "").strip()
        if wifi_cmd and _try_popen(wifi_cmd.split(), silent=True) is not None:
            return
        if _try_popen(["gnome-control-center", "wifi"], silent=True) is not None:
            return
        if _try_popen(["nm-connection-editor"], silent=True) is not None:
            return
        self._error("Network settings unavailable",
                    "No network configuration tool could be started.")

    def check_updates(self):
        upd_cmd = (self.caps.get("UPDATES_UI") or "").strip()
        if upd_cmd and _try_popen(upd_cmd.split(), silent=True) is not None:
            return
        if _try_popen(["gnome-software", "--mode=updates"], silent=True) is not None:
            return
        if _try_popen(["gnome-software"], silent=True) is not None:
            return
        self._error("Update manager unavailable",
                    "The software updater could not be started.")

    def open_store(self):
        """Solvionyx Store is the rebranded GNOME Software (see the builder's
        Solviony Store section). Prefer the local app; fall back to the web
        storefront only if it is missing."""
        if _try_popen(["gnome-software"], silent=True) is not None:
            return
        if _try_popen(["xdg-open", STORE_URL], silent=True) is not None:
            return
        self._error("Store unavailable",
                    "Solvionyx Store could not be opened.")

    def open_support(self):
        self._open_url(SUPPORT_URL, "support")

    def open_docs(self):
        self._open_url(DOCS_URL, "the documentation")

    def open_community(self):
        self._open_url(COMMUNITY_URL, "the community")

    def open_whats_new(self):
        """Release notes shipped with the image when there are any, the
        website otherwise -- so this works offline on a fresh install."""
        for path in ("/usr/share/doc/solvionyx/RELEASE-NOTES.md",
                     "/usr/share/solvionyx/RELEASE-NOTES.md"):
            if os.path.exists(path):
                if _try_popen(["xdg-open", path], silent=True) is not None:
                    return
        self._open_url(WHATS_NEW_URL, "the release notes")

    def _open_url(self, url, what):
        if _try_popen(["xdg-open", url], silent=True) is None:
            self._error(f"Could not open {what}",
                        f"Visit {url} in a browser.")

    def open_language_settings(self):
        for cmd in (["gnome-control-center", "region"],
                    ["gnome-control-center"]):
            if _try_popen(cmd, silent=True) is not None:
                return
        self._error("Region settings unavailable",
                    "The Region & Language panel could not be opened.")

    def finish_setup(self):
        """Hand off to the system settings UI and close.

        It does NOT create the account. gnome-initial-setup already did that,
        before this screen ran -- see solvionyx-firstboot.sh. Adding user
        creation here would be a second, competing setup wizard.
        """
        settings_cmd = (self.caps.get("SETTINGS_UI") or "").strip()
        if settings_cmd and _try_popen(settings_cmd.split(), silent=True) is not None:
            self.close()
            return
        _try_popen(["gnome-control-center"], silent=True)
        self.close()

    # -- Solviony ID ----------------------------------------------------------

    def _id_status(self):
        """Sign-in state via the existing `solviony-id status --json` CLI."""
        try:
            r = subprocess.run(["solviony-id", "status", "--json"],
                               capture_output=True, text=True, timeout=5)
            if r.returncode == 0 and r.stdout.strip():
                return json.loads(r.stdout)
        except Exception:
            pass
        return {}

    def _refresh_id_button(self):
        st = self._id_status()
        signed_in = bool(st.get("authenticated") or st.get("signed_in"))
        who = st.get("email") or st.get("name") or st.get("username") or ""
        if signed_in:
            self.id_label.set_text(f"Signed in as {who}" if who else "Signed in")
            self.id_button.get_style_context().add_class("signed-in")
        else:
            self.id_label.set_text("Sign in with Solviony ID")
            self.id_button.get_style_context().remove_class("signed-in")

    def open_solviony_id(self):
        """Run the existing device-authorization flow in a GTK dialog.

        The flow itself -- device code request, polling, keyring storage -- is
        the existing solviony_id package, untouched. Only the dialog is new,
        because the one that was there is Qt.
        """
        try:
            sys.path.insert(0, "/usr/lib/solvionyx")
            from solviony_id.gtk_widgets import run_sign_in_dialog
        except Exception as exc:
            self._error("Solviony ID unavailable",
                        "The Solviony ID component is not installed on this "
                        f"system.\n\n{exc}")
            return

        try:
            run_sign_in_dialog(self)
        except Exception as exc:
            self._error("Sign-in could not be completed", str(exc))
        finally:
            self._refresh_id_button()


# ── application ──────────────────────────────────────────────────────────────

class WelcomeApp(Gtk.Application):
    def __init__(self):
        super().__init__(application_id=APP_ID,
                         flags=Gio.ApplicationFlags.FLAGS_NONE)

    def do_startup(self):
        Gtk.Application.do_startup(self)
        self._load_css()

    def _load_css(self):
        provider = Gtk.CssProvider()
        try:
            with open(CSS_PATH, "rb") as f:
                css = f.read()
        except Exception:
            return

        # The wallpaper path is substituted rather than hard-coded, so a build
        # that ships a different Aurora file still gets a background instead of
        # a broken url() and a bare grey window.
        bg = _first_existing(BACKGROUND_CANDIDATES)
        css = css.replace(b"@AURORA_BACKGROUND@",
                          bg.encode() if bg else b"")
        try:
            provider.load_from_data(css)
            Gtk.StyleContext.add_provider_for_screen(
                Gdk.Screen.get_default(), provider,
                Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
        except Exception:
            # A stylesheet that will not parse must not stop the screen from
            # appearing; unstyled and usable beats absent.
            pass

    def do_activate(self):
        win = self.props.active_window
        if not win:
            win = WelcomeWindow(self)
        # show_all() is NOT optional. Gtk.Window.present() maps the window but
        # leaves every child unshown, because GTK 3 tracks visibility per
        # widget -- so the window opened as an empty dark rectangle with a
        # title bar and nothing in it. present() alone is a GTK 4 habit.
        win.show_all()
        win.present()


def main():
    return WelcomeApp().run(sys.argv)


if __name__ == "__main__":
    raise SystemExit(main())
