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
echo "[timezone] Target: $TARGET"

TIMEZONE="America/New_York"
echo "[timezone] Configuring timezone: $TIMEZONE"

# Set timezone inside the target (not the live system)
rm -f "$TARGET/etc/localtime"
chroot "$TARGET" ln -sf "/usr/share/zoneinfo/$TIMEZONE" /etc/localtime
echo "$TIMEZONE" > "$TARGET/etc/timezone"

# Set locale inside the target
echo "LANG=en_US.UTF-8" > "$TARGET/etc/default/locale"
echo "LC_ALL=en_US.UTF-8" >> "$TARGET/etc/default/locale"

# Generate locales inside the chroot if locale-gen exists
if chroot "$TARGET" which locale-gen >/dev/null 2>&1; then
  chroot "$TARGET" locale-gen en_US.UTF-8
  echo "[timezone] Locales generated"
fi

echo "[timezone] Timezone and locale configured: $TIMEZONE"
