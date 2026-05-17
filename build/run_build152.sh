#!/bin/bash
# Build 152 — Fix unescaped $\_src variable in unquoted heredoc
#
# ROOT CAUSE (Build 151 failure — "line 306: _src: unbound variable"):
#   The builder uses an UNQUOTED heredoc (<<EOFSCRIPT). Inside unquoted
#   heredocs, bash expands $variable references at WRITE TIME in the outer
#   script's context, not later in the chroot.
#
#   Build 151 added a for loop with "for _src in ..." and used "$_src"
#   (unescaped dollar) inside the heredoc body. When bash wrote the heredoc
#   content to the chroot script file, it tried to expand $\_src in the
#   outer script — which has "set -u" (nounset). Since _src was not defined
#   in the outer script, bash threw "unbound variable" and exited at line 306.
#
#   The _f variable (used in the conf.d patching loop) was correctly escaped
#   as "\$_f" in Build 150. The _src references were NOT.
#
# FIX:
#   Changed all "$_src" → "\$_src" and "$(...)" → "\$(...)" in the
#   "Restore kernel tools" section of the heredoc.
#
# CUMULATIVE FIXES IN THIS BUILD:
#   1. BOOT=live in conf.d/zz-solvionyx-live.conf (highest priority, wins
#      over any other conf.d override) — Build 150
#   2. Real update-initramfs binary restored from .disabled after the
#      diversion dance leaves it stranded — Build 151 (syntax fixed here)
#   3. VirtualBox packages isolated to best-effort install — Build 149
#   4. liveuser creation, GDM WaylandEnable=false, /etc/environment — Builds 142-144
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'

BUILD_OUT="$HOME/solvionyx-build/solvionyx_build"

echo '=== Build 152: Cleaning previous chroot ==='
sudo rm -rf "$BUILD_OUT"
echo 'Chroot cleaned.'

echo '=== Build 152: Starting build ==='
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build152.log

# Check compressed ISO first, then fall back to uncompressed
ISO=$(ls "$BUILD_OUT"/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 152 SUCCESS (compressed) ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build152.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build152.iso'
elif ISO=$(ls "$BUILD_OUT"/secureboot-*.iso 2>/dev/null | head -1) && [ -n "$ISO" ]; then
  echo '=== BUILD 152 SUCCESS (uncompressed) ==='
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build152.iso'
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build152.iso'
else
  echo '=== BUILD 152 FAILED: ISO not found ==='
  tail -50 /tmp/build152.log
  exit 1
fi
