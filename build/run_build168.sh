#!/bin/bash
# Build 168 — Login loop fix (UID) + Full Debian branding removal
#
# CHANGES FROM BUILD 167:
#   BRANDING — All Debian logos/theming replaced with Solvionyx:
#   1. desktop-base package files removed (/usr/share/desktop-base, gdm3.css)
#      — These were the source of "debian 12" text at bottom of GDM screen
#   2. /usr/share/pixmaps/debian-logo.png replaced with solvionyx.png
#      — Was showing as Debian swirl user avatar on GDM login
#   3. GDM CSS override rewritten (was skipped if file existed)
#      — Now always rewrites AND symlinks to /usr/share/gnome-shell/theme/gdm3.css
#   4. [greeter] LogoFile=/usr/share/pixmaps/solvionyx.png added to all
#      three custom.conf write locations (live, solvionyx-gdm-config, squashfs)
#   5. /var/lib/AccountsService/icons/default set to solvionyx.png
#
#   LOGIN LOOP (carried from Build 167):
#   - chown now uses real UID/GID from /etc/passwd (liveuser=1000, ali=1001)
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 168: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 168: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build168.log

ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 168 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build168.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build168.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 168 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build168.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build168.iso'
else
  echo '=== BUILD 168 FAILED: ISO not found ==='
  tail -50 /tmp/build168.log
  exit 1
fi
