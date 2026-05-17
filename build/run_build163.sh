#!/bin/bash
# Build 163 — Root Cause Fix: Unconditional GDM/env setup + Xsession.d injection
#
# ROOT CAUSE OF ALL SESSION CRASHES (Builds 159-162):
#
#   1. SILENT SKIP: All of Step 12 (gdm3/custom.conf, gdm3/environment, daemon.conf,
#      /etc/environment, AccountsService, .xprofile) was inside:
#        if [ -n "$FIRST_HOME" ]; then ... fi
#      If FIRST_HOME resolves to empty for ANY reason (timing, ls returns nothing, etc.),
#      the ENTIRE setup is silently skipped — no autologin, no WaylandEnable=false,
#      no env vars. GDM uses defaults → Wayland session → vmwgfx crash → login loop.
#
#   2. ENV PROPAGATION: /etc/gdm3/environment is NOT read by Debian Bookworm's GDM3
#      package (it's Ubuntu-specific). So LIBGL_ALWAYS_SOFTWARE=1 was never reaching
#      gnome-shell. The reliable method is /etc/X11/Xsession.d/ which runs inside the
#      X session startup script, BEFORE gnome-shell, for every user session.
#
#   3. gnome-initial-setup: First-login setup wizard can abort the session if it
#      encounters a problem. Removed from packages + gnome-initial-setup-done written.
#
# FIXES:
#   install-grub.sh:
#     - ALL gdm3/env setup moved OUTSIDE the FIRST_HOME if-block (unconditional)
#     - FIRST_HOME fallback: if /home/ is empty, reads from /etc/passwd uid>=1000
#     - /etc/X11/Xsession.d/99-solvionyx-env written unconditionally (system-wide)
#     - ~/.config/gnome-initial-setup-done written for installed user
#     - Final chown -R 1000:1000 at VERY END of script (Step 15, after all writes)
#
#   builder_v6_ultra.sh:
#     - Removed gnome-initial-setup from DESKTOP_PKGS
#     - Added /etc/X11/Xsession.d/99-solvionyx-env to squashfs
#     - All Build 162 fixes retained (dconf @as [], no extensions, daemon.conf, etc.)
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 163: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 163: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build163.log

ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 163 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build163.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build163.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 163 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build163.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build163.iso'
else
  echo '=== BUILD 163 FAILED: ISO not found ==='
  tail -50 /tmp/build163.log
  exit 1
fi
