#!/usr/bin/env bash
# Lint Solvionyx GNOME Shell extensions against the real St/Clutter API.
#
# Catches the specific mistake that shipped in the first dashboard build:
#
#     this.content = new St.BoxLayout({...});
#
# `content` is a GObject property that Clutter.Actor already defines, of type
# ClutterContent. St.BoxLayout inherits it. Assigning a widget to it goes
# through Clutter's setter, which rejects the type and throws -- so every card
# failed to construct and the dashboard opened as an empty sheet. The per-widget
# try/catch turned a hard failure into a silent one.
#
# Run inside a chroot that has gnome-shell installed:
#   chroot <root> bash /path/to/check_shell_extensions.sh
#
# Exits non-zero on the first collision found.

set -uo pipefail

EXT_DIR="${1:-/usr/share/gnome-shell/extensions}"
TYPELIBS="/usr/lib/gnome-shell:/usr/lib/x86_64-linux-gnu/mutter-11"
PRELOAD="/usr/lib/gnome-shell/libgnome-shell.so"

[ -d "$EXT_DIR" ] || { echo "[ERROR] no extension directory: $EXT_DIR"; exit 1; }
[ -x /usr/bin/gjs ] || { echo "[ERROR] gjs not installed"; exit 1; }
[ -f "$PRELOAD" ] || { echo "[ERROR] libgnome-shell.so not found"; exit 1; }

# St has no standalone shared library on Debian -- it is linked into
# libgnome-shell.so -- so that has to be preloaded for St types to resolve.
GI_TYPELIB_PATH="$TYPELIBS" LD_PRELOAD="$PRELOAD" gjs -c '
imports.gi.versions.Clutter = "11";
const { Clutter, St, GLib, Gio } = imports.gi;

// Every GObject property reachable from the widget classes an extension is
// likely to subclass. GJS exposes them as accessors on the prototype chain.
function propsOf(ctor) {
    const out = new Set();
    let p = ctor.prototype;
    while (p) {
        for (const n of Object.getOwnPropertyNames(p)) {
            const d = Object.getOwnPropertyDescriptor(p, n);
            if (d && typeof d.get === "function") out.add(n);
        }
        p = Object.getPrototypeOf(p);
    }
    return out;
}

const reserved = new Set();
for (const ctor of [Clutter.Actor, St.Widget, St.BoxLayout, St.Bin, St.Button,
                    St.Label, St.Icon, St.Entry, St.ScrollView])
    for (const n of propsOf(ctor)) reserved.add(n);

// Names an extension legitimately sets on purpose. Assigning to these is the
// documented way to use them, so they are not collisions.
const intentional = new Set(["style", "style_class", "styleClass", "visible",
                             "reactive", "text", "label", "opacity", "name",
                             "width", "height", "x", "y", "vertical"]);

const dirs = ARGV[0];
let findings = 0;
let scanned = 0;

// GLib.Dir is not introspectable; enumerate with Gio instead.
const enumerator = Gio.File.new_for_path(dirs).enumerate_children(
    "standard::name,standard::type", Gio.FileQueryInfoFlags.NONE, null);
let info;
while ((info = enumerator.next_file(null)) !== null) {
    const name = info.get_name();
    const path = `${dirs}/${name}`;
    const jsFiles = ["extension.js", "prefs.js"];
    for (const f of jsFiles) {
        const full = `${path}/${f}`;
        if (!GLib.file_test(full, GLib.FileTest.EXISTS)) continue;
        const [ok, bytes] = GLib.file_get_contents(full);
        if (!ok) continue;
        scanned++;
        const src = new TextDecoder().decode(bytes);
        const lines = src.split("\n");
        lines.forEach((line, i) => {
            // this.<ident> = new <Something>(   -- assigning an object to a
            // property name the widget base classes already own.
            const m = line.match(/\bthis\.([A-Za-z_][A-Za-z0-9_]*)\s*=\s*new\s+/);
            if (!m) return;
            const prop = m[1];
            if (prop.startsWith("_")) return;          // private, never a GObject prop
            if (intentional.has(prop)) return;
            if (!reserved.has(prop)) return;
            print(`[ERROR] ${name}/${f}:${i + 1}: assigns to "${prop}", which is a ` +
                  `GObject property inherited from Clutter/St.`);
            print(`        ${line.trim()}`);
            print(`        Setting it routes through the GObject setter and will ` +
                  `throw if the type does not match. Rename it.`);
            findings++;
        });
    }
}

print(`scanned ${scanned} extension source file(s)`);
if (findings === 0)
    print("no GObject property collisions");
imports.system.exit(findings === 0 ? 0 : 1);
' "$EXT_DIR"
