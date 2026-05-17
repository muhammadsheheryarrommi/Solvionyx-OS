#!/bin/bash
# Build 164 — Final Delivery: First-Boot Fix Service
#
# ROOT CAUSE CONFIRMED by manual testing of Build 163:
#   GDM regenerates /etc/gdm3/custom.conf on its FIRST real boot,
#   reverting #WaylandEnable=false to commented-out → Wayland enabled
#   → vmwgfx crash → login loop.  File permission issues also persisted
#   because chown ran at install time, but GDM's first-boot init can
#   write root-owned files under ~/.config.
#
# FIXES:
#   install-grub.sh — Step 12h (NEW):
#     Creates /usr/lib/solvionyx/first-boot-fix.sh + systemd oneshot
#     solvionyx-first-boot-fix.service (enabled, runs Before=gdm.service).
#     On first real boot, the service:
#       1. Uncomments / forces WaylandEnable=false in BOTH custom.conf AND daemon.conf
#       2. Re-chowns /home/<user> to 1000:1000
#       3. Re-writes gnome-initial-setup-done
#       4. Self-disables (never runs again)
#
#   install-grub.sh — Step 12c (updated):
#     Now also runs sed after writing daemon.conf (belt-and-suspenders).
#
#   All Build 163 fixes retained:
#     - Unconditional GDM/env setup (Step 12 outside FIRST_HOME block)
#     - /etc/X11/Xsession.d/99-solvionyx-env
#     - gnome-initial-setup removed from packages
#     - dconf enabled-extensions=@as []
#     - Final chown at END of script (Step 15)
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 164: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 164: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build164.log

ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 164 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build164.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build164.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 164 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build164.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build164.iso'
else
  echo '=== BUILD 164 FAILED: ISO not found ==='
  tail -50 /tmp/build164.log
  exit 1
fi
