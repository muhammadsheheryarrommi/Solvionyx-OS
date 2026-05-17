#!/bin/bash
# Build 137 — Drops grub-mkimage entirely, uses standard grub-install + update-grub
# Root cause fix: grub-mkimage embedded UUID search caused rescue mode ("Welcome to GRUB!")
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

echo '=== Build 137: Cleaning previous chroot ==='
rm -rf /root/solvionyx-build/solvionyx_build/
echo 'Chroot cleaned.'

echo '=== Build 137: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build137.log

ISO=$(ls /root/solvionyx-build/solvionyx_build/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 137 SUCCESS ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build137.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build137.iso'
else
  echo '=== BUILD 137 FAILED: ISO not found ==='
  tail -50 /tmp/build137.log
  exit 1
fi
