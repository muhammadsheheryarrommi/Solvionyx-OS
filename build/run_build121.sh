#!/bin/bash
set -e
cd '/mnt/c/Users/Asif Computer/Desktop/Solvionyx OS/Solvionyx-OS'
echo "[BUILD121] Cleaning stale chroot..."
rm -rf /root/solvionyx-build/solvionyx_build/
echo "[BUILD121] Starting build..."
bash build/builder_v6_ultra.sh 2>&1 | tee /tmp/build121.log
ISO=$(ls /root/solvionyx-build/solvionyx_build/secureboot-*.iso.xz 2>/dev/null | head -1)
if [ -n "$ISO" ]; then
  cp "$ISO" '/mnt/c/Users/Asif Computer/Desktop/Build121.iso.xz'
  echo "=== BUILD 121 SUCCESS ==="
  ls -lh '/mnt/c/Users/Asif Computer/Desktop/Build121.iso.xz'
else
  echo "ERROR: ISO not found"
  exit 1
fi
