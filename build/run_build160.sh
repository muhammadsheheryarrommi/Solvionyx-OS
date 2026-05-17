#!/bin/bash
# Build 160 — Fix black screen after login (WaylandEnable=false placed outside [daemon])
#
# ROOT CAUSE (Build 159 — black screen after entering password at GDM):
#
#   solvionyx-gdm-config.service (installed mode) was appending "WaylandEnable=false"
#   to the end of /etc/gdm3/custom.conf. If Calamares' displaymanager module already
#   wrote [security]/[xdmcp]/[chooser]/[debug] sections, the appended line ends up
#   OUTSIDE the [daemon] section — GDM parses it under [debug] and ignores it.
#   Result: WaylandEnable remains true → GDM offers Wayland → gnome-shell crashes on
#   vmwgfx (no Wayland KMS support) → session exits → blank screen with cursor.
#
# FIX:
#   1. builder_v6_ultra.sh: solvionyx-gdm-config installed mode now rewrites the
#      entire custom.conf from scratch (preserving autologin values from Calamares),
#      ensuring WaylandEnable=false is always inside [daemon].
#   2. install-grub.sh: After Step 12 (home ownership fix), now also:
#      - Writes AccountsService entry for the installed user (Session=gnome, XSession=gnome)
#        so GDM uses the Xorg session explicitly.
#      - Rewrites gdm3/custom.conf with WaylandEnable=false correctly inside [daemon],
#        preserving any autologin values Calamares set.
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 160: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 160: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build160.log

ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 160 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build160.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build160.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 160 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build160.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build160.iso'
else
  echo '=== BUILD 160 FAILED: ISO not found ==='
  tail -50 /tmp/build160.log
  exit 1
fi
