#!/bin/bash
# Solvionyx OS - Automatic Disk Preparation for VirtualBox
# This script runs BEFORE Calamares to ensure proper partitioning

set -e

DISK="/dev/sda"

# Check if disk exists
if [ ! -b "$DISK" ]; then
    zenity --error --text="Install disk $DISK not found!" --width=300
    exit 1
fi

# Confirm with user
zenity --question --text="This will ERASE everything on $DISK and install Solvionyx OS.\n\nContinue?" --width=400 || exit 0

# Wipe disk completely
wipefs -a "$DISK" || true
dd if=/dev/zero of="$DISK" bs=1M count=10 status=none

# Create GPT partition table
parted -s "$DISK" mklabel gpt

# Create EFI partition (512MB)
parted -s "$DISK" mkpart primary fat32 1MiB 513MiB
parted -s "$DISK" set 1 esp on

# Create root partition (remaining space minus 4GB for swap)
parted -s "$DISK" mkpart primary ext4 513MiB -4GiB

# Create swap partition (last 4GB)
parted -s "$DISK" mkpart primary linux-swap -4GiB 100%

# Wait for kernel to recognize partitions
sleep 2
partprobe "$DISK"
sleep 1

# Format EFI partition
mkfs.vfat -F32 -n "EFI" "${DISK}1"

# Format root partition
mkfs.ext4 -F -L "Solvionyx-Root" "${DISK}2"

# Format swap
mkswap -L "swap" "${DISK}3"

zenity --info --text="Disk prepared successfully!\n\nStarting installer..." --width=300 --timeout=3

# Now launch Calamares
exec calamares
