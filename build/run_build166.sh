#!/bin/bash
# Build 166 — Definitive Login Loop Fix
#
# ROOT CAUSE ANALYSIS (why Builds 163-165 all failed):
#
#   BUG 1 — GDM3 regenerates custom.conf on first boot:
#     GDM3's postinst runs 'ucf' which can regenerate /etc/gdm3/custom.conf
#     from the package template. The template has '#WaylandEnable=false'
#     (commented = Wayland ENABLED). Our install-grub.sh write gets
#     overwritten before GDM even starts for the first time. Patching the
#     existing file is unreliable because there may be no file to patch.
#     FIX: solvionyx-gdm-config now REWRITES custom.conf from scratch on
#     EVERY boot (not just patches). No patching, no race condition.
#
#   BUG 2 — /etc/gdm3/PostLogin/Default is DEAD CODE:
#     GDM3 removed PostLogin/PreSession/PostSession hook directory support
#     (those were GDM2 features, removed in GDM3 as a security change).
#     The directory is created and the script is written, but GDM3 NEVER
#     executes it. That's why .Xauthority cleanup never ran.
#     FIX: Use pam_exec.so in /etc/pam.d/gdm3-password and gdm3-autologin.
#     PAM session hooks run as root, before the user session starts.
#     pam_exec.so is the correct GDM3 mechanism for pre-session scripts.
#
#   BUG 3 — Wayland session file still present:
#     Even with WaylandEnable=false in custom.conf, some GDM3 versions on
#     Debian Bookworm still offer Wayland if /usr/share/wayland-sessions/
#     gnome.desktop exists. The vmwgfx driver (VirtualBox VMSVGA) does not
#     support the Wayland compositor — session crashes immediately.
#     FIX: Rename gnome.desktop → gnome.desktop.disabled so GDM literally
#     cannot start a Wayland session (no session file = no Wayland).
#
#   BUG 4 — solvionyx-gdm-config.service IgnoreMainPID=yes + wrong target:
#     IgnoreMainPID=yes is incorrect for Type=oneshot and could cause
#     systemd to not wait for the script to finish before starting GDM.
#     WantedBy=graphical.target is evaluated too late on some systems;
#     multi-user.target is more appropriate for a pre-GDM service.
#     FIX: Removed IgnoreMainPID, changed WantedBy=multi-user.target.
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 166: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 166: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build166.log

ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 166 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build166.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build166.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 166 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build166.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build166.iso'
else
  echo '=== BUILD 166 FAILED: ISO not found ==='
  tail -50 /tmp/build166.log
  exit 1
fi
