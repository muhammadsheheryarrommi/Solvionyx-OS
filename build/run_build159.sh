#!/bin/bash
# Build 159 — Fix soft lockup and blank screen (vmwgfx vGPU10 deadlock)
#
# ROOT CAUSE (Builds 157-158 — soft lockup CPU#0 stuck 161s → blank screen):
#
#   vmwgfx.vgpu10=0 was missing from the installed grub.cfg kernel cmdline.
#   When VirtualBox VMSVGA is used with 3D Acceleration enabled, vmwgfx
#   enables its vGPU10 code path which uses SVGA3D FIFO commands.
#   The FIFO completion wait in vmwgfx_execbuf spins indefinitely when
#   VirtualBox returns unexpected fence values, triggering the soft lockup
#   watchdog ("CPU#0 stuck for 161s [swapper/0:0]") and leaving the display
#   in an uninitialized state (blank screen + blinking cursor).
#
# FIX:
#   Added vmwgfx.vgpu10=0 to kernel cmdline in both grub.cfg writes.
#   This disables the vGPU10/SVGA3D path and forces vmwgfx to use its
#   legacy 2D SVGA path which is stable on all VirtualBox configurations.
#   Combined with LIBGL_ALWAYS_SOFTWARE=1 (in /etc/environment), Mutter
#   uses llvmpipe for GL — so GNOME Shell works even without 3D.
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 159: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 159: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build159.log

ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 159 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build159.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build159.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 159 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build159.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build159.iso'
else
  echo '=== BUILD 159 FAILED: ISO not found ==='
  tail -50 /tmp/build159.log
  exit 1
fi
