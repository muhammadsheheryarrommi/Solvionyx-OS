#!/bin/bash
# Build 144 — Fix GNOME "Oh no! Something has gone wrong" (live + installed system)
#
# CHANGES IN THIS BUILD:
#
# builder_v6_ultra.sh:
#   1. Added packages to squashfs install list:
#        virtualbox-guest-x11   — VBox video + pointer integration driver
#        virtualbox-guest-utils  — shared folders, clipboard, resize helpers
#        xserver-xorg-video-all  — all Xorg video drivers (fallback coverage)
#   2. Added vboxvideo to /etc/modules + modprobe softdep (squashfs/live session)
#        Ensures systemd-modules-load loads vboxvideo before GDM initialises DRM.
#   3. /etc/gdm3/custom.conf baked into squashfs (Build 142):
#        WaylandEnable=false — Wayland on VirtualBox vmwgfx = instant GNOME crash.
#        NOTE: GDM3 uses /etc/gdm3/custom.conf, not daemon.conf.
#
# branding/calamares/scripts/install-grub.sh:
#   Step 12 — Fix home directory ownership (chown -R 1000:1000)
#   Step 13 — Write vboxvideo to /etc/modules + modprobe.d in installed system
#   Step 14 — Run update-initramfs -u -k all to embed vboxvideo in installed initramfs
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 144: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 144: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build144.log

# Check for compressed ISO first, then fall back to uncompressed
ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 144 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build144.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build144.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 144 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build144.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build144.iso'
else
  echo '=== BUILD 144 FAILED: ISO not found ==='
  tail -50 /tmp/build144.log
  exit 1
fi
