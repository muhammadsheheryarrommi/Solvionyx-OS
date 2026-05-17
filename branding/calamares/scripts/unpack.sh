#!/bin/bash
set -e

# Accept $1 from Calamares (@@ROOT@@ substitution via single-string YAML format)
# Fall back to auto-detection if not provided
TARGET="$1"

if [ -z "$TARGET" ]; then
  echo "[unpack] No argument provided, auto-detecting Calamares root mount point..."
  TARGET=$(mount | grep 'calamares-root' | grep 'ext4' | head -1 | awk '{print $3}')
fi

if [ -z "$TARGET" ]; then
  echo "ERROR: No target mount point passed as argument and auto-detection failed"
  echo "Current mounts:"
  mount | grep -E 'sda|calamares'
  exit 1
fi

echo "[unpack] Target: $TARGET"

# Validate it is a real mountpoint — NOT a tmpfs directory
if ! mountpoint -q "$TARGET"; then
  echo "ERROR: $TARGET is not a mounted partition. Calamares mount module may have failed."
  echo "Current mounts:"
  mount | grep -E 'sda|calamares'
  exit 1
fi

# Verify it is NOT on tmpfs (which would mean it is RAM, not disk)
FS_TYPE=$(stat -f -c '%T' "$TARGET" 2>/dev/null || echo 'unknown')
if [ "$FS_TYPE" = "tmpfs" ]; then
  echo "ERROR: $TARGET is on tmpfs (RAM) - disk partition is NOT mounted correctly"
  exit 1
fi

# Check available space (need at least 10 GB)
AVAIL_KB=$(df -k "$TARGET" | awk 'NR==2{print $4}')
if [ "$AVAIL_KB" -lt 10485760 ]; then
  echo "ERROR: Only $(df -h "$TARGET" | awk 'NR==2{print $4}') available at $TARGET — need at least 10 GB"
  exit 1
fi
echo "[unpack] Available space: $(df -h "$TARGET" | awk 'NR==2{print $4}') — OK"

# Find squashfs
SQUASHFS="/run/live/medium/live/filesystem.squashfs"
if [ ! -f "$SQUASHFS" ]; then
  SQUASHFS="/lib/live/mount/medium/live/filesystem.squashfs"
fi
if [ ! -f "$SQUASHFS" ]; then
  echo "ERROR: Cannot find filesystem.squashfs"
  exit 1
fi
echo "[unpack] Found squashfs: $SQUASHFS"

unsquashfs -no-xattrs -f -d "$TARGET" "$SQUASHFS"

if [ ! -d "$TARGET/usr/share/zoneinfo" ]; then
  echo "ERROR: Timezone data not extracted to $TARGET — extraction may have failed"
  exit 1
fi
TZ_COUNT=$(find "$TARGET/usr/share/zoneinfo" -type f | wc -l)
echo "[unpack] Extraction complete. Timezone files: $TZ_COUNT"
