#!/bin/bash
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'
rm -rf /root/solvionyx-build/solvionyx_build/
echo 'Chroot cleaned, starting build 122...'
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build122.log
ISO=$(ls /root/solvionyx-build/solvionyx_build/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build122.iso.xz'
  echo '=== BUILD 122 SUCCESS ==='
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build122.iso.xz'
else
  echo 'ERROR: ISO not found'
  tail -30 /tmp/build122.log
fi
