#!/bin/bash
# Build 151 — Fix update-initramfs binary missing after diversion dance
#
# ROOT CAUSE (Builds 148/149/150 all fail with "initramfs missing /bin/live-boot"):
#
#   The builder diverts /usr/sbin/update-initramfs at startup to prevent
#   packages from triggering initramfs rebuilds during installation.
#   The diversion dance leaves the real binary STRANDED at .disabled:
#
#   1. Builder adds local divert (--rename):
#      real binary MOVED → /usr/sbin/update-initramfs.disabled
#
#   2. live-tools conflict workaround removes local divert WITHOUT --rename:
#      divert RECORD is removed but file STAYS at .disabled
#      /usr/sbin/update-initramfs does NOT exist at this point
#
#   3. live-tools installs its own divert for .orig.initramfs-tools;
#      source doesn't exist so nothing is moved; live-tools places
#      its no-op wrapper at /usr/sbin/update-initramfs
#
#   4. Cleanup: rm removes live-tools wrapper;
#      dpkg-divert --remove --rename tries to move .orig.initramfs-tools
#      back → that file never existed → SILENT NO-OP
#
#   RESULT: /usr/sbin/update-initramfs = GONE
#           Real binary = stuck at /usr/sbin/update-initramfs.disabled
#
#   When update-initramfs -c -k $kver runs, bash reports "command not found"
#   (exit 127), set -e exits the chroot script, and the FATAL verification
#   message is never reached — but the outer builder still reports failure.
#
#   NOTE: Build 150 also added conf.d/zz-solvionyx-live.conf (still present)
#   to ensure BOOT=live wins over any conf.d overrides. That fix is still needed.
#
# FIX (in builder_v6_ultra.sh):
#   After all diversion cleanup, explicitly search for the real binary at
#   .disabled, .orig.initramfs-tools, and .distrib, and copy it back to
#   /usr/sbin/update-initramfs before calling it. Falls back to reinstalling
#   initramfs-tools if no backup is found.
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 151: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 151: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build151.log

# Check compressed ISO first, then fall back to uncompressed
ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 151 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build151.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build151.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 151 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build151.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build151.iso'
else
  echo '=== BUILD 151 FAILED: ISO not found ==='
  tail -50 /tmp/build151.log
  exit 1
fi
