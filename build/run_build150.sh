#!/bin/bash
# Build 150 — Fix BOOT=live being overridden by conf.d files
#
# ROOT CAUSE (Build 149 failure):
#   The live-boot-initramfs-tools hook at /usr/share/initramfs-tools/hooks/live
#   sources config in this order:
#     1. /etc/initramfs-tools/initramfs.conf
#     2. /etc/initramfs-tools/conf.d/* (alphabetical order, LAST WINS)
#   We were writing BOOT=live to initramfs.conf, but something (dpkg-reconfigure,
#   apt postinst triggers, or live-tools) was writing BOOT=local (or BOOT=) to
#   a conf.d/ file AFTER our write, overriding it.  The hook then saw BOOT!=live
#   and exited without copying any live files into the initramfs.
#   Evidence: "[BUILD] Hook will see BOOT=" printed empty despite "BOOT=live"
#   being confirmed in initramfs.conf — this proved a conf.d override was winning.
#
# FIX (in builder_v6_ultra.sh):
#   1. Write BOOT=live to conf.d/zz-solvionyx-live.conf — the zz- prefix
#      guarantees it sorts LAST alphabetically and therefore wins over any
#      other conf.d entry, regardless of what packages write.
#   2. Also patch any existing conf.d files that set BOOT to something else.
#   3. Added verbose update-initramfs output filtered to show live/hook lines.
#   4. Improved verification: use find to locate live-boot files at any path
#      in the extracted initramfs (handles early/main/root-x86_64 variations).
#   5. Full extracted tree printed on failure for diagnosis.
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 150: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 150: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build150.log

# Check compressed ISO first, then fall back to uncompressed
ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 150 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build150.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build150.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 150 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build150.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build150.iso'
else
  echo '=== BUILD 150 FAILED: ISO not found ==='
  tail -50 /tmp/build150.log
  exit 1
fi
