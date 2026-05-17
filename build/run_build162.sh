#!/bin/bash
# Build 162 — Final Stabilization (Audit Fixes + Environment Safety Net)
#
# ROOT CAUSE IDENTIFIED (Builds 159-161 — gnome-shell crash loop after login):
#
#   1. CRITICAL: gnome-shell-extension-appindicator requires gir1.2-appindicator3-0.1
#      which is NOT available in Debian Bookworm repos. Extension loads, GIR type missing,
#      gnome-shell crashes immediately on every login attempt. REMOVED from package list.
#
#   2. CRITICAL: dconf syntax error — enabled-extensions=[] is invalid.
#      Correct dconf INI syntax is @as [] for an empty typed array.
#      Error: "unable to infer type" → dconf DB never built → extensions never disabled
#      → appindicator extension loaded regardless → crash. FIXED to @as [].
#
#   3. HIGH: nomodeset in /etc/default/grub on installed system. Any future update-grub
#      invocation would re-add nomodeset, disabling vmwgfx KMS. REMOVED, added vmwgfx.vgpu10=0.
#
#   4. MEDIUM: solvionyx-gdm-config.service (installed mode) was re-writing custom.conf
#      on every boot, potentially resetting autologin. Simplified: now only patches
#      WaylandEnable=false and writes daemon.conf; install-grub.sh settings stand.
#
# FIXES:
#   builder_v6_ultra.sh:
#     - Removed gnome-shell-extension-dashtodock + gnome-shell-extension-appindicator
#     - Fixed dconf syntax: enabled-extensions=@as [] (both ini and keyfile)
#     - Added QT_QPA_PLATFORM=xcb to /etc/environment + /etc/gdm3/environment
#     - Added /etc/gdm3/daemon.conf with WaylandEnable=false (belt-and-suspenders)
#     - solvionyx-gdm-config installed mode: only enforces WaylandEnable=false, no autologin guessing
#
#   install-grub.sh:
#     - /etc/default/grub: removed nomodeset, added vmwgfx.vgpu10=0
#     - Added /etc/gdm3/daemon.conf write with WaylandEnable=false
#     - Added QT_QPA_PLATFORM=xcb to /etc/gdm3/environment + ~/.xprofile
#     - Appends missing rendering vars to /etc/environment (non-destructive)
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 162: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 162: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build162.log

ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 162 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build162.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build162.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 162 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build162.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build162.iso'
else
  echo '=== BUILD 162 FAILED: ISO not found ==='
  tail -50 /tmp/build162.log
  exit 1
fi
