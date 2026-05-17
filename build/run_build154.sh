#!/bin/bash
# Build 154 — Fix GRUB shell after installation (grub.cfg not found)
#
# ROOT CAUSE (Build 153 — installed system drops to GRUB rescue shell):
#
#   grub-install places the EFI binary at:
#     /boot/efi/EFI/Solvionyx/grubx64.efi
#     /boot/efi/EFI/BOOT/BOOTX64.EFI   (--force-extra-removable)
#
#   When the GRUB EFI binary starts at boot, it looks for grub.cfg in the
#   same directory as itself on the EFI partition.  The previous
#   install-grub.sh only wrote grub.cfg to the ROOT partition at
#   /boot/grub/grub.cfg.  GRUB couldn't find it → dropped to rescue shell.
#
# FIX (in branding/calamares/scripts/install-grub.sh):
#
#   After writing the authoritative /boot/grub/grub.cfg, also write a small
#   stub grub.cfg to BOTH EFI partition locations:
#     /boot/efi/EFI/Solvionyx/grub.cfg
#     /boot/efi/EFI/BOOT/grub.cfg
#
#   The stub uses search.fs_uuid to find the root partition by UUID (read
#   from /etc/fstab — the same UUID used in grub.cfg), sets the prefix to
#   /boot/grub on that partition, then calls configfile to load the real
#   grub.cfg.  This is the standard Debian approach and is bulletproof.
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 154: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 154: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build154.log

# Check compressed ISO first, then fall back to uncompressed
ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 154 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build154.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build154.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 154 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build154.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build154.iso'
else
  echo '=== BUILD 154 FAILED: ISO not found ==='
  tail -50 /tmp/build154.log
  exit 1
fi
