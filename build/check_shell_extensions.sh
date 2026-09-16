#!/usr/bin/env bash
# Lint Solvionyx GNOME Shell extensions against the real St/Clutter API.
#
# Catches the mistake that shipped in the first dashboard build:
#
#     this.content = new St.BoxLayout({...});
#
# `content` is a GObject property Clutter.Actor already defines, of type
# ClutterContent. St.BoxLayout inherits the property and is NOT a
# ClutterContent, so the assignment routes through Clutter's setter, is
# rejected, and throws -- every dashboard card failed to construct and the
# sheet opened empty. The per-widget try/catch turned a hard failure silent.
#
# WHY THIS IS A TYPE CHECK AND NOT A NAME CHECK
# ---------------------------------------------
# The first version flagged any `this.<name> = new ...` where <name> was an
# inherited GObject property. That is wrong, and it failed a build on
# perfectly correct upstream code:
#
#     this.label_actor = new St.Label(...)    // gnome-shell's window-list
#
# `label_actor` has type ClutterActor and an St.Label IS one, so that
# assignment is fine. The defect is never "assigns to an inherited property" --
# it is "assigns a value the property's type does not accept".
#
# So each entry below pairs a property with the GType it actually requires,
# and the check asks GObject.type_is_a() whether the assigned class fits.
# Properties outside the table are not flagged: GJS on this platform will not
# hand out param specs (GObject.type_class_ref returns a class object that
# find_property rejects as an instance parameter), so the table is curated
# rather than discovered. Narrow and correct beats broad and wrong -- a linter
# that fails builds on valid code gets switched off.
#
# Run inside a chroot that has gnome-shell installed:
#   chroot <root> bash check_shell_extensions.sh [dir] [--all]
#
# Scans solvionyx-* extensions by default. --all includes upstream ones too,
# which is useful for auditing but is not what the build gates on.

set -uo pipefail

EXT_DIR="${1:-/usr/share/gnome-shell/extensions}"
# Accept --all or all; anything else means "Solvionyx extensions only".
case "${2:-}" in
  --all|all) SCOPE=all ;;
  *)         SCOPE=own ;;
esac
TYPELIBS="/usr/lib/gnome-shell:/usr/lib/x86_64-linux-gnu/mutter-11"
PRELOAD="/usr/lib/gnome-shell/libgnome-shell.so"

[ -d "$EXT_DIR" ] || { echo "[ERROR] no extension directory: $EXT_DIR"; exit 1; }
[ -x /usr/bin/gjs ] || { echo "[ERROR] gjs not installed"; exit 1; }
[ -f "$PRELOAD" ] || { echo "[ERROR] libgnome-shell.so not found"; exit 1; }

# St has no standalone shared library on Debian -- it is linked into
# libgnome-shell.so -- so that has to be preloaded for St types to resolve.
GI_TYPELIB_PATH="$TYPELIBS" LD_PRELOAD="$PRELOAD" gjs -c '
imports.gi.versions.Clutter = "11";
const { Clutter, GObject, Gio, GLib, St } = imports.gi;

const dirs = ARGV[0];
const scope = ARGV[1] || "own";

// property name (as written in JS) -> the class its setter demands.
//
// These are the CLASSES, not type-name strings. GObject registers types
// lazily, so GObject.type_from_name("ClutterContent") returns null until
// something has touched Clutter.Content -- which silently disabled every
// check and let the injected-bug fixture pass. Referencing the class forces
// registration and cannot go stale against a typo.
const EXPECTS = {
    "content":         Clutter.Content,
    "layout_manager":  Clutter.LayoutManager,
    "layoutManager":   Clutter.LayoutManager,
    "action":          Clutter.Action,
    "effect":          Clutter.Effect,
    "constraint":      Clutter.Constraint,
    "label_actor":     Clutter.Actor,
    "labelActor":      Clutter.Actor,
    "child":           Clutter.Actor,
};

function gtypeOf(expr) {
    // "St.BoxLayout" / "Clutter.BinLayout" -> its GType, or null.
    const m = expr.match(/^([A-Za-z_][\w]*)\.([A-Za-z_][\w]*)$/);
    if (!m) return null;
    const ns = { St, Clutter, GObject, Gio }[m[1]];
    if (!ns) return null;
    const ctor = ns[m[2]];
    return ctor && ctor.$gtype ? ctor.$gtype : null;
}

let findings = 0;
let scanned = 0;
let skipped = 0;

const enumerator = Gio.File.new_for_path(dirs).enumerate_children(
    "standard::name,standard::type", Gio.FileQueryInfoFlags.NONE, null);
let info;
while ((info = enumerator.next_file(null)) !== null) {
    const name = info.get_name();

    // Upstream extensions are not ours to fix, and failing a Solvionyx build
    // on a GNOME bug helps nobody.
    if (scope !== "all" && !name.startsWith("solvionyx-")) { skipped++; continue; }

    for (const f of ["extension.js", "prefs.js"]) {
        const full = `${dirs}/${name}/${f}`;
        if (!GLib.file_test(full, GLib.FileTest.EXISTS)) continue;
        const [ok, bytes] = GLib.file_get_contents(full);
        if (!ok) continue;
        scanned++;

        const source = new TextDecoder().decode(bytes);

        // PARSE IT FIRST. The property check below reads the file as text, so
        // a plain syntax error sails straight past it and is only discovered
        // by gnome-shell at runtime -- which, for the greeter, means a login
        // screen with no branding and a line in the journal nobody reads.
        // new Function() compiles the source and throws on a syntax error
        // without executing a single statement of it.
        try {
            new Function(source);
        } catch (e) {
            print(`[ERROR] ${name}/${f} does not parse`);
            print(`        ${e}`);
            findings++;
        }

        source.split("\n").forEach((line, i) => {
            const m = line.match(/\bthis\.([A-Za-z_][\w]*)\s*=\s*new\s+([\w.]+)\s*\(/);
            if (!m) return;
            const [, prop, cls] = m;
            const expects = EXPECTS[prop];
            if (!expects || !expects.$gtype) return;

            const wanted = expects.$gtype;
            const got = gtypeOf(cls);
            if (!got) return;                             // cannot prove it either way
            if (GObject.type_is_a(got, wanted)) return;   // correct code

            print(`[ERROR] ${name}/${f}:${i + 1}`);
            print(`        ${line.trim()}`);
            print(`        "${prop}" is a GObject property requiring ` +
                  `${GObject.type_name(wanted)}, but ${cls} is not one.`);
            print("        The assignment goes through the GObject setter and " +
                  "will throw. Rename the field.");
            findings++;
        });
    }
}

print(`scanned ${scanned} source file(s) in ${scope === "all" ? "all" : "Solvionyx"} ` +
      `extensions` + (skipped ? `, skipped ${skipped} upstream` : ""));
if (findings === 0)
    print("no GObject property type mismatches");
imports.system.exit(findings === 0 ? 0 : 1);
' "$EXT_DIR" "$SCOPE"
