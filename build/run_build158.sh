#!/bin/bash
# Build 158 — Fix blank screen on installed system (nomodeset disables vmwgfx KMS)
#
# ROOT CAUSE (Build 157 — blank screen with blinking cursor after install):
#
#   The installed system's grub.cfg kernel cmdline contained "nomodeset".
#   This parameter disables ALL kernel mode-setting drivers, including
#   vmwgfx — the driver VirtualBox VMSVGA requires for its framebuffer.
#
#   Without vmwgfx KMS:
#     - /dev/dri/card0 does not exist
#     - Xorg cannot use the modesetting or vmware driver
#     - Xorg falls back to fbdev or vesa
#     - fbdev with UEFI GOP gives a black framebuffer at wrong resolution
#     - GDM starts but renders into a non-visible surface → blank screen
#
#   The LIVE ISO grub (in builder_v6_ultra.sh) never had nomodeset —
#   that's why booting from the ISO worked fine.  Only install-grub.sh
#   added nomodeset to the installed system's grub.cfg.
#
# FIX:
#   Removed "nomodeset" from both grub.cfg writes in install-grub.sh.
#   With vmwgfx KMS active, Xorg uses the modesetting DDX driver and
#   LIBGL_ALWAYS_SOFTWARE=1 (in /etc/environment) provides llvmpipe
#   software GL for Mutter — so GNOME works even without 3D acceleration.
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 158: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 158: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build158.log

# Check compressed ISO first, then fall back to uncompressed
ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 158 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build158.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build158.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 158 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build158.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build158.iso'
else
  echo '=== BUILD 158 FAILED: ISO not found ==='
  tail -50 /tmp/build158.log
  exit 1
fi
