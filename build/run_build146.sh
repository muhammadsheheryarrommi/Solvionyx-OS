#!/bin/bash
# Build 146 — Fix: add search --label to grub.cfg so GRUB can find /live/vmlinuz
#
# ROOT CAUSE of build145 "file '/live/vmlinuz' not found":
#   grub.cfg was embedded into the EFI binary (good) but had no `search` command.
#   GRUB didn't know which device was the ISO root, so /live/vmlinuz resolved nowhere.
# FIX:
#   Added `search --no-floppy --label --set=root "$VOLID"` with fallback
#   `search --no-floppy --file --set=root /live/filesystem.squashfs`
#   so GRUB correctly locates the ISO before loading the kernel.
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

echo '=== Build 146: Cleaning previous chroot ==='
sudo rm -rf /root/solvionyx-build/solvionyx_build/
echo 'Chroot cleaned.'

echo '=== Build 146: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build146.log

ISO=$(ls /root/solvionyx-build/solvionyx_build/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 146 SUCCESS ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Solvionyx-Aurora-Build146.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Solvionyx-Aurora-Build146.iso'
else
  echo '=== BUILD 146 FAILED: ISO not found ==='
  tail -50 /tmp/build146.log
fi
