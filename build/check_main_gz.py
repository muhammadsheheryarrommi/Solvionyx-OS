#!/usr/bin/env python3
"""Analyze the main gzip section of initramfs"""
import gzip, subprocess

INITRD = '/tmp/sqfs2/boot/initrd.img-6.1.0-44-amd64'
data = open(INITRD, 'rb').read()

# The main gzip starts at 0xe17000 (after the microcode cpio + TRAILER)
main_gz_offset = 0xe17000
print(f'Main gzip offset: {main_gz_offset} ({hex(main_gz_offset)})')
print(f'Total file size: {len(data):,}')
print(f'Bytes in gzip section: {len(data) - main_gz_offset:,}')

chunk = data[main_gz_offset:]
print(f'First 8 bytes of gzip: {chunk[:8].hex()}')

try:
    d = gzip.decompress(chunk)
    print(f'Decompressed size: {len(d):,} bytes')
    print(f'Starts with: {d[:8].hex()} = {d[:8]}')
    if d[:6] in (b'070701', b'070702'):
        print('*** Its a CPIO archive! ***')
        result = subprocess.run(['cpio', '-t'], input=d, capture_output=True)
        lines = result.stdout.decode().splitlines()
        print(f'Total entries: {len(lines)}')
        print('First 30 entries:')
        for l in lines[:30]:
            print(f'  {l}')
        live = [l for l in lines if 'live' in l.lower()]
        print(f'Live-related entries: {live[:20]}')
        result2 = subprocess.run(['cpio', '-i', '--to-stdout', 'conf/initramfs.conf'], input=d, capture_output=True)
        print(f'conf/initramfs.conf: {result2.stdout.decode()!r}')
    else:
        print('Not a cpio archive')
except Exception as e:
    print(f'gzip decompress failed: {e}')
    print(f'Bytes: {chunk[:32].hex()}')
