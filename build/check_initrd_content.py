#!/usr/bin/env python3
"""Check BOOT= setting and key scripts in initramfs"""
import gzip, subprocess

INITRD = '/tmp/sqfs2/boot/initrd.img-6.1.0-44-amd64'
data = open(INITRD, 'rb').read()
main_gz_offset = 0xe17000
chunk = data[main_gz_offset:]
d = gzip.decompress(chunk)

print("=== All entries containing 'live' or 'boot' ===")
result = subprocess.run(['cpio', '-t'], input=d, capture_output=True)
lines = result.stdout.decode().splitlines()
for l in lines:
    if 'live' in l.lower() or 'boot' in l.lower():
        print(f'  {l}')

print("\n=== conf/conf.d/solvionyx.conf ===")
r = subprocess.run(['cpio', '-i', '--to-stdout', 'conf/conf.d/solvionyx.conf'], input=d, capture_output=True)
print(r.stdout.decode()[:500])

print("\n=== conf/conf.d/driver-fix.conf ===")
r = subprocess.run(['cpio', '-i', '--to-stdout', 'conf/conf.d/driver-fix.conf'], input=d, capture_output=True)
print(r.stdout.decode()[:500])

print("\n=== scripts/init-top contents ===")
result2 = subprocess.run(['cpio', '-t'], input=d, capture_output=True)
for l in result2.stdout.decode().splitlines():
    if 'scripts' in l:
        print(f'  {l}')

print("\n=== init script (first 80 lines) ===")
r = subprocess.run(['cpio', '-i', '--to-stdout', 'init'], input=d, capture_output=True)
for i, line in enumerate(r.stdout.decode().splitlines()[:80]):
    print(f'  {line}')
