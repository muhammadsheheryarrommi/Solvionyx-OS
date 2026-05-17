#!/bin/bash
# Build 155 — Fix kernel panic: "Attempted to kill init! exitcode=0x00000200"
#
# ROOT CAUSE (Build 154 — kernel panic after GRUB menu):
#
#   The installed system's grub.cfg was missing "rootwait" and "rootfstype=ext4"
#   from the kernel command line.
#
#   "Attempted to kill init! exitcode=0x00000200" means PID 1 (/init in the
#   initramfs) exited with status 2.  In the Debian initramfs-tools /init
#   script, exit 2 is the explicit fallthrough after "exec run-init" fails:
#
#     exec run-init ${drop_caps} "${rootmnt}" "${init}" ...
#     echo "Something went wrong: Couldn't execute run-init"
#     exit 2
#
#   run-init fails when the root filesystem is NOT mounted at ${rootmnt}.
#   The root filesystem isn't mounted because the initramfs timed out waiting
#   for the root device (root=UUID=XXXX) to appear in /dev/disk/by-uuid/.
#
#   VirtualBox's SATA controller can take 1-3 seconds after kernel start before
#   exposing the disk to udev.  Without "rootwait" the Debian initramfs polls
#   for the device for ~30 seconds but can give up early in certain versions.
#   "rootfstype=ext4" removes filesystem-detection ambiguity.
#
# FIX (in branding/calamares/scripts/install-grub.sh):
#
#   Added "rootwait rootfstype=ext4" to the kernel cmdline in BOTH grub.cfg
#   write operations (Step 7 initial write and Step 11 final re-write).
#   "rootwait" tells the kernel to wait indefinitely for the root device UUID
#   to appear before attempting to mount.  This is the canonical fix for
#   "Attempted to kill init!" on SATA/VirtIO systems.
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 155: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 155: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build155.log

# Check compressed ISO first, then fall back to uncompressed
ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 155 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build155.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build155.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 155 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build155.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build155.iso'
else
  echo '=== BUILD 155 FAILED: ISO not found ==='
  tail -50 /tmp/build155.log
  exit 1
fi
