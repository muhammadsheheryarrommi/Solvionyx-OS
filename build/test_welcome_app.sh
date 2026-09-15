#!/usr/bin/env bash
# Smoke-test the Welcome screen the way the session launches it.
#
# This exists because of a bug the previous harness could not have caught.
# That harness constructed the window and called show_all() ITSELF, then
# asserted the widgets were there. The shipped app never calls show_all() --
# do_activate() called present() alone, which maps the window and leaves every
# child unshown. GTK 3 tracks visibility per widget. The result was a window
# with a title bar and nothing inside it, and a test that passed.
#
# So this drives Gtk.Application.run() and lets do_activate() do whatever it
# does, then counts MAPPED widgets. present()-only scores 1. A working screen
# scores ~90.
#
# Needs a display; run under Xvfb:
#   xvfb-run -a -s '-screen 0 1400x900x24' bash build/test_welcome_app.sh

set -uo pipefail

APP="${1:-/usr/share/solvionyx/welcome-app/solvionyx-welcome.py}"
MIN_WIDGETS="${2:-50}"

[ -f "$APP" ] || { echo "[ERROR] no welcome app at $APP"; exit 66; }
[ -n "${DISPLAY:-}" ] || { echo "[ERROR] no DISPLAY; run under xvfb-run"; exit 69; }

APP="$APP" MIN_WIDGETS="$MIN_WIDGETS" python3 - <<'PY'
import importlib.util, os, sys
sys.argv = ["solvionyx-welcome"]

spec = importlib.util.spec_from_file_location("welcome", os.environ["APP"])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

import gi
gi.require_version("Gtk", "3.0")
from gi.repository import Gtk, GLib

minimum = int(os.environ["MIN_WIDGETS"])
result = {"mapped": 0, "labels": 0}

def inspect(app):
    win = app.props.active_window
    if win is None:
        print("[FAIL] do_activate() produced no window")
        app.quit()
        return False
    def walk(w):
        if w.get_visible() and w.get_mapped():
            result["mapped"] += 1
            if isinstance(w, Gtk.Label) and w.get_text():
                result["labels"] += 1
        if isinstance(w, Gtk.Container):
            for c in w.get_children():
                walk(c)
    walk(win)
    app.quit()
    return False

app = mod.WelcomeApp()
GLib.timeout_add(1500, inspect, app)
app.run([])

print(f"mapped widgets: {result['mapped']}  (minimum {minimum})")
print(f"visible labels: {result['labels']}")
if result["mapped"] < minimum:
    print("[FAIL] the window is effectively blank -- do_activate() is not "
          "showing its children (present() without show_all()?)")
    sys.exit(1)
print("[OK] welcome screen renders through the real activation path")
PY
