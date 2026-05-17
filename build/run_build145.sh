#!/bin/bash
# Build 145 — Fix GRUB shell drop: use grub-mkstandalone to embed grub.cfg into EFI binary
#             Fix: removed nomodeset from all live boot entries
#
# ROOT CAUSE of build144 issue:
#   Debian's signed grubx64.efi.signed searches for grub.cfg at /EFI/debian/grub.cfg
#   which doesn't exist on our ISO, causing it to drop to a GRUB shell.
# FIX:
#   Use grub-mkstandalone to build a self-contained grubx64.efi with grub.cfg baked in.
#   No external search needed — GRUB finds its config immediately on boot.
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 145: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 145: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build145.log

# Check for compressed ISO first, then fall back to uncompressed
ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 145 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build145.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build145.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 145 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build145.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build145.iso'
else
  echo '=== BUILD 145 FAILED: ISO not found ==='
  tail -50 /tmp/build145.log
  exit 1
fi
