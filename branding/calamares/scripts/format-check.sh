#!/bin/bash
set -e
echo "[format-check] Checking for unformatted partitions..."
for part in /dev/sda[0-9]*; do
  [ -b "$part" ] || continue
  PARTLABEL=$(blkid -s PARTLABEL -o value "$part" 2>/dev/null || echo "")
  FSTYPE=$(blkid -s TYPE -o value "$part" 2>/dev/null || echo "")
  echo "[format-check] $part: LABEL=$PARTLABEL TYPE=$FSTYPE"
  if [ -n "$PARTLABEL" ] && [ -z "$FSTYPE" ]; then
    echo "[format-check] WARNING: $part has label '$PARTLABEL' but no filesystem!"
    case "$PARTLABEL" in
      efi|EFI)
        echo "[format-check] Formatting $part as vfat (EFI)..."
        mkfs.vfat -F32 -n "EFI" "$part"
        echo "[format-check] Formatted $part as vfat"
        ;;
      root|ROOT|Solvionyx*)
        echo "[format-check] Formatting $part as ext4 (root)..."
        mkfs.ext4 -F -L "Solvionyx-Root" "$part"
        echo "[format-check] Formatted $part as ext4"
        ;;
      *)
        echo "[format-check] Unknown partition label, skipping"
        ;;
    esac
  fi
done
echo "[format-check] Done"
