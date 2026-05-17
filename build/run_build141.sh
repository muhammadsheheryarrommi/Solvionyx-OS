#!/bin/bash
# Build 141 — Fix kernel panic unknown-block(0,0)
# Key fix: delete old initrd BEFORE rebuild in install-grub.sh
# so the existence check is proof of a FRESH build, not the stale live-boot one.
# Also: scan rebuilt initramfs and FATAL if live-boot scripts found.
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

echo '=== Build 141: Cleaning previous chroot ==='
sudo rm -rf /root/solvionyx-build/solvionyx_build/
echo 'Chroot cleaned.'

echo '=== Build 141: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build141.log

ISO=$(ls /root/solvionyx-build/solvionyx_build/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 141 SUCCESS ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build141.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build141.iso'
else
  echo '=== BUILD 141 FAILED: ISO not found ==='
  tail -50 /tmp/build141.log
  exit 1
fi
 