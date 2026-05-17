#!/usr/bin/env python3
"""Check init script, local script, and maybe root= handling"""
import gzip, subprocess

INITRD = '/tmp/sqfs2/boot/initrd.img-6.1.0-44-amd64'
data = open(INITRD, 'rb').read()
main_gz_offset = 0xe17000
chunk = data[main_gz_offset:]
d = gzip.decompress(chunk)

def extract(path):
    r = subprocess.run(['cpio', '-i', '--to-stdout', path], input=d, capture_output=True)
    return r.stdout.decode()

# Full init script
print("=== init script ===")
init = extract('init')
# Find key sections
for kw in ['BOOT=', 'ROOT=', 'conf/conf.d', 'local', 'load_modules', 'maybe_break']:
    lines = [l for l in init.splitlines() if kw in l]
    if lines:
        print(f"\n[{kw}]")
        for l in lines[:10]: print(f'  {l}')

print("\n=== scripts/local ===")
local = extract('scripts/local')
print(local[:3000] if local else "(empty)")

print("\n=== conf/conf.d/solvionyx.conf ===")
print(extract('conf/conf.d/solvionyx.conf'))

print("\n=== conf/initramfs.conf (key lines) ===")
for l in extract('conf/initramfs.conf').splitlines():
    if l and not l.startswith('#'):
        print(f'  {l}')

print("\n=== All files in conf/ ===")
result = subprocess.run(['cpio', '-t'], input=d, capture_output=True)
for l in result.stdout.decode().splitlines():
    if l.startswith('conf'):
        print(f'  {l}')

print("\n=== modules loaded (modules/* in initramfs) ===")
for l in result.stdout.decode().splitlines():
    if 'modules' in l.lower() and 'kernel' in l.lower():
        if any(x in l for x in ['virtio', 'ata', 'scsi', 'nvme', 'sata', 'ahci', 'sd_mod']):
            print(f'  {l}')

print("\n=== Key storage drivers ===")
for l in result.stdout.decode().splitlines():
    if any(x in l for x in ['virtio_blk', 'virtio_scsi', 'ahci', 'sd_mod', 'ata_piix', 'libata', 'ext4', 'nvme']):
        print(f'  {l}')
