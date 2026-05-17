#!/bin/bash
# Build 167 — Fix home directory ownership UID mismatch
#
# ROOT CAUSE OF BUILD 166 LOGIN LOOP:
#   liveuser occupies UID 1000 in the live system.
#   Calamares creates the installed user (e.g. "ali") with UID 1001.
#   install-grub.sh was running chown -R 1000:1000 on the installed
#   user's home directory — this sets ownership to liveuser, NOT ali.
#   gnome-session can't write ~/.config/, crashes immediately.
#   GDM reports "Session never registered, failing" → login loop.
#
# EVIDENCE FROM BUILD 166 TTY:
#   /home/ali/ shows: 1000 liveuser (owner)
#   journalctl shows: uid=1001 for ali
#   Session opens → closes in <1 second → "Session never registered"
#
# FIX: All three chown -R 1000:1000 calls in install-grub.sh now look
# up the actual UID/GID from /etc/passwd using awk. Falls back to 1001
# if not found (handles both single and multi-user installs).
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 167: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 167: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build167.log

ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 167 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build167.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build167.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 167 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build167.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build167.iso'
else
  echo '=== BUILD 167 FAILED: ISO not found ==='
  tail -50 /tmp/build167.log
  exit 1
fi
