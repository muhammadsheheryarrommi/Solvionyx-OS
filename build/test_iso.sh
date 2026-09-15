#!/usr/bin/env bash
# Solvionyx OS — pre-flight ISO test
#
# Checks a built ISO without booting it. The point is to catch, before the
# image ever reaches a VM, the class of defect that only shows up minutes into
# a manual install: a missing kernel, an installer script that was never
# copied, an extension that will not load, a stylesheet that silently half
# applies.
#
# Run inside the build VM, as root or with passwordless sudo:
#   sudo bash build/test_iso.sh /path/to/Solvionyx-Aurora-*.iso
#
# Exit status is the number of failed checks, so `&& echo ok` is meaningful.

set -uo pipefail

ISO="${1:-}"
[ -n "$ISO" ] || { echo "usage: $0 <iso>"; exit 64; }
[ -f "$ISO" ] || { echo "no such ISO: $ISO"; exit 66; }

PASS=0
FAIL=0
MNT_ISO="$(mktemp -d)"
MNT_SQUASH="$(mktemp -d)"

cleanup() {
  mountpoint -q "$MNT_SQUASH" && umount "$MNT_SQUASH"
  mountpoint -q "$MNT_ISO"    && umount "$MNT_ISO"
  rmdir "$MNT_SQUASH" "$MNT_ISO" 2>/dev/null
  return 0
}
trap cleanup EXIT

ok()   { printf '  \033[32mPASS\033[0m  %s\n' "$*"; PASS=$((PASS+1)); }
bad()  { printf '  \033[31mFAIL\033[0m  %s\n' "$*"; FAIL=$((FAIL+1)); }
head_() { printf '\n\033[1m%s\033[0m\n' "$*"; }

# Resolve a symlink chain INSIDE the mounted image.
#
# Absolute symlinks in an image point at the host when followed from outside:
# /usr/bin/wine -> /etc/alternatives/wine resolves to the HOST's
# /etc/alternatives, which does not exist, so `test -x` reports it missing and
# `readlink -f` walks out of the image entirely. Every absolute hop is
# re-rooted at $R instead.
#
# This bit twice before being written down -- once on default.plymouth, once
# on wine -- so any new check touching a symlinked binary should use it.
resolve_in_root() {
  local link="$1" target hops=0
  while [ -L "$link" ] && [ "$hops" -lt 10 ]; do
    target="$(readlink "$link")"
    case "$target" in
      /*) link="$R$target" ;;
      *)  link="$(dirname "$link")/$target" ;;
    esac
    hops=$((hops+1))
  done
  printf '%s' "$link"
}

# check_in_root <description> <path-inside-image>  -- exists and is executable
# after resolving symlinks within the image.
check_in_root() {
  local desc="$1" path="$R$2"
  local resolved
  resolved="$(resolve_in_root "$path")"
  if [ -x "$resolved" ]; then ok "$desc"; else bad "$desc"; fi
}

# check <description> <command...>
check() {
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then ok "$desc"; else bad "$desc"; fi
}

###############################################################################
head_ "1. ISO container"
###############################################################################
size_mb=$(( $(stat -c%s "$ISO") / 1024 / 1024 ))
if [ "$size_mb" -ge 2000 ]; then ok "size ${size_mb} MB (>= 2000)"
else bad "size ${size_mb} MB is implausibly small for a GNOME image"; fi

if file -b "$ISO" | grep -qi 'ISO 9660'; then ok "is an ISO 9660 image"
else bad "not an ISO 9660 image: $(file -b "$ISO")"; fi

# An ISO that is not El Torito bootable will silently drop to the UEFI shell.
if xorriso -indev "$ISO" -report_el_torito plain 2>/dev/null | grep -q 'El Torito'; then
  ok "carries an El Torito boot record"
else
  bad "no El Torito boot record — the image will not boot"
fi

mount -o loop,ro "$ISO" "$MNT_ISO" 2>/dev/null \
  && ok "mounts read-only" \
  || { bad "could not mount the ISO — nothing else can be checked"; exit "$FAIL"; }

###############################################################################
head_ "2. Boot path"
###############################################################################
check "EFI boot image present (boot/grub/efi.img or EFI/boot)" \
  sh -c "[ -f '$MNT_ISO/boot/grub/efi.img' ] || [ -d '$MNT_ISO/EFI' ] || [ -d '$MNT_ISO/efi' ]"
check "fallback EFI loader EFI/boot/bootx64.efi" \
  sh -c "ls '$MNT_ISO'/EFI/[Bb][Oo][Oo][Tt]/[Bb][Oo][Oo][Tt][Xx]64.[Ee][Ff][Ii] >/dev/null 2>&1"
# any_glob <pattern>...  -- true if ANY pattern matches at least one file.
# `ls a b` is non-zero when *either* operand is missing, so passing two
# candidate locations to one ls reported "missing" for an image that has the
# file in one of them. This ISO stages under /live and has no /boot at all.
any_glob() {
  local p
  for p in "$@"; do
    # shellcheck disable=SC2086
    set -- $p
    [ -e "$1" ] && return 0
  done
  return 1
}

check "live kernel (vmlinuz) staged" \
  any_glob "$MNT_ISO/live/vmlinuz*" "$MNT_ISO/boot/vmlinuz*"
check "live initrd staged" \
  any_glob "$MNT_ISO/live/initrd*" "$MNT_ISO/boot/initrd*"

GRUBCFG="$(find "$MNT_ISO" -name grub.cfg 2>/dev/null | head -1)"
if [ -n "$GRUBCFG" ]; then
  ok "grub.cfg found ($(basename "$(dirname "$GRUBCFG")")/grub.cfg)"
  # The user's reported flow depends on this exact entry existing.
  if grep -qi 'installer only' "$GRUBCFG"; then
    ok "grub menu offers the installer-only entry"
  else
    bad "grub menu has no 'Installer Only' entry"
  fi
else
  bad "no grub.cfg anywhere on the ISO"
fi

###############################################################################
head_ "3. Root filesystem"
###############################################################################
SQUASH="$(find "$MNT_ISO" -name 'filesystem.squashfs' -o -name '*.squashfs' 2>/dev/null | head -1)"
if [ -z "$SQUASH" ]; then
  bad "no squashfs on the ISO — there is no system to install"
  exit "$FAIL"
fi
ok "squashfs found ($(du -h "$SQUASH" | cut -f1))"

if mount -o loop,ro "$SQUASH" "$MNT_SQUASH" 2>/dev/null; then
  ok "squashfs mounts"
else
  bad "squashfs will not mount"
  exit "$FAIL"
fi

R="$MNT_SQUASH"

# The defect that cost the most time historically: mksquashfs -e boot excluded
# the kernel, so installs completed and then booted to nothing.
KERNEL_COUNT=$(ls "$R"/boot/vmlinuz-* 2>/dev/null | wc -l | tr -d ' ')
if [ "$KERNEL_COUNT" -ge 1 ]; then
  ok "kernel present inside the squashfs ($KERNEL_COUNT found)"
else
  bad "NO KERNEL inside the squashfs — an install would boot to nothing"
fi
# The bootstrap pulls linux-image-amd64 and the later upgrade pulls a newer
# one; Debian keeps both. A second kernel is a second module tree and a second
# ~80 MB initramfs for something nothing boots.
if [ "$KERNEL_COUNT" -gt 1 ]; then
  bad "$KERNEL_COUNT kernels shipped — superseded ones should have been purged"
  ls "$R"/boot/vmlinuz-* | sed "s|$R|    |"
else
  ok "only one kernel ships"
fi
check "initramfs present inside the squashfs" \
  sh -c "ls '$R'/boot/initrd.img-* >/dev/null 2>&1"
check "/bin/bash present" test -x "$R/bin/bash"
check "grub-install present" test -x "$R/usr/sbin/grub-install"

for k in "$R"/boot/vmlinuz-*; do
  [ -e "$k" ] || continue
  v="${k##*/vmlinuz-}"
  if [ -f "$R/lib/modules/$v/modules.dep" ]; then
    ok "modules.dep present for $v"
  else
    bad "modules.dep missing for $v — depmod did not run"
  fi
done

###############################################################################
head_ "4. Identity and de-branding"
###############################################################################
if grep -q '^NAME="Solvionyx OS"' "$R/etc/os-release" 2>/dev/null; then
  ok "os-release reports Solvionyx OS"
else
  bad "os-release does not report Solvionyx OS"
fi
if grep -qi 'debian' "$R/etc/motd" 2>/dev/null; then
  bad "/etc/motd still mentions Debian"
else
  ok "/etc/motd is de-branded"
fi
if grep -qi 'debian' "$R/etc/issue" 2>/dev/null; then
  bad "/etc/issue still mentions Debian"
else
  ok "/etc/issue is de-branded"
fi

###############################################################################
head_ "4b. Locale"
###############################################################################
# No generated locale meant gnome-terminal-server refused to start and the
# terminal window closed the instant it opened, with nothing logged anywhere
# the user would see. It also left everything falling back to C.
# Ask localedef what the archive actually holds. The obvious check --
# "does /usr/lib/locale contain something" -- passes on a stock image,
# because C.utf8 is always there and it is not enough for VTE. locale-gen
# compiles into locale-archive rather than per-locale directories on Debian,
# so the directory listing tells you very little either way.
LOCALES="$(localedef --list-archive --prefix="$R" 2>/dev/null)"
if printf '%s' "$LOCALES" | grep -qi "^en_US.utf8$"; then
  ok "en_US.UTF-8 is in the locale archive"
elif printf '%s' "$LOCALES" | grep -qiv "^C" | grep -qi "utf8"; then
  ok "a non-C UTF-8 locale is in the archive"
else
  bad "only C/POSIX locales present — gnome-terminal will open and close instantly"
  printf '%s\n' "${LOCALES:-(archive unreadable)}" | sed 's/^/      /'
fi
if grep -q "^LANG=" "$R/etc/default/locale" 2>/dev/null; then
  ok "default locale is set ($(grep '^LANG=' "$R/etc/default/locale"))"
else
  bad "/etc/default/locale has no LANG"
fi
if grep -qE "^en_US.UTF-8 UTF-8" "$R/etc/locale.gen" 2>/dev/null; then
  ok "en_US.UTF-8 is enabled in locale.gen"
else
  bad "locale.gen has no active en_US.UTF-8 entry"
fi

###############################################################################
head_ "5. Installer"
###############################################################################
check "Calamares binary present" test -x "$R/usr/bin/calamares"
check "settings.conf present" test -f "$R/etc/calamares/settings.conf"
for s in solvionyx-installer-common.sh solvionyx-mount-target solvionyx-unpack \
         solvionyx-verify-target solvionyx-install-bootloader solvionyx-cleanup-installer; do
  check "installer script $s is executable" test -x "$R/usr/local/bin/$s"
done
# Every shellprocess instance named in the sequence needs a matching config,
# or the step is skipped in silence.
if [ -f "$R/etc/calamares/settings.conf" ]; then
  missing=0
  for id in $(grep -oE 'shellprocess@[a-z-]+' "$R/etc/calamares/settings.conf" | sed 's/shellprocess@//' | sort -u); do
    if [ ! -f "$R/etc/calamares/modules/shellprocess-$id.conf" ]; then
      bad "shellprocess@$id has no shellprocess-$id.conf"
      missing=1
    fi
  done
  [ "$missing" -eq 0 ] && ok "every shellprocess instance has a config"
fi

###############################################################################
head_ "6. Desktop: theme, dock, dashboard"
###############################################################################
check "Aurora GTK theme installed" test -f "$R/usr/share/themes/Solvionyx-Aurora/gtk-3.0/gtk.css"
check "Aurora shell theme installed" test -f "$R/usr/share/themes/Solvionyx-Aurora/gnome-shell/gnome-shell.css"
check "Aurora icon theme installed" test -f "$R/usr/share/icons/Solvionyx-Aurora/index.theme"
check "Aurora wallpaper installed" test -f "$R/usr/share/backgrounds/solvionyx/solvionyx-aurora.png"

EXT="$R/usr/share/gnome-shell/extensions/solvionyx-dashboard@solviony.com"
check "dashboard extension installed" test -f "$EXT/extension.js"
check "dashboard stylesheet installed" test -f "$EXT/stylesheet.css"
check "dashboard schema compiled" test -f "$EXT/schemas/gschemas.compiled"

GREETER="$R/usr/share/gnome-shell/extensions/solvionyx-greeter@solviony.com"
check "greeter extension installed" test -f "$GREETER/extension.js"
check "greeter stylesheet installed" test -f "$GREETER/stylesheet.css"
check "square mark for the greeter lockup" test -f "$R/usr/share/pixmaps/solvionyx-mark.png"
check "greeter rollback escape hatch installed" test -x "$R/usr/local/bin/solvionyx-greeter-rollback"
# The greeter must never load over a working desktop.
if grep -q '"session-modes": \["gdm", "unlock-dialog"\]' "$GREETER/metadata.json" 2>/dev/null; then
  ok "greeter is scoped to gdm and unlock-dialog only"
else
  bad "greeter session-modes is not [gdm, unlock-dialog] — it may load on the desktop"
fi
# GDM reads its own dconf database; the greeter has to be enabled there.
GDMKEY="$R/etc/dconf/db/gdm.d/03-solvionyx-shell-theme"
if grep -q "solvionyx-greeter@solviony.com" "$GDMKEY" 2>/dev/null; then
  ok "greeter is enabled in the GDM dconf profile"
else
  bad "greeter is not enabled in the GDM dconf profile — it will not load"
fi
if grep -q "picture-options='zoom'" "$R/etc/dconf/db/gdm.d/02-solvionyx-visuals" 2>/dev/null; then
  ok "greeter wallpaper is set to scale, not stretch"
else
  bad "greeter wallpaper has no picture-options — it may stretch"
fi

if find "$EXT" "$GREETER" -name '._*' 2>/dev/null | grep -q .; then
  bad "AppleDouble (._*) files leaked into an extension"
else
  ok "no AppleDouble files in the extensions"
fi

# Installing an extension does not enable it; only this key does.
OVR="$R/usr/share/glib-2.0/schemas/01-solvionyx-ux.gschema.override"
for uuid in user-theme@gnome-shell-extensions.gcampax.github.com \
            dash-to-dock@micxgx.gmail.com \
            solvionyx-dashboard@solviony.com; do
  if grep -q "$uuid" "$OVR" 2>/dev/null; then
    ok "enabled-extensions lists $uuid"
  else
    bad "enabled-extensions does NOT list $uuid — it will not load"
  fi
done

# dconf only reads a system database the profile names.
check "dconf user profile exists" test -f "$R/etc/dconf/profile/user"
check "dconf gdm profile exists" test -f "$R/etc/dconf/profile/gdm"
check "compiled dconf 'local' database exists" test -f "$R/etc/dconf/db/local"
check "compiled dconf 'gdm' database exists" test -f "$R/etc/dconf/db/gdm"

DOCK="$R/etc/dconf/db/local.d/04-solvionyx-dock"
if [ -f "$DOCK" ]; then
  grep -q "^dock-fixed=true"  "$DOCK" && ok "dock is fixed (always visible)"  || bad "dock-fixed is not true"
  grep -q "^autohide=false"   "$DOCK" && ok "dock autohide is off"            || bad "dock autohide is not false"
  grep -q "^dock-position='BOTTOM'" "$DOCK" && ok "dock is at the bottom"     || bad "dock is not at the bottom"
else
  bad "dock configuration 04-solvionyx-dock is missing"
fi

###############################################################################
head_ "6b. Welcome screen"
###############################################################################
W="$R/usr/share/solvionyx/welcome-app"
check "welcome app installed" test -x "$W/solvionyx-welcome.py"
check "welcome stylesheet installed" test -f "$W/solvionyx-welcome.css"
check "first-run script installed" test -x "$W/solvionyx-firstboot.sh"
check "GTK 3 python bindings present" test -d "$R/usr/lib/python3/dist-packages/gi"
check "Solviony ID GTK dialog installed" test -f "$R/usr/lib/solvionyx/solviony_id/gtk_widgets.py"
check "qrencode present for the sign-in QR" test -x "$R/usr/bin/qrencode"
# The autostart entry must go through firstboot.sh. Pointing it straight at
# the .py skips gnome-initial-setup, never clears the first-boot marker, and
# leaves no way to stop Welcome reappearing every login.
AUTO="$R/etc/xdg/autostart/solvionyx-welcome.desktop"
if grep -q 'Exec=.*solvionyx-firstboot.sh' "$AUTO" 2>/dev/null; then
  ok "welcome autostart goes through firstboot.sh"
else
  bad "welcome autostart bypasses firstboot.sh — initial setup will be skipped"
fi
# The app is GTK 3 now; a stray PyQt5 IMPORT would mean the old file shipped.
# Matching the bare string "PyQt5" is not good enough -- the new file's own
# docstring explains that the previous implementation was PyQt5, so a plain
# grep fails on correct code. Anchor to an actual import statement.
if grep -qE '^[[:space:]]*(from|import)[[:space:]]+PyQt5' "$W/solvionyx-welcome.py" 2>/dev/null; then
  bad "welcome app still imports PyQt5 — the GTK 3 version did not ship"
elif grep -qE '^[[:space:]]*from[[:space:]]+gi\.repository[[:space:]]+import' "$W/solvionyx-welcome.py" 2>/dev/null; then
  ok "welcome app is the GTK 3 build"
else
  bad "welcome app imports neither PyQt5 nor gi.repository — what shipped?"
fi

###############################################################################
head_ "6c. Solvy"
###############################################################################
check "AI service installed" test -x "$R/opt/solvionyx-ai/ai_service.py"
check "shared endpoint helper installed" test -f "$R/opt/solvionyx-ai/solvy_endpoint.py"
# It must be a USER unit: the service reads the signed-in user's Solviony ID
# token from their keyring, which a system service cannot do, and an
# unauthenticated localhost port would let any local user spend that quota.
check "AI service is a per-user unit" test -f "$R/usr/lib/systemd/user/solvionyx-ai.service"
# Mount-namespace sandboxing in a user unit can fail at start with nothing
# visible but "Service not running", and buys little for a service already
# confined to the user.
if grep -qE "^(ProtectSystem|ProtectHome|PrivateTmp)=" "$R/usr/lib/systemd/user/solvionyx-ai.service" 2>/dev/null; then
  bad "AI user unit still carries namespace sandboxing that can block startup"
else
  ok "AI user unit has no start-blocking sandboxing"
fi
if grep -q "ensure_running" "$R/opt/solvionyx-ai/solvy_endpoint.py" 2>/dev/null; then
  ok "Solvy can start its own service"
else
  bad "Solvy cannot recover from a stopped service"
fi
# graphical-session.target is PASSIVE -- systemd.special(7) says it is
# activated BY the session manager, not installed into. Enabling against it
# put the symlink somewhere nothing ever pulled, and Solvy opened on a fresh
# boot saying "Service not running". The two units that already work in this
# image (solviony-id-agent, solvy-voice-agent) both use default.target.wants.
if [ -e "$R/etc/systemd/user/default.target.wants/solvionyx-ai.service" ]; then
  ok "AI service is enabled via default.target.wants"
elif [ -e "$R/etc/systemd/user/graphical-session.target.wants/solvionyx-ai.service" ]; then
  bad "AI service is enabled against graphical-session.target — it will not start"
else
  bad "AI service is not enabled for any target — it will never start"
fi
# A blocking call on the GTK main loop froze the window for the full request
# timeout and GNOME offered to Force Quit it.
if grep -q "threading.Thread(target=self._query_worker" "$R/opt/solvionyx-ai/ai_launcher.py" 2>/dev/null; then
  ok "Solvy queries run off the GTK main thread"
else
  bad "Solvy queries block the GTK main thread — the window will freeze"
fi
if [ -f "$R/etc/systemd/system/solvionyx-ai.service" ]; then
  bad "AI service is STILL installed as a system unit"
else
  ok "no stale system unit for the AI service"
fi
if grep -q '^User=solvionyx-ai' "$R/usr/lib/systemd/user/solvionyx-ai.service" 2>/dev/null; then
  bad "user unit still carries User=solvionyx-ai — that only applies to system units"
else
  ok "user unit does not try to set User="
fi
# Every Solvy front end imports solvy_endpoint; a stale TCP URL means it never
# reaches the service.
if grep -rl 'http://127\.0\.0\.1:8765' "$R/opt/solvionyx-ai"/*.py 2>/dev/null | grep -q .; then
  bad "a Solvy client still points at the old TCP endpoint"
else
  ok "no Solvy client uses the old TCP endpoint"
fi
if grep -q 'CLOUD_AI_CHAT_URL' "$R/usr/lib/solvionyx/solviony_id/constants.py" 2>/dev/null; then
  ok "Solviony Cloud AI endpoint is defined"
else
  bad "Solviony Cloud AI endpoint constant is missing"
fi

###############################################################################
head_ "6d. Windows apps and terminal installs"
###############################################################################
# /usr/bin/wine is a symlink to /etc/alternatives/wine, so this has to resolve
# inside the image. The loaders themselves live in /usr/lib/wine and are real
# files.
check_in_root "wine present" "/usr/bin/wine"
check "wine 64-bit loader present" test -x "$R/usr/lib/wine/wine64"
check "wine 32-bit loader present" test -x "$R/usr/lib/wine/wine"
# Belt and braces: dpkg's own view, which no symlink can confuse.
if awk '/^Package: wine$/{f=1} f&&/^Status: /{print; exit}' "$R/var/lib/dpkg/status" 2>/dev/null | grep -q "install ok installed"; then
  ok "dpkg reports wine installed"
else
  bad "dpkg does not report wine as installed"
fi
check "winetricks present" test -x "$R/usr/bin/winetricks"
check "Windows app launcher installed" test -x "$R/usr/local/bin/solvionyx-run-windows-app"
check "Windows app handler registered" test -f "$R/usr/share/applications/solvionyx-windows-app.desktop"
check "zenity present for the confirm dialog" test -x "$R/usr/bin/zenity"
# 32-bit Windows software is still very common; wine64 alone refuses it with
# "unsupported 32-bit binary", which reads as "Wine is broken".
if grep -qr "i386" "$R/var/lib/dpkg/arch" 2>/dev/null; then
  ok "i386 architecture enabled (32-bit Windows apps can run)"
else
  bad "i386 not enabled — 32-bit Windows programs will refuse to start"
fi
# Installing from the terminal is the baseline every other install path
# depends on.
for b in apt apt-get dpkg gdebi flatpak pkcon; do
  check "terminal install tool: $b" sh -c "test -x '$R/usr/bin/$b' || test -x '$R/usr/sbin/$b'"
done
if grep -q "bookworm main contrib" "$R/etc/apt/sources.list" 2>/dev/null; then
  ok "apt sources include main and contrib"
else
  bad "apt sources.list is missing expected components"
fi

###############################################################################
head_ "7. Shell stylesheets parse (St's own engine)"
###############################################################################
# St logs a warning and half-applies a broken stylesheet rather than failing,
# so stderr is the only signal. Needs the chroot's own gjs plus
# libgnome-shell.so, which is where Debian links St.
if [ -x "$R/usr/bin/gjs" ] && [ -f "$R/usr/lib/gnome-shell/libgnome-shell.so" ]; then
  for css in "/usr/share/themes/Solvionyx-Aurora/gnome-shell/gnome-shell.css" \
             "/usr/share/gnome-shell/extensions/solvionyx-dashboard@solviony.com/stylesheet.css" \
             "/usr/share/gnome-shell/extensions/solvionyx-greeter@solviony.com/stylesheet.css"; do
    [ -f "$R$css" ] || { bad "stylesheet absent: $css"; continue; }
    out="$(chroot "$R" /usr/bin/env \
            GI_TYPELIB_PATH=/usr/lib/gnome-shell:/usr/lib/x86_64-linux-gnu/mutter-11 \
            LD_PRELOAD=/usr/lib/gnome-shell/libgnome-shell.so \
            /usr/bin/gjs -c "const {St, Gio} = imports.gi;
              new St.Theme({ application_stylesheet: Gio.File.new_for_path('$css') });" 2>&1 || true)"
    if printf '%s' "$out" | grep -qi 'parsing error\|St-WARNING'; then
      bad "stylesheet does not parse: $css"
      printf '%s\n' "$out" | sed 's/^/        /' | head -4
    else
      ok "stylesheet parses: $(basename "$css")"
    fi
  done
else
  bad "gjs or libgnome-shell.so missing — cannot parse-check stylesheets"
fi

###############################################################################
head_ "8. Boot splash"
###############################################################################
check "Solvionyx Plymouth theme installed" test -f "$R/usr/share/plymouth/themes/solvionyx/solvionyx.plymouth"
check "Plymouth theme carries a logo" test -f "$R/usr/share/plymouth/themes/solvionyx/logo.png"
PLY_LINK="$R/usr/share/plymouth/themes/default.plymouth"
if [ -L "$PLY_LINK" ] || [ -e "$PLY_LINK" ]; then
  PLY_TARGET="$(resolve_in_root "$PLY_LINK")"
  if printf '%s' "$PLY_TARGET" | grep -q solvionyx; then
    if [ -f "$PLY_TARGET" ]; then
      ok "default Plymouth theme is Solvionyx (-> ${PLY_TARGET#"$R"})"
    else
      bad "default.plymouth points at Solvionyx but the target is missing: ${PLY_TARGET#"$R"}"
    fi
  else
    bad "default Plymouth theme is not Solvionyx (-> ${PLY_TARGET#"$R"})"
  fi
else
  bad "no default.plymouth alternative set"
fi
if [ -d "$R/usr/share/plymouth/themes/debian-theme" ]; then
  bad "Debian Plymouth theme is still installed"
else
  ok "Debian Plymouth theme removed"
fi

###############################################################################
printf '\n\033[1m%d passed, %d failed\033[0m\n' "$PASS" "$FAIL"
###############################################################################
exit "$FAIL"
