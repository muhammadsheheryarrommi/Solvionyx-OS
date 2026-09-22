#!/bin/bash
# Build every Solvionyx .deb from this repository.
#
# WHY PACKAGES AT ALL
# -------------------
# Until now the only way to ship a fix was to rebuild the ISO and reinstall the
# machine, because builder_v6_ultra.sh copies Solvionyx's own files straight
# into the chroot. Files installed that way belong to no package, so apt has
# nothing to upgrade and `apt upgrade` can never touch them however many times
# it runs.
#
# These packages make the same files dpkg-owned. Once the image installs them
# instead of copying them, a fix is: edit the source, bump the version, build,
# publish -- and every machine picks it up through the update path it already
# has (apt, GNOME Software, and the existing solvionyx-update-agent, all of
# which are PackageKit/apt front ends and need no new code to see this).
#
# WHY NOT A CUSTOM UPDATER
# ------------------------
# Because one already exists and is better tested than anything written here
# would be. Debian's own. A bespoke downloader would have to re-solve
# signature verification, partial downloads, rollback, dependency ordering and
# unattended scheduling, all of which apt does correctly today. The only thing
# genuinely missing was that Solvionyx's files were not packages.
#
# WHAT THIS DOES NOT DO
# ---------------------
# It does not build a Debian SOURCE package, run dpkg-buildpackage, or produce
# anything lintian-clean enough for the Debian archive. These are binary
# packages for a first-party repository serving one distribution. That is a
# deliberate limit: the full source-package machinery would be several days of
# work to gain nothing this repo needs.
#
#   packaging/build-packages.sh              -> packaging/out/*.deb
#   packaging/build-packages.sh solvionyx-ai -> just that one
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=version.sh
. "$SCRIPT_DIR/version.sh"

OUT_DIR="${SOLVIONYX_PKG_OUT:-$SCRIPT_DIR/out}"
WORK_DIR=""

log()  { printf '[pkg] %s\n' "$*"; }
fail() { printf '[pkg] ERROR: %s\n' "$*" >&2; exit 1; }

cleanup() { [ -n "$WORK_DIR" ] && [ -d "$WORK_DIR" ] && rm -rf "$WORK_DIR"; return 0; }
trap cleanup EXIT

command -v dpkg-deb >/dev/null 2>&1 || fail "dpkg-deb not found (apt install dpkg-dev)"

# ---------------------------------------------------------------------------
# helpers
# ---------------------------------------------------------------------------

STAGE=""          # current package's staging root
PKG_NAME=""

# Start a new package. Everything after this until emit_package() stages into
# $STAGE.
begin_package() {
  PKG_NAME="$1"
  STAGE="$WORK_DIR/$PKG_NAME"
  rm -rf "$STAGE"
  mkdir -p "$STAGE/DEBIAN"
}

# install_file <src> <dest-inside-package> [mode]
#
# Strips CR on the way in, exactly like the builder's copy_unix_file. A CRLF
# shebang is a silent, total failure -- "#!/bin/bash\r" is not a program that
# exists -- and this repo has shipped that before (CLAUDE.md's CRLF section).
install_file() {
  local src="$1" dest="$2" mode="${3:-644}"
  [ -f "$src" ] || fail "$PKG_NAME: missing source file $src"
  mkdir -p "$STAGE/$(dirname "$dest")"
  tr -d '\r' < "$src" > "$STAGE/$dest"
  chmod "$mode" "$STAGE/$dest"
}

# install_binary <src> <dest> [mode] -- byte-for-byte, for images and archives.
install_binary() {
  local src="$1" dest="$2" mode="${3:-644}"
  [ -f "$src" ] || fail "$PKG_NAME: missing source file $src"
  mkdir -p "$STAGE/$(dirname "$dest")"
  cp -f "$src" "$STAGE/$dest"
  chmod "$mode" "$STAGE/$dest"
}

# install_tree <src-dir> <dest-dir>
install_tree() {
  local src="$1" dest="$2"
  [ -d "$src" ] || fail "$PKG_NAME: missing source directory $src"
  mkdir -p "$STAGE/$dest"
  cp -a "$src/." "$STAGE/$dest/"
  # macOS AppleDouble siblings travel through any plain tar and gnome-shell
  # will try to read ._metadata.json as an extension manifest.
  find "$STAGE/$dest" -name '._*' -delete
}

control() {
  local depends="$1" description="$2" extra="${3:-}"
  {
    echo "Package: $PKG_NAME"
    echo "Version: $SOLVIONYX_VERSION"
    echo "Architecture: all"
    echo "Maintainer: Solviony Inc. <support@solviony.com>"
    echo "Section: misc"
    echo "Priority: optional"
    echo "Homepage: https://solviony.com"
    [ -n "$depends" ] && echo "Depends: $depends"
    [ -n "$extra" ] && printf '%s\n' "$extra"
    # A one-line synopsis then an indented body: dpkg rejects a Description
    # whose continuation lines are not prefixed with a single space, and it
    # rejects the whole control file if the last line has no trailing newline
    # ("end of file during value of field 'Description'"), which is why the
    # body is printf '%s\n' and not printf '%s'.
    printf 'Description: %s\n' "$(printf '%s\n' "$description" | head -n1)"
    printf '%s\n' "$description" | tail -n +2 | sed 's/^/ /;s/^ $/ ./'
  } > "$STAGE/DEBIAN/control"
}

maintainer_script() {
  local which="$1"
  cat > "$STAGE/DEBIAN/$which"
  chmod 755 "$STAGE/DEBIAN/$which"
}

# Mark files under /etc as conffiles so dpkg preserves local edits across
# upgrades instead of silently reverting somebody's change.
declare_conffiles() {
  ( cd "$STAGE" && find etc -type f 2>/dev/null | sed 's|^|/|' ) \
    > "$STAGE/DEBIAN/conffiles" || true
  [ -s "$STAGE/DEBIAN/conffiles" ] || rm -f "$STAGE/DEBIAN/conffiles"
}

# Every binary staged into a package must still be a readable image.
#
# install_file() runs `tr -d '\r'`, which is correct for scripts and
# catastrophic for anything else: a PNG's 8-byte signature is
# 89 50 4E 47 0D 0A 1A 0A, and stripping the 0D leaves a file that every
# decoder refuses. Nothing complains. `ls` shows the right name and a
# plausible size, dpkg ships it happily, and the icon simply never draws --
# which is exactly how a Solviony Cloud icon reached an installed system
# looking fine and rendering blank.
#
# THE CHECK IS "IS THIS A VALID IMAGE", NOT "DOES THE MAGIC MATCH THE
# EXTENSION". The first version of this gate compared each file against the
# format its extension claimed, and immediately failed the build on
# branding/wallpapers/aurora-bg.jpg -- which is a perfectly good PNG that is
# merely misnamed .jpg, installed correctly, and rendered fine for months
# because GdkPixbuf sniffs content and ignores names. Extensions are not the
# thing being verified here; CR-stripping destroys EVERY format's signature,
# so matching any known one is the real test.
verify_binaries() {
  local bad=0 f sig
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    sig=$(head -c 12 "$f" | od -An -tx1 | tr -d ' \n')
    case "$sig" in
      89504e470d0a1a0a*) ;;                      # PNG
      ffd8ff*)           ;;                      # JPEG
      474946383761*|474946383961*) ;;            # GIF87a / GIF89a
      424d*)             ;;                      # BMP
      52494646*)         ;;                      # RIFF (WebP)
      *) echo "[pkg] NOT A READABLE IMAGE: ${f#$STAGE}" >&2
         echo "[pkg]   leading bytes: $sig" >&2
         bad=1 ;;
    esac
  done <<EOFIND
$(find "$STAGE" -type f \( -name '*.png' -o -name '*.jpg' -o -name '*.jpeg' \) 2>/dev/null)
EOFIND
  [ "$bad" -eq 0 ] || fail "$PKG_NAME: staged image(s) corrupted -- use install_binary, not install_file"
}

emit_package() {
  declare_conffiles
  verify_binaries
  mkdir -p "$OUT_DIR"
  # Ownership: dpkg-deb --root-owner-group avoids needing fakeroot just to get
  # root:root in the archive, which is the only thing the build needs root for.
  dpkg-deb --root-owner-group --build "$STAGE" \
    "$OUT_DIR/${PKG_NAME}_${SOLVIONYX_VERSION}_all.deb" >/dev/null
  log "built ${PKG_NAME}_${SOLVIONYX_VERSION}_all.deb"
}

# ---------------------------------------------------------------------------
# solvionyx-keyring -- the repository's public key and apt source
# ---------------------------------------------------------------------------
pkg_solvionyx_keyring() {
  begin_package solvionyx-keyring

  local key="$SCRIPT_DIR/keys/solvionyx-archive-keyring.gpg"
  [ -f "$key" ] || fail "no public key at packaging/keys/solvionyx-archive-keyring.gpg
Run packaging/publish-repo.sh --export-key first (it creates the signing key
outside this repository and exports only the PUBLIC half here)."
  install_binary "$key" "usr/share/keyrings/solvionyx-archive-keyring.gpg" 644

  # IS THE REPOSITORY ACTUALLY THERE?
  #
  # An apt source pointing at a URL that 404s is not harmless. apt treats a
  # missing Release file as an error, so EVERY `apt-get update` on the machine
  # fails -- and it failed the ISO build too, at the unrelated i386/Wine step,
  # with "The repository 'https://solviony.com/os aurora Release' does not have
  # a Release file". A user would see a red error in Software Updates forever.
  #
  # So the source ships DISABLED until the repository answers. deb822's
  # `Enabled: no` makes apt skip the entry entirely rather than fail on it.
  # Publish the repo, rebuild this package, and it ships enabled with no other
  # change -- publish-repo.sh says so at the end of a first publish.
  local release_url="$SOLVIONYX_REPO_URL/dists/$SOLVIONYX_REPO_SUITE/Release"
  local enabled="yes"
  local code=""

  # 90 SECONDS, NOT 15. solviony.com is slow and erratic -- apt has been
  # measured fetching 4.7 kB from it in 46s, and a plain error page took 14.9s.
  # A short cap turns "slow but working" into "does not exist", which is
  # exactly what happened: the repository was live and verified with apt, and
  # a 15s probe still shipped the source disabled.
  #
  # -w '%{http_code}' rather than -f, so the message can tell a real 404 apart
  # from a timeout. Those need different responses from whoever reads the log.
  if command -v curl >/dev/null 2>&1; then
    code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 90 \
            "$release_url" 2>/dev/null || echo 000)"
  else
    code="000"
  fi

  if [ "$code" = "200" ]; then
    log "  repository is live at $release_url -- shipping the source enabled"
  else
    enabled="no"
    if [ "$code" = "000" ]; then
      log "  repository did not respond within 90s: $release_url"
      log "     (no route, or the origin is slower than the probe allows)"
    else
      log "  repository returned HTTP $code: $release_url"
    fi
    log "  -> shipping /etc/apt/sources.list.d/solvionyx.sources with Enabled: no"
    log "  -> an apt source whose Release 404s makes EVERY apt-get update fail,"
    log "     so a disabled source is the safe default, not a missing feature"
  fi

  # deb822 format, and Signed-By pointing at our own keyring file rather than
  # apt-key. apt-key is deprecated and, more importantly, a key added to the
  # global trusted set can sign ANY repository including Debian's -- Signed-By
  # scopes this key to this one source and nothing else.
  mkdir -p "$STAGE/etc/apt/sources.list.d"
  cat > "$STAGE/etc/apt/sources.list.d/solvionyx.sources" <<EOF
Types: deb
URIs: $SOLVIONYX_REPO_URL
Suites: $SOLVIONYX_REPO_SUITE
Components: $SOLVIONYX_REPO_COMPONENT
Architectures: amd64
Signed-By: /usr/share/keyrings/solvionyx-archive-keyring.gpg
Enabled: $enabled
EOF

  control "" "Solvionyx OS archive keyring and apt source
Adds the Solvionyx OS software repository and the public key apt verifies it
with. Installing this package is what makes every other Solvionyx component
upgradable through Software Updates instead of requiring a reinstall.
.
The key is scoped to this repository with Signed-By, so it cannot be used to
vouch for Debian's archive or anyone else's."

  maintainer_script postinst <<'EOF'
#!/bin/sh
set -e
if [ "$1" = "configure" ]; then
    # Only worth doing when the source is actually enabled -- against a
    # disabled one this is a guaranteed no-op, and against an unpublished
    # repository it is a guaranteed error.
    if grep -q '^Enabled: yes' /etc/apt/sources.list.d/solvionyx.sources 2>/dev/null; then
        # Refresh indices so the first boot already knows what the repository
        # holds rather than waiting for the next scheduled check. Failure is
        # not fatal: a machine with no network yet is entirely normal.
        apt-get update -o Dir::Etc::sourcelist=/etc/apt/sources.list.d/solvionyx.sources \
                       -o Dir::Etc::sourceparts=/dev/null \
                       -o APT::Get::List-Cleanup=0 >/dev/null 2>&1 || true
    fi
fi
exit 0
EOF
  emit_package
}

# ---------------------------------------------------------------------------
# solvionyx-theme -- Aurora GTK theme, icon theme, wallpapers
# ---------------------------------------------------------------------------
pkg_solvionyx_theme() {
  begin_package solvionyx-theme

  install_tree "$REPO_ROOT/branding/gtk-theme/Solvionyx-Aurora" \
               "usr/share/themes/Solvionyx-Aurora"
  install_tree "$REPO_ROOT/branding/icon-theme/Solvionyx-Aurora" \
               "usr/share/icons/Solvionyx-Aurora"

  mkdir -p "$STAGE/usr/share/backgrounds/solvionyx"
  for f in "$REPO_ROOT"/branding/wallpapers/*; do
    [ -f "$f" ] || continue
    install_binary "$f" "usr/share/backgrounds/solvionyx/$(basename "$f")" 644
  done

  # libadwaita recolouring. Shipped to two places on purpose: /etc/skel for
  # accounts created later, and /usr/share as the master the postinst copies
  # into homes that already exist.
  if [ -f "$REPO_ROOT/branding/gtk-theme/gtk-4.0/gtk.css" ]; then
    install_file "$REPO_ROOT/branding/gtk-theme/gtk-4.0/gtk.css" \
      "etc/skel/.config/gtk-4.0/gtk.css" 644
    install_file "$REPO_ROOT/branding/gtk-theme/gtk-4.0/gtk.css" \
      "usr/share/solvionyx/gtk-4.0/gtk.css" 644
  fi

  # The Aurora set, plus the XML that makes it visible in Settings >
  # Appearance. Without the XML the images are on disk and unreachable:
  # gnome-control-center reads /usr/share/gnome-background-properties/ and
  # never scans a directory.
  if [ -d "$REPO_ROOT/branding/wallpapers/aurora" ]; then
    mkdir -p "$STAGE/usr/share/backgrounds/solvionyx/aurora"
    for f in "$REPO_ROOT"/branding/wallpapers/aurora/*.png; do
      [ -f "$f" ] || continue
      install_binary "$f" "usr/share/backgrounds/solvionyx/aurora/$(basename "$f")" 644
    done
    install_file "$REPO_ROOT/branding/wallpapers/aurora/solvionyx-aurora.xml" \
      "usr/share/gnome-background-properties/00-solvionyx-aurora.xml" 644
  fi

  # The greeter and lock backgrounds also live BESIDE gnome-shell.css, because
  # the stylesheet references them with a relative url() and St resolves those
  # against the directory of the stylesheet that declared them. The absolute
  # file:// form left the login screen rendering a flat dark rectangle.
  for bg in solvionyx-aurora-greeter.png solvionyx-aurora.png; do
    install_binary "$REPO_ROOT/branding/wallpapers/$bg" \
      "usr/share/themes/Solvionyx-Aurora/gnome-shell/$bg" 644
  done

  control "" "Solvionyx OS Aurora theme
The Aurora GTK 3 theme, icon theme and wallpapers, including the login and
lock screen backgrounds the gnome-shell stylesheet references.
.
Does not affect libadwaita applications (Settings, Files, Software): those
compile their stylesheet into the binary and ignore GTK themes entirely."

  maintainer_script postinst <<'EOF'
#!/bin/sh
set -e
if [ "$1" = "configure" ]; then
    gtk-update-icon-cache -f /usr/share/icons/Solvionyx-Aurora >/dev/null 2>&1 || true

    # Seed the libadwaita recolouring into homes that already exist.
    #
    # GTK 4 reads only $XDG_CONFIG_HOME/gtk-4.0/gtk.css, so /etc/skel alone
    # reaches nobody who already has an account -- which on an installed
    # machine is everybody. Never overwrites: a file already there is the
    # user's own, and replacing it on every upgrade would be taking their
    # customisation away.
    if [ -f /usr/share/solvionyx/gtk-4.0/gtk.css ]; then
        for home in /home/*; do
            [ -d "$home" ] || continue
            owner="$(stat -c '%U' "$home" 2>/dev/null)" || continue
            [ -n "$owner" ] || continue
            target="$home/.config/gtk-4.0/gtk.css"
            [ -e "$target" ] && continue
            install -d -o "$owner" -g "$owner" "$home/.config/gtk-4.0" 2>/dev/null || continue
            install -m 644 -o "$owner" -g "$owner" \
                /usr/share/solvionyx/gtk-4.0/gtk.css "$target" 2>/dev/null || true
        done
    fi

    # Hide Debian's own branded wallpapers from Settings > Appearance.
    #
    # dpkg-divert rather than rm: these files belong to desktop-base, and
    # deleting another package's files means the next desktop-base upgrade
    # silently puts them back. A diversion survives that and is undone if
    # this package is removed. Only the debian-* entries are touched --
    # GNOME's generic wallpapers carry no third-party branding, and removing
    # those would be taking away choice rather than removing someone's logo.
    #
    # DERIVED WITH A GLOB, NOT A HARDCODED LIST. The first version named
    # moonlight, softwaves and spacefun, taken from what the ISO's squashfs
    # contained. A real installed machine had SEVEN -- homeworld, joy,
    # joy-inksplat and lines as well -- so four Debian-branded wallpapers
    # survived on the very first upgrade. desktop-base gains and loses themes
    # between point releases; a list written by hand is wrong the moment it
    # is written.
    for p in /usr/share/gnome-background-properties/debian-*.xml; do
        [ -e "$p" ] || continue
        case "$p" in *.solvionyx-hidden) continue ;; esac
        dpkg-divert --package solvionyx-theme --add --rename --quiet \
            --divert "$p.solvionyx-hidden" "$p" 2>/dev/null || true
    done
fi
exit 0
EOF

  maintainer_script postrm <<'EOF'
#!/bin/sh
set -e
if [ "$1" = "remove" ] || [ "$1" = "purge" ]; then
    # Ask dpkg what WE diverted rather than replaying a list. Anything this
    # package diverted must be restored, including entries added by a future
    # version that this script has never heard of.
    dpkg-divert --list | grep " by solvionyx-theme\$" | while read -r line; do
        orig=$(printf '%s' "$line" | sed 's/^diversion of //; s/ to .*//')
        div=$(printf '%s' "$line" | sed 's/.* to //; s/ by .*//')
        [ -n "$orig" ] && [ -n "$div" ] || continue
        dpkg-divert --package solvionyx-theme --remove --rename --quiet \
            --divert "$div" "$orig" 2>/dev/null || true
    done
fi
exit 0
EOF
  emit_package
}

# ---------------------------------------------------------------------------
# solvionyx-shell -- the GNOME Shell extensions
# ---------------------------------------------------------------------------
pkg_solvionyx_shell() {
  begin_package solvionyx-shell

  # St's `width` is the CONTENT box -- padding and border are added on top.
  # Four tiles declared 114px wide actually occupied 4 x 144 + 36 = 612px
  # inside a 522px column and the fourth one hung 90px outside its own
  # background. St clips nothing and logs nothing; the only symptom was a
  # screenshot. This gate does the arithmetic instead.
  python3 "$REPO_ROOT/build/check_st_box_widths.py" \
      "$REPO_ROOT/gnome-extensions/solvionyx-desktop@solviony.com/stylesheet.css" \
    || fail "solvionyx-shell: a fixed-width row does not fit its column (see above)"

  for ext in solvionyx-dashboard@solviony.com \
             solvionyx-desktop@solviony.com \
             solvionyx-greeter@solviony.com; do
    install_tree "$REPO_ROOT/gnome-extensions/$ext" \
                 "usr/share/gnome-shell/extensions/$ext"
  done

  for f in "$REPO_ROOT"/branding/gnome/*.override; do
    [ -f "$f" ] || continue
    install_file "$f" "usr/share/glib-2.0/schemas/$(basename "$f")" 644
  done

  control "gnome-shell (>= 43), gnome-shell (<< 44), gnome-shell-extensions, solvionyx-theme" \
"Solvionyx OS desktop, dashboard and greeter shell extensions
The Aurora desktop surface, the widgets dashboard, and the login/lock screen
branding overlay, plus the GNOME defaults that enable them.
.
The version bounds on gnome-shell are not decoration: an extension declares
the shell versions it supports in its own metadata.json, and gnome-shell
silently refuses to load one that does not name the running version."

  # THE DIVERSION IS THE POINT OF THIS SCRIPT.
  #
  # gnome-shell decides whether an extension may run in the current session
  # mode with
  #     sessionModes: meta['session-modes'] ? meta['session-modes'] : ['user']
  # and Debian's gnome-shell-extensions ships User Themes with no session-modes
  # key. It therefore defaults to ['user'], is never enabled in the greeter's
  # 'gdm' mode, and the Aurora shell theme -- whose ONLY supported delivery
  # mechanism is that extension -- never reached the login or lock screen.
  #
  # dpkg-divert rather than editing the file in place: a diversion survives
  # gnome-shell-extensions being upgraded, and is undone automatically when
  # this package is removed. Editing another package's file directly would be
  # reverted by the next upgrade with nothing to notice it had happened.
  maintainer_script preinst <<'EOF'
#!/bin/sh
set -e
UT_DIR=/usr/share/gnome-shell/extensions/user-theme@gnome-shell-extensions.gcampax.github.com
if [ "$1" = "install" ] || [ "$1" = "upgrade" ]; then
    dpkg-divert --package solvionyx-shell --add --rename --quiet \
        --divert "$UT_DIR/metadata.json.distrib" \
        "$UT_DIR/metadata.json"
fi
exit 0
EOF

  maintainer_script postinst <<'EOF'
#!/bin/sh
set -e
UT_DIR=/usr/share/gnome-shell/extensions/user-theme@gnome-shell-extensions.gcampax.github.com

if [ "$1" = "configure" ]; then
    # Write our metadata.json over the diverted original, adding the two
    # session modes the greeter and the lock screen need.
    if [ -f "$UT_DIR/metadata.json.distrib" ]; then
        python3 - "$UT_DIR/metadata.json.distrib" "$UT_DIR/metadata.json" <<'PY'
import json, sys
with open(sys.argv[1]) as fh:
    meta = json.load(fh)
meta["session-modes"] = ["user", "gdm", "unlock-dialog"]
with open(sys.argv[2], "w") as fh:
    json.dump(meta, fh, indent=1)
    fh.write("\n")
PY
    fi

    glib-compile-schemas /usr/share/glib-2.0/schemas >/dev/null 2>&1 || true

    # Each extension carries its own schemas/ directory, and
    # extensionUtils.getSettings() throws on an uncompiled one -- which makes
    # the extension fail to enable with no visible error.
    for d in /usr/share/gnome-shell/extensions/*/schemas; do
        [ -d "$d" ] || continue
        ls "$d"/*.gschema.xml >/dev/null 2>&1 || continue
        glib-compile-schemas "$d" >/dev/null 2>&1 || true
    done

    dconf update >/dev/null 2>&1 || true
fi
exit 0
EOF

  maintainer_script postrm <<'EOF'
#!/bin/sh
set -e
UT_DIR=/usr/share/gnome-shell/extensions/user-theme@gnome-shell-extensions.gcampax.github.com
if [ "$1" = "remove" ] || [ "$1" = "purge" ]; then
    # Our copy has to go before the diversion is lifted, or dpkg-divert
    # refuses to rename the original back over a file that is in the way.
    rm -f "$UT_DIR/metadata.json"
    dpkg-divert --package solvionyx-shell --remove --rename --quiet \
        --divert "$UT_DIR/metadata.json.distrib" \
        "$UT_DIR/metadata.json" || true
    glib-compile-schemas /usr/share/glib-2.0/schemas >/dev/null 2>&1 || true
fi
exit 0
EOF
  emit_package
}

# ---------------------------------------------------------------------------
# solvionyx-welcome -- the first-run Welcome screen
# ---------------------------------------------------------------------------
pkg_solvionyx_welcome() {
  begin_package solvionyx-welcome

  install_file "$REPO_ROOT/welcome-app/solvionyx-welcome.py" \
               "usr/share/solvionyx/welcome-app/solvionyx-welcome.py" 755
  install_file "$REPO_ROOT/welcome-app/solvionyx-firstboot.sh" \
               "usr/share/solvionyx/welcome-app/solvionyx-firstboot.sh" 755

  for f in "$REPO_ROOT"/welcome-app/*.py "$REPO_ROOT"/welcome-app/*.css; do
    [ -f "$f" ] || continue
    case "$(basename "$f")" in
      solvionyx-welcome.py|*.backup) continue ;;
    esac
    install_file "$f" "usr/share/solvionyx/welcome-app/$(basename "$f")" 644
  done

  # BYTE-FOR-BYTE WHAT THE BUILDER WRITES INLINE.
  #
  # This package is installed over the builder's own copy, so any difference
  # here is a silent regression at install time rather than an obvious one.
  # The delay and OnlyShowIn are not decoration: the 3-second delay lets the
  # session settle before a modal window appears, and OnlyShowIn keeps a GNOME
  # first-run screen from launching under KDE or XFCE.
  #
  # Exec points at solvionyx-firstboot.sh, NOT at the Welcome app. Exec'ing
  # the app directly skipped gnome-initial-setup, never cleared
  # /var/lib/solvionyx/firstboot, and brought Welcome back on every login with
  # no way to stop it.
  mkdir -p "$STAGE/etc/xdg/autostart"
  cat > "$STAGE/etc/xdg/autostart/solvionyx-welcome.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Solvionyx Welcome
Exec=/usr/share/solvionyx/welcome-app/solvionyx-firstboot.sh
Icon=solvionyx
Comment=Welcome to Solvionyx OS
X-GNOME-Autostart-enabled=true
X-GNOME-Autostart-Delay=3
OnlyShowIn=GNOME;
EOF

  control "python3, python3-gi, gir1.2-gtk-3.0" \
"Solvionyx OS Welcome screen
The first-run Welcome screen and the first-boot sequence that runs
gnome-initial-setup, the Solviony ID sign-in step and then Welcome itself.
.
Autostart points at solvionyx-firstboot.sh, not at the Welcome screen
directly: exec'ing the app skipped account creation and left the first-boot
marker in place, which is why Welcome used to reappear on every login."
  emit_package
}

# ---------------------------------------------------------------------------
# solviony-id -- OAuth device-flow client
# ---------------------------------------------------------------------------
pkg_solviony_id() {
  begin_package solviony-id

  for f in "$REPO_ROOT"/solviony_id/*.py; do
    [ -f "$f" ] || continue
    install_file "$f" "usr/lib/solvionyx/solviony_id/$(basename "$f")" 644
  done
  install_file "$REPO_ROOT/solviony-id" "usr/bin/solviony-id" 755

  # Solviony Cloud rides with solviony-id: it authenticates with the Sanctum
  # token that package obtains and stores, and is inert without it.
  for f in "$REPO_ROOT"/solviony_cloud/*.py; do
    [ -f "$f" ] || continue
    install_file "$f" "usr/lib/solvionyx/solviony_cloud/$(basename "$f")" 644
  done
  install_file "$REPO_ROOT/solviony_cloud/solviony-cloud" "usr/bin/solviony-cloud" 755

  # Solviony Cloud's icon, at every size, plus an "Online Accounts" launcher.
  # GNOME's own Online Accounts panel cannot list a provider it was not
  # compiled with, so this is how the panel becomes reachable at all.
  for _d in "$REPO_ROOT"/branding/solviony-cloud/icons/*x*; do
    [ -d "$_d" ] || continue
    _sz="$(basename "$_d")"
    [ -f "$_d/solviony-cloud.png" ] || continue
    # install_binary, NOT install_file: install_file runs `tr -d '\r'` and
    # that silently shreds a PNG -- the 8-byte signature 89 50 4E 47 0D 0A 1A
    # 0A loses its 0D and every decoder rejects the file. It stayed invisible
    # because `ls` showed the right name and size, the icon simply never drew.
    install_binary "$_d/solviony-cloud.png" \
      "usr/share/icons/hicolor/$_sz/apps/solviony-cloud.png" 644
  done
  [ -f "$REPO_ROOT/branding/solviony-cloud/solvionyx-online-accounts.desktop" ] && \
    install_file "$REPO_ROOT/branding/solviony-cloud/solvionyx-online-accounts.desktop" \
      "usr/share/applications/solvionyx-online-accounts.desktop" 644
  install_file "$REPO_ROOT/installer-scripts/solvionyx-firstrun-signin" \
               "usr/libexec/solvionyx-firstrun-signin" 755
  # Its own launcher: Settings > Online Accounts cannot list Solviony Cloud
  # (GOA providers are compiled into libgoa-backend and there is no
  # registration point), so discoverability has to come from the app grid.
  [ -f "$REPO_ROOT/solviony_id/solviony-id.desktop" ] && \
    install_file "$REPO_ROOT/solviony_id/solviony-id.desktop" \
                 "usr/share/applications/solviony-id.desktop" 644
  # Its icon, at every size provided. A launcher whose Icon= does not resolve
  # shows a blank tile in the app grid.
  for _d in "$REPO_ROOT"/branding/solviony-id/icons/*x*; do
    [ -d "$_d" ] || continue
    _sz="$(basename "$_d")"
    [ -f "$_d/solviony-id.png" ] || continue
    install_binary "$_d/solviony-id.png" \
      "usr/share/icons/hicolor/$_sz/apps/solviony-id.png" 644
  done
  install_file "$REPO_ROOT/systemd/solviony-id-agent.service" \
               "usr/lib/systemd/user/solviony-id-agent.service" 644

  control "python3, python3-secretstorage, python3-gi, gir1.2-gtk-3.0, qrencode" \
"Solviony ID client for Solvionyx OS
OAuth 2.0 device-authorization client, keyring-backed token storage, the
sign-in dialog shared by Welcome and Control Center, and the background
refresh agent.
.
Uses a PUBLIC OAuth client with no secret. A distributed OS image is identical
on every install, so any embedded secret is extractable in seconds and buys
nothing."

  maintainer_script postinst <<'EOF'
#!/bin/sh
set -e
if [ "$1" = "configure" ]; then
    # --global, because this is a per-user unit and there may be no user yet.
    systemctl --global enable solviony-id-agent.service >/dev/null 2>&1 || true

    # Same reasoning as solvionyx-ai: a per-user unit keeps running its old
    # code until the user logs out, so without this the agent that refreshes
    # tokens stays on the shipped-yesterday version indefinitely. try-restart
    # so a user who is not running it does not get it started by an upgrade.
    for _rt in /run/user/*; do
        [ -d "$_rt" ] || continue
        _uid="$(basename "$_rt")"
        [ "$_uid" -ge 1000 ] 2>/dev/null || continue
        _user="$(getent passwd "$_uid" | cut -d: -f1)" || continue
        [ -n "$_user" ] || continue
        runuser -u "$_user" -- env XDG_RUNTIME_DIR="$_rt" \
            systemctl --user daemon-reload >/dev/null 2>&1 || true
        runuser -u "$_user" -- env XDG_RUNTIME_DIR="$_rt" \
            systemctl --user try-restart solviony-id-agent.service >/dev/null 2>&1 || true
    done
    # Without this the new launcher icon is not picked up until the next login.
    gtk-update-icon-cache -f /usr/share/icons/hicolor >/dev/null 2>&1 || true
    update-desktop-database /usr/share/applications >/dev/null 2>&1 || true
fi
exit 0
EOF
  emit_package
}

# ---------------------------------------------------------------------------
# solvionyx-ai -- Solvy
# ---------------------------------------------------------------------------
pkg_solvionyx_ai() {
  # THE CLOUD CHAT ENDPOINT TAKES THE CLOUD TOKEN, NOT THE SOLVIONY ID TOKEN.
  # Sending Session().token() there got 401 on every message, which Solvy
  # reported as "cloud service could not be reached... may not be available in
  # your region yet" -- confident, specific, and unrelated to the real cause.
  #
  # An AST check, not a grep: _solviony_available() in the same file calls
  # Session().token() correctly, to ask whether the user is signed in at all.
  # A word-match would fail the build on correct code, which is how the
  # extension linter and two gates before it went wrong.
  python3 "$REPO_ROOT/build/check_cloud_credential.py" \
      "$REPO_ROOT/solviony-ai/ai_service.py" \
    || fail "solvionyx-ai: Solvy's Cloud request path uses the wrong credential"

  begin_package solvionyx-ai

  # THE VOICE AGENT SHIPS THROUGH APT NOW, NOT ONLY IN THE ISO.
  #
  # Its sources were installed solely by builder_v6_ultra.sh, so a voice fix
  # could not reach an installed machine at all -- reinstalling the OS was the
  # only delivery mechanism, which is the exact problem the packaging system
  # was built to end. It crash-looped 385 times on a missing pyttsx3 with no
  # way to ship the one-line fix.
  #
  # The venv and the speech model stay with the ISO: they are ~260 MB and
  # change almost never, while this Python changes constantly.
  for f in "$REPO_ROOT"/solviony-ai/solvy/voice/*.py; do
    [ -f "$f" ] || continue
    install_file "$f" "opt/solvionyx-ai/voice/$(basename "$f")" 644
  done

  for f in "$REPO_ROOT"/solviony-ai/*.py; do
    [ -f "$f" ] || continue
    case "$(basename "$f")" in test_*.py) continue ;; esac
    local mode=644
    case "$(basename "$f")" in
      ai_service.py|ai_launcher.py|solvy-quick.py|solvy-tray.py) mode=755 ;;
    esac
    install_file "$f" "opt/solvionyx-ai/$(basename "$f")" "$mode"
  done

  [ -d "$REPO_ROOT/solviony-ai/voice" ] && \
    install_tree "$REPO_ROOT/solviony-ai/voice" "opt/solvionyx-ai/voice"

  install_file "$REPO_ROOT/solviony-ai/solvionyx-ai.service" \
               "usr/lib/systemd/user/solvionyx-ai.service" 644
  # Two .desktop files with two different destinations, matching the builder.
  # solvionyx-ai.desktop is a LAUNCHER (it belongs in the app grid);
  # solvy-tray.desktop is an AUTOSTART entry and is NoDisplay=true -- putting
  # it in /usr/share/applications would add a dead entry to the app grid and
  # stop the tray icon from ever starting.
  [ -f "$REPO_ROOT/solviony-ai/solvionyx-ai.desktop" ] && \
    install_file "$REPO_ROOT/solviony-ai/solvionyx-ai.desktop" \
                 "usr/share/applications/solvionyx-ai.desktop" 644
  [ -f "$REPO_ROOT/solviony-ai/solvy-tray.desktop" ] && \
    install_file "$REPO_ROOT/solviony-ai/solvy-tray.desktop" \
                 "etc/xdg/autostart/solvy-tray.desktop" 644

  control "python3, python3-gi, gir1.2-gtk-3.0, gir1.2-notify-0.7, gir1.2-ayatanaappindicator3-0.1, solviony-id, espeak-ng, alsa-utils" \
"Solvy, the Solvionyx OS assistant
Solvy's per-user service, launcher, tray icon and quick-ask dialog.
.
The service is a PER-USER systemd unit listening on a socket in
\$XDG_RUNTIME_DIR, not a system service on a TCP port. It authenticates as the
signed-in person using their Solviony ID token, which lives in their keyring
and which a system service running as another account could not read at all."

  maintainer_script postinst <<'EOF'
#!/bin/sh
set -e
if [ "$1" = "configure" ]; then
    # A stale SYSTEM unit from before this was a per-user service would shadow
    # the user unit and crash-loop, so clear it out on upgrade.
    rm -f /etc/systemd/system/solvionyx-ai.service \
          /etc/systemd/system/multi-user.target.wants/solvionyx-ai.service
    systemctl --global enable solvionyx-ai.service >/dev/null 2>&1 || true
    systemctl daemon-reload >/dev/null 2>&1 || true

    # pyttsx3 into the voice venv, if it is missing and we can reach a mirror.
    #
    # The venv is built by the ISO, not by this package -- it is ~190 MB and
    # changes almost never. But pyttsx3 was left out of it, which crash-looped
    # the voice agent on every existing install, and there is no other way to
    # deliver it to a machine that is already running.
    #
    # Best-effort on purpose: tts_engine.py treats speech as optional now, so
    # an offline machine or a failed download degrades to notifications
    # instead of breaking the agent. A voice assistant that cannot speak is
    # degraded; one that cannot listen is broken.
    VENV=/opt/solvionyx-ai/voice-venv
    if [ -x "$VENV/bin/python3" ] && ! "$VENV/bin/python3" -c "import pyttsx3" >/dev/null 2>&1; then
        "$VENV/bin/pip" install --quiet pyttsx3 >/dev/null 2>&1 || true
    fi

    # RESTART THE PER-USER SERVICE, OR THIS UPGRADE REACHES NOBODY.
    #
    # dpkg replaces the files and stops there. A user unit already running
    # keeps its old code in memory until that user logs out, so a fix can be
    # installed, verified on disk, and still absent from the running system.
    # Observed exactly that: ai_service.py on disk carried
    # ensure_cloud_token() while the live process was 16 minutes older and
    # still sending the wrong token, so Solvy kept answering "cloud service
    # could not be reached" from an already-fixed install.
    #
    # `systemctl --user` as root does not reach another user's manager, so go
    # through their runtime directory. try-restart, not restart: a user who
    # is not running Solvy should not have it started for them by an upgrade.
    for _rt in /run/user/*; do
        [ -d "$_rt" ] || continue
        _uid="$(basename "$_rt")"
        [ "$_uid" -ge 1000 ] 2>/dev/null || continue
        _user="$(getent passwd "$_uid" | cut -d: -f1)" || continue
        [ -n "$_user" ] || continue
        runuser -u "$_user" -- env XDG_RUNTIME_DIR="$_rt" \
            systemctl --user daemon-reload >/dev/null 2>&1 || true
        runuser -u "$_user" -- env XDG_RUNTIME_DIR="$_rt" \
            systemctl --user try-restart solvionyx-ai.service >/dev/null 2>&1 || true
        runuser -u "$_user" -- env XDG_RUNTIME_DIR="$_rt" \
            systemctl --user try-restart solvy-voice-agent.service >/dev/null 2>&1 || true
    done

fi
exit 0
EOF
  emit_package
}

# ---------------------------------------------------------------------------
# solvionyx-settings -- Control Center, update manager, store helper
# ---------------------------------------------------------------------------
pkg_solvionyx_settings() {
  begin_package solvionyx-settings

  [ -d "$REPO_ROOT/control-center" ] && \
    install_tree "$REPO_ROOT/control-center" "usr/share/solvionyx/control-center"
  [ -f "$REPO_ROOT/control-center/solvionyx-control-center.py" ] && \
    chmod 755 "$STAGE/usr/share/solvionyx/control-center/solvionyx-control-center.py"
  [ -f "$REPO_ROOT/control-center/solvionyx-control-center.desktop" ] && \
    install_file "$REPO_ROOT/control-center/solvionyx-control-center.desktop" \
                 "usr/share/applications/solvionyx-control-center.desktop" 644

  for f in "$REPO_ROOT"/update-manager/*.py; do
    [ -f "$f" ] || continue
    install_file "$f" "usr/lib/solvionyx/update-manager/$(basename "$f")" 644
  done
  [ -f "$REPO_ROOT/update-manager/solvionyx-update-agent.py" ] && \
    chmod 755 "$STAGE/usr/lib/solvionyx/update-manager/solvionyx-update-agent.py"

  for f in "$REPO_ROOT"/update-manager/*.gschema.xml; do
    [ -f "$f" ] || continue
    install_file "$f" "usr/share/glib-2.0/schemas/$(basename "$f")" 644
  done
  for f in "$REPO_ROOT"/update-manager/*.service "$REPO_ROOT"/update-manager/*.timer; do
    [ -f "$f" ] || continue
    install_file "$f" "usr/lib/systemd/user/$(basename "$f")" 644
  done

  # Files: a real GTK 3 file manager, because Nautilus is libadwaita and
  # cannot be themed.
  if [ -d "$REPO_ROOT/solvionyx-files" ]; then
    install_file "$REPO_ROOT/solvionyx-files/solvionyx-files.py" \
      "usr/share/solvionyx/files/solvionyx-files.py" 755
    install_file "$REPO_ROOT/solvionyx-files/cloud_place.py" \
      "usr/share/solvionyx/files/cloud_place.py" 644
    install_file "$REPO_ROOT/solvionyx-files/solvionyx-files.css" \
      "usr/share/solvionyx/files/solvionyx-files.css" 644
    install_file "$REPO_ROOT/solvionyx-files/solvionyx-files.desktop" \
      "usr/share/applications/solvionyx-files.desktop" 644
  fi

  # The App Store: a real GTK 3 application, because GNOME Software is
  # libadwaita and cannot be themed (CLAUDE.md, platform constraints).
  if [ -d "$REPO_ROOT/solviony-store" ]; then
    install_file "$REPO_ROOT/solviony-store/solvionyx-store.py" \
      "usr/share/solvionyx/store/solvionyx-store.py" 755
    install_file "$REPO_ROOT/solviony-store/solvionyx-store.css" \
      "usr/share/solvionyx/store/solvionyx-store.css" 644
    install_file "$REPO_ROOT/solviony-store/store_backend.py" \
      "usr/lib/solvionyx/solviony-store/store_backend.py" 755
    # The store's own icon, at every size. install_binary, not install_file:
    # install_file strips CR and would shred the PNG signature.
    for _d in "$REPO_ROOT"/branding/solviony-store/icons/*x*; do
      [ -d "$_d" ] || continue
      _sz="$(basename "$_d")"
      [ -f "$_d/solvionyx-store.png" ] || continue
      install_binary "$_d/solvionyx-store.png" \
        "usr/share/icons/hicolor/$_sz/apps/solvionyx-store.png" 644
    done
    install_file "$REPO_ROOT/solviony-store/solvionyx-store.desktop" \
      "usr/share/applications/solvionyx-store.desktop" 644
    for f in "$REPO_ROOT"/solviony-store/labs_client.py \
             "$REPO_ROOT"/solviony-store/labs_panel.py \
             "$REPO_ROOT"/solviony-store/purchase.py; do
      [ -f "$f" ] && install_file "$f" \
        "usr/lib/solvionyx/solviony-store/$(basename "$f")" 644
    done
  fi

  control "python3, python3-gi, gir1.2-gtk-3.0, packagekit, gir1.2-packagekitglib-1.0, appstream, apt" \
"Solvionyx OS Control Center, App Store and update manager
The Solvionyx Control Center and the PackageKit-backed update checker, agent
and timer.
.
Wraps PackageKit rather than driving apt directly: PackageKit does its own
polkit-based privilege escalation, so none of this ever needs to run as root."

  maintainer_script postinst <<'EOF'
#!/bin/sh
set -e
if [ "$1" = "configure" ]; then
    glib-compile-schemas /usr/share/glib-2.0/schemas >/dev/null 2>&1 || true
    systemctl --global enable solvionyx-update-agent.timer >/dev/null 2>&1 || true
fi
exit 0
EOF
  emit_package
}

# ---------------------------------------------------------------------------
# solvionyx-defaults -- dconf system databases
# ---------------------------------------------------------------------------
pkg_solvionyx_defaults() {
  begin_package solvionyx-defaults

  mkdir -p "$STAGE/etc/dconf/profile"
  # WITHOUT THIS FILE NOTHING IN local.d IS EVER READ. dconf only consults a
  # system database if the user profile names it, and Debian ships no
  # /etc/dconf/profile/user -- so every key written to local.d was silently
  # ignored and Debian's desktop-base default won.
  cat > "$STAGE/etc/dconf/profile/user" <<'EOF'
user-db:user
system-db:local
EOF

  # The dconf keyfiles themselves are generated by the builder today. Ship the
  # directory so the package owns it and dconf update runs; the builder's own
  # files land alongside and are picked up by the same postinst.
  mkdir -p "$STAGE/etc/dconf/db/local.d"

  # Let unattended-upgrades apply Solvionyx's updates. Debian's default
  # Origins-Pattern allows only Debian's archives, so with the timer running
  # and everything else correct, Solvionyx updates were never applied. apt
  # config lists append across files, so this adds to Debian's list.
  [ -f "$REPO_ROOT/branding/apt/51solvionyx-unattended" ] && \
    install_file "$REPO_ROOT/branding/apt/51solvionyx-unattended" \
                 "etc/apt/apt.conf.d/51solvionyx-unattended" 644

  # systemd-timesyncd IS NOT INSTALLED BY DEFAULT ON DEBIAN 12, and nothing in
  # this image pulled it in, so every Solvionyx machine ran a free-running
  # clock with nothing to correct it. On a VM that survives a host suspend the
  # system clock silently falls hours behind while the RTC stays right, and
  # then:
  #
  #   E: Release file for http://deb.debian.org/debian/dists/bookworm-updates/
  #      InRelease is not valid yet (invalid for another 8h 46min 22s).
  #
  # EVERY repository fails, Debian's included -- apt refuses a Release file
  # dated in the future. TLS validation and token expiry break the same way,
  # just less legibly. Measured on a real install: RTC 14:42:21 UTC, system
  # clock 05:25:04 UTC, "System clock synchronized: no", "NTP service: n/a".
  control "dconf-cli, systemd-timesyncd | chrony | ntp" \
"Solvionyx OS system-wide desktop defaults
The dconf user profile that makes the Solvionyx system database readable at
all, and the directory its keyfiles live in.
.
These are dconf DEFAULTS, not locks: anything set here can still be changed by
the user, and their choice wins."

  maintainer_script postinst <<'EOF'
#!/bin/sh
set -e
if [ "$1" = "configure" ]; then
    dconf update >/dev/null 2>&1 || true

    # Enable network time. Installing a time daemon without starting it would
    # leave the clock exactly as wrong as before.
    timedatectl set-ntp true >/dev/null 2>&1 || true

    # REMOVE THE DUPLICATE STORE LAUNCHER.
    #
    # solviony-store.desktop is named "Solviony Store" and runs
    # gnome-software. Solvionyx ships its own store now, and two entries one
    # letter apart -- solviony-store vs solvionyx-store -- pointing at
    # different applications is how a user ends up reporting a bug about a
    # store they never opened.
    if [ -e /usr/share/applications/solviony-store.desktop ] \
       && [ -e /usr/share/applications/solvionyx-store.desktop ]; then
        rm -f /usr/share/applications/solviony-store.desktop
        echo "solvionyx-defaults: removed the duplicate gnome-software store launcher" >&2
    fi

    # REMOVE LIVE-IMAGE MACHINERY FROM INSTALLED SYSTEMS.
    #
    # solvionyx-gdm-config.service belongs to the live ISO: it writes
    # AutomaticLogin=liveuser. On an installed machine there is no liveuser, so
    # if it ever succeeded GDM would try to auto-log-in an account that does
    # not exist and the login screen would be unusable.
    #
    # It shipped ENABLED on installed systems and failed on every boot -- it
    # carried DefaultDependencies=no, so it ran before the root filesystem was
    # writable and could not create the file. Logins kept working only because
    # one bug cancelled another, and systemd sat permanently "degraded" as a
    # result. Found on a real install, not in review.
    #
    # The user is the test, not the boot mode: liveuser exists only on the live
    # image. Never disable it there.
    if ! id -u liveuser >/dev/null 2>&1; then
        if systemctl is-enabled solvionyx-gdm-config.service >/dev/null 2>&1; then
            systemctl disable --now solvionyx-gdm-config.service >/dev/null 2>&1 || true
            echo "solvionyx-defaults: disabled the live-image GDM autologin service" >&2
        fi
        # Clear the failed state so `systemctl --failed` means something again.
        systemctl reset-failed solvionyx-gdm-config.service >/dev/null 2>&1 || true
    fi

    # MASK GNOME-KEYRING'S SYSTEMD USER UNITS. PAM MUST WIN THIS RACE.
    #
    # Debian starts gnome-keyring-daemon two ways at once: pam_gnome_keyring
    # (auth + session auto_start in /etc/pam.d/gdm-password) and the systemd
    # user units, enabled via /etc/systemd/user/{sockets,graphical-session-pre}
    # .target.wants/. ONLY PAM HAS THE LOGIN PASSWORD. The systemd-started
    # daemon cannot unlock anything, ever.
    #
    # Whichever starts first claims org.freedesktop.secrets, and the other
    # backs off. Observed on a real install:
    #
    #   23:03:30  gnome-keyring-daemon[41184]  (socket-activated, no password)
    #   23:03:45  gkr-pam: unlocked login keyring
    #   23:03:46  gnome-keyring-daemon[41784]: another secret service is running
    #
    # The daemon holding the unlocked keyring was not the one serving D-Bus.
    # The login collection never appeared, the default alias pointed at a
    # locked keyring, and every attempt to store a credential landed in the
    # in-memory session collection and was lost at logout.
    #
    # Masking is safe: both units are WantedBy only -- nothing RequiredBy
    # them -- so graphical-session-pre.target does not fail without them.
    # A symlink to /dev/null in /etc/systemd/user is exactly what
    # `systemctl --global mask` writes.
    for unit in gnome-keyring-daemon.socket gnome-keyring-daemon.service; do
        if [ ! -e "/etc/systemd/user/$unit" ] || \
           [ "$(readlink "/etc/systemd/user/$unit" 2>/dev/null)" = /dev/null ]; then
            mkdir -p /etc/systemd/user
            ln -sf /dev/null "/etc/systemd/user/$unit"
        fi
    done
fi
exit 0
EOF

  # Unmask on removal. Leaving a machine with the keyring permanently masked
  # after this package is gone would be a worse bug than the one it fixes.
  maintainer_script postrm <<'EOF'
#!/bin/sh
set -e
if [ "$1" = "remove" ] || [ "$1" = "purge" ]; then
    for unit in gnome-keyring-daemon.socket gnome-keyring-daemon.service; do
        # Only remove OUR mask -- a symlink to /dev/null. Anything else at
        # that path is the administrator's and must be left alone.
        if [ "$(readlink "/etc/systemd/user/$unit" 2>/dev/null)" = /dev/null ]; then
            rm -f "/etc/systemd/user/$unit"
        fi
    done
fi
exit 0
EOF
  emit_package
}

# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------
WORK_DIR="$(mktemp -d "${TMPDIR:-/var/tmp}/solvionyx-pkg-XXXXXXXX")"

# ---------------------------------------------------------------------------
# solvionyx-gaming -- Gaming Edition, as a package rather than an ISO flavour
# ---------------------------------------------------------------------------
#
# All of Milestone 6 lived inside `if [ "$GAMING" = "1" ]` in the ISO builder,
# which meant an installed machine could never become a gaming machine: the
# only route was reinstalling the OS. That is exactly the problem this
# packaging system exists to end, and gaming had been left behind by it.
#
# NOT installed by default. `apt install solvionyx-gaming` turns any Solvionyx
# machine into the Gaming Edition, and the GAMING=1 ISO simply pre-installs
# the same package -- one definition of what "Gaming Edition" means instead of
# two that drift.
pkg_solvionyx_gaming() {
  begin_package solvionyx-gaming

  install_file "$REPO_ROOT/gaming/solvionyx-gaming-check" \
    "usr/bin/solvionyx-gaming-check" 755
  install_file "$REPO_ROOT/gaming/99-solvionyx-gaming.conf" \
    "etc/sysctl.d/99-solvionyx-gaming.conf" 644

  # gamemode.ini and MangoHud.conf are MASTERS here, seeded by the postinst.
  #
  # /etc/gamemode.ini is an administrator's file and Debian's gamemode package
  # may or may not ship one; packaging that path risks a dpkg file conflict
  # that would fail the install outright. Seeding it only when absent cannot
  # conflict and cannot overwrite a config somebody already tuned.
  install_file "$REPO_ROOT/gaming/gamemode.ini" \
    "usr/share/solvionyx/gaming/gamemode.ini" 644
  install_file "$REPO_ROOT/gaming/MangoHud.conf" \
    "usr/share/solvionyx/gaming/MangoHud.conf" 644
  install_file "$REPO_ROOT/gaming/MangoHud.conf" \
    "etc/skel/.config/MangoHud/MangoHud.conf" 644

  [ -f "$REPO_ROOT/gaming/README" ] && \
    install_file "$REPO_ROOT/gaming/README" \
      "usr/share/doc/solvionyx-gaming/README" 644
  [ -f "$REPO_ROOT/gaming/solvionyx-gaming-check.desktop" ] && \
    install_file "$REPO_ROOT/gaming/solvionyx-gaming-check.desktop" \
      "usr/share/applications/solvionyx-gaming-check.desktop" 644

  # steam-installer pulls steam-libs-i386, which drags in the whole 32-bit
  # graphics and audio stack -- confirmed against the real dependency tree, so
  # none of that is hand-listed here.
  #
  # mesa-utils is not decoration: solvionyx-gaming-check uses glxinfo to catch
  # the failure that matters most and is almost never checked -- everything
  # present and correct while the machine renders on the CPU.
  control "steam-installer, obs-studio, gamemode, mangohud, vulkan-tools,
 mesa-vulkan-drivers, mesa-va-drivers, mesa-vdpau-drivers, mesa-utils,
 protontricks, lutris, goverlay, pciutils" \
"Solvionyx OS Gaming Edition
Steam, OBS Studio, Vulkan, Proton tooling and on-demand performance tuning,
with a readiness check that reports what is actually wrong rather than
leaving it to guesswork.
.
Performance tuning is applied by GameMode only while a game is running and
reverted when it exits -- a desktop permanently in game mode is just a
desktop with worse power behaviour. The only static kernel change is
vm.max_map_count, the value Valve ships on the Steam Deck.
.
NVIDIA's proprietary driver is not included and cannot be: its kernel modules
build against the running kernel, which does not exist during an image build.
Run solvionyx-gaming-check on NVIDIA hardware for the one command that
installs it."

  maintainer_script postinst <<'EOF'
#!/bin/sh
set -e
if [ "$1" = "configure" ]; then
    # Apply the sysctl now rather than at the next reboot -- somebody who
    # just installed this may well be about to launch a game.
    sysctl --system >/dev/null 2>&1 || true

    # 32-bit support. Steam cannot install its runtime without it, and
    # enabling an architecture that is already enabled is harmless.
    if ! dpkg --print-foreign-architectures 2>/dev/null | grep -q '^i386$'; then
        dpkg --add-architecture i386 >/dev/null 2>&1 || true
        echo "solvionyx-gaming: enabled i386. Run 'sudo apt update' so Steam can" >&2
        echo "                  fetch its 32-bit runtime." >&2
    fi

    # Seed /etc/gamemode.ini only if nothing is there. Never overwrite: an
    # existing file is the administrator's, and replacing it on every upgrade
    # would take their tuning away.
    if [ ! -e /etc/gamemode.ini ] && [ -f /usr/share/solvionyx/gaming/gamemode.ini ]; then
        cp /usr/share/solvionyx/gaming/gamemode.ini /etc/gamemode.ini
    fi

    # /etc/skel reaches nobody who already has an account, which on an
    # installed machine is everybody. Same reasoning as the libadwaita CSS.
    if [ -f /usr/share/solvionyx/gaming/MangoHud.conf ]; then
        for home in /home/*; do
            [ -d "$home" ] || continue
            owner="$(stat -c '%U' "$home" 2>/dev/null)" || continue
            [ -n "$owner" ] || continue
            target="$home/.config/MangoHud/MangoHud.conf"
            [ -e "$target" ] && continue
            mkdir -p "$(dirname "$target")" 2>/dev/null || continue
            cp /usr/share/solvionyx/gaming/MangoHud.conf "$target" 2>/dev/null || continue
            chown -R "$owner" "$home/.config/MangoHud" 2>/dev/null || true
        done
    fi
fi
exit 0
EOF
  emit_package
}


# ---------------------------------------------------------------------------
# solvionyx-security -- host firewall
# ---------------------------------------------------------------------------
#
# A Solvionyx install had NO PACKET FILTER AT ALL -- not ufw, not firewalld,
# not even iptables or nftables installed. Every machine accepted whatever
# reached it, and the Control Center's own Security card said "Not installed"
# without anything acting on that.
pkg_solvionyx_security() {
  begin_package solvionyx-security

  install_file "$REPO_ROOT/security/solvionyx-firewall" \
    "usr/bin/solvionyx-firewall" 755

  control "ufw" \
"Solvionyx OS host firewall
Enables ufw with a deny-incoming, allow-outgoing policy and reports its state
to the Control Center.
.
Inbound SSH is allowed automatically WHEN AND ONLY WHEN sshd is present, so
turning the firewall on cannot lock anyone out of a machine they administer
remotely -- and a port is not opened for a service that is not running.
Multicast DNS is allowed so printers and shared drives keep appearing;
without it a working firewall reads as a broken network."

  maintainer_script postinst <<'EOF'
#!/bin/sh
set -e
if [ "$1" = "configure" ]; then
    # Order matters and is not cosmetic: the SSH rule has to exist BEFORE the
    # default policy starts dropping packets, or enabling the firewall cuts
    # the very connection being used to enable it.
    if [ -x /usr/bin/solvionyx-firewall ]; then
        /usr/bin/solvionyx-firewall --enable >/dev/null 2>&1 || \
            echo "solvionyx-security: could not enable the firewall automatically." >&2
    fi
fi
exit 0
EOF

  # Removing the package must not silently leave a machine unfiltered without
  # saying so -- but nor should it disable a firewall the administrator has
  # since configured themselves. Say what is true and change nothing.
  maintainer_script postrm <<'EOF'
#!/bin/sh
set -e
if [ "$1" = "remove" ] || [ "$1" = "purge" ]; then
    echo "solvionyx-security removed. ufw is left exactly as it is;" >&2
    echo "check it with: sudo ufw status" >&2
fi
exit 0
EOF
  emit_package
}

mkdir -p "$OUT_DIR"

# solvionyx-gaming IS BUILT, but see below -- it is not installed by default.
# Building it is what puts it in the apt repository so that
# `apt install solvionyx-gaming` works at all; nothing pulls it in.
ALL="solvionyx-keyring solvionyx-theme solvionyx-shell solvionyx-welcome
     solviony-id solvionyx-ai solvionyx-settings solvionyx-defaults
     solvionyx-gaming solvionyx-security"

WANTED="${*:-$ALL}"
built=0
for p in $WANTED; do
  case "$p" in
    solvionyx-keyring)  pkg_solvionyx_keyring ;;
    solvionyx-theme)    pkg_solvionyx_theme ;;
    solvionyx-shell)    pkg_solvionyx_shell ;;
    solvionyx-welcome)  pkg_solvionyx_welcome ;;
    solviony-id)        pkg_solviony_id ;;
    solvionyx-ai)       pkg_solvionyx_ai ;;
    solvionyx-settings) pkg_solvionyx_settings ;;
    solvionyx-defaults) pkg_solvionyx_defaults ;;
    solvionyx-gaming)   pkg_solvionyx_gaming ;;
    solvionyx-security) pkg_solvionyx_security ;;
    *) fail "unknown package: $p" ;;
  esac
  built=$((built + 1))
done

log "$built package(s) in $OUT_DIR (version $SOLVIONYX_VERSION)"
