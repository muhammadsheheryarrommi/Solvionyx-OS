#!/bin/bash
# Build 139 — Two root cause fixes:
# 1. Builder now rebuilds clean initramfs (BOOT=local) before mksquashfs
#    → Installed system no longer has live-boot initramfs → no kernel panic
# 2. grub-install gets --no-nvram first attempt → avoids efivarfs write failures
# 3. gfxterm in grub.cfg is now a warning, not fatal → install completes
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

echo '=== Build 139: Cleaning previous chroot ==='
sudo rm -rf /root/solvionyx-build/solvionyx_build/
echo 'Chroot cleaned.'

echo '=== Build 139: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build139.log

ISO=$(ls /root/solvionyx-build/solvionyx_build/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 139 SUCCESS ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build139.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build139.iso'
else
  echo '=== BUILD 139 FAILED: ISO not found ==='
  tail -50 /tmp/build139.log
  exit 1
fi
