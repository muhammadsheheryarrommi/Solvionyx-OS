#!/bin/bash
set -e

TARGET="$1"
if [ -z "$TARGET" ]; then
  TARGET=$(mount | grep 'calamares-root' | grep 'ext4' | head -1 | awk '{print $3}')
fi
if [ -z "$TARGET" ] || ! mountpoint -q "$TARGET"; then
  echo "ERROR: No valid target mount point (got: '$TARGET')"
  exit 1
fi
echo "[machineid] Target: $TARGET"

# Remove any existing empty machine-id files from the squashfs extraction
rm -f "$TARGET/etc/machine-id"
rm -f "$TARGET/var/lib/dbus/machine-id"

# Generate a fresh machine-id inside the target chroot
echo "[machineid] Generating machine-id..."
chroot "$TARGET" systemd-machine-id-setup

# Verify it was created correctly (32-char hex string)
if [ ! -s "$TARGET/etc/machine-id" ]; then
  echo "ERROR: machine-id is empty after systemd-machine-id-setup"
  exit 1
fi
MID=$(cat "$TARGET/etc/machine-id")
if [ ${#MID} -ne 32 ]; then
  echo "ERROR: machine-id length is ${#MID}, expected 32 (value: '$MID')"
  exit 1
fi
echo "[machineid] machine-id: $MID"

# Link dbus machine-id to systemd machine-id
mkdir -p "$TARGET/var/lib/dbus"
chroot "$TARGET" ln -sf /etc/machine-id /var/lib/dbus/machine-id
echo "[machineid] Done"
