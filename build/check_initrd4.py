#!/usr/bin/env python3
"""Deep analysis of initramfs structure"""
import sys

INITRD = "/tmp/sqfs2/boot/initrd.img-6.1.0-44-amd64"

data = open(INITRD, "rb").read()
print(f"Total size: {len(data):,} bytes ({len(data)//1024//1024}MB)")

# Find TRAILER!!! to locate end of each cpio section
def find_all(needle, haystack, limit=10):
    pos = 0
    results = []
    while len(results) < limit:
        idx = haystack.find(needle, pos)
        if idx == -1:
            break
        results.append(idx)
        pos = idx + 1
    return results

trailers = find_all(b"TRAILER!!!", data)
print(f"\nCPIO TRAILER!!! positions: {[hex(t) for t in trailers]}")

# After last trailer, remaining cpio section is padded to 512-byte boundary
# Then the next section begins with gzip magic or another cpio header
for t in trailers:
    # cpio newc entry for TRAILER!!! is 110 bytes header + "TRAILER!!!\0" + padding to 4-byte boundary
    # Header is 110 bytes, filename "TRAILER!!!\0" = 11 bytes, padded to 4 = 12 bytes
    # So entry = 110 + 12 = 122 bytes, starting at the "07070" before TRAILER
    # Search backwards for the cpio header starting with 070701 or 070702
    search_start = max(0, t - 120)
    header_pos = None
    for i in range(search_start, t):
        if data[i:i+6] in (b"070701", b"070702"):
            header_pos = i
            break
    if header_pos is not None:
        # End of entry = header_pos + 110 bytes header + namesize (padded to 4) + filesize (padded to 4)
        # For TRAILER: namesize = 11 ("TRAILER!!!\0"), padded to 4 = 12; filesize = 0
        entry_end = header_pos + 110 + 12  # = header_pos + 122
        # Pad to 512-byte boundary for next section
        aligned = ((entry_end + 511) // 512) * 512
        print(f"\nTrailer header at {hex(header_pos)}, entry ends at {hex(entry_end)}, aligned to {hex(aligned)}")
        print(f"  Data at aligned offset: {data[aligned:aligned+8].hex()}")
        if data[aligned:aligned+2] == b'\x1f\x8b':
            print(f"  *** GZIP magic at {hex(aligned)}! ***")
        elif data[aligned:aligned+6] in (b'070701', b'070702'):
            print(f"  *** CPIO header at {hex(aligned)}! ***")
        # Also try 4-byte alignment
        aligned4 = ((entry_end + 3) // 4) * 4
        if aligned4 != aligned:
            print(f"  4-byte aligned: {hex(aligned4)}: {data[aligned4:aligned4+8].hex()}")
            if data[aligned4:aligned4+2] == b'\x1f\x8b':
                print(f"  *** GZIP magic at 4-byte aligned {hex(aligned4)}! ***")

# Check bytes around offset 78899 (previously identified)
print(f"\n=== Bytes around offset 78899 ===")
for o in range(78880, 78920):
    b2 = data[o:o+2]
    if b2 == b'\x1f\x8b':
        print(f"  gzip at {o} ({hex(o)}): {data[o:o+10].hex()}")

# Try to directly decompress from all gzip offsets found in check_initrd3
import subprocess
gzip_offsets = [78899, 139394, 145374]
import io, gzip

for offset in gzip_offsets:
    try:
        chunk = data[offset:offset+50000000]  # 50MB max
        d = gzip.decompress(chunk)
        if d[:6] in (b'070701', b'070702'):
            print(f"\n*** MAIN CPIO found at offset {offset} ({hex(offset)})! gzip decompresses to cpio ({len(d):,} bytes) ***")
        else:
            print(f"\nOffset {offset}: decompresses to {len(d):,} bytes, starts with {d[:8].hex()}")
    except Exception as e:
        print(f"\nOffset {offset}: gzip decompress failed: {e}")

print("\nDone.")
