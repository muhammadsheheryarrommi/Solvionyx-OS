#!/bin/bash
# Build 149 — Fix cascading live-boot failure caused by unavailable VirtualBox packages
#
# ROOT CAUSE (Build 148 failure):
#   virtualbox-guest-x11 and virtualbox-guest-utils do not exist in Debian
#   Bookworm's official repos (removed from Bookworm; Oracle VirtualBox APT
#   repo required).  Because they were in the SAME apt-get install block as
#   live-boot, the ENTIRE install failed on all 3 retries — live-boot was
#   never installed.  Without live-boot the initramfs hook has nothing to
#   copy, so /bin/live-boot is absent → kernel panic.
#
#   A second issue: the fallback "reinstall live-boot-initramfs-tools" only
#   reinstalled the hook package, not live-boot itself (live-boot is only
#   Recommends, not Depends, in live-boot-initramfs-tools).
#
# FIXES (in builder_v6_ultra.sh):
#   1. Removed virtualbox-guest-x11 + virtualbox-guest-utils from the main
#      package install block.  They are now installed separately AFTER the
#      main block with "|| echo skipping" — failure is non-fatal.
#   2. The fallback reinstall now installs BOTH live-boot AND
#      live-boot-initramfs-tools explicitly.
#   3. Added an extra guard: if live-boot is still not installed after the
#      fallback, force-install it before attempting initramfs generation.
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 149: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 149: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build149.log

# Check compressed ISO first, then fall back to uncompressed
ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 149 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build149.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build149.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 149 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build149.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build149.iso'
else
  echo '=== BUILD 149 FAILED: ISO not found ==='
  tail -50 /tmp/build149.log
  exit 1
fi
