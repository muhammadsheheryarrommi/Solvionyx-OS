#!/bin/bash
# Build 142 — Fix "Oh no! Something has gone wrong" GNOME Shell crash (live session)
#
# Root causes identified by complete audit of Build 141:
#
#   BUG 1 (CRITICAL): liveuser account never created in squashfs.
#     live-config was purged (correct — for clean initramfs) but no useradd
#     existed. GDM AutomaticLogin=liveuser → non-existent account → PAM fail
#     → broken session → GNOME Shell crash ("Oh no!").
#     FIX: useradd/passwd/usermod for liveuser now in builder at build time.
#
#   BUG 2 (CRITICAL): /etc/environment overwritten, CLUTTER_BACKEND=x11 lost.
#     GNOME Xorg section appended CLUTTER_BACKEND=x11. Visual Sync section
#     then called tee (no -a) overwriting the file. Final squashfs had no
#     X11 env vars — Mutter could fall back to Wayland → vmwgfx crash.
#     FIX: All X11 vars now included in the single authoritative tee write.
#
#   BUG 3 (HIGH): /etc/gdm3/custom.conf not pre-written into squashfs.
#     WaylandEnable=false existed only in the runtime service. If the service
#     failed GDM defaulted to Wayland → VirtualBox GNOME Wayland crash.
#     FIX: /etc/gdm3/custom.conf is now baked into squashfs at build time.
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

echo '=== Build 142: Cleaning previous chroot ==='
sudo rm -rf /root/solvionyx-build/solvionyx_build/
echo 'Chroot cleaned.'

echo '=== Build 142: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build142.log

ISO=$(ls /root/solvionyx-build/solvionyx_build/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 142 SUCCESS ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build142.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build142.iso'
else
  echo '=== BUILD 142 FAILED: ISO not found ==='
  tail -50 /tmp/build142.log
  exit 1
fi
