#!/bin/bash
ISO="/mnt/c/Users/Asif Computer/Desktop/Build143.iso"
mkdir -p /mnt/iso /tmp/sqfs
mount -o loop "$ISO" /mnt/iso
unsquashfs -d /tmp/sqfs /mnt/iso/live/filesystem.squashfs boot/initrd.img-6.1.0-44-amd64 2>/dev/null

INITRD="/tmp/sqfs/boot/initrd.img-6.1.0-44-amd64"
echo "File: $(ls -lh $INITRD)"

# Use unmkinitramfs to properly split and scan
if command -v unmkinitramfs >/dev/null 2>&1; then
    echo "=== Using unmkinitramfs ==="
    rm -rf /tmp/initrd-split
    mkdir -p /tmp/initrd-split
    unmkinitramfs "$INITRD" /tmp/initrd-split 2>&1
    echo "Split sections:"
    ls -lh /tmp/initrd-split/
    for section in /tmp/initrd-split/*/; do
        echo "--- Section: $section ---"
        ls "$section" 2>/dev/null | head -10
        find "$section" -name "*.conf" | xargs grep -l "BOOT" 2>/dev/null | head -5
        find "$section" -path "*/conf/initramfs.conf" -exec cat {} \; 2>/dev/null
        find "$section" -path "*/scripts/live*" 2>/dev/null | head -5
    done
    rm -rf /tmp/initrd-split
else
    echo "unmkinitramfs not available"
    # Manually scan for all gzip/lz4/xz boundaries using Python
    python3 -c "
data = open('$INITRD','rb').read()
print('Size:', len(data))
# Find ALL compression magic bytes
offsets = []
i = 0
while i < len(data) - 6:
    if data[i:i+2] == b'\x1f\x8b':
        offsets.append(('gzip', i))
        i += 2
    elif data[i:i+4] in (b'\x02\x21\x4c\x18', b'\x04\x22\x4d\x18'):
        offsets.append(('lz4_legacy', i))
        i += 4
    elif data[i:i+6] == b'\xfd7zXZ\x00':
        offsets.append(('xz', i))
        i += 6
    elif data[i:i+4] == b'\x28\xb5\x2f\xfd':
        offsets.append(('zstd', i))
        i += 4
    else:
        i += 1
for t, o in offsets[:20]:
    print(f'{t} at offset {o} ({hex(o)})')
" 2>/dev/null
fi

umount /mnt/iso
rm -rf /tmp/sqfs
