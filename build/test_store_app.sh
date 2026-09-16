#!/usr/bin/env bash
# Smoke-test the Solvionyx App Store the way the session launches it.
#
# Drives Gtk.Application.run() and counts MAPPED widgets, for the reason
# test_welcome_app.sh exists: an earlier Welcome harness called show_all()
# itself and passed while the shipped app rendered an empty window. A harness
# that does the app's job for it proves nothing.
#
#   xvfb-run -a -s '-screen 0 1400x900x24' bash build/test_store_app.sh <app.py>
set -uo pipefail

APP="${1:-/usr/share/solvionyx/store/solvionyx-store.py}"
MIN_WIDGETS="${2:-40}"

[ -f "$APP" ] || { echo "[ERROR] no store app at $APP"; exit 66; }
[ -n "${DISPLAY:-}" ] || { echo "[ERROR] no DISPLAY; run under xvfb-run"; exit 69; }

APP="$APP" MIN_WIDGETS="$MIN_WIDGETS" python3 - <<'PY'
import importlib.util, os, sys
sys.argv = ["solvionyx-store"]

spec = importlib.util.spec_from_file_location("store", os.environ["APP"])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

import gi
gi.require_version("Gtk", "3.0")
from gi.repository import Gtk, GLib

minimum = int(os.environ["MIN_WIDGETS"])
result = {"mapped": 0, "labels": 0, "buttons": 0}

def walk(w):
    if w.get_mapped():
        result["mapped"] += 1
        if isinstance(w, Gtk.Label) and w.get_text().strip():
            result["labels"] += 1
        if isinstance(w, Gtk.Button):
            result["buttons"] += 1
    if isinstance(w, Gtk.Container):
        for c in w.get_children():
            walk(c)

app = mod.StoreApp()

def inspect():
    win = app.props.active_window
    if win:
        walk(win)
    app.quit()
    return False

def armed(*_):
    # The catalogue loads on a worker thread; give it a moment so the count
    # reflects a populated window rather than the empty frame.
    GLib.timeout_add_seconds(12, inspect)

app.connect("activate", armed)
app.run([])

print(f"mapped widgets: {result['mapped']}  (minimum {minimum})")
print(f"visible labels: {result['labels']}")
print(f"buttons:        {result['buttons']}")

if result["mapped"] < minimum:
    print("[ERROR] the store rendered almost nothing — check do_activate()")
    raise SystemExit(1)
if result["labels"] < 8:
    print("[ERROR] almost no text rendered")
    raise SystemExit(1)
print("[OK] the store renders through the real activation path")
PY
