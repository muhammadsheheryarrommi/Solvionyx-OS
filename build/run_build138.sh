#!/bin/bash
# Build 138 — ROOT CAUSE FIX: removed -e boot from mksquashfs
# The squashfs now includes /boot/vmlinuz-* so the installed system has a kernel.
# Without this, update-grub found nothing and produced an empty grub.cfg -> GRUB shell.
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

echo '=== Build 138: Cleaning previous chroot ==='
sudo rm -rf /root/solvionyx-build/solvionyx_build/
echo 'Chroot cleaned.'

echo '=== Build 138: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build138.log

ISO=$(ls /root/solvionyx-build/solvionyx_build/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 138 SUCCESS ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build138.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build138.iso'
else
  echo '=== BUILD 138 FAILED: ISO not found ==='
  tail -50 /tmp/build138.log
  exit 1
fi
