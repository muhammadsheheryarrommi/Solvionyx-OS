#!/bin/bash
# Build 165 — Login Loop Final Fix: PostLogin Hook + sed Bug Fix + set -e Removed
#
# ROOT CAUSES CONFIRMED by manual fix (ctrl+alt+F2):
#
#   1. BUG IN solvionyx-gdm-config: The sed pattern only matched
#      UNCOMMENTED 'WaylandEnable=...' but GDM ships '/etc/gdm3/custom.conf'
#      with '#WaylandEnable=false' (commented). The grep detected the line
#      (with #), went into the 'if' branch, but the sed didn't match (needs
#      no # prefix). Result: WaylandEnable stayed commented → Wayland enabled
#      → vmwgfx crash → first login attempt fails.
#      FIX: Two-step sed — first uncomment, then overwrite value.
#
#   2. STALE .Xauthority / .ICEauthority FILES: After the first failed
#      Wayland session, GDM creates .Xauthority as root. On the next login
#      attempt (X11 this time), gnome-session can't read/write the root-owned
#      .Xauthority → session fails again → loop continues indefinitely.
#      Manual fix: 'rm -f .Xauthority .ICEauthority' broke the cycle.
#      FIX: GDM3 PostLogin hook (/etc/gdm3/PostLogin/Default) that runs as
#      root BEFORE every user session: removes stale auth files + chowns home.
#
#   3. set -e IN first-boot-fix.sh: If any command in the script returned
#      non-zero (e.g. grep no-match), the script would silently exit early
#      leaving WaylandEnable unfixed.
#      FIX: Removed set -e; all sed/grep commands have '|| true'.
#
# CHANGES:
#   builder_v6_ultra.sh:
#     - solvionyx-gdm-config: two-step sed (uncomment + overwrite)
#     - Added /etc/gdm3/PostLogin/Default to squashfs (live session too)
#
#   install-grub.sh:
#     - first-boot-fix.sh: removed set -e, fixed sed patterns, adds rm .Xauthority
#     - Step 12j: /etc/gdm3/PostLogin/Default written to installed system
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 165: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 165: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build165.log

ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 165 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build165.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build165.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 165 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build165.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build165.iso'
else
  echo '=== BUILD 165 FAILED: ISO not found ==='
  tail -50 /tmp/build165.log
  exit 1
fi
