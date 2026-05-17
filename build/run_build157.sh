#!/bin/bash
# Build 157 — Fix black screen after installation (AutomaticLogin=liveuser on installed system)
#
# ROOT CAUSE (Build 156 — black screen + blinking cursor after install+reboot):
#
#   solvionyx-gdm-config.service runs on BOTH the live session AND the installed
#   system.  It always wrote:
#       AutomaticLoginEnable=true
#       AutomaticLogin=liveuser
#   to /etc/gdm3/custom.conf regardless of whether the system is live or installed.
#
#   On the installed system, 'liveuser' does not exist.  GDM attempts to
#   auto-login as liveuser → PAM lookup fails → GDM hangs → black screen
#   with blinking cursor.
#
#   Additionally, the service had no After=local-fs.target dependency, so it
#   could run before the filesystem was writable, causing [FAILED].
#
# FIXES:
#
#   1. gdm-config script now detects live vs installed:
#      - Live (boot=live in cmdline or /run/live exists):
#          writes full AutomaticLogin=liveuser + WaylandEnable=false
#      - Installed (no live markers):
#          only ensures WaylandEnable=false, never touches AutomaticLogin
#          removes AutomaticLogin=liveuser if present (Calamares safety net)
#
#   2. Service: Added After=local-fs.target sysinit.target so it only runs
#      after the root filesystem is writable.
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 157: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 157: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build157.log

# Check compressed ISO first, then fall back to uncompressed
ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 157 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build157.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build157.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 157 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build157.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build157.iso'
else
  echo '=== BUILD 157 FAILED: ISO not found ==='
  tail -50 /tmp/build157.log
  exit 1
fi
