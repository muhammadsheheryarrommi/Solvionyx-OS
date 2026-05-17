#!/bin/bash
# Build 148 — Fix kernel panic: can't open '/bin/live-boot': No such file or directory
#
# ROOT CAUSE (confirmed from Debian live-boot source):
#   The live-boot-initramfs-tools hook at
#     /usr/share/initramfs-tools/hooks/live
#   reads /etc/initramfs-tools/initramfs.conf and EXITS IMMEDIATELY if:
#     BOOT != "live"
#   Debian's default initramfs.conf has BOOT=local.
#   Without BOOT=live the hook copies nothing into the initramfs —
#   no /bin/live-boot, no scripts/live/ — but the custom /init it
#   writes still sources /bin/live-boot at line 3.
#   Result: kernel panic on every boot of the live ISO.
#
# FIX (in builder_v6_ultra.sh):
#   1. Set BOOT=live in initramfs.conf BEFORE update-initramfs -c -k
#      so the live-boot hook includes /bin/live-boot and all live scripts.
#   2. Hard-fail the build if /bin/live-boot is missing from the initramfs
#      (previously this was a soft WARNING that let bad builds proceed).
#   3. The installed-system initramfs rebuild writes BOOT=local via
#      conf.d/solvionyx.conf (conf.d overrides initramfs.conf), so the
#      disk-boot initramfs remains clean with no live-boot scripts.
#
# ALSO FIXED (in previous builds, confirmed still in place):
#   - liveuser account created at build time (Build 142)
#   - /etc/environment preserves CLUTTER_BACKEND=x11 (Build 142)
#   - /etc/gdm3/custom.conf baked into squashfs with WaylandEnable=false (Build 142)
#   - virtualbox-guest-x11 / virtualbox-guest-utils installed (Build 144)
#   - vboxvideo in /etc/modules (Build 144)
#   - All run scripts use $HOME/solvionyx-build (not /root/) (Build 144+)
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 148: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 148: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build148.log

# Check compressed ISO first, then fall back to uncompressed
ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 148 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build148.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build148.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 148 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build148.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build148.iso'
else
  echo '=== BUILD 148 FAILED: ISO not found ==='
  tail -50 /tmp/build148.log
  exit 1
fi
