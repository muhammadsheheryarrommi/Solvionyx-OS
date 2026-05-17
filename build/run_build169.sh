#!/bin/bash
# Build 169 — Complete Debian branding removal
#
# CHANGES:
#   1. /etc/debian_version overwritten with "aurora" (was "12.x")
#      — neofetch/screenfetch/any tool that reads this no longer shows Debian version
#   2. /etc/motd replaced with Solvionyx welcome message
#      — TTY login no longer shows "The programs included with the Debian GNU/Linux system..."
#   3. /etc/update-motd.d/* scripts disabled (chmod -x)
#      — Dynamic MOTD scripts can't inject Debian text
#   4. neofetch ascii_distro forced to "Solvionyx" (was "auto")
#      — neofetch won't show Debian ASCII art / name
#   All 4 fixes applied in BOTH builder_v6_ultra.sh (squashfs/live)
#   AND install-grub.sh (installed system) for complete coverage.
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 169: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 169: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build169.log

ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 169 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build169.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build169.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 169 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build169.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build169.iso'
else
  echo '=== BUILD 169 FAILED: ISO not found ==='
  tail -50 /tmp/build169.log
  exit 1
fi
