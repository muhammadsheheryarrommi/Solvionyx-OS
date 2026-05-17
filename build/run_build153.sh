#!/bin/bash
# Build 153 — Fix GNOME Shell "Oh no! Something has gone wrong" crash
#
# ROOT CAUSE (Build 152 — GDM shows login screen, GNOME Shell crashes):
#
#   The builder configured Session=gnome-xorg in AccountsService and
#   session-name='gnome-xorg' in the gschema.override.  In Debian Bookworm,
#   there is NO /usr/share/xsessions/gnome-xorg.desktop — that filename is
#   Ubuntu-specific.  Debian Bookworm ships:
#     /usr/share/xsessions/gnome.desktop      ← Xorg session
#     /usr/share/wayland-sessions/gnome.desktop ← Wayland session
#
#   When GDM cannot find gnome-xorg.desktop it falls back to the default
#   session.  With no explicit Wayland suppression in effect at session
#   selection time, GDM picks the Wayland gnome.desktop.  GNOME Shell +
#   VirtualBox vmwgfx (VMSVGA) + Wayland = immediate compositor crash →
#   "Oh no! Something has gone wrong."
#
#   Additionally, the installed GNOME Shell extensions (dashtodock,
#   appindicator) were never explicitly disabled in the liveuser's dconf
#   profile.  A crashing extension brings down the entire GNOME Shell
#   process, regardless of the session type.
#
# FIXES (in builder_v6_ultra.sh):
#
#   1. Session name: gnome-xorg → gnome everywhere (AccountsService,
#      gschema.override).  gnome.desktop maps to the Xorg session when
#      GDM has WaylandEnable=false.
#
#   2. gnome-xorg.desktop symlink: /usr/share/xsessions/gnome-xorg.desktop
#      → gnome.desktop created so any code still referencing gnome-xorg
#      resolves to the correct Xorg session file.
#
#   3. Extensions disabled: wrote /etc/dconf/db/local.d/00-solvionyx-extensions
#      with enabled-extensions=[] plus dconf profile to load it.  The
#      liveuser's per-user dconf is also pre-seeded via dconf load.
#
#   4. LIBGL_ALWAYS_SOFTWARE=1 added to /etc/environment:  forces Mutter
#      (the GNOME Shell compositor) to use llvmpipe (CPU software renderer)
#      instead of vmwgfx hardware GL.  This guarantees GNOME Shell can
#      initialize its compositor on ANY VirtualBox configuration, with or
#      without 3D acceleration enabled in the VM settings.  The performance
#      hit is acceptable for a live/installer session.
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 153: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 153: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build153.log

# Check compressed ISO first, then fall back to uncompressed
ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 153 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build153.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build153.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 153 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build153.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build153.iso'
else
  echo '=== BUILD 153 FAILED: ISO not found ==='
  tail -50 /tmp/build153.log
  exit 1
fi
