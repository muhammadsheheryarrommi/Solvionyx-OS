#!/bin/bash
# Build 143 — Fix kernel panic: conditional initramfs rebuild in install-grub.sh
#
# KEY CHANGES:
# 1. Builder now VERIFIES rebuilt initramfs (BOOT=local, no live-boot hooks)
#    and FAILS the build immediately if verification fails.
# 2. install-grub.sh SCANS the squashfs-baked initramfs BEFORE deciding to rebuild.
#    If the squashfs initramfs is already clean → keep it (don't rebuild).
#    If it has live-boot scripts → then purge+rebuild.
#    This eliminates the "rebuild broke the initramfs" failure mode.
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

echo '=== Build 143: Cleaning previous chroot ==='
sudo rm -rf /root/solvionyx-build/solvionyx_build/
echo 'Chroot cleaned.'

echo '=== Build 143: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build143.log

ISO=$(ls /root/solvionyx-build/solvionyx_build/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 143 SUCCESS ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build143.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build143.iso'
else
  echo '=== BUILD 143 FAILED: ISO not found ==='
  tail -50 /tmp/build143.log
  exit 1
fi
