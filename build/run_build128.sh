#!/bin/bash
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'
rm -rf /root/solvionyx-build/solvionyx_build/
echo 'Chroot cleaned, starting build 128...'
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build128.log
ISO=$(ls /root/solvionyx-build/solvionyx_build/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 128 SUCCESS — Decompressing ISO... ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build128.iso'
  echo '=== COPIED TO DESKTOP ==='
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build128.iso'
else
  echo 'ERROR: ISO not found'
  tail -30 /tmp/build128.log
fi
