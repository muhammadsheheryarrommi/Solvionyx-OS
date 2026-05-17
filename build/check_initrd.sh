#!/bin/bash
ISO="/mnt/c/Users/Asif Computer/Desktop/Build143.iso"
mkdir -p /mnt/iso /tmp/sqfs
mount -o loop "$ISO" /mnt/iso
echo "Mounted ISO"
unsquashfs -d /tmp/sqfs /mnt/iso/live/filesystem.squashfs boot/initrd.img-6.1.0-44-amd64 2>&1 | tail -3
echo "--- File type ---"
file /tmp/sqfs/boot/initrd.img-6.1.0-44-amd64
ls -lh /tmp/sqfs/boot/initrd.img-6.1.0-44-amd64

echo "--- cpio listing (first 50 entries) ---"
cpio -it < /tmp/sqfs/boot/initrd.img-6.1.0-44-amd64 2>&1 | head -50

echo "--- total entries ---"
cpio -it < /tmp/sqfs/boot/initrd.img-6.1.0-44-amd64 2>&1 | wc -l

# Check if there's a compressed section after the early cpio
echo "--- searching for gzip magic after early cpio ---"
python3 -c "
data = open('/tmp/sqfs/boot/initrd.img-6.1.0-44-amd64','rb').read()
print('Total size:', len(data))
for i in range(0, len(data)-2):
    if data[i:i+2] == b'\x1f\x8b':
        print('gzip at offset', i, hex(i))
        break
for i in range(0, len(data)-4):
    if data[i:i+4] in (b'\x02\x21\x4c\x18', b'\x04\x22\x4d\x18'):
        print('lz4 at offset', i, hex(i))
        break
" 2>/dev/null || echo "python3 scan failed"

# Use unmkinitramfs if available
if command -v unmkinitramfs >/dev/null 2>&1; then
    echo "--- unmkinitramfs content summary ---"
    mkdir -p /tmp/initrd-unpacked
    unmkinitramfs /tmp/sqfs/boot/initrd.img-6.1.0-44-amd64 /tmp/initrd-unpacked 2>&1
    find /tmp/initrd-unpacked -type f | grep -i "live\|script\|hook" | head -20
    ls /tmp/initrd-unpacked/ 2>/dev/null
    rm -rf /tmp/initrd-unpacked
fi

umount /mnt/iso
rm -rf /tmp/sqfs
echo "Done"
