#!/bin/bash
# Build 140 — Fix kernel panic unknown-block(0,0)
# Added: root symlinks /vmlinuz + /initrd.img, final update-grub after initramfs rebuild
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

echo '=== Build 140: Cleaning previous chroot ==='
sudo rm -rf /root/solvionyx-build/solvionyx_build/
echo 'Chroot cleaned.'

echo '=== Build 140: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build140.log

ISO=$(ls /root/solvionyx-build/solvionyx_build/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 140 SUCCESS ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build140.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build140.iso'
else
  echo '=== BUILD 140 FAILED: ISO not found ==='
  tail -50 /tmp/build140.log
  exit 1
fi
