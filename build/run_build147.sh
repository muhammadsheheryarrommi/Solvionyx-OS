#!/bin/bash
# Build 147 — Fix GNOME "Oh no! Something has gone wrong" crash
#
# ROOT CAUSE:
#   VirtualBox VMSVGA uses the vmwgfx kernel driver.
#   vmwgfx does NOT support GNOME Wayland compositor → GNOME Shell crashes on startup.
#
# FIXES:
#   1. WaylandEnable=false added to /etc/gdm3/custom.conf (all instances)
#      → GDM starts an Xorg session instead of Wayland
#   2. AccountsService configured to use gnome-xorg session for liveuser
#   3. gschema override forces session-name=gnome-xorg
#   4. CLUTTER_BACKEND=x11 set in /etc/environment
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 147: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 147: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build147.log

ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 147 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build147.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build147.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 147 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build147.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build147.iso'
else
  echo '=== BUILD 147 FAILED: ISO not found ==='
  tail -50 /tmp/build147.log
  exit 1
fi
