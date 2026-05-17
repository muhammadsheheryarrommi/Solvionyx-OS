#!/bin/bash
# Build 156 — Fix kernel panic: root filesystem never mounted (BOOT=live wins)
#
# ROOT CAUSE (Builds 152-155 — kernel panic exitcode=0x00000200 after install):
#
#   The Debian initramfs /init script sources all files in /conf/conf.d/ in
#   alphabetical order — LAST file wins.  The builder writes BOOT=live to
#   /etc/initramfs-tools/conf.d/zz-solvionyx-live.conf (zz- prefix sorts
#   LAST).  Although solvionyx.conf contains BOOT=local, zz-solvionyx-live.conf
#   always overrides it.  This file was never deleted before the clean initramfs
#   rebuild, so the squashfs initramfs had effective BOOT=live baked in.
#
#   When the installed system boots, the initramfs init script sets BOOT=live
#   then runs /scripts/live — which does NOT exist (live-boot was purged from
#   the squashfs).  With no live-boot hook to mount the root filesystem, init
#   falls through, run-init fails, PID 1 exits with code 2 → kernel panic
#   "Attempted to kill init! exitcode=0x00000200".
#
#   Additionally, install-grub.sh Step 14 runs update-initramfs inside the
#   installed target, which regenerates the initramfs — also with BOOT=live
#   (because zz-solvionyx-live.conf was copied from the squashfs).
#
#   The builder's verification was also broken: it only checked solvionyx.conf
#   for BOOT=local but never checked zz-solvionyx-live.conf, so it always
#   reported "CLEAN" even when BOOT=live was the effective setting.
#
# FIXES:
#
#   1. builder_v6_ultra.sh: After writing BOOT=local to conf.d/solvionyx.conf,
#      immediately delete zz-solvionyx-live.conf and reset initramfs.conf to
#      BOOT=local so no file can override it.
#
#   2. install-grub.sh: Before running update-initramfs in Step 14, delete
#      zz-solvionyx-live.conf from the target and reset initramfs.conf.
#
#   3. builder_v6_ultra.sh verification: Now replays ALL conf.d files in
#      alphabetical order (matching runtime behavior) and fails the build if
#      the effective BOOT value is not 'local'.
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 156: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 156: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build156.log

# Check compressed ISO first, then fall back to uncompressed
ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 156 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build156.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build156.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 156 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build156.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build156.iso'
else
  echo '=== BUILD 156 FAILED: ISO not found ==='
  tail -50 /tmp/build156.log
  exit 1
fi
