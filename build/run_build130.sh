#!/bin/bash
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'
rm -rf /root/solvionyx-build/solvionyx_build/
echo 'Chroot cleaned, starting build 130...'
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build130.log
ISO=$(ls /root/solvionyx-build/solvionyx_build/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  echo '=== BUILD 130 SUCCESS — Decompressing ISO... ==='
  xz -dk "$ISO"
  PLAIN="${ISO%.xz}"
  cp "$PLAIN" '/mnt/c/Users/Asif Computer/Desktop/Build130.iso'
  echo '=== COPIED TO DESKTOP ==='
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build130.iso'
else
  echo 'ERROR: ISO not found'
  tail -30 /tmp/build130.log
fi
