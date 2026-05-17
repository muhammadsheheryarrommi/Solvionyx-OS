#!/bin/bash
ISO="/mnt/c/Users/Asif Computer/Desktop/Build143.iso"
mkdir -p /mnt/iso /tmp/sqfs /tmp/initrd-main
mount -o loop "$ISO" /mnt/iso
unsquashfs -d /tmp/sqfs /mnt/iso/live/filesystem.squashfs boot/initrd.img-6.1.0-44-amd64 2>&1 | tail -3

INITRD="/tmp/sqfs/boot/initrd.img-6.1.0-44-amd64"
echo "Total size: $(ls -lh $INITRD | awk '{print $5}')"

# Extract gzip part starting at offset 78899
dd if="$INITRD" bs=1 skip=78899 of=/tmp/initrd-main.gz 2>/dev/null
echo "Gzip section size: $(ls -lh /tmp/initrd-main.gz | awk '{print $5}')"

# List contents of gzip section
echo "--- Contents of gzip-compressed main initramfs section ---"
zcat /tmp/initrd-main.gz 2>/dev/null | cpio -it 2>/dev/null | wc -l
echo "--- searching for live scripts ---"
zcat /tmp/initrd-main.gz 2>/dev/null | cpio -it 2>/dev/null | grep -i "live\|scripts/local\|scripts/nfs" | head -20
echo "--- conf/initramfs.conf ---"
zcat /tmp/initrd-main.gz 2>/dev/null | cpio -i --to-stdout conf/initramfs.conf 2>/dev/null || echo "not found"
echo "--- BOOT setting ---"
zcat /tmp/initrd-main.gz 2>/dev/null | cpio -i --to-stdout conf/initramfs.conf 2>/dev/null | grep BOOT || echo "BOOT= not found in conf"
echo "--- scripts dir ---"
zcat /tmp/initrd-main.gz 2>/dev/null | cpio -it 2>/dev/null | grep "^scripts" | head -20
echo "--- init script ---"
zcat /tmp/initrd-main.gz 2>/dev/null | cpio -i --to-stdout init 2>/dev/null | head -30

umount /mnt/iso
rm -rf /tmp/sqfs /tmp/initrd-main.gz
echo "Done"
