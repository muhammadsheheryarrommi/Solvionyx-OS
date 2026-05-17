#!/bin/bash
# Build 161 — Fix GDM session crash loop (login → blank screen)
#
# ROOT CAUSE (Build 160 — password accepted but loops back to username / blank screen):
#
#   gnome-shell crashes immediately after GDM accepts the password.
#   GDM detects the session exit, returns to the login screen.
#   After ~5-6 failures GDM gives up → blank screen with cursor.
#
#   The crash is caused by LIBGL_ALWAYS_SOFTWARE=1 not being available
#   to the X session when gnome-shell initialises its GL renderer.
#   /etc/environment is read by PAM but GDM may launch Xorg/gnome-shell
#   before pam_env runs, so the var is missing from the session env.
#
# FIXES:
#   1. install-grub.sh: Enable AutomaticLogin for installed user in gdm3/custom.conf
#      → bypasses the login screen entirely, sidesteps the crash loop UX.
#   2. install-grub.sh + builder: Write /etc/gdm3/environment with software rendering
#      vars — this file is read by GDM before launching any session/greeter.
#   3. install-grub.sh: Write ~/.xprofile for installed user — sourced by X session
#      startup before gnome-shell, ensuring LIBGL vars are always present.
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 161: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 161: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build161.log

ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 161 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build161.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build161.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 161 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build161.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build161.iso'
else
  echo '=== BUILD 161 FAILED: ISO not found ==='
  tail -50 /tmp/build161.log
  exit 1
fi
